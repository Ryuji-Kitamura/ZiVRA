//! Pure-Zig Animated PNG (APNG) encoder (`FR-009`).
//!
//! Output layout (APNG 1.0 spec):
//!   signature, IHDR, acTL, fcTL(seq 0), IDAT..., [fcTL(seq n), fdAT(seq n+1)...]..., IEND
//! The first frame is also the default image (its data is stored in `IDAT`).
//! Every frame covers the full canvas (offset 0,0) with `dispose_op = NONE` and
//! `blend_op = SOURCE`, so frames are independent full RGBA8 images.
//! `fcTL` and `fdAT` share one sequence-number counter starting at 0.
//!
//! Input frames are RGBA8 (`width * height * 4` bytes), same as `png_writer`.

const std = @import("std");
const png_writer = @import("png_writer.zig");

pub const PngCompressionLevel = png_writer.PngCompressionLevel;

pub const Error = png_writer.WriteError || error{
    InvalidFrameCount,
    FrameCountMismatch,
    /// The sink of an `initToWriter` encoder failed.
    WriteFailed,
    /// A frame would need a sequence number above `maxInt(i32)` (FR-011).
    SequenceNumberOverflow,
    /// `finishAlloc` on a streaming encoder, or `finish` on a buffering one.
    StreamingEncoder,
};

/// Payload size limit per IDAT / fdAT chunk. Larger zlib streams are split over
/// several consecutive chunks (allowed by the PNG / APNG specs).
const max_chunk_payload: usize = 1 << 24;

pub const ApngOptions = struct {
    /// `acTL.num_plays`: 0 = loop forever.
    loop_count: u32 = 0,
    /// Frame delay = `delay_num / delay_den` seconds (`delay_den == 0` is read as 100 by decoders).
    delay_num: u16 = 1,
    delay_den: u16 = 30,
    compression: PngCompressionLevel = .default,

    /// Builds options for a constant frame rate (`delay = 1 / fps` s).
    /// `fps` is clamped to `1..65535`.
    pub fn fromFps(fps: u32, loop_count: u16, compression: PngCompressionLevel) ApngOptions {
        const clamped: u16 = @intCast(std.math.clamp(fps, 1, std.math.maxInt(u16)));
        return .{
            .loop_count = loop_count,
            .delay_num = 1,
            .delay_den = clamped,
            .compression = compression,
        };
    }
};

fn appendU32(list: *std.ArrayList(u8), gpa: std.mem.Allocator, value: u32) Error!void {
    var b: [4]u8 = undefined;
    std.mem.writeInt(u32, &b, value, .big);
    try list.appendSlice(gpa, &b);
}

/// Rejects an APNG frame count of `0` or above `1 << 30` with
/// `error.InvalidFrameCount` (FR-011).
pub fn checkFrameCount(frame_count: u32) Error!void {
    if (frame_count == 0 or frame_count > 1 << 30) return error.InvalidFrameCount;
}

/// Number of sequence numbers one frame uses: its `fcTL`, plus one per `fdAT`
/// chunk for later frames (the first frame's `IDAT` chunks have none).
fn sequenceNumbersFor(is_first: bool, zdata_len: usize) u64 {
    if (is_first) return 1;
    const chunks = @max(1, std.math.divCeil(usize, zdata_len, max_chunk_payload) catch unreachable);
    return 1 + @as(u64, chunks);
}

/// Appends one PNG chunk: length, type, `prefix ++ data`, CRC32(type ++ prefix ++ data).
fn appendChunk(
    list: *std.ArrayList(u8),
    gpa: std.mem.Allocator,
    chunk_type: *const [4]u8,
    prefix: []const u8,
    data: []const u8,
) Error!void {
    const len = prefix.len + data.len;
    if (len > std.math.maxInt(i32)) return error.CompressionFailed;
    try appendU32(list, gpa, @intCast(len));
    try list.appendSlice(gpa, chunk_type);
    try list.appendSlice(gpa, prefix);
    try list.appendSlice(gpa, data);

    var crc: std.hash.Crc32 = .init();
    crc.update(chunk_type);
    crc.update(prefix);
    crc.update(data);
    try appendU32(list, gpa, crc.final());
}

