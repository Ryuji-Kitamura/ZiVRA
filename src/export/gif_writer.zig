//! Pure-Zig Animated GIF (GIF89a) encoder.
//!
//! - Colour quantization: per-frame median cut over a 15-bit (5:5:5) RGB
//!   histogram, producing a 256-entry local colour table for every frame.
//!   Each histogram bin keeps full-precision channel sums so that palette
//!   entries are true means, and pixels map to the nearest palette entry.
//!   Dithering is not implemented. The alpha channel is ignored (frames are
//!   treated as opaque).
//! - Compression: variable-width LZW (initial width `min_code_size + 1`,
//!   maximum 12 bits) with clear code reset when the dictionary is full.
//! - Looping: Netscape 2.0 application extension (`loop_count` 0 = forever).
//! - Timing: one Graphic Control Extension per frame (delay in 1/100 s).
//!
//! Frames are supplied one at a time as RGBA8 buffers (the same layout as
//! `png_writer.encodePngAlloc` and `VkContext.renderOffscreenFrame`), so an
//! exporter can render, encode, and free each frame without holding the whole
//! sequence in memory.

const std = @import("std");

pub const GifError = error{
    InvalidDimensions,
    InvalidBufferSize,
    NoFrames,
    AlreadyFinished,
    OutOfMemory,
    WriteFailed,
};

pub const GifOptions = struct {
    /// Netscape loop count. `0` loops forever.
    loop_count: u16 = 0,
    /// Default per-frame delay in 1/100 s (values below 2 are raised to 2,
    /// because most browsers replace 0/1 with a slow 10).
    delay_cs: u16 = 4,
};

/// Every frame uses a full 256-entry local colour table, so the LZW minimum
/// code size is fixed at 8.
const palette_size: usize = 256;
const gif_min_code_size: u8 = 8;

const lzw_max_code: u16 = 4096;
const lzw_max_width: u32 = 12;
const lzw_hash_size: usize = 8192; // power of two, > 2 * 4096 keeps probes short

const hist_bins: usize = 1 << 15;

/// Converts frames per second to a GIF delay in 1/100 s (rounded, minimum 2).
pub fn delayCsFromFps(fps: u32) u16 {
    if (fps == 0) return 10;
    const cs = (100 + fps / 2) / fps;
    return @intCast(std.math.clamp(cs, 2, 65535));
}

fn clampDelay(delay_cs: u16) u16 {
    return @max(delay_cs, 2);
}

const ImageDims = struct {
    width: u16,
    height: u16,
    pixel_count: usize,
};

fn validateDims(width: u32, height: u32) GifError!ImageDims {
    if (width == 0 or height == 0) return error.InvalidDimensions;
    if (width > std.math.maxInt(u16) or height > std.math.maxInt(u16)) return error.InvalidDimensions;
    const pixel_count = std.math.mul(usize, @as(usize, width), @as(usize, height)) catch return error.InvalidDimensions;
    _ = std.math.mul(usize, pixel_count, 4) catch return error.InvalidDimensions;
    return .{
        .width = @intCast(width),
        .height = @intCast(height),
        .pixel_count = pixel_count,
    };
}

// ---------------------------------------------------------------------------
// Median-cut quantization
// ---------------------------------------------------------------------------

const Bin = struct {
    key: u16,
    count: u32,
};

const Box = struct {
    start: usize,
    end: usize,
};

fn binKey(r: u8, g: u8, b: u8) u16 {
    return (@as(u16, r >> 3) << 10) | (@as(u16, g >> 3) << 5) | @as(u16, b >> 3);
}

fn keyChannel(key: u16, channel: u8) u8 {
    return switch (channel) {
        0 => @intCast((key >> 10) & 31),
        1 => @intCast((key >> 5) & 31),
        else => @intCast(key & 31),
    };
}

fn binLessThan(channel: u8, a: Bin, b: Bin) bool {
    return keyChannel(a.key, channel) < keyChannel(b.key, channel);
}

