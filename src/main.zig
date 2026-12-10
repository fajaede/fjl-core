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

/// Filtert standaard AI-slop patronen uit tekstregels
pub fn isLikelyHuman(text: []const u8) bool {
    const ai_markers = [_][]const u8{
        "delve into",
        "in conclusion,",
        "it is important to note",
        "as an ai language model",
        "testament to",
        "tapestry of",
        "in the ever-evolving landscape",
    };

    for (ai_markers) |marker| {
        if (std.ascii.findIgnoreCase(text, marker) != null) return false;
    }
    return true;
}

/// Verwijdert e-mailadressen direct lokaal uit het geheugen
pub fn redactPii(allocator: std.mem.Allocator, text: []const u8) ![]u8 {
    var result: std.ArrayList(u8) = .empty;
    defer result.deinit(allocator);
    var words = std.mem.splitScalar(u8, text, ' ');
    var first = true;

    while (words.next()) |word| {
        if (!first) try result.append(allocator, ' ');
        first = false;

        if (std.mem.indexOfScalar(u8, word, '@') != null and std.mem.indexOfScalar(u8, word, '.') != null) {
            try result.appendSlice(allocator, "[REDACTED_EMAIL]");
        } else {
            try result.appendSlice(allocator, word);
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

    try stdout.print("⚡ FJL Engine v0.2 | Target: {s} | Path: {s} | Query: '{s}' | Limit: {d}\n", .{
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
