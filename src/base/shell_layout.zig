//! Window regions of the studio shell (`011-ui-redesign`, `data-model.md` 1):
//! menu bar, toolbar, left / right panels, the 3D scene area and the status bar,
//! and their rounding to physical pixel rects (`contracts/screen-layout.md` 2・4).
//! Pure: depends only on `std`.
//!
//! - `computeShell`: logical regions from the window size, UI scale and panel state.
//! - `sceneRectPx`: physical rect of the 3D scene area (viewport, scissor,
//!   aspect, panes, "3D 表示の大きさ" export).
//! - `sceneVisibleRectPx`: physical rect of the visible part of the scene
//!   (overlays drawn on top of the 3D view).
//!
//! - `rectPx`: the rounding of `contracts/screen-layout.md` 4 for any region.

const std = @import("std");

/// Rect in logical pixels (same fields as `studio_overlay.Rect`).
pub const Rect = struct {
    x: f32,
    y: f32,
    w: f32,
    h: f32,

    pub fn contains(self: Rect, px: f32, py: f32) bool {
        return px >= self.x and px <= self.x + self.w and py >= self.y and py <= self.y + self.h;
    }
};

/// Rect in physical pixels. `w` and `h` are at least 1.
pub const PixelRect = struct {
    x: u32,
    y: u32,
    w: u32,
    h: u32,
};

/// Inputs of `computeShell` (`data-model.md` 1.1).
pub const ShellInput = struct {
    /// Physical window size (swapchain extent).
    width_px: u32,
    height_px: u32,
    /// UI scale (`UI-025`), already clamped by the host.
    ui_scale: f32,
    left_open: bool = true,
    right_open: bool = true,
    /// Data is loaded and the common timeline has 2 or more steps.
    timeline_shown: bool = false,
};

/// Regions in logical pixels (`data-model.md` 1.2).
pub const ShellLayout = struct {
    /// Physical window size copied from `ShellInput`; `sceneRectPx` and
    /// `sceneVisibleRectPx` clip to it (`contracts/screen-layout.md` 4).
    width_px: u32,
    height_px: u32,
    menu_bar: Rect,
    toolbar: Rect,
    /// `null` when the left panel is closed.
    left_panel: ?Rect,
    /// `null` when the right panel is closed. Overlaps the right edge of `scene`.
    right_panel: ?Rect,
    /// 3D scene area. Changes only with the left panel.
    scene: Rect,
    /// `scene` minus the right panel.
    scene_visible: Rect,
    /// `null` when the playback bar is hidden.
    timeline: ?Rect,
    timeline_compact: bool,
    status_bar: Rect,
    toolbar_compact: bool,
};

pub const menu_bar_h: f32 = 28.0;
pub const toolbar_h: f32 = 44.0;
pub const status_bar_h: f32 = 24.0;
/// Panel width `clamp((logical width - 320) / 2, panel_min_w, panel_max_w)`.
pub const panel_min_w: f32 = 200.0;
pub const panel_max_w: f32 = 260.0;
/// Minimum visible scene width kept by the panel width formula (FR-025).
pub const scene_min_visible_w: f32 = 320.0;
/// Toolbar shows icons only below this logical width (FR-025).
pub const toolbar_compact_below_w: f32 = 800.0;
/// Playback bar: compact form below this visible width (`research.md` 10).
pub const timeline_compact_below_w: f32 = 470.0;
pub const timeline_h: f32 = 68.0;
pub const timeline_compact_h: f32 = 88.0;
pub const timeline_max_w: f32 = 720.0;
pub const timeline_min_w: f32 = 288.0;
/// Gap between the playback bar and the bottom of `scene_visible`.
pub const timeline_bottom_gap: f32 = 14.0;
/// Horizontal margin subtracted from the visible width for the playback bar.
const timeline_side_margin: f32 = 32.0;

