//! Pure-Zig TrueType (sfnt) font parser and anti-aliased scanline rasterizer.
//!
//! Supports `head`, `hhea`, `hmtx`, `maxp`, `loca`, `glyf` (simple and compound
//! glyphs), and Unicode `cmap` (Format 12 and Format 4) with zero C/FreeType FFI.
//! All binary table reads are explicitly bounds-checked.

const std = @import("std");

pub const min_px_size: u16 = 10;
pub const max_px_size: u16 = 96;

const max_compound_depth: u8 = 8;
const max_compound_components: usize = 512;
const max_outline_points: usize = 65536;
const max_bitmap_dim: i32 = 512;
const subpixel_rows: usize = 8;
const bezier_flatness_tol_sq: f32 = 0.01;
const max_bezier_depth: u8 = 8;

pub const LineMetrics = struct {
    ascent: f32,
    /// Scaled `hhea` descent (typically negative, below baseline).
    descent: f32,
    line_height: f32,
};

pub const RasterizedGlyph = struct {
    pixels: []u8,
    width: u16,
    height: u16,
    bearing_x: i16,
    bearing_y: i16,
    advance_px: f32,
};

pub const Error = error{
    UnexpectedEndOfData,
    InvalidFontFormat,
    MissingRequiredTable,
    InvalidFontTable,
    UnsupportedCmap,
    InvalidGlyphOffset,
    InvalidGlyphData,
    InvalidGlyphId,
    CompoundGlyphTooDeep,
    GlyphTooLarge,
    OutOfMemory,
};

const CmapFormat = enum {
    format4,
    format12,
};

const CmapSelection = struct {
    format: CmapFormat,
    subtable: []const u8,
    seg_count_x2: u16 = 0,
    num_groups: u32 = 0,
};

const Point = struct {
    x: f32,
    y: f32,
    on_curve: bool,
};

const Edge = struct {
    x0: f32,
    y0: f32,
    x1: f32,
    y1: f32,
};

const Crossing = struct {
    x: f32,
    dir: i32,
};

const Outline = struct {
    points: std.ArrayList(Point) = .empty,
    contour_ends: std.ArrayList(usize) = .empty,

    fn deinit(self: *Outline, gpa: std.mem.Allocator) void {
        self.points.deinit(gpa);
        self.contour_ends.deinit(gpa);
    }
};

