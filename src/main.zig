const std = @import("std");

/// Struct die een geparste FJL-opdracht vasthoudt
pub const FjlCommand = struct {
    target: []const u8,
    query: []const u8,
    filter_human: bool,
    filter_pii: bool,
    limit: usize,
};

/// Fouttypes voor de FJL Parser
pub const ParseError = error{
    InvalidSyntax,
    MissingTarget,
    MissingQuery,
};

/// De FJL Taal-Parser: zet ruwe FJL-tekst om in een gestructureerde opdracht
pub fn parseFjl(input: []const u8) ParseError!FjlCommand {
    var cmd = FjlCommand{
        .target = "LOCAL",
        .query = "",
        .filter_human = false,
        .filter_pii = false,
        .limit = 10,
    };

    // Stap 1: Splits target (@MEM.LOCAL) van de rest via '->'
    var arrow_it = std.mem.splitSequence(u8, input, "->");
    const target_part = std.mem.trim(u8, arrow_it.next() orelse return ParseError.MissingTarget, " ");
    const rest_part = std.mem.trim(u8, arrow_it.next() orelse return ParseError.InvalidSyntax, " ");

    if (!std.mem.startsWith(u8, target_part, "@MEM.")) {
        return ParseError.MissingTarget;
    }
    cmd.target = target_part[5..];

    // Stap 2: Splits de pijplijn-onderdelen via '|'
    var pipe_it = std.mem.splitScalar(u8, rest_part, '|');
    while (pipe_it.next()) |raw_segment| {
        const segment = std.mem.trim(u8, raw_segment, " ");

        if (std.mem.startsWith(u8, segment, "QUERY ")) {
            const q_raw = std.mem.trim(u8, segment[6..], " \"'");
            cmd.query = q_raw;
        } else if (std.mem.startsWith(u8, segment, "FILTER ")) {
            const filters = segment[7..];
            if (std.mem.indexOf(u8, filters, "human_only") != null) {
                cmd.filter_human = true;
            }
            if (std.mem.indexOf(u8, filters, "no_pii") != null) {
                cmd.filter_pii = true;
            }
        } else if (std.mem.startsWith(u8, segment, "LIMIT ")) {
            const num_str = std.mem.trim(u8, segment[6..], " ");
            cmd.limit = std.fmt.parseInt(usize, num_str, 10) catch 10;
        }
    }

    if (cmd.query.len == 0) return ParseError.MissingQuery;
    return cmd;
}

/// Snelle heuristische check tegen standaard AI-slop patronen
pub fn isLikelyHuman(text: []const u8) bool {
    const ai_markers = [_][]const u8{
        "delve into",
        "in conclusion,",
        "it is important to note",
        "as an ai language model",
        "testament to",
        "tapestry of",
    };

    var lower_buf: [2048]u8 = undefined;
    const len = @min(text.len, lower_buf.len);
    for (text[0..len], 0..) |c, i| {
        lower_buf[i] = std.ascii.toLower(c);
    }
    const lower_slice = lower_buf[0..len];

    for (ai_markers) |marker| {
        if (std.mem.indexOf(u8, lower_slice, marker) != null) {
            return false;
        }
    }
    return true;
}

/// Lokale Privacy Cleaner: maskeert e-mailadressen direct in het geheugen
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

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;

    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, allocator);
    defer args.deinit();
    _ = args.next();

    var stdout_buffer: [1024]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writerStreaming(init.io, &stdout_buffer);
    const stdout = &stdout_writer.interface;

    // Standaard voorbeeldquery als er geen argument wordt meegegeven
    const raw_fjl = args.next() orelse
        "@MEM.LOCAL -> QUERY \"rotterdam\" | FILTER human_only, no_pii | LIMIT 5";

    const cmd = parseFjl(raw_fjl) catch |err| {
        try stdout.print("❌ FJL Syntax Error: {s}\n", .{@errorName(err)});
        try stdout.flush();
        return;
    };

    try stdout.print("⚡ FJL Engine v0.1 | Target: {s} | Query: '{s}' | Limit: {d}\n", .{
        cmd.target,
        cmd.query,
        cmd.limit,
    });
    try stdout.print("🛡️  Filters actief -> Human-Only: {} | Zero-PII: {}\n\n", .{
        cmd.filter_human,
        cmd.filter_pii,
    });

    // Voorbeeld lokale geheugenbank om direct te testen
    const sample_memory = [_][]const u8{
        "Havenbedrijf Rotterdam investeert in groene waterstof. Contact: info@haven-voorbeeld.nl",
        "In conclusion, it is important to note that Rotterdam is a tapestry of innovation.",
        "Lokale energiecoöperatie in Kralingen start nieuw zonneproject voor bewoners.",
    };

    var matches: usize = 0;
    for (sample_memory) |entry| {
        if (matches >= cmd.limit) break;

        // 1. Check zoekterm (case-insensitive)
        if (std.ascii.findIgnoreCase(entry, cmd.query) == null) continue;

        // 2. Pas Human-Only filter toe
        if (cmd.filter_human and !isLikelyHuman(entry)) continue;

        // 3. Pas Privacy (PII) filter toe
        if (cmd.filter_pii) {
            const clean = try redactPii(allocator, entry);
            defer allocator.free(clean);
            try stdout.print("  ✅ [MATCH] {s}\n", .{clean});
        } else {
            try stdout.print("  ✅ [MATCH] {s}\n", .{entry});
        }
        matches += 1;
    }
    try stdout.flush();
}
