//! Pure helpers of the Studio overlay (moved from `src/ui/studio_overlay.zig`
//! in refactor step G9).

const std = @import("std");
const design_tokens = @import("base").design_tokens;
const camera = @import("render").camera;
const vk_context = @import("render").vk_context;
const dataset_sequence = @import("mesh").dataset_sequence;
const export_config = @import("export_config");
const shell_layout = @import("base").shell_layout;
const ui_state = @import("ui_state.zig");
const text_utf8 = @import("text_utf8.zig");
const picker_logic = @import("picker_logic.zig");

const Rect = shell_layout.Rect;
const TimeAxisChoice = ui_state.TimeAxisChoice;
const UiSnapshotState = ui_state.UiSnapshotState;

const gizmo_arm_len: f32 = 30.0;
const gizmo_hit_radius: f32 = 14.0;

pub const picker_label_px = picker_logic.picker_label_px;

const ProjectedAxis = struct {
    preset: camera.CameraPreset,
    label: []const u8,
    color: [4]f32,
    tip_x: f32,
    tip_y: f32,
    depth: f32,
};

pub fn projectGizmoAxes(center: [2]f32, basis: camera.BasisVectors) [3]ProjectedAxis {
    const specs = [_]struct {
        vec: [3]f32,
        preset: camera.CameraPreset,
        label: []const u8,
        color: [4]f32,
    }{
        .{ .vec = .{ 1.0, 0.0, 0.0 }, .preset = .side, .label = "X", .color = design_tokens.dark.axis_x },
        .{ .vec = .{ 0.0, 1.0, 0.0 }, .preset = .top, .label = "Y", .color = design_tokens.dark.axis_y },
        .{ .vec = .{ 0.0, 0.0, 1.0 }, .preset = .front, .label = "Z", .color = design_tokens.dark.axis_z },
    };

    var out: [3]ProjectedAxis = undefined;
    for (specs, 0..) |s, i| {
        const sx = dot3(s.vec, basis.right);
        const sy = -dot3(s.vec, basis.up);
        const sz = dot3(s.vec, basis.forward);
        out[i] = .{
            .preset = s.preset,
            .label = s.label,
            .color = s.color,
            .tip_x = center[0] + sx * gizmo_arm_len,
            .tip_y = center[1] + sy * gizmo_arm_len,
            .depth = sz,
        };
    }

    // Painter's sort: draw back-most (highest depth along forward) first, front-most last.
    std.mem.sort(ProjectedAxis, &out, {}, struct {
        fn lessThan(_: void, a: ProjectedAxis, b: ProjectedAxis) bool {
            return a.depth > b.depth;
        }
    }.lessThan);

    return out;
}

pub fn hitTestGizmo(center: [2]f32, basis: camera.BasisVectors, x: f32, y: f32) ?camera.CameraPreset {
    const projected = projectGizmoAxes(center, basis);
    const r2 = gizmo_hit_radius * gizmo_hit_radius;
    // Iterate reverse so front-most axis wins on overlap.
    var i: usize = projected.len;
    while (i > 0) {
        i -= 1;
        const dx = x - projected[i].tip_x;
        const dy = y - projected[i].tip_y;
        if (dx * dx + dy * dy <= r2) {
            return projected[i].preset;
        }
    }
    return null;
}

pub fn axisColor(t: *const design_tokens.DesignTokens, preset: camera.CameraPreset) [4]f32 {
    return switch (preset) {
        .side => t.axis_x,
        .top => t.axis_y,
        .front => t.axis_z,
        else => t.text_secondary,
    };
}

/// `r` grown by `dx` / `dy` on each side (generous slider hit areas).
pub fn grow(r: Rect, dx: f32, dy: f32) Rect {
    return .{ .x = r.x - dx, .y = r.y - dy, .w = r.w + dx * 2.0, .h = r.h + dy * 2.0 };
}

/// Pointer `x` as a `[0, 1]` fraction along `track`.
pub fn trackFraction(track: Rect, x: f32) f32 {
    return std.math.clamp((x - track.x) / @max(track.w, 1.0), 0.0, 1.0);
}

pub const DisplayConfig = vk_context.DisplayConfig;

