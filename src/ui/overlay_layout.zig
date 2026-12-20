//! Sizes, constants, and layout of the Studio overlay (moved from `src/ui/studio_overlay.zig`
//! in refactor step G8).

const std = @import("std");
const design_tokens = @import("base").design_tokens;
const vector_icons = @import("vector_icons.zig");
const vk_context = @import("render").vk_context;
const playback_controller = @import("mesh").playback_controller;
const export_config = @import("export_config");
const png_writer = @import("export").png_writer;
const svg_writer = @import("export").svg_writer;
const shell_layout = @import("base").shell_layout;
const menu_model = @import("menu_model.zig");
const help_texts = @import("help_texts.zig");
const ui_state = @import("ui_state.zig");
const overlay_logic = @import("overlay_logic.zig");
const picker_logic = @import("picker_logic.zig");
const text_utf8 = @import("text_utf8.zig");
const overlay_texts = @import("overlay_texts.zig");
const toolbar_model = @import("toolbar_model.zig");

const ExportModalPhase = ui_state.ExportModalPhase;
const ExportSizeChoice = ui_state.ExportSizeChoice;
const ExportTextFocus = ui_state.ExportTextFocus;
const FilePickerSortOrder = picker_logic.FilePickerSortOrder;
const GuiAnimMode = ui_state.GuiAnimMode;
const HelpCard = ui_state.HelpCard;
const PanelScroll = ui_state.PanelScroll;
const PickerMode = ui_state.PickerMode;
const Rect = shell_layout.Rect;
const ShellView = ui_state.ShellView;
const TooltipState = ui_state.TooltipState;
const Transient = ui_state.Transient;
const UiSnapshotState = ui_state.UiSnapshotState;
const nextUtf8Codepoint = text_utf8.nextUtf8Codepoint;
const wrapByEstimate = overlay_logic.wrapByEstimate;

const ToolbarKind = toolbar_model.ToolbarKind;

/// Name of an operation for the tests (T058): a `menu_model.Command`, or a
/// toolbar / panel operation with no command. `StudioOverlay.uiControlRect`
/// gives the rect of the part that does it, so tests press parts by meaning,
/// not by their place in the toolbar.
pub const UiControl = union(enum) {
    /// The item of the open menu when it has the command, else the toolbar
    /// or status bar part that runs it.
    command: menu_model.Command,
    /// Name on the menu bar.
    menu: menu_model.MenuId,
    /// Viewpoint: ［全体表示］ and the four presets.
    view: enum { fit_all, front, top, side, iso },
    theme: design_tokens.ThemeMode,
    /// Today the toolbar buttons that open the cards.
    panel: enum { variables, display, slice, layers },
    /// Layer row `i` of the left panel.
    layer_row: usize,
    /// ［+ ファイル追加］［+ フォルダ追加］ of the left panel.
    layer_add: enum { files, folder },
    /// The button of a dropdown (`013` contracts 3): 変数 of the right panel,
    /// the time variable of the playback bar.
    dropdown: ui_state.DropdownKind,
    /// The ∨ of a section heading of a side panel (`013` FR-028).
    section_fold: SideSection,
    /// The fold button of a side panel, at its heading (`013` FR-029).
    panel_fold: PanelSide,
    /// The open button in the band of a closed side panel (`013` FR-029).
    panel_band: PanelSide,
    /// ［ショートカット］ of the status bar.
    status_shortcuts,
    /// The 「?」 of `topic`.
    help: help_texts.HelpTopic,
    /// `×` of the open help card.
    card_close,
    /// Comparison operation of the 「レイヤー」 section: layout (overlay /
    /// side by side), color scale (common / per layer), the comparison
    /// table switch, and the three actions.
    compare: enum { overlay, side_by_side, common_scale, per_layer_scale, hud, common_scalar, auto_space, reset_offsets },
    /// A part of the preferences modal (`013` FR-015).
    prefs: PrefsPart,
};

/// A part of the preferences modal, for `UiControl.prefs`.
pub const PrefsPart = union(enum) {
    category: ui_state.PrefsCategory,
    /// ダーク, ライト.
    theme: usize,
    /// Index into `background_presets`.
    background: usize,
    /// Index into `fps_popup_presets`.
    fps: usize,
    toggle: PrefsSwitch,
    close,
};

// Left panel (`contracts/screen-layout.md` 3.1).
pub const left_heading_h: f32 = 36.0;
pub const left_section_header_h: f32 = 28.0;
/// Contents column inset: 208 wide in a 240 panel (3.3).
pub const left_pad_x: f32 = 16.0;
pub const left_body_pad_top: f32 = 4.0;
pub const left_body_pad_bottom: f32 = 8.0;
pub const data_line_h: f32 = 18.0;
/// Height of a control row (buttons, layer rows, choices).
pub const left_ctrl_h: f32 = 28.0;
pub const left_gap: f32 = 6.0;
/// Small heading above a group of choices (12px).
pub const left_sub_h: f32 = 16.0;
/// Space above and below the line between two sections of a side panel (`013` FR-023).
pub const section_rule_pad: f32 = 6.0;
/// Layer row of the left panel: the eye, the name and ［×］, then
/// 「頂点 N・セル M」 (`013` FR-002).
pub const left_layer_row_h: f32 = left_ctrl_h + 16.0;
/// Logical px per wheel step in a panel.
pub const panel_scroll_step: f32 = 40.0;
pub const help_about_lines = overlay_texts.help_about_lines;
pub const help_shortcuts = overlay_texts.help_shortcuts;
pub const status_shortcuts_label = overlay_texts.status_shortcuts_label;
pub const welcome_heading_text = overlay_texts.welcome_heading_text;
pub const welcome_note_text = overlay_texts.welcome_note_text;

