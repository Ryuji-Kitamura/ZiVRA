//! Menu bar model of the studio shell (`011-ui-redesign`, `data-model.md` 2):
//! the four menus, the commands their items and shortcut keys trigger, the
//! per-OS key combinations and their labels (spec 表 2, FR-002・FR-020).
//! Pure: no drawing and no window state. The UI and render layers see OS
//! differences only through the `os` argument.
//!
//! - `commandForKey`: command for a key event, or `null`.
//! - `shortcutLabel`: key combination shown beside a menu item.
//! - `items`: menu items of one menu (spec 表 2).

const std = @import("std");
const builtin = @import("builtin");
const window = @import("platform").window;

pub const Key = window.Key;
pub const Modifiers = window.Modifiers;

/// OS whose key conventions apply (`FR-020`: Command on macOS, Ctrl elsewhere).
pub const Os = enum {
    linux,
    windows,
    macos,
};

/// Key conventions of the OS `tag`. Other Unix-likes use the Linux conventions.
pub fn osOf(tag: std.Target.Os.Tag) Os {
    return switch (tag) {
        .windows => .windows,
        .macos => .macos,
        else => .linux,
    };
}

/// OS of the running build.
pub const host_os: Os = osOf(builtin.os.tag);

/// Menus of the menu bar, left to right (`data-model.md` 2.1).
pub const MenuId = enum {
    file,
    edit,
    view,
    help,
};

/// Every menu, left to right.
pub const all_menus = [_]MenuId{ .file, .edit, .view, .help };

/// Commands triggered by menu items and shortcut keys (`data-model.md` 2.2).
pub const Command = enum {
    open_file,
    open_folder,
    /// F5. Reads the folders of the folder-opened layers again (`012`, FR-019).
    reload,
    export_media,
    open_settings,
    quit,
    reset_view,
    undo_layer_removal,
    toggle_left_panel,
    toggle_right_panel,
    /// Ctrl+B. No menu item of its own; labeled beside "左のパネル".
    toggle_side_panels,
    toggle_gizmo,
    toggle_colorbar,
    /// 「比較サマリを表示」 (`013` FR-018): the same switch as the right panel's.
    toggle_compare_hud,
    toggle_grid_floor,
    toggle_bounds_box,
    toggle_fullscreen,
    open_background,
    show_shortcuts,
    show_about,
};

/// Whether an item runs once or shows an on / off mark.
pub const ItemKind = enum {
    action,
    toggle,
};

/// When an item is Disabled (`UI-004`).
pub const DisabledWhen = enum {
    never,
    /// No data is loaded.
    no_data,
    /// There is no removed layer to restore.
    nothing_to_undo,
    /// Fewer than two layers: nothing to compare (`013` FR-018).
    fewer_than_two_layers,
};

/// One menu item (spec 表 2).
pub const MenuItem = struct {
    label: []const u8,
    command: Command,
    kind: ItemKind,
    disabled_when: DisabledWhen = .never,
    /// Command whose `shortcutLabel` is shown beside the item; `null` uses
    /// `command`. Set only for "左のパネル" (Ctrl+B, `toggle_side_panels`).
    shortcut: ?Command = null,
};

/// Name of `menu` on the menu bar.
pub fn menuLabel(menu: MenuId) []const u8 {
    return switch (menu) {
        .file => "ファイル",
        .edit => "編集",
        .view => "表示",
        .help => "ヘルプ",
    };
}

const file_items = [_]MenuItem{
    .{ .label = "開く…", .command = .open_file, .kind = .action },
    .{ .label = "フォルダを開く…", .command = .open_folder, .kind = .action },
    .{ .label = "再読み込み", .command = .reload, .kind = .action },
    .{ .label = "書き出し…", .command = .export_media, .kind = .action, .disabled_when = .no_data },
    .{ .label = "環境設定…", .command = .open_settings, .kind = .action },
    .{ .label = "終了", .command = .quit, .kind = .action },
};

const edit_items = [_]MenuItem{
    .{ .label = "視点を初期に戻す", .command = .reset_view, .kind = .action, .disabled_when = .no_data },
    .{ .label = "レイヤーの削除を元に戻す", .command = .undo_layer_removal, .kind = .action, .disabled_when = .nothing_to_undo },
};

