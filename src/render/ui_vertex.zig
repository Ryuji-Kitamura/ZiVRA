//! UI vertex, push-constant, and draw-segment layouts shared by the UI
//! builders and the renderer (moved from `src/ui/studio_overlay.zig` in refactor step S2).

const shell_layout = @import("base").shell_layout;

/// Per-vertex layout matching `shaders/ui.vert` (48 bytes).
pub const UiVertex = extern struct {
    pos_px: [2]f32,
    uv: [2]f32,
    color: [4]f32,
    params: [4]f32,
};

/// Push constant layout matching `shaders/ui.vert` (16 bytes).
pub const UiPushConstants = extern struct {
    screen_size: [2]f32,
    /// Hairline ring width in physical px (`ui_scale.hairlinePx`); `<= 0`
    /// selects 1px in the shader.
    hairline_px: f32 = 0.0,
    _pad: f32 = 0.0,
};

comptime {
    if (@sizeOf(UiVertex) != 48) @compileError("UiVertex must be 48 bytes");
    if (@sizeOf(UiPushConstants) != 16) @compileError("UiPushConstants must be 16 bytes");
}

/// One draw of the UI vertices with its own scissor (`data-model.md` 4.1).
pub const UiDrawSegment = struct {
    first_vertex: u32,
    vertex_count: u32,
    /// Physical clip rect; `null` = the whole window.
    clip: ?shell_layout.PixelRect = null,
};
