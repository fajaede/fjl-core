const std = @import("std");

/// Struct die een geparste FJL-opdracht vasthoudt
pub const FjlCommand = struct {
    target: []const u8,
    query: []const u8,
    path: []const u8,
    filter_human: bool,
    filter_pii: bool,
    limit: usize,
};

/// Fouttypes voor de FJL Parser
pub const ParseError = error{
    InvalidSyntax,
    InvalidLimit,
    MissingTarget,
    MissingQuery,
};

/// Parseert FJL-opdrachten zoals:
/// @MEM.LOCAL -> QUERY "rotterdam" | PATH "./docs" | FILTER human_only, no_pii | LIMIT 5
pub fn parseFjl(input: []const u8) ParseError!FjlCommand {
    var cmd = FjlCommand{
        .target = "LOCAL",
        .query = "",
        .path = "./docs",
        .filter_human = false,
        .filter_pii = false,
        .limit = 10,
    };

    var arrow_it = std.mem.splitSequence(u8, input, "->");
    const target_part = std.mem.trim(u8, arrow_it.next() orelse return ParseError.MissingTarget, " \t\r\n");
    const rest_part = std.mem.trim(u8, arrow_it.next() orelse return ParseError.InvalidSyntax, " \t\r\n");

    if (arrow_it.next() != null) return ParseError.InvalidSyntax;
    if (!std.mem.startsWith(u8, target_part, "@MEM.") or target_part.len == "@MEM.".len) {
        return ParseError.MissingTarget;
    }
    cmd.target = target_part[5..];

    var pipe_it = std.mem.splitScalar(u8, rest_part, '|');
    while (pipe_it.next()) |raw_segment| {
        const segment = std.mem.trim(u8, raw_segment, " \t\r\n");
        if (segment.len == 0) return ParseError.InvalidSyntax;

        if (std.mem.startsWith(u8, segment, "QUERY ")) {
            cmd.query = std.mem.trim(u8, segment[6..], " \t\r\n\"'");
        } else if (std.mem.startsWith(u8, segment, "PATH ")) {
            cmd.path = std.mem.trim(u8, segment[5..], " \t\r\n\"'");
            if (cmd.path.len == 0) return ParseError.InvalidSyntax;
        } else if (std.mem.startsWith(u8, segment, "FILTER ")) {
            var filter_it = std.mem.splitScalar(u8, segment[7..], ',');
            var found_filter = false;
            while (filter_it.next()) |raw_filter| {
                const filter = std.mem.trim(u8, raw_filter, " \t\r\n");
                if (std.mem.eql(u8, filter, "human_only")) {
                    cmd.filter_human = true;
                } else if (std.mem.eql(u8, filter, "no_pii")) {
                    cmd.filter_pii = true;
                } else {
                    return ParseError.InvalidSyntax;
                }
                found_filter = true;
            }
            if (!found_filter) return ParseError.InvalidSyntax;
        } else if (std.mem.startsWith(u8, segment, "LIMIT ")) {
            const num_str = std.mem.trim(u8, segment[6..], " \t\r\n");
            cmd.limit = std.fmt.parseInt(usize, num_str, 10) catch return ParseError.InvalidLimit;
        } else {
            return ParseError.InvalidSyntax;
        }
    }

    if (cmd.query.len == 0) return ParseError.MissingQuery;
    return cmd;
}

/// Heuristisch filter op bekende AI-clichés en lage woordvariatie.
pub fn isLikelyHuman(text: []const u8) bool {
    const ai_markers = [_][]const u8{
        "delve into",
        "in conclusion,",
        "it is important to note",
        "as an ai language model",
        "testament to",
        "tapestry of",
        "in the ever-evolving landscape",
        "foster a sense of",
        "fosters a sense of",
        "underscores the importance",
    };

    for (ai_markers) |marker| {
        if (std.ascii.findIgnoreCase(text, marker) != null) return false;
    }

    var lower_buf: [4096]u8 = undefined;
    const len = @min(text.len, lower_buf.len);
    for (text[0..len], 0..) |char, index| {
        lower_buf[index] = std.ascii.toLower(char);
    }

    var words = std.mem.tokenizeAny(u8, lower_buf[0..len], " ,.!?;:\"'()[]{}");
    var seen_words: [128][]const u8 = undefined;
    var total_words: usize = 0;
    var unique_words: usize = 0;

    while (words.next()) |word| {
        if (total_words == seen_words.len) break;
        total_words += 1;

        var seen = false;
        for (seen_words[0..unique_words]) |existing| {
            if (std.mem.eql(u8, existing, word)) {
                seen = true;
                break;
            }
        }
        if (!seen) {
            seen_words[unique_words] = word;
            unique_words += 1;
        }
    }

    return total_words <= 14 or unique_words * 100 >= total_words * 48;
}

