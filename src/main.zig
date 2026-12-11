const std = @import("std");
const mesh = @import("mesh.zig");
const spiking = @import("spiking.zig");
const cache = @import("cache.zig");

/// Struct die een geparste FJL-opdracht vasthoudt
pub const FjlCommand = struct {
    target: []const u8,
    query: []const u8,
    path: []const u8,
    filter_human: bool,
    filter_pii: bool,
    spiking_mode: bool,
    rebuild_cache: bool,
    limit: usize,
};

/// Fouttypes voor de FJL Parser
pub const ParseError = error{
    InvalidSyntax,
    InvalidLimit,
    InvalidTarget,
    MissingTarget,
    MissingQuery,
};

/// Parseert FJL-opdrachten zoals:
/// @MEM.LOCAL -> QUERY "rotterdam" | PATH "./docs" | FILTER human_only, no_pii | LIMIT 5 | REBUILD
pub fn parseFjl(input: []const u8) ParseError!FjlCommand {
    var cmd = FjlCommand{
        .target = "LOCAL",
        .query = "",
        .path = "./docs",
        .filter_human = false,
        .filter_pii = false,
        .spiking_mode = true,
        .rebuild_cache = false,
        .limit = 10,
    };

    var arrow_it = std.mem.splitSequence(u8, input, "->");
    const target_part = std.mem.trim(u8, arrow_it.next() orelse return ParseError.MissingTarget, " \t\r\n");
    const rest_part = std.mem.trim(u8, arrow_it.next() orelse return ParseError.InvalidSyntax, " \t\r\n");

    if (arrow_it.next() != null) return ParseError.InvalidSyntax;
    if (!std.mem.startsWith(u8, target_part, "@MEM.") or target_part.len == "@MEM.".len) {
        return ParseError.MissingTarget;
    }
    const target = target_part[5..];
    if (!std.mem.eql(u8, target, "LOCAL") and
        !std.mem.eql(u8, target, "MESH") and
        !std.mem.eql(u8, target, "AUTO"))
    {
        return ParseError.InvalidTarget;
    }
    cmd.target = target;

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
        } else if (std.mem.startsWith(u8, segment, "MODE ")) {
            const mode = std.mem.trim(u8, segment[5..], " \t\r\n");
            if (std.mem.eql(u8, mode, "spiking")) {
                cmd.spiking_mode = true;
            } else if (std.mem.eql(u8, mode, "exact")) {
                cmd.spiking_mode = false;
            } else {
                return ParseError.InvalidSyntax;
            }
        } else if (std.mem.eql(u8, segment, "REBUILD")) {
            cmd.rebuild_cache = true;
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

fn openSearchDirectory(io: std.Io, path: []const u8) !std.Io.Dir {
    const options: std.Io.Dir.OpenOptions = .{
        .iterate = true,
        .follow_symlinks = false,
    };
    if (std.Io.Dir.path.isAbsolute(path)) {
        return std.Io.Dir.openDirAbsolute(io, path, options);
    }
    return std.Io.Dir.cwd().openDir(io, path, options);
}

/// Volgorde-onafhankelijke vingerafdruk van alle tekstbestanden (pad, grootte,
/// wijzigingstijd). Verandert er een notitie, dan past de cache niet meer.
fn fingerprintDirectory(io: std.Io, allocator: std.mem.Allocator, dir: std.Io.Dir) !u64 {
    var walker = try dir.walk(allocator);
    defer walker.deinit();

    var sum: u64 = 0;
    var count: u64 = 0;
    while (try walker.next(io)) |entry| {
        if (entry.kind != .file or !isTextFile(entry.basename)) continue;
        const stat = entry.dir.statFile(io, entry.basename, .{ .follow_symlinks = false }) catch continue;

        var meta: [16]u8 = undefined;
        std.mem.writeInt(u64, meta[0..8], stat.size, .little);
        std.mem.writeInt(i64, meta[8..16], @truncate(stat.mtime.nanoseconds), .little);

        var hasher = std.hash.Wyhash.init(0);
        hasher.update(entry.path);
        hasher.update(&meta);
        sum +%= hasher.final();
        count += 1;
    }
    return sum ^ (count *% 0x9E3779B97F4A7C15);
}

pub const Corpus = struct {
    entries: []const cache.Entry,
    from_cache: bool,
    cache_saved: bool,
};

/// Laadt de voorgefilterde regels van een zoekmap: uit fjl.cache als die nog
/// klopt met de bestanden en filters, anders van schijf (en schrijft dan een
/// nieuwe cache). De regels leven in `arena`.
pub fn loadCorpus(
    io: std.Io,
    arena: std.mem.Allocator,
    gpa: std.mem.Allocator,
    cmd: FjlCommand,
    stderr: *std.Io.Writer,
) !Corpus {
    var dir = try openSearchDirectory(io, cmd.path);
    defer dir.close(io);

    const flags = cache.Flags{ .human_only = cmd.filter_human, .no_pii = cmd.filter_pii };
    const fingerprint = try fingerprintDirectory(io, gpa, dir);

    if (!cmd.rebuild_cache) {
        if (cache.load(io, arena, dir)) |bytes| {
            if (try cache.decode(arena, bytes, flags, fingerprint)) |entries| {
                return .{ .entries = entries, .from_cache = true, .cache_saved = false };
            }
        }
    }

    var entries: std.ArrayList(cache.Entry) = .empty;
    var walker = try dir.walk(gpa);
    defer walker.deinit();

    while (try walker.next(io)) |entry| {
        if (entry.kind != .file or !isTextFile(entry.basename)) continue;

        const content = entry.dir.readFileAlloc(
            io,
            entry.basename,
            gpa,
            .limited(max_file_size),
        ) catch |err| {
            try stderr.print("⚠️  Kan bestand '{s}' niet lezen ({s}).\n", .{
                entry.path,
                @errorName(err),
            });
            continue;
        };
        defer gpa.free(content);

        const path = try arena.dupe(u8, entry.path);
        var lines = std.mem.splitScalar(u8, content, '\n');
        var line_num: u32 = 0;
        while (lines.next()) |raw_line| {
            line_num += 1;
            const line = std.mem.trim(u8, raw_line, " \r\t");
            if (line.len == 0) continue;
            if (cmd.filter_human and !isLikelyHuman(line)) continue;

            const text = if (cmd.filter_pii)
                try redactPii(arena, line)
            else
                try arena.dupe(u8, line);
            try entries.append(arena, .{ .path = path, .line_num = line_num, .text = text });
        }
    }

    var saved = false;
    if (cache.encode(gpa, flags, fingerprint, entries.items)) |bytes| {
        defer gpa.free(bytes);
        if (cache.save(io, dir, bytes)) {
            saved = true;
        } else |err| {
            try stderr.print("⚠️  Kan {s} niet schrijven in '{s}' ({s}).\n", .{
                cache.file_name,
                cmd.path,
                @errorName(err),
            });
        }
    } else |err| {
        try stderr.print("⚠️  Cache niet opgeslagen ({s}).\n", .{@errorName(err)});
    }

    return .{ .entries = entries.items, .from_cache = false, .cache_saved = saved };
}

const SearchMatch = struct {
    score: u32,
    entry: cache.Entry,
};

/// Voegt een match in een op score gesorteerde top-`limit`-lijst in. Bij gelijke
/// score blijft de eerder gevonden regel voor.
fn insertSearchMatch(
    allocator: std.mem.Allocator,
    matches: *std.ArrayListUnmanaged(SearchMatch),
    limit: usize,
    match: SearchMatch,
) !void {
    var insertion_index: usize = 0;
    while (insertion_index < matches.items.len and
        matches.items[insertion_index].score >= match.score)
    {
        insertion_index += 1;
    }
    if (insertion_index >= limit) return;

    if (matches.items.len < limit) try matches.append(allocator, match);
    std.mem.copyBackwards(
        SearchMatch,
        matches.items[insertion_index + 1 ..],
        matches.items[insertion_index .. matches.items.len - 1],
    );
    matches.items[insertion_index] = match;
}

pub fn searchEntries(
    allocator: std.mem.Allocator,
    entries: []const cache.Entry,
    query: []const u8,
    limit: usize,
    index: *spiking.SpikingIndex,
    neighbors: []const []const u8,
    stdout: *std.Io.Writer,
) !usize {
    if (limit == 0) return 0;

    var matches: std.ArrayListUnmanaged(SearchMatch) = .empty;
    defer matches.deinit(allocator);

    for (entries) |entry| {
        const score = index.scoreLine(entry.text, query, neighbors);
        if (score == 0) continue;
        try insertSearchMatch(allocator, &matches, limit, .{ .score = score, .entry = entry });
    }

    for (matches.items) |match| {
        try stdout.print("  ⚡ [Score: {d}] [{s}:{d}] {s}\n", .{
            match.score,
            match.entry.path,
            match.entry.line_num,
            match.entry.text,
        });
    }
    return matches.items.len;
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

    const mesh_url = init.environ_map.get("FJL_MESH_URL") orelse
        "https://api.fajaede.eu/api/fjl";

    if (std.mem.eql(u8, cmd.target, "MESH")) {
        try stdout.print("⚡ FJL Engine v0.5.1 | Target: @MEM.MESH ({s}) | Query: '{s}'\n", .{
            mesh_url,
            cmd.query,
        });
        try stdout.print("🛡️  Filters actief -> Human-Only: {} | Zero-PII: {}\n\n", .{
            cmd.filter_human,
            cmd.filter_pii,
        });
        const mesh_matches = mesh.queryMesh(
            init.io,
            allocator,
            mesh_url,
            cmd.query,
            cmd.limit,
            cmd.filter_human,
            cmd.filter_pii,
            isLikelyHuman,
            redactPii,
            stdout,
        ) catch |err| {
            try stderr.print("FJL: @MEM.MESH-query mislukt ({s}).\n", .{@errorName(err)});
            try stderr.flush();
            return err;
        };
        if (mesh_matches == 0) {
            try stdout.print("ℹ️  Geen geverifieerde @MEM.MESH-resultaten gevonden voor '{s}'.\n", .{
                cmd.query,
            });
        }
        try stdout.flush();
        return;
    }

    try stdout.print("⚡ FJL Engine v0.5.1 | Target: @MEM.{s} | Path: {s} | Query: '{s}' | Limit: {d} | Mode: {s}\n", .{
        cmd.target,
        cmd.path,
        cmd.query,
        cmd.limit,
        if (cmd.spiking_mode) "spiking" else "exact",
    });
    try stdout.print("🛡️  Filters actief -> Human-Only: {} | Zero-PII: {}\n\n", .{
        cmd.filter_human,
        cmd.filter_pii,
    });

    var corpus_arena = std.heap.ArenaAllocator.init(allocator);
    defer corpus_arena.deinit();

    const corpus = loadCorpus(init.io, corpus_arena.allocator(), allocator, cmd, stderr) catch |err| {
        try stderr.print("FJL: kan map '{s}' niet doorzoeken ({s}).\n", .{
            cmd.path,
            @errorName(err),
        });
        try stderr.flush();
        return err;
    };

    if (corpus.from_cache) {
        try stdout.print("💾 Cache: HIT ({d} regels uit {s})\n", .{ corpus.entries.len, cache.file_name });
    } else if (corpus.cache_saved) {
        try stdout.print("💾 Cache: opnieuw opgebouwd ({d} regels, {s} bijgewerkt)\n", .{ corpus.entries.len, cache.file_name });
    } else {
        try stdout.print("💾 Cache: niet beschikbaar ({d} regels van schijf)\n", .{corpus.entries.len});
    }

    var index = spiking.SpikingIndex.init(allocator);
    defer index.deinit();

    if (cmd.spiking_mode) {
        for (corpus.entries) |entry| try index.ingestLine(entry.text);
    }

    var neighbor_buffer: [3][]const u8 = undefined;
    const neighbor_count = if (cmd.spiking_mode)
        try index.getActivatedNeighbors(cmd.query, &neighbor_buffer)
    else
        0;

    if (neighbor_count > 0) {
        try stdout.print("🧠 Activated Associations: ", .{});
        for (neighbor_buffer[0..neighbor_count], 0..) |neighbor, i| {
            if (i > 0) try stdout.print(", ", .{});
            try stdout.print("'{s}'", .{neighbor});
        }
        try stdout.print("\n", .{});
    }

    const matches = try searchEntries(
        allocator,
        corpus.entries,
        cmd.query,
        cmd.limit,
        &index,
        neighbor_buffer[0..neighbor_count],
        stdout,
    );

    if (matches == 0) {
        if (std.mem.eql(u8, cmd.target, "AUTO")) {
            try stdout.print("🔄 Geen lokale matches; de query wordt naar @MEM.MESH gestuurd ({s}).\n", .{
                mesh_url,
            });
            const mesh_matches = mesh.queryMesh(
                init.io,
                allocator,
                mesh_url,
                cmd.query,
                cmd.limit,
                cmd.filter_human,
                cmd.filter_pii,
                isLikelyHuman,
                redactPii,
                stdout,
            ) catch |err| {
                try stderr.print("FJL: @MEM.AUTO-fallback naar @MEM.MESH mislukt ({s}).\n", .{
                    @errorName(err),
                });
                try stderr.flush();
                return err;
            };
            if (mesh_matches == 0) {
                try stdout.print("ℹ️  Geen geverifieerde @MEM.MESH-resultaten gevonden voor '{s}'.\n", .{
                    cmd.query,
                });
            }
        } else {
            try stdout.print("ℹ️  Geen matches gevonden voor '{s}'.\n", .{cmd.query});
        }
    }
    try stdout.flush();
    try stderr.flush();
}

test {
    // Run the tests in the imported modules too.
    std.testing.refAllDecls(cache);
    std.testing.refAllDecls(mesh);
    std.testing.refAllDecls(spiking);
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
    try std.testing.expect(defaults.spiking_mode);
}

test "parseFjl accepts MESH and AUTO targets and rejects unknown targets" {
    try std.testing.expectEqualStrings(
        "MESH",
        (try parseFjl("@MEM.MESH -> QUERY duurzame haven")).target,
    );
    try std.testing.expectEqualStrings(
        "AUTO",
        (try parseFjl("@MEM.AUTO -> QUERY duurzame haven")).target,
    );
    try std.testing.expectError(
        error.InvalidTarget,
        parseFjl("@MEM.REMOTE -> QUERY duurzame haven"),
    );
}

test "parseFjl supports exact and spiking modes" {
    const exact = try parseFjl("@MEM.LOCAL -> QUERY harbor | MODE exact");
    try std.testing.expect(!exact.spiking_mode);

    const spiking_mode = try parseFjl("@MEM.LOCAL -> QUERY harbor | MODE spiking");
    try std.testing.expect(spiking_mode.spiking_mode);

    try std.testing.expectError(
        error.InvalidSyntax,
        parseFjl("@MEM.LOCAL -> QUERY harbor | MODE unknown"),
    );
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

test "parseFjl accepts REBUILD" {
    try std.testing.expect(!(try parseFjl("@MEM.LOCAL -> QUERY harbor")).rebuild_cache);
    try std.testing.expect((try parseFjl("@MEM.LOCAL -> QUERY harbor | REBUILD")).rebuild_cache);
    try std.testing.expect((try parseFjl("@MEM.AUTO -> QUERY harbor | REBUILD | LIMIT 3")).rebuild_cache);
}

test "insertSearchMatch keeps the top results in stable score order" {
    const allocator = std.testing.allocator;
    var matches: std.ArrayListUnmanaged(SearchMatch) = .empty;
    defer matches.deinit(allocator);

    const scores = [_]u32{ 40, 100, 40, 140, 100, 10 };
    for (scores, 0..) |score, i| {
        try insertSearchMatch(allocator, &matches, 4, .{
            .score = score,
            .entry = .{ .path = "notes.md", .line_num = @intCast(i + 1), .text = "" },
        });
    }

    const expected = [_][2]u32{ .{ 140, 4 }, .{ 100, 2 }, .{ 100, 5 }, .{ 40, 1 } };
    try std.testing.expectEqual(expected.len, matches.items.len);
    for (expected, matches.items) |want, got| {
        try std.testing.expectEqual(want[0], got.score);
        try std.testing.expectEqual(want[1], got.entry.line_num);
    }
}

test "loadCorpus writes, reuses and invalidates fjl.cache" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer gpa.free(path);

    try tmp.dir.writeFile(io, .{
        .sub_path = "notes.md",
        .data = "Rotterdam harbor\n\nMail fjl@example.com for tours\n",
    });

    var stderr_buf: [1024]u8 = undefined;
    var stderr = std.Io.Writer.fixed(&stderr_buf);

    var cmd = try parseFjl("@MEM.LOCAL -> QUERY harbor | FILTER no_pii");
    cmd.path = path;

    // First run: built from disk, cache written, PII redacted before caching.
    {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const corpus = try loadCorpus(io, arena.allocator(), gpa, cmd, &stderr);
        try std.testing.expect(!corpus.from_cache);
        try std.testing.expect(corpus.cache_saved);
        try std.testing.expectEqual(@as(usize, 2), corpus.entries.len);
        try std.testing.expectEqual(@as(u32, 3), corpus.entries[1].line_num);
        try std.testing.expectEqualStrings("Mail [REDACTED_EMAIL] for tours", corpus.entries[1].text);

        const bytes = try tmp.dir.readFileAlloc(io, cache.file_name, gpa, .limited(1024 * 1024));
        defer gpa.free(bytes);
        try std.testing.expect(std.mem.indexOf(u8, bytes, "example.com") == null);
    }

    // Second run: served from the cache.
    {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const corpus = try loadCorpus(io, arena.allocator(), gpa, cmd, &stderr);
        try std.testing.expect(corpus.from_cache);
        try std.testing.expectEqual(@as(usize, 2), corpus.entries.len);
        try std.testing.expectEqualStrings("Mail [REDACTED_EMAIL] for tours", corpus.entries[1].text);
    }

    // REBUILD skips the cache.
    {
        var rebuild = cmd;
        rebuild.rebuild_cache = true;
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const corpus = try loadCorpus(io, arena.allocator(), gpa, rebuild, &stderr);
        try std.testing.expect(!corpus.from_cache);
    }

    // Changed notes invalidate the cache automatically.
    try tmp.dir.writeFile(io, .{
        .sub_path = "notes.md",
        .data = "Rotterdam harbor\nNew harbor note\n",
    });
    {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const corpus = try loadCorpus(io, arena.allocator(), gpa, cmd, &stderr);
        try std.testing.expect(!corpus.from_cache);
        try std.testing.expectEqualStrings("New harbor note", corpus.entries[1].text);
    }

    // Other filters never reuse a cache built with different ones.
    {
        var unfiltered = cmd;
        unfiltered.filter_pii = false;
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const corpus = try loadCorpus(io, arena.allocator(), gpa, unfiltered, &stderr);
        try std.testing.expect(!corpus.from_cache);
    }
}