/// Parsed TrueType font face borrowing `ttf_bytes`.
pub const FontFace = struct {
    ttf_bytes: []const u8,
    head: []const u8,
    hhea: []const u8,
    hmtx: []const u8,
    maxp: []const u8,
    loca: []const u8,
    glyf: []const u8,
    cmap: []const u8,

    units_per_em: u16,
    index_to_loc_format: i16,
    ascent: i16,
    descent: i16,
    line_gap: i16,
    number_of_hmetrics: u16,
    num_glyphs: u16,

    cmap_sel: CmapSelection,

    /// Parses an sfnt TrueType font buffer and selects the best Unicode `cmap` subtable.
    pub fn init(ttf_bytes: []const u8) Error!FontFace {
        const sfnt_version = try readU32(ttf_bytes, 0);
        if (sfnt_version != 0x00010000 and sfnt_version != 0x74727565) {
            return error.InvalidFontFormat;
        }

        const num_tables = try readU16(ttf_bytes, 4);
        const dir_end = 12 + @as(usize, num_tables) * 16;
        if (ttf_bytes.len < dir_end) return error.UnexpectedEndOfData;

        var head: ?[]const u8 = null;
        var hhea: ?[]const u8 = null;
        var hmtx: ?[]const u8 = null;
        var maxp: ?[]const u8 = null;
        var loca: ?[]const u8 = null;
        var glyf: ?[]const u8 = null;
        var cmap: ?[]const u8 = null;

        for (0..num_tables) |i| {
            const rec_off = 12 + i * 16;
            const tag = ttf_bytes[rec_off .. rec_off + 4];
            const offset: usize = try readU32(ttf_bytes, rec_off + 8);
            const length: usize = try readU32(ttf_bytes, rec_off + 12);

            if (std.mem.eql(u8, tag, "head")) {
                head = try subslice(ttf_bytes, offset, length);
            } else if (std.mem.eql(u8, tag, "hhea")) {
                hhea = try subslice(ttf_bytes, offset, length);
            } else if (std.mem.eql(u8, tag, "hmtx")) {
                hmtx = try subslice(ttf_bytes, offset, length);
            } else if (std.mem.eql(u8, tag, "maxp")) {
                maxp = try subslice(ttf_bytes, offset, length);
            } else if (std.mem.eql(u8, tag, "loca")) {
                loca = try subslice(ttf_bytes, offset, length);
            } else if (std.mem.eql(u8, tag, "glyf")) {
                glyf = try subslice(ttf_bytes, offset, length);
            } else if (std.mem.eql(u8, tag, "cmap")) {
                cmap = try subslice(ttf_bytes, offset, length);
            }
        }

        const head_tbl = head orelse return error.MissingRequiredTable;
        const hhea_tbl = hhea orelse return error.MissingRequiredTable;
        const hmtx_tbl = hmtx orelse return error.MissingRequiredTable;
        const maxp_tbl = maxp orelse return error.MissingRequiredTable;
        const loca_tbl = loca orelse return error.MissingRequiredTable;
        const glyf_tbl = glyf orelse return error.MissingRequiredTable;
        const cmap_tbl = cmap orelse return error.MissingRequiredTable;

        if (head_tbl.len < 54) return error.InvalidFontTable;
        const units_per_em = try readU16(head_tbl, 18);
        if (units_per_em == 0) return error.InvalidFontTable;
        const index_to_loc_format = try readI16(head_tbl, 50);
        if (index_to_loc_format != 0 and index_to_loc_format != 1) {
            return error.InvalidFontTable;
        }

        if (maxp_tbl.len < 6) return error.InvalidFontTable;
        const num_glyphs = try readU16(maxp_tbl, 4);
        if (num_glyphs == 0) return error.InvalidFontTable;

        if (hhea_tbl.len < 36) return error.InvalidFontTable;
        const ascent = try readI16(hhea_tbl, 4);
        const descent = try readI16(hhea_tbl, 6);
        const line_gap = try readI16(hhea_tbl, 8);
        const number_of_hmetrics = try readU16(hhea_tbl, 34);
        if (number_of_hmetrics == 0) return error.InvalidFontTable;
        if (hmtx_tbl.len < @as(usize, number_of_hmetrics) * 4) {
            return error.InvalidFontTable;
        }

        const loca_entry_size: usize = if (index_to_loc_format == 0) 2 else 4;
        const required_loca_bytes = (@as(usize, num_glyphs) + 1) * loca_entry_size;
        if (loca_tbl.len < required_loca_bytes) return error.InvalidFontTable;

        const cmap_sel = try selectBestCmap(cmap_tbl);

        return .{
            .ttf_bytes = ttf_bytes,
            .head = head_tbl,
            .hhea = hhea_tbl,
            .hmtx = hmtx_tbl,
            .maxp = maxp_tbl,
            .loca = loca_tbl,
            .glyf = glyf_tbl,
            .cmap = cmap_tbl,
            .units_per_em = units_per_em,
            .index_to_loc_format = index_to_loc_format,
            .ascent = ascent,
            .descent = descent,
            .line_gap = line_gap,
            .number_of_hmetrics = number_of_hmetrics,
            .num_glyphs = num_glyphs,
            .cmap_sel = cmap_sel,
        };
    }

    /// Maps a Unicode codepoint to a TrueType glyph ID, returning `0` if unmapped.
    pub fn lookupGlyphId(self: *const FontFace, codepoint: u21) u16 {
        return switch (self.cmap_sel.format) {
            .format12 => self.lookupFormat12(codepoint),
            .format4 => self.lookupFormat4(codepoint),
        };
    }

    fn lookupFormat12(self: *const FontFace, codepoint: u21) u16 {
        const subtable = self.cmap_sel.subtable;
        const num_groups = self.cmap_sel.num_groups;
        const cp: u32 = codepoint;

        var lo: u32 = 0;
        var hi: u32 = num_groups;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            const off = 16 + @as(usize, mid) * 12;
            const start_cc = readU32(subtable, off) catch return 0;
            const end_cc = readU32(subtable, off + 4) catch return 0;
            if (cp < start_cc) {
                hi = mid;
            } else if (cp > end_cc) {
                lo = mid + 1;
            } else {
                const start_gid = readU32(subtable, off + 8) catch return 0;
                const gid32 = start_gid +% (cp - start_cc);
                if (gid32 >= self.num_glyphs) return 0;
                return @intCast(gid32);
            }
        }
        return 0;
    }

    fn lookupFormat4(self: *const FontFace, codepoint: u21) u16 {
        if (codepoint > 0xFFFF) return 0;
        const cp: u16 = @intCast(codepoint);
        const subtable = self.cmap_sel.subtable;
        const seg_count_x2: usize = self.cmap_sel.seg_count_x2;
        const seg_count = seg_count_x2 / 2;

        const end_code_off: usize = 14;
        const start_code_off: usize = 16 + seg_count_x2;
        const id_delta_off: usize = 16 + 2 * seg_count_x2;
        const id_range_off_base: usize = 16 + 3 * seg_count_x2;

        var lo: usize = 0;
        var hi: usize = seg_count;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            const end_cc = readU16(subtable, end_code_off + mid * 2) catch return 0;
            if (cp > end_cc) {
                lo = mid + 1;
            } else {
                hi = mid;
            }
        }
        if (lo >= seg_count) return 0;

        const end_cc = readU16(subtable, end_code_off + lo * 2) catch return 0;
        const start_cc = readU16(subtable, start_code_off + lo * 2) catch return 0;
        if (cp < start_cc or cp > end_cc) return 0;

        const id_delta = readI16(subtable, id_delta_off + lo * 2) catch return 0;
        const id_range_pos = id_range_off_base + lo * 2;
        const id_range_off = readU16(subtable, id_range_pos) catch return 0;

        const raw_gid: u16 = if (id_range_off == 0)
            cp +% @as(u16, @bitCast(id_delta))
        else blk: {
            const glyph_idx_pos = id_range_pos + @as(usize, id_range_off) + @as(usize, cp - start_cc) * 2;
            const glyph_idx = readU16(subtable, glyph_idx_pos) catch return 0;
            if (glyph_idx == 0) break :blk 0;
            break :blk glyph_idx +% @as(u16, @bitCast(id_delta));
        };

        if (raw_gid >= self.num_glyphs) return 0;
        return raw_gid;
    }

    /// Returns the horizontal advance width in pixels for `glyph_id` at `px_size`.
    pub fn glyphAdvancePx(self: *const FontFace, glyph_id: u16, px_size: u16) f32 {
        const clamped_gid = if (glyph_id >= self.num_glyphs) 0 else glyph_id;
        const metric_idx = @min(clamped_gid, self.number_of_hmetrics - 1);
        const advance_fu = readU16(self.hmtx, @as(usize, metric_idx) * 4) catch 0;
        const scale = @as(f32, @floatFromInt(px_size)) / @as(f32, @floatFromInt(self.units_per_em));
        return @as(f32, @floatFromInt(advance_fu)) * scale;
    }

    /// Returns scaled line metrics (`ascent`, `descent`, `line_height`) in pixels.
    pub fn lineMetricsPx(self: *const FontFace, px_size: u16) LineMetrics {
        const scale = @as(f32, @floatFromInt(px_size)) / @as(f32, @floatFromInt(self.units_per_em));
        const asc = @as(f32, @floatFromInt(self.ascent)) * scale;
        const desc = @as(f32, @floatFromInt(self.descent)) * scale;
        const gap = @as(f32, @floatFromInt(self.line_gap)) * scale;
        const raw_lh = asc - desc + gap;
        const lh = if (raw_lh > 0.0) raw_lh else @as(f32, @floatFromInt(px_size));
        return .{
            .ascent = asc,
            .descent = desc,
            .line_height = lh,
        };
    }

    /// Rasterizes `codepoint` at `px_size` (clamped to `10..96`) into an `R8` alpha bitmap.
    ///
    /// Caller owns `RasterizedGlyph.pixels` and must free it with `gpa.free(glyph.pixels)`.
    /// Whitespace returns a `0x0` bitmap with proper `advance_px`; missing or empty
    /// non-whitespace glyphs fall back to a clean hollow tofu rectangle (`□`).
    pub fn rasterizeCodepoint(
        self: *const FontFace,
        gpa: std.mem.Allocator,
        codepoint: u21,
        px_size: u16,
    ) Error!RasterizedGlyph {
        const clamped_px = std.math.clamp(px_size, min_px_size, max_px_size);
        const gid = self.lookupGlyphId(codepoint);

        // The break and join marks of GUI texts (023 FR-013): no width, nothing drawn.
        if (codepoint == 0x200B or codepoint == 0x2060) {
            return .{ .pixels = try gpa.alloc(u8, 0), .width = 0, .height = 0, .bearing_x = 0, .bearing_y = 0, .advance_px = 0.0 };
        }

        if (isWhitespace(codepoint)) {
            const advance = self.whitespaceAdvancePx(codepoint, gid, clamped_px);
            return .{
                .pixels = try gpa.alloc(u8, 0),
                .width = 0,
                .height = 0,
                .bearing_x = 0,
                .bearing_y = 0,
                .advance_px = advance,
            };
        }

        const advance = if (gid != 0) self.glyphAdvancePx(gid, clamped_px) else 0.0;

        if (gid == 0) {
            return renderTofuGlyph(gpa, clamped_px, advance);
        }

        var outline: Outline = .{};
        defer outline.deinit(gpa);

        try self.loadGlyphOutline(gpa, gid, &outline, 0);
        if (outline.points.items.len == 0 or outline.contour_ends.items.len == 0) {
            return renderTofuGlyph(gpa, clamped_px, advance);
        }

        const scale = @as(f32, @floatFromInt(clamped_px)) / @as(f32, @floatFromInt(self.units_per_em));

        var min_x: f32 = std.math.inf(f32);
        var min_y: f32 = std.math.inf(f32);
        var max_x: f32 = -std.math.inf(f32);
        var max_y: f32 = -std.math.inf(f32);
        for (outline.points.items) |*pt| {
            pt.x *= scale;
            pt.y *= scale;
            if (!std.math.isFinite(pt.x) or !std.math.isFinite(pt.y)) {
                return error.InvalidGlyphData;
            }
            min_x = @min(min_x, pt.x);
            min_y = @min(min_y, pt.y);
            max_x = @max(max_x, pt.x);
            max_y = @max(max_y, pt.y);
        }

        const ix0: i32 = @intFromFloat(@floor(min_x));
        const iy0: i32 = @intFromFloat(@floor(min_y));
        const ix1: i32 = @intFromFloat(@ceil(max_x));
        const iy1: i32 = @intFromFloat(@ceil(max_y));

        const bw = ix1 - ix0;
        const bh = iy1 - iy0;
        if (bw <= 0 or bh <= 0) {
            return renderTofuGlyph(gpa, clamped_px, advance);
        }
        if (bw > max_bitmap_dim or bh > max_bitmap_dim) {
            return error.GlyphTooLarge;
        }
        if (ix0 < std.math.minInt(i16) or ix0 > std.math.maxInt(i16) or
            iy1 < std.math.minInt(i16) or iy1 > std.math.maxInt(i16))
        {
            return error.GlyphTooLarge;
        }

        const width: u16 = @intCast(bw);
        const height: u16 = @intCast(bh);
        const ox_f: f32 = @floatFromInt(ix0);
        const oy_f: f32 = @floatFromInt(iy1);

        var edges: std.ArrayList(Edge) = .empty;
        defer edges.deinit(gpa);

        try flattenOutlineToEdges(gpa, &outline, ox_f, oy_f, &edges);
        if (edges.items.len == 0) {
            return renderTofuGlyph(gpa, clamped_px, advance);
        }

        const pixels = try rasterizeEdges(gpa, edges.items, width, height);
        return .{
            .pixels = pixels,
            .width = width,
            .height = height,
            .bearing_x = @intCast(ix0),
            .bearing_y = @intCast(iy1),
            .advance_px = advance,
        };
    }

    fn whitespaceAdvancePx(self: *const FontFace, codepoint: u21, gid: u16, clamped_px: u16) f32 {
        if (gid != 0) {
            const adv = self.glyphAdvancePx(gid, clamped_px);
            if (adv > 0.0) return adv;
        }
        if (codepoint == '\t') {
            const space_gid = self.lookupGlyphId(' ');
            const space_adv = if (space_gid != 0)
                self.glyphAdvancePx(space_gid, clamped_px)
            else
                @as(f32, @floatFromInt(clamped_px)) * 0.3;
            return space_adv * 4.0;
        }
        return @as(f32, @floatFromInt(clamped_px)) * 0.3;
    }

    fn loadGlyphOutline(
        self: *const FontFace,
        gpa: std.mem.Allocator,
        glyph_id: u16,
        outline: *Outline,
        depth: u8,
    ) Error!void {
        if (glyph_id >= self.num_glyphs) return error.InvalidGlyphId;

        const off0, const off1 = try self.glyphByteRange(glyph_id);
        if (off0 == off1) return; // Empty glyph (no contours).

        const glyph_data = self.glyf[off0..off1];
        if (glyph_data.len < 10) return error.InvalidGlyphData;

        const num_contours = try readI16(glyph_data, 0);
        if (num_contours == 0) return;

        if (num_contours > 0) {
            try parseSimpleGlyph(gpa, glyph_data, @intCast(num_contours), outline);
        } else {
            if (depth >= max_compound_depth) return error.CompoundGlyphTooDeep;
            try self.parseCompoundGlyph(gpa, glyph_data, outline, depth);
        }
    }

    fn glyphByteRange(self: *const FontFace, glyph_id: u16) Error!struct { usize, usize } {
        const idx: usize = glyph_id;
        const off0: usize = if (self.index_to_loc_format == 0)
            @as(usize, try readU16(self.loca, idx * 2)) * 2
        else
            try readU32(self.loca, idx * 4);
        const off1: usize = if (self.index_to_loc_format == 0)
            @as(usize, try readU16(self.loca, (idx + 1) * 2)) * 2
        else
            try readU32(self.loca, (idx + 1) * 4);

        if (off1 < off0 or off1 > self.glyf.len) return error.InvalidGlyphOffset;
        return .{ off0, off1 };
    }

    fn parseCompoundGlyph(
        self: *const FontFace,
        gpa: std.mem.Allocator,
        glyph_data: []const u8,
        outline: *Outline,
        depth: u8,
    ) Error!void {
        const flag_arg_1_2_words: u16 = 0x0001;
        const flag_args_are_xy: u16 = 0x0002;
        const flag_we_have_scale: u16 = 0x0008;
        const flag_more_components: u16 = 0x0020;
        const flag_we_have_xy_scale: u16 = 0x0040;
        const flag_we_have_two_by_two: u16 = 0x0080;
        const flag_scaled_offset: u16 = 0x0800;
        const flag_unscaled_offset: u16 = 0x1000;

        const parent_base_pts = outline.points.items.len;
        var cursor: usize = 10;

        for (0..max_compound_components) |_| {
            const flags = try readU16(glyph_data, cursor);
            cursor += 2;
            const comp_gid = try readU16(glyph_data, cursor);
            cursor += 2;
            if (comp_gid >= self.num_glyphs) return error.InvalidGlyphId;

            var arg1_signed: i32 = 0;
            var arg2_signed: i32 = 0;
            var arg1_idx: usize = 0;
            var arg2_idx: usize = 0;

            if ((flags & flag_arg_1_2_words) != 0) {
                if ((flags & flag_args_are_xy) != 0) {
                    arg1_signed = try readI16(glyph_data, cursor);
                    arg2_signed = try readI16(glyph_data, cursor + 2);
                } else {
                    arg1_idx = try readU16(glyph_data, cursor);
                    arg2_idx = try readU16(glyph_data, cursor + 2);
                }
                cursor += 4;
            } else {
                if ((flags & flag_args_are_xy) != 0) {
                    arg1_signed = @as(i8, @bitCast(try readU8(glyph_data, cursor)));
                    arg2_signed = @as(i8, @bitCast(try readU8(glyph_data, cursor + 1)));
                } else {
                    arg1_idx = try readU8(glyph_data, cursor);
                    arg2_idx = try readU8(glyph_data, cursor + 1);
                }
                cursor += 2;
            }

            var a: f32 = 1.0;
            var b: f32 = 0.0;
            var c: f32 = 0.0;
            var d: f32 = 1.0;

            if ((flags & flag_we_have_scale) != 0) {
                a = f2Dot14ToF32(try readI16(glyph_data, cursor));
                d = a;
                cursor += 2;
            } else if ((flags & flag_we_have_xy_scale) != 0) {
                a = f2Dot14ToF32(try readI16(glyph_data, cursor));
                d = f2Dot14ToF32(try readI16(glyph_data, cursor + 2));
                cursor += 4;
            } else if ((flags & flag_we_have_two_by_two) != 0) {
                a = f2Dot14ToF32(try readI16(glyph_data, cursor));
                b = f2Dot14ToF32(try readI16(glyph_data, cursor + 2));
                c = f2Dot14ToF32(try readI16(glyph_data, cursor + 4));
                d = f2Dot14ToF32(try readI16(glyph_data, cursor + 6));
                cursor += 8;
            }

            const child_start = outline.points.items.len;
            try self.loadGlyphOutline(gpa, comp_gid, outline, depth + 1);
            const child_pts = outline.points.items[child_start..];

            var tx: f32 = 0.0;
            var ty: f32 = 0.0;

            for (child_pts) |*pt| {
                const px = pt.x;
                const py = pt.y;
                pt.x = a * px + c * py;
                pt.y = b * px + d * py;
            }

            if ((flags & flag_args_are_xy) != 0) {
                tx = @floatFromInt(arg1_signed);
                ty = @floatFromInt(arg2_signed);
                if ((flags & flag_scaled_offset) != 0 and (flags & flag_unscaled_offset) == 0) {
                    const m = @sqrt(a * a + b * b);
                    const n = @sqrt(c * c + d * d);
                    tx *= m;
                    ty *= n;
                }
            } else {
                const p_idx = parent_base_pts + arg1_idx;
                if (p_idx < child_start and arg2_idx < child_pts.len) {
                    const target = outline.points.items[p_idx];
                    const src = child_pts[arg2_idx];
                    tx = target.x - src.x;
                    ty = target.y - src.y;
                }
            }

            if (tx != 0.0 or ty != 0.0) {
                for (child_pts) |*pt| {
                    pt.x += tx;
                    pt.y += ty;
                }
            }

            if ((flags & flag_more_components) == 0) break;
        }
    }
};

