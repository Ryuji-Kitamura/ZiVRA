//! Reads the application icon (`assets/icon/zvr.ico`, `014` FR-015) for the
//! window systems that take pixels (X11 `_NET_WM_ICON`). Only the uncompressed
//! 32bpp BMP images of the `.ico` are read; PNG images (the 256 px one) are
//! skipped, so no PNG decoder is needed. OS-independent (`research.md` 4).

const std = @import("std");

/// The `.ico` built by `tools/icon/build.sh` from `assets/icon/zvr_icon.svg`.
pub const app_ico: []const u8 = @embedFile("zvr_ico");

pub const Error = error{ InvalidIco, NotFound, OutOfMemory };

/// One image of the `.ico`: `pixels` are ARGB (`0xAARRGGBB`), top row first,
/// as `_NET_WM_ICON` takes them after its width and height.
pub const IconImage = struct {
    width: u32,
    height: u32,
    pixels: []u32,

    pub fn deinit(self: *IconImage, gpa: std.mem.Allocator) void {
        gpa.free(self.pixels);
        self.* = undefined;
    }
};

const dir_header_len = 6;
const dir_entry_len = 16;
const bmp_header_len = 40;

/// Finds the `size` x `size` 32bpp BMP image of `ico` and returns its pixels.
/// `error.NotFound` when there is none, `error.InvalidIco` when the directory
/// or the image points outside `ico` or is not an uncompressed 32bpp BMP.
pub fn decodeSquare(gpa: std.mem.Allocator, ico: []const u8, size: u32) Error!IconImage {
    if (size == 0 or size > 256) return error.NotFound;
    if (ico.len < dir_header_len) return error.InvalidIco;
    if (readU16(ico, 0) != 0 or readU16(ico, 2) != 1) return error.InvalidIco;
    const count: usize = readU16(ico, 4);
    if (dir_header_len + count * dir_entry_len > ico.len) return error.InvalidIco;

    var i: usize = 0;
    while (i < count) : (i += 1) {
        const e = dir_header_len + i * dir_entry_len;
        const w: u32 = if (ico[e] == 0) 256 else ico[e];
        const h: u32 = if (ico[e + 1] == 0) 256 else ico[e + 1];
        if (w != size or h != size) continue;
        const len: usize = readU32(ico, e + 8);
        const off: usize = readU32(ico, e + 12);
        if (off > ico.len or len > ico.len - off) return error.InvalidIco;
        const data = ico[off .. off + len];
        // PNG images start with the PNG signature; they are not read here.
        if (data.len >= 4 and std.mem.eql(u8, data[0..4], "\x89PNG")) continue;
        return decodeBmp(gpa, data, size);
    }
    return error.NotFound;
}

fn decodeBmp(gpa: std.mem.Allocator, data: []const u8, size: u32) Error!IconImage {
    if (data.len < bmp_header_len) return error.InvalidIco;
    if (readU32(data, 0) != bmp_header_len) return error.InvalidIco;
    const w = readI32(data, 4);
    const h = readI32(data, 8);
    // The height counts the pixel rows and the AND mask rows.
    if (w != @as(i32, @intCast(size)) or h != 2 * @as(i32, @intCast(size))) return error.InvalidIco;
    if (readU16(data, 12) != 1 or readU16(data, 14) != 32) return error.InvalidIco;
    if (readU32(data, 16) != 0) return error.InvalidIco; // BI_RGB only.

    const n: usize = @as(usize, size) * size;
    const pixel_bytes = n * 4;
    if (data.len - bmp_header_len < pixel_bytes) return error.InvalidIco;
    const src = data[bmp_header_len .. bmp_header_len + pixel_bytes];

    const pixels = try gpa.alloc(u32, n);
    errdefer gpa.free(pixels);
    const row: usize = size;
    var y: usize = 0;
    while (y < row) : (y += 1) {
        // BMP rows go bottom-up.
        const src_row = src[(row - 1 - y) * row * 4 ..][0 .. row * 4];
        for (pixels[y * row ..][0..row], 0..) |*p, x| {
            const b: u32 = src_row[x * 4];
            const g: u32 = src_row[x * 4 + 1];
            const r: u32 = src_row[x * 4 + 2];
            const a: u32 = src_row[x * 4 + 3];
            p.* = (a << 24) | (r << 16) | (g << 8) | b;
        }
    }
    return .{ .width = size, .height = size, .pixels = pixels };
}

fn readU16(b: []const u8, at: usize) u16 {
    return std.mem.readInt(u16, b[at..][0..2], .little);
}

fn readU32(b: []const u8, at: usize) u32 {
    return std.mem.readInt(u32, b[at..][0..4], .little);
}

fn readI32(b: []const u8, at: usize) i32 {
    return std.mem.readInt(i32, b[at..][0..4], .little);
}