/// Incremental APNG encoder: frames are compressed as they are added, so the
/// caller can render, add and free one frame at a time.
///
/// Usage: `init` -> `addFrame` x `frame_count` -> `finishAlloc` (or `finishToFile`) -> `deinit`.
/// Streaming: `initToWriter` -> `addFrame` x `frame_count` -> `finish` -> `deinit`;
/// every chunk is written to the sink as soon as it is made. On any error,
/// stop writing and call `deinit`.
pub const ApngEncoder = struct {
    gpa: std.mem.Allocator,
    width: u32,
    height: u32,
    frame_count: u32,
    opts: ApngOptions,
    out: std.ArrayList(u8),
    frames_written: u32,
    next_seq: u32,
    /// Destination of a streaming encoder (`initToWriter`). When set, `out` only
    /// stages bytes until they are written to it; `null` keeps everything in `out`.
    sink: ?*std.Io.Writer = null,

    /// Writes the signature, `IHDR` and `acTL`. `frame_count` must be known up
    /// front because `acTL` precedes the image data.
    pub fn init(
        gpa: std.mem.Allocator,
        width: u32,
        height: u32,
        frame_count: u32,
        opts: ApngOptions,
    ) Error!ApngEncoder {
        return start(gpa, null, width, height, frame_count, opts);
    }

    /// Like `init`, but writes the header to `sink` at once and streams every
    /// later chunk to it. End with `finish`, not `finishAlloc`. On any error,
    /// stop writing and call `deinit`.
    pub fn initToWriter(
        gpa: std.mem.Allocator,
        sink: *std.Io.Writer,
        width: u32,
        height: u32,
        frame_count: u32,
        opts: ApngOptions,
    ) Error!ApngEncoder {
        return start(gpa, sink, width, height, frame_count, opts);
    }

    fn start(
        gpa: std.mem.Allocator,
        sink: ?*std.Io.Writer,
        width: u32,
        height: u32,
        frame_count: u32,
        opts: ApngOptions,
    ) Error!ApngEncoder {
        if (width == 0 or height == 0) return error.InvalidDimensions;
        if (width > std.math.maxInt(i32) or height > std.math.maxInt(i32)) return error.InvalidDimensions;
        try checkFrameCount(frame_count);

        var enc: ApngEncoder = .{
            .gpa = gpa,
            .width = width,
            .height = height,
            .frame_count = frame_count,
            .opts = opts,
            .out = .empty,
            .frames_written = 0,
            .next_seq = 0,
            .sink = sink,
        };
        errdefer enc.out.deinit(gpa);

        try enc.out.appendSlice(gpa, &png_writer.png_signature);
        const ihdr = png_writer.ihdrBytes(width, height);
        try appendChunk(&enc.out, gpa, "IHDR", &.{}, &ihdr);

        var actl: [8]u8 = undefined;
        std.mem.writeInt(u32, actl[0..4], frame_count, .big);
        std.mem.writeInt(u32, actl[4..8], opts.loop_count, .big);
        try appendChunk(&enc.out, gpa, "acTL", &.{}, &actl);
        try enc.drain();
        return enc;
    }

    pub fn deinit(self: *ApngEncoder) void {
        self.out.deinit(self.gpa);
        self.* = undefined;
    }

    /// Writes the staged bytes in `out` to the sink and empties `out`, keeping
    /// its capacity. Does nothing without a sink.
    fn drain(self: *ApngEncoder) Error!void {
        const sink = self.sink orelse return;
        try sink.writeAll(self.out.items);
        self.out.clearRetainingCapacity();
    }

    /// Compresses one RGBA8 frame (`width * height * 4` bytes) and appends its
    /// `fcTL` plus `IDAT` (first frame) or `fdAT` (later frames) chunks.
    pub fn addFrame(self: *ApngEncoder, rgba: []const u8) Error!void {
        if (self.frames_written >= self.frame_count) return error.FrameCountMismatch;

        const zdata = try png_writer.zlibCompressRgbaAlloc(self.gpa, rgba, self.width, self.height, self.opts.compression);
        defer self.gpa.free(zdata);

        // The last number this frame uses must not pass `maxInt(i32)` (FR-011).
        const last_seq = @as(u64, self.next_seq) + sequenceNumbersFor(self.frames_written == 0, zdata.len) - 1;
        if (last_seq > std.math.maxInt(i32)) return error.SequenceNumberOverflow;

        var fctl: [26]u8 = undefined;
        std.mem.writeInt(u32, fctl[0..4], self.next_seq, .big);
        std.mem.writeInt(u32, fctl[4..8], self.width, .big);
        std.mem.writeInt(u32, fctl[8..12], self.height, .big);
        std.mem.writeInt(u32, fctl[12..16], 0, .big); // x_offset
        std.mem.writeInt(u32, fctl[16..20], 0, .big); // y_offset
        std.mem.writeInt(u16, fctl[20..22], self.opts.delay_num, .big);
        std.mem.writeInt(u16, fctl[22..24], self.opts.delay_den, .big);
        fctl[24] = 0; // dispose_op: APNG_DISPOSE_OP_NONE
        fctl[25] = 0; // blend_op: APNG_BLEND_OP_SOURCE
        try appendChunk(&self.out, self.gpa, "fcTL", &.{}, &fctl);
        self.next_seq += 1;

        var pos: usize = 0;
        while (true) {
            const n = @min(max_chunk_payload, zdata.len - pos);
            const part = zdata[pos .. pos + n];
            if (self.frames_written == 0) {
                try appendChunk(&self.out, self.gpa, "IDAT", &.{}, part);
            } else {
                var seq: [4]u8 = undefined;
                std.mem.writeInt(u32, &seq, self.next_seq, .big);
                try appendChunk(&self.out, self.gpa, "fdAT", &seq, part);
                self.next_seq += 1;
            }
            pos += n;
            if (pos >= zdata.len) break;
        }
        self.frames_written += 1;
        try self.drain();
    }

    /// Appends `IEND` and returns the complete APNG file bytes.
    /// Fails with `error.FrameCountMismatch` unless exactly `frame_count`
    /// frames were added. Caller owns the returned memory (`gpa.free`);
    /// `deinit` must still be called.
    pub fn finishAlloc(self: *ApngEncoder) Error![]u8 {
        if (self.sink != null) return error.StreamingEncoder;
        if (self.frames_written != self.frame_count) return error.FrameCountMismatch;
        try appendChunk(&self.out, self.gpa, "IEND", &.{}, &.{});
        return self.out.toOwnedSlice(self.gpa);
    }

    /// Writes `IEND` to the sink of an `initToWriter` encoder. Fails with
    /// `error.FrameCountMismatch` unless exactly `frame_count` frames were
    /// added. Does not flush the sink. `deinit` must still be called.
    pub fn finish(self: *ApngEncoder) Error!void {
        if (self.sink == null) return error.StreamingEncoder;
        if (self.frames_written != self.frame_count) return error.FrameCountMismatch;
        try appendChunk(&self.out, self.gpa, "IEND", &.{}, &.{});
        try self.drain();
    }

    /// `finishAlloc` and writes the result to `path`. `deinit` must still be called.
    pub fn finishToFile(self: *ApngEncoder, io: std.Io, path: []const u8) !void {
        const bytes = try self.finishAlloc();
        defer self.gpa.free(bytes);

        var file = try std.Io.Dir.cwd().createFile(io, path, .{ .truncate = true });
        defer file.close(io);
        try file.writeStreamingAll(io, bytes);
    }
};