// Help card, the preferences and status bar (FR-009, FR-018; `013` FR-014).
pub const card_header_h: f32 = 44.0;
pub const card_pad: f32 = 16.0;
pub const card_close_size: f32 = 28.0;
const help_card_max_w: f32 = 560.0;
const help_row_h: f32 = 24.0;
/// A card is kept this far inside the window's edges.
pub const card_screen_margin: f32 = 8.0;
/// The `×` of a card, this far inside its top right corner.
pub const card_close_inset: f32 = 8.0;
/// Room between two choices in a row.
pub const settings_btn_gap: f32 = 6.0;
/// The help card's width leaves this much of the window.
const help_screen_margins: f32 = 48.0;
/// The shortcut list goes into two columns from this card width.
const help_two_cols_min_w: f32 = 480.0;
const status_pad_x: f32 = 12.0;
pub const status_gap: f32 = 16.0;
pub const status_px: u16 = 12;

/// Width of `text` at `px` by the same estimate as `wrapByEstimate`
/// (an ASCII character 0.6 em, others 1 em).
fn estimateTextWidth(text: []const u8, px: u16) f32 {
    const em: f32 = @floatFromInt(px);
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

const HelpGeo = struct {
    card: Rect,
    close: Rect,
    /// Columns of the shortcut list (1 or 2) and rows per column.
    cols: usize,
    rows: usize,
};

/// The help card in the middle of the window: the shortcut list in two
/// columns when it is wide enough, or the lines of 「ZiVRA について」.
pub fn helpGeoFor(screen_w: f32, screen_h: f32, which: HelpCard) HelpGeo {
    const w = @min(help_card_max_w, @max(1.0, screen_w - help_screen_margins));
    const cols: usize = if (which == .shortcuts and w >= help_two_cols_min_w) 2 else 1;
    const rows: usize = switch (which) {
        .shortcuts => (help_shortcuts.len + cols - 1) / cols,
        .about => help_about_lines.len,
    };
    const h = card_header_h + @as(f32, @floatFromInt(rows)) * help_row_h + card_pad;
    const card = Rect{ .x = (screen_w - w) * 0.5, .y = @max(card_screen_margin, (screen_h - h) * 0.5), .w = w, .h = h };
    return .{
        .card = card,
        .close = .{ .x = card.x + card.w - card_close_inset - card_close_size, .y = card.y + card_close_inset, .w = card_close_size, .h = card_close_size },
        .cols = cols,
        .rows = rows,
    };
}

/// Row `i` of the help card (column-major in the shortcut list).
pub fn helpRowRect(g: HelpGeo, i: usize) Rect {
    const col_w = (g.card.w - card_pad * 2.0 - @as(f32, @floatFromInt(g.cols - 1)) * 16.0) / @as(f32, @floatFromInt(g.cols));
    const col = i / g.rows;
    const row = i % g.rows;
    return .{
        .x = g.card.x + card_pad + @as(f32, @floatFromInt(col)) * (col_w + 16.0),
        .y = g.card.y + card_header_h + @as(f32, @floatFromInt(row)) * help_row_h,
        .w = col_w,
        .h = help_row_h,
    };
}

// The preferences modal (`013` FR-014・FR-015, `research.md` 5).
const prefs_max_w: f32 = 560.0;
const prefs_max_h: f32 = 420.0;
/// The modal leaves this much of the window (24 on each side).
const prefs_screen_margins: f32 = 48.0;
const prefs_category_w: f32 = 120.0;
pub const prefs_category_h: f32 = 32.0;
const prefs_category_gap: f32 = 4.0;
/// Room between the category column and the items.
const prefs_column_gap: f32 = 16.0;
const prefs_heading_h: f32 = 24.0;
const prefs_choices_h: f32 = 32.0;
const prefs_toggle_h: f32 = 36.0;
const prefs_shortcut_h: f32 = 28.0;
/// Room left under a row of choices before the next heading or row.
const prefs_choices_gap: f32 = 12.0;
pub const prefs_switch_w: f32 = 36.0;
pub const prefs_switch_h: f32 = 20.0;
/// A wheel step scrolls the items this far.
pub const prefs_scroll_step: f32 = 40.0;

/// A switch of the preferences: the same state as the menu item or the
/// playback bar button (FR-015).
pub const PrefsSwitch = enum { gizmo, colorbar, grid_floor, bounds_box, compare_hud, loop };

/// A row of the items column, top to bottom.
pub const PrefsRow = union(enum) {
    heading: []const u8,
    theme,
    background,
    fps,
    toggle: PrefsSwitch,
    /// Row `i` of the shortcut list (`help_shortcuts`), to read only.
    shortcut: usize,
};

const prefs_general_rows = [_]PrefsRow{ .{ .heading = overlay_texts.prefs_theme_heading }, .theme };
const prefs_display_rows = [_]PrefsRow{
    .{ .heading = overlay_texts.prefs_background_heading }, .background,
    .{ .toggle = .gizmo },                                  .{ .toggle = .colorbar },
    .{ .toggle = .grid_floor },                             .{ .toggle = .bounds_box },
    .{ .toggle = .compare_hud },
};
const prefs_playback_rows = [_]PrefsRow{ .{ .heading = overlay_texts.prefs_fps_heading }, .fps, .{ .toggle = .loop } };
const prefs_shortcut_rows = blk: {
    var rows: [help_shortcuts.len]PrefsRow = undefined;
    for (&rows, 0..) |*r, i| r.* = .{ .shortcut = i };
    const out = rows;
    break :blk out;
};

/// The rows of `cat` (`contracts/gui-behavior.md` 6).
pub fn prefsRows(cat: ui_state.PrefsCategory) []const PrefsRow {
    return switch (cat) {
        .general => &prefs_general_rows,
        .display => &prefs_display_rows,
        .playback => &prefs_playback_rows,
        .shortcuts => &prefs_shortcut_rows,
    };
}

fn prefsRowHeight(row: PrefsRow) f32 {
    return switch (row) {
        .heading => prefs_heading_h,
        .theme, .background, .fps => prefs_choices_h + prefs_choices_gap,
        .toggle => prefs_toggle_h,
        .shortcut => prefs_shortcut_h,
    };
}

/// The preferences modal: `min(560, W − 48)` × `min(420, H − 48)` in the
/// middle of the window, as the export modal (`research.md` 5).
pub const PrefsGeo = struct {
    card: Rect,
    close: Rect,
    categories: [std.enums.values(ui_state.PrefsCategory).len]Rect,
    /// The items column, the viewport its rows scroll in.
    items: Rect,
};

pub fn prefsGeoFor(screen_w: f32, screen_h: f32) PrefsGeo {
    const w = @max(1.0, @min(prefs_max_w, screen_w - prefs_screen_margins));
    const h = @max(1.0, @min(prefs_max_h, screen_h - prefs_screen_margins));
    const card = Rect{ .x = (screen_w - w) * 0.5, .y = (screen_h - h) * 0.5, .w = w, .h = h };
    var g: PrefsGeo = .{
        .card = card,
        .close = .{ .x = card.x + card.w - card_close_inset - card_close_size, .y = card.y + card_close_inset, .w = card_close_size, .h = card_close_size },
        .categories = undefined,
        .items = undefined,
    };
    const top = card.y + card_header_h;
    for (&g.categories, 0..) |*r, k| {
        r.* = .{ .x = card.x + card_pad, .y = top + @as(f32, @floatFromInt(k)) * (prefs_category_h + prefs_category_gap), .w = prefs_category_w, .h = prefs_category_h };
    }
    const items_x = card.x + card_pad + prefs_category_w + prefs_column_gap;
    g.items = .{ .x = items_x, .y = top, .w = @max(1.0, card.x + card.w - card_pad - items_x), .h = @max(1.0, card.y + card.h - card_pad - top) };
    return g;
}

/// Height of all the rows of `cat`.
pub fn prefsContentHeight(cat: ui_state.PrefsCategory) f32 {
    var h: f32 = 0.0;
    for (prefsRows(cat)) |row| h += prefsRowHeight(row);
    return h;
}

/// How far the items of `cat` scroll: what does not fit in the column.
pub fn prefsMaxScroll(g: PrefsGeo, cat: ui_state.PrefsCategory) f32 {
    return @max(0.0, prefsContentHeight(cat) - g.items.h);
}

/// Row `i` of `cat`, scrolled by `scroll` (also when out of the column).
pub fn prefsRowRect(g: PrefsGeo, cat: ui_state.PrefsCategory, i: usize, scroll: f32) Rect {
    const rows = prefsRows(cat);
    var y = g.items.y - scroll;
    for (rows[0..i]) |row| y += prefsRowHeight(row);
    const h = switch (rows[i]) {
        .theme, .background, .fps => prefs_choices_h,
        else => prefsRowHeight(rows[i]),
    };
    return .{ .x = g.items.x, .y = y, .w = g.items.w, .h = h };
}

/// Choice `k` of `n` in a row of choices `row`; `help` leaves room for a
/// 「?」 after the last.
pub fn prefsChoiceRect(row: Rect, k: usize, n: usize, help: bool) Rect {
    const room = row.w - (if (help) help_slot_w else 0.0);
    const nf: f32 = @floatFromInt(n);
    const w = @max(1.0, (room - settings_btn_gap * (nf - 1.0)) / nf);
    return .{ .x = row.x + @as(f32, @floatFromInt(k)) * (w + settings_btn_gap), .y = row.y, .w = w, .h = row.h };
}

/// The switch at the right end of a toggle row.
pub fn prefsSwitchRect(row: Rect) Rect {
    return .{ .x = row.x + row.w - prefs_switch_w, .y = row.y + (row.h - prefs_switch_h) * 0.5, .w = prefs_switch_w, .h = prefs_switch_h };
}

/// Status bar items from the left, 16 apart: state, memory, renderer (cut
/// to the room left) and the ［ショートカット］ button.
pub fn statusItemRects(bar: Rect, texts: [3][]const u8) [4]Rect {
    var out: [4]Rect = undefined;
    const btn_w = estimateTextWidth(status_shortcuts_label, status_px) + 20.0;
    var x = bar.x + status_pad_x;
    for (0..2) |i| {
        const w = estimateTextWidth(texts[i], status_px);
        out[i] = .{ .x = x, .y = bar.y, .w = w, .h = bar.h };
        x += w + status_gap;
    }
    const room = bar.x + bar.w - status_pad_x - btn_w - status_gap - x;
    const gpu_w = std.math.clamp(estimateTextWidth(texts[2], status_px), 0.0, @max(0.0, room));
    out[2] = .{ .x = x, .y = bar.y, .w = gpu_w, .h = bar.h };
    x += gpu_w + status_gap;
    out[3] = .{ .x = x, .y = bar.y + 2.0, .w = btn_w, .h = @max(1.0, bar.h - 4.0) };
    return out;
}

// 「?」 and its tip (FR-021, `data-model.md` 5.2, `contracts/help-texts.md` 3).
pub const help_mark_size: f32 = 16.0;
/// Room a 「?」 takes after a control: 6 and the mark.
pub const help_slot_w: f32 = 6.0 + help_mark_size;
pub const tip_max_w: f32 = 280.0;
pub const tip_pad: f32 = 10.0;
pub const tip_title_px: u16 = 13;
pub const tip_body_px: u16 = 12;
pub const tip_line_h: f32 = 18.0;
pub const tip_max_lines = 12;
/// Side of a 「?」 of the export modal, 4 right of its label or heading
/// (`contracts/screen-layout.md` 7.1).
pub const export_help_mark_size: f32 = 14.0;
pub const export_help_gap: f32 = 4.0;

/// The 「?」 at the right end of `r`, vertically centered.
pub fn helpAtEnd(r: Rect) Rect {
    return .{ .x = r.x + r.w - help_mark_size, .y = r.y + (r.h - help_mark_size) * 0.5, .w = help_mark_size, .h = help_mark_size };
}

/// The 「?」 right after `r` (in the `help_slot_w` left for it).
pub fn helpAfter(r: Rect) Rect {
    return .{ .x = r.x + r.w + 6.0, .y = r.y + (r.h - help_mark_size) * 0.5, .w = help_mark_size, .h = help_mark_size };
}

// Parts over the 3D view (`contracts/screen-layout.md` 6).
pub const legend_w: f32 = 180.0;
pub const legend_h: f32 = 56.0;
/// The extensions the guide lists: the readable ones (FR-008).
pub const welcome_exts = [_][]const u8{ ".vtk", ".vtu", ".vtp", ".vti", ".vts", ".vtr", ".csv", ".pvd", ".zip", ".tar", ".tar.gz", ".tgz", ".gz" };
const welcome_badge_h: f32 = 24.0;
const welcome_badge_gap: f32 = 6.0;
const welcome_pad: f32 = 20.0;
const welcome_max_w: f32 = 560.0;
const welcome_min_w: f32 = 240.0;
/// The guide's width leaves this much of the visible part.
const welcome_screen_margins: f32 = 48.0;
/// Room between the heading and the note.
const welcome_heading_gap: f32 = 6.0;
/// Room between the note and the badges.
const welcome_note_gap: f32 = 14.0;
pub const welcome_heading_px: u16 = 18;
pub const welcome_note_px: u16 = 14;
pub const welcome_heading_line_h: f32 = 26.0;
pub const welcome_note_line_h: f32 = 20.0;
pub const welcome_max_lines = 4;

const WelcomeGeo = struct {
    card: Rect,
    heading: Rect,
    note: Rect,
    badges: [welcome_exts.len]Rect,
};

/// Width of the badge of `ext`: its 12px text (ASCII, at most 7.5 a char) and 7 each side.
fn welcomeBadgeWidth(ext: []const u8) f32 {
    return @as(f32, @floatFromInt(ext.len)) * 7.5 + 14.0;
}

/// The guide without data, in the middle of the visible part: heading,
/// note, then the extension badges, wrapped to the width.
pub fn welcomeGeo(vis: Rect) WelcomeGeo {
    const w = @min(welcome_max_w, @max(welcome_min_w, vis.w - welcome_screen_margins));
    const inner_w = w - welcome_pad * 2.0;
    // Badge rows, centered.
    var rows: usize = 1;
    var row_w: f32 = 0.0;
    for (welcome_exts) |ext| {
        const bw = welcomeBadgeWidth(ext);
        if (row_w > 0.0 and row_w + welcome_badge_gap + bw > inner_w) {
            rows += 1;
            row_w = bw;
        } else row_w += (if (row_w > 0.0) welcome_badge_gap else 0.0) + bw;
    }
    const rows_f: f32 = @floatFromInt(rows);
    // Heading and note wrap when the visible part is narrow.
    const heading_h = @as(f32, @floatFromInt(@min(welcome_max_lines, wrapLineCount(welcome_heading_text, welcome_heading_px, inner_w)))) * welcome_heading_line_h;
    const note_h = @as(f32, @floatFromInt(@min(welcome_max_lines, wrapLineCount(welcome_note_text, welcome_note_px, inner_w)))) * welcome_note_line_h;
    const h = welcome_pad + heading_h + welcome_heading_gap + note_h + welcome_note_gap + rows_f * welcome_badge_h + (rows_f - 1.0) * welcome_badge_gap + welcome_pad;
    const card = Rect{ .x = vis.x + (vis.w - w) * 0.5, .y = vis.y + (vis.h - h) * 0.5, .w = w, .h = h };
    const heading = Rect{ .x = card.x + welcome_pad, .y = card.y + welcome_pad, .w = inner_w, .h = heading_h };
    const note = Rect{ .x = card.x + welcome_pad, .y = heading.y + heading_h + welcome_heading_gap, .w = inner_w, .h = note_h };
    var badges: [welcome_exts.len]Rect = undefined;
    var first: usize = 0;
    var y = note.y + note_h + welcome_note_gap;
    while (first < welcome_exts.len) {
        // The badges of this row and their width.
        var end = first;
        var width: f32 = 0.0;
        while (end < welcome_exts.len) : (end += 1) {
            const bw = welcomeBadgeWidth(welcome_exts[end]);
            const next = width + (if (end > first) welcome_badge_gap else 0.0) + bw;
            if (end > first and next > inner_w) break;
            width = next;
        }
        var x = card.x + (w - width) * 0.5;
        for (first..end) |k| {
            const bw = welcomeBadgeWidth(welcome_exts[k]);
            badges[k] = .{ .x = x, .y = y, .w = bw, .h = welcome_badge_h };
            x += bw + welcome_badge_gap;
        }
        first = end;
        y += welcome_badge_h + welcome_badge_gap;
    }
    return .{ .card = card, .heading = heading, .note = note, .badges = badges };
}

/// `nominal` of `slotRect` for slots that share the row with no cap of their own.
pub const slot_no_cap: f32 = 999.0;

/// Slot `k` of `n` in `row`, each at most `nominal` wide, 4 apart.
pub fn slotRect(row: Rect, n: usize, k: usize, nominal: f32) Rect {
    const gap: f32 = 4.0;
    const nf: f32 = @floatFromInt(n);
    const w = @max(1.0, @min(nominal, (row.w - gap * (nf - 1.0)) / nf));
    return .{ .x = row.x + @as(f32, @floatFromInt(k)) * (w + gap), .y = row.y, .w = w, .h = row.h };
}

/// Lines `text` wraps to at `px_size` in `max_w` (`wrapByEstimate`).
pub fn wrapLineCount(text: []const u8, px_size: u16, max_w: f32) usize {
    var lines: [16][]const u8 = undefined;
    return @max(1, wrapByEstimate(text, px_size, max_w, &lines));
}

/// The playback bar is shown: data is loaded and the common timeline has 2 steps or more.
pub fn timelineShown(state: UiSnapshotState) bool {
    return state.has_dataset;
}

/// One-step data: the thin playback bar with the time variable dropdown
/// only (`013` FR-016, research 3).
pub fn timelineThin(state: UiSnapshotState) bool {
    return state.has_dataset and state.total_steps <= 1;
}

/// Toolbar button that does `control` today, if any.
pub fn toolbarKindOf(control: UiControl) ?ToolbarKind {
    return switch (control) {
        .command => |c| switch (c) {
            .open_file => .open_file,
            .export_media => .open_export,
            .open_settings => .open_settings,
            .show_shortcuts => .open_help,
            else => null,
        },
        .view => |v| switch (v) {
            .fit_all => .fit_all,
            .front => .preset_front,
            .top => .preset_top,
            .side => .preset_side,
            .iso => .preset_iso,
        },
        .theme => |m| switch (m) {
            .dark => .theme_dark,
            .light => .theme_light,
        },
        // T068: the panels' sections are always shown; 断面 is the right panel's switch.
        .panel => null,
        .menu, .layer_row, .layer_add, .dropdown, .section_fold, .panel_fold, .panel_band, .status_shortcuts, .help, .card_close, .compare, .prefs => null,
    };
}

/// Stacking of drawn parts: a part covers only the parts of lower layers.
pub const PartLayer = enum(u8) {
    /// Bars, panels and the parts over the 3D view.
    shell,
    /// Open menu, FPS popup, settings / help card, tips.
    transient,
    /// Picker, export settings and its result.
    modal,
};

/// A pressable part drawn by the last build, recorded for tests (T060).
pub const DrawnPart = struct {
    id: WidgetId,
    /// Logical.
    rect: Rect,
    /// `UiDrawSegment.clip` of the part (physical); `null` = the whole window.
    clip: ?shell_layout.PixelRect,
    layer: PartLayer,
    disabled: bool,
};

/// Kind of a drawn shape (`013` FR-021〜FR-023, contracts 9).
pub const ShapeKind = enum {
    /// The box of a button (its fill and hairline).
    control,
    /// The one box around all the choices of a segmented control.
    segment_frame,
    /// The thin vertical line between two choices.
    segment_divider,
    /// The gray fill of the selected choice.
    segment_fill,
    /// The full-width line between two sections of a side panel.
    section_rule,
    /// The box around the layer rows.
    list_frame,
};

/// A shape drawn by the last build, recorded for tests (`013` T037).
pub const DrawnShape = struct {
    kind: ShapeKind,
    /// Logical.
    rect: Rect,
    radius: f32,
    fill: [4]f32,
};

/// The glyphs of one text drawn by the last build, recorded for tests
/// (`013` T032).
pub const DrawnText = struct {
    /// Logical box around the glyph quads.
    rect: Rect,
    /// `UiDrawSegment.clip` of the text (physical); `null` = the whole window.
    clip: ?shell_layout.PixelRect,
    layer: PartLayer,
};

/// Smallest space between a toolbar label (or icon) and its button edge.
pub const toolbar_min_label_pad: f32 = 6.0;
pub const toolbar_gap: f32 = 4.0;
/// Gap between two groups: 6px, the 1px hairline, 6px.
pub const toolbar_group_gap: f32 = 13.0;
pub const toolbar_pad_x: f32 = 10.0;
const toolbar_h: f32 = 44.0;
pub const toolbar_btn_h: f32 = 30.0;
/// Width of a button in the narrow toolbar's icon-only form: that of
/// ［設定］［ヘルプ］ (`contracts/screen-layout.md` 2.3 gives none).
pub const toolbar_compact_btn_w: f32 = 30.0;

pub const gizmo_size: f32 = 96.0;
pub const picker_row_h: f32 = 32.0;
pub const picker_btn_h: f32 = 28.0;
pub const picker_btn_gap: f32 = 8.0;
pub const picker_up_w: f32 = 122.0;
pub const picker_field_h: f32 = 28.0;
pub const picker_sort_w: f32 = 132.0;
pub const picker_scrollbar_w: f32 = 8.0;
pub const picker_badge_w: f32 = 52.0;
pub const max_picker_search_len: usize = 128;

/// Timeline button that opens the FPS popup (`timelineBtnRect` index).
pub const fps_btn_index: usize = 4;
pub const fps_popup_w: f32 = 120.0;
pub const fps_popup_pad: f32 = 6.0;
pub const fps_item_h: f32 = 28.0;
/// Dropdown list (`013` contracts 3): a row, the room around the rows, the
/// rows shown before it scrolls, the room between it and its button, and the
/// narrowest list.
pub const dropdown_item_h: f32 = 26.0;
pub const dropdown_pad: f32 = 4.0;
pub const dropdown_max_rows: usize = 8;
pub const dropdown_gap: f32 = 2.0;
pub const dropdown_min_w: f32 = 180.0;

/// Inset of today's cards inside the panels (T066; T069・T070 lay the panels out).
pub const section_inset: f32 = 8.0;
/// Left panel (slice card, then the Display Settings or variable card).
const left_col_gap: f32 = 12.0;
const slice_card_w: f32 = 236.0;
const slice_card_h: f32 = 148.0;
pub const panel_w: f32 = 268.0;
pub const panel_pad: f32 = 14.0;
const panel_header_h: f32 = 36.0;
pub const panel_label_h: f32 = 18.0;
pub const panel_btn_h: f32 = 30.0;
pub const panel_slider_h: f32 = 22.0;
const panel_section_gap: f32 = 10.0;
const max_scalar_rows: usize = 6;
const max_time_rows: usize = 4;

pub const representation_modes = [_]playback_controller.RepresentationMode{ .auto, .surface, .wireframe, .points };

pub const background_presets = [_]vk_context.BackgroundPreset{ .theme_linked, .dark_studio, .light_studio, .pure_black, .pure_white };
/// Export modal: 11 formats, shown by tab (still / animation / video, `ExportTab`).
pub const export_formats = [_]export_config.ExportFormat{ .png, .jpg, .ppm, .svg, .apng, .gif, .animated_svg, .png_sequence, .mp4, .webm, .mkv };
pub const png_levels = [_]png_writer.PngCompressionLevel{ .store, .fast, .default, .best };
pub const svg_modes = [_]svg_writer.SvgMode{ .auto, .vector, .hybrid };
pub const video_codecs = [_]export_config.VideoCodec{ .h264, .h265, .vp9, .av1 };
pub const encoder_presets = [_]export_config.EncoderPreset{ .fast, .medium, .slow };
pub const max_loop_count: u16 = 999;
pub const default_export_file_name = "zvr_export";
pub const max_export_name_len: usize = 128;
/// Digits accepted in a 「その他」 field (`data-model.md` 2.2).
pub const max_size_edit_digits: u8 = 5;

// Export modal: label column, then the controls (`contracts/screen-layout.md` 7.1).
pub const export_label_w: f32 = 104.0;

/// Rows of one export settings modal form, offsets from the card top
/// (`contracts/screen-layout.md` 7.1, 7.2). Hit tests and drawing read the
/// same table through `exportCardMetrics`.
const ExportModalMetrics = struct {
    card_h: f32,
    /// Heading band (the export mark, 「書き出し設定」, `×`): 0 .. `header_h`.
    header_h: f32,
    /// 「出力タイプ＆形式」「オーバーレイ表示」「保存先・ファイル名」 (13px).
    heading_h: f32,
    /// Between the settings rows (the video rows skip one for the codec note).
    row_gap: f32,
    /// Height of every control (tabs, choices, fields, footer buttons).
    ctrl_h: f32,
    output_heading_y: f32,
    tabs_y: f32,
    format_y: f32,
    motion_y: f32,
    size_y: f32,
    size2_y: f32,
    settings_top: f32,
    overlay_heading_y: f32,
    /// The three check boxes of 「オーバーレイ表示」.
    checks_y: f32,
    dest_heading_y: f32,
    name_y: f32,
    dir_y: f32,
    footer_y: f32,
};

const export_modal_standard = ExportModalMetrics{
    .card_h = 586.0,
    .header_h = 44.0,
    .heading_h = 18.0,
    .row_gap = 36.0,
    .ctrl_h = 30.0,
    .output_heading_y = 48.0,
    .tabs_y = 70.0,
    .format_y = 106.0,
    .motion_y = 142.0,
    .size_y = 178.0,
    .size2_y = 214.0,
    .settings_top = 250.0,
    .overlay_heading_y = 394.0,
    .checks_y = 416.0,
    .dest_heading_y = 452.0,
    .name_y = 474.0,
    .dir_y = 510.0,
    .footer_y = 546.0,
};

const export_modal_compact = ExportModalMetrics{
    .card_h = 516.0,
    .header_h = 40.0,
    .heading_h = 16.0,
    .row_gap = 32.0,
    .ctrl_h = 28.0,
    .output_heading_y = 42.0,
    .tabs_y = 60.0,
    .format_y = 92.0,
    .motion_y = 124.0,
    .size_y = 156.0,
    .size2_y = 188.0,
    .settings_top = 220.0,
    .overlay_heading_y = 348.0,
    .checks_y = 366.0,
    .dest_heading_y = 398.0,
    .name_y = 416.0,
    .dir_y = 448.0,
    .footer_y = 482.0,
};

/// Size choice widths (`contracts/screen-layout.md` 7.3): 「3D 表示の大きさ」
/// and three presets on the first line, 「3840 × 2160」 and 「その他」 on the second.
pub const export_size_window_w: f32 = 196.0;
pub const export_size_preset_w: f32 = 89.0;
pub const export_size_custom_w: f32 = 72.0;
pub const export_size_gap: f32 = 6.0;
/// Presets on the first line of 「大きさ」.
pub const export_size_line1_presets: usize = 3;
/// Width of a check box of 「オーバーレイ表示」, of a footer button, of the extension.
pub const export_check_w: f32 = 150.0;
pub const export_footer_btn_w: f32 = 96.0;
pub const export_ext_w: f32 = 60.0;
/// Most width of one choice of a settings row.
pub const export_choice_max_w: f32 = 120.0;

/// Completion modal height while it shows the vector SVG warning (`contracts/export-modal.md` 4.1).
pub const export_result_warning_card_h: f32 = 248.0;
/// Height of the `confirm_fallback` modal: the reason (2 lines), 4 tried
/// places, the PNG-sequence line, and the buttons (`012` contracts/gui-behavior.md 1).
pub const export_fallback_card_h: f32 = 248.0;
/// Width of its ［連番PNG で書き出す］ / ［連番PNG で書き直す］ button.
pub const export_fallback_accept_w: f32 = 184.0;

/// Top margin kept above the export settings card.
pub const export_modal_margin: f32 = 12.0;

pub fn exportModalMetrics(density: ExportModalDensity) ExportModalMetrics {
    return switch (density) {
        .standard => export_modal_standard,
        .compact => export_modal_compact,
    };
}

/// Metrics of the form `card` was laid out with (`computeLayout` picks the
/// card height from `exportModalDensity`).
pub fn exportCardMetrics(card: Rect) ExportModalMetrics {
    return if (card.h < export_modal_standard.card_h) export_modal_compact else export_modal_standard;
}
/// Export settings modal form (`data-model.md` 2.3.1): `compact` when the
/// logical screen is lower than the standard card and its top margin.
pub const ExportModalDensity = enum { standard, compact };

/// Form of the export settings modal for the logical screen height `sh`:
/// `compact` below the standard card plus its top margin (598).
pub fn exportModalDensity(sh: f32) ExportModalDensity {
    return if (sh < export_modal_standard.card_h + export_modal_margin) .compact else .standard;
}

/// Parts of the 「その他」 row, left to right (`contracts/export-modal.md` 3.2).
pub const ExportCustomPart = enum { width_label, width_field, times, height_label, height_field, px, range };

/// Layer panel (left column, same slot as the Display Settings / variable cards).
const layer_panel_w: f32 = 348.0;
const layer_compare_header_h: f32 = 66.0;
const layer_row_h: f32 = 114.0;
const max_layer_rows: usize = 5;
pub const compare_hud_w: f32 = 252.0;
pub const compare_hud_row_h: f32 = 36.0;
/// Row height of the export HUD comparison card (pre-011 value, fixed for the export).
pub const export_compare_hud_row_h: f32 = 36.0;
pub const max_compare_hud_rows: usize = 4;
/// Heading of the comparison summary card; a folded card is this tall (`012` FR-011).
pub const compare_hud_header_h: f32 = 28.0;

/// Heading of the comparison summary card: its top `compare_hud_header_h`.
/// Pressing it folds or unfolds the card (`012` FR-011).
pub fn compareHudHeaderRect(card: Rect) Rect {
    return .{ .x = card.x, .y = card.y, .w = card.w, .h = compare_hud_header_h };
}

/// Row `row_idx` of the comparison summary card on the screen (the visible
/// layers in list order). Drawn and hit by this rect (`012` FR-010).
pub fn compareHudRowRect(card: Rect, row_idx: usize) Rect {
    const ry = card.y + 32.0 + @as(f32, @floatFromInt(row_idx)) * compare_hud_row_h;
    return .{ .x = card.x + 8.0, .y = ry, .w = card.w - 16.0, .h = compare_hud_row_h - 2.0 };
}
pub const export_pick_w: f32 = 150.0;

// Completion banner: title line + up to `banner_max_lines` wrapped path lines.
pub const banner_pad: f32 = 10.0;
pub const banner_title_h: f32 = 18.0;
pub const banner_line_h: f32 = 18.0;
pub const banner_max_lines: usize = 4;
pub const banner_path_px: u16 = 13;

/// Vertex `params` for icon strokes drawn in the anti-aliased stroke mode.
/// `x` = how far each stroke edge was pushed outward (see `emitIconAA`).
pub const icon_aa_params = [4]f32{ 0.5, 0.0, 0.0, 4.0 };
pub const mode_hairline: f32 = 5.0;
pub const mode_shadow: f32 = 6.0;

/// Kind of interactive (or merely UI-covering) element under the pointer.
/// A section of a side panel with a heading, which its ∨ folds (`013`
/// FR-028): three on the left, four on the right. 「ファイルの追加・レイヤー」
/// has no heading and does not fold.
pub const SideSection = enum {
    compare_mode,
    offset,
    compare_settings,
    layer_settings,
    points_lines,
    slice,
    analysis,
};

/// A side panel (`013` FR-029); index 0 left, 1 right.
pub const PanelSide = enum { left, right };

pub const WidgetKind = enum {
    none,
    /// The fold button at a side panel's heading; index = `PanelSide`.
    panel_fold,
    /// The open button in the band of a closed side panel; index = `PanelSide`.
    panel_band,
    /// The ∨ of a section heading (`013` FR-028); index = `SideSection`.
    section_fold,
    /// Card / bar background: consumes the pointer but has no hover visual.
    card,
    toolbar,
    gizmo,
    slice_axis,
    slice_track,
    timeline_btn,
    timeline_scrub,
    bg_preset,
    point_slider,
    line_slider,
    /// Theme choice of the preferences: index 0 = ダーク, 1 = ライト (`UI-024`).
    theme_choice,
    modal_close_x,
    modal_close_btn,
    modal_body,
    picker_nav_up,
    picker_shortcut,
    picker_row,
    picker_select_folder,
    /// ［このフォルダを開く］ (file mode): loads `current_dir` as a sequence.
    picker_open_folder,
    picker_sort,
    picker_search,
    picker_path_field,
    picker_scrollbar,
    /// FPS popup card background (no hover visual).
    fps_popup,
    /// FPS popup item: index into `fps_popup_presets`.
    fps_option,
    /// Tab of the export modal (`data-model.md` 9): index into `ExportTab`.
    export_tab,
    export_format,
    export_png_level,
    export_jpeg_slider,
    export_svg_mode,
    /// Loop count stepper: index 0 = minus, 1 = plus.
    export_loop,
    export_codec,
    export_crf_preset,
    export_crf_slider,
    export_preset,
    export_pick_folder,
    export_name_field,
    export_submit,
    /// Export modal HUD toggle: 0 = colorbar, 1 = gizmo, 2 = info.
    export_hud_toggle,
    /// Motion choice: index into `GuiAnimMode` (0 時系列, 1 ターンテーブル, 2 断面スイープ).
    export_anim_mode,
    /// Size choice: index into `ExportSizeChoice` (0 3D 表示の大きさ .. 5 その他).
    export_size_choice,
    /// 「その他」 field: 0 = width, 1 = height.
    export_size_field,
    /// 「書き出し完了」 ［OK］.
    export_result_ok,
    /// ［連番PNG で書き出す］ of the `confirm_fallback` modal (`012` FR-002).
    export_fallback_accept,
    banner_close,
    /// Layer panel row body: index = layer list position.
    layer_row,
    layer_eye,
    /// Layer representation pill: index = position * 4 + mode.
    layer_repr,
    layer_remove,
    layer_add_files,
    layer_add_folder,
    /// Comparison header & per-layer comparison controls (`005-simulation-comparison`).
    compare_hud_toggle,
    compare_layout,
    compare_color_scale,
    compare_common_scalar,
    compare_auto_space,
    compare_reset_offset,
    /// Comparison summary card heading: folds or unfolds the card (`012` US3).
    compare_hud_header,
    /// Comparison summary card row: index = row number, the visible layers
    /// in list order (`012` US3).
    compare_hud_row,
    /// Pane name label of side-by-side comparison: index = pane number
    /// (`012` US3).
    pane_label,
    /// Divider between side-by-side pane columns: index = the left column
    /// (`013` FR-030). Dragged to change the two widths, double-clicked for equal.
    pane_divider,
    /// Layer color mode choice: index = position * 2 + (0 スカラー, 1 単色).
    layer_color_mode,
    /// Layer tint swatch: index = position * palette length + palette index.
    layer_tint_swatch,
    /// Layer opacity choice: index = position * 4 + index into `layer_opacity_choices`.
    layer_opacity,
    /// Opacity slider of the right panel (5〜100%, `013` FR-010): index = position.
    layer_opacity_slider,
    /// The colormap's name, bar and range in the right panel: shows its tip
    /// on hover (`013` data-model 2), no hover visual and no action.
    colormap_area,
    /// Layer X-offset nudge: index = position * 2 + (0 for -X, 1 for +X).
    layer_offset_nudge,
    layer_offset_nudge_y,
    layer_offset_nudge_z,
    compare_time_sync,
    /// Layer-removal toast while `UiSnapshotState.toast_undo` (`FR-015`).
    toast_undo,
    /// Name on the menu bar: index into `menu_model.all_menus`.
    menu_name,
    /// Item of the open menu: index into `menu_model.items(open)`.
    menu_item,
    /// On / off switch of the right panel's 「断面」 section.
    slice_toggle,
    /// `×` of the help card.
    card_close,
    /// ［ショートカット］ of the status bar.
    status_shortcuts,
    /// A 「?」; `index` is the `help_texts.HelpTopic`.
    help,
    /// A pinned tip (or a tip in a card or a modal): pressing it keeps it.
    tooltip,
    /// The closed dropdown showing its value (`013` contracts 3): index = `DropdownKind`.
    dropdown_button,
    /// The open dropdown list's background (no hover visual).
    dropdown_list,
    /// A row of the open dropdown list: index = row (`dropdownRowCount`), not the visible slot.
    dropdown_item,
    /// A category of the preferences modal: index = `PrefsCategory` (`013` FR-015).
    prefs_category,
    /// A switch of the preferences modal: index = `PrefsSwitch`.
    prefs_switch,
    /// An fps choice of the preferences modal: index into `fps_popup_presets`.
    prefs_fps,
};

/// Export modal slider being dragged.
pub const ExportDrag = enum { none, jpeg_quality, crf };

/// Picker text field that takes key input (`handleTextKey`).
pub const PickerTextField = enum { none, search, path };

/// Identity of one widget for hover / pressed tracking.
pub const WidgetId = struct {
    kind: WidgetKind = .none,
    index: u16 = 0,

    pub fn eql(a: WidgetId, b: WidgetId) bool {
        return a.kind == b.kind and a.index == b.index;
    }

    /// True for widgets that draw hover / pressed feedback.
    pub fn isInteractive(self: WidgetId) bool {
        return switch (self.kind) {
            .none, .card, .modal_body, .fps_popup, .tooltip, .dropdown_list, .colormap_area => false,
            else => true,
        };
    }

    pub fn at(kind: WidgetKind, index: usize) WidgetId {
        return .{ .kind = kind, .index = @intCast(@min(index, std.math.maxInt(u16))) };
    }
};

/// Everything that decides what the overlay draws, besides `UiSnapshotState`.
/// `visual_changed` is reported whenever this differs before / after an event.
pub const VisualState = struct {
    hover: WidgetId,
    pressed: WidgetId,
    picker_open: bool,
    picker_mode: PickerMode,
    picker_generation: u32,
    scroll_offset: usize,
    scalar_scroll: usize,
    time_scroll: usize,
    dragging_slice: bool,
    dragging_timeline: bool,
    dragging_point_size: bool,
    dragging_line_width: bool,
    dragging_opacity: bool = false,
    export_open: bool,
    export_text_focus: ExportTextFocus,
    /// Bumped on every edit of a 「その他」 field.
    export_size_edit_gen: u32,
    export_anim_choice: ?GuiAnimMode,
    export_size_choice: ExportSizeChoice,
    /// Bumped on every export setting / folder / name / banner change.
    export_generation: u32,
    dragging_export: ExportDrag,
    fps_popup_open: bool,
    layer_panel_open: bool,
    picker_sort: FilePickerSortOrder,
    picker_text_focus: PickerTextField,
    /// Bumped on every picker search / path input edit.
    picker_text_generation: u32,
    dragging_picker_scroll: bool,
    export_phase: ExportModalPhase,
    layer_scroll: usize,
    menu_open: ?menu_model.MenuId,
    transient: Transient,
    shell_view: ShellView,
    panel_scroll: PanelScroll,
    tooltip: TooltipState,
    section_folded: std.EnumArray(SideSection, bool) = .initFill(false),
    preferences_open: bool = false,
    prefs_category: ui_state.PrefsCategory = .general,
    prefs_scroll: f32 = 0.0,

    pub fn eql(a: VisualState, b: VisualState) bool {
        return a.hover.eql(b.hover) and a.pressed.eql(b.pressed) and
            a.picker_open == b.picker_open and a.picker_mode == b.picker_mode and
            a.picker_generation == b.picker_generation and a.scroll_offset == b.scroll_offset and
            a.scalar_scroll == b.scalar_scroll and a.time_scroll == b.time_scroll and
            a.dragging_slice == b.dragging_slice and a.dragging_timeline == b.dragging_timeline and
            a.dragging_point_size == b.dragging_point_size and
            a.dragging_line_width == b.dragging_line_width and
            a.export_open == b.export_open and a.export_text_focus == b.export_text_focus and
            a.export_size_edit_gen == b.export_size_edit_gen and
            a.export_anim_choice == b.export_anim_choice and a.export_size_choice == b.export_size_choice and
            a.export_generation == b.export_generation and a.dragging_export == b.dragging_export and
            a.fps_popup_open == b.fps_popup_open and a.layer_panel_open == b.layer_panel_open and
            a.picker_sort == b.picker_sort and a.picker_text_focus == b.picker_text_focus and
            a.picker_text_generation == b.picker_text_generation and
            a.dragging_picker_scroll == b.dragging_picker_scroll and
            a.export_phase == b.export_phase and a.layer_scroll == b.layer_scroll and
            a.menu_open == b.menu_open and std.meta.eql(a.transient, b.transient) and
            std.meta.eql(a.shell_view, b.shell_view) and std.meta.eql(a.panel_scroll, b.panel_scroll) and
            std.meta.eql(a.tooltip, b.tooltip) and
            std.meta.eql(a.section_folded.values, b.section_folded.values) and
            a.preferences_open == b.preferences_open and a.prefs_category == b.prefs_category and
            a.prefs_scroll == b.prefs_scroll;
    }
};

test "023 FR-013: estimateTextWidth gives the marks no width" {
    try std.testing.expectEqual(estimateTextWidth("書き出す画像", 12), estimateTextWidth("書き出す\u{2060}画\u{200B}像", 12));
}
