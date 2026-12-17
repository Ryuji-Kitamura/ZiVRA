//! Vulkan setup: instance checks, the device, render pass, and pipelines (moved from `src/render/vk_context.zig`
//! in refactor step G3).

const std = @import("std");
const window = @import("platform").window;
const ui_vertex = @import("ui_vertex.zig");
const vk_c = @import("vk_c.zig");

const C_Bindings = vk_c.C_Bindings;
const c = C_Bindings;

pub const vert_spv_bytes align(4) = @embedFile("mesh_vert_spv").*;
pub const frag_spv_bytes align(4) = @embedFile("mesh_frag_spv").*;
pub const ui_vert_spv_bytes align(4) = @embedFile("ui_vert_spv").*;
pub const ui_frag_spv_bytes align(4) = @embedFile("ui_frag_spv").*;
/// Mesh pipelines sharing one layout and shader pair: opaque (`depthWrite = true`)
/// and alpha-blended (`depthWrite = false`, `SRC_ALPHA / ONE_MINUS_SRC_ALPHA`) variants
/// for triangle surfaces, `LINE_LIST` lines, and `POINT_LIST` points.
pub const MeshPipelines = struct {
    tri: c.VkPipeline = null,
    line: c.VkPipeline = null,
    point: c.VkPipeline = null,
    tri_blend: c.VkPipeline = null,
    line_blend: c.VkPipeline = null,
    point_blend: c.VkPipeline = null,

    pub fn destroy(self: *MeshPipelines, device: c.VkDevice) void {
        if (self.tri != null) {
            c.vkDestroyPipeline(device, self.tri, null);
            self.tri = null;
        }
        if (self.line != null) {
            c.vkDestroyPipeline(device, self.line, null);
            self.line = null;
        }
        if (self.point != null) {
            c.vkDestroyPipeline(device, self.point, null);
            self.point = null;
        }
        if (self.tri_blend != null) {
            c.vkDestroyPipeline(device, self.tri_blend, null);
            self.tri_blend = null;
        }
        if (self.line_blend != null) {
            c.vkDestroyPipeline(device, self.line_blend, null);
            self.line_blend = null;
        }
        if (self.point_blend != null) {
            c.vkDestroyPipeline(device, self.point_blend, null);
            self.point_blend = null;
        }
    }
};

pub fn vkCheck(res: c.VkResult) !void {
    if (res != c.VK_SUCCESS) return error.VulkanError;
}

pub fn debugCallback(
    message_severity: c.VkDebugUtilsMessageSeverityFlagBitsEXT,
    _: c.VkDebugUtilsMessageTypeFlagsEXT,
    p_callback_data: ?*const c.VkDebugUtilsMessengerCallbackDataEXT,
    p_user_data: ?*anyopaque,
) callconv(.c) c.VkBool32 {
    const msg: [*:0]const u8 = if (p_callback_data) |d|
        d.pMessage orelse "(no message)"
    else
        "(null callback data)";

    const is_err = (message_severity & c.VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT) != 0;
    const is_warn = (message_severity & c.VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT) != 0;

    if (is_err or is_warn) {
        if (p_user_data) |ptr| {
            const counter: *std.atomic.Value(u32) = @ptrCast(@alignCast(ptr));
            _ = counter.fetchAdd(1, .monotonic);
        }
        if (is_err) {
            std.log.err("Vulkan validation: {s}", .{msg});
        } else {
            std.log.warn("Vulkan validation: {s}", .{msg});
        }
    }
    return c.VK_FALSE;
}

pub fn hasInstanceLayer(gpa: std.mem.Allocator, target: []const u8) !bool {
    var count: u32 = 0;
    try vkCheck(c.vkEnumerateInstanceLayerProperties(&count, null));
    if (count == 0) return false;

    const layers = try gpa.alloc(c.VkLayerProperties, count);
    defer gpa.free(layers);
    try vkCheck(c.vkEnumerateInstanceLayerProperties(&count, layers.ptr));

    for (layers[0..count]) |l| {
        const name = std.mem.sliceTo(&l.layerName, 0);
        if (std.mem.eql(u8, name, target)) return true;
    }
    return false;
}

pub fn hasInstanceExtension(gpa: std.mem.Allocator, layer_name: ?[*:0]const u8, target: [*:0]const u8) !bool {
    var count: u32 = 0;
    try vkCheck(c.vkEnumerateInstanceExtensionProperties(layer_name, &count, null));
    if (count == 0) return false;

    const exts = try gpa.alloc(c.VkExtensionProperties, count);
    defer gpa.free(exts);
    try vkCheck(c.vkEnumerateInstanceExtensionProperties(layer_name, &count, exts.ptr));

    const target_slice = std.mem.sliceTo(target, 0);
    for (exts[0..count]) |e| {
        const name = std.mem.sliceTo(&e.extensionName, 0);
        if (std.mem.eql(u8, name, target_slice)) return true;
    }
    return false;
}

