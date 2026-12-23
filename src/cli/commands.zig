//! CLI subcommands (`inspect`, `slice`, `convert`, `view`, `export`, `mcp`)
//! and unified format/ZIP/PVD loading connecting mmap I/O, SIMD parsers, plane
//! slicing, Quint-verified synchronization, Vulkan 1.4 Studio GUI, media
//! exporter, and stdio MCP server.

const std = @import("std");
const builtin = @import("builtin");
const mmap_file = @import("io").mmap_file;
const platform_paths = @import("platform").paths;
const soa = @import("data").soa_mesh;
const dataset_sequence = @import("mesh").dataset_sequence;
const layer_manager = @import("mesh").layer_manager;
const csv_parser = @import("parse").csv_parser;
const vtk_legacy = @import("parse").vtk_legacy;
const vtu_xml = @import("parse").vtu_xml;
const plane_slice = @import("mesh").plane_slice;
const job_queue = @import("sync").job_queue;
const camera = @import("render").camera;
const vk_context = @import("render").vk_context;
const studio_host = @import("studio").studio_host;
const studio_overlay = @import("ui").studio_overlay;
const video_exporter = @import("media").video_exporter;
const staged_output = @import("media").staged_output;
const ffmpeg_locator = @import("export").ffmpeg_locator;
const png_writer = @import("export").png_writer;
const svg_writer = @import("export").svg_writer;
const mcp_server = @import("mcp").server;
const dataset_summary = @import("mcp").dataset_summary;
const tool_options = @import("mcp").tool_options;
const mesh_io = @import("mesh_io.zig");
const cli_flags = @import("flags.zig");

const gen_interface_ttf: []const u8 = @embedFile("gen_interface_jp_ttf");

pub const Format = mesh_io.Format;
pub const LoadedMesh = mesh_io.LoadedMesh;
const formatFromMeshFormat = mesh_io.formatFromMeshFormat;
pub const loadMeshFromDatasetStep = mesh_io.loadMeshFromDatasetStep;
pub const loadMeshFromSequenceStep = mesh_io.loadMeshFromSequenceStep;
pub const CliError = mesh_io.CliError;
pub const detectFormat = mesh_io.detectFormat;
pub const loadMeshFromFile = mesh_io.loadMeshFromFile;
pub const writeMeshToPath = mesh_io.writeMeshToPath;
const vtkCellTypeId = mesh_io.vtkCellTypeId;
const writeVtuAscii = mesh_io.writeVtuAscii;

const parseAxis = cli_flags.parseAxis;
const parseFiniteF32 = cli_flags.parseFiniteF32;
const parseViewFps = cli_flags.parseViewFps;
const nsToMs = cli_flags.nsToMs;
pub const printUsage = cli_flags.printUsage;
const parsePreset = cli_flags.parsePreset;
const parseExportMode = cli_flags.parseExportMode;
const DisplayCliOptions = cli_flags.DisplayCliOptions;
const FlagParse = cli_flags.FlagParse;

/// Process environment from `main` (`std.process.Init.environ_map`); `null` in
/// tests, so `ZVR_FFMPEG` and `PATH` are not read there.
var process_environ: ?*const std.process.Environ.Map = null;

/// Called once by `main` before `run`, so `ZVR_FFMPEG` / `PATH` can be read (`EXP-014`).
pub fn setProcessEnviron(env: *const std.process.Environ.Map) void {
    process_environ = env;
}

const parseFfmpegFlag = cli_flags.parseFfmpegFlag;

/// Set only by tests: used instead of the process (`--ffmpeg` still comes from
/// the command line), so the Windows lookup can be wired end to end (021 FR-004).
var ffmpeg_inputs_for_test: ?ffmpeg_locator.Inputs = null;

/// ffmpeg candidates for `--ffmpeg` (or null), `ZVR_FFMPEG`, the executable's
/// folder, and `PATH` (`ffmpeg_locator.resolve`).
fn resolveFfmpegCandidates(arena: std.mem.Allocator, io: std.Io, option: ?[]const u8) !ffmpeg_locator.Resolved {
    var in = ffmpeg_inputs_for_test orelse ffmpeg_locator.inputsFromProcess(arena, io, option, process_environ);
    in.option = option;
    return ffmpeg_locator.resolve(arena, io, in);
}

const parseLayerFlag = cli_flags.parseLayerFlag;
const applyHudFlag = cli_flags.applyHudFlag;
pub const LayerAppearanceOverride = cli_flags.LayerAppearanceOverride;
pub const ComparisonCliOptions = cli_flags.ComparisonCliOptions;
const parseComparisonFlag = cli_flags.parseComparisonFlag;
const autoSpaceLayersAtStep = cli_flags.autoSpaceLayersAtStep;
const parseDisplayFlag = cli_flags.parseDisplayFlag;
const selectTimeVariable = cli_flags.selectTimeVariable;
const selectTimeVariableForLayers = cli_flags.selectTimeVariableForLayers;
const applyScalarSpec = cli_flags.applyScalarSpec;

/// Writes the 003 `inspect --json` fields (each preceded by a comma).
fn writeInspectJsonExtras(
    gpa: std.mem.Allocator,
    w: *std.Io.Writer,
    mesh: *const soa.SoaMesh,
    dataset_format: []const u8,
    seq: ?*const dataset_sequence.DatasetSequence,
) !void {
    const topo = try mcp_server.computeTopologySummary(gpa, mesh);
    try w.writeAll(",\"dataset_format\":");
    try writeJsonEscaped(w, dataset_format);
    try w.writeAll(",\"scalar_fields\":");
    var jw: std.json.Stringify = .{ .writer = w };
    try mcp_server.writeScalarFieldsJson(&jw, mesh);
    // Without `--scalar` the parser's default `Vertex.scalar` is used.
    try w.writeAll(",\"active_scalar\":null");
    if (seq) |s| {
        try w.writeAll(",\"time_variable\":");
        var tjw: std.json.Stringify = .{ .writer = w };
        try mcp_server.writeTimeVariableJson(&tjw, s);
    }
    try w.writeAll(",\"topology_summary\":");
    var ojw: std.json.Stringify = .{ .writer = w };
    try mcp_server.writeTopologyJson(&ojw, topo);
    try w.print(",\"recommended_repr\":\"{s}\"", .{mcp_server.recommendedRepresentation(topo)});
}

/// Writes the 003 plain-text inspect lines (scalar fields, time variable, topology).
fn writeInspectTextExtras(
    gpa: std.mem.Allocator,
    w: *std.Io.Writer,
    mesh: *const soa.SoaMesh,
    dataset_format: []const u8,
    seq: ?*const dataset_sequence.DatasetSequence,
) !void {
    const topo = try mcp_server.computeTopologySummary(gpa, mesh);
    try w.print("dataset_format: {s}\n", .{dataset_format});
    try w.print("topology:       triangles={d} lines={d} points={d} (recommended: {s})\n", .{
        topo.triangles,
        topo.lines,
        topo.points,
        mcp_server.recommendedRepresentation(topo),
    });
    try w.print("scalar_fields:  {d}\n", .{mesh.scalar_fields.fieldCount()});
    for (mesh.scalar_fields.fields.items) |field| {
        try w.print("  {s}:{s} [{d:.6}, {d:.6}]\n", .{ @tagName(field.domain), field.name, field.range.min, field.range.max });
    }
    if (seq) |s| {
        const axis = s.timeAxis();
        try w.print("time_variable:  {s} ({s}); available:", .{ axis.name, axis.kind.label() });
        for (axis.available_sources) |src| try w.print(" {s}", .{src.name});
        try w.writeByte('\n');
    }
}

fn writeJsonEscaped(w: *std.Io.Writer, s: []const u8) !void {
    try w.writeByte('"');
    for (s) |ch| {
        switch (ch) {
            '"' => try w.writeAll("\\\""),
            '\\' => try w.writeAll("\\\\"),
            '\n' => try w.writeAll("\\n"),
            '\r' => try w.writeAll("\\r"),
            '\t' => try w.writeAll("\\t"),
            else => {
                if (ch < 0x20) {
                    try w.print("\\u{x:0>4}", .{ch});
                } else {
                    try w.writeByte(ch);
                }
            },
        }
    }
    try w.writeByte('"');
}

/// Known subcommands routed by `run`.
pub const Subcommand = enum { inspect, slice, convert, view, @"export", mcp };

/// Startup routing decision made by `classifyLaunch` (FR-003).
pub const LaunchKind = union(enum) {
    /// No arguments (e.g. double-clicking `zvr.exe`): Studio GUI in the welcome state.
    gui_welcome,
    /// `--help` / `-h` / `help`: print usage and exit 0.
    help,
    /// `--version` / `-V`.
    version,
    /// Known subcommand; its own arguments are `args[2..]`.
    subcommand: Subcommand,
    /// Subcommand omitted: `args[1..]` (dataset paths and `view` flags) go to `runView`.
    direct_view: []const []const u8,
    /// `args[1]` starts with `-` but is not a known global flag.
    unknown_flag: []const u8,
};

/// Decides how `run` routes `args` (`args[0]` is the executable name) without side effects.
pub fn classifyLaunch(args: []const []const u8) LaunchKind {
    if (args.len <= 1) return .gui_welcome;

    const cmd = args[1];
    if (std.mem.eql(u8, cmd, "help") or std.mem.eql(u8, cmd, "--help") or std.mem.eql(u8, cmd, "-h")) {
        return .help;
    }
    if (std.mem.eql(u8, cmd, "--version") or std.mem.eql(u8, cmd, "-V")) return .version;

    if (std.mem.eql(u8, cmd, "inspect")) return .{ .subcommand = .inspect };
    if (std.mem.eql(u8, cmd, "slice")) return .{ .subcommand = .slice };
    if (std.mem.eql(u8, cmd, "convert")) return .{ .subcommand = .convert };
    if (std.mem.eql(u8, cmd, "view")) return .{ .subcommand = .view };
    if (std.mem.eql(u8, cmd, "export")) return .{ .subcommand = .@"export" };
    if (std.mem.eql(u8, cmd, "mcp")) return .{ .subcommand = .mcp };
    // GUI launch with an ffmpeg choice: `zvr --ffmpeg <path> [<path>...]` (`EXP-014`).
    if (std.mem.eql(u8, cmd, "--ffmpeg")) return .{ .direct_view = args[1..] };

    if (std.mem.startsWith(u8, cmd, "-")) return .{ .unknown_flag = cmd };
    return .{ .direct_view = args[1..] };
}

fn hasArg(args: []const []const u8, flag: []const u8) bool {
    for (args) |arg| {
        if (std.mem.eql(u8, arg, flag)) return true;
    }
    return false;
}

/// True when `word` has no path separator and no extension `DatasetSequence.open`
/// accepts, so it can only be a mistyped subcommand unless it exists (D2).
fn isBareWordCandidate(word: []const u8) bool {
    return std.mem.indexOfAny(u8, word, "/\\") == null and !platform_paths.isOpenableFileName(word);
}

/// True when `path` names an existing file or directory (relative to the cwd).
fn pathExists(io: std.Io, path: []const u8) bool {
    const cwd = std.Io.Dir.cwd();
    if (cwd.openFile(io, path, .{})) |file| {
        file.close(io);
        return true;
    } else |_| {}
    var dir = cwd.openDir(io, path, .{}) catch return false;
    dir.close(io);
    return true;
}

/// `zvr <word>` where `<word>` does not exist and has neither a path separator nor a
/// supported extension: reported as an unknown subcommand (exit 2) instead of
/// opening the GUI (D2, `contracts/cli-and-mcp.md` §1.1).
fn isUnknownBareWord(io: std.Io, word: []const u8) bool {
    return isBareWordCandidate(word) and !pathExists(io, word);
}

/// Whether a launch writes to the terminal and so needs the parent console under the
/// Windows GUI subsystem (FR-005). GUI launches return `false` and never attach.
/// A bare word that turns out to be an existing folder still attaches; that only
/// reuses the console of a terminal launch and never creates a window.
fn launchWantsConsole(kind: LaunchKind, args: []const []const u8) bool {
    return switch (kind) {
        .gui_welcome => false,
        .help, .version, .unknown_flag => true,
        .subcommand => |sub| sub != .view or hasArg(args[2..], "--headless"),
        .direct_view => |rest| hasArg(rest, "--headless") or (!std.mem.eql(u8, rest[0], "--ffmpeg") and isBareWordCandidate(rest[0])),
    };
}

/// Parent console attachment for CLI launches of the Windows `.windows` subsystem
/// build (FR-005). `kernel32.dll` functions are resolved at runtime, as in
/// `platform/dialog.zig`.
const win_console = struct {
    const HANDLE = ?*anyopaque;
    const BOOL = i32;
    const ATTACH_PARENT_PROCESS: u32 = 0xFFFF_FFFF;
    const STD_OUTPUT_HANDLE: u32 = @bitCast(@as(i32, -11));
    const STD_ERROR_HANDLE: u32 = @bitCast(@as(i32, -12));
    const GENERIC_READ: u32 = 0x8000_0000;
    const GENERIC_WRITE: u32 = 0x4000_0000;
    const FILE_SHARE_READ: u32 = 0x1;
    const FILE_SHARE_WRITE: u32 = 0x2;
    const OPEN_EXISTING: u32 = 3;

    const PFN_AttachConsole = *const fn (process_id: u32) callconv(.c) BOOL;
    const PFN_GetStdHandle = *const fn (std_handle: u32) callconv(.c) HANDLE;
    const PFN_SetStdHandle = *const fn (std_handle: u32, handle: HANDLE) callconv(.c) BOOL;
    const PFN_CreateFileA = *const fn (
        name: [*:0]const u8,
        access: u32,
        share: u32,
        security: ?*anyopaque,
        disposition: u32,
        flags: u32,
        template: HANDLE,
    ) callconv(.c) HANDLE;

    extern "kernel32" fn LoadLibraryA(name: [*:0]const u8) callconv(.c) ?*anyopaque;
    extern "kernel32" fn GetProcAddress(module: ?*anyopaque, name: [*:0]const u8) callconv(.c) ?*anyopaque;
    extern "kernel32" fn FreeLibrary(module: ?*anyopaque) callconv(.c) i32;

    /// One flag per standard output handle.
    const StdStreams = struct {
        stdout: bool = false,
        stderr: bool = false,
    };

    const Api = struct {
        get_std: PFN_GetStdHandle,
        set_std: PFN_SetStdHandle,
        create_file: PFN_CreateFileA,
    };

    fn lookup(comptime T: type, module: ?*anyopaque, name: [*:0]const u8) ?T {
        const raw = GetProcAddress(module, name) orelse return null;
        const typed: T = @ptrCast(@alignCast(raw));
        return typed;
    }

    /// Which of stdout / stderr currently hold a usable handle. Assumes both are
    /// usable when `GetStdHandle` cannot be resolved (the pre-005 behavior).
    fn usableStdHandles() StdStreams {
        const all: StdStreams = .{ .stdout = true, .stderr = true };
        const kernel32 = LoadLibraryA("kernel32.dll") orelse return all;
        defer _ = FreeLibrary(kernel32);
        const get_std = lookup(PFN_GetStdHandle, kernel32, "GetStdHandle") orelse return all;
        return .{
            .stdout = isValid(get_std(STD_OUTPUT_HANDLE)),
            .stderr = isValid(get_std(STD_ERROR_HANDLE)),
        };
    }

    /// Null and `INVALID_HANDLE_VALUE` are unusable; anything else (console, file,
    /// pipe) is kept as is.
    fn isValid(h: HANDLE) bool {
        const ptr = h orelse return false;
        return @intFromPtr(ptr) != std.math.maxInt(usize);
    }

    /// Attaches to the parent console only when stdout or stderr is unusable. Handles
    /// that were already valid (redirected to a file or pipe) are kept. Without a
    /// parent console (Explorer double-click) `AttachConsole` fails and nothing
    /// changes; no console window is ever created. Returns the handles that were
    /// invalid and now point at the parent console.
    fn attachParentConsoleIfNeeded() StdStreams {
        const kernel32 = LoadLibraryA("kernel32.dll") orelse return .{};
        defer _ = FreeLibrary(kernel32);
        const attach = lookup(PFN_AttachConsole, kernel32, "AttachConsole") orelse return .{};
        const api: Api = .{
            .get_std = lookup(PFN_GetStdHandle, kernel32, "GetStdHandle") orelse return .{},
            .set_std = lookup(PFN_SetStdHandle, kernel32, "SetStdHandle") orelse return .{},
            .create_file = lookup(PFN_CreateFileA, kernel32, "CreateFileA") orelse return .{},
        };

        const prev_out = api.get_std(STD_OUTPUT_HANDLE);
        const prev_err = api.get_std(STD_ERROR_HANDLE);
        const out_ok = isValid(prev_out);
        const err_ok = isValid(prev_err);
        if (out_ok and err_ok) return .{};
        if (attach(ATTACH_PARENT_PROCESS) == 0) return .{};
        // `AttachConsole` may replace the standard handles; restore the redirected ones.
        if (out_ok) _ = api.set_std(STD_OUTPUT_HANDLE, prev_out);
        if (err_ok) _ = api.set_std(STD_ERROR_HANDLE, prev_err);
        return .{
            .stdout = !out_ok and bindConsoleOutput(api, STD_OUTPUT_HANDLE),
            .stderr = !err_ok and bindConsoleOutput(api, STD_ERROR_HANDLE),
        };
    }

    /// Points `which` at the attached console (`CONOUT$`) unless `AttachConsole`
    /// already gave it a valid handle. Returns `true` when `which` is usable.
    fn bindConsoleOutput(api: Api, which: u32) bool {
        if (isValid(api.get_std(which))) return true;
        const con = api.create_file(
            "CONOUT$",
            GENERIC_READ | GENERIC_WRITE,
            FILE_SHARE_READ | FILE_SHARE_WRITE,
            null,
            OPEN_EXISTING,
            0,
            null,
        );
        if (!isValid(con)) return false;
        return api.set_std(which, con) != 0;
    }
};

/// Executes CLI subcommands based on `args` (`args[0]` is executable name).
/// No arguments open the Studio GUI welcome screen; positional paths without a
/// subcommand open them directly in the Studio GUI (same as `zvr view <path>...`).
/// On Windows, CLI launches first attach to the parent console (FR-005).
pub fn run(
    io: std.Io,
    gpa: std.mem.Allocator,
    args: []const []const u8,
    stdout: *std.Io.Writer,
    stderr: *std.Io.Writer,
) !u8 {
    const kind = classifyLaunch(args);
    if (builtin.os.tag == .windows) {
        const rebound: win_console.StdStreams = if (launchWantsConsole(kind, args))
            win_console.attachParentConsoleIfNeeded()
        else
            .{};
        const usable = win_console.usableStdHandles();
        // The caller's writers hold the handles from before attaching, so a
        // rebound handle gets a new writer.
        var out_buf: [8192]u8 = undefined;
        var out_fw: std.Io.File.Writer = .init(.stdout(), io, &out_buf);
        var err_buf: [4096]u8 = undefined;
        var err_fw: std.Io.File.Writer = .init(.stderr(), io, &err_buf);
        // Output with no usable handle (GUI launch, or no parent console) is kept
        // in memory and dropped, so a failed write cannot change the exit code.
        var out_sink: std.Io.Writer.Allocating = .init(gpa);
        defer out_sink.deinit();
        var err_sink: std.Io.Writer.Allocating = .init(gpa);
        defer err_sink.deinit();
        const out_w: *std.Io.Writer = if (rebound.stdout)
            &out_fw.interface
        else if (usable.stdout) stdout else &out_sink.writer;
        const err_w: *std.Io.Writer = if (rebound.stderr)
            &err_fw.interface
        else if (usable.stderr) stderr else &err_sink.writer;
        return runLaunch(io, gpa, args, kind, out_w, err_w);
    }
    return runLaunch(io, gpa, args, kind, stdout, stderr);
}

fn runLaunch(
    io: std.Io,
    gpa: std.mem.Allocator,
    args: []const []const u8,
    kind: LaunchKind,
    stdout: *std.Io.Writer,
    stderr: *std.Io.Writer,
) !u8 {
    switch (kind) {
        .gui_welcome => return runView(io, gpa, &.{}, stdout, stderr),
        .help => {
            try printUsage(stdout);
            try stdout.flush();
            return 0;
        },
        .version => {
            try stdout.print("zvr 0.1.0\n", .{});
            try stdout.flush();
            return 0;
        },
        .subcommand => |sub| switch (sub) {
            .inspect => return runInspect(io, gpa, args[2..], stdout, stderr),
            .slice => return runSlice(io, gpa, args[2..], stdout, stderr),
            .convert => return runConvert(io, gpa, args[2..], stdout, stderr),
            .view => return runView(io, gpa, args[2..], stdout, stderr),
            .@"export" => return runExport(io, gpa, args[2..], stdout, stderr),
            .mcp => return runMcp(io, gpa, args[2..], stderr),
        },
        .direct_view => |rest| {
            if (!std.mem.eql(u8, rest[0], "--ffmpeg") and isUnknownBareWord(io, rest[0])) {
                try stderr.print("error: unknown subcommand: {s}\n", .{rest[0]});
                try printUsage(stderr);
                try stderr.flush();
                return 2;
            }
            return runView(io, gpa, rest, stdout, stderr);
        },
        .unknown_flag => |cmd| {
            try stderr.print("error: unknown subcommand '{s}'\n", .{cmd});
            try printUsage(stderr);
            try stderr.flush();
            return 2;
        },
    }
}

fn runInspect(
    io: std.Io,
    gpa: std.mem.Allocator,
    rest: []const []const u8,
    stdout: *std.Io.Writer,
    stderr: *std.Io.Writer,
) !u8 {
    var path: ?[]const u8 = null;
    var json = false;
    var all_steps = false;
    var step: u32 = 0;
    var time_var: ?[]const u8 = null;

    var i: usize = 0;
    while (i < rest.len) : (i += 1) {
        const arg = rest[i];
        if (std.mem.eql(u8, arg, "--json")) {
            json = true;
        } else if (std.mem.eql(u8, arg, "--all-steps")) {
            all_steps = true;
        } else if (std.mem.eql(u8, arg, "--step")) {
            i += 1;
            if (i >= rest.len) {
                try stderr.writeAll("error: --step requires an integer\n");
                try stderr.flush();
                return 2;
            }
            step = std.fmt.parseInt(u32, rest[i], 10) catch {
                try stderr.print("error: invalid --step '{s}'\n", .{rest[i]});
                try stderr.flush();
                return 2;
            };
        } else if (std.mem.eql(u8, arg, "--time-var")) {
            i += 1;
            if (i >= rest.len or rest[i].len == 0) {
                try stderr.writeAll("error: --time-var requires a name or index\n");
                try stderr.flush();
                return 2;
            }
            time_var = rest[i];
        } else if (std.mem.startsWith(u8, arg, "-")) {
            try stderr.print("error: unknown flag '{s}' for inspect\n", .{arg});
            try stderr.flush();
            return 2;
        } else if (path == null) {
            path = arg;
        } else {
            try stderr.print("error: unexpected argument '{s}'\n", .{arg});
            try stderr.flush();
            return 2;
        }
    }

    const input_path = path orelse {
        try stderr.writeAll("error: inspect requires <path-or-zip>\n");
        try stderr.flush();
        return 2;
    };

    const t0 = std.Io.Clock.Timestamp.now(io, .awake);
    var seq = dataset_sequence.DatasetSequence.open(io, gpa, input_path) catch |err| {
        try stderr.print("error: failed to inspect '{s}': {s}\n", .{ input_path, @errorName(err) });
        try stderr.flush();
        return 1;
    };
    defer seq.deinit();

    // Listing `TimeValue` / CSV time columns needs every step parsed once: done for
    // `--all-steps` (which parses them anyway) and single files (after `parse_ms` is
    // taken); otherwise only when `--time-var` names a source missing from the base axes.
    if (all_steps) {
        seq.scanTimeSources(io) catch |err| {
            try stderr.print("error: failed to inspect '{s}': {s}\n", .{ input_path, @errorName(err) });
            try stderr.flush();
            return 1;
        };
    }
    if (time_var) |tv| {
        if (!try selectTimeVariable(io, &seq, tv, stderr)) return 2;
    }

    if (all_steps) {
        const total = seq.stepCount();
        if (json) {
            try stdout.print("{{\"source_kind\":\"{s}\",\"total_steps\":{d},\"steps\":[", .{ @tagName(seq.kind), total });
        } else {
            try stdout.print("source_kind: {s}\ntotal_steps: {d}\n", .{ @tagName(seq.kind), total });
            const axis = seq.timeAxis();
            try stdout.print("time_variable: {s} ({s}); available:", .{ axis.name, axis.kind.label() });
            for (axis.available_sources) |src| try stdout.print(" {s}", .{src.name});
            try stdout.writeByte('\n');
        }

        var idx: u32 = 0;
        while (idx < total) : (idx += 1) {
            const meta = try seq.stepMeta(idx);
            var mesh = seq.loadStepMesh(io, gpa, idx) catch |err| {
                try stderr.print("error: failed to inspect step {d} of '{s}': {s}\n", .{ idx, input_path, @errorName(err) });
                try stderr.flush();
                return 1;
            };
            defer mesh.deinit(gpa);

            const bbox = mesh.computeBoundingBox();
            const srange = mesh.computeScalarRange();
            const dataset_format = mcp_server.stepDatasetFormat(io, gpa, &seq, idx);
            if (json) {
                if (idx > 0) try stdout.writeByte(',');
                try stdout.print("{{\"step\":{d},\"time\":", .{idx});
                try dataset_summary.writeJsonTimeRaw(stdout, meta.time_value, meta.time_float32);
                try stdout.writeAll(",\"label\":");
                try writeJsonEscaped(stdout, meta.label);
                try stdout.print(
                    ",\"format\":\"{s}\",\"bytes\":{d},\"vertices\":{d},\"cells\":{d},\"bbox_min\":[{d:.6},{d:.6},{d:.6}],\"bbox_max\":[{d:.6},{d:.6},{d:.6}],\"scalar_range\":[{d:.6},{d:.6}]",
                    .{
                        formatFromMeshFormat(meta.format).label(),
                        meta.uncompressed_size,
                        mesh.vertexCount(),
                        mesh.cellCount(),
                        bbox.min[0],
                        bbox.min[1],
                        bbox.min[2],
                        bbox.max[0],
                        bbox.max[1],
                        bbox.max[2],
                        srange.min,
                        srange.max,
                    },
                );
                try writeInspectJsonExtras(gpa, stdout, &mesh, dataset_format, null);
                try stdout.writeByte('}');
            } else {
                try stdout.print("  [{d}] t=", .{idx});
                try dataset_summary.writeTimeText(stdout, meta.time_value, meta.time_float32);
                try stdout.print(
                    " label={s} format={s} vertices={d} cells={d} scalar=[{d:.4}, {d:.4}] dataset={s} scalar_fields={d}\n",
                    .{
                        meta.label,
                        formatFromMeshFormat(meta.format).label(),
                        mesh.vertexCount(),
                        mesh.cellCount(),
                        srange.min,
                        srange.max,
                        dataset_format,
                        mesh.scalar_fields.fieldCount(),
                    },
                );
            }
        }
        const elapsed_ms = nsToMs(t0.untilNow(io).raw.nanoseconds);
        if (json) {
            try stdout.writeAll("],\"time_variable\":");
            var jw: std.json.Stringify = .{ .writer = stdout };
            try mcp_server.writeTimeVariableJson(&jw, &seq);
            try stdout.print(",\"elapsed_ms\":{d:.3}}}\n", .{elapsed_ms});
        } else {
            try stdout.print("elapsed_ms:  {d:.3}\n", .{elapsed_ms});
        }
        try stdout.flush();
        return 0;
    }

    var loaded = loadMeshFromSequenceStep(io, gpa, &seq, step) catch |err| {
        try stderr.print("error: failed to inspect '{s}': {s}\n", .{ input_path, @errorName(err) });
        try stderr.flush();
        return 1;
    };
    defer loaded.deinit(gpa);
    loaded.parse_ns = t0.untilNow(io).raw.nanoseconds;
    loaded.dataset_format = mcp_server.stepDatasetFormat(io, gpa, &seq, step);
    if (seq.stepCount() == 1) {
        // Keeps the active axis; only adds the scanned candidates to the listing.
        seq.scanTimeSources(io) catch |err| {
            try stderr.print("error: failed to inspect '{s}': {s}\n", .{ input_path, @errorName(err) });
            try stderr.flush();
            return 1;
        };
    }

    const bbox = loaded.mesh.computeBoundingBox();
    const srange = loaded.mesh.computeScalarRange();
    const parse_ms = nsToMs(loaded.parse_ns);

    if (json) {
        try stdout.print(
            "{{\"format\":\"{s}\",\"bytes\":{d},\"vertices\":{d},\"cells\":{d},\"has_scalar\":{},\"step\":{d},\"total_steps\":{d},\"bbox_min\":[{d:.6},{d:.6},{d:.6}],\"bbox_max\":[{d:.6},{d:.6},{d:.6}],\"scalar_range\":[{d:.6},{d:.6}],\"parse_ms\":{d:.3}",
            .{
                loaded.format.label(),
                loaded.file_bytes,
                loaded.mesh.vertexCount(),
                loaded.mesh.cellCount(),
                loaded.mesh.has_scalar,
                loaded.step_index,
                loaded.total_steps,
                bbox.min[0],
                bbox.min[1],
                bbox.min[2],
                bbox.max[0],
                bbox.max[1],
                bbox.max[2],
                srange.min,
                srange.max,
                parse_ms,
            },
        );
        try stdout.writeAll(",\"time\":");
        try dataset_summary.writeJsonTimeRaw(stdout, loaded.step_time, loaded.step_time_float32);
        try writeInspectJsonExtras(gpa, stdout, &loaded.mesh, loaded.dataset_format, &seq);
        try stdout.writeAll("}\n");
    } else {
        try stdout.print(
            \\format:       {s}
            \\file_bytes:   {d}
            \\vertices:     {d}
            \\cells:        {d}
            \\has_scalar:   {}
            \\bbox_min:     [{d:.6}, {d:.6}, {d:.6}]
            \\bbox_max:     [{d:.6}, {d:.6}, {d:.6}]
            \\scalar_range: [{d:.6}, {d:.6}]
            \\parse_ms:     {d:.3}
            \\
        ,
            .{
                loaded.format.label(),
                loaded.file_bytes,
                loaded.mesh.vertexCount(),
                loaded.mesh.cellCount(),
                loaded.mesh.has_scalar,
                bbox.min[0],
                bbox.min[1],
                bbox.min[2],
                bbox.max[0],
                bbox.max[1],
                bbox.max[2],
                srange.min,
                srange.max,
                parse_ms,
            },
        );
        if (loaded.total_steps > 1) {
            try stdout.print("step:         {d}/{d} ({s})\n", .{ loaded.step_index, loaded.total_steps, loaded.label });
        }
        try writeInspectTextExtras(gpa, stdout, &loaded.mesh, loaded.dataset_format, &seq);
    }
    try stdout.flush();
    return 0;
}

