//! Option parsing, value parsing, and labels shared by the MCP tools and the CLI (moved from `src/mcp/server.zig` in refactor step G12; the dataset summaries moved on to `dataset_summary.zig` in step R5g).

const std = @import("std");
const MappedFile = @import("io").mmap_file.MappedFile;
const soa = @import("data").soa_mesh;
const dataset_sequence = @import("mesh").dataset_sequence;
const layer_manager = @import("mesh").layer_manager;
const plane_slice = @import("mesh").plane_slice;
const vk_context = @import("render").vk_context;
const png_writer = @import("export").png_writer;
const svg_writer = @import("export").svg_writer;
const ffmpeg_locator = @import("export").ffmpeg_locator;
const video_exporter = @import("media").video_exporter;
const design_tokens = @import("base").design_tokens;
const vtk_legacy = @import("parse").vtk_legacy;
const vtu_xml = @import("parse").vtu_xml;

pub const ArgError = error{InvalidArgument};

pub fn getOptionalString(args: std.json.ObjectMap, key: []const u8) ArgError!?[]const u8 {
    const val = args.get(key) orelse return null;
    return switch (val) {
        .null => null,
        .string => |s| s,
        else => error.InvalidArgument,
    };
}

pub fn getOptionalBool(args: std.json.ObjectMap, key: []const u8) ArgError!?bool {
    const val = args.get(key) orelse return null;
    return switch (val) {
        .null => null,
        .bool => |b| b,
        else => error.InvalidArgument,
    };
}

pub fn getOptionalU32(args: std.json.ObjectMap, key: []const u8) ArgError!?u32 {
    const val = args.get(key) orelse return null;
    return switch (val) {
        .null => null,
        .integer => |i| std.math.cast(u32, i) orelse return error.InvalidArgument,
        else => error.InvalidArgument,
    };
}

/// Parses `auto|surface|wireframe|points` (case-insensitive).
/// `zvr_configure_layer` actions.
pub const LayerAction = enum { update, remove, set_active };

/// Layer named in a layer load error (`FR-015`). `name` is copied and cut at a
/// UTF-8 boundary so the message fits the 512-byte buffer of `writeToolError` /
/// `writeRenderFailure`.
pub const LayerLoadFailure = struct {
    const max_name_bytes = 256;

    layer_id: u32,
    err: anyerror,
    name_buf: [max_name_bytes]u8 = undefined,
    name_len: usize = 0,

    pub fn init(layer_id: u32, layer_name: []const u8, err: anyerror) LayerLoadFailure {
        var out: LayerLoadFailure = .{ .layer_id = layer_id, .err = err };
        var len = @min(layer_name.len, max_name_bytes);
        // Do not split a multi-byte UTF-8 sequence at the cut.
        if (len < layer_name.len) {
            while (len > 0 and (layer_name[len] & 0xC0) == 0x80) len -= 1;
        }
        @memcpy(out.name_buf[0..len], layer_name[0..len]);
        out.name_len = len;
        return out;
    }

    pub fn name(self: *const LayerLoadFailure) []const u8 {
        return self.name_buf[0..self.name_len];
    }
};

/// Parses the `zvr_configure_comparison` `layout` values `overlay` / `side-by-side`.
pub fn parseComparisonLayout(text: []const u8) ?layer_manager.ComparisonLayoutMode {
    if (std.ascii.eqlIgnoreCase(text, "overlay")) return .overlay;
    if (std.ascii.eqlIgnoreCase(text, "side-by-side")) return .side_by_side;
    return null;
}

pub fn comparisonLayoutLabel(mode: layer_manager.ComparisonLayoutMode) []const u8 {
    return switch (mode) {
        .overlay => "overlay",
        .side_by_side => "side-by-side",
    };
}

/// Parses the `zvr_configure_comparison` `color_scale` values `unified` / `per-layer`.
pub fn parseColorScale(text: []const u8) ?layer_manager.ColorScaleMode {
    if (std.ascii.eqlIgnoreCase(text, "unified")) return .global_unified;
    if (std.ascii.eqlIgnoreCase(text, "per-layer")) return .per_layer;
    return null;
}