fn selectBestCmap(cmap: []const u8) Error!CmapSelection {
    if (cmap.len < 4) return error.InvalidFontTable;
    const num_subtables = try readU16(cmap, 2);
    if (cmap.len < 4 + @as(usize, num_subtables) * 8) return error.InvalidFontTable;

    var best_rank: u8 = 0;
    var best_sel: ?CmapSelection = null;

    for (0..num_subtables) |i| {
        const rec_off = 4 + i * 8;
        const platform_id = try readU16(cmap, rec_off);
        const encoding_id = try readU16(cmap, rec_off + 2);
        const subtable_off: usize = try readU32(cmap, rec_off + 4);

        if (subtable_off >= cmap.len or cmap.len - subtable_off < 2) continue;
        const subtable = cmap[subtable_off..];
        const format = try readU16(subtable, 0);

        const rank: u8 = blk: {
            if (format == 12 and platform_id == 3 and encoding_id == 10) break :blk 4;
            if (format == 12 and platform_id == 0) break :blk 3;
            if (format == 4 and platform_id == 3 and encoding_id == 1) break :blk 2;
            if (format == 4 and platform_id == 0 and (encoding_id == 3 or encoding_id == 4)) break :blk 1;
            break :blk 0;
        };
        if (rank == 0 or rank <= best_rank) continue;

        if (format == 12) {
            if (subtable.len < 16) continue;
            const num_groups = try readU32(subtable, 12);
            if (@as(u64, num_groups) * 12 > subtable.len - 16) continue;
            best_rank = rank;
            best_sel = .{
                .format = .format12,
                .subtable = subtable,
                .num_groups = num_groups,
            };
        } else if (format == 4) {
            if (subtable.len < 16) continue;
            const seg_count_x2 = try readU16(subtable, 6);
            if (seg_count_x2 < 2 or (seg_count_x2 & 1) != 0) continue;
            if (@as(usize, seg_count_x2) * 4 > subtable.len - 16) continue;
            best_rank = rank;
            best_sel = .{
                .format = .format4,
                .subtable = subtable,
                .seg_count_x2 = seg_count_x2,
            };
        }
    }

    return best_sel orelse error.UnsupportedCmap;
}

