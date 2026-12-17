//! Layout of the export HUD (`011-ui-redesign`, `data-model.md` 8, `research.md` 1):
//! the rects `buildExportHudVertices` draws with, kept apart from the screen
//! layout so that the exported HUD stays the same while the screen is redone.
//!
//! - `computeExportHudLayout`: the export HUD rects from a UI snapshot.
//!
//! The formulas and values are copied from `StudioOverlay.computeLayout` as it
//! was before 011 (T020) and fixed here: the screen toolbar, gizmo and cards
//! may change, the exported HUD does not (FR-012, SC-011-3).

const std = @import("std");
const shell_layout = @import("base").shell_layout;
const ui_state = @import("ui_state.zig");

pub const Rect = shell_layout.Rect;

/// Rects and values read by the export-only HUD draw functions (scalar card,
/// gizmo, comparison summary card, side-by-side overlay, caption). Logical pixels.
pub const ExportHudLayout = struct {
    screen_w: f32,
    screen_h: f32,
    /// Toolbar rect, used only as the top clearance of side-by-side pane labels.
    toolbar: Rect,
    gizmo_center: [2]f32,
    gizmo_box: Rect,
    scalar_card: Rect,
    compare_card: Rect,
    compare_rows: usize,
};

// Values of the pre-011 screen, fixed for the export HUD.
const gizmo_size: f32 = 96.0;
const gizmo_margin: f32 = 16.0;
const gizmo_y: f32 = 14.0;
const toolbar_y: f32 = 14.0;
const toolbar_h: f32 = 44.0;
const toolbar_gap: f32 = 4.0;
const toolbar_group_gap: f32 = 13.0;
const toolbar_pad_x: f32 = 10.0;
const compare_hud_w: f32 = 252.0;
const compare_hud_row_h: f32 = 36.0;
const max_compare_hud_rows: usize = 4;

/// Width and group of the 14 pre-011 toolbar buttons
/// (開く, フォルダを開く | 全体表示, 正面, 上面, 側面, 等角 |
/// 変数, 表示設定, 断面, レイヤー | ダーク, ライト, 書き出し).
const ToolbarButton = struct { width: f32, group: u8 };
const toolbar_buttons = [_]ToolbarButton{
    .{ .width = 42.0, .group = 0 },
    .{ .width = 90.0, .group = 0 },
    .{ .width = 62.0, .group = 1 },
    .{ .width = 43.0, .group = 1 },
    .{ .width = 43.0, .group = 1 },
    .{ .width = 43.0, .group = 1 },
    .{ .width = 43.0, .group = 1 },
    .{ .width = 43.0, .group = 2 },
    .{ .width = 62.0, .group = 2 },
    .{ .width = 43.0, .group = 2 },
    .{ .width = 90.0, .group = 2 },
    .{ .width = 48.0, .group = 3 },
    .{ .width = 44.0, .group = 3 },
    .{ .width = 84.0, .group = 3 },
};