pub fn colorScaleLabel(mode: layer_manager.ColorScaleMode) []const u8 {
    return switch (mode) {
        .global_unified => "unified",
        .per_layer => "per-layer",
    };
}

/// Parses `zvr_configure_comparison` `time_sync` values (`018` FR-001).
pub fn parseTimeSync(text: []const u8) ?layer_manager.TimeSyncMode {
    if (std.ascii.eqlIgnoreCase(text, "step") or std.ascii.eqlIgnoreCase(text, "step-index") or std.ascii.eqlIgnoreCase(text, "step_index")) return .step_index;
    if (std.ascii.eqlIgnoreCase(text, "time") or std.ascii.eqlIgnoreCase(text, "time-value") or std.ascii.eqlIgnoreCase(text, "time_value")) return .time_value;
    return null;
}

pub fn timeSyncLabel(mode: layer_manager.TimeSyncMode) []const u8 {
    return switch (mode) {
        .step_index => "step_index",
        .time_value => "time_value",
    };
}

/// Parses the `zvr_configure_layer` `color_mode` values `scalar` / `tint`.
pub fn parseLayerColorMode(text: []const u8) ?layer_manager.LayerColorMode {
    if (std.ascii.eqlIgnoreCase(text, "scalar")) return .scalar_colormap;
    if (std.ascii.eqlIgnoreCase(text, "tint")) return .solid_tint;
    return null;
}

pub fn layerColorModeLabel(mode: layer_manager.LayerColorMode) []const u8 {
    return switch (mode) {
        .scalar_colormap => "scalar",
        .solid_tint => "tint",
    };
}

/// `true` when a single layer still needs the layered export path: a Side-by-Side
/// layout, a translucent or tinted layer, or a non-zero offset (same rule as the GUI export).
pub fn hasCustomLayerComparison(lm: *const layer_manager.LayerManager) bool {
    if (lm.comparison.layout != .overlay) return true;
    for (lm.layers.items) |*layer| {
        const app = layer.appearance;
        if (app.isTranslucent() or app.color_mode != .scalar_colormap) return true;
        const off = app.sanitizedOffset();
        if (@abs(off[0]) > 1e-6 or @abs(off[1]) > 1e-6 or @abs(off[2]) > 1e-6) return true;
    }
    return false;
}

pub fn parseLayerAction(text: []const u8) ?LayerAction {
    if (std.ascii.eqlIgnoreCase(text, "update")) return .update;
    if (std.ascii.eqlIgnoreCase(text, "remove")) return .remove;
    if (std.ascii.eqlIgnoreCase(text, "set_active") or std.ascii.eqlIgnoreCase(text, "set-active")) return .set_active;
    return null;
}

/// `""` and `"none"` request the parser's default coloring.
pub fn isClearScalarSpec(text: []const u8) bool {
    return text.len == 0 or std.ascii.eqlIgnoreCase(text, "none");
}

pub fn parseRepresentation(text: []const u8) ?vk_context.RepresentationMode {
    if (std.ascii.eqlIgnoreCase(text, "auto")) return .auto;
    if (std.ascii.eqlIgnoreCase(text, "surface")) return .surface;
    if (std.ascii.eqlIgnoreCase(text, "wireframe")) return .wireframe;
    if (std.ascii.eqlIgnoreCase(text, "points")) return .points;
    return null;
}

/// Parses `dark|light` (case-insensitive).
pub fn parseTheme(text: []const u8) ?design_tokens.ThemeMode {
    if (std.ascii.eqlIgnoreCase(text, "dark")) return .dark;
    if (std.ascii.eqlIgnoreCase(text, "light")) return .light;
    return null;
}

/// Background given on the CLI / MCP: a preset or a `#RRGGBB` color.
pub const BackgroundSpec = union(enum) {
    preset: vk_context.BackgroundPreset,
    custom: [3]f32,
};

