//! Shelf-packed R8_UNORM CPU glyph atlas backing dynamic UI text rendering.
//!
//! Pre-reserves a 2x2 solid opaque white texel block at `(0, 0)` so
//! `uv = (0.5 / dim, 0.5 / dim)` always samples `1.0`. Handles atlas overflow
//! by clearing the shelf cursor and cache while preserving the white texel.

const std = @import("std");
const ttf_rasterizer = @import("ttf_rasterizer.zig");

pub const FontFace = ttf_rasterizer.FontFace;
pub const LineMetrics = ttf_rasterizer.LineMetrics;

pub const GlyphKey = struct {
    codepoint: u21,
    px_size: u16,
};

pub const GlyphMetrics = struct {
    uv_min: [2]f32,
    uv_max: [2]f32,
    size_px: [2]u16,
    bearing_px: [2]i16,
    advance_px: f32,
};

pub const TextSize = struct {
    width: f32,
    height: f32,
};

pub const AtlasError = error{
    InvalidAtlasDimension,
    GlyphTooLargeForAtlas,
    OutOfMemory,
} || ttf_rasterizer.Error;

const padding_px: u32 = 1;
const white_block_dim: u32 = 2;

pub const GlyphAtlas = struct {
    gpa: std.mem.Allocator,
    face: FontFace,
    width: u32,
    height: u32,
    pixels: []u8,
    cache: std.AutoHashMap(GlyphKey, GlyphMetrics),
    tabular_digit_advance: std.AutoHashMap(u16, f32),
    cursor_x: u32,
    cursor_y: u32,
    shelf_height: u32,
    dirty: bool,
    /// Bumped every time the shelves are rebuilt (overflow reset or a new
    /// side), so a vertex build can tell that UVs it already emitted are stale.
    generation: u32 = 0,

    /// Initializes a square `dim x dim` (`dim = 1024` recommended) R8_UNORM glyph atlas.
    pub fn init(gpa: std.mem.Allocator, font_bytes: []const u8, dim: u32) AtlasError!GlyphAtlas {
        if (dim < white_block_dim + padding_px + 1) {
            return error.InvalidAtlasDimension;
        }
        const face = try FontFace.init(font_bytes);
        const total_pixels = std.math.mul(usize, dim, dim) catch return error.InvalidAtlasDimension;
        const pixels = try gpa.alloc(u8, total_pixels);
        errdefer gpa.free(pixels);

        var atlas = GlyphAtlas{
            .gpa = gpa,
            .face = face,
            .width = dim,
            .height = dim,
            .pixels = pixels,
            .cache = std.AutoHashMap(GlyphKey, GlyphMetrics).init(gpa),
            .tabular_digit_advance = std.AutoHashMap(u16, f32).init(gpa),
            .cursor_x = 0,
            .cursor_y = 0,
            .shelf_height = 0,
            .dirty = true,
        };
        atlas.resetShelfAndWhiteTexel();
        atlas.generation = 0;
        return atlas;
    }

    pub fn deinit(self: *GlyphAtlas) void {
        self.cache.deinit();
        self.tabular_digit_advance.deinit();
        self.gpa.free(self.pixels);
        self.pixels = &.{};
    }

    /// Returns scaled line metrics for `px_size` (clamped to supported rasterizer bounds).
    pub fn lineMetricsPx(self: *const GlyphAtlas, px_size: u16) LineMetrics {
        const clamped_px = std.math.clamp(px_size, ttf_rasterizer.min_px_size, ttf_rasterizer.max_px_size);
        return self.face.lineMetricsPx(clamped_px);
    }

    /// Returns cached or freshly rasterized `GlyphMetrics` for `(codepoint, px_size)`.
    ///
    /// When `tabular_nums` is `true`, `'0'..'9'`, `'+'`, `'-'`, `'.'`, `','`, `' '`
    /// share a uniform fixed `advance_px` derived per `px_size`.
    pub fn getOrRasterize(
        self: *GlyphAtlas,
        codepoint: u21,
        px_size: u16,
        tabular_nums: bool,
    ) AtlasError!GlyphMetrics {
        const effective_px = std.math.clamp(px_size, ttf_rasterizer.min_px_size, ttf_rasterizer.max_px_size);
        const key = GlyphKey{
            .codepoint = codepoint,
            .px_size = effective_px,
        };

        if (self.cache.get(key)) |cached| {
            return try self.applyTabularAdvance(cached, codepoint, effective_px, tabular_nums);
        }

        const glyph = try self.face.rasterizeCodepoint(self.gpa, codepoint, effective_px);
        defer self.gpa.free(glyph.pixels);

        var metrics = GlyphMetrics{
            .uv_min = .{ 0.0, 0.0 },
            .uv_max = .{ 0.0, 0.0 },
            .size_px = .{ glyph.width, glyph.height },
            .bearing_px = .{ glyph.bearing_x, glyph.bearing_y },
            .advance_px = glyph.advance_px,
        };

        if (glyph.width > 0 and glyph.height > 0) {
            const gw: u32 = glyph.width;
            const gh: u32 = glyph.height;
            const alloc_w = gw + padding_px;
            const alloc_h = gh + padding_px;

            if (alloc_w > self.width or alloc_h > self.height) {
                return error.GlyphTooLargeForAtlas;
            }

            if (self.cursor_x + alloc_w > self.width) {
                self.cursor_x = 0;
                self.cursor_y += self.shelf_height;
                self.shelf_height = 0;
            }

            if (self.cursor_y + alloc_h > self.height) {
                self.resetShelfAndWhiteTexel();
                if (self.cursor_x + alloc_w > self.width) {
                    self.cursor_x = 0;
                    self.cursor_y += self.shelf_height;
                    self.shelf_height = 0;
                }
                if (self.cursor_y + alloc_h > self.height) {
                    return error.GlyphTooLargeForAtlas;
                }
            }

            for (0..gh) |row| {
                const dst_off = (self.cursor_y + @as(u32, @intCast(row))) * self.width + self.cursor_x;
                const src_off = row * gw;
                @memcpy(self.pixels[dst_off..][0..gw], glyph.pixels[src_off..][0..gw]);
            }

            const inv_w = 1.0 / @as(f32, @floatFromInt(self.width));
            const inv_h = 1.0 / @as(f32, @floatFromInt(self.height));
            metrics.uv_min = .{
                @as(f32, @floatFromInt(self.cursor_x)) * inv_w,
                @as(f32, @floatFromInt(self.cursor_y)) * inv_h,
            };
            metrics.uv_max = .{
                @as(f32, @floatFromInt(self.cursor_x + gw)) * inv_w,
                @as(f32, @floatFromInt(self.cursor_y + gh)) * inv_h,
            };

            self.cursor_x += alloc_w;
            self.shelf_height = @max(self.shelf_height, alloc_h);
            self.dirty = true;
        }

        try self.cache.put(key, metrics);
        return try self.applyTabularAdvance(metrics, codepoint, effective_px, tabular_nums);
    }

    /// Measures the bounding `(width, height)` in pixels of UTF-8 `text` (supporting `\n`).
    pub fn measureUtf8(
        self: *GlyphAtlas,
        text: []const u8,
        px_size: u16,
        tabular_nums: bool,
    ) AtlasError!TextSize {
        if (text.len == 0) return .{ .width = 0.0, .height = 0.0 };

        const effective_px = std.math.clamp(px_size, ttf_rasterizer.min_px_size, ttf_rasterizer.max_px_size);
        const line_metrics = self.face.lineMetricsPx(effective_px);

        var cur_w: f32 = 0.0;
        var max_w: f32 = 0.0;
        var num_lines: usize = 1;
        var idx: usize = 0;

        while (idx < text.len) {
            const cp = nextUtf8Codepoint(text, &idx);
            if (cp == '\n') {
                max_w = @max(max_w, cur_w);
                cur_w = 0.0;
                num_lines += 1;
                continue;
            }
            if (cp == '\r') continue;

            const gm = try self.getOrRasterize(cp, effective_px, tabular_nums);
            cur_w += gm.advance_px;
        }

        max_w = @max(max_w, cur_w);
        return .{
            .width = max_w,
            .height = @as(f32, @floatFromInt(num_lines)) * line_metrics.line_height,
        };
    }

    fn resetShelfAndWhiteTexel(self: *GlyphAtlas) void {
        @memset(self.pixels, 0);
        self.cache.clearRetainingCapacity();

        // Pre-reserve a 2x2 solid opaque white texel block at (0, 0).
        for (0..white_block_dim) |y| {
            for (0..white_block_dim) |x| {
                self.pixels[y * self.width + x] = 255;
            }
        }

        self.cursor_x = white_block_dim + padding_px;
        self.cursor_y = 0;
        self.shelf_height = white_block_dim + padding_px;
        self.dirty = true;
        self.generation +%= 1;
    }

    /// Rebuilds the atlas as `dim x dim`: shelves and cached glyphs are dropped,
    /// `generation` goes up by one and `dirty` is set. Same side: nothing.
    pub fn resize(self: *GlyphAtlas, dim: u32) AtlasError!void {
        if (dim == self.width and dim == self.height) return;
        if (dim < white_block_dim + padding_px + 1) return error.InvalidAtlasDimension;
        const total_pixels = std.math.mul(usize, dim, dim) catch return error.InvalidAtlasDimension;
        const pixels = try self.gpa.alloc(u8, total_pixels);
        self.gpa.free(self.pixels);
        self.pixels = pixels;
        self.width = dim;
        self.height = dim;
        self.resetShelfAndWhiteTexel();
    }

    fn applyTabularAdvance(
        self: *GlyphAtlas,
        metrics: GlyphMetrics,
        codepoint: u21,
        effective_px: u16,
        tabular_nums: bool,
    ) !GlyphMetrics {
        if (!tabular_nums or !isTabularChar(codepoint)) return metrics;
        var out = metrics;
        out.advance_px = try self.tabularAdvanceForPx(effective_px);
        return out;
    }

    fn tabularAdvanceForPx(self: *GlyphAtlas, effective_px: u16) !f32 {
        if (self.tabular_digit_advance.get(effective_px)) |adv| {
            return adv;
        }
        const gid0 = self.face.lookupGlyphId('0');
        const gid9 = self.face.lookupGlyphId('9');
        const fallback = @as(f32, @floatFromInt(effective_px)) * 0.55;
        const adv0 = if (gid0 != 0) self.face.glyphAdvancePx(gid0, effective_px) else fallback;
        const adv9 = if (gid9 != 0) self.face.glyphAdvancePx(gid9, effective_px) else fallback;
        var tab_adv = @max(adv0, adv9);
        inline for ("12345678") |ch| {
            const gid = self.face.lookupGlyphId(ch);
            if (gid != 0) {
                tab_adv = @max(tab_adv, self.face.glyphAdvancePx(gid, effective_px));
            }
        }
        try self.tabular_digit_advance.put(effective_px, tab_adv);
        return tab_adv;
    }
};

