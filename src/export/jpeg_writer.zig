//! Pure-Zig baseline JPEG (JFIF) encoder (`FR-008`).
//!
//! - Input: RGBA8 (`width * height * 4` bytes), same as `png_writer`. Alpha is ignored.
//! - Color: JFIF RGB -> YCbCr (ITU-R BT.601 full range).
//! - Chroma subsampling: **4:4:4** (no subsampling, H=V=1 for all components),
//!   which keeps thin colormap lines and HUD text free of chroma bleeding.
//! - 8x8 float FDCT, quality `1..100` scaling of the ITU-T T.81 Annex K.1
//!   tables (IJG formula), zig-zag scan, standard Annex K.3 Huffman tables,
//!   0xFF byte stuffing. Image edges are padded by replicating edge pixels.
//! - Output segments: SOI, APP0 (JFIF 1.01), DQT, SOF0, DHT, SOS, data, EOI.

const std = @import("std");

pub const Error = error{
    InvalidDimensions,
    InvalidBufferSize,
    InvalidQuality,
    OutOfMemory,
};

/// Default `jpeg_quality` (`data-model.md` `MediaExportOptions`).
pub const default_quality: u8 = 90;

/// `zigzag[k]` is the natural (row-major) index of the k-th zig-zag coefficient.
const zigzag = [64]u8{
    0,  1,  8,  16, 9,  2,  3,  10,
    17, 24, 32, 25, 18, 11, 4,  5,
    12, 19, 26, 33, 40, 48, 41, 34,
    27, 20, 13, 6,  7,  14, 21, 28,
    35, 42, 49, 56, 57, 50, 43, 36,
    29, 22, 15, 23, 30, 37, 44, 51,
    58, 59, 52, 45, 38, 31, 39, 46,
    53, 60, 61, 54, 47, 55, 62, 63,
};

/// Unscaled quantization tables in **zig-zag order** (T.81 Annex K.1,
/// converted from natural order; same values as Go's `image/jpeg`).
const base_quant_zz = [2][64]u8{
    // Luminance.
    .{
        16,  11,  12,  14,  12,  10,  16,  14,
        13,  14,  18,  17,  16,  19,  24,  40,
        26,  24,  22,  22,  24,  49,  35,  37,
        29,  40,  58,  51,  61,  60,  57,  51,
        56,  55,  64,  72,  92,  78,  64,  68,
        87,  69,  55,  56,  80,  109, 81,  87,
        95,  98,  103, 104, 103, 62,  77,  113,
        121, 112, 100, 120, 92,  101, 103, 99,
    },
    // Chrominance.
    .{
        17, 18, 18, 24, 21, 24, 47, 26,
        26, 47, 99, 66, 56, 66, 99, 99,
        99, 99, 99, 99, 99, 99, 99, 99,
        99, 99, 99, 99, 99, 99, 99, 99,
        99, 99, 99, 99, 99, 99, 99, 99,
        99, 99, 99, 99, 99, 99, 99, 99,
        99, 99, 99, 99, 99, 99, 99, 99,
        99, 99, 99, 99, 99, 99, 99, 99,
    },
};

const HuffSpec = struct {
    /// `bits[i]` = number of codes of length `i + 1`.
    bits: [16]u8,
    vals: []const u8,
};

// Standard Huffman tables (T.81 Annex K.3).
const dc_lum_spec: HuffSpec = .{
    .bits = .{ 0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0 },
    .vals = &.{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11 },
};