/// Parses `theme|dark|light|black|white|#RRGGBB` (names case-insensitive).
pub fn parseBackground(text: []const u8) ?BackgroundSpec {
    const names = [_]struct { []const u8, vk_context.BackgroundPreset }{
        .{ "theme", .theme_linked },
        .{ "dark", .dark_studio },
        .{ "light", .light_studio },
        .{ "black", .pure_black },
        .{ "white", .pure_white },
    };
    for (names) |entry| {
        if (std.ascii.eqlIgnoreCase(text, entry[0])) return .{ .preset = entry[1] };
    }
    if (text.len != 7 or text[0] != '#') return null;
    var rgb: [3]f32 = undefined;
    for (0..3) |i| {
        const hi = hexNibble(text[1 + i * 2]) orelse return null;
        const lo = hexNibble(text[2 + i * 2]) orelse return null;
        rgb[i] = @as(f32, @floatFromInt(hi * 16 + lo)) / 255.0;
    }
    return .{ .custom = rgb };
}

fn hexNibble(ch: u8) ?u8 {
    return switch (ch) {
        '0'...'9' => ch - '0',
        'a'...'f' => ch - 'a' + 10,
        'A'...'F' => ch - 'A' + 10,
        else => null,
    };
}

pub fn applyBackground(cfg: *vk_context.DisplayConfig, spec: BackgroundSpec) void {
    switch (spec) {
        .preset => |preset| cfg.setBackgroundPreset(preset),
        .custom => |rgb| cfg.setCustomBackground(rgb),
    }
}

/// Returns the CLI / MCP spelling of the background (`"theme"`, ..., or `"#rrggbb"`
/// formatted into `buf`).
pub fn backgroundLabel(buf: *[8]u8, cfg: vk_context.DisplayConfig) []const u8 {
    return switch (cfg.bg_preset) {
        .theme_linked => "theme",
        .dark_studio => "dark",
        .light_studio => "light",
        .pure_black => "black",
        .pure_white => "white",
        .custom => std.fmt.bufPrint(buf, "#{x:0>2}{x:0>2}{x:0>2}", .{
            unitToByte(cfg.bg_color_rgb[0]),
            unitToByte(cfg.bg_color_rgb[1]),
            unitToByte(cfg.bg_color_rgb[2]),
        }) catch "custom",
    };
}

/// `DisplayConfig.setPointSize` clamps silently; CLI / MCP reject out-of-range values instead.
pub fn isPointSizeInRange(px: f32) bool {
    return std.math.isFinite(px) and px >= vk_context.DisplayConfig.point_size_min and px <= vk_context.DisplayConfig.point_size_max;
}

pub fn isLineWidthInRange(px: f32) bool {
    return std.math.isFinite(px) and px >= vk_context.DisplayConfig.line_width_min and px <= vk_context.DisplayConfig.line_width_max;
}

fn unitToByte(v: f32) u8 {
    const c = if (std.math.isFinite(v)) std.math.clamp(v, 0.0, 1.0) else 0.0;
    return @intFromFloat(@round(c * 255.0));
}

pub fn svgColorFromRgb(rgb: [3]f32) svg_writer.Color {
    return .{ .r = unitToByte(rgb[0]), .g = unitToByte(rgb[1]), .b = unitToByte(rgb[2]) };
}

/// HUD text color that stays readable on `bg` (same rule as the media exporter).
pub fn svgHudTextColor(bg: [3]f32) svg_writer.Color {
    const luma = 0.2126 * bg[0] + 0.7152 * bg[1] + 0.0722 * bg[2];
    return if (luma > 0.5) .{ .r = 20, .g = 24, .b = 32 } else .{ .r = 235, .g = 238, .b = 243 };
}

pub const SnapshotFormat = enum {
    png,
    jpg,
    svg,

    pub fn mimeType(self: SnapshotFormat) []const u8 {
        return switch (self) {
            .png => "image/png",
            .jpg => "image/jpeg",
            .svg => "image/svg+xml",
        };
    }
};

