//! Reproduceerbare benchmark van de echte FJL-code: `zig build bench -Doptimize=ReleaseFast`.
//!
//! Meet de functies die `fjl` zelf gebruikt (parser, filters, cache, spiking-index),
//! geen nagebouwde varianten. De testnotities worden gegenereerd in een nieuwe, unieke
//! map onder .zig-cache/ en alleen die map wordt na afloop verwijderd.
const std = @import("std");
const builtin = @import("builtin");
const fjl = @import("main.zig");
const cache = @import("cache.zig");
const spiking = @import("spiking.zig");

const file_count = 20;
const lines_per_file = 50;
const samples = 9;

const Stats = struct {
    median_ns: f64,
    min_ns: f64,
};

fn nowNs(io: std.Io) i96 {
    return std.Io.Clock.awake.now(io).nanoseconds;
}

/// Draait `func` eerst één keer als opwarmronde, daarna `samples` keer `iters` iteraties.
/// Geeft mediaan en minimum per iteratie terug.
fn measure(io: std.Io, iters: usize, ctx: anytype, comptime func: fn (@TypeOf(ctx)) anyerror!void) !Stats {
    try func(ctx);

    var per_iter: [samples]f64 = undefined;
    for (&per_iter) |*slot| {
        const start = nowNs(io);
        for (0..iters) |_| try func(ctx);
        const elapsed: f64 = @floatFromInt(nowNs(io) - start);
        slot.* = elapsed / @as(f64, @floatFromInt(iters));
    }
    std.mem.sort(f64, &per_iter, {}, std.sort.asc(f64));
    return .{ .median_ns = per_iter[samples / 2], .min_ns = per_iter[0] };
}

fn formatDuration(buf: []u8, ns: f64) []const u8 {
    if (ns < 1_000) return std.fmt.bufPrint(buf, "{d:.0} ns", .{ns}) catch "?";
    if (ns < 1_000_000) return std.fmt.bufPrint(buf, "{d:.1} µs", .{ns / 1_000}) catch "?";
    return std.fmt.bufPrint(buf, "{d:.2} ms", .{ns / 1_000_000}) catch "?";
}

fn printRow(out: *std.Io.Writer, name: []const u8, stats: Stats, throughput: []const u8) !void {
    var median_buf: [32]u8 = undefined;
    var min_buf: [32]u8 = undefined;
    try out.print("| {s} | {s} | {s} | {s} |\n", .{
        name,
        formatDuration(&median_buf, stats.median_ns),
        formatDuration(&min_buf, stats.min_ns),
        throughput,
    });
}

// Deterministische, gevarieerde testregels. Alleen example.com-adressen en
// nep-nummers, zodat de PII-filter echt werk heeft zonder echte gegevens.
const subjects = [_][]const u8{ "Rotterdam harbor", "The Maasvlakte terminal", "Our hydrogen pilot", "The tram depot", "Dock 7 crane", "The river ferry", "Delfshaven lab", "Waalhaven storage" };
const verbs = [_][]const u8{ "reported", "measured", "logged", "flagged", "recorded", "checked" };
const objects = [_][]const u8{ "steady pipeline pressure", "late container arrivals", "lower energy use", "a cooling fault", "higher tide levels", "new berth schedules", "quiet night shifts" };

fn writeLine(w: *std.Io.Writer, file_idx: usize, line_idx: usize) !void {
    const n = file_idx * lines_per_file + line_idx;
    if (n % 11 == 0) {
        // AI-cliché: wordt door human_only weggefilterd.
        try w.print("In conclusion, this fosters a sense of community around note {d}.\n", .{n});
    } else if (n % 7 == 0) {
        try w.print("Contact engineer{d}@example.com or +31 6 0000 {d:0>4} about shift {d}.\n", .{ n, n % 10_000, n });
    } else {
        try w.print("{s} {s} {s} during shift {d} on week {d}.\n", .{
            subjects[n % subjects.len],
            verbs[(n / 3) % verbs.len],
            objects[(n / 5) % objects.len],
            n,
            n % 52,
        });
    }
}

fn generateNotes(io: std.Io, dir: std.Io.Dir) !usize {
    var bytes: usize = 0;
    for (0..file_count) |f| {
        var name_buf: [32]u8 = undefined;
        const name = try std.fmt.bufPrint(&name_buf, "note_{d:0>2}.md", .{f});
        var content: std.Io.Writer.Allocating = .init(std.heap.page_allocator);
        defer content.deinit();
        for (0..lines_per_file) |l| try writeLine(&content.writer, f, l);
        bytes += content.written().len;
        try dir.writeFile(io, .{ .sub_path = name, .data = content.written() });
    }
    return bytes;
}

