//! Module `render` (refactor step 7): Vulkan rendering, the camera, and scene guides.

pub const camera = @import("camera.zig");
pub const scene_guides = @import("scene_guides.zig");
pub const ui_vertex = @import("ui_vertex.zig");
pub const vk_c = @import("vk_c.zig");
pub const vk_context = @import("vk_context.zig");
pub const mvp_math = @import("mvp_math.zig");
pub const vk_setup = @import("vk_setup.zig");

comptime {
    _ = camera;
    _ = scene_guides;
    _ = ui_vertex;
    _ = vk_c;
    _ = vk_context;
    _ = mvp_math;
    _ = vk_setup;
}
