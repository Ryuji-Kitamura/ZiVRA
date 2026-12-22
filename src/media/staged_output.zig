//! Writing an export under a temporary name next to its output (026).
//!
//! An export writes into `.<name>.zvr-tmp` in the folder of its output and
//! renames it to the output only when it succeeds (`Staged.commit`). When it
//! fails, the temporary file or folder is removed (`Staged.discard`), so the
//! output and anything that was there before stay as they were
//! (`specs/026-export-failure-fixes/data-model.md` 1-3). An output that
//! already exists and is neither a file nor a folder (`/dev/null`, a named
//! pipe, `NUL` on Windows) is written directly (`Mode.direct`).
//!
//! Each staged export also leaves a note (`pending_exports/<pid>-<n>`, holding
//! the temporary path) in the per-user config folder while it runs. When a
//! process is killed, the note stays, and the next start removes what it names
//! (`cleanupJournal`, `data-model.md` 5).

const std = @import("std");
const builtin = @import("builtin");
const export_config = @import("export_config");

const WriteFailure = export_config.WriteFailure;
const recordedWriteError = export_config.recordedWriteError;


/// Ends every temporary name; `cleanupJournal` removes nothing else.
pub const temp_suffix = ".zvr-tmp";

/// Folder of the notes, under the per-user config folder.
pub const journal_dir_name = "pending_exports";

/// What an export writes.
pub const Kind = enum {
    /// One file (a video, GIF, APNG, SVG, or a still image).
    file,
    /// A folder of images (PNG sequence).
    dir,
};

/// Where an export writes (`data-model.md` 1 `mode`).
pub const Mode = enum {
    /// Under the temporary name, renamed to the output on success.
    staged,
    /// Straight into the output, which is not a file or a folder.
    direct,
};

/// `.<name>.zvr-tmp` in the folder of `final_path` (`research.md` R2). A
/// trailing separator (`out_frames/`) is ignored.
pub fn tempPathAlloc(gpa: std.mem.Allocator, final_path: []const u8) ![]u8 {
    const trimmed = trimTrailingSeparators(final_path);
    const base = std.fs.path.basename(trimmed);
    const name = try std.mem.concat(gpa, u8, &.{ ".", base, temp_suffix });
    const parent = std.fs.path.dirname(trimmed) orelse return name;
    defer gpa.free(name);
    return std.fs.path.join(gpa, &.{ parent, name });
}

fn trimTrailingSeparators(path: []const u8) []const u8 {
    var end = path.len;
    while (end > 1 and std.fs.path.isSep(path[end - 1])) end -= 1;
    return path[0..end];
}

/// `NUL`, `CON`, `PRN`, `AUX`, `COM1`-`COM9`, `LPT1`-`LPT9` (any case, with or
/// without an extension): Windows devices, not files.
pub fn isWindowsDeviceName(path: []const u8) bool {
    const base = std.fs.path.basenameWindows(trimTrailingSeparators(path));
    const stem = if (std.mem.indexOfScalar(u8, base, '.')) |i| base[0..i] else base;
    const plain = [_][]const u8{ "nul", "con", "prn", "aux" };
    for (plain) |p| if (std.ascii.eqlIgnoreCase(stem, p)) return true;
    if (stem.len == 4 and stem[3] >= '1' and stem[3] <= '9') {
        if (std.ascii.eqlIgnoreCase(stem[0..3], "com") or std.ascii.eqlIgnoreCase(stem[0..3], "lpt")) return true;
    }
    return false;
}

/// `staged` unless `final_path` already exists and is neither a file nor a
/// folder (a device, a pipe, a socket, or a symbolic link, which is written
/// through as before), or names a Windows device.
pub fn modeFor(io: std.Io, final_path: []const u8) Mode {
    if (builtin.os.tag == .windows and isWindowsDeviceName(final_path)) return .direct;
    const st = std.Io.Dir.cwd().statFile(io, trimTrailingSeparators(final_path), .{ .follow_symlinks = false }) catch return .staged;
    return switch (st.kind) {
        .file, .directory => .staged,
        else => .direct,
    };
}