/// The export HUD rects for `state` on the logical screen
/// (`width / ui_scale` x `height / ui_scale`).
pub fn computeExportHudLayout(state: ui_state.UiSnapshotState) ExportHudLayout {
    const scale = stateScale(state);
    const sw: f32 = @as(f32, @floatFromInt(@max(state.width, 1))) / scale;
    const sh: f32 = @as(f32, @floatFromInt(@max(state.height, 1))) / scale;

    const bar_w = toolbarWidth();

    const gizmo_x = @max(gizmo_margin, sw - gizmo_size - gizmo_margin);
    const gizmo_box = Rect{ .x = gizmo_x, .y = gizmo_y, .w = gizmo_size, .h = gizmo_size };
    const gizmo_center = [2]f32{ gizmo_x + gizmo_size * 0.5, gizmo_y + gizmo_size * 0.5 };

    const max_toolbar_x = @max(14.0, gizmo_x - 14.0 - bar_w);
    const ideal_toolbar_x = (sw - bar_w) * 0.5;
    const tb_x = @max(14.0, @min(ideal_toolbar_x, max_toolbar_x));
    const toolbar = Rect{ .x = tb_x, .y = toolbar_y, .w = bar_w, .h = toolbar_h };

    const tl_h: f32 = 68.0;
    const timeline_y = @max(74.0, sh - tl_h - 14.0);

    const vis_layers = visibleLayerCount(state);
    const show_cmp = compareHudShown(state);
    const compare_rows = @min(@max(vis_layers, 1), max_compare_hud_rows);
    const compare_h = 34.0 + @as(f32, @floatFromInt(compare_rows)) * compare_hud_row_h + 8.0;
    const right_bottom = if (state.has_dataset and state.total_steps > 1)
        timeline_y - 10.0
    else
        sh - 16.0;
    const scalar_y = gizmo_y + gizmo_size + 14.0;
    const max_scalar_h: f32 = if (show_cmp)
        @max(176.0, right_bottom - scalar_y - compare_h - 10.0)
    else
        336.0;
    const scalar_w: f32 = 204.0;
    const scalar_h = @min(336.0, @min(max_scalar_h, @max(176.0, sh - 230.0)));
    const scalar_card = Rect{
        .x = @max(16.0, sw - scalar_w - 16.0),
        .y = scalar_y,
        .w = scalar_w,
        .h = scalar_h,
    };
    const cmp_w = @min(compare_hud_w, @max(180.0, sw - 32.0));
    const compare_card = Rect{
        .x = @max(16.0, sw - cmp_w - 16.0),
        .y = scalar_card.y + scalar_card.h + 10.0,
        .w = cmp_w,
        .h = compare_h,
    };

    return .{
        .screen_w = sw,
        .screen_h = sh,
        .toolbar = toolbar,
        .gizmo_center = gizmo_center,
        .gizmo_box = gizmo_box,
        .scalar_card = scalar_card,
        .compare_card = compare_card,
        .compare_rows = compare_rows,
    };
}

/// Pre-011 toolbar width: padding, buttons, in-group / between-group gaps.
fn toolbarWidth() f32 {
    var w: f32 = toolbar_pad_x * 2.0;
    for (toolbar_buttons, 0..) |btn, i| {
        const gap: f32 = if (i + 1 >= toolbar_buttons.len)
            0.0
        else if (toolbar_buttons[i + 1].group != btn.group)
            toolbar_group_gap
        else
            toolbar_gap;
        w += btn.width + gap;
    }
    return w;
}

/// `state.ui_scale`, with a non-finite or non-positive value (never sent by
/// the host) read as 1.0.
fn stateScale(state: ui_state.UiSnapshotState) f32 {
    const s = state.ui_scale;
    return if (std.math.isFinite(s) and s > 0.0) s else 1.0;
}

fn visibleLayerCount(state: ui_state.UiSnapshotState) usize {
    var n: usize = 0;
    for (state.layers) |lv| {
        if (lv.visible) n += 1;
    }
    return n;
}

/// The comparison summary card is part of the HUD (2 or more visible layers).
pub fn compareHudShown(state: ui_state.UiSnapshotState) bool {
    return state.has_dataset and state.comparison.show_compare_hud and visibleLayerCount(state) >= 2;
}

// ---------------------------------------------------------------------------
// T020: fixed numbers of the pre-011 export HUD layout (FR-012, SC-011-3).
// They do not follow the screen layout when 011 redoes it.
// ---------------------------------------------------------------------------

const test_rows = [_]ui_state.LayerRowView{
    .{ .id = 1, .name = "a.vtu", .visible = true, .representation = .auto, .step_count = 10, .active = true },
    .{ .id = 2, .name = "b.vtu", .visible = true, .representation = .surface, .step_count = 4, .active = false },
    .{ .id = 3, .name = "c.vtu", .visible = true, .representation = .wireframe, .step_count = 10, .active = false },
};

fn testState(width: u32, height: u32, scale: f32, layers: []const ui_state.LayerRowView) ui_state.UiSnapshotState {
    return .{
        .width = width,
        .height = height,
        .has_dataset = true,
        .dataset_label = "a.vtu",
        .vertex_count = 0,
        .cell_count = 0,
        .scalar_min = 0.0,
        .scalar_max = 1.0,
        .step_index = 0,
        .total_steps = 10,
        .step_time = 0.0,
        .is_playing = false,
        .loop_enabled = false,
        .fps = 30.0,
        .slice_enabled = false,
        .slice_axis = .x,
        .slice_pos = 0.5,
        .cam_basis = undefined,
        .layers = layers,
        .layer_count = layers.len,
        .comparison = .{ .show_compare_hud = true },
        .ui_scale = scale,
    };
}