fn isTabularChar(cp: u21) bool {
    return switch (cp) {
        '0'...'9', '+', '-', '.', ',', ' ' => true,
        else => false,
    };
}

fn nextUtf8Codepoint(text: []const u8, idx: *usize) u21 {
    const start = idx.*;
    const seq_len = std.unicode.utf8ByteSequenceLength(text[start]) catch {
        idx.* += 1;
        return std.unicode.replacement_character;
    };
    if (start + seq_len > text.len) {
        idx.* = text.len;
        return std.unicode.replacement_character;
    }
    const cp: u21 = switch (seq_len) {
        1 => text[start],
        2 => std.unicode.utf8Decode2(text[start..][0..2].*) catch {
            idx.* += 1;
            return std.unicode.replacement_character;
        },
        3 => std.unicode.utf8Decode3(text[start..][0..3].*) catch {
            idx.* += 1;
            return std.unicode.replacement_character;
        },
        4 => std.unicode.utf8Decode4(text[start..][0..4].*) catch {
            idx.* += 1;
            return std.unicode.replacement_character;
        },
        else => unreachable,
    };
    idx.* += seq_len;
    return cp;
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

test "GlyphAtlas Japanese UI strings, tabular numbers, white texel, and leak check" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    var atlas = try GlyphAtlas.init(gpa, mf.data, 1024);
    defer atlas.deinit();

    // Pre-reserved 2x2 white texel at (0,0)
    try std.testing.expectEqual(@as(u8, 255), atlas.pixels[0]);
    try std.testing.expectEqual(@as(u8, 255), atlas.pixels[1]);
    try std.testing.expectEqual(@as(u8, 255), atlas.pixels[1024]);
    try std.testing.expectEqual(@as(u8, 255), atlas.pixels[1025]);

    const ui_strings = [_][]const u8{
        "ファイルを開く",
        "断面スライス",
        "再生",
        "一時停止",
        "動画書き出し",
    };

    for (ui_strings) |label| {
        const size = try atlas.measureUtf8(label, 18, false);
        try std.testing.expect(size.width > 0.0);
        try std.testing.expect(size.height > 0.0);

        var idx: usize = 0;
        while (idx < label.len) {
            const cp = nextUtf8Codepoint(label, &idx);
            const gm = try atlas.getOrRasterize(cp, 18, false);
            try std.testing.expect(gm.size_px[0] > 0 and gm.size_px[1] > 0);
            try std.testing.expect(gm.uv_max[0] > gm.uv_min[0]);
            try std.testing.expect(gm.uv_max[1] > gm.uv_min[1]);

            // Verify at least one non-zero alpha pixel exists inside the atlas rect.
            const x0: u32 = @intFromFloat(@round(gm.uv_min[0] * @as(f32, @floatFromInt(atlas.width))));
            const y0: u32 = @intFromFloat(@round(gm.uv_min[1] * @as(f32, @floatFromInt(atlas.height))));
            var alpha_sum: usize = 0;
            for (0..gm.size_px[1]) |row| {
                const off = (y0 + @as(u32, @intCast(row))) * atlas.width + x0;
                for (atlas.pixels[off..][0..gm.size_px[0]]) |px| {
                    alpha_sum += px;
                }
            }
            try std.testing.expect(alpha_sum > 0);
        }
    }

    // Tabular width check: "111.11" == "888.88" within 0.01px
    const w1 = try atlas.measureUtf8("111.11", 16, true);
    const w8 = try atlas.measureUtf8("888.88", 16, true);
    try std.testing.expectApproxEqAbs(w1.width, w8.width, 0.01);
    try std.testing.expect(w1.width > 0.0);

    // All tabular characters share identical fixed advance when tabular_nums = true.
    const tab_ref = (try atlas.getOrRasterize('0', 16, true)).advance_px;
    for ("0123456789+-., ") |ch| {
        const gm = try atlas.getOrRasterize(ch, 16, true);
        try std.testing.expectApproxEqAbs(tab_ref, gm.advance_px, 0.001);
    }

    // Dirty flag tracks newly uploaded glyphs vs cache hits.
    atlas.dirty = false;
    _ = try atlas.getOrRasterize('0', 16, true);
    try std.testing.expect(!atlas.dirty);
    _ = try atlas.getOrRasterize('Z', 16, false);
    try std.testing.expect(atlas.dirty);
}

