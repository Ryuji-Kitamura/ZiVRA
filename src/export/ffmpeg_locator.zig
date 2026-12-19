//! Where the `ffmpeg` used for MP4 / WebM / MKV export comes from (`EXP-014`).
//!
//! Order:
//!   1. `--ffmpeg <path>` (CLI option)
//!   2. the `ZVR_FFMPEG` environment variable
//!   3. `ffmpeg` (`ffmpeg.exe` on Windows) next to the running zvr executable
//!   4. `ffmpeg` on `PATH`
//!
//! An explicit choice (1 or 2) yields that one candidate only. Otherwise the
//! exporter tries 3 then 4 and takes the first that has the needed encoder
//! (`video_exporter.chooseFfmpeg`). The folder of 3 comes from the executable's
//! own path, never from the working directory.
//!
//! On Windows, 4 is only an absolute `PATH` entry holding `ffmpeg.exe`: a bare
//! `ffmpeg` would be looked up in the working directory first (with `PATHEXT`),
//! so when no entry has it, no `PATH` candidate is added and `path_missing`
//! says so (021 FR-001, FR-004).

const std = @import("std");
const builtin = @import("builtin");

/// Environment variable naming an ffmpeg executable (`EXP-014`).
pub const env_var_name = "ZVR_FFMPEG";

pub const FfmpegSource = enum {
    /// `--ffmpeg <path>`.
    option,
    /// `ZVR_FFMPEG`.
    env,
    /// Next to the zvr executable (the bundled build).
    bundled,
    /// Found on `PATH` (off Windows, the bare name `ffmpeg` when no `PATH`
    /// entry has it).
    path,

    /// Value of MCP `ffmpeg_source` and the CLI `ffmpeg:` line.
    pub fn jsonName(self: FfmpegSource) []const u8 {
        return @tagName(self);
    }

    /// Japanese label for the GUI completion modal (`EXP-015`).
    pub fn label(self: FfmpegSource) []const u8 {
        return switch (self) {
            .option => "指定（--ffmpeg）",
            .env => "指定（ZVR_FFMPEG）",
            .bundled => "同梱",
            .path => "PATH",
        };
    }

    /// True for a choice the user made (1 or 2): no other place is tried.
    pub fn isExplicit(self: FfmpegSource) bool {
        return self == .option or self == .env;
    }
};

pub const Candidate = struct {
    path: []const u8,
    source: FfmpegSource,
};

/// Default when nothing is resolved: `ffmpeg` looked up on `PATH` by the OS.
pub const default_candidates = [_]Candidate{.{ .path = "ffmpeg", .source = .path }};

pub const Inputs = struct {
    /// `--ffmpeg` value, if given.
    option: ?[]const u8 = null,
    /// `ZVR_FFMPEG` value, if set.
    env_value: ?[]const u8 = null,
    /// Folder of the running zvr executable, if known.
    exe_dir: ?[]const u8 = null,
    /// `PATH` value, if set.
    path_var: ?[]const u8 = null,
    windows: bool = builtin.os.tag == .windows,
};

fn exeName(windows: bool) []const u8 {
    return if (windows) "ffmpeg.exe" else "ffmpeg";
}

/// What `resolve` found.
pub const Resolved = struct {
    /// The places to try, in order. On Windows this may be empty.
    candidates: []const Candidate,
    /// On Windows with no explicit choice: no absolute `PATH` entry (or no
    /// `PATH` at all) holds `ffmpeg.exe`. Always false off Windows.
    path_missing: bool = false,
};

/// Candidates in the order of `EXP-014`. Strings are allocated in `arena`.
/// `io` is used only to check which `PATH` entry has an ffmpeg file.
pub fn resolve(arena: std.mem.Allocator, io: std.Io, in: Inputs) error{OutOfMemory}!Resolved {
    if (in.option) |p| if (p.len > 0) {
        const out = try arena.alloc(Candidate, 1);
        out[0] = .{ .path = try arena.dupe(u8, p), .source = .option };
        return .{ .candidates = out };
    };
    if (in.env_value) |p| if (p.len > 0) {
        const out = try arena.alloc(Candidate, 1);
        out[0] = .{ .path = try arena.dupe(u8, p), .source = .env };
        return .{ .candidates = out };
    };

    var list: std.ArrayList(Candidate) = .empty;
    const name = exeName(in.windows);
    if (in.exe_dir) |dir| if (dir.len > 0) {
        try list.append(arena, .{ .path = try std.fs.path.join(arena, &.{ dir, name }), .source = .bundled });
    };
    const on_path = if (in.path_var) |pv| try findOnPath(arena, io, pv, name, in.windows) else null;
    if (on_path) |p| {
        try list.append(arena, .{ .path = p, .source = .path });
    } else if (!in.windows) {
        try list.append(arena, .{ .path = try arena.dupe(u8, "ffmpeg"), .source = .path });
    }
    return .{ .candidates = try list.toOwnedSlice(arena), .path_missing = in.windows and on_path == null };
}