const Quantizer = struct {
    hist_count: []u32,
    hist_sum: [][3]u64,
    bins: []Bin,
    nearest: []i16,
    palette: [palette_size][3]u8 = undefined,
    color_count: usize = 0,

    fn init(gpa: std.mem.Allocator) error{OutOfMemory}!Quantizer {
        const hist_count = try gpa.alloc(u32, hist_bins);
        errdefer gpa.free(hist_count);
        const hist_sum = try gpa.alloc([3]u64, hist_bins);
        errdefer gpa.free(hist_sum);
        const bins = try gpa.alloc(Bin, hist_bins);
        errdefer gpa.free(bins);
        const nearest = try gpa.alloc(i16, hist_bins);
        return .{
            .hist_count = hist_count,
            .hist_sum = hist_sum,
            .bins = bins,
            .nearest = nearest,
        };
    }

    fn deinit(self: *Quantizer, gpa: std.mem.Allocator) void {
        gpa.free(self.hist_count);
        gpa.free(self.hist_sum);
        gpa.free(self.bins);
        gpa.free(self.nearest);
    }

    /// Builds `palette` from `rgba` (`pixel_count` pixels) with median cut.
    fn buildPalette(self: *Quantizer, rgba: []const u8, pixel_count: usize) void {
        @memset(self.hist_count, 0);
        @memset(self.hist_sum, .{ 0, 0, 0 });

        for (0..pixel_count) |p| {
            const r = rgba[p * 4 + 0];
            const g = rgba[p * 4 + 1];
            const b = rgba[p * 4 + 2];
            const key = binKey(r, g, b);
            self.hist_count[key] += 1;
            self.hist_sum[key][0] += r;
            self.hist_sum[key][1] += g;
            self.hist_sum[key][2] += b;
        }

        var bin_count: usize = 0;
        for (self.hist_count, 0..) |count, key| {
            if (count == 0) continue;
            self.bins[bin_count] = .{ .key = @intCast(key), .count = count };
            bin_count += 1;
        }

        var boxes: [palette_size]Box = undefined;
        boxes[0] = .{ .start = 0, .end = bin_count };
        var box_count: usize = 1;

        while (box_count < palette_size) {
            // Pick the splittable box with the largest (channel range x population).
            var best_box: ?usize = null;
            var best_score: u64 = 0;
            var best_channel: u8 = 0;
            for (boxes[0..box_count], 0..) |box, bi| {
                if (box.end - box.start < 2) continue;
                var lo: [3]u8 = .{ 31, 31, 31 };
                var hi: [3]u8 = .{ 0, 0, 0 };
                var population: u64 = 0;
                for (self.bins[box.start..box.end]) |bin| {
                    population += bin.count;
                    for (0..3) |c| {
                        const v = keyChannel(bin.key, @intCast(c));
                        lo[c] = @min(lo[c], v);
                        hi[c] = @max(hi[c], v);
                    }
                }
                var channel: u8 = 0;
                var range: u8 = hi[0] - lo[0];
                if (hi[1] - lo[1] > range) {
                    channel = 1;
                    range = hi[1] - lo[1];
                }
                if (hi[2] - lo[2] > range) {
                    channel = 2;
                    range = hi[2] - lo[2];
                }
                // Distinct keys guarantee range > 0 whenever the box has >= 2 bins.
                const score = @as(u64, range) * population;
                if (best_box == null or score > best_score) {
                    best_box = bi;
                    best_score = score;
                    best_channel = channel;
                }
            }

            const bi = best_box orelse break;
            const box = boxes[bi];
            const slice = self.bins[box.start..box.end];
            std.mem.sort(Bin, slice, best_channel, binLessThan);

            var total: u64 = 0;
            for (slice) |bin| total += bin.count;
            var acc: u64 = 0;
            var split: usize = box.start + 1;
            for (slice, 0..) |bin, i| {
                acc += bin.count;
                if (acc * 2 >= total) {
                    split = box.start + i + 1;
                    break;
                }
            }
            if (split >= box.end) split = box.end - 1;
            if (split <= box.start) split = box.start + 1;

            boxes[bi] = .{ .start = box.start, .end = split };
            boxes[box_count] = .{ .start = split, .end = box.end };
            box_count += 1;
        }

        for (&self.palette) |*entry| entry.* = .{ 0, 0, 0 };
        self.color_count = 0;
        for (boxes[0..box_count]) |box| {
            if (box.end <= box.start) continue;
            var count: u64 = 0;
            var sum: [3]u64 = .{ 0, 0, 0 };
            for (self.bins[box.start..box.end]) |bin| {
                count += bin.count;
                for (0..3) |c| sum[c] += self.hist_sum[bin.key][c];
            }
            for (0..3) |c| {
                self.palette[self.color_count][c] = @intCast((sum[c] + count / 2) / count);
            }
            self.color_count += 1;
        }
        if (self.color_count == 0) self.color_count = 1;
    }

    fn nearestIndex(self: *Quantizer, key: u16) u8 {
        const cached = self.nearest[key];
        if (cached >= 0) return @intCast(cached);

        // Match the bin's mean colour (every looked-up key has count > 0).
        const count: u64 = @max(self.hist_count[key], 1);
        const sum = self.hist_sum[key];
        const r: i32 = @intCast((sum[0] + count / 2) / count);
        const g: i32 = @intCast((sum[1] + count / 2) / count);
        const b: i32 = @intCast((sum[2] + count / 2) / count);

        var best: usize = 0;
        var best_dist: i32 = std.math.maxInt(i32);
        for (self.palette[0..self.color_count], 0..) |entry, i| {
            const dr = r - @as(i32, entry[0]);
            const dg = g - @as(i32, entry[1]);
            const db = b - @as(i32, entry[2]);
            const dist = dr * dr + dg * dg + db * db;
            if (dist < best_dist) {
                best_dist = dist;
                best = i;
            }
        }
        self.nearest[key] = @intCast(best);
        return @intCast(best);
    }

    /// Maps every pixel of `rgba` to a palette index in `indices`.
    fn mapPixels(self: *Quantizer, rgba: []const u8, indices: []u8) void {
        @memset(self.nearest, -1);
        for (indices, 0..) |*dst, p| {
            dst.* = self.nearestIndex(binKey(rgba[p * 4 + 0], rgba[p * 4 + 1], rgba[p * 4 + 2]));
        }
    }
};