fn isDir(io: std.Io, path: []const u8) bool {
    const st = std.Io.Dir.cwd().statFile(io, trimTrailingSeparators(path), .{}) catch return false;
    return st.kind == .directory;
}

/// Removes `path` (a file or a folder with its contents). A missing path is
/// not an error; any other failure is logged and ignored (`data-model.md` 2).
pub fn removeQuietly(io: std.Io, path: []const u8) void {
    // `deleteTree` treats a missing path as done.
    std.Io.Dir.cwd().deleteTree(io, path) catch |err|
        std.log.warn("export: could not remove the temporary output {s} ({s})", .{ path, @errorName(err) });
}

/// One export's output place (`data-model.md` 1).
pub const Staged = struct {
    io: std.Io,
    gpa: std.mem.Allocator,
    kind: Kind,
    mode: Mode,
    /// Borrowed: the output the user asked for.
    final_path: []const u8,
    /// Owned, `null` when `mode == .direct`.
    temp_path: ?[]u8 = null,
    /// Owned note in the journal folder, `null` when none was written.
    journal_path: ?[]u8 = null,

    /// Chooses the place for `final_path`. When staged: an existing file of
    /// that name must be writable (as before, the export fails with its EXP-020
    /// sentence, recorded in `failure`); what an earlier run left under the
    /// temporary name is removed; and a note is written in the journal folder
    /// (`setJournalDir`) when one is set.
    pub fn begin(io: std.Io, gpa: std.mem.Allocator, final_path: []const u8, kind: Kind, failure: ?*WriteFailure) !Staged {
        var self = Staged{ .io = io, .gpa = gpa, .kind = kind, .mode = modeFor(io, final_path), .final_path = final_path };
        if (self.mode == .direct) return self;
        if (kind == .file) try checkExistingFileWritable(io, final_path, failure);
        const temp = try tempPathAlloc(gpa, final_path);
        errdefer gpa.free(temp);
        removeQuietly(io, temp);
        self.temp_path = temp;
        self.journal_path = writeJournalNote(io, gpa, temp);
        return self;
    }

    /// Where the writer writes: the temporary path, or the output when direct.
    pub fn path(self: *const Staged) []const u8 {
        return self.temp_path orelse self.final_path;
    }

    /// Renames what was written to the output (`data-model.md` 3). A file
    /// replaces an existing output. A folder becomes the output when there is
    /// none; otherwise its images are moved into the existing folder one by
    /// one. On failure, what is left under the temporary name is removed and
    /// the error is recorded in `failure` with the output path.
    pub fn commit(self: *Staged, failure: ?*WriteFailure) !void {
        const temp = self.temp_path orelse return;
        const cwd = std.Io.Dir.cwd();
        const final = trimTrailingSeparators(self.final_path);
        if (self.kind == .dir and isDir(self.io, final)) {
            moveEntries(self.io, temp, final) catch |err| {
                self.discard();
                return recordedWriteError(failure, self.final_path, err);
            };
            cwd.deleteDir(self.io, temp) catch |err| std.log.warn("export: could not remove the temporary folder {s} ({s})", .{ temp, @errorName(err) });
            return;
        }
        std.Io.Dir.rename(cwd, temp, cwd, final, self.io) catch |err| {
            self.discard();
            return recordedWriteError(failure, self.final_path, err);
        };
    }

    /// Removes what was written under the temporary name (`data-model.md` 2).
    /// Does nothing when direct.
    pub fn discard(self: *Staged) void {
        if (self.temp_path) |temp| removeQuietly(self.io, temp);
    }

    /// When `failure` names the temporary path (or a file in the temporary
    /// folder), names the output instead (`research.md` R4).
    pub fn rewriteFailure(self: *const Staged, failure: ?*WriteFailure) void {
        const f = failure orelse return;
        const temp = self.temp_path orelse return;
        if (!f.recorded) return;
        const recorded = f.path();
        if (!std.mem.startsWith(u8, recorded, temp)) return;
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        const rest = recorded[temp.len..];
        const final = trimTrailingSeparators(self.final_path);
        if (final.len + rest.len > buf.len) return;
        @memcpy(buf[0..final.len], final);
        @memcpy(buf[final.len..][0..rest.len], rest);
        const len = final.len + rest.len;
        @memcpy(f.path_buf[0..len], buf[0..len]);
        f.path_len = len;
    }

    /// Removes the note and frees the paths. Call after `commit` or `discard`.
    pub fn deinit(self: *Staged) void {
        if (self.journal_path) |j| {
            std.Io.Dir.cwd().deleteFile(self.io, j) catch |err| switch (err) {
                error.FileNotFound => {},
                else => std.log.warn("export: could not remove the note {s} ({s})", .{ j, @errorName(err) }),
            };
            self.gpa.free(j);
        }
        if (self.temp_path) |t| self.gpa.free(t);
        self.* = undefined;
    }
};

