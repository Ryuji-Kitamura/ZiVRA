//! Module `ui` (refactor step 7): The Studio 2D UI: state, layout, vertices, menus, help, icons.

pub const export_hud_layout = @import("export_hud_layout.zig");
pub const help_texts = @import("help_texts.zig");
pub const menu_model = @import("menu_model.zig");
pub const studio_overlay = @import("studio_overlay.zig");
pub const overlay_layout = @import("overlay_layout.zig");
pub const text_utf8 = @import("text_utf8.zig");
pub const picker_logic = @import("picker_logic.zig");
pub const overlay_logic = @import("overlay_logic.zig");
pub const phrase_break = @import("phrase_break.zig");
pub const ui_state = @import("ui_state.zig");
pub const vector_icons = @import("vector_icons.zig");
pub const overlay_texts = @import("overlay_texts.zig");
pub const toolbar_model = @import("toolbar_model.zig");

comptime {
    _ = export_hud_layout;
    _ = help_texts;
    _ = menu_model;
    _ = studio_overlay;
    _ = overlay_layout;
    _ = text_utf8;
    _ = picker_logic;
    _ = overlay_logic;
    _ = phrase_break;
    _ = ui_state;
    _ = vector_icons;
    _ = overlay_texts;
    _ = toolbar_model;
}
