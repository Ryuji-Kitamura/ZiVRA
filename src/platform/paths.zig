//! OS shortcut folder resolution for the in-app file picker (FR-010, FR-014).
//!
//! Resolves home / Downloads / current folders and, on Linux running under
//! WSL (WSLg), auto-detects the Windows side Downloads folder at
//! `/mnt/c/Users/<user>/Downloads`. Every returned path is verified to exist.
//!
//! The core (`collectShortcuts`, `findWslDownloads`) takes explicit inputs so
//! it stays testable; `inputsFromEnviron` builds those inputs from the
//! process environment (`std.process.Init.environ_map`).

const std = @import("std");
const builtin = @import("builtin");

const native_os = builtin.os.tag;

/// One picker shortcut button.
pub const ShortcutDir = struct {
    /// Label shown on the picker (e.g. "ホーム", "ダウンロード").
    label_jp: []const u8,
    /// Absolute path that existed when the list was built. Owned by the
    /// enclosing `ShortcutList`.
    abs_path: []const u8,
};

/// Owned list returned by `collectShortcuts`.
pub const ShortcutList = struct {
    items: []ShortcutDir,

    pub fn deinit(self: *ShortcutList, gpa: std.mem.Allocator) void {
        for (self.items) |item| gpa.free(item.abs_path);
        gpa.free(self.items);
        self.items = &.{};
    }
};

/// Inputs for `collectShortcuts`. All slices are borrowed.
pub const ShortcutInputs = struct {
    /// Home folder (`HOME` on POSIX, `USERPROFILE` on Windows).
    home: ?[]const u8 = null,
    /// Login name, tried first as the Windows user name under WSL.
    user: ?[]const u8 = null,
    /// Absolute current working directory, shown as "カレント".
    cwd: ?[]const u8 = null,
    /// Windows users root as seen from WSL (normally `/mnt/c/Users`).
    /// `null` outside WSL.
    wsl_users_root: ?[]const u8 = null,
};

/// Default Windows users root as mounted inside WSL.
pub const default_wsl_users_root = "/mnt/c/Users";

pub const label_home = "ホーム";
pub const label_downloads = "ダウンロード";
pub const label_windows_downloads = "Windows ダウンロード";
pub const label_cwd = "カレント";

/// Folder names tried under the home folder for Downloads. Japanese Linux
/// desktops often create `~/ダウンロード` through xdg-user-dirs.
const downloads_names = [_][]const u8{ "Downloads", "ダウンロード" };

/// Entries under `C:\Users` that never belong to a real user.
const wsl_skip_names = [_][]const u8{
    "Public",
    "Default",
    "Default User",
    "All Users",
    "defaultuser0",
    "WsiAccount",
    "desktop.ini",
};

/// Builds `ShortcutInputs` from the process environment. WSL detection reads
/// `/proc/version` on Linux only. The returned slices borrow from `env`.
/// `cwd` is left `null`; set it if the caller knows the absolute cwd.
pub fn inputsFromEnviron(
    io: std.Io,
    gpa: std.mem.Allocator,
    env: *const std.process.Environ.Map,
) ShortcutInputs {
    const home_key = if (native_os == .windows) "USERPROFILE" else "HOME";
    return .{
        .home = nonEmpty(env.get(home_key)),
        .user = nonEmpty(env.get("USER")) orelse
            nonEmpty(env.get("USERNAME")) orelse
            nonEmpty(env.get("LOGNAME")),
        .wsl_users_root = if (native_os == .linux and isWsl(io, gpa))
            default_wsl_users_root
        else
            null,
    };
}

/// Returns true when running on Linux under WSL: `/proc/version` mentions
/// `microsoft` or `WSL`, or `/mnt/c/Users` exists.
pub fn isWsl(io: std.Io, gpa: std.mem.Allocator) bool {
    if (native_os != .linux) return false;
    if (readSmallFile(io, gpa, "/proc/version")) |content| {
        defer gpa.free(content);
        if (procVersionIndicatesWsl(content)) return true;
    }
    return dirExists(io, default_wsl_users_root);
}

/// Pure check of a `/proc/version` line for WSL markers (case-insensitive).
pub fn procVersionIndicatesWsl(content: []const u8) bool {
    return containsIgnoreCase(content, "microsoft") or containsIgnoreCase(content, "wsl");
}

fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len > haystack.len) return false;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i..][0..needle.len], needle)) return true;
    }
    return false;
}

