//! Cross-platform read-only memory mapping (FR-014).
//!
//! POSIX targets (Linux, macOS) use `std.posix.mmap`. Windows uses
//! `CreateFileMappingW` + `MapViewOfFile` from kernel32 via explicit `extern`
//! declarations (no `@cImport`). Callers own the returned slice and must
//! release it with `unmap`.

const std = @import("std");
const builtin = @import("builtin");

const native_os = builtin.os.tag;

/// Page-aligned read-only view returned by `mapReadOnly`.
///
/// `MapViewOfFile` returns allocation-granularity (64 KiB) aligned addresses,
/// which satisfies `std.heap.page_size_min` on Windows as well.
pub const Mapping = []align(std.heap.page_size_min) const u8;

/// Errors produced while creating a mapping.
pub const MapError = switch (native_os) {
    .windows => error{
        /// `CreateFileMappingW` or `MapViewOfFile` failed.
        MappingFailed,
        /// The requested length does not fit the native size type.
        FileTooBig,
    },
    else => std.posix.MMapError || error{FileTooBig},
};

/// Maps the first `len` bytes of `file` read-only into the address space.
///
/// `len` must be greater than zero; 0-byte files must be handled by the
/// caller (mmap rejects them with EINVAL). The file handle may be closed
/// right after this returns; the mapping stays valid until `unmap`.
pub fn mapReadOnly(file: std.Io.File, len: usize) MapError!Mapping {
    std.debug.assert(len > 0);
    switch (native_os) {
        .windows => return mapWindows(file.handle, len),
        else => return std.posix.mmap(
            null,
            len,
            .{ .READ = true },
            .{ .TYPE = .PRIVATE },
            file.handle,
            0,
        ),
    }
}

/// Releases a mapping returned by `mapReadOnly`.
pub fn unmap(mem: Mapping) void {
    switch (native_os) {
        .windows => _ = win32.UnmapViewOfFile(@ptrCast(mem.ptr)),
        else => std.posix.munmap(mem),
    }
}

fn mapWindows(handle: @FieldType(std.Io.File, "handle"), len: usize) MapError!Mapping {
    const len64: u64 = len;
    const size_high: win32.DWORD = @truncate(len64 >> 32);
    const size_low: win32.DWORD = @truncate(len64);

    const mapping = win32.CreateFileMappingW(
        handle,
        null,
        win32.PAGE_READONLY,
        size_high,
        size_low,
        null,
    ) orelse return error.MappingFailed;
    // The view keeps the section object alive, so the mapping handle can be
    // closed immediately after `MapViewOfFile` (documented Win32 behavior).
    defer _ = win32.CloseHandle(mapping);

    const base = win32.MapViewOfFile(
        mapping,
        win32.FILE_MAP_READ,
        0,
        0,
        len,
    ) orelse return error.MappingFailed;

    const ptr: [*]align(std.heap.page_size_min) const u8 = @ptrCast(@alignCast(base));
    return ptr[0..len];
}

/// Minimal kernel32 ABI surface used by `mapWindows`. Only analyzed when the
/// target OS is Windows.
const win32 = struct {
    const HANDLE = @FieldType(std.Io.File, "handle");
    const DWORD = u32;
    const BOOL = c_int;

    const PAGE_READONLY: DWORD = 0x02;
    const FILE_MAP_READ: DWORD = 0x0004;

    extern "kernel32" fn CreateFileMappingW(
        hFile: HANDLE,
        lpFileMappingAttributes: ?*anyopaque,
        flProtect: DWORD,
        dwMaximumSizeHigh: DWORD,
        dwMaximumSizeLow: DWORD,
        lpName: ?[*:0]const u16,
    ) callconv(.winapi) ?HANDLE;

    extern "kernel32" fn MapViewOfFile(
        hFileMappingObject: HANDLE,
        dwDesiredAccess: DWORD,
        dwFileOffsetHigh: DWORD,
        dwFileOffsetLow: DWORD,
        dwNumberOfBytesToMap: usize,
    ) callconv(.winapi) ?*anyopaque;

    extern "kernel32" fn UnmapViewOfFile(lpBaseAddress: ?*const anyopaque) callconv(.winapi) BOOL;

    extern "kernel32" fn CloseHandle(hObject: HANDLE) callconv(.winapi) BOOL;
};

test "mapReadOnly maps file contents and unmap releases them" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const payload = "platform mmap payload\x00\x01\x02";
    try tmp.dir.writeFile(io, .{ .sub_path = "m.bin", .data = payload });

    const file = try tmp.dir.openFile(io, "m.bin", .{});
    const mem = blk: {
        defer file.close(io);
        break :blk try mapReadOnly(file, payload.len);
    };
    defer unmap(mem);

    try std.testing.expectEqualStrings(payload, mem);
}
