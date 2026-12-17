//! Resident memory of the current process (FR-009, research.md 7).
//!
//! Linux reads the second column of `/proc/self/statm` (resident pages) and
//! multiplies it by the page size. Windows uses `K32GetProcessMemoryInfo`
//! (`WorkingSetSize`), macOS `task_info(MACH_TASK_BASIC_INFO)`
//! (`resident_size`). Any failure yields `null` (the status bar shows "—").

const std = @import("std");
const builtin = @import("builtin");

/// Resident set size of the current process in bytes, or `null` when the OS
/// does not report it.
pub fn residentBytes() ?u64 {
    return switch (builtin.os.tag) {
        .linux => linuxResidentBytes(),
        .windows => windowsResidentBytes(),
        .macos => macosResidentBytes(),
        else => null,
    };
}

/// Parses the text of `/proc/self/statm` and returns the resident pages (the
/// second column) times `page_size`, or `null` when the text is empty, has
/// fewer than two columns, the second column is not a decimal number, or the
/// result overflows `u64`.
pub fn residentBytesFromStatm(text: []const u8, page_size: u64) ?u64 {
    var it = std.mem.tokenizeAny(u8, text, " \n");
    _ = it.next() orelse return null; // size
    const resident = it.next() orelse return null;
    for (resident) |ch| if (!std.ascii.isDigit(ch)) return null;
    const pages = std.fmt.parseInt(u64, resident, 10) catch return null;
    return std.math.mul(u64, pages, page_size) catch null;
}

/// Whole megabytes (1 MB = 1024 * 1024 bytes, rounded down) for
/// `UiSnapshotState.memory_mb`; `null` stays `null`.
pub fn residentMegabytes(bytes: ?u64) ?u32 {
    const b = bytes orelse return null;
    return std.math.cast(u32, b / (1024 * 1024)) orelse std.math.maxInt(u32);
}

/// `/proc/self/statm` is a single short line (seven numbers); 64 bytes hold
/// it for any realistic process (plan.md, constitution II).
const statm_buffer_len = 64;

