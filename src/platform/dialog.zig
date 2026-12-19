//! Native file / folder selection dialogs (FR-007, FR-010, FR-014).
//!
//! Backends per OS:
//! - Linux: `zenity`, then `kdialog`
//! - Windows: Win32 common dialogs (`comdlg32` / `shell32` / `ole32`, loaded
//!   at runtime so no console window flashes); PowerShell +
//!   System.Windows.Forms dialogs only when those DLLs are unavailable
//! - macOS: `osascript` (`choose file` / `choose folder`)
//!
//! `show` returns `.unavailable` when no backend could run, which is the
//! signal for the caller to open the in-app visual picker instead.
//! `show` blocks until the user closes the dialog; call it from a worker
//! thread so the render loop keeps running.

const std = @import("std");
const builtin = @import("builtin");

const native_os = builtin.os.tag;

pub const Kind = enum {
    /// Pick existing files to open. The Win32 dialog allows several files;
    /// the other backends return one.
    open_file,
    /// Pick a folder (e.g. the export destination, FR-007).
    choose_folder,
};

pub const Request = struct {
    kind: Kind,
    /// Dialog title / prompt (UTF-8, may be Japanese).
    title: []const u8,
    /// Folder the dialog starts in (absolute path), if any.
    start_dir: ?[]const u8 = null,
};

pub const Result = union(enum) {
    /// Absolute paths chosen by the user (at least one; exactly one for
    /// `choose_folder`). The slice and every path are owned by the caller.
    selected: [][]u8,
    /// The user closed the dialog without choosing.
    cancelled,
    /// No native dialog backend could run; open the in-app picker.
    unavailable,
    /// Win32 `FNERR_BUFFERTOOSMALL`: the user picked more files than the
    /// dialog buffer holds (FR-009). Nothing is opened; the caller tells the
    /// user to open the folder instead.
    too_many,

    pub fn deinit(self: *Result, gpa: std.mem.Allocator) void {
        switch (self.*) {
            .selected => |paths| {
                for (paths) |p| gpa.free(p);
                gpa.free(paths);
            },
            .cancelled, .unavailable, .too_many => {},
        }
        self.* = .cancelled;
    }
};

pub const Backend = enum {
    zenity,
    kdialog,
    powershell,
    osascript,
};

/// Outcome of one backend run, before falling back to the next backend.
pub const Outcome = union(enum) {
    selected: []u8,
    cancelled,
    /// The backend ran but failed (no display, script error, ...).
    failed,
};

/// Backends tried in order for `os`.
pub fn backendsFor(os: @TypeOf(builtin.os.tag)) []const Backend {
    return switch (os) {
        .linux, .freebsd, .openbsd, .netbsd => &.{ .zenity, .kdialog },
        .windows => &.{.powershell},
        .macos => &.{.osascript},
        else => &.{},
    };
}

/// Shows a native dialog for `req`, trying each backend for the current OS.
/// On Windows the Win32 common dialogs are tried first; `backendsFor` is only
/// used when their DLLs or entry points cannot be loaded.
pub fn show(io: std.Io, gpa: std.mem.Allocator, req: Request) error{OutOfMemory}!Result {
    if (native_os == .windows) {
        if (try win32_dialog.show(gpa, req)) |result| return result;
    }
    for (backendsFor(native_os)) |backend| {
        var arena_state = std.heap.ArenaAllocator.init(gpa);
        defer arena_state.deinit();
        const sys_dir = try systemDirAlloc(arena_state.allocator());
        // No system folder: PowerShell is not started (021 FR-006).
        const argv = try buildArgv(arena_state.allocator(), backend, req, sys_dir) orelse continue;

        // Spawn failures (tool not installed, ...) mean "try the next one".
        const run = std.process.run(gpa, io, .{
            .argv = argv,
            .stdout_limit = .limited(64 * 1024),
            .stderr_limit = .limited(64 * 1024),
        }) catch continue;
        defer gpa.free(run.stdout);
        defer gpa.free(run.stderr);

        switch (try interpretRun(gpa, backend, run.term, run.stdout, run.stderr)) {
            .selected => |p| return try singleSelection(gpa, p),
            .cancelled => return .cancelled,
            .failed => continue,
        }
    }
    return .unavailable;
}

/// Wraps one owned path into `Result.selected`. Takes ownership of `path`.
fn singleSelection(gpa: std.mem.Allocator, path: []u8) error{OutOfMemory}!Result {
    errdefer gpa.free(path);
    const paths = try gpa.alloc([]u8, 1);
    paths[0] = path;
    return .{ .selected = paths };
}

/// The Windows system folder (`GetSystemDirectoryW`, e.g. `C:\Windows\System32`)
/// in `arena`; `null` off Windows. Taken from the OS, not from `%SystemRoot%`.
fn systemDirAlloc(arena: std.mem.Allocator) error{OutOfMemory}!?[]const u8 {
    if (native_os != .windows) return null;
    const dir = std.os.windows.getSystemDirectoryWtf16Le();
    if (dir.len == 0) return null;
    return try std.unicode.wtf16LeToWtf8Alloc(arena, dir);
}

