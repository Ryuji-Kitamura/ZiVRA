//! Cross-platform window, input event stream, and Vulkan surface abstraction
//! (Constitution Principle VI / FR-014).
//!
//! Backends are selected at comptime from `builtin.os.tag`; code for the other
//! operating systems is never analyzed or compiled:
//! - Linux: XCB (`libxcb.so.1`) + `VK_KHR_xcb_surface` + X11 `Xdnd` v5 drops.
//! - Windows: Win32 (`user32` / `shell32`) + `VK_KHR_win32_surface` + `WM_DROPFILES`.
//! - macOS: Cocoa via the Objective-C runtime + `CAMetalLayer` +
//!   `VK_EXT_metal_surface` + `VK_KHR_portability_enumeration` (MoltenVK).
//!
//! The Vulkan loader and the windowing libraries (XCB, libobjc, AppKit,
//! QuartzCore) are loaded at runtime, so nothing here requires
//! `linkSystemLibrary`. Win32 system DLLs are bound through `extern "user32"`
//! style declarations, which Zig resolves with its bundled import libraries.

const std = @import("std");
const builtin = @import("builtin");

const Allocator = std.mem.Allocator;
const icon_ico = @import("icon_ico.zig");

// ---------------------------------------------------------------------------
// Public, OS-neutral types
// ---------------------------------------------------------------------------

pub const Backend = enum { xcb, win32, cocoa, unsupported };

/// Windowing backend compiled into this binary.
pub const backend: Backend = switch (builtin.os.tag) {
    .linux => .xcb,
    .windows => .win32,
    .macos => .cocoa,
    else => .unsupported,
};

pub const Error = error{
    Unsupported,
    LibraryNotFound,
    SymbolNotFound,
    DisplayUnavailable,
    WindowCreationFailed,
    SurfaceCreationFailed,
    OutOfMemory,
};

pub const PointerButton = enum { left, middle, right, other };

pub const Modifiers = struct {
    shift: bool = false,
    ctrl: bool = false,
    alt: bool = false,
    /// Super / Windows / Command key.
    super: bool = false,
};

/// OS-neutral key identity. Printable keys are reported as `.character`
/// together with `KeyEvent.codepoint`.
pub const Key = enum {
    unknown,
    character,
    escape,
    enter,
    tab,
    backspace,
    delete,
    space,
    left,
    right,
    up,
    down,
    home,
    end,
    page_up,
    page_down,
    f1,
    f2,
    f3,
    f4,
    f5,
    f6,
    f7,
    f8,
    f9,
    f10,
    f11,
    f12,
};

pub const KeyEvent = struct {
    key: Key,
    /// Unicode scalar for printable keys (lowercase unless Shift is held), `0` otherwise.
    codepoint: u21 = 0,
    /// Native key code: X11 keysym (Linux), virtual-key code (Windows), or
    /// `NSEvent.keyCode` (macOS).
    native_code: u32 = 0,
};

pub const PointerPos = struct { x: f32, y: f32 };

pub const PointerButtonEvent = struct { x: f32, y: f32, button: PointerButton };

/// Positive `delta_y` scrolls away from the user (wheel up), one unit per notch.
pub const Wheel = struct { delta_y: f32 };

/// `path` is UTF-8 and owned by the `PlatformWindow`. It stays valid until the
/// next call to `PlatformWindow.pollEvent` or `PlatformWindow.destroy`.
pub const FileDrop = struct { path: []const u8 };

/// Two or more files dropped in one gesture, in the order the OS reported
/// them. `paths` and every element are UTF-8 and owned by the
/// `PlatformWindow`, with the same lifetime as `FileDrop.path`. A gesture that
/// carries a single file is still delivered as `file_drop`.
pub const FileDropBatch = struct { paths: []const []const u8 };

pub const Resize = struct { w: u32, h: u32 };

/// Input event stream delivered by `PlatformWindow.pollEvent`
/// (data-model.md `InputEvent`). Pointer coordinates are framebuffer pixels
/// with the origin at the top-left of the client area.
///
/// `key_down` / `key_up` are additions to the data-model.md variant list.
pub const InputEvent = union(enum) {
    pointer_move: PointerPos,
    pointer_down: PointerButtonEvent,
    pointer_up: PointerButtonEvent,
    wheel: Wheel,
    file_drop: FileDrop,
    file_drop_batch: FileDropBatch,
    resize: Resize,
    close_requested,
    key_down: KeyEvent,
    key_up: KeyEvent,
};

pub const Extent = struct { w: u32, h: u32 };

pub const WindowOptions = struct {
    title: [:0]const u8 = "ZiVRA",
    width: u32 = 1280,
    height: u32 = 800,
};

// ---------------------------------------------------------------------------
// Vulkan interop (handles are kept opaque so this module stays independent of
// the renderer's private bindings; all supported targets are 64-bit, so
// non-dispatchable handles such as `VkSurfaceKHR` are pointer-sized).
// ---------------------------------------------------------------------------

pub const VkInstance = ?*anyopaque;
pub const VkSurfaceKHR = ?*anyopaque;
pub const VkResult = i32;
pub const PFN_vkVoidFunction = ?*const fn () callconv(.c) void;
pub const PFN_vkGetInstanceProcAddr = *const fn (instance: VkInstance, pName: [*:0]const u8) callconv(.c) PFN_vkVoidFunction;

const vk_success: VkResult = 0;
const vk_structure_type_xcb_surface_create_info_khr: u32 = 1000005000;
const vk_structure_type_win32_surface_create_info_khr: u32 = 1000009000;
const vk_structure_type_metal_surface_create_info_ext: u32 = 1000217000;

/// Instance extension that creates a surface for this backend.
pub const surface_extension_name: [*:0]const u8 = switch (backend) {
    .xcb => "VK_KHR_xcb_surface",
    .win32 => "VK_KHR_win32_surface",
    .cocoa => "VK_EXT_metal_surface",
    .unsupported => "VK_KHR_surface",
};

/// Instance extensions that must be enabled to present to a `PlatformWindow`.
pub const required_instance_extensions: []const [*:0]const u8 = switch (backend) {
    .xcb => &.{ "VK_KHR_surface", "VK_KHR_xcb_surface" },
    .win32 => &.{ "VK_KHR_surface", "VK_KHR_win32_surface" },
    .cocoa => &.{ "VK_KHR_surface", "VK_EXT_metal_surface", "VK_KHR_portability_enumeration" },
    .unsupported => &.{},
};

/// `VkInstanceCreateInfo.flags` value. On macOS this is
/// `VK_INSTANCE_CREATE_ENUMERATE_PORTABILITY_BIT_KHR` so the loader lists MoltenVK.
pub const instance_create_flags: u32 = if (backend == .cocoa) 0x00000001 else 0;

/// When `true`, the device extension `VK_KHR_portability_subset` must be enabled
/// whenever the physical device advertises it (Vulkan spec requirement for MoltenVK).
pub const needs_portability_subset: bool = backend == .cocoa;
pub const portability_subset_device_extension: [*:0]const u8 = "VK_KHR_portability_subset";

/// macOS candidates. None is a bare file name: dyld searches the working
/// folder for a bare name (dlopen(3)), so a library left there could be
/// loaded. `@rpath/` names are found only through the executable's LC_RPATH
/// (none today); for a path with a slash, dyld still tries
/// `DYLD_LIBRARY_PATH` with the file name first, so a Vulkan SDK set up through
/// that variable keeps working.
const macos_vulkan_library_candidates: []const [:0]const u8 = &.{
    "@rpath/libvulkan.1.dylib",
    "/usr/local/lib/libvulkan.1.dylib",
    "/opt/homebrew/lib/libvulkan.1.dylib",
    "@rpath/libMoltenVK.dylib",
    "/usr/local/lib/libMoltenVK.dylib",
    "/opt/homebrew/lib/libMoltenVK.dylib",
};

const vulkan_library_candidates: []const [:0]const u8 = switch (builtin.os.tag) {
    .windows => &.{"vulkan-1.dll"},
    .macos => macos_vulkan_library_candidates,
    else => &.{ "libvulkan.so.1", "libvulkan.so" },
};

test "macOS Vulkan loader candidates never use a bare file name" {
    for (macos_vulkan_library_candidates) |name| {
        const ok = std.mem.startsWith(u8, name, "/") or std.mem.startsWith(u8, name, "@rpath/");
        try std.testing.expect(ok);
    }
}

/// Runtime-loaded Vulkan loader. Every other Vulkan entry point can be
/// resolved through `get_instance_proc_addr`.
pub const VulkanLoader = struct {
    lib: DynLib,
    get_instance_proc_addr: PFN_vkGetInstanceProcAddr,

    pub fn open() Error!VulkanLoader {
        const lib = DynLib.open(vulkan_library_candidates) orelse return error.LibraryNotFound;
        errdefer lib.close();
        const gipa = lib.lookup(PFN_vkGetInstanceProcAddr, "vkGetInstanceProcAddr") orelse
            return error.SymbolNotFound;
        return .{ .lib = lib, .get_instance_proc_addr = gipa };
    }

    pub fn close(self: VulkanLoader) void {
        self.lib.close();
    }
};

/// Destroys a surface returned by `PlatformWindow.createVulkanSurface`.
pub fn destroyVulkanSurface(instance: VkInstance, gipa: PFN_vkGetInstanceProcAddr, surface: VkSurfaceKHR) void {
    const raw = gipa(instance, "vkDestroySurfaceKHR") orelse return;
    const F = *const fn (VkInstance, VkSurfaceKHR, ?*const anyopaque) callconv(.c) void;
    const destroy_fn: F = @ptrCast(raw);
    destroy_fn(instance, surface, null);
}

fn createSurfaceWith(
    comptime CreateInfo: type,
    instance: VkInstance,
    gipa: PFN_vkGetInstanceProcAddr,
    fn_name: [*:0]const u8,
    create_info: *const CreateInfo,
) Error!VkSurfaceKHR {
    const raw = gipa(instance, fn_name) orelse return error.SurfaceCreationFailed;
    const F = *const fn (VkInstance, *const CreateInfo, ?*const anyopaque, *VkSurfaceKHR) callconv(.c) VkResult;
    const create_fn: F = @ptrCast(raw);
    var surface: VkSurfaceKHR = null;
    if (create_fn(instance, create_info, null, &surface) != vk_success) return error.SurfaceCreationFailed;
    return surface;
}

// ---------------------------------------------------------------------------
// PlatformWindow
// ---------------------------------------------------------------------------

const Native = switch (backend) {
    .xcb => XcbNative,
    .win32 => Win32Native,
    .cocoa => CocoaNative,
    .unsupported => UnsupportedNative,
};

/// A single top-level window with a Vulkan-presentable surface target.
/// Must be created, polled, and destroyed on the same thread (the main thread
/// on macOS).
pub const PlatformWindow = struct {
    gpa: Allocator,
    queue: EventQueue = .{},
    /// Size as last delivered to the consumer through `resize` (or at creation).
    width: u32,
    height: u32,
    /// Size as last observed from the OS (used to suppress duplicate `resize`).
    native_width: u32,
    native_height: u32,
    /// Pointer position / modifiers as of the last event returned by `pollEvent`.
    pointer_x: f32 = 0,
    pointer_y: f32 = 0,
    mods: Modifiers = .{},
    /// Pointer position as of the last pointer event pushed into the queue.
    queued_pointer_x: f32 = 0,
    queued_pointer_y: f32 = 0,
    redraw_requested: bool = true,
    /// Fallbacks so `close_requested` / `resize` survive a full queue.
    close_pending: bool = false,
    resize_pending: bool = false,
    last_returned_path: ?[]u8 = null,
    last_returned_paths: ?[][]u8 = null,
    native: Native = undefined,

    pub fn create(gpa: Allocator, opts: WindowOptions) Error!*PlatformWindow {
        const self = try gpa.create(PlatformWindow);
        errdefer gpa.destroy(self);
        self.* = .{
            .gpa = gpa,
            .width = opts.width,
            .height = opts.height,
            .native_width = opts.width,
            .native_height = opts.height,
        };
        try Native.open(self, opts);
        return self;
    }

    pub fn destroy(self: *PlatformWindow) void {
        while (self.queue.popFront()) |entry| {
            if (entry.owned_path) |p| self.gpa.free(p);
            if (entry.owned_paths) |ps| freeOwnedPaths(self.gpa, ps);
        }
        if (self.last_returned_path) |p| self.gpa.free(p);
        if (self.last_returned_paths) |ps| freeOwnedPaths(self.gpa, ps);
        self.native.close();
        self.gpa.destroy(self);
    }

    /// Returns the next input event without blocking, or `null` when no event
    /// is pending. Pumps the OS event queue when the internal queue is empty.
    pub fn pollEvent(self: *PlatformWindow) ?InputEvent {
        if (self.last_returned_path) |p| {
            self.gpa.free(p);
            self.last_returned_path = null;
        }
        if (self.last_returned_paths) |ps| {
            freeOwnedPaths(self.gpa, ps);
            self.last_returned_paths = null;
        }
        if (self.queue.len == 0) self.native.pump(self);

        const entry = self.queue.popFront() orelse {
            if (self.resize_pending) {
                self.resize_pending = false;
                self.width = self.native_width;
                self.height = self.native_height;
                const resize_ev: InputEvent = .{ .resize = .{ .w = self.native_width, .h = self.native_height } };
                return resize_ev;
            }
            if (self.close_pending) {
                self.close_pending = false;
                const close_ev: InputEvent = .close_requested;
                return close_ev;
            }
            return null;
        };
        self.mods = entry.mods;
        self.last_returned_path = entry.owned_path;
        self.last_returned_paths = entry.owned_paths;
        switch (entry.event) {
            .pointer_move => |p| {
                self.pointer_x = p.x;
                self.pointer_y = p.y;
            },
            .pointer_down, .pointer_up => |p| {
                self.pointer_x = p.x;
                self.pointer_y = p.y;
            },
            .resize => |r| {
                self.width = r.w;
                self.height = r.h;
            },
            else => {},
        }
        return entry.event;
    }

    /// Pointer position as of the last event returned by `pollEvent`.
    /// A `pointer_move` is always queued before a `wheel` whose position differs.
    pub fn pointerPosition(self: *const PlatformWindow) PointerPos {
        return .{ .x = self.pointer_x, .y = self.pointer_y };
    }

    /// Modifier keys held when the last event returned by `pollEvent` occurred.
    pub fn modifiers(self: *const PlatformWindow) Modifiers {
        return self.mods;
    }

    /// Returns `true` once after the OS asked for a repaint (X11 `Expose`,
    /// Win32 `WM_PAINT`) or after creation.
    pub fn takeRedrawRequest(self: *PlatformWindow) bool {
        const r = self.redraw_requested;
        self.redraw_requested = false;
        return r;
    }

    pub fn framebufferSize(self: *const PlatformWindow) Extent {
        return .{ .w = self.width, .h = self.height };
    }

    /// Physical pixels per logical pixel of the screen the window is on
    /// (`UI-025`), not clamped (callers use `ui_scale.clampUiScale`).
    /// Win32: window DPI / 96 (updated by `WM_DPICHANGED`). macOS:
    /// `backingScaleFactor`. X11 and others: 1.0. A change sets
    /// `redraw_requested`; no `InputEvent` is added.
    pub fn contentScale(self: *const PlatformWindow) f32 {
        return switch (backend) {
            .win32 => @as(f32, @floatFromInt(self.native.dpi)) / @as(f32, @floatFromInt(win32.USER_DEFAULT_SCREEN_DPI)),
            .cocoa => @floatCast(self.native.scale),
            .xcb, .unsupported => 1.0,
        };
    }

    /// Creates a `VkSurfaceKHR` for this window. The instance must have been
    /// created with `required_instance_extensions` (and `instance_create_flags`).
    pub fn createVulkanSurface(self: *PlatformWindow, instance: VkInstance, gipa: PFN_vkGetInstanceProcAddr) Error!VkSurfaceKHR {
        return self.native.createSurface(instance, gipa);
    }

    /// Asks the OS to enter (`on = true`) or leave full screen (FR-016,
    /// research.md 8). Returns `false` when the OS did not accept the request;
    /// the caller then shows a toast. The size change arrives as the usual
    /// `resize` event.
    pub fn setFullscreen(self: *PlatformWindow, on: bool) bool {
        return self.native.setFullscreen(on);
    }

    // -- internal event producers (called by the backends) ------------------

    fn push(self: *PlatformWindow, ev: InputEvent, mods: Modifiers, owned_path: ?[]u8) void {
        const stored = self.queue.push(.{ .event = ev, .mods = mods, .owned_path = owned_path });
        if (stored) return;
        if (owned_path) |p| self.gpa.free(p);
        switch (ev) {
            .close_requested => self.close_pending = true,
            .resize => self.resize_pending = true,
            else => {},
        }
    }

    fn emitPointerMove(self: *PlatformWindow, x: f32, y: f32, mods: Modifiers) void {
        self.queued_pointer_x = x;
        self.queued_pointer_y = y;
        self.push(.{ .pointer_move = .{ .x = x, .y = y } }, mods, null);
    }

    fn emitButton(self: *PlatformWindow, down: bool, x: f32, y: f32, button: PointerButton, mods: Modifiers) void {
        if (x != self.queued_pointer_x or y != self.queued_pointer_y) self.emitPointerMove(x, y, mods);
        const payload: PointerButtonEvent = .{ .x = x, .y = y, .button = button };
        if (down) {
            self.push(.{ .pointer_down = payload }, mods, null);
        } else {
            self.push(.{ .pointer_up = payload }, mods, null);
        }
    }

    fn emitWheel(self: *PlatformWindow, x: f32, y: f32, delta_y: f32, mods: Modifiers) void {
        if (x != self.queued_pointer_x or y != self.queued_pointer_y) self.emitPointerMove(x, y, mods);
        self.push(.{ .wheel = .{ .delta_y = delta_y } }, mods, null);
    }

    fn emitKey(self: *PlatformWindow, down: bool, key_ev: KeyEvent, mods: Modifiers) void {
        if (down) {
            self.push(.{ .key_down = key_ev }, mods, null);
        } else {
            self.push(.{ .key_up = key_ev }, mods, null);
        }
    }

    fn emitResize(self: *PlatformWindow, w: u32, h: u32) void {
        const cw = @max(w, 1);
        const ch = @max(h, 1);
        if (cw == self.native_width and ch == self.native_height) return;
        self.native_width = cw;
        self.native_height = ch;
        self.redraw_requested = true;
        self.push(.{ .resize = .{ .w = cw, .h = ch } }, self.mods, null);
    }

    fn emitClose(self: *PlatformWindow) void {
        self.push(.close_requested, self.mods, null);
    }

    /// Takes ownership of `owned` (allocated with `self.gpa`).
    fn emitDropOwned(self: *PlatformWindow, owned: []u8) void {
        if (owned.len == 0) {
            self.gpa.free(owned);
            return;
        }
        self.push(.{ .file_drop = .{ .path = owned } }, self.mods, owned);
    }

    fn emitDropCopy(self: *PlatformWindow, path: []const u8) void {
        if (path.len == 0) return;
        const owned = self.gpa.dupe(u8, path) catch return;
        self.emitDropOwned(owned);
    }

    /// Emits the paths of one drop gesture: nothing for zero paths,
    /// `file_drop` for one, and a single `file_drop_batch` for two or more.
    /// Takes ownership of `paths` and of every element (allocated with
    /// `self.gpa`); `paths` is left empty.
    fn emitDropList(self: *PlatformWindow, paths: *std.ArrayList([]u8)) void {
        switch (paths.items.len) {
            0 => paths.deinit(self.gpa),
            1 => {
                const only = paths.items[0];
                paths.deinit(self.gpa);
                self.emitDropOwned(only);
            },
            else => {
                const owned = paths.toOwnedSlice(self.gpa) catch {
                    for (paths.items) |p| self.gpa.free(p);
                    paths.deinit(self.gpa);
                    return;
                };
                const stored = self.queue.push(.{
                    .event = .{ .file_drop_batch = .{ .paths = owned } },
                    .mods = self.mods,
                    .owned_paths = owned,
                });
                if (!stored) freeOwnedPaths(self.gpa, owned);
            },
        }
        paths.* = .empty;
    }

    /// Duplicates `path` into `paths` for a later `emitDropList`; empty paths
    /// and allocation failures are skipped like in `emitDropCopy`.
    fn collectDropCopy(self: *PlatformWindow, paths: *std.ArrayList([]u8), path: []const u8) void {
        if (path.len == 0) return;
        const owned = self.gpa.dupe(u8, path) catch return;
        self.collectDropOwned(paths, owned);
    }

    /// Takes ownership of `owned`; frees it when it is empty or cannot be stored.
    fn collectDropOwned(self: *PlatformWindow, paths: *std.ArrayList([]u8), owned: []u8) void {
        if (owned.len == 0) {
            self.gpa.free(owned);
            return;
        }
        paths.append(self.gpa, owned) catch self.gpa.free(owned);
    }
};