const PickedDevice = struct {
    phys_device: c.VkPhysicalDevice,
    queue_family: u32,
    props: c.VkPhysicalDeviceProperties,
    has_swapchain: bool,
    has_portability_subset: bool,
};

pub fn pickPhysicalDevice(gpa: std.mem.Allocator, instance: c.VkInstance, prefer_software: bool) !PickedDevice {
    var count: u32 = 0;
    try vkCheck(c.vkEnumeratePhysicalDevices(instance, &count, null));
    if (count == 0) return error.NoVulkanDevice;

    const devs = try gpa.alloc(c.VkPhysicalDevice, count);
    defer gpa.free(devs);
    try vkCheck(c.vkEnumeratePhysicalDevices(instance, &count, devs.ptr));

    var best: ?PickedDevice = null;
    var best_score: i32 = -1;

    for (devs[0..count]) |dev| {
        var props: c.VkPhysicalDeviceProperties = undefined;
        c.vkGetPhysicalDeviceProperties(dev, &props);

        var qf_count: u32 = 0;
        c.vkGetPhysicalDeviceQueueFamilyProperties(dev, &qf_count, null);
        if (qf_count == 0) continue;

        const qfs = try gpa.alloc(c.VkQueueFamilyProperties, qf_count);
        defer gpa.free(qfs);
        c.vkGetPhysicalDeviceQueueFamilyProperties(dev, &qf_count, qfs.ptr);

        var gfx_qf: ?u32 = null;
        for (qfs[0..qf_count], 0..) |qf, idx| {
            if ((qf.queueFlags & c.VK_QUEUE_GRAPHICS_BIT) != 0) {
                gfx_qf = @intCast(idx);
                break;
            }
        }
        const qf_idx = gfx_qf orelse continue;

        var ext_count: u32 = 0;
        var has_swapchain = false;
        var has_portability_subset = false;
        if (c.vkEnumerateDeviceExtensionProperties(dev, null, &ext_count, null) == c.VK_SUCCESS and ext_count > 0) {
            const exts = try gpa.alloc(c.VkExtensionProperties, ext_count);
            defer gpa.free(exts);
            if (c.vkEnumerateDeviceExtensionProperties(dev, null, &ext_count, exts.ptr) == c.VK_SUCCESS) {
                const sw_name = std.mem.sliceTo(c.VK_KHR_SWAPCHAIN_EXTENSION_NAME, 0);
                const ps_name = std.mem.sliceTo(window.portability_subset_device_extension, 0);
                for (exts[0..ext_count]) |e| {
                    const name = std.mem.sliceTo(&e.extensionName, 0);
                    if (std.mem.eql(u8, name, sw_name)) has_swapchain = true;
                    if (std.mem.eql(u8, name, ps_name)) has_portability_subset = true;
                }
            }
        }

        var score: i32 = switch (props.deviceType) {
            c.VK_PHYSICAL_DEVICE_TYPE_CPU => if (prefer_software) 1000 else 50,
            c.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU => if (prefer_software) 50 else 1000,
            c.VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU => if (prefer_software) 100 else 500,
            c.VK_PHYSICAL_DEVICE_TYPE_VIRTUAL_GPU => 100,
            else => 10,
        };
        if (prefer_software and props.deviceType == c.VK_PHYSICAL_DEVICE_TYPE_CPU) {
            const name = std.mem.sliceTo(&props.deviceName, 0);
            if (std.mem.indexOf(u8, name, "llvmpipe") != null) score += 100;
        }

        if (score > best_score) {
            best_score = score;
            best = .{
                .phys_device = dev,
                .queue_family = qf_idx,
                .props = props,
                .has_swapchain = has_swapchain,
                .has_portability_subset = has_portability_subset,
            };
        }
    }

    return best orelse error.NoVulkanDevice;
}

pub fn findDepthFormat(phys: c.VkPhysicalDevice) c.VkFormat {
    const candidates = [_]c.VkFormat{
        c.VK_FORMAT_D32_SFLOAT,
        c.VK_FORMAT_D24_UNORM_S8_UINT,
        c.VK_FORMAT_D16_UNORM,
    };
    for (candidates) |fmt| {
        var props: c.VkFormatProperties = undefined;
        c.vkGetPhysicalDeviceFormatProperties(phys, fmt, &props);
        if ((props.optimalTilingFeatures & c.VK_FORMAT_FEATURE_DEPTH_STENCIL_ATTACHMENT_BIT) != 0) {
            return fmt;
        }
    }
    return c.VK_FORMAT_D32_SFLOAT;
}