/// Builds the command line for `backend`. All memory comes from `arena`.
/// PowerShell is started by its full path under `system_dir` (021 FR-006),
/// never by name (that would look in the working directory first); with no
/// `system_dir` it returns `null` and the backend is skipped.
pub fn buildArgv(
    arena: std.mem.Allocator,
    backend: Backend,
    req: Request,
    system_dir: ?[]const u8,
) error{OutOfMemory}!?[]const []const u8 {
    var argv: std.ArrayList([]const u8) = .empty;
    switch (backend) {
        .zenity => {
            try argv.appendSlice(arena, &.{ "zenity", "--file-selection" });
            if (req.kind == .choose_folder) try argv.append(arena, "--directory");
            try argv.append(arena, try std.fmt.allocPrint(arena, "--title={s}", .{req.title}));
            if (req.start_dir) |dir| {
                // A trailing separator makes zenity open inside the folder.
                try argv.append(arena, try std.fmt.allocPrint(arena, "--filename={s}/", .{dir}));
            }
        },
        .kdialog => {
            try argv.appendSlice(arena, &.{ "kdialog", "--title", req.title });
            try argv.append(arena, switch (req.kind) {
                .open_file => "--getopenfilename",
                .choose_folder => "--getexistingdirectory",
            });
            try argv.append(arena, req.start_dir orelse ".");
        },
        .osascript => {
            try argv.appendSlice(arena, &.{ "osascript", "-e", try appleScript(arena, req) });
        },
        .powershell => {
            const dir = system_dir orelse return null;
            const sep = if (std.mem.endsWith(u8, dir, "\\")) "" else "\\";
            try argv.appendSlice(arena, &.{
                try std.fmt.allocPrint(arena, "{s}{s}WindowsPowerShell\\v1.0\\powershell.exe", .{ dir, sep }),
                "-NoProfile",
                "-STA",
                "-Command",
                try powerShellScript(arena, req),
            });
        },
    }
    return try argv.toOwnedSlice(arena);
}

/// Maps a finished backend process to an `Outcome`. Exit code 1 means the
/// user cancelled for zenity, kdialog and the generated PowerShell script,
/// except when stderr reports a display connection failure (GTK/Qt also exit
/// 1 then). osascript also exits 1 on script errors, so it additionally
/// requires the AppleScript "User canceled" error number -128 on stderr.
pub fn interpretRun(
    gpa: std.mem.Allocator,
    backend: Backend,
    term: std.process.Child.Term,
    stdout: []const u8,
    stderr: []const u8,
) error{OutOfMemory}!Outcome {
    const code = switch (term) {
        .exited => |c| c,
        else => return .failed,
    };
    switch (code) {
        0 => {
            const path = std.mem.trim(u8, stdout, "\r\n");
            if (path.len == 0) return .cancelled;
            return .{ .selected = try gpa.dupe(u8, path) };
        },
        1 => {
            if (backend == .osascript and std.mem.indexOf(u8, stderr, "-128") == null) return .failed;
            if (std.mem.indexOf(u8, stderr, "display") != null) return .failed;
            return .cancelled;
        },
        else => return .failed,
    }
}

fn appleScript(arena: std.mem.Allocator, req: Request) error{OutOfMemory}![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, switch (req.kind) {
        .open_file => "POSIX path of (choose file with prompt \"",
        .choose_folder => "POSIX path of (choose folder with prompt \"",
    });
    try appendAppleScriptEscaped(arena, &out, req.title);
    try out.append(arena, '"');
    if (req.start_dir) |dir| {
        try out.appendSlice(arena, " default location (POSIX file \"");
        try appendAppleScriptEscaped(arena, &out, dir);
        try out.appendSlice(arena, "\")");
    }
    try out.append(arena, ')');
    return out.toOwnedSlice(arena);
}

fn appendAppleScriptEscaped(arena: std.mem.Allocator, out: *std.ArrayList(u8), s: []const u8) error{OutOfMemory}!void {
    for (s) |ch| {
        if (ch == '"' or ch == '\\') try out.append(arena, '\\');
        try out.append(arena, ch);
    }
}

fn powerShellScript(arena: std.mem.Allocator, req: Request) error{OutOfMemory}![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    // UTF-8 output keeps Japanese paths intact when read back through the pipe.
    try out.appendSlice(arena, "[Console]::OutputEncoding = [System.Text.Encoding]::UTF8; " ++
        "Add-Type -AssemblyName System.Windows.Forms; ");
    switch (req.kind) {
        .open_file => {
            try out.appendSlice(arena, "$d = New-Object System.Windows.Forms.OpenFileDialog; $d.Title = '");
            try appendPowerShellQuoted(arena, &out, req.title);
            try out.appendSlice(arena, "'; ");
            if (req.start_dir) |dir| {
                try out.appendSlice(arena, "$d.InitialDirectory = '");
                try appendPowerShellQuoted(arena, &out, dir);
                try out.appendSlice(arena, "'; ");
            }
            try out.appendSlice(arena, "if ($d.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) " ++
                "{ Write-Output $d.FileName; exit 0 } else { exit 1 }");
        },
        .choose_folder => {
            try out.appendSlice(arena, "$d = New-Object System.Windows.Forms.FolderBrowserDialog; $d.Description = '");
            try appendPowerShellQuoted(arena, &out, req.title);
            try out.appendSlice(arena, "'; ");
            if (req.start_dir) |dir| {
                try out.appendSlice(arena, "$d.SelectedPath = '");
                try appendPowerShellQuoted(arena, &out, dir);
                try out.appendSlice(arena, "'; ");
            }
            try out.appendSlice(arena, "if ($d.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) " ++
                "{ Write-Output $d.SelectedPath; exit 0 } else { exit 1 }");
        },
    }
    return out.toOwnedSlice(arena);
}

/// Escapes for a PowerShell single-quoted string (' becomes '').
fn appendPowerShellQuoted(arena: std.mem.Allocator, out: *std.ArrayList(u8), s: []const u8) error{OutOfMemory}!void {
    for (s) |ch| {
        if (ch == '\'') try out.append(arena, '\'');
        try out.append(arena, ch);
    }
}

// ---------------------------------------------------------------------------
// Windows: Win32 common dialogs (resolved at runtime, no console window)
// ---------------------------------------------------------------------------

/// UTF-16 buffer for `GetOpenFileNameW` (64 KiB), enough for hundreds of
/// multi-selected file names.
const open_file_buffer_len = 32 * 1024;

/// `MAX_PATH`, the buffer size `SHGetPathFromIDListW` requires.
const max_path = 260;