/// Encodes a list of RGBA8 frames (each `width * height * 4` bytes) into an APNG.
/// Caller owns the returned memory and must free it with `gpa.free`.
pub fn encodeApngAlloc(
    gpa: std.mem.Allocator,
    frames: []const []const u8,
    width: u32,
    height: u32,
    opts: ApngOptions,
) Error![]u8 {
    if (frames.len == 0 or frames.len > std.math.maxInt(i32)) return error.InvalidFrameCount;
    var enc = try ApngEncoder.init(gpa, width, height, @intCast(frames.len), opts);
    defer enc.deinit();
    for (frames) |frame| try enc.addFrame(frame);
    return enc.finishAlloc();
}

/// Encodes RGBA8 frames as an APNG and writes it to `path`.
pub fn writeApngFile(
    io: std.Io,
    gpa: std.mem.Allocator,
    path: []const u8,
    frames: []const []const u8,
    width: u32,
    height: u32,
    opts: ApngOptions,
) !void {
    const bytes = try encodeApngAlloc(gpa, frames, width, height, opts);
    defer gpa.free(bytes);

    var file = try std.Io.Dir.cwd().createFile(io, path, .{ .truncate = true });
    defer file.close(io);
    try file.writeStreamingAll(io, bytes);
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

const TestChunk = struct {
    chunk_type: [4]u8,
    data: []const u8,
};

/// Splits a PNG byte stream into chunks, verifying every CRC32.
fn testParseChunks(gpa: std.mem.Allocator, png: []const u8) !std.ArrayList(TestChunk) {
    try std.testing.expect(png.len >= 8);
    try std.testing.expectEqualSlices(u8, &png_writer.png_signature, png[0..8]);

    var chunks: std.ArrayList(TestChunk) = .empty;
    errdefer chunks.deinit(gpa);

    var pos: usize = 8;
    while (pos < png.len) {
        try std.testing.expect(pos + 12 <= png.len);
        const len = std.mem.readInt(u32, png[pos..][0..4], .big);
        const chunk_type = png[pos + 4 ..][0..4];
        const data_end = pos + 8 + len;
        try std.testing.expect(data_end + 4 <= png.len);
        const data = png[pos + 8 .. data_end];

        var crc: std.hash.Crc32 = .init();
        crc.update(chunk_type);
        crc.update(data);
        try std.testing.expectEqual(std.mem.readInt(u32, png[data_end..][0..4], .big), crc.final());

        try chunks.append(gpa, .{ .chunk_type = chunk_type.*, .data = data });
        pos = data_end + 4;
    }
    try std.testing.expectEqual(png.len, pos);
    return chunks;
}

fn testInflateAlloc(gpa: std.mem.Allocator, zdata: []const u8) ![]u8 {
    const window_buf = try gpa.alloc(u8, std.compress.flate.max_window_len);
    defer gpa.free(window_buf);

    var in_reader: std.Io.Reader = .fixed(zdata);
    var decompress: std.compress.flate.Decompress = .init(&in_reader, .zlib, window_buf);

    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    _ = try decompress.reader.streamRemaining(&aw.writer);
    return gpa.dupe(u8, aw.written());
}

fn testFrame(comptime width: u32, comptime height: u32, seed: u8) [width * height * 4]u8 {
    var px: [width * height * 4]u8 = undefined;
    for (0..height) |y| {
        for (0..width) |x| {
            const i = (y * width + x) * 4;
            px[i + 0] = @truncate(x * 13 +% seed);
            px[i + 1] = @truncate(y * 7 +% seed);
            px[i + 2] = seed;
            px[i + 3] = 255;
        }
    }
    return px;
}

test "APNG chunk layout, sequence numbers, acTL/fcTL fields and frame data" {
    const gpa = std.testing.allocator;
    const width: u32 = 9;
    const height: u32 = 5;
    const f0 = testFrame(width, height, 0);
    const f1 = testFrame(width, height, 80);
    const f2 = testFrame(width, height, 160);
    const frames = [_][]const u8{ &f0, &f1, &f2 };

    const opts: ApngOptions = .{ .loop_count = 3, .delay_num = 1, .delay_den = 24, .compression = .default };
    const apng = try encodeApngAlloc(gpa, &frames, width, height, opts);
    defer gpa.free(apng);

    var chunks = try testParseChunks(gpa, apng);
    defer chunks.deinit(gpa);
    const c = chunks.items;

    // IHDR, acTL, fcTL, IDAT, fcTL, fdAT, fcTL, fdAT, IEND
    const expected = [_]*const [4]u8{ "IHDR", "acTL", "fcTL", "IDAT", "fcTL", "fdAT", "fcTL", "fdAT", "IEND" };
    try std.testing.expectEqual(@as(usize, expected.len), c.len);
    for (expected, c) |e, ch| try std.testing.expectEqualStrings(e, &ch.chunk_type);

    // acTL: num_frames, num_plays
    try std.testing.expectEqual(@as(u32, 3), std.mem.readInt(u32, c[1].data[0..4], .big));
    try std.testing.expectEqual(@as(u32, 3), std.mem.readInt(u32, c[1].data[4..8], .big));

    // Sequence numbers across fcTL / fdAT: 0, 1, 2, 3, 4
    const seq_idx = [_]usize{ 2, 4, 5, 6, 7 };
    for (seq_idx, 0..) |ci, expected_seq| {
        try std.testing.expectEqual(@as(u32, @intCast(expected_seq)), std.mem.readInt(u32, c[ci].data[0..4], .big));
    }

    // fcTL fields
    for ([_]usize{ 2, 4, 6 }) |ci| {
        const d = c[ci].data;
        try std.testing.expectEqual(@as(usize, 26), d.len);
        try std.testing.expectEqual(width, std.mem.readInt(u32, d[4..8], .big));
        try std.testing.expectEqual(height, std.mem.readInt(u32, d[8..12], .big));
        try std.testing.expectEqual(@as(u32, 0), std.mem.readInt(u32, d[12..16], .big));
        try std.testing.expectEqual(@as(u32, 0), std.mem.readInt(u32, d[16..20], .big));
        try std.testing.expectEqual(@as(u16, 1), std.mem.readInt(u16, d[20..22], .big));
        try std.testing.expectEqual(@as(u16, 24), std.mem.readInt(u16, d[22..24], .big));
        try std.testing.expectEqual(@as(u8, 0), d[24]);
        try std.testing.expectEqual(@as(u8, 0), d[25]);
    }

    // Frame payloads decode back to the input (filter type 0 at `.default`).
    const payloads = [_][]const u8{ c[3].data, c[5].data[4..], c[7].data[4..] };
    for (payloads, frames) |zdata, frame| {
        const raw = try testInflateAlloc(gpa, zdata);
        defer gpa.free(raw);
        const row_bytes = width * 4;
        try std.testing.expectEqual(@as(usize, (row_bytes + 1) * height), raw.len);
        for (0..height) |y| {
            try std.testing.expectEqual(@as(u8, 0), raw[y * (row_bytes + 1)]);
            try std.testing.expectEqualSlices(
                u8,
                frame[y * row_bytes ..][0..row_bytes],
                raw[y * (row_bytes + 1) + 1 ..][0..row_bytes],
            );
        }
    }
}

test "APNG single frame has IDAT and no fdAT; infinite loop default" {
    const gpa = std.testing.allocator;
    const f0 = testFrame(4, 4, 7);
    const frames = [_][]const u8{&f0};
    const apng = try encodeApngAlloc(gpa, &frames, 4, 4, .{});
    defer gpa.free(apng);

    var chunks = try testParseChunks(gpa, apng);
    defer chunks.deinit(gpa);
    var fdat_count: usize = 0;
    var idat_count: usize = 0;
    for (chunks.items) |ch| {
        if (std.mem.eql(u8, &ch.chunk_type, "fdAT")) fdat_count += 1;
        if (std.mem.eql(u8, &ch.chunk_type, "IDAT")) idat_count += 1;
    }
    try std.testing.expectEqual(@as(usize, 0), fdat_count);
    try std.testing.expectEqual(@as(usize, 1), idat_count);
    try std.testing.expectEqualStrings("acTL", &chunks.items[1].chunk_type);
    try std.testing.expectEqual(@as(u32, 1), std.mem.readInt(u32, chunks.items[1].data[0..4], .big));
    try std.testing.expectEqual(@as(u32, 0), std.mem.readInt(u32, chunks.items[1].data[4..8], .big));
}

test "ApngEncoder frame count is enforced" {
    const gpa = std.testing.allocator;
    const f0 = testFrame(2, 2, 1);

    var enc = try ApngEncoder.init(gpa, 2, 2, 2, .{});
    defer enc.deinit();
    try enc.addFrame(&f0);
    try std.testing.expectError(error.FrameCountMismatch, enc.finishAlloc());
    try enc.addFrame(&f0);
    try std.testing.expectError(error.FrameCountMismatch, enc.addFrame(&f0));
    const bytes = try enc.finishAlloc();
    defer gpa.free(bytes);
    try std.testing.expectEqualSlices(u8, &png_writer.png_signature, bytes[0..8]);

    try std.testing.expectError(error.InvalidFrameCount, ApngEncoder.init(gpa, 2, 2, 0, .{}));
    try std.testing.expectError(error.InvalidDimensions, ApngEncoder.init(gpa, 0, 2, 1, .{}));
    const no_frames = [_][]const u8{};
    try std.testing.expectError(error.InvalidFrameCount, encodeApngAlloc(gpa, &no_frames, 2, 2, .{}));
}

test "APNG store level is larger than best and fromFps" {
    const gpa = std.testing.allocator;
    const f0 = testFrame(32, 16, 0);
    const f1 = testFrame(32, 16, 1);
    const frames = [_][]const u8{ &f0, &f1 };

    const store = try encodeApngAlloc(gpa, &frames, 32, 16, .{ .compression = .store });
    defer gpa.free(store);
    const best = try encodeApngAlloc(gpa, &frames, 32, 16, .{ .compression = .best });
    defer gpa.free(best);
    try std.testing.expect(store.len > best.len);

    const o = ApngOptions.fromFps(60, 2, .fast);
    try std.testing.expectEqual(@as(u16, 1), o.delay_num);
    try std.testing.expectEqual(@as(u16, 60), o.delay_den);
    try std.testing.expectEqual(@as(u32, 2), o.loop_count);
    try std.testing.expectEqual(@as(u16, 1), ApngOptions.fromFps(0, 0, .default).delay_den);
}

test "writeApngFile via tmpDir" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var tmp_dir = std.testing.tmpDir(.{});
    defer tmp_dir.cleanup();

    const f0 = testFrame(3, 3, 5);
    const f1 = testFrame(3, 3, 6);
    const frames = [_][]const u8{ &f0, &f1 };

    const path = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/out.apng", .{&tmp_dir.sub_path});
    defer gpa.free(path);
    try writeApngFile(io, gpa, path, &frames, 3, 3, .{});

    const expected = try encodeApngAlloc(gpa, &frames, 3, 3, .{});
    defer gpa.free(expected);
    const actual = try tmp_dir.dir.readFileAlloc(io, "out.apng", gpa, .unlimited);
    defer gpa.free(actual);
    try std.testing.expectEqualSlices(u8, expected, actual);
}

