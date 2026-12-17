//! Vulkan C declarations and the function table (moved from `src/render/vk_context.zig`
//! in refactor step G1).

const window = @import("platform").window;

const c = C_Bindings;

pub const C_Bindings = struct {
    pub fn VK_MAKE_API_VERSION(variant: u32, major: u32, minor: u32, patch: u32) u32 {
        return (variant << 29) | (major << 22) | (minor << 12) | patch;
    }

    pub const __time_t = c_long;
    pub const VkBool32 = u32;
    pub const VkDeviceSize = u64;
    pub const VkFlags = u32;
    pub const VkSampleMask = u32;
    pub const struct_VkBuffer_T = opaque {};
    pub const VkBuffer = ?*struct_VkBuffer_T;
    pub const struct_VkImage_T = opaque {};
    pub const VkImage = ?*struct_VkImage_T;
    pub const struct_VkInstance_T = opaque {};
    pub const VkInstance = ?*struct_VkInstance_T;
    pub const struct_VkPhysicalDevice_T = opaque {};
    pub const VkPhysicalDevice = ?*struct_VkPhysicalDevice_T;
    pub const struct_VkDevice_T = opaque {};
    pub const VkDevice = ?*struct_VkDevice_T;
    pub const struct_VkQueue_T = opaque {};
    pub const VkQueue = ?*struct_VkQueue_T;
    pub const struct_VkSemaphore_T = opaque {};
    pub const VkSemaphore = ?*struct_VkSemaphore_T;
    pub const struct_VkCommandBuffer_T = opaque {};
    pub const VkCommandBuffer = ?*struct_VkCommandBuffer_T;
    pub const struct_VkFence_T = opaque {};
    pub const VkFence = ?*struct_VkFence_T;
    pub const struct_VkDeviceMemory_T = opaque {};
    pub const VkDeviceMemory = ?*struct_VkDeviceMemory_T;
    pub const struct_VkImageView_T = opaque {};
    pub const VkImageView = ?*struct_VkImageView_T;
    pub const struct_VkCommandPool_T = opaque {};
    pub const VkCommandPool = ?*struct_VkCommandPool_T;
    pub const struct_VkRenderPass_T = opaque {};
    pub const VkRenderPass = ?*struct_VkRenderPass_T;
    pub const struct_VkFramebuffer_T = opaque {};
    pub const VkFramebuffer = ?*struct_VkFramebuffer_T;
    pub const struct_VkShaderModule_T = opaque {};
    pub const VkShaderModule = ?*struct_VkShaderModule_T;
    pub const struct_VkPipelineCache_T = opaque {};
    pub const VkPipelineCache = ?*struct_VkPipelineCache_T;
    pub const struct_VkPipelineLayout_T = opaque {};
    pub const VkPipelineLayout = ?*struct_VkPipelineLayout_T;
    pub const struct_VkPipeline_T = opaque {};
    pub const VkPipeline = ?*struct_VkPipeline_T;
    pub const struct_VkDescriptorSetLayout_T = opaque {};
    pub const VkDescriptorSetLayout = ?*struct_VkDescriptorSetLayout_T;
    pub const struct_VkSampler_T = opaque {};
    pub const VkSampler = ?*struct_VkSampler_T;
    pub const struct_VkDescriptorSet_T = opaque {};
    pub const VkDescriptorSet = ?*struct_VkDescriptorSet_T;
    pub const struct_VkDescriptorPool_T = opaque {};
    pub const VkDescriptorPool = ?*struct_VkDescriptorPool_T;
    pub const struct_VkBufferView_T = opaque {};
    pub const VkBufferView = ?*struct_VkBufferView_T;
    pub const VK_SUCCESS: c_int = 0;
    pub const VK_SUBOPTIMAL_KHR: c_int = 1000001003;
    pub const VK_ERROR_OUT_OF_DATE_KHR: c_int = -1000001004;
    pub const enum_VkResult = c_int;
    pub const VkResult = enum_VkResult;
    pub const VK_STRUCTURE_TYPE_APPLICATION_INFO: c_int = 0;
    pub const VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO: c_int = 1;
    pub const VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO: c_int = 2;
    pub const VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO: c_int = 3;
    pub const VK_STRUCTURE_TYPE_SUBMIT_INFO: c_int = 4;
    pub const VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO: c_int = 5;
    pub const VK_STRUCTURE_TYPE_FENCE_CREATE_INFO: c_int = 8;
    pub const VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO: c_int = 9;
    pub const VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO: c_int = 12;
    pub const VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO: c_int = 14;
    pub const VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO: c_int = 15;
    pub const VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO: c_int = 16;
    pub const VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO: c_int = 18;
    pub const VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO: c_int = 19;
    pub const VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO: c_int = 20;
    pub const VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO: c_int = 22;
    pub const VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO: c_int = 23;
    pub const VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO: c_int = 24;
    pub const VK_STRUCTURE_TYPE_PIPELINE_DEPTH_STENCIL_STATE_CREATE_INFO: c_int = 25;
    pub const VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO: c_int = 26;
    pub const VK_STRUCTURE_TYPE_PIPELINE_DYNAMIC_STATE_CREATE_INFO: c_int = 27;
    pub const VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO: c_int = 28;
    pub const VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO: c_int = 30;
    pub const VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO: c_int = 31;
    pub const VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO: c_int = 32;
    pub const VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO: c_int = 33;
    pub const VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO: c_int = 34;
    pub const VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET: c_int = 35;
    pub const VK_STRUCTURE_TYPE_FRAMEBUFFER_CREATE_INFO: c_int = 37;
    pub const VK_STRUCTURE_TYPE_RENDER_PASS_CREATE_INFO: c_int = 38;
    pub const VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO: c_int = 39;
    pub const VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO: c_int = 40;
    pub const VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO: c_int = 42;
    pub const VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO: c_int = 43;
    pub const VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER: c_int = 45;
    pub const VK_STRUCTURE_TYPE_MEMORY_BARRIER: c_int = 46;
    pub const VK_STRUCTURE_TYPE_SWAPCHAIN_CREATE_INFO_KHR: c_int = 1000001000;
    pub const VK_STRUCTURE_TYPE_PRESENT_INFO_KHR: c_int = 1000001001;
    pub const VK_STRUCTURE_TYPE_DEBUG_UTILS_MESSENGER_CREATE_INFO_EXT: c_int = 1000128004;
    pub const enum_VkStructureType = c_uint;
    pub const VkStructureType = enum_VkStructureType;
    pub const VK_IMAGE_LAYOUT_UNDEFINED: c_int = 0;
    pub const VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL: c_int = 2;
    pub const VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL: c_int = 3;
    pub const VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL: c_int = 5;
    pub const VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL: c_int = 6;
    pub const VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL: c_int = 7;
    pub const VK_IMAGE_LAYOUT_PRESENT_SRC_KHR: c_int = 1000001002;
    pub const enum_VkImageLayout = c_uint;
    pub const VkImageLayout = enum_VkImageLayout;
    pub const enum_VkObjectType = c_uint;
    pub const VkObjectType = enum_VkObjectType;
    pub const enum_VkSystemAllocationScope = c_uint;
    pub const VkSystemAllocationScope = enum_VkSystemAllocationScope;
    pub const enum_VkInternalAllocationType = c_uint;
    pub const VkInternalAllocationType = enum_VkInternalAllocationType;
    pub const VK_FORMAT_R8_UNORM: c_int = 9;
    pub const VK_FORMAT_R8G8B8A8_UNORM: c_int = 37;
    pub const VK_FORMAT_B8G8R8A8_UNORM: c_int = 44;
    pub const VK_FORMAT_R32_SFLOAT: c_int = 100;
    pub const VK_FORMAT_R32G32_SFLOAT: c_int = 103;
    pub const VK_FORMAT_R32G32B32_SFLOAT: c_int = 106;
    pub const VK_FORMAT_R32G32B32A32_SFLOAT: c_int = 109;
    pub const VK_FORMAT_D16_UNORM: c_int = 124;
    pub const VK_FORMAT_D32_SFLOAT: c_int = 126;
    pub const VK_FORMAT_D24_UNORM_S8_UINT: c_int = 129;
    pub const enum_VkFormat = c_uint;
    pub const VkFormat = enum_VkFormat;
    pub const VK_IMAGE_TILING_OPTIMAL: c_int = 0;
    pub const enum_VkImageTiling = c_uint;
    pub const VkImageTiling = enum_VkImageTiling;
    pub const VK_IMAGE_TYPE_2D: c_int = 1;
    pub const enum_VkImageType = c_uint;
    pub const VkImageType = enum_VkImageType;
    pub const VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU: c_int = 1;
    pub const VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU: c_int = 2;
    pub const VK_PHYSICAL_DEVICE_TYPE_VIRTUAL_GPU: c_int = 3;
    pub const VK_PHYSICAL_DEVICE_TYPE_CPU: c_int = 4;
    pub const enum_VkPhysicalDeviceType = c_uint;
    pub const VkPhysicalDeviceType = enum_VkPhysicalDeviceType;
    pub const VK_SHARING_MODE_EXCLUSIVE: c_int = 0;
    pub const enum_VkSharingMode = c_uint;
    pub const VkSharingMode = enum_VkSharingMode;
    pub const VK_COMPONENT_SWIZZLE_IDENTITY: c_int = 0;
    pub const enum_VkComponentSwizzle = c_uint;
    pub const VkComponentSwizzle = enum_VkComponentSwizzle;
    pub const VK_IMAGE_VIEW_TYPE_2D: c_int = 1;
    pub const enum_VkImageViewType = c_uint;
    pub const VkImageViewType = enum_VkImageViewType;
    pub const VK_COMMAND_BUFFER_LEVEL_PRIMARY: c_int = 0;
    pub const enum_VkCommandBufferLevel = c_uint;
    pub const VkCommandBufferLevel = enum_VkCommandBufferLevel;
    pub const VK_INDEX_TYPE_UINT32: c_int = 1;
    pub const enum_VkIndexType = c_uint;
    pub const VkIndexType = enum_VkIndexType;
    pub const VK_COMPARE_OP_LESS_OR_EQUAL: c_int = 3;
    pub const enum_VkCompareOp = c_uint;
    pub const VkCompareOp = enum_VkCompareOp;
    pub const VK_PIPELINE_BIND_POINT_GRAPHICS: c_int = 0;
    pub const enum_VkPipelineBindPoint = c_uint;
    pub const VkPipelineBindPoint = enum_VkPipelineBindPoint;
    pub const VK_BLEND_FACTOR_ZERO: c_int = 0;
    pub const VK_BLEND_FACTOR_ONE: c_int = 1;
    pub const VK_BLEND_FACTOR_SRC_ALPHA: c_int = 6;
    pub const VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA: c_int = 7;
    pub const enum_VkBlendFactor = c_uint;
    pub const VkBlendFactor = enum_VkBlendFactor;
    pub const VK_FILTER_NEAREST: c_int = 0;
    pub const VK_FILTER_LINEAR: c_int = 1;
    pub const VkFilter = c_uint;
    pub const VK_SAMPLER_MIPMAP_MODE_NEAREST: c_int = 0;
    pub const VkSamplerMipmapMode = c_uint;
    pub const VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE: c_int = 2;
    pub const VkSamplerAddressMode = c_uint;
    pub const VK_BORDER_COLOR_FLOAT_TRANSPARENT_BLACK: c_int = 0;
    pub const VkBorderColor = c_uint;
    pub const VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER: c_int = 1;
    pub const VkDescriptorType = c_uint;
    pub const VkSamplerCreateFlags = VkFlags;
    pub const VkDescriptorPoolCreateFlags = VkFlags;
    pub const VkDescriptorSetLayoutCreateFlags = VkFlags;
    pub const VK_BLEND_OP_ADD: c_int = 0;
    pub const enum_VkBlendOp = c_uint;
    pub const VkBlendOp = enum_VkBlendOp;
    pub const VK_DYNAMIC_STATE_VIEWPORT: c_int = 0;
    pub const VK_DYNAMIC_STATE_SCISSOR: c_int = 1;
    pub const enum_VkDynamicState = c_uint;
    pub const VkDynamicState = enum_VkDynamicState;
    pub const VK_FRONT_FACE_COUNTER_CLOCKWISE: c_int = 0;
    pub const enum_VkFrontFace = c_uint;
    pub const VkFrontFace = enum_VkFrontFace;
    pub const VK_VERTEX_INPUT_RATE_VERTEX: c_int = 0;
    pub const enum_VkVertexInputRate = c_uint;
    pub const VkVertexInputRate = enum_VkVertexInputRate;
    pub const VK_PRIMITIVE_TOPOLOGY_POINT_LIST: c_int = 0;
    pub const VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST: c_int = 3;
    pub const enum_VkPrimitiveTopology = c_uint;
    pub const VkPrimitiveTopology = enum_VkPrimitiveTopology;
    pub const VK_POLYGON_MODE_FILL: c_int = 0;
    pub const enum_VkPolygonMode = c_uint;
    pub const VkPolygonMode = enum_VkPolygonMode;
    pub const enum_VkStencilOp = c_uint;
    pub const VkStencilOp = enum_VkStencilOp;
    pub const VK_LOGIC_OP_COPY: c_int = 3;
    pub const enum_VkLogicOp = c_uint;
    pub const VkLogicOp = enum_VkLogicOp;
    pub const VK_ATTACHMENT_LOAD_OP_CLEAR: c_int = 1;
    pub const VK_ATTACHMENT_LOAD_OP_DONT_CARE: c_int = 2;
    pub const enum_VkAttachmentLoadOp = c_uint;
    pub const VkAttachmentLoadOp = enum_VkAttachmentLoadOp;
    pub const VK_ATTACHMENT_STORE_OP_STORE: c_int = 0;
    pub const VK_ATTACHMENT_STORE_OP_DONT_CARE: c_int = 1;
    pub const enum_VkAttachmentStoreOp = c_uint;
    pub const VkAttachmentStoreOp = enum_VkAttachmentStoreOp;
    pub const VK_SUBPASS_CONTENTS_INLINE: c_int = 0;
    pub const enum_VkSubpassContents = c_uint;
    pub const VkSubpassContents = enum_VkSubpassContents;
    pub const VK_ACCESS_SHADER_READ_BIT: c_int = 32;
    pub const VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT: c_int = 256;
    pub const VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT: c_int = 1024;
    pub const VK_ACCESS_TRANSFER_READ_BIT: c_int = 2048;
    pub const VK_ACCESS_TRANSFER_WRITE_BIT: c_int = 4096;
    pub const VK_ACCESS_HOST_READ_BIT: c_int = 8192;
    pub const VkAccessFlags = VkFlags;
    pub const VK_IMAGE_ASPECT_COLOR_BIT: c_int = 1;
    pub const VK_IMAGE_ASPECT_DEPTH_BIT: c_int = 2;
    pub const VkImageAspectFlags = VkFlags;
    pub const VK_FORMAT_FEATURE_DEPTH_STENCIL_ATTACHMENT_BIT: c_int = 512;
    pub const VkFormatFeatureFlags = VkFlags;
    pub const VkImageCreateFlags = VkFlags;
    pub const VK_SAMPLE_COUNT_1_BIT: c_int = 1;
    pub const enum_VkSampleCountFlagBits = c_uint;
    pub const VkSampleCountFlagBits = enum_VkSampleCountFlagBits;
    pub const VkSampleCountFlags = VkFlags;
    pub const VK_IMAGE_USAGE_TRANSFER_SRC_BIT: c_int = 1;
    pub const VK_IMAGE_USAGE_TRANSFER_DST_BIT: c_int = 2;
    pub const VK_IMAGE_USAGE_SAMPLED_BIT: c_int = 4;
    pub const VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT: c_int = 16;
    pub const VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT: c_int = 32;
    pub const VkImageUsageFlags = VkFlags;
    pub const VkInstanceCreateFlags = VkFlags;
    pub const VkMemoryHeapFlags = VkFlags;
    pub const VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT: c_int = 1;
    pub const VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT: c_int = 2;
    pub const VK_MEMORY_PROPERTY_HOST_COHERENT_BIT: c_int = 4;
    pub const VkMemoryPropertyFlags = VkFlags;
    pub const VK_QUEUE_GRAPHICS_BIT: c_int = 1;
    pub const VkQueueFlags = VkFlags;
    pub const VkDeviceCreateFlags = VkFlags;
    pub const VkDeviceQueueCreateFlags = VkFlags;
    pub const VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT: c_int = 1;
    pub const VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT: c_int = 128;
    pub const VK_PIPELINE_STAGE_EARLY_FRAGMENT_TESTS_BIT: c_int = 256;
    pub const VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT: c_int = 1024;
    pub const VK_PIPELINE_STAGE_TRANSFER_BIT: c_int = 4096;
    pub const VK_PIPELINE_STAGE_HOST_BIT: c_int = 16384;
    pub const VkPipelineStageFlags = VkFlags;
    pub const VkMemoryMapFlags = VkFlags;
    pub const VK_FENCE_CREATE_SIGNALED_BIT: c_int = 1;
    pub const VkFenceCreateFlags = VkFlags;
    pub const VkSemaphoreCreateFlags = VkFlags;
    pub const VkQueryPipelineStatisticFlags = VkFlags;
    pub const VkBufferCreateFlags = VkFlags;
    pub const VK_BUFFER_USAGE_TRANSFER_SRC_BIT: c_int = 1;
    pub const VK_BUFFER_USAGE_TRANSFER_DST_BIT: c_int = 2;
    pub const VK_BUFFER_USAGE_INDEX_BUFFER_BIT: c_int = 64;
    pub const VK_BUFFER_USAGE_VERTEX_BUFFER_BIT: c_int = 128;
    pub const VkBufferUsageFlags = VkFlags;
    pub const VkImageViewCreateFlags = VkFlags;
    pub const VkDependencyFlags = VkFlags;
    pub const VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT: c_int = 2;
    pub const VkCommandPoolCreateFlags = VkFlags;
    pub const VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT: c_int = 1;
    pub const VkCommandBufferUsageFlags = VkFlags;
    pub const VkQueryControlFlags = VkFlags;
    pub const VkCommandBufferResetFlags = VkFlags;
    pub const VkShaderModuleCreateFlags = VkFlags;
    pub const VkPipelineCreateFlags = VkFlags;
    pub const VkPipelineShaderStageCreateFlags = VkFlags;
    pub const VK_SHADER_STAGE_VERTEX_BIT: c_int = 1;
    pub const VK_SHADER_STAGE_FRAGMENT_BIT: c_int = 16;
    pub const enum_VkShaderStageFlagBits = c_uint;
    pub const VkShaderStageFlagBits = enum_VkShaderStageFlagBits;
    pub const VkPipelineLayoutCreateFlags = VkFlags;
    pub const VkShaderStageFlags = VkFlags;
    pub const VK_COLOR_COMPONENT_R_BIT: c_int = 1;
    pub const VK_COLOR_COMPONENT_G_BIT: c_int = 2;
    pub const VK_COLOR_COMPONENT_B_BIT: c_int = 4;
    pub const VK_COLOR_COMPONENT_A_BIT: c_int = 8;
    pub const VkColorComponentFlags = VkFlags;
    pub const VK_CULL_MODE_NONE: c_int = 0;
    pub const VkCullModeFlags = VkFlags;
    pub const VkPipelineVertexInputStateCreateFlags = VkFlags;
    pub const VkPipelineInputAssemblyStateCreateFlags = VkFlags;
    pub const VkPipelineTessellationStateCreateFlags = VkFlags;
    pub const VkPipelineViewportStateCreateFlags = VkFlags;
    pub const VkPipelineRasterizationStateCreateFlags = VkFlags;
    pub const VkPipelineMultisampleStateCreateFlags = VkFlags;
    pub const VkPipelineDepthStencilStateCreateFlags = VkFlags;
    pub const VkPipelineColorBlendStateCreateFlags = VkFlags;
    pub const VkPipelineDynamicStateCreateFlags = VkFlags;
    pub const VkAttachmentDescriptionFlags = VkFlags;
    pub const VkFramebufferCreateFlags = VkFlags;
    pub const VkRenderPassCreateFlags = VkFlags;
    pub const VkSubpassDescriptionFlags = VkFlags;
    pub const struct_VkExtent2D = extern struct {
        width: u32 = 0,
        height: u32 = 0,
    };
    pub const VkExtent2D = struct_VkExtent2D;
    pub const struct_VkExtent3D = extern struct {
        width: u32 = 0,
        height: u32 = 0,
        depth: u32 = 0,
    };
    pub const VkExtent3D = struct_VkExtent3D;
    pub const struct_VkOffset2D = extern struct {
        x: i32 = 0,
        y: i32 = 0,
    };
    pub const VkOffset2D = struct_VkOffset2D;
    pub const struct_VkOffset3D = extern struct {
        x: i32 = 0,
        y: i32 = 0,
        z: i32 = 0,
    };
    pub const VkOffset3D = struct_VkOffset3D;
    pub const struct_VkRect2D = extern struct {
        offset: VkOffset2D = @import("std").mem.zeroes(VkOffset2D),
        extent: VkExtent2D = @import("std").mem.zeroes(VkExtent2D),
    };
    pub const VkRect2D = struct_VkRect2D;
    pub const struct_VkBufferMemoryBarrier = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        srcAccessMask: VkAccessFlags = 0,
        dstAccessMask: VkAccessFlags = 0,
        srcQueueFamilyIndex: u32 = 0,
        dstQueueFamilyIndex: u32 = 0,
        buffer: VkBuffer = null,
        offset: VkDeviceSize = 0,
        size: VkDeviceSize = 0,
    };
    pub const VkBufferMemoryBarrier = struct_VkBufferMemoryBarrier;
    pub const struct_VkImageSubresourceRange = extern struct {
        aspectMask: VkImageAspectFlags = 0,
        baseMipLevel: u32 = 0,
        levelCount: u32 = 0,
        baseArrayLayer: u32 = 0,
        layerCount: u32 = 0,
    };
    pub const VkImageSubresourceRange = struct_VkImageSubresourceRange;
    pub const struct_VkImageMemoryBarrier = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        srcAccessMask: VkAccessFlags = 0,
        dstAccessMask: VkAccessFlags = 0,
        oldLayout: VkImageLayout = @import("std").mem.zeroes(VkImageLayout),
        newLayout: VkImageLayout = @import("std").mem.zeroes(VkImageLayout),
        srcQueueFamilyIndex: u32 = 0,
        dstQueueFamilyIndex: u32 = 0,
        image: VkImage = null,
        subresourceRange: VkImageSubresourceRange = @import("std").mem.zeroes(VkImageSubresourceRange),
    };
    pub const VkImageMemoryBarrier = struct_VkImageMemoryBarrier;
    pub const struct_VkMemoryBarrier = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        srcAccessMask: VkAccessFlags = 0,
        dstAccessMask: VkAccessFlags = 0,
    };
    pub const VkMemoryBarrier = struct_VkMemoryBarrier;
    pub const PFN_vkAllocationFunction = ?*const fn (pUserData: ?*anyopaque, size: usize, alignment: usize, allocationScope: VkSystemAllocationScope) callconv(.c) ?*anyopaque;
    pub const PFN_vkFreeFunction = ?*const fn (pUserData: ?*anyopaque, pMemory: ?*anyopaque) callconv(.c) void;
    pub const PFN_vkInternalAllocationNotification = ?*const fn (pUserData: ?*anyopaque, size: usize, allocationType: VkInternalAllocationType, allocationScope: VkSystemAllocationScope) callconv(.c) void;
    pub const PFN_vkInternalFreeNotification = ?*const fn (pUserData: ?*anyopaque, size: usize, allocationType: VkInternalAllocationType, allocationScope: VkSystemAllocationScope) callconv(.c) void;
    pub const PFN_vkReallocationFunction = ?*const fn (pUserData: ?*anyopaque, pOriginal: ?*anyopaque, size: usize, alignment: usize, allocationScope: VkSystemAllocationScope) callconv(.c) ?*anyopaque;
    pub const PFN_vkVoidFunction = ?*const fn () callconv(.c) void;
    pub const struct_VkAllocationCallbacks = extern struct {
        pUserData: ?*anyopaque = null,
        pfnAllocation: PFN_vkAllocationFunction = null,
        pfnReallocation: PFN_vkReallocationFunction = null,
        pfnFree: PFN_vkFreeFunction = null,
        pfnInternalAllocation: PFN_vkInternalAllocationNotification = null,
        pfnInternalFree: PFN_vkInternalFreeNotification = null,
    };
    pub const VkAllocationCallbacks = struct_VkAllocationCallbacks;
    pub const struct_VkApplicationInfo = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        pApplicationName: [*c]const u8 = null,
        applicationVersion: u32 = 0,
        pEngineName: [*c]const u8 = null,
        engineVersion: u32 = 0,
        apiVersion: u32 = 0,
    };
    pub const VkApplicationInfo = struct_VkApplicationInfo;
    pub const struct_VkFormatProperties = extern struct {
        linearTilingFeatures: VkFormatFeatureFlags = 0,
        optimalTilingFeatures: VkFormatFeatureFlags = 0,
        bufferFeatures: VkFormatFeatureFlags = 0,
    };
    pub const VkFormatProperties = struct_VkFormatProperties;
    pub const struct_VkInstanceCreateInfo = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        flags: VkInstanceCreateFlags = 0,
        pApplicationInfo: [*c]const VkApplicationInfo = null,
        enabledLayerCount: u32 = 0,
        ppEnabledLayerNames: [*c]const [*c]const u8 = null,
        enabledExtensionCount: u32 = 0,
        ppEnabledExtensionNames: [*c]const [*c]const u8 = null,
    };
    pub const VkInstanceCreateInfo = struct_VkInstanceCreateInfo;
    pub const struct_VkMemoryHeap = extern struct {
        size: VkDeviceSize = 0,
        flags: VkMemoryHeapFlags = 0,
    };
    pub const VkMemoryHeap = struct_VkMemoryHeap;
    pub const struct_VkMemoryType = extern struct {
        propertyFlags: VkMemoryPropertyFlags = 0,
        heapIndex: u32 = 0,
    };
    pub const VkMemoryType = struct_VkMemoryType;
    pub const struct_VkPhysicalDeviceFeatures = extern struct {
        robustBufferAccess: VkBool32 = 0,
        fullDrawIndexUint32: VkBool32 = 0,
        imageCubeArray: VkBool32 = 0,
        independentBlend: VkBool32 = 0,
        geometryShader: VkBool32 = 0,
        tessellationShader: VkBool32 = 0,
        sampleRateShading: VkBool32 = 0,
        dualSrcBlend: VkBool32 = 0,
        logicOp: VkBool32 = 0,
        multiDrawIndirect: VkBool32 = 0,
        drawIndirectFirstInstance: VkBool32 = 0,
        depthClamp: VkBool32 = 0,
        depthBiasClamp: VkBool32 = 0,
        fillModeNonSolid: VkBool32 = 0,
        depthBounds: VkBool32 = 0,
        wideLines: VkBool32 = 0,
        largePoints: VkBool32 = 0,
        alphaToOne: VkBool32 = 0,
        multiViewport: VkBool32 = 0,
        samplerAnisotropy: VkBool32 = 0,
        textureCompressionETC2: VkBool32 = 0,
        textureCompressionASTC_LDR: VkBool32 = 0,
        textureCompressionBC: VkBool32 = 0,
        occlusionQueryPrecise: VkBool32 = 0,
        pipelineStatisticsQuery: VkBool32 = 0,
        vertexPipelineStoresAndAtomics: VkBool32 = 0,
        fragmentStoresAndAtomics: VkBool32 = 0,
        shaderTessellationAndGeometryPointSize: VkBool32 = 0,
        shaderImageGatherExtended: VkBool32 = 0,
        shaderStorageImageExtendedFormats: VkBool32 = 0,
        shaderStorageImageMultisample: VkBool32 = 0,
        shaderStorageImageReadWithoutFormat: VkBool32 = 0,
        shaderStorageImageWriteWithoutFormat: VkBool32 = 0,
        shaderUniformBufferArrayDynamicIndexing: VkBool32 = 0,
        shaderSampledImageArrayDynamicIndexing: VkBool32 = 0,
        shaderStorageBufferArrayDynamicIndexing: VkBool32 = 0,
        shaderStorageImageArrayDynamicIndexing: VkBool32 = 0,
        shaderClipDistance: VkBool32 = 0,
        shaderCullDistance: VkBool32 = 0,
        shaderFloat64: VkBool32 = 0,
        shaderInt64: VkBool32 = 0,
        shaderInt16: VkBool32 = 0,
        shaderResourceResidency: VkBool32 = 0,
        shaderResourceMinLod: VkBool32 = 0,
        sparseBinding: VkBool32 = 0,
        sparseResidencyBuffer: VkBool32 = 0,
        sparseResidencyImage2D: VkBool32 = 0,
        sparseResidencyImage3D: VkBool32 = 0,
        sparseResidency2Samples: VkBool32 = 0,
        sparseResidency4Samples: VkBool32 = 0,
        sparseResidency8Samples: VkBool32 = 0,
        sparseResidency16Samples: VkBool32 = 0,
        sparseResidencyAliased: VkBool32 = 0,
        variableMultisampleRate: VkBool32 = 0,
        inheritedQueries: VkBool32 = 0,
    };
    pub const VkPhysicalDeviceFeatures = struct_VkPhysicalDeviceFeatures;
    pub const struct_VkPhysicalDeviceLimits = extern struct {
        maxImageDimension1D: u32 = 0,
        maxImageDimension2D: u32 = 0,
        maxImageDimension3D: u32 = 0,
        maxImageDimensionCube: u32 = 0,
        maxImageArrayLayers: u32 = 0,
        maxTexelBufferElements: u32 = 0,
        maxUniformBufferRange: u32 = 0,
        maxStorageBufferRange: u32 = 0,
        maxPushConstantsSize: u32 = 0,
        maxMemoryAllocationCount: u32 = 0,
        maxSamplerAllocationCount: u32 = 0,
        bufferImageGranularity: VkDeviceSize = 0,
        sparseAddressSpaceSize: VkDeviceSize = 0,
        maxBoundDescriptorSets: u32 = 0,
        maxPerStageDescriptorSamplers: u32 = 0,
        maxPerStageDescriptorUniformBuffers: u32 = 0,
        maxPerStageDescriptorStorageBuffers: u32 = 0,
        maxPerStageDescriptorSampledImages: u32 = 0,
        maxPerStageDescriptorStorageImages: u32 = 0,
        maxPerStageDescriptorInputAttachments: u32 = 0,
        maxPerStageResources: u32 = 0,
        maxDescriptorSetSamplers: u32 = 0,
        maxDescriptorSetUniformBuffers: u32 = 0,
        maxDescriptorSetUniformBuffersDynamic: u32 = 0,
        maxDescriptorSetStorageBuffers: u32 = 0,
        maxDescriptorSetStorageBuffersDynamic: u32 = 0,
        maxDescriptorSetSampledImages: u32 = 0,
        maxDescriptorSetStorageImages: u32 = 0,
        maxDescriptorSetInputAttachments: u32 = 0,
        maxVertexInputAttributes: u32 = 0,
        maxVertexInputBindings: u32 = 0,
        maxVertexInputAttributeOffset: u32 = 0,
        maxVertexInputBindingStride: u32 = 0,
        maxVertexOutputComponents: u32 = 0,
        maxTessellationGenerationLevel: u32 = 0,
        maxTessellationPatchSize: u32 = 0,
        maxTessellationControlPerVertexInputComponents: u32 = 0,
        maxTessellationControlPerVertexOutputComponents: u32 = 0,
        maxTessellationControlPerPatchOutputComponents: u32 = 0,
        maxTessellationControlTotalOutputComponents: u32 = 0,
        maxTessellationEvaluationInputComponents: u32 = 0,
        maxTessellationEvaluationOutputComponents: u32 = 0,
        maxGeometryShaderInvocations: u32 = 0,
        maxGeometryInputComponents: u32 = 0,
        maxGeometryOutputComponents: u32 = 0,
        maxGeometryOutputVertices: u32 = 0,
        maxGeometryTotalOutputComponents: u32 = 0,
        maxFragmentInputComponents: u32 = 0,
        maxFragmentOutputAttachments: u32 = 0,
        maxFragmentDualSrcAttachments: u32 = 0,
        maxFragmentCombinedOutputResources: u32 = 0,
        maxComputeSharedMemorySize: u32 = 0,
        maxComputeWorkGroupCount: [3]u32 = @import("std").mem.zeroes([3]u32),
        maxComputeWorkGroupInvocations: u32 = 0,
        maxComputeWorkGroupSize: [3]u32 = @import("std").mem.zeroes([3]u32),
        subPixelPrecisionBits: u32 = 0,
        subTexelPrecisionBits: u32 = 0,
        mipmapPrecisionBits: u32 = 0,
        maxDrawIndexedIndexValue: u32 = 0,
        maxDrawIndirectCount: u32 = 0,
        maxSamplerLodBias: f32 = 0,
        maxSamplerAnisotropy: f32 = 0,
        maxViewports: u32 = 0,
        maxViewportDimensions: [2]u32 = @import("std").mem.zeroes([2]u32),
        viewportBoundsRange: [2]f32 = @import("std").mem.zeroes([2]f32),
        viewportSubPixelBits: u32 = 0,
        minMemoryMapAlignment: usize = 0,
        minTexelBufferOffsetAlignment: VkDeviceSize = 0,
        minUniformBufferOffsetAlignment: VkDeviceSize = 0,
        minStorageBufferOffsetAlignment: VkDeviceSize = 0,
        minTexelOffset: i32 = 0,
        maxTexelOffset: u32 = 0,
        minTexelGatherOffset: i32 = 0,
        maxTexelGatherOffset: u32 = 0,
        minInterpolationOffset: f32 = 0,
        maxInterpolationOffset: f32 = 0,
        subPixelInterpolationOffsetBits: u32 = 0,
        maxFramebufferWidth: u32 = 0,
        maxFramebufferHeight: u32 = 0,
        maxFramebufferLayers: u32 = 0,
        framebufferColorSampleCounts: VkSampleCountFlags = 0,
        framebufferDepthSampleCounts: VkSampleCountFlags = 0,
        framebufferStencilSampleCounts: VkSampleCountFlags = 0,
        framebufferNoAttachmentsSampleCounts: VkSampleCountFlags = 0,
        maxColorAttachments: u32 = 0,
        sampledImageColorSampleCounts: VkSampleCountFlags = 0,
        sampledImageIntegerSampleCounts: VkSampleCountFlags = 0,
        sampledImageDepthSampleCounts: VkSampleCountFlags = 0,
        sampledImageStencilSampleCounts: VkSampleCountFlags = 0,
        storageImageSampleCounts: VkSampleCountFlags = 0,
        maxSampleMaskWords: u32 = 0,
        timestampComputeAndGraphics: VkBool32 = 0,
        timestampPeriod: f32 = 0,
        maxClipDistances: u32 = 0,
        maxCullDistances: u32 = 0,
        maxCombinedClipAndCullDistances: u32 = 0,
        discreteQueuePriorities: u32 = 0,
        pointSizeRange: [2]f32 = @import("std").mem.zeroes([2]f32),
        lineWidthRange: [2]f32 = @import("std").mem.zeroes([2]f32),
        pointSizeGranularity: f32 = 0,
        lineWidthGranularity: f32 = 0,
        strictLines: VkBool32 = 0,
        standardSampleLocations: VkBool32 = 0,
        optimalBufferCopyOffsetAlignment: VkDeviceSize = 0,
        optimalBufferCopyRowPitchAlignment: VkDeviceSize = 0,
        nonCoherentAtomSize: VkDeviceSize = 0,
    };
    pub const VkPhysicalDeviceLimits = struct_VkPhysicalDeviceLimits;
    pub const struct_VkPhysicalDeviceMemoryProperties = extern struct {
        memoryTypeCount: u32 = 0,
        memoryTypes: [32]VkMemoryType = @import("std").mem.zeroes([32]VkMemoryType),
        memoryHeapCount: u32 = 0,
        memoryHeaps: [16]VkMemoryHeap = @import("std").mem.zeroes([16]VkMemoryHeap),
    };
    pub const VkPhysicalDeviceMemoryProperties = struct_VkPhysicalDeviceMemoryProperties;
    pub const struct_VkPhysicalDeviceSparseProperties = extern struct {
        residencyStandard2DBlockShape: VkBool32 = 0,
        residencyStandard2DMultisampleBlockShape: VkBool32 = 0,
        residencyStandard3DBlockShape: VkBool32 = 0,
        residencyAlignedMipSize: VkBool32 = 0,
        residencyNonResidentStrict: VkBool32 = 0,
    };
    pub const VkPhysicalDeviceSparseProperties = struct_VkPhysicalDeviceSparseProperties;
    pub const struct_VkPhysicalDeviceProperties = extern struct {
        apiVersion: u32 = 0,
        driverVersion: u32 = 0,
        vendorID: u32 = 0,
        deviceID: u32 = 0,
        deviceType: VkPhysicalDeviceType = @import("std").mem.zeroes(VkPhysicalDeviceType),
        deviceName: [256]u8 = @import("std").mem.zeroes([256]u8),
        pipelineCacheUUID: [16]u8 = @import("std").mem.zeroes([16]u8),
        limits: VkPhysicalDeviceLimits = @import("std").mem.zeroes(VkPhysicalDeviceLimits),
        sparseProperties: VkPhysicalDeviceSparseProperties = @import("std").mem.zeroes(VkPhysicalDeviceSparseProperties),
    };
    pub const VkPhysicalDeviceProperties = struct_VkPhysicalDeviceProperties;
    pub const struct_VkQueueFamilyProperties = extern struct {
        queueFlags: VkQueueFlags = 0,
        queueCount: u32 = 0,
        timestampValidBits: u32 = 0,
        minImageTransferGranularity: VkExtent3D = @import("std").mem.zeroes(VkExtent3D),
    };
    pub const VkQueueFamilyProperties = struct_VkQueueFamilyProperties;
    pub const struct_VkDeviceQueueCreateInfo = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        flags: VkDeviceQueueCreateFlags = 0,
        queueFamilyIndex: u32 = 0,
        queueCount: u32 = 0,
        pQueuePriorities: [*c]const f32 = null,
    };
    pub const VkDeviceQueueCreateInfo = struct_VkDeviceQueueCreateInfo;
    pub const struct_VkDeviceCreateInfo = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        flags: VkDeviceCreateFlags = 0,
        queueCreateInfoCount: u32 = 0,
        pQueueCreateInfos: [*c]const VkDeviceQueueCreateInfo = null,
        enabledLayerCount: u32 = 0,
        ppEnabledLayerNames: [*c]const [*c]const u8 = null,
        enabledExtensionCount: u32 = 0,
        ppEnabledExtensionNames: [*c]const [*c]const u8 = null,
        pEnabledFeatures: [*c]const VkPhysicalDeviceFeatures = null,
    };
    pub const VkDeviceCreateInfo = struct_VkDeviceCreateInfo;
    pub const struct_VkExtensionProperties = extern struct {
        extensionName: [256]u8 = @import("std").mem.zeroes([256]u8),
        specVersion: u32 = 0,
    };
    pub const VkExtensionProperties = struct_VkExtensionProperties;
    pub const struct_VkLayerProperties = extern struct {
        layerName: [256]u8 = @import("std").mem.zeroes([256]u8),
        specVersion: u32 = 0,
        implementationVersion: u32 = 0,
        description: [256]u8 = @import("std").mem.zeroes([256]u8),
    };
    pub const VkLayerProperties = struct_VkLayerProperties;
    pub const struct_VkSubmitInfo = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        waitSemaphoreCount: u32 = 0,
        pWaitSemaphores: [*c]const VkSemaphore = null,
        pWaitDstStageMask: [*c]const VkPipelineStageFlags = null,
        commandBufferCount: u32 = 0,
        pCommandBuffers: [*c]const VkCommandBuffer = null,
        signalSemaphoreCount: u32 = 0,
        pSignalSemaphores: [*c]const VkSemaphore = null,
    };
    pub const VkSubmitInfo = struct_VkSubmitInfo;
    pub const struct_VkMemoryAllocateInfo = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        allocationSize: VkDeviceSize = 0,
        memoryTypeIndex: u32 = 0,
    };
    pub const VkMemoryAllocateInfo = struct_VkMemoryAllocateInfo;
    pub const struct_VkMemoryRequirements = extern struct {
        size: VkDeviceSize = 0,
        alignment: VkDeviceSize = 0,
        memoryTypeBits: u32 = 0,
    };
    pub const VkMemoryRequirements = struct_VkMemoryRequirements;
    pub const struct_VkFenceCreateInfo = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        flags: VkFenceCreateFlags = 0,
    };
    pub const VkFenceCreateInfo = struct_VkFenceCreateInfo;
    pub const struct_VkSemaphoreCreateInfo = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        flags: VkSemaphoreCreateFlags = 0,
    };
    pub const VkSemaphoreCreateInfo = struct_VkSemaphoreCreateInfo;
    pub const struct_VkBufferCreateInfo = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        flags: VkBufferCreateFlags = 0,
        size: VkDeviceSize = 0,
        usage: VkBufferUsageFlags = 0,
        sharingMode: VkSharingMode = @import("std").mem.zeroes(VkSharingMode),
        queueFamilyIndexCount: u32 = 0,
        pQueueFamilyIndices: [*c]const u32 = null,
    };
    pub const VkBufferCreateInfo = struct_VkBufferCreateInfo;
    pub const struct_VkImageCreateInfo = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        flags: VkImageCreateFlags = 0,
        imageType: VkImageType = @import("std").mem.zeroes(VkImageType),
        format: VkFormat = @import("std").mem.zeroes(VkFormat),
        extent: VkExtent3D = @import("std").mem.zeroes(VkExtent3D),
        mipLevels: u32 = 0,
        arrayLayers: u32 = 0,
        samples: VkSampleCountFlagBits = @import("std").mem.zeroes(VkSampleCountFlagBits),
        tiling: VkImageTiling = @import("std").mem.zeroes(VkImageTiling),
        usage: VkImageUsageFlags = 0,
        sharingMode: VkSharingMode = @import("std").mem.zeroes(VkSharingMode),
        queueFamilyIndexCount: u32 = 0,
        pQueueFamilyIndices: [*c]const u32 = null,
        initialLayout: VkImageLayout = @import("std").mem.zeroes(VkImageLayout),
    };
    pub const VkImageCreateInfo = struct_VkImageCreateInfo;
    pub const struct_VkComponentMapping = extern struct {
        r: VkComponentSwizzle = @import("std").mem.zeroes(VkComponentSwizzle),
        g: VkComponentSwizzle = @import("std").mem.zeroes(VkComponentSwizzle),
        b: VkComponentSwizzle = @import("std").mem.zeroes(VkComponentSwizzle),
        a: VkComponentSwizzle = @import("std").mem.zeroes(VkComponentSwizzle),
    };
    pub const VkComponentMapping = struct_VkComponentMapping;
    pub const struct_VkImageViewCreateInfo = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        flags: VkImageViewCreateFlags = 0,
        image: VkImage = null,
        viewType: VkImageViewType = @import("std").mem.zeroes(VkImageViewType),
        format: VkFormat = @import("std").mem.zeroes(VkFormat),
        components: VkComponentMapping = @import("std").mem.zeroes(VkComponentMapping),
        subresourceRange: VkImageSubresourceRange = @import("std").mem.zeroes(VkImageSubresourceRange),
    };
    pub const VkImageViewCreateInfo = struct_VkImageViewCreateInfo;
    pub const struct_VkCommandPoolCreateInfo = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        flags: VkCommandPoolCreateFlags = 0,
        queueFamilyIndex: u32 = 0,
    };
    pub const VkCommandPoolCreateInfo = struct_VkCommandPoolCreateInfo;
    pub const struct_VkCommandBufferAllocateInfo = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        commandPool: VkCommandPool = null,
        level: VkCommandBufferLevel = @import("std").mem.zeroes(VkCommandBufferLevel),
        commandBufferCount: u32 = 0,
    };
    pub const VkCommandBufferAllocateInfo = struct_VkCommandBufferAllocateInfo;
    pub const struct_VkCommandBufferInheritanceInfo = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        renderPass: VkRenderPass = null,
        subpass: u32 = 0,
        framebuffer: VkFramebuffer = null,
        occlusionQueryEnable: VkBool32 = 0,
        queryFlags: VkQueryControlFlags = 0,
        pipelineStatistics: VkQueryPipelineStatisticFlags = 0,
    };
    pub const VkCommandBufferInheritanceInfo = struct_VkCommandBufferInheritanceInfo;
    pub const struct_VkCommandBufferBeginInfo = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        flags: VkCommandBufferUsageFlags = 0,
        pInheritanceInfo: [*c]const VkCommandBufferInheritanceInfo = null,
    };
    pub const VkCommandBufferBeginInfo = struct_VkCommandBufferBeginInfo;
    pub const struct_VkImageSubresourceLayers = extern struct {
        aspectMask: VkImageAspectFlags = 0,
        mipLevel: u32 = 0,
        baseArrayLayer: u32 = 0,
        layerCount: u32 = 0,
    };
    pub const VkImageSubresourceLayers = struct_VkImageSubresourceLayers;
    pub const struct_VkBufferImageCopy = extern struct {
        bufferOffset: VkDeviceSize = 0,
        bufferRowLength: u32 = 0,
        bufferImageHeight: u32 = 0,
        imageSubresource: VkImageSubresourceLayers = @import("std").mem.zeroes(VkImageSubresourceLayers),
        imageOffset: VkOffset3D = @import("std").mem.zeroes(VkOffset3D),
        imageExtent: VkExtent3D = @import("std").mem.zeroes(VkExtent3D),
    };
    pub const VkBufferImageCopy = struct_VkBufferImageCopy;
    pub const struct_VkShaderModuleCreateInfo = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        flags: VkShaderModuleCreateFlags = 0,
        codeSize: usize = 0,
        pCode: [*c]const u32 = null,
    };
    pub const VkShaderModuleCreateInfo = struct_VkShaderModuleCreateInfo;
    pub const struct_VkSpecializationMapEntry = extern struct {
        constantID: u32 = 0,
        offset: u32 = 0,
        size: usize = 0,
    };
    pub const VkSpecializationMapEntry = struct_VkSpecializationMapEntry;
    pub const struct_VkSpecializationInfo = extern struct {
        mapEntryCount: u32 = 0,
        pMapEntries: [*c]const VkSpecializationMapEntry = null,
        dataSize: usize = 0,
        pData: ?*const anyopaque = null,
    };
    pub const VkSpecializationInfo = struct_VkSpecializationInfo;
    pub const struct_VkPipelineShaderStageCreateInfo = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        flags: VkPipelineShaderStageCreateFlags = 0,
        stage: VkShaderStageFlagBits = @import("std").mem.zeroes(VkShaderStageFlagBits),
        module: VkShaderModule = null,
        pName: [*c]const u8 = null,
        pSpecializationInfo: [*c]const VkSpecializationInfo = null,
    };
    pub const VkPipelineShaderStageCreateInfo = struct_VkPipelineShaderStageCreateInfo;
    pub const struct_VkPushConstantRange = extern struct {
        stageFlags: VkShaderStageFlags = 0,
        offset: u32 = 0,
        size: u32 = 0,
    };
    pub const VkPushConstantRange = struct_VkPushConstantRange;
    pub const struct_VkPipelineLayoutCreateInfo = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        flags: VkPipelineLayoutCreateFlags = 0,
        setLayoutCount: u32 = 0,
        pSetLayouts: [*c]const VkDescriptorSetLayout = null,
        pushConstantRangeCount: u32 = 0,
        pPushConstantRanges: [*c]const VkPushConstantRange = null,
    };
    pub const VkPipelineLayoutCreateInfo = struct_VkPipelineLayoutCreateInfo;
    pub const VkSamplerCreateInfo = extern struct {
        sType: VkStructureType = 0,
        pNext: ?*const anyopaque = null,
        flags: VkSamplerCreateFlags = 0,
        magFilter: VkFilter = 0,
        minFilter: VkFilter = 0,
        mipmapMode: VkSamplerMipmapMode = 0,
        addressModeU: VkSamplerAddressMode = 0,
        addressModeV: VkSamplerAddressMode = 0,
        addressModeW: VkSamplerAddressMode = 0,
        mipLodBias: f32 = 0,
        anisotropyEnable: VkBool32 = 0,
        maxAnisotropy: f32 = 0,
        compareEnable: VkBool32 = 0,
        compareOp: VkCompareOp = 0,
        minLod: f32 = 0,
        maxLod: f32 = 0,
        borderColor: VkBorderColor = 0,
        unnormalizedCoordinates: VkBool32 = 0,
    };
    pub const VkDescriptorBufferInfo = extern struct {
        buffer: VkBuffer = null,
        offset: VkDeviceSize = 0,
        range: VkDeviceSize = 0,
    };
    pub const VkDescriptorImageInfo = extern struct {
        sampler: VkSampler = null,
        imageView: VkImageView = null,
        imageLayout: VkImageLayout = 0,
    };
    pub const VkDescriptorPoolSize = extern struct {
        type: VkDescriptorType = 0,
        descriptorCount: u32 = 0,
    };
    pub const VkDescriptorPoolCreateInfo = extern struct {
        sType: VkStructureType = 0,
        pNext: ?*const anyopaque = null,
        flags: VkDescriptorPoolCreateFlags = 0,
        maxSets: u32 = 0,
        poolSizeCount: u32 = 0,
        pPoolSizes: [*c]const VkDescriptorPoolSize = null,
    };
    pub const VkDescriptorSetAllocateInfo = extern struct {
        sType: VkStructureType = 0,
        pNext: ?*const anyopaque = null,
        descriptorPool: VkDescriptorPool = null,
        descriptorSetCount: u32 = 0,
        pSetLayouts: [*c]const VkDescriptorSetLayout = null,
    };
    pub const VkDescriptorSetLayoutBinding = extern struct {
        binding: u32 = 0,
        descriptorType: VkDescriptorType = 0,
        descriptorCount: u32 = 0,
        stageFlags: VkShaderStageFlags = 0,
        pImmutableSamplers: [*c]const VkSampler = null,
    };
    pub const VkDescriptorSetLayoutCreateInfo = extern struct {
        sType: VkStructureType = 0,
        pNext: ?*const anyopaque = null,
        flags: VkDescriptorSetLayoutCreateFlags = 0,
        bindingCount: u32 = 0,
        pBindings: [*c]const VkDescriptorSetLayoutBinding = null,
    };
    pub const VkWriteDescriptorSet = extern struct {
        sType: VkStructureType = 0,
        pNext: ?*const anyopaque = null,
        dstSet: VkDescriptorSet = null,
        dstBinding: u32 = 0,
        dstArrayElement: u32 = 0,
        descriptorCount: u32 = 0,
        descriptorType: VkDescriptorType = 0,
        pImageInfo: [*c]const VkDescriptorImageInfo = null,
        pBufferInfo: [*c]const VkDescriptorBufferInfo = null,
        pTexelBufferView: [*c]const VkBufferView = null,
    };
    pub const VkCopyDescriptorSet = extern struct {
        sType: VkStructureType = 0,
        pNext: ?*const anyopaque = null,
        srcSet: VkDescriptorSet = null,
        srcBinding: u32 = 0,
        srcArrayElement: u32 = 0,
        dstSet: VkDescriptorSet = null,
        dstBinding: u32 = 0,
        dstArrayElement: u32 = 0,
        descriptorCount: u32 = 0,
    };
    pub const union_VkClearColorValue = extern union {
        float32: [4]f32,
        int32: [4]i32,
        uint32: [4]u32,
    };
    pub const VkClearColorValue = union_VkClearColorValue;
    pub const struct_VkVertexInputBindingDescription = extern struct {
        binding: u32 = 0,
        stride: u32 = 0,
        inputRate: VkVertexInputRate = @import("std").mem.zeroes(VkVertexInputRate),
    };
    pub const VkVertexInputBindingDescription = struct_VkVertexInputBindingDescription;
    pub const struct_VkVertexInputAttributeDescription = extern struct {
        location: u32 = 0,
        binding: u32 = 0,
        format: VkFormat = @import("std").mem.zeroes(VkFormat),
        offset: u32 = 0,
    };
    pub const VkVertexInputAttributeDescription = struct_VkVertexInputAttributeDescription;
    pub const struct_VkPipelineVertexInputStateCreateInfo = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        flags: VkPipelineVertexInputStateCreateFlags = 0,
        vertexBindingDescriptionCount: u32 = 0,
        pVertexBindingDescriptions: [*c]const VkVertexInputBindingDescription = null,
        vertexAttributeDescriptionCount: u32 = 0,
        pVertexAttributeDescriptions: [*c]const VkVertexInputAttributeDescription = null,
    };
    pub const VkPipelineVertexInputStateCreateInfo = struct_VkPipelineVertexInputStateCreateInfo;
    pub const struct_VkPipelineInputAssemblyStateCreateInfo = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        flags: VkPipelineInputAssemblyStateCreateFlags = 0,
        topology: VkPrimitiveTopology = @import("std").mem.zeroes(VkPrimitiveTopology),
        primitiveRestartEnable: VkBool32 = 0,
    };
    pub const VkPipelineInputAssemblyStateCreateInfo = struct_VkPipelineInputAssemblyStateCreateInfo;
    pub const struct_VkPipelineTessellationStateCreateInfo = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        flags: VkPipelineTessellationStateCreateFlags = 0,
        patchControlPoints: u32 = 0,
    };
    pub const VkPipelineTessellationStateCreateInfo = struct_VkPipelineTessellationStateCreateInfo;
    pub const struct_VkViewport = extern struct {
        x: f32 = 0,
        y: f32 = 0,
        width: f32 = 0,
        height: f32 = 0,
        minDepth: f32 = 0,
        maxDepth: f32 = 0,
    };
    pub const VkViewport = struct_VkViewport;
    pub const struct_VkPipelineViewportStateCreateInfo = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        flags: VkPipelineViewportStateCreateFlags = 0,
        viewportCount: u32 = 0,
        pViewports: [*c]const VkViewport = null,
        scissorCount: u32 = 0,
        pScissors: [*c]const VkRect2D = null,
    };
    pub const VkPipelineViewportStateCreateInfo = struct_VkPipelineViewportStateCreateInfo;
    pub const struct_VkPipelineRasterizationStateCreateInfo = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        flags: VkPipelineRasterizationStateCreateFlags = 0,
        depthClampEnable: VkBool32 = 0,
        rasterizerDiscardEnable: VkBool32 = 0,
        polygonMode: VkPolygonMode = @import("std").mem.zeroes(VkPolygonMode),
        cullMode: VkCullModeFlags = 0,
        frontFace: VkFrontFace = @import("std").mem.zeroes(VkFrontFace),
        depthBiasEnable: VkBool32 = 0,
        depthBiasConstantFactor: f32 = 0,
        depthBiasClamp: f32 = 0,
        depthBiasSlopeFactor: f32 = 0,
        lineWidth: f32 = 0,
    };
    pub const VkPipelineRasterizationStateCreateInfo = struct_VkPipelineRasterizationStateCreateInfo;
    pub const struct_VkPipelineMultisampleStateCreateInfo = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        flags: VkPipelineMultisampleStateCreateFlags = 0,
        rasterizationSamples: VkSampleCountFlagBits = @import("std").mem.zeroes(VkSampleCountFlagBits),
        sampleShadingEnable: VkBool32 = 0,
        minSampleShading: f32 = 0,
        pSampleMask: [*c]const VkSampleMask = null,
        alphaToCoverageEnable: VkBool32 = 0,
        alphaToOneEnable: VkBool32 = 0,
    };
    pub const VkPipelineMultisampleStateCreateInfo = struct_VkPipelineMultisampleStateCreateInfo;
    pub const struct_VkStencilOpState = extern struct {
        failOp: VkStencilOp = @import("std").mem.zeroes(VkStencilOp),
        passOp: VkStencilOp = @import("std").mem.zeroes(VkStencilOp),
        depthFailOp: VkStencilOp = @import("std").mem.zeroes(VkStencilOp),
        compareOp: VkCompareOp = @import("std").mem.zeroes(VkCompareOp),
        compareMask: u32 = 0,
        writeMask: u32 = 0,
        reference: u32 = 0,
    };
    pub const VkStencilOpState = struct_VkStencilOpState;
    pub const struct_VkPipelineDepthStencilStateCreateInfo = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        flags: VkPipelineDepthStencilStateCreateFlags = 0,
        depthTestEnable: VkBool32 = 0,
        depthWriteEnable: VkBool32 = 0,
        depthCompareOp: VkCompareOp = @import("std").mem.zeroes(VkCompareOp),
        depthBoundsTestEnable: VkBool32 = 0,
        stencilTestEnable: VkBool32 = 0,
        front: VkStencilOpState = @import("std").mem.zeroes(VkStencilOpState),
        back: VkStencilOpState = @import("std").mem.zeroes(VkStencilOpState),
        minDepthBounds: f32 = 0,
        maxDepthBounds: f32 = 0,
    };
    pub const VkPipelineDepthStencilStateCreateInfo = struct_VkPipelineDepthStencilStateCreateInfo;
    pub const struct_VkPipelineColorBlendAttachmentState = extern struct {
        blendEnable: VkBool32 = 0,
        srcColorBlendFactor: VkBlendFactor = @import("std").mem.zeroes(VkBlendFactor),
        dstColorBlendFactor: VkBlendFactor = @import("std").mem.zeroes(VkBlendFactor),
        colorBlendOp: VkBlendOp = @import("std").mem.zeroes(VkBlendOp),
        srcAlphaBlendFactor: VkBlendFactor = @import("std").mem.zeroes(VkBlendFactor),
        dstAlphaBlendFactor: VkBlendFactor = @import("std").mem.zeroes(VkBlendFactor),
        alphaBlendOp: VkBlendOp = @import("std").mem.zeroes(VkBlendOp),
        colorWriteMask: VkColorComponentFlags = 0,
    };
    pub const VkPipelineColorBlendAttachmentState = struct_VkPipelineColorBlendAttachmentState;
    pub const struct_VkPipelineColorBlendStateCreateInfo = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        flags: VkPipelineColorBlendStateCreateFlags = 0,
        logicOpEnable: VkBool32 = 0,
        logicOp: VkLogicOp = @import("std").mem.zeroes(VkLogicOp),
        attachmentCount: u32 = 0,
        pAttachments: [*c]const VkPipelineColorBlendAttachmentState = null,
        blendConstants: [4]f32 = @import("std").mem.zeroes([4]f32),
    };
    pub const VkPipelineColorBlendStateCreateInfo = struct_VkPipelineColorBlendStateCreateInfo;
    pub const struct_VkPipelineDynamicStateCreateInfo = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        flags: VkPipelineDynamicStateCreateFlags = 0,
        dynamicStateCount: u32 = 0,
        pDynamicStates: [*c]const VkDynamicState = null,
    };
    pub const VkPipelineDynamicStateCreateInfo = struct_VkPipelineDynamicStateCreateInfo;
    pub const struct_VkGraphicsPipelineCreateInfo = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        flags: VkPipelineCreateFlags = 0,
        stageCount: u32 = 0,
        pStages: [*c]const VkPipelineShaderStageCreateInfo = null,
        pVertexInputState: [*c]const VkPipelineVertexInputStateCreateInfo = null,
        pInputAssemblyState: [*c]const VkPipelineInputAssemblyStateCreateInfo = null,
        pTessellationState: [*c]const VkPipelineTessellationStateCreateInfo = null,
        pViewportState: [*c]const VkPipelineViewportStateCreateInfo = null,
        pRasterizationState: [*c]const VkPipelineRasterizationStateCreateInfo = null,
        pMultisampleState: [*c]const VkPipelineMultisampleStateCreateInfo = null,
        pDepthStencilState: [*c]const VkPipelineDepthStencilStateCreateInfo = null,
        pColorBlendState: [*c]const VkPipelineColorBlendStateCreateInfo = null,
        pDynamicState: [*c]const VkPipelineDynamicStateCreateInfo = null,
        layout: VkPipelineLayout = null,
        renderPass: VkRenderPass = null,
        subpass: u32 = 0,
        basePipelineHandle: VkPipeline = null,
        basePipelineIndex: i32 = 0,
    };
    pub const VkGraphicsPipelineCreateInfo = struct_VkGraphicsPipelineCreateInfo;
    pub const struct_VkAttachmentDescription = extern struct {
        flags: VkAttachmentDescriptionFlags = 0,
        format: VkFormat = @import("std").mem.zeroes(VkFormat),
        samples: VkSampleCountFlagBits = @import("std").mem.zeroes(VkSampleCountFlagBits),
        loadOp: VkAttachmentLoadOp = @import("std").mem.zeroes(VkAttachmentLoadOp),
        storeOp: VkAttachmentStoreOp = @import("std").mem.zeroes(VkAttachmentStoreOp),
        stencilLoadOp: VkAttachmentLoadOp = @import("std").mem.zeroes(VkAttachmentLoadOp),
        stencilStoreOp: VkAttachmentStoreOp = @import("std").mem.zeroes(VkAttachmentStoreOp),
        initialLayout: VkImageLayout = @import("std").mem.zeroes(VkImageLayout),
        finalLayout: VkImageLayout = @import("std").mem.zeroes(VkImageLayout),
    };
    pub const VkAttachmentDescription = struct_VkAttachmentDescription;
    pub const struct_VkAttachmentReference = extern struct {
        attachment: u32 = 0,
        layout: VkImageLayout = @import("std").mem.zeroes(VkImageLayout),
    };
    pub const VkAttachmentReference = struct_VkAttachmentReference;
    pub const struct_VkFramebufferCreateInfo = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        flags: VkFramebufferCreateFlags = 0,
        renderPass: VkRenderPass = null,
        attachmentCount: u32 = 0,
        pAttachments: [*c]const VkImageView = null,
        width: u32 = 0,
        height: u32 = 0,
        layers: u32 = 0,
    };
    pub const VkFramebufferCreateInfo = struct_VkFramebufferCreateInfo;
    pub const struct_VkSubpassDescription = extern struct {
        flags: VkSubpassDescriptionFlags = 0,
        pipelineBindPoint: VkPipelineBindPoint = @import("std").mem.zeroes(VkPipelineBindPoint),
        inputAttachmentCount: u32 = 0,
        pInputAttachments: [*c]const VkAttachmentReference = null,
        colorAttachmentCount: u32 = 0,
        pColorAttachments: [*c]const VkAttachmentReference = null,
        pResolveAttachments: [*c]const VkAttachmentReference = null,
        pDepthStencilAttachment: [*c]const VkAttachmentReference = null,
        preserveAttachmentCount: u32 = 0,
        pPreserveAttachments: [*c]const u32 = null,
    };
    pub const VkSubpassDescription = struct_VkSubpassDescription;
    pub const struct_VkSubpassDependency = extern struct {
        srcSubpass: u32 = 0,
        dstSubpass: u32 = 0,
        srcStageMask: VkPipelineStageFlags = 0,
        dstStageMask: VkPipelineStageFlags = 0,
        srcAccessMask: VkAccessFlags = 0,
        dstAccessMask: VkAccessFlags = 0,
        dependencyFlags: VkDependencyFlags = 0,
    };
    pub const VkSubpassDependency = struct_VkSubpassDependency;
    pub const struct_VkRenderPassCreateInfo = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        flags: VkRenderPassCreateFlags = 0,
        attachmentCount: u32 = 0,
        pAttachments: [*c]const VkAttachmentDescription = null,
        subpassCount: u32 = 0,
        pSubpasses: [*c]const VkSubpassDescription = null,
        dependencyCount: u32 = 0,
        pDependencies: [*c]const VkSubpassDependency = null,
    };
    pub const VkRenderPassCreateInfo = struct_VkRenderPassCreateInfo;
    pub const struct_VkClearDepthStencilValue = extern struct {
        depth: f32 = 0,
        stencil: u32 = 0,
    };
    pub const VkClearDepthStencilValue = struct_VkClearDepthStencilValue;
    pub const union_VkClearValue = extern union {
        color: VkClearColorValue,
        depthStencil: VkClearDepthStencilValue,
    };
    pub const VkClearValue = union_VkClearValue;
    pub const struct_VkRenderPassBeginInfo = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        renderPass: VkRenderPass = null,
        framebuffer: VkFramebuffer = null,
        renderArea: VkRect2D = @import("std").mem.zeroes(VkRect2D),
        clearValueCount: u32 = 0,
        pClearValues: [*c]const VkClearValue = null,
    };
    pub const VkRenderPassBeginInfo = struct_VkRenderPassBeginInfo;
    pub fn vkCreateInstance(a0: [*c]const VkInstanceCreateInfo, a1: [*c]const VkAllocationCallbacks, a2: [*c]VkInstance) VkResult {
        return dispatch.global.vkCreateInstance.?(a0, a1, a2);
    }
    pub fn vkDestroyInstance(a0: VkInstance, a1: [*c]const VkAllocationCallbacks) void {
        dispatch.instance.vkDestroyInstance.?(a0, a1);
    }
    pub fn vkEnumeratePhysicalDevices(a0: VkInstance, a1: [*c]u32, a2: [*c]VkPhysicalDevice) VkResult {
        return dispatch.instance.vkEnumeratePhysicalDevices.?(a0, a1, a2);
    }
    pub fn vkGetPhysicalDeviceFeatures(a0: VkPhysicalDevice, a1: [*c]VkPhysicalDeviceFeatures) void {
        dispatch.instance.vkGetPhysicalDeviceFeatures.?(a0, a1);
    }
    pub fn vkGetPhysicalDeviceFormatProperties(a0: VkPhysicalDevice, a1: VkFormat, a2: [*c]VkFormatProperties) void {
        dispatch.instance.vkGetPhysicalDeviceFormatProperties.?(a0, a1, a2);
    }
    pub fn vkGetPhysicalDeviceProperties(a0: VkPhysicalDevice, a1: [*c]VkPhysicalDeviceProperties) void {
        dispatch.instance.vkGetPhysicalDeviceProperties.?(a0, a1);
    }
    pub fn vkGetPhysicalDeviceQueueFamilyProperties(a0: VkPhysicalDevice, a1: [*c]u32, a2: [*c]VkQueueFamilyProperties) void {
        dispatch.instance.vkGetPhysicalDeviceQueueFamilyProperties.?(a0, a1, a2);
    }
    pub fn vkGetPhysicalDeviceMemoryProperties(a0: VkPhysicalDevice, a1: [*c]VkPhysicalDeviceMemoryProperties) void {
        dispatch.instance.vkGetPhysicalDeviceMemoryProperties.?(a0, a1);
    }
    pub fn vkGetInstanceProcAddr(instance: VkInstance, pName: [*:0]const u8) PFN_vkVoidFunction {
        const gipa = dispatch.get_instance_proc_addr orelse return null;
        return @ptrCast(gipa(@ptrCast(instance), pName));
    }
    pub fn vkCreateDevice(a0: VkPhysicalDevice, a1: [*c]const VkDeviceCreateInfo, a2: [*c]const VkAllocationCallbacks, a3: [*c]VkDevice) VkResult {
        return dispatch.instance.vkCreateDevice.?(a0, a1, a2, a3);
    }
    pub fn vkDestroyDevice(a0: VkDevice, a1: [*c]const VkAllocationCallbacks) void {
        dispatch.device.vkDestroyDevice.?(a0, a1);
    }
    pub fn vkEnumerateInstanceExtensionProperties(a0: [*c]const u8, a1: [*c]u32, a2: [*c]VkExtensionProperties) VkResult {
        return dispatch.global.vkEnumerateInstanceExtensionProperties.?(a0, a1, a2);
    }
    pub fn vkEnumerateDeviceExtensionProperties(a0: VkPhysicalDevice, a1: [*c]const u8, a2: [*c]u32, a3: [*c]VkExtensionProperties) VkResult {
        return dispatch.instance.vkEnumerateDeviceExtensionProperties.?(a0, a1, a2, a3);
    }
    pub fn vkEnumerateInstanceLayerProperties(a0: [*c]u32, a1: [*c]VkLayerProperties) VkResult {
        return dispatch.global.vkEnumerateInstanceLayerProperties.?(a0, a1);
    }
    pub fn vkGetDeviceQueue(a0: VkDevice, a1: u32, a2: u32, a3: [*c]VkQueue) void {
        dispatch.device.vkGetDeviceQueue.?(a0, a1, a2, a3);
    }
    pub fn vkQueueSubmit(a0: VkQueue, a1: u32, a2: [*c]const VkSubmitInfo, a3: VkFence) VkResult {
        return dispatch.device.vkQueueSubmit.?(a0, a1, a2, a3);
    }
    pub fn vkDeviceWaitIdle(a0: VkDevice) VkResult {
        return dispatch.device.vkDeviceWaitIdle.?(a0);
    }
    pub fn vkAllocateMemory(a0: VkDevice, a1: [*c]const VkMemoryAllocateInfo, a2: [*c]const VkAllocationCallbacks, a3: [*c]VkDeviceMemory) VkResult {
        return dispatch.device.vkAllocateMemory.?(a0, a1, a2, a3);
    }
    pub fn vkFreeMemory(a0: VkDevice, a1: VkDeviceMemory, a2: [*c]const VkAllocationCallbacks) void {
        dispatch.device.vkFreeMemory.?(a0, a1, a2);
    }
    pub fn vkMapMemory(a0: VkDevice, a1: VkDeviceMemory, a2: VkDeviceSize, a3: VkDeviceSize, a4: VkMemoryMapFlags, a5: [*c]?*anyopaque) VkResult {
        return dispatch.device.vkMapMemory.?(a0, a1, a2, a3, a4, a5);
    }
    pub fn vkUnmapMemory(a0: VkDevice, a1: VkDeviceMemory) void {
        dispatch.device.vkUnmapMemory.?(a0, a1);
    }
    pub fn vkBindBufferMemory(a0: VkDevice, a1: VkBuffer, a2: VkDeviceMemory, a3: VkDeviceSize) VkResult {
        return dispatch.device.vkBindBufferMemory.?(a0, a1, a2, a3);
    }
    pub fn vkBindImageMemory(a0: VkDevice, a1: VkImage, a2: VkDeviceMemory, a3: VkDeviceSize) VkResult {
        return dispatch.device.vkBindImageMemory.?(a0, a1, a2, a3);
    }
    pub fn vkGetBufferMemoryRequirements(a0: VkDevice, a1: VkBuffer, a2: [*c]VkMemoryRequirements) void {
        dispatch.device.vkGetBufferMemoryRequirements.?(a0, a1, a2);
    }
    pub fn vkGetImageMemoryRequirements(a0: VkDevice, a1: VkImage, a2: [*c]VkMemoryRequirements) void {
        dispatch.device.vkGetImageMemoryRequirements.?(a0, a1, a2);
    }
    pub fn vkCreateFence(a0: VkDevice, a1: [*c]const VkFenceCreateInfo, a2: [*c]const VkAllocationCallbacks, a3: [*c]VkFence) VkResult {
        return dispatch.device.vkCreateFence.?(a0, a1, a2, a3);
    }
    pub fn vkDestroyFence(a0: VkDevice, a1: VkFence, a2: [*c]const VkAllocationCallbacks) void {
        dispatch.device.vkDestroyFence.?(a0, a1, a2);
    }
    pub fn vkResetFences(a0: VkDevice, a1: u32, a2: [*c]const VkFence) VkResult {
        return dispatch.device.vkResetFences.?(a0, a1, a2);
    }
    pub fn vkWaitForFences(a0: VkDevice, a1: u32, a2: [*c]const VkFence, a3: VkBool32, a4: u64) VkResult {
        return dispatch.device.vkWaitForFences.?(a0, a1, a2, a3, a4);
    }
    pub fn vkCreateSemaphore(a0: VkDevice, a1: [*c]const VkSemaphoreCreateInfo, a2: [*c]const VkAllocationCallbacks, a3: [*c]VkSemaphore) VkResult {
        return dispatch.device.vkCreateSemaphore.?(a0, a1, a2, a3);
    }
    pub fn vkDestroySemaphore(a0: VkDevice, a1: VkSemaphore, a2: [*c]const VkAllocationCallbacks) void {
        dispatch.device.vkDestroySemaphore.?(a0, a1, a2);
    }
    pub fn vkCreateBuffer(a0: VkDevice, a1: [*c]const VkBufferCreateInfo, a2: [*c]const VkAllocationCallbacks, a3: [*c]VkBuffer) VkResult {
        return dispatch.device.vkCreateBuffer.?(a0, a1, a2, a3);
    }
    pub fn vkDestroyBuffer(a0: VkDevice, a1: VkBuffer, a2: [*c]const VkAllocationCallbacks) void {
        dispatch.device.vkDestroyBuffer.?(a0, a1, a2);
    }
    pub fn vkCreateImage(a0: VkDevice, a1: [*c]const VkImageCreateInfo, a2: [*c]const VkAllocationCallbacks, a3: [*c]VkImage) VkResult {
        return dispatch.device.vkCreateImage.?(a0, a1, a2, a3);
    }
    pub fn vkDestroyImage(a0: VkDevice, a1: VkImage, a2: [*c]const VkAllocationCallbacks) void {
        dispatch.device.vkDestroyImage.?(a0, a1, a2);
    }
    pub fn vkCreateImageView(a0: VkDevice, a1: [*c]const VkImageViewCreateInfo, a2: [*c]const VkAllocationCallbacks, a3: [*c]VkImageView) VkResult {
        return dispatch.device.vkCreateImageView.?(a0, a1, a2, a3);
    }
    pub fn vkDestroyImageView(a0: VkDevice, a1: VkImageView, a2: [*c]const VkAllocationCallbacks) void {
        dispatch.device.vkDestroyImageView.?(a0, a1, a2);
    }
    pub fn vkCreateCommandPool(a0: VkDevice, a1: [*c]const VkCommandPoolCreateInfo, a2: [*c]const VkAllocationCallbacks, a3: [*c]VkCommandPool) VkResult {
        return dispatch.device.vkCreateCommandPool.?(a0, a1, a2, a3);
    }
    pub fn vkDestroyCommandPool(a0: VkDevice, a1: VkCommandPool, a2: [*c]const VkAllocationCallbacks) void {
        dispatch.device.vkDestroyCommandPool.?(a0, a1, a2);
    }
    pub fn vkAllocateCommandBuffers(a0: VkDevice, a1: [*c]const VkCommandBufferAllocateInfo, a2: [*c]VkCommandBuffer) VkResult {
        return dispatch.device.vkAllocateCommandBuffers.?(a0, a1, a2);
    }
    pub fn vkFreeCommandBuffers(a0: VkDevice, a1: VkCommandPool, a2: u32, a3: [*c]const VkCommandBuffer) void {
        dispatch.device.vkFreeCommandBuffers.?(a0, a1, a2, a3);
    }
    pub fn vkBeginCommandBuffer(a0: VkCommandBuffer, a1: [*c]const VkCommandBufferBeginInfo) VkResult {
        return dispatch.device.vkBeginCommandBuffer.?(a0, a1);
    }
    pub fn vkEndCommandBuffer(a0: VkCommandBuffer) VkResult {
        return dispatch.device.vkEndCommandBuffer.?(a0);
    }
    pub fn vkResetCommandBuffer(a0: VkCommandBuffer, a1: VkCommandBufferResetFlags) VkResult {
        return dispatch.device.vkResetCommandBuffer.?(a0, a1);
    }
    pub fn vkCmdCopyImageToBuffer(a0: VkCommandBuffer, a1: VkImage, a2: VkImageLayout, a3: VkBuffer, a4: u32, a5: [*c]const VkBufferImageCopy) void {
        dispatch.device.vkCmdCopyImageToBuffer.?(a0, a1, a2, a3, a4, a5);
    }
    pub fn vkCmdCopyBufferToImage(a0: VkCommandBuffer, a1: VkBuffer, a2: VkImage, a3: VkImageLayout, a4: u32, a5: [*c]const VkBufferImageCopy) void {
        dispatch.device.vkCmdCopyBufferToImage.?(a0, a1, a2, a3, a4, a5);
    }
    pub fn vkCmdPipelineBarrier(a0: VkCommandBuffer, a1: VkPipelineStageFlags, a2: VkPipelineStageFlags, a3: VkDependencyFlags, a4: u32, a5: [*c]const VkMemoryBarrier, a6: u32, a7: [*c]const VkBufferMemoryBarrier, a8: u32, a9: [*c]const VkImageMemoryBarrier) void {
        dispatch.device.vkCmdPipelineBarrier.?(a0, a1, a2, a3, a4, a5, a6, a7, a8, a9);
    }
    pub fn vkCreateSampler(a0: VkDevice, a1: [*c]const VkSamplerCreateInfo, a2: [*c]const VkAllocationCallbacks, a3: [*c]VkSampler) VkResult {
        return dispatch.device.vkCreateSampler.?(a0, a1, a2, a3);
    }
    pub fn vkDestroySampler(a0: VkDevice, a1: VkSampler, a2: [*c]const VkAllocationCallbacks) void {
        dispatch.device.vkDestroySampler.?(a0, a1, a2);
    }
    pub fn vkCreateDescriptorSetLayout(a0: VkDevice, a1: [*c]const VkDescriptorSetLayoutCreateInfo, a2: [*c]const VkAllocationCallbacks, a3: [*c]VkDescriptorSetLayout) VkResult {
        return dispatch.device.vkCreateDescriptorSetLayout.?(a0, a1, a2, a3);
    }
    pub fn vkDestroyDescriptorSetLayout(a0: VkDevice, a1: VkDescriptorSetLayout, a2: [*c]const VkAllocationCallbacks) void {
        dispatch.device.vkDestroyDescriptorSetLayout.?(a0, a1, a2);
    }
    pub fn vkCreateDescriptorPool(a0: VkDevice, a1: [*c]const VkDescriptorPoolCreateInfo, a2: [*c]const VkAllocationCallbacks, a3: [*c]VkDescriptorPool) VkResult {
        return dispatch.device.vkCreateDescriptorPool.?(a0, a1, a2, a3);
    }
    pub fn vkDestroyDescriptorPool(a0: VkDevice, a1: VkDescriptorPool, a2: [*c]const VkAllocationCallbacks) void {
        dispatch.device.vkDestroyDescriptorPool.?(a0, a1, a2);
    }
    pub fn vkAllocateDescriptorSets(a0: VkDevice, a1: [*c]const VkDescriptorSetAllocateInfo, a2: [*c]VkDescriptorSet) VkResult {
        return dispatch.device.vkAllocateDescriptorSets.?(a0, a1, a2);
    }
    pub fn vkUpdateDescriptorSets(a0: VkDevice, a1: u32, a2: [*c]const VkWriteDescriptorSet, a3: u32, a4: [*c]const VkCopyDescriptorSet) void {
        dispatch.device.vkUpdateDescriptorSets.?(a0, a1, a2, a3, a4);
    }
    pub fn vkCmdBindDescriptorSets(a0: VkCommandBuffer, a1: VkPipelineBindPoint, a2: VkPipelineLayout, a3: u32, a4: u32, a5: [*c]const VkDescriptorSet, a6: u32, a7: [*c]const u32) void {
        dispatch.device.vkCmdBindDescriptorSets.?(a0, a1, a2, a3, a4, a5, a6, a7);
    }
    pub fn vkCreateShaderModule(a0: VkDevice, a1: [*c]const VkShaderModuleCreateInfo, a2: [*c]const VkAllocationCallbacks, a3: [*c]VkShaderModule) VkResult {
        return dispatch.device.vkCreateShaderModule.?(a0, a1, a2, a3);
    }
    pub fn vkDestroyShaderModule(a0: VkDevice, a1: VkShaderModule, a2: [*c]const VkAllocationCallbacks) void {
        dispatch.device.vkDestroyShaderModule.?(a0, a1, a2);
    }
    pub fn vkDestroyPipeline(a0: VkDevice, a1: VkPipeline, a2: [*c]const VkAllocationCallbacks) void {
        dispatch.device.vkDestroyPipeline.?(a0, a1, a2);
    }
    pub fn vkCreatePipelineLayout(a0: VkDevice, a1: [*c]const VkPipelineLayoutCreateInfo, a2: [*c]const VkAllocationCallbacks, a3: [*c]VkPipelineLayout) VkResult {
        return dispatch.device.vkCreatePipelineLayout.?(a0, a1, a2, a3);
    }
    pub fn vkDestroyPipelineLayout(a0: VkDevice, a1: VkPipelineLayout, a2: [*c]const VkAllocationCallbacks) void {
        dispatch.device.vkDestroyPipelineLayout.?(a0, a1, a2);
    }
    pub fn vkCmdBindPipeline(a0: VkCommandBuffer, a1: VkPipelineBindPoint, a2: VkPipeline) void {
        dispatch.device.vkCmdBindPipeline.?(a0, a1, a2);
    }
    pub fn vkCmdPushConstants(a0: VkCommandBuffer, a1: VkPipelineLayout, a2: VkShaderStageFlags, a3: u32, a4: u32, a5: ?*const anyopaque) void {
        dispatch.device.vkCmdPushConstants.?(a0, a1, a2, a3, a4, a5);
    }
    pub fn vkCreateGraphicsPipelines(a0: VkDevice, a1: VkPipelineCache, a2: u32, a3: [*c]const VkGraphicsPipelineCreateInfo, a4: [*c]const VkAllocationCallbacks, a5: [*c]VkPipeline) VkResult {
        return dispatch.device.vkCreateGraphicsPipelines.?(a0, a1, a2, a3, a4, a5);
    }
    pub fn vkCreateFramebuffer(a0: VkDevice, a1: [*c]const VkFramebufferCreateInfo, a2: [*c]const VkAllocationCallbacks, a3: [*c]VkFramebuffer) VkResult {
        return dispatch.device.vkCreateFramebuffer.?(a0, a1, a2, a3);
    }
    pub fn vkDestroyFramebuffer(a0: VkDevice, a1: VkFramebuffer, a2: [*c]const VkAllocationCallbacks) void {
        dispatch.device.vkDestroyFramebuffer.?(a0, a1, a2);
    }
    pub fn vkCreateRenderPass(a0: VkDevice, a1: [*c]const VkRenderPassCreateInfo, a2: [*c]const VkAllocationCallbacks, a3: [*c]VkRenderPass) VkResult {
        return dispatch.device.vkCreateRenderPass.?(a0, a1, a2, a3);
    }
    pub fn vkDestroyRenderPass(a0: VkDevice, a1: VkRenderPass, a2: [*c]const VkAllocationCallbacks) void {
        dispatch.device.vkDestroyRenderPass.?(a0, a1, a2);
    }
    pub fn vkCmdSetViewport(a0: VkCommandBuffer, a1: u32, a2: u32, a3: [*c]const VkViewport) void {
        dispatch.device.vkCmdSetViewport.?(a0, a1, a2, a3);
    }
    pub fn vkCmdSetScissor(a0: VkCommandBuffer, a1: u32, a2: u32, a3: [*c]const VkRect2D) void {
        dispatch.device.vkCmdSetScissor.?(a0, a1, a2, a3);
    }
    pub fn vkCmdBindIndexBuffer(a0: VkCommandBuffer, a1: VkBuffer, a2: VkDeviceSize, a3: VkIndexType) void {
        dispatch.device.vkCmdBindIndexBuffer.?(a0, a1, a2, a3);
    }
    pub fn vkCmdBindVertexBuffers(a0: VkCommandBuffer, a1: u32, a2: u32, a3: [*c]const VkBuffer, a4: [*c]const VkDeviceSize) void {
        dispatch.device.vkCmdBindVertexBuffers.?(a0, a1, a2, a3, a4);
    }
    pub fn vkCmdDraw(a0: VkCommandBuffer, a1: u32, a2: u32, a3: u32, a4: u32) void {
        dispatch.device.vkCmdDraw.?(a0, a1, a2, a3, a4);
    }
    pub fn vkCmdDrawIndexed(a0: VkCommandBuffer, a1: u32, a2: u32, a3: u32, a4: i32, a5: u32) void {
        dispatch.device.vkCmdDrawIndexed.?(a0, a1, a2, a3, a4, a5);
    }
    pub fn vkCmdBeginRenderPass(a0: VkCommandBuffer, a1: [*c]const VkRenderPassBeginInfo, a2: VkSubpassContents) void {
        dispatch.device.vkCmdBeginRenderPass.?(a0, a1, a2);
    }
    pub fn vkCmdEndRenderPass(a0: VkCommandBuffer) void {
        dispatch.device.vkCmdEndRenderPass.?(a0);
    }
    pub const struct_VkSurfaceKHR_T = opaque {};
    pub const VkSurfaceKHR = ?*struct_VkSurfaceKHR_T;
    pub const VK_PRESENT_MODE_FIFO_KHR: c_int = 2;
    pub const enum_VkPresentModeKHR = c_uint;
    pub const VkPresentModeKHR = enum_VkPresentModeKHR;
    pub const VK_COLOR_SPACE_SRGB_NONLINEAR_KHR: c_int = 0;
    pub const enum_VkColorSpaceKHR = c_uint;
    pub const VkColorSpaceKHR = enum_VkColorSpaceKHR;
    pub const enum_VkSurfaceTransformFlagBitsKHR = c_uint;
    pub const VkSurfaceTransformFlagBitsKHR = enum_VkSurfaceTransformFlagBitsKHR;
    pub const VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR: c_int = 1;
    pub const enum_VkCompositeAlphaFlagBitsKHR = c_uint;
    pub const VkCompositeAlphaFlagBitsKHR = enum_VkCompositeAlphaFlagBitsKHR;
    pub const VkCompositeAlphaFlagsKHR = VkFlags;
    pub const VkSurfaceTransformFlagsKHR = VkFlags;
    pub const struct_VkSurfaceCapabilitiesKHR = extern struct {
        minImageCount: u32 = 0,
        maxImageCount: u32 = 0,
        currentExtent: VkExtent2D = @import("std").mem.zeroes(VkExtent2D),
        minImageExtent: VkExtent2D = @import("std").mem.zeroes(VkExtent2D),
        maxImageExtent: VkExtent2D = @import("std").mem.zeroes(VkExtent2D),
        maxImageArrayLayers: u32 = 0,
        supportedTransforms: VkSurfaceTransformFlagsKHR = 0,
        currentTransform: VkSurfaceTransformFlagBitsKHR = @import("std").mem.zeroes(VkSurfaceTransformFlagBitsKHR),
        supportedCompositeAlpha: VkCompositeAlphaFlagsKHR = 0,
        supportedUsageFlags: VkImageUsageFlags = 0,
    };
    pub const VkSurfaceCapabilitiesKHR = struct_VkSurfaceCapabilitiesKHR;
    pub const struct_VkSurfaceFormatKHR = extern struct {
        format: VkFormat = @import("std").mem.zeroes(VkFormat),
        colorSpace: VkColorSpaceKHR = @import("std").mem.zeroes(VkColorSpaceKHR),
    };
    pub const VkSurfaceFormatKHR = struct_VkSurfaceFormatKHR;
    pub fn vkDestroySurfaceKHR(a0: VkInstance, a1: VkSurfaceKHR, a2: [*c]const VkAllocationCallbacks) void {
        dispatch.instance.vkDestroySurfaceKHR.?(a0, a1, a2);
    }
    pub fn vkGetPhysicalDeviceSurfaceSupportKHR(a0: VkPhysicalDevice, a1: u32, a2: VkSurfaceKHR, a3: [*c]VkBool32) VkResult {
        return dispatch.instance.vkGetPhysicalDeviceSurfaceSupportKHR.?(a0, a1, a2, a3);
    }
    pub fn vkGetPhysicalDeviceSurfaceCapabilitiesKHR(a0: VkPhysicalDevice, a1: VkSurfaceKHR, a2: [*c]VkSurfaceCapabilitiesKHR) VkResult {
        return dispatch.instance.vkGetPhysicalDeviceSurfaceCapabilitiesKHR.?(a0, a1, a2);
    }
    pub fn vkGetPhysicalDeviceSurfaceFormatsKHR(a0: VkPhysicalDevice, a1: VkSurfaceKHR, a2: [*c]u32, a3: [*c]VkSurfaceFormatKHR) VkResult {
        return dispatch.instance.vkGetPhysicalDeviceSurfaceFormatsKHR.?(a0, a1, a2, a3);
    }
    pub const struct_VkSwapchainKHR_T = opaque {};
    pub const VkSwapchainKHR = ?*struct_VkSwapchainKHR_T;
    pub const VkSwapchainCreateFlagsKHR = VkFlags;
    pub const struct_VkSwapchainCreateInfoKHR = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        flags: VkSwapchainCreateFlagsKHR = 0,
        surface: VkSurfaceKHR = null,
        minImageCount: u32 = 0,
        imageFormat: VkFormat = @import("std").mem.zeroes(VkFormat),
        imageColorSpace: VkColorSpaceKHR = @import("std").mem.zeroes(VkColorSpaceKHR),
        imageExtent: VkExtent2D = @import("std").mem.zeroes(VkExtent2D),
        imageArrayLayers: u32 = 0,
        imageUsage: VkImageUsageFlags = 0,
        imageSharingMode: VkSharingMode = @import("std").mem.zeroes(VkSharingMode),
        queueFamilyIndexCount: u32 = 0,
        pQueueFamilyIndices: [*c]const u32 = null,
        preTransform: VkSurfaceTransformFlagBitsKHR = @import("std").mem.zeroes(VkSurfaceTransformFlagBitsKHR),
        compositeAlpha: VkCompositeAlphaFlagBitsKHR = @import("std").mem.zeroes(VkCompositeAlphaFlagBitsKHR),
        presentMode: VkPresentModeKHR = @import("std").mem.zeroes(VkPresentModeKHR),
        clipped: VkBool32 = 0,
        oldSwapchain: VkSwapchainKHR = null,
    };
    pub const VkSwapchainCreateInfoKHR = struct_VkSwapchainCreateInfoKHR;
    pub const struct_VkPresentInfoKHR = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        waitSemaphoreCount: u32 = 0,
        pWaitSemaphores: [*c]const VkSemaphore = null,
        swapchainCount: u32 = 0,
        pSwapchains: [*c]const VkSwapchainKHR = null,
        pImageIndices: [*c]const u32 = null,
        pResults: [*c]VkResult = null,
    };
    pub const VkPresentInfoKHR = struct_VkPresentInfoKHR;
    pub fn vkCreateSwapchainKHR(a0: VkDevice, a1: [*c]const VkSwapchainCreateInfoKHR, a2: [*c]const VkAllocationCallbacks, a3: [*c]VkSwapchainKHR) VkResult {
        return dispatch.device.vkCreateSwapchainKHR.?(a0, a1, a2, a3);
    }
    pub fn vkDestroySwapchainKHR(a0: VkDevice, a1: VkSwapchainKHR, a2: [*c]const VkAllocationCallbacks) void {
        dispatch.device.vkDestroySwapchainKHR.?(a0, a1, a2);
    }
    pub fn vkGetSwapchainImagesKHR(a0: VkDevice, a1: VkSwapchainKHR, a2: [*c]u32, a3: [*c]VkImage) VkResult {
        return dispatch.device.vkGetSwapchainImagesKHR.?(a0, a1, a2, a3);
    }
    pub fn vkAcquireNextImageKHR(a0: VkDevice, a1: VkSwapchainKHR, a2: u64, a3: VkSemaphore, a4: VkFence, a5: [*c]u32) VkResult {
        return dispatch.device.vkAcquireNextImageKHR.?(a0, a1, a2, a3, a4, a5);
    }
    pub fn vkQueuePresentKHR(a0: VkQueue, a1: [*c]const VkPresentInfoKHR) VkResult {
        return dispatch.device.vkQueuePresentKHR.?(a0, a1);
    }
    pub const struct_VkDebugUtilsMessengerEXT_T = opaque {};
    pub const VkDebugUtilsMessengerEXT = ?*struct_VkDebugUtilsMessengerEXT_T;
    pub const VkDebugUtilsMessengerCallbackDataFlagsEXT = VkFlags;
    pub const VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT: c_int = 256;
    pub const VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT: c_int = 4096;
    pub const enum_VkDebugUtilsMessageSeverityFlagBitsEXT = c_uint;
    pub const VkDebugUtilsMessageSeverityFlagBitsEXT = enum_VkDebugUtilsMessageSeverityFlagBitsEXT;
    pub const VK_DEBUG_UTILS_MESSAGE_TYPE_GENERAL_BIT_EXT: c_int = 1;
    pub const VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT: c_int = 2;
    pub const VK_DEBUG_UTILS_MESSAGE_TYPE_PERFORMANCE_BIT_EXT: c_int = 4;
    pub const VkDebugUtilsMessageTypeFlagsEXT = VkFlags;
    pub const VkDebugUtilsMessageSeverityFlagsEXT = VkFlags;
    pub const VkDebugUtilsMessengerCreateFlagsEXT = VkFlags;
    pub const struct_VkDebugUtilsLabelEXT = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        pLabelName: [*c]const u8 = null,
        color: [4]f32 = @import("std").mem.zeroes([4]f32),
    };
    pub const VkDebugUtilsLabelEXT = struct_VkDebugUtilsLabelEXT;
    pub const struct_VkDebugUtilsObjectNameInfoEXT = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        objectType: VkObjectType = @import("std").mem.zeroes(VkObjectType),
        objectHandle: u64 = 0,
        pObjectName: [*c]const u8 = null,
    };
    pub const VkDebugUtilsObjectNameInfoEXT = struct_VkDebugUtilsObjectNameInfoEXT;
    pub const struct_VkDebugUtilsMessengerCallbackDataEXT = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        flags: VkDebugUtilsMessengerCallbackDataFlagsEXT = 0,
        pMessageIdName: [*c]const u8 = null,
        messageIdNumber: i32 = 0,
        pMessage: [*c]const u8 = null,
        queueLabelCount: u32 = 0,
        pQueueLabels: [*c]const VkDebugUtilsLabelEXT = null,
        cmdBufLabelCount: u32 = 0,
        pCmdBufLabels: [*c]const VkDebugUtilsLabelEXT = null,
        objectCount: u32 = 0,
        pObjects: [*c]const VkDebugUtilsObjectNameInfoEXT = null,
    };
    pub const VkDebugUtilsMessengerCallbackDataEXT = struct_VkDebugUtilsMessengerCallbackDataEXT;
    pub const PFN_vkDebugUtilsMessengerCallbackEXT = ?*const fn (messageSeverity: VkDebugUtilsMessageSeverityFlagBitsEXT, messageTypes: VkDebugUtilsMessageTypeFlagsEXT, pCallbackData: [*c]const VkDebugUtilsMessengerCallbackDataEXT, pUserData: ?*anyopaque) callconv(.c) VkBool32;
    pub const struct_VkDebugUtilsMessengerCreateInfoEXT = extern struct {
        sType: VkStructureType = @import("std").mem.zeroes(VkStructureType),
        pNext: ?*const anyopaque = null,
        flags: VkDebugUtilsMessengerCreateFlagsEXT = 0,
        messageSeverity: VkDebugUtilsMessageSeverityFlagsEXT = 0,
        messageType: VkDebugUtilsMessageTypeFlagsEXT = 0,
        pfnUserCallback: PFN_vkDebugUtilsMessengerCallbackEXT = null,
        pUserData: ?*anyopaque = null,
    };
    pub const VkDebugUtilsMessengerCreateInfoEXT = struct_VkDebugUtilsMessengerCreateInfoEXT;
    pub const PFN_vkCreateDebugUtilsMessengerEXT = ?*const fn (instance: VkInstance, pCreateInfo: [*c]const VkDebugUtilsMessengerCreateInfoEXT, pAllocator: [*c]const VkAllocationCallbacks, pMessenger: [*c]VkDebugUtilsMessengerEXT) callconv(.c) VkResult;
    pub const PFN_vkDestroyDebugUtilsMessengerEXT = ?*const fn (instance: VkInstance, messenger: VkDebugUtilsMessengerEXT, pAllocator: [*c]const VkAllocationCallbacks) callconv(.c) void;
    pub const time_t = __time_t;
    pub extern fn time(__timer: [*c]time_t) time_t;
    pub const VK_FALSE = @as(c_uint, 0);
    pub const VK_TRUE = @as(c_uint, 1);
    pub const VK_MAX_PHYSICAL_DEVICE_NAME_SIZE = @as(c_uint, 256);
    pub const VK_SUBPASS_EXTERNAL = ~@as(c_uint, 0);
    pub const VK_QUEUE_FAMILY_IGNORED = ~@as(u32, 0);
    pub const VK_KHR_surface = @as(c_int, 1);
    pub const VK_KHR_SURFACE_EXTENSION_NAME = "VK_KHR_surface";
    pub const VK_KHR_swapchain = @as(c_int, 1);
    pub const VK_KHR_SWAPCHAIN_EXTENSION_NAME = "VK_KHR_swapchain";
    pub const VK_EXT_debug_utils = @as(c_int, 1);
    pub const VK_EXT_DEBUG_UTILS_EXTENSION_NAME = "VK_EXT_debug_utils";
    pub const VK_PRIMITIVE_TOPOLOGY_LINE_LIST: c_int = 1;
    pub const VK_DYNAMIC_STATE_LINE_WIDTH: c_int = 2;
    pub const VK_KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME = "VK_KHR_portability_enumeration";
    pub fn vkCmdSetLineWidth(a0: VkCommandBuffer, a1: f32) void {
        dispatch.device.vkCmdSetLineWidth.?(a0, a1);
    }

    // -- Runtime dispatch tables (FR-014 / FR-015) ---------------------------
    // libvulkan is opened through `platform/window.zig` `VulkanLoader` and every
    // entry point above forwards to these tables. Device-level commands are
    // resolved with `vkGetInstanceProcAddr` (loader trampolines) rather than
    // `vkGetDeviceProcAddr`, so one process-wide table stays valid for every
    // `VkContext` and device that is alive at the same time.
    pub const GlobalFns = struct {
        vkCreateInstance: ?*const fn ([*c]const VkInstanceCreateInfo, [*c]const VkAllocationCallbacks, [*c]VkInstance) callconv(.c) VkResult = null,
        vkEnumerateInstanceExtensionProperties: ?*const fn ([*c]const u8, [*c]u32, [*c]VkExtensionProperties) callconv(.c) VkResult = null,
        vkEnumerateInstanceLayerProperties: ?*const fn ([*c]u32, [*c]VkLayerProperties) callconv(.c) VkResult = null,
    };
    pub const InstanceFns = struct {
        vkDestroyInstance: ?*const fn (VkInstance, [*c]const VkAllocationCallbacks) callconv(.c) void = null,
        vkEnumeratePhysicalDevices: ?*const fn (VkInstance, [*c]u32, [*c]VkPhysicalDevice) callconv(.c) VkResult = null,
        vkGetPhysicalDeviceFeatures: ?*const fn (VkPhysicalDevice, [*c]VkPhysicalDeviceFeatures) callconv(.c) void = null,
        vkGetPhysicalDeviceFormatProperties: ?*const fn (VkPhysicalDevice, VkFormat, [*c]VkFormatProperties) callconv(.c) void = null,
        vkGetPhysicalDeviceProperties: ?*const fn (VkPhysicalDevice, [*c]VkPhysicalDeviceProperties) callconv(.c) void = null,
        vkGetPhysicalDeviceQueueFamilyProperties: ?*const fn (VkPhysicalDevice, [*c]u32, [*c]VkQueueFamilyProperties) callconv(.c) void = null,
        vkGetPhysicalDeviceMemoryProperties: ?*const fn (VkPhysicalDevice, [*c]VkPhysicalDeviceMemoryProperties) callconv(.c) void = null,
        vkCreateDevice: ?*const fn (VkPhysicalDevice, [*c]const VkDeviceCreateInfo, [*c]const VkAllocationCallbacks, [*c]VkDevice) callconv(.c) VkResult = null,
        vkEnumerateDeviceExtensionProperties: ?*const fn (VkPhysicalDevice, [*c]const u8, [*c]u32, [*c]VkExtensionProperties) callconv(.c) VkResult = null,
        vkDestroySurfaceKHR: ?*const fn (VkInstance, VkSurfaceKHR, [*c]const VkAllocationCallbacks) callconv(.c) void = null,
        vkGetPhysicalDeviceSurfaceSupportKHR: ?*const fn (VkPhysicalDevice, u32, VkSurfaceKHR, [*c]VkBool32) callconv(.c) VkResult = null,
        vkGetPhysicalDeviceSurfaceCapabilitiesKHR: ?*const fn (VkPhysicalDevice, VkSurfaceKHR, [*c]VkSurfaceCapabilitiesKHR) callconv(.c) VkResult = null,
        vkGetPhysicalDeviceSurfaceFormatsKHR: ?*const fn (VkPhysicalDevice, VkSurfaceKHR, [*c]u32, [*c]VkSurfaceFormatKHR) callconv(.c) VkResult = null,
    };
    pub const DeviceFns = struct {
        vkDestroyDevice: ?*const fn (VkDevice, [*c]const VkAllocationCallbacks) callconv(.c) void = null,
        vkGetDeviceQueue: ?*const fn (VkDevice, u32, u32, [*c]VkQueue) callconv(.c) void = null,
        vkQueueSubmit: ?*const fn (VkQueue, u32, [*c]const VkSubmitInfo, VkFence) callconv(.c) VkResult = null,
        vkDeviceWaitIdle: ?*const fn (VkDevice) callconv(.c) VkResult = null,
        vkAllocateMemory: ?*const fn (VkDevice, [*c]const VkMemoryAllocateInfo, [*c]const VkAllocationCallbacks, [*c]VkDeviceMemory) callconv(.c) VkResult = null,
        vkFreeMemory: ?*const fn (VkDevice, VkDeviceMemory, [*c]const VkAllocationCallbacks) callconv(.c) void = null,
        vkMapMemory: ?*const fn (VkDevice, VkDeviceMemory, VkDeviceSize, VkDeviceSize, VkMemoryMapFlags, [*c]?*anyopaque) callconv(.c) VkResult = null,
        vkUnmapMemory: ?*const fn (VkDevice, VkDeviceMemory) callconv(.c) void = null,
        vkBindBufferMemory: ?*const fn (VkDevice, VkBuffer, VkDeviceMemory, VkDeviceSize) callconv(.c) VkResult = null,
        vkBindImageMemory: ?*const fn (VkDevice, VkImage, VkDeviceMemory, VkDeviceSize) callconv(.c) VkResult = null,
        vkGetBufferMemoryRequirements: ?*const fn (VkDevice, VkBuffer, [*c]VkMemoryRequirements) callconv(.c) void = null,
        vkGetImageMemoryRequirements: ?*const fn (VkDevice, VkImage, [*c]VkMemoryRequirements) callconv(.c) void = null,
        vkCreateFence: ?*const fn (VkDevice, [*c]const VkFenceCreateInfo, [*c]const VkAllocationCallbacks, [*c]VkFence) callconv(.c) VkResult = null,
        vkDestroyFence: ?*const fn (VkDevice, VkFence, [*c]const VkAllocationCallbacks) callconv(.c) void = null,
        vkResetFences: ?*const fn (VkDevice, u32, [*c]const VkFence) callconv(.c) VkResult = null,
        vkWaitForFences: ?*const fn (VkDevice, u32, [*c]const VkFence, VkBool32, u64) callconv(.c) VkResult = null,
        vkCreateSemaphore: ?*const fn (VkDevice, [*c]const VkSemaphoreCreateInfo, [*c]const VkAllocationCallbacks, [*c]VkSemaphore) callconv(.c) VkResult = null,
        vkDestroySemaphore: ?*const fn (VkDevice, VkSemaphore, [*c]const VkAllocationCallbacks) callconv(.c) void = null,
        vkCreateBuffer: ?*const fn (VkDevice, [*c]const VkBufferCreateInfo, [*c]const VkAllocationCallbacks, [*c]VkBuffer) callconv(.c) VkResult = null,
        vkDestroyBuffer: ?*const fn (VkDevice, VkBuffer, [*c]const VkAllocationCallbacks) callconv(.c) void = null,
        vkCreateImage: ?*const fn (VkDevice, [*c]const VkImageCreateInfo, [*c]const VkAllocationCallbacks, [*c]VkImage) callconv(.c) VkResult = null,
        vkDestroyImage: ?*const fn (VkDevice, VkImage, [*c]const VkAllocationCallbacks) callconv(.c) void = null,
        vkCreateImageView: ?*const fn (VkDevice, [*c]const VkImageViewCreateInfo, [*c]const VkAllocationCallbacks, [*c]VkImageView) callconv(.c) VkResult = null,
        vkDestroyImageView: ?*const fn (VkDevice, VkImageView, [*c]const VkAllocationCallbacks) callconv(.c) void = null,
        vkCreateCommandPool: ?*const fn (VkDevice, [*c]const VkCommandPoolCreateInfo, [*c]const VkAllocationCallbacks, [*c]VkCommandPool) callconv(.c) VkResult = null,
        vkDestroyCommandPool: ?*const fn (VkDevice, VkCommandPool, [*c]const VkAllocationCallbacks) callconv(.c) void = null,
        vkAllocateCommandBuffers: ?*const fn (VkDevice, [*c]const VkCommandBufferAllocateInfo, [*c]VkCommandBuffer) callconv(.c) VkResult = null,
        vkFreeCommandBuffers: ?*const fn (VkDevice, VkCommandPool, u32, [*c]const VkCommandBuffer) callconv(.c) void = null,
        vkBeginCommandBuffer: ?*const fn (VkCommandBuffer, [*c]const VkCommandBufferBeginInfo) callconv(.c) VkResult = null,
        vkEndCommandBuffer: ?*const fn (VkCommandBuffer) callconv(.c) VkResult = null,
        vkResetCommandBuffer: ?*const fn (VkCommandBuffer, VkCommandBufferResetFlags) callconv(.c) VkResult = null,
        vkCmdCopyImageToBuffer: ?*const fn (VkCommandBuffer, VkImage, VkImageLayout, VkBuffer, u32, [*c]const VkBufferImageCopy) callconv(.c) void = null,
        vkCmdCopyBufferToImage: ?*const fn (VkCommandBuffer, VkBuffer, VkImage, VkImageLayout, u32, [*c]const VkBufferImageCopy) callconv(.c) void = null,
        vkCmdPipelineBarrier: ?*const fn (VkCommandBuffer, VkPipelineStageFlags, VkPipelineStageFlags, VkDependencyFlags, u32, [*c]const VkMemoryBarrier, u32, [*c]const VkBufferMemoryBarrier, u32, [*c]const VkImageMemoryBarrier) callconv(.c) void = null,
        vkCreateSampler: ?*const fn (VkDevice, [*c]const VkSamplerCreateInfo, [*c]const VkAllocationCallbacks, [*c]VkSampler) callconv(.c) VkResult = null,
        vkDestroySampler: ?*const fn (VkDevice, VkSampler, [*c]const VkAllocationCallbacks) callconv(.c) void = null,
        vkCreateDescriptorSetLayout: ?*const fn (VkDevice, [*c]const VkDescriptorSetLayoutCreateInfo, [*c]const VkAllocationCallbacks, [*c]VkDescriptorSetLayout) callconv(.c) VkResult = null,
        vkDestroyDescriptorSetLayout: ?*const fn (VkDevice, VkDescriptorSetLayout, [*c]const VkAllocationCallbacks) callconv(.c) void = null,
        vkCreateDescriptorPool: ?*const fn (VkDevice, [*c]const VkDescriptorPoolCreateInfo, [*c]const VkAllocationCallbacks, [*c]VkDescriptorPool) callconv(.c) VkResult = null,
        vkDestroyDescriptorPool: ?*const fn (VkDevice, VkDescriptorPool, [*c]const VkAllocationCallbacks) callconv(.c) void = null,
        vkAllocateDescriptorSets: ?*const fn (VkDevice, [*c]const VkDescriptorSetAllocateInfo, [*c]VkDescriptorSet) callconv(.c) VkResult = null,
        vkUpdateDescriptorSets: ?*const fn (VkDevice, u32, [*c]const VkWriteDescriptorSet, u32, [*c]const VkCopyDescriptorSet) callconv(.c) void = null,
        vkCmdBindDescriptorSets: ?*const fn (VkCommandBuffer, VkPipelineBindPoint, VkPipelineLayout, u32, u32, [*c]const VkDescriptorSet, u32, [*c]const u32) callconv(.c) void = null,
        vkCreateShaderModule: ?*const fn (VkDevice, [*c]const VkShaderModuleCreateInfo, [*c]const VkAllocationCallbacks, [*c]VkShaderModule) callconv(.c) VkResult = null,
        vkDestroyShaderModule: ?*const fn (VkDevice, VkShaderModule, [*c]const VkAllocationCallbacks) callconv(.c) void = null,
        vkDestroyPipeline: ?*const fn (VkDevice, VkPipeline, [*c]const VkAllocationCallbacks) callconv(.c) void = null,
        vkCreatePipelineLayout: ?*const fn (VkDevice, [*c]const VkPipelineLayoutCreateInfo, [*c]const VkAllocationCallbacks, [*c]VkPipelineLayout) callconv(.c) VkResult = null,
        vkDestroyPipelineLayout: ?*const fn (VkDevice, VkPipelineLayout, [*c]const VkAllocationCallbacks) callconv(.c) void = null,
        vkCmdBindPipeline: ?*const fn (VkCommandBuffer, VkPipelineBindPoint, VkPipeline) callconv(.c) void = null,
        vkCmdPushConstants: ?*const fn (VkCommandBuffer, VkPipelineLayout, VkShaderStageFlags, u32, u32, ?*const anyopaque) callconv(.c) void = null,
        vkCreateGraphicsPipelines: ?*const fn (VkDevice, VkPipelineCache, u32, [*c]const VkGraphicsPipelineCreateInfo, [*c]const VkAllocationCallbacks, [*c]VkPipeline) callconv(.c) VkResult = null,
        vkCreateFramebuffer: ?*const fn (VkDevice, [*c]const VkFramebufferCreateInfo, [*c]const VkAllocationCallbacks, [*c]VkFramebuffer) callconv(.c) VkResult = null,
        vkDestroyFramebuffer: ?*const fn (VkDevice, VkFramebuffer, [*c]const VkAllocationCallbacks) callconv(.c) void = null,
        vkCreateRenderPass: ?*const fn (VkDevice, [*c]const VkRenderPassCreateInfo, [*c]const VkAllocationCallbacks, [*c]VkRenderPass) callconv(.c) VkResult = null,
        vkDestroyRenderPass: ?*const fn (VkDevice, VkRenderPass, [*c]const VkAllocationCallbacks) callconv(.c) void = null,
        vkCmdSetViewport: ?*const fn (VkCommandBuffer, u32, u32, [*c]const VkViewport) callconv(.c) void = null,
        vkCmdSetScissor: ?*const fn (VkCommandBuffer, u32, u32, [*c]const VkRect2D) callconv(.c) void = null,
        vkCmdBindIndexBuffer: ?*const fn (VkCommandBuffer, VkBuffer, VkDeviceSize, VkIndexType) callconv(.c) void = null,
        vkCmdBindVertexBuffers: ?*const fn (VkCommandBuffer, u32, u32, [*c]const VkBuffer, [*c]const VkDeviceSize) callconv(.c) void = null,
        vkCmdDraw: ?*const fn (VkCommandBuffer, u32, u32, u32, u32) callconv(.c) void = null,
        vkCmdDrawIndexed: ?*const fn (VkCommandBuffer, u32, u32, u32, i32, u32) callconv(.c) void = null,
        vkCmdBeginRenderPass: ?*const fn (VkCommandBuffer, [*c]const VkRenderPassBeginInfo, VkSubpassContents) callconv(.c) void = null,
        vkCmdEndRenderPass: ?*const fn (VkCommandBuffer) callconv(.c) void = null,
        vkCreateSwapchainKHR: ?*const fn (VkDevice, [*c]const VkSwapchainCreateInfoKHR, [*c]const VkAllocationCallbacks, [*c]VkSwapchainKHR) callconv(.c) VkResult = null,
        vkDestroySwapchainKHR: ?*const fn (VkDevice, VkSwapchainKHR, [*c]const VkAllocationCallbacks) callconv(.c) void = null,
        vkGetSwapchainImagesKHR: ?*const fn (VkDevice, VkSwapchainKHR, [*c]u32, [*c]VkImage) callconv(.c) VkResult = null,
        vkAcquireNextImageKHR: ?*const fn (VkDevice, VkSwapchainKHR, u64, VkSemaphore, VkFence, [*c]u32) callconv(.c) VkResult = null,
        vkQueuePresentKHR: ?*const fn (VkQueue, [*c]const VkPresentInfoKHR) callconv(.c) VkResult = null,
        vkCmdSetLineWidth: ?*const fn (VkCommandBuffer, f32) callconv(.c) void = null,
    };
    pub const Dispatch = struct {
        get_instance_proc_addr: ?window.PFN_vkGetInstanceProcAddr = null,
        global: GlobalFns = .{},
        instance: InstanceFns = .{},
        device: DeviceFns = .{},
    };
    pub var dispatch: Dispatch = .{};

    fn loadProc(dest: anytype, instance: VkInstance, name: [*:0]const u8, required: bool) error{VulkanFunctionMissing}!void {
        const gipa = dispatch.get_instance_proc_addr orelse return error.VulkanFunctionMissing;
        dest.* = @ptrCast(gipa(@ptrCast(instance), name));
        if (required and dest.* == null) return error.VulkanFunctionMissing;
    }

    /// Resolves the instance-independent entry points. Must run before any
    /// `vkEnumerateInstance*` / `vkCreateInstance` call.
    pub fn loadGlobalFns(gipa: window.PFN_vkGetInstanceProcAddr) error{VulkanFunctionMissing}!void {
        dispatch.get_instance_proc_addr = gipa;
        try loadProc(&dispatch.global.vkCreateInstance, null, "vkCreateInstance", true);
        try loadProc(&dispatch.global.vkEnumerateInstanceExtensionProperties, null, "vkEnumerateInstanceExtensionProperties", true);
        try loadProc(&dispatch.global.vkEnumerateInstanceLayerProperties, null, "vkEnumerateInstanceLayerProperties", true);
    }

    /// Resolves instance- and device-level entry points for `instance`. Surface
    /// and swapchain commands stay `null` when their extensions are absent
    /// (headless rendering); callers check `has_window_surface_ext` /
    /// `has_swapchain_ext` before using them.
    pub fn loadInstanceFns(instance: VkInstance) error{VulkanFunctionMissing}!void {
        try loadProc(&dispatch.instance.vkDestroyInstance, instance, "vkDestroyInstance", true);
        try loadProc(&dispatch.instance.vkEnumeratePhysicalDevices, instance, "vkEnumeratePhysicalDevices", true);
        try loadProc(&dispatch.instance.vkGetPhysicalDeviceFeatures, instance, "vkGetPhysicalDeviceFeatures", true);
        try loadProc(&dispatch.instance.vkGetPhysicalDeviceFormatProperties, instance, "vkGetPhysicalDeviceFormatProperties", true);
        try loadProc(&dispatch.instance.vkGetPhysicalDeviceProperties, instance, "vkGetPhysicalDeviceProperties", true);
        try loadProc(&dispatch.instance.vkGetPhysicalDeviceQueueFamilyProperties, instance, "vkGetPhysicalDeviceQueueFamilyProperties", true);
        try loadProc(&dispatch.instance.vkGetPhysicalDeviceMemoryProperties, instance, "vkGetPhysicalDeviceMemoryProperties", true);
        try loadProc(&dispatch.instance.vkCreateDevice, instance, "vkCreateDevice", true);
        try loadProc(&dispatch.device.vkDestroyDevice, instance, "vkDestroyDevice", true);
        try loadProc(&dispatch.instance.vkEnumerateDeviceExtensionProperties, instance, "vkEnumerateDeviceExtensionProperties", true);
        try loadProc(&dispatch.device.vkGetDeviceQueue, instance, "vkGetDeviceQueue", true);
        try loadProc(&dispatch.device.vkQueueSubmit, instance, "vkQueueSubmit", true);
        try loadProc(&dispatch.device.vkDeviceWaitIdle, instance, "vkDeviceWaitIdle", true);
        try loadProc(&dispatch.device.vkAllocateMemory, instance, "vkAllocateMemory", true);
        try loadProc(&dispatch.device.vkFreeMemory, instance, "vkFreeMemory", true);
        try loadProc(&dispatch.device.vkMapMemory, instance, "vkMapMemory", true);
        try loadProc(&dispatch.device.vkUnmapMemory, instance, "vkUnmapMemory", true);
        try loadProc(&dispatch.device.vkBindBufferMemory, instance, "vkBindBufferMemory", true);
        try loadProc(&dispatch.device.vkBindImageMemory, instance, "vkBindImageMemory", true);
        try loadProc(&dispatch.device.vkGetBufferMemoryRequirements, instance, "vkGetBufferMemoryRequirements", true);
        try loadProc(&dispatch.device.vkGetImageMemoryRequirements, instance, "vkGetImageMemoryRequirements", true);
        try loadProc(&dispatch.device.vkCreateFence, instance, "vkCreateFence", true);
        try loadProc(&dispatch.device.vkDestroyFence, instance, "vkDestroyFence", true);
        try loadProc(&dispatch.device.vkResetFences, instance, "vkResetFences", true);
        try loadProc(&dispatch.device.vkWaitForFences, instance, "vkWaitForFences", true);
        try loadProc(&dispatch.device.vkCreateSemaphore, instance, "vkCreateSemaphore", true);
        try loadProc(&dispatch.device.vkDestroySemaphore, instance, "vkDestroySemaphore", true);
        try loadProc(&dispatch.device.vkCreateBuffer, instance, "vkCreateBuffer", true);
        try loadProc(&dispatch.device.vkDestroyBuffer, instance, "vkDestroyBuffer", true);
        try loadProc(&dispatch.device.vkCreateImage, instance, "vkCreateImage", true);
        try loadProc(&dispatch.device.vkDestroyImage, instance, "vkDestroyImage", true);
        try loadProc(&dispatch.device.vkCreateImageView, instance, "vkCreateImageView", true);
        try loadProc(&dispatch.device.vkDestroyImageView, instance, "vkDestroyImageView", true);
        try loadProc(&dispatch.device.vkCreateCommandPool, instance, "vkCreateCommandPool", true);
        try loadProc(&dispatch.device.vkDestroyCommandPool, instance, "vkDestroyCommandPool", true);
        try loadProc(&dispatch.device.vkAllocateCommandBuffers, instance, "vkAllocateCommandBuffers", true);
        try loadProc(&dispatch.device.vkFreeCommandBuffers, instance, "vkFreeCommandBuffers", true);
        try loadProc(&dispatch.device.vkBeginCommandBuffer, instance, "vkBeginCommandBuffer", true);
        try loadProc(&dispatch.device.vkEndCommandBuffer, instance, "vkEndCommandBuffer", true);
        try loadProc(&dispatch.device.vkResetCommandBuffer, instance, "vkResetCommandBuffer", true);
        try loadProc(&dispatch.device.vkCmdCopyImageToBuffer, instance, "vkCmdCopyImageToBuffer", true);
        try loadProc(&dispatch.device.vkCmdCopyBufferToImage, instance, "vkCmdCopyBufferToImage", true);
        try loadProc(&dispatch.device.vkCmdPipelineBarrier, instance, "vkCmdPipelineBarrier", true);
        try loadProc(&dispatch.device.vkCreateSampler, instance, "vkCreateSampler", true);
        try loadProc(&dispatch.device.vkDestroySampler, instance, "vkDestroySampler", true);
        try loadProc(&dispatch.device.vkCreateDescriptorSetLayout, instance, "vkCreateDescriptorSetLayout", true);
        try loadProc(&dispatch.device.vkDestroyDescriptorSetLayout, instance, "vkDestroyDescriptorSetLayout", true);
        try loadProc(&dispatch.device.vkCreateDescriptorPool, instance, "vkCreateDescriptorPool", true);
        try loadProc(&dispatch.device.vkDestroyDescriptorPool, instance, "vkDestroyDescriptorPool", true);
        try loadProc(&dispatch.device.vkAllocateDescriptorSets, instance, "vkAllocateDescriptorSets", true);
        try loadProc(&dispatch.device.vkUpdateDescriptorSets, instance, "vkUpdateDescriptorSets", true);
        try loadProc(&dispatch.device.vkCmdBindDescriptorSets, instance, "vkCmdBindDescriptorSets", true);
        try loadProc(&dispatch.device.vkCreateShaderModule, instance, "vkCreateShaderModule", true);
        try loadProc(&dispatch.device.vkDestroyShaderModule, instance, "vkDestroyShaderModule", true);
        try loadProc(&dispatch.device.vkDestroyPipeline, instance, "vkDestroyPipeline", true);
        try loadProc(&dispatch.device.vkCreatePipelineLayout, instance, "vkCreatePipelineLayout", true);
        try loadProc(&dispatch.device.vkDestroyPipelineLayout, instance, "vkDestroyPipelineLayout", true);
        try loadProc(&dispatch.device.vkCmdBindPipeline, instance, "vkCmdBindPipeline", true);
        try loadProc(&dispatch.device.vkCmdPushConstants, instance, "vkCmdPushConstants", true);
        try loadProc(&dispatch.device.vkCreateGraphicsPipelines, instance, "vkCreateGraphicsPipelines", true);
        try loadProc(&dispatch.device.vkCreateFramebuffer, instance, "vkCreateFramebuffer", true);
        try loadProc(&dispatch.device.vkDestroyFramebuffer, instance, "vkDestroyFramebuffer", true);
        try loadProc(&dispatch.device.vkCreateRenderPass, instance, "vkCreateRenderPass", true);
        try loadProc(&dispatch.device.vkDestroyRenderPass, instance, "vkDestroyRenderPass", true);
        try loadProc(&dispatch.device.vkCmdSetViewport, instance, "vkCmdSetViewport", true);
        try loadProc(&dispatch.device.vkCmdSetScissor, instance, "vkCmdSetScissor", true);
        try loadProc(&dispatch.device.vkCmdBindIndexBuffer, instance, "vkCmdBindIndexBuffer", true);
        try loadProc(&dispatch.device.vkCmdBindVertexBuffers, instance, "vkCmdBindVertexBuffers", true);
        try loadProc(&dispatch.device.vkCmdDraw, instance, "vkCmdDraw", true);
        try loadProc(&dispatch.device.vkCmdDrawIndexed, instance, "vkCmdDrawIndexed", true);
        try loadProc(&dispatch.device.vkCmdBeginRenderPass, instance, "vkCmdBeginRenderPass", true);
        try loadProc(&dispatch.device.vkCmdEndRenderPass, instance, "vkCmdEndRenderPass", true);
        try loadProc(&dispatch.instance.vkDestroySurfaceKHR, instance, "vkDestroySurfaceKHR", false);
        try loadProc(&dispatch.instance.vkGetPhysicalDeviceSurfaceSupportKHR, instance, "vkGetPhysicalDeviceSurfaceSupportKHR", false);
        try loadProc(&dispatch.instance.vkGetPhysicalDeviceSurfaceCapabilitiesKHR, instance, "vkGetPhysicalDeviceSurfaceCapabilitiesKHR", false);
        try loadProc(&dispatch.instance.vkGetPhysicalDeviceSurfaceFormatsKHR, instance, "vkGetPhysicalDeviceSurfaceFormatsKHR", false);
        try loadProc(&dispatch.device.vkCreateSwapchainKHR, instance, "vkCreateSwapchainKHR", false);
        try loadProc(&dispatch.device.vkDestroySwapchainKHR, instance, "vkDestroySwapchainKHR", false);
        try loadProc(&dispatch.device.vkGetSwapchainImagesKHR, instance, "vkGetSwapchainImagesKHR", false);
        try loadProc(&dispatch.device.vkAcquireNextImageKHR, instance, "vkAcquireNextImageKHR", false);
        try loadProc(&dispatch.device.vkQueuePresentKHR, instance, "vkQueuePresentKHR", false);
        try loadProc(&dispatch.device.vkCmdSetLineWidth, instance, "vkCmdSetLineWidth", true);
    }
};