// ---------------------------------------------------------------------------
// LZW
// ---------------------------------------------------------------------------

const LzwTable = struct {
    keys: []u32,
    vals: []u16,

    fn init(gpa: std.mem.Allocator) error{OutOfMemory}!LzwTable {
        const keys = try gpa.alloc(u32, lzw_hash_size);
        errdefer gpa.free(keys);
        const vals = try gpa.alloc(u16, lzw_hash_size);
        return .{ .keys = keys, .vals = vals };
    }

    fn deinit(self: *LzwTable, gpa: std.mem.Allocator) void {
        gpa.free(self.keys);
        gpa.free(self.vals);
    }

    fn reset(self: *LzwTable) void {
        @memset(self.keys, 0);
    }

    fn makeKey(prefix: u16, k: u8) u32 {
        // +1 so that 0 marks an empty slot.
        return ((@as(u32, prefix) << 8) | k) + 1;
    }

    /// Returns the slot holding `key`, or the empty slot where it belongs.
    fn find(self: *const LzwTable, key: u32) usize {
        var slot: usize = @intCast((key *% 0x9E3779B1) >> 19);
        while (true) {
            const existing = self.keys[slot];
            if (existing == 0 or existing == key) return slot;
            slot = (slot + 1) & (lzw_hash_size - 1);
        }
    }
};

/// Packs variable-width codes LSB-first into bytes handed to `Sink.writeByte`.
fn BitPacker(comptime Sink: type) type {
    return struct {
        sink: *Sink,
        acc: u32 = 0,
        nbits: u32 = 0,

        const Self = @This();

        fn put(self: *Self, code: u16, width: u32) !void {
            self.acc |= @as(u32, code) << @intCast(self.nbits);
            self.nbits += width;
            while (self.nbits >= 8) {
                try self.sink.writeByte(@truncate(self.acc));
                self.acc >>= 8;
                self.nbits -= 8;
            }
        }

        fn flush(self: *Self) !void {
            if (self.nbits > 0) {
                try self.sink.writeByte(@truncate(self.acc));
                self.acc = 0;
                self.nbits = 0;
            }
        }
    };
}

/// Writes the GIF LZW code stream for `indices` to `sink` (a pointer to a
/// value with `fn writeByte(self, u8) !void`).
///
/// Code width rules (kept in step with a standard decoder):
/// - after a clear code the width is `min_code_size + 1`;
/// - after emitting a code the encoder registers a new entry; when the
///   registered code equals `1 << width` the width grows (max 12);
/// - when the dictionary is full (4096) a clear code is emitted instead;
/// - after the last data code the decoder still registers one entry, so the
///   encoder performs the same width update before writing the EOI code.
fn lzwEncode(table: *LzwTable, indices: []const u8, min_code_size: u8, sink: anytype) !void {
    std.debug.assert(min_code_size >= 2 and min_code_size <= 8);

    var bits = BitPacker(@TypeOf(sink.*)){ .sink = sink };
    const clear: u16 = @as(u16, 1) << @intCast(min_code_size);
    const eoi: u16 = clear + 1;
    const initial_width: u32 = @as(u32, min_code_size) + 1;

    var next: u16 = clear + 2;
    var width: u32 = initial_width;
    table.reset();

    try bits.put(clear, width);
    if (indices.len == 0) {
        try bits.put(eoi, width);
        try bits.flush();
        return;
    }

    var prefix: u16 = indices[0];
    for (indices[1..]) |k| {
        const key = LzwTable.makeKey(prefix, k);
        const slot = table.find(key);
        if (table.keys[slot] == key) {
            prefix = table.vals[slot];
            continue;
        }

        try bits.put(prefix, width);
        if (next < lzw_max_code) {
            table.keys[slot] = key;
            table.vals[slot] = next;
            next += 1;
            if (next > (@as(u32, 1) << @intCast(width)) and width < lzw_max_width) width += 1;
        } else {
            try bits.put(clear, width);
            table.reset();
            next = clear + 2;
            width = initial_width;
        }
        prefix = k;
    }

    try bits.put(prefix, width);
    if (next < lzw_max_code) {
        next += 1;
        if (next > (@as(u32, 1) << @intCast(width)) and width < lzw_max_width) width += 1;
    }
    try bits.put(eoi, width);
    try bits.flush();
}