pub fn parseSnapshotFormat(text: []const u8) ?SnapshotFormat {
    const fmt = video_exporter.ExportFormat.parse(text) orelse return null;
    return switch (fmt) {
        .png => .png,
        .jpg => .jpg,
        .svg => .svg,
        else => null,
    };
}

const ExportOptionParse = union(enum) {
    ok,
    invalid: []const u8,
    /// `ffmpeg_fallback` held this value (`contracts/cli-and-mcp.md` 3).
    invalid_ffmpeg_fallback: []const u8,
};

/// Reads the optional `zvr_export_media` format / encoder arguments into `cfg`.
pub fn parseExportMediaOptions(args: std.json.ObjectMap, cfg: *video_exporter.ExportConfig) ExportOptionParse {
    if (getOptionalString(args, "format") catch return .{ .invalid = "Invalid 'format' string" }) |text| {
        cfg.format = video_exporter.ExportFormat.parse(text) orelse
            return .{ .invalid = "Invalid 'format' (expected png|jpg|ppm|svg|apng|gif|animated_svg|png_sequence|mp4|webm|mkv)" };
    }
    if (getOptionalString(args, "png_compression") catch return .{ .invalid = "Invalid 'png_compression' string" }) |text| {
        cfg.png_compression = png_writer.PngCompressionLevel.parse(text) orelse
            return .{ .invalid = "Invalid 'png_compression' (expected store|fast|default|best)" };
    }
    if (getOptionalU32(args, "jpg_quality") catch return .{ .invalid = "Invalid 'jpg_quality' integer" }) |q| {
        if (q < 1 or q > 100) return .{ .invalid = "'jpg_quality' must be in [1, 100]" };
        cfg.jpeg_quality = @intCast(q);
    }
    if (getOptionalString(args, "svg_mode") catch return .{ .invalid = "Invalid 'svg_mode' string" }) |text| {
        cfg.svg_mode = svg_writer.SvgMode.parse(text) orelse
            return .{ .invalid = "Invalid 'svg_mode' (expected auto|vector|hybrid)" };
    }
    if (getOptionalString(args, "codec") catch return .{ .invalid = "Invalid 'codec' string" }) |text| {
        cfg.video_codec = video_exporter.VideoCodec.parse(text) orelse
            return .{ .invalid = "Invalid 'codec' (expected h264|h265|vp9|av1)" };
    }
    if (getOptionalU32(args, "crf") catch return .{ .invalid = "Invalid 'crf' integer" }) |crf| {
        if (crf > 63) return .{ .invalid = "'crf' must be in [0, 63]" };
        cfg.crf = @intCast(crf);
    }
    if (getOptionalString(args, "encoder_preset") catch return .{ .invalid = "Invalid 'encoder_preset' string" }) |text| {
        cfg.encoder_preset = video_exporter.EncoderPreset.parse(text) orelse
            return .{ .invalid = "Invalid 'encoder_preset' (expected fast|medium|slow)" };
    }
    if (getOptionalU32(args, "loop") catch return .{ .invalid = "Invalid 'loop' integer" }) |loop| {
        cfg.loop_count = std.math.cast(u16, loop) orelse return .{ .invalid = "'loop' must be in [0, 65535]" };
    }
    if (getOptionalString(args, "ffmpeg_fallback") catch return .{ .invalid = "Invalid 'ffmpeg_fallback' string" }) |text| {
        cfg.ffmpeg_fallback = video_exporter.FfmpegFallback.parse(text, .mcp) orelse
            return .{ .invalid_ffmpeg_fallback = text };
    }
    switch (hudOptionsArg(args)) {
        .ok => |hud| {
            // Every element is resolved in `hud` (FR-008), so the master switch stays on.
            cfg.show_hud = true;
            cfg.hud = hud;
        },
        .invalid => |msg| return .{ .invalid = msg },
    }
    return .ok;
}