fn parseSimpleGlyph(
    gpa: std.mem.Allocator,
    glyph_data: []const u8,
    n_contours: usize,
    outline: *Outline,
) Error!void {
    const end_pts_bytes = n_contours * 2;
    if (glyph_data.len < 10 + end_pts_bytes + 2) return error.InvalidGlyphData;

    const base_point_idx = outline.points.items.len;
    var prev_end: i32 = -1;
    var total_points: usize = 0;

    try outline.contour_ends.ensureUnusedCapacity(gpa, n_contours);
    for (0..n_contours) |c| {
        const end_pt = try readU16(glyph_data, 10 + c * 2);
        if (@as(i32, end_pt) < prev_end) return error.InvalidGlyphData;
        prev_end = end_pt;
        total_points = @as(usize, end_pt) + 1;
        outline.contour_ends.appendAssumeCapacity(base_point_idx + end_pt);
    }

    if (outline.points.items.len + total_points > max_outline_points) {
        return error.InvalidGlyphData;
    }

    const instr_len = try readU16(glyph_data, 10 + end_pts_bytes);
    var cursor = 10 + end_pts_bytes + 2 + @as(usize, instr_len);
    if (cursor > glyph_data.len) return error.InvalidGlyphData;

    var flags_buf: std.ArrayList(u8) = .empty;
    defer flags_buf.deinit(gpa);
    try flags_buf.ensureTotalCapacity(gpa, total_points);

    while (flags_buf.items.len < total_points) {
        const flag = try readU8(glyph_data, cursor);
        cursor += 1;
        flags_buf.appendAssumeCapacity(flag);
        if ((flag & 0x08) != 0) {
            const repeat_count = try readU8(glyph_data, cursor);
            cursor += 1;
            if (flags_buf.items.len + repeat_count > total_points) {
                return error.InvalidGlyphData;
            }
            for (0..repeat_count) |_| {
                flags_buf.appendAssumeCapacity(flag);
            }
        }
    }

    try outline.points.ensureUnusedCapacity(gpa, total_points);
    var x: i32 = 0;
    for (flags_buf.items) |flag| {
        var dx: i32 = 0;
        if ((flag & 0x02) != 0) {
            const u = try readU8(glyph_data, cursor);
            cursor += 1;
            dx = if ((flag & 0x10) != 0) @as(i32, u) else -@as(i32, u);
        } else if ((flag & 0x10) == 0) {
            dx = try readI16(glyph_data, cursor);
            cursor += 2;
        }
        x +%= dx;
        outline.points.appendAssumeCapacity(.{
            .x = @floatFromInt(x),
            .y = 0.0,
            .on_curve = (flag & 0x01) != 0,
        });
    }

    var y: i32 = 0;
    for (flags_buf.items, 0..) |flag, i| {
        var dy: i32 = 0;
        if ((flag & 0x04) != 0) {
            const u = try readU8(glyph_data, cursor);
            cursor += 1;
            dy = if ((flag & 0x20) != 0) @as(i32, u) else -@as(i32, u);
        } else if ((flag & 0x20) == 0) {
            dy = try readI16(glyph_data, cursor);
            cursor += 2;
        }
        y +%= dy;
        outline.points.items[base_point_idx + i].y = @floatFromInt(y);
    }
}

