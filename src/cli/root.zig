//! Module `cli` (refactor step 7): The CLI subcommands.

pub const commands = @import("commands.zig");
pub const flags = @import("flags.zig");
pub const mesh_io = @import("mesh_io.zig");

comptime {
    _ = commands;
    _ = flags;
    _ = mesh_io;
}