/// Reason in the error of a video that ffmpeg could not write under
/// `ffmpeg_fallback = .fail` (`contracts/cli-and-mcp.md` 1.1, 3.1), or `null`
/// when `err` is not one of the three ffmpeg errors. `codec` names the missing
/// encoder; `buf` holds that sentence.
pub fn ffmpegFailureReason(buf: []u8, err: anyerror, codec: ?video_exporter.VideoCodec) ?[]const u8 {
    return switch (err) {
        error.FfmpegNotFound => "ffmpeg not found",
        error.FfmpegEncoderUnavailable => if (codec) |c|
            std.fmt.bufPrint(buf, "ffmpeg has no encoder for {s}", .{@tagName(c)}) catch "ffmpeg has no encoder"
        else
            "ffmpeg has no encoder",
        error.FfmpegFailed => "ffmpeg failed while encoding",
        else => null,
    };
}

/// Writes `<source> <path>[, <source> <path>...]` for the ffmpeg candidates that
/// were tried (`contracts/cli-and-mcp.md` 1.1; the source as in `FfmpegSource.jsonName`),
/// `none` when there were none, and, when `path_missing`, that `PATH` had no
/// `ffmpeg.exe` (021 `contracts/messages.md` 1).
pub fn writeTriedFfmpeg(w: *std.Io.Writer, candidates: []const ffmpeg_locator.Candidate, path_missing: bool) std.Io.Writer.Error!void {
    for (candidates, 0..) |c, i| {
        if (i > 0) try w.writeAll(", ");
        try w.print("{s} {s}", .{ c.source.jsonName(), c.path });
    }
    if (candidates.len == 0) try w.writeAll("none");
    if (path_missing) try w.writeAll(if (candidates.len == 0) " (ffmpeg.exe not found on PATH)" else ", path (ffmpeg.exe not found on PATH)");
}

/// Resolves the HUD elements of `zvr_render_snapshot` / `zvr_export_media` (FR-008):
/// `show_hud` (default `true`) sets all three elements, then each of
/// `show_colorbar`, `show_gizmo`, and `show_info` that is given overrides its own
/// element. So `show_hud: false` alone hides everything, and
/// `{"show_hud": false, "show_info": true}` keeps only the info text.
pub fn resolveHudOptions(show_hud: ?bool, show_colorbar: ?bool, show_gizmo: ?bool, show_info: ?bool) video_exporter.ExportHudOptions {
    const all = show_hud orelse true;
    return .{
        .colorbar = show_colorbar orelse all,
        .gizmo = show_gizmo orelse all,
        .info = show_info orelse all,
    };
}

const HudOptionParse = union(enum) {
    ok: video_exporter.ExportHudOptions,
    invalid: []const u8,
};

/// Reads `show_hud`, `show_colorbar`, `show_gizmo`, and `show_info` from `args`
/// (see `resolveHudOptions`).
pub fn hudOptionsArg(args: std.json.ObjectMap) HudOptionParse {
    const show_hud = getOptionalBool(args, "show_hud") catch return .{ .invalid = "Invalid 'show_hud' boolean" };
    const colorbar = getOptionalBool(args, "show_colorbar") catch return .{ .invalid = "Invalid 'show_colorbar' boolean" };
    const gizmo = getOptionalBool(args, "show_gizmo") catch return .{ .invalid = "Invalid 'show_gizmo' boolean" };
    const info = getOptionalBool(args, "show_info") catch return .{ .invalid = "Invalid 'show_info' boolean" };
    return .{ .ok = resolveHudOptions(show_hud, colorbar, gizmo, info) };
}

const PathListParse = union(enum) {
    ok: []const []const u8,
    /// Neither `path` nor `paths` was given.
    missing,
    invalid: []const u8,
};