/// Splits bytes into GIF data sub-blocks (length byte + up to 255 bytes).
const SubBlockSink = struct {
    out: *std.Io.Writer,
    buf: [255]u8 = undefined,
    len: usize = 0,

    fn writeByte(self: *SubBlockSink, b: u8) !void {
        self.buf[self.len] = b;
        self.len += 1;
        if (self.len == self.buf.len) try self.flushBlock();
    }

    fn flushBlock(self: *SubBlockSink) !void {
        if (self.len == 0) return;
        try self.out.writeAll(&[_]u8{@intCast(self.len)});
        try self.out.writeAll(self.buf[0..self.len]);
        self.len = 0;
    }
};

const ListSink = struct {
    list: *std.ArrayList(u8),
    gpa: std.mem.Allocator,

    fn writeByte(self: *ListSink, b: u8) error{OutOfMemory}!void {
        try self.list.append(self.gpa, b);
    }
};

/// Encodes `indices` (each `< 1 << min_code_size`) into a raw GIF LZW code
/// stream without sub-block framing. Caller owns the returned memory.
pub fn lzwEncodeAlloc(gpa: std.mem.Allocator, indices: []const u8, min_code_size: u8) error{ OutOfMemory, InvalidCodeSize }![]u8 {
    if (min_code_size < 2 or min_code_size > 8) return error.InvalidCodeSize;
    const limit: u16 = @as(u16, 1) << @intCast(min_code_size);
    for (indices) |v| {
        if (v >= limit) return error.InvalidCodeSize;
    }

    var table = try LzwTable.init(gpa);
    defer table.deinit(gpa);

    var list: std.ArrayList(u8) = .empty;
    errdefer list.deinit(gpa);
    var sink = ListSink{ .list = &list, .gpa = gpa };
    try lzwEncode(&table, indices, min_code_size, &sink);
    return try list.toOwnedSlice(gpa);
}

// ---------------------------------------------------------------------------
// Encoder
// ---------------------------------------------------------------------------

