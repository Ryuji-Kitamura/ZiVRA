//! UI actions, export settings, and the state snapshot passed to the UI
//! builders (moved from `src/ui/studio_overlay.zig` in refactor step S3).

const std = @import("std");
const design_tokens = @import("base").design_tokens;
const ui_scale = @import("base").ui_scale;
const camera = @import("render").camera;
const vk_context = @import("render").vk_context;
const plane_slice = @import("mesh").plane_slice;
const playback_controller = @import("mesh").playback_controller;
const soa = @import("data").soa_mesh;
const dataset_sequence = @import("mesh").dataset_sequence;
const layer_manager = @import("mesh").layer_manager;
const export_config = @import("export_config");
const ffmpeg_locator = @import("export").ffmpeg_locator;
const png_writer = @import("export").png_writer;
const jpeg_writer = @import("export").jpeg_writer;
const svg_writer = @import("export").svg_writer;
const menu_model = @import("menu_model.zig");
const help_texts = @import("help_texts.zig");

/// Interactive actions emitted by the `StudioOverlay` pointer handlers.
pub const UiAction = union(enum) {
    none,
    open_file,
    /// Toolbar ［フォルダを開く］: the host offers the native folder dialog and
    /// opens the chosen folder as one sequential dataset. The in-app picker
    /// (open-file mode, ［このフォルダを開く］) is already open as the fallback.
    open_folder,
    load_path: []const u8,
    apply_preset: camera.CameraPreset,
    /// Toolbar ［全体表示］: frame every visible layer keeping the current view
    /// angles (`OrbitCamera.fitBoundsKeepOrientation`, `FR-006`).
    fit_camera,
    toggle_slice,
    set_slice_axis: plane_slice.Axis,
    set_slice_pos: f32,
    toggle_play,
    step_delta: i32,
    set_step: u32,
    toggle_loop,
    set_fps: f32,
    save_snapshot,
    export_video,
    /// The preferences (`013` FR-015): 3D background preset.
    set_background_preset: vk_context.BackgroundPreset,
    /// The right panel's 「点と線」: point / particle diameter in px.
    set_point_size: f32,
    /// The right panel's 「点と線」: requested line width in px.
    set_line_width: f32,
    /// The toolbar and the preferences: UI theme.
    set_theme: design_tokens.ThemeMode,
    /// Variable card: coloring scalar (`null` = parser default `Vertex.scalar`,
    /// otherwise an index into `UiSnapshotState.scalar_choices`).
    set_active_scalar: ?usize,
    /// Variable card: time variable source (index into `UiSnapshotState.time_axis_choices`).
    set_time_axis: u32,
    /// Variable card: detect `TimeValue` / CSV column time sources (`scanTimeSources`).
    scan_time_sources,
    /// Folder picker (`PickerMode.choose_folder`): the chosen absolute folder.
    /// Owned by the overlay until the next pick or `deinit`.
    /// When the export modal is open, the overlay has already copied it into
    /// the modal's destination folder.
    folder_selected: []const u8,
    /// Export modal ［書き出し］ (or Enter in its file-name field). The modal is
    /// already closed when this is returned.
    export_media: ExportRequest,
    /// ［連番PNG で書き出す］ / ［連番PNG で書き直す］ in `confirm_fallback`: the
    /// host exports the request it kept as a PNG sequence (`012` FR-002).
    export_fallback_accept,
    /// Toolbar ［レイヤー (N)］: the overlay has already flipped
    /// `StudioOverlay.layer_panel_open` (see `isLayerPanelOpen`).
    toggle_layer_panel,
    /// Layer panel ［+ ファイル追加］: the host picks file(s) and adds them as a layer.
    layer_add_files,
    /// Layer panel ［+ フォルダ追加］: the host picks a folder and adds it as a layer.
    layer_add_folder,
    /// Layer panel eye icon: flip `visible` of the layer with this `LayerRowView.id`.
    layer_toggle_visible: u32,
    /// Layer panel row click: make the layer with this id the active one.
    layer_set_active: u32,
    /// Layer panel 自動 / 面 / 線 / 点.
    layer_set_representation: LayerReprRequest,
    /// Layer panel ［×］: remove the layer with this id.
    layer_remove: u32,
    /// Removal toast ［元に戻す］ (or `Ctrl+Z`): put the last removed layer
    /// back (one step, `FR-015`).
    undo_layer_change,
    /// Comparison panel: switch Overlay <-> Side-by-Side split viewports (`FR-011`).
    set_comparison_layout: layer_manager.ComparisonLayoutMode,
    /// Comparison panel: switch Global Unified <-> Per-Layer color scale (`FR-010`).
    set_color_scale_mode: layer_manager.ColorScaleMode,
    /// Comparison panel: switch Step Index <-> Time Value timeline sync (`018` FR-001).
    set_time_sync: layer_manager.TimeSyncMode,
    /// Comparison panel: toggle Comparison HUD summary card (`FR-014`).
    toggle_compare_hud,
    /// Comparison summary card heading: the overlay folded or unfolded the
    /// card (`012` US3, FR-011). The host only draws again.
    toggle_compare_hud_collapsed,
    /// Comparison panel: apply active layer's current scalar field across all layers (`FR-010`).
    apply_common_scalar,
    /// Comparison panel: automatically space visible layers along +X (`FR-013`).
    layers_auto_space_x,
    /// Comparison panel: reset all layer 3D offsets to `{0, 0, 0}` (`FR-013`).
    layers_reset_offsets,
    /// Layer row: set `.scalar_colormap` or `.solid_tint` (`LAYER-002`, `UI-024`).
    layer_set_color_mode: LayerColorModeRequest,
    /// Layer row: set the tint to one palette swatch; also selects `.solid_tint`.
    layer_set_tint: LayerTintRequest,
    /// Layer row: set the opacity to one of `layer_opacity_choices`.
    layer_set_opacity: LayerOpacityRequest,
    /// Layer row: nudge X translation offset (`dir = -1` or `+1`, `FR-013`).
    layer_nudge_offset_x: LayerOffsetNudge,
    /// Layer row: nudge Y translation offset (`dir = -1` or `+1`, `018` FR-004).
    layer_nudge_offset_y: LayerOffsetNudge,
    /// Layer row: nudge Z translation offset (`dir = -1` or `+1`, `018` FR-004).
    layer_nudge_offset_z: LayerOffsetNudge,
    /// Menu command only the host can run (`hostCommandAction`): quit, reset
    /// view, grid floor, bounding box, full screen (T074 runs it).
    command: menu_model.Command,
    /// ［設定］, 「環境設定…」 or 「背景色…」: the overlay has already opened the
    /// preferences modal on this category (`013` FR-014). The host only draws again.
    open_preferences: PrefsCategory,
    /// A category of the preferences modal was pressed: the overlay has
    /// already shown it (`013` FR-015). The host only draws again.
    prefs_select_category: PrefsCategory,
    /// The button of a dropdown was pressed: the overlay has already opened
    /// its list (`013` contracts 3). The host only draws again.
    open_dropdown: DropdownKind,
    /// A divider of the side-by-side panes was dragged, or double-clicked
    /// (`.{}`, the equal split): the new column widths (`013` FR-030).
    set_pane_split: layer_manager.PaneSplit,
};

