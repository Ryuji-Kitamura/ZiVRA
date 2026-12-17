const std = @import("std");

pub const WriteError = error{
    InvalidDimensions,
    InvalidBufferSize,
    CompressionFailed,
    OutOfMemory,
};

pub const png_signature = [8]u8{ 0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n' };

/// PNG / APNG / PNG-sequence compression level (`FR-008`, `--png-level`).
pub const PngCompressionLevel = enum {
    /// Uncompressed DEFLATE stored blocks (fastest, largest).
    store,
    /// `std.compress.flate` level 1.
    fast,
    /// `std.compress.flate` level 6 (default; output identical to `encodePngAlloc`).
    default,
    /// `std.compress.flate` level 9 plus adaptive per-row PNG filter selection.
    best,

    /// Parses the CLI / MCP spelling (`store|fast|default|best`).
    pub fn parse(text: []const u8) ?PngCompressionLevel {
        if (std.mem.eql(u8, text, "store")) return .store;
        if (std.mem.eql(u8, text, "fast")) return .fast;
        if (std.mem.eql(u8, text, "default")) return .default;
        if (std.mem.eql(u8, text, "best")) return .best;
        return null;
    }
};

/// Largest payload of a single DEFLATE stored block (RFC 1951 3.2.4).
const max_stored_block_len: usize = 65535;

const ImageDims = struct {
    row_bytes: usize,
    expected_len: usize,
};

fn validateImage(rgba: []const u8, width: u32, height: u32) WriteError!ImageDims {
    if (width == 0 or height == 0) return error.InvalidDimensions;
    const row_bytes = std.math.mul(usize, @as(usize, width), 4) catch return error.InvalidDimensions;
    const expected_len = std.math.mul(usize, row_bytes, @as(usize, height)) catch return error.InvalidDimensions;
    if (rgba.len < expected_len) return error.InvalidBufferSize;
    return .{
        .row_bytes = row_bytes,
        .expected_len = expected_len,
    };
}

fn writeChunk(out: *std.Io.Writer, chunk_type: *const [4]u8, data: []const u8) void {
    out.writeInt(u32, @intCast(data.len), .big) catch unreachable;
    out.writeAll(chunk_type) catch unreachable;
    out.writeAll(data) catch unreachable;

    var crc: std.hash.Crc32 = .init();
    crc.update(chunk_type);
    crc.update(data);
    out.writeInt(u32, crc.final(), .big) catch unreachable;
}

/// Encodes an RGBA8 pixel buffer into a lossless RFC 2083 PNG byte slice.
/// Caller owns the returned memory and must free it with `gpa.free`.
pub fn encodePngAlloc(gpa: std.mem.Allocator, rgba: []const u8, width: u32, height: u32) WriteError![]u8 {
    return encodePngAllocLevel(gpa, rgba, width, height, .default);
}

/// Encodes an RGBA8 pixel buffer into a PNG byte slice using `level`.
/// Caller owns the returned memory and must free it with `gpa.free`.
pub fn encodePngAllocLevel(
    gpa: std.mem.Allocator,
    rgba: []const u8,
    width: u32,
    height: u32,
    level: PngCompressionLevel,
) WriteError![]u8 {
    const idat_data = try zlibCompressRgbaAlloc(gpa, rgba, width, height, level);
    defer gpa.free(idat_data);
    if (idat_data.len > std.math.maxInt(u32)) return error.CompressionFailed;

    // 8 (signature) + 25 (IHDR) + 12 (IDAT framing) + idat_data.len + 12 (IEND)
    const total_len = std.math.add(usize, 57, idat_data.len) catch return error.OutOfMemory;
    const png_buf = try gpa.alloc(u8, total_len);
    errdefer gpa.free(png_buf);

    var out: std.Io.Writer = .fixed(png_buf);
    out.writeAll(&png_signature) catch unreachable;

    const ihdr = ihdrBytes(width, height);
    writeChunk(&out, "IHDR", &ihdr);
    writeChunk(&out, "IDAT", idat_data);
    writeChunk(&out, "IEND", &.{});

    std.debug.assert(out.buffered().len == total_len);
    return png_buf;
}

/// Returns the 13-byte IHDR payload for an 8-bit RGBA, non-interlaced image.
pub fn ihdrBytes(width: u32, height: u32) [13]u8 {
    var ihdr: [13]u8 = undefined;
    std.mem.writeInt(u32, ihdr[0..4], width, .big);
    std.mem.writeInt(u32, ihdr[4..8], height, .big);
    ihdr[8] = 8; // Bit depth: 8
    ihdr[9] = 6; // Color type: RGBA
    ihdr[10] = 0; // Compression method: deflate/zlib
    ihdr[11] = 0; // Filter method: adaptive (5 basic types)
    ihdr[12] = 0; // Interlace method: none
    return ihdr;
}

/// Filters the RGBA8 rows of an image and compresses them into a zlib stream
/// suitable for the payload of `IDAT` (or, split, `fdAT`) chunks.
/// `.store`, `.fast` and `.default` use filter type 0 (None) on every row;
/// `.best` picks one of the five PNG filters per row (minimum sum of absolute
/// differences heuristic, PNG spec 12.8).
/// Caller owns the returned memory and must free it with `gpa.free`.
pub fn zlibCompressRgbaAlloc(
    gpa: std.mem.Allocator,
    rgba: []const u8,
    width: u32,
    height: u32,
    level: PngCompressionLevel,
) WriteError![]u8 {
    const dims = try validateImage(rgba, width, height);

    const filtered_row_bytes = std.math.add(usize, dims.row_bytes, 1) catch return error.InvalidDimensions;
    const filtered_len = std.math.mul(usize, filtered_row_bytes, @as(usize, height)) catch return error.InvalidDimensions;

    const scanlines = try gpa.alloc(u8, filtered_len);
    defer gpa.free(scanlines);

    if (level == .best) {
        filterAdaptive(scanlines, rgba, dims.row_bytes, height);
    } else {
        for (0..height) |y| {
            const src_off = y * dims.row_bytes;
            const dst_off = y * filtered_row_bytes;
            scanlines[dst_off] = 0; // Filter type 0 (None)
            @memcpy(
                scanlines[dst_off + 1 .. dst_off + 1 + dims.row_bytes],
                rgba[src_off .. src_off + dims.row_bytes],
            );
        }
    }

    return switch (level) {
        .store => zlibStoreAlloc(gpa, scanlines),
        .fast => zlibDeflateAlloc(gpa, scanlines, .fastest),
        .default => zlibDeflateAlloc(gpa, scanlines, .default),
        .best => zlibDeflateAlloc(gpa, scanlines, .best),
    };
}

fn zlibDeflateAlloc(
    gpa: std.mem.Allocator,
    data: []const u8,
    opts: std.compress.flate.Compress.Options,
) WriteError![]u8 {
    const window_buf = try gpa.alloc(u8, std.compress.flate.max_window_len);
    defer gpa.free(window_buf);

    // Compress.init asserts output.buffer.len > 8.
    var zlib_writer = try std.Io.Writer.Allocating.initCapacity(gpa, 1024);
    defer zlib_writer.deinit();

    // Compress is ~224 KiB; heap-allocate to avoid overflowing small stacks.
    const compressor = try gpa.create(std.compress.flate.Compress);
    defer gpa.destroy(compressor);

    compressor.* = std.compress.flate.Compress.init(
        &zlib_writer.writer,
        window_buf,
        .zlib,
        opts,
    ) catch return error.CompressionFailed;

    compressor.writer.writeAll(data) catch return error.CompressionFailed;
    compressor.finish() catch return error.CompressionFailed;

    return gpa.dupe(u8, zlib_writer.written());
}

/// Wraps `data` in a zlib stream made only of uncompressed DEFLATE stored
/// blocks (RFC 1950 / RFC 1951 BTYPE=00).
fn zlibStoreAlloc(gpa: std.mem.Allocator, data: []const u8) WriteError![]u8 {
    const block_count: usize = if (data.len == 0) 1 else (data.len - 1) / max_stored_block_len + 1;
    // 2 (zlib header) + 5 per block (BFINAL/BTYPE byte + LEN + NLEN) + data + 4 (Adler-32)
    const overhead = std.math.add(usize, 6, std.math.mul(usize, block_count, 5) catch return error.OutOfMemory) catch return error.OutOfMemory;
    const total_len = std.math.add(usize, overhead, data.len) catch return error.OutOfMemory;
    const buf = try gpa.alloc(u8, total_len);
    errdefer gpa.free(buf);

    var out: std.Io.Writer = .fixed(buf);
    // CMF = 0x78 (deflate, 32 KiB window), FLG = 0x01 (FLEVEL 0, FCHECK so that 0x7801 % 31 == 0).
    out.writeAll(&.{ 0x78, 0x01 }) catch unreachable;

    var pos: usize = 0;
    for (0..block_count) |bi| {
        const len = @min(max_stored_block_len, data.len - pos);
        const is_final = bi + 1 == block_count;
        out.writeByte(if (is_final) 0x01 else 0x00) catch unreachable;
        const len16: u16 = @intCast(len);
        out.writeInt(u16, len16, .little) catch unreachable;
        out.writeInt(u16, ~len16, .little) catch unreachable;
        out.writeAll(data[pos .. pos + len]) catch unreachable;
        pos += len;
    }
    out.writeInt(u32, adler32(data), .big) catch unreachable;

    std.debug.assert(out.buffered().len == total_len);
    return buf;
}

/// RFC 1950 Adler-32 checksum.
fn adler32(data: []const u8) u32 {
    const mod_adler: u32 = 65521;
    // 5552 is the largest n such that 255 * n * (n + 1) / 2 + (n + 1) * (mod_adler - 1) fits in u32.
    const nmax: usize = 5552;
    var a: u32 = 1;
    var b: u32 = 0;
    var i: usize = 0;
    while (i < data.len) {
        const end = @min(data.len, i + nmax);
        while (i < end) : (i += 1) {
            a += data[i];
            b += a;
        }
        a %= mod_adler;
        b %= mod_adler;
    }
    return (b << 16) | a;
}

fn paethPredictor(a: u8, b: u8, c: u8) u8 {
    const p: i32 = @as(i32, a) + @as(i32, b) - @as(i32, c);
    const pa = @abs(p - @as(i32, a));
    const pb = @abs(p - @as(i32, b));
    const pc = @abs(p - @as(i32, c));
    if (pa <= pb and pa <= pc) return a;
    if (pb <= pc) return b;
    return c;
}

/// Applies PNG filter `filter_type` (0..4) to one row. `prev` is the previous
/// unfiltered row (all zeros for the first row). Returns the sum of the
/// filtered bytes interpreted as signed values (selection heuristic).
fn filterRow(dst: []u8, row: []const u8, prev: []const u8, filter_type: u8) u64 {
    const bpp: usize = 4;
    var cost: u64 = 0;
    for (row, 0..) |x, i| {
        const a: u8 = if (i >= bpp) row[i - bpp] else 0;
        const b: u8 = prev[i];
        const c: u8 = if (i >= bpp) prev[i - bpp] else 0;
        const pred: u8 = switch (filter_type) {
            0 => 0,
            1 => a,
            2 => b,
            3 => @intCast((@as(u16, a) + @as(u16, b)) / 2),
            4 => paethPredictor(a, b, c),
            else => unreachable,
        };
        const v = x -% pred;
        dst[i] = v;
        const signed: i8 = @bitCast(v);
        cost += @abs(@as(i32, signed));
    }
    return cost;
}

fn filterAdaptive(scanlines: []u8, rgba: []const u8, row_bytes: usize, height: u32) void {
    const filtered_row_bytes = row_bytes + 1;
    for (0..height) |y| {
        const row = rgba[y * row_bytes .. (y + 1) * row_bytes];
        const dst_row = scanlines[y * filtered_row_bytes .. (y + 1) * filtered_row_bytes];
        const dst = dst_row[1..];

        var best_type: u8 = 0;
        var best_cost: u64 = std.math.maxInt(u64);
        var ft: u8 = 0;
        while (ft < 5) : (ft += 1) {
            const cost = if (y == 0)
                filterRowFirst(dst, row, ft)
            else
                filterRow(dst, row, rgba[(y - 1) * row_bytes .. y * row_bytes], ft);
            if (cost < best_cost) {
                best_cost = cost;
                best_type = ft;
            }
        }
        // Re-apply the winning filter (dst currently holds filter 4's output).
        if (y == 0) {
            _ = filterRowFirst(dst, row, best_type);
        } else {
            _ = filterRow(dst, row, rgba[(y - 1) * row_bytes .. y * row_bytes], best_type);
        }
        dst_row[0] = best_type;
    }
}

/// `filterRow` for the first row, where the previous row is all zeros.
fn filterRowFirst(dst: []u8, row: []const u8, filter_type: u8) u64 {
    const bpp: usize = 4;
    var cost: u64 = 0;
    for (row, 0..) |x, i| {
        const a: u8 = if (i >= bpp) row[i - bpp] else 0;
        const pred: u8 = switch (filter_type) {
            0, 2 => 0,
            1, 4 => a, // Paeth(a, 0, 0) == a
            3 => a / 2,
            else => unreachable,
        };
        const v = x -% pred;
        dst[i] = v;
        const signed: i8 = @bitCast(v);
        cost += @abs(@as(i32, signed));
    }
    return cost;
}

/// Encodes an RGBA8 image as a lossless PNG and writes it to `path`.
pub fn writePngFile(
    io: std.Io,
    gpa: std.mem.Allocator,
    path: []const u8,
    rgba: []const u8,
    width: u32,
    height: u32,
) !void {
    const png_bytes = try encodePngAlloc(gpa, rgba, width, height);
    defer gpa.free(png_bytes);

    var file = try std.Io.Dir.cwd().createFile(io, path, .{ .truncate = true });
    defer file.close(io);
    try file.writeStreamingAll(io, png_bytes);
}

/// Encodes an RGBA8 image as a lossless PNG with compression `level` and writes it to `path`.
pub fn writePngFileLevel(
    io: std.Io,
    gpa: std.mem.Allocator,
    path: []const u8,
    rgba: []const u8,
    width: u32,
    height: u32,
    level: PngCompressionLevel,
) !void {
    const png_bytes = try encodePngAllocLevel(gpa, rgba, width, height, level);
    defer gpa.free(png_bytes);

    var file = try std.Io.Dir.cwd().createFile(io, path, .{ .truncate = true });
    defer file.close(io);
    try file.writeStreamingAll(io, png_bytes);
}

/// Writes an RGBA8 image as a binary PPM (`P6`) file to `path` (alpha channel stripped).
pub fn writePpmFile(
    io: std.Io,
    path: []const u8,
    rgba: []const u8,
    width: u32,
    height: u32,
) !void {
    const dims = try validateImage(rgba, width, height);

    var file = try std.Io.Dir.cwd().createFile(io, path, .{ .truncate = true });
    defer file.close(io);

    var write_buf: [4096]u8 = undefined;
    var file_writer = file.writer(io, &write_buf);

    file_writer.interface.print("P6\n{d} {d}\n255\n", .{ width, height }) catch |err| switch (err) {
        error.WriteFailed => return file_writer.err.?,
    };

    var rgb_buf: [1024 * 3]u8 = undefined;
    var rgb_len: usize = 0;

    var i: usize = 0;
    while (i < dims.expected_len) : (i += 4) {
        rgb_buf[rgb_len] = rgba[i];
        rgb_buf[rgb_len + 1] = rgba[i + 1];
        rgb_buf[rgb_len + 2] = rgba[i + 2];
        rgb_len += 3;

        if (rgb_len == rgb_buf.len) {
            file_writer.interface.writeAll(rgb_buf[0..rgb_len]) catch |err| switch (err) {
                error.WriteFailed => return file_writer.err.?,
            };
            rgb_len = 0;
        }
    }

    if (rgb_len > 0) {
        file_writer.interface.writeAll(rgb_buf[0..rgb_len]) catch |err| switch (err) {
            error.WriteFailed => return file_writer.err.?,
        };
    }

    try file_writer.flush();
}

fn makeSyntheticRgba(comptime width: u32, comptime height: u32) [width * height * 4]u8 {
    var pixels: [width * height * 4]u8 = undefined;
    for (0..height) |y| {
        for (0..width) |x| {
            const idx = (y * width + x) * 4;
            const checker: u8 = if (((x / 3) + (y / 3)) % 2 == 0) 0xff else 0x20;
            pixels[idx + 0] = @intCast((x * 255) / (width - 1));
            pixels[idx + 1] = @intCast((y * 255) / (height - 1));
            pixels[idx + 2] = checker;
            pixels[idx + 3] = @intCast(128 + ((x + y) * 7) % 128);
        }
    }
    return pixels;
}

test "validation errors" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const dummy = [_]u8{ 1, 2, 3, 4 };

    try std.testing.expectError(error.InvalidDimensions, encodePngAlloc(gpa, &dummy, 0, 1));
    try std.testing.expectError(error.InvalidDimensions, encodePngAlloc(gpa, &dummy, 1, 0));
    try std.testing.expectError(error.InvalidDimensions, encodePngAlloc(gpa, &dummy, 0xffffffff, 0xffffffff));
    try std.testing.expectError(error.InvalidBufferSize, encodePngAlloc(gpa, dummy[0..3], 1, 1));

    try std.testing.expectError(error.InvalidDimensions, writePpmFile(io, "unused.ppm", &dummy, 0, 1));
    try std.testing.expectError(error.InvalidBufferSize, writePpmFile(io, "unused.ppm", dummy[0..3], 1, 1));
}

