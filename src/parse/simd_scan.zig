const std = @import("std");

const VecLen = 32;
const Vec = @Vector(VecLen, u8);

/// Scalar reference implementation that finds the first index `>= start` where `buf[i] == needle`.
pub fn findByteScalar(buf: []const u8, start: usize, needle: u8) ?usize {
    if (start >= buf.len) return null;
    for (buf[start..], start..) |byte, idx| {
        if (byte == needle) return idx;
    }
    return null;
}

/// SIMD scanner (32-byte vectors with scalar tail) that finds the first index `>= start` where `buf[i] == needle`.
pub fn findByteSimd(buf: []const u8, start: usize, needle: u8) ?usize {
    if (start >= buf.len) return null;
    const splat: Vec = @splat(needle);
    var i: usize = start;

    while (i + VecLen <= buf.len) : (i += VecLen) {
        const vec: Vec = buf[i..][0..VecLen].*;
        const mask: u32 = @bitCast(vec == splat);
        if (mask != 0) return i + @ctz(mask);
    }

    return findByteScalar(buf, i, needle);
}

/// Scalar reference implementation that finds the first `'\n'` at index `>= start`.
pub fn findNewlineScalar(buf: []const u8, start: usize) ?usize {
    return findByteScalar(buf, start, '\n');
}

/// SIMD scanner that finds the first `'\n'` at index `>= start`.
pub fn findNewlineSimd(buf: []const u8, start: usize) ?usize {
    return findByteSimd(buf, start, '\n');
}

/// Scalar reference implementation that finds the first index `>= start` matching `delim` or `'\n'`.
pub fn findDelimOrNewlineScalar(buf: []const u8, start: usize, delim: u8) ?usize {
    if (start >= buf.len) return null;
    for (buf[start..], start..) |byte, idx| {
        if (byte == delim or byte == '\n') return idx;
    }
    return null;
}

/// SIMD scanner (32-byte vectors with scalar tail) that finds the first index `>= start` matching `delim` or `'\n'`.
pub fn findDelimOrNewlineSimd(buf: []const u8, start: usize, delim: u8) ?usize {
    if (start >= buf.len) return null;
    const delim_splat: Vec = @splat(delim);
    const nl_splat: Vec = @splat('\n');
    var i: usize = start;

    while (i + VecLen <= buf.len) : (i += VecLen) {
        const vec: Vec = buf[i..][0..VecLen].*;
        const mask_delim: u32 = @bitCast(vec == delim_splat);
        const mask_nl: u32 = @bitCast(vec == nl_splat);
        const mask = mask_delim | mask_nl;
        if (mask != 0) return i + @ctz(mask);
    }

    return findDelimOrNewlineScalar(buf, i, delim);
}

/// Scalar reference implementation that counts occurrences of `needle` in `buf`.
pub fn countByteScalar(buf: []const u8, needle: u8) usize {
    var count: usize = 0;
    for (buf) |byte| {
        if (byte == needle) count += 1;
    }
    return count;
}

/// SIMD scanner (32-byte vectors with popcount and scalar tail) that counts occurrences of `needle` in `buf`.
pub fn countByteSimd(buf: []const u8, needle: u8) usize {
    const splat: Vec = @splat(needle);
    var count: usize = 0;
    var i: usize = 0;

    while (i + VecLen <= buf.len) : (i += VecLen) {
        const vec: Vec = buf[i..][0..VecLen].*;
        const mask: u32 = @bitCast(vec == splat);
        count += @popCount(mask);
    }

    return count + countByteScalar(buf[i..], needle);
}

/// Streaming line iterator over a byte slice using `findNewlineSimd`.
/// Strips a trailing `'\r'` on each yielded line and handles a final line without a trailing `'\n'`.
pub const LineIterator = struct {
    buf: []const u8,
    pos: usize = 0,

    pub fn init(buf: []const u8) LineIterator {
        return .{ .buf = buf, .pos = 0 };
    }

    pub fn next(self: *LineIterator) ?[]const u8 {
        if (self.pos >= self.buf.len) return null;

        const start = self.pos;
        const end = if (findNewlineSimd(self.buf, start)) |nl| blk: {
            self.pos = nl + 1;
            break :blk nl;
        } else blk: {
            self.pos = self.buf.len;
            break :blk self.buf.len;
        };

        var line = self.buf[start..end];
        if (line.len > 0 and line[line.len - 1] == '\r') {
            line = line[0 .. line.len - 1];
        }
        return line;
    }
};