/// `lpstrFilter` for the open-file dialog: label / pattern pairs separated by
/// NUL. `utf8ToUtf16AllocZ` adds the final NUL that ends the list.
const open_file_filter = "データファイル (VTK / PVD / CSV / ZIP / TAR / GZ)\x00" ++
    "*.vtk;*.vtu;*.vtp;*.vti;*.vts;*.vtr;*.pvd;*.csv;*.zip;*.tar;*.tar.gz;*.tgz;*.gz\x00" ++
    "VTK (*.vtk;*.vtu;*.vtp;*.vti;*.vts;*.vtr;*.pvd)\x00" ++
    "*.vtk;*.vtu;*.vtp;*.vti;*.vts;*.vtr;*.pvd\x00" ++
    "CSV (*.csv)\x00*.csv\x00" ++
    "アーカイブ (*.zip;*.tar;*.tar.gz;*.tgz;*.gz)\x00*.zip;*.tar;*.tar.gz;*.tgz;*.gz\x00" ++
    "すべてのファイル (*.*)\x00*.*\x00";

/// `CommDlgExtendedError` code: the `lpstrFile` buffer is too small for the
/// selected file names (too many files picked at once).
const FNERR_BUFFERTOOSMALL: u32 = 0x3003;

/// Result of a `GetOpenFileNameW` call that returned 0, from
/// `CommDlgExtendedError()`. `0`: the user cancelled. `FNERR_BUFFERTOOSMALL`:
/// the user did use the dialog but picked too many files; a second (fallback)
/// dialog would be confusing, so it is reported as `.too_many` (FR-009).
/// Any other code means the dialog could not run: `null` = use the fallback.
fn openFileFailureResult(ext_err: u32) ?Result {
    return switch (ext_err) {
        0 => .cancelled,
        FNERR_BUFFERTOOSMALL => .too_many,
        else => null,
    };
}

/// COM declarations for the Explorer style folder dialog (`IFileOpenDialog`
/// with `FOS_PICKFOLDERS`, FR-006). Types and constants only (no extern
/// functions), so the vtable layout tests run on every OS. The vtable order
/// follows `shobjidl_core.h`; a wrong order only shows up on real Windows,
/// so the tests pin the entry counts and the GUID values.
const win32_com = struct {
    const HRESULT = i32;

    const GUID = extern struct {
        data1: u32,
        data2: u16,
        data3: u16,
        data4: [8]u8,
    };

    /// {DC1C5A9C-E88A-4DDE-A5A1-60F82A20AEF7}
    const CLSID_FileOpenDialog: GUID = .{
        .data1 = 0xDC1C5A9C,
        .data2 = 0xE88A,
        .data3 = 0x4DDE,
        .data4 = .{ 0xA5, 0xA1, 0x60, 0xF8, 0x2A, 0x20, 0xAE, 0xF7 },
    };
    /// {D57C7288-D4AD-4768-BE02-9D969532D960}
    const IID_IFileOpenDialog: GUID = .{
        .data1 = 0xD57C7288,
        .data2 = 0xD4AD,
        .data3 = 0x4768,
        .data4 = .{ 0xBE, 0x02, 0x9D, 0x96, 0x95, 0x32, 0xD9, 0x60 },
    };
    /// {43826D1E-E718-42EE-BC55-A1E261C37BFE}
    const IID_IShellItem: GUID = .{
        .data1 = 0x43826D1E,
        .data2 = 0xE718,
        .data3 = 0x42EE,
        .data4 = .{ 0xBC, 0x55, 0xA1, 0xE2, 0x61, 0xC3, 0x7B, 0xFE },
    };

    const CLSCTX_INPROC_SERVER: u32 = 0x1;
    const FOS_PICKFOLDERS: u32 = 0x20;
    const FOS_FORCEFILESYSTEM: u32 = 0x40;
    const FOS_PATHMUSTEXIST: u32 = 0x800;
    const SIGDN_FILESYSPATH: u32 = 0x80058000;
    /// `HRESULT_FROM_WIN32(ERROR_CANCELLED)`: `Show` closed without a choice.
    const HRESULT_CANCELLED: HRESULT = @bitCast(@as(u32, 0x800704C7));

    /// Vtable entry this code never calls; kept so the later entries line up.
    const Unused = ?*const anyopaque;

    const IShellItem = extern struct {
        vtbl: *const Vtbl,

        const Vtbl = extern struct {
            // IUnknown
            QueryInterface: Unused,
            AddRef: Unused,
            Release: *const fn (self: *IShellItem) callconv(.c) u32,
            // IShellItem
            BindToHandler: Unused,
            GetParent: Unused,
            GetDisplayName: *const fn (self: *IShellItem, sigdn: u32, name: *?[*:0]u16) callconv(.c) HRESULT,
            GetAttributes: Unused,
            Compare: Unused,
        };
    };

    const IFileOpenDialog = extern struct {
        vtbl: *const Vtbl,

        const Vtbl = extern struct {
            // IUnknown
            QueryInterface: Unused,
            AddRef: Unused,
            Release: *const fn (self: *IFileOpenDialog) callconv(.c) u32,
            // IModalWindow
            Show: *const fn (self: *IFileOpenDialog, owner: ?*anyopaque) callconv(.c) HRESULT,
            // IFileDialog
            SetFileTypes: Unused,
            SetFileTypeIndex: Unused,
            GetFileTypeIndex: Unused,
            Advise: Unused,
            Unadvise: Unused,
            SetOptions: *const fn (self: *IFileOpenDialog, fos: u32) callconv(.c) HRESULT,
            GetOptions: *const fn (self: *IFileOpenDialog, fos: *u32) callconv(.c) HRESULT,
            SetDefaultFolder: Unused,
            SetFolder: *const fn (self: *IFileOpenDialog, item: *IShellItem) callconv(.c) HRESULT,
            GetFolder: Unused,
            GetCurrentSelection: Unused,
            SetFileName: Unused,
            GetFileName: Unused,
            SetTitle: *const fn (self: *IFileOpenDialog, title: [*:0]const u16) callconv(.c) HRESULT,
            SetOkButtonLabel: Unused,
            SetFileNameLabel: Unused,
            GetResult: *const fn (self: *IFileOpenDialog, item: *?*IShellItem) callconv(.c) HRESULT,
            AddPlace: Unused,
            SetDefaultExtension: Unused,
            Close: Unused,
            SetClientGuid: Unused,
            ClearClientData: Unused,
            SetFilter: Unused,
            // IFileOpenDialog
            GetResults: Unused,
            GetSelectedItems: Unused,
        };
    };
};