const view_items = [_]MenuItem{
    .{ .label = "左のパネル", .command = .toggle_left_panel, .kind = .toggle, .shortcut = .toggle_side_panels },
    .{ .label = "右のパネル", .command = .toggle_right_panel, .kind = .toggle },
    .{ .label = "方位ギズモを表示", .command = .toggle_gizmo, .kind = .toggle },
    .{ .label = "カラーバーを表示", .command = .toggle_colorbar, .kind = .toggle },
    .{ .label = "比較サマリを表示", .command = .toggle_compare_hud, .kind = .toggle, .disabled_when = .fewer_than_two_layers },
    .{ .label = "グリッド床を表示", .command = .toggle_grid_floor, .kind = .toggle },
    .{ .label = "境界ボックスを表示", .command = .toggle_bounds_box, .kind = .toggle },
    .{ .label = "全画面表示", .command = .toggle_fullscreen, .kind = .toggle },
    .{ .label = "背景色…", .command = .open_background, .kind = .action },
};

const help_items = [_]MenuItem{
    .{ .label = "キーボードショートカット", .command = .show_shortcuts, .kind = .action },
    .{ .label = "ZiVRA について", .command = .show_about, .kind = .action },
};

/// Items of `menu`, top to bottom (spec 表 2).
pub fn items(menu: MenuId) []const MenuItem {
    return switch (menu) {
        .file => &file_items,
        .edit => &edit_items,
        .view => &view_items,
        .help => &help_items,
    };
}

/// Letter or punctuation pressed with the primary modifier, and whether
/// Shift must be held, for each command that has one (`data-model.md` 2.2).
const LetterShortcut = struct { cmd: Command, char: u8, shift: bool = false };

const letter_shortcuts = [_]LetterShortcut{
    .{ .cmd = .open_file, .char = 'o' },
    .{ .cmd = .open_folder, .char = 'o', .shift = true },
    .{ .cmd = .export_media, .char = 'e' },
    .{ .cmd = .open_settings, .char = ',' },
    .{ .cmd = .quit, .char = 'q' },
    .{ .cmd = .undo_layer_removal, .char = 'z' },
    .{ .cmd = .toggle_side_panels, .char = 'b' },
};

/// Command for a key event, or `null` when the key triggers none
/// (`data-model.md` 2.2). Letters are case-insensitive. The primary modifier
/// is Command (`mods.super`) on macOS and Ctrl elsewhere; on macOS Ctrl+Z
/// also undoes (FR-013). Shift must match the table (only Ctrl+Shift+O uses
/// it). F5 (no modifier) and F11 are the same on every OS. Nothing is
/// triggered while Alt is held (Alt+F4 belongs to the OS).
pub fn commandForKey(key: Key, codepoint: u21, mods: Modifiers, os: Os) ?Command {
    if (mods.alt) return null;
    switch (key) {
        .f5 => return if (mods.ctrl or mods.super or mods.shift) null else .reload,
        .f11 => return .toggle_fullscreen,
        .character => {},
        else => return null,
    }
    if (codepoint > 0x7f) return null;
    const ch = std.ascii.toLower(@intCast(codepoint));
    const primary_held = if (os == .macos) mods.super else mods.ctrl;
    if (!primary_held) {
        // macOS keeps the existing Ctrl+Z beside Command+Z (FR-013).
        if (os == .macos and mods.ctrl and !mods.shift and ch == 'z') return .undo_layer_removal;
        return null;
    }
    for (letter_shortcuts) |s| {
        if (s.char == ch and s.shift == mods.shift) return s.cmd;
    }
    return null;
}

