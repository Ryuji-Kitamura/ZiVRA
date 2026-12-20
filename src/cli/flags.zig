//! Value and flag parsing for the CLI (moved from `src/cli/commands.zig`
//! in refactor step G14).

const std = @import("std");
const soa = @import("data").soa_mesh;
const dataset_sequence = @import("mesh").dataset_sequence;
const layer_manager = @import("mesh").layer_manager;
const plane_slice = @import("mesh").plane_slice;
const camera = @import("render").camera;
const vk_context = @import("render").vk_context;
const video_exporter = @import("media").video_exporter;
const mcp_server = @import("mcp").server;

pub fn parseAxis(s: []const u8) !plane_slice.Axis {
    if (std.ascii.eqlIgnoreCase(s, "x")) return .x;
    if (std.ascii.eqlIgnoreCase(s, "y")) return .y;
    if (std.ascii.eqlIgnoreCase(s, "z")) return .z;
    return error.InvalidArguments;
}

pub fn parseFiniteF32(s: []const u8) !f32 {
    const v = std.fmt.parseFloat(f32, s) catch return error.InvalidArguments;
    if (!std.math.isFinite(v)) return error.InvalidArguments;
    return v;
}

/// `view --fps` range from the CLI contract (`--fps <5..120>`).
const view_fps_min: f32 = 5.0;
const view_fps_max: f32 = 120.0;

/// Parses a `view --fps` value; returns null when it is not a finite number in 5..120.
pub fn parseViewFps(s: []const u8) ?f32 {
    const v = parseFiniteF32(s) catch return null;
    if (v < view_fps_min or v > view_fps_max) return null;
    return v;
}

pub fn nsToMs(ns: i96) f64 {
    return @as(f64, @floatFromInt(ns)) / 1_000_000.0;
}