/// Frees a `file_drop_batch` payload: every path, then the outer slice.
fn freeOwnedPaths(gpa: Allocator, paths: [][]u8) void {
    for (paths) |p| gpa.free(p);
    gpa.free(paths);
}

// ---------------------------------------------------------------------------
// Event queue (fixed capacity, OS-neutral)
// ---------------------------------------------------------------------------

const queue_capacity = 256;

const QueuedEvent = struct {
    event: InputEvent,
    mods: Modifiers,
    owned_path: ?[]u8 = null,
    /// Owned payload of a `file_drop_batch` event (see `freeOwnedPaths`).
    owned_paths: ?[][]u8 = null,
};

fn isDroppable(ev: InputEvent) bool {
    return switch (ev) {
        .pointer_move, .wheel, .key_down, .key_up => true,
        .pointer_down, .pointer_up, .file_drop, .file_drop_batch, .resize, .close_requested => false,
    };
}

const EventQueue = struct {
    items: [queue_capacity]QueuedEvent = undefined,
    head: usize = 0,
    len: usize = 0,

    fn at(self: *EventQueue, i: usize) *QueuedEvent {
        return &self.items[(self.head + i) % queue_capacity];
    }

    /// Returns `false` when the event could not be stored (the caller keeps
    /// ownership of `entry.owned_path` / `entry.owned_paths`). When full, a trailing `pointer_move`
    /// is coalesced, otherwise the oldest droppable event is evicted.
    fn push(self: *EventQueue, entry: QueuedEvent) bool {
        if (self.len < queue_capacity) {
            self.at(self.len).* = entry;
            self.len += 1;
            return true;
        }
        const last = self.at(self.len - 1);
        if (entry.event == .pointer_move and last.event == .pointer_move) {
            last.* = entry;
            return true;
        }
        var i: usize = 0;
        while (i < self.len) : (i += 1) {
            if (isDroppable(self.at(i).event)) {
                self.removeAt(i);
                self.at(self.len).* = entry;
                self.len += 1;
                return true;
            }
        }
        return false;
    }

    fn removeAt(self: *EventQueue, index: usize) void {
        var j = index;
        while (j + 1 < self.len) : (j += 1) {
            self.at(j).* = self.at(j + 1).*;
        }
        self.len -= 1;
    }

    fn popFront(self: *EventQueue) ?QueuedEvent {
        if (self.len == 0) return null;
        const entry = self.items[self.head];
        self.head = (self.head + 1) % queue_capacity;
        self.len -= 1;
        return entry;
    }
};

// ---------------------------------------------------------------------------
// Dynamic library shim (single place to swap for `std.DynLib`)
// ---------------------------------------------------------------------------

const posix_dl = struct {
    const RTLD_NOW: c_int = 2;
    extern "c" fn dlopen(path: [*:0]const u8, mode: c_int) ?*anyopaque;
    extern "c" fn dlsym(handle: ?*anyopaque, symbol: [*:0]const u8) ?*anyopaque;
    extern "c" fn dlclose(handle: ?*anyopaque) c_int;
};

const win_dl = struct {
    extern "kernel32" fn LoadLibraryA(name: [*:0]const u8) callconv(.c) ?*anyopaque;
    extern "kernel32" fn GetProcAddress(module: ?*anyopaque, name: [*:0]const u8) callconv(.c) ?*anyopaque;
    extern "kernel32" fn FreeLibrary(module: ?*anyopaque) callconv(.c) i32;
};

const DynLib = struct {
    handle: *anyopaque,

    fn open(candidates: []const [:0]const u8) ?DynLib {
        for (candidates) |name| {
            const h: ?*anyopaque = switch (builtin.os.tag) {
                .windows => win_dl.LoadLibraryA(name.ptr),
                else => posix_dl.dlopen(name.ptr, posix_dl.RTLD_NOW),
            };
            if (h) |handle| return .{ .handle = handle };
        }
        return null;
    }

    fn lookupRaw(self: DynLib, name: [:0]const u8) ?*anyopaque {
        return switch (builtin.os.tag) {
            .windows => win_dl.GetProcAddress(self.handle, name.ptr),
            else => posix_dl.dlsym(self.handle, name.ptr),
        };
    }

    fn lookup(self: DynLib, comptime T: type, name: [:0]const u8) ?T {
        const raw = self.lookupRaw(name) orelse return null;
        const typed: T = @ptrCast(@alignCast(raw));
        return typed;
    }

    fn close(self: DynLib) void {
        switch (builtin.os.tag) {
            .windows => _ = win_dl.FreeLibrary(self.handle),
            else => _ = posix_dl.dlclose(self.handle),
        }
    }
};

/// Resolves `name` into `*dest`, using the declared type of `dest.*`.
fn bindSym(lib: DynLib, dest: anytype, name: [:0]const u8) Error!void {
    dest.* = lib.lookup(@TypeOf(dest.*), name) orelse return error.SymbolNotFound;
}

// ---------------------------------------------------------------------------
// Unsupported OS stub
// ---------------------------------------------------------------------------

const UnsupportedNative = struct {
    fn open(_: *PlatformWindow, _: WindowOptions) Error!void {
        return error.Unsupported;
    }
    fn close(_: *UnsupportedNative) void {}
    fn pump(_: *UnsupportedNative, _: *PlatformWindow) void {}
    fn createSurface(_: *UnsupportedNative, _: VkInstance, _: PFN_vkGetInstanceProcAddr) Error!VkSurfaceKHR {
        return error.Unsupported;
    }
    fn setFullscreen(_: *UnsupportedNative, _: bool) bool {
        return false;
    }
};

// ---------------------------------------------------------------------------
// Linux: XCB backend
// ---------------------------------------------------------------------------

