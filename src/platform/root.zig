//! Module `platform` (refactor step 7): OS differences: memory maps, folders, dialogs, process memory, windows, the DLL search order.

pub const dialog = @import("dialog.zig");
pub const mmap = @import("mmap.zig");
pub const paths = @import("paths.zig");
pub const process_memory = @import("process_memory.zig");
pub const window = @import("window.zig");
pub const env_vars = @import("env_vars.zig");
pub const icon_ico = @import("icon_ico.zig");
pub const dll_search = @import("dll_search.zig");

comptime {
    _ = dialog;
    _ = mmap;
    _ = paths;
    _ = process_memory;
    _ = window;
    _ = env_vars;
    _ = icon_ico;
    _ = dll_search;
}
