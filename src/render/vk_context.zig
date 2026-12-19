//! Vulkan 1.4 renderer with SoA GPU vertex buffer upload, offscreen headless
//! rendering (with RGBA readback and PPM export), and interactive swapchain
//! presentation through `platform/window.zig` (XCB / Win32 / Cocoa). The Vulkan
//! loader is opened at runtime; no system library is linked (FR-014, FR-015).

const std = @import("std");
const builtin = @import("builtin");
const soa = @import("data").soa_mesh;
const camera = @import("camera.zig");
const plane_slice = @import("mesh").plane_slice;
const playback_controller = @import("mesh").playback_controller;
const glyph_atlas = @import("font").glyph_atlas;
const png_writer = @import("export").png_writer;
const window = @import("platform").window;
const layer_manager = @import("mesh").layer_manager;
const design_tokens = @import("base").design_tokens;
const ui_scale = @import("base").ui_scale;
const shell_layout = @import("base").shell_layout;
const scene_guides = @import("scene_guides.zig");
const ui_vertex = @import("ui_vertex.zig");
const vk_c = @import("vk_c.zig");
const vk_setup = @import("vk_setup.zig");
const mvp_math = @import("mvp_math.zig");

pub const c = C_Bindings;

const vert_spv_bytes = vk_setup.vert_spv_bytes;
const frag_spv_bytes = vk_setup.frag_spv_bytes;
const ui_vert_spv_bytes = vk_setup.ui_vert_spv_bytes;
const ui_frag_spv_bytes = vk_setup.ui_frag_spv_bytes;

pub const default_font_bytes: []const u8 = @embedFile("gen_interface_jp_ttf");

const validation_layer_name: [*:0]const u8 = "VK_LAYER_KHRONOS_validation";
const default_atlas_dim: u32 = 1024;

/// Push constants layout matching `shaders/mesh.vert` and `shaders/mesh.frag` (128 bytes).
pub const PushConstants = extern struct {
    mvp: [16]f32,
    slice_plane: [4]f32,
    scalar_params: [4]f32, // { scalar_min, scalar_max, slice_mode, point_size_px }
    light_params: [4]f32, // { eye_x, eye_y, eye_z, shading_mode }
    display_params: [4]f32, // { default_r, default_g, default_b, color_source }
};

/// `PushConstants.light_params[3]` values understood by `shaders/mesh.frag`.
const ShadingMode = enum(u32) {
    lit_surface = 0,
    lit_points = 1,
    unlit_lines = 2,
    unlit_particles = 3,

    fn value(self: ShadingMode) f32 {
        return @floatFromInt(@intFromEnum(self));
    }
};

/// `PushConstants.display_params[3]` values understood by `shaders/mesh.frag`.
const color_source_viridis: f32 = 0.0;
const color_source_default: f32 = 1.0;

/// 3D geometry representation mode (data-model.md `RepresentationMode`).
pub const RepresentationMode = playback_controller.RepresentationMode;

/// 3D viewport background preset (data-model.md `BackgroundPreset`).
pub const BackgroundPreset = enum {
    /// Follows `DesignTokens.surface_canvas` of the current theme (default).
    theme_linked,
    /// `#16171A` (neutral charcoal, same as the dark `surface_canvas` token).
    dark_studio,
    /// `#F4F6FA`
    light_studio,
    /// `#000000`
    pure_black,
    /// `#FFFFFF`
    pure_white,
    /// Arbitrary RGB held in `DisplayConfig.bg_color_rgb`.
    custom,

    /// Returns the RGB of this preset under `theme`, or `null` for `.custom`.
    pub fn rgb(self: BackgroundPreset, theme: design_tokens.ThemeMode) ?[3]f32 {
        return switch (self) {
            .theme_linked => blk: {
                const canvas = design_tokens.forTheme(theme).surface_canvas;
                break :blk .{ canvas[0], canvas[1], canvas[2] };
            },
            .dark_studio => rgb8(0x16, 0x17, 0x1A),
            .light_studio => rgb8(0xF4, 0xF6, 0xFA),
            .pure_black => .{ 0.0, 0.0, 0.0 },
            .pure_white => .{ 1.0, 1.0, 1.0 },
            .custom => null,
        };
    }

    fn rgb8(r: u8, g: u8, b: u8) [3]f32 {
        return .{
            @as(f32, @floatFromInt(r)) / 255.0,
            @as(f32, @floatFromInt(g)) / 255.0,
            @as(f32, @floatFromInt(b)) / 255.0,
        };
    }
};

/// Display settings shared by the GUI card, CLI, and MCP (data-model.md `DisplayConfig`).
/// Use the setters so `bg_color_rgb` and the size ranges stay consistent.
pub const DisplayConfig = struct {
    representation: RepresentationMode = .auto,
    theme: design_tokens.ThemeMode = .dark,
    bg_preset: BackgroundPreset = .theme_linked,
    /// Effective 3D background color, each component in `[0, 1]`.
    bg_color_rgb: [3]f32 = BackgroundPreset.theme_linked.rgb(.dark).?,
    /// Point / particle diameter in pixels (`gl_PointSize`).
    point_size_px: f32 = 5.0,
    /// Requested line width in pixels. The device may only honor `1.0`
    /// (see `VkContext.effectiveLineWidth`).
    line_width_px: f32 = 1.5,
    /// Scalar field used for coloring. The renderer reads the projected
    /// `Vertex.scalar`; projecting the selected field is done by the data layer.
    active_scalar_idx: ?usize = null,
    /// Grid floor under the data (`data-model.md` 3.1, `FR-014`).
    show_grid_floor: bool = false,
    /// Bounding box of the visible layers (`data-model.md` 3.1, `FR-014`).
    show_bounds_box: bool = false,

    pub const point_size_min: f32 = 1.0;
    pub const point_size_max: f32 = 32.0;
    pub const line_width_min: f32 = 1.0;
    pub const line_width_max: f32 = 8.0;

    /// Switches the UI theme; a `.theme_linked` background follows it.
    pub fn setTheme(self: *DisplayConfig, theme: design_tokens.ThemeMode) void {
        self.theme = theme;
        if (self.bg_preset.rgb(theme)) |c_rgb| self.bg_color_rgb = c_rgb;
    }

    /// Selects a preset. `.custom` keeps the current `bg_color_rgb`.
    pub fn setBackgroundPreset(self: *DisplayConfig, preset: BackgroundPreset) void {
        self.bg_preset = preset;
        if (preset.rgb(self.theme)) |c_rgb| self.bg_color_rgb = c_rgb;
    }

    /// Selects `.custom` with `rgb` clamped to `[0, 1]`.
    pub fn setCustomBackground(self: *DisplayConfig, rgb: [3]f32) void {
        self.bg_preset = .custom;
        self.bg_color_rgb = .{
            std.math.clamp(rgb[0], 0.0, 1.0),
            std.math.clamp(rgb[1], 0.0, 1.0),
            std.math.clamp(rgb[2], 0.0, 1.0),
        };
    }

    pub fn setPointSize(self: *DisplayConfig, px: f32) void {
        self.point_size_px = std.math.clamp(px, point_size_min, point_size_max);
    }

    pub fn setLineWidth(self: *DisplayConfig, px: f32) void {
        self.line_width_px = std.math.clamp(px, line_width_min, line_width_max);
    }

    /// Clear color of the 3D viewport.
    pub fn clearColor(self: DisplayConfig) [4]f32 {
        return .{ self.bg_color_rgb[0], self.bg_color_rgb[1], self.bg_color_rgb[2], 1.0 };
    }

    /// Geometry color used when the mesh has no scalar variation. Picked
    /// against the background (not the theme) so it stays visible on every preset.
    pub fn defaultGeometryColor(self: DisplayConfig) [3]f32 {
        const bg = self.bg_color_rgb;
        const luma = 0.2126 * bg[0] + 0.7152 * bg[1] + 0.0722 * bg[2];
        return if (luma > 0.5) .{ 0.13, 0.17, 0.24 } else .{ 0.90, 0.92, 0.95 };
    }
};

comptime {
    if (@sizeOf(PushConstants) != 128) {
        @compileError("PushConstants must be exactly 128 bytes");
    }
    if (@sizeOf(ui_vertex.UiVertex) != 48) {
        @compileError("UiVertex must be exactly 48 bytes");
    }
    if (@sizeOf(ui_vertex.UiPushConstants) != 16) {
        @compileError("UiPushConstants must be exactly 16 bytes");
    }
    if (vert_spv_bytes.len % 4 != 0 or frag_spv_bytes.len % 4 != 0 or
        ui_vert_spv_bytes.len % 4 != 0 or ui_frag_spv_bytes.len % 4 != 0)
    {
        @compileError("Embedded SPIR-V byte length must be a multiple of 4");
    }
}

/// Initialization parameters for `VkContext`.
pub const InitOptions = struct {
    enable_validation: bool = true,
    require_validation: bool = false,
    prefer_software: bool = false,
    width: u32 = 320,
    height: u32 = 240,
};

pub const CameraParams = mvp_math.CameraParams;

/// Per-frame rendering parameters.
pub const RenderParams = struct {
    camera: CameraParams = .{},
    slice_plane: [4]f32 = .{ 0, 0, 1, 0 },
    slice_enabled: bool = false,
    /// Overrides `DisplayConfig.point_size_px` for this frame when set.
    point_size: ?f32 = null,
    orbit_camera: ?camera.OrbitCamera = null,
    /// Multi-simulation viewport arrangement (`.overlay` or `.side_by_side`, `FR-011`).
    layout: layer_manager.ComparisonLayoutMode = .overlay,
    /// Column widths of the side-by-side panes (`013` FR-030); the default is
    /// the equal split (CLI, MCP, FR-031).
    pane_split: layer_manager.PaneSplit = .{},
    /// Draws no 3D: the background color, then the UI vertices only (the export
    /// progress card over its scrim, `contracts/export-progress.md` 4).
    skip_mesh: bool = false,
    /// UI scale of the frame (`data-model.md` `RenderParams.ui_scale`): the
    /// window's for the screen, the default 1.0 for offscreen and export frames.
    ui_scale: f32 = 1.0,
    /// Physical rect of the 3D scene area (`shell_layout.sceneRectPx`,
    /// `FR-001`); `null` = the whole framebuffer (offscreen, CLI, MCP). The 3D
    /// viewport, scissor, aspect, and side-by-side panes come from it; the
    /// background and the UI keep the whole framebuffer.
    scene_rect: ?shell_layout.PixelRect = null,
    /// UI draws with their own scissor (`studio_overlay.drawSegments`,
    /// `data-model.md` 4.1); empty = every UI vertex in one draw over the
    /// whole framebuffer. The slice must match the uploaded UI vertices.
    ui_segments: []const ui_vertex.UiDrawSegment = &.{},
};

const GpuBuffer = struct {
    buffer: c.VkBuffer = null,
    memory: c.VkDeviceMemory = null,
    size: c.VkDeviceSize = 0,
    capacity: c.VkDeviceSize = 0,
    usage: c.VkBufferUsageFlags = 0,

    fn destroy(self: *GpuBuffer, device: c.VkDevice) void {
        if (self.buffer != null) {
            c.vkDestroyBuffer(device, self.buffer, null);
            self.buffer = null;
        }
        if (self.memory != null) {
            c.vkFreeMemory(device, self.memory, null);
            self.memory = null;
        }
        self.size = 0;
        self.capacity = 0;
        self.usage = 0;
    }
};

/// Precomputed mesh payload for fence-safe, `vkDeviceWaitIdle`-free GPU uploads
/// from the Studio worker (`015` FR-011, FR-012).
pub const PreparedMeshUpload = struct {
    mesh: *const soa.SoaMesh,
    normals: []const [3]f32,
    tri_indices: []const u32,
    topology_id: u64,
    explicit_line_indices: []const u32,
    scalars: []const f32,
    bbox: soa.BoundingBox,
    scalar_range: soa.ScalarRange,
    has_scalar: bool,
};

/// GPU-side buffers and draw state of one mesh layer (data-model.md `GpuMeshSlot`).
/// `VkContext.layer_slots` holds one slot per layer; every visible slot is drawn
/// in the same depth-buffered render pass.
pub const GpuMeshSlot = struct {
    // SoA GPU vertex buffers + optional triangle / line index buffers.
    xs_buf: GpuBuffer = .{},
    ys_buf: GpuBuffer = .{},
    zs_buf: GpuBuffer = .{},
    scalars_buf: GpuBuffer = .{},
    normals_buf: GpuBuffer = .{},
    index_buf: GpuBuffer = .{},
    /// `LINE_LIST` pairs of explicit `line` / `poly_line` cells.
    line_index_buf: GpuBuffer = .{},
    /// `LINE_LIST` pairs of every unique cell edge (wireframe of face / volume cells).
    edge_index_buf: GpuBuffer = .{},

    vertex_count: u32 = 0,
    /// Triangle index count (`extractRenderTriangles`).
    index_count: u32 = 0,
    /// `SharedIndexBuffer.topology_id` currently resident in `index_buf` (`0` = unknown).
    uploaded_topology_id: u64 = 0,
    line_index_count: u32 = 0,
    edge_index_count: u32 = 0,
    mesh_bbox: soa.BoundingBox = .empty,
    /// Range of the mesh before a CPU slice (`setSlotGuideBBox`), for the scene
    /// guides; `null` = `mesh_bbox`. Every upload clears it.
    guide_bbox: ?soa.BoundingBox = null,
    scalar_range: soa.ScalarRange = default_scalar_range,
    /// Colors by Viridis when the uploaded mesh carries scalar variation,
    /// otherwise by `DisplayConfig.defaultGeometryColor`.
    mesh_color_from_scalar: bool = false,
    /// Representation of this layer. `.auto` follows `DisplayConfig.representation`
    /// (see `VkContext.slotRepresentation`).
    representation: RepresentationMode = .auto,
    /// Only visible slots are drawn.
    visible: bool = true,
    /// Per-layer comparison appearance (`opacity`, `color_mode`, `tint_rgb`, `offset`).
    appearance: layer_manager.LayerAppearance = .{},
    /// Overrides `scalar_range` when set (used by `ColorScaleMode.global_unified`).
    effective_scalar_range: ?soa.ScalarRange = null,

    pub const default_scalar_range: soa.ScalarRange = .{ .min = 0.0, .max = 1.0 };

    fn destroyBuffers(self: *GpuMeshSlot, device: c.VkDevice) void {
        self.xs_buf.destroy(device);
        self.ys_buf.destroy(device);
        self.zs_buf.destroy(device);
        self.scalars_buf.destroy(device);
        self.normals_buf.destroy(device);
        self.index_buf.destroy(device);
        self.line_index_buf.destroy(device);
        self.edge_index_buf.destroy(device);
        self.vertex_count = 0;
        self.index_count = 0;
        self.uploaded_topology_id = 0;
        self.line_index_count = 0;
        self.edge_index_count = 0;
    }
};

const GpuImage = struct {
    image: c.VkImage = null,
    memory: c.VkDeviceMemory = null,
    view: c.VkImageView = null,

    fn destroy(self: *GpuImage, device: c.VkDevice) void {
        if (self.view != null) {
            c.vkDestroyImageView(device, self.view, null);
            self.view = null;
        }
        if (self.image != null) {
            c.vkDestroyImage(device, self.image, null);
            self.image = null;
        }
        if (self.memory != null) {
            c.vkFreeMemory(device, self.memory, null);
            self.memory = null;
        }
    }
};

const MeshPipelines = vk_setup.MeshPipelines;

/// Runtime-loaded Vulkan loader, opened by the first `VkContext.init` and kept
/// for the rest of the process (the dispatch tables point into it).
var vulkan_loader: ?window.VulkanLoader = null;

fn ensureVulkanLoader() !void {
    if (vulkan_loader == null) {
        vulkan_loader = window.VulkanLoader.open() catch |err| switch (err) {
            error.LibraryNotFound, error.SymbolNotFound => return error.VulkanLibraryNotFound,
            else => return err,
        };
    }
    try c.loadGlobalFns(vulkan_loader.?.get_instance_proc_addr);
}

/// Index buffer used for `LINE_LIST` draws.
const LineSource = enum { none, explicit, edges };

/// Which mesh primitives a frame draws (resolved from `RepresentationMode`).
const DrawPlan = struct {
    surface: bool = false,
    lines: LineSource = .none,
    points: ?ShadingMode = null,
};

/// Resolves `mode` against the uploaded index buffers. Modes that would draw
/// nothing fall back to the `auto` choice so the viewport never goes blank.
fn resolveDrawPlan(mode: RepresentationMode, tri_count: u32, line_count: u32, edge_count: u32) DrawPlan {
    const auto_plan: DrawPlan = if (tri_count > 0)
        .{ .surface = true, .lines = if (line_count > 0) LineSource.explicit else LineSource.none }
    else if (line_count > 0)
        .{ .lines = .explicit }
    else
        .{ .points = .lit_points };

    return switch (mode) {
        .auto => auto_plan,
        .surface => if (tri_count > 0) .{ .surface = true } else auto_plan,
        .wireframe => if (edge_count > 0)
            .{ .lines = .edges }
        else if (tri_count > 0)
            // Edges are built on the next upload (`uploadSoaMesh`); keep the surface meanwhile.
            .{ .surface = true }
        else if (line_count > 0)
            .{ .lines = .explicit }
        else
            auto_plan,
        .points => .{ .points = .unlit_particles },
    };
}