const ac_lum_spec: HuffSpec = .{
    .bits = .{ 0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 125 },
    .vals = &.{
        0x01, 0x02, 0x03, 0x00, 0x04, 0x11, 0x05, 0x12,
        0x21, 0x31, 0x41, 0x06, 0x13, 0x51, 0x61, 0x07,
        0x22, 0x71, 0x14, 0x32, 0x81, 0x91, 0xa1, 0x08,
        0x23, 0x42, 0xb1, 0xc1, 0x15, 0x52, 0xd1, 0xf0,
        0x24, 0x33, 0x62, 0x72, 0x82, 0x09, 0x0a, 0x16,
        0x17, 0x18, 0x19, 0x1a, 0x25, 0x26, 0x27, 0x28,
        0x29, 0x2a, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39,
        0x3a, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49,
        0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59,
        0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69,
        0x6a, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79,
        0x7a, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89,
        0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98,
        0x99, 0x9a, 0xa2, 0xa3, 0xa4, 0xa5, 0xa6, 0xa7,
        0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6,
        0xb7, 0xb8, 0xb9, 0xba, 0xc2, 0xc3, 0xc4, 0xc5,
        0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4,
        0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda, 0xe1, 0xe2,
        0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea,
        0xf1, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8,
        0xf9, 0xfa,
    },
};

const dc_chr_spec: HuffSpec = .{
    .bits = .{ 0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0 },
    .vals = &.{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11 },
};

const ac_chr_spec: HuffSpec = .{
    .bits = .{ 0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 119 },
    .vals = &.{
        0x00, 0x01, 0x02, 0x03, 0x11, 0x04, 0x05, 0x21,
        0x31, 0x06, 0x12, 0x41, 0x51, 0x07, 0x61, 0x71,
        0x13, 0x22, 0x32, 0x81, 0x08, 0x14, 0x42, 0x91,
        0xa1, 0xb1, 0xc1, 0x09, 0x23, 0x33, 0x52, 0xf0,
        0x15, 0x62, 0x72, 0xd1, 0x0a, 0x16, 0x24, 0x34,
        0xe1, 0x25, 0xf1, 0x17, 0x18, 0x19, 0x1a, 0x26,
        0x27, 0x28, 0x29, 0x2a, 0x35, 0x36, 0x37, 0x38,
        0x39, 0x3a, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48,
        0x49, 0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58,
        0x59, 0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68,
        0x69, 0x6a, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78,
        0x79, 0x7a, 0x82, 0x83, 0x84, 0x85, 0x86, 0x87,
        0x88, 0x89, 0x8a, 0x92, 0x93, 0x94, 0x95, 0x96,
        0x97, 0x98, 0x99, 0x9a, 0xa2, 0xa3, 0xa4, 0xa5,
        0xa6, 0xa7, 0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4,
        0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba, 0xc2, 0xc3,
        0xc4, 0xc5, 0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xd2,
        0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda,
        0xe2, 0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9,
        0xea, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8,
        0xf9, 0xfa,
    },
};

fn specCodeCount(comptime spec: HuffSpec) usize {
    var n: usize = 0;
    for (spec.bits) |b| n += b;
    return n;
}

comptime {
    std.debug.assert(specCodeCount(dc_lum_spec) == 12 and dc_lum_spec.vals.len == 12);
    std.debug.assert(specCodeCount(dc_chr_spec) == 12 and dc_chr_spec.vals.len == 12);
    std.debug.assert(specCodeCount(ac_lum_spec) == 162 and ac_lum_spec.vals.len == 162);
    std.debug.assert(specCodeCount(ac_chr_spec) == 162 and ac_chr_spec.vals.len == 162);
}

const HuffCode = struct {
    code: u16 = 0,
    len: u8 = 0,
};

/// Symbol -> canonical Huffman code (T.81 Annex C).
const HuffTable = [256]HuffCode;

fn buildHuffTable(spec: HuffSpec) HuffTable {
    var table: HuffTable = @splat(.{});
    var code: u32 = 0;
    var k: usize = 0;
    for (spec.bits, 0..) |count, i| {
        for (0..count) |_| {
            table[spec.vals[k]] = .{ .code = @intCast(code), .len = @intCast(i + 1) };
            code += 1;
            k += 1;
        }
        code <<= 1;
    }
    return table;
}

