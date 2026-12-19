//! Japanese phrase boundaries for GUI line breaking (023 FR-012), computed
//! the way BudouX `parse_boundaries` does with the model in
//! `assets/budoux/ja.json` (023 research R7), and the two marks a GUI text
//! may carry (023 FR-013): U+200B allows a break, U+2060 forbids one.

const std = @import("std");
const model = @import("budoux_ja");

/// U+200B ZERO WIDTH SPACE: a break is allowed here (023 FR-013).
pub const break_mark: u21 = 0x200B;
/// U+2060 WORD JOINER: no break here (023 FR-013).
pub const join_mark: u21 = 0x2060;

pub fn isMark(cp: u21) bool {
    return cp == break_mark or cp == join_mark;
}

/// Whether a phrase boundary lies right before the code point that starts
/// at byte `pos` of `text`, as BudouX `parse_boundaries` decides it on
/// `text` without its marks (023 research R7・R8). `pos` may point at a
/// mark; the next code point that is not a mark is meant.
pub fn isPhraseBoundary(text: []const u8, pos: usize) bool {
    // chars[i-3..i+2] around the boundary, marks skipped; null past the ends.
    var before: [3]?u21 = .{ null, null, null }; // [0] = chars[i-1]
    var after: [3]?u21 = .{ null, null, null }; // [0] = chars[i]
    var mark_between = false;
    var j = pos;
    var k: usize = 0;
    while (k < 3 and j < text.len) {
        const cp = decodeAt(text, j) orelse break;
        j += std.unicode.utf8CodepointSequenceLength(cp) catch 1;
        if (isMark(cp)) {
            if (k == 0) mark_between = true;
            continue;
        }
        after[k] = cp;
        k += 1;
    }
    j = pos;
    k = 0;
    while (k < 3 and j > 0) {
        const start = prevStart(text, j);
        const cp = decodeAt(text, start) orelse break;
        j = start;
        if (isMark(cp)) {
            if (k == 0) mark_between = true;
            continue;
        }
        before[k] = cp;
        k += 1;
    }
    const b = after[0] orelse return false;
    const a = before[0] orelse return false;
    var score: i64 = -model.total_score;
    var key: [12]u8 = undefined;
    if (before[2]) |c3| {
        score += 2 * lookup(&model.UW1, keyOf(&key, &.{c3}));
        score += 2 * lookup(&model.TW1, keyOf(&key, &.{ c3, before[1].?, a }));
    }
    if (before[1]) |c2| {
        score += 2 * lookup(&model.UW2, keyOf(&key, &.{c2}));
        score += 2 * lookup(&model.BW1, keyOf(&key, &.{ c2, a }));
        score += 2 * lookup(&model.TW2, keyOf(&key, &.{ c2, a, b }));
    }
    score += 2 * lookup(&model.UW3, keyOf(&key, &.{a}));
    score += 2 * lookup(&model.UW4, keyOf(&key, &.{b}));
    score += 2 * lookup(&model.BW2, keyOf(&key, &.{ a, b }));
    if (after[1]) |n1| {
        score += 2 * lookup(&model.UW5, keyOf(&key, &.{n1}));
        score += 2 * lookup(&model.BW3, keyOf(&key, &.{ b, n1 }));
        score += 2 * lookup(&model.TW3, keyOf(&key, &.{ a, b, n1 }));
    }
    if (after[2]) |n2| {
        score += 2 * lookup(&model.UW6, keyOf(&key, &.{n2}));
        score += 2 * lookup(&model.TW4, keyOf(&key, &.{ b, after[1].?, n2 }));
    }
    return score > 0 and (mark_between or !continuesCluster(a, b, before[1..]));
}

/// `s` without its marks, written to `buf` (truncated to `buf.len`).
pub fn stripMarks(buf: []u8, s: []const u8) []const u8 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        const len = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
        const end = @min(s.len, i + len);
        const cp = decodeAt(s, i);
        if (cp == null or !isMark(cp.?)) {
            if (n + (end - i) > buf.len) break;
            @memcpy(buf[n..][0 .. end - i], s[i..end]);
            n += end - i;
        }
        i = end;
    }
    return buf[0..n];
}

/// Whether `s` holds a mark.
pub fn hasMark(s: []const u8) bool {
    return std.mem.indexOf(u8, s, "\u{200B}") != null or std.mem.indexOf(u8, s, "\u{2060}") != null;
}

fn decodeAt(s: []const u8, i: usize) ?u21 {
    const len = std.unicode.utf8ByteSequenceLength(s[i]) catch return null;
    if (i + len > s.len) return null;
    return std.unicode.utf8Decode(s[i .. i + len]) catch null;
}

/// Byte offset of the code point that ends at `end` (> 0).
fn prevStart(s: []const u8, end: usize) usize {
    var i = end - 1;
    while (i > 0 and (s[i] & 0xC0) == 0x80 and end - i < 4) i -= 1;
    return i;
}

fn keyOf(buf: *[12]u8, cps: []const u21) []const u8 {
    var n: usize = 0;
    for (cps) |cp| n += std.unicode.utf8Encode(cp, buf[n..]) catch 0;
    return buf[0..n];
}