/// An existing output file must stay writable for an export to replace it, as
/// when the export wrote it directly. A missing file is fine.
fn checkExistingFileWritable(io: std.Io, final_path: []const u8, failure: ?*WriteFailure) !void {
    const st = std.Io.Dir.cwd().statFile(io, final_path, .{}) catch return;
    if (st.kind != .file) return;
    const file = std.Io.Dir.cwd().openFile(io, final_path, .{ .mode = .write_only }) catch |err| return recordedWriteError(failure, final_path, err);
    file.close(io);
}

fn moveEntries(io: std.Io, from: []const u8, to: []const u8) !void {
    const cwd = std.Io.Dir.cwd();
    var src = try cwd.openDir(io, from, .{ .iterate = true });
    defer src.close(io);
    var dst = try cwd.openDir(io, to, .{});
    defer dst.close(io);
    var it = src.iterate();
    while (try it.next(io)) |entry| {
        try std.Io.Dir.rename(src, entry.name, dst, entry.name, io);
    }
}

// --- Journal of running exports (`research.md` R12) ---

var journal_dir: ?[]const u8 = null;
var journal_seq = std.atomic.Value(u32).init(0);

/// Sets the journal folder for this process (borrowed; it must outlive every
/// export). `null` (the default, and in tests) writes no notes.
pub fn setJournalDir(dir: ?[]const u8) void {
    journal_dir = dir;
}

/// `<config folder>/ZiVRA/pending_exports`, next to `last_export_dir`, or
/// `null` when no config folder is known.
pub fn journalDirAlloc(gpa: std.mem.Allocator, os: @TypeOf(builtin.os.tag), inputs: export_config.ConfigDirInputs) !?[]u8 {
    const state = (try export_config.lastExportDirStatePathAlloc(gpa, os, inputs)) orelse return null;
    defer gpa.free(state);
    const parent = std.fs.path.dirname(state) orelse return null;
    return try std.fs.path.join(gpa, &.{ parent, journal_dir_name });
}

fn writeJournalNote(io: std.Io, gpa: std.mem.Allocator, temp_path: []const u8) ?[]u8 {
    const dir = journal_dir orelse return null;
    return writeJournalNoteIn(io, gpa, dir, temp_path, currentPid()) catch |err| {
        std.log.warn("export: could not write the note in {s} ({s})", .{ dir, @errorName(err) });
        return null;
    };
}

/// Writes `<dir>/<pid>-<n>` holding the absolute `temp_path`; returns its path.
pub fn writeJournalNoteIn(io: std.Io, gpa: std.mem.Allocator, dir: []const u8, temp_path: []const u8, pid: u64) ![]u8 {
    const abs = try export_config.absolutePathAlloc(io, gpa, temp_path);
    defer gpa.free(abs);
    try std.Io.Dir.cwd().createDirPath(io, dir);
    var name_buf: [48]u8 = undefined;
    const name = try std.fmt.bufPrint(&name_buf, "{d}-{d}", .{ pid, journal_seq.fetchAdd(1, .monotonic) });
    const note = try std.fs.path.join(gpa, &.{ dir, name });
    errdefer gpa.free(note);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = note, .data = abs });
    return note;
}

