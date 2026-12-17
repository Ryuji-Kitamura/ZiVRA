//! Module `data` (refactor step 7): Mesh data structures (SoA) and the generational arena.

pub const gen_arena = @import("gen_arena.zig");
pub const soa_mesh = @import("soa_mesh.zig");

comptime {
    _ = gen_arena;
    _ = soa_mesh;
}
