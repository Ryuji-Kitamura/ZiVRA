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
const phrase_break = @import("phrase_break.zig");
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

/// Where `text` may be split between two characters, best last
/// (`specs/023-ja-wording-wrap/contracts/line-break.md`, research R8):
/// `phrase` is a phrase boundary, a break mark or after a space (level 1);
/// `mixed` is between Japanese and ASCII (2); `run_separator` is inside a
/// run of ASCII after a separator (3); `char` is between any other
/// characters that keep the start / end rules (4). At `none`, a line breaks
/// only when no other break fits (level 5).
pub const BreakLevel = enum(u3) {
    none = 0,
    char = 1,
    run_separator = 2,
    mixed = 3,
    phrase = 4,
};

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

/// Characters that count as a unit after a number and a space ("3 行").
fn isJapaneseUnit(cp: u21) bool {
    return switch (cp) {
        '行', '字', '枚', '個', '秒', '分', '回', '倍', '件', 'つ' => true,
        else => false,
    };
}

fn isAsciiLetter(cp: u21) bool {
    return (cp >= 'a' and cp <= 'z') or (cp >= 'A' and cp <= 'Z');
}

/// Byte offset of the code point that ends at `end` (> 0).
fn prevCodepointStart(s: []const u8, end: usize) usize {
    var i = end - 1;
    while (i > 0 and (s[i] & 0xC0) == 0x80 and end - i < 4) i -= 1;
    return i;
}

/// The level of a break right before the code point at byte `pos` of `text`.
/// Marks between the two characters are skipped: a join mark forbids the
/// break, a break mark makes it level 1.
pub fn breakLevelAt(text: []const u8, pos: usize) BreakLevel {
    if (pos == 0 or pos >= text.len) return .none;
    var j = pos;
    const b = nextUtf8Codepoint(text, &j);
    if (phrase_break.isMark(b)) return .none;
    var has_break_mark = false;
    var has_join_mark = false;
    var a: ?u21 = null;
    var a_start = pos;
    while (a_start > 0) {
        a_start = prevCodepointStart(text, a_start);
        var k = a_start;
        const c = nextUtf8Codepoint(text, &k);
        if (c == phrase_break.break_mark) {
            has_break_mark = true;
        } else if (c == phrase_break.join_mark) {
            has_join_mark = true;
        } else {
            a = c;
            break;
        }
    }
    const prev = a orelse return .none;
    if (has_join_mark or b == ' ') return .none;
    if (isLineStartForbidden(b) or isLineEndForbidden(prev)) return .none;
    if (isRunChar(prev) and isRunChar(b)) return if (isRunSeparator(prev)) .run_separator else .none;
    // "3行": a number, then a Japanese unit with no space (spec edge cases).
    if (prev >= '0' and prev <= '9' and isJapaneseUnit(b)) return .none;
    if (prev == ' ' and a_start > 0) {
        // "30 fps", "3 行": a number, one space, then a unit (research R11).
        var k = prevCodepointStart(text, a_start);
        const d = nextUtf8Codepoint(text, &k);
        if (d >= '0' and d <= '9' and (isAsciiLetter(b) or isJapaneseUnit(b))) return .none;
    }
    if (has_break_mark or prev == ' ') return .phrase;
    if (phrase_break.isPhraseBoundary(text, pos)) return .phrase;
    if (isRunChar(prev) != isRunChar(b)) return .mixed;
    return .char;
}

/// The latest break of each level on the current line.
const Breaks = struct {
    last: [5]?usize = .{ null, null, null, null, null },

    fn note(self: *Breaks, level: BreakLevel, pos: usize) void {
        if (level != .none) self.last[@intFromEnum(level)] = pos;
    }

    /// The latest break of the best level, if any.
    fn best(self: Breaks) ?usize {
        var l: usize = 4;
        while (l > 0) : (l -= 1) {
            if (self.last[l]) |p| return p;
        }
        return null;
    }
};