/// For every note in `dir` whose process is no longer running, removes the
/// temporary file or folder it names (only a path ending in `.zvr-tmp`) and
/// the note (`data-model.md` 5). Notes of running processes stay. Failures are
/// logged and skipped; nothing is returned, so start-up goes on.
pub fn cleanupJournal(io: std.Io, gpa: std.mem.Allocator, dir: []const u8) void {
    cleanupJournalWith(io, gpa, dir, isProcessRunning);
}

pub fn cleanupJournalWith(io: std.Io, gpa: std.mem.Allocator, dir: []const u8, running: *const fn (u64) bool) void {
    const cwd = std.Io.Dir.cwd();
    var d = cwd.openDir(io, dir, .{ .iterate = true }) catch return;
    defer d.close(io);
    var it = d.iterate();
    while (true) {
        const entry = (it.next(io) catch |err| {
            std.log.warn("export: could not read the notes in {s} ({s})", .{ dir, @errorName(err) });
            return;
        }) orelse break;
        if (entry.kind != .file) continue;
        const dash = std.mem.indexOfScalar(u8, entry.name, '-') orelse continue;
        const pid = std.fmt.parseInt(u64, entry.name[0..dash], 10) catch continue;
        if (running(pid)) continue;
        const target = d.readFileAlloc(io, entry.name, gpa, .limited(std.fs.max_path_bytes)) catch |err| {
            std.log.warn("export: could not read the note {s} ({s})", .{ entry.name, @errorName(err) });
            continue;
        };
        defer gpa.free(target);
        if (std.mem.endsWith(u8, target, temp_suffix) and std.fs.path.isAbsolute(target)) removeQuietly(io, target);
        d.deleteFile(io, entry.name) catch |err| std.log.warn("export: could not remove the note {s} ({s})", .{ entry.name, @errorName(err) });
    }
}

fn currentPid() u64 {
    return switch (builtin.os.tag) {
        .windows => std.os.windows.GetCurrentProcessId(),
        else => @intCast(std.c.getpid()),
    };
}

const win = struct {
    const DWORD = u32;
    const BOOL = i32;
    const HANDLE = *anyopaque;
    const PROCESS_QUERY_LIMITED_INFORMATION: DWORD = 0x1000;
    const STILL_ACTIVE: DWORD = 259;
    const ERROR_INVALID_PARAMETER: DWORD = 87;
    extern "kernel32" fn OpenProcess(access: DWORD, inherit: BOOL, pid: DWORD) callconv(.c) ?HANDLE;
    extern "kernel32" fn GetExitCodeProcess(process: HANDLE, code: *DWORD) callconv(.c) BOOL;
    extern "kernel32" fn CloseHandle(handle: HANDLE) callconv(.c) BOOL;
    extern "kernel32" fn GetLastError() callconv(.c) DWORD;
};

/// Whether a process with this id is running. When it cannot be told (no
/// permission to look), it counts as running, so its note stays.
pub fn isProcessRunning(pid: u64) bool {
    if (pid == currentPid()) return true;
    switch (builtin.os.tag) {
        .windows => {
            const id = std.math.cast(win.DWORD, pid) orelse return false;
            const h = win.OpenProcess(win.PROCESS_QUERY_LIMITED_INFORMATION, 0, id) orelse
                return win.GetLastError() != win.ERROR_INVALID_PARAMETER;
            defer _ = win.CloseHandle(h);
            var code: win.DWORD = 0;
            if (win.GetExitCodeProcess(h, &code) == 0) return true;
            return code == win.STILL_ACTIVE;
        },
        else => {
            const id = std.math.cast(std.c.pid_t, pid) orelse return false;
            if (id <= 0) return false;
            if (std.c.kill(id, @enumFromInt(0)) == 0) return true;
            return std.c.errno(@as(c_int, -1)) != .SRCH;
        },
    }
}