/// Only referenced behind `native_os == .windows`, so nothing here is analyzed
/// (or linked) for the other targets.
const win32_dialog = struct {
    const BOOL = i32;
    const HRESULT = i32;

    const OPENFILENAMEW = extern struct {
        lStructSize: u32,
        hwndOwner: ?*anyopaque = null,
        hInstance: ?*anyopaque = null,
        lpstrFilter: ?[*]const u16 = null,
        lpstrCustomFilter: ?[*]u16 = null,
        nMaxCustFilter: u32 = 0,
        nFilterIndex: u32 = 0,
        lpstrFile: ?[*]u16 = null,
        nMaxFile: u32 = 0,
        lpstrFileTitle: ?[*]u16 = null,
        nMaxFileTitle: u32 = 0,
        lpstrInitialDir: ?[*:0]const u16 = null,
        lpstrTitle: ?[*:0]const u16 = null,
        Flags: u32 = 0,
        nFileOffset: u16 = 0,
        nFileExtension: u16 = 0,
        lpstrDefExt: ?[*:0]const u16 = null,
        lCustData: isize = 0,
        lpfnHook: ?*anyopaque = null,
        lpTemplateName: ?[*:0]const u16 = null,
        pvReserved: ?*anyopaque = null,
        dwReserved: u32 = 0,
        FlagsEx: u32 = 0,
    };

    const BFFCALLBACK = *const fn (hwnd: ?*anyopaque, msg: u32, lparam: isize, data: isize) callconv(.c) i32;

    const BROWSEINFOW = extern struct {
        hwndOwner: ?*anyopaque = null,
        pidlRoot: ?*anyopaque = null,
        pszDisplayName: ?[*]u16 = null,
        lpszTitle: ?[*:0]const u16 = null,
        ulFlags: u32 = 0,
        lpfn: ?BFFCALLBACK = null,
        lParam: isize = 0,
        iImage: i32 = 0,
    };

    const OFN_HIDEREADONLY: u32 = 0x00000004;
    const OFN_NOCHANGEDIR: u32 = 0x00000008;
    const OFN_ALLOWMULTISELECT: u32 = 0x00000200;
    const OFN_PATHMUSTEXIST: u32 = 0x00000800;
    const OFN_FILEMUSTEXIST: u32 = 0x00001000;
    const OFN_EXPLORER: u32 = 0x00080000;

    const BIF_RETURNONLYFSDIRS: u32 = 0x00000001;
    const BIF_NEWDIALOGSTYLE: u32 = 0x00000040;
    const BFFM_INITIALIZED: u32 = 1;
    const BFFM_SETSELECTIONW: u32 = 0x0400 + 103; // WM_USER + 103

    const COINIT_APARTMENTTHREADED: u32 = 0x2;
    const COINIT_DISABLE_OLE1DDE: u32 = 0x4;

    const PFN_GetOpenFileNameW = *const fn (ofn: *OPENFILENAMEW) callconv(.c) BOOL;
    const PFN_CommDlgExtendedError = *const fn () callconv(.c) u32;
    const PFN_SHBrowseForFolderW = *const fn (bi: *BROWSEINFOW) callconv(.c) ?*anyopaque;
    const PFN_SHGetPathFromIDListW = *const fn (pidl: *anyopaque, path: [*]u16) callconv(.c) BOOL;
    const PFN_CoTaskMemFree = *const fn (pv: ?*anyopaque) callconv(.c) void;
    const PFN_CoInitializeEx = *const fn (reserved: ?*anyopaque, coinit: u32) callconv(.c) HRESULT;
    const PFN_CoUninitialize = *const fn () callconv(.c) void;
    const PFN_SendMessageW = *const fn (hwnd: ?*anyopaque, msg: u32, wparam: usize, lparam: isize) callconv(.c) isize;
    const PFN_CoCreateInstance = *const fn (
        clsid: *const win32_com.GUID,
        outer: ?*anyopaque,
        cls_context: u32,
        iid: *const win32_com.GUID,
        out: *?*anyopaque,
    ) callconv(.c) HRESULT;
    const PFN_SHCreateItemFromParsingName = *const fn (
        path: [*:0]const u16,
        bind_ctx: ?*anyopaque,
        iid: *const win32_com.GUID,
        out: *?*anyopaque,
    ) callconv(.c) HRESULT;

    extern "kernel32" fn LoadLibraryA(name: [*:0]const u8) callconv(.c) ?*anyopaque;
    extern "kernel32" fn GetProcAddress(module: ?*anyopaque, name: [*:0]const u8) callconv(.c) ?*anyopaque;
    extern "kernel32" fn FreeLibrary(module: ?*anyopaque) callconv(.c) i32;

    const Lib = struct {
        handle: *anyopaque,

        fn open(name: [*:0]const u8) ?Lib {
            const handle = LoadLibraryA(name) orelse return null;
            return .{ .handle = handle };
        }

        fn lookup(self: Lib, comptime T: type, name: [*:0]const u8) ?T {
            const raw = GetProcAddress(self.handle, name) orelse return null;
            const typed: T = @ptrCast(@alignCast(raw));
            return typed;
        }

        fn close(self: Lib) void {
            _ = FreeLibrary(self.handle);
        }
    };

    /// Shows the Win32 dialog for `req`. Returns `null` when the DLLs or entry
    /// points are unavailable (the caller then falls back to `backendsFor`).
    fn show(gpa: std.mem.Allocator, req: Request) error{OutOfMemory}!?Result {
        return switch (req.kind) {
            .open_file => openFile(gpa, req),
            .choose_folder => chooseFolder(gpa, req),
        };
    }

    /// Initializes COM as STA on this (worker) thread, which the Explorer
    /// style dialogs need. Returns the matching `CoUninitialize`, or `null`
    /// when COM was not initialized here (e.g. the thread is already MTA).
    fn comInit(ole: Lib) ?PFN_CoUninitialize {
        const init = ole.lookup(PFN_CoInitializeEx, "CoInitializeEx") orelse return null;
        const uninit = ole.lookup(PFN_CoUninitialize, "CoUninitialize") orelse return null;
        const hr = init(null, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
        // S_OK and S_FALSE both need a matching CoUninitialize.
        if (hr < 0) return null;
        return uninit;
    }

    fn openFile(gpa: std.mem.Allocator, req: Request) error{OutOfMemory}!?Result {
        const comdlg = Lib.open("comdlg32.dll") orelse return null;
        defer comdlg.close();
        const get_open = comdlg.lookup(PFN_GetOpenFileNameW, "GetOpenFileNameW") orelse return null;
        const extended_error = comdlg.lookup(PFN_CommDlgExtendedError, "CommDlgExtendedError") orelse return null;

        const ole = Lib.open("ole32.dll");
        defer if (ole) |lib| lib.close();
        const uninit = if (ole) |lib| comInit(lib) else null;
        defer if (uninit) |f| f();

        const title16 = try utf8ToUtf16AllocZ(gpa, req.title);
        defer gpa.free(title16);
        const dir16: ?[:0]u16 = if (req.start_dir) |dir| try utf8ToUtf16AllocZ(gpa, dir) else null;
        defer if (dir16) |d| gpa.free(d);
        const filter16 = try utf8ToUtf16AllocZ(gpa, open_file_filter);
        defer gpa.free(filter16);
        const file_buf = try gpa.alloc(u16, open_file_buffer_len);
        defer gpa.free(file_buf);
        @memset(file_buf, 0);

        var ofn: OPENFILENAMEW = .{
            .lStructSize = @sizeOf(OPENFILENAMEW),
            .lpstrFilter = filter16.ptr,
            .nFilterIndex = 1,
            .lpstrFile = file_buf.ptr,
            .nMaxFile = @intCast(file_buf.len),
            .lpstrInitialDir = if (dir16) |d| d.ptr else null,
            .lpstrTitle = title16.ptr,
            .Flags = OFN_EXPLORER | OFN_ALLOWMULTISELECT | OFN_FILEMUSTEXIST |
                OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR | OFN_HIDEREADONLY,
        };
        if (get_open(&ofn) == 0) return openFileFailureResult(extended_error());
        const paths = try parseOpenFileNameBuffer(gpa, file_buf);
        if (paths.len == 0) {
            gpa.free(paths);
            return .cancelled;
        }
        return .{ .selected = paths };
    }

    /// Passed to `browseCallback` through `BROWSEINFOW.lParam`.
    const FolderStart = struct {
        send_message: ?PFN_SendMessageW,
        dir: ?[*:0]const u16,
    };

    /// Preselects `FolderStart.dir` once the folder dialog is shown.
    fn browseCallback(hwnd: ?*anyopaque, msg: u32, lparam: isize, data: isize) callconv(.c) i32 {
        _ = lparam;
        if (msg != BFFM_INITIALIZED or data == 0) return 0;
        const start: *const FolderStart = @ptrFromInt(@as(usize, @bitCast(data)));
        const send = start.send_message orelse return 0;
        const dir = start.dir orelse return 0;
        // wParam TRUE: lParam is a path string, not a PIDL.
        _ = send(hwnd, BFFM_SETSELECTIONW, 1, @bitCast(@intFromPtr(dir)));
        return 0;
    }

    /// Folder dialog order: Explorer style `IFileOpenDialog` (FR-006), then
    /// the tree style `SHBrowseForFolderW` when the former cannot be shown
    /// (FR-007). `null` = neither could run; `show` then tries PowerShell.
    fn chooseFolder(gpa: std.mem.Allocator, req: Request) error{OutOfMemory}!?Result {
        const shell = Lib.open("shell32.dll") orelse return null;
        defer shell.close();
        const ole = Lib.open("ole32.dll") orelse return null;
        defer ole.close();
        const task_mem_free = ole.lookup(PFN_CoTaskMemFree, "CoTaskMemFree") orelse return null;
        const uninit = comInit(ole);
        defer if (uninit) |f| f();

        // `IFileDialog` needs an STA thread, so only try it when `comInit`
        // set one up here.
        if (uninit != null) {
            if (try pickFolderExplorer(gpa, req, shell, ole, task_mem_free)) |result| return result;
        }
        return browseFolderTree(gpa, req, shell, task_mem_free);
    }

    /// Shows `IFileOpenDialog` in folder mode. Returns `null` when anything
    /// before or in `Show` fails (other than the user cancelling), so the
    /// caller falls back to the tree style dialog. Every COM object obtained
    /// here is released before returning.
    fn pickFolderExplorer(
        gpa: std.mem.Allocator,
        req: Request,
        shell: Lib,
        ole: Lib,
        task_mem_free: PFN_CoTaskMemFree,
    ) error{OutOfMemory}!?Result {
        const com = win32_com;
        const create_instance = ole.lookup(PFN_CoCreateInstance, "CoCreateInstance") orelse return null;

        var dialog_raw: ?*anyopaque = null;
        if (create_instance(
            &com.CLSID_FileOpenDialog,
            null,
            com.CLSCTX_INPROC_SERVER,
            &com.IID_IFileOpenDialog,
            &dialog_raw,
        ) < 0) return null;
        const dialog: *com.IFileOpenDialog = @ptrCast(@alignCast(dialog_raw orelse return null));
        defer _ = dialog.vtbl.Release(dialog);

        var options: u32 = 0;
        if (dialog.vtbl.GetOptions(dialog, &options) < 0) return null;
        options |= com.FOS_PICKFOLDERS | com.FOS_FORCEFILESYSTEM | com.FOS_PATHMUSTEXIST;
        if (dialog.vtbl.SetOptions(dialog, options) < 0) return null;

        // The title and the start folder are optional: the dialog still
        // works when either cannot be set.
        const title16 = try utf8ToUtf16AllocZ(gpa, req.title);
        defer gpa.free(title16);
        _ = dialog.vtbl.SetTitle(dialog, title16.ptr);
        if (req.start_dir) |dir| start: {
            const create_item = shell.lookup(PFN_SHCreateItemFromParsingName, "SHCreateItemFromParsingName") orelse break :start;
            const dir16 = try utf8ToUtf16AllocZ(gpa, dir);
            defer gpa.free(dir16);
            var item_raw: ?*anyopaque = null;
            if (create_item(dir16.ptr, null, &com.IID_IShellItem, &item_raw) < 0) break :start;
            const item: *com.IShellItem = @ptrCast(@alignCast(item_raw orelse break :start));
            defer _ = item.vtbl.Release(item);
            _ = dialog.vtbl.SetFolder(dialog, item);
        }

        // Owner window: none, the same as the other dialogs in this file.
        const shown = dialog.vtbl.Show(dialog, null);
        if (shown == com.HRESULT_CANCELLED) return .cancelled;
        if (shown < 0) return null;

        // From here the user has chosen: a failure reads as a cancel (the
        // same as the tree style dialog), not as a reason for a second dialog.
        var result_item: ?*com.IShellItem = null;
        if (dialog.vtbl.GetResult(dialog, &result_item) < 0) return .cancelled;
        const item = result_item orelse return .cancelled;
        defer _ = item.vtbl.Release(item);

        var name: ?[*:0]u16 = null;
        if (item.vtbl.GetDisplayName(item, com.SIGDN_FILESYSPATH, &name) < 0) return .cancelled;
        const name16 = name orelse return .cancelled;
        defer task_mem_free(@ptrCast(name16));
        const name_slice = std.mem.span(name16);
        if (name_slice.len == 0) return .cancelled;
        const path = try utf16ToUtf8Alloc(gpa, name_slice);
        return try singleSelection(gpa, path);
    }

    /// Tree style "Browse For Folder" dialog (the pre-012 folder dialog).
    fn browseFolderTree(
        gpa: std.mem.Allocator,
        req: Request,
        shell: Lib,
        task_mem_free: PFN_CoTaskMemFree,
    ) error{OutOfMemory}!?Result {
        const browse = shell.lookup(PFN_SHBrowseForFolderW, "SHBrowseForFolderW") orelse return null;
        const get_path = shell.lookup(PFN_SHGetPathFromIDListW, "SHGetPathFromIDListW") orelse return null;
        // Only needed to preselect `start_dir`; the dialog works without it.
        const user32 = Lib.open("user32.dll");
        defer if (user32) |lib| lib.close();

        const title16 = try utf8ToUtf16AllocZ(gpa, req.title);
        defer gpa.free(title16);
        const dir16: ?[:0]u16 = if (req.start_dir) |dir| try utf8ToUtf16AllocZ(gpa, dir) else null;
        defer if (dir16) |d| gpa.free(d);

        const start: FolderStart = .{
            .send_message = if (user32) |lib| lib.lookup(PFN_SendMessageW, "SendMessageW") else null,
            .dir = if (dir16) |d| d.ptr else null,
        };
        var display_name: [max_path]u16 = @splat(0);
        var bi: BROWSEINFOW = .{
            .pszDisplayName = &display_name,
            .lpszTitle = title16.ptr,
            .ulFlags = BIF_RETURNONLYFSDIRS | BIF_NEWDIALOGSTYLE,
            .lpfn = &browseCallback,
            .lParam = @bitCast(@intFromPtr(&start)),
        };
        const pidl = browse(&bi) orelse return .cancelled;
        defer task_mem_free(pidl);

        var path_buf: [max_path]u16 = @splat(0);
        if (get_path(pidl, &path_buf) == 0) return .cancelled;
        const len = std.mem.indexOfScalar(u16, &path_buf, 0) orelse path_buf.len;
        if (len == 0) return .cancelled;
        const path = try utf16ToUtf8Alloc(gpa, path_buf[0..len]);
        return try singleSelection(gpa, path);
    }
};

/// Splits a `GetOpenFileNameW` (`OFN_EXPLORER | OFN_ALLOWMULTISELECT`) result
/// into full UTF-8 paths. One selection is a single full path; several are
/// `dir\0name1\0name2\0\0`. The slice and every path are owned by the caller.
fn parseOpenFileNameBuffer(gpa: std.mem.Allocator, buf: []const u16) error{OutOfMemory}![][]u8 {
    var parts: std.ArrayList([]const u16) = .empty;
    defer parts.deinit(gpa);
    var i: usize = 0;
    while (i < buf.len) {
        const end = std.mem.indexOfScalarPos(u16, buf, i, 0) orelse buf.len;
        if (end == i) break;
        try parts.append(gpa, buf[i..end]);
        i = end + 1;
    }

    var out: std.ArrayList([]u8) = .empty;
    errdefer {
        for (out.items) |p| gpa.free(p);
        out.deinit(gpa);
    }
    if (parts.items.len == 1) {
        const path = try utf16ToUtf8Alloc(gpa, parts.items[0]);
        errdefer gpa.free(path);
        try out.append(gpa, path);
    } else if (parts.items.len > 1) {
        const dir = parts.items[0];
        const needs_sep = dir.len > 0 and dir[dir.len - 1] != '\\' and dir[dir.len - 1] != '/';
        var full: std.ArrayList(u16) = .empty;
        defer full.deinit(gpa);
        for (parts.items[1..]) |name| {
            full.clearRetainingCapacity();
            try full.appendSlice(gpa, dir);
            if (needs_sep) try full.append(gpa, '\\');
            try full.appendSlice(gpa, name);
            const path = try utf16ToUtf8Alloc(gpa, full.items);
            errdefer gpa.free(path);
            try out.append(gpa, path);
        }
    }
    return out.toOwnedSlice(gpa);
}

// ---------------------------------------------------------------------------
// UTF-8 <-> UTF-16 helpers for the Win32 wide-character APIs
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

fn appendUtf8(gpa: std.mem.Allocator, out: *std.ArrayList(u8), cp: u21) error{OutOfMemory}!void {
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
fn utf8ToUtf16AllocZ(gpa: std.mem.Allocator, s: []const u8) error{OutOfMemory}![:0]u16 {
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

fn utf16ToUtf8Alloc(gpa: std.mem.Allocator, s: []const u16) error{OutOfMemory}![]u8 {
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

// ---------------------------------------------------------------------------
// Tests (no real dialog is spawned)
// ---------------------------------------------------------------------------

test "backendsFor picks native tools per OS" {
    try std.testing.expectEqualSlices(Backend, &.{ .zenity, .kdialog }, backendsFor(.linux));
    try std.testing.expectEqualSlices(Backend, &.{.powershell}, backendsFor(.windows));
    try std.testing.expectEqualSlices(Backend, &.{.osascript}, backendsFor(.macos));
    try std.testing.expectEqual(@as(usize, 0), backendsFor(.wasi).len);
}

test "buildArgv zenity folder dialog" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const argv = (try buildArgv(arena_state.allocator(), .zenity, .{
        .kind = .choose_folder,
        .title = "保存先フォルダを選択",
        .start_dir = "/home/taro",
    }, null)).?;
    try std.testing.expectEqual(@as(usize, 5), argv.len);
    try std.testing.expectEqualStrings("zenity", argv[0]);
    try std.testing.expectEqualStrings("--file-selection", argv[1]);
    try std.testing.expectEqualStrings("--directory", argv[2]);
    try std.testing.expectEqualStrings("--title=保存先フォルダを選択", argv[3]);
    try std.testing.expectEqualStrings("--filename=/home/taro/", argv[4]);
}

test "buildArgv kdialog open file defaults to current folder" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const argv = (try buildArgv(arena_state.allocator(), .kdialog, .{ .kind = .open_file, .title = "開く" }, null)).?;
    try std.testing.expectEqual(@as(usize, 5), argv.len);
    try std.testing.expectEqualStrings("--getopenfilename", argv[3]);
    try std.testing.expectEqualStrings(".", argv[4]);
}

test "buildArgv osascript escapes quotes" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const argv = (try buildArgv(arena_state.allocator(), .osascript, .{
        .kind = .choose_folder,
        .title = "say \"hi\"",
        .start_dir = "/Users/taro",
    }, null)).?;
    try std.testing.expectEqual(@as(usize, 3), argv.len);
    try std.testing.expectEqualStrings(
        "POSIX path of (choose folder with prompt \"say \\\"hi\\\"\" default location (POSIX file \"/Users/taro\"))",
        argv[2],
    );
}

test "buildArgv powershell escapes single quotes and forces UTF-8" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const argv = (try buildArgv(arena_state.allocator(), .powershell, .{
        .kind = .open_file,
        .title = "taro's file",
        .start_dir = "C:\\Users\\taro",
    }, "C:\\Windows\\System32")).?;
    try std.testing.expectEqual(@as(usize, 5), argv.len);
    const script = argv[4];
    try std.testing.expect(std.mem.indexOf(u8, script, "[System.Text.Encoding]::UTF8") != null);
    try std.testing.expect(std.mem.indexOf(u8, script, "$d.Title = 'taro''s file'") != null);
    try std.testing.expect(std.mem.indexOf(u8, script, "$d.InitialDirectory = 'C:\\Users\\taro'") != null);
}