fn runSlice(
    io: std.Io,
    gpa: std.mem.Allocator,
    rest: []const []const u8,
    stdout: *std.Io.Writer,
    stderr: *std.Io.Writer,
) !u8 {
    var path: ?[]const u8 = null;
    var axis: plane_slice.Axis = .z;
    var pos: f32 = 0.0;
    var tol: ?f32 = null;
    var out_path: ?[]const u8 = null;
    var step: u32 = 0;
    var scalar_spec: ?[]const u8 = null;

    var i: usize = 0;
    while (i < rest.len) : (i += 1) {
        const arg = rest[i];
        if (std.mem.eql(u8, arg, "--axis")) {
            i += 1;
            if (i >= rest.len) {
                try stderr.writeAll("error: --axis requires a value (x|y|z)\n");
                try stderr.flush();
                return 2;
            }
            axis = parseAxis(rest[i]) catch {
                try stderr.print("error: invalid --axis '{s}'\n", .{rest[i]});
                try stderr.flush();
                return 2;
            };
        } else if (std.mem.eql(u8, arg, "--pos")) {
            i += 1;
            if (i >= rest.len) {
                try stderr.writeAll("error: --pos requires a float value\n");
                try stderr.flush();
                return 2;
            }
            pos = parseFiniteF32(rest[i]) catch {
                try stderr.print("error: invalid --pos '{s}'\n", .{rest[i]});
                try stderr.flush();
                return 2;
            };
        } else if (std.mem.eql(u8, arg, "--tol")) {
            i += 1;
            if (i >= rest.len) {
                try stderr.writeAll("error: --tol requires a float value\n");
                try stderr.flush();
                return 2;
            }
            tol = parseFiniteF32(rest[i]) catch {
                try stderr.print("error: invalid --tol '{s}'\n", .{rest[i]});
                try stderr.flush();
                return 2;
            };
        } else if (std.mem.eql(u8, arg, "--out") or std.mem.eql(u8, arg, "-o")) {
            i += 1;
            if (i >= rest.len) {
                try stderr.writeAll("error: --out requires a file path\n");
                try stderr.flush();
                return 2;
            }
            out_path = rest[i];
        } else if (std.mem.eql(u8, arg, "--step")) {
            i += 1;
            if (i >= rest.len) {
                try stderr.writeAll("error: --step requires an integer\n");
                try stderr.flush();
                return 2;
            }
            step = std.fmt.parseInt(u32, rest[i], 10) catch {
                try stderr.print("error: invalid --step '{s}'\n", .{rest[i]});
                try stderr.flush();
                return 2;
            };
        } else if (std.mem.eql(u8, arg, "--scalar")) {
            i += 1;
            if (i >= rest.len or rest[i].len == 0) {
                try stderr.writeAll("error: --scalar requires name, point:name, or cell:name\n");
                try stderr.flush();
                return 2;
            }
            scalar_spec = rest[i];
        } else if (std.mem.startsWith(u8, arg, "-")) {
            try stderr.print("error: unknown flag '{s}' for slice\n", .{arg});
            try stderr.flush();
            return 2;
        } else if (path == null) {
            path = arg;
        } else {
            try stderr.print("error: unexpected argument '{s}'\n", .{arg});
            try stderr.flush();
            return 2;
        }
    }

    const input_path = path orelse {
        try stderr.writeAll("error: slice requires <path-or-zip>\n");
        try stderr.flush();
        return 2;
    };

    var loaded = loadMeshFromDatasetStep(io, gpa, input_path, step) catch |err| {
        try stderr.print("error: failed to load '{s}': {s}\n", .{ input_path, @errorName(err) });
        try stderr.flush();
        return 1;
    };
    defer loaded.deinit(gpa);

    // The selected field becomes the scalar written to the slice output.
    var active_scalar: ?usize = null;
    if (scalar_spec) |spec| {
        active_scalar = (try applyScalarSpec(gpa, &loaded.mesh, spec, stderr)) orelse return 2;
    }

    const t_slice0 = std.Io.Clock.Timestamp.now(io, .awake);
    const plane = plane_slice.Plane.fromAxisPos(axis, pos);
    var sliced = plane_slice.sliceMesh(gpa, &loaded.mesh, plane, .{ .slab_tolerance = tol, .active_scalar = active_scalar }) catch |err| {
        try stderr.print("error: slice failed: {s}\n", .{@errorName(err)});
        try stderr.flush();
        return 1;
    };
    defer sliced.deinit(gpa);
    const slice_ms = nsToMs(t_slice0.untilNow(io).raw.nanoseconds);

    if (out_path) |op| {
        writeMeshToPath(io, &sliced.mesh, op) catch |err| {
            try stderr.print("error: failed to write sliced output '{s}': {s}\n", .{ op, @errorName(err) });
            try stderr.flush();
            return 1;
        };
    }

    try stdout.print(
        \\axis:                  {s}
        \\pos:                   {d:.6}
        \\intersection_points:   {d}
        \\intersection_segments: {d}
        \\bbox_min:              [{d:.6}, {d:.6}, {d:.6}]
        \\bbox_max:              [{d:.6}, {d:.6}, {d:.6}]
        \\scalar_range:          [{d:.6}, {d:.6}]
        \\parse_ms:              {d:.3}
        \\slice_ms:              {d:.3}
        \\
    ,
        .{
            @tagName(axis),
            pos,
            sliced.stats.intersection_points,
            sliced.stats.intersection_segments,
            sliced.stats.bbox.min[0],
            sliced.stats.bbox.min[1],
            sliced.stats.bbox.min[2],
            sliced.stats.bbox.max[0],
            sliced.stats.bbox.max[1],
            sliced.stats.bbox.max[2],
            sliced.stats.scalar_range.min,
            sliced.stats.scalar_range.max,
            nsToMs(loaded.parse_ns),
            slice_ms,
        },
    );
    if (out_path) |op| {
        try stdout.print("output_written:        {s}\n", .{op});
    }
    try stdout.flush();
    return 0;
}

fn runConvert(
    io: std.Io,
    gpa: std.mem.Allocator,
    rest: []const []const u8,
    stdout: *std.Io.Writer,
    stderr: *std.Io.Writer,
) !u8 {
    var input_arg: ?[]const u8 = null;
    var output_arg: ?[]const u8 = null;
    var step: u32 = 0;

    var i: usize = 0;
    while (i < rest.len) : (i += 1) {
        const arg = rest[i];
        if (std.mem.eql(u8, arg, "-o") or std.mem.eql(u8, arg, "--out")) {
            i += 1;
            if (i >= rest.len) {
                try stderr.writeAll("error: -o requires an output path\n");
                try stderr.flush();
                return 2;
            }
            output_arg = rest[i];
        } else if (std.mem.eql(u8, arg, "--step")) {
            i += 1;
            if (i >= rest.len) {
                try stderr.writeAll("error: --step requires an integer\n");
                try stderr.flush();
                return 2;
            }
            step = std.fmt.parseInt(u32, rest[i], 10) catch {
                try stderr.print("error: invalid --step '{s}'\n", .{rest[i]});
                try stderr.flush();
                return 2;
            };
        } else if (std.mem.startsWith(u8, arg, "-")) {
            try stderr.print("error: unknown flag '{s}' for convert\n", .{arg});
            try stderr.flush();
            return 2;
        } else if (input_arg == null) {
            input_arg = arg;
        } else if (output_arg == null) {
            output_arg = arg;
        } else {
            try stderr.print("error: unexpected argument '{s}'\n", .{arg});
            try stderr.flush();
            return 2;
        }
    }

    const input_path = input_arg orelse {
        try stderr.writeAll("error: convert requires <path-or-zip> [-o] <output.csv|output.vtk>\n");
        try stderr.flush();
        return 2;
    };
    const output_path = output_arg orelse {
        try stderr.writeAll("error: convert requires <output.csv|output.vtk>\n");
        try stderr.flush();
        return 2;
    };

    var loaded = loadMeshFromDatasetStep(io, gpa, input_path, step) catch |err| {
        try stderr.print("error: failed to load '{s}': {s}\n", .{ input_path, @errorName(err) });
        try stderr.flush();
        return 1;
    };
    defer loaded.deinit(gpa);

    writeMeshToPath(io, &loaded.mesh, output_path) catch |err| {
        try stderr.print("error: failed to write '{s}': {s}\n", .{ output_path, @errorName(err) });
        try stderr.flush();
        return 1;
    };

    try stdout.print(
        "converted {s} ({s}, {d} vertices, {d} cells) -> {s}\n",
        .{ input_path, loaded.format.label(), loaded.mesh.vertexCount(), loaded.mesh.cellCount(), output_path },
    );
    try stdout.flush();
    return 0;
}

const SliceJobPos = struct {
    axis: plane_slice.Axis,
    pos: f32,
};

const OwnedSliceResult = struct {
    result: plane_slice.SliceResult,
    gpa: std.mem.Allocator,
};

const SliceQueue = job_queue.JobQueue(SliceJobPos, OwnedSliceResult);

fn sliceJobPosEql(a: SliceJobPos, b: SliceJobPos) bool {
    return a.axis == b.axis and a.pos == b.pos;
}

fn deinitOwnedSliceResult(owned: OwnedSliceResult) void {
    var r = owned.result;
    r.deinit(owned.gpa);
}

const SliceWorkerCtx = struct {
    queue: *SliceQueue,
    source: *const soa.SoaMesh,
    gpa: std.mem.Allocator,
    io: std.Io,
};

const CancelCtx = struct {
    queue: *const SliceQueue,
    epoch: u64,
};

fn isSliceJobCancelled(ptr: *const anyopaque) bool {
    const ctx: *const CancelCtx = @ptrCast(@alignCast(ptr));
    return ctx.queue.shouldCancel(ctx.epoch);
}

fn sliceWorkerMain(ctx: *SliceWorkerCtx) void {
    while (ctx.queue.workerWaitAndStart(ctx.io)) |job| {
        const plane = plane_slice.Plane.fromAxisPos(job.pos.axis, job.pos.pos);
        var cancel_ctx = CancelCtx{
            .queue = ctx.queue,
            .epoch = job.epoch,
        };
        const res = plane_slice.sliceMesh(ctx.gpa, ctx.source, plane, .{
            .cancel_ctx = &cancel_ctx,
            .is_cancelled = isSliceJobCancelled,
        }) catch |err| {
            switch (err) {
                error.Cancelled => {
                    if (!ctx.queue.workerAckCancel(ctx.io, job.epoch)) {
                        _ = ctx.queue.workerFinish(ctx.io, job.epoch, .{
                            .result = .{
                                .mesh = .empty,
                                .stats = .{
                                    .intersection_points = 0,
                                    .intersection_segments = 0,
                                    .bbox = .empty,
                                    .scalar_range = .{ .min = 0, .max = 0 },
                                },
                            },
                            .gpa = ctx.gpa,
                        });
                    }
                },
                else => {
                    _ = ctx.queue.workerFinish(ctx.io, job.epoch, .{
                        .result = .{
                            .mesh = .empty,
                            .stats = .{
                                .intersection_points = 0,
                                .intersection_segments = 0,
                                .bbox = .empty,
                                .scalar_range = .{ .min = 0, .max = 0 },
                            },
                        },
                        .gpa = ctx.gpa,
                    });
                },
            }
            continue;
        };

        _ = ctx.queue.workerFinish(ctx.io, job.epoch, .{
            .result = res,
            .gpa = ctx.gpa,
        });
    }
}

const WindowSliceCtx = struct {
    queue: *SliceQueue,
    io: std.Io,
    axis: plane_slice.Axis,
    pos: f32,
    step: f32,
};

fn onWindowSliceDelta(user_ctx: ?*anyopaque, delta: f32) void {
    const ptr = user_ctx orelse return;
    const ctx: *WindowSliceCtx = @ptrCast(@alignCast(ptr));
    ctx.pos += delta * ctx.step;
    _ = ctx.queue.userMoveSlider(ctx.io, .{
        .axis = ctx.axis,
        .pos = ctx.pos,
    });
}

/// `zvr` / `zvr view` with nothing to open and no display (D2): usage on `stdout`, exit 0.
fn welcomeWithoutDisplay(stdout: *std.Io.Writer) !u8 {
    try printUsage(stdout);
    try stdout.flush();
    return 0;
}

fn runView(
    io: std.Io,
    gpa: std.mem.Allocator,
    rest: []const []const u8,
    stdout: *std.Io.Writer,
    stderr: *std.Io.Writer,
) !u8 {
    // Multiple positional paths form ONE sequential timeseries layer (`openPaths`).
    var paths: std.ArrayList([]const u8) = .empty;
    defer paths.deinit(gpa);
    // Each `--layer <path>` is one extra overlay layer.
    var layer_paths: std.ArrayList([]const u8) = .empty;
    defer layer_paths.deinit(gpa);
    var headless = false;
    var prefer_software = false;
    // `--ffmpeg <path>` (`EXP-014`); the Studio's video exports use it.
    var ffmpeg_opt: ?[]const u8 = null;
    var width: u32 = 1280;
    var height: u32 = 720;
    var width_set = false;
    var height_set = false;
    var fps: f32 = 15.0;
    var frames_opt: ?u32 = null;
    var yaw_deg: f32 = 35.0;
    var pitch_deg: f32 = 22.0;
    var axis: plane_slice.Axis = .z;
    var pos: ?f32 = null;
    var out_ppm: ?[]const u8 = null;
    var disp = DisplayCliOptions{};
    var cmp: ComparisonCliOptions = .{};
    defer cmp.deinit(gpa);

    var i: usize = 0;
    while (i < rest.len) : (i += 1) {
        switch (try parseDisplayFlag(&disp, rest, &i, stderr)) {
            .consumed => continue,
            .failed => return 2,
            .not_matched => {},
        }
        switch (try parseComparisonFlag(gpa, &cmp, rest, &i, stderr)) {
            .consumed => continue,
            .failed => return 2,
            .not_matched => {},
        }
        switch (try parseLayerFlag(gpa, &layer_paths, rest, &i, stderr)) {
            .consumed => continue,
            .failed => return 2,
            .not_matched => {},
        }
        switch (try parseFfmpegFlag(rest, &i, &ffmpeg_opt, stderr)) {
            .consumed => continue,
            .failed => return 2,
            .not_matched => {},
        }
        const arg = rest[i];
        if (std.mem.eql(u8, arg, "--headless")) {
            headless = true;
        } else if (std.mem.eql(u8, arg, "--software")) {
            prefer_software = true;
        } else if (std.mem.eql(u8, arg, "--width")) {
            i += 1;
            if (i >= rest.len) {
                try stderr.writeAll("error: --width requires an integer\n");
                try stderr.flush();
                return 2;
            }
            width = std.fmt.parseInt(u32, rest[i], 10) catch {
                try stderr.print("error: invalid --width '{s}'\n", .{rest[i]});
                try stderr.flush();
                return 2;
            };
            width = std.math.clamp(width, 64, 7680);
            width_set = true;
        } else if (std.mem.eql(u8, arg, "--height")) {
            i += 1;
            if (i >= rest.len) {
                try stderr.writeAll("error: --height requires an integer\n");
                try stderr.flush();
                return 2;
            }
            height = std.fmt.parseInt(u32, rest[i], 10) catch {
                try stderr.print("error: invalid --height '{s}'\n", .{rest[i]});
                try stderr.flush();
                return 2;
            };
            height = std.math.clamp(height, 64, 4320);
            height_set = true;
        } else if (std.mem.eql(u8, arg, "--fps")) {
            i += 1;
            if (i >= rest.len) {
                try stderr.writeAll("error: --fps requires a float\n");
                try stderr.flush();
                return 2;
            }
            fps = parseViewFps(rest[i]) orelse {
                try stderr.print("error: invalid --fps '{s}' (expected 5..120)\n", .{rest[i]});
                try stderr.flush();
                return 2;
            };
        } else if (std.mem.eql(u8, arg, "--frames")) {
            i += 1;
            if (i >= rest.len) {
                try stderr.writeAll("error: --frames requires an integer\n");
                try stderr.flush();
                return 2;
            }
            var parsed_frames = std.fmt.parseInt(u32, rest[i], 10) catch {
                try stderr.print("error: invalid --frames '{s}'\n", .{rest[i]});
                try stderr.flush();
                return 2;
            };
            if (parsed_frames == 0) parsed_frames = 1;
            frames_opt = parsed_frames;
        } else if (std.mem.eql(u8, arg, "--yaw")) {
            i += 1;
            if (i >= rest.len) {
                try stderr.writeAll("error: --yaw requires a float\n");
                try stderr.flush();
                return 2;
            }
            yaw_deg = parseFiniteF32(rest[i]) catch {
                try stderr.print("error: invalid --yaw '{s}'\n", .{rest[i]});
                try stderr.flush();
                return 2;
            };
        } else if (std.mem.eql(u8, arg, "--pitch")) {
            i += 1;
            if (i >= rest.len) {
                try stderr.writeAll("error: --pitch requires a float\n");
                try stderr.flush();
                return 2;
            }
            pitch_deg = parseFiniteF32(rest[i]) catch {
                try stderr.print("error: invalid --pitch '{s}'\n", .{rest[i]});
                try stderr.flush();
                return 2;
            };
        } else if (std.mem.eql(u8, arg, "--axis")) {
            i += 1;
            if (i >= rest.len) {
                try stderr.writeAll("error: --axis requires x|y|z\n");
                try stderr.flush();
                return 2;
            }
            axis = parseAxis(rest[i]) catch {
                try stderr.print("error: invalid --axis '{s}'\n", .{rest[i]});
                try stderr.flush();
                return 2;
            };
        } else if (std.mem.eql(u8, arg, "--pos")) {
            i += 1;
            if (i >= rest.len) {
                try stderr.writeAll("error: --pos requires a float\n");
                try stderr.flush();
                return 2;
            }
            pos = parseFiniteF32(rest[i]) catch {
                try stderr.print("error: invalid --pos '{s}'\n", .{rest[i]});
                try stderr.flush();
                return 2;
            };
        } else if (std.mem.eql(u8, arg, "--out") or std.mem.eql(u8, arg, "-o")) {
            i += 1;
            if (i >= rest.len) {
                try stderr.writeAll("error: --out requires a .ppm path\n");
                try stderr.flush();
                return 2;
            }
            out_ppm = rest[i];
        } else if (std.mem.startsWith(u8, arg, "-")) {
            try stderr.print("error: unknown flag '{s}' for view\n", .{arg});
            try stderr.flush();
            return 2;
        } else {
            try paths.append(gpa, arg);
        }
    }
    // Positional paths form layer 0; each `--layer` adds one more.
    const layer_count = @as(usize, @intFromBool(paths.items.len > 0)) + layer_paths.items.len;
    if (!try cmp.checkIndices(layer_count, stderr)) return 2;

    // Studio GUI path (including zero-arg welcome screen) when not forced --headless.
    if (!headless) {
        var studio_vk = vk_context.VkContext.init(gpa, .{
            .enable_validation = true,
            .require_validation = false,
            .prefer_software = prefer_software,
            .width = width,
            .height = height,
        }) catch |err| {
            try stderr.print("error: Vulkan initialization failed: {s}\n", .{@errorName(err)});
            try stderr.flush();
            return 1;
        };
        defer studio_vk.deinit();

        // `runStudioWindow` starts from the context's display settings.
        _ = studio_vk.setDisplayConfig(disp.display);

        const norm_pos: f32 = if (pos) |p| std.math.clamp(p, 0.0, 1.0) else 0.5;
        // `initial_paths` carries every positional path (one sequential layer) and
        // `layer_paths` the `--layer` overlays; `first_path` stays for the window title.
        const first_path: ?[]const u8 = if (paths.items.len > 0) paths.items[0] else null;
        const appearances: []const layer_manager.LayerAppearance = if (cmp.overrides.items.len == 0) &.{} else blk: {
            const apps = try gpa.alloc(layer_manager.LayerAppearance, layer_count);
            for (apps, 0..) |*a, k| a.* = cmp.appearanceFor(k);
            break :blk apps;
        };
        defer if (appearances.len > 0) gpa.free(appearances);
        var ff_arena_state = std.heap.ArenaAllocator.init(gpa);
        defer ff_arena_state.deinit();
        const gui_ffmpeg = try resolveFfmpegCandidates(ff_arena_state.allocator(), io, ffmpeg_opt);
        if (studio_host.runStudioWindow(&studio_vk, io, gpa, first_path, .{
            .initial_slice_enabled = pos != null,
            .initial_slice_axis = axis,
            .initial_slice_pos = norm_pos,
            .initial_fps = fps,
            .max_frames = frames_opt,
            .prefer_software = prefer_software,
            .font_bytes = gen_interface_ttf,
            .initial_scalar = disp.scalar,
            .initial_time_var = disp.time_var,
            .initial_paths = paths.items,
            .layer_paths = layer_paths.items,
            .initial_comparison = cmp.config,
            .initial_layer_appearances = appearances,
            .initial_auto_space_x = cmp.auto_space_x,
            .ffmpeg_candidates = gui_ffmpeg.candidates,
            .ffmpeg_path_missing = gui_ffmpeg.path_missing,
        })) |stats| {
            try stdout.print(
                \\device:            {s}
                \\mode:              studio_gui
                \\frames:            {d}
                \\final_step:        {d}
                \\validation_errors: {d}
                \\
            ,
                .{
                    studio_vk.deviceName(),
                    stats.frames_rendered,
                    stats.final_step,
                    stats.validation_errors,
                },
            );
            try stdout.flush();
            return if (stats.validation_errors == 0) 0 else 1;
        } else |err| switch (err) {
            error.DisplayUnavailable => {
                // D2: welcome screen without a display (CI, SSH) prints usage, exit 0.
                if (paths.items.len == 0 and layer_paths.items.len == 0) return welcomeWithoutDisplay(stdout);
                if (paths.items.len == 0) {
                    try stderr.writeAll("error: X11 display unavailable for GUI welcome mode (pass <file> --headless for offscreen rendering)\n");
                    try stderr.flush();
                    return 1;
                }
            },
            else => {
                try stderr.print("error: Studio GUI failed: {s}\n", .{@errorName(err)});
                try stderr.flush();
                return 1;
            },
        }
    }

    if (paths.items.len == 0) {
        try stderr.writeAll("error: view --headless requires <path-or-zip>\n");
        try stderr.flush();
        return 2;
    }
    // Of the comparison flags, only `--time-sync` applies here, and as in `zvr export`
    // only with `--layer`; it is never warned about (`028` FR-005).
    var not_applied = cmp;
    not_applied.config.time_sync = .step_index;
    if (not_applied.hasSettings()) {
        try stderr.writeAll("warning: comparison flags (--layout, --color-scale, --compare-hud, --layer-*, --auto-space-x) are not applied to view --headless; use zvr export\n");
        try stderr.flush();
    }
    const input_path = paths.items[0];

    const frames = frames_opt orelse 5;
    const off_w: u32 = if (width_set) width else 320;
    const off_h: u32 = if (height_set) height else 240;

    // With `--layer`, the time flags decide the steps as for `export` (`028` FR-005).
    const layered = layer_paths.items.len > 0;
    var lm: layer_manager.LayerManager = .{};
    defer lm.deinit(gpa);
    var single_seq: ?dataset_sequence.DatasetSequence = null;
    defer if (single_seq) |*s| s.deinit();
    if (layered) {
        _ = lm.addFromPaths(io, gpa, paths.items, null) catch |err| {
            try stderr.print("error: failed to load '{s}': {s}\n", .{ input_path, @errorName(err) });
            try stderr.flush();
            return 1;
        };
        for (layer_paths.items) |layer_path| {
            const one_path = [_][]const u8{layer_path};
            _ = lm.addFromPaths(io, gpa, &one_path, null) catch |err| {
                try stderr.print("error: failed to open layer '{s}': {s}\n", .{ layer_path, @errorName(err) });
                try stderr.flush();
                return 1;
            };
        }
        lm.comparison.time_sync = cmp.config.time_sync;
        if (disp.time_var) |tv| {
            if (!try selectTimeVariableForLayers(io, gpa, &lm, tv, stderr)) return 2;
        } else {
            try lm.rebuildTimeTimeline(gpa);
        }
    } else {
        single_seq = (if (paths.items.len >= 2)
            dataset_sequence.DatasetSequence.openPaths(io, gpa, paths.items)
        else
            dataset_sequence.DatasetSequence.open(io, gpa, input_path)) catch |err| {
            try stderr.print("error: failed to load '{s}': {s}\n", .{ input_path, @errorName(err) });
            try stderr.flush();
            return 1;
        };
        if (disp.time_var) |tv| {
            if (!try selectTimeVariable(io, &single_seq.?, tv, stderr)) return 2;
        }
    }
    const seq: *dataset_sequence.DatasetSequence = if (layered) &lm.layers.items[0].seq else &single_seq.?;
    // `null`: the base layer has not started at the first time.
    const base_step: ?u32 = if (layered) lm.resolveLocalStep(0, 0) else 0;

    var loaded = loadMeshFromSequenceStep(io, gpa, seq, base_step orelse 0) catch |err| {
        try stderr.print("error: failed to load '{s}': {s}\n", .{ input_path, @errorName(err) });
        try stderr.flush();
        return 1;
    };
    defer loaded.deinit(gpa);

    if (disp.scalar) |spec| {
        disp.display.active_scalar_idx = (try applyScalarSpec(gpa, &loaded.mesh, spec, stderr)) orelse return 2;
    }

    var vk_ctx = vk_context.VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = false,
        .prefer_software = prefer_software or headless,
        .width = off_w,
        .height = off_h,
    }) catch |err| {
        try stderr.print("error: Vulkan initialization failed: {s}\n", .{@errorName(err)});
        try stderr.flush();
        return 1;
    };
    defer vk_ctx.deinit();

    // Display first: the wireframe edge buffer is built by `uploadSoaMesh`.
    _ = vk_ctx.setDisplayConfig(disp.display);
    try vk_ctx.uploadSoaMesh(gpa, &loaded.mesh);

    // The slice goes through the first layer drawn.
    var drawn_bbox: ?soa.BoundingBox = null;
    if (base_step != null) {
        drawn_bbox = loaded.mesh.computeBoundingBox();
    } else {
        try vk_ctx.setSlotVisible(0, false);
    }

    // `--layer` overlays go into slots 1.. and are drawn with the base; one that
    // has not started at the first time is not drawn.
    for (layer_paths.items, 1..) |layer_path, slot| {
        const step = lm.resolveLocalStep(slot, 0) orelse continue;
        var layer_mesh = lm.layers.items[slot].seq.loadStepMesh(io, gpa, step) catch |err| {
            try stderr.print("error: failed to load layer '{s}': {s}\n", .{ layer_path, @errorName(err) });
            try stderr.flush();
            return 1;
        };
        defer layer_mesh.deinit(gpa);
        try vk_ctx.ensureSlotCount(slot + 1);
        try vk_ctx.uploadSoaMeshToSlot(gpa, slot, &layer_mesh);
        if (drawn_bbox == null) drawn_bbox = layer_mesh.computeBoundingBox();
    }

    const bbox = drawn_bbox orelse loaded.mesh.computeBoundingBox();
    const center = bbox.center();
    const ext = bbox.extent();
    const axis_idx: usize = @intFromEnum(axis);
    const default_pos = center[axis_idx];
    const target_pos = pos orelse default_pos;

    const initial_pos = SliceJobPos{
        .axis = axis,
        .pos = bbox.min[axis_idx] - 1.0,
    };
    var queue = SliceQueue.init(initial_pos, sliceJobPosEql, deinitOwnedSliceResult);
    defer queue.deinit();

    var worker_ctx = SliceWorkerCtx{
        .queue = &queue,
        .source = &loaded.mesh,
        .gpa = gpa,
        .io = io,
    };
    const worker_thread = try std.Thread.spawn(.{}, sliceWorkerMain, .{&worker_ctx});
    var joined = false;
    errdefer if (!joined) {
        queue.requestShutdown(io);
        worker_thread.join();
    };

    const base_yaw = yaw_deg * (std.math.pi / 180.0);
    const base_pitch = pitch_deg * (std.math.pi / 180.0);

    var rendered_rgba: ?[]u8 = null;
    defer if (rendered_rgba) |buf| gpa.free(buf);

    var f: u32 = 0;
    while (f < frames) : (f += 1) {
        const alpha = if (frames <= 1) @as(f32, 1.0) else @as(f32, @floatFromInt(f)) / @as(f32, @floatFromInt(frames - 1));
        const cur_pos = (bbox.min[axis_idx] + ext[axis_idx] * 0.1) * (1.0 - alpha) + target_pos * alpha;
        _ = queue.userMoveSlider(io, .{ .axis = axis, .pos = cur_pos });

        if (rendered_rgba) |prev| {
            gpa.free(prev);
            rendered_rgba = null;
        }
        const cur_plane = plane_slice.Plane.fromAxisPos(axis, cur_pos);
        rendered_rgba = try vk_ctx.renderOffscreenFrame(gpa, .{
            .camera = .{
                .yaw_rad = base_yaw + alpha * 0.4,
                .pitch_rad = base_pitch,
                .zoom = 1.0,
            },
            .slice_plane = .{ cur_plane.a, cur_plane.b, cur_plane.c, cur_plane.d },
            .slice_enabled = true,
            // Keep the pre-003 3 px unless `--point-size` was given.
            .point_size = if (disp.point_size_set) null else 3.0,
        });
    }

    _ = queue.userMoveSlider(io, .{ .axis = axis, .pos = target_pos });
    queue.waitForQuiescence(io);
    try queue.checkInvariants(io);

    var final_slice_points: usize = 0;
    var final_slice_cells: usize = 0;
    queue.mutex.lockUncancelable(io);
    if (queue.rendered_result) |owned| {
        final_slice_points = owned.result.stats.intersection_points;
        final_slice_cells = owned.result.stats.intersection_segments;
    }
    queue.mutex.unlock(io);

    if (out_ppm) |ppm_path| {
        if (rendered_rgba) |rgba| {
            // 026: written under a temporary name and renamed on success, so a
            // failed write leaves no partial file and keeps one of the same name.
            var stage = try staged_output.Staged.begin(io, gpa, ppm_path, .file, null);
            defer stage.deinit();
            vk_context.VkContext.writePpm(io, stage.path(), rgba, off_w, off_h) catch |err| {
                stage.discard();
                return err;
            };
            try stage.commit(null);
        }
    }

    const snap = queue.snapshot(io);
    queue.requestShutdown(io);
    worker_thread.join();
    joined = true;

    const val_errors = vk_ctx.validationErrorCount();
    try stdout.print(
        \\device:            {s}
        \\mode:              headless_offscreen
        \\vertices:          {d}
        \\cells:             {d}
        \\frames:            {d}
        \\slice_axis:        {s}
        \\slice_pos:         {d:.6}
        \\slice_points:      {d}
        \\slice_cells:       {d}
        \\job_latest_epoch:  {d}
        \\job_rendered_epoch:{d}
        \\validation_errors: {d}
        \\
    ,
        .{
            vk_ctx.deviceName(),
            loaded.mesh.vertexCount(),
            loaded.mesh.cellCount(),
            frames,
            @tagName(axis),
            target_pos,
            final_slice_points,
            final_slice_cells,
            snap.latest_epoch,
            snap.rendered_epoch,
            val_errors,
        },
    );
    var bg_buf: [8]u8 = undefined;
    try stdout.print(
        \\representation:    {s}
        \\theme:             {s}
        \\background:        {s}
        \\time_variable:     {s}
        \\
    ,
        .{
            @tagName(disp.display.representation),
            @tagName(disp.display.theme),
            mcp_server.backgroundLabel(&bg_buf, disp.display),
            if (layered) shownTimeAxisName(&lm) else seq.timeAxis().name,
        },
    );
    if (disp.scalar) |spec| {
        try stdout.print("active_scalar:     {s}\n", .{spec});
    }
    if (layer_paths.items.len > 0) {
        try stdout.print("layers:            {d}\n", .{layer_paths.items.len + 1});
    }
    if (out_ppm) |ppm_path| {
        try stdout.print("ppm_written:       {s}\n", .{ppm_path});
    }
    try stdout.flush();
    return if (val_errors == 0) 0 else 1;
}