test "encodePngAlloc 17x13 round-trip and chunk CRC32 verification" {
    const gpa = std.testing.allocator;
    const width: u32 = 17;
    const height: u32 = 13;
    const rgba = makeSyntheticRgba(width, height);

    const png = try encodePngAlloc(gpa, &rgba, width, height);
    defer gpa.free(png);

    try std.testing.expect(png.len >= png_signature.len);
    try std.testing.expectEqualSlices(u8, &png_signature, png[0..8]);

    var pos: usize = 8;
    var chunk_index: usize = 0;
    var saw_iend = false;

    var idat_combined: std.ArrayList(u8) = .empty;
    defer idat_combined.deinit(gpa);

    while (pos < png.len) {
        try std.testing.expect(pos + 12 <= png.len);
        const chunk_len = std.mem.readInt(u32, png[pos..][0..4], .big);
        const chunk_type = png[pos + 4 ..][0..4];
        const data_start = pos + 8;
        const data_end = data_start + chunk_len;
        try std.testing.expect(data_end + 4 <= png.len);

        const chunk_data = png[data_start..data_end];
        const expected_crc = std.mem.readInt(u32, png[data_end..][0..4], .big);

        var crc: std.hash.Crc32 = .init();
        crc.update(chunk_type);
        crc.update(chunk_data);
        try std.testing.expectEqual(expected_crc, crc.final());

        if (chunk_index == 0) {
            try std.testing.expectEqualStrings("IHDR", chunk_type);
            try std.testing.expectEqual(@as(u32, 13), chunk_len);
            try std.testing.expectEqual(width, std.mem.readInt(u32, chunk_data[0..4], .big));
            try std.testing.expectEqual(height, std.mem.readInt(u32, chunk_data[4..8], .big));
            try std.testing.expectEqual(@as(u8, 8), chunk_data[8]);
            try std.testing.expectEqual(@as(u8, 6), chunk_data[9]);
            try std.testing.expectEqual(@as(u8, 0), chunk_data[10]);
            try std.testing.expectEqual(@as(u8, 0), chunk_data[11]);
            try std.testing.expectEqual(@as(u8, 0), chunk_data[12]);
        } else if (std.mem.eql(u8, chunk_type, "IDAT")) {
            try idat_combined.appendSlice(gpa, chunk_data);
        } else if (std.mem.eql(u8, chunk_type, "IEND")) {
            try std.testing.expectEqual(@as(u32, 0), chunk_len);
            saw_iend = true;
            pos = data_end + 4;
            break;
        }

        chunk_index += 1;
        pos = data_end + 4;
    }

    try std.testing.expect(saw_iend);
    try std.testing.expectEqual(png.len, pos);
    try std.testing.expect(idat_combined.items.len > 0);

    const window_buf = try gpa.alloc(u8, std.compress.flate.max_window_len);
    defer gpa.free(window_buf);

    var in_reader: std.Io.Reader = .fixed(idat_combined.items);
    var decompress: std.compress.flate.Decompress = .init(&in_reader, .zlib, window_buf);

    var decompressed_aw: std.Io.Writer.Allocating = .init(gpa);
    defer decompressed_aw.deinit();

    const decompressed_len = try decompress.reader.streamRemaining(&decompressed_aw.writer);
    const expected_scanline_bytes = (width * 4 + 1) * height;
    try std.testing.expectEqual(expected_scanline_bytes, decompressed_len);

    const scanlines = decompressed_aw.written();
    const row_bytes = width * 4;
    const filtered_row_bytes = row_bytes + 1;

    var reconstructed: [width * height * 4]u8 = undefined;
    for (0..height) |y| {
        const src_off = y * filtered_row_bytes;
        try std.testing.expectEqual(@as(u8, 0), scanlines[src_off]);
        @memcpy(
            reconstructed[y * row_bytes .. (y + 1) * row_bytes],
            scanlines[src_off + 1 .. src_off + 1 + row_bytes],
        );
    }

    try std.testing.expectEqualSlices(u8, &rgba, &reconstructed);
}