fn linuxResidentBytes() ?u64 {
    const linux = std.os.linux;
    const rc = linux.open("/proc/self/statm", .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return null;
    const fd: linux.fd_t = @intCast(rc);
    defer _ = linux.close(fd);
    var buf: [statm_buffer_len]u8 = undefined;
    var len: usize = 0;
    while (len < buf.len) {
        const n = linux.read(fd, buf[len..].ptr, buf.len - len);
        switch (linux.errno(n)) {
            .SUCCESS => {},
            .INTR => continue,
            else => return null,
        }
        if (n == 0) break;
        len += n;
    }
    return residentBytesFromStatm(buf[0..len], std.heap.pageSize());
}

const win32 = struct {
    const HANDLE = *anyopaque;
    const BOOL = i32;
    const DWORD = u32;

    const PROCESS_MEMORY_COUNTERS = extern struct {
        cb: DWORD,
        PageFaultCount: DWORD,
        PeakWorkingSetSize: usize,
        WorkingSetSize: usize,
        QuotaPeakPagedPoolUsage: usize,
        QuotaPagedPoolUsage: usize,
        QuotaPeakNonPagedPoolUsage: usize,
        QuotaNonPagedPoolUsage: usize,
        PagefileUsage: usize,
        PeakPagefileUsage: usize,
    };

    // `K32GetProcessMemoryInfo` checks `cb` against this size (psapi.h): 72 bytes on 64-bit, 40 on 32-bit.
    comptime {
        const expected: usize = if (@sizeOf(usize) == 8) 72 else 40;
        if (@sizeOf(PROCESS_MEMORY_COUNTERS) != expected) @compileError("PROCESS_MEMORY_COUNTERS has the wrong size");
    }

    extern "kernel32" fn GetCurrentProcess() callconv(.winapi) HANDLE;
    extern "kernel32" fn K32GetProcessMemoryInfo(
        Process: HANDLE,
        ppsmemCounters: *PROCESS_MEMORY_COUNTERS,
        cb: DWORD,
    ) callconv(.winapi) BOOL;
};

fn windowsResidentBytes() ?u64 {
    var counters: win32.PROCESS_MEMORY_COUNTERS = std.mem.zeroes(win32.PROCESS_MEMORY_COUNTERS);
    counters.cb = @sizeOf(win32.PROCESS_MEMORY_COUNTERS);
    if (win32.K32GetProcessMemoryInfo(win32.GetCurrentProcess(), &counters, counters.cb) == 0) return null;
    return counters.WorkingSetSize;
}

fn macosResidentBytes() ?u64 {
    const c = std.c;
    var info: c.mach_task_basic_info = undefined;
    var count: c.mach_msg_type_number_t = c.MACH.TASK.BASIC.INFO_COUNT;
    const kr = c.task_info(c.mach_task_self(), c.MACH.TASK.BASIC.INFO, @ptrCast(&info), &count);
    if (kr != 0) return null; // KERN_SUCCESS
    return info.resident_size;
}

test "T034 residentBytesFromStatm reads the second column times the page size" {
    const Case = struct { text: []const u8, page_size: u64, want: ?u64 };
    const max = std.math.maxInt(u64);
    const cases = [_]Case{
        // Normal: size resident shared text lib data dt.
        .{ .text = "12345 678 90 12 0 3456 0\n", .page_size = 4096, .want = 678 * 4096 },
        .{ .text = "12345 678 90 12 0 3456 0", .page_size = 16384, .want = 678 * 16384 },
        .{ .text = "1 0 0 0 0 0 0\n", .page_size = 4096, .want = 0 },
        // Empty.
        .{ .text = "", .page_size = 4096, .want = null },
        .{ .text = "\n", .page_size = 4096, .want = null },
        // Not a number.
        .{ .text = "12345 abc 90 12 0 3456 0\n", .page_size = 4096, .want = null },
        .{ .text = "12345 -678 90\n", .page_size = 4096, .want = null },
        .{ .text = "12345 67x8 90\n", .page_size = 4096, .want = null },
        // Overflow: the column itself, and the product with the page size.
        .{ .text = "1 18446744073709551616 0\n", .page_size = 4096, .want = null },
        .{ .text = "1 18446744073709551615 0\n", .page_size = 4096, .want = null },
        .{ .text = "1 18446744073709551615 0\n", .page_size = 1, .want = max },
        // No separator (a single column).
        .{ .text = "12345678\n", .page_size = 4096, .want = null },
        // Too few columns.
        .{ .text = "12345 \n", .page_size = 4096, .want = null },
    };
    for (cases) |c| {
        try std.testing.expectEqual(c.want, residentBytesFromStatm(c.text, c.page_size));
    }
}

test "T034 residentMegabytes rounds down to whole megabytes" {
    const mib: u64 = 1024 * 1024;
    try std.testing.expectEqual(@as(?u32, null), residentMegabytes(null));
    try std.testing.expectEqual(@as(?u32, 0), residentMegabytes(0));
    try std.testing.expectEqual(@as(?u32, 0), residentMegabytes(mib - 1));
    try std.testing.expectEqual(@as(?u32, 1), residentMegabytes(mib));
    try std.testing.expectEqual(@as(?u32, 123), residentMegabytes(123 * mib + mib - 1));
    try std.testing.expectEqual(@as(?u32, std.math.maxInt(u32)), residentMegabytes(std.math.maxInt(u64)));
}

test "T034 residentBytes reports a positive size on Linux" {
    // Taking the address analyzes the Windows / macOS branch when cross-compiling.
    _ = &residentBytes;
    if (builtin.os.tag != .linux) return;
    const bytes = residentBytes() orelse return error.TestUnexpectedResult;
    try std.testing.expect(bytes > 0);
}