/// Dropdown lists (`013` data-model 1.2): what they list.
pub const DropdownKind = enum {
    /// 「変数」 of the right panel: the parser default, then `UiSnapshotState.scalar_choices`.
    scalar,
    /// The time variable of the playback bar: `UiSnapshotState.time_axis_choices`,
    /// then 「時間の候補を探す」.
    time_axis,
};

/// Categories of the preferences modal (`013` data-model 1.3), in the order of its left column.
pub const PrefsCategory = enum { general, display, playback, shortcuts };

pub const LayerOffsetNudge = struct {
    id: u32,
    dir: i8,
};

/// One layer row of the layer panel, provided by the host each frame
/// (`UiSnapshotState.layers`). The overlay never owns datasets.
pub const LayerRowView = struct {
    /// Stable layer id (`Layer.id`); every layer action carries it.
    id: u32,
    name: []const u8,
    visible: bool,
    representation: playback_controller.RepresentationMode,
    step_count: u32,
    /// The active (focused) layer: colorbar / variable target.
    active: bool,
    opacity: f32 = 1.0,
    color_mode: layer_manager.LayerColorMode = .scalar_colormap,
    tint_rgb: [3]f32 = layer_manager.studio_tint_palette[0],
    offset: [3]f32 = .{ 0.0, 0.0, 0.0 },
    stats: layer_manager.LayerStats = .{},
};

/// Payload of `UiAction.layer_set_representation`.
pub const LayerReprRequest = struct {
    id: u32,
    mode: playback_controller.RepresentationMode,
};

/// Payload of `UiAction.layer_set_color_mode`.
pub const LayerColorModeRequest = struct {
    id: u32,
    mode: layer_manager.LayerColorMode,
};

/// Payload of `UiAction.layer_set_tint`: index into `layer_manager.studio_swatch_palette` (`013` FR-026).
pub const LayerTintRequest = struct {
    id: u32,
    palette_index: u8,
};

/// Payload of `UiAction.layer_set_opacity`.
pub const LayerOpacityRequest = struct {
    id: u32,
    opacity: f32,
};

/// Opacity choices shown side by side in each layer row (`LAYER-002`, `UI-024`).
pub const layer_opacity_choices = [_]f32{ 1.0, 0.70, 0.45, 0.25 };
pub const layer_opacity_labels = [_][]const u8{ "100%", "70%", "45%", "25%" };
pub const layer_color_modes = [_]layer_manager.LayerColorMode{ .scalar_colormap, .solid_tint };
pub const layer_color_mode_labels = [_][]const u8{ "スカラー", "単色" };

/// Index of the opacity choice equal to `opacity` (within 0.5%), or null.
pub fn layerOpacityChoiceIndex(opacity: f32) ?usize {
    for (layer_opacity_choices, 0..) |v, k| {
        if (@abs(opacity - v) < 0.005) return k;
    }
    return null;
}