const ParseCtx = struct {
    query: []const u8,
};

fn benchParse(ctx: ParseCtx) anyerror!void {
    const cmd = try fjl.parseFjl(ctx.query);
    std.mem.doNotOptimizeAway(cmd.limit);
}

const FilterCtx = struct {
    allocator: std.mem.Allocator,
    lines: []const []const u8,
};

fn benchFilter(ctx: FilterCtx) anyerror!void {
    var kept: usize = 0;
    for (ctx.lines) |line| {
        if (!fjl.isLikelyHuman(line)) continue;
        const clean = try fjl.redactPii(ctx.allocator, line);
        kept += clean.len;
        ctx.allocator.free(clean);
    }
    std.mem.doNotOptimizeAway(kept);
}

const CorpusCtx = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    cmd: fjl.FjlCommand,
    sink: *std.Io.Writer,
};

fn benchLoadCorpus(ctx: CorpusCtx) anyerror!void {
    var arena = std.heap.ArenaAllocator.init(ctx.allocator);
    defer arena.deinit();
    const corpus = try fjl.loadCorpus(ctx.io, arena.allocator(), ctx.allocator, ctx.cmd, ctx.sink);
    if (corpus.from_cache == ctx.cmd.rebuild_cache) return error.UnexpectedCacheState;
    std.mem.doNotOptimizeAway(corpus.entries.len);
}

/// Volledige lokale query zoals `fjl` hem uitvoert: cache laden, spiking-index
/// opbouwen, buren activeren, regels scoren en de top-5 formatteren.
fn benchFullQuery(ctx: CorpusCtx) anyerror!void {
    var arena = std.heap.ArenaAllocator.init(ctx.allocator);
    defer arena.deinit();
    const corpus = try fjl.loadCorpus(ctx.io, arena.allocator(), ctx.allocator, ctx.cmd, ctx.sink);

    var index = spiking.SpikingIndex.init(ctx.allocator);
    defer index.deinit();
    for (corpus.entries) |entry| try index.ingestLine(entry.text);

    var neighbors: [3][]const u8 = undefined;
    const count = try index.getActivatedNeighbors(ctx.cmd.query, &neighbors);
    const found = try fjl.searchEntries(ctx.allocator, corpus.entries, ctx.cmd.query, ctx.cmd.limit, &index, neighbors[0..count], ctx.sink);
    std.mem.doNotOptimizeAway(found);
}

const SpikingCtx = struct {
    allocator: std.mem.Allocator,
    entries: []const cache.Entry,
    query: []const u8,
};