/// Scales a base table with the IJG quality formula and clamps to the
/// baseline (8-bit) range `1..255`. `quality` must be in `1..100`.
pub fn scaleQuantTable(base: [64]u8, quality: u8) [64]u8 {
    const q: u32 = std.math.clamp(@as(u32, quality), 1, 100);
    const scale: u32 = if (q < 50) 5000 / q else 200 - q * 2;
    var out: [64]u8 = undefined;
    for (base, 0..) |b, i| {
        const v = (@as(u32, b) * scale + 50) / 100;
        out[i] = @intCast(std.math.clamp(v, 1, 255));
    }
    return out;
}

/// MSB-first entropy-coded segment writer with 0xFF -> 0xFF 0x00 stuffing.
const BitWriter = struct {
    out: *std.ArrayList(u8),
    gpa: std.mem.Allocator,
    acc: u32 = 0,
    nbits: u32 = 0,

    fn put(self: *BitWriter, code: u32, len: u32) Error!void {
        if (len == 0) return;
        std.debug.assert(len <= 16 and self.nbits < 8);
        const mask: u32 = (@as(u32, 1) << @intCast(len)) - 1;
        self.acc = (self.acc << @intCast(len)) | (code & mask);
        self.nbits += len;
        while (self.nbits >= 8) {
            self.nbits -= 8;
            const byte: u8 = @truncate(self.acc >> @intCast(self.nbits));
            try self.out.append(self.gpa, byte);
            if (byte == 0xFF) try self.out.append(self.gpa, 0x00);
        }
        self.acc &= (@as(u32, 1) << @intCast(self.nbits)) - 1;
    }

    fn putHuff(self: *BitWriter, table: *const HuffTable, symbol: u8) Error!void {
        const hc = table[symbol];
        std.debug.assert(hc.len != 0);
        try self.put(hc.code, hc.len);
    }

    /// Pads the final partial byte with 1-bits (T.81 F.1.2.3).
    fn flush(self: *BitWriter) Error!void {
        if (self.nbits > 0) try self.put(0x7F, 8 - self.nbits);
    }
};

/// Number of bits needed for |v| (JPEG magnitude category).
fn magnitudeCategory(v: i32) u32 {
    var a: u32 = @abs(v);
    var n: u32 = 0;
    while (a != 0) : (a >>= 1) n += 1;
    return n;
}

/// Low `cat` bits of `v` (positive) or `v - 1` (negative), T.81 F.1.2.1.
fn magnitudeBits(v: i32, cat: u32) u32 {
    if (cat == 0) return 0;
    const raw: u32 = if (v < 0) @bitCast(v - 1) else @intCast(v);
    return raw & ((@as(u32, 1) << @intCast(cat)) - 1);
}

const CosTable = [8][8]f32;

/// `t[u][x] = C(u) / 2 * cos((2x + 1) u pi / 16)`, `C(0) = 1 / sqrt(2)`, else 1.
fn makeCosTable() CosTable {
    var t: CosTable = undefined;
    for (0..8) |u| {
        const cu: f32 = if (u == 0) 1.0 / @sqrt(2.0) else 1.0;
        for (0..8) |x| {
            const angle: f32 = @as(f32, @floatFromInt((2 * x + 1) * u)) * std.math.pi / 16.0;
            t[u][x] = 0.5 * cu * @cos(angle);
        }
    }
    return t;
}

/// Separable 2D FDCT of a level-shifted 8x8 block (natural order in and out).
fn fdct(block: *const [64]f32, cos_t: *const CosTable) [64]f32 {
    var tmp: [64]f32 = undefined; // tmp[y * 8 + u]: rows transformed
    for (0..8) |y| {
        for (0..8) |u| {
            var s: f32 = 0;
            for (0..8) |x| s += cos_t[u][x] * block[y * 8 + x];
            tmp[y * 8 + u] = s;
        }
    }
    var out: [64]f32 = undefined; // out[v * 8 + u]
    for (0..8) |v| {
        for (0..8) |u| {
            var s: f32 = 0;
            for (0..8) |y| s += cos_t[v][y] * tmp[y * 8 + u];
            out[v * 8 + u] = s;
        }
    }
    return out;
}