/// Pre-010 `encodeApngAlloc` bytes of synthetic frames (taken before any 010
/// change, T002). Do not change them during 010.
const sc010_5_apng_10000_frames: u64 = 0xfed2cca3862b0f17;
const sc010_5_apng_split_fdat: u64 = 0x1709992d8d1c3d23;
const sc010_5_apng_loop_count: u64 = 0x32a8405aee150368;

/// Fills a `width * height` RGBA8 frame whose bytes depend on `index` (all 32 bits).
fn testFillSyntheticFrame(px: []u8, index: u32) void {
    for (px, 0..) |*b, i| {
        const v: u32 = index *% 2654435761 +% @as(u32, @truncate(i)) *% 40503;
        b.* = @truncate(v >> 13);
    }
}

test "SC-010-5: APNG writer bytes of 10,000 frames (2x2) stay as before 010" {
    const gpa = std.testing.allocator;
    const n: u32 = 10_000;
    const pixels = try gpa.alloc(u8, n * 2 * 2 * 4);
    defer gpa.free(pixels);
    const frames = try gpa.alloc([]const u8, n);
    defer gpa.free(frames);
    for (frames, 0..) |*f, i| {
        const px = pixels[i * 16 ..][0..16];
        testFillSyntheticFrame(px, @intCast(i));
        f.* = px;
    }

    const apng = try encodeApngAlloc(gpa, frames, 2, 2, .{});
    defer gpa.free(apng);
    try std.testing.expectEqual(sc010_5_apng_10000_frames, std.hash.Wyhash.hash(0, apng));
}