pub fn printUsage(w: *std.Io.Writer) !void {
    try w.writeAll(
        \\zvr - High-speed VTK (.vtk/.vtu/.vtp/.vti/.vts/.vtr) / CSV / PVD / ZIP analyzer, slicer, 3D Studio & MCP server
        \\
        \\Usage:
        \\  zvr inspect <path-or-zip> [--step <N> | --all-steps] [--time-var <name|index>] [--json]
        \\  zvr slice <path-or-zip> [--axis <x|y|z>] [--pos <float>] [--tol <float>] [-o|--out <file.csv|file.vtk|file.vtu>] [--step <N>] [--scalar <name|point:name|cell:name>]
        \\  zvr convert <path-or-zip> [-o] <output.csv|output.vtk|output.vtu> [--step <N>]
        \\  zvr [--ffmpeg <path>] [<path-or-zip>...]   (no subcommand: open in the Studio GUI; no arguments: welcome screen)
        \\  zvr view [<path-or-zip>...] [--layer <overlay-path>...] [--width <W>] [--height <H>] [--fps <5..120>] [--headless] [--frames <N>] [--yaw <deg>] [--pitch <deg>] [--axis <x|y|z>] [--pos <float>] [--out <image.ppm>] [--software] [--ffmpeg <path>]
        \\           [--repr <auto|surface|wireframe|points>] [--scalar <name|point:name|cell:name>] [--time-var <TimeValue|timestep|col_name|index>]
        \\           [--theme <dark|light>] [--bg <theme|dark|light|black|white|#RRGGBB>] [--point-size <1..32>] [--line-width <1..8>]
        \\           [--grid-floor|--no-grid-floor] [--bounding-box|--no-bounding-box]
        \\           [--layout <overlay|side-by-side>] [--color-scale <unified|per-layer>] [--time-sync <step|time>] [--compare-hud | --no-compare-hud] [--auto-space-x]
        \\           [--layer-opacity <i>:<0.05..1.0>] [--layer-color-mode <i>:<scalar|tint>] [--layer-tint <i>:#RRGGBB] [--layer-offset <i>:<dx>,<dy>,<dz>]
        \\  zvr export <path-or-zip> [--layer <overlay-path>...] -o <output-file-or-dir> [--format <png|jpg|ppm|svg|apng|gif|animated-svg|png-seq|mp4|webm|mkv>]
        \\           [--mode <snapshot|timeseries|turntable|slice-sweep>] [--width <W>] [--height <H>] [--fps <F>] [--frames <N>]
        \\           [--png-level <store|fast|default|best>] [--jpg-quality <1..100>] [--svg-mode <auto|vector|hybrid>] [--svg-max-primitives <N>]
        \\           [--codec <h264|h265|vp9|av1>] [--crf <0..63>] [--encoder-preset <fast|medium|slow>] [--loop <0|N>] [--ffmpeg <path>] [--ffmpeg-fallback <fail|png-seq>]
        \\           [--repr <auto|surface|wireframe|points>] [--scalar <name|point:name|cell:name>] [--time-var <TimeValue|timestep|col_name|index>]
        \\           [--theme <dark|light>] [--bg <theme|dark|light|black|white|#RRGGBB>] [--point-size <1..32>] [--line-width <1..8>]
        \\           [--grid-floor|--no-grid-floor] [--bounding-box|--no-bounding-box]
        \\           [--preset <isometric|front|top|side|fit>] [--yaw <deg>] [--pitch <deg>] [--zoom <factor>] [--slice-axis <x|y|z>] [--slice-pos <0..1>] [--step <N>]
        \\           [--no-hud] [--no-colorbar] [--no-gizmo] [--no-info] [--software]
        \\           [--layout <overlay|side-by-side>] [--color-scale <unified|per-layer>] [--time-sync <step|time>] [--compare-hud | --no-compare-hud] [--auto-space-x]
        \\           [--layer-opacity <i>:<0.05..1.0>] [--layer-color-mode <i>:<scalar|tint>] [--layer-tint <i>:#RRGGBB] [--layer-offset <i>:<dx>,<dy>,<dz>]
        \\  (several positional paths = one sequential layer; each --layer <path> = one more overlay layer)
        \\  (layer index <i>: 0 = the positional path(s), 1.. = each --layer in order)
        \\  zvr mcp [--software] [--ffmpeg <path>]
        \\  zvr --version | help
        \\  (video codec: av1 for mp4/mkv, vp9 for webm by default; h264/h265 are not in the bundled ffmpeg)
        \\  (ffmpeg: --ffmpeg, else ZVR_FFMPEG, else the ffmpeg next to zvr, else ffmpeg on PATH)
        \\
    );
}

pub fn parsePreset(s: []const u8) !camera.CameraPreset {
    if (std.ascii.eqlIgnoreCase(s, "isometric")) return .isometric;
    if (std.ascii.eqlIgnoreCase(s, "front")) return .front;
    if (std.ascii.eqlIgnoreCase(s, "top")) return .top;
    if (std.ascii.eqlIgnoreCase(s, "side")) return .side;
    if (std.ascii.eqlIgnoreCase(s, "fit")) return .fit;
    return error.InvalidArguments;
}

pub fn parseExportMode(s: []const u8) !video_exporter.AnimationMode {
    if (std.ascii.eqlIgnoreCase(s, "snapshot")) return .snapshot;
    if (std.ascii.eqlIgnoreCase(s, "timeseries")) return .timeseries;
    if (std.ascii.eqlIgnoreCase(s, "turntable")) return .turntable;
    if (std.ascii.eqlIgnoreCase(s, "slice-sweep") or std.ascii.eqlIgnoreCase(s, "slice_sweep")) return .slice_sweep;
    return error.InvalidArguments;
}

/// Display, scalar, and time variable flags shared by `view` and `export`.
pub const DisplayCliOptions = struct {
    display: vk_context.DisplayConfig = .{},
    point_size_set: bool = false,
    /// `name` / `point:name` / `cell:name`.
    scalar: ?[]const u8 = null,
    /// Time variable spec for `DatasetSequence.findTimeAxis`.
    time_var: ?[]const u8 = null,
};

pub const FlagParse = enum { not_matched, consumed, failed };

/// Parses `--ffmpeg <path>` at `rest[i.*]` (`EXP-014`), advancing `i` past its value.
pub fn parseFfmpegFlag(rest: []const []const u8, i: *usize, out: *?[]const u8, stderr: *std.Io.Writer) !FlagParse {
    if (!std.mem.eql(u8, rest[i.*], "--ffmpeg")) return .not_matched;
    i.* += 1;
    if (i.* >= rest.len or rest[i.*].len == 0) {
        try stderr.writeAll("error: --ffmpeg requires a path\n");
        try stderr.flush();
        return .failed;
    }
    out.* = rest[i.*];
    return .consumed;
}

/// Parses `--layer <path>` at `rest[i.*]` (advancing `i` past its value) and appends
/// the path to `layer_paths`. Repeatable: each path becomes one extra overlay layer
/// (FR-011), unlike positional paths, which form one sequential layer.
pub fn parseLayerFlag(
    gpa: std.mem.Allocator,
    layer_paths: *std.ArrayList([]const u8),
    rest: []const []const u8,
    i: *usize,
    stderr: *std.Io.Writer,
) !FlagParse {
    if (!std.mem.eql(u8, rest[i.*], "--layer")) return .not_matched;
    i.* += 1;
    if (i.* >= rest.len or rest[i.*].len == 0) {
        try stderr.writeAll("error: --layer requires a path\n");
        try stderr.flush();
        return .failed;
    }
    try layer_paths.append(gpa, rest[i.*]);
    return .consumed;
}

/// Applies an export HUD flag to `cfg` (FR-008): `--no-hud` hides every element
/// (`show_hud = false`); `--no-colorbar`, `--no-gizmo`, and `--no-info` hide one
/// element each. Returns `false` when `arg` is none of them.
pub fn applyHudFlag(cfg: *video_exporter.ExportConfig, arg: []const u8) bool {
    if (std.mem.eql(u8, arg, "--no-hud")) {
        cfg.show_hud = false;
    } else if (std.mem.eql(u8, arg, "--no-colorbar")) {
        cfg.hud.colorbar = false;
    } else if (std.mem.eql(u8, arg, "--no-gizmo")) {
        cfg.hud.gizmo = false;
    } else if (std.mem.eql(u8, arg, "--no-info")) {
        cfg.hud.info = false;
    } else {
        return false;
    }
    return true;
}

/// One group of `--layer-*` settings for layer `index` (0 = the positional path(s),
/// 1.. = each `--layer <path>` in order). `null` fields keep the layer default.
pub const LayerAppearanceOverride = struct {
    index: usize,
    opacity: ?f32 = null,
    color_mode: ?layer_manager.LayerColorMode = null,
    tint_rgb: ?[3]f32 = null,
    offset: ?[3]f32 = null,

    pub fn applyTo(self: LayerAppearanceOverride, app: *layer_manager.LayerAppearance) void {
        if (self.opacity) |v| app.opacity = v;
        if (self.color_mode) |mode| app.color_mode = mode;
        if (self.tint_rgb) |rgb| app.tint_rgb = rgb;
        if (self.offset) |off| app.offset = off;
    }
};

/// Comparison flags shared by `view` and `export` (FR-015,
/// `specs/005-simulation-comparison/contracts/cli-and-mcp.md` §1.2).
pub const ComparisonCliOptions = struct {
    /// `--layout`, `--color-scale`, `--compare-hud` / `--no-compare-hud`.
    config: layer_manager.ComparisonConfig = .{},
    /// `--auto-space-x`: arrange visible layers along +X once their bounding boxes
    /// are known. Overwrites `--layer-offset` values of visible layers.
    auto_space_x: bool = false,
    /// At most one entry per layer index; repeated flags for an index merge.
    overrides: std.ArrayList(LayerAppearanceOverride) = .empty,

    pub fn deinit(self: *ComparisonCliOptions, gpa: std.mem.Allocator) void {
        self.overrides.deinit(gpa);
    }

    fn overrideFor(self: *ComparisonCliOptions, gpa: std.mem.Allocator, index: usize) !*LayerAppearanceOverride {
        for (self.overrides.items) |*ov| {
            if (ov.index == index) return ov;
        }
        try self.overrides.append(gpa, .{ .index = index });
        return &self.overrides.items[self.overrides.items.len - 1];
    }

    /// True when any comparison flag was given.
    pub fn hasSettings(self: *const ComparisonCliOptions) bool {
        return self.overrides.items.len > 0 or self.auto_space_x or
            !std.meta.eql(self.config, layer_manager.ComparisonConfig{});
    }

    /// Layer `index`'s appearance: the round-robin tint `LayerManager.addLayer` gives a
    /// fresh manager's layer `index`, with the overrides for `index` applied.
    pub fn appearanceFor(self: *const ComparisonCliOptions, index: usize) layer_manager.LayerAppearance {
        var app: layer_manager.LayerAppearance = .{
            .tint_rgb = layer_manager.paletteTint(index),
            .tint_palette_idx = @intCast(index % layer_manager.studio_tint_palette.len),
        };
        for (self.overrides.items) |ov| {
            if (ov.index == index) ov.applyTo(&app);
        }
        return app;
    }

    /// Reports the first override whose index is not below `layer_count` on `stderr`
    /// and returns `false` (exit status 2).
    pub fn checkIndices(self: *const ComparisonCliOptions, layer_count: usize, stderr: *std.Io.Writer) !bool {
        for (self.overrides.items) |ov| {
            if (ov.index < layer_count) continue;
            try stderr.print(
                "error: layer index {d} is out of range ({d} layer(s): 0 = <path>, 1.. = each --layer)\n",
                .{ ov.index, layer_count },
            );
            try stderr.flush();
            return false;
        }
        return true;
    }

    /// Applies the comparison config and per-layer overrides to the layers of `lm`.
    pub fn applyToManager(self: *const ComparisonCliOptions, lm: *layer_manager.LayerManager) void {
        lm.comparison = self.config;
        for (self.overrides.items) |ov| {
            if (ov.index < lm.layers.items.len) ov.applyTo(&lm.layers.items[ov.index].appearance);
        }
    }
};

fn parseLayoutMode(s: []const u8) ?layer_manager.ComparisonLayoutMode {
    if (std.ascii.eqlIgnoreCase(s, "overlay")) return .overlay;
    if (std.ascii.eqlIgnoreCase(s, "side-by-side") or std.ascii.eqlIgnoreCase(s, "side_by_side")) return .side_by_side;
    return null;
}

fn parseTimeSyncMode(s: []const u8) ?layer_manager.TimeSyncMode {
    if (std.ascii.eqlIgnoreCase(s, "step") or std.ascii.eqlIgnoreCase(s, "step-index") or std.ascii.eqlIgnoreCase(s, "step_index")) return .step_index;
    if (std.ascii.eqlIgnoreCase(s, "time") or std.ascii.eqlIgnoreCase(s, "time-value") or std.ascii.eqlIgnoreCase(s, "time_value")) return .time_value;
    return null;
}

fn parseColorScaleMode(s: []const u8) ?layer_manager.ColorScaleMode {
    if (std.ascii.eqlIgnoreCase(s, "unified")) return .global_unified;
    if (std.ascii.eqlIgnoreCase(s, "per-layer") or std.ascii.eqlIgnoreCase(s, "per_layer")) return .per_layer;
    return null;
}

fn parseLayerColorMode(s: []const u8) ?layer_manager.LayerColorMode {
    if (std.ascii.eqlIgnoreCase(s, "scalar")) return .scalar_colormap;
    if (std.ascii.eqlIgnoreCase(s, "tint")) return .solid_tint;
    return null;
}

/// Parses `#RRGGBB` into `[0, 1]` RGB.
fn parseTintRgb(s: []const u8) ?[3]f32 {
    if (s.len != 7 or s[0] != '#') return null;
    var rgb: [3]f32 = undefined;
    for (&rgb, 0..) |*c, k| {
        const hi = std.fmt.charToDigit(s[1 + k * 2], 16) catch return null;
        const lo = std.fmt.charToDigit(s[2 + k * 2], 16) catch return null;
        c.* = @as(f32, @floatFromInt(@as(u32, hi) * 16 + lo)) / 255.0;
    }
    return rgb;
}

/// Parses `<dx>,<dy>,<dz>` (finite floats).
fn parseOffset(s: []const u8) ?[3]f32 {
    var out: [3]f32 = undefined;
    var it = std.mem.splitScalar(u8, s, ',');
    for (&out) |*v| {
        v.* = parseFiniteF32(it.next() orelse return null) catch return null;
    }
    if (it.next() != null) return null;
    return out;
}

fn rejectFlagValue(stderr: *std.Io.Writer, flag: []const u8, value: []const u8, expected: []const u8) !FlagParse {
    try stderr.print("error: invalid {s} '{s}' (expected {s})\n", .{ flag, value, expected });
    try stderr.flush();
    return .failed;
}

/// Parses one comparison flag (FR-015) at `rest[i.*]` into `opts` (advancing `i` past
/// its value): `--layout`, `--color-scale`, `--compare-hud`, `--no-compare-hud`,
/// `--auto-space-x`, and the repeatable `--layer-opacity`, `--layer-color-mode`,
/// `--layer-tint`, `--layer-offset` (`<index>:<value>`). Invalid values are reported
/// on `stderr` and return `.failed` (exit status 2). Layer indexes are checked against
/// the layer count by `ComparisonCliOptions.checkIndices` after every flag is read.
pub fn parseComparisonFlag(
    gpa: std.mem.Allocator,
    opts: *ComparisonCliOptions,
    rest: []const []const u8,
    i: *usize,
    stderr: *std.Io.Writer,
) !FlagParse {
    const arg = rest[i.*];
    if (std.mem.eql(u8, arg, "--compare-hud")) {
        opts.config.show_compare_hud = true;
        return .consumed;
    } else if (std.mem.eql(u8, arg, "--no-compare-hud")) {
        opts.config.show_compare_hud = false;
        return .consumed;
    } else if (std.mem.eql(u8, arg, "--auto-space-x")) {
        opts.auto_space_x = true;
        return .consumed;
    }

    // Flag name and the value format shown when its value is invalid.
    const valued = [_]struct { []const u8, []const u8 }{
        .{ "--layout", "overlay|side-by-side" },
        .{ "--color-scale", "unified|per-layer" },
        .{ "--time-sync", "step|time" },
        .{ "--layer-opacity", "<index>:<0.05..1.0>" },
        .{ "--layer-color-mode", "<index>:<scalar|tint>" },
        .{ "--layer-tint", "<index>:#RRGGBB" },
        .{ "--layer-offset", "<index>:<dx>,<dy>,<dz>" },
    };
    const expected: []const u8 = for (valued) |entry| {
        if (std.mem.eql(u8, arg, entry[0])) break entry[1];
    } else return .not_matched;

    i.* += 1;
    if (i.* >= rest.len) {
        try stderr.print("error: {s} requires a value\n", .{arg});
        try stderr.flush();
        return .failed;
    }
    const value = rest[i.*];

    if (std.mem.eql(u8, arg, "--layout")) {
        opts.config.layout = parseLayoutMode(value) orelse return rejectFlagValue(stderr, arg, value, expected);
        return .consumed;
    } else if (std.mem.eql(u8, arg, "--color-scale")) {
        opts.config.color_scale = parseColorScaleMode(value) orelse return rejectFlagValue(stderr, arg, value, expected);
        return .consumed;
    } else if (std.mem.eql(u8, arg, "--time-sync")) {
        opts.config.time_sync = parseTimeSyncMode(value) orelse return rejectFlagValue(stderr, arg, value, expected);
        return .consumed;
    }

    // `--layer-*`: `<index>:<value>`.
    const sep = std.mem.indexOfScalar(u8, value, ':') orelse return rejectFlagValue(stderr, arg, value, expected);
    const index = std.fmt.parseInt(usize, value[0..sep], 10) catch return rejectFlagValue(stderr, arg, value, expected);
    const payload = value[sep + 1 ..];
    if (std.mem.eql(u8, arg, "--layer-opacity")) {
        const v = parseFiniteF32(payload) catch return rejectFlagValue(stderr, arg, value, expected);
        if (v < layer_manager.min_layer_opacity or v > layer_manager.max_layer_opacity) {
            return rejectFlagValue(stderr, arg, value, expected);
        }
        (try opts.overrideFor(gpa, index)).opacity = v;
    } else if (std.mem.eql(u8, arg, "--layer-color-mode")) {
        const mode = parseLayerColorMode(payload) orelse return rejectFlagValue(stderr, arg, value, expected);
        (try opts.overrideFor(gpa, index)).color_mode = mode;
    } else if (std.mem.eql(u8, arg, "--layer-tint")) {
        const rgb = parseTintRgb(payload) orelse return rejectFlagValue(stderr, arg, value, expected);
        (try opts.overrideFor(gpa, index)).tint_rgb = rgb;
    } else {
        const off = parseOffset(payload) orelse return rejectFlagValue(stderr, arg, value, expected);
        (try opts.overrideFor(gpa, index)).offset = off;
    }
    return .consumed;
}

/// `--auto-space-x` for `export`: loads each layer's `global_step` once so
/// `autoSpaceLayersX` spaces the real bounding boxes instead of its unit-width
/// fallback, then frees those meshes (the exporter loads steps on its own).
pub fn autoSpaceLayersAtStep(io: std.Io, gpa: std.mem.Allocator, lm: *layer_manager.LayerManager, global_step: u32) !void {
    for (lm.layers.items, 0..) |*layer, idx| {
        defer layer.step_cache.clear(gpa);
        _ = try layer.step_cache.ensureStepLoaded(io, gpa, &layer.seq, lm.localStep(idx, global_step), null);
        layer.raw_bbox = layer.step_cache.raw_bbox;
    }
    lm.autoSpaceLayersX();
}

/// Parses one of `--repr`, `--scalar`, `--time-var`, `--theme`, `--bg`, `--point-size`,
/// `--line-width` at `rest[i.*]` (advancing `i` past its value), or one of the guide
/// flags `--grid-floor`, `--no-grid-floor`, `--bounding-box`, `--no-bounding-box`
/// (no value; the last of a pair wins). Invalid values are reported on `stderr` and
/// return `.failed` (exit status 2).
pub fn parseDisplayFlag(
    opts: *DisplayCliOptions,
    rest: []const []const u8,
    i: *usize,
    stderr: *std.Io.Writer,
) !FlagParse {
    const arg = rest[i.*];
    // Guide flags (`contracts/cli-and-mcp.md` 1.1, FR-014).
    if (std.mem.eql(u8, arg, "--grid-floor") or std.mem.eql(u8, arg, "--no-grid-floor")) {
        opts.display.show_grid_floor = std.mem.eql(u8, arg, "--grid-floor");
        return .consumed;
    }
    if (std.mem.eql(u8, arg, "--bounding-box") or std.mem.eql(u8, arg, "--no-bounding-box")) {
        opts.display.show_bounds_box = std.mem.eql(u8, arg, "--bounding-box");
        return .consumed;
    }
    const flags = [_][]const u8{ "--repr", "--scalar", "--time-var", "--theme", "--bg", "--point-size", "--line-width" };
    var matched = false;
    for (flags) |flag| {
        if (std.mem.eql(u8, arg, flag)) matched = true;
    }
    if (!matched) return .not_matched;

    i.* += 1;
    if (i.* >= rest.len) {
        try stderr.print("error: {s} requires a value\n", .{arg});
        try stderr.flush();
        return .failed;
    }
    const value = rest[i.*];

    if (std.mem.eql(u8, arg, "--repr")) {
        opts.display.representation = mcp_server.parseRepresentation(value) orelse {
            try stderr.print("error: invalid --repr '{s}' (expected auto|surface|wireframe|points)\n", .{value});
            try stderr.flush();
            return .failed;
        };
    } else if (std.mem.eql(u8, arg, "--scalar")) {
        if (value.len == 0) {
            try stderr.writeAll("error: --scalar requires a non-empty name\n");
            try stderr.flush();
            return .failed;
        }
        opts.scalar = value;
    } else if (std.mem.eql(u8, arg, "--time-var")) {
        if (value.len == 0) {
            try stderr.writeAll("error: --time-var requires a non-empty name\n");
            try stderr.flush();
            return .failed;
        }
        opts.time_var = value;
    } else if (std.mem.eql(u8, arg, "--theme")) {
        opts.display.setTheme(mcp_server.parseTheme(value) orelse {
            try stderr.print("error: invalid --theme '{s}' (expected dark|light)\n", .{value});
            try stderr.flush();
            return .failed;
        });
    } else if (std.mem.eql(u8, arg, "--bg")) {
        const spec = mcp_server.parseBackground(value) orelse {
            try stderr.print("error: invalid --bg '{s}' (expected theme|dark|light|black|white|#RRGGBB)\n", .{value});
            try stderr.flush();
            return .failed;
        };
        mcp_server.applyBackground(&opts.display, spec);
    } else if (std.mem.eql(u8, arg, "--point-size")) {
        const px = parseFiniteF32(value) catch std.math.nan(f32);
        if (!mcp_server.isPointSizeInRange(px)) {
            try stderr.print("error: invalid --point-size '{s}' (expected 1..32)\n", .{value});
            try stderr.flush();
            return .failed;
        }
        opts.display.setPointSize(px);
        opts.point_size_set = true;
    } else {
        const px = parseFiniteF32(value) catch std.math.nan(f32);
        if (!mcp_server.isLineWidthInRange(px)) {
            try stderr.print("error: invalid --line-width '{s}' (expected 1..8)\n", .{value});
            try stderr.flush();
            return .failed;
        }
        opts.display.setLineWidth(px);
    }
    return .consumed;
}

/// Scans time sources when needed and activates `spec`. Returns `false` (after
/// printing an error) when no time variable matches.
pub fn selectTimeVariable(
    io: std.Io,
    seq: *dataset_sequence.DatasetSequence,
    spec: []const u8,
    stderr: *std.Io.Writer,
) !bool {
    // `TimeValue` and CSV columns appear only after a scan (it parses every step once).
    var found = seq.findTimeAxis(spec);
    if (found == null) {
        try seq.scanTimeSources(io);
        found = seq.findTimeAxis(spec);
    }
    const axis_id = found orelse {
        try stderr.print("error: unknown time variable '{s}'\n", .{spec});
        try stderr.flush();
        return false;
    };
    try seq.selectTimeAxis(axis_id);
    return true;
}

/// Applies `--time-var <name>` to every layer in `lm` (`018` FR-002):
/// scans any layer lacking `spec` in its base axes, succeeds iff at least one
/// layer has a matching axis (others keep `sequence_index` and are marked missing),
/// and fails with an error message when no layer matches.
pub fn selectTimeVariableForLayers(
    io: std.Io,
    gpa: std.mem.Allocator,
    lm: *layer_manager.LayerManager,
    spec: []const u8,
    stderr: *std.Io.Writer,
) !bool {
    var any_found = false;
    for (lm.layers.items) |*layer| {
        if (layer.seq.findTimeAxis(spec) != null) {
            any_found = true;
            continue;
        }
        try layer.seq.scanTimeSources(io);
        if (layer.seq.findTimeAxis(spec) != null) {
            any_found = true;
        }
    }
    if (!any_found) {
        try stderr.print("error: unknown time variable '{s}'\n", .{spec});
        try stderr.flush();
        return false;
    }
    lm.applyTimeAxisByName(spec);
    try lm.rebuildTimeTimeline(gpa);
    return true;
}

/// Projects `spec` into `mesh`'s `Vertex.scalar`. Returns the field index, or `null`
/// (after printing an error) when the mesh has no such field.
pub fn applyScalarSpec(
    gpa: std.mem.Allocator,
    mesh: *soa.SoaMesh,
    spec: []const u8,
    stderr: *std.Io.Writer,
) !?usize {
    const field_idx = dataset_sequence.findScalarField(mesh, spec) orelse {
        try stderr.print("error: unknown scalar field '{s}'\n", .{spec});
        try stderr.flush();
        return null;
    };
    _ = try dataset_sequence.applyActiveScalar(gpa, mesh, field_idx);
    return field_idx;
}