/// Finds `<users_root>/<user>/Downloads`. When `user` is null or that folder
/// is missing (Windows and Linux user names may differ), scans `users_root`
/// and returns the alphabetically first real user that has a Downloads
/// folder. Returns `null` when nothing is found. Caller owns the result.
pub fn findWslDownloads(
    io: std.Io,
    gpa: std.mem.Allocator,
    users_root: []const u8,
    user: ?[]const u8,
) error{OutOfMemory}!?[]u8 {
    if (user) |name| {
        if (!isSkippedWslUser(name)) {
            const candidate = try std.fs.path.join(gpa, &.{ users_root, name, "Downloads" });
            if (dirExists(io, candidate)) return candidate;
            gpa.free(candidate);
        }
    }

    var root = std.Io.Dir.openDirAbsolute(io, users_root, .{ .iterate = true }) catch return null;
    defer root.close(io);

    var dir_buf: [std.Io.Dir.Reader.min_buffer_len]u8 align(@alignOf(usize)) = undefined;
    var reader: std.Io.Dir.Reader = .init(root, &dir_buf);

    var best: ?[]u8 = null;
    var best_name: ?[]u8 = null;
    defer if (best_name) |n| gpa.free(n);
    errdefer if (best) |p| gpa.free(p);

    while (reader.next(io) catch null) |ent| {
        if (ent.name.len == 0 or ent.name[0] == '.') continue;
        if (isSkippedWslUser(ent.name)) continue;
        if (best_name) |n| {
            if (std.mem.order(u8, ent.name, n) != .lt) continue;
        }

        const candidate = try std.fs.path.join(gpa, &.{ users_root, ent.name, "Downloads" });
        if (!dirExists(io, candidate)) {
            gpa.free(candidate);
            continue;
        }
        const name_copy = gpa.dupe(u8, ent.name) catch |err| {
            gpa.free(candidate);
            return err;
        };
        if (best) |p| gpa.free(p);
        if (best_name) |n| gpa.free(n);
        best = candidate;
        best_name = name_copy;
    }
    return best;
}

/// Builds the picker shortcut bar in display order: home, Downloads,
/// Windows Downloads (WSL only), current folder. Missing folders and
/// duplicate paths are skipped.
pub fn collectShortcuts(
    io: std.Io,
    gpa: std.mem.Allocator,
    inputs: ShortcutInputs,
) error{OutOfMemory}!ShortcutList {
    var list: std.ArrayList(ShortcutDir) = .empty;
    errdefer {
        for (list.items) |item| gpa.free(item.abs_path);
        list.deinit(gpa);
    }

    if (inputs.home) |home| {
        if (dirExists(io, home)) {
            try appendUnique(gpa, &list, label_home, try gpa.dupe(u8, home));
        }
        for (downloads_names) |name| {
            const p = try std.fs.path.join(gpa, &.{ home, name });
            if (dirExists(io, p)) {
                try appendUnique(gpa, &list, label_downloads, p);
                break;
            }
            gpa.free(p);
        }
    }

    if (inputs.wsl_users_root) |root| {
        if (try findWslDownloads(io, gpa, root, inputs.user)) |p| {
            try appendUnique(gpa, &list, label_windows_downloads, p);
        }
    }

    if (inputs.cwd) |cwd| {
        if (dirExists(io, cwd)) {
            try appendUnique(gpa, &list, label_cwd, try gpa.dupe(u8, cwd));
        }
    }

    return .{ .items = try list.toOwnedSlice(gpa) };
}

/// Returns true if `abs_path` is absolute and names an existing directory.
pub fn dirExists(io: std.Io, abs_path: []const u8) bool {
    if (!std.fs.path.isAbsolute(abs_path)) return false;
    var dir = std.Io.Dir.openDirAbsolute(io, abs_path, .{}) catch return false;
    dir.close(io);
    return true;
}

/// Appends `owned_path` (ownership transferred) unless an entry with the same
/// path already exists, in which case it is freed.
fn appendUnique(
    gpa: std.mem.Allocator,
    list: *std.ArrayList(ShortcutDir),
    label: []const u8,
    owned_path: []u8,
) error{OutOfMemory}!void {
    for (list.items) |item| {
        if (std.mem.eql(u8, item.abs_path, owned_path)) {
            gpa.free(owned_path);
            return;
        }
    }
    list.append(gpa, .{ .label_jp = label, .abs_path = owned_path }) catch |err| {
        gpa.free(owned_path);
        return err;
    };
}

fn isSkippedWslUser(name: []const u8) bool {
    for (wsl_skip_names) |skip| {
        if (std.ascii.eqlIgnoreCase(name, skip)) return true;
    }
    return false;
}

fn nonEmpty(value: ?[]const u8) ?[]const u8 {
    const v = value orelse return null;
    return if (v.len == 0) null else v;
}

/// Reads a small (pseudo-)file such as `/proc/version`, whose stat size is 0.
fn readSmallFile(io: std.Io, gpa: std.mem.Allocator, abs_path: []const u8) ?[]u8 {
    const f = std.Io.Dir.openFileAbsolute(io, abs_path, .{}) catch return null;
    defer f.close(io);
    var buf: [1024]u8 = undefined;
    var r = f.reader(io, &buf);
    return r.interface.allocRemaining(gpa, .limited(16 * 1024)) catch null;
}