/// Regions of `contracts/screen-layout.md` 1・2 on the logical window
/// (`width_px / ui_scale` x `height_px / ui_scale`).
pub fn computeShell(input: ShellInput) ShellLayout {
    const s = validScale(input.ui_scale);
    const sw: f32 = @as(f32, @floatFromInt(@max(input.width_px, 1))) / s;
    const sh: f32 = @as(f32, @floatFromInt(@max(input.height_px, 1))) / s;

    const pw = panelWidth(sw);
    const top = menu_bar_h + toolbar_h;
    const status_y = sh - status_bar_h;
    const middle_h = @max(0.0, status_y - top);

    const scene_x: f32 = if (input.left_open) pw else 0.0;
    const scene = Rect{ .x = scene_x, .y = top, .w = @max(0.0, sw - scene_x), .h = middle_h };
    const right_w: f32 = if (input.right_open) pw else 0.0;
    const scene_visible = Rect{ .x = scene.x, .y = scene.y, .w = @max(0.0, scene.w - right_w), .h = scene.h };

    const timeline_compact = scene_visible.w < timeline_compact_below_w;
    const timeline: ?Rect = if (input.timeline_shown) blk: {
        const tl_w = @max(timeline_min_w, @min(timeline_max_w, scene_visible.w - timeline_side_margin));
        const tl_h = if (timeline_compact) timeline_compact_h else timeline_h;
        break :blk .{
            .x = scene_visible.x + (scene_visible.w - tl_w) * 0.5,
            .y = scene_visible.y + scene_visible.h - timeline_bottom_gap - tl_h,
            .w = tl_w,
            .h = tl_h,
        };
    } else null;

    return .{
        .width_px = input.width_px,
        .height_px = input.height_px,
        .menu_bar = .{ .x = 0.0, .y = 0.0, .w = sw, .h = menu_bar_h },
        .toolbar = .{ .x = 0.0, .y = menu_bar_h, .w = sw, .h = toolbar_h },
        .left_panel = if (input.left_open) Rect{ .x = 0.0, .y = top, .w = pw, .h = middle_h } else null,
        .right_panel = if (input.right_open) Rect{ .x = sw - pw, .y = top, .w = pw, .h = middle_h } else null,
        .scene = scene,
        .scene_visible = scene_visible,
        .timeline = timeline,
        .timeline_compact = timeline_compact,
        .status_bar = .{ .x = 0.0, .y = status_y, .w = sw, .h = status_bar_h },
        .toolbar_compact = sw < toolbar_compact_below_w,
    };
}

/// Physical rect of `layout.scene`: viewport, scissor, aspect, panes and the
/// "3D 表示の大きさ" export size (`research.md` 2).
pub fn sceneRectPx(layout: ShellLayout, ui_scale: f32) PixelRect {
    return rectPx(layout, layout.scene, ui_scale);
}

/// Physical rect of `layout.scene_visible`: where overlays on the 3D view go.
pub fn sceneVisibleRectPx(layout: ShellLayout, ui_scale: f32) PixelRect {
    return rectPx(layout, layout.scene_visible, ui_scale);
}

/// Physical rect of a logical rect `r` of `layout` (`contracts/screen-layout.md` 4):
/// edges `round(edge * ui_scale)`, clipped to the physical window, `w` and `h`
/// at least 1. The rect stays inside the window even when the window is
/// smaller than the region (FR-027).
pub fn rectPx(layout: ShellLayout, r: Rect, ui_scale: f32) PixelRect {
    const s = validScale(ui_scale);
    const win_w = @max(layout.width_px, 1);
    const win_h = @max(layout.height_px, 1);
    const x0 = @min(roundEdge(r.x, s, win_w), win_w - 1);
    const x1 = roundEdge(r.x + r.w, s, win_w);
    const y0 = @min(roundEdge(r.y, s, win_h), win_h - 1);
    const y1 = roundEdge(r.y + r.h, s, win_h);
    return .{
        .x = x0,
        .y = y0,
        .w = if (x1 > x0) x1 - x0 else 1,
        .h = if (y1 > y0) y1 - y0 else 1,
    };
}