test "021 FR-006: PowerShell is started by its full path under the system folder, or not at all" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const req: Request = .{ .kind = .choose_folder, .title = "フォルダ" };
    for ([_][]const u8{ "C:\\Windows\\System32", "C:\\Windows\\System32\\" }) |dir| {
        const argv = (try buildArgv(arena, .powershell, req, dir)).?;
        try std.testing.expectEqualStrings("C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe", argv[0]);
        try std.testing.expectEqualStrings("-NoProfile", argv[1]);
        try std.testing.expectEqualStrings("-STA", argv[2]);
        try std.testing.expectEqualStrings("-Command", argv[3]);
    }
    try std.testing.expect((try buildArgv(arena, .powershell, req, null)) == null);
    // Off Windows there is no system folder.
    try std.testing.expect((try systemDirAlloc(arena)) == null);
}

fn expectOutcome(comptime expected: []const u8, actual: Outcome) !void {
    try std.testing.expectEqualStrings(expected, @tagName(actual));
}

test "interpretRun maps exit codes to outcomes" {
    const gpa = std.testing.allocator;

    const sel = try interpretRun(gpa, .zenity, .{ .exited = 0 }, "/home/taro/out\n", "");
    defer gpa.free(sel.selected);
    try std.testing.expectEqualStrings("/home/taro/out", sel.selected);

    try expectOutcome("cancelled", try interpretRun(gpa, .zenity, .{ .exited = 0 }, "\n", ""));
    try expectOutcome("cancelled", try interpretRun(gpa, .kdialog, .{ .exited = 1 }, "", ""));
    try expectOutcome("failed", try interpretRun(gpa, .zenity, .{ .exited = 255 }, "", ""));
    try expectOutcome("failed", try interpretRun(gpa, .zenity, .{ .exited = 1 }, "", "cannot open display: "));
    try expectOutcome("cancelled", try interpretRun(gpa, .osascript, .{ .exited = 1 }, "", "execution error: User canceled. (-128)"));
    try expectOutcome("failed", try interpretRun(gpa, .osascript, .{ .exited = 1 }, "", "syntax error: (-2741)"));
    try expectOutcome("failed", try interpretRun(gpa, .zenity, .{ .unknown = 7 }, "", ""));
}