test "encodePngAlloc 1x1 and multi-block 257x97 with oversized buffer" {
    const gpa = std.testing.allocator;

    // 1x1 with extra trailing bytes in input slice
    const tiny = [_]u8{ 10, 20, 30, 40, 99, 99 };
    const tiny_png = try encodePngAlloc(gpa, &tiny, 1, 1);
    defer gpa.free(tiny_png);
    try std.testing.expectEqualSlices(u8, &png_signature, tiny_png[0..8]);

    // 257x97 > 64 KiB (exercises multi-window flate compression)
    const width: u32 = 257;
    const height: u32 = 97;
    const rgba = makeSyntheticRgba(width, height);
    const large_png = try encodePngAlloc(gpa, &rgba, width, height);
    defer gpa.free(large_png);

    // Extract IDAT and verify lossless round-trip
    var pos: usize = 8;
    var idat_slice: []const u8 = &.{};
    while (pos < large_png.len) {
        const chunk_len = std.mem.readInt(u32, large_png[pos..][0..4], .big);
        const chunk_type = large_png[pos + 4 ..][0..4];
        const data = large_png[pos + 8 ..][0..chunk_len];
        if (std.mem.eql(u8, chunk_type, "IDAT")) {
            idat_slice = data;
            break;
        }
        pos += 12 + chunk_len;
    }
    try std.testing.expect(idat_slice.len > 0);

    const window_buf = try gpa.alloc(u8, std.compress.flate.max_window_len);
    defer gpa.free(window_buf);

    var in_reader: std.Io.Reader = .fixed(idat_slice);
    var decompress: std.compress.flate.Decompress = .init(&in_reader, .zlib, window_buf);

    var decompressed_aw: std.Io.Writer.Allocating = .init(gpa);
    defer decompressed_aw.deinit();

    const decompressed_len = try decompress.reader.streamRemaining(&decompressed_aw.writer);
    try std.testing.expectEqual((width * 4 + 1) * height, decompressed_len);

    const scanlines = decompressed_aw.written();
    const row_bytes = width * 4;
    const filtered_row_bytes = row_bytes + 1;
    for (0..height) |y| {
        const off = y * filtered_row_bytes;
        try std.testing.expectEqual(@as(u8, 0), scanlines[off]);
        try std.testing.expectEqualSlices(
            u8,
            rgba[y * row_bytes .. (y + 1) * row_bytes],
            scanlines[off + 1 .. off + 1 + row_bytes],
        );
    }
}

