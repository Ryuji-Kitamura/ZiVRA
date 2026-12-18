//! The toolbar buttons of the Studio overlay (moved from `src/ui/overlay_layout.zig` in refactor step R5f).
const vector_icons = @import("vector_icons.zig");

/// What a toolbar button does (see `activate`).
pub const ToolbarKind = enum {
    open_file,
    open_export,
    fit_all,
    preset_front,
    preset_top,
    preset_side,
    preset_iso,
    /// Theme choice (`UI-024`): both values side by side, pressing one sets it.
    theme_dark,
    theme_light,
    /// ［設定］: 「環境設定…」 (the preferences at 一般, `013` FR-014).
    open_settings,
    /// ［ヘルプ］: the shortcut list (the help card, T073).
    open_help,
};

const ToolbarButtonDef = struct {
    label: []const u8,
    width: f32,
    /// Group: 0 left, 1 middle (the viewpoints, in one box), 2 right.
    group: u8,
    kind: ToolbarKind,
    icon: ?vector_icons.Icon = null,
    /// The icon of the narrow form (`toolbar_compact`, `contracts/screen-layout.md`
    /// 2.3): the button shows only it, `toolbar_compact_btn_w` wide, and its
    /// label comes as a tip on hover. `null`: the button keeps its form.
    compact_icon: ?vector_icons.Icon = null,
};

/// Three groups (`contracts/screen-layout.md` 2.3, FR-003): ［開く］［書き出し］ |
/// the five viewpoints | theme, ［設定］, ［ヘルプ］. ［開く］ stays at index 0
/// (`vk_context.zig` tests click it by index). ［フォルダを開く］ is in 「ファイル」;
/// 変数・表示設定・レイヤー are the panels' sections and 断面 is the right
/// panel's switch (T068).
pub const toolbar_buttons = [_]ToolbarButtonDef{
    // The folder icon and the text (the user's answer, 2026-12-14: 42 holds no icon).
    .{ .label = "開く", .width = 62.0, .group = 0, .kind = .open_file, .icon = .folder_open, .compact_icon = .folder_open },
    .{ .label = "書き出し", .width = 64.0, .group = 0, .kind = .open_export, .compact_icon = .export_file },
    .{ .label = "全体表示", .width = 62.0, .group = 1, .kind = .fit_all, .compact_icon = .view_fit_all },
    .{ .label = "正面", .width = 43.0, .group = 1, .kind = .preset_front, .compact_icon = .view_front },
    .{ .label = "上面", .width = 43.0, .group = 1, .kind = .preset_top, .compact_icon = .view_top },
    .{ .label = "側面", .width = 43.0, .group = 1, .kind = .preset_side, .compact_icon = .view_side },
    .{ .label = "等角", .width = 43.0, .group = 1, .kind = .preset_iso, .compact_icon = .view_iso },
    .{ .label = "ダーク", .width = 48.0, .group = 2, .kind = .theme_dark },
    .{ .label = "ライト", .width = 44.0, .group = 2, .kind = .theme_light },
    .{ .label = "設定", .width = 30.0, .group = 2, .kind = .open_settings, .icon = .gear },
    .{ .label = "ヘルプ", .width = 30.0, .group = 2, .kind = .open_help, .icon = .help_circle },
};

/// Index of the first toolbar button of `kind`.
pub fn toolbarIndexOf(kind: ToolbarKind) usize {
    for (toolbar_buttons, 0..) |btn, i| {
        if (btn.kind == kind) return i;
    }
    unreachable;
}