/// First `PATH` entry holding a file called `name`, joined, or `null`.
fn findOnPath(arena: std.mem.Allocator, io: std.Io, path_var: []const u8, name: []const u8, windows: bool) error{OutOfMemory}!?[]const u8 {
    var it = std.mem.tokenizeScalar(u8, path_var, if (windows) ';' else ':');
    while (it.next()) |raw| {
        const dir = std.mem.trim(u8, raw, " \"");
        if (dir.len == 0 or !std.fs.path.isAbsolute(dir)) continue;
        const full = try std.fs.path.join(arena, &.{ dir, name });
        if (fileExists(io, full)) return full;
    }
    return null;
}

fn fileExists(io: std.Io, abs_path: []const u8) bool {
    const st = std.Io.Dir.cwd().statFile(io, abs_path, .{}) catch return false;
    return st.kind == .file or st.kind == .sym_link;
}

/// Inputs from the process: `option` as given, `ZVR_FFMPEG` and `PATH` from
/// `env` (when the host has the environ map), the executable's folder from
/// `std.process.executableDirPathAlloc`.
pub fn inputsFromProcess(
    arena: std.mem.Allocator,
    io: std.Io,
    option: ?[]const u8,
    env: ?*const std.process.Environ.Map,
) Inputs {
    return .{
        .option = option,
        .env_value = if (env) |e| e.get(env_var_name) else null,
        .exe_dir = std.process.executableDirPathAlloc(io, arena) catch null,
        .path_var = if (env) |e| e.get("PATH") orelse e.get("Path") else null,
    };
}

/// Warning shown when H.264 / H.265 is chosen (`EXP-016`).
pub const h26x_warning =
    "H.264・H.265 は同梱の ffmpeg に含まれていません。指定した ffmpeg か、PATH にある ffmpeg を使います。";

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

test "h26x_warning is exactly the one-sentence text of EXP-016" {
    try std.testing.expectEqualStrings(
        "H.264・H.265 は同梱の ffmpeg に含まれていません。指定した ffmpeg か、PATH にある ffmpeg を使います。",
        h26x_warning,
    );
}

test "resolve: --ffmpeg wins over ZVR_FFMPEG and is the only candidate" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const r = try resolve(arena_state.allocator(), std.testing.io, .{
        .option = "/opt/ff/ffmpeg",
        .env_value = "/usr/local/bin/ffmpeg",
        .exe_dir = "/app",
        .path_var = "/usr/bin",
        .windows = false,
    });
    try std.testing.expect(!r.path_missing);
    const c = r.candidates;
    try std.testing.expectEqual(@as(usize, 1), c.len);
    try std.testing.expectEqualStrings("/opt/ff/ffmpeg", c[0].path);
    try std.testing.expectEqual(FfmpegSource.option, c[0].source);
    try std.testing.expect(c[0].source.isExplicit());
}

test "resolve: ZVR_FFMPEG alone is the only candidate" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const c = (try resolve(arena_state.allocator(), std.testing.io, .{ .env_value = "/usr/local/bin/ffmpeg", .exe_dir = "/app", .windows = false })).candidates;
    try std.testing.expectEqual(@as(usize, 1), c.len);
    try std.testing.expectEqual(FfmpegSource.env, c[0].source);
}

test "resolve: empty option and env fall through to bundled then PATH" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "bin");
    try tmp.dir.writeFile(io, .{ .sub_path = "bin/ffmpeg", .data = "#!/bin/sh\n" });
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(io, &buf)];
    const bin = try std.fs.path.join(arena, &.{ root, "bin" });
    const path_var = try std.fmt.allocPrint(arena, "/zvr-no-such-dir:relative/dir:{s}", .{bin});

    const r = try resolve(arena, io, .{ .option = "", .env_value = "", .exe_dir = "/app", .path_var = path_var, .windows = false });
    try std.testing.expect(!r.path_missing);
    const c = r.candidates;
    try std.testing.expectEqual(@as(usize, 2), c.len);
    try std.testing.expectEqualStrings("/app/ffmpeg", c[0].path);
    try std.testing.expectEqual(FfmpegSource.bundled, c[0].source);
    try std.testing.expectEqualStrings(try std.fs.path.join(arena, &.{ bin, "ffmpeg" }), c[1].path);
    try std.testing.expectEqual(FfmpegSource.path, c[1].source);
}