test "writePngFile and writePpmFile via tmpDir" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var tmp_dir = std.testing.tmpDir(.{});
    defer tmp_dir.cleanup();

    const width: u32 = 17;
    const height: u32 = 13;
    const rgba = makeSyntheticRgba(width, height);

    const png_path = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/out.png", .{&tmp_dir.sub_path});
    defer gpa.free(png_path);
    const ppm_path = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/out.ppm", .{&tmp_dir.sub_path});
    defer gpa.free(ppm_path);

    try writePngFile(io, gpa, png_path, &rgba, width, height);
    try writePpmFile(io, ppm_path, &rgba, width, height);

    const expected_png = try encodePngAlloc(gpa, &rgba, width, height);
    defer gpa.free(expected_png);

    const actual_png = try tmp_dir.dir.readFileAlloc(io, "out.png", gpa, .unlimited);
    defer gpa.free(actual_png);
    try std.testing.expectEqualSlices(u8, expected_png, actual_png);

    const actual_ppm = try tmp_dir.dir.readFileAlloc(io, "out.ppm", gpa, .unlimited);
    defer gpa.free(actual_ppm);

    const expected_header = "P6\n17 13\n255\n";
    try std.testing.expect(actual_ppm.len == expected_header.len + width * height * 3);
    try std.testing.expectEqualStrings(expected_header, actual_ppm[0..expected_header.len]);

    const ppm_pixels = actual_ppm[expected_header.len..];
    for (0..width * height) |p| {
        try std.testing.expectEqual(rgba[p * 4 + 0], ppm_pixels[p * 3 + 0]);
        try std.testing.expectEqual(rgba[p * 4 + 1], ppm_pixels[p * 3 + 1]);
        try std.testing.expectEqual(rgba[p * 4 + 2], ppm_pixels[p * 3 + 2]);
    }
}