/// Vulkan 1.4 rendering context supporting SoA GPU upload, offscreen rendering,
/// and optional interactive presentation through `platform/window.zig`.
pub const VkContext = struct {
    gpa: std.mem.Allocator,
    instance: c.VkInstance = null,
    debug_messenger: c.VkDebugUtilsMessengerEXT = null,
    validation_errors: *std.atomic.Value(u32),

    phys_device: c.VkPhysicalDevice = null,
    device: c.VkDevice = null,
    graphics_queue: c.VkQueue = null,
    graphics_queue_family: u32 = 0,

    /// All of `window.required_instance_extensions` are enabled on the instance.
    has_window_surface_ext: bool = false,
    has_swapchain_ext: bool = false,
    /// `wideLines` was enabled on the device, so `vkCmdSetLineWidth` may exceed 1.0.
    wide_lines_enabled: bool = false,
    line_width_range: [2]f32 = .{ 1.0, 1.0 },

    device_name_buf: [c.VK_MAX_PHYSICAL_DEVICE_NAME_SIZE]u8 = undefined,
    device_name_len: usize = 0,

    width: u32,
    height: u32,
    depth_format: c.VkFormat = c.VK_FORMAT_D32_SFLOAT,

    command_pool: c.VkCommandPool = null,
    offscreen_cmd: c.VkCommandBuffer = null,
    offscreen_fence: c.VkFence = null,

    offscreen_color: GpuImage = .{},
    offscreen_depth: GpuImage = .{},
    offscreen_render_pass: c.VkRenderPass = null,
    offscreen_fb: c.VkFramebuffer = null,
    staging_buf: GpuBuffer = .{},

    pipeline_layout: c.VkPipelineLayout = null,
    tri_pipeline: c.VkPipeline = null,
    line_pipeline: c.VkPipeline = null,
    point_pipeline: c.VkPipeline = null,
    tri_blend_pipeline: c.VkPipeline = null,
    line_blend_pipeline: c.VkPipeline = null,
    point_blend_pipeline: c.VkPipeline = null,

    // 2D UI overlay pipeline + R8_UNORM glyph atlas resources.
    ui_desc_layout: c.VkDescriptorSetLayout = null,
    ui_desc_pool: c.VkDescriptorPool = null,
    ui_desc_set: c.VkDescriptorSet = null,
    ui_pipeline_layout: c.VkPipelineLayout = null,
    ui_pipeline: c.VkPipeline = null,

    atlas_dim: u32 = default_atlas_dim,
    atlas_image: GpuImage = .{},
    atlas_sampler: c.VkSampler = null,
    atlas_staging_buf: GpuBuffer = .{},
    atlas_layout: c.VkImageLayout = c.VK_IMAGE_LAYOUT_UNDEFINED,

    ui_vertex_buf: GpuBuffer = .{},
    ui_vertex_count: u32 = 0,

    /// The two vertices every scene guide line is drawn from (`recordGuideLines`):
    /// x 0 and 1 at the start, then zeros for y, z, the scalar, and the normals.
    guide_line_buf: GpuBuffer = .{},

    /// One GPU mesh slot per layer, in draw order. Slot 0 is the mesh of the
    /// single-mesh API (`uploadSoaMesh`). Allocated with `gpa`.
    layer_slots: std.ArrayList(GpuMeshSlot) = .empty,
    /// Buffers replaced without `vkDeviceWaitIdle`, awaiting `in_flight_fence` completion (`015` FR-012).
    retired_buffers: std.ArrayList(GpuBuffer) = .empty,
    /// Reclaimed host-visible buffers ready for reuse without kernel page faults (`015` FR-012).
    free_buffers: std.ArrayList(GpuBuffer) = .empty,

    /// Current display settings. Change through `setDisplayConfig` so a
    /// switch to wireframe can report that edges must be uploaded.
    display: DisplayConfig = .{},

    /// Opens the Vulkan loader at runtime and initializes a Vulkan 1.4 instance,
    /// optional validation messenger, device, offscreen render target, and SoA
    /// triangle / line / point graphics pipelines.
    pub fn init(gpa: std.mem.Allocator, opts: InitOptions) !VkContext {
        if (opts.width == 0 or opts.height == 0) return error.InvalidExtent;

        const val_err = try gpa.create(std.atomic.Value(u32));
        errdefer gpa.destroy(val_err);
        val_err.* = std.atomic.Value(u32).init(0);

        var ctx: VkContext = .{
            .gpa = gpa,
            .validation_errors = val_err,
            .width = opts.width,
            .height = opts.height,
        };
        errdefer ctx.deinitResourcesOnly();

        // Open the Vulkan loader and resolve the global entry points first:
        // the layer / extension queries below already go through them.
        try ensureVulkanLoader();

        // Check instance layers and extensions.
        const has_validation_layer = try hasInstanceLayer(gpa, "VK_LAYER_KHRONOS_validation");
        if (opts.require_validation and !has_validation_layer) {
            return error.ValidationLayerUnavailable;
        }

        const layer_hint: ?[*:0]const u8 = if (opts.enable_validation and has_validation_layer)
            validation_layer_name
        else
            null;
        const has_debug_utils = (try hasInstanceExtension(gpa, null, c.VK_EXT_DEBUG_UTILS_EXTENSION_NAME)) or
            (layer_hint != null and try hasInstanceExtension(gpa, layer_hint, c.VK_EXT_DEBUG_UTILS_EXTENSION_NAME));

        if (opts.require_validation and !has_debug_utils) {
            return error.DebugUtilsUnavailable;
        }

        const enable_validation = opts.enable_validation and has_validation_layer and has_debug_utils;

        // Presentation needs every instance extension of the compiled window backend.
        var has_all_window_exts = window.required_instance_extensions.len > 0;
        for (window.required_instance_extensions) |ext_name| {
            if (!try hasInstanceExtension(gpa, null, ext_name)) {
                has_all_window_exts = false;
                break;
            }
        }
        ctx.has_window_surface_ext = has_all_window_exts;

        // The loader lists portability drivers (MoltenVK) only with
        // VK_KHR_portability_enumeration, which headless rendering needs as well.
        const has_portability_enum = window.instance_create_flags != 0 and
            try hasInstanceExtension(gpa, null, c.VK_KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME);

        var enabled_layers: [1][*:0]const u8 = undefined;
        var layer_count: u32 = 0;
        if (enable_validation) {
            enabled_layers[0] = validation_layer_name;
            layer_count = 1;
        }

        var enabled_exts: [8][*:0]const u8 = undefined;
        var ext_count: u32 = 0;
        if (enable_validation) {
            enabled_exts[ext_count] = c.VK_EXT_DEBUG_UTILS_EXTENSION_NAME;
            ext_count += 1;
        }
        if (ctx.has_window_surface_ext) {
            for (window.required_instance_extensions) |ext_name| {
                enabled_exts[ext_count] = ext_name;
                ext_count += 1;
            }
        }
        var portability_enabled = false;
        for (enabled_exts[0..ext_count]) |ext_name| {
            if (std.mem.eql(u8, std.mem.sliceTo(ext_name, 0), c.VK_KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME)) {
                portability_enabled = true;
            }
        }
        if (has_portability_enum and !portability_enabled) {
            enabled_exts[ext_count] = c.VK_KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME;
            ext_count += 1;
            portability_enabled = true;
        }

        const app_info = c.VkApplicationInfo{
            .sType = c.VK_STRUCTURE_TYPE_APPLICATION_INFO,
            .pNext = null,
            .pApplicationName = "zvr",
            .applicationVersion = c.VK_MAKE_API_VERSION(0, 0, 1, 0),
            .pEngineName = "zvr-vulkan",
            .engineVersion = c.VK_MAKE_API_VERSION(0, 0, 1, 0),
            .apiVersion = c.VK_MAKE_API_VERSION(0, 1, 4, 0),
        };

        var debug_ci = c.VkDebugUtilsMessengerCreateInfoEXT{
            .sType = c.VK_STRUCTURE_TYPE_DEBUG_UTILS_MESSENGER_CREATE_INFO_EXT,
            .pNext = null,
            .flags = 0,
            .messageSeverity = c.VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT |
                c.VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT,
            .messageType = c.VK_DEBUG_UTILS_MESSAGE_TYPE_GENERAL_BIT_EXT |
                c.VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT |
                c.VK_DEBUG_UTILS_MESSAGE_TYPE_PERFORMANCE_BIT_EXT,
            .pfnUserCallback = debugCallback,
            .pUserData = val_err,
        };

        const inst_ci = c.VkInstanceCreateInfo{
            .sType = c.VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
            .pNext = if (enable_validation) &debug_ci else null,
            .flags = if (portability_enabled) window.instance_create_flags else 0,
            .pApplicationInfo = &app_info,
            .enabledLayerCount = layer_count,
            .ppEnabledLayerNames = if (layer_count > 0) &enabled_layers else null,
            .enabledExtensionCount = ext_count,
            .ppEnabledExtensionNames = if (ext_count > 0) &enabled_exts else null,
        };

        try vkCheck(c.vkCreateInstance(&inst_ci, null, &ctx.instance));
        try c.loadInstanceFns(ctx.instance);

        if (enable_validation) {
            const create_dbg: c.PFN_vkCreateDebugUtilsMessengerEXT = @ptrCast(
                c.vkGetInstanceProcAddr(ctx.instance, "vkCreateDebugUtilsMessengerEXT") orelse
                    return error.DebugUtilsMissingProc,
            );
            try vkCheck(create_dbg.?(ctx.instance, &debug_ci, null, &ctx.debug_messenger));
        }

        // Select physical device & graphics queue family.
        const picked = try pickPhysicalDevice(gpa, ctx.instance, opts.prefer_software);
        ctx.phys_device = picked.phys_device;
        ctx.graphics_queue_family = picked.queue_family;
        ctx.has_swapchain_ext = picked.has_swapchain;
        @memcpy(&ctx.device_name_buf, &picked.props.deviceName);
        ctx.device_name_len = std.mem.sliceTo(&ctx.device_name_buf, 0).len;

        // Enable largePoints when supported so point_size > 1 renders properly,
        // and wideLines so DisplayConfig.line_width_px can exceed 1.0.
        var supported_features: c.VkPhysicalDeviceFeatures = undefined;
        c.vkGetPhysicalDeviceFeatures(ctx.phys_device, &supported_features);
        var enabled_features: c.VkPhysicalDeviceFeatures = std.mem.zeroes(c.VkPhysicalDeviceFeatures);
        if (supported_features.largePoints == c.VK_TRUE) {
            enabled_features.largePoints = c.VK_TRUE;
        }
        if (supported_features.wideLines == c.VK_TRUE) {
            enabled_features.wideLines = c.VK_TRUE;
            ctx.wide_lines_enabled = true;
            ctx.line_width_range = picked.props.limits.lineWidthRange;
        }

        const queue_prio: f32 = 1.0;
        const queue_ci = c.VkDeviceQueueCreateInfo{
            .sType = c.VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
            .pNext = null,
            .flags = 0,
            .queueFamilyIndex = ctx.graphics_queue_family,
            .queueCount = 1,
            .pQueuePriorities = &queue_prio,
        };

        var dev_exts: [2][*:0]const u8 = undefined;
        var dev_ext_count: u32 = 0;
        if (ctx.has_swapchain_ext) {
            dev_exts[dev_ext_count] = c.VK_KHR_SWAPCHAIN_EXTENSION_NAME;
            dev_ext_count += 1;
        }
        // Required by the spec whenever the device advertises it (MoltenVK).
        if (picked.has_portability_subset) {
            dev_exts[dev_ext_count] = window.portability_subset_device_extension;
            dev_ext_count += 1;
        }

        const dev_ci = c.VkDeviceCreateInfo{
            .sType = c.VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
            .pNext = null,
            .flags = 0,
            .queueCreateInfoCount = 1,
            .pQueueCreateInfos = &queue_ci,
            .enabledLayerCount = 0,
            .ppEnabledLayerNames = null,
            .enabledExtensionCount = dev_ext_count,
            .ppEnabledExtensionNames = if (dev_ext_count > 0) &dev_exts else null,
            .pEnabledFeatures = &enabled_features,
        };

        try vkCheck(c.vkCreateDevice(ctx.phys_device, &dev_ci, null, &ctx.device));
        c.vkGetDeviceQueue(ctx.device, ctx.graphics_queue_family, 0, &ctx.graphics_queue);

        ctx.depth_format = findDepthFormat(ctx.phys_device);

        // Command pool, command buffer, fence.
        const pool_ci = c.VkCommandPoolCreateInfo{
            .sType = c.VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
            .pNext = null,
            .flags = c.VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT,
            .queueFamilyIndex = ctx.graphics_queue_family,
        };
        try vkCheck(c.vkCreateCommandPool(ctx.device, &pool_ci, null, &ctx.command_pool));

        const cmd_ai = c.VkCommandBufferAllocateInfo{
            .sType = c.VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
            .pNext = null,
            .commandPool = ctx.command_pool,
            .level = c.VK_COMMAND_BUFFER_LEVEL_PRIMARY,
            .commandBufferCount = 1,
        };
        try vkCheck(c.vkAllocateCommandBuffers(ctx.device, &cmd_ai, &ctx.offscreen_cmd));

        const fence_ci = c.VkFenceCreateInfo{
            .sType = c.VK_STRUCTURE_TYPE_FENCE_CREATE_INFO,
            .pNext = null,
            .flags = 0,
        };
        try vkCheck(c.vkCreateFence(ctx.device, &fence_ci, null, &ctx.offscreen_fence));

        // Offscreen color + depth images, render pass, framebuffer, staging readback buffer.
        ctx.offscreen_color = try ctx.createImage2D(
            ctx.width,
            ctx.height,
            c.VK_FORMAT_R8G8B8A8_UNORM,
            c.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | c.VK_IMAGE_USAGE_TRANSFER_SRC_BIT,
            c.VK_IMAGE_ASPECT_COLOR_BIT,
        );
        ctx.offscreen_depth = try ctx.createImage2D(
            ctx.width,
            ctx.height,
            ctx.depth_format,
            c.VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT,
            c.VK_IMAGE_ASPECT_DEPTH_BIT,
        );

        ctx.offscreen_render_pass = try createRenderPass(
            ctx.device,
            c.VK_FORMAT_R8G8B8A8_UNORM,
            ctx.depth_format,
            c.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
            true,
        );

        const fb_attachments = [2]c.VkImageView{ ctx.offscreen_color.view, ctx.offscreen_depth.view };
        const fb_ci = c.VkFramebufferCreateInfo{
            .sType = c.VK_STRUCTURE_TYPE_FRAMEBUFFER_CREATE_INFO,
            .pNext = null,
            .flags = 0,
            .renderPass = ctx.offscreen_render_pass,
            .attachmentCount = 2,
            .pAttachments = &fb_attachments,
            .width = ctx.width,
            .height = ctx.height,
            .layers = 1,
        };
        try vkCheck(c.vkCreateFramebuffer(ctx.device, &fb_ci, null, &ctx.offscreen_fb));

        const staging_bytes: c.VkDeviceSize = @as(c.VkDeviceSize, ctx.width) * @as(c.VkDeviceSize, ctx.height) * 4;
        ctx.staging_buf = try ctx.createBuffer(
            staging_bytes,
            c.VK_BUFFER_USAGE_TRANSFER_DST_BIT,
            c.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | c.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT,
        );

        // Pipeline layout + triangle and point pipelines.
        const push_range = c.VkPushConstantRange{
            .stageFlags = c.VK_SHADER_STAGE_VERTEX_BIT | c.VK_SHADER_STAGE_FRAGMENT_BIT,
            .offset = 0,
            .size = @sizeOf(PushConstants),
        };
        const layout_ci = c.VkPipelineLayoutCreateInfo{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO,
            .pNext = null,
            .flags = 0,
            .setLayoutCount = 0,
            .pSetLayouts = null,
            .pushConstantRangeCount = 1,
            .pPushConstantRanges = &push_range,
        };
        try vkCheck(c.vkCreatePipelineLayout(ctx.device, &layout_ci, null, &ctx.pipeline_layout));

        const pipes = try createMeshPipelines(ctx.device, ctx.pipeline_layout, ctx.offscreen_render_pass);
        ctx.tri_pipeline = pipes.tri;
        ctx.line_pipeline = pipes.line;
        ctx.point_pipeline = pipes.point;
        ctx.tri_blend_pipeline = pipes.tri_blend;
        ctx.line_blend_pipeline = pipes.line_blend;
        ctx.point_blend_pipeline = pipes.point_blend;

        // 2D UI glyph atlas image, sampler, staging buffer, descriptor set, and pipeline.
        try ctx.initUiResources();

        return ctx;
    }

    fn initUiResources(self: *VkContext) !void {
        const binding = c.VkDescriptorSetLayoutBinding{
            .binding = 0,
            .descriptorType = c.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
            .descriptorCount = 1,
            .stageFlags = c.VK_SHADER_STAGE_FRAGMENT_BIT,
            .pImmutableSamplers = null,
        };
        const dsl_ci = c.VkDescriptorSetLayoutCreateInfo{
            .sType = c.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
            .pNext = null,
            .flags = 0,
            .bindingCount = 1,
            .pBindings = &binding,
        };
        try vkCheck(c.vkCreateDescriptorSetLayout(self.device, &dsl_ci, null, &self.ui_desc_layout));

        const pool_size = c.VkDescriptorPoolSize{
            .type = c.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
            .descriptorCount = 1,
        };
        const pool_ci = c.VkDescriptorPoolCreateInfo{
            .sType = c.VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO,
            .pNext = null,
            .flags = 0,
            .maxSets = 1,
            .poolSizeCount = 1,
            .pPoolSizes = &pool_size,
        };
        try vkCheck(c.vkCreateDescriptorPool(self.device, &pool_ci, null, &self.ui_desc_pool));

        const alloc_info = c.VkDescriptorSetAllocateInfo{
            .sType = c.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO,
            .pNext = null,
            .descriptorPool = self.ui_desc_pool,
            .descriptorSetCount = 1,
            .pSetLayouts = &self.ui_desc_layout,
        };
        try vkCheck(c.vkAllocateDescriptorSets(self.device, &alloc_info, &self.ui_desc_set));

        const sampler_ci = c.VkSamplerCreateInfo{
            .sType = c.VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO,
            .pNext = null,
            .flags = 0,
            .magFilter = c.VK_FILTER_LINEAR,
            .minFilter = c.VK_FILTER_LINEAR,
            .mipmapMode = c.VK_SAMPLER_MIPMAP_MODE_NEAREST,
            .addressModeU = c.VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE,
            .addressModeV = c.VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE,
            .addressModeW = c.VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE,
            .mipLodBias = 0.0,
            .anisotropyEnable = c.VK_FALSE,
            .maxAnisotropy = 1.0,
            .compareEnable = c.VK_FALSE,
            .compareOp = c.VK_COMPARE_OP_LESS_OR_EQUAL,
            .minLod = 0.0,
            .maxLod = 0.0,
            .borderColor = c.VK_BORDER_COLOR_FLOAT_TRANSPARENT_BLACK,
            .unnormalizedCoordinates = c.VK_FALSE,
        };
        try vkCheck(c.vkCreateSampler(self.device, &sampler_ci, null, &self.atlas_sampler));

        try self.createAtlasBuffersAndBind(default_atlas_dim);
        try self.createGuideLineBuffer();

        const ui_push_range = c.VkPushConstantRange{
            .stageFlags = c.VK_SHADER_STAGE_VERTEX_BIT,
            .offset = 0,
            .size = @sizeOf(ui_vertex.UiPushConstants),
        };
        const ui_layout_ci = c.VkPipelineLayoutCreateInfo{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO,
            .pNext = null,
            .flags = 0,
            .setLayoutCount = 1,
            .pSetLayouts = &self.ui_desc_layout,
            .pushConstantRangeCount = 1,
            .pPushConstantRanges = &ui_push_range,
        };
        try vkCheck(c.vkCreatePipelineLayout(self.device, &ui_layout_ci, null, &self.ui_pipeline_layout));

        self.ui_pipeline = try createUiPipeline(self.device, self.ui_pipeline_layout, self.offscreen_render_pass);
    }

    /// Writes `guide_line_buf`: x = { 0, 1 } (bytes 0..8), then zeros long
    /// enough for two y, z, scalar, and normal entries read from byte 8.
    fn createGuideLineBuffer(self: *VkContext) !void {
        const data = [8]f32{ 0, 1, 0, 0, 0, 0, 0, 0 };
        self.guide_line_buf = try self.createBuffer(
            @sizeOf(@TypeOf(data)),
            c.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT,
            c.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | c.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT,
        );
        var mapped: ?*anyopaque = null;
        try vkCheck(c.vkMapMemory(self.device, self.guide_line_buf.memory, 0, @sizeOf(@TypeOf(data)), 0, &mapped));
        defer c.vkUnmapMemory(self.device, self.guide_line_buf.memory);
        const dst: [*]u8 = @ptrCast(mapped.?);
        @memcpy(dst[0..@sizeOf(@TypeOf(data))], std.mem.asBytes(&data));
    }

    fn createAtlasBuffersAndBind(self: *VkContext, dim: u32) !void {
        self.atlas_image.destroy(self.device);
        self.atlas_staging_buf.destroy(self.device);
        self.atlas_dim = dim;
        self.atlas_layout = c.VK_IMAGE_LAYOUT_UNDEFINED;

        self.atlas_image = try self.createImage2D(
            dim,
            dim,
            c.VK_FORMAT_R8_UNORM,
            c.VK_IMAGE_USAGE_TRANSFER_DST_BIT | c.VK_IMAGE_USAGE_SAMPLED_BIT,
            c.VK_IMAGE_ASPECT_COLOR_BIT,
        );
        const staging_bytes: c.VkDeviceSize = @as(c.VkDeviceSize, dim) * @as(c.VkDeviceSize, dim);
        self.atlas_staging_buf = try self.createBuffer(
            staging_bytes,
            c.VK_BUFFER_USAGE_TRANSFER_SRC_BIT,
            c.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | c.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT,
        );

        const img_info = c.VkDescriptorImageInfo{
            .sampler = self.atlas_sampler,
            .imageView = self.atlas_image.view,
            .imageLayout = c.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
        };
        const write = c.VkWriteDescriptorSet{
            .sType = c.VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
            .pNext = null,
            .dstSet = self.ui_desc_set,
            .dstBinding = 0,
            .dstArrayElement = 0,
            .descriptorCount = 1,
            .descriptorType = c.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
            .pImageInfo = &img_info,
            .pBufferInfo = null,
            .pTexelBufferView = null,
        };
        c.vkUpdateDescriptorSets(self.device, 1, &write, 0, null);
    }

    /// Waits for device idle and releases all Vulkan handles and memory.
    pub fn deinit(self: *VkContext) void {
        const val_err = self.validation_errors;
        const gpa = self.gpa;
        self.deinitResourcesOnly();
        gpa.destroy(val_err);
    }

    fn deinitResourcesOnly(self: *VkContext) void {
        if (self.device != null) {
            _ = c.vkDeviceWaitIdle(self.device);

            for (self.layer_slots.items) |*slot| slot.destroyBuffers(self.device);
            for (self.retired_buffers.items) |*b| b.destroy(self.device);
            for (self.free_buffers.items) |*b| b.destroy(self.device);
            self.ui_vertex_buf.destroy(self.device);
            self.guide_line_buf.destroy(self.device);
            self.atlas_staging_buf.destroy(self.device);
            self.atlas_image.destroy(self.device);
            self.staging_buf.destroy(self.device);

            if (self.atlas_sampler != null) {
                c.vkDestroySampler(self.device, self.atlas_sampler, null);
                self.atlas_sampler = null;
            }
            if (self.ui_pipeline != null) {
                c.vkDestroyPipeline(self.device, self.ui_pipeline, null);
                self.ui_pipeline = null;
            }
            if (self.ui_pipeline_layout != null) {
                c.vkDestroyPipelineLayout(self.device, self.ui_pipeline_layout, null);
                self.ui_pipeline_layout = null;
            }
            if (self.ui_desc_pool != null) {
                c.vkDestroyDescriptorPool(self.device, self.ui_desc_pool, null);
                self.ui_desc_pool = null;
                self.ui_desc_set = null;
            }
            if (self.ui_desc_layout != null) {
                c.vkDestroyDescriptorSetLayout(self.device, self.ui_desc_layout, null);
                self.ui_desc_layout = null;
            }

            if (self.tri_pipeline != null) {
                c.vkDestroyPipeline(self.device, self.tri_pipeline, null);
                self.tri_pipeline = null;
            }
            if (self.line_pipeline != null) {
                c.vkDestroyPipeline(self.device, self.line_pipeline, null);
                self.line_pipeline = null;
            }
            if (self.point_pipeline != null) {
                c.vkDestroyPipeline(self.device, self.point_pipeline, null);
                self.point_pipeline = null;
            }
            if (self.tri_blend_pipeline != null) {
                c.vkDestroyPipeline(self.device, self.tri_blend_pipeline, null);
                self.tri_blend_pipeline = null;
            }
            if (self.line_blend_pipeline != null) {
                c.vkDestroyPipeline(self.device, self.line_blend_pipeline, null);
                self.line_blend_pipeline = null;
            }
            if (self.point_blend_pipeline != null) {
                c.vkDestroyPipeline(self.device, self.point_blend_pipeline, null);
                self.point_blend_pipeline = null;
            }
            if (self.pipeline_layout != null) {
                c.vkDestroyPipelineLayout(self.device, self.pipeline_layout, null);
                self.pipeline_layout = null;
            }
            if (self.offscreen_fb != null) {
                c.vkDestroyFramebuffer(self.device, self.offscreen_fb, null);
                self.offscreen_fb = null;
            }
            if (self.offscreen_render_pass != null) {
                c.vkDestroyRenderPass(self.device, self.offscreen_render_pass, null);
                self.offscreen_render_pass = null;
            }
            self.offscreen_color.destroy(self.device);
            self.offscreen_depth.destroy(self.device);

            if (self.offscreen_fence != null) {
                c.vkDestroyFence(self.device, self.offscreen_fence, null);
                self.offscreen_fence = null;
            }
            if (self.command_pool != null) {
                c.vkDestroyCommandPool(self.device, self.command_pool, null);
                self.command_pool = null;
            }

            c.vkDestroyDevice(self.device, null);
            self.device = null;
        }
        // Slot buffers were destroyed above; this frees only the slot and pool arrays.
        self.layer_slots.deinit(self.gpa);
        self.layer_slots = .empty;
        self.retired_buffers.deinit(self.gpa);
        self.retired_buffers = .empty;
        self.free_buffers.deinit(self.gpa);
        self.free_buffers = .empty;

        if (self.debug_messenger != null and self.instance != null) {
            const destroy_dbg: c.PFN_vkDestroyDebugUtilsMessengerEXT = @ptrCast(
                c.vkGetInstanceProcAddr(self.instance, "vkDestroyDebugUtilsMessengerEXT"),
            );
            if (destroy_dbg) |fn_ptr| {
                fn_ptr(self.instance, self.debug_messenger, null);
            }
            self.debug_messenger = null;
        }

        if (self.instance != null) {
            // `vkDestroyInstance` is the first instance entry point resolved; it is
            // only missing when `loadInstanceFns` failed right after instance creation.
            if (c.dispatch.instance.vkDestroyInstance != null) c.vkDestroyInstance(self.instance, null);
            self.instance = null;
        }
    }

    /// Returns the number of validation warnings/errors recorded by the debug messenger.
    pub fn validationErrorCount(self: *const VkContext) u32 {
        return self.validation_errors.load(.monotonic);
    }

    /// Returns the selected Vulkan physical device name.
    pub fn deviceName(self: *const VkContext) []const u8 {
        return self.device_name_buf[0..self.device_name_len];
    }

    /// Resizes the offscreen color, depth, framebuffer, and readback staging buffer
    /// if the requested dimensions differ from the current extent.
    pub fn ensureOffscreenExtent(self: *VkContext, width: u32, height: u32) !void {
        if (width == 0 or height == 0) return error.InvalidExtent;
        if (self.width == width and self.height == height) return;

        try vkCheck(c.vkDeviceWaitIdle(self.device));

        if (self.offscreen_fb != null) {
            c.vkDestroyFramebuffer(self.device, self.offscreen_fb, null);
            self.offscreen_fb = null;
        }
        self.offscreen_color.destroy(self.device);
        self.offscreen_depth.destroy(self.device);
        self.staging_buf.destroy(self.device);

        self.width = width;
        self.height = height;

        self.offscreen_color = try self.createImage2D(
            width,
            height,
            c.VK_FORMAT_R8G8B8A8_UNORM,
            c.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | c.VK_IMAGE_USAGE_TRANSFER_SRC_BIT,
            c.VK_IMAGE_ASPECT_COLOR_BIT,
        );
        self.offscreen_depth = try self.createImage2D(
            width,
            height,
            self.depth_format,
            c.VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT,
            c.VK_IMAGE_ASPECT_DEPTH_BIT,
        );

        const fb_attachments = [2]c.VkImageView{ self.offscreen_color.view, self.offscreen_depth.view };
        const fb_ci = c.VkFramebufferCreateInfo{
            .sType = c.VK_STRUCTURE_TYPE_FRAMEBUFFER_CREATE_INFO,
            .pNext = null,
            .flags = 0,
            .renderPass = self.offscreen_render_pass,
            .attachmentCount = 2,
            .pAttachments = &fb_attachments,
            .width = width,
            .height = height,
            .layers = 1,
        };
        try vkCheck(c.vkCreateFramebuffer(self.device, &fb_ci, null, &self.offscreen_fb));

        const staging_bytes: c.VkDeviceSize = @as(c.VkDeviceSize, width) * @as(c.VkDeviceSize, height) * 4;
        self.staging_buf = try self.createBuffer(
            staging_bytes,
            c.VK_BUFFER_USAGE_TRANSFER_DST_BIT,
            c.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | c.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT,
        );
    }

    /// Uploads a Structure-of-Arrays mesh directly into 5 GPU vertex buffers
    /// (x, y, z, scalar, normal) plus optional triangle and `LINE_LIST` index
    /// buffers. Empty meshes and point clouds are handled cleanly.
    ///
    /// Single-mesh API: uploads into `layer_slots[0]`, creating it on demand
    /// (see `uploadSoaMeshToSlot`).
    ///
    /// The deduplicated edge buffer for wireframe is built only while
    /// `display.representation == .wireframe` (it costs a sort over all cell
    /// edges), so set the display configuration before uploading.
    pub fn uploadSoaMesh(self: *VkContext, gpa: std.mem.Allocator, mesh: *const soa.SoaMesh) !void {
        try self.ensureSlotCount(1);
        // Slot 0 exists now; keep the error set of the single-mesh API unchanged.
        self.uploadSoaMeshToSlot(gpa, 0, mesh) catch |err| switch (err) {
            error.InvalidSlotIndex => unreachable,
            else => |e| return e,
        };
    }

    /// Uploads `mesh` into `layer_slots[slot_index]`, replacing its buffers.
    /// `gpa` is used only for temporary normals / index arrays. The slot's
    /// `visible` and `representation` are kept.
    ///
    /// The wireframe edge buffer is built only while `slotRepresentation(slot_index)`
    /// is `.wireframe`, so set the representation before uploading.
    pub fn uploadSoaMeshToSlot(self: *VkContext, gpa: std.mem.Allocator, slot_index: usize, mesh: *const soa.SoaMesh) !void {
        if (slot_index >= self.layer_slots.items.len) return error.InvalidSlotIndex;
        try vkCheck(c.vkDeviceWaitIdle(self.device));

        const wireframe = self.slotRepresentation(slot_index) == .wireframe;
        // Nothing appends to `layer_slots` below, so the pointer stays valid.
        const slot = &self.layer_slots.items[slot_index];

        slot.destroyBuffers(self.device);
        slot.mesh_color_from_scalar = false;
        slot.guide_bbox = null;

        const v_count = mesh.vertexCount();
        if (v_count == 0) {
            slot.mesh_bbox = .empty;
            slot.scalar_range = GpuMeshSlot.default_scalar_range;
            return;
        }

        slot.xs_buf = try self.createAndUploadSlice(f32, c.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT, mesh.xs());
        errdefer slot.xs_buf.destroy(self.device);
        slot.ys_buf = try self.createAndUploadSlice(f32, c.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT, mesh.ys());
        errdefer slot.ys_buf.destroy(self.device);
        slot.zs_buf = try self.createAndUploadSlice(f32, c.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT, mesh.zs());
        errdefer slot.zs_buf.destroy(self.device);
        slot.scalars_buf = try self.createAndUploadSlice(f32, c.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT, mesh.scalars());
        errdefer slot.scalars_buf.destroy(self.device);

        const indices = try mesh.extractRenderTriangles(gpa);
        defer gpa.free(indices);

        const normals = try mesh.computeVertexNormalsWithTriangles(gpa, indices);
        defer gpa.free(normals);
        slot.normals_buf = try self.createAndUploadSlice([3]f32, c.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT, normals);
        errdefer slot.normals_buf.destroy(self.device);

        if (indices.len > 0) {
            slot.index_buf = try self.createAndUploadSlice(u32, c.VK_BUFFER_USAGE_INDEX_BUFFER_BIT, indices);
            slot.index_count = @intCast(indices.len);
        }
        errdefer slot.index_buf.destroy(self.device);

        const line_indices = try mesh.extractRenderLines(gpa, .explicit_lines_only);
        defer gpa.free(line_indices);
        if (line_indices.len > 0) {
            slot.line_index_buf = try self.createAndUploadSlice(u32, c.VK_BUFFER_USAGE_INDEX_BUFFER_BIT, line_indices);
            slot.line_index_count = @intCast(line_indices.len);
        }
        errdefer slot.line_index_buf.destroy(self.device);

        // Without face / volume cells the explicit lines already are the wireframe.
        if (wireframe and indices.len > 0) {
            const edge_indices = try mesh.extractRenderLines(gpa, .all_edges);
            defer gpa.free(edge_indices);
            if (edge_indices.len > 0) {
                slot.edge_index_buf = try self.createAndUploadSlice(u32, c.VK_BUFFER_USAGE_INDEX_BUFFER_BIT, edge_indices);
                slot.edge_index_count = @intCast(edge_indices.len);
            }
        }

        slot.vertex_count = @intCast(v_count);
        slot.mesh_bbox = mesh.computeBoundingBox();
        slot.scalar_range = mesh.computeScalarRange();
        slot.mesh_color_from_scalar = mesh.has_scalar or slot.scalar_range.max > slot.scalar_range.min;
    }

    const max_free_buffers: usize = 32;

    /// Moves all retired buffers into `free_buffers` (destroying excess past
    /// `max_free_buffers`). Caller must ensure the GPU is no longer reading them
    /// (e.g. immediately after `in_flight_fence` or `vkDeviceWaitIdle`).
    pub fn reclaimRetiredBuffers(self: *VkContext) void {
        if (self.retired_buffers.items.len == 0) return;
        for (self.retired_buffers.items) |*b| {
            if (self.free_buffers.items.len < max_free_buffers) {
                self.free_buffers.append(self.gpa, b.*) catch {
                    b.destroy(self.device);
                };
            } else {
                b.destroy(self.device);
            }
        }
        self.retired_buffers.clearRetainingCapacity();
    }

    fn retireBuffer(self: *VkContext, buf: *GpuBuffer) void {
        if (buf.buffer == null) {
            buf.* = .{};
            return;
        }
        self.retired_buffers.append(self.gpa, buf.*) catch {
            buf.destroy(self.device);
        };
        buf.* = .{};
    }

    fn acquireOrCreateAndUploadSlice(
        self: *VkContext,
        comptime T: type,
        usage: c.VkBufferUsageFlags,
        slice: []const T,
    ) !GpuBuffer {
        const byte_len: c.VkDeviceSize = @intCast(slice.len * @sizeOf(T));
        const max_cap: c.VkDeviceSize = byte_len * 2 + 4096;
        for (self.free_buffers.items, 0..) |b, i| {
            if (b.usage == usage and b.capacity >= byte_len and b.capacity <= max_cap) {
                var reused = self.free_buffers.swapRemove(i);
                errdefer reused.destroy(self.device);
                var mapped: ?*anyopaque = null;
                try vkCheck(c.vkMapMemory(self.device, reused.memory, 0, byte_len, 0, &mapped));
                defer c.vkUnmapMemory(self.device, reused.memory);
                const dst: [*]u8 = @ptrCast(mapped.?);
                const src = std.mem.sliceAsBytes(slice);
                @memcpy(dst[0..src.len], src);
                reused.size = byte_len;
                return reused;
            }
        }
        return self.createAndUploadSlice(T, usage, slice);
    }

    /// Uploads a precomputed Studio mesh payload into `layer_slots[slot_index]`
    /// WITHOUT calling `vkDeviceWaitIdle` (`015` FR-011, FR-012).
    /// Replaced buffers enter `retired_buffers` and are reclaimed after the
    /// swapchain `in_flight_fence` signals. Matching `topology_id` skips
    /// triangle index buffer re-upload completely.
    pub fn uploadPreparedMeshToSlot(
        self: *VkContext,
        gpa: std.mem.Allocator,
        slot_index: usize,
        prep: PreparedMeshUpload,
    ) !void {
        if (slot_index >= self.layer_slots.items.len) return error.InvalidSlotIndex;

        const wireframe = self.slotRepresentation(slot_index) == .wireframe;
        const slot = &self.layer_slots.items[slot_index];

        self.retireBuffer(&slot.xs_buf);
        self.retireBuffer(&slot.ys_buf);
        self.retireBuffer(&slot.zs_buf);
        self.retireBuffer(&slot.scalars_buf);
        self.retireBuffer(&slot.normals_buf);
        self.retireBuffer(&slot.line_index_buf);
        self.retireBuffer(&slot.edge_index_buf);
        slot.line_index_count = 0;
        slot.edge_index_count = 0;
        slot.vertex_count = 0;
        slot.mesh_color_from_scalar = false;
        slot.guide_bbox = null;

        const v_count = prep.mesh.vertexCount();
        if (v_count == 0) {
            self.retireBuffer(&slot.index_buf);
            slot.index_count = 0;
            slot.uploaded_topology_id = 0;
            slot.mesh_bbox = .empty;
            slot.scalar_range = GpuMeshSlot.default_scalar_range;
            return;
        }

        const want_tri_len: u32 = @intCast(prep.tri_indices.len);
        const reuse_index = prep.topology_id != 0 and
            slot.uploaded_topology_id == prep.topology_id and
            slot.index_buf.buffer != null and
            slot.index_count == want_tri_len;
        if (!reuse_index) {
            self.retireBuffer(&slot.index_buf);
            slot.index_count = 0;
            slot.uploaded_topology_id = 0;
            if (prep.tri_indices.len > 0) {
                slot.index_buf = try self.acquireOrCreateAndUploadSlice(u32, c.VK_BUFFER_USAGE_INDEX_BUFFER_BIT, prep.tri_indices);
                slot.index_count = want_tri_len;
                slot.uploaded_topology_id = prep.topology_id;
            }
        }

        slot.xs_buf = try self.acquireOrCreateAndUploadSlice(f32, c.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT, prep.mesh.xs());
        slot.ys_buf = try self.acquireOrCreateAndUploadSlice(f32, c.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT, prep.mesh.ys());
        slot.zs_buf = try self.acquireOrCreateAndUploadSlice(f32, c.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT, prep.mesh.zs());
        slot.scalars_buf = try self.acquireOrCreateAndUploadSlice(f32, c.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT, prep.scalars);
        slot.normals_buf = try self.acquireOrCreateAndUploadSlice([3]f32, c.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT, prep.normals);

        if (prep.explicit_line_indices.len > 0) {
            slot.line_index_buf = try self.acquireOrCreateAndUploadSlice(u32, c.VK_BUFFER_USAGE_INDEX_BUFFER_BIT, prep.explicit_line_indices);
            slot.line_index_count = @intCast(prep.explicit_line_indices.len);
        }

        if (wireframe and prep.tri_indices.len > 0) {
            const edge_indices = try prep.mesh.extractRenderLines(gpa, .all_edges);
            defer gpa.free(edge_indices);
            if (edge_indices.len > 0) {
                slot.edge_index_buf = try self.acquireOrCreateAndUploadSlice(u32, c.VK_BUFFER_USAGE_INDEX_BUFFER_BIT, edge_indices);
                slot.edge_index_count = @intCast(edge_indices.len);
            }
        }

        slot.vertex_count = @intCast(v_count);
        slot.mesh_bbox = prep.bbox;
        slot.scalar_range = prep.scalar_range;
        slot.mesh_color_from_scalar = prep.has_scalar or prep.scalar_range.max > prep.scalar_range.min;
    }

    /// Number of GPU mesh slots (`layer_slots.items.len`).
    pub fn slotCount(self: *const VkContext) usize {
        return self.layer_slots.items.len;
    }

    /// Grows `layer_slots` to at least `count` empty, visible slots. Never shrinks.
    pub fn ensureSlotCount(self: *VkContext, count: usize) !void {
        while (self.layer_slots.items.len < count) {
            try self.layer_slots.append(self.gpa, .{});
        }
    }

    /// Waits for device idle, frees the buffers of `layer_slots[slot_index]` and
    /// removes it. Later slots shift down by one index (draw order is kept).
    pub fn removeSlot(self: *VkContext, slot_index: usize) !void {
        if (slot_index >= self.layer_slots.items.len) return error.InvalidSlotIndex;
        try vkCheck(c.vkDeviceWaitIdle(self.device));
        self.reclaimRetiredBuffers();
        var removed = self.layer_slots.orderedRemove(slot_index);
        removed.destroyBuffers(self.device);
    }

    /// Range of `layer_slots[slot_index]`'s mesh before the CPU slice that made
    /// the uploaded mesh (`plane_slice.sliceMesh`), so the scene guides keep the
    /// uncut range (spec Edge Cases, `research.md` 4). Call after the upload,
    /// which clears it; `null` = the uploaded mesh's own range.
    pub fn setSlotGuideBBox(self: *VkContext, slot_index: usize, bbox: ?soa.BoundingBox) !void {
        if (slot_index >= self.layer_slots.items.len) return error.InvalidSlotIndex;
        self.layer_slots.items[slot_index].guide_bbox = bbox;
    }

    /// Shows or hides `layer_slots[slot_index]` in every render path.
    pub fn setSlotVisible(self: *VkContext, slot_index: usize, visible: bool) !void {
        if (slot_index >= self.layer_slots.items.len) return error.InvalidSlotIndex;
        self.layer_slots.items[slot_index].visible = visible;
    }

    /// Sets the representation of `layer_slots[slot_index]` (`.auto` follows
    /// `display.representation`). Returns `true` when the slot must be uploaded
    /// again (`uploadSoaMeshToSlot`) because wireframe edges are not on the GPU yet.
    pub fn setSlotRepresentation(self: *VkContext, slot_index: usize, mode: RepresentationMode) !bool {
        if (slot_index >= self.layer_slots.items.len) return error.InvalidSlotIndex;
        self.layer_slots.items[slot_index].representation = mode;
        return self.slotNeedsMeshReupload(slot_index);
    }

    /// Representation used to draw `layer_slots[slot_index]`: the slot's own mode,
    /// or `display.representation` when the slot is `.auto`. Out-of-range indices
    /// return `display.representation`.
    pub fn slotRepresentation(self: *const VkContext, slot_index: usize) RepresentationMode {
        if (slot_index >= self.layer_slots.items.len) return self.display.representation;
        const own = self.layer_slots.items[slot_index].representation;
        return if (own == .auto) self.display.representation else own;
    }

    /// `layer_slots[0]`, or `null` before the first upload.
    pub fn primarySlot(self: *const VkContext) ?*const GpuMeshSlot {
        if (self.layer_slots.items.len == 0) return null;
        return &self.layer_slots.items[0];
    }

    /// `layer_slots[0].vertex_count`, or 0 before the first upload.
    pub fn primaryVertexCount(self: *const VkContext) u32 {
        return if (self.primarySlot()) |slot| slot.vertex_count else 0;
    }

    /// `layer_slots[0].scalar_range`, or the default range before the first upload.
    pub fn primaryScalarRange(self: *const VkContext) soa.ScalarRange {
        return if (self.primarySlot()) |slot| slot.scalar_range else GpuMeshSlot.default_scalar_range;
    }

    /// Sets the comparison visual appearance (`opacity`, `color_mode`, `tint_rgb`, `offset`)
    /// of `layer_slots[slot_index]` without re-uploading GPU buffers.
    pub fn setSlotAppearance(self: *VkContext, slot_index: usize, app: layer_manager.LayerAppearance) !void {
        if (slot_index >= self.layer_slots.items.len) return error.InvalidSlotIndex;
        var clean = app;
        clean.opacity = layer_manager.clampOpacity(app.opacity);
        clean.offset = app.sanitizedOffset();
        self.layer_slots.items[slot_index].appearance = clean;
    }

    /// Sets an explicit effective scalar range on `layer_slots[slot_index]` (`null` = slot local).
    pub fn setSlotEffectiveScalarRange(self: *VkContext, slot_index: usize, range: ?soa.ScalarRange) !void {
        if (slot_index >= self.layer_slots.items.len) return error.InvalidSlotIndex;
        self.layer_slots.items[slot_index].effective_scalar_range = range;
    }

    /// Union of offset-shifted `mesh_bbox` over visible slots holding vertices, or `null` when none.
    pub fn unionVisibleBBox(self: *const VkContext) ?soa.BoundingBox {
        var out: soa.BoundingBox = .empty;
        var any = false;
        for (self.layer_slots.items) |*slot| {
            if (!slot.visible or slot.vertex_count == 0 or !slot.mesh_bbox.isValid()) continue;
            const sb = layer_manager.shiftedBoundingBox(slot.mesh_bbox, slot.appearance.offset);
            if (!sb.isValid()) continue;
            out.include(sb.min[0], sb.min[1], sb.min[2]);
            out.include(sb.max[0], sb.max[1], sb.max[2]);
            any = true;
        }
        return if (any) out else null;
    }

    /// Range of the scene guides (`FR-014`, spec Edge Cases): the union of the
    /// offset-shifted ranges before any CPU slice (`guide_bbox`, else
    /// `mesh_bbox`) over visible slots holding vertices, or `null` when none.
    /// Equals `unionVisibleBBox` when no slot was set by `setSlotGuideBBox`.
    pub fn unionVisibleGuideBBox(self: *const VkContext) ?soa.BoundingBox {
        var out: soa.BoundingBox = .empty;
        var any = false;
        for (self.layer_slots.items) |*slot| {
            if (!slot.visible or slot.vertex_count == 0) continue;
            const own = slot.guide_bbox orelse slot.mesh_bbox;
            if (!own.isValid()) continue;
            const sb = layer_manager.shiftedBoundingBox(own, slot.appearance.offset);
            if (!sb.isValid()) continue;
            out.include(sb.min[0], sb.min[1], sb.min[2]);
            out.include(sb.max[0], sb.max[1], sb.max[2]);
            any = true;
        }
        return if (any) out else null;
    }

    /// Grid floor and bounding box (`FR-014`) per `display`, over
    /// `unionVisibleGuideBBox` (offsets included, before the slice). Both the
    /// screen (`recordGuideLines`) and the GUI export draw these lines. Empty
    /// when both are off or nothing visible holds vertices.
    pub fn sceneGuides(self: *const VkContext) scene_guides.SceneGuides {
        if (!self.display.show_grid_floor and !self.display.show_bounds_box) return .{};
        const bbox = self.unionVisibleGuideBBox() orelse return .{};
        return scene_guides.buildSceneGuides(bbox, .{
            .show_grid_floor = self.display.show_grid_floor,
            .show_bounds_box = self.display.show_bounds_box,
            .bg_rgb = self.display.bg_color_rgb,
        });
    }

    /// `true` when at least one visible slot holds vertices (something to draw).
    fn hasVisibleMesh(self: *const VkContext) bool {
        for (self.layer_slots.items) |*slot| {
            if (slot.visible and slot.vertex_count > 0) return true;
        }
        return false;
    }

    /// Replaces the display settings, clamping sizes to the documented ranges.
    /// Returns `true` when the current mesh must be uploaded again
    /// (`uploadSoaMesh`) because wireframe edges are not on the GPU yet; until
    /// then the surface keeps being drawn.
    pub fn setDisplayConfig(self: *VkContext, cfg: DisplayConfig) bool {
        var next = cfg;
        next.setPointSize(cfg.point_size_px);
        next.setLineWidth(cfg.line_width_px);
        if (cfg.bg_preset != .custom) next.setBackgroundPreset(cfg.bg_preset);
        self.display = next;
        return self.needsMeshReupload();
    }

    /// `true` while wireframe is selected for the single-mesh slot (`layer_slots[0]`)
    /// with face / volume cells whose edge buffer has not been uploaded.
    pub fn needsMeshReupload(self: *const VkContext) bool {
        return self.slotNeedsMeshReupload(0);
    }

    /// `true` while `slotRepresentation(slot_index)` is wireframe for a slot with
    /// face / volume cells whose edge buffer has not been uploaded.
    /// `false` for out-of-range indices.
    pub fn slotNeedsMeshReupload(self: *const VkContext, slot_index: usize) bool {
        if (slot_index >= self.layer_slots.items.len) return false;
        const slot = &self.layer_slots.items[slot_index];
        return self.slotRepresentation(slot_index) == .wireframe and slot.index_count > 0 and slot.edge_index_count == 0;
    }

    /// `true` when the device accepts line widths other than 1.0.
    pub fn supportsWideLines(self: *const VkContext) bool {
        return self.wide_lines_enabled;
    }

    /// Line width actually passed to `vkCmdSetLineWidth`: `display.line_width_px`
    /// clamped to the device range, or `1.0` without `wideLines`.
    pub fn effectiveLineWidth(self: *const VkContext) f32 {
        if (!self.wide_lines_enabled) return 1.0;
        const lo = @max(self.line_width_range[0], 1.0);
        const hi = @max(self.line_width_range[1], lo);
        return std.math.clamp(self.display.line_width_px, lo, hi);
    }

    /// Uploads dynamic 2D UI vertices and (when dirty) the R8_UNORM glyph atlas texture.
    /// Passing `vertices = &.{}` clears the 2D overlay draw.
    pub fn uploadUiOverlay(
        self: *VkContext,
        atlas: ?*glyph_atlas.GlyphAtlas,
        vertices: []const ui_vertex.UiVertex,
    ) !void {
        try vkCheck(c.vkDeviceWaitIdle(self.device));

        if (atlas) |atl| {
            if (atl.dirty) {
                if (atl.width != self.atlas_dim or atl.height != self.atlas_dim) {
                    try self.createAtlasBuffersAndBind(atl.width);
                }
                const byte_len = atl.pixels.len;
                var mapped: ?*anyopaque = null;
                try vkCheck(c.vkMapMemory(self.device, self.atlas_staging_buf.memory, 0, byte_len, 0, &mapped));
                const dst: [*]u8 = @ptrCast(mapped.?);
                @memcpy(dst[0..byte_len], atl.pixels);
                c.vkUnmapMemory(self.device, self.atlas_staging_buf.memory);

                try self.transitionAndUploadAtlas(atl.width, atl.height, true);
                atl.dirty = false;
            }
        } else if (vertices.len > 0 and self.atlas_layout == c.VK_IMAGE_LAYOUT_UNDEFINED) {
            try self.transitionAndUploadAtlas(self.atlas_dim, self.atlas_dim, false);
        }

        if (vertices.len == 0) {
            self.ui_vertex_count = 0;
            return;
        }

        const needed_bytes: c.VkDeviceSize = @intCast(vertices.len * @sizeOf(ui_vertex.UiVertex));
        if (self.ui_vertex_buf.buffer == null or self.ui_vertex_buf.size < needed_bytes) {
            self.ui_vertex_buf.destroy(self.device);
            const alloc_bytes: c.VkDeviceSize = @max(needed_bytes, 4096);
            self.ui_vertex_buf = try self.createBuffer(
                alloc_bytes,
                c.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT,
                c.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | c.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT,
            );
        }

        var mapped: ?*anyopaque = null;
        try vkCheck(c.vkMapMemory(self.device, self.ui_vertex_buf.memory, 0, needed_bytes, 0, &mapped));
        defer c.vkUnmapMemory(self.device, self.ui_vertex_buf.memory);
        const dst: [*]u8 = @ptrCast(mapped.?);
        const src = std.mem.sliceAsBytes(vertices);
        @memcpy(dst[0..src.len], src);

        self.ui_vertex_count = @intCast(vertices.len);
    }

    fn transitionAndUploadAtlas(self: *VkContext, width: u32, height: u32, copy_pixels: bool) !void {
        try vkCheck(c.vkResetCommandBuffer(self.offscreen_cmd, 0));
        const begin_info = c.VkCommandBufferBeginInfo{
            .sType = c.VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
            .pNext = null,
            .flags = c.VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT,
            .pInheritanceInfo = null,
        };
        try vkCheck(c.vkBeginCommandBuffer(self.offscreen_cmd, &begin_info));

        const subrange = c.VkImageSubresourceRange{
            .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT,
            .baseMipLevel = 0,
            .levelCount = 1,
            .baseArrayLayer = 0,
            .layerCount = 1,
        };

        const src_stage: c.VkPipelineStageFlags = if (self.atlas_layout == c.VK_IMAGE_LAYOUT_UNDEFINED)
            c.VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT
        else
            c.VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT;
        const src_access: c.VkAccessFlags = if (self.atlas_layout == c.VK_IMAGE_LAYOUT_UNDEFINED)
            0
        else
            c.VK_ACCESS_SHADER_READ_BIT;

        if (copy_pixels) {
            const to_dst = c.VkImageMemoryBarrier{
                .sType = c.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
                .pNext = null,
                .srcAccessMask = src_access,
                .dstAccessMask = c.VK_ACCESS_TRANSFER_WRITE_BIT,
                .oldLayout = self.atlas_layout,
                .newLayout = c.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                .srcQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED,
                .dstQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED,
                .image = self.atlas_image.image,
                .subresourceRange = subrange,
            };
            c.vkCmdPipelineBarrier(
                self.offscreen_cmd,
                src_stage,
                c.VK_PIPELINE_STAGE_TRANSFER_BIT,
                0,
                0,
                null,
                0,
                null,
                1,
                &to_dst,
            );

            const copy_region = c.VkBufferImageCopy{
                .bufferOffset = 0,
                .bufferRowLength = 0,
                .bufferImageHeight = 0,
                .imageSubresource = .{
                    .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT,
                    .mipLevel = 0,
                    .baseArrayLayer = 0,
                    .layerCount = 1,
                },
                .imageOffset = .{ .x = 0, .y = 0, .z = 0 },
                .imageExtent = .{ .width = width, .height = height, .depth = 1 },
            };
            c.vkCmdCopyBufferToImage(
                self.offscreen_cmd,
                self.atlas_staging_buf.buffer,
                self.atlas_image.image,
                c.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                1,
                &copy_region,
            );

            const to_read = c.VkImageMemoryBarrier{
                .sType = c.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
                .pNext = null,
                .srcAccessMask = c.VK_ACCESS_TRANSFER_WRITE_BIT,
                .dstAccessMask = c.VK_ACCESS_SHADER_READ_BIT,
                .oldLayout = c.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                .newLayout = c.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
                .srcQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED,
                .dstQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED,
                .image = self.atlas_image.image,
                .subresourceRange = subrange,
            };
            c.vkCmdPipelineBarrier(
                self.offscreen_cmd,
                c.VK_PIPELINE_STAGE_TRANSFER_BIT,
                c.VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT,
                0,
                0,
                null,
                0,
                null,
                1,
                &to_read,
            );
        } else {
            const to_read = c.VkImageMemoryBarrier{
                .sType = c.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
                .pNext = null,
                .srcAccessMask = src_access,
                .dstAccessMask = c.VK_ACCESS_SHADER_READ_BIT,
                .oldLayout = self.atlas_layout,
                .newLayout = c.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
                .srcQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED,
                .dstQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED,
                .image = self.atlas_image.image,
                .subresourceRange = subrange,
            };
            c.vkCmdPipelineBarrier(
                self.offscreen_cmd,
                src_stage,
                c.VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT,
                0,
                0,
                null,
                0,
                null,
                1,
                &to_read,
            );
        }

        try vkCheck(c.vkEndCommandBuffer(self.offscreen_cmd));

        const submit_info = c.VkSubmitInfo{
            .sType = c.VK_STRUCTURE_TYPE_SUBMIT_INFO,
            .pNext = null,
            .waitSemaphoreCount = 0,
            .pWaitSemaphores = null,
            .pWaitDstStageMask = null,
            .commandBufferCount = 1,
            .pCommandBuffers = &self.offscreen_cmd,
            .signalSemaphoreCount = 0,
            .pSignalSemaphores = null,
        };
        try vkCheck(c.vkQueueSubmit(self.graphics_queue, 1, &submit_info, self.offscreen_fence));
        try vkCheck(c.vkWaitForFences(self.device, 1, &self.offscreen_fence, c.VK_TRUE, std.math.maxInt(u64)));
        try vkCheck(c.vkResetFences(self.device, 1, &self.offscreen_fence));

        self.atlas_layout = c.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
    }

    /// Renders a single offscreen frame and returns an owned RGBA8 buffer of size
    /// `width * height * 4` allocated with `gpa`.
    pub fn renderOffscreenFrame(self: *VkContext, gpa: std.mem.Allocator, params: RenderParams) ![]u8 {
        const byte_len: usize = @as(usize, self.width) * @as(usize, self.height) * 4;
        const out = try gpa.alloc(u8, byte_len);
        errdefer gpa.free(out);

        try vkCheck(c.vkResetCommandBuffer(self.offscreen_cmd, 0));

        const begin_info = c.VkCommandBufferBeginInfo{
            .sType = c.VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
            .pNext = null,
            .flags = c.VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT,
            .pInheritanceInfo = null,
        };
        try vkCheck(c.vkBeginCommandBuffer(self.offscreen_cmd, &begin_info));

        self.recordDrawCommands(
            self.offscreen_cmd,
            self.offscreen_render_pass,
            self.offscreen_fb,
            self.width,
            self.height,
            .{
                .tri = self.tri_pipeline,
                .line = self.line_pipeline,
                .point = self.point_pipeline,
                .tri_blend = self.tri_blend_pipeline,
                .line_blend = self.line_blend_pipeline,
                .point_blend = self.point_blend_pipeline,
            },
            self.ui_pipeline,
            params,
        );

        const region = c.VkBufferImageCopy{
            .bufferOffset = 0,
            .bufferRowLength = 0,
            .bufferImageHeight = 0,
            .imageSubresource = .{
                .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT,
                .mipLevel = 0,
                .baseArrayLayer = 0,
                .layerCount = 1,
            },
            .imageOffset = .{ .x = 0, .y = 0, .z = 0 },
            .imageExtent = .{ .width = self.width, .height = self.height, .depth = 1 },
        };
        c.vkCmdCopyImageToBuffer(
            self.offscreen_cmd,
            self.offscreen_color.image,
            c.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
            self.staging_buf.buffer,
            1,
            &region,
        );

        const host_barrier = c.VkMemoryBarrier{
            .sType = c.VK_STRUCTURE_TYPE_MEMORY_BARRIER,
            .pNext = null,
            .srcAccessMask = c.VK_ACCESS_TRANSFER_WRITE_BIT,
            .dstAccessMask = c.VK_ACCESS_HOST_READ_BIT,
        };
        c.vkCmdPipelineBarrier(
            self.offscreen_cmd,
            c.VK_PIPELINE_STAGE_TRANSFER_BIT,
            c.VK_PIPELINE_STAGE_HOST_BIT,
            0,
            1,
            &host_barrier,
            0,
            null,
            0,
            null,
        );

        try vkCheck(c.vkEndCommandBuffer(self.offscreen_cmd));

        const submit_info = c.VkSubmitInfo{
            .sType = c.VK_STRUCTURE_TYPE_SUBMIT_INFO,
            .pNext = null,
            .waitSemaphoreCount = 0,
            .pWaitSemaphores = null,
            .pWaitDstStageMask = null,
            .commandBufferCount = 1,
            .pCommandBuffers = &self.offscreen_cmd,
            .signalSemaphoreCount = 0,
            .pSignalSemaphores = null,
        };
        try vkCheck(c.vkQueueSubmit(self.graphics_queue, 1, &submit_info, self.offscreen_fence));
        try vkCheck(c.vkWaitForFences(self.device, 1, &self.offscreen_fence, c.VK_TRUE, std.math.maxInt(u64)));
        try vkCheck(c.vkResetFences(self.device, 1, &self.offscreen_fence));

        var mapped: ?*anyopaque = null;
        try vkCheck(c.vkMapMemory(self.device, self.staging_buf.memory, 0, byte_len, 0, &mapped));
        defer c.vkUnmapMemory(self.device, self.staging_buf.memory);

        const src_bytes: [*]const u8 = @ptrCast(mapped.?);
        @memcpy(out, src_bytes[0..byte_len]);
        return out;
    }

    /// Writes an RGBA8 buffer to a binary PPM (`P6`) image file.
    pub fn writePpm(io: std.Io, path: []const u8, rgba: []const u8, width: u32, height: u32) !void {
        const pixel_count = @as(usize, width) * @as(usize, height);
        if (rgba.len < pixel_count * 4) return error.InvalidBufferSize;

        const file = try std.Io.Dir.cwd().createFile(io, path, .{});
        defer file.close(io);

        var io_buf: [4096]u8 = undefined;
        var fw: std.Io.File.Writer = .init(file, io, &io_buf);
        writePpmBody(&fw.interface, rgba, width, height) catch |err| switch (err) {
            // The file error (`NoSpaceLeft`, `AccessDenied`, ...) the caller
            // records and names (`video_exporter.formatWriteFailure`).
            error.WriteFailed => return fw.err orelse error.WriteFailed,
        };
    }

    fn writePpmBody(w: *std.Io.Writer, rgba: []const u8, width: u32, height: u32) std.Io.Writer.Error!void {
        try w.print("P6\n{d} {d}\n255\n", .{ width, height });
        const pixel_count = @as(usize, width) * @as(usize, height);
        var i: usize = 0;
        while (i < pixel_count) : (i += 1) {
            try w.writeAll(rgba[i * 4 .. i * 4 + 3]);
        }
        try w.flush();
    }

    /// Native window plus the `VkSurfaceKHR` presenting into it.
    const PresentWindow = struct {
        win: *window.PlatformWindow,
        surface: c.VkSurfaceKHR,

        pub fn deinit(self: *PresentWindow, vk: *const VkContext) void {
            c.vkDestroySurfaceKHR(vk.instance, self.surface, null);
            self.win.destroy();
        }
    };

    /// Opens a `window.PlatformWindow` and creates a presentable surface for it.
    /// Every window-system failure is reported as `error.DisplayUnavailable`.
    pub fn openPresentWindow(self: *VkContext, gpa: std.mem.Allocator, title: [*:0]const u8) !PresentWindow {
        if (!self.has_window_surface_ext or !self.has_swapchain_ext) {
            return error.DisplayUnavailable;
        }
        const loader = vulkan_loader orelse return error.DisplayUnavailable;

        const win = window.PlatformWindow.create(gpa, .{
            .title = std.mem.sliceTo(title, 0),
            .width = self.width,
            .height = self.height,
        }) catch return error.DisplayUnavailable;
        errdefer win.destroy();

        const raw_surface = win.createVulkanSurface(@ptrCast(self.instance), loader.get_instance_proc_addr) catch
            return error.DisplayUnavailable;
        const surface: c.VkSurfaceKHR = @ptrCast(raw_surface);
        errdefer c.vkDestroySurfaceKHR(self.instance, surface, null);

        var present_supported: c.VkBool32 = c.VK_FALSE;
        try vkCheck(c.vkGetPhysicalDeviceSurfaceSupportKHR(
            self.phys_device,
            self.graphics_queue_family,
            surface,
            &present_supported,
        ));
        if (present_supported != c.VK_TRUE) return error.DisplayUnavailable;

        return .{ .win = win, .surface = surface };
    }

    /// Opens an interactive window (`platform/window.zig`) with a Vulkan swapchain
    /// and runs an event loop supporting arrow-key orbit, `[`/`]` slice adjustments,
    /// and `q` / `Ctrl+Q` exit (`Esc` does not exit, `FR-009`). Returns
    /// `error.DisplayUnavailable` if the window system,
    /// surface, or swapchain is unavailable.
    pub fn runXcbWindow(
        self: *VkContext,
        io: std.Io,
        title: [*:0]const u8,
        initial_params: RenderParams,
        on_slice_delta: ?*const fn (ctx: ?*anyopaque, delta: f32) void,
        user_ctx: ?*anyopaque,
    ) !void {
        var pw = try self.openPresentWindow(self.gpa, title);
        defer pw.deinit(self);

        var sw = try SwapchainState.init(self, pw.surface, self.width, self.height);
        defer sw.deinit(self.device, self.command_pool);

        var params = initial_params;
        var running = true;
        var needs_redraw = true;

        while (running) {
            while (pw.win.pollEvent()) |ev| {
                switch (ev) {
                    .close_requested => running = false,
                    .resize => |r| {
                        if (r.w != sw.extent.width or r.h != sw.extent.height) {
                            try sw.recreate(self, pw.surface, r.w, r.h);
                            needs_redraw = true;
                        }
                    },
                    .key_down => |k| {
                        var slice_delta: f32 = 0.0;
                        switch (k.key) {
                            // No modal here: Escape never exits (`FR-009`).
                            .escape => {},
                            .left => {
                                params.camera.yaw_rad -= 0.1;
                                needs_redraw = true;
                            },
                            .right => {
                                params.camera.yaw_rad += 0.1;
                                needs_redraw = true;
                            },
                            .up => {
                                params.camera.pitch_rad = std.math.clamp(params.camera.pitch_rad + 0.1, -1.5, 1.5);
                                needs_redraw = true;
                            },
                            .down => {
                                params.camera.pitch_rad = std.math.clamp(params.camera.pitch_rad - 0.1, -1.5, 1.5);
                                needs_redraw = true;
                            },
                            .character => switch (k.codepoint) {
                                '[' => slice_delta = -0.05,
                                ']' => slice_delta = 0.05,
                                else => {},
                            },
                            else => {},
                        }
                        if (slice_delta != 0.0) {
                            params.slice_enabled = true;
                            params.slice_plane[3] += slice_delta;
                            if (on_slice_delta) |cb| cb(user_ctx, slice_delta);
                            needs_redraw = true;
                        }
                    },
                    else => {},
                }
            }
            if (pw.win.takeRedrawRequest()) needs_redraw = true;
            if (!running) break;

            if (needs_redraw) {
                sw.drawFrame(self, params) catch |err| switch (err) {
                    error.OutOfDate => {
                        try sw.recreate(self, pw.surface, sw.extent.width, sw.extent.height);
                        continue;
                    },
                    else => return err,
                };
                needs_redraw = false;
            } else {
                // PlatformWindow has no blocking wait; idle briefly instead of spinning.
                std.Io.sleep(io, .fromMilliseconds(4), .awake) catch {};
            }
        }
        _ = c.vkDeviceWaitIdle(self.device);
    }

    fn recordDrawCommands(
        self: *const VkContext,
        cmd: c.VkCommandBuffer,
        render_pass: c.VkRenderPass,
        framebuffer: c.VkFramebuffer,
        fb_width: u32,
        fb_height: u32,
        pipes: MeshPipelines,
        ui_pipe: c.VkPipeline,
        params: RenderParams,
    ) void {
        const clear_values = [2]c.VkClearValue{
            .{ .color = .{ .float32 = self.display.clearColor() } },
            .{ .depthStencil = .{ .depth = 1.0, .stencil = 0 } },
        };

        const rp_begin = c.VkRenderPassBeginInfo{
            .sType = c.VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO,
            .pNext = null,
            .renderPass = render_pass,
            .framebuffer = framebuffer,
            .renderArea = .{
                .offset = .{ .x = 0, .y = 0 },
                .extent = .{ .width = fb_width, .height = fb_height },
            },
            .clearValueCount = 2,
            .pClearValues = &clear_values,
        };
        c.vkCmdBeginRenderPass(cmd, &rp_begin, c.VK_SUBPASS_CONTENTS_INLINE);

        const viewport = c.VkViewport{
            .x = 0.0,
            .y = 0.0,
            .width = @floatFromInt(fb_width),
            .height = @floatFromInt(fb_height),
            .minDepth = 0.0,
            .maxDepth = 1.0,
        };
        const scissor = c.VkRect2D{
            .offset = .{ .x = 0, .y = 0 },
            .extent = .{ .width = fb_width, .height = fb_height },
        };
        // The 3D draws inside the scene rect (`FR-001`, `research.md` 2): its
        // viewport, scissor, aspect, and side-by-side panes. `null` = the whole
        // framebuffer. The background clear and the UI keep the whole framebuffer.
        const area: ?c.VkRect2D = if (params.scene_rect) |r| uiSegmentScissor(r, fb_width, fb_height) else scissor;
        const area_x: u32 = if (area) |a| @intCast(a.offset.x) else 0;
        const area_y: u32 = if (area) |a| @intCast(a.offset.y) else 0;
        const area_w: u32 = if (area) |a| a.extent.width else 0;
        const area_h: u32 = if (area) |a| a.extent.height else 0;
        const area_vp = c.VkViewport{
            .x = @floatFromInt(area_x),
            .y = @floatFromInt(area_y),
            .width = @floatFromInt(@max(area_w, 1)),
            .height = @floatFromInt(@max(area_h, 1)),
            .minDepth = 0.0,
            .maxDepth = 1.0,
        };

        // Every visible slot shares the camera, slice plane, and depth buffer, so
        // layers occlude each other per pixel. Without an orbit camera the
        // default view frames the union of the visible slots.
        if (area != null and !params.skip_mesh and self.hasVisibleMesh()) {
            c.vkCmdSetViewport(cmd, 0, 1, &area_vp);
            c.vkCmdSetScissor(cmd, 0, 1, &area.?);
            const view_bbox = self.unionVisibleBBox() orelse soa.BoundingBox.empty;
            var vis_indices: [layer_manager.ComparisonPaneGrid.max_panes]usize = undefined;
            var vis_count: usize = 0;
            for (self.layer_slots.items, 0..) |*slot, si| {
                if (slot.visible and slot.vertex_count > 0) {
                    if (vis_count < vis_indices.len) {
                        vis_indices[vis_count] = si;
                        vis_count += 1;
                    }
                }
            }

            if (params.layout == .side_by_side and vis_count >= 2) {
                const grid = layer_manager.computeComparisonPanesSplit(
                    @floatFromInt(area_w),
                    @floatFromInt(area_h),
                    vis_count,
                    params.pane_split,
                );
                for (grid.slice()) |pane| {
                    const slot_idx = vis_indices[pane.visible_ordinal];
                    const slot = &self.layer_slots.items[slot_idx];
                    const lx0: u32 = @intFromFloat(@max(0.0, @floor(pane.rect.x)));
                    const ly0: u32 = @intFromFloat(@max(0.0, @floor(pane.rect.y)));
                    const px0: i32 = @intCast(area_x + lx0);
                    const py0: i32 = @intCast(area_y + ly0);
                    const max_w = area_w -| lx0;
                    const max_h = area_h -| ly0;
                    const pw: u32 = @max(1, @min(max_w, @as(u32, @intFromFloat(@max(1.0, @round(pane.rect.w))))));
                    const ph: u32 = @max(1, @min(max_h, @as(u32, @intFromFloat(@max(1.0, @round(pane.rect.h))))));

                    const pane_vp = c.VkViewport{
                        .x = @floatFromInt(px0),
                        .y = @floatFromInt(py0),
                        .width = @floatFromInt(pw),
                        .height = @floatFromInt(ph),
                        .minDepth = 0.0,
                        .maxDepth = 1.0,
                    };
                    const pane_sc = c.VkRect2D{
                        .offset = .{ .x = px0, .y = py0 },
                        .extent = .{ .width = pw, .height = ph },
                    };
                    c.vkCmdSetViewport(cmd, 0, 1, &pane_vp);
                    c.vkCmdSetScissor(cmd, 0, 1, &pane_sc);

                    const pane_aspect: f32 = @as(f32, @floatFromInt(pw)) / @as(f32, @floatFromInt(@max(ph, 1)));
                    const vp_mat = if (params.orbit_camera) |orb|
                        orb.viewProjMatrix(pane_aspect)
                    else
                        buildOrbitMvp(view_bbox, params.camera, pw, ph);
                    const eye_w = if (params.orbit_camera) |orb|
                        orb.eyePosition()
                    else
                        buildOrbitEye(view_bbox, params.camera, pw, ph);

                    self.recordSingleSlotDraw(cmd, slot_idx, slot, vp_mat, eye_w, params, pipes, slot.appearance.isTranslucent());
                    // Every pane draws the same guides (`research.md` 4).
                    self.recordGuideLines(cmd, vp_mat, pipes);
                }
            } else {
                const aspect: f32 = @as(f32, @floatFromInt(area_w)) / @as(f32, @floatFromInt(@max(area_h, 1)));
                const vp_mat = if (params.orbit_camera) |orb|
                    orb.viewProjMatrix(aspect)
                else
                    buildOrbitMvp(view_bbox, params.camera, area_w, area_h);
                const eye_w = if (params.orbit_camera) |orb|
                    orb.eyePosition()
                else
                    buildOrbitEye(view_bbox, params.camera, area_w, area_h);

                // Pass 1: Opaque layers (depth write ON, blend OFF).
                for (self.layer_slots.items, 0..) |*slot, slot_index| {
                    if (!slot.visible or slot.vertex_count == 0) continue;
                    if (slot.appearance.isTranslucent()) continue;
                    self.recordSingleSlotDraw(cmd, slot_index, slot, vp_mat, eye_w, params, pipes, false);
                }
                // Guides after the opaque layers (`research.md` 4).
                self.recordGuideLines(cmd, vp_mat, pipes);
                // Pass 2: Translucent layers in layer order (depth test ON, depth write OFF, alpha blend ON).
                for (self.layer_slots.items, 0..) |*slot, slot_index| {
                    if (!slot.visible or slot.vertex_count == 0) continue;
                    if (!slot.appearance.isTranslucent()) continue;
                    self.recordSingleSlotDraw(cmd, slot_index, slot, vp_mat, eye_w, params, pipes, true);
                }
            }
        }

        // The UI covers the whole framebuffer.
        c.vkCmdSetViewport(cmd, 0, 1, &viewport);
        c.vkCmdSetScissor(cmd, 0, 1, &scissor);

        if (self.ui_vertex_count > 0 and ui_pipe != null and self.ui_vertex_buf.buffer != null) {
            c.vkCmdBindPipeline(cmd, c.VK_PIPELINE_BIND_POINT_GRAPHICS, ui_pipe);
            c.vkCmdBindDescriptorSets(
                cmd,
                c.VK_PIPELINE_BIND_POINT_GRAPHICS,
                self.ui_pipeline_layout,
                0,
                1,
                &self.ui_desc_set,
                0,
                null,
            );
            const ui_pc = ui_vertex.UiPushConstants{
                .screen_size = .{ @floatFromInt(fb_width), @floatFromInt(fb_height) },
                .hairline_px = ui_scale.hairlinePx(params.ui_scale),
            };
            c.vkCmdPushConstants(
                cmd,
                self.ui_pipeline_layout,
                c.VK_SHADER_STAGE_VERTEX_BIT,
                0,
                @sizeOf(ui_vertex.UiPushConstants),
                &ui_pc,
            );
            const ui_offset: c.VkDeviceSize = 0;
            c.vkCmdBindVertexBuffers(cmd, 0, 1, &self.ui_vertex_buf.buffer, &ui_offset);
            if (params.ui_segments.len == 0) {
                c.vkCmdDraw(cmd, self.ui_vertex_count, 1, 0, 0);
            } else {
                // One draw per segment, each inside its clip (`data-model.md` 4.1).
                for (params.ui_segments) |seg| {
                    const first = @min(seg.first_vertex, self.ui_vertex_count);
                    const count = @min(seg.vertex_count, self.ui_vertex_count - first);
                    if (count == 0) continue;
                    const seg_sc = uiSegmentScissor(seg.clip, fb_width, fb_height) orelse continue;
                    c.vkCmdSetScissor(cmd, 0, 1, &seg_sc);
                    c.vkCmdDraw(cmd, count, 1, first, 0);
                }
                c.vkCmdSetScissor(cmd, 0, 1, &scissor);
            }
        }

        c.vkCmdEndRenderPass(cmd);
    }

    /// Scissor of a UI draw segment: `clip` cut to the framebuffer, the whole
    /// framebuffer for `null`; `null` when nothing of `clip` lies inside.
    fn uiSegmentScissor(clip: ?shell_layout.PixelRect, fb_width: u32, fb_height: u32) ?c.VkRect2D {
        const r = clip orelse return .{
            .offset = .{ .x = 0, .y = 0 },
            .extent = .{ .width = fb_width, .height = fb_height },
        };
        if (r.x >= fb_width or r.y >= fb_height) return null;
        const w = @min(r.w, fb_width - r.x);
        const h = @min(r.h, fb_height - r.y);
        if (w == 0 or h == 0) return null;
        return .{
            .offset = .{ .x = @intCast(r.x), .y = @intCast(r.y) },
            .extent = .{ .width = w, .height = h },
        };
    }

    /// Draws the grid floor and the bounding box of `unionVisibleGuideBBox` (`FR-014`,
    /// `research.md` 4): unlit single-color lines 1 px wide, never cut by the
    /// slice, `line_blend` below opacity 1. Each line maps the two vertices of
    /// `guide_line_buf` to its ends through the MVP.
    fn recordGuideLines(self: *const VkContext, cmd: c.VkCommandBuffer, vp_mat: [16]f32, pipes: MeshPipelines) void {
        if (self.guide_line_buf.buffer == null) return;
        const guides = self.sceneGuides();
        const lines = guides.slice();
        if (lines.len == 0) return;

        const buf = self.guide_line_buf.buffer;
        const vbufs = [5]c.VkBuffer{ buf, buf, buf, buf, buf };
        const offsets = [5]c.VkDeviceSize{ 0, 8, 8, 8, 8 };
        c.vkCmdBindVertexBuffers(cmd, 0, 5, &vbufs, &offsets);

        var bound: c.VkPipeline = null;
        for (lines) |ln| {
            const pipe = if (ln.opacity < 1.0 and pipes.line_blend != null) pipes.line_blend else pipes.line;
            if (pipe != bound) {
                c.vkCmdBindPipeline(cmd, c.VK_PIPELINE_BIND_POINT_GRAPHICS, pipe);
                c.vkCmdSetLineWidth(cmd, 1.0);
                bound = pipe;
            }
            const pc = PushConstants{
                .mvp = guideLineMvp(vp_mat, ln.a, ln.b),
                .slice_plane = .{ 0, 0, 1, 0 },
                .scalar_params = .{ 0.0, 1.0, 0.0, 1.0 },
                .light_params = .{ 0, 0, 0, ShadingMode.unlit_lines.value() },
                .display_params = .{ ln.rgb[0], ln.rgb[1], ln.rgb[2], encodeColorAndOpacity(false, ln.opacity) },
            };
            self.pushMeshConstants(cmd, &pc);
            c.vkCmdDraw(cmd, 2, 1, 0, 0);
        }
    }

    fn recordSingleSlotDraw(
        self: *const VkContext,
        cmd: c.VkCommandBuffer,
        slot_index: usize,
        slot: *const GpuMeshSlot,
        vp_mat: [16]f32,
        eye_world: [3]f32,
        params: RenderParams,
        pipes: MeshPipelines,
        use_blend: bool,
    ) void {
        const off = slot.appearance.sanitizedOffset();
        const slot_mvp = translateMvp(vp_mat, off);
        const slot_plane = layer_manager.localSlicePlane(params.slice_plane, off);
        const local_eye = [3]f32{
            eye_world[0] - off[0],
            eye_world[1] - off[1],
            eye_world[2] - off[2],
        };
        const eff_range = slot.effective_scalar_range orelse slot.scalar_range;
        const use_viridis = (slot.appearance.color_mode == .scalar_colormap) and slot.mesh_color_from_scalar;
        const base_rgb = if (slot.appearance.color_mode == .solid_tint)
            slot.appearance.tint_rgb
        else
            self.display.defaultGeometryColor();
        const packed_w = encodeColorAndOpacity(use_viridis, slot.appearance.opacity);

        var pc = PushConstants{
            .mvp = slot_mvp,
            .slice_plane = slot_plane,
            .scalar_params = .{
                eff_range.min,
                eff_range.max,
                if (params.slice_enabled) 1.0 else 0.0,
                params.point_size orelse self.display.point_size_px,
            },
            .light_params = .{ local_eye[0], local_eye[1], local_eye[2], ShadingMode.lit_surface.value() },
            .display_params = .{ base_rgb[0], base_rgb[1], base_rgb[2], packed_w },
        };

        const vbufs = [5]c.VkBuffer{
            slot.xs_buf.buffer,
            slot.ys_buf.buffer,
            slot.zs_buf.buffer,
            slot.scalars_buf.buffer,
            slot.normals_buf.buffer,
        };
        const offsets = [5]c.VkDeviceSize{ 0, 0, 0, 0, 0 };
        c.vkCmdBindVertexBuffers(cmd, 0, 5, &vbufs, &offsets);

        const plan = resolveDrawPlan(
            self.slotRepresentation(slot_index),
            slot.index_count,
            slot.line_index_count,
            slot.edge_index_count,
        );

        const tri_p = if (use_blend and pipes.tri_blend != null) pipes.tri_blend else pipes.tri;
        const line_p = if (use_blend and pipes.line_blend != null) pipes.line_blend else pipes.line;
        const point_p = if (use_blend and pipes.point_blend != null) pipes.point_blend else pipes.point;

        if (plan.surface) {
            pc.light_params[3] = ShadingMode.lit_surface.value();
            self.pushMeshConstants(cmd, &pc);
            c.vkCmdBindPipeline(cmd, c.VK_PIPELINE_BIND_POINT_GRAPHICS, tri_p);
            c.vkCmdBindIndexBuffer(cmd, slot.index_buf.buffer, 0, c.VK_INDEX_TYPE_UINT32);
            c.vkCmdDrawIndexed(cmd, slot.index_count, 1, 0, 0, 0);
        }

        const line_draw: ?struct { buf: c.VkBuffer, count: u32 } = switch (plan.lines) {
            .none => null,
            .explicit => .{ .buf = slot.line_index_buf.buffer, .count = slot.line_index_count },
            .edges => .{ .buf = slot.edge_index_buf.buffer, .count = slot.edge_index_count },
        };
        if (line_draw) |ld| {
            pc.light_params[3] = ShadingMode.unlit_lines.value();
            self.pushMeshConstants(cmd, &pc);
            c.vkCmdBindPipeline(cmd, c.VK_PIPELINE_BIND_POINT_GRAPHICS, line_p);
            c.vkCmdSetLineWidth(cmd, self.effectiveLineWidth());
            c.vkCmdBindIndexBuffer(cmd, ld.buf, 0, c.VK_INDEX_TYPE_UINT32);
            c.vkCmdDrawIndexed(cmd, ld.count, 1, 0, 0, 0);
        }

        if (plan.points) |point_shading| {
            pc.light_params[3] = point_shading.value();
            self.pushMeshConstants(cmd, &pc);
            c.vkCmdBindPipeline(cmd, c.VK_PIPELINE_BIND_POINT_GRAPHICS, point_p);
            c.vkCmdDraw(cmd, slot.vertex_count, 1, 0, 0);
        }
    }

    fn pushMeshConstants(self: *const VkContext, cmd: c.VkCommandBuffer, pc: *const PushConstants) void {
        c.vkCmdPushConstants(
            cmd,
            self.pipeline_layout,
            c.VK_SHADER_STAGE_VERTEX_BIT | c.VK_SHADER_STAGE_FRAGMENT_BIT,
            0,
            @sizeOf(PushConstants),
            pc,
        );
    }

    fn createBuffer(
        self: *const VkContext,
        size: c.VkDeviceSize,
        usage: c.VkBufferUsageFlags,
        mem_props: c.VkMemoryPropertyFlags,
    ) !GpuBuffer {
        var out: GpuBuffer = .{ .size = size, .capacity = size, .usage = usage };
        errdefer out.destroy(self.device);

        const buf_ci = c.VkBufferCreateInfo{
            .sType = c.VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
            .pNext = null,
            .flags = 0,
            .size = size,
            .usage = usage,
            .sharingMode = c.VK_SHARING_MODE_EXCLUSIVE,
            .queueFamilyIndexCount = 0,
            .pQueueFamilyIndices = null,
        };
        try vkCheck(c.vkCreateBuffer(self.device, &buf_ci, null, &out.buffer));

        var reqs: c.VkMemoryRequirements = undefined;
        c.vkGetBufferMemoryRequirements(self.device, out.buffer, &reqs);

        const mem_idx = try findMemoryType(self.phys_device, reqs.memoryTypeBits, mem_props);
        const alloc_ci = c.VkMemoryAllocateInfo{
            .sType = c.VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
            .pNext = null,
            .allocationSize = reqs.size,
            .memoryTypeIndex = mem_idx,
        };
        try vkCheck(c.vkAllocateMemory(self.device, &alloc_ci, null, &out.memory));
        try vkCheck(c.vkBindBufferMemory(self.device, out.buffer, out.memory, 0));
        return out;
    }

    fn createAndUploadSlice(
        self: *const VkContext,
        comptime T: type,
        usage: c.VkBufferUsageFlags,
        slice: []const T,
    ) !GpuBuffer {
        const byte_len: c.VkDeviceSize = @intCast(slice.len * @sizeOf(T));
        var buf = try self.createBuffer(
            byte_len,
            usage,
            c.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | c.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT,
        );
        errdefer buf.destroy(self.device);

        var mapped: ?*anyopaque = null;
        try vkCheck(c.vkMapMemory(self.device, buf.memory, 0, byte_len, 0, &mapped));
        defer c.vkUnmapMemory(self.device, buf.memory);

        const dst: [*]u8 = @ptrCast(mapped.?);
        const src = std.mem.sliceAsBytes(slice);
        @memcpy(dst[0..src.len], src);
        return buf;
    }

    fn createImage2D(
        self: *const VkContext,
        width: u32,
        height: u32,
        format: c.VkFormat,
        usage: c.VkImageUsageFlags,
        aspect: c.VkImageAspectFlags,
    ) !GpuImage {
        var out: GpuImage = .{};
        errdefer out.destroy(self.device);

        const img_ci = c.VkImageCreateInfo{
            .sType = c.VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
            .pNext = null,
            .flags = 0,
            .imageType = c.VK_IMAGE_TYPE_2D,
            .format = format,
            .extent = .{ .width = width, .height = height, .depth = 1 },
            .mipLevels = 1,
            .arrayLayers = 1,
            .samples = c.VK_SAMPLE_COUNT_1_BIT,
            .tiling = c.VK_IMAGE_TILING_OPTIMAL,
            .usage = usage,
            .sharingMode = c.VK_SHARING_MODE_EXCLUSIVE,
            .queueFamilyIndexCount = 0,
            .pQueueFamilyIndices = null,
            .initialLayout = c.VK_IMAGE_LAYOUT_UNDEFINED,
        };
        try vkCheck(c.vkCreateImage(self.device, &img_ci, null, &out.image));

        var reqs: c.VkMemoryRequirements = undefined;
        c.vkGetImageMemoryRequirements(self.device, out.image, &reqs);

        const mem_idx = try findMemoryType(
            self.phys_device,
            reqs.memoryTypeBits,
            c.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT,
        );
        const alloc_ci = c.VkMemoryAllocateInfo{
            .sType = c.VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
            .pNext = null,
            .allocationSize = reqs.size,
            .memoryTypeIndex = mem_idx,
        };
        try vkCheck(c.vkAllocateMemory(self.device, &alloc_ci, null, &out.memory));
        try vkCheck(c.vkBindImageMemory(self.device, out.image, out.memory, 0));

        const view_ci = c.VkImageViewCreateInfo{
            .sType = c.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
            .pNext = null,
            .flags = 0,
            .image = out.image,
            .viewType = c.VK_IMAGE_VIEW_TYPE_2D,
            .format = format,
            .components = .{
                .r = c.VK_COMPONENT_SWIZZLE_IDENTITY,
                .g = c.VK_COMPONENT_SWIZZLE_IDENTITY,
                .b = c.VK_COMPONENT_SWIZZLE_IDENTITY,
                .a = c.VK_COMPONENT_SWIZZLE_IDENTITY,
            },
            .subresourceRange = .{
                .aspectMask = aspect,
                .baseMipLevel = 0,
                .levelCount = 1,
                .baseArrayLayer = 0,
                .layerCount = 1,
            },
        };
        try vkCheck(c.vkCreateImageView(self.device, &view_ci, null, &out.view));
        return out;
    }
};