const xcb = struct {
    // Layouts copied from `C_Bindings` in src/render/vk_context.zig.
    const connection_t = opaque {};
    const window_t = u32;
    const colormap_t = u32;
    const atom_t = u32;
    const visualid_t = u32;
    const timestamp_t = u32;
    const keysym_t = u32;
    const keycode_t = u8;
    const button_t = u8;

    const KEY_PRESS: u8 = 2;
    const KEY_RELEASE: u8 = 3;
    const BUTTON_PRESS: u8 = 4;
    const BUTTON_RELEASE: u8 = 5;
    const MOTION_NOTIFY: u8 = 6;
    const EXPOSE: u8 = 12;
    const CONFIGURE_NOTIFY: u8 = 22;
    const SELECTION_NOTIFY: u8 = 31;
    const CLIENT_MESSAGE: u8 = 33;

    const COPY_FROM_PARENT: u8 = 0;
    const WINDOW_CLASS_INPUT_OUTPUT: u16 = 1;
    const CW_BACK_PIXEL: u32 = 2;
    const CW_EVENT_MASK: u32 = 2048;
    const EVENT_MASK_KEY_PRESS: u32 = 1;
    const EVENT_MASK_KEY_RELEASE: u32 = 2;
    const EVENT_MASK_BUTTON_PRESS: u32 = 4;
    const EVENT_MASK_BUTTON_RELEASE: u32 = 8;
    const EVENT_MASK_POINTER_MOTION: u32 = 64;
    const EVENT_MASK_EXPOSURE: u32 = 32768;
    const EVENT_MASK_STRUCTURE_NOTIFY: u32 = 131072;
    const EVENT_MASK_SUBSTRUCTURE_NOTIFY: u32 = 524288;
    const EVENT_MASK_SUBSTRUCTURE_REDIRECT: u32 = 1048576;
    const PROP_MODE_REPLACE: u8 = 0;
    const ATOM_NONE: u32 = 0;
    const ATOM_ATOM: u32 = 4;
    const ATOM_STRING: u32 = 31;
    const ATOM_CARDINAL: u32 = 6;
    const ATOM_WM_NAME: u32 = 39;
    const GET_PROPERTY_TYPE_ANY: u32 = 0;
    const MOD_MASK_SHIFT: u16 = 1;
    const MOD_MASK_CONTROL: u16 = 4;
    const MOD_MASK_1: u16 = 8;
    const MOD_MASK_4: u16 = 64;

    const generic_event_t = extern struct {
        response_type: u8 = 0,
        pad0: u8 = 0,
        sequence: u16 = 0,
        pad: [7]u32 = std.mem.zeroes([7]u32),
        full_sequence: u32 = 0,
    };
    const generic_error_t = extern struct {
        response_type: u8 = 0,
        error_code: u8 = 0,
        sequence: u16 = 0,
        resource_id: u32 = 0,
        minor_code: u16 = 0,
        major_code: u8 = 0,
        pad0: u8 = 0,
        pad: [5]u32 = std.mem.zeroes([5]u32),
        full_sequence: u32 = 0,
    };
    const void_cookie_t = extern struct { sequence: c_uint = 0 };
    const intern_atom_cookie_t = extern struct { sequence: c_uint = 0 };
    const get_property_cookie_t = extern struct { sequence: c_uint = 0 };
    const get_keyboard_mapping_cookie_t = extern struct { sequence: c_uint = 0 };

    const screen_t = extern struct {
        root: window_t = 0,
        default_colormap: colormap_t = 0,
        white_pixel: u32 = 0,
        black_pixel: u32 = 0,
        current_input_masks: u32 = 0,
        width_in_pixels: u16 = 0,
        height_in_pixels: u16 = 0,
        width_in_millimeters: u16 = 0,
        height_in_millimeters: u16 = 0,
        min_installed_maps: u16 = 0,
        max_installed_maps: u16 = 0,
        root_visual: visualid_t = 0,
        backing_stores: u8 = 0,
        save_unders: u8 = 0,
        root_depth: u8 = 0,
        allowed_depths_len: u8 = 0,
    };
    const screen_iterator_t = extern struct {
        data: [*c]screen_t = null,
        rem: c_int = 0,
        index: c_int = 0,
    };
    const setup_t = extern struct {
        status: u8 = 0,
        pad0: u8 = 0,
        protocol_major_version: u16 = 0,
        protocol_minor_version: u16 = 0,
        length: u16 = 0,
        release_number: u32 = 0,
        resource_id_base: u32 = 0,
        resource_id_mask: u32 = 0,
        motion_buffer_size: u32 = 0,
        vendor_len: u16 = 0,
        maximum_request_length: u16 = 0,
        roots_len: u8 = 0,
        pixmap_formats_len: u8 = 0,
        image_byte_order: u8 = 0,
        bitmap_format_bit_order: u8 = 0,
        bitmap_format_scanline_unit: u8 = 0,
        bitmap_format_scanline_pad: u8 = 0,
        min_keycode: keycode_t = 0,
        max_keycode: keycode_t = 0,
        pad1: [4]u8 = std.mem.zeroes([4]u8),
    };
    /// Shared layout of key / button press+release and motion events.
    const input_event_t = extern struct {
        response_type: u8 = 0,
        detail: u8 = 0,
        sequence: u16 = 0,
        time: timestamp_t = 0,
        root: window_t = 0,
        event: window_t = 0,
        child: window_t = 0,
        root_x: i16 = 0,
        root_y: i16 = 0,
        event_x: i16 = 0,
        event_y: i16 = 0,
        state: u16 = 0,
        same_screen: u8 = 0,
        pad0: u8 = 0,
    };
    const configure_notify_event_t = extern struct {
        response_type: u8 = 0,
        pad0: u8 = 0,
        sequence: u16 = 0,
        event: window_t = 0,
        window: window_t = 0,
        above_sibling: window_t = 0,
        x: i16 = 0,
        y: i16 = 0,
        width: u16 = 0,
        height: u16 = 0,
        border_width: u16 = 0,
        override_redirect: u8 = 0,
        pad1: u8 = 0,
    };
    const selection_notify_event_t = extern struct {
        response_type: u8 = 0,
        pad0: u8 = 0,
        sequence: u16 = 0,
        time: timestamp_t = 0,
        requestor: window_t = 0,
        selection: atom_t = 0,
        target: atom_t = 0,
        property: atom_t = 0,
    };
    const client_message_data_t = extern union {
        data8: [20]u8,
        data16: [10]u16,
        data32: [5]u32,
    };
    const client_message_event_t = extern struct {
        response_type: u8 = 0,
        format: u8 = 0,
        sequence: u16 = 0,
        window: window_t = 0,
        type: atom_t = 0,
        data: client_message_data_t = std.mem.zeroes(client_message_data_t),
    };
    const intern_atom_reply_t = extern struct {
        response_type: u8 = 0,
        pad0: u8 = 0,
        sequence: u16 = 0,
        length: u32 = 0,
        atom: atom_t = 0,
    };
    const get_property_reply_t = extern struct {
        response_type: u8 = 0,
        format: u8 = 0,
        sequence: u16 = 0,
        length: u32 = 0,
        type: atom_t = 0,
        bytes_after: u32 = 0,
        value_len: u32 = 0,
        pad0: [12]u8 = std.mem.zeroes([12]u8),
    };
    const get_keyboard_mapping_reply_t = extern struct {
        response_type: u8 = 0,
        keysyms_per_keycode: u8 = 0,
        sequence: u16 = 0,
        length: u32 = 0,
        pad0: [24]u8 = std.mem.zeroes([24]u8),
    };

    const Fns = struct {
        connect: *const fn (displayname: ?[*:0]const u8, screenp: *c_int) callconv(.c) ?*connection_t,
        disconnect: *const fn (c: ?*connection_t) callconv(.c) void,
        connection_has_error: *const fn (c: ?*connection_t) callconv(.c) c_int,
        get_setup: *const fn (c: ?*connection_t) callconv(.c) ?*const setup_t,
        setup_roots_iterator: *const fn (R: ?*const setup_t) callconv(.c) screen_iterator_t,
        screen_next: *const fn (i: *screen_iterator_t) callconv(.c) void,
        generate_id: *const fn (c: ?*connection_t) callconv(.c) u32,
        create_window: *const fn (c: ?*connection_t, depth: u8, wid: window_t, parent: window_t, x: i16, y: i16, width: u16, height: u16, border_width: u16, _class: u16, visual: visualid_t, value_mask: u32, value_list: ?*const anyopaque) callconv(.c) void_cookie_t,
        destroy_window: *const fn (c: ?*connection_t, window: window_t) callconv(.c) void_cookie_t,
        map_window: *const fn (c: ?*connection_t, window: window_t) callconv(.c) void_cookie_t,
        change_property: *const fn (c: ?*connection_t, mode: u8, window: window_t, property: atom_t, @"type": atom_t, format: u8, data_len: u32, data: ?*const anyopaque) callconv(.c) void_cookie_t,
        intern_atom: *const fn (c: ?*connection_t, only_if_exists: u8, name_len: u16, name: [*]const u8) callconv(.c) intern_atom_cookie_t,
        intern_atom_reply: *const fn (c: ?*connection_t, cookie: intern_atom_cookie_t, e: ?*?*generic_error_t) callconv(.c) ?*intern_atom_reply_t,
        flush: *const fn (c: ?*connection_t) callconv(.c) c_int,
        poll_for_event: *const fn (c: ?*connection_t) callconv(.c) ?*generic_event_t,
        send_event: *const fn (c: ?*connection_t, propagate: u8, destination: window_t, event_mask: u32, event: [*c]const u8) callconv(.c) void_cookie_t,
        convert_selection: *const fn (c: ?*connection_t, requestor: window_t, selection: atom_t, target: atom_t, property: atom_t, time: timestamp_t) callconv(.c) void_cookie_t,
        get_property: *const fn (c: ?*connection_t, _delete: u8, window: window_t, property: atom_t, @"type": atom_t, long_offset: u32, long_length: u32) callconv(.c) get_property_cookie_t,
        get_property_reply: *const fn (c: ?*connection_t, cookie: get_property_cookie_t, e: ?*?*generic_error_t) callconv(.c) ?*get_property_reply_t,
        get_property_value: *const fn (R: ?*const get_property_reply_t) callconv(.c) ?*anyopaque,
        get_property_value_length: *const fn (R: ?*const get_property_reply_t) callconv(.c) c_int,
        get_keyboard_mapping: *const fn (c: ?*connection_t, first_keycode: keycode_t, count: u8) callconv(.c) get_keyboard_mapping_cookie_t,
        get_keyboard_mapping_reply: *const fn (c: ?*connection_t, cookie: get_keyboard_mapping_cookie_t, e: ?*?*generic_error_t) callconv(.c) ?*get_keyboard_mapping_reply_t,

        fn load(lib: DynLib) Error!Fns {
            var f: Fns = undefined;
            try bindSym(lib, &f.connect, "xcb_connect");
            try bindSym(lib, &f.disconnect, "xcb_disconnect");
            try bindSym(lib, &f.connection_has_error, "xcb_connection_has_error");
            try bindSym(lib, &f.get_setup, "xcb_get_setup");
            try bindSym(lib, &f.setup_roots_iterator, "xcb_setup_roots_iterator");
            try bindSym(lib, &f.screen_next, "xcb_screen_next");
            try bindSym(lib, &f.generate_id, "xcb_generate_id");
            try bindSym(lib, &f.create_window, "xcb_create_window");
            try bindSym(lib, &f.destroy_window, "xcb_destroy_window");
            try bindSym(lib, &f.map_window, "xcb_map_window");
            try bindSym(lib, &f.change_property, "xcb_change_property");
            try bindSym(lib, &f.intern_atom, "xcb_intern_atom");
            try bindSym(lib, &f.intern_atom_reply, "xcb_intern_atom_reply");
            try bindSym(lib, &f.flush, "xcb_flush");
            try bindSym(lib, &f.poll_for_event, "xcb_poll_for_event");
            try bindSym(lib, &f.send_event, "xcb_send_event");
            try bindSym(lib, &f.convert_selection, "xcb_convert_selection");
            try bindSym(lib, &f.get_property, "xcb_get_property");
            try bindSym(lib, &f.get_property_reply, "xcb_get_property_reply");
            try bindSym(lib, &f.get_property_value, "xcb_get_property_value");
            try bindSym(lib, &f.get_property_value_length, "xcb_get_property_value_length");
            try bindSym(lib, &f.get_keyboard_mapping, "xcb_get_keyboard_mapping");
            try bindSym(lib, &f.get_keyboard_mapping_reply, "xcb_get_keyboard_mapping_reply");
            return f;
        }
    };
};

const XcbAtoms = struct {
    wm_protocols: u32 = 0,
    wm_delete_window: u32 = 0,
    net_wm_name: u32 = 0,
    net_wm_icon: u32 = 0,
    utf8_string: u32 = 0,
    xdnd_aware: u32 = 0,
    xdnd_enter: u32 = 0,
    xdnd_position: u32 = 0,
    xdnd_status: u32 = 0,
    xdnd_drop: u32 = 0,
    xdnd_finished: u32 = 0,
    xdnd_selection: u32 = 0,
    xdnd_action_copy: u32 = 0,
    uri_list: u32 = 0,
    drop_property: u32 = 0,
    net_wm_state: u32 = 0,
    net_wm_state_fullscreen: u32 = 0,
};

/// EWMH `_NET_WM_STATE` actions.
const net_wm_state_remove: u32 = 0;
const net_wm_state_add: u32 = 1;
/// EWMH source indication: a normal application.
const net_wm_source_application: u32 = 1;

/// The `_NET_WM_STATE` `ClientMessage` that asks the window manager to add or
/// remove `_NET_WM_STATE_FULLSCREEN` on `win` (EWMH; sent to the root window).
fn xcbFullscreenMessage(win: xcb.window_t, net_wm_state: u32, fullscreen: u32, on: bool) xcb.client_message_event_t {
    return .{
        .response_type = xcb.CLIENT_MESSAGE,
        .format = 32,
        .window = win,
        .type = net_wm_state,
        .data = .{ .data32 = .{
            if (on) net_wm_state_add else net_wm_state_remove,
            fullscreen,
            0,
            net_wm_source_application,
            0,
        } },
    };
}

/// Whether the root window's `_NET_SUPPORTED` value lists `fullscreen`
/// (EWMH: a compliant window manager sets it to the atoms it supports, as type
/// `ATOM` and format 32). A value of any other type or format, an empty list,
/// or a missing `_NET_WM_STATE_FULLSCREEN` atom counts as not supported.
fn netSupportedHasFullscreen(prop_type: u32, format: u8, supported: []const u32, fullscreen: u32) bool {
    if (prop_type != xcb.ATOM_ATOM or format != 32) return false;
    if (fullscreen == xcb.ATOM_NONE) return false;
    return std.mem.indexOfScalar(u32, supported, fullscreen) != null;
}

/// Reads the root window's `_NET_SUPPORTED` once and tells whether it lists
/// `_NET_WM_STATE_FULLSCREEN`. A property that cannot be read (no such atom,
/// no reply, or not set) counts as not supported, like an atom that cannot be
/// interned.
fn xcbFullscreenSupported(f: *const xcb.Fns, conn: *xcb.connection_t, root: xcb.window_t, fullscreen: u32) bool {
    const net_supported = xcbInternAtom(f, conn, 1, "_NET_SUPPORTED");
    if (net_supported == xcb.ATOM_NONE or fullscreen == xcb.ATOM_NONE) return false;
    // `_delete` stays 0: the property belongs to the window manager.
    const cookie = f.get_property(conn, 0, root, net_supported, xcb.ATOM_ATOM, 0, 65536);
    const reply = f.get_property_reply(conn, cookie, null) orelse return false;
    defer std.c.free(reply);
    const len_bytes = f.get_property_value_length(reply);
    if (len_bytes <= 0) return false;
    const val = f.get_property_value(reply) orelse return false;
    const items: [*]const u32 = @ptrCast(@alignCast(val));
    return netSupportedHasFullscreen(reply.type, reply.format, items[0..@as(usize, @intCast(len_bytes)) / 4], fullscreen);
}

const XcbVkSurfaceCreateInfo = extern struct {
    sType: u32 = vk_structure_type_xcb_surface_create_info_khr,
    pNext: ?*const anyopaque = null,
    flags: u32 = 0,
    connection: ?*xcb.connection_t = null,
    window: xcb.window_t = 0,
};