test "SC-010-5: APNG writer bytes of a frame split over two fdAT chunks stay as before 010" {
    const gpa = std.testing.allocator;
    // `.store` keeps every filtered row: (2048 * 4 + 1) * 2048 bytes > `max_chunk_payload`.
    const width: u32 = 2048;
    const height: u32 = 2048;
    const f0 = try gpa.alloc(u8, width * height * 4);
    defer gpa.free(f0);
    const f1 = try gpa.alloc(u8, width * height * 4);
    defer gpa.free(f1);
    testFillSyntheticFrame(f0, 0);
    testFillSyntheticFrame(f1, 1);
    const frames = [_][]const u8{ f0, f1 };

    const apng = try encodeApngAlloc(gpa, &frames, width, height, .{ .compression = .store });
    defer gpa.free(apng);

    var chunks = try testParseChunks(gpa, apng);
    defer chunks.deinit(gpa);
    var fdat_count: usize = 0;
    for (chunks.items) |ch| {
        if (std.mem.eql(u8, &ch.chunk_type, "fdAT")) fdat_count += 1;
    }
    try std.testing.expectEqual(@as(usize, 2), fdat_count);
    try std.testing.expectEqual(sc010_5_apng_split_fdat, std.hash.Wyhash.hash(0, apng));
}