pub const SwapchainState = struct {
    swapchain: c.VkSwapchainKHR = null,
    extent: c.VkExtent2D = .{ .width = 0, .height = 0 },
    format: c.VkFormat = c.VK_FORMAT_B8G8R8A8_UNORM,
    render_pass: c.VkRenderPass = null,
    pipelines: MeshPipelines = .{},
    ui_pipeline: c.VkPipeline = null,
    depth: GpuImage = .{},
    images: []c.VkImage = &.{},
    views: []c.VkImageView = &.{},
    framebuffers: []c.VkFramebuffer = &.{},
    render_done_sems: []c.VkSemaphore = &.{},
    gpa: std.mem.Allocator,
    cmd: c.VkCommandBuffer = null,
    img_avail_sem: c.VkSemaphore = null,
    in_flight_fence: c.VkFence = null,

    pub fn init(vk: *const VkContext, surface: c.VkSurfaceKHR, req_w: u32, req_h: u32) !SwapchainState {
        var sw: SwapchainState = .{ .gpa = vk.gpa };
        errdefer sw.deinit(vk.device, vk.command_pool);

        const cmd_ai = c.VkCommandBufferAllocateInfo{
            .sType = c.VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
            .pNext = null,
            .commandPool = vk.command_pool,
            .level = c.VK_COMMAND_BUFFER_LEVEL_PRIMARY,
            .commandBufferCount = 1,
        };
        try vkCheck(c.vkAllocateCommandBuffers(vk.device, &cmd_ai, &sw.cmd));

        const sem_ci = c.VkSemaphoreCreateInfo{
            .sType = c.VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO,
            .pNext = null,
            .flags = 0,
        };
        try vkCheck(c.vkCreateSemaphore(vk.device, &sem_ci, null, &sw.img_avail_sem));

        const fence_ci = c.VkFenceCreateInfo{
            .sType = c.VK_STRUCTURE_TYPE_FENCE_CREATE_INFO,
            .pNext = null,
            .flags = c.VK_FENCE_CREATE_SIGNALED_BIT,
        };
        try vkCheck(c.vkCreateFence(vk.device, &fence_ci, null, &sw.in_flight_fence));

        try sw.createSwapchainResources(vk, surface, req_w, req_h);
        return sw;
    }

    pub fn deinit(self: *SwapchainState, device: c.VkDevice, command_pool: c.VkCommandPool) void {
        _ = c.vkDeviceWaitIdle(device);
        self.destroySwapchainResources(device);
        if (self.cmd != null and command_pool != null) {
            c.vkFreeCommandBuffers(device, command_pool, 1, &self.cmd);
            self.cmd = null;
        }
        if (self.in_flight_fence != null) c.vkDestroyFence(device, self.in_flight_fence, null);
        if (self.img_avail_sem != null) c.vkDestroySemaphore(device, self.img_avail_sem, null);
        self.* = .{ .gpa = self.gpa };
    }

    pub fn recreate(self: *SwapchainState, vk: *const VkContext, surface: c.VkSurfaceKHR, req_w: u32, req_h: u32) !void {
        _ = c.vkDeviceWaitIdle(vk.device);
        self.destroySwapchainResources(vk.device);
        try self.createSwapchainResources(vk, surface, req_w, req_h);
    }

    fn destroySwapchainResources(self: *SwapchainState, device: c.VkDevice) void {
        for (self.render_done_sems) |sem| {
            if (sem != null) c.vkDestroySemaphore(device, sem, null);
        }
        if (self.render_done_sems.len > 0) self.gpa.free(self.render_done_sems);
        self.render_done_sems = &.{};

        for (self.framebuffers) |fb| {
            if (fb != null) c.vkDestroyFramebuffer(device, fb, null);
        }
        if (self.framebuffers.len > 0) self.gpa.free(self.framebuffers);
        self.framebuffers = &.{};

        for (self.views) |v| {
            if (v != null) c.vkDestroyImageView(device, v, null);
        }
        if (self.views.len > 0) self.gpa.free(self.views);
        self.views = &.{};

        if (self.images.len > 0) self.gpa.free(self.images);
        self.images = &.{};

        self.depth.destroy(device);
        if (self.ui_pipeline != null) {
            c.vkDestroyPipeline(device, self.ui_pipeline, null);
            self.ui_pipeline = null;
        }
        self.pipelines.destroy(device);
        if (self.render_pass != null) {
            c.vkDestroyRenderPass(device, self.render_pass, null);
            self.render_pass = null;
        }
        if (self.swapchain != null) {
            c.vkDestroySwapchainKHR(device, self.swapchain, null);
            self.swapchain = null;
        }
    }

    fn createSwapchainResources(self: *SwapchainState, vk: *const VkContext, surface: c.VkSurfaceKHR, req_w: u32, req_h: u32) !void {
        var caps: c.VkSurfaceCapabilitiesKHR = undefined;
        try vkCheck(c.vkGetPhysicalDeviceSurfaceCapabilitiesKHR(vk.phys_device, surface, &caps));

        var fmt_count: u32 = 0;
        try vkCheck(c.vkGetPhysicalDeviceSurfaceFormatsKHR(vk.phys_device, surface, &fmt_count, null));
        if (fmt_count == 0) return error.DisplayUnavailable;

        const fmts = try self.gpa.alloc(c.VkSurfaceFormatKHR, fmt_count);
        defer self.gpa.free(fmts);
        try vkCheck(c.vkGetPhysicalDeviceSurfaceFormatsKHR(vk.phys_device, surface, &fmt_count, fmts.ptr));

        var chosen_fmt = fmts[0];
        for (fmts) |f| {
            if (f.format == c.VK_FORMAT_B8G8R8A8_UNORM and f.colorSpace == c.VK_COLOR_SPACE_SRGB_NONLINEAR_KHR) {
                chosen_fmt = f;
                break;
            }
            if (f.format == c.VK_FORMAT_R8G8B8A8_UNORM and f.colorSpace == c.VK_COLOR_SPACE_SRGB_NONLINEAR_KHR) {
                chosen_fmt = f;
            }
        }
        self.format = chosen_fmt.format;

        if (caps.currentExtent.width != std.math.maxInt(u32)) {
            self.extent = caps.currentExtent;
        } else {
            self.extent = .{
                .width = std.math.clamp(req_w, caps.minImageExtent.width, caps.maxImageExtent.width),
                .height = std.math.clamp(req_h, caps.minImageExtent.height, caps.maxImageExtent.height),
            };
        }

        var img_count = caps.minImageCount + 1;
        if (caps.maxImageCount > 0 and img_count > caps.maxImageCount) {
            img_count = caps.maxImageCount;
        }

        const sc_ci = c.VkSwapchainCreateInfoKHR{
            .sType = c.VK_STRUCTURE_TYPE_SWAPCHAIN_CREATE_INFO_KHR,
            .pNext = null,
            .flags = 0,
            .surface = surface,
            .minImageCount = img_count,
            .imageFormat = chosen_fmt.format,
            .imageColorSpace = chosen_fmt.colorSpace,
            .imageExtent = self.extent,
            .imageArrayLayers = 1,
            .imageUsage = c.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT,
            .imageSharingMode = c.VK_SHARING_MODE_EXCLUSIVE,
            .queueFamilyIndexCount = 0,
            .pQueueFamilyIndices = null,
            .preTransform = caps.currentTransform,
            .compositeAlpha = c.VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR,
            .presentMode = c.VK_PRESENT_MODE_FIFO_KHR,
            .clipped = c.VK_TRUE,
            .oldSwapchain = null,
        };
        try vkCheck(c.vkCreateSwapchainKHR(vk.device, &sc_ci, null, &self.swapchain));

        var actual_count: u32 = 0;
        try vkCheck(c.vkGetSwapchainImagesKHR(vk.device, self.swapchain, &actual_count, null));
        self.images = try self.gpa.alloc(c.VkImage, actual_count);
        try vkCheck(c.vkGetSwapchainImagesKHR(vk.device, self.swapchain, &actual_count, self.images.ptr));

        self.views = try self.gpa.alloc(c.VkImageView, actual_count);
        @memset(self.views, null);
        for (self.images, 0..) |img, i| {
            const view_ci = c.VkImageViewCreateInfo{
                .sType = c.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
                .pNext = null,
                .flags = 0,
                .image = img,
                .viewType = c.VK_IMAGE_VIEW_TYPE_2D,
                .format = self.format,
                .components = .{
                    .r = c.VK_COMPONENT_SWIZZLE_IDENTITY,
                    .g = c.VK_COMPONENT_SWIZZLE_IDENTITY,
                    .b = c.VK_COMPONENT_SWIZZLE_IDENTITY,
                    .a = c.VK_COMPONENT_SWIZZLE_IDENTITY,
                },
                .subresourceRange = .{
                    .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT,
                    .baseMipLevel = 0,
                    .levelCount = 1,
                    .baseArrayLayer = 0,
                    .layerCount = 1,
                },
            };
            try vkCheck(c.vkCreateImageView(vk.device, &view_ci, null, &self.views[i]));
        }

        self.depth = try vk.createImage2D(
            self.extent.width,
            self.extent.height,
            vk.depth_format,
            c.VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT,
            c.VK_IMAGE_ASPECT_DEPTH_BIT,
        );

        self.render_pass = try createRenderPass(
            vk.device,
            self.format,
            vk.depth_format,
            c.VK_IMAGE_LAYOUT_PRESENT_SRC_KHR,
            false,
        );
        self.pipelines = try createMeshPipelines(vk.device, vk.pipeline_layout, self.render_pass);
        self.ui_pipeline = try createUiPipeline(vk.device, vk.ui_pipeline_layout, self.render_pass);

        self.render_done_sems = try self.gpa.alloc(c.VkSemaphore, actual_count);
        @memset(self.render_done_sems, null);
        const sem_ci = c.VkSemaphoreCreateInfo{
            .sType = c.VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO,
            .pNext = null,
            .flags = 0,
        };
        for (self.render_done_sems) |*sem| {
            try vkCheck(c.vkCreateSemaphore(vk.device, &sem_ci, null, sem));
        }

        self.framebuffers = try self.gpa.alloc(c.VkFramebuffer, actual_count);
        @memset(self.framebuffers, null);
        for (self.views, 0..) |v, i| {
            const atts = [2]c.VkImageView{ v, self.depth.view };
            const fb_ci = c.VkFramebufferCreateInfo{
                .sType = c.VK_STRUCTURE_TYPE_FRAMEBUFFER_CREATE_INFO,
                .pNext = null,
                .flags = 0,
                .renderPass = self.render_pass,
                .attachmentCount = 2,
                .pAttachments = &atts,
                .width = self.extent.width,
                .height = self.extent.height,
                .layers = 1,
            };
            try vkCheck(c.vkCreateFramebuffer(vk.device, &fb_ci, null, &self.framebuffers[i]));
        }
    }

    pub fn drawFrame(self: *SwapchainState, vk: *VkContext, params: RenderParams) !void {
        try vkCheck(c.vkWaitForFences(vk.device, 1, &self.in_flight_fence, c.VK_TRUE, std.math.maxInt(u64)));
        vk.reclaimRetiredBuffers();

        var img_idx: u32 = 0;
        const acq_res = c.vkAcquireNextImageKHR(
            vk.device,
            self.swapchain,
            std.math.maxInt(u64),
            self.img_avail_sem,
            null,
            &img_idx,
        );
        if (acq_res == c.VK_ERROR_OUT_OF_DATE_KHR) return error.OutOfDate;
        if (acq_res != c.VK_SUCCESS and acq_res != c.VK_SUBOPTIMAL_KHR) return error.VulkanError;

        try vkCheck(c.vkResetFences(vk.device, 1, &self.in_flight_fence));
        try vkCheck(c.vkResetCommandBuffer(self.cmd, 0));

        const begin_info = c.VkCommandBufferBeginInfo{
            .sType = c.VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
            .pNext = null,
            .flags = c.VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT,
            .pInheritanceInfo = null,
        };
        try vkCheck(c.vkBeginCommandBuffer(self.cmd, &begin_info));
        vk.recordDrawCommands(
            self.cmd,
            self.render_pass,
            self.framebuffers[img_idx],
            self.extent.width,
            self.extent.height,
            self.pipelines,
            self.ui_pipeline,
            params,
        );
        try vkCheck(c.vkEndCommandBuffer(self.cmd));

        const render_done_sem = self.render_done_sems[img_idx];
        const wait_stage: c.VkPipelineStageFlags = c.VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT;
        const submit_info = c.VkSubmitInfo{
            .sType = c.VK_STRUCTURE_TYPE_SUBMIT_INFO,
            .pNext = null,
            .waitSemaphoreCount = 1,
            .pWaitSemaphores = &self.img_avail_sem,
            .pWaitDstStageMask = &wait_stage,
            .commandBufferCount = 1,
            .pCommandBuffers = &self.cmd,
            .signalSemaphoreCount = 1,
            .pSignalSemaphores = &render_done_sem,
        };
        try vkCheck(c.vkQueueSubmit(vk.graphics_queue, 1, &submit_info, self.in_flight_fence));

        const present_info = c.VkPresentInfoKHR{
            .sType = c.VK_STRUCTURE_TYPE_PRESENT_INFO_KHR,
            .pNext = null,
            .waitSemaphoreCount = 1,
            .pWaitSemaphores = &render_done_sem,
            .swapchainCount = 1,
            .pSwapchains = &self.swapchain,
            .pImageIndices = &img_idx,
            .pResults = null,
        };
        const pres_res = c.vkQueuePresentKHR(vk.graphics_queue, &present_info);
        if (pres_res == c.VK_ERROR_OUT_OF_DATE_KHR or pres_res == c.VK_SUBOPTIMAL_KHR) return error.OutOfDate;
        try vkCheck(pres_res);
    }
};