const TokenBounds = struct {
    start: usize,
    end: usize,
};

fn tokenBounds(token: []const u8) TokenBounds {
    const punctuation = ",.;:!?\"'()[]{}<>";
    var start: usize = 0;
    var end = token.len;

    while (start < end and std.mem.indexOfScalar(u8, punctuation, token[start]) != null) : (start += 1) {}
    while (end > start and std.mem.indexOfScalar(u8, punctuation, token[end - 1]) != null) : (end -= 1) {}

    return .{ .start = start, .end = end };
}

fn isEmail(token: []const u8) bool {
    const at = std.mem.indexOfScalar(u8, token, '@') orelse return false;
    if (at == 0 or at + 1 >= token.len) return false;
    if (std.mem.indexOfScalarPos(u8, token, at + 1, '@') != null) return false;

    const domain = token[at + 1 ..];
    const dot = std.mem.lastIndexOfScalar(u8, domain, '.') orelse return false;
    return dot > 0 and dot + 1 < domain.len;
}

fn isIpv4(token: []const u8) bool {
    var parts = std.mem.splitScalar(u8, token, '.');
    var count: usize = 0;

    while (parts.next()) |part| {
        if (part.len == 0 or part.len > 3) return false;
        _ = std.fmt.parseInt(u8, part, 10) catch return false;
        count += 1;
    }

    return count == 4;
}

fn apiKeyOffset(token: []const u8) ?usize {
    const prefixes = [_][]const u8{ "sk-", "ghp_", "gho_", "xoxb-", "AKIA", "AIza", "Bearer_" };
    if (token.len >= 16) {
        for (prefixes) |prefix| {
            if (std.mem.startsWith(u8, token, prefix)) return 0;
        }
    }

    for (token, 0..) |char, index| {
        if (char != '=' and char != ':') continue;
        const value_start = index + 1;
        if (token.len - value_start < 16) continue;
        for (prefixes) |prefix| {
            if (std.mem.startsWith(u8, token[value_start..], prefix)) return value_start;
        }
    }
    return null;
}

fn isPhoneLike(token: []const u8) bool {
    var digits: usize = 0;
    for (token) |char| {
        if (std.ascii.isDigit(char)) {
            digits += 1;
        } else if (char != '+' and char != '-' and char != '(' and char != ')') {
            return false;
        }
    }
    return digits >= 9 and digits <= 15;
}

fn phoneNumberEnd(text: []const u8, start: usize) ?usize {
    const first = text[start];
    if (!std.ascii.isDigit(first) and first != '+' and first != '(') return null;
    if (start > 0 and std.ascii.isAlphanumeric(text[start - 1])) return null;
    if (start > 1 and text[start - 1] == '(' and std.ascii.isAlphanumeric(text[start - 2])) return null;

    var index = start;
    var digits: usize = 0;
    while (index < text.len) {
        const char = text[index];
        if (std.ascii.isDigit(char)) {
            digits += 1;
            if (digits > 15) return null;
            index += 1;
        } else if ((char == '+' and index == start) or char == '-' or char == '(' or char == ')') {
            index += 1;
        } else if (std.ascii.isWhitespace(char)) {
            const end = index;
            while (index < text.len and std.ascii.isWhitespace(text[index])) : (index += 1) {}
            if (index < text.len and (std.ascii.isDigit(text[index]) or text[index] == '(')) continue;
            return if (digits >= 9) end else null;
        } else {
            break;
        }
    }

    if (digits < 9 or (index < text.len and std.ascii.isAlphanumeric(text[index]))) return null;
    return index;
}