const XcbNative = struct {
    lib: DynLib,
    fns: xcb.Fns,
    conn: *xcb.connection_t,
    win: xcb.window_t,
    root: xcb.window_t,
    atoms: XcbAtoms,
    kmap: ?*xcb.get_keyboard_mapping_reply_t,
    min_keycode: u8,
    xdnd_source: xcb.window_t = 0,
    connection_lost: bool = false,
    /// The window manager lists `_NET_WM_STATE_FULLSCREEN` in `_NET_SUPPORTED`.
    fullscreen_supported: bool = false,

    fn open(w: *PlatformWindow, opts: WindowOptions) Error!void {
        const lib = DynLib.open(&.{ "libxcb.so.1", "libxcb.so" }) orelse return error.LibraryNotFound;
        errdefer lib.close();
        const f = try xcb.Fns.load(lib);

        var screen_num: c_int = 0;
        const conn = f.connect(null, &screen_num) orelse return error.DisplayUnavailable;
        errdefer f.disconnect(conn);
        if (f.connection_has_error(conn) != 0) return error.DisplayUnavailable;

        const setup = f.get_setup(conn) orelse return error.DisplayUnavailable;
        var iter = f.setup_roots_iterator(setup);
        var s_idx: c_int = 0;
        while (s_idx < screen_num and iter.rem > 0) : (s_idx += 1) {
            f.screen_next(&iter);
        }
        if (iter.rem == 0) return error.DisplayUnavailable;
        const screen = iter.data[0];

        const win = f.generate_id(conn);
        const value_mask: u32 = xcb.CW_BACK_PIXEL | xcb.CW_EVENT_MASK;
        const event_mask: u32 = xcb.EVENT_MASK_EXPOSURE |
            xcb.EVENT_MASK_KEY_PRESS |
            xcb.EVENT_MASK_KEY_RELEASE |
            xcb.EVENT_MASK_STRUCTURE_NOTIFY |
            xcb.EVENT_MASK_BUTTON_PRESS |
            xcb.EVENT_MASK_BUTTON_RELEASE |
            xcb.EVENT_MASK_POINTER_MOTION;
        const value_list = [_]u32{ screen.black_pixel, event_mask };
        _ = f.create_window(
            conn,
            xcb.COPY_FROM_PARENT,
            win,
            screen.root,
            0,
            0,
            @intCast(@min(opts.width, std.math.maxInt(u16))),
            @intCast(@min(opts.height, std.math.maxInt(u16))),
            0,
            xcb.WINDOW_CLASS_INPUT_OUTPUT,
            screen.root_visual,
            value_mask,
            &value_list,
        );
        errdefer _ = f.destroy_window(conn, win);

        var atoms: XcbAtoms = .{};
        atoms.wm_protocols = xcbInternAtom(&f, conn, 1, "WM_PROTOCOLS");
        atoms.wm_delete_window = xcbInternAtom(&f, conn, 0, "WM_DELETE_WINDOW");
        atoms.net_wm_name = xcbInternAtom(&f, conn, 0, "_NET_WM_NAME");
        atoms.utf8_string = xcbInternAtom(&f, conn, 0, "UTF8_STRING");
        atoms.xdnd_aware = xcbInternAtom(&f, conn, 0, "XdndAware");
        atoms.xdnd_enter = xcbInternAtom(&f, conn, 0, "XdndEnter");
        atoms.xdnd_position = xcbInternAtom(&f, conn, 0, "XdndPosition");
        atoms.xdnd_status = xcbInternAtom(&f, conn, 0, "XdndStatus");
        atoms.xdnd_drop = xcbInternAtom(&f, conn, 0, "XdndDrop");
        atoms.xdnd_finished = xcbInternAtom(&f, conn, 0, "XdndFinished");
        atoms.xdnd_selection = xcbInternAtom(&f, conn, 0, "XdndSelection");
        atoms.xdnd_action_copy = xcbInternAtom(&f, conn, 0, "XdndActionCopy");
        atoms.uri_list = xcbInternAtom(&f, conn, 0, "text/uri-list");
        atoms.drop_property = xcbInternAtom(&f, conn, 0, "ZVR_XDND_DATA");
        atoms.net_wm_icon = xcbInternAtom(&f, conn, 0, "_NET_WM_ICON");
        atoms.net_wm_state = xcbInternAtom(&f, conn, 0, "_NET_WM_STATE");
        atoms.net_wm_state_fullscreen = xcbInternAtom(&f, conn, 0, "_NET_WM_STATE_FULLSCREEN");
        const fullscreen_supported = xcbFullscreenSupported(&f, conn, screen.root, atoms.net_wm_state_fullscreen);

        const title_len: u32 = @intCast(opts.title.len);
        _ = f.change_property(conn, xcb.PROP_MODE_REPLACE, win, xcb.ATOM_WM_NAME, xcb.ATOM_STRING, 8, title_len, opts.title.ptr);
        if (atoms.net_wm_name != xcb.ATOM_NONE and atoms.utf8_string != xcb.ATOM_NONE) {
            _ = f.change_property(conn, xcb.PROP_MODE_REPLACE, win, atoms.net_wm_name, atoms.utf8_string, 8, title_len, opts.title.ptr);
        }
        if (atoms.wm_protocols != xcb.ATOM_NONE and atoms.wm_delete_window != xcb.ATOM_NONE) {
            _ = f.change_property(conn, xcb.PROP_MODE_REPLACE, win, atoms.wm_protocols, xcb.ATOM_ATOM, 32, 1, &atoms.wm_delete_window);
        }
        if (atoms.net_wm_icon != xcb.ATOM_NONE) xcbSetAppIcon(&f, conn, win, atoms.net_wm_icon, w.gpa);
        if (atoms.xdnd_aware != xcb.ATOM_NONE) {
            const xdnd_version: u32 = 5;
            _ = f.change_property(conn, xcb.PROP_MODE_REPLACE, win, atoms.xdnd_aware, xcb.ATOM_ATOM, 32, 1, &xdnd_version);
        }

        _ = f.map_window(conn, win);
        _ = f.flush(conn);

        const min_kc = setup.min_keycode;
        const kc_count: u8 = if (setup.max_keycode >= min_kc) setup.max_keycode - min_kc + 1 else 0;
        const kmap_cookie = f.get_keyboard_mapping(conn, min_kc, kc_count);
        const kmap = f.get_keyboard_mapping_reply(conn, kmap_cookie, null);

        w.native = .{
            .lib = lib,
            .fns = f,
            .conn = conn,
            .win = win,
            .root = screen.root,
            .atoms = atoms,
            .kmap = kmap,
            .min_keycode = min_kc,
            .fullscreen_supported = fullscreen_supported,
        };
    }

    fn close(self: *XcbNative) void {
        if (self.kmap) |k| std.c.free(k);
        _ = self.fns.destroy_window(self.conn, self.win);
        _ = self.fns.flush(self.conn);
        self.fns.disconnect(self.conn);
        self.lib.close();
    }

    fn createSurface(self: *XcbNative, instance: VkInstance, gipa: PFN_vkGetInstanceProcAddr) Error!VkSurfaceKHR {
        const ci: XcbVkSurfaceCreateInfo = .{ .connection = self.conn, .window = self.win };
        return createSurfaceWith(XcbVkSurfaceCreateInfo, instance, gipa, "vkCreateXcbSurfaceKHR", &ci);
    }

    /// Asks the window manager through `_NET_WM_STATE` (EWMH). The window
    /// manager keeps and restores the previous size and position; the new size
    /// arrives as `ConfigureNotify`. Sends nothing and returns false when the
    /// window manager does not list `_NET_WM_STATE_FULLSCREEN` in `_NET_SUPPORTED`.
    fn setFullscreen(self: *XcbNative, on: bool) bool {
        if (self.connection_lost) return false;
        if (!self.fullscreen_supported) return false;
        if (self.atoms.net_wm_state == xcb.ATOM_NONE or self.atoms.net_wm_state_fullscreen == xcb.ATOM_NONE) return false;
        const msg = xcbFullscreenMessage(self.win, self.atoms.net_wm_state, self.atoms.net_wm_state_fullscreen, on);
        const mask = xcb.EVENT_MASK_SUBSTRUCTURE_REDIRECT | xcb.EVENT_MASK_SUBSTRUCTURE_NOTIFY;
        _ = self.fns.send_event(self.conn, 0, self.root, mask, @ptrCast(&msg));
        if (self.fns.flush(self.conn) <= 0) return false;
        return true;
    }

    fn pump(self: *XcbNative, w: *PlatformWindow) void {
        while (self.fns.poll_for_event(self.conn)) |ev| {
            defer std.c.free(ev);
            self.handleEvent(w, ev);
        }
        if (!self.connection_lost and self.fns.connection_has_error(self.conn) != 0) {
            self.connection_lost = true;
            w.emitClose();
        }
    }

    fn handleEvent(self: *XcbNative, w: *PlatformWindow, ev: *xcb.generic_event_t) void {
        const ev_type = ev.response_type & ~@as(u8, 0x80);
        switch (ev_type) {
            xcb.EXPOSE => w.redraw_requested = true,
            xcb.CONFIGURE_NOTIFY => {
                const cfg: *const xcb.configure_notify_event_t = @ptrCast(@alignCast(ev));
                w.emitResize(cfg.width, cfg.height);
            },
            xcb.BUTTON_PRESS, xcb.BUTTON_RELEASE => {
                const bp: *const xcb.input_event_t = @ptrCast(@alignCast(ev));
                const mods = xcbMods(bp.state);
                const fx: f32 = @floatFromInt(bp.event_x);
                const fy: f32 = @floatFromInt(bp.event_y);
                const down = ev_type == xcb.BUTTON_PRESS;
                switch (bp.detail) {
                    4, 5 => if (down) w.emitWheel(fx, fy, if (bp.detail == 4) 1.0 else -1.0, mods),
                    6, 7 => {}, // horizontal scroll: not part of the event model
                    else => w.emitButton(down, fx, fy, xcbButton(bp.detail), mods),
                }
            },
            xcb.MOTION_NOTIFY => {
                const mn: *const xcb.input_event_t = @ptrCast(@alignCast(ev));
                w.emitPointerMove(@floatFromInt(mn.event_x), @floatFromInt(mn.event_y), xcbMods(mn.state));
            },
            xcb.KEY_PRESS, xcb.KEY_RELEASE => {
                const kp: *const xcb.input_event_t = @ptrCast(@alignCast(ev));
                const mods = xcbMods(kp.state);
                const sym = xcbLookupKeysym(self.kmap, self.min_keycode, kp.detail, 0);
                const shifted = if (mods.shift) xcbLookupKeysym(self.kmap, self.min_keycode, kp.detail, 1) else 0;
                const cp = keysymToCodepoint(if (shifted != 0) shifted else sym);
                w.emitKey(ev_type == xcb.KEY_PRESS, .{ .key = keyFromX11Keysym(sym, cp), .codepoint = cp, .native_code = sym }, mods);
            },
            xcb.CLIENT_MESSAGE => self.handleClientMessage(w, @ptrCast(@alignCast(ev))),
            xcb.SELECTION_NOTIFY => self.handleSelectionNotify(w, @ptrCast(@alignCast(ev))),
            else => {},
        }
    }

    fn handleClientMessage(self: *XcbNative, w: *PlatformWindow, cm: *const xcb.client_message_event_t) void {
        const a = &self.atoms;
        if (cm.type == a.wm_protocols and a.wm_delete_window != xcb.ATOM_NONE and cm.data.data32[0] == a.wm_delete_window) {
            w.emitClose();
        } else if (a.xdnd_enter != xcb.ATOM_NONE and cm.type == a.xdnd_enter) {
            self.xdnd_source = cm.data.data32[0];
        } else if (a.xdnd_position != xcb.ATOM_NONE and cm.type == a.xdnd_position) {
            self.xdnd_source = cm.data.data32[0];
            var st: xcb.client_message_event_t = std.mem.zeroes(xcb.client_message_event_t);
            st.response_type = xcb.CLIENT_MESSAGE;
            st.format = 32;
            st.window = self.xdnd_source;
            st.type = a.xdnd_status;
            st.data.data32[0] = self.win;
            st.data.data32[1] = 1; // accept
            st.data.data32[4] = a.xdnd_action_copy;
            _ = self.fns.send_event(self.conn, 0, self.xdnd_source, 0, @ptrCast(&st));
            _ = self.fns.flush(self.conn);
        } else if (a.xdnd_drop != xcb.ATOM_NONE and cm.type == a.xdnd_drop) {
            self.xdnd_source = cm.data.data32[0];
            const target = if (a.uri_list != xcb.ATOM_NONE) a.uri_list else xcb.ATOM_STRING;
            _ = self.fns.convert_selection(self.conn, self.win, a.xdnd_selection, target, a.drop_property, cm.data.data32[2]);
            _ = self.fns.flush(self.conn);
        }
    }

    fn handleSelectionNotify(self: *XcbNative, w: *PlatformWindow, sn: *const xcb.selection_notify_event_t) void {
        const a = &self.atoms;
        if (sn.selection != a.xdnd_selection) return;
        if (sn.property == xcb.ATOM_NONE) {
            if (a.uri_list != xcb.ATOM_NONE and sn.target == a.uri_list) {
                // Retry as plain STRING before giving up.
                _ = self.fns.convert_selection(self.conn, self.win, a.xdnd_selection, xcb.ATOM_STRING, a.drop_property, sn.time);
                _ = self.fns.flush(self.conn);
                return;
            }
            self.sendXdndFinished(false);
            return;
        }

        var accepted = false;
        var dropped: std.ArrayList([]u8) = .empty;
        const cookie = self.fns.get_property(self.conn, 1, self.win, sn.property, xcb.GET_PROPERTY_TYPE_ANY, 0, 65536);
        if (self.fns.get_property_reply(self.conn, cookie, null)) |reply| {
            defer std.c.free(reply);
            const val_len = self.fns.get_property_value_length(reply);
            if (val_len > 0) {
                if (self.fns.get_property_value(reply)) |val| {
                    const bytes: [*]const u8 = @ptrCast(val);
                    var line_it = std.mem.tokenizeAny(u8, bytes[0..@intCast(val_len)], "\r\n");
                    while (line_it.next()) |line| {
                        const decoded = decodeFileUriLineAlloc(w.gpa, line) catch continue;
                        if (decoded) |path| {
                            w.collectDropOwned(&dropped, path);
                            accepted = true;
                        }
                    }
                }
            }
        }
        w.emitDropList(&dropped);
        self.sendXdndFinished(accepted);
    }

    fn sendXdndFinished(self: *XcbNative, accepted: bool) void {
        const a = &self.atoms;
        if (self.xdnd_source == 0 or a.xdnd_finished == xcb.ATOM_NONE) return;
        var fin: xcb.client_message_event_t = std.mem.zeroes(xcb.client_message_event_t);
        fin.response_type = xcb.CLIENT_MESSAGE;
        fin.format = 32;
        fin.window = self.xdnd_source;
        fin.type = a.xdnd_finished;
        fin.data.data32[0] = self.win;
        fin.data.data32[1] = if (accepted) 1 else 0;
        fin.data.data32[2] = if (accepted) a.xdnd_action_copy else xcb.ATOM_NONE;
        _ = self.fns.send_event(self.conn, 0, self.xdnd_source, 0, @ptrCast(&fin));
        _ = self.fns.flush(self.conn);
        self.xdnd_source = 0;
    }
};

/// Sets `_NET_WM_ICON` to the 32 and 48 px images of the application icon
/// (`014` FR-015): for each, its width, height and ARGB pixels, top row first.
/// Any failure leaves the window without an icon.
fn xcbSetAppIcon(f: *const xcb.Fns, conn: *xcb.connection_t, win: u32, prop: u32, gpa: Allocator) void {
    const sizes = [_]u32{ 32, 48 };
    var total: usize = 0;
    for (sizes) |size| total += 2 + @as(usize, size) * size;
    const data = gpa.alloc(u32, total) catch return;
    defer gpa.free(data);
    var at: usize = 0;
    for (sizes) |size| {
        var img = icon_ico.decodeSquare(gpa, icon_ico.app_ico, size) catch return;
        defer img.deinit(gpa);
        data[at] = img.width;
        data[at + 1] = img.height;
        @memcpy(data[at + 2 ..][0..img.pixels.len], img.pixels);
        at += 2 + img.pixels.len;
    }
    _ = f.change_property(conn, xcb.PROP_MODE_REPLACE, win, prop, xcb.ATOM_CARDINAL, 32, @intCast(total), data.ptr);
}

fn xcbInternAtom(f: *const xcb.Fns, conn: *xcb.connection_t, only_if_exists: u8, name: []const u8) u32 {
    const cookie = f.intern_atom(conn, only_if_exists, @intCast(name.len), name.ptr);
    const reply = f.intern_atom_reply(conn, cookie, null) orelse return xcb.ATOM_NONE;
    defer std.c.free(reply);
    return reply.atom;
}

fn xcbLookupKeysym(reply: ?*xcb.get_keyboard_mapping_reply_t, min_keycode: u8, keycode: u8, column: usize) u32 {
    const r = reply orelse return 0;
    if (keycode < min_keycode or column >= r.keysyms_per_keycode) return 0;
    const raw: [*]const u8 = @ptrCast(r);
    const syms_ptr: [*]const xcb.keysym_t = @ptrCast(@alignCast(raw + @sizeOf(xcb.get_keyboard_mapping_reply_t)));
    const idx = (@as(usize, keycode - min_keycode)) * @as(usize, r.keysyms_per_keycode) + column;
    if (idx >= @as(usize, r.length)) return 0;
    return syms_ptr[idx];
}

fn xcbMods(state: u16) Modifiers {
    return .{
        .shift = (state & xcb.MOD_MASK_SHIFT) != 0,
        .ctrl = (state & xcb.MOD_MASK_CONTROL) != 0,
        .alt = (state & xcb.MOD_MASK_1) != 0,
        .super = (state & xcb.MOD_MASK_4) != 0,
    };
}

fn xcbButton(detail: u8) PointerButton {
    return switch (detail) {
        1 => .left,
        2 => .middle,
        3 => .right,
        else => .other,
    };
}

/// Maps an X11 keysym (column 0) to an OS-neutral key.
fn keyFromX11Keysym(sym: u32, codepoint: u21) Key {
    return switch (sym) {
        0xff1b => .escape,
        0xff0d, 0xff8d => .enter,
        0xff09 => .tab,
        0xff08 => .backspace,
        0xffff => .delete,
        0x0020 => .space,
        0xff51 => .left,
        0xff52 => .up,
        0xff53 => .right,
        0xff54 => .down,
        0xff50 => .home,
        0xff57 => .end,
        0xff55 => .page_up,
        0xff56 => .page_down,
        0xffbe => .f1,
        0xffbf => .f2,
        0xffc0 => .f3,
        0xffc1 => .f4,
        0xffc2 => .f5,
        0xffc3 => .f6,
        0xffc4 => .f7,
        0xffc5 => .f8,
        0xffc6 => .f9,
        0xffc7 => .f10,
        0xffc8 => .f11,
        0xffc9 => .f12,
        else => if (codepoint != 0) .character else .unknown,
    };
}

/// Latin-1 keysyms map 1:1 to Unicode; `0x01xxxxxx` keysyms carry a Unicode scalar.
fn keysymToCodepoint(sym: u32) u21 {
    if ((sym >= 0x20 and sym <= 0x7e) or (sym >= 0xa0 and sym <= 0xff)) return @intCast(sym);
    if ((sym & 0xff000000) == 0x01000000) {
        const cp = sym & 0x00ffffff;
        if (cp <= 0x10ffff) return @intCast(cp);
    }
    return 0;
}

// ---------------------------------------------------------------------------
// Windows: Win32 backend
// ---------------------------------------------------------------------------