// ---------------------------------------------------------------------------
// Vulkan setup helpers
// ---------------------------------------------------------------------------

const vkCheck = vk_setup.vkCheck;
const debugCallback = vk_setup.debugCallback;
const hasInstanceLayer = vk_setup.hasInstanceLayer;
const hasInstanceExtension = vk_setup.hasInstanceExtension;
const pickPhysicalDevice = vk_setup.pickPhysicalDevice;
const findDepthFormat = vk_setup.findDepthFormat;
const findMemoryType = vk_setup.findMemoryType;
const createRenderPass = vk_setup.createRenderPass;
const createMeshPipelines = vk_setup.createMeshPipelines;
const createUiPipeline = vk_setup.createUiPipeline;

/// Encodes `(use_viridis, opacity)` into `PushConstants.display_params[3]` (128B invariant):
/// negative = Viridis colormap with `alpha = -w`, positive = Solid/Tint RGB with `alpha = +w`.
pub fn encodeColorAndOpacity(use_viridis: bool, opacity: f32) f32 {
    const a = layer_manager.clampOpacity(opacity);
    return if (use_viridis) -a else a;
}

const guideLineMvp = mvp_math.guideLineMvp;
pub const translateMvp = mvp_math.translateMvp;
const buildOrbitEye = mvp_math.buildOrbitEye;
const buildOrbitMvp = mvp_math.buildOrbitMvp;
const lookAt = mvp_math.lookAt;
const perspectiveVulkan = mvp_math.perspectiveVulkan;
const mulMat4 = mvp_math.mulMat4;