fn flattenOutlineToEdges(
    gpa: std.mem.Allocator,
    outline: *const Outline,
    ox: f32,
    oy: f32,
    edges: *std.ArrayList(Edge),
) Error!void {
    var contour_start: usize = 0;
    for (outline.contour_ends.items) |contour_end| {
        if (contour_end < contour_start or contour_end >= outline.points.items.len) {
            return error.InvalidGlyphData;
        }
        const pts = outline.points.items[contour_start .. contour_end + 1];
        contour_start = contour_end + 1;
        if (pts.len < 2) continue;

        try flattenContour(gpa, pts, ox, oy, edges);
    }
}

fn toBitmapSpace(pt: Point, ox: f32, oy: f32) [2]f32 {
    return .{ pt.x - ox, oy - pt.y };
}

fn flattenContour(
    gpa: std.mem.Allocator,
    pts: []const Point,
    ox: f32,
    oy: f32,
    edges: *std.ArrayList(Edge),
) Error!void {
    const n = pts.len;
    const first_on = pts[0].on_curve;
    const last_on = pts[n - 1].on_curve;

    var start_pos: [2]f32 = undefined;
    var iter_start: usize = 0;
    var iter_end: usize = n;

    if (first_on) {
        start_pos = toBitmapSpace(pts[0], ox, oy);
        iter_start = 1;
        iter_end = n;
    } else if (last_on) {
        start_pos = toBitmapSpace(pts[n - 1], ox, oy);
        iter_start = 0;
        iter_end = n - 1;
    } else {
        const p_last = toBitmapSpace(pts[n - 1], ox, oy);
        const p_first = toBitmapSpace(pts[0], ox, oy);
        start_pos = .{ 0.5 * (p_last[0] + p_first[0]), 0.5 * (p_last[1] + p_first[1]) };
        iter_start = 0;
        iter_end = n;
    }

    var cur = start_pos;
    var has_ctrl = false;
    var ctrl: [2]f32 = .{ 0.0, 0.0 };

    for (iter_start..iter_end) |i| {
        const p = toBitmapSpace(pts[i], ox, oy);
        if (pts[i].on_curve) {
            if (has_ctrl) {
                try flattenQuadBezier(gpa, cur, ctrl, p, 0, edges);
                has_ctrl = false;
            } else {
                try appendEdge(gpa, cur, p, edges);
            }
            cur = p;
        } else {
            if (has_ctrl) {
                const mid = [2]f32{ 0.5 * (ctrl[0] + p[0]), 0.5 * (ctrl[1] + p[1]) };
                try flattenQuadBezier(gpa, cur, ctrl, mid, 0, edges);
                cur = mid;
                ctrl = p;
            } else {
                ctrl = p;
                has_ctrl = true;
            }
        }
    }

    if (has_ctrl) {
        try flattenQuadBezier(gpa, cur, ctrl, start_pos, 0, edges);
    } else if (cur[0] != start_pos[0] or cur[1] != start_pos[1]) {
        try appendEdge(gpa, cur, start_pos, edges);
    }
}

fn flattenQuadBezier(
    gpa: std.mem.Allocator,
    p0: [2]f32,
    p1: [2]f32,
    p2: [2]f32,
    depth: u8,
    edges: *std.ArrayList(Edge),
) Error!void {
    const dx = 0.5 * p1[0] - 0.25 * (p0[0] + p2[0]);
    const dy = 0.5 * p1[1] - 0.25 * (p0[1] + p2[1]);
    if (depth >= max_bezier_depth or (dx * dx + dy * dy) <= bezier_flatness_tol_sq) {
        try appendEdge(gpa, p0, p2, edges);
        return;
    }

    const q0 = [2]f32{ 0.5 * (p0[0] + p1[0]), 0.5 * (p0[1] + p1[1]) };
    const q1 = [2]f32{ 0.5 * (p1[0] + p2[0]), 0.5 * (p1[1] + p2[1]) };
    const r = [2]f32{ 0.5 * (q0[0] + q1[0]), 0.5 * (q0[1] + q1[1]) };

    try flattenQuadBezier(gpa, p0, q0, r, depth + 1, edges);
    try flattenQuadBezier(gpa, r, q1, p2, depth + 1, edges);
}

fn appendEdge(
    gpa: std.mem.Allocator,
    p0: [2]f32,
    p1: [2]f32,
    edges: *std.ArrayList(Edge),
) Error!void {
    if (p0[1] == p1[1]) return;
    try edges.append(gpa, .{
        .x0 = p0[0],
        .y0 = p0[1],
        .x1 = p1[0],
        .y1 = p1[1],
    });
}

fn rasterizeEdges(
    gpa: std.mem.Allocator,
    edges: []const Edge,
    width: u16,
    height: u16,
) Error![]u8 {
    const w: usize = width;
    const h: usize = height;
    const pixels = try gpa.alloc(u8, w * h);
    errdefer gpa.free(pixels);

    var row_cov_buf: [max_bitmap_dim]f32 = undefined;
    const row_cov = row_cov_buf[0..w];

    var crossings: std.ArrayList(Crossing) = .empty;
    defer crossings.deinit(gpa);

    const width_f: f32 = @floatFromInt(width);
    const inv_subrows: f32 = 1.0 / @as(f32, @floatFromInt(subpixel_rows));

    for (0..h) |py| {
        @memset(row_cov, 0.0);
        const py_f: f32 = @floatFromInt(py);

        for (0..subpixel_rows) |sy| {
            const y_sample = py_f + (@as(f32, @floatFromInt(sy)) + 0.5) * inv_subrows;
            crossings.clearRetainingCapacity();

            for (edges) |e| {
                const ymin = @min(e.y0, e.y1);
                const ymax = @max(e.y0, e.y1);
                if (y_sample >= ymin and y_sample < ymax) {
                    const t = (y_sample - e.y0) / (e.y1 - e.y0);
                    const x_cross = e.x0 + t * (e.x1 - e.x0);
                    const dir: i32 = if (e.y0 < e.y1) 1 else -1;
                    try crossings.append(gpa, .{ .x = x_cross, .dir = dir });
                }
            }

            if (crossings.items.len == 0) continue;

            std.sort.pdq(Crossing, crossings.items, {}, struct {
                fn lessThan(_: void, a: Crossing, b: Crossing) bool {
                    return a.x < b.x;
                }
            }.lessThan);

            var winding: i32 = 0;
            var span_start: f32 = 0.0;
            for (crossings.items) |c| {
                if (winding != 0) {
                    const x_a = std.math.clamp(span_start, 0.0, width_f);
                    const x_b = std.math.clamp(c.x, 0.0, width_f);
                    if (x_b > x_a) {
                        const p_start: usize = @intFromFloat(@floor(x_a));
                        const p_end: usize = @min(w, @as(usize, @intFromFloat(@ceil(x_b))));
                        for (p_start..p_end) |px| {
                            const px_f: f32 = @floatFromInt(px);
                            const cov = @min(x_b, px_f + 1.0) - @max(x_a, px_f);
                            if (cov > 0.0) {
                                row_cov[px] += cov * inv_subrows;
                            }
                        }
                    }
                }
                winding += c.dir;
                span_start = c.x;
            }
        }

        const row_out = pixels[py * w ..][0..w];
        for (0..w) |px| {
            const clamped = std.math.clamp(row_cov[px], 0.0, 1.0);
            row_out[px] = @intFromFloat(@round(clamped * 255.0));
        }
    }

    return pixels;
}