// ---------------------------------------------------------------------------
// Dataset / archive file name classification (FR-001)
// ---------------------------------------------------------------------------

/// Plain dataset extensions that may also appear gzip-compressed (`<ext>.gz`).
pub const dataset_extensions = [_][]const u8{ ".vtk", ".vtu", ".vtp", ".vti", ".vts", ".vtr", ".csv" };

/// Returns true if `name` ends with `ext` (ASCII case-insensitive).
pub fn hasExtensionIgnoreCase(name: []const u8, ext: []const u8) bool {
    if (name.len < ext.len) return false;
    return std.ascii.eqlIgnoreCase(name[name.len - ext.len ..], ext);
}

/// Returns `name` without a trailing `.gz` (case-insensitive), or `name` unchanged.
pub fn stripGzExtension(name: []const u8) []const u8 {
    if (!hasExtensionIgnoreCase(name, ".gz")) return name;
    return name[0 .. name.len - ".gz".len];
}

/// Returns true for TAR archives: `.tar`, `.tar.gz`, `.tgz`.
pub fn isTarFileName(name: []const u8) bool {
    return hasExtensionIgnoreCase(name, ".tar") or
        hasExtensionIgnoreCase(name, ".tar.gz") or
        hasExtensionIgnoreCase(name, ".tgz");
}

/// Returns true for multi-step archives: `.zip`, `.tar`, `.tar.gz`, `.tgz`.
pub fn isArchiveFileName(name: []const u8) bool {
    return hasExtensionIgnoreCase(name, ".zip") or isTarFileName(name);
}

/// Returns true for a single gzip-compressed dataset such as `.vtk.gz` or `.csv.gz`.
pub fn isGzDatasetFileName(name: []const u8) bool {
    if (!hasExtensionIgnoreCase(name, ".gz")) return false;
    const inner = stripGzExtension(name);
    for (dataset_extensions) |ext| {
        if (hasExtensionIgnoreCase(inner, ext)) return true;
    }
    return false;
}

/// Returns true for dataset files that open as steps: plain (`.vtk`, `.vtu`, `.vtp`,
/// `.vti`, `.vts`, `.vtr`, `.csv`), gzip-compressed (`.vtk.gz`, ...), and `.pvd`.
pub fn isDatasetFileName(name: []const u8) bool {
    for (dataset_extensions) |ext| {
        if (hasExtensionIgnoreCase(name, ext)) return true;
    }
    return hasExtensionIgnoreCase(name, ".pvd") or isGzDatasetFileName(name);
}

/// Returns true for every file `DatasetSequence.open` accepts: datasets, archives,
/// and any `.gz` (inspected by magic bytes after opening).
pub fn isOpenableFileName(name: []const u8) bool {
    return isDatasetFileName(name) or isArchiveFileName(name) or hasExtensionIgnoreCase(name, ".gz");
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

test "dataset and archive file name helpers" {
    try std.testing.expect(isTarFileName("run.tar"));
    try std.testing.expect(isTarFileName("rbc_vtk.TAR.GZ"));
    try std.testing.expect(isTarFileName("run.tgz"));
    try std.testing.expect(!isTarFileName("flow.vtk.gz"));

    try std.testing.expect(isArchiveFileName("sim.zip"));
    try std.testing.expect(isArchiveFileName("sim.tgz"));
    try std.testing.expect(!isArchiveFileName("sim.vtk"));

    for ([_][]const u8{ "a.vtk.gz", "a.vtu.gz", "a.vtp.gz", "a.vti.gz", "a.vts.gz", "a.VTR.GZ", "a.csv.gz" }) |name| {
        try std.testing.expect(isGzDatasetFileName(name));
        try std.testing.expect(isDatasetFileName(name));
        try std.testing.expect(isOpenableFileName(name));
    }
    try std.testing.expect(!isGzDatasetFileName("run.tar.gz"));
    try std.testing.expect(!isGzDatasetFileName("a.vtk"));

    try std.testing.expect(isDatasetFileName("step_1.vtk"));
    try std.testing.expect(isDatasetFileName("run.pvd"));
    try std.testing.expect(!isDatasetFileName("run.tar.gz"));
    try std.testing.expect(!isDatasetFileName("readme.txt"));

    try std.testing.expect(isOpenableFileName("run.tar.gz"));
    try std.testing.expect(isOpenableFileName("blob.gz"));
    try std.testing.expect(!isOpenableFileName("readme.txt"));

    try std.testing.expectEqualStrings("flow.vtk", stripGzExtension("flow.vtk.GZ"));
    try std.testing.expectEqualStrings("flow.vtk", stripGzExtension("flow.vtk"));
}

fn tmpAbsPath(io: std.Io, tmp: std.testing.TmpDir, sub_path: []const u8, buf: []u8) ![]const u8 {
    const dir_len = try tmp.dir.realPath(io, buf);
    if (sub_path.len == 0) return buf[0..dir_len];
    const rest = try std.fmt.bufPrint(buf[dir_len..], "{s}{s}", .{ std.fs.path.sep_str, sub_path });
    return buf[0 .. dir_len + rest.len];
}

test "procVersionIndicatesWsl detects WSL kernels" {
    try std.testing.expect(procVersionIndicatesWsl("Linux version 6.18.58.1-microsoft-standard-WSL2 (gcc)"));
    try std.testing.expect(procVersionIndicatesWsl("Linux version 4.4.0-19041-Microsoft"));
    try std.testing.expect(!procVersionIndicatesWsl("Linux version 6.8.0-45-generic (buildd@lcy02)"));
}

test "findWslDownloads prefers the matching user" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDirPath(io, "Users/alice/Downloads");
    try tmp.dir.createDirPath(io, "Users/bob/Downloads");

    var root_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const root = try tmpAbsPath(io, tmp, "Users", &root_buf);

    const found = (try findWslDownloads(io, gpa, root, "bob")).?;
    defer gpa.free(found);
    try std.testing.expect(std.mem.endsWith(u8, found, "bob" ++ std.fs.path.sep_str ++ "Downloads"));
}