/// Index of the palette swatch equal to `rgb`, or null for a custom tint.
pub fn layerTintChoiceIndex(rgb: [3]f32) ?usize {
    for (layer_manager.studio_swatch_palette, 0..) |pal, k| {
        if (@abs(rgb[0] - pal[0]) < 0.002 and @abs(rgb[1] - pal[1]) < 0.002 and @abs(rgb[2] - pal[2]) < 0.002) return k;
    }
    return null;
}

/// Export modal phases (`data-model.md` §4, `layer_sync.qnt`).
pub const ExportModalPhase = enum {
    closed,
    /// Export Settings modal (format, HUD toggles, folder, name).
    configuring,
    /// Centered 「書き出し中...」 card while the host runs the blocking export.
    exporting_progress,
    /// 「書き出し完了」 modal with the full saved path and ［OK］ / ［閉じる］.
    completed,
    /// Error modal with the reason; ［閉じる］ returns to `configuring`.
    failed,
    /// A video cannot be encoded: asks whether to write a PNG sequence instead
    /// (`012` FR-002, FR-004). ［やめる］ returns to `configuring`.
    confirm_fallback,
};

/// What the `confirm_fallback` modal shows (`012` data-model 1.2). Holds no
/// allocation; `tried` paths are borrowed from the host's ffmpeg candidates,
/// which live as long as the app.
pub const FallbackPrompt = struct {
    pub const max_tried = 4;

    /// `ffmpeg_not_found`, `encoder_unavailable`, or `ffmpeg_failed` (never `none`).
    reason: export_config.FallbackReason,
    /// The ffmpeg places tried, in order (`tried[0..tried_count]`).
    tried: [max_tried]ffmpeg_locator.Candidate = undefined,
    tried_count: u8 = 0,
    /// The codec that was chosen (named in the text).
    codec: export_config.VideoCodec,
    /// `PATH` was searched for `ffmpeg.exe` and had none: one more line,
    /// `fallback_prompt_path_missing_line` (021 FR-004).
    path_missing: bool = false,

    /// A prompt for `reason` listing the first `max_tried` of `tried` (one
    /// fewer when `path_missing` takes a line).
    pub fn init(reason: export_config.FallbackReason, codec: export_config.VideoCodec, tried: []const ffmpeg_locator.Candidate, path_missing: bool) FallbackPrompt {
        var p: FallbackPrompt = .{ .reason = reason, .codec = codec, .path_missing = path_missing };
        const n = @min(tried.len, max_tried - @as(usize, @intFromBool(path_missing)));
        @memcpy(p.tried[0..n], tried[0..n]);
        p.tried_count = @intCast(n);
        return p;
    }

    pub fn triedSlice(self: *const FallbackPrompt) []const ffmpeg_locator.Candidate {
        return self.tried[0..self.tried_count];
    }

    /// 「探した場所」 lines: the tried places, and the `PATH` line when missing.
    pub fn lineCount(self: *const FallbackPrompt) usize {
        return self.tried_count + @intFromBool(self.path_missing);
    }
};

/// 「探した場所」 line for a `PATH` without `ffmpeg.exe` (021 `contracts/messages.md` 4).
pub const fallback_prompt_path_missing_line = "探した場所: PATH（ffmpeg.exe は見つかりませんでした）";

/// Texts of the `confirm_fallback` modal (`012` contracts/gui-behavior.md 1).
pub const fallback_prompt_title = "動画を書き出せません";
pub const fallback_prompt_cancel_label = "やめる";

/// Body line for the reason.
pub fn fallbackPromptReasonText(buf: []u8, p: FallbackPrompt) []const u8 {
    return switch (p.reason) {
        .none, .ffmpeg_not_found => "ffmpeg が見つかりません。",
        .encoder_unavailable => std.fmt.bufPrint(buf, "ffmpeg に {s} のエンコーダがありません。", .{p.codec.label()}) catch "ffmpeg にエンコーダがありません。",
        .ffmpeg_failed => "ffmpeg が書き出しの途中で失敗しました。書きかけのファイルは消しました。",
    };
}

/// 「探した場所: <出どころ> 」, followed by the path, for one tried candidate
/// (the path is drawn apart so a long one can lose its start, not this).
pub fn fallbackPromptTriedPrefix(buf: []u8, source: ffmpeg_locator.FfmpegSource) []const u8 {
    return std.fmt.bufPrint(buf, "探した場所: {s} ", .{source.label()}) catch "探した場所: ";
}

/// 「連番PNG（<名前>_frames）でなら書き出せます。」; the name follows
/// `export_config.resolveSequenceDirAlloc` (extension dropped, `_frames` once).
pub fn fallbackPromptFramesLine(buf: []u8, file_name: []const u8) []const u8 {
    const trimmed = std.mem.trimEnd(u8, file_name, "/");
    const ext = std.fs.path.extension(trimmed);
    const base = trimmed[0 .. trimmed.len - ext.len];
    const suffix = if (std.mem.endsWith(u8, base, "_frames")) "" else "_frames";
    return std.fmt.bufPrint(buf, "連番PNG（{s}{s}）でなら書き出せます。", .{ base, suffix }) catch "連番PNG でなら書き出せます。";
}