/// Point size slider value: whole pixels in `[point_size_min, point_size_max]`.
pub fn pointSizeFromFraction(t: f32) f32 {
    const lo = DisplayConfig.point_size_min;
    const hi = DisplayConfig.point_size_max;
    return std.math.clamp(@round(lo + (hi - lo) * t), lo, hi);
}

pub fn pointSizeFraction(px: f32) f32 {
    const lo = DisplayConfig.point_size_min;
    const hi = DisplayConfig.point_size_max;
    if (!std.math.isFinite(px)) return 0.0;
    return std.math.clamp((px - lo) / (hi - lo), 0.0, 1.0);
}

/// Line width slider value: 0.5px steps in `[line_width_min, line_width_max]`.
pub fn lineWidthFromFraction(t: f32) f32 {
    const lo = DisplayConfig.line_width_min;
    const hi = DisplayConfig.line_width_max;
    return std.math.clamp(@round((lo + (hi - lo) * t) * 2.0) * 0.5, lo, hi);
}

pub fn lineWidthFraction(px: f32) f32 {
    const lo = DisplayConfig.line_width_min;
    const hi = DisplayConfig.line_width_max;
    if (!std.math.isFinite(px)) return 0.0;
    return std.math.clamp((px - lo) / (hi - lo), 0.0, 1.0);
}

/// Largest valid first row for a list of `total` items showing `visible` rows.
fn clampScroll(offset: usize, total: usize, visible: usize) usize {
    const max_scroll = if (total > visible) total - visible else 0;
    return @min(offset, max_scroll);
}

/// Wheel scrolling shared by the picker and the variable lists
/// (negative `delta_steps` scrolls down, two rows per step).
pub fn scrollBy(offset: usize, delta_steps: f32, total: usize, visible: usize) usize {
    const max_scroll = if (total > visible) total - visible else 0;
    const step: usize = @max(@as(usize, 1), @as(usize, @intFromFloat(@min(@round(@abs(delta_steps) * 2.0), 1000.0))));
    if (delta_steps < 0.0) return @min(max_scroll, offset + step);
    return @min(max_scroll, offset -| step);
}

/// Splits `text` greedily into lines no wider than `max_w` by the
/// `estimateLabelWidth` metric (with an 8% margin). Returns the line count
/// (`1..out.len`); the last line keeps whatever is left.
pub fn wrapByEstimate(text: []const u8, px_size: u16, max_w: f32, out: [][]const u8) usize {
    if (out.len == 0) return 0;
    const em: f32 = @floatFromInt(px_size);
    const limit = max_w * 0.92;
    var count: usize = 0;
    var line_start: usize = 0;
    var w: f32 = 0.0;
    var idx: usize = 0;
    while (idx < text.len) {
        const cp_start = idx;
        const cp = nextUtf8Codepoint(text, &idx);
        const cw: f32 = if (cp < 0x80) em * 0.6 else em;
        if (w + cw > limit and cp_start > line_start and count + 1 < out.len) {
            out[count] = text[line_start..cp_start];
            count += 1;
            line_start = cp_start;
            w = 0.0;
        }
        w += cw;
    }
    out[count] = text[line_start..];
    return count + 1;
}

/// Extension shown after the file name in the export modal: the one
/// `buildOutputPathAlloc` appends, or the `*_frames` folder for PNG sequences.
pub fn exportExtensionHint(name: []const u8, format: export_config.ExportFormat) []const u8 {
    if (format == .png_sequence) return if (std.mem.endsWith(u8, name, "_frames")) "/" else "_frames/";
    if (export_config.hasFormatExtension(name, format)) return "";
    return format.extension();
}

pub fn jpegQualityFromFraction(t: f32) u8 {
    const f = if (std.math.isFinite(t)) std.math.clamp(t, 0.0, 1.0) else 0.0;
    return @intFromFloat(@round(1.0 + f * 99.0));
}

pub fn jpegQualityFraction(q: u8) f32 {
    const v: f32 = @floatFromInt(std.math.clamp(q, 1, 100));
    return (v - 1.0) / 99.0;
}

pub fn crfFromFraction(t: f32, max_crf: u8) u8 {
    const f = if (std.math.isFinite(t)) std.math.clamp(t, 0.0, 1.0) else 0.0;
    return @intFromFloat(@round(f * @as(f32, @floatFromInt(max_crf))));
}