test "findWslDownloads scans users when the login name differs" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDirPath(io, "Users/Public/Downloads");
    try tmp.dir.createDirPath(io, "Users/Default/Downloads");
    try tmp.dir.createDirPath(io, "Users/zed/Downloads");
    try tmp.dir.createDirPath(io, "Users/Taro/Downloads");
    try tmp.dir.createDirPath(io, "Users/nodownloads");

    var root_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const root = try tmpAbsPath(io, tmp, "Users", &root_buf);

    const found = (try findWslDownloads(io, gpa, root, "linuxuser")).?;
    defer gpa.free(found);
    try std.testing.expect(std.mem.endsWith(u8, found, "Taro" ++ std.fs.path.sep_str ++ "Downloads"));
}

test "findWslDownloads returns null when no user has Downloads" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDirPath(io, "Users/Public/Downloads");

    var root_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const root = try tmpAbsPath(io, tmp, "Users", &root_buf);

    try std.testing.expectEqual(@as(?[]u8, null), try findWslDownloads(io, gpa, root, null));
}

test "collectShortcuts lists home, Downloads, Windows Downloads and cwd" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDirPath(io, "home/Downloads");
    try tmp.dir.createDirPath(io, "Users/taro/Downloads");
    try tmp.dir.createDirPath(io, "work");

    var home_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var root_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var cwd_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const home = try tmpAbsPath(io, tmp, "home", &home_buf);
    const root = try tmpAbsPath(io, tmp, "Users", &root_buf);
    const cwd = try tmpAbsPath(io, tmp, "work", &cwd_buf);

    var list = try collectShortcuts(io, gpa, .{
        .home = home,
        .user = "taro",
        .cwd = cwd,
        .wsl_users_root = root,
    });
    defer list.deinit(gpa);

    try std.testing.expectEqual(@as(usize, 4), list.items.len);
    try std.testing.expectEqualStrings(label_home, list.items[0].label_jp);
    try std.testing.expectEqualStrings(home, list.items[0].abs_path);
    try std.testing.expectEqualStrings(label_downloads, list.items[1].label_jp);
    try std.testing.expectEqualStrings(label_windows_downloads, list.items[2].label_jp);
    try std.testing.expectEqualStrings(label_cwd, list.items[3].label_jp);
    try std.testing.expectEqualStrings(cwd, list.items[3].abs_path);
}

test "collectShortcuts skips missing folders and duplicates outside WSL" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDirPath(io, "home");

    var home_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const home = try tmpAbsPath(io, tmp, "home", &home_buf);

    var list = try collectShortcuts(io, gpa, .{ .home = home, .cwd = home });
    defer list.deinit(gpa);

    try std.testing.expectEqual(@as(usize, 1), list.items.len);
    try std.testing.expectEqualStrings(label_home, list.items[0].label_jp);
}

test "inputsFromEnviron reads home and user" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var env = std.process.Environ.Map.init(gpa);
    defer env.deinit();

    const home_key = if (native_os == .windows) "USERPROFILE" else "HOME";
    try env.put(home_key, "/home/taro");
    try env.put("USER", "");
    try env.put("USERNAME", "taro");

    const inputs = inputsFromEnviron(io, gpa, &env);
    try std.testing.expectEqualStrings("/home/taro", inputs.home.?);
    try std.testing.expectEqualStrings("taro", inputs.user.?);
    try std.testing.expectEqual(@as(?[]const u8, null), inputs.cwd);
}