fn renderTofuGlyph(
    gpa: std.mem.Allocator,
    px_size: u16,
    advance_hint: f32,
) Error!RasterizedGlyph {
    const w: u16 = @max(6, (px_size * 6 + 5) / 10);
    const h: u16 = @max(8, (px_size * 75 + 50) / 100);
    const stroke: u16 = @max(1, px_size / 10);
    const bearing_x: i16 = @intCast(@max(1, px_size / 12));
    const bearing_y: i16 = @intCast(h);

    const pixels = try gpa.alloc(u8, @as(usize, w) * @as(usize, h));
    for (0..h) |y| {
        for (0..w) |x| {
            const is_border = (x < stroke) or (x >= w - stroke) or (y < stroke) or (y >= h - stroke);
            pixels[y * w + x] = if (is_border) 255 else 0;
        }
    }

    const fallback_adv: f32 = @floatFromInt(w + @as(u16, @intCast(bearing_x)) * 2);
    const advance_px = if (advance_hint > 0.0) advance_hint else fallback_adv;

    return .{
        .pixels = pixels,
        .width = w,
        .height = h,
        .bearing_x = bearing_x,
        .bearing_y = bearing_y,
        .advance_px = advance_px,
    };
}

fn isWhitespace(cp: u21) bool {
    return switch (cp) {
        ' ', '\t', '\n', '\r', 0x000B, 0x000C, 0x00A0, 0x3000, 0x2000...0x200B, 0x202F, 0x205F => true,
        else => false,
    };
}

fn f2Dot14ToF32(v: i16) f32 {
    return @as(f32, @floatFromInt(v)) / 16384.0;
}

fn subslice(data: []const u8, offset: usize, len: usize) Error![]const u8 {
    if (offset > data.len or len > data.len - offset) return error.UnexpectedEndOfData;
    return data[offset .. offset + len];
}

fn readU8(data: []const u8, offset: usize) Error!u8 {
    if (offset >= data.len) return error.UnexpectedEndOfData;
    return data[offset];
}

fn readU16(data: []const u8, offset: usize) Error!u16 {
    if (offset > data.len or data.len - offset < 2) return error.UnexpectedEndOfData;
    return std.mem.readInt(u16, data[offset..][0..2], .big);
}

fn readI16(data: []const u8, offset: usize) Error!i16 {
    if (offset > data.len or data.len - offset < 2) return error.UnexpectedEndOfData;
    return std.mem.readInt(i16, data[offset..][0..2], .big);
}