/// The accent button: 「連番PNG で書き直す」 after a failure in the middle,
/// else 「連番PNG で書き出す」.
pub fn fallbackPromptAcceptLabel(reason: export_config.FallbackReason) []const u8 {
    return if (reason == .ffmpeg_failed) "連番PNG で書き直す" else "連番PNG で書き出す";
}

/// Export progress card: bar height, moving mark diameter and its line count.
pub const export_progress_bar_h: f32 = 6.0;
pub const export_spinner_d: f32 = 16.0;
pub const export_spinner_lines: u32 = 8;

/// Input of the export progress card (`data-model.md` 1.5, EXP-017).
pub const ExportProgressView = struct {
    /// Frames handed to the writer so far, `0..frames_total`.
    frames_done: u32,
    /// Frames in the whole export (`0` is drawn as an empty bar).
    frames_total: u32,
    stage: export_config.ExportStage,
    /// Direction of the moving mark; advances by 1 every 100 ms (the host's
    /// clock), so `spinner_tick` and `spinner_tick + 8` draw the same mark.
    spinner_tick: u32 = 0,
};

/// Result of one pointer event (`data-model.md` `UiEventResult`).
pub const UiEventResult = struct {
    action: UiAction = .none,
    /// The UI handled the event; it must not reach the 3D camera.
    consumed: bool = false,
    /// Hover, press, modal, slider, or panel state changed: the caller must
    /// set `needs_redraw = true` (`uiRedrawConsistencyInv`).
    visual_changed: bool = false,
};

/// One selectable coloring scalar shown in the variable card.
pub const ScalarChoice = struct {
    domain: soa.ScalarDomain,
    name: []const u8,
};

/// One selectable time variable source shown in the variable card.
pub const TimeAxisChoice = struct {
    kind: dataset_sequence.TimeVariableKind,
    name: []const u8,
};

/// What the click-only picker modal chooses.
pub const PickerMode = enum {
    /// Pick a dataset file (`UiAction.load_path`).
    open_file,
    /// Pick a destination folder (`UiAction.folder_selected`).
    choose_folder,
};

/// The H.264 / H.265 warning while a video format with one of them is chosen
/// (`EXP-016`), else `null`.
pub fn exportCodecWarning(s: ExportSettings) ?[]const u8 {
    return export_config.codecWarning(s.format, s.video_codec);
}

/// Format settings chosen in the export modal (`FR-008`, `FR-009`). Mirrors
/// the format-related fields of `video_exporter.ExportConfig`.
pub const ExportSettings = struct {
    format: export_config.ExportFormat = .png,
    /// PNG / APNG / PNG-sequence compression.
    png_compression: png_writer.PngCompressionLevel = .default,
    /// JPG quality `1..100`.
    jpeg_quality: u8 = jpeg_writer.default_quality,
    svg_mode: svg_writer.SvgMode = .auto,
    /// APNG / GIF / Animated SVG loop count, `0` = forever.
    loop_count: u16 = 0,
    /// Video codec. Kept valid for `format` by `setFormat` / `setCodec`.
    video_codec: export_config.VideoCodec = .av1,
    /// `0..video_codec.maxCrf()`.
    crf: u8 = export_config.default_crf,
    encoder_preset: export_config.EncoderPreset = .medium,
    /// HUD elements drawn into the exported media (`FR-008`).
    hud: export_config.ExportHudOptions = .{},
    /// Size row choice (`EXP-018`). Kept for the session, not across launches.
    size_choice: ExportSizeChoice = .window,
    /// 「その他」 size, always inside `export_width_range` / `export_height_range`.
    custom_width: u16 = 1280,
    custom_height: u16 = 720,
    /// Motion row choice (`EXP-019`); `null` = not chosen yet (`effectiveAnimMode`).
    anim_choice: ?GuiAnimMode = null,

    /// Switches the format. A codec the new container cannot carry (H.264 /
    /// H.265 in WebM) is replaced by the container default, and the CRF is
    /// clamped to the codec's range.
    pub fn setFormat(self: *ExportSettings, format: export_config.ExportFormat) void {
        self.format = format;
        if (format.kind() == .video and !export_config.codecAllowedIn(format, self.video_codec)) {
            self.video_codec = export_config.defaultCodecFor(format);
        }
        self.crf = @min(self.crf, self.video_codec.maxCrf());
    }

    /// True when `codec` can be chosen for the current format (Disabled otherwise).
    pub fn codecSelectable(self: ExportSettings, codec: export_config.VideoCodec) bool {
        return export_config.codecAllowedIn(self.format, codec);
    }

    /// Selects `codec` when the container accepts it. Returns false and
    /// changes nothing otherwise.
    pub fn setCodec(self: *ExportSettings, codec: export_config.VideoCodec) bool {
        if (!self.codecSelectable(codec)) return false;
        self.video_codec = codec;
        self.crf = @min(self.crf, codec.maxCrf());
        return true;
    }

    /// `cfg` with the format settings replaced. Size, mode, camera, and slice
    /// fields are kept.
    pub fn applyTo(self: ExportSettings, cfg: export_config.ExportConfig) export_config.ExportConfig {
        var out = cfg;
        out.format = self.format;
        out.png_compression = self.png_compression;
        out.jpeg_quality = self.jpeg_quality;
        out.svg_mode = self.svg_mode;
        out.loop_count = self.loop_count;
        out.video_codec = if (self.format.kind() == .video) self.video_codec else null;
        out.crf = self.crf;
        out.encoder_preset = self.encoder_preset;
        out.hud = self.hud;
        return out;
    }
};