/// Incremental GIF89a writer. Usage:
///
/// ```
/// var enc = try GifEncoder.init(gpa, out, width, height, .{ .delay_cs = delayCsFromFps(fps) });
/// defer enc.deinit();
/// for (frames) |rgba| try enc.addFrame(rgba);
/// try enc.finish();
/// ```
///
/// `out` receives the header in `init`, one image per `addFrame`, and the
/// trailer in `finish`. The caller flushes `out` afterwards (for a file
/// writer, map `error.WriteFailed` to `file_writer.err.?` as `png_writer`
/// does).
pub const GifEncoder = struct {
    gpa: std.mem.Allocator,
    out: *std.Io.Writer,
    width: u16,
    height: u16,
    pixel_count: usize,
    options: GifOptions,
    frames_written: u32 = 0,
    finished: bool = false,
    quantizer: Quantizer,
    lzw: LzwTable,
    indices: []u8,

    pub fn init(
        gpa: std.mem.Allocator,
        out: *std.Io.Writer,
        width: u32,
        height: u32,
        options: GifOptions,
    ) GifError!GifEncoder {
        const dims = try validateDims(width, height);

        var quantizer = try Quantizer.init(gpa);
        errdefer quantizer.deinit(gpa);
        var lzw = try LzwTable.init(gpa);
        errdefer lzw.deinit(gpa);
        const indices = try gpa.alloc(u8, dims.pixel_count);
        errdefer gpa.free(indices);

        // Header + Logical Screen Descriptor (no global colour table).
        try out.writeAll("GIF89a");
        try out.writeInt(u16, dims.width, .little);
        try out.writeInt(u16, dims.height, .little);
        // Packed: GCT flag 0, colour resolution 7 (8 bits), sort 0, GCT size 0.
        try out.writeAll(&[_]u8{ 0x70, 0, 0 });

        // Netscape 2.0 looping application extension.
        try out.writeAll(&[_]u8{ 0x21, 0xFF, 0x0B });
        try out.writeAll("NETSCAPE2.0");
        try out.writeAll(&[_]u8{ 0x03, 0x01 });
        try out.writeInt(u16, options.loop_count, .little);
        try out.writeAll(&[_]u8{0x00});

        return .{
            .gpa = gpa,
            .out = out,
            .width = dims.width,
            .height = dims.height,
            .pixel_count = dims.pixel_count,
            .options = options,
            .quantizer = quantizer,
            .lzw = lzw,
            .indices = indices,
        };
    }

    pub fn deinit(self: *GifEncoder) void {
        self.quantizer.deinit(self.gpa);
        self.lzw.deinit(self.gpa);
        self.gpa.free(self.indices);
    }

    /// Appends one RGBA8 frame (`width * height * 4` bytes) using the default delay.
    pub fn addFrame(self: *GifEncoder, rgba: []const u8) GifError!void {
        return self.addFrameWithDelay(rgba, self.options.delay_cs);
    }

    /// Appends one RGBA8 frame shown for `delay_cs` hundredths of a second.
    pub fn addFrameWithDelay(self: *GifEncoder, rgba: []const u8, delay_cs: u16) GifError!void {
        if (self.finished) return error.AlreadyFinished;
        if (rgba.len < self.pixel_count * 4) return error.InvalidBufferSize;

        self.quantizer.buildPalette(rgba, self.pixel_count);
        self.quantizer.mapPixels(rgba, self.indices);

        const out = self.out;

        // Graphic Control Extension: disposal 1 (leave in place), no transparency.
        try out.writeAll(&[_]u8{ 0x21, 0xF9, 0x04, 0x04 });
        try out.writeInt(u16, clampDelay(delay_cs), .little);
        try out.writeAll(&[_]u8{ 0x00, 0x00 });

        // Image Descriptor with a 256-entry local colour table.
        try out.writeAll(&[_]u8{0x2C});
        try out.writeInt(u16, 0, .little);
        try out.writeInt(u16, 0, .little);
        try out.writeInt(u16, self.width, .little);
        try out.writeInt(u16, self.height, .little);
        try out.writeAll(&[_]u8{0x80 | 0x07});

        var table_bytes: [palette_size * 3]u8 = undefined;
        for (self.quantizer.palette, 0..) |entry, i| {
            table_bytes[i * 3 + 0] = entry[0];
            table_bytes[i * 3 + 1] = entry[1];
            table_bytes[i * 3 + 2] = entry[2];
        }
        try out.writeAll(&table_bytes);

        try out.writeAll(&[_]u8{gif_min_code_size});
        var sink = SubBlockSink{ .out = out };
        try lzwEncode(&self.lzw, self.indices, gif_min_code_size, &sink);
        try sink.flushBlock();
        try out.writeAll(&[_]u8{0x00});

        self.frames_written += 1;
    }

    /// Writes the GIF trailer. At least one frame must have been added.
    pub fn finish(self: *GifEncoder) GifError!void {
        if (self.finished) return error.AlreadyFinished;
        if (self.frames_written == 0) return error.NoFrames;
        try self.out.writeAll(&[_]u8{0x3B});
        self.finished = true;
    }
};

fn encodeFramesTo(
    gpa: std.mem.Allocator,
    out: *std.Io.Writer,
    frames: []const []const u8,
    width: u32,
    height: u32,
    options: GifOptions,
) GifError!void {
    if (frames.len == 0) return error.NoFrames;
    var enc = try GifEncoder.init(gpa, out, width, height, options);
    defer enc.deinit();
    for (frames) |rgba| try enc.addFrame(rgba);
    try enc.finish();
}

/// Encodes all `frames` (RGBA8) into an in-memory GIF89a. Caller owns the result.
pub fn encodeGifAlloc(
    gpa: std.mem.Allocator,
    frames: []const []const u8,
    width: u32,
    height: u32,
    options: GifOptions,
) GifError![]u8 {
    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    try encodeFramesTo(gpa, &aw.writer, frames, width, height, options);
    return try aw.toOwnedSlice();
}

/// Encodes all `frames` (RGBA8) as an animated GIF and writes it to `path`.
pub fn writeGifFile(
    io: std.Io,
    gpa: std.mem.Allocator,
    path: []const u8,
    frames: []const []const u8,
    width: u32,
    height: u32,
    options: GifOptions,
) !void {
    var file = try std.Io.Dir.cwd().createFile(io, path, .{ .truncate = true });
    defer file.close(io);

    var write_buf: [16 * 1024]u8 = undefined;
    var file_writer = file.writer(io, &write_buf);

    encodeFramesTo(gpa, &file_writer.interface, frames, width, height, options) catch |err| switch (err) {
        error.WriteFailed => return file_writer.err.?,
        else => |e| return e,
    };
    try file_writer.flush();
}

// ---------------------------------------------------------------------------
// Unit tests
// ---------------------------------------------------------------------------