fn runExport(
    io: std.Io,
    gpa: std.mem.Allocator,
    rest: []const []const u8,
    stdout: *std.Io.Writer,
    stderr: *std.Io.Writer,
) !u8 {
    var path: ?[]const u8 = null;
    var out_path: ?[]const u8 = null;
    var prefer_software = false;
    var frames_explicit = false;
    // A video that ffmpeg cannot write is an error unless `--ffmpeg-fallback png-seq` (FR-005a).
    var cfg = video_exporter.ExportConfig{ .ffmpeg_fallback = .fail };
    // `--mode`; `null` lets `resolveOutputPlan` decide from the format and the steps (FR-012).
    var mode_opt: ?video_exporter.AnimationMode = null;
    // `--ffmpeg <path>` (`EXP-014`).
    var ffmpeg_opt: ?[]const u8 = null;
    var ff_arena_state = std.heap.ArenaAllocator.init(gpa);
    defer ff_arena_state.deinit();
    var disp = DisplayCliOptions{};
    // Each `--layer <path>` is one extra overlay layer on top of `<path>` (layer 0).
    var layer_paths: std.ArrayList([]const u8) = .empty;
    defer layer_paths.deinit(gpa);
    var cmp: ComparisonCliOptions = .{};
    defer cmp.deinit(gpa);

    var i: usize = 0;
    while (i < rest.len) : (i += 1) {
        switch (try parseDisplayFlag(&disp, rest, &i, stderr)) {
            .consumed => continue,
            .failed => return 2,
            .not_matched => {},
        }
        switch (try parseComparisonFlag(gpa, &cmp, rest, &i, stderr)) {
            .consumed => continue,
            .failed => return 2,
            .not_matched => {},
        }
        switch (try parseExportFormatFlag(&cfg, rest, &i, stderr)) {
            .consumed => continue,
            .failed => return 2,
            .not_matched => {},
        }
        switch (try parseLayerFlag(gpa, &layer_paths, rest, &i, stderr)) {
            .consumed => continue,
            .failed => return 2,
            .not_matched => {},
        }
        switch (try parseFfmpegFlag(rest, &i, &ffmpeg_opt, stderr)) {
            .consumed => continue,
            .failed => return 2,
            .not_matched => {},
        }
        const arg = rest[i];
        if (applyHudFlag(&cfg, arg)) continue;
        if (std.mem.eql(u8, arg, "-o") or std.mem.eql(u8, arg, "--out")) {
            i += 1;
            if (i >= rest.len) {
                try stderr.writeAll("error: -o requires an output path\n");
                try stderr.flush();
                return 2;
            }
            out_path = rest[i];
        } else if (std.mem.eql(u8, arg, "--mode")) {
            i += 1;
            if (i >= rest.len) {
                try stderr.writeAll("error: --mode requires snapshot|timeseries|turntable|slice-sweep\n");
                try stderr.flush();
                return 2;
            }
            mode_opt = parseExportMode(rest[i]) catch {
                try stderr.print("error: invalid --mode '{s}'\n", .{rest[i]});
                try stderr.flush();
                return 2;
            };
        } else if (std.mem.eql(u8, arg, "--width")) {
            i += 1;
            if (i >= rest.len) {
                try stderr.writeAll("error: --width requires an integer\n");
                try stderr.flush();
                return 2;
            }
            cfg.width = std.fmt.parseInt(u32, rest[i], 10) catch {
                try stderr.print("error: invalid --width '{s}'\n", .{rest[i]});
                try stderr.flush();
                return 2;
            };
        } else if (std.mem.eql(u8, arg, "--height")) {
            i += 1;
            if (i >= rest.len) {
                try stderr.writeAll("error: --height requires an integer\n");
                try stderr.flush();
                return 2;
            }
            cfg.height = std.fmt.parseInt(u32, rest[i], 10) catch {
                try stderr.print("error: invalid --height '{s}'\n", .{rest[i]});
                try stderr.flush();
                return 2;
            };
        } else if (std.mem.eql(u8, arg, "--fps")) {
            i += 1;
            if (i >= rest.len) {
                try stderr.writeAll("error: --fps requires an integer\n");
                try stderr.flush();
                return 2;
            }
            cfg.fps = std.fmt.parseInt(u32, rest[i], 10) catch {
                try stderr.print("error: invalid --fps '{s}'\n", .{rest[i]});
                try stderr.flush();
                return 2;
            };
        } else if (std.mem.eql(u8, arg, "--frames")) {
            i += 1;
            if (i >= rest.len) {
                try stderr.writeAll("error: --frames requires an integer\n");
                try stderr.flush();
                return 2;
            }
            cfg.frame_count = std.fmt.parseInt(u32, rest[i], 10) catch {
                try stderr.print("error: invalid --frames '{s}'\n", .{rest[i]});
                try stderr.flush();
                return 2;
            };
            frames_explicit = true;
        } else if (std.mem.eql(u8, arg, "--preset")) {
            i += 1;
            if (i >= rest.len) {
                try stderr.writeAll("error: --preset requires isometric|front|top|side|fit\n");
                try stderr.flush();
                return 2;
            }
            cfg.preset = parsePreset(rest[i]) catch {
                try stderr.print("error: invalid --preset '{s}'\n", .{rest[i]});
                try stderr.flush();
                return 2;
            };
        } else if (std.mem.eql(u8, arg, "--yaw")) {
            i += 1;
            if (i >= rest.len) {
                try stderr.writeAll("error: --yaw requires a float\n");
                try stderr.flush();
                return 2;
            }
            cfg.yaw_deg = parseFiniteF32(rest[i]) catch {
                try stderr.print("error: invalid --yaw '{s}'\n", .{rest[i]});
                try stderr.flush();
                return 2;
            };
        } else if (std.mem.eql(u8, arg, "--pitch")) {
            i += 1;
            if (i >= rest.len) {
                try stderr.writeAll("error: --pitch requires a float\n");
                try stderr.flush();
                return 2;
            }
            cfg.pitch_deg = parseFiniteF32(rest[i]) catch {
                try stderr.print("error: invalid --pitch '{s}'\n", .{rest[i]});
                try stderr.flush();
                return 2;
            };
        } else if (std.mem.eql(u8, arg, "--zoom")) {
            i += 1;
            if (i >= rest.len) {
                try stderr.writeAll("error: --zoom requires a float\n");
                try stderr.flush();
                return 2;
            }
            cfg.zoom = parseFiniteF32(rest[i]) catch {
                try stderr.print("error: invalid --zoom '{s}'\n", .{rest[i]});
                try stderr.flush();
                return 2;
            };
        } else if (std.mem.eql(u8, arg, "--slice-axis")) {
            i += 1;
            if (i >= rest.len) {
                try stderr.writeAll("error: --slice-axis requires x|y|z\n");
                try stderr.flush();
                return 2;
            }
            cfg.slice_axis = parseAxis(rest[i]) catch {
                try stderr.print("error: invalid --slice-axis '{s}'\n", .{rest[i]});
                try stderr.flush();
                return 2;
            };
            cfg.slice_enabled = true;
        } else if (std.mem.eql(u8, arg, "--slice-pos")) {
            i += 1;
            if (i >= rest.len) {
                try stderr.writeAll("error: --slice-pos requires a float in [0, 1]\n");
                try stderr.flush();
                return 2;
            }
            cfg.slice_pos = parseFiniteF32(rest[i]) catch {
                try stderr.print("error: invalid --slice-pos '{s}'\n", .{rest[i]});
                try stderr.flush();
                return 2;
            };
            cfg.slice_enabled = true;
        } else if (std.mem.eql(u8, arg, "--step")) {
            i += 1;
            if (i >= rest.len) {
                try stderr.writeAll("error: --step requires an integer\n");
                try stderr.flush();
                return 2;
            }
            cfg.step = std.fmt.parseInt(u32, rest[i], 10) catch {
                try stderr.print("error: invalid --step '{s}'\n", .{rest[i]});
                try stderr.flush();
                return 2;
            };
        } else if (std.mem.eql(u8, arg, "--software")) {
            prefer_software = true;
        } else if (std.mem.startsWith(u8, arg, "-")) {
            try stderr.print("error: unknown flag '{s}' for export\n", .{arg});
            try stderr.flush();
            return 2;
        } else if (path == null) {
            path = arg;
        } else {
            try stderr.print("error: unexpected argument '{s}'\n", .{arg});
            try stderr.flush();
            return 2;
        }
    }

    const input_path = path orelse {
        try stderr.writeAll("error: export requires <path-or-zip>\n");
        try stderr.flush();
        return 2;
    };
    const output_path = out_path orelse {
        try stderr.writeAll("error: export requires -o <output>\n");
        try stderr.flush();
        return 2;
    };
    // `<path>` is layer 0; each `--layer` adds one more.
    if (!try cmp.checkIndices(1 + layer_paths.items.len, stderr)) return 2;

    // With `--layer` or a `--layer-*` setting, `<path>` becomes layer 0 of a
    // `LayerManager` that owns every sequence; otherwise the single sequence is
    // exported as before.
    const layered = layer_paths.items.len > 0 or cmp.overrides.items.len > 0;
    var lm: layer_manager.LayerManager = .{};
    defer lm.deinit(gpa);
    var single_seq: ?dataset_sequence.DatasetSequence = null;
    defer if (single_seq) |*s| s.deinit();
    if (layered) {
        const base_paths = [_][]const u8{input_path};
        _ = lm.addFromPaths(io, gpa, &base_paths, null) catch |err| {
            try stderr.print("error: failed to open '{s}': {s}\n", .{ input_path, @errorName(err) });
            try stderr.flush();
            return 1;
        };
        for (layer_paths.items) |layer_path| {
            const one_path = [_][]const u8{layer_path};
            _ = lm.addFromPaths(io, gpa, &one_path, null) catch |err| {
                try stderr.print("error: failed to open layer '{s}': {s}\n", .{ layer_path, @errorName(err) });
                try stderr.flush();
                return 1;
            };
        }
        cmp.applyToManager(&lm);
        cfg.layers = &lm;
    } else {
        single_seq = dataset_sequence.DatasetSequence.open(io, gpa, input_path) catch |err| {
            try stderr.print("error: failed to open '{s}': {s}\n", .{ input_path, @errorName(err) });
            try stderr.flush();
            return 1;
        };
    }
    // Taken after every layer is added: `addFromPaths` may move the layer list.
    const seq: *dataset_sequence.DatasetSequence = if (layered) &lm.layers.items[0].seq else &single_seq.?;

    // Time labels and `time_value` sync timelines follow the active time variable (`018` FR-001/FR-002).
    if (disp.time_var) |tv| {
        if (layered) {
            if (!try selectTimeVariableForLayers(io, gpa, &lm, tv, stderr)) return 2;
        } else {
            if (!try selectTimeVariable(io, seq, tv, stderr)) return 2;
        }
    } else if (layered) {
        try lm.rebuildTimeTimeline(gpa);
    }
    // After the time flags, so the steps measured are the ones drawn (`028` FR-012).
    if (layered and cmp.auto_space_x) {
        autoSpaceLayersAtStep(io, gpa, &lm, cfg.step) catch |err| {
            try stderr.print("error: --auto-space-x failed to load a layer: {s}\n", .{@errorName(err)});
            try stderr.flush();
            return 1;
        };
    }

    // The shared timeline of all layers (`globalTotalSteps` handles both `step_index` and `time_value`).
    const total_steps: u32 = if (layered) lm.globalTotalSteps() else seq.stepCount();

    // Format, mode, and the folder of a PNG sequence from `--format`, `--mode`, and
    // `-o` (`contracts/cli-and-mcp.md` 1), before anything is written or Vulkan starts.
    const plan = video_exporter.resolveOutputPlan(
        cfg.format,
        mode_opt,
        output_path,
        video_exporter.isExistingDir(io, output_path),
        video_exporter.native_path_type,
        total_steps,
    ) catch |err| {
        var msg_buf: [video_exporter.unknown_extension_buf_len]u8 = undefined;
        const msg = if (err == error.UnknownOutputExtension)
            video_exporter.formatUnknownExtension(&msg_buf, output_path, .cli)
        else
            @errorName(err);
        try stderr.print("error: export failed: {s}\n", .{msg});
        try stderr.flush();
        return 1;
    };
    plan.applyTo(&cfg);

    cfg.frame_count = video_exporter.resolveFrameCount(if (frames_explicit) cfg.frame_count else null, cfg.mode, total_steps);

    if (disp.scalar) |spec| {
        if (seq.stepCount() == 0) {
            try stderr.print("error: export failed: {s}\n", .{@errorName(error.EmptyDataset)});
            try stderr.flush();
            return 1;
        }
        var probe = seq.loadStepMesh(io, gpa, @min(cfg.step, seq.stepCount() - 1)) catch |err| {
            try stderr.print("error: failed to load '{s}': {s}\n", .{ input_path, @errorName(err) });
            try stderr.flush();
            return 1;
        };
        defer probe.deinit(gpa);
        disp.display.active_scalar_idx = dataset_sequence.findScalarField(&probe, spec) orelse {
            try stderr.print("error: unknown scalar field '{s}'\n", .{spec});
            try stderr.flush();
            return 2;
        };
        // `exportMedia` resolves the spec again for every step it loads.
        cfg.active_scalar_spec = spec;
    }

    // Reject invalid settings (format vs. mode, JPG quality, CRF per codec, ...) before Vulkan starts.
    video_exporter.validateConfig(cfg, output_path, total_steps) catch |err| {
        try stderr.print("error: export failed: {s}\n", .{@errorName(err)});
        try stderr.flush();
        return 1;
    };
    const resolved_format = video_exporter.resolveFormat(cfg, output_path) catch |err| {
        try stderr.print("error: export failed: {s}\n", .{@errorName(err)});
        try stderr.flush();
        return 1;
    };
    if (cfg.video_codec != null and resolved_format.kind() != .video) {
        try stderr.print("error: --codec requires mp4|webm|mkv output (resolved format: {s})\n", .{resolved_format.cliName()});
        try stderr.flush();
        return 2;
    }

    var vk_ctx = vk_context.VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = false,
        .prefer_software = prefer_software,
        .width = cfg.width,
        .height = cfg.height,
    }) catch |err| {
        try stderr.print("error: Vulkan initialization failed: {s}\n", .{@errorName(err)});
        try stderr.flush();
        return 1;
    };
    defer vk_ctx.deinit();
    // `exportMedia` reads representation, background, point size, line width, and
    // the HUD theme from `vk_ctx.display`.
    _ = vk_ctx.setDisplayConfig(disp.display);

    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, gen_interface_ttf, 1024);
    defer overlay.deinit();

    const ffmpeg = try resolveFfmpegCandidates(ff_arena_state.allocator(), io, ffmpeg_opt);
    cfg.ffmpeg_candidates = ffmpeg.candidates;
    cfg.ffmpeg_path_missing = ffmpeg.path_missing;
    // `EXP-016`: H.264 / H.265 are not in the bundled ffmpeg.
    if (video_exporter.resolveFormat(cfg, output_path)) |format| {
        if (video_exporter.codecWarning(format, cfg.video_codec)) |warning| {
            try stderr.print("warning: {s}\n", .{warning});
            try stderr.flush();
        }
    } else |_| {}
    // A failed write is named by a sentence (FR-009); other failures by the error name.
    var write_failure: video_exporter.WriteFailure = .{};
    cfg.failure = &write_failure;
    var res = video_exporter.exportMedia(io, gpa, seq, &vk_ctx, &overlay, output_path, cfg, null) catch |err| {
        // Before the write failure: `FfmpegFailed` records the removed video too.
        if (try writeFfmpegFailure(gpa, stderr, err, cfg, resolved_format, output_path)) return 1;
        var msg_buf: [video_exporter.write_failure_buf_len]u8 = undefined;
        // The sentence is shared with the GUI: without its marks here (023 FR-015).
        const msg = video_exporter.formatWriteFailureText(&msg_buf, err, &write_failure) orelse @errorName(err);
        try stderr.print("error: export failed: {s}\n", .{msg});
        try stderr.flush();
        return 1;
    };
    defer res.deinit(gpa);
    // FR-011: `vector` kept more primitives than the limit.
    if (res.svg_over_limit) |info| {
        var warn_buf: [video_exporter.svg_over_limit_buf_len]u8 = undefined;
        try stderr.print("warning: {s}\n", .{video_exporter.formatSvgOverLimit(&warn_buf, info)});
        try stderr.flush();
    }

    const val_errors = vk_ctx.validationErrorCount();
    try stdout.print(
        \\output_path:       {s}
        \\actual_format:     {s}
        \\frames_written:    {d}
        \\elapsed_ms:        {d:.3}
        \\validation_errors: {d}
        \\
    ,
        .{
            res.output_path,
            @tagName(res.actual_format),
            res.frames_written,
            res.elapsed_ms,
            val_errors,
        },
    );
    try stdout.print(
        \\saved_full_path:   {s}
        \\requested_format:  {s}
        \\bytes_written:     {d}
        \\fallback_reason:   {s}
        \\time_variable:     {s}
        \\
    ,
        .{
            res.saved_full_path,
            res.requested_format.cliName(),
            res.bytes_written,
            @tagName(res.fallback_reason),
            seq.timeAxis().name,
        },
    );
    if (res.codec) |codec| try stdout.print("codec:             {s}\n", .{@tagName(codec)});
    if (res.encoder) |enc| try stdout.print("encoder:           {s}\n", .{enc.ffmpegName()});
    // `EXP-015`: which ffmpeg wrote the video (or was tried before a fallback).
    if (res.ffmpeg) |f| try stdout.print("ffmpeg:            {s} {s}\n", .{ f.source.jsonName(), f.path });
    if (res.svg_used_mode) |used| try stdout.print("svg_used_mode:     {s}\n", .{@tagName(used)});
    if (layered) try stdout.print("layers:            {d}\n", .{lm.layerCount()});
    try stdout.flush();
    return if (val_errors == 0) 0 else 1;
}

/// Name of the time axis `--time-var` chose: that of the first layer that has
/// it (`028` FR-012). Without `--time-var` it is the axis of layer 0.
fn shownTimeAxisName(lm: *const layer_manager.LayerManager) []const u8 {
    for (lm.layers.items) |*layer| {
        if (!layer.time_axis_missing) return layer.seq.timeAxis().name;
    }
    return dataset_sequence.sequence_index_name;
}

/// Writes the three lines of `contracts/cli-and-mcp.md` 1.1 for a video that
/// ffmpeg could not write under `--ffmpeg-fallback fail` and returns true; false
/// when `err` is not one of the three ffmpeg errors.
fn writeFfmpegFailure(
    gpa: std.mem.Allocator,
    stderr: *std.Io.Writer,
    err: anyerror,
    cfg: video_exporter.ExportConfig,
    format: video_exporter.ExportFormat,
    output_path: []const u8,
) !bool {
    var reason_buf: [64]u8 = undefined;
    const codec = video_exporter.resolveVideoCodec(format, cfg.video_codec) catch null;
    const reason = tool_options.ffmpegFailureReason(&reason_buf, err, codec) orelse return false;
    const frames_dir = try video_exporter.resolveSequenceDirAlloc(gpa, output_path);
    defer gpa.free(frames_dir);
    try stderr.print("error: export failed: {s}\ntried ffmpeg: ", .{reason});
    try tool_options.writeTriedFfmpeg(stderr, cfg.ffmpeg_candidates, cfg.ffmpeg_path_missing);
    try stderr.print("\nhint: add --ffmpeg-fallback png-seq to write a PNG sequence ({s}) instead\n", .{frames_dir});
    try stderr.flush();
    return true;
}

/// Parses one of the 003 export flags (`--format`, `--png-level`, `--jpg-quality`,
/// `--svg-mode`, `--svg-max-primitives`, `--codec`, `--crf`, `--encoder-preset`, `--loop`)
/// and `--ffmpeg-fallback` (012) at `rest[i.*]` into `cfg`, advancing `i` past its value.
fn parseExportFormatFlag(
    cfg: *video_exporter.ExportConfig,
    rest: []const []const u8,
    i: *usize,
    stderr: *std.Io.Writer,
) !FlagParse {
    const arg = rest[i.*];
    const Flag = enum { format, png_level, jpg_quality, svg_mode, svg_max_primitives, codec, crf, encoder_preset, loop, ffmpeg_fallback };
    const table = [_]struct { []const u8, Flag, []const u8 }{
        .{ "--format", .format, "png|jpg|ppm|svg|apng|gif|animated-svg|png-seq|mp4|webm|mkv" },
        .{ "--png-level", .png_level, "store|fast|default|best" },
        .{ "--jpg-quality", .jpg_quality, "1..100" },
        .{ "--svg-mode", .svg_mode, "auto|vector|hybrid" },
        .{ "--svg-max-primitives", .svg_max_primitives, "a positive integer" },
        .{ "--codec", .codec, "h264|h265|vp9|av1" },
        .{ "--crf", .crf, "0..63" },
        .{ "--encoder-preset", .encoder_preset, "fast|medium|slow" },
        .{ "--loop", .loop, "0..65535 (0 = forever)" },
        .{ "--ffmpeg-fallback", .ffmpeg_fallback, "fail or png-seq" },
    };
    const entry = for (table) |e| {
        if (std.mem.eql(u8, arg, e[0])) break e;
    } else return .not_matched;

    i.* += 1;
    if (i.* >= rest.len) {
        try stderr.print("error: {s} requires {s}\n", .{ arg, entry[2] });
        try stderr.flush();
        return .failed;
    }
    const value = rest[i.*];

    const ok = switch (entry[1]) {
        .format => if (video_exporter.ExportFormat.parse(value)) |f| blk: {
            cfg.format = f;
            break :blk true;
        } else false,
        .png_level => if (png_writer.PngCompressionLevel.parse(value)) |level| blk: {
            cfg.png_compression = level;
            break :blk true;
        } else false,
        .jpg_quality => if (std.fmt.parseInt(u8, value, 10)) |q| blk: {
            cfg.jpeg_quality = q;
            break :blk q >= 1 and q <= 100;
        } else |_| false,
        .svg_mode => if (svg_writer.SvgMode.parse(value)) |mode| blk: {
            cfg.svg_mode = mode;
            break :blk true;
        } else false,
        .svg_max_primitives => if (std.fmt.parseInt(u32, value, 10)) |n| blk: {
            cfg.svg_max_vector_primitives = n;
            break :blk n > 0;
        } else |_| false,
        .codec => if (video_exporter.VideoCodec.parse(value)) |codec| blk: {
            cfg.video_codec = codec;
            break :blk true;
        } else false,
        .crf => if (std.fmt.parseInt(u8, value, 10)) |crf| blk: {
            cfg.crf = crf;
            break :blk crf <= 63;
        } else |_| false,
        .encoder_preset => if (video_exporter.EncoderPreset.parse(value)) |preset| blk: {
            cfg.encoder_preset = preset;
            break :blk true;
        } else false,
        .loop => if (std.fmt.parseInt(u16, value, 10)) |loop| blk: {
            cfg.loop_count = loop;
            break :blk true;
        } else |_| false,
        .ffmpeg_fallback => if (video_exporter.FfmpegFallback.parse(value, .cli)) |policy| blk: {
            cfg.ffmpeg_fallback = policy;
            break :blk true;
        } else false,
    };
    if (!ok) {
        try stderr.print("error: invalid {s} '{s}' (expected {s})\n", .{ arg, value, entry[2] });
        try stderr.flush();
        return .failed;
    }
    return .consumed;
}

fn runMcp(
    io: std.Io,
    gpa: std.mem.Allocator,
    rest: []const []const u8,
    stderr: *std.Io.Writer,
) !u8 {
    var prefer_software = false;
    // `--ffmpeg <path>` (`EXP-014`). MCP tools take no ffmpeg path argument, so a
    // client cannot start an arbitrary program.
    var ffmpeg_opt: ?[]const u8 = null;
    var i: usize = 0;
    while (i < rest.len) : (i += 1) {
        switch (try parseFfmpegFlag(rest, &i, &ffmpeg_opt, stderr)) {
            .consumed => continue,
            .failed => return 2,
            .not_matched => {},
        }
        const arg = rest[i];
        if (std.mem.eql(u8, arg, "--software")) {
            prefer_software = true;
        } else {
            try stderr.print("error: unknown flag '{s}' for mcp\n", .{arg});
            try stderr.flush();
            return 2;
        }
    }

    var ff_arena_state = std.heap.ArenaAllocator.init(gpa);
    defer ff_arena_state.deinit();
    const ffmpeg = try resolveFfmpegCandidates(ff_arena_state.allocator(), io, ffmpeg_opt);
    try mcp_server.runStdio(io, gpa, gen_interface_ttf, prefer_software, ffmpeg);
    return 0;
}

test "classifyLaunch: --ffmpeg first starts the GUI with the rest (EXP-014)" {
    const k = classifyLaunch(&.{ "zvr", "--ffmpeg", "/opt/ff/ffmpeg", "model.vtu" });
    try std.testing.expectEqual(@as(usize, 3), k.direct_view.len);
    try std.testing.expectEqualStrings("--ffmpeg", k.direct_view[0]);
    try std.testing.expect(!launchWantsConsole(k, &.{ "zvr", "--ffmpeg", "/opt/ff/ffmpeg", "model.vtu" }));
    try std.testing.expect(classifyLaunch(&.{ "zvr", "--frobnicate" }) == .unknown_flag);
}

test "cli inspect slice convert and headless view e2e" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const csv_content =
        \\# sample point cloud
        \\x,y,z,scalar
        \\0.0,0.0,0.5,10.0
        \\1.0,0.0,0.5,20.0
        \\0.5,1.0,0.5,30.0
        \\0.5,0.5,1.0,40.0
        \\
    ;
    try tmp.dir.writeFile(io, .{ .sub_path = "sample.csv", .data = csv_content });

    const vtk_content =
        \\# vtk DataFile Version 4.2
        \\tetra test
        \\ASCII
        \\DATASET UNSTRUCTURED_GRID
        \\POINTS 4 float
        \\0 0 0
        \\1 0 0
        \\0 1 0
        \\0 0 1
        \\CELLS 1 5
        \\4 0 1 2 3
        \\CELL_TYPES 1
        \\10
        \\POINT_DATA 4
        \\SCALARS temp float 1
        \\LOOKUP_TABLE default
        \\100.0
        \\200.0
        \\300.0
        \\400.0
        \\
    ;
    try tmp.dir.writeFile(io, .{ .sub_path = "tetra.vtk", .data = vtk_content });

    var tmp_dir_path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const tmp_dir_len = try tmp.dir.realPath(io, &tmp_dir_path_buf);
    const tmp_dir_path = tmp_dir_path_buf[0..tmp_dir_len];

    const csv_path = try std.fmt.allocPrint(gpa, "{s}/sample.csv", .{tmp_dir_path});
    defer gpa.free(csv_path);
    const vtk_path = try std.fmt.allocPrint(gpa, "{s}/tetra.vtk", .{tmp_dir_path});
    defer gpa.free(vtk_path);
    const out_csv = try std.fmt.allocPrint(gpa, "{s}/converted.csv", .{tmp_dir_path});
    defer gpa.free(out_csv);
    const out_slice_vtk = try std.fmt.allocPrint(gpa, "{s}/sliced.vtk", .{tmp_dir_path});
    defer gpa.free(out_slice_vtk);
    const out_ppm = try std.fmt.allocPrint(gpa, "{s}/render.ppm", .{tmp_dir_path});
    defer gpa.free(out_ppm);

    var out_aw: std.Io.Writer.Allocating = .init(gpa);
    defer out_aw.deinit();
    var err_aw: std.Io.Writer.Allocating = .init(gpa);
    defer err_aw.deinit();

    // 1. inspect --json on CSV
    {
        const argv = [_][]const u8{ "zvr", "inspect", csv_path, "--json" };
        const rc = try run(io, gpa, &argv, &out_aw.writer, &err_aw.writer);
        try std.testing.expectEqual(@as(u8, 0), rc);
        try std.testing.expect(std.mem.indexOf(u8, out_aw.written(), "\"vertices\":4") != null);
        out_aw.clearRetainingCapacity();
        err_aw.clearRetainingCapacity();
    }

    // 2. slice on VTK tetrahedron
    {
        const argv = [_][]const u8{ "zvr", "slice", vtk_path, "--axis", "z", "--pos", "0.5", "--out", out_slice_vtk };
        const rc = try run(io, gpa, &argv, &out_aw.writer, &err_aw.writer);
        try std.testing.expectEqual(@as(u8, 0), rc);
        try std.testing.expect(std.mem.indexOf(u8, out_aw.written(), "intersection_points:   3") != null);
        out_aw.clearRetainingCapacity();
        err_aw.clearRetainingCapacity();
    }

    // 3. convert VTK -> CSV and inspect converted CSV
    {
        const argv = [_][]const u8{ "zvr", "convert", vtk_path, out_csv };
        const rc = try run(io, gpa, &argv, &out_aw.writer, &err_aw.writer);
        try std.testing.expectEqual(@as(u8, 0), rc);
        out_aw.clearRetainingCapacity();

        const argv2 = [_][]const u8{ "zvr", "inspect", out_csv };
        const rc2 = try run(io, gpa, &argv2, &out_aw.writer, &err_aw.writer);
        try std.testing.expectEqual(@as(u8, 0), rc2);
        try std.testing.expect(std.mem.indexOf(u8, out_aw.written(), "vertices:     4") != null);
        out_aw.clearRetainingCapacity();
        err_aw.clearRetainingCapacity();
    }

    // 4. view --headless with JobQueue + Vulkan 1.4 llvmpipe
    {
        const argv = [_][]const u8{
            "zvr",
            "view",
            vtk_path,
            "--headless",
            "--software",
            "--frames",
            "4",
            "--axis",
            "z",
            "--pos",
            "0.5",
            "--out",
            out_ppm,
        };
        const rc = try run(io, gpa, &argv, &out_aw.writer, &err_aw.writer);
        try std.testing.expectEqual(@as(u8, 0), rc);
        try std.testing.expect(std.mem.indexOf(u8, out_aw.written(), "validation_errors: 0") != null);
        try std.testing.expect(std.mem.indexOf(u8, out_aw.written(), "slice_points:      3") != null);
        out_aw.clearRetainingCapacity();
        err_aw.clearRetainingCapacity();
    }

    // 026: `--out` is written under a temporary name and renamed; a write that
    // fails keeps a file of the same name. Permissions only bind a regular user.
    {
        const ppm = try std.Io.Dir.cwd().readFileAlloc(io, out_ppm, gpa, .limited(64 * 1024 * 1024));
        defer gpa.free(ppm);
        try std.testing.expect(std.mem.startsWith(u8, ppm, "P6"));
        const temp = try staged_output.tempPathAlloc(gpa, out_ppm);
        defer gpa.free(temp);
        try std.testing.expect(!testPathExists(io, temp));
        if (builtin.os.tag == .linux and std.os.linux.geteuid() != 0) {
            const keep_dir = try std.fmt.allocPrint(gpa, "{s}/ro_keep", .{tmp_dir_path});
            defer gpa.free(keep_dir);
            try std.Io.Dir.cwd().createDirPath(io, keep_dir);
            const keep = try std.fmt.allocPrint(gpa, "{s}/a.ppm", .{keep_dir});
            defer gpa.free(keep);
            try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = keep, .data = "keep me" });
            const keep_dir_z = try gpa.dupeSentinel(u8, keep_dir, 0);
            defer gpa.free(keep_dir_z);
            try std.testing.expectEqual(@as(c_int, 0), std.c.chmod(keep_dir_z, 0o555));
            defer _ = std.c.chmod(keep_dir_z, 0o755);
            const argv = [_][]const u8{ "zvr", "view", vtk_path, "--headless", "--software", "--frames", "1", "--out", keep };
            if (run(io, gpa, &argv, &out_aw.writer, &err_aw.writer)) |rc| {
                try std.testing.expect(rc != 0);
            } else |_| {}
            const kept = try std.Io.Dir.cwd().readFileAlloc(io, keep, gpa, .limited(64));
            defer gpa.free(kept);
            try std.testing.expectEqualStrings("keep me", kept);
            out_aw.clearRetainingCapacity();
            err_aw.clearRetainingCapacity();
        } else {
            std.debug.print("026 view --out permission: 未確認（root では chmod が効かない）\n", .{});
        }
    }

    // 5. Missing file exits safely with status 1
    {
        const argv = [_][]const u8{ "zvr", "inspect", "/tmp/does_not_exist_zvr_999.vtk" };
        const rc = try run(io, gpa, &argv, &out_aw.writer, &err_aw.writer);
        try std.testing.expectEqual(@as(u8, 1), rc);
        try std.testing.expect(std.mem.indexOf(u8, err_aw.written(), "error:") != null);
    }
}