/// Size row choice of the export modal (`data-model.md` 1.1), in row order.
pub const ExportSizeChoice = enum { window, hd, full_hd, wqhd, uhd, custom };

/// One common export size: the single table for the values and the labels.
pub const ExportSizePreset = struct {
    choice: ExportSizeChoice,
    width: u16,
    height: u16,
    label: []const u8,
};

/// The preset `choice` of `width` x `height`, labelled 「W × H」.
fn exportSizePreset(choice: ExportSizeChoice, comptime width: u16, comptime height: u16) ExportSizePreset {
    return .{ .choice = choice, .width = width, .height = height, .label = std.fmt.comptimePrint("{d} × {d}", .{ width, height }) };
}

/// In `ExportSizeChoice` order, between `window` and `custom`.
pub const export_size_presets = [_]ExportSizePreset{
    exportSizePreset(.hd, 1280, 720),
    exportSizePreset(.full_hd, 1920, 1080),
    exportSizePreset(.wqhd, 2560, 1440),
    exportSizePreset(.uhd, 3840, 2160),
};

comptime {
    for (export_size_presets, 1..) |p, i| std.debug.assert(@intFromEnum(p.choice) == i);
    std.debug.assert(@intFromEnum(ExportSizeChoice.custom) == export_size_presets.len + 1);
}

/// Number of size choices: 「3D 表示の大きさ」, the presets, and 「その他」.
pub const export_size_choice_count = std.enums.values(ExportSizeChoice).len;

/// The preset of `choice`, which is neither `window` nor `custom`.
fn exportSizePresetOf(choice: ExportSizeChoice) ExportSizePreset {
    return export_size_presets[@intFromEnum(choice) - 1];
}

/// Inclusive range of one export size side, in pixels.
pub const ExportSizeRange = struct { min: u16, max: u16 };

/// Export size range (`FR-003`), shared by the window size and 「その他」.
pub const export_width_range = ExportSizeRange{ .min = 64, .max = 7680 };
pub const export_height_range = ExportSizeRange{ .min = 64, .max = 4320 };

/// The range shown right of the 「その他」 fields.
pub const export_size_range_text = std.fmt.comptimePrint("{d}〜{d} × {d}〜{d}", .{
    export_width_range.min, export_width_range.max, export_height_range.min, export_height_range.max,
});

/// Motion row choice (`data-model.md` 1.2), one to one with the moving
/// `video_exporter.AnimationMode` values.
pub const GuiAnimMode = enum {
    timeseries,
    turntable,
    slice_sweep,

    pub fn animationMode(self: GuiAnimMode) export_config.AnimationMode {
        return switch (self) {
            .timeseries => .timeseries,
            .turntable => .turntable,
            .slice_sweep => .slice_sweep,
        };
    }

    /// The choice for a moving `mode`, `null` for `snapshot`.
    pub fn fromAnimationMode(mode: export_config.AnimationMode) ?GuiAnimMode {
        return switch (mode) {
            .snapshot => null,
            .timeseries => .timeseries,
            .turntable => .turntable,
            .slice_sweep => .slice_sweep,
        };
    }

    /// Whether the choice can be taken: 時系列 needs a timeline
    /// (`video_exporter.hasTimeline`, the same rule as `defaultMovingMode`).
    pub fn selectable(self: GuiAnimMode, total_steps: u32) bool {
        return self != .timeseries or export_config.hasTimeline(total_steps);
    }
};

/// Frames of a GUI turntable / slice sweep export (spec FR-008, SC-009-5).
/// Fixed for the GUI; not tied to the CLI / MCP default frame count.
const gui_fixed_frame_count: u32 = 60;

/// Labels of the motion choices, in `GuiAnimMode` order.
pub const gui_anim_labels = [_][]const u8{ "時系列", "ターンテーブル", "断面スイープ" };

/// Text field of the export modal that takes key input (`data-model.md` 2.2).
pub const ExportTextFocus = enum { none, name, width, height };

/// What the host exports for the modal's settings (`data-model.md` 1.3).
pub const GuiExportPlan = struct {
    width: u32,
    height: u32,
    mode: export_config.AnimationMode,
    frame_count: u32,
};

/// Motion shown as chosen and exported (`data-model.md` 1.4): not chosen yet
/// follows `video_exporter.defaultMovingMode`; 時系列 with one step or less is
/// a turntable.
pub fn effectiveAnimMode(choice: ?GuiAnimMode, total_steps: u32) GuiAnimMode {
    const c = choice orelse
        return GuiAnimMode.fromAnimationMode(export_config.defaultMovingMode(total_steps)) orelse .turntable;
    if (!c.selectable(total_steps)) return .turntable;
    return c;
}