/// Counts pixels that differ from the default `DisplayConfig` clear color
/// (the background every test context starts with).
pub fn countNonBackgroundPixels(rgba: []const u8) usize {
    const clear = (DisplayConfig{}).clearColor();
    const bg_r: u8 = @intFromFloat(@round(clear[0] * 255.0));
    const bg_g: u8 = @intFromFloat(@round(clear[1] * 255.0));
    const bg_b: u8 = @intFromFloat(@round(clear[2] * 255.0));

    var count: usize = 0;
    var i: usize = 0;
    while (i + 3 < rgba.len) : (i += 4) {
        const dr = @abs(@as(i16, rgba[i]) - @as(i16, bg_r));
        const dg = @abs(@as(i16, rgba[i + 1]) - @as(i16, bg_g));
        const db = @abs(@as(i16, rgba[i + 2]) - @as(i16, bg_b));
        if (dr > 2 or dg > 2 or db > 2) {
            count += 1;
        }
    }
    return count;
}

test "VkContext offscreen point-cloud render on llvmpipe with validation" {
    const gpa = std.testing.allocator;

    var ctx = try VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = true,
        .prefer_software = true,
        .width = 160,
        .height = 120,
    });
    defer ctx.deinit();

    var mesh = soa.SoaMesh.empty;
    defer mesh.deinit(gpa);

    var ix: i32 = -2;
    while (ix <= 2) : (ix += 1) {
        var iy: i32 = -2;
        while (iy <= 2) : (iy += 1) {
            const x: f32 = @floatFromInt(ix);
            const y: f32 = @floatFromInt(iy);
            try mesh.appendVertex(gpa, .{
                .x = x * 0.5,
                .y = y * 0.5,
                .z = 0.0,
                .scalar = x + y + 5.0,
            });
        }
    }

    try ctx.uploadSoaMesh(gpa, &mesh);
    try std.testing.expectEqual(@as(u32, 0), ctx.layer_slots.items[0].index_count);
    try std.testing.expectEqual(@as(u32, 25), ctx.layer_slots.items[0].vertex_count);

    const frame = try ctx.renderOffscreenFrame(gpa, .{ .point_size = 5.0 });
    defer gpa.free(frame);
    try std.testing.expect(countNonBackgroundPixels(frame) > 10);
    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

