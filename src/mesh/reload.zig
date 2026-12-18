//! Pure helpers of the GUI folder reload (`012` US5, FR-020..FR-022): which step
//! to show after a folder's file list was built again, and how many files were
//! lost. File lists are in natural filename order (`zip_source.naturalLessThan`),
//! the order `DatasetSequence.openDirectory` sorts them in.

const std = @import("std");
const zip_source = @import("io").zip_source;

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return zip_source.naturalLessThan(a, b);
}

/// Index of `name` in `labels`; when it is gone, the index of the last label
/// before it in natural order; when none is before it (or `labels` is empty), 0
/// (FR-021, `reload.qnt` `findStep`). `labels` must be in natural order.
pub fn findStepByName(labels: []const []const u8, name: []const u8) usize {
    // Number of labels `<= name`: `naturalLessThan` breaks every tie by bytes,
    // so the last of them is `name` itself when it is still there.
    const le = std.sort.partitionPoint([]const u8, labels, name, struct {
        fn pred(n: []const u8, x: []const u8) bool {
            return !zip_source.naturalLessThan(n, x);
        }
    }.pred);
    return if (le > 0) le - 1 else 0;
}

/// Number of names in `old` that are not in `new` (FR-022). Both lists must be
/// in natural order; one merge walk, no allocation.
pub fn countMissing(old: []const []const u8, new: []const []const u8) usize {
    var missing: usize = 0;
    var j: usize = 0;
    for (old) |name| {
        while (j < new.len and zip_source.naturalLessThan(new[j], name)) j += 1;
        if (j < new.len and std.mem.eql(u8, new[j], name)) {
            j += 1;
        } else {
            missing += 1;
        }
    }
    return missing;
}

test "012 T028 findStepByName and countMissing follow the table of data-model.md 4.3 (reload.qnt reselectInv)" {
    const Row = struct {
        old: []const []const u8,
        shown: []const u8,
        new: []const []const u8,
        step: usize,
        missing: usize,
    };
    const rows = [_]Row{
        // Files added after: same file, same index.
        .{ .old = &.{ "a1", "a2", "a3" }, .shown = "a2", .new = &.{ "a1", "a2", "a3", "a4" }, .step = 1, .missing = 0 },
        // A file added before: same file, the index moves.
        .{ .old = &.{ "a1", "a2", "a3" }, .shown = "a2", .new = &.{ "a0", "a1", "a2", "a3" }, .step = 2, .missing = 0 },
        // The shown file is gone: the file before it.
        .{ .old = &.{ "a1", "a2", "a3" }, .shown = "a2", .new = &.{ "a1", "a3" }, .step = 0, .missing = 1 },
        // The shown file is gone and nothing is before it: the first file.
        .{ .old = &.{ "a1", "a2", "a3" }, .shown = "a1", .new = &.{ "a2", "a3" }, .step = 0, .missing = 1 },
        // Natural order: a9 is before a10.
        .{ .old = &.{ "a1", "a2", "a10" }, .shown = "a10", .new = &.{ "a1", "a2", "a9" }, .step = 2, .missing = 1 },
        // An empty list is never applied (FR-023); the helpers still answer 0.
        .{ .old = &.{"a1"}, .shown = "a1", .new = &.{}, .step = 0, .missing = 1 },
    };
    for (rows) |row| {
        try std.testing.expect(std.sort.isSorted([]const u8, row.new, {}, lessThan));
        try std.testing.expectEqual(row.step, findStepByName(row.new, row.shown));
        try std.testing.expectEqual(row.missing, countMissing(row.old, row.new));
    }
    // Files added are the names missing the other way round (the reload toast).
    try std.testing.expectEqual(@as(usize, 1), countMissing(rows[0].new, rows[0].old));
    try std.testing.expectEqual(@as(usize, 1), countMissing(rows[4].new, rows[4].old));
}

test "012 T028 findStepByName and countMissing tell names apart by bytes, not only by natural order" {
    // `naturalLessThan` orders a1 < a01 < a001 (same value, fewer digits first);
    // none of them matches another.
    const new = [_][]const u8{ "a1", "a01", "a2" };
    try std.testing.expect(std.sort.isSorted([]const u8, &new, {}, lessThan));
    try std.testing.expectEqual(@as(usize, 0), findStepByName(&new, "a1"));
    try std.testing.expectEqual(@as(usize, 1), findStepByName(&new, "a01"));
    try std.testing.expectEqual(@as(usize, 1), findStepByName(&new, "a001"));
    try std.testing.expectEqual(@as(usize, 0), findStepByName(&new, "a0"));
    try std.testing.expectEqual(@as(usize, 2), findStepByName(&new, "a10"));
    try std.testing.expectEqual(@as(usize, 1), countMissing(&.{ "a1", "a001" }, &new));
    try std.testing.expectEqual(@as(usize, 0), countMissing(&.{}, &new));
}