/// Export size for `settings` (`data-model.md` 1.3): the window size clamped
/// to the range, 「その他」, or the preset.
pub fn exportSizeOf(settings: ExportSettings, window_w: u32, window_h: u32) [2]u32 {
    switch (settings.size_choice) {
        .window => return .{
            std.math.clamp(window_w, export_width_range.min, export_width_range.max),
            std.math.clamp(window_h, export_height_range.min, export_height_range.max),
        },
        .custom => return .{ settings.custom_width, settings.custom_height },
        else => {
            const p = exportSizePresetOf(settings.size_choice);
            return .{ p.width, p.height };
        },
    }
}

/// Label of the size choice: 「3D 表示の大きさ（W × H）」 with the 3D view
/// `scene_w` x `scene_h` (physical) clamped to the range, the preset, or
/// 「その他」 (`contracts/screen-layout.md` 7.3).
pub fn exportSizeLabelFor(buf: []u8, choice: ExportSizeChoice, scene_w: u32, scene_h: u32) []const u8 {
    switch (choice) {
        .window => {
            const wh = exportSizeOf(.{}, scene_w, scene_h);
            return std.fmt.bufPrint(buf, "3D 表示の大きさ（{d} × {d}）", .{ wh[0], wh[1] }) catch "3D 表示の大きさ";
        },
        .custom => return "その他",
        else => return exportSizePresetOf(choice).label,
    }
}

/// Size, motion and frame count of a GUI export (`data-model.md` 1.3). The
/// host calls this once, holding `loader.mutex`, when the export starts.
/// `total_steps` is the shared timeline's step count; `window_w` /
/// `window_h` are the swapchain size in physical pixels.
pub fn resolveGuiExport(settings: ExportSettings, total_steps: u32, window_w: u32, window_h: u32) GuiExportPlan {
    const mode: export_config.AnimationMode = switch (settings.format.kind()) {
        .still => .snapshot,
        .animation, .video => effectiveAnimMode(settings.anim_choice, total_steps).animationMode(),
    };
    const size = exportSizeOf(settings, window_w, window_h);
    return .{
        .width = size[0],
        .height = size[1],
        .mode = mode,
        .frame_count = switch (mode) {
            .snapshot => 1,
            .timeseries => @max(total_steps, 1),
            .turntable, .slice_sweep => gui_fixed_frame_count,
        },
    };
}

/// One settings row of the export modal.
pub const ExportSection = enum {
    png_compression,
    jpeg_quality,
    svg_mode,
    loop_count,
    codec,
    crf,
    encoder_preset,
};

/// Settings rows shown for `format`, top to bottom (at most 3).
pub fn exportSectionsFor(format: export_config.ExportFormat) []const ExportSection {
    return switch (format) {
        .png, .png_sequence => &.{.png_compression},
        .jpg => &.{.jpeg_quality},
        .ppm => &.{},
        .svg => &.{.svg_mode},
        .apng => &.{ .png_compression, .loop_count },
        .gif => &.{.loop_count},
        .animated_svg => &.{ .svg_mode, .loop_count },
        .mp4, .webm, .mkv => &.{ .codec, .crf, .encoder_preset },
    };
}

/// Payload of `UiAction.export_media`.
pub const ExportRequest = struct {
    settings: ExportSettings,
    /// Destination folder (absolute, or `"."` / empty = working folder).
    /// Borrowed from the overlay. The overlay is in `exporting_progress` when
    /// this is returned and does not change the folder or the name until the
    /// host calls `finishExportCompleted` / `finishExportFailed` (nor in
    /// `confirm_fallback`), so the host
    /// may present the 「書き出し中...」 frame before exporting with it (unless
    /// the host itself calls `setExportDir` / `setExportFileName` meanwhile).
    dir: []const u8,
    /// File name as typed; `video_exporter.buildOutputPathAlloc` appends the
    /// extension when it is missing. Borrowed like `dir`.
    file_name: []const u8,
};

/// Key input for the export modal's file-name field (`StudioOverlay.handleTextKey`).
pub const TextKey = union(enum) {
    /// Printable Unicode scalar (space included).
    char: u21,
    backspace,
    enter,
    escape,
};

/// Banner note for a video written as a PNG sequence, `null` when nothing fell back.
pub fn exportFallbackNote(reason: export_config.FallbackReason) ?[]const u8 {
    return switch (reason) {
        .none => null,
        .ffmpeg_not_found => "ffmpeg が見つからないため PNG 連番で保存しました",
        .encoder_unavailable => "ffmpeg に選んだコーデックのエンコーダが無いため PNG 連番で保存しました",
        .ffmpeg_failed => "ffmpeg が失敗したため PNG 連番で保存しました",
    };
}