fn expectRect(want: [4]f32, got: Rect) !void {
    try std.testing.expectEqual(want[0], got.x);
    try std.testing.expectEqual(want[1], got.y);
    try std.testing.expectEqual(want[2], got.w);
    try std.testing.expectEqual(want[3], got.h);
}

test "export HUD layout (T020): the pre-011 toolbar is 879 wide" {
    // 14 buttons (780) + 10 in-group gaps of 4 + 3 group gaps of 13 + padding 2 x 10.
    try std.testing.expectEqual(@as(f32, 879.0), toolbarWidth());
}

test "export HUD layout (T020, SC-011-3): fixed rects of the pre-011 formulas" {
    const Case = struct {
        name: []const u8,
        width: u32,
        height: u32,
        scale: f32,
        layers: []const ui_state.LayerRowView,
        screen: [2]f32,
        toolbar: [4]f32,
        gizmo_box: [4]f32,
        gizmo_center: [2]f32,
        scalar_card: [4]f32,
        compare_card: [4]f32,
        compare_rows: usize,
        compare_shown: bool,
    };
    const cases = [_]Case{
        // T004 scene size, one layer: the comparison card is not shown.
        .{
            .name = "640x360 one layer",
            .width = 640,
            .height = 360,
            .scale = 1.0,
            .layers = &.{},
            .screen = .{ 640, 360 },
            .toolbar = .{ 14, 14, 879, 44 },
            .gizmo_box = .{ 528, 14, 96, 96 },
            .gizmo_center = .{ 576, 62 },
            .scalar_card = .{ 420, 124, 204, 176 },
            .compare_card = .{ 372, 310, 252, 78 },
            .compare_rows = 1,
            .compare_shown = false,
        },
        .{
            .name = "1280x720 three layers",
            .width = 1280,
            .height = 720,
            .scale = 1.0,
            .layers = &test_rows,
            .screen = .{ 1280, 720 },
            .toolbar = .{ 200.5, 14, 879, 44 },
            .gizmo_box = .{ 1168, 14, 96, 96 },
            .gizmo_center = .{ 1216, 62 },
            .scalar_card = .{ 1060, 124, 204, 336 },
            .compare_card = .{ 1012, 470, 252, 150 },
            .compare_rows = 3,
            .compare_shown = true,
        },
        // Logical 800x600 at UI scale 1.5: same rects as 800x600 at 1.0.
        .{
            .name = "1200x900 at 1.5 three layers",
            .width = 1200,
            .height = 900,
            .scale = 1.5,
            .layers = &test_rows,
            .screen = .{ 800, 600 },
            .toolbar = .{ 14, 14, 879, 44 },
            .gizmo_box = .{ 688, 14, 96, 96 },
            .gizmo_center = .{ 736, 62 },
            .scalar_card = .{ 580, 124, 204, 224 },
            .compare_card = .{ 532, 358, 252, 150 },
            .compare_rows = 3,
            .compare_shown = true,
        },
    };
    for (cases) |c| {
        errdefer std.debug.print("export HUD layout case: {s}\n", .{c.name});
        const state = testState(c.width, c.height, c.scale, c.layers);
        const got = computeExportHudLayout(state);
        try std.testing.expectEqual(c.screen[0], got.screen_w);
        try std.testing.expectEqual(c.screen[1], got.screen_h);
        try expectRect(c.toolbar, got.toolbar);
        try expectRect(c.gizmo_box, got.gizmo_box);
        try std.testing.expectEqual(c.gizmo_center, got.gizmo_center);
        try expectRect(c.scalar_card, got.scalar_card);
        try expectRect(c.compare_card, got.compare_card);
        try std.testing.expectEqual(c.compare_rows, got.compare_rows);
        try std.testing.expectEqual(c.compare_shown, compareHudShown(state));
    }
}

test "export HUD layout (T020): a zero-sized or badly scaled state still lays out" {
    var state = testState(0, 0, 0.0, &.{});
    const got = computeExportHudLayout(state);
    try std.testing.expectEqual(@as(f32, 1.0), got.screen_w);
    try std.testing.expectEqual(@as(f32, 1.0), got.screen_h);
    try expectRect(.{ 16, 14, 96, 96 }, got.gizmo_box);
    state.ui_scale = std.math.nan(f32);
    try std.testing.expectEqual(@as(f32, 1.0), computeExportHudLayout(state).screen_w);
}
