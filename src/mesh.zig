const std = @import("std");

const max_query_bytes = 200;
const max_response_bytes = 64 * 1024;
const max_remote_results = 10;

pub const MeshResult = struct {
    title: []const u8,
    url: []const u8,
    snippet: []const u8,
    human_score: ?f64 = null,
};

const MeshResponse = struct {
    source: []const u8,
    results: []MeshResult,
};

const MeshRequest = struct {
    query: []const u8,
    filters: []const []const u8,
    limit: usize,
};

fn makeRequestPayload(
    allocator: std.mem.Allocator,
    query: []const u8,
    limit: usize,
    filter_human: bool,
    filter_pii: bool,
) ![]u8 {
    if (query.len == 0 or query.len > max_query_bytes) return error.InvalidMeshQuery;

    var filters: [2][]const u8 = undefined;
    var filter_count: usize = 0;
    if (filter_human) {
        filters[filter_count] = "human_only";
        filter_count += 1;
    }
    if (filter_pii) {
        filters[filter_count] = "no_pii";
        filter_count += 1;
    }

    const request = MeshRequest{
        .query = query,
        .filters = filters[0..filter_count],
        .limit = @min(limit, max_remote_results),
    };
    return std.json.Stringify.valueAlloc(allocator, request, .{});
}

fn writeSafe(writer: *std.Io.Writer, text: []const u8) !void {
    var start: usize = 0;
    for (text, 0..) |byte, index| {
        if (byte < 0x20 and byte != '\t') {
            try writer.writeAll(text[start..index]);
            start = index + 1;
        }
    }
    try writer.writeAll(text[start..]);
}

fn isHttpUrl(url: []const u8) bool {
    return std.mem.startsWith(u8, url, "https://") or
        std.mem.startsWith(u8, url, "http://");
}

fn writeResults(
    allocator: std.mem.Allocator,
    response: MeshResponse,
    limit: usize,
    filter_human: bool,
    filter_pii: bool,
    human_fn: *const fn ([]const u8) bool,
    pii_fn: *const fn (std.mem.Allocator, []const u8) anyerror![]u8,
    stdout: *std.Io.Writer,
) !usize {
    var shown: usize = 0;
    for (response.results) |item| {
        if (shown >= limit) break;
        if (!isHttpUrl(item.url)) continue;
        if (filter_human and (!human_fn(item.title) or !human_fn(item.snippet))) continue;

        try stdout.writeAll("  🌐 [MESH | ");
        try writeSafe(stdout, response.source);
        try stdout.writeAll("] ");

        if (filter_pii) {
            const title = try pii_fn(allocator, item.title);
            defer allocator.free(title);
            try writeSafe(stdout, title);
        } else {
            try writeSafe(stdout, item.title);
        }

        try stdout.writeAll("\n     ↳ ");
        if (filter_pii) {
            const snippet = try pii_fn(allocator, item.snippet);
            defer allocator.free(snippet);
            try writeSafe(stdout, snippet);
        } else {
            try writeSafe(stdout, item.snippet);
        }
        try stdout.writeAll(" (");

        if (filter_pii) {
            const url = try pii_fn(allocator, item.url);
            defer allocator.free(url);
            try writeSafe(stdout, url);
        } else {
            try writeSafe(stdout, item.url);
        }
        try stdout.writeAll(")\n");
        shown += 1;
    }
    return shown;
}

pub fn queryMesh(
    io: std.Io,
    allocator: std.mem.Allocator,
    endpoint_url: []const u8,
    query: []const u8,
    limit: usize,
    filter_human: bool,
    filter_pii: bool,
    human_fn: *const fn ([]const u8) bool,
    pii_fn: *const fn (std.mem.Allocator, []const u8) anyerror![]u8,
    stdout: *std.Io.Writer,
) !usize {
    if (limit == 0) return 0;

    const payload = try makeRequestPayload(
        allocator,
        query,
        limit,
        filter_human,
        filter_pii,
    );
    defer allocator.free(payload);

    var client = std.http.Client{
        .allocator = allocator,
        .io = io,
    };
    defer client.deinit();

    const headers = [_]std.http.Header{
        .{ .name = "Content-Type", .value = "application/json" },
        .{ .name = "User-Agent", .value = "fjl-core/0.4.0" },
    };
    var response_buffer: [max_response_bytes]u8 = undefined;
    var response_writer = std.Io.Writer.fixed(&response_buffer);
    const result = try client.fetch(.{
        .location = .{ .url = endpoint_url },
        .method = .POST,
        .payload = payload,
        .extra_headers = &headers,
        .response_writer = &response_writer,
    });

    if (result.status != .ok) {
        try stdout.print("⚠️  @MEM.MESH gaf HTTP-status {d} terug.\n", .{
            @backingInt(result.status),
        });
        return error.MeshHttpStatus;
    }

    const parsed = std.json.parseFromSlice(
        MeshResponse,
        allocator,
        response_writer.buffered(),
        .{ .ignore_unknown_fields = true },
    ) catch return error.InvalidMeshResponse;
    defer parsed.deinit();

    return writeResults(
        allocator,
        parsed.value,
        @min(limit, max_remote_results),
        filter_human,
        filter_pii,
        human_fn,
        pii_fn,
        stdout,
    );
}