/// Left and right panel width on a logical width `sw` (`contracts/screen-layout.md` 2.1).
/// Snapped to 1/64 logical px so that `panel + (sw - panel)` adds back to `sw`
/// exactly in `f32` and adjacent regions round to the same physical edge
/// (the snap moves an edge by less than 0.008 logical px).
fn panelWidth(sw: f32) f32 {
    const raw = std.math.clamp((sw - scene_min_visible_w) * 0.5, panel_min_w, panel_max_w);
    return @round(raw * 64.0) / 64.0;
}

/// `round(v * s)` clamped to `0..limit`.
fn roundEdge(v: f32, s: f32, limit: u32) u32 {
    const p = @round(v * s);
    if (!(p > 0.0)) return 0;
    const lim: f32 = @floatFromInt(limit);
    if (p >= lim) return limit;
    return @intFromFloat(p);
}

/// The host passes a clamped scale; a non-finite or non-positive value
/// (never sent) falls back to 1.0 so that nothing divides by zero.
fn validScale(ui_scale: f32) f32 {
    return if (std.math.isFinite(ui_scale) and ui_scale > 0.0) ui_scale else 1.0;
}

test "shell_layout declarations compile and pixel rects are at least 1x1" {
    const layout = computeShell(.{ .width_px = 0, .height_px = 0, .ui_scale = 1.0 });
    const scene = sceneRectPx(layout, 1.0);
    const visible = sceneVisibleRectPx(layout, 1.0);
    try std.testing.expect(scene.w >= 1 and scene.h >= 1);
    try std.testing.expect(visible.w >= 1 and visible.h >= 1);
    try std.testing.expect(layout.scene.contains(layout.scene.x, layout.scene.y));
}

// ---------------------------------------------------------------------------
// T023: regions, panel open / close, rounding to physical pixels and the
// small-window rules (FR-001, FR-025..FR-027, SC-011-2, SC-011-11).
// ---------------------------------------------------------------------------

const test_scales = [_]f32{ 1.0, 1.25, 1.5, 2.0 };
/// Logical sizes of SC-011-2.
const test_logical_sizes = [_][2]u32{ .{ 1280, 720 }, .{ 800, 600 }, .{ 960, 540 } };

fn testInput(logical_w: u32, logical_h: u32, scale: f32, left_open: bool, right_open: bool) ShellInput {
    const s: f64 = scale;
    return .{
        .width_px = @intFromFloat(@round(@as(f64, @floatFromInt(logical_w)) * s)),
        .height_px = @intFromFloat(@round(@as(f64, @floatFromInt(logical_h)) * s)),
        .ui_scale = scale,
        .left_open = left_open,
        .right_open = right_open,
    };
}

fn expectRectApprox(want_x: f32, want_y: f32, want_w: f32, want_h: f32, got: Rect) !void {
    const tol: f32 = 0.001;
    try std.testing.expectApproxEqAbs(want_x, got.x, tol);
    try std.testing.expectApproxEqAbs(want_y, got.y, tol);
    try std.testing.expectApproxEqAbs(want_w, got.w, tol);
    try std.testing.expectApproxEqAbs(want_h, got.h, tol);
}

fn rectsOverlap(a: Rect, b: Rect) bool {
    return a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h;
}

fn insideWindow(r: Rect, sw: f32, sh: f32) bool {
    const tol: f32 = 0.001;
    return r.x >= -tol and r.y >= -tol and r.x + r.w <= sw + tol and r.y + r.h <= sh + tol;
}

