//! Generational arena allocator providing O(1) slot reuse with ABA-safe handles.

const std = @import("std");

/// Versioned handle referencing a slot inside a `GenArena`.
pub const Handle = struct {
    index: u32,
    generation: u32,
};

/// Generational arena storing values of type `T` with O(1) insert, lookup, and removal.
pub fn GenArena(comptime T: type) type {
    return struct {
        const Self = @This();

        const Slot = struct {
            generation: u32,
            occupied: bool,
            data: union {
                value: T,
                next_free: ?u32,
            },
        };

        slots: std.ArrayList(Slot) = .empty,
        free_head: ?u32 = null,
        active_count: usize = 0,

        pub const empty: Self = .{};

        /// Releases all slot storage owned by the arena.
        pub fn deinit(self: *Self, gpa: std.mem.Allocator) void {
            self.slots.deinit(gpa);
            self.* = .empty;
        }

        /// Inserts `value`, reusing a freed slot if available (with incremented generation).
        pub fn insert(self: *Self, gpa: std.mem.Allocator, value: T) !Handle {
            if (self.free_head) |free_idx| {
                const slot = &self.slots.items[free_idx];
                self.free_head = slot.data.next_free;
                slot.occupied = true;
                slot.data = .{ .value = value };
                self.active_count += 1;
                return .{ .index = free_idx, .generation = slot.generation };
            }

            const idx = std.math.cast(u32, self.slots.items.len) orelse return error.ArenaFull;
            try self.slots.append(gpa, .{
                .generation = 1,
                .occupied = true,
                .data = .{ .value = value },
            });
            self.active_count += 1;
            return .{ .index = idx, .generation = 1 };
        }

        /// Removes the entry identified by `handle`, incrementing its slot generation.
        /// Returns `false` if `handle` is out-of-bounds, already free, or has a stale generation.
        pub fn remove(self: *Self, handle: Handle) bool {
            const idx = self.validIndex(handle) orelse return false;
            const slot = &self.slots.items[idx];
            slot.occupied = false;
            slot.generation +%= 1;
            if (slot.generation == 0) slot.generation = 1;
            slot.data = .{ .next_free = self.free_head };
            self.free_head = handle.index;
            self.active_count -= 1;
            return true;
        }

        /// Returns a const pointer to the value for `handle`, or `null` if invalid/stale.
        pub fn get(self: *const Self, handle: Handle) ?*const T {
            const idx = self.validIndex(handle) orelse return null;
            return &self.slots.items[idx].data.value;
        }

        /// Returns a mutable pointer to the value for `handle`, or `null` if invalid/stale.
        pub fn getMut(self: *Self, handle: Handle) ?*T {
            const idx = self.validIndex(handle) orelse return null;
            return &self.slots.items[idx].data.value;
        }

        /// Returns `true` if `handle` refers to a currently occupied slot with matching generation.
        pub fn isValid(self: *const Self, handle: Handle) bool {
            return self.validIndex(handle) != null;
        }

        /// Returns the number of currently live entries in the arena.
        pub fn activeCount(self: *const Self) usize {
            return self.active_count;
        }

        fn validIndex(self: *const Self, handle: Handle) ?usize {
            if (handle.index >= self.slots.items.len) return null;
            const slot = &self.slots.items[handle.index];
            if (!slot.occupied or slot.generation != handle.generation) return null;
            return handle.index;
        }
    };
}

// ---------------------------------------------------------------------------
// Unit tests
// ---------------------------------------------------------------------------