/// Reads the dataset paths of `zvr_load_dataset` / `zvr_add_layer`: `paths` (a
/// non-empty array of non-empty strings, one sequential series) or else `path`.
/// The list is allocated from `arena`.
pub fn pathListArg(arena: std.mem.Allocator, args: std.json.ObjectMap) PathListParse {
    if (args.get("paths")) |val| {
        switch (val) {
            .null => {},
            .array => |arr| {
                if (arr.items.len == 0) return .{ .invalid = "'paths' must be a non-empty array of non-empty strings" };
                const list = arena.alloc([]const u8, arr.items.len) catch return .{ .invalid = "Out of memory reading 'paths'" };
                for (arr.items, 0..) |item, k| {
                    if (item != .string or item.string.len == 0) {
                        return .{ .invalid = "'paths' must be a non-empty array of non-empty strings" };
                    }
                    list[k] = item.string;
                }
                return .{ .ok = list };
            },
            else => return .{ .invalid = "'paths' must be a non-empty array of non-empty strings" },
        }
    }
    const path = getOptionalString(args, "path") catch return .{ .invalid = "Invalid 'path' string" };
    if (path) |p| {
        if (p.len == 0) return .{ .invalid = "'path' must be a non-empty string" };
        const list = arena.alloc([]const u8, 1) catch return .{ .invalid = "Out of memory reading 'path'" };
        list[0] = p;
        return .{ .ok = list };
    }
    return .missing;
}

test "ffmpegFailureReason and writeTriedFfmpeg give the parts of the ffmpeg_fallback fail error" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("ffmpeg not found", ffmpegFailureReason(&buf, error.FfmpegNotFound, .av1).?);
    try std.testing.expectEqualStrings("ffmpeg has no encoder for vp9", ffmpegFailureReason(&buf, error.FfmpegEncoderUnavailable, .vp9).?);
    try std.testing.expectEqualStrings("ffmpeg has no encoder for h264", ffmpegFailureReason(&buf, error.FfmpegEncoderUnavailable, .h264).?);
    try std.testing.expectEqualStrings("ffmpeg failed while encoding", ffmpegFailureReason(&buf, error.FfmpegFailed, .av1).?);
    try std.testing.expect(ffmpegFailureReason(&buf, error.OutOfMemory, .av1) == null);
    try std.testing.expect(ffmpegFailureReason(&buf, error.UnknownOutputExtension, null) == null);

    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try writeTriedFfmpeg(&aw.writer, &.{.{ .path = "/opt/zvr/ffmpeg", .source = .bundled }}, false);
    try std.testing.expectEqualStrings("bundled /opt/zvr/ffmpeg", aw.written());
    aw.clearRetainingCapacity();
    try writeTriedFfmpeg(&aw.writer, &.{
        .{ .path = "/opt/zvr/ffmpeg", .source = .bundled },
        .{ .path = "ffmpeg", .source = .path },
    }, false);
    try std.testing.expectEqualStrings("bundled /opt/zvr/ffmpeg, path ffmpeg", aw.written());
    aw.clearRetainingCapacity();
    try writeTriedFfmpeg(&aw.writer, &.{.{ .path = "C:\\ff\\ffmpeg.exe", .source = .env }}, false);
    try std.testing.expectEqualStrings("env C:\\ff\\ffmpeg.exe", aw.written());
}

test "021 FR-004: writeTriedFfmpeg names a PATH that has no ffmpeg.exe, and none when nothing was tried" {
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try writeTriedFfmpeg(&aw.writer, &.{.{ .path = "C:\\Program Files\\ZiVRA\\ffmpeg.exe", .source = .bundled }}, true);
    try std.testing.expectEqualStrings("bundled C:\\Program Files\\ZiVRA\\ffmpeg.exe, path (ffmpeg.exe not found on PATH)", aw.written());
    aw.clearRetainingCapacity();
    try writeTriedFfmpeg(&aw.writer, &.{}, true);
    try std.testing.expectEqualStrings("none (ffmpeg.exe not found on PATH)", aw.written());
    aw.clearRetainingCapacity();
    try writeTriedFfmpeg(&aw.writer, &.{}, false);
    try std.testing.expectEqualStrings("none", aw.written());
}