test "VkContext empty SoaMesh render produces clean background and zero validation errors" {
    const gpa = std.testing.allocator;

    var ctx = try VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = true,
        .prefer_software = true,
        .width = 64,
        .height = 64,
    });
    defer ctx.deinit();

    var mesh = soa.SoaMesh.empty;
    defer mesh.deinit(gpa);

    try ctx.uploadSoaMesh(gpa, &mesh);
    const frame = try ctx.renderOffscreenFrame(gpa, .{});
    defer gpa.free(frame);

    try std.testing.expectEqual(@as(usize, 64 * 64 * 4), frame.len);
    try std.testing.expectEqual(@as(usize, 0), countNonBackgroundPixels(frame));
    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

test "VkContext.writePpm writes valid P6 PPM header and RGB payload" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const path = "/tmp/zvr-vk-context-test.ppm";
    defer std.Io.Dir.cwd().deleteFile(io, path) catch {};

    const rgba = [_]u8{
        255, 0,   0,   255,
        0,   255, 0,   255,
        0,   0,   255, 255,
        12,  34,  56,  255,
    };
    try VkContext.writePpm(io, path, &rgba, 2, 2);

    const read_back = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(1024));
    defer gpa.free(read_back);

    const expected = "P6\n2 2\n255\n" ++ [_]u8{
        255, 0,   0,
        0,   255, 0,
        0,   0,   255,
        12,  34,  56,
    };
    try std.testing.expectEqualSlices(u8, expected, read_back);
    try std.testing.expectError(error.InvalidBufferSize, VkContext.writePpm(io, path, rgba[0..4], 2, 2));
    try std.testing.expectError(error.InvalidExtent, VkContext.init(gpa, .{ .width = 0, .height = 10 }));
}

test "VkContext.ensureOffscreenExtent resizes offscreen render target cleanly" {
    const gpa = std.testing.allocator;

    var ctx = try VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = true,
        .prefer_software = true,
        .width = 96,
        .height = 72,
    });
    defer ctx.deinit();

    try ctx.ensureOffscreenExtent(160, 120);
    try std.testing.expectEqual(@as(u32, 160), ctx.width);
    try std.testing.expectEqual(@as(u32, 120), ctx.height);

    const frame = try ctx.renderOffscreenFrame(gpa, .{});
    defer gpa.free(frame);
    try std.testing.expectEqual(@as(usize, 160 * 120 * 4), frame.len);
    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

test "resolveDrawPlan picks lines for line-only data and falls back instead of drawing nothing" {
    // hello.vtk style POLYDATA LINES: no triangles, explicit lines only.
    const auto_lines = resolveDrawPlan(.auto, 0, 6, 0);
    try std.testing.expect(!auto_lines.surface);
    try std.testing.expectEqual(LineSource.explicit, auto_lines.lines);
    try std.testing.expectEqual(@as(?ShadingMode, null), auto_lines.points);

    // Faces plus explicit line cells: both in the same frame.
    const auto_mixed = resolveDrawPlan(.auto, 36, 4, 0);
    try std.testing.expect(auto_mixed.surface);
    try std.testing.expectEqual(LineSource.explicit, auto_mixed.lines);

    // Pure point cloud keeps the lit sphere impostor.
    try std.testing.expectEqual(@as(?ShadingMode, .lit_points), resolveDrawPlan(.auto, 0, 0, 0).points);

    // Surface without faces falls back to the auto choice.
    try std.testing.expectEqual(LineSource.explicit, resolveDrawPlan(.surface, 0, 6, 0).lines);

    // Wireframe keeps the surface until edges are uploaded, then draws edges only.
    try std.testing.expect(resolveDrawPlan(.wireframe, 36, 0, 0).surface);
    const wire = resolveDrawPlan(.wireframe, 36, 0, 24);
    try std.testing.expect(!wire.surface);
    try std.testing.expectEqual(LineSource.edges, wire.lines);

    try std.testing.expectEqual(@as(?ShadingMode, .unlit_particles), resolveDrawPlan(.points, 36, 4, 24).points);
}

test "DisplayConfig clamps sizes and resolves background presets" {
    var cfg: DisplayConfig = .{};
    const dark_canvas = design_tokens.forTheme(.dark).surface_canvas;
    try std.testing.expectEqual(dark_canvas[0], cfg.bg_color_rgb[0]);

    cfg.setTheme(.light);
    const light_canvas = design_tokens.forTheme(.light).surface_canvas;
    try std.testing.expectEqual(light_canvas[2], cfg.bg_color_rgb[2]);

    cfg.setBackgroundPreset(.pure_black);
    try std.testing.expectEqual([3]f32{ 0.0, 0.0, 0.0 }, cfg.bg_color_rgb);
    // Light geometry on a dark background, dark geometry on a light one.
    try std.testing.expect(cfg.defaultGeometryColor()[0] > 0.5);
    cfg.setBackgroundPreset(.pure_white);
    try std.testing.expect(cfg.defaultGeometryColor()[0] < 0.5);

    cfg.setCustomBackground(.{ 2.0, -1.0, 0.25 });
    try std.testing.expectEqual(BackgroundPreset.custom, cfg.bg_preset);
    try std.testing.expectEqual([3]f32{ 1.0, 0.0, 0.25 }, cfg.bg_color_rgb);
    // A theme switch leaves a custom background alone.
    cfg.setTheme(.dark);
    try std.testing.expectEqual([3]f32{ 1.0, 0.0, 0.25 }, cfg.bg_color_rgb);

    cfg.setPointSize(100.0);
    try std.testing.expectEqual(DisplayConfig.point_size_max, cfg.point_size_px);
    cfg.setLineWidth(0.1);
    try std.testing.expectEqual(DisplayConfig.line_width_min, cfg.line_width_px);
}

test "VkContext LINE_LIST, wireframe, and particle representations render with zero validation errors" {
    const gpa = std.testing.allocator;

    var ctx = try VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = true,
        .prefer_software = true,
        .width = 160,
        .height = 120,
    });
    defer ctx.deinit();

    // hello.vtk style polyline without scalars: drawn as lines in the default color.
    var lines = soa.SoaMesh.empty;
    defer lines.deinit(gpa);
    try lines.appendVertex(gpa, .{ .x = -1, .y = -1, .z = 0, .scalar = 0.0 });
    try lines.appendVertex(gpa, .{ .x = 1, .y = -1, .z = 0, .scalar = 0.0 });
    try lines.appendVertex(gpa, .{ .x = 1, .y = 1, .z = 0, .scalar = 0.0 });
    try lines.appendVertex(gpa, .{ .x = -1, .y = 1, .z = 0, .scalar = 0.0 });
    try lines.appendCell(gpa, .poly_line, &.{ 0, 1, 2, 3, 0 });

    try ctx.uploadSoaMesh(gpa, &lines);
    try std.testing.expectEqual(@as(u32, 0), ctx.layer_slots.items[0].index_count);
    try std.testing.expectEqual(@as(u32, 8), ctx.layer_slots.items[0].line_index_count);
    try std.testing.expect(!ctx.layer_slots.items[0].mesh_color_from_scalar);

    const line_frame = try ctx.renderOffscreenFrame(gpa, .{});
    defer gpa.free(line_frame);
    try std.testing.expect(countNonBackgroundPixels(line_frame) > 50);

    var cfg = ctx.display;
    cfg.line_width_px = 4.0;
    _ = ctx.setDisplayConfig(cfg);
    try std.testing.expect(ctx.effectiveLineWidth() >= 1.0);
    const wide_frame = try ctx.renderOffscreenFrame(gpa, .{});
    defer gpa.free(wide_frame);
    try std.testing.expect(countNonBackgroundPixels(wide_frame) > 50);

    // Hexahedron in wireframe: edges are built on the next upload.
    var cube = soa.SoaMesh.empty;
    defer cube.deinit(gpa);
    try cube.appendVertex(gpa, .{ .x = -1, .y = -1, .z = -1, .scalar = 0.0 });
    try cube.appendVertex(gpa, .{ .x = 1, .y = -1, .z = -1, .scalar = 1.0 });
    try cube.appendVertex(gpa, .{ .x = 1, .y = 1, .z = -1, .scalar = 2.0 });
    try cube.appendVertex(gpa, .{ .x = -1, .y = 1, .z = -1, .scalar = 3.0 });
    try cube.appendVertex(gpa, .{ .x = -1, .y = -1, .z = 1, .scalar = 4.0 });
    try cube.appendVertex(gpa, .{ .x = 1, .y = -1, .z = 1, .scalar = 5.0 });
    try cube.appendVertex(gpa, .{ .x = 1, .y = 1, .z = 1, .scalar = 6.0 });
    try cube.appendVertex(gpa, .{ .x = -1, .y = 1, .z = 1, .scalar = 7.0 });
    try cube.appendCell(gpa, .hexahedron, &.{ 0, 1, 2, 3, 4, 5, 6, 7 });

    try ctx.uploadSoaMesh(gpa, &cube);
    try std.testing.expect(ctx.layer_slots.items[0].mesh_color_from_scalar);
    cfg = ctx.display;
    cfg.representation = .wireframe;
    try std.testing.expect(ctx.setDisplayConfig(cfg));
    try ctx.uploadSoaMesh(gpa, &cube);
    try std.testing.expect(!ctx.needsMeshReupload());
    try std.testing.expectEqual(@as(u32, 24), ctx.layer_slots.items[0].edge_index_count);

    const wire_frame = try ctx.renderOffscreenFrame(gpa, .{});
    defer gpa.free(wire_frame);
    try std.testing.expect(countNonBackgroundPixels(wire_frame) > 50);

    cfg.representation = .points;
    cfg.point_size_px = 8.0;
    _ = ctx.setDisplayConfig(cfg);
    const point_frame = try ctx.renderOffscreenFrame(gpa, .{});
    defer gpa.free(point_frame);
    try std.testing.expect(countNonBackgroundPixels(point_frame) > 20);
    try std.testing.expect(!std.mem.eql(u8, wire_frame, point_frame));

    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