test "GlyphAtlas generation goes up by one on every overflow reset" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    var atlas = try GlyphAtlas.init(gpa, mf.data, 64);
    defer atlas.deinit();
    const start = atlas.generation;
    var resets: u32 = 0;
    for ("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789") |ch| {
        const gen = atlas.generation;
        const cached = atlas.cache.count();
        _ = try atlas.getOrRasterize(ch, 32, false);
        // A reset empties the cache, so the count drops below the one before.
        if (atlas.cache.count() <= cached) {
            resets += 1;
            try std.testing.expectEqual(gen + 1, atlas.generation);
        } else {
            try std.testing.expectEqual(gen, atlas.generation);
        }
    }
    try std.testing.expect(resets > 0);
    try std.testing.expectEqual(start + resets, atlas.generation);
}

test "GlyphAtlas handles full atlas reset cleanly while preserving white texel" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    var atlas = try GlyphAtlas.init(gpa, mf.data, 64);
    defer atlas.deinit();

    // Rasterize many large glyphs at 32px so the 64x64 atlas overflows and resets.
    const chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";
    for (chars) |ch| {
        const gm = try atlas.getOrRasterize(ch, 32, true);
        try std.testing.expect(gm.size_px[0] > 0);
    }

    // White 2x2 block at (0,0) must still be intact after reset.
    try std.testing.expectEqual(@as(u8, 255), atlas.pixels[0]);
    try std.testing.expectEqual(@as(u8, 255), atlas.pixels[1]);
    try std.testing.expectEqual(@as(u8, 255), atlas.pixels[64]);
    try std.testing.expectEqual(@as(u8, 255), atlas.pixels[65]);
}