/// Key combination shown beside a menu item for `os`, or `""` when `cmd`
/// has none. Ctrl is shown as ⌘ on macOS (FR-020).
pub fn shortcutLabel(cmd: Command, os: Os) []const u8 {
    const mac = os == .macos;
    return switch (cmd) {
        .open_file => if (mac) "⌘O" else "Ctrl+O",
        .open_folder => if (mac) "⇧⌘O" else "Ctrl+Shift+O",
        .export_media => if (mac) "⌘E" else "Ctrl+E",
        .open_settings => if (mac) "⌘," else "Ctrl+,",
        .quit => if (mac) "⌘Q" else "Ctrl+Q",
        .undo_layer_removal => if (mac) "⌘Z" else "Ctrl+Z",
        .toggle_side_panels => if (mac) "⌘B" else "Ctrl+B",
        .reload => "F5",
        .toggle_fullscreen => "F11",
        .reset_view,
        .toggle_left_panel,
        .toggle_right_panel,
        .toggle_gizmo,
        .toggle_colorbar,
        .toggle_compare_hud,
        .toggle_grid_floor,
        .toggle_bounds_box,
        .open_background,
        .show_shortcuts,
        .show_about,
        => "",
    };
}

/// Key combination shown beside `item` for `os` (`shortcut`, else `command`).
pub fn itemShortcutLabel(item: MenuItem, os: Os) []const u8 {
    return shortcutLabel(item.shortcut orelse item.command, os);
}

test "menu_model declarations compile" {
    for (all_menus) |menu| {
        try std.testing.expect(menuLabel(menu).len > 0);
        _ = items(menu);
    }
    for (std.enums.values(Command)) |cmd| {
        for (std.enums.values(Os)) |os| _ = shortcutLabel(cmd, os);
    }
    _ = commandForKey(.character, 'o', .{ .ctrl = true }, host_os);
}

// T024 (`011-ui-redesign`): spec 表 2, FR-002・FR-013・FR-020・FR-029,
// SC-011-5, `data-model.md` 2.

const all_os = [_]Os{ .linux, .windows, .macos };

/// Primary shortcut modifier of `os` (Command on macOS, Ctrl elsewhere).
fn primary(os: Os, shift: bool) Modifiers {
    return if (os == .macos) .{ .super = true, .shift = shift } else .{ .ctrl = true, .shift = shift };
}

const KeyCase = struct { key: Key = .character, cp: u21 = 0, shift: bool = false, cmd: Command };

/// Every key combination of `data-model.md` 2.2, with the primary modifier.
const key_cases = [_]KeyCase{
    .{ .cp = 'o', .cmd = .open_file },
    .{ .cp = 'o', .shift = true, .cmd = .open_folder },
    .{ .cp = 'e', .cmd = .export_media },
    .{ .cp = ',', .cmd = .open_settings },
    .{ .cp = 'q', .cmd = .quit },
    .{ .cp = 'z', .cmd = .undo_layer_removal },
    .{ .cp = 'b', .cmd = .toggle_side_panels },
};

test "T024 (green in T030) commandForKey maps every 表 2 shortcut on Linux, Windows and macOS" {
    for (all_os) |os| {
        for (key_cases) |c| {
            const lower = commandForKey(c.key, c.cp, primary(os, c.shift), os);
            try std.testing.expectEqual(@as(?Command, c.cmd), lower);
            // Letters are case-insensitive (Shift or Windows' upper-case virtual keys).
            if (c.cp >= 'a' and c.cp <= 'z') {
                const upper = commandForKey(c.key, c.cp - 32, primary(os, c.shift), os);
                try std.testing.expectEqual(@as(?Command, c.cmd), upper);
            }
        }
        try std.testing.expectEqual(@as(?Command, .open_folder), commandForKey(.character, 'O', primary(os, true), os));
        try std.testing.expectEqual(@as(?Command, .toggle_fullscreen), commandForKey(.f11, 0, .{}, os));
    }
}

test "T024 (green in T030) commandForKey uses Command on macOS and Ctrl elsewhere" {
    // Ctrl does not trigger the 表 2 shortcuts on macOS, except Ctrl+Z (FR-013).
    for (key_cases) |c| {
        const got = commandForKey(c.key, c.cp, .{ .ctrl = true, .shift = c.shift }, .macos);
        if (c.cmd == .undo_layer_removal) {
            try std.testing.expectEqual(@as(?Command, .undo_layer_removal), got);
        } else {
            try std.testing.expectEqual(@as(?Command, null), got);
        }
    }
    try std.testing.expectEqual(@as(?Command, .undo_layer_removal), commandForKey(.character, 'Z', .{ .ctrl = true }, .macos));
    // Command does not replace Ctrl on Linux and Windows.
    for ([_]Os{ .linux, .windows }) |os| {
        for (key_cases) |c| {
            try std.testing.expectEqual(@as(?Command, null), commandForKey(c.key, c.cp, .{ .super = true, .shift = c.shift }, os));
        }
    }
}