fn lookup(table: []const model.Entry, key: []const u8) i64 {
    var lo: usize = 0;
    var hi: usize = table.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        switch (std.mem.order(u8, table[mid].key, key)) {
            .lt => lo = mid + 1,
            .gt => hi = mid,
            .eq => return table[mid].score,
        }
    }
    return 0;
}

/// BudouX `_continues_cluster` for two adjacent code points with no mark
/// between them: whether `b` continues the grapheme cluster `a` ends.
/// `earlier` is chars[i-2], chars[i-3] (for regional indicator pairs).
fn continuesCluster(a: u21, b: u21, earlier: []const ?u21) bool {
    if (b == 0x200D or a == 0x200D) return true;
    if (isRegionalIndicator(b)) {
        // Only the second of an adjacent pair continues it.
        var run: usize = 0;
        if (isRegionalIndicator(a)) {
            run = 1;
            for (earlier) |e| {
                if (e == null or !isRegionalIndicator(e.?)) break;
                run += 1;
            }
        }
        return run % 2 == 1;
    }
    if (b < 0x300) return b == '\n' and a == '\r';
    if (b >= 0x4E00 and b <= 0x9FFF) return false;
    if ((b >= 0x1F3FB and b <= 0x1F3FF) or (b >= 0xE0020 and b <= 0xE007F)) return true;
    if (b == 0x200C or b == 0x0E33 or b == 0x0EB3 or b == 0xFF9E or b == 0xFF9F) return true;
    return isCombiningMark(b);
}

fn isRegionalIndicator(cp: u21) bool {
    return cp >= 0x1F1E6 and cp <= 0x1F1FF;
}

/// The General_Category M ranges that can appear next to Japanese GUI text:
/// combining diacritics, kana voiced sound marks and variation selectors.
/// (BudouX asks `unicodedata`; ZiVRA has no Unicode database.)
fn isCombiningMark(cp: u21) bool {
    return (cp >= 0x0300 and cp <= 0x036F) or
        (cp >= 0x1AB0 and cp <= 0x1AFF) or
        (cp >= 0x1DC0 and cp <= 0x1DFF) or
        (cp >= 0x20D0 and cp <= 0x20FF) or
        (cp >= 0x3099 and cp <= 0x309A) or
        (cp >= 0xFE00 and cp <= 0xFE0F) or
        (cp >= 0xFE20 and cp <= 0xFE2F) or
        (cp >= 0xE0100 and cp <= 0xE01EF);
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

/// `text` with `|` at every phrase boundary.
fn segment023(gpa: std.mem.Allocator, text: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var i: usize = 0;
    while (i < text.len) {
        const len = std.unicode.utf8ByteSequenceLength(text[i]) catch 1;
        const is_mark = if (decodeAt(text, i)) |cp| isMark(cp) else false;
        if (i > 0 and !is_mark and isPhraseBoundary(text, i)) try out.append(gpa, '|');
        try out.appendSlice(gpa, text[i..@min(text.len, i + len)]);
        i += len;
    }
    return out.toOwnedSlice(gpa);
}

fn expectSegments023(expected: []const u8) !void {
    const gpa = std.testing.allocator;
    var plain: std.ArrayList(u8) = .empty;
    defer plain.deinit(gpa);
    for (expected) |c| if (c != '|') try plain.append(gpa, c);
    const got = try segment023(gpa, plain.items);
    defer gpa.free(got);
    try std.testing.expectEqualStrings(expected, got);
}

test "023 SC-008: the BudouX README example splits as the official parser does" {
    try expectSegments023("今日は|天気です。");
}

test "023 SC-008: every official segmentation in phrases_ja.txt is reproduced" {
    var lines = std.mem.splitScalar(u8, @embedFile("testdata/phrases_ja.txt"), '\n');
    var n: usize = 0;
    while (lines.next()) |line| {
        if (line.len == 0 or line[0] == '#') continue;
        var cols = std.mem.splitScalar(u8, line, '\t');
        try expectSegments023(cols.first());
        n += 1;
    }
    try std.testing.expect(n >= 60);
}

test "023 FR-013: marks are skipped when finding phrase boundaries" {
    const gpa = std.testing.allocator;
    const plain = try segment023(gpa, "書き出す画像の幅と高さです。");
    defer gpa.free(plain);
    const marked = try segment023(gpa, "書き出す画像\u{2060}の幅と\u{200B}高さです。");
    defer gpa.free(marked);
    var buf: [128]u8 = undefined;
    try std.testing.expectEqualStrings(plain, stripMarks(&buf, marked));
}

test "023 research R7: the model has 13 tables and 1,619 entries" {
    const tables = .{ model.UW1, model.UW2, model.UW3, model.UW4, model.UW5, model.UW6, model.BW1, model.BW2, model.BW3, model.TW1, model.TW2, model.TW3, model.TW4 };
    var entries: usize = 0;
    inline for (tables) |t| entries += t.len;
    try std.testing.expectEqual(@as(usize, 13), tables.len);
    try std.testing.expectEqual(@as(usize, 1619), entries);
}