/// Test helper: extracts and concatenates IDAT payloads, inflates them and
/// reverses the PNG row filters. Caller owns the returned RGBA8 buffer.
fn testDecodePngRgbaAlloc(gpa: std.mem.Allocator, png: []const u8, width: u32, height: u32) ![]u8 {
    try std.testing.expectEqualSlices(u8, &png_signature, png[0..8]);

    var idat_combined: std.ArrayList(u8) = .empty;
    defer idat_combined.deinit(gpa);

    var pos: usize = 8;
    while (pos + 12 <= png.len) {
        const chunk_len = std.mem.readInt(u32, png[pos..][0..4], .big);
        const chunk_type = png[pos + 4 ..][0..4];
        const data = png[pos + 8 ..][0..chunk_len];
        if (std.mem.eql(u8, chunk_type, "IDAT")) try idat_combined.appendSlice(gpa, data);
        pos += 12 + chunk_len;
    }
    try std.testing.expectEqual(png.len, pos);

    const window_buf = try gpa.alloc(u8, std.compress.flate.max_window_len);
    defer gpa.free(window_buf);

    var in_reader: std.Io.Reader = .fixed(idat_combined.items);
    var decompress: std.compress.flate.Decompress = .init(&in_reader, .zlib, window_buf);

    var decompressed_aw: std.Io.Writer.Allocating = .init(gpa);
    defer decompressed_aw.deinit();
    _ = try decompress.reader.streamRemaining(&decompressed_aw.writer);

    const scanlines = decompressed_aw.written();
    const row_bytes: usize = @as(usize, width) * 4;
    try std.testing.expectEqual((row_bytes + 1) * height, scanlines.len);

    const out = try gpa.alloc(u8, row_bytes * height);
    errdefer gpa.free(out);
    for (0..height) |y| {
        const ft = scanlines[y * (row_bytes + 1)];
        const src = scanlines[y * (row_bytes + 1) + 1 ..][0..row_bytes];
        const dst = out[y * row_bytes ..][0..row_bytes];
        for (0..row_bytes) |i| {
            const a: u8 = if (i >= 4) dst[i - 4] else 0;
            const b: u8 = if (y > 0) out[(y - 1) * row_bytes + i] else 0;
            const c: u8 = if (i >= 4 and y > 0) out[(y - 1) * row_bytes + i - 4] else 0;
            const pred: u8 = switch (ft) {
                0 => 0,
                1 => a,
                2 => b,
                3 => @intCast((@as(u16, a) + @as(u16, b)) / 2),
                4 => paethPredictor(a, b, c),
                else => return error.TestUnexpectedResult,
            };
            dst[i] = src[i] +% pred;
        }
    }
    return out;
}