const win32 = struct {
    const HWND = *anyopaque;
    const WNDPROC = *const fn (hwnd: HWND, msg: u32, wparam: usize, lparam: isize) callconv(.c) isize;

    const WNDCLASSEXW = extern struct {
        cbSize: u32,
        style: u32,
        lpfnWndProc: WNDPROC,
        cbClsExtra: i32,
        cbWndExtra: i32,
        hInstance: ?*anyopaque,
        hIcon: ?*anyopaque,
        hCursor: ?*anyopaque,
        hbrBackground: ?*anyopaque,
        lpszMenuName: ?[*:0]const u16,
        lpszClassName: [*:0]const u16,
        hIconSm: ?*anyopaque,
    };
    const POINT = extern struct { x: i32, y: i32 };
    const RECT = extern struct { left: i32, top: i32, right: i32, bottom: i32 };
    const MSG = extern struct {
        hwnd: ?HWND,
        message: u32,
        wParam: usize,
        lParam: isize,
        time: u32,
        pt: POINT,
        lPrivate: u32,
    };

    const CS_VREDRAW: u32 = 0x0001;
    const CS_HREDRAW: u32 = 0x0002;
    const CS_OWNDC: u32 = 0x0020;
    const WS_OVERLAPPEDWINDOW: u32 = 0x00CF0000;
    const WS_EX_ACCEPTFILES: u32 = 0x00000010;
    const CW_USEDEFAULT: i32 = @bitCast(@as(u32, 0x80000000));
    const SW_SHOW: i32 = 5;
    const PM_REMOVE: u32 = 0x0001;
    const GWLP_USERDATA: i32 = -21;
    const IDC_ARROW: usize = 32512;
    const SIZE_MINIMIZED: usize = 1;
    const MAPVK_VK_TO_CHAR: u32 = 2;

    const WM_SIZE: u32 = 0x0005;
    const WM_PAINT: u32 = 0x000F;
    const WM_DPICHANGED: u32 = 0x02E0;
    const WM_CLOSE: u32 = 0x0010;
    const WM_ERASEBKGND: u32 = 0x0014;
    const WM_KEYDOWN: u32 = 0x0100;
    const WM_KEYUP: u32 = 0x0101;
    const WM_SYSKEYDOWN: u32 = 0x0104;
    const WM_SYSKEYUP: u32 = 0x0105;
    const WM_MOUSEMOVE: u32 = 0x0200;
    const WM_LBUTTONDOWN: u32 = 0x0201;
    const WM_LBUTTONUP: u32 = 0x0202;
    const WM_RBUTTONDOWN: u32 = 0x0204;
    const WM_RBUTTONUP: u32 = 0x0205;
    const WM_MBUTTONDOWN: u32 = 0x0207;
    const WM_MBUTTONUP: u32 = 0x0208;
    const WM_MOUSEWHEEL: u32 = 0x020A;
    const WM_XBUTTONDOWN: u32 = 0x020B;
    const WM_XBUTTONUP: u32 = 0x020C;
    const WM_DROPFILES: u32 = 0x0233;

    const MK_LBUTTON: usize = 0x0001;
    const MK_RBUTTON: usize = 0x0002;
    const MK_MBUTTON: usize = 0x0010;
    const MK_XBUTTON1: usize = 0x0020;
    const MK_XBUTTON2: usize = 0x0040;

    const VK_SHIFT: i32 = 0x10;
    const VK_CONTROL: i32 = 0x11;
    const VK_MENU: i32 = 0x12;
    const VK_LWIN: i32 = 0x5B;
    const VK_RWIN: i32 = 0x5C;

    const SWP_NOSIZE: u32 = 0x0001;
    const SWP_NOMOVE: u32 = 0x0002;
    const SWP_NOZORDER: u32 = 0x0004;
    const SWP_NOACTIVATE: u32 = 0x0010;
    const SWP_FRAMECHANGED: u32 = 0x0020;
    const SWP_NOOWNERZORDER: u32 = 0x0200;
    const GWL_STYLE: i32 = -16;
    const MONITOR_DEFAULTTONEAREST: u32 = 2;

    const WINDOWPLACEMENT = extern struct {
        length: u32,
        flags: u32,
        showCmd: u32,
        ptMinPosition: POINT,
        ptMaxPosition: POINT,
        rcNormalPosition: RECT,
    };
    const MONITORINFO = extern struct {
        cbSize: u32,
        rcMonitor: RECT,
        rcWork: RECT,
        dwFlags: u32,
    };

    // Win32 checks `length` / `cbSize` against these sizes (winuser.h).
    comptime {
        if (@sizeOf(WINDOWPLACEMENT) != 44) @compileError("WINDOWPLACEMENT must be 44 bytes");
        if (@sizeOf(MONITORINFO) != 40) @compileError("MONITORINFO must be 40 bytes");
    }

    /// `DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2` (a pseudo handle value).
    const DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2: isize = -4;
    /// DPI that Windows treats as 100% scaling.
    const USER_DEFAULT_SCREEN_DPI: u32 = 96;

    // DPI entry points are missing from older `user32.dll` builds (Windows 10
    // 1607 / 1703 and earlier), so they are resolved at runtime.
    const PFN_SetProcessDpiAwarenessContext = *const fn (value: isize) callconv(.c) i32;
    const PFN_SetProcessDPIAware = *const fn () callconv(.c) i32;
    const PFN_GetDpiForSystem = *const fn () callconv(.c) u32;
    const PFN_GetDpiForWindow = *const fn (hwnd: HWND) callconv(.c) u32;

    extern "kernel32" fn GetModuleHandleW(name: ?[*:0]const u16) callconv(.c) ?*anyopaque;
    extern "user32" fn RegisterClassExW(wc: *const WNDCLASSEXW) callconv(.c) u16;
    extern "user32" fn UnregisterClassW(name: [*:0]const u16, hinst: ?*anyopaque) callconv(.c) i32;
    extern "user32" fn CreateWindowExW(ex_style: u32, class_name: [*:0]const u16, title: [*:0]const u16, style: u32, x: i32, y: i32, w: i32, h: i32, parent: ?HWND, menu: ?*anyopaque, hinst: ?*anyopaque, param: ?*anyopaque) callconv(.c) ?HWND;
    extern "user32" fn DestroyWindow(hwnd: HWND) callconv(.c) i32;
    extern "user32" fn ShowWindow(hwnd: HWND, cmd: i32) callconv(.c) i32;
    extern "user32" fn DefWindowProcW(hwnd: HWND, msg: u32, wparam: usize, lparam: isize) callconv(.c) isize;
    extern "user32" fn PeekMessageW(msg: *MSG, hwnd: ?HWND, min: u32, max: u32, remove: u32) callconv(.c) i32;
    extern "user32" fn TranslateMessage(msg: *const MSG) callconv(.c) i32;
    extern "user32" fn DispatchMessageW(msg: *const MSG) callconv(.c) isize;
    extern "user32" fn SetWindowLongPtrW(hwnd: HWND, index: i32, value: isize) callconv(.c) isize;
    extern "user32" fn GetWindowLongPtrW(hwnd: HWND, index: i32) callconv(.c) isize;
    extern "user32" fn LoadCursorW(hinst: ?*anyopaque, name: usize) callconv(.c) ?*anyopaque;
    /// `MAKEINTRESOURCE(1)`: the icon of `assets/icon/zvr.rc` (`014` FR-015).
    /// Null when the executable has none; Windows then uses its default icon.
    extern "user32" fn LoadIconW(hinst: ?*anyopaque, name: usize) callconv(.c) ?*anyopaque;
    const app_icon_id: usize = 1;
    extern "user32" fn GetClientRect(hwnd: HWND, rect: *RECT) callconv(.c) i32;
    extern "user32" fn AdjustWindowRectEx(rect: *RECT, style: u32, menu: i32, ex_style: u32) callconv(.c) i32;
    extern "user32" fn ScreenToClient(hwnd: HWND, pt: *POINT) callconv(.c) i32;
    extern "user32" fn SetCapture(hwnd: HWND) callconv(.c) ?HWND;
    extern "user32" fn ReleaseCapture() callconv(.c) i32;
    extern "user32" fn ValidateRect(hwnd: HWND, rect: ?*const RECT) callconv(.c) i32;
    extern "user32" fn GetKeyState(vk: i32) callconv(.c) i16;
    extern "user32" fn MapVirtualKeyW(code: u32, map_type: u32) callconv(.c) u32;
    extern "user32" fn SetWindowPos(hwnd: HWND, insert_after: ?HWND, x: i32, y: i32, cx: i32, cy: i32, flags: u32) callconv(.c) i32;
    extern "user32" fn GetWindowPlacement(hwnd: HWND, placement: *WINDOWPLACEMENT) callconv(.c) i32;
    extern "user32" fn SetWindowPlacement(hwnd: HWND, placement: *const WINDOWPLACEMENT) callconv(.c) i32;
    extern "user32" fn MonitorFromWindow(hwnd: HWND, flags: u32) callconv(.c) ?*anyopaque;
    extern "user32" fn GetMonitorInfoW(monitor: *anyopaque, info: *MONITORINFO) callconv(.c) i32;
    extern "shell32" fn DragAcceptFiles(hwnd: HWND, accept: i32) callconv(.c) void;
    extern "shell32" fn DragQueryFileW(hdrop: *anyopaque, index: u32, buf: ?[*]u16, cch: u32) callconv(.c) u32;
    extern "shell32" fn DragFinish(hdrop: *anyopaque) callconv(.c) void;
};

const win32_class_name = [_:0]u16{ 'P', '3', 'W', 'i', 'n', 'd', 'o', 'w' };

const Win32VkSurfaceCreateInfo = extern struct {
    sType: u32 = vk_structure_type_win32_surface_create_info_khr,
    pNext: ?*const anyopaque = null,
    flags: u32 = 0,
    hinstance: ?*anyopaque = null,
    hwnd: ?*anyopaque = null,
};

const Win32Native = struct {
    hinstance: ?*anyopaque,
    hwnd: win32.HWND,
    /// DPI of the monitor showing the window (`GetDpiForWindow`, else the
    /// system DPI), updated by `WM_DPICHANGED`.
    dpi: u32 = win32.USER_DEFAULT_SCREEN_DPI,
    /// Window style and placement saved on entering full screen, restored on
    /// leaving it (`null` while windowed).
    saved_style: ?isize = null,
    saved_placement: win32.WINDOWPLACEMENT = std.mem.zeroes(win32.WINDOWPLACEMENT),

    fn open(w: *PlatformWindow, opts: WindowOptions) Error!void {
        // Must happen before the first window exists; otherwise Windows
        // bitmap-stretches the framebuffer on 125% / 150% displays.
        const user32 = DynLib.open(&.{"user32.dll"});
        defer if (user32) |lib| lib.close();
        win32EnableDpiAwareness(user32);
        const system_dpi = win32SystemDpi(user32);

        const hinst = win32.GetModuleHandleW(null);
        const wc: win32.WNDCLASSEXW = .{
            .cbSize = @sizeOf(win32.WNDCLASSEXW),
            .style = win32.CS_HREDRAW | win32.CS_VREDRAW | win32.CS_OWNDC,
            .lpfnWndProc = &win32WndProc,
            .cbClsExtra = 0,
            .cbWndExtra = 0,
            .hInstance = hinst,
            .hIcon = win32.LoadIconW(hinst, win32.app_icon_id),
            .hCursor = win32.LoadCursorW(null, win32.IDC_ARROW),
            .hbrBackground = null,
            .lpszMenuName = null,
            .lpszClassName = &win32_class_name,
            .hIconSm = win32.LoadIconW(hinst, win32.app_icon_id),
        };
        // A failure here usually means the class already exists (second window);
        // CreateWindowExW reports any real problem.
        _ = win32.RegisterClassExW(&wc);

        const style = win32.WS_OVERLAPPEDWINDOW;
        const ex_style = win32.WS_EX_ACCEPTFILES;
        var rect = win32ScaledWindowRect(opts, system_dpi, style, ex_style);

        const title16 = try utf8ToUtf16AllocZ(w.gpa, opts.title);
        defer w.gpa.free(title16);

        const hwnd = win32.CreateWindowExW(
            ex_style,
            &win32_class_name,
            title16.ptr,
            style,
            win32.CW_USEDEFAULT,
            win32.CW_USEDEFAULT,
            rect.right - rect.left,
            rect.bottom - rect.top,
            null,
            null,
            hinst,
            null,
        ) orelse return error.WindowCreationFailed;

        // Per-monitor awareness: the monitor the window opened on may use a
        // different scale than the system DPI used above.
        const window_dpi = win32WindowDpi(user32, hwnd, system_dpi);
        if (window_dpi != system_dpi) {
            rect = win32ScaledWindowRect(opts, window_dpi, style, ex_style);
            _ = win32.SetWindowPos(
                hwnd,
                null,
                0,
                0,
                rect.right - rect.left,
                rect.bottom - rect.top,
                win32.SWP_NOMOVE | win32.SWP_NOZORDER | win32.SWP_NOACTIVATE,
            );
        }

        w.native = .{ .hinstance = hinst, .hwnd = hwnd, .dpi = window_dpi };
        _ = win32.SetWindowLongPtrW(hwnd, win32.GWLP_USERDATA, @bitCast(@intFromPtr(w)));
        win32.DragAcceptFiles(hwnd, 1);
        _ = win32.ShowWindow(hwnd, win32.SW_SHOW);

        var client: win32.RECT = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
        if (win32.GetClientRect(hwnd, &client) != 0) {
            const cw: u32 = @intCast(@max(client.right - client.left, 1));
            const ch: u32 = @intCast(@max(client.bottom - client.top, 1));
            w.width = cw;
            w.height = ch;
            w.native_width = cw;
            w.native_height = ch;
        }
    }

    fn close(self: *Win32Native) void {
        _ = win32.SetWindowLongPtrW(self.hwnd, win32.GWLP_USERDATA, 0);
        _ = win32.DestroyWindow(self.hwnd);
        _ = win32.UnregisterClassW(&win32_class_name, self.hinstance);
    }

    fn createSurface(self: *Win32Native, instance: VkInstance, gipa: PFN_vkGetInstanceProcAddr) Error!VkSurfaceKHR {
        const ci: Win32VkSurfaceCreateInfo = .{ .hinstance = self.hinstance, .hwnd = self.hwnd };
        return createSurfaceWith(Win32VkSurfaceCreateInfo, instance, gipa, "vkCreateWin32SurfaceKHR", &ci);
    }

    /// Entering saves the style and `WINDOWPLACEMENT`, drops the frame, and
    /// covers the monitor; leaving restores both. `WM_SIZE` reports the size.
    fn setFullscreen(self: *Win32Native, on: bool) bool {
        if (on == (self.saved_style != null)) return true;
        if (on) {
            var placement: win32.WINDOWPLACEMENT = std.mem.zeroes(win32.WINDOWPLACEMENT);
            placement.length = @sizeOf(win32.WINDOWPLACEMENT);
            if (win32.GetWindowPlacement(self.hwnd, &placement) == 0) return false;
            const monitor = win32.MonitorFromWindow(self.hwnd, win32.MONITOR_DEFAULTTONEAREST) orelse return false;
            var info: win32.MONITORINFO = std.mem.zeroes(win32.MONITORINFO);
            info.cbSize = @sizeOf(win32.MONITORINFO);
            if (win32.GetMonitorInfoW(monitor, &info) == 0) return false;
            const style = win32.GetWindowLongPtrW(self.hwnd, win32.GWL_STYLE);
            const frame: isize = win32.WS_OVERLAPPEDWINDOW;
            _ = win32.SetWindowLongPtrW(self.hwnd, win32.GWL_STYLE, style & ~frame);
            const r = info.rcMonitor;
            if (win32.SetWindowPos(self.hwnd, null, r.left, r.top, r.right - r.left, r.bottom - r.top, win32.SWP_NOOWNERZORDER | win32.SWP_FRAMECHANGED) == 0) {
                _ = win32.SetWindowLongPtrW(self.hwnd, win32.GWL_STYLE, style);
                return false;
            }
            self.saved_style = style;
            self.saved_placement = placement;
            return true;
        }
        const style = self.saved_style.?;
        self.saved_style = null;
        _ = win32.SetWindowLongPtrW(self.hwnd, win32.GWL_STYLE, style);
        _ = win32.SetWindowPlacement(self.hwnd, &self.saved_placement);
        _ = win32.SetWindowPos(self.hwnd, null, 0, 0, 0, 0, win32.SWP_NOMOVE | win32.SWP_NOSIZE | win32.SWP_NOZORDER | win32.SWP_NOOWNERZORDER | win32.SWP_FRAMECHANGED);
        return true;
    }

    fn pump(_: *Win32Native, _: *PlatformWindow) void {
        var msg: win32.MSG = undefined;
        while (win32.PeekMessageW(&msg, null, 0, 0, win32.PM_REMOVE) != 0) {
            _ = win32.TranslateMessage(&msg);
            _ = win32.DispatchMessageW(&msg);
        }
    }
};

/// Opts the process into per-monitor (v2) DPI awareness, falling back to
/// system DPI awareness on Windows builds without `SetProcessDpiAwarenessContext`.
/// Failures (e.g. awareness already set by a manifest) are ignored.
fn win32EnableDpiAwareness(user32: ?DynLib) void {
    const lib = user32 orelse return;
    if (lib.lookup(win32.PFN_SetProcessDpiAwarenessContext, "SetProcessDpiAwarenessContext")) |set_context| {
        if (set_context(win32.DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2) != 0) return;
    }
    if (lib.lookup(win32.PFN_SetProcessDPIAware, "SetProcessDPIAware")) |set_aware| {
        _ = set_aware();
    }
}

/// System DPI, or 96 (100%) when it cannot be queried.
fn win32SystemDpi(user32: ?DynLib) u32 {
    const lib = user32 orelse return win32.USER_DEFAULT_SCREEN_DPI;
    const get_dpi = lib.lookup(win32.PFN_GetDpiForSystem, "GetDpiForSystem") orelse return win32.USER_DEFAULT_SCREEN_DPI;
    const dpi = get_dpi();
    return if (dpi == 0) win32.USER_DEFAULT_SCREEN_DPI else dpi;
}