test "parseOpenFileNameBuffer expands multi-select into full paths" {
    const gpa = std.testing.allocator;

    const multi = try utf8ToUtf16AllocZ(gpa, "C:\\データ\x00a.vtk\x00b.vtu\x00\x00garbage");
    defer gpa.free(multi);
    var many: Result = .{ .selected = try parseOpenFileNameBuffer(gpa, multi) };
    defer many.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 2), many.selected.len);
    try std.testing.expectEqualStrings("C:\\データ\\a.vtk", many.selected[0]);
    try std.testing.expectEqualStrings("C:\\データ\\b.vtu", many.selected[1]);

    const root = try utf8ToUtf16AllocZ(gpa, "C:\\\x00x.csv\x00y.csv\x00");
    defer gpa.free(root);
    var at_root: Result = .{ .selected = try parseOpenFileNameBuffer(gpa, root) };
    defer at_root.deinit(gpa);
    try std.testing.expectEqualStrings("C:\\x.csv", at_root.selected[0]);

    const single = try utf8ToUtf16AllocZ(gpa, "C:\\data\\run.tar.gz\x00");
    defer gpa.free(single);
    var one: Result = .{ .selected = try parseOpenFileNameBuffer(gpa, single) };
    defer one.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 1), one.selected.len);
    try std.testing.expectEqualStrings("C:\\data\\run.tar.gz", one.selected[0]);

    const empty = try parseOpenFileNameBuffer(gpa, &.{ 0, 0 });
    defer gpa.free(empty);
    try std.testing.expectEqual(@as(usize, 0), empty.len);
}

