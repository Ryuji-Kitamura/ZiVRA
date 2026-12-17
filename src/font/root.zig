//! Module `font` (refactor step 7): TrueType rasterizing and the glyph atlas.

pub const glyph_atlas = @import("glyph_atlas.zig");
pub const ttf_rasterizer = @import("ttf_rasterizer.zig");

comptime {
    _ = glyph_atlas;
    _ = ttf_rasterizer;
}
