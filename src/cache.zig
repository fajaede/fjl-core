//! Binaire snapshot (fjl.cache) van de voorgefilterde regels in een zoekmap.
//!
//! Formaat (little-endian):
//!   "FJL5" | u8 versie | u8 filtervlaggen | u64 vingerafdruk | u32 aantal
//!   per regel: u16 padlengte | pad | u32 regelnummer | u32 tekstlengte | tekst
//!
//! De filtervlaggen en de vingerafdruk van de bronbestanden staan in de header:
//! een cache die met andere filters of uit andere bestanden is gebouwd, wordt
//! nooit gebruikt. Zo kan een ongefilterde cache geen PII lekken naar een
//! `no_pii`-query, en verouderde regels worden automatisch opnieuw opgebouwd.
const std = @import("std");

pub const file_name = "fjl.cache";
const tmp_file_name = "fjl.cache.tmp";
const magic = "FJL5";
const format_version: u8 = 1;
const header_len = magic.len + 1 + 1 + 8 + 4;
pub const max_cache_bytes = 64 * 1024 * 1024;

pub const Entry = struct {
    path: []const u8,
    line_num: u32,
    text: []const u8,
};

pub const Flags = struct {
    human_only: bool,
    no_pii: bool,

    fn toByte(flags: Flags) u8 {
        return @as(u8, @intFromBool(flags.human_only)) |
            (@as(u8, @intFromBool(flags.no_pii)) << 1);
    }
};

/// Serialiseert de regels naar het FJL5-formaat. De aanroeper bezit de buffer.
pub fn encode(
    allocator: std.mem.Allocator,
    flags: Flags,
    fingerprint: u64,
    entries: []const Entry,
) ![]u8 {
    if (entries.len > std.math.maxInt(u32)) return error.CacheTooLarge;

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    var header: [header_len]u8 = undefined;
    @memcpy(header[0..4], magic);
    header[4] = format_version;
    header[5] = flags.toByte();
    std.mem.writeInt(u64, header[6..14], fingerprint, .little);
    std.mem.writeInt(u32, header[14..18], @intCast(entries.len), .little);
    try out.appendSlice(allocator, &header);

    for (entries) |entry| {
        if (entry.path.len > std.math.maxInt(u16)) return error.CacheTooLarge;
        if (entry.text.len > std.math.maxInt(u32)) return error.CacheTooLarge;

        var len_buf: [4]u8 = undefined;
        std.mem.writeInt(u16, len_buf[0..2], @intCast(entry.path.len), .little);
        try out.appendSlice(allocator, len_buf[0..2]);
        try out.appendSlice(allocator, entry.path);
        std.mem.writeInt(u32, &len_buf, entry.line_num, .little);
        try out.appendSlice(allocator, &len_buf);
        std.mem.writeInt(u32, &len_buf, @intCast(entry.text.len), .little);
        try out.appendSlice(allocator, &len_buf);
        try out.appendSlice(allocator, entry.text);
    }

    if (out.items.len > max_cache_bytes) return error.CacheTooLarge;
    return out.toOwnedSlice(allocator);
}

/// Leest een FJL5-buffer. Geeft null terug als de cache beschadigd is, een
/// ander formaat heeft, of met andere filters of bronbestanden is gebouwd.
/// De teruggegeven regels verwijzen naar `data`: houd die in leven.
pub fn decode(
    allocator: std.mem.Allocator,
    data: []const u8,
    flags: Flags,
    fingerprint: u64,
) !?[]Entry {
    if (data.len < header_len) return null;
    if (!std.mem.eql(u8, data[0..4], magic)) return null;
    if (data[4] != format_version) return null;
    if (data[5] != flags.toByte()) return null;
    if (std.mem.readInt(u64, data[6..14], .little) != fingerprint) return null;

    const count = std.mem.readInt(u32, data[14..18], .little);
    // Elke regel neemt minstens 10 bytes in; zo blijft een vals aantal goedkoop.
    if (count > (data.len - header_len) / 10) return null;

    const entries = try allocator.alloc(Entry, count);
    errdefer allocator.free(entries);

    var pos: usize = header_len;
    for (entries) |*entry| {
        if (data.len - pos < 2) return invalid(allocator, entries);
        const path_len = std.mem.readInt(u16, data[pos..][0..2], .little);
        pos += 2;

        if (data.len - pos < @as(usize, path_len) + 8) return invalid(allocator, entries);
        const path = data[pos .. pos + path_len];
        pos += path_len;
        const line_num = std.mem.readInt(u32, data[pos..][0..4], .little);
        pos += 4;
        const text_len = std.mem.readInt(u32, data[pos..][0..4], .little);
        pos += 4;

        if (data.len - pos < text_len) return invalid(allocator, entries);
        entry.* = .{
            .path = path,
            .line_num = line_num,
            .text = data[pos .. pos + text_len],
        };
        pos += text_len;
    }

    if (pos != data.len) return invalid(allocator, entries);
    return entries;
}