test "GenArena insert, get, getMut, remove, and activeCount" {
    const gpa = std.testing.allocator;
    var arena = GenArena(u64).empty;
    defer arena.deinit(gpa);

    try std.testing.expectEqual(@as(usize, 0), arena.activeCount());

    const h0 = try arena.insert(gpa, 100);
    const h1 = try arena.insert(gpa, 200);
    try std.testing.expectEqual(@as(usize, 2), arena.activeCount());
    try std.testing.expect(arena.isValid(h0));
    try std.testing.expect(arena.isValid(h1));
    try std.testing.expectEqual(@as(u64, 100), arena.get(h0).?.*);
    try std.testing.expectEqual(@as(u64, 200), arena.get(h1).?.*);

    arena.getMut(h0).?.* = 150;
    try std.testing.expectEqual(@as(u64, 150), arena.get(h0).?.*);

    try std.testing.expect(arena.remove(h0));
    try std.testing.expectEqual(@as(usize, 1), arena.activeCount());
    try std.testing.expect(!arena.isValid(h0));
    try std.testing.expectEqual(@as(?*const u64, null), arena.get(h0));
    try std.testing.expectEqual(@as(?*u64, null), arena.getMut(h0));
    // Double remove must fail.
    try std.testing.expect(!arena.remove(h0));
    try std.testing.expectEqual(@as(usize, 1), arena.activeCount());
}

test "GenArena slot reuse increments generation and rejects stale handles" {
    const gpa = std.testing.allocator;
    var arena = GenArena([]const u8).empty;
    defer arena.deinit(gpa);

    const h0 = try arena.insert(gpa, "first");
    const h1 = try arena.insert(gpa, "second");
    try std.testing.expect(arena.remove(h0));

    // Reusing freed slot 0 must produce a new generation.
    const h0_reused = try arena.insert(gpa, "reused");
    try std.testing.expectEqual(h0.index, h0_reused.index);
    try std.testing.expect(h0_reused.generation != h0.generation);
    try std.testing.expectEqual(@as(usize, 2), arena.activeCount());

    // Old handle h0 must remain invalid even though slot 0 is occupied again.
    try std.testing.expect(!arena.isValid(h0));
    try std.testing.expectEqual(@as(?*const []const u8, null), arena.get(h0));
    try std.testing.expect(!arena.remove(h0));

    // New handle and untouched handle h1 remain valid.
    try std.testing.expect(arena.isValid(h0_reused));
    try std.testing.expectEqualStrings("reused", arena.get(h0_reused).?.*);
    try std.testing.expectEqualStrings("second", arena.get(h1).?.*);

    // Out-of-bounds and zero-generation handles must be rejected.
    const oob = Handle{ .index = 999, .generation = 1 };
    const zero_gen = Handle{ .index = h1.index, .generation = 0 };
    try std.testing.expect(!arena.isValid(oob));
    try std.testing.expect(!arena.isValid(zero_gen));
    try std.testing.expect(!arena.remove(oob));
    try std.testing.expect(!arena.remove(zero_gen));
}

test "GenArena multiple free-list cycles reuse all freed slots" {
    const gpa = std.testing.allocator;
    var arena = GenArena(i32).empty;
    defer arena.deinit(gpa);

    var handles: [5]Handle = undefined;
    for (0..5) |i| {
        handles[i] = try arena.insert(gpa, @intCast(i * 10));
    }
    try std.testing.expectEqual(@as(usize, 5), arena.activeCount());

    // Remove indices 1, 3, 0.
    try std.testing.expect(arena.remove(handles[1]));
    try std.testing.expect(arena.remove(handles[3]));
    try std.testing.expect(arena.remove(handles[0]));
    try std.testing.expectEqual(@as(usize, 2), arena.activeCount());

    // Insert 3 new items; they must reuse slots without growing `slots.items.len`.
    const slot_cap_before = arena.slots.items.len;
    const n0 = try arena.insert(gpa, 100);
    const n1 = try arena.insert(gpa, 200);
    const n2 = try arena.insert(gpa, 300);
    try std.testing.expectEqual(slot_cap_before, arena.slots.items.len);
    try std.testing.expectEqual(@as(usize, 5), arena.activeCount());

    try std.testing.expect(!arena.isValid(handles[0]));
    try std.testing.expect(!arena.isValid(handles[1]));
    try std.testing.expect(!arena.isValid(handles[3]));
    try std.testing.expectEqual(@as(i32, 100), arena.get(n0).?.*);
    try std.testing.expectEqual(@as(i32, 200), arena.get(n1).?.*);
    try std.testing.expectEqual(@as(i32, 300), arena.get(n2).?.*);
}