pub fn findMemoryType(
    phys: c.VkPhysicalDevice,
    type_bits: u32,
    required_props: c.VkMemoryPropertyFlags,
) !u32 {
    var mem_props: c.VkPhysicalDeviceMemoryProperties = undefined;
    c.vkGetPhysicalDeviceMemoryProperties(phys, &mem_props);

    for (0..mem_props.memoryTypeCount) |i| {
        const idx: u5 = @intCast(i);
        const type_ok = (type_bits & (@as(u32, 1) << idx)) != 0;
        const props_ok = (mem_props.memoryTypes[i].propertyFlags & required_props) == required_props;
        if (type_ok and props_ok) return @intCast(i);
    }
    return error.NoSuitableMemoryType;
}

pub fn createRenderPass(
    device: c.VkDevice,
    color_format: c.VkFormat,
    depth_format: c.VkFormat,
    color_final_layout: c.VkImageLayout,
    transfer_src_dep: bool,
) !c.VkRenderPass {
    const attachments = [2]c.VkAttachmentDescription{
        .{
            .flags = 0,
            .format = color_format,
            .samples = c.VK_SAMPLE_COUNT_1_BIT,
            .loadOp = c.VK_ATTACHMENT_LOAD_OP_CLEAR,
            .storeOp = c.VK_ATTACHMENT_STORE_OP_STORE,
            .stencilLoadOp = c.VK_ATTACHMENT_LOAD_OP_DONT_CARE,
            .stencilStoreOp = c.VK_ATTACHMENT_STORE_OP_DONT_CARE,
            .initialLayout = c.VK_IMAGE_LAYOUT_UNDEFINED,
            .finalLayout = color_final_layout,
        },
        .{
            .flags = 0,
            .format = depth_format,
            .samples = c.VK_SAMPLE_COUNT_1_BIT,
            .loadOp = c.VK_ATTACHMENT_LOAD_OP_CLEAR,
            .storeOp = c.VK_ATTACHMENT_STORE_OP_DONT_CARE,
            .stencilLoadOp = c.VK_ATTACHMENT_LOAD_OP_DONT_CARE,
            .stencilStoreOp = c.VK_ATTACHMENT_STORE_OP_DONT_CARE,
            .initialLayout = c.VK_IMAGE_LAYOUT_UNDEFINED,
            .finalLayout = c.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL,
        },
    };

    const color_ref = c.VkAttachmentReference{
        .attachment = 0,
        .layout = c.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
    };
    const depth_ref = c.VkAttachmentReference{
        .attachment = 1,
        .layout = c.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL,
    };

    const subpass = c.VkSubpassDescription{
        .flags = 0,
        .pipelineBindPoint = c.VK_PIPELINE_BIND_POINT_GRAPHICS,
        .inputAttachmentCount = 0,
        .pInputAttachments = null,
        .colorAttachmentCount = 1,
        .pColorAttachments = &color_ref,
        .pResolveAttachments = null,
        .pDepthStencilAttachment = &depth_ref,
        .preserveAttachmentCount = 0,
        .pPreserveAttachments = null,
    };

    const deps = [2]c.VkSubpassDependency{
        .{
            .srcSubpass = c.VK_SUBPASS_EXTERNAL,
            .dstSubpass = 0,
            .srcStageMask = c.VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT |
                c.VK_PIPELINE_STAGE_EARLY_FRAGMENT_TESTS_BIT,
            .dstStageMask = c.VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT |
                c.VK_PIPELINE_STAGE_EARLY_FRAGMENT_TESTS_BIT,
            .srcAccessMask = 0,
            .dstAccessMask = c.VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT |
                c.VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT,
            .dependencyFlags = 0,
        },
        .{
            .srcSubpass = 0,
            .dstSubpass = c.VK_SUBPASS_EXTERNAL,
            .srcStageMask = c.VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT,
            .dstStageMask = c.VK_PIPELINE_STAGE_TRANSFER_BIT,
            .srcAccessMask = c.VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT,
            .dstAccessMask = c.VK_ACCESS_TRANSFER_READ_BIT,
            .dependencyFlags = 0,
        },
    };

    const rp_ci = c.VkRenderPassCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_RENDER_PASS_CREATE_INFO,
        .pNext = null,
        .flags = 0,
        .attachmentCount = 2,
        .pAttachments = &attachments,
        .subpassCount = 1,
        .pSubpasses = &subpass,
        .dependencyCount = if (transfer_src_dep) 2 else 1,
        .pDependencies = &deps,
    };

    var rp: c.VkRenderPass = null;
    try vkCheck(c.vkCreateRenderPass(device, &rp_ci, null, &rp));
    return rp;
}

