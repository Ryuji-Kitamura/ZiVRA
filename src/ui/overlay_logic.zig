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

/// How two neighbouring characters `a` then `b` may be split across lines
/// (`specs/023-ja-wording-wrap/contracts/line-break.md`).
pub const BreakKind = enum { none, weak, strong };

/// Characters that must not start a line (closing brackets, punctuation,
/// small kana and the like; JIS X 4051, narrowed to what the UI shows).
pub fn isLineStartForbidden(cp: u21) bool {
    return switch (cp) {
        ')', ']', '}', ',', '.', ':', ';', '!', '?', '%' => true,
        '、', '。', '，', '．', '・', '：', '；', '？', '！', 'ー', '）', '」', '』', '】', '〕', '〉', '》', '］', '｝', '”', '’' => true,
        'ぁ', 'ぃ', 'ぅ', 'ぇ', 'ぉ', 'っ', 'ゃ', 'ゅ', 'ょ', 'ゎ' => true,
        'ァ', 'ィ', 'ゥ', 'ェ', 'ォ', 'ッ', 'ャ', 'ュ', 'ョ', 'ヮ', 'ヵ', 'ヶ' => true,
        'ゝ', 'ゞ', 'ヽ', 'ヾ', '々', '…' => true,
        else => false,
    };
}

/// Characters that must not end a line (opening brackets).
pub fn isLineEndForbidden(cp: u21) bool {
    return switch (cp) {
        '(', '[', '{', '（', '「', '『', '【', '〔', '〈', '《', '［', '｛', '“', '‘' => true,
        else => false,
    };
}

/// Part of a run of ASCII graphic characters (a word, file name, path,
/// option or number with a unit), which is kept on one line when it fits.
fn isRunChar(cp: u21) bool {
    return cp >= 0x21 and cp <= 0x7e and switch (cp) {
        '(', ')', '[', ']', '{', '}' => false,
        else => true,
    };
}

/// A run may be split after these when it does not fit on one line.
fn isRunSeparator(cp: u21) bool {
    return switch (cp) {
        '/', '\\', '-', '_', '.' => true,
        else => false,
    };
}

pub fn breakKind(a: u21, b: u21) BreakKind {
    if (b == ' ') return .none;
    if (isLineStartForbidden(b) or isLineEndForbidden(a)) return .none;
    if (isRunChar(a) and isRunChar(b)) return if (isRunSeparator(a)) .weak else .none;
    return .strong;
}

/// Splits `text` into lines no wider than `limit`, measuring each character
/// with `ctx.width(bytes)`. A line ends at the last `strong` break that fits,
/// else the last `weak` one, else before the character that overflows; a
/// character wider than `limit` alone gets a line of its own. Returns the
/// line count (`1..out.len`); the last line keeps whatever is left.
pub fn wrapWith(text: []const u8, limit: f32, out: [][]const u8, ctx: anytype) !usize {
    if (out.len == 0) return 0;
    var count: usize = 0;
    var line_start: usize = 0;
    var w: f32 = 0.0;
    var last_strong: ?usize = null;
    var last_weak: ?usize = null;
    var prev: ?u21 = null;
    var idx: usize = 0;
    while (idx < text.len) {
        const cp_start = idx;
        const cp = nextUtf8Codepoint(text, &idx);
        const cw = try ctx.width(text[cp_start..idx]);
        if (prev) |a| {
            if (cp_start > line_start) switch (breakKind(a, cp)) {
                .strong => last_strong = cp_start,
                .weak => last_weak = cp_start,
                .none => {},
            };
        }
        while (w + cw > limit and cp_start > line_start and count + 1 < out.len) {
            const brk = last_strong orelse last_weak orelse cp_start;
            out[count] = text[line_start..brk];
            count += 1;
            line_start = brk;
            // Re-measure what moved to the new line and find its breaks.
            w = 0.0;
            last_strong = null;
            last_weak = null;
            var j = brk;
            var p: ?u21 = null;
            while (j < cp_start) {
                const s = j;
                const c = nextUtf8Codepoint(text, &j);
                if (p) |a| switch (breakKind(a, c)) {
                    .strong => last_strong = s,
                    .weak => last_weak = s,
                    .none => {},
                };
                w += try ctx.width(text[s..j]);
                p = c;
            }
            if (p) |a| {
                if (cp_start > line_start) switch (breakKind(a, cp)) {
                    .strong => last_strong = cp_start,
                    .weak => last_weak = cp_start,
                    .none => {},
                };
            }
        }
        w += cw;
        prev = cp;
    }
    out[count] = text[line_start..];
    return count + 1;
}

const EstimateWidth = struct {
    em: f32,
    pub fn width(self: EstimateWidth, bytes: []const u8) error{}!f32 {
        return if (bytes.len == 1) self.em * 0.6 else self.em;
    }
};