/// Redigeert veelvoorkomende e-mail-, IPv4-, API-key- en telefoontokenpatronen.
pub fn redactPii(allocator: std.mem.Allocator, text: []const u8) ![]u8 {
    var result: std.ArrayList(u8) = .empty;
    defer result.deinit(allocator);

    var index: usize = 0;
    while (index < text.len) {
        if (phoneNumberEnd(text, index)) |phone_end| {
            try result.appendSlice(allocator, "[REDACTED_PHONE]");
            index = phone_end;
            continue;
        }

        if (std.ascii.isWhitespace(text[index])) {
            try result.append(allocator, text[index]);
            index += 1;
            continue;
        }

        const start = index;
        while (index < text.len and !std.ascii.isWhitespace(text[index])) : (index += 1) {}
        const raw_token = text[start..index];
        const bounds = tokenBounds(raw_token);
        const candidate = raw_token[bounds.start..bounds.end];
        var replacement: ?[]const u8 = null;
        var replacement_start = bounds.start;

        if (isEmail(candidate)) {
            replacement = "[REDACTED_EMAIL]";
        } else if (isIpv4(candidate)) {
            replacement = "[REDACTED_IP]";
        } else if (apiKeyOffset(candidate)) |key_offset| {
            replacement = "[REDACTED_KEY]";
            replacement_start += key_offset;
        } else if (isPhoneLike(candidate)) {
            replacement = "[REDACTED_PHONE]";
        }

        if (replacement) |redacted| {
            try result.appendSlice(allocator, raw_token[0..replacement_start]);
            try result.appendSlice(allocator, redacted);
            try result.appendSlice(allocator, raw_token[bounds.end..]);
        } else {
            try result.appendSlice(allocator, raw_token);
        }
    }
    return result.toOwnedSlice(allocator);
}

const max_file_size = 1024 * 1024;

fn isTextFile(name: []const u8) bool {
    return std.ascii.endsWithIgnoreCase(name, ".md") or
        std.ascii.endsWithIgnoreCase(name, ".txt");
}

fn searchFiles(
    io: std.Io,
    allocator: std.mem.Allocator,
    path: []const u8,
    query: []const u8,
    filter_human: bool,
    filter_pii: bool,
    limit: usize,
    stdout: *std.Io.Writer,
    stderr: *std.Io.Writer,
) !usize {
    const open_options: std.Io.Dir.OpenOptions = .{
        .iterate = true,
        .follow_symlinks = false,
    };
    var dir = if (std.Io.Dir.path.isAbsolute(path))
        try std.Io.Dir.openDirAbsolute(io, path, open_options)
    else
        try std.Io.Dir.cwd().openDir(io, path, open_options);
    defer dir.close(io);

    var walker = try dir.walk(allocator);
    defer walker.deinit();

    var matches: usize = 0;
    while (matches < limit) {
        const entry = (try walker.next(io)) orelse break;
        if (entry.kind != .file or !isTextFile(entry.basename)) continue;

        const content = entry.dir.readFileAlloc(
            io,
            entry.basename,
            allocator,
            .limited(max_file_size),
        ) catch |err| {
            try stderr.print("⚠️  Kan bestand '{s}' niet lezen ({s}).\n", .{
                entry.path,
                @errorName(err),
            });
            continue;
        };
        defer allocator.free(content);

        var lines = std.mem.splitScalar(u8, content, '\n');
        var line_num: usize = 0;
        while (lines.next()) |raw_line| {
            line_num += 1;
            const line = std.mem.trim(u8, raw_line, " \r\t");
            if (line.len == 0) continue;
            if (std.ascii.findIgnoreCase(line, query) == null) continue;
            if (filter_human and !isLikelyHuman(line)) continue;

            if (filter_pii) {
                const clean = try redactPii(allocator, line);
                defer allocator.free(clean);
                try stdout.print("  ✅ [{s}:{d}] {s}\n", .{ entry.path, line_num, clean });
            } else {
                try stdout.print("  ✅ [{s}:{d}] {s}\n", .{ entry.path, line_num, line });
            }
            matches += 1;
            if (matches >= limit) break;
        }
    }

    return matches;
}

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;

    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, allocator);
    defer args.deinit();
    _ = args.next();

    var stdout_buffer: [1024]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writerStreaming(init.io, &stdout_buffer);
    const stdout = &stdout_writer.interface;
    var stderr_buffer: [1024]u8 = undefined;
    var stderr_writer = std.Io.File.stderr().writerStreaming(init.io, &stderr_buffer);
    const stderr = &stderr_writer.interface;

    const raw_fjl = args.next() orelse
        "@MEM.LOCAL -> QUERY \"rotterdam\" | PATH \"./docs\" | FILTER human_only, no_pii | LIMIT 5";

    const cmd = parseFjl(raw_fjl) catch |err| {
        try stdout.print("❌ FJL Syntax Error: {s}\n", .{@errorName(err)});
        try stdout.flush();
        return err;
    };

    try stdout.print("⚡ FJL Engine v0.2.1 | Target: {s} | Path: {s} | Query: '{s}' | Limit: {d}\n", .{
        cmd.target,
        cmd.path,
        cmd.query,
        cmd.limit,
    });
    try stdout.print("🛡️  Filters actief -> Human-Only: {} | Zero-PII: {}\n\n", .{
        cmd.filter_human,
        cmd.filter_pii,
    });

    const matches = searchFiles(
        init.io,
        allocator,
        cmd.path,
        cmd.query,
        cmd.filter_human,
        cmd.filter_pii,
        cmd.limit,
        stdout,
        stderr,
    ) catch |err| {
        try stderr.print("FJL: kan map '{s}' niet doorzoeken ({s}).\n", .{
            cmd.path,
            @errorName(err),
        });
        try stderr.flush();
        return err;
    };

    if (matches == 0) {
        try stdout.print("ℹ️  Geen matches gevonden voor '{s}'.\n", .{cmd.query});
    }
    try stdout.flush();
    try stderr.flush();
}