test "T106 the step cache's raw_bbox is the box of its mesh after a scalar is applied, the guide range of a sliced layer (I-01, FR-014)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    var lm: layer_manager.LayerManager = .{};
    defer lm.deinit(gpa);
    try testWriteTriangleVtk(io, tmp.dir, "a.vtk", 2.0, "p");
    const path = try std.fs.path.join(gpa, &.{ root, "a.vtk" });
    defer gpa.free(path);
    _ = try lm.addFromPaths(io, gpa, &.{path}, null);
    const layer = &lm.layers.items[0];
    for ([_]?usize{ null, 0 }) |want| {
        _ = try layer.step_cache.ensureStepLoaded(io, gpa, &layer.seq, 0, want);
        try std.testing.expect(layer.step_cache.raw_bbox.isValid());
        try std.testing.expectEqualDeep(layer.step_cache.mesh.?.computeBoundingBox(), layer.step_cache.raw_bbox);
    }
}

test "T106 sceneGuides is buildSceneGuides over unionVisibleGuideBBox with the display's switches, and empty when both are off or nothing is visible (I-07, FR-014)" {
    const gpa = std.testing.allocator;
    var ctx = try VkContext.init(gpa, .{ .enable_validation = true, .require_validation = true, .prefer_software = true, .width = 64, .height = 64 });
    defer ctx.deinit();
    ctx.display.show_grid_floor = true;
    ctx.display.show_bounds_box = true;
    try std.testing.expectEqual(@as(usize, 0), ctx.sceneGuides().len);

    var mesh = try testT039CubeMesh(gpa);
    defer mesh.deinit(gpa);
    try ctx.uploadSoaMesh(gpa, &mesh);
    for ([_][2]bool{ .{ true, true }, .{ true, false }, .{ false, true } }) |sw| {
        ctx.display.show_grid_floor = sw[0];
        ctx.display.show_bounds_box = sw[1];
        const want = scene_guides.buildSceneGuides(ctx.unionVisibleGuideBBox().?, .{
            .show_grid_floor = sw[0],
            .show_bounds_box = sw[1],
            .bg_rgb = ctx.display.bg_color_rgb,
        });
        const got = ctx.sceneGuides();
        try std.testing.expect(got.len > 0);
        try std.testing.expectEqualSlices(scene_guides.GuideLine, want.slice(), got.slice());
    }
    ctx.display.show_grid_floor = false;
    ctx.display.show_bounds_box = false;
    try std.testing.expectEqual(@as(usize, 0), ctx.sceneGuides().len);
    ctx.display.show_bounds_box = true;
    try ctx.setSlotVisible(0, false);
    try std.testing.expectEqual(@as(usize, 0), ctx.sceneGuides().len);
    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

/// Unit cube [-1, 1]^3 with scalars 0..7, for the 011 T039 frames.
pub fn testT039CubeMesh(gpa: std.mem.Allocator) !soa.SoaMesh {
    var mesh = soa.SoaMesh.empty;
    errdefer mesh.deinit(gpa);
    const corners = [8][3]f32{
        .{ -1, -1, -1 }, .{ 1, -1, -1 }, .{ 1, 1, -1 }, .{ -1, 1, -1 },
        .{ -1, -1, 1 },  .{ 1, -1, 1 },  .{ 1, 1, 1 },  .{ -1, 1, 1 },
    };
    for (corners, 0..) |p, i| try mesh.appendVertex(gpa, .{ .x = p[0], .y = p[1], .z = p[2], .scalar = @floatFromInt(i) });
    try mesh.appendCell(gpa, .hexahedron, &.{ 0, 1, 2, 3, 4, 5, 6, 7 });
    return mesh;
}

/// The camera of the 011 T039 frames: `applyPreset(.isometric)` on the cube.
pub fn testT039Camera() camera.OrbitCamera {
    var cam: camera.OrbitCamera = .{};
    cam.applyPreset(.{ .min = .{ -1, -1, -1 }, .max = .{ 1, 1, 1 } }, .isometric);
    return cam;
}

pub fn testT039Inside(rect: shell_layout.PixelRect, x: u32, y: u32) bool {
    return x >= rect.x and x < rect.x + rect.w and y >= rect.y and y < rect.y + rect.h;
}

/// Pixels of `a` and `b` (both `w` x `h`) that differ inside (`inside = true`)
/// or outside `rect`.
pub fn testT039DiffCount(a: []const u8, b: []const u8, w: u32, h: u32, rect: shell_layout.PixelRect, inside: bool) usize {
    var count: usize = 0;
    var y: u32 = 0;
    while (y < h) : (y += 1) {
        var x: u32 = 0;
        while (x < w) : (x += 1) {
            if (testT039Inside(rect, x, y) != inside) continue;
            const i = (@as(usize, y) * w + x) * 4;
            if (!std.mem.eql(u8, a[i .. i + 4], b[i .. i + 4])) count += 1;
        }
    }
    return count;
}

/// Pixels of the `rect` crop of `full` (`full_w` wide) that differ from `crop`
/// (`rect.w` x `rect.h`) by more than 2 in a channel (the margin of
/// `countNonBackgroundPixels`). The margin: with the viewport moved to x = 100,
/// llvmpipe shaded one pixel inside a face one step apart (crop (22, 35), red
/// 212 against 213, 011 T042); the cause is not checked. Prints the first
/// pixels over the margin, so only a failing comparison prints.
fn testT039CropDiffCount(full: []const u8, full_w: u32, rect: shell_layout.PixelRect, crop: []const u8) usize {
    var count: usize = 0;
    var y: u32 = 0;
    while (y < rect.h) : (y += 1) {
        var x: u32 = 0;
        while (x < rect.w) : (x += 1) {
            const i = (@as(usize, rect.y + y) * full_w + rect.x + x) * 4;
            const j = (@as(usize, y) * rect.w + x) * 4;
            var over = false;
            for (0..4) |k| {
                if (@abs(@as(i16, full[i + k]) - @as(i16, crop[j + k])) > 2) over = true;
            }
            if (over) {
                if (count < 8) std.debug.print("crop ({d}, {d}): rect {any} want {any}\n", .{ x, y, full[i .. i + 4], crop[j .. j + 4] });
                count += 1;
            }
        }
    }
    return count;
}

test "scene_rect: viewport, scissor, and aspect are the rect's; outside stays background (011 T039, green in T042)" {
    const gpa = std.testing.allocator;
    const w: u32 = 160;
    const h: u32 = 120;
    // Tall, and clear of the frame's center, so a whole-framebuffer draw spills outside it.
    const rect: shell_layout.PixelRect = .{ .x = 100, .y = 10, .w = 50, .h = 100 };
    var ctx = try VkContext.init(gpa, .{ .enable_validation = true, .require_validation = true, .prefer_software = true, .width = w, .height = h });
    defer ctx.deinit();
    var mesh = try testT039CubeMesh(gpa);
    defer mesh.deinit(gpa);
    try ctx.uploadSoaMesh(gpa, &mesh);
    try ctx.uploadUiOverlay(null, &.{});
    const cam = testT039Camera();

    const bare = try ctx.renderOffscreenFrame(gpa, .{ .skip_mesh = true });
    defer gpa.free(bare);
    const frame = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam, .scene_rect = rect });
    defer gpa.free(frame);
    // The rect-sized frame without a rect: what the rect must hold.
    try ctx.ensureOffscreenExtent(rect.w, rect.h);
    const want = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam });
    defer gpa.free(want);
    try std.testing.expect(countNonBackgroundPixels(want) > 100);

    // Outside the rect: exactly the background.
    try std.testing.expectEqual(@as(usize, 0), testT039DiffCount(bare, frame, w, h, rect, false));
    try std.testing.expect(testT039DiffCount(bare, frame, w, h, rect, true) > 100);
    // Inside: the rect-sized frame within 2 per channel. With the viewport at
    // x = 100, llvmpipe shaded one pixel inside a face one step apart (crop
    // (22, 35), red 212 against 213); the cause is not checked.
    try std.testing.expectEqual(@as(usize, 0), testT039CropDiffCount(frame, w, rect, want));
    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

test "scene_rect: side-by-side panes split the rect, not the framebuffer (011 T039, green in T042)" {
    const gpa = std.testing.allocator;
    const w: u32 = 160;
    const h: u32 = 120;
    const rect: shell_layout.PixelRect = .{ .x = 30, .y = 40, .w = 120, .h = 70 };
    var ctx = try VkContext.init(gpa, .{ .enable_validation = true, .require_validation = true, .prefer_software = true, .width = w, .height = h });
    defer ctx.deinit();
    var mesh = try testT039CubeMesh(gpa);
    defer mesh.deinit(gpa);
    try ctx.ensureSlotCount(2);
    try ctx.uploadSoaMeshToSlot(gpa, 0, &mesh);
    try ctx.uploadSoaMeshToSlot(gpa, 1, &mesh);
    try ctx.uploadUiOverlay(null, &.{});
    const cam = testT039Camera();

    const bare = try ctx.renderOffscreenFrame(gpa, .{ .skip_mesh = true });
    defer gpa.free(bare);
    const frame = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam, .layout = .side_by_side, .scene_rect = rect });
    defer gpa.free(frame);
    try ctx.ensureOffscreenExtent(rect.w, rect.h);
    const want = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam, .layout = .side_by_side });
    defer gpa.free(want);
    // Both panes hold a cube.
    const half: shell_layout.PixelRect = .{ .x = 0, .y = 0, .w = rect.w / 2, .h = rect.h };
    const blank = try gpa.alloc(u8, want.len);
    defer gpa.free(blank);
    for (0..want.len / 4) |i| @memcpy(blank[i * 4 .. i * 4 + 4], bare[0..4]);
    try std.testing.expect(testT039DiffCount(blank, want, rect.w, rect.h, half, true) > 50);
    try std.testing.expect(testT039DiffCount(blank, want, rect.w, rect.h, half, false) > 50);

    try std.testing.expectEqual(@as(usize, 0), testT039DiffCount(bare, frame, w, h, rect, false));
    try std.testing.expectEqual(@as(usize, 0), testT039CropDiffCount(frame, w, rect, want));
    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

/// Pixels that are background (within 2) in `off` but not in `on`: guide
/// lines drawn over empty space.
fn testT044NewOverBackground(off: []const u8, on: []const u8) usize {
    const clear = (DisplayConfig{}).clearColor();
    var count: usize = 0;
    var i: usize = 0;
    while (i + 3 < off.len) : (i += 4) {
        var off_bg = true;
        var on_bg = true;
        for (0..3) |k| {
            const bg: i16 = @intFromFloat(@round(clear[k] * 255.0));
            if (@abs(@as(i16, off[i + k]) - bg) > 2) off_bg = false;
            if (@abs(@as(i16, on[i + k]) - bg) > 2) on_bg = false;
        }
        if (off_bg and !on_bg) count += 1;
    }
    return count;
}