test "shell_layout (T023, green in T029, SC-011-11): sizes of contracts/screen-layout.md 2.2 with both panels open" {
    const Case = struct { w: u32, h: u32, panel_w: f32, scene: [2]f32, visible: [2]f32 };
    const cases = [_]Case{
        .{ .w = 800, .h = 600, .panel_w = 240, .scene = .{ 560, 504 }, .visible = .{ 320, 504 } },
        .{ .w = 960, .h = 540, .panel_w = 260, .scene = .{ 700, 444 }, .visible = .{ 440, 444 } },
        .{ .w = 1280, .h = 720, .panel_w = 260, .scene = .{ 1020, 624 }, .visible = .{ 760, 624 } },
    };
    for (cases) |c| {
        const lay = computeShell(testInput(c.w, c.h, 1.0, true, true));
        const sw: f32 = @floatFromInt(c.w);
        const sh: f32 = @floatFromInt(c.h);
        try expectRectApprox(0, 0, sw, 28, lay.menu_bar);
        try expectRectApprox(0, 28, sw, 44, lay.toolbar);
        try expectRectApprox(0, 72, c.panel_w, c.scene[1], (lay.left_panel orelse return error.TestUnexpectedNull));
        try expectRectApprox(c.panel_w, 72, c.scene[0], c.scene[1], lay.scene);
        try expectRectApprox(c.panel_w, 72, c.visible[0], c.visible[1], lay.scene_visible);
        try expectRectApprox(sw - c.panel_w, 72, c.panel_w, c.scene[1], (lay.right_panel orelse return error.TestUnexpectedNull));
        try expectRectApprox(0, sh - 24, sw, 24, lay.status_bar);
    }
}

test "shell_layout (T023, green in T029, SC-011-11): the left panel changes scene, the right panel only scene_visible" {
    const both = computeShell(testInput(1280, 720, 1.0, true, true));
    const no_left = computeShell(testInput(1280, 720, 1.0, false, true));
    const no_right = computeShell(testInput(1280, 720, 1.0, true, false));
    const none = computeShell(testInput(1280, 720, 1.0, false, false));
    const panel_w: f32 = 260;

    // Left panel: scene grows by the panel width; right panel: scene is unchanged.
    try std.testing.expect(no_left.left_panel == null);
    try std.testing.expect(none.left_panel == null);
    try expectRectApprox(0, 72, 1280, 624, no_left.scene);
    try expectRectApprox(0, 72, 1280, 624, none.scene);
    try std.testing.expectEqual(both.scene, no_right.scene);
    try std.testing.expectEqual(no_left.scene, none.scene);

    // Right panel: only scene_visible grows by the panel width.
    try std.testing.expect(no_right.right_panel == null);
    try std.testing.expect(none.right_panel == null);
    try std.testing.expectApproxEqAbs(both.scene_visible.w + panel_w, no_right.scene_visible.w, 0.001);
    try std.testing.expectEqual(no_right.scene, no_right.scene_visible);
    try std.testing.expectEqual(none.scene, none.scene_visible);
    try expectRectApprox(260, 72, 760, 624, both.scene_visible);
    try expectRectApprox(0, 72, 1020, 624, no_left.scene_visible);

    // The open panel keeps its width when the other one closes.
    try expectRectApprox(1280 - panel_w, 72, panel_w, 624, (no_left.right_panel orelse return error.TestUnexpectedNull));
    try expectRectApprox(0, 72, panel_w, 624, (no_right.left_panel orelse return error.TestUnexpectedNull));

    // Physical scene rect does not change with the right panel (SC-011-11).
    for (test_scales) |s| {
        const a = computeShell(testInput(1280, 720, s, true, true));
        const b = computeShell(testInput(1280, 720, s, true, false));
        try std.testing.expectEqual(sceneRectPx(a, s), sceneRectPx(b, s));
        try std.testing.expect(sceneVisibleRectPx(b, s).w > sceneVisibleRectPx(a, s).w);
    }
}