/// Completion banner text: the full saved path, plus the fallback note when
/// the requested video could not be encoded. Caller owns the result.
pub fn formatExportBannerAlloc(
    gpa: std.mem.Allocator,
    saved_full_path: []const u8,
    reason: export_config.FallbackReason,
) error{OutOfMemory}![]u8 {
    if (exportFallbackNote(reason)) |note| {
        return std.fmt.allocPrint(gpa, "保存しました: {s}（{s}）", .{ saved_full_path, note });
    }
    return std.fmt.allocPrint(gpa, "保存しました: {s}", .{saved_full_path});
}

/// Immutable snapshot of viewer state used to lay out and hit-test the UI overlay.
pub const UiSnapshotState = struct {
    width: u32,
    height: u32,
    has_dataset: bool,
    dataset_label: []const u8,
    vertex_count: usize,
    cell_count: usize,
    scalar_min: f32,
    scalar_max: f32,
    step_index: u32,
    total_steps: u32,
    step_time: f64,
    /// `step_time` was read as Float32 (`013` FR-025); see `stepTimeText`.
    step_time_float32: bool = false,
    /// The layer of `step_time` has no time of the chosen axis and steps by
    /// its order (`LayerStats.step_time_missing`, `013` FR-032): 「t=—」.
    step_time_missing: bool = false,
    /// With time sync, the time of `step_index` on the shared timeline: the
    /// 「=値」 of the playback bar, whichever layer is active (`028` FR-016).
    timeline_time: ?f64 = null,
    is_playing: bool,
    loop_enabled: bool,
    fps: f32,
    slice_enabled: bool,
    slice_axis: plane_slice.Axis,
    slice_pos: f32,
    cam_basis: camera.BasisVectors,
    toast_text: ?[]const u8 = null,
    /// `toast_text` is the layer-removal toast: clicking it emits
    /// `UiAction.undo_layer_change` (`FR-015`).
    toast_undo: bool = false,
    /// Display settings (theme, representation, background, sizes).
    display: vk_context.DisplayConfig = .{},
    /// Device honors line widths other than 1px (line width slider enabled).
    wide_lines_supported: bool = false,
    /// Named scalar fields of the current mesh (`point:*` / `cell:*`).
    scalar_choices: []const ScalarChoice = &.{},
    /// Active coloring scalar (index into `scalar_choices`), `null` = default.
    active_scalar_idx: ?usize = null,
    /// Selectable time variable sources (index = `time_axis_id`).
    time_axis_choices: []const TimeAxisChoice = &.{},
    /// Active time variable source.
    active_time_axis: u32 = 0,
    /// `scanTimeSources` has run for the current dataset.
    time_sources_scanned: bool = false,
    /// Loaded layers shown on the toolbar ［レイヤー (N)］ button when `layers`
    /// is empty. N = `layers.len` if non-empty, else `layer_count` if non-zero,
    /// else 1 with a dataset loaded and 0 without.
    layer_count: usize = 0,
    /// Rows of the layer panel, top to bottom (host-owned, borrowed for the frame).
    layers: []const LayerRowView = &.{},
    /// Multi-simulation comparison configuration (`FR-010`..`FR-014`).
    comparison: layer_manager.ComparisonConfig = .{},
    /// UI scale (`UI-025`), already clamped by the host
    /// (`ui_scale.clampUiScale`); the overlay does not clamp it again.
    /// `width` / `height` and pointer coordinates stay in physical pixels.
    ui_scale: f32 = 1.0,
    /// Status bar 「準備完了」「読み込み中」「書き出し中」 (`data-model.md` 7).
    activity: Activity = .ready,
    /// Resident memory of the process in MB (rounded down); `null` shows 「—」.
    memory_mb: ?u32 = null,
    /// `VkContext.deviceName()`.
    gpu_name: []const u8 = "",

    pub const Activity = enum { ready, loading, exporting };
};

/// GUI-only view switches (`data-model.md` 3.2). Owned by `StudioOverlay`
/// alone; the host reads it with `shellView()` and changes it through the
/// overlay (`setLeftOpen` and the others). Not the export HUD toggles.
pub const ShellView = struct {
    left_open: bool = true,
    right_open: bool = true,
    show_gizmo: bool = true,
    show_colorbar: bool = true,
    /// Written by the host only when `PlatformWindow.setFullscreen` accepted it.
    fullscreen: bool = false,
};

/// Menu bar state (`data-model.md` 2.3).
pub const MenuState = struct {
    open: ?menu_model.MenuId = null,
    /// Item under the pointer in the open menu.
    hover_item: ?usize = null,
};

/// 「?」 tips (`data-model.md` 5.2). Shown: `child_tip`, else `pinned`, else
/// `hover` — one at a time (FR-021).
pub const TooltipState = struct {
    hover: ?help_texts.HelpTopic = null,
    /// Pressed to stay (a panel, the toolbar, the playback bar): `Transient.tooltip_pinned`.
    pinned: ?help_texts.HelpTopic = null,
    /// Pressed to stay inside a modal; closes with its parent.
    child_tip: ?help_texts.HelpTopic = null,
};

/// Help card of the 「ヘルプ」 menu (`data-model.md` 6.1).
pub const HelpCard = enum { shortcuts, about };