/// Splits `text` into lines no wider than `limit`, measuring each character
/// with `ctx.width(bytes)`. A line ends at the latest break of the best
/// `BreakLevel` on it, else before the character that overflows; a
/// character wider than `limit` alone gets a line of its own. Returns the
/// line count (`1..out.len`); the last line keeps whatever is left.
pub fn wrapWith(text: []const u8, limit: f32, out: [][]const u8, ctx: anytype) !usize {
    if (out.len == 0) return 0;
    var count: usize = 0;
    var line_start: usize = 0;
    var w: f32 = 0.0;
    var breaks: Breaks = .{};
    var idx: usize = 0;
    while (idx < text.len) {
        const cp_start = idx;
        _ = nextUtf8Codepoint(text, &idx);
        const cw = try ctx.width(text[cp_start..idx]);
        if (cp_start > line_start) breaks.note(breakLevelAt(text, cp_start), cp_start);
        while (w + cw > limit and cp_start > line_start and count + 1 < out.len) {
            const brk = breaks.best() orelse cp_start;
            out[count] = text[line_start..brk];
            count += 1;
            line_start = brk;
            // Re-measure what moved to the new line and find its breaks.
            w = 0.0;
            breaks = .{};
            var j = brk;
            while (j < cp_start) {
                const s = j;
                _ = nextUtf8Codepoint(text, &j);
                if (s > line_start) breaks.note(breakLevelAt(text, s), s);
                w += try ctx.width(text[s..j]);
            }
            if (cp_start > line_start) breaks.note(breakLevelAt(text, cp_start), cp_start);
        }
        w += cw;
    }
    out[count] = text[line_start..];
    return count + 1;
}

const EstimateWidth = struct {
    em: f32,
    pub fn width(self: EstimateWidth, bytes: []const u8) error{}!f32 {
        if (std.mem.eql(u8, bytes, "\u{200B}") or std.mem.eql(u8, bytes, "\u{2060}")) return 0.0;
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
        // The break and join marks take no width (023 FR-013).
        if (cp == 0x200B or cp == 0x2060) continue;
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
    // "、" ends a phrase, so the line breaks after it (level 1 over level 4).
    try std.testing.expectEqualStrings("う、", lines[1]);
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

// px 10: ASCII 6, other 10. max_w 66 -> limit 60.72 (6 full-width characters).
test "023 FR-012: Japanese text breaks at the last phrase boundary that fits" {
    var lines: [8][]const u8 = undefined;
    const n = wrapByEstimate("書き出す画像の幅と高さです。", 10, 66.0, &lines);
    try std.testing.expect(n >= 2);
    try std.testing.expectEqualStrings("書き出す", lines[0]);
}

test "023 FR-013: a break mark is a place to break" {
    var lines: [8][]const u8 = undefined;
    _ = wrapByEstimate("書き出す画\u{200B}像の幅と", 10, 66.0, &lines);
    try std.testing.expectEqualStrings("書き出す画\u{200B}", lines[0]);
}

test "023 FR-013: no break next to a join mark, and the join mark wins over a break mark" {
    var lines: [8][]const u8 = undefined;
    _ = wrapByEstimate("書き出す\u{2060}画像の幅と", 10, 66.0, &lines);
    try std.testing.expectEqualStrings("書き出す\u{2060}画像", lines[0]);
    _ = wrapByEstimate("書き出す\u{200B}\u{2060}画像の幅と", 10, 66.0, &lines);
    try std.testing.expectEqualStrings("書き出す\u{200B}\u{2060}画像", lines[0]);
}

// max_w 55 -> limit 50.6: "幅は 30 f" is 50 wide.
test "023 research R11: a number and its unit stay together" {
    var lines: [8][]const u8 = undefined;
    _ = wrapByEstimate("幅は 30 fps です", 10, 55.0, &lines);
    try std.testing.expectEqualStrings("幅は ", lines[0]);
    try std.testing.expect(std.mem.startsWith(u8, lines[1], "30 fps"));
    _ = wrapByEstimate("最大は 3 行まで", 10, 55.0, &lines);
    try std.testing.expectEqualStrings("最大は ", lines[0]);
    try std.testing.expect(std.mem.startsWith(u8, lines[1], "3 行"));
}

// max_w 44 -> limit 40.48: "最大3" is 36 wide, "最大3行" is 46.
test "023 spec edge case: a number and its unit stay together without a space too" {
    var lines: [8][]const u8 = undefined;
    _ = wrapByEstimate("最大3行まで", 10, 44.0, &lines);
    try std.testing.expectEqualStrings("最大", lines[0]);
    try std.testing.expect(std.mem.startsWith(u8, lines[1], "3行"));
}

test "023: random texts keep every character, stay within the width and use at most out.len lines" {
    const pieces = [_][]const u8{ "あ", "い", "漢", "、", "。", "「", "」", "（", "）", "ー", "ッ", "a", "b", "f", "/", ".", "-", "_", " ", "1", "行", "\u{200B}", "\u{2060}", "書き出す", "画像の" };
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
                const c = nextUtf8Codepoint(l, &i);
                if (phrase_break.isMark(c)) continue;
                w += if (i - s == 1) 6.0 else 10.0;
                cps += 1;
            }
            try std.testing.expect(w <= max_w * 0.92 or cps <= 1);
            if (li + 1 < n) try std.testing.expect(l.len > 0);
        }
        // contracts "守ること" 7・8: no break on a line is better than the one
        // the line ends at, and a level-5 break (`none`, e.g. next to a join
        // mark) is taken only when the line has no break of a level.
        var line_start: usize = 0;
        for (lines[0 .. n - 1]) |l| {
            const brk = line_start + l.len;
            const level = breakLevelAt(text, brk);
            var q = line_start;
            while (q < brk) {
                const qs = q;
                _ = nextUtf8Codepoint(text, &q);
                if (qs > line_start) try std.testing.expect(@intFromEnum(breakLevelAt(text, qs)) <= @intFromEnum(level));
            }
            line_start = brk;
        }
    }
}

