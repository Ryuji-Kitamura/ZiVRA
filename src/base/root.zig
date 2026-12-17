//! Module `base` (refactor step 7): Values and size rules shared by the OS, the renderer, and the UI.

pub const design_tokens = @import("design_tokens.zig");
pub const shell_layout = @import("shell_layout.zig");
pub const ui_scale = @import("ui_scale.zig");
pub const version = @import("version.zig");

comptime {
    _ = design_tokens;
    _ = shell_layout;
    _ = ui_scale;
    _ = version;
}