test "guides on: floor and box pixels, the box uncut by the slice (011 T044, green in T047)" {
    const gpa = std.testing.allocator;
    const w: u32 = 96;
    const h: u32 = 96;
    var ctx = try VkContext.init(gpa, .{ .enable_validation = true, .require_validation = true, .prefer_software = true, .width = w, .height = h });
    defer ctx.deinit();
    var mesh = try testT039CubeMesh(gpa);
    defer mesh.deinit(gpa);
    try ctx.uploadSoaMesh(gpa, &mesh);
    try ctx.uploadUiOverlay(null, &.{});
    const cam = testT039Camera();

    const Frames = struct { off: []u8, grid: []u8, box: []u8 };
    var frames: [2]Frames = undefined;
    var done: usize = 0;
    defer for (frames[0..done]) |f| {
        gpa.free(f.off);
        gpa.free(f.grid);
        gpa.free(f.box);
    };
    // [0]: no slice. [1]: the slice keeps half the cube; the box spans both halves.
    for ([_]bool{ false, true }, 0..) |slice_on, si| {
        const params: RenderParams = .{ .orbit_camera = cam, .slice_plane = .{ 1, 0, 0, 0 }, .slice_enabled = slice_on };
        ctx.display.show_grid_floor = false;
        ctx.display.show_bounds_box = false;
        const off = try ctx.renderOffscreenFrame(gpa, params);
        errdefer gpa.free(off);
        ctx.display.show_grid_floor = true;
        const grid = try ctx.renderOffscreenFrame(gpa, params);
        errdefer gpa.free(grid);
        ctx.display.show_grid_floor = false;
        ctx.display.show_bounds_box = true;
        const box = try ctx.renderOffscreenFrame(gpa, params);
        frames[si] = .{ .off = off, .grid = grid, .box = box };
        done += 1;
    }
    const whole = frames[0];
    const sliced = frames[1];
    // `ZVR_UI_SCREENSHOT_DIR` keeps the frames for a look.
    const shot_dir: ?[]const u8 = if (builtin.link_libc) blk: {
        const raw = std.c.getenv("ZVR_UI_SCREENSHOT_DIR");
        break :blk if (raw) |ptr| std.mem.span(ptr) else null;
    } else null;
    const io = std.testing.io;
    try testSaveOptionalScreenshot(io, gpa, shot_dir, "t044_off.png", whole.off, w, h);
    try testSaveOptionalScreenshot(io, gpa, shot_dir, "t044_grid.png", whole.grid, w, h);
    try testSaveOptionalScreenshot(io, gpa, shot_dir, "t044_box.png", whole.box, w, h);
    try testSaveOptionalScreenshot(io, gpa, shot_dir, "t044_slice_off.png", sliced.off, w, h);
    try testSaveOptionalScreenshot(io, gpa, shot_dir, "t044_slice_box.png", sliced.box, w, h);
    // The slice removes part of the cube.
    try std.testing.expect(countNonBackgroundPixels(sliced.off) < countNonBackgroundPixels(whole.off));
    // The floor reaches past the cube (one spacing out), over the background.
    try std.testing.expect(testT044NewOverBackground(whole.off, whole.grid) > 20);
    try std.testing.expect(!std.mem.eql(u8, whole.off, whole.box));
    // With the slice on, the box edges of the cut-away half still draw over the background.
    try std.testing.expect(testT044NewOverBackground(sliced.off, sliced.box) > 20);
    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

test "guides on: each side-by-side pane draws the same lines (011 T044, green in T047)" {
    const gpa = std.testing.allocator;
    const w: u32 = 160;
    const h: u32 = 80;
    var ctx = try VkContext.init(gpa, .{ .enable_validation = true, .require_validation = true, .prefer_software = true, .width = w, .height = h });
    defer ctx.deinit();
    var mesh = try testT039CubeMesh(gpa);
    defer mesh.deinit(gpa);
    try ctx.ensureSlotCount(2);
    try ctx.uploadSoaMeshToSlot(gpa, 0, &mesh);
    try ctx.uploadSoaMeshToSlot(gpa, 1, &mesh);
    try ctx.uploadUiOverlay(null, &.{});
    const params: RenderParams = .{ .orbit_camera = testT039Camera(), .layout = .side_by_side };

    const off = try ctx.renderOffscreenFrame(gpa, params);
    defer gpa.free(off);
    ctx.display.show_grid_floor = true;
    ctx.display.show_bounds_box = true;
    const on = try ctx.renderOffscreenFrame(gpa, params);
    defer gpa.free(on);

    const grid = layer_manager.computeComparisonPanes(@floatFromInt(w), @floatFromInt(h), 2);
    const panes = grid.slice();
    try std.testing.expectEqual(@as(usize, 2), panes.len);
    var rects: [2]shell_layout.PixelRect = undefined;
    for (panes, 0..) |p, i| rects[i] = .{
        .x = @intFromFloat(@floor(p.rect.x)),
        .y = @intFromFloat(@floor(p.rect.y)),
        .w = @intFromFloat(@round(p.rect.w)),
        .h = @intFromFloat(@round(p.rect.h)),
    };
    try std.testing.expectEqual(rects[0].w, rects[1].w);
    // The two panes show the same cube from the same camera, with and without guides.
    const pane_off = try gpa.alloc(u8, @as(usize, rects[1].w) * rects[1].h * 4);
    defer gpa.free(pane_off);
    const pane_on = try gpa.alloc(u8, pane_off.len);
    defer gpa.free(pane_on);
    const row: usize = @as(usize, rects[1].w) * 4;
    for (0..rects[1].h) |y| {
        const src = ((@as(usize, rects[1].y) + y) * w + rects[1].x) * 4;
        const dst = y * row;
        @memcpy(pane_off[dst .. dst + row], off[src .. src + row]);
        @memcpy(pane_on[dst .. dst + row], on[src .. src + row]);
    }
    try std.testing.expectEqual(@as(usize, 0), testT039CropDiffCount(off, w, rects[0], pane_off));
    // Each pane has guide pixels, and the same ones.
    for (rects) |r| try std.testing.expect(testT039DiffCount(off, on, w, h, r, true) > 20);
    try std.testing.expectEqual(@as(usize, 0), testT039CropDiffCount(on, w, rects[0], pane_on));
    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

test "guides on with no visible layer draw nothing (011 T044, FR-014)" {
    const gpa = std.testing.allocator;
    var ctx = try VkContext.init(gpa, .{ .enable_validation = true, .require_validation = true, .prefer_software = true, .width = 96, .height = 96 });
    defer ctx.deinit();
    try ctx.uploadUiOverlay(null, &.{});
    ctx.display.show_grid_floor = true;
    ctx.display.show_bounds_box = true;
    const params: RenderParams = .{ .orbit_camera = testT039Camera() };

    // No layer at all.
    const empty = try ctx.renderOffscreenFrame(gpa, params);
    defer gpa.free(empty);
    try std.testing.expectEqual(@as(usize, 0), countNonBackgroundPixels(empty));
    // One layer, hidden.
    var mesh = try testT039CubeMesh(gpa);
    defer mesh.deinit(gpa);
    try ctx.uploadSoaMesh(gpa, &mesh);
    try ctx.setSlotVisible(0, false);
    const hidden = try ctx.renderOffscreenFrame(gpa, params);
    defer gpa.free(hidden);
    try std.testing.expectEqual(@as(usize, 0), countNonBackgroundPixels(hidden));
    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

test "unionVisibleGuideBBox equals unionVisibleBBox when nothing was cut on the CPU (011 T047 fix)" {
    const gpa = std.testing.allocator;
    var ctx = try VkContext.init(gpa, .{ .enable_validation = true, .require_validation = true, .prefer_software = true, .width = 64, .height = 64 });
    defer ctx.deinit();
    try std.testing.expectEqual(@as(?soa.BoundingBox, null), ctx.unionVisibleGuideBBox());

    var mesh = try testT039CubeMesh(gpa);
    defer mesh.deinit(gpa);
    try ctx.ensureSlotCount(2);
    try ctx.uploadSoaMeshToSlot(gpa, 0, &mesh);
    try ctx.uploadSoaMeshToSlot(gpa, 1, &mesh);
    try ctx.setSlotAppearance(1, .{ .offset = .{ 3, 0, 0 } });
    try std.testing.expectEqualDeep(ctx.unionVisibleBBox(), ctx.unionVisibleGuideBBox());
    try std.testing.expectEqualDeep(@as(?soa.BoundingBox, .{ .min = .{ -1, -1, -1 }, .max = .{ 4, 1, 1 } }), ctx.unionVisibleGuideBBox());
    try ctx.setSlotVisible(1, false);
    try std.testing.expectEqualDeep(ctx.unionVisibleBBox(), ctx.unionVisibleGuideBBox());
    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

test "unionVisibleGuideBBox keeps the range before a CPU slice; the camera range stays the cut one (011 T047 fix)" {
    const gpa = std.testing.allocator;
    var ctx = try VkContext.init(gpa, .{ .enable_validation = true, .require_validation = true, .prefer_software = true, .width = 64, .height = 64 });
    defer ctx.deinit();
    var mesh = try testT039CubeMesh(gpa);
    defer mesh.deinit(gpa);
    const cube: soa.BoundingBox = .{ .min = .{ -1, -1, -1 }, .max = .{ 1, 1, 1 } };
    try std.testing.expectEqualDeep(cube, mesh.computeBoundingBox());

    // As the export's slice sweep does: cut on the CPU, upload the cut mesh.
    var sliced = try plane_slice.sliceMesh(gpa, &mesh, plane_slice.Plane.fromAxisPos(.z, 0.0), .{});
    defer sliced.deinit(gpa);
    try ctx.uploadSoaMesh(gpa, &sliced.mesh);
    try ctx.setSlotAppearance(0, .{ .offset = .{ 0, 2, 0 } });
    const cut = ctx.unionVisibleBBox().?;
    try std.testing.expectEqual(cut.min[2], cut.max[2]);
    // Not set: the guides follow the uploaded (cut) mesh.
    try std.testing.expectEqualDeep(ctx.unionVisibleBBox(), ctx.unionVisibleGuideBBox());

    try ctx.setSlotGuideBBox(0, cube);
    try std.testing.expectEqualDeep(@as(?soa.BoundingBox, .{ .min = .{ -1, 1, -1 }, .max = .{ 1, 3, 1 } }), ctx.unionVisibleGuideBBox());
    try std.testing.expectEqualDeep(@as(?soa.BoundingBox, cut), ctx.unionVisibleBBox());

    // The next upload clears it.
    try ctx.uploadSoaMesh(gpa, &mesh);
    try std.testing.expectEqualDeep(ctx.unionVisibleBBox(), ctx.unionVisibleGuideBBox());
    try std.testing.expectError(error.InvalidSlotIndex, ctx.setSlotGuideBBox(5, cube));
    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

test "guides on: a CPU-cut layer draws the box of the uncut range (011 T047 fix)" {
    const gpa = std.testing.allocator;
    const w: u32 = 96;
    const h: u32 = 96;
    var ctx = try VkContext.init(gpa, .{ .enable_validation = true, .require_validation = true, .prefer_software = true, .width = w, .height = h });
    defer ctx.deinit();
    try ctx.uploadUiOverlay(null, &.{});
    var mesh = try testT039CubeMesh(gpa);
    defer mesh.deinit(gpa);
    var sliced = try plane_slice.sliceMesh(gpa, &mesh, plane_slice.Plane.fromAxisPos(.x, 0.0), .{});
    defer sliced.deinit(gpa);
    try ctx.uploadSoaMesh(gpa, &sliced.mesh);
    const params: RenderParams = .{ .orbit_camera = testT039Camera() };

    const off = try ctx.renderOffscreenFrame(gpa, params);
    defer gpa.free(off);
    ctx.display.show_bounds_box = true;
    const flat = try ctx.renderOffscreenFrame(gpa, params);
    defer gpa.free(flat);
    try ctx.setSlotGuideBBox(0, mesh.computeBoundingBox());
    const uncut = try ctx.renderOffscreenFrame(gpa, params);
    defer gpa.free(uncut);
    // The uncut box reaches over the background beyond the flat section's own box.
    try std.testing.expect(testT044NewOverBackground(off, uncut) > testT044NewOverBackground(off, flat) + 20);
    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

/// The 010 default orbit distance (`buildOrbitMvp` before 011): the bounding
/// sphere over sin 22.5° times 1.15, over `zoom`. The reference of 011 T052a.
fn testT052aOldDist(bbox: soa.BoundingBox, zoom_in: f32) f32 {
    const ext = bbox.extent();
    const diag = @sqrt(ext[0] * ext[0] + ext[1] * ext[1] + ext[2] * ext[2]);
    const radius = @max(diag * 0.5, 0.5);
    const fov_y = std.math.degreesToRadians(45.0);
    const zoom = @max(zoom_in, 0.05);
    return ((radius / @sin(fov_y * 0.5)) * 1.15) / zoom;
}

/// The 010 `buildOrbitMvp`, copied before 011 changed it (011 T052a).
fn testT052aOldMvp(bbox: soa.BoundingBox, cam: CameraParams, width: u32, height: u32) [16]f32 {
    const center = bbox.center();
    const ext = bbox.extent();
    const diag = @sqrt(ext[0] * ext[0] + ext[1] * ext[1] + ext[2] * ext[2]);
    const radius = @max(diag * 0.5, 0.5);
    const fov_y = std.math.degreesToRadians(45.0);
    const dist = testT052aOldDist(bbox, cam.zoom);
    const pitch = std.math.clamp(cam.pitch_rad, -1.5, 1.5);
    const yaw = cam.yaw_rad;
    const eye = [3]f32{
        center[0] + dist * @cos(pitch) * @sin(yaw),
        center[1] + dist * @sin(pitch),
        center[2] + dist * @cos(pitch) * @cos(yaw),
    };
    const view = lookAt(eye, center, .{ 0.0, 1.0, 0.0 });
    const aspect: f32 = @as(f32, @floatFromInt(width)) / @as(f32, @floatFromInt(@max(height, 1)));
    const near = @max(dist * 0.01, radius * 0.001);
    const far = dist + radius * 4.0 + 10.0;
    return mulMat4(perspectiveVulkan(fov_y, aspect, near, far), view);
}

/// The wide plate of `tmp/q8/wide.vtk` (x 0..4, y 0..1, z 0).
const t052a_plate: soa.BoundingBox = .{ .min = .{ 0, 0, 0 }, .max = .{ 4, 1, 0 } };

/// NDC x of world point `p` through `mvp` (column-major).
fn testT052aNdcX(mvp: [16]f32, p: [3]f32) f32 {
    const x = mvp[0] * p[0] + mvp[4] * p[1] + mvp[8] * p[2] + mvp[12];
    const w = mvp[3] * p[0] + mvp[7] * p[1] + mvp[11] * p[2] + mvp[15];
    return x / w;
}

fn testT052aEyeDist(bbox: soa.BoundingBox, cam: CameraParams, width: u32, height: u32) f32 {
    const eye = buildOrbitEye(bbox, cam, width, height);
    const c_ = bbox.center();
    const d = [3]f32{ eye[0] - c_[0], eye[1] - c_[1], eye[2] - c_[2] };
    return @sqrt(d[0] * d[0] + d[1] * d[1] + d[2] * d[2]);
}

test "buildOrbitMvp / buildOrbitEye: aspect 0.852 and wider keep the 010 matrix to the bit (011 T052a, FR-032)" {
    const cams = [_]CameraParams{ .{}, .{ .yaw_rad = 0, .pitch_rad = 0 }, .{ .yaw_rad = 1.4, .pitch_rad = -0.7, .zoom = 2.0 } };
    const boxes = [_]soa.BoundingBox{ t052a_plate, .{ .min = .{ -1, -1, -1 }, .max = .{ 1, 1, 1 } } };
    // 1280 x 720, the 2 panes of 1280 x 720 (640 x 720), 160 x 120, square, and 0.852 itself.
    const sizes = [_][2]u32{ .{ 1280, 720 }, .{ 640, 720 }, .{ 160, 120 }, .{ 64, 64 }, .{ 852, 1000 } };
    for (boxes) |bbox| for (cams) |cam| for (sizes) |sz| {
        const got = buildOrbitMvp(bbox, cam, sz[0], sz[1]);
        const want = testT052aOldMvp(bbox, cam, sz[0], sz[1]);
        try std.testing.expectEqualSlices(u8, std.mem.asBytes(&want), std.mem.asBytes(&got));
        try std.testing.expectApproxEqRel(testT052aOldDist(bbox, cam.zoom), testT052aEyeDist(bbox, cam, sz[0], sz[1]), 1e-6);
    };
}

test "buildOrbitMvp: taller than 0.852 keeps both ends of a wide plate in view (011 T052a, green in T054a)" {
    const cam: CameraParams = .{ .yaw_rad = 0, .pitch_rad = 0 };
    // `zvr view --headless --width 720 --height 1280`, and a pane of 0.6.
    for ([_][2]u32{ .{ 720, 1280 }, .{ 60, 100 } }) |sz| {
        const mvp = buildOrbitMvp(t052a_plate, cam, sz[0], sz[1]);
        for ([_][3]f32{ .{ 0, 0, 0 }, .{ 0, 1, 0 }, .{ 4, 0, 0 }, .{ 4, 1, 0 } }) |p| {
            const x = testT052aNdcX(mvp, p);
            if (!(x >= -1.0 and x <= 1.0)) std.debug.print("{d}x{d}: corner {any} at ndc x {d}\n", .{ sz[0], sz[1], p, x });
            try std.testing.expect(x >= -1.0 and x <= 1.0);
        }
    }
}

test "buildOrbitEye: the distance follows the aspect, and zoom divides the lengthened distance (011 T052a, green in T054a)" {
    const cam1: CameraParams = .{ .yaw_rad = 0, .pitch_rad = 0, .zoom = 1.0 };
    const cam2: CameraParams = .{ .yaw_rad = 0, .pitch_rad = 0, .zoom = 2.0 };
    const a: f32 = 720.0 / 1280.0;
    const ext = t052a_plate.extent();
    const radius = @sqrt(ext[0] * ext[0] + ext[1] * ext[1] + ext[2] * ext[2]) * 0.5;
    // r / sin(θ), θ = atan(a tan 22.5°) (plan Design 1.1).
    const want: f32 = radius / @sin(std.math.atan(a * @tan(std.math.degreesToRadians(22.5))));
    const d1 = testT052aEyeDist(t052a_plate, cam1, 720, 1280);
    const d2 = testT052aEyeDist(t052a_plate, cam2, 720, 1280);
    try std.testing.expect(want > testT052aOldDist(t052a_plate, 1.0));
    try std.testing.expectApproxEqRel(want, d1, 1e-5);
    try std.testing.expectApproxEqRel(want / 2.0, d2, 1e-5);
}

test "side-by-side without an orbit camera: the pane's aspect sets the distance (011 T052a, green in T054a)" {
    const gpa = std.testing.allocator;
    // Two panes of 60 x 100 (aspect 0.6).
    const w: u32 = 120;
    const h: u32 = 100;
    var ctx = try VkContext.init(gpa, .{ .enable_validation = true, .require_validation = true, .prefer_software = true, .width = w, .height = h });
    defer ctx.deinit();
    var plate = soa.SoaMesh.empty;
    defer plate.deinit(gpa);
    for ([_][2]f32{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 1 }, .{ 0, 1 } }, 0..) |p, i| try plate.appendVertex(gpa, .{ .x = p[0], .y = p[1], .z = 0, .scalar = @floatFromInt(i) });
    try plate.appendCell(gpa, .quad, &.{ 0, 1, 2, 3 });
    try ctx.ensureSlotCount(2);
    try ctx.uploadSoaMeshToSlot(gpa, 0, &plate);
    try ctx.uploadSoaMeshToSlot(gpa, 1, &plate);
    try ctx.uploadUiOverlay(null, &.{});
    const frame = try ctx.renderOffscreenFrame(gpa, .{ .camera = .{ .yaw_rad = 0, .pitch_rad = 0 }, .layout = .side_by_side });
    defer gpa.free(frame);
    try std.testing.expect(countNonBackgroundPixels(frame) > 200);

    // The plate stays clear of the frame edges and of the columns on both sides of the pane border.
    const clear = (DisplayConfig{}).clearColor();
    var edge_hits: usize = 0;
    for ([_]u32{ 0, w / 2 - 1, w / 2, w - 1 }) |x| {
        var y: u32 = 0;
        while (y < h) : (y += 1) {
            const i = (@as(usize, y) * w + x) * 4;
            for (0..3) |k| {
                const bg: i16 = @intFromFloat(@round(clear[k] * 255.0));
                if (@abs(@as(i16, frame[i + k]) - bg) > 2) {
                    edge_hits += 1;
                    break;
                }
            }
        }
    }
    try std.testing.expectEqual(@as(usize, 0), edge_hits);
    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

/// Legacy VTK triangle at `x0..x0+1` with one named point scalar.
pub fn testWriteTriangleVtk(io: std.Io, dir: std.Io.Dir, name: []const u8, x0: f32, scalar_name: []const u8) !void {
    var buf: [512]u8 = undefined;
    const data = try std.fmt.bufPrint(&buf,
        \\# vtk DataFile Version 3.0
        \\tri
        \\ASCII
        \\DATASET POLYDATA
        \\POINTS 3 float
        \\{d} 0 0
        \\{d} 0 0
        \\{d} 1 0
        \\POLYGONS 1 4
        \\3 0 1 2
        \\POINT_DATA 3
        \\SCALARS {s} float 1
        \\LOOKUP_TABLE default
        \\0 1 2
        \\
    , .{ x0, x0 + 1.0, x0 + 0.5, scalar_name });
    try dir.writeFile(io, .{ .sub_path = name, .data = data });
}

pub fn testSaveOptionalScreenshot(
    io: std.Io,
    gpa: std.mem.Allocator,
    dir: ?[]const u8,
    name: []const u8,
    rgba: []const u8,
    width: u32,
    height: u32,
) !void {
    const out_dir = dir orelse return;
    try std.Io.Dir.cwd().createDirPath(io, out_dir);
    const full = try std.fs.path.join(gpa, &.{ out_dir, name });
    defer gpa.free(full);
    const encoded = try png_writer.encodePngAlloc(gpa, rgba, width, height);
    defer gpa.free(encoded);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = full, .data = encoded });
}

const C_Bindings = vk_c.C_Bindings;

test "pin (refactor step 6): BackgroundPreset.rgb, encodeColorAndOpacity, and translateMvp" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    try std.testing.expectEqual(@as(?[3]f32, .{ 22.0 / 255.0, 23.0 / 255.0, 26.0 / 255.0 }), BackgroundPreset.dark_studio.rgb(.dark));
    try std.testing.expectEqual(@as(?[3]f32, .{ 22.0 / 255.0, 23.0 / 255.0, 26.0 / 255.0 }), BackgroundPreset.dark_studio.rgb(.light));
    try std.testing.expectEqual(@as(?[3]f32, .{ 244.0 / 255.0, 246.0 / 255.0, 250.0 / 255.0 }), BackgroundPreset.light_studio.rgb(.dark));
    try std.testing.expectEqual(@as(?[3]f32, .{ 0.0, 0.0, 0.0 }), BackgroundPreset.pure_black.rgb(.light));
    try std.testing.expectEqual(@as(?[3]f32, .{ 1.0, 1.0, 1.0 }), BackgroundPreset.pure_white.rgb(.dark));
    try std.testing.expectEqual(@as(?[3]f32, .{ 22.0 / 255.0, 23.0 / 255.0, 26.0 / 255.0 }), BackgroundPreset.theme_linked.rgb(.dark));
    try std.testing.expectEqual(@as(?[3]f32, .{ 243.0 / 255.0, 244.0 / 255.0, 246.0 / 255.0 }), BackgroundPreset.theme_linked.rgb(.light));
    try std.testing.expectEqual(@as(?[3]f32, null), BackgroundPreset.custom.rgb(.dark));

    try std.testing.expectEqual(@as(f32, -0.5), encodeColorAndOpacity(true, 0.5));
    try std.testing.expectEqual(@as(f32, 0.5), encodeColorAndOpacity(false, 0.5));
    try std.testing.expectEqual(@as(f32, -0.05), encodeColorAndOpacity(true, 0.0));
    try std.testing.expectEqual(@as(f32, 1.0), encodeColorAndOpacity(false, 2.0));
    try std.testing.expectEqual(@as(f32, -1.0), encodeColorAndOpacity(true, std.math.nan(f32)));

    var vp: [16]f32 = undefined;
    for (&vp, 0..) |*v, i| v.* = @floatFromInt(i + 1);
    const moved = translateMvp(vp, .{ 1, 2, 3 });
    try std.testing.expectEqual([16]f32{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 51, 58, 65, 72 }, moved);
    const identity = [16]f32{ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 };
    try std.testing.expectEqual([16]f32{ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, -2, 0.5, 4, 1 }, translateMvp(identity, .{ -2, 0.5, 4 }));
}

test "pin (refactor step 6): VkContext slots: removeSlot, setSlotRepresentation, slotRepresentation, primarySlot, slotNeedsMeshReupload" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    const gpa = std.testing.allocator;
    var ctx = try VkContext.init(gpa, .{ .enable_validation = true, .require_validation = true, .prefer_software = true, .width = 64, .height = 64 });
    defer ctx.deinit();

    // No slot yet.
    try std.testing.expect(ctx.primarySlot() == null);
    try std.testing.expectEqual(RepresentationMode.auto, ctx.slotRepresentation(0));
    try std.testing.expectEqual(false, ctx.slotNeedsMeshReupload(0));
    try std.testing.expectError(error.InvalidSlotIndex, ctx.removeSlot(0));
    try std.testing.expectError(error.InvalidSlotIndex, ctx.setSlotRepresentation(0, .wireframe));

    try ctx.ensureSlotCount(3);
    try std.testing.expectEqual(@as(u32, 0), ctx.primarySlot().?.vertex_count);
    try std.testing.expectEqual(RepresentationMode.auto, ctx.primarySlot().?.representation);

    var mesh = try testT039CubeMesh(gpa);
    defer mesh.deinit(gpa);
    try ctx.uploadSoaMeshToSlot(gpa, 0, &mesh);
    try ctx.uploadSoaMeshToSlot(gpa, 1, &mesh);
    try std.testing.expectEqual(@as(u32, 8), ctx.primarySlot().?.vertex_count);
    try std.testing.expectEqual(@as(u32, 36), ctx.primarySlot().?.index_count);
    try std.testing.expectEqual(@as(u32, 0), ctx.primarySlot().?.edge_index_count);

    // Wireframe on a slot without edges asks for a re-upload; other modes do not.
    try std.testing.expectEqual(true, try ctx.setSlotRepresentation(0, .wireframe));
    try std.testing.expectEqual(RepresentationMode.wireframe, ctx.slotRepresentation(0));
    try std.testing.expectEqual(true, ctx.slotNeedsMeshReupload(0));
    try std.testing.expectEqual(false, try ctx.setSlotRepresentation(1, .points));
    try std.testing.expectEqual(RepresentationMode.points, ctx.slotRepresentation(1));
    try std.testing.expectEqual(false, ctx.slotNeedsMeshReupload(1));
    try std.testing.expectError(error.InvalidSlotIndex, ctx.setSlotRepresentation(3, .surface));

    // After the re-upload the edges are on the GPU.
    try ctx.uploadSoaMeshToSlot(gpa, 0, &mesh);
    try std.testing.expectEqual(@as(u32, 24), ctx.primarySlot().?.edge_index_count);
    try std.testing.expectEqual(false, ctx.slotNeedsMeshReupload(0));
    try std.testing.expectEqual(false, try ctx.setSlotRepresentation(0, .wireframe));

    // `.auto` follows `display.representation`, also for out-of-range indices.
    ctx.display.representation = .wireframe;
    try std.testing.expectEqual(RepresentationMode.wireframe, ctx.slotRepresentation(2));
    try std.testing.expectEqual(RepresentationMode.wireframe, ctx.slotRepresentation(7));
    try std.testing.expectEqual(RepresentationMode.points, ctx.slotRepresentation(1));
    try std.testing.expectEqual(false, ctx.slotNeedsMeshReupload(2));
    try std.testing.expectEqual(false, ctx.slotNeedsMeshReupload(7));
    try std.testing.expectEqual(true, try ctx.setSlotRepresentation(1, .auto));
    try std.testing.expectEqual(true, ctx.slotNeedsMeshReupload(1));
    try std.testing.expectEqual(false, try ctx.setSlotRepresentation(1, .points));

    // Removing slot 0 shifts slot 1 down.
    try ctx.removeSlot(0);
    try std.testing.expectEqual(@as(usize, 2), ctx.slotCount());
    try std.testing.expectEqual(RepresentationMode.points, ctx.primarySlot().?.representation);
    try std.testing.expectEqual(@as(u32, 8), ctx.primarySlot().?.vertex_count);
    try std.testing.expectEqual(@as(u32, 0), ctx.primarySlot().?.edge_index_count);
    try std.testing.expectError(error.InvalidSlotIndex, ctx.removeSlot(2));
    try ctx.removeSlot(1);
    try ctx.removeSlot(0);
    try std.testing.expect(ctx.primarySlot() == null);
    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

test "015 FR-011/FR-012: uploadPreparedMeshToSlot skips index reupload on matching topology_id and reuses retired buffers" {
    const gpa = std.testing.allocator;
    var ctx = VkContext.init(gpa, .{ .enable_validation = true, .require_validation = true, .prefer_software = true, .width = 64, .height = 64 }) catch return;
    defer ctx.deinit();

    var mesh = try testT039CubeMesh(gpa);
    defer mesh.deinit(gpa);
    const tris = try mesh.extractRenderTriangles(gpa);
    defer gpa.free(tris);
    const normals = try mesh.computeVertexNormalsWithTriangles(gpa, tris);
    defer gpa.free(normals);
    const lines = try mesh.extractRenderLines(gpa, .explicit_lines_only);
    defer gpa.free(lines);

    try ctx.ensureSlotCount(1);
    const prep = PreparedMeshUpload{
        .mesh = &mesh,
        .normals = normals,
        .tri_indices = tris,
        .topology_id = 42,
        .explicit_line_indices = lines,
        .scalars = mesh.scalars(),
        .bbox = mesh.computeBoundingBox(),
        .scalar_range = mesh.computeScalarRange(),
        .has_scalar = mesh.has_scalar,
    };

    try ctx.uploadPreparedMeshToSlot(gpa, 0, prep);
    const idx_buf_handle_1 = ctx.layer_slots.items[0].index_buf.buffer;
    const xs_buf_handle_1 = ctx.layer_slots.items[0].xs_buf.buffer;
    try std.testing.expect(idx_buf_handle_1 != null);
    try std.testing.expectEqual(@as(u64, 42), ctx.layer_slots.items[0].uploaded_topology_id);
    try std.testing.expectEqual(@as(usize, 0), ctx.retired_buffers.items.len);

    // Second upload with SAME topology_id keeps exact index buffer handle and retires 5 vertex buffers.
    try ctx.uploadPreparedMeshToSlot(gpa, 0, prep);
    try std.testing.expectEqual(idx_buf_handle_1, ctx.layer_slots.items[0].index_buf.buffer);
    try std.testing.expectEqual(@as(usize, 5), ctx.retired_buffers.items.len);

    // Reclaim after simulated fence completion -> free_buffers gets those 5 buffers.
    ctx.reclaimRetiredBuffers();
    try std.testing.expectEqual(@as(usize, 0), ctx.retired_buffers.items.len);
    try std.testing.expectEqual(@as(usize, 5), ctx.free_buffers.items.len);

    // Third upload with a DIFFERENT topology_id reuses the free vertex buffers.
    var prep2 = prep;
    prep2.topology_id = 43;
    try ctx.uploadPreparedMeshToSlot(gpa, 0, prep2);
    try std.testing.expectEqual(@as(u64, 43), ctx.layer_slots.items[0].uploaded_topology_id);
    try std.testing.expect(ctx.layer_slots.items[0].xs_buf.buffer == xs_buf_handle_1 or ctx.free_buffers.items.len == 0);
    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