// --- Tests (`tasks.md` T003, T005) ---

const testing = std.testing;
const test_root = "/tmp/zvr-026-staged-output-test";

fn resetDir(io: std.Io, dir: []const u8) !void {
    std.Io.Dir.cwd().deleteTree(io, dir) catch {};
    try std.Io.Dir.cwd().createDirPath(io, dir);
}

fn writeText(io: std.Io, path: []const u8, data: []const u8) !void {
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = data });
}

fn readText(io: std.Io, path: []const u8) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, testing.allocator, .limited(1 << 20));
}

fn exists(io: std.Io, path: []const u8) bool {
    _ = std.Io.Dir.cwd().statFile(io, path, .{ .follow_symlinks = false }) catch return false;
    return true;
}

test "026 tempPathAlloc puts .<name>.zvr-tmp next to the output" {
    const gpa = testing.allocator;
    const cases = [_][2][]const u8{
        .{ "out.mp4", ".out.mp4.zvr-tmp" },
        .{ "a/b/out.gif", "a/b/.out.gif.zvr-tmp" },
        .{ "a/out_frames/", "a/.out_frames.zvr-tmp" },
        .{ "/abs/x.png", "/abs/.x.png.zvr-tmp" },
    };
    for (cases) |c| {
        const got = try tempPathAlloc(gpa, c[0]);
        defer gpa.free(got);
        try testing.expectEqualStrings(c[1], got);
    }
}

test "026 isWindowsDeviceName knows the reserved names" {
    for ([_][]const u8{ "NUL", "nul.mp4", "C:\\x\\CON", "com1.png", "LPT9" }) |n| try testing.expect(isWindowsDeviceName(n));
    for ([_][]const u8{ "null.mp4", "out.mp4", "com0", "comx.png", "console" }) |n| try testing.expect(!isWindowsDeviceName(n));
}

test "026 modeFor writes devices directly and everything else staged" {
    const io = testing.io;
    const dir = test_root ++ "/mode";
    try resetDir(io, dir);
    try testing.expectEqual(Mode.staged, modeFor(io, dir ++ "/missing.mp4"));
    try writeText(io, dir ++ "/file.mp4", "x");
    try testing.expectEqual(Mode.staged, modeFor(io, dir ++ "/file.mp4"));
    try testing.expectEqual(Mode.staged, modeFor(io, dir ++ "/"));
    if (builtin.os.tag == .linux) {
        try testing.expectEqual(Mode.direct, modeFor(io, "/dev/null"));
        try testing.expectEqual(Mode.direct, modeFor(io, "/dev/full"));
    }
}

test "026 Staged.commit replaces an existing file; discard leaves it" {
    const io = testing.io;
    const gpa = testing.allocator;
    const dir = test_root ++ "/file";
    try resetDir(io, dir);
    const final = dir ++ "/out.gif";
    try writeText(io, final, "old");

    var s = try Staged.begin(io, gpa, final, .file, null);
    try testing.expectEqualStrings(dir ++ "/.out.gif.zvr-tmp", s.path());
    try writeText(io, s.path(), "half");
    s.discard();
    s.deinit();
    const kept = try readText(io, final);
    defer gpa.free(kept);
    try testing.expectEqualStrings("old", kept);
    try testing.expect(!exists(io, dir ++ "/.out.gif.zvr-tmp"));

    var s2 = try Staged.begin(io, gpa, final, .file, null);
    try writeText(io, s2.path(), "new");
    try s2.commit(null);
    s2.deinit();
    const replaced = try readText(io, final);
    defer gpa.free(replaced);
    try testing.expectEqualStrings("new", replaced);
    try testing.expect(!exists(io, dir ++ "/.out.gif.zvr-tmp"));
}