fn encodeBlock(
    bw: *BitWriter,
    block: *const [64]f32,
    quant_zz: *const [64]u8,
    dc_pred: *i32,
    dc_table: *const HuffTable,
    ac_table: *const HuffTable,
    cos_t: *const CosTable,
) Error!void {
    const coefs = fdct(block, cos_t);

    var zz: [64]i32 = undefined;
    for (0..64) |k| {
        const v = coefs[zigzag[k]] / @as(f32, @floatFromInt(quant_zz[k]));
        // Baseline limits: |DC| <= 2047, |AC| <= 1023.
        const limit: f32 = if (k == 0) 2047.0 else 1023.0;
        zz[k] = @intFromFloat(@round(std.math.clamp(v, -limit, limit)));
    }

    // DC: difference to the previous block of the same component.
    const diff = std.math.clamp(zz[0] - dc_pred.*, -2047, 2047);
    dc_pred.* = zz[0];
    const dc_cat = magnitudeCategory(diff);
    try bw.putHuff(dc_table, @intCast(dc_cat));
    try bw.put(magnitudeBits(diff, dc_cat), dc_cat);

    // AC: (run, size) symbols with ZRL (0xF0) and EOB (0x00).
    var run: u32 = 0;
    for (1..64) |k| {
        const v = zz[k];
        if (v == 0) {
            run += 1;
            continue;
        }
        while (run > 15) {
            try bw.putHuff(ac_table, 0xF0);
            run -= 16;
        }
        const cat = magnitudeCategory(v);
        try bw.putHuff(ac_table, @intCast((run << 4) | cat));
        try bw.put(magnitudeBits(v, cat), cat);
        run = 0;
    }
    if (run > 0) try bw.putHuff(ac_table, 0x00);
}

fn appendU16(list: *std.ArrayList(u8), gpa: std.mem.Allocator, value: u16) Error!void {
    var b: [2]u8 = undefined;
    std.mem.writeInt(u16, &b, value, .big);
    try list.appendSlice(gpa, &b);
}

fn appendDht(list: *std.ArrayList(u8), gpa: std.mem.Allocator, class_id: u8, spec: HuffSpec) Error!void {
    try list.append(gpa, class_id);
    try list.appendSlice(gpa, &spec.bits);
    try list.appendSlice(gpa, spec.vals);
}