test "singleSelection wraps one owned path" {
    const gpa = std.testing.allocator;
    var r = try singleSelection(gpa, try gpa.dupe(u8, "/home/taro/out"));
    defer r.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 1), r.selected.len);
    try std.testing.expectEqualStrings("/home/taro/out", r.selected[0]);
}

test "openFileFailureResult maps CommDlgExtendedError codes (FR-009)" {
    try std.testing.expectEqual(std.meta.Tag(Result).cancelled, std.meta.activeTag(openFileFailureResult(0).?));
    // FNERR_BUFFERTOOSMALL: too many files picked, never a silent cancel.
    try std.testing.expectEqual(std.meta.Tag(Result).too_many, std.meta.activeTag(openFileFailureResult(0x3003).?));
    // Other errors (e.g. CDERR_INITIALIZATION): the dialog could not run, use the fallback.
    try std.testing.expect(openFileFailureResult(0x0002) == null);

    var r: Result = .too_many;
    r.deinit(std.testing.allocator);
    try std.testing.expectEqual(std.meta.Tag(Result).cancelled, std.meta.activeTag(r));
}

fn expectGuid(comptime expected: []const u8, guid: win32_com.GUID) !void {
    var buf: [38]u8 = undefined;
    const d = guid.data4;
    const text = try std.fmt.bufPrint(
        &buf,
        "{{{X:0>8}-{X:0>4}-{X:0>4}-{X:0>2}{X:0>2}-{X:0>2}{X:0>2}{X:0>2}{X:0>2}{X:0>2}{X:0>2}}}",
        .{ guid.data1, guid.data2, guid.data3, d[0], d[1], d[2], d[3], d[4], d[5], d[6], d[7] },
    );
    try std.testing.expectEqualStrings(expected, text);
}