test "T024 (green in T030) commandForKey ignores Alt, plain letters and other keys" {
    for (all_os) |os| {
        for (key_cases) |c| {
            var m = primary(os, c.shift);
            m.alt = true;
            try std.testing.expectEqual(@as(?Command, null), commandForKey(c.key, c.cp, m, os));
        }
        try std.testing.expectEqual(@as(?Command, null), commandForKey(.f11, 0, .{ .alt = true }, os));
        // Alt+F4 is left to the OS.
        try std.testing.expectEqual(@as(?Command, null), commandForKey(.f4, 0, .{ .alt = true }, os));
        // Plain `q` / `Q` no longer quits (FR-029); only Ctrl+Q / Command+Q does.
        try std.testing.expectEqual(@as(?Command, null), commandForKey(.character, 'q', .{}, os));
        try std.testing.expectEqual(@as(?Command, null), commandForKey(.character, 'Q', .{ .shift = true }, os));
        for (key_cases) |c| {
            try std.testing.expectEqual(@as(?Command, null), commandForKey(c.key, c.cp, .{ .shift = c.shift }, os));
        }
        // Keys outside 表 2.
        try std.testing.expectEqual(@as(?Command, null), commandForKey(.character, 'x', primary(os, false), os));
        try std.testing.expectEqual(@as(?Command, null), commandForKey(.escape, 0, .{}, os));
        try std.testing.expectEqual(@as(?Command, null), commandForKey(.space, 0, .{}, os));
        try std.testing.expectEqual(@as(?Command, null), commandForKey(.f10, 0, .{}, os));
    }
    var quits: usize = 0;
    for (all_os) |os| {
        for (std.enums.values(Key)) |key| {
            var cp: u21 = 0;
            while (cp < 128) : (cp += 1) {
                for ([_]bool{ false, true }) |ctrl| for ([_]bool{ false, true }) |sup| for ([_]bool{ false, true }) |shift| {
                    const m = Modifiers{ .ctrl = ctrl, .super = sup, .shift = shift };
                    if (commandForKey(key, cp, m, os) == .quit) {
                        quits += 1;
                        try std.testing.expectEqual(Key.character, key);
                        try std.testing.expect(cp == 'q' or cp == 'Q');
                        try std.testing.expect(if (os == .macos) sup else ctrl);
                    }
                };
            }
        }
    }
    try std.testing.expect(quits > 0);
}

test "T024 (green in T030) shortcutLabel shows the key of each OS" {
    const Label = struct { cmd: Command, pc: []const u8, mac: []const u8 };
    const labels = [_]Label{
        .{ .cmd = .open_file, .pc = "Ctrl+O", .mac = "⌘O" },
        .{ .cmd = .open_folder, .pc = "Ctrl+Shift+O", .mac = "⇧⌘O" },
        .{ .cmd = .export_media, .pc = "Ctrl+E", .mac = "⌘E" },
        .{ .cmd = .open_settings, .pc = "Ctrl+,", .mac = "⌘," },
        .{ .cmd = .quit, .pc = "Ctrl+Q", .mac = "⌘Q" },
        .{ .cmd = .undo_layer_removal, .pc = "Ctrl+Z", .mac = "⌘Z" },
        .{ .cmd = .toggle_side_panels, .pc = "Ctrl+B", .mac = "⌘B" },
        .{ .cmd = .toggle_fullscreen, .pc = "F11", .mac = "F11" },
        .{ .cmd = .reload, .pc = "F5", .mac = "F5" },
    };
    for (std.enums.values(Command)) |cmd| {
        var expected_pc: []const u8 = "";
        var expected_mac: []const u8 = "";
        for (labels) |l| {
            if (l.cmd == cmd) {
                expected_pc = l.pc;
                expected_mac = l.mac;
            }
        }
        try std.testing.expectEqualStrings(expected_pc, shortcutLabel(cmd, .linux));
        try std.testing.expectEqualStrings(expected_pc, shortcutLabel(cmd, .windows));
        try std.testing.expectEqualStrings(expected_mac, shortcutLabel(cmd, .macos));
    }
    // The label and the key agree: every labeled command is reached by its key.
    for (all_os) |os| {
        for (key_cases) |c| try std.testing.expect(shortcutLabel(c.cmd, os).len > 0);
    }
}