test "SC-010-5: APNG writer bytes with a loop count stay as before 010" {
    const gpa = std.testing.allocator;
    const f0 = testFrame(5, 3, 11);
    const f1 = testFrame(5, 3, 90);
    const f2 = testFrame(5, 3, 200);
    const frames = [_][]const u8{ &f0, &f1, &f2 };

    const apng = try encodeApngAlloc(gpa, &frames, 5, 3, ApngOptions.fromFps(24, 2, .default));
    defer gpa.free(apng);
    try std.testing.expectEqual(sc010_5_apng_loop_count, std.hash.Wyhash.hash(0, apng));
}

/// Encodes `frames` with a streaming encoder whose sink is a
/// `std.Io.Writer.Allocating`, checking that `out` is empty after every
/// `addFrame`. Caller owns the returned memory.
fn testStreamApngAlloc(
    gpa: std.mem.Allocator,
    frames: []const []const u8,
    width: u32,
    height: u32,
    opts: ApngOptions,
) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    var enc = try ApngEncoder.initToWriter(gpa, &aw.writer, width, height, @intCast(frames.len), opts);
    defer enc.deinit();
    try std.testing.expectEqual(@as(usize, 0), enc.out.items.len);
    for (frames) |frame| {
        try enc.addFrame(frame);
        try std.testing.expectEqual(@as(usize, 0), enc.out.items.len);
    }
    try enc.finish();
    try std.testing.expectEqual(@as(usize, 0), enc.out.items.len);
    return gpa.dupe(u8, aw.written());
}

/// Checks that the streaming and the buffering encoders both produce the
/// bytes whose hash is `want`.
fn testExpectStreamMatches(
    gpa: std.mem.Allocator,
    frames: []const []const u8,
    width: u32,
    height: u32,
    opts: ApngOptions,
    want: u64,
) !void {
    const streamed = try testStreamApngAlloc(gpa, frames, width, height, opts);
    defer gpa.free(streamed);
    const buffered = try encodeApngAlloc(gpa, frames, width, height, opts);
    defer gpa.free(buffered);
    try std.testing.expectEqual(want, std.hash.Wyhash.hash(0, streamed));
    try std.testing.expectEqual(want, std.hash.Wyhash.hash(0, buffered));
    try std.testing.expectEqualSlices(u8, buffered, streamed);
}