test "shell_layout (T023, green in T029, FR-026): physical rects round per contracts 4 and adjacent regions leave no gap or overlap" {
    for (test_logical_sizes) |size| {
        for (test_scales) |s| {
            for ([_]bool{ true, false }) |left| {
                for ([_]bool{ true, false }) |right| {
                    const input = testInput(size[0], size[1], s, left, right);
                    const lay = computeShell(input);
                    const menu = rectPx(lay, lay.menu_bar, s);
                    const tool = rectPx(lay, lay.toolbar, s);
                    const scene = sceneRectPx(lay, s);
                    const visible = sceneVisibleRectPx(lay, s);
                    const status = rectPx(lay, lay.status_bar, s);
                    for ([_]PixelRect{ menu, tool, scene, visible, status }) |p| {
                        try std.testing.expect(p.w >= 1 and p.h >= 1);
                        try std.testing.expect(p.x + p.w <= input.width_px);
                        try std.testing.expect(p.y + p.h <= input.height_px);
                    }
                    try std.testing.expectEqual(scene, rectPx(lay, lay.scene, s));
                    try std.testing.expectEqual(visible, rectPx(lay, lay.scene_visible, s));
                    // Rows: menu | toolbar | middle | status, top to bottom, edge to edge.
                    try std.testing.expectEqual(@as(u32, 0), menu.y);
                    try std.testing.expectEqual(menu.y + menu.h, tool.y);
                    try std.testing.expectEqual(tool.y + tool.h, scene.y);
                    try std.testing.expectEqual(scene.y + scene.h, status.y);
                    try std.testing.expectEqual(input.height_px, status.y + status.h);
                    try std.testing.expectEqual(input.width_px, scene.x + scene.w);
                    try std.testing.expectEqual(scene.x, visible.x);
                    try std.testing.expectEqual(scene.h, visible.h);
                    if (lay.left_panel) |lp| {
                        const lpx = rectPx(lay, lp, s);
                        try std.testing.expectEqual(@as(u32, 0), lpx.x);
                        try std.testing.expectEqual(lpx.x + lpx.w, scene.x);
                        try std.testing.expectEqual(scene.y, lpx.y);
                        try std.testing.expectEqual(scene.h, lpx.h);
                    } else {
                        try std.testing.expectEqual(@as(u32, 0), scene.x);
                    }
                    if (lay.right_panel) |rp| {
                        const rpx = rectPx(lay, rp, s);
                        try std.testing.expectEqual(visible.x + visible.w, rpx.x);
                        try std.testing.expectEqual(input.width_px, rpx.x + rpx.w);
                    } else {
                        try std.testing.expectEqual(scene, visible);
                    }
                }
            }
        }
    }
}

test "shell_layout (T023, green in T029, FR-026): rounding of contracts 4 on fractional edges" {
    // Odd physical widths put the left panel edge on a fractional physical pixel.
    for ([_]f32{ 1.25, 1.5 }) |s| {
        var w: u32 = 1001;
        while (w <= 1011) : (w += 1) {
            const h: u32 = 751;
            const lay = computeShell(.{ .width_px = w, .height_px = h, .ui_scale = s });
            const sh = @as(f32, @floatFromInt(h)) / s;
            const scene = sceneRectPx(lay, s);
            const x0: u32 = @intFromFloat(@round(lay.scene.x * s));
            const y0: u32 = @intFromFloat(@round(72.0 * s));
            const y1: u32 = @intFromFloat(@round((sh - 24.0) * s));
            try std.testing.expectEqual(x0, scene.x);
            try std.testing.expectEqual(w - x0, scene.w);
            try std.testing.expectEqual(y0, scene.y);
            try std.testing.expectEqual(y1 - y0, scene.h);
            const lp = rectPx(lay, (lay.left_panel orelse return error.TestUnexpectedNull), s);
            try std.testing.expectEqual(x0, lp.w);
        }
    }
}