fn createShaderModule(device: c.VkDevice, bytes: []const u8) !c.VkShaderModule {
    const ci = c.VkShaderModuleCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO,
        .pNext = null,
        .flags = 0,
        .codeSize = bytes.len,
        .pCode = @ptrCast(@alignCast(bytes.ptr)),
    };
    var mod: c.VkShaderModule = null;
    try vkCheck(c.vkCreateShaderModule(device, &ci, null, &mod));
    return mod;
}

pub fn createMeshPipelines(
    device: c.VkDevice,
    layout: c.VkPipelineLayout,
    render_pass: c.VkRenderPass,
) !MeshPipelines {
    const vert_mod = try createShaderModule(device, &vert_spv_bytes);
    defer c.vkDestroyShaderModule(device, vert_mod, null);
    const frag_mod = try createShaderModule(device, &frag_spv_bytes);
    defer c.vkDestroyShaderModule(device, frag_mod, null);

    const stages = [2]c.VkPipelineShaderStageCreateInfo{
        .{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
            .pNext = null,
            .flags = 0,
            .stage = c.VK_SHADER_STAGE_VERTEX_BIT,
            .module = vert_mod,
            .pName = "main",
            .pSpecializationInfo = null,
        },
        .{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
            .pNext = null,
            .flags = 0,
            .stage = c.VK_SHADER_STAGE_FRAGMENT_BIT,
            .module = frag_mod,
            .pName = "main",
            .pSpecializationInfo = null,
        },
    };

    const bindings = [5]c.VkVertexInputBindingDescription{
        .{ .binding = 0, .stride = @sizeOf(f32), .inputRate = c.VK_VERTEX_INPUT_RATE_VERTEX },
        .{ .binding = 1, .stride = @sizeOf(f32), .inputRate = c.VK_VERTEX_INPUT_RATE_VERTEX },
        .{ .binding = 2, .stride = @sizeOf(f32), .inputRate = c.VK_VERTEX_INPUT_RATE_VERTEX },
        .{ .binding = 3, .stride = @sizeOf(f32), .inputRate = c.VK_VERTEX_INPUT_RATE_VERTEX },
        .{ .binding = 4, .stride = @sizeOf([3]f32), .inputRate = c.VK_VERTEX_INPUT_RATE_VERTEX },
    };
    const attributes = [5]c.VkVertexInputAttributeDescription{
        .{ .location = 0, .binding = 0, .format = c.VK_FORMAT_R32_SFLOAT, .offset = 0 },
        .{ .location = 1, .binding = 1, .format = c.VK_FORMAT_R32_SFLOAT, .offset = 0 },
        .{ .location = 2, .binding = 2, .format = c.VK_FORMAT_R32_SFLOAT, .offset = 0 },
        .{ .location = 3, .binding = 3, .format = c.VK_FORMAT_R32_SFLOAT, .offset = 0 },
        .{ .location = 4, .binding = 4, .format = c.VK_FORMAT_R32G32B32_SFLOAT, .offset = 0 },
    };
    const vertex_input = c.VkPipelineVertexInputStateCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO,
        .pNext = null,
        .flags = 0,
        .vertexBindingDescriptionCount = 5,
        .pVertexBindingDescriptions = &bindings,
        .vertexAttributeDescriptionCount = 5,
        .pVertexAttributeDescriptions = &attributes,
    };

    const ia_tri = c.VkPipelineInputAssemblyStateCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO,
        .pNext = null,
        .flags = 0,
        .topology = c.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST,
        .primitiveRestartEnable = c.VK_FALSE,
    };
    const ia_line = c.VkPipelineInputAssemblyStateCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO,
        .pNext = null,
        .flags = 0,
        .topology = c.VK_PRIMITIVE_TOPOLOGY_LINE_LIST,
        .primitiveRestartEnable = c.VK_FALSE,
    };
    const ia_point = c.VkPipelineInputAssemblyStateCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO,
        .pNext = null,
        .flags = 0,
        .topology = c.VK_PRIMITIVE_TOPOLOGY_POINT_LIST,
        .primitiveRestartEnable = c.VK_FALSE,
    };

    const vp_state = c.VkPipelineViewportStateCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO,
        .pNext = null,
        .flags = 0,
        .viewportCount = 1,
        .pViewports = null,
        .scissorCount = 1,
        .pScissors = null,
    };

    const raster = c.VkPipelineRasterizationStateCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO,
        .pNext = null,
        .flags = 0,
        .depthClampEnable = c.VK_FALSE,
        .rasterizerDiscardEnable = c.VK_FALSE,
        .polygonMode = c.VK_POLYGON_MODE_FILL,
        .cullMode = c.VK_CULL_MODE_NONE,
        .frontFace = c.VK_FRONT_FACE_COUNTER_CLOCKWISE,
        .depthBiasEnable = c.VK_FALSE,
        .depthBiasConstantFactor = 0.0,
        .depthBiasClamp = 0.0,
        .depthBiasSlopeFactor = 0.0,
        .lineWidth = 1.0,
    };

    const multisample = c.VkPipelineMultisampleStateCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO,
        .pNext = null,
        .flags = 0,
        .rasterizationSamples = c.VK_SAMPLE_COUNT_1_BIT,
        .sampleShadingEnable = c.VK_FALSE,
        .minSampleShading = 1.0,
        .pSampleMask = null,
        .alphaToCoverageEnable = c.VK_FALSE,
        .alphaToOneEnable = c.VK_FALSE,
    };

    const depth_stencil = c.VkPipelineDepthStencilStateCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_PIPELINE_DEPTH_STENCIL_STATE_CREATE_INFO,
        .pNext = null,
        .flags = 0,
        .depthTestEnable = c.VK_TRUE,
        .depthWriteEnable = c.VK_TRUE,
        .depthCompareOp = c.VK_COMPARE_OP_LESS_OR_EQUAL,
        .depthBoundsTestEnable = c.VK_FALSE,
        .stencilTestEnable = c.VK_FALSE,
        .front = std.mem.zeroes(c.VkStencilOpState),
        .back = std.mem.zeroes(c.VkStencilOpState),
        .minDepthBounds = 0.0,
        .maxDepthBounds = 1.0,
    };

    const blend_att = c.VkPipelineColorBlendAttachmentState{
        .blendEnable = c.VK_FALSE,
        .srcColorBlendFactor = c.VK_BLEND_FACTOR_ONE,
        .dstColorBlendFactor = c.VK_BLEND_FACTOR_ZERO,
        .colorBlendOp = c.VK_BLEND_OP_ADD,
        .srcAlphaBlendFactor = c.VK_BLEND_FACTOR_ONE,
        .dstAlphaBlendFactor = c.VK_BLEND_FACTOR_ZERO,
        .alphaBlendOp = c.VK_BLEND_OP_ADD,
        .colorWriteMask = c.VK_COLOR_COMPONENT_R_BIT |
            c.VK_COLOR_COMPONENT_G_BIT |
            c.VK_COLOR_COMPONENT_B_BIT |
            c.VK_COLOR_COMPONENT_A_BIT,
    };
    const blend = c.VkPipelineColorBlendStateCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO,
        .pNext = null,
        .flags = 0,
        .logicOpEnable = c.VK_FALSE,
        .logicOp = c.VK_LOGIC_OP_COPY,
        .attachmentCount = 1,
        .pAttachments = &blend_att,
        .blendConstants = .{ 0.0, 0.0, 0.0, 0.0 },
    };

    const dyn_states = [2]c.VkDynamicState{
        c.VK_DYNAMIC_STATE_VIEWPORT,
        c.VK_DYNAMIC_STATE_SCISSOR,
    };
    const dyn_ci = c.VkPipelineDynamicStateCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_PIPELINE_DYNAMIC_STATE_CREATE_INFO,
        .pNext = null,
        .flags = 0,
        .dynamicStateCount = 2,
        .pDynamicStates = &dyn_states,
    };
    // The line pipeline sets its width per draw (`VkContext.effectiveLineWidth`).
    const line_dyn_states = [3]c.VkDynamicState{
        c.VK_DYNAMIC_STATE_VIEWPORT,
        c.VK_DYNAMIC_STATE_SCISSOR,
        c.VK_DYNAMIC_STATE_LINE_WIDTH,
    };
    const line_dyn_ci = c.VkPipelineDynamicStateCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_PIPELINE_DYNAMIC_STATE_CREATE_INFO,
        .pNext = null,
        .flags = 0,
        .dynamicStateCount = 3,
        .pDynamicStates = &line_dyn_states,
    };

    var depth_stencil_blend = depth_stencil;
    depth_stencil_blend.depthWriteEnable = c.VK_FALSE;

    const blend_att_alpha = c.VkPipelineColorBlendAttachmentState{
        .blendEnable = c.VK_TRUE,
        .srcColorBlendFactor = c.VK_BLEND_FACTOR_SRC_ALPHA,
        .dstColorBlendFactor = c.VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA,
        .colorBlendOp = c.VK_BLEND_OP_ADD,
        .srcAlphaBlendFactor = c.VK_BLEND_FACTOR_ONE,
        .dstAlphaBlendFactor = c.VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA,
        .alphaBlendOp = c.VK_BLEND_OP_ADD,
        .colorWriteMask = c.VK_COLOR_COMPONENT_R_BIT |
            c.VK_COLOR_COMPONENT_G_BIT |
            c.VK_COLOR_COMPONENT_B_BIT |
            c.VK_COLOR_COMPONENT_A_BIT,
    };
    const blend_alpha = c.VkPipelineColorBlendStateCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO,
        .pNext = null,
        .flags = 0,
        .logicOpEnable = c.VK_FALSE,
        .logicOp = c.VK_LOGIC_OP_COPY,
        .attachmentCount = 1,
        .pAttachments = &blend_att_alpha,
        .blendConstants = .{ 0.0, 0.0, 0.0, 0.0 },
    };

    const infos = [6]c.VkGraphicsPipelineCreateInfo{
        .{
            .sType = c.VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO,
            .pNext = null,
            .flags = 0,
            .stageCount = 2,
            .pStages = &stages,
            .pVertexInputState = &vertex_input,
            .pInputAssemblyState = &ia_tri,
            .pTessellationState = null,
            .pViewportState = &vp_state,
            .pRasterizationState = &raster,
            .pMultisampleState = &multisample,
            .pDepthStencilState = &depth_stencil,
            .pColorBlendState = &blend,
            .pDynamicState = &dyn_ci,
            .layout = layout,
            .renderPass = render_pass,
            .subpass = 0,
            .basePipelineHandle = null,
            .basePipelineIndex = -1,
        },
        .{
            .sType = c.VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO,
            .pNext = null,
            .flags = 0,
            .stageCount = 2,
            .pStages = &stages,
            .pVertexInputState = &vertex_input,
            .pInputAssemblyState = &ia_line,
            .pTessellationState = null,
            .pViewportState = &vp_state,
            .pRasterizationState = &raster,
            .pMultisampleState = &multisample,
            .pDepthStencilState = &depth_stencil,
            .pColorBlendState = &blend,
            .pDynamicState = &line_dyn_ci,
            .layout = layout,
            .renderPass = render_pass,
            .subpass = 0,
            .basePipelineHandle = null,
            .basePipelineIndex = -1,
        },
        .{
            .sType = c.VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO,
            .pNext = null,
            .flags = 0,
            .stageCount = 2,
            .pStages = &stages,
            .pVertexInputState = &vertex_input,
            .pInputAssemblyState = &ia_point,
            .pTessellationState = null,
            .pViewportState = &vp_state,
            .pRasterizationState = &raster,
            .pMultisampleState = &multisample,
            .pDepthStencilState = &depth_stencil,
            .pColorBlendState = &blend,
            .pDynamicState = &dyn_ci,
            .layout = layout,
            .renderPass = render_pass,
            .subpass = 0,
            .basePipelineHandle = null,
            .basePipelineIndex = -1,
        },
        .{
            .sType = c.VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO,
            .pNext = null,
            .flags = 0,
            .stageCount = 2,
            .pStages = &stages,
            .pVertexInputState = &vertex_input,
            .pInputAssemblyState = &ia_tri,
            .pTessellationState = null,
            .pViewportState = &vp_state,
            .pRasterizationState = &raster,
            .pMultisampleState = &multisample,
            .pDepthStencilState = &depth_stencil_blend,
            .pColorBlendState = &blend_alpha,
            .pDynamicState = &dyn_ci,
            .layout = layout,
            .renderPass = render_pass,
            .subpass = 0,
            .basePipelineHandle = null,
            .basePipelineIndex = -1,
        },
        .{
            .sType = c.VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO,
            .pNext = null,
            .flags = 0,
            .stageCount = 2,
            .pStages = &stages,
            .pVertexInputState = &vertex_input,
            .pInputAssemblyState = &ia_line,
            .pTessellationState = null,
            .pViewportState = &vp_state,
            .pRasterizationState = &raster,
            .pMultisampleState = &multisample,
            .pDepthStencilState = &depth_stencil_blend,
            .pColorBlendState = &blend_alpha,
            .pDynamicState = &line_dyn_ci,
            .layout = layout,
            .renderPass = render_pass,
            .subpass = 0,
            .basePipelineHandle = null,
            .basePipelineIndex = -1,
        },
        .{
            .sType = c.VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO,
            .pNext = null,
            .flags = 0,
            .stageCount = 2,
            .pStages = &stages,
            .pVertexInputState = &vertex_input,
            .pInputAssemblyState = &ia_point,
            .pTessellationState = null,
            .pViewportState = &vp_state,
            .pRasterizationState = &raster,
            .pMultisampleState = &multisample,
            .pDepthStencilState = &depth_stencil_blend,
            .pColorBlendState = &blend_alpha,
            .pDynamicState = &dyn_ci,
            .layout = layout,
            .renderPass = render_pass,
            .subpass = 0,
            .basePipelineHandle = null,
            .basePipelineIndex = -1,
        },
    };

    var out_pipes: [6]c.VkPipeline = .{ null, null, null, null, null, null };
    try vkCheck(c.vkCreateGraphicsPipelines(device, null, 6, &infos, null, &out_pipes));
    return .{
        .tri = out_pipes[0],
        .line = out_pipes[1],
        .point = out_pipes[2],
        .tri_blend = out_pipes[3],
        .line_blend = out_pipes[4],
        .point_blend = out_pipes[5],
    };
}