test "IFileOpenDialog / IShellItem vtables and GUIDs match shobjidl_core.h (FR-006)" {
    const dialog_vtbl = win32_com.IFileOpenDialog.Vtbl;
    const item_vtbl = win32_com.IShellItem.Vtbl;
    try std.testing.expectEqual(29, @typeInfo(dialog_vtbl).@"struct".field_names.len);
    try std.testing.expectEqual(29 * @sizeOf(usize), @sizeOf(dialog_vtbl));
    try std.testing.expectEqual(8, @typeInfo(item_vtbl).@"struct".field_names.len);
    try std.testing.expectEqual(8 * @sizeOf(usize), @sizeOf(item_vtbl));
    // Slots this file calls, counted from the start of the vtable.
    try std.testing.expectEqual(2 * @sizeOf(usize), @offsetOf(dialog_vtbl, "Release"));
    try std.testing.expectEqual(3 * @sizeOf(usize), @offsetOf(dialog_vtbl, "Show"));
    try std.testing.expectEqual(9 * @sizeOf(usize), @offsetOf(dialog_vtbl, "SetOptions"));
    try std.testing.expectEqual(10 * @sizeOf(usize), @offsetOf(dialog_vtbl, "GetOptions"));
    try std.testing.expectEqual(12 * @sizeOf(usize), @offsetOf(dialog_vtbl, "SetFolder"));
    try std.testing.expectEqual(17 * @sizeOf(usize), @offsetOf(dialog_vtbl, "SetTitle"));
    try std.testing.expectEqual(20 * @sizeOf(usize), @offsetOf(dialog_vtbl, "GetResult"));
    try std.testing.expectEqual(2 * @sizeOf(usize), @offsetOf(item_vtbl, "Release"));
    try std.testing.expectEqual(5 * @sizeOf(usize), @offsetOf(item_vtbl, "GetDisplayName"));

    try expectGuid("{DC1C5A9C-E88A-4DDE-A5A1-60F82A20AEF7}", win32_com.CLSID_FileOpenDialog);
    try expectGuid("{D57C7288-D4AD-4768-BE02-9D969532D960}", win32_com.IID_IFileOpenDialog);
    try expectGuid("{43826D1E-E718-42EE-BC55-A1E261C37BFE}", win32_com.IID_IShellItem);
    try std.testing.expectEqual(16, @sizeOf(win32_com.GUID));

    try std.testing.expectEqual(@as(u32, 0x800704C7), @as(u32, @bitCast(win32_com.HRESULT_CANCELLED)));
}