test "parseFjl parses explicit and default paths" {
    const explicit = try parseFjl(
        "@MEM.LOCAL -> QUERY \"rotterdam\" | PATH \"./notes\" | FILTER human_only, no_pii | LIMIT 5",
    );
    try std.testing.expectEqualStrings("LOCAL", explicit.target);
    try std.testing.expectEqualStrings("rotterdam", explicit.query);
    try std.testing.expectEqualStrings("./notes", explicit.path);
    try std.testing.expectEqual(@as(usize, 5), explicit.limit);
    try std.testing.expect(explicit.filter_human);
    try std.testing.expect(explicit.filter_pii);

    const defaults = try parseFjl("@MEM.LOCAL -> QUERY keyword");
    try std.testing.expectEqualStrings("./docs", defaults.path);
    try std.testing.expectEqual(@as(usize, 10), defaults.limit);
}

test "parseFjl rejects invalid limits and unknown pipeline segments" {
    try std.testing.expectError(
        error.InvalidLimit,
        parseFjl("@MEM.LOCAL -> QUERY keyword | LIMIT many"),
    );
    try std.testing.expectError(
        error.InvalidSyntax,
        parseFjl("@MEM.LOCAL -> QUERY keyword | UNKNOWN value"),
    );
}

test "human-only filter detects clichés and low word diversity" {
    try std.testing.expect(!isLikelyHuman("This fosters a sense of community."));
    try std.testing.expect(!isLikelyHuman("In conclusion, the result is clear."));
    try std.testing.expect(!isLikelyHuman(
        "the cat sat the cat sat the cat sat the cat sat the cat sat the cat sat",
    ));
    try std.testing.expect(isLikelyHuman(
        "Rotterdam's harbor connects many neighborhoods through public transport.",
    ));
}

test "PII redaction masks email, IPv4, API keys, and phone numbers" {
    const input = "Email: (fjl@example.com), IP 192.168.1.1; key=ghp_123456789012345678 token=sk-123456789012345 phone +31-(0)20-1234567";
    const actual = try redactPii(std.testing.allocator, input);
    defer std.testing.allocator.free(actual);

    try std.testing.expectEqualStrings(
        "Email: ([REDACTED_EMAIL]), IP [REDACTED_IP]; key=[REDACTED_KEY] token=[REDACTED_KEY] phone [REDACTED_PHONE]",
        actual,
    );
}

test "PII redaction masks phone numbers separated by spaces" {
    const actual = try redactPii(std.testing.allocator, "Call +31 6 1234 5678 today");
    defer std.testing.allocator.free(actual);

    try std.testing.expectEqualStrings("Call [REDACTED_PHONE] today", actual);
}

test "PII redaction preserves invalid IPv4 and short phone-like numbers" {
    const input = "Address 999.1.2.3 and reference 12345678";
    const actual = try redactPii(std.testing.allocator, input);
    defer std.testing.allocator.free(actual);

    try std.testing.expectEqualStrings(input, actual);
}