/// DPI of the monitor showing `hwnd`, or `fallback` when it cannot be queried.
fn win32WindowDpi(user32: ?DynLib, hwnd: win32.HWND, fallback: u32) u32 {
    const lib = user32 orelse return fallback;
    const get_dpi = lib.lookup(win32.PFN_GetDpiForWindow, "GetDpiForWindow") orelse return fallback;
    const dpi = get_dpi(hwnd);
    return if (dpi == 0) fallback else dpi;
}

/// New DPI carried by `WM_DPICHANGED`: the low 16 bits of `wParam` (the X
/// DPI; Windows sends the same value in both halves).
pub fn win32DpiFromWParam(wparam: usize) u32 {
    return @as(u16, @truncate(wparam));
}

/// Scales a logical (96 DPI) size to physical pixels at `dpi`.
fn win32ScaleForDpi(logical: u32, dpi: u32) i32 {
    const scaled = (@as(u64, logical) * dpi + win32.USER_DEFAULT_SCREEN_DPI / 2) / win32.USER_DEFAULT_SCREEN_DPI;
    return @intCast(@min(scaled, std.math.maxInt(i32)));
}

/// Outer window rectangle whose client area is the logical `opts` size at `dpi`.
fn win32ScaledWindowRect(opts: WindowOptions, dpi: u32, style: u32, ex_style: u32) win32.RECT {
    var rect: win32.RECT = .{
        .left = 0,
        .top = 0,
        .right = win32ScaleForDpi(opts.width, dpi),
        .bottom = win32ScaleForDpi(opts.height, dpi),
    };
    _ = win32.AdjustWindowRectEx(&rect, style, 0, ex_style);
    return rect;
}

fn win32LoWordSigned(v: isize) i16 {
    return @bitCast(@as(u16, @truncate(@as(usize, @bitCast(v)))));
}

fn win32HiWordSigned(v: isize) i16 {
    return @bitCast(@as(u16, @truncate(@as(usize, @bitCast(v)) >> 16)));
}

fn win32KeyDown(vk: i32) bool {
    return win32.GetKeyState(vk) < 0;
}

fn win32Mods() Modifiers {
    return .{
        .shift = win32KeyDown(win32.VK_SHIFT),
        .ctrl = win32KeyDown(win32.VK_CONTROL),
        .alt = win32KeyDown(win32.VK_MENU),
        .super = win32KeyDown(win32.VK_LWIN) or win32KeyDown(win32.VK_RWIN),
    };
}