test "014 icon: the embedded zvr.ico gives its 32 and 48 px images, top row first, with the drawing's alpha" {
    const gpa = std.testing.allocator;
    for ([_]u32{ 32, 48 }) |size| {
        var img = try decodeSquare(gpa, app_ico, size);
        defer img.deinit(gpa);
        try std.testing.expectEqual(size, img.width);
        try std.testing.expectEqual(size, img.height);
        try std.testing.expectEqual(@as(usize, size) * size, img.pixels.len);
        // The corners of the drawing are transparent; something is drawn in the middle.
        try std.testing.expectEqual(@as(u32, 0), img.pixels[0] >> 24);
        try std.testing.expectEqual(@as(u32, 0), img.pixels[img.pixels.len - 1] >> 24);
        var opaque_count: usize = 0;
        for (img.pixels) |p| {
            if (p >> 24 >= 0x80) opaque_count += 1;
        }
        try std.testing.expect(opaque_count > img.pixels.len / 8);
    }
    var small = try decodeSquare(gpa, app_ico, 16);
    small.deinit(gpa);
}

test "014 icon: the 256 px PNG image is skipped, and a missing size is NotFound" {
    const gpa = std.testing.allocator;
    try std.testing.expectError(error.NotFound, decodeSquare(gpa, app_ico, 256));
    try std.testing.expectError(error.NotFound, decodeSquare(gpa, app_ico, 64));
    try std.testing.expectError(error.NotFound, decodeSquare(gpa, app_ico, 0));
}

test "014 icon: rows are flipped from the bottom-up BMP and channels become ARGB" {
    const gpa = std.testing.allocator;
    // One 2x2 image: bottom row (blue, green), top row (red, white), alpha 0xff.
    var ico: [6 + 16 + 40 + 16 + 8]u8 = @splat(0);
    std.mem.writeInt(u16, ico[2..4], 1, .little);
    std.mem.writeInt(u16, ico[4..6], 1, .little);
    ico[6] = 2;
    ico[7] = 2;
    std.mem.writeInt(u32, ico[14..18], 40 + 16 + 8, .little);
    std.mem.writeInt(u32, ico[18..22], 22, .little);
    const bmp = ico[22..];
    std.mem.writeInt(u32, bmp[0..4], 40, .little);
    std.mem.writeInt(i32, bmp[4..8], 2, .little);
    std.mem.writeInt(i32, bmp[8..12], 4, .little);
    std.mem.writeInt(u16, bmp[12..14], 1, .little);
    std.mem.writeInt(u16, bmp[14..16], 32, .little);
    const px = bmp[40..56];
    @memcpy(px[0..4], &[_]u8{ 0xff, 0, 0, 0xff }); // bottom-left: blue (B G R A)
    @memcpy(px[4..8], &[_]u8{ 0, 0xff, 0, 0xff }); // bottom-right: green
    @memcpy(px[8..12], &[_]u8{ 0, 0, 0xff, 0xff }); // top-left: red
    @memcpy(px[12..16], &[_]u8{ 0xff, 0xff, 0xff, 0xff }); // top-right: white
    var img = try decodeSquare(gpa, &ico, 2);
    defer img.deinit(gpa);
    try std.testing.expectEqualSlices(u32, &.{ 0xffff0000, 0xffffffff, 0xff0000ff, 0xff00ff00 }, img.pixels);
}

test "014 icon: a broken directory or image is InvalidIco, not a panic" {
    const gpa = std.testing.allocator;
    try std.testing.expectError(error.InvalidIco, decodeSquare(gpa, "", 32));
    try std.testing.expectError(error.InvalidIco, decodeSquare(gpa, "\x00\x00\x02\x00\x01\x00", 32)); // type 2 (cursor)
    // The directory says 5 entries but has none.
    try std.testing.expectError(error.InvalidIco, decodeSquare(gpa, "\x00\x00\x01\x00\x05\x00", 32));

    // Point the 32 px entry (the second) outside the file.
    const bad = try gpa.dupe(u8, app_ico);
    defer gpa.free(bad);
    std.mem.writeInt(u32, bad[6 + 16 + 12 ..][0..4], @intCast(bad.len - 10), .little);
    try std.testing.expectError(error.InvalidIco, decodeSquare(gpa, bad, 32));
    // A 24bpp image.
    @memcpy(bad, app_ico);
    const off = std.mem.readInt(u32, bad[6 + 16 + 12 ..][0..4], .little);
    std.mem.writeInt(u16, bad[off + 14 ..][0..2], 24, .little);
    try std.testing.expectError(error.InvalidIco, decodeSquare(gpa, bad, 32));
    // A height that does not count the mask rows.
    @memcpy(bad, app_ico);
    std.mem.writeInt(i32, bad[off + 8 ..][0..4], 32, .little);
    try std.testing.expectError(error.InvalidIco, decodeSquare(gpa, bad, 32));
    // Cut in the middle of the pixels.
    try std.testing.expectError(error.InvalidIco, decodeSquare(gpa, app_ico[0 .. off + 40 + 100], 32));
}

test "fuzz ico reader" {
    try std.testing.fuzz({}, struct {
        fn fuzzFn(_: void, smith: *std.testing.Smith) !void {
            var buf: [4096]u8 = undefined;
            const len = smith.slice(&buf);
            for ([_]u32{ 1, 2, 16, 32, 48 }) |size| {
                var img = decodeSquare(std.testing.allocator, buf[0..len], size) catch continue;
                img.deinit(std.testing.allocator);
            }
        }
    }.fuzzFn, .{});
}