test "026 Staged.begin removes what an earlier run left under the temporary name" {
    const io = testing.io;
    const gpa = testing.allocator;
    const dir = test_root ++ "/leftover";
    try resetDir(io, dir);
    try std.Io.Dir.cwd().createDirPath(io, dir ++ "/.out_frames.zvr-tmp");
    try writeText(io, dir ++ "/.out_frames.zvr-tmp/frame_0000.png", "x");
    var s = try Staged.begin(io, gpa, dir ++ "/out_frames", .dir, null);
    defer s.deinit();
    try testing.expect(!exists(io, dir ++ "/.out_frames.zvr-tmp"));
}

test "026 Staged.commit of a folder: renamed when new, moved image by image when it exists" {
    const io = testing.io;
    const gpa = testing.allocator;
    const dir = test_root ++ "/seq";
    try resetDir(io, dir);

    var s = try Staged.begin(io, gpa, dir ++ "/new_frames", .dir, null);
    try std.Io.Dir.cwd().createDirPath(io, s.path());
    try writeText(io, dir ++ "/.new_frames.zvr-tmp/frame_0000.png", "a");
    try s.commit(null);
    s.deinit();
    try testing.expect(exists(io, dir ++ "/new_frames/frame_0000.png"));
    try testing.expect(!exists(io, dir ++ "/.new_frames.zvr-tmp"));

    try std.Io.Dir.cwd().createDirPath(io, dir ++ "/old");
    try writeText(io, dir ++ "/old/frame_0000.png", "old0");
    try writeText(io, dir ++ "/old/notes.txt", "keep");
    var s2 = try Staged.begin(io, gpa, dir ++ "/old/", .dir, null);
    try std.Io.Dir.cwd().createDirPath(io, s2.path());
    try writeText(io, dir ++ "/.old.zvr-tmp/frame_0000.png", "new0");
    try writeText(io, dir ++ "/.old.zvr-tmp/frame_0001.png", "new1");
    try s2.commit(null);
    s2.deinit();
    const f0 = try readText(io, dir ++ "/old/frame_0000.png");
    defer gpa.free(f0);
    try testing.expectEqualStrings("new0", f0);
    try testing.expect(exists(io, dir ++ "/old/frame_0001.png"));
    try testing.expect(exists(io, dir ++ "/old/notes.txt"));
    try testing.expect(!exists(io, dir ++ "/.old.zvr-tmp"));
}

test "026 Staged.discard of a folder leaves the existing folder as it was" {
    const io = testing.io;
    const gpa = testing.allocator;
    const dir = test_root ++ "/seqfail";
    try resetDir(io, dir);
    try std.Io.Dir.cwd().createDirPath(io, dir ++ "/out_frames");
    try writeText(io, dir ++ "/out_frames/frame_0000.png", "old0");
    var s = try Staged.begin(io, gpa, dir ++ "/out_frames", .dir, null);
    try std.Io.Dir.cwd().createDirPath(io, s.path());
    try writeText(io, dir ++ "/.out_frames.zvr-tmp/frame_0000.png", "half");
    s.discard();
    s.deinit();
    const f0 = try readText(io, dir ++ "/out_frames/frame_0000.png");
    defer gpa.free(f0);
    try testing.expectEqualStrings("old0", f0);
    try testing.expect(!exists(io, dir ++ "/.out_frames.zvr-tmp"));
}

test "026 Staged direct does nothing to the output" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const io = testing.io;
    var s = try Staged.begin(io, testing.allocator, "/dev/null", .file, null);
    defer s.deinit();
    try testing.expectEqual(Mode.direct, s.mode);
    try testing.expectEqualStrings("/dev/null", s.path());
    s.discard();
    try s.commit(null);
    try testing.expect(exists(io, "/dev/null"));
}

test "026 rewriteFailure names the output instead of the temporary path" {
    const io = testing.io;
    const gpa = testing.allocator;
    const dir = test_root ++ "/rewrite";
    try resetDir(io, dir);
    var s = try Staged.begin(io, gpa, dir ++ "/out_frames/", .dir, null);
    defer s.deinit();
    var f: WriteFailure = .{};
    export_config.recordWriteFailure(&f, dir ++ "/.out_frames.zvr-tmp/frame_0003.png", error.NoSpaceLeft);
    s.rewriteFailure(&f);
    try testing.expectEqualStrings(dir ++ "/out_frames/frame_0003.png", f.path());

    var g: WriteFailure = .{};
    export_config.recordWriteFailure(&g, "/elsewhere/x", error.NoSpaceLeft);
    s.rewriteFailure(&g);
    try testing.expectEqualStrings("/elsewhere/x", g.path());
}