fn readU32(data: []const u8, offset: usize) Error!u32 {
    if (offset > data.len or data.len - offset < 4) return error.UnexpectedEndOfData;
    return std.mem.readInt(u32, data[offset..][0..4], .big);
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

const TestFontBuilder = struct {
    fn writeU16(buf: *std.ArrayList(u8), gpa: std.mem.Allocator, v: u16) !void {
        var bytes: [2]u8 = undefined;
        std.mem.writeInt(u16, &bytes, v, .big);
        try buf.appendSlice(gpa, &bytes);
    }

    fn writeI16(buf: *std.ArrayList(u8), gpa: std.mem.Allocator, v: i16) !void {
        var bytes: [2]u8 = undefined;
        std.mem.writeInt(i16, &bytes, v, .big);
        try buf.appendSlice(gpa, &bytes);
    }

    fn writeU32(buf: *std.ArrayList(u8), gpa: std.mem.Allocator, v: u32) !void {
        var bytes: [4]u8 = undefined;
        std.mem.writeInt(u32, &bytes, v, .big);
        try buf.appendSlice(gpa, &bytes);
    }

    fn buildSyntheticTtf(gpa: std.mem.Allocator) ![]u8 {
        // 4 glyphs:
        // 0: empty .notdef
        // 1: ' ' (empty outline, advance 300)
        // 2: 'A' (simple square 100..900 x 0..800, advance 1000)
        // 3: 'B' (compound referencing glyph 2 shifted x+50, scaled 0.5x0.5, advance 600)
        // 4: 'O' (all off-curve diamond/circle wrap-around test, advance 1000)
        var head: std.ArrayList(u8) = .empty;
        defer head.deinit(gpa);
        try head.appendNTimes(gpa, 0, 54);
        std.mem.writeInt(u16, head.items[18..20], 1000, .big); // unitsPerEm
        std.mem.writeInt(i16, head.items[50..52], 1, .big); // indexToLocFormat = 1 (32-bit)

        var hhea: std.ArrayList(u8) = .empty;
        defer hhea.deinit(gpa);
        try hhea.appendNTimes(gpa, 0, 36);
        std.mem.writeInt(i16, hhea.items[4..6], 800, .big); // ascent
        std.mem.writeInt(i16, hhea.items[6..8], -200, .big); // descent
        std.mem.writeInt(i16, hhea.items[8..10], 100, .big); // lineGap
        std.mem.writeInt(u16, hhea.items[34..36], 5, .big); // numberOfHMetrics

        var maxp: std.ArrayList(u8) = .empty;
        defer maxp.deinit(gpa);
        try maxp.appendNTimes(gpa, 0, 6);
        std.mem.writeInt(u16, maxp.items[4..6], 5, .big); // numGlyphs

        var hmtx: std.ArrayList(u8) = .empty;
        defer hmtx.deinit(gpa);
        const advances = [_]u16{ 500, 300, 1000, 600, 1000 };
        for (advances) |adv| {
            try writeU16(&hmtx, gpa, adv);
            try writeI16(&hmtx, gpa, 0);
        }

        // Build glyf & loca
        var glyf: std.ArrayList(u8) = .empty;
        defer glyf.deinit(gpa);
        var loca: std.ArrayList(u8) = .empty;
        defer loca.deinit(gpa);

        // Glyph 0 (.notdef): empty
        try writeU32(&loca, gpa, @intCast(glyf.items.len));
        // Glyph 1 (' '): empty
        try writeU32(&loca, gpa, @intCast(glyf.items.len));

        // Glyph 2 ('A'): simple 4-point counterclockwise square (100,0)->(900,0)->(900,800)->(100,800)
        try writeU32(&loca, gpa, @intCast(glyf.items.len));
        try writeI16(&glyf, gpa, 1); // numberOfContours
        try writeI16(&glyf, gpa, 100);
        try writeI16(&glyf, gpa, 0);
        try writeI16(&glyf, gpa, 900);
        try writeI16(&glyf, gpa, 800);
        try writeU16(&glyf, gpa, 3); // endPtsOfContours[0]
        try writeU16(&glyf, gpa, 0); // instructionLength
        // Flags: all on-curve (0x01)
        try glyf.appendSlice(gpa, &.{ 0x01, 0x01, 0x01, 0x01 });
        // X deltas: +100, +800, 0, -800
        try writeI16(&glyf, gpa, 100);
        try writeI16(&glyf, gpa, 800);
        try writeI16(&glyf, gpa, 0);
        try writeI16(&glyf, gpa, -800);
        // Y deltas: 0, 0, +800, 0
        try writeI16(&glyf, gpa, 0);
        try writeI16(&glyf, gpa, 0);
        try writeI16(&glyf, gpa, 800);
        try writeI16(&glyf, gpa, 0);

        // Glyph 3 ('B'): compound glyph referencing glyph 2 with ARGS_ARE_XY_VALUES | WE_HAVE_A_SCALE
        try writeU32(&loca, gpa, @intCast(glyf.items.len));
        try writeI16(&glyf, gpa, -1);
        try writeI16(&glyf, gpa, 50);
        try writeI16(&glyf, gpa, 0);
        try writeI16(&glyf, gpa, 500);
        try writeI16(&glyf, gpa, 400);
        try writeU16(&glyf, gpa, 0x0001 | 0x0002 | 0x0008); // ARG_1_AND_2_ARE_WORDS | ARGS_ARE_XY_VALUES | WE_HAVE_A_SCALE
        try writeU16(&glyf, gpa, 2); // component glyph 2
        try writeI16(&glyf, gpa, 50); // dx
        try writeI16(&glyf, gpa, 50); // dy
        try writeI16(&glyf, gpa, 8192); // scale 0.5 in F2Dot14

        // Glyph 4 ('O'): all-off-curve 4-point rounded shape (tests wrap-around implied midpoints)
        try writeU32(&loca, gpa, @intCast(glyf.items.len));
        try writeI16(&glyf, gpa, 1);
        try writeI16(&glyf, gpa, 100);
        try writeI16(&glyf, gpa, 0);
        try writeI16(&glyf, gpa, 900);
        try writeI16(&glyf, gpa, 800);
        try writeU16(&glyf, gpa, 3);
        try writeU16(&glyf, gpa, 0);
        // All off-curve (0x00)
        try glyf.appendSlice(gpa, &.{ 0x00, 0x00, 0x00, 0x00 });
        // Points: (100,0), (900,0), (900,800), (100,800)
        try writeI16(&glyf, gpa, 100);
        try writeI16(&glyf, gpa, 800);
        try writeI16(&glyf, gpa, 0);
        try writeI16(&glyf, gpa, -800);
        try writeI16(&glyf, gpa, 0);
        try writeI16(&glyf, gpa, 0);
        try writeI16(&glyf, gpa, 800);
        try writeI16(&glyf, gpa, 0);

        try writeU32(&loca, gpa, @intCast(glyf.items.len));

        // cmap: Format 4 mapping ' ', 'A', 'B', 'O'
        var cmap: std.ArrayList(u8) = .empty;
        defer cmap.deinit(gpa);
        try writeU16(&cmap, gpa, 0); // version
        try writeU16(&cmap, gpa, 1); // numTables
        try writeU16(&cmap, gpa, 3); // platformID = 3
        try writeU16(&cmap, gpa, 1); // encodingID = 1
        try writeU32(&cmap, gpa, 12); // subtable offset

        // Format 4 subtable: 5 segments: ' ' (32->1), 'A'..'B' (65..66->2..3), 'O' (79->4), 0xFFFF
        const seg_count: u16 = 4;
        const seg_count_x2 = seg_count * 2;
        try writeU16(&cmap, gpa, 4); // format
        try writeU16(&cmap, gpa, 16 + seg_count_x2 * 4); // length
        try writeU16(&cmap, gpa, 0); // language
        try writeU16(&cmap, gpa, seg_count_x2);
        try writeU16(&cmap, gpa, 8);
        try writeU16(&cmap, gpa, 2);
        try writeU16(&cmap, gpa, 0);
        // endCode
        try writeU16(&cmap, gpa, ' ');
        try writeU16(&cmap, gpa, 'B');
        try writeU16(&cmap, gpa, 'O');
        try writeU16(&cmap, gpa, 0xFFFF);
        try writeU16(&cmap, gpa, 0); // reservedPad
        // startCode
        try writeU16(&cmap, gpa, ' ');
        try writeU16(&cmap, gpa, 'A');
        try writeU16(&cmap, gpa, 'O');
        try writeU16(&cmap, gpa, 0xFFFF);
        // idDelta: gid = cp + delta
        try writeI16(&cmap, gpa, 1 - @as(i16, ' '));
        try writeI16(&cmap, gpa, 2 - @as(i16, 'A'));
        try writeI16(&cmap, gpa, 4 - @as(i16, 'O'));
        try writeI16(&cmap, gpa, 1);
        // idRangeOffset
        for (0..seg_count) |_| {
            try writeU16(&cmap, gpa, 0);
        }

        const TableEntry = struct { tag: [4]u8, data: []const u8 };
        const tables = [_]TableEntry{
            .{ .tag = "cmap".*, .data = cmap.items },
            .{ .tag = "glyf".*, .data = glyf.items },
            .{ .tag = "head".*, .data = head.items },
            .{ .tag = "hhea".*, .data = hhea.items },
            .{ .tag = "hmtx".*, .data = hmtx.items },
            .{ .tag = "loca".*, .data = loca.items },
            .{ .tag = "maxp".*, .data = maxp.items },
        };

        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        try writeU32(&out, gpa, 0x00010000);
        try writeU16(&out, gpa, tables.len);
        try writeU16(&out, gpa, 64);
        try writeU16(&out, gpa, 2);
        try writeU16(&out, gpa, 48);

        var data_offset: usize = 12 + tables.len * 16;
        for (tables) |t| {
            try out.appendSlice(gpa, &t.tag);
            try writeU32(&out, gpa, 0); // checksum
            try writeU32(&out, gpa, @intCast(data_offset));
            try writeU32(&out, gpa, @intCast(t.data.len));
            data_offset += t.data.len;
        }
        for (tables) |t| {
            try out.appendSlice(gpa, t.data);
        }
        return out.toOwnedSlice(gpa);
    }
};

test "FontFace synthetic simple, compound, wrap-around curve, tofu, and whitespace" {
    const gpa = std.testing.allocator;
    const ttf = try TestFontBuilder.buildSyntheticTtf(gpa);
    defer gpa.free(ttf);

    const face = try FontFace.init(ttf);
    try std.testing.expectEqual(@as(u16, 1000), face.units_per_em);
    try std.testing.expectEqual(@as(u16, 5), face.num_glyphs);
    try std.testing.expectEqual(@as(u16, 2), face.lookupGlyphId('A'));
    try std.testing.expectEqual(@as(u16, 3), face.lookupGlyphId('B'));
    try std.testing.expectEqual(@as(u16, 4), face.lookupGlyphId('O'));
    try std.testing.expectEqual(@as(u16, 0), face.lookupGlyphId('Z'));

    const lm = face.lineMetricsPx(20);
    try std.testing.expectApproxEqAbs(@as(f32, 16.0), lm.ascent, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, -4.0), lm.descent, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 22.0), lm.line_height, 0.01);

    // Simple glyph 'A'
    const g_a = try face.rasterizeCodepoint(gpa, 'A', 20);
    defer gpa.free(g_a.pixels);
    try std.testing.expect(g_a.width > 0 and g_a.height > 0);
    try std.testing.expectApproxEqAbs(@as(f32, 20.0), g_a.advance_px, 0.01);
    var sum_a: usize = 0;
    for (g_a.pixels) |p| sum_a += p;
    try std.testing.expect(sum_a > 0);

    // Compound glyph 'B'
    const g_b = try face.rasterizeCodepoint(gpa, 'B', 20);
    defer gpa.free(g_b.pixels);
    try std.testing.expect(g_b.width > 0 and g_b.height > 0);
    try std.testing.expectApproxEqAbs(@as(f32, 12.0), g_b.advance_px, 0.01);
    var sum_b: usize = 0;
    for (g_b.pixels) |p| sum_b += p;
    try std.testing.expect(sum_b > 0);

    // All-off-curve wrap-around glyph 'O'
    const g_o = try face.rasterizeCodepoint(gpa, 'O', 20);
    defer gpa.free(g_o.pixels);
    try std.testing.expect(g_o.width > 0 and g_o.height > 0);
    var sum_o: usize = 0;
    for (g_o.pixels) |p| sum_o += p;
    try std.testing.expect(sum_o > 0);

    // Whitespace ' ' and '\t'
    const g_sp = try face.rasterizeCodepoint(gpa, ' ', 20);
    defer gpa.free(g_sp.pixels);
    try std.testing.expectEqual(@as(u16, 0), g_sp.width);
    try std.testing.expectEqual(@as(u16, 0), g_sp.height);
    try std.testing.expectApproxEqAbs(@as(f32, 6.0), g_sp.advance_px, 0.01);

    const g_tab = try face.rasterizeCodepoint(gpa, '\t', 20);
    defer gpa.free(g_tab.pixels);
    try std.testing.expectEqual(@as(u16, 0), g_tab.width);
    try std.testing.expectEqual(@as(u16, 0), g_tab.height);
    try std.testing.expectApproxEqAbs(@as(f32, 24.0), g_tab.advance_px, 0.01);

    // Missing glyph -> hollow tofu fallback
    const g_tofu = try face.rasterizeCodepoint(gpa, 0x2603, 20);
    defer gpa.free(g_tofu.pixels);
    try std.testing.expect(g_tofu.width >= 6 and g_tofu.height >= 8);
    // Border has 255, center is hollow (0).
    try std.testing.expectEqual(@as(u8, 255), g_tofu.pixels[0]);
    const center = g_tofu.pixels[(g_tofu.height / 2) * g_tofu.width + (g_tofu.width / 2)];
    try std.testing.expectEqual(@as(u8, 0), center);
}

