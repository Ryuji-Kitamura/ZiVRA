//! Turns a BudouX model (`assets/budoux/ja.json`) into a Zig source file of
//! sorted lookup tables, at build time (023 research R9).
//!
//! Usage: budoux_table <model.json> <out.zig>
//!
//! The output declares one sorted `[]const Entry` per feature group of the
//! model (`UW1`..`UW6`, `BW1`..`BW3`, `TW1`..`TW4`) and `total_score`, the
//! sum of every score in the model, which `parse_boundaries` subtracts.

const std = @import("std");

const groups = [_][]const u8{ "UW1", "UW2", "UW3", "UW4", "UW5", "UW6", "BW1", "BW2", "BW3", "TW1", "TW2", "TW3", "TW4" };

const Pair = struct {
    key: []const u8,
    score: i64,

    fn lessThan(_: void, a: Pair, b: Pair) bool {
        return std.mem.lessThan(u8, a.key, b.key);
    }
};

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 3) {
        std.debug.print("usage: budoux_table <model.json> <out.zig>\n", .{});
        return 2;
    }
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, args[1], arena, .limited(1 << 20));
    const out = try render(arena, bytes);
    var file = try std.Io.Dir.cwd().createFile(io, args[2], .{ .truncate = true });
    defer file.close(io);
    try file.writeStreamingAll(io, out);
    return 0;
}

/// The Zig source for the model `json`.
fn render(arena: std.mem.Allocator, json: []const u8) ![]u8 {
    const root = try std.json.parseFromSliceLeaky(std.json.Value, arena, json, .{});
    if (root != .object) return error.ModelNotAnObject;
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena,
        \\//! Generated from assets/budoux/ja.json by tools/budoux_table.zig. Do not edit.
        \\
        \\pub const Entry = struct { key: []const u8, score: i32 };
        \\
    );
    var total: i64 = 0;
    for (groups) |name| {
        var pairs: std.ArrayList(Pair) = .empty;
        if (root.object.get(name)) |group| {
            if (group != .object) return error.GroupNotAnObject;
            var it = group.object.iterator();
            while (it.next()) |kv| {
                const score: i64 = switch (kv.value_ptr.*) {
                    .integer => |v| v,
                    else => return error.ScoreNotAnInteger,
                };
                total += score;
                try pairs.append(arena, .{ .key = kv.key_ptr.*, .score = score });
            }
        }
        std.mem.sort(Pair, pairs.items, {}, Pair.lessThan);
        try out.print(arena, "pub const {s} = [_]Entry{{\n", .{name});
        for (pairs.items) |p| {
            try out.appendSlice(arena, "    .{ .key = \"");
            for (p.key) |c| try out.print(arena, "\\x{x:0>2}", .{c});
            try out.print(arena, "\", .score = {d} }},\n", .{p.score});
        }
        try out.appendSlice(arena, "};\n");
    }
    try out.print(arena, "pub const total_score: i64 = {d};\n", .{total});
    return out.items;
}

test "render sorts each group by key bytes and sums every score" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const src = try render(arena_state.allocator(), "{\"UW1\":{\"b\":2,\"a\":-5},\"TW4\":{\"xyz\":7}}");
    try std.testing.expect(std.mem.indexOf(u8, src, "pub const UW1 = [_]Entry{\n    .{ .key = \"\\x61\", .score = -5 },\n    .{ .key = \"\\x62\", .score = 2 },\n};") != null);
    try std.testing.expect(std.mem.indexOf(u8, src, "pub const UW2 = [_]Entry{\n};") != null);
    try std.testing.expect(std.mem.indexOf(u8, src, "pub const total_score: i64 = 4;") != null);
}