test "T024 (green in T030) menu items follow 表 2" {
    const Expected = struct {
        menu: MenuId,
        label: []const u8,
        command: Command,
        kind: ItemKind,
        disabled_when: DisabledWhen = .never,
        shortcut: ?Command = null,
    };
    const table = [_]Expected{
        .{ .menu = .file, .label = "開く…", .command = .open_file, .kind = .action },
        .{ .menu = .file, .label = "フォルダを開く…", .command = .open_folder, .kind = .action },
        .{ .menu = .file, .label = "再読み込み", .command = .reload, .kind = .action },
        .{ .menu = .file, .label = "書き出し…", .command = .export_media, .kind = .action, .disabled_when = .no_data },
        .{ .menu = .file, .label = "環境設定…", .command = .open_settings, .kind = .action },
        .{ .menu = .file, .label = "終了", .command = .quit, .kind = .action },
        .{ .menu = .edit, .label = "視点を初期に戻す", .command = .reset_view, .kind = .action, .disabled_when = .no_data },
        .{ .menu = .edit, .label = "レイヤーの削除を元に戻す", .command = .undo_layer_removal, .kind = .action, .disabled_when = .nothing_to_undo },
        .{ .menu = .view, .label = "左のパネル", .command = .toggle_left_panel, .kind = .toggle, .shortcut = .toggle_side_panels },
        .{ .menu = .view, .label = "右のパネル", .command = .toggle_right_panel, .kind = .toggle },
        .{ .menu = .view, .label = "方位ギズモを表示", .command = .toggle_gizmo, .kind = .toggle },
        .{ .menu = .view, .label = "カラーバーを表示", .command = .toggle_colorbar, .kind = .toggle },
        .{ .menu = .view, .label = "比較サマリを表示", .command = .toggle_compare_hud, .kind = .toggle, .disabled_when = .fewer_than_two_layers },
        .{ .menu = .view, .label = "グリッド床を表示", .command = .toggle_grid_floor, .kind = .toggle },
        .{ .menu = .view, .label = "境界ボックスを表示", .command = .toggle_bounds_box, .kind = .toggle },
        .{ .menu = .view, .label = "全画面表示", .command = .toggle_fullscreen, .kind = .toggle },
        .{ .menu = .view, .label = "背景色…", .command = .open_background, .kind = .action },
        .{ .menu = .help, .label = "キーボードショートカット", .command = .show_shortcuts, .kind = .action },
        .{ .menu = .help, .label = "ZiVRA について", .command = .show_about, .kind = .action },
    };
    var total: usize = 0;
    for (all_menus) |menu| {
        var expected_n: usize = 0;
        for (table) |e| {
            if (e.menu != menu) continue;
            const got = items(menu);
            try std.testing.expect(expected_n < got.len);
            const it = got[expected_n];
            try std.testing.expectEqualStrings(e.label, it.label);
            try std.testing.expectEqual(e.command, it.command);
            try std.testing.expectEqual(e.kind, it.kind);
            try std.testing.expectEqual(e.disabled_when, it.disabled_when);
            try std.testing.expectEqual(e.shortcut, it.shortcut);
            expected_n += 1;
        }
        try std.testing.expectEqual(expected_n, items(menu).len);
        total += expected_n;
    }
    // Every command but Ctrl+B has exactly one menu item.
    try std.testing.expectEqual(std.enums.values(Command).len - 1, total);
    for (std.enums.values(Command)) |cmd| {
        var n: usize = 0;
        for (all_menus) |menu| for (items(menu)) |it| {
            if (it.command == cmd) n += 1;
        };
        try std.testing.expectEqual(@as(usize, if (cmd == .toggle_side_panels) 0 else 1), n);
    }
    // Menu bar names, left to right.
    try std.testing.expectEqualStrings("ファイル", menuLabel(.file));
    try std.testing.expectEqualStrings("編集", menuLabel(.edit));
    try std.testing.expectEqualStrings("表示", menuLabel(.view));
    try std.testing.expectEqualStrings("ヘルプ", menuLabel(.help));
}