fn win32WndProc(hwnd: win32.HWND, msg: u32, wparam: usize, lparam: isize) callconv(.c) isize {
    const user_data = win32.GetWindowLongPtrW(hwnd, win32.GWLP_USERDATA);
    if (user_data == 0) return win32.DefWindowProcW(hwnd, msg, wparam, lparam);
    const w: *PlatformWindow = @ptrFromInt(@as(usize, @bitCast(user_data)));

    switch (msg) {
        win32.WM_CLOSE => {
            w.emitClose();
            return 0;
        },
        win32.WM_SIZE => {
            if (wparam != win32.SIZE_MINIMIZED) {
                const lp: usize = @bitCast(lparam);
                w.emitResize(@as(u16, @truncate(lp)), @as(u16, @truncate(lp >> 16)));
            }
            return 0;
        },
        win32.WM_PAINT => {
            _ = win32.ValidateRect(hwnd, null);
            w.redraw_requested = true;
            return 0;
        },
        win32.WM_DPICHANGED => {
            // Moved to a monitor with another scale (FR-010): keep the new DPI
            // and take the window rect Windows suggests (`lParam`). The size
            // change itself arrives as `WM_SIZE` -> `resize`.
            w.native.dpi = win32DpiFromWParam(wparam);
            if (lparam != 0) {
                const suggested: *const win32.RECT = @ptrFromInt(@as(usize, @bitCast(lparam)));
                _ = win32.SetWindowPos(
                    hwnd,
                    null,
                    suggested.left,
                    suggested.top,
                    suggested.right - suggested.left,
                    suggested.bottom - suggested.top,
                    win32.SWP_NOZORDER | win32.SWP_NOACTIVATE,
                );
            }
            w.redraw_requested = true;
            return 0;
        },
        win32.WM_ERASEBKGND => return 1,
        win32.WM_MOUSEMOVE => {
            w.emitPointerMove(@floatFromInt(win32LoWordSigned(lparam)), @floatFromInt(win32HiWordSigned(lparam)), win32Mods());
            return 0;
        },
        win32.WM_LBUTTONDOWN, win32.WM_RBUTTONDOWN, win32.WM_MBUTTONDOWN, win32.WM_XBUTTONDOWN => {
            _ = win32.SetCapture(hwnd);
            const button: PointerButton = switch (msg) {
                win32.WM_LBUTTONDOWN => .left,
                win32.WM_RBUTTONDOWN => .right,
                win32.WM_MBUTTONDOWN => .middle,
                else => .other,
            };
            w.emitButton(true, @floatFromInt(win32LoWordSigned(lparam)), @floatFromInt(win32HiWordSigned(lparam)), button, win32Mods());
            return if (msg == win32.WM_XBUTTONDOWN) 1 else 0;
        },
        win32.WM_LBUTTONUP, win32.WM_RBUTTONUP, win32.WM_MBUTTONUP, win32.WM_XBUTTONUP => {
            const any_held = win32.MK_LBUTTON | win32.MK_RBUTTON | win32.MK_MBUTTON | win32.MK_XBUTTON1 | win32.MK_XBUTTON2;
            if ((wparam & any_held) == 0) _ = win32.ReleaseCapture();
            const button: PointerButton = switch (msg) {
                win32.WM_LBUTTONUP => .left,
                win32.WM_RBUTTONUP => .right,
                win32.WM_MBUTTONUP => .middle,
                else => .other,
            };
            w.emitButton(false, @floatFromInt(win32LoWordSigned(lparam)), @floatFromInt(win32HiWordSigned(lparam)), button, win32Mods());
            return if (msg == win32.WM_XBUTTONUP) 1 else 0;
        },
        win32.WM_MOUSEWHEEL => {
            // lParam is in screen coordinates for wheel messages.
            var pt: win32.POINT = .{ .x = win32LoWordSigned(lparam), .y = win32HiWordSigned(lparam) };
            _ = win32.ScreenToClient(hwnd, &pt);
            const notches: f32 = @as(f32, @floatFromInt(win32HiWordSigned(@bitCast(wparam)))) / 120.0;
            w.emitWheel(@floatFromInt(pt.x), @floatFromInt(pt.y), notches, win32Mods());
            return 0;
        },
        win32.WM_KEYDOWN, win32.WM_KEYUP, win32.WM_SYSKEYDOWN, win32.WM_SYSKEYUP => {
            const vk: u32 = @truncate(wparam);
            const mods = win32Mods();
            const cp = win32VkToCodepoint(vk, mods.shift);
            const down = msg == win32.WM_KEYDOWN or msg == win32.WM_SYSKEYDOWN;
            w.emitKey(down, .{ .key = keyFromWin32Vk(vk, cp), .codepoint = cp, .native_code = vk }, mods);
            // Let the system handle Alt+F4 and other system keys.
            if (msg == win32.WM_SYSKEYDOWN or msg == win32.WM_SYSKEYUP) {
                return win32.DefWindowProcW(hwnd, msg, wparam, lparam);
            }
            return 0;
        },
        win32.WM_DROPFILES => {
            if (wparam == 0) return 0;
            const hdrop: *anyopaque = @ptrFromInt(wparam);
            const count = win32.DragQueryFileW(hdrop, 0xFFFFFFFF, null, 0);
            var dropped: std.ArrayList([]u8) = .empty;
            var i: u32 = 0;
            while (i < count) : (i += 1) {
                const len = win32.DragQueryFileW(hdrop, i, null, 0);
                if (len == 0) continue;
                const buf = w.gpa.alloc(u16, len + 1) catch continue;
                defer w.gpa.free(buf);
                const got = win32.DragQueryFileW(hdrop, i, buf.ptr, len + 1);
                const utf8 = utf16ToUtf8Alloc(w.gpa, buf[0..@min(got, len)]) catch continue;
                w.collectDropOwned(&dropped, utf8);
            }
            w.emitDropList(&dropped);
            win32.DragFinish(hdrop);
            return 0;
        },
        else => return win32.DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}

fn win32VkToCodepoint(vk: u32, shift: bool) u21 {
    const ch = win32.MapVirtualKeyW(vk, win32.MAPVK_VK_TO_CHAR) & 0x7FFFFFFF;
    if (ch < 0x20 or ch == 0x7F or ch > 0x10FFFF) return 0;
    if (ch >= 'A' and ch <= 'Z' and !shift) return @intCast(ch + ('a' - 'A'));
    return @intCast(ch);
}

fn keyFromWin32Vk(vk: u32, codepoint: u21) Key {
    return switch (vk) {
        0x1B => .escape,
        0x0D => .enter,
        0x09 => .tab,
        0x08 => .backspace,
        0x2E => .delete,
        0x20 => .space,
        0x25 => .left,
        0x26 => .up,
        0x27 => .right,
        0x28 => .down,
        0x24 => .home,
        0x23 => .end,
        0x21 => .page_up,
        0x22 => .page_down,
        0x70 => .f1,
        0x71 => .f2,
        0x72 => .f3,
        0x73 => .f4,
        0x74 => .f5,
        0x75 => .f6,
        0x76 => .f7,
        0x77 => .f8,
        0x78 => .f9,
        0x79 => .f10,
        0x7A => .f11,
        0x7B => .f12,
        else => if (codepoint != 0) .character else .unknown,
    };
}

// ---------------------------------------------------------------------------
// macOS: Cocoa + CAMetalLayer backend (minimal Objective-C runtime usage)
// ---------------------------------------------------------------------------

const objc = struct {
    const id = ?*anyopaque;
    const SEL = ?*anyopaque;
    const Class = ?*anyopaque;
    const NSUInteger = u64;
    const NSInteger = i64;
    const BOOL = u8;

    const NSPoint = extern struct { x: f64, y: f64 };
    const NSSize = extern struct { width: f64, height: f64 };
    const NSRect = extern struct { origin: NSPoint, size: NSSize };

    const Fns = struct {
        get_class: *const fn (name: [*:0]const u8) callconv(.c) Class,
        register_name: *const fn (name: [*:0]const u8) callconv(.c) SEL,
        /// `objc_msgSend`; cast to the exact signature at each call site.
        msg_send: *const anyopaque,
        /// `objc_msgSend_stret` (x86_64 only) for methods returning large structs.
        msg_send_stret: ?*const anyopaque,
        allocate_class_pair: *const fn (superclass: Class, name: [*:0]const u8, extra: usize) callconv(.c) Class,
        register_class_pair: *const fn (cls: Class) callconv(.c) void,
        add_method: *const fn (cls: Class, name: SEL, imp: *const anyopaque, types: [*:0]const u8) callconv(.c) BOOL,
        pool_push: *const fn () callconv(.c) ?*anyopaque,
        pool_pop: *const fn (pool: ?*anyopaque) callconv(.c) void,
    };
};

// NSEventType values.
const ns_event_left_mouse_down: u64 = 1;
const ns_event_left_mouse_up: u64 = 2;
const ns_event_right_mouse_down: u64 = 3;
const ns_event_right_mouse_up: u64 = 4;
const ns_event_mouse_moved: u64 = 5;
const ns_event_left_mouse_dragged: u64 = 6;
const ns_event_right_mouse_dragged: u64 = 7;
const ns_event_key_down: u64 = 10;
const ns_event_key_up: u64 = 11;
const ns_event_scroll_wheel: u64 = 22;
const ns_event_other_mouse_down: u64 = 25;
const ns_event_other_mouse_up: u64 = 26;
const ns_event_other_mouse_dragged: u64 = 27;

/// `NSWindowStyleMaskFullScreen`.
const ns_window_style_mask_full_screen: u64 = 1 << 14;
/// `NSWindowCollectionBehaviorFullScreenPrimary`.
const ns_window_collection_behavior_full_screen_primary: u64 = 1 << 7;

const MetalVkSurfaceCreateInfo = extern struct {
    sType: u32 = vk_structure_type_metal_surface_create_info_ext,
    pNext: ?*const anyopaque = null,
    flags: u32 = 0,
    pLayer: ?*const anyopaque = null,
};

/// The Objective-C callbacks (drag & drop, window close) have no user-data
/// slot in this minimal binding, so the single active Cocoa window is global.
var cocoa_active_window: ?*PlatformWindow = null;

const CocoaNative = struct {
    libobjc: DynLib,
    foundation: DynLib,
    appkit: DynLib,
    quartzcore: DynLib,
    fns: objc.Fns,
    app: objc.id,
    window: objc.id,
    view: objc.id,
    delegate: objc.id,
    layer: objc.id,
    run_loop_mode: objc.id,
    filenames_type: objc.id,
    scale: f64,
    content_h_points: f64,

    fn sel(self: *const CocoaNative, name: [*:0]const u8) objc.SEL {
        return self.fns.register_name(name);
    }

    fn cls(self: *const CocoaNative, name: [*:0]const u8) Error!objc.Class {
        return self.fns.get_class(name) orelse error.SymbolNotFound;
    }

    fn send0(self: *const CocoaNative, comptime R: type, obj: objc.id, name: [*:0]const u8) R {
        const F = *const fn (objc.id, objc.SEL) callconv(.c) R;
        const f: F = @ptrCast(@alignCast(self.fns.msg_send));
        return f(obj, self.sel(name));
    }

    fn send1(self: *const CocoaNative, comptime R: type, comptime A: type, obj: objc.id, name: [*:0]const u8, a: A) R {
        const F = *const fn (objc.id, objc.SEL, A) callconv(.c) R;
        const f: F = @ptrCast(@alignCast(self.fns.msg_send));
        return f(obj, self.sel(name), a);
    }

    fn send4(
        self: *const CocoaNative,
        comptime R: type,
        comptime A: type,
        comptime B: type,
        comptime C: type,
        comptime D: type,
        obj: objc.id,
        name: [*:0]const u8,
        a: A,
        b: B,
        c: C,
        d: D,
    ) R {
        const F = *const fn (objc.id, objc.SEL, A, B, C, D) callconv(.c) R;
        const f: F = @ptrCast(@alignCast(self.fns.msg_send));
        return f(obj, self.sel(name), a, b, c, d);
    }

    /// Calls a method returning `NSRect` (needs `objc_msgSend_stret` on x86_64).
    fn sendRect(self: *const CocoaNative, obj: objc.id, name: [*:0]const u8) objc.NSRect {
        const F = *const fn (objc.id, objc.SEL) callconv(.c) objc.NSRect;
        const raw = if (builtin.cpu.arch == .x86_64) (self.fns.msg_send_stret orelse self.fns.msg_send) else self.fns.msg_send;
        const f: F = @ptrCast(@alignCast(raw));
        return f(obj, self.sel(name));
    }

    /// Sets the Dock icon to the application icon (`014` FR-015): an `NSImage`
    /// made from the `.ico` bytes. Nothing happens when AppKit cannot read them.
    fn setAppIcon(self: *const CocoaNative, app: objc.id) void {
        const bytes = icon_ico.app_ico;
        const ns_data_cls = self.cls("NSData") catch return;
        const ns_image_cls = self.cls("NSImage") catch return;
        const F = *const fn (objc.id, objc.SEL, [*]const u8, objc.NSUInteger) callconv(.c) objc.id;
        const with_bytes: F = @ptrCast(@alignCast(self.fns.msg_send));
        const data = with_bytes(ns_data_cls, self.sel("dataWithBytes:length:"), bytes.ptr, bytes.len);
        if (data == null) return;
        const alloc = self.send0(objc.id, ns_image_cls, "alloc");
        if (alloc == null) return;
        const image = self.send1(objc.id, objc.id, alloc, "initWithData:", data);
        if (image == null) return;
        self.send1(void, objc.id, app, "setApplicationIconImage:", image);
        self.send0(void, image, "release");
    }

    fn nsString(self: *const CocoaNative, s: [*:0]const u8) Error!objc.id {
        return self.send1(objc.id, [*:0]const u8, try self.cls("NSString"), "stringWithUTF8String:", s);
    }

    fn open(w: *PlatformWindow, opts: WindowOptions) Error!void {
        const libobjc = DynLib.open(&.{"/usr/lib/libobjc.A.dylib"}) orelse return error.LibraryNotFound;
        errdefer libobjc.close();
        const foundation = DynLib.open(&.{"/System/Library/Frameworks/Foundation.framework/Foundation"}) orelse return error.LibraryNotFound;
        errdefer foundation.close();
        const appkit = DynLib.open(&.{"/System/Library/Frameworks/AppKit.framework/AppKit"}) orelse return error.LibraryNotFound;
        errdefer appkit.close();
        const quartzcore = DynLib.open(&.{"/System/Library/Frameworks/QuartzCore.framework/QuartzCore"}) orelse return error.LibraryNotFound;
        errdefer quartzcore.close();

        var fns: objc.Fns = undefined;
        try bindSym(libobjc, &fns.get_class, "objc_getClass");
        try bindSym(libobjc, &fns.register_name, "sel_registerName");
        try bindSym(libobjc, &fns.msg_send, "objc_msgSend");
        fns.msg_send_stret = if (builtin.cpu.arch == .x86_64) libobjc.lookup(*const anyopaque, "objc_msgSend_stret") else null;
        try bindSym(libobjc, &fns.allocate_class_pair, "objc_allocateClassPair");
        try bindSym(libobjc, &fns.register_class_pair, "objc_registerClassPair");
        try bindSym(libobjc, &fns.add_method, "class_addMethod");
        try bindSym(libobjc, &fns.pool_push, "objc_autoreleasePoolPush");
        try bindSym(libobjc, &fns.pool_pop, "objc_autoreleasePoolPop");
        if (builtin.cpu.arch == .x86_64 and fns.msg_send_stret == null) return error.SymbolNotFound;

        // NSString constants are exported as `NSString * const` variables.
        const run_loop_mode_ptr = foundation.lookup(*const objc.id, "NSDefaultRunLoopMode") orelse return error.SymbolNotFound;
        const filenames_type_ptr = appkit.lookup(*const objc.id, "NSFilenamesPboardType") orelse return error.SymbolNotFound;

        w.native = .{
            .libobjc = libobjc,
            .foundation = foundation,
            .appkit = appkit,
            .quartzcore = quartzcore,
            .fns = fns,
            .app = null,
            .window = null,
            .view = null,
            .delegate = null,
            .layer = null,
            .run_loop_mode = run_loop_mode_ptr.*,
            .filenames_type = filenames_type_ptr.*,
            .scale = 1.0,
            .content_h_points = @floatFromInt(opts.height),
        };
        const self = &w.native;

        const pool = fns.pool_push();
        defer fns.pool_pop(pool);

        const app = self.send0(objc.id, try self.cls("NSApplication"), "sharedApplication");
        if (app == null) return error.DisplayUnavailable;
        self.app = app;
        self.send1(void, objc.NSInteger, app, "setActivationPolicy:", 0); // Regular
        self.send0(void, app, "finishLaunching");
        self.setAppIcon(app);

        const view_cls = try self.defineClass("NSView", "ZvrMetalView", &.{
            .{ .name = "draggingEntered:", .imp = @ptrCast(&cocoaDraggingEntered), .types = "Q@:@" },
            .{ .name = "performDragOperation:", .imp = @ptrCast(&cocoaPerformDragOperation), .types = "c@:@" },
            .{ .name = "acceptsFirstResponder", .imp = @ptrCast(&cocoaYes), .types = "c@:" },
        });
        const delegate_cls = try self.defineClass("NSObject", "ZvrWindowDelegate", &.{
            .{ .name = "windowShouldClose:", .imp = @ptrCast(&cocoaWindowShouldClose), .types = "c@:@" },
        });

        const rect: objc.NSRect = .{
            .origin = .{ .x = 0, .y = 0 },
            .size = .{ .width = @floatFromInt(opts.width), .height = @floatFromInt(opts.height) },
        };
        const style_mask: objc.NSUInteger = 1 | 2 | 4 | 8; // titled | closable | miniaturizable | resizable
        const backing_buffered: objc.NSUInteger = 2;
        const window_alloc = self.send0(objc.id, try self.cls("NSWindow"), "alloc");
        const window = self.send4(objc.id, objc.NSRect, objc.NSUInteger, objc.NSUInteger, objc.BOOL, window_alloc, "initWithContentRect:styleMask:backing:defer:", rect, style_mask, backing_buffered, 0);
        if (window == null) return error.WindowCreationFailed;
        self.window = window;
        self.send1(void, objc.BOOL, window, "setReleasedWhenClosed:", 0);
        self.send1(void, objc.BOOL, window, "setAcceptsMouseMovedEvents:", 1);
        self.send1(void, objc.id, window, "setTitle:", try self.nsString(opts.title.ptr));

        const delegate = self.send0(objc.id, self.send0(objc.id, delegate_cls, "alloc"), "init");
        self.delegate = delegate;
        self.send1(void, objc.id, window, "setDelegate:", delegate);

        const view = self.send1(objc.id, objc.NSRect, self.send0(objc.id, view_cls, "alloc"), "initWithFrame:", rect);
        if (view == null) return error.WindowCreationFailed;
        self.view = view;

        const layer = self.send0(objc.id, try self.cls("CAMetalLayer"), "layer");
        if (layer == null) return error.WindowCreationFailed;
        self.layer = self.send0(objc.id, layer, "retain");
        // Layer-hosting view: assign the layer before enabling wantsLayer.
        self.send1(void, objc.id, view, "setLayer:", layer);
        self.send1(void, objc.BOOL, view, "setWantsLayer:", 1);
        self.scale = self.send0(f64, window, "backingScaleFactor");
        self.send1(void, f64, layer, "setContentsScale:", self.scale);

        const drag_types = self.send1(objc.id, objc.id, try self.cls("NSArray"), "arrayWithObject:", self.filenames_type);
        self.send1(void, objc.id, view, "registerForDraggedTypes:", drag_types);

        self.send1(void, objc.id, window, "setContentView:", view);
        self.send0(void, window, "center");
        self.send1(void, objc.id, window, "makeKeyAndOrderFront:", null);
        self.send1(void, objc.BOOL, app, "activateIgnoringOtherApps:", 1);

        const px_w = rect.size.width * self.scale;
        const px_h = rect.size.height * self.scale;
        w.width = @intFromFloat(@max(px_w, 1.0));
        w.height = @intFromFloat(@max(px_h, 1.0));
        w.native_width = w.width;
        w.native_height = w.height;
        cocoa_active_window = w;
    }

    const MethodDef = struct { name: [*:0]const u8, imp: *const anyopaque, types: [*:0]const u8 };

    fn defineClass(self: *const CocoaNative, superclass_name: [*:0]const u8, name: [*:0]const u8, methods: []const MethodDef) Error!objc.Class {
        if (self.fns.get_class(name)) |existing| return existing;
        const new_cls = self.fns.allocate_class_pair(try self.cls(superclass_name), name, 0) orelse
            return error.WindowCreationFailed;
        for (methods) |m| {
            _ = self.fns.add_method(new_cls, self.sel(m.name), m.imp, m.types);
        }
        self.fns.register_class_pair(new_cls);
        return new_cls;
    }

    fn close(self: *CocoaNative) void {
        const pool = self.fns.pool_push();
        if (self.window != null) {
            self.send1(void, objc.id, self.window, "setDelegate:", null);
            self.send0(void, self.window, "close");
            self.send0(void, self.window, "release");
        }
        if (self.view != null) self.send0(void, self.view, "release");
        if (self.delegate != null) self.send0(void, self.delegate, "release");
        if (self.layer != null) self.send0(void, self.layer, "release");
        self.fns.pool_pop(pool);
        cocoa_active_window = null;
        // Framework images cannot be meaningfully unloaded; drop the handles only.
        self.quartzcore.close();
        self.appkit.close();
        self.foundation.close();
        self.libobjc.close();
    }

    fn createSurface(self: *CocoaNative, instance: VkInstance, gipa: PFN_vkGetInstanceProcAddr) Error!VkSurfaceKHR {
        const ci: MetalVkSurfaceCreateInfo = .{ .pLayer = self.layer };
        return createSurfaceWith(MetalVkSurfaceCreateInfo, instance, gipa, "vkCreateMetalSurfaceEXT", &ci);
    }

    /// `toggleFullScreen:` when the window is not already in the requested
    /// state. AppKit animates the change and restores the frame on leaving;
    /// the size arrives through `refreshGeometry`.
    fn setFullscreen(self: *CocoaNative, on: bool) bool {
        if (self.window == null) return false;
        const mask = self.send0(objc.NSUInteger, self.window, "styleMask");
        if (((mask & ns_window_style_mask_full_screen) != 0) == on) return true;
        const behavior = self.send0(objc.NSUInteger, self.window, "collectionBehavior");
        self.send1(void, objc.NSUInteger, self.window, "setCollectionBehavior:", behavior | ns_window_collection_behavior_full_screen_primary);
        self.send1(void, objc.id, self.window, "toggleFullScreen:", null);
        return true;
    }

    fn pump(self: *CocoaNative, w: *PlatformWindow) void {
        const pool = self.fns.pool_push();
        defer self.fns.pool_pop(pool);

        self.refreshGeometry(w);
        const ns_date = self.fns.get_class("NSDate") orelse return;
        const distant_past = self.send0(objc.id, ns_date, "distantPast");
        while (true) {
            const ev = self.send4(objc.id, objc.NSUInteger, objc.id, objc.id, objc.BOOL, self.app, "nextEventMatchingMask:untilDate:inMode:dequeue:", std.math.maxInt(objc.NSUInteger), distant_past, self.run_loop_mode, 1);
            if (ev == null) break;
            if (self.translate(w, ev)) self.send1(void, objc.id, self.app, "sendEvent:", ev);
        }
        self.send0(void, self.app, "updateWindows");
        self.refreshGeometry(w);
    }

    fn refreshGeometry(self: *CocoaNative, w: *PlatformWindow) void {
        const scale = self.send0(f64, self.window, "backingScaleFactor");
        if (scale > 0 and scale != self.scale) {
            self.scale = scale;
            self.send1(void, f64, self.layer, "setContentsScale:", scale);
            // `contentScale()` changed: the host redraws at the new UI scale.
            w.redraw_requested = true;
        }
        const frame = self.sendRect(self.view, "frame");
        self.content_h_points = frame.size.height;
        w.emitResize(@intFromFloat(@max(frame.size.width * self.scale, 1.0)), @intFromFloat(@max(frame.size.height * self.scale, 1.0)));
    }

    /// Converts an NSEvent into `InputEvent`s. Returns whether the event should
    /// still be forwarded to `[NSApp sendEvent:]` (key events are not, to avoid
    /// the system beep for unhandled keys).
    fn translate(self: *CocoaNative, w: *PlatformWindow, ev: objc.id) bool {
        const ev_type = self.send0(objc.NSUInteger, ev, "type");
        const flags = self.send0(objc.NSUInteger, ev, "modifierFlags");
        const mods: Modifiers = .{
            .shift = (flags & (1 << 17)) != 0,
            .ctrl = (flags & (1 << 18)) != 0,
            .alt = (flags & (1 << 19)) != 0,
            .super = (flags & (1 << 20)) != 0,
        };
        switch (ev_type) {
            ns_event_key_down, ns_event_key_up => {
                const key_code = self.send0(u16, ev, "keyCode");
                var cp: u21 = 0;
                const chars = self.send0(objc.id, ev, "charactersIgnoringModifiers");
                if (chars != null) {
                    if (self.send0(?[*:0]const u8, chars, "UTF8String")) |s| {
                        const slice = std.mem.sliceTo(s, 0);
                        if (slice.len > 0) cp = decodeUtf8At(slice, 0).cp;
                    }
                }
                if (cp < 0x20 or cp == 0x7f or (cp >= 0xF700 and cp <= 0xF8FF)) cp = 0; // control / function-key private use
                w.emitKey(ev_type == ns_event_key_down, .{ .key = keyFromMacKeyCode(key_code, cp), .codepoint = cp, .native_code = key_code }, mods);
                return false;
            },
            else => {},
        }

        const loc = self.send0(objc.NSPoint, ev, "locationInWindow");
        const in_content = loc.y >= 0 and loc.y <= self.content_h_points;
        const x: f32 = @floatCast(loc.x * self.scale);
        const y: f32 = @floatCast((self.content_h_points - loc.y) * self.scale);
        switch (ev_type) {
            ns_event_mouse_moved, ns_event_left_mouse_dragged, ns_event_right_mouse_dragged, ns_event_other_mouse_dragged => {
                w.emitPointerMove(x, y, mods);
            },
            ns_event_left_mouse_down, ns_event_right_mouse_down, ns_event_other_mouse_down => {
                if (in_content) w.emitButton(true, x, y, self.macButton(ev_type, ev), mods);
            },
            ns_event_left_mouse_up, ns_event_right_mouse_up, ns_event_other_mouse_up => {
                w.emitButton(false, x, y, self.macButton(ev_type, ev), mods);
            },
            ns_event_scroll_wheel => {
                const dy = self.send0(f64, ev, "deltaY");
                if (dy != 0 and in_content) w.emitWheel(x, y, @floatCast(dy), mods);
            },
            else => {},
        }
        return true;
    }

    fn macButton(self: *const CocoaNative, ev_type: u64, ev: objc.id) PointerButton {
        return switch (ev_type) {
            ns_event_left_mouse_down, ns_event_left_mouse_up => .left,
            ns_event_right_mouse_down, ns_event_right_mouse_up => .right,
            else => if (self.send0(objc.NSInteger, ev, "buttonNumber") == 2) .middle else .other,
        };
    }
};

fn cocoaYes(_: objc.id, _: objc.SEL) callconv(.c) objc.BOOL {
    return 1;
}

fn cocoaDraggingEntered(_: objc.id, _: objc.SEL, _: objc.id) callconv(.c) objc.NSUInteger {
    return 1; // NSDragOperationCopy
}

fn cocoaPerformDragOperation(_: objc.id, _: objc.SEL, sender: objc.id) callconv(.c) objc.BOOL {
    const w = cocoa_active_window orelse return 0;
    const n = &w.native;
    const pasteboard = n.send0(objc.id, sender, "draggingPasteboard");
    if (pasteboard == null) return 0;
    const list = n.send1(objc.id, objc.id, pasteboard, "propertyListForType:", n.filenames_type);
    if (list == null) return 0;
    const count = n.send0(objc.NSUInteger, list, "count");
    var accepted: objc.BOOL = 0;
    var dropped: std.ArrayList([]u8) = .empty;
    var i: objc.NSUInteger = 0;
    while (i < count) : (i += 1) {
        const item = n.send1(objc.id, objc.NSUInteger, list, "objectAtIndex:", i);
        if (item == null) continue;
        if (n.send0(?[*:0]const u8, item, "UTF8String")) |s| {
            w.collectDropCopy(&dropped, std.mem.sliceTo(s, 0));
            accepted = 1;
        }
    }
    w.emitDropList(&dropped);
    return accepted;
}

fn cocoaWindowShouldClose(_: objc.id, _: objc.SEL, _: objc.id) callconv(.c) objc.BOOL {
    if (cocoa_active_window) |w| w.emitClose();
    return 0; // the application decides when to destroy the window
}

fn keyFromMacKeyCode(code: u16, codepoint: u21) Key {
    return switch (code) {
        53 => .escape,
        36, 76 => .enter,
        48 => .tab,
        51 => .backspace,
        117 => .delete,
        49 => .space,
        123 => .left,
        124 => .right,
        125 => .down,
        126 => .up,
        115 => .home,
        119 => .end,
        116 => .page_up,
        121 => .page_down,
        122 => .f1,
        120 => .f2,
        99 => .f3,
        118 => .f4,
        96 => .f5,
        97 => .f6,
        98 => .f7,
        100 => .f8,
        101 => .f9,
        109 => .f10,
        103 => .f11,
        111 => .f12,
        else => if (codepoint != 0) .character else .unknown,
    };
}

// ---------------------------------------------------------------------------
// OS-neutral text helpers
// ---------------------------------------------------------------------------

const Utf8Decoded = struct { cp: u21, len: usize };

/// Decodes one UTF-8 scalar at `s[i]`; malformed input yields U+FFFD with length 1.
fn decodeUtf8At(s: []const u8, i: usize) Utf8Decoded {
    const b0 = s[i];
    if (b0 < 0x80) return .{ .cp = b0, .len = 1 };
    const n: usize = if ((b0 & 0xE0) == 0xC0) 2 else if ((b0 & 0xF0) == 0xE0) 3 else if ((b0 & 0xF8) == 0xF0) 4 else 0;
    if (n == 0 or i + n > s.len) return .{ .cp = 0xFFFD, .len = 1 };
    var cp: u21 = switch (n) {
        2 => b0 & 0x1F,
        3 => b0 & 0x0F,
        else => b0 & 0x07,
    };
    var k: usize = 1;
    while (k < n) : (k += 1) {
        const b = s[i + k];
        if ((b & 0xC0) != 0x80) return .{ .cp = 0xFFFD, .len = 1 };
        cp = (cp << 6) | (b & 0x3F);
    }
    return .{ .cp = cp, .len = n };
}

fn appendUtf8(gpa: Allocator, out: *std.ArrayList(u8), cp: u21) Allocator.Error!void {
    if (cp < 0x80) {
        try out.append(gpa, @intCast(cp));
    } else if (cp < 0x800) {
        try out.append(gpa, @intCast(0xC0 | (cp >> 6)));
        try out.append(gpa, @intCast(0x80 | (cp & 0x3F)));
    } else if (cp < 0x10000) {
        try out.append(gpa, @intCast(0xE0 | (cp >> 12)));
        try out.append(gpa, @intCast(0x80 | ((cp >> 6) & 0x3F)));
        try out.append(gpa, @intCast(0x80 | (cp & 0x3F)));
    } else {
        try out.append(gpa, @intCast(0xF0 | (cp >> 18)));
        try out.append(gpa, @intCast(0x80 | ((cp >> 12) & 0x3F)));
        try out.append(gpa, @intCast(0x80 | ((cp >> 6) & 0x3F)));
        try out.append(gpa, @intCast(0x80 | (cp & 0x3F)));
    }
}

/// UTF-8 -> NUL-terminated UTF-16LE. Free with `gpa.free` (the sentinel is accounted for).
fn utf8ToUtf16AllocZ(gpa: Allocator, s: []const u8) Allocator.Error![:0]u16 {
    var out: std.ArrayList(u16) = .empty;
    errdefer out.deinit(gpa);
    var i: usize = 0;
    while (i < s.len) {
        const d = decodeUtf8At(s, i);
        i += d.len;
        if (d.cp >= 0x10000) {
            const v: u21 = d.cp - 0x10000;
            try out.append(gpa, @intCast(0xD800 + (v >> 10)));
            try out.append(gpa, @intCast(0xDC00 + (v & 0x3FF)));
        } else {
            try out.append(gpa, @intCast(d.cp));
        }
    }
    try out.append(gpa, 0);
    const owned = try out.toOwnedSlice(gpa);
    return owned[0 .. owned.len - 1 :0];
}

fn utf16ToUtf8Alloc(gpa: Allocator, s: []const u16) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        const u = s[i];
        var cp: u21 = u;
        if (u >= 0xD800 and u <= 0xDBFF and i + 1 < s.len and s[i + 1] >= 0xDC00 and s[i + 1] <= 0xDFFF) {
            cp = 0x10000 + ((@as(u21, u) - 0xD800) << 10) + (@as(u21, s[i + 1]) - 0xDC00);
            i += 1;
        } else if (u >= 0xD800 and u <= 0xDFFF) {
            cp = 0xFFFD;
        }
        try appendUtf8(gpa, &out, cp);
    }
    return out.toOwnedSlice(gpa);
}