test "resolve: off Windows, no PATH hit keeps the bare name (021 FR-005)" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const r = try resolve(arena, std.testing.io, .{ .exe_dir = null, .path_var = "/zvr-no-such-dir", .windows = false });
    try std.testing.expect(!r.path_missing);
    try std.testing.expectEqual(@as(usize, 1), r.candidates.len);
    try std.testing.expectEqualStrings("ffmpeg", r.candidates[0].path);
    const none = try resolve(arena, std.testing.io, .{ .exe_dir = null, .path_var = null, .windows = false });
    try std.testing.expect(!none.path_missing);
    try std.testing.expectEqualStrings("ffmpeg", none.candidates[0].path);
}

test "resolve: on Windows, no PATH hit adds no bare name and sets path_missing (021 FR-001, SC-001)" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = std.testing.io;

    // PATH holds only `ffmpeg.cmd`: not taken (only `ffmpeg.exe` is looked for).
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "bin");
    try tmp.dir.writeFile(io, .{ .sub_path = "bin/ffmpeg.cmd", .data = "@echo off\r\n" });
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(io, &buf)];
    const bin = try std.fs.path.join(arena, &.{ root, "bin" });

    const path_vars = [_]?[]const u8{ "/zvr-no-such-dir", bin, null };
    for (path_vars) |pv| {
        const w = try resolve(arena, io, .{ .exe_dir = "/app", .path_var = pv, .windows = true });
        try std.testing.expect(w.path_missing);
        try std.testing.expectEqual(@as(usize, 1), w.candidates.len);
        try std.testing.expect(std.mem.endsWith(u8, w.candidates[0].path, "ffmpeg.exe"));
        try std.testing.expectEqual(FfmpegSource.bundled, w.candidates[0].source);
        for (w.candidates) |c| try std.testing.expect(std.mem.indexOfAny(u8, c.path, "/\\") != null);
    }

    // No executable folder either: no candidate at all.
    const empty = try resolve(arena, io, .{ .exe_dir = null, .path_var = bin, .windows = true });
    try std.testing.expect(empty.path_missing);
    try std.testing.expectEqual(@as(usize, 0), empty.candidates.len);
}

test "resolve: on Windows, ffmpeg.exe on PATH is taken and path_missing stays false (021 FR-001)" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "bin");
    try tmp.dir.writeFile(io, .{ .sub_path = "bin/ffmpeg.exe", .data = "MZ" });
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(io, &buf)];
    const bin = try std.fs.path.join(arena, &.{ root, "bin" });

    const w = try resolve(arena, io, .{ .exe_dir = null, .path_var = bin, .windows = true });
    try std.testing.expect(!w.path_missing);
    try std.testing.expectEqual(@as(usize, 1), w.candidates.len);
    try std.testing.expectEqualStrings(try std.fs.path.join(arena, &.{ bin, "ffmpeg.exe" }), w.candidates[0].path);
    try std.testing.expectEqual(FfmpegSource.path, w.candidates[0].source);
}

test "resolve: an explicit choice on Windows never sets path_missing (021 FR-008)" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const o = try resolve(arena, std.testing.io, .{ .option = "ffmpeg", .path_var = "/zvr-no-such-dir", .windows = true });
    try std.testing.expect(!o.path_missing);
    try std.testing.expectEqualStrings("ffmpeg", o.candidates[0].path);
    const e = try resolve(arena, std.testing.io, .{ .env_value = "ffmpeg", .windows = true });
    try std.testing.expect(!e.path_missing);
    try std.testing.expectEqual(FfmpegSource.env, e.candidates[0].source);
}

test "014 FR-004: ffmpeg is taken from ZVR_FFMPEG; the old P3_FFMPEG is not read" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var env = std.process.Environ.Map.init(std.testing.allocator);
    defer env.deinit();
    try env.put("ZVR_FFMPEG", "/opt/zvr/ffmpeg");
    try std.testing.expectEqualStrings("/opt/zvr/ffmpeg", inputsFromProcess(arena, std.testing.io, null, &env).env_value.?);

    var old = std.process.Environ.Map.init(std.testing.allocator);
    defer old.deinit();
    try old.put("P3_FFMPEG", "/opt/p3/ffmpeg");
    try std.testing.expectEqual(@as(?[]const u8, null), inputsFromProcess(arena, std.testing.io, null, &old).env_value);

    try std.testing.expectEqualStrings("指定（ZVR_FFMPEG）", FfmpegSource.env.label());
}