fn writeHeaders(
    out: *std.ArrayList(u8),
    gpa: std.mem.Allocator,
    width: u16,
    height: u16,
    qy: *const [64]u8,
    qc: *const [64]u8,
) Error!void {
    // SOI
    try out.appendSlice(gpa, &.{ 0xFF, 0xD8 });

    // APP0 JFIF 1.01, no units, 1:1 density, no thumbnail.
    try out.appendSlice(gpa, &.{ 0xFF, 0xE0, 0x00, 0x10, 'J', 'F', 'I', 'F', 0x00, 0x01, 0x01, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00 });

    // DQT: two 8-bit tables (Pq=0), zig-zag order.
    try out.appendSlice(gpa, &.{ 0xFF, 0xDB });
    try appendU16(out, gpa, 2 + 2 * 65);
    try out.append(gpa, 0x00);
    try out.appendSlice(gpa, qy);
    try out.append(gpa, 0x01);
    try out.appendSlice(gpa, qc);

    // SOF0: baseline, 8-bit, 3 components, all sampled 1x1 (4:4:4).
    try out.appendSlice(gpa, &.{ 0xFF, 0xC0 });
    try appendU16(out, gpa, 17);
    try out.append(gpa, 8);
    try appendU16(out, gpa, height);
    try appendU16(out, gpa, width);
    try out.appendSlice(gpa, &.{ 3, 1, 0x11, 0, 2, 0x11, 1, 3, 0x11, 1 });

    // DHT: all four standard tables in one segment.
    const dht_len: usize = 2 + 4 * 17 + dc_lum_spec.vals.len + ac_lum_spec.vals.len + dc_chr_spec.vals.len + ac_chr_spec.vals.len;
    try out.appendSlice(gpa, &.{ 0xFF, 0xC4 });
    try appendU16(out, gpa, @intCast(dht_len));
    try appendDht(out, gpa, 0x00, dc_lum_spec);
    try appendDht(out, gpa, 0x10, ac_lum_spec);
    try appendDht(out, gpa, 0x01, dc_chr_spec);
    try appendDht(out, gpa, 0x11, ac_chr_spec);

    // SOS: Y uses tables 0/0, Cb and Cr use 1/1; full spectral range.
    try out.appendSlice(gpa, &.{ 0xFF, 0xDA });
    try appendU16(out, gpa, 12);
    try out.appendSlice(gpa, &.{ 3, 1, 0x00, 2, 0x11, 3, 0x11, 0, 63, 0 });
}

/// Encodes an RGBA8 buffer as a baseline 4:4:4 JFIF JPEG with `quality` (`1..100`).
/// Caller owns the returned memory and must free it with `gpa.free`.
pub fn encodeJpegAlloc(
    gpa: std.mem.Allocator,
    rgba: []const u8,
    width: u32,
    height: u32,
    quality: u8,
) Error![]u8 {
    if (width == 0 or height == 0) return error.InvalidDimensions;
    if (width > std.math.maxInt(u16) or height > std.math.maxInt(u16)) return error.InvalidDimensions;
    if (quality < 1 or quality > 100) return error.InvalidQuality;
    const expected_len = @as(usize, width) * @as(usize, height) * 4;
    if (rgba.len < expected_len) return error.InvalidBufferSize;

    const qy = scaleQuantTable(base_quant_zz[0], quality);
    const qc = scaleQuantTable(base_quant_zz[1], quality);

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    // Rough initial reservation; grows as needed.
    try out.ensureTotalCapacity(gpa, 1024 + expected_len / 8);

    try writeHeaders(&out, gpa, @intCast(width), @intCast(height), &qy, &qc);

    const dc_lum = buildHuffTable(dc_lum_spec);
    const ac_lum = buildHuffTable(ac_lum_spec);
    const dc_chr = buildHuffTable(dc_chr_spec);
    const ac_chr = buildHuffTable(ac_chr_spec);
    const cos_t = makeCosTable();

    var bw: BitWriter = .{ .out = &out, .gpa = gpa };
    var dc_pred = [3]i32{ 0, 0, 0 };
    var blocks: [3][64]f32 = undefined;

    const w: usize = width;
    const h: usize = height;
    var by: usize = 0;
    while (by < h) : (by += 8) {
        var bx: usize = 0;
        while (bx < w) : (bx += 8) {
            for (0..8) |yy| {
                const sy = @min(by + yy, h - 1);
                for (0..8) |xx| {
                    const sx = @min(bx + xx, w - 1);
                    const p = (sy * w + sx) * 4;
                    const r: f32 = @floatFromInt(rgba[p + 0]);
                    const g: f32 = @floatFromInt(rgba[p + 1]);
                    const b: f32 = @floatFromInt(rgba[p + 2]);
                    const i = yy * 8 + xx;
                    // Level-shifted (-128) JFIF YCbCr.
                    blocks[0][i] = 0.299 * r + 0.587 * g + 0.114 * b - 128.0;
                    blocks[1][i] = -0.168736 * r - 0.331264 * g + 0.5 * b;
                    blocks[2][i] = 0.5 * r - 0.418688 * g - 0.081312 * b;
                }
            }
            try encodeBlock(&bw, &blocks[0], &qy, &dc_pred[0], &dc_lum, &ac_lum, &cos_t);
            try encodeBlock(&bw, &blocks[1], &qc, &dc_pred[1], &dc_chr, &ac_chr, &cos_t);
            try encodeBlock(&bw, &blocks[2], &qc, &dc_pred[2], &dc_chr, &ac_chr, &cos_t);
        }
    }
    try bw.flush();

    // EOI
    try out.appendSlice(gpa, &.{ 0xFF, 0xD9 });
    return out.toOwnedSlice(gpa);
}