pub fn createUiPipeline(
    device: c.VkDevice,
    layout: c.VkPipelineLayout,
    render_pass: c.VkRenderPass,
) !c.VkPipeline {
    const vert_mod = try createShaderModule(device, &ui_vert_spv_bytes);
    defer c.vkDestroyShaderModule(device, vert_mod, null);
    const frag_mod = try createShaderModule(device, &ui_frag_spv_bytes);
    defer c.vkDestroyShaderModule(device, frag_mod, null);

    const stages = [2]c.VkPipelineShaderStageCreateInfo{
        .{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
            .pNext = null,
            .flags = 0,
            .stage = c.VK_SHADER_STAGE_VERTEX_BIT,
            .module = vert_mod,
            .pName = "main",
            .pSpecializationInfo = null,
        },
        .{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
            .pNext = null,
            .flags = 0,
            .stage = c.VK_SHADER_STAGE_FRAGMENT_BIT,
            .module = frag_mod,
            .pName = "main",
            .pSpecializationInfo = null,
        },
    };

    const binding = c.VkVertexInputBindingDescription{
        .binding = 0,
        .stride = @sizeOf(ui_vertex.UiVertex),
        .inputRate = c.VK_VERTEX_INPUT_RATE_VERTEX,
    };
    const attributes = [4]c.VkVertexInputAttributeDescription{
        .{
            .location = 0,
            .binding = 0,
            .format = c.VK_FORMAT_R32G32_SFLOAT,
            .offset = @offsetOf(ui_vertex.UiVertex, "pos_px"),
        },
        .{
            .location = 1,
            .binding = 0,
            .format = c.VK_FORMAT_R32G32_SFLOAT,
            .offset = @offsetOf(ui_vertex.UiVertex, "uv"),
        },
        .{
            .location = 2,
            .binding = 0,
            .format = c.VK_FORMAT_R32G32B32A32_SFLOAT,
            .offset = @offsetOf(ui_vertex.UiVertex, "color"),
        },
        .{
            .location = 3,
            .binding = 0,
            .format = c.VK_FORMAT_R32G32B32A32_SFLOAT,
            .offset = @offsetOf(ui_vertex.UiVertex, "params"),
        },
    };
    const vertex_input = c.VkPipelineVertexInputStateCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO,
        .pNext = null,
        .flags = 0,
        .vertexBindingDescriptionCount = 1,
        .pVertexBindingDescriptions = &binding,
        .vertexAttributeDescriptionCount = 4,
        .pVertexAttributeDescriptions = &attributes,
    };

    const ia = c.VkPipelineInputAssemblyStateCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO,
        .pNext = null,
        .flags = 0,
        .topology = c.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST,
        .primitiveRestartEnable = c.VK_FALSE,
    };

    const vp_state = c.VkPipelineViewportStateCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO,
        .pNext = null,
        .flags = 0,
        .viewportCount = 1,
        .pViewports = null,
        .scissorCount = 1,
        .pScissors = null,
    };

    const raster = c.VkPipelineRasterizationStateCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO,
        .pNext = null,
        .flags = 0,
        .depthClampEnable = c.VK_FALSE,
        .rasterizerDiscardEnable = c.VK_FALSE,
        .polygonMode = c.VK_POLYGON_MODE_FILL,
        .cullMode = c.VK_CULL_MODE_NONE,
        .frontFace = c.VK_FRONT_FACE_COUNTER_CLOCKWISE,
        .depthBiasEnable = c.VK_FALSE,
        .depthBiasConstantFactor = 0.0,
        .depthBiasClamp = 0.0,
        .depthBiasSlopeFactor = 0.0,
        .lineWidth = 1.0,
    };

    const multisample = c.VkPipelineMultisampleStateCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO,
        .pNext = null,
        .flags = 0,
        .rasterizationSamples = c.VK_SAMPLE_COUNT_1_BIT,
        .sampleShadingEnable = c.VK_FALSE,
        .minSampleShading = 1.0,
        .pSampleMask = null,
        .alphaToCoverageEnable = c.VK_FALSE,
        .alphaToOneEnable = c.VK_FALSE,
    };

    const depth_stencil = c.VkPipelineDepthStencilStateCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_PIPELINE_DEPTH_STENCIL_STATE_CREATE_INFO,
        .pNext = null,
        .flags = 0,
        .depthTestEnable = c.VK_FALSE,
        .depthWriteEnable = c.VK_FALSE,
        .depthCompareOp = c.VK_COMPARE_OP_LESS_OR_EQUAL,
        .depthBoundsTestEnable = c.VK_FALSE,
        .stencilTestEnable = c.VK_FALSE,
        .front = std.mem.zeroes(c.VkStencilOpState),
        .back = std.mem.zeroes(c.VkStencilOpState),
        .minDepthBounds = 0.0,
        .maxDepthBounds = 1.0,
    };

    const blend_att = c.VkPipelineColorBlendAttachmentState{
        .blendEnable = c.VK_TRUE,
        .srcColorBlendFactor = c.VK_BLEND_FACTOR_SRC_ALPHA,
        .dstColorBlendFactor = c.VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA,
        .colorBlendOp = c.VK_BLEND_OP_ADD,
        .srcAlphaBlendFactor = c.VK_BLEND_FACTOR_ONE,
        .dstAlphaBlendFactor = c.VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA,
        .alphaBlendOp = c.VK_BLEND_OP_ADD,
        .colorWriteMask = c.VK_COLOR_COMPONENT_R_BIT |
            c.VK_COLOR_COMPONENT_G_BIT |
            c.VK_COLOR_COMPONENT_B_BIT |
            c.VK_COLOR_COMPONENT_A_BIT,
    };
    const blend = c.VkPipelineColorBlendStateCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO,
        .pNext = null,
        .flags = 0,
        .logicOpEnable = c.VK_FALSE,
        .logicOp = c.VK_LOGIC_OP_COPY,
        .attachmentCount = 1,
        .pAttachments = &blend_att,
        .blendConstants = .{ 0.0, 0.0, 0.0, 0.0 },
    };

    const dyn_states = [2]c.VkDynamicState{
        c.VK_DYNAMIC_STATE_VIEWPORT,
        c.VK_DYNAMIC_STATE_SCISSOR,
    };
    const dyn_ci = c.VkPipelineDynamicStateCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_PIPELINE_DYNAMIC_STATE_CREATE_INFO,
        .pNext = null,
        .flags = 0,
        .dynamicStateCount = 2,
        .pDynamicStates = &dyn_states,
    };

    const pipe_ci = c.VkGraphicsPipelineCreateInfo{
        .sType = c.VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO,
        .pNext = null,
        .flags = 0,
        .stageCount = 2,
        .pStages = &stages,
        .pVertexInputState = &vertex_input,
        .pInputAssemblyState = &ia,
        .pTessellationState = null,
        .pViewportState = &vp_state,
        .pRasterizationState = &raster,
        .pMultisampleState = &multisample,
        .pDepthStencilState = &depth_stencil,
        .pColorBlendState = &blend,
        .pDynamicState = &dyn_ci,
        .layout = layout,
        .renderPass = render_pass,
        .subpass = 0,
        .basePipelineHandle = null,
        .basePipelineIndex = -1,
    };

    var out_pipe: c.VkPipeline = null;
    try vkCheck(c.vkCreateGraphicsPipelines(device, null, 1, &pipe_ci, null, &out_pipe));
    return out_pipe;
}

// ---------------------------------------------------------------------------
// Interactive Studio window helpers (background loader, XDnD, UI actions)
// ---------------------------------------------------------------------------