fn neverRunning(_: u64) bool {
    return false;
}

test "026 journal: a note of a stopped process removes its temporary output; others stay" {
    const io = testing.io;
    const gpa = testing.allocator;
    const dir = test_root ++ "/journal";
    try resetDir(io, dir);
    const jdir = dir ++ "/pending_exports";

    const temp_rel = dir ++ "/.out.mp4.zvr-tmp";
    try writeText(io, temp_rel, "half");
    const note = try writeJournalNoteIn(io, gpa, jdir, temp_rel, 4_000_000_001);
    defer gpa.free(note);

    // A note whose path does not end in .zvr-tmp removes nothing but itself.
    try writeText(io, dir ++ "/keep.mp4", "keep");
    const keep_abs = try export_config.absolutePathAlloc(io, gpa, dir ++ "/keep.mp4");
    defer gpa.free(keep_abs);
    try writeText(io, jdir ++ "/4000000002-0", keep_abs);

    // The note of this (running) process stays.
    const mine = try writeJournalNoteIn(io, gpa, jdir, dir ++ "/.mine.zvr-tmp", currentPid());
    defer gpa.free(mine);

    cleanupJournal(io, gpa, jdir);
    try testing.expect(!exists(io, temp_rel));
    try testing.expect(!exists(io, note));
    try testing.expect(exists(io, dir ++ "/keep.mp4"));
    try testing.expect(!exists(io, jdir ++ "/4000000002-0"));
    try testing.expect(exists(io, mine));

    cleanupJournalWith(io, gpa, jdir, neverRunning);
    try testing.expect(!exists(io, mine));
}

test "026 journal: a folder that cannot be made only warns" {
    const io = testing.io;
    const gpa = testing.allocator;
    const dir = test_root ++ "/journal_fail";
    try resetDir(io, dir);
    // The expected warning is not test output.
    const saved_level = testing.log_level;
    testing.log_level = .err;
    defer testing.log_level = saved_level;
    try writeText(io, dir ++ "/blocked", "a file, not a folder");
    setJournalDir(dir ++ "/blocked/pending_exports");
    defer setJournalDir(null);
    var s = try Staged.begin(io, gpa, dir ++ "/out.gif", .file, null);
    defer s.deinit();
    try testing.expect(s.journal_path == null);
}

test "026 journal: Staged writes a note while it runs and removes it in deinit" {
    const io = testing.io;
    const gpa = testing.allocator;
    const dir = test_root ++ "/journal_run";
    try resetDir(io, dir);
    setJournalDir(dir ++ "/pending_exports");
    defer setJournalDir(null);
    var s = try Staged.begin(io, gpa, dir ++ "/out.gif", .file, null);
    const note = try gpa.dupe(u8, s.journal_path.?);
    defer gpa.free(note);
    const body = try readText(io, note);
    defer gpa.free(body);
    try testing.expect(std.mem.endsWith(u8, body, "/.out.gif.zvr-tmp"));
    try testing.expect(std.fs.path.isAbsolute(body));
    s.discard();
    s.deinit();
    try testing.expect(!exists(io, note));
}

test "026 journalDirAlloc sits next to last_export_dir" {
    const gpa = testing.allocator;
    const got = (try journalDirAlloc(gpa, .linux, .{ .xdg_config_home = "/xdg" })).?;
    defer gpa.free(got);
    try testing.expectEqualStrings("/xdg/ZiVRA/pending_exports", got);
}

test "026 isProcessRunning: this process runs, a huge id does not" {
    try testing.expect(isProcessRunning(currentPid()));
    try testing.expect(!isProcessRunning(4_000_000_001));
}