test "shell_layout (T023, green in T029, SC-011-2, FR-025): 12 cases at logical 800x600 and up keep regions apart and scene_visible >= 320x240" {
    for (test_logical_sizes) |size| {
        for (test_scales) |s| {
            const lay = computeShell(testInput(size[0], size[1], s, true, true));
            const sw: f32 = @floatFromInt(size[0]);
            const sh: f32 = @floatFromInt(size[1]);
            try std.testing.expect(lay.scene_visible.w >= 320.0 - 0.001);
            try std.testing.expect(lay.scene_visible.h >= 240.0 - 0.001);
            const parts = [_]Rect{ lay.menu_bar, lay.toolbar, (lay.left_panel orelse return error.TestUnexpectedNull), lay.scene, lay.status_bar };
            for (parts, 0..) |a, i| {
                try std.testing.expect(insideWindow(a, sw, sh));
                for (parts[i + 1 ..]) |b| try std.testing.expect(!rectsOverlap(a, b));
            }
            const rp = (lay.right_panel orelse return error.TestUnexpectedNull);
            try std.testing.expect(insideWindow(rp, sw, sh));
            try std.testing.expectApproxEqAbs(lay.scene.x + lay.scene.w, rp.x + rp.w, 0.001);
            try std.testing.expectApproxEqAbs(lay.scene.y, rp.y, 0.001);
            try std.testing.expectApproxEqAbs(lay.scene.h, rp.h, 0.001);
            try std.testing.expect(!rectsOverlap(lay.scene_visible, rp));
        }
    }
}

test "shell_layout (T023, green in T029): timeline_compact switches at a visible width of 470" {
    // Both panels open, logical width >= 840: panel_w = 260, visible = width - 520.
    const wide = computeShell(.{ .width_px = 990, .height_px = 600, .ui_scale = 1.0, .timeline_shown = true });
    const narrow = computeShell(.{ .width_px = 989, .height_px = 600, .ui_scale = 1.0, .timeline_shown = true });
    try std.testing.expectApproxEqAbs(@as(f32, 470), wide.scene_visible.w, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 469), narrow.scene_visible.w, 0.001);
    try std.testing.expect(!wide.timeline_compact);
    try std.testing.expect(narrow.timeline_compact);

    // Playback bar: 14 above the bottom of scene_visible, centered, width min(720, visible - 32) (>= 288).
    const tw = (wide.timeline orelse return error.TestUnexpectedNull);
    try expectRectApprox(260 + (470 - 438) / 2.0, 72 + 504 - 14 - 68, 438, 68, tw);
    const tn = (narrow.timeline orelse return error.TestUnexpectedNull);
    try expectRectApprox(260 + (469 - 437) / 2.0, 72 + 504 - 14 - 88, 437, 88, tn);
    const small = computeShell(.{ .width_px = 800, .height_px = 600, .ui_scale = 1.0, .timeline_shown = true });
    try expectRectApprox(240 + 16, 72 + 504 - 14 - 88, 288, 88, (small.timeline orelse return error.TestUnexpectedNull));
    const big = computeShell(.{ .width_px = 1920, .height_px = 1080, .ui_scale = 1.0, .timeline_shown = true });
    try std.testing.expectApproxEqAbs(@as(f32, 720), (big.timeline orelse return error.TestUnexpectedNull).w, 0.001);
    try std.testing.expect(!big.timeline_compact);

    // Closing the right panel widens scene_visible past the boundary.
    const reopened = computeShell(.{ .width_px = 989, .height_px = 600, .ui_scale = 1.0, .right_open = false, .timeline_shown = true });
    try std.testing.expect(!reopened.timeline_compact);

    // No playback bar unless it is shown.
    const hidden = computeShell(.{ .width_px = 1280, .height_px = 720, .ui_scale = 1.0 });
    try std.testing.expect(hidden.timeline == null);
}

test "shell_layout (T023, green in T029, FR-025, FR-026): toolbar_compact below a logical width of 800 at any scale" {
    for ([_]f32{ 1.0, 1.25, 1.5, 2.0, 3.0, 4.0 }) |s| {
        const at_800 = computeShell(testInput(800, 600, s, true, true));
        const at_799 = computeShell(testInput(799, 600, s, true, true));
        try std.testing.expect(!at_800.toolbar_compact);
        try std.testing.expect(at_799.toolbar_compact);
    }
    // Physical 1598 at 2.0 is logical 799.
    try std.testing.expect(computeShell(.{ .width_px = 1598, .height_px = 1200, .ui_scale = 2.0 }).toolbar_compact);
    try std.testing.expect(!computeShell(.{ .width_px = 1600, .height_px = 1200, .ui_scale = 2.0 }).toolbar_compact);
}