/// Splits `text` into lines no wider than `max_w` by the
/// `estimateLabelWidth` metric (with an 8% margin), following the line-break
/// rules of `wrapWith`. Returns the line count (`1..out.len`); the last line
/// keeps whatever is left.
pub fn wrapByEstimate(text: []const u8, px_size: u16, max_w: f32, out: [][]const u8) usize {
    const ctx = EstimateWidth{ .em = @floatFromInt(px_size) };
    return wrapWith(text, max_w * 0.92, out, ctx) catch unreachable;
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

fn joinLines023(buf: []u8, lines: []const []const u8) []const u8 {
    var n: usize = 0;
    for (lines) |l| {
        @memcpy(buf[n..][0..l.len], l);
        n += l.len;
    }
    return buf[0..n];
}

fn firstCp023(s: []const u8) u21 {
    var i: usize = 0;
    return nextUtf8Codepoint(s, &i);
}

fn lastCp023(s: []const u8) u21 {
    var i: usize = s.len - 1;
    while (i > 0 and (s[i] & 0xC0) == 0x80) i -= 1;
    var j = i;
    return nextUtf8Codepoint(s, &j);
}

// px 10: ASCII 6, other 10; max_w 33 -> limit 30.36 (3 full-width characters).
test "023 FR-006: a closing mark never starts a line" {
    var lines: [8][]const u8 = undefined;
    const text = "あいう、えお";
    const n = wrapByEstimate(text, 10, 33.0, &lines);
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings(text, joinLines023(&buf, lines[0..n]));
    for (lines[1..n]) |l| try std.testing.expect(!isLineStartForbidden(firstCp023(l)));
    try std.testing.expectEqualStrings("あい", lines[0]);
    try std.testing.expectEqualStrings("う、え", lines[1]);
}

test "023 FR-007: an opening bracket never ends a line" {
    var lines: [8][]const u8 = undefined;
    const text = "あい「うえ」";
    const n = wrapByEstimate(text, 10, 33.0, &lines);
    for (lines[0 .. n - 1]) |l| try std.testing.expect(!isLineEndForbidden(lastCp023(l)));
    for (lines[1..n]) |l| try std.testing.expect(!isLineStartForbidden(firstCp023(l)));
    try std.testing.expectEqualStrings("あい", lines[0]);
}

test "023 FR-008: a file name that fits stays on one line" {
    var lines: [8][]const u8 = undefined;
    // max_w 80 -> limit 73.6: "保存先 " is 36, "ffmpeg.exe" is 60.
    const text = "保存先 ffmpeg.exe です";
    const n = wrapByEstimate(text, 10, 80.0, &lines);
    var whole = false;
    for (lines[0..n]) |l| {
        if (std.mem.indexOf(u8, l, "ffmpeg.exe") != null) whole = true;
    }
    try std.testing.expect(whole);
}

test "023 FR-008: a long path breaks after its separators" {
    var lines: [8][]const u8 = undefined;
    const text = "/home/user/data/run01.vtu";
    const n = wrapByEstimate(text, 10, 80.0, &lines);
    try std.testing.expect(n >= 2);
    for (lines[0 .. n - 1]) |l| {
        const c = lastCp023(l);
        try std.testing.expect(c == '/' or c == '.' or c == '_' or c == '-');
    }
    try std.testing.expectEqualStrings("/home/user/", lines[0]);
}

test "023 FR-009: one character wider than the line gets its own line, and out.len caps the count" {
    var lines: [8][]const u8 = undefined;
    try std.testing.expectEqual(@as(usize, 3), wrapByEstimate("あいう", 10, 5.0, &lines));
    var two: [2][]const u8 = undefined;
    const text = "あいうえおかきくけこ";
    const n = wrapByEstimate(text, 10, 33.0, &two);
    try std.testing.expectEqual(@as(usize, 2), n);
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings(text, joinLines023(&buf, two[0..n]));
}

test "023: random texts keep every character, stay within the width and use at most out.len lines" {
    const pieces = [_][]const u8{ "あ", "い", "漢", "、", "。", "「", "」", "（", "）", "ー", "ッ", "a", "b", "f", "/", ".", "-", "_", " ", "1" };
    var prng = std.Random.DefaultPrng.init(0x023);
    const rnd = prng.random();
    var text_buf: [256]u8 = undefined;
    var join_buf: [256]u8 = undefined;
    var round: usize = 0;
    while (round < 2000) : (round += 1) {
        var len: usize = 0;
        const parts = rnd.uintLessThan(usize, 40);
        var k: usize = 0;
        while (k < parts) : (k += 1) {
            const p = pieces[rnd.uintLessThan(usize, pieces.len)];
            @memcpy(text_buf[len..][0..p.len], p);
            len += p.len;
        }
        const text = text_buf[0..len];
        const max_w: f32 = @floatFromInt(5 + rnd.uintLessThan(u32, 120));
        var lines: [16][]const u8 = undefined;
        const n = wrapByEstimate(text, 10, max_w, &lines);
        try std.testing.expect(n >= 1 and n <= lines.len);
        try std.testing.expectEqualStrings(text, joinLines023(&join_buf, lines[0..n]));
        for (lines[0..n], 0..) |l, li| {
            if (li == n - 1 and n == lines.len) break; // the last line keeps the rest
            var w: f32 = 0.0;
            var cps: usize = 0;
            var i: usize = 0;
            while (i < l.len) {
                const s = i;
                _ = nextUtf8Codepoint(l, &i);
                w += if (i - s == 1) 6.0 else 10.0;
                cps += 1;
            }
            try std.testing.expect(w <= max_w * 0.92 or cps <= 1);
            if (li + 1 < n) try std.testing.expect(l.len > 0);
        }
    }
}

/// Whether `line` holds a `strong` or `weak` break after its first character.
fn hasBreak023(line: []const u8) bool {
    var i: usize = 0;
    var prev: ?u21 = null;
    while (i < line.len) {
        const c = nextUtf8Codepoint(line, &i);
        if (prev) |a| {
            if (breakKind(a, c) != .none) return true;
        }
        prev = c;
    }
    return false;
}

/// Number of line breaks in `lines` that go against
/// `specs/023-ja-wording-wrap/contracts/line-break.md` (a forbidden
/// character at a line start or end, or a run split although it fits in
/// `limit` at 0.6 em per character). A break after a line with no `strong`
/// or `weak` break in it is the contract's last resort and is not counted.
fn breakViolations023(lines: []const []const u8, px: u16, limit: f32) usize {
    var bad: usize = 0;
    for (lines, 0..) |l, li| {
        if (li + 1 == lines.len or l.len == 0) continue;
        if (!hasBreak023(l)) continue;
        const next = lines[li + 1];
        if (next.len == 0) continue;
        const a = lastCp023(l);
        const b = firstCp023(next);
        if (isLineStartForbidden(b) or isLineEndForbidden(a)) bad += 1;
        if (isRunChar(a) and isRunChar(b) and !isRunSeparator(a)) {
            // The run around the break: back to its start, on to its end.
            var start = l.len;
            while (start > 0 and l[start - 1] < 0x80 and isRunChar(l[start - 1])) start -= 1;
            var end: usize = 0;
            while (end < next.len and next[end] < 0x80 and isRunChar(next[end])) end += 1;
            const run_w = @as(f32, @floatFromInt((l.len - start) + end)) * @as(f32, @floatFromInt(px)) * 0.6;
            if (run_w <= limit) bad += 1;
        }
    }
    return bad;
}

test "023 SC-001: the GUI texts that wrap break nowhere odd at any width" {
    const help_texts = @import("help_texts.zig");
    const overlay_texts = @import("overlay_texts.zig");
    var texts: [80][]const u8 = undefined;
    var n_texts: usize = 0;
    for (std.enums.values(help_texts.HelpTopic)) |t| {
        texts[n_texts] = help_texts.title(t);
        texts[n_texts + 1] = help_texts.body(t);
        n_texts += 2;
    }
    const others = [_][]const u8{
        overlay_texts.left_no_data_text,
        overlay_texts.welcome_heading_text,
        overlay_texts.welcome_note_text,
        ui_state.fallback_prompt_path_missing_line,
        "保存しました: /home/user/simulation/results/run01_frames/",
        "H.264・H.265 は同梱の ffmpeg に含まれていません。指定した ffmpeg か、PATH にある ffmpeg を使います。",
        "出力の拡張子から形式を決められません: C:\\data\\out.xyz（UnknownOutputExtension）。--format で形式を指定してください。",
    };
    for (others) |o| {
        texts[n_texts] = o;
        n_texts += 1;
    }
    const widths = [_]f32{ 90, 120, 160, 200, 240, 280, 320, 400 };
    var bad: usize = 0;
    for (texts[0..n_texts]) |text| {
        for (widths) |w| {
            var lines: [32][]const u8 = undefined;
            const n = wrapByEstimate(text, 12, w, &lines);
            const v = breakViolations023(lines[0..n], 12, w * 0.92);
            if (v != 0) std.debug.print("023 SC-001: {d} odd break(s) at {d}: {s}\n", .{ v, w, text });
            bad += v;
        }
    }
    try std.testing.expectEqual(@as(usize, 0), bad);
}