test "023 FR-013: the break and join marks take no width and draw nothing" {
    const gpa = std.testing.allocator;
    const ttf = try TestFontBuilder.buildSyntheticTtf(gpa);
    defer gpa.free(ttf);
    const face = try FontFace.init(ttf);
    for ([_]u21{ 0x200B, 0x2060 }) |cp| {
        const g = try face.rasterizeCodepoint(gpa, cp, 20);
        defer gpa.free(g.pixels);
        try std.testing.expectEqual(@as(u16, 0), g.width);
        try std.testing.expectEqual(@as(u16, 0), g.height);
        try std.testing.expectEqual(@as(f32, 0.0), g.advance_px);
    }
}

test "max_px_size is 96: a 72px glyph (18px x 4.0) is not clamped" {
    try std.testing.expectEqual(@as(u16, 96), max_px_size);
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    const face = try FontFace.init(mf.data);
    const g64 = try face.rasterizeCodepoint(gpa, 'W', 64);
    defer gpa.free(g64.pixels);
    const g72 = try face.rasterizeCodepoint(gpa, 'W', 72);
    defer gpa.free(g72.pixels);
    try std.testing.expect(g72.height > g64.height);
    try std.testing.expect(g72.advance_px > g64.advance_px);
}

test "FontFace rejects invalid sfnt bytes" {
    try std.testing.expectError(error.UnexpectedEndOfData, FontFace.init(""));
    try std.testing.expectError(error.InvalidFontFormat, FontFace.init("OTTO\x00\x00\x00\x00\x00\x00\x00\x00"));
}

test "FontFace loads GenInterfaceJP-Medium.ttf and rasterizes Japanese glyphs" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const file = try std.Io.Dir.cwd().openFile(io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf", .{});
    defer file.close(io);
    const st = try file.stat(io);
    const ttf_bytes = try gpa.alloc(u8, @intCast(st.size));
    defer gpa.free(ttf_bytes);
    const n_read = try file.readPositionalAll(io, ttf_bytes, 0);
    try std.testing.expectEqual(ttf_bytes.len, n_read);

    const face = try FontFace.init(ttf_bytes);
    try std.testing.expect(face.units_per_em > 0);
    try std.testing.expect(face.num_glyphs > 1000);

    const test_cps = [_]u21{ 'A', '0', 'フ', 'ァ', '開', '断', '再', '動' };
    for (test_cps) |cp| {
        const gid = face.lookupGlyphId(cp);
        try std.testing.expect(gid != 0);
        const g = try face.rasterizeCodepoint(gpa, cp, 18);
        defer gpa.free(g.pixels);
        try std.testing.expect(g.width > 0 and g.height > 0);
        var sum: usize = 0;
        for (g.pixels) |p| sum += p;
        try std.testing.expect(sum > 0);
    }
}

fn fuzzTtfFn(_: void, smith: *std.testing.Smith) !void {
    var buf: [4096]u8 = undefined;
    const len = smith.slice(&buf);
    const data = buf[0..len];
    const face = FontFace.init(data) catch return;
    _ = face.lineMetricsPx(16);
    const gid = face.lookupGlyphId('A');
    _ = face.glyphAdvancePx(gid, 16);
    const g = face.rasterizeCodepoint(std.testing.allocator, 'A', 16) catch return;
    std.testing.allocator.free(g.pixels);
}

test "fuzz ttf parser and rasterizer" {
    try std.testing.fuzz({}, fuzzTtfFn, .{});
}