/// Reference GIF LZW decoder used only by the tests.
fn testLzwDecodeAlloc(gpa: std.mem.Allocator, data: []const u8, min_code_size: u8) ![]u8 {
    const clear: u16 = @as(u16, 1) << @intCast(min_code_size);
    const eoi: u16 = clear + 1;
    const initial_width: u32 = @as(u32, min_code_size) + 1;

    var prefix: [4096]u16 = undefined;
    var suffix: [4096]u8 = undefined;
    var stack: [4096]u8 = undefined;

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);

    var width: u32 = initial_width;
    var next: u16 = clear + 2;
    var prev: ?u16 = null;

    var bit_pos: usize = 0;
    const total_bits = data.len * 8;

    while (true) {
        if (bit_pos + width > total_bits) return error.TruncatedStream;
        var code: u16 = 0;
        for (0..width) |i| {
            const bp = bit_pos + i;
            const bit = (data[bp / 8] >> @intCast(bp % 8)) & 1;
            code |= @as(u16, bit) << @intCast(i);
        }
        bit_pos += width;

        if (code == clear) {
            width = initial_width;
            next = clear + 2;
            prev = null;
            continue;
        }
        if (code == eoi) break;

        const p = prev orelse {
            if (code >= clear) return error.InvalidCode;
            try out.append(gpa, @intCast(code));
            prev = code;
            continue;
        };

        // Expand `code` (or the KwKwK case) into `stack`, reversed.
        var cur: u16 = undefined;
        var tail: ?u8 = null;
        if (code < next) {
            cur = code;
        } else if (code == next) {
            cur = p;
        } else return error.InvalidCode;

        var depth: usize = 0;
        while (cur >= clear) {
            stack[depth] = suffix[cur];
            depth += 1;
            cur = prefix[cur];
        }
        stack[depth] = @intCast(cur);
        depth += 1;
        const first = stack[depth - 1];
        if (code == next) tail = first;

        var i = depth;
        while (i > 0) {
            i -= 1;
            try out.append(gpa, stack[i]);
        }
        if (tail) |t| try out.append(gpa, t);

        if (next < 4096) {
            prefix[next] = p;
            suffix[next] = first;
            next += 1;
            if (next == (@as(u32, 1) << @intCast(width)) and width < 12) width += 1;
        }
        prev = code;
    }
    return try out.toOwnedSlice(gpa);
}

fn expectLzwRoundTrip(indices: []const u8, min_code_size: u8) !void {
    const gpa = std.testing.allocator;
    const encoded = try lzwEncodeAlloc(gpa, indices, min_code_size);
    defer gpa.free(encoded);
    const decoded = try testLzwDecodeAlloc(gpa, encoded, min_code_size);
    defer gpa.free(decoded);
    try std.testing.expectEqualSlices(u8, indices, decoded);
}

test "LZW round-trip: uniform (KwKwK), random beyond 4096 codes, and small alphabets" {
    const gpa = std.testing.allocator;

    // Single value: exercises the KwKwK path and widths growing to 12.
    const uniform = try gpa.alloc(u8, 70_000);
    defer gpa.free(uniform);
    @memset(uniform, 7);
    try expectLzwRoundTrip(uniform, 8);

    // High-entropy data: dictionary fills, forcing clear codes at 12 bits.
    var prng = std.Random.DefaultPrng.init(0x61F0_1A2B_3C4D_5E6F);
    const rand = prng.random();
    const noisy = try gpa.alloc(u8, 50_000);
    defer gpa.free(noisy);
    for (noisy) |*v| v.* = rand.int(u8);
    try expectLzwRoundTrip(noisy, 8);

    // Low-entropy 2-bit alphabet with the minimum code size.
    const small = try gpa.alloc(u8, 20_000);
    defer gpa.free(small);
    for (small, 0..) |*v, i| v.* = @intCast((i / 3 + rand.intRangeAtMost(usize, 0, 1)) % 4);
    try expectLzwRoundTrip(small, 2);

    // Tiny inputs around the first width boundaries.
    for (1..40) |n| {
        var buf: [40]u8 = undefined;
        for (buf[0..n], 0..) |*v, i| v.* = @intCast((i * 5 + i / 2) % 4);
        try expectLzwRoundTrip(buf[0..n], 2);
        try expectLzwRoundTrip(buf[0..n], 8);
    }

    try std.testing.expectError(error.InvalidCodeSize, lzwEncodeAlloc(gpa, &.{4}, 2));
}

const ParsedGif = struct {
    width: u16,
    height: u16,
    frame_count: usize,
    loop_count: ?u16,
    delays: [8]u16,
    ended_with_trailer: bool,
    first_frame_indices: ?[]u8,
    first_frame_palette: [palette_size][3]u8,
};

fn readSubBlocks(gpa: std.mem.Allocator, data: []const u8, pos: *usize, collect: ?*std.ArrayList(u8)) !void {
    while (true) {
        if (pos.* >= data.len) return error.Truncated;
        const len = data[pos.*];
        pos.* += 1;
        if (len == 0) return;
        if (pos.* + len > data.len) return error.Truncated;
        if (collect) |list| try list.appendSlice(gpa, data[pos.* .. pos.* + len]);
        pos.* += len;
    }
}