/// The one non-modal thing open at a time (`data-model.md` 6.1, FR-028).
/// Modals (picker, export) are separate; tips inside a card or a modal are
/// `TooltipState.child_tip`, not this.
pub const Transient = union(enum) {
    none,
    menu: menu_model.MenuId,
    fps_popup,
    help_card: HelpCard,
    /// A 「?」 of a panel, the toolbar or the playback bar, pressed to stay.
    tooltip_pinned,
    /// The open dropdown list (`013` contracts 3).
    dropdown: DropdownKind,
};

/// Scroll and section state of the side panels (`data-model.md` 4.2).
pub const PanelScroll = struct {
    /// Logical pixels, clamped to content height − visible height.
    left_offset: f32 = 0.0,
    right_offset: f32 = 0.0,
};

/// Tab of the export settings modal (`data-model.md` 9): the three
/// `ExportFormat.kind()` groups. Follows `ExportSettings.format`; not stored.
pub const ExportTab = enum {
    still,
    animation,
    video,

    pub fn ofFormat(format: export_config.ExportFormat) ExportTab {
        return switch (format.kind()) {
            .still => .still,
            .animation => .animation,
            .video => .video,
        };
    }

    /// Format chosen when this tab is pressed from another tab (PNG, APNG, MP4).
    pub fn firstFormat(self: ExportTab) export_config.ExportFormat {
        return switch (self) {
            .still => .png,
            .animation => .apng,
            .video => .mp4,
        };
    }
};

/// `state.ui_scale` as the overlay uses it. The host passes it already clamped
/// (`ui_scale.clampUiScale`); only a non-finite or non-positive value (never
/// sent by the host) falls back to 1.0 so that no division by zero happens.
pub fn stateScale(state: UiSnapshotState) f32 {
    const s = state.ui_scale;
    return if (std.math.isFinite(s) and s > 0.0) s else 1.0;
}

/// Converts a pointer position from physical to logical pixels (÷ `ui_scale`).
/// Every pointer entry point (`isPointerOverUi`, `handlePointerDown`,
/// `handlePointerMove`, `handlePointerUp`, `handleScroll`) goes through this
/// one function, so a new entry point cannot forget the division (FR-009).
pub fn pointerToLogical(state: UiSnapshotState, x_px: f32, y_px: f32) [2]f32 {
    const s = stateScale(state);
    return .{ x_px / s, y_px / s };
}

/// The active row of `state.layers` when two or more layers are loaded
/// (005 `FR-008`): checked as `state.layers` having two or more rows or
/// `state.layer_count` being two or more, else `null`. Also `null` when no row
/// is active.
pub fn activeLayerRow(state: UiSnapshotState) ?LayerRowView {
    if (state.layers.len < 2 and state.layer_count < 2) return null;
    for (state.layers) |row| {
        if (row.active) return row;
    }
    return null;
}

/// The data's time as written, not rounded (`013` FR-025): a time read as
/// Float32 (`float32`) through f32, so 0.1 reads 「0.1」; others as f64.
/// Not finite: as the data has it, 「nan」「inf」「-inf」. Too long for `buf`
/// in `{d}` (1e40, 1e-40): the shortest exponent form, the same value.
pub fn stepTimeText(buf: []u8, t: f64, float32: bool) []const u8 {
    if (float32) {
        const v: f32 = @floatCast(t);
        return std.fmt.bufPrint(buf, "{d}", .{v}) catch std.fmt.bufPrint(buf, "{e}", .{v}) catch "";
    }
    return std.fmt.bufPrint(buf, "{d}", .{t}) catch std.fmt.bufPrint(buf, "{e}", .{t}) catch "";
}

/// The time after 「t=」: 「—」 for a layer without the chosen time axis
/// (`013` FR-032), else `stepTimeText`.
pub fn stepTimeShown(buf: []u8, t: f64, float32: bool, missing: bool) []const u8 {
    if (missing) return "—";
    return stepTimeText(buf, t, float32);
}

/// The time after 「=」 on the playback bar: `timeline_time` (`028` FR-016),
/// or without it `step_time` as `stepTimeShown` has it.
pub fn timelineValueText(buf: []u8, state: UiSnapshotState) []const u8 {
    if (state.timeline_time) |time| return stepTimeText(buf, time, false);
    return stepTimeShown(buf, state.step_time, state.step_time_float32, state.step_time_missing);
}

/// Right-HUD line with the active layer's own step position and time,
/// e.g. `ステップ: 3 / 10  t=0.20`. `null` with a single layer.
pub fn activeLayerStepLine(buf: []u8, state: UiSnapshotState) ?[]const u8 {
    const row = activeLayerRow(state) orelse return null;
    const count = @max(@as(u32, 1), row.step_count);
    const local = @min(row.stats.local_step, count - 1);
    var t_buf: [40]u8 = undefined;
    const t_str = stepTimeShown(&t_buf, row.stats.step_time, row.stats.step_time_float32, row.stats.step_time_missing);
    return std.fmt.bufPrint(buf, "ステップ: {d} / {d}  t={s}", .{ local + 1, count, t_str }) catch null;
}