test "exhaustive SIMD vs scalar equivalence across lengths 0..257 and offsets 0..33" {
    var buf: [257]u8 = undefined;

    for (0..buf.len + 1) |len| {
        const slice = buf[0..len];
        // Fill with deterministic pattern containing no target bytes initially.
        for (slice, 0..) |*b, idx| {
            b.* = @intCast((idx * 17 + 3) % 251);
            if (b.* == '\n' or b.* == '|' or b.* == 0xAA) {
                b.* = 'x';
            }
        }

        // 1. Test with no matches present.
        try std.testing.expectEqual(countByteScalar(slice, 0xAA), countByteSimd(slice, 0xAA));
        for (0..34) |start| {
            try std.testing.expectEqual(
                findByteScalar(slice, start, 0xAA),
                findByteSimd(slice, start, 0xAA),
            );
            try std.testing.expectEqual(
                findNewlineScalar(slice, start),
                findNewlineSimd(slice, start),
            );
            try std.testing.expectEqual(
                findDelimOrNewlineScalar(slice, start, '|'),
                findDelimOrNewlineSimd(slice, start, '|'),
            );
        }

        // 2. Place needle/delim/newline at key positions around vector boundaries and verify.
        if (len > 0) {
            const probe_positions = [_]usize{
                0,
                @min(len - 1, 1),
                len - 1,
                @min(len - 1, 31),
                @min(len - 1, 32),
                @min(len - 1, 33),
                @min(len - 1, 63),
                @min(len - 1, 64),
                len / 2,
            };

            for (probe_positions) |pos| {
                const saved = slice[pos];

                slice[pos] = 0xAA;
                try std.testing.expectEqual(countByteScalar(slice, 0xAA), countByteSimd(slice, 0xAA));
                for (0..34) |start| {
                    try std.testing.expectEqual(
                        findByteScalar(slice, start, 0xAA),
                        findByteSimd(slice, start, 0xAA),
                    );
                }

                slice[pos] = '\n';
                try std.testing.expectEqual(countByteScalar(slice, '\n'), countByteSimd(slice, '\n'));
                for (0..34) |start| {
                    try std.testing.expectEqual(
                        findNewlineScalar(slice, start),
                        findNewlineSimd(slice, start),
                    );
                    try std.testing.expectEqual(
                        findDelimOrNewlineScalar(slice, start, '|'),
                        findDelimOrNewlineSimd(slice, start, '|'),
                    );
                }

                slice[pos] = '|';
                for (0..34) |start| {
                    try std.testing.expectEqual(
                        findDelimOrNewlineScalar(slice, start, '|'),
                        findDelimOrNewlineSimd(slice, start, '|'),
                    );
                }

                slice[pos] = saved;
            }
        }

        // 3. Dense matches across every stride.
        for (slice, 0..) |*b, idx| {
            if (idx % 7 == 0) b.* = '|';
            if (idx % 13 == 0) b.* = '\n';
            if (idx % 5 == 0) b.* = 0xAA;
        }
        try std.testing.expectEqual(countByteScalar(slice, 0xAA), countByteSimd(slice, 0xAA));
        try std.testing.expectEqual(countByteScalar(slice, '\n'), countByteSimd(slice, '\n'));
        for (0..34) |start| {
            try std.testing.expectEqual(
                findByteScalar(slice, start, 0xAA),
                findByteSimd(slice, start, 0xAA),
            );
            try std.testing.expectEqual(
                findNewlineScalar(slice, start),
                findNewlineSimd(slice, start),
            );
            try std.testing.expectEqual(
                findDelimOrNewlineScalar(slice, start, '|'),
                findDelimOrNewlineSimd(slice, start, '|'),
            );
        }
    }
}

test "LineIterator handles empty, LF, CRLF, empty lines, trailing and non-trailing newlines" {
    // Empty buffer
    {
        var it = LineIterator.init("");
        try std.testing.expectEqual(@as(?[]const u8, null), it.next());
    }

    // LF with trailing newline and empty lines
    {
        var it = LineIterator.init("alpha\n\nbeta\ngamma\n");
        try std.testing.expectEqualStrings("alpha", it.next().?);
        try std.testing.expectEqualStrings("", it.next().?);
        try std.testing.expectEqualStrings("beta", it.next().?);
        try std.testing.expectEqualStrings("gamma", it.next().?);
        try std.testing.expectEqual(@as(?[]const u8, null), it.next());
    }

    // CRLF with empty lines and no trailing newline
    {
        var it = LineIterator.init("first\r\n\r\nsecond\r\nthird");
        try std.testing.expectEqualStrings("first", it.next().?);
        try std.testing.expectEqualStrings("", it.next().?);
        try std.testing.expectEqualStrings("second", it.next().?);
        try std.testing.expectEqualStrings("third", it.next().?);
        try std.testing.expectEqual(@as(?[]const u8, null), it.next());
    }

    // Single newline and single CRLF
    {
        var it_lf = LineIterator.init("\n");
        try std.testing.expectEqualStrings("", it_lf.next().?);
        try std.testing.expectEqual(@as(?[]const u8, null), it_lf.next());

        var it_crlf = LineIterator.init("\r\n");
        try std.testing.expectEqualStrings("", it_crlf.next().?);
        try std.testing.expectEqual(@as(?[]const u8, null), it_crlf.next());
    }

    // Long lines spanning multiple 32-byte SIMD chunks
    {
        const line1: [70]u8 = @splat('A');
        const line2: [33]u8 = @splat('B');
        const input = line1 ++ "\r\n".* ++ line2;
        var it = LineIterator.init(&input);
        try std.testing.expectEqualStrings(&line1, it.next().?);
        try std.testing.expectEqualStrings(&line2, it.next().?);
        try std.testing.expectEqual(@as(?[]const u8, null), it.next());
    }
}

fn fuzzSimdScan(_: void, smith: *std.testing.Smith) !void {
    var raw: [515]u8 = undefined;
    const len = smith.slice(&raw);
    if (len < 3) return;

    const needle = raw[0];
    const delim = raw[1];
    const start_offset = raw[2] % 64;
    const buf = raw[3..len];

    try std.testing.expectEqual(
        countByteScalar(buf, needle),
        countByteSimd(buf, needle),
    );
    try std.testing.expectEqual(
        findByteScalar(buf, start_offset, needle),
        findByteSimd(buf, start_offset, needle),
    );
    try std.testing.expectEqual(
        findNewlineScalar(buf, start_offset),
        findNewlineSimd(buf, start_offset),
    );
    try std.testing.expectEqual(
        findDelimOrNewlineScalar(buf, start_offset, delim),
        findDelimOrNewlineSimd(buf, start_offset, delim),
    );
}

test "differential fuzz test for SIMD vs scalar scanners" {
    try std.testing.fuzz({}, fuzzSimdScan, .{});
}