fn writeTestZipEntry(
    gpa: std.mem.Allocator,
    out: *std.ArrayList(u8),
    cd: *std.ArrayList(u8),
    name: []const u8,
    data: []const u8,
) !void {
    const local_off: u32 = @intCast(out.items.len);
    const crc = std.hash.Crc32.hash(data);
    const sz: u32 = @intCast(data.len);
    const nlen: u16 = @intCast(name.len);

    var lfh: [30]u8 = undefined;
    @memcpy(lfh[0..4], "PK\x03\x04");
    std.mem.writeInt(u16, lfh[4..6], 20, .little);
    std.mem.writeInt(u16, lfh[6..8], 0, .little);
    std.mem.writeInt(u16, lfh[8..10], 0, .little); // store
    std.mem.writeInt(u16, lfh[10..12], 0, .little);
    std.mem.writeInt(u16, lfh[12..14], 0, .little);
    std.mem.writeInt(u32, lfh[14..18], crc, .little);
    std.mem.writeInt(u32, lfh[18..22], sz, .little);
    std.mem.writeInt(u32, lfh[22..26], sz, .little);
    std.mem.writeInt(u16, lfh[26..28], nlen, .little);
    std.mem.writeInt(u16, lfh[28..30], 0, .little);
    try out.appendSlice(gpa, &lfh);
    try out.appendSlice(gpa, name);
    try out.appendSlice(gpa, data);

    var cdfh: [46]u8 = undefined;
    @memcpy(cdfh[0..4], "PK\x01\x02");
    std.mem.writeInt(u16, cdfh[4..6], 20, .little);
    std.mem.writeInt(u16, cdfh[6..8], 20, .little);
    std.mem.writeInt(u16, cdfh[8..10], 0, .little);
    std.mem.writeInt(u16, cdfh[10..12], 0, .little);
    std.mem.writeInt(u16, cdfh[12..14], 0, .little);
    std.mem.writeInt(u16, cdfh[14..16], 0, .little);
    std.mem.writeInt(u32, cdfh[16..20], crc, .little);
    std.mem.writeInt(u32, cdfh[20..24], sz, .little);
    std.mem.writeInt(u32, cdfh[24..28], sz, .little);
    std.mem.writeInt(u16, cdfh[28..30], nlen, .little);
    std.mem.writeInt(u16, cdfh[30..32], 0, .little);
    std.mem.writeInt(u16, cdfh[32..34], 0, .little);
    std.mem.writeInt(u16, cdfh[34..36], 0, .little);
    std.mem.writeInt(u16, cdfh[36..38], 0, .little);
    std.mem.writeInt(u32, cdfh[38..42], 0, .little);
    std.mem.writeInt(u32, cdfh[42..46], local_off, .little);
    try cd.appendSlice(gpa, &cdfh);
    try cd.appendSlice(gpa, name);
}

test "cli zip inspect, export png/sequence e2e" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const step1 =
        \\# vtk DataFile Version 4.2
        \\step1
        \\ASCII
        \\DATASET UNSTRUCTURED_GRID
        \\POINTS 4 float
        \\0 0 0
        \\1 0 0
        \\0 1 0
        \\0 0 1
        \\CELLS 1 5
        \\4 0 1 2 3
        \\CELL_TYPES 1
        \\10
        \\POINT_DATA 4
        \\SCALARS temp float 1
        \\LOOKUP_TABLE default
        \\10 20 30 40
        \\
    ;
    const step2 =
        \\# vtk DataFile Version 4.2
        \\step2
        \\ASCII
        \\DATASET UNSTRUCTURED_GRID
        \\POINTS 4 float
        \\0 0 0
        \\1 0 0
        \\0 1 0
        \\0 0 1
        \\CELLS 1 5
        \\4 0 1 2 3
        \\CELL_TYPES 1
        \\10
        \\POINT_DATA 4
        \\SCALARS temp float 1
        \\LOOKUP_TABLE default
        \\15 25 35 45
        \\
    ;
    const step10 =
        \\# vtk DataFile Version 4.2
        \\step10
        \\ASCII
        \\DATASET UNSTRUCTURED_GRID
        \\POINTS 4 float
        \\0 0 0
        \\1 0 0
        \\0 1 0
        \\0 0 1
        \\CELLS 1 5
        \\4 0 1 2 3
        \\CELL_TYPES 1
        \\10
        \\POINT_DATA 4
        \\SCALARS temp float 1
        \\LOOKUP_TABLE default
        \\50 60 70 80
        \\
    ;

    var zip_buf: std.ArrayList(u8) = .empty;
    defer zip_buf.deinit(gpa);
    var cd_buf: std.ArrayList(u8) = .empty;
    defer cd_buf.deinit(gpa);

    try writeTestZipEntry(gpa, &zip_buf, &cd_buf, "step_10.vtk", step10);
    try writeTestZipEntry(gpa, &zip_buf, &cd_buf, "step_2.vtk", step2);
    try writeTestZipEntry(gpa, &zip_buf, &cd_buf, "step_1.vtk", step1);

    const cd_off: u32 = @intCast(zip_buf.items.len);
    const cd_sz: u32 = @intCast(cd_buf.items.len);
    try zip_buf.appendSlice(gpa, cd_buf.items);
    var eocd: [22]u8 = undefined;
    @memcpy(eocd[0..4], "PK\x05\x06");
    std.mem.writeInt(u16, eocd[4..6], 0, .little);
    std.mem.writeInt(u16, eocd[6..8], 0, .little);
    std.mem.writeInt(u16, eocd[8..10], 3, .little);
    std.mem.writeInt(u16, eocd[10..12], 3, .little);
    std.mem.writeInt(u32, eocd[12..16], cd_sz, .little);
    std.mem.writeInt(u32, eocd[16..20], cd_off, .little);
    std.mem.writeInt(u16, eocd[20..22], 0, .little);
    try zip_buf.appendSlice(gpa, &eocd);

    try tmp.dir.writeFile(io, .{ .sub_path = "series.zip", .data = zip_buf.items });

    var tmp_dir_path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const tmp_dir_len = try tmp.dir.realPath(io, &tmp_dir_path_buf);
    const tmp_dir_path = tmp_dir_path_buf[0..tmp_dir_len];

    const zip_path = try std.fmt.allocPrint(gpa, "{s}/series.zip", .{tmp_dir_path});
    defer gpa.free(zip_path);
    const snap_png = try std.fmt.allocPrint(gpa, "{s}/snap.png", .{tmp_dir_path});
    defer gpa.free(snap_png);
    const anim_mp4 = try std.fmt.allocPrint(gpa, "{s}/anim.mp4", .{tmp_dir_path});
    defer gpa.free(anim_mp4);
    const sliced_vtk = try std.fmt.allocPrint(gpa, "{s}/sliced_s1.vtk", .{tmp_dir_path});
    defer gpa.free(sliced_vtk);

    var out_aw: std.Io.Writer.Allocating = .init(gpa);
    defer out_aw.deinit();
    var err_aw: std.Io.Writer.Allocating = .init(gpa);
    defer err_aw.deinit();

    // 1. inspect --all-steps --json on ZIP (verifies natural sort step_1 < step_2 < step_10)
    {
        const argv = [_][]const u8{ "zvr", "inspect", zip_path, "--all-steps", "--json" };
        const rc = try run(io, gpa, &argv, &out_aw.writer, &err_aw.writer);
        try std.testing.expectEqual(@as(u8, 0), rc);
        const s = out_aw.written();
        try std.testing.expect(std.mem.indexOf(u8, s, "\"total_steps\":3") != null);
        const p1 = std.mem.indexOf(u8, s, "step_1.vtk").?;
        const p2 = std.mem.indexOf(u8, s, "step_2.vtk").?;
        const p10 = std.mem.indexOf(u8, s, "step_10.vtk").?;
        try std.testing.expect(p1 < p2 and p2 < p10);
        out_aw.clearRetainingCapacity();
        err_aw.clearRetainingCapacity();
    }

    // 2. slice step 1 of ZIP
    {
        const argv = [_][]const u8{ "zvr", "slice", zip_path, "--step", "1", "--axis", "z", "--pos", "0.5", "-o", sliced_vtk };
        const rc = try run(io, gpa, &argv, &out_aw.writer, &err_aw.writer);
        try std.testing.expectEqual(@as(u8, 0), rc);
        try std.testing.expect(std.mem.indexOf(u8, out_aw.written(), "intersection_points:   3") != null);
        out_aw.clearRetainingCapacity();
        err_aw.clearRetainingCapacity();
    }

    // 3. export snapshot PNG with HUD
    {
        const argv = [_][]const u8{
            "zvr",
            "export",
            zip_path,
            "-o",
            snap_png,
            "--width",
            "320",
            "--height",
            "240",
            "--slice-axis",
            "z",
            "--slice-pos",
            "0.5",
            "--software",
        };
        const rc = try run(io, gpa, &argv, &out_aw.writer, &err_aw.writer);
        try std.testing.expectEqual(@as(u8, 0), rc);
        try std.testing.expect(std.mem.indexOf(u8, out_aw.written(), "validation_errors: 0") != null);
        try std.testing.expect(std.mem.indexOf(u8, out_aw.written(), "frames_written:    1") != null);
        const png_bytes = try tmp.dir.readFileAlloc(io, "snap.png", gpa, .limited(4 * 1024 * 1024));
        defer gpa.free(png_bytes);
        try std.testing.expect(png_bytes.len > 100);
        try std.testing.expectEqualSlices(u8, "\x89PNG\r\n\x1a\n", png_bytes[0..8]);
        out_aw.clearRetainingCapacity();
        err_aw.clearRetainingCapacity();
    }

    // 4. export timeseries video (MP4, or png_sequence with `--ffmpeg-fallback png-seq`)
    {
        const argv = [_][]const u8{
            "zvr",
            "export",
            zip_path,
            "-o",
            anim_mp4,
            "--mode",
            "timeseries",
            "--width",
            "160",
            "--height",
            "120",
            "--fps",
            "15",
            "--software",
            "--ffmpeg-fallback",
            "png-seq",
        };
        const rc = try run(io, gpa, &argv, &out_aw.writer, &err_aw.writer);
        try std.testing.expectEqual(@as(u8, 0), rc);
        try std.testing.expect(std.mem.indexOf(u8, out_aw.written(), "validation_errors: 0") != null);
        try std.testing.expect(std.mem.indexOf(u8, out_aw.written(), "frames_written:    3") != null);
        out_aw.clearRetainingCapacity();
        err_aw.clearRetainingCapacity();
    }
}

const test_vtp_poly =
    \\<?xml version="1.0"?>
    \\<VTKFile type="PolyData" version="1.0" byte_order="LittleEndian">
    \\  <PolyData>
    \\    <FieldData>
    \\      <DataArray type="Float64" Name="TimeValue" NumberOfTuples="1" format="ascii">2.5</DataArray>
    \\    </FieldData>
    \\    <Piece NumberOfPoints="4" NumberOfVerts="0" NumberOfLines="0" NumberOfStrips="0" NumberOfPolys="1">
    \\      <PointData Scalars="temperature">
    \\        <DataArray type="Float32" Name="temperature" format="ascii">1 2 3 4</DataArray>
    \\      </PointData>
    \\      <CellData>
    \\        <DataArray type="Float32" Name="cell_id" format="ascii">10</DataArray>
    \\      </CellData>
    \\      <Points>
    \\        <DataArray type="Float32" NumberOfComponents="3" format="ascii">0 0 0 1 0 0 1 1 0 0 1 0</DataArray>
    \\      </Points>
    \\      <Polys>
    \\        <DataArray type="Int32" Name="connectivity" format="ascii">0 1 2 3</DataArray>
    \\        <DataArray type="Int32" Name="offsets" format="ascii">4</DataArray>
    \\      </Polys>
    \\    </Piece>
    \\  </PolyData>
    \\</VTKFile>
    \\
;

const test_vtk_cells_time =
    \\# vtk DataFile Version 3.0
    \\cells with time
    \\ASCII
    \\DATASET UNSTRUCTURED_GRID
    \\FIELD FieldData 1
    \\TimeValue 1 1 double
    \\0.5
    \\POINTS 4 float
    \\0 0 0
    \\1 0 0
    \\0 1 0
    \\0 0 1
    \\CELLS 1 5
    \\4 0 1 2 3
    \\CELL_TYPES 1
    \\10
    \\CELL_DATA 1
    \\SCALARS pressure float 1
    \\LOOKUP_TABLE default
    \\7.5
    \\POINT_DATA 4
    \\SCALARS temp float 1
    \\LOOKUP_TABLE default
    \\100 200 300 400
    \\
;

test "detectFormat and loadMeshFromFile accept every VTK XML extension" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    try std.testing.expectEqual(Format.vtu_xml, detectFormat("a.vtp", ""));
    try std.testing.expectEqual(Format.vtu_xml, detectFormat("a.VTI", ""));
    try std.testing.expectEqual(Format.vtu_xml, detectFormat("dir/a.vts", ""));
    try std.testing.expectEqual(Format.vtu_xml, detectFormat("a.vtr", ""));
    try std.testing.expectEqual(Format.vtu_xml, detectFormat("a.vtu", ""));
    try std.testing.expectEqual(Format.vtk_legacy, detectFormat("a.vtk", ""));
    try std.testing.expectEqual(Format.csv, detectFormat("a.csv", ""));

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "poly.vtp", .data = test_vtp_poly });
    try tmp.dir.writeFile(io, .{ .sub_path = "cells.vtk", .data = test_vtk_cells_time });

    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir_len = try tmp.dir.realPath(io, &dir_buf);
    const vtp_path = try std.fmt.allocPrint(gpa, "{s}/poly.vtp", .{dir_buf[0..dir_len]});
    defer gpa.free(vtp_path);
    const vtk_path = try std.fmt.allocPrint(gpa, "{s}/cells.vtk", .{dir_buf[0..dir_len]});
    defer gpa.free(vtk_path);

    {
        var loaded = try loadMeshFromFile(io, gpa, vtp_path);
        defer loaded.deinit(gpa);
        try std.testing.expectEqualStrings("vtp_xml", loaded.dataset_format);
        try std.testing.expectEqual(@as(usize, 4), loaded.mesh.vertexCount());
        try std.testing.expectApproxEqAbs(@as(f64, 2.5), loaded.step_time, 1e-9);
    }
    {
        var loaded = try loadMeshFromFile(io, gpa, vtk_path);
        defer loaded.deinit(gpa);
        try std.testing.expectEqualStrings("vtk_unstructured_grid", loaded.dataset_format);
        try std.testing.expect(loaded.mesh.scalar_fields.findIndex(.cell, "pressure") != null);
    }
}

test "cli 003 inspect/slice extensions and rejection of invalid option values" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "poly.vtp", .data = test_vtp_poly });
    try tmp.dir.writeFile(io, .{ .sub_path = "cells.vtk", .data = test_vtk_cells_time });

    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir_len = try tmp.dir.realPath(io, &dir_buf);
    const dir_path = dir_buf[0..dir_len];
    const vtp_path = try std.fmt.allocPrint(gpa, "{s}/poly.vtp", .{dir_path});
    defer gpa.free(vtp_path);
    const vtk_path = try std.fmt.allocPrint(gpa, "{s}/cells.vtk", .{dir_path});
    defer gpa.free(vtk_path);
    const sliced_csv = try std.fmt.allocPrint(gpa, "{s}/sliced.csv", .{dir_path});
    defer gpa.free(sliced_csv);
    const out_png = try std.fmt.allocPrint(gpa, "{s}/never.png", .{dir_path});
    defer gpa.free(out_png);
    const out_mp4 = try std.fmt.allocPrint(gpa, "{s}/never.mp4", .{dir_path});
    defer gpa.free(out_mp4);
    const out_gif = try std.fmt.allocPrint(gpa, "{s}/never.gif", .{dir_path});
    defer gpa.free(out_gif);

    var out_aw: std.Io.Writer.Allocating = .init(gpa);
    defer out_aw.deinit();
    var err_aw: std.Io.Writer.Allocating = .init(gpa);
    defer err_aw.deinit();

    // 1. inspect --json on .vtp reports the XML kind, scalar fields, and topology.
    {
        const argv = [_][]const u8{ "zvr", "inspect", vtp_path, "--json" };
        try std.testing.expectEqual(@as(u8, 0), try run(io, gpa, &argv, &out_aw.writer, &err_aw.writer));
        const s = out_aw.written();
        try std.testing.expect(std.mem.indexOf(u8, s, "\"dataset_format\":\"vtp_xml\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, s, "\"id\":\"point:temperature\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, s, "\"id\":\"cell:cell_id\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, s, "\"recommended_repr\":\"surface\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, s, "\"time_variable\":{\"active\":") != null);
        const parsed = try std.json.parseFromSlice(std.json.Value, gpa, s, .{});
        defer parsed.deinit();
        try std.testing.expectEqual(@as(i64, 2), parsed.value.object.get("topology_summary").?.object.get("triangles").?.integer);
        out_aw.clearRetainingCapacity();
        err_aw.clearRetainingCapacity();
    }

    // 2. inspect --time-var TimeValue on a Legacy file with CELL_DATA.
    {
        const argv = [_][]const u8{ "zvr", "inspect", vtk_path, "--time-var", "TimeValue", "--json" };
        try std.testing.expectEqual(@as(u8, 0), try run(io, gpa, &argv, &out_aw.writer, &err_aw.writer));
        const s = out_aw.written();
        try std.testing.expect(std.mem.indexOf(u8, s, "\"dataset_format\":\"vtk_unstructured_grid\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, s, "\"id\":\"cell:pressure\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, s, "\"active\":\"TimeValue\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, s, "\"time\":0.5") != null);
        try std.testing.expect(std.mem.indexOf(u8, s, "\"time\":0.500000") == null);
        out_aw.clearRetainingCapacity();
        err_aw.clearRetainingCapacity();
    }

    // 3. Plain-text inspect keeps the existing lines and adds the new ones.
    {
        const argv = [_][]const u8{ "zvr", "inspect", vtk_path };
        try std.testing.expectEqual(@as(u8, 0), try run(io, gpa, &argv, &out_aw.writer, &err_aw.writer));
        const s = out_aw.written();
        try std.testing.expect(std.mem.indexOf(u8, s, "vertices:     4") != null);
        try std.testing.expect(std.mem.indexOf(u8, s, "dataset_format: vtk_unstructured_grid") != null);
        try std.testing.expect(std.mem.indexOf(u8, s, "  cell:pressure [7.500000, 7.500000]") != null);
        out_aw.clearRetainingCapacity();
        err_aw.clearRetainingCapacity();
    }

    // 4. slice --scalar cell:pressure writes the projected cell value.
    {
        const argv = [_][]const u8{ "zvr", "slice", vtk_path, "--axis", "z", "--pos", "0.5", "--scalar", "cell:pressure", "-o", sliced_csv };
        try std.testing.expectEqual(@as(u8, 0), try run(io, gpa, &argv, &out_aw.writer, &err_aw.writer));
        try std.testing.expect(std.mem.indexOf(u8, out_aw.written(), "scalar_range:          [7.500000, 7.500000]") != null);
        out_aw.clearRetainingCapacity();
        err_aw.clearRetainingCapacity();
    }

    // 5. Invalid values exit with status 2 before any file, Vulkan, or ffmpeg work.
    {
        const bad_argvs = [_][]const []const u8{
            &.{ "zvr", "inspect", vtk_path, "--time-var", "no_such_axis" },
            &.{ "zvr", "inspect", vtk_path, "--time-var" },
            &.{ "zvr", "slice", vtk_path, "--scalar", "no_such_field" },
            &.{ "zvr", "view", vtk_path, "--headless", "--point-size", "0" },
            &.{ "zvr", "view", vtk_path, "--headless", "--point-size", "40" },
            &.{ "zvr", "view", vtk_path, "--headless", "--point-size", "nan" },
            &.{ "zvr", "view", vtk_path, "--headless", "--line-width", "9" },
            &.{ "zvr", "view", vtk_path, "--headless", "--bg", "#12345" },
            &.{ "zvr", "view", vtk_path, "--headless", "--bg", "navy" },
            &.{ "zvr", "view", vtk_path, "--headless", "--repr", "mesh" },
            &.{ "zvr", "view", vtk_path, "--headless", "--theme", "blue" },
            &.{ "zvr", "view", vtk_path, "--headless", "--repr" },
            &.{ "zvr", "view", vtk_path, "--headless", "--software", "--scalar", "no_such_field" },
            &.{ "zvr", "view", vtk_path, "--headless", "--software", "--time-var", "no_such_axis" },
            &.{ "zvr", "export", vtk_path, "-o", out_png, "--format", "tiff" },
            &.{ "zvr", "export", vtk_path, "-o", out_png, "--jpg-quality", "0" },
            &.{ "zvr", "export", vtk_path, "-o", out_png, "--jpg-quality", "101" },
            &.{ "zvr", "export", vtk_path, "-o", out_png, "--png-level", "max" },
            &.{ "zvr", "export", vtk_path, "-o", out_png, "--svg-mode", "raster" },
            &.{ "zvr", "export", vtk_path, "-o", out_png, "--svg-max-primitives", "0" },
            &.{ "zvr", "export", vtk_path, "-o", out_png, "--codec", "mpeg2" },
            &.{ "zvr", "export", vtk_path, "-o", out_png, "--crf", "64" },
            &.{ "zvr", "export", vtk_path, "-o", out_png, "--encoder-preset", "ultra" },
            &.{ "zvr", "export", vtk_path, "-o", out_png, "--loop", "-1" },
            &.{ "zvr", "export", vtk_path, "-o", out_png, "--codec", "h264" },
            &.{ "zvr", "export", vtk_path, "-o", out_png, "--ffmpeg" },
            &.{ "zvr", "mcp", "--ffmpeg" },
            &.{ "zvr", "export", vtk_path, "-o", out_png, "--scalar", "no_such_field" },
            &.{ "zvr", "export", vtk_path, "-o", out_png, "--time-var", "no_such_axis" },
        };
        for (bad_argvs) |argv| {
            const rc = try run(io, gpa, argv, &out_aw.writer, &err_aw.writer);
            try std.testing.expectEqual(@as(u8, 2), rc);
            try std.testing.expect(std.mem.indexOf(u8, err_aw.written(), "error:") != null);
            out_aw.clearRetainingCapacity();
            err_aw.clearRetainingCapacity();
        }
    }

    // 6. Setting combinations rejected by the exporter fail before Vulkan starts (status 1).
    {
        const cases = [_]struct { argv: []const []const u8, err_name: []const u8 }{
            // H.264 stops at CRF 51 (the MP4 default is AV1 since 007, which accepts 60).
            .{ .argv = &.{ "zvr", "export", vtk_path, "-o", out_mp4, "--mode", "turntable", "--codec", "h264", "--crf", "60" }, .err_name = "InvalidCrf" },
            .{ .argv = &.{ "zvr", "export", vtk_path, "-o", out_mp4, "--mode", "turntable", "--format", "webm", "--codec", "h265" }, .err_name = "UnsupportedCodecForContainer" },
            // Without `--mode` a GIF is a moving export (009 FR-012); `snapshot` still mismatches.
            .{ .argv = &.{ "zvr", "export", vtk_path, "-o", out_gif, "--mode", "snapshot" }, .err_name = "FormatModeMismatch" },
        };
        for (cases) |case| {
            try std.testing.expectEqual(@as(u8, 1), try run(io, gpa, case.argv, &out_aw.writer, &err_aw.writer));
            try std.testing.expect(std.mem.indexOf(u8, err_aw.written(), case.err_name) != null);
            try std.testing.expect(std.mem.indexOf(u8, err_aw.written(), "Vulkan") == null);
            out_aw.clearRetainingCapacity();
            err_aw.clearRetainingCapacity();
        }
    }
}

test "cli 003 export jpg with display options and headless view with representation e2e" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "cells.vtk", .data = test_vtk_cells_time });

    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir_len = try tmp.dir.realPath(io, &dir_buf);
    const dir_path = dir_buf[0..dir_len];
    const vtk_path = try std.fmt.allocPrint(gpa, "{s}/cells.vtk", .{dir_path});
    defer gpa.free(vtk_path);
    const out_jpg = try std.fmt.allocPrint(gpa, "{s}/shot.jpg", .{dir_path});
    defer gpa.free(out_jpg);

    var out_aw: std.Io.Writer.Allocating = .init(gpa);
    defer out_aw.deinit();
    var err_aw: std.Io.Writer.Allocating = .init(gpa);
    defer err_aw.deinit();

    // 1. JPG snapshot with wireframe on a white background.
    {
        const argv = [_][]const u8{
            "zvr",           "export",    vtk_path,  "-o",       out_jpg,
            "--jpg-quality", "80",       "--repr",  "wireframe", "--bg",
            "white",        "--theme",   "light",   "--line-width", "2",
            "--width",      "160",       "--height", "120",     "--software",
        };
        const rc = try run(io, gpa, &argv, &out_aw.writer, &err_aw.writer);
        try std.testing.expectEqual(@as(u8, 0), rc);
        const s = out_aw.written();
        try std.testing.expect(std.mem.indexOf(u8, s, "validation_errors: 0") != null);
        try std.testing.expect(std.mem.indexOf(u8, s, "actual_format:     jpg") != null);
        try std.testing.expect(std.mem.indexOf(u8, s, "requested_format:  jpg") != null);
        try std.testing.expect(std.mem.indexOf(u8, s, "fallback_reason:   none") != null);
        try std.testing.expect(std.mem.indexOf(u8, s, "saved_full_path:   ") != null);
        const jpg = try tmp.dir.readFileAlloc(io, "shot.jpg", gpa, .limited(4 * 1024 * 1024));
        defer gpa.free(jpg);
        try std.testing.expectEqualSlices(u8, &.{ 0xFF, 0xD8 }, jpg[0..2]);
        out_aw.clearRetainingCapacity();
        err_aw.clearRetainingCapacity();
    }

    // 2. Headless view with points, an explicit point size, a cell scalar, and TimeValue.
    {
        const argv = [_][]const u8{
            "zvr",       "view",         vtk_path,  "--headless", "--software",
            "--frames", "2",            "--repr",  "points",     "--point-size",
            "6",        "--scalar",     "cell:pressure", "--time-var", "TimeValue",
        };
        const rc = try run(io, gpa, &argv, &out_aw.writer, &err_aw.writer);
        try std.testing.expectEqual(@as(u8, 0), rc);
        const s = out_aw.written();
        try std.testing.expect(std.mem.indexOf(u8, s, "validation_errors: 0") != null);
        try std.testing.expect(std.mem.indexOf(u8, s, "representation:    points") != null);
        try std.testing.expect(std.mem.indexOf(u8, s, "time_variable:     TimeValue") != null);
        try std.testing.expect(std.mem.indexOf(u8, s, "active_scalar:     cell:pressure") != null);
    }
}

test "classifyLaunch routes no-args, help, subcommands and bare paths (FR-003)" {
    try std.testing.expect(classifyLaunch(&.{}) == .gui_welcome);
    try std.testing.expect(classifyLaunch(&.{"zvr.exe"}) == .gui_welcome);

    for ([_][]const u8{ "--help", "-h", "help" }) |flag| {
        try std.testing.expect(classifyLaunch(&.{ "zvr", flag }) == .help);
    }
    try std.testing.expect(classifyLaunch(&.{ "zvr", "--version" }) == .version);
    try std.testing.expect(classifyLaunch(&.{ "zvr", "-V" }) == .version);

    switch (classifyLaunch(&.{ "zvr", "inspect", "x" })) {
        .subcommand => |sub| try std.testing.expectEqual(Subcommand.inspect, sub),
        else => return error.TestUnexpectedResult,
    }
    switch (classifyLaunch(&.{ "zvr", "export", "x", "-o", "y.png" })) {
        .subcommand => |sub| try std.testing.expectEqual(Subcommand.@"export", sub),
        else => return error.TestUnexpectedResult,
    }

    switch (classifyLaunch(&.{ "zvr", "a.vtk", "b.vtk" })) {
        .direct_view => |rest| {
            try std.testing.expectEqual(@as(usize, 2), rest.len);
            try std.testing.expectEqualStrings("a.vtk", rest[0]);
            try std.testing.expectEqualStrings("b.vtk", rest[1]);
        },
        else => return error.TestUnexpectedResult,
    }
    switch (classifyLaunch(&.{ "zvr", "C:\\data\\run" })) {
        .direct_view => |rest| {
            try std.testing.expectEqual(@as(usize, 1), rest.len);
            try std.testing.expectEqualStrings("C:\\data\\run", rest[0]);
        },
        else => return error.TestUnexpectedResult,
    }

    switch (classifyLaunch(&.{ "zvr", "--bogus" })) {
        .unknown_flag => |flag| try std.testing.expectEqualStrings("--bogus", flag),
        else => return error.TestUnexpectedResult,
    }
}

test "parseLayerFlag collects repeated --layer paths and rejects a missing value (FR-011)" {
    const gpa = std.testing.allocator;
    var err_aw: std.Io.Writer.Allocating = .init(gpa);
    defer err_aw.deinit();

    var layer_paths: std.ArrayList([]const u8) = .empty;
    defer layer_paths.deinit(gpa);

    const args = [_][]const u8{ "base.vtk", "--layer", "a.vtk", "--layer", "runs/b.tar.gz", "--width" };
    var i: usize = 0;
    try std.testing.expectEqual(FlagParse.not_matched, try parseLayerFlag(gpa, &layer_paths, &args, &i, &err_aw.writer));
    i = 1;
    try std.testing.expectEqual(FlagParse.consumed, try parseLayerFlag(gpa, &layer_paths, &args, &i, &err_aw.writer));
    try std.testing.expectEqual(@as(usize, 2), i);
    i = 3;
    try std.testing.expectEqual(FlagParse.consumed, try parseLayerFlag(gpa, &layer_paths, &args, &i, &err_aw.writer));
    try std.testing.expectEqual(@as(usize, 4), i);
    try std.testing.expectEqual(@as(usize, 2), layer_paths.items.len);
    try std.testing.expectEqualStrings("a.vtk", layer_paths.items[0]);
    try std.testing.expectEqualStrings("runs/b.tar.gz", layer_paths.items[1]);
    try std.testing.expectEqual(@as(usize, 0), err_aw.written().len);

    const missing = [_][]const u8{"--layer"};
    i = 0;
    try std.testing.expectEqual(FlagParse.failed, try parseLayerFlag(gpa, &layer_paths, &missing, &i, &err_aw.writer));
    try std.testing.expect(std.mem.indexOf(u8, err_aw.written(), "--layer requires a path") != null);
    try std.testing.expectEqual(@as(usize, 2), layer_paths.items.len);
}