/// Walks the GIF block structure; decodes the first frame's indices.
fn testParseGif(gpa: std.mem.Allocator, data: []const u8) !ParsedGif {
    if (data.len < 13) return error.Truncated;
    if (!std.mem.eql(u8, data[0..6], "GIF89a")) return error.BadHeader;

    var parsed = ParsedGif{
        .width = std.mem.readInt(u16, data[6..8], .little),
        .height = std.mem.readInt(u16, data[8..10], .little),
        .frame_count = 0,
        .loop_count = null,
        .delays = @splat(0),
        .ended_with_trailer = false,
        .first_frame_indices = null,
        .first_frame_palette = undefined,
    };
    errdefer if (parsed.first_frame_indices) |idx| gpa.free(idx);

    if (data[10] & 0x80 != 0) return error.UnexpectedGlobalTable;
    var pos: usize = 13;

    while (pos < data.len) {
        const tag = data[pos];
        pos += 1;
        switch (tag) {
            0x21 => {
                const label = data[pos];
                pos += 1;
                if (label == 0xFF and std.mem.eql(u8, data[pos + 1 .. pos + 12], "NETSCAPE2.0")) {
                    pos += 12;
                    // Sub-block: 0x03 0x01 loop_lo loop_hi
                    parsed.loop_count = std.mem.readInt(u16, data[pos + 2 ..][0..2], .little);
                    try readSubBlocks(gpa, data, &pos, null);
                } else if (label == 0xF9) {
                    const delay = std.mem.readInt(u16, data[pos + 2 ..][0..2], .little);
                    if (parsed.frame_count < parsed.delays.len) parsed.delays[parsed.frame_count] = delay;
                    try readSubBlocks(gpa, data, &pos, null);
                } else {
                    try readSubBlocks(gpa, data, &pos, null);
                }
            },
            0x2C => {
                if (pos + 9 > data.len) return error.Truncated;
                const fw = std.mem.readInt(u16, data[pos + 4 ..][0..2], .little);
                const fh = std.mem.readInt(u16, data[pos + 6 ..][0..2], .little);
                const packed_byte = data[pos + 8];
                pos += 9;
                if (packed_byte & 0x80 == 0) return error.MissingLocalTable;
                const table_len = @as(usize, 3) << @intCast((packed_byte & 0x07) + 1);
                const table = data[pos .. pos + table_len];
                pos += table_len;
                const mcs = data[pos];
                pos += 1;

                var lzw_bytes: std.ArrayList(u8) = .empty;
                defer lzw_bytes.deinit(gpa);
                try readSubBlocks(gpa, data, &pos, &lzw_bytes);

                if (parsed.frame_count == 0) {
                    for (0..palette_size) |i| {
                        parsed.first_frame_palette[i] = .{ table[i * 3], table[i * 3 + 1], table[i * 3 + 2] };
                    }
                    const decoded = try testLzwDecodeAlloc(gpa, lzw_bytes.items, mcs);
                    if (decoded.len != @as(usize, fw) * fh) {
                        gpa.free(decoded);
                        return error.PixelCountMismatch;
                    }
                    parsed.first_frame_indices = decoded;
                }
                parsed.frame_count += 1;
            },
            0x3B => {
                parsed.ended_with_trailer = true;
                if (pos != data.len) return error.TrailingBytes;
                break;
            },
            else => return error.UnknownBlock,
        }
    }
    return parsed;
}

fn makeTestFrame(gpa: std.mem.Allocator, width: u32, height: u32, phase: u32) ![]u8 {
    const buf = try gpa.alloc(u8, width * height * 4);
    for (0..height) |y| {
        for (0..width) |x| {
            const i = (y * width + x) * 4;
            buf[i + 0] = @intCast((x * 255) / (width - 1));
            buf[i + 1] = @intCast((y * 255) / (height - 1));
            buf[i + 2] = @intCast(((x + y + phase) * 9) % 256);
            buf[i + 3] = 255;
        }
    }
    return buf;
}