test "T024 (green in T030) itemShortcutLabel shows Ctrl+B beside the left panel item" {
    for (all_os) |os| {
        for (all_menus) |menu| for (items(menu)) |it| {
            const want = shortcutLabel(it.shortcut orelse it.command, os);
            try std.testing.expectEqualStrings(want, itemShortcutLabel(it, os));
        };
    }
    try std.testing.expectEqualStrings("Ctrl+B", itemShortcutLabel(.{ .label = "左のパネル", .command = .toggle_left_panel, .kind = .toggle, .shortcut = .toggle_side_panels }, .linux));
    try std.testing.expectEqualStrings("⌘B", itemShortcutLabel(.{ .label = "左のパネル", .command = .toggle_left_panel, .kind = .toggle, .shortcut = .toggle_side_panels }, .macos));
}

// T102 (`011-ui-redesign`, T100 の I-03): the key table and the labels agree.

test "T102 shortcutLabel spells the key of letter_shortcuts" {
    for (all_os) |os| {
        for (std.enums.values(Command)) |cmd| {
            var buf: [32]u8 = undefined;
            var expected: []const u8 = switch (cmd) {
                .toggle_fullscreen => "F11",
                .reload => "F5",
                else => "",
            };
            for (letter_shortcuts) |s| {
                if (s.cmd != cmd) continue;
                const ch = std.ascii.toUpper(s.char);
                expected = if (os == .macos)
                    try std.fmt.bufPrint(&buf, "{s}⌘{c}", .{ if (s.shift) "⇧" else "", ch })
                else
                    try std.fmt.bufPrint(&buf, "Ctrl+{s}{c}", .{ if (s.shift) "Shift+" else "", ch });
            }
            try std.testing.expectEqualStrings(expected, shortcutLabel(cmd, os));
        }
    }
}

// T030 (`012-bugfix-and-reload`): FR-019, `data-model.md` 4.4.

test "T030 F5 alone is Command.reload on Linux, Windows and macOS" {
    for (all_os) |os| {
        try std.testing.expectEqual(@as(?Command, .reload), commandForKey(.f5, 0, .{}, os));
        try std.testing.expectEqualStrings("F5", shortcutLabel(.reload, os));
        // With a modifier: nothing (`data-model.md` 4.4, no modifier).
        for ([_]Modifiers{ .{ .alt = true }, .{ .ctrl = true }, .{ .super = true }, .{ .shift = true } }) |m| {
            try std.testing.expectEqual(@as(?Command, null), commandForKey(.f5, 0, m, os));
        }
        // No other key reloads.
        for (std.enums.values(Key)) |key| {
            var cp: u21 = 0;
            while (cp < 128) : (cp += 1) {
                for ([_]bool{ false, true }) |ctrl| for ([_]bool{ false, true }) |sup| for ([_]bool{ false, true }) |shift| {
                    const m = Modifiers{ .ctrl = ctrl, .super = sup, .shift = shift };
                    if (commandForKey(key, cp, m, os) == .reload) try std.testing.expectEqual(Key.f5, key);
                };
            }
        }
    }
}

test "T030 「再読み込み」 is in the File menu right under 「フォルダを開く…」 with F5" {
    const file = items(.file);
    var at: ?usize = null;
    for (file, 0..) |it, i| {
        if (it.command == .reload) at = i;
    }
    const i = at orelse return error.TestUnexpectedResult;
    try std.testing.expect(i >= 1);
    try std.testing.expectEqual(Command.open_folder, file[i - 1].command);
    try std.testing.expectEqualStrings("再読み込み", file[i].label);
    try std.testing.expectEqual(ItemKind.action, file[i].kind);
    // Never Disabled: without a folder-opened layer it says so in a toast.
    try std.testing.expectEqual(DisabledWhen.never, file[i].disabled_when);
    for (all_os) |os| try std.testing.expectEqualStrings("F5", itemShortcutLabel(file[i], os));
    // Only in the File menu.
    for ([_]MenuId{ .edit, .view, .help }) |menu| {
        for (items(menu)) |it| try std.testing.expect(it.command != .reload);
    }
}