test "SC-010-5: streaming APNG encoder writes the pre-010 bytes of 10,000 frames (2x2)" {
    const gpa = std.testing.allocator;
    const n: u32 = 10_000;
    const pixels = try gpa.alloc(u8, n * 2 * 2 * 4);
    defer gpa.free(pixels);
    const frames = try gpa.alloc([]const u8, n);
    defer gpa.free(frames);
    for (frames, 0..) |*f, i| {
        const px = pixels[i * 16 ..][0..16];
        testFillSyntheticFrame(px, @intCast(i));
        f.* = px;
    }
    // The buffering encoder giving the same constant is checked by the T002 test.
    const streamed = try testStreamApngAlloc(gpa, frames, 2, 2, .{});
    defer gpa.free(streamed);
    try std.testing.expectEqual(sc010_5_apng_10000_frames, std.hash.Wyhash.hash(0, streamed));
}

test "SC-010-5: streaming APNG encoder writes the pre-010 bytes of a frame split over two fdAT chunks" {
    const gpa = std.testing.allocator;
    const width: u32 = 2048;
    const height: u32 = 2048;
    const f0 = try gpa.alloc(u8, width * height * 4);
    defer gpa.free(f0);
    const f1 = try gpa.alloc(u8, width * height * 4);
    defer gpa.free(f1);
    testFillSyntheticFrame(f0, 0);
    testFillSyntheticFrame(f1, 1);
    const frames = [_][]const u8{ f0, f1 };
    try testExpectStreamMatches(gpa, &frames, width, height, .{ .compression = .store }, sc010_5_apng_split_fdat);
}

test "SC-010-5: streaming APNG encoder writes the pre-010 bytes with a loop count" {
    const gpa = std.testing.allocator;
    const f0 = testFrame(5, 3, 11);
    const f1 = testFrame(5, 3, 90);
    const f2 = testFrame(5, 3, 200);
    const frames = [_][]const u8{ &f0, &f1, &f2 };
    try testExpectStreamMatches(gpa, &frames, 5, 3, ApngOptions.fromFps(24, 2, .default), sc010_5_apng_loop_count);
}

test "SC-010-8: streaming APNG encoder keeps its staging buffer to one frame over 200 frames" {
    const gpa = std.testing.allocator;
    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();

    // `.store` gives every frame of the same size the same chunk bytes.
    var px: [16 * 16 * 4]u8 = undefined;
    var enc = try ApngEncoder.initToWriter(gpa, &aw.writer, 16, 16, 200, .{ .compression = .store });
    defer enc.deinit();

    var capacity_after_second: usize = 0;
    for (0..200) |i| {
        testFillSyntheticFrame(&px, @intCast(i));
        try enc.addFrame(&px);
        try std.testing.expectEqual(@as(usize, 0), enc.out.items.len);
        if (i == 1) capacity_after_second = enc.out.capacity;
        if (i >= 1) try std.testing.expectEqual(capacity_after_second, enc.out.capacity);
    }
    try enc.finish();
    try std.testing.expectEqual(@as(usize, 0), enc.out.items.len);
    try std.testing.expectEqual(capacity_after_second, enc.out.capacity);
}

test "FR-011: checkFrameCount accepts 1 to 1 << 30 frames" {
    try std.testing.expectError(error.InvalidFrameCount, checkFrameCount(0));
    try checkFrameCount(1);
    try checkFrameCount(1 << 30);
    try std.testing.expectError(error.InvalidFrameCount, checkFrameCount((1 << 30) + 1));
    try std.testing.expectError(error.InvalidFrameCount, checkFrameCount(std.math.maxInt(i32)));
    try std.testing.expectError(error.InvalidFrameCount, checkFrameCount(@as(u32, std.math.maxInt(i32)) + 1));
    try std.testing.expectError(error.InvalidFrameCount, checkFrameCount(std.math.maxInt(u32)));

    // `init` and `initToWriter` use the same check.
    const gpa = std.testing.allocator;
    try std.testing.expectError(error.InvalidFrameCount, ApngEncoder.init(gpa, 2, 2, (1 << 30) + 1, .{}));
    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    try std.testing.expectError(error.InvalidFrameCount, ApngEncoder.initToWriter(gpa, &aw.writer, 2, 2, (1 << 30) + 1, .{}));
    try std.testing.expectError(error.InvalidFrameCount, ApngEncoder.initToWriter(gpa, &aw.writer, 2, 2, 0, .{}));
    try std.testing.expectEqual(@as(usize, 0), aw.written().len);
}

