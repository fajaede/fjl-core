const std = @import("std");

const token_delimiters = " ,.!?;:\"'()[]{}<>/\\|-_=+*&^%$#@~`";

pub const Edge = struct {
    target_hash: u64,
    weight: u32,
};

pub const SpikingIndex = struct {
    allocator: std.mem.Allocator,
    synapses: std.AutoHashMap(u64, std.ArrayListUnmanaged(Edge)),
    vocab: std.AutoHashMap(u64, []const u8),

    pub fn init(allocator: std.mem.Allocator) SpikingIndex {
        return .{
            .allocator = allocator,
            .synapses = std.AutoHashMap(u64, std.ArrayListUnmanaged(Edge)).init(allocator),
            .vocab = std.AutoHashMap(u64, []const u8).init(allocator),
        };
    }

    pub fn deinit(self: *SpikingIndex) void {
        var synapse_it = self.synapses.valueIterator();
        while (synapse_it.next()) |edges| {
            edges.deinit(self.allocator);
        }
        self.synapses.deinit();

        var vocab_it = self.vocab.valueIterator();
        while (vocab_it.next()) |word| {
            self.allocator.free(word.*);
        }
        self.vocab.deinit();
    }

    fn isStopWord(word: []const u8) bool {
        if (word.len < 4) return true;
        const stop_words = [_][]const u8{
            "voor", "naar", "over", "door", "maar", "niet", "zijn", "wordt",
            "deze", "onze", "meer", "geen", "waar", "that", "with", "from",
            "this", "have", "they", "will", "what", "when", "your", "about",
        };
        for (stop_words) |stop_word| {
            if (std.mem.eql(u8, word, stop_word)) return true;
        }
        return false;
    }

    pub fn ingestLine(self: *SpikingIndex, line: []const u8) !void {
        var lower_buf: [2048]u8 = undefined;
        const len = @min(line.len, lower_buf.len);
        for (line[0..len], 0..) |char, i| {
            lower_buf[i] = std.ascii.toLower(char);
        }

        var tokens: [32]u64 = undefined;
        var token_count: usize = 0;
        var token_it = std.mem.tokenizeAny(u8, lower_buf[0..len], token_delimiters);
        while (token_it.next()) |token| {
            if (token_count >= tokens.len) break;
            if (isStopWord(token)) continue;

            const hash = std.hash.Wyhash.hash(0, token);
            var already_present = false;
            for (tokens[0..token_count]) |existing| {
                if (existing == hash) {
                    already_present = true;
                    break;
                }
            }
            if (already_present) continue;

            tokens[token_count] = hash;
            token_count += 1;

            if (!self.vocab.contains(hash)) {
                const word_copy = try self.allocator.dupe(u8, token);
                errdefer self.allocator.free(word_copy);
                try self.vocab.put(hash, word_copy);
            }
        }

        var i: usize = 0;
        while (i < token_count) : (i += 1) {
            var j = i + 1;
            while (j < token_count) : (j += 1) {
                try self.strengthen(tokens[i], tokens[j]);
                try self.strengthen(tokens[j], tokens[i]);
            }
        }
    }

    fn strengthen(self: *SpikingIndex, from: u64, to: u64) !void {
        const entry = try self.synapses.getOrPut(from);
        if (!entry.found_existing) entry.value_ptr.* = .empty;

        for (entry.value_ptr.items) |*edge| {
            if (edge.target_hash == to) {
                if (edge.weight < std.math.maxInt(u32)) edge.weight += 1;
                return;
            }
        }

        try entry.value_ptr.append(self.allocator, .{
            .target_hash = to,
            .weight = 1,
        });
    }

    pub fn getActivatedNeighbors(
        self: *SpikingIndex,
        query: []const u8,
        out_words: [][]const u8,
    ) !usize {
        if (out_words.len == 0) return 0;

        var lower_buf: [256]u8 = undefined;
        const len = @min(query.len, lower_buf.len);
        for (query[0..len], 0..) |char, i| {
            lower_buf[i] = std.ascii.toLower(char);
        }
        var query_hashes: [32]u64 = undefined;
        var query_count: usize = 0;
        var query_it = std.mem.tokenizeAny(u8, lower_buf[0..len], token_delimiters);
        while (query_it.next()) |word| {
            if (query_count == query_hashes.len) break;
            if (isStopWord(word)) continue;

            const hash = std.hash.Wyhash.hash(0, word);
            var already_present = false;
            for (query_hashes[0..query_count]) |existing| {
                if (existing == hash) {
                    already_present = true;
                    break;
                }
            }
            if (!already_present) {
                query_hashes[query_count] = hash;
                query_count += 1;
            }
        }

        var associations = std.AutoHashMap(u64, u32).init(self.allocator);
        defer associations.deinit();

        for (query_hashes[0..query_count]) |query_hash| {
            const edges = self.synapses.get(query_hash) orelse continue;
            for (edges.items) |edge| {
                if (edge.weight < 2) continue;

                var is_query_word = false;
                for (query_hashes[0..query_count]) |candidate_query_hash| {
                    if (candidate_query_hash == edge.target_hash) {
                        is_query_word = true;
                        break;
                    }
                }
                if (is_query_word) continue;

                const entry = try associations.getOrPut(edge.target_hash);
                if (!entry.found_existing) {
                    entry.value_ptr.* = edge.weight;
                } else {
                    entry.value_ptr.* = std.math.add(
                        u32,
                        entry.value_ptr.*,
                        edge.weight,
                    ) catch std.math.maxInt(u32);
                }
            }
        }

        var used: [16]u64 = undefined;
        var found: usize = 0;
        while (found < out_words.len and found < used.len) {
            var best_weight: u32 = 1;
            var best_hash: ?u64 = null;

            var association_it = associations.iterator();
            while (association_it.next()) |entry| {
                if (entry.value_ptr.* <= best_weight) continue;
                var already_used = false;
                for (used[0..found]) |used_hash| {
                    if (used_hash == entry.key_ptr.*) {
                        already_used = true;
                        break;
                    }
                }
                if (!already_used) {
                    best_weight = entry.value_ptr.*;
                    best_hash = entry.key_ptr.*;
                }
            }

            const activated_hash = best_hash orelse break;
            const word = self.vocab.get(activated_hash) orelse break;
            used[found] = activated_hash;
            out_words[found] = word;
            found += 1;
        }
        return found;
    }

    pub fn scoreLine(
        self: *SpikingIndex,
        line: []const u8,
        query: []const u8,
        neighbors: []const []const u8,
    ) u32 {
        _ = self;
        var score: u32 = 0;
        if (std.ascii.findIgnoreCase(line, query) != null) score += 100;
        for (neighbors) |neighbor| {
            if (std.ascii.findIgnoreCase(line, neighbor) != null) score += 40;
        }
        return score;
    }
};

