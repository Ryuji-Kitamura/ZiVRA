//! Texts of the Studio overlay: shortcuts, help topics, status, welcome, and choice labels (moved from `src/ui/overlay_layout.zig` in refactor step R5e).
const help_texts = @import("help_texts.zig");
const menu_model = @import("menu_model.zig");
const std = @import("std");
const ui_state = @import("ui_state.zig");

const UiSnapshotState = ui_state.UiSnapshotState;

pub const left_no_data_text = "3D データを読み込むと、ここにデータの中身が表示されます。";

/// One row of the shortcut list (FR-018): the name and, for a command, its
/// keys from `menu_model.shortcutLabel`; otherwise `keys` (FR-013).
const HelpShortcut = struct { name: []const u8, cmd: ?menu_model.Command = null, keys: []const u8 = "" };

pub const help_shortcuts = helpShortcutsFor(menu_model.host_os);

/// The rows on every OS.
pub const help_shortcuts_common = [_]HelpShortcut{
    .{ .name = "開く…", .cmd = .open_file },
    .{ .name = "フォルダを開く…", .cmd = .open_folder },
    .{ .name = "書き出し…", .cmd = .export_media },
    .{ .name = "環境設定…", .cmd = .open_settings },
    .{ .name = "終了", .cmd = .quit },
    .{ .name = "レイヤーの削除を元に戻す", .cmd = .undo_layer_removal },
    .{ .name = "左右のパネルを開閉", .cmd = .toggle_side_panels },
    .{ .name = "全画面表示", .cmd = .toggle_fullscreen },
    .{ .name = "いちばん上の 1 つを閉じる", .keys = "Esc" },
    .{ .name = "再生・一時停止", .keys = "Space" },
    .{ .name = "視点を回す", .keys = "矢印キー" },
    .{ .name = "断面を戻す", .keys = "[" },
    .{ .name = "断面を進める", .keys = "]" },
};

/// macOS also takes Ctrl+Z for the undo (FR-013), listed after ⌘Z.
const help_mac_ctrl_z = HelpShortcut{ .name = "レイヤーの削除を元に戻す", .keys = "⌃Z" };

const help_undo_row = 5;

/// The shortcut list for `os`: macOS adds the Ctrl+Z row (FR-018).
pub fn helpShortcutsFor(comptime os: menu_model.Os) []const HelpShortcut {
    return comptime if (os == .macos)
        &(help_shortcuts_common[0 .. help_undo_row + 1].* ++ [_]HelpShortcut{help_mac_ctrl_z} ++ help_shortcuts_common[help_undo_row + 1 ..].*)
    else
        &help_shortcuts_common;
}

pub fn helpShortcutKeys(row: HelpShortcut, os: menu_model.Os) []const u8 {
    return if (row.cmd) |cmd| menu_model.shortcutLabel(cmd, os) else row.keys;
}

/// Lines of 「p3 について」 (FR-018): the version and where the license documents are.
pub const help_about_lines = [_][]const u8{ "P3 3D Studio", "版: " ++ @import("base").version.versionString(), "同梱のライセンスの文書: licenses フォルダ" };

/// Longest GPU name Vulkan gives, with its NUL
/// (`VK_MAX_PHYSICAL_DEVICE_NAME_SIZE`).
const vk_device_name_max: usize = 256;

const status_gpu_format = "描画: Vulkan（{s}）";

/// Texts of the status bar items 0..2 (`contracts/screen-layout.md` 5).
pub const StatusTexts = struct {
    mem_buf: [48]u8 = undefined,
    /// Room for any GPU name and the text around it.
    gpu_buf: [vk_device_name_max + status_gpu_format.len - "{s}".len]u8 = undefined,

    pub fn texts(self: *StatusTexts, state: UiSnapshotState) [3][]const u8 {
        const activity = switch (state.activity) {
            .ready => "準備完了",
            .loading => "読み込み中",
            .exporting => "書き出し中",
        };
        const mem = if (state.memory_mb) |mb|
            std.fmt.bufPrint(&self.mem_buf, "メモリ: {d} MB", .{mb}) catch "メモリ: —"
        else
            "メモリ: —";
        const gpu = if (state.gpu_name.len > 0)
            std.fmt.bufPrint(&self.gpu_buf, status_gpu_format, .{state.gpu_name}) catch "描画: Vulkan"
        else
            "描画: Vulkan";
        return .{ activity, mem, gpu };
    }
};

pub const status_shortcuts_label = "ショートカット";

/// The 「?」 of each place (T077; the export modal's 11 are T082).
pub const help_right_topics = [_]help_texts.HelpTopic{ .representation, .point_size, .line_width, .slice, .colormap };

pub const help_left_topics = [_]help_texts.HelpTopic{ .color_mode, .opacity, .x_offset, .layer_mode, .color_scale, .comparison_table, .apply_common_variable, .time_variable, .find_time_candidates };

/// The 11 「?」 of the export modal (`contracts/help-texts.md` 2.1), in this order
/// in `StudioOverlay.export_help_text_w`.
pub const export_help_topics = [_]help_texts.HelpTopic{ .export_output_type, .export_motion, .export_size, .export_png_compression, .export_jpg_quality, .export_svg_mode, .export_loop_count, .export_codec, .export_crf, .export_speed_preset, .export_overlays };

/// Whether the tip of `topic` belongs to a card or a modal (`child_tip`), not `pinned`.
pub fn helpIsChild(topic: help_texts.HelpTopic) bool {
    return switch (topic) {
        .background_theme, .picker_open_folder => true,
        .export_output_type, .export_motion, .export_size, .export_png_compression, .export_jpg_quality, .export_svg_mode, .export_loop_count, .export_codec, .export_crf, .export_speed_preset, .export_overlays => true,
        else => false,
    };
}

pub const welcome_heading_text = "ここに 3D データや ZIP をドラッグ＆ドロップ";

pub const welcome_note_text = "または「ファイル」>「開く」から選択";

pub const representation_labels = [_][]const u8{ "自動", "面", "線", "点" };

pub const background_labels = [_][]const u8{ "テーマ", "ダーク", "ライト", "黒", "白" };

pub const export_format_labels = [_][]const u8{ "PNG", "JPG", "PPM", "SVG", "APNG", "GIF", "アニメSVG", "連番PNG", "MP4", "WebM", "MKV" };

/// Tab names, in `ExportTab` order (`contracts/screen-layout.md` 7.3).
pub const export_tab_labels = [_][]const u8{ "静止画", "アニメーション", "動画" };

pub const png_level_labels = [_][]const u8{ "無圧縮", "高速", "標準", "高圧縮" };

pub const svg_mode_labels = [_][]const u8{ "自動", "ベクター", "ハイブリッド" };

pub const encoder_preset_labels = [_][]const u8{ "fast", "medium", "slow" };

pub const crf_preset_labels = [_][]const u8{ "高画質 18", "標準 23", "軽量 28" };

pub const export_hud_labels = [_][]const u8{ "カラーバー", "方位ギズモ", "情報・時刻" };