/// Encodes an RGBA8 image as a baseline JPEG and writes it to `path`.
pub fn writeJpegFile(
    io: std.Io,
    gpa: std.mem.Allocator,
    path: []const u8,
    rgba: []const u8,
    width: u32,
    height: u32,
    quality: u8,
) !void {
    const bytes = try encodeJpegAlloc(gpa, rgba, width, height, quality);
    defer gpa.free(bytes);

    var file = try std.Io.Dir.cwd().createFile(io, path, .{ .truncate = true });
    defer file.close(io);
    try file.writeStreamingAll(io, bytes);
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

const TestSegments = struct {
    dqt: ?[]const u8 = null,
    sof0: ?[]const u8 = null,
    dht: ?[]const u8 = null,
    sos: ?[]const u8 = null,
    app0: ?[]const u8 = null,
    /// Entropy-coded data between the SOS header and EOI.
    scan: []const u8 = &.{},
    marker_order: [8]u8 = undefined,
    marker_count: usize = 0,
};

/// Walks the marker segments of an encoder output (single scan, no restart markers).
fn testParseJpeg(jpg: []const u8) !TestSegments {
    var seg: TestSegments = .{};
    try std.testing.expect(jpg.len >= 4);
    try std.testing.expectEqual(@as(u8, 0xFF), jpg[0]);
    try std.testing.expectEqual(@as(u8, 0xD8), jpg[1]);
    try std.testing.expectEqual(@as(u8, 0xFF), jpg[jpg.len - 2]);
    try std.testing.expectEqual(@as(u8, 0xD9), jpg[jpg.len - 1]);

    var pos: usize = 2;
    while (true) {
        try std.testing.expect(pos + 4 <= jpg.len);
        try std.testing.expectEqual(@as(u8, 0xFF), jpg[pos]);
        const marker = jpg[pos + 1];
        const len = std.mem.readInt(u16, jpg[pos + 2 ..][0..2], .big);
        const body = jpg[pos + 4 .. pos + 2 + len];
        if (seg.marker_count < seg.marker_order.len) {
            seg.marker_order[seg.marker_count] = marker;
            seg.marker_count += 1;
        }
        switch (marker) {
            0xE0 => seg.app0 = body,
            0xDB => seg.dqt = body,
            0xC0 => seg.sof0 = body,
            0xC4 => seg.dht = body,
            0xDA => seg.sos = body,
            else => return error.TestUnexpectedResult,
        }
        pos += 2 + len;
        if (marker == 0xDA) break;
    }
    seg.scan = jpg[pos .. jpg.len - 2];
    return seg;
}

fn testTexture(comptime width: u32, comptime height: u32) [width * height * 4]u8 {
    var px: [width * height * 4]u8 = undefined;
    var state: u32 = 12345;
    for (0..height) |y| {
        for (0..width) |x| {
            state = state *% 1103515245 +% 12345;
            const noise: u8 = @truncate(state >> 24);
            const i = (y * width + x) * 4;
            px[i + 0] = @truncate((x * 4) +% (noise >> 2));
            px[i + 1] = @truncate((y * 4) +% (noise >> 3));
            px[i + 2] = if (((x / 4) + (y / 4)) % 2 == 0) 230 else 20;
            px[i + 3] = 255;
        }
    }
    return px;
}

test "tables: zigzag is a permutation and Huffman codes are canonical" {
    var seen: [64]bool = @splat(false);
    for (zigzag) |n| {
        try std.testing.expect(!seen[n]);
        seen[n] = true;
    }

    const dc = buildHuffTable(dc_lum_spec);
    try std.testing.expectEqual(@as(u8, 2), dc[0].len);
    try std.testing.expectEqual(@as(u16, 0b00), dc[0].code);
    const ac = buildHuffTable(ac_lum_spec);
    try std.testing.expectEqual(@as(u8, 4), ac[0x00].len); // EOB
    try std.testing.expectEqual(@as(u16, 0b1010), ac[0x00].code);
    try std.testing.expectEqual(@as(u8, 11), ac[0xF0].len); // ZRL
    try std.testing.expectEqual(@as(u16, 0b11111111001), ac[0xF0].code);
}

test "scaleQuantTable follows the IJG formula" {
    try std.testing.expectEqualSlices(u8, &base_quant_zz[0], &scaleQuantTable(base_quant_zz[0], 50));
    const q100 = scaleQuantTable(base_quant_zz[0], 100);
    for (q100) |v| try std.testing.expectEqual(@as(u8, 1), v);
    const q1 = scaleQuantTable(base_quant_zz[1], 1);
    for (q1) |v| try std.testing.expectEqual(@as(u8, 255), v);
    // q = 75 -> scale 50: 16 * 50 / 100 = 8
    try std.testing.expectEqual(@as(u8, 8), scaleQuantTable(base_quant_zz[0], 75)[0]);
    // q = 25 -> scale 200: 11 * 2 = 22
    try std.testing.expectEqual(@as(u8, 22), scaleQuantTable(base_quant_zz[0], 25)[1]);
}

test "uniform mid-gray 8x8 encodes to the exact minimal scan" {
    const gpa = std.testing.allocator;
    const px: [64 * 4]u8 = comptime blk: {
        var buf: [64 * 4]u8 = undefined;
        for (0..64) |i| {
            buf[i * 4 + 0] = 128;
            buf[i * 4 + 1] = 128;
            buf[i * 4 + 2] = 128;
            buf[i * 4 + 3] = 255;
        }
        break :blk buf;
    };
    const jpg = try encodeJpegAlloc(gpa, &px, 8, 8, 75);
    defer gpa.free(jpg);

    const seg = try testParseJpeg(jpg);
    // Y: DC cat0 "00" + EOB "1010"; Cb, Cr: DC cat0 "00" + EOB "00"; pad "11".
    try std.testing.expectEqualSlices(u8, &.{ 0x28, 0x03 }, seg.scan);
}

test "JFIF structure, SOF0 fields and byte stuffing" {
    const gpa = std.testing.allocator;
    const width: u32 = 13; // not a multiple of 8: exercises edge replication
    const height: u32 = 7;
    const px = testTexture(width, height);
    const jpg = try encodeJpegAlloc(gpa, &px, width, height, default_quality);
    defer gpa.free(jpg);

    const seg = try testParseJpeg(jpg);
    try std.testing.expectEqualSlices(u8, &.{ 0xE0, 0xDB, 0xC0, 0xC4, 0xDA }, seg.marker_order[0..seg.marker_count]);

    const app0 = seg.app0.?;
    try std.testing.expectEqualSlices(u8, "JFIF\x00", app0[0..5]);
    try std.testing.expectEqual(@as(u8, 1), app0[5]);
    try std.testing.expectEqual(@as(u8, 1), app0[6]);

    const dqt = seg.dqt.?;
    try std.testing.expectEqual(@as(usize, 130), dqt.len);
    try std.testing.expectEqual(@as(u8, 0x00), dqt[0]);
    try std.testing.expectEqualSlices(u8, &scaleQuantTable(base_quant_zz[0], default_quality), dqt[1..65]);
    try std.testing.expectEqual(@as(u8, 0x01), dqt[65]);
    try std.testing.expectEqualSlices(u8, &scaleQuantTable(base_quant_zz[1], default_quality), dqt[66..130]);

    const sof = seg.sof0.?;
    try std.testing.expectEqual(@as(usize, 15), sof.len);
    try std.testing.expectEqual(@as(u8, 8), sof[0]);
    try std.testing.expectEqual(@as(u16, height), std.mem.readInt(u16, sof[1..3], .big));
    try std.testing.expectEqual(@as(u16, width), std.mem.readInt(u16, sof[3..5], .big));
    try std.testing.expectEqual(@as(u8, 3), sof[5]);
    try std.testing.expectEqualSlices(u8, &.{ 1, 0x11, 0, 2, 0x11, 1, 3, 0x11, 1 }, sof[6..15]);

    try std.testing.expectEqual(@as(usize, 416), seg.dht.?.len);
    try std.testing.expectEqualSlices(u8, &.{ 3, 1, 0x00, 2, 0x11, 3, 0x11, 0, 63, 0 }, seg.sos.?);

    // Inside the scan every 0xFF must be stuffed with 0x00 (no markers).
    try std.testing.expect(seg.scan.len > 0);
    var i: usize = 0;
    while (i < seg.scan.len) : (i += 1) {
        if (seg.scan[i] == 0xFF) {
            try std.testing.expect(i + 1 < seg.scan.len);
            try std.testing.expectEqual(@as(u8, 0x00), seg.scan[i + 1]);
            i += 1;
        }
    }
}

test "output size grows with quality" {
    const gpa = std.testing.allocator;
    const width: u32 = 64;
    const height: u32 = 48;
    const px = testTexture(width, height);

    const q10 = try encodeJpegAlloc(gpa, &px, width, height, 10);
    defer gpa.free(q10);
    const q50 = try encodeJpegAlloc(gpa, &px, width, height, 50);
    defer gpa.free(q50);
    const q95 = try encodeJpegAlloc(gpa, &px, width, height, 95);
    defer gpa.free(q95);

    try std.testing.expect(q10.len < q50.len);
    try std.testing.expect(q50.len < q95.len);
}

test "argument validation" {
    const gpa = std.testing.allocator;
    const px = [_]u8{ 1, 2, 3, 4 };
    try std.testing.expectError(error.InvalidQuality, encodeJpegAlloc(gpa, &px, 1, 1, 0));
    try std.testing.expectError(error.InvalidQuality, encodeJpegAlloc(gpa, &px, 1, 1, 101));
    try std.testing.expectError(error.InvalidDimensions, encodeJpegAlloc(gpa, &px, 0, 1, 90));
    try std.testing.expectError(error.InvalidDimensions, encodeJpegAlloc(gpa, &px, 70000, 1, 90));
    try std.testing.expectError(error.InvalidBufferSize, encodeJpegAlloc(gpa, px[0..3], 1, 1, 90));

    const ok = try encodeJpegAlloc(gpa, &px, 1, 1, 1);
    defer gpa.free(ok);
    _ = try testParseJpeg(ok);
}

test "writeJpegFile via tmpDir" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var tmp_dir = std.testing.tmpDir(.{});
    defer tmp_dir.cleanup();

    const px = testTexture(16, 16);
    const path = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/out.jpg", .{&tmp_dir.sub_path});
    defer gpa.free(path);
    try writeJpegFile(io, gpa, path, &px, 16, 16, 80);

    const expected = try encodeJpegAlloc(gpa, &px, 16, 16, 80);
    defer gpa.free(expected);
    const actual = try tmp_dir.dir.readFileAlloc(io, "out.jpg", gpa, .unlimited);
    defer gpa.free(actual);
    try std.testing.expectEqualSlices(u8, expected, actual);
}