fn benchSpiking(ctx: SpikingCtx) anyerror!void {
    var index = spiking.SpikingIndex.init(ctx.allocator);
    defer index.deinit();
    for (ctx.entries) |entry| try index.ingestLine(entry.text);
    var neighbors: [3][]const u8 = undefined;
    std.mem.doNotOptimizeAway(try index.getActivatedNeighbors(ctx.query, &neighbors));
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const allocator = init.gpa;

    var stdout_buffer: [4096]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writerStreaming(io, &stdout_buffer);
    const out = &stdout_writer.interface;
    defer out.flush() catch {};

    var discard_buffer: [256]u8 = undefined;
    var discard: std.Io.Writer.Discarding = .init(&discard_buffer);
    const sink = &discard.writer;

    // Unieke map; createDir faalt als hij al bestaat, dus we ruimen nooit iets
    // op dat we niet zelf hebben aangemaakt.
    var random_bytes: [8]u8 = undefined;
    io.random(&random_bytes);
    var path_buf: [64]u8 = undefined;
    const bench_path = try std.fmt.bufPrint(&path_buf, ".zig-cache/fjl-bench-{x}", .{&random_bytes});
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, ".zig-cache");
    try cwd.createDir(io, bench_path, .default_dir);
    defer cwd.deleteTree(io, bench_path) catch {};

    var bench_dir = try cwd.openDir(io, bench_path, .{ .iterate = true });
    defer bench_dir.close(io);
    const corpus_bytes = try generateNotes(io, bench_dir);
    const total_lines = file_count * lines_per_file;

    try out.print("\n## FJL Core benchmark\n\n", .{});
    try out.print("Zig {s} · {s}-{s} · {s} · {d} files, {d} lines, {d} KiB · median and best of {d} samples\n\n", .{
        builtin.zig_version_string,
        @tagName(builtin.os.tag),
        @tagName(builtin.cpu.arch),
        @tagName(builtin.mode),
        file_count,
        total_lines,
        corpus_bytes / 1024,
        samples,
    });
    if (builtin.mode == .debug) {
        try out.print("> ⚠️ Debug build: numbers are not representative. Use -Doptimize=ReleaseFast.\n\n", .{});
    }
    try out.print("| Workload | Median | Best | Throughput |\n| :--- | ---: | ---: | ---: |\n", .{});

    // 1. Parser
    {
        const query = "@MEM.AUTO -> QUERY \"sustainable energy\" | PATH \"./docs\" | FILTER human_only, no_pii | MODE spiking | LIMIT 5";
        const stats = try measure(io, 100_000, ParseCtx{ .query = query }, benchParse);
        var tp: [48]u8 = undefined;
        try printRow(out, "Parse FJL command", stats, try std.fmt.bufPrint(&tp, "{d:.1} M cmd/s", .{1_000.0 / stats.median_ns}));
    }

    // 2. Filters op alle regels (human_only + no_pii)
    {
        var lines: std.ArrayList([]const u8) = .empty;
        defer lines.deinit(allocator);
        var content: std.Io.Writer.Allocating = .init(allocator);
        defer content.deinit();
        for (0..file_count) |f| for (0..lines_per_file) |l| try writeLine(&content.writer, f, l);
        var it = std.mem.splitScalar(u8, content.written(), '\n');
        while (it.next()) |line| if (line.len > 0) try lines.append(allocator, line);

        const stats = try measure(io, 20, FilterCtx{ .allocator = allocator, .lines = lines.items }, benchFilter);
        var name: [64]u8 = undefined;
        var tp: [48]u8 = undefined;
        const mb_per_s = @as(f64, @floatFromInt(corpus_bytes)) / stats.median_ns * 1_000.0;
        try printRow(out, try std.fmt.bufPrint(&name, "Filter {d} lines (human_only + no_pii)", .{total_lines}), stats, try std.fmt.bufPrint(&tp, "{d:.0} MB/s", .{mb_per_s}));
    }

    var cmd = try fjl.parseFjl("@MEM.LOCAL -> QUERY \"hydrogen\" | FILTER human_only, no_pii | LIMIT 5");
    cmd.path = bench_path;

    // 3. Cache opbouwen versus cache-hit (echte loadCorpus, echte fjl.cache)
    {
        var rebuild = cmd;
        rebuild.rebuild_cache = true;
        const stats = try measure(io, 5, CorpusCtx{ .io = io, .allocator = allocator, .cmd = rebuild, .sink = sink }, benchLoadCorpus);
        var name: [64]u8 = undefined;
        try printRow(out, try std.fmt.bufPrint(&name, "Load corpus: rebuild from {d} files", .{file_count}), stats, "—");
    }
    {
        const stats = try measure(io, 20, CorpusCtx{ .io = io, .allocator = allocator, .cmd = cmd, .sink = sink }, benchLoadCorpus);
        try printRow(out, "Load corpus: fjl.cache hit", stats, "—");
    }

    // 4. Spiking-index opbouwen + associaties activeren
    {
        var arena = std.heap.ArenaAllocator.init(allocator);
        defer arena.deinit();
        const corpus = try fjl.loadCorpus(io, arena.allocator(), allocator, cmd, sink);
        const stats = try measure(io, 20, SpikingCtx{ .allocator = allocator, .entries = corpus.entries, .query = cmd.query }, benchSpiking);
        var name: [64]u8 = undefined;
        try printRow(out, try std.fmt.bufPrint(&name, "Spiking index ({d} lines) + activation", .{corpus.entries.len}), stats, "—");
    }

    // 5. Volledige lokale query, in-process (zonder procesopstart)
    {
        const stats = try measure(io, 20, CorpusCtx{ .io = io, .allocator = allocator, .cmd = cmd, .sink = sink }, benchFullQuery);
        try printRow(out, "Full local query (cache hit, top 5)", stats, "—");
    }

    try out.print(
        \\
        \\Notes: the OS file cache is warm after the first run, so "rebuild" measures
        \\reading + filtering + writing, not cold-disk latency. Process start-up time
        \\is not included. Numbers depend on your machine.
        \\
        \\
    , .{});
}