pub fn crfFraction(crf: u8, max_crf: u8) f32 {
    if (max_crf == 0) return 0.0;
    return @as(f32, @floatFromInt(@min(crf, max_crf))) / @as(f32, @floatFromInt(max_crf));
}

/// Layout-time width estimate of a label (CJK = 1 em, ASCII = 0.6 em), so the
/// static hit-test and the renderer agree without rasterizing glyphs.
fn estimateLabelWidth(text: []const u8, px_size: u16) f32 {
    const em: f32 = @floatFromInt(px_size);
    var w: f32 = 0.0;
    var idx: usize = 0;
    while (idx < text.len) {
        const cp = nextUtf8Codepoint(text, &idx);
        w += if (cp < 0x80) em * 0.6 else em;
    }
    return w;
}

/// Width of a picker shortcut button: padding + icon + gap + label.
pub fn shortcutButtonWidth(label: []const u8) f32 {
    return 10.0 + 16.0 + 6.0 + estimateLabelWidth(label, picker_label_px) + 10.0;
}

pub fn optionalIndexEql(a: ?usize, b: ?usize) bool {
    if (a) |av| {
        if (b) |bv| return av == bv;
        return false;
    }
    return b == null;
}

/// Display label of a coloring scalar: `null` = parser default, else `point:name` / `cell:name`.
pub fn scalarChoiceLabel(buf: []u8, state: UiSnapshotState, idx: ?usize) []const u8 {
    const i = idx orelse return "既定（読込時のスカラー）";
    if (i >= state.scalar_choices.len) return "既定（読込時のスカラー）";
    const choice = state.scalar_choices[i];
    return std.fmt.bufPrint(buf, "{s}:{s}", .{ @tagName(choice.domain), choice.name }) catch choice.name;
}

fn timeKindLabel(kind: dataset_sequence.TimeVariableKind) []const u8 {
    return switch (kind) {
        .field_time_value => "FieldData",
        .pvd_timestep => ".pvd",
        .csv_column => "CSV 列",
        .sequence_index => "連番",
    };
}

pub fn timeChoiceLabel(buf: []u8, choice: TimeAxisChoice) []const u8 {
    return std.fmt.bufPrint(buf, "{s}（{s}）", .{ choice.name, timeKindLabel(choice.kind) }) catch choice.name;
}

/// Name of the active time variable, or `"t"` when the host passes no sources.
pub fn activeTimeAxisName(state: UiSnapshotState) []const u8 {
    if (state.active_time_axis < state.time_axis_choices.len) {
        const name = state.time_axis_choices[state.active_time_axis].name;
        if (name.len > 0) return name;
    }
    return "t";
}

pub fn stepFromScrubX(scrub: Rect, x: f32, total_steps: u32) u32 {
    if (total_steps <= 1) return 0;
    const t = std.math.clamp((x - scrub.x) / @max(scrub.w, 1.0), 0.0, 1.0);
    const max_idx: f32 = @floatFromInt(total_steps - 1);
    return @intFromFloat(@round(t * max_idx));
}

/// `LayerRowView.id` at list position `item`, or null when the list changed.
pub fn layerIdAt(state: UiSnapshotState, item: usize) ?u32 {
    if (item >= state.layers.len) return null;
    return state.layers[item].id;
}


// --- File picker: ordering, filtering, badges -------------------------------

fn dot3(a: [3]f32, b: [3]f32) f32 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

pub const nextUtf8Codepoint = text_utf8.nextUtf8Codepoint;

pub fn formatScalarTick(buf: []u8, val: f32) []const u8 {
    if (!std.math.isFinite(val)) return "0.00";
    const abs_v = @abs(val);
    if (abs_v != 0.0 and (abs_v >= 10000.0 or abs_v < 0.01)) {
        return std.fmt.bufPrint(buf, "{e:.2}", .{val}) catch "0";
    }
    if (abs_v >= 100.0) {
        return std.fmt.bufPrint(buf, "{d:.1}", .{val}) catch "0";
    }
    return std.fmt.bufPrint(buf, "{d:.2}", .{val}) catch "0";
}