/// Whether the line `text[start..end]` has a break of a level after its
/// first character (the levels are read in the whole `text`).
fn hasLevelBreak023(text: []const u8, start: usize, end: usize) bool {
    var i = start;
    while (i < end) {
        const s = i;
        _ = nextUtf8Codepoint(text, &i);
        if (s > start and breakLevelAt(text, s) != .none) return true;
    }
    return false;
}

/// Number of line breaks in `lines` (slices of `text`) that go against
/// `specs/023-ja-wording-wrap/contracts/line-break.md`: a break at a place
/// of no level (level 5) although the line has a break of a level, a
/// forbidden character at a line start or end, or a run split although it
/// fits in `limit` at 0.6 em per character.
fn breakViolations023(text: []const u8, lines: []const []const u8, px: u16, limit: f32) usize {
    var bad: usize = 0;
    for (lines, 0..) |l, li| {
        if (li + 1 == lines.len or l.len == 0) continue;
        const start = @intFromPtr(l.ptr) - @intFromPtr(text.ptr);
        const brk = start + l.len;
        if (!hasLevelBreak023(text, start, brk)) continue;
        if (breakLevelAt(text, brk) == .none) bad += 1;
        const next = lines[li + 1];
        if (next.len == 0) continue;
        const a = lastCp023(l);
        const b = firstCp023(next);
        if (isLineStartForbidden(b) or isLineEndForbidden(a)) bad += 1;
        if (isRunChar(a) and isRunChar(b)) {
            // The run around the break: back to its start, on to its end.
            var rs = l.len;
            while (rs > 0 and l[rs - 1] < 0x80 and isRunChar(l[rs - 1])) rs -= 1;
            var re: usize = 0;
            while (re < next.len and next[re] < 0x80 and isRunChar(next[re])) re += 1;
            const run_w = @as(f32, @floatFromInt((l.len - rs) + re)) * @as(f32, @floatFromInt(px)) * 0.6;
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
            const v = breakViolations023(text, lines[0..n], 12, w * 0.92);
            if (v != 0) std.debug.print("023 SC-001: {d} odd break(s) at {d}: {s}\n", .{ v, w, text });
            bad += v;
        }
    }
    try std.testing.expectEqual(@as(usize, 0), bad);
}