test "applyHudFlag maps --no-hud / --no-colorbar / --no-gizmo / --no-info onto ExportConfig (FR-008)" {
    {
        var cfg = video_exporter.ExportConfig{};
        try std.testing.expect(applyHudFlag(&cfg, "--no-colorbar"));
        const eff = video_exporter.effectiveHud(cfg);
        try std.testing.expect(!eff.colorbar and eff.gizmo and eff.info);
    }
    {
        var cfg = video_exporter.ExportConfig{};
        try std.testing.expect(applyHudFlag(&cfg, "--no-gizmo"));
        try std.testing.expect(applyHudFlag(&cfg, "--no-info"));
        const eff = video_exporter.effectiveHud(cfg);
        try std.testing.expect(eff.colorbar and !eff.gizmo and !eff.info);
    }
    {
        var cfg = video_exporter.ExportConfig{};
        try std.testing.expect(applyHudFlag(&cfg, "--no-hud"));
        try std.testing.expect(!cfg.show_hud);
        const eff = video_exporter.effectiveHud(cfg);
        try std.testing.expect(!eff.colorbar and !eff.gizmo and !eff.info);
    }
    {
        var cfg = video_exporter.ExportConfig{};
        try std.testing.expect(!applyHudFlag(&cfg, "--no-axes"));
        try std.testing.expect(!applyHudFlag(&cfg, "--layer"));
        const eff = video_exporter.effectiveHud(cfg);
        try std.testing.expect(eff.colorbar and eff.gizmo and eff.info);
    }
}

test "parseComparisonFlag maps 005 comparison flags onto ComparisonConfig and LayerAppearance (FR-015)" {
    const gpa = std.testing.allocator;
    var err_aw: std.Io.Writer.Allocating = .init(gpa);
    defer err_aw.deinit();

    var cmp: ComparisonCliOptions = .{};
    defer cmp.deinit(gpa);
    try std.testing.expect(!cmp.hasSettings());

    const args = [_][]const u8{
        "--layout",           "side-by-side", "--color-scale",    "per-layer",
        "--no-compare-hud",   "--auto-space-x", "--layer-opacity", "1:0.85",
        "--layer-color-mode", "1:tint",       "--layer-tint",     "1:#FF8000",
        "--layer-offset",     "0:1.5,-2,0",   "--layer-opacity",  "1:0.5",
        "--width",
    };
    var i: usize = 0;
    while (i < args.len - 1) : (i += 1) {
        try std.testing.expectEqual(FlagParse.consumed, try parseComparisonFlag(gpa, &cmp, &args, &i, &err_aw.writer));
    }
    try std.testing.expectEqual(args.len - 1, i);
    try std.testing.expectEqual(FlagParse.not_matched, try parseComparisonFlag(gpa, &cmp, &args, &i, &err_aw.writer));
    try std.testing.expectEqual(@as(usize, 0), err_aw.written().len);

    try std.testing.expectEqual(layer_manager.ComparisonLayoutMode.side_by_side, cmp.config.layout);
    try std.testing.expectEqual(layer_manager.ColorScaleMode.per_layer, cmp.config.color_scale);
    try std.testing.expect(!cmp.config.show_compare_hud);
    try std.testing.expect(cmp.auto_space_x);
    try std.testing.expect(cmp.hasSettings());
    // Repeated flags for one index merge into one override; the last value wins.
    try std.testing.expectEqual(@as(usize, 2), cmp.overrides.items.len);

    const app1 = cmp.appearanceFor(1);
    try std.testing.expectEqual(@as(f32, 0.5), app1.opacity);
    try std.testing.expectEqual(layer_manager.LayerColorMode.solid_tint, app1.color_mode);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), app1.tint_rgb[0], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 128.0 / 255.0), app1.tint_rgb[1], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), app1.tint_rgb[2], 1e-6);

    const app0 = cmp.appearanceFor(0);
    try std.testing.expectEqual(@as(f32, 1.0), app0.opacity);
    try std.testing.expectEqual(layer_manager.LayerColorMode.scalar_colormap, app0.color_mode);
    try std.testing.expectEqual([3]f32{ 1.5, -2.0, 0.0 }, app0.offset);
    // Untouched layers keep `LayerManager.addLayer`'s round-robin tint.
    const app2 = cmp.appearanceFor(2);
    try std.testing.expectEqual(layer_manager.paletteTint(2), app2.tint_rgb);
    try std.testing.expectEqual(@as(u8, 2), app2.tint_palette_idx);

    try std.testing.expect(try cmp.checkIndices(2, &err_aw.writer));
    try std.testing.expect(!try cmp.checkIndices(1, &err_aw.writer));
    try std.testing.expect(std.mem.indexOf(u8, err_aw.written(), "layer index 1 is out of range") != null);

    // `--compare-hud` turns the HUD back on.
    const on = [_][]const u8{"--compare-hud"};
    i = 0;
    try std.testing.expectEqual(FlagParse.consumed, try parseComparisonFlag(gpa, &cmp, &on, &i, &err_aw.writer));
    try std.testing.expect(cmp.config.show_compare_hud);
}

test "parseComparisonFlag rejects invalid comparison flag values (FR-015)" {
    const gpa = std.testing.allocator;
    const cases = [_][2][]const u8{
        .{ "--layout", "grid" },
        .{ "--color-scale", "global" },
        .{ "--layer-opacity", "1:0.01" },
        .{ "--layer-opacity", "1:1.5" },
        .{ "--layer-opacity", "1:nan" },
        .{ "--layer-opacity", "0.5" },
        .{ "--layer-opacity", "-1:0.5" },
        .{ "--layer-opacity", "x:0.5" },
        .{ "--layer-color-mode", "1:solid" },
        .{ "--layer-tint", "1:#12345" },
        .{ "--layer-tint", "1:#GG0000" },
        .{ "--layer-tint", "1:dark" },
        .{ "--layer-offset", "1:1,2" },
        .{ "--layer-offset", "1:1,2,3,4" },
        .{ "--layer-offset", "1:1,inf,3" },
    };
    for (cases) |case| {
        var err_aw: std.Io.Writer.Allocating = .init(gpa);
        defer err_aw.deinit();
        var cmp: ComparisonCliOptions = .{};
        defer cmp.deinit(gpa);
        var i: usize = 0;
        try std.testing.expectEqual(FlagParse.failed, try parseComparisonFlag(gpa, &cmp, &case, &i, &err_aw.writer));
        try std.testing.expect(std.mem.indexOf(u8, err_aw.written(), "error: invalid") != null);
        try std.testing.expect(!cmp.hasSettings());
    }

    var err_aw: std.Io.Writer.Allocating = .init(gpa);
    defer err_aw.deinit();
    var cmp: ComparisonCliOptions = .{};
    defer cmp.deinit(gpa);
    const missing = [_][]const u8{"--layer-tint"};
    var i: usize = 0;
    try std.testing.expectEqual(FlagParse.failed, try parseComparisonFlag(gpa, &cmp, &missing, &i, &err_aw.writer));
    try std.testing.expect(std.mem.indexOf(u8, err_aw.written(), "--layer-tint requires a value") != null);
}

test "D2 exit codes: unknown bare word exits 2, invalid comparison flags exit 2 before the GUI, headless welcome prints usage" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var out_aw: std.Io.Writer.Allocating = .init(gpa);
    defer out_aw.deinit();
    var err_aw: std.Io.Writer.Allocating = .init(gpa);
    defer err_aw.deinit();

    try std.testing.expect(isBareWordCandidate("inspct"));
    try std.testing.expect(!isBareWordCandidate("a.vtk"));
    try std.testing.expect(!isBareWordCandidate("RUN.TAR.GZ"));
    try std.testing.expect(!isBareWordCandidate("results/run1"));
    try std.testing.expect(!isBareWordCandidate("C:\\data\\run"));
    try std.testing.expect(isUnknownBareWord(io, "inspct_zvr_no_such_word"));

    // Every case returns before Vulkan or a window is created.
    const Case = struct { argv: []const []const u8, code: u8, stderr_has: []const u8 };
    const cases = [_]Case{
        .{ .argv = &.{ "zvr", "inspct_zvr_no_such_word", "x.vtk" }, .code = 2, .stderr_has = "unknown subcommand: inspct_zvr_no_such_word" },
        .{ .argv = &.{ "zvr", "view", "--layout", "grid" }, .code = 2, .stderr_has = "invalid --layout" },
        .{ .argv = &.{ "zvr", "view", "--layer-opacity", "0:0.5" }, .code = 2, .stderr_has = "layer index 0 is out of range" },
        .{ .argv = &.{ "zvr", "export", "missing_zvr.vtk", "-o", "o.png", "--color-scale", "x" }, .code = 2, .stderr_has = "invalid --color-scale" },
        .{ .argv = &.{ "zvr", "export", "missing_zvr.vtk", "--layer", "b.vtk", "-o", "o.png", "--layer-tint", "2:#000000" }, .code = 2, .stderr_has = "layer index 2 is out of range" },
    };
    for (cases) |case| {
        out_aw.clearRetainingCapacity();
        err_aw.clearRetainingCapacity();
        const rc = try run(io, gpa, case.argv, &out_aw.writer, &err_aw.writer);
        try std.testing.expectEqual(case.code, rc);
        try std.testing.expect(std.mem.indexOf(u8, err_aw.written(), case.stderr_has) != null);
    }

    // Headless `zvr` (the DisplayUnavailable branch of `runView`) prints usage and exits 0.
    out_aw.clearRetainingCapacity();
    try std.testing.expectEqual(@as(u8, 0), try welcomeWithoutDisplay(&out_aw.writer));
    try std.testing.expect(std.mem.indexOf(u8, out_aw.written(), "Usage:") != null);
    try std.testing.expect(std.mem.indexOf(u8, out_aw.written(), "--layout <overlay|side-by-side>") != null);
}

test "launchWantsConsole attaches only CLI launches (FR-005)" {
    const Case = struct { argv: []const []const u8, want: bool };
    const cases = [_]Case{
        .{ .argv = &.{"zvr"}, .want = false },
        .{ .argv = &.{ "zvr", "a.vtk" }, .want = false },
        .{ .argv = &.{ "zvr", "C:\\data\\run" }, .want = false },
        .{ .argv = &.{ "zvr", "view", "a.vtk" }, .want = false },
        .{ .argv = &.{ "zvr", "view", "a.vtk", "--headless" }, .want = true },
        .{ .argv = &.{ "zvr", "a.vtk", "--headless" }, .want = true },
        .{ .argv = &.{ "zvr", "inspct" }, .want = true },
        .{ .argv = &.{ "zvr", "--help" }, .want = true },
        .{ .argv = &.{ "zvr", "--version" }, .want = true },
        .{ .argv = &.{ "zvr", "--bogus" }, .want = true },
        .{ .argv = &.{ "zvr", "inspect", "a.vtk" }, .want = true },
        .{ .argv = &.{ "zvr", "export", "a.vtk", "-o", "a.png" }, .want = true },
        .{ .argv = &.{ "zvr", "mcp" }, .want = true },
    };
    for (cases) |case| {
        try std.testing.expectEqual(case.want, launchWantsConsole(classifyLaunch(case.argv), case.argv));
    }
}

/// Writes `mesh` with `writeVtuAscii`, parses it back with `vtu_xml.parseVtkXml`, and checks
/// that points, cells, cell types, and the active point scalar match `writeVtkAscii`'s data.
fn expectVtuRoundTrip(gpa: std.mem.Allocator, mesh: *const soa.SoaMesh) !void {
    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    try writeVtuAscii(&aw.writer, mesh);

    var result = try vtu_xml.parseVtkXml(gpa, aw.written());
    defer result.deinit(gpa);
    const back = &result.mesh;

    try std.testing.expectEqual(vtu_xml.DatasetKind.unstructured_grid, result.kind);
    try std.testing.expectEqual(mesh.vertexCount(), back.vertexCount());
    try std.testing.expectEqual(mesh.cellCount(), back.cellCount());
    try std.testing.expectEqualSlices(f32, mesh.xs(), back.xs());
    try std.testing.expectEqualSlices(f32, mesh.ys(), back.ys());
    try std.testing.expectEqualSlices(f32, mesh.zs(), back.zs());
    try std.testing.expectEqualSlices(u32, mesh.cell_offsets.items, back.cell_offsets.items);
    try std.testing.expectEqualSlices(u32, mesh.cell_connectivity.items, back.cell_connectivity.items);
    for (mesh.cell_types.items, back.cell_types.items) |want, got| {
        try std.testing.expectEqual(vtkCellTypeId(want), @intFromEnum(got));
    }
    const want_scalar = mesh.has_scalar and mesh.vertexCount() > 0;
    try std.testing.expectEqual(want_scalar, back.has_scalar);
    if (want_scalar) try std.testing.expectEqualSlices(f32, mesh.scalars(), back.scalars());
}

test "writeVtuAscii round-trips points, mixed cells, and point scalars through vtu_xml" {
    const gpa = std.testing.allocator;

    // Mixed cell types, including `unknown` (written as VTK_VERTEX like the Legacy writer).
    var mesh: soa.SoaMesh = .{};
    defer mesh.deinit(gpa);
    const pts = [_][4]f32{
        .{ 0, 0, 0, 10 },     .{ 1, 0, 0, 20.5 }, .{ 0, 1, 0, -3.25 },
        .{ 0, 0, 1, 0.1 },    .{ 2, 2, 0, 1e-3 }, .{ -1.5, 0.75, 3, 400 },
    };
    for (pts) |p| try mesh.appendVertex(gpa, .{ .x = p[0], .y = p[1], .z = p[2], .scalar = p[3] });
    mesh.has_scalar = true;
    try mesh.appendCell(gpa, .tetra, &.{ 0, 1, 2, 3 });
    try mesh.appendCell(gpa, .triangle, &.{ 1, 2, 4 });
    try mesh.appendCell(gpa, .poly_line, &.{ 0, 4, 5 });
    try mesh.appendCell(gpa, .polygon, &.{ 0, 1, 4, 2 });
    try mesh.appendCell(gpa, .vertex, &.{5});
    try mesh.appendCell(gpa, .unknown, &.{3});
    try expectVtuRoundTrip(gpa, &mesh);

    // Points only, no scalar: an empty `<Cells>` block and no `<PointData>`.
    var cloud: soa.SoaMesh = .{};
    defer cloud.deinit(gpa);
    try cloud.appendVertex(gpa, .{ .x = 1, .y = 2, .z = 3 });
    try cloud.appendVertex(gpa, .{ .x = -4, .y = 5.5, .z = 0 });
    try expectVtuRoundTrip(gpa, &cloud);

    // POLYDATA-origin mesh (`.vtp` polygon + active point scalar) written as UnstructuredGrid.
    var poly = try vtu_xml.parseVtkXml(gpa, test_vtp_poly);
    defer poly.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 1), poly.mesh.cellCount());
    try expectVtuRoundTrip(gpa, &poly.mesh);

    // Legacy UNSTRUCTURED_GRID with CELL_DATA and POINT_DATA (same data as the .vtk writer).
    var legacy = try vtk_legacy.parseVtkLegacyDetailed(gpa, test_vtk_cells_time);
    defer legacy.mesh.deinit(gpa);
    try expectVtuRoundTrip(gpa, &legacy.mesh);
}

test "cli slice and convert write .vtu output that vtu_xml parses back" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "cells.vtk", .data = test_vtk_cells_time });
    try tmp.dir.writeFile(io, .{ .sub_path = "poly.vtp", .data = test_vtp_poly });

    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir_len = try tmp.dir.realPath(io, &dir_buf);
    const dir_path = dir_buf[0..dir_len];
    const vtk_path = try std.fmt.allocPrint(gpa, "{s}/cells.vtk", .{dir_path});
    defer gpa.free(vtk_path);
    const vtp_path = try std.fmt.allocPrint(gpa, "{s}/poly.vtp", .{dir_path});
    defer gpa.free(vtp_path);
    const sliced_vtu = try std.fmt.allocPrint(gpa, "{s}/sliced.vtu", .{dir_path});
    defer gpa.free(sliced_vtu);
    const converted_vtu = try std.fmt.allocPrint(gpa, "{s}/converted.vtu", .{dir_path});
    defer gpa.free(converted_vtu);
    const poly_vtu = try std.fmt.allocPrint(gpa, "{s}/poly.vtu", .{dir_path});
    defer gpa.free(poly_vtu);

    var out_aw: std.Io.Writer.Allocating = .init(gpa);
    defer out_aw.deinit();
    var err_aw: std.Io.Writer.Allocating = .init(gpa);
    defer err_aw.deinit();

    // 1. slice -o x.vtu: three intersection points with the active point scalar.
    {
        const argv = [_][]const u8{ "zvr", "slice", vtk_path, "--axis", "z", "--pos", "0.5", "-o", sliced_vtu };
        try std.testing.expectEqual(@as(u8, 0), try run(io, gpa, &argv, &out_aw.writer, &err_aw.writer));
        try std.testing.expect(std.mem.indexOf(u8, out_aw.written(), "intersection_points:   3") != null);
        const data = try tmp.dir.readFileAlloc(io, "sliced.vtu", gpa, .limited(1024 * 1024));
        defer gpa.free(data);
        var result = try vtu_xml.parseVtkXml(gpa, data);
        defer result.deinit(gpa);
        try std.testing.expectEqual(@as(usize, 3), result.mesh.vertexCount());
        try std.testing.expect(result.mesh.has_scalar);
        out_aw.clearRetainingCapacity();
        err_aw.clearRetainingCapacity();
    }

    // 2. convert x.vtk -o x.vtu keeps the tetra and its point scalar.
    {
        const argv = [_][]const u8{ "zvr", "convert", vtk_path, "-o", converted_vtu };
        try std.testing.expectEqual(@as(u8, 0), try run(io, gpa, &argv, &out_aw.writer, &err_aw.writer));
        const data = try tmp.dir.readFileAlloc(io, "converted.vtu", gpa, .limited(1024 * 1024));
        defer gpa.free(data);
        var result = try vtu_xml.parseVtkXml(gpa, data);
        defer result.deinit(gpa);
        try std.testing.expectEqual(@as(usize, 4), result.mesh.vertexCount());
        try std.testing.expectEqual(@as(usize, 1), result.mesh.cellCount());
        try std.testing.expectEqual(soa.CellType.tetra, result.mesh.cell_types.items[0]);
        try std.testing.expectEqualSlices(u32, &.{ 0, 1, 2, 3 }, result.mesh.cellIndices(0));
        try std.testing.expectEqualSlices(f32, &.{ 100, 200, 300, 400 }, result.mesh.scalars());
        out_aw.clearRetainingCapacity();
        err_aw.clearRetainingCapacity();
    }

    // 3. convert x.vtp x.vtu (positional output) and inspect the result through the CLI.
    {
        const argv = [_][]const u8{ "zvr", "convert", vtp_path, poly_vtu };
        try std.testing.expectEqual(@as(u8, 0), try run(io, gpa, &argv, &out_aw.writer, &err_aw.writer));
        out_aw.clearRetainingCapacity();
        const argv2 = [_][]const u8{ "zvr", "inspect", poly_vtu, "--json" };
        try std.testing.expectEqual(@as(u8, 0), try run(io, gpa, &argv2, &out_aw.writer, &err_aw.writer));
        try std.testing.expect(std.mem.indexOf(u8, out_aw.written(), "\"vertices\":4") != null);
        try std.testing.expect(std.mem.indexOf(u8, out_aw.written(), "\"dataset_format\":\"vtu_xml\"") != null);
    }
}

test "parseViewFps accepts 5..120 and rejects everything else" {
    try std.testing.expectEqual(@as(?f32, 5.0), parseViewFps("5"));
    try std.testing.expectEqual(@as(?f32, 15.0), parseViewFps("15"));
    try std.testing.expectEqual(@as(?f32, 120.0), parseViewFps("120"));
    for ([_][]const u8{ "4.9", "0.5", "0", "-5", "120.01", "121", "nan", "inf", "-inf", "fast", "" }) |s| {
        try std.testing.expectEqual(@as(?f32, null), parseViewFps(s));
    }
}

test "cli view --fps outside 5..120 exits 2; 5 and 120 are accepted" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "cells.vtk", .data = test_vtk_cells_time });

    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir_len = try tmp.dir.realPath(io, &dir_buf);
    const dir_path = dir_buf[0..dir_len];
    const vtk_path = try std.fmt.allocPrint(gpa, "{s}/cells.vtk", .{dir_path});
    defer gpa.free(vtk_path);

    var out_aw: std.Io.Writer.Allocating = .init(gpa);
    defer out_aw.deinit();
    var err_aw: std.Io.Writer.Allocating = .init(gpa);
    defer err_aw.deinit();

    for ([_][]const u8{ "4.9", "121" }) |v| {
        const argv = [_][]const u8{ "zvr", "view", vtk_path, "--headless", "--software", "--frames", "1", "--fps", v };
        try std.testing.expectEqual(@as(u8, 2), try run(io, gpa, &argv, &out_aw.writer, &err_aw.writer));
        const want = try std.fmt.allocPrint(gpa, "error: invalid --fps '{s}' (expected 5..120)", .{v});
        defer gpa.free(want);
        try std.testing.expect(std.mem.indexOf(u8, err_aw.written(), want) != null);
        out_aw.clearRetainingCapacity();
        err_aw.clearRetainingCapacity();
    }

    for ([_][]const u8{ "5", "120" }) |v| {
        const argv = [_][]const u8{ "zvr", "view", vtk_path, "--headless", "--software", "--frames", "1", "--fps", v };
        try std.testing.expectEqual(@as(u8, 0), try run(io, gpa, &argv, &out_aw.writer, &err_aw.writer));
        try std.testing.expect(std.mem.indexOf(u8, out_aw.written(), "validation_errors: 0") != null);
        try std.testing.expect(std.mem.indexOf(u8, err_aw.written(), "--fps") == null);
        out_aw.clearRetainingCapacity();
        err_aw.clearRetainingCapacity();
    }
}

// ---------------------------------------------------------------------------
// 009: write failures, the vector SVG warning, and how `-o` decides the format
// ---------------------------------------------------------------------------

/// Writes `count` single-tetrahedron steps `step_00.vtk`.. into the folder
/// `sub` of `dir`. Step `k` moves the apex by `0.1 * k`, so every step renders
/// differently.
fn writeTestTetSeries(io: std.Io, gpa: std.mem.Allocator, dir: std.Io.Dir, sub: []const u8, count: u32) !void {
    try dir.createDirPath(io, sub);
    for (0..count) |k| {
        const text = try std.fmt.allocPrint(gpa,
            \\# vtk DataFile Version 3.0
            \\step {d}
            \\ASCII
            \\DATASET UNSTRUCTURED_GRID
            \\POINTS 4 float
            \\0 0 0
            \\1 0 0
            \\0 1 0
            \\0 0 {d}
            \\CELLS 1 5
            \\4 0 1 2 3
            \\CELL_TYPES 1
            \\10
            \\POINT_DATA 4
            \\SCALARS temp float 1
            \\LOOKUP_TABLE default
            \\1 2 3 4
            \\
        , .{ k, 1.0 + 0.1 * @as(f32, @floatFromInt(k)) });
        defer gpa.free(text);
        const name = try std.fmt.allocPrint(gpa, "{s}/step_{d:0>2}.vtk", .{ sub, k });
        defer gpa.free(name);
        try dir.writeFile(io, .{ .sub_path = name, .data = text });
    }
}

fn testPathExists(io: std.Io, path: []const u8) bool {
    _ = std.Io.Dir.cwd().statFile(io, path, .{}) catch |err| return err != error.FileNotFound;
    return true;
}

/// Number of PNG frames `frame_0000.png`, `frame_0001.png`, .. in `dir`;
/// `total_frames` only sets the digits of the names (`sequenceFramePath`).
fn testCountFrames(io: std.Io, dir: []const u8, total_frames: u32) !u32 {
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var n: u32 = 0;
    while (true) : (n += 1) {
        const p = try video_exporter.sequenceFramePath(&buf, dir, total_frames, n);
        if (!testPathExists(io, p)) return n;
    }
}

/// Checks that `got` is exactly `prefix ++ path ++ "（" ++ <name> ++ "）" ++ tail`
/// with `<name>` one of `names` (the error name depends on the OS call that failed).
fn expectSentenceWithName(got: []const u8, prefix: []const u8, path: []const u8, names: []const []const u8, tail: []const u8) !void {
    const head_ok = std.mem.startsWith(u8, got, prefix) and
        std.mem.startsWith(u8, got[prefix.len..], path) and
        std.mem.startsWith(u8, got[prefix.len + path.len ..], "（");
    if (head_ok and std.mem.endsWith(u8, got, tail)) {
        const name_start = prefix.len + path.len + "（".len;
        if (got.len >= name_start + tail.len) {
            const name = got[name_start .. got.len - tail.len];
            for (names) |n| if (std.mem.eql(u8, n, name)) return;
        }
    }
    std.debug.print("unexpected sentence: \"{s}\"\n  want: \"{s}{s}（{s}|..）{s}\"\n", .{ got, prefix, path, names[0], tail });
    return error.TestUnexpectedSentence;
}

const folder_error_names = [_][]const u8{ "FileNotFound", "NotDir", "NoDevice", "NetworkNotFound", "PathAlreadyExists" };
const permission_error_names = [_][]const u8{ "AccessDenied", "PermissionDenied", "ReadOnlyFileSystem" };

test "SC-009-6/SC-009-7 (CLI): export creates a missing parent folder and prints the sentence of the write that failed" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "cells.vtk", .data = test_vtk_cells_time });
    try tmp.dir.writeFile(io, .{ .sub_path = "blocker", .data = "not a folder" });

    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir_len = try tmp.dir.realPath(io, &dir_buf);
    const dir_path = dir_buf[0..dir_len];
    const vtk_path = try std.fmt.allocPrint(gpa, "{s}/cells.vtk", .{dir_path});
    defer gpa.free(vtk_path);

    var out_aw: std.Io.Writer.Allocating = .init(gpa);
    defer out_aw.deinit();
    var err_aw: std.Io.Writer.Allocating = .init(gpa);
    defer err_aw.deinit();
    const size = [_][]const u8{ "--width", "64", "--height", "64", "--software" };

    // 1. A missing parent that can be created is created (SC-009-7).
    for ([_][]const u8{ "a.png", "a.svg", "a.gif" }, [_][]const u8{ "snapshot", "snapshot", "turntable" }) |name, mode| {
        const out = try std.fmt.allocPrint(gpa, "{s}/new/{s}/deep/{s}", .{ dir_path, name, name });
        defer gpa.free(out);
        const argv = [_][]const u8{ "zvr", "export", vtk_path, "-o", out, "--mode", mode, "--frames", "2" } ++ size;
        const rc = try run(io, gpa, &argv, &out_aw.writer, &err_aw.writer);
        if (rc != 0) std.debug.print("{s}: {s}\n", .{ name, err_aw.written() });
        try std.testing.expectEqual(@as(u8, 0), rc);
        try std.testing.expect(testPathExists(io, out));
        out_aw.clearRetainingCapacity();
        err_aw.clearRetainingCapacity();
    }

    // 2. A parent that cannot be created (a file on the way; also as root): one
    //    line naming the folder given to `createDirPath`, exit code 1.
    {
        const out = try std.fmt.allocPrint(gpa, "{s}/blocker/sub/a.png", .{dir_path});
        defer gpa.free(out);
        const folder = try std.fmt.allocPrint(gpa, "{s}/blocker/sub", .{dir_path});
        defer gpa.free(folder);
        const argv = [_][]const u8{ "zvr", "export", vtk_path, "-o", out } ++ size;
        try std.testing.expectEqual(@as(u8, 1), try run(io, gpa, &argv, &out_aw.writer, &err_aw.writer));
        try expectSentenceWithName(err_aw.written(), "error: export failed: 保存先のフォルダがありません: ", folder, &folder_error_names, "）\n");
        // 023 FR-015: no break or join mark of the GUI texts on stderr.
        try std.testing.expect(!@import("ui").phrase_break.hasMark(err_aw.written()));
        out_aw.clearRetainingCapacity();
        err_aw.clearRetainingCapacity();
    }

    // 3. No space left: `/dev/full` opens and fails every write.
    if (testPathExists(io, "/dev/full")) {
        const argv = [_][]const u8{ "zvr", "export", vtk_path, "--format", "png", "-o", "/dev/full" } ++ size;
        try std.testing.expectEqual(@as(u8, 1), try run(io, gpa, &argv, &out_aw.writer, &err_aw.writer));
        try std.testing.expectEqualStrings("error: export failed: ディスクの空きが足りません: /dev/full（NoSpaceLeft）\n", err_aw.written());
        out_aw.clearRetainingCapacity();
        err_aw.clearRetainingCapacity();
    } else {
        std.debug.print("SC-009-6 CLI no space: 未確認（/dev/full が無い）\n", .{});
    }

    // 4. No permission: only as a regular user (`chmod` does not stop root).
    if (builtin.os.tag == .linux and std.os.linux.geteuid() != 0) {
        _ = try tmp.dir.createDirPathStatus(io, "ro", .fromMode(0o555));
        const out = try std.fmt.allocPrint(gpa, "{s}/ro/a.png", .{dir_path});
        defer gpa.free(out);
        const argv = [_][]const u8{ "zvr", "export", vtk_path, "-o", out } ++ size;
        try std.testing.expectEqual(@as(u8, 1), try run(io, gpa, &argv, &out_aw.writer, &err_aw.writer));
        try expectSentenceWithName(err_aw.written(), "error: export failed: 保存先に書き込む権限がありません: ", out, &permission_error_names, "）\n");
        out_aw.clearRetainingCapacity();
        err_aw.clearRetainingCapacity();
    } else {
        std.debug.print("SC-009-6 CLI permission: 未確認（root では chmod が効かない）\n", .{});
    }

    // 5. Failures outside the 3 causes keep the current text.
    {
        const out = try std.fmt.allocPrint(gpa, "{s}/never.gif", .{dir_path});
        defer gpa.free(out);
        const argv = [_][]const u8{ "zvr", "export", vtk_path, "-o", out, "--mode", "snapshot" } ++ size;
        try std.testing.expectEqual(@as(u8, 1), try run(io, gpa, &argv, &out_aw.writer, &err_aw.writer));
        try std.testing.expectEqualStrings("error: export failed: FormatModeMismatch\n", err_aw.written());
        out_aw.clearRetainingCapacity();
        err_aw.clearRetainingCapacity();
    }
}