test "spiking index activates repeated word associations" {
    var index = SpikingIndex.init(std.testing.allocator);
    defer index.deinit();

    try index.ingestLine("Rotterdam harbor connects public transport.");
    try index.ingestLine("Rotterdam harbor has many neighborhoods.");

    var neighbors: [3][]const u8 = undefined;
    const count = try index.getActivatedNeighbors("rotterdam", &neighbors);

    try std.testing.expect(count > 0);
    try std.testing.expectEqualStrings("harbor", neighbors[0]);
    try std.testing.expectEqual(@as(u32, 140), index.scoreLine(
        "Rotterdam's harbor connects public transport.",
        "rotterdam",
        neighbors[0..count],
    ));
}

test "spiking index does not activate a single co-occurrence" {
    var index = SpikingIndex.init(std.testing.allocator);
    defer index.deinit();

    try index.ingestLine("Rotterdam harbor connects public transport.");

    var neighbors: [3][]const u8 = undefined;
    try std.testing.expectEqual(
        @as(usize, 0),
        try index.getActivatedNeighbors("rotterdam", &neighbors),
    );
}

test "spiking index activates associations for multiword queries" {
    var index = SpikingIndex.init(std.testing.allocator);
    defer index.deinit();

    try index.ingestLine("Sustainable energy improves efficiency.");
    try index.ingestLine("Sustainable energy improves efficiency.");

    var neighbors: [3][]const u8 = undefined;
    const count = try index.getActivatedNeighbors("sustainable energy", &neighbors);

    // "improves" and "efficiency" are equally strong; tie order is unspecified.
    try std.testing.expectEqual(@as(usize, 2), count);
    var saw_improves = false;
    var saw_efficiency = false;
    for (neighbors[0..count]) |word| {
        if (std.mem.eql(u8, word, "improves")) saw_improves = true;
        if (std.mem.eql(u8, word, "efficiency")) saw_efficiency = true;
    }
    try std.testing.expect(saw_improves and saw_efficiency);
}