test "023 FR-013: estimateLabelWidth and the wrap estimate give the marks no width" {
    try std.testing.expectEqual(estimateLabelWidth("書き出す画像", 12), estimateLabelWidth("書き出す\u{2060}画\u{200B}像", 12));
    const e = EstimateWidth{ .em = 12.0 };
    try std.testing.expectEqual(@as(f32, 0.0), try e.width("\u{200B}"));
    try std.testing.expectEqual(@as(f32, 0.0), try e.width("\u{2060}"));
}

/// The GUI texts written in the code that wrap (023 SC-007), with their marks.
fn wrappedGuiTexts023(buf: [][]const u8) usize {
    const help_texts = @import("help_texts.zig");
    const overlay_texts = @import("overlay_texts.zig");
    var n: usize = 0;
    for (std.enums.values(help_texts.HelpTopic)) |t| {
        buf[n] = help_texts.title(t);
        buf[n + 1] = help_texts.body(t);
        n += 2;
    }
    var reason_buf: [64]u8 = undefined;
    const fixed = [_][]const u8{
        overlay_texts.left_no_data_text,
        overlay_texts.welcome_heading_text,
        overlay_texts.welcome_note_text,
        ui_state.fallback_prompt_path_missing_line,
        ui_state.fallbackPromptReasonText(&reason_buf, .{ .reason = .ffmpeg_not_found, .codec = .h264 }),
        ui_state.fallbackPromptReasonText(&reason_buf, .{ .reason = .ffmpeg_failed, .codec = .h264 }),
        // `StudioOverlay.emitExportPanel` shows it for WebM.
        "WebM では VP9・AV1 だけを選べます",
        export_config.codecWarning(.mp4, .h264).?,
    };
    for (fixed) |f| {
        buf[n] = f;
        n += 1;
    }
    return n;
}

/// `text` without its marks, with `|` at each phrase boundary that is left
/// after the marks: a break mark adds one, a join mark removes one.
fn phrasesAfterMarks023(out: []u8, text: []const u8) []const u8 {
    var n: usize = 0;
    var i: usize = 0;
    var pending_break = false;
    var pending_join = false;
    var started = false;
    while (i < text.len) {
        const s = i;
        const c = nextUtf8Codepoint(text, &i);
        if (c == phrase_break.break_mark) {
            pending_break = true;
            continue;
        }
        if (c == phrase_break.join_mark) {
            pending_join = true;
            continue;
        }
        if (started and !pending_join and (pending_break or phrase_break.isPhraseBoundary(text, s))) {
            out[n] = '|';
            n += 1;
        }
        @memcpy(out[n..][0 .. i - s], text[s..i]);
        n += i - s;
        started = true;
        pending_break = false;
        pending_join = false;
    }
    return out[0..n];
}

test "023 SC-007: every wrapped GUI text is in phrases_ja.txt, before and after its marks" {
    var texts: [96][]const u8 = undefined;
    const n = wrappedGuiTexts023(&texts);
    var found: usize = 0;
    for (texts[0..n]) |text| {
        var strip_buf: [512]u8 = undefined;
        const plain = phrase_break.stripMarks(&strip_buf, text);
        var lines = std.mem.splitScalar(u8, @embedFile("testdata/phrases_ja.txt"), '\n');
        const row = while (lines.next()) |line| {
            if (line.len == 0 or line[0] == '#') continue;
            var cols = std.mem.splitScalar(u8, line, '\t');
            const official = cols.first();
            var joined: [512]u8 = undefined;
            var m: usize = 0;
            for (official) |ch| if (ch != '|') {
                joined[m] = ch;
                m += 1;
            };
            if (std.mem.eql(u8, joined[0..m], plain)) break line;
        } else {
            std.debug.print("023 SC-007: not in phrases_ja.txt: {s}\n", .{plain});
            return error.TestUnexpectedResult;
        };
        var cols = std.mem.splitScalar(u8, row, '\t');
        _ = cols.first();
        var seg_buf: [768]u8 = undefined;
        try std.testing.expectEqualStrings(cols.next().?, phrasesAfterMarks023(&seg_buf, text));
        found += 1;
    }
    try std.testing.expectEqual(n, found);
}