test "mesh request JSON escapes query and includes requested filters" {
    const payload = try makeRequestPayload(
        std.testing.allocator,
        "quote \" and slash \\",
        25,
        true,
        true,
    );
    defer std.testing.allocator.free(payload);

    const ParsedRequest = struct {
        query: []const u8,
        filters: [][]const u8,
        limit: usize,
    };
    const parsed = try std.json.parseFromSlice(
        ParsedRequest,
        std.testing.allocator,
        payload,
        .{},
    );
    defer parsed.deinit();

    try std.testing.expectEqualStrings("quote \" and slash \\", parsed.value.query);
    try std.testing.expectEqual(@as(usize, 10), parsed.value.limit);
    try std.testing.expectEqual(@as(usize, 2), parsed.value.filters.len);
    try std.testing.expectEqualStrings("human_only", parsed.value.filters[0]);
    try std.testing.expectEqualStrings("no_pii", parsed.value.filters[1]);
}

test "mesh request rejects empty and oversized queries" {
    try std.testing.expectError(
        error.InvalidMeshQuery,
        makeRequestPayload(std.testing.allocator, "", 3, false, false),
    );

    const oversized = try std.testing.allocator.alloc(u8, max_query_bytes + 1);
    defer std.testing.allocator.free(oversized);
    @memset(oversized, 'x');
    try std.testing.expectError(
        error.InvalidMeshQuery,
        makeRequestPayload(std.testing.allocator, oversized, 3, false, false),
    );
}

test "mesh results apply human_only, no_pii and URL checks locally" {
    const filters = @import("main.zig");
    var results = [_]MeshResult{
        .{
            .title = "Haven Rotterdam",
            .url = "https://example.eu/haven",
            .snippet = "Contact via haven@example.com voor rondleidingen langs de kades.",
        },
        .{
            .title = "AI-tekst",
            .url = "https://example.eu/ai",
            .snippet = "This fosters a sense of community.",
        },
        .{
            .title = "Geen http",
            .url = "javascript:alert(1)",
            .snippet = "Rotterdam's harbor connects many neighborhoods.",
        },
    };
    const response = MeshResponse{ .source = "test-index", .results = &results };

    var buffer: [4096]u8 = undefined;

    // Filters on: AI text and non-http URLs are dropped, email is redacted.
    var writer = std.Io.Writer.fixed(&buffer);
    const shown = try writeResults(
        std.testing.allocator,
        response,
        10,
        true,
        true,
        filters.isLikelyHuman,
        filters.redactPii,
        &writer,
    );
    const out = writer.buffered();
    try std.testing.expectEqual(@as(usize, 1), shown);
    try std.testing.expect(std.mem.indexOf(u8, out, "Haven Rotterdam") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "[REDACTED_EMAIL]") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "haven@example.com") == null);
    try std.testing.expect(std.mem.indexOf(u8, out, "AI-tekst") == null);
    try std.testing.expect(std.mem.indexOf(u8, out, "javascript:") == null);

    // Filters off: AI text passes, email stays, non-http URL is still dropped.
    var writer_off = std.Io.Writer.fixed(&buffer);
    const shown_off = try writeResults(
        std.testing.allocator,
        response,
        10,
        false,
        false,
        filters.isLikelyHuman,
        filters.redactPii,
        &writer_off,
    );
    const out_off = writer_off.buffered();
    try std.testing.expectEqual(@as(usize, 2), shown_off);
    try std.testing.expect(std.mem.indexOf(u8, out_off, "haven@example.com") != null);
    try std.testing.expect(std.mem.indexOf(u8, out_off, "AI-tekst") != null);
    try std.testing.expect(std.mem.indexOf(u8, out_off, "javascript:") == null);
}

test "mesh response accepts optional score and ignores extra fields" {
    const body =
        \\{"source":"fajaede.eu-eu-index","results":[{"title":"Titel","url":"https://example.eu","snippet":"Tekst","human_score":0.98,"extra":"ignored"}]}
    ;
    const parsed = try std.json.parseFromSlice(
        MeshResponse,
        std.testing.allocator,
        body,
        .{ .ignore_unknown_fields = true },
    );
    defer parsed.deinit();

    try std.testing.expectEqualStrings("fajaede.eu-eu-index", parsed.value.source);
    try std.testing.expectEqual(@as(usize, 1), parsed.value.results.len);
    try std.testing.expectEqual(@as(?f64, 0.98), parsed.value.results[0].human_score);
}