test "SC-010-6 (CLI, T023): APNG and Animated SVG print the sentence of the write that failed" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "cells.vtk", .data = test_vtk_cells_time });

    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir_len = try tmp.dir.realPath(io, &dir_buf);
    const dir_path = dir_buf[0..dir_len];
    const vtk_path = try std.fmt.allocPrint(gpa, "{s}/cells.vtk", .{dir_path});
    defer gpa.free(vtk_path);

    var out_aw: std.Io.Writer.Allocating = .init(gpa);
    defer out_aw.deinit();
    var err_aw: std.Io.Writer.Allocating = .init(gpa);
    defer err_aw.deinit();
    const common = [_][]const u8{ "--mode", "turntable", "--frames", "2", "--width", "64", "--height", "64", "--software" };

    const can_chmod = builtin.os.tag == .linux and std.os.linux.geteuid() != 0;
    if (can_chmod) _ = try tmp.dir.createDirPathStatus(io, "ro", .fromMode(0o555));
    for ([_][]const u8{ "apng", "animated-svg" }, [_][]const u8{ "a.apng", "a.svg" }) |format, name| {
        // No space left: `/dev/full` opens and fails every write.
        if (testPathExists(io, "/dev/full")) {
            const argv = [_][]const u8{ "zvr", "export", vtk_path, "--format", format, "-o", "/dev/full" } ++ common;
            try std.testing.expectEqual(@as(u8, 1), try run(io, gpa, &argv, &out_aw.writer, &err_aw.writer));
            try std.testing.expectEqualStrings("error: export failed: ディスクの空きが足りません: /dev/full（NoSpaceLeft）\n", err_aw.written());
            out_aw.clearRetainingCapacity();
            err_aw.clearRetainingCapacity();
        } else {
            std.debug.print("SC-010-6 CLI {s} no space: 未確認（/dev/full が無い）\n", .{format});
        }

        // No permission: only as a regular user (`chmod` does not stop root).
        if (can_chmod) {
            const out = try std.fmt.allocPrint(gpa, "{s}/ro/{s}", .{ dir_path, name });
            defer gpa.free(out);
            const argv = [_][]const u8{ "zvr", "export", vtk_path, "--format", format, "-o", out } ++ common;
            try std.testing.expectEqual(@as(u8, 1), try run(io, gpa, &argv, &out_aw.writer, &err_aw.writer));
            try expectSentenceWithName(err_aw.written(), "error: export failed: 保存先に書き込む権限がありません: ", out, &permission_error_names, "）\n");
            try std.testing.expect(!testPathExists(io, out));
            out_aw.clearRetainingCapacity();
            err_aw.clearRetainingCapacity();
        } else {
            std.debug.print("SC-010-6 CLI {s} permission: 未確認（root では chmod が効かない）\n", .{format});
        }
    }

    // FR-011: past the APNG sequence-number limit (`1 << 30` frames) the export
    // fails before drawing and writes nothing.
    {
        const out = try std.fmt.allocPrint(gpa, "{s}/big.apng", .{dir_path});
        defer gpa.free(out);
        const argv = [_][]const u8{ "zvr", "export", vtk_path, "-o", out, "--mode", "turntable", "--frames", "1073741825", "--width", "64", "--height", "64", "--software" };
        try std.testing.expectEqual(@as(u8, 1), try run(io, gpa, &argv, &out_aw.writer, &err_aw.writer));
        try std.testing.expectEqualStrings("error: export failed: InvalidFrameCount\n", err_aw.written());
        try std.testing.expect(!testPathExists(io, out));
    }
}

test "012 FR-028 (CLI, T049): a video into a folder without write permission fails with the EXP-020 sentence and starts no ffmpeg" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    // `chmod` does not stop root.
    if (std.os.linux.geteuid() == 0) {
        std.debug.print("012 T049 CLI permission: 未確認（root では chmod が効かない）\n", .{});
        return;
    }
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "cells.vtk", .data = test_vtk_cells_time });
    _ = try tmp.dir.createDirPathStatus(io, "ro", .fromMode(0o555));

    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const d = dir_buf[0..try tmp.dir.realPath(io, &dir_buf)];
    const vtk_path = try std.fmt.allocPrint(gpa, "{s}/cells.vtk", .{d});
    defer gpa.free(vtk_path);
    const fake = try std.fmt.allocPrint(gpa, "{s}/ffmpeg", .{d});
    defer gpa.free(fake);
    const mark = try std.fmt.allocPrint(gpa, "{s}/ffmpeg-started", .{d});
    defer gpa.free(mark);
    try video_exporter.writeMarkingFakeFfmpeg(io, gpa, fake, mark);

    var out_aw: std.Io.Writer.Allocating = .init(gpa);
    defer out_aw.deinit();
    var err_aw: std.Io.Writer.Allocating = .init(gpa);
    defer err_aw.deinit();
    const common = [_][]const u8{ "--mode", "turntable", "--frames", "2", "--width", "64", "--height", "64", "--software", "--ffmpeg", fake };

    // Default (`fail`) and `png-seq`: the same sentence, no PNG sequence instead,
    // nothing written, ffmpeg never started (not even `-encoders`).
    const Case = struct { name: []const u8, extra: []const []const u8 };
    for ([_]Case{
        .{ .name = "a.mp4", .extra = &.{} },
        .{ .name = "a.mp4", .extra = &.{ "--ffmpeg-fallback", "png-seq" } },
        .{ .name = "a.webm", .extra = &.{} },
        .{ .name = "a.mkv", .extra = &.{ "--ffmpeg-fallback", "png-seq" } },
    }) |case| {
        const out = try std.fmt.allocPrint(gpa, "{s}/ro/{s}", .{ d, case.name });
        defer gpa.free(out);
        var argv: std.ArrayList([]const u8) = .empty;
        defer argv.deinit(gpa);
        try argv.appendSlice(gpa, &.{ "zvr", "export", vtk_path, "-o", out });
        try argv.appendSlice(gpa, &common);
        try argv.appendSlice(gpa, case.extra);
        const rc = try run(io, gpa, argv.items, &out_aw.writer, &err_aw.writer);
        errdefer std.debug.print("{s} {d}: exit {d}: {s}\n", .{ case.name, case.extra.len, rc, err_aw.written() });
        try std.testing.expectEqual(@as(u8, 1), rc);
        try expectSentenceWithName(err_aw.written(), "error: export failed: 保存先に書き込む権限がありません: ", out, &permission_error_names, "）\n");
        try std.testing.expectEqualStrings("", out_aw.written());
        try std.testing.expect(!testPathExists(io, out));
        const frames = try video_exporter.resolveSequenceDirAlloc(gpa, out);
        defer gpa.free(frames);
        try std.testing.expect(!testPathExists(io, frames));
        try std.testing.expect(!testPathExists(io, mark));
        out_aw.clearRetainingCapacity();
        err_aw.clearRetainingCapacity();
    }

    // The fake does leave its mark when the folder is writable.
    {
        const out = try std.fmt.allocPrint(gpa, "{s}/ok.mp4", .{d});
        defer gpa.free(out);
        var argv: std.ArrayList([]const u8) = .empty;
        defer argv.deinit(gpa);
        try argv.appendSlice(gpa, &.{ "zvr", "export", vtk_path, "-o", out });
        try argv.appendSlice(gpa, &common);
        const rc = try run(io, gpa, argv.items, &out_aw.writer, &err_aw.writer);
        if (rc != 0) std.debug.print("ok.mp4: exit {d}: {s}\n", .{ rc, err_aw.written() });
        try std.testing.expectEqual(@as(u8, 0), rc);
        try std.testing.expect(testPathExists(io, out));
        try std.testing.expect(testPathExists(io, mark));
    }
}

test "SC-009-8 (CLI): --svg-mode vector over the limit warns once on stderr and keeps the vector SVG" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "cells.vtk", .data = test_vtk_cells_time });

    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir_len = try tmp.dir.realPath(io, &dir_buf);
    const dir_path = dir_buf[0..dir_len];
    const vtk_path = try std.fmt.allocPrint(gpa, "{s}/cells.vtk", .{dir_path});
    defer gpa.free(vtk_path);

    var out_aw: std.Io.Writer.Allocating = .init(gpa);
    defer out_aw.deinit();
    var err_aw: std.Io.Writer.Allocating = .init(gpa);
    defer err_aw.deinit();
    const size = [_][]const u8{ "--width", "64", "--height", "64", "--software" };

    const Case = struct { name: []const u8, extra: []const []const u8, used: []const u8, warns: bool };
    const cases = [_]Case{
        // `--svg-max-primitives 1` puts the tetrahedron over the limit.
        .{ .name = "over_vector.svg", .extra = &.{ "--svg-mode", "vector", "--svg-max-primitives", "1" }, .used = "vector", .warns = true },
        .{ .name = "over_vector_anim.svg", .extra = &.{ "--svg-mode", "vector", "--svg-max-primitives", "1", "--mode", "turntable", "--frames", "2" }, .used = "vector", .warns = true },
        .{ .name = "in_vector.svg", .extra = &.{ "--svg-mode", "vector" }, .used = "vector", .warns = false },
        .{ .name = "over_auto.svg", .extra = &.{ "--svg-mode", "auto", "--svg-max-primitives", "1" }, .used = "hybrid", .warns = false },
    };
    const head = "warning: ベクターの要素数（";
    const tail = "を超えています。ファイルが大きくなり、開くのに時間がかかることがあります。小さくするには SVG のモードに auto か hybrid を選んでください。\n";
    for (cases) |case| {
        const out = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ dir_path, case.name });
        defer gpa.free(out);
        var argv: std.ArrayList([]const u8) = .empty;
        defer argv.deinit(gpa);
        try argv.appendSlice(gpa, &.{ "zvr", "export", vtk_path, "-o", out });
        try argv.appendSlice(gpa, case.extra);
        try argv.appendSlice(gpa, &size);
        try std.testing.expectEqual(@as(u8, 0), try run(io, gpa, argv.items, &out_aw.writer, &err_aw.writer));

        const err_text = err_aw.written();
        const want_used = try std.fmt.allocPrint(gpa, "svg_used_mode:     {s}\n", .{case.used});
        defer gpa.free(want_used);
        try std.testing.expect(std.mem.indexOf(u8, out_aw.written(), want_used) != null);
        if (case.warns) {
            // Exactly one line: `warning: ベクターの要素数（<n>）が上限（1）を超えています。…`
            try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, err_text, head));
            const at = std.mem.indexOf(u8, err_text, head).?;
            const line_end = std.mem.indexOfScalarPos(u8, err_text, at, '\n').? + 1;
            const line = err_text[at..line_end];
            try std.testing.expect(std.mem.endsWith(u8, line, "）が上限（1）" ++ tail));
            const count_text = line[head.len .. line.len - ("）が上限（1）" ++ tail).len];
            const count = try std.fmt.parseInt(u64, count_text, 10);
            try std.testing.expect(count > 1);
            const svg = try tmp.dir.readFileAlloc(io, case.name, gpa, .limited(16 * 1024 * 1024));
            defer gpa.free(svg);
            try std.testing.expect(std.mem.indexOf(u8, svg, "<image") == null);
        } else {
            try std.testing.expect(std.mem.indexOf(u8, err_text, "warning:") == null);
        }
        out_aw.clearRetainingCapacity();
        err_aw.clearRetainingCapacity();
    }
}

test "SC-009-9..SC-009-11 (CLI): -o decides the format, the mode, and the folder of a PNG sequence" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "cells.vtk", .data = test_vtk_cells_time });
    try writeTestTetSeries(io, gpa, tmp.dir, "series10", 10);
    try tmp.dir.createDirPath(io, "dir_auto");
    try tmp.dir.createDirPath(io, "dir_mode");
    try tmp.dir.createDirPath(io, "dir_noslash");

    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir_len = try tmp.dir.realPath(io, &dir_buf);
    const d = dir_buf[0..dir_len];
    const one = try std.fmt.allocPrint(gpa, "{s}/cells.vtk", .{d});
    defer gpa.free(one);
    const ten = try std.fmt.allocPrint(gpa, "{s}/series10", .{d});
    defer gpa.free(ten);

    var out_aw: std.Io.Writer.Allocating = .init(gpa);
    defer out_aw.deinit();
    var err_aw: std.Io.Writer.Allocating = .init(gpa);
    defer err_aw.deinit();
    // A missing ffmpeg sends a video to `<name>_frames` quickly with
    // `--ffmpeg-fallback png-seq` (012 FR-005a); the flag does nothing for other formats.
    const common = [_][]const u8{ "--width", "64", "--height", "64", "--software", "--ffmpeg", "zvr-no-such-ffmpeg-binary-for-test", "--ffmpeg-fallback", "png-seq" };

    const Case = struct {
        /// Name under the temp folder; a trailing `/` stays.
        out: []const u8,
        data: []const u8,
        extra: []const []const u8 = &.{},
        actual: []const u8,
        frames: u32,
        /// Folder that holds the frames (relative to the temp folder), if any.
        frames_dir: ?[]const u8 = null,
        /// Must not exist afterwards.
        absent: ?[]const u8 = null,
        layers: bool = false,
    };
    const cases = [_]Case{
        // SC-009-10: an existing folder takes the frames itself, with or without `--mode`.
        .{ .out = "dir_auto/", .data = ten, .actual = "png_sequence", .frames = 10, .frames_dir = "dir_auto", .absent = "dir_auto_frames" },
        .{ .out = "dir_mode/", .data = ten, .extra = &.{ "--mode", "turntable", "--frames", "3" }, .actual = "png_sequence", .frames = 3, .frames_dir = "dir_mode", .absent = "dir_mode_frames" },
        .{ .out = "dir_noslash", .data = ten, .extra = &.{ "--frames", "2" }, .actual = "png_sequence", .frames = 2, .frames_dir = "dir_noslash", .absent = "dir_noslash_frames" },
        // SC-009-9: no `--mode` on a moving format: 10 steps -> timeseries (frames =
        // steps), 1 step -> turntable (60 frames). Without ffmpeg: `<name>_frames`.
        .{ .out = "ten.mp4", .data = ten, .actual = "png_sequence", .frames = 10, .frames_dir = "ten_frames" },
        .{ .out = "one.mp4", .data = one, .actual = "png_sequence", .frames = 60, .frames_dir = "one_frames" },
        .{ .out = "one.gif", .data = one, .extra = &.{ "--frames", "2" }, .actual = "gif", .frames = 2 },
        .{ .out = "ten.gif", .data = ten, .actual = "gif", .frames = 10 },
        // Still extensions stay `snapshot`.
        .{ .out = "ten.png", .data = ten, .actual = "png", .frames = 1 },
        .{ .out = "ten.svg", .data = ten, .actual = "svg", .frames = 1 },
        // SC-009-13: `--mode timeseries` without `--frames` is one frame per step.
        .{ .out = "ts.apng", .data = ten, .extra = &.{ "--mode", "timeseries" }, .actual = "apng", .frames = 10 },
        // `--format` ignores the extension.
        .{ .out = "fmt.xyz", .data = ten, .extra = &.{ "--format", "png" }, .actual = "png", .frames = 1 },
        // Layers of 1 and 10 steps: the shared timeline has 10 steps.
        .{ .out = "layers.mp4", .data = one, .extra = &.{ "--layer", ten }, .actual = "png_sequence", .frames = 10, .frames_dir = "layers_frames", .layers = true },
    };
    for (cases) |case| {
        const out = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ d, case.out });
        defer gpa.free(out);
        var argv: std.ArrayList([]const u8) = .empty;
        defer argv.deinit(gpa);
        try argv.appendSlice(gpa, &.{ "zvr", "export", case.data, "-o", out });
        try argv.appendSlice(gpa, case.extra);
        try argv.appendSlice(gpa, &common);
        const rc = try run(io, gpa, argv.items, &out_aw.writer, &err_aw.writer);
        if (rc != 0) std.debug.print("{s}: exit {d}: {s}\n", .{ case.out, rc, err_aw.written() });
        try std.testing.expectEqual(@as(u8, 0), rc);

        const s = out_aw.written();
        const want_actual = try std.fmt.allocPrint(gpa, "actual_format:     {s}\n", .{case.actual});
        defer gpa.free(want_actual);
        const want_frames = try std.fmt.allocPrint(gpa, "frames_written:    {d}\n", .{case.frames});
        defer gpa.free(want_frames);
        if (std.mem.indexOf(u8, s, want_actual) == null or std.mem.indexOf(u8, s, want_frames) == null) {
            std.debug.print("{s}:\n{s}\n", .{ case.out, s });
            return error.TestUnexpectedResult;
        }
        if (case.frames_dir) |fd| {
            const p = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ d, fd });
            defer gpa.free(p);
            try std.testing.expectEqual(case.frames, try testCountFrames(io, p, case.frames));
        }
        if (case.absent) |a| {
            const p = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ d, a });
            defer gpa.free(p);
            try std.testing.expect(!testPathExists(io, p));
        }
        if (case.layers) try std.testing.expect(std.mem.indexOf(u8, s, "layers:            2\n") != null);
        out_aw.clearRetainingCapacity();
        err_aw.clearRetainingCapacity();
    }

    // `--format png -o fmt.xyz` wrote a PNG to `fmt.xyz` itself.
    {
        const bytes = try tmp.dir.readFileAlloc(io, "fmt.xyz", gpa, .limited(4 * 1024 * 1024));
        defer gpa.free(bytes);
        try std.testing.expectEqualSlices(u8, "\x89PNG\r\n\x1a\n", bytes[0..8]);
    }

    // 012 FR-005a: without `--ffmpeg-fallback` (or with `fail`), a video that
    // ffmpeg cannot write fails with the three lines of `contracts/cli-and-mcp.md`
    // 1.1 and writes neither the video nor `<name>_frames`.
    for ([_][]const []const u8{ &.{}, &.{ "--ffmpeg-fallback", "fail" }, &.{ "--ffmpeg-fallback", "FAIL" } }) |extra| {
        const out = try std.fmt.allocPrint(gpa, "{s}/nofb.mp4", .{d});
        defer gpa.free(out);
        var argv: std.ArrayList([]const u8) = .empty;
        defer argv.deinit(gpa);
        try argv.appendSlice(gpa, &.{ "zvr", "export", ten, "-o", out });
        try argv.appendSlice(gpa, extra);
        try argv.appendSlice(gpa, common[0 .. common.len - 2]);
        try std.testing.expectEqual(@as(u8, 1), try run(io, gpa, argv.items, &out_aw.writer, &err_aw.writer));
        const want = try std.fmt.allocPrint(gpa,
            \\error: export failed: ffmpeg not found
            \\tried ffmpeg: option zvr-no-such-ffmpeg-binary-for-test
            \\hint: add --ffmpeg-fallback png-seq to write a PNG sequence ({s}/nofb_frames) instead
            \\
        , .{d});
        defer gpa.free(want);
        try std.testing.expectEqualStrings(want, err_aw.written());
        try std.testing.expectEqualStrings("", out_aw.written());
        try std.testing.expect(!testPathExists(io, out));
        const frames = try std.fmt.allocPrint(gpa, "{s}/nofb_frames", .{d});
        defer gpa.free(frames);
        try std.testing.expect(!testPathExists(io, frames));
        out_aw.clearRetainingCapacity();
        err_aw.clearRetainingCapacity();
    }
    // 021 FR-004 (`contracts/messages.md` 1): on Windows, with no `ffmpeg.exe`
    // on PATH, the second line names the PATH; with nothing bundled either, it
    // is `none`. The Windows lookup is given as the inputs (no `--ffmpeg`).
    {
        const saved = ffmpeg_inputs_for_test;
        defer ffmpeg_inputs_for_test = saved;
        const WinCase = struct { exe_dir: ?[]const u8, tried: []const u8 };
        for ([_]WinCase{
            .{ .exe_dir = "/zvr-no-such-app", .tried = "bundled /zvr-no-such-app/ffmpeg.exe, path (ffmpeg.exe not found on PATH)" },
            .{ .exe_dir = null, .tried = "none (ffmpeg.exe not found on PATH)" },
        }) |case| {
            ffmpeg_inputs_for_test = .{ .exe_dir = case.exe_dir, .path_var = "/zvr-no-such-dir", .windows = true };
            const out = try std.fmt.allocPrint(gpa, "{s}/win.mp4", .{d});
            defer gpa.free(out);
            const argv = [_][]const u8{ "zvr", "export", ten, "-o", out, "--width", "64", "--height", "64", "--software", "--ffmpeg-fallback", "fail" };
            try std.testing.expectEqual(@as(u8, 1), try run(io, gpa, &argv, &out_aw.writer, &err_aw.writer));
            const want = try std.fmt.allocPrint(gpa, "error: export failed: ffmpeg not found\ntried ffmpeg: {s}\nhint: add --ffmpeg-fallback png-seq to write a PNG sequence ({s}/win_frames) instead\n", .{ case.tried, d });
            defer gpa.free(want);
            try std.testing.expectEqualStrings(want, err_aw.written());
            try std.testing.expect(!testPathExists(io, out));
            out_aw.clearRetainingCapacity();
            err_aw.clearRetainingCapacity();
        }
    }
    // The other two reasons, with a fake ffmpeg (a `/bin/sh` script): one that
    // lists no libx265 (`--codec h265`), and one that exits 1 while encoding. The
    // video it started is removed, and the reason wins over the write failure
    // recorded for it.
    if (builtin.os.tag == .linux) {
        const fake_ok = try std.fmt.allocPrint(gpa, "{s}/ffmpeg-no-x265", .{d});
        defer gpa.free(fake_ok);
        try video_exporter.writeFakeFfmpeg(io, fake_ok, "cat > \"$out\"");
        const fake_fail = try std.fmt.allocPrint(gpa, "{s}/ffmpeg-fails", .{d});
        defer gpa.free(fake_fail);
        try video_exporter.writeFakeFfmpeg(io, fake_fail, ": > \"$out\"\nhead -c 100000 > /dev/null\nexit 1");
        const FakeCase = struct { ffmpeg: []const u8, extra: []const []const u8, reason: []const u8 };
        for ([_]FakeCase{
            .{ .ffmpeg = fake_ok, .extra = &.{ "--codec", "h265" }, .reason = "ffmpeg has no encoder for h265" },
            .{ .ffmpeg = fake_fail, .extra = &.{}, .reason = "ffmpeg failed while encoding" },
        }) |case| {
            const out = try std.fmt.allocPrint(gpa, "{s}/nofb2.mp4", .{d});
            defer gpa.free(out);
            var argv: std.ArrayList([]const u8) = .empty;
            defer argv.deinit(gpa);
            try argv.appendSlice(gpa, &.{ "zvr", "export", ten, "-o", out, "--width", "64", "--height", "64", "--software", "--ffmpeg", case.ffmpeg });
            try argv.appendSlice(gpa, case.extra);
            try std.testing.expectEqual(@as(u8, 1), try run(io, gpa, argv.items, &out_aw.writer, &err_aw.writer));
            const want = try std.fmt.allocPrint(gpa, "error: export failed: {s}\ntried ffmpeg: option {s}\nhint: add --ffmpeg-fallback png-seq to write a PNG sequence ({s}/nofb2_frames) instead\n", .{ case.reason, case.ffmpeg, d });
            defer gpa.free(want);
            // `--codec h265` adds the `EXP-016` warning line first.
            if (!std.mem.endsWith(u8, err_aw.written(), want)) {
                std.debug.print("{s}: got:\n{s}\nwant (end):\n{s}\n", .{ case.reason, err_aw.written(), want });
                return error.TestUnexpectedResult;
            }
            try std.testing.expectEqual(@as(usize, if (case.extra.len > 0) 4 else 3), std.mem.count(u8, err_aw.written(), "\n"));
            try std.testing.expectEqualStrings("", out_aw.written());
            try std.testing.expect(!testPathExists(io, out));
            const frames = try std.fmt.allocPrint(gpa, "{s}/nofb2_frames", .{d});
            defer gpa.free(frames);
            try std.testing.expect(!testPathExists(io, frames));
            out_aw.clearRetainingCapacity();
            err_aw.clearRetainingCapacity();
        }
    }
    // The usage names the flag once, on the `export` line with `--ffmpeg <path>`.
    {
        var usage_aw: std.Io.Writer.Allocating = .init(gpa);
        defer usage_aw.deinit();
        try printUsage(&usage_aw.writer);
        try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, usage_aw.written(), "[--ffmpeg <path>]" ++ sc012_usage_ffmpeg_fallback ++ "\n"));
    }
    // An unknown `--ffmpeg-fallback` value is an argument error (exit 2), even
    // for a format that is not a video; `png_sequence` is the MCP spelling only.
    for ([_][]const u8{ "nofb.mp4", "nofb.gif" }) |name| {
        for ([_][]const u8{ "png_sequence", "maybe", "" }) |value| {
            const out = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ d, name });
            defer gpa.free(out);
            const argv = [_][]const u8{ "zvr", "export", ten, "-o", out, "--software", "--ffmpeg-fallback", value };
            try std.testing.expectEqual(@as(u8, 2), try run(io, gpa, &argv, &out_aw.writer, &err_aw.writer));
            const want = try std.fmt.allocPrint(gpa, "error: invalid --ffmpeg-fallback '{s}' (expected fail or png-seq)\n", .{value});
            defer gpa.free(want);
            try std.testing.expectEqualStrings(want, err_aw.written());
            try std.testing.expect(!testPathExists(io, out));
            out_aw.clearRetainingCapacity();
            err_aw.clearRetainingCapacity();
        }
    }

    // SC-009-11: an unknown extension, or no extension on a path that is not a
    // folder, fails before anything is written (exit code 1, no Vulkan).
    const UnknownCase = struct { out: []const u8, hint: bool };
    for ([_]UnknownCase{ .{ .out = "x.xyz", .hint = false }, .{ .out = "out", .hint = true } }) |case| {
        for ([_][]const []const u8{ &.{}, &.{ "--mode", "turntable" } }) |extra| {
            const out = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ d, case.out });
            defer gpa.free(out);
            var argv: std.ArrayList([]const u8) = .empty;
            defer argv.deinit(gpa);
            try argv.appendSlice(gpa, &.{ "zvr", "export", ten, "-o", out });
            try argv.appendSlice(gpa, extra);
            try argv.appendSlice(gpa, &common);
            try std.testing.expectEqual(@as(u8, 1), try run(io, gpa, argv.items, &out_aw.writer, &err_aw.writer));
            const want = try std.fmt.allocPrint(gpa, "error: export failed: 出力の拡張子から形式を決められません: {s}（UnknownOutputExtension）。--format で形式を指定してください。{s}\n", .{
                out,
                if (case.hint) "フォルダに書くときは、出力の末尾に / を付けてください。" else "",
            });
            defer gpa.free(want);
            try std.testing.expectEqualStrings(want, err_aw.written());
            try std.testing.expectEqualStrings("", out_aw.written());
            try std.testing.expect(!testPathExists(io, out));
            const frames = try std.fmt.allocPrint(gpa, "{s}_frames", .{out});
            defer gpa.free(frames);
            try std.testing.expect(!testPathExists(io, frames));
            out_aw.clearRetainingCapacity();
            err_aw.clearRetainingCapacity();
        }
    }
}

test "SC-010-1 (CLI, T015): --frames has no upper bound; without --frames a timeseries writes every step" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "cells.vtk", .data = test_vtk_cells_time });
    try writeTestTetSeries(io, gpa, tmp.dir, "series10", 10);
    try tmp.dir.createDirPath(io, "full");
    try tmp.dir.createDirPath(io, "thin");

    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir_len = try tmp.dir.realPath(io, &dir_buf);
    const d = dir_buf[0..dir_len];
    const one = try std.fmt.allocPrint(gpa, "{s}/cells.vtk", .{d});
    defer gpa.free(one);
    const ten = try std.fmt.allocPrint(gpa, "{s}/series10", .{d});
    defer gpa.free(ten);

    var out_aw: std.Io.Writer.Allocating = .init(gpa);
    defer out_aw.deinit();
    var err_aw: std.Io.Writer.Allocating = .init(gpa);
    defer err_aw.deinit();
    const common = [_][]const u8{ "--width", "64", "--height", "64", "--software", "--ffmpeg", "zvr-no-such-ffmpeg-binary-for-test" };

    // Without drawing: `--codec h264` with a GIF fails right after
    // `validateConfig` (before Vulkan), so this sentence means the frame count
    // was accepted; a bound would say `export failed: InvalidExportConfig`
    // (exit 1). 9999 was accepted before 010 too.
    const Case = struct { frames: []const u8, rc: u8, err: []const u8 };
    const codec_err = "error: --codec requires mp4|webm|mkv output (resolved format: gif)\n";
    const cases = [_]Case{
        .{ .frames = "9999", .rc = 2, .err = codec_err },
        .{ .frames = "10001", .rc = 2, .err = codec_err },
        .{ .frames = "20000", .rc = 2, .err = codec_err },
        .{ .frames = "4294967295", .rc = 2, .err = codec_err },
        .{ .frames = "0", .rc = 1, .err = "error: export failed: InvalidExportConfig\n" },
        .{ .frames = "4294967296", .rc = 2, .err = "error: invalid --frames '4294967296'\n" },
    };
    const gif = try std.fmt.allocPrint(gpa, "{s}/x.gif", .{d});
    defer gpa.free(gif);
    for (cases) |case| {
        var argv: std.ArrayList([]const u8) = .empty;
        defer argv.deinit(gpa);
        try argv.appendSlice(gpa, &.{ "zvr", "export", ten, "-o", gif, "--codec", "h264", "--frames", case.frames });
        try argv.appendSlice(gpa, &common);
        const rc = try run(io, gpa, argv.items, &out_aw.writer, &err_aw.writer);
        if (rc != case.rc or !std.mem.eql(u8, case.err, err_aw.written())) {
            std.debug.print("--frames {s}: exit {d}: {s}\n", .{ case.frames, rc, err_aw.written() });
        }
        try std.testing.expectEqual(case.rc, rc);
        try std.testing.expectEqualStrings(case.err, err_aw.written());
        try std.testing.expect(!testPathExists(io, gif));
        out_aw.clearRetainingCapacity();
        err_aw.clearRetainingCapacity();
    }

    // Small real exports: without `--frames`, a timeseries writes one frame per
    // step of the shared timeline (`resolveFrameCount`); `--frames` is kept.
    const Export = struct { out: []const u8, data: []const u8, extra: []const []const u8 = &.{}, frames: u32 };
    const exports = [_]Export{
        .{ .out = "ts.gif", .data = ten, .extra = &.{ "--mode", "timeseries" }, .frames = 10 },
        // No `--mode`: EXP-021 picks `timeseries` for 10 steps.
        .{ .out = "auto.gif", .data = ten, .frames = 10 },
        // Layers of 1 and 10 steps: the shared timeline (`globalTotalSteps()`) has 10.
        .{ .out = "layers.gif", .data = one, .extra = &.{ "--layer", ten, "--mode", "timeseries" }, .frames = 10 },
        .{ .out = "full/", .data = ten, .extra = &.{ "--mode", "timeseries" }, .frames = 10 },
        .{ .out = "thin/", .data = ten, .extra = &.{ "--mode", "timeseries", "--frames", "5" }, .frames = 5 },
    };
    for (exports) |e| {
        const out = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ d, e.out });
        defer gpa.free(out);
        var argv: std.ArrayList([]const u8) = .empty;
        defer argv.deinit(gpa);
        try argv.appendSlice(gpa, &.{ "zvr", "export", e.data, "-o", out });
        try argv.appendSlice(gpa, e.extra);
        try argv.appendSlice(gpa, &common);
        const rc = try run(io, gpa, argv.items, &out_aw.writer, &err_aw.writer);
        if (rc != 0) std.debug.print("{s}: exit {d}: {s}\n", .{ e.out, rc, err_aw.written() });
        try std.testing.expectEqual(@as(u8, 0), rc);
        const want = try std.fmt.allocPrint(gpa, "frames_written:    {d}\n", .{e.frames});
        defer gpa.free(want);
        if (std.mem.indexOf(u8, out_aw.written(), want) == null) {
            std.debug.print("{s}:\n{s}\n", .{ e.out, out_aw.written() });
            return error.TestUnexpectedResult;
        }
        out_aw.clearRetainingCapacity();
        err_aw.clearRetainingCapacity();
    }

    // `--frames 5` on 10 steps thins evenly (`frameState`: step = i * 10 / 5):
    // frame i of `thin` is frame 2i of `full`, and the 5 frames differ.
    var name_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var thin_bytes: [5][]u8 = undefined;
    var loaded: usize = 0;
    defer {
        for (thin_bytes[0..loaded]) |b| gpa.free(b);
    }
    for (0..5) |i| {
        const thin_name = try video_exporter.sequenceFramePath(&name_buf, "thin", 5, @intCast(i));
        thin_bytes[i] = try tmp.dir.readFileAlloc(io, thin_name, gpa, .limited(4 * 1024 * 1024));
        loaded += 1;
        const full_name = try video_exporter.sequenceFramePath(&name_buf, "full", 10, @intCast(2 * i));
        const full_bytes = try tmp.dir.readFileAlloc(io, full_name, gpa, .limited(4 * 1024 * 1024));
        defer gpa.free(full_bytes);
        try std.testing.expectEqualSlices(u8, full_bytes, thin_bytes[i]);
    }
    for (0..5) |i| {
        for (i + 1..5) |j| try std.testing.expect(!std.mem.eql(u8, thin_bytes[i], thin_bytes[j]));
    }
}