test "shell_layout (T023, green in T029, FR-026): scales 3.0 and 4.0 decide by the logical size" {
    const base = computeShell(testInput(800, 600, 1.0, true, true));
    for ([_]f32{ 3.0, 4.0 }) |s| {
        const lay = computeShell(testInput(800, 600, s, true, true));
        try std.testing.expectEqual(base.scene, lay.scene);
        try std.testing.expectEqual(base.scene_visible, lay.scene_visible);
        try std.testing.expectEqual(base.left_panel, lay.left_panel);
        try std.testing.expectEqual(base.right_panel, lay.right_panel);
        try std.testing.expectEqual(base.toolbar_compact, lay.toolbar_compact);
        const scene = sceneRectPx(lay, s);
        try std.testing.expectEqual(@as(u32, @intFromFloat(240.0 * s)), scene.x);
        try std.testing.expectEqual(@as(u32, @intFromFloat(560.0 * s)), scene.w);
        try std.testing.expectEqual(@as(u32, @intFromFloat(504.0 * s)), scene.h);
    }
}

test "shell_layout (T023, green in T029, FR-027): windows below logical 800x600 do not crash and keep 1x1 rects inside the window" {
    const Small = struct { w: u32, h: u32, s: f32 };
    const cases = [_]Small{
        .{ .w = 640, .h = 480, .s = 1.0 },
        .{ .w = 640, .h = 480, .s = 2.0 },
        .{ .w = 320, .h = 200, .s = 4.0 },
        .{ .w = 100, .h = 50, .s = 1.0 },
        .{ .w = 1, .h = 1, .s = 1.0 },
        .{ .w = 0, .h = 0, .s = 1.0 },
        .{ .w = 3, .h = 2, .s = 4.0 },
    };
    for (cases) |c| {
        for ([_]bool{ true, false }) |left| {
            for ([_]bool{ true, false }) |right| {
                const lay = computeShell(.{
                    .width_px = c.w,
                    .height_px = c.h,
                    .ui_scale = c.s,
                    .left_open = left,
                    .right_open = right,
                    .timeline_shown = true,
                });
                try std.testing.expect(lay.scene.w >= 0 and lay.scene.h >= 0);
                try std.testing.expect(lay.scene_visible.w >= 0 and lay.scene_visible.h >= 0);
                try std.testing.expect(lay.toolbar_compact);
                for ([_]PixelRect{ sceneRectPx(lay, c.s), sceneVisibleRectPx(lay, c.s) }) |p| {
                    try std.testing.expect(p.w >= 1 and p.h >= 1);
                    if (c.w >= 1) try std.testing.expect(p.x + p.w <= c.w);
                    if (c.h >= 1) try std.testing.expect(p.y + p.h <= c.h);
                }
            }
        }
    }
    // 640x480: panels shrink to 200 and scene_visible may fall below 320 (FR-027).
    const lay = computeShell(.{ .width_px = 640, .height_px = 480, .ui_scale = 1.0 });
    try expectRectApprox(200, 72, 440, 384, lay.scene);
    try expectRectApprox(200, 72, 240, 384, lay.scene_visible);
    try expectRectApprox(0, 0, 640, 28, lay.menu_bar);
}

test "pin (refactor step 6): toolbar and timeline layout constants" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    try std.testing.expectEqual(@as(f32, 800.0), toolbar_compact_below_w);
    try std.testing.expectEqual(@as(f32, 68.0), timeline_h);
    try std.testing.expectEqual(@as(f32, 88.0), timeline_compact_h);
    try std.testing.expectEqual(@as(f32, 720.0), timeline_max_w);
    try std.testing.expectEqual(@as(f32, 288.0), timeline_min_w);
    try std.testing.expectEqual(@as(f32, 14.0), timeline_bottom_gap);
}