test "FR-011: sequenceNumbersFor counts fcTL plus one per fdAT chunk" {
    for ([_]usize{ 0, 1, 1 << 24, (1 << 24) + 1 }) |len| {
        try std.testing.expectEqual(@as(u64, 1), sequenceNumbersFor(true, len));
    }
    try std.testing.expectEqual(@as(u64, 2), sequenceNumbersFor(false, 0));
    try std.testing.expectEqual(@as(u64, 2), sequenceNumbersFor(false, 1));
    try std.testing.expectEqual(@as(u64, 2), sequenceNumbersFor(false, 1 << 24));
    try std.testing.expectEqual(@as(u64, 3), sequenceNumbersFor(false, (1 << 24) + 1));
}

test "FR-011: a frame past the last sequence number fails before anything is written" {
    const gpa = std.testing.allocator;
    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    const f = testFrame(2, 2, 3);

    var enc = try ApngEncoder.initToWriter(gpa, &aw.writer, 2, 2, 4, .{});
    defer enc.deinit();
    try enc.addFrame(&f);

    // A later frame uses 2 numbers (fcTL, fdAT): the last would be maxInt(i32) + 1.
    enc.next_seq = std.math.maxInt(i32);
    const written = aw.written().len;
    const capacity = enc.out.capacity;
    try std.testing.expectError(error.SequenceNumberOverflow, enc.addFrame(&f));
    try std.testing.expectEqual(written, aw.written().len);
    try std.testing.expectEqual(@as(usize, 0), enc.out.items.len);
    try std.testing.expectEqual(capacity, enc.out.capacity);
    try std.testing.expectEqual(@as(u32, std.math.maxInt(i32)), enc.next_seq);
    try std.testing.expectEqual(@as(u32, 1), enc.frames_written);

    // One below: the last number is exactly maxInt(i32), so the frame is written.
    enc.next_seq = std.math.maxInt(i32) - 1;
    try enc.addFrame(&f);
    try std.testing.expect(aw.written().len > written);
    try std.testing.expectEqual(@as(u32, std.math.maxInt(i32)) + 1, enc.next_seq);
    try std.testing.expectEqual(@as(u32, 2), enc.frames_written);
    try std.testing.expectError(error.SequenceNumberOverflow, enc.addFrame(&f));
    try std.testing.expectEqual(@as(u32, 2), enc.frames_written);
}

test "streaming APNG encoder: finishAlloc is a misuse" {
    const gpa = std.testing.allocator;
    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    const f = testFrame(2, 2, 4);

    var enc = try ApngEncoder.initToWriter(gpa, &aw.writer, 2, 2, 1, .{});
    defer enc.deinit();
    try enc.addFrame(&f);
    try std.testing.expectError(error.StreamingEncoder, enc.finishAlloc());
}

test "streaming APNG encoder returns WriteFailed when its sink fails" {
    const gpa = std.testing.allocator;
    const f = testFrame(2, 2, 5);
    const frames = [_][]const u8{ &f, &f };

    // Byte counts at each step, from a sink that never fails.
    const full = try testStreamApngAlloc(gpa, &frames, 2, 2, .{});
    defer gpa.free(full);
    const header_len = 8 + (12 + 13) + (12 + 8); // signature, IHDR, acTL
    const iend_len = 12;

    // Too small for the header.
    {
        var buf: [header_len - 1]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        try std.testing.expectError(error.WriteFailed, ApngEncoder.initToWriter(gpa, &w, 2, 2, 2, .{}));
    }
    // Room for the header and the first frame only.
    {
        var enc_probe = try ApngEncoder.init(gpa, 2, 2, 2, .{});
        defer enc_probe.deinit();
        try enc_probe.addFrame(&f);
        const after_first = enc_probe.out.items.len;

        const buf = try gpa.alloc(u8, after_first);
        defer gpa.free(buf);
        var w: std.Io.Writer = .fixed(buf);
        var enc = try ApngEncoder.initToWriter(gpa, &w, 2, 2, 2, .{});
        defer enc.deinit();
        try enc.addFrame(&f);
        try std.testing.expectError(error.WriteFailed, enc.addFrame(&f));
    }
    // Room for everything but `IEND`.
    {
        const buf = try gpa.alloc(u8, full.len - iend_len);
        defer gpa.free(buf);
        var w: std.Io.Writer = .fixed(buf);
        var enc = try ApngEncoder.initToWriter(gpa, &w, 2, 2, 2, .{});
        defer enc.deinit();
        try enc.addFrame(&f);
        try enc.addFrame(&f);
        try std.testing.expectError(error.WriteFailed, enc.finish());
    }
}