// SC-011-3 (T009): the CLI output before 011, taken from the 010 tree. 011 adds
// one line to `view` and one to `export` in `printUsage` (`contracts/cli-and-mcp.md`
// 1.2 節); `sc011_3NormalizeAlloc` drops exactly that line, so the constants hold
// before and after the change. The temporary folder, `elapsed_ms`, and the device
// name change from run to run or from machine to machine and are masked.
const sc011_3_help_stdout: u64 = 0x408432b8565e678c;
const sc011_3_view_stdout: u64 = 0x25c1fec1930311e3;
const sc011_3_view_ppm: u64 = 0x2a58353f408f91ef;
const sc011_3_export_stdout: u64 = 0xd68c5b3d5b786bfd;
const sc011_3_export_png: u64 = 0x23cbd51da403c386;

/// The usage line 011 adds after the display flags of `view` and `export`.
const sc011_3_usage_line = "           [--grid-floor|--no-grid-floor] [--bounding-box|--no-bounding-box]\n";

/// The flag 012 adds to the `export` usage (`contracts/cli-and-mcp.md` 1);
/// `sc011_3NormalizeAlloc` drops it as well, so the 010 constants still hold.
const sc012_usage_ffmpeg_fallback = " [--ffmpeg-fallback <fail|png-seq>]";

/// The flag 018 adds to `view` and `export` usage (`018` FR-001).
const sc018_usage_time_sync = " [--time-sync <step|time>]";

/// The `--preset` choice 012 adds to the `export` usage (`contracts/cli-and-mcp.md`
/// 2); `sc011_3NormalizeAlloc` writes the 010 form back.
const sc012_usage_preset_fit = "[--preset <isometric|front|top|side|fit>]";
const sc010_usage_preset = "[--preset <isometric|front|top|side>]";

/// Drops the usage line 011 adds and the flag 012 adds, writes the `--preset`
/// choices back to the 010 form, writes `<tmp>` for `tmp_dir`, and masks the
/// values of `device:` and `elapsed_ms:` (the label stays, so the lines and
/// their order are still compared).
fn sc011_3NormalizeAlloc(arena: std.mem.Allocator, text: []const u8, tmp_dir: []const u8) ![]u8 {
    const no_fit = try std.mem.replaceOwned(u8, arena, text, sc012_usage_preset_fit, sc010_usage_preset);
    const no_018 = try std.mem.replaceOwned(u8, arena, no_fit, sc018_usage_time_sync, "");
    const no_012 = try std.mem.replaceOwned(u8, arena, no_018, sc012_usage_ffmpeg_fallback, "");
    const no_usage = try std.mem.replaceOwned(u8, arena, no_012, sc011_3_usage_line, "");
    const no_tmp = try std.mem.replaceOwned(u8, arena, no_usage, tmp_dir, "<tmp>");
    var out: std.ArrayList(u8) = .empty;
    var it = std.mem.splitScalar(u8, no_tmp, '\n');
    var first = true;
    while (it.next()) |line| {
        if (!first) try out.append(arena, '\n');
        first = false;
        const masked = for ([_][]const u8{ "device:", "elapsed_ms:" }) |label| {
            if (std.mem.startsWith(u8, line, label)) break label;
        } else null;
        if (masked) |label| {
            try out.appendSlice(arena, label);
            try out.appendSlice(arena, " <masked>");
        } else {
            try out.appendSlice(arena, line);
        }
    }
    return out.items;
}

test "SC-011-3 (CLI, T009): --help, view --headless, and export match the 010 baseline" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const vtk_content =
        \\# vtk DataFile Version 4.2
        \\tetra test
        \\ASCII
        \\DATASET UNSTRUCTURED_GRID
        \\POINTS 4 float
        \\0 0 0
        \\1 0 0
        \\0 1 0
        \\0 0 1
        \\CELLS 1 5
        \\4 0 1 2 3
        \\CELL_TYPES 1
        \\10
        \\POINT_DATA 4
        \\SCALARS temp float 1
        \\LOOKUP_TABLE default
        \\100.0
        \\200.0
        \\300.0
        \\400.0
        \\
    ;
    try tmp.dir.writeFile(io, .{ .sub_path = "t009.vtk", .data = vtk_content });
    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const tmp_dir = dir_buf[0..try tmp.dir.realPath(io, &dir_buf)];
    const vtk_path = try std.fmt.allocPrint(arena, "{s}/t009.vtk", .{tmp_dir});
    const ppm_path = try std.fmt.allocPrint(arena, "{s}/view.ppm", .{tmp_dir});
    const png_path = try std.fmt.allocPrint(arena, "{s}/export.png", .{tmp_dir});

    const Case = struct {
        name: []const u8,
        argv: []const []const u8,
        stdout_want: u64,
        file: ?[]const u8,
        file_want: u64,
    };
    const cases = [_]Case{
        .{ .name = "help", .argv = &.{ "zvr", "--help" }, .stdout_want = sc011_3_help_stdout, .file = null, .file_want = 0 },
        // The default 1280x720 (landscape).
        .{ .name = "view", .argv = &.{ "zvr", "view", vtk_path, "--headless", "--software", "--out", ppm_path }, .stdout_want = sc011_3_view_stdout, .file = "view.ppm", .file_want = sc011_3_view_ppm },
        .{ .name = "export", .argv = &.{ "zvr", "export", vtk_path, "-o", png_path, "--software", "--width", "640", "--height", "360" }, .stdout_want = sc011_3_export_stdout, .file = "export.png", .file_want = sc011_3_export_png },
    };
    var mismatch = false;
    for (cases) |c| {
        var out_aw: std.Io.Writer.Allocating = .init(arena);
        var err_aw: std.Io.Writer.Allocating = .init(arena);
        const rc = try run(io, gpa, c.argv, &out_aw.writer, &err_aw.writer);
        try std.testing.expectEqual(@as(u8, 0), rc);
        try std.testing.expectEqualStrings("", err_aw.written());
        const stdout = try sc011_3NormalizeAlloc(arena, out_aw.written(), tmp_dir);
        const got = std.hash.Wyhash.hash(0, stdout);
        if (got != c.stdout_want) {
            std.debug.print("sc011_3 {s} stdout: got 0x{x:0>16}, want 0x{x:0>16}\n{s}\n", .{ c.name, got, c.stdout_want, stdout });
            mismatch = true;
        }
        if (c.file) |sub| {
            const file_got = std.hash.Wyhash.hash(0, try tmp.dir.readFileAlloc(io, sub, arena, .limited(64 * 1024 * 1024)));
            if (file_got != c.file_want) {
                std.debug.print("sc011_3 {s} {s}: got 0x{x:0>16}, want 0x{x:0>16}\n", .{ c.name, sub, file_got, c.file_want });
                mismatch = true;
            }
        }
    }
    try std.testing.expect(!mismatch);

    // The normalization drops exactly the line 011 adds and nothing of the 010
    // usage: the usage with the two lines taken out and with them put in come
    // back to the same value. The check holds both before and after T049 adds
    // the lines (decided by the conductor): `base` is the usage without them,
    // and after T049 the real usage must be `base` with them put in.
    var usage_aw: std.Io.Writer.Allocating = .init(arena);
    try printUsage(&usage_aw.writer);
    const usage = usage_aw.written();
    const display_flags = "           [--theme <dark|light>] [--bg <theme|dark|light|black|white|#RRGGBB>] [--point-size <1..32>] [--line-width <1..8>]\n";
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, usage, display_flags));
    const added = std.mem.count(u8, usage, sc011_3_usage_line);
    try std.testing.expect(added == 0 or added == 2);
    const base = try std.mem.replaceOwned(u8, arena, usage, sc011_3_usage_line, "");
    const grown = try std.mem.replaceOwned(u8, arena, base, display_flags, try std.mem.concat(arena, u8, &.{ display_flags, sc011_3_usage_line }));
    try std.testing.expectEqual(base.len + 2 * sc011_3_usage_line.len, grown.len);
    if (added == 2) try std.testing.expectEqualStrings(grown, usage);
    const base_norm = try sc011_3NormalizeAlloc(arena, base, tmp_dir);
    try std.testing.expectEqualStrings(base_norm, try sc011_3NormalizeAlloc(arena, grown, tmp_dir));
    try std.testing.expectEqualStrings(base_norm, try sc011_3NormalizeAlloc(arena, usage, tmp_dir));
}

test "T046 (green in T049): the four guide flags take no value and the last of a pair wins (FR-014, contracts/cli-and-mcp.md 1.1)" {
    var err_aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer err_aw.deinit();
    const Case = struct { args: []const []const u8, grid: bool, box: bool };
    const cases = [_]Case{
        .{ .args = &.{}, .grid = false, .box = false },
        .{ .args = &.{"--grid-floor"}, .grid = true, .box = false },
        .{ .args = &.{"--bounding-box"}, .grid = false, .box = true },
        .{ .args = &.{ "--grid-floor", "--bounding-box" }, .grid = true, .box = true },
        .{ .args = &.{ "--grid-floor", "--no-grid-floor" }, .grid = false, .box = false },
        .{ .args = &.{ "--no-grid-floor", "--grid-floor" }, .grid = true, .box = false },
        .{ .args = &.{ "--bounding-box", "--grid-floor", "--no-bounding-box" }, .grid = true, .box = false },
        .{ .args = &.{ "--no-bounding-box", "--bounding-box", "--bounding-box" }, .grid = false, .box = true },
        .{ .args = &.{ "--no-grid-floor", "--no-bounding-box" }, .grid = false, .box = false },
    };
    for (cases) |c| {
        var opts: DisplayCliOptions = .{};
        var i: usize = 0;
        while (i < c.args.len) : (i += 1) {
            const at = i;
            try std.testing.expectEqual(FlagParse.consumed, try parseDisplayFlag(&opts, c.args, &i, &err_aw.writer));
            // No value: the next argument is not taken.
            try std.testing.expectEqual(at, i);
        }
        try std.testing.expectEqual(c.grid, opts.display.show_grid_floor);
        try std.testing.expectEqual(c.box, opts.display.show_bounds_box);
    }
    // What follows a guide flag is left to the next flag or the path.
    {
        var opts: DisplayCliOptions = .{};
        var i: usize = 0;
        const args = [_][]const u8{ "--grid-floor", "true" };
        try std.testing.expectEqual(FlagParse.consumed, try parseDisplayFlag(&opts, &args, &i, &err_aw.writer));
        try std.testing.expectEqual(@as(usize, 0), i);
        i = 1;
        try std.testing.expectEqual(FlagParse.not_matched, try parseDisplayFlag(&opts, &args, &i, &err_aw.writer));
    }
    try std.testing.expectEqualStrings("", err_aw.written());
}

test "T046 (green in T049): view, view --headless, and export accept the guide flags; turned off they keep the T009 output (FR-012, FR-014)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    // The tetrahedron of the T009 test.
    const vtk_content =
        \\# vtk DataFile Version 4.2
        \\tetra test
        \\ASCII
        \\DATASET UNSTRUCTURED_GRID
        \\POINTS 4 float
        \\0 0 0
        \\1 0 0
        \\0 1 0
        \\0 0 1
        \\CELLS 1 5
        \\4 0 1 2 3
        \\CELL_TYPES 1
        \\10
        \\POINT_DATA 4
        \\SCALARS temp float 1
        \\LOOKUP_TABLE default
        \\100.0
        \\200.0
        \\300.0
        \\400.0
        \\
    ;
    try tmp.dir.writeFile(io, .{ .sub_path = "t009.vtk", .data = vtk_content });
    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const tmp_dir = dir_buf[0..try tmp.dir.realPath(io, &dir_buf)];
    const vtk_path = try std.fmt.allocPrint(arena, "{s}/t009.vtk", .{tmp_dir});
    const ppm_path = try std.fmt.allocPrint(arena, "{s}/view.ppm", .{tmp_dir});
    const png_path = try std.fmt.allocPrint(arena, "{s}/export.png", .{tmp_dir});

    // `view` (the GUI): the flags are taken before the window, so a bad flag
    // after them is what stops the launch, not the guide flags.
    {
        var out_aw: std.Io.Writer.Allocating = .init(arena);
        var err_aw: std.Io.Writer.Allocating = .init(arena);
        const rc = try run(io, gpa, &.{ "zvr", "view", vtk_path, "--grid-floor", "--no-bounding-box", "--bounding-box", "--no-grid-floor", "--layout", "grid" }, &out_aw.writer, &err_aw.writer);
        try std.testing.expectEqual(@as(u8, 2), rc);
        if (std.mem.indexOf(u8, err_aw.written(), "invalid --layout") == null) {
            std.debug.print("T046 view: {s}\n", .{err_aw.written()});
            return error.TestUnexpectedResult;
        }
    }

    // Turned off by name, `view --headless` and `export` write what the T009
    // test takes without any guide flag (the off value is the default).
    const Case = struct {
        name: []const u8,
        argv: []const []const u8,
        stdout_want: ?u64,
        file: []const u8,
        file_want: ?u64,
    };
    const cases = [_]Case{
        .{ .name = "view off", .argv = &.{ "zvr", "view", vtk_path, "--headless", "--software", "--no-grid-floor", "--out", ppm_path, "--no-bounding-box" }, .stdout_want = sc011_3_view_stdout, .file = "view.ppm", .file_want = sc011_3_view_ppm },
        .{ .name = "export off", .argv = &.{ "zvr", "export", vtk_path, "--grid-floor", "--no-grid-floor", "-o", png_path, "--software", "--width", "640", "--height", "360", "--bounding-box", "--no-bounding-box" }, .stdout_want = sc011_3_export_stdout, .file = "export.png", .file_want = sc011_3_export_png },
        // Turned on: accepted and written (the pixels are checked with `sc011_10_*`).
        .{ .name = "view on", .argv = &.{ "zvr", "view", vtk_path, "--headless", "--software", "--grid-floor", "--bounding-box", "--out", ppm_path }, .stdout_want = null, .file = "view.ppm", .file_want = null },
        .{ .name = "export on", .argv = &.{ "zvr", "export", vtk_path, "-o", png_path, "--software", "--width", "640", "--height", "360", "--bounding-box", "--grid-floor" }, .stdout_want = null, .file = "export.png", .file_want = null },
    };
    var mismatch = false;
    for (cases) |c| {
        tmp.dir.deleteFile(io, c.file) catch {};
        var out_aw: std.Io.Writer.Allocating = .init(arena);
        var err_aw: std.Io.Writer.Allocating = .init(arena);
        const rc = try run(io, gpa, c.argv, &out_aw.writer, &err_aw.writer);
        if (rc != 0 or err_aw.written().len != 0) {
            std.debug.print("T046 {s}: exit {d}, stderr: {s}\n", .{ c.name, rc, err_aw.written() });
            mismatch = true;
            continue;
        }
        const file_bytes = try tmp.dir.readFileAlloc(io, c.file, arena, .limited(64 * 1024 * 1024));
        if (c.stdout_want) |want| {
            const got = std.hash.Wyhash.hash(0, try sc011_3NormalizeAlloc(arena, out_aw.written(), tmp_dir));
            if (got != want) {
                std.debug.print("T046 {s} stdout: got 0x{x:0>16}, want 0x{x:0>16}\n", .{ c.name, got, want });
                mismatch = true;
            }
        }
        if (c.file_want) |want| {
            const got = std.hash.Wyhash.hash(0, file_bytes);
            if (got != want) {
                std.debug.print("T046 {s} {s}: got 0x{x:0>16}, want 0x{x:0>16}\n", .{ c.name, c.file, got, want });
                mismatch = true;
            }
        }
    }
    try std.testing.expect(!mismatch);
}

test "T046 (green in T049): zvr --help changes from 010 only by one guide line after the display flags of view and export (contracts/cli-and-mcp.md 1.2)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var out_aw: std.Io.Writer.Allocating = .init(arena);
    var err_aw: std.Io.Writer.Allocating = .init(arena);
    try std.testing.expectEqual(@as(u8, 0), try run(io, gpa, &.{ "zvr", "--help" }, &out_aw.writer, &err_aw.writer));
    try std.testing.expectEqualStrings("", err_aw.written());
    const help = out_aw.written();

    // The line comes right after each of the two display flag lines (`view`, then `export`).
    const display_flags = "           [--theme <dark|light>] [--bg <theme|dark|light|black|white|#RRGGBB>] [--point-size <1..32>] [--line-width <1..8>]\n";
    const pair = try std.mem.concat(arena, u8, &.{ display_flags, sc011_3_usage_line });
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, help, display_flags));
    if (std.mem.count(u8, help, sc011_3_usage_line) != 2 or std.mem.count(u8, help, pair) != 2) {
        std.debug.print("T046 --help:\n{s}\n", .{help});
        return error.TestUnexpectedResult;
    }
    const export_at = std.mem.indexOf(u8, help, "  zvr export ").?;
    const first = std.mem.indexOf(u8, help, sc011_3_usage_line).?;
    const second = std.mem.lastIndexOf(u8, help, sc011_3_usage_line).?;
    try std.testing.expect(first < export_at and second > export_at);
    // Without the two lines, the text is the 010 one (`sc011_3_help_stdout`, T009).
    try std.testing.expectEqual(sc011_3_help_stdout, std.hash.Wyhash.hash(0, try sc011_3NormalizeAlloc(arena, help, "<no temporary folder>")));
}

// SC-011-10 (T046): the PNG with the grid floor and the bounding box on, the
// same value as `sc011_10_png_guides_on` of `src/render/vk_context.zig` (T044,
// the GUI export path). `std.hash.Wyhash.hash(0, bytes)` of the PNG under the
// T044 conditions: one 1-step cube layer (`t046_cube_vtk`), 64 x 64, the
// isometric view, every HUD element off, dark theme, default background, llvmpipe.
const sc011_10_png_guides_on: u64 = 0x6889f211f154f5d0;

/// The cube `testWriteGuiCubeStep(k = 0)` of `src/render/vk_context.zig` writes (T007, T044).
const t046_cube_vtk =
    \\# vtk DataFile Version 3.0
    \\009 GUI cube
    \\ASCII
    \\DATASET UNSTRUCTURED_GRID
    \\POINTS 8 float
    \\-1 -1 -1
    \\1 -1 -1
    \\1 1 -1
    \\-1 1 -1
    \\-1 -1 1
    \\1 -1 1
    \\1 1 1
    \\-1 1 1
    \\CELLS 1 9
    \\8 0 1 2 3 4 5 6 7
    \\CELL_TYPES 1
    \\12
    \\POINT_DATA 8
    \\SCALARS val float 1
    \\LOOKUP_TABLE default
    \\0
    \\1
    \\2
    \\3
    \\4
    \\5
    \\6
    \\7
    \\
;

test "T046 (green in T047, T049): zvr export with --grid-floor --bounding-box writes the PNG of the GUI export (SC-011-10)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "step_00.vtk", .data = t046_cube_vtk });
    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const tmp_dir = dir_buf[0..try tmp.dir.realPath(io, &dir_buf)];
    const vtk_path = try std.fmt.allocPrint(arena, "{s}/step_00.vtk", .{tmp_dir});
    const png_path = try std.fmt.allocPrint(arena, "{s}/guides.png", .{tmp_dir});

    var out_aw: std.Io.Writer.Allocating = .init(arena);
    var err_aw: std.Io.Writer.Allocating = .init(arena);
    const rc = try run(io, gpa, &.{ "zvr", "export", vtk_path, "-o", png_path, "--software", "--width", "64", "--height", "64", "--preset", "isometric", "--no-hud", "--grid-floor", "--bounding-box" }, &out_aw.writer, &err_aw.writer);
    if (rc != 0) std.debug.print("T046 export: {s}\n", .{err_aw.written()});
    try std.testing.expectEqual(@as(u8, 0), rc);
    try std.testing.expectEqualStrings("", err_aw.written());
    const got = std.hash.Wyhash.hash(0, try tmp.dir.readFileAlloc(io, "guides.png", arena, .limited(16 * 1024 * 1024)));
    if (got != sc011_10_png_guides_on) {
        std.debug.print("sc011_10 zvr export: got 0x{x:0>16}, want 0x{x:0>16}\n", .{ got, sc011_10_png_guides_on });
        return error.TestUnexpectedResult;
    }
}

/// Rows `[top, bottom]` of a binary PPM (`P6`) that hold a pixel other than the
/// top-left one (the background); `null` when every pixel is background.
fn t049FixDrawnRows(ppm: []const u8) !?[2]usize {
    var fields: [4][]const u8 = undefined;
    var n: usize = 0;
    var at: usize = 0;
    while (n < 4) {
        while (at < ppm.len and std.ascii.isWhitespace(ppm[at])) at += 1;
        const start = at;
        while (at < ppm.len and !std.ascii.isWhitespace(ppm[at])) at += 1;
        fields[n] = ppm[start..at];
        n += 1;
    }
    at += 1;
    if (!std.mem.eql(u8, fields[0], "P6")) return error.TestUnexpectedResult;
    const w = try std.fmt.parseInt(usize, fields[1], 10);
    const h = try std.fmt.parseInt(usize, fields[2], 10);
    const px = ppm[at..];
    if (px.len < w * h * 3) return error.TestUnexpectedResult;
    const bg = px[0..3];
    var top: ?usize = null;
    var bottom: usize = 0;
    for (0..h) |y| {
        for (0..w) |x| {
            const o = (y * w + x) * 3;
            if (!std.mem.eql(u8, px[o .. o + 3], bg)) {
                if (top == null) top = y;
                bottom = y;
                break;
            }
        }
    }
    return if (top) |t| .{ t, bottom } else null;
}

test "T049 fix: zvr export with a slice draws the bounding box over the range before the cut (FR-014, spec Edge Cases)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "step_00.vtk", .data = t046_cube_vtk });
    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const tmp_dir = dir_buf[0..try tmp.dir.realPath(io, &dir_buf)];
    const vtk_path = try std.fmt.allocPrint(arena, "{s}/step_00.vtk", .{tmp_dir});

    // The T044 view; the slice cuts the cube at y = 0 to a flat cross-section.
    const Case = struct { name: []const u8, extra: []const []const u8 };
    const cases = [_]Case{
        .{ .name = "whole_box", .extra = &.{"--bounding-box"} },
        .{ .name = "sliced_box", .extra = &.{ "--bounding-box", "--slice-axis", "y", "--slice-pos", "0.5" } },
        .{ .name = "sliced_no_box", .extra = &.{ "--slice-axis", "y", "--slice-pos", "0.5" } },
    };
    var rows: [cases.len]?[2]usize = undefined;
    for (cases, 0..) |c, n| {
        const out = try std.fmt.allocPrint(arena, "{s}/{s}.ppm", .{ tmp_dir, c.name });
        var argv: std.ArrayList([]const u8) = .empty;
        try argv.appendSlice(arena, &.{ "zvr", "export", vtk_path, "-o", out, "--software", "--width", "64", "--height", "64", "--preset", "isometric", "--no-hud" });
        try argv.appendSlice(arena, c.extra);
        var out_aw: std.Io.Writer.Allocating = .init(arena);
        var err_aw: std.Io.Writer.Allocating = .init(arena);
        const rc = try run(io, gpa, argv.items, &out_aw.writer, &err_aw.writer);
        if (rc != 0) std.debug.print("T049 fix {s}: {s}\n", .{ c.name, err_aw.written() });
        try std.testing.expectEqual(@as(u8, 0), rc);
        const sub = try std.fmt.allocPrint(arena, "{s}.ppm", .{c.name});
        rows[n] = try t049FixDrawnRows(try tmp.dir.readFileAlloc(io, sub, arena, .limited(1024 * 1024)));
        std.debug.print("T049 fix {s}: rows {any}\n", .{ c.name, rows[n] });
    }
    const whole = rows[0].?;
    const sliced_box = rows[1].?;
    const sliced_no_box = rows[2].?;
    // The box of the cut reaches the same rows as the box of the whole cube...
    try std.testing.expectEqual(whole, sliced_box);
    // ...and the flat cross-section alone does not, so the rows come from the box.
    try std.testing.expect(sliced_no_box[0] > whole[0] or sliced_no_box[1] < whole[1]);
}

/// The wide plate of `tmp/q8/wide.vtk` (x 0..4, y 0..1, z 0; 40 x 10 quads,
/// point scalar `x`) used for `FR-032` (SC-011-12).
fn t052WidePlateVtk(arena: std.mem.Allocator) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(arena);
    const w = &aw.writer;
    try w.writeAll("# vtk DataFile Version 3.0\nwide plate\nASCII\nDATASET POLYDATA\nPOINTS 451 float\n");
    for (0..11) |j| for (0..41) |i| try w.print("{d:.1} {d:.1} 0.0\n", .{ @as(f32, @floatFromInt(i)) * 0.1, @as(f32, @floatFromInt(j)) * 0.1 });
    try w.writeAll("POLYGONS 400 2000\n");
    for (0..10) |j| for (0..40) |i| {
        const a = j * 41 + i;
        try w.print("4 {d} {d} {d} {d}\n", .{ a, a + 1, a + 42, a + 41 });
    };
    try w.writeAll("POINT_DATA 451\nSCALARS x float 1\nLOOKUP_TABLE default\n");
    for (0..11) |_| for (0..41) |i| try w.print("{d:.1}\n", .{@as(f32, @floatFromInt(i)) * 0.1});
    return aw.written();
}

/// Of a binary PPM (`P6`): the width, the pixels of the left and the right
/// column that differ from the top-left pixel (the background), and of the whole image.
fn t052PpmEdgeInk(ppm: []const u8) !struct { width: usize, left: usize, right: usize, all: usize } {
    var fields: [4][]const u8 = undefined;
    var at: usize = 0;
    for (&fields) |*f| {
        while (at < ppm.len and std.ascii.isWhitespace(ppm[at])) at += 1;
        const start = at;
        while (at < ppm.len and !std.ascii.isWhitespace(ppm[at])) at += 1;
        f.* = ppm[start..at];
    }
    at += 1;
    if (!std.mem.eql(u8, fields[0], "P6")) return error.TestUnexpectedResult;
    const w = try std.fmt.parseInt(usize, fields[1], 10);
    const h = try std.fmt.parseInt(usize, fields[2], 10);
    const px = ppm[at..];
    if (px.len < w * h * 3) return error.TestUnexpectedResult;
    const bg = px[0..3];
    var left: usize = 0;
    var right: usize = 0;
    var all: usize = 0;
    for (0..h) |y| for (0..w) |x| {
        const o = (y * w + x) * 3;
        if (std.mem.eql(u8, px[o .. o + 3], bg)) continue;
        all += 1;
        if (x == 0) left += 1;
        if (x == w - 1) right += 1;
    };
    return .{ .width = w, .left = left, .right = right, .all = all };
}

fn t052RunEdge(io: std.Io, gpa: std.mem.Allocator, arena: std.mem.Allocator, tmp: std.testing.TmpDir, name: []const u8, argv: []const []const u8, sub: []const u8) !void {
    var out_aw: std.Io.Writer.Allocating = .init(arena);
    var err_aw: std.Io.Writer.Allocating = .init(arena);
    const rc = try run(io, gpa, argv, &out_aw.writer, &err_aw.writer);
    if (rc != 0) std.debug.print("T052 {s}: {s}\n", .{ name, err_aw.written() });
    try std.testing.expectEqual(@as(u8, 0), rc);
    const ink = try t052PpmEdgeInk(try tmp.dir.readFileAlloc(io, sub, arena, .limited(64 * 1024 * 1024)));
    try std.testing.expectEqual(@as(usize, 720), ink.width);
    if (ink.left != 0 or ink.right != 0 or ink.all == 0) {
        std.debug.print("T052 {s}: plate pixels in the left column {d}, right column {d}, image {d}\n", .{ name, ink.left, ink.right, ink.all });
        return error.TestUnexpectedResult;
    }
}

test "T052 (green in T053): zvr export --preset front at 720x1280 keeps both ends of the wide plate inside (FR-032, SC-011-12)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "wide.vtk", .data = try t052WidePlateVtk(arena) });
    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const tmp_dir = dir_buf[0..try tmp.dir.realPath(io, &dir_buf)];
    const vtk_path = try std.fmt.allocPrint(arena, "{s}/wide.vtk", .{tmp_dir});
    const out = try std.fmt.allocPrint(arena, "{s}/tall.ppm", .{tmp_dir});
    try t052RunEdge(io, gpa, arena, tmp, "zvr export", &.{ "zvr", "export", vtk_path, "-o", out, "--software", "--preset", "front", "--width", "720", "--height", "1280", "--no-hud" }, "tall.ppm");
}

test "T052 (green in T054a): zvr view --headless at 720x1280 with yaw 0 and pitch 0 keeps both ends of the wide plate inside (FR-032, SC-011-12)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "wide.vtk", .data = try t052WidePlateVtk(arena) });
    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const tmp_dir = dir_buf[0..try tmp.dir.realPath(io, &dir_buf)];
    const vtk_path = try std.fmt.allocPrint(arena, "{s}/wide.vtk", .{tmp_dir});
    const out = try std.fmt.allocPrint(arena, "{s}/view.ppm", .{tmp_dir});
    try t052RunEdge(io, gpa, arena, tmp, "zvr view --headless", &.{ "zvr", "view", vtk_path, "--headless", "--software", "--width", "720", "--height", "1280", "--yaw", "0", "--pitch", "0", "--out", out }, "view.ppm");
}

/// Runs one MCP tool call on `server` and returns its `result` object (T036).
fn t036McpCall(server: *mcp_server.McpServer, arena: std.mem.Allocator, id: u32, name: []const u8, args_json: []const u8) !std.json.ObjectMap {
    const line = try std.fmt.allocPrint(arena, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":\"tools/call\",\"params\":{{\"name\":\"{s}\",\"arguments\":{s}}}}}", .{ id, name, args_json });
    var aw: std.Io.Writer.Allocating = .init(arena);
    try server.handleLine(line, &aw.writer);
    const root = try std.json.parseFromSliceLeaky(std.json.Value, arena, aw.written(), .{});
    const result = root.object.get("result").?.object;
    if (result.get("isError")) |v| if (v == .bool and v.bool) {
        std.debug.print("T036 {s}: {s}\n", .{ name, aw.written() });
        return error.TestUnexpectedResult;
    };
    return result;
}