test "PngCompressionLevel parse" {
    try std.testing.expectEqual(PngCompressionLevel.store, PngCompressionLevel.parse("store").?);
    try std.testing.expectEqual(PngCompressionLevel.fast, PngCompressionLevel.parse("fast").?);
    try std.testing.expectEqual(PngCompressionLevel.default, PngCompressionLevel.parse("default").?);
    try std.testing.expectEqual(PngCompressionLevel.best, PngCompressionLevel.parse("best").?);
    try std.testing.expect(PngCompressionLevel.parse("ultra") == null);
}

test "adler32 known vectors" {
    try std.testing.expectEqual(@as(u32, 1), adler32(""));
    // RFC 1950 / Wikipedia example.
    try std.testing.expectEqual(@as(u32, 0x11E60398), adler32("Wikipedia"));
}

test "encodePngAllocLevel: every level round-trips losslessly" {
    const gpa = std.testing.allocator;
    const width: u32 = 257;
    const height: u32 = 97; // > 64 KiB of scanlines: exercises multiple stored blocks
    const rgba = makeSyntheticRgba(width, height);

    inline for (.{ PngCompressionLevel.store, .fast, .default, .best }) |level| {
        const png = try encodePngAllocLevel(gpa, &rgba, width, height, level);
        defer gpa.free(png);
        const decoded = try testDecodePngRgbaAlloc(gpa, png, width, height);
        defer gpa.free(decoded);
        try std.testing.expectEqualSlices(u8, &rgba, decoded);
    }
}

