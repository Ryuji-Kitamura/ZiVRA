//! Where Windows looks for DLLs loaded by name (021 FR-007).
//!
//! `vulkan-1.dll`, `user32`, `comdlg32` and the other DLLs are loaded by name,
//! and Windows looks in the working directory among other folders. Removing it
//! at start-up keeps a DLL placed there from being loaded. The application
//! folder, the system folders and `PATH` stay, so a `vulkan-1.dll` next to
//! `zvr.exe` or on `PATH` is still found. Programs started from zvr (ffmpeg,
//! PowerShell) inherit the setting.

const std = @import("std");
const builtin = @import("builtin");

const win = struct {
    const BOOL = i32;
    extern "kernel32" fn SetDllDirectoryW(path: ?[*:0]const u16) callconv(.c) BOOL;
};

/// Removes the working directory from the DLL search order (`SetDllDirectoryW`
/// with an empty string). Call first in `main`, before any DLL is loaded by
/// name. A failure is ignored: the search order stays as it was. Does nothing
/// off Windows.
pub fn excludeWorkingDirectory() void {
    if (builtin.os.tag != .windows) return;
    const empty = [_:0]u16{};
    _ = win.SetDllDirectoryW(&empty);
}

test "021 FR-007: excludeWorkingDirectory does nothing off Windows" {
    // On the test host (Linux) it returns without touching the OS; the Windows
    // build is checked by the x86_64-windows cross build.
    excludeWorkingDirectory();
    excludeWorkingDirectory();
}