test "T036: --preset fit frames like MCP zvr_set_camera preset fit and draws the same pixels (FR-016, SC-001a)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // `fit` is its own preset now, not `isometric` (any case, like the others).
    try std.testing.expectEqual(camera.CameraPreset.fit, try parsePreset("fit"));
    try std.testing.expectEqual(camera.CameraPreset.fit, try parsePreset("FIT"));
    try std.testing.expectEqual(camera.CameraPreset.isometric, try parsePreset("isometric"));
    var usage_aw: std.Io.Writer.Allocating = .init(arena);
    try printUsage(&usage_aw.writer);
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, usage_aw.written(), sc012_usage_preset_fit));

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "wide.vtk", .data = try t052WidePlateVtk(arena) });
    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const tmp_dir = dir_buf[0..try tmp.dir.realPath(io, &dir_buf)];
    const vtk_path = try std.fmt.allocPrint(arena, "{s}/wide.vtk", .{tmp_dir});

    var server = mcp_server.McpServer.init(io, gpa, gen_interface_ttf, true);
    defer server.deinit();
    var vtk_json: std.Io.Writer.Allocating = .init(arena);
    try std.json.Stringify.value(vtk_path, .{}, &vtk_json.writer);
    _ = try t036McpCall(&server, arena, 1, "zvr_load_dataset", try std.fmt.allocPrint(arena, "{{\"path\":{s}}}", .{vtk_json.written()}));

    const Case = struct { w: u32, h: u32, yaw: ?f32, pitch: ?f32 };
    // The first case keeps the orientation after loading (the default one).
    const cases = [_]Case{
        .{ .w = 640, .h = 360, .yaw = null, .pitch = null },
        .{ .w = 640, .h = 360, .yaw = 30.0, .pitch = 10.0 },
        .{ .w = 360, .h = 640, .yaw = -50.0, .pitch = 25.0 },
    };
    var mismatch = false;
    for (cases, 0..) |c, n| {
        const id: u32 = @intCast(10 + 10 * n);
        const size = [_][]const u8{ "--width", try std.fmt.allocPrint(arena, "{d}", .{c.w}), "--height", try std.fmt.allocPrint(arena, "{d}", .{c.h}) };
        var angles: std.ArrayList([]const u8) = .empty;
        var mcp_angles: []const u8 = "";
        if (c.yaw) |y| {
            try angles.appendSlice(arena, &.{ "--yaw", try std.fmt.allocPrint(arena, "{d}", .{y}), "--pitch", try std.fmt.allocPrint(arena, "{d}", .{c.pitch.?}) });
            mcp_angles = try std.fmt.allocPrint(arena, ",\"yaw_deg\":{d},\"pitch_deg\":{d}", .{ y, c.pitch.? });
        }

        // MCP: `zvr_set_camera {preset: "fit"}`, then draw.
        _ = try t036McpCall(&server, arena, id, "zvr_set_camera", try std.fmt.allocPrint(arena, "{{\"preset\":\"fit\"{s}}}", .{mcp_angles}));
        const mcp_sub = try std.fmt.allocPrint(arena, "mcp{d}.ppm", .{n});
        var mcp_out: std.Io.Writer.Allocating = .init(arena);
        try std.json.Stringify.value(try std.fmt.allocPrint(arena, "{s}/{s}", .{ tmp_dir, mcp_sub }), .{}, &mcp_out.writer);
        _ = try t036McpCall(&server, arena, id + 1, "zvr_export_media", try std.fmt.allocPrint(arena, "{{\"output_path\":{s},\"width\":{d},\"height\":{d},\"mode\":\"snapshot\",\"show_hud\":false}}", .{ mcp_out.written(), c.w, c.h }));

        // CLI: `--preset fit`, and `--preset isometric` (what `fit` meant before 012).
        var ppm: [2][]const u8 = undefined;
        for ([_][]const u8{ "fit", "isometric" }, 0..) |preset, k| {
            const sub = try std.fmt.allocPrint(arena, "cli{d}_{s}.ppm", .{ n, preset });
            var argv: std.ArrayList([]const u8) = .empty;
            try argv.appendSlice(arena, &.{ "zvr", "export", vtk_path, "-o", try std.fmt.allocPrint(arena, "{s}/{s}", .{ tmp_dir, sub }), "--software", "--no-hud", "--preset", preset });
            try argv.appendSlice(arena, &size);
            try argv.appendSlice(arena, angles.items);
            var out_aw: std.Io.Writer.Allocating = .init(arena);
            var err_aw: std.Io.Writer.Allocating = .init(arena);
            const rc = try run(io, gpa, argv.items, &out_aw.writer, &err_aw.writer);
            if (rc != 0) std.debug.print("T036 zvr export --preset {s}: {s}\n", .{ preset, err_aw.written() });
            try std.testing.expectEqual(@as(u8, 0), rc);
            ppm[k] = try tmp.dir.readFileAlloc(io, sub, arena, .limited(64 * 1024 * 1024));
        }
        const mcp_ppm = try tmp.dir.readFileAlloc(io, mcp_sub, arena, .limited(64 * 1024 * 1024));

        // The camera: what the CLI export starts from with `--preset fit`, and the
        // MCP camera after `preset: "fit"` as MCP draws it (`server.cam` with the
        // distance multiplied by `fitScale`, like `drawCamera`; 1 at a landscape size).
        const cli_cfg: video_exporter.ExportConfig = .{ .width = c.w, .height = c.h, .preset = .fit, .yaw_deg = c.yaw, .pitch_deg = c.pitch };
        const aspect = @as(f32, @floatFromInt(c.w)) / @as(f32, @floatFromInt(c.h));
        const cli_cam = video_exporter.exportBaseCamera(cli_cfg, server.mesh_bbox, aspect, null);
        var mcp_cam = server.cam;
        const k = camera.fitScale(aspect, mcp_cam.fov_y_rad);
        if (k != 1.0) mcp_cam.distance = std.math.clamp(mcp_cam.distance * k, mcp_cam.min_dist, mcp_cam.max_dist);
        mcp_cam.clampState();
        for (0..3) |a| try std.testing.expectApproxEqAbs(mcp_cam.target[a], cli_cam.target[a], 1e-6);
        try std.testing.expectApproxEqRel(mcp_cam.distance, cli_cam.distance, 1e-6);
        try std.testing.expectApproxEqAbs(mcp_cam.yaw_rad, cli_cam.yaw_rad, 1e-6);
        try std.testing.expectApproxEqAbs(mcp_cam.pitch_rad, cli_cam.pitch_rad, 1e-6);

        // The pixels: CLI `fit` against MCP `fit` (SC-001a) and against the
        // CLI `isometric` (the old CLI `fit`).
        var diff_mcp: usize = 0;
        var diff_iso: usize = 0;
        if (ppm[0].len != mcp_ppm.len or ppm[0].len != ppm[1].len) return error.TestUnexpectedResult;
        for (ppm[0], mcp_ppm, ppm[1]) |a, b, i| {
            diff_mcp += @intFromBool(a != b);
            diff_iso += @intFromBool(a != i);
        }
        std.debug.print("T036 {d}x{d} yaw {?d} pitch {?d}: camera target {any} distance {d} yaw {d} pitch {d}; bytes differing from MCP fit {d}, from CLI isometric {d} (of {d})\n", .{ c.w, c.h, c.yaw, c.pitch, cli_cam.target, cli_cam.distance, cli_cam.yaw_rad, cli_cam.pitch_rad, diff_mcp, diff_iso, ppm[0].len });
        if (diff_mcp != 0 or diff_iso != 0) mismatch = true;
    }
    try std.testing.expect(!mismatch);
    try std.testing.expectEqual(@as(u32, 0), server.vk.?.validationErrorCount());
}

test "pin (refactor step 6): setProcessEnviron stores the given map" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    const saved = process_environ;
    defer process_environ = saved;

    var env = std.process.Environ.Map.init(std.testing.allocator);
    defer env.deinit();
    try env.put("ZVR_FFMPEG", "/opt/ffmpeg/bin/ffmpeg");

    setProcessEnviron(&env);
    try std.testing.expect(process_environ != null);
    try std.testing.expect(process_environ.? == &env);
    try std.testing.expectEqualStrings("/opt/ffmpeg/bin/ffmpeg", process_environ.?.get("ZVR_FFMPEG").?);

    var other = std.process.Environ.Map.init(std.testing.allocator);
    defer other.deinit();
    setProcessEnviron(&other);
    try std.testing.expect(process_environ.? == &other);
    try std.testing.expectEqual(@as(?[]const u8, null), process_environ.?.get("ZVR_FFMPEG"));
}

test "014 FR-002: --version prints the zvr name, and the usage names the zvr command" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var out_aw: std.Io.Writer.Allocating = .init(gpa);
    defer out_aw.deinit();
    var err_aw: std.Io.Writer.Allocating = .init(gpa);
    defer err_aw.deinit();

    try std.testing.expectEqual(@as(u8, 0), try run(io, gpa, &.{ "zvr", "--version" }, &out_aw.writer, &err_aw.writer));
    try std.testing.expectEqualStrings("zvr 0.1.0\n", out_aw.written());

    out_aw.clearRetainingCapacity();
    try std.testing.expectEqual(@as(u8, 0), try run(io, gpa, &.{ "zvr", "--help" }, &out_aw.writer, &err_aw.writer));
    try std.testing.expect(std.mem.indexOf(u8, out_aw.written(), "  zvr inspect ") != null);
    try std.testing.expect(std.mem.indexOf(u8, out_aw.written(), "ZVR_FFMPEG") != null);
    try std.testing.expect(std.mem.indexOf(u8, out_aw.written(), "p3") == null);
}

test "018 FR-001/FR-002/FR-003 (CLI): inspect unrounded Float32/non-finite time and export --time-var/--time-sync" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "f32");
    for ([_]f64{ 0.1, std.math.nan(f64), std.math.inf(f64), -std.math.inf(f64) }, 0..) |t, k| {
        const xml = try dataset_sequence.test013TimeVtuAlloc(gpa, "Float32", t);
        defer gpa.free(xml);
        var name_buf: [32]u8 = undefined;
        try tmp.dir.writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&name_buf, "f32/s_{d}.vtu", .{k + 1}), .data = xml });
    }
    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const tmp_dir = dir_buf[0..try tmp.dir.realPath(io, &dir_buf)];
    const f32_dir = try std.fmt.allocPrint(arena, "{s}/f32", .{tmp_dir});

    var out_aw: std.Io.Writer.Allocating = .init(gpa);
    defer out_aw.deinit();
    var err_aw: std.Io.Writer.Allocating = .init(gpa);
    defer err_aw.deinit();

    // FR-003: inspect --json prints 0.1 (Float32) and "nan"/"inf"/"-inf".
    const rc = try run(io, gpa, &.{ "zvr", "inspect", f32_dir, "--all-steps", "--time-var", "TimeValue", "--json" }, &out_aw.writer, &err_aw.writer);
    try std.testing.expectEqual(@as(u8, 0), rc);
    const json_out = out_aw.written();
    try std.testing.expect(std.mem.indexOf(u8, json_out, "\"time\":0.1") != null);
    try std.testing.expect(std.mem.indexOf(u8, json_out, "\"time\":\"nan\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json_out, "\"time\":\"inf\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json_out, "\"time\":\"-inf\"") != null);

    // FR-002 + FR-001: export applies --time-var across layers (plain layer 0 + timed layer 1) with --time-sync time.
    const plain_vtk =
        \\# vtk DataFile Version 4.2
        \\plain
        \\ASCII
        \\DATASET UNSTRUCTURED_GRID
        \\POINTS 4 float
        \\0 0 0
        \\1 0 0
        \\0 1 0
        \\0 0 1
        \\CELLS 1 5
        \\4 0 1 2 3
        \\CELL_TYPES 1
        \\10
        \\
    ;
    try tmp.dir.writeFile(io, .{ .sub_path = "plain.vtk", .data = plain_vtk });
    const plain_path = try std.fmt.allocPrint(arena, "{s}/plain.vtk", .{tmp_dir});
    const out_png = try std.fmt.allocPrint(arena, "{s}/out.png", .{tmp_dir});
    out_aw.clearRetainingCapacity();
    err_aw.clearRetainingCapacity();
    const exp_rc = try run(io, gpa, &.{ "zvr", "export", plain_path, "--layer", f32_dir, "--time-var", "TimeValue", "--time-sync", "time", "-o", out_png, "--software", "--width", "64", "--height", "64" }, &out_aw.writer, &err_aw.writer);
    try std.testing.expectEqual(@as(u8, 0), exp_rc);
}

/// One step of a `028` test series: a tetrahedron of the extents `dims` at
/// `origin` with the `TimeValue` `time` (`null`: no time).
const T028Step = struct {
    time: ?f64,
    dims: [3]f32,
    origin: [3]f32 = .{ 0, 0, 0 },
};

// No two steps have the same shape, so an image names the step drawn. `late`
// is larger than the others and off their center, so it changes the camera and
// the slice wherever it is counted in.
const t028_early = [_]T028Step{
    .{ .time = 0, .dims = .{ 1, 1, 1 } },
    .{ .time = 1, .dims = .{ 1, 1.5, 1 } },
    .{ .time = 2, .dims = .{ 1, 2, 1.5 } },
};
const t028_late = [_]T028Step{
    .{ .time = 1, .dims = .{ 3, 2, 1 }, .origin = .{ 2, 0, 3 } },
    .{ .time = 2, .dims = .{ 3, 1, 2 }, .origin = .{ 2, 0, 3 } },
};
const t028_plain = [_]T028Step{
    .{ .time = null, .dims = .{ 1, 2, 1 } },
    .{ .time = null, .dims = .{ 2, 1, 1 } },
};
const t028_a = [_]T028Step{
    .{ .time = 0, .dims = .{ 1, 1, 2 } },
    .{ .time = 1, .dims = .{ 2, 2, 1 } },
};
/// The times are out of order: the earliest one is step 1.
const t028_unord = [_]T028Step{
    .{ .time = 2, .dims = .{ 1.5, 1, 1 } },
    .{ .time = 0, .dims = .{ 1, 1.5, 2 } },
    .{ .time = 1, .dims = .{ 2, 1, 1.5 } },
};
const t028_shrink = [_]T028Step{
    .{ .time = 0.5, .dims = .{ 8, 1, 1 } },
    .{ .time = 1.5, .dims = .{ 4, 1, 1 } },
    .{ .time = 2.5, .dims = .{ 1, 1, 1 } },
};
const t028_a4 = [_]T028Step{
    .{ .time = 0, .dims = .{ 1, 1, 1 } },
    .{ .time = 1, .dims = .{ 2, 1, 1 } },
    .{ .time = 2, .dims = .{ 1, 2, 1 } },
    .{ .time = 3, .dims = .{ 1, 1, 2 } },
};

const T028Out = struct {
    rc: u8,
    stdout: []const u8,
    stderr: []const u8,
    /// The file written; empty when there is none.
    file: []const u8,
};

/// The `028` test series in a temporary folder, and the commands run on them.
const T028Fixture = struct {
    io: std.Io,
    gpa: std.mem.Allocator,
    arena: std.mem.Allocator,
    tmp: std.testing.TmpDir,
    tmp_dir: []const u8,

    fn init(io: std.Io, gpa: std.mem.Allocator, arena: std.mem.Allocator) !T028Fixture {
        var tmp = std.testing.tmpDir(.{});
        errdefer tmp.cleanup();
        var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const tmp_dir = try arena.dupe(u8, dir_buf[0..try tmp.dir.realPath(io, &dir_buf)]);
        const self: T028Fixture = .{ .io = io, .gpa = gpa, .arena = arena, .tmp = tmp, .tmp_dir = tmp_dir };
        try self.writeSeries("early", &t028_early);
        try self.writeSeries("late", &t028_late);
        try self.writeSeries("plain", &t028_plain);
        try self.writeSeries("a", &t028_a);
        try self.writeSeries("unord", &t028_unord);
        try self.writeSeries("shrink", &t028_shrink);
        try self.writeSeries("a4", &t028_a4);
        // Folders with only the file that is to be drawn (SC-003).
        try self.writeSeries("early0", t028_early[0..1]);
        try self.writeSeries("plain0", t028_plain[0..1]);
        try self.writeSeries("a0", t028_a[0..1]);
        try self.writeSeries("unord0", t028_unord[0..1]);
        try self.writeSeries("unord1", t028_unord[1..2]);
        return self;
    }

    fn deinit(self: *T028Fixture) void {
        self.tmp.cleanup();
    }

    /// Writes `steps` as the VTU files `<sub>/s_000.vtu`, ...
    fn writeSeries(self: T028Fixture, sub: []const u8, steps: []const T028Step) !void {
        try self.tmp.dir.createDirPath(self.io, sub);
        for (steps, 0..) |s, k| {
            const field = if (s.time) |t|
                try std.fmt.allocPrint(self.arena, "<FieldData><DataArray type=\"Float64\" Name=\"TimeValue\" NumberOfTuples=\"1\" format=\"ascii\">{d}</DataArray></FieldData>", .{t})
            else
                "";
            const o = s.origin;
            const text = try std.fmt.allocPrint(self.arena,
                \\<VTKFile type="UnstructuredGrid" version="0.1" byte_order="LittleEndian"><UnstructuredGrid>{s}
                \\<Piece NumberOfPoints="4" NumberOfCells="1">
                \\<PointData Scalars="p"><DataArray type="Float32" Name="p" format="ascii">1 2 3 4</DataArray></PointData>
                \\<Points><DataArray type="Float32" NumberOfComponents="3" format="ascii">{d} {d} {d} {d} {d} {d} {d} {d} {d} {d} {d} {d}</DataArray></Points>
                \\<Cells><DataArray type="Int32" Name="connectivity" format="ascii">0 1 2 3</DataArray><DataArray type="Int32" Name="offsets" format="ascii">4</DataArray><DataArray type="UInt8" Name="types" format="ascii">10</DataArray></Cells>
                \\</Piece></UnstructuredGrid></VTKFile>
                \\
            , .{
                field,
                o[0],
                o[1],
                o[2],
                o[0] + s.dims[0],
                o[1],
                o[2],
                o[0],
                o[1] + s.dims[1],
                o[2],
                o[0],
                o[1],
                o[2] + s.dims[2],
            });
            const name = try std.fmt.allocPrint(self.arena, "{s}/s_{d:0>3}.vtu", .{ sub, k });
            try self.tmp.dir.writeFile(self.io, .{ .sub_path = name, .data = text });
        }
    }

    fn path(self: T028Fixture, sub: []const u8) ![]const u8 {
        return std.fmt.allocPrint(self.arena, "{s}/{s}", .{ self.tmp_dir, sub });
    }

    /// Runs `zvr <argv>` and reads `<tmp>/<out_sub>`.
    fn runZvr(self: T028Fixture, argv: []const []const u8, out_sub: []const u8) !T028Out {
        self.tmp.dir.deleteFile(self.io, out_sub) catch {};
        var out_aw: std.Io.Writer.Allocating = .init(self.arena);
        var err_aw: std.Io.Writer.Allocating = .init(self.arena);
        const rc = try run(self.io, self.gpa, argv, &out_aw.writer, &err_aw.writer);
        const file = self.tmp.dir.readFileAlloc(self.io, out_sub, self.arena, .limited(64 * 1024 * 1024)) catch |err| switch (err) {
            error.FileNotFound => "",
            else => return err,
        };
        return .{ .rc = rc, .stdout = out_aw.written(), .stderr = err_aw.written(), .file = file };
    }

    /// `zvr view <args> --headless` drawing one 96x96 frame into a PPM.
    fn view(self: T028Fixture, args: []const []const u8) !T028Out {
        const argv = try std.mem.concat(self.arena, []const u8, &.{
            &.{ "zvr", "view" },
            args,
            &.{ "--headless", "--software", "--width", "96", "--height", "96", "--frames", "1", "--out", try self.path("view.ppm") },
        });
        return self.runZvr(argv, "view.ppm");
    }

    /// `zvr export <args> --mode snapshot --no-hud` into a 128x96 PNG.
    fn exportPng(self: T028Fixture, args: []const []const u8) !T028Out {
        const argv = try std.mem.concat(self.arena, []const u8, &.{
            &.{ "zvr", "export" },
            args,
            &.{ "--mode", "snapshot", "--no-hud", "--software", "--width", "128", "--height", "96", "-o", try self.path("export.png") },
        });
        return self.runZvr(argv, "export.png");
    }
};

/// `got` succeeded without validation errors and wrote the bytes of `want`.
fn t028ExpectSameFile(name: []const u8, want: T028Out, got: T028Out) !void {
    if (got.rc == 0 and want.rc == 0 and want.file.len > 0 and std.mem.eql(u8, want.file, got.file) and
        std.mem.indexOf(u8, got.stdout, "validation_errors: 0\n") != null) return;
    std.debug.print("028 {s}: exit {d} (want {d}), file 0x{x:0>16} (want 0x{x:0>16})\nstdout: {s}\nstderr: {s}\n", .{
        name,                              got.rc,                             want.rc,
        std.hash.Wyhash.hash(0, got.file), std.hash.Wyhash.hash(0, want.file), got.stdout,
        got.stderr,
    });
    return error.TestUnexpectedResult;
}

const t028_time_variable_line = "time_variable:     TimeValue\n";
const t028_warning = "warning: comparison flags (--layout, --color-scale, --compare-hud, --layer-*, --auto-space-x) are not applied to view --headless; use zvr export\n";

test "028 US3-1 (CLI): view --headless takes --time-var for every layer, names the chosen axis, and exits as export does (FR-005, FR-012, SC-003)" {
    const gpa = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    var fx = try T028Fixture.init(std.testing.io, gpa, arena_state.allocator());
    defer fx.deinit();
    const plain = try fx.path("plain");
    const a = try fx.path("a");

    // Only the second layer has `TimeValue`; with step sync both draw their first file.
    const want = try fx.view(&.{ try fx.path("plain0"), "--layer", try fx.path("a0") });
    const got = try fx.view(&.{ plain, "--layer", a, "--time-var", "TimeValue" });
    try t028ExpectSameFile("plain + a", want, got);
    try std.testing.expectEqualStrings("", got.stderr);
    try std.testing.expect(std.mem.indexOf(u8, got.stdout, t028_time_variable_line) != null);
    try std.testing.expectEqual(got.rc, (try fx.exportPng(&.{ plain, "--layer", a, "--time-var", "TimeValue" })).rc);

    // The first layer has it: as before.
    const a_first = try fx.view(&.{ a, "--layer", plain, "--time-var", "TimeValue" });
    try std.testing.expectEqual(@as(u8, 0), a_first.rc);
    try std.testing.expect(std.mem.indexOf(u8, a_first.stdout, t028_time_variable_line) != null);

    // No layer has the name.
    const none = try fx.view(&.{ plain, "--layer", a, "--time-var", "nosuch" });
    try std.testing.expectEqual(@as(u8, 2), none.rc);
    try std.testing.expectEqualStrings("error: unknown time variable 'nosuch'\n", none.stderr);
    try std.testing.expectEqualStrings("", none.file);
    const none_export = try fx.exportPng(&.{ plain, "--layer", a, "--time-var", "nosuch" });
    try std.testing.expectEqual(none.rc, none_export.rc);
    try std.testing.expectEqualStrings(none.stderr, none_export.stderr);
}

test "028 US3-2 (CLI): view --headless --time-sync time draws the earliest time without a layer not yet started, as export does (FR-005, SC-003)" {
    const gpa = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    var fx = try T028Fixture.init(std.testing.io, gpa, arena_state.allocator());
    defer fx.deinit();
    const early = try fx.path("early");
    const late = try fx.path("late");
    const unord = try fx.path("unord");
    const early0 = try fx.path("early0");
    const unord1 = try fx.path("unord1");
    const time_flags = [_][]const u8{ "--time-var", "TimeValue", "--time-sync", "time" };

    // The images compared with: each draws something, and no two are the same.
    const want_early0 = try fx.view(&.{early0});
    const want_unord0 = try fx.view(&.{try fx.path("unord0")});
    const want_unord1 = try fx.view(&.{unord1});
    const want_early0_a0 = try fx.view(&.{ early0, "--layer", try fx.path("a0") });
    const wants = [_]T028Out{ want_early0, want_unord0, want_unord1, want_early0_a0 };
    for (wants, 0..) |w, i| {
        try std.testing.expectEqual(@as(u8, 0), w.rc);
        try std.testing.expect((try t052PpmEdgeInk(w.file)).all > 0);
        for (wants[0..i]) |other| try std.testing.expect(!std.mem.eql(u8, w.file, other.file));
    }

    const Case = struct { name: []const u8, base: []const u8, layers: []const []const u8, want: T028Out, only: []const u8 };
    const cases = [_]Case{
        // `late` starts at time 1 and is not drawn at time 0.
        .{ .name = "early + late", .base = early, .layers = &.{ "--layer", late }, .want = want_early0, .only = early0 },
        // First, it leaves the camera and the slice to `early`.
        .{ .name = "late + early", .base = late, .layers = &.{ "--layer", early }, .want = want_early0, .only = early0 },
        // The earliest time of `unord` is its step 1.
        .{ .name = "unord + late", .base = unord, .layers = &.{ "--layer", late }, .want = want_unord1, .only = unord1 },
    };
    for (cases) |c| {
        const args = try std.mem.concat(fx.arena, []const u8, &.{ &.{c.base}, c.layers, &time_flags });
        const got = try fx.view(args);
        try t028ExpectSameFile(c.name, c.want, got);
        try std.testing.expectEqualStrings("", got.stderr);
        try std.testing.expect(std.mem.indexOf(u8, got.stdout, t028_time_variable_line) != null);
        // `export` draws the same file only.
        try t028ExpectSameFile(c.name, try fx.exportPng(&.{c.only}), try fx.exportPng(args));
    }

    // A layer not yet started between two that are drawn.
    const three = try fx.view(&.{ early, "--layer", late, "--layer", try fx.path("a"), "--time-var", "TimeValue", "--time-sync", "time" });
    try t028ExpectSameFile("early + late + a", want_early0_a0, three);

    // Without `--layer` the first file is drawn, as before.
    const single = try fx.view(&.{ unord, "--time-var", "TimeValue", "--time-sync", "time" });
    try t028ExpectSameFile("unord", want_unord0, single);
}

// Taken before the `028` change (`sc011_3NormalizeAlloc` for the stdout).
const t028_step_ppm: u64 = 0xfb02e1359baaf6d1;
const t028_step_stdout: u64 = 0x4dab0ab9e9e327a3;
const t028_no_time_var_stdout: u64 = 0xd93388107d91d7be;
const t028_late_first_ppm: u64 = 0x22c5037b0bcd4893;
const t028_late_first_stdout: u64 = 0x15b88af41c4ad9d0;
const t028_single_ppm: u64 = 0x86479ca569212eb7;
const t028_single_stdout: u64 = 0x7823a04b19065486;

test "028 US3-3 (CLI): view --headless with --time-sync step, without it, and without --layer keeps the image and the output (FR-005, FR-013)" {
    const gpa = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    var fx = try T028Fixture.init(std.testing.io, gpa, arena_state.allocator());
    defer fx.deinit();
    const early = try fx.path("early");
    const late = try fx.path("late");

    const Case = struct { name: []const u8, args: []const []const u8, ppm: u64, stdout: u64 };
    const cases = [_]Case{
        .{ .name = "step", .args = &.{ early, "--layer", late, "--time-var", "TimeValue", "--time-sync", "step" }, .ppm = t028_step_ppm, .stdout = t028_step_stdout },
        .{ .name = "no --time-sync", .args = &.{ early, "--layer", late, "--time-var", "TimeValue" }, .ppm = t028_step_ppm, .stdout = t028_step_stdout },
        .{ .name = "no --time-var", .args = &.{ early, "--layer", late }, .ppm = t028_step_ppm, .stdout = t028_no_time_var_stdout },
        .{ .name = "late first", .args = &.{ late, "--layer", early, "--time-var", "TimeValue" }, .ppm = t028_late_first_ppm, .stdout = t028_late_first_stdout },
        .{ .name = "no --layer", .args = &.{ try fx.path("unord"), "--time-var", "TimeValue", "--time-sync", "time" }, .ppm = t028_single_ppm, .stdout = t028_single_stdout },
    };
    var mismatch = false;
    for (cases) |c| {
        const got = try fx.view(c.args);
        try std.testing.expectEqual(@as(u8, 0), got.rc);
        const stdout = try sc011_3NormalizeAlloc(fx.arena, got.stdout, fx.tmp_dir);
        const got_ppm = std.hash.Wyhash.hash(0, got.file);
        const got_stdout = std.hash.Wyhash.hash(0, stdout);
        if (got_ppm != c.ppm or got_stdout != c.stdout) {
            std.debug.print("028 US3-3 {s}: ppm 0x{x:0>16} (want 0x{x:0>16}), stdout 0x{x:0>16} (want 0x{x:0>16})\n{s}\n", .{ c.name, got_ppm, c.ppm, got_stdout, c.stdout, stdout });
            mismatch = true;
        }
    }
    try std.testing.expect(!mismatch);
}

test "028 US3-4 (CLI): view --headless warns for the comparison flags it does not apply, not for --time-sync (FR-005)" {
    const gpa = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    var fx = try T028Fixture.init(std.testing.io, gpa, arena_state.allocator());
    defer fx.deinit();
    const early = try fx.path("early");
    const late = try fx.path("late");

    const Case = struct { args: []const []const u8, stderr: []const u8 };
    const cases = [_]Case{
        .{ .args = &.{ early, "--layer", late, "--time-sync", "time" }, .stderr = "" },
        .{ .args = &.{ early, "--layer", late, "--time-sync", "step" }, .stderr = "" },
        .{ .args = &.{ early, "--time-sync", "time" }, .stderr = "" },
        .{ .args = &.{ early, "--layer", late, "--layout", "side-by-side" }, .stderr = t028_warning },
        .{ .args = &.{ early, "--layer", late, "--time-sync", "time", "--auto-space-x" }, .stderr = t028_warning },
        .{ .args = &.{ early, "--layer", late, "--time-sync", "time", "--layer-opacity", "1:0.5" }, .stderr = t028_warning },
    };
    for (cases) |c| {
        const got = try fx.view(c.args);
        try std.testing.expectEqual(@as(u8, 0), got.rc);
        try std.testing.expectEqualStrings(c.stderr, got.stderr);
    }
}

// Taken before the `028` change.
const t028_no_auto_space_png: u64 = 0x4acb9c4eaeaa5a0d;

test "028 US7-1 (CLI): export --auto-space-x measures the steps the time flags draw (FR-012, FR-013)" {
    const gpa = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    var fx = try T028Fixture.init(std.testing.io, gpa, arena_state.allocator());
    defer fx.deinit();
    const shrink = try fx.path("shrink");
    const a4 = try fx.path("a4");

    const timed = [_][]const u8{ shrink, "--layer", a4, "--time-var", "TimeValue", "--time-sync", "time", "--step", "2" };

    // Without `--auto-space-x` the file does not change.
    const no_auto = try fx.exportPng(&timed);
    try std.testing.expectEqual(@as(u8, 0), no_auto.rc);
    try std.testing.expectEqual(t028_no_auto_space_png, std.hash.Wyhash.hash(0, no_auto.file));

    // Step 2 of the times 0, 0.5, 1, .. is time 1: `shrink` draws its step 0
    // (x 0..8) and `a4` its step 1 (x 0..2). `autoSpaceLayersX` centers the first
    // layer (-4..4) and leaves a quarter of the second one's width as the gap
    // (4.5..6.5), so the two do not overlap. Measured at step 2 of each (both
    // 1 wide), `a4` would be at 0.75..2.75, inside `shrink` at -0.5..7.5.
    const want = try fx.exportPng(&(timed ++ [_][]const u8{ "--layer-offset", "0:-4,0,0", "--layer-offset", "1:4.5,0,0" }));
    try t028ExpectSameFile("--auto-space-x, time", want, try fx.exportPng(&(timed ++ [_][]const u8{"--auto-space-x"})));

    // With step sync the same steps are measured as before.
    const stepped = [_][]const u8{ shrink, "--layer", a4, "--step", "2" };
    const want_step = try fx.exportPng(&(stepped ++ [_][]const u8{ "--layer-offset", "0:-0.5,0,0", "--layer-offset", "1:0.75,0,0" }));
    try t028ExpectSameFile("--auto-space-x, step", want_step, try fx.exportPng(&(stepped ++ [_][]const u8{"--auto-space-x"})));
    try std.testing.expect(!std.mem.eql(u8, want.file, want_step.file));
}