test "encodePngAllocLevel: default matches encodePngAlloc and store is largest" {
    const gpa = std.testing.allocator;
    const width: u32 = 64;
    const height: u32 = 48;
    const rgba = makeSyntheticRgba(width, height);

    const legacy = try encodePngAlloc(gpa, &rgba, width, height);
    defer gpa.free(legacy);
    const store = try encodePngAllocLevel(gpa, &rgba, width, height, .store);
    defer gpa.free(store);
    const fast = try encodePngAllocLevel(gpa, &rgba, width, height, .fast);
    defer gpa.free(fast);
    const default = try encodePngAllocLevel(gpa, &rgba, width, height, .default);
    defer gpa.free(default);
    const best = try encodePngAllocLevel(gpa, &rgba, width, height, .best);
    defer gpa.free(best);

    try std.testing.expectEqualSlices(u8, legacy, default);

    // store = raw scanlines + zlib/stored-block framing: exactly predictable.
    const raw_len = (width * 4 + 1) * height;
    const blocks = (raw_len - 1) / max_stored_block_len + 1;
    try std.testing.expectEqual(@as(usize, 57 + 2 + 5 * blocks + raw_len + 4), store.len);

    try std.testing.expect(store.len > fast.len);
    try std.testing.expect(store.len > default.len);
    try std.testing.expect(store.len > best.len);
    // No strict ordering is guaranteed between the compressing levels.
    try std.testing.expect(fast.len <= store.len and best.len <= store.len);
}

test "encodePngAllocLevel 1x1 store" {
    const gpa = std.testing.allocator;
    const px = [_]u8{ 1, 2, 3, 4 };
    const png = try encodePngAllocLevel(gpa, &px, 1, 1, .store);
    defer gpa.free(png);
    const decoded = try testDecodePngRgbaAlloc(gpa, png, 1, 1);
    defer gpa.free(decoded);
    try std.testing.expectEqualSlices(u8, &px, decoded);
}
