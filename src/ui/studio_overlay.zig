//! Design-token driven 2D Studio UI overlay vertex generator, click-only
//! visual file / folder browser, and hit-test / hover / drag interaction
//! controller (`FR-001`..`FR-006`, `FR-010`, `FR-012`, `FR-013`).
//!
//! Emits 48-byte `UiVertex` triangles matching `shaders/ui.vert` and
//! `shaders/ui.frag`:
//! - `0.0`: Rounded SDF cards, pills, buttons, and slider thumbs
//! - `1.0`: R8_UNORM dynamic glyph atlas text (`GlyphAtlas`)
//! - `2.0`: Viridis vertical scalar colorbar with rounded corners
//! - `3.0`: Solid primitives (oriented XYZ gizmo axis lines and scrims)
//! - `4.0`: Anti-aliased vector icon strokes (`vector_icons`)
//! - `5.0`: 1px hairline card / control borders
//! - `6.0`: SDF soft drop shadows under cards and modals
//!
//! Colors come from `design_tokens` (Dark / Light) and widget states from
//! `design_tokens.widgetStyleFlags`. Every pointer handler returns a
//! `UiEventResult` whose `visual_changed` flag follows
//! `uiRedrawConsistencyInv` in `specs/003-cross-platform/ui_viewport.qnt`.

const std = @import("std");
const builtin = @import("builtin");
const glyph_atlas = @import("font").glyph_atlas;
const design_tokens = @import("base").design_tokens;
const vector_icons = @import("vector_icons.zig");
const ui_scale = @import("base").ui_scale;
const camera = @import("render").camera;
const vk_context = @import("render").vk_context;
const plane_slice = @import("mesh").plane_slice;
const zip_source = @import("io").zip_source;
const paths = @import("platform").paths;
const playback_controller = @import("mesh").playback_controller;
const soa = @import("data").soa_mesh;
const dataset_sequence = @import("mesh").dataset_sequence;
const layer_manager = @import("mesh").layer_manager;
const export_config = @import("export_config");
const ffmpeg_locator = @import("export").ffmpeg_locator;
const png_writer = @import("export").png_writer;
const jpeg_writer = @import("export").jpeg_writer;
const svg_writer = @import("export").svg_writer;
const shell_layout = @import("base").shell_layout;
const export_hud_layout = @import("export_hud_layout.zig");
const ExportHudLayout = export_hud_layout.ExportHudLayout;
const menu_model = @import("menu_model.zig");
const help_texts = @import("help_texts.zig");
const ui_vertex = @import("render").ui_vertex;
const ui_state = @import("ui_state.zig");
const overlay_logic = @import("overlay_logic.zig");
const picker_logic = @import("picker_logic.zig");
const text_utf8 = @import("text_utf8.zig");
const overlay_layout = @import("overlay_layout.zig");
const env_vars = @import("platform").env_vars;
const overlay_texts = @import("overlay_texts.zig");
const toolbar_model = @import("toolbar_model.zig");

pub const UiVertex = ui_vertex.UiVertex;
pub const UiPushConstants = ui_vertex.UiPushConstants;

pub const UiAction = ui_state.UiAction;
pub const LayerOffsetNudge = ui_state.LayerOffsetNudge;
pub const LayerRowView = ui_state.LayerRowView;
pub const LayerReprRequest = ui_state.LayerReprRequest;
pub const LayerColorModeRequest = ui_state.LayerColorModeRequest;
pub const LayerTintRequest = ui_state.LayerTintRequest;
pub const LayerOpacityRequest = ui_state.LayerOpacityRequest;
pub const layer_opacity_choices = ui_state.layer_opacity_choices;
const layer_opacity_labels = ui_state.layer_opacity_labels;
const layer_color_modes = ui_state.layer_color_modes;
const layer_color_mode_labels = ui_state.layer_color_mode_labels;
const layerOpacityChoiceIndex = ui_state.layerOpacityChoiceIndex;
const layerTintChoiceIndex = ui_state.layerTintChoiceIndex;
pub const ExportModalPhase = ui_state.ExportModalPhase;
const export_progress_bar_h = ui_state.export_progress_bar_h;
const export_spinner_d = ui_state.export_spinner_d;
const export_spinner_lines = ui_state.export_spinner_lines;
pub const ExportProgressView = ui_state.ExportProgressView;
pub const UiEventResult = ui_state.UiEventResult;
pub const ScalarChoice = ui_state.ScalarChoice;
pub const TimeAxisChoice = ui_state.TimeAxisChoice;
pub const PickerMode = ui_state.PickerMode;
pub const exportCodecWarning = ui_state.exportCodecWarning;
pub const ExportSettings = ui_state.ExportSettings;
pub const ExportSizeChoice = ui_state.ExportSizeChoice;
pub const ExportSizePreset = ui_state.ExportSizePreset;
pub const export_size_presets = ui_state.export_size_presets;
const export_size_choice_count = ui_state.export_size_choice_count;
pub const ExportSizeRange = ui_state.ExportSizeRange;
pub const export_width_range = ui_state.export_width_range;
pub const export_height_range = ui_state.export_height_range;
const export_size_range_text = ui_state.export_size_range_text;
pub const GuiAnimMode = ui_state.GuiAnimMode;
const gui_anim_labels = ui_state.gui_anim_labels;
pub const ExportTextFocus = ui_state.ExportTextFocus;
pub const GuiExportPlan = ui_state.GuiExportPlan;
pub const effectiveAnimMode = ui_state.effectiveAnimMode;
const exportSizeOf = ui_state.exportSizeOf;
const exportSizeLabelFor = ui_state.exportSizeLabelFor;
pub const resolveGuiExport = ui_state.resolveGuiExport;
pub const ExportSection = ui_state.ExportSection;
pub const exportSectionsFor = ui_state.exportSectionsFor;
pub const ExportRequest = ui_state.ExportRequest;
pub const TextKey = ui_state.TextKey;
pub const exportFallbackNote = ui_state.exportFallbackNote;
pub const formatExportBannerAlloc = ui_state.formatExportBannerAlloc;
pub const UiSnapshotState = ui_state.UiSnapshotState;
pub const ShellView = ui_state.ShellView;
pub const MenuState = ui_state.MenuState;
pub const TooltipState = ui_state.TooltipState;
pub const HelpCard = ui_state.HelpCard;
pub const Transient = ui_state.Transient;
pub const PanelScroll = ui_state.PanelScroll;
pub const ExportTab = ui_state.ExportTab;
const stateScale = ui_state.stateScale;
const pointerToLogical = ui_state.pointerToLogical;
pub const activeLayerRow = ui_state.activeLayerRow;
pub const activeLayerStepLine = ui_state.activeLayerStepLine;

/// `exportSizeLabelFor` with the 3D view of `state` with both panels open
/// (a new overlay); the modal itself uses `StudioOverlay.exportSizeChoiceText`.
fn exportSizeChoiceLabel(buf: []u8, choice: ExportSizeChoice, state: UiSnapshotState) []const u8 {
    const scene = shell_layout.sceneRectPx(StudioOverlay.shellFor(.{}, state), stateScale(state));
    return exportSizeLabelFor(buf, choice, scene.w, scene.h);
}

pub const UiDrawSegment = ui_vertex.UiDrawSegment;

/// Rect in logical pixels. One type with `shell_layout.Rect` (011), so the
/// shell regions and the export HUD layout pass to the draw functions as is.
pub const Rect = shell_layout.Rect;

pub const FilePickerSortOrder = picker_logic.FilePickerSortOrder;
pub const PickerKindBadge = picker_logic.PickerKindBadge;
pub const PickerEntry = picker_logic.PickerEntry;

/// Frame rates of the timeline FPS popup, top to bottom (`FR-007`).
pub const fps_popup_presets = [_]f32{ 5.0, 15.0, 24.0, 30.0, 60.0, 120.0 };

const toolbar_buttons = toolbar_model.toolbar_buttons;
pub const UiControl = overlay_layout.UiControl;

/// Name of an area of the screen for the tests (T061): the regions of
/// `contracts/screen-layout.md` 1・2, the panel sections and the parts over
/// the 3D view. `StudioOverlay.uiRegionRect` gives its rect.
pub const UiRegion = union(enum) {
    menu_bar,
    toolbar,
    left_panel,
    right_panel,
    scene,
    scene_visible,
    status_bar,
    /// Heading (triangle and title) of a left panel section: 0 「データ」, 1 「レイヤー (N)」, 2 「変数」.
    left_section_header: u8,
    /// Contents of a left panel section; `null` while it is closed.
    left_section_body: u8,
    /// Right panel section: 0 「表示モード」, 1 「点と線」, 2 「断面」, 3 「カラーマップ」.
    right_section: u8,
    /// The part of a panel that scrolls (below its heading), and the whole
    /// height of what scrolls in it (unscrolled).
    left_viewport,
    left_content,
    right_viewport,
    right_content,
    /// The one sentence of the left panel without data.
    left_no_data,
    /// Status bar item: 0 state, 1 memory, 2 renderer, 3 ［ショートカット］.
    status_item: u8,
    gizmo,
    compare_table,
    legend,
    toast,
    banner,
    timeline,
    fps_popup,
    /// The guide without data, its heading, its note and its extension badges (0..12).
    welcome,
    welcome_heading,
    welcome_note,
    welcome_badge: u8,
    /// Label of a side-by-side pane.
    pane_label: u8,
    /// 1px line between toolbar groups: 0 left | view, 1 view | right.
    toolbar_separator: u8,
    /// The open menu (its items).
    menu_dropdown,
    settings_card,
    help_card,
    /// The tip shown now (`child_tip`, else `pinned`, else `hover`; T076).
    tooltip,
    /// The 「ステップ: i / n t=…」 line of the active layer (two or more layers).
    data_step_line,
};

/// `UiAction` of a menu command the host runs (quit, reset view, grid floor,
/// bounding box, full screen), or `null` for the commands the overlay runs
/// itself or maps to an action of its own (`StudioOverlay.runCommand`).
fn hostCommandAction(cmd: menu_model.Command) ?UiAction {
    return switch (cmd) {
        .quit, .reset_view, .toggle_grid_floor, .toggle_bounds_box, .toggle_fullscreen => .{ .command = cmd },
        .open_file, .open_folder, .export_media, .open_settings, .undo_layer_removal, .toggle_left_panel, .toggle_right_panel, .toggle_side_panels, .toggle_gizmo, .toggle_colorbar, .open_background, .show_shortcuts, .show_about => null,
    };
}

/// Width of a menu bar name: its text (13px, full-width glyphs) plus 10 on
/// each side (`contracts/screen-layout.md` 1).
fn menuNameWidth(menu: menu_model.MenuId) f32 {
    const n = std.unicode.utf8CountCodepoints(menu_model.menuLabel(menu)) catch 0;
    return @as(f32, @floatFromInt(n)) * menu_name_px + menu_name_pad * 2.0;
}

const menu_name_px: f32 = 13.0;
const menu_name_pad: f32 = 10.0;
/// First name from the left edge of the menu bar.
const menu_bar_inset: f32 = 4.0;
const menu_dropdown_w: f32 = 280.0;
const menu_dropdown_pad: f32 = 4.0;
const menu_item_h: f32 = 28.0;
/// Space for the on / off mark left of an item's name.
const menu_mark_w: f32 = 24.0;

const left_heading_h = overlay_layout.left_heading_h;
const left_section_header_h = overlay_layout.left_section_header_h;
const left_pad_x = overlay_layout.left_pad_x;
const left_body_pad_top = overlay_layout.left_body_pad_top;
const left_body_pad_bottom = overlay_layout.left_body_pad_bottom;
const data_line_h = overlay_layout.data_line_h;
const left_ctrl_h = overlay_layout.left_ctrl_h;
const left_gap = overlay_layout.left_gap;
const left_sub_h = overlay_layout.left_sub_h;
const layer_details_h = overlay_layout.layer_details_h;
const layer_compare_block_h = overlay_layout.layer_compare_block_h;
const panel_scroll_step = overlay_layout.panel_scroll_step;
const left_no_data_text = overlay_texts.left_no_data_text;
const card_header_h = overlay_layout.card_header_h;
const card_pad = overlay_layout.card_pad;
const card_close_size = overlay_layout.card_close_size;
const settings_card_w = overlay_layout.settings_card_w;
const settings_bg_btn_h = overlay_layout.settings_bg_btn_h;
const card_screen_margin = overlay_layout.card_screen_margin;
const card_close_inset = overlay_layout.card_close_inset;
const settings_screen_margins = overlay_layout.settings_screen_margins;
const settings_card_drop = overlay_layout.settings_card_drop;
const settings_label_h = overlay_layout.settings_label_h;
const settings_label_gap = overlay_layout.settings_label_gap;
const settings_choices_dy = overlay_layout.settings_choices_dy;
const settings_theme_btn_h = overlay_layout.settings_theme_btn_h;
const settings_btn_gap = overlay_layout.settings_btn_gap;
const settings_section_gap = overlay_layout.settings_section_gap;
const status_gap = overlay_layout.status_gap;
const status_px = overlay_layout.status_px;
const help_shortcuts = overlay_texts.help_shortcuts;
const help_shortcuts_common = overlay_texts.help_shortcuts_common;
const helpShortcutsFor = overlay_texts.helpShortcutsFor;
const helpShortcutKeys = overlay_texts.helpShortcutKeys;
const help_about_lines = overlay_texts.help_about_lines;
const SettingsGeo = overlay_layout.SettingsGeo;

/// The settings card under ［設定］ of the toolbar, its right edge on the
/// button's, kept in the window.
fn settingsGeoFor(toolbar: Rect, screen_w: f32) SettingsGeo {
    const btn = StudioOverlay.toolbarButtonRect(toolbar, toolbarIndexOf(.open_settings));
    const w = @min(settings_card_w, @max(1.0, screen_w - settings_screen_margins));
    const x = std.math.clamp(btn.x + btn.w - w, card_screen_margin, @max(card_screen_margin, screen_w - w - card_screen_margin));
    const theme_y = card_header_h;
    const bg_y = theme_y + settings_label_h + settings_label_gap + settings_theme_btn_h + settings_section_gap;
    const h = bg_y + settings_label_h + settings_label_gap + settings_bg_btn_h + card_pad;
    const card = Rect{ .x = x, .y = toolbar.y + toolbar.h + settings_card_drop, .w = w, .h = h };
    const inner_x = card.x + card_pad;
    const inner_w = card.w - card_pad * 2.0;
    var g: SettingsGeo = .{
        .card = card,
        .close = .{ .x = card.x + card.w - card_close_inset - card_close_size, .y = card.y + card_close_inset, .w = card_close_size, .h = card_close_size },
        .theme_label = .{ .x = inner_x, .y = card.y + theme_y, .w = inner_w, .h = settings_label_h },
        .themes = undefined,
        .bg_label = .{ .x = inner_x, .y = card.y + bg_y, .w = inner_w, .h = settings_label_h },
        .backgrounds = undefined,
    };
    const theme_w = (inner_w - settings_btn_gap) / 2.0;
    for (&g.themes, 0..) |*r, k| r.* = .{ .x = inner_x + @as(f32, @floatFromInt(k)) * (theme_w + settings_btn_gap), .y = card.y + theme_y + settings_choices_dy, .w = theme_w, .h = settings_theme_btn_h };
    const n: f32 = @floatFromInt(background_presets.len);
    // The 「?」 of 「テーマ」 after the choices (`contracts/help-texts.md` 3).
    const bg_w = (inner_w - help_slot_w - settings_btn_gap * (n - 1.0)) / n;
    for (&g.backgrounds, 0..) |*r, k| r.* = .{ .x = inner_x + @as(f32, @floatFromInt(k)) * (bg_w + settings_btn_gap), .y = card.y + bg_y + settings_choices_dy, .w = bg_w, .h = settings_bg_btn_h };
    return g;
}

const helpGeoFor = overlay_layout.helpGeoFor;
const helpRowRect = overlay_layout.helpRowRect;
const StatusTexts = overlay_texts.StatusTexts;
const status_shortcuts_label = overlay_texts.status_shortcuts_label;
const statusItemRects = overlay_layout.statusItemRects;
const help_mark_size = overlay_layout.help_mark_size;
const help_slot_w = overlay_layout.help_slot_w;
const tip_max_w = overlay_layout.tip_max_w;
const tip_pad = overlay_layout.tip_pad;
const tip_title_px = overlay_layout.tip_title_px;
const tip_body_px = overlay_layout.tip_body_px;
const tip_line_h = overlay_layout.tip_line_h;
const tip_max_lines = overlay_layout.tip_max_lines;
const help_right_topics = overlay_texts.help_right_topics;
const help_left_topics = overlay_texts.help_left_topics;
const export_help_topics = overlay_texts.export_help_topics;
const export_help_mark_size = overlay_layout.export_help_mark_size;
const export_help_gap = overlay_layout.export_help_gap;
const helpAtEnd = overlay_layout.helpAtEnd;
const helpAfter = overlay_layout.helpAfter;
const helpIsChild = overlay_texts.helpIsChild;
const legend_w = overlay_layout.legend_w;
const legend_h = overlay_layout.legend_h;
const welcome_exts = overlay_layout.welcome_exts;
const welcome_heading_text = overlay_texts.welcome_heading_text;
const welcome_note_text = overlay_texts.welcome_note_text;
const welcome_heading_px = overlay_layout.welcome_heading_px;
const welcome_note_px = overlay_layout.welcome_note_px;
const welcome_heading_line_h = overlay_layout.welcome_heading_line_h;
const welcome_note_line_h = overlay_layout.welcome_note_line_h;
const welcome_max_lines = overlay_layout.welcome_max_lines;
const welcomeGeo = overlay_layout.welcomeGeo;
const slot_no_cap = overlay_layout.slot_no_cap;
const slotRect = overlay_layout.slotRect;
const wrapLineCount = overlay_layout.wrapLineCount;
const timelineShown = overlay_layout.timelineShown;
const toolbarKindOf = overlay_layout.toolbarKindOf;
const PartLayer = overlay_layout.PartLayer;
const DrawnPart = overlay_layout.DrawnPart;
const toolbarIndexOf = toolbar_model.toolbarIndexOf;
const toolbar_min_label_pad = overlay_layout.toolbar_min_label_pad;
const toolbar_gap = overlay_layout.toolbar_gap;
const toolbar_group_gap = overlay_layout.toolbar_group_gap;
const toolbar_pad_x = overlay_layout.toolbar_pad_x;
const toolbar_btn_h = overlay_layout.toolbar_btn_h;
const toolbar_compact_btn_w = overlay_layout.toolbar_compact_btn_w;
const gizmo_size = overlay_layout.gizmo_size;
const picker_row_h = overlay_layout.picker_row_h;
const picker_btn_h = overlay_layout.picker_btn_h;
const picker_btn_gap = overlay_layout.picker_btn_gap;
const picker_up_w = overlay_layout.picker_up_w;

const picker_label_px = picker_logic.picker_label_px;

const picker_field_h = overlay_layout.picker_field_h;
const picker_sort_w = overlay_layout.picker_sort_w;
const picker_scrollbar_w = overlay_layout.picker_scrollbar_w;
const picker_badge_w = overlay_layout.picker_badge_w;
const max_picker_search_len = overlay_layout.max_picker_search_len;
const fps_btn_index = overlay_layout.fps_btn_index;
const fps_popup_w = overlay_layout.fps_popup_w;
const fps_popup_pad = overlay_layout.fps_popup_pad;
const fps_item_h = overlay_layout.fps_item_h;
const section_inset = overlay_layout.section_inset;
const panel_w = overlay_layout.panel_w;
const panel_pad = overlay_layout.panel_pad;
const panel_label_h = overlay_layout.panel_label_h;
const panel_btn_h = overlay_layout.panel_btn_h;
const panel_slider_h = overlay_layout.panel_slider_h;
const panel_row_h = overlay_layout.panel_row_h;
const representation_modes = overlay_layout.representation_modes;
const representation_labels = overlay_texts.representation_labels;
const representation_icons = overlay_layout.representation_icons;
const background_presets = overlay_layout.background_presets;
const background_labels = overlay_texts.background_labels;
const export_formats = overlay_layout.export_formats;
const export_format_labels = overlay_texts.export_format_labels;
const export_tab_labels = overlay_texts.export_tab_labels;
const png_levels = overlay_layout.png_levels;
const png_level_labels = overlay_texts.png_level_labels;
const svg_modes = overlay_layout.svg_modes;
const svg_mode_labels = overlay_texts.svg_mode_labels;
const video_codecs = overlay_layout.video_codecs;
const encoder_presets = overlay_layout.encoder_presets;
const encoder_preset_labels = overlay_texts.encoder_preset_labels;
const crf_preset_labels = overlay_texts.crf_preset_labels;
const max_loop_count = overlay_layout.max_loop_count;
const default_export_file_name = overlay_layout.default_export_file_name;
const max_export_name_len = overlay_layout.max_export_name_len;
const max_size_edit_digits = overlay_layout.max_size_edit_digits;
const export_label_w = overlay_layout.export_label_w;
const export_size_window_w = overlay_layout.export_size_window_w;
const export_size_preset_w = overlay_layout.export_size_preset_w;
const export_size_custom_w = overlay_layout.export_size_custom_w;
const export_size_gap = overlay_layout.export_size_gap;
const export_size_line1_presets = overlay_layout.export_size_line1_presets;
const export_check_w = overlay_layout.export_check_w;
const export_footer_btn_w = overlay_layout.export_footer_btn_w;
const export_ext_w = overlay_layout.export_ext_w;
const export_choice_max_w = overlay_layout.export_choice_max_w;
const export_result_warning_card_h = overlay_layout.export_result_warning_card_h;
const export_modal_margin = overlay_layout.export_modal_margin;
const exportModalMetrics = overlay_layout.exportModalMetrics;
const exportCardMetrics = overlay_layout.exportCardMetrics;
const export_hud_labels = overlay_texts.export_hud_labels;
pub const ExportModalDensity = overlay_layout.ExportModalDensity;
pub const exportModalDensity = overlay_layout.exportModalDensity;
pub const ExportCustomPart = overlay_layout.ExportCustomPart;
const compare_hud_w = overlay_layout.compare_hud_w;
const compare_hud_row_h = overlay_layout.compare_hud_row_h;
const export_compare_hud_row_h = overlay_layout.export_compare_hud_row_h;
const max_compare_hud_rows = overlay_layout.max_compare_hud_rows;
const export_pick_w = overlay_layout.export_pick_w;
const banner_pad = overlay_layout.banner_pad;
const banner_title_h = overlay_layout.banner_title_h;
const banner_line_h = overlay_layout.banner_line_h;
const banner_max_lines = overlay_layout.banner_max_lines;
const banner_path_px = overlay_layout.banner_path_px;
const icon_aa_params = overlay_layout.icon_aa_params;
const mode_hairline = overlay_layout.mode_hairline;
const mode_shadow = overlay_layout.mode_shadow;
const WidgetKind = overlay_layout.WidgetKind;
const ExportDrag = overlay_layout.ExportDrag;
const PickerTextField = overlay_layout.PickerTextField;
const WidgetId = overlay_layout.WidgetId;
const VisualState = overlay_layout.VisualState;

/// Design-token driven UI overlay generator and pointer interaction state machine.
pub const StudioOverlay = struct {
    io: std.Io,
    gpa: std.mem.Allocator,
    atlas: glyph_atlas.GlyphAtlas,
    vertices: std.ArrayList(UiVertex) = .empty,
    /// Token set of the frame being built (`UiSnapshotState.display.theme`).
    tok: *const design_tokens.DesignTokens = &design_tokens.dark,
    /// UI scale of the frame being built (`UiSnapshotState.ui_scale`; 1.0 for
    /// the export HUD). Set at the start of every vertex build, like `tok`.
    frame_scale: f32 = 1.0,

    file_picker_open: bool = false,
    picker_mode: PickerMode = .open_file,
    /// The open-file picker was opened by ［フォルダを開く］ (title and toolbar
    /// highlight); reset by every `openPicker`.
    picker_for_open_folder: bool = false,
    /// Bumped on every picker open / close / navigation (drives `visual_changed`).
    picker_generation: u32 = 0,
    current_dir: std.ArrayList(u8) = .empty,
    work_dir: std.ArrayList(u8) = .empty,
    home_dir: std.ArrayList(u8) = .empty,
    entries: std.ArrayList(PickerEntry) = .empty,
    scroll_offset: usize = 0,
    selected_load_path: ?[]u8 = null,
    selected_folder: ?[]u8 = null,
    /// Picker shortcut bar (`paths.collectShortcuts`), collected on first open.
    shortcuts: ?paths.ShortcutList = null,
    /// Picker list order (default: newest first).
    picker_sort: FilePickerSortOrder = .modified_desc,
    /// Filename filter (case-insensitive substring), `picker_search_buf[0..picker_search_len]`.
    picker_search_buf: [max_picker_search_len]u8 = undefined,
    picker_search_len: usize = 0,
    /// Path input bar text while it has focus (filled from `current_dir` on focus).
    picker_path_input: std.ArrayList(u8) = .empty,
    picker_text_focus: PickerTextField = .none,
    picker_text_generation: u32 = 0,
    dragging_picker_scroll: bool = false,
    /// Pointer offset from the scrollbar thumb top while dragging it.
    picker_scroll_grab: f32 = 0.0,

    /// Timeline FPS popup (`layer_sync.qnt` `fps_popup_open`). Closed whenever a
    /// modal (picker / export) opens (`popupExclusivityInv`).
    fps_popup_open: bool = false,
    /// Layer panel toggled by ［レイヤー (N)］ (left column; exclusive with the
    /// Display Settings and variable cards).
    layer_panel_open: bool = false,
    layer_scroll: usize = 0,

    /// Export modal phase. `export_modal_open` is true exactly in `.configuring`.
    export_phase: ExportModalPhase = .closed,
    /// The 「書き出し中...」 card has been built into a vertex buffer since
    /// `exporting_progress` began (`exportProgressFlushInv`, see `isExportProgressPainted`).
    export_progress_painted: bool = false,
    /// 「書き出し完了」 full path, or the failure reason in `.failed`.
    export_result_text: std.ArrayList(u8) = .empty,
    export_result_reason: export_config.FallbackReason = .none,
    /// 「ffmpeg: 同梱（/path）」 line of the completion modal (`EXP-015`); empty when no video.
    export_result_ffmpeg: std.ArrayList(u8) = .empty,
    /// Vector SVG over-limit warning of the completion modal (`data-model.md`
    /// 2.4); empty when none.
    export_result_warning: std.ArrayList(u8) = .empty,

    hover_pos: ?[2]f32 = null,
    hover_id: WidgetId = .{},
    pressed_id: WidgetId = .{},
    dragging_slice: bool = false,
    dragging_timeline: bool = false,
    dragging_point_size: bool = false,
    dragging_line_width: bool = false,
    /// Box of the slider being dragged (logical, set at the press; T070).
    drag_box: ?Rect = null,

    display_panel_open: bool = false,
    variables_panel_open: bool = false,
    scalar_scroll: usize = 0,
    time_scroll: usize = 0,

    /// Export Settings & Destination Folder modal (`FR-007`..`FR-009`).
    export_modal_open: bool = false,
    export_settings: ExportSettings = .{},
    /// Destination folder (the working folder until a remembered or picked one).
    export_dir: std.ArrayList(u8) = .empty,
    /// The user picked `export_dir` in this session; reopening the modal keeps it
    /// instead of reloading the remembered folder.
    export_dir_picked: bool = false,
    export_file_name: std.ArrayList(u8) = .empty,
    /// Export modal text field taking key input (`data-model.md` 2.2).
    export_text_focus: ExportTextFocus = .none,
    /// 「その他」 edit while `export_text_focus` is `width` / `height`:
    /// `size_edit[0..size_edit_len]` (ASCII digits), and the value before it.
    size_edit: [8]u8 = undefined,
    size_edit_len: u8 = 0,
    size_edit_before: u16 = 0,
    /// The whole edit is selected (just focused): the first digit replaces
    /// it and Backspace clears it.
    size_edit_selected: bool = false,
    export_size_edit_gen: u32 = 0,
    /// `video_exporter.lastExportDirStatePathAlloc` result, `null` when unknown.
    export_state_path: ?[]u8 = null,
    export_generation: u32 = 0,
    dragging_export: ExportDrag = .none,
    /// Completion banner (full saved path), shown until closed or replaced.
    banner_visible: bool = false,
    banner_path: std.ArrayList(u8) = .empty,
    banner_reason: export_config.FallbackReason = .none,
    /// GUI-only view switches (`ShellView`); read with `shellView()`.
    shell_view: ShellView = .{},
    panel_scroll: PanelScroll = .{},
    menu_state: MenuState = .{},
    transient: Transient = .none,
    tooltip: TooltipState = .{},
    /// Logical rect of the tip drawn by the last build (`UiRegion.tooltip`, hit tests).
    tip_rect: ?Rect = null,
    /// Logical width of the label or heading text each 「?」 of the export modal
    /// follows (order of `export_help_topics`), measured by the last build.
    export_help_text_w: [export_help_topics.len]f32 = @splat(0.0),
    /// The 「?」 whose tip a press just hid: no hover tip for it until the pointer leaves it.
    help_hover_off: ?help_texts.HelpTopic = null,
    /// Tests only (T060): when set, each build lists its pressable parts in `drawn_parts`.
    record_parts: bool = false,
    drawn_parts: std.ArrayList(DrawnPart) = .empty,
    /// Layer of the parts being drawn (`DrawnPart.layer`).
    part_layer: PartLayer = .shell,
    /// Segments of the last vertex build; `drawSegments` returns them.
    draw_segments: std.ArrayList(UiDrawSegment) = .empty,
    /// First vertex and clip of the segment being emitted (`beginClip`).
    segment_first: u32 = 0,
    segment_clip: ?shell_layout.PixelRect = null,

    /// Initializes `StudioOverlay`, loading the font into `GlyphAtlas` and resolving
    /// the working directory and home directory for the click-only file picker.
    /// Picker shortcuts are collected lazily on the first `openFilePicker`.
    pub fn init(io: std.Io, gpa: std.mem.Allocator, font_bytes: []const u8, atlas_dim: u32) !StudioOverlay {
        var atlas = try glyph_atlas.GlyphAtlas.init(gpa, font_bytes, atlas_dim);
        errdefer atlas.deinit();

        var overlay = StudioOverlay{
            .io = io,
            .gpa = gpa,
            .atlas = atlas,
        };
        errdefer overlay.deinit();

        var cwd_buf: [4096]u8 = undefined;
        const cwd_len = std.Io.Dir.cwd().realPath(io, &cwd_buf) catch 0;
        const initial_dir = if (cwd_len > 0) cwd_buf[0..cwd_len] else ".";
        try overlay.work_dir.appendSlice(gpa, initial_dir);
        try overlay.current_dir.appendSlice(gpa, initial_dir);
        try overlay.export_dir.appendSlice(gpa, initial_dir);
        try overlay.export_file_name.appendSlice(gpa, default_export_file_name);

        if (resolveHomeDir(io, gpa)) |home| {
            defer gpa.free(home);
            try overlay.home_dir.appendSlice(gpa, home);
        }

        return overlay;
    }

    /// Releases all vertex, directory, shortcut, and glyph atlas memory owned by the overlay.
    pub fn deinit(self: *StudioOverlay) void {
        self.clearEntries();
        self.entries.deinit(self.gpa);
        self.current_dir.deinit(self.gpa);
        self.work_dir.deinit(self.gpa);
        self.home_dir.deinit(self.gpa);
        self.picker_path_input.deinit(self.gpa);
        self.export_dir.deinit(self.gpa);
        self.export_file_name.deinit(self.gpa);
        self.banner_path.deinit(self.gpa);
        self.export_result_text.deinit(self.gpa);
        self.export_result_ffmpeg.deinit(self.gpa);
        self.export_result_warning.deinit(self.gpa);
        self.draw_segments.deinit(self.gpa);
        self.drawn_parts.deinit(self.gpa);
        if (self.export_state_path) |p| {
            self.gpa.free(p);
            self.export_state_path = null;
        }
        if (self.selected_load_path) |p| {
            self.gpa.free(p);
            self.selected_load_path = null;
        }
        if (self.selected_folder) |p| {
            self.gpa.free(p);
            self.selected_folder = null;
        }
        if (self.shortcuts) |*list| {
            list.deinit(self.gpa);
            self.shortcuts = null;
        }
        self.vertices.deinit(self.gpa);
        self.atlas.deinit();
    }

    /// Logical size of `text` at `px_size`, measured at the frame's physical
    /// text size (`ui_scale.textPx`) and divided by `frame_scale`.
    fn measureText(self: *StudioOverlay, text: []const u8, px_size: u16, tabular_nums: bool) !glyph_atlas.TextSize {
        const s = self.frame_scale;
        const size = try self.atlas.measureUtf8(text, ui_scale.textPx(px_size, s), tabular_nums);
        return .{ .width = size.width / s, .height = size.height / s };
    }

    /// Logical line metrics at `px_size` (from the physical text size).
    fn lineMetrics(self: *const StudioOverlay, px_size: u16) glyph_atlas.LineMetrics {
        const s = self.frame_scale;
        const lm = self.atlas.lineMetricsPx(ui_scale.textPx(px_size, s));
        return .{ .ascent = lm.ascent / s, .descent = lm.descent / s, .line_height = lm.line_height / s };
    }

    /// Changes the glyph atlas side (`ui_scale.atlasDim`). Same side: nothing.
    /// Another side: the shelves and cached glyphs are dropped, `generation`
    /// goes up by one and `dirty` is set (`data-model.md` 2.6).
    pub fn setAtlasDim(self: *StudioOverlay, dim: u32) !void {
        try self.atlas.resize(dim);
    }

    /// Returns a pointer to the dynamic `GlyphAtlas` for GPU texture upload.
    pub fn atlasPtr(self: *StudioOverlay) *glyph_atlas.GlyphAtlas {
        return &self.atlas;
    }

    /// Opens the click-only visual file picker and refreshes directory entries for `current_dir`.
    pub fn openFilePicker(self: *StudioOverlay) void {
        self.openPicker(.open_file);
    }

    /// Opens the click-only picker in destination-folder mode. Confirming
    /// ［このフォルダを選択］ returns `UiAction.folder_selected`.
    pub fn openFolderPicker(self: *StudioOverlay) void {
        self.openPicker(.choose_folder);
    }

    /// Opens the picker modal in `mode` (shared by file and folder selection).
    pub fn openPicker(self: *StudioOverlay, mode: PickerMode) void {
        self.clearForModal();
        self.file_picker_open = true;
        self.picker_mode = mode;
        self.picker_for_open_folder = false;
        self.dragging_slice = false;
        self.dragging_timeline = false;
        self.dragging_point_size = false;
        self.dragging_line_width = false;
        self.dragging_export = .none;
        self.dragging_picker_scroll = false;
        self.pressed_id = .{};
        self.scroll_offset = 0;
        // A modal never coexists with the FPS popup (`popupExclusivityInv`).
        self.fps_popup_open = false;
        self.picker_text_focus = .none;
        self.ensureShortcuts();
        self.refreshFilePickerEntries();
        self.picker_generation +%= 1;
    }

    /// Closes the visual file picker modal.
    pub fn closeFilePicker(self: *StudioOverlay) void {
        if (self.file_picker_open) {
            self.picker_generation +%= 1;
            // The picker's tip goes with it (`childTipParentInv`).
            self.tooltip.child_tip = null;
            self.tooltip.hover = null;
        }
        self.file_picker_open = false;
        self.picker_text_focus = .none;
        self.dragging_picker_scroll = false;
        self.pressed_id = .{};
    }

    /// Current picker list order.
    pub fn pickerSortOrder(self: *const StudioOverlay) FilePickerSortOrder {
        return self.picker_sort;
    }

    /// Changes the picker list order and re-sorts the listed entries.
    pub fn setPickerSortOrder(self: *StudioOverlay, order: FilePickerSortOrder) void {
        if (self.picker_sort == order) return;
        self.picker_sort = order;
        sortPickerEntries(self.entries.items, order);
        self.scroll_offset = 0;
        self.picker_generation +%= 1;
    }

    /// Current picker filename filter.
    pub fn pickerSearchQuery(self: *const StudioOverlay) []const u8 {
        return self.picker_search_buf[0..self.picker_search_len];
    }

    /// Replaces the picker filename filter (cut at 128 bytes on a UTF-8 boundary).
    pub fn setPickerSearchQuery(self: *StudioOverlay, query: []const u8) void {
        self.picker_search_len = 0;
        var idx: usize = 0;
        while (idx < query.len) {
            self.appendPickerSearchCodepoint(nextUtf8Codepoint(query, &idx));
        }
        self.scroll_offset = 0;
        self.picker_text_generation +%= 1;
    }

    /// True while the timeline FPS popup is open.
    pub fn isFpsPopupOpen(self: *const StudioOverlay) bool {
        return self.fps_popup_open;
    }

    pub fn closeFpsPopup(self: *StudioOverlay) void {
        self.fps_popup_open = false;
        if (self.transient == .fps_popup) self.transient = .none;
    }

    /// Closes the open `Transient` (`data-model.md` 6.2) and keeps the
    /// legacy flags in step (`transientExclusiveInv`). Closing the settings
    /// card takes its `child_tip` and the hover tip at once (`hoverOwnerInv`).
    fn closeTransient(self: *StudioOverlay) void {
        if (self.transient == .settings_card) {
            self.tooltip.child_tip = null;
            self.tooltip.hover = null;
        }
        self.menu_state = .{};
        self.fps_popup_open = false;
        self.tooltip.pinned = null;
        self.transient = .none;
    }

    /// Opens `t`, closing the one open before (FR-028).
    fn setTransient(self: *StudioOverlay, t: Transient) void {
        self.closeTransient();
        self.transient = t;
        switch (t) {
            .menu => |m| self.menu_state = .{ .open = m },
            .fps_popup => self.fps_popup_open = true,
            else => {},
        }
    }

    /// A modal opens or export starts: no `Transient`, no tip of the parent
    /// it covers, no hover tip (`modalExclusivityInv`, `hoverOwnerInv`).
    fn clearForModal(self: *StudioOverlay) void {
        self.closeTransient();
        self.tooltip.child_tip = null;
        self.tooltip.hover = null;
    }

    /// True while the layer panel is toggled on (［レイヤー (N)］).
    pub fn isLayerPanelOpen(self: *const StudioOverlay) bool {
        return self.layer_panel_open;
    }

    /// Returns true if the click-only file picker modal is currently visible.
    pub fn isFilePickerOpen(self: *const StudioOverlay) bool {
        return self.file_picker_open;
    }

    /// Returns what the open (or last opened) picker chooses.
    pub fn pickerMode(self: *const StudioOverlay) PickerMode {
        return self.picker_mode;
    }

    /// Replaces the picker shortcut bar with `paths.collectShortcuts(inputs)`.
    /// Slices in `inputs` are only borrowed for the duration of the call.
    pub fn setShortcutInputs(self: *StudioOverlay, inputs: paths.ShortcutInputs) error{OutOfMemory}!void {
        const list = try paths.collectShortcuts(self.io, self.gpa, inputs);
        if (self.shortcuts) |*old| old.deinit(self.gpa);
        self.shortcuts = list;
        self.picker_generation +%= 1;
    }

    /// Rebuilds the shortcut bar from the process environment map
    /// (`std.process.Init.environ_map`), adding the working folder as "カレント".
    pub fn setShortcutEnviron(self: *StudioOverlay, env: *const std.process.Environ.Map) error{OutOfMemory}!void {
        var inputs = paths.inputsFromEnviron(self.io, self.gpa, env);
        if (self.work_dir.items.len > 0 and std.fs.path.isAbsolute(self.work_dir.items)) {
            inputs.cwd = self.work_dir.items;
        }
        try self.setShortcutInputs(inputs);
    }

    /// Shortcut buttons currently shown in the picker (empty before the first open).
    pub fn shortcutItems(self: *const StudioOverlay) []const paths.ShortcutDir {
        return if (self.shortcuts) |list| list.items else &.{};
    }

    fn ensureShortcuts(self: *StudioOverlay) void {
        if (self.shortcuts != null) return;
        const user = lookupEnvVar(self.io, self.gpa, "USER");
        defer if (user) |u| self.gpa.free(u);
        const work = self.work_dir.items;
        const inputs = paths.ShortcutInputs{
            .home = if (self.home_dir.items.len > 0) self.home_dir.items else null,
            .user = user,
            .cwd = if (work.len > 0 and std.fs.path.isAbsolute(work)) work else null,
            .wsl_users_root = if (builtin.os.tag == .linux and paths.isWsl(self.io, self.gpa))
                paths.default_wsl_users_root
            else
                null,
        };
        self.shortcuts = paths.collectShortcuts(self.io, self.gpa, inputs) catch null;
    }

    // -----------------------------------------------------------------------
    // Export Settings & Destination Folder modal
    // -----------------------------------------------------------------------

    /// Opens the export modal. `group` preselects a format of that kind when
    /// the current one belongs to another (`.still` = PNG, otherwise MP4);
    /// `null` keeps the current format. The remembered folder is reloaded
    /// unless the user already picked one in this session.
    /// Ignored while 「書き出し中...」 is shown (the running export borrows the
    /// folder and the name).
    pub fn openExportModal(self: *StudioOverlay, group: ?export_config.ExportFormat.Kind) void {
        if (self.export_phase == .exporting_progress) return;
        if (group) |g| {
            const cur = self.export_settings.format.kind();
            if (g == .still and cur != .still) self.export_settings.setFormat(.png);
            if (g != .still and cur == .still) self.export_settings.setFormat(.mp4);
        }
        if (!self.export_dir_picked) self.reloadLastExportDir();
        self.clearForModal();
        self.export_modal_open = true;
        self.export_phase = .configuring;
        self.export_text_focus = .none;
        self.fps_popup_open = false;
        self.dragging_slice = false;
        self.dragging_timeline = false;
        self.dragging_point_size = false;
        self.dragging_line_width = false;
        self.dragging_export = .none;
        self.pressed_id = .{};
        self.markExportChanged();
    }

    /// Closes the export modal (and a folder picker opened from it).
    pub fn closeExportModal(self: *StudioOverlay) void {
        if (self.file_picker_open and self.picker_mode == .choose_folder) self.closeFilePicker();
        if (self.export_modal_open) {
            self.markExportChanged();
            self.tooltip.child_tip = null;
            self.tooltip.hover = null;
        }
        self.leaveExportTextFocus();
        self.export_modal_open = false;
        if (self.export_phase == .configuring) self.export_phase = .closed;
        self.dragging_export = .none;
        self.pressed_id = .{};
    }

    /// True while the Export Settings modal (`.configuring`) is shown.
    pub fn isExportModalOpen(self: *const StudioOverlay) bool {
        return self.export_modal_open;
    }

    pub fn exportModalPhase(self: *const StudioOverlay) ExportModalPhase {
        return self.export_phase;
    }

    /// Shows the centered 「書き出し中...」 card (closing the settings modal,
    /// a picker, and the FPS popup). ［書き出し］ calls this itself before
    /// returning `UiAction.export_media`; hosts call it for exports they start.
    /// The host must present one frame built after this before it blocks on
    /// the export (`exportProgressFlushInv`, `isExportProgressPainted`).
    pub fn beginExportProgress(self: *StudioOverlay) void {
        self.clearForModal();
        if (self.file_picker_open) self.closeFilePicker();
        self.closeExportModal();
        self.fps_popup_open = false;
        self.dragging_slice = false;
        self.dragging_timeline = false;
        self.dragging_point_size = false;
        self.dragging_line_width = false;
        self.dragging_export = .none;
        self.dragging_picker_scroll = false;
        self.pressed_id = .{};
        self.export_phase = .exporting_progress;
        self.export_progress_painted = false;
        self.markExportChanged();
    }

    /// True once a vertex buffer containing the 「書き出し中...」 card has been
    /// built (`buildVertices`) in the current `exporting_progress` phase. The
    /// host still has to present that buffer before blocking.
    pub fn isExportProgressPainted(self: *const StudioOverlay) bool {
        return self.export_phase == .exporting_progress and self.export_progress_painted;
    }

    /// Shows 「書き出し完了」 with the full saved path (copied). Always leaves
    /// `exporting_progress`, so the UI is never stuck behind the progress card.
    pub fn finishExportCompleted(self: *StudioOverlay, saved_full_path: []const u8) error{OutOfMemory}!void {
        try self.finishExportCompletedWithReason(saved_full_path, .none);
    }

    /// Same as `finishExportCompleted`, adding the PNG-sequence fallback note.
    pub fn finishExportCompletedWithReason(
        self: *StudioOverlay,
        saved_full_path: []const u8,
        reason: export_config.FallbackReason,
    ) error{OutOfMemory}!void {
        self.export_modal_open = false;
        self.export_phase = .completed;
        self.export_result_reason = reason;
        self.export_result_text.clearRetainingCapacity();
        self.export_result_ffmpeg.clearRetainingCapacity();
        self.export_result_warning.clearRetainingCapacity();
        self.markExportChanged();
        try self.export_result_text.appendSlice(self.gpa, saved_full_path);
    }

    /// Adds the 「ffmpeg: <出どころ>（<path>）」 line to the completion modal (`EXP-015`).
    /// Call after `finishExportCompletedWithReason`.
    pub fn setExportResultFfmpeg(self: *StudioOverlay, ffmpeg: ?ffmpeg_locator.Candidate) error{OutOfMemory}!void {
        self.export_result_ffmpeg.clearRetainingCapacity();
        const f = ffmpeg orelse return;
        try self.export_result_ffmpeg.print(self.gpa, "ffmpeg: {s}（{s}）", .{ f.source.label(), f.path });
        self.markExportChanged();
    }

    /// Sets the vector SVG over-limit warning of the completion modal
    /// (`data-model.md` 2.4), replacing the one before; empty clears it.
    /// Call after `finishExportCompletedWithReason`.
    pub fn setExportResultWarning(self: *StudioOverlay, text: []const u8) error{OutOfMemory}!void {
        self.export_result_warning.clearRetainingCapacity();
        self.markExportChanged();
        try self.export_result_warning.appendSlice(self.gpa, text);
    }

    /// Text shown in the 「その他」 field `k` (0 width, 1 height): the edit while
    /// it has focus, else the value.
    fn exportSizeFieldText(self: *const StudioOverlay, buf: []u8, k: usize) []const u8 {
        if (self.export_text_focus == sizeFieldFocus(k)) return self.size_edit[0..self.size_edit_len];
        return std.fmt.bufPrint(buf, "{d}", .{self.customSizeValue(k)}) catch "";
    }

    /// Focus of the 「その他」 field `k` (0 width, 1 height).
    fn sizeFieldFocus(k: usize) ExportTextFocus {
        return if (k == 0) .width else .height;
    }

    /// Value of the 「その他」 field `k` (0 width, 1 height).
    fn customSizeValue(self: *const StudioOverlay, k: usize) u16 {
        return if (k == 0) self.export_settings.custom_width else self.export_settings.custom_height;
    }

    /// Puts `v` in the 「その他」 edit as the value before the edit.
    fn loadSizeEdit(self: *StudioOverlay, v: u16, selected: bool) void {
        const text = std.fmt.bufPrint(&self.size_edit, "{d}", .{v}) catch "";
        self.size_edit_len = @intCast(text.len);
        self.size_edit_before = v;
        self.size_edit_selected = selected;
        self.export_size_edit_gen +%= 1;
    }

    /// Empties a selected 「その他」 edit; returns whether it was selected.
    fn dropSelectedSizeEdit(self: *StudioOverlay) bool {
        if (!self.size_edit_selected) return false;
        self.size_edit_len = 0;
        self.size_edit_selected = false;
        return true;
    }

    /// Card of the result modals: `layout.export_result_card`, or 248 high
    /// (centered the same way) while the completion modal shows the warning
    /// (`contracts/export-modal.md` 4.1). Hit tests and drawing both use this.
    fn exportResultCard(self: *const StudioOverlay, layout: Layout) Rect {
        const c = layout.export_result_card;
        if (self.export_phase != .completed or self.export_result_warning.items.len == 0) return c;
        const h = export_result_warning_card_h;
        return .{ .x = c.x, .y = @max(export_modal_margin, (layout.screen_h - h) * 0.5), .w = c.w, .h = h };
    }

    /// The warning wrapped by `wrapByEstimate` into at most 3 lines of `w`;
    /// a 3rd line that does not fit is cut with 「…」 (built in `buf`).
    fn exportResultWarningLines(self: *StudioOverlay, w: f32, out: *[3][]const u8, buf: []u8) !usize {
        const text = self.export_result_warning.items;
        if (text.len == 0) return 0;
        const n = wrapByEstimate(text, 12, w, out);
        const last = out[n - 1];
        if ((try self.measureText(last, 12, false)).width <= w) return n;
        const ellipsis = "…";
        var fit: usize = 0;
        var idx: usize = 0;
        while (idx < last.len) {
            _ = nextUtf8Codepoint(last, &idx);
            if (idx + ellipsis.len > buf.len) break;
            @memcpy(buf[0..idx], last[0..idx]);
            @memcpy(buf[idx..][0..ellipsis.len], ellipsis);
            if ((try self.measureText(buf[0 .. idx + ellipsis.len], 12, false)).width > w) break;
            fit = idx;
        }
        @memcpy(buf[0..fit], last[0..fit]);
        @memcpy(buf[fit..][0..ellipsis.len], ellipsis);
        out[n - 1] = buf[0 .. fit + ellipsis.len];
        return n;
    }

    /// Text of the completion modal's ffmpeg line (empty when none).
    pub fn exportResultFfmpegText(self: *const StudioOverlay) []const u8 {
        return self.export_result_ffmpeg.items;
    }

    /// Shows the failure modal with `reason` (copied, Japanese text). Always
    /// leaves `exporting_progress`.
    pub fn finishExportFailed(self: *StudioOverlay, reason: []const u8) error{OutOfMemory}!void {
        self.export_modal_open = false;
        self.export_phase = .failed;
        self.export_result_reason = .none;
        self.export_result_text.clearRetainingCapacity();
        self.export_result_warning.clearRetainingCapacity();
        self.markExportChanged();
        try self.export_result_text.appendSlice(self.gpa, reason);
    }

    /// ［OK］ / ［閉じる］ / `×` / outside click / Escape on the result modals:
    /// `completed` -> `closed`, `failed` -> `configuring` (settings kept for a
    /// retry). Does nothing in other phases (the progress card cannot be dismissed).
    pub fn dismissExportResult(self: *StudioOverlay) void {
        switch (self.export_phase) {
            .completed => {
                self.export_phase = .closed;
                self.markExportChanged();
            },
            .failed => {
                self.export_phase = .configuring;
                self.export_modal_open = true;
                self.export_text_focus = .none;
                self.markExportChanged();
            },
            .closed, .configuring, .exporting_progress => {},
        }
        self.pressed_id = .{};
    }

    /// The progress card or a result modal is on screen (blocks all other UI).
    fn exportResultShown(self: *const StudioOverlay) bool {
        return switch (self.export_phase) {
            .exporting_progress, .completed, .failed => true,
            .closed, .configuring => false,
        };
    }

    /// Current destination folder of the export modal.
    pub fn exportDir(self: *const StudioOverlay) []const u8 {
        return self.export_dir.items;
    }

    /// Current file name of the export modal (without a forced extension).
    pub fn exportFileName(self: *const StudioOverlay) []const u8 {
        return self.export_file_name.items;
    }

    /// Sets the destination folder (as picked by the user). `dir` is copied.
    pub fn setExportDir(self: *StudioOverlay, dir: []const u8) error{OutOfMemory}!void {
        if (dir.len == 0) return;
        try self.replaceExportDir(dir);
        self.export_dir_picked = true;
    }

    /// Replaces the file name. Path separators and control characters are
    /// dropped; the name is cut at `max_export_name_len` bytes.
    pub fn setExportFileName(self: *StudioOverlay, name: []const u8) error{OutOfMemory}!void {
        self.export_file_name.clearRetainingCapacity();
        var idx: usize = 0;
        while (idx < name.len) {
            self.appendExportNameCodepoint(nextUtf8Codepoint(name, &idx));
        }
        self.markExportChanged();
    }

    /// Path of the remembered-folder file used by `saveLastExportDir`, or
    /// `null` when no per-user config folder is known.
    pub fn exportStatePath(self: *const StudioOverlay) ?[]const u8 {
        return self.export_state_path;
    }

    /// Uses `state_path` (copied; `null` = none) for the remembered folder and
    /// loads it as the destination folder when the file names an existing
    /// folder. Otherwise the destination stays as it is (working folder).
    pub fn setExportStatePath(self: *StudioOverlay, state_path: ?[]const u8) error{OutOfMemory}!void {
        const copy: ?[]u8 = if (state_path) |p| try self.gpa.dupe(u8, p) else null;
        if (self.export_state_path) |old| self.gpa.free(old);
        self.export_state_path = copy;
        if (!self.export_dir_picked) self.reloadLastExportDir();
    }

    /// Locates the remembered-folder file from `inputs`
    /// (`video_exporter.lastExportDirStatePathAlloc`) and loads it.
    pub fn setExportStateInputs(self: *StudioOverlay, inputs: export_config.ConfigDirInputs) error{OutOfMemory}!void {
        const path = try export_config.lastExportDirStatePathAlloc(self.gpa, builtin.os.tag, inputs);
        defer if (path) |p| self.gpa.free(p);
        try self.setExportStatePath(path);
    }

    /// Same as `setExportStateInputs`, from the process environment map
    /// (`std.process.Init.environ_map`).
    pub fn setExportStateEnviron(self: *StudioOverlay, env: *const std.process.Environ.Map) error{OutOfMemory}!void {
        try self.setExportStateInputs(export_config.configInputsFromEnviron(env));
    }

    /// Same as `setExportStateInputs`, reading `XDG_CONFIG_HOME` / `APPDATA`
    /// and the home folder like the picker shortcuts do (`lookupEnvVar`).
    /// Hosts without the environ map call this once after `init`.
    pub fn initExportStateFromProcessEnv(self: *StudioOverlay) error{OutOfMemory}!void {
        const xdg = lookupEnvVar(self.io, self.gpa, "XDG_CONFIG_HOME");
        defer if (xdg) |v| self.gpa.free(v);
        const appdata = lookupEnvVar(self.io, self.gpa, "APPDATA");
        defer if (appdata) |v| self.gpa.free(v);
        try self.setExportStateInputs(.{
            .xdg_config_home = xdg,
            .home = if (self.home_dir.items.len > 0) self.home_dir.items else null,
            .appdata = appdata,
        });
    }

    /// Shows the completion banner with the full saved path and, for a video
    /// written as a PNG sequence, the fallback note (`exportFallbackNote`).
    pub fn showExportBanner(
        self: *StudioOverlay,
        saved_full_path: []const u8,
        reason: export_config.FallbackReason,
    ) error{OutOfMemory}!void {
        self.banner_path.clearRetainingCapacity();
        try self.banner_path.appendSlice(self.gpa, saved_full_path);
        self.banner_reason = reason;
        self.banner_visible = true;
        self.markExportChanged();
    }

    pub fn clearExportBanner(self: *StudioOverlay) void {
        if (self.banner_visible) self.markExportChanged();
        self.banner_visible = false;
    }

    /// Full path shown in the completion banner, `null` when hidden.
    pub fn exportBannerPath(self: *const StudioOverlay) ?[]const u8 {
        return if (self.banner_visible) self.banner_path.items else null;
    }

    /// True while a text field of the export modal (file name, 「その他」 width
    /// / height) takes key input; the host must then send keys to
    /// `handleTextKey` instead of its shortcuts. The picker's search / path
    /// fields count too while the picker is open.
    pub fn isTextInputActive(self: *const StudioOverlay) bool {
        if (self.file_picker_open) return self.picker_text_focus != .none;
        return self.export_modal_open and self.export_text_focus != .none;
    }

    /// Edits the focused text field. Export file name: Enter exports (same as
    /// ［書き出し］), Escape leaves the field. 「その他」 width / height: digits
    /// only, Enter commits and leaves the field (no export), Escape restores
    /// the value before the edit. Picker search: Enter / Escape leave the
    /// field. Picker path bar: Enter moves to the typed folder, Escape leaves
    /// the field. Ignored (not consumed) when no field is focused.
    pub fn handleTextKey(self: *StudioOverlay, key: TextKey) UiEventResult {
        if (!self.isTextInputActive()) return .{};
        const before = self.visualState();
        var action: UiAction = .none;
        if (self.file_picker_open) {
            self.pickerTextKey(key);
        } else switch (self.export_text_focus) {
            .none => {},
            .name => switch (key) {
                .char => |cp| self.appendExportNameCodepoint(cp),
                .backspace => self.deleteLastExportNameCodepoint(),
                .enter => action = self.exportRequest(),
                .escape => self.export_text_focus = .none,
            },
            .width, .height => switch (key) {
                .char => |cp| self.appendSizeEditDigit(cp),
                .backspace => {
                    if (!self.dropSelectedSizeEdit() and self.size_edit_len > 0) self.size_edit_len -= 1;
                    self.export_size_edit_gen +%= 1;
                },
                .enter => self.leaveExportTextFocus(),
                .escape => self.export_text_focus = .none,
            },
        }
        return .{
            .action = action,
            .consumed = true,
            .visual_changed = action != .none or !before.eql(self.visualState()),
        };
    }

    fn pickerTextKey(self: *StudioOverlay, key: TextKey) void {
        switch (self.picker_text_focus) {
            .none => return,
            .search => switch (key) {
                .char => |cp| {
                    self.appendPickerSearchCodepoint(cp);
                    self.scroll_offset = 0;
                },
                .backspace => {
                    self.picker_search_len = utf8LenWithoutLastCodepoint(self.pickerSearchQuery());
                    self.scroll_offset = 0;
                },
                .enter, .escape => self.picker_text_focus = .none,
            },
            .path => switch (key) {
                .char => |cp| {
                    if (cp < 0x20 or cp == 0x7f) return;
                    var enc: [4]u8 = undefined;
                    const n = std.unicode.utf8Encode(cp, &enc) catch return;
                    self.picker_path_input.appendSlice(self.gpa, enc[0..n]) catch return;
                },
                .backspace => {
                    self.picker_path_input.items.len = utf8LenWithoutLastCodepoint(self.picker_path_input.items);
                },
                .enter => self.submitPickerPath(),
                .escape => self.picker_text_focus = .none,
            },
        }
        self.picker_text_generation +%= 1;
    }

    fn appendPickerSearchCodepoint(self: *StudioOverlay, cp: u21) void {
        if (cp < 0x20 or cp == 0x7f) return;
        var enc: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(cp, &enc) catch return;
        if (self.picker_search_len + n > self.picker_search_buf.len) return;
        @memcpy(self.picker_search_buf[self.picker_search_len..][0..n], enc[0..n]);
        self.picker_search_len += n;
    }

    /// Path bar Enter: moves to the typed folder. A path that is not an
    /// existing folder keeps the field focused for correction.
    fn submitPickerPath(self: *StudioOverlay) void {
        const typed = std.mem.trim(u8, self.picker_path_input.items, " \t");
        if (typed.len == 0) return;
        if (!pickerDirExists(self.io, typed)) return;
        const target = self.gpa.dupe(u8, typed) catch return;
        defer self.gpa.free(target);
        self.picker_text_focus = .none;
        self.navigateToSlice(target);
    }

    fn markExportChanged(self: *StudioOverlay) void {
        self.export_generation +%= 1;
    }

    fn replaceExportDir(self: *StudioOverlay, dir: []const u8) error{OutOfMemory}!void {
        // `dir` may alias `export_dir.items` (e.g. `setExportDir(exportDir())`).
        if (std.mem.eql(u8, dir, self.export_dir.items)) return;
        self.export_dir.clearRetainingCapacity();
        try self.export_dir.appendSlice(self.gpa, dir);
        self.markExportChanged();
    }

    /// Loads the remembered folder from `export_state_path` when it exists.
    fn reloadLastExportDir(self: *StudioOverlay) void {
        const state_path = self.export_state_path orelse return;
        const loaded = export_config.loadLastExportDir(self.io, self.gpa, state_path) catch null;
        const dir = loaded orelse return;
        defer self.gpa.free(dir);
        self.replaceExportDir(dir) catch {};
    }

    fn appendExportNameCodepoint(self: *StudioOverlay, cp: u21) void {
        if (cp < 0x20 or cp == 0x7f or cp == '/' or cp == '\\') return;
        var enc: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(cp, &enc) catch return;
        if (self.export_file_name.items.len + n > max_export_name_len) return;
        self.export_file_name.appendSlice(self.gpa, enc[0..n]) catch return;
        self.markExportChanged();
    }

    fn deleteLastExportNameCodepoint(self: *StudioOverlay) void {
        const name = self.export_file_name.items;
        if (name.len == 0) return;
        var len = name.len - 1;
        while (len > 0 and (name[len] & 0xC0) == 0x80) len -= 1;
        self.export_file_name.items.len = len;
        self.markExportChanged();
    }

    /// ［書き出し］: closes the modal, shows 「書き出し中...」, and hands the
    /// settings to the host.
    /// Disabled (no action) while the file name is empty.
    fn exportRequest(self: *StudioOverlay) UiAction {
        // A 「その他」 edit is committed (and clamped) before anything else.
        self.commitSizeEdit();
        if (self.export_file_name.items.len == 0) {
            self.pressed_id = .{};
            return .none;
        }
        self.beginExportProgress();
        return .{ .export_media = .{
            .settings = self.export_settings,
            .dir = self.export_dir.items,
            .file_name = self.export_file_name.items,
        } };
    }

    /// Starts editing the 「その他」 field `k` (0 width, 1 height) with its value
    /// all selected.
    fn focusSizeField(self: *StudioOverlay, k: usize) void {
        const focus = sizeFieldFocus(k);
        if (self.export_text_focus == focus) return;
        self.leaveExportTextFocus();
        self.loadSizeEdit(self.customSizeValue(k), true);
        self.export_text_focus = focus;
    }

    /// Appends one digit to the 「その他」 edit: full-width digits become
    /// half-width, anything else is ignored, at most 5 digits. A digit
    /// replaces a selected edit.
    fn appendSizeEditDigit(self: *StudioOverlay, cp: u21) void {
        const digit: u8 = switch (cp) {
            '0'...'9' => @intCast(cp),
            0xFF10...0xFF19 => @intCast('0' + (cp - 0xFF10)),
            else => return,
        };
        _ = self.dropSelectedSizeEdit();
        if (self.size_edit_len >= max_size_edit_digits) return;
        self.size_edit[self.size_edit_len] = digit;
        self.size_edit_len += 1;
        self.export_size_edit_gen +%= 1;
    }

    /// Commits the 「その他」 edit (`data-model.md` 2.2): empty keeps the value
    /// before the edit, otherwise the number clamped to the range. The focus
    /// is kept; nothing happens unless a size field has focus.
    fn commitSizeEdit(self: *StudioOverlay) void {
        const is_width = switch (self.export_text_focus) {
            .width => true,
            .height => false,
            .none, .name => return,
        };
        const range = if (is_width) export_width_range else export_height_range;
        const digits = self.size_edit[0..self.size_edit_len];
        const v: u16 = if (digits.len == 0)
            self.size_edit_before
        else
            @intCast(std.math.clamp(std.fmt.parseInt(u32, digits, 10) catch self.size_edit_before, range.min, range.max));
        if (is_width) self.export_settings.custom_width = v else self.export_settings.custom_height = v;
        // The edit now shows the committed value, and Escape keeps it.
        self.loadSizeEdit(v, false);
        self.markExportChanged();
    }

    /// Commits a 「その他」 edit and takes the focus off every export field.
    fn leaveExportTextFocus(self: *StudioOverlay) void {
        self.commitSizeEdit();
        self.export_text_focus = .none;
    }

    /// GUI-only view switches (`data-model.md` 3.2).
    pub fn shellView(self: *const StudioOverlay) ShellView {
        return self.shell_view;
    }

    pub fn setLeftOpen(self: *StudioOverlay, on: bool) void {
        self.shell_view.left_open = on;
    }

    pub fn setRightOpen(self: *StudioOverlay, on: bool) void {
        self.shell_view.right_open = on;
    }

    pub fn setShowGizmo(self: *StudioOverlay, on: bool) void {
        self.shell_view.show_gizmo = on;
    }

    pub fn setShowColorbar(self: *StudioOverlay, on: bool) void {
        self.shell_view.show_colorbar = on;
    }

    /// Called by the host after `PlatformWindow.setFullscreen` returned `true`.
    pub fn setFullscreen(self: *StudioOverlay, on: bool) void {
        self.shell_view.fullscreen = on;
    }

    /// Draw segments of the last vertex build (`data-model.md` 4.1), in
    /// vertex order, valid until the next build. A build that opened no clip
    /// is one `clip = null` segment of every vertex (one draw, as today).
    /// Empty before the first build.
    pub fn drawSegments(self: *const StudioOverlay) []const UiDrawSegment {
        return self.draw_segments.items;
    }

    /// Starts a segment clipped to `clip` (physical pixels): the vertices
    /// emitted until `endClip` are drawn inside it only. No nesting.
    fn beginClip(self: *StudioOverlay, clip: shell_layout.PixelRect) !void {
        std.debug.assert(self.segment_clip == null);
        try self.closeSegment();
        self.segment_clip = clip;
    }

    /// Ends the segment `beginClip` started; later vertices are not clipped.
    fn endClip(self: *StudioOverlay) !void {
        std.debug.assert(self.segment_clip != null);
        try self.closeSegment();
        self.segment_clip = null;
    }

    /// Ends the segment being emitted at the current vertex; an empty one is dropped.
    fn closeSegment(self: *StudioOverlay) !void {
        const end: u32 = @intCast(self.vertices.items.len);
        if (end > self.segment_first) {
            try self.draw_segments.append(self.gpa, .{
                .first_vertex = self.segment_first,
                .vertex_count = end - self.segment_first,
                .clip = self.segment_clip,
            });
        }
        self.segment_first = end;
    }

    /// Closes the segments of a vertex build. With no vertex at all, one empty
    /// `clip = null` segment stays, so there is always one.
    fn finishSegments(self: *StudioOverlay) !void {
        std.debug.assert(self.segment_clip == null);
        try self.closeSegment();
        if (self.draw_segments.items.len == 0) {
            try self.draw_segments.append(self.gpa, .{ .first_vertex = 0, .vertex_count = 0, .clip = null });
        }
    }

    /// `Escape` (`data-model.md` 6.2): while typing, ends the typing only;
    /// otherwise closes the top-most one thing — a tip of a card or a modal,
    /// then the `Transient`, then the top modal (a picker over the export
    /// settings first). Returns whether anything changed; with nothing open
    /// nothing changes and the app does not quit (UI-018). The progress card
    /// stays.
    pub fn handleEscape(self: *StudioOverlay) bool {
        if (self.isTextInputActive()) {
            if (self.file_picker_open) {
                self.picker_text_focus = .none;
            } else {
                self.leaveExportTextFocus();
            }
            return true;
        }
        switch (self.export_phase) {
            .completed, .failed => {
                self.dismissExportResult();
                return true;
            },
            .exporting_progress => return false,
            else => {},
        }
        if (self.tooltip.child_tip != null) {
            self.tooltip.child_tip = null;
            return true;
        }
        if (self.transient != .none or self.fps_popup_open or self.menu_state.open != null) {
            self.closeTransient();
            return true;
        }
        if (self.file_picker_open) {
            self.closeFilePicker();
            return true;
        }
        if (self.export_modal_open) {
            self.closeExportModal();
            return true;
        }
        return false;
    }

    /// Builds the full interactive Studio UI vertex buffer for the current frame,
    /// in physical pixels. When the glyph atlas was rebuilt in the middle of
    /// the build (`GlyphAtlas.generation`), the glyphs emitted before the
    /// rebuild point at stale UVs, so the build is redone once.
    pub fn buildVertices(self: *StudioOverlay, state: UiSnapshotState) ![]const UiVertex {
        return self.buildRedoneOnAtlasReset(buildVerticesOnce, .{state});
    }

    /// Calls `build_once(self, args...)`, and once more when the glyph atlas
    /// was rebuilt during the call (`GlyphAtlas.generation`); then closes the
    /// draw segments of the build (`drawSegments`).
    fn buildRedoneOnAtlasReset(self: *StudioOverlay, comptime build_once: anytype, args: anytype) ![]const UiVertex {
        const gen = self.atlas.generation;
        var verts = try @call(.auto, build_once, .{self} ++ args);
        if (self.atlas.generation != gen) verts = try @call(.auto, build_once, .{self} ++ args);
        try self.finishSegments();
        return verts;
    }

    /// Starts a vertex build: clears the buffer and the draw segments, and
    /// takes the theme and the scale from `state`.
    fn beginBuild(self: *StudioOverlay, state: UiSnapshotState) void {
        self.vertices.clearRetainingCapacity();
        self.draw_segments.clearRetainingCapacity();
        self.segment_first = 0;
        self.segment_clip = null;
        self.drawn_parts.clearRetainingCapacity();
        self.part_layer = .shell;
        self.tok = design_tokens.forTheme(state.display.theme);
        self.frame_scale = stateScale(state);
    }

    /// The guide without data is shown (not under a modal or an open card).
    fn welcomeShown(self: *const StudioOverlay, state: UiSnapshotState) bool {
        const panel_open = self.display_panel_open or self.variables_panel_open or self.layer_panel_open;
        return !state.has_dataset and !self.file_picker_open and !self.export_modal_open and
            !self.exportResultShown() and !panel_open;
    }

    fn buildVerticesOnce(self: *StudioOverlay, state: UiSnapshotState) ![]const UiVertex {
        self.beginBuild(state);
        const layout = self.computeLayout(state);

        if (state.has_dataset and state.comparison.layout == .side_by_side) {
            try self.emitSideBySideOverlay(layout, state);
        }

        try self.emitMenuBar(layout);
        if (self.leftGeo(state)) |geo| try self.emitLeftPanel(layout, state, geo);
        if (self.rightGeo(state)) |geo| try self.emitRightPanel(layout, state, geo);
        try self.emitToolbar(layout, state);
        try self.emitStatusBar(layout, state);
        // 「方位ギズモを表示」 (FR-015); the export HUD has its own toggle.
        if (self.shell_view.show_gizmo) try self.emitGizmo(layout, state);

        if (self.welcomeShown(state)) {
            try self.emitWelcomeCard(layout);
        }

        if (state.has_dataset) {
            if (compareHudShown(state)) {
                try self.emitCompareSummaryCard(layout, state);
            }
            if (layout.legend) |lg| try self.emitLegend(lg, state);
            if (state.total_steps > 1) {
                try self.emitTimelineBar(layout, state);
            }
        }

        // Today's Display Settings card, over the top of the left panel.
        if (layout.leftShown() and self.display_panel_open) {
            try self.emitDisplayCard(layout, state);
        }

        if (state.toast_text) |toast| {
            if (toast.len > 0) {
                try self.emitToast(layout, toast);
            }
        }

        if (self.banner_visible) {
            try self.emitExportBanner(layout);
        }

        // The FPS popup floats above every non-modal card.
        if (self.fpsPopupShown(state)) {
            try self.emitFpsPopup(layout, state);
        }

        // The settings card and the help card are above the panels and the
        // parts over the 3D view; a menu opened later replaces them (FR-028).
        switch (self.transient) {
            .settings_card => try self.emitSettingsCard(layout, state),
            .help_card => |which| try self.emitHelpCard(layout, which),
            else => {},
        }

        // The open menu is above every non-modal part.
        if (self.menu_state.open) |open| {
            try self.emitMenuDropdown(layout, state, open);
        }

        if (self.export_modal_open) {
            try self.emitExportModal(layout, state);
        }

        // The folder picker opened from the export modal is drawn on top of it.
        if (self.file_picker_open) {
            try self.emitFilePickerModal(layout);
        }

        // 「書き出し中...」 / 「書き出し完了」 / failure: top-most.
        if (self.exportResultShown()) {
            try self.emitExportResult(layout);
            if (self.export_phase == .exporting_progress) self.export_progress_painted = true;
        }

        // The one tip shown, above what holds its 「?」 (FR-021).
        self.tip_rect = null;
        if (self.shownTip()) |topic| {
            if (self.helpRect(layout, state, topic)) |q| try self.emitTooltip(layout, q, topic);
        }
        // The label of an icon-only toolbar button, when no 「?」 tip is shown.
        if (self.tip_rect == null) {
            if (self.toolbarLabelTipIndex(layout)) |idx| try self.emitToolbarLabelTip(layout, idx);
        }

        return self.vertices.items;
    }

    /// Builds the screen shown while the export runs (EXP-017, FR-009): the
    /// menu bar, the toolbar, the panels and the status bar of `state` (the
    /// copy the host took when the export began, `activity = .exporting`),
    /// then the scrim and the centered card. No 3D and none of the parts over
    /// it; menus closed, no hover, press or tip. The scrim and the card use
    /// only `state.width`, `height`, `ui_scale` and `display` (theme).
    pub fn buildExportProgressVertices(self: *StudioOverlay, state: UiSnapshotState, view: ExportProgressView) ![]const UiVertex {
        return self.buildRedoneOnAtlasReset(buildExportProgressOnce, .{ state, view });
    }

    fn buildExportProgressOnce(self: *StudioOverlay, state: UiSnapshotState, view: ExportProgressView) ![]const UiVertex {
        self.beginBuild(state);
        const layout = self.computeLayout(state);

        // The bands and panels as they are, without what the pointer and the
        // menus would add (`research.md` 7); the overlay's own state is kept.
        const saved = .{ self.hover_id, self.pressed_id, self.menu_state, self.tooltip };
        defer {
            self.hover_id = saved[0];
            self.pressed_id = saved[1];
            self.menu_state = saved[2];
            self.tooltip = saved[3];
        }
        self.hover_id = .{};
        self.pressed_id = .{};
        self.menu_state = .{};
        self.tooltip = .{};

        try self.emitMenuBar(layout);
        if (self.leftGeo(state)) |geo| try self.emitLeftPanel(layout, state, geo);
        if (self.rightGeo(state)) |geo| try self.emitRightPanel(layout, state, geo);
        try self.emitToolbar(layout, state);
        try self.emitStatusBar(layout, state);

        try self.emitExportProgressCard(layout, view);
        return self.vertices.items;
    }

    /// Builds only the non-interactive HUD elements (info caption, scalar colorbar,
    /// and XYZ orientation gizmo) for clean snapshot and video exports.
    pub fn buildHudOnlyVertices(self: *StudioOverlay, state: UiSnapshotState) ![]const UiVertex {
        return self.buildExportHudVertices(state, .{});
    }

    /// Same as `buildHudOnlyVertices`, drawing each element only when its
    /// `hud` flag is set: `info` = caption (name, step, time) + comparison summary,
    /// `gizmo` = XYZ orientation gizmo, `colorbar` = scalar card (colorbar and its labels).
    /// Side-by-Side pane dividers/badges are included whenever `layout == .side_by_side`.
    /// Always built at UI scale 1.0, whatever `state.ui_scale` is (FR-011).
    pub fn buildExportHudVertices(self: *StudioOverlay, state: UiSnapshotState, hud: export_config.ExportHudOptions) ![]const UiVertex {
        var at_1x = state;
        at_1x.ui_scale = 1.0;
        return self.buildRedoneOnAtlasReset(buildExportHudOnce, .{ at_1x, hud });
    }

    fn buildExportHudOnce(self: *StudioOverlay, state: UiSnapshotState, hud: export_config.ExportHudOptions) ![]const UiVertex {
        self.beginBuild(state);
        // Export-only layout and draw functions: the screen layout may change
        // without moving the exported HUD (FR-012, `data-model.md` 8).
        const hl = export_hud_layout.computeExportHudLayout(state);
        const compare_shown = export_hud_layout.compareHudShown(state);

        if (state.has_dataset and state.comparison.layout == .side_by_side) {
            var avoid_buf: [2]Rect = undefined;
            var avoid_len: usize = 0;
            if (hud.colorbar) {
                avoid_buf[avoid_len] = hl.scalar_card;
                avoid_len += 1;
            }
            if (hud.info and compare_shown) {
                avoid_buf[avoid_len] = hl.compare_card;
                avoid_len += 1;
            }
            try self.emitExportSideBySideOverlay(hl, state, avoid_buf[0..avoid_len]);
        }
        if (hud.info) {
            try self.emitExportHudCaption(state);
            if (compare_shown) {
                try self.emitExportCompareSummaryCard(hl, state);
            }
        }
        if (hud.gizmo) try self.emitExportGizmo(hl, state);
        if (hud.colorbar and state.has_dataset) {
            try self.emitExportScalarCard(hl, state);
        }

        return self.vertices.items;
    }

    // -----------------------------------------------------------------------
    // Export HUD (T021): copies of the pre-011 screen draw functions, kept
    // for `buildExportHudVertices` only. They read `ExportHudLayout`, never
    // `Layout`, so the exported HUD stays as before 011 (FR-012, SC-011-3,
    // `research.md` 1). Do not change them with the screen.
    // -----------------------------------------------------------------------

    fn emitExportScalarCard(self: *StudioOverlay, hud: ExportHudLayout, state: UiSnapshotState) !void {
        const t = self.tok;
        const c = hud.scalar_card;
        try self.emitCard(c, t.radius_lg);

        var trunc_buf: [160]u8 = undefined;
        const raw_label = if (state.dataset_label.len > 0) state.dataset_label else "データセット";
        const label = try truncateRightUtf8(self, raw_label, c.w - 24.0, 14, false, &trunc_buf);
        try self.emitTextVCenteredLeft(.{ .x = c.x, .y = c.y + 8.0, .w = c.w, .h = 22.0 }, 12.0, label, 14, t.text_primary, false);

        var v_buf: [48]u8 = undefined;
        var cell_buf: [48]u8 = undefined;
        const v_str = std.fmt.bufPrint(&v_buf, "頂点: {d}", .{state.vertex_count}) catch "頂点: 0";
        const cell_str = std.fmt.bufPrint(&cell_buf, "セル: {d}", .{state.cell_count}) catch "セル: 0";
        try self.emitTextVCenteredLeft(.{ .x = c.x, .y = c.y + 30.0, .w = c.w, .h = 18.0 }, 12.0, v_str, 12, t.text_secondary, true);
        try self.emitTextVCenteredLeft(.{ .x = c.x, .y = c.y + 48.0, .w = c.w, .h = 18.0 }, 12.0, cell_str, 12, t.text_secondary, true);

        // Two or more layers: the active layer's own step position and time
        // (005 `FR-008`); the shared timeline bar keeps the global step.
        var step_buf: [96]u8 = undefined;
        const step_line = activeLayerStepLine(&step_buf, state);
        const name_y: f32 = if (step_line != null) 84.0 else 66.0;
        if (step_line) |line| {
            var step_trunc: [96]u8 = undefined;
            const shown_step = try truncateRightUtf8(self, line, c.w - 24.0, 12, true, &step_trunc);
            try self.emitTextVCenteredLeft(.{ .x = c.x, .y = c.y + 66.0, .w = c.w, .h = 18.0 }, 12.0, shown_step, 12, t.text_secondary, true);
        }

        // Name of the coloring scalar (FR-012).
        var name_buf: [160]u8 = undefined;
        var name_trunc: [160]u8 = undefined;
        const scalar_name = scalarChoiceLabel(&name_buf, state, state.active_scalar_idx);
        const shown_name = try truncateRightUtf8(self, scalar_name, c.w - 24.0, 12, false, &name_trunc);
        try self.emitTextVCenteredLeft(.{ .x = c.x, .y = c.y + name_y, .w = c.w, .h = 18.0 }, 12.0, shown_name, 12, t.accent_primary, false);

        const bar_rect = exportScalarCardColorbarRect(c, step_line != null);
        try self.emitColorbar(bar_rect, 6.0);

        var s_min = if (std.math.isFinite(state.scalar_min)) state.scalar_min else 0.0;
        var s_max = if (std.math.isFinite(state.scalar_max)) state.scalar_max else 1.0;
        if (s_max < s_min) {
            const tmp = s_min;
            s_min = s_max;
            s_max = tmp;
        }

        const tick_fracs = [_]f32{ 1.0, 0.75, 0.5, 0.25, 0.0 };
        const text_x = bar_rect.x + bar_rect.w + 10.0;
        const lm = self.lineMetrics(12);
        const baseline_shift = (lm.ascent + lm.descent) * 0.5;

        for (tick_fracs, 0..) |frac, i| {
            const val = s_min + (s_max - s_min) * frac;
            var tick_buf: [32]u8 = undefined;
            const tick_str = formatScalarTick(&tick_buf, val);
            const t_y = bar_rect.y + (@as(f32, @floatFromInt(i)) / 4.0) * @max(0.0, bar_rect.h - 14.0) + 7.0;
            try self.emitTextLeft(text_x, t_y + baseline_shift, tick_str, 12, t.text_primary, true);
        }
    }

    fn emitExportGizmo(self: *StudioOverlay, hud: ExportHudLayout, state: UiSnapshotState) !void {
        const t = self.tok;
        const bg = hud.gizmo_box;
        try self.emitRoundedRect(bg, bg.w * 0.5, design_tokens.withOpacity(t.surface_card, 0.8));
        try self.emitHairline(bg, bg.w * 0.5, t.border_hairline);

        const projected = projectGizmoAxes(hud.gizmo_center, state.cam_basis);
        for (projected) |item| {
            const color = axisColor(t, item.preset);
            try self.emitOrientedLine(
                hud.gizmo_center[0],
                hud.gizmo_center[1],
                item.tip_x,
                item.tip_y,
                2.8,
                color,
            );
            const badge = Rect{
                .x = item.tip_x - 9.0,
                .y = item.tip_y - 9.0,
                .w = 18.0,
                .h = 18.0,
            };
            const id = WidgetId.at(.gizmo, @intFromEnum(item.preset));
            const hovered = self.hover_id.eql(id) or self.pressed_id.eql(id);
            if (hovered) {
                const halo = Rect{ .x = badge.x - 4.0, .y = badge.y - 4.0, .w = badge.w + 8.0, .h = badge.h + 8.0 };
                try self.emitRoundedRect(halo, halo.w * 0.5, design_tokens.withOpacity(color, 0.30));
            }
            try self.emitRoundedRect(badge, 9.0, color);
            try self.emitTextCentered(badge, item.label, 11, t.text_on_accent, false);
        }
    }

    fn emitExportHudCaption(self: *StudioOverlay, state: UiSnapshotState) !void {
        var buf: [192]u8 = undefined;
        const label = if (state.has_dataset and state.dataset_label.len > 0) state.dataset_label else "P3 Viewer";
        const caption = if (state.has_dataset and state.total_steps > 1) blk: {
            const total = state.total_steps;
            const cur = @min(state.step_index, total - 1) + 1;
            const t_val = if (std.math.isFinite(state.step_time)) state.step_time else 0.0;
            break :blk std.fmt.bufPrint(&buf, "{s}  [{d:0>3}/{d:0>3} t={d:.2}]", .{ label, cur, total, t_val }) catch label;
        } else label;

        var trunc_buf: [192]u8 = undefined;
        const max_w = @max(140.0, @as(f32, @floatFromInt(@max(state.width, 1))) / self.frame_scale * 0.55);
        const shown = try truncateRightUtf8(self, caption, max_w, 14, true, &trunc_buf);
        const text_sz = try self.measureText(shown, 14, true);

        const pill = Rect{
            .x = 16.0,
            .y = 16.0,
            .w = text_sz.width + 24.0,
            .h = 32.0,
        };
        try self.emitCard(pill, self.tok.radius_lg);
        try self.emitTextVCenteredLeft(pill, 12.0, shown, 14, self.tok.text_primary, true);
    }

    /// Side-by-Side 1px hairline pane dividers + top-left layer name & tint badges (`FR-011`).
    /// `avoid` lists the cards drawn over the viewport; each pane badge moves right of
    /// (or, without room, below) any of them it would sit under.
    fn emitExportSideBySideOverlay(self: *StudioOverlay, hud: ExportHudLayout, state: UiSnapshotState, avoid: []const Rect) !void {
        var vis_rows: [layer_manager.ComparisonPaneGrid.max_panes]LayerRowView = undefined;
        var vis_len: usize = 0;
        for (state.layers) |lv| {
            if (!lv.visible) continue;
            if (vis_len < vis_rows.len) {
                vis_rows[vis_len] = lv;
                vis_len += 1;
            }
        }
        if (vis_len < 2) return;

        const t = self.tok;
        const grid = layer_manager.computeComparisonPanes(hud.screen_w, hud.screen_h, vis_len);
        // 1px vertical & horizontal pane dividers across the split viewport.
        if (self.frame_scale == 1.0) {
            for (1..grid.cols) |ci| {
                const x = grid.panes[ci].rect.x;
                try self.emitRoundedRect(.{ .x = x, .y = 0.0, .w = 1.0, .h = hud.screen_h }, 0.0, t.border_strong);
            }
            for (1..grid.rows) |ri| {
                const idx = ri * grid.cols;
                if (idx < grid.count) {
                    const y = grid.panes[idx].rect.y;
                    try self.emitRoundedRect(.{ .x = 0.0, .y = y, .w = hud.screen_w, .h = 1.0 }, 0.0, t.border_strong);
                }
            }
        } else {
            // The 3D viewports are split on the physical render size: put the
            // dividers on that split, `hairlinePx` physical px wide.
            const phys_w: f32 = @floatFromInt(@max(state.width, 1));
            const phys_h: f32 = @floatFromInt(@max(state.height, 1));
            const phys = layer_manager.computeComparisonPanes(phys_w, phys_h, vis_len);
            const line = ui_scale.hairlinePx(self.frame_scale);
            for (1..phys.cols) |ci| {
                const x = phys.panes[ci].rect.x;
                try self.emitQuadPx(x, 0.0, x + line, phys_h, .{ -1.0, -1.0 }, .{ 1.0, 1.0 }, t.border_strong, .{ line * 0.5, phys_h * 0.5, 0.0, 0.0 });
            }
            for (1..phys.rows) |ri| {
                const idx = ri * phys.cols;
                if (idx < phys.count) {
                    const y = phys.panes[idx].rect.y;
                    try self.emitQuadPx(0.0, y, phys_w, y + line, .{ -1.0, -1.0 }, .{ 1.0, 1.0 }, t.border_strong, .{ phys_w * 0.5, line * 0.5, 0.0, 0.0 });
                }
            }
        }

        // Per-pane top-left layer label badge (shifted below the top toolbar for top-row panes).
        for (grid.slice()) |pane| {
            const lv = vis_rows[pane.visible_ordinal];
            const top_clearance: f32 = if (pane.rect.y < hud.toolbar.y + hud.toolbar.h + 8.0)
                hud.toolbar.y + hud.toolbar.h + 10.0
            else
                pane.rect.y + 10.0;
            const bx = pane.rect.x + 12.0;
            const bw = @min(220.0, @max(96.0, pane.rect.w - 24.0));
            const pane_r = Rect{ .x = pane.rect.x, .y = pane.rect.y, .w = pane.rect.w, .h = pane.rect.h };
            const badge = exportPlacePaneBadge(.{ .x = bx, .y = top_clearance, .w = bw, .h = 26.0 }, pane_r, avoid);
            try self.emitRoundedRect(badge, t.radius_sm, design_tokens.withOpacity(t.surface_card, 0.88));
            try self.emitHairline(badge, t.radius_sm, if (lv.active) t.accent_primary else t.border_hairline);

            const dot = Rect{ .x = badge.x + 8.0, .y = badge.y + 8.0, .w = 10.0, .h = 10.0 };
            try self.emitRoundedRect(dot, 5.0, .{ lv.tint_rgb[0], lv.tint_rgb[1], lv.tint_rgb[2], 1.0 });

            var name_buf: [128]u8 = undefined;
            const text_r = Rect{ .x = dot.x + 16.0, .y = badge.y, .w = @max(1.0, badge.w - 30.0), .h = badge.h };
            const shown = try truncateRightUtf8(self, lv.name, text_r.w, 12, false, &name_buf);
            try self.emitTextVCenteredLeft(text_r, 0.0, shown, 12, t.text_primary, false);
        }
    }

    fn emitExportCompareSummaryCard(self: *StudioOverlay, hud: ExportHudLayout, state: UiSnapshotState) !void {
        const t = self.tok;
        const c = hud.compare_card;
        try self.emitCard(c, t.radius_lg);

        const mode_tag = if (state.comparison.color_scale == .global_unified) "比較サマリ（共通レンジ）" else "比較サマリ（個別レンジ）";
        try self.emitTextVCenteredLeft(.{ .x = c.x, .y = c.y + 6.0, .w = c.w, .h = 22.0 }, 12.0, mode_tag, 12, t.text_primary, false);

        var row_idx: usize = 0;
        for (state.layers) |lv| {
            if (!lv.visible) continue;
            if (row_idx >= hud.compare_rows) break;
            const ry = c.y + 32.0 + @as(f32, @floatFromInt(row_idx)) * export_compare_hud_row_h;
            const row_r = Rect{ .x = c.x + 8.0, .y = ry, .w = c.w - 16.0, .h = export_compare_hud_row_h - 2.0 };
            if (lv.active) {
                try self.emitRoundedRect(row_r, t.radius_sm, t.accent_container);
            }

            const dot = Rect{ .x = row_r.x + 6.0, .y = row_r.y + 5.0, .w = 8.0, .h = 8.0 };
            try self.emitRoundedRect(dot, 4.0, .{ lv.tint_rgb[0], lv.tint_rgb[1], lv.tint_rgb[2], 1.0 });

            var head_buf: [128]u8 = undefined;
            var head_trunc: [128]u8 = undefined;
            const head_raw = std.fmt.bufPrint(
                &head_buf,
                "{s}  [{d}/{d}]",
                .{ lv.name, lv.stats.local_step + 1, @max(lv.step_count, 1) },
            ) catch lv.name;
            const head_w = @max(1.0, row_r.w - 22.0);
            const head_shown = try truncateRightUtf8(self, head_raw, head_w, 11, false, &head_trunc);
            try self.emitTextVCenteredLeft(.{ .x = dot.x + 12.0, .y = row_r.y + 1.0, .w = head_w, .h = 16.0 }, 0.0, head_shown, 11, t.text_primary, true);

            var stat_buf: [128]u8 = undefined;
            const stat_str = if (lv.stats.has_scalar)
                (std.fmt.bufPrint(
                    &stat_buf,
                    "{d:.2}..{d:.2}  平均 {d:.2}",
                    .{ lv.stats.scalar_min, lv.stats.scalar_max, lv.stats.scalar_mean },
                ) catch "-")
            else
                (std.fmt.bufPrint(&stat_buf, "頂点 {d}  t={d:.2}", .{ lv.stats.vertex_count, lv.stats.step_time }) catch "-");
            try self.emitTextVCenteredLeft(.{ .x = dot.x + 12.0, .y = row_r.y + 17.0, .w = head_w, .h = 15.0 }, 0.0, stat_str, 11, t.text_secondary, true);
            row_idx += 1;
        }
    }

    fn exportPlacePaneBadge(badge: Rect, pane: Rect, avoid: []const Rect) Rect {
        var b = badge;
        var moves: usize = 0;
        while (moves < 8) : (moves += 1) {
            const hit = for (avoid) |r| {
                if (rectsOverlap(b, r)) break r;
            } else return b;
            if (hit.x + hit.w + 12.0 + b.w <= pane.x + pane.w - 12.0) {
                b.x = hit.x + hit.w + 12.0;
            } else if (hit.y + hit.h + 10.0 + b.h <= pane.y + pane.h - 10.0) {
                b.y = hit.y + hit.h + 10.0;
            } else return b;
        }
        return b;
    }

    fn exportScalarCardColorbarRect(card: Rect, with_step_line: bool) Rect {
        const top: f32 = if (with_step_line) 110.0 else 92.0;
        return .{
            .x = card.x + 14.0,
            .y = card.y + top,
            .w = 22.0,
            .h = @max(60.0, card.h - top - 16.0),
        };
    }

    /// Returns true when `(x, y)` is over any visible UI element (or an active drag/modal).
    /// `(x, y)` is in physical pixels, like every pointer entry point; it is
    /// divided by `state.ui_scale` here and the rest works in logical pixels.
    pub fn isPointerOverUi(self: *const StudioOverlay, x: f32, y: f32, state: UiSnapshotState) bool {
        const lx, const ly = pointerToLogical(state, x, y);
        return self.isPointerOverUiLogical(lx, ly, state);
    }

    fn isPointerOverUiLogical(self: *const StudioOverlay, x: f32, y: f32, state: UiSnapshotState) bool {
        if (self.file_picker_open or self.export_modal_open or self.exportResultShown() or self.isDragging()) return true;
        if (!std.math.isFinite(x) or !std.math.isFinite(y)) return false;
        return self.hitTest(self.computeLayout(state), state, x, y).kind != .none;
    }

    /// Processes a primary mouse button press at `(x, y)`.
    ///
    /// Actions fire on press (as before). `consumed` is decided from the UI
    /// under the pointer before any state changes, so a click that closes the
    /// modal is still consumed and never starts a camera drag.
    pub fn handlePointerDown(self: *StudioOverlay, x_px: f32, y_px: f32, state: UiSnapshotState) UiEventResult {
        const x, const y = pointerToLogical(state, x_px, y_px);
        if (!std.math.isFinite(x) or !std.math.isFinite(y)) return .{};
        self.hover_pos = .{ x, y };
        const before = self.visualState();
        const consumed = self.isPointerOverUiLogical(x, y, state);
        const layout = self.computeLayout(state);

        // A press anywhere while the FPS popup is open is UI input: an outside
        // press closes the popup and must not start a camera drag.
        const popup_was_open = self.fpsPopupShown(state);
        const menu_was_open = self.menu_state.open != null;
        const card_was_open = self.transient == .settings_card or self.transient == .help_card;

        const hit = self.hitTest(layout, state, x, y);
        self.hover_id = hit;
        self.syncHoverTip();
        self.pressed_id = if (hit.isInteractive()) hit else .{};

        const action = self.activate(hit, layout, state, x, y);

        // A widget that vanished (closed modal, toggled panel) cannot stay pressed;
        // the hover target is re-evaluated against what is now visible.
        const after_hit = self.hitTest(layout, state, x, y);
        if (!after_hit.eql(hit)) {
            self.pressed_id = .{};
            self.hover_id = after_hit;
            self.syncHoverTip();
        }

        return .{
            .action = action,
            .consumed = consumed or popup_was_open or menu_was_open or card_was_open or action != .none,
            .visual_changed = action != .none or !before.eql(self.visualState()),
        };
    }

    /// Tracks pointer hover (also without a drag, `FR-004`) and processes active
    /// slider / timeline drag gestures.
    pub fn handlePointerMove(self: *StudioOverlay, x_px: f32, y_px: f32, state: UiSnapshotState) UiEventResult {
        const x, const y = pointerToLogical(state, x_px, y_px);
        if (!std.math.isFinite(x) or !std.math.isFinite(y)) return .{};
        self.hover_pos = .{ x, y };
        const before = self.visualState();
        const layout = self.computeLayout(state);

        var action: UiAction = .none;
        if (self.dragging_picker_scroll) {
            self.pickerScrollDrag(layout, y);
        } else if (self.dragging_export != .none) {
            self.exportDrag(layout, x);
        } else if (self.isDragging()) {
            action = self.dragAction(layout, state, x);
        } else {
            self.hover_id = self.hitTest(layout, state, x, y);
            self.syncHoverTip();
            // An open menu follows the pointer to the next name.
            if (self.menu_state.open) |open| {
                if (self.hover_id.kind == .menu_name) {
                    const m = menu_model.all_menus[self.hover_id.index];
                    if (m != open) self.openMenu(m);
                }
                self.menu_state.hover_item = if (self.hover_id.kind == .menu_item) self.hover_id.index else null;
            }
        }

        return .{
            .action = action,
            .consumed = self.isPointerOverUiLogical(x, y, state),
            .visual_changed = action != .none or !before.eql(self.visualState()),
        };
    }

    /// Ends any press or drag gesture. Called for every primary button release,
    /// including releases that end a camera drag (then nothing changes).
    pub fn handlePointerUp(self: *StudioOverlay, x_px: f32, y_px: f32, state: UiSnapshotState) UiEventResult {
        const x, const y = pointerToLogical(state, x_px, y_px);
        const before = self.visualState();
        const had_gesture = self.pressed_id.kind != .none or self.isDragging();
        self.pressed_id = .{};
        self.dragging_slice = false;
        self.dragging_timeline = false;
        self.dragging_point_size = false;
        self.dragging_line_width = false;
        self.dragging_export = .none;
        self.dragging_picker_scroll = false;
        if (std.math.isFinite(x) and std.math.isFinite(y)) {
            self.hover_pos = .{ x, y };
            self.hover_id = self.hitTest(self.computeLayout(state), state, x, y);
            self.syncHoverTip();
        }
        return .{
            .consumed = had_gesture,
            .visual_changed = !before.eql(self.visualState()),
        };
    }

    /// Handles mouse-wheel scrolling over the picker modal or the variable card lists.
    /// Returns true when the UI consumed the wheel event.
    /// `(x, y)` is in physical pixels; `delta_steps` is not scaled.
    pub fn handleScroll(self: *StudioOverlay, x_px: f32, y_px: f32, delta_steps: f32, state: UiSnapshotState) bool {
        const x, const y = pointerToLogical(state, x_px, y_px);
        const layout = self.computeLayout(state);
        const finite_pos = std.math.isFinite(x) and std.math.isFinite(y);

        // The export modal and the progress / result modals have no scrolling
        // content but block the camera behind them.
        if (self.exportResultShown()) return true;
        if (self.export_modal_open and !self.file_picker_open) return true;

        if (!self.file_picker_open) {
            // A panel scrolls its sections; elsewhere the wheel is the camera's.
            if (!finite_pos) return false;
            if (self.leftGeo(state)) |geo| {
                if (geo.panel.contains(x, y)) {
                    self.scrollLeft(geo, delta_steps);
                    return true;
                }
            }
            if (self.rightGeo(state)) |geo| {
                if (geo.panel.contains(x, y)) {
                    self.scrollRight(geo, delta_steps);
                    return true;
                }
            }
            return false;
        }

        if (!std.math.isFinite(delta_steps) or delta_steps == 0.0) {
            return finite_pos and layout.picker_card.contains(x, y);
        }

        const list_rect = pickerListRect(layout.picker_card, self.shortcutItems());
        const vis_rows = visiblePickerRows(list_rect);
        self.scroll_offset = scrollBy(self.scroll_offset, delta_steps, self.pickerVisibleCount(), vis_rows);
        return true;
    }

    // -----------------------------------------------------------------------
    // Interaction state
    // -----------------------------------------------------------------------

    fn isDragging(self: *const StudioOverlay) bool {
        return self.dragging_slice or self.dragging_timeline or
            self.dragging_point_size or self.dragging_line_width or
            self.dragging_export != .none or self.dragging_picker_scroll;
    }

    /// The FPS popup is drawn and hit-tested only above a visible timeline and
    /// never together with a modal (`popupExclusivityInv`).
    fn fpsPopupShown(self: *const StudioOverlay, state: UiSnapshotState) bool {
        return self.fps_popup_open and !self.file_picker_open and !self.export_modal_open and
            !self.exportResultShown() and state.has_dataset and state.total_steps > 1;
    }

    fn visualState(self: *const StudioOverlay) VisualState {
        return .{
            .hover = self.hover_id,
            .pressed = self.pressed_id,
            .picker_open = self.file_picker_open,
            .picker_mode = self.picker_mode,
            .picker_generation = self.picker_generation,
            .scroll_offset = self.scroll_offset,
            .display_panel_open = self.display_panel_open,
            .variables_panel_open = self.variables_panel_open,
            .scalar_scroll = self.scalar_scroll,
            .time_scroll = self.time_scroll,
            .dragging_slice = self.dragging_slice,
            .dragging_timeline = self.dragging_timeline,
            .dragging_point_size = self.dragging_point_size,
            .dragging_line_width = self.dragging_line_width,
            .export_open = self.export_modal_open,
            .export_text_focus = self.export_text_focus,
            .export_size_edit_gen = self.export_size_edit_gen,
            .export_anim_choice = self.export_settings.anim_choice,
            .export_size_choice = self.export_settings.size_choice,
            .export_generation = self.export_generation,
            .dragging_export = self.dragging_export,
            .fps_popup_open = self.fps_popup_open,
            .layer_panel_open = self.layer_panel_open,
            .picker_sort = self.picker_sort,
            .picker_text_focus = self.picker_text_focus,
            .picker_text_generation = self.picker_text_generation,
            .dragging_picker_scroll = self.dragging_picker_scroll,
            .export_phase = self.export_phase,
            .layer_scroll = self.layer_scroll,
            .menu_open = self.menu_state.open,
            .transient = self.transient,
            .shell_view = self.shell_view,
            .panel_scroll = self.panel_scroll,
            .tooltip = self.tooltip,
        };
    }

    /// Returns the top-most UI element under `(x, y)`; `.none` means the 3D viewport
    /// (or, while the picker is open, the area outside the modal card).
    fn hitTest(self: *const StudioOverlay, layout: Layout, state: UiSnapshotState, x: f32, y: f32) WidgetId {
        // A pinned tip, or a tip in a card or a modal, is on top of all.
        if (self.tooltip.child_tip != null or self.tooltip.pinned != null) {
            if (self.tip_rect) |r| {
                if (r.contains(x, y)) return .{ .kind = .tooltip };
            }
        }
        if (self.exportResultShown()) return self.hitTestExportResult(layout, x, y);
        if (self.file_picker_open) {
            if (self.helpRect(layout, state, .picker_open_folder)) |r| {
                if (r.contains(x, y)) return WidgetId.at(.help, @intFromEnum(help_texts.HelpTopic.picker_open_folder));
            }
            return self.hitTestPicker(layout.picker_card, x, y);
        }
        if (self.export_modal_open) return self.hitTestExport(layout.export_card, x, y);

        // The open menu, then the menu bar.
        if (self.menu_state.open) |open| {
            const drop = menuDropdownRect(layout, open);
            if (drop.contains(x, y)) {
                for (0..menu_model.items(open).len) |i| {
                    if (menuItemRect(drop, i).contains(x, y)) return WidgetId.at(.menu_item, i);
                }
                return .{ .kind = .card };
            }
        }
        if (layout.shell.menu_bar.contains(x, y)) {
            for (0..menu_model.all_menus.len) |i| {
                if (menuNameRect(layout, i).contains(x, y)) return WidgetId.at(.menu_name, i);
            }
            return .{ .kind = .card };
        }

        // 0. FPS popup (drawn above every non-modal card)
        if (self.fpsPopupShown(state)) {
            const pop = fpsPopupRect(layout);
            if (pop.contains(x, y)) {
                for (0..fps_popup_presets.len) |i| {
                    if (fpsOptionRect(pop, i).contains(x, y)) return WidgetId.at(.fps_option, i);
                }
                return .{ .kind = .fps_popup };
            }
        }

        // The settings card or the help card.
        switch (self.transient) {
            .settings_card => {
                const g = settingsGeoFor(layout.toolbar, layout.screen_w);
                if (g.card.contains(x, y)) return hitTestSettingsCard(g, x, y);
            },
            .help_card => |which| {
                const g = helpGeoFor(layout.screen_w, layout.screen_h, which);
                if (g.card.contains(x, y)) return if (g.close.contains(x, y)) .{ .kind = .card_close } else .{ .kind = .card };
            },
            else => {},
        }

        // The status bar and its ［ショートカット］.
        if (layout.shell.status_bar.contains(x, y)) {
            var st: StatusTexts = .{};
            const items = statusItemRects(layout.shell.status_bar, st.texts(state));
            if (items[3].contains(x, y)) return .{ .kind = .status_shortcuts };
            return .{ .kind = .card };
        }

        // 1. Top floating toolbar
        if (layout.toolbar.contains(x, y)) {
            for (0..toolbar_buttons.len) |idx| {
                if (toolbarButtonRect(layout.toolbar, idx).contains(x, y)) return WidgetId.at(.toolbar, idx);
            }
            return .{ .kind = .card };
        }

        // 2. Top-right clickable XYZ orientation gizmo (off: the 3D view gets the pointer)
        if (self.shell_view.show_gizmo) {
            if (hitTestGizmo(layout.gizmo_center, state.cam_basis, x, y)) |preset| {
                return WidgetId.at(.gizmo, @intFromEnum(preset));
            }
            if (layout.gizmo_box.contains(x, y)) return .{ .kind = .card };
        }

        // Completion banner (drawn above the panels, toast, and timeline)
        if (self.banner_visible) {
            const box = self.bannerBox(layout);
            if (box.contains(x, y)) {
                if (bannerCloseRect(box).contains(x, y)) return .{ .kind = .banner_close };
                return .{ .kind = .card };
            }
        }

        // 3. Today's Display Settings card over the left panel, then the
        // 「?」 of the panels and the playback bar, then the left panel.
        if (layout.leftShown() and self.display_panel_open and layout.display_section.contains(x, y)) {
            return hitTestDisplayCard(layout.display_section, x, y);
        }
        if (self.hitTestHelp(layout, state, x, y)) |id| return id;
        if (self.leftGeo(state)) |geo| {
            if (hitTestLeft(geo, state, x, y)) |id| return id;
        }
        if (self.rightGeo(state)) |geo| {
            if (hitTestRight(geo, state, x, y)) |id| return id;
        }

        // 4. Toast (drawn above the timeline); the layer-removal toast is the Undo button.
        if (state.toast_text) |toast| {
            if (toast.len > 0 and layout.toast_box.contains(x, y)) {
                return .{ .kind = if (state.toast_undo) .toast_undo else .card };
            }
        }

        if (state.has_dataset) {
            if (state.total_steps > 1 and layout.timeline_bar.contains(x, y)) {
                for (0..5) |idx| {
                    if (timelineBtnRect(layout.timeline_bar, idx).contains(x, y)) return WidgetId.at(.timeline_btn, idx);
                }
                if (grow(timelineScrubRect(layout.timeline_bar), 8.0, 10.0).contains(x, y)) return .{ .kind = .timeline_scrub };
                return .{ .kind = .card };
            }
            if (compareHudShown(state) and layout.compare_card.contains(x, y)) return .{ .kind = .card };
        } else if (self.welcomeShown(state) and layout.welcome.contains(x, y)) {
            return .{ .kind = .card };
        }

        return .{};
    }

    fn hitTestPicker(self: *const StudioOverlay, card: Rect, x: f32, y: f32) WidgetId {
        if (!card.contains(x, y)) return .{};
        if (modalCloseXRect(card).contains(x, y)) return .{ .kind = .modal_close_x };
        if (pickerCloseRect(card).contains(x, y)) return .{ .kind = .modal_close_btn };
        // The footer slot left of ［閉じる］: select (folder mode) or open (file mode).
        if (pickerSelectFolderRect(card).contains(x, y)) {
            return switch (self.picker_mode) {
                .choose_folder => .{ .kind = .picker_select_folder },
                .open_file => .{ .kind = .picker_open_folder },
            };
        }
        if (pickerUpRect(card).contains(x, y)) return .{ .kind = .picker_nav_up };

        const items = self.shortcutItems();
        for (0..items.len) |i| {
            if (pickerShortcutRect(card, items, i).contains(x, y)) return WidgetId.at(.picker_shortcut, i);
        }
        if (pickerPathRect(card, items).contains(x, y)) return .{ .kind = .picker_path_field };
        for (0..2) |k| {
            if (pickerSortChoiceRect(card, items, k).contains(x, y)) return WidgetId.at(.picker_sort, k);
        }
        if (pickerSearchRect(card, items).contains(x, y)) return .{ .kind = .picker_search };

        const list_r = pickerListRect(card, items);
        if (list_r.contains(x, y)) {
            const total = self.pickerVisibleCount();
            const vis_rows = visiblePickerRows(list_r);
            if (total > vis_rows and grow(pickerScrollTrackRect(list_r), 4.0, 0.0).contains(x, y)) {
                return .{ .kind = .picker_scrollbar };
            }
            const row_idx: usize = @intFromFloat(@floor((y - list_r.y) / picker_row_h));
            if (row_idx < vis_rows and self.scroll_offset + row_idx < total) {
                return WidgetId.at(.picker_row, row_idx);
            }
        }
        return .{ .kind = .modal_body };
    }

    /// Same shape as `hitTestPicker`: outside the card = `.none` (closes it).
    fn hitTestExport(self: *const StudioOverlay, card: Rect, x: f32, y: f32) WidgetId {
        if (!card.contains(x, y)) return .{};
        if (exportCloseXRect(card).contains(x, y)) return .{ .kind = .modal_close_x };
        if (exportFooterCloseRect(card).contains(x, y)) return .{ .kind = .modal_close_btn };
        if (exportSubmitRect(card).contains(x, y)) return .{ .kind = .export_submit };
        for (export_help_topics) |topic| {
            const r = self.exportHelpRect(card, topic) orelse continue;
            if (r.contains(x, y)) return WidgetId.at(.help, @intFromEnum(topic));
        }
        for (0..export_tab_labels.len) |k| {
            if (exportTabRect(card, k).contains(x, y)) return WidgetId.at(.export_tab, k);
        }
        // Only the formats of the chosen tab are shown (`data-model.md` 9).
        const tab = ExportTab.ofFormat(self.export_settings.format);
        for (export_formats, 0..) |f, i| {
            if (ExportTab.ofFormat(f) == tab and exportFormatRect(card, i).contains(x, y)) return WidgetId.at(.export_format, i);
        }
        if (self.export_settings.format.kind() != .still) {
            for (0..gui_anim_labels.len) |k| {
                if (exportAnimRect(card, k).contains(x, y)) return WidgetId.at(.export_anim_mode, k);
            }
        }
        for (0..export_size_choice_count) |k| {
            if (exportSizeRect(card, k).contains(x, y)) return WidgetId.at(.export_size_choice, k);
        }
        if (self.export_settings.size_choice == .custom) {
            for ([_]ExportCustomPart{ .width_field, .height_field }, 0..) |part, k| {
                if (exportCustomPartRect(card, part).contains(x, y)) return WidgetId.at(.export_size_field, k);
            }
        }
        for (exportSectionsFor(self.export_settings.format), 0..) |sec, i| {
            if (hitTestExportSection(exportSectionCard(card, self.export_settings.format, i), sec, i, x, y)) |id| return id;
        }
        for (0..export_hud_labels.len) |k| {
            if (exportHudToggleRect(card, k).contains(x, y)) return WidgetId.at(.export_hud_toggle, k);
        }
        if (exportPickFolderRect(card).contains(x, y)) return .{ .kind = .export_pick_folder };
        if (exportNameFieldRect(card).contains(x, y)) return .{ .kind = .export_name_field };
        return .{ .kind = .modal_body };
    }

    /// Progress card: everything is modal body (not dismissible). Result
    /// modals: like `hitTestPicker`, outside = `.none` (dismisses).
    fn hitTestExportResult(self: *const StudioOverlay, layout: Layout, x: f32, y: f32) WidgetId {
        if (self.export_phase == .exporting_progress) return .{ .kind = .modal_body };
        const card = self.exportResultCard(layout);
        if (!card.contains(x, y)) return .{};
        if (modalCloseXRect(card).contains(x, y)) return .{ .kind = .modal_close_x };
        if (pickerCloseRect(card).contains(x, y)) return .{ .kind = .modal_close_btn };
        if (self.export_phase == .completed and exportResultOkRect(card).contains(x, y)) {
            return .{ .kind = .export_result_ok };
        }
        return .{ .kind = .modal_body };
    }

    fn hitTestExportSection(card: Rect, sec: ExportSection, i: usize, x: f32, y: f32) ?WidgetId {
        const ctrl = exportSectionCtrlRect(card, i);
        switch (sec) {
            .png_compression => {
                for (0..png_levels.len) |k| {
                    if (rowSlot(ctrl, png_levels.len, k, export_choice_max_w).contains(x, y)) return WidgetId.at(.export_png_level, k);
                }
            },
            .jpeg_quality => {
                if (grow(exportJpegSliderRect(card, i), 8.0, 4.0).contains(x, y)) return .{ .kind = .export_jpeg_slider };
            },
            .svg_mode => {
                for (0..svg_modes.len) |k| {
                    if (rowSlot(ctrl, svg_modes.len, k, export_choice_max_w).contains(x, y)) return WidgetId.at(.export_svg_mode, k);
                }
            },
            .loop_count => {
                for (0..2) |k| {
                    if (exportLoopRect(card, i, k).contains(x, y)) return WidgetId.at(.export_loop, k);
                }
            },
            .codec => {
                for (0..video_codecs.len) |k| {
                    if (rowSlot(ctrl, video_codecs.len, k, export_choice_max_w).contains(x, y)) return WidgetId.at(.export_codec, k);
                }
            },
            .crf => {
                for (0..crf_preset_labels.len) |k| {
                    if (exportCrfPresetRect(card, i, k).contains(x, y)) return WidgetId.at(.export_crf_preset, k);
                }
                if (grow(exportCrfSliderRect(card, i), 8.0, 4.0).contains(x, y)) return .{ .kind = .export_crf_slider };
            },
            .encoder_preset => {
                for (0..encoder_presets.len) |k| {
                    if (rowSlot(ctrl, encoder_presets.len, k, export_choice_max_w).contains(x, y)) return WidgetId.at(.export_preset, k);
                }
            },
        }
        return null;
    }

    /// Performs the click effect of `hit` and returns the action for the host.
    fn activate(self: *StudioOverlay, hit: WidgetId, layout: Layout, state: UiSnapshotState, x: f32, y: f32) UiAction {
        // Any click outside the focused export field commits it and ends
        // text input (pressing the other size field moves the focus there).
        const on_focused = switch (self.export_text_focus) {
            .none => true,
            .name => hit.kind == .export_name_field,
            .width => hit.kind == .export_size_field and hit.index == 0,
            .height => hit.kind == .export_size_field and hit.index == 1,
        };
        if (!on_focused) self.leaveExportTextFocus();
        if (hit.kind != .picker_search and hit.kind != .picker_path_field) self.picker_text_focus = .none;
        const prev_child = self.tooltip.child_tip;

        // Open menu: a press outside it closes it; on the empty 3D view the
        // press does nothing else, on another part it then acts as usual
        // (FR-002: outside, no menu item runs).
        if (self.menu_state.open != null and hit.kind != .menu_name and hit.kind != .menu_item and
            !(hit.kind == .card and menuDropdownRect(layout, self.menu_state.open.?).contains(x, y)))
        {
            self.closeMenu();
            if (hit.kind == .none) return .none;
        }

        // FPS popup: a press outside it (and outside the fps button, which
        // toggles it) closes it. A press on the empty viewport only closes it;
        // a press on another widget closes it and then acts as usual.
        if (self.fps_popup_open) {
            const keeps_popup = hit.kind == .fps_option or hit.kind == .fps_popup or
                (hit.kind == .timeline_btn and hit.index == fps_btn_index);
            if (!self.fpsPopupShown(state)) {
                self.closeFpsPopup();
            } else if (!keeps_popup) {
                self.closeFpsPopup();
                if (hit.kind == .none) return .none;
            }
        }

        // Settings card, help card, a pinned tip: a press outside closes it
        // (and its tip); on the empty 3D view nothing else, on a part that
        // part then works. A press inside the settings card takes only its tip.
        switch (self.transient) {
            .settings_card, .help_card, .tooltip_pinned => {
                const inside = if (self.transient == .tooltip_pinned)
                    hit.kind == .tooltip or (hit.kind == .help and self.tooltip.pinned != null and hit.index == @intFromEnum(self.tooltip.pinned.?))
                else if (self.transientCardRect(layout)) |card| card.contains(x, y) else false;
                if (inside) {
                    if (hit.kind != .tooltip) self.tooltip.child_tip = null;
                } else {
                    self.closeTransient();
                    if (hit.kind == .none) return .none;
                }
            },
            else => {},
        }

        // In a modal (picker, export settings), a press on a part or a field
        // takes only the tip; on the scrim the first press takes the tip,
        // the next one closes the modal (UI-008).
        if ((self.file_picker_open or self.export_modal_open) and hit.kind != .tooltip) {
            if (self.tooltip.child_tip != null) {
                self.tooltip.child_tip = null;
                if (hit.kind == .none) return .none;
            }
        }

        switch (hit.kind) {
            .none => {
                // Outside click on the modal scrim closes the top-most modal in this
                // frame (`FR-004`); a folder picker over the export modal goes first.
                self.closeTopModal();
                return .none;
            },
            .card, .modal_body, .fps_popup => return .none,
            .section_toggle => {
                self.panel_scroll.left_sections[hit.index] = !self.panel_scroll.left_sections[hit.index];
                return .none;
            },
            .menu_name => {
                const m = menu_model.all_menus[hit.index];
                if (self.menu_state.open == m) self.closeMenu() else self.openMenu(m);
                return .none;
            },
            .menu_item => {
                const open = self.menu_state.open orelse return .none;
                const list = menu_model.items(open);
                if (hit.index >= list.len) return .none;
                const item = list[hit.index];
                // A Disabled item does nothing; the menu stays open.
                if (menuItemDisabled(item, state)) return .none;
                self.closeMenu();
                return self.runCommand(item.command);
            },
            .fps_option => {
                self.closeFpsPopup();
                return .{ .set_fps = fps_popup_presets[hit.index] };
            },
            .card_close => {
                self.closeTransient();
                return .none;
            },
            .tooltip => return .none,
            .help => {
                // A 「?」 in a card or a modal: its tip with the parent (`child_tip`),
                // shown / hidden by each press. Elsewhere the pinned tip (`Transient`).
                const topic: help_texts.HelpTopic = @enumFromInt(hit.index);
                if (helpIsChild(topic)) {
                    self.tooltip.child_tip = if (prev_child == topic) null else topic;
                    if (self.tooltip.child_tip == null) self.hideHoverTipOf(topic);
                } else if (self.tooltip.pinned == topic) {
                    self.closeTransient();
                    self.hideHoverTipOf(topic);
                } else {
                    self.setTransient(.tooltip_pinned);
                    self.tooltip.pinned = topic;
                }
                return .none;
            },
            .status_shortcuts => return self.runCommand(.show_shortcuts),
            .modal_close_x, .modal_close_btn => {
                self.closeTopModal();
                return .none;
            },
            .picker_open_folder => {
                // ［このフォルダを開く］: the folder itself is opened as a sequence
                // (`DatasetSequence.open` accepts folders).
                const chosen = self.gpa.dupe(u8, self.current_dir.items) catch return .none;
                if (self.selected_load_path) |old| self.gpa.free(old);
                self.selected_load_path = chosen;
                self.closeFilePicker();
                return .{ .load_path = chosen };
            },
            .picker_sort => {
                // `UI-024`: 0 = 更新日時, 1 = 名前; pressing the current one changes nothing.
                self.setPickerSortOrder(if (hit.index == 0) .modified_desc else .name_asc);
                return .none;
            },
            .picker_search => {
                self.picker_text_focus = .search;
                return .none;
            },
            .picker_path_field => {
                if (self.picker_text_focus != .path) {
                    self.picker_path_input.clearRetainingCapacity();
                    self.picker_path_input.appendSlice(self.gpa, self.current_dir.items) catch {};
                    self.picker_text_focus = .path;
                    self.picker_text_generation +%= 1;
                }
                return .none;
            },
            .picker_scrollbar => {
                const list_r = pickerListRect(layout.picker_card, self.shortcutItems());
                const track = pickerScrollTrackRect(list_r);
                const thumb = pickerScrollThumbRect(track, self.pickerVisibleCount(), visiblePickerRows(list_r), self.scroll_offset);
                // Grabbing the thumb keeps its offset; a track click centers it on the pointer.
                self.picker_scroll_grab = if (y >= thumb.y and y <= thumb.y + thumb.h) y - thumb.y else thumb.h * 0.5;
                self.dragging_picker_scroll = true;
                self.pickerScrollDrag(layout, y);
                return .none;
            },
            .picker_nav_up => {
                self.navigateUp();
                return .none;
            },
            .picker_shortcut => {
                const items = self.shortcutItems();
                if (hit.index < items.len) self.navigateToSlice(items[hit.index].abs_path);
                return .none;
            },
            .picker_row => return self.activatePickerRow(hit.index),
            .picker_select_folder => {
                const chosen = self.gpa.dupe(u8, self.current_dir.items) catch return .none;
                if (self.selected_folder) |old| self.gpa.free(old);
                self.selected_folder = chosen;
                self.closeFilePicker();
                // Picked from the export modal: it becomes the destination folder.
                if (self.export_modal_open) self.setExportDir(chosen) catch {};
                return .{ .folder_selected = chosen };
            },
            .toolbar => {
                return switch (toolbar_buttons[hit.index].kind) {
                    .open_file => blk: {
                        self.openFilePicker();
                        break :blk .open_file;
                    },
                    // ［全体表示］ keeps the view angles; ［等角］ rotates to the preset (`FR-006`).
                    .fit_all => .fit_camera,
                    .preset_iso => .{ .apply_preset = .isometric },
                    .preset_front => .{ .apply_preset = .front },
                    .preset_top => .{ .apply_preset = .top },
                    .preset_side => .{ .apply_preset = .side },
                    .theme_dark => .{ .set_theme = .dark },
                    .theme_light => .{ .set_theme = .light },
                    .open_export => blk: {
                        // ［書き出し］ opens the modal with the current format.
                        self.openExportModal(null);
                        break :blk .none;
                    },
                    // The same as 「環境設定…」 and 「ショートカット」 (FR-002).
                    .open_settings => self.runCommand(.open_settings),
                    .open_help => self.runCommand(.show_shortcuts),
                };
            },
            .gizmo => return .{ .apply_preset = @enumFromInt(hit.index) },
            .slice_axis => {
                const axes = [_]plane_slice.Axis{ .x, .y, .z };
                return .{ .set_slice_axis = axes[hit.index] };
            },
            .slice_toggle => return .toggle_slice,
            .slice_track => {
                self.dragging_slice = true;
                self.drag_box = self.sliderBoxAt(state, hit, x, y);
                return self.dragAction(layout, state, x);
            },
            .timeline_btn => return switch (hit.index) {
                0 => .{ .step_delta = -1 },
                1 => .toggle_play,
                2 => .{ .step_delta = 1 },
                3 => .toggle_loop,
                else => blk: {
                    // Opens / closes the FPS popup; the rate is set by picking an item.
                    if (self.fps_popup_open) self.closeFpsPopup() else self.setTransient(.fps_popup);
                    break :blk .none;
                },
            },
            .timeline_scrub => {
                self.dragging_timeline = true;
                return self.dragAction(layout, state, x);
            },
            .repr => return .{ .set_representation = representation_modes[hit.index] },
            .bg_preset => return .{ .set_background_preset = background_presets[hit.index] },
            .point_slider => {
                self.dragging_point_size = true;
                self.drag_box = self.sliderBoxAt(state, hit, x, y);
                return self.dragAction(layout, state, x);
            },
            .line_slider => {
                if (!state.wide_lines_supported) {
                    // Disabled: consumed, no press feedback, no action.
                    self.pressed_id = .{};
                    return .none;
                }
                self.dragging_line_width = true;
                self.drag_box = self.sliderBoxAt(state, hit, x, y);
                return self.dragAction(layout, state, x);
            },
            .theme_choice => return .{ .set_theme = if (hit.index == 0) .dark else .light },
            .scalar_row => return .{ .set_active_scalar = if (hit.index == 0) null else @as(usize, hit.index) - 1 },
            .time_row => return .{ .set_time_axis = hit.index },
            .scan_btn => return .scan_time_sources,
            // Another tab picks its first format; the tab shown now changes nothing
            // (`data-model.md` 9).
            .export_tab => {
                const tab: ExportTab = @enumFromInt(@min(hit.index, export_tab_labels.len - 1));
                if (ExportTab.ofFormat(self.export_settings.format) != tab) {
                    self.export_settings.setFormat(tab.firstFormat());
                    self.markExportChanged();
                }
                return .none;
            },
            .export_format => {
                self.export_settings.setFormat(export_formats[hit.index]);
                self.markExportChanged();
                return .none;
            },
            .export_png_level => {
                self.export_settings.png_compression = png_levels[hit.index];
                self.markExportChanged();
                return .none;
            },
            .export_svg_mode => {
                self.export_settings.svg_mode = svg_modes[hit.index];
                self.markExportChanged();
                return .none;
            },
            .export_codec => {
                if (!self.export_settings.setCodec(video_codecs[hit.index])) {
                    // Disabled (e.g. H.264 in WebM): consumed, no press feedback.
                    self.pressed_id = .{};
                    return .none;
                }
                self.markExportChanged();
                return .none;
            },
            .export_crf_preset => {
                const s = &self.export_settings;
                s.crf = @min(export_config.crf_quality_presets[hit.index], s.video_codec.maxCrf());
                self.markExportChanged();
                return .none;
            },
            .export_preset => {
                self.export_settings.encoder_preset = encoder_presets[hit.index];
                self.markExportChanged();
                return .none;
            },
            .export_loop => {
                const s = &self.export_settings;
                if (hit.index == 0) {
                    if (s.loop_count > 0) s.loop_count -= 1;
                } else if (s.loop_count < max_loop_count) {
                    s.loop_count += 1;
                }
                self.markExportChanged();
                return .none;
            },
            .export_jpeg_slider => {
                self.dragging_export = .jpeg_quality;
                self.exportDrag(layout, x);
                return .none;
            },
            .export_crf_slider => {
                self.dragging_export = .crf;
                self.exportDrag(layout, x);
                return .none;
            },
            .export_pick_folder => {
                // Start the folder picker at the current destination.
                const dir = self.export_dir.items;
                if (dir.len > 0 and std.fs.path.isAbsolute(dir)) self.navigateToSlice(dir);
                self.openPicker(.choose_folder);
                return .none;
            },
            .export_name_field => {
                self.export_text_focus = .name;
                return .none;
            },
            .export_submit => return self.exportRequest(),
            .banner_close => {
                self.clearExportBanner();
                return .none;
            },
            .export_hud_toggle => {
                const h = &self.export_settings.hud;
                switch (hit.index) {
                    0 => h.colorbar = !h.colorbar,
                    1 => h.gizmo = !h.gizmo,
                    else => h.info = !h.info,
                }
                self.markExportChanged();
                return .none;
            },
            .export_anim_mode => {
                const m: GuiAnimMode = @enumFromInt(@min(hit.index, gui_anim_labels.len - 1));
                if (!m.selectable(state.total_steps)) {
                    // Disabled with one step: consumed, no press feedback.
                    self.pressed_id = .{};
                    return .none;
                }
                self.export_settings.anim_choice = m;
                self.markExportChanged();
                return .none;
            },
            .export_size_choice => {
                const choice: ExportSizeChoice = @enumFromInt(@min(hit.index, export_size_choice_count - 1));
                const es = &self.export_settings;
                if (choice == .custom and es.size_choice != .custom) {
                    // 「その他」 starts from the size chosen before it (`FR-002`);
                    // 「3D 表示の大きさ」 is the 3D view's (011).
                    const scene = self.exportScenePx(state);
                    const wh = exportSizeOf(es.*, scene[0], scene[1]);
                    es.custom_width = @intCast(wh[0]);
                    es.custom_height = @intCast(wh[1]);
                }
                es.size_choice = choice;
                self.markExportChanged();
                return .none;
            },
            .export_size_field => {
                self.focusSizeField(hit.index);
                return .none;
            },
            .export_result_ok => {
                self.dismissExportResult();
                return .none;
            },
            .layer_row => {
                if (layerIdAt(state, hit.index)) |id| return .{ .layer_set_active = id };
                return .none;
            },
            .layer_eye => {
                if (layerIdAt(state, hit.index)) |id| return .{ .layer_toggle_visible = id };
                return .none;
            },
            .layer_remove => {
                if (layerIdAt(state, hit.index)) |id| return .{ .layer_remove = id };
                return .none;
            },
            .layer_repr => {
                const item = hit.index / representation_modes.len;
                const k = hit.index % representation_modes.len;
                if (layerIdAt(state, item)) |id| {
                    return .{ .layer_set_representation = .{ .id = id, .mode = representation_modes[k] } };
                }
                return .none;
            },
            .layer_add_files => return .layer_add_files,
            .layer_add_folder => return .layer_add_folder,
            .compare_hud_toggle => return .toggle_compare_hud,
            .compare_layout => return .{
                .set_comparison_layout = if (hit.index == 0) .overlay else .side_by_side,
            },
            .compare_color_scale => return .{
                .set_color_scale_mode = if (hit.index == 0) .global_unified else .per_layer,
            },
            .compare_common_scalar => return .apply_common_scalar,
            .compare_auto_space => return .layers_auto_space_x,
            .compare_reset_offset => return .layers_reset_offsets,
            .layer_color_mode => {
                const n = layer_color_modes.len;
                if (layerIdAt(state, hit.index / n)) |id| {
                    return .{ .layer_set_color_mode = .{ .id = id, .mode = layer_color_modes[hit.index % n] } };
                }
                return .none;
            },
            .layer_tint_swatch => {
                const n = layer_manager.studio_tint_palette.len;
                if (layerIdAt(state, hit.index / n)) |id| {
                    return .{ .layer_set_tint = .{ .id = id, .palette_index = @intCast(hit.index % n) } };
                }
                return .none;
            },
            .layer_opacity => {
                const n = layer_opacity_choices.len;
                if (layerIdAt(state, hit.index / n)) |id| {
                    return .{ .layer_set_opacity = .{ .id = id, .opacity = layer_opacity_choices[hit.index % n] } };
                }
                return .none;
            },
            .layer_offset_nudge => {
                const item = hit.index / 2;
                const dir: i8 = if (hit.index % 2 == 0) -1 else 1;
                if (layerIdAt(state, item)) |id| return .{ .layer_nudge_offset_x = .{ .id = id, .dir = dir } };
                return .none;
            },
            .toast_undo => return .undo_layer_change,
        }
    }

    /// Closes the folder / file picker if open, otherwise the export modal.
    fn closeTopModal(self: *StudioOverlay) void {
        if (self.exportResultShown()) {
            self.dismissExportResult();
        } else if (self.file_picker_open) {
            self.closeFilePicker();
        } else if (self.export_modal_open) {
            self.closeExportModal();
        }
    }

    /// Applies the export slider drag at pointer `x` to `export_settings`.
    fn exportDrag(self: *StudioOverlay, layout: Layout, x: f32) void {
        const card = layout.export_card;
        const s = &self.export_settings;
        const sections = exportSectionsFor(s.format);
        switch (self.dragging_export) {
            .none => {},
            .jpeg_quality => {
                const i = std.mem.indexOfScalar(ExportSection, sections, .jpeg_quality) orelse return;
                const q = jpegQualityFromFraction(trackFraction(exportJpegSliderRect(card, i), x));
                if (q != s.jpeg_quality) {
                    s.jpeg_quality = q;
                    self.markExportChanged();
                }
            },
            .crf => {
                const i = std.mem.indexOfScalar(ExportSection, sections, .crf) orelse return;
                const v = crfFromFraction(trackFraction(exportCrfSliderRect(card, i), x), s.video_codec.maxCrf());
                if (v != s.crf) {
                    s.crf = v;
                    self.markExportChanged();
                }
            },
        }
    }

    /// Number of entries passing the search filter.
    fn pickerVisibleCount(self: *const StudioOverlay) usize {
        const query = self.pickerSearchQuery();
        if (query.len == 0) return self.entries.items.len;
        var count: usize = 0;
        for (self.entries.items) |ent| {
            if (pickerNameMatches(ent.name, query)) count += 1;
        }
        return count;
    }

    /// Index into `entries` of the `n`-th entry passing the search filter.
    fn pickerVisibleEntry(self: *const StudioOverlay, n: usize) ?usize {
        const query = self.pickerSearchQuery();
        if (query.len == 0) return if (n < self.entries.items.len) n else null;
        var seen: usize = 0;
        for (self.entries.items, 0..) |ent, i| {
            if (!pickerNameMatches(ent.name, query)) continue;
            if (seen == n) return i;
            seen += 1;
        }
        return null;
    }

    /// Scrollbar drag: the thumb top follows pointer `y` minus the grab offset.
    fn pickerScrollDrag(self: *StudioOverlay, layout: Layout, y: f32) void {
        const list_r = pickerListRect(layout.picker_card, self.shortcutItems());
        const track = pickerScrollTrackRect(list_r);
        self.scroll_offset = pickerOffsetFromThumbY(
            track,
            self.pickerVisibleCount(),
            visiblePickerRows(list_r),
            y - self.picker_scroll_grab,
        );
    }

    fn activatePickerRow(self: *StudioOverlay, row_idx: usize) UiAction {
        const entry_idx = self.pickerVisibleEntry(self.scroll_offset + row_idx) orelse return .none;
        const ent = self.entries.items[entry_idx];
        if (ent.is_dir) {
            const name_copy = self.gpa.dupe(u8, ent.name) catch return .none;
            defer self.gpa.free(name_copy);
            self.navigateInto(name_copy);
            return .none;
        }
        if (self.picker_mode != .open_file) return .none;
        const joined = self.joinCurrentPath(ent.name) catch return .none;
        if (self.selected_load_path) |old| self.gpa.free(old);
        self.selected_load_path = joined;
        self.closeFilePicker();
        return .{ .load_path = joined };
    }

    /// Box of the slider `hit` that was pressed: today's Display Settings card
    /// while it is open (it is drawn over the panels), else the right panel's.
    fn sliderBoxAt(self: *const StudioOverlay, state: UiSnapshotState, hit: WidgetId, x: f32, y: f32) ?Rect {
        const layout = self.computeLayout(state);
        if (layout.leftShown() and self.display_panel_open and layout.display_section.contains(x, y)) {
            if (hit.kind == .point_slider) return displayPointSliderRect(layout.display_section);
            if (hit.kind == .line_slider) return displayLineSliderRect(layout.display_section);
        }
        const geo = self.rightGeo(state) orelse return null;
        return rightPartRect(geo, state, hit);
    }

    /// Value action for the active slider / scrub drag at pointer `x`.
    fn dragAction(self: *const StudioOverlay, layout: Layout, state: UiSnapshotState, x: f32) UiAction {
        if (self.dragging_slice and state.has_dataset and state.slice_enabled) {
            const box = self.drag_box orelse return .none;
            return .{ .set_slice_pos = trackFraction(box, x) };
        }
        if (self.dragging_timeline and state.has_dataset and state.total_steps > 1) {
            return .{ .set_step = stepFromScrubX(timelineScrubRect(layout.timeline_bar), x, state.total_steps) };
        }
        if (self.dragging_point_size) {
            const box = self.drag_box orelse displayPointSliderRect(layout.display_section);
            return .{ .set_point_size = pointSizeFromFraction(trackFraction(box, x)) };
        }
        if (self.dragging_line_width) {
            const box = self.drag_box orelse displayLineSliderRect(layout.display_section);
            return .{ .set_line_width = lineWidthFromFraction(trackFraction(box, x)) };
        }
        return .none;
    }

    // -----------------------------------------------------------------------
    // Layout Computation (shared between rendering and hit-testing)
    // -----------------------------------------------------------------------

    pub const Layout = struct {
        screen_w: f32,
        screen_h: f32,
        /// Regions of the window (`contracts/screen-layout.md` 1・2), logical.
        shell: shell_layout.ShellLayout,
        /// Toolbar buttons strip, at the left of `shell.toolbar` (T068 lays
        /// the buttons out again).
        toolbar: Rect,
        gizmo_center: [2]f32,
        gizmo_box: Rect,
        /// Guide without data, centered in the visible part of the 3D view.
        welcome: Rect,
        /// Colorbar legend over the 3D view (`contracts/screen-layout.md` 6),
        /// `null` without data or while 「カラーバー」 is off.
        legend: ?Rect,
        /// Today's Display Settings card, opened by the toolbar's ［表示設定］
        /// over the top of the left panel (its background and theme move to
        /// the settings card in T073; the right panel has the rest).
        display_section: Rect,
        timeline_bar: Rect,
        toast_box: Rect,
        picker_card: Rect,
        /// Export Settings & Destination Folder modal card.
        export_card: Rect,
        /// Multi-layer comparison summary card (below the gizmo).
        compare_card: Rect,
        compare_rows: usize,
        /// 「書き出し中...」 / 「書き出し完了」 / failure card (centered).
        export_result_card: Rect,

        /// The left panel is open: it and today's Display Settings card are drawn.
        fn leftShown(self: Layout) bool {
            return self.shell.left_panel != null;
        }
    };

    /// Layout on the logical screen (`width / ui_scale` x `height / ui_scale`,
    /// fractional); every rect is in logical pixels. The regions come from
    /// `shellLayout` (the panels open in `shell_view`); the parts over the 3D
    /// view sit in its visible part (`contracts/screen-layout.md` 6).
    pub fn computeLayout(self: *const StudioOverlay, state: UiSnapshotState) Layout {
        return layoutFor(self.shell_view, state);
    }

    /// `computeLayout` with the panels open as in `view` (for tests that have
    /// no overlay).
    pub fn layoutFor(view: ShellView, state: UiSnapshotState) Layout {
        const shell = shellFor(view, state);
        const sw = shell.menu_bar.w;
        const sh = shell.status_bar.y + shell.status_bar.h;
        const vis = shell.scene_visible;

        const toolbar = shell.toolbar;

        const gizmo_x = vis.x + @max(0.0, vis.w - gizmo_size - 16.0);
        const gizmo_y = vis.y + 16.0;
        const gizmo_box = Rect{ .x = gizmo_x, .y = gizmo_y, .w = gizmo_size, .h = gizmo_size };
        const gizmo_center = [2]f32{ gizmo_x + gizmo_size * 0.5, gizmo_y + gizmo_size * 0.5 };

        const welcome = welcomeGeo(vis).card;

        // Without the timeline the bar keeps its place, unused.
        const timeline_bar = shell.timeline orelse blk: {
            const tl_w = @min(shell_layout.timeline_max_w, @max(shell_layout.timeline_min_w, vis.w - 32.0));
            break :blk Rect{
                .x = vis.x + (vis.w - tl_w) * 0.5,
                .y = vis.y + vis.h - shell_layout.timeline_bottom_gap - shell_layout.timeline_h,
                .w = tl_w,
                .h = shell_layout.timeline_h,
            };
        };
        const vis_bottom = vis.y + vis.h;
        const timeline_shown = shell.timeline != null;

        const vis_layers = visibleLayerRowCount(state);
        const compare_rows = @min(@max(vis_layers, 1), max_compare_hud_rows);
        const compare_h = 34.0 + @as(f32, @floatFromInt(compare_rows)) * compare_hud_row_h + 8.0;
        const cmp_w = @min(compare_hud_w, @max(1.0, vis.w - 32.0));
        const compare_card = Rect{
            .x = vis.x + @max(16.0, vis.w - cmp_w - 16.0),
            .y = gizmo_y + gizmo_size + 14.0,
            .w = cmp_w,
            .h = compare_h,
        };

        // Legend bottom right, 10 above the playback bar (`contracts/screen-layout.md` 6).
        const legend: ?Rect = if (state.has_dataset and view.show_colorbar) blk: {
            const bottom = if (timeline_shown) timeline_bar.y - 10.0 else vis_bottom - 16.0;
            break :blk Rect{ .x = vis.x + @max(0.0, vis.w - legend_w - 16.0), .y = bottom - legend_h, .w = legend_w, .h = legend_h };
        } else null;

        // The toast: 8 above the legend; without it as before.
        const toast_w = @min(460.0, @max(220.0, vis.w - 64.0));
        const toast_y = if (legend) |lg| lg.y - 8.0 - 34.0 else if (timeline_shown) timeline_bar.y - 44.0 else vis_bottom - 56.0;
        const toast_box = Rect{
            .x = vis.x + (vis.w - toast_w) * 0.5,
            .y = toast_y,
            .w = toast_w,
            .h = 34.0,
        };

        // Today's Display Settings card, over the top of the left panel.
        const zero = Rect{ .x = 0.0, .y = 0.0, .w = 0.0, .h = 0.0 };
        const lp = shell.left_panel orelse zero;
        const display_section = Rect{
            .x = @max(0.0, @min(lp.x + section_inset, sw - section_inset - panel_w)),
            .y = lp.y + section_inset,
            .w = panel_w,
            .h = display_card_h,
        };

        const picker_w = @min(640.0, @max(300.0, sw - 48.0));
        const picker_h = @min(470.0, @max(260.0, sh - 48.0));
        const picker_card = Rect{
            .x = (sw - picker_w) * 0.5,
            .y = (sh - picker_h) * 0.5,
            .w = picker_w,
            .h = picker_h,
        };

        const export_w = @min(680.0, @max(360.0, sw - 48.0));
        const export_h = exportModalMetrics(exportModalDensity(sh)).card_h;
        const export_card = Rect{
            .x = (sw - export_w) * 0.5,
            .y = @max(export_modal_margin, (sh - export_h) * 0.5),
            .w = export_w,
            .h = export_h,
        };

        const result_w = @min(560.0, @max(300.0, sw - 48.0));
        const result_h: f32 = 200.0;
        const export_result_card = Rect{
            .x = (sw - result_w) * 0.5,
            .y = @max(12.0, (sh - result_h) * 0.5),
            .w = result_w,
            .h = result_h,
        };

        return .{
            .screen_w = sw,
            .screen_h = sh,
            .shell = shell,
            .toolbar = toolbar,
            .gizmo_center = gizmo_center,
            .gizmo_box = gizmo_box,
            .welcome = welcome,
            .legend = legend,
            .display_section = display_section,
            .timeline_bar = timeline_bar,
            .toast_box = toast_box,
            .picker_card = picker_card,
            .export_card = export_card,
            .compare_card = compare_card,
            .compare_rows = compare_rows,
            .export_result_card = export_result_card,
        };
    }

    /// Name `index` (into `menu_model.all_menus`) on the menu bar.
    fn menuNameRect(layout: Layout, index: usize) Rect {
        const bar = layout.shell.menu_bar;
        var x = bar.x + menu_bar_inset;
        for (menu_model.all_menus[0..index]) |m| x += menuNameWidth(m);
        return .{ .x = x, .y = bar.y, .w = menuNameWidth(menu_model.all_menus[index]), .h = bar.h };
    }

    /// The open `menu` under its name, kept inside the window.
    fn menuDropdownRect(layout: Layout, menu: menu_model.MenuId) Rect {
        const name = menuNameRect(layout, @intFromEnum(menu));
        const n: f32 = @floatFromInt(menu_model.items(menu).len);
        const w = @min(menu_dropdown_w, layout.screen_w);
        return .{
            .x = @max(0.0, @min(name.x, layout.screen_w - w)),
            .y = name.y + name.h,
            .w = w,
            .h = menu_dropdown_pad * 2.0 + n * menu_item_h,
        };
    }

    fn menuItemRect(drop: Rect, index: usize) Rect {
        return .{
            .x = drop.x + menu_dropdown_pad,
            .y = drop.y + menu_dropdown_pad + @as(f32, @floatFromInt(index)) * menu_item_h,
            .w = drop.w - menu_dropdown_pad * 2.0,
            .h = menu_item_h,
        };
    }

    /// `item` is Disabled on the screen of `state` (`UI-004`).
    fn menuItemDisabled(item: menu_model.MenuItem, state: UiSnapshotState) bool {
        return switch (item.disabled_when) {
            .never => false,
            .no_data => !state.has_dataset,
            // Undo works only while the removal toast is up (`toast_undo`).
            .nothing_to_undo => !state.toast_undo,
        };
    }

    /// On / off state shown by a `toggle` item.
    fn menuItemOn(self: *const StudioOverlay, cmd: menu_model.Command, state: UiSnapshotState) bool {
        return switch (cmd) {
            .toggle_left_panel => self.shell_view.left_open,
            .toggle_right_panel => self.shell_view.right_open,
            .toggle_gizmo => self.shell_view.show_gizmo,
            .toggle_colorbar => self.shell_view.show_colorbar,
            .toggle_grid_floor => state.display.show_grid_floor,
            .toggle_bounds_box => state.display.show_bounds_box,
            .toggle_fullscreen => self.shell_view.fullscreen,
            .open_file, .open_folder, .export_media, .open_settings, .quit, .reset_view, .undo_layer_removal, .toggle_side_panels, .open_background, .show_shortcuts, .show_about => false,
        };
    }

    fn openMenu(self: *StudioOverlay, menu: menu_model.MenuId) void {
        self.setTransient(.{ .menu = menu });
    }

    fn closeMenu(self: *StudioOverlay) void {
        self.menu_state = .{};
        if (self.transient == .menu) self.transient = .none;
    }

    /// A command from a key (T074, FR-020): the same as its menu item. While
    /// that item is Disabled nothing happens (`.none`); a command with no item
    /// (Ctrl+B `toggle_side_panels`) is never Disabled. An open menu closes.
    pub fn runKeyCommand(self: *StudioOverlay, cmd: menu_model.Command, state: UiSnapshotState) UiAction {
        for (menu_model.all_menus) |m| {
            for (menu_model.items(m)) |item| {
                if (item.command == cmd and menuItemDisabled(item, state)) return .none;
            }
        }
        self.closeMenu();
        return self.runCommand(cmd);
    }

    /// Runs `cmd` as its menu item does: the overlay's own commands change
    /// the overlay here; the others return the action that does them.
    fn runCommand(self: *StudioOverlay, cmd: menu_model.Command) UiAction {
        switch (cmd) {
            .open_file => {
                self.openFilePicker();
                return .open_file;
            },
            .open_folder => {
                // As the toolbar button: the in-app picker is the fallback.
                self.openFilePicker();
                self.picker_for_open_folder = true;
                return .open_folder;
            },
            .export_media => {
                self.openExportModal(null);
                return .none;
            },
            .open_settings, .open_background => {
                self.setTransient(.settings_card);
                return .none;
            },
            .show_shortcuts => {
                self.setTransient(.{ .help_card = .shortcuts });
                return .none;
            },
            .show_about => {
                self.setTransient(.{ .help_card = .about });
                return .none;
            },
            .undo_layer_removal => return .undo_layer_change,
            .toggle_left_panel => self.shell_view.left_open = !self.shell_view.left_open,
            .toggle_right_panel => self.shell_view.right_open = !self.shell_view.right_open,
            .toggle_side_panels => {
                const any_open = self.shell_view.left_open or self.shell_view.right_open;
                self.shell_view.left_open = !any_open;
                self.shell_view.right_open = !any_open;
            },
            .toggle_gizmo => self.shell_view.show_gizmo = !self.shell_view.show_gizmo,
            .toggle_colorbar => self.shell_view.show_colorbar = !self.shell_view.show_colorbar,
            .quit, .reset_view, .toggle_grid_floor, .toggle_bounds_box, .toggle_fullscreen => return hostCommandAction(cmd).?,
        }
        return .none;
    }

    /// `r` without the room of a 「?」 at its right end.
    fn withoutHelpSlot(r: Rect) Rect {
        return .{ .x = r.x, .y = r.y, .w = @max(1.0, r.w - help_slot_w), .h = r.h };
    }

    /// Rect of the 「?」 of `topic` on the screen of `state`, or `null` when
    /// what holds it is not shown. Panel marks are given scrolled, also when
    /// scrolled out of their viewport (hits check the viewport).
    fn helpRect(self: *const StudioOverlay, layout: Layout, state: UiSnapshotState, topic: help_texts.HelpTopic) ?Rect {
        switch (topic) {
            .representation, .point_size, .line_width, .slice, .colormap => {
                const geo = self.rightGeo(state) orelse return null;
                return switch (topic) {
                    .representation => helpAtEnd(rightHeadRect(geo.sections[0])),
                    .point_size => helpAtEnd(rightSliderLabelRect(geo, 0)),
                    .line_width => helpAtEnd(rightSliderLabelRect(geo, 1)),
                    .slice => blk: {
                        const sw = rightSliceToggleRect(geo);
                        break :blk .{ .x = sw.x - 6.0 - help_mark_size, .y = sw.y + (sw.h - help_mark_size) * 0.5, .w = help_mark_size, .h = help_mark_size };
                    },
                    else => helpAtEnd(rightHeadRect(geo.sections[3])),
                };
            },
            .color_mode, .opacity, .x_offset => {
                const geo = self.leftGeo(state) orelse return null;
                const body = geo.bodies[1] orelse return null;
                if (activeLayerIndex(state) == null) return null;
                const g: usize = switch (topic) {
                    .color_mode => 1,
                    .opacity => 3,
                    else => 4,
                };
                return helpAtEnd(layerDetailHeadRect(body, state, g));
            },
            .layer_mode, .color_scale, .comparison_table, .apply_common_variable => {
                const geo = self.leftGeo(state) orelse return null;
                const body = geo.bodies[1] orelse return null;
                if (!layerCompareShown(state)) return null;
                const row: usize = switch (topic) {
                    .layer_mode => 0,
                    .color_scale => 1,
                    .comparison_table => 2,
                    else => 3,
                };
                return helpAfter(layerCompareRowRect(body, state, row));
            },
            .time_variable, .find_time_candidates => {
                const geo = self.leftGeo(state) orelse return null;
                const body = geo.bodies[2] orelse return null;
                return if (topic == .time_variable) helpAtEnd(varTimeHeadRect(body, state)) else helpAfter(varScanRectAt(body, state));
            },
            .background_theme => {
                if (self.transient != .settings_card) return null;
                const g = settingsGeoFor(layout.toolbar, layout.screen_w);
                return helpAfter(g.backgrounds[g.backgrounds.len - 1]);
            },
            .picker_open_folder => {
                if (!self.file_picker_open or self.picker_mode != .open_file) return null;
                return helpAfter(pickerSelectFolderRect(layout.picker_card));
            },
            .playback_fps => {
                if (!state.has_dataset or !timelineShown(state)) return null;
                return fpsHelpRect(layout.timeline_bar);
            },
            .export_output_type, .export_motion, .export_size, .export_png_compression, .export_jpg_quality, .export_svg_mode, .export_loop_count, .export_codec, .export_crf, .export_speed_preset, .export_overlays => {
                if (!self.export_modal_open or self.exportResultShown()) return null;
                return self.exportHelpRect(layout.export_card, topic);
            },
        }
    }

    /// The 「?」 of the panels and the playback bar under `(x, y)`.
    fn hitTestHelp(self: *const StudioOverlay, layout: Layout, state: UiSnapshotState, x: f32, y: f32) ?WidgetId {
        if (self.leftGeo(state)) |geo| {
            if (geo.viewport.contains(x, y)) {
                for (help_left_topics) |topic| {
                    const r = self.helpRect(layout, state, topic) orelse continue;
                    if (r.contains(x, y)) return WidgetId.at(.help, @intFromEnum(topic));
                }
            }
        }
        if (self.rightGeo(state)) |geo| {
            // Without data they are Disabled (the panel's hit test gives `.card`).
            if (state.has_dataset and geo.viewport.contains(x, y)) {
                for (help_right_topics) |topic| {
                    const r = self.helpRect(layout, state, topic) orelse continue;
                    if (r.contains(x, y)) return WidgetId.at(.help, @intFromEnum(topic));
                }
            }
        }
        if (self.helpRect(layout, state, .playback_fps)) |r| {
            if (r.contains(x, y)) return WidgetId.at(.help, @intFromEnum(help_texts.HelpTopic.playback_fps));
        }
        return null;
    }

    /// The tip shown: `child_tip`, else `pinned`, else `hover` (FR-021).
    fn shownTip(self: *const StudioOverlay) ?help_texts.HelpTopic {
        return self.tooltip.child_tip orelse self.tooltip.pinned orelse self.tooltip.hover;
    }

    /// The hover tip follows the 「?」 under the pointer.
    fn syncHoverTip(self: *StudioOverlay) void {
        const under: ?help_texts.HelpTopic = if (self.hover_id.kind == .help) @enumFromInt(self.hover_id.index) else null;
        if (self.help_hover_off != null and self.help_hover_off != under) self.help_hover_off = null;
        self.tooltip.hover = if (under != null and under == self.help_hover_off) null else under;
    }

    /// A press hid the tip of `topic`: the hover tip stays away until the pointer leaves its 「?」.
    fn hideHoverTipOf(self: *StudioOverlay, topic: help_texts.HelpTopic) void {
        self.help_hover_off = topic;
        self.tooltip.hover = null;
    }

    /// A 「?」: the round mark with the State Layer of an icon button.
    fn emitHelpMark(self: *StudioOverlay, r: Rect, topic: help_texts.HelpTopic) !void {
        return self.emitHelpMarkFlags(r, topic, false);
    }

    fn emitHelpMarkFlags(self: *StudioOverlay, r: Rect, topic: help_texts.HelpTopic, disabled: bool) !void {
        const id = WidgetId.at(.help, @intFromEnum(topic));
        try self.recordPart(r, id, disabled);
        const shown = if (self.shownTip()) |s_topic| s_topic == topic else false;
        const style = design_tokens.widgetStyleFlags(self.tok, .icon_button, self.widgetFlags(id, .{ .active = shown, .disabled = disabled }));
        try self.emitRoundedRect(r, r.h * 0.5, style.container);
        try self.emitIconAA(.help_circle, r.x + r.w * 0.5, r.y + r.h * 0.5, 14.0, style.content);
    }

    /// `text` broken into lines no wider than `max_w`, by the glyph advances.
    fn wrapByAdvance(self: *StudioOverlay, text: []const u8, px: u16, max_w: f32, out: [][]const u8) !usize {
        var count: usize = 0;
        var line_start: usize = 0;
        var w: f32 = 0.0;
        var idx: usize = 0;
        while (idx < text.len) {
            const cp_start = idx;
            _ = nextUtf8Codepoint(text, &idx);
            const cw = (try self.measureText(text[cp_start..idx], px, false)).width;
            if (w + cw > max_w and cp_start > line_start and count + 1 < out.len) {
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

    /// A `w` x `h` tip by `q` (`data-model.md` 5.2): below right, turned to
    /// the left / up when it would leave the window, 8 inside it.
    fn tipPlacement(layout: Layout, q: Rect, w: f32, h: f32) Rect {
        const sw = layout.screen_w;
        const sh = layout.screen_h;
        var x = q.x + q.w;
        if (x + w > sw - 8.0) x = q.x - w;
        x = std.math.clamp(x, 8.0, @max(8.0, sw - 8.0 - w));
        var y = q.y + q.h;
        if (y + h > sh - 8.0) y = q.y - h;
        y = std.math.clamp(y, 8.0, @max(8.0, sh - 8.0 - h));
        return .{ .x = x, .y = y, .w = w, .h = h };
    }

    /// The tip of `topic` by its 「?」 `q` (`tipPlacement`).
    fn emitTooltip(self: *StudioOverlay, layout: Layout, q: Rect, topic: help_texts.HelpTopic) !void {
        const t = self.tok;
        const w = @min(tip_max_w, @max(1.0, layout.screen_w - 16.0));
        const inner_w = w - tip_pad * 2.0;
        var title_lines: [tip_max_lines][]const u8 = undefined;
        const nt = try self.wrapByAdvance(help_texts.title(topic), tip_title_px, inner_w, &title_lines);
        var body_lines: [tip_max_lines][]const u8 = undefined;
        const nb = try self.wrapByAdvance(help_texts.body(topic), tip_body_px, inner_w, &body_lines);
        const h = tip_pad * 2.0 + @as(f32, @floatFromInt(nt + nb)) * tip_line_h + 4.0;
        const tip = tipPlacement(layout, q, w, h);
        self.tip_rect = tip;

        const prev_layer = self.part_layer;
        self.part_layer = if (self.tooltip.child_tip != null and (self.file_picker_open or self.export_modal_open)) .modal else .transient;
        defer self.part_layer = prev_layer;
        try self.recordPart(tip, .{ .kind = .tooltip }, false);
        try self.emitCard(tip, t.radius_md);
        var ly = tip.y + tip_pad;
        for (title_lines[0..nt]) |line| {
            try self.emitTextVCenteredLeft(.{ .x = tip.x + tip_pad, .y = ly, .w = inner_w, .h = tip_line_h }, 0.0, line, tip_title_px, t.text_primary, false);
            ly += tip_line_h;
        }
        ly += 4.0;
        for (body_lines[0..nb]) |line| {
            try self.emitTextVCenteredLeft(.{ .x = tip.x + tip_pad, .y = ly, .w = inner_w, .h = tip_line_h }, 0.0, line, tip_body_px, t.text_secondary, false);
            ly += tip_line_h;
        }
    }

    /// The icon-only toolbar button under the pointer (`toolbar_compact`), whose
    /// label is shown as a tip (FR-025, `contracts/screen-layout.md` 2.3).
    fn toolbarLabelTipIndex(self: *const StudioOverlay, layout: Layout) ?usize {
        if (self.hover_id.kind != .toolbar or self.hover_id.index >= toolbar_buttons.len) return null;
        return if (toolbarIconOnly(layout.toolbar, self.hover_id.index)) self.hover_id.index else null;
    }

    /// The label tip of toolbar button `index`: the card of the 「?」 tips
    /// (`tipPlacement` by the button) with the label as its one line, as wide
    /// as the label. Not a part: nothing in it is pressed.
    fn toolbarLabelTipRect(self: *StudioOverlay, layout: Layout, index: usize) !Rect {
        const text_w = (try self.measureText(toolbar_buttons[index].label, tip_title_px, false)).width;
        const w = @min(@min(tip_max_w, text_w + tip_pad * 2.0), @max(1.0, layout.screen_w - 16.0));
        return tipPlacement(layout, toolbarButtonRect(layout.toolbar, index), w, tip_pad * 2.0 + tip_line_h);
    }

    fn emitToolbarLabelTip(self: *StudioOverlay, layout: Layout, index: usize) !void {
        const t = self.tok;
        const tip = try self.toolbarLabelTipRect(layout, index);
        try self.emitCard(tip, t.radius_md);
        const line = Rect{ .x = tip.x + tip_pad, .y = tip.y + tip_pad, .w = tip.w - tip_pad * 2.0, .h = tip_line_h };
        try self.emitTextVCenteredLeft(line, 0.0, toolbar_buttons[index].label, tip_title_px, t.text_primary, false);
    }

    /// The card of the open settings / help card, `null` otherwise.
    fn transientCardRect(self: *const StudioOverlay, layout: Layout) ?Rect {
        return switch (self.transient) {
            .settings_card => settingsGeoFor(layout.toolbar, layout.screen_w).card,
            .help_card => |which| helpGeoFor(layout.screen_w, layout.screen_h, which).card,
            else => null,
        };
    }

    fn hitTestSettingsCard(g: SettingsGeo, x: f32, y: f32) WidgetId {
        if (g.close.contains(x, y)) return .{ .kind = .card_close };
        if (helpAfter(g.backgrounds[g.backgrounds.len - 1]).contains(x, y)) return WidgetId.at(.help, @intFromEnum(help_texts.HelpTopic.background_theme));
        for (g.themes, 0..) |r, k| if (r.contains(x, y)) return WidgetId.at(.theme_choice, k);
        for (g.backgrounds, 0..) |r, k| if (r.contains(x, y)) return WidgetId.at(.bg_preset, k);
        return .{ .kind = .card };
    }

    fn emitCardHeader(self: *StudioOverlay, card: Rect, close: Rect, title: []const u8) !void {
        const t = self.tok;
        try self.emitTextVCenteredLeft(.{ .x = card.x, .y = card.y, .w = card.w - card_close_size - 16.0, .h = card_header_h }, card_pad, title, 15, t.text_primary, false);
        try self.emitControl(close, .{ .kind = .card_close }, .control, .{}, "", .close, 12);
    }

    /// The settings card (FR-006): the theme and the background (UI-013).
    fn emitSettingsCard(self: *StudioOverlay, layout: Layout, state: UiSnapshotState) !void {
        const t = self.tok;
        const g = settingsGeoFor(layout.toolbar, layout.screen_w);
        self.part_layer = .transient;
        defer self.part_layer = .shell;
        try self.emitCard(g.card, t.radius_lg);
        try self.emitCardHeader(g.card, g.close, "設定");
        const disp = state.display;
        try self.emitTextVCenteredLeft(g.theme_label, 0.0, "テーマ", 12, t.text_secondary, false);
        const theme_labels = [_][]const u8{ "ダーク", "ライト" };
        const theme_modes = [_]design_tokens.ThemeMode{ .dark, .light };
        for (g.themes, 0..) |r, k| {
            try self.emitPillButton(r, WidgetId.at(.theme_choice, k), theme_labels[k], disp.theme == theme_modes[k], 12);
        }
        try self.emitTextVCenteredLeft(g.bg_label, 0.0, "背景", 12, t.text_secondary, false);
        for (background_presets, g.backgrounds, 0..) |preset, r, i| {
            try self.emitControl(r, WidgetId.at(.bg_preset, i), .control, .{ .active = disp.bg_preset == preset }, background_labels[i], null, 11);
            // Color swatch of the preset under the current theme.
            if (preset.rgb(disp.theme)) |rgb| {
                const sw = Rect{ .x = r.x + r.w * 0.5 - 7.0, .y = r.y + r.h - 8.0, .w = 14.0, .h = 3.0 };
                try self.emitRoundedRect(sw, 1.5, .{ rgb[0], rgb[1], rgb[2], 1.0 });
            }
        }
        try self.emitHelpMark(helpAfter(g.backgrounds[g.backgrounds.len - 1]), .background_theme);
    }

    /// The help card (FR-018): the shortcut list, or 「p3 について」.
    fn emitHelpCard(self: *StudioOverlay, layout: Layout, which: HelpCard) !void {
        const t = self.tok;
        const g = helpGeoFor(layout.screen_w, layout.screen_h, which);
        self.part_layer = .transient;
        defer self.part_layer = .shell;
        try self.emitCard(g.card, t.radius_lg);
        switch (which) {
            .shortcuts => {
                try self.emitCardHeader(g.card, g.close, "キーボードショートカット");
                for (help_shortcuts, 0..) |row, i| {
                    const r = helpRowRect(g, i);
                    const keys = helpShortcutKeys(row, menu_model.host_os);
                    const keys_w = (try self.measureText(keys, 12, false)).width;
                    var name_buf: [128]u8 = undefined;
                    const name = try truncateRightUtf8(self, row.name, @max(1.0, r.w - keys_w - 12.0), 12, false, &name_buf);
                    try self.emitTextVCenteredLeft(r, 0.0, name, 12, t.text_primary, false);
                    try self.emitTextVCenteredLeft(.{ .x = r.x + r.w - keys_w, .y = r.y, .w = keys_w, .h = r.h }, 0.0, keys, 12, t.text_secondary, false);
                }
            },
            .about => {
                try self.emitCardHeader(g.card, g.close, "p3 について");
                for (help_about_lines, 0..) |line, i| {
                    var buf: [160]u8 = undefined;
                    const r = helpRowRect(g, i);
                    const shown = try truncateRightUtf8(self, line, r.w, 12, false, &buf);
                    try self.emitTextVCenteredLeft(r, 0.0, shown, 12, if (i == 0) t.text_primary else t.text_secondary, false);
                }
            },
        }
    }

    /// Status bar (FR-009): background, a hairline above, the three items
    /// with hairlines between, and ［ショートカット］.
    fn emitStatusBar(self: *StudioOverlay, layout: Layout, state: UiSnapshotState) !void {
        const t = self.tok;
        const bar = layout.shell.status_bar;
        try self.emitRoundedRect(bar, 0.0, t.surface_card);
        try self.emitThinRect(.{ .x = bar.x, .y = bar.y, .w = bar.w, .h = 1.0 }, t.border_hairline);
        var st: StatusTexts = .{};
        const texts = st.texts(state);
        const items = statusItemRects(bar, texts);
        for (texts, 0..) |text, i| {
            var buf: [192]u8 = undefined;
            const shown = try truncateRightUtf8(self, text, @max(1.0, items[i].w), status_px, false, &buf);
            try self.emitTextVCenteredLeft(items[i], 0.0, shown, status_px, if (i == 0) t.text_primary else t.text_secondary, false);
            // Hairline in the middle of the gap after the item.
            const lx = items[i].x + items[i].w + status_gap * 0.5;
            try self.emitThinRect(.{ .x = lx, .y = bar.y + 5.0, .w = 1.0, .h = @max(1.0, bar.h - 10.0) }, t.border_hairline);
        }
        try self.emitControl(items[3], .{ .kind = .status_shortcuts }, .row, .{}, status_shortcuts_label, null, status_px);
    }

    /// Menu bar: background, a hairline below, and the four names.
    fn emitMenuBar(self: *StudioOverlay, layout: Layout) !void {
        const t = self.tok;
        const bar = layout.shell.menu_bar;
        try self.emitRoundedRect(bar, 0.0, t.surface_card);
        try self.emitThinRect(.{ .x = bar.x, .y = bar.y + bar.h - 1.0, .w = bar.w, .h = 1.0 }, t.border_hairline);
        for (menu_model.all_menus, 0..) |m, i| {
            const open = if (self.menu_state.open) |o| o == m else false;
            try self.emitControl(menuNameRect(layout, i), WidgetId.at(.menu_name, i), .row, .{ .active = open }, menu_model.menuLabel(m), null, 13);
        }
    }

    /// The open menu: items with the on / off mark, the name and the keys.
    fn emitMenuDropdown(self: *StudioOverlay, layout: Layout, state: UiSnapshotState, menu: menu_model.MenuId) !void {
        const t = self.tok;
        const drop = menuDropdownRect(layout, menu);
        self.part_layer = .transient;
        defer self.part_layer = .shell;
        try self.emitCard(drop, t.radius_md);
        for (menu_model.items(menu), 0..) |item, i| {
            const r = menuItemRect(drop, i);
            const disabled = menuItemDisabled(item, state);
            try self.emitControl(r, WidgetId.at(.menu_item, i), .row, .{ .disabled = disabled }, "", null, 13);
            const text_color = if (disabled) t.text_disabled else t.text_primary;
            if (item.kind == .toggle and self.menuItemOn(item.command, state)) {
                try self.emitIconAA(.check, r.x + menu_mark_w * 0.5, r.y + r.h * 0.5, 14.0, text_color);
            }
            const keys = menu_model.itemShortcutLabel(item, menu_model.host_os);
            var keys_w: f32 = 0.0;
            if (keys.len > 0) {
                keys_w = (try self.measureText(keys, 12, false)).width;
                const kx = r.x + r.w - 10.0 - keys_w;
                try self.emitTextVCenteredLeft(.{ .x = kx, .y = r.y, .w = keys_w, .h = r.h }, 0.0, keys, 12, if (disabled) t.text_disabled else t.text_secondary, false);
            }
            const name_box = Rect{ .x = r.x + menu_mark_w, .y = r.y, .w = @max(1.0, r.w - menu_mark_w - keys_w - 20.0), .h = r.h };
            try self.emitTextVCenteredLeft(name_box, 0.0, item.label, 13, text_color, false);
        }
    }

    // -----------------------------------------------------------------------
    // Left panel (T069, `contracts/screen-layout.md` 3.1): the heading
    // 「データ」 and three sections that scroll together, clipped to the
    // inside of the panel. Every rect is logical and already scrolled.
    // -----------------------------------------------------------------------

    pub const LeftGeo = struct {
        panel: Rect,
        heading: Rect,
        /// The part that scrolls (below the heading).
        viewport: Rect,
        /// The column of the contents, unscrolled: `y` is the viewport top,
        /// `h` the whole height of the sections.
        content: Rect,
        offset: f32,
        /// Section headings; `null` without data.
        headers: ?[3]Rect,
        /// Section contents; `null` while closed or without data.
        bodies: [3]?Rect,
        /// The one sentence without data.
        no_data: ?Rect,
    };

    /// Left panel of `state` (`null` when it is closed).
    fn leftGeo(self: *const StudioOverlay, state: UiSnapshotState) ?LeftGeo {
        const shell = self.shellLayout(state);
        const panel = shell.left_panel orelse return null;
        const heading = Rect{ .x = panel.x, .y = panel.y, .w = panel.w, .h = left_heading_h };
        const viewport = Rect{ .x = panel.x, .y = panel.y + left_heading_h, .w = panel.w, .h = @max(0.0, panel.h - left_heading_h) };
        const col_x = panel.x + left_pad_x;
        const col_w = @max(1.0, panel.w - left_pad_x * 2.0);
        if (!state.has_dataset) {
            const n = wrapLineCount(left_no_data_text, 12, col_w);
            return .{
                .panel = panel,
                .heading = heading,
                .viewport = viewport,
                .content = .{ .x = col_x, .y = viewport.y, .w = col_w, .h = 0.0 },
                .offset = 0.0,
                .headers = null,
                .bodies = .{ null, null, null },
                .no_data = .{ .x = col_x, .y = viewport.y + 8.0, .w = col_w, .h = @as(f32, @floatFromInt(n)) * 18.0 },
            };
        }
        const heights = [3]f32{ dataBodyHeight(state), layerBodyHeight(state), varBodyHeight(state) };
        var total: f32 = 0.0;
        for (0..3) |i| {
            total += left_section_header_h;
            if (self.panel_scroll.left_sections[i]) total += heights[i];
        }
        const max_off = @max(0.0, total - viewport.h);
        const offset = std.math.clamp(self.panel_scroll.left_offset, 0.0, max_off);
        var headers: [3]Rect = undefined;
        var bodies: [3]?Rect = .{ null, null, null };
        var y = viewport.y - offset;
        for (0..3) |i| {
            headers[i] = .{ .x = col_x, .y = y, .w = col_w, .h = left_section_header_h };
            y += left_section_header_h;
            if (self.panel_scroll.left_sections[i]) {
                bodies[i] = .{ .x = col_x, .y = y, .w = col_w, .h = heights[i] };
                y += heights[i];
            }
        }
        return .{
            .panel = panel,
            .heading = heading,
            .viewport = viewport,
            .content = .{ .x = col_x, .y = viewport.y, .w = col_w, .h = total },
            .offset = offset,
            .headers = headers,
            .bodies = bodies,
            .no_data = null,
        };
    }

    /// Lines of the 「データ」 section: name, vertices, cells, and with two
    /// layers or more the active layer's step and time (005 `FR-008`).
    fn dataLineCount(state: UiSnapshotState) usize {
        var buf: [96]u8 = undefined;
        return if (activeLayerStepLine(&buf, state) != null) 4 else 3;
    }

    fn dataBodyHeight(state: UiSnapshotState) f32 {
        return left_body_pad_top + @as(f32, @floatFromInt(dataLineCount(state))) * data_line_h + left_body_pad_bottom;
    }

    fn dataLineRect(body: Rect, i: usize) Rect {
        return .{ .x = body.x, .y = body.y + left_body_pad_top + @as(f32, @floatFromInt(i)) * data_line_h, .w = body.w, .h = data_line_h };
    }

    /// Index of the active layer row, if any.
    fn activeLayerIndex(state: UiSnapshotState) ?usize {
        for (state.layers, 0..) |lv, i| {
            if (lv.active) return i;
        }
        return null;
    }

    fn layerCompareShown(state: UiSnapshotState) bool {
        return state.layers.len >= 2;
    }

    /// Top of the row list (below ［+ ファイル追加］［+ フォルダ追加］).
    fn layerListTop(body: Rect) f32 {
        return body.y + left_ctrl_h + left_gap;
    }

    /// Height of the rows and the active row's details.
    fn layerRowsHeight(state: UiSnapshotState) f32 {
        if (state.layers.len == 0) return left_ctrl_h;
        const details: f32 = if (activeLayerIndex(state) != null) layer_details_h else 0.0;
        return @as(f32, @floatFromInt(state.layers.len)) * left_ctrl_h + details;
    }

    fn layerBodyHeight(state: UiSnapshotState) f32 {
        const compare: f32 = if (layerCompareShown(state)) layer_compare_block_h else 0.0;
        return left_ctrl_h + left_gap + layerRowsHeight(state) + compare + left_body_pad_bottom;
    }

    fn layerAddRect(body: Rect, k: usize) Rect {
        const w = (body.w - left_gap) * 0.5;
        return .{ .x = body.x + @as(f32, @floatFromInt(k)) * (w + left_gap), .y = body.y, .w = w, .h = left_ctrl_h };
    }

    /// Row `i` (eye, name, ×); the rows below the active one sit below its details.
    fn layerRowRectAt(body: Rect, state: UiSnapshotState, i: usize) Rect {
        var y = layerListTop(body) + @as(f32, @floatFromInt(i)) * left_ctrl_h;
        if (activeLayerIndex(state)) |a| {
            if (i > a) y += layer_details_h;
        }
        return .{ .x = body.x, .y = y, .w = body.w, .h = left_ctrl_h };
    }

    /// Details below the active row: group `g` (0 表現, 1 配色, 2 識別色,
    /// 3 不透明度, 4 X のずらし), its small heading and its controls.
    fn layerDetailHeadRect(body: Rect, state: UiSnapshotState, g: usize) Rect {
        const a = activeLayerIndex(state).?;
        const top = layerRowRectAt(body, state, a).y + left_ctrl_h + left_gap;
        const y = top + @as(f32, @floatFromInt(g)) * (left_sub_h + left_ctrl_h + left_gap);
        return .{ .x = body.x, .y = y, .w = body.w, .h = left_sub_h };
    }

    fn layerDetailRect(body: Rect, state: UiSnapshotState, g: usize, k: usize) Rect {
        const head = layerDetailHeadRect(body, state, g);
        const row = Rect{ .x = body.x, .y = head.y + left_sub_h, .w = body.w, .h = left_ctrl_h };
        const spec: struct { n: usize, w: f32 } = switch (g) {
            0 => .{ .n = representation_modes.len, .w = 44.0 },
            1 => .{ .n = layer_color_modes.len, .w = 102.0 },
            2 => .{ .n = layer_manager.studio_tint_palette.len, .w = 24.0 },
            3 => .{ .n = layer_opacity_choices.len, .w = 46.0 },
            else => .{ .n = 2, .w = 60.0 },
        };
        return slotRect(row, spec.n, k, spec.w);
    }

    /// Comparison block: its small heading, then the rows `r` (0 layout pair,
    /// 1 color scale pair, 2 the table switch, 3..5 the three actions).
    fn layerCompareHeadRect(body: Rect, state: UiSnapshotState) Rect {
        const y = layerListTop(body) + layerRowsHeight(state) + left_gap;
        return .{ .x = body.x, .y = y, .w = body.w, .h = left_sub_h };
    }

    fn layerCompareRowRect(body: Rect, state: UiSnapshotState, r: usize) Rect {
        const head = layerCompareHeadRect(body, state);
        const y = head.y + left_sub_h + @as(f32, @floatFromInt(r)) * (left_ctrl_h + left_gap);
        // Rows 0..3 have a 「?」 after them (layout, color scale, table, common variable).
        const w = if (r <= 3) body.w - help_slot_w else body.w;
        return .{ .x = body.x, .y = y, .w = w, .h = left_ctrl_h };
    }

    /// Variables: 「スカラー」 rows (the parser default first), 「時間変数」 rows,
    /// and ［時間の候補を探す］. No cut: the panel scrolls (FR-004).
    fn varTimeRowCount(state: UiSnapshotState) usize {
        return @max(state.time_axis_choices.len, 1);
    }

    fn varScalarHeadRect(body: Rect) Rect {
        return .{ .x = body.x, .y = body.y, .w = body.w, .h = left_sub_h };
    }

    fn varScalarRowRect(body: Rect, i: usize) Rect {
        return .{ .x = body.x, .y = body.y + left_sub_h + @as(f32, @floatFromInt(i)) * panel_row_h, .w = body.w, .h = panel_row_h };
    }

    fn varTimeHeadRect(body: Rect, state: UiSnapshotState) Rect {
        const y = varScalarRowRect(body, 1 + state.scalar_choices.len).y + left_gap;
        return .{ .x = body.x, .y = y, .w = body.w, .h = left_sub_h };
    }

    fn varTimeRowRect(body: Rect, state: UiSnapshotState, i: usize) Rect {
        const head = varTimeHeadRect(body, state);
        return .{ .x = body.x, .y = head.y + left_sub_h + @as(f32, @floatFromInt(i)) * panel_row_h, .w = body.w, .h = panel_row_h };
    }

    fn varScanRectAt(body: Rect, state: UiSnapshotState) Rect {
        const y = varTimeRowRect(body, state, varTimeRowCount(state)).y + left_gap;
        return .{ .x = body.x, .y = y, .w = body.w - help_slot_w, .h = left_ctrl_h };
    }

    fn varBodyHeight(state: UiSnapshotState) f32 {
        const zero = Rect{ .x = 0.0, .y = 0.0, .w = 1.0, .h = 0.0 };
        return varScanRectAt(zero, state).y + left_ctrl_h + left_body_pad_bottom;
    }

    /// Calls `v.visit(id, rect)` for every part of the left panel, the most
    /// specific first (the eye before its row); stops at the first non-null.
    fn walkLeftParts(comptime R: type, geo: LeftGeo, state: UiSnapshotState, v: anytype) ?R {
        const headers = geo.headers orelse return null;
        for (headers, 0..) |h, i| {
            if (v.visit(WidgetId.at(.section_toggle, i), h)) |r| return r;
        }
        if (geo.bodies[1]) |body| {
            if (v.visit(.{ .kind = .layer_add_files }, layerAddRect(body, 0))) |r| return r;
            if (v.visit(.{ .kind = .layer_add_folder }, layerAddRect(body, 1))) |r| return r;
            for (state.layers, 0..) |_, i| {
                const row = layerRowRectAt(body, state, i);
                if (v.visit(WidgetId.at(.layer_eye, i), layerEyeRect(row))) |r| return r;
                if (v.visit(WidgetId.at(.layer_remove, i), layerRemoveRect(row))) |r| return r;
                if (v.visit(WidgetId.at(.layer_row, i), row)) |r| return r;
            }
            if (activeLayerIndex(state)) |a| {
                const kinds = [_]WidgetKind{ .layer_repr, .layer_color_mode, .layer_tint_swatch, .layer_opacity, .layer_offset_nudge };
                const counts = [_]usize{ representation_modes.len, layer_color_modes.len, layer_manager.studio_tint_palette.len, layer_opacity_choices.len, 2 };
                for (kinds, counts, 0..) |kind, n, g| {
                    for (0..n) |k| {
                        if (v.visit(WidgetId.at(kind, a * n + k), layerDetailRect(body, state, g, k))) |r| return r;
                    }
                }
            }
            if (layerCompareShown(state)) {
                for (0..2) |k| {
                    if (v.visit(WidgetId.at(.compare_layout, k), slotRect(layerCompareRowRect(body, state, 0), 2, k, slot_no_cap))) |r| return r;
                }
                for (0..2) |k| {
                    if (v.visit(WidgetId.at(.compare_color_scale, k), slotRect(layerCompareRowRect(body, state, 1), 2, k, slot_no_cap))) |r| return r;
                }
                if (v.visit(.{ .kind = .compare_hud_toggle }, layerCompareRowRect(body, state, 2))) |r| return r;
                if (v.visit(.{ .kind = .compare_common_scalar }, layerCompareRowRect(body, state, 3))) |r| return r;
                if (v.visit(.{ .kind = .compare_auto_space }, layerCompareRowRect(body, state, 4))) |r| return r;
                if (v.visit(.{ .kind = .compare_reset_offset }, layerCompareRowRect(body, state, 5))) |r| return r;
            }
        }
        if (geo.bodies[2]) |body| {
            for (0..1 + state.scalar_choices.len) |i| {
                if (v.visit(WidgetId.at(.scalar_row, i), varScalarRowRect(body, i))) |r| return r;
            }
            for (0..state.time_axis_choices.len) |i| {
                if (v.visit(WidgetId.at(.time_row, i), varTimeRowRect(body, state, i))) |r| return r;
            }
            if (v.visit(.{ .kind = .scan_btn }, varScanRectAt(body, state))) |r| return r;
        }
        return null;
    }

    /// The part of the left panel under `(x, y)`, or `null`.
    fn hitTestLeft(geo: LeftGeo, state: UiSnapshotState, x: f32, y: f32) ?WidgetId {
        if (!geo.panel.contains(x, y)) return null;
        if (!geo.viewport.contains(x, y)) return .{ .kind = .card };
        const V = struct {
            x: f32,
            y: f32,
            fn visit(s: *const @This(), id: WidgetId, r: Rect) ?WidgetId {
                return if (r.contains(s.x, s.y)) id else null;
            }
        };
        const v = V{ .x = x, .y = y };
        return walkLeftParts(WidgetId, geo, state, &v) orelse .{ .kind = .card };
    }

    /// Rect of the left panel part `id` (scrolled), or `null`.
    fn leftPartRect(geo: LeftGeo, state: UiSnapshotState, id: WidgetId) ?Rect {
        const V = struct {
            id: WidgetId,
            fn visit(s: *const @This(), got: WidgetId, r: Rect) ?Rect {
                return if (got.eql(s.id)) r else null;
            }
        };
        const v = V{ .id = id };
        return walkLeftParts(Rect, geo, state, &v);
    }

    /// Scrolls the left panel so that `r` (a rect of its contents, scrolled)
    /// is inside the part that scrolls.
    fn revealLeft(self: *StudioOverlay, geo: LeftGeo, r: Rect) void {
        self.panel_scroll.left_offset = panelOffsetRevealing(geo, r);
    }

    /// Test tool (T069): scrolls the panel that holds `control` until it is
    /// visible, and returns its rect then (`uiControlRect`).
    pub fn uiRevealControl(self: *StudioOverlay, state: UiSnapshotState, control: UiControl) ?Rect {
        const r = self.uiControlRect(state, control) orelse return null;
        if (self.leftGeo(state)) |geo| {
            if (geo.panel.contains(r.x + r.w * 0.5, geo.panel.y + 1.0)) self.revealLeft(geo, r);
        }
        if (self.rightGeo(state)) |geo| {
            if (geo.panel.contains(r.x + r.w * 0.5, geo.panel.y + 1.0)) self.revealRight(geo, r);
        }
        return self.uiControlRect(state, control);
    }

    /// Scrolls the left panel to `id` and returns its rect (tests).
    fn revealLeftPart(self: *StudioOverlay, state: UiSnapshotState, id: WidgetId) ?Rect {
        const geo = self.leftGeo(state) orelse return null;
        const r = leftPartRect(geo, state, id) orelse return null;
        self.revealLeft(geo, r);
        return leftPartRect(self.leftGeo(state).?, state, id);
    }

    /// Wheel over the left panel: scrolls its contents (`PanelScroll.left_offset`).
    fn scrollLeft(self: *StudioOverlay, geo: LeftGeo, delta_steps: f32) void {
        self.panel_scroll.left_offset = panelOffsetScrolled(geo, delta_steps) orelse return;
    }

    /// The left panel: background, heading, and the sections in a clip segment.
    fn emitLeftPanel(self: *StudioOverlay, layout: Layout, state: UiSnapshotState, geo: LeftGeo) !void {
        const t = self.tok;
        try self.emitRoundedRect(geo.panel, 0.0, t.surface_card);
        try self.emitThinRect(.{ .x = geo.panel.x + geo.panel.w - 1.0, .y = geo.panel.y, .w = 1.0, .h = geo.panel.h }, t.border_hairline);
        try self.emitTextVCenteredLeft(geo.heading, left_pad_x, "データ", 14, t.text_primary, false);

        if (geo.no_data) |note| {
            var lines: [6][]const u8 = undefined;
            const n = wrapByEstimate(left_no_data_text, 12, note.w, &lines);
            for (lines[0..n], 0..) |line, i| {
                const r = Rect{ .x = note.x, .y = note.y + @as(f32, @floatFromInt(i)) * 18.0, .w = note.w, .h = 18.0 };
                try self.emitTextVCenteredLeft(r, 0.0, line, 12, t.text_secondary, false);
            }
            return;
        }

        try self.beginClip(shell_layout.rectPx(layout.shell, geo.viewport, state.ui_scale));
        var title_buf: [32]u8 = undefined;
        const layers_title = std.fmt.bufPrint(&title_buf, "レイヤー ({d})", .{state.layers.len}) catch "レイヤー";
        const titles = [3][]const u8{ "データ", layers_title, "変数" };
        for (geo.headers.?, 0..) |h, i| {
            try self.emitControl(h, WidgetId.at(.section_toggle, i), .row, .{}, "", null, 13);
            const icon: vector_icons.Icon = if (self.panel_scroll.left_sections[i]) .disclosure_open else .disclosure_closed;
            try self.emitIconAA(icon, h.x + 8.0, h.y + h.h * 0.5, 12.0, t.text_secondary);
            try self.emitTextVCenteredLeft(.{ .x = h.x + 20.0, .y = h.y, .w = h.w - 20.0, .h = h.h }, 0.0, titles[i], 13, t.text_primary, false);
        }
        if (geo.bodies[0]) |body| try self.emitDataSection(body, state);
        if (geo.bodies[1]) |body| try self.emitLayerSection(body, state);
        if (geo.bodies[2]) |body| try self.emitVariablesSection(body, state);
        for (help_left_topics) |topic| {
            if (self.helpRect(layout, state, topic)) |r| try self.emitHelpMark(r, topic);
        }
        try self.endClip();
    }

    fn emitDataSection(self: *StudioOverlay, body: Rect, state: UiSnapshotState) !void {
        const t = self.tok;
        var trunc_buf: [160]u8 = undefined;
        const raw_label = if (state.dataset_label.len > 0) state.dataset_label else "データセット";
        const label = try truncateRightUtf8(self, raw_label, body.w, 14, false, &trunc_buf);
        try self.emitTextVCenteredLeft(dataLineRect(body, 0), 0.0, label, 14, t.text_primary, false);
        var v_buf: [48]u8 = undefined;
        var cell_buf: [48]u8 = undefined;
        const v_str = std.fmt.bufPrint(&v_buf, "頂点: {d}", .{state.vertex_count}) catch "頂点: 0";
        const cell_str = std.fmt.bufPrint(&cell_buf, "セル: {d}", .{state.cell_count}) catch "セル: 0";
        try self.emitTextVCenteredLeft(dataLineRect(body, 1), 0.0, v_str, 12, t.text_secondary, true);
        try self.emitTextVCenteredLeft(dataLineRect(body, 2), 0.0, cell_str, 12, t.text_secondary, true);
        var step_buf: [96]u8 = undefined;
        if (activeLayerStepLine(&step_buf, state)) |line| {
            var step_trunc: [96]u8 = undefined;
            const shown = try truncateRightUtf8(self, line, body.w, 12, true, &step_trunc);
            try self.emitTextVCenteredLeft(dataLineRect(body, 3), 0.0, shown, 12, t.text_secondary, true);
        }
    }

    fn emitLeftSub(self: *StudioOverlay, r: Rect, text: []const u8) !void {
        try self.emitTextVCenteredLeft(r, 0.0, text, 12, self.tok.text_secondary, false);
    }

    fn emitLayerSection(self: *StudioOverlay, body: Rect, state: UiSnapshotState) !void {
        const t = self.tok;
        try self.emitControl(layerAddRect(body, 0), .{ .kind = .layer_add_files }, .control, .{}, "+ ファイル追加", null, 12);
        try self.emitControl(layerAddRect(body, 1), .{ .kind = .layer_add_folder }, .control, .{}, "+ フォルダ追加", null, 12);
        if (state.layers.len == 0) {
            const r = Rect{ .x = body.x, .y = layerListTop(body), .w = body.w, .h = left_ctrl_h };
            try self.emitTextCentered(r, "レイヤーがありません", 13, t.text_secondary, false);
        }
        for (state.layers, 0..) |lv, i| {
            const rr = layerRowRectAt(body, state, i);
            const row_id = WidgetId.at(.layer_row, i);
            // The row's own part is between the eye and ［×］ (they are parts of their own).
            const eye_r = layerEyeRect(rr);
            const rm_r = layerRemoveRect(rr);
            try self.recordPart(.{ .x = eye_r.x + eye_r.w, .y = rr.y, .w = @max(1.0, rm_r.x - eye_r.x - eye_r.w), .h = rr.h }, row_id, false);
            const style = design_tokens.widgetStyleFlags(t, .row, self.widgetFlags(row_id, .{ .active = lv.active }));
            const fill = if (lv.active) t.accent_container else style.container;
            try self.emitRoundedRect(rr, t.radius_sm, fill);
            try self.emitHairline(rr, t.radius_sm, style.border);
            const eye_icon: vector_icons.Icon = if (lv.visible) .eye else .eye_off;
            try self.emitControl(layerEyeRect(rr), WidgetId.at(.layer_eye, i), .icon_button, .{}, "", eye_icon, 12);
            var name_buf: [160]u8 = undefined;
            const name_r = layerNameRect(rr);
            const name_shown = try truncateRightUtf8(self, lv.name, name_r.w, 13, false, &name_buf);
            try self.emitTextVCenteredLeft(name_r, 0.0, name_shown, 13, if (lv.visible) t.text_primary else t.text_disabled, false);
            try self.emitControl(layerRemoveRect(rr), WidgetId.at(.layer_remove, i), .icon_button, .{}, "", .close, 12);
        }
        if (activeLayerIndex(state)) |a| try self.emitLayerDetails(body, state, a);
        if (layerCompareShown(state)) try self.emitLayerCompare(body, state);
    }

    fn emitLayerDetails(self: *StudioOverlay, body: Rect, state: UiSnapshotState, a: usize) !void {
        const t = self.tok;
        const lv = state.layers[a];
        const heads = [_][]const u8{ "表現", "配色", "識別色", "不透明度", "X のずらし" };
        for (heads, 0..) |h, g| try self.emitLeftSub(layerDetailHeadRect(body, state, g), h);
        for (representation_modes, 0..) |mode, k| {
            try self.emitPillButton(layerDetailRect(body, state, 0, k), WidgetId.at(.layer_repr, a * representation_modes.len + k), representation_labels[k], lv.representation == mode, 11);
        }
        for (layer_color_mode_labels, 0..) |lbl, k| {
            try self.emitPillButton(layerDetailRect(body, state, 1, k), WidgetId.at(.layer_color_mode, a * layer_color_modes.len + k), lbl, lv.color_mode == layer_color_modes[k], 11);
        }
        const tint_sel = layerTintChoiceIndex(lv.tint_rgb);
        for (layer_manager.studio_tint_palette, 0..) |pal, k| {
            const sw_r = layerDetailRect(body, state, 2, k);
            const sw_id = WidgetId.at(.layer_tint_swatch, a * layer_manager.studio_tint_palette.len + k);
            try self.recordPart(sw_r, sw_id, false);
            if (tint_sel != null and tint_sel.? == k) {
                try self.emitRoundedRect(grow(sw_r, 2.0, 2.0), t.radius_sm + 2.0, t.text_primary);
            }
            try self.emitRoundedRect(sw_r, t.radius_sm, .{ pal[0], pal[1], pal[2], 1.0 });
            try self.emitHairline(sw_r, t.radius_sm, if (self.hover_id.eql(sw_id)) t.text_primary else t.border_strong);
        }
        const op_sel = layerOpacityChoiceIndex(lv.opacity);
        for (layer_opacity_labels, 0..) |lbl, k| {
            try self.emitPillButton(layerDetailRect(body, state, 3, k), WidgetId.at(.layer_opacity, a * layer_opacity_choices.len + k), lbl, op_sel != null and op_sel.? == k, 11);
        }
        if (op_sel == null) {
            // The current opacity, when it is none of the choices, after the heading.
            var op_buf: [24]u8 = undefined;
            const op_pct: u32 = @intFromFloat(@round(std.math.clamp(lv.opacity, 0.05, 1.0) * 100.0));
            const op_str = std.fmt.bufPrint(&op_buf, "（今 {d}%）", .{op_pct}) catch "";
            const head = layerDetailHeadRect(body, state, 3);
            try self.emitTextVCenteredLeft(.{ .x = head.x + 60.0, .y = head.y, .w = @max(1.0, head.w - 60.0), .h = head.h }, 0.0, op_str, 11, t.text_secondary, false);
        }
        const nudge_labels = [_][]const u8{ "-X", "+X" };
        for (nudge_labels, 0..) |nl, k| {
            try self.emitPillButton(layerDetailRect(body, state, 4, k), WidgetId.at(.layer_offset_nudge, a * 2 + k), nl, @abs(lv.offset[0]) > 1e-4, 11);
        }
    }

    fn emitLayerCompare(self: *StudioOverlay, body: Rect, state: UiSnapshotState) !void {
        try self.emitLeftSub(layerCompareHeadRect(body, state), "比較");
        const lay_labels = [_][]const u8{ "重ね合わせ", "並べて比較" };
        const lay_modes = [_]layer_manager.ComparisonLayoutMode{ .overlay, .side_by_side };
        for (lay_labels, 0..) |lbl, k| {
            try self.emitPillButton(slotRect(layerCompareRowRect(body, state, 0), 2, k, slot_no_cap), WidgetId.at(.compare_layout, k), lbl, state.comparison.layout == lay_modes[k], 11);
        }
        const scale_labels = [_][]const u8{ "共通", "レイヤーごと" };
        const scale_modes = [_]layer_manager.ColorScaleMode{ .global_unified, .per_layer };
        for (scale_labels, 0..) |lbl, k| {
            try self.emitPillButton(slotRect(layerCompareRowRect(body, state, 1), 2, k, slot_no_cap), WidgetId.at(.compare_color_scale, k), lbl, state.comparison.color_scale == scale_modes[k], 11);
        }
        try self.emitPillButton(layerCompareRowRect(body, state, 2), .{ .kind = .compare_hud_toggle }, "比較表", state.comparison.show_compare_hud, 11);
        try self.emitControl(layerCompareRowRect(body, state, 3), .{ .kind = .compare_common_scalar }, .control, .{}, "共通の変数を当てる", null, 12);
        try self.emitControl(layerCompareRowRect(body, state, 4), .{ .kind = .compare_auto_space }, .control, .{}, "X 方向に並べる", null, 12);
        try self.emitControl(layerCompareRowRect(body, state, 5), .{ .kind = .compare_reset_offset }, .control, .{}, "ずらしを元に戻す", null, 12);
    }

    fn emitVariablesSection(self: *StudioOverlay, body: Rect, state: UiSnapshotState) !void {
        const t = self.tok;
        try self.emitLeftSub(varScalarHeadRect(body), "スカラー");
        for (0..1 + state.scalar_choices.len) |i| {
            const field_idx: ?usize = if (i == 0) null else i - 1;
            var label_buf: [160]u8 = undefined;
            const label = scalarChoiceLabel(&label_buf, state, field_idx);
            const row_r = varScalarRowRect(body, i);
            try self.recordPart(row_r, WidgetId.at(.scalar_row, i), false);
            try self.emitListRow(row_r, WidgetId.at(.scalar_row, i), i, label, optionalIndexEql(state.active_scalar_idx, field_idx));
        }
        var tl_buf: [160]u8 = undefined;
        const tl_label = std.fmt.bufPrint(&tl_buf, "時間変数: {s}", .{activeTimeAxisName(state)}) catch "時間変数";
        var tl_trunc: [160]u8 = undefined;
        const tl_shown = try truncateRightUtf8(self, tl_label, body.w - help_slot_w, 12, false, &tl_trunc);
        try self.emitLeftSub(varTimeHeadRect(body, state), tl_shown);
        if (state.time_axis_choices.len == 0) {
            try self.emitTextVCenteredLeft(varTimeRowRect(body, state, 0), 10.0, "連番（sequence_index）", 12, t.text_secondary, false);
        }
        for (state.time_axis_choices, 0..) |choice, i| {
            var label_buf: [160]u8 = undefined;
            const label = timeChoiceLabel(&label_buf, choice);
            const row_r = varTimeRowRect(body, state, i);
            try self.recordPart(row_r, WidgetId.at(.time_row, i), false);
            try self.emitListRow(row_r, WidgetId.at(.time_row, i), i, label, i == state.active_time_axis);
        }
        const scan_label = if (state.time_sources_scanned) "時間の候補を探し直す" else "時間の候補を探す";
        try self.emitControl(varScanRectAt(body, state), .{ .kind = .scan_btn }, .control, .{}, scan_label, null, 12);
    }

    // -----------------------------------------------------------------------
    // Right panel (T070, `contracts/screen-layout.md` 3.2): the heading
    // 「表示・解析設定」 and four sections that scroll together, over the right
    // end of the 3D view with the card shadow. Without data every control is
    // Disabled (UI-004).
    // -----------------------------------------------------------------------

    pub const RightGeo = struct {
        panel: Rect,
        heading: Rect,
        viewport: Rect,
        /// The column of the contents, unscrolled (`y` the viewport top, `h` all sections).
        content: Rect,
        offset: f32,
        /// Sections (heading and contents), scrolled: 表示モード, 点と線, 断面, カラーマップ.
        sections: [4]Rect,
    };

    const right_section_h = [4]f32{
        // 表示モード: heading, the 4 choices.
        left_section_header_h + left_ctrl_h + left_body_pad_bottom,
        // 点と線: two rows of a label and a slider.
        left_section_header_h + 2.0 * (left_sub_h + panel_slider_h) + left_gap + left_body_pad_bottom,
        // 断面: heading with the switch, the 3 axes, the value and the slider.
        left_section_header_h + left_ctrl_h + left_gap + left_sub_h + panel_slider_h + left_body_pad_bottom,
        // カラーマップ: the scalar name, the bar, min and max.
        left_section_header_h + data_line_h + 4.0 + colormap_bar_h + 2.0 + data_line_h + left_body_pad_bottom,
    };
    const colormap_bar_h: f32 = 12.0;
    /// Room for 「0%」 / 「100%」 beside the slice slider.
    const slice_end_label_w: f32 = 34.0;

    fn rightGeo(self: *const StudioOverlay, state: UiSnapshotState) ?RightGeo {
        const shell = self.shellLayout(state);
        const panel = shell.right_panel orelse return null;
        const heading = Rect{ .x = panel.x, .y = panel.y, .w = panel.w, .h = left_heading_h };
        const viewport = Rect{ .x = panel.x, .y = panel.y + left_heading_h, .w = panel.w, .h = @max(0.0, panel.h - left_heading_h) };
        const col_x = panel.x + left_pad_x;
        const col_w = @max(1.0, panel.w - left_pad_x * 2.0);
        var total: f32 = 0.0;
        for (right_section_h) |h| total += h;
        const offset = std.math.clamp(self.panel_scroll.right_offset, 0.0, @max(0.0, total - viewport.h));
        var sections: [4]Rect = undefined;
        var y = viewport.y - offset;
        for (right_section_h, 0..) |h, i| {
            sections[i] = .{ .x = col_x, .y = y, .w = col_w, .h = h };
            y += h;
        }
        return .{
            .panel = panel,
            .heading = heading,
            .viewport = viewport,
            .content = .{ .x = col_x, .y = viewport.y, .w = col_w, .h = total },
            .offset = offset,
            .sections = sections,
        };
    }

    fn rightHeadRect(sec: Rect) Rect {
        return .{ .x = sec.x, .y = sec.y, .w = sec.w, .h = left_section_header_h };
    }

    fn rightReprRect(geo: RightGeo, k: usize) Rect {
        const sec = geo.sections[0];
        return slotRect(.{ .x = sec.x, .y = sec.y + left_section_header_h, .w = sec.w, .h = left_ctrl_h }, representation_modes.len, k, slot_no_cap);
    }

    /// Label row `k` (0 点の大きさ, 1 線幅) of 「点と線」.
    fn rightSliderLabelRect(geo: RightGeo, k: usize) Rect {
        const sec = geo.sections[1];
        const y = sec.y + left_section_header_h + @as(f32, @floatFromInt(k)) * (left_sub_h + panel_slider_h + left_gap);
        return .{ .x = sec.x, .y = y, .w = sec.w, .h = left_sub_h };
    }

    fn rightSliderRect(geo: RightGeo, k: usize) Rect {
        const l = rightSliderLabelRect(geo, k);
        return .{ .x = l.x + 8.0, .y = l.y + left_sub_h, .w = @max(1.0, l.w - 16.0), .h = panel_slider_h };
    }

    fn rightSliceToggleRect(geo: RightGeo) Rect {
        const h = rightHeadRect(geo.sections[2]);
        const w: f32 = 40.0;
        const th: f32 = 22.0;
        return .{ .x = h.x + h.w - w, .y = h.y + (h.h - th) * 0.5, .w = w, .h = th };
    }

    fn rightSliceAxisRect(geo: RightGeo, k: usize) Rect {
        const sec = geo.sections[2];
        return slotRect(.{ .x = sec.x, .y = sec.y + left_section_header_h, .w = sec.w, .h = left_ctrl_h }, 3, k, 64.0);
    }

    fn rightSliceValueRect(geo: RightGeo) Rect {
        const sec = geo.sections[2];
        return .{ .x = sec.x, .y = sec.y + left_section_header_h + left_ctrl_h + left_gap, .w = sec.w, .h = left_sub_h };
    }

    /// Box of the slice position slider (between 「0%」 and 「100%」).
    fn rightSliceTrackRect(geo: RightGeo) Rect {
        const v = rightSliceValueRect(geo);
        return .{ .x = v.x + slice_end_label_w, .y = v.y + left_sub_h, .w = @max(1.0, v.w - slice_end_label_w * 2.0), .h = panel_slider_h };
    }

    fn rightColormapNameRect(geo: RightGeo) Rect {
        const sec = geo.sections[3];
        return .{ .x = sec.x, .y = sec.y + left_section_header_h, .w = sec.w, .h = data_line_h };
    }

    fn rightColormapBarRect(geo: RightGeo) Rect {
        const n = rightColormapNameRect(geo);
        return .{ .x = n.x, .y = n.y + data_line_h + 4.0, .w = n.w, .h = colormap_bar_h };
    }

    fn rightColormapRangeRect(geo: RightGeo) Rect {
        const b = rightColormapBarRect(geo);
        return .{ .x = b.x, .y = b.y + colormap_bar_h + 2.0, .w = b.w, .h = data_line_h };
    }

    /// The slice axes and position take input only with the slice on.
    fn sliceControlsEnabled(state: UiSnapshotState) bool {
        return state.has_dataset and state.slice_enabled;
    }

    /// Calls `v.visit(id, rect, disabled)` for every control of the right panel.
    fn walkRightParts(comptime R: type, geo: RightGeo, state: UiSnapshotState, v: anytype) ?R {
        const off = !state.has_dataset;
        for (0..representation_modes.len) |k| {
            if (v.visit(WidgetId.at(.repr, k), rightReprRect(geo, k), off)) |r| return r;
        }
        if (v.visit(.{ .kind = .point_slider }, rightSliderRect(geo, 0), off)) |r| return r;
        if (v.visit(.{ .kind = .line_slider }, rightSliderRect(geo, 1), off or !state.wide_lines_supported)) |r| return r;
        if (v.visit(.{ .kind = .slice_toggle }, rightSliceToggleRect(geo), off)) |r| return r;
        for (0..3) |k| {
            if (v.visit(WidgetId.at(.slice_axis, k), rightSliceAxisRect(geo, k), !sliceControlsEnabled(state))) |r| return r;
        }
        if (v.visit(.{ .kind = .slice_track }, rightSliceTrackRect(geo), !sliceControlsEnabled(state))) |r| return r;
        return null;
    }

    fn hitTestRight(geo: RightGeo, state: UiSnapshotState, x: f32, y: f32) ?WidgetId {
        if (!geo.panel.contains(x, y)) return null;
        if (!geo.viewport.contains(x, y)) return .{ .kind = .card };
        const V = struct {
            x: f32,
            y: f32,
            fn visit(s: *const @This(), id: WidgetId, r: Rect, disabled: bool) ?WidgetId {
                // Sliders take the press a little around the track.
                const area = if (id.kind == .point_slider or id.kind == .line_slider or id.kind == .slice_track) grow(r, 8.0, 2.0) else r;
                if (!area.contains(s.x, s.y)) return null;
                // Disabled: consumed, no action (the panel's background).
                return if (disabled and id.kind != .line_slider) .{ .kind = .card } else id;
            }
        };
        const v = V{ .x = x, .y = y };
        return walkRightParts(WidgetId, geo, state, &v) orelse .{ .kind = .card };
    }

    fn rightPartRect(geo: RightGeo, state: UiSnapshotState, id: WidgetId) ?Rect {
        const V = struct {
            id: WidgetId,
            fn visit(s: *const @This(), got: WidgetId, r: Rect, disabled: bool) ?Rect {
                _ = disabled;
                return if (got.eql(s.id)) r else null;
            }
        };
        const v = V{ .id = id };
        return walkRightParts(Rect, geo, state, &v);
    }

    fn revealRight(self: *StudioOverlay, geo: RightGeo, r: Rect) void {
        self.panel_scroll.right_offset = panelOffsetRevealing(geo, r);
    }

    /// Scrolls the right panel to `id` and returns its rect (tests).
    fn revealRightPart(self: *StudioOverlay, state: UiSnapshotState, id: WidgetId) ?Rect {
        const geo = self.rightGeo(state) orelse return null;
        const r = rightPartRect(geo, state, id) orelse return null;
        self.revealRight(geo, r);
        return rightPartRect(self.rightGeo(state).?, state, id);
    }

    fn scrollRight(self: *StudioOverlay, geo: RightGeo, delta_steps: f32) void {
        self.panel_scroll.right_offset = panelOffsetScrolled(geo, delta_steps) orelse return;
    }

    /// Scroll offset of a side panel (`LeftGeo` or `RightGeo`) that brings `r`
    /// (a rect of its contents, scrolled) inside `geo.viewport`.
    fn panelOffsetRevealing(geo: anytype, r: Rect) f32 {
        var off = geo.offset;
        if (r.y < geo.viewport.y) off -= geo.viewport.y - r.y;
        if (r.y + r.h > geo.viewport.y + geo.viewport.h) off += r.y + r.h - (geo.viewport.y + geo.viewport.h);
        return std.math.clamp(off, 0.0, @max(0.0, geo.content.h - geo.viewport.h));
    }

    /// Scroll offset of a side panel after `delta_steps` wheel steps, or `null`
    /// (offset unchanged) for a zero or non-finite `delta_steps`.
    fn panelOffsetScrolled(geo: anytype, delta_steps: f32) ?f32 {
        if (!std.math.isFinite(delta_steps) or delta_steps == 0.0) return null;
        const max_off = @max(0.0, geo.content.h - geo.viewport.h);
        return std.math.clamp(geo.offset - delta_steps * panel_scroll_step, 0.0, max_off);
    }

    fn emitRightPanel(self: *StudioOverlay, layout: Layout, state: UiSnapshotState, geo: RightGeo) !void {
        const t = self.tok;
        const disp = state.display;
        const off = !state.has_dataset;
        // Over the 3D view: the card shadow (UI-005), the fill and the hairline border.
        try self.emitShadow(geo.panel, 0.0, t.shadow_card);
        try self.emitRoundedRect(geo.panel, 0.0, t.surface_card);
        try self.emitThinRect(.{ .x = geo.panel.x, .y = geo.panel.y, .w = 1.0, .h = geo.panel.h }, t.border_hairline);
        try self.emitTextVCenteredLeft(geo.heading, left_pad_x, "表示・解析設定", 14, t.text_primary, false);

        try self.beginClip(shell_layout.rectPx(layout.shell, geo.viewport, state.ui_scale));
        const titles = [4][]const u8{ "表示モード", "点と線", "断面", "カラーマップ" };
        for (geo.sections, 0..) |sec, i| {
            try self.emitTextVCenteredLeft(rightHeadRect(sec), 0.0, titles[i], 13, t.text_primary, false);
        }

        // 表示モード
        for (representation_modes, 0..) |mode, k| {
            try self.emitControl(rightReprRect(geo, k), WidgetId.at(.repr, k), .control, .{ .active = !off and disp.representation == mode, .disabled = off }, representation_labels[k], null, 12);
        }

        // 点と線
        var p_buf: [32]u8 = undefined;
        const p_val = std.fmt.bufPrint(&p_buf, "{d:.0} px", .{disp.point_size_px}) catch "";
        try self.emitRightSliderLabel(withoutHelpSlot(rightSliderLabelRect(geo, 0)), "点の大きさ", p_val, off);
        try self.emitSlider(rightSliderRect(geo, 0), .{ .kind = .point_slider }, pointSizeFraction(disp.point_size_px), off);
        var l_buf: [32]u8 = undefined;
        const l_val = if (state.wide_lines_supported)
            std.fmt.bufPrint(&l_buf, "{d:.1} px", .{disp.line_width_px}) catch ""
        else
            "1 px 固定";
        try self.emitRightSliderLabel(withoutHelpSlot(rightSliderLabelRect(geo, 1)), "線幅", l_val, off);
        try self.emitSlider(rightSliderRect(geo, 1), .{ .kind = .line_slider }, lineWidthFraction(disp.line_width_px), off or !state.wide_lines_supported);

        // 断面
        try self.emitSwitch(rightSliceToggleRect(geo), .{ .kind = .slice_toggle }, state.has_dataset and state.slice_enabled, off);
        const slice_on = sliceControlsEnabled(state);
        const axis_labels = [_][]const u8{ "X軸", "Y軸", "Z軸" };
        const axes = [_]plane_slice.Axis{ .x, .y, .z };
        for (axes, 0..) |ax, k| {
            try self.emitControl(rightSliceAxisRect(geo, k), WidgetId.at(.slice_axis, k), .control, .{ .active = slice_on and state.slice_axis == ax, .disabled = !slice_on }, axis_labels[k], null, 12);
        }
        const track = rightSliceTrackRect(geo);
        const pos_t = if (std.math.isFinite(state.slice_pos)) std.math.clamp(state.slice_pos, 0.0, 1.0) else 0.5;
        try self.emitSlider(track, .{ .kind = .slice_track }, pos_t, !slice_on);
        const end_color = if (slice_on) t.text_secondary else t.text_disabled;
        try self.emitTextVCenteredLeft(.{ .x = track.x - slice_end_label_w, .y = track.y, .w = slice_end_label_w, .h = track.h }, 0.0, "0%", 11, end_color, true);
        try self.emitTextVCenteredLeft(.{ .x = track.x + track.w + 6.0, .y = track.y, .w = slice_end_label_w - 6.0, .h = track.h }, 0.0, "100%", 11, end_color, true);
        // The current value above the thumb.
        var pct_buf: [16]u8 = undefined;
        const pct: u32 = @intFromFloat(@round(pos_t * 100.0));
        const pct_str = std.fmt.bufPrint(&pct_buf, "{d}%", .{pct}) catch "";
        const vbox = rightSliceValueRect(geo);
        const thumb_x = track.x + track.w * pos_t;
        const label_w: f32 = 40.0;
        const lx = std.math.clamp(thumb_x - label_w * 0.5, vbox.x, vbox.x + vbox.w - label_w);
        try self.emitTextCentered(.{ .x = lx, .y = vbox.y, .w = label_w, .h = vbox.h }, pct_str, 11, end_color, true);

        // カラーマップ
        var name_buf: [160]u8 = undefined;
        var name_trunc: [160]u8 = undefined;
        const name_r = rightColormapNameRect(geo);
        const scalar_name = if (off) "—" else scalarChoiceLabel(&name_buf, state, state.active_scalar_idx);
        const shown_name = try truncateRightUtf8(self, scalar_name, name_r.w, 12, false, &name_trunc);
        try self.emitTextVCenteredLeft(name_r, 0.0, shown_name, 12, if (off) t.text_disabled else t.accent_primary, false);
        if (!off) {
            const bar = rightColormapBarRect(geo);
            try self.emitColorbarHorizontal(bar);
            var s_min = if (std.math.isFinite(state.scalar_min)) state.scalar_min else 0.0;
            var s_max = if (std.math.isFinite(state.scalar_max)) state.scalar_max else 1.0;
            if (s_max < s_min) std.mem.swap(f32, &s_min, &s_max);
            var min_buf: [32]u8 = undefined;
            var max_buf: [32]u8 = undefined;
            const range = rightColormapRangeRect(geo);
            try self.emitTextVCenteredLeft(range, 0.0, formatScalarTick(&min_buf, s_min), 11, t.text_secondary, true);
            const max_str = formatScalarTick(&max_buf, s_max);
            const max_w = (try self.measureText(max_str, 11, true)).width;
            try self.emitTextVCenteredLeft(.{ .x = range.x + range.w - max_w, .y = range.y, .w = max_w, .h = range.h }, 0.0, max_str, 11, t.text_secondary, true);
        }
        // Without data the 「?」 are Disabled too, like every part of the panel (`contracts/screen-layout.md` 3.2).
        for (help_right_topics) |topic| {
            if (self.helpRect(layout, state, topic)) |r| try self.emitHelpMarkFlags(r, topic, off);
        }
        try self.endClip();
    }

    fn emitRightSliderLabel(self: *StudioOverlay, r: Rect, label: []const u8, value: []const u8, disabled: bool) !void {
        const t = self.tok;
        const color = if (disabled) t.text_disabled else t.text_secondary;
        try self.emitTextVCenteredLeft(r, 0.0, label, 12, color, false);
        const w = (try self.measureText(value, 12, true)).width;
        try self.emitTextVCenteredLeft(.{ .x = r.x + r.w - w, .y = r.y, .w = w, .h = r.h }, 0.0, value, 12, color, true);
    }

    /// Horizontal viridis bar, minimum at the left: thin slices of the
    /// colorbar mode (2), each at one point of the gradient.
    fn emitColorbarHorizontal(self: *StudioOverlay, r: Rect) !void {
        if (r.w <= 0.0 or r.h <= 0.0) return;
        const n: usize = @max(1, @as(usize, @intFromFloat(@ceil(r.w / 2.0))));
        const nf: f32 = @floatFromInt(n);
        // A large half extent keeps every slice fully covered (no SDF edge).
        const params = [4]f32{ 1000.0, 1000.0, 0.0, 2.0 };
        for (0..n) |i| {
            const fi: f32 = @floatFromInt(i);
            const x0 = r.x + r.w * fi / nf;
            const x1 = r.x + r.w * (fi + 1.0) / nf;
            // The shader colors by 1 - uv.y: the left end is the minimum.
            const v = 1.0 - (fi + 0.5) / nf;
            try self.emitQuad(x0, r.y, x1, r.y + r.h, .{ 0.5, v }, .{ 0.5, v }, .{ 1.0, 1.0, 1.0, 1.0 }, params);
        }
        try self.emitHairline(r, 0.0, self.tok.border_hairline);
    }

    /// On / off switch: a pill with the knob at the right while on.
    fn emitSwitch(self: *StudioOverlay, r: Rect, id: WidgetId, on: bool, disabled: bool) !void {
        try self.recordPart(r, id, disabled);
        const t = self.tok;
        const flags = self.widgetFlags(id, .{ .active = on, .disabled = disabled });
        const opacity: f32 = if (disabled) t.disabled_opacity else 1.0;
        const fill = if (on) t.accent_primary else t.surface_control;
        try self.emitRoundedRect(r, r.h * 0.5, design_tokens.withOpacity(fill, opacity));
        const border = if (flags.hovered or flags.pressed) t.accent_primary else t.border_strong;
        try self.emitHairline(r, r.h * 0.5, design_tokens.withOpacity(border, opacity));
        const d = r.h - 6.0;
        const kx = if (on) r.x + r.w - 3.0 - d else r.x + 3.0;
        try self.emitRoundedRect(.{ .x = kx, .y = r.y + 3.0, .w = d, .h = d }, d * 0.5, design_tokens.withOpacity(t.control_thumb, opacity));
    }

    /// Regions of the screen of `state` (`contracts/screen-layout.md` 1・2):
    /// the one place that builds `ShellInput`, from `state` and `shell_view`.
    /// The host takes `sceneRectPx` / `sceneVisibleRectPx` of this (plan.md:153).
    pub fn shellLayout(self: *const StudioOverlay, state: UiSnapshotState) shell_layout.ShellLayout {
        return shellFor(self.shell_view, state);
    }

    /// Physical size of the 3D view of `state` (`sceneRectPx`): what
    /// 「3D 表示の大きさ」 shows and what 「その他」 starts from.
    fn exportScenePx(self: *const StudioOverlay, state: UiSnapshotState) [2]u32 {
        const r = shell_layout.sceneRectPx(self.shellLayout(state), stateScale(state));
        return .{ r.w, r.h };
    }

    /// Text of the size choice `choice` in the modal of `state`:
    /// 「3D 表示の大きさ（W × H）」 from this overlay's 3D view, a preset, or 「その他」.
    pub fn exportSizeChoiceText(self: *const StudioOverlay, buf: []u8, choice: ExportSizeChoice, state: UiSnapshotState) []const u8 {
        const scene = self.exportScenePx(state);
        return exportSizeLabelFor(buf, choice, scene[0], scene[1]);
    }

    fn shellFor(view: ShellView, state: UiSnapshotState) shell_layout.ShellLayout {
        return shell_layout.computeShell(.{
            .width_px = state.width,
            .height_px = state.height,
            .ui_scale = state.ui_scale,
            .left_open = view.left_open,
            .right_open = view.right_open,
            .timeline_shown = timelineShown(state),
        });
    }

    /// Test tool (T058): logical rect of the part that does `control` on the
    /// screen of `state`, or `null` when no part does it. Press its center.
    pub fn uiControlRect(self: *const StudioOverlay, state: UiSnapshotState, control: UiControl) ?Rect {
        const layout = self.computeLayout(state);
        switch (control) {
            .menu => |m| return menuNameRect(layout, @intFromEnum(m)),
            .command => |cmd| if (self.menu_state.open) |open| {
                for (menu_model.items(open), 0..) |item, i| {
                    if (item.command == cmd) return menuItemRect(menuDropdownRect(layout, open), i);
                }
            },
            .compare => |op| {
                const geo = self.leftGeo(state) orelse return null;
                const id: WidgetId = switch (op) {
                    .overlay => WidgetId.at(.compare_layout, 0),
                    .side_by_side => WidgetId.at(.compare_layout, 1),
                    .common_scale => WidgetId.at(.compare_color_scale, 0),
                    .per_layer_scale => WidgetId.at(.compare_color_scale, 1),
                    .hud => .{ .kind = .compare_hud_toggle },
                    .common_scalar => .{ .kind = .compare_common_scalar },
                    .auto_space => .{ .kind = .compare_auto_space },
                    .reset_offsets => .{ .kind = .compare_reset_offset },
                };
                return leftPartRect(geo, state, id);
            },
            .section => |sec| {
                const geo = self.leftGeo(state) orelse return null;
                const headers = geo.headers orelse return null;
                return headers[@intFromEnum(sec)];
            },
            .status_shortcuts => {
                var st: StatusTexts = .{};
                return statusItemRects(layout.shell.status_bar, st.texts(state))[3];
            },
            .help => |topic| return self.helpRect(layout, state, topic),
            .card_close => return switch (self.transient) {
                .settings_card => settingsGeoFor(layout.toolbar, layout.screen_w).close,
                .help_card => |which| helpGeoFor(layout.screen_w, layout.screen_h, which).close,
                else => null,
            },
            // T070: the switch of the right panel's 「断面」 section.
            .panel => |p| if (p == .slice) {
                const geo = self.rightGeo(state) orelse return null;
                return rightSliceToggleRect(geo);
            },
            else => {},
        }
        const kind = toolbarKindOf(control) orelse return null;
        return toolbarButtonRect(layout.toolbar, toolbarIndexOf(kind));
    }

    /// Test tool (T061): logical rect of `region` on the screen of `state`, or
    /// `null` when it is not shown. The regions not made yet (T067 and after)
    /// are `null`.
    pub fn uiRegionRect(self: *const StudioOverlay, state: UiSnapshotState, region: UiRegion) ?Rect {
        const layout = self.computeLayout(state);
        const shell = layout.shell;
        return switch (region) {
            .menu_bar => shell.menu_bar,
            .toolbar => shell.toolbar,
            .left_panel => shell.left_panel,
            .right_panel => shell.right_panel,
            .scene => shell.scene,
            .scene_visible => shell.scene_visible,
            .status_bar => shell.status_bar,
            .gizmo => if (self.shell_view.show_gizmo) layout.gizmo_box else null,
            .compare_table => if (compareHudShown(state)) layout.compare_card else null,
            .toast => if (state.toast_text) |toast| (if (toast.len > 0) layout.toast_box else null) else null,
            .banner => if (self.banner_visible) self.bannerBox(layout) else null,
            .timeline => if (timelineShown(state)) layout.timeline_bar else null,
            .fps_popup => if (self.fpsPopupShown(state)) fpsPopupRect(layout) else null,
            .welcome => if (self.welcomeShown(state)) layout.welcome else null,
            .welcome_heading => if (self.welcomeShown(state)) welcomeGeo(shell.scene_visible).heading else null,
            .welcome_note => if (self.welcomeShown(state)) welcomeGeo(shell.scene_visible).note else null,
            .welcome_badge => |i| if (self.welcomeShown(state) and i < welcome_exts.len) welcomeGeo(shell.scene_visible).badges[i] else null,
            .legend => layout.legend,
            .pane_label => |i| blk: {
                var labels: [layer_manager.ComparisonPaneGrid.max_panes]?Rect = undefined;
                const n = self.paneLabelRects(layout, state, &labels);
                break :blk if (i < n) labels[i] else null;
            },
            .menu_dropdown => if (self.menu_state.open) |open| menuDropdownRect(layout, open) else null,
            .data_step_line => blk: {
                const geo = self.leftGeo(state) orelse break :blk null;
                const body = geo.bodies[0] orelse break :blk null;
                if (dataLineCount(state) < 4) break :blk null;
                break :blk dataLineRect(body, 3);
            },
            .left_section_header => |i| if (self.leftGeo(state)) |geo| (if (geo.headers) |h| (if (i < 3) h[i] else null) else null) else null,
            .left_section_body => |i| if (self.leftGeo(state)) |geo| (if (i < 3) geo.bodies[i] else null) else null,
            .left_viewport => if (self.leftGeo(state)) |geo| geo.viewport else null,
            .left_content => if (self.leftGeo(state)) |geo| geo.content else null,
            .left_no_data => if (self.leftGeo(state)) |geo| geo.no_data else null,
            .right_section => |i| if (self.rightGeo(state)) |geo| (if (i < 4) geo.sections[i] else null) else null,
            .right_viewport => if (self.rightGeo(state)) |geo| geo.viewport else null,
            .right_content => if (self.rightGeo(state)) |geo| geo.content else null,
            .toolbar_separator => |k| toolbarSeparatorAt(layout.toolbar, k),
            .status_item => |i| blk: {
                if (i >= 4) break :blk null;
                var st: StatusTexts = .{};
                break :blk statusItemRects(shell.status_bar, st.texts(state))[i];
            },
            .settings_card => if (self.transient == .settings_card) settingsGeoFor(layout.toolbar, layout.screen_w).card else null,
            .help_card => switch (self.transient) {
                .help_card => |which| helpGeoFor(layout.screen_w, layout.screen_h, which).card,
                else => null,
            },
            .tooltip => if (self.shownTip() != null) self.tip_rect else null,
        };
    }

    /// The toolbar is narrow (`ShellLayout.toolbar_compact`): it spans the
    /// window, so its width is the logical width of the window.
    fn toolbarCompact(toolbar: Rect) bool {
        return toolbar.w < shell_layout.toolbar_compact_below_w;
    }

    /// Button `index` shows only its icon (`contracts/screen-layout.md` 2.3).
    fn toolbarIconOnly(toolbar: Rect, index: usize) bool {
        return toolbarCompact(toolbar) and toolbar_buttons[index].compact_icon != null;
    }

    fn toolbarButtonWidth(toolbar: Rect, index: usize) f32 {
        return if (toolbarIconOnly(toolbar, index)) toolbar_compact_btn_w else toolbar_buttons[index].width;
    }

    /// Width of toolbar group `g` (buttons and the 4 between them).
    fn toolbarGroupWidth(toolbar: Rect, g: u8) f32 {
        var w: f32 = 0.0;
        var n: usize = 0;
        for (toolbar_buttons, 0..) |btn, i| {
            if (btn.group != g) continue;
            w += toolbarButtonWidth(toolbar, i);
            n += 1;
        }
        return w + toolbar_gap * @as(f32, @floatFromInt(@max(n, 1) - 1));
    }

    /// Left edge of toolbar group `g` (`contracts/screen-layout.md` 2.3): the
    /// left group 10 from the left end, the right group 10 from the right end,
    /// the middle one centered between them.
    fn toolbarGroupX(toolbar: Rect, g: u8) f32 {
        const left_end = toolbar.x + toolbar_pad_x + toolbarGroupWidth(toolbar, 0);
        const right_x = toolbar.x + toolbar.w - toolbar_pad_x - toolbarGroupWidth(toolbar, 2);
        return switch (g) {
            0 => toolbar.x + toolbar_pad_x,
            1 => @max(left_end + toolbar_group_gap, (left_end + right_x) * 0.5 - toolbarGroupWidth(toolbar, 1) * 0.5),
            else => right_x,
        };
    }

    pub fn toolbarButtonRect(toolbar: Rect, index: usize) Rect {
        const g = toolbar_buttons[index].group;
        var bx = toolbarGroupX(toolbar, g);
        for (0..index) |i| {
            if (toolbar_buttons[i].group == g) bx += toolbarButtonWidth(toolbar, i) + toolbar_gap;
        }
        return .{
            .x = bx,
            .y = toolbar.y + (toolbar.h - toolbar_btn_h) * 0.5,
            .w = toolbarButtonWidth(toolbar, index),
            .h = toolbar_btn_h,
        };
    }

    /// 1px line left of button `index` (which starts a new group), in the
    /// middle of the space between the groups, snapped to a whole pixel.
    fn toolbarSeparatorRect(toolbar: Rect, index: usize) Rect {
        const prev = toolbarButtonRect(toolbar, index - 1);
        const cur = toolbarButtonRect(toolbar, index);
        const x = @round((prev.x + prev.w + cur.x - 1.0) * 0.5);
        return .{ .x = x, .y = toolbar.y + 10.0, .w = 1.0, .h = toolbar.h - 20.0 };
    }

    /// The `k`-th 1px line between toolbar groups (0 left | middle, 1 middle | right).
    fn toolbarSeparatorAt(toolbar: Rect, k: usize) ?Rect {
        var n: usize = 0;
        for (1..toolbar_buttons.len) |i| {
            if (toolbar_buttons[i].group == toolbar_buttons[i - 1].group) continue;
            if (n == k) return toolbarSeparatorRect(toolbar, i);
            n += 1;
        }
        return null;
    }

    /// The box around the middle group (radius 6, hairline).
    fn toolbarViewBox(toolbar: Rect) Rect {
        const first = toolbarButtonRect(toolbar, toolbarIndexOf(.fit_all));
        const last = toolbarButtonRect(toolbar, toolbarIndexOf(.preset_iso));
        return .{ .x = first.x - 2.0, .y = first.y - 2.0, .w = last.x + last.w - first.x + 4.0, .h = first.h + 4.0 };
    }

    /// FPS popup card: centered above the timeline fps button, kept on screen.
    fn fpsPopupRect(layout: Layout) Rect {
        const btn = timelineBtnRect(layout.timeline_bar, fps_btn_index);
        const n: f32 = @floatFromInt(fps_popup_presets.len);
        const h = fps_popup_pad * 2.0 + n * fps_item_h;
        const max_x = @max(8.0, layout.screen_w - fps_popup_w - 8.0);
        return .{
            .x = std.math.clamp(btn.x + btn.w * 0.5 - fps_popup_w * 0.5, 8.0, max_x),
            .y = @max(8.0, btn.y - 8.0 - h),
            .w = fps_popup_w,
            .h = h,
        };
    }

    fn fpsOptionRect(popup: Rect, index: usize) Rect {
        return .{
            .x = popup.x + fps_popup_pad,
            .y = popup.y + fps_popup_pad + @as(f32, @floatFromInt(index)) * fps_item_h,
            .w = popup.w - fps_popup_pad * 2.0,
            .h = fps_item_h,
        };
    }

    /// The playback bar is in its compact form (`ShellLayout.timeline_compact`,
    /// `contracts/screen-layout.md` 1): the shell gives it the compact height.
    fn timelineCompact(bar: Rect) bool {
        return bar.h >= shell_layout.timeline_compact_h;
    }

    fn timelineBtnRect(bar: Rect, index: usize) Rect {
        // Compact: 再生／一時停止 is the icon only, 34 (`research.md` 10).
        const widths = if (timelineCompact(bar))
            [_]f32{ 34.0, 34.0, 34.0, 58.0, 68.0 }
        else
            [_]f32{ 34.0, 78.0, 34.0, 58.0, 68.0 };
        const gap: f32 = 6.0;
        var bx = bar.x + 14.0;
        for (0..index) |i| {
            bx += widths[i] + gap;
        }
        return .{
            .x = bx,
            .y = bar.y + 8.0,
            .w = widths[index],
            .h = 26.0,
        };
    }

    /// The 「?」 of ［fps］, right of it.
    fn fpsHelpRect(bar: Rect) Rect {
        const fps = timelineBtnRect(bar, fps_btn_index);
        return .{ .x = fps.x + fps.w + 4.0, .y = fps.y + (fps.h - help_mark_size) * 0.5, .w = help_mark_size, .h = help_mark_size };
    }

    /// 「何ステップ目と時刻」 of the compact bar: the row under the buttons
    /// (18 high), its text at the right (`contracts/screen-layout.md` 1).
    fn timelineCounterRowRect(bar: Rect) Rect {
        return .{ .x = bar.x + 14.0, .y = bar.y + 38.0, .w = bar.w - 30.0, .h = 18.0 };
    }

    fn timelineScrubRect(bar: Rect) Rect {
        // Compact: below the counter row, the 20 the bar grew (68 -> 88).
        const row_shift: f32 = if (timelineCompact(bar)) shell_layout.timeline_compact_h - shell_layout.timeline_h else 0.0;
        return .{
            .x = bar.x + 14.0,
            .y = bar.y + 45.0 + row_shift,
            .w = bar.w - 28.0,
            .h = 8.0,
        };
    }

    pub fn modalCloseXRect(card: Rect) Rect {
        return .{
            .x = card.x + card.w - 12.0 - 32.0,
            .y = card.y + 10.0,
            .w = 32.0,
            .h = 32.0,
        };
    }

    pub fn pickerCloseRect(card: Rect) Rect {
        return .{
            .x = card.x + card.w - 16.0 - 96.0,
            .y = card.y + card.h - 16.0 - 30.0,
            .w = 96.0,
            .h = 30.0,
        };
    }

    /// Footer ［このフォルダを選択］ button (folder mode only).
    fn pickerSelectFolderRect(card: Rect) Rect {
        const close_r = pickerCloseRect(card);
        const w: f32 = 168.0;
        // Room for the 「?」 of ［このフォルダを開く］ between it and ［閉じる］.
        return .{ .x = close_r.x - picker_btn_gap - help_slot_w - w, .y = close_r.y, .w = w, .h = close_r.h };
    }

    fn pickerUpRect(card: Rect) Rect {
        return .{ .x = card.x + 16.0, .y = card.y + 50.0, .w = picker_up_w, .h = picker_btn_h };
    }

    /// Shortcut buttons flow after ［↑ 上のフォルダ］ and wrap onto further rows.
    fn pickerShortcutRect(card: Rect, items: []const paths.ShortcutDir, index: usize) Rect {
        const left = card.x + 16.0;
        const right = card.x + card.w - 16.0;
        var x = left + picker_up_w + picker_btn_gap;
        var y = card.y + 50.0;
        var i: usize = 0;
        while (i < items.len) : (i += 1) {
            const w = @min(shortcutButtonWidth(items[i].label_jp), @max(card.w - 32.0, 1.0));
            if (x + w > right and x > left) {
                x = left;
                y += picker_btn_h + picker_btn_gap;
            }
            if (i == index) return .{ .x = x, .y = y, .w = w, .h = picker_btn_h };
            x += w + picker_btn_gap;
        }
        return .{ .x = left, .y = y, .w = 0.0, .h = 0.0 };
    }

    /// Bottom edge of the navigation / shortcut rows.
    fn pickerNavBottom(card: Rect, items: []const paths.ShortcutDir) f32 {
        const up = pickerUpRect(card);
        if (items.len == 0) return up.y + up.h;
        const last = pickerShortcutRect(card, items, items.len - 1);
        return @max(up.y + up.h, last.y + last.h);
    }

    /// Path input bar (shows `current_dir`; type a folder and press Enter).
    fn pickerPathRect(card: Rect, items: []const paths.ShortcutDir) Rect {
        return .{ .x = card.x + 16.0, .y = pickerNavBottom(card, items) + 8.0, .w = card.w - 32.0, .h = picker_field_h };
    }

    /// Sort choices area (右上: 更新日時 | 名前) on the filter row.
    fn pickerSortRect(card: Rect, items: []const paths.ShortcutDir) Rect {
        const path_r = pickerPathRect(card, items);
        return .{ .x = card.x + card.w - 16.0 - picker_sort_w, .y = path_r.y + path_r.h + 6.0, .w = picker_sort_w, .h = picker_field_h };
    }

    /// Sort choice `k` (0: 更新日時, 1: 名前) inside `pickerSortRect` (`UI-024`).
    pub fn pickerSortChoiceRect(card: Rect, items: []const paths.ShortcutDir, k: usize) Rect {
        const area = pickerSortRect(card, items);
        const gap: f32 = 4.0;
        const w = (area.w - gap) * 0.5;
        return .{ .x = area.x + @as(f32, @floatFromInt(k)) * (w + gap), .y = area.y, .w = w, .h = area.h };
    }

    /// Filename filter field, left of the sort toggle.
    fn pickerSearchRect(card: Rect, items: []const paths.ShortcutDir) Rect {
        const sort_r = pickerSortRect(card, items);
        const left = card.x + 16.0;
        return .{ .x = left, .y = sort_r.y, .w = @max(sort_r.x - 8.0 - left, 40.0), .h = picker_field_h };
    }

    /// Item count text in the footer, left of the footer buttons.
    fn pickerCountRect(card: Rect) Rect {
        const close_r = pickerCloseRect(card);
        const left = card.x + 16.0;
        return .{ .x = left, .y = close_r.y, .w = @max(pickerSelectFolderRect(card).x - 12.0 - left, 1.0), .h = close_r.h };
    }

    /// Scrollbar track at the right edge inside the list.
    fn pickerScrollTrackRect(list_r: Rect) Rect {
        return .{
            .x = list_r.x + list_r.w - 4.0 - picker_scrollbar_w,
            .y = list_r.y + 4.0,
            .w = picker_scrollbar_w,
            .h = @max(list_r.h - 8.0, 1.0),
        };
    }

    fn pickerListRect(card: Rect, items: []const paths.ShortcutDir) Rect {
        const sort_r = pickerSortRect(card, items);
        const top = sort_r.y + sort_r.h + 6.0;
        const bottom = pickerCloseRect(card).y - 10.0;
        return .{
            .x = card.x + 16.0,
            .y = top,
            .w = card.w - 32.0,
            .h = @max(picker_row_h, bottom - top),
        };
    }

    /// Control column of the export modal row at `y` from the card top
    /// (`contracts/screen-layout.md` 7.1): right of the 104 px label column.
    fn exportRowCtrlRect(card: Rect, y: f32) Rect {
        const label_x = card.x + 16.0;
        const x = label_x + export_label_w;
        return .{ .x = x, .y = card.y + y, .w = card.x + card.w - 16.0 - x, .h = exportCardMetrics(card).ctrl_h };
    }

    /// Inner width of the card (headings, tabs, check boxes, footer) at `y`, `h` high.
    fn exportInnerRect(card: Rect, y: f32, h: f32) Rect {
        return .{ .x = card.x + 16.0, .y = card.y + y, .w = card.w - 32.0, .h = h };
    }

    /// Heading 「出力タイプ＆形式」 (0), 「オーバーレイ表示」 (1) or 「保存先・ファイル名」 (2).
    fn exportHeadingRect(card: Rect, k: usize) Rect {
        const m = exportCardMetrics(card);
        const y = switch (k) {
            0 => m.output_heading_y,
            1 => m.overlay_heading_y,
            else => m.dest_heading_y,
        };
        return exportInnerRect(card, y, m.heading_h);
    }

    /// `×` of the export settings modal, in the heading band.
    fn exportCloseXRect(card: Rect) Rect {
        const m = exportCardMetrics(card);
        return .{ .x = card.x + card.w - 12.0 - 32.0, .y = card.y + (m.header_h - 32.0) * 0.5, .w = 32.0, .h = 32.0 };
    }

    /// Tab `k` (order of `ExportTab`): the inner width in three.
    fn exportTabRect(card: Rect, k: usize) Rect {
        const m = exportCardMetrics(card);
        const row = exportInnerRect(card, m.tabs_y, m.ctrl_h);
        const w = row.w / @as(f32, @floatFromInt(export_tab_labels.len));
        return .{ .x = row.x + @as(f32, @floatFromInt(k)) * w, .y = row.y, .w = w, .h = row.h };
    }

    /// Format part `index` (order of `export_formats`): the formats of its tab
    /// share the controls in equal parts, side by side.
    fn exportFormatRect(card: Rect, index: usize) Rect {
        const tab = ExportTab.ofFormat(export_formats[index]);
        var slot: usize = 0;
        var count: usize = 0;
        for (export_formats, 0..) |f, i| {
            if (ExportTab.ofFormat(f) != tab) continue;
            if (i < index) slot += 1;
            count += 1;
        }
        const row = exportRowCtrlRect(card, exportCardMetrics(card).format_y);
        const w = row.w / @as(f32, @floatFromInt(count));
        return .{ .x = row.x + @as(f32, @floatFromInt(slot)) * w, .y = row.y, .w = w, .h = row.h };
    }

    /// `card` moved down past the warning row for the video rows after the
    /// codec (`EXP-016`). Section rects of `index` are taken from this card.
    pub fn exportSectionCard(card: Rect, format: export_config.ExportFormat, index: usize) Rect {
        if (format.kind() != .video or index == 0) return card;
        return .{ .x = card.x, .y = card.y + exportCardMetrics(card).row_gap, .w = card.w, .h = card.h };
    }

    fn exportSectionCtrlRect(card: Rect, index: usize) Rect {
        const m = exportCardMetrics(card);
        return exportRowCtrlRect(card, m.settings_top + @as(f32, @floatFromInt(index)) * m.row_gap);
    }

    /// Slot `index` of `count` equal buttons laid left to right in `row`, at most `max_w` wide.
    fn rowSlot(row: Rect, count: usize, index: usize, max_w: f32) Rect {
        const gap: f32 = 6.0;
        const n: f32 = @floatFromInt(@max(count, 1));
        const bw = @min(max_w, (row.w - gap * (n - 1.0)) / n);
        return .{ .x = row.x + @as(f32, @floatFromInt(index)) * (bw + gap), .y = row.y, .w = bw, .h = row.h };
    }

    /// JPG quality slider, left of the number (`exportJpegValueRect`).
    fn exportJpegSliderRect(card: Rect, index: usize) Rect {
        const ctrl = exportSectionCtrlRect(card, index);
        const value = exportJpegValueRect(card, index);
        const x0 = ctrl.x + 8.0;
        return .{ .x = x0, .y = ctrl.y + (ctrl.h - panel_slider_h) * 0.5, .w = @max(value.x - 12.0 - x0, 1.0), .h = panel_slider_h };
    }

    /// JPG quality number right of the slider (13px, tabular digits, 40 wide).
    fn exportJpegValueRect(card: Rect, index: usize) Rect {
        const ctrl = exportSectionCtrlRect(card, index);
        const w: f32 = 40.0;
        return .{ .x = ctrl.x + ctrl.w - w, .y = ctrl.y, .w = w, .h = ctrl.h };
    }

    fn exportCrfPresetRect(card: Rect, index: usize, k: usize) Rect {
        return rowSlot(exportSectionCtrlRect(card, index), crf_preset_labels.len + 2, k, 96.0);
    }

    /// CRF slider between the three quality preset buttons and the value.
    fn exportCrfSliderRect(card: Rect, index: usize) Rect {
        const ctrl = exportSectionCtrlRect(card, index);
        const last = exportCrfPresetRect(card, index, crf_preset_labels.len - 1);
        const value = exportCrfValueRect(card, index);
        const x0 = last.x + last.w + 16.0;
        return .{ .x = x0, .y = ctrl.y + (ctrl.h - panel_slider_h) * 0.5, .w = @max(value.x - 8.0 - x0, 1.0), .h = panel_slider_h };
    }

    /// 「23（0〜51）」 right of the CRF slider (12px, 72 wide).
    fn exportCrfValueRect(card: Rect, index: usize) Rect {
        const ctrl = exportSectionCtrlRect(card, index);
        const w: f32 = 72.0;
        return .{ .x = ctrl.x + ctrl.w - w, .y = ctrl.y, .w = w, .h = ctrl.h };
    }

    /// Loop count stepper button: `k` = 0 minus, 1 plus (value shown between them).
    fn exportLoopRect(card: Rect, index: usize, k: usize) Rect {
        const ctrl = exportSectionCtrlRect(card, index);
        const value = exportLoopValueRect(card, index);
        const x = if (k == 0) ctrl.x else value.x + value.w + 8.0;
        return .{ .x = x, .y = ctrl.y, .w = 40.0, .h = ctrl.h };
    }

    fn exportLoopValueRect(card: Rect, index: usize) Rect {
        const ctrl = exportSectionCtrlRect(card, index);
        return .{ .x = ctrl.x + 48.0, .y = ctrl.y, .w = 120.0, .h = ctrl.h };
    }

    /// 「保存先フォルダ」 field, left of ［フォルダを選択］.
    fn exportDirFieldRect(card: Rect) Rect {
        const ctrl = exportRowCtrlRect(card, exportCardMetrics(card).dir_y);
        return .{ .x = ctrl.x, .y = ctrl.y, .w = ctrl.w - export_pick_w - 8.0, .h = ctrl.h };
    }

    fn exportPickFolderRect(card: Rect) Rect {
        const field = exportDirFieldRect(card);
        return .{ .x = card.x + card.w - 16.0 - export_pick_w, .y = field.y, .w = export_pick_w, .h = field.h };
    }

    /// 「ファイル名」 field, left of the extension (`exportExtRect`).
    fn exportNameFieldRect(card: Rect) Rect {
        const ctrl = exportRowCtrlRect(card, exportCardMetrics(card).name_y);
        return .{ .x = ctrl.x, .y = ctrl.y, .w = ctrl.w - export_ext_w - 8.0, .h = ctrl.h };
    }

    /// The extension right of the 「ファイル名」 field (13px).
    fn exportExtRect(card: Rect) Rect {
        const ctrl = exportRowCtrlRect(card, exportCardMetrics(card).name_y);
        return .{ .x = ctrl.x + ctrl.w - export_ext_w, .y = ctrl.y, .w = export_ext_w, .h = ctrl.h };
    }

    /// Footer ［書き出し］ (primary), right of ［閉じる］ at the bottom right.
    fn exportSubmitRect(card: Rect) Rect {
        const close_r = exportFooterCloseRect(card);
        return .{ .x = close_r.x + close_r.w + 8.0, .y = close_r.y, .w = export_footer_btn_w, .h = close_r.h };
    }

    /// The output path of the footer, left of ［閉じる］.
    fn exportPathRect(card: Rect) Rect {
        const close_r = exportFooterCloseRect(card);
        const x = card.x + 16.0;
        return .{ .x = x, .y = close_r.y, .w = @max(close_r.x - 8.0 - x, 1.0), .h = close_r.h };
    }

    /// Check box `k` of 「オーバーレイ表示」 (0 colorbar, 1 gizmo, 2 info),
    /// 150 each from the left of the inner width.
    pub fn exportHudToggleRect(card: Rect, k: usize) Rect {
        const m = exportCardMetrics(card);
        const row = exportInnerRect(card, m.checks_y, m.ctrl_h);
        return .{ .x = row.x + @as(f32, @floatFromInt(k)) * export_check_w, .y = row.y, .w = export_check_w, .h = row.h };
    }

    /// 「書き出し完了」 ［OK］, left of ［閉じる］.
    pub fn exportResultOkRect(card: Rect) Rect {
        const close_r = pickerCloseRect(card);
        const w: f32 = 96.0;
        return .{ .x = close_r.x - picker_btn_gap - w, .y = close_r.y, .w = w, .h = close_r.h };
    }

    /// Footer ［閉じる］ of the export settings modal, left of ［書き出し］
    /// (`contracts/screen-layout.md` 7.3): 30 high, 28 in the compact form.
    pub fn exportFooterCloseRect(card: Rect) Rect {
        const m = exportCardMetrics(card);
        const right = card.x + card.w - 16.0;
        return .{ .x = right - 2.0 * export_footer_btn_w - 8.0, .y = card.y + m.footer_y, .w = export_footer_btn_w, .h = m.ctrl_h };
    }

    /// What the 「?」 of `topic` follows with `format` (`contracts/help-texts.md` 3):
    /// the heading, or the label column of its row; `null` when the row is not shown.
    fn exportHelpAnchor(card: Rect, format: export_config.ExportFormat, topic: help_texts.HelpTopic) ?Rect {
        const sec: ExportSection = switch (topic) {
            .export_output_type => return exportHeadingRect(card, 0),
            .export_overlays => return exportHeadingRect(card, 1),
            .export_motion => return exportRowLabelRect(card, exportAnimRowRect(card)),
            .export_size => return exportRowLabelRect(card, exportSizeRect(card, 0)),
            .export_png_compression => .png_compression,
            .export_jpg_quality => .jpeg_quality,
            .export_svg_mode => .svg_mode,
            .export_loop_count => .loop_count,
            .export_codec => .codec,
            .export_crf => .crf,
            .export_speed_preset => .encoder_preset,
            else => return null,
        };
        const i = std.mem.indexOfScalar(ExportSection, exportSectionsFor(format), sec) orelse return null;
        return exportRowLabelRect(card, exportSectionCtrlRect(exportSectionCard(card, format, i), i));
    }

    /// The 「?」 4 right of the `text_w` wide text at the left of `anchor`, 14 x 14,
    /// vertically centered (`contracts/screen-layout.md` 7.1).
    fn exportHelpMarkRect(anchor: Rect, text_w: f32) Rect {
        return .{
            .x = anchor.x + text_w + export_help_gap,
            .y = anchor.y + (anchor.h - export_help_mark_size) * 0.5,
            .w = export_help_mark_size,
            .h = export_help_mark_size,
        };
    }

    /// The 「?」 of `topic` in the export modal `card`, as the last build drew it.
    fn exportHelpRect(self: *const StudioOverlay, card: Rect, topic: help_texts.HelpTopic) ?Rect {
        const k = std.mem.indexOfScalar(help_texts.HelpTopic, &export_help_topics, topic) orelse return null;
        const anchor = exportHelpAnchor(card, self.export_settings.format, topic) orelse return null;
        return exportHelpMarkRect(anchor, self.export_help_text_w[k]);
    }

    /// Label column of the export modal row whose control is `ctrl`.
    fn exportRowLabelRect(card: Rect, ctrl: Rect) Rect {
        return .{ .x = card.x + 16.0, .y = ctrl.y, .w = export_label_w, .h = ctrl.h };
    }

    /// Motion choice `k` (order of `GuiAnimMode`), 120 wide
    /// (`contracts/screen-layout.md` 7.3).
    pub fn exportAnimRect(card: Rect, k: usize) Rect {
        return rowSlot(exportAnimRowRect(card), gui_anim_labels.len, k, 120.0);
    }

    /// Control area of the 「動き」 row.
    fn exportAnimRowRect(card: Rect) Rect {
        return exportRowCtrlRect(card, exportCardMetrics(card).motion_y);
    }

    /// Size choice `k` (order of `ExportSizeChoice`, `contracts/screen-layout.md`
    /// 7.3): 「3D 表示の大きさ」 196 and three presets 89 on the first line
    /// (narrowed in proportion when the controls are narrower than 481),
    /// 「3840 × 2160」 89 and 「その他」 72 on the second, gaps of 6.
    pub fn exportSizeRect(card: Rect, k: usize) Rect {
        const m = exportCardMetrics(card);
        if (k > export_size_line1_presets) {
            const row = exportRowCtrlRect(card, m.size2_y);
            if (k >= @intFromEnum(ExportSizeChoice.custom)) {
                return .{ .x = row.x + export_size_preset_w + export_size_gap, .y = row.y, .w = export_size_custom_w, .h = row.h };
            }
            return .{ .x = row.x, .y = row.y, .w = export_size_preset_w, .h = row.h };
        }
        const row = exportRowCtrlRect(card, m.size_y);
        const gaps = export_size_gap * @as(f32, @floatFromInt(export_size_line1_presets));
        const full = export_size_window_w + export_size_preset_w * @as(f32, @floatFromInt(export_size_line1_presets));
        const ratio = @min(1.0, @max(row.w - gaps, 0.0) / full);
        const window_w = export_size_window_w * ratio;
        const preset_w = export_size_preset_w * ratio;
        if (k == 0) return .{ .x = row.x, .y = row.y, .w = window_w, .h = row.h };
        const x = row.x + window_w + export_size_gap + @as(f32, @floatFromInt(k - 1)) * (preset_w + export_size_gap);
        return .{ .x = x, .y = row.y, .w = preset_w, .h = row.h };
    }

    /// One part of the 「その他」 row right of the choice, left to right with
    /// gaps of 8 (4 between 「幅」「高さ」 and their fields) (`contracts/export-modal.md` 3.2).
    pub fn exportCustomPartRect(card: Rect, part: ExportCustomPart) Rect {
        const choice = exportSizeRect(card, @intFromEnum(ExportSizeChoice.custom));
        const row = exportRowCtrlRect(card, exportCardMetrics(card).size2_y);
        var x = choice.x + choice.w + 8.0;
        for (std.enums.values(ExportCustomPart)) |p| {
            const w: f32 = switch (p) {
                .width_label => 14.0,
                .height_label => 26.0,
                .width_field, .height_field => 64.0,
                .times => 12.0,
                .px => 16.0,
                .range => @max(row.x + row.w - x, 1.0),
            };
            if (p == part) return .{ .x = x, .y = row.y, .w = w, .h = row.h };
            const gap: f32 = if (p == .width_label or p == .height_label) 4.0 else 8.0;
            x += w + gap;
        }
        unreachable;
    }

    /// Eye toggle at the top-left of a layer row.
    fn layerEyeRect(row: Rect) Rect {
        return .{ .x = row.x + 4.0, .y = row.y + 4.0, .w = 28.0, .h = 24.0 };
    }

    /// ［×］ at the top-right of a layer row.
    fn layerRemoveRect(row: Rect) Rect {
        return .{ .x = row.x + row.w - 4.0 - 24.0, .y = row.y + 4.0, .w = 24.0, .h = 24.0 };
    }

    /// Name text between the eye and ［×］.
    fn layerNameRect(row: Rect) Rect {
        const eye = layerEyeRect(row);
        const rm = layerRemoveRect(row);
        const x = eye.x + eye.w + 6.0;
        return .{ .x = x, .y = eye.y, .w = @max(rm.x - 6.0 - x, 1.0), .h = eye.h };
    }

    /// Completion banner box, sized for the wrapped full path; sits above the toast slot.
    fn bannerBox(self: *const StudioOverlay, layout: Layout) Rect {
        const vis = layout.shell.scene_visible;
        const w = @min(760.0, @max(300.0, vis.w - 48.0));
        var lines: [banner_max_lines][]const u8 = undefined;
        const n = wrapByEstimate(self.banner_path.items, banner_path_px, bannerTextWidth(w), &lines);
        const h = banner_pad * 2.0 + banner_title_h + 4.0 + @as(f32, @floatFromInt(@max(n, 1))) * banner_line_h;
        return .{
            .x = vis.x + (vis.w - w) * 0.5,
            .y = @max(vis.y, layout.toast_box.y - 8.0 - h),
            .w = w,
            .h = h,
        };
    }

    /// Text width inside a banner of width `w` (after the icon, before the `×`).
    fn bannerTextWidth(w: f32) f32 {
        return @max(w - (14.0 + 18.0 + 10.0) - (8.0 + 28.0 + 8.0), 40.0);
    }

    fn bannerCloseRect(box: Rect) Rect {
        return .{ .x = box.x + box.w - 8.0 - 28.0, .y = box.y + banner_pad, .w = 28.0, .h = 28.0 };
    }

    // Display Settings card rows (offsets from the card top).
    const display_card_h: f32 = 292.0;

    fn panelInner(card: Rect) Rect {
        return .{ .x = card.x + panel_pad, .y = card.y, .w = card.w - panel_pad * 2.0, .h = card.h };
    }

    fn displayReprRect(card: Rect, index: usize) Rect {
        const inner = panelInner(card);
        const gap: f32 = 6.0;
        const bw = (inner.w - gap * 3.0) / 4.0;
        return .{ .x = inner.x + @as(f32, @floatFromInt(index)) * (bw + gap), .y = card.y + 54.0, .w = bw, .h = panel_btn_h };
    }

    fn displayBgRect(card: Rect, index: usize) Rect {
        const inner = panelInner(card);
        const gap: f32 = 6.0;
        const bw = (inner.w - gap * 4.0) / 5.0;
        return .{ .x = inner.x + @as(f32, @floatFromInt(index)) * (bw + gap), .y = card.y + 112.0, .w = bw, .h = panel_btn_h };
    }

    /// Hit / layout box of the point size slider (the track is drawn centered in it).
    fn displayPointSliderRect(card: Rect) Rect {
        const inner = panelInner(card);
        return .{ .x = inner.x + 8.0, .y = card.y + 170.0, .w = inner.w - 16.0, .h = panel_slider_h };
    }

    fn displayLineSliderRect(card: Rect) Rect {
        const inner = panelInner(card);
        return .{ .x = inner.x + 8.0, .y = card.y + 216.0, .w = inner.w - 16.0, .h = panel_slider_h };
    }

    /// Theme choice `k` (0: ダーク, 1: ライト) at the right of the テーマ label (`UI-024`).
    pub fn displayThemeRect(card: Rect, k: usize) Rect {
        const w: f32 = 64.0;
        const gap: f32 = 4.0;
        const x0 = card.x + card.w - panel_pad - (w * 2.0 + gap);
        return .{ .x = x0 + @as(f32, @floatFromInt(k)) * (w + gap), .y = card.y + 248.0, .w = w, .h = panel_btn_h };
    }

    fn hitTestDisplayCard(card: Rect, x: f32, y: f32) WidgetId {
        for (0..representation_modes.len) |i| {
            if (displayReprRect(card, i).contains(x, y)) return WidgetId.at(.repr, i);
        }
        for (0..background_presets.len) |i| {
            if (displayBgRect(card, i).contains(x, y)) return WidgetId.at(.bg_preset, i);
        }
        if (grow(displayPointSliderRect(card), 8.0, 2.0).contains(x, y)) return .{ .kind = .point_slider };
        if (grow(displayLineSliderRect(card), 8.0, 2.0).contains(x, y)) return .{ .kind = .line_slider };
        for (0..2) |k| {
            if (displayThemeRect(card, k).contains(x, y)) return WidgetId.at(.theme_choice, k);
        }
        return .{ .kind = .card };
    }

    // Variable card rows: header, scalar label, scalar rows, gap, time label,
    // time rows, gap, scan button, padding.
    fn listRowRect(list: Rect, row: usize, row_h: f32) Rect {
        return .{
            .x = list.x,
            .y = list.y + @as(f32, @floatFromInt(row)) * row_h + 1.0,
            .w = list.w,
            .h = row_h - 2.0,
        };
    }

    fn visiblePickerRows(list_rect: Rect) usize {
        const rows: usize = @intFromFloat(@floor(list_rect.h / picker_row_h));
        return @max(@as(usize, 1), rows);
    }

    // -----------------------------------------------------------------------
    // Emission Helpers
    // -----------------------------------------------------------------------

    fn emitRoundedRect(self: *StudioOverlay, r: Rect, radius: f32, color: [4]f32) !void {
        if (r.w <= 0.0 or r.h <= 0.0 or color[3] <= 0.0) return;
        if (self.frame_scale != 1.0) return self.emitSnappedSdf(r, radius, color, 0.0);
        const hw = r.w * 0.5;
        const hh = r.h * 0.5;
        const params = [4]f32{ hw, hh, radius, 0.0 };
        try self.emitQuad(
            r.x,
            r.y,
            r.x + r.w,
            r.y + r.h,
            .{ -1.0, -1.0 },
            .{ 1.0, 1.0 },
            color,
            params,
        );
    }

    /// 1px hairline ring just inside the rounded rect `r` (mode 5, drawn over a mode 0 fill).
    fn emitHairline(self: *StudioOverlay, r: Rect, radius: f32, color: [4]f32) !void {
        if (r.w <= 0.0 or r.h <= 0.0 or color[3] <= 0.0) return;
        if (self.frame_scale != 1.0) return self.emitSnappedSdf(r, radius, color, mode_hairline);
        const params = [4]f32{ r.w * 0.5, r.h * 0.5, radius, mode_hairline };
        try self.emitQuad(r.x, r.y, r.x + r.w, r.y + r.h, .{ -1.0, -1.0 }, .{ 1.0, 1.0 }, color, params);
    }

    /// Rounded rect fill (mode 0) or hairline ring (mode 5) at a UI scale other
    /// than 1.0: the edges are rounded to whole physical pixels, the same way
    /// for a fill and the ring drawn over it, so the ring stays crisp.
    fn emitSnappedSdf(self: *StudioOverlay, r: Rect, radius: f32, color: [4]f32, mode: f32) !void {
        const s = self.frame_scale;
        const x0 = @round(r.x * s);
        const y0 = @round(r.y * s);
        const x1 = @round((r.x + r.w) * s);
        const y1 = @round((r.y + r.h) * s);
        if (x1 <= x0 or y1 <= y0) return;
        const params = [4]f32{ (x1 - x0) * 0.5, (y1 - y0) * 0.5, radius * s, mode };
        try self.emitQuadPx(x0, y0, x1, y1, .{ -1.0, -1.0 }, .{ 1.0, 1.0 }, color, params);
    }

    /// Solid rect thinner than 2 logical px (group separators, carets). At a UI
    /// scale other than 1.0 the thin side becomes `max(1, round(thickness * scale))`
    /// physical px and every edge sits on a whole physical pixel.
    fn emitThinRect(self: *StudioOverlay, r: Rect, color: [4]f32) !void {
        const s = self.frame_scale;
        if (s == 1.0) return self.emitSolidRect(r, color);
        const x0 = @round(r.x * s);
        const y0 = @round(r.y * s);
        var x1 = @round((r.x + r.w) * s);
        var y1 = @round((r.y + r.h) * s);
        if (r.w < 2.0) x1 = x0 + ui_scale.hairlinePx(r.w * s);
        if (r.h < 2.0) y1 = y0 + ui_scale.hairlinePx(r.h * s);
        if (x1 <= x0) x1 = x0 + 1.0;
        if (y1 <= y0) y1 = y0 + 1.0;
        try self.emitQuadPx(x0, y0, x1, y1, .{ 0.0, 0.0 }, .{ 0.0, 0.0 }, color, .{ 0.0, 0.0, 0.0, 3.0 });
    }

    /// SDF soft drop shadow (mode 6) under the rounded rect `r`. The quad grows
    /// by `blur_px` on every side and its uv holds the pixel offset from the
    /// shadow center, from which `ui.vert` recovers the blur radius.
    fn emitShadow(self: *StudioOverlay, r: Rect, radius: f32, shadow: design_tokens.Shadow) !void {
        const color = self.tok.shadow_color;
        if (r.w <= 0.0 or r.h <= 0.0 or color[3] <= 0.0) return;
        const hw = r.w * 0.5 + shadow.spread_px;
        const hh = r.h * 0.5 + shadow.spread_px;
        if (hw <= 0.0 or hh <= 0.0) return;
        const blur = @max(shadow.blur_px, 0.0);
        const cx = r.x + r.w * 0.5;
        const cy = r.y + r.h * 0.5 + shadow.offset_y_px;
        const params = [4]f32{ hw, hh, radius + shadow.spread_px, mode_shadow };
        try self.emitQuad(
            cx - hw - blur,
            cy - hh - blur,
            cx + hw + blur,
            cy + hh + blur,
            .{ -(hw + blur), -(hh + blur) },
            .{ hw + blur, hh + blur },
            color,
            params,
        );
    }

    /// Card: drop shadow (mode 6), then fill (mode 0), then hairline border (mode 5).
    fn emitCardStyled(self: *StudioOverlay, r: Rect, radius: f32, fill: [4]f32, shadow: design_tokens.Shadow) !void {
        try self.emitShadow(r, radius, shadow);
        try self.emitRoundedRect(r, radius, fill);
        try self.emitHairline(r, radius, self.tok.border_hairline);
    }

    fn emitCard(self: *StudioOverlay, r: Rect, radius: f32) !void {
        try self.emitCardStyled(r, radius, self.tok.surface_card, self.tok.shadow_card);
    }

    /// Combines the caller's `active` / `disabled` flags with this overlay's hover / press state.
    fn widgetFlags(self: *const StudioOverlay, id: WidgetId, extra: design_tokens.StateFlags) design_tokens.StateFlags {
        var flags = extra;
        if (!flags.disabled) {
            flags.hovered = self.hover_id.eql(id);
            flags.pressed = self.pressed_id.eql(id);
        }
        return flags;
    }

    /// Lists a pressable part for the tests when `record_parts` is set (T060).
    fn recordPart(self: *StudioOverlay, r: Rect, id: WidgetId, disabled: bool) !void {
        if (!self.record_parts or id.kind == .none) return;
        try self.drawn_parts.append(self.gpa, .{ .id = id, .rect = r, .clip = self.segment_clip, .layer = self.part_layer, .disabled = disabled });
    }

    /// Draws a button / pill / row with State Layer colors from `design_tokens`.
    /// `StateStyle.container` already contains the State Layer and is drawn as-is.
    fn emitControl(
        self: *StudioOverlay,
        r: Rect,
        id: WidgetId,
        role: design_tokens.WidgetRole,
        extra: design_tokens.StateFlags,
        label: []const u8,
        icon: ?vector_icons.Icon,
        px_size: u16,
    ) !void {
        try self.recordPart(r, id, extra.disabled);
        const t = self.tok;
        const style = design_tokens.widgetStyleFlags(t, role, self.widgetFlags(id, extra));
        const box = Rect{ .x = r.x, .y = r.y + style.offset_y_px, .w = r.w, .h = r.h };
        const radius = if (role == .row) t.radius_sm else @min(t.radius_pill, box.h * 0.5);

        try self.emitRoundedRect(box, radius, style.container);
        try self.emitHairline(box, radius, style.border);

        const icon_size = @min(18.0, @max(box.h - 10.0, 8.0));
        if (icon) |ic| {
            if (label.len == 0) {
                try self.emitIconAA(ic, box.x + box.w * 0.5, box.y + box.h * 0.5, icon_size, style.content);
                return;
            }
            const text_w = (try self.measureText(label, px_size, false)).width;
            const gap: f32 = 6.0;
            const total = icon_size + gap + text_w;
            const start_x = box.x + @max((box.w - total) * 0.5, 4.0);
            try self.emitIconAA(ic, start_x + icon_size * 0.5, box.y + box.h * 0.5, icon_size, style.content);
            const text_box = Rect{ .x = start_x + icon_size + gap, .y = box.y, .w = text_w, .h = box.h };
            try self.emitTextVCenteredLeft(text_box, 0.0, label, px_size, style.content, false);
            return;
        }
        if (label.len > 0) try self.emitTextCentered(box, label, px_size, style.content, false);
    }

    fn emitPillButton(self: *StudioOverlay, r: Rect, id: WidgetId, label: []const u8, active: bool, px_size: u16) !void {
        try self.emitControl(r, id, .control, .{ .active = active }, label, null, px_size);
    }

    /// Emits a vector icon and switches its solid strokes to the anti-aliased
    /// stroke mode (mode 4). `vector_icons` keeps `solid_params` (mode 3), so the
    /// strokes are widened by 1px through `stroke_scale` and `icon_aa_params.x`
    /// tells the shader the edges were pushed out by 0.5px, preserving the
    /// nominal stroke width. Filled triangles have constant uv and stay solid.
    fn emitIconAA(self: *StudioOverlay, icon: vector_icons.Icon, cx: f32, cy: f32, size: f32, color: [4]f32) !void {
        if (!(size > 0.0)) return;
        const start = self.vertices.items.len;
        // Built from the physical box: the 1px AA widening stays 1 physical px.
        const s = self.frame_scale;
        const size_px = size * s;
        // The close cross is a filled polygon sized by the stroke width: no widening.
        const stroke_scale: f32 = if (icon == .close) 1.0 else 1.0 + (vector_icons.design_grid * 0.5) / size_px;
        try vector_icons.emitIcon(self.gpa, &self.vertices, icon, vector_icons.IconBox.centered(cx * s, cy * s, size_px), .{
            .color = color,
            .stroke_scale = stroke_scale,
        });
        for (self.vertices.items[start..]) |*v| {
            if (v.params[3] == vector_icons.solid_params[3]) v.params = icon_aa_params;
        }
    }

    /// Horizontal slider: track, accent fill, and a thumb with hover / press halo.
    fn emitSlider(self: *StudioOverlay, box: Rect, id: WidgetId, frac: f32, disabled: bool) !void {
        try self.recordPart(box, id, disabled);
        const t = self.tok;
        const flags = self.widgetFlags(id, .{ .disabled = disabled });
        const f = if (std.math.isFinite(frac)) std.math.clamp(frac, 0.0, 1.0) else 0.0;
        const track_h: f32 = 6.0;
        const track = Rect{ .x = box.x, .y = box.y + (box.h - track_h) * 0.5, .w = box.w, .h = track_h };
        const opacity: f32 = if (disabled) t.disabled_opacity else 1.0;

        try self.emitRoundedRect(track, track_h * 0.5, design_tokens.withOpacity(t.surface_control, opacity));
        try self.emitHairline(track, track_h * 0.5, design_tokens.withOpacity(t.border_hairline, opacity));
        const fill_w = track.w * f;
        if (fill_w > 1.0) {
            const fill_color = if (disabled) t.text_disabled else t.accent_primary;
            try self.emitRoundedRect(.{ .x = track.x, .y = track.y, .w = fill_w, .h = track.h }, track_h * 0.5, fill_color);
        }

        const thumb_d: f32 = 16.0;
        const tx = track.x + fill_w;
        const ty = track.y + track.h * 0.5;
        const halo_alpha: f32 = if (flags.pressed) 0.28 else if (flags.hovered) 0.16 else 0.0;
        if (halo_alpha > 0.0) {
            const halo_d = thumb_d + 12.0;
            try self.emitRoundedRect(.{ .x = tx - halo_d * 0.5, .y = ty - halo_d * 0.5, .w = halo_d, .h = halo_d }, halo_d * 0.5, design_tokens.withOpacity(t.accent_primary, halo_alpha));
        }
        const thumb = Rect{ .x = tx - thumb_d * 0.5, .y = ty - thumb_d * 0.5, .w = thumb_d, .h = thumb_d };
        try self.emitRoundedRect(thumb, thumb_d * 0.5, design_tokens.withOpacity(t.control_thumb, opacity));
        const ring = if (flags.hovered or flags.pressed) t.accent_primary else t.border_strong;
        try self.emitHairline(thumb, thumb_d * 0.5, design_tokens.withOpacity(ring, opacity));
    }

    fn emitColorbar(self: *StudioOverlay, r: Rect, radius: f32) !void {
        if (r.w <= 0.0 or r.h <= 0.0) return;
        const params = [4]f32{ r.w * 0.5, r.h * 0.5, radius, 2.0 };
        try self.emitQuad(
            r.x,
            r.y,
            r.x + r.w,
            r.y + r.h,
            .{ 0.0, 0.0 },
            .{ 1.0, 1.0 },
            .{ 1.0, 1.0, 1.0, 1.0 },
            params,
        );
    }

    fn emitSolidRect(self: *StudioOverlay, r: Rect, color: [4]f32) !void {
        try self.emitQuad(
            r.x,
            r.y,
            r.x + r.w,
            r.y + r.h,
            .{ 0.0, 0.0 },
            .{ 0.0, 0.0 },
            color,
            .{ 0.0, 0.0, 0.0, 3.0 },
        );
    }

    fn emitOrientedLine(self: *StudioOverlay, lx0: f32, ly0: f32, lx1: f32, ly1: f32, logical_thickness: f32, color: [4]f32) !void {
        const s = self.frame_scale;
        const x0 = lx0 * s;
        const y0 = ly0 * s;
        const x1 = lx1 * s;
        const y1 = ly1 * s;
        const thickness = logical_thickness * s;
        const dx = x1 - x0;
        const dy = y1 - y0;
        const len = @sqrt(dx * dx + dy * dy);
        if (len < 0.5) return;

        const half_t = thickness * 0.5;
        const nx = (-dy / len) * half_t;
        const ny = (dx / len) * half_t;
        const params = [4]f32{ 0.0, 0.0, 0.0, 3.0 };

        const v0 = UiVertex{ .pos_px = .{ x0 + nx, y0 + ny }, .uv = .{ 0.0, 0.0 }, .color = color, .params = params };
        const v1 = UiVertex{ .pos_px = .{ x1 + nx, y1 + ny }, .uv = .{ 1.0, 0.0 }, .color = color, .params = params };
        const v2 = UiVertex{ .pos_px = .{ x1 - nx, y1 - ny }, .uv = .{ 1.0, 1.0 }, .color = color, .params = params };
        const v3 = UiVertex{ .pos_px = .{ x0 - nx, y0 - ny }, .uv = .{ 0.0, 1.0 }, .color = color, .params = params };

        try self.vertices.appendSlice(self.gpa, &.{ v0, v1, v2, v0, v2, v3 });
    }

    /// Quad from logical coordinates: position and the `params` half width,
    /// half height and radius are multiplied by `frame_scale`, and so is the
    /// uv of a shadow (mode 6, pixel offsets). Other uvs are normalized.
    fn emitQuad(
        self: *StudioOverlay,
        x0: f32,
        y0: f32,
        x1: f32,
        y1: f32,
        uv0: [2]f32,
        uv1: [2]f32,
        color: [4]f32,
        params: [4]f32,
    ) !void {
        const s = self.frame_scale;
        const px_params = [4]f32{ params[0] * s, params[1] * s, params[2] * s, params[3] };
        const uv_s: f32 = if (params[3] == mode_shadow) s else 1.0;
        try self.emitQuadPx(
            x0 * s,
            y0 * s,
            x1 * s,
            y1 * s,
            .{ uv0[0] * uv_s, uv0[1] * uv_s },
            .{ uv1[0] * uv_s, uv1[1] * uv_s },
            color,
            px_params,
        );
    }

    /// Quad already in physical pixels.
    fn emitQuadPx(
        self: *StudioOverlay,
        x0: f32,
        y0: f32,
        x1: f32,
        y1: f32,
        uv0: [2]f32,
        uv1: [2]f32,
        color: [4]f32,
        params: [4]f32,
    ) !void {
        const tl = UiVertex{ .pos_px = .{ x0, y0 }, .uv = .{ uv0[0], uv0[1] }, .color = color, .params = params };
        const tr = UiVertex{ .pos_px = .{ x1, y0 }, .uv = .{ uv1[0], uv0[1] }, .color = color, .params = params };
        const br = UiVertex{ .pos_px = .{ x1, y1 }, .uv = .{ uv1[0], uv1[1] }, .color = color, .params = params };
        const bl = UiVertex{ .pos_px = .{ x0, y1 }, .uv = .{ uv0[0], uv1[1] }, .color = color, .params = params };
        try self.vertices.appendSlice(self.gpa, &.{ tl, tr, br, tl, br, bl });
    }

    fn emitTextLeft(
        self: *StudioOverlay,
        x: f32,
        baseline_y: f32,
        text: []const u8,
        px_size: u16,
        color: [4]f32,
        tabular_nums: bool,
    ) !void {
        // Glyphs are rasterized at the physical size and placed in physical
        // pixels (`x` and `baseline_y` are logical).
        const s = self.frame_scale;
        const phys_px = ui_scale.textPx(px_size, s);
        var pen_x = x * s;
        const phys_baseline = baseline_y * s;
        var idx: usize = 0;
        const params = [4]f32{ 0.0, 0.0, 0.0, 1.0 };

        while (idx < text.len) {
            const cp = nextUtf8Codepoint(text, &idx);
            if (cp == '\n' or cp == '\r') continue;

            const gm = try self.atlas.getOrRasterize(cp, phys_px, tabular_nums);
            if (gm.size_px[0] > 0 and gm.size_px[1] > 0) {
                // Whole-pixel glyph origins map atlas texels 1:1 onto the framebuffer
                // (no linear-filter blur from centering fractions, `FR-004`).
                const gx = @round(pen_x + @as(f32, @floatFromInt(gm.bearing_px[0])));
                const gy = @round(phys_baseline - @as(f32, @floatFromInt(gm.bearing_px[1])));
                const gw: f32 = @floatFromInt(gm.size_px[0]);
                const gh: f32 = @floatFromInt(gm.size_px[1]);
                try self.emitQuadPx(gx, gy, gx + gw, gy + gh, gm.uv_min, gm.uv_max, color, params);
            }
            pen_x += gm.advance_px;
        }
    }

    fn emitTextCentered(
        self: *StudioOverlay,
        box: Rect,
        text: []const u8,
        px_size: u16,
        color: [4]f32,
        tabular_nums: bool,
    ) !void {
        const size = try self.measureText(text, px_size, tabular_nums);
        const lm = self.lineMetrics(px_size);
        const start_x = box.x + (box.w - size.width) * 0.5;
        const baseline_y = box.y + box.h * 0.5 + (lm.ascent + lm.descent) * 0.5;
        try self.emitTextLeft(start_x, baseline_y, text, px_size, color, tabular_nums);
    }

    fn emitTextVCenteredLeft(
        self: *StudioOverlay,
        box: Rect,
        pad_left: f32,
        text: []const u8,
        px_size: u16,
        color: [4]f32,
        tabular_nums: bool,
    ) !void {
        const lm = self.lineMetrics(px_size);
        const baseline_y = box.y + box.h * 0.5 + (lm.ascent + lm.descent) * 0.5;
        try self.emitTextLeft(box.x + pad_left, baseline_y, text, px_size, color, tabular_nums);
    }

    // -----------------------------------------------------------------------
    // Section Emitters
    // -----------------------------------------------------------------------

    fn emitToolbar(self: *StudioOverlay, layout: Layout, state: UiSnapshotState) !void {
        const t = self.tok;
        const bar = layout.toolbar;
        // A full-width bar (an SDF rect with no rounding, like the panels' cards).
        try self.emitRoundedRect(bar, 0.0, t.surface_card);
        // The middle group in one box (`contracts/screen-layout.md` 2.3).
        const box = toolbarViewBox(bar);
        try self.emitHairline(box, 6.0, t.border_hairline);
        for (toolbar_buttons, 0..) |btn, idx| {
            if (idx > 0 and toolbar_buttons[idx - 1].group != btn.group) {
                try self.emitThinRect(toolbarSeparatorRect(bar, idx), t.border_hairline);
            }
            const r = toolbarButtonRect(bar, idx);
            const id = WidgetId.at(.toolbar, idx);
            // The narrow form: the icon only, the label as a tip on hover.
            const label = if (toolbarIconOnly(bar, idx)) "" else btn.label;
            const icon = if (toolbarIconOnly(bar, idx)) btn.compact_icon else btn.icon;
            switch (btn.kind) {
                .theme_dark, .theme_light => {
                    const want: design_tokens.ThemeMode = if (btn.kind == .theme_dark) .dark else .light;
                    try self.emitPillButton(r, id, btn.label, state.display.theme == want, 13);
                },
                // The primary action (the blue).
                .open_export => try self.emitControl(r, id, .accent, .{}, label, icon, 13),
                .open_settings, .open_help => {
                    const active = switch (btn.kind) {
                        .open_settings => self.transient == .settings_card,
                        else => self.transient == .help_card,
                    };
                    try self.emitControl(r, id, .control, .{ .active = active }, "", btn.icon, 13);
                },
                else => {
                    const active = btn.kind == .open_file and self.file_picker_open and self.picker_mode == .open_file and !self.picker_for_open_folder;
                    // ［開く］: the folder icon before the text; the others text only.
                    try self.emitControl(r, id, .control, .{ .active = active }, label, icon, 13);
                },
            }
        }
    }

    fn emitWelcomeCard(self: *StudioOverlay, layout: Layout) !void {
        const t = self.tok;
        const g = welcomeGeo(layout.shell.scene_visible);
        try self.emitCard(g.card, t.radius_lg);
        try self.emitCenteredLines(g.heading, welcome_heading_text, welcome_heading_px, welcome_heading_line_h, t.text_primary);
        try self.emitCenteredLines(g.note, welcome_note_text, welcome_note_px, welcome_note_line_h, t.text_secondary);
        for (welcome_exts, g.badges) |ext, r| {
            try self.emitRoundedRect(r, t.radius_sm, t.surface_control);
            try self.emitHairline(r, t.radius_sm, t.border_hairline);
            try self.emitTextCentered(r, ext, 12, t.text_secondary, false);
        }
    }

    /// `text` wrapped to `box.w`, each line centered, `line_h` apart from the top of `box`.
    fn emitCenteredLines(self: *StudioOverlay, box: Rect, text: []const u8, px: u16, line_h: f32, color: [4]f32) !void {
        var lines: [welcome_max_lines][]const u8 = undefined;
        const n = wrapByEstimate(text, px, box.w, &lines);
        for (lines[0..n], 0..) |line, li| {
            const r = Rect{ .x = box.x, .y = box.y + @as(f32, @floatFromInt(li)) * line_h, .w = box.w, .h = line_h };
            try self.emitTextCentered(r, line, px, color, false);
        }
    }

    /// Colorbar legend over the 3D view: the scalar name, the bar (10 high),
    /// the minimum at the left and the maximum at the right.
    fn emitLegend(self: *StudioOverlay, r: Rect, state: UiSnapshotState) !void {
        const t = self.tok;
        try self.emitRoundedRect(r, t.radius_sm, design_tokens.withOpacity(t.surface_card, 0.88));
        try self.emitHairline(r, t.radius_sm, t.border_hairline);
        const inner = Rect{ .x = r.x + 8.0, .y = r.y, .w = r.w - 16.0, .h = r.h };
        var name_buf: [160]u8 = undefined;
        var name_trunc: [160]u8 = undefined;
        const name = scalarChoiceLabel(&name_buf, state, state.active_scalar_idx);
        const shown = try truncateRightUtf8(self, name, inner.w, 11, false, &name_trunc);
        try self.emitTextVCenteredLeft(.{ .x = inner.x, .y = r.y + 4.0, .w = inner.w, .h = 16.0 }, 0.0, shown, 11, t.text_primary, false);
        try self.emitColorbarHorizontal(.{ .x = inner.x, .y = r.y + 22.0, .w = inner.w, .h = 10.0 });
        var s_min = if (std.math.isFinite(state.scalar_min)) state.scalar_min else 0.0;
        var s_max = if (std.math.isFinite(state.scalar_max)) state.scalar_max else 1.0;
        if (s_max < s_min) std.mem.swap(f32, &s_min, &s_max);
        var min_buf: [32]u8 = undefined;
        var max_buf: [32]u8 = undefined;
        const range = Rect{ .x = inner.x, .y = r.y + 36.0, .w = inner.w, .h = 16.0 };
        try self.emitTextVCenteredLeft(range, 0.0, formatScalarTick(&min_buf, s_min), 11, t.text_secondary, true);
        const max_str = formatScalarTick(&max_buf, s_max);
        const max_w = (try self.measureText(max_str, 11, true)).width;
        try self.emitTextVCenteredLeft(.{ .x = range.x + range.w - max_w, .y = range.y, .w = max_w, .h = range.h }, 0.0, max_str, 11, t.text_secondary, true);
    }

    fn emitGizmo(self: *StudioOverlay, layout: Layout, state: UiSnapshotState) !void {
        const t = self.tok;
        const bg = layout.gizmo_box;
        try self.emitRoundedRect(bg, bg.w * 0.5, design_tokens.withOpacity(t.surface_card, 0.8));
        try self.emitHairline(bg, bg.w * 0.5, t.border_hairline);

        const projected = projectGizmoAxes(layout.gizmo_center, state.cam_basis);
        for (projected) |item| {
            const color = axisColor(t, item.preset);
            try self.emitOrientedLine(
                layout.gizmo_center[0],
                layout.gizmo_center[1],
                item.tip_x,
                item.tip_y,
                2.8,
                color,
            );
            const badge = Rect{
                .x = item.tip_x - 9.0,
                .y = item.tip_y - 9.0,
                .w = 18.0,
                .h = 18.0,
            };
            const id = WidgetId.at(.gizmo, @intFromEnum(item.preset));
            const hovered = self.hover_id.eql(id) or self.pressed_id.eql(id);
            if (hovered) {
                const halo = Rect{ .x = badge.x - 4.0, .y = badge.y - 4.0, .w = badge.w + 8.0, .h = badge.h + 8.0 };
                try self.emitRoundedRect(halo, halo.w * 0.5, design_tokens.withOpacity(color, 0.30));
            }
            try self.emitRoundedRect(badge, 9.0, color);
            try self.emitTextCentered(badge, item.label, 11, t.text_on_accent, false);
        }
    }

    fn emitTimelineBar(self: *StudioOverlay, layout: Layout, state: UiSnapshotState) !void {
        const t = self.tok;
        const bar = layout.timeline_bar;
        try self.emitCard(bar, t.radius_lg);

        try self.emitControl(timelineBtnRect(bar, 0), WidgetId.at(.timeline_btn, 0), .control, .{}, "", .step_backward, 12);
        const compact = timelineCompact(bar);
        try self.emitControl(
            timelineBtnRect(bar, 1),
            WidgetId.at(.timeline_btn, 1),
            .control,
            .{ .active = state.is_playing },
            if (compact) "" else if (state.is_playing) "一時停止" else "再生",
            if (state.is_playing) .pause else .play,
            12,
        );
        try self.emitControl(timelineBtnRect(bar, 2), WidgetId.at(.timeline_btn, 2), .control, .{}, "", .step_forward, 12);
        try self.emitPillButton(timelineBtnRect(bar, 3), WidgetId.at(.timeline_btn, 3), "ループ", state.loop_enabled, 12);

        const fps_val = if (std.math.isFinite(state.fps) and state.fps > 0.0) state.fps else 30.0;
        var fps_buf: [24]u8 = undefined;
        const fps_str = std.fmt.bufPrint(&fps_buf, "{d} fps", .{@as(u32, @intFromFloat(@round(fps_val)))}) catch "30 fps";
        try self.emitPillButton(timelineBtnRect(bar, fps_btn_index), WidgetId.at(.timeline_btn, fps_btn_index), fps_str, self.fps_popup_open, 12);

        // Counter with the active time variable name (FR-013).
        const total = @max(@as(u32, 1), state.total_steps);
        const cur_idx = @min(state.step_index, total - 1);
        const t_val = if (std.math.isFinite(state.step_time)) state.step_time else 0.0;
        const axis_name = activeTimeAxisName(state);
        var counter_buf: [96]u8 = undefined;
        const counter_str = std.fmt.bufPrint(&counter_buf, "{d:0>3} / {d:0>3}  {s}={d:.2}", .{ cur_idx + 1, total, axis_name, t_val }) catch "001 / 001";
        var counter_trunc: [96]u8 = undefined;
        try self.emitHelpMark(fpsHelpRect(bar), .playback_fps);
        const fps_help = fpsHelpRect(bar);
        // Right of the buttons, or (compact) the row under them; cut at the right as before.
        const row = timelineCounterRowRect(bar);
        const counter_max_w = if (compact) row.w else @max(40.0, bar.x + bar.w - 16.0 - (fps_help.x + fps_help.w + 12.0));
        const counter_shown = try truncateRightUtf8(self, counter_str, counter_max_w, 13, true, &counter_trunc);
        const counter_size = try self.measureText(counter_shown, 13, true);
        const counter_box = Rect{
            .x = bar.x + bar.w - 16.0 - counter_size.width,
            .y = if (compact) row.y else bar.y + 8.0,
            .w = counter_size.width,
            .h = if (compact) row.h else 26.0,
        };
        try self.emitTextVCenteredLeft(counter_box, 0.0, counter_shown, 13, t.text_primary, true);

        const scrub = timelineScrubRect(bar);
        const frac = if (total > 1)
            @as(f32, @floatFromInt(cur_idx)) / @as(f32, @floatFromInt(total - 1))
        else
            0.0;
        const slider_box = Rect{ .x = scrub.x, .y = scrub.y + scrub.h * 0.5 - panel_slider_h * 0.5, .w = scrub.w, .h = panel_slider_h };
        try self.emitSlider(slider_box, .{ .kind = .timeline_scrub }, frac, false);
    }

    /// YouTube-style FPS menu above the fps button; the current rate is checked.
    fn emitFpsPopup(self: *StudioOverlay, layout: Layout, state: UiSnapshotState) !void {
        const t = self.tok;
        const pop = fpsPopupRect(layout);
        try self.emitCardStyled(pop, t.radius_md, t.surface_modal, t.shadow_card);
        const cur_fps = if (std.math.isFinite(state.fps) and state.fps > 0.0) state.fps else 30.0;
        for (fps_popup_presets, 0..) |preset_fps, i| {
            var label_buf: [24]u8 = undefined;
            const label = std.fmt.bufPrint(&label_buf, "{d} fps", .{@as(u32, @intFromFloat(preset_fps))}) catch "fps";
            const active = @abs(cur_fps - preset_fps) < 0.5;
            try self.emitListRow(fpsOptionRect(pop, i), WidgetId.at(.fps_option, i), i, label, active);
        }
    }

    fn emitDisplayCard(self: *StudioOverlay, layout: Layout, state: UiSnapshotState) !void {
        const t = self.tok;
        const c = layout.display_section;
        const disp = state.display;
        try self.emitCard(c, t.radius_lg);

        try self.emitTextVCenteredLeft(.{ .x = c.x, .y = c.y + 8.0, .w = c.w, .h = 24.0 }, panel_pad, "表示設定", 15, t.text_primary, false);

        try self.emitPanelLabel(c, 36.0, "表現モード");
        for (representation_modes, 0..) |mode, i| {
            try self.emitControl(
                displayReprRect(c, i),
                WidgetId.at(.repr, i),
                .control,
                .{ .active = disp.representation == mode },
                representation_labels[i],
                representation_icons[i],
                12,
            );
        }

        try self.emitPanelLabel(c, 94.0, "背景");
        for (background_presets, 0..) |preset, i| {
            const r = displayBgRect(c, i);
            try self.emitControl(r, WidgetId.at(.bg_preset, i), .control, .{ .active = disp.bg_preset == preset }, background_labels[i], null, 11);
            // Color swatch of the preset under the current theme.
            if (preset.rgb(disp.theme)) |rgb| {
                const sw = Rect{ .x = r.x + r.w * 0.5 - 7.0, .y = r.y + r.h - 6.0, .w = 14.0, .h = 3.0 };
                try self.emitRoundedRect(sw, 1.5, .{ rgb[0], rgb[1], rgb[2], 1.0 });
            }
        }

        var p_buf: [48]u8 = undefined;
        const p_label = std.fmt.bufPrint(&p_buf, "粒子サイズ: {d:.0} px", .{disp.point_size_px}) catch "粒子サイズ";
        try self.emitPanelLabel(c, 152.0, p_label);
        try self.emitSlider(displayPointSliderRect(c), .{ .kind = .point_slider }, pointSizeFraction(disp.point_size_px), false);

        var l_buf: [64]u8 = undefined;
        const l_label = if (state.wide_lines_supported)
            std.fmt.bufPrint(&l_buf, "線幅: {d:.1} px", .{disp.line_width_px}) catch "線幅"
        else
            "線幅: このGPUでは 1 px 固定";
        try self.emitPanelLabel(c, 198.0, l_label);
        try self.emitSlider(displayLineSliderRect(c), .{ .kind = .line_slider }, lineWidthFraction(disp.line_width_px), !state.wide_lines_supported);

        const theme_r = displayThemeRect(c, 0);
        try self.emitTextVCenteredLeft(.{ .x = c.x, .y = theme_r.y, .w = c.w, .h = theme_r.h }, panel_pad, "テーマ", 12, t.text_secondary, false);
        const theme_labels = [_][]const u8{ "ダーク", "ライト" };
        const theme_modes = [_]design_tokens.ThemeMode{ .dark, .light };
        for (theme_labels, 0..) |lbl, k| {
            try self.emitPillButton(displayThemeRect(c, k), WidgetId.at(.theme_choice, k), lbl, disp.theme == theme_modes[k], 12);
        }
    }

    fn emitPanelLabel(self: *StudioOverlay, card: Rect, offset_y: f32, text: []const u8) !void {
        const box = Rect{ .x = card.x, .y = card.y + offset_y, .w = card.w, .h = panel_label_h };
        try self.emitTextVCenteredLeft(box, panel_pad, text, 12, self.tok.text_secondary, false);
    }

    /// Selectable list row (role `.row`): alternate tint, hover / press layer,
    /// and a check icon + accent border when active.
    fn emitListRow(self: *StudioOverlay, r: Rect, id: WidgetId, row: usize, label: []const u8, active: bool) !void {
        const t = self.tok;
        if (row % 2 == 1 and !active) try self.emitRoundedRect(r, t.radius_sm, t.surface_row_alt);
        const style = design_tokens.widgetStyleFlags(t, .row, self.widgetFlags(id, .{ .active = active }));
        const box = Rect{ .x = r.x, .y = r.y + style.offset_y_px, .w = r.w, .h = r.h };
        try self.emitRoundedRect(box, t.radius_sm, style.container);
        try self.emitHairline(box, t.radius_sm, style.border);
        const icon_size: f32 = 14.0;
        if (active) try self.emitIconAA(.check, box.x + 6.0 + icon_size * 0.5, box.y + box.h * 0.5, icon_size, t.accent_primary);
        var trunc: [160]u8 = undefined;
        const shown = try truncateRightUtf8(self, label, box.w - 32.0, 12, false, &trunc);
        try self.emitTextVCenteredLeft(box, 6.0 + icon_size + 6.0, shown, 12, style.content, false);
    }

    /// Small "first-last / total" hint under a scrolled list.
    fn emitScrollHint(self: *StudioOverlay, list: Rect, first: usize, total: usize, rows: usize) !void {
        if (total <= rows) return;
        var buf: [32]u8 = undefined;
        const hint = std.fmt.bufPrint(&buf, "{d}-{d} / {d}", .{ first + 1, @min(total, first + rows), total }) catch return;
        const sz = try self.measureText(hint, 11, true);
        const box = Rect{ .x = list.x + list.w - sz.width - 4.0, .y = list.y - panel_label_h, .w = sz.width, .h = panel_label_h };
        try self.emitTextVCenteredLeft(box, 0.0, hint, 11, self.tok.text_secondary, true);
    }

    fn emitToast(self: *StudioOverlay, layout: Layout, toast: []const u8) !void {
        const t = self.tok;
        const box = layout.toast_box;
        try self.emitCardStyled(box, box.h * 0.5, t.surface_modal, t.shadow_card);
        var buf: [160]u8 = undefined;
        const msg = try truncateRightUtf8(self, toast, box.w - 24.0, 13, false, &buf);
        try self.emitTextCentered(box, msg, 13, t.accent_primary, false);
    }

    fn emitHudCaption(self: *StudioOverlay, state: UiSnapshotState) !void {
        var buf: [192]u8 = undefined;
        const label = if (state.has_dataset and state.dataset_label.len > 0) state.dataset_label else "P3 Viewer";
        const caption = if (state.has_dataset and state.total_steps > 1) blk: {
            const total = state.total_steps;
            const cur = @min(state.step_index, total - 1) + 1;
            const t_val = if (std.math.isFinite(state.step_time)) state.step_time else 0.0;
            break :blk std.fmt.bufPrint(&buf, "{s}  [{d:0>3}/{d:0>3} t={d:.2}]", .{ label, cur, total, t_val }) catch label;
        } else label;

        var trunc_buf: [192]u8 = undefined;
        const max_w = @max(140.0, @as(f32, @floatFromInt(@max(state.width, 1))) / self.frame_scale * 0.55);
        const shown = try truncateRightUtf8(self, caption, max_w, 14, true, &trunc_buf);
        const text_sz = try self.measureText(shown, 14, true);

        const pill = Rect{
            .x = 16.0,
            .y = 16.0,
            .w = text_sz.width + 24.0,
            .h = 32.0,
        };
        try self.emitCard(pill, self.tok.radius_lg);
        try self.emitTextVCenteredLeft(pill, 12.0, shown, 14, self.tok.text_primary, true);
    }

    /// Shared modal chrome: full-screen scrim, modal card (shadow, fill,
    /// hairline), title, top-right `×`, and footer ［閉じる］. Hit-testing the
    /// same rects is done by `hitTestPicker` (`modalCloseXRect`,
    /// `pickerCloseRect`, outside = `.none`).
    fn emitModalFrame(self: *StudioOverlay, layout: Layout, card: Rect, title: []const u8) !void {
        try self.emitModalFrameWithClose(layout, card, title, pickerCloseRect(card));
    }

    /// `emitModalFrame` with the footer ［閉じる］ at `close_r` (the export
    /// settings modal's compact form has its own).
    fn emitModalFrameWithClose(self: *StudioOverlay, layout: Layout, card: Rect, title: []const u8, close_r: Rect) !void {
        const t = self.tok;
        try self.emitSolidRect(.{ .x = 0.0, .y = 0.0, .w = layout.screen_w, .h = layout.screen_h }, t.scrim);
        try self.emitCardStyled(card, t.radius_lg, t.surface_modal, t.shadow_modal);
        try self.emitTextVCenteredLeft(.{ .x = card.x, .y = card.y + 12.0, .w = card.w - 60.0, .h = 28.0 }, 16.0, title, 16, t.text_primary, false);
        try self.emitControl(modalCloseXRect(card), .{ .kind = .modal_close_x }, .icon_button, .{}, "", .close, 12);
        try self.emitControl(close_r, .{ .kind = .modal_close_btn }, .control, .{}, "閉じる", null, 13);
    }

    /// Export settings modal (`contracts/screen-layout.md` 7, FR-031): the
    /// heading, the tabs and the formats of the tab, 「動き」, 「大きさ」, the
    /// settings rows, 「オーバーレイ表示」, 「保存先・ファイル名」 and the footer.
    fn emitExportModal(self: *StudioOverlay, layout: Layout, state: UiSnapshotState) !void {
        const t = self.tok;
        const c = layout.export_card;
        const m = exportCardMetrics(c);
        const s = self.export_settings;
        const prev_layer = self.part_layer;
        self.part_layer = .modal;
        defer self.part_layer = prev_layer;

        // Heading band: the export mark, 「書き出し設定」, `×`.
        try self.emitSolidRect(.{ .x = 0.0, .y = 0.0, .w = layout.screen_w, .h = layout.screen_h }, t.scrim);
        try self.emitCardStyled(c, t.radius_lg, t.surface_modal, t.shadow_modal);
        try self.emitIconAA(.export_file, c.x + 16.0 + 9.0, c.y + m.header_h * 0.5, 18.0, t.text_primary);
        try self.emitTextVCenteredLeft(.{ .x = c.x + 16.0 + 26.0, .y = c.y, .w = c.w - 16.0 - 26.0 - 60.0, .h = m.header_h }, 0.0, "書き出し設定", 16, t.text_primary, false);
        try self.emitControl(exportCloseXRect(c), .{ .kind = .modal_close_x }, .icon_button, .{}, "", .close, 12);

        // 「出力タイプ＆形式」: the tabs in one box, then the formats of the tab.
        try self.emitExportHeading(exportHeadingRect(c, 0), "出力タイプ＆形式", .export_output_type);
        const tab = ExportTab.ofFormat(s.format);
        const tabs_box = exportInnerRect(c, m.tabs_y, m.ctrl_h);
        try self.emitRoundedRect(tabs_box, 6.0, t.surface_control);
        for (export_tab_labels, 0..) |label, k| {
            const r = exportTabRect(c, k);
            const id = WidgetId.at(.export_tab, k);
            if (@intFromEnum(tab) == k) {
                // The chosen tab: the accent face, no hover layer.
                try self.recordPart(r, id, false);
                try self.emitRoundedRect(r, 6.0, t.accent_primary);
                try self.emitTextCentered(r, label, 13, t.text_on_accent, false);
            } else {
                try self.emitControl(r, id, .row, .{}, label, null, 13);
            }
            if (k > 0) try self.emitThinRect(.{ .x = r.x, .y = r.y + 6.0, .w = 1.0, .h = r.h - 12.0 }, t.border_hairline);
        }
        try self.emitHairline(tabs_box, 6.0, t.border_hairline);
        try self.emitExportRowLabel(c, exportRowCtrlRect(c, m.format_y), "形式");
        for (export_formats, 0..) |f, i| {
            if (ExportTab.ofFormat(f) != tab) continue;
            try self.emitPillButton(exportFormatRect(c, i), WidgetId.at(.export_format, i), export_format_labels[i], s.format == f, 12);
        }

        // 「動き」: the effective choice only; a note for still images.
        const anim_row = exportAnimRowRect(c);
        try self.emitExportRowLabelHelp(c, anim_row, "動き", .export_motion);
        if (s.format.kind() == .still) {
            try self.emitTextVCenteredLeft(anim_row, 0.0, "静止画は、今のステップを 1 枚書き出します", 12, t.text_secondary, false);
        } else {
            const shown = effectiveAnimMode(s.anim_choice, state.total_steps);
            for (gui_anim_labels, 0..) |label, k| {
                const mode: GuiAnimMode = @enumFromInt(k);
                const flags = design_tokens.StateFlags{ .active = mode == shown, .disabled = !mode.selectable(state.total_steps) };
                try self.emitControl(exportAnimRect(c, k), WidgetId.at(.export_anim_mode, k), .control, flags, label, null, 12);
            }
        }

        // 「大きさ」 in two lines: the chosen one only.
        try self.emitExportRowLabelHelp(c, exportSizeRect(c, 0), "大きさ", .export_size);
        var size_buf: [64]u8 = undefined;
        for (std.enums.values(ExportSizeChoice), 0..) |choice, k| {
            const label = self.exportSizeChoiceText(&size_buf, choice, state);
            try self.emitPillButton(exportSizeRect(c, k), WidgetId.at(.export_size_choice, k), label, s.size_choice == choice, 12);
        }
        if (s.size_choice == .custom) try self.emitExportCustomSize(c);

        // Settings rows of the chosen format.
        const sections = exportSectionsFor(s.format);
        if (sections.len == 0) {
            try self.emitTextVCenteredLeft(exportSectionCtrlRect(c, 0), 0.0, "PPM（Binary P6）には設定項目がありません", 12, t.text_secondary, false);
        }
        for (sections, 0..) |sec, i| {
            try self.emitExportSection(exportSectionCard(c, s.format, i), sec, i);
        }
        if (exportCodecWarning(s)) |warning| {
            try self.emitWarningLines(exportWarningRect(c), warning, t.status_warning);
        } else if (s.format == .webm) {
            try self.emitWarningLines(exportWarningRect(c), "WebM では VP9・AV1 だけを選べます", t.text_secondary);
        }

        // 「オーバーレイ表示」: what the export draws over the 3D view (`EXP-005`).
        try self.emitExportHeading(exportHeadingRect(c, 1), "オーバーレイ表示", .export_overlays);
        const hud_on = [_]bool{ s.hud.colorbar, s.hud.gizmo, s.hud.info };
        for (export_hud_labels, 0..) |label, k| {
            try self.emitExportCheckBox(exportHudToggleRect(c, k), WidgetId.at(.export_hud_toggle, k), label, hud_on[k]);
        }

        // 「保存先・ファイル名」: the file name (the extension right of it), then the folder.
        try self.emitExportHeading(exportHeadingRect(c, 2), "保存先・ファイル名", null);
        const name_r = exportNameFieldRect(c);
        try self.emitExportRowLabel(c, name_r, "ファイル名");
        const name_id = WidgetId{ .kind = .export_name_field };
        try self.recordPart(name_r, name_id, false);
        const name_focused = self.export_text_focus == .name;
        const name_border = if (name_focused)
            t.accent_primary
        else if (self.hover_id.eql(name_id))
            t.border_strong
        else
            t.border_hairline;
        try self.emitRoundedRect(name_r, t.radius_md, t.surface_canvas);
        try self.emitHairline(name_r, t.radius_md, name_border);
        const name = self.export_file_name.items;
        const ext = exportExtensionHint(name, s.format);
        var name_buf: [512]u8 = undefined;
        const name_shown = try truncateLeftUtf8(self, name, @max(name_r.w - 24.0, 20.0), 13, false, &name_buf);
        if (name.len == 0 and !name_focused) {
            try self.emitTextVCenteredLeft(name_r, 10.0, "ファイル名を入力（拡張子は自動で付きます）", 13, t.text_disabled, false);
        } else {
            const name_w = (try self.measureText(name_shown, 13, false)).width;
            try self.emitTextVCenteredLeft(name_r, 10.0, name_shown, 13, t.text_primary, false);
            if (name_focused) {
                try self.emitThinRect(.{ .x = name_r.x + 10.0 + name_w + 1.0, .y = name_r.y + 7.0, .w = 1.5, .h = name_r.h - 14.0 }, t.accent_primary);
            }
        }
        try self.emitTextVCenteredLeft(exportExtRect(c), 0.0, ext, 13, t.text_secondary, false);

        const dir_r = exportDirFieldRect(c);
        try self.emitExportRowLabel(c, dir_r, "保存先フォルダ");
        try self.emitRoundedRect(dir_r, t.radius_md, t.surface_canvas);
        try self.emitHairline(dir_r, t.radius_md, t.border_hairline);
        var dir_buf: [512]u8 = undefined;
        const dir_text = if (self.export_dir.items.len > 0) self.export_dir.items else ".";
        const dir_shown = try truncateLeftUtf8(self, dir_text, dir_r.w - 20.0, 12, false, &dir_buf);
        try self.emitTextVCenteredLeft(dir_r, 10.0, dir_shown, 12, t.text_primary, false);
        try self.emitControl(exportPickFolderRect(c), .{ .kind = .export_pick_folder }, .control, .{}, "フォルダを選択", .folder_open, 12);

        // Footer: the output path, then ［閉じる］［書き出し］.
        var preview_buf: [640]u8 = undefined;
        const sep: []const u8 = if (dir_text.len == 0 or dir_text[dir_text.len - 1] == '/' or dir_text[dir_text.len - 1] == '\\')
            ""
        else
            std.fs.path.sep_str;
        const preview = std.fmt.bufPrint(&preview_buf, "{s}{s}{s}{s}", .{ dir_text, sep, name, ext }) catch dir_text;
        var preview_trunc: [640]u8 = undefined;
        const path_r = exportPathRect(c);
        const preview_shown = try truncateLeftUtf8(self, preview, path_r.w, 12, false, &preview_trunc);
        try self.emitTextVCenteredLeft(path_r, 0.0, preview_shown, 12, t.text_secondary, false);
        try self.emitControl(exportFooterCloseRect(c), .{ .kind = .modal_close_btn }, .control, .{}, "閉じる", null, 13);
        try self.emitControl(exportSubmitRect(c), .{ .kind = .export_submit }, .accent, .{ .disabled = name.len == 0 }, "書き出し", .export_file, 13);
    }

    /// Heading of a group of the export modal (13px, `text_primary`).
    /// With `topic`, its 「?」 4 right of the text.
    fn emitExportHeading(self: *StudioOverlay, r: Rect, text: []const u8, topic: ?help_texts.HelpTopic) !void {
        try self.emitTextVCenteredLeft(r, 0.0, text, 13, self.tok.text_primary, false);
        if (topic) |tp| try self.emitExportHelpMark(r, text, 13, tp);
    }

    /// Check box of 「オーバーレイ表示」: an 18 box with the mark while `on`,
    /// the text 8 to its right (12px).
    fn emitExportCheckBox(self: *StudioOverlay, r: Rect, id: WidgetId, label: []const u8, on: bool) !void {
        const t = self.tok;
        try self.recordPart(r, id, false);
        const box = Rect{ .x = r.x, .y = r.y + (r.h - 18.0) * 0.5, .w = 18.0, .h = 18.0 };
        const border = if (self.hover_id.eql(id)) t.border_strong else t.border_hairline;
        if (on) {
            try self.emitRoundedRect(box, 4.0, t.accent_primary);
            try self.emitIconAA(.check, box.x + 9.0, box.y + 9.0, 14.0, t.text_on_accent);
        } else {
            try self.emitRoundedRect(box, 4.0, t.surface_canvas);
            try self.emitHairline(box, 4.0, border);
        }
        try self.emitTextVCenteredLeft(.{ .x = box.x + 18.0 + 8.0, .y = r.y, .w = r.w - 26.0, .h = r.h }, 0.0, label, 12, t.text_primary, false);
    }

    /// Box for the H.264 / H.265 warning under the video settings (`EXP-016`).
    /// Two 12px lines (30 high) centered in the row between the codec and CRF
    /// rows, in the control column (`contracts/screen-layout.md` 7.2).
    pub fn exportWarningRect(card: Rect) Rect {
        const m = exportCardMetrics(card);
        const lines_h: f32 = 30.0;
        const row = exportRowCtrlRect(card, m.settings_top + m.row_gap + (m.row_gap - lines_h) * 0.5);
        return .{ .x = row.x, .y = row.y, .w = row.w, .h = lines_h };
    }

    /// 「幅」 field 「×」 「高さ」 field 「px」 and the range, right of 「その他」.
    fn emitExportCustomSize(self: *StudioOverlay, c: Rect) !void {
        const t = self.tok;
        try self.emitTextVCenteredLeft(exportCustomPartRect(c, .width_label), 0.0, "幅", 12, t.text_secondary, false);
        try self.emitTextCentered(exportCustomPartRect(c, .times), "×", 12, t.text_secondary, false);
        try self.emitTextVCenteredLeft(exportCustomPartRect(c, .height_label), 0.0, "高さ", 12, t.text_secondary, false);
        try self.emitTextVCenteredLeft(exportCustomPartRect(c, .px), 0.0, "px", 11, t.text_secondary, false);
        try self.emitTextVCenteredLeft(exportCustomPartRect(c, .range), 0.0, export_size_range_text, 11, t.text_secondary, false);
        for ([_]ExportCustomPart{ .width_field, .height_field }, 0..) |part, k| {
            const r = exportCustomPartRect(c, part);
            const id = WidgetId.at(.export_size_field, k);
            try self.recordPart(r, id, false);
            const focused = self.export_text_focus == sizeFieldFocus(k);
            const border = if (focused) t.accent_primary else if (self.hover_id.eql(id)) t.border_strong else t.border_hairline;
            try self.emitRoundedRect(r, t.radius_md, t.surface_canvas);
            try self.emitHairline(r, t.radius_md, border);
            var buf: [16]u8 = undefined;
            const text = self.exportSizeFieldText(&buf, k);
            const text_w = (try self.measureText(text, 13, true)).width;
            const right = r.x + r.w - 8.0;
            const box = Rect{ .x = right - text_w, .y = r.y, .w = text_w, .h = r.h };
            const selected = focused and self.size_edit_selected and text.len > 0;
            if (selected) {
                // Reverse video for the selected value.
                try self.emitRoundedRect(.{ .x = box.x - 2.0, .y = r.y + 6.0, .w = text_w + 4.0, .h = r.h - 12.0 }, 2.0, t.accent_primary);
            }
            try self.emitTextVCenteredLeft(box, 0.0, text, 13, if (selected) t.text_on_accent else t.text_primary, true);
            if (focused and !selected) {
                try self.emitThinRect(.{ .x = right + 1.0, .y = r.y + 7.0, .w = 1.5, .h = r.h - 14.0 }, t.accent_primary);
            }
        }
    }

    /// Row label (12px, `text_secondary`) in the label column, vertically
    /// centered on the row whose control is `ctrl`.
    fn emitExportRowLabel(self: *StudioOverlay, card: Rect, ctrl: Rect, text: []const u8) !void {
        try self.emitTextVCenteredLeft(exportRowLabelRect(card, ctrl), 0.0, text, 12, self.tok.text_secondary, false);
    }

    /// `emitExportRowLabel` with the 「?」 of `topic` right of the label.
    fn emitExportRowLabelHelp(self: *StudioOverlay, card: Rect, ctrl: Rect, text: []const u8, topic: help_texts.HelpTopic) !void {
        try self.emitExportRowLabel(card, ctrl, text);
        try self.emitExportHelpMark(exportRowLabelRect(card, ctrl), text, 12, topic);
    }

    /// The 「?」 of `topic` right of `text` (`px`) drawn at the left of `anchor`;
    /// the measured width is kept for hit tests (`exportHelpRect`).
    fn emitExportHelpMark(self: *StudioOverlay, anchor: Rect, text: []const u8, px: u16, topic: help_texts.HelpTopic) !void {
        const k = std.mem.indexOfScalar(help_texts.HelpTopic, &export_help_topics, topic).?;
        self.export_help_text_w[k] = (try self.measureText(text, px, false)).width;
        try self.emitHelpMark(exportHelpMarkRect(anchor, self.export_help_text_w[k]), topic);
    }

    /// Up to two wrapped 12px lines of `text` in `box`.
    fn emitWarningLines(self: *StudioOverlay, box: Rect, text: []const u8, color: [4]f32) !void {
        var lines: [2][]const u8 = undefined;
        const n = wrapByEstimate(text, 12, box.w, &lines);
        for (lines[0..n], 0..) |line, li| {
            const r = Rect{ .x = box.x, .y = box.y + @as(f32, @floatFromInt(li)) * 15.0, .w = box.w, .h = 15.0 };
            try self.emitTextVCenteredLeft(r, 0.0, line, 12, color, false);
        }
    }

    /// Heading row of the export progress card (「書き出し中...」 / 「仕上げ中...」, 18px).
    pub fn exportProgressHeadingRect(card: Rect) Rect {
        return .{ .x = card.x, .y = card.y + 40.0, .w = card.w, .h = 36.0 };
    }

    /// Progress bar track: the card width minus 20px on each side, 6px high.
    pub fn exportProgressBarRect(card: Rect) Rect {
        return .{ .x = card.x + 20.0, .y = card.y + 96.0, .w = card.w - 40.0, .h = export_progress_bar_h };
    }

    /// Row under the bar: the moving mark and, once the total is known,
    /// 「12 / 60 フレーム」 (13px, tabular digits) to its right.
    pub fn exportProgressCountRowRect(card: Rect) Rect {
        return .{ .x = card.x + 20.0, .y = card.y + 118.0, .w = card.w - 40.0, .h = 24.0 };
    }

    /// Scrim and the centered export progress card (EXP-017): heading, bar, and
    /// the moving mark with 「done / total フレーム」. `view == null` is the first
    /// 「書き出し中...」 frame: an empty bar and the mark without the count.
    fn emitExportProgressCard(self: *StudioOverlay, layout: Layout, view: ?ExportProgressView) !void {
        const t = self.tok;
        const c = layout.export_result_card;
        try self.emitSolidRect(.{ .x = 0.0, .y = 0.0, .w = layout.screen_w, .h = layout.screen_h }, t.scrim);
        try self.emitCardStyled(c, t.radius_lg, t.surface_modal, t.shadow_modal);

        const stage: export_config.ExportStage = if (view) |v| v.stage else .frames;
        const heading = switch (stage) {
            .frames => "書き出し中...",
            .finishing => "仕上げ中...",
        };
        try self.emitTextCentered(exportProgressHeadingRect(c), heading, 18, t.text_primary, false);

        const bar = exportProgressBarRect(c);
        const radius = bar.h * 0.5;
        try self.emitRoundedRect(bar, radius, t.surface_control);
        try self.emitHairline(bar, radius, t.border_hairline);
        const fill_w = bar.w * exportProgressRatio(view);
        if (fill_w > 0.0) {
            try self.emitRoundedRect(.{ .x = bar.x, .y = bar.y, .w = fill_w, .h = bar.h }, @min(radius, fill_w * 0.5), t.accent_primary);
        }

        const row = exportProgressCountRowRect(c);
        const cy = row.y + row.h * 0.5;
        const v = view orelse {
            try self.emitExportSpinner(row.x + row.w * 0.5, cy, 0, t.text_secondary);
            return;
        };
        var buf: [64]u8 = undefined;
        const text = std.fmt.bufPrint(&buf, "{d} / {d} フレーム", .{ v.frames_done, v.frames_total }) catch "";
        const text_w = (try self.measureText(text, 13, true)).width;
        const gap: f32 = 8.0;
        const x0 = row.x + (row.w - (export_spinner_d + gap + text_w)) * 0.5;
        try self.emitExportSpinner(x0 + export_spinner_d * 0.5, cy, v.spinner_tick, t.text_secondary);
        const text_box = Rect{ .x = x0 + export_spinner_d + gap, .y = row.y, .w = text_w, .h = row.h };
        try self.emitTextVCenteredLeft(text_box, 0.0, text, 13, t.text_secondary, true);
    }

    /// Filled share of the progress bar: `frames_done / frames_total` (0 without
    /// a total), full while finishing.
    fn exportProgressRatio(view: ?ExportProgressView) f32 {
        const v = view orelse return 0.0;
        if (v.stage == .finishing) return 1.0;
        if (v.frames_total == 0) return 0.0;
        const done: f32 = @floatFromInt(@min(v.frames_done, v.frames_total));
        return done / @as(f32, @floatFromInt(v.frames_total));
    }

    /// Moving mark: 8 short lines on a 16px circle, brightest at `tick % 8`
    /// and fading backward (only `emitOrientedLine`, no shader change).
    fn emitExportSpinner(self: *StudioOverlay, cx: f32, cy: f32, tick: u32, color: [4]f32) !void {
        const r_out = export_spinner_d * 0.5;
        const r_in = r_out * 0.45;
        const n = export_spinner_lines;
        const head = tick % n;
        for (0..n) |j| {
            const jj: u32 = @intCast(j);
            const pos = (head + n - jj) % n;
            const angle = std.math.tau * @as(f32, @floatFromInt(pos)) / @as(f32, @floatFromInt(n)) - std.math.pi * 0.5;
            const dx = @cos(angle);
            const dy = @sin(angle);
            const alpha = 1.0 - 0.8 * @as(f32, @floatFromInt(jj)) / @as(f32, @floatFromInt(n - 1));
            try self.emitOrientedLine(cx + dx * r_in, cy + dy * r_in, cx + dx * r_out, cy + dy * r_out, 2.0, design_tokens.withOpacity(color, alpha));
        }
    }

    /// 「書き出し中...」 card (no buttons), or the 「書き出し完了」 / failure modal.
    fn emitExportResult(self: *StudioOverlay, layout: Layout) !void {
        const t = self.tok;
        const c = self.exportResultCard(layout);
        const text_box = Rect{ .x = c.x + 20.0, .y = c.y + 52.0, .w = c.w - 40.0, .h = banner_line_h };
        switch (self.export_phase) {
            .exporting_progress => {
                // First frame: the total is not known yet, so no count row.
                try self.emitExportProgressCard(layout, null);
                return;
            },
            .completed => {
                const note = exportFallbackNote(self.export_result_reason);
                try self.emitModalFrame(layout, c, "書き出し完了");
                const accent = if (note == null) t.status_success else t.status_warning;
                if (note) |n| {
                    var note_buf: [256]u8 = undefined;
                    const shown = try truncateRightUtf8(self, n, text_box.w, 12, false, &note_buf);
                    try self.emitTextVCenteredLeft(.{ .x = text_box.x, .y = c.y + 38.0, .w = text_box.w, .h = 14.0 }, 0.0, shown, 12, accent, false);
                }
                try self.emitWrappedLines(text_box, self.export_result_text.items, t.text_primary);
                // Vector SVG over the limit (`FR-011`): 3 lines under the path.
                var warn_lines: [3][]const u8 = undefined;
                var warn_buf: [1024]u8 = undefined;
                const warn_n = try self.exportResultWarningLines(text_box.w, &warn_lines, &warn_buf);
                for (warn_lines[0..warn_n], 0..) |line, li| {
                    const r = Rect{ .x = text_box.x, .y = c.y + 130.0 + @as(f32, @floatFromInt(li)) * 15.0, .w = text_box.w, .h = 15.0 };
                    try self.emitTextVCenteredLeft(r, 0.0, line, 12, t.status_warning, false);
                }
                const ok_r = exportResultOkRect(c);
                if (self.export_result_ffmpeg.items.len > 0) {
                    // Which ffmpeg wrote the video (`EXP-015`), left of ［OK］.
                    const ff_box = Rect{ .x = c.x + 20.0, .y = ok_r.y, .w = @max(ok_r.x - 12.0 - (c.x + 20.0), 1.0), .h = ok_r.h };
                    var ff_buf: [640]u8 = undefined;
                    const ff_shown = try truncateLeftUtf8(self, self.export_result_ffmpeg.items, ff_box.w, 11, false, &ff_buf);
                    try self.emitTextVCenteredLeft(ff_box, 0.0, ff_shown, 11, t.text_secondary, false);
                }
                try self.emitControl(ok_r, .{ .kind = .export_result_ok }, .accent, .{}, "OK", .check, 13);
            },
            .failed => {
                try self.emitModalFrame(layout, c, "書き出し失敗");
                try self.emitWrappedLines(text_box, self.export_result_text.items, t.status_error);
            },
            .closed, .configuring => {},
        }
    }

    /// Up to `banner_max_lines` lines of `text` from `first` downward (full path / reason).
    fn emitWrappedLines(self: *StudioOverlay, first: Rect, text: []const u8, color: [4]f32) !void {
        var lines: [banner_max_lines][]const u8 = undefined;
        const n = wrapByEstimate(text, banner_path_px, first.w, &lines);
        for (lines[0..n], 0..) |line, li| {
            const line_r = Rect{ .x = first.x, .y = first.y + @as(f32, @floatFromInt(li)) * banner_line_h, .w = first.w, .h = banner_line_h };
            try self.emitTextVCenteredLeft(line_r, 0.0, line, banner_path_px, color, false);
        }
    }

    /// Colorbar of the right HUD card, below the text lines (one more line,
    /// the active layer's step, with two or more layers).
    pub fn scalarCardColorbarRect(card: Rect, with_step_line: bool) Rect {
        const top: f32 = if (with_step_line) 110.0 else 92.0;
        return .{
            .x = card.x + 14.0,
            .y = card.y + top,
            .w = 22.0,
            .h = @max(60.0, card.h - top - 16.0),
        };
    }

    fn visibleLayerRowCount(state: UiSnapshotState) usize {
        var n: usize = 0;
        for (state.layers) |lv| {
            if (lv.visible) n += 1;
        }
        return n;
    }

    fn compareHudShown(state: UiSnapshotState) bool {
        return state.has_dataset and state.comparison.show_compare_hud and visibleLayerRowCount(state) >= 2;
    }

    /// Visible layer rows in list order (the panes' order), at most the pane count.
    fn visiblePaneRows(state: UiSnapshotState, out: *[layer_manager.ComparisonPaneGrid.max_panes]LayerRowView) usize {
        var n: usize = 0;
        for (state.layers) |lv| {
            if (!lv.visible) continue;
            if (n < out.len) {
                out[n] = lv;
                n += 1;
            }
        }
        return n;
    }

    /// A pane label narrower than this is not shown (`contracts/screen-layout.md` 6).
    const pane_label_min_w: f32 = 48.0;

    /// Pane label rects (by pane), `contracts/screen-layout.md` 6: the top left
    /// of each pane of the 3D view area, moved into the visible part and clear
    /// of the gizmo, the comparison table, the legend and today's Display
    /// Settings card. A label is the visible part's width − 24 wide (at most
    /// 220); a pane whose label would be narrower than 48 gets none (`null`).
    /// Returns the pane count (0 unless side by side with 2+ panes).
    fn paneLabelRects(self: *const StudioOverlay, layout: Layout, state: UiSnapshotState, out: *[layer_manager.ComparisonPaneGrid.max_panes]?Rect) usize {
        if (!state.has_dataset or state.comparison.layout != .side_by_side) return 0;
        var rows: [layer_manager.ComparisonPaneGrid.max_panes]LayerRowView = undefined;
        const n = visiblePaneRows(state, &rows);
        if (n < 2) return 0;
        var avoid_buf: [4]Rect = undefined;
        var avoid_len: usize = 0;
        if (self.shell_view.show_gizmo) {
            avoid_buf[avoid_len] = layout.gizmo_box;
            avoid_len += 1;
        }
        if (compareHudShown(state)) {
            avoid_buf[avoid_len] = layout.compare_card;
            avoid_len += 1;
        }
        if (layout.legend) |lg| {
            avoid_buf[avoid_len] = lg;
            avoid_len += 1;
        }
        if (layout.leftShown() and self.display_panel_open) {
            avoid_buf[avoid_len] = layout.display_section;
            avoid_len += 1;
        }
        const scene = layout.shell.scene;
        const vis = layout.shell.scene_visible;
        const grid = layer_manager.computeComparisonPanes(scene.w, scene.h, n);
        var count: usize = 0;
        for (grid.slice()) |pane| {
            const pane_r = Rect{ .x = scene.x + pane.rect.x, .y = scene.y + pane.rect.y, .w = pane.rect.w, .h = pane.rect.h };
            // The part of the pane not under the right panel.
            const x0 = @max(pane_r.x, vis.x);
            const x1 = @min(pane_r.x + pane_r.w, vis.x + vis.w);
            const area = Rect{ .x = x0, .y = pane_r.y, .w = @max(0.0, x1 - x0), .h = pane_r.h };
            const bw = @min(220.0, area.w - 24.0);
            if (bw < pane_label_min_w) {
                out[pane.visible_ordinal] = null;
                count += 1;
                continue;
            }
            const badge = placePaneBadge(.{ .x = area.x + 12.0, .y = area.y + 10.0, .w = bw, .h = 26.0 }, area, avoid_buf[0..avoid_len]);
            out[pane.visible_ordinal] = badge;
            count += 1;
        }
        return count;
    }

    fn emitSideBySideOverlay(self: *StudioOverlay, layout: Layout, state: UiSnapshotState) !void {
        var rows: [layer_manager.ComparisonPaneGrid.max_panes]LayerRowView = undefined;
        const vis_len = visiblePaneRows(state, &rows);
        if (vis_len < 2) return;

        const t = self.tok;
        // 1px dividers on the host's split of the 3D view area (`sceneRectPx`,
        // FR-001), `hairlinePx` physical px wide.
        const scene_px = shell_layout.sceneRectPx(layout.shell, state.ui_scale);
        const sx: f32 = @floatFromInt(scene_px.x);
        const sy: f32 = @floatFromInt(scene_px.y);
        const sw: f32 = @floatFromInt(scene_px.w);
        const sh: f32 = @floatFromInt(scene_px.h);
        const phys = layer_manager.computeComparisonPanes(sw, sh, vis_len);
        const line = ui_scale.hairlinePx(self.frame_scale);
        for (1..phys.cols) |ci| {
            const x = sx + phys.panes[ci].rect.x;
            try self.emitQuadPx(x, sy, x + line, sy + sh, .{ -1.0, -1.0 }, .{ 1.0, 1.0 }, t.border_strong, .{ line * 0.5, sh * 0.5, 0.0, 0.0 });
        }
        for (1..phys.rows) |ri| {
            const idx = ri * phys.cols;
            if (idx < phys.count) {
                const y = sy + phys.panes[idx].rect.y;
                try self.emitQuadPx(sx, y, sx + sw, y + line, .{ -1.0, -1.0 }, .{ 1.0, 1.0 }, t.border_strong, .{ sw * 0.5, line * 0.5, 0.0, 0.0 });
            }
        }

        var labels: [layer_manager.ComparisonPaneGrid.max_panes]?Rect = undefined;
        const n = self.paneLabelRects(layout, state, &labels);
        for (labels[0..n], 0..) |maybe_badge, k| {
            const badge = maybe_badge orelse continue;
            const lv = rows[k];
            try self.emitRoundedRect(badge, t.radius_sm, design_tokens.withOpacity(t.surface_card, 0.88));
            try self.emitHairline(badge, t.radius_sm, if (lv.active) t.accent_primary else t.border_hairline);

            const dot = Rect{ .x = badge.x + 8.0, .y = badge.y + 8.0, .w = 10.0, .h = 10.0 };
            try self.emitRoundedRect(dot, 5.0, .{ lv.tint_rgb[0], lv.tint_rgb[1], lv.tint_rgb[2], 1.0 });

            var name_buf: [128]u8 = undefined;
            const text_r = Rect{ .x = dot.x + 16.0, .y = badge.y, .w = @max(1.0, badge.w - 30.0), .h = badge.h };
            const shown = try truncateRightUtf8(self, lv.name, text_r.w, 12, false, &name_buf);
            try self.emitTextVCenteredLeft(text_r, 0.0, shown, 12, t.text_primary, false);
        }
    }

    /// Moves `badge` out from under the `avoid` rects while keeping it inside `pane`:
    /// right of the covering rect when it fits, otherwise below it. Returns the last
    /// position tried when no free spot is found within a few moves.
    fn placePaneBadge(badge: Rect, pane: Rect, avoid: []const Rect) Rect {
        var b = badge;
        var moves: usize = 0;
        while (moves < 8) : (moves += 1) {
            const hit = for (avoid) |r| {
                if (rectsOverlap(b, r)) break r;
            } else return b;
            if (hit.x + hit.w + 12.0 + b.w <= pane.x + pane.w - 12.0) {
                b.x = hit.x + hit.w + 12.0;
            } else if (hit.y + hit.h + 10.0 + b.h <= pane.y + pane.h - 10.0) {
                b.y = hit.y + hit.h + 10.0;
            } else return b;
        }
        return b;
    }

    fn rectsOverlap(a: Rect, b: Rect) bool {
        return a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h;
    }

    /// Compact multi-simulation comparison statistics HUD (`min / max / mean`, `step / time`, `FR-014`).
    fn emitCompareSummaryCard(self: *StudioOverlay, layout: Layout, state: UiSnapshotState) !void {
        const t = self.tok;
        const c = layout.compare_card;
        try self.emitCard(c, t.radius_lg);

        const mode_tag = if (state.comparison.color_scale == .global_unified) "比較サマリ（共通レンジ）" else "比較サマリ（個別レンジ）";
        try self.emitTextVCenteredLeft(.{ .x = c.x, .y = c.y + 6.0, .w = c.w, .h = 22.0 }, 12.0, mode_tag, 12, t.text_primary, false);

        var row_idx: usize = 0;
        for (state.layers) |lv| {
            if (!lv.visible) continue;
            if (row_idx >= layout.compare_rows) break;
            const ry = c.y + 32.0 + @as(f32, @floatFromInt(row_idx)) * compare_hud_row_h;
            const row_r = Rect{ .x = c.x + 8.0, .y = ry, .w = c.w - 16.0, .h = compare_hud_row_h - 2.0 };
            if (lv.active) {
                try self.emitRoundedRect(row_r, t.radius_sm, t.accent_container);
            }

            const dot = Rect{ .x = row_r.x + 6.0, .y = row_r.y + 5.0, .w = 8.0, .h = 8.0 };
            try self.emitRoundedRect(dot, 4.0, .{ lv.tint_rgb[0], lv.tint_rgb[1], lv.tint_rgb[2], 1.0 });

            var head_buf: [128]u8 = undefined;
            var head_trunc: [128]u8 = undefined;
            const head_raw = std.fmt.bufPrint(
                &head_buf,
                "{s}  [{d}/{d}]",
                .{ lv.name, lv.stats.local_step + 1, @max(lv.step_count, 1) },
            ) catch lv.name;
            const head_w = @max(1.0, row_r.w - 22.0);
            const head_shown = try truncateRightUtf8(self, head_raw, head_w, 11, false, &head_trunc);
            try self.emitTextVCenteredLeft(.{ .x = dot.x + 12.0, .y = row_r.y + 1.0, .w = head_w, .h = 16.0 }, 0.0, head_shown, 11, t.text_primary, true);

            var stat_buf: [128]u8 = undefined;
            const stat_str = if (lv.stats.has_scalar)
                (std.fmt.bufPrint(
                    &stat_buf,
                    "{d:.2}..{d:.2}  平均 {d:.2}",
                    .{ lv.stats.scalar_min, lv.stats.scalar_max, lv.stats.scalar_mean },
                ) catch "-")
            else
                (std.fmt.bufPrint(&stat_buf, "頂点 {d}  t={d:.2}", .{ lv.stats.vertex_count, lv.stats.step_time }) catch "-");
            try self.emitTextVCenteredLeft(.{ .x = dot.x + 12.0, .y = row_r.y + 17.0, .w = head_w, .h = 15.0 }, 0.0, stat_str, 11, t.text_secondary, true);
            row_idx += 1;
        }
    }

    fn emitExportSection(self: *StudioOverlay, c: Rect, sec: ExportSection, i: usize) !void {
        const t = self.tok;
        const s = self.export_settings;
        const ctrl = exportSectionCtrlRect(c, i);
        var buf: [128]u8 = undefined;
        switch (sec) {
            .png_compression => {
                try self.emitExportRowLabelHelp(c, ctrl, "PNG 圧縮", .export_png_compression);
                for (png_levels, 0..) |lv, k| {
                    try self.emitPillButton(rowSlot(ctrl, png_levels.len, k, export_choice_max_w), WidgetId.at(.export_png_level, k), png_level_labels[k], s.png_compression == lv, 12);
                }
            },
            .jpeg_quality => {
                try self.emitExportRowLabelHelp(c, ctrl, "JPG 品質", .export_jpg_quality);
                try self.emitSlider(exportJpegSliderRect(c, i), .{ .kind = .export_jpeg_slider }, jpegQualityFraction(s.jpeg_quality), false);
                const text = std.fmt.bufPrint(&buf, "{d}", .{s.jpeg_quality}) catch "";
                try self.emitTextVCenteredLeft(exportJpegValueRect(c, i), 0.0, text, 13, t.text_primary, true);
            },
            .svg_mode => {
                try self.emitExportRowLabelHelp(c, ctrl, "SVG モード", .export_svg_mode);
                for (svg_modes, 0..) |m, k| {
                    try self.emitPillButton(rowSlot(ctrl, svg_modes.len, k, export_choice_max_w), WidgetId.at(.export_svg_mode, k), svg_mode_labels[k], s.svg_mode == m, 12);
                }
            },
            .loop_count => {
                try self.emitExportRowLabelHelp(c, ctrl, "ループ回数", .export_loop_count);
                try self.emitControl(exportLoopRect(c, i, 0), WidgetId.at(.export_loop, 0), .control, .{ .disabled = s.loop_count == 0 }, "-", null, 14);
                const value = if (s.loop_count == 0)
                    "無限"
                else
                    std.fmt.bufPrint(&buf, "{d} 回", .{s.loop_count}) catch "?";
                try self.emitTextCentered(exportLoopValueRect(c, i), value, 13, t.text_primary, true);
                try self.emitControl(exportLoopRect(c, i, 1), WidgetId.at(.export_loop, 1), .control, .{ .disabled = s.loop_count >= max_loop_count }, "+", null, 14);
            },
            .codec => {
                try self.emitExportRowLabelHelp(c, ctrl, "コーデック", .export_codec);
                for (video_codecs, 0..) |codec, k| {
                    try self.emitControl(
                        rowSlot(ctrl, video_codecs.len, k, export_choice_max_w),
                        WidgetId.at(.export_codec, k),
                        .control,
                        .{ .active = s.video_codec == codec, .disabled = !s.codecSelectable(codec) },
                        codec.label(),
                        null,
                        12,
                    );
                }
            },
            .crf => {
                try self.emitExportRowLabelHelp(c, ctrl, "品質 CRF", .export_crf);
                for (crf_preset_labels, 0..) |label, k| {
                    const active = s.crf == export_config.crf_quality_presets[k];
                    try self.emitPillButton(exportCrfPresetRect(c, i, k), WidgetId.at(.export_crf_preset, k), label, active, 12);
                }
                try self.emitSlider(exportCrfSliderRect(c, i), .{ .kind = .export_crf_slider }, crfFraction(s.crf, s.video_codec.maxCrf()), false);
                const text = std.fmt.bufPrint(&buf, "{d}（0〜{d}）", .{ s.crf, s.video_codec.maxCrf() }) catch "";
                try self.emitTextVCenteredLeft(exportCrfValueRect(c, i), 0.0, text, 12, t.text_secondary, false);
            },
            .encoder_preset => {
                try self.emitExportRowLabelHelp(c, ctrl, "速度プリセット", .export_speed_preset);
                for (encoder_presets, 0..) |p, k| {
                    try self.emitPillButton(rowSlot(ctrl, encoder_presets.len, k, export_choice_max_w), WidgetId.at(.export_preset, k), encoder_preset_labels[k], s.encoder_preset == p, 12);
                }
            },
        }
    }

    /// Completion banner: "書き出し完了" (or the fallback note) and the full
    /// saved path wrapped over up to `banner_max_lines` lines (`FR-007`).
    fn emitExportBanner(self: *StudioOverlay, layout: Layout) !void {
        const t = self.tok;
        const box = self.bannerBox(layout);
        try self.emitCardStyled(box, t.radius_lg, t.surface_modal, t.shadow_card);

        const icon_size: f32 = 18.0;
        const note = exportFallbackNote(self.banner_reason);
        const accent = if (note == null) t.status_success else t.status_warning;
        try self.emitIconAA(.check, box.x + 14.0 + icon_size * 0.5, box.y + banner_pad + banner_title_h * 0.5, icon_size, accent);

        const text_x = box.x + 14.0 + icon_size + 10.0;
        const text_w = bannerTextWidth(box.w);
        var title_trunc: [256]u8 = undefined;
        const title = try truncateRightUtf8(self, note orelse "書き出し完了", text_w, 12, false, &title_trunc);
        try self.emitTextVCenteredLeft(.{ .x = text_x, .y = box.y + banner_pad, .w = text_w, .h = banner_title_h }, 0.0, title, 12, accent, false);

        var lines: [banner_max_lines][]const u8 = undefined;
        const n = wrapByEstimate(self.banner_path.items, banner_path_px, text_w, &lines);
        for (lines[0..n], 0..) |line, li| {
            const line_r = Rect{
                .x = text_x,
                .y = box.y + banner_pad + banner_title_h + 4.0 + @as(f32, @floatFromInt(li)) * banner_line_h,
                .w = text_w,
                .h = banner_line_h,
            };
            try self.emitTextVCenteredLeft(line_r, 0.0, line, banner_path_px, t.text_primary, false);
        }
        try self.emitControl(bannerCloseRect(box), .{ .kind = .banner_close }, .icon_button, .{}, "", .close, 12);
    }

    fn emitFilePickerModal(self: *StudioOverlay, layout: Layout) !void {
        const t = self.tok;
        const c = layout.picker_card;
        const title = switch (self.picker_mode) {
            .open_file => if (self.picker_for_open_folder) "開くフォルダを選択" else "ファイルを選択",
            .choose_folder => "保存先フォルダを選択",
        };
        try self.emitModalFrame(layout, c, title);
        switch (self.picker_mode) {
            .choose_folder => try self.emitControl(pickerSelectFolderRect(c), .{ .kind = .picker_select_folder }, .accent, .{}, "このフォルダを選択", .check, 13),
            .open_file => {
                try self.emitControl(pickerSelectFolderRect(c), .{ .kind = .picker_open_folder }, .accent, .{}, "このフォルダを開く", .folder_open, 13);
                try self.emitHelpMark(helpAfter(pickerSelectFolderRect(c)), .picker_open_folder);
            },
        }

        try self.emitControl(pickerUpRect(c), .{ .kind = .picker_nav_up }, .control, .{}, "↑ 上のフォルダ", null, picker_label_px);
        const items = self.shortcutItems();
        for (items, 0..) |item, i| {
            const r = pickerShortcutRect(c, items, i);
            const icon: vector_icons.Icon = if (std.mem.eql(u8, item.label_jp, paths.label_downloads) or
                std.mem.eql(u8, item.label_jp, paths.label_windows_downloads))
                .folder_download
            else
                .folder;
            const active = std.mem.eql(u8, item.abs_path, self.current_dir.items);
            try self.emitControl(r, WidgetId.at(.picker_shortcut, i), .control, .{ .active = active }, item.label_jp, icon, picker_label_px);
        }

        // Path input bar: the current folder, or the text being typed.
        const path_focused = self.picker_text_focus == .path;
        const dir_str = if (self.current_dir.items.len > 0) self.current_dir.items else ".";
        try self.emitPickerField(
            pickerPathRect(c, items),
            .{ .kind = .picker_path_field },
            if (path_focused) self.picker_path_input.items else dir_str,
            "フォルダのパスを入力して Enter",
            path_focused,
        );

        // Filter row: filename search + sort toggle.
        try self.emitPickerField(
            pickerSearchRect(c, items),
            .{ .kind = .picker_search },
            self.pickerSearchQuery(),
            "ファイル名で絞り込み",
            self.picker_text_focus == .search,
        );
        const sort_labels = [_][]const u8{ "更新日時", "名前" };
        const sort_orders = [_]FilePickerSortOrder{ .modified_desc, .name_asc };
        for (sort_labels, 0..) |lbl, k| {
            try self.emitPillButton(pickerSortChoiceRect(c, items, k), WidgetId.at(.picker_sort, k), lbl, self.picker_sort == sort_orders[k], 12);
        }

        const list_r = pickerListRect(c, items);
        try self.emitRoundedRect(list_r, t.radius_md, t.surface_canvas);
        try self.emitHairline(list_r, t.radius_md, t.border_hairline);

        // Item count (filtered / all) in the footer.
        const total = self.pickerVisibleCount();
        var count_buf: [64]u8 = undefined;
        const count_str = if (self.picker_search_len > 0)
            std.fmt.bufPrint(&count_buf, "{d} / {d} 件", .{ total, self.entries.items.len }) catch ""
        else
            std.fmt.bufPrint(&count_buf, "{d} 件", .{self.entries.items.len}) catch "";
        try self.emitTextVCenteredLeft(pickerCountRect(c), 0.0, count_str, 12, t.text_secondary, true);

        if (total == 0) {
            const empty_msg = if (self.entries.items.len > 0)
                "一致する項目がありません"
            else if (self.picker_mode == .choose_folder)
                "サブフォルダはありません"
            else
                "表示できるファイルがありません";
            try self.emitTextCentered(list_r, empty_msg, 13, t.text_secondary, false);
            return;
        }

        const vis_rows = visiblePickerRows(list_r);
        const show_bar = total > vis_rows;
        if (show_bar) {
            const track = pickerScrollTrackRect(list_r);
            const thumb = pickerScrollThumbRect(track, total, vis_rows, self.scroll_offset);
            const bar_id = WidgetId{ .kind = .picker_scrollbar };
            const thumb_color = if (self.dragging_picker_scroll)
                t.accent_primary
            else if (self.hover_id.eql(bar_id))
                t.text_secondary
            else
                t.border_strong;
            try self.emitRoundedRect(track, track.w * 0.5, t.surface_control);
            try self.emitRoundedRect(thumb, thumb.w * 0.5, thumb_color);
        }
        const row_w = list_r.w - 8.0 - (if (show_bar) picker_scrollbar_w + 6.0 else 0.0);

        const query = self.pickerSearchQuery();
        var vis_idx: usize = 0;
        var row_idx: usize = 0;
        for (self.entries.items) |ent| {
            if (row_idx >= vis_rows) break;
            if (!pickerNameMatches(ent.name, query)) continue;
            if (vis_idx < self.scroll_offset) {
                vis_idx += 1;
                continue;
            }
            vis_idx += 1;
            try self.emitPickerRow(list_r, row_w, row_idx, ent);
            row_idx += 1;
        }
    }

    /// One picker row: kind badge, name, and the size of files on the right.
    fn emitPickerRow(self: *StudioOverlay, list_r: Rect, row_w: f32, row_idx: usize, ent: PickerEntry) !void {
        const t = self.tok;
        const row_r = Rect{
            .x = list_r.x + 4.0,
            .y = list_r.y + @as(f32, @floatFromInt(row_idx)) * picker_row_h + 2.0,
            .w = row_w,
            .h = picker_row_h - 4.0,
        };
        const id = WidgetId.at(.picker_row, row_idx);
        if (row_idx % 2 == 1) try self.emitRoundedRect(row_r, t.radius_sm, t.surface_row_alt);
        const style = design_tokens.widgetStyleFlags(t, .row, self.widgetFlags(id, .{}));
        const box = Rect{ .x = row_r.x, .y = row_r.y + style.offset_y_px, .w = row_r.w, .h = row_r.h };
        try self.emitRoundedRect(box, t.radius_sm, style.container);
        try self.emitHairline(box, t.radius_sm, style.border);

        const badge_color = pickerBadgeColor(t, ent.kind_badge);
        const chip = Rect{ .x = box.x + 6.0, .y = box.y + (box.h - 18.0) * 0.5, .w = picker_badge_w, .h = 18.0 };
        try self.emitRoundedRect(chip, t.radius_sm, design_tokens.withOpacity(badge_color, 0.18));
        try self.emitTextCentered(chip, pickerBadgeLabel(ent.name, ent.kind_badge), 10, badge_color, false);
        const text_pad = 6.0 + picker_badge_w + 8.0;

        var right_w: f32 = 0.0;
        if (!ent.is_dir) {
            var size_buf: [32]u8 = undefined;
            const size_str = formatPickerSize(&size_buf, ent.size_bytes);
            const size_w = (try self.measureText(size_str, 11, true)).width;
            const size_box = Rect{ .x = box.x + box.w - 10.0 - size_w, .y = box.y, .w = size_w, .h = box.h };
            try self.emitTextVCenteredLeft(size_box, 0.0, size_str, 11, t.text_secondary, true);
            right_w = size_w + 12.0;
        }
        var trunc_buf: [256]u8 = undefined;
        const row_text = try truncateRightUtf8(self, ent.name, @max(box.w - text_pad - 10.0 - right_w, 20.0), 13, false, &trunc_buf);
        try self.emitTextVCenteredLeft(box, text_pad, row_text, 13, style.content, false);
    }

    /// Single-line text field (picker path bar / search): placeholder when
    /// empty, accent border and caret while focused.
    fn emitPickerField(self: *StudioOverlay, r: Rect, id: WidgetId, text: []const u8, placeholder: []const u8, focused: bool) !void {
        const t = self.tok;
        const border = if (focused)
            t.accent_primary
        else if (self.hover_id.eql(id))
            t.border_strong
        else
            t.border_hairline;
        try self.emitRoundedRect(r, t.radius_md, t.surface_canvas);
        try self.emitHairline(r, t.radius_md, border);
        if (text.len == 0 and !focused) {
            try self.emitTextVCenteredLeft(r, 10.0, placeholder, 12, t.text_disabled, false);
            return;
        }
        var buf: [512]u8 = undefined;
        const shown = try truncateLeftUtf8(self, text, @max(r.w - 24.0, 20.0), 12, false, &buf);
        try self.emitTextVCenteredLeft(r, 10.0, shown, 12, t.text_primary, false);
        if (focused) {
            const w = (try self.measureText(shown, 12, false)).width;
            try self.emitThinRect(.{ .x = @round(r.x + 10.0 + w + 1.0), .y = r.y + 7.0, .w = 1.5, .h = r.h - 14.0 }, t.accent_primary);
        }
    }

    // -----------------------------------------------------------------------
    // File Picker Navigation & Directory Scanning
    // -----------------------------------------------------------------------

    /// ［↑ 上のフォルダ］: `pickerParentPath` (`/` and `\`; `/`, `C:\`, and
    /// `\\server\share` roots stay where they are).
    fn navigateUp(self: *StudioOverlay) void {
        const cur = self.current_dir.items;
        const parent = pickerParentPath(cur);
        if (std.mem.eql(u8, parent, cur)) return;
        if (parent.ptr == cur.ptr) {
            // `parent` is a prefix of `current_dir`: truncate in place (no aliasing copy).
            self.current_dir.items.len = parent.len;
        } else {
            self.current_dir.clearRetainingCapacity();
            self.current_dir.appendSlice(self.gpa, parent) catch {};
        }
        self.scroll_offset = 0;
        self.refreshFilePickerEntries();
    }

    fn navigateInto(self: *StudioOverlay, child_name: []const u8) void {
        const joined = pickerJoinPathAlloc(self.gpa, self.current_dir.items, child_name) catch return;
        defer self.gpa.free(joined);
        self.current_dir.clearRetainingCapacity();
        self.current_dir.appendSlice(self.gpa, joined) catch return;
        self.scroll_offset = 0;
        self.refreshFilePickerEntries();
    }

    fn navigateToSlice(self: *StudioOverlay, target: []const u8) void {
        if (target.len == 0) return;
        self.current_dir.clearRetainingCapacity();
        self.current_dir.appendSlice(self.gpa, target) catch return;
        self.scroll_offset = 0;
        self.refreshFilePickerEntries();
    }

    fn joinCurrentPath(self: *StudioOverlay, name: []const u8) ![]u8 {
        return pickerJoinPathAlloc(self.gpa, self.current_dir.items, name);
    }

    fn clearEntries(self: *StudioOverlay) void {
        for (self.entries.items) |ent| {
            self.gpa.free(ent.name);
        }
        self.entries.clearRetainingCapacity();
    }

    /// Rescans `current_dir` (folders + `paths.isOpenableFileName` files, or
    /// folders only in folder mode), reads each entry's size and modification
    /// time (`statFile`), and sorts by
    /// `picker_sort`. The search filter is cleared (new folder).
    fn refreshFilePickerEntries(self: *StudioOverlay) void {
        self.clearEntries();
        self.picker_generation +%= 1;
        self.picker_search_len = 0;
        self.picker_text_generation +%= 1;

        const path = if (self.current_dir.items.len > 0) self.current_dir.items else ".";
        var dir = if (std.fs.path.isAbsolute(path))
            (std.Io.Dir.openDirAbsolute(self.io, path, .{ .iterate = true }) catch return)
        else
            (std.Io.Dir.cwd().openDir(self.io, path, .{ .iterate = true }) catch return);
        defer dir.close(self.io);

        var dir_buf: [std.Io.Dir.Reader.min_buffer_len]u8 align(@alignOf(usize)) = undefined;
        var reader: std.Io.Dir.Reader = .init(dir, &dir_buf);

        while (reader.next(self.io) catch null) |ent| {
            if (ent.name.len == 0 or ent.name[0] == '.') continue;

            var is_dir = ent.kind == .directory;
            if (ent.kind == .sym_link) {
                if (dir.openDir(self.io, ent.name, .{})) |sub| {
                    var s = sub;
                    s.close(self.io);
                    is_dir = true;
                } else |_| {}
            }

            if (!is_dir and (self.picker_mode == .choose_folder or !paths.isOpenableFileName(ent.name))) continue;

            // One `statFile` per entry gives the size and the modification time
            // (`FR-001`); an entry that cannot be stat'ed keeps 0 for both.
            const st: ?std.Io.File.Stat = dir.statFile(self.io, ent.name, .{}) catch null;

            const name_copy = self.gpa.dupe(u8, ent.name) catch continue;
            self.entries.append(self.gpa, buildPickerEntryFromStat(name_copy, is_dir, st)) catch {
                self.gpa.free(name_copy);
                continue;
            };
        }

        sortPickerEntries(self.entries.items, self.picker_sort);
    }
};

// ---------------------------------------------------------------------------
// Pure Helpers
// ---------------------------------------------------------------------------

const projectGizmoAxes = overlay_logic.projectGizmoAxes;
const hitTestGizmo = overlay_logic.hitTestGizmo;
const axisColor = overlay_logic.axisColor;
const grow = overlay_logic.grow;
const trackFraction = overlay_logic.trackFraction;
const DisplayConfig = overlay_logic.DisplayConfig;
const pointSizeFromFraction = overlay_logic.pointSizeFromFraction;
const pointSizeFraction = overlay_logic.pointSizeFraction;
const lineWidthFromFraction = overlay_logic.lineWidthFromFraction;
const lineWidthFraction = overlay_logic.lineWidthFraction;
const scrollBy = overlay_logic.scrollBy;
const wrapByEstimate = overlay_logic.wrapByEstimate;
const exportExtensionHint = overlay_logic.exportExtensionHint;
const jpegQualityFromFraction = overlay_logic.jpegQualityFromFraction;
const jpegQualityFraction = overlay_logic.jpegQualityFraction;
const crfFromFraction = overlay_logic.crfFromFraction;
const crfFraction = overlay_logic.crfFraction;
const shortcutButtonWidth = overlay_logic.shortcutButtonWidth;
const optionalIndexEql = overlay_logic.optionalIndexEql;
const scalarChoiceLabel = overlay_logic.scalarChoiceLabel;
const timeChoiceLabel = overlay_logic.timeChoiceLabel;
const activeTimeAxisName = overlay_logic.activeTimeAxisName;
const stepFromScrubX = overlay_logic.stepFromScrubX;
const layerIdAt = overlay_logic.layerIdAt;

pub const pickerEntryLessThan = picker_logic.pickerEntryLessThan;
pub const buildPickerEntryFromStat = picker_logic.buildPickerEntryFromStat;
pub const sortPickerEntries = picker_logic.sortPickerEntries;
pub const pickerNameMatches = picker_logic.pickerNameMatches;
pub const pickerKindBadge = picker_logic.pickerKindBadge;
pub const pickerBadgeLabel = picker_logic.pickerBadgeLabel;
const pickerBadgeColor = picker_logic.pickerBadgeColor;
const formatPickerSize = picker_logic.formatPickerSize;
pub const pickerParentPath = picker_logic.pickerParentPath;
pub const pickerJoinPathAlloc = picker_logic.pickerJoinPathAlloc;
const pickerDirExists = picker_logic.pickerDirExists;
const pickerScrollThumbRect = picker_logic.pickerScrollThumbRect;
const pickerOffsetFromThumbY = picker_logic.pickerOffsetFromThumbY;

const utf8LenWithoutLastCodepoint = text_utf8.utf8LenWithoutLastCodepoint;
const formatScalarTick = overlay_logic.formatScalarTick;
const fitsWithin = text_utf8.fitsWithin;

/// `max_w` and `px_size` are logical; the text is measured at the physical
/// size for `overlay.frame_scale` (`ui_scale.textPx`) against `max_w * scale`.
fn truncateRightUtf8(
    overlay: *StudioOverlay,
    text: []const u8,
    logical_max_w: f32,
    logical_px: u16,
    tabular_nums: bool,
    out_buf: []u8,
) ![]const u8 {
    const atlas = &overlay.atlas;
    const scale = overlay.frame_scale;
    const px_size = ui_scale.textPx(logical_px, scale);
    const max_w = logical_max_w * scale;
    if (text.len == 0 or try fitsWithin(atlas, text, px_size, tabular_nums, max_w, scale)) return text;

    const ellipsis = "...";
    const ell_sz = try atlas.measureUtf8(ellipsis, px_size, tabular_nums);
    const budget = @max(0.0, max_w - ell_sz.width);

    var acc_w: f32 = 0.0;
    var cut_idx: usize = 0;
    var idx: usize = 0;
    while (idx < text.len) {
        const prev = idx;
        const cp = nextUtf8Codepoint(text, &idx);
        const gm = try atlas.getOrRasterize(cp, px_size, tabular_nums);
        if (acc_w + gm.advance_px > budget) break;
        acc_w += gm.advance_px;
        cut_idx = idx;
        if (cut_idx + ellipsis.len > out_buf.len) {
            cut_idx = prev;
            break;
        }
    }

    if (cut_idx + ellipsis.len > out_buf.len) return text[0..@min(text.len, out_buf.len)];
    @memcpy(out_buf[0..cut_idx], text[0..cut_idx]);
    @memcpy(out_buf[cut_idx..][0..ellipsis.len], ellipsis);
    return out_buf[0 .. cut_idx + ellipsis.len];
}

/// `max_w` and `px_size` are logical; the text is measured at the physical
/// size for `overlay.frame_scale` (`ui_scale.textPx`) against `max_w * scale`.
fn truncateLeftUtf8(
    overlay: *StudioOverlay,
    text: []const u8,
    logical_max_w: f32,
    logical_px: u16,
    tabular_nums: bool,
    out_buf: []u8,
) ![]const u8 {
    const atlas = &overlay.atlas;
    const scale = overlay.frame_scale;
    const px_size = ui_scale.textPx(logical_px, scale);
    const max_w = logical_max_w * scale;
    if (text.len == 0 or try fitsWithin(atlas, text, px_size, tabular_nums, max_w, scale)) return text;

    const ellipsis = "...";
    const ell_sz = try atlas.measureUtf8(ellipsis, px_size, tabular_nums);
    const budget = @max(0.0, max_w - ell_sz.width);

    // Collect UTF-8 codepoint boundaries to step backwards cleanly.
    var starts: [512]usize = undefined;
    var count: usize = 0;
    var idx: usize = 0;
    while (idx < text.len and count < starts.len) {
        starts[count] = idx;
        count += 1;
        _ = nextUtf8Codepoint(text, &idx);
    }

    var acc_w: f32 = 0.0;
    var keep_start: usize = text.len;
    var k: usize = count;
    while (k > 0) {
        k -= 1;
        var tmp_idx = starts[k];
        const cp = nextUtf8Codepoint(text, &tmp_idx);
        const gm = try atlas.getOrRasterize(cp, px_size, tabular_nums);
        const tail_len = text.len - starts[k];
        if (acc_w + gm.advance_px > budget or tail_len + ellipsis.len > out_buf.len) break;
        acc_w += gm.advance_px;
        keep_start = starts[k];
    }

    const tail = text[keep_start..];
    if (ellipsis.len + tail.len > out_buf.len) return ellipsis;
    @memcpy(out_buf[0..ellipsis.len], ellipsis);
    @memcpy(out_buf[ellipsis.len..][0..tail.len], tail);
    return out_buf[0 .. ellipsis.len + tail.len];
}

const nextUtf8Codepoint = text_utf8.nextUtf8Codepoint;

const resolveHomeDir = env_vars.resolveHomeDir;
const lookupEnvVar = env_vars.lookupEnvVar;

fn testState(has_dataset: bool, slice_enabled: bool, total_steps: u32) UiSnapshotState {
    const cam = camera.OrbitCamera{};
    return .{
        .width = 1280,
        .height = 720,
        .has_dataset = has_dataset,
        .dataset_label = "cfd_turbine_001.vtu",
        .vertex_count = 12450,
        .cell_count = 8300,
        .scalar_min = -1.25,
        .scalar_max = 42.5,
        .step_index = 2,
        .total_steps = total_steps,
        .step_time = 1.5,
        .is_playing = false,
        .loop_enabled = true,
        .fps = 30.0,
        .slice_enabled = slice_enabled,
        .slice_axis = .y,
        .slice_pos = 0.5,
        .cam_basis = cam.basisVectors(),
        .toast_text = "画像保存完了: out.png",
    };
}

test "StudioOverlay builds vertices for welcome, active slice+timeline, file picker, and HUD-only" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    // 1. Welcome state
    const welcome_verts = try overlay.buildVertices(testState(false, false, 1));
    try std.testing.expect(welcome_verts.len > 0);
    try std.testing.expectEqual(@as(usize, 0), welcome_verts.len % 3);

    // 2. Active dataset + slice + timeline + toast
    const active_verts = try overlay.buildVertices(testState(true, true, 10));
    try std.testing.expect(active_verts.len > welcome_verts.len);
    try std.testing.expectEqual(@as(usize, 0), active_verts.len % 3);

    // Shader modes in the active UI: 0=SDF, 1=Glyph, 2=Colorbar, 3=Solid/Gizmo,
    // 4=AA icon strokes (timeline), 5=hairline borders, 6=drop shadows.
    var seen_modes: [7]bool = @splat(false);
    for (active_verts) |v| {
        const m: usize = @intFromFloat(@round(v.params[3]));
        if (m < seen_modes.len) seen_modes[m] = true;
    }
    for (seen_modes) |seen| try std.testing.expect(seen);

    // 3. File picker modal open
    overlay.openFilePicker();
    try std.testing.expect(overlay.isFilePickerOpen());
    const picker_verts = try overlay.buildVertices(testState(true, false, 1));
    try std.testing.expect(picker_verts.len > 0);
    overlay.closeFilePicker();
    try std.testing.expect(!overlay.isFilePickerOpen());

    // 4. HUD-only vertices (smaller than full UI, includes colorbar + gizmo + caption)
    const hud_verts = try overlay.buildHudOnlyVertices(testState(true, true, 10));
    try std.testing.expect(hud_verts.len > 0);
    try std.testing.expect(hud_verts.len < active_verts.len);
}

test "StudioOverlay hit-testing toolbar buttons, slice slider, timeline, and gizmo" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    const state = testState(true, true, 10);
    const layout = overlay.computeLayout(state);

    // Test every toolbar button (T068, 3 groups: ［開く］［書き出し］ | the
    // viewpoints | theme, ［設定］, ［ヘルプ］)
    const Press = struct { control: UiControl, action: UiAction };
    const presses = [_]Press{
        .{ .control = .{ .command = .open_file }, .action = .open_file },
        // 書き出し: opens the export modal locally
        .{ .control = .{ .command = .export_media }, .action = .none },
        // 全体表示: keeps the view angles (`FR-006`)
        .{ .control = .{ .view = .fit_all }, .action = .fit_camera },
        .{ .control = .{ .view = .front }, .action = .{ .apply_preset = .front } },
        .{ .control = .{ .view = .top }, .action = .{ .apply_preset = .top } },
        .{ .control = .{ .view = .side }, .action = .{ .apply_preset = .side } },
        .{ .control = .{ .view = .iso }, .action = .{ .apply_preset = .isometric } }, // 等角
        // ダーク (`UI-024`: sets the value, no flip)
        .{ .control = .{ .theme = .dark }, .action = .{ .set_theme = .dark } },
        .{ .control = .{ .theme = .light }, .action = .{ .set_theme = .light } }, // ライト
        // 設定・ヘルプ: open their cards locally (T073 draws them)
        .{ .control = .{ .command = .open_settings }, .action = .none },
        .{ .control = .{ .command = .show_shortcuts }, .action = .none },
    };
    try std.testing.expectEqual(toolbar_buttons.len, presses.len);

    for (presses) |press| {
        const expected = press.action;
        const r = overlay.uiControlRect(state, press.control).?;
        const cx = r.x + r.w * 0.5;
        const cy = r.y + r.h * 0.5;
        try std.testing.expect(overlay.isPointerOverUi(cx, cy, state));
        const res = overlay.handlePointerDown(cx, cy, state);
        const act = res.action;
        try std.testing.expect(res.consumed);
        try std.testing.expect(res.visual_changed);
        try std.testing.expectEqual(std.meta.activeTag(expected), std.meta.activeTag(act));
        if (expected == .apply_preset) {
            try std.testing.expectEqual(expected.apply_preset, act.apply_preset);
        }
        if (expected == .set_theme) {
            try std.testing.expectEqual(expected.set_theme, act.set_theme);
        }
        _ = overlay.handlePointerUp(cx, cy, state);
        if (overlay.isFilePickerOpen()) overlay.closeFilePicker();
        if (std.meta.eql(press.control, UiControl{ .command = .export_media })) {
            try std.testing.expect(overlay.isExportModalOpen());
            overlay.closeExportModal();
        }
    }
    // ［設定］ then ［ヘルプ］: the help card is the one open (T073 draws it).
    try std.testing.expect(overlay.transient == .help_card);
    overlay.transient = .none;

    // Open-space viewport pointer should not be over UI and is not consumed
    try std.testing.expect(!overlay.isPointerOverUi(640.0, 360.0, state));
    const empty_res = overlay.handlePointerDown(640.0, 360.0, state);
    try std.testing.expectEqual(UiAction.none, empty_res.action);
    try std.testing.expect(!empty_res.consumed);
    _ = overlay.handlePointerUp(640.0, 360.0, state);

    // Slice axis buttons (T070: the right panel's 「断面」 section)
    const x_axis_r = overlay.revealRightPart(state, WidgetId.at(.slice_axis, 0)).?;
    try std.testing.expectEqual(
        UiAction{ .set_slice_axis = .x },
        overlay.handlePointerDown(x_axis_r.x + x_axis_r.w * 0.5, x_axis_r.y + x_axis_r.h * 0.5, state).action,
    );
    _ = overlay.handlePointerUp(x_axis_r.x + x_axis_r.w * 0.5, x_axis_r.y + x_axis_r.h * 0.5, state);

    // Slice slider drag
    const track = overlay.revealRightPart(state, .{ .kind = .slice_track }).?;
    const down_act = overlay.handlePointerDown(track.x + track.w * 0.25, track.y + track.h * 0.5, state).action;
    try std.testing.expectEqual(std.meta.activeTag(UiAction{ .set_slice_pos = 0.0 }), std.meta.activeTag(down_act));
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), down_act.set_slice_pos, 0.02);

    const move_res = overlay.handlePointerMove(track.x + track.w * 0.80, track.y + 4.0, state);
    try std.testing.expect(move_res.visual_changed);
    try std.testing.expectEqual(std.meta.activeTag(UiAction{ .set_slice_pos = 0.0 }), std.meta.activeTag(move_res.action));
    try std.testing.expectApproxEqAbs(@as(f32, 0.80), move_res.action.set_slice_pos, 0.02);

    try std.testing.expect(overlay.handlePointerUp(track.x + track.w * 0.80, track.y + 4.0, state).visual_changed);
    try std.testing.expectEqual(UiAction.none, overlay.handlePointerMove(track.x + track.w * 0.5, track.y + 4.0, state).action);

    // Timeline play toggle, step delta, loop, fps, scrub
    const play_r = StudioOverlay.timelineBtnRect(layout.timeline_bar, 1);
    try std.testing.expectEqual(UiAction.toggle_play, overlay.handlePointerDown(play_r.x + play_r.w * 0.5, play_r.y + play_r.h * 0.5, state).action);

    const next_r = StudioOverlay.timelineBtnRect(layout.timeline_bar, 2);
    try std.testing.expectEqual(UiAction{ .step_delta = 1 }, overlay.handlePointerDown(next_r.x + next_r.w * 0.5, next_r.y + next_r.h * 0.5, state).action);

    const loop_r = StudioOverlay.timelineBtnRect(layout.timeline_bar, 3);
    try std.testing.expectEqual(UiAction.toggle_loop, overlay.handlePointerDown(loop_r.x + loop_r.w * 0.5, loop_r.y + loop_r.h * 0.5, state).action);

    // fps: the button opens the popup, an item sets the rate.
    const fps_r = StudioOverlay.timelineBtnRect(layout.timeline_bar, 4);
    try std.testing.expectEqual(UiAction.none, overlay.handlePointerDown(fps_r.x + fps_r.w * 0.5, fps_r.y + fps_r.h * 0.5, state).action);
    _ = overlay.handlePointerUp(fps_r.x + fps_r.w * 0.5, fps_r.y + fps_r.h * 0.5, state);
    try std.testing.expect(overlay.isFpsPopupOpen());
    const fps60_p = centerOf(StudioOverlay.fpsOptionRect(StudioOverlay.fpsPopupRect(layout), 4));
    try std.testing.expectEqual(UiAction{ .set_fps = 60.0 }, overlay.handlePointerDown(fps60_p[0], fps60_p[1], state).action);
    _ = overlay.handlePointerUp(fps60_p[0], fps60_p[1], state);
    try std.testing.expect(!overlay.isFpsPopupOpen());

    const scrub = StudioOverlay.timelineScrubRect(layout.timeline_bar);
    const scrub_act = overlay.handlePointerDown(scrub.x + scrub.w, scrub.y + 4.0, state).action;
    try std.testing.expectEqual(UiAction{ .set_step = 9 }, scrub_act);
    _ = overlay.handlePointerUp(scrub.x + scrub.w, scrub.y + 4.0, state);

    // Gizmo click
    const projected = projectGizmoAxes(layout.gizmo_center, state.cam_basis);
    const gizmo_act = overlay.handlePointerDown(projected[2].tip_x, projected[2].tip_y, state).action;
    try std.testing.expectEqual(UiAction{ .apply_preset = projected[2].preset }, gizmo_act);
    _ = overlay.handlePointerUp(projected[2].tip_x, projected[2].tip_y, state);
}

test "StudioOverlay file picker navigation, natural sorting, scroll, and file selection" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    try tmp.dir.createDir(std.testing.io, "sub_folder", .default_dir);
    {
        const f1 = try tmp.dir.createFile(std.testing.io, "step_10.vtk", .{});
        f1.close(std.testing.io);
        const f2 = try tmp.dir.createFile(std.testing.io, "step_2.vtk", .{});
        f2.close(std.testing.io);
        const f3 = try tmp.dir.createFile(std.testing.io, "ignored.txt", .{});
        f3.close(std.testing.io);
        const f4 = try tmp.dir.createFile(std.testing.io, "sub_folder/inner.vtu", .{});
        f4.close(std.testing.io);
    }

    var dir_path_buf: [4096]u8 = undefined;
    const dir_len = try tmp.dir.realPath(std.testing.io, &dir_path_buf);
    const tmp_path = dir_path_buf[0..dir_len];

    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    overlay.navigateToSlice(tmp_path);
    overlay.openFilePicker();

    // Directories first, then natural-sorted supported files (ignored.txt excluded)
    try std.testing.expectEqual(@as(usize, 3), overlay.entries.items.len);
    try std.testing.expect(overlay.entries.items[0].is_dir);
    try std.testing.expectEqualStrings("sub_folder", overlay.entries.items[0].name);
    try std.testing.expect(!overlay.entries.items[1].is_dir);
    try std.testing.expectEqualStrings("step_2.vtk", overlay.entries.items[1].name);
    try std.testing.expectEqualStrings("step_10.vtk", overlay.entries.items[2].name);

    const state = testState(false, false, 1);
    const layout = overlay.computeLayout(state);
    const list_r = StudioOverlay.pickerListRect(layout.picker_card, overlay.shortcutItems());

    // Scroll inside modal returns true
    try std.testing.expect(overlay.handleScroll(list_r.x + 10.0, list_r.y + 10.0, -1.0, state));

    // Click row 0 ("sub_folder") -> navigates into sub_folder
    const nav_res = overlay.handlePointerDown(list_r.x + 20.0, list_r.y + 16.0, state);
    try std.testing.expectEqual(UiAction.none, nav_res.action);
    try std.testing.expect(nav_res.consumed and nav_res.visual_changed);
    _ = overlay.handlePointerUp(list_r.x + 20.0, list_r.y + 16.0, state);
    try std.testing.expect(overlay.isFilePickerOpen());
    try std.testing.expectEqual(@as(usize, 1), overlay.entries.items.len);
    try std.testing.expectEqualStrings("inner.vtu", overlay.entries.items[0].name);

    // Click row 0 ("inner.vtu") -> returns .load_path and closes picker
    const load_act = overlay.handlePointerDown(list_r.x + 20.0, list_r.y + 16.0, state).action;
    try std.testing.expectEqual(std.meta.activeTag(UiAction{ .load_path = "" }), std.meta.activeTag(load_act));
    try std.testing.expect(std.mem.endsWith(u8, load_act.load_path, "sub_folder/inner.vtu"));
    try std.testing.expect(!overlay.isFilePickerOpen());
}

test "StudioOverlay edge cases: zero-size/NaN safety, scroll clamping, up-nav, and atlasPtr" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    try std.testing.expect(overlay.atlasPtr() == &overlay.atlas);

    // Zero viewport dimensions and non-finite numeric fields must not emit NaN vertices
    var bad_state = testState(true, true, 5);
    bad_state.width = 0;
    bad_state.height = 0;
    bad_state.scalar_min = std.math.nan(f32);
    bad_state.scalar_max = std.math.inf(f32);
    bad_state.slice_pos = std.math.nan(f32);
    bad_state.fps = -10.0;
    bad_state.step_time = std.math.nan(f64);

    const verts = try overlay.buildVertices(bad_state);
    try std.testing.expect(verts.len > 0);
    for (verts) |v| {
        try std.testing.expect(std.math.isFinite(v.pos_px[0]) and std.math.isFinite(v.pos_px[1]));
    }

    const hud = try overlay.buildHudOnlyVertices(bad_state);
    try std.testing.expect(hud.len > 0);
    for (hud) |v| {
        try std.testing.expect(std.math.isFinite(v.pos_px[0]) and std.math.isFinite(v.pos_px[1]));
    }

    // Create directory with 20 supported files to verify scrolling and up-navigation
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.createDir(std.testing.io, "child", .default_dir);
    for (0..20) |i| {
        var name_buf: [32]u8 = undefined;
        const fname = try std.fmt.bufPrint(&name_buf, "mesh_{d}.csv", .{i});
        const f = try tmp.dir.createFile(std.testing.io, fname, .{});
        f.close(std.testing.io);
    }

    var dir_path_buf: [4096]u8 = undefined;
    const dir_len = try tmp.dir.realPath(std.testing.io, &dir_path_buf);
    const tmp_path = dir_path_buf[0..dir_len];

    overlay.navigateToSlice(tmp_path);
    overlay.openFilePicker();
    try std.testing.expectEqual(@as(usize, 21), overlay.entries.items.len);

    const state = testState(false, false, 1);
    const layout = overlay.computeLayout(state);
    const list_r = StudioOverlay.pickerListRect(layout.picker_card, overlay.shortcutItems());

    try std.testing.expect(overlay.handleScroll(list_r.x + 10.0, list_r.y + 10.0, -2.0, state));
    try std.testing.expect(overlay.scroll_offset > 0);
    try std.testing.expect(overlay.handleScroll(list_r.x + 10.0, list_r.y + 10.0, 5.0, state));
    try std.testing.expectEqual(@as(usize, 0), overlay.scroll_offset);

    // Navigate into child then click [↑ 上のフォルダ]
    _ = overlay.handlePointerDown(list_r.x + 20.0, list_r.y + 16.0, state);
    try std.testing.expectEqual(@as(usize, 0), overlay.entries.items.len);
    const up_btn = StudioOverlay.pickerUpRect(layout.picker_card);
    _ = overlay.handlePointerDown(up_btn.x + up_btn.w * 0.5, up_btn.y + up_btn.h * 0.5, state);
    try std.testing.expectEqual(@as(usize, 21), overlay.entries.items.len);

    // Click close button closes modal
    const close_btn = StudioOverlay.pickerCloseRect(layout.picker_card);
    _ = overlay.handlePointerDown(close_btn.x + close_btn.w * 0.5, close_btn.y + close_btn.h * 0.5, state);
    try std.testing.expect(!overlay.isFilePickerOpen());
}

fn centerOf(r: Rect) [2]f32 {
    return .{ r.x + r.w * 0.5, r.y + r.h * 0.5 };
}

fn rectsIntersect(a: Rect, b: Rect) bool {
    return a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h;
}

fn colorNear(a: [4]f32, b: [4]f32) bool {
    for (0..4) |i| {
        if (@abs(a[i] - b[i]) > 1e-4) return false;
    }
    return true;
}

/// True when a mode 0 fill vertex of `color` lies inside `area` (grown by 1.5px),
/// or anywhere when `area` is null.
fn hasFillColor(verts: []const UiVertex, area: ?Rect, color: [4]f32) bool {
    for (verts) |v| {
        if (v.params[3] != 0.0 or !colorNear(v.color, color)) continue;
        if (area) |r| {
            if (!grow(r, 1.5, 1.5).contains(v.pos_px[0], v.pos_px[1])) continue;
        }
        return true;
    }
    return false;
}

fn hasColor(verts: []const UiVertex, color: [4]f32) bool {
    for (verts) |v| {
        if (colorNear(v.color, color)) return true;
    }
    return false;
}

test "StudioOverlay tracks hover without dragging and reports visual_changed" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    const state = testState(true, false, 10);
    const layout = overlay.computeLayout(state);

    // Moving over the empty viewport changes nothing on screen.
    const r0 = overlay.handlePointerMove(640.0, 360.0, state);
    try std.testing.expect(!r0.visual_changed);
    try std.testing.expect(!r0.consumed);

    // T068: ［全体表示］ (［フォルダを開く］ moved to 「ファイル」).
    const btn = overlay.uiControlRect(state, .{ .view = .fit_all }).?;
    const plain = try gpa.dupe(UiVertex, try overlay.buildVertices(state));
    defer gpa.free(plain);

    const r1 = overlay.handlePointerMove(btn.x + 5.0, btn.y + 5.0, state);
    try std.testing.expect(r1.visual_changed);
    try std.testing.expect(r1.consumed);

    const hover_color = design_tokens.widgetStyle(&design_tokens.dark, .control, .hover).container;
    const hovered = try overlay.buildVertices(state);
    try std.testing.expect(hasFillColor(hovered, btn, hover_color));
    try std.testing.expect(!hasFillColor(plain, btn, hover_color));

    // Same widget: no redraw needed.
    try std.testing.expect(!overlay.handlePointerMove(btn.x + 9.0, btn.y + 7.0, state).visual_changed);

    // Other widget families track hover too, and leaving the UI clears it.
    const tl = StudioOverlay.timelineBtnRect(layout.timeline_bar, 1);
    try std.testing.expect(overlay.handlePointerMove(tl.x + 4.0, tl.y + 4.0, state).visual_changed);
    const scrub = StudioOverlay.timelineScrubRect(layout.timeline_bar);
    try std.testing.expect(overlay.handlePointerMove(scrub.x + 30.0, scrub.y + 4.0, state).visual_changed);
    try std.testing.expect(overlay.handlePointerMove(640.0, 360.0, state).visual_changed);
    try std.testing.expectEqual(WidgetKind.none, overlay.hover_id.kind);
}

test "StudioOverlay pressed State Layer is set on press and cleared on release" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    const state = testState(true, false, 10);
    const layout = overlay.computeLayout(state);
    const loop_r = StudioOverlay.timelineBtnRect(layout.timeline_bar, 3);
    const p = centerOf(loop_r);

    const down = overlay.handlePointerDown(p[0], p[1], state);
    try std.testing.expect(down.visual_changed);
    try std.testing.expect(down.consumed);
    try std.testing.expectEqual(UiAction.toggle_loop, down.action);
    try std.testing.expectEqual(WidgetKind.timeline_btn, overlay.pressed_id.kind);

    // Pressed + hovered + active (loop on) container, pushed down by pressed_offset_px.
    const t = &design_tokens.dark;
    const pressed_style = design_tokens.widgetStyleFlags(t, .control, .{ .hovered = true, .pressed = true, .active = true });
    const verts = try overlay.buildVertices(state);
    try std.testing.expect(hasFillColor(verts, loop_r, pressed_style.container));
    var found_offset = false;
    for (verts) |v| {
        if (v.params[3] == 0.0 and colorNear(v.color, pressed_style.container) and
            @abs(v.pos_px[1] - (loop_r.y + t.pressed_offset_px)) < 0.01) found_offset = true;
    }
    try std.testing.expect(found_offset);

    const up = overlay.handlePointerUp(p[0], p[1], state);
    try std.testing.expect(up.visual_changed);
    try std.testing.expectEqual(WidgetKind.none, overlay.pressed_id.kind);

    // A release with nothing pressed (e.g. end of a camera drag) changes nothing.
    const up2 = overlay.handlePointerUp(p[0], p[1], state);
    try std.testing.expect(!up2.visual_changed);
    try std.testing.expect(!up2.consumed);
}

test "StudioOverlay Display Settings card: theme toggle, representation, background, sliders" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    var state = testState(true, false, 10);
    const layout = overlay.computeLayout(state);

    // T068: ［表示設定］ is gone (its choices are the right panel's sections);
    // today's card stays for the background until T073's settings card.
    overlay.display_panel_open = true;

    const card = layout.display_section;
    try std.testing.expect(overlay.isPointerOverUi(card.x + 4.0, card.y + 4.0, state));

    // Theme choices (`UI-024`): ダーク and ライト each set their own value,
    // so pressing the current one again changes nothing.
    const dark_p = centerOf(StudioOverlay.displayThemeRect(card, 0));
    const dark_res = overlay.handlePointerDown(dark_p[0], dark_p[1], state);
    try std.testing.expect(dark_res.consumed);
    try std.testing.expectEqual(UiAction{ .set_theme = .dark }, dark_res.action);
    _ = overlay.handlePointerUp(dark_p[0], dark_p[1], state);
    const theme_p = centerOf(StudioOverlay.displayThemeRect(card, 1));
    try std.testing.expect(overlay.handlePointerMove(theme_p[0], theme_p[1], state).visual_changed);
    const theme_res = overlay.handlePointerDown(theme_p[0], theme_p[1], state);
    try std.testing.expect(theme_res.visual_changed and theme_res.consumed);
    try std.testing.expectEqual(UiAction{ .set_theme = .light }, theme_res.action);
    _ = overlay.handlePointerUp(theme_p[0], theme_p[1], state);

    // The host applies it; the next frame is drawn with Light tokens.
    const dark_verts = try gpa.dupe(UiVertex, try overlay.buildVertices(state));
    defer gpa.free(dark_verts);
    try std.testing.expect(hasFillColor(dark_verts, null, design_tokens.dark.surface_card));
    state.display.setTheme(.light);
    const light_verts = try overlay.buildVertices(state);
    try std.testing.expect(hasFillColor(light_verts, null, design_tokens.light.surface_card));
    try std.testing.expect(!hasFillColor(light_verts, null, design_tokens.dark.surface_card));

    // Representation and background presets.
    const wire_p = centerOf(StudioOverlay.displayReprRect(card, 2));
    try std.testing.expectEqual(UiAction{ .set_representation = .wireframe }, overlay.handlePointerDown(wire_p[0], wire_p[1], state).action);
    _ = overlay.handlePointerUp(wire_p[0], wire_p[1], state);
    const black_p = centerOf(StudioOverlay.displayBgRect(card, 3));
    try std.testing.expectEqual(UiAction{ .set_background_preset = .pure_black }, overlay.handlePointerDown(black_p[0], black_p[1], state).action);
    _ = overlay.handlePointerUp(black_p[0], black_p[1], state);

    // Point size slider: press at the right end, drag to the left end.
    const ps = StudioOverlay.displayPointSliderRect(card);
    const ps_y = ps.y + ps.h * 0.5;
    try std.testing.expectEqual(UiAction{ .set_point_size = 32.0 }, overlay.handlePointerDown(ps.x + ps.w, ps_y, state).action);
    const drag = overlay.handlePointerMove(ps.x - 50.0, ps_y + 40.0, state);
    try std.testing.expect(drag.visual_changed);
    try std.testing.expectEqual(UiAction{ .set_point_size = 1.0 }, drag.action);
    _ = overlay.handlePointerUp(ps.x, ps_y, state);

    // Line width slider is Disabled without wideLines, enabled with it.
    const ls = StudioOverlay.displayLineSliderRect(card);
    const ls_mid = [2]f32{ ls.x + ls.w * 0.5, ls.y + ls.h * 0.5 };
    const disabled_res = overlay.handlePointerDown(ls_mid[0], ls_mid[1], state);
    try std.testing.expectEqual(UiAction.none, disabled_res.action);
    try std.testing.expect(disabled_res.consumed);
    _ = overlay.handlePointerUp(ls_mid[0], ls_mid[1], state);
    state.wide_lines_supported = true;
    try std.testing.expectEqual(UiAction{ .set_line_width = 4.5 }, overlay.handlePointerDown(ls_mid[0], ls_mid[1], state).action);
    _ = overlay.handlePointerUp(ls_mid[0], ls_mid[1], state);
}

test "StudioOverlay variable card selects point/cell scalars and time variables" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    const scalars = [_]ScalarChoice{
        .{ .domain = .point, .name = "temperature" },
        .{ .domain = .cell, .name = "pressure" },
    };
    const axes = [_]TimeAxisChoice{
        .{ .kind = .pvd_timestep, .name = "timestep" },
        .{ .kind = .sequence_index, .name = "sequence_index" },
    };
    var state = testState(true, false, 10);
    state.scalar_choices = &scalars;
    state.active_scalar_idx = 1;
    state.time_axis_choices = &axes;
    // T069: the 「変数」 section of the left panel has a row for every choice.
    const geo = overlay.leftGeo(state).?;
    try std.testing.expect(StudioOverlay.leftPartRect(geo, state, WidgetId.at(.scalar_row, 2)) != null);
    try std.testing.expect(StudioOverlay.leftPartRect(geo, state, WidgetId.at(.scalar_row, 3)) == null);
    try std.testing.expect(StudioOverlay.leftPartRect(geo, state, WidgetId.at(.time_row, 1)) != null);
    try std.testing.expect(StudioOverlay.leftPartRect(geo, state, WidgetId.at(.time_row, 2)) == null);

    // T068: the 「変数」 section is shown with no press (［変数］ is gone).
    try std.testing.expect((try overlay.buildVertices(state)).len > 0);

    try std.testing.expectEqual(UiAction{ .set_active_scalar = null }, try t069PressLeft(&overlay, state, WidgetId.at(.scalar_row, 0)));
    try std.testing.expectEqual(UiAction{ .set_active_scalar = 0 }, try t069PressLeft(&overlay, state, WidgetId.at(.scalar_row, 1)));
    try std.testing.expectEqual(UiAction{ .set_active_scalar = 1 }, try t069PressLeft(&overlay, state, WidgetId.at(.scalar_row, 2)));
    try std.testing.expectEqual(UiAction{ .set_time_axis = 1 }, try t069PressLeft(&overlay, state, WidgetId.at(.time_row, 1)));
    try std.testing.expectEqual(UiAction.scan_time_sources, try t069PressLeft(&overlay, state, .{ .kind = .scan_btn }));

    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("cell:pressure", scalarChoiceLabel(&buf, state, 1));
    try std.testing.expectEqualStrings("timestep", activeTimeAxisName(state));
}

test "StudioOverlay picker shows WSLg Downloads shortcuts and folder mode" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "home", .default_dir);
    try tmp.dir.createDir(io, "home/Downloads", .default_dir);
    try tmp.dir.createDir(io, "Users", .default_dir);
    try tmp.dir.createDir(io, "Users/alice", .default_dir);
    try tmp.dir.createDir(io, "Users/alice/Downloads", .default_dir);
    try tmp.dir.createDir(io, "Users/alice/Downloads/results", .default_dir);

    var base_buf: [4096]u8 = undefined;
    const base_len = try tmp.dir.realPath(io, &base_buf);
    const base = base_buf[0..base_len];
    const home = try std.fs.path.join(gpa, &.{ base, "home" });
    defer gpa.free(home);
    const users_root = try std.fs.path.join(gpa, &.{ base, "Users" });
    defer gpa.free(users_root);
    const win_downloads = try std.fs.path.join(gpa, &.{ base, "Users", "alice", "Downloads" });
    defer gpa.free(win_downloads);

    var overlay = try StudioOverlay.init(io, gpa, mf.data, 1024);
    defer overlay.deinit();
    try overlay.setShortcutInputs(.{ .home = home, .user = "alice", .wsl_users_root = users_root });

    const items = overlay.shortcutItems();
    var win_idx: ?usize = null;
    var has_downloads = false;
    for (items, 0..) |item, i| {
        if (std.mem.eql(u8, item.label_jp, paths.label_windows_downloads)) win_idx = i;
        if (std.mem.eql(u8, item.label_jp, paths.label_downloads)) has_downloads = true;
    }
    try std.testing.expect(has_downloads);
    try std.testing.expect(win_idx != null);
    try std.testing.expectEqualStrings(win_downloads, items[win_idx.?].abs_path);

    const state = testState(false, false, 1);
    const layout = overlay.computeLayout(state);
    overlay.openFilePicker();
    try std.testing.expect((try overlay.buildVertices(state)).len > 0);

    // One click on ［Windows ダウンロード］ moves the picker there.
    const sc = StudioOverlay.pickerShortcutRect(layout.picker_card, items, win_idx.?);
    try std.testing.expect(sc.w > 0.0 and layout.picker_card.contains(sc.x + sc.w, sc.y + sc.h));
    const sc_p = centerOf(sc);
    try std.testing.expect(overlay.handlePointerMove(sc_p[0], sc_p[1], state).visual_changed);
    const nav = overlay.handlePointerDown(sc_p[0], sc_p[1], state);
    try std.testing.expect(nav.visual_changed and nav.consumed);
    try std.testing.expectEqual(UiAction.none, nav.action);
    try std.testing.expectEqualStrings(win_downloads, overlay.current_dir.items);
    _ = overlay.handlePointerUp(sc_p[0], sc_p[1], state);
    overlay.closeFilePicker();

    // Folder mode lists folders only and returns the chosen folder.
    overlay.openFolderPicker();
    try std.testing.expectEqual(PickerMode.choose_folder, overlay.pickerMode());
    try std.testing.expectEqual(@as(usize, 1), overlay.entries.items.len);
    try std.testing.expect((try overlay.buildVertices(state)).len > 0);
    const sel_p = centerOf(StudioOverlay.pickerSelectFolderRect(layout.picker_card));
    const sel = overlay.handlePointerDown(sel_p[0], sel_p[1], state);
    try std.testing.expect(sel.visual_changed);
    try std.testing.expectEqualStrings(win_downloads, sel.action.folder_selected);
    try std.testing.expect(!overlay.isFilePickerOpen());
}

test "StudioOverlay modal closes in the same event via ×, ［閉じる］, and outside click" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();
    // Keep the test independent of the real HOME / WSL folders.
    try overlay.setShortcutInputs(.{});

    const state = testState(true, false, 10);
    const layout = overlay.computeLayout(state);
    const card = layout.picker_card;
    const points = [_][2]f32{
        centerOf(StudioOverlay.modalCloseXRect(card)),
        centerOf(StudioOverlay.pickerCloseRect(card)),
        .{ card.x - 120.0, card.y + card.h * 0.5 },
    };

    for (points) |p| {
        overlay.openFilePicker();
        try std.testing.expect(overlay.isFilePickerOpen());
        try std.testing.expect(hasColor(try overlay.buildVertices(state), design_tokens.dark.scrim));

        const res = overlay.handlePointerDown(p[0], p[1], state);
        try std.testing.expect(!overlay.isFilePickerOpen());
        try std.testing.expect(res.visual_changed);
        // Consumed: the closing click must not start a camera drag.
        try std.testing.expect(res.consumed);
        try std.testing.expectEqual(UiAction.none, res.action);
        try std.testing.expectEqual(WidgetKind.none, overlay.pressed_id.kind);
        _ = overlay.handlePointerUp(p[0], p[1], state);

        // The very next frame no longer contains the modal scrim.
        try std.testing.expect(!hasColor(try overlay.buildVertices(state), design_tokens.dark.scrim));
    }
}

test "StudioOverlay left-column panels do not overlap other cards" {
    const scalars = [_]ScalarChoice{
        .{ .domain = .point, .name = "a" }, .{ .domain = .point, .name = "b" },
        .{ .domain = .point, .name = "c" }, .{ .domain = .cell, .name = "d" },
        .{ .domain = .cell, .name = "e" },  .{ .domain = .cell, .name = "f" },
        .{ .domain = .cell, .name = "g" },  .{ .domain = .cell, .name = "h" },
    };
    const axes = [_]TimeAxisChoice{
        .{ .kind = .field_time_value, .name = "TimeValue" },
        .{ .kind = .csv_column, .name = "t" },
        .{ .kind = .sequence_index, .name = "sequence_index" },
    };
    const sizes = [_][2]u32{ .{ 1280, 720 }, .{ 1024, 768 }, .{ 1920, 1080 } };
    for (sizes) |size| {
        for ([_]bool{ false, true }) |slice_on| {
            var state = testState(true, slice_on, 10);
            state.width = size[0];
            state.height = size[1];
            state.scalar_choices = &scalars;
            state.time_axis_choices = &axes;
            const layout = StudioOverlay.layoutFor(.{}, state);
            // T069: the variable card is the left panel's 「変数」 section now.
            // T070: the slice card and the right HUD card are the right panel's sections now.
            for ([_]Rect{layout.display_section}) |panel| {
                try std.testing.expect(!rectsIntersect(panel, layout.shell.right_panel.?));
                try std.testing.expect(!rectsIntersect(panel, layout.timeline_bar));
                try std.testing.expect(!rectsIntersect(panel, layout.toolbar));
                try std.testing.expect(!rectsIntersect(panel, layout.gizmo_box));
            }
        }
    }
}

test "StudioOverlay export modal closes in the same event via ×, ［閉じる］, and outside click" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    const state = testState(true, false, 10);
    const card = overlay.computeLayout(state).export_card;
    // 011: the export modal has its own `×` and ［閉じる］ left of ［書き出し］
    // (`contracts/screen-layout.md` 7.3, 7.4); only where they are pressed changed.
    const points = [_][2]f32{
        centerOf(StudioOverlay.exportCloseXRect(card)),
        centerOf(StudioOverlay.exportFooterCloseRect(card)),
        .{ card.x - 60.0, card.y + card.h * 0.5 },
    };

    for (points) |p| {
        overlay.openExportModal(null);
        try std.testing.expect(overlay.isExportModalOpen());
        // The modal blocks the 3D viewport everywhere while open.
        try std.testing.expect(overlay.isPointerOverUi(640.0, 360.0, state));
        try std.testing.expect(hasColor(try overlay.buildVertices(state), design_tokens.dark.scrim));

        const res = overlay.handlePointerDown(p[0], p[1], state);
        try std.testing.expect(!overlay.isExportModalOpen());
        try std.testing.expect(res.visual_changed);
        try std.testing.expect(res.consumed);
        try std.testing.expectEqual(UiAction.none, res.action);
        try std.testing.expectEqual(WidgetKind.none, overlay.pressed_id.kind);
        _ = overlay.handlePointerUp(p[0], p[1], state);

        // The very next frame no longer contains the modal scrim.
        try std.testing.expect(!hasColor(try overlay.buildVertices(state), design_tokens.dark.scrim));
    }
}

test "StudioOverlay export modal: format switch changes the settings rows, WebM disables H.264" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    const state = testState(true, false, 10);
    const card = overlay.computeLayout(state).export_card;

    // ［動画出力］ preselects a video format; ［画像保存］ a still one.
    overlay.openExportModal(.video);
    try std.testing.expectEqual(export_config.ExportFormat.mp4, overlay.export_settings.format);
    overlay.closeExportModal();
    overlay.openExportModal(.still);
    try std.testing.expectEqual(export_config.ExportFormat.png, overlay.export_settings.format);

    // PNG: compression levels.
    try std.testing.expectEqualSlices(ExportSection, &.{.png_compression}, exportSectionsFor(.png));
    try std.testing.expect((try overlay.buildVertices(state)).len > 0);
    const best_p = centerOf(StudioOverlay.rowSlot(StudioOverlay.exportSectionCtrlRect(card, 0), png_levels.len, 3, 120.0));
    try std.testing.expect(overlay.handlePointerDown(best_p[0], best_p[1], state).visual_changed);
    _ = overlay.handlePointerUp(best_p[0], best_p[1], state);
    try std.testing.expectEqual(png_writer.PngCompressionLevel.best, overlay.export_settings.png_compression);

    // JPG: the row becomes the quality slider.
    const jpg_p = centerOf(StudioOverlay.exportFormatRect(card, 1));
    const jpg_res = overlay.handlePointerDown(jpg_p[0], jpg_p[1], state);
    try std.testing.expect(jpg_res.visual_changed and jpg_res.consumed);
    _ = overlay.handlePointerUp(jpg_p[0], jpg_p[1], state);
    try std.testing.expectEqual(export_config.ExportFormat.jpg, overlay.export_settings.format);
    try std.testing.expectEqualSlices(ExportSection, &.{.jpeg_quality}, exportSectionsFor(overlay.export_settings.format));
    try std.testing.expect((try overlay.buildVertices(state)).len > 0);
    const q_track = StudioOverlay.exportJpegSliderRect(card, 0);
    const q_y = q_track.y + q_track.h * 0.5;
    _ = overlay.handlePointerDown(q_track.x, q_y, state);
    try std.testing.expectEqual(@as(u8, 1), overlay.export_settings.jpeg_quality);
    try std.testing.expect(overlay.handlePointerMove(q_track.x + q_track.w + 50.0, q_y + 30.0, state).visual_changed);
    try std.testing.expectEqual(@as(u8, 100), overlay.export_settings.jpeg_quality);
    _ = overlay.handlePointerUp(q_track.x + q_track.w, q_y, state);

    // PPM: no settings rows.
    try std.testing.expectEqual(@as(usize, 0), exportSectionsFor(.ppm).len);

    // GIF: loop count stepper (0 = forever). 011: its tab first (FR-031).
    const anim_tab_p = centerOf(StudioOverlay.exportTabRect(card, @intFromEnum(ExportTab.animation)));
    _ = overlay.handlePointerDown(anim_tab_p[0], anim_tab_p[1], state);
    _ = overlay.handlePointerUp(anim_tab_p[0], anim_tab_p[1], state);
    const gif_p = centerOf(StudioOverlay.exportFormatRect(card, 5));
    _ = overlay.handlePointerDown(gif_p[0], gif_p[1], state);
    _ = overlay.handlePointerUp(gif_p[0], gif_p[1], state);
    try std.testing.expectEqualSlices(ExportSection, &.{.loop_count}, exportSectionsFor(overlay.export_settings.format));
    const plus_p = centerOf(StudioOverlay.exportLoopRect(card, 0, 1));
    const minus_p = centerOf(StudioOverlay.exportLoopRect(card, 0, 0));
    _ = overlay.handlePointerDown(plus_p[0], plus_p[1], state);
    _ = overlay.handlePointerUp(plus_p[0], plus_p[1], state);
    _ = overlay.handlePointerDown(plus_p[0], plus_p[1], state);
    _ = overlay.handlePointerUp(plus_p[0], plus_p[1], state);
    _ = overlay.handlePointerDown(minus_p[0], minus_p[1], state);
    _ = overlay.handlePointerUp(minus_p[0], minus_p[1], state);
    try std.testing.expectEqual(@as(u16, 1), overlay.export_settings.loop_count);

    // MP4: codec, CRF, and speed preset rows. 011: its tab first (FR-031).
    const video_tab_p = centerOf(StudioOverlay.exportTabRect(card, @intFromEnum(ExportTab.video)));
    _ = overlay.handlePointerDown(video_tab_p[0], video_tab_p[1], state);
    _ = overlay.handlePointerUp(video_tab_p[0], video_tab_p[1], state);
    const mp4_p = centerOf(StudioOverlay.exportFormatRect(card, 8));
    _ = overlay.handlePointerDown(mp4_p[0], mp4_p[1], state);
    _ = overlay.handlePointerUp(mp4_p[0], mp4_p[1], state);
    try std.testing.expectEqualSlices(ExportSection, &.{ .codec, .crf, .encoder_preset }, exportSectionsFor(overlay.export_settings.format));
    try std.testing.expect((try overlay.buildVertices(state)).len > 0);
    const h265_p = centerOf(StudioOverlay.rowSlot(StudioOverlay.exportSectionCtrlRect(card, 0), video_codecs.len, 1, export_choice_max_w));
    _ = overlay.handlePointerDown(h265_p[0], h265_p[1], state);
    _ = overlay.handlePointerUp(h265_p[0], h265_p[1], state);
    try std.testing.expectEqual(export_config.VideoCodec.h265, overlay.export_settings.video_codec);
    const crf18_p = centerOf(StudioOverlay.exportCrfPresetRect(StudioOverlay.exportSectionCard(card, .mp4, 1), 1, 0));
    _ = overlay.handlePointerDown(crf18_p[0], crf18_p[1], state);
    _ = overlay.handlePointerUp(crf18_p[0], crf18_p[1], state);
    try std.testing.expectEqual(@as(u8, 18), overlay.export_settings.crf);
    const slow_p = centerOf(StudioOverlay.rowSlot(StudioOverlay.exportSectionCtrlRect(StudioOverlay.exportSectionCard(card, .mp4, 2), 2), encoder_presets.len, 2, export_choice_max_w));
    _ = overlay.handlePointerDown(slow_p[0], slow_p[1], state);
    _ = overlay.handlePointerUp(slow_p[0], slow_p[1], state);
    try std.testing.expectEqual(export_config.EncoderPreset.slow, overlay.export_settings.encoder_preset);

    // WebM: H.265 falls back to VP9, and H.264 / H.265 are Disabled.
    const webm_p = centerOf(StudioOverlay.exportFormatRect(card, 9));
    _ = overlay.handlePointerDown(webm_p[0], webm_p[1], state);
    _ = overlay.handlePointerUp(webm_p[0], webm_p[1], state);
    try std.testing.expectEqual(export_config.ExportFormat.webm, overlay.export_settings.format);
    try std.testing.expectEqual(export_config.VideoCodec.vp9, overlay.export_settings.video_codec);
    try std.testing.expect(!overlay.export_settings.codecSelectable(.h264));
    try std.testing.expect(!overlay.export_settings.codecSelectable(.h265));
    try std.testing.expect(overlay.export_settings.codecSelectable(.av1));

    const h264_r = StudioOverlay.rowSlot(StudioOverlay.exportSectionCtrlRect(card, 0), video_codecs.len, 0, export_choice_max_w);
    const h264_p = centerOf(h264_r);
    const dis_res = overlay.handlePointerDown(h264_p[0], h264_p[1], state);
    try std.testing.expect(dis_res.consumed);
    try std.testing.expectEqual(UiAction.none, dis_res.action);
    try std.testing.expectEqual(WidgetKind.none, overlay.pressed_id.kind);
    try std.testing.expectEqual(export_config.VideoCodec.vp9, overlay.export_settings.video_codec);
    _ = overlay.handlePointerUp(h264_p[0], h264_p[1], state);
    const dis_style = design_tokens.widgetStyleFlags(&design_tokens.dark, .control, .{ .disabled = true });
    if (dis_style.container[3] > 0.0) {
        try std.testing.expect(hasFillColor(try overlay.buildVertices(state), h264_r, dis_style.container));
    }

    // The settings reach `ExportConfig` and pass `validateConfig`.
    const cfg = overlay.export_settings.applyTo(.{ .mode = .timeseries });
    try std.testing.expectEqual(export_config.ExportFormat.webm, cfg.format.?);
    try std.testing.expectEqual(export_config.VideoCodec.vp9, cfg.video_codec.?);
    try std.testing.expectEqual(@as(u8, 18), cfg.crf);
    try std.testing.expectEqual(export_config.EncoderPreset.slow, cfg.encoder_preset);
    try std.testing.expectEqual(@as(u16, 1), cfg.loop_count);
    try export_config.validateConfig(cfg, "out.webm", 10);
}

test "StudioOverlay export modal: folder picker result becomes the destination, ［書き出し］ returns it" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "renders", .default_dir);
    var base_buf: [4096]u8 = undefined;
    const base_len = try tmp.dir.realPath(io, &base_buf);
    const base = base_buf[0..base_len];
    const renders = try std.fs.path.join(gpa, &.{ base, "renders" });
    defer gpa.free(renders);

    var overlay = try StudioOverlay.init(io, gpa, mf.data, 1024);
    defer overlay.deinit();
    try overlay.setShortcutInputs(.{});
    try overlay.setExportDir(base);

    const state = testState(true, false, 10);
    const layout = overlay.computeLayout(state);
    overlay.openExportModal(null);

    // ［フォルダを選択］ opens the folder picker at the current destination.
    const pick_p = centerOf(StudioOverlay.exportPickFolderRect(layout.export_card));
    const open_res = overlay.handlePointerDown(pick_p[0], pick_p[1], state);
    try std.testing.expect(open_res.consumed and open_res.visual_changed);
    _ = overlay.handlePointerUp(pick_p[0], pick_p[1], state);
    try std.testing.expect(overlay.isFilePickerOpen());
    try std.testing.expect(overlay.isExportModalOpen());
    try std.testing.expectEqual(PickerMode.choose_folder, overlay.pickerMode());
    try std.testing.expectEqualStrings(base, overlay.current_dir.items);
    try std.testing.expectEqual(@as(usize, 1), overlay.entries.items.len);
    try std.testing.expect((try overlay.buildVertices(state)).len > 0);

    // Enter "renders", then ［このフォルダを選択］.
    const list_r = StudioOverlay.pickerListRect(layout.picker_card, overlay.shortcutItems());
    _ = overlay.handlePointerDown(list_r.x + 20.0, list_r.y + 16.0, state);
    _ = overlay.handlePointerUp(list_r.x + 20.0, list_r.y + 16.0, state);
    try std.testing.expectEqualStrings(renders, overlay.current_dir.items);
    const sel_p = centerOf(StudioOverlay.pickerSelectFolderRect(layout.picker_card));
    const sel = overlay.handlePointerDown(sel_p[0], sel_p[1], state);
    _ = overlay.handlePointerUp(sel_p[0], sel_p[1], state);
    try std.testing.expectEqualStrings(renders, sel.action.folder_selected);
    try std.testing.expect(!overlay.isFilePickerOpen());
    try std.testing.expect(overlay.isExportModalOpen());
    try std.testing.expectEqualStrings(renders, overlay.exportDir());

    // Path separators are dropped from the file name.
    try overlay.setExportFileName("run/01");
    try std.testing.expectEqualStrings("run01", overlay.exportFileName());

    const submit_p = centerOf(StudioOverlay.exportSubmitRect(layout.export_card));
    const ex = overlay.handlePointerDown(submit_p[0], submit_p[1], state);
    try std.testing.expect(ex.consumed and ex.visual_changed);
    try std.testing.expect(!overlay.isExportModalOpen());
    const req = ex.action.export_media;
    try std.testing.expectEqualStrings(renders, req.dir);
    try std.testing.expectEqualStrings("run01", req.file_name);
    try std.testing.expectEqual(export_config.ExportFormat.png, req.settings.format);
    const out = try export_config.buildOutputPathAlloc(gpa, req.dir, req.file_name, req.settings.format);
    defer gpa.free(out);
    const expected = try std.fs.path.join(gpa, &.{ base, "renders", "run01.png" });
    defer gpa.free(expected);
    try std.testing.expectEqualStrings(expected, out);
    _ = overlay.handlePointerUp(submit_p[0], submit_p[1], state);

    // Reopening keeps the folder picked in this session.
    overlay.openExportModal(null);
    try std.testing.expectEqualStrings(renders, overlay.exportDir());
}

test "StudioOverlay export modal starts in the remembered folder" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "out_a", .default_dir);
    var base_buf: [4096]u8 = undefined;
    const base_len = try tmp.dir.realPath(io, &base_buf);
    const base = base_buf[0..base_len];
    const dir_a = try std.fs.path.join(gpa, &.{ base, "out_a" });
    defer gpa.free(dir_a);
    const cfg_root = try std.fs.path.join(gpa, &.{ base, "cfg" });
    defer gpa.free(cfg_root);
    const state_path = try std.fs.path.join(gpa, &.{ cfg_root, "p3", export_config.last_export_dir_file_name });
    defer gpa.free(state_path);
    try export_config.saveLastExportDir(io, state_path, dir_a);

    var overlay = try StudioOverlay.init(io, gpa, mf.data, 1024);
    defer overlay.deinit();
    const cwd_copy = try gpa.dupe(u8, overlay.exportDir());
    defer gpa.free(cwd_copy);

    // A missing state file keeps the working folder.
    const missing = try std.fs.path.join(gpa, &.{ base, "missing", "last_export_dir" });
    defer gpa.free(missing);
    try overlay.setExportStatePath(missing);
    try std.testing.expectEqualStrings(cwd_copy, overlay.exportDir());

    try overlay.setExportStatePath(state_path);
    try std.testing.expectEqualStrings(state_path, overlay.exportStatePath().?);
    try std.testing.expectEqualStrings(dir_a, overlay.exportDir());

    // Opening the modal reloads the remembered folder (e.g. after an export).
    try export_config.saveLastExportDir(io, state_path, base);
    overlay.openExportModal(null);
    try std.testing.expectEqualStrings(base, overlay.exportDir());

    // The per-OS path is derived from the config inputs (XDG on Linux).
    if (builtin.os.tag == .linux) {
        var overlay2 = try StudioOverlay.init(io, gpa, mf.data, 512);
        defer overlay2.deinit();
        try overlay2.setExportStateInputs(.{ .xdg_config_home = cfg_root, .home = base });
        try std.testing.expectEqualStrings(state_path, overlay2.exportStatePath().?);
        try std.testing.expectEqualStrings(base, overlay2.exportDir());
    }
}

test "StudioOverlay completion banner shows the full saved path and the fallback note" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    const full = "/home/alice/results/run_2026/p3_export.mp4";
    const plain = try formatExportBannerAlloc(gpa, full, .none);
    defer gpa.free(plain);
    try std.testing.expect(std.mem.indexOf(u8, plain, full) != null);
    try std.testing.expect(exportFallbackNote(.none) == null);

    const seq_path = "/home/alice/results/p3_export_frames";
    const fb = try formatExportBannerAlloc(gpa, seq_path, .ffmpeg_not_found);
    defer gpa.free(fb);
    try std.testing.expect(std.mem.indexOf(u8, fb, seq_path) != null);
    try std.testing.expect(std.mem.indexOf(u8, fb, "ffmpeg") != null);
    try std.testing.expect(std.mem.indexOf(u8, fb, "PNG 連番") != null);

    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();
    const state = testState(true, false, 10);
    const layout = overlay.computeLayout(state);

    try std.testing.expect(overlay.exportBannerPath() == null);
    const seg = "very_long_directory_name_";
    const long_path = "/mnt/c/Users/alice/Downloads/" ++ seg ++ seg ++ seg ++ seg ++ seg ++ seg ++ "/p3_export_frames";
    try overlay.showExportBanner(long_path, .ffmpeg_not_found);
    try std.testing.expectEqualStrings(long_path, overlay.exportBannerPath().?);
    try std.testing.expect((try overlay.buildVertices(state)).len > 0);

    // The path is wrapped, not cut: the lines join back to the full path.
    const box = overlay.bannerBox(layout);
    var lines: [banner_max_lines][]const u8 = undefined;
    const n = wrapByEstimate(long_path, banner_path_px, StudioOverlay.bannerTextWidth(box.w), &lines);
    try std.testing.expect(n >= 2);
    const joined = try std.mem.concat(gpa, u8, lines[0..n]);
    defer gpa.free(joined);
    try std.testing.expectEqualStrings(long_path, joined);
    try std.testing.expect(box.y + box.h <= layout.toast_box.y);

    // The banner is UI (not the camera), and its × hides it in the same event.
    const body_p = [2]f32{ box.x + 60.0, box.y + box.h - 6.0 };
    try std.testing.expect(overlay.isPointerOverUi(body_p[0], body_p[1], state));
    const close_p = centerOf(StudioOverlay.bannerCloseRect(box));
    const res = overlay.handlePointerDown(close_p[0], close_p[1], state);
    try std.testing.expect(res.consumed and res.visual_changed);
    _ = overlay.handlePointerUp(close_p[0], close_p[1], state);
    try std.testing.expect(overlay.exportBannerPath() == null);
}

test "StudioOverlay export file-name field takes key input only while focused" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();
    const state = testState(true, false, 10);
    const card = overlay.computeLayout(state).export_card;

    overlay.openExportModal(null);
    try std.testing.expect(!overlay.isTextInputActive());
    try std.testing.expect(!overlay.handleTextKey(.{ .char = 'x' }).consumed);
    try std.testing.expectEqualStrings(default_export_file_name, overlay.exportFileName());

    const name_p = centerOf(StudioOverlay.exportNameFieldRect(card));
    try std.testing.expect(overlay.handlePointerDown(name_p[0], name_p[1], state).visual_changed);
    _ = overlay.handlePointerUp(name_p[0], name_p[1], state);
    try std.testing.expect(overlay.isTextInputActive());
    try std.testing.expect((try overlay.buildVertices(state)).len > 0);

    for (0..default_export_file_name.len) |_| _ = overlay.handleTextKey(.backspace);
    try std.testing.expectEqualStrings("", overlay.exportFileName());

    // ［書き出し］ is Disabled while the name is empty.
    const submit_p = centerOf(StudioOverlay.exportSubmitRect(card));
    try std.testing.expectEqual(UiAction.none, overlay.handlePointerDown(submit_p[0], submit_p[1], state).action);
    _ = overlay.handlePointerUp(submit_p[0], submit_p[1], state);
    try std.testing.expect(overlay.isExportModalOpen());
    try std.testing.expect(!overlay.isTextInputActive());

    _ = overlay.handlePointerDown(name_p[0], name_p[1], state);
    _ = overlay.handlePointerUp(name_p[0], name_p[1], state);
    for ([_]u21{ 'ケ', 'ー', 'ス', '/', ' ', '1' }) |cp| {
        try std.testing.expect(overlay.handleTextKey(.{ .char = cp }).consumed);
    }
    try std.testing.expectEqualStrings("ケース 1", overlay.exportFileName());
    try std.testing.expect(overlay.handleTextKey(.backspace).visual_changed);
    try std.testing.expectEqualStrings("ケース ", overlay.exportFileName());
    _ = overlay.handleTextKey(.backspace);
    _ = overlay.handleTextKey(.backspace);
    try std.testing.expectEqualStrings("ケー", overlay.exportFileName());

    const enter = overlay.handleTextKey(.enter);
    try std.testing.expectEqualStrings("ケー", enter.action.export_media.file_name);
    try std.testing.expect(!overlay.isExportModalOpen());
    try std.testing.expect(!overlay.isTextInputActive());
}

test "resolveGuiExport with untouched settings keeps the pre-009 export (window size, motion by step count)" {
    var s = ExportSettings{};
    const still = resolveGuiExport(s, 10, 1280, 720);
    try std.testing.expectEqual(export_config.AnimationMode.snapshot, still.mode);
    try std.testing.expectEqual([2]u32{ 1280, 720 }, [2]u32{ still.width, still.height });
    s.setFormat(.gif);
    try std.testing.expectEqual(GuiExportPlan{ .width = 1280, .height = 720, .mode = .timeseries, .frame_count = 10 }, resolveGuiExport(s, 10, 1280, 720));
    try std.testing.expectEqual(GuiExportPlan{ .width = 64, .height = 4320, .mode = .turntable, .frame_count = 60 }, resolveGuiExport(s, 1, 40, 5000));
}

// ---------------------------------------------------------------------------
// The export settings modal laid out by 011 (FR-031, FR-024, SC-011-2,
// `contracts/screen-layout.md` 7). T079 wrote these over the 009 layout tests
// (SC-009-3, `contracts/export-modal.md` 5): the card, its two forms and the
// window matrix stay; the rows, the label column 104, the controls 544, the
// tabs, the check boxes and the footer order are 011's. The expected places
// are the numbers of `contracts/screen-layout.md` 7 kept here; the drawn
// places are the parts the build records on the modal layer (`DrawnPart`),
// so the tests do not read the rect functions they check. Red until T081.
// ---------------------------------------------------------------------------

/// Tops from the card top in one form (`contracts/screen-layout.md` 7.1, 7.2).
const T079Form = struct {
    card_h: f32,
    /// Heading band (the export mark, 「書き出し設定」, `×`): 0 .. `header_h`.
    header_h: f32,
    /// Height of 「出力タイプ＆形式」「オーバーレイ表示」「保存先・ファイル名」.
    heading_h: f32,
    ctrl_h: f32,
    output_heading: f32,
    tabs: f32,
    format: f32,
    motion: f32,
    /// 「大きさ」 first and second line.
    size: [2]f32,
    /// Settings rows of the still and animation formats.
    settings: [3]f32,
    /// Video: codec, the note box (top, bottom), CRF, speed.
    codec: f32,
    note: [2]f32,
    crf: f32,
    speed: f32,
    overlay_heading: f32,
    checks: f32,
    dest_heading: f32,
    name: f32,
    dir: f32,
    /// Footer top and bottom.
    footer: [2]f32,
};

const t079_standard = T079Form{
    .card_h = 586.0,
    .header_h = 44.0,
    .heading_h = 18.0,
    .ctrl_h = 30.0,
    .output_heading = 48.0,
    .tabs = 70.0,
    .format = 106.0,
    .motion = 142.0,
    .size = .{ 178.0, 214.0 },
    .settings = .{ 250.0, 286.0, 322.0 },
    .codec = 250.0,
    .note = .{ 286.0, 322.0 },
    .crf = 322.0,
    .speed = 358.0,
    .overlay_heading = 394.0,
    .checks = 416.0,
    .dest_heading = 452.0,
    .name = 474.0,
    .dir = 510.0,
    .footer = .{ 546.0, 576.0 },
};

const t079_compact = T079Form{
    .card_h = 516.0,
    .header_h = 40.0,
    .heading_h = 16.0,
    .ctrl_h = 28.0,
    .output_heading = 42.0,
    .tabs = 60.0,
    .format = 92.0,
    .motion = 124.0,
    .size = .{ 156.0, 188.0 },
    .settings = .{ 220.0, 252.0, 284.0 },
    .codec = 220.0,
    .note = .{ 252.0, 284.0 },
    .crf = 284.0,
    .speed = 316.0,
    .overlay_heading = 348.0,
    .checks = 366.0,
    .dest_heading = 398.0,
    .name = 416.0,
    .dir = 448.0,
    .footer = .{ 482.0, 510.0 },
};

/// Widths of `contracts/screen-layout.md` 7.1 and 7.3.
const t079_label_w: f32 = 104.0;
const t079_size_window_w: f32 = 196.0;
const t079_size_preset_w: f32 = 89.0;
const t079_size_gap: f32 = 6.0;
const t079_size_custom_w: f32 = 72.0;
/// From the left of the control column to the 「その他」 fields and the range
/// (89 + 6 + 72 + 8, then 「幅」14 + 4, …; 411 for the range).
const t079_width_field_dx: f32 = 193.0;
const t079_height_field_dx: f32 = 315.0;
const t079_range_dx: f32 = 411.0;
const t079_size_field_w: f32 = 64.0;
const t079_range_text = "64〜7680 × 64〜4320";
const t079_ext_w: f32 = 60.0;
const t079_pick_w: f32 = 150.0;
const t079_check_w: f32 = 150.0;
const t079_footer_btn_w: f32 = 96.0;
const t079_choice_max_w: f32 = 120.0;
const t079_motion_w: f32 = 120.0;
const t079_tab_labels = [_][]const u8{ "静止画", "アニメーション", "動画" };

/// Columns of the card `card` in its form.
const T079Geo = struct {
    card: Rect,
    form: T079Form,
    /// Inner width (headings, tabs, check boxes, footer).
    inner_x: f32,
    inner_w: f32,
    /// Control column right of the label column.
    ctrl_x: f32,
    ctrl_w: f32,

    fn of(card: Rect) ?T079Geo {
        const form = if (card.h == t079_standard.card_h) t079_standard else if (card.h == t079_compact.card_h) t079_compact else return null;
        return .{ .card = card, .form = form, .inner_x = card.x + 16.0, .inner_w = card.w - 32.0, .ctrl_x = card.x + 120.0, .ctrl_w = card.w - 136.0 };
    }

    fn row(g: T079Geo, top: f32) Rect {
        return .{ .x = g.ctrl_x, .y = g.card.y + top, .w = g.ctrl_w, .h = g.form.ctrl_h };
    }

    fn label(g: T079Geo, top: f32) Rect {
        return .{ .x = g.card.x + 16.0, .y = g.card.y + top, .w = t079_label_w, .h = g.form.ctrl_h };
    }

    fn heading(g: T079Geo, top: f32) Rect {
        return .{ .x = g.inner_x, .y = g.card.y + top, .w = g.inner_w, .h = g.form.heading_h };
    }

    /// Tops of the settings rows of `format`.
    fn settingsTops(g: T079Geo, format: export_config.ExportFormat) [3]f32 {
        return if (format.kind() == .video) .{ g.form.codec, g.form.crf, g.form.speed } else g.form.settings;
    }

    fn noteBox(g: T079Geo) Rect {
        return .{ .x = g.ctrl_x, .y = g.card.y + g.form.note[0], .w = g.ctrl_w, .h = g.form.note[1] - g.form.note[0] };
    }

    fn rangeBox(g: T079Geo) Rect {
        return .{ .x = g.ctrl_x + t079_range_dx, .y = g.card.y + g.form.size[1], .w = g.ctrl_w - t079_range_dx, .h = g.form.ctrl_h };
    }

    fn extBox(g: T079Geo) Rect {
        return .{ .x = g.ctrl_x + g.ctrl_w - t079_ext_w, .y = g.card.y + g.form.name, .w = t079_ext_w, .h = g.form.ctrl_h };
    }

    /// The folder field (drawn, not a part).
    fn dirBox(g: T079Geo) Rect {
        return .{ .x = g.ctrl_x, .y = g.card.y + g.form.dir, .w = g.ctrl_w - t079_pick_w - 8.0, .h = g.form.ctrl_h };
    }

    fn footerH(g: T079Geo) f32 {
        return g.form.footer[1] - g.form.footer[0];
    }

    /// The output path left of ［閉じる］［書き出し］.
    fn pathBox(g: T079Geo) Rect {
        return .{ .x = g.inner_x, .y = g.card.y + g.form.footer[0], .w = g.inner_w - 2.0 * (t079_footer_btn_w + 8.0), .h = g.footerH() };
    }
};

/// The part `id` the last build of `o` drew on the modal layer.
fn t079Part(o: *const StudioOverlay, id: WidgetId) ?DrawnPart {
    for (o.drawn_parts.items) |p| {
        if (p.layer == .modal and p.id.eql(id)) return p;
    }
    return null;
}

/// The part `id` the last build of `o` drew on any layer.
fn t079AnyPart(o: *const StudioOverlay, id: WidgetId) ?DrawnPart {
    for (o.drawn_parts.items) |p| {
        if (p.id.eql(id)) return p;
    }
    return null;
}

fn t079Close(a: Rect, b: Rect, tol: f32) bool {
    return @abs(a.x - b.x) <= tol and @abs(a.y - b.y) <= tol and @abs(a.w - b.w) <= tol and @abs(a.h - b.h) <= tol;
}

/// 1 when the part `id` is not on the modal layer at `want` (± `tol`).
fn t079ExpectPart(o: *const StudioOverlay, tag: []const u8, id: WidgetId, want: Rect, tol: f32) usize {
    const p = t079Part(o, id) orelse {
        sc0112Note("{s}: {s}[{d}] not drawn on the modal layer\n", .{ tag, @tagName(id.kind), id.index });
        return 1;
    };
    if (!t079Close(p.rect, want, tol)) {
        sc0112Note("{s}: {s}[{d}] at {any}, want {any}\n", .{ tag, @tagName(id.kind), id.index, p.rect, want });
        return 1;
    }
    return 0;
}

/// 1 when the part `id` is not on the modal layer inside `box`.
fn t079ExpectInside(o: *const StudioOverlay, tag: []const u8, id: WidgetId, box: Rect) usize {
    const p = t079Part(o, id) orelse {
        sc0112Note("{s}: {s}[{d}] not drawn on the modal layer\n", .{ tag, @tagName(id.kind), id.index });
        return 1;
    };
    if (!t061Inside(p.rect, box)) {
        sc0112Note("{s}: {s}[{d}] at {any}, outside {any}\n", .{ tag, @tagName(id.kind), id.index, p.rect, box });
        return 1;
    }
    return 0;
}

/// Failures of the `count` parts `kind` 0..count-1: left to right in `row`
/// from its left end, each `w` wide (at most `max_w` when `w` is null), no
/// two overlapping.
fn t079ExpectChoices(o: *const StudioOverlay, tag: []const u8, kind: WidgetKind, count: usize, row: Rect, w: ?f32, max_w: f32) usize {
    var fails: usize = 0;
    var prev_right = row.x;
    for (0..count) |k| {
        const p = t079Part(o, WidgetId.at(kind, k)) orelse {
            sc0112Note("{s}: {s}[{d}] not drawn on the modal layer\n", .{ tag, @tagName(kind), k });
            fails += 1;
            continue;
        };
        const r = p.rect;
        const width_ok = if (w) |want| @abs(r.w - want) < 1e-3 else r.w <= max_w + 1e-3;
        const first_ok = k != 0 or @abs(r.x - row.x) < 1e-3;
        if (!width_ok or !first_ok or !t061Inside(r, row) or @abs(r.y - row.y) >= 1e-3 or @abs(r.h - row.h) >= 1e-3 or r.x < prev_right - 1e-3) {
            sc0112Note("{s}: {s}[{d}] at {any} in the row {any}\n", .{ tag, @tagName(kind), k, r, row });
            fails += 1;
        }
        prev_right = r.x + r.w;
    }
    return fails;
}

/// Whether `text` at `px` (logical) is drawn in `box` (logical, grown a little
/// for the glyph bearings) at `scale`.
fn t079TextIn(o: *StudioOverlay, verts: []const UiVertex, box: Rect, scale: f32, text: []const u8, px: u16) !bool {
    const b = grow(box, 1.0, 2.0);
    const phys = Rect{ .x = b.x * scale, .y = b.y * scale, .w = b.w * scale, .h = b.h * scale };
    return t061TextIn(o, verts, phys, text, ui_scale.textPx(px, scale), false);
}

fn t079ExpectText(o: *StudioOverlay, verts: []const UiVertex, tag: []const u8, box: Rect, scale: f32, text: []const u8, px: u16) !usize {
    if (try t079TextIn(o, verts, box, scale, text, px)) return 0;
    sc0112Note("{s}: 「{s}」 ({d}px) not in {any}\n", .{ tag, text, px, box });
    return 1;
}

/// Glyphs whose top-left corner is in `box` (logical) at `scale`.
fn t079GlyphsIn(verts: []const UiVertex, box: Rect, scale: f32) usize {
    const b = grow(box, 1.0, 2.0);
    return glyphsInside(verts, .{ .x = b.x * scale, .y = b.y * scale, .w = b.w * scale, .h = b.h * scale });
}

/// Whether a vector icon stroke (mode 4) lies in `box` (logical) at `scale`.
fn t079IconIn(verts: []const UiVertex, box: Rect, scale: f32) bool {
    const phys = Rect{ .x = box.x * scale, .y = box.y * scale, .w = box.w * scale, .h = box.h * scale };
    for (verts) |v| {
        if (v.params[3] == icon_aa_params[3] and phys.contains(v.pos_px[0], v.pos_px[1])) return true;
    }
    return false;
}

/// The output path the footer shows for `o` (the same text as the modal makes).
fn t079PathText(o: *const StudioOverlay, buf: []u8) []const u8 {
    const dir = if (o.exportDir().len > 0) o.exportDir() else ".";
    const name = o.exportFileName();
    const sep: []const u8 = if (dir[dir.len - 1] == '/' or dir[dir.len - 1] == '\\') "" else std.fs.path.sep_str;
    return std.fmt.bufPrint(buf, "{s}{s}{s}{s}", .{ dir, sep, name, exportExtensionHint(name, o.export_settings.format) }) catch dir;
}

/// Checks the open export modal of `o`, just built into `verts`, against the
/// rows of `contracts/screen-layout.md` 7.1〜7.3; prints and counts each failure.
fn t079CheckRows(o: *StudioOverlay, verts: []const UiVertex, state: UiSnapshotState, tag: []const u8) !usize {
    const scale = stateScale(state);
    const card = o.computeLayout(state).export_card;
    const g = T079Geo.of(card) orelse {
        sc0112Note("{s}: card {any} is neither form\n", .{ tag, card });
        return 1;
    };
    const f = g.form;
    const s = o.export_settings;
    var fails: usize = 0;

    // Heading band: the export mark and 「書き出し設定」 on the left, `×` in the band.
    const band = Rect{ .x = card.x, .y = card.y, .w = card.w, .h = f.header_h };
    fails += try t079ExpectText(o, verts, tag, band, scale, "書き出し設定", 16);
    if (!t079IconIn(verts, .{ .x = card.x, .y = card.y, .w = card.w * 0.5, .h = f.header_h }, scale)) {
        sc0112Note("{s}: no export mark in the left of the heading band\n", .{tag});
        fails += 1;
    }
    fails += t079ExpectInside(o, tag, .{ .kind = .modal_close_x }, band);

    // 「出力タイプ＆形式」, the three tabs over the inner width, the formats of the tab.
    fails += try t079ExpectText(o, verts, tag, g.heading(f.output_heading), scale, "出力タイプ＆形式", 13);
    const tab_w = g.inner_w / @as(f32, @floatFromInt(t079_tab_labels.len));
    for (t079_tab_labels, 0..) |text, k| {
        const want = Rect{ .x = g.inner_x + @as(f32, @floatFromInt(k)) * tab_w, .y = card.y + f.tabs, .w = tab_w, .h = f.ctrl_h };
        fails += t079ExpectPart(o, tag, WidgetId.at(.export_tab, k), want, 1e-3);
        fails += try t079ExpectText(o, verts, tag, want, scale, text, 13);
    }
    fails += try t079ExpectText(o, verts, tag, g.label(f.format), scale, "形式", 12);
    const tab = ExportTab.ofFormat(s.format);
    var tab_count: usize = 0;
    for (export_formats) |ef| {
        if (ExportTab.ofFormat(ef) == tab) tab_count += 1;
    }
    // Equal widths over the controls (544 / 3 = 181.33; the contract says 181,
    // so ± 1 for a rounding: the third starts at 362 or 362.67).
    const pill_w = g.ctrl_w / @as(f32, @floatFromInt(tab_count));
    var slot: usize = 0;
    for (export_formats, 0..) |ef, i| {
        const id = WidgetId.at(.export_format, i);
        if (ExportTab.ofFormat(ef) != tab) {
            if (t079AnyPart(o, id) != null) {
                sc0112Note("{s}: {s} is shown on the {s} tab\n", .{ tag, export_format_labels[i], @tagName(tab) });
                fails += 1;
            }
            continue;
        }
        const want = Rect{ .x = g.ctrl_x + @as(f32, @floatFromInt(slot)) * pill_w, .y = card.y + f.format, .w = pill_w, .h = f.ctrl_h };
        fails += t079ExpectPart(o, tag, id, want, 1.0);
        slot += 1;
    }

    // 「動き」: three choices of 120, or the note for still images.
    fails += try t079ExpectText(o, verts, tag, g.label(f.motion), scale, "動き", 12);
    if (s.format.kind() == .still) {
        fails += try t079ExpectText(o, verts, tag, g.row(f.motion), scale, "静止画は、今のステップを 1 枚書き出します", 12);
    } else {
        fails += t079ExpectChoices(o, tag, .export_anim_mode, gui_anim_labels.len, g.row(f.motion), t079_motion_w, t079_motion_w);
    }

    // 「大きさ」 in two lines; 「その他」 shows the fields and the range.
    fails += try t079ExpectText(o, verts, tag, g.label(f.size[0]), scale, "大きさ", 12);
    const line0 = card.y + f.size[0];
    const line1 = card.y + f.size[1];
    fails += t079ExpectPart(o, tag, WidgetId.at(.export_size_choice, 0), .{ .x = g.ctrl_x, .y = line0, .w = t079_size_window_w, .h = f.ctrl_h }, 1e-3);
    for (1..4) |k| {
        const x = g.ctrl_x + t079_size_window_w + t079_size_gap + @as(f32, @floatFromInt(k - 1)) * (t079_size_preset_w + t079_size_gap);
        fails += t079ExpectPart(o, tag, WidgetId.at(.export_size_choice, k), .{ .x = x, .y = line0, .w = t079_size_preset_w, .h = f.ctrl_h }, 1e-3);
    }
    fails += t079ExpectPart(o, tag, WidgetId.at(.export_size_choice, 4), .{ .x = g.ctrl_x, .y = line1, .w = t079_size_preset_w, .h = f.ctrl_h }, 1e-3);
    fails += t079ExpectPart(o, tag, WidgetId.at(.export_size_choice, 5), .{ .x = g.ctrl_x + t079_size_preset_w + t079_size_gap, .y = line1, .w = t079_size_custom_w, .h = f.ctrl_h }, 1e-3);
    if (s.size_choice == .custom) {
        fails += t079ExpectPart(o, tag, WidgetId.at(.export_size_field, 0), .{ .x = g.ctrl_x + t079_width_field_dx, .y = line1, .w = t079_size_field_w, .h = f.ctrl_h }, 1e-3);
        fails += t079ExpectPart(o, tag, WidgetId.at(.export_size_field, 1), .{ .x = g.ctrl_x + t079_height_field_dx, .y = line1, .w = t079_size_field_w, .h = f.ctrl_h }, 1e-3);
        fails += try t079ExpectText(o, verts, tag, g.rangeBox(), scale, t079_range_text, 11);
    }

    // Settings rows of the format: a label each, the choices from the left.
    const sections = exportSectionsFor(s.format);
    if (sections.len == 0) {
        fails += try t079ExpectText(o, verts, tag, g.row(f.settings[0]), scale, "PPM（Binary P6）には設定項目がありません", 12);
    }
    const tops = g.settingsTops(s.format);
    for (sections, 0..) |sec, i| {
        const row = g.row(tops[i]);
        if (t079GlyphsIn(verts, g.label(tops[i]), scale) == 0) {
            sc0112Note("{s}: no label of the {s} row\n", .{ tag, @tagName(sec) });
            fails += 1;
        }
        switch (sec) {
            .png_compression => fails += t079ExpectChoices(o, tag, .export_png_level, png_levels.len, row, null, t079_choice_max_w),
            .svg_mode => fails += t079ExpectChoices(o, tag, .export_svg_mode, svg_modes.len, row, null, t079_choice_max_w),
            .codec => fails += t079ExpectChoices(o, tag, .export_codec, video_codecs.len, row, null, t079_choice_max_w),
            .encoder_preset => fails += t079ExpectChoices(o, tag, .export_preset, encoder_presets.len, row, null, t079_choice_max_w),
            .jpeg_quality => fails += t079ExpectInside(o, tag, .{ .kind = .export_jpeg_slider }, row),
            .loop_count => {
                fails += t079ExpectInside(o, tag, WidgetId.at(.export_loop, 0), row);
                fails += t079ExpectInside(o, tag, WidgetId.at(.export_loop, 1), row);
            },
            .crf => {
                for (0..crf_preset_labels.len) |k| fails += t079ExpectInside(o, tag, WidgetId.at(.export_crf_preset, k), row);
                fails += t079ExpectInside(o, tag, .{ .kind = .export_crf_slider }, row);
            },
        }
    }
    // The H.264 / H.265 note: only in its box between the codec and CRF rows.
    if (exportCodecWarning(s) != null) {
        const box = g.noteBox();
        const phys = grow(.{ .x = box.x * scale, .y = box.y * scale, .w = box.w * scale, .h = box.h * scale }, 1.0, 1.0);
        var inside: usize = 0;
        var outside: usize = 0;
        for (verts) |v| {
            if (v.params[3] != 1.0 or !colorNear(v.color, o.tok.status_warning)) continue;
            if (phys.contains(v.pos_px[0], v.pos_px[1])) inside += 1 else outside += 1;
        }
        if (inside == 0 or outside != 0) {
            sc0112Note("{s}: codec note {d} glyph corners in {any}, {d} outside\n", .{ tag, inside, box, outside });
            fails += 1;
        }
    }

    // 「オーバーレイ表示」: three check boxes of 150 from the left of the inner width.
    fails += try t079ExpectText(o, verts, tag, g.heading(f.overlay_heading), scale, "オーバーレイ表示", 13);
    for (export_hud_labels, 0..) |text, k| {
        const id = WidgetId.at(.export_hud_toggle, k);
        const p = t079Part(o, id) orelse {
            sc0112Note("{s}: check box {d} not drawn on the modal layer\n", .{ tag, k });
            fails += 1;
            continue;
        };
        const r = p.rect;
        const x = g.inner_x + @as(f32, @floatFromInt(k)) * t079_check_w;
        if (@abs(r.x - x) >= 1e-3 or @abs(r.w - t079_check_w) >= 1e-3 or @abs(r.y - (card.y + f.checks)) >= 1e-3 or r.h <= 0.0 or r.y + r.h > card.y + f.dest_heading + 1e-3) {
            sc0112Note("{s}: check box {d} at {any}\n", .{ tag, k, r });
            fails += 1;
        }
        fails += try t079ExpectText(o, verts, tag, r, scale, text, 12);
    }

    // 「保存先・ファイル名」: 「ファイル名」 (the extension right of the field), then 「保存先フォルダ」.
    fails += try t079ExpectText(o, verts, tag, g.heading(f.dest_heading), scale, "保存先・ファイル名", 13);
    fails += try t079ExpectText(o, verts, tag, g.label(f.name), scale, "ファイル名", 12);
    fails += t079ExpectPart(o, tag, .{ .kind = .export_name_field }, .{ .x = g.ctrl_x, .y = card.y + f.name, .w = g.ctrl_w - t079_ext_w - 8.0, .h = f.ctrl_h }, 1e-3);
    const ext = exportExtensionHint(o.exportFileName(), s.format);
    if (ext.len > 0) fails += try t079ExpectText(o, verts, tag, g.extBox(), scale, ext, 13);
    fails += try t079ExpectText(o, verts, tag, g.label(f.dir), scale, "保存先フォルダ", 12);
    fails += try t079ExpectText(o, verts, tag, g.dirBox(), scale, if (o.exportDir().len > 0) o.exportDir() else ".", 12);
    fails += t079ExpectPart(o, tag, .{ .kind = .export_pick_folder }, .{ .x = g.ctrl_x + g.ctrl_w - t079_pick_w, .y = card.y + f.dir, .w = t079_pick_w, .h = f.ctrl_h }, 1e-3);

    // Footer: the output path, then ［閉じる］［書き出し］ at the right.
    const fy = card.y + f.footer[0];
    const right = g.inner_x + g.inner_w;
    fails += t079ExpectPart(o, tag, .{ .kind = .modal_close_btn }, .{ .x = right - 2.0 * t079_footer_btn_w - 8.0, .y = fy, .w = t079_footer_btn_w, .h = g.footerH() }, 1e-3);
    fails += t079ExpectPart(o, tag, .{ .kind = .export_submit }, .{ .x = right - t079_footer_btn_w, .y = fy, .w = t079_footer_btn_w, .h = g.footerH() }, 1e-3);
    var path_buf: [640]u8 = undefined;
    fails += try t079ExpectText(o, verts, tag, g.pathBox(), scale, t079PathText(o, &path_buf), 12);
    return fails;
}

/// Text-only places of the modal of `s` that no part may cover: the notes,
/// the range, the extension, the folder field and the output path. The row
/// labels and the headings are left out: their 「?」 (T082) sit in them.
fn t079TextRects(g: T079Geo, s: ExportSettings, buf: *[8]Rect) []const Rect {
    var n: usize = 0;
    if (s.format.kind() == .still) {
        buf[n] = g.row(g.form.motion);
        n += 1;
    }
    if (exportSectionsFor(s.format).len == 0) {
        buf[n] = g.row(g.form.settings[0]);
        n += 1;
    }
    if (s.size_choice == .custom) {
        buf[n] = g.rangeBox();
        n += 1;
    }
    if (s.format.kind() == .video) {
        buf[n] = g.noteBox();
        n += 1;
    }
    for ([_]Rect{ g.extBox(), g.dirBox(), g.pathBox() }) |r| {
        buf[n] = r;
        n += 1;
    }
    return buf[0..n];
}

/// Every part of the modal layer lies in the card, no two overlap and none
/// covers `texts`, and the center of each part not Disabled hits it. Counts
/// the failures; no part on the modal layer is one.
fn t079CheckParts(o: *StudioOverlay, state: UiSnapshotState, texts: []const Rect, tag: []const u8) usize {
    const scale = stateScale(state);
    const card = o.computeLayout(state).export_card;
    const parts = o.drawn_parts.items;
    var fails: usize = 0;
    var count: usize = 0;
    for (parts, 0..) |p, i| {
        if (p.layer != .modal) continue;
        count += 1;
        const vis = sc0112Visible(p, scale) orelse continue;
        if (!t061Inside(vis, card)) {
            sc0112Note("{s}: {s}[{d}] at {any} outside the card {any}\n", .{ tag, @tagName(p.id.kind), p.id.index, vis, card });
            fails += 1;
        }
        for (parts[i + 1 ..]) |q| {
            if (q.layer != .modal) continue;
            const qv = sc0112Visible(q, scale) orelse continue;
            if (sc0112Overlap(vis, qv)) {
                sc0112Note("{s}: {s}[{d}] overlaps {s}[{d}]\n", .{ tag, @tagName(p.id.kind), p.id.index, @tagName(q.id.kind), q.id.index });
                fails += 1;
            }
        }
        for (texts) |t| {
            if (sc0112Overlap(vis, t)) {
                sc0112Note("{s}: {s}[{d}] covers the text at {any}\n", .{ tag, @tagName(p.id.kind), p.id.index, t });
                fails += 1;
            }
        }
    }
    if (count == 0) {
        sc0112Note("{s}: no part on the modal layer\n", .{tag});
        fails += 1;
    }
    for (parts) |p| {
        if (p.layer != .modal or p.disabled) continue;
        const vis = sc0112Visible(p, scale) orelse continue;
        const c = centerOf(vis);
        _ = o.handlePointerMove(c[0] * scale, c[1] * scale, state);
        if (!o.hover_id.eql(p.id)) {
            sc0112Note("{s}: center of {s}[{d}] hits {s}[{d}]\n", .{ tag, @tagName(p.id.kind), p.id.index, @tagName(o.hover_id.kind), o.hover_id.index });
            fails += 1;
        }
    }
    return fails;
}

/// Which groups of parts a layout test requires (009's T009 / T012 / T017 / T018).
const ExportModalPartSet = struct {
    motion: bool = false,
    size: bool = false,
    custom: bool = false,
};

/// The pressable parts the modal of `s` draws (`contracts/screen-layout.md`
/// 7.2, 7.3): `×`, the tabs, the formats of the tab, the settings row parts,
/// the check boxes, the name field, ［フォルダを選択］ and the footer always;
/// the motion, size and 「その他」 parts by `set`.
fn appendExportModalParts(s: ExportSettings, set: ExportModalPartSet, ids: []WidgetId) usize {
    var n: usize = 0;
    const Add = struct {
        fn one(list: []WidgetId, count: *usize, id: WidgetId) void {
            list[count.*] = id;
            count.* += 1;
        }
    };
    Add.one(ids, &n, .{ .kind = .modal_close_x });
    for (0..t079_tab_labels.len) |k| Add.one(ids, &n, WidgetId.at(.export_tab, k));
    for (export_formats, 0..) |ef, i| {
        if (ExportTab.ofFormat(ef) == ExportTab.ofFormat(s.format)) Add.one(ids, &n, WidgetId.at(.export_format, i));
    }
    for (exportSectionsFor(s.format)) |sec| {
        switch (sec) {
            .png_compression => for (0..png_levels.len) |k| Add.one(ids, &n, WidgetId.at(.export_png_level, k)),
            .jpeg_quality => Add.one(ids, &n, .{ .kind = .export_jpeg_slider }),
            .svg_mode => for (0..svg_modes.len) |k| Add.one(ids, &n, WidgetId.at(.export_svg_mode, k)),
            .loop_count => for (0..2) |k| Add.one(ids, &n, WidgetId.at(.export_loop, k)),
            .codec => for (0..video_codecs.len) |k| Add.one(ids, &n, WidgetId.at(.export_codec, k)),
            .crf => {
                for (0..crf_preset_labels.len) |k| Add.one(ids, &n, WidgetId.at(.export_crf_preset, k));
                Add.one(ids, &n, .{ .kind = .export_crf_slider });
            },
            .encoder_preset => for (0..encoder_presets.len) |k| Add.one(ids, &n, WidgetId.at(.export_preset, k)),
        }
    }
    for (0..export_hud_labels.len) |k| Add.one(ids, &n, WidgetId.at(.export_hud_toggle, k));
    Add.one(ids, &n, .{ .kind = .export_name_field });
    Add.one(ids, &n, .{ .kind = .export_pick_folder });
    Add.one(ids, &n, .{ .kind = .modal_close_btn });
    Add.one(ids, &n, .{ .kind = .export_submit });
    if (set.motion and s.format.kind() != .still) {
        for (0..gui_anim_labels.len) |k| Add.one(ids, &n, WidgetId.at(.export_anim_mode, k));
    }
    if (set.size) {
        for (0..export_size_choice_count) |k| Add.one(ids, &n, WidgetId.at(.export_size_choice, k));
    }
    if (set.custom and s.size_choice == .custom) {
        for (0..2) |k| Add.one(ids, &n, WidgetId.at(.export_size_field, k));
    }
    return n;
}

/// One window of the layout matrix: logical size and UI scale.
const ExportLayoutCase = struct { w: u32, h: u32, scale: f32 };

/// `contracts/export-modal.md` 5 (SC-011-2's 12 among them): 4 logical
/// windows x 4 UI scales, plus the form boundary (logical height 597 / 598)
/// at the scales whose physical size is a whole number.
fn exportLayoutCases(buf: []ExportLayoutCase) []const ExportLayoutCase {
    var n: usize = 0;
    for ([_][2]u32{ .{ 1280, 720 }, .{ 1024, 768 }, .{ 800, 600 }, .{ 960, 540 } }) |wh| {
        for ([_]f32{ 1.0, 1.25, 1.5, 2.0 }) |s| {
            buf[n] = .{ .w = wh[0], .h = wh[1], .scale = s };
            n += 1;
        }
    }
    for ([_]u32{ 597, 598 }) |h| {
        for ([_]f32{ 1.0, 2.0 }) |s| {
            buf[n] = .{ .w = 800, .h = h, .scale = s };
            n += 1;
        }
    }
    return buf[0..n];
}

fn exportLayoutState(c: ExportLayoutCase) UiSnapshotState {
    var state = testState(true, false, 10);
    state.width = @intFromFloat(@as(f32, @floatFromInt(c.w)) * c.scale);
    state.height = @intFromFloat(@as(f32, @floatFromInt(c.h)) * c.scale);
    state.ui_scale = c.scale;
    return state;
}

const export_layout_formats = [_]export_config.ExportFormat{ .png, .gif, .mp4, .webm, .ppm };

/// Opens the modal of `o` with `format` (H.264 for MP4, so the codec note
/// shows) and the window size or 「その他」.
fn t079OpenModal(o: *StudioOverlay, format: export_config.ExportFormat, custom: bool) void {
    o.openExportModal(null);
    o.export_settings.setFormat(format);
    if (format == .mp4) _ = o.export_settings.setCodec(.h264);
    o.export_settings.size_choice = if (custom) .custom else .window;
}

/// Over the matrix of `exportLayoutCases` and `export_layout_formats`: the
/// parts of `set` are drawn on the modal layer, inside the card, apart, and
/// their centers hit them (`t079CheckParts`).
fn expectExportModalLayout(set: ExportModalPartSet) !void {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try t061Overlay(gpa, mf.data);
    defer overlay.deinit();

    var fails: usize = 0;
    sc0112_notes = 0;
    var case_buf: [32]ExportLayoutCase = undefined;
    for (exportLayoutCases(&case_buf)) |c| {
        const state = exportLayoutState(c);
        for (export_layout_formats) |format| {
            for ([_]bool{ false, true }) |custom| {
                if (custom and !set.custom) continue;
                var tag_buf: [96]u8 = undefined;
                const tag = std.fmt.bufPrint(&tag_buf, "T079 {d}x{d}@{d} {s}{s}", .{ c.w, c.h, c.scale, @tagName(format), if (custom) " その他" else "" }) catch "T079";
                t079OpenModal(&overlay, format, custom);
                _ = try overlay.buildVertices(state);
                var ids: [64]WidgetId = undefined;
                const n = appendExportModalParts(overlay.export_settings, set, &ids);
                for (ids[0..n]) |id| {
                    if (t079Part(&overlay, id) == null) {
                        sc0112Note("{s}: {s}[{d}] not drawn on the modal layer\n", .{ tag, @tagName(id.kind), id.index });
                        fails += 1;
                    }
                }
                const g = T079Geo.of(overlay.computeLayout(state).export_card) orelse {
                    sc0112Note("{s}: the card is neither form\n", .{tag});
                    fails += 1;
                    continue;
                };
                var text_buf: [8]Rect = undefined;
                fails += t079CheckParts(&overlay, state, t079TextRects(g, overlay.export_settings, &text_buf), tag);
            }
        }
    }
    try std.testing.expectEqual(@as(usize, 0), fails);
}

test "export modal layout (T079, green in T081): two forms, the rows of contracts/screen-layout.md 7, and the 009 parts in the tabs (T009)" {
    var case_buf: [32]ExportLayoutCase = undefined;
    for (exportLayoutCases(&case_buf)) |c| {
        errdefer std.debug.print("case {d}x{d} @{d}\n", .{ c.w, c.h, c.scale });
        const state = exportLayoutState(c);
        const layout = StudioOverlay.layoutFor(.{}, state);
        const card = layout.export_card;
        const sh: f32 = @floatFromInt(c.h);
        const compact = c.h < 598;
        try std.testing.expectEqual(if (compact) ExportModalDensity.compact else ExportModalDensity.standard, exportModalDensity(sh));

        // Card (009, kept by `contracts/screen-layout.md` 7.1): 586 / 516 high,
        // 12 from the top at least, 680 wide from logical 800.
        const card_h: f32 = if (compact) 516.0 else 586.0;
        const card_w = @min(680.0, @max(360.0, @as(f32, @floatFromInt(c.w)) - 48.0));
        try std.testing.expectEqual(card_h, card.h);
        try std.testing.expectEqual(card_w, card.w);
        try std.testing.expectEqual(@as(f32, 680.0), card.w);
        try std.testing.expectEqual(@max(12.0, (sh - card_h) * 0.5), card.y);
        try std.testing.expect(card.y + card.h <= layout.screen_h);
        // The other modals keep the shared footer button.
        try std.testing.expectEqual(@as(f32, 30.0), StudioOverlay.pickerCloseRect(card).h);
    }

    // The rows of `contracts/screen-layout.md` 7.2 for each kind of settings
    // rows: none (PPM), one, two with the slider and the stepper, the video
    // rows with the codec note, 「その他」, and the 「_frames/」 extension.
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try t061Overlay(gpa, mf.data);
    defer overlay.deinit();
    const RowCase = struct { format: export_config.ExportFormat, custom: bool };
    const row_cases = [_]RowCase{
        .{ .format = .png, .custom = false },
        .{ .format = .jpg, .custom = true },
        .{ .format = .ppm, .custom = false },
        .{ .format = .apng, .custom = false },
        .{ .format = .png_sequence, .custom = false },
        .{ .format = .mp4, .custom = true },
        .{ .format = .webm, .custom = false },
    };
    var fails: usize = 0;
    sc0112_notes = 0;
    for (exportLayoutCases(&case_buf)) |c| {
        const state = exportLayoutState(c);
        for (row_cases) |rc| {
            var tag_buf: [96]u8 = undefined;
            const tag = std.fmt.bufPrint(&tag_buf, "T079 {d}x{d}@{d} {s}{s}", .{ c.w, c.h, c.scale, @tagName(rc.format), if (rc.custom) " その他" else "" }) catch "T079";
            t079OpenModal(&overlay, rc.format, rc.custom);
            const verts = try overlay.buildVertices(state);
            fails += try t079CheckRows(&overlay, verts, state, tag);
        }
    }
    try std.testing.expectEqual(@as(usize, 0), fails);
    try expectExportModalLayout(.{});
}

test "export modal layout (T079, green in T081): the motion row fits with the other parts (T012)" {
    try expectExportModalLayout(.{ .motion = true });
}

test "export modal layout (T079, green in T081): the size rows fit with the other parts (T017)" {
    try expectExportModalLayout(.{ .motion = true, .size = true });
}

test "export modal layout (T079, green in T081): the 「その他」 fields fit with the other parts (T018)" {
    try expectExportModalLayout(.{ .motion = true, .size = true, .custom = true });
}

test "the GUI export size range is the range validateConfig accepts (FR-003)" {
    // Both ends pass and one past each end fails, for width and height, so the
    // GUI never clamps to a size that `validateConfig` then rejects.
    const base = (ExportSettings{}).applyTo(.{ .mode = .snapshot, .frame_count = 1 });
    const Case = struct { w: u32, h: u32, ok: bool };
    const wr = export_width_range;
    const hr = export_height_range;
    const cases = [_]Case{
        .{ .w = wr.min, .h = hr.min, .ok = true },
        .{ .w = wr.max, .h = hr.max, .ok = true },
        .{ .w = wr.min - 1, .h = hr.min, .ok = false },
        .{ .w = wr.max + 1, .h = hr.min, .ok = false },
        .{ .w = wr.min, .h = hr.min - 1, .ok = false },
        .{ .w = wr.min, .h = hr.max + 1, .ok = false },
    };
    for (cases) |c| {
        errdefer std.debug.print("{d}x{d}\n", .{ c.w, c.h });
        var cfg = base;
        cfg.width = c.w;
        cfg.height = c.h;
        if (c.ok) {
            try export_config.validateConfig(cfg, "out.png", 1);
        } else {
            try std.testing.expectError(error.InvalidExportConfig, export_config.validateConfig(cfg, "out.png", 1));
        }
    }
}

test "effectiveAnimMode and resolveGuiExport over every combination (data-model 1.4, T010)" {
    const choices = [_]?GuiAnimMode{ null, .timeseries, .turntable, .slice_sweep };
    const formats = [_]export_config.ExportFormat{ .png, .gif, .mp4 };
    const windows = [_][2]u32{ .{ 1280, 720 }, .{ 40, 720 }, .{ 1280, 5000 } };
    for (choices) |choice| {
        for ([_]u32{ 1, 2, 10 }) |steps| {
            // `data-model.md` 1.4, spelled out.
            const want_moving: GuiAnimMode = if (choice) |c|
                (if (c == .timeseries and steps <= 1) .turntable else c)
            else if (steps >= 2) .timeseries else .turntable;
            try std.testing.expectEqual(want_moving, effectiveAnimMode(choice, steps));
            for (formats) |format| {
                for (std.enums.values(ExportSizeChoice)) |size| {
                    for (windows) |win| {
                        errdefer std.debug.print("choice {?} steps {d} {s} {s} {d}x{d}\n", .{ choice, steps, @tagName(format), @tagName(size), win[0], win[1] });
                        var s = ExportSettings{};
                        s.setFormat(format);
                        s.anim_choice = choice;
                        s.size_choice = size;
                        s.custom_width = 800;
                        s.custom_height = 600;
                        const plan = resolveGuiExport(s, steps, win[0], win[1]);

                        const want_mode: export_config.AnimationMode = if (format.kind() == .still) .snapshot else want_moving.animationMode();
                        try std.testing.expectEqual(want_mode, plan.mode);
                        const want_frames: u32 = switch (want_mode) {
                            .snapshot => 1,
                            .timeseries => steps,
                            .turntable, .slice_sweep => 60,
                        };
                        try std.testing.expectEqual(want_frames, plan.frame_count);
                        const want_wh: [2]u32 = switch (size) {
                            .window => .{ std.math.clamp(win[0], 64, 7680), std.math.clamp(win[1], 64, 4320) },
                            .hd => .{ 1280, 720 },
                            .full_hd => .{ 1920, 1080 },
                            .wqhd => .{ 2560, 1440 },
                            .uhd => .{ 3840, 2160 },
                            .custom => .{ 800, 600 },
                        };
                        try std.testing.expectEqual(want_wh, [2]u32{ plan.width, plan.height });
                    }
                }
            }
        }
    }
}

/// Number of motion choices drawn with the selected (`active`) fill.
fn countActiveExportChoices(verts: []const UiVertex, card: Rect, comptime rectFn: fn (Rect, usize) Rect, count: usize) usize {
    const active = design_tokens.widgetStyleFlags(&design_tokens.dark, .control, .{ .active = true }).container;
    var n: usize = 0;
    for (0..count) |k| {
        if (hasFillColor(verts, rectFn(card, k), active)) n += 1;
    }
    return n;
}

fn glyphsInside(verts: []const UiVertex, r: Rect) usize {
    var n: usize = 0;
    for (verts) |v| {
        if (v.params[3] == 1.0 and r.contains(v.pos_px[0], v.pos_px[1])) n += 1;
    }
    return n;
}

test "export modal motion row: three choices for moving formats, one selected; a note for stills (T010)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    const active = design_tokens.widgetStyleFlags(&design_tokens.dark, .control, .{ .active = true }).container;
    const idle = design_tokens.widgetStyleFlags(&design_tokens.dark, .control, .{}).container;
    try std.testing.expect(!colorNear(active, idle));

    for ([_]u32{ 1, 2, 10 }) |steps| {
        const state = testState(true, false, steps);
        const card = overlay.computeLayout(state).export_card;
        for (export_formats) |format| {
            for ([_]?GuiAnimMode{ null, .timeseries, .turntable, .slice_sweep }) |choice| {
                errdefer std.debug.print("steps {d} {s} {?}\n", .{ steps, @tagName(format), choice });
                overlay.openExportModal(null);
                overlay.export_settings.setFormat(format);
                overlay.export_settings.anim_choice = choice;
                const verts = try overlay.buildVertices(state);
                const row = StudioOverlay.exportAnimRowRect(card);
                if (format.kind() == .still) {
                    // No choices; 「静止画は、今のステップを 1 枚書き出します」 in their place.
                    for (0..3) |k| {
                        const r = StudioOverlay.exportAnimRect(card, k);
                        try std.testing.expect(!hasFillColor(verts, r, active) and !hasFillColor(verts, r, idle));
                    }
                    try std.testing.expect(glyphsInside(verts, row) > 0);
                    const p = centerOf(row);
                    try std.testing.expect(overlay.hitTestExport(card, p[0], p[1]).kind != .export_anim_mode);
                    continue;
                }
                // Exactly the `effectiveAnimMode` choice is selected.
                try std.testing.expectEqual(@as(usize, 1), countActiveExportChoices(verts, card, StudioOverlay.exportAnimRect, 3));
                const want = effectiveAnimMode(choice, steps);
                try std.testing.expect(hasFillColor(verts, StudioOverlay.exportAnimRect(card, @intFromEnum(want)), active));
                // 時系列 is Disabled with one step.
                const ts = StudioOverlay.exportAnimRect(card, 0);
                const dis = design_tokens.widgetStyleFlags(&design_tokens.dark, .control, .{ .disabled = true });
                if (steps <= 1 and dis.container[3] > 0.0) try std.testing.expect(hasFillColor(verts, ts, dis.container));
                for (0..3) |k| try std.testing.expect(glyphsInside(verts, StudioOverlay.exportAnimRect(card, k)) > 0);
            }
        }
    }

    // Pressing a choice sets it; pressing the Disabled 時系列 changes nothing.
    var state = testState(true, false, 10);
    const card = overlay.computeLayout(state).export_card;
    overlay.openExportModal(null);
    overlay.export_settings.setFormat(.gif);
    overlay.export_settings.anim_choice = null;
    for ([_]GuiAnimMode{ .slice_sweep, .turntable, .timeseries }) |m| {
        const p = centerOf(StudioOverlay.exportAnimRect(card, @intFromEnum(m)));
        const res = overlay.handlePointerDown(p[0], p[1], state);
        _ = overlay.handlePointerUp(p[0], p[1], state);
        try std.testing.expect(res.consumed and res.visual_changed);
        try std.testing.expectEqual(@as(?GuiAnimMode, m), overlay.export_settings.anim_choice);
    }
    state.total_steps = 1;
    overlay.export_settings.anim_choice = .slice_sweep;
    const ts_p = centerOf(StudioOverlay.exportAnimRect(card, 0));
    const dis_res = overlay.handlePointerDown(ts_p[0], ts_p[1], state);
    _ = overlay.handlePointerUp(ts_p[0], ts_p[1], state);
    try std.testing.expect(dis_res.consumed);
    try std.testing.expectEqual(@as(?GuiAnimMode, .slice_sweep), overlay.export_settings.anim_choice);
}

test "export modal motion choice lasts for the session only; a remembered 時系列 with one step is a turntable (T010)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    const state = testState(true, false, 10);
    const card = overlay.computeLayout(state).export_card;
    overlay.openExportModal(.animation);
    overlay.export_settings.setFormat(.gif);
    try std.testing.expectEqual(@as(?GuiAnimMode, null), overlay.export_settings.anim_choice);
    const p = centerOf(StudioOverlay.exportAnimRect(card, @intFromEnum(GuiAnimMode.timeseries)));
    _ = overlay.handlePointerDown(p[0], p[1], state);
    _ = overlay.handlePointerUp(p[0], p[1], state);
    try std.testing.expectEqual(@as(?GuiAnimMode, .timeseries), overlay.export_settings.anim_choice);

    // Closed and reopened: kept.
    overlay.closeExportModal();
    overlay.openExportModal(null);
    try std.testing.expectEqual(@as(?GuiAnimMode, .timeseries), overlay.export_settings.anim_choice);

    // One step: shown and exported as a turntable.
    const one = testState(true, false, 1);
    const verts = try overlay.buildVertices(one);
    const one_card = overlay.computeLayout(one).export_card;
    const active = design_tokens.widgetStyleFlags(&design_tokens.dark, .control, .{ .active = true }).container;
    try std.testing.expect(hasFillColor(verts, StudioOverlay.exportAnimRect(one_card, @intFromEnum(GuiAnimMode.turntable)), active));
    try std.testing.expectEqual(@as(usize, 1), countActiveExportChoices(verts, one_card, StudioOverlay.exportAnimRect, 3));
    const plan = resolveGuiExport(overlay.export_settings, 1, 1280, 720);
    try std.testing.expectEqual(export_config.AnimationMode.turntable, plan.mode);
    try std.testing.expectEqual(@as(u32, 60), plan.frame_count);

    // A new overlay (the next launch) starts unchosen.
    var next = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer next.deinit();
    try std.testing.expectEqual(@as(?GuiAnimMode, null), next.export_settings.anim_choice);
}

fn loadTestOverlay(gpa: std.mem.Allocator, font: []const u8) !StudioOverlay {
    return StudioOverlay.init(std.testing.io, gpa, font, 1024);
}

fn clickAt(overlay: *StudioOverlay, r: Rect, state: UiSnapshotState) UiEventResult {
    const s = stateScale(state);
    const p = centerOf(r);
    const res = overlay.handlePointerDown(p[0] * s, p[1] * s, state);
    _ = overlay.handlePointerUp(p[0] * s, p[1] * s, state);
    return res;
}

test "export modal size row: 3D 表示の大きさ first, one selected, labels fit, choice lasts for the session (T014; T079, green in T081)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try loadTestOverlay(gpa, mf.data);
    defer overlay.deinit();
    const active = design_tokens.widgetStyleFlags(&design_tokens.dark, .control, .{ .active = true }).container;

    // 「3D 表示の大きさ（W × H）」 (011 renamed 「窓の大きさ」): the physical size
    // of `sceneRectPx` clamped to the range, read on the drawn modal (T081).
    var buf: [64]u8 = undefined;
    for ([_][2]u32{ .{ 1280, 720 }, .{ 8000, 4500 } }) |wh| {
        var st = testState(true, false, 10);
        st.width = wh[0];
        st.height = wh[1];
        overlay.openExportModal(null);
        const v = try overlay.buildVertices(st);
        const px = shell_layout.sceneRectPx(overlay.shellLayout(st), 1.0);
        var want_buf: [64]u8 = undefined;
        const want = try std.fmt.bufPrint(&want_buf, "3D 表示の大きさ（{d} × {d}）", .{ std.math.clamp(px.w, 64, 7680), std.math.clamp(px.h, 64, 4320) });
        if (!try t079TextIn(&overlay, v, overlay.computeLayout(st).export_card, 1.0, want, 12)) {
            std.debug.print("T014: 「{s}」 not drawn in the modal at {d}x{d}\n", .{ want, wh[0], wh[1] });
            return error.TestUnexpectedResult;
        }
        overlay.closeExportModal();
    }
    const state = testState(true, false, 10);
    try std.testing.expectEqualStrings("1920 × 1080", exportSizeChoiceLabel(&buf, .full_hd, state));
    try std.testing.expectEqualStrings("その他", exportSizeChoiceLabel(&buf, .custom, state));

    // First open: only 「3D 表示の大きさ」, even with a 1280x720 window (= the 1280 × 720 preset).
    const card = overlay.computeLayout(state).export_card;
    overlay.openExportModal(.video);
    try std.testing.expectEqual(ExportSizeChoice.window, overlay.export_settings.size_choice);
    var verts = try overlay.buildVertices(state);
    try std.testing.expectEqual(@as(usize, 1), countActiveExportChoices(verts, card, StudioOverlay.exportSizeRect, 6));
    try std.testing.expect(hasFillColor(verts, StudioOverlay.exportSizeRect(card, 0), active));
    try std.testing.expectEqual(@as(usize, 1), countActiveExportChoices(verts, card, StudioOverlay.exportAnimRect, 3));
    // Still formats: one size, no motion.
    overlay.export_settings.setFormat(.png);
    verts = try overlay.buildVertices(state);
    try std.testing.expectEqual(@as(usize, 1), countActiveExportChoices(verts, card, StudioOverlay.exportSizeRect, 6));
    try std.testing.expectEqual(@as(usize, 0), countActiveExportChoices(verts, card, StudioOverlay.exportAnimRect, 3));

    // The 「3D 表示の大きさ」 label follows the 3D view (here its width) at once.
    var glyph_hash: [2]u64 = undefined;
    for ([_]u32{ 1280, 1300 }, 0..) |w, k| {
        var st = state;
        st.width = w;
        var h = std.hash.Wyhash.init(0);
        for (try overlay.buildVertices(st)) |v| {
            if (v.params[3] == 1.0 and StudioOverlay.exportSizeRect(overlay.computeLayout(st).export_card, 0).contains(v.pos_px[0], v.pos_px[1])) {
                h.update(std.mem.asBytes(&v.uv));
            }
        }
        glyph_hash[k] = h.final();
    }
    try std.testing.expect(glyph_hash[0] != glyph_hash[1]);

    // Pressing sets the choice; 「その他」 takes the size chosen before it.
    try std.testing.expect(clickAt(&overlay, StudioOverlay.exportSizeRect(card, @intFromEnum(ExportSizeChoice.wqhd)), state).visual_changed);
    try std.testing.expectEqual(ExportSizeChoice.wqhd, overlay.export_settings.size_choice);
    _ = clickAt(&overlay, StudioOverlay.exportSizeRect(card, @intFromEnum(ExportSizeChoice.custom)), state);
    try std.testing.expectEqual(ExportSizeChoice.custom, overlay.export_settings.size_choice);
    try std.testing.expectEqual([2]u16{ 2560, 1440 }, [2]u16{ overlay.export_settings.custom_width, overlay.export_settings.custom_height });
    var tall = state;
    tall.height = 5000;
    const tall_card = overlay.computeLayout(tall).export_card;
    _ = clickAt(&overlay, StudioOverlay.exportSizeRect(tall_card, 0), tall);
    _ = clickAt(&overlay, StudioOverlay.exportSizeRect(tall_card, @intFromEnum(ExportSizeChoice.custom)), tall);
    // 「3D 表示の大きさ」 hands over the 3D view (`sceneRectPx`) clamped to the range.
    const tall_px = shell_layout.sceneRectPx(overlay.shellLayout(tall), 1.0);
    try std.testing.expect(tall_px.w < 1280 and tall_px.h > 4320);
    try std.testing.expectEqual([2]u16{ @intCast(tall_px.w), 4320 }, [2]u16{ overlay.export_settings.custom_width, overlay.export_settings.custom_height });

    // Only 「その他」 shows the fields and the range.
    const canvas = design_tokens.dark.surface_canvas;
    verts = try overlay.buildVertices(state);
    try std.testing.expect(hasFillColor(verts, StudioOverlay.exportCustomPartRect(card, .width_field), canvas));
    try std.testing.expect(glyphsInside(verts, StudioOverlay.exportCustomPartRect(card, .range)) > 0);
    _ = clickAt(&overlay, StudioOverlay.exportSizeRect(card, @intFromEnum(ExportSizeChoice.hd)), state);
    verts = try overlay.buildVertices(state);
    try std.testing.expect(!hasFillColor(verts, StudioOverlay.exportCustomPartRect(card, .width_field), canvas));
    try std.testing.expectEqual(@as(usize, 0), glyphsInside(verts, StudioOverlay.exportCustomPartRect(card, .range)));

    // Kept when closed and reopened; a new overlay starts at 「3D 表示の大きさ」.
    overlay.closeExportModal();
    overlay.openExportModal(null);
    try std.testing.expectEqual(ExportSizeChoice.hd, overlay.export_settings.size_choice);
    var next = try loadTestOverlay(gpa, mf.data);
    defer next.deinit();
    try std.testing.expectEqual(ExportSizeChoice.window, next.export_settings.size_choice);

    // Size and motion labels are never shortened (`measureText` <= width - 16),
    // at UI scale 1.0 .. 2.0 and logical 800x600; 「3D 表示の大きさ」 at 7680 × 4320.
    for ([_]f32{ 1.0, 1.25, 1.5, 2.0 }) |s| {
        var st = testState(true, false, 10);
        st.width = @intFromFloat(800.0 * s);
        st.height = @intFromFloat(600.0 * s);
        st.ui_scale = s;
        const c = overlay.computeLayout(st).export_card;
        overlay.frame_scale = s;
        var big = st;
        big.width = 7680;
        big.height = 4320;
        for (std.enums.values(ExportSizeChoice), 0..) |choice, k| {
            const label = if (choice == .window) "3D 表示の大きさ（7680 × 4320）" else exportSizeChoiceLabel(&buf, choice, big);
            try std.testing.expect((try overlay.measureText(label, 12, false)).width <= StudioOverlay.exportSizeRect(c, k).w - 16.0);
        }
        for (gui_anim_labels, 0..) |label, k| {
            try std.testing.expect((try overlay.measureText(label, 12, false)).width <= StudioOverlay.exportAnimRect(c, k).w - 16.0);
        }
    }
}

test "export modal: 1920 × 1080 then ［書き出し］ exports 1920x1080 at every UI scale (T014)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    for ([_]f32{ 1.0, 1.25, 1.5, 2.0 }) |s| {
        var overlay = try loadTestOverlay(gpa, mf.data);
        defer overlay.deinit();
        var state = testState(true, false, 10);
        state.width = @intFromFloat(1280.0 * s);
        state.height = @intFromFloat(720.0 * s);
        state.ui_scale = s;
        const card = overlay.computeLayout(state).export_card;
        overlay.openExportModal(.video);
        _ = clickAt(&overlay, StudioOverlay.exportSizeRect(card, @intFromEnum(ExportSizeChoice.full_hd)), state);
        const res = clickAt(&overlay, StudioOverlay.exportSubmitRect(card), state);
        try std.testing.expect(res.action == .export_media);
        const req = res.action.export_media;
        const plan = resolveGuiExport(req.settings, state.total_steps, state.width, state.height);
        try std.testing.expectEqual([2]u32{ 1920, 1080 }, [2]u32{ plan.width, plan.height });
    }
}

fn typeText(overlay: *StudioOverlay, text: []const u8) void {
    var it = (std.unicode.Utf8View.init(text) catch unreachable).iterator();
    while (it.nextCodepoint()) |cp| _ = overlay.handleTextKey(.{ .char = cp });
}

fn clearField(overlay: *StudioOverlay) void {
    for (0..8) |_| _ = overlay.handleTextKey(.backspace);
}

test "export modal 「その他」 fields: digits only, clamp on commit, Escape, session only (T015)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try loadTestOverlay(gpa, mf.data);
    defer overlay.deinit();
    const state = testState(true, false, 10);
    const card = overlay.computeLayout(state).export_card;
    const width_r = StudioOverlay.exportCustomPartRect(card, .width_field);
    const height_r = StudioOverlay.exportCustomPartRect(card, .height_field);
    var buf: [16]u8 = undefined;

    overlay.openExportModal(.video);
    _ = clickAt(&overlay, StudioOverlay.exportSizeRect(card, @intFromEnum(ExportSizeChoice.custom)), state);

    // Enter commits and clamps (10 -> 64, 9999 -> 7680 / 4320); no export.
    const cases = [_]struct { r: Rect, k: usize, typed: []const u8, want: u16 }{
        .{ .r = width_r, .k = 0, .typed = "10", .want = 64 },
        .{ .r = width_r, .k = 0, .typed = "9999", .want = 7680 },
        .{ .r = height_r, .k = 1, .typed = "10", .want = 64 },
        .{ .r = height_r, .k = 1, .typed = "9999", .want = 4320 },
    };
    for (cases) |c| {
        _ = clickAt(&overlay, c.r, state);
        try std.testing.expect(overlay.isTextInputActive());
        clearField(&overlay);
        typeText(&overlay, c.typed);
        const res = overlay.handleTextKey(.enter);
        try std.testing.expectEqual(UiAction.none, res.action);
        try std.testing.expect(overlay.isExportModalOpen() and !overlay.isTextInputActive());
        var want_buf: [8]u8 = undefined;
        try std.testing.expectEqualStrings(try std.fmt.bufPrint(&want_buf, "{d}", .{c.want}), overlay.exportSizeFieldText(&buf, c.k));
    }
    try std.testing.expectEqual([2]u16{ 7680, 4320 }, [2]u16{ overlay.export_settings.custom_width, overlay.export_settings.custom_height });

    // Not digits or empty: back to the value before. Full-width digits become
    // half-width; at most 5 digits.
    _ = clickAt(&overlay, width_r, state);
    clearField(&overlay);
    typeText(&overlay, "ab-");
    _ = overlay.handleTextKey(.enter);
    try std.testing.expectEqual(@as(u16, 7680), overlay.export_settings.custom_width);
    _ = clickAt(&overlay, width_r, state);
    clearField(&overlay);
    _ = overlay.handleTextKey(.enter);
    try std.testing.expectEqual(@as(u16, 7680), overlay.export_settings.custom_width);
    _ = clickAt(&overlay, width_r, state);
    clearField(&overlay);
    typeText(&overlay, "0");
    _ = overlay.handleTextKey(.enter);
    try std.testing.expectEqualStrings("64", overlay.exportSizeFieldText(&buf, 0));
    _ = clickAt(&overlay, width_r, state);
    clearField(&overlay);
    typeText(&overlay, "１２８０");
    try std.testing.expectEqualStrings("1280", overlay.exportSizeFieldText(&buf, 0));
    _ = overlay.handleTextKey(.enter);
    try std.testing.expectEqual(@as(u16, 1280), overlay.export_settings.custom_width);
    _ = clickAt(&overlay, width_r, state);
    clearField(&overlay);
    typeText(&overlay, "1234567");
    try std.testing.expectEqualStrings("12345", overlay.exportSizeFieldText(&buf, 0));

    // Escape: the value before the edit, focus off.
    _ = overlay.handleTextKey(.escape);
    try std.testing.expect(!overlay.isTextInputActive() and overlay.isExportModalOpen());
    try std.testing.expectEqual(@as(u16, 1280), overlay.export_settings.custom_width);
    try std.testing.expectEqualStrings("1280", overlay.exportSizeFieldText(&buf, 0));

    // Commit by a click outside the field, by moving to the other field, and by closing.
    _ = clickAt(&overlay, width_r, state);
    clearField(&overlay);
    typeText(&overlay, "800");
    _ = clickAt(&overlay, StudioOverlay.exportRowLabelRect(card, width_r), state);
    try std.testing.expectEqual(@as(u16, 800), overlay.export_settings.custom_width);
    try std.testing.expect(!overlay.isTextInputActive());
    _ = clickAt(&overlay, width_r, state);
    clearField(&overlay);
    typeText(&overlay, "640");
    _ = clickAt(&overlay, height_r, state);
    try std.testing.expectEqual(@as(u16, 640), overlay.export_settings.custom_width);
    try std.testing.expect(overlay.isTextInputActive());
    clearField(&overlay);
    typeText(&overlay, "480");
    _ = clickAt(&overlay, StudioOverlay.exportFooterCloseRect(card), state);
    try std.testing.expect(!overlay.isExportModalOpen());
    try std.testing.expectEqual(@as(u16, 480), overlay.export_settings.custom_height);

    // Kept when reopened; a new overlay starts from 1280 x 720.
    overlay.openExportModal(null);
    try std.testing.expectEqual(ExportSizeChoice.custom, overlay.export_settings.size_choice);
    try std.testing.expectEqual([2]u16{ 640, 480 }, [2]u16{ overlay.export_settings.custom_width, overlay.export_settings.custom_height });
    var next = try loadTestOverlay(gpa, mf.data);
    defer next.deinit();
    try std.testing.expectEqual([2]u16{ 1280, 720 }, [2]u16{ next.export_settings.custom_width, next.export_settings.custom_height });
    overlay.closeExportModal();

    // Editing, then ［書き出し］: committed and clamped before the request.
    for ([_][2][]const u8{ .{ "10", "10" }, .{ "9999", "9999" } }, [_][2]u32{ .{ 64, 64 }, .{ 7680, 4320 } }) |typed, want| {
        overlay.openExportModal(null);
        _ = clickAt(&overlay, width_r, state);
        clearField(&overlay);
        typeText(&overlay, typed[0]);
        _ = overlay.handleTextKey(.enter);
        _ = clickAt(&overlay, height_r, state);
        clearField(&overlay);
        typeText(&overlay, typed[1]);
        const res = clickAt(&overlay, StudioOverlay.exportSubmitRect(card), state);
        try std.testing.expect(res.action == .export_media);
        const req = res.action.export_media;
        const plan = resolveGuiExport(req.settings, state.total_steps, state.width, state.height);
        try std.testing.expectEqual(want, [2]u32{ plan.width, plan.height });
        try overlay.finishExportFailed("x");
        overlay.dismissExportResult();
        overlay.closeExportModal();
    }

    // Enter in the name field exports; in a size field it does not.
    overlay.openExportModal(null);
    _ = clickAt(&overlay, height_r, state);
    try std.testing.expectEqual(UiAction.none, overlay.handleTextKey(.enter).action);
    _ = clickAt(&overlay, StudioOverlay.exportNameFieldRect(card), state);
    try std.testing.expect(overlay.handleTextKey(.enter).action == .export_media);
}

test "export modal 「その他」 field selects its value on focus: a digit replaces it, Enter keeps it, Backspace clears it (T018)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try loadTestOverlay(gpa, mf.data);
    defer overlay.deinit();
    const state = testState(true, false, 10);
    const card = overlay.computeLayout(state).export_card;
    const width_r = StudioOverlay.exportCustomPartRect(card, .width_field);
    const height_r = StudioOverlay.exportCustomPartRect(card, .height_field);
    var buf: [16]u8 = undefined;
    const accent = design_tokens.dark.accent_primary;

    overlay.openExportModal(.video);
    // 011: 「その他」 starts from the choice before it, and 「3D 表示の大きさ」 is
    // the 3D view now (not 1280 × 720), so ［1280 × 720］ is pressed first.
    _ = clickAt(&overlay, StudioOverlay.exportSizeRect(card, @intFromEnum(ExportSizeChoice.hd)), state);
    _ = clickAt(&overlay, StudioOverlay.exportSizeRect(card, @intFromEnum(ExportSizeChoice.custom)), state);
    try std.testing.expectEqual([2]u16{ 1280, 720 }, [2]u16{ overlay.export_settings.custom_width, overlay.export_settings.custom_height });

    // Pressed: the value is shown selected (reverse video).
    _ = clickAt(&overlay, width_r, state);
    try std.testing.expectEqualStrings("1280", overlay.exportSizeFieldText(&buf, 0));
    try std.testing.expect(hasFillColor(try overlay.buildVertices(state), width_r, accent));
    // A non-digit is dropped and keeps the selection.
    _ = overlay.handleTextKey(.{ .char = 'x' });
    try std.testing.expectEqualStrings("1280", overlay.exportSizeFieldText(&buf, 0));

    // Typed without clearing: the first digit replaces the value.
    const first = overlay.handleTextKey(.{ .char = '8' });
    try std.testing.expect(first.consumed and first.visual_changed);
    typeText(&overlay, "00");
    try std.testing.expectEqualStrings("800", overlay.exportSizeFieldText(&buf, 0));
    try std.testing.expectEqual(UiAction.none, overlay.handleTextKey(.enter).action);
    try std.testing.expectEqual(@as(u16, 800), overlay.export_settings.custom_width);

    // Committed without typing: the value stays.
    _ = clickAt(&overlay, height_r, state);
    _ = overlay.handleTextKey(.enter);
    try std.testing.expectEqual(@as(u16, 720), overlay.export_settings.custom_height);
    _ = clickAt(&overlay, width_r, state);
    _ = clickAt(&overlay, StudioOverlay.exportRowLabelRect(card, width_r), state);
    try std.testing.expectEqual(@as(u16, 800), overlay.export_settings.custom_width);

    // Backspace clears the selected value; then the typed digits are the value.
    _ = clickAt(&overlay, height_r, state);
    _ = overlay.handleTextKey(.backspace);
    try std.testing.expectEqualStrings("", overlay.exportSizeFieldText(&buf, 1));
    typeText(&overlay, "600");
    try std.testing.expectEqualStrings("600", overlay.exportSizeFieldText(&buf, 1));
    _ = overlay.handleTextKey(.enter);
    try std.testing.expectEqual(@as(u16, 600), overlay.export_settings.custom_height);

    // Once typing starts, the selection is gone and Backspace removes one digit.
    _ = clickAt(&overlay, height_r, state);
    typeText(&overlay, "48");
    _ = overlay.handleTextKey(.backspace);
    try std.testing.expectEqualStrings("4", overlay.exportSizeFieldText(&buf, 1));
    _ = overlay.handleTextKey(.escape);
    try std.testing.expectEqual(@as(u16, 600), overlay.export_settings.custom_height);
}

test "export failure modal wraps a long write-failure sentence over at most 4 lines without cutting it (T025)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try loadTestOverlay(gpa, mf.data);
    defer overlay.deinit();

    const reason = "保存先に書き込む権限がありません: /home/user/projects/simulation-results/2026-12-13/turbine_case_042/exports/very_long_folder_name_for_review/p3_export.png（AccessDenied）";
    for ([_][2]u32{ .{ 1280, 720 }, .{ 800, 600 }, .{ 960, 540 } }) |wh| {
        var state = testState(true, false, 10);
        state.width = wh[0];
        state.height = wh[1];
        const card = overlay.computeLayout(state).export_result_card;
        overlay.openExportModal(null);
        overlay.beginExportProgress();
        try overlay.finishExportFailed(reason);
        try std.testing.expectEqual(ExportModalPhase.failed, overlay.exportModalPhase());

        // The lines are the whole sentence, at most 4, each inside the text box.
        const box_w = card.w - 40.0;
        var lines: [banner_max_lines][]const u8 = undefined;
        const n = wrapByEstimate(reason, banner_path_px, box_w, &lines);
        try std.testing.expect(n >= 2 and n <= banner_max_lines);
        var joined: std.ArrayList(u8) = .empty;
        defer joined.deinit(gpa);
        overlay.frame_scale = 1.0;
        for (lines[0..n]) |line| {
            try joined.appendSlice(gpa, line);
            try std.testing.expect((try overlay.measureText(line, banner_path_px, false)).width <= box_w);
        }
        try std.testing.expectEqualStrings(reason, joined.items);

        // Every drawn glyph quad (advance plus the glyph's own margin) stays
        // well inside the card, above ［閉じる］. Only the glyphs drawn over
        // the scrim are the modal's (the screen under it has text too).
        const close_r = StudioOverlay.pickerCloseRect(card);
        var glyphs: usize = 0;
        const verts = try overlay.buildVertices(state);
        var modal_first: usize = 0;
        for (verts, 0..) |v, i| {
            if (v.params[3] == 3.0 and std.meta.eql(v.color, overlay.tok.scrim)) modal_first = i;
        }
        try std.testing.expect(modal_first > 0);
        for (verts[modal_first..]) |v| {
            if (v.params[3] != 1.0 or !card.contains(v.pos_px[0], v.pos_px[1])) continue;
            if (v.pos_px[1] < card.y + 48.0 or v.pos_px[1] >= close_r.y) continue;
            glyphs += 1;
            errdefer std.debug.print("glyph at {d},{d} card {any}\n", .{ v.pos_px[0], v.pos_px[1], card });
            try std.testing.expect(v.pos_px[0] >= card.x + 8.0 and v.pos_px[0] <= card.x + card.w - 8.0);
        }
        try std.testing.expect(glyphs > 0);

        // ［閉じる］ goes back to the settings (unchanged from 008).
        _ = clickAt(&overlay, close_r, state);
        try std.testing.expectEqual(ExportModalPhase.configuring, overlay.exportModalPhase());
        try std.testing.expect(overlay.isExportModalOpen());
        overlay.closeExportModal();
    }
}

test "export completion modal shows the vector SVG warning in 3 lines on a 248 card; none keeps the 008 modal (T033)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try loadTestOverlay(gpa, mf.data);
    defer overlay.deinit();
    const state = testState(true, false, 10);
    const layout = overlay.computeLayout(state);
    const warning = "ベクター SVG の要素が上限を超えました（123,456,789 > 25,000）。ベクターのまま書き出しましたが、開くのに時間がかかることがあります。";

    // No warning: the 008 card (560 x 200) and buttons.
    overlay.beginExportProgress();
    try overlay.finishExportCompleted("/data/exports/p3_export.svg");
    try std.testing.expectEqual(layout.export_result_card, overlay.exportResultCard(layout));

    // Warning: 248 high, the buttons 48 lower from the card top.
    try overlay.setExportResultWarning(warning);
    try std.testing.expectEqualStrings(warning, overlay.export_result_warning.items);
    const c = overlay.exportResultCard(layout);
    try std.testing.expectEqual(@as(f32, 248.0), c.h);
    try std.testing.expectEqual(layout.export_result_card.w, c.w);
    try std.testing.expectEqual(c.y + 248.0 - 46.0, StudioOverlay.exportResultOkRect(c).y);
    try std.testing.expectEqual(StudioOverlay.exportResultOkRect(layout.export_result_card).y - layout.export_result_card.y + 48.0, StudioOverlay.exportResultOkRect(c).y - c.y);
    try std.testing.expect(c.y >= 12.0 and c.y + c.h <= layout.screen_h);

    // 3 lines of `status_warning` from y = 130, inside the text width.
    const verts = try overlay.buildVertices(state);
    const band = Rect{ .x = c.x + 20.0, .y = c.y + 130.0, .w = c.w - 40.0, .h = 45.0 };
    var warn_glyphs: usize = 0;
    for (verts) |v| {
        if (v.params[3] == 1.0 and colorNear(v.color, design_tokens.dark.status_warning) and band.contains(v.pos_px[0], v.pos_px[1])) warn_glyphs += 1;
    }
    try std.testing.expect(warn_glyphs > 0);
    var lines: [3][]const u8 = undefined;
    var line_buf: [512]u8 = undefined;
    overlay.frame_scale = 1.0;
    const n = try overlay.exportResultWarningLines(c.w - 40.0, &lines, &line_buf);
    try std.testing.expect(n >= 2 and n <= 3);
    for (lines[0..n]) |line| try std.testing.expect((try overlay.measureText(line, 12, false)).width <= c.w - 40.0);

    // ［OK］ is hit at its new place.
    const ok = clickAt(&overlay, StudioOverlay.exportResultOkRect(c), state);
    try std.testing.expect(ok.consumed);
    try std.testing.expectEqual(ExportModalPhase.closed, overlay.exportModalPhase());

    // Too long for 3 lines: the 3rd line ends with 「…」.
    overlay.beginExportProgress();
    try overlay.finishExportCompleted("/data/exports/p3_export.svg");
    try overlay.setExportResultWarning(warning ++ warning ++ warning);
    const long_n = try overlay.exportResultWarningLines(c.w - 40.0, &lines, &line_buf);
    try std.testing.expectEqual(@as(usize, 3), long_n);
    try std.testing.expect(std.mem.endsWith(u8, lines[2], "…"));
    try std.testing.expect((try overlay.measureText(lines[2], 12, false)).width <= c.w - 40.0);

    // Set again: replaced; an empty text clears it; the next result clears it.
    try overlay.setExportResultWarning(warning);
    try std.testing.expectEqualStrings(warning, overlay.export_result_warning.items);
    try overlay.setExportResultWarning("");
    try std.testing.expectEqualStrings("", overlay.export_result_warning.items);
    try std.testing.expectEqual(layout.export_result_card, overlay.exportResultCard(layout));
    try overlay.setExportResultWarning(warning);
    try overlay.finishExportCompletedWithReason("/data/exports/p3_export.png", .none);
    try std.testing.expectEqualStrings("", overlay.export_result_warning.items);
    try overlay.setExportResultWarning(warning);
    try overlay.finishExportFailed("x");
    try std.testing.expectEqualStrings("", overlay.export_result_warning.items);
}

test "SC-009-8: UI scale 1.0 vertices of the completion modal with the vector SVG warning (T033)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try sc0085Overlay(gpa, mf.data);
    defer overlay.deinit();
    overlay.beginExportProgress();
    try overlay.finishExportCompleted("/data/exports/p3_export.svg");
    try overlay.setExportResultWarning("ベクター SVG の要素が上限を超えました（30,000 > 25,000）。ベクターのまま書き出しました。");
    try sc0085Check(try overlay.buildVertices(testState(true, false, 10)), sc0085_hash_completed_warning);
}

test "StudioOverlay export modal controls stay inside the card without overlapping" {
    const sizes = [_][2]u32{ .{ 1280, 720 }, .{ 1024, 768 }, .{ 800, 600 }, .{ 960, 540 } };
    for (sizes) |size| {
        var state = testState(true, false, 10);
        state.width = size[0];
        state.height = size[1];
        const layout = StudioOverlay.layoutFor(.{}, state);
        const card = layout.export_card;
        try std.testing.expect(card.y >= 0.0 and card.y + card.h <= layout.screen_h);

        // 011: the tabs, and the formats of one tab at a time (FR-031).
        for (0..export_tab_labels.len) |tab| {
            var rects: [32]Rect = undefined;
            var n: usize = 0;
            for (0..export_tab_labels.len) |k| {
                rects[n] = StudioOverlay.exportTabRect(card, k);
                n += 1;
            }
            for (export_formats, 0..) |f, i| {
                if (@intFromEnum(ExportTab.ofFormat(f)) != tab) continue;
                rects[n] = StudioOverlay.exportFormatRect(card, i);
                n += 1;
            }
            for (0..3) |i| {
                rects[n] = StudioOverlay.exportSectionCtrlRect(StudioOverlay.exportSectionCard(card, .mp4, i), i);
                n += 1;
            }
            for ([_]Rect{
                StudioOverlay.exportWarningRect(card),
                StudioOverlay.exportDirFieldRect(card),
                StudioOverlay.exportPickFolderRect(card),
                StudioOverlay.exportNameFieldRect(card),
                StudioOverlay.exportSubmitRect(card),
                StudioOverlay.exportFooterCloseRect(card),
                StudioOverlay.exportCloseXRect(card),
            }) |r| {
                rects[n] = r;
                n += 1;
            }
            for (rects[0..n], 0..) |a, i| {
                try std.testing.expect(card.contains(a.x, a.y) and card.contains(a.x + a.w, a.y + a.h));
                for (rects[i + 1 .. n]) |b| try std.testing.expect(!rectsIntersect(a, b));
            }
        }

        // Controls inside a settings row stay inside that row.
        const row = StudioOverlay.exportSectionCtrlRect(card, 1);
        for ([_]Rect{
            StudioOverlay.exportCrfPresetRect(card, 1, 0),
            StudioOverlay.exportCrfPresetRect(card, 1, 2),
            StudioOverlay.exportCrfSliderRect(card, 1),
            StudioOverlay.exportLoopRect(card, 1, 0),
            StudioOverlay.exportLoopRect(card, 1, 1),
            StudioOverlay.rowSlot(row, video_codecs.len, video_codecs.len - 1, export_choice_max_w),
        }) |r| {
            try std.testing.expect(r.x >= row.x and r.x + r.w <= row.x + row.w + 0.01);
        }
        try std.testing.expect(!rectsIntersect(StudioOverlay.exportCrfPresetRect(card, 1, 2), StudioOverlay.exportCrfSliderRect(card, 1)));
    }
}

test "StudioOverlay snaps glyph quads to whole pixels and groups the toolbar with hairlines" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    // Odd sizes make every centered label start at a fractional position;
    // every glyph corner stays on a whole physical pixel at every UI scale (UI-021).
    for ([_]f32{ 1.25, 1.5, 2.0 }) |scale| {
        var scaled = testState(true, true, 10);
        scaled.width = 1281;
        scaled.height = 721;
        scaled.ui_scale = scale;
        var glyphs: usize = 0;
        for (try overlay.buildVertices(scaled)) |v| {
            if (v.params[3] != 1.0) continue;
            glyphs += 1;
            try std.testing.expectEqual(@round(v.pos_px[0]), v.pos_px[0]);
            try std.testing.expectEqual(@round(v.pos_px[1]), v.pos_px[1]);
        }
        try std.testing.expect(glyphs > 0);
    }
    var state = testState(true, true, 10);
    state.width = 1281;
    state.height = 721;
    const verts = try overlay.buildVertices(state);
    var glyph_verts: usize = 0;
    for (verts) |v| {
        if (v.params[3] != 1.0) continue;
        glyph_verts += 1;
        try std.testing.expectEqual(@round(v.pos_px[0]), v.pos_px[0]);
        try std.testing.expectEqual(@round(v.pos_px[1]), v.pos_px[1]);
    }
    try std.testing.expect(glyph_verts > 0);

    // T068: three groups (`contracts/screen-layout.md` 2.3) separated by a
    // 1px hairline; the middle group is centered between the other two, so
    // the space between groups is at least the old group gap.
    const layout = overlay.computeLayout(state);
    try std.testing.expectEqual(toolbar_buttons.len, toolbar_test_order.len);
    var groups: usize = 1;
    for (1..toolbar_test_order.len) |i| {
        const prev = overlay.uiControlRect(state, toolbar_test_order[i - 1].control).?;
        const cur = overlay.uiControlRect(state, toolbar_test_order[i].control).?;
        const gap = cur.x - (prev.x + prev.w);
        if (toolbar_test_order[i].group != toolbar_test_order[i - 1].group) {
            groups += 1;
            try std.testing.expect(gap >= toolbar_group_gap - 1e-3);
            const sep = StudioOverlay.toolbarSeparatorRect(layout.toolbar, i);
            try std.testing.expectEqual(@as(f32, 1.0), sep.w);
            try std.testing.expectEqual(@round(sep.x), sep.x);
            try std.testing.expect(sep.x > prev.x + prev.w and sep.x + sep.w < cur.x);
        } else {
            try std.testing.expectApproxEqAbs(toolbar_gap, gap, 1e-3);
        }
    }
    try std.testing.expectEqual(@as(usize, 3), groups);
    // ［開く］ is the first button of the bar.
    try std.testing.expectApproxEqAbs(layout.toolbar.x + toolbar_pad_x, overlay.uiControlRect(state, .{ .command = .open_file }).?.x, 1e-3);
    // The redundant ［表現］ button is gone (`FR-007`).
    for (toolbar_buttons) |b| try std.testing.expect(!std.mem.eql(u8, b.label, "表現"));

    // T068: ［書き出し］ is the primary (accent) button next to ［開く］; ［ヘルプ］
    // ends the bar 10 from its right end.
    const exp_r = overlay.uiControlRect(state, .{ .command = .export_media }).?;
    const accent = design_tokens.widgetStyleFlags(&design_tokens.dark, .accent, .{}).container;
    try std.testing.expect(hasFillColor(verts, exp_r, accent));
    const last = overlay.uiControlRect(state, .{ .command = .show_shortcuts }).?;
    try std.testing.expectApproxEqAbs(layout.toolbar.x + layout.toolbar.w - toolbar_pad_x, last.x + last.w, 1e-3);

    // The bar stays clear of the gizmo at common window widths.
    for ([_]u32{ 1024, 1280, 1920 }) |w| {
        var s = testState(true, false, 10);
        s.width = w;
        const l = overlay.computeLayout(s);
        try std.testing.expect(!rectsIntersect(l.toolbar, l.gizmo_box));
    }
}

/// Toolbar operations in bar order, with their group (T058: pressed through
/// `uiControlRect`, so a new toolbar changes this list, not the tests).
const toolbar_test_order = [_]struct { control: UiControl, group: u8 }{
    .{ .control = .{ .command = .open_file }, .group = 0 },
    .{ .control = .{ .command = .export_media }, .group = 0 },
    .{ .control = .{ .view = .fit_all }, .group = 1 },
    .{ .control = .{ .view = .front }, .group = 1 },
    .{ .control = .{ .view = .top }, .group = 1 },
    .{ .control = .{ .view = .side }, .group = 1 },
    .{ .control = .{ .view = .iso }, .group = 1 },
    .{ .control = .{ .theme = .dark }, .group = 2 },
    .{ .control = .{ .theme = .light }, .group = 2 },
    .{ .control = .{ .command = .open_settings }, .group = 2 },
    .{ .control = .{ .command = .show_shortcuts }, .group = 2 },
};

test "StudioOverlay toolbar labels fit their buttons" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    for (toolbar_buttons) |btn| {
        // T068: ［設定］［ヘルプ］ show their icon only.
        if (btn.kind == .open_settings or btn.kind == .open_help) continue;
        // ［開く］ has the folder icon before the text (the user's answer,
        // 2026-12-14): the icon and the 6 after it count too, as `emitControl` lays them out.
        const icon_w: f32 = if (btn.icon != null) @min(18.0, @max(toolbar_btn_h - 10.0, 8.0)) + 6.0 else 0.0;
        const text_w = (try overlay.atlas.measureUtf8(btn.label, 13, false)).width;
        try std.testing.expect(icon_w + text_w + 2.0 * toolbar_min_label_pad <= btn.width);
    }
}

test "StudioOverlay 「ファイル」→「フォルダを開く…」 opens the folder fallback picker (004 FR-006)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    const state = testState(true, false, 10);
    const layout = overlay.computeLayout(state);
    const open_r = overlay.uiControlRect(state, .{ .command = .open_file }).?;
    // T068: ［フォルダを開く］ moved from the toolbar to 「ファイル」 (FR-002).
    try std.testing.expect(overlay.uiControlRect(state, .{ .command = .open_folder }) == null);
    const file_p = centerOf(overlay.uiControlRect(state, .{ .menu = .file }).?);
    _ = overlay.handlePointerDown(file_p[0], file_p[1], state);
    _ = overlay.handlePointerUp(file_p[0], file_p[1], state);
    const r = overlay.uiControlRect(state, .{ .command = .open_folder }).?;

    const p = centerOf(r);
    try std.testing.expectEqual(WidgetKind.menu_item, overlay.hitTest(layout, state, p[0], p[1]).kind);
    const down = overlay.handlePointerDown(p[0], p[1], state);
    try std.testing.expectEqual(UiAction.open_folder, down.action);
    try std.testing.expect(down.consumed and down.visual_changed);
    _ = overlay.handlePointerUp(p[0], p[1], state);
    // The fallback is the open-file picker, whose ［このフォルダを開く］ loads the folder.
    try std.testing.expect(overlay.isFilePickerOpen());
    try std.testing.expectEqual(PickerMode.open_file, overlay.pickerMode());
    try std.testing.expect(overlay.picker_for_open_folder);
    const folder_btn = centerOf(StudioOverlay.pickerSelectFolderRect(layout.picker_card));
    try std.testing.expectEqual(WidgetKind.picker_open_folder, overlay.hitTest(layout, state, folder_btn[0], folder_btn[1]).kind);
    const pick = overlay.handlePointerDown(folder_btn[0], folder_btn[1], state);
    try std.testing.expectEqualStrings(overlay.current_dir.items, pick.action.load_path);
    try std.testing.expect(!overlay.isFilePickerOpen());

    // ［開く］ resets the folder flag (plain file picker).
    const op = centerOf(open_r);
    try std.testing.expectEqual(UiAction.open_file, overlay.handlePointerDown(op[0], op[1], state).action);
    try std.testing.expect(!overlay.picker_for_open_folder);
    overlay.closeFilePicker();

    // The longer bar still clears the gizmo at the smallest tested width.
    var narrow = testState(true, false, 10);
    narrow.width = 1024;
    narrow.height = 768;
    const nl = overlay.computeLayout(narrow);
    try std.testing.expect(!rectsIntersect(nl.toolbar, nl.gizmo_box));
    try std.testing.expect(StudioOverlay.toolbarButtonRect(nl.toolbar, 0).x >= nl.shell.toolbar.x + 10.0);
}

test "StudioOverlay right HUD shows the active layer's step line only with two or more layers (005 FR-008)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    var rows = [_]LayerRowView{
        .{ .id = 1, .name = "a.vtu", .visible = true, .representation = .auto, .step_count = 10, .active = true, .stats = .{ .local_step = 2, .step_count = 10, .step_time = 0.2 } },
        .{ .id = 2, .name = "b.vtu", .visible = true, .representation = .auto, .step_count = 4, .active = false, .stats = .{ .local_step = 3, .step_count = 4, .step_time = 1.5 } },
    };
    var buf: [96]u8 = undefined;

    // One layer: no step line (the single-layer HUD is unchanged).
    var single = testState(true, false, 10);
    single.layers = rows[0..1];
    single.layer_count = 1;
    try std.testing.expect(activeLayerStepLine(&buf, single) == null);

    var state = testState(true, false, 10);
    state.layers = &rows;
    state.layer_count = 2;
    state.comparison.show_compare_hud = true;
    try std.testing.expectEqualStrings("ステップ: 3 / 10  t=0.20", activeLayerStepLine(&buf, state).?);
    // Focusing layer 2 switches the line to its own local step and time.
    rows[0].active = false;
    rows[1].active = true;
    try std.testing.expectEqualStrings("ステップ: 4 / 4  t=1.50", activeLayerStepLine(&buf, state).?);
    // A stale local step never exceeds the layer's step count.
    rows[1].stats.local_step = 9;
    try std.testing.expectEqualStrings("ステップ: 4 / 4  t=1.50", activeLayerStepLine(&buf, state).?);
    rows[1].stats.local_step = 3;

    // T070: the step line is in the left panel's 「データ」 section (T069) and
    // the colorbar in the right panel's 「カラーマップ」 section, clear of the
    // comparison table (compare HUD shown).
    const sizes = [_][2]u32{ .{ 1280, 720 }, .{ 1024, 768 }, .{ 800, 600 }, .{ 640, 400 } };
    for (sizes) |size| {
        state.width = size[0];
        state.height = size[1];
        const l = overlay.computeLayout(state);
        _ = try overlay.buildVertices(state);
        try std.testing.expect(overlay.uiRegionRect(state, .data_step_line) != null);
        const geo = overlay.rightGeo(state) orelse continue;
        try std.testing.expect(t061Inside(StudioOverlay.rightColormapBarRect(geo), geo.sections[3]));
        try std.testing.expect(!rectsIntersect(geo.panel, l.compare_card));
    }

    // The step line draws different pixels for the two active layers.
    state.width = 1280;
    state.height = 720;
    const line_box = overlay.uiRegionRect(state, .data_step_line).?;
    const v_b = try gpa.dupe(UiVertex, try overlay.buildVertices(state));
    defer gpa.free(v_b);
    rows[0].active = true;
    rows[1].active = false;
    const v_a = try overlay.buildVertices(state);
    var glyphs_a: usize = 0;
    var glyphs_b: usize = 0;
    for (v_a) |v| {
        if (v.params[3] == 1.0 and line_box.contains(v.pos_px[0], v.pos_px[1])) glyphs_a += 1;
    }
    for (v_b) |v| {
        if (v.params[3] == 1.0 and line_box.contains(v.pos_px[0], v.pos_px[1])) glyphs_b += 1;
    }
    try std.testing.expect(glyphs_a > 0 and glyphs_b > 0);
    try std.testing.expect(glyphs_a != glyphs_b);
}

test "StudioOverlay FPS popup: opens above the fps button, picking 120 fps closes it and emits set_fps" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    const state = testState(true, false, 10);
    const layout = overlay.computeLayout(state);
    const fps_btn = StudioOverlay.timelineBtnRect(layout.timeline_bar, fps_btn_index);
    const fps_p = centerOf(fps_btn);

    // The fps button opens the popup instead of cycling the rate.
    const open_res = overlay.handlePointerDown(fps_p[0], fps_p[1], state);
    try std.testing.expectEqual(UiAction.none, open_res.action);
    try std.testing.expect(open_res.consumed and open_res.visual_changed);
    _ = overlay.handlePointerUp(fps_p[0], fps_p[1], state);
    try std.testing.expect(overlay.isFpsPopupOpen());

    // Directly above the button, listing every preset.
    const pop = StudioOverlay.fpsPopupRect(layout);
    try std.testing.expect(pop.y + pop.h <= fps_btn.y);
    try std.testing.expectEqual(@as(usize, 6), fps_popup_presets.len);
    try std.testing.expectEqual(@as(f32, 120.0), fps_popup_presets[5]);
    for (0..fps_popup_presets.len) |i| {
        const r = StudioOverlay.fpsOptionRect(pop, i);
        try std.testing.expect(pop.contains(r.x, r.y) and pop.contains(r.x + r.w, r.y + r.h));
    }
    try std.testing.expect((try overlay.buildVertices(state)).len > 0);

    // Picking 120 fps emits it and closes the popup in the same event.
    const p120 = centerOf(StudioOverlay.fpsOptionRect(pop, 5));
    try std.testing.expect(overlay.isPointerOverUi(p120[0], p120[1], state));
    const pick = overlay.handlePointerDown(p120[0], p120[1], state);
    try std.testing.expectEqual(UiAction{ .set_fps = 120.0 }, pick.action);
    try std.testing.expect(pick.consumed and pick.visual_changed);
    try std.testing.expect(!overlay.isFpsPopupOpen());
    _ = overlay.handlePointerUp(p120[0], p120[1], state);

    // An outside press on the viewport only closes it (no camera drag).
    _ = overlay.handlePointerDown(fps_p[0], fps_p[1], state);
    _ = overlay.handlePointerUp(fps_p[0], fps_p[1], state);
    try std.testing.expect(overlay.isFpsPopupOpen());
    try std.testing.expect(!overlay.isPointerOverUi(640.0, 300.0, state));
    const outside = overlay.handlePointerDown(640.0, 300.0, state);
    try std.testing.expectEqual(UiAction.none, outside.action);
    try std.testing.expect(outside.consumed and outside.visual_changed);
    try std.testing.expect(!overlay.isFpsPopupOpen());
    _ = overlay.handlePointerUp(640.0, 300.0, state);

    // Pressing the fps button again closes it; another widget closes it and acts.
    _ = overlay.handlePointerDown(fps_p[0], fps_p[1], state);
    _ = overlay.handlePointerUp(fps_p[0], fps_p[1], state);
    _ = overlay.handlePointerDown(fps_p[0], fps_p[1], state);
    _ = overlay.handlePointerUp(fps_p[0], fps_p[1], state);
    try std.testing.expect(!overlay.isFpsPopupOpen());
    _ = overlay.handlePointerDown(fps_p[0], fps_p[1], state);
    _ = overlay.handlePointerUp(fps_p[0], fps_p[1], state);
    const loop_p = centerOf(StudioOverlay.timelineBtnRect(layout.timeline_bar, 3));
    try std.testing.expectEqual(UiAction.toggle_loop, overlay.handlePointerDown(loop_p[0], loop_p[1], state).action);
    try std.testing.expect(!overlay.isFpsPopupOpen());
    _ = overlay.handlePointerUp(loop_p[0], loop_p[1], state);
}

test "StudioOverlay FPS popup is closed whenever a modal opens (popupExclusivityInv)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();
    try overlay.setShortcutInputs(.{});

    // Tall enough that the fps button is below the export modal card (the
    // press behind the scrim is an outside click).
    var state = testState(true, false, 10);
    state.height = 900;
    const layout = overlay.computeLayout(state);
    const fps_p = centerOf(StudioOverlay.timelineBtnRect(layout.timeline_bar, fps_btn_index));
    try std.testing.expect(!layout.export_card.contains(fps_p[0], fps_p[1]));

    // Host-opened export modal.
    _ = overlay.handlePointerDown(fps_p[0], fps_p[1], state);
    _ = overlay.handlePointerUp(fps_p[0], fps_p[1], state);
    try std.testing.expect(overlay.isFpsPopupOpen());
    overlay.openExportModal(null);
    try std.testing.expect(!overlay.isFpsPopupOpen());

    // While the modal is open the fps button is behind the scrim: the press
    // closes the modal (outside click) and does not open the popup.
    const behind = overlay.handlePointerDown(fps_p[0], fps_p[1], state);
    try std.testing.expectEqual(UiAction.none, behind.action);
    try std.testing.expect(!overlay.isFpsPopupOpen());
    try std.testing.expect(!overlay.isExportModalOpen());
    _ = overlay.handlePointerUp(fps_p[0], fps_p[1], state);

    // Toolbar ［開く］ while the popup is open: the picker opens, the popup closes.
    _ = overlay.handlePointerDown(fps_p[0], fps_p[1], state);
    _ = overlay.handlePointerUp(fps_p[0], fps_p[1], state);
    try std.testing.expect(overlay.isFpsPopupOpen());
    const open_p = centerOf(overlay.uiControlRect(state, .{ .command = .open_file }).?);
    try std.testing.expectEqual(UiAction.open_file, overlay.handlePointerDown(open_p[0], open_p[1], state).action);
    _ = overlay.handlePointerUp(open_p[0], open_p[1], state);
    try std.testing.expect(overlay.isFilePickerOpen());
    try std.testing.expect(!overlay.isFpsPopupOpen());
    overlay.closeFilePicker();

    // Host-opened folder picker.
    _ = overlay.handlePointerDown(fps_p[0], fps_p[1], state);
    _ = overlay.handlePointerUp(fps_p[0], fps_p[1], state);
    overlay.openFolderPicker();
    try std.testing.expect(!overlay.isFpsPopupOpen());
    overlay.closeFilePicker();

    // Even a stale flag is never drawn or hit-tested together with a modal.
    overlay.fps_popup_open = true;
    overlay.openExportModal(null);
    overlay.fps_popup_open = true;
    try std.testing.expect(!overlay.fpsPopupShown(state));
}

test "FilePickerSortOrder: modified_desc by default, name_asc toggle, directories always first" {
    const gpa = std.testing.allocator;
    const Spec = struct { name: []const u8, is_dir: bool, mtime: i128 };
    const specs = [_]Spec{
        .{ .name = "a_old.vtk", .is_dir = false, .mtime = 100 },
        .{ .name = "step_10.vtk", .is_dir = false, .mtime = 200 },
        .{ .name = "b_new.vtk", .is_dir = false, .mtime = 300 },
        .{ .name = "zz_dir", .is_dir = true, .mtime = 10 },
        .{ .name = "step_2.vtk", .is_dir = false, .mtime = 200 },
        .{ .name = "aa_dir", .is_dir = true, .mtime = 900 },
    };
    var entries: [specs.len]PickerEntry = undefined;
    var made: usize = 0;
    defer {
        for (entries[0..made]) |e| gpa.free(e.name);
    }
    for (specs, 0..) |s, i| {
        entries[i] = .{
            .name = try gpa.dupe(u8, s.name),
            .is_dir = s.is_dir,
            .mtime_ns = s.mtime,
            .kind_badge = pickerKindBadge(s.name, s.is_dir),
        };
        made += 1;
    }

    // Newest first; equal times (step_2 / step_10) in natural order.
    sortPickerEntries(&entries, .modified_desc);
    const by_time = [_][]const u8{ "aa_dir", "zz_dir", "b_new.vtk", "step_2.vtk", "step_10.vtk", "a_old.vtk" };
    for (by_time, 0..) |want, i| try std.testing.expectEqualStrings(want, entries[i].name);

    sortPickerEntries(&entries, .name_asc);
    const by_name = [_][]const u8{ "aa_dir", "zz_dir", "a_old.vtk", "b_new.vtk", "step_2.vtk", "step_10.vtk" };
    for (by_name, 0..) |want, i| try std.testing.expectEqualStrings(want, entries[i].name);

    // The overlay starts newest-first and the header button toggles the order.
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.createDir(std.testing.io, "z_folder", .default_dir);
    for ([_][]const u8{ "b.vtk", "a.vtu" }) |fname| {
        const f = try tmp.dir.createFile(std.testing.io, fname, .{});
        f.close(std.testing.io);
    }
    var dir_path_buf: [4096]u8 = undefined;
    const dir_len = try tmp.dir.realPath(std.testing.io, &dir_path_buf);

    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();
    try overlay.setShortcutInputs(.{});
    try std.testing.expectEqual(FilePickerSortOrder.modified_desc, overlay.pickerSortOrder());
    overlay.navigateToSlice(dir_path_buf[0..dir_len]);
    overlay.openFilePicker();
    try std.testing.expectEqual(@as(usize, 3), overlay.entries.items.len);
    try std.testing.expectEqualStrings("z_folder", overlay.entries.items[0].name);
    try std.testing.expectEqual(PickerKindBadge.dir, overlay.entries.items[0].kind_badge);

    const state = testState(false, false, 1);
    const layout = overlay.computeLayout(state);
    // `UI-024`: 更新日時 | 名前 side by side; each sets its own order.
    const sort_p = centerOf(StudioOverlay.pickerSortChoiceRect(layout.picker_card, overlay.shortcutItems(), 1));
    const res = overlay.handlePointerDown(sort_p[0], sort_p[1], state);
    try std.testing.expect(res.consumed and res.visual_changed);
    _ = overlay.handlePointerUp(sort_p[0], sort_p[1], state);
    try std.testing.expectEqual(FilePickerSortOrder.name_asc, overlay.pickerSortOrder());
    // Pressing 名前 again keeps the name order.
    _ = overlay.handlePointerDown(sort_p[0], sort_p[1], state);
    _ = overlay.handlePointerUp(sort_p[0], sort_p[1], state);
    try std.testing.expectEqual(FilePickerSortOrder.name_asc, overlay.pickerSortOrder());
    try std.testing.expectEqualStrings("z_folder", overlay.entries.items[0].name);
    try std.testing.expectEqualStrings("a.vtu", overlay.entries.items[1].name);
    try std.testing.expectEqualStrings("b.vtk", overlay.entries.items[2].name);
    try std.testing.expect((try overlay.buildVertices(state)).len > 0);

    const recent_p = centerOf(StudioOverlay.pickerSortChoiceRect(layout.picker_card, overlay.shortcutItems(), 0));
    _ = overlay.handlePointerDown(recent_p[0], recent_p[1], state);
    _ = overlay.handlePointerUp(recent_p[0], recent_p[1], state);
    try std.testing.expectEqual(FilePickerSortOrder.modified_desc, overlay.pickerSortOrder());
    try std.testing.expect(overlay.entries.items[0].is_dir);
}

test "layer-removal toast emits undo_layer_change only while toast_undo is set" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    var state = testState(true, false, 10);
    state.toast_text = "レイヤーを削除: b.vtu（クリックまたは Ctrl+Z で元に戻す）";
    const p = centerOf(overlay.computeLayout(state).toast_box);

    // A plain toast only swallows the click.
    const plain = overlay.handlePointerDown(p[0], p[1], state);
    try std.testing.expect(plain.consumed);
    try std.testing.expectEqual(UiAction.none, plain.action);
    _ = overlay.handlePointerUp(p[0], p[1], state);

    state.toast_undo = true;
    const undo = overlay.handlePointerDown(p[0], p[1], state);
    try std.testing.expect(undo.consumed);
    try std.testing.expectEqual(UiAction.undo_layer_change, undo.action);
    _ = overlay.handlePointerUp(p[0], p[1], state);
    try std.testing.expect((try overlay.buildVertices(state)).len > 0);
}

test "buildPickerEntryFromStat: real mtime for every entry, size for files only" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "flow.vtk", .data = "0123456789" });

    var st = try tmp.dir.statFile(io, "flow.vtk", .{});
    st.mtime.nanoseconds = 1_234_567;

    const file_entry = buildPickerEntryFromStat(try gpa.dupe(u8, "flow.vtk"), false, st);
    defer gpa.free(file_entry.name);
    try std.testing.expectEqual(@as(i128, 1_234_567), file_entry.mtime_ns);
    try std.testing.expectEqual(@as(u64, 10), file_entry.size_bytes);
    try std.testing.expectEqual(PickerKindBadge.vtk, file_entry.kind_badge);

    const dir_entry = buildPickerEntryFromStat(try gpa.dupe(u8, "results"), true, st);
    defer gpa.free(dir_entry.name);
    try std.testing.expectEqual(@as(i128, 1_234_567), dir_entry.mtime_ns);
    try std.testing.expectEqual(@as(u64, 0), dir_entry.size_bytes);
    try std.testing.expectEqual(PickerKindBadge.dir, dir_entry.kind_badge);

    // A failed stat keeps both unknown (0).
    const unknown = buildPickerEntryFromStat(try gpa.dupe(u8, "gone.vtu"), false, null);
    defer gpa.free(unknown.name);
    try std.testing.expectEqual(@as(i128, 0), unknown.mtime_ns);
    try std.testing.expectEqual(@as(u64, 0), unknown.size_bytes);
}

test "refreshFilePickerEntries: modified_desc lists the newest real file first" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    // Written oldest -> newest in natural name order, so newest-first is the
    // reverse of name order and differs from the `mtime_ns = 0` fallback.
    const names = [_][]const u8{ "a_first.vtk", "m_second.vtu", "z_third.vtk" };
    for (names, 0..) |name, i| {
        if (i > 0) try std.Io.sleep(io, .fromMilliseconds(30), .awake);
        try tmp.dir.writeFile(io, .{ .sub_path = name, .data = name });
    }
    var dir_path_buf: [4096]u8 = undefined;
    const dir_len = try tmp.dir.realPath(io, &dir_path_buf);

    var overlay = try StudioOverlay.init(io, gpa, mf.data, 1024);
    defer overlay.deinit();
    try overlay.setShortcutInputs(.{});
    try std.testing.expectEqual(FilePickerSortOrder.modified_desc, overlay.pickerSortOrder());
    overlay.navigateToSlice(dir_path_buf[0..dir_len]);
    overlay.openFilePicker();

    const items = overlay.entries.items;
    try std.testing.expectEqual(names.len, items.len);
    const newest_first = [_][]const u8{ "z_third.vtk", "m_second.vtu", "a_first.vtk" };
    for (newest_first, 0..) |want, i| {
        try std.testing.expectEqualStrings(want, items[i].name);
        try std.testing.expect(items[i].mtime_ns != 0);
        try std.testing.expectEqual(@as(u64, want.len), items[i].size_bytes);
    }
    try std.testing.expect(items[0].mtime_ns > items[1].mtime_ns);
    try std.testing.expect(items[1].mtime_ns > items[2].mtime_ns);
}

test "picker kind badges and sizes" {
    try std.testing.expectEqual(PickerKindBadge.dir, pickerKindBadge("results", true));
    try std.testing.expectEqualStrings("DIR", pickerBadgeLabel("results", .dir));
    const cases = [_]struct { name: []const u8, badge: PickerKindBadge, label: []const u8 }{
        .{ .name = "flow.vtk", .badge = .vtk, .label = "VTK" },
        .{ .name = "flow.vtk.gz", .badge = .vtk, .label = "VTK" },
        .{ .name = "mesh.VTU", .badge = .xml_vtk, .label = "VTU" },
        .{ .name = "series.pvd", .badge = .xml_vtk, .label = "PVD" },
        .{ .name = "points.csv", .badge = .csv, .label = "CSV" },
        .{ .name = "rbc.tar.gz", .badge = .archive, .label = "TAR.GZ" },
        .{ .name = "rbc.tgz", .badge = .archive, .label = "TGZ" },
        .{ .name = "rbc.tar", .badge = .archive, .label = "TAR" },
        .{ .name = "sim.zip", .badge = .archive, .label = "ZIP" },
        .{ .name = "blob.gz", .badge = .archive, .label = "GZ" },
    };
    for (cases) |c| {
        try std.testing.expectEqual(c.badge, pickerKindBadge(c.name, false));
        try std.testing.expectEqualStrings(c.label, pickerBadgeLabel(c.name, c.badge));
    }
    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("512 B", formatPickerSize(&buf, 512));
    try std.testing.expectEqualStrings("1.5 KB", formatPickerSize(&buf, 1536));
    try std.testing.expectEqualStrings("2.0 MB", formatPickerSize(&buf, 2 * 1024 * 1024));
}

test "picker path logic: Windows \\ separators and drive roots, UNC, and POSIX" {
    const gpa = std.testing.allocator;

    // Windows
    try std.testing.expectEqualStrings("C:\\Users", pickerParentPath("C:\\Users\\alice"));
    try std.testing.expectEqualStrings("C:\\", pickerParentPath("C:\\Users"));
    try std.testing.expectEqualStrings("C:\\", pickerParentPath("C:\\Users\\"));
    try std.testing.expectEqualStrings("C:\\", pickerParentPath("C:\\"));
    try std.testing.expectEqualStrings("D:/", pickerParentPath("D:/data"));
    try std.testing.expectEqualStrings("\\\\server\\share", pickerParentPath("\\\\server\\share\\run"));
    try std.testing.expectEqualStrings("\\\\server\\share", pickerParentPath("\\\\server\\share"));
    // POSIX
    try std.testing.expectEqualStrings("/home", pickerParentPath("/home/alice"));
    try std.testing.expectEqualStrings("/home", pickerParentPath("/home/alice/"));
    try std.testing.expectEqualStrings("/", pickerParentPath("/home"));
    try std.testing.expectEqualStrings("/", pickerParentPath("/"));
    try std.testing.expectEqualStrings("data", pickerParentPath("data/run1"));
    try std.testing.expectEqualStrings(".", pickerParentPath("data"));
    try std.testing.expectEqualStrings(".", pickerParentPath("."));

    const joins = [_]struct { base: []const u8, name: []const u8, want: []const u8 }{
        .{ .base = "C:\\", .name = "Users", .want = "C:\\Users" },
        .{ .base = "C:\\Users", .name = "alice", .want = "C:\\Users\\alice" },
        .{ .base = "C:", .name = "x.vtk", .want = "C:\\x.vtk" },
        .{ .base = "/home", .name = "alice", .want = "/home/alice" },
        .{ .base = "/", .name = "tmp", .want = "/tmp" },
        .{ .base = ".", .name = "x.vtk", .want = "x.vtk" },
    };
    for (joins) |j| {
        const got = try pickerJoinPathAlloc(gpa, j.base, j.name);
        defer gpa.free(got);
        try std.testing.expectEqualStrings(j.want, got);
    }

    // ［↑ 上のフォルダ］ on a Windows path stops at the drive root.
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();
    overlay.navigateToSlice("C:\\Users\\alice");
    overlay.navigateUp();
    try std.testing.expectEqualStrings("C:\\Users", overlay.current_dir.items);
    overlay.navigateUp();
    try std.testing.expectEqualStrings("C:\\", overlay.current_dir.items);
    overlay.navigateUp();
    try std.testing.expectEqualStrings("C:\\", overlay.current_dir.items);
    overlay.navigateInto("Data");
    try std.testing.expectEqualStrings("C:\\Data", overlay.current_dir.items);
}

test "StudioOverlay picker search filter, path bar, ［このフォルダを開く］, and scrollbar drag" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    try std.testing.expect(pickerNameMatches("Step_10.VTK", "step_1"));
    try std.testing.expect(pickerNameMatches("flow.vtu", "VTU"));
    try std.testing.expect(pickerNameMatches("anything", ""));
    try std.testing.expect(!pickerNameMatches("abc", "abcd"));
    try std.testing.expect(!pickerNameMatches("mesh_3.csv", "tar"));

    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "Alpha_dir", .default_dir);
    for ([_][]const u8{ "alpha_01.vtk", "ALPHA_02.vtu", "beta.csv", "notes.txt" }) |fname| {
        const f = try tmp.dir.createFile(io, fname, .{});
        f.close(io);
    }
    var base_buf: [4096]u8 = undefined;
    const base_len = try tmp.dir.realPath(io, &base_buf);
    const base = base_buf[0..base_len];
    const alpha_dir = try std.fs.path.join(gpa, &.{ base, "Alpha_dir" });
    defer gpa.free(alpha_dir);

    var overlay = try StudioOverlay.init(io, gpa, mf.data, 1024);
    defer overlay.deinit();
    try overlay.setShortcutInputs(.{});
    overlay.navigateToSlice(base);
    overlay.openFilePicker();
    try std.testing.expectEqual(@as(usize, 4), overlay.entries.items.len);

    const state = testState(false, false, 1);
    const layout = overlay.computeLayout(state);
    const items = overlay.shortcutItems();

    // Click the search field, then type: case-insensitive substring filter.
    const search_p = centerOf(StudioOverlay.pickerSearchRect(layout.picker_card, items));
    _ = overlay.handlePointerDown(search_p[0], search_p[1], state);
    _ = overlay.handlePointerUp(search_p[0], search_p[1], state);
    try std.testing.expect(overlay.isTextInputActive());
    for ("alpha") |ch| {
        const r = overlay.handleTextKey(.{ .char = ch });
        try std.testing.expect(r.consumed and r.visual_changed);
    }
    try std.testing.expectEqualStrings("alpha", overlay.pickerSearchQuery());
    try std.testing.expectEqual(@as(usize, 3), overlay.pickerVisibleCount());
    try std.testing.expect((try overlay.buildVertices(state)).len > 0);
    for (0..5) |_| _ = overlay.handleTextKey(.backspace);
    try std.testing.expectEqual(@as(usize, 4), overlay.pickerVisibleCount());
    for ("BETA") |ch| _ = overlay.handleTextKey(.{ .char = ch });
    try std.testing.expectEqual(@as(usize, 1), overlay.pickerVisibleCount());
    _ = overlay.handleTextKey(.enter);
    try std.testing.expect(!overlay.isTextInputActive());

    // Row 0 of the filtered list is beta.csv.
    const list_r = StudioOverlay.pickerListRect(layout.picker_card, items);
    const load = overlay.handlePointerDown(list_r.x + 20.0, list_r.y + 16.0, state).action;
    try std.testing.expect(std.mem.endsWith(u8, load.load_path, "beta.csv"));
    try std.testing.expect(!overlay.isFilePickerOpen());
    _ = overlay.handlePointerUp(list_r.x + 20.0, list_r.y + 16.0, state);

    // Path bar: focus fills the current folder; type a sub folder and press Enter.
    overlay.openFilePicker();
    try std.testing.expectEqualStrings("", overlay.pickerSearchQuery());
    const path_p = centerOf(StudioOverlay.pickerPathRect(layout.picker_card, items));
    _ = overlay.handlePointerDown(path_p[0], path_p[1], state);
    _ = overlay.handlePointerUp(path_p[0], path_p[1], state);
    try std.testing.expectEqualStrings(base, overlay.picker_path_input.items);
    for ("/Alpha_dir") |ch| _ = overlay.handleTextKey(.{ .char = ch });
    _ = overlay.handleTextKey(.enter);
    try std.testing.expectEqualStrings(alpha_dir, overlay.current_dir.items);
    try std.testing.expect(!overlay.isTextInputActive());

    // ［このフォルダを開く］ loads the current folder itself (file mode only).
    const open_dir_p = centerOf(StudioOverlay.pickerSelectFolderRect(layout.picker_card));
    const open_dir = overlay.handlePointerDown(open_dir_p[0], open_dir_p[1], state);
    try std.testing.expectEqualStrings(alpha_dir, open_dir.action.load_path);
    try std.testing.expect(!overlay.isFilePickerOpen());
    _ = overlay.handlePointerUp(open_dir_p[0], open_dir_p[1], state);

    // Scrollbar: thumb geometry round-trips, and dragging the thumb scrolls the list.
    const track = Rect{ .x = 0.0, .y = 100.0, .w = 8.0, .h = 200.0 };
    try std.testing.expectEqual(@as(usize, 0), pickerOffsetFromThumbY(track, 50, 10, 100.0));
    try std.testing.expectEqual(@as(usize, 40), pickerOffsetFromThumbY(track, 50, 10, 9999.0));
    try std.testing.expectEqual(@as(usize, 0), pickerOffsetFromThumbY(track, 50, 10, -50.0));
    const mid = pickerScrollThumbRect(track, 50, 10, 20);
    try std.testing.expectEqual(@as(usize, 20), pickerOffsetFromThumbY(track, 50, 10, mid.y));

    for (0..30) |i| {
        var name_buf: [32]u8 = undefined;
        const fname = try std.fmt.bufPrint(&name_buf, "mesh_{d}.csv", .{i});
        const f = try tmp.dir.createFile(io, fname, .{});
        f.close(io);
    }
    overlay.navigateToSlice(base);
    overlay.openFilePicker();
    const total = overlay.pickerVisibleCount();
    const vis_rows = StudioOverlay.visiblePickerRows(list_r);
    try std.testing.expect(total > vis_rows);
    const bar = StudioOverlay.pickerScrollTrackRect(list_r);
    const thumb = pickerScrollThumbRect(bar, total, vis_rows, 0);
    const grab = centerOf(thumb);
    const press = overlay.handlePointerDown(grab[0], grab[1], state);
    try std.testing.expect(press.consumed);
    try std.testing.expect(overlay.dragging_picker_scroll);
    try std.testing.expect(overlay.handlePointerMove(grab[0] + 40.0, bar.y + bar.h + 50.0, state).visual_changed);
    try std.testing.expectEqual(total - vis_rows, overlay.scroll_offset);
    _ = overlay.handlePointerUp(grab[0], bar.y + bar.h, state);
    try std.testing.expect(!overlay.dragging_picker_scroll);
    try std.testing.expect((try overlay.buildVertices(state)).len > 0);
}

test "StudioOverlay export modal HUD toggles fit the card and reach ExportConfig.hud" {
    const sizes = [_][2]u32{ .{ 1280, 720 }, .{ 1024, 768 }, .{ 800, 600 }, .{ 960, 540 } };
    for (sizes) |size| {
        var state = testState(true, false, 10);
        state.width = size[0];
        state.height = size[1];
        const layout = StudioOverlay.layoutFor(.{}, state);
        const card = layout.export_card;
        try std.testing.expect(card.y >= 0.0 and card.y + card.h <= layout.screen_h);

        var rects: [16]Rect = undefined;
        var n: usize = 0;
        for (0..export_hud_labels.len) |k| {
            rects[n] = StudioOverlay.exportHudToggleRect(card, k);
            n += 1;
        }
        for ([_]Rect{
            StudioOverlay.exportSectionCtrlRect(StudioOverlay.exportSectionCard(card, .mp4, 2), 2),
            StudioOverlay.exportDirFieldRect(card),
            StudioOverlay.exportPickFolderRect(card),
            StudioOverlay.exportNameFieldRect(card),
            StudioOverlay.exportSubmitRect(card),
            StudioOverlay.exportFooterCloseRect(card),
        }) |r| {
            rects[n] = r;
            n += 1;
        }
        for (rects[0..n], 0..) |a, i| {
            try std.testing.expect(card.contains(a.x, a.y) and card.contains(a.x + a.w, a.y + a.h));
            for (rects[i + 1 .. n]) |b| try std.testing.expect(!rectsIntersect(a, b));
        }
    }

    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();
    const state = testState(true, false, 10);
    const card = overlay.computeLayout(state).export_card;
    overlay.openExportModal(null);

    // All three are on by default; each click flips only its own flag.
    try std.testing.expect(overlay.export_settings.hud.colorbar and overlay.export_settings.hud.gizmo and overlay.export_settings.hud.info);
    const gizmo_p = centerOf(StudioOverlay.exportHudToggleRect(card, 1));
    const res = overlay.handlePointerDown(gizmo_p[0], gizmo_p[1], state);
    _ = overlay.handlePointerUp(gizmo_p[0], gizmo_p[1], state);
    try std.testing.expectEqual(UiAction.none, res.action);
    try std.testing.expect(res.consumed and res.visual_changed);
    try std.testing.expect(overlay.isExportModalOpen());
    try std.testing.expect(overlay.export_settings.hud.colorbar and !overlay.export_settings.hud.gizmo and overlay.export_settings.hud.info);
    const info_p = centerOf(StudioOverlay.exportHudToggleRect(card, 2));
    _ = overlay.handlePointerDown(info_p[0], info_p[1], state);
    _ = overlay.handlePointerUp(info_p[0], info_p[1], state);
    try std.testing.expect((try overlay.buildVertices(state)).len > 0);

    const cfg = overlay.export_settings.applyTo(.{});
    try std.testing.expect(cfg.hud.colorbar and !cfg.hud.gizmo and !cfg.hud.info);
    const eff = export_config.effectiveHud(cfg);
    try std.testing.expect(eff.colorbar and !eff.gizmo and !eff.info);
}

test "StudioOverlay export phases: 書き出し中... -> 書き出し完了 / failure (exportProgressFlushInv)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();
    const state = testState(true, false, 10);
    const layout = overlay.computeLayout(state);
    const submit_p = centerOf(StudioOverlay.exportSubmitRect(layout.export_card));
    const result_card = layout.export_result_card;

    try std.testing.expectEqual(ExportModalPhase.closed, overlay.exportModalPhase());
    overlay.openExportModal(null);
    try std.testing.expectEqual(ExportModalPhase.configuring, overlay.exportModalPhase());

    // ［書き出し］ moves to exporting_progress; the request is still returned.
    const ex = overlay.handlePointerDown(submit_p[0], submit_p[1], state);
    _ = overlay.handlePointerUp(submit_p[0], submit_p[1], state);
    const req = ex.action.export_media;
    try std.testing.expectEqualStrings(default_export_file_name, req.file_name);
    try std.testing.expect(!overlay.isExportModalOpen());
    try std.testing.expectEqual(ExportModalPhase.exporting_progress, overlay.exportModalPhase());
    try std.testing.expect(!overlay.isExportProgressPainted());

    // The progress card is painted into the next vertex buffer.
    try std.testing.expect((try overlay.buildVertices(state)).len > 0);
    try std.testing.expect(overlay.isExportProgressPainted());
    // While the export runs the host redraws the card with the count, then
    // 「仕上げ中...」 once the last frame is handed over (EXP-017). The card is
    // read from the scrim on: the bands and panels are drawn under it (T085, FR-009).
    const count_v = try overlay.buildExportProgressVertices(state, .{ .frames_done = 12, .frames_total = 60, .stage = .frames });
    try expectGlyphText(&overlay, try t085FromScrim(count_v, design_tokens.dark.scrim), StudioOverlay.exportProgressCountRowRect(result_card), "12 / 60 フレーム", 13, true);
    const fin_v = try overlay.buildExportProgressVertices(state, .{ .frames_done = 60, .frames_total = 60, .stage = .finishing });
    try expectGlyphText(&overlay, try t085FromScrim(fin_v, design_tokens.dark.scrim), StudioOverlay.exportProgressHeadingRect(result_card), "仕上げ中...", 18, false);
    try std.testing.expectEqual(ExportModalPhase.exporting_progress, overlay.exportModalPhase());
    // The borrowed request stays valid while the progress frame is presented.
    try std.testing.expectEqualStrings(default_export_file_name, req.file_name);

    // Nothing behind the progress card reacts; it cannot be dismissed, and
    // the FPS popup / export modal cannot open (popupExclusivityInv).
    const tb = centerOf(overlay.uiControlRect(state, .{ .theme = .light }).?);
    for ([_][2]f32{ tb, .{ 2.0, 2.0 }, centerOf(StudioOverlay.modalCloseXRect(result_card)) }) |p| {
        const r = overlay.handlePointerDown(p[0], p[1], state);
        _ = overlay.handlePointerUp(p[0], p[1], state);
        try std.testing.expectEqual(UiAction.none, r.action);
        try std.testing.expect(r.consumed);
        try std.testing.expect(overlay.isPointerOverUi(p[0], p[1], state));
    }
    try std.testing.expectEqual(ExportModalPhase.exporting_progress, overlay.exportModalPhase());
    overlay.openExportModal(null);
    try std.testing.expect(!overlay.isExportModalOpen());
    overlay.fps_popup_open = true;
    try std.testing.expect(!overlay.fpsPopupShown(state));
    overlay.fps_popup_open = false;

    // 書き出し完了: full path, ［OK］ closes everything.
    const saved = "/home/user/renders/very/long/folder/name/that/needs/wrapping/p3_export.png";
    try overlay.finishExportCompleted(saved);
    try std.testing.expectEqual(ExportModalPhase.completed, overlay.exportModalPhase());
    try std.testing.expect(!overlay.isExportProgressPainted());
    try std.testing.expectEqualStrings(saved, overlay.export_result_text.items);
    try std.testing.expect((try overlay.buildVertices(state)).len > 0);
    const ok_p = centerOf(StudioOverlay.exportResultOkRect(result_card));
    const ok = overlay.handlePointerDown(ok_p[0], ok_p[1], state);
    _ = overlay.handlePointerUp(ok_p[0], ok_p[1], state);
    try std.testing.expectEqual(UiAction.none, ok.action);
    try std.testing.expect(ok.visual_changed);
    try std.testing.expectEqual(ExportModalPhase.closed, overlay.exportModalPhase());

    // ［閉じる］ and an outside click also dismiss 書き出し完了.
    for ([_][2]f32{ centerOf(StudioOverlay.pickerCloseRect(result_card)), .{ 2.0, 2.0 } }) |p| {
        overlay.beginExportProgress();
        try overlay.finishExportCompleted(saved);
        _ = overlay.handlePointerDown(p[0], p[1], state);
        _ = overlay.handlePointerUp(p[0], p[1], state);
        try std.testing.expectEqual(ExportModalPhase.closed, overlay.exportModalPhase());
    }

    // Failure: the reason is shown; ［閉じる］ returns to the settings modal.
    overlay.openExportModal(null);
    _ = overlay.handlePointerDown(submit_p[0], submit_p[1], state);
    _ = overlay.handlePointerUp(submit_p[0], submit_p[1], state);
    try overlay.finishExportFailed("書き出し失敗: 保存先フォルダに書き込めません");
    try std.testing.expectEqual(ExportModalPhase.failed, overlay.exportModalPhase());
    try std.testing.expect((try overlay.buildVertices(state)).len > 0);
    const close_p = centerOf(StudioOverlay.pickerCloseRect(result_card));
    _ = overlay.handlePointerDown(close_p[0], close_p[1], state);
    _ = overlay.handlePointerUp(close_p[0], close_p[1], state);
    try std.testing.expectEqual(ExportModalPhase.configuring, overlay.exportModalPhase());
    try std.testing.expect(overlay.isExportModalOpen());

    // Host-side dismiss (e.g. Escape) does nothing during progress.
    overlay.beginExportProgress();
    overlay.dismissExportResult();
    try std.testing.expectEqual(ExportModalPhase.exporting_progress, overlay.exportModalPhase());
    try overlay.finishExportFailed("中断しました");
    overlay.dismissExportResult();
    try std.testing.expectEqual(ExportModalPhase.configuring, overlay.exportModalPhase());
    overlay.closeExportModal();
    try std.testing.expectEqual(ExportModalPhase.closed, overlay.exportModalPhase());
}

/// Expects the glyph quads (mode 1) whose top-left corner lies in `box` to be
/// exactly the glyphs of `text` in order (compared by atlas UV, so the check
/// does not depend on where the text starts).
fn expectGlyphText(overlay: *StudioOverlay, verts: []const UiVertex, box: Rect, text: []const u8, px: u16, tabular: bool) !void {
    var got: [64][2]f32 = undefined;
    var n_got: usize = 0;
    var i: usize = 0;
    while (i + 6 <= verts.len) : (i += 6) {
        const v = verts[i];
        if (v.params[3] != 1.0 or !box.contains(v.pos_px[0], v.pos_px[1])) continue;
        try std.testing.expect(n_got < got.len);
        got[n_got] = v.uv;
        n_got += 1;
    }
    var n_want: usize = 0;
    var idx: usize = 0;
    while (idx < text.len) {
        const gm = try overlay.atlas.getOrRasterize(nextUtf8Codepoint(text, &idx), px, tabular);
        if (gm.size_px[0] == 0 or gm.size_px[1] == 0) continue;
        try std.testing.expect(n_want < n_got);
        try std.testing.expectEqual(gm.uv_min, got[n_want]);
        n_want += 1;
    }
    try std.testing.expectEqual(n_want, n_got);
}

/// Width of the accent fill (mode 0, `accent_primary`) inside `bar`, 0 when none.
fn progressFillWidth(verts: []const UiVertex, bar: Rect, accent: [4]f32) f32 {
    for (verts) |v| {
        if (v.params[3] != 0.0 or !colorNear(v.color, accent)) continue;
        if (!grow(bar, 1.5, 1.5).contains(v.pos_px[0], v.pos_px[1])) continue;
        return v.params[0] * 2.0;
    }
    return 0.0;
}

/// Mode 3 vertices (solid quads and oriented lines) inside `box`.
fn solidVertexCountIn(verts: []const UiVertex, box: Rect) usize {
    var n: usize = 0;
    for (verts) |v| {
        if (v.params[3] == 3.0 and box.contains(v.pos_px[0], v.pos_px[1])) n += 1;
    }
    return n;
}

test "StudioOverlay export progress card: heading, bar, count and moving mark (EXP-017)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    const state = testState(true, false, 10);
    const card = overlay.computeLayout(state).export_result_card;
    const heading = StudioOverlay.exportProgressHeadingRect(card);
    const bar = StudioOverlay.exportProgressBarRect(card);
    const count_row = StudioOverlay.exportProgressCountRowRect(card);
    const accent = design_tokens.dark.accent_primary;
    try std.testing.expectEqual(card.w - 40.0, bar.w);
    try std.testing.expectEqual(@as(f32, 6.0), bar.h);

    // frames: 「書き出し中...」, a fifth of the bar, and 「12 / 60 フレーム」.
    const view = ExportProgressView{ .frames_done = 12, .frames_total = 60, .stage = .frames, .spinner_tick = 3 };
    const base = try gpa.dupe(UiVertex, try overlay.buildExportProgressVertices(state, view));
    defer gpa.free(base);
    try std.testing.expect(hasColor(base, design_tokens.dark.scrim));
    try std.testing.expect(hasFillColor(base, card, design_tokens.dark.surface_modal));
    // The card is read from the scrim on: the bands and panels are drawn under it (T085, FR-009).
    const base_card = try t085FromScrim(base, design_tokens.dark.scrim);
    try expectGlyphText(&overlay, base_card, heading, "書き出し中...", 18, false);
    try std.testing.expectApproxEqAbs(bar.w * 0.2, progressFillWidth(base, bar, accent), 0.01);
    try expectGlyphText(&overlay, base_card, count_row, "12 / 60 フレーム", 13, true);
    // The moving mark: 8 lines left of the count.
    try std.testing.expect(solidVertexCountIn(base, count_row) >= export_spinner_lines * 6);

    // finishing: 「仕上げ中...」 with a full bar.
    var fin = view;
    fin.frames_done = 60;
    fin.stage = .finishing;
    const fin_v = try overlay.buildExportProgressVertices(state, fin);
    try expectGlyphText(&overlay, try t085FromScrim(fin_v, design_tokens.dark.scrim), heading, "仕上げ中...", 18, false);
    try std.testing.expectApproxEqAbs(bar.w, progressFillWidth(fin_v, bar, accent), 0.01);

    // The mark turns with the tick and repeats every 8 ticks.
    var later = view;
    later.spinner_tick = view.spinner_tick + 8;
    try std.testing.expectEqualSlices(UiVertex, base, try overlay.buildExportProgressVertices(state, later));
    later.spinner_tick = view.spinner_tick + 1;
    const turned = try overlay.buildExportProgressVertices(state, later);
    try std.testing.expect(turned.len == base.len and !std.mem.eql(u8, std.mem.sliceAsBytes(turned), std.mem.sliceAsBytes(base)));

    // No total yet: no crash, an empty bar.
    const empty_v = try overlay.buildExportProgressVertices(state, .{ .frames_done = 0, .frames_total = 0, .stage = .frames });
    try std.testing.expect(empty_v.len > 0);
    try std.testing.expectEqual(@as(f32, 0.0), progressFillWidth(empty_v, bar, accent));

    // Only width / height / ui_scale / display shape the scrim and the card:
    // other state and the overlay's own panels do not change them. (T085: the
    // bands and panels under the scrim follow the state (FR-009), so the
    // vertices are compared from the scrim on.)
    var other = testState(false, true, 1);
    other.toast_text = null;
    other.comparison.layout = .side_by_side;
    overlay.display_panel_open = true;
    overlay.openExportModal(.video);
    try std.testing.expectEqualSlices(UiVertex, base_card, try t085FromScrim(try overlay.buildExportProgressVertices(other, view), design_tokens.dark.scrim));
    overlay.closeExportModal();
    overlay.display_panel_open = false;

    // The theme comes from `display`.
    var light = state;
    light.display.setTheme(.light);
    const light_v = try overlay.buildExportProgressVertices(light, view);
    try std.testing.expect(hasFillColor(light_v, card, design_tokens.light.surface_modal));
    try std.testing.expect(!hasFillColor(light_v, card, design_tokens.dark.surface_modal));
}

/// Step counts past the old 10,000 frame limit for the 010 T017 tests:
/// just past it, EXP-AC13's 20,000, and the `u32` maximum and its neighbour.
const t017_large_steps = [_]u32{ 10_001, 20_000, std.math.maxInt(u32) - 1, std.math.maxInt(u32) };
/// Moving formats other than APNG (APNG refuses past `1 << 30` by FR-011),
/// with an output path whose extension matches.
const t017_formats = [_]struct { export_config.ExportFormat, []const u8 }{
    .{ .gif, "out.gif" },
    .{ .png_sequence, "out" },
    .{ .animated_svg, "out.svg" },
    .{ .mp4, "out.mp4" },
    .{ .webm, "out.webm" },
};

test "010 T017: resolveGuiExport makes one frame per step past 10,000 steps (FR-005, SC-010-1)" {
    for (t017_large_steps) |steps| {
        for (t017_formats) |f| {
            // 時系列 chosen, and not chosen yet (two or more steps default to 時系列).
            for ([_]?GuiAnimMode{ .timeseries, null }) |choice| {
                errdefer std.debug.print("steps {d} {s} choice {?}\n", .{ steps, @tagName(f[0]), choice });
                var s = ExportSettings{};
                s.setFormat(f[0]);
                s.anim_choice = choice;
                const plan = resolveGuiExport(s, steps, 800, 600);
                try std.testing.expectEqual(export_config.AnimationMode.timeseries, plan.mode);
                try std.testing.expectEqual(steps, plan.frame_count);
            }
        }
    }
}

test "010 T017: the GUI 時系列 plan past 10,000 steps passes validateConfig (FR-005, SC-010-1)" {
    for (t017_large_steps) |steps| {
        for (t017_formats) |f| {
            errdefer std.debug.print("steps {d} {s}\n", .{ steps, @tagName(f[0]) });
            var s = ExportSettings{};
            s.setFormat(f[0]);
            s.anim_choice = .timeseries;
            const plan = resolveGuiExport(s, steps, 800, 600);
            // Built as the host builds it (`vk_context.zig` exportFromStudioModal).
            const cfg = s.applyTo(.{
                .width = plan.width,
                .height = plan.height,
                .fps = 30,
                .frame_count = plan.frame_count,
                .mode = plan.mode,
            });
            try export_config.validateConfig(cfg, f[1], steps);
        }
    }
}

test "010 T017: the progress count shows frame numbers past 10,000 as they are, up to the u32 maximum (contracts 3.4)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    const state = testState(true, false, 10);
    const count_row = StudioOverlay.exportProgressCountRowRect(overlay.computeLayout(state).export_result_card);
    const max = std.math.maxInt(u32);
    const cases = [_][2]u32{ .{ 10_001, 20_000 }, .{ 12_345, 4_294_967_295 }, .{ max, max } };
    for (cases) |c| {
        errdefer std.debug.print("{d} / {d}\n", .{ c[0], c[1] });
        // The text fits the card's 64-byte buffer (`buildExportProgressVertices`).
        var want_buf: [64]u8 = undefined;
        const want = try std.fmt.bufPrint(&want_buf, "{d} / {d} フレーム", .{ c[0], c[1] });
        const verts = try overlay.buildExportProgressVertices(state, .{ .frames_done = c[0], .frames_total = c[1], .stage = .frames });
        // The card is read from the scrim on: the bands and panels drawn under
        // it (T088, FR-009) would shift the 6-vertex glyph steps of `expectGlyphText`.
        try expectGlyphText(&overlay, try t085FromScrim(verts, design_tokens.dark.scrim), count_row, want, 13, true);
    }
}

test "StudioOverlay first 書き出し中 frame: heading, empty bar and the mark, no count (EXP-007)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    const state = testState(true, false, 10);
    const card = overlay.computeLayout(state).export_result_card;
    const count_row = StudioOverlay.exportProgressCountRowRect(card);
    const bar = StudioOverlay.exportProgressBarRect(card);
    overlay.beginExportProgress();
    const verts = try overlay.buildVertices(state);
    try std.testing.expect(overlay.isExportProgressPainted());
    try expectGlyphText(&overlay, verts, StudioOverlay.exportProgressHeadingRect(card), "書き出し中...", 18, false);
    // The empty bar: the track without an accent fill.
    try std.testing.expect(hasFillColor(verts, bar, design_tokens.dark.surface_control));
    try std.testing.expectEqual(@as(f32, 0.0), progressFillWidth(verts, bar, design_tokens.dark.accent_primary));
    // The mark is there; the count row has no text (the total is not known yet).
    try std.testing.expect(solidVertexCountIn(verts, count_row) >= export_spinner_lines * 6);
    try expectGlyphText(&overlay, verts, count_row, "", 13, true);
}

test "StudioOverlay buildExportHudVertices draws each HUD element only when enabled" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();
    const state = testState(true, false, 10);

    const full = (try overlay.buildHudOnlyVertices(state)).len;
    const all_on = (try overlay.buildExportHudVertices(state, .{})).len;
    const none = (try overlay.buildExportHudVertices(state, .{ .colorbar = false, .gizmo = false, .info = false })).len;
    const only_bar = (try overlay.buildExportHudVertices(state, .{ .colorbar = true, .gizmo = false, .info = false })).len;
    const only_gizmo = (try overlay.buildExportHudVertices(state, .{ .colorbar = false, .gizmo = true, .info = false })).len;
    const only_info = (try overlay.buildExportHudVertices(state, .{ .colorbar = false, .gizmo = false, .info = true })).len;

    try std.testing.expect(full > 0);
    try std.testing.expectEqual(full, all_on);
    try std.testing.expectEqual(@as(usize, 0), none);
    try std.testing.expect(only_bar > 0 and only_gizmo > 0 and only_info > 0);
    try std.testing.expectEqual(all_on, only_bar + only_gizmo + only_info);

    // Without a dataset the colorbar flag draws nothing.
    const empty = testState(false, false, 0);
    try std.testing.expectEqual(@as(usize, 0), (try overlay.buildExportHudVertices(empty, .{ .colorbar = true, .gizmo = false, .info = false })).len);
}

test "StudioOverlay layer row shows every color mode, tint and opacity choice and sets the pressed value (UI-024)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    // Layer 1 has an opacity that is not one of the choices (CLI `--layer-opacity 1:0.85`).
    // T069: the choices are the active layer's details, so layer 1 is the active one.
    const rows = [_]LayerRowView{
        .{ .id = 7, .name = "model_a.vtu", .visible = true, .representation = .auto, .step_count = 1, .active = false },
        .{ .id = 42, .name = "model_b.vtu", .visible = true, .representation = .auto, .step_count = 1, .active = true, .opacity = 0.85, .tint_rgb = layer_manager.studio_tint_palette[1] },
    };
    var state = testState(true, false, 1);
    state.layers = &rows;
    const geo = overlay.leftGeo(state).?;
    const body = geo.bodies[1].?;

    // Every choice fits inside the section column and no two choices overlap.
    const nt = layer_manager.studio_tint_palette.len;
    const no = layer_opacity_choices.len;
    var ids: [2 + nt + no + 2]WidgetId = undefined;
    var n: usize = 0;
    for (0..2) |k| {
        ids[n] = WidgetId.at(.layer_color_mode, 1 * 2 + k);
        n += 1;
    }
    for (0..nt) |k| {
        ids[n] = WidgetId.at(.layer_tint_swatch, 1 * nt + k);
        n += 1;
    }
    for (0..no) |k| {
        ids[n] = WidgetId.at(.layer_opacity, 1 * no + k);
        n += 1;
    }
    for (0..2) |k| {
        ids[n] = WidgetId.at(.layer_offset_nudge, 1 * 2 + k);
        n += 1;
    }
    var rects: [ids.len]Rect = undefined;
    for (ids, 0..) |id, i| rects[i] = StudioOverlay.leftPartRect(geo, state, id).?;
    for (rects, 0..) |a, i| {
        try std.testing.expect(a.x >= body.x and a.x + a.w <= body.x + body.w and a.y >= body.y and a.y + a.h <= body.y + body.h);
        for (rects[i + 1 ..]) |b| try std.testing.expect(!rectsIntersect(a, b));
    }
    // The other layer's row has no choices (only the active one's details).
    try std.testing.expect(StudioOverlay.leftPartRect(geo, state, WidgetId.at(.layer_opacity, 0)) == null);
    // The current value, which is none of the choices, is shown next to 「不透明度」.
    const v = try overlay.buildVertices(state);
    try std.testing.expect(try t061TextIn(&overlay, v, StudioOverlay.layerDetailHeadRect(body, state, 3), "（今 85%）", 11, false));

    // Each press sets that value; the same press again gives the same value (no cycling).
    for (0..2) |_| {
        const cm = try t069PressLeft(&overlay, state, WidgetId.at(.layer_color_mode, 1 * 2 + 1));
        try std.testing.expectEqual(@as(u32, 42), cm.layer_set_color_mode.id);
        try std.testing.expectEqual(layer_manager.LayerColorMode.solid_tint, cm.layer_set_color_mode.mode);
        const tint = try t069PressLeft(&overlay, state, WidgetId.at(.layer_tint_swatch, 1 * nt + 2));
        try std.testing.expectEqual(@as(u32, 42), tint.layer_set_tint.id);
        try std.testing.expectEqual(@as(u8, 2), tint.layer_set_tint.palette_index);
        const op = try t069PressLeft(&overlay, state, WidgetId.at(.layer_opacity, 1 * no + 2));
        try std.testing.expectEqual(@as(u32, 42), op.layer_set_opacity.id);
        try std.testing.expectEqual(@as(f32, 0.45), op.layer_set_opacity.opacity);
    }
    const scalar = try t069PressLeft(&overlay, state, WidgetId.at(.layer_color_mode, 1 * 2 + 0));
    try std.testing.expectEqual(layer_manager.LayerColorMode.scalar_colormap, scalar.layer_set_color_mode.mode);

    // Selection follows the value: 0.85 matches no choice, 0.45 matches 45%.
    try std.testing.expectEqual(@as(?usize, null), layerOpacityChoiceIndex(0.85));
    try std.testing.expectEqual(@as(?usize, 2), layerOpacityChoiceIndex(0.45));
    try std.testing.expectEqual(@as(?usize, 1), layerTintChoiceIndex(layer_manager.studio_tint_palette[1]));
    try std.testing.expectEqual(@as(?usize, null), layerTintChoiceIndex(.{ 0.5, 0.5, 0.5 }));
    try std.testing.expect((try overlay.buildVertices(state)).len > 0);
}

test "export modal shows the H.264 / H.265 warning and the completion modal names the ffmpeg (EXP-015, EXP-016)" {
    var s = ExportSettings{};
    try std.testing.expectEqual(@as(?[]const u8, null), exportCodecWarning(s)); // PNG
    s.setFormat(.mp4);
    try std.testing.expectEqual(export_config.VideoCodec.av1, s.video_codec); // 007 default
    try std.testing.expectEqual(@as(?[]const u8, null), exportCodecWarning(s));
    try std.testing.expect(s.setCodec(.h264));
    try std.testing.expectEqualStrings("H.264・H.265 は同梱の ffmpeg に含まれていません。指定した ffmpeg か、PATH にある ffmpeg を使います。", exportCodecWarning(s).?);
    try std.testing.expect(s.setCodec(.h265));
    try std.testing.expect(exportCodecWarning(s) != null);
    try std.testing.expect(s.setCodec(.vp9));
    try std.testing.expectEqual(@as(?[]const u8, null), exportCodecWarning(s));

    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();
    const state = testState(true, false, 10);

    // The warning row is drawn inside the card, between the settings and the HUD row.
    overlay.openExportModal(null);
    overlay.export_settings.setFormat(.mp4);
    _ = overlay.export_settings.setCodec(.h264);
    const layout = overlay.computeLayout(state);
    const wr = StudioOverlay.exportWarningRect(layout.export_card);
    // The warning sits right under the codec row and above the CRF row (`EXP-016`).
    const card = layout.export_card;
    try std.testing.expect(wr.y >= StudioOverlay.exportSectionCtrlRect(card, 0).y + 30.0);
    try std.testing.expect(wr.y + wr.h <= StudioOverlay.exportSectionCtrlRect(StudioOverlay.exportSectionCard(card, .mp4, 1), 1).y);
    try std.testing.expect((try overlay.buildVertices(state)).len > 0);

    overlay.beginExportProgress();
    try overlay.finishExportCompletedWithReason("/tmp/out.mp4", .none);
    try overlay.setExportResultFfmpeg(.{ .path = "/opt/p3/ffmpeg", .source = .bundled });
    try std.testing.expectEqualStrings("ffmpeg: 同梱（/opt/p3/ffmpeg）", overlay.exportResultFfmpegText());
    try std.testing.expect((try overlay.buildVertices(state)).len > 0);
    // A non-video result clears the line.
    try overlay.finishExportCompletedWithReason("/tmp/out.png", .none);
    try std.testing.expectEqualStrings("", overlay.exportResultFfmpegText());
    overlay.dismissExportResult();
}

test "StudioOverlay layer panel: rows emit id-based actions" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    const rows = [_]LayerRowView{
        .{ .id = 7, .name = "static_mesh.vtu", .visible = true, .representation = .auto, .step_count = 1, .active = true },
        .{ .id = 42, .name = "flow_series_with_a_very_long_name_0000.vtu", .visible = false, .representation = .points, .step_count = 120, .active = false },
    };
    var state = testState(true, false, 120);
    state.layers = &rows;
    const layout = overlay.computeLayout(state);

    // T068: the 「レイヤー (N)」 section is shown with no press (［レイヤー (N)］ is gone).
    try std.testing.expect((try overlay.buildVertices(state)).len > 0);

    // T069: the rows are in the left panel's 「レイヤー」 section, clear of the
    // toolbar and the timeline.
    const geo = overlay.leftGeo(state).?;
    try std.testing.expect(!rectsIntersect(geo.viewport, layout.toolbar));
    try std.testing.expect(!rectsIntersect(geo.panel, layout.timeline_bar));

    const ids = [_]WidgetId{
        WidgetId.at(.layer_eye, 1),
        WidgetId.at(.layer_row, 1),
        WidgetId.at(.layer_repr, 0 * representation_modes.len + 2),
        WidgetId.at(.layer_remove, 1),
        .{ .kind = .layer_add_files },
        .{ .kind = .layer_add_folder },
    };
    var acts: [ids.len]UiAction = undefined;
    for (ids, 0..) |id, i| {
        const r = overlay.revealLeftPart(state, id).?;
        const p = if (id.kind == .layer_row) blk: {
            const eye = StudioOverlay.layerEyeRect(r);
            break :blk [2]f32{ eye.x + eye.w + 24.0, eye.y + eye.h * 0.5 };
        } else centerOf(r);
        const res = overlay.handlePointerDown(p[0], p[1], state);
        _ = overlay.handlePointerUp(p[0], p[1], state);
        try std.testing.expect(res.consumed);
        acts[i] = res.action;
    }
    try std.testing.expectEqual(@as(u32, 42), acts[0].layer_toggle_visible);
    try std.testing.expectEqual(@as(u32, 42), acts[1].layer_set_active);
    try std.testing.expectEqual(@as(u32, 7), acts[2].layer_set_representation.id);
    try std.testing.expectEqual(playback_controller.RepresentationMode.wireframe, acts[2].layer_set_representation.mode);
    try std.testing.expectEqual(@as(u32, 42), acts[3].layer_remove);
    try std.testing.expectEqual(UiAction.layer_add_files, acts[4]);
    try std.testing.expectEqual(UiAction.layer_add_folder, acts[5]);

    // A modal on top: the panel underneath gets no clicks (outside = close the modal).
    overlay.openExportModal(null);
    const eye_p = centerOf(overlay.revealLeftPart(state, WidgetId.at(.layer_eye, 0)).?);
    try std.testing.expect(!layout.export_card.contains(eye_p[0], eye_p[1]));
    const blocked = overlay.handlePointerDown(eye_p[0], eye_p[1], state);
    _ = overlay.handlePointerUp(eye_p[0], eye_p[1], state);
    try std.testing.expectEqual(UiAction.none, blocked.action);
    try std.testing.expect(!overlay.isExportModalOpen());
    overlay.beginExportProgress();
    const during = overlay.handlePointerDown(eye_p[0], eye_p[1], state);
    _ = overlay.handlePointerUp(eye_p[0], eye_p[1], state);
    try std.testing.expectEqual(UiAction.none, during.action);
    try overlay.finishExportCompleted("/tmp/out.png");
    overlay.dismissExportResult();

    // Removed layers: stale row positions resolve to no action.
    var shrunk = state;
    shrunk.layers = rows[0..1];
    try std.testing.expectEqual(@as(?u32, null), layerIdAt(shrunk, 1));
    try std.testing.expectEqual(@as(?u32, 7), layerIdAt(shrunk, 0));

    // Empty layer list still draws the section with the add buttons.
    var none_state = testState(true, false, 0);
    none_state.layers = &.{};
    try std.testing.expect((try overlay.buildVertices(none_state)).len > 0);
    try std.testing.expectEqual(UiAction.layer_add_files, try t069PressLeft(&overlay, none_state, .{ .kind = .layer_add_files }));
}

test "StudioOverlay side-by-side pane badge moves clear of open cards" {
    const pane = Rect{ .x = 0.0, .y = 0.0, .w = 640.0, .h = 720.0 };
    const badge = Rect{ .x = 12.0, .y = 68.0, .w = 220.0, .h = 26.0 };

    // Nothing in the way: the badge stays at the pane's top-left.
    try std.testing.expectEqual(badge, StudioOverlay.placePaneBadge(badge, pane, &.{}));

    // A left panel covering the badge pushes it to the panel's right edge.
    const panel = Rect{ .x = 16.0, .y = 74.0, .w = 348.0, .h = 326.0 };
    const moved = StudioOverlay.placePaneBadge(badge, pane, &.{panel});
    try std.testing.expectEqual(@as(f32, 376.0), moved.x);
    try std.testing.expectEqual(badge.y, moved.y);
    try std.testing.expect(!StudioOverlay.rectsOverlap(moved, panel));

    // No room to the right inside the pane: the badge goes below the panel.
    const narrow = Rect{ .x = 0.0, .y = 0.0, .w = 420.0, .h = 720.0 };
    const below = StudioOverlay.placePaneBadge(badge, narrow, &.{panel});
    try std.testing.expectEqual(badge.x, below.x);
    try std.testing.expectEqual(@as(f32, 410.0), below.y);
    try std.testing.expect(!StudioOverlay.rectsOverlap(below, panel));
}

// ---------------------------------------------------------------------------
// SC-008-5 baseline: UI scale 1.0 vertices of feature 008's representative screens
// ---------------------------------------------------------------------------
//
// Each constant is the Wyhash of `buildVertices` for one screen, taken at UI
// scale 1.0 before any 008 change (commit `2d45750` + the uncommitted 006 / 007
// changes). Do not rewrite these constants during 008: a mismatch means the
// 1.0 output changed (SC-008-5).
//
// The one exception is `sc0085_hash_exporting`: FR-001 adds the progress bar,
// the frame count and the moving mark to the 「書き出し中...」 card, so T016
// re-takes that single value once and records the reason here.
//
// T016 re-take: the first 「書き出し中...」 frame now draws the heading, an
// empty progress bar and the moving mark (no count row, and no longer the
// 「完了するまでお待ちください」 line) — FR-001 / `contracts/export-progress.md`
// 4. Value before T016: 0xd97555ac77f213a1. The other eight values were checked
// unchanged by the same run.
//
// Feature 009 (T001): values before any 009 change, checked passing on the
// working tree before 009 (the same values as the constants below):
//   welcome              0x24834a9fd7827d54
//   main_variables       0x9eafc5376a07efa0
//   display_fps_banner   0x8abf936bb00a1b54
//   layers_side_by_side  0x25b84617ef80bd48
//   export_modal         0x22f7efd780661264
//   picker               0xedcf1a8c773ce2f1
//   exporting            0xef03ec62b6748839
//   completed            0xe3178f4075937e2b
//   failed               0x27b432cdd5e8bc39
// Do not rewrite these constants during 009, except `sc0085_hash_export_modal`
// (009 lays the modal out as label | control and adds the motion and size
// rows). T021 re-takes that single value once and records it here.
//
// T021 re-take: the export settings modal now has every row as label |
// control (84 px label column) and adds the 「動き」 row and the two 「大きさ」
// rows — `contracts/export-modal.md` 1-3, checked against the WSLg view of
// T020 and the layout tests of T008. Value before T021: 0x22f7efd780661264.
// The other eight values were checked unchanged by the same run.
//
// Feature 011 (T095) re-take: 011 redraws the whole window (menu bar, tool
// bar, side panels, status bar and the scene area between them), so all ten
// values change. T094 checked the ten screens in the WSLg window (and the
// banner screen as an off-screen PNG) — SC-011-3 / plan 8 「試験への影響」.
// The export modal's contents (choices, defaults, memory) are kept by the
// T005 checks (`sc011_3_modal_*`), not by these values. Values before T095:
//   welcome              0x24834a9fd7827d54
//   main_variables       0x9eafc5376a07efa0
//   display_fps_banner   0x8abf936bb00a1b54
//   layers_side_by_side  0x25b84617ef80bd48
//   export_modal         0x9d9e0c6b811dc524
//   picker               0xedcf1a8c773ce2f1
//   exporting            0xef03ec62b6748839
//   completed            0xe3178f4075937e2b
//   failed               0x27b432cdd5e8bc39
//   completed_warning    0xc499ceb58014c77f
//
// Every screen is built by the first `buildVertices` of a fresh overlay (atlas
// 1024): glyph UVs depend on the order glyphs enter the atlas. Paths, picker
// rows and shortcuts are fixed so the values do not depend on the working
// folder, HOME, USER or the file system.

const sc0085_hash_welcome: u64 = 0x182a2e1d99a3c67b;
const sc0085_hash_main_variables: u64 = 0xf138f1de27f89764;
const sc0085_hash_display_fps_banner: u64 = 0x353d9d260b3d0cb6;
const sc0085_hash_layers_side_by_side: u64 = 0xe6493daa8701b53b;
const sc0085_hash_export_modal: u64 = 0x84b92ced042d79d7;
const sc0085_hash_picker: u64 = 0xef30c09f4ae23b88;
const sc0085_hash_exporting: u64 = 0xec2226fc8ffffb79;
const sc0085_hash_completed: u64 = 0xddc6a8e810e903e8;
const sc0085_hash_failed: u64 = 0xc4ddd2598d9bc1f3;
/// 009 (T033 / T038): the completion modal with the vector SVG warning, a new
/// screen (not one of the nine above). Taken by T038.
const sc0085_hash_completed_warning: u64 = 0x2ac878936e0264e3;

/// Folds the vertices field by field (no padding bytes) into a Wyhash.
fn sc0085VertexHash(verts: []const UiVertex) u64 {
    var h = std.hash.Wyhash.init(0);
    const len: u64 = verts.len;
    h.update(std.mem.asBytes(&len));
    for (verts) |*v| {
        h.update(std.mem.asBytes(&v.pos_px));
        h.update(std.mem.asBytes(&v.uv));
        h.update(std.mem.asBytes(&v.color));
        h.update(std.mem.asBytes(&v.params));
    }
    return h.final();
}

fn sc0085ReplaceText(gpa: std.mem.Allocator, list: *std.ArrayList(u8), text: []const u8) !void {
    list.clearRetainingCapacity();
    try list.appendSlice(gpa, text);
}

/// Fresh overlay (atlas 1024) with fixed folders and picker shortcuts.
fn sc0085Overlay(gpa: std.mem.Allocator, font: []const u8) !StudioOverlay {
    var overlay = try StudioOverlay.init(std.testing.io, gpa, font, 1024);
    errdefer overlay.deinit();
    try sc0085ReplaceText(gpa, &overlay.work_dir, "/data/results");
    try sc0085ReplaceText(gpa, &overlay.current_dir, "/data/results");
    try sc0085ReplaceText(gpa, &overlay.home_dir, "/home/user");
    try sc0085ReplaceText(gpa, &overlay.export_dir, "/data/exports");

    const defs = [_]struct { label: []const u8, path: []const u8 }{
        .{ .label = paths.label_home, .path = "/home/user" },
        .{ .label = paths.label_downloads, .path = "/home/user/Downloads" },
        .{ .label = paths.label_cwd, .path = "/data/results" },
    };
    const items = try gpa.alloc(paths.ShortcutDir, defs.len);
    var filled: usize = 0;
    errdefer {
        for (items[0..filled]) |item| gpa.free(item.abs_path);
        gpa.free(items);
    }
    for (defs, 0..) |d, i| {
        items[i] = .{ .label_jp = d.label, .abs_path = try gpa.dupe(u8, d.path) };
        filled += 1;
    }
    overlay.shortcuts = .{ .items = items };
    return overlay;
}

fn sc0085Check(verts: []const UiVertex, want: u64) !void {
    try std.testing.expectEqual(want, sc0085VertexHash(verts));
}

test "SC-008-5 baseline: UI scale 1.0 vertices of the representative screens are unchanged" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    // ようこそ: no dataset.
    {
        var overlay = try sc0085Overlay(gpa, mf.data);
        defer overlay.deinit();
        try sc0085Check(try overlay.buildVertices(testState(false, false, 1)), sc0085_hash_welcome);
    }

    // メイン＋変数: dataset, slice, timeline, toast, and the variable card.
    {
        var overlay = try sc0085Overlay(gpa, mf.data);
        defer overlay.deinit();
        const scalars = [_]ScalarChoice{
            .{ .domain = .point, .name = "temperature" },
            .{ .domain = .cell, .name = "pressure" },
        };
        const axes = [_]TimeAxisChoice{
            .{ .kind = .pvd_timestep, .name = "timestep" },
            .{ .kind = .sequence_index, .name = "sequence_index" },
        };
        var state = testState(true, true, 10);
        state.scalar_choices = &scalars;
        state.active_scalar_idx = 1;
        state.time_axis_choices = &axes;
        state.time_sources_scanned = true;
        overlay.variables_panel_open = true;
        try sc0085Check(try overlay.buildVertices(state), sc0085_hash_main_variables);
    }

    // 表示設定＋FPS＋バナー: Display Settings card, FPS popup, completion banner.
    {
        var overlay = try sc0085Overlay(gpa, mf.data);
        defer overlay.deinit();
        const state = testState(true, false, 10);
        overlay.display_panel_open = true;
        overlay.fps_popup_open = true;
        try overlay.showExportBanner("/data/exports/p3_export_frames", .ffmpeg_not_found);
        try std.testing.expect(overlay.fpsPopupShown(state));
        try sc0085Check(try overlay.buildVertices(state), sc0085_hash_display_fps_banner);
    }

    // レイヤー＋並べて比較: two layers, layer panel, side-by-side comparison.
    {
        var overlay = try sc0085Overlay(gpa, mf.data);
        defer overlay.deinit();
        const rows = [_]LayerRowView{
            .{ .id = 1, .name = "a.vtu", .visible = true, .representation = .auto, .step_count = 10, .active = true, .stats = .{ .local_step = 2, .step_count = 10, .step_time = 0.2 } },
            .{ .id = 2, .name = "b.vtu", .visible = true, .representation = .surface, .step_count = 4, .active = false, .opacity = 0.5, .color_mode = .solid_tint, .tint_rgb = layer_manager.studio_tint_palette[1], .stats = .{ .local_step = 3, .step_count = 4, .step_time = 1.5 } },
        };
        var state = testState(true, false, 10);
        state.layers = &rows;
        state.layer_count = 2;
        state.comparison.layout = .side_by_side;
        state.comparison.show_compare_hud = true;
        overlay.layer_panel_open = true;
        try sc0085Check(try overlay.buildVertices(state), sc0085_hash_layers_side_by_side);
    }

    // 書き出しモーダル: video (MP4, default AV1), so no H.264 / H.265 note.
    {
        var overlay = try sc0085Overlay(gpa, mf.data);
        defer overlay.deinit();
        overlay.openExportModal(.video);
        try std.testing.expectEqual(export_config.ExportFormat.mp4, overlay.export_settings.format);
        try std.testing.expect(exportCodecWarning(overlay.export_settings) == null);
        try sc0085Check(try overlay.buildVertices(testState(true, false, 10)), sc0085_hash_export_modal);
    }

    // ピッカー: open-file mode with fixed rows (folders first, then files).
    {
        var overlay = try sc0085Overlay(gpa, mf.data);
        defer overlay.deinit();
        overlay.openFilePicker();
        try sc0085ReplaceText(gpa, &overlay.current_dir, "/data/results");
        overlay.clearEntries();
        const Spec = struct { name: []const u8, is_dir: bool, size: u64, badge: PickerKindBadge };
        const specs = [_]Spec{
            .{ .name = "run_02", .is_dir = true, .size = 0, .badge = .dir },
            .{ .name = "run_01", .is_dir = true, .size = 0, .badge = .dir },
            .{ .name = "flow.pvd", .is_dir = false, .size = 2048, .badge = .xml_vtk },
            .{ .name = "mesh_10.vtu", .is_dir = false, .size = 3 * 1024 * 1024, .badge = .xml_vtk },
            .{ .name = "mesh_2.vtk", .is_dir = false, .size = 1536, .badge = .vtk },
            .{ .name = "results.tar.gz", .is_dir = false, .size = 512, .badge = .archive },
            .{ .name = "probe.csv", .is_dir = false, .size = 900, .badge = .csv },
        };
        for (specs, 0..) |s, i| {
            const name = try gpa.dupe(u8, s.name);
            errdefer gpa.free(name);
            try overlay.entries.append(gpa, .{
                .name = name,
                .is_dir = s.is_dir,
                .mtime_ns = @intCast(1_000 - i),
                .size_bytes = s.size,
                .kind_badge = s.badge,
            });
        }
        try sc0085Check(try overlay.buildVertices(testState(false, false, 1)), sc0085_hash_picker);
    }

    // 書き出し中: the first build after `beginExportProgress` (T016 re-takes this one).
    {
        var overlay = try sc0085Overlay(gpa, mf.data);
        defer overlay.deinit();
        overlay.beginExportProgress();
        try sc0085Check(try overlay.buildVertices(testState(true, false, 10)), sc0085_hash_exporting);
        try std.testing.expect(overlay.isExportProgressPainted());
    }

    // 書き出し完了: saved video path and the ffmpeg line.
    {
        var overlay = try sc0085Overlay(gpa, mf.data);
        defer overlay.deinit();
        overlay.beginExportProgress();
        try overlay.finishExportCompleted("/data/exports/p3_export.mp4");
        try overlay.setExportResultFfmpeg(.{ .path = "/opt/p3/ffmpeg", .source = .bundled });
        try sc0085Check(try overlay.buildVertices(testState(true, false, 10)), sc0085_hash_completed);
    }

    // 書き出し失敗: the reason text.
    {
        var overlay = try sc0085Overlay(gpa, mf.data);
        defer overlay.deinit();
        overlay.beginExportProgress();
        try overlay.finishExportFailed("書き出し失敗: 保存先フォルダに書き込めません");
        try sc0085Check(try overlay.buildVertices(testState(true, false, 10)), sc0085_hash_failed);
    }
}

// ---------------------------------------------------------------------------
// UI scale (UI-025, SC-008-4, FR-008..FR-011)
// ---------------------------------------------------------------------------

const ui_scale_test_scales = [_]f32{ 1.25, 1.5, 2.0 };

fn scaleRect(r: Rect, s: f32) Rect {
    return .{ .x = r.x * s, .y = r.y * s, .w = r.w * s, .h = r.h * s };
}

/// `base` drawn at UI scale `s` on a physical window of `base` size times `s`.
fn scaledState(base: UiSnapshotState, s: f32) UiSnapshotState {
    var st = base;
    st.ui_scale = s;
    st.width = @intFromFloat(@round(@as(f32, @floatFromInt(base.width)) * s));
    st.height = @intFromFloat(@round(@as(f32, @floatFromInt(base.height)) * s));
    return st;
}

fn samePos(a: UiVertex, b: UiVertex) bool {
    return a.pos_px[0] == b.pos_px[0] and a.pos_px[1] == b.pos_px[1];
}

/// Physical bounds of the axis-aligned quad starting at `verts[i]` (the
/// `emitQuad` order tl, tr, br, tl, br, bl), or `null` when it is not one.
/// Callers scan every offset: icons append loose triangles.
fn quadAt(verts: []const UiVertex, i: usize) ?Rect {
    if (i + 6 > verts.len) return null;
    const q = verts[i..][0..6];
    if (!samePos(q[0], q[3]) or !samePos(q[2], q[4])) return null;
    if (q[1].pos_px[1] != q[0].pos_px[1] or q[1].pos_px[0] != q[2].pos_px[0]) return null;
    if (q[5].pos_px[0] != q[0].pos_px[0] or q[5].pos_px[1] != q[2].pos_px[1]) return null;
    for (q[1..]) |v| {
        if (v.params[3] != q[0].params[3]) return null;
    }
    return .{ .x = q[0].pos_px[0], .y = q[0].pos_px[1], .w = q[2].pos_px[0] - q[0].pos_px[0], .h = q[2].pos_px[1] - q[0].pos_px[1] };
}

/// A fill (mode 0) or hairline ring (mode 5) quad drawn at `want` within `tol` on every edge.
fn drawnRectNear(verts: []const UiVertex, want: Rect, tol: f32) ?Rect {
    var i: usize = 0;
    while (i + 6 <= verts.len) : (i += 1) {
        const m = verts[i].params[3];
        if (m != 0.0 and m != mode_hairline) continue;
        const r = quadAt(verts, i) orelse continue;
        if (@abs(r.x - want.x) <= tol and @abs(r.y - want.y) <= tol and
            @abs(r.x + r.w - (want.x + want.w)) <= tol and @abs(r.y + r.h - (want.y + want.h)) <= tol) return r;
    }
    return null;
}

fn expectDrawnScaled(verts: []const UiVertex, logical_1x: Rect, s: f32) !Rect {
    const want = scaleRect(logical_1x, s);
    return drawnRectNear(verts, want, 1.0) orelse {
        std.debug.print("no part drawn near {any} at scale {d}\n", .{ want, s });
        return error.TestUnexpectedResult;
    };
}

test "UI scale: parts are drawn at the 1.0 rects times the scale within 1 physical px (SC-008-4)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    const rows = [_]LayerRowView{
        .{ .id = 1, .name = "a.vtu", .visible = true, .representation = .auto, .step_count = 10, .active = true },
        .{ .id = 2, .name = "b.vtu", .visible = true, .representation = .auto, .step_count = 4, .active = false },
    };
    var base = testState(true, true, 10);
    base.layers = &rows;
    base.layer_count = 2;
    const l1 = StudioOverlay.layoutFor(.{}, base);

    for ([_]f32{ 1.0, 1.25, 1.5, 2.0 }) |s| {
        var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
        defer overlay.deinit();
        try overlay.setShortcutInputs(.{});
        const st = scaledState(base, s);

        // Main screen with the Display Settings card.
        overlay.display_panel_open = true;
        var v = try overlay.buildVertices(st);
        _ = try expectDrawnScaled(v, l1.toolbar, s);
        for (toolbar_test_order) |b| _ = try expectDrawnScaled(v, overlay.uiControlRect(base, b.control).?, s);
        // T070: the right panel's controls instead of the slice and right HUD cards.
        const rgeo1 = overlay.rightGeo(base).?;
        _ = try expectDrawnScaled(v, StudioOverlay.rightReprRect(rgeo1, 0), s);
        _ = try expectDrawnScaled(v, StudioOverlay.rightSliceAxisRect(rgeo1, 0), s);
        _ = try expectDrawnScaled(v, l1.timeline_bar, s);
        _ = try expectDrawnScaled(v, l1.display_section, s);
        const ps = StudioOverlay.displayPointSliderRect(l1.display_section);
        _ = try expectDrawnScaled(v, .{ .x = ps.x, .y = ps.y + (ps.h - 6.0) * 0.5, .w = ps.w, .h = 6.0 }, s);
        overlay.display_panel_open = false;

        // Left panel (T069): a layer row.
        v = try overlay.buildVertices(st);
        const geo1 = overlay.leftGeo(base).?;
        _ = try expectDrawnScaled(v, StudioOverlay.leftPartRect(geo1, base, WidgetId.at(.layer_row, 0)).?, s);

        // Export modal.
        overlay.openExportModal(.video);
        v = try overlay.buildVertices(st);
        _ = try expectDrawnScaled(v, l1.export_card, s);
        _ = try expectDrawnScaled(v, StudioOverlay.exportSubmitRect(l1.export_card), s);
        overlay.closeExportModal();

        // Picker.
        overlay.openFilePicker();
        v = try overlay.buildVertices(st);
        const items = overlay.shortcutItems();
        _ = try expectDrawnScaled(v, l1.picker_card, s);
        _ = try expectDrawnScaled(v, StudioOverlay.pickerSearchRect(l1.picker_card, items), s);
        _ = try expectDrawnScaled(v, StudioOverlay.pickerPathRect(l1.picker_card, items), s);
        overlay.closeFilePicker();

        // Export progress card.
        v = try overlay.buildExportProgressVertices(st, .{ .frames_done = 12, .frames_total = 60, .stage = .frames });
        _ = try expectDrawnScaled(v, l1.export_result_card, s);
        _ = try expectDrawnScaled(v, StudioOverlay.exportProgressBarRect(l1.export_result_card), s);
    }
}

test "UI scale: thin rects (separators, carets) are whole physical pixels" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    for (ui_scale_test_scales) |s| {
        var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
        defer overlay.deinit();
        try overlay.setShortcutInputs(.{});
        const st = scaledState(testState(true, false, 10), s);
        const toolbar = scaleRect(overlay.computeLayout(testState(true, false, 10)).toolbar, s);
        const hair_w = @max(1.0, @round(s));

        // Toolbar group separators (2: T068 made three groups).
        var v = try overlay.buildVertices(st);
        var seps: usize = 0;
        var i: usize = 0;
        while (i + 6 <= v.len) : (i += 1) {
            if (v[i].params[3] != 3.0 or !colorNear(v[i].color, design_tokens.dark.border_hairline)) continue;
            const r = quadAt(v, i) orelse continue;
            // The head above the toolbar's bottom edge: the left panel's border
            // starts on that edge (T069).
            if (!toolbar.contains(r.x, r.y) or r.y >= toolbar.y + toolbar.h) continue;
            seps += 1;
            try std.testing.expectEqual(hair_w, r.w);
            try std.testing.expectEqual(@round(r.x), r.x);
            try std.testing.expectEqual(@round(r.y), r.y);
        }
        try std.testing.expectEqual(@as(usize, 2), seps);

        // Carets of the picker search field and the export file-name field.
        const caret_w = @max(1.0, @round(1.5 * s));
        overlay.openFilePicker();
        overlay.setPickerSearchQuery("ab");
        overlay.picker_text_focus = .search;
        v = try overlay.buildVertices(st);
        try expectCaret(v, caret_w);
        overlay.closeFilePicker();

        overlay.openExportModal(.still);
        overlay.export_text_focus = .name;
        v = try overlay.buildVertices(st);
        try expectCaret(v, caret_w);
    }
}

/// Exactly one accent solid quad (the caret) of width `w` at whole pixels.
fn expectCaret(v: []const UiVertex, w: f32) !void {
    var carets: usize = 0;
    var i: usize = 0;
    while (i + 6 <= v.len) : (i += 1) {
        if (v[i].params[3] != 3.0 or !colorNear(v[i].color, design_tokens.dark.accent_primary)) continue;
        const r = quadAt(v, i) orelse continue;
        carets += 1;
        try std.testing.expectEqual(w, r.w);
        try std.testing.expectEqual(@round(r.x), r.x);
        try std.testing.expectEqual(@round(r.y), r.y);
    }
    try std.testing.expectEqual(@as(usize, 1), carets);
}

test "UI scale: side-by-side divider sits on the physical pane split of the 3D view area (1279px at 2.0)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    const rows = [_]LayerRowView{
        .{ .id = 1, .name = "a.vtu", .visible = true, .representation = .auto, .step_count = 10, .active = true },
        .{ .id = 2, .name = "b.vtu", .visible = true, .representation = .auto, .step_count = 4, .active = false },
    };
    var st = testState(true, false, 10);
    st.layers = &rows;
    st.layer_count = 2;
    st.comparison.layout = .side_by_side;
    st.width = 1279;
    st.height = 720;
    st.ui_scale = 2.0;
    // T071: the panes split the 3D view area in physical px, as the host
    // does (`sceneRectPx`, FR-001, Q7 A); the divider sits on that split,
    // whole physical px, `hairlinePx` wide (the intent of the test before T071).
    const scene_px = shell_layout.sceneRectPx(overlay.shellLayout(st), 2.0);
    const grid = layer_manager.computeComparisonPanes(@floatFromInt(scene_px.w), @floatFromInt(scene_px.h), 2);
    const want_x = @as(f32, @floatFromInt(scene_px.x)) + grid.panes[1].rect.x;
    try std.testing.expectEqual(@round(want_x), want_x);

    const v = try overlay.buildVertices(st);
    var found = false;
    var i: usize = 0;
    while (i + 6 <= v.len) : (i += 1) {
        if (!colorNear(v[i].color, design_tokens.dark.border_strong)) continue;
        const r = quadAt(v, i) orelse continue;
        if (r.h < @as(f32, @floatFromInt(scene_px.h)) - 0.5) continue;
        try std.testing.expectEqual(want_x, r.x);
        try std.testing.expectEqual(@as(f32, @floatFromInt(scene_px.y)), r.y);
        try std.testing.expectEqual(@as(f32, 2.0), r.w);
        found = true;
    }
    try std.testing.expect(found);
}

test "UI scale: a small physical window lays out like the same logical size at 1.0" {
    var small = testState(true, true, 10);
    small.width = 400;
    small.height = 300;
    const at_2x = scaledState(small, 2.0);
    // The shell keeps the physical size; every logical rect is the same.
    const want = StudioOverlay.layoutFor(.{}, small);
    var got = StudioOverlay.layoutFor(.{}, at_2x);
    try std.testing.expectEqual(@as(u32, 800), got.shell.width_px);
    got.shell.width_px = want.shell.width_px;
    got.shell.height_px = want.shell.height_px;
    try std.testing.expectEqualDeep(want, got);
}

test "UI scale: toolbar labels measured at the scaled size fit their buttons" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    for (ui_scale_test_scales) |s| {
        overlay.frame_scale = s;
        for (toolbar_buttons) |btn| {
            // T068: ［設定］［ヘルプ］ show their icon only; the other labels have no icon.
            if (btn.icon != null) continue;
            const text_w = (try overlay.measureText(btn.label, 13, false)).width;
            try std.testing.expect(text_w <= btn.width);
        }
    }
}

test "UI scale: clicks, hover, drag and wheel at drawn physical positions hit the same parts (FR-009)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    const base = testState(true, false, 10);
    const l1 = StudioOverlay.layoutFor(.{}, base);
    const ps = StudioOverlay.displayPointSliderRect(l1.display_section);
    const ps_y = ps.y + ps.h * 0.5;

    // Reference: the 1.0 value of a press in the middle of the point size slider.
    var ref = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer ref.deinit();
    ref.display_panel_open = true;
    const ref_mid = ref.handlePointerDown(ps.x + ps.w * 0.5, ps_y, base).action;
    _ = ref.handlePointerUp(ps.x + ps.w * 0.5, ps_y, base);

    for (ui_scale_test_scales) |s| {
        var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
        defer overlay.deinit();
        try overlay.setShortcutInputs(.{});
        const st = scaledState(base, s);
        const v = try gpa.dupe(UiVertex, try overlay.buildVertices(st));
        defer gpa.free(v);

        // Click the drawn ［全体表示］ (T068: ［表示設定］ is gone; today's card
        // is opened by its flag until T073).
        const fit = centerOf(try expectDrawnScaled(v, overlay.uiControlRect(base, .{ .view = .fit_all }).?, s));
        try std.testing.expect(overlay.isPointerOverUi(fit[0], fit[1], st));
        const res = overlay.handlePointerDown(fit[0], fit[1], st);
        try std.testing.expect(res.consumed);
        try std.testing.expectEqual(UiAction.fit_camera, res.action);
        _ = overlay.handlePointerUp(fit[0], fit[1], st);
        overlay.display_panel_open = true;

        // Hover the drawn ［書き出し］.
        const exp_r = overlay.uiControlRect(base, .{ .command = .export_media }).?;
        const exp_p = centerOf(try expectDrawnScaled(v, exp_r, s));
        _ = overlay.handlePointerMove(exp_p[0], exp_p[1], st);
        try std.testing.expect(overlay.hover_id.eql(WidgetId.at(.toolbar, toolbarIndexOf(.open_export))));

        // Drag the point size slider by physical pixels: right end, then past the left end.
        try std.testing.expectEqual(UiAction{ .set_point_size = 32.0 }, overlay.handlePointerDown((ps.x + ps.w) * s, ps_y * s, st).action);
        try std.testing.expectEqual(UiAction{ .set_point_size = 1.0 }, overlay.handlePointerMove(ps.x * s - 50.0, ps_y * s, st).action);
        _ = overlay.handlePointerUp(ps.x * s, ps_y * s, st);
        try std.testing.expectEqual(ref_mid, overlay.handlePointerDown((ps.x + ps.w * 0.5) * s, ps_y * s, st).action);
        _ = overlay.handlePointerUp((ps.x + ps.w * 0.5) * s, ps_y * s, st);
        overlay.display_panel_open = false;

        // Wheel over the drawn picker list scrolls it.
        overlay.openFilePicker();
        overlay.clearEntries();
        for (0..60) |k| {
            var nb: [16]u8 = undefined;
            const name = try gpa.dupe(u8, try std.fmt.bufPrint(&nb, "f_{d:0>2}.vtk", .{k}));
            errdefer gpa.free(name);
            try overlay.entries.append(gpa, .{ .name = name, .is_dir = false });
        }
        const list = StudioOverlay.pickerListRect(l1.picker_card, overlay.shortcutItems());
        const list_p = centerOf(scaleRect(list, s));
        try std.testing.expect(overlay.handleScroll(list_p[0], list_p[1], -1.0, st));
        try std.testing.expect(overlay.scroll_offset > 0);
        // Outside the drawn card (but inside its 1.0 position) the wheel is not the picker's.
        overlay.closeFilePicker();
    }
}

test "UI scale: the export HUD is the same at every UI scale (FR-011)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    const st = testState(true, true, 10);
    const at_1x = try gpa.dupe(UiVertex, try overlay.buildExportHudVertices(st, .{}));
    defer gpa.free(at_1x);
    var scaled = st;
    scaled.ui_scale = 1.25;
    try std.testing.expectEqualSlices(UiVertex, at_1x, try overlay.buildExportHudVertices(scaled, .{}));
}

test "UI scale: icon strokes grow by the scale, plus the same 1px edge (not by scale - 1)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    const stroke = struct {
        // First segment of `.check` starts at an open end: its left and right
        // edge points (vertices 0 and 5) are one stroke width apart.
        fn width(o: *StudioOverlay, s: f32) !f32 {
            o.vertices.clearRetainingCapacity();
            o.frame_scale = s;
            try o.emitIconAA(.check, 100.0, 100.0, 18.0, .{ 1.0, 1.0, 1.0, 1.0 });
            const v = o.vertices.items;
            const dx = v[0].pos_px[0] - v[5].pos_px[0];
            const dy = v[0].pos_px[1] - v[5].pos_px[1];
            return @sqrt(dx * dx + dy * dy);
        }
    };
    const w1 = try stroke.width(&overlay, 1.0);
    for (ui_scale_test_scales) |s| {
        const ws = try stroke.width(&overlay, s);
        try std.testing.expectApproxEqAbs(s * (w1 - 1.0) + 1.0, ws, 1e-3);
        // The AA edge push stays 0.5 physical px.
        try std.testing.expectEqual(@as(f32, 0.5), overlay.vertices.items[0].params[0]);
    }
    overlay.frame_scale = 1.0;
}

/// Every glyph quad's UV is a glyph currently in the atlas cache (no UV left
/// over from before a rebuild).
fn expectGlyphUvsCurrent(overlay: *StudioOverlay, verts: []const UiVertex) !void {
    var i: usize = 0;
    var glyphs: usize = 0;
    // Every offset: icons append loose triangles, so quads are not 6-aligned.
    while (i + 6 <= verts.len) : (i += 1) {
        if (verts[i].params[3] != 1.0 or quadAt(verts, i) == null) continue;
        defer i += 5;
        glyphs += 1;
        const uv0 = verts[i].uv;
        const uv1 = verts[i + 2].uv;
        var it = overlay.atlas.cache.valueIterator();
        const ok = while (it.next()) |gm| {
            if (gm.uv_min[0] == uv0[0] and gm.uv_min[1] == uv0[1] and gm.uv_max[0] == uv1[0] and gm.uv_max[1] == uv1[1]) break true;
        } else false;
        try std.testing.expect(ok);
    }
    try std.testing.expect(glyphs > 0);
}

test "UI scale: atlas 2048 at scale 4.0 builds without a rebuild; a rebuild mid-build is redone once" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    // (e) Scale 4.0 with `atlasDim(4.0)`: no rebuild left inside one build.
    {
        try std.testing.expectEqual(@as(u32, 2048), ui_scale.atlasDim(4.0));
        var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, ui_scale.atlasDim(4.0));
        defer overlay.deinit();
        overlay.display_panel_open = true;
        const gen = overlay.atlas.generation;
        const v = try overlay.buildVertices(scaledState(testState(true, true, 10), 4.0));
        try std.testing.expectEqual(gen, overlay.atlas.generation);
        try expectGlyphUvsCurrent(&overlay, v);
    }

    // (f) The atlas overflows in the middle of a build: glyphs emitted before
    // the reset are rebuilt, so every returned UV matches the atlas.
    inline for (.{ "buildVertices", "buildExportProgressVertices", "buildExportHudVertices" }) |which| {
        var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 256);
        defer overlay.deinit();
        const st = testState(true, false, 10);
        const view0 = ExportProgressView{ .frames_done = 12, .frames_total = 60, .stage = .frames };
        const view1 = ExportProgressView{ .frames_done = 37, .frames_total = 89, .stage = .frames };
        if (std.mem.eql(u8, which, "buildVertices")) {
            overlay.beginExportProgress();
            _ = try overlay.buildVertices(st);
        } else if (std.mem.eql(u8, which, "buildExportProgressVertices")) {
            _ = try overlay.buildExportProgressVertices(st, view0);
        } else {
            _ = try overlay.buildExportHudVertices(st, .{});
        }
        // Nearly full: the next new glyph resets the shelves.
        overlay.atlas.cursor_x = 0;
        overlay.atlas.cursor_y = overlay.atlas.height - 4;
        overlay.atlas.shelf_height = 4;
        const gen = overlay.atlas.generation;
        var changed = st;
        changed.step_index = 7;
        changed.step_time = 3.75;
        const v = if (std.mem.eql(u8, which, "buildVertices")) blk: {
            try overlay.finishExportFailed("書き出し失敗: 37 / 89");
            break :blk try overlay.buildVertices(changed);
        } else if (std.mem.eql(u8, which, "buildExportProgressVertices"))
            try overlay.buildExportProgressVertices(st, view1)
        else
            try overlay.buildExportHudVertices(changed, .{});
        try std.testing.expectEqual(gen + 1, overlay.atlas.generation);
        try expectGlyphUvsCurrent(&overlay, v);
    }
}

test "StudioOverlay.setAtlasDim: same side keeps the atlas, another side rebuilds it" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    const st = testState(true, true, 10);
    _ = try overlay.buildVertices(st);
    overlay.atlas.dirty = false;
    const gen = overlay.atlas.generation;
    try overlay.setAtlasDim(1024);
    try std.testing.expectEqual(gen, overlay.atlas.generation);
    try std.testing.expect(!overlay.atlas.dirty);

    try overlay.setAtlasDim(2048);
    try std.testing.expectEqual(@as(u32, 2048), overlay.atlas.width);
    try std.testing.expectEqual(@as(u32, 2048), overlay.atlas.height);
    try std.testing.expectEqual(gen + 1, overlay.atlas.generation);
    try std.testing.expect(overlay.atlas.dirty);
    try expectGlyphUvsCurrent(&overlay, try overlay.buildVertices(scaledState(st, 2.5)));
}

test "UI scale: a picker of 255-kanji names does not rebuild the atlas inside a build (2.0, 4.0)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    // Every name is 255 kanji (the NTFS limit) not shared with any other
    // name, so only the visible part of each fits the atlas at once.
    for ([_]f32{ 2.0, 4.0 }) |s| {
        var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, ui_scale.atlasDim(s));
        defer overlay.deinit();
        overlay.openFilePicker();
        overlay.clearEntries();
        var cp: u21 = 0x4E00;
        for (0..40) |_| {
            const name = try gpa.alloc(u8, 255 * 3 + 4);
            errdefer gpa.free(name);
            var len: usize = 0;
            for (0..255) |_| {
                len += try std.unicode.utf8Encode(cp, name[len..]);
                cp += 1;
            }
            @memcpy(name[len..][0..4], ".vtk");
            try overlay.entries.append(gpa, .{ .name = name, .is_dir = false, .size_bytes = 1536, .kind_badge = .vtk });
        }
        var st = testState(true, false, 10);
        st.ui_scale = s;
        st.width = 3840;
        st.height = 2160;
        for (0..3) |_| {
            const gen = overlay.atlas.generation;
            const v = try overlay.buildVertices(st);
            try std.testing.expectEqual(gen, overlay.atlas.generation);
            try expectGlyphUvsCurrent(&overlay, v);
        }
    }
}

// ---------------------------------------------------------------------------
// 011 baselines (T004..T006), taken on the working tree before any 011 change
// ---------------------------------------------------------------------------

// SC-011-3 / FR-012 (T004): Wyhash of `buildExportHudVertices` (the HUD drawn
// into exported media) for the 8 combinations of the three HUD toggles in
// three scenes, taken before any 011 change. Do not rewrite these constants
// during 011: a mismatch means the exported HUD moved (`research.md` 1).
//
// Scenes (640x360, the size of the 011 export baselines; the export state of
// `video_exporter.zig` without the slice):
//   one_layer     one dataset, no layer rows (`renderOneFrame`).
//   three_layers  3 visible layers, overlay comparison, comparison HUD on.
//   side_by_side  the same 3 layers side by side (2x2 panes of 320x180).
// Index k of each table: colorbar = bit 2, gizmo = bit 1, info = bit 0
// (k = 0 draws nothing, k = 7 draws everything).
// Each value is the first build of a fresh overlay (atlas 1024): glyph UVs
// depend on the order glyphs enter the atlas. one_layer and three_layers
// share k = 0 (no vertices) and k = 2 (the gizmo alone does not read the
// layers); within one scene the 8 values differ.

const sc011_3_hud_one_layer = [8]u64{
    0xe6b7875d0487a132,
    0x28fad1db564cd421,
    0xbdf8b71fa0749c24,
    0xb8e633c2f5bef7f3,
    0x912472eb448ab9ec,
    0xd7d8c6570aaeb8e7,
    0x13ff1bb18c1b5752,
    0xcd0e47de653e6e18,
};
const sc011_3_hud_three_layers = [8]u64{
    0xe6b7875d0487a132,
    0xda9e3d1d330de6a1,
    0xbdf8b71fa0749c24,
    0xe8e386f9de3bba66,
    0x16f9ec00128cbd3a,
    0x223ec2bdd191cd12,
    0x82e5e71b629d3df0,
    0x760dcca3b327bcb0,
};
const sc011_3_hud_side_by_side = [8]u64{
    0x9e94ae87cb2abd4e,
    0xa57c241909862b91,
    0xbe5f740ea229da64,
    0xbae1f5e5813a7473,
    0x5b468b3cc143aea9,
    0xf3ad8e86be80ad7a,
    0x3ed10e87cc9914f1,
    0x0ad58afa454ea3ad,
};

const Sc0113HudScene = enum { one_layer, three_layers, side_by_side };

const sc011_3_hud_rows = [_]LayerRowView{
    .{ .id = 1, .name = "a.vtu", .visible = true, .representation = .auto, .step_count = 10, .active = true, .stats = .{ .local_step = 2, .step_count = 10, .step_time = 0.2 } },
    .{ .id = 2, .name = "b.vtu", .visible = true, .representation = .surface, .step_count = 4, .active = false, .opacity = 0.5, .color_mode = .solid_tint, .tint_rgb = layer_manager.studio_tint_palette[1], .stats = .{ .local_step = 3, .step_count = 4, .step_time = 1.5 } },
    .{ .id = 3, .name = "c.vtu", .visible = true, .representation = .wireframe, .step_count = 10, .active = false, .color_mode = .solid_tint, .tint_rgb = layer_manager.studio_tint_palette[2], .stats = .{ .local_step = 2, .step_count = 10, .step_time = 0.2 } },
};

/// The state `video_exporter` hands to `buildExportHudVertices` for `scene`.
fn sc0113HudState(scene: Sc0113HudScene) UiSnapshotState {
    var state = testState(true, false, 10);
    state.width = 640;
    state.height = 360;
    state.loop_enabled = false;
    state.toast_text = null;
    if (scene != .one_layer) {
        state.layers = &sc011_3_hud_rows;
        state.layer_count = sc011_3_hud_rows.len;
        state.comparison = .{ .layout = if (scene == .side_by_side) .side_by_side else .overlay, .show_compare_hud = true };
    }
    return state;
}

fn sc0113HudOptions(k: usize) export_config.ExportHudOptions {
    return .{ .colorbar = k & 4 != 0, .gizmo = k & 2 != 0, .info = k & 1 != 0 };
}

test "SC-011-3 baseline (T004): export HUD vertices of 8 toggle sets x 3 scenes are unchanged" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    const scenes = [_]Sc0113HudScene{ .one_layer, .three_layers, .side_by_side };
    const wants = [_]*const [8]u64{ &sc011_3_hud_one_layer, &sc011_3_hud_three_layers, &sc011_3_hud_side_by_side };
    var got: [scenes.len][8]u64 = undefined;
    for (scenes, 0..) |scene, si| {
        for (0..8) |k| {
            var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
            defer overlay.deinit();
            got[si][k] = sc0085VertexHash(try overlay.buildExportHudVertices(sc0113HudState(scene), sc0113HudOptions(k)));
        }
    }
    var all_match = true;
    for (scenes, 0..) |scene, si| {
        for (0..8) |k| {
            if (got[si][k] != wants[si][k]) {
                all_match = false;
                std.debug.print("sc011_3_hud {s}[{d}] = 0x{x:0>16}\n", .{ @tagName(scene), k, got[si][k] });
            }
        }
    }
    try std.testing.expect(all_match);
    // Every toggle changes the vertices of every scene.
    for (got) |row| {
        for (row, 0..) |a, i| {
            for (row[i + 1 ..]) |b| try std.testing.expect(a != b);
        }
    }
}

// SC-011-3 / FR-012 / FR-031 (T005): what the export settings modal offers,
// its defaults, what choosing gives and what it remembers, taken before any
// 011 change. 011 lays the modal out again (tabs, label column 104, check
// boxes), so no rect is kept here. Do not rewrite these tables during 011.
// Not kept: the tab / group names (「アニメ」 becomes a tab), the row labels,
// the text of 「窓の大きさ（W × H）」 (renamed in 011) and the range text of
// 「その他」 (shortened in 011). Only the place of the window size choice
// (first, chosen on the first open) is kept.

const Sc0113ModalFormat = struct {
    format: export_config.ExportFormat,
    kind: export_config.ExportFormat.Kind,
    label: []const u8,
    sections: []const ExportSection,
};

/// Every format in the order the modal offers it, with its settings rows.
const sc011_3_modal_formats = [_]Sc0113ModalFormat{
    .{ .format = .png, .kind = .still, .label = "PNG", .sections = &.{.png_compression} },
    .{ .format = .jpg, .kind = .still, .label = "JPG", .sections = &.{.jpeg_quality} },
    .{ .format = .ppm, .kind = .still, .label = "PPM", .sections = &.{} },
    .{ .format = .svg, .kind = .still, .label = "SVG", .sections = &.{.svg_mode} },
    .{ .format = .apng, .kind = .animation, .label = "APNG", .sections = &.{ .png_compression, .loop_count } },
    .{ .format = .gif, .kind = .animation, .label = "GIF", .sections = &.{.loop_count} },
    .{ .format = .animated_svg, .kind = .animation, .label = "アニメSVG", .sections = &.{ .svg_mode, .loop_count } },
    .{ .format = .png_sequence, .kind = .animation, .label = "連番PNG", .sections = &.{.png_compression} },
    .{ .format = .mp4, .kind = .video, .label = "MP4", .sections = &.{ .codec, .crf, .encoder_preset } },
    .{ .format = .webm, .kind = .video, .label = "WebM", .sections = &.{ .codec, .crf, .encoder_preset } },
    .{ .format = .mkv, .kind = .video, .label = "MKV", .sections = &.{ .codec, .crf, .encoder_preset } },
};

const sc011_3_modal_png_levels = [_]png_writer.PngCompressionLevel{ .store, .fast, .default, .best };
const sc011_3_modal_png_level_labels = [_][]const u8{ "無圧縮", "高速", "標準", "高圧縮" };
const sc011_3_modal_svg_modes = [_]svg_writer.SvgMode{ .auto, .vector, .hybrid };
const sc011_3_modal_svg_mode_labels = [_][]const u8{ "自動", "ベクター", "ハイブリッド" };
const sc011_3_modal_codecs = [_]export_config.VideoCodec{ .h264, .h265, .vp9, .av1 };
const sc011_3_modal_codec_labels = [_][]const u8{ "H.264", "H.265", "VP9", "AV1" };
/// Codecs that can be chosen, per video format (the others are Disabled).
const sc011_3_modal_codec_selectable = [_]struct { format: export_config.ExportFormat, ok: [4]bool }{
    .{ .format = .mp4, .ok = .{ true, true, true, true } },
    .{ .format = .webm, .ok = .{ false, false, true, true } },
    .{ .format = .mkv, .ok = .{ true, true, true, true } },
};
const sc011_3_modal_crf_preset_labels = [_][]const u8{ "高画質 18", "標準 23", "軽量 28" };
const sc011_3_modal_crf_preset_values = [_]u8{ 18, 23, 28 };
const sc011_3_modal_encoder_presets = [_]export_config.EncoderPreset{ .fast, .medium, .slow };
const sc011_3_modal_encoder_preset_labels = [_][]const u8{ "fast", "medium", "slow" };
const sc011_3_modal_max_loop_count: u16 = 999;
const sc011_3_modal_anim_labels = [_][]const u8{ "時系列", "ターンテーブル", "断面スイープ" };
const sc011_3_modal_hud_labels = [_][]const u8{ "カラーバー", "方位ギズモ", "情報・時刻" };
const sc011_3_modal_size_choices = [_]ExportSizeChoice{ .window, .hd, .full_hd, .wqhd, .uhd, .custom };
const sc011_3_modal_size_presets = [_]struct { w: u16, h: u16, label: []const u8 }{
    .{ .w = 1280, .h = 720, .label = "1280 × 720" },
    .{ .w = 1920, .h = 1080, .label = "1920 × 1080" },
    .{ .w = 2560, .h = 1440, .label = "2560 × 1440" },
    .{ .w = 3840, .h = 2160, .label = "3840 × 2160" },
};

/// `ExportSettings` of a new overlay (the first open of a launch).
const sc011_3_modal_defaults = ExportSettings{
    .format = .png,
    .png_compression = .default,
    .jpeg_quality = 90,
    .svg_mode = .auto,
    .loop_count = 0,
    .video_codec = .av1,
    .crf = 23,
    .encoder_preset = .medium,
    .hud = .{ .colorbar = true, .gizmo = true, .info = true },
    .size_choice = .window,
    .custom_width = 1280,
    .custom_height = 720,
    .anim_choice = null,
};
const sc011_3_modal_default_file_name = "p3_export";

test "SC-011-3 baseline (T005): export modal choices, defaults, choosing and memory are unchanged" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    // Choices, in order, with their text.
    try std.testing.expectEqual(sc011_3_modal_formats.len, export_formats.len);
    for (sc011_3_modal_formats, 0..) |f, i| {
        try std.testing.expectEqual(f.format, export_formats[i]);
        try std.testing.expectEqual(f.kind, f.format.kind());
        try std.testing.expectEqualStrings(f.label, export_format_labels[i]);
        try std.testing.expectEqualSlices(ExportSection, f.sections, exportSectionsFor(f.format));
    }
    try std.testing.expectEqualSlices(png_writer.PngCompressionLevel, &sc011_3_modal_png_levels, &png_levels);
    try std.testing.expectEqualSlices(svg_writer.SvgMode, &sc011_3_modal_svg_modes, &svg_modes);
    try std.testing.expectEqualSlices(export_config.VideoCodec, &sc011_3_modal_codecs, &video_codecs);
    try std.testing.expectEqualSlices(export_config.EncoderPreset, &sc011_3_modal_encoder_presets, &encoder_presets);
    try std.testing.expectEqualSlices(u8, &sc011_3_modal_crf_preset_values, &export_config.crf_quality_presets);
    try std.testing.expectEqualSlices(ExportSizeChoice, &sc011_3_modal_size_choices, std.enums.values(ExportSizeChoice));
    try std.testing.expectEqual(sc011_3_modal_max_loop_count, max_loop_count);
    const label_lists = [_][2][]const []const u8{
        .{ &sc011_3_modal_png_level_labels, &png_level_labels },
        .{ &sc011_3_modal_svg_mode_labels, &svg_mode_labels },
        .{ &sc011_3_modal_crf_preset_labels, &crf_preset_labels },
        .{ &sc011_3_modal_encoder_preset_labels, &encoder_preset_labels },
        .{ &sc011_3_modal_anim_labels, &gui_anim_labels },
        .{ &sc011_3_modal_hud_labels, &export_hud_labels },
    };
    for (label_lists) |pair| {
        try std.testing.expectEqual(pair[0].len, pair[1].len);
        for (pair[0], pair[1]) |want, got| try std.testing.expectEqualStrings(want, got);
    }
    for (sc011_3_modal_codecs, sc011_3_modal_codec_labels) |c, want| try std.testing.expectEqualStrings(want, c.label());
    try std.testing.expectEqual(sc011_3_modal_size_presets.len, export_size_presets.len);
    var label_buf: [64]u8 = undefined;
    for (sc011_3_modal_size_presets, 1..) |p, k| {
        var s = ExportSettings{};
        s.size_choice = sc011_3_modal_size_choices[k];
        const plan = resolveGuiExport(s, 10, 800, 600);
        try std.testing.expectEqual([2]u32{ p.w, p.h }, [2]u32{ plan.width, plan.height });
        try std.testing.expectEqualStrings(p.label, exportSizeChoiceLabel(&label_buf, sc011_3_modal_size_choices[k], testState(true, false, 10)));
    }
    try std.testing.expectEqualStrings("その他", exportSizeChoiceLabel(&label_buf, .custom, testState(true, false, 10)));

    // Defaults: a new overlay, and the first open of each kind.
    try std.testing.expectEqual(sc011_3_modal_defaults, ExportSettings{});
    {
        var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
        defer overlay.deinit();
        try std.testing.expectEqual(sc011_3_modal_defaults, overlay.export_settings);
        try std.testing.expectEqualStrings(sc011_3_modal_default_file_name, overlay.exportFileName());
        overlay.openExportModal(null);
        try std.testing.expectEqual(sc011_3_modal_defaults, overlay.export_settings);
        try std.testing.expectEqual(ExportSizeChoice.window, overlay.export_settings.size_choice);
    }
    // `openExportModal(group)`: from a still format, .animation and .video
    // both pick MP4; from a moving format, .still picks PNG and the others keep it.
    const OpenCase = struct { from: export_config.ExportFormat, group: ?export_config.ExportFormat.Kind, want: export_config.ExportFormat };
    const open_cases = [_]OpenCase{
        .{ .from = .png, .group = .still, .want = .png },
        .{ .from = .png, .group = .animation, .want = .mp4 },
        .{ .from = .png, .group = .video, .want = .mp4 },
        .{ .from = .svg, .group = null, .want = .svg },
        .{ .from = .svg, .group = .video, .want = .mp4 },
        .{ .from = .gif, .group = .still, .want = .png },
        .{ .from = .gif, .group = .animation, .want = .gif },
        .{ .from = .gif, .group = .video, .want = .gif },
        .{ .from = .webm, .group = .still, .want = .png },
        .{ .from = .webm, .group = .video, .want = .webm },
        .{ .from = .webm, .group = null, .want = .webm },
    };
    for (open_cases) |c| {
        var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
        defer overlay.deinit();
        overlay.export_settings.setFormat(c.from);
        overlay.openExportModal(c.group);
        try std.testing.expectEqual(c.want, overlay.export_settings.format);
    }

    // Choosing: the format keeps every other setting; a codec the container
    // cannot carry is replaced and Disabled; the CRF is clamped to the codec.
    for (sc011_3_modal_formats) |f| {
        var s = ExportSettings{};
        s.setFormat(f.format);
        var want = sc011_3_modal_defaults;
        want.format = f.format;
        try std.testing.expectEqual(want, s);
    }
    for (sc011_3_modal_codec_selectable) |row| {
        var s = ExportSettings{};
        s.setFormat(row.format);
        for (sc011_3_modal_codecs, row.ok) |c, ok| try std.testing.expectEqual(ok, s.codecSelectable(c));
    }
    {
        var s = ExportSettings{};
        s.setFormat(.mp4);
        try std.testing.expect(s.setCodec(.h264));
        s.setFormat(.webm);
        try std.testing.expectEqual(export_config.VideoCodec.vp9, s.video_codec);
        try std.testing.expect(!s.setCodec(.h265));
        try std.testing.expectEqual(export_config.VideoCodec.vp9, s.video_codec);
        s.crf = 63;
        s.setFormat(.mkv);
        try std.testing.expectEqual(@as(u8, 63), s.crf);
        try std.testing.expect(s.setCodec(.h265));
        try std.testing.expectEqual(@as(u8, 51), s.crf);
        s.crf = 51;
        try std.testing.expect(s.setCodec(.av1));
        try std.testing.expectEqual(@as(u8, 51), s.crf);
    }
    // What the export receives (`applyTo`): the codec only for video.
    {
        var s = ExportSettings{};
        s.png_compression = .best;
        s.jpeg_quality = 70;
        s.svg_mode = .vector;
        s.loop_count = 3;
        s.crf = 28;
        s.encoder_preset = .slow;
        s.hud = .{ .colorbar = false, .gizmo = true, .info = false };
        s.setFormat(.gif);
        const base = export_config.ExportConfig{ .width = 640, .height = 360 };
        var cfg = s.applyTo(base);
        try std.testing.expectEqual(@as(?export_config.ExportFormat, .gif), cfg.format);
        try std.testing.expectEqual(png_writer.PngCompressionLevel.best, cfg.png_compression);
        try std.testing.expectEqual(@as(u8, 70), cfg.jpeg_quality);
        try std.testing.expectEqual(svg_writer.SvgMode.vector, cfg.svg_mode);
        try std.testing.expectEqual(@as(u16, 3), cfg.loop_count);
        try std.testing.expectEqual(@as(?export_config.VideoCodec, null), cfg.video_codec);
        try std.testing.expectEqual(@as(u8, 28), cfg.crf);
        try std.testing.expectEqual(export_config.EncoderPreset.slow, cfg.encoder_preset);
        try std.testing.expectEqual(s.hud, cfg.hud);
        try std.testing.expectEqual([2]u32{ 640, 360 }, [2]u32{ cfg.width, cfg.height });
        s.setFormat(.webm);
        cfg = s.applyTo(base);
        try std.testing.expectEqual(@as(?export_config.VideoCodec, .av1), cfg.video_codec);
    }

    // Memory: closing and opening again keeps every setting, the name and the
    // picked folder for the session; a new overlay (the next launch) starts
    // from the defaults (the folder file is checked by its own test).
    {
        var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
        defer overlay.deinit();
        overlay.openExportModal(.video);
        const s = &overlay.export_settings;
        s.setFormat(.mkv);
        _ = s.setCodec(.h265);
        s.crf = 18;
        s.encoder_preset = .fast;
        s.png_compression = .fast;
        s.loop_count = 5;
        s.hud.gizmo = false;
        s.size_choice = .custom;
        s.custom_width = 800;
        s.custom_height = 1000;
        s.anim_choice = .slice_sweep;
        try overlay.setExportFileName("run_a");
        try overlay.setExportDir("/data/exports");
        const kept = overlay.export_settings;
        overlay.closeExportModal();
        try std.testing.expect(!overlay.isExportModalOpen());
        overlay.openExportModal(null);
        try std.testing.expectEqual(kept, overlay.export_settings);
        try std.testing.expectEqualStrings("run_a", overlay.exportFileName());
        try std.testing.expectEqualStrings("/data/exports", overlay.exportDir());
        // Opening for still images switches only the format.
        overlay.closeExportModal();
        overlay.openExportModal(.still);
        var want = kept;
        want.format = .png;
        try std.testing.expectEqual(want, overlay.export_settings);

        var next = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
        defer next.deinit();
        try std.testing.expectEqual(sc011_3_modal_defaults, next.export_settings);
        try std.testing.expectEqualStrings(sc011_3_modal_default_file_name, next.exportFileName());
    }
}

/// One choice of the export settings modal, by meaning (not by place).
const Sc0113ModalPart = union(enum) {
    format: export_config.ExportFormat,
    png_level: png_writer.PngCompressionLevel,
    svg_mode: svg_writer.SvgMode,
    /// 0 = minus, 1 = plus.
    loop: usize,
    codec: export_config.VideoCodec,
    /// Index into `video_exporter.crf_quality_presets`.
    crf_preset: usize,
    encoder_preset: export_config.EncoderPreset,
    /// 0 colorbar, 1 gizmo, 2 info.
    hud: usize,
    anim: GuiAnimMode,
    size: ExportSizeChoice,
};

/// Presses `part` on the modal as it is laid out now. The only place of the
/// T005 pressing test that knows the layout: after 011 lays the modal out
/// again, only this function is changed, and the expected values stay.
fn sc0113ModalPress(overlay: *StudioOverlay, state: UiSnapshotState, part: Sc0113ModalPart) UiEventResult {
    const card = overlay.computeLayout(state).export_card;
    const format = overlay.export_settings.format;
    const sections = exportSectionsFor(format);
    const Sec = struct {
        fn ctrl(c: Rect, f: export_config.ExportFormat, secs: []const ExportSection, sec: ExportSection) struct { card: Rect, ctrl: Rect, i: usize } {
            const i = std.mem.indexOfScalar(ExportSection, secs, sec).?;
            const sc = StudioOverlay.exportSectionCard(c, f, i);
            return .{ .card = sc, .ctrl = StudioOverlay.exportSectionCtrlRect(sc, i), .i = i };
        }
    };
    // 011: a format of another tab is shown only after its tab is pressed (FR-031).
    if (part == .format and ExportTab.ofFormat(part.format) != ExportTab.ofFormat(format)) {
        _ = clickAt(overlay, StudioOverlay.exportTabRect(card, @intFromEnum(ExportTab.ofFormat(part.format))), state);
    }
    const r: Rect = switch (part) {
        .format => |f| StudioOverlay.exportFormatRect(card, std.mem.indexOfScalar(export_config.ExportFormat, &export_formats, f).?),
        .png_level => |lv| StudioOverlay.rowSlot(Sec.ctrl(card, format, sections, .png_compression).ctrl, png_levels.len, std.mem.indexOfScalar(png_writer.PngCompressionLevel, &png_levels, lv).?, export_choice_max_w),
        .svg_mode => |m| StudioOverlay.rowSlot(Sec.ctrl(card, format, sections, .svg_mode).ctrl, svg_modes.len, std.mem.indexOfScalar(svg_writer.SvgMode, &svg_modes, m).?, export_choice_max_w),
        .loop => |k| blk: {
            const s = Sec.ctrl(card, format, sections, .loop_count);
            break :blk StudioOverlay.exportLoopRect(s.card, s.i, k);
        },
        .codec => |c| StudioOverlay.rowSlot(Sec.ctrl(card, format, sections, .codec).ctrl, video_codecs.len, std.mem.indexOfScalar(export_config.VideoCodec, &video_codecs, c).?, export_choice_max_w),
        .crf_preset => |k| blk: {
            const s = Sec.ctrl(card, format, sections, .crf);
            break :blk StudioOverlay.exportCrfPresetRect(s.card, s.i, k);
        },
        .encoder_preset => |p| StudioOverlay.rowSlot(Sec.ctrl(card, format, sections, .encoder_preset).ctrl, encoder_presets.len, std.mem.indexOfScalar(export_config.EncoderPreset, &encoder_presets, p).?, export_choice_max_w),
        .hud => |k| StudioOverlay.exportHudToggleRect(card, k),
        .anim => |m| StudioOverlay.exportAnimRect(card, @intFromEnum(m)),
        .size => |c| StudioOverlay.exportSizeRect(card, @intFromEnum(c)),
    };
    return clickAt(overlay, r, state);
}

test "SC-011-3 baseline (T005, green again in T081): pressing export modal choices gives the same ExportSettings" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();
    const state = testState(true, false, 10);
    overlay.openExportModal(null);
    const s = &overlay.export_settings;

    // Each format: only the format changes.
    for (sc011_3_modal_formats) |f| {
        const before = s.*;
        const res = sc0113ModalPress(&overlay, state, .{ .format = f.format });
        try std.testing.expect(res.consumed);
        try std.testing.expectEqual(UiAction.none, res.action);
        var want = before;
        want.format = f.format;
        try std.testing.expectEqual(want, s.*);
    }

    // PNG compression (PNG), SVG mode (SVG), loop count (GIF).
    _ = sc0113ModalPress(&overlay, state, .{ .format = .png });
    for (sc011_3_modal_png_levels) |lv| {
        _ = sc0113ModalPress(&overlay, state, .{ .png_level = lv });
        try std.testing.expectEqual(lv, s.png_compression);
    }
    _ = sc0113ModalPress(&overlay, state, .{ .format = .svg });
    for (sc011_3_modal_svg_modes) |m| {
        _ = sc0113ModalPress(&overlay, state, .{ .svg_mode = m });
        try std.testing.expectEqual(m, s.svg_mode);
    }
    _ = sc0113ModalPress(&overlay, state, .{ .format = .gif });
    _ = sc0113ModalPress(&overlay, state, .{ .loop = 0 });
    try std.testing.expectEqual(@as(u16, 0), s.loop_count);
    _ = sc0113ModalPress(&overlay, state, .{ .loop = 1 });
    _ = sc0113ModalPress(&overlay, state, .{ .loop = 1 });
    try std.testing.expectEqual(@as(u16, 2), s.loop_count);
    _ = sc0113ModalPress(&overlay, state, .{ .loop = 0 });
    try std.testing.expectEqual(@as(u16, 1), s.loop_count);
    s.loop_count = sc011_3_modal_max_loop_count;
    _ = sc0113ModalPress(&overlay, state, .{ .loop = 1 });
    try std.testing.expectEqual(sc011_3_modal_max_loop_count, s.loop_count);
    s.loop_count = 1;

    // Video: codecs (H.264 / H.265 Disabled in WebM), CRF presets, speed.
    _ = sc0113ModalPress(&overlay, state, .{ .format = .mp4 });
    for (sc011_3_modal_codecs) |c| {
        _ = sc0113ModalPress(&overlay, state, .{ .codec = c });
        try std.testing.expectEqual(c, s.video_codec);
    }
    _ = sc0113ModalPress(&overlay, state, .{ .codec = .h264 });
    for (sc011_3_modal_crf_preset_values, 0..) |v, k| {
        _ = sc0113ModalPress(&overlay, state, .{ .crf_preset = k });
        try std.testing.expectEqual(v, s.crf);
    }
    for (sc011_3_modal_encoder_presets) |p| {
        _ = sc0113ModalPress(&overlay, state, .{ .encoder_preset = p });
        try std.testing.expectEqual(p, s.encoder_preset);
    }
    _ = sc0113ModalPress(&overlay, state, .{ .format = .webm });
    try std.testing.expectEqual(export_config.VideoCodec.vp9, s.video_codec);
    _ = sc0113ModalPress(&overlay, state, .{ .codec = .h265 });
    try std.testing.expectEqual(export_config.VideoCodec.vp9, s.video_codec);

    // HUD: each press flips one flag.
    _ = sc0113ModalPress(&overlay, state, .{ .hud = 0 });
    try std.testing.expectEqual(export_config.ExportHudOptions{ .colorbar = false, .gizmo = true, .info = true }, s.hud);
    _ = sc0113ModalPress(&overlay, state, .{ .hud = 1 });
    try std.testing.expectEqual(export_config.ExportHudOptions{ .colorbar = false, .gizmo = false, .info = true }, s.hud);
    _ = sc0113ModalPress(&overlay, state, .{ .hud = 2 });
    try std.testing.expectEqual(export_config.ExportHudOptions{ .colorbar = false, .gizmo = false, .info = false }, s.hud);
    _ = sc0113ModalPress(&overlay, state, .{ .hud = 1 });
    try std.testing.expectEqual(export_config.ExportHudOptions{ .colorbar = false, .gizmo = true, .info = false }, s.hud);

    // Motion: every choice with 10 steps; 時系列 is Disabled with one step.
    for (std.enums.values(GuiAnimMode)) |m| {
        _ = sc0113ModalPress(&overlay, state, .{ .anim = m });
        try std.testing.expectEqual(@as(?GuiAnimMode, m), s.anim_choice);
    }
    var one_step = state;
    one_step.total_steps = 1;
    _ = sc0113ModalPress(&overlay, one_step, .{ .anim = .timeseries });
    try std.testing.expectEqual(@as(?GuiAnimMode, .slice_sweep), s.anim_choice);

    // Size: every choice; 「その他」 starts from the size chosen before it.
    for (sc011_3_modal_size_choices[0 .. sc011_3_modal_size_choices.len - 1]) |c| {
        _ = sc0113ModalPress(&overlay, state, .{ .size = c });
        try std.testing.expectEqual(c, s.size_choice);
    }
    _ = sc0113ModalPress(&overlay, state, .{ .size = .wqhd });
    _ = sc0113ModalPress(&overlay, state, .{ .size = .custom });
    try std.testing.expectEqual(ExportSizeChoice.custom, s.size_choice);
    try std.testing.expectEqual([2]u16{ 2560, 1440 }, [2]u16{ s.custom_width, s.custom_height });

    try std.testing.expectEqual(ExportSettings{
        .format = .webm,
        .png_compression = .best,
        .jpeg_quality = 90,
        .svg_mode = .hybrid,
        .loop_count = 1,
        .video_codec = .vp9,
        .crf = 28,
        .encoder_preset = .slow,
        .hud = .{ .colorbar = false, .gizmo = true, .info = false },
        .size_choice = .custom,
        .custom_width = 2560,
        .custom_height = 1440,
        .anim_choice = .slice_sweep,
    }, s.*);
    try std.testing.expect(overlay.isExportModalOpen());
}

// SC-011-1 / FR-011 (T006): every operation of table 1 that is pressed on the
// overlay, by name, and the `UiAction` it returns, taken on the parts of
// today's screen (green before any 011 change). Keys are handled in
// `vk_context.zig` and are checked by T064, not here.
//
// The table (`sc011_1_ops`) is the baseline: do not rewrite it during 011.
// `sc0111Do` is the only place that knows where each part is: after 011
// lays the screen out again, only `sc0111Do` (and `sc0111After`) are changed
// to press the new parts, and the same table must still hold.
// `UiAction.save_snapshot` and `UiAction.export_video` are not in the table:
// nothing in `src` returns them (only the `switch` of `vk_context.zig` names them).
// Slider values sit inside one rounding step (not on a .5 boundary), so a
// new track width gives the same value.

const Sc0111Toolbar = enum { open, open_folder, fit_all, front, top, side, iso, variables, display, slice, layers, dark, light, export_modal };
const Sc0111Timeline = enum { prev, play, next, loop, fps };

/// One operation, by meaning. Slider values are fractions of the track.
const Sc0111Op = union(enum) {
    toolbar: Sc0111Toolbar,
    /// Axis label of the gizmo tip: "X", "Y" or "Z".
    gizmo: []const u8,
    slice_axis: plane_slice.Axis,
    slice_press: f32,
    /// Press at [0], drag to [1]: the action of the move.
    slice_drag: [2]f32,
    timeline: Sc0111Timeline,
    fps_option: f32,
    scrub_press: f32,
    scrub_drag: [2]f32,
    repr: playback_controller.RepresentationMode,
    background: vk_context.BackgroundPreset,
    point_size: f32,
    line_width: f32,
    /// The line width slider when the device has 1px lines only (Disabled).
    line_width_disabled: f32,
    theme: design_tokens.ThemeMode,
    /// Row of the scalar list: 0 = 既定, then `scalar_choices`.
    scalar_row: usize,
    time_row: usize,
    scan,
    compare_hud,
    compare_layout: layer_manager.ComparisonLayoutMode,
    compare_scale: layer_manager.ColorScaleMode,
    common_scalar,
    auto_space,
    reset_offsets,
    layer_add_files,
    layer_add_folder,
    /// Layer operations: list position of the row.
    layer_row: usize,
    layer_eye: usize,
    layer_remove: usize,
    layer_repr: struct { pos: usize, mode: playback_controller.RepresentationMode },
    layer_color_mode: struct { pos: usize, mode: layer_manager.LayerColorMode },
    layer_tint: struct { pos: usize, palette: usize },
    layer_opacity: struct { pos: usize, k: usize },
    layer_nudge: struct { pos: usize, dir: i8 },
    toast_undo,
    banner_close,
    picker_open_folder,
    picker_select_folder,
    /// The first row of the open-file picker: a file.
    picker_file_row,
    /// The picker's ［閉じる］.
    picker_close,
    export_submit,
};

/// What a press shows besides its action (checked for the `.none` ones).
const Sc0111After = enum { nothing, picker_open, picker_closed, variables_shown, display_shown, layers_shown, export_modal_open, fps_popup_open, banner_closed };

const Sc0111Row = struct { name: []const u8, op: Sc0111Op, want: UiAction, after: Sc0111After = .nothing };

/// Layer rows of the T006 screen; ids differ from the positions.
const sc011_1_layer_rows = [_]LayerRowView{
    .{ .id = 11, .name = "a.vtu", .visible = true, .representation = .auto, .step_count = 10, .active = true },
    .{ .id = 12, .name = "b.vtu", .visible = true, .representation = .surface, .step_count = 10, .active = false },
    .{ .id = 13, .name = "c.vtu", .visible = false, .representation = .points, .step_count = 10, .active = false },
};

const sc011_1_ops = [_]Sc0111Row{
    // ツールバーの 14 個
    .{ .name = "ツールバー［開く］", .op = .{ .toolbar = .open }, .want = .open_file, .after = .picker_open },
    // T068: 「ファイル」→「フォルダを開く…」 (two presses).
    .{ .name = "「ファイル」→「フォルダを開く…」", .op = .{ .toolbar = .open_folder }, .want = .open_folder, .after = .picker_open },
    .{ .name = "ツールバー［全体表示］", .op = .{ .toolbar = .fit_all }, .want = .fit_camera },
    .{ .name = "ツールバー［正面］", .op = .{ .toolbar = .front }, .want = .{ .apply_preset = .front } },
    .{ .name = "ツールバー［上面］", .op = .{ .toolbar = .top }, .want = .{ .apply_preset = .top } },
    .{ .name = "ツールバー［側面］", .op = .{ .toolbar = .side }, .want = .{ .apply_preset = .side } },
    .{ .name = "ツールバー［等角］", .op = .{ .toolbar = .iso }, .want = .{ .apply_preset = .isometric } },
    // T068: 変数・表示設定・レイヤー are the panels' sections, shown with no
    // press; 断面 is the switch of the right panel's 「断面」 section.
    .{ .name = "左のパネル「変数」の節（押さずに見えている）", .op = .{ .toolbar = .variables }, .want = .none, .after = .variables_shown },
    .{ .name = "右のパネル「表示モード」の節（押さずに見えている）", .op = .{ .toolbar = .display }, .want = .none, .after = .display_shown },
    .{ .name = "右のパネル「断面」のスイッチ", .op = .{ .toolbar = .slice }, .want = .toggle_slice },
    .{ .name = "左のパネル「レイヤー (N)」の節（押さずに見えている）", .op = .{ .toolbar = .layers }, .want = .none, .after = .layers_shown },
    .{ .name = "ツールバー［ダーク］", .op = .{ .toolbar = .dark }, .want = .{ .set_theme = .dark } },
    .{ .name = "ツールバー［ライト］", .op = .{ .toolbar = .light }, .want = .{ .set_theme = .light } },
    .{ .name = "ツールバー［書き出し］", .op = .{ .toolbar = .export_modal }, .want = .none, .after = .export_modal_open },
    // 方位ギズモ
    .{ .name = "方位ギズモ X", .op = .{ .gizmo = "X" }, .want = .{ .apply_preset = .side } },
    .{ .name = "方位ギズモ Y", .op = .{ .gizmo = "Y" }, .want = .{ .apply_preset = .top } },
    .{ .name = "方位ギズモ Z", .op = .{ .gizmo = "Z" }, .want = .{ .apply_preset = .front } },
    // 断面のカード
    .{ .name = "断面の軸 X", .op = .{ .slice_axis = .x }, .want = .{ .set_slice_axis = .x } },
    .{ .name = "断面の軸 Y", .op = .{ .slice_axis = .y }, .want = .{ .set_slice_axis = .y } },
    .{ .name = "断面の軸 Z", .op = .{ .slice_axis = .z }, .want = .{ .set_slice_axis = .z } },
    .{ .name = "断面の位置を押す", .op = .{ .slice_press = 0.25 }, .want = .{ .set_slice_pos = 0.25 } },
    .{ .name = "断面の位置をドラッグ", .op = .{ .slice_drag = .{ 0.25, 1.0 } }, .want = .{ .set_slice_pos = 1.0 } },
    // 再生の帯と FPS のポップアップ
    .{ .name = "再生の帯［前へ］", .op = .{ .timeline = .prev }, .want = .{ .step_delta = -1 } },
    .{ .name = "再生の帯［再生］", .op = .{ .timeline = .play }, .want = .toggle_play },
    .{ .name = "再生の帯［次へ］", .op = .{ .timeline = .next }, .want = .{ .step_delta = 1 } },
    .{ .name = "再生の帯［ループ］", .op = .{ .timeline = .loop }, .want = .toggle_loop },
    .{ .name = "再生の帯［FPS］", .op = .{ .timeline = .fps }, .want = .none, .after = .fps_popup_open },
    .{ .name = "FPS 5", .op = .{ .fps_option = 5.0 }, .want = .{ .set_fps = 5.0 } },
    .{ .name = "FPS 15", .op = .{ .fps_option = 15.0 }, .want = .{ .set_fps = 15.0 } },
    .{ .name = "FPS 24", .op = .{ .fps_option = 24.0 }, .want = .{ .set_fps = 24.0 } },
    .{ .name = "FPS 30", .op = .{ .fps_option = 30.0 }, .want = .{ .set_fps = 30.0 } },
    .{ .name = "FPS 60", .op = .{ .fps_option = 60.0 }, .want = .{ .set_fps = 60.0 } },
    .{ .name = "FPS 120", .op = .{ .fps_option = 120.0 }, .want = .{ .set_fps = 120.0 } },
    .{ .name = "再生の帯のスクラブを押す", .op = .{ .scrub_press = 5.0 / 9.0 }, .want = .{ .set_step = 5 } },
    .{ .name = "再生の帯のスクラブをドラッグ", .op = .{ .scrub_drag = .{ 0.0, 1.0 } }, .want = .{ .set_step = 9 } },
    // 表示設定のカード
    .{ .name = "表現 自動", .op = .{ .repr = .auto }, .want = .{ .set_representation = .auto } },
    .{ .name = "表現 面", .op = .{ .repr = .surface }, .want = .{ .set_representation = .surface } },
    .{ .name = "表現 線", .op = .{ .repr = .wireframe }, .want = .{ .set_representation = .wireframe } },
    .{ .name = "表現 点", .op = .{ .repr = .points }, .want = .{ .set_representation = .points } },
    .{ .name = "背景 テーマ", .op = .{ .background = .theme_linked }, .want = .{ .set_background_preset = .theme_linked } },
    .{ .name = "背景 ダーク", .op = .{ .background = .dark_studio }, .want = .{ .set_background_preset = .dark_studio } },
    .{ .name = "背景 ライト", .op = .{ .background = .light_studio }, .want = .{ .set_background_preset = .light_studio } },
    .{ .name = "背景 黒", .op = .{ .background = .pure_black }, .want = .{ .set_background_preset = .pure_black } },
    .{ .name = "背景 白", .op = .{ .background = .pure_white }, .want = .{ .set_background_preset = .pure_white } },
    .{ .name = "点の大きさ 左端", .op = .{ .point_size = 0.0 }, .want = .{ .set_point_size = 1.0 } },
    .{ .name = "点の大きさ 17 の位置", .op = .{ .point_size = 16.0 / 31.0 }, .want = .{ .set_point_size = 17.0 } },
    .{ .name = "点の大きさ 右端", .op = .{ .point_size = 1.0 }, .want = .{ .set_point_size = 32.0 } },
    .{ .name = "線幅 左端", .op = .{ .line_width = 0.0 }, .want = .{ .set_line_width = 1.0 } },
    .{ .name = "線幅 中央", .op = .{ .line_width = 0.5 }, .want = .{ .set_line_width = 4.5 } },
    .{ .name = "線幅 右端", .op = .{ .line_width = 1.0 }, .want = .{ .set_line_width = 8.0 } },
    .{ .name = "線幅（1px だけの装置で Disabled）", .op = .{ .line_width_disabled = 0.5 }, .want = .none },
    .{ .name = "表示設定のテーマ ダーク", .op = .{ .theme = .dark }, .want = .{ .set_theme = .dark } },
    .{ .name = "表示設定のテーマ ライト", .op = .{ .theme = .light }, .want = .{ .set_theme = .light } },
    // 変数のカード
    .{ .name = "変数 既定", .op = .{ .scalar_row = 0 }, .want = .{ .set_active_scalar = null } },
    .{ .name = "変数 point:temperature", .op = .{ .scalar_row = 1 }, .want = .{ .set_active_scalar = 0 } },
    .{ .name = "変数 cell:pressure", .op = .{ .scalar_row = 2 }, .want = .{ .set_active_scalar = 1 } },
    .{ .name = "時間の変数 timestep", .op = .{ .time_row = 0 }, .want = .{ .set_time_axis = 0 } },
    .{ .name = "時間の変数 sequence_index", .op = .{ .time_row = 1 }, .want = .{ .set_time_axis = 1 } },
    .{ .name = "時間の変数を探す", .op = .scan, .want = .scan_time_sources },
    // レイヤーパネル（比較の操作を含む）
    .{ .name = "比較表の表示", .op = .compare_hud, .want = .toggle_compare_hud },
    .{ .name = "比較 重ね合わせ", .op = .{ .compare_layout = .overlay }, .want = .{ .set_comparison_layout = .overlay } },
    .{ .name = "比較 並べて比較", .op = .{ .compare_layout = .side_by_side }, .want = .{ .set_comparison_layout = .side_by_side } },
    .{ .name = "色の範囲 共通", .op = .{ .compare_scale = .global_unified }, .want = .{ .set_color_scale_mode = .global_unified } },
    .{ .name = "色の範囲 レイヤーごと", .op = .{ .compare_scale = .per_layer }, .want = .{ .set_color_scale_mode = .per_layer } },
    .{ .name = "同じ変数にそろえる", .op = .common_scalar, .want = .apply_common_scalar },
    .{ .name = "X 方向に並べる", .op = .auto_space, .want = .layers_auto_space_x },
    .{ .name = "ずらしを戻す", .op = .reset_offsets, .want = .layers_reset_offsets },
    .{ .name = "レイヤー［+ ファイル追加］", .op = .layer_add_files, .want = .layer_add_files },
    .{ .name = "レイヤー［+ フォルダ追加］", .op = .layer_add_folder, .want = .layer_add_folder },
    .{ .name = "レイヤーの行（2 行目）", .op = .{ .layer_row = 1 }, .want = .{ .layer_set_active = 12 } },
    .{ .name = "レイヤーの目（1 行目）", .op = .{ .layer_eye = 0 }, .want = .{ .layer_toggle_visible = 11 } },
    .{ .name = "レイヤーの［×］（2 行目）", .op = .{ .layer_remove = 1 }, .want = .{ .layer_remove = 12 } },
    .{ .name = "レイヤーの表現 自動", .op = .{ .layer_repr = .{ .pos = 1, .mode = .auto } }, .want = .{ .layer_set_representation = .{ .id = 12, .mode = .auto } } },
    .{ .name = "レイヤーの表現 面", .op = .{ .layer_repr = .{ .pos = 1, .mode = .surface } }, .want = .{ .layer_set_representation = .{ .id = 12, .mode = .surface } } },
    .{ .name = "レイヤーの表現 線", .op = .{ .layer_repr = .{ .pos = 1, .mode = .wireframe } }, .want = .{ .layer_set_representation = .{ .id = 12, .mode = .wireframe } } },
    .{ .name = "レイヤーの表現 点", .op = .{ .layer_repr = .{ .pos = 1, .mode = .points } }, .want = .{ .layer_set_representation = .{ .id = 12, .mode = .points } } },
    .{ .name = "レイヤーの色 スカラー", .op = .{ .layer_color_mode = .{ .pos = 1, .mode = .scalar_colormap } }, .want = .{ .layer_set_color_mode = .{ .id = 12, .mode = .scalar_colormap } } },
    .{ .name = "レイヤーの色 単色", .op = .{ .layer_color_mode = .{ .pos = 1, .mode = .solid_tint } }, .want = .{ .layer_set_color_mode = .{ .id = 12, .mode = .solid_tint } } },
    .{ .name = "レイヤーの単色 1", .op = .{ .layer_tint = .{ .pos = 1, .palette = 0 } }, .want = .{ .layer_set_tint = .{ .id = 12, .palette_index = 0 } } },
    .{ .name = "レイヤーの単色 2", .op = .{ .layer_tint = .{ .pos = 1, .palette = 1 } }, .want = .{ .layer_set_tint = .{ .id = 12, .palette_index = 1 } } },
    .{ .name = "レイヤーの単色 3", .op = .{ .layer_tint = .{ .pos = 1, .palette = 2 } }, .want = .{ .layer_set_tint = .{ .id = 12, .palette_index = 2 } } },
    .{ .name = "レイヤーの単色 4", .op = .{ .layer_tint = .{ .pos = 1, .palette = 3 } }, .want = .{ .layer_set_tint = .{ .id = 12, .palette_index = 3 } } },
    .{ .name = "レイヤーの単色 5", .op = .{ .layer_tint = .{ .pos = 1, .palette = 4 } }, .want = .{ .layer_set_tint = .{ .id = 12, .palette_index = 4 } } },
    .{ .name = "レイヤーの単色 6", .op = .{ .layer_tint = .{ .pos = 1, .palette = 5 } }, .want = .{ .layer_set_tint = .{ .id = 12, .palette_index = 5 } } },
    .{ .name = "レイヤーの不透明度 100%", .op = .{ .layer_opacity = .{ .pos = 1, .k = 0 } }, .want = .{ .layer_set_opacity = .{ .id = 12, .opacity = 1.0 } } },
    .{ .name = "レイヤーの不透明度 70%", .op = .{ .layer_opacity = .{ .pos = 1, .k = 1 } }, .want = .{ .layer_set_opacity = .{ .id = 12, .opacity = 0.70 } } },
    .{ .name = "レイヤーの不透明度 45%", .op = .{ .layer_opacity = .{ .pos = 1, .k = 2 } }, .want = .{ .layer_set_opacity = .{ .id = 12, .opacity = 0.45 } } },
    .{ .name = "レイヤーの不透明度 25%", .op = .{ .layer_opacity = .{ .pos = 1, .k = 3 } }, .want = .{ .layer_set_opacity = .{ .id = 12, .opacity = 0.25 } } },
    .{ .name = "レイヤーを -X へずらす", .op = .{ .layer_nudge = .{ .pos = 1, .dir = -1 } }, .want = .{ .layer_nudge_offset_x = .{ .id = 12, .dir = -1 } } },
    .{ .name = "レイヤーを +X へずらす", .op = .{ .layer_nudge = .{ .pos = 1, .dir = 1 } }, .want = .{ .layer_nudge_offset_x = .{ .id = 12, .dir = 1 } } },
    // トースト・書き出しのバナー
    .{ .name = "削除のトースト［元に戻す］", .op = .toast_undo, .want = .undo_layer_change },
    .{ .name = "書き出しのバナーの［×］", .op = .banner_close, .want = .none, .after = .banner_closed },
    // ピッカー・書き出しのモーダル（今と同じ場所）
    .{ .name = "ピッカー［このフォルダを開く］", .op = .picker_open_folder, .want = .{ .load_path = "/data/results" } },
    .{ .name = "ピッカー［このフォルダを選択］", .op = .picker_select_folder, .want = .{ .folder_selected = "/data/results" } },
    .{ .name = "ピッカーのファイルの行", .op = .picker_file_row, .want = .{ .load_path = "/data/results/mesh_2.vtk" }, .after = .picker_closed },
    .{ .name = "ピッカー［閉じる］", .op = .picker_close, .want = .none, .after = .picker_closed },
    .{ .name = "書き出しのモーダル［書き出し］", .op = .export_submit, .want = .{ .export_media = .{ .settings = .{}, .dir = "/data/exports", .file_name = "p3_export" } } },
};

/// The T006 screen: a dataset with 10 steps, the slice on, two scalars, two
/// time variables, three layers, 1280x720.
fn sc0111State() UiSnapshotState {
    const scalars = &[_]ScalarChoice{
        .{ .domain = .point, .name = "temperature" },
        .{ .domain = .cell, .name = "pressure" },
    };
    const axes = &[_]TimeAxisChoice{
        .{ .kind = .pvd_timestep, .name = "timestep" },
        .{ .kind = .sequence_index, .name = "sequence_index" },
    };
    var state = testState(true, true, 10);
    state.toast_text = null;
    state.scalar_choices = scalars;
    state.time_axis_choices = axes;
    state.time_sources_scanned = true;
    state.layers = &sc011_1_layer_rows;
    state.layer_count = sc011_1_layer_rows.len;
    state.wide_lines_supported = true;
    return state;
}

fn sc0111Point(r: Rect, t: f32) [2]f32 {
    return .{ r.x + r.w * t, r.y + r.h * 0.5 };
}

/// Presses `op` on today's screen (a fresh `sc0085Overlay`) and returns the
/// action. Drags return the action of the move.
fn sc0111Do(overlay: *StudioOverlay, base: UiSnapshotState, op: Sc0111Op) !UiAction {
    var state = base;
    switch (op) {
        .line_width_disabled => state.wide_lines_supported = false,
        .toast_undo => {
            state.toast_text = "レイヤーを削除しました";
            state.toast_undo = true;
        },
        else => {},
    }
    switch (op) {
        .repr, .background, .point_size, .line_width, .line_width_disabled, .theme => overlay.display_panel_open = true,
        .scalar_row, .time_row, .scan => overlay.variables_panel_open = true,
        .compare_hud, .compare_layout, .compare_scale, .common_scalar, .auto_space, .reset_offsets, .layer_add_files, .layer_add_folder, .layer_row, .layer_eye, .layer_remove, .layer_repr, .layer_color_mode, .layer_tint, .layer_opacity, .layer_nudge => overlay.layer_panel_open = true,
        .fps_option => overlay.fps_popup_open = true,
        .banner_close => try overlay.showExportBanner("/data/exports/p3_export_frames", .ffmpeg_not_found),
        .picker_open_folder, .picker_select_folder, .picker_file_row, .picker_close => {
            if (op == .picker_select_folder) overlay.openFolderPicker() else overlay.openFilePicker();
            try sc0085ReplaceText(overlay.gpa, &overlay.current_dir, "/data/results");
            overlay.clearEntries();
            if (op == .picker_file_row) {
                const name = try overlay.gpa.dupe(u8, "mesh_2.vtk");
                errdefer overlay.gpa.free(name);
                try overlay.entries.append(overlay.gpa, .{ .name = name, .is_dir = false, .mtime_ns = 1, .size_bytes = 1536, .kind_badge = .vtk });
            }
        },
        .export_submit => overlay.openExportModal(null),
        else => {},
    }
    // T069: a layer's details are below the active row only, so the row
    // whose details are pressed is the active one (the table is unchanged).
    var rows_buf: [8]LayerRowView = undefined;
    const detail_pos: ?usize = switch (op) {
        .layer_repr => |r| r.pos,
        .layer_color_mode => |r| r.pos,
        .layer_tint => |r| r.pos,
        .layer_opacity => |r| r.pos,
        .layer_nudge => |r| r.pos,
        else => null,
    };
    if (detail_pos) |pos| {
        for (state.layers, 0..) |lv, i| {
            rows_buf[i] = lv;
            rows_buf[i].active = i == pos;
        }
        state.layers = rows_buf[0..state.layers.len];
    }
    // T069: the left panel's sections are always shown; scroll to the part.
    const left_rect: ?Rect = if (sc0111LeftPart(op)) |id|
        (overlay.revealLeftPart(state, id) orelse return error.TestUnexpectedResult)
    else
        null;
    // T070: the slice controls are in the right panel's 「断面」 section.
    const right_id: ?WidgetId = switch (op) {
        .slice_axis => |a| WidgetId.at(.slice_axis, @intFromEnum(a)),
        .slice_press, .slice_drag => .{ .kind = .slice_track },
        else => null,
    };
    const right_rect: ?Rect = if (right_id) |id|
        (overlay.revealRightPart(state, id) orelse return error.TestUnexpectedResult)
    else
        null;
    switch (op) {
        .toolbar => |b| switch (b) {
            // T068: the section is shown with no press.
            .variables, .display, .layers => {
                overlay.record_parts = true;
                _ = try overlay.buildVertices(state);
                return .none;
            },
            // T068: 「ファイル」, then its item.
            .open_folder => {
                _ = t062PressAt(overlay, state, centerOf(overlay.uiControlRect(state, .{ .menu = .file }) orelse return error.TestUnexpectedResult));
                return t062PressAt(overlay, state, centerOf(overlay.uiControlRect(state, .{ .command = .open_folder }) orelse return error.TestUnexpectedResult));
            },
            else => {},
        },
        else => {},
    }
    const layout = overlay.computeLayout(state);
    const p: [2]f32 = switch (op) {
        // T062: by the T058 tool, so the new parts answer the same table.
        .toolbar => |b| centerOf(overlay.uiControlRect(state, switch (b) {
            .open => .{ .command = .open_file },
            .open_folder => .{ .command = .open_folder },
            .fit_all => .{ .view = .fit_all },
            .front => .{ .view = .front },
            .top => .{ .view = .top },
            .side => .{ .view = .side },
            .iso => .{ .view = .iso },
            .variables, .display, .layers => unreachable,
            .slice => .{ .panel = .slice },
            .dark => .{ .theme = .dark },
            .light => .{ .theme = .light },
            .export_modal => .{ .command = .export_media },
        }) orelse return error.TestUnexpectedResult),
        .gizmo => |label| blk: {
            for (projectGizmoAxes(layout.gizmo_center, state.cam_basis)) |a| {
                if (std.mem.eql(u8, a.label, label)) break :blk .{ a.tip_x, a.tip_y };
            }
            unreachable;
        },
        .slice_axis => centerOf(right_rect.?),
        .slice_press => |t| sc0111Point(right_rect.?, t),
        .slice_drag => |t| sc0111Point(right_rect.?, t[0]),
        .timeline => |b| centerOf(StudioOverlay.timelineBtnRect(layout.timeline_bar, @intFromEnum(b))),
        .fps_option => |v| centerOf(StudioOverlay.fpsOptionRect(StudioOverlay.fpsPopupRect(layout), std.mem.indexOfScalar(f32, &fps_popup_presets, v).?)),
        .scrub_press => |t| sc0111Point(StudioOverlay.timelineScrubRect(layout.timeline_bar), t),
        .scrub_drag => |t| sc0111Point(StudioOverlay.timelineScrubRect(layout.timeline_bar), t[0]),
        .repr => |m| centerOf(StudioOverlay.displayReprRect(layout.display_section, std.mem.indexOfScalar(playback_controller.RepresentationMode, &representation_modes, m).?)),
        .background => |b| centerOf(StudioOverlay.displayBgRect(layout.display_section, std.mem.indexOfScalar(vk_context.BackgroundPreset, &background_presets, b).?)),
        .point_size => |t| sc0111Point(StudioOverlay.displayPointSliderRect(layout.display_section), t),
        .line_width, .line_width_disabled => |t| sc0111Point(StudioOverlay.displayLineSliderRect(layout.display_section), t),
        .theme => |m| centerOf(StudioOverlay.displayThemeRect(layout.display_section, @intFromBool(m == .light))),
        .layer_row => blk: {
            // The row body right of the eye (the name).
            const eye = StudioOverlay.layerEyeRect(left_rect.?);
            break :blk .{ eye.x + eye.w + 24.0, eye.y + eye.h * 0.5 };
        },
        .scalar_row, .time_row, .scan, .compare_hud, .compare_layout, .compare_scale, .common_scalar, .auto_space, .reset_offsets, .layer_add_files, .layer_add_folder, .layer_eye, .layer_remove, .layer_repr, .layer_color_mode, .layer_tint, .layer_opacity, .layer_nudge => centerOf(left_rect.?),
        .toast_undo => centerOf(layout.toast_box),
        .banner_close => centerOf(StudioOverlay.bannerCloseRect(overlay.bannerBox(layout))),
        .picker_open_folder, .picker_select_folder => centerOf(StudioOverlay.pickerSelectFolderRect(layout.picker_card)),
        .picker_file_row => blk: {
            const l = StudioOverlay.pickerListRect(layout.picker_card, overlay.shortcutItems());
            break :blk .{ l.x + l.w * 0.5, l.y + picker_row_h * 0.5 };
        },
        .picker_close => centerOf(StudioOverlay.pickerCloseRect(layout.picker_card)),
        .export_submit => centerOf(StudioOverlay.exportSubmitRect(layout.export_card)),
    };
    const down = overlay.handlePointerDown(p[0], p[1], state);
    var act = down.action;
    switch (op) {
        .slice_drag => |t| {
            const q = sc0111Point(right_rect.?, t[1]);
            act = overlay.handlePointerMove(q[0], q[1], state).action;
            _ = overlay.handlePointerUp(q[0], q[1], state);
        },
        .scrub_drag => |t| {
            const q = sc0111Point(StudioOverlay.timelineScrubRect(layout.timeline_bar), t[1]);
            act = overlay.handlePointerMove(q[0], q[1], state).action;
            _ = overlay.handlePointerUp(q[0], q[1], state);
        },
        else => _ = overlay.handlePointerUp(p[0], p[1], state),
    }
    return act;
}

/// The left panel part `op` presses (T069), if any.
fn sc0111LeftPart(op: Sc0111Op) ?WidgetId {
    return switch (op) {
        .scalar_row => |k| WidgetId.at(.scalar_row, k),
        .time_row => |k| WidgetId.at(.time_row, k),
        .scan => .{ .kind = .scan_btn },
        .compare_hud => .{ .kind = .compare_hud_toggle },
        .compare_layout => |m| WidgetId.at(.compare_layout, @intFromBool(m == .side_by_side)),
        .compare_scale => |m| WidgetId.at(.compare_color_scale, @intFromBool(m == .per_layer)),
        .common_scalar => .{ .kind = .compare_common_scalar },
        .auto_space => .{ .kind = .compare_auto_space },
        .reset_offsets => .{ .kind = .compare_reset_offset },
        .layer_add_files => .{ .kind = .layer_add_files },
        .layer_add_folder => .{ .kind = .layer_add_folder },
        .layer_row => |pos| WidgetId.at(.layer_row, pos),
        .layer_eye => |pos| WidgetId.at(.layer_eye, pos),
        .layer_remove => |pos| WidgetId.at(.layer_remove, pos),
        .layer_repr => |r| WidgetId.at(.layer_repr, r.pos * representation_modes.len + std.mem.indexOfScalar(playback_controller.RepresentationMode, &representation_modes, r.mode).?),
        .layer_color_mode => |r| WidgetId.at(.layer_color_mode, r.pos * layer_color_modes.len + std.mem.indexOfScalar(layer_manager.LayerColorMode, &layer_color_modes, r.mode).?),
        .layer_tint => |r| WidgetId.at(.layer_tint_swatch, r.pos * layer_manager.studio_tint_palette.len + r.palette),
        .layer_opacity => |r| WidgetId.at(.layer_opacity, r.pos * layer_opacity_choices.len + r.k),
        .layer_nudge => |r| WidgetId.at(.layer_offset_nudge, r.pos * 2 + @as(usize, @intFromBool(r.dir > 0))),
        else => null,
    };
}

/// Whether the screen shows what `after` says once `op` was pressed.
fn sc0111After(overlay: *const StudioOverlay, after: Sc0111After) bool {
    return switch (after) {
        .nothing => true,
        .picker_open => overlay.isFilePickerOpen(),
        .picker_closed => !overlay.isFilePickerOpen(),
        // T068: drawn by the last build with no press.
        .variables_shown => t061CountKind(overlay, .scalar_row) > 0,
        .display_shown => t061CountKind(overlay, .repr) > 0,
        .layers_shown => t061CountKind(overlay, .layer_row) > 0,
        .export_modal_open => overlay.isExportModalOpen(),
        .fps_popup_open => overlay.isFpsPopupOpen(),
        .banner_closed => !overlay.banner_visible,
    };
}

fn sc0111ExpectAction(name: []const u8, want: UiAction, got: UiAction) !void {
    errdefer std.debug.print("SC-011-1 {s}: want {any}, got {any}\n", .{ name, want, got });
    try std.testing.expectEqual(std.meta.activeTag(want), std.meta.activeTag(got));
    switch (want) {
        .load_path => |w| try std.testing.expectEqualStrings(w, got.load_path),
        .folder_selected => |w| try std.testing.expectEqualStrings(w, got.folder_selected),
        // The track position is a float of the layout: compared like the 003 test.
        .set_slice_pos => |w| try std.testing.expectApproxEqAbs(w, got.set_slice_pos, 0.02),
        .export_media => |w| {
            try std.testing.expectEqual(w.settings, got.export_media.settings);
            try std.testing.expectEqualStrings(w.dir, got.export_media.dir);
            try std.testing.expectEqualStrings(w.file_name, got.export_media.file_name);
        },
        else => try std.testing.expectEqual(want, got),
    }
}

test "SC-011-1 baseline (T006): every overlay operation of table 1 returns the same UiAction" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    var seen: std.EnumSet(std.meta.Tag(UiAction)) = .empty;
    for (sc011_1_ops) |row| {
        var overlay = try sc0085Overlay(gpa, mf.data);
        defer overlay.deinit();
        const got = try sc0111Do(&overlay, sc0111State(), row.op);
        try sc0111ExpectAction(row.name, row.want, got);
        if (!sc0111After(&overlay, row.after)) {
            std.debug.print("SC-011-1 {s}: not {s}\n", .{ row.name, @tagName(row.after) });
            return error.TestUnexpectedResult;
        }
        seen.insert(std.meta.activeTag(row.want));
    }
    // Every action the overlay returns is in the table.
    var missing: std.EnumSet(std.meta.Tag(UiAction)) = .full;
    missing.remove(.save_snapshot);
    missing.remove(.export_video);
    // A menu command for the host (T067) is not an operation of table 1;
    // the T062 tests check the menu items.
    missing.remove(.command);
    // T068: ［レイヤー (N)］ is gone; no part returns `toggle_layer_panel`.
    missing.remove(.toggle_layer_panel);
    missing.setIntersection(seen.complement());
    var it = missing.iterator();
    while (it.next()) |tag| std.debug.print("SC-011-1: no row returns {s}\n", .{@tagName(tag)});
    try std.testing.expectEqual(@as(usize, 0), missing.count());
}

test "T017 placeholders: new snapshot fields default, one draw segment, Escape closes the top-most only" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    const state = testState(true, false, 10);
    try std.testing.expectEqual(UiSnapshotState.Activity.ready, state.activity);
    try std.testing.expectEqual(@as(?u32, null), state.memory_mb);
    try std.testing.expectEqualStrings("", state.gpu_name);
    try std.testing.expectEqual(ShellView{}, overlay.shellView());

    // The segments cover every vertex without gaps; only the parts of the
    // panels that scroll are clipped (T069 left, T070 right).
    const verts = try overlay.buildVertices(state);
    const segs = overlay.drawSegments();
    try std.testing.expect(segs.len >= 1);
    const shell_now = overlay.shellLayout(state);
    const left_clip = shell_layout.rectPx(shell_now, overlay.uiRegionRect(state, .left_viewport).?, state.ui_scale);
    const right_clip = shell_layout.rectPx(shell_now, overlay.uiRegionRect(state, .right_viewport).?, state.ui_scale);
    var next: u32 = 0;
    var clipped: usize = 0;
    for (segs) |seg| {
        try std.testing.expectEqual(next, seg.first_vertex);
        next += seg.vertex_count;
        if (seg.clip) |c| {
            try std.testing.expect(std.meta.eql(left_clip, c) or std.meta.eql(right_clip, c));
            clipped += 1;
        }
    }
    try std.testing.expectEqual(@as(u32, @intCast(verts.len)), next);
    try std.testing.expectEqual(@as(usize, 2), clipped);

    // Escape: FPS popup, then the folder picker over the export modal, then the modal.
    try std.testing.expect(!overlay.handleEscape());
    overlay.openExportModal(null);
    overlay.openFolderPicker();
    overlay.fps_popup_open = true;
    try std.testing.expect(overlay.handleEscape());
    try std.testing.expect(!overlay.isFpsPopupOpen() and overlay.isFilePickerOpen());
    try std.testing.expect(overlay.handleEscape());
    try std.testing.expect(!overlay.isFilePickerOpen() and overlay.isExportModalOpen());
    try std.testing.expect(overlay.handleEscape());
    try std.testing.expect(!overlay.isExportModalOpen());
    try std.testing.expect(!overlay.handleEscape());
    // The progress card stays; the result modal goes.
    overlay.beginExportProgress();
    try std.testing.expect(!overlay.handleEscape());
    try overlay.finishExportFailed("書き出し失敗");
    try std.testing.expect(overlay.handleEscape());
    try std.testing.expectEqual(ExportModalPhase.configuring, overlay.exportModalPhase());

    // Tabs follow the format kind.
    for (export_formats) |f| try std.testing.expectEqual(ExportTab.ofFormat(f).firstFormat().kind(), f.kind());
}

/// `segs` split `0..vertex_len` in order, with no gap, overlap or empty segment
/// (`data-model.md` 4.1).
fn expectSegmentsCover(segs: []const UiDrawSegment, vertex_len: usize) !void {
    try std.testing.expect(segs.len >= 1);
    var next: u32 = 0;
    for (segs) |seg| {
        try std.testing.expectEqual(next, seg.first_vertex);
        if (segs.len > 1) try std.testing.expect(seg.vertex_count > 0);
        next += seg.vertex_count;
    }
    try std.testing.expectEqual(@as(u32, @intCast(vertex_len)), next);
}

// FR-004 / FR-005 / `data-model.md` 4.1 (T038): the draw segments of a build.
// The vertices of the representative screens stay those of `sc0085_hash_*`
// (the SC-008-5 baseline test); here, a build that opens no clip is drawn as
// one `clip = null` segment of every vertex, as today.
test "T038: a build without clips is one clip = null segment of every vertex" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try sc0085Overlay(gpa, mf.data);
    defer overlay.deinit();
    const state = testState(true, false, 10);

    // The export HUD and the export progress card never clip.
    {
        const verts = try overlay.buildExportHudVertices(state, .{});
        try std.testing.expect(verts.len > 0);
        const segs = overlay.drawSegments();
        try std.testing.expectEqual(@as(usize, 1), segs.len);
        try std.testing.expectEqual(UiDrawSegment{ .first_vertex = 0, .vertex_count = @intCast(verts.len), .clip = null }, segs[0]);
    }
    // T088: the exporting screen also draws the panels under the scrim
    // (FR-009), and the panels are clipped to their viewports, so it is no
    // longer one segment. Its segments cover every vertex in order, and the
    // segment of the scrim and the card is not clipped.
    {
        const verts = try overlay.buildExportProgressVertices(state, .{ .frames_done = 3, .frames_total = 10, .stage = .frames });
        try std.testing.expect(verts.len > 0);
        const segs = overlay.drawSegments();
        try expectSegmentsCover(segs, verts.len);
        const scrim_at = t085ScrimStart(verts, design_tokens.dark.scrim) orelse return error.TestUnexpectedResult;
        const last = segs[segs.len - 1];
        try std.testing.expect(last.first_vertex <= scrim_at);
        try std.testing.expectEqual(@as(?shell_layout.PixelRect, null), last.clip);
        try std.testing.expectEqual(@as(u32, @intCast(verts.len)), last.first_vertex + last.vertex_count);
    }
    // A build of the screen: the segments cover every vertex, in order.
    {
        const verts = try overlay.buildVertices(state);
        try expectSegmentsCover(overlay.drawSegments(), verts.len);
    }
    // Vertices emitted by hand, no clip opened.
    {
        overlay.beginBuild(state);
        try overlay.emitQuad(0, 0, 10, 10, .{ 0, 0 }, .{ 1, 1 }, .{ 1, 1, 1, 1 }, .{ 0, 0, 0, 3 });
        try overlay.emitQuad(10, 0, 20, 10, .{ 0, 0 }, .{ 1, 1 }, .{ 1, 1, 1, 1 }, .{ 0, 0, 0, 3 });
        try overlay.finishSegments();
        const segs = overlay.drawSegments();
        try std.testing.expectEqual(@as(usize, 1), segs.len);
        try std.testing.expectEqual(UiDrawSegment{ .first_vertex = 0, .vertex_count = 12, .clip = null }, segs[0]);
    }
}

test "T038 (green in T040): a clip around panel contents splits the vertices without gap or overlap" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try sc0085Overlay(gpa, mf.data);
    defer overlay.deinit();
    const state = testState(true, false, 10);
    const white = [4]f32{ 1, 1, 1, 1 };
    const solid = [4]f32{ 0, 0, 0, 3 };
    const inner = shell_layout.PixelRect{ .x = 8, .y = 40, .w = 200, .h = 300 };

    // Panel back (6), contents clipped to the inner rect (12), an empty clip
    // (dropped), then a tooltip over everything (6).
    overlay.beginBuild(state);
    try overlay.emitQuad(0, 32, 216, 348, .{ 0, 0 }, .{ 1, 1 }, white, solid);
    try overlay.beginClip(inner);
    try overlay.emitQuad(8, 40, 208, 60, .{ 0, 0 }, .{ 1, 1 }, white, solid);
    try overlay.emitQuad(8, 330, 208, 360, .{ 0, 0 }, .{ 1, 1 }, white, solid);
    try overlay.endClip();
    try overlay.beginClip(inner);
    try overlay.endClip();
    try overlay.emitQuad(100, 100, 180, 120, .{ 0, 0 }, .{ 1, 1 }, white, solid);
    try overlay.finishSegments();

    const segs = overlay.drawSegments();
    try expectSegmentsCover(segs, overlay.vertices.items.len);
    try std.testing.expectEqual(@as(usize, 3), segs.len);
    try std.testing.expectEqual(UiDrawSegment{ .first_vertex = 0, .vertex_count = 6, .clip = null }, segs[0]);
    try std.testing.expectEqual(UiDrawSegment{ .first_vertex = 6, .vertex_count = 12, .clip = inner }, segs[1]);
    try std.testing.expectEqual(UiDrawSegment{ .first_vertex = 18, .vertex_count = 6, .clip = null }, segs[2]);

    // The next build starts over: no clip, one segment.
    const verts = try overlay.buildExportHudVertices(state, .{});
    try std.testing.expectEqual(@as(usize, 1), overlay.drawSegments().len);
    try std.testing.expectEqual(@as(u32, @intCast(verts.len)), overlay.drawSegments()[0].vertex_count);
}

// ---------------------------------------------------------------------------
// SC-011-2 (T060): the 12 sizes (logical 1280x720・800x600・960x540 × UI scale
// 1.0・1.25・1.5・2.0) × the scenes of `contracts/screen-layout.md` 8. In each:
// no part outside the window, no two parts of one layer overlapping, the
// visible part of the 3D view at least 320 × 240, the center of every pressable
// part of the top layer hits that part, every glyph corner on a whole physical
// pixel (UI-021), and the parts each scene must have are drawn.
//
// Decided here (the documents do not say):
// - Parts are the pressable parts a build draws (`DrawnPart`, recorded by
//   `emitControl` / `emitSlider` and by the new parts); cards and bars are not parts.
// - Overlap is checked between parts of the same `PartLayer` only: an open
//   menu, a card or a modal is meant to cover the layer below.
// - "Press" is a pointer move to the center (physical) and `hover_id`: a
//   press would change the scene. Only the top layer, Disabled parts skipped.
//   A part clipped by its segment is taken as part ∩ clip; a part clipped out
//   entirely is skipped.
// - The scenes with data have one layer and a 10-step timeline (3 layers for
//   `three_layers`); the panels are open unless the scene closes them.
//
// Red until the tasks that draw the parts: one test per green task (see
// `sc0112GreenIn`). The toast against the legend, the playback bar and the
// comparison table is T061's layout test.
// ---------------------------------------------------------------------------

const Sc0112Scene = enum {
    no_data,
    one_layer,
    three_layers,
    menu_file,
    menu_edit,
    menu_view,
    menu_help,
    export_still,
    export_animation,
    /// Video tab, MP4 with H.264: the codec note is shown.
    export_video_h264,
    /// 「その他」 size.
    export_custom_size,
    settings_card,
    help_card,
    /// The tip of the bottom-right-most 「?」, pressed to stay.
    tooltip,
    left_closed,
    right_closed,
    both_closed,
    toast_legend,
    toast_no_data,

    fn hasData(scene: Sc0112Scene) bool {
        return scene != .no_data and scene != .toast_no_data;
    }

    fn leftOpen(scene: Sc0112Scene) bool {
        return scene != .left_closed and scene != .both_closed;
    }

    fn rightOpen(scene: Sc0112Scene) bool {
        return scene != .right_closed and scene != .both_closed;
    }

    fn menu(scene: Sc0112Scene) ?menu_model.MenuId {
        return switch (scene) {
            .menu_file => .file,
            .menu_edit => .edit,
            .menu_view => .view,
            .menu_help => .help,
            else => null,
        };
    }

    fn isExport(scene: Sc0112Scene) bool {
        return switch (scene) {
            .export_still, .export_animation, .export_video_h264, .export_custom_size => true,
            else => false,
        };
    }
};

const sc0112_sizes = [_][2]u32{ .{ 1280, 720 }, .{ 800, 600 }, .{ 960, 540 } };
const sc0112_scales = [_]f32{ 1.0, 1.25, 1.5, 2.0 };

/// The task that draws the last part a scene needs.
const Sc0112Green = enum { t073, t077, t081, t092 };

/// Phase 8 draws the shell (T067–T073), Phase 9 the tips (T077), Phase 10 the
/// export modal (T081), Phase 12 the compact forms (T092): the playback bar
/// is compact when the visible part is narrower than 470 (800x600 and 960x540
/// with both panels open).
fn sc0112GreenIn(scene: Sc0112Scene, size: [2]u32) Sc0112Green {
    const shell = shell_layout.computeShell(.{
        .width_px = size[0],
        .height_px = size[1],
        .ui_scale = 1.0,
        .left_open = scene.leftOpen(),
        .right_open = scene.rightOpen(),
        .timeline_shown = scene.hasData(),
    });
    if (shell.toolbar_compact or (shell.timeline != null and shell.timeline_compact)) return .t092;
    if (scene == .tooltip) return .t077;
    if (scene.isExport()) return .t081;
    return .t073;
}

fn sc0112State(scene: Sc0112Scene, size: [2]u32, scale: f32) UiSnapshotState {
    var state = testState(scene.hasData(), false, if (scene.hasData()) 10 else 1);
    state.width = @intFromFloat(@round(@as(f32, @floatFromInt(size[0])) * scale));
    state.height = @intFromFloat(@round(@as(f32, @floatFromInt(size[1])) * scale));
    state.ui_scale = scale;
    state.toast_text = switch (scene) {
        .toast_legend => "画像保存完了: out.png",
        .toast_no_data => "読み込めませんでした: broken.vtu",
        else => null,
    };
    if (scene.hasData()) {
        const rows: []const LayerRowView = if (scene == .three_layers) &sc011_1_layer_rows else sc011_1_layer_rows[0..1];
        state.layers = rows;
        state.layer_count = rows.len;
    }
    return state;
}

/// Opens what `scene` shows on a fresh overlay (the tip is chosen after a build).
fn sc0112Open(overlay: *StudioOverlay, scene: Sc0112Scene) !void {
    overlay.record_parts = true;
    overlay.setLeftOpen(scene.leftOpen());
    overlay.setRightOpen(scene.rightOpen());
    if (scene.menu()) |m| {
        overlay.transient = .{ .menu = m };
        overlay.menu_state.open = m;
    }
    switch (scene) {
        .export_still => overlay.openExportModal(.still),
        .export_animation => {
            overlay.openExportModal(.animation);
            overlay.export_settings.setFormat(.apng);
        },
        .export_video_h264 => {
            overlay.openExportModal(.video);
            overlay.export_settings.setFormat(.mp4);
            try std.testing.expect(overlay.export_settings.setCodec(.h264));
        },
        .export_custom_size => {
            overlay.openExportModal(.still);
            overlay.export_settings.size_choice = .custom;
        },
        .settings_card => overlay.transient = .settings_card,
        .help_card => overlay.transient = .{ .help_card = .shortcuts },
        else => {},
    }
}

/// Logical rect of `part` left visible by its clip, or `null` when clipped out.
fn sc0112Visible(part: DrawnPart, scale: f32) ?Rect {
    const c = part.clip orelse return part.rect;
    const cx: f32 = @as(f32, @floatFromInt(c.x)) / scale;
    const cy: f32 = @as(f32, @floatFromInt(c.y)) / scale;
    const x0 = @max(part.rect.x, cx);
    const y0 = @max(part.rect.y, cy);
    const x1 = @min(part.rect.x + part.rect.w, cx + @as(f32, @floatFromInt(c.w)) / scale);
    const y1 = @min(part.rect.y + part.rect.h, cy + @as(f32, @floatFromInt(c.h)) / scale);
    if (x1 <= x0 or y1 <= y0) return null;
    return .{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 };
}

/// Failures printed by the SC-011-2 tests so far; the first 40 of a test are printed.
var sc0112_notes: usize = 0;

fn sc0112Note(comptime fmt: []const u8, args: anytype) void {
    if (sc0112_notes < 40) std.debug.print(fmt, args);
    sc0112_notes += 1;
}

fn sc0112Overlap(a: Rect, b: Rect) bool {
    const eps: f32 = 1e-3;
    return a.x + eps < b.x + b.w and b.x + eps < a.x + a.w and a.y + eps < b.y + b.h and b.y + eps < a.y + a.h;
}

/// Index of the drawn part whose rect is `r`.
fn sc0112FindPart(parts: []const DrawnPart, r: Rect) ?usize {
    for (parts, 0..) |p, i| {
        if (@abs(p.rect.x - r.x) < 1e-3 and @abs(p.rect.y - r.y) < 1e-3 and @abs(p.rect.w - r.w) < 1e-3 and @abs(p.rect.h - r.h) < 1e-3) return i;
    }
    return null;
}

/// Parts every scene must have, from sources other than the drawn list.
fn sc0112ExpectedControls(scene: Sc0112Scene, buf: []UiControl) []const UiControl {
    var n: usize = 0;
    const fixed = [_]UiControl{
        .{ .menu = .file },                .{ .menu = .edit },               .{ .menu = .view },           .{ .menu = .help },
        .{ .command = .open_file },        .{ .command = .export_media },    .{ .view = .fit_all },        .{ .view = .front },
        .{ .view = .top },                 .{ .view = .side },               .{ .view = .iso },            .{ .theme = .dark },
        .{ .theme = .light },              .{ .command = .open_settings },   .{ .command = .show_shortcuts }, .status_shortcuts,
    };
    for (fixed) |c| {
        buf[n] = c;
        n += 1;
    }
    if (scene.hasData() and scene.leftOpen()) {
        for ([_]UiControl{ .{ .section = .data }, .{ .section = .layers }, .{ .section = .variables } }) |c| {
            buf[n] = c;
            n += 1;
        }
    }
    if (scene.menu()) |m| {
        for (menu_model.items(m)) |item| {
            buf[n] = .{ .command = item.command };
            n += 1;
        }
    }
    return buf[0..n];
}

/// Bottom-right-most 「?」 drawn on the screen of `state`.
fn sc0112LastHelp(overlay: *const StudioOverlay, state: UiSnapshotState) ?help_texts.HelpTopic {
    var best: ?help_texts.HelpTopic = null;
    var best_key: f32 = -std.math.inf(f32);
    for (help_texts.all_topics) |topic| {
        const r = overlay.uiControlRect(state, .{ .help = topic }) orelse continue;
        const key = (r.x + r.w) + (r.y + r.h);
        if (key > best_key) {
            best_key = key;
            best = topic;
        }
    }
    return best;
}

/// Checks one scene at one size and scale; prints and counts each failure.
fn sc0112Check(gpa: std.mem.Allocator, font: []const u8, scene: Sc0112Scene, size: [2]u32, scale: f32) !usize {
    var overlay = try sc0085Overlay(gpa, font);
    defer overlay.deinit();
    try sc0112Open(&overlay, scene);
    const state = sc0112State(scene, size, scale);
    var fails: usize = 0;
    const tag = "SC-011-2";

    if (scene == .tooltip) {
        _ = try overlay.buildVertices(state);
        if (sc0112LastHelp(&overlay, state)) |topic| {
            overlay.transient = .tooltip_pinned;
            overlay.tooltip.pinned = topic;
        } else {
            sc0112Note("{s} {s} {d}x{d}@{d}: no 「?」 drawn\n", .{ tag, @tagName(scene), size[0], size[1], scale });
            fails += 1;
        }
    }
    const verts = try overlay.buildVertices(state);
    const parts = overlay.drawn_parts.items;
    const sw: f32 = @as(f32, @floatFromInt(state.width)) / scale;
    const sh: f32 = @as(f32, @floatFromInt(state.height)) / scale;

    // Glyph corners on whole physical pixels (UI-021).
    for (verts) |v| {
        if (v.params[3] != 1.0) continue;
        if (@round(v.pos_px[0]) != v.pos_px[0] or @round(v.pos_px[1]) != v.pos_px[1]) {
            sc0112Note("{s} {s} {d}x{d}@{d}: glyph at ({d}, {d})\n", .{ tag, @tagName(scene), size[0], size[1], scale, v.pos_px[0], v.pos_px[1] });
            fails += 1;
            break;
        }
    }

    // The visible part of the 3D view.
    const shell = shell_layout.computeShell(.{
        .width_px = state.width,
        .height_px = state.height,
        .ui_scale = scale,
        .left_open = overlay.shellView().left_open,
        .right_open = overlay.shellView().right_open,
        .timeline_shown = scene.hasData(),
    });
    if (shell.scene_visible.w < 320.0 or shell.scene_visible.h < 240.0) {
        sc0112Note("{s} {s} {d}x{d}@{d}: visible {d}x{d}\n", .{ tag, @tagName(scene), size[0], size[1], scale, shell.scene_visible.w, shell.scene_visible.h });
        fails += 1;
    }

    // The parts the scene must have.
    var want_buf: [48]UiControl = undefined;
    for (sc0112ExpectedControls(scene, &want_buf)) |c| {
        const r = overlay.uiControlRect(state, c) orelse {
            sc0112Note("{s} {s} {d}x{d}@{d}: no part for {any}\n", .{ tag, @tagName(scene), size[0], size[1], scale, c });
            fails += 1;
            continue;
        };
        if (sc0112FindPart(parts, r) == null) {
            sc0112Note("{s} {s} {d}x{d}@{d}: {any} not drawn\n", .{ tag, @tagName(scene), size[0], size[1], scale, c });
            fails += 1;
        }
    }
    if (parts.len == 0) {
        sc0112Note("{s} {s} {d}x{d}@{d}: no part drawn\n", .{ tag, @tagName(scene), size[0], size[1], scale });
        fails += 1;
    }

    var top: PartLayer = .shell;
    for (parts) |p| {
        if (@intFromEnum(p.layer) > @intFromEnum(top)) top = p.layer;
    }
    for (parts, 0..) |p, i| {
        const vis = sc0112Visible(p, scale) orelse continue;
        // Inside the window.
        if (vis.x < -1e-3 or vis.y < -1e-3 or vis.x + vis.w > sw + 1e-3 or vis.y + vis.h > sh + 1e-3) {
            sc0112Note("{s} {s} {d}x{d}@{d}: {s}[{d}] outside the window\n", .{ tag, @tagName(scene), size[0], size[1], scale, @tagName(p.id.kind), p.id.index });
            fails += 1;
        }
        // No overlap inside a layer.
        for (parts[i + 1 ..]) |q| {
            if (q.layer != p.layer) continue;
            const qv = sc0112Visible(q, scale) orelse continue;
            if (sc0112Overlap(vis, qv)) {
                sc0112Note("{s} {s} {d}x{d}@{d}: {s}[{d}] overlaps {s}[{d}]\n", .{ tag, @tagName(scene), size[0], size[1], scale, @tagName(p.id.kind), p.id.index, @tagName(q.id.kind), q.id.index });
                fails += 1;
            }
        }
    }
    // The center of each pressable part of the top layer hits it.
    for (parts) |p| {
        if (p.layer != top or p.disabled) continue;
        const vis = sc0112Visible(p, scale) orelse continue;
        const c = centerOf(vis);
        _ = overlay.handlePointerMove(c[0] * scale, c[1] * scale, state);
        if (!overlay.hover_id.eql(p.id)) {
            sc0112Note("{s} {s} {d}x{d}@{d}: center of {s}[{d}] hits {s}[{d}]\n", .{ tag, @tagName(scene), size[0], size[1], scale, @tagName(p.id.kind), p.id.index, @tagName(overlay.hover_id.kind), overlay.hover_id.index });
            fails += 1;
        }
    }
    return fails;
}

fn sc0112Run(green: Sc0112Green) !void {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var fails: usize = 0;
    var runs: usize = 0;
    sc0112_notes = 0;
    for (std.enums.values(Sc0112Scene)) |scene| {
        for (sc0112_sizes) |size| {
            if (sc0112GreenIn(scene, size) != green) continue;
            for (sc0112_scales) |scale| {
                fails += try sc0112Check(gpa, mf.data, scene, size, scale);
                runs += 1;
            }
        }
    }
    try std.testing.expect(runs > 0);
    try std.testing.expectEqual(@as(usize, 0), fails);
}

test "SC-011-2 (T060, green in T073): the shell scenes of the 12 sizes fit, do not overlap and hit" {
    try sc0112Run(.t073);
}

test "SC-011-2 (T060, green in T077): the tip of the bottom-right-most 「?」 in the 12 sizes" {
    try sc0112Run(.t077);
}

test "SC-011-2 (T060, green in T081): the export modal tabs in the 12 sizes" {
    try sc0112Run(.t081);
}

test "SC-011-2 (T060, green in T092): the scenes with the compact playback bar in the 12 sizes" {
    try sc0112Run(.t092);
}

test "SC-011-2 (T060, green in T092): below logical 800x600 the build does not fail and the four menus hit" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var fails: usize = 0;
    sc0112_notes = 0;
    for ([_][2]u32{ .{ 640, 480 }, .{ 480, 360 }, .{ 320, 240 } }) |size| {
        for ([_]f32{ 1.0, 2.0 }) |scale| {
            var overlay = try sc0085Overlay(gpa, mf.data);
            defer overlay.deinit();
            overlay.record_parts = true;
            const state = sc0112State(.one_layer, size, scale);
            _ = try overlay.buildVertices(state);
            for (std.enums.values(menu_model.MenuId)) |m| {
                const r = overlay.uiControlRect(state, .{ .menu = m }) orelse {
                    sc0112Note("SC-011-2 {d}x{d}@{d}: no menu {s}\n", .{ size[0], size[1], scale, @tagName(m) });
                    fails += 1;
                    continue;
                };
                const i = sc0112FindPart(overlay.drawn_parts.items, r) orelse {
                    sc0112Note("SC-011-2 {d}x{d}@{d}: menu {s} not drawn\n", .{ size[0], size[1], scale, @tagName(m) });
                    fails += 1;
                    continue;
                };
                const id = overlay.drawn_parts.items[i].id;
                const c = centerOf(r);
                _ = overlay.handlePointerMove(c[0] * scale, c[1] * scale, state);
                if (!overlay.hover_id.eql(id)) fails += 1;
            }
        }
    }
    try std.testing.expectEqual(@as(usize, 0), fails);
}

// ---------------------------------------------------------------------------
// T061: the layout of the new screen (FR-001, FR-004〜FR-010, FR-030,
// SC-011-8, `contracts/screen-layout.md` 1〜6). Regions come from
// `uiRegionRect` and parts from `DrawnPart`, so these tests do not read
// `Layout`. Each test names the task that makes it green; the status bar
// values are T085's, the compact forms T092's.
// ---------------------------------------------------------------------------

/// Whether the glyphs of `text` are drawn one after another (no other glyph
/// between them) among the glyphs whose top-left corner lies in `box`.
fn t061TextIn(overlay: *StudioOverlay, verts: []const UiVertex, box: Rect, text: []const u8, px: u16, tabular: bool) !bool {
    var got: [512][2]f32 = undefined;
    var n_got: usize = 0;
    // A glyph quad is 6 vertices whose 1st and 4th are its top-left corner.
    // Find the quads by that, not by multiples of 6: a 3-vertex triangle
    // drawn before shifts the quads in the stream.
    var i: usize = 0;
    while (i + 6 <= verts.len) {
        const v = verts[i];
        const quad_start = std.meta.eql(v.pos_px, verts[i + 3].pos_px) and std.meta.eql(v.uv, verts[i + 3].uv);
        if (!quad_start) {
            i += 1;
            continue;
        }
        i += 6;
        if (v.params[3] != 1.0 or !box.contains(v.pos_px[0], v.pos_px[1])) continue;
        if (n_got == got.len) break;
        got[n_got] = v.uv;
        n_got += 1;
    }
    var want: [128][2]f32 = undefined;
    var n_want: usize = 0;
    var idx: usize = 0;
    while (idx < text.len) {
        const gm = try overlay.atlas.getOrRasterize(nextUtf8Codepoint(text, &idx), px, tabular);
        if (gm.size_px[0] == 0 or gm.size_px[1] == 0) continue;
        if (n_want == want.len) return error.TestUnexpectedResult;
        want[n_want] = gm.uv_min;
        n_want += 1;
    }
    if (n_want == 0 or n_want > n_got) return false;
    var start: usize = 0;
    while (start + n_want <= n_got) : (start += 1) {
        var ok = true;
        for (0..n_want) |k| {
            if (got[start + k][0] != want[k][0] or got[start + k][1] != want[k][1]) {
                ok = false;
                break;
            }
        }
        if (ok) return true;
    }
    return false;
}

fn t061Region(overlay: *const StudioOverlay, state: UiSnapshotState, region: UiRegion) !Rect {
    return overlay.uiRegionRect(state, region) orelse {
        std.debug.print("T061: no region {any}\n", .{region});
        return error.TestUnexpectedResult;
    };
}

fn t061Near(want: f32, got: f32) !void {
    try std.testing.expectApproxEqAbs(want, got, 1e-3);
}

fn t061Inside(inner: Rect, outer: Rect) bool {
    const eps: f32 = 1e-3;
    return inner.x >= outer.x - eps and inner.y >= outer.y - eps and inner.x + inner.w <= outer.x + outer.w + eps and inner.y + inner.h <= outer.y + outer.h + eps;
}

fn t061Bottom(r: Rect) f32 {
    return r.y + r.h;
}

/// Drawn parts of `kind` in the last build.
fn t061CountKind(overlay: *const StudioOverlay, kind: WidgetKind) usize {
    var n: usize = 0;
    for (overlay.drawn_parts.items) |p| {
        if (p.id.kind == kind) n += 1;
    }
    return n;
}

const t061_scalars = [_]ScalarChoice{
    .{ .domain = .point, .name = "temperature" }, .{ .domain = .cell, .name = "pressure" },
    .{ .domain = .point, .name = "velocity_x" },  .{ .domain = .point, .name = "velocity_y" },
    .{ .domain = .point, .name = "velocity_z" },  .{ .domain = .cell, .name = "density" },
    .{ .domain = .point, .name = "vorticity" },   .{ .domain = .cell, .name = "q_criterion" },
    .{ .domain = .point, .name = "enthalpy" },    .{ .domain = .cell, .name = "mach" },
};
const t061_axes = [_]TimeAxisChoice{
    .{ .kind = .pvd_timestep, .name = "timestep" },
    .{ .kind = .sequence_index, .name = "sequence_index" },
    .{ .kind = .pvd_timestep, .name = "physical_time" },
};

/// Three layers (the first active), ten scalars, three time variables, a timeline.
fn t061FullState(w: u32, h: u32) UiSnapshotState {
    var state = testState(true, false, 10);
    state.width = w;
    state.height = h;
    state.toast_text = null;
    state.layers = &sc011_1_layer_rows;
    state.layer_count = sc011_1_layer_rows.len;
    state.scalar_choices = &t061_scalars;
    state.active_scalar_idx = 1;
    state.time_axis_choices = &t061_axes;
    state.time_sources_scanned = true;
    state.comparison.show_compare_hud = true;
    return state;
}

fn t061Overlay(gpa: std.mem.Allocator, font: []const u8) !StudioOverlay {
    var overlay = try sc0085Overlay(gpa, font);
    overlay.record_parts = true;
    return overlay;
}

test "shellLayout builds ShellInput from the state and the overlay's panels (gui T065)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    var state = testState(true, false, 10);
    state.width = 1920;
    state.height = 1080;
    state.ui_scale = 1.5;
    overlay.setLeftOpen(false);
    try std.testing.expectEqual(shell_layout.computeShell(.{ .width_px = 1920, .height_px = 1080, .ui_scale = 1.5, .left_open = false, .right_open = true, .timeline_shown = true }), overlay.shellLayout(state));
    // One step or no data: no playback bar.
    state.total_steps = 1;
    try std.testing.expect(overlay.shellLayout(state).timeline == null);
    state.total_steps = 10;
    state.has_dataset = false;
    try std.testing.expect(overlay.shellLayout(state).timeline == null);
}

test "T061 (green in T066): regions from the top, menu bar 28, toolbar 44, status bar 24; only the left panel moves the scene" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try t061Overlay(gpa, mf.data);
    defer overlay.deinit();

    for ([_][2]u32{ .{ 1280, 720 }, .{ 800, 600 }, .{ 960, 540 } }) |size| {
        for ([_]f32{ 1.0, 1.5 }) |scale| {
            var state = testState(true, false, 10);
            state.width = @intFromFloat(@as(f32, @floatFromInt(size[0])) * scale);
            state.height = @intFromFloat(@as(f32, @floatFromInt(size[1])) * scale);
            state.ui_scale = scale;
            for ([_][2]bool{ .{ true, true }, .{ false, true }, .{ true, false }, .{ false, false } }) |open| {
                overlay.setLeftOpen(open[0]);
                overlay.setRightOpen(open[1]);
                _ = try overlay.buildVertices(state);
                const shell = shell_layout.computeShell(.{
                    .width_px = state.width,
                    .height_px = state.height,
                    .ui_scale = scale,
                    .left_open = open[0],
                    .right_open = open[1],
                    .timeline_shown = true,
                });
                const menu_bar = try t061Region(&overlay, state, .menu_bar);
                const toolbar = try t061Region(&overlay, state, .toolbar);
                const status = try t061Region(&overlay, state, .status_bar);
                const scene = try t061Region(&overlay, state, .scene);
                const visible = try t061Region(&overlay, state, .scene_visible);
                try std.testing.expectEqual(shell.menu_bar, menu_bar);
                try std.testing.expectEqual(shell.toolbar, toolbar);
                try std.testing.expectEqual(shell.status_bar, status);
                try std.testing.expectEqual(shell.scene, scene);
                try std.testing.expectEqual(shell.scene_visible, visible);
                try t061Near(0.0, menu_bar.y);
                try t061Near(28.0, menu_bar.h);
                try t061Near(28.0, toolbar.y);
                try t061Near(44.0, toolbar.h);
                try t061Near(72.0, scene.y);
                try t061Near(24.0, status.h);
                try t061Near(@as(f32, @floatFromInt(size[1])), t061Bottom(status));
                try t061Near(status.y, t061Bottom(scene));
                try std.testing.expectEqual(open[0], overlay.uiRegionRect(state, .left_panel) != null);
                try std.testing.expectEqual(open[1], overlay.uiRegionRect(state, .right_panel) != null);
                if (overlay.uiRegionRect(state, .left_panel)) |left| {
                    try std.testing.expectEqual(shell.left_panel.?, left);
                    try t061Near(left.x + left.w, scene.x);
                } else try t061Near(0.0, scene.x);
                if (overlay.uiRegionRect(state, .right_panel)) |right| {
                    // Over the right end of the scene, which keeps its size.
                    try std.testing.expectEqual(shell.right_panel.?, right);
                    try t061Near(scene.x + scene.w, right.x + right.w);
                    try t061Near(right.x, visible.x + visible.w);
                    try t061Near(scene.y, right.y);
                    try t061Near(scene.h, right.h);
                } else try std.testing.expectEqual(scene, visible);
            }
        }
    }
    // 1280x720 with both panels: `contracts/screen-layout.md` 2.2.
    overlay.setLeftOpen(true);
    overlay.setRightOpen(true);
    const state = testState(true, false, 10);
    _ = try overlay.buildVertices(state);
    try std.testing.expectEqual(Rect{ .x = 260, .y = 72, .w = 1020, .h = 624 }, try t061Region(&overlay, state, .scene));
    try std.testing.expectEqual(Rect{ .x = 260, .y = 72, .w = 760, .h = 624 }, try t061Region(&overlay, state, .scene_visible));
    // Closing the right panel widens only the visible part.
    overlay.setRightOpen(false);
    try std.testing.expectEqual(Rect{ .x = 260, .y = 72, .w = 1020, .h = 624 }, try t061Region(&overlay, state, .scene));
    overlay.setLeftOpen(false);
    try std.testing.expectEqual(Rect{ .x = 0, .y = 72, .w = 1280, .h = 624 }, try t061Region(&overlay, state, .scene));
}

test "runKeyCommand: a key runs its menu item, nothing while the item is Disabled (T074 helper)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    const empty = testState(false, false, 1);
    // Without data: 「書き出し…」 and 「視点を初期に戻す」 are Disabled.
    try std.testing.expectEqual(UiAction.none, overlay.runKeyCommand(.export_media, empty));
    try std.testing.expect(!overlay.isExportModalOpen());
    try std.testing.expectEqual(UiAction.none, overlay.runKeyCommand(.reset_view, empty));
    // Nothing to undo without the removal toast.
    var state = testState(true, false, 10);
    state.toast_undo = false;
    try std.testing.expectEqual(UiAction.none, overlay.runKeyCommand(.undo_layer_removal, state));
    state.toast_undo = true;
    try std.testing.expectEqual(UiAction.undo_layer_change, overlay.runKeyCommand(.undo_layer_removal, state));
    try std.testing.expectEqual(UiAction{ .command = .reset_view }, overlay.runKeyCommand(.reset_view, state));
    // Ctrl+B has no menu item and is never Disabled.
    try std.testing.expectEqual(UiAction.none, overlay.runKeyCommand(.toggle_side_panels, empty));
    try std.testing.expect(!overlay.shellView().left_open and !overlay.shellView().right_open);
    // An open menu closes.
    overlay.openMenu(.file);
    try std.testing.expectEqual(UiAction.open_file, overlay.runKeyCommand(.open_file, state));
    try std.testing.expect(overlay.menu_state.open == null);
}

test "T061 (green in T069): the left panel, three sections open by default with all their contents, closed by the triangles" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try t061Overlay(gpa, mf.data);
    defer overlay.deinit();

    const state = t061FullState(1280, 720);
    try std.testing.expectEqual([3]bool{ true, true, true }, overlay.panel_scroll.left_sections);
    const verts = try overlay.buildVertices(state);
    const left = try t061Region(&overlay, state, .left_panel);

    // Headings top to bottom, 28 high, each with its triangle.
    var prev_bottom: f32 = left.y;
    for (0..3) |i| {
        const head = try t061Region(&overlay, state, .{ .left_section_header = @intCast(i) });
        try t061Near(28.0, head.h);
        try std.testing.expect(head.y >= prev_bottom - 1e-3);
        // The headings are in the scrolled column; they reach the panel by
        // scrolling (contracts/screen-layout.md 3.1).
        try std.testing.expect(t061Inside(head, try t061Region(&overlay, state, .left_content)));
        const body = try t061Region(&overlay, state, .{ .left_section_body = @intCast(i) });
        try std.testing.expect(body.y >= head.y + head.h - 1e-3);
        prev_bottom = t061Bottom(body);
    }
    const controls = [_]UiControl{ .{ .section = .data }, .{ .section = .layers }, .{ .section = .variables } };
    for (controls, 0..) |c, i| {
        const tri = overlay.uiControlRect(state, c) orelse return error.TestUnexpectedResult;
        try std.testing.expect(t061Inside(tri, try t061Region(&overlay, state, .{ .left_section_header = @intCast(i) })));
    }
    try std.testing.expect(try t061TextIn(&overlay, verts, try t061Region(&overlay, state, .{ .left_section_header = 1 }), "レイヤー (3)", 13, false) or
        try t061TextIn(&overlay, verts, try t061Region(&overlay, state, .{ .left_section_header = 1 }), "レイヤー (3)", 12, false));

    // 「データ」: name, vertices, cells, and with two layers or more the step and time.
    const data = try t061Region(&overlay, state, .{ .left_section_body = 0 });
    try std.testing.expect(try t061TextIn(&overlay, verts, data, state.dataset_label, 12, false) or try t061TextIn(&overlay, verts, data, state.dataset_label, 14, false));
    try std.testing.expect(try t061TextIn(&overlay, verts, data, "頂点: 12450", 12, true));
    try std.testing.expect(try t061TextIn(&overlay, verts, data, "セル: 8300", 12, true));
    var step_buf: [96]u8 = undefined;
    try std.testing.expect(try t061TextIn(&overlay, verts, data, activeLayerStepLine(&step_buf, state).?, 12, true));

    // 「レイヤー (N)」: add buttons, rows, the active row's details, comparison.
    const content = try t061Region(&overlay, state, .left_content);
    try std.testing.expectEqual(@as(usize, 1), t061CountKind(&overlay, .layer_add_files));
    try std.testing.expectEqual(@as(usize, 1), t061CountKind(&overlay, .layer_add_folder));
    try std.testing.expectEqual(@as(usize, 3), t061CountKind(&overlay, .layer_row));
    try std.testing.expectEqual(@as(usize, 3), t061CountKind(&overlay, .layer_eye));
    try std.testing.expectEqual(@as(usize, 3), t061CountKind(&overlay, .layer_remove));
    try std.testing.expectEqual(@as(usize, 4), t061CountKind(&overlay, .layer_repr));
    try std.testing.expectEqual(@as(usize, 2), t061CountKind(&overlay, .layer_color_mode));
    try std.testing.expectEqual(layer_manager.studio_tint_palette.len, t061CountKind(&overlay, .layer_tint_swatch));
    try std.testing.expectEqual(@as(usize, 4), t061CountKind(&overlay, .layer_opacity));
    try std.testing.expectEqual(@as(usize, 2), t061CountKind(&overlay, .layer_offset_nudge));
    try std.testing.expectEqual(@as(usize, 2), t061CountKind(&overlay, .compare_layout));
    try std.testing.expectEqual(@as(usize, 2), t061CountKind(&overlay, .compare_color_scale));
    try std.testing.expectEqual(@as(usize, 1), t061CountKind(&overlay, .compare_hud_toggle));
    try std.testing.expectEqual(@as(usize, 1), t061CountKind(&overlay, .compare_common_scalar));
    try std.testing.expectEqual(@as(usize, 1), t061CountKind(&overlay, .compare_auto_space));
    try std.testing.expectEqual(@as(usize, 1), t061CountKind(&overlay, .compare_reset_offset));
    // 「変数」: every scalar (no 6-row cut) and time variable, and the scan button.
    try std.testing.expectEqual(1 + t061_scalars.len, t061CountKind(&overlay, .scalar_row));
    try std.testing.expectEqual(t061_axes.len, t061CountKind(&overlay, .time_row));
    try std.testing.expectEqual(@as(usize, 1), t061CountKind(&overlay, .scan_btn));
    // Every part of the panel in its column, clipped to the inside of the panel.
    const viewport = try t061Region(&overlay, state, .left_viewport);
    const clip = shell_layout.rectPx(shell_layout.computeShell(.{ .width_px = state.width, .height_px = state.height, .ui_scale = 1.0, .timeline_shown = true }), viewport, 1.0);
    var in_panel: usize = 0;
    for (overlay.drawn_parts.items) |p| {
        // T073 (the team's answer, 2026-12-14): parts below the panel (the
        // status bar) are not the panel's, so they are left out too.
        if (p.rect.x + p.rect.w <= left.x or p.rect.x >= left.x + left.w or p.rect.y < left.y or p.rect.y >= left.y + left.h) continue;
        in_panel += 1;
        try std.testing.expect(p.rect.x >= content.x - 1e-3 and p.rect.x + p.rect.w <= content.x + content.w + 1e-3);
        try std.testing.expectEqual(@as(?shell_layout.PixelRect, clip), p.clip);
    }
    try std.testing.expect(in_panel > 30);

    // The triangle closes its section and opens it again.
    const tri = overlay.uiControlRect(state, .{ .section = .layers }).?;
    const c = centerOf(tri);
    _ = overlay.handlePointerDown(c[0], c[1], state);
    _ = overlay.handlePointerUp(c[0], c[1], state);
    try std.testing.expectEqual([3]bool{ true, false, true }, overlay.panel_scroll.left_sections);
    _ = try overlay.buildVertices(state);
    try std.testing.expect(overlay.uiRegionRect(state, .{ .left_section_body = 1 }) == null);
    try std.testing.expectEqual(@as(usize, 0), t061CountKind(&overlay, .layer_row));
    _ = overlay.handlePointerDown(c[0], c[1], state);
    _ = overlay.handlePointerUp(c[0], c[1], state);
    try std.testing.expectEqual([3]bool{ true, true, true }, overlay.panel_scroll.left_sections);
}

test "T061 (green in T069): without data the left panel shows one sentence and no section" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try t061Overlay(gpa, mf.data);
    defer overlay.deinit();

    const state = testState(false, false, 1);
    const verts = try overlay.buildVertices(state);
    const note = try t061Region(&overlay, state, .left_no_data);
    try std.testing.expect(t061Inside(note, try t061Region(&overlay, state, .left_panel)));
    try std.testing.expect(try t061TextIn(&overlay, verts, note, "3D データを読み込むと、ここにデータの中身が表示されます。", 12, false));
    for (0..3) |i| try std.testing.expect(overlay.uiRegionRect(state, .{ .left_section_header = @intCast(i) }) == null);
}

test "T061 (green in T070): the right panel, four sections over the 3D view with the card shadow, Disabled without data" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try t061Overlay(gpa, mf.data);
    defer overlay.deinit();

    const state = t061FullState(1280, 720);
    const verts = try overlay.buildVertices(state);
    const right = try t061Region(&overlay, state, .right_panel);
    var prev_bottom: f32 = right.y;
    var sections: [4]Rect = undefined;
    for (0..4) |i| {
        sections[i] = try t061Region(&overlay, state, .{ .right_section = @intCast(i) });
        try std.testing.expect(sections[i].y >= prev_bottom - 1e-3);
        try std.testing.expect(sections[i].x >= right.x and sections[i].x + sections[i].w <= right.x + right.w + 1e-3);
        prev_bottom = t061Bottom(sections[i]);
    }
    // 表示モード 4, 点と線 2 sliders, 断面 3 axes and the position slider.
    var repr: usize = 0;
    var sliders: usize = 0;
    var axes: usize = 0;
    var track: usize = 0;
    for (overlay.drawn_parts.items) |p| {
        switch (p.id.kind) {
            .repr => {
                repr += 1;
                try std.testing.expect(t061Inside(p.rect, sections[0]));
            },
            .point_slider, .line_slider => {
                sliders += 1;
                try std.testing.expect(t061Inside(p.rect, sections[1]));
            },
            .slice_axis => {
                axes += 1;
                try std.testing.expect(t061Inside(p.rect, sections[2]));
            },
            .slice_track => {
                track += 1;
                try std.testing.expect(t061Inside(p.rect, sections[2]));
            },
            else => {},
        }
    }
    try std.testing.expectEqual(@as(usize, 4), repr);
    try std.testing.expectEqual(@as(usize, 2), sliders);
    try std.testing.expectEqual(@as(usize, 3), axes);
    try std.testing.expectEqual(@as(usize, 1), track);
    // カラーマップ: the scalar name.
    try std.testing.expect(try t061TextIn(&overlay, verts, sections[3], "pressure", 12, false) or try t061TextIn(&overlay, verts, sections[3], "pressure", 13, false));
    // The card shadow (UI-005) along the panel.
    var shadow = false;
    for (verts) |v| {
        if (v.params[3] == mode_shadow and grow(right, 24.0, 24.0).contains(v.pos_px[0], v.pos_px[1]) and v.pos_px[0] < right.x + right.w * 0.5) shadow = true;
    }
    try std.testing.expect(shadow);

    // Without data every control of the panel is Disabled (UI-004).
    const empty = testState(false, false, 1);
    _ = try overlay.buildVertices(empty);
    const right0 = try t061Region(&overlay, empty, .right_panel);
    var n: usize = 0;
    for (overlay.drawn_parts.items) |p| {
        if (!t061Inside(p.rect, right0)) continue;
        n += 1;
        try std.testing.expect(p.disabled);
    }
    try std.testing.expect(n >= 9);
}

test "T061 (green in T070): the wheel scrolls the panel under the pointer up to contents minus visible height; elsewhere it is the camera's" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try t061Overlay(gpa, mf.data);
    defer overlay.deinit();

    const state = t061FullState(800, 600);
    _ = try overlay.buildVertices(state);
    const view = try t061Region(&overlay, state, .left_viewport);
    const content = try t061Region(&overlay, state, .left_content);
    const max_left = content.h - view.h;
    try std.testing.expect(max_left > 0.0);
    const lc = centerOf(view);
    var reached = [2]bool{ false, false };
    for ([_]f32{ 1000.0, -1000.0, 1000.0 }) |d| {
        try std.testing.expect(overlay.handleScroll(lc[0], lc[1], d, state));
        const off = overlay.panel_scroll.left_offset;
        if (@abs(off) < 1e-3) reached[0] = true else {
            try t061Near(max_left, off);
            reached[1] = true;
        }
    }
    try std.testing.expect(reached[0] and reached[1]);
    try std.testing.expectEqual(@as(f32, 0.0), overlay.panel_scroll.right_offset);

    // The right panel scrolls on its own, within its bounds.
    const rview = try t061Region(&overlay, state, .right_viewport);
    const rcontent = try t061Region(&overlay, state, .right_content);
    const rc = centerOf(rview);
    for ([_]f32{ -1000.0, 1000.0 }) |d| {
        try std.testing.expect(overlay.handleScroll(rc[0], rc[1], d, state));
        try std.testing.expect(overlay.panel_scroll.right_offset >= 0.0 and overlay.panel_scroll.right_offset <= @max(0.0, rcontent.h - rview.h) + 1e-3);
    }
    // Over the visible 3D view: not the UI's (the camera zooms).
    const vc = centerOf(try t061Region(&overlay, state, .scene_visible));
    try std.testing.expect(!overlay.handleScroll(vc[0], vc[1], 1.0, state));
}

test "T061 (green in T071): the parts over the 3D view sit in its visible part, clear of the right panel" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try t061Overlay(gpa, mf.data);
    defer overlay.deinit();
    try overlay.showExportBanner("/data/exports/p3_export_frames", .ffmpeg_not_found);

    for ([_]bool{ true, false }) |right_open| {
        overlay.setRightOpen(right_open);
        var state = t061FullState(1280, 720);
        state.toast_text = "画像保存完了: out.png";
        _ = try overlay.buildVertices(state);
        const vis = try t061Region(&overlay, state, .scene_visible);
        const gizmo = try t061Region(&overlay, state, .gizmo);
        const table = try t061Region(&overlay, state, .compare_table);
        const legend = try t061Region(&overlay, state, .legend);
        const toast = try t061Region(&overlay, state, .toast);
        const banner = try t061Region(&overlay, state, .banner);
        const timeline = try t061Region(&overlay, state, .timeline);
        // Gizmo top right, 16 in; the table 14 below it.
        try std.testing.expectEqual(Rect{ .x = vis.x + vis.w - 16 - 96, .y = vis.y + 16, .w = 96, .h = 96 }, gizmo);
        try t061Near(t061Bottom(gizmo) + 14.0, table.y);
        try t061Near(@min(252.0, vis.w - 32.0), table.w);
        // Legend bottom right, 10 above the playback bar; the toast 8 above the legend.
        try t061Near(180.0, legend.w);
        try t061Near(56.0, legend.h);
        try t061Near(timeline.y - 10.0, t061Bottom(legend));
        try t061Near(@min(460.0, @max(220.0, vis.w - 64.0)), toast.w);
        try t061Near(34.0, toast.h);
        try t061Near(vis.x + vis.w * 0.5, toast.x + toast.w * 0.5);
        try t061Near(legend.y - 8.0, t061Bottom(toast));
        try t061Near(toast.y - 8.0, t061Bottom(banner));
        const over = [_]Rect{ gizmo, table, legend, toast, banner, timeline };
        for (over, 0..) |r, i| {
            try std.testing.expect(t061Inside(r, vis));
            for (over[i + 1 ..]) |q| try std.testing.expect(!sc0112Overlap(r, q));
        }
    }

    // Side by side: the pane labels stay in the visible part, clear of the gizmo, the table and the legend.
    overlay.setRightOpen(true);
    var sbs = t061FullState(1280, 720);
    sbs.layers = sc011_1_layer_rows[0..2];
    sbs.layer_count = 2;
    sbs.comparison.layout = .side_by_side;
    _ = try overlay.buildVertices(sbs);
    const vis = try t061Region(&overlay, sbs, .scene_visible);
    for (0..2) |i| {
        const label = try t061Region(&overlay, sbs, .{ .pane_label = @intCast(i) });
        try std.testing.expect(t061Inside(label, vis));
        for ([_]UiRegion{ .gizmo, .compare_table, .legend }) |r| {
            if (overlay.uiRegionRect(sbs, r)) |q| try std.testing.expect(!sc0112Overlap(label, q));
        }
    }

    // Legend off, playback bar shown: the toast's top is 44 above the bar's top, as today.
    overlay.shell_view.show_colorbar = false;
    var no_legend = t061FullState(1280, 720);
    no_legend.toast_text = "画像保存完了: out.png";
    _ = try overlay.buildVertices(no_legend);
    try std.testing.expect(overlay.uiRegionRect(no_legend, .legend) == null);
    try t061Near((try t061Region(&overlay, no_legend, .timeline)).y - 44.0, (try t061Region(&overlay, no_legend, .toast)).y);
    overlay.shell_view.show_colorbar = true;

    // Without the legend and the playback bar the toast is 56 above the bottom of the visible part.
    var empty = testState(false, false, 1);
    empty.toast_text = "読み込めませんでした: broken.vtu";
    _ = try overlay.buildVertices(empty);
    const vis0 = try t061Region(&overlay, empty, .scene_visible);
    const toast0 = try t061Region(&overlay, empty, .toast);
    try std.testing.expect(overlay.uiRegionRect(empty, .legend) == null);
    try t061Near(t061Bottom(vis0) - 56.0, toast0.y);
    try t061Near(vis0.x + vis0.w * 0.5, toast0.x + toast0.w * 0.5);
}

test "T061 (green in T092): 320 x 504 with three layers, the gizmo, the table, the toast, the legend and the compact playback bar do not overlap" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try t061Overlay(gpa, mf.data);
    defer overlay.deinit();

    var state = t061FullState(800, 600);
    state.toast_text = "画像保存完了: out.png";
    _ = try overlay.buildVertices(state);
    const vis = try t061Region(&overlay, state, .scene_visible);
    try std.testing.expectEqual(@as(f32, 320.0), vis.w);
    try std.testing.expectEqual(@as(f32, 504.0), vis.h);
    const order = [_]UiRegion{ .gizmo, .compare_table, .toast, .legend, .timeline };
    var prev_bottom: f32 = vis.y;
    for (order) |region| {
        const r = try t061Region(&overlay, state, region);
        try std.testing.expect(t061Inside(r, vis));
        try std.testing.expect(r.y >= prev_bottom - 1e-3);
        prev_bottom = t061Bottom(r);
    }
    try t061Near(88.0, (try t061Region(&overlay, state, .timeline)).h);
}

test "T061 (green in T071): without data the guide sits in the middle of the visible part with the 13 readable extensions" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try t061Overlay(gpa, mf.data);
    defer overlay.deinit();

    for ([_][2]u32{ .{ 1280, 720 }, .{ 800, 600 } }) |size| {
        var state = testState(false, false, 1);
        state.width = size[0];
        state.height = size[1];
        state.toast_text = null;
        const verts = try overlay.buildVertices(state);
        const vis = try t061Region(&overlay, state, .scene_visible);
        const guide = try t061Region(&overlay, state, .welcome);
        try std.testing.expect(t061Inside(guide, vis));
        try std.testing.expectApproxEqAbs(vis.x + vis.w * 0.5, guide.x + guide.w * 0.5, 0.5);
        try std.testing.expectApproxEqAbs(vis.y + vis.h * 0.5, guide.y + guide.h * 0.5, 0.5);
        try std.testing.expect(try t061TextIn(&overlay, verts, try t061Region(&overlay, state, .welcome_heading), "ここに 3D データや ZIP をドラッグ＆ドロップ", 18, false));
        try std.testing.expect(try t061TextIn(&overlay, verts, try t061Region(&overlay, state, .welcome_note), "または「ファイル」>「開く」から選択", 14, false));
        const exts = [_][]const u8{ ".vtk", ".vtu", ".vtp", ".vti", ".vts", ".vtr", ".csv", ".pvd", ".zip", ".tar", ".tar.gz", ".tgz", ".gz" };
        for (exts, 0..) |ext, i| {
            const badge = try t061Region(&overlay, state, .{ .welcome_badge = @intCast(i) });
            try std.testing.expect(t061Inside(badge, guide));
            try t061Near(24.0, badge.h);
            try std.testing.expect(try t061TextIn(&overlay, verts, badge, ext, 12, false));
        }
        try std.testing.expect(overlay.uiRegionRect(state, .{ .welcome_badge = exts.len }) == null);
    }
}

test "T061 (green in T073): the status bar, four items from the left with 16 between, ［ショートカット］ a button" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try t061Overlay(gpa, mf.data);
    defer overlay.deinit();

    const state = testState(true, false, 10);
    const verts = try overlay.buildVertices(state);
    const bar = try t061Region(&overlay, state, .status_bar);
    var prev_right: ?f32 = null;
    for (0..4) |i| {
        const item = try t061Region(&overlay, state, .{ .status_item = @intCast(i) });
        try std.testing.expect(t061Inside(item, bar));
        if (prev_right) |pr| try std.testing.expect(item.x >= pr + 16.0 - 1e-3);
        prev_right = item.x + item.w;
    }
    const button = try t061Region(&overlay, state, .{ .status_item = 3 });
    try std.testing.expectEqual(button, overlay.uiControlRect(state, .status_shortcuts).?);
    try std.testing.expect(try t061TextIn(&overlay, verts, button, "ショートカット", 12, false));
}

test "T061 (green in T072): the playback bar at the bottom of the visible part with today's parts, the FPS popup right above ［fps］" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try t061Overlay(gpa, mf.data);
    defer overlay.deinit();

    var state = testState(true, false, 10);
    state.toast_text = null;
    for ([_]bool{ true, false }) |right_open| {
        overlay.setRightOpen(right_open);
        _ = try overlay.buildVertices(state);
        const vis = try t061Region(&overlay, state, .scene_visible);
        const bar = try t061Region(&overlay, state, .timeline);
        const w = @max(288.0, @min(720.0, vis.w - 32.0));
        try std.testing.expectEqual(Rect{ .x = vis.x + (vis.w - w) * 0.5, .y = t061Bottom(vis) - 14.0 - 68.0, .w = w, .h = 68.0 }, bar);
        try std.testing.expectEqual(@as(usize, 5), t061CountKind(&overlay, .timeline_btn));
        try std.testing.expectEqual(@as(usize, 1), t061CountKind(&overlay, .timeline_scrub));
        for (overlay.drawn_parts.items) |p| {
            if (p.id.kind == .timeline_btn or p.id.kind == .timeline_scrub) try std.testing.expect(t061Inside(p.rect, bar));
        }
    }
    overlay.transient = .fps_popup;
    overlay.fps_popup_open = true;
    _ = try overlay.buildVertices(state);
    const popup = try t061Region(&overlay, state, .fps_popup);
    var fps_btn: ?Rect = null;
    for (overlay.drawn_parts.items) |p| {
        if (p.id.kind == .timeline_btn and p.id.index == 4) fps_btn = p.rect;
    }
    const fb = fps_btn orelse return error.TestUnexpectedResult;
    try std.testing.expect(t061Bottom(popup) <= fb.y + 1e-3);
    try std.testing.expect(popup.x <= fb.x + fb.w * 0.5 and fb.x + fb.w * 0.5 <= popup.x + popup.w);
}

test "T061 (green in T073): the new parts take the hover State Layer and the light theme (FR-030)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try t061Overlay(gpa, mf.data);
    defer overlay.deinit();

    var state = testState(true, false, 10);
    state.toast_text = null;
    const plain = try gpa.dupe(UiVertex, try overlay.buildVertices(state));
    defer gpa.free(plain);
    const parts = [_]UiControl{
        .{ .menu = .file },         .{ .menu = .edit },              .{ .menu = .view },        .{ .menu = .help },
        .{ .command = .open_settings }, .{ .command = .show_shortcuts }, .status_shortcuts, .{ .section = .data },
        .{ .section = .layers },    .{ .section = .variables },
    };
    for (parts) |c| {
        const r = overlay.uiControlRect(state, c) orelse return error.TestUnexpectedResult;
        const p = centerOf(r);
        try std.testing.expect(overlay.handlePointerMove(p[0], p[1], state).visual_changed);
        const hovered = try overlay.buildVertices(state);
        // T073 (the team's answer, 2026-12-14): the part is drawn — any
        // vertex in it, whatever its mode. ［設定］ and ［ヘルプ］ are icons
        // only (FR-003, T068), drawn as anti-aliased strokes (mode 4), with
        // neither solid quads nor glyphs. The hover change is checked below.
        var in_r: usize = 0;
        for (hovered) |hv| {
            if (r.contains(hv.pos_px[0], hv.pos_px[1])) in_r += 1;
        }
        try std.testing.expect(in_r > 0);
        try std.testing.expect(!std.mem.eql(u8, std.mem.sliceAsBytes(plain), std.mem.sliceAsBytes(hovered)));
        _ = overlay.handlePointerMove(-100.0, -100.0, state);
    }
    // The light theme repaints the menu bar, the panels and the status bar.
    var light = state;
    light.display.theme = .light;
    const lv = try overlay.buildVertices(light);
    for ([_]UiRegion{ .menu_bar, .left_panel, .right_panel, .status_bar }) |region| {
        const r = try t061Region(&overlay, light, region);
        try std.testing.expect(hasFillColor(lv, r, design_tokens.light.surface_card) or hasFillColor(lv, r, design_tokens.light.surface_canvas));
    }
}

// ---------------------------------------------------------------------------
// T062: operations of the new screen (FR-002, FR-003, FR-006, FR-011, FR-018,
// FR-029, FR-030, SC-011-1, SC-011-7). Parts are pressed through `uiControlRect`.
// Decided here (not in the documents): a menu item runs in the overlay when
// the overlay owns the effect (書き出し…・環境設定…・背景色…・the panels, the
// gizmo and the color bar, the help cards), returns today's action when
// there is one (開く… → `open_file`, フォルダを開く… → `open_folder`, 元に戻す →
// `undo_layer_change`), and otherwise the host's action (`hostCommandAction`:
// 終了, 視点を初期に戻す, グリッド床, 境界ボックス, 全画面).
// ---------------------------------------------------------------------------

/// Presses the center of `control` (down and up) and returns the action of the press.
fn t062Press(overlay: *StudioOverlay, state: UiSnapshotState, control: UiControl) !UiAction {
    const r = overlay.uiControlRect(state, control) orelse {
        std.debug.print("T062: no part for {any}\n", .{control});
        return error.TestUnexpectedResult;
    };
    const c = centerOf(r);
    const down = overlay.handlePointerDown(c[0], c[1], state);
    _ = overlay.handlePointerUp(c[0], c[1], state);
    return down.action;
}

/// Scrolls the left panel to its part `id`, presses its center (logical,
/// UI scale 1) and returns the action (T069).
fn t069PressLeft(overlay: *StudioOverlay, state: UiSnapshotState, id: WidgetId) !UiAction {
    const r = overlay.revealLeftPart(state, id) orelse {
        std.debug.print("T069: no left panel part {any}\n", .{id});
        return error.TestUnexpectedResult;
    };
    return t062PressAt(overlay, state, centerOf(r));
}

/// Presses `p` (logical, UI scale 1) and returns the action.
fn t062PressAt(overlay: *StudioOverlay, state: UiSnapshotState, p: [2]f32) UiAction {
    const down = overlay.handlePointerDown(p[0], p[1], state);
    _ = overlay.handlePointerUp(p[0], p[1], state);
    return down.action;
}

/// `text` at 12 or 13 px, proportional or tabular, inside `box`.
fn t062TextIn(overlay: *StudioOverlay, verts: []const UiVertex, box: Rect, text: []const u8) !bool {
    for ([_]u16{ 12, 13 }) |px| {
        for ([_]bool{ false, true }) |tab| {
            if (try t061TextIn(overlay, verts, box, text, px, tab)) return true;
        }
    }
    return false;
}

/// Hash of the vertices inside `box`.
fn t062HashIn(verts: []const UiVertex, box: Rect) u64 {
    var h = std.hash.Wyhash.init(0);
    for (verts) |*v| {
        if (!box.contains(v.pos_px[0], v.pos_px[1])) continue;
        h.update(std.mem.asBytes(&v.pos_px));
        h.update(std.mem.asBytes(&v.uv));
        h.update(std.mem.asBytes(&v.color));
    }
    return h.final();
}

fn t062OpenState() UiSnapshotState {
    var state = testState(true, false, 10);
    state.toast_text = null;
    state.layers = sc011_1_layer_rows[0..1];
    state.layer_count = 1;
    return state;
}

test "T062 (green in T067): the menu bar opens each menu under its name with the items, shortcuts and marks of table 2" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try t061Overlay(gpa, mf.data);
    defer overlay.deinit();
    const state = t062OpenState();

    // Names left to right in the order of the menus.
    _ = try overlay.buildVertices(state);
    var prev_right: f32 = 0.0;
    for (menu_model.all_menus) |m| {
        const name = overlay.uiControlRect(state, .{ .menu = m }) orelse return error.TestUnexpectedResult;
        try std.testing.expect(name.x >= prev_right - 1e-3 and name.y + name.h <= 28.0 + 1e-3);
        prev_right = name.x + name.w;
    }

    for (menu_model.all_menus) |m| {
        try std.testing.expectEqual(UiAction.none, try t062Press(&overlay, state, .{ .menu = m }));
        try std.testing.expectEqual(Transient{ .menu = m }, overlay.transient);
        try std.testing.expectEqual(@as(?menu_model.MenuId, m), overlay.menu_state.open);
        const verts = try overlay.buildVertices(state);
        const name = overlay.uiControlRect(state, .{ .menu = m }).?;
        const drop = try t061Region(&overlay, state, .menu_dropdown);
        try std.testing.expect(drop.y >= name.y + name.h - 1e-3);
        try std.testing.expectApproxEqAbs(name.x, drop.x, 1e-3);
        var prev_bottom = drop.y;
        for (menu_model.items(m)) |item| {
            const r = overlay.uiControlRect(state, .{ .command = item.command }) orelse return error.TestUnexpectedResult;
            try std.testing.expect(t061Inside(r, drop));
            try std.testing.expect(r.y >= prev_bottom - 1e-3);
            prev_bottom = r.y + r.h;
            try std.testing.expect(try t062TextIn(&overlay, verts, r, item.label));
            const keys = menu_model.itemShortcutLabel(item, menu_model.host_os);
            if (keys.len > 0) try std.testing.expect(try t062TextIn(&overlay, verts, r, keys));
            const i = sc0112FindPart(overlay.drawn_parts.items, r) orelse return error.TestUnexpectedResult;
            try std.testing.expectEqual(PartLayer.transient, overlay.drawn_parts.items[i].layer);
        }
        try std.testing.expect(overlay.handleEscape());
    }

    // An on / off item shows its state: 方位ギズモを表示 on, then off.
    _ = try t062Press(&overlay, state, .{ .menu = .view });
    const on = t062HashIn(try overlay.buildVertices(state), overlay.uiControlRect(state, .{ .command = .toggle_gizmo }).?);
    overlay.shell_view.show_gizmo = false;
    const off = t062HashIn(try overlay.buildVertices(state), overlay.uiControlRect(state, .{ .command = .toggle_gizmo }).?);
    try std.testing.expect(on != off);
}

test "T062 (green in T067): an open menu follows the pointer to the next name and closes on an item, outside (running nothing) and Esc" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try t061Overlay(gpa, mf.data);
    defer overlay.deinit();
    const state = t062OpenState();
    _ = try overlay.buildVertices(state);

    _ = try t062Press(&overlay, state, .{ .menu = .file });
    for ([_]menu_model.MenuId{ .edit, .view, .help, .file }) |m| {
        const c = centerOf(overlay.uiControlRect(state, .{ .menu = m }).?);
        _ = overlay.handlePointerMove(c[0], c[1], state);
        try std.testing.expectEqual(Transient{ .menu = m }, overlay.transient);
        try std.testing.expectEqual(@as(?menu_model.MenuId, m), overlay.menu_state.open);
    }
    // Outside: closes, runs nothing, and the press does not reach the 3D view.
    const outside = centerOf(try t061Region(&overlay, state, .scene_visible));
    const out = overlay.handlePointerDown(outside[0], outside[1], state);
    _ = overlay.handlePointerUp(outside[0], outside[1], state);
    try std.testing.expectEqual(UiAction.none, out.action);
    try std.testing.expect(out.consumed);
    try std.testing.expectEqual(Transient.none, overlay.transient);
    try std.testing.expectEqual(@as(?menu_model.MenuId, null), overlay.menu_state.open);
    // An item: closes.
    _ = try t062Press(&overlay, state, .{ .menu = .file });
    try std.testing.expectEqual(UiAction.open_file, try t062Press(&overlay, state, .{ .command = .open_file }));
    try std.testing.expectEqual(@as(?menu_model.MenuId, null), overlay.menu_state.open);
    if (overlay.isFilePickerOpen()) overlay.closeFilePicker();
    // Esc: closes only the menu.
    _ = try t062Press(&overlay, state, .{ .menu = .help });
    try std.testing.expect(overlay.handleEscape());
    try std.testing.expectEqual(Transient.none, overlay.transient);
    try std.testing.expect(!overlay.handleEscape());
    // The name of the open menu closes it.
    _ = try t062Press(&overlay, state, .{ .menu = .edit });
    _ = try t062Press(&overlay, state, .{ .menu = .edit });
    try std.testing.expectEqual(Transient.none, overlay.transient);
}

test "T062 (green in T067): each menu item does what its command does, and a Disabled item does nothing" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    const state = t062OpenState();

    for (menu_model.all_menus) |m| {
        for (menu_model.items(m)) |item| {
            var overlay = try t061Overlay(gpa, mf.data);
            defer overlay.deinit();
            var st = state;
            if (item.command == .undo_layer_removal) st.toast_undo = true;
            _ = try overlay.buildVertices(st);
            _ = try t062Press(&overlay, st, .{ .menu = m });
            _ = try overlay.buildVertices(st);
            const act = try t062Press(&overlay, st, .{ .command = item.command });
            try std.testing.expectEqual(@as(?menu_model.MenuId, null), overlay.menu_state.open);
            switch (item.command) {
                .open_file => try std.testing.expectEqual(UiAction.open_file, act),
                .open_folder => try std.testing.expectEqual(UiAction.open_folder, act),
                .undo_layer_removal => try std.testing.expectEqual(UiAction.undo_layer_change, act),
                .export_media => {
                    try std.testing.expectEqual(UiAction.none, act);
                    try std.testing.expect(overlay.isExportModalOpen());
                },
                .open_settings, .open_background => {
                    try std.testing.expectEqual(UiAction.none, act);
                    try std.testing.expectEqual(Transient.settings_card, overlay.transient);
                },
                .show_shortcuts, .show_about => {
                    try std.testing.expectEqual(UiAction.none, act);
                    const card: HelpCard = if (item.command == .show_about) .about else .shortcuts;
                    try std.testing.expectEqual(Transient{ .help_card = card }, overlay.transient);
                },
                .toggle_left_panel, .toggle_right_panel, .toggle_gizmo, .toggle_colorbar => try std.testing.expectEqual(UiAction.none, act),
                else => try std.testing.expectEqual(hostCommandAction(item.command) orelse return error.TestUnexpectedResult, act),
            }
        }
    }

    // Without data 「書き出し…」 and 「視点を初期に戻す」 are Disabled, and without
    // `toast_undo` (nothing to undo) 「レイヤーの削除を元に戻す」: drawn so, and pressing does nothing.
    var overlay = try t061Overlay(gpa, mf.data);
    defer overlay.deinit();
    var empty = testState(false, false, 1);
    empty.toast_text = null;
    var no_undo = state;
    no_undo.toast_undo = false;
    const Dis = struct { st: UiSnapshotState, m: menu_model.MenuId, c: menu_model.Command };
    for ([_]Dis{
        .{ .st = empty, .m = .file, .c = .export_media },
        .{ .st = empty, .m = .edit, .c = .reset_view },
        .{ .st = no_undo, .m = .edit, .c = .undo_layer_removal },
    }) |d| {
        _ = try overlay.buildVertices(d.st);
        _ = try t062Press(&overlay, d.st, .{ .menu = d.m });
        _ = try overlay.buildVertices(d.st);
        const r = overlay.uiControlRect(d.st, .{ .command = d.c }).?;
        const i = sc0112FindPart(overlay.drawn_parts.items, r) orelse return error.TestUnexpectedResult;
        try std.testing.expect(overlay.drawn_parts.items[i].disabled);
        try std.testing.expectEqual(UiAction.none, try t062Press(&overlay, d.st, .{ .command = d.c }));
        try std.testing.expect(!overlay.isExportModalOpen());
        try std.testing.expectEqual(Transient{ .menu = d.m }, overlay.transient);
        try std.testing.expect(overlay.handleEscape());
    }
}

test "T062 (green in T067): while exporting the menu bar under the scrim does not open, so 「終了」 cannot be chosen" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try t061Overlay(gpa, mf.data);
    defer overlay.deinit();
    const state = t062OpenState();
    _ = try overlay.buildVertices(state);
    const names = [_]Rect{
        overlay.uiControlRect(state, .{ .menu = .file }) orelse return error.TestUnexpectedResult,
        overlay.uiControlRect(state, .{ .menu = .help }) orelse return error.TestUnexpectedResult,
    };
    overlay.beginExportProgress();
    _ = try overlay.buildVertices(state);
    for (names) |r| {
        try std.testing.expectEqual(UiAction.none, t062PressAt(&overlay, state, centerOf(r)));
        try std.testing.expectEqual(Transient.none, overlay.transient);
        try std.testing.expectEqual(@as(?menu_model.MenuId, null), overlay.menu_state.open);
    }
}

test "T062 (green in T068): the toolbar's three groups split by 1px lines; today's 14 operations within 2 presses" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    const state = t062OpenState();
    {
        var overlay = try t061Overlay(gpa, mf.data);
        defer overlay.deinit();
        _ = try overlay.buildVertices(state);
        const toolbar = try t061Region(&overlay, state, .toolbar);
        const exp = overlay.uiControlRect(state, .{ .command = .export_media }).?;
        const fit = overlay.uiControlRect(state, .{ .view = .fit_all }).?;
        const iso = overlay.uiControlRect(state, .{ .view = .iso }).?;
        const dark = overlay.uiControlRect(state, .{ .theme = .dark }).?;
        const help = overlay.uiControlRect(state, .{ .command = .show_shortcuts }) orelse return error.TestUnexpectedResult;
        const sep0 = try t061Region(&overlay, state, .{ .toolbar_separator = 0 });
        const sep1 = try t061Region(&overlay, state, .{ .toolbar_separator = 1 });
        try std.testing.expect(overlay.uiRegionRect(state, .{ .toolbar_separator = 2 }) == null);
        for ([_]Rect{ sep0, sep1 }) |sep| try std.testing.expectEqual(@as(f32, 1.0), sep.w);
        try std.testing.expect(sep0.x >= exp.x + exp.w and sep0.x + sep0.w <= fit.x);
        try std.testing.expect(sep1.x >= iso.x + iso.w and sep1.x + sep1.w <= dark.x);
        try std.testing.expectApproxEqAbs(toolbar.x + toolbar.w - 10.0, help.x + help.w, 1e-3);
        // ［フォルダを開く］ moved to 「ファイル」.
        try std.testing.expect(overlay.uiControlRect(state, .{ .command = .open_folder }) == null);
    }

    // Each of today's 14 toolbar operations from a screen with nothing open.
    const Op = struct { name: []const u8, path: []const UiControl, want: ?UiAction, shown: ?WidgetKind = null };
    const ops = [_]Op{
        .{ .name = "開く", .path = &.{.{ .command = .open_file }}, .want = .open_file },
        .{ .name = "フォルダを開く", .path = &.{ .{ .menu = .file }, .{ .command = .open_folder } }, .want = .open_folder },
        .{ .name = "全体表示", .path = &.{.{ .view = .fit_all }}, .want = .fit_camera },
        .{ .name = "正面", .path = &.{.{ .view = .front }}, .want = .{ .apply_preset = .front } },
        .{ .name = "上面", .path = &.{.{ .view = .top }}, .want = .{ .apply_preset = .top } },
        .{ .name = "側面", .path = &.{.{ .view = .side }}, .want = .{ .apply_preset = .side } },
        .{ .name = "等角", .path = &.{.{ .view = .iso }}, .want = .{ .apply_preset = .isometric } },
        .{ .name = "変数", .path = &.{}, .want = null, .shown = .scalar_row },
        .{ .name = "表示設定", .path = &.{}, .want = null, .shown = .repr },
        .{ .name = "断面", .path = &.{.{ .panel = .slice }}, .want = .toggle_slice },
        .{ .name = "レイヤー", .path = &.{}, .want = null, .shown = .layer_row },
        .{ .name = "ダーク", .path = &.{.{ .theme = .dark }}, .want = .{ .set_theme = .dark } },
        .{ .name = "ライト", .path = &.{.{ .theme = .light }}, .want = .{ .set_theme = .light } },
        .{ .name = "書き出し", .path = &.{.{ .command = .export_media }}, .want = .none },
    };
    try std.testing.expectEqual(@as(usize, 14), ops.len);
    for (ops) |op| {
        var overlay = try t061Overlay(gpa, mf.data);
        defer overlay.deinit();
        try std.testing.expect(op.path.len <= 2);
        var act: UiAction = .none;
        for (op.path) |c| {
            _ = try overlay.buildVertices(state);
            const r = overlay.uiControlRect(state, c) orelse {
                std.debug.print("T062 {s}: no part for {any}\n", .{ op.name, c });
                return error.TestUnexpectedResult;
            };
            try std.testing.expect(sc0112FindPart(overlay.drawn_parts.items, r) != null);
            act = try t062Press(&overlay, state, c);
        }
        if (op.want) |w| try std.testing.expect(std.meta.eql(w, act));
        if (op.shown) |kind| {
            _ = try overlay.buildVertices(state);
            try std.testing.expect(t061CountKind(&overlay, kind) > 0);
        }
    }
}

test "T062 (green in T073): ［設定］, 「環境設定…」 and 「背景色…」 open the one settings card; ×, outside and Esc close it" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try t061Overlay(gpa, mf.data);
    defer overlay.deinit();
    const state = t062OpenState();
    _ = try overlay.buildVertices(state);

    const Open = struct { menu: ?menu_model.MenuId, control: UiControl };
    const opens = [_]Open{
        .{ .menu = null, .control = .{ .command = .open_settings } },
        .{ .menu = .file, .control = .{ .command = .open_settings } },
        .{ .menu = .view, .control = .{ .command = .open_background } },
    };
    const outside = centerOf(try t061Region(&overlay, state, .scene_visible));
    for (opens, 0..) |o, way| {
        if (o.menu) |m| {
            _ = try t062Press(&overlay, state, .{ .menu = m });
            _ = try overlay.buildVertices(state);
        }
        try std.testing.expectEqual(UiAction.none, try t062Press(&overlay, state, o.control));
        try std.testing.expectEqual(Transient.settings_card, overlay.transient);
        _ = try overlay.buildVertices(state);
        const card = try t061Region(&overlay, state, .settings_card);
        var themes: usize = 0;
        var backgrounds: usize = 0;
        for (overlay.drawn_parts.items) |p| {
            if (!t061Inside(p.rect, card)) continue;
            if (p.id.kind == .theme_choice) themes += 1;
            if (p.id.kind == .bg_preset) backgrounds += 1;
        }
        try std.testing.expectEqual(@as(usize, 2), themes);
        try std.testing.expectEqual(background_presets.len, backgrounds);
        switch (way) {
            0 => _ = try t062Press(&overlay, state, .card_close),
            1 => try std.testing.expectEqual(UiAction.none, t062PressAt(&overlay, state, outside)),
            else => try std.testing.expect(overlay.handleEscape()),
        }
        try std.testing.expectEqual(Transient.none, overlay.transient);
    }
}

test "T062 (green in T073): the help card opens from ［ヘルプ］, the 「ヘルプ」 menu and ［ショートカット］ with every key and the version" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try t061Overlay(gpa, mf.data);
    defer overlay.deinit();
    const state = t062OpenState();
    _ = try overlay.buildVertices(state);

    // ［ヘルプ］ of the toolbar and ［ショートカット］ of the status bar: the shortcut list.
    for ([_]UiControl{ .{ .command = .show_shortcuts }, .status_shortcuts }) |c| {
        _ = try overlay.buildVertices(state);
        try std.testing.expectEqual(UiAction.none, try t062Press(&overlay, state, c));
        try std.testing.expectEqual(Transient{ .help_card = .shortcuts }, overlay.transient);
        const verts = try overlay.buildVertices(state);
        const card = try t061Region(&overlay, state, .help_card);
        // Every key of FR-020 and FR-013.
        for (std.enums.values(menu_model.Command)) |cmd| {
            const keys = menu_model.shortcutLabel(cmd, menu_model.host_os);
            if (keys.len == 0) continue;
            if (!try t062TextIn(&overlay, verts, card, keys)) {
                std.debug.print("T062: help card without {s}\n", .{keys});
                return error.TestUnexpectedResult;
            }
        }
        for ([_][]const u8{ "Esc", "Space", "[", "]" }) |keys| try std.testing.expect(try t062TextIn(&overlay, verts, card, keys));
        try std.testing.expect(overlay.handleEscape());
    }
    // 「ヘルプ」 > 「p3 について」: the version and where the license documents are.
    _ = try t062Press(&overlay, state, .{ .menu = .help });
    _ = try overlay.buildVertices(state);
    _ = try t062Press(&overlay, state, .{ .command = .show_about });
    try std.testing.expectEqual(Transient{ .help_card = .about }, overlay.transient);
    const verts = try overlay.buildVertices(state);
    const card = try t061Region(&overlay, state, .help_card);
    try std.testing.expect(try t062TextIn(&overlay, verts, card, "0.1.0"));
    try std.testing.expect(try t062TextIn(&overlay, verts, card, "licenses"));
    _ = try t062Press(&overlay, state, .card_close);
    try std.testing.expectEqual(Transient.none, overlay.transient);
}

test "T062 (green in T070): SC-011-7 opening data, turning it and checking the slice take at most 3 presses" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try t061Overlay(gpa, mf.data);
    defer overlay.deinit();
    var presses: usize = 0;

    var empty = testState(false, false, 1);
    empty.toast_text = null;
    _ = try overlay.buildVertices(empty);
    try std.testing.expectEqual(UiAction.open_file, try t062Press(&overlay, empty, .{ .command = .open_file }));
    presses += 1;
    if (overlay.isFilePickerOpen()) overlay.closeFilePicker();

    // Data loaded: a drag on the visible 3D view is the camera's (not the UI's).
    const state = t062OpenState();
    _ = try overlay.buildVertices(state);
    const c = centerOf(try t061Region(&overlay, state, .scene_visible));
    const down = overlay.handlePointerDown(c[0], c[1], state);
    try std.testing.expect(!down.consumed);
    _ = overlay.handlePointerUp(c[0], c[1], state);
    // The slice is one press in the right panel.
    try std.testing.expectEqual(UiAction.toggle_slice, try t062Press(&overlay, state, .{ .panel = .slice }));
    presses += 1;
    const slice = try t061Region(&overlay, state, .{ .right_section = 2 });
    try std.testing.expect(t061Inside(overlay.uiControlRect(state, .{ .panel = .slice }).?, slice));
    try std.testing.expect(presses <= 3);
}

// ---------------------------------------------------------------------------
// T063: what is open at once and the Esc order (FR-028, `data-model.md` 6),
// against `specs/011-ui-redesign/ui_shell.qnt`. Each block names the row of
// the 6.2 table and the model's transition. The model's invariants are
// checked after every event (`t063Invariants`):
// - transientExclusiveInv: one `Transient`, and the legacy flags agree with it.
// - modalExclusivityInv: no `Transient` while a modal is open.
// - childTipParentInv: `child_tip` only while its parent (settings card,
//   picker, export settings) is open.
// - exportingCleanInv: no `Transient`, tip or hover while exporting.
// - uiRedrawConsistencyInv: a pointer event that changes any of these asks
//   for a redraw (`visual_changed`).
// `escNeverQuitsInv`: `handleEscape` only reports whether it closed something.
// `shortcutBlockedInv` (new shortcuts blocked while typing or modal) is the
// host's key function, T064.
// ---------------------------------------------------------------------------

const T063Snap = struct {
    transient: Transient,
    child_tip: ?help_texts.HelpTopic,
    pinned: ?help_texts.HelpTopic,
    menu: ?menu_model.MenuId,
    picker: bool,
    export_modal: bool,
    phase: ExportModalPhase,
    text: bool,

    fn take(o: *const StudioOverlay) T063Snap {
        return .{
            .transient = o.transient,
            .child_tip = o.tooltip.child_tip,
            .pinned = o.tooltip.pinned,
            .menu = o.menu_state.open,
            .picker = o.file_picker_open,
            .export_modal = o.export_modal_open,
            .phase = o.export_phase,
            .text = t063Typing(o),
        };
    }
};

fn t063Typing(o: *const StudioOverlay) bool {
    return o.export_text_focus != .none or o.picker_text_focus != .none;
}

fn t063Modal(o: *const StudioOverlay) bool {
    return o.file_picker_open or o.export_modal_open or o.exportResultShown() or o.export_phase == .exporting_progress;
}

fn t063Invariants(o: *const StudioOverlay) !void {
    // transientExclusiveInv
    try std.testing.expectEqual(o.transient == .fps_popup, o.fps_popup_open);
    try std.testing.expectEqual(o.transient == .menu, o.menu_state.open != null);
    if (o.transient == .menu) try std.testing.expectEqual(o.transient.menu, o.menu_state.open.?);
    try std.testing.expectEqual(o.transient == .tooltip_pinned, o.tooltip.pinned != null);
    // modalExclusivityInv
    if (t063Modal(o)) try std.testing.expectEqual(Transient.none, o.transient);
    // childTipParentInv
    if (o.tooltip.child_tip != null) {
        const card = o.transient == .settings_card and !t063Modal(o);
        const modal = o.file_picker_open or (o.export_modal_open and o.export_phase == .configuring);
        try std.testing.expect(card or modal);
    }
    // exportingCleanInv
    if (o.export_phase == .exporting_progress) {
        try std.testing.expectEqual(Transient.none, o.transient);
        try std.testing.expectEqual(@as(?help_texts.HelpTopic, null), o.tooltip.child_tip);
        try std.testing.expectEqual(@as(?help_texts.HelpTopic, null), o.tooltip.pinned);
        try std.testing.expectEqual(@as(?help_texts.HelpTopic, null), o.tooltip.hover);
    }
}

/// A press (down and up) at `p` with the invariants and the redraw rule; returns the action.
fn t063PressAt(o: *StudioOverlay, state: UiSnapshotState, p: [2]f32) !UiAction {
    const before = T063Snap.take(o);
    const down = o.handlePointerDown(p[0], p[1], state);
    const up = o.handlePointerUp(p[0], p[1], state);
    // uiRedrawConsistencyInv
    if (!std.meta.eql(before, T063Snap.take(o))) try std.testing.expect(down.visual_changed or up.visual_changed);
    try t063Invariants(o);
    _ = try o.buildVertices(state);
    return down.action;
}

fn t063Press(o: *StudioOverlay, state: UiSnapshotState, control: UiControl) !UiAction {
    const r = o.uiControlRect(state, control) orelse {
        std.debug.print("T063: no part for {any}\n", .{control});
        return error.TestUnexpectedResult;
    };
    return t063PressAt(o, state, centerOf(r));
}

/// Center of the first drawn part of `kind` (index `index`).
fn t063PartCenter(o: *const StudioOverlay, kind: WidgetKind, index: u16) ![2]f32 {
    for (o.drawn_parts.items) |p| {
        if (p.id.kind == kind and p.id.index == index) return centerOf(p.rect);
    }
    std.debug.print("T063: no drawn {s}[{d}]\n", .{ @tagName(kind), index });
    return error.TestUnexpectedResult;
}

fn t063Esc(o: *StudioOverlay) !bool {
    const closed = o.handleEscape();
    try t063Invariants(o);
    return closed;
}

fn t063Fresh(gpa: std.mem.Allocator, font: []const u8, state: UiSnapshotState) !StudioOverlay {
    var o = try t061Overlay(gpa, font);
    errdefer o.deinit();
    _ = try o.buildVertices(state);
    return o;
}

test "T063 (green in T073): the rows of data-model 6.2 and the invariants of ui_shell.qnt" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    const state = t062OpenState();
    const scrim = [2]f32{ 6.0, 300.0 };

    // Row 1 「どれかを開く」 (clickMenuBar, clickToolbar, clickFpsButton): the
    // one opened replaces the one before.
    {
        var o = try t063Fresh(gpa, mf.data, state);
        defer o.deinit();
        _ = try t063Press(&o, state, .{ .menu = .file });
        try std.testing.expectEqual(Transient{ .menu = .file }, o.transient);
        // To-be-confirmed against FR-002 (see the report): a part outside an open menu works.
        _ = try t063Press(&o, state, .{ .command = .open_settings });
        try std.testing.expectEqual(Transient.settings_card, o.transient);
        _ = try t063PressAt(&o, state, try t063PartCenter(&o, .timeline_btn, 4));
        try std.testing.expectEqual(Transient.fps_popup, o.transient);
        _ = try t063Press(&o, state, .{ .command = .show_shortcuts });
        try std.testing.expectEqual(Transient{ .help_card = .shortcuts }, o.transient);
        // While a modal is open nothing opens: the menu bar is under the scrim (clickOutside).
        o.openExportModal(null);
        try t063Invariants(&o);
        _ = try o.buildVertices(state);
        _ = try t063Press(&o, state, .{ .menu = .file });
        try std.testing.expectEqual(Transient.none, o.transient);
    }

    // Row 2 「モーダルを開く」 (clickToolbar(CmdOpen / CmdExport), openModalUi):
    // the transient, the tips and the hover go at once.
    for ([_]bool{ false, true }) |picker| {
        var o = try t063Fresh(gpa, mf.data, state);
        defer o.deinit();
        _ = try t063Press(&o, state, .{ .menu = .view });
        o.tooltip.hover = .representation;
        if (picker) o.openFilePicker() else o.openExportModal(null);
        try t063Invariants(&o);
        try std.testing.expectEqual(Transient.none, o.transient);
        try std.testing.expectEqual(@as(?help_texts.HelpTopic, null), o.tooltip.child_tip);
        try std.testing.expectEqual(@as(?help_texts.HelpTopic, null), o.tooltip.hover);
    }

    // Row 4 「設定カードの中の、説明書きの外を押す」 (clickCardInside): only
    // the tip goes; the pressed part works as today.
    {
        var o = try t063Fresh(gpa, mf.data, state);
        defer o.deinit();
        _ = try t063Press(&o, state, .{ .command = .open_settings });
        o.tooltip.child_tip = .background_theme;
        const act = try t063PressAt(&o, state, try t063PartCenter(&o, .theme_choice, 1));
        try std.testing.expectEqual(UiAction{ .set_theme = .light }, act);
        try std.testing.expectEqual(Transient.settings_card, o.transient);
        try std.testing.expectEqual(@as(?help_texts.HelpTopic, null), o.tooltip.child_tip);
    }

    // Row 5 「モーダルの中の、説明書きの外の部品や文字の欄を押す」
    // (clickModalInside, focusText): only the tip goes; the part and the field work.
    {
        var o = try t063Fresh(gpa, mf.data, state);
        defer o.deinit();
        o.openExportModal(.still);
        _ = try o.buildVertices(state);
        o.tooltip.child_tip = .export_size;
        _ = try t063PressAt(&o, state, try t063PartCenter(&o, .export_format, 1));
        try std.testing.expect(o.isExportModalOpen());
        try std.testing.expectEqual(@as(?help_texts.HelpTopic, null), o.tooltip.child_tip);
        o.tooltip.child_tip = .export_size;
        _ = try t063PressAt(&o, state, try t063PartCenter(&o, .export_name_field, 0));
        try std.testing.expectEqual(ExportTextFocus.name, o.export_text_focus);
        try std.testing.expectEqual(@as(?help_texts.HelpTopic, null), o.tooltip.child_tip);

        // Row 9 「Esc（文字を打っている間）」 (pressEsc, ESC_TEXT_FIRST): only the typing ends.
        o.tooltip.child_tip = .export_size;
        try std.testing.expect(try t063Esc(&o));
        try std.testing.expect(!t063Typing(&o));
        try std.testing.expect(o.isExportModalOpen());
        try std.testing.expectEqual(@as(?help_texts.HelpTopic, .export_size), o.tooltip.child_tip);
    }

    // Row 6 「説明書きを出したモーダルで、スクリムを押す」 (clickOutside,
    // SCRIM_CLICK_TIP_ONLY, UI-008): the first press takes the tip, the second the modal.
    {
        var o = try t063Fresh(gpa, mf.data, state);
        defer o.deinit();
        o.openExportModal(null);
        _ = try o.buildVertices(state);
        o.tooltip.child_tip = .export_codec;
        _ = try t063PressAt(&o, state, scrim);
        try std.testing.expect(o.isExportModalOpen());
        try std.testing.expectEqual(@as(?help_texts.HelpTopic, null), o.tooltip.child_tip);
        _ = try t063PressAt(&o, state, scrim);
        try std.testing.expect(!o.isExportModalOpen());
    }

    // Row 7 「書き出しの設定の［フォルダを選択］」 (openFolderPicker): the
    // picker over the settings; the settings' tip goes.
    {
        var o = try t063Fresh(gpa, mf.data, state);
        defer o.deinit();
        o.openExportModal(null);
        _ = try o.buildVertices(state);
        o.tooltip.child_tip = .export_overlays;
        _ = try t063PressAt(&o, state, try t063PartCenter(&o, .export_pick_folder, 0));
        try std.testing.expect(o.isFilePickerOpen() and o.isExportModalOpen());
        try std.testing.expectEqual(@as(?help_texts.HelpTopic, null), o.tooltip.child_tip);

        // Row 10 「Esc（文字を打っていない間）」 (pressEsc, closeTopModalUi):
        // the picker's tip, then the picker, then the settings.
        o.tooltip.child_tip = .picker_open_folder;
        try std.testing.expect(try t063Esc(&o));
        try std.testing.expect(o.isFilePickerOpen());
        try std.testing.expect(try t063Esc(&o));
        try std.testing.expect(!o.isFilePickerOpen() and o.isExportModalOpen());
        try std.testing.expect(try t063Esc(&o));
        try std.testing.expect(!o.isExportModalOpen());
    }

    // Row 8 「外を押す」 (clickOutside, closeTransients): the transient and its
    // tip go; on the empty 3D view nothing else; on a part, that part works.
    {
        var o = try t063Fresh(gpa, mf.data, state);
        defer o.deinit();
        const empty = centerOf(try t061Region(&o, state, .scene_visible));
        _ = try t063Press(&o, state, .{ .command = .open_settings });
        o.tooltip.child_tip = .background_theme;
        o.tooltip.hover = .background_theme;
        try std.testing.expectEqual(UiAction.none, try t063PressAt(&o, state, empty));
        try std.testing.expectEqual(Transient.none, o.transient);
        try std.testing.expectEqual(@as(?help_texts.HelpTopic, null), o.tooltip.child_tip);
        // hoverOwnerInv: closing the parent takes its hover at once.
        try std.testing.expectEqual(@as(?help_texts.HelpTopic, null), o.tooltip.hover);
        _ = try t063PressAt(&o, state, try t063PartCenter(&o, .timeline_btn, 4));
        try std.testing.expectEqual(Transient.fps_popup, o.transient);
        try std.testing.expectEqual(UiAction{ .apply_preset = .front }, try t063Press(&o, state, .{ .view = .front }));
        try std.testing.expectEqual(Transient.none, o.transient);
    }

    // Row 10 for the transients: the card's tip first, then the card; a menu at once.
    {
        var o = try t063Fresh(gpa, mf.data, state);
        defer o.deinit();
        _ = try t063Press(&o, state, .{ .command = .open_settings });
        o.tooltip.child_tip = .background_theme;
        try std.testing.expect(try t063Esc(&o));
        try std.testing.expectEqual(Transient.settings_card, o.transient);
        try std.testing.expect(try t063Esc(&o));
        try std.testing.expectEqual(Transient.none, o.transient);
        _ = try t063Press(&o, state, .{ .menu = .edit });
        try std.testing.expect(try t063Esc(&o));
        try std.testing.expectEqual(Transient.none, o.transient);

        // Row 11 「何も開いていない Esc」 (pressEsc, escNeverQuitsInv): nothing changes.
        const before = T063Snap.take(&o);
        try std.testing.expect(!try t063Esc(&o));
        try std.testing.expect(std.meta.eql(before, T063Snap.take(&o)));
    }

    // exportingCleanInv / hoverOwnerInv: starting the export clears everything at once.
    {
        var o = try t063Fresh(gpa, mf.data, state);
        defer o.deinit();
        o.openExportModal(null);
        o.tooltip.child_tip = .export_crf;
        o.tooltip.hover = .export_crf;
        o.beginExportProgress();
        try t063Invariants(&o);
        try std.testing.expect(!try t063Esc(&o));
        _ = try t063Press(&o, state, .{ .menu = .file });
        try std.testing.expectEqual(Transient.none, o.transient);
    }

    // Reachability: a panel tip pinned, then the export modal (clickShellHelp, clickToolbar(CmdExport)).
    {
        var o = try t063Fresh(gpa, mf.data, state);
        defer o.deinit();
        o.transient = .tooltip_pinned;
        o.tooltip.pinned = .representation;
        try t063Invariants(&o);
        _ = try t063Press(&o, state, .{ .command = .export_media });
        try std.testing.expect(o.isExportModalOpen());
        try std.testing.expectEqual(Transient.none, o.transient);
        try std.testing.expectEqual(@as(?help_texts.HelpTopic, null), o.tooltip.pinned);
    }

    // Reachability: a tip in the modal, then Esc twice (pressEsc ×2): the tip, then the modal.
    {
        var o = try t063Fresh(gpa, mf.data, state);
        defer o.deinit();
        o.openExportModal(null);
        o.tooltip.child_tip = .export_motion;
        try std.testing.expect(try t063Esc(&o));
        try std.testing.expect(o.isExportModalOpen());
        try std.testing.expect(try t063Esc(&o));
        try std.testing.expect(!o.isExportModalOpen());
    }
}

test "T063 (green in T077): the 「?」 of the settings card shows its tip and the card stays open (clickChildHelp)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    const state = t062OpenState();
    var o = try t063Fresh(gpa, mf.data, state);
    defer o.deinit();
    _ = try t063Press(&o, state, .{ .command = .open_settings });
    // Row 3 「設定カード・モーダルの中の「?」を押す」: shown, then gone on a second press.
    _ = try t063Press(&o, state, .{ .help = .background_theme });
    try std.testing.expectEqual(Transient.settings_card, o.transient);
    try std.testing.expectEqual(@as(?help_texts.HelpTopic, .background_theme), o.tooltip.child_tip);
    _ = try t063Press(&o, state, .{ .help = .background_theme });
    try std.testing.expectEqual(Transient.settings_card, o.transient);
    try std.testing.expectEqual(@as(?help_texts.HelpTopic, null), o.tooltip.child_tip);
}

test "T063 (green in T082): the 「?」 of the export modal shows its tip and the modal stays open (clickChildHelp)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    const state = t062OpenState();
    var o = try t063Fresh(gpa, mf.data, state);
    defer o.deinit();
    o.openExportModal(null);
    _ = try o.buildVertices(state);
    _ = try t063Press(&o, state, .{ .help = .export_output_type });
    try std.testing.expect(o.isExportModalOpen());
    try std.testing.expectEqual(@as(?help_texts.HelpTopic, .export_output_type), o.tooltip.child_tip);
    _ = try t063Press(&o, state, .{ .help = .export_output_type });
    try std.testing.expectEqual(@as(?help_texts.HelpTopic, null), o.tooltip.child_tip);
}

// ---------------------------------------------------------------------------
// T076: the 「?」 and its tip (FR-021, FR-022, FR-028, SC-011-4,
// `contracts/help-texts.md` 3, `data-model.md` 5.2). A 「?」 is pressed
// through `UiControl.help`, the tip shown is `UiRegion.tooltip` (logical).
// The settings card's 「?」 (`child_tip`) is the T063 (green in T077) test,
// the 12 sizes are SC-011-2 (T060, green in T077).
// ---------------------------------------------------------------------------

/// The 17 「?」 of T077: right panel 5, left panel 9, the others 3.
const t076_right = [_]help_texts.HelpTopic{ .representation, .point_size, .line_width, .slice, .colormap };
const t076_left = [_]help_texts.HelpTopic{ .color_mode, .opacity, .x_offset, .layer_mode, .color_scale, .apply_common_variable, .comparison_table, .time_variable, .find_time_candidates };
const t076_others = [_]help_texts.HelpTopic{ .background_theme, .picker_open_folder, .playback_fps };
const t076_export = [_]help_texts.HelpTopic{ .export_output_type, .export_motion, .export_size, .export_png_compression, .export_jpg_quality, .export_svg_mode, .export_loop_count, .export_codec, .export_crf, .export_speed_preset, .export_overlays };

/// Opens what holds the 「?」 of `topic` (the settings card, the picker,
/// the export modal with a format that shows the row) and scrolls its panel
/// to it; returns its rect.
fn t076Reveal(o: *StudioOverlay, state: UiSnapshotState, topic: help_texts.HelpTopic) !Rect {
    switch (topic) {
        .background_theme => if (o.transient != .settings_card) {
            _ = try t062Press(o, state, .{ .command = .open_settings });
        },
        .picker_open_folder => if (!o.isFilePickerOpen()) o.openFilePicker(),
        .export_png_compression => {
            o.openExportModal(null);
            o.export_settings.setFormat(.png);
        },
        .export_jpg_quality => {
            o.openExportModal(null);
            o.export_settings.setFormat(.jpg);
        },
        .export_svg_mode => {
            o.openExportModal(null);
            o.export_settings.setFormat(.svg);
        },
        .export_loop_count => {
            o.openExportModal(null);
            o.export_settings.setFormat(.apng);
        },
        .export_output_type, .export_motion, .export_size, .export_codec, .export_crf, .export_speed_preset, .export_overlays => {
            o.openExportModal(null);
            o.export_settings.setFormat(.mp4);
        },
        else => {},
    }
    _ = try o.buildVertices(state);
    const r = o.uiRevealControl(state, .{ .help = topic }) orelse {
        std.debug.print("T076: no 「?」 for {s}\n", .{@tagName(topic)});
        return error.TestUnexpectedResult;
    };
    _ = try o.buildVertices(state);
    return r;
}

fn t076MoveTo(o: *StudioOverlay, state: UiSnapshotState, p: [2]f32) UiEventResult {
    return o.handlePointerMove(p[0], p[1], state);
}

test "T076 (green in T077): hovering a 「?」 shows its tip on the next frame and leaving hides it; a press pins it until a second press, an outside press or Esc" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var o = try t061Overlay(gpa, mf.data);
    defer o.deinit();
    const state = t061FullState(1280, 720);
    const topic: help_texts.HelpTopic = .representation;
    const q = try t076Reveal(&o, state, topic);
    const empty = centerOf(try t061Region(&o, state, .scene_visible));

    // Hover: the move asks for a redraw and the next frame has the tip with its text.
    try std.testing.expect(o.uiRegionRect(state, .tooltip) == null);
    try std.testing.expect(t076MoveTo(&o, state, centerOf(q)).visual_changed);
    const verts = try o.buildVertices(state);
    const tip = try t061Region(&o, state, .tooltip);
    try std.testing.expect(try t061TextIn(&o, verts, tip, help_texts.body(topic), 12, false));
    // Leaving: gone.
    try std.testing.expect(t076MoveTo(&o, state, empty).visual_changed);
    _ = try o.buildVertices(state);
    try std.testing.expect(o.uiRegionRect(state, .tooltip) == null);

    // A press pins it (it stays when the pointer leaves); a second press hides it.
    _ = try t063Press(&o, state, .{ .help = topic });
    try std.testing.expectEqual(Transient.tooltip_pinned, o.transient);
    try std.testing.expectEqual(@as(?help_texts.HelpTopic, topic), o.tooltip.pinned);
    _ = t076MoveTo(&o, state, empty);
    _ = try o.buildVertices(state);
    try std.testing.expect(o.uiRegionRect(state, .tooltip) != null);
    _ = try t063Press(&o, state, .{ .help = topic });
    try std.testing.expectEqual(Transient.none, o.transient);
    try std.testing.expect(o.uiRegionRect(state, .tooltip) == null);

    // An outside press hides it (on the empty 3D view nothing else happens).
    _ = try t063Press(&o, state, .{ .help = topic });
    try std.testing.expectEqual(UiAction.none, try t063PressAt(&o, state, empty));
    try std.testing.expectEqual(Transient.none, o.transient);
    try std.testing.expect(o.uiRegionRect(state, .tooltip) == null);

    // Esc hides it.
    _ = try t063Press(&o, state, .{ .help = topic });
    try std.testing.expect(try t063Esc(&o));
    try std.testing.expectEqual(Transient.none, o.transient);
    _ = t076MoveTo(&o, state, empty);
    _ = try o.buildVertices(state);
    try std.testing.expect(o.uiRegionRect(state, .tooltip) == null);
}

test "T076 (green in T077): the tip is right below its 「?」, at most 280 wide, and 8 inside the window near the right and bottom edges" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    const all = t076_right ++ t076_left ++ t076_others;
    for ([_][2]u32{ .{ 1280, 720 }, .{ 800, 600 } }) |size| {
        for (all) |topic| {
            var o = try t061Overlay(gpa, mf.data);
            defer o.deinit();
            const state = t061FullState(size[0], size[1]);
            const q = try t076Reveal(&o, state, topic);
            _ = try t063Press(&o, state, .{ .help = topic });
            const verts = try o.buildVertices(state);
            const tip = try t061Region(&o, state, .tooltip);
            const sw: f32 = @floatFromInt(size[0]);
            const sh: f32 = @floatFromInt(size[1]);
            // Wrapped to 280 and the whole text in the tip.
            try std.testing.expect(tip.w <= 280.0 + 1e-3);
            try std.testing.expect(try t061TextIn(&o, verts, tip, help_texts.body(topic), 12, false));
            // Inside the window, 8 in.
            try std.testing.expect(t061Inside(tip, .{ .x = 8.0, .y = 8.0, .w = sw - 16.0, .h = sh - 16.0 }));
            // Right below the 「?」 when there is room; otherwise turned to the left / up.
            const right_room = q.x + q.w + tip.w <= sw - 8.0;
            const below_room = q.y + q.h + tip.h <= sh - 8.0;
            if (right_room) try std.testing.expect(tip.x >= q.x + q.w * 0.5) else try std.testing.expect(tip.x + tip.w <= q.x + q.w * 0.5 + 1e-3 or tip.x + tip.w >= sw - 8.0 - 1e-3);
            if (below_room) try std.testing.expect(tip.y >= q.y + q.h * 0.5) else try std.testing.expect(tip.y + tip.h <= q.y + q.h * 0.5 + 1e-3 or tip.y + tip.h >= sh - 8.0 - 1e-3);
        }
    }
}

test "T076 (green in T077): one tip at a time, the pinned one before the hover" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var o = try t061Overlay(gpa, mf.data);
    defer o.deinit();
    const state = t061FullState(1280, 720);
    _ = try t076Reveal(&o, state, .representation);
    _ = try t063Press(&o, state, .{ .help = .representation });
    const other = o.uiControlRect(state, .{ .help = .point_size }) orelse return error.TestUnexpectedResult;
    _ = t076MoveTo(&o, state, centerOf(other));
    try std.testing.expectEqual(@as(?help_texts.HelpTopic, .point_size), o.tooltip.hover);
    const verts = try o.buildVertices(state);
    const tip = try t061Region(&o, state, .tooltip);
    const window = Rect{ .x = 0.0, .y = 0.0, .w = 1280.0, .h = 720.0 };
    try std.testing.expect(try t061TextIn(&o, verts, tip, help_texts.body(.representation), 12, false));
    try std.testing.expect(!try t061TextIn(&o, verts, window, help_texts.body(.point_size), 12, false));
}

test "T076 (green in T077): the tip is drawn at UI scale 1.0 to 2.0 and in both themes" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var o = try t061Overlay(gpa, mf.data);
    defer o.deinit();
    const base = t061FullState(1280, 720);
    _ = try t076Reveal(&o, base, .representation);
    _ = try t063Press(&o, base, .{ .help = .representation });
    const tip1 = try t061Region(&o, base, .tooltip);

    // The same logical tip at every scale, drawn on its physical rect.
    for ([_]f32{ 1.0, 1.25, 1.5, 2.0 }) |scale| {
        var st = base;
        st.ui_scale = scale;
        st.width = @intFromFloat(1280.0 * scale);
        st.height = @intFromFloat(720.0 * scale);
        const verts = try o.buildVertices(st);
        const tip = try t061Region(&o, st, .tooltip);
        try std.testing.expectApproxEqAbs(tip1.w, tip.w, 1e-3);
        try std.testing.expectApproxEqAbs(tip1.h, tip.h, 1e-3);
        const phys = Rect{ .x = tip.x * scale, .y = tip.y * scale, .w = tip.w * scale, .h = tip.h * scale };
        try std.testing.expect(glyphsInside(verts, phys) > 0);
    }

    // Dark and light draw it differently.
    const dark = t062HashIn(try o.buildVertices(base), tip1);
    var light = base;
    light.display.theme = .light;
    const light_hash = t062HashIn(try o.buildVertices(light), tip1);
    try std.testing.expect(dark != light_hash);
}

test "T076: the 「?」 and the tips are not in the export HUD vertices (T004)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var o = try t061Overlay(gpa, mf.data);
    defer o.deinit();
    const state = t061FullState(1280, 720);
    const plain = try gpa.dupe(UiVertex, try o.buildExportHudVertices(state, .{}));
    defer gpa.free(plain);
    // A pinned tip and a hover tip change nothing in the HUD.
    o.transient = .tooltip_pinned;
    o.tooltip.pinned = .representation;
    o.tooltip.hover = .colormap;
    const with_tips = try o.buildExportHudVertices(state, .{});
    try std.testing.expect(std.mem.eql(u8, std.mem.sliceAsBytes(plain), std.mem.sliceAsBytes(with_tips)));
}

test "T076 (green in T077): the 「?」 of the right panel 5, the left panel 9 and the other 3 sit in their places" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    // 5 + 9 + 3 + the export modal's 11 = the 28 of `help_texts`.
    try std.testing.expectEqual(help_texts.all_topics.len, t076_right.len + t076_left.len + t076_others.len + t076_export.len);
    const state = t061FullState(1280, 720);
    for (t076_right ++ t076_left ++ t076_others) |topic| {
        var o = try t061Overlay(gpa, mf.data);
        defer o.deinit();
        const q = try t076Reveal(&o, state, topic);
        const holder: Rect = if (std.mem.indexOfScalar(help_texts.HelpTopic, &t076_right, topic) != null)
            try t061Region(&o, state, .right_viewport)
        else if (std.mem.indexOfScalar(help_texts.HelpTopic, &t076_left, topic) != null)
            try t061Region(&o, state, .left_viewport)
        else switch (topic) {
            .background_theme => try t061Region(&o, state, .settings_card),
            .picker_open_folder => o.computeLayout(state).picker_card,
            else => try t061Region(&o, state, .timeline),
        };
        if (!t061Inside(q, holder)) {
            std.debug.print("T076: 「?」 of {s} at {any} outside {any}\n", .{ @tagName(topic), q, holder });
            return error.TestUnexpectedResult;
        }
    }
}

test "T076 (green in T082): the 11 「?」 of the export modal sit in the modal card" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    const state = t061FullState(1280, 720);
    for (t076_export) |topic| {
        var o = try t061Overlay(gpa, mf.data);
        defer o.deinit();
        const q = try t076Reveal(&o, state, topic);
        try std.testing.expect(t061Inside(q, o.computeLayout(state).export_card));
    }
}

// ---------------------------------------------------------------------------
// T079: the export modal laid out again (FR-031, FR-024, SC-011-2, SC-011-9,
// `contracts/screen-layout.md` 7, `data-model.md` 9). The rows and the
// widths are the layout tests above ("export modal layout (T079, …)"); these
// see the tabs, the labels, 「3D 表示の大きさ」, the check boxes, the footer
// and the way in from the menu. Parts are taken from the modal layer of the
// last build, so they are red until T081 lays the modal out.
// ---------------------------------------------------------------------------

/// One layer of data and a 10-step timeline at logical `w` x `h` and `scale`.
fn t079State(w: u32, h: u32, scale: f32) UiSnapshotState {
    var state = t062OpenState();
    state.width = @intFromFloat(@round(@as(f32, @floatFromInt(w)) * scale));
    state.height = @intFromFloat(@round(@as(f32, @floatFromInt(h)) * scale));
    state.ui_scale = scale;
    return state;
}

/// Presses the center of the part `id` of the modal layer.
fn t079PressPart(o: *StudioOverlay, state: UiSnapshotState, id: WidgetId) !UiEventResult {
    const p = t079Part(o, id) orelse {
        std.debug.print("T079: {s}[{d}] not drawn on the modal layer\n", .{ @tagName(id.kind), id.index });
        return error.TestUnexpectedResult;
    };
    return clickAt(o, p.rect, state);
}

/// Presses the center of the part that does `control` (`uiControlRect`).
fn t079PressControl(o: *StudioOverlay, state: UiSnapshotState, control: UiControl) !UiEventResult {
    const r = o.uiControlRect(state, control) orelse {
        std.debug.print("T079: no part for {any}\n", .{control});
        return error.TestUnexpectedResult;
    };
    return clickAt(o, r, state);
}

/// The tab on the accent face (scale 1): the one tab whose rect holds every
/// non-glyph vertex of `accent_primary` or `accent_container` in the band of
/// the tabs; `null` when there is none, or no single tab holds them all.
fn t079AccentTab(o: *const StudioOverlay, verts: []const UiVertex) ?usize {
    var tabs: [3]Rect = undefined;
    for (&tabs, 0..) |*r, k| r.* = (t079Part(o, WidgetId.at(.export_tab, k)) orelse return null).rect;
    const band = grow(.{ .x = tabs[0].x, .y = tabs[0].y, .w = tabs[2].x + tabs[2].w - tabs[0].x, .h = tabs[0].h }, 1.5, 1.5);
    var holds = [3]bool{ true, true, true };
    var any = false;
    for (verts) |v| {
        if (v.params[3] == 1.0 or !band.contains(v.pos_px[0], v.pos_px[1])) continue;
        if (!colorNear(v.color, o.tok.accent_primary) and !colorNear(v.color, o.tok.accent_container)) continue;
        any = true;
        for (tabs, 0..) |r, k| {
            if (!grow(r, 1.5, 1.5).contains(v.pos_px[0], v.pos_px[1])) holds[k] = false;
        }
    }
    if (!any) return null;
    var found: ?usize = null;
    for (holds, 0..) |h, k| {
        if (!h) continue;
        if (found != null) return null;
        found = k;
    }
    return found;
}

test "T079 (green in T081): the tab follows the format; another tab picks its first format, the same tab keeps it (FR-031, data-model.md 9)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    const state = t079State(1280, 720, 1.0);

    // Opening shows the tab of the remembered format, the only tab on the accent face.
    for (export_formats) |f| {
        var o = try t061Overlay(gpa, mf.data);
        defer o.deinit();
        o.export_settings.setFormat(f);
        o.openExportModal(null);
        const verts = try o.buildVertices(state);
        const tab = t079AccentTab(&o, verts) orelse {
            std.debug.print("T079: no tab on the accent face with {s}\n", .{@tagName(f)});
            return error.TestUnexpectedResult;
        };
        try std.testing.expectEqual(@as(usize, @intFromEnum(ExportTab.ofFormat(f))), tab);
    }

    // Another tab: its first format (PNG, APNG, MP4), the rest as a press on
    // that format; the modal stays open and the new tab is on the accent face.
    const not_first = [_]export_config.ExportFormat{ .svg, .gif, .webm };
    for (not_first) |f| {
        for (std.enums.values(ExportTab)) |tab| {
            if (tab == ExportTab.ofFormat(f)) continue;
            var o = try t061Overlay(gpa, mf.data);
            defer o.deinit();
            o.export_settings.setFormat(f);
            o.openExportModal(null);
            _ = try o.buildVertices(state);
            const before = o.export_settings;
            const res = try t079PressPart(&o, state, WidgetId.at(.export_tab, @intFromEnum(tab)));
            try std.testing.expect(res.consumed);
            try std.testing.expectEqual(UiAction.none, res.action);
            try std.testing.expect(o.isExportModalOpen());
            var want = before;
            want.setFormat(tab.firstFormat());
            try std.testing.expectEqual(want, o.export_settings);
            const verts = try o.buildVertices(state);
            try std.testing.expectEqual(@as(?usize, @intFromEnum(tab)), t079AccentTab(&o, verts));
        }
    }

    // The tab shown now: nothing changes (GIF stays GIF under 「アニメーション」).
    for (not_first) |f| {
        var o = try t061Overlay(gpa, mf.data);
        defer o.deinit();
        o.export_settings.setFormat(f);
        o.openExportModal(null);
        _ = try o.buildVertices(state);
        const before = o.export_settings;
        const res = try t079PressPart(&o, state, WidgetId.at(.export_tab, @intFromEnum(ExportTab.ofFormat(f))));
        try std.testing.expect(res.consumed);
        try std.testing.expect(o.isExportModalOpen());
        try std.testing.expectEqual(before, o.export_settings);
    }
}

test "T079 (green in T081): the chosen tab shows all its formats and no other; the 11 formats, PPM too, are reached through the tabs (UI-024)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    const state = t079State(1280, 720, 1.0);

    for (std.enums.values(ExportTab)) |tab| {
        var o = try t061Overlay(gpa, mf.data);
        defer o.deinit();
        o.export_settings.setFormat(tab.firstFormat());
        o.openExportModal(null);
        _ = try o.buildVertices(state);
        for (export_formats, 0..) |f, i| {
            const shown = t079AnyPart(&o, WidgetId.at(.export_format, i)) != null;
            const on_modal = t079Part(&o, WidgetId.at(.export_format, i)) != null;
            const want = ExportTab.ofFormat(f) == tab;
            if (shown != want or on_modal != want) {
                std.debug.print("T079: {s} on the {s} tab: drawn {}, on the modal layer {}\n", .{ export_format_labels[i], @tagName(tab), shown, on_modal });
                return error.TestUnexpectedResult;
            }
        }
    }

    // Each format: its tab, then its own part.
    var o = try t061Overlay(gpa, mf.data);
    defer o.deinit();
    o.openExportModal(null);
    var reached: usize = 0;
    var ppm = false;
    for (export_formats, 0..) |f, i| {
        _ = try o.buildVertices(state);
        _ = try t079PressPart(&o, state, WidgetId.at(.export_tab, @intFromEnum(ExportTab.ofFormat(f))));
        _ = try o.buildVertices(state);
        _ = try t079PressPart(&o, state, WidgetId.at(.export_format, i));
        try std.testing.expectEqual(f, o.export_settings.format);
        reached += 1;
        if (f == .ppm) ppm = true;
    }
    try std.testing.expectEqual(@as(usize, 11), reached);
    try std.testing.expect(ppm);
}

/// Whether the parts `kind` are shown for `format` (tabs and sizes always).
fn t079ChoicesShown(kind: WidgetKind, format: export_config.ExportFormat) bool {
    const secs = exportSectionsFor(format);
    return switch (kind) {
        .export_anim_mode => format.kind() != .still,
        .export_png_level => std.mem.indexOfScalar(ExportSection, secs, .png_compression) != null,
        .export_svg_mode => std.mem.indexOfScalar(ExportSection, secs, .svg_mode) != null,
        .export_codec => std.mem.indexOfScalar(ExportSection, secs, .codec) != null,
        .export_preset => std.mem.indexOfScalar(ExportSection, secs, .encoder_preset) != null,
        else => true,
    };
}

test "T079 (green in T081): choice labels fit their parts with 16 to spare in the 12 sizes, 「3D 表示の大きさ（7680 × 4320）」 too (FR-024, SC-011-2)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    // The widest 「3D 表示の大きさ」 (the range's ends), the presets, 「その他」.
    var size_labels: [export_size_choice_count][]const u8 = undefined;
    size_labels[0] = "3D 表示の大きさ（7680 × 4320）";
    for (export_size_presets, 1..) |p, k| size_labels[k] = p.label;
    size_labels[export_size_choice_count - 1] = "その他";
    var codec_labels: [video_codecs.len][]const u8 = undefined;
    for (video_codecs, 0..) |c, k| codec_labels[k] = c.label();
    const Choices = struct { kind: WidgetKind, labels: []const []const u8, px: u16 };
    const choices = [_]Choices{
        .{ .kind = .export_tab, .labels = &t079_tab_labels, .px = 13 },
        .{ .kind = .export_anim_mode, .labels = &gui_anim_labels, .px = 12 },
        .{ .kind = .export_size_choice, .labels = &size_labels, .px = 12 },
        .{ .kind = .export_png_level, .labels = &png_level_labels, .px = 12 },
        .{ .kind = .export_svg_mode, .labels = &svg_mode_labels, .px = 12 },
        .{ .kind = .export_codec, .labels = &codec_labels, .px = 12 },
        .{ .kind = .export_preset, .labels = &encoder_preset_labels, .px = 12 },
    };

    var fails: usize = 0;
    sc0112_notes = 0;
    for (sc0112_sizes) |size| {
        for (sc0112_scales) |scale| {
            for ([_]export_config.ExportFormat{ .png, .svg, .apng, .mp4 }) |format| {
                var o = try t061Overlay(gpa, mf.data);
                defer o.deinit();
                const state = t079State(size[0], size[1], scale);
                t079OpenModal(&o, format, false);
                _ = try o.buildVertices(state);
                var tag_buf: [96]u8 = undefined;
                const tag = std.fmt.bufPrint(&tag_buf, "T079 {d}x{d}@{d} {s}", .{ size[0], size[1], scale, @tagName(format) }) catch "T079";
                for (choices) |c| {
                    if (!t079ChoicesShown(c.kind, format)) continue;
                    for (c.labels, 0..) |label, k| {
                        const p = t079Part(&o, WidgetId.at(c.kind, k)) orelse {
                            sc0112Note("{s}: {s}[{d}] not drawn on the modal layer\n", .{ tag, @tagName(c.kind), k });
                            fails += 1;
                            continue;
                        };
                        const w = (try o.measureText(label, c.px, false)).width;
                        if (w > p.rect.w - 16.0) {
                            sc0112Note("{s}: 「{s}」 {d} wide in {s}[{d}] {d} wide\n", .{ tag, label, w, @tagName(c.kind), k, p.rect.w });
                            fails += 1;
                        }
                    }
                }
                for (export_formats, 0..) |f, i| {
                    if (ExportTab.ofFormat(f) != ExportTab.ofFormat(format)) continue;
                    const p = t079Part(&o, WidgetId.at(.export_format, i)) orelse {
                        sc0112Note("{s}: format {s} not drawn on the modal layer\n", .{ tag, export_format_labels[i] });
                        fails += 1;
                        continue;
                    };
                    const w = (try o.measureText(export_format_labels[i], 12, false)).width;
                    if (w > p.rect.w - 16.0) {
                        sc0112Note("{s}: 「{s}」 {d} wide in a part {d} wide\n", .{ tag, export_format_labels[i], w, p.rect.w });
                        fails += 1;
                    }
                }
            }
        }
    }
    try std.testing.expectEqual(@as(usize, 0), fails);
}

test "T079 (green in T081): 「3D 表示の大きさ（W × H）」 is the physical size of sceneRectPx, the right panel does not change it (FR-001, FR-031, SC-011-11)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    for (sc0112_scales) |scale| {
        var px_by_left: [2]?[2]u32 = .{ null, null };
        for ([_]bool{ true, false }) |left| {
            for ([_]bool{ true, false }) |right| {
                var o = try t061Overlay(gpa, mf.data);
                defer o.deinit();
                o.setLeftOpen(left);
                o.setRightOpen(right);
                const state = t079State(1280, 720, scale);
                o.openExportModal(null);
                const verts = try o.buildVertices(state);
                const px = shell_layout.sceneRectPx(o.shellLayout(state), scale);
                const wh = [2]u32{ std.math.clamp(px.w, 64, 7680), std.math.clamp(px.h, 64, 4320) };
                var want_buf: [64]u8 = undefined;
                const want = try std.fmt.bufPrint(&want_buf, "3D 表示の大きさ（{d} × {d}）", .{ wh[0], wh[1] });
                const p = t079Part(&o, WidgetId.at(.export_size_choice, 0)) orelse {
                    std.debug.print("T079: no 「3D 表示の大きさ」 on the modal layer @{d}\n", .{scale});
                    return error.TestUnexpectedResult;
                };
                if (!try t079TextIn(&o, verts, p.rect, scale, want, 12)) {
                    std.debug.print("T079: 「{s}」 not in {any} @{d} left {} right {}\n", .{ want, p.rect, scale, left, right });
                    return error.TestUnexpectedResult;
                }
                try std.testing.expect(!try t079TextIn(&o, verts, o.computeLayout(state).export_card, scale, "窓の大きさ", 12));
                // The same with the right panel open or closed.
                const slot = &px_by_left[@intFromBool(left)];
                if (slot.*) |seen| try std.testing.expectEqual(seen, wh) else slot.* = wh;
            }
        }
    }
    // Clamped to the range: 8000x4500 gives 7680 × 4320.
    var o = try t061Overlay(gpa, mf.data);
    defer o.deinit();
    const big = t079State(8000, 4500, 1.0);
    o.openExportModal(null);
    const verts = try o.buildVertices(big);
    const p = t079Part(&o, WidgetId.at(.export_size_choice, 0)) orelse {
        std.debug.print("T079: no 「3D 表示の大きさ」 on the modal layer at 8000x4500\n", .{});
        return error.TestUnexpectedResult;
    };
    try std.testing.expect(try t079TextIn(&o, verts, p.rect, 1.0, "3D 表示の大きさ（7680 × 4320）", 12));
}

test "T079 (green in T081): the three check boxes of 「オーバーレイ表示」 hold the three HUD toggles: their labels, a mark while on, a press flips its own (EXP-005)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    const state = t079State(1280, 720, 1.0);
    var o = try t061Overlay(gpa, mf.data);
    defer o.deinit();
    o.openExportModal(null);
    var verts = try o.buildVertices(state);
    for (export_hud_labels, 0..) |label, k| {
        const p = t079Part(&o, WidgetId.at(.export_hud_toggle, k)) orelse {
            std.debug.print("T079: check box {d} not drawn on the modal layer\n", .{k});
            return error.TestUnexpectedResult;
        };
        try std.testing.expect(try t079TextIn(&o, verts, p.rect, 1.0, label, 12));
        try std.testing.expect(t079IconIn(verts, p.rect, 1.0));
    }
    const res = try t079PressPart(&o, state, WidgetId.at(.export_hud_toggle, 1));
    try std.testing.expect(res.consumed);
    try std.testing.expectEqual(UiAction.none, res.action);
    try std.testing.expect(o.isExportModalOpen());
    try std.testing.expectEqual(export_config.ExportHudOptions{ .colorbar = true, .gizmo = false, .info = true }, o.export_settings.hud);
    verts = try o.buildVertices(state);
    for (0..export_hud_labels.len) |k| {
        const p = t079Part(&o, WidgetId.at(.export_hud_toggle, k)) orelse return error.TestUnexpectedResult;
        try std.testing.expectEqual(k != 1, t079IconIn(verts, p.rect, 1.0));
    }
    _ = try t079PressPart(&o, state, WidgetId.at(.export_hud_toggle, 1));
    try std.testing.expectEqual(export_config.ExportHudOptions{ .colorbar = true, .gizmo = true, .info = true }, o.export_settings.hud);
}

test "T079 (green in T081): 「ファイル名」 above 「保存先フォルダ」, ［閉じる］ then ［書き出し］ at the bottom right, and both still work (FR-031)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    const state = t079State(1280, 720, 1.0);
    {
        var o = try t061Overlay(gpa, mf.data);
        defer o.deinit();
        o.openExportModal(null);
        _ = try o.buildVertices(state);
        const name = t079Part(&o, .{ .kind = .export_name_field }) orelse return error.TestUnexpectedResult;
        const pick = t079Part(&o, .{ .kind = .export_pick_folder }) orelse return error.TestUnexpectedResult;
        const close = t079Part(&o, .{ .kind = .modal_close_btn }) orelse return error.TestUnexpectedResult;
        const submit = t079Part(&o, .{ .kind = .export_submit }) orelse return error.TestUnexpectedResult;
        try std.testing.expect(name.rect.y + name.rect.h <= pick.rect.y);
        try std.testing.expect(close.rect.x + close.rect.w <= submit.rect.x);
        try std.testing.expectEqual(close.rect.y, submit.rect.y);
        const res = try t079PressPart(&o, state, .{ .kind = .modal_close_btn });
        try std.testing.expectEqual(UiAction.none, res.action);
        try std.testing.expect(!o.isExportModalOpen());
    }
    var o = try t061Overlay(gpa, mf.data);
    defer o.deinit();
    o.openExportModal(null);
    _ = try o.buildVertices(state);
    const res = try t079PressPart(&o, state, .{ .kind = .export_submit });
    try std.testing.expect(res.action == .export_media);
}

test "T079: SC-011-9 at logical 800x600, 「ファイル」 > 「書き出し…」 opens the modal and the center of ［書き出し］ starts the export" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    for (sc0112_scales) |scale| {
        var o = try t061Overlay(gpa, mf.data);
        defer o.deinit();
        const state = t079State(800, 600, scale);
        _ = try o.buildVertices(state);
        _ = try t079PressControl(&o, state, .{ .menu = .file });
        _ = try o.buildVertices(state);
        _ = try t079PressControl(&o, state, .{ .command = .export_media });
        try std.testing.expect(o.isExportModalOpen());
        _ = try o.buildVertices(state);
        // The part drawn for ［書き出し］, whatever its layer: the way in is what is seen here.
        const submit = t079AnyPart(&o, .{ .kind = .export_submit }) orelse {
            std.debug.print("T079: no ［書き出し］ drawn @{d}\n", .{scale});
            return error.TestUnexpectedResult;
        };
        try std.testing.expect(t061Inside(submit.rect, .{ .x = 0.0, .y = 0.0, .w = 800.0, .h = 600.0 }));
        const res = clickAt(&o, submit.rect, state);
        try std.testing.expect(res.action == .export_media);
    }
}

// ---------------------------------------------------------------------------
// T085: the 「表示」 menu switches, the status bar values and the exporting
// screen (FR-009, FR-015, FR-030, SC-011-6, `research.md` 7). The tests named
// 「green in T088」 wait for T088; the others hold on today's code.
// The scrim is found by its color at (0, 0): the bands and panels of the
// exporting screen are the vertices before it (drawn under it).
// ---------------------------------------------------------------------------

/// Index of the first vertex of the scrim (the full-window quad of `scrim`
/// starting at (0, 0)), or `null`.
fn t085ScrimStart(verts: []const UiVertex, scrim: [4]f32) ?usize {
    for (verts, 0..) |v, i| {
        if (v.params[3] == 3.0 and colorNear(v.color, scrim) and v.pos_px[0] == 0.0 and v.pos_px[1] == 0.0) return i;
    }
    return null;
}

/// The vertices from the scrim on: the progress card and what is above it.
fn t085FromScrim(verts: []const UiVertex, scrim: [4]f32) ![]const UiVertex {
    const i = t085ScrimStart(verts, scrim) orelse {
        std.debug.print("T085: no scrim in {d} vertices\n", .{verts.len});
        return error.TestUnexpectedResult;
    };
    return verts[i..];
}

/// Vertices (any mode) whose position is inside `box`.
fn t085CountIn(verts: []const UiVertex, box: Rect) usize {
    var n: usize = 0;
    for (verts) |v| {
        if (box.contains(v.pos_px[0], v.pos_px[1])) n += 1;
    }
    return n;
}

/// The on / off mark (the check icon, mode 4) is drawn at the left of the menu item `item`.
fn t085MarkOn(verts: []const UiVertex, item: Rect) bool {
    const mark = Rect{ .x = item.x, .y = item.y, .w = menu_mark_w, .h = item.h };
    for (verts) |v| {
        if (v.params[3] == 4.0 and mark.contains(v.pos_px[0], v.pos_px[1])) return true;
    }
    return false;
}

/// Opens 「表示」, builds, and returns whether the mark of `cmd` is drawn; closes the menu again.
fn t085MarkOf(overlay: *StudioOverlay, state: UiSnapshotState, cmd: menu_model.Command) !bool {
    _ = try overlay.buildVertices(state);
    _ = try t062Press(overlay, state, .{ .menu = .view });
    const verts = try overlay.buildVertices(state);
    const item = overlay.uiControlRect(state, .{ .command = cmd }) orelse {
        std.debug.print("T085: no item for {s}\n", .{@tagName(cmd)});
        return error.TestUnexpectedResult;
    };
    const on = t085MarkOn(verts, item);
    try std.testing.expect(overlay.handleEscape());
    return on;
}

/// Opens 「表示」 and presses the item of `cmd`; returns what the press gave.
fn t085PressItem(overlay: *StudioOverlay, state: UiSnapshotState, cmd: menu_model.Command) !UiEventResult {
    _ = try overlay.buildVertices(state);
    _ = try t062Press(overlay, state, .{ .menu = .view });
    _ = try overlay.buildVertices(state);
    const c = centerOf(overlay.uiControlRect(state, .{ .command = cmd }) orelse return error.TestUnexpectedResult);
    const res = overlay.handlePointerDown(c[0], c[1], state);
    _ = overlay.handlePointerUp(c[0], c[1], state);
    return res;
}

const T085Switch = struct { cmd: menu_model.Command, default_on: bool };
/// The six switches of 「表示」 (FR-015) and their defaults.
const t085_switches = [_]T085Switch{
    .{ .cmd = .toggle_left_panel, .default_on = true },
    .{ .cmd = .toggle_right_panel, .default_on = true },
    .{ .cmd = .toggle_gizmo, .default_on = true },
    .{ .cmd = .toggle_colorbar, .default_on = true },
    .{ .cmd = .toggle_grid_floor, .default_on = false },
    .{ .cmd = .toggle_bounds_box, .default_on = false },
};

test "T085: by default the panels, the gizmo and the colorbar are on and the grid floor and the bounds box off, in the view and in the 「表示」 marks" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try t061Overlay(gpa, mf.data);
    defer overlay.deinit();
    const state = t062OpenState();

    const view = overlay.shellView();
    try std.testing.expect(view.left_open and view.right_open and view.show_gizmo and view.show_colorbar);
    try std.testing.expect(!state.display.show_grid_floor and !state.display.show_bounds_box);
    const display: DisplayConfig = .{};
    try std.testing.expect(!display.show_grid_floor and !display.show_bounds_box);
    for (t085_switches) |sw| {
        errdefer std.debug.print("T085: mark of {s}\n", .{@tagName(sw.cmd)});
        try std.testing.expectEqual(sw.default_on, try t085MarkOf(&overlay, state, sw.cmd));
    }
    // The gizmo and the legend are on the screen.
    _ = try overlay.buildVertices(state);
    try std.testing.expect(overlay.uiRegionRect(state, .legend) != null);
    const verts = try overlay.buildVertices(state);
    try std.testing.expect(t085CountIn(verts, try t061Region(&overlay, state, .gizmo)) > 0);
}

test "T085: each 「表示」 switch for the panels, the colorbar, the grid floor and the bounds box changes the screen and its mark on the next frame" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    for (t085_switches) |sw| {
        if (sw.cmd == .toggle_gizmo) continue; // the next test (T088)
        errdefer std.debug.print("T085: switch {s}\n", .{@tagName(sw.cmd)});
        var overlay = try t061Overlay(gpa, mf.data);
        defer overlay.deinit();
        var state = t062OpenState();

        _ = try overlay.buildVertices(state);
        const scene0 = try t061Region(&overlay, state, .scene);
        const vis0 = try t061Region(&overlay, state, .scene_visible);
        const legend0 = overlay.uiRegionRect(state, .legend);

        const res = try t085PressItem(&overlay, state, sw.cmd);
        // The press is seen in the next frame (FR-015: within one frame).
        try std.testing.expect(res.visual_changed);
        switch (sw.cmd) {
            .toggle_grid_floor, .toggle_bounds_box => {
                // The host turns `DisplayConfig` (FR-014); the overlay draws the mark from it.
                try std.testing.expectEqual(UiAction{ .command = sw.cmd }, res.action);
                if (sw.cmd == .toggle_grid_floor) state.display.show_grid_floor = true else state.display.show_bounds_box = true;
            },
            else => try std.testing.expectEqual(UiAction.none, res.action),
        }

        const verts = try gpa.dupe(UiVertex, try overlay.buildVertices(state));
        defer gpa.free(verts);
        switch (sw.cmd) {
            // Closing the left panel widens the 3D view area; the right one widens the visible part.
            .toggle_left_panel => try std.testing.expect((try t061Region(&overlay, state, .scene)).x < scene0.x),
            .toggle_right_panel => {
                try std.testing.expectEqual(scene0, try t061Region(&overlay, state, .scene));
                try std.testing.expect((try t061Region(&overlay, state, .scene_visible)).w > vis0.w);
            },
            .toggle_colorbar => {
                const lg = legend0 orelse return error.TestUnexpectedResult;
                try std.testing.expect(overlay.uiRegionRect(state, .legend) == null);
                try std.testing.expectEqual(@as(usize, 0), t085CountIn(verts, lg));
            },
            else => {},
        }
        try std.testing.expectEqual(!sw.default_on, try t085MarkOf(&overlay, state, sw.cmd));
    }
}

test "T085 (green in T088): 「方位ギズモを表示」 off hides the gizmo on the next frame, and its place no longer takes the pointer" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try t061Overlay(gpa, mf.data);
    defer overlay.deinit();
    const state = t062OpenState();

    var verts = try overlay.buildVertices(state);
    const box = try t061Region(&overlay, state, .gizmo);
    const c = centerOf(box);
    try std.testing.expect(t085CountIn(verts, box) > 0);
    try std.testing.expect(overlay.isPointerOverUi(c[0], c[1], state));

    const res = try t085PressItem(&overlay, state, .toggle_gizmo);
    try std.testing.expect(res.visual_changed);
    try std.testing.expectEqual(UiAction.none, res.action);
    try std.testing.expect(!overlay.shellView().show_gizmo);
    verts = try overlay.buildVertices(state);
    try std.testing.expectEqual(@as(usize, 0), t085CountIn(verts, box));
    // The 3D view gets the pointer there (no gizmo preset, not over the UI).
    try std.testing.expect(!overlay.isPointerOverUi(c[0], c[1], state));
    try std.testing.expect(!try t085MarkOf(&overlay, state, .toggle_gizmo));

    // On again: back as before.
    _ = try t085PressItem(&overlay, state, .toggle_gizmo);
    verts = try overlay.buildVertices(state);
    try std.testing.expect(t085CountIn(verts, box) > 0);
    try std.testing.expect(overlay.isPointerOverUi(c[0], c[1], state));
}

test "T085: the gizmo and the colorbar off leave the export HUD vertices as the T004 values" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    const scenes = [_]Sc0113HudScene{ .one_layer, .three_layers, .side_by_side };
    const wants = [_]*const [8]u64{ &sc011_3_hud_one_layer, &sc011_3_hud_three_layers, &sc011_3_hud_side_by_side };
    for (scenes, 0..) |scene, si| {
        for (0..8) |k| {
            errdefer std.debug.print("T085: HUD {s}[{d}]\n", .{ @tagName(scene), k });
            // The T004 values are the first build of a fresh overlay.
            var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
            defer overlay.deinit();
            overlay.setShowGizmo(false);
            overlay.setShowColorbar(false);
            try std.testing.expectEqual(wants[si][k], sc0085VertexHash(try overlay.buildExportHudVertices(sc0113HudState(scene), sc0113HudOptions(k))));
        }
    }
}

test "T085: the status bar shows 「準備完了」「読み込み中」「書き出し中」, 「メモリ: 123 MB」 or 「メモリ: —」, and 「描画: Vulkan（GPU）」 cut from the right when narrow" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try t061Overlay(gpa, mf.data);
    defer overlay.deinit();

    const gpu = "llvmpipe (LLVM 19.1.7, 256 bits)";
    const cases = [_]struct { a: UiSnapshotState.Activity, text: []const u8 }{
        .{ .a = .ready, .text = "準備完了" },
        .{ .a = .loading, .text = "読み込み中" },
        .{ .a = .exporting, .text = "書き出し中" },
    };
    for (cases) |c| {
        errdefer std.debug.print("T085: status {s}\n", .{@tagName(c.a)});
        var st = testState(true, false, 10);
        st.activity = c.a;
        st.memory_mb = 123;
        st.gpu_name = gpu;
        const verts = try overlay.buildVertices(st);
        try std.testing.expect(try t061TextIn(&overlay, verts, try t061Region(&overlay, st, .{ .status_item = 0 }), c.text, status_px, false));
        try std.testing.expect(try t061TextIn(&overlay, verts, try t061Region(&overlay, st, .{ .status_item = 1 }), "メモリ: 123 MB", status_px, false));
        try std.testing.expect(try t061TextIn(&overlay, verts, try t061Region(&overlay, st, .{ .status_item = 2 }), "描画: Vulkan（" ++ gpu ++ "）", status_px, false));
    }

    // No value from the OS.
    {
        var st = testState(true, false, 10);
        st.memory_mb = null;
        const verts = try overlay.buildVertices(st);
        try std.testing.expect(try t061TextIn(&overlay, verts, try t061Region(&overlay, st, .{ .status_item = 1 }), "メモリ: —", status_px, false));
    }

    // A long GPU name in a narrow window: the head stays, the end is cut, and
    // nothing of it reaches the 16 before ［ショートカット］.
    for ([_]u32{ 800, 640 }) |w| {
        errdefer std.debug.print("T085: narrow {d}\n", .{w});
        const long = "NVIDIA GeForce RTX 4090 Laptop GPU (a driver name long enough to be cut in a narrow window of eight hundred)";
        var st = testState(true, false, 10);
        st.width = w;
        st.height = 600;
        st.memory_mb = 4096;
        st.gpu_name = long;
        const verts = try overlay.buildVertices(st);
        const bar = try t061Region(&overlay, st, .status_bar);
        const button = try t061Region(&overlay, st, .{ .status_item = 3 });
        try std.testing.expect(t061Inside(try t061Region(&overlay, st, .{ .status_item = 2 }), bar));
        try std.testing.expect(t061Inside(button, bar));
        try std.testing.expect(try t061TextIn(&overlay, verts, bar, "描画: Vulkan（NVIDIA", status_px, false));
        try std.testing.expect(!try t061TextIn(&overlay, verts, bar, "描画: Vulkan（" ++ long ++ "）", status_px, false));
        try std.testing.expect(try t061TextIn(&overlay, verts, button, "ショートカット", status_px, false));
        for (verts) |v| {
            if (v.params[3] != 1.0 or !bar.contains(v.pos_px[0], v.pos_px[1])) continue;
            try std.testing.expect(v.pos_px[0] >= button.x - 1e-3 or v.pos_px[0] <= button.x - 16.0 + 1e-3);
        }
    }
}

test "T105 a GPU name as long as Vulkan allows is shown in full in the status text and cut from the right in the bar" {
    // 255 bytes and the NUL: `VK_MAX_PHYSICAL_DEVICE_NAME_SIZE`.
    const pad: [220]u8 = @splat('x');
    const long = "NVIDIA GeForce RTX 4090 Laptop GPU " ++ pad;
    comptime std.debug.assert(long.len == 255);
    const full = "描画: Vulkan（" ++ long ++ "）";

    var st = testState(true, false, 10);
    st.gpu_name = long;
    var status: StatusTexts = .{};
    try std.testing.expectEqualStrings(full, status.texts(st)[2]);

    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try t061Overlay(gpa, mf.data);
    defer overlay.deinit();
    st.width = 800;
    st.height = 600;
    st.memory_mb = 4096;
    const verts = try overlay.buildVertices(st);
    const bar = try t061Region(&overlay, st, .status_bar);
    try std.testing.expect(try t061TextIn(&overlay, verts, bar, "描画: Vulkan（NVIDIA", status_px, false));
    // The end of the name is not in the bar (`t061TextIn` matches up to 128 glyphs).
    try std.testing.expect(!try t061TextIn(&overlay, verts, bar, "x）", status_px, false));
}

test "T085 (green in T088): the exporting screen draws the menu bar, the toolbar, the panels and the status bar 「書き出し中」 under the scrim, closed and without hover, and they do not react (EXP-017)" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    // The host hands the state copied when the export began, with 「書き出し中」
    // (`data-model.md` 7; T089 makes it).
    var state = t061FullState(1280, 720);
    state.activity = .exporting;
    state.memory_mb = 123;
    state.gpu_name = "llvmpipe";
    const view = ExportProgressView{ .frames_done = 12, .frames_total = 60, .stage = .frames };
    const scrim = design_tokens.dark.scrim;

    var overlay = try t061Overlay(gpa, mf.data);
    defer overlay.deinit();
    _ = try overlay.buildVertices(state);
    overlay.beginExportProgress();
    const verts = try gpa.dupe(UiVertex, try overlay.buildExportProgressVertices(state, view));
    defer gpa.free(verts);
    const s0 = t085ScrimStart(verts, scrim) orelse return error.TestUnexpectedResult;
    const under = verts[0..s0];

    // The bands and the panels are under the scrim (FR-009).
    for ([_]UiRegion{ .menu_bar, .toolbar, .left_panel, .right_panel, .status_bar }) |r| {
        errdefer std.debug.print("T085: nothing of {s} under the scrim\n", .{@tagName(r)});
        try std.testing.expect(t085CountIn(under, try t061Region(&overlay, state, r)) > 0);
    }
    for (menu_model.all_menus) |m| {
        errdefer std.debug.print("T085: menu name {s}\n", .{@tagName(m)});
        try std.testing.expect(try t062TextIn(&overlay, under, overlay.uiControlRect(state, .{ .menu = m }).?, menu_model.menuLabel(m)));
    }
    try std.testing.expect(try t062TextIn(&overlay, under, try t061Region(&overlay, state, .left_panel), "a.vtu"));
    try std.testing.expect(try t061TextIn(&overlay, under, try t061Region(&overlay, state, .{ .status_item = 0 }), "書き出し中", status_px, false));
    try std.testing.expect(try t061TextIn(&overlay, under, try t061Region(&overlay, state, .{ .status_item = 1 }), "メモリ: 123 MB", status_px, false));
    // The card is still above them.
    try std.testing.expect(try t061TextIn(&overlay, verts[s0..], StudioOverlay.exportProgressHeadingRect(overlay.computeLayout(state).export_result_card), "書き出し中...", 18, false));

    // Pressing them does nothing, opens nothing, and shows no hover or press (EXP-017).
    const controls = [_]UiControl{ .{ .menu = .view }, .{ .command = .open_file }, .{ .section = .layers }, .status_shortcuts };
    for (controls) |control| {
        errdefer std.debug.print("T085: pressing {any}\n", .{control});
        const c = centerOf(overlay.uiControlRect(state, control) orelse return error.TestUnexpectedResult);
        _ = overlay.handlePointerMove(c[0], c[1], state);
        const down = overlay.handlePointerDown(c[0], c[1], state);
        try std.testing.expectEqual(UiAction.none, down.action);
        try std.testing.expect(down.consumed);
        const again = try overlay.buildExportProgressVertices(state, view);
        try std.testing.expect(std.mem.eql(u8, std.mem.sliceAsBytes(verts), std.mem.sliceAsBytes(again)));
        _ = overlay.handlePointerUp(c[0], c[1], state);
        try std.testing.expectEqual(Transient.none, overlay.transient);
        try std.testing.expectEqual(@as(?menu_model.MenuId, null), overlay.menu_state.open);
        try std.testing.expectEqual(ExportModalPhase.exporting_progress, overlay.exportModalPhase());
    }
    try std.testing.expect(std.mem.eql(u8, std.mem.sliceAsBytes(verts), std.mem.sliceAsBytes(try overlay.buildExportProgressVertices(state, view))));

    // A menu open and a part under the pointer when the export begins: the
    // menu is not drawn and the part has no hover (`research.md` 7).
    var opened = try t061Overlay(gpa, mf.data);
    defer opened.deinit();
    _ = try opened.buildVertices(state);
    const tb = centerOf(opened.uiControlRect(state, .{ .command = .open_file }).?);
    _ = opened.handlePointerMove(tb[0], tb[1], state);
    _ = try t062Press(&opened, state, .{ .menu = .view });
    opened.beginExportProgress();
    const v2 = try opened.buildExportProgressVertices(state, view);
    const s2 = t085ScrimStart(v2, scrim) orelse return error.TestUnexpectedResult;
    try std.testing.expect(std.mem.eql(u8, std.mem.sliceAsBytes(under), std.mem.sliceAsBytes(v2[0..s2])));
}

// ---------------------------------------------------------------------------
// T092: the compact forms (FR-025〜FR-027, `contracts/screen-layout.md` 1・2.3):
// the icon-only toolbar below a logical width of 800 with the label as a tip
// on hover, the compact playback bar below a visible width of 470, and the
// panels that a narrow window does not close.
// ---------------------------------------------------------------------------

fn t092Overlay(font: []const u8) !StudioOverlay {
    var overlay = try sc0085Overlay(std.testing.allocator, font);
    overlay.record_parts = true;
    return overlay;
}

test "T092: the toolbar is icon-only below a logical width of 800 at any scale, as the shell says" {
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var icon_only_buttons: usize = 0;
    for (toolbar_buttons) |btn| {
        if (btn.compact_icon != null) icon_only_buttons += 1;
    }
    // ［開く］［書き出し］ at least (the viewpoints with their icons).
    try std.testing.expect(icon_only_buttons >= 2);
    for ([_]u32{ 1280, 800, 799, 640, 480 }) |lw| {
        for (sc0112_scales) |scale| {
            var overlay = try t092Overlay(mf.data);
            defer overlay.deinit();
            const state = sc0112State(.no_data, .{ lw, 600 }, scale);
            const verts = try overlay.buildVertices(state);
            const layout = overlay.computeLayout(state);
            const compact = overlay.shellLayout(state).toolbar_compact;
            try std.testing.expectEqual(compact, StudioOverlay.toolbarCompact(layout.toolbar));
            try std.testing.expectEqual(lw < 800, compact);
            var prev_right: f32 = -1.0;
            for (toolbar_buttons, 0..) |btn, idx| {
                const r = StudioOverlay.toolbarButtonRect(layout.toolbar, idx);
                const icon_only = compact and btn.compact_icon != null;
                try std.testing.expectEqual(if (icon_only) toolbar_compact_btn_w else btn.width, r.w);
                // Drawn where it is pressed (FR-026).
                const i = sc0112FindPart(overlay.drawn_parts.items, r) orelse return error.TestUnexpectedResult;
                try std.testing.expect(overlay.drawn_parts.items[i].id.eql(WidgetId.at(.toolbar, idx)));
                // From 640 the buttons stay in the window and side by side (586
                // wide), from 480 too when the viewpoints are icon-only (444).
                if (lw >= 640 or (lw >= 480 and icon_only_buttons == 7)) {
                    try std.testing.expect(r.x >= prev_right and r.x + r.w <= @as(f32, @floatFromInt(lw)));
                    prev_right = r.x + r.w;
                }
                // The label is not drawn on an icon-only button (scale 1: logical = physical).
                if (scale == 1.0 and btn.compact_icon != null) {
                    try std.testing.expectEqual(!icon_only, try t061TextIn(&overlay, verts, r, btn.label, 13, false));
                }
            }
        }
    }
}

test "T092: hovering an icon-only toolbar button shows its label as a tip in the window" {
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    for ([_][2]u32{ .{ 640, 480 }, .{ 320, 240 }, .{ 800, 600 } }) |size| {
        for (sc0112_scales) |scale| {
            var overlay = try t092Overlay(mf.data);
            defer overlay.deinit();
            const state = sc0112State(.one_layer, size, scale);
            _ = try overlay.buildVertices(state);
            const layout = overlay.computeLayout(state);
            for (toolbar_buttons, 0..) |btn, idx| {
                const r = StudioOverlay.toolbarButtonRect(layout.toolbar, idx);
                const c = centerOf(r);
                _ = overlay.handlePointerMove(c[0] * scale, c[1] * scale, state);
                // Below a logical width of 480 the groups overlap (440 wide at the
                // least; the toolbar test above keeps them side by side from 480
                // only): a button whose center is under another one is not hovered there.
                if (!overlay.hover_id.eql(WidgetId.at(.toolbar, idx))) {
                    try std.testing.expect(size[0] < 480);
                    continue;
                }
                const verts = try overlay.buildVertices(state);
                const shown = overlay.toolbarLabelTipIndex(layout);
                if (size[0] < 800 and btn.compact_icon != null) {
                    try std.testing.expectEqual(@as(?usize, idx), shown);
                    const tip = try overlay.toolbarLabelTipRect(layout, idx);
                    try std.testing.expect(tip.x >= 0.0 and tip.y >= 0.0);
                    try std.testing.expect(tip.x + tip.w <= layout.screen_w and tip.y + tip.h <= layout.screen_h);
                    if (scale == 1.0) try std.testing.expect(try t061TextIn(&overlay, verts, tip, btn.label, tip_title_px, false));
                } else {
                    try std.testing.expectEqual(@as(?usize, null), shown);
                }
            }
            // Off the toolbar: no tip.
            const away = centerOf(layout.shell.scene_visible);
            _ = overlay.handlePointerMove(away[0] * scale, away[1] * scale, state);
            _ = try overlay.buildVertices(state);
            try std.testing.expectEqual(@as(?usize, null), overlay.toolbarLabelTipIndex(layout));
        }
    }
}

test "T092: the compact playback bar below a visible width of 470: the icon-only play button, the counter in the row under the buttons" {
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    for ([_][2]u32{ .{ 800, 600 }, .{ 960, 540 }, .{ 1280, 720 } }) |size| {
        for (sc0112_scales) |scale| {
            var overlay = try t092Overlay(mf.data);
            defer overlay.deinit();
            const state = sc0112State(.one_layer, size, scale);
            const verts = try overlay.buildVertices(state);
            const layout = overlay.computeLayout(state);
            const shell = overlay.shellLayout(state);
            const bar = layout.timeline_bar;
            const compact = shell.timeline_compact;
            try std.testing.expectEqual(size[0] != 1280, compact);
            try std.testing.expectEqual(compact, StudioOverlay.timelineCompact(bar));
            try std.testing.expectEqual(@as(f32, if (compact) 88.0 else 68.0), bar.h);
            const want_w = if (compact) [_]f32{ 34, 34, 34, 58, 68 } else [_]f32{ 34, 78, 34, 58, 68 };
            for (want_w, 0..) |w, k| {
                const r = StudioOverlay.timelineBtnRect(bar, k);
                try std.testing.expectEqual(w, r.w);
                try std.testing.expect(r.x >= bar.x and r.x + r.w <= bar.x + bar.w);
                const i = sc0112FindPart(overlay.drawn_parts.items, r) orelse return error.TestUnexpectedResult;
                try std.testing.expect(overlay.drawn_parts.items[i].id.eql(WidgetId.at(.timeline_btn, k)));
            }
            const help = StudioOverlay.fpsHelpRect(bar);
            try std.testing.expect(help.x + help.w <= bar.x + bar.w);
            const scrub = StudioOverlay.timelineScrubRect(bar);
            try std.testing.expect(scrub.y + scrub.h <= bar.y + bar.h);
            if (compact) {
                const row = StudioOverlay.timelineCounterRowRect(bar);
                const btn = StudioOverlay.timelineBtnRect(bar, 0);
                try std.testing.expect(row.y >= btn.y + btn.h and scrub.y >= row.y + row.h);
                try std.testing.expect(row.x + row.w <= bar.x + bar.w);
            }
            if (scale == 1.0) {
                const play = StudioOverlay.timelineBtnRect(bar, 1);
                try std.testing.expectEqual(!compact, try t061TextIn(&overlay, verts, play, "再生", 12, false));
                // 「003 / 010」 (step 3 of 10): in the row under the buttons (compact), right of them otherwise.
                const counter_box = if (compact) StudioOverlay.timelineCounterRowRect(bar) else Rect{ .x = bar.x, .y = bar.y + 8.0, .w = bar.w, .h = 26.0 };
                try std.testing.expect(try t061TextIn(&overlay, verts, counter_box, "003 / 010", 13, true));
            }
        }
    }
}

test "T092: a narrow window does not close the panels" {
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    for ([_][2]u32{ .{ 800, 600 }, .{ 640, 480 }, .{ 480, 360 }, .{ 320, 240 } }) |size| {
        for ([_]f32{ 1.0, 2.0 }) |scale| {
            var overlay = try t092Overlay(mf.data);
            defer overlay.deinit();
            const state = sc0112State(.one_layer, size, scale);
            _ = try overlay.buildVertices(state);
            try std.testing.expect(overlay.shell_view.left_open and overlay.shell_view.right_open);
            const shell = overlay.shellLayout(state);
            const lw = @as(f32, @floatFromInt(size[0]));
            const want_pw = std.math.clamp((lw - 320.0) / 2.0, 200.0, 260.0);
            const left = try t061Region(&overlay, state, .left_panel);
            const right = try t061Region(&overlay, state, .right_panel);
            try std.testing.expectApproxEqAbs(want_pw, left.w, 1.0 / 64.0);
            try std.testing.expectApproxEqAbs(want_pw, right.w, 1.0 / 64.0);
            try std.testing.expect(shell.left_panel != null and shell.right_panel != null);
        }
    }
}

// T118・T119 (`011-ui-redesign` Phase 20): `contracts/screen-layout.md` 6 (2026-12-15),
// LAYER-009, FR-013, FR-018.

const t118_layer_rows = [_]LayerRowView{
    .{ .id = 21, .name = "turbine_case_a_long_name.vtu", .visible = true, .representation = .auto, .step_count = 10, .active = true },
    .{ .id = 22, .name = "turbine_case_b_long_name.vtu", .visible = true, .representation = .surface, .step_count = 10, .active = false },
    .{ .id = 23, .name = "turbine_case_c_long_name.vtu", .visible = true, .representation = .points, .step_count = 10, .active = false },
    .{ .id = 24, .name = "d.vtu", .visible = true, .representation = .auto, .step_count = 10, .active = false },
    .{ .id = 25, .name = "e.vtu", .visible = true, .representation = .auto, .step_count = 10, .active = false },
    .{ .id = 26, .name = "f.vtu", .visible = true, .representation = .auto, .step_count = 10, .active = false },
};

test "T118 (Phase 20) side-by-side pane labels shrink into the pane's visible part, none below 48 wide" {
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try t061Overlay(gpa, mf.data);
    defer overlay.deinit();
    overlay.setLeftOpen(true);
    overlay.setRightOpen(true);

    const Case = struct { w: u32, h: u32, n: usize };
    // SC-011-2's small windows with 2 and 3 layers, and 6 layers at 800x600
    // (the third column is all under the right panel).
    const cases = [_]Case{
        .{ .w = 800, .h = 600, .n = 2 }, .{ .w = 800, .h = 600, .n = 3 },
        .{ .w = 960, .h = 540, .n = 2 }, .{ .w = 960, .h = 540, .n = 3 },
        .{ .w = 800, .h = 600, .n = 6 },
    };
    var shrunk: usize = 0;
    var hidden: usize = 0;
    var hidden_zero: usize = 0;
    for (cases) |c| {
        var state = t061FullState(c.w, c.h);
        state.layers = t118_layer_rows[0..c.n];
        state.layer_count = c.n;
        state.comparison.layout = .side_by_side;
        _ = try overlay.buildVertices(state);
        const shell = overlay.shellLayout(state);
        const scene = shell.scene;
        const vis = shell.scene_visible;
        const grid = layer_manager.computeComparisonPanes(scene.w, scene.h, c.n);
        try std.testing.expectEqual(c.n, grid.slice().len);
        for (grid.slice()) |pane| {
            const pane_x = scene.x + pane.rect.x;
            const x0 = @max(pane_x, vis.x);
            const x1 = @min(pane_x + pane.rect.w, vis.x + vis.w);
            const part = Rect{ .x = x0, .y = scene.y + pane.rect.y, .w = @max(0.0, x1 - x0), .h = pane.rect.h };
            const want_w = @min(220.0, part.w - 24.0);
            const label = overlay.uiRegionRect(state, .{ .pane_label = @intCast(pane.visible_ordinal) });
            if (want_w < 48.0) {
                if (label) |l| {
                    std.debug.print("T118: {d}x{d} {d} layers, pane {d}: visible {d} wide, label {any}\n", .{ c.w, c.h, c.n, pane.visible_ordinal, part.w, l });
                    return error.TestUnexpectedResult;
                }
                hidden += 1;
                if (part.w <= 0.0) hidden_zero += 1;
                continue;
            }
            const l = label orelse {
                std.debug.print("T118: {d}x{d} {d} layers, pane {d}: no label in {d} wide\n", .{ c.w, c.h, c.n, pane.visible_ordinal, part.w });
                return error.TestUnexpectedResult;
            };
            if (!t061Inside(l, part) or !t061Inside(l, vis)) {
                std.debug.print("T118: {d}x{d} {d} layers, pane {d}: label {any} out of {any}\n", .{ c.w, c.h, c.n, pane.visible_ordinal, l, part });
                return error.TestUnexpectedResult;
            }
            try t061Near(want_w, l.w);
            if (part.w < 120.0) shrunk += 1;
        }
    }
    // Every kind of pane was met: shrunk, not shown, and not shown with nothing visible.
    try std.testing.expect(shrunk >= 1);
    try std.testing.expect(hidden >= 1);
    try std.testing.expect(hidden_zero >= 1);
}

test "T119 (Phase 20) the macOS shortcut list adds Ctrl+Z after ⌘Z; Linux and Windows lists stay" {
    inline for (.{ menu_model.Os.linux, menu_model.Os.windows }) |os| {
        const rows = helpShortcutsFor(os);
        try std.testing.expectEqual(help_shortcuts_common.len, rows.len);
        for (rows, help_shortcuts_common) |got, want| {
            try std.testing.expectEqualStrings(want.name, got.name);
            try std.testing.expectEqualStrings(helpShortcutKeys(want, os), helpShortcutKeys(got, os));
            try std.testing.expect(std.mem.indexOf(u8, helpShortcutKeys(got, os), "⌃") == null);
        }
    }

    const mac = helpShortcutsFor(.macos);
    try std.testing.expectEqual(help_shortcuts_common.len + 1, mac.len);
    var ctrl_z_at: ?usize = null;
    for (mac, 0..) |row, i| {
        if (std.mem.eql(u8, helpShortcutKeys(row, .macos), "⌃Z")) ctrl_z_at = i;
    }
    const at = ctrl_z_at orelse return error.TestUnexpectedResult;
    // Right after the ⌘Z row, under the same name.
    try std.testing.expect(at >= 1);
    try std.testing.expectEqualStrings("⌘Z", helpShortcutKeys(mac[at - 1], .macos));
    try std.testing.expectEqualStrings(mac[at - 1].name, mac[at].name);
    try std.testing.expectEqualStrings("レイヤーの削除を元に戻す", mac[at].name);
    // The rest is the common list in order.
    for (help_shortcuts_common, 0..) |want, k| {
        const got = mac[if (k < at) k else k + 1];
        try std.testing.expectEqualStrings(want.name, got.name);
        try std.testing.expectEqualStrings(helpShortcutKeys(want, .macos), helpShortcutKeys(got, .macos));
    }
    // The key it lists is the one macOS takes (FR-013).
    try std.testing.expectEqual(@as(?menu_model.Command, .undo_layer_removal), menu_model.commandForKey(.character, 'z', .{ .ctrl = true }, .macos));
}

test "pin (refactor step 6): GuiAnimMode.fromAnimationMode and GuiAnimMode.selectable over every value" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    try std.testing.expectEqual(@as(?GuiAnimMode, null), GuiAnimMode.fromAnimationMode(.snapshot));
    try std.testing.expectEqual(@as(?GuiAnimMode, .timeseries), GuiAnimMode.fromAnimationMode(.timeseries));
    try std.testing.expectEqual(@as(?GuiAnimMode, .turntable), GuiAnimMode.fromAnimationMode(.turntable));
    try std.testing.expectEqual(@as(?GuiAnimMode, .slice_sweep), GuiAnimMode.fromAnimationMode(.slice_sweep));

    try std.testing.expect(!GuiAnimMode.selectable(.timeseries, 0));
    try std.testing.expect(!GuiAnimMode.selectable(.timeseries, 1));
    try std.testing.expect(GuiAnimMode.selectable(.timeseries, 2));
    try std.testing.expect(GuiAnimMode.selectable(.timeseries, 100));
    try std.testing.expect(GuiAnimMode.selectable(.turntable, 0));
    try std.testing.expect(GuiAnimMode.selectable(.turntable, 1));
    try std.testing.expect(GuiAnimMode.selectable(.turntable, 2));
    try std.testing.expect(GuiAnimMode.selectable(.slice_sweep, 0));
    try std.testing.expect(GuiAnimMode.selectable(.slice_sweep, 1));
    try std.testing.expect(GuiAnimMode.selectable(.slice_sweep, 2));
}

test "pin (refactor step 6): activeLayerRow by layer list length, layer_count, and active flags" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    const base = testState(true, false, 3);
    const row_a = LayerRowView{ .id = 7, .name = "a.vtu", .visible = true, .representation = .surface, .step_count = 3, .active = false };
    const row_b = LayerRowView{ .id = 9, .name = "b.vtu", .visible = true, .representation = .surface, .step_count = 5, .active = true };
    const row_c = LayerRowView{ .id = 11, .name = "c.vtu", .visible = true, .representation = .points, .step_count = 1, .active = true };
    const rows_b = [_]LayerRowView{row_b};
    const rows_ab = [_]LayerRowView{ row_a, row_b };
    const rows_aa = [_]LayerRowView{ row_a, row_a };
    const rows_abc = [_]LayerRowView{ row_a, row_b, row_c };

    // No layers at all.
    try std.testing.expectEqual(@as(?LayerRowView, null), activeLayerRow(base));

    // A single active row with layer_count 0 or 1: null.
    var s1 = base;
    s1.layers = &rows_b;
    s1.layer_count = 0;
    try std.testing.expectEqual(@as(?LayerRowView, null), activeLayerRow(s1));
    s1.layer_count = 1;
    try std.testing.expectEqual(@as(?LayerRowView, null), activeLayerRow(s1));

    // A single active row but layer_count 2: the row is returned.
    s1.layer_count = 2;
    try std.testing.expectEqual(@as(u32, 9), activeLayerRow(s1).?.id);

    // Two rows, the second active: id 9.
    var s2 = base;
    s2.layers = &rows_ab;
    s2.layer_count = 2;
    try std.testing.expectEqual(@as(u32, 9), activeLayerRow(s2).?.id);
    try std.testing.expectEqualStrings("b.vtu", activeLayerRow(s2).?.name);

    // Two rows with layer_count 0 (only the list length counts): still id 9.
    s2.layer_count = 0;
    try std.testing.expectEqual(@as(u32, 9), activeLayerRow(s2).?.id);

    // Two rows, none active: null.
    var s3 = base;
    s3.layers = &rows_aa;
    s3.layer_count = 2;
    try std.testing.expectEqual(@as(?LayerRowView, null), activeLayerRow(s3));

    // Two active rows: the first one (id 9) wins.
    var s4 = base;
    s4.layers = &rows_abc;
    s4.layer_count = 3;
    try std.testing.expectEqual(@as(u32, 9), activeLayerRow(s4).?.id);
}

test "pin (refactor step 6): pickerEntryLessThan orders folders first, then by order" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    var n_dir = "zz_dir".*;
    var n_s2 = "step_2.vtk".*;
    var n_s10 = "step_10.vtk".*;
    const dir = PickerEntry{ .name = &n_dir, .is_dir = true, .mtime_ns = 1 };
    const s2_old = PickerEntry{ .name = &n_s2, .is_dir = false, .mtime_ns = 100 };
    const s10_new = PickerEntry{ .name = &n_s10, .is_dir = false, .mtime_ns = 200 };
    const s10_same = PickerEntry{ .name = &n_s10, .is_dir = false, .mtime_ns = 100 };

    // Folders before files in both orders, whatever the name or time.
    try std.testing.expect(pickerEntryLessThan(.modified_desc, dir, s10_new));
    try std.testing.expect(!pickerEntryLessThan(.modified_desc, s10_new, dir));
    try std.testing.expect(pickerEntryLessThan(.name_asc, dir, s2_old));
    try std.testing.expect(!pickerEntryLessThan(.name_asc, s2_old, dir));

    // modified_desc: newer first.
    try std.testing.expect(pickerEntryLessThan(.modified_desc, s10_new, s2_old));
    try std.testing.expect(!pickerEntryLessThan(.modified_desc, s2_old, s10_new));
    // modified_desc with equal times: natural name order (step_2 < step_10).
    try std.testing.expect(pickerEntryLessThan(.modified_desc, s2_old, s10_same));
    try std.testing.expect(!pickerEntryLessThan(.modified_desc, s10_same, s2_old));

    // name_asc: natural name order, time ignored.
    try std.testing.expect(pickerEntryLessThan(.name_asc, s2_old, s10_new));
    try std.testing.expect(!pickerEntryLessThan(.name_asc, s10_new, s2_old));

    // Equal entries are not less than each other.
    try std.testing.expect(!pickerEntryLessThan(.name_asc, s2_old, s2_old));
    try std.testing.expect(!pickerEntryLessThan(.modified_desc, s2_old, s2_old));
}

test "pin (refactor step 6): StudioOverlay.scalarCardColorbarRect with and without the step line" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    const card = Rect{ .x = 10.0, .y = 20.0, .w = 200.0, .h = 300.0 };
    const no_step = StudioOverlay.scalarCardColorbarRect(card, false);
    try std.testing.expectEqual(@as(f32, 24.0), no_step.x);
    try std.testing.expectEqual(@as(f32, 112.0), no_step.y);
    try std.testing.expectEqual(@as(f32, 22.0), no_step.w);
    try std.testing.expectEqual(@as(f32, 192.0), no_step.h);

    const with_step = StudioOverlay.scalarCardColorbarRect(card, true);
    try std.testing.expectEqual(@as(f32, 24.0), with_step.x);
    try std.testing.expectEqual(@as(f32, 130.0), with_step.y);
    try std.testing.expectEqual(@as(f32, 22.0), with_step.w);
    try std.testing.expectEqual(@as(f32, 174.0), with_step.h);

    // A short card keeps the 60 px minimum height.
    const short = StudioOverlay.scalarCardColorbarRect(.{ .x = 0.0, .y = 0.0, .w = 50.0, .h = 100.0 }, false);
    try std.testing.expectEqual(@as(f32, 92.0), short.y);
    try std.testing.expectEqual(@as(f32, 60.0), short.h);
    const short_step = StudioOverlay.scalarCardColorbarRect(.{ .x = 0.0, .y = 0.0, .w = 50.0, .h = 100.0 }, true);
    try std.testing.expectEqual(@as(f32, 110.0), short_step.y);
    try std.testing.expectEqual(@as(f32, 60.0), short_step.h);
}

test "pin (refactor step 6): StudioOverlay simple setters closeFpsPopup, isLayerPanelOpen, setFullscreen, clearExportBanner" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    // StudioOverlay.closeFpsPopup: with the FPS popup as the transient, both go.
    overlay.fps_popup_open = true;
    overlay.transient = .fps_popup;
    overlay.closeFpsPopup();
    try std.testing.expect(!overlay.fps_popup_open);
    try std.testing.expect(!overlay.isFpsPopupOpen());
    try std.testing.expectEqual(std.meta.Tag(Transient).none, std.meta.activeTag(overlay.transient));
    // Another transient stays open; only the flag is cleared.
    overlay.fps_popup_open = true;
    overlay.transient = .settings_card;
    overlay.closeFpsPopup();
    try std.testing.expect(!overlay.fps_popup_open);
    try std.testing.expectEqual(std.meta.Tag(Transient).settings_card, std.meta.activeTag(overlay.transient));

    // StudioOverlay.isLayerPanelOpen: false by default, follows the field.
    try std.testing.expect(!overlay.isLayerPanelOpen());
    overlay.layer_panel_open = true;
    try std.testing.expect(overlay.isLayerPanelOpen());
    overlay.layer_panel_open = false;
    try std.testing.expect(!overlay.isLayerPanelOpen());

    // StudioOverlay.setFullscreen: false by default, sets shell_view.fullscreen.
    try std.testing.expect(!overlay.shell_view.fullscreen);
    overlay.setFullscreen(true);
    try std.testing.expect(overlay.shell_view.fullscreen);
    overlay.setFullscreen(true);
    try std.testing.expect(overlay.shell_view.fullscreen);
    overlay.setFullscreen(false);
    try std.testing.expect(!overlay.shell_view.fullscreen);

    // StudioOverlay.clearExportBanner: hides a shown banner and bumps export_generation once.
    try overlay.showExportBanner("/tmp/out/result.mp4", .none);
    try std.testing.expectEqualStrings("/tmp/out/result.mp4", overlay.exportBannerPath().?);
    const gen_shown = overlay.export_generation;
    overlay.clearExportBanner();
    try std.testing.expectEqual(@as(?[]const u8, null), overlay.exportBannerPath());
    try std.testing.expect(!overlay.banner_visible);
    try std.testing.expectEqual(gen_shown +% 1, overlay.export_generation);
    // A second clear with the banner hidden changes nothing.
    overlay.clearExportBanner();
    try std.testing.expect(!overlay.banner_visible);
    try std.testing.expectEqual(gen_shown +% 1, overlay.export_generation);
}

test "pin (refactor step 6): StudioOverlay.setPickerSortOrder re-sorts the listed entries" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();
    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();

    // Entries in modified_desc order (the default): dir, newest file, older files.
    const specs = [_]struct { name: []const u8, is_dir: bool, mtime: i128 }{
        .{ .name = "folder", .is_dir = true, .mtime = 1 },
        .{ .name = "step_10.vtk", .is_dir = false, .mtime = 300 },
        .{ .name = "step_2.vtk", .is_dir = false, .mtime = 200 },
        .{ .name = "step_1.vtk", .is_dir = false, .mtime = 100 },
    };
    for (specs) |s| {
        const name = try gpa.dupe(u8, s.name);
        overlay.entries.append(gpa, .{ .name = name, .is_dir = s.is_dir, .mtime_ns = s.mtime }) catch |err| {
            gpa.free(name);
            return err;
        };
    }
    try std.testing.expectEqual(FilePickerSortOrder.modified_desc, overlay.pickerSortOrder());

    // The same order: nothing changes (no re-sort, scroll, or generation bump).
    overlay.scroll_offset = 4;
    const gen0 = overlay.picker_generation;
    overlay.setPickerSortOrder(.modified_desc);
    try std.testing.expectEqual(@as(usize, 4), overlay.scroll_offset);
    try std.testing.expectEqual(gen0, overlay.picker_generation);
    try std.testing.expectEqualStrings("step_10.vtk", overlay.entries.items[1].name);

    // name_asc: natural name order after the folder, scroll reset, generation +1.
    overlay.setPickerSortOrder(.name_asc);
    try std.testing.expectEqual(FilePickerSortOrder.name_asc, overlay.pickerSortOrder());
    try std.testing.expectEqual(@as(usize, 0), overlay.scroll_offset);
    try std.testing.expectEqual(gen0 +% 1, overlay.picker_generation);
    try std.testing.expectEqualStrings("folder", overlay.entries.items[0].name);
    try std.testing.expectEqualStrings("step_1.vtk", overlay.entries.items[1].name);
    try std.testing.expectEqualStrings("step_2.vtk", overlay.entries.items[2].name);
    try std.testing.expectEqualStrings("step_10.vtk", overlay.entries.items[3].name);

    // Back to modified_desc: newest first again, generation +1 more.
    overlay.scroll_offset = 2;
    overlay.setPickerSortOrder(.modified_desc);
    try std.testing.expectEqual(@as(usize, 0), overlay.scroll_offset);
    try std.testing.expectEqual(gen0 +% 2, overlay.picker_generation);
    try std.testing.expectEqualStrings("folder", overlay.entries.items[0].name);
    try std.testing.expectEqualStrings("step_10.vtk", overlay.entries.items[1].name);
    try std.testing.expectEqualStrings("step_2.vtk", overlay.entries.items[2].name);
    try std.testing.expectEqualStrings("step_1.vtk", overlay.entries.items[3].name);
}

test "pin (refactor step 6): StudioOverlay.openPicker in both modes resets state and lists the folder" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    const gpa = std.testing.allocator;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.createDir(std.testing.io, "child", .default_dir);
    {
        const f1 = try tmp.dir.createFile(std.testing.io, "a.vtk", .{});
        f1.close(std.testing.io);
        const f2 = try tmp.dir.createFile(std.testing.io, "notes.txt", .{});
        f2.close(std.testing.io);
    }
    var dir_path_buf: [4096]u8 = undefined;
    const dir_len = try tmp.dir.realPath(std.testing.io, &dir_path_buf);
    const tmp_path = dir_path_buf[0..dir_len];

    var overlay = try StudioOverlay.init(std.testing.io, gpa, mf.data, 1024);
    defer overlay.deinit();
    // Fill the shortcut bar first so `openPicker` does not read the process environment.
    try overlay.setShortcutInputs(.{});
    overlay.navigateToSlice(tmp_path);

    // Dirty the state that openPicker resets.
    overlay.fps_popup_open = true;
    overlay.transient = .fps_popup;
    overlay.scroll_offset = 5;
    overlay.picker_for_open_folder = true;
    overlay.dragging_slice = true;
    overlay.dragging_timeline = true;
    overlay.dragging_point_size = true;
    overlay.dragging_line_width = true;
    overlay.dragging_export = .crf;
    overlay.dragging_picker_scroll = true;
    overlay.picker_text_focus = .search;

    const gen0 = overlay.picker_generation;
    overlay.openPicker(.choose_folder);
    try std.testing.expect(overlay.isFilePickerOpen());
    try std.testing.expectEqual(PickerMode.choose_folder, overlay.pickerMode());
    try std.testing.expect(!overlay.fps_popup_open);
    try std.testing.expectEqual(std.meta.Tag(Transient).none, std.meta.activeTag(overlay.transient));
    try std.testing.expectEqual(@as(usize, 0), overlay.scroll_offset);
    try std.testing.expect(!overlay.picker_for_open_folder);
    try std.testing.expect(!overlay.dragging_slice);
    try std.testing.expect(!overlay.dragging_timeline);
    try std.testing.expect(!overlay.dragging_point_size);
    try std.testing.expect(!overlay.dragging_line_width);
    try std.testing.expectEqual(ExportDrag.none, overlay.dragging_export);
    try std.testing.expect(!overlay.dragging_picker_scroll);
    try std.testing.expectEqual(PickerTextField.none, overlay.picker_text_focus);
    // Shortcuts were already set: one refresh (+1) and the open itself (+1).
    try std.testing.expectEqual(gen0 +% 2, overlay.picker_generation);
    // Folder mode lists folders only.
    try std.testing.expectEqual(@as(usize, 1), overlay.entries.items.len);
    try std.testing.expectEqualStrings("child", overlay.entries.items[0].name);
    try std.testing.expect(overlay.entries.items[0].is_dir);

    overlay.closeFilePicker();
    const gen1 = overlay.picker_generation;
    overlay.openPicker(.open_file);
    try std.testing.expect(overlay.isFilePickerOpen());
    try std.testing.expectEqual(PickerMode.open_file, overlay.pickerMode());
    try std.testing.expectEqual(gen1 +% 2, overlay.picker_generation);
    // File mode: the folder first, then openable files (notes.txt excluded).
    try std.testing.expectEqual(@as(usize, 2), overlay.entries.items.len);
    try std.testing.expectEqualStrings("child", overlay.entries.items[0].name);
    try std.testing.expectEqualStrings("a.vtk", overlay.entries.items[1].name);
    try std.testing.expect(!overlay.entries.items[1].is_dir);
}

test "pin (refactor step 6): StudioOverlay.setShortcutEnviron builds the bar from a given environ map" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "Downloads", .default_dir);
    try tmp.dir.createDir(io, "work", .default_dir);
    var dir_path_buf: [4096]u8 = undefined;
    const dir_len = try tmp.dir.realPath(io, &dir_path_buf);
    const tmp_path = dir_path_buf[0..dir_len];
    const downloads_path = try std.fs.path.join(gpa, &.{ tmp_path, "Downloads" });
    defer gpa.free(downloads_path);
    const work_path = try std.fs.path.join(gpa, &.{ tmp_path, "work" });
    defer gpa.free(work_path);

    var env = std.process.Environ.Map.init(gpa);
    defer env.deinit();
    const home_key = if (builtin.os.tag == .windows) "USERPROFILE" else "HOME";
    try env.put(home_key, tmp_path);
    try env.put("USER", "pin_step6_no_such_user");

    var overlay = try StudioOverlay.init(io, gpa, mf.data, 1024);
    defer overlay.deinit();
    overlay.work_dir.clearRetainingCapacity();
    try overlay.work_dir.appendSlice(gpa, work_path);

    try std.testing.expectEqual(@as(usize, 0), overlay.shortcutItems().len);
    const gen0 = overlay.picker_generation;
    try overlay.setShortcutEnviron(&env);
    try std.testing.expectEqual(gen0 +% 1, overlay.picker_generation);
    const items = overlay.shortcutItems();
    // The count is not pinned: a WSL kernel adds a Windows Downloads entry when one is found.
    try std.testing.expect(items.len >= 3);
    try std.testing.expectEqualStrings("ホーム", items[0].label_jp);
    try std.testing.expectEqualStrings(tmp_path, items[0].abs_path);
    try std.testing.expectEqualStrings("ダウンロード", items[1].label_jp);
    try std.testing.expectEqualStrings(downloads_path, items[1].abs_path);
    try std.testing.expectEqualStrings("カレント", items[items.len - 1].label_jp);
    try std.testing.expectEqualStrings(work_path, items[items.len - 1].abs_path);

    // A relative work folder is not added as カレント; HOME missing drops ホーム.
    var env2 = std.process.Environ.Map.init(gpa);
    defer env2.deinit();
    try env2.put("USER", "pin_step6_no_such_user");
    overlay.work_dir.clearRetainingCapacity();
    try overlay.work_dir.appendSlice(gpa, "relative/work");
    try overlay.setShortcutEnviron(&env2);
    try std.testing.expectEqual(gen0 +% 2, overlay.picker_generation);
    for (overlay.shortcutItems()) |item| {
        try std.testing.expect(!std.mem.eql(u8, item.label_jp, "ホーム"));
        try std.testing.expect(!std.mem.eql(u8, item.label_jp, "ダウンロード"));
        try std.testing.expect(!std.mem.eql(u8, item.label_jp, "カレント"));
    }
}

test "pin (refactor step 6): StudioOverlay.setExportStateEnviron locates and loads the remembered folder" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "dest", .default_dir);
    var dir_path_buf: [4096]u8 = undefined;
    const dir_len = try tmp.dir.realPath(io, &dir_path_buf);
    const tmp_path = dir_path_buf[0..dir_len];
    const dest_path = try std.fs.path.join(gpa, &.{ tmp_path, "dest" });
    defer gpa.free(dest_path);

    var overlay = try StudioOverlay.init(io, gpa, mf.data, 1024);
    defer overlay.deinit();

    // An empty map: no config folder, no state path; the export folder stays.
    var empty = std.process.Environ.Map.init(gpa);
    defer empty.deinit();
    const dir_before = try gpa.dupe(u8, overlay.exportDir());
    defer gpa.free(dir_before);
    try overlay.setExportStateEnviron(&empty);
    try std.testing.expectEqual(@as(?[]const u8, null), overlay.exportStatePath());
    try std.testing.expectEqualStrings(dir_before, overlay.exportDir());

    // Every base variable at the temp folder: the OS picks its own.
    var env = std.process.Environ.Map.init(gpa);
    defer env.deinit();
    try env.put("XDG_CONFIG_HOME", tmp_path);
    try env.put("HOME", tmp_path);
    try env.put("USERPROFILE", tmp_path);
    try env.put("APPDATA", tmp_path);
    try overlay.setExportStateEnviron(&env);
    const want_state = switch (builtin.os.tag) {
        .macos => try std.fs.path.join(gpa, &.{ tmp_path, "Library", "Application Support", "p3", "last_export_dir" }),
        else => try std.fs.path.join(gpa, &.{ tmp_path, "p3", "last_export_dir" }),
    };
    defer gpa.free(want_state);
    try std.testing.expectEqualStrings(want_state, overlay.exportStatePath().?);
    // No state file yet: the export folder stays.
    try std.testing.expectEqualStrings(dir_before, overlay.exportDir());

    // With a state file naming an existing folder, that folder is loaded.
    try export_config.saveLastExportDir(io, want_state, dest_path);
    try overlay.setExportStateEnviron(&env);
    try std.testing.expectEqualStrings(dest_path, overlay.exportDir());

    if (builtin.os.tag == .linux) {
        // Linux: a relative XDG_CONFIG_HOME falls back to HOME/.config.
        var env_rel = std.process.Environ.Map.init(gpa);
        defer env_rel.deinit();
        try env_rel.put("XDG_CONFIG_HOME", "relative/cfg");
        try env_rel.put("HOME", tmp_path);
        try overlay.setExportStateEnviron(&env_rel);
        const want_home = try std.fs.path.join(gpa, &.{ tmp_path, ".config", "p3", "last_export_dir" });
        defer gpa.free(want_home);
        try std.testing.expectEqualStrings(want_home, overlay.exportStatePath().?);
        // An empty XDG_CONFIG_HOME counts as unset.
        var env_empty_xdg = std.process.Environ.Map.init(gpa);
        defer env_empty_xdg.deinit();
        try env_empty_xdg.put("XDG_CONFIG_HOME", "");
        try env_empty_xdg.put("HOME", tmp_path);
        try overlay.setExportStateEnviron(&env_empty_xdg);
        try std.testing.expectEqualStrings(want_home, overlay.exportStatePath().?);
    }

    // A folder picked by the user is kept even when the state file names another.
    const picked = try std.fs.path.join(gpa, &.{ tmp_path, "picked" });
    defer gpa.free(picked);
    try overlay.setExportDir(picked);
    try overlay.setExportStateEnviron(&env);
    try std.testing.expectEqualStrings(picked, overlay.exportDir());
}

test "pin (refactor step 6): StudioOverlay.initExportStateFromProcessEnv sets a state path from the home folder" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    // The full path depends on the process XDG_CONFIG_HOME / APPDATA, so only the
    // environment-independent parts are pinned. The process environment is not changed.
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const MappedFile = @import("io").mmap_file.MappedFile;
    var mf = try MappedFile.open(io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer mf.close();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var dir_path_buf: [4096]u8 = undefined;
    const dir_len = try tmp.dir.realPath(io, &dir_path_buf);
    const tmp_path = dir_path_buf[0..dir_len];

    var overlay = try StudioOverlay.init(io, gpa, mf.data, 1024);
    defer overlay.deinit();
    overlay.home_dir.clearRetainingCapacity();
    try overlay.home_dir.appendSlice(gpa, tmp_path);
    // A picked folder is kept whatever the remembered-folder file says.
    try overlay.setExportDir(tmp_path);

    try std.testing.expectEqual(@as(?[]const u8, null), overlay.exportStatePath());
    try overlay.initExportStateFromProcessEnv();
    const p1 = overlay.exportStatePath().?;
    try std.testing.expectEqualStrings("last_export_dir", std.fs.path.basename(p1));
    try std.testing.expectEqualStrings("p3", std.fs.path.basename(std.fs.path.dirname(p1).?));
    try std.testing.expect(std.fs.path.isAbsolute(p1));
    try std.testing.expectEqualStrings(tmp_path, overlay.exportDir());

    // A second call replaces the path without leaking and gives the same result.
    const p1_copy = try gpa.dupe(u8, p1);
    defer gpa.free(p1_copy);
    try overlay.initExportStateFromProcessEnv();
    try std.testing.expectEqualStrings(p1_copy, overlay.exportStatePath().?);
    try std.testing.expectEqualStrings(tmp_path, overlay.exportDir());
}