test "GIF89a header, Netscape loop, GCE delay, frame count, and trailer" {
    const gpa = std.testing.allocator;
    const width: u32 = 37;
    const height: u32 = 23;

    var frames: [3][]u8 = undefined;
    var made: usize = 0;
    defer for (frames[0..made]) |f| gpa.free(f);
    for (&frames, 0..) |*f, i| {
        f.* = try makeTestFrame(gpa, width, height, @intCast(i * 5));
        made += 1;
    }
    const frame_slices = [_][]const u8{ frames[0], frames[1], frames[2] };

    const gif = try encodeGifAlloc(gpa, &frame_slices, width, height, .{
        .loop_count = 0,
        .delay_cs = delayCsFromFps(25),
    });
    defer gpa.free(gif);

    try std.testing.expectEqualStrings("GIF89a", gif[0..6]);
    try std.testing.expectEqual(@as(u8, 0x3B), gif[gif.len - 1]);

    const parsed = try testParseGif(gpa, gif);
    defer if (parsed.first_frame_indices) |idx| gpa.free(idx);

    try std.testing.expectEqual(@as(u16, width), parsed.width);
    try std.testing.expectEqual(@as(u16, height), parsed.height);
    try std.testing.expectEqual(@as(usize, 3), parsed.frame_count);
    try std.testing.expectEqual(@as(?u16, 0), parsed.loop_count);
    try std.testing.expectEqual(@as(u16, 4), parsed.delays[0]);
    try std.testing.expectEqual(@as(u16, 4), parsed.delays[2]);
    try std.testing.expect(parsed.ended_with_trailer);
    try std.testing.expect(parsed.first_frame_indices != null);
}

test "GIF quantization is exact for few colours and decodes back to the source pixels" {
    const gpa = std.testing.allocator;
    const width: u32 = 300; // > 255 bytes of LZW output, so several sub-blocks
    const height: u32 = 40;
    const colors = [_][3]u8{
        .{ 0, 0, 0 },
        .{ 255, 255, 255 },
        .{ 200, 30, 60 },
        .{ 17, 140, 250 },
        .{ 90, 90, 10 },
    };

    const rgba = try gpa.alloc(u8, width * height * 4);
    defer gpa.free(rgba);
    for (0..height) |y| {
        for (0..width) |x| {
            const c = colors[(x / 7 + y * 3 + (x * y) % 5) % colors.len];
            const i = (y * width + x) * 4;
            rgba[i + 0] = c[0];
            rgba[i + 1] = c[1];
            rgba[i + 2] = c[2];
            rgba[i + 3] = 255;
        }
    }

    const gif = try encodeGifAlloc(gpa, &[_][]const u8{rgba}, width, height, .{ .loop_count = 3 });
    defer gpa.free(gif);

    const parsed = try testParseGif(gpa, gif);
    defer if (parsed.first_frame_indices) |idx| gpa.free(idx);

    try std.testing.expectEqual(@as(usize, 1), parsed.frame_count);
    try std.testing.expectEqual(@as(?u16, 3), parsed.loop_count);
    const indices = parsed.first_frame_indices.?;
    for (0..width * height) |p| {
        const entry = parsed.first_frame_palette[indices[p]];
        try std.testing.expectEqual(rgba[p * 4 + 0], entry[0]);
        try std.testing.expectEqual(rgba[p * 4 + 1], entry[1]);
        try std.testing.expectEqual(rgba[p * 4 + 2], entry[2]);
    }
}

test "GIF median-cut quantization keeps mean channel error small on a dense colour image" {
    const gpa = std.testing.allocator;
    const width: u32 = 64;
    const height: u32 = 64;
    const rgba = try makeTestFrame(gpa, width, height, 0);
    defer gpa.free(rgba);

    const gif = try encodeGifAlloc(gpa, &[_][]const u8{rgba}, width, height, .{});
    defer gpa.free(gif);
    const parsed = try testParseGif(gpa, gif);
    defer if (parsed.first_frame_indices) |idx| gpa.free(idx);

    var total_err: u64 = 0;
    const indices = parsed.first_frame_indices.?;
    for (0..width * height) |p| {
        const entry = parsed.first_frame_palette[indices[p]];
        for (0..3) |c| {
            const a: i32 = rgba[p * 4 + c];
            const b: i32 = entry[c];
            total_err += @abs(a - b);
        }
    }
    const mean_err = @as(f64, @floatFromInt(total_err)) / @as(f64, @floatFromInt(width * height * 3));
    try std.testing.expect(mean_err < 24.0);
}

test "GIF encoder validation errors" {
    const gpa = std.testing.allocator;
    const px = [_]u8{ 1, 2, 3, 255 };
    try std.testing.expectError(error.InvalidDimensions, encodeGifAlloc(gpa, &[_][]const u8{&px}, 0, 1, .{}));
    try std.testing.expectError(error.InvalidDimensions, encodeGifAlloc(gpa, &[_][]const u8{&px}, 70_000, 1, .{}));
    try std.testing.expectError(error.InvalidBufferSize, encodeGifAlloc(gpa, &[_][]const u8{px[0..3]}, 1, 1, .{}));
    try std.testing.expectError(error.NoFrames, encodeGifAlloc(gpa, &[_][]const u8{}, 1, 1, .{}));

    try std.testing.expectEqual(@as(u16, 3), delayCsFromFps(30));
    try std.testing.expectEqual(@as(u16, 2), delayCsFromFps(120));
    try std.testing.expectEqual(@as(u16, 100), delayCsFromFps(1));
}