/// Decodes one line of an Xdnd `text/uri-list` (or plain `STRING`) payload into
/// a local path: strips `file://` / `file://localhost` and percent-decodes `%XX`.
/// Returns `null` for comments, blank lines, and non-file URIs.
fn decodeFileUriLineAlloc(gpa: Allocator, raw_line: []const u8) Allocator.Error!?[]u8 {
    const line = std.mem.trim(u8, raw_line, " \t\x00");
    if (line.len == 0 or line[0] == '#') return null;

    var path_part = line;
    if (std.mem.startsWith(u8, path_part, "file://localhost/")) {
        path_part = path_part["file://localhost".len..];
    } else if (std.mem.startsWith(u8, path_part, "file://")) {
        path_part = path_part["file://".len..];
    } else if (path_part[0] != '/') {
        return null;
    }

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var i: usize = 0;
    while (i < path_part.len) {
        if (path_part[i] == '%' and i + 2 < path_part.len) {
            if (std.fmt.parseInt(u8, path_part[i + 1 .. i + 3], 16)) |byte| {
                try out.append(gpa, byte);
                i += 3;
                continue;
            } else |_| {}
        }
        try out.append(gpa, path_part[i]);
        i += 1;
    }
    if (out.items.len == 0) {
        out.deinit(gpa);
        return null;
    }
    const owned = try out.toOwnedSlice(gpa);
    return owned;
}

// ---------------------------------------------------------------------------
// Tests (OS-neutral helpers only; no display server required)
// ---------------------------------------------------------------------------

test "utf8 <-> utf16 round trip keeps Japanese and astral characters" {
    const gpa = std.testing.allocator;
    const src = "C:\\データ\\a\u{1D11E}.vtk";
    const wide = try utf8ToUtf16AllocZ(gpa, src);
    defer gpa.free(wide);
    try std.testing.expectEqual(@as(u16, 0), wide[wide.len]);
    const back = try utf16ToUtf8Alloc(gpa, wide);
    defer gpa.free(back);
    try std.testing.expectEqualStrings(src, back);
}

test "uri-list lines decode to local paths" {
    const gpa = std.testing.allocator;
    const payload = "# comment\r\nfile:///tmp/a%20b.vtk\r\nfile://localhost/home/u/%E3%83%87.vtu\r\nhttp://example.com/x\r\n";
    var paths: [3]?[]u8 = .{ null, null, null };
    var n: usize = 0;
    defer {
        for (paths[0..n]) |p| {
            if (p) |owned| gpa.free(owned);
        }
    }
    var line_it = std.mem.tokenizeAny(u8, payload, "\r\n");
    while (line_it.next()) |line| {
        if (try decodeFileUriLineAlloc(gpa, line)) |p| {
            paths[n] = p;
            n += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 2), n);
    try std.testing.expectEqualStrings("/tmp/a b.vtk", paths[0].?);
    try std.testing.expectEqualStrings("/home/u/デ.vtu", paths[1].?);
}

test "x11 keysyms map to neutral keys" {
    try std.testing.expectEqual(Key.escape, keyFromX11Keysym(0xff1b, keysymToCodepoint(0xff1b)));
    try std.testing.expectEqual(Key.f5, keyFromX11Keysym(0xffc2, 0));
    try std.testing.expectEqual(Key.character, keyFromX11Keysym(0x0071, keysymToCodepoint(0x0071)));
    try std.testing.expectEqual(@as(u21, 'q'), keysymToCodepoint(0x0071));
    try std.testing.expectEqual(@as(u21, 0x3042), keysymToCodepoint(0x01003042));
    try std.testing.expectEqual(Key.unknown, keyFromX11Keysym(0xffe1, keysymToCodepoint(0xffe1)));
}

test "event queue keeps critical events when full" {
    var q: EventQueue = .{};
    var i: usize = 0;
    while (i < queue_capacity) : (i += 1) {
        try std.testing.expect(q.push(.{ .event = .{ .wheel = .{ .delta_y = 1.0 } }, .mods = .{} }));
    }
    // Full: a close request evicts the oldest droppable event.
    try std.testing.expect(q.push(.{ .event = .close_requested, .mods = .{} }));
    try std.testing.expectEqual(@as(usize, queue_capacity), q.len);
    // Full: consecutive pointer moves coalesce only with a trailing move.
    try std.testing.expect(q.push(.{ .event = .{ .pointer_move = .{ .x = 1, .y = 2 } }, .mods = .{} }));
    try std.testing.expect(q.push(.{ .event = .{ .pointer_move = .{ .x = 3, .y = 4 } }, .mods = .{} }));
    try std.testing.expectEqual(@as(usize, queue_capacity), q.len);

    var saw_close = false;
    var last_move: ?PointerPos = null;
    while (q.popFront()) |e| {
        switch (e.event) {
            .close_requested => saw_close = true,
            .pointer_move => |p| last_move = p,
            else => {},
        }
    }
    try std.testing.expect(saw_close);
    try std.testing.expectEqual(@as(f32, 3), last_move.?.x);
    try std.testing.expectEqual(@as(usize, 0), q.len);
}

test "one drop gesture with several files becomes a single batch event" {
    const gpa = std.testing.allocator;
    var w: PlatformWindow = .{ .gpa = gpa, .width = 1, .height = 1, .native_width = 1, .native_height = 1 };

    var two: std.ArrayList([]u8) = .empty;
    w.collectDropCopy(&two, "/tmp/a.vtk");
    w.collectDropCopy(&two, "");
    w.collectDropCopy(&two, "/tmp/b.vtk");
    w.emitDropList(&two);
    var one: std.ArrayList([]u8) = .empty;
    w.collectDropCopy(&one, "/tmp/c.vtk");
    w.emitDropList(&one);
    var none: std.ArrayList([]u8) = .empty;
    w.emitDropList(&none);
    try std.testing.expectEqual(@as(usize, 2), w.queue.len);

    // The queue is never empty here, so `pollEvent` does not pump the
    // (unopened) native backend.
    const first = w.pollEvent().?;
    try std.testing.expectEqual(@as(usize, 2), first.file_drop_batch.paths.len);
    try std.testing.expectEqualStrings("/tmp/a.vtk", first.file_drop_batch.paths[0]);
    try std.testing.expectEqualStrings("/tmp/b.vtk", first.file_drop_batch.paths[1]);
    const second = w.pollEvent().?;
    try std.testing.expectEqualStrings("/tmp/c.vtk", second.file_drop.path);
    try std.testing.expect(w.last_returned_paths == null);

    if (w.last_returned_path) |p| gpa.free(p);
    w.last_returned_path = null;
}

test "win32 DPI scaling rounds logical sizes to physical pixels" {
    try std.testing.expectEqual(@as(i32, 1280), win32ScaleForDpi(1280, 96));
    try std.testing.expectEqual(@as(i32, 1600), win32ScaleForDpi(1280, 120));
    try std.testing.expectEqual(@as(i32, 1200), win32ScaleForDpi(800, 144));
    try std.testing.expectEqual(@as(i32, 1001), win32ScaleForDpi(667, 144));
}

test "WM_DPICHANGED wParam gives the new DPI and its UI scale" {
    const ui_scale = @import("base").ui_scale;
    try std.testing.expectEqual(@as(u32, 120), win32DpiFromWParam(0x0078_0078));
    try std.testing.expectEqual(@as(u32, 144), win32DpiFromWParam(0x0090_0090));
    // Only the low word counts.
    try std.testing.expectEqual(@as(u32, 192), win32DpiFromWParam(0xABCD_00C0));
    try std.testing.expectEqual(@as(f32, 1.25), ui_scale.fromDpi(win32DpiFromWParam(0x0078_0078)));
    try std.testing.expectEqual(@as(f32, 1.5), ui_scale.fromDpi(win32DpiFromWParam(0x0090_0090)));
    try std.testing.expectEqual(@as(f32, 2.0), ui_scale.fromDpi(win32DpiFromWParam(0x00C0_00C0)));
}

test "x11 full screen request is the EWMH _NET_WM_STATE client message" {
    // Taking the address analyzes the Win32 / Cocoa branch when cross-compiling.
    _ = &PlatformWindow.setFullscreen;
    const msg = xcbFullscreenMessage(0x0060_0001, 300, 301, true);
    try std.testing.expectEqual(@as(usize, 32), @sizeOf(xcb.client_message_event_t));
    try std.testing.expectEqual(xcb.CLIENT_MESSAGE, msg.response_type);
    try std.testing.expectEqual(@as(u8, 32), msg.format);
    try std.testing.expectEqual(@as(u32, 0x0060_0001), msg.window);
    try std.testing.expectEqual(@as(u32, 300), msg.type);
    try std.testing.expectEqualSlices(u32, &.{ 1, 301, 0, 1, 0 }, &msg.data.data32);
    const off = xcbFullscreenMessage(0x0060_0001, 300, 301, false);
    try std.testing.expectEqualSlices(u32, &.{ 0, 301, 0, 1, 0 }, &off.data.data32);
}

test "T120 _NET_SUPPORTED decides whether X11 full screen is supported" {
    const fs: u32 = 301;
    // A window manager that lists _NET_WM_STATE_FULLSCREEN among other atoms.
    try std.testing.expect(netSupportedHasFullscreen(xcb.ATOM_ATOM, 32, &.{ 290, 300, fs, 302 }, fs));
    try std.testing.expect(netSupportedHasFullscreen(xcb.ATOM_ATOM, 32, &.{fs}, fs));
    // A window manager that does not list it.
    try std.testing.expect(!netSupportedHasFullscreen(xcb.ATOM_ATOM, 32, &.{ 290, 300, 302 }, fs));
    // An empty or unset property.
    try std.testing.expect(!netSupportedHasFullscreen(xcb.ATOM_ATOM, 32, &.{}, fs));
    try std.testing.expect(!netSupportedHasFullscreen(xcb.ATOM_NONE, 0, &.{}, fs));
    // A value that is not a list of atoms.
    try std.testing.expect(!netSupportedHasFullscreen(xcb.ATOM_STRING, 32, &.{fs}, fs));
    try std.testing.expect(!netSupportedHasFullscreen(xcb.ATOM_ATOM, 8, &.{fs}, fs));
    // The _NET_WM_STATE_FULLSCREEN atom could not be interned.
    try std.testing.expect(!netSupportedHasFullscreen(xcb.ATOM_ATOM, 32, &.{ 0, 300 }, xcb.ATOM_NONE));
}

test "T120 X11 full screen sends nothing and fails when the window manager does not support it" {
    const Stub = struct {
        var sent: usize = 0;
        fn sendEvent(_: ?*xcb.connection_t, _: u8, _: xcb.window_t, _: u32, _: [*c]const u8) callconv(.c) xcb.void_cookie_t {
            sent += 1;
            return .{};
        }
        fn flush(_: ?*xcb.connection_t) callconv(.c) c_int {
            return 1;
        }
    };
    var native: XcbNative = undefined;
    native.conn = @ptrFromInt(0x1000);
    native.win = 0x0060_0001;
    native.root = 0x0000_0100;
    native.atoms = .{ .net_wm_state = 300, .net_wm_state_fullscreen = 301 };
    native.fns.send_event = &Stub.sendEvent;
    native.fns.flush = &Stub.flush;
    native.connection_lost = false;

    native.fullscreen_supported = false;
    Stub.sent = 0;
    try std.testing.expect(!native.setFullscreen(true));
    try std.testing.expect(!native.setFullscreen(false));
    try std.testing.expectEqual(@as(usize, 0), Stub.sent);

    // A window manager that supports it gets the request as before.
    native.fullscreen_supported = true;
    try std.testing.expect(native.setFullscreen(true));
    try std.testing.expect(native.setFullscreen(false));
    try std.testing.expectEqual(@as(usize, 2), Stub.sent);
}

test "contentScale is 1.0 on X11 and compiles for every backend" {
    // Taking the address analyzes the Win32 / Cocoa branch when cross-compiling.
    _ = &PlatformWindow.contentScale;
    if (backend != .xcb and backend != .unsupported) return;
    const w: PlatformWindow = .{ .gpa = std.testing.allocator, .width = 1, .height = 1, .native_width = 1, .native_height = 1 };
    try std.testing.expectEqual(@as(f32, 1.0), w.contentScale());
}