fn invalid(allocator: std.mem.Allocator, entries: []Entry) ?[]Entry {
    allocator.free(entries);
    return null;
}

/// Leest fjl.cache uit `dir`. Geeft null terug als er (nog) geen bruikbaar
/// bestand is.
pub fn load(io: std.Io, allocator: std.mem.Allocator, dir: std.Io.Dir) ?[]u8 {
    return dir.readFileAlloc(io, file_name, allocator, .limited(max_cache_bytes)) catch null;
}

/// Schrijft fjl.cache atomair: eerst naar een tijdelijk bestand, dan hernoemen.
pub fn save(io: std.Io, dir: std.Io.Dir, bytes: []const u8) !void {
    try dir.writeFile(io, .{ .sub_path = tmp_file_name, .data = bytes });
    errdefer dir.deleteFile(io, tmp_file_name) catch {};
    try std.Io.Dir.rename(dir, tmp_file_name, dir, file_name, io);
}

test "cache round-trips entries" {
    const allocator = std.testing.allocator;
    const flags = Flags{ .human_only = true, .no_pii = true };
    const entries = [_]Entry{
        .{ .path = "notes.md", .line_num = 3, .text = "Rotterdam is a port city." },
        .{ .path = "sub/a.txt", .line_num = 12, .text = "" },
    };

    const bytes = try encode(allocator, flags, 42, &entries);
    defer allocator.free(bytes);

    const decoded = (try decode(allocator, bytes, flags, 42)).?;
    defer allocator.free(decoded);

    try std.testing.expectEqual(@as(usize, 2), decoded.len);
    try std.testing.expectEqualStrings("notes.md", decoded[0].path);
    try std.testing.expectEqual(@as(u32, 3), decoded[0].line_num);
    try std.testing.expectEqualStrings("Rotterdam is a port city.", decoded[0].text);
    try std.testing.expectEqualStrings("sub/a.txt", decoded[1].path);
    try std.testing.expectEqual(@as(u32, 12), decoded[1].line_num);
    try std.testing.expectEqualStrings("", decoded[1].text);
}

test "cache is rejected for other filters or a changed fingerprint" {
    const allocator = std.testing.allocator;
    const built = Flags{ .human_only = false, .no_pii = false };
    const entries = [_]Entry{
        .{ .path = "notes.md", .line_num = 5, .text = "mail fjl@example.com" },
    };

    const bytes = try encode(allocator, built, 7, &entries);
    defer allocator.free(bytes);

    // An unfiltered cache must never serve a no_pii query.
    try std.testing.expect((try decode(allocator, bytes, .{ .human_only = false, .no_pii = true }, 7)) == null);
    try std.testing.expect((try decode(allocator, bytes, .{ .human_only = true, .no_pii = false }, 7)) == null);
    try std.testing.expect((try decode(allocator, bytes, built, 8)) == null);
}

test "cache rejects truncated, padded and corrupt data" {
    const allocator = std.testing.allocator;
    const flags = Flags{ .human_only = false, .no_pii = true };
    const entries = [_]Entry{
        .{ .path = "notes.md", .line_num = 1, .text = "Rotterdam harbor" },
    };

    const bytes = try encode(allocator, flags, 1, &entries);
    defer allocator.free(bytes);

    for (0..bytes.len) |cut| {
        try std.testing.expect((try decode(allocator, bytes[0..cut], flags, 1)) == null);
    }

    const padded = try std.mem.concat(allocator, u8, &.{ bytes, "x" });
    defer allocator.free(padded);
    try std.testing.expect((try decode(allocator, padded, flags, 1)) == null);

    const bad_magic = try allocator.dupe(u8, bytes);
    defer allocator.free(bad_magic);
    bad_magic[0] = 'X';
    try std.testing.expect((try decode(allocator, bad_magic, flags, 1)) == null);

    // A huge entry count must not trigger a huge allocation.
    const bad_count = try allocator.dupe(u8, bytes);
    defer allocator.free(bad_count);
    std.mem.writeInt(u32, bad_count[14..18], std.math.maxInt(u32), .little);
    try std.testing.expect((try decode(allocator, bad_count, flags, 1)) == null);
}
