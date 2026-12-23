//! Built-in stdio JSON-RPC 2.0 Model Context Protocol (MCP) server (`zvr mcp`).
//!
//! Exposes 12 tools for autonomous AI dataset loading, multi-step inspection,
//! camera/slice/timestep control, display settings (representation, scalar,
//! theme, background, point size, line width), time variable selection, lazy
//! headless Vulkan PNG / JPG / SVG snapshot rendering with `StudioOverlay` HUD,
//! media export in 11 formats (`specs/003-cross-platform/contracts/cli-and-mcp.md`),
//! multi-layer overlays (`zvr_add_layer` / `zvr_configure_layer`,
//! `specs/004-ux-and-layers/contracts/cli-and-mcp.md`), and multi-simulation
//! comparison (`zvr_configure_comparison`,
//! `specs/005-simulation-comparison/contracts/cli-and-mcp.md`).
//! Zero debug logs ever touch `stdout`.

const std = @import("std");
const builtin = @import("builtin");
const MappedFile = @import("io").mmap_file.MappedFile;
const soa = @import("data").soa_mesh;
const dataset_sequence = @import("mesh").dataset_sequence;
const layer_manager = @import("mesh").layer_manager;
const plane_slice = @import("mesh").plane_slice;
const camera = @import("render").camera;
const vk_context = @import("render").vk_context;
const png_writer = @import("export").png_writer;
const jpeg_writer = @import("export").jpeg_writer;
const svg_writer = @import("export").svg_writer;
const video_exporter = @import("media").video_exporter;
const svg_frames = @import("media").svg_frames;
const staged_output = @import("media").staged_output;
const ffmpeg_locator = @import("export").ffmpeg_locator;
const studio_overlay = @import("ui").studio_overlay;
const design_tokens = @import("base").design_tokens;
const vtk_legacy = @import("parse").vtk_legacy;
const vtu_xml = @import("parse").vtu_xml;
const tool_options = @import("tool_options.zig");
const dataset_summary = @import("dataset_summary.zig");

pub const protocol_version = "2024-11-05";
pub const server_name = "zvr-mcp";
pub const server_version = "0.1.0";

const max_line_bytes: usize = 16 * 1024 * 1024;
const min_dim: u32 = 64;
const max_width: u32 = 7680;
const max_height: u32 = 4320;
const min_fps: u32 = 1;
const max_fps: u32 = 120;
const min_frames: u32 = 1;

const JsonRpcErrorCode = struct {
    const parse_error: i32 = -32700;
    const invalid_request: i32 = -32600;
    const method_not_found: i32 = -32601;
    const invalid_params: i32 = -32602;
    const internal_error: i32 = -32603;
    const server_error: i32 = -32000;
};

/// Right-HUD card fields of a snapshot (see `McpServer.snapshotHudFields`).
const SnapshotHudFields = struct {
    dataset_label: []const u8,
    vertex_count: usize,
    cell_count: usize,
    step_time: f64,
    /// `step_time` is a widened f32 (`TimestepEntry.time_float32`, 013 FR-025).
    step_time_float32: bool = false,
    /// The layer has no time of the chosen axis to show (`LayerStats.step_time_missing`).
    step_time_missing: bool = false,
};

/// Stateful MCP JSON-RPC 2.0 server with lazy headless Vulkan initialization.
pub const McpServer = struct {
    io: std.Io,
    gpa: std.mem.Allocator,
    font_bytes: []const u8,
    prefer_software: bool,

    /// Loaded layers (FR-011). Layer 0 is the dataset of `zvr_load_dataset` and owns
    /// the base sequence (`baseSeq`); `current_step` / `current_mesh` describe layer 0
    /// and GPU slot 0. Layer `i` is drawn from GPU slot `i`.
    layers: layer_manager.LayerManager = .{},
    dataset_path: ?[]u8 = null,
    current_step: u32 = 0,
    current_mesh: ?soa.SoaMesh = null,
    mesh_bbox: soa.BoundingBox = .empty,
    scalar_range: soa.ScalarRange = .{ .min = 0.0, .max = 0.0 },
    gpu_mesh_dirty: bool = false,

    cam: camera.OrbitCamera = .{},
    base_fit_distance: f32 = 3.0,

    slice_enabled: bool = false,
    slice_axis: plane_slice.Axis = .z,
    slice_normalized_pos: f32 = 0.5,

    /// Display settings applied to the renderer before every draw / export.
    display: vk_context.DisplayConfig = .{},
    /// Owned `name` / `point:name` / `cell:name` spec kept across timesteps;
    /// `null` keeps the parser's default `Vertex.scalar`.
    active_scalar_spec: ?[]u8 = null,
    /// Index of `active_scalar_spec` in the current mesh (`null` when absent).
    active_scalar_idx: ?usize = null,
    active_scalar_range: ?soa.ScalarRange = null,

    vk: ?vk_context.VkContext = null,
    overlay: ?studio_overlay.StudioOverlay = null,

    /// Layer whose step failed to load during the current tool call (`FR-015`);
    /// reported by `writeCallFailure` (tool error) or `writeRenderFailure`
    /// (JSON-RPC error) as `failed to load layer <id> (<name>): <error>`.
    layer_load_failure: ?LayerLoadFailure = null,
    /// The time variable as the client named it, given to layers added or shown
    /// later as well (`028` FR-001). Owned; `null` keeps every layer's axis 0.
    time_spec: ?[]u8 = null,
    /// With time sync, the time of the step last moved to: what the nearest step
    /// is looked up by when the layers change (`028` FR-002).
    kept_time: ?f64 = null,
    /// Where video exports look for ffmpeg, fixed when `zvr mcp` starts
    /// (`--ffmpeg` / `ZVR_FFMPEG` / bundled / PATH, `EXP-014`). No tool argument
    /// changes it, so a client cannot start an arbitrary program.
    ffmpeg_candidates: []const ffmpeg_locator.Candidate = &ffmpeg_locator.default_candidates,
    /// `ffmpeg_locator.Resolved.path_missing` of `ffmpeg_candidates` (021 FR-004).
    ffmpeg_path_missing: bool = false,

    /// Initializes an `McpServer` without touching Vulkan or TTF fonts until rendering is requested.
    pub fn init(
        io: std.Io,
        gpa: std.mem.Allocator,
        font_bytes: []const u8,
        prefer_software: bool,
    ) McpServer {
        return .{
            .io = io,
            .gpa = gpa,
            .font_bytes = font_bytes,
            .prefer_software = prefer_software,
        };
    }

    /// Releases all dataset, mesh, overlay, and Vulkan resources.
    pub fn deinit(self: *McpServer) void {
        if (self.overlay) |*ov| {
            ov.deinit();
            self.overlay = null;
        }
        if (self.vk) |*vk| {
            vk.deinit();
            self.vk = null;
        }
        if (self.current_mesh) |*m| {
            m.deinit(self.gpa);
            self.current_mesh = null;
        }
        self.layers.deinit(self.gpa);
        if (self.dataset_path) |p| {
            self.gpa.free(p);
            self.dataset_path = null;
        }
        if (self.active_scalar_spec) |spec| {
            self.gpa.free(spec);
            self.active_scalar_spec = null;
        }
        if (self.time_spec) |spec| {
            self.gpa.free(spec);
            self.time_spec = null;
        }
    }

    /// Base (layer 0) sequence, or `null` before `zvr_load_dataset`.
    pub fn baseSeq(self: *McpServer) ?*dataset_sequence.DatasetSequence {
        if (self.layers.layerCount() == 0) return null;
        return &self.layers.layers.items[0].seq;
    }

    /// Length of the shared timeline (`globalTotalSteps`), or `0` with no dataset.
    fn timelineTotal(self: *const McpServer) u32 {
        if (self.layers.layerCount() == 0) return 0;
        return self.layers.globalTotalSteps();
    }

    const TimelineState = struct { time_sync: layer_manager.TimeSyncMode, global_step: u32, kept_time: ?f64 };

    fn timelineState(self: *const McpServer) TimelineState {
        return .{ .time_sync = self.layers.comparison.time_sync, .global_step = self.layers.global_step, .kept_time = self.kept_time };
    }

    /// Puts `saved` back after a change that failed; `time_spec` and the layers
    /// are as they were then.
    fn restoreTimeline(self: *McpServer, saved: TimelineState) void {
        self.layers.comparison.time_sync = saved.time_sync;
        self.kept_time = saved.kept_time;
        self.applyTimeSpec();
        // Without memory the times are counted without the list.
        self.layers.rebuildTimeTimeline(self.gpa) catch {};
        self.layers.setGlobalStep(saved.global_step);
    }

    /// Scans the layers not scanned yet that have no axis `spec` so far.
    fn scanForTimeSpec(self: *McpServer, spec: []const u8) !void {
        for (self.layers.layers.items) |*layer| {
            if (layer.seq.whole_scanned or layer.seq.findTimeAxis(spec) != null) continue;
            try layer.seq.scanTimeSources(self.io);
        }
    }

    /// Gives every layer the axis `time_spec` names; the step order while no
    /// visible layer has it (`DATA-004`, as the GUI's `applyTimeAxisLocked`).
    fn applyTimeSpec(self: *McpServer) void {
        const spec = self.time_spec orelse {
            for (self.layers.layers.items) |*layer| {
                if (layer.seq.activeTimeAxis() != 0) layer.seq.selectTimeAxis(0) catch {};
                layer.time_axis_missing = false;
            }
            return;
        };
        const shown = for (self.layers.layers.items) |*layer| {
            if (layer.visible and layer.seq.findTimeAxis(spec) != null) break true;
        } else false;
        self.layers.applyTimeAxisByName(if (shown) spec else dataset_sequence.sequence_index_name);
    }

    /// The time timeline holds times, not only the step order of its layers.
    fn timelineHasTimes(self: *const McpServer) bool {
        if (self.layers.comparison.time_sync != .time_value) return false;
        for (self.layers.layers.items) |*layer| {
            if (!layer.visible or layer.time_axis_missing) continue;
            if (layer.seq.timeAxis().kind != .sequence_index) return true;
        }
        return false;
    }

    /// The client moved to `global_step`: its time is the one to keep.
    fn noteMoved(self: *McpServer) void {
        self.kept_time = if (self.timelineHasTimes()) self.layers.timelineTimeAt(self.layers.global_step) else null;
    }

    /// Counts the timeline again after the layers or the axis changed, and goes to
    /// the step nearest to the kept time, or to `step` without one.
    fn settleTimeline(self: *McpServer, step: u32) !void {
        self.applyTimeSpec();
        try self.layers.rebuildTimeTimeline(self.gpa);
        const nearest: ?u32 = if (self.kept_time) |t| (if (self.timelineHasTimes()) self.layers.nearestTimelineStep(t) else null) else null;
        self.layers.setGlobalStep(nearest orelse step);
        // Times shown for the first time: the one gone to is kept from here on.
        if (self.kept_time == null) self.noteMoved();
    }

    const BaseStep = struct { mesh: soa.SoaMesh, step: u32 };

    /// Reads the step layer 0 shows at `global_step`; `null` when `current_mesh`
    /// already is that step. Changes nothing until `takeBaseStep`.
    fn loadBaseStep(self: *McpServer, new_base: bool) !?BaseStep {
        if (self.layers.layerCount() == 0) return null;
        const layer = &self.layers.layers.items[0];
        const local = self.layers.localStep(0, self.layers.global_step);
        if (!new_base and self.current_mesh != null and local == self.current_step) return null;
        const mesh = layer.seq.loadStepMesh(self.io, self.gpa, local) catch |err| {
            self.layer_load_failure = LayerLoadFailure.init(layer.id, layer.name, err);
            return err;
        };
        return .{ .mesh = mesh, .step = local };
    }

    fn takeBaseStep(self: *McpServer, base: ?BaseStep) !void {
        const next = base orelse return;
        self.current_step = next.step;
        try self.replaceCurrentMesh(next.mesh);
    }

    /// Name of the time axis in use: that of the first visible layer that has it.
    fn timeVariableName(self: *McpServer) []const u8 {
        if (self.time_spec != null) {
            for (self.layers.layers.items) |*layer| {
                if (layer.visible and !layer.time_axis_missing) return layer.seq.timeAxis().name;
            }
        }
        return if (self.baseSeq()) |s| s.timeAxis().name else dataset_sequence.sequence_index_name;
    }

    /// `spec` gives every layer the axis it has now.
    fn sameTimeAxes(self: *const McpServer, spec: []const u8) bool {
        for (self.layers.layers.items) |*layer| {
            const old: ?u32 = if (self.time_spec) |cur| layer.seq.findTimeAxis(cur) else 0;
            if (old != layer.seq.findTimeAxis(spec)) return false;
        }
        return true;
    }

    /// Shows or hides layer `index`, keeping the time. Nothing changes when a step
    /// cannot be read.
    fn setLayerVisible(self: *McpServer, index: usize, visible: bool) !void {
        if (self.layers.layers.items[index].visible == visible) return;
        const saved = self.timelineState();
        const base = blk: {
            errdefer {
                self.layers.setVisible(index, !visible) catch {};
                self.restoreTimeline(saved);
            }
            try self.layers.setVisible(index, visible);
            try self.settleTimeline(saved.global_step);
            break :blk try self.loadBaseStep(false);
        };
        try self.takeBaseStep(base);
    }

    /// Processes a single newline-delimited JSON-RPC 2.0 message and writes any response to `out_w`.
    pub fn handleLine(self: *McpServer, line: []const u8, out_w: *std.Io.Writer) !void {
        const trimmed = std.mem.trim(u8, line, " \t\r\n");
        if (trimmed.len == 0) return;

        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        const req_alloc = arena.allocator();

        const root = std.json.parseFromSliceLeaky(std.json.Value, req_alloc, trimmed, .{
            .max_value_len = trimmed.len,
        }) catch {
            try writeJsonRpcError(out_w, .null, JsonRpcErrorCode.parse_error, "Parse error");
            return;
        };

        if (root != .object) {
            try writeJsonRpcError(out_w, .null, JsonRpcErrorCode.invalid_request, "Invalid Request");
            return;
        }

        const obj = root.object;
        const id_opt = obj.get("id");
        const id_val: std.json.Value = if (id_opt) |v|
            (if (isValidJsonRpcId(v)) v else {
                try writeJsonRpcError(out_w, .null, JsonRpcErrorCode.invalid_request, "Invalid Request id");
                return;
            })
        else
            .null;

        const jsonrpc_val = obj.get("jsonrpc") orelse {
            try writeJsonRpcError(out_w, id_val, JsonRpcErrorCode.invalid_request, "Missing jsonrpc version");
            return;
        };
        if (jsonrpc_val != .string or !std.mem.eql(u8, jsonrpc_val.string, "2.0")) {
            try writeJsonRpcError(out_w, id_val, JsonRpcErrorCode.invalid_request, "Invalid jsonrpc version");
            return;
        }

        const method_val = obj.get("method") orelse {
            try writeJsonRpcError(out_w, id_val, JsonRpcErrorCode.invalid_request, "Missing method");
            return;
        };
        if (method_val != .string or method_val.string.len == 0) {
            try writeJsonRpcError(out_w, id_val, JsonRpcErrorCode.invalid_request, "Invalid method");
            return;
        }
        const method = method_val.string;

        if (obj.get("params")) |p| {
            if (p != .object and p != .array and p != .null) {
                try writeJsonRpcError(out_w, id_val, JsonRpcErrorCode.invalid_request, "Invalid params container");
                return;
            }
        }

        // Notifications must not emit a response.
        if (std.mem.eql(u8, method, "notifications/initialized") or
            (std.mem.startsWith(u8, method, "notifications/") and (id_opt == null or id_val == .null)) or
            id_opt == null)
        {
            return;
        }

        if (std.mem.eql(u8, method, "initialize")) {
            try handleInitialize(out_w, id_val);
        } else if (std.mem.eql(u8, method, "ping")) {
            try handlePing(out_w, id_val);
        } else if (std.mem.eql(u8, method, "tools/list")) {
            try handleToolsList(out_w, id_val);
        } else if (std.mem.eql(u8, method, "tools/call")) {
            try self.handleToolsCall(req_alloc, obj.get("params"), out_w, id_val);
        } else {
            try writeJsonRpcError(out_w, id_val, JsonRpcErrorCode.method_not_found, "Method not found");
        }
    }

    fn handleToolsCall(
        self: *McpServer,
        req_alloc: std.mem.Allocator,
        params_opt: ?std.json.Value,
        out_w: *std.Io.Writer,
        id_val: std.json.Value,
    ) !void {
        const params_val = params_opt orelse {
            try writeJsonRpcError(out_w, id_val, JsonRpcErrorCode.invalid_params, "Missing params");
            return;
        };
        if (params_val != .object) {
            try writeJsonRpcError(out_w, id_val, JsonRpcErrorCode.invalid_params, "params must be an object");
            return;
        }
        const params_obj = params_val.object;

        const name_val = params_obj.get("name") orelse {
            try writeJsonRpcError(out_w, id_val, JsonRpcErrorCode.invalid_params, "Missing tool name");
            return;
        };
        if (name_val != .string) {
            try writeJsonRpcError(out_w, id_val, JsonRpcErrorCode.invalid_params, "Tool name must be a string");
            return;
        }
        const tool_name = name_val.string;
        self.layer_load_failure = null;

        const empty_map: std.json.ObjectMap = .empty;
        const args_obj: std.json.ObjectMap = if (params_obj.get("arguments")) |args_val| switch (args_val) {
            .object => |m| m,
            .null => empty_map,
            else => {
                try writeJsonRpcError(out_w, id_val, JsonRpcErrorCode.invalid_params, "arguments must be an object");
                return;
            },
        } else empty_map;

        if (std.mem.eql(u8, tool_name, "zvr_load_dataset")) {
            self.callLoadDataset(req_alloc, args_obj, out_w, id_val) catch |err| {
                try writeToolError(out_w, id_val, "zvr_load_dataset failed: {s}", .{@errorName(err)});
            };
        } else if (std.mem.eql(u8, tool_name, "zvr_inspect_dataset")) {
            self.callInspectDataset(req_alloc, args_obj, out_w, id_val) catch |err| {
                try writeToolError(out_w, id_val, "zvr_inspect_dataset failed: {s}", .{@errorName(err)});
            };
        } else if (std.mem.eql(u8, tool_name, "zvr_set_camera")) {
            self.callSetCamera(req_alloc, args_obj, out_w, id_val) catch |err| {
                try writeToolError(out_w, id_val, "zvr_set_camera failed: {s}", .{@errorName(err)});
            };
        } else if (std.mem.eql(u8, tool_name, "zvr_set_slice")) {
            self.callSetSlice(req_alloc, args_obj, out_w, id_val) catch |err| {
                try writeToolError(out_w, id_val, "zvr_set_slice failed: {s}", .{@errorName(err)});
            };
        } else if (std.mem.eql(u8, tool_name, "zvr_set_timestep")) {
            self.callSetTimestep(req_alloc, args_obj, out_w, id_val) catch |err| {
                try writeToolError(out_w, id_val, "zvr_set_timestep failed: {s}", .{@errorName(err)});
            };
        } else if (std.mem.eql(u8, tool_name, "zvr_set_display")) {
            self.callSetDisplay(req_alloc, args_obj, out_w, id_val) catch |err| {
                try writeToolError(out_w, id_val, "zvr_set_display failed: {s}", .{@errorName(err)});
            };
        } else if (std.mem.eql(u8, tool_name, "zvr_set_time_variable")) {
            self.callSetTimeVariable(req_alloc, args_obj, out_w, id_val) catch |err| {
                try self.writeCallFailure(out_w, id_val, "zvr_set_time_variable", err);
            };
        } else if (std.mem.eql(u8, tool_name, "zvr_render_snapshot")) {
            self.callRenderSnapshot(req_alloc, args_obj, out_w, id_val) catch |err| {
                try self.writeRenderFailure(out_w, id_val, "zvr_render_snapshot", err);
            };
        } else if (std.mem.eql(u8, tool_name, "zvr_export_media")) {
            self.callExportMedia(req_alloc, args_obj, out_w, id_val) catch |err| {
                try self.writeRenderFailure(out_w, id_val, "zvr_export_media", err);
            };
        } else if (std.mem.eql(u8, tool_name, "zvr_add_layer")) {
            self.callAddLayer(req_alloc, args_obj, out_w, id_val) catch |err| {
                try self.writeCallFailure(out_w, id_val, "zvr_add_layer", err);
            };
        } else if (std.mem.eql(u8, tool_name, "zvr_configure_layer")) {
            self.callConfigureLayer(req_alloc, args_obj, out_w, id_val) catch |err| {
                try self.writeCallFailure(out_w, id_val, "zvr_configure_layer", err);
            };
        } else if (std.mem.eql(u8, tool_name, "zvr_configure_comparison")) {
            self.callConfigureComparison(req_alloc, args_obj, out_w, id_val) catch |err| {
                try self.writeCallFailure(out_w, id_val, "zvr_configure_comparison", err);
            };
        } else {
            try writeJsonRpcError(out_w, id_val, JsonRpcErrorCode.invalid_params, "Unknown tool");
        }
    }

    fn callLoadDataset(
        self: *McpServer,
        req_alloc: std.mem.Allocator,
        args: std.json.ObjectMap,
        out_w: *std.Io.Writer,
        id_val: std.json.Value,
    ) !void {
        const path_list = switch (pathListArg(req_alloc, args)) {
            .ok => |list| list,
            .missing => return writeToolError(out_w, id_val, "zvr_load_dataset requires non-empty string 'path' or non-empty string array 'paths'", .{}),
            .invalid => |msg| return writeToolError(out_w, id_val, "{s}", .{msg}),
        };
        const time_var = getOptionalString(args, "time_variable") catch {
            return writeToolError(out_w, id_val, "Invalid 'time_variable' string", .{});
        };

        // The new dataset replaces every layer and becomes layer 0. One path goes
        // through `DatasetSequence.open`; `paths` with 2+ entries through `openPaths`.
        var new_layers: layer_manager.LayerManager = .{};
        var committed = false;
        defer if (!committed) new_layers.deinit(self.gpa);
        _ = try new_layers.addFromPaths(self.io, self.gpa, path_list, null);
        const new_seq = &new_layers.layers.items[0].seq;

        // Detect `FieldData` TimeValue and CSV time columns (parses every step once).
        try new_seq.scanTimeSources(self.io);
        if (time_var) |tv| {
            const axis_id = new_seq.findTimeAxis(tv) orelse {
                return writeToolError(out_w, id_val, "Unknown time variable '{s}'", .{tv});
            };
            try new_seq.selectTimeAxis(axis_id);
        }
        // The comparison settings (`zvr_configure_comparison`) carry over to the new dataset.
        new_layers.comparison = self.layers.comparison;
        try new_layers.rebuildTimeTimeline(self.gpa);
        const first_step = new_layers.localStep(0, 0);

        var new_mesh = try new_seq.loadStepMesh(self.io, self.gpa, first_step);
        defer if (!committed) new_mesh.deinit(self.gpa);
        const new_spec: ?[]u8 = if (time_var) |tv| try self.gpa.dupe(u8, tv) else null;
        defer if (!committed) if (new_spec) |spec| self.gpa.free(spec);

        const new_path = try self.gpa.dupe(u8, path_list[0]);
        defer if (!committed) self.gpa.free(new_path);

        if (self.current_mesh) |*old_m| old_m.deinit(self.gpa);
        self.current_mesh = null;
        self.layers.deinit(self.gpa);
        if (self.dataset_path) |old_p| self.gpa.free(old_p);

        // GPU slots of removed layers are trimmed by `syncLayerSlots` before the next draw.
        self.layers = new_layers;
        self.dataset_path = new_path;
        self.current_step = first_step;
        if (self.time_spec) |spec| self.gpa.free(spec);
        self.time_spec = new_spec;
        self.noteMoved();
        committed = true;
        // A new dataset starts with the parser's default coloring.
        if (self.active_scalar_spec) |spec| self.gpa.free(spec);
        self.active_scalar_spec = null;
        try self.replaceCurrentMesh(new_mesh);

        self.cam = camera.OrbitCamera.fitToBounds(self.mesh_bbox, .isometric);
        self.base_fit_distance = self.cam.distance;

        const safe_bbox = sanitizeBoundingBox(self.mesh_bbox);
        const srange = self.scalar_range;
        const mesh = &self.current_mesh.?;
        const topo = try computeTopologySummary(self.gpa, mesh);

        var payload: std.Io.Writer.Allocating = .init(req_alloc);
        var jw: std.json.Stringify = .{ .writer = &payload.writer };
        try jw.beginObject();
        try jw.objectField("source_kind");
        try jw.write(@tagName(self.baseSeq().?.kind));
        try jw.objectField("total_steps");
        try jw.write(self.baseSeq().?.stepCount());
        try jw.objectField("current_step");
        try jw.write(self.current_step);
        try jw.objectField("points");
        try jw.write(mesh.vertexCount());
        try jw.objectField("cells");
        try jw.write(mesh.cellCount());
        try jw.objectField("bbox");
        try jw.beginObject();
        try jw.objectField("min");
        try jw.write(safe_bbox.min);
        try jw.objectField("max");
        try jw.write(safe_bbox.max);
        try jw.endObject();
        try jw.objectField("scalar_range");
        try jw.beginObject();
        try jw.objectField("min");
        try jw.write(finiteF32(srange.min));
        try jw.objectField("max");
        try jw.write(finiteF32(srange.max));
        try jw.endObject();
        try jw.objectField("dataset_format");
        try jw.write(stepDatasetFormat(self.io, self.gpa, self.baseSeq().?, self.current_step));
        try jw.objectField("scalar_fields");
        try writeScalarFieldsJson(&jw, mesh);
        try jw.objectField("active_scalar");
        try self.writeActiveScalarId(&jw);
        try jw.objectField("time_variable");
        try writeTimeVariableJson(&jw, self.baseSeq().?);
        try jw.objectField("topology_summary");
        try writeTopologyJson(&jw, topo);
        try jw.objectField("recommended_repr");
        try jw.write(recommendedRepresentation(topo));
        try jw.endObject();

        try writeToolTextResult(out_w, id_val, payload.written());
    }

    fn callInspectDataset(
        self: *McpServer,
        req_alloc: std.mem.Allocator,
        args: std.json.ObjectMap,
        out_w: *std.Io.Writer,
        id_val: std.json.Value,
    ) !void {
        const seq = (self.baseSeq() orelse {
            return writeToolError(out_w, id_val, "No dataset loaded; call zvr_load_dataset first", .{});
        });

        const all_steps = (getOptionalBool(args, "all_steps") catch {
            return writeToolError(out_w, id_val, "Invalid 'all_steps' boolean", .{});
        }) orelse false;

        const req_step = (getOptionalU32(args, "step") catch {
            return writeToolError(out_w, id_val, "Invalid 'step' integer", .{});
        }) orelse self.current_step;

        const total = seq.stepCount();
        if (!all_steps and req_step >= total) {
            return writeToolError(out_w, id_val, "Step {d} out of bounds (total_steps={d})", .{ req_step, total });
        }

        const start_step: u32 = if (all_steps) 0 else req_step;
        const end_step: u32 = if (all_steps) total else req_step + 1;

        var payload: std.Io.Writer.Allocating = .init(req_alloc);
        var jw: std.json.Stringify = .{ .writer = &payload.writer };
        try jw.beginObject();
        try jw.objectField("source_kind");
        try jw.write(@tagName(seq.kind));
        try jw.objectField("total_steps");
        try jw.write(total);
        try jw.objectField("current_step");
        try jw.write(self.current_step);
        try jw.objectField("time_variable");
        try writeTimeVariableJson(&jw, seq);
        try jw.objectField("active_scalar");
        try self.writeActiveScalarId(&jw);
        try jw.objectField("steps");
        try jw.beginArray();

        var idx: u32 = start_step;
        while (idx < end_step) : (idx += 1) {
            const meta = try seq.stepMeta(idx);
            var owned_mesh: ?soa.SoaMesh = null;
            defer if (owned_mesh) |*m| m.deinit(self.gpa);

            const mesh_ptr: *const soa.SoaMesh = if (idx == self.current_step and self.current_mesh != null)
                &self.current_mesh.?
            else blk: {
                owned_mesh = try seq.loadStepMesh(self.io, self.gpa, idx);
                // Report other steps with the same coloring scalar as the current one.
                if (self.active_scalar_spec) |spec| {
                    if (dataset_sequence.findScalarField(&owned_mesh.?, spec)) |field_idx| {
                        _ = try dataset_sequence.applyActiveScalar(self.gpa, &owned_mesh.?, field_idx);
                    }
                }
                break :blk &owned_mesh.?;
            };

            const srange = mesh_ptr.computeScalarRange();
            const centroid = computeCentroid(mesh_ptr);
            const bbox = sanitizeBoundingBox(mesh_ptr.computeBoundingBox());
            const topo = try computeTopologySummary(self.gpa, mesh_ptr);

            try jw.beginObject();
            try jw.objectField("step");
            try jw.write(idx);
            try jw.objectField("time_value");
            try writeJsonTime(&jw, meta.time_value, meta.time_float32);
            try jw.objectField("label");
            try jw.write(meta.label);
            try jw.objectField("points");
            try jw.write(mesh_ptr.vertexCount());
            try jw.objectField("cells");
            try jw.write(mesh_ptr.cellCount());
            try jw.objectField("scalar_range");
            try jw.beginObject();
            try jw.objectField("min");
            try jw.write(finiteF32(srange.min));
            try jw.objectField("max");
            try jw.write(finiteF32(srange.max));
            try jw.endObject();
            try jw.objectField("centroid");
            try jw.write(centroid);
            try jw.objectField("bbox");
            try jw.beginObject();
            try jw.objectField("min");
            try jw.write(bbox.min);
            try jw.objectField("max");
            try jw.write(bbox.max);
            try jw.endObject();
            try jw.objectField("dataset_format");
            try jw.write(stepDatasetFormat(self.io, self.gpa, seq, idx));
            try jw.objectField("scalar_fields");
            try writeScalarFieldsJson(&jw, mesh_ptr);
            try jw.objectField("topology_summary");
            try writeTopologyJson(&jw, topo);
            try jw.endObject();
        }

        try jw.endArray();
        try jw.endObject();

        try writeToolTextResult(out_w, id_val, payload.written());
    }

    fn callSetCamera(
        self: *McpServer,
        req_alloc: std.mem.Allocator,
        args: std.json.ObjectMap,
        out_w: *std.Io.Writer,
        id_val: std.json.Value,
    ) !void {
        const fit_bbox = self.effectiveBounds();

        if (getOptionalString(args, "preset") catch {
            return writeToolError(out_w, id_val, "Invalid 'preset' string", .{});
        }) |preset_str| {
            if (std.mem.eql(u8, preset_str, "fit")) {
                const fitted = camera.OrbitCamera.fitToBounds(fit_bbox, .isometric);
                self.cam.target = fitted.target;
                self.cam.distance = fitted.distance;
                self.cam.min_dist = fitted.min_dist;
                self.cam.max_dist = fitted.max_dist;
                self.base_fit_distance = fitted.distance;
            } else if (parseCameraPreset(preset_str)) |preset| {
                self.cam.applyPreset(fit_bbox, preset);
                self.base_fit_distance = self.cam.distance;
            } else {
                return writeToolError(out_w, id_val, "Unknown camera preset '{s}'", .{preset_str});
            }
        }

        if (getOptionalF32(args, "yaw_deg") catch {
            return writeToolError(out_w, id_val, "Invalid 'yaw_deg' number", .{});
        }) |yaw_deg| {
            self.cam.yaw_rad = std.math.degreesToRadians(yaw_deg);
        }

        if (getOptionalF32(args, "pitch_deg") catch {
            return writeToolError(out_w, id_val, "Invalid 'pitch_deg' number", .{});
        }) |pitch_deg| {
            self.cam.pitch_rad = std.math.degreesToRadians(pitch_deg);
        }

        if (getOptionalVec3(args, "target") catch {
            return writeToolError(out_w, id_val, "Invalid 'target' [x,y,z] array", .{});
        }) |target| {
            self.cam.target = target;
        }

        if (getOptionalF32(args, "zoom") catch {
            return writeToolError(out_w, id_val, "Invalid 'zoom' number", .{});
        }) |zoom| {
            if (zoom <= 0.0) {
                return writeToolError(out_w, id_val, "'zoom' must be > 0", .{});
            }
            const base_dist = if (std.math.isFinite(self.base_fit_distance) and self.base_fit_distance > 0.0)
                self.base_fit_distance
            else
                3.0;
            self.cam.distance = base_dist / zoom;
        }

        self.cam.clampState();

        var payload: std.Io.Writer.Allocating = .init(req_alloc);
        var jw: std.json.Stringify = .{ .writer = &payload.writer };
        try self.writeCameraJson(&jw);

        try writeToolTextResult(out_w, id_val, payload.written());
    }

    fn callSetSlice(
        self: *McpServer,
        req_alloc: std.mem.Allocator,
        args: std.json.ObjectMap,
        out_w: *std.Io.Writer,
        id_val: std.json.Value,
    ) !void {
        const enabled = getRequiredBool(args, "enabled") catch {
            return writeToolError(out_w, id_val, "zvr_set_slice requires boolean 'enabled'", .{});
        };

        if (getOptionalString(args, "axis") catch {
            return writeToolError(out_w, id_val, "Invalid 'axis' string", .{});
        }) |axis_str| {
            self.slice_axis = parseAxis(axis_str) orelse {
                return writeToolError(out_w, id_val, "Invalid slice axis '{s}' (expected x|y|z)", .{axis_str});
            };
        }

        if (getOptionalF32(args, "normalized_pos") catch {
            return writeToolError(out_w, id_val, "Invalid 'normalized_pos' number", .{});
        }) |npos| {
            self.slice_normalized_pos = std.math.clamp(npos, 0.0, 1.0);
        }

        self.slice_enabled = enabled;

        const world_pos = sliceWorldPosition(self.mesh_bbox, self.slice_axis, self.slice_normalized_pos);
        var slice_vertices: usize = 0;
        var slice_segments: usize = 0;

        if (self.slice_enabled) {
            if (self.current_mesh) |*mesh| {
                const plane = plane_slice.Plane.fromAxisPos(self.slice_axis, world_pos);
                var sliced = try plane_slice.sliceMesh(self.gpa, mesh, plane, .{});
                defer sliced.deinit(self.gpa);
                slice_vertices = sliced.stats.intersection_points;
                slice_segments = sliced.stats.intersection_segments;
            }
        }

        var payload: std.Io.Writer.Allocating = .init(req_alloc);
        var jw: std.json.Stringify = .{ .writer = &payload.writer };
        try jw.beginObject();
        try jw.objectField("enabled");
        try jw.write(self.slice_enabled);
        try jw.objectField("axis");
        try jw.write(@tagName(self.slice_axis));
        try jw.objectField("normalized_pos");
        try jw.write(finiteF32(self.slice_normalized_pos));
        try jw.objectField("plane_pos");
        try jw.write(finiteF32(world_pos));
        try jw.objectField("slice_vertices");
        try jw.write(slice_vertices);
        try jw.objectField("slice_segments");
        try jw.write(slice_segments);
        try jw.endObject();

        try writeToolTextResult(out_w, id_val, payload.written());
    }

    fn callSetTimestep(
        self: *McpServer,
        req_alloc: std.mem.Allocator,
        args: std.json.ObjectMap,
        out_w: *std.Io.Writer,
        id_val: std.json.Value,
    ) !void {
        const seq = (self.baseSeq() orelse {
            return writeToolError(out_w, id_val, "No dataset loaded; call zvr_load_dataset first", .{});
        });

        const step = (getOptionalU32(args, "step") catch {
            return writeToolError(out_w, id_val, "Invalid 'step' integer", .{});
        }) orelse {
            return writeToolError(out_w, id_val, "zvr_set_timestep requires integer 'step'", .{});
        };

        // `step` is on the shared timeline: `max(1, max_i stepCount_i)` steps, the
        // same as the base step count with a single layer. Layer 0 shows its clamped
        // local step; other layers follow on the next draw (`syncLayerSlots`).
        const total = self.layers.globalTotalSteps();
        if (step >= total) {
            return writeToolError(out_w, id_val, "Step {d} out of bounds (total_steps={d})", .{ step, total });
        }

        const local = self.layers.localStep(0, step);
        const next_mesh = try seq.loadStepMesh(self.io, self.gpa, local);
        self.layers.setGlobalStep(step);
        self.noteMoved();
        self.current_step = local;
        try self.replaceCurrentMesh(next_mesh);

        const meta = try seq.stepMeta(local);
        const shared_time = self.layers.timelineTimeAt(step);

        var payload: std.Io.Writer.Allocating = .init(req_alloc);
        var jw: std.json.Stringify = .{ .writer = &payload.writer };
        try jw.beginObject();
        try jw.objectField("step");
        try jw.write(step);
        try jw.objectField("total_steps");
        try jw.write(total);
        try jw.objectField("time_value");
        try writeJsonTime(&jw, shared_time orelse meta.time_value, shared_time == null and meta.time_float32);
        try jw.objectField("label");
        try jw.write(meta.label);
        try jw.objectField("points");
        try jw.write(self.current_mesh.?.vertexCount());
        try jw.objectField("cells");
        try jw.write(self.current_mesh.?.cellCount());
        try jw.objectField("scalar_range");
        try jw.beginObject();
        try jw.objectField("min");
        try jw.write(finiteF32(self.scalar_range.min));
        try jw.objectField("max");
        try jw.write(finiteF32(self.scalar_range.max));
        try jw.endObject();
        try jw.objectField("active_scalar");
        try self.writeActiveScalarId(&jw);
        try jw.objectField("time_variable");
        try jw.write(self.timeVariableName());
        try jw.endObject();

        try writeToolTextResult(out_w, id_val, payload.written());
    }

    fn callSetDisplay(
        self: *McpServer,
        req_alloc: std.mem.Allocator,
        args: std.json.ObjectMap,
        out_w: *std.Io.Writer,
        id_val: std.json.Value,
    ) !void {
        // Validate every argument before changing any state.
        var next = self.display;

        if (getOptionalString(args, "representation") catch {
            return writeToolError(out_w, id_val, "Invalid 'representation' string", .{});
        }) |text| {
            next.representation = parseRepresentation(text) orelse {
                return writeToolError(out_w, id_val, "Invalid representation '{s}' (expected auto|surface|wireframe|points)", .{text});
            };
        }

        // Theme first so a `"theme"` background follows the new theme.
        if (getOptionalString(args, "theme") catch {
            return writeToolError(out_w, id_val, "Invalid 'theme' string", .{});
        }) |text| {
            next.setTheme(parseTheme(text) orelse {
                return writeToolError(out_w, id_val, "Invalid theme '{s}' (expected dark|light)", .{text});
            });
        }

        if (getOptionalString(args, "background") catch {
            return writeToolError(out_w, id_val, "Invalid 'background' string", .{});
        }) |text| {
            const spec = parseBackground(text) orelse {
                return writeToolError(out_w, id_val, "Invalid background '{s}' (expected theme|dark|light|black|white|#RRGGBB)", .{text});
            };
            applyBackground(&next, spec);
        }

        if (getOptionalF32(args, "point_size") catch {
            return writeToolError(out_w, id_val, "Invalid 'point_size' number", .{});
        }) |px| {
            if (!isPointSizeInRange(px)) {
                return writeToolError(out_w, id_val, "'point_size' must be in [1, 32]", .{});
            }
            next.setPointSize(px);
        }

        if (getOptionalF32(args, "line_width") catch {
            return writeToolError(out_w, id_val, "Invalid 'line_width' number", .{});
        }) |px| {
            if (!isLineWidthInRange(px)) {
                return writeToolError(out_w, id_val, "'line_width' must be in [1, 8]", .{});
            }
            next.setLineWidth(px);
        }

        // Guides (`contracts/cli-and-mcp.md` 2.1, FR-014); omitted keeps the value.
        if (getOptionalBool(args, "grid_floor") catch {
            return writeToolError(out_w, id_val, "Invalid 'grid_floor' boolean", .{});
        }) |on| next.show_grid_floor = on;
        if (getOptionalBool(args, "bounding_box") catch {
            return writeToolError(out_w, id_val, "Invalid 'bounding_box' boolean", .{});
        }) |on| next.show_bounds_box = on;

        const scalar_arg = getOptionalString(args, "scalar") catch {
            return writeToolError(out_w, id_val, "Invalid 'scalar' string", .{});
        };
        // `""` / `"none"` returns to the parser's default coloring.
        const clear_scalar = if (scalar_arg) |text| text.len == 0 or std.ascii.eqlIgnoreCase(text, "none") else false;
        if (scalar_arg) |text| {
            if (!clear_scalar) {
                const mesh = &(self.current_mesh orelse {
                    return writeToolError(out_w, id_val, "No dataset loaded; call zvr_load_dataset first", .{});
                });
                if (dataset_sequence.findScalarField(mesh, text) == null) {
                    return writeToolError(out_w, id_val, "Unknown scalar field '{s}'", .{text});
                }
            }
        }

        self.display = next;
        if (scalar_arg) |text| {
            if (clear_scalar) {
                if (self.active_scalar_spec) |old| self.gpa.free(old);
                self.active_scalar_spec = null;
                // `applyActiveScalar` overwrote `Vertex.scalar`; re-parse to restore it.
                try self.reloadCurrentStepMesh();
            } else {
                const owned = try self.gpa.dupe(u8, text);
                if (self.active_scalar_spec) |old| self.gpa.free(old);
                self.active_scalar_spec = owned;
                try self.refreshActiveScalar();
            }
        }
        self.pushDisplayConfig();

        var payload: std.Io.Writer.Allocating = .init(req_alloc);
        var jw: std.json.Stringify = .{ .writer = &payload.writer };
        try self.writeDisplayJson(&jw);
        try writeToolTextResult(out_w, id_val, payload.written());
    }

    fn callSetTimeVariable(
        self: *McpServer,
        req_alloc: std.mem.Allocator,
        args: std.json.ObjectMap,
        out_w: *std.Io.Writer,
        id_val: std.json.Value,
    ) !void {
        const spec = getRequiredString(args, "time_variable") catch {
            return writeToolError(out_w, id_val, "zvr_set_time_variable requires non-empty string 'time_variable'", .{});
        };
        if (self.layers.layerCount() == 0) {
            return writeToolError(out_w, id_val, "No dataset loaded; call zvr_load_dataset first", .{});
        }

        // Apply by name across every layer (`018` FR-002): succeed if >= 1 layer matches.
        try self.scanForTimeSpec(spec);
        const match_idx = for (self.layers.layers.items, 0..) |*layer, i| {
            if (layer.seq.findTimeAxis(spec) != null) break i;
        } else return writeToolError(out_w, id_val, "Unknown time variable '{s}'", .{spec});

        const saved = self.timelineState();
        const old_spec = self.time_spec;
        const same = self.sameTimeAxes(spec);
        const base = blk: {
            const new_spec = try self.gpa.dupe(u8, spec);
            errdefer {
                self.time_spec = old_spec;
                self.gpa.free(new_spec);
                self.restoreTimeline(saved);
            }
            self.time_spec = new_spec;
            // Times of another axis do not compare: the step number stays.
            if (!same) self.kept_time = null;
            try self.settleTimeline(saved.global_step);
            break :blk try self.loadBaseStep(false);
        };
        if (old_spec) |text| self.gpa.free(text);
        try self.takeBaseStep(base);

        const match_seq = &self.layers.layers.items[match_idx].seq;
        var range_start: f64 = std.math.inf(f64);
        var range_end: f64 = -std.math.inf(f64);
        var range_start_f32 = false;
        var range_end_f32 = false;
        var has_range = false;
        for (self.layers.layers.items) |*layer| {
            if (layer.time_axis_missing) continue;
            const r = layer.seq.timeRange();
            if (!has_range) {
                range_start = r.start;
                range_end = r.end;
                range_start_f32 = if (layer.seq.entries.len > 0) layer.seq.entries[0].time_float32 else false;
                range_end_f32 = if (layer.seq.entries.len > 0) layer.seq.entries[layer.seq.entries.len - 1].time_float32 else false;
                has_range = true;
            } else {
                if (r.start < range_start) {
                    range_start = r.start;
                    range_start_f32 = if (layer.seq.entries.len > 0) layer.seq.entries[0].time_float32 else false;
                }
                if (r.end > range_end) {
                    range_end = r.end;
                    range_end_f32 = if (layer.seq.entries.len > 0) layer.seq.entries[layer.seq.entries.len - 1].time_float32 else false;
                }
            }
        }
        if (!has_range) {
            const r = match_seq.timeRange();
            range_start = r.start;
            range_end = r.end;
        }

        const total = self.layers.globalTotalSteps();
        const cur_step = @min(self.layers.global_step, total - 1);
        const meta_step = self.layers.localStep(match_idx, cur_step);
        const meta = try match_seq.stepMeta(meta_step);
        const disp_time = self.layers.timelineTimeAt(cur_step) orelse meta.time_value;
        const disp_f32 = if (self.layers.timelineTimeAt(cur_step) != null) false else meta.time_float32;

        var payload: std.Io.Writer.Allocating = .init(req_alloc);
        var jw: std.json.Stringify = .{ .writer = &payload.writer };
        try jw.beginObject();
        try jw.objectField("active_time_variable");
        try jw.write(match_seq.timeAxis().name);
        try jw.objectField("kind");
        try jw.write(match_seq.timeAxis().kind.label());
        try jw.objectField("total_steps");
        try jw.write(total);
        try jw.objectField("time_range");
        try jw.beginObject();
        try jw.objectField("start");
        try writeJsonTime(&jw, range_start, range_start_f32);
        try jw.objectField("end");
        try writeJsonTime(&jw, range_end, range_end_f32);
        try jw.endObject();
        try jw.objectField("current_step");
        try jw.write(cur_step);
        try jw.objectField("time_value");
        try writeJsonTime(&jw, disp_time, disp_f32);
        try jw.objectField("time_variable");
        try writeTimeVariableJson(&jw, match_seq);
        try jw.endObject();

        try writeToolTextResult(out_w, id_val, payload.written());
    }

    fn callRenderSnapshot(
        self: *McpServer,
        req_alloc: std.mem.Allocator,
        args: std.json.ObjectMap,
        out_w: *std.Io.Writer,
        id_val: std.json.Value,
    ) !void {
        const width = (getOptionalU32(args, "width") catch {
            return writeToolError(out_w, id_val, "Invalid 'width' integer", .{});
        }) orelse 1280;
        const height = (getOptionalU32(args, "height") catch {
            return writeToolError(out_w, id_val, "Invalid 'height' integer", .{});
        }) orelse 720;

        if (width < min_dim or width > max_width or height < min_dim or height > max_height) {
            return writeToolError(
                out_w,
                id_val,
                "Snapshot dimensions {d}x{d} out of range ([{d}..{d}] x [{d}..{d}])",
                .{ width, height, min_dim, max_width, min_dim, max_height },
            );
        }

        const save_path = getOptionalString(args, "save_path") catch {
            return writeToolError(out_w, id_val, "Invalid 'save_path' string", .{});
        };
        const show_hud = (getOptionalBool(args, "show_hud") catch {
            return writeToolError(out_w, id_val, "Invalid 'show_hud' boolean", .{});
        }) orelse true;
        const hud = switch (hudOptionsArg(args)) {
            .ok => |h| h,
            .invalid => |msg| return writeToolError(out_w, id_val, "{s}", .{msg}),
        };

        const format: SnapshotFormat = if (getOptionalString(args, "format") catch {
            return writeToolError(out_w, id_val, "Invalid 'format' string", .{});
        }) |text| parseSnapshotFormat(text) orelse {
            return writeToolError(out_w, id_val, "Invalid snapshot format '{s}' (expected png|jpg|svg)", .{text});
        } else .png;

        const png_level: png_writer.PngCompressionLevel = if (getOptionalString(args, "png_compression") catch {
            return writeToolError(out_w, id_val, "Invalid 'png_compression' string", .{});
        }) |text| png_writer.PngCompressionLevel.parse(text) orelse {
            return writeToolError(out_w, id_val, "Invalid png_compression '{s}' (expected store|fast|default|best)", .{text});
        } else .default;

        const jpg_quality: u8 = if (getOptionalU32(args, "jpg_quality") catch {
            return writeToolError(out_w, id_val, "Invalid 'jpg_quality' integer", .{});
        }) |q| (if (q >= 1 and q <= 100) @intCast(q) else {
            return writeToolError(out_w, id_val, "'jpg_quality' must be in [1, 100]", .{});
        }) else jpeg_writer.default_quality;

        try self.ensureRenderer(width, height);
        const vk = &self.vk.?;
        const ov = &self.overlay.?;

        try vk.ensureOffscreenExtent(width, height);
        self.pushDisplayConfig();
        const slice_ref_bbox = try self.syncLayerSlots();
        try self.syncGpuMeshIfDirty();

        const split_view = self.layers.comparison.layout == .side_by_side and self.layers.visibleLayerCount() >= 2;
        // SVG draws its HUD as vector text, so the raster (used for hybrid SVG) has none.
        // Side-by-Side pane labels are drawn even without the HUD.
        if ((hud.colorbar or hud.gizmo or hud.info or split_view) and format != .svg) {
            var row_views: [32]studio_overlay.LayerRowView = undefined;
            const ui_state = self.snapshotUiState(width, height, vk, &row_views);
            const ui_verts = try ov.buildExportHudVertices(ui_state, hud);
            try vk.uploadUiOverlay(ov.atlasPtr(), ui_verts);
        } else {
            try vk.uploadUiOverlay(ov.atlasPtr(), &.{});
        }

        // World-space plane across the union of the visible layers' offset-shifted
        // boxes (`planSlotSync`); the renderer shifts it into each slot's local space.
        const world_pos = sliceWorldPosition(slice_ref_bbox, self.slice_axis, self.slice_normalized_pos);
        const plane = plane_slice.Plane.fromAxisPos(self.slice_axis, world_pos);

        const rgba = try vk.renderOffscreenFrame(self.gpa, .{
            .slice_plane = .{ plane.a, plane.b, plane.c, plane.d },
            .slice_enabled = self.slice_enabled,
            // `zoom` is already in `cam`; the aspect factor is applied once here (FR-032).
            .orbit_camera = self.drawCamera(width, height),
            .layout = self.layers.comparison.layout,
        });
        defer self.gpa.free(rgba);

        const image_bytes: []u8 = switch (format) {
            .png => try png_writer.encodePngAllocLevel(self.gpa, rgba, width, height, png_level),
            .jpg => try jpeg_writer.encodeJpegAlloc(self.gpa, rgba, width, height, jpg_quality),
            .svg => try self.encodeSnapshotSvg(req_alloc, rgba, width, height, hud),
        };
        defer self.gpa.free(image_bytes);

        var saved_full_path: ?[]u8 = null;
        if (save_path) |sp| {
            var write_failure: video_exporter.WriteFailure = .{};
            writeSnapshotFile(self.io, self.gpa, sp, image_bytes, &write_failure) catch |err| {
                return writeWriteFailure(out_w, id_val, "zvr_render_snapshot", err, &write_failure);
            };
            saved_full_path = try video_exporter.absolutePathAlloc(self.io, req_alloc, sp);
        }

        const b64_len = std.base64.standard.Encoder.calcSize(image_bytes.len);
        const b64_buf = try req_alloc.alloc(u8, b64_len);
        const b64_image = std.base64.standard.Encoder.encode(b64_buf, image_bytes);

        var summary: std.Io.Writer.Allocating = .init(req_alloc);
        var sjw: std.json.Stringify = .{ .writer = &summary.writer };
        try sjw.beginObject();
        try sjw.objectField("width");
        try sjw.write(width);
        try sjw.objectField("height");
        try sjw.write(height);
        try sjw.objectField("show_hud");
        try sjw.write(show_hud);
        try sjw.objectField("show_colorbar");
        try sjw.write(hud.colorbar);
        try sjw.objectField("show_gizmo");
        try sjw.write(hud.gizmo);
        try sjw.objectField("show_info");
        try sjw.write(hud.info);
        // The shared timeline, the same as `zvr_set_timestep` (`FR-014`).
        try sjw.objectField("current_step");
        try sjw.write(self.layers.global_step);
        try sjw.objectField("total_steps");
        try sjw.write(self.timelineTotal());
        try sjw.objectField("layout");
        try sjw.write(comparisonLayoutLabel(self.layers.comparison.layout));
        try sjw.objectField("color_scale");
        try sjw.write(colorScaleLabel(self.layers.comparison.color_scale));
        try sjw.objectField("layer_stats");
        try self.writeLayerStatsArray(&sjw);
        try sjw.objectField("camera");
        try self.writeCameraJson(&sjw);
        try sjw.objectField("slice");
        try sjw.beginObject();
        try sjw.objectField("enabled");
        try sjw.write(self.slice_enabled);
        try sjw.objectField("axis");
        try sjw.write(@tagName(self.slice_axis));
        try sjw.objectField("normalized_pos");
        try sjw.write(finiteF32(self.slice_normalized_pos));
        try sjw.endObject();
        try sjw.objectField("scalar_range");
        try sjw.beginObject();
        try sjw.objectField("min");
        try sjw.write(finiteF32(self.scalar_range.min));
        try sjw.objectField("max");
        try sjw.write(finiteF32(self.scalar_range.max));
        try sjw.endObject();
        if (format == .png) {
            try sjw.objectField("png_bytes");
            try sjw.write(image_bytes.len);
        }
        try sjw.objectField("validation_errors");
        try sjw.write(vk.validationErrorCount());
        if (save_path) |sp| {
            try sjw.objectField("save_path");
            try sjw.write(sp);
        }
        try sjw.objectField("format");
        try sjw.write(@tagName(format));
        try sjw.objectField("mime_type");
        try sjw.write(format.mimeType());
        try sjw.objectField("image_bytes");
        try sjw.write(image_bytes.len);
        try sjw.objectField("display");
        try self.writeDisplayJson(&sjw);
        try sjw.objectField("time_variable");
        try sjw.write(self.timeVariableName());
        try sjw.objectField("saved_full_path");
        try sjw.write(saved_full_path);
        try sjw.endObject();

        var jw: std.json.Stringify = .{ .writer = out_w };
        try jw.beginObject();
        try jw.objectField("jsonrpc");
        try jw.write("2.0");
        try jw.objectField("id");
        try writeJsonValue(&jw, id_val);
        try jw.objectField("result");
        try jw.beginObject();
        try jw.objectField("content");
        try jw.beginArray();

        try jw.beginObject();
        try jw.objectField("type");
        try jw.write("image");
        try jw.objectField("data");
        try jw.write(b64_image);
        try jw.objectField("mimeType");
        try jw.write(format.mimeType());
        try jw.endObject();

        try jw.beginObject();
        try jw.objectField("type");
        try jw.write("text");
        try jw.objectField("text");
        try jw.write(summary.written());
        try jw.endObject();

        try jw.endArray();
        try jw.endObject();
        try jw.endObject();
        try out_w.writeByte('\n');
    }

    fn callExportMedia(
        self: *McpServer,
        req_alloc: std.mem.Allocator,
        args: std.json.ObjectMap,
        out_w: *std.Io.Writer,
        id_val: std.json.Value,
    ) !void {
        // Mutable: `exportMedia` may call `selectTimeAxis` on it.
        const seq = self.baseSeq() orelse {
            return writeToolError(out_w, id_val, "No dataset loaded; call zvr_load_dataset first", .{});
        };

        const output_path = getRequiredString(args, "output_path") catch {
            return writeToolError(out_w, id_val, "zvr_export_media requires non-empty string 'output_path'", .{});
        };
        // `null` when omitted: `resolveOutputPlan` decides from the format and the steps (FR-012).
        const mode: ?video_exporter.AnimationMode = if (getOptionalString(args, "mode") catch {
            return writeToolError(out_w, id_val, "Invalid 'mode' string", .{});
        }) |mode_str| parseAnimationMode(mode_str) orelse {
            return writeToolError(
                out_w,
                id_val,
                "Invalid export mode '{s}' (expected snapshot|timeseries|turntable|slice-sweep)",
                .{mode_str},
            );
        } else null;

        const width = (getOptionalU32(args, "width") catch {
            return writeToolError(out_w, id_val, "Invalid 'width' integer", .{});
        }) orelse 1280;
        const height = (getOptionalU32(args, "height") catch {
            return writeToolError(out_w, id_val, "Invalid 'height' integer", .{});
        }) orelse 720;
        const fps = (getOptionalU32(args, "fps") catch {
            return writeToolError(out_w, id_val, "Invalid 'fps' integer", .{});
        }) orelse 30;
        const frames = getOptionalU32(args, "frames") catch {
            return writeToolError(out_w, id_val, "Invalid 'frames' integer", .{});
        };

        if (width < min_dim or width > max_width or height < min_dim or height > max_height) {
            return writeToolError(out_w, id_val, "Export dimensions {d}x{d} out of range", .{ width, height });
        }
        if (fps < min_fps or fps > max_fps) {
            return writeToolError(out_w, id_val, "Export fps {d} out of range ([1..120])", .{fps});
        }
        if (frames) |n| if (n < min_frames) {
            return writeToolError(out_w, id_val, "Export frames {d} out of range (must be >= 1)", .{n});
        };

        var cfg: video_exporter.ExportConfig = .{
            .width = width,
            .height = height,
            .fps = fps,
            .preset = .isometric,
            .yaw_deg = std.math.radiansToDegrees(self.cam.yaw_rad),
            .pitch_deg = std.math.radiansToDegrees(self.cam.pitch_rad),
            .slice_enabled = self.slice_enabled,
            .slice_axis = self.slice_axis,
            .slice_pos = self.slice_normalized_pos,
            // Shared timeline step (the base step with a single layer).
            .step = self.layers.global_step,
            .show_hud = true,
            // Same coloring and time labels as `zvr_render_snapshot`.
            .active_scalar_spec = if (self.active_scalar_spec) |spec| spec else null,
            .time_axis_id = seq.activeTimeAxis(),
            // Overlays, or one layer with a comparison layout / appearance: every
            // visible layer is exported through the layered path (layer 0 = `seq`).
            .layers = if (self.layers.layerCount() > 1 or hasCustomLayerComparison(&self.layers)) &self.layers else null,
            .ffmpeg_candidates = self.ffmpeg_candidates,
            .ffmpeg_path_missing = self.ffmpeg_path_missing,
            // A video that ffmpeg cannot write is an error unless
            // `ffmpeg_fallback` asks for a PNG sequence (FR-005b).
            .ffmpeg_fallback = .fail,
        };
        switch (parseExportMediaOptions(args, &cfg)) {
            .ok => {},
            .invalid => |msg| return writeToolError(out_w, id_val, "{s}", .{msg}),
            // The value comes from the client and may be long: not `writeToolError`'s buffer.
            .invalid_ffmpeg_fallback => |text| return writeToolErrorText(
                out_w,
                id_val,
                try std.fmt.allocPrint(req_alloc, "zvr_export_media: invalid ffmpeg_fallback '{s}' (expected fail or png_sequence)", .{text}),
            ),
        }

        // Format, mode, and the folder of a PNG sequence (`contracts/cli-and-mcp.md` 1).
        // Without `frames`, a timeseries writes every step of the shared timeline
        // and the other modes 60 frames (`resolveFrameCount`).
        const plan = video_exporter.resolveOutputPlan(
            cfg.format,
            mode,
            output_path,
            video_exporter.isExistingDir(self.io, output_path),
            video_exporter.native_path_type,
            self.timelineTotal(),
        ) catch |err| {
            if (err == error.UnknownOutputExtension) {
                var sentence_buf: [video_exporter.unknown_extension_buf_len]u8 = undefined;
                const sentence = video_exporter.formatUnknownExtension(&sentence_buf, output_path, .mcp);
                return writeToolFailedSentence(out_w, id_val, "zvr_export_media", sentence) catch |e| switch (e) {
                    error.MessageTooLong => writeToolErrorText(out_w, id_val, "zvr_export_media failed: UnknownOutputExtension"),
                    else => e,
                };
            }
            return writeToolError(out_w, id_val, "Invalid export settings: {s}", .{@errorName(err)});
        };
        plan.applyTo(&cfg);
        cfg.frame_count = video_exporter.resolveFrameCount(frames, cfg.mode, self.timelineTotal());

        // Reject bad combinations (format vs. mode, JPG quality, CRF, codec) before Vulkan starts.
        video_exporter.validateConfig(cfg, output_path, self.timelineTotal()) catch |err| {
            return writeToolError(out_w, id_val, "Invalid export settings: {s}", .{@errorName(err)});
        };
        const resolved_format = try video_exporter.resolveFormat(cfg, output_path);
        if (cfg.video_codec != null and resolved_format.kind() != .video) {
            return writeToolError(out_w, id_val, "'codec' requires mp4|webm|mkv output (resolved format: {s})", .{@tagName(resolved_format)});
        }

        try self.ensureRenderer(width, height);
        const vk = &self.vk.?;
        const ov = &self.overlay.?;
        self.pushDisplayConfig();
        // Slot visibility / representation per layer and no slots of removed layers,
        // also for the single-layer path (which leaves the slot flags as they are).
        // A layer whose current step fails to load is named in the error (`FR-015`).
        _ = try self.syncLayerSlots();

        // `zoom` is already in the camera's distance, so it is not passed again
        // as `cfg.zoom` (FR-033, plan Design 1.2); the aspect factor is applied
        // once by `drawCamera`, as for `zvr_render_snapshot` (FR-032).
        cfg.zoom = 1.0;
        const draw_cam = self.drawCamera(width, height);

        // An extra layer whose step fails to load in a later frame is named in the
        // error as well (`FR-015`).
        var failed_layer_index: ?usize = null;
        cfg.failed_layer_index = &failed_layer_index;
        // A failed write is named by a sentence (FR-009).
        var write_failure: video_exporter.WriteFailure = .{};
        cfg.failure = &write_failure;
        var res = video_exporter.exportMedia(
            self.io,
            self.gpa,
            seq,
            vk,
            ov,
            output_path,
            cfg,
            draw_cam,
        ) catch |err| {
            if (failed_layer_index) |i| {
                const layer = &self.layers.layers.items[i];
                self.layer_load_failure = LayerLoadFailure.init(layer.id, layer.name, err);
                return err;
            }
            // Before the write failure: `FfmpegFailed` records the removed video too.
            if (try writeFfmpegFailure(req_alloc, out_w, id_val, err, cfg, resolved_format, output_path)) return;
            return writeWriteFailure(out_w, id_val, "zvr_export_media", err, &write_failure);
        };
        defer res.deinit(self.gpa);

        // Multi-frame export may upload other timesteps to GPU; re-sync on next snapshot.
        // (A multi-layer export also drops every layer's upload record.)
        self.gpu_mesh_dirty = true;

        var payload: std.Io.Writer.Allocating = .init(req_alloc);
        var jw: std.json.Stringify = .{ .writer = &payload.writer };
        try jw.beginObject();
        try jw.objectField("output_path");
        try jw.write(res.output_path);
        try jw.objectField("actual_format");
        try jw.write(@tagName(res.actual_format));
        try jw.objectField("frames_written");
        try jw.write(res.frames_written);
        try jw.objectField("elapsed_ms");
        try jw.write(finiteF64(res.elapsed_ms));
        try jw.objectField("saved_full_path");
        try jw.write(res.saved_full_path);
        try jw.objectField("bytes_written");
        try jw.write(res.bytes_written);
        try jw.objectField("requested_format");
        try jw.write(@tagName(res.requested_format));
        if (res.codec) |codec| {
            try jw.objectField("codec");
            try jw.write(@tagName(codec));
        }
        if (res.encoder) |enc| {
            try jw.objectField("encoder");
            try jw.write(enc.ffmpegName());
        }
        try jw.objectField("fallback_reason");
        try jw.write(@tagName(res.fallback_reason));
        if (res.ffmpeg) |f| {
            // `EXP-015`: which ffmpeg wrote the video (or was tried before a fallback).
            try jw.objectField("ffmpeg_source");
            try jw.write(f.source.jsonName());
            try jw.objectField("ffmpeg_path");
            try jw.write(f.path);
        }
        if (res.svg_used_mode) |used| {
            try jw.objectField("svg_used_mode");
            try jw.write(@tagName(used));
        }
        // `EXP-016`: H.264 / H.265 are not in the bundled ffmpeg. FR-011: `vector`
        // kept more primitives than the limit.
        try jw.objectField("warnings");
        try jw.beginArray();
        if (video_exporter.codecWarning(resolved_format, cfg.video_codec)) |warning| try jw.write(warning);
        if (res.svg_over_limit) |info| {
            var warn_buf: [video_exporter.svg_over_limit_buf_len]u8 = undefined;
            try jw.write(video_exporter.formatSvgOverLimit(&warn_buf, info));
        }
        try jw.endArray();
        try jw.endObject();

        try writeToolTextResult(out_w, id_val, payload.written());
    }

    fn callAddLayer(
        self: *McpServer,
        req_alloc: std.mem.Allocator,
        args: std.json.ObjectMap,
        out_w: *std.Io.Writer,
        id_val: std.json.Value,
    ) !void {
        // Validate every argument before opening anything.
        const path_list = switch (pathListArg(req_alloc, args)) {
            .ok => |list| list,
            .missing => return writeToolError(out_w, id_val, "zvr_add_layer requires non-empty string 'path' or non-empty string array 'paths'", .{}),
            .invalid => |msg| return writeToolError(out_w, id_val, "{s}", .{msg}),
        };
        const name_arg = getOptionalString(args, "name") catch {
            return writeToolError(out_w, id_val, "Invalid 'name' string", .{});
        };
        const repr: ?vk_context.RepresentationMode = if (getOptionalString(args, "representation") catch {
            return writeToolError(out_w, id_val, "Invalid 'representation' string", .{});
        }) |text| parseRepresentation(text) orelse {
            return writeToolError(out_w, id_val, "Invalid representation '{s}' (expected auto|surface|wireframe|points)", .{text});
        } else null;
        const scalar_arg = getOptionalString(args, "scalar") catch {
            return writeToolError(out_w, id_val, "Invalid 'scalar' string", .{});
        };
        const visible = getOptionalBool(args, "visible") catch {
            return writeToolError(out_w, id_val, "Invalid 'visible' boolean", .{});
        };
        if (self.layers.layerCount() == 0) {
            return writeToolError(out_w, id_val, "No dataset loaded; call zvr_load_dataset first", .{});
        }

        const name: ?[]const u8 = if (name_arg) |n| (if (n.len == 0) null else n) else null;
        const saved = self.timelineState();
        const layer_id = try self.layers.addFromPaths(self.io, self.gpa, path_list, name);
        const index = self.layers.layerCount() - 1;
        // Roll back the new layer on any failure below (error or unknown scalar).
        var keep = false;
        defer if (!keep) {
            self.layers.removeAt(self.gpa, index) catch {};
            self.restoreTimeline(saved);
        };
        if (visible) |v| try self.layers.setVisible(index, v);
        if (self.time_spec) |spec| try self.scanForTimeSpec(spec);
        try self.settleTimeline(saved.global_step);

        if (scalar_arg) |spec| {
            if (!isClearScalarSpec(spec)) {
                const field_idx = (try self.findLayerScalar(index, spec)) orelse {
                    return writeToolError(out_w, id_val, "Unknown scalar field '{s}'", .{spec});
                };
                try self.layers.setActiveScalar(index, field_idx);
            }
        }
        if (repr) |mode| try self.layers.setRepresentation(index, mode);
        const base = try self.loadBaseStep(false);
        keep = true;
        try self.takeBaseStep(base);

        const layer = &self.layers.layers.items[index];
        var payload: std.Io.Writer.Allocating = .init(req_alloc);
        var jw: std.json.Stringify = .{ .writer = &payload.writer };
        try jw.beginObject();
        try jw.objectField("layer_id");
        try jw.write(layer_id);
        try jw.objectField("name");
        try jw.write(layer.name);
        try jw.objectField("step_count");
        try jw.write(layer.seq.stepCount());
        try jw.objectField("global_total_steps");
        try jw.write(self.layers.globalTotalSteps());
        try jw.objectField("layers");
        try self.writeLayersArray(&jw);
        try jw.endObject();

        try writeToolTextResult(out_w, id_val, payload.written());
    }

    fn callConfigureLayer(
        self: *McpServer,
        req_alloc: std.mem.Allocator,
        args: std.json.ObjectMap,
        out_w: *std.Io.Writer,
        id_val: std.json.Value,
    ) !void {
        // Validate every argument before changing any state.
        const layer_id_arg = getOptionalU32(args, "layer_id") catch {
            return writeToolError(out_w, id_val, "Invalid 'layer_id' integer", .{});
        };
        const action: LayerAction = if (getOptionalString(args, "action") catch {
            return writeToolError(out_w, id_val, "Invalid 'action' string", .{});
        }) |text| parseLayerAction(text) orelse {
            return writeToolError(out_w, id_val, "Invalid action '{s}' (expected update|remove|set_active)", .{text});
        } else .update;
        const visible = getOptionalBool(args, "visible") catch {
            return writeToolError(out_w, id_val, "Invalid 'visible' boolean", .{});
        };
        const repr: ?vk_context.RepresentationMode = if (getOptionalString(args, "representation") catch {
            return writeToolError(out_w, id_val, "Invalid 'representation' string", .{});
        }) |text| parseRepresentation(text) orelse {
            return writeToolError(out_w, id_val, "Invalid representation '{s}' (expected auto|surface|wireframe|points)", .{text});
        } else null;
        const scalar_arg = getOptionalString(args, "scalar") catch {
            return writeToolError(out_w, id_val, "Invalid 'scalar' string", .{});
        };
        // Comparison appearance (`FR-012`, `FR-013`); `opacity` is clamped to [0.05, 1.0].
        const opacity = getOptionalF32(args, "opacity") catch {
            return writeToolError(out_w, id_val, "Invalid 'opacity' number", .{});
        };
        const color_mode: ?layer_manager.LayerColorMode = if (getOptionalString(args, "color_mode") catch {
            return writeToolError(out_w, id_val, "Invalid 'color_mode' string", .{});
        }) |text| parseLayerColorMode(text) orelse {
            return writeToolError(out_w, id_val, "Invalid color_mode '{s}' (expected scalar|tint)", .{text});
        } else null;
        const tint_rgb = getOptionalVec3(args, "tint_rgb") catch {
            return writeToolError(out_w, id_val, "Invalid 'tint_rgb' (expected [r, g, b] numbers)", .{});
        };
        if (tint_rgb) |rgb| {
            for (rgb) |v| {
                if (v < 0.0 or v > 1.0) {
                    return writeToolError(out_w, id_val, "'tint_rgb' components must be in [0, 1]", .{});
                }
            }
        }
        const offset = getOptionalVec3(args, "offset") catch {
            return writeToolError(out_w, id_val, "Invalid 'offset' (expected [dx, dy, dz] numbers)", .{});
        };

        if (self.layers.layerCount() == 0) {
            return writeToolError(out_w, id_val, "No dataset loaded; call zvr_load_dataset first", .{});
        }

        // Without `layer_id` the call only reports the layers.
        const layer_id = layer_id_arg orelse {
            if (args.get("action") != null or visible != null or repr != null or scalar_arg != null or
                opacity != null or color_mode != null or tint_rgb != null or offset != null)
            {
                return writeToolError(out_w, id_val, "zvr_configure_layer requires integer 'layer_id' to change a layer", .{});
            }
            return self.writeLayersResult(req_alloc, out_w, id_val);
        };
        const index = self.layers.findIndexById(layer_id) orelse {
            return writeToolError(out_w, id_val, "Unknown layer_id {d}", .{layer_id});
        };

        switch (action) {
            .remove => try self.removeLayerAt(index),
            .update, .set_active => {
                // `""` / `"none"` returns to the default coloring.
                var scalar_field: ?usize = null;
                const clear_scalar = if (scalar_arg) |text| isClearScalarSpec(text) else false;
                if (scalar_arg) |text| {
                    if (!clear_scalar) {
                        scalar_field = (try self.findLayerScalar(index, text)) orelse {
                            return writeToolError(out_w, id_val, "Unknown scalar field '{s}'", .{text});
                        };
                    }
                }

                if (visible) |v| try self.setLayerVisible(index, v);
                if (repr) |mode| try self.layers.setRepresentation(index, mode);
                if (opacity) |v| try self.layers.setOpacity(index, v);
                if (color_mode) |mode| try self.layers.setColorMode(index, mode);
                if (tint_rgb) |rgb| try self.layers.setTintRgb(index, rgb);
                if (offset) |v| try self.layers.setOffset(index, v);
                if (scalar_arg) |text| {
                    if (index == 0) {
                        // Layer 0 is colored through `active_scalar_spec`, like `zvr_set_display`.
                        try self.setBaseScalarSpec(if (clear_scalar) null else text);
                        try self.layers.setActiveScalar(0, self.active_scalar_idx);
                    } else {
                        try self.layers.setActiveScalar(index, scalar_field);
                    }
                }
                if (action == .set_active) try self.layers.setActive(index);
            },
        }

        try self.writeLayersResult(req_alloc, out_w, id_val);
    }

    /// `zvr_configure_comparison` (`FR-010`, `FR-011`, `FR-013`, `FR-014`): sets the
    /// layout, color scale mode, and comparison HUD, and resets or auto-spaces the
    /// layer offsets along +X. Works before `zvr_load_dataset` too (no layers).
    fn callConfigureComparison(
        self: *McpServer,
        req_alloc: std.mem.Allocator,
        args: std.json.ObjectMap,
        out_w: *std.Io.Writer,
        id_val: std.json.Value,
    ) !void {
        // Validate every argument before changing any state.
        const layout: ?layer_manager.ComparisonLayoutMode = if (getOptionalString(args, "layout") catch {
            return writeToolError(out_w, id_val, "Invalid 'layout' string", .{});
        }) |text| parseComparisonLayout(text) orelse {
            return writeToolError(out_w, id_val, "Invalid layout '{s}' (expected overlay|side-by-side)", .{text});
        } else null;
        const color_scale: ?layer_manager.ColorScaleMode = if (getOptionalString(args, "color_scale") catch {
            return writeToolError(out_w, id_val, "Invalid 'color_scale' string", .{});
        }) |text| parseColorScale(text) orelse {
            return writeToolError(out_w, id_val, "Invalid color_scale '{s}' (expected unified|per-layer)", .{text});
        } else null;
        const show_compare_hud = getOptionalBool(args, "show_compare_hud") catch {
            return writeToolError(out_w, id_val, "Invalid 'show_compare_hud' boolean", .{});
        };
        const time_sync: ?layer_manager.TimeSyncMode = if (getOptionalString(args, "time_sync") catch {
            return writeToolError(out_w, id_val, "Invalid 'time_sync' string", .{});
        }) |text| parseTimeSync(text) orelse {
            return writeToolError(out_w, id_val, "Invalid time_sync '{s}' (expected step_index|time_value|step|time)", .{text});
        } else null;
        const auto_space_x = (getOptionalBool(args, "auto_space_x") catch {
            return writeToolError(out_w, id_val, "Invalid 'auto_space_x' boolean", .{});
        }) orelse false;
        const reset_offsets = (getOptionalBool(args, "reset_offsets") catch {
            return writeToolError(out_w, id_val, "Invalid 'reset_offsets' boolean", .{});
        }) orelse false;

        // The unified range and the +X spacing need every visible layer's stats and
        // bounds at the step of the new time sync; a load failure names the layer
        // and changes nothing.
        const saved = self.timelineState();
        const base = blk: {
            errdefer self.restoreTimeline(saved);
            if (time_sync) |mode| if (mode != saved.time_sync) {
                _ = try self.layers.setTimeSyncMode(self.gpa, mode);
                self.noteMoved();
            };
            try self.refreshOverlayStats();
            break :blk try self.loadBaseStep(false);
        };
        try self.takeBaseStep(base);
        self.refreshBaseStats();

        const cmp = &self.layers.comparison;
        if (layout) |mode| cmp.layout = mode;
        if (color_scale) |mode| cmp.color_scale = mode;
        if (show_compare_hud) |v| cmp.show_compare_hud = v;
        if (reset_offsets) self.layers.resetLayerOffsets();
        if (auto_space_x) self.layers.autoSpaceLayersX();

        var payload: std.Io.Writer.Allocating = .init(req_alloc);
        var jw: std.json.Stringify = .{ .writer = &payload.writer };
        try jw.beginObject();
        try jw.objectField("layout");
        try jw.write(comparisonLayoutLabel(cmp.layout));
        try jw.objectField("color_scale");
        try jw.write(colorScaleLabel(cmp.color_scale));
        try jw.objectField("time_sync");
        try jw.write(timeSyncLabel(cmp.time_sync));
        try jw.objectField("show_compare_hud");
        try jw.write(cmp.show_compare_hud);
        try jw.objectField("unified_scalar_range");
        if (self.layers.unifiedVisibleScalarRange()) |r| {
            try jw.beginObject();
            try jw.objectField("min");
            try jw.write(finiteF32(r.min));
            try jw.objectField("max");
            try jw.write(finiteF32(r.max));
            try jw.endObject();
        } else {
            try jw.write(null);
        }
        try jw.objectField("layer_count");
        try jw.write(self.layers.layerCount());
        try jw.endObject();

        try writeToolTextResult(out_w, id_val, payload.written());
    }

    /// Resolves `spec` on the current local step of layer `index` (`current_mesh`
    /// for layer 0). Returns `null` when the field does not exist there.
    fn findLayerScalar(self: *McpServer, index: usize, spec: []const u8) !?usize {
        if (index == 0) {
            const mesh = &(self.current_mesh orelse return null);
            return dataset_sequence.findScalarField(mesh, spec);
        }
        const layer = &self.layers.layers.items[index];
        var probe = try layer.seq.loadStepMesh(self.io, self.gpa, self.layers.localStep(index, self.layers.global_step));
        defer probe.deinit(self.gpa);
        return dataset_sequence.findScalarField(&probe, spec);
    }

    /// Sets (`spec`) or clears (`null`) the coloring scalar of layer 0.
    fn setBaseScalarSpec(self: *McpServer, spec: ?[]const u8) !void {
        if (spec) |text| {
            const owned = try self.gpa.dupe(u8, text);
            if (self.active_scalar_spec) |old| self.gpa.free(old);
            self.active_scalar_spec = owned;
            try self.refreshActiveScalar();
        } else {
            if (self.active_scalar_spec) |old| self.gpa.free(old);
            self.active_scalar_spec = null;
            // `applyActiveScalar` overwrote `Vertex.scalar`; re-parse to restore it.
            try self.reloadCurrentStepMesh();
        }
    }

    /// Removes layer `index` and its GPU slot (same index, so later slots stay
    /// aligned with their layers). Removing layer 0 makes the next layer the base
    /// (`current_mesh`, `dataset_path`) with the default coloring; removing the
    /// last layer leaves no dataset loaded.
    fn removeLayerAt(self: *McpServer, index: usize) !void {
        const saved = self.timelineState();
        const active = self.layers.active_layer_index;
        var taken = try self.layers.takeAt(self.gpa, index);
        const last = self.layers.layerCount() == 0;
        const Next = struct { base: ?BaseStep, path: ?[]u8 };
        const next: Next = blk: {
            errdefer {
                self.layers.putBack(index, taken, active);
                self.restoreTimeline(saved);
            }
            try self.settleTimeline(saved.global_step);
            const path = if (index == 0 and !last) try self.gpa.dupe(u8, self.layers.layers.items[0].source_path) else null;
            errdefer if (path) |text| self.gpa.free(text);
            break :blk .{ .base = try self.loadBaseStep(index == 0), .path = path };
        };
        taken.deinit(self.gpa);
        if (index == 0) {
            if (self.current_mesh) |*m| m.deinit(self.gpa);
            self.current_mesh = null;
            if (self.dataset_path) |p| self.gpa.free(p);
            self.dataset_path = next.path;
            if (self.active_scalar_spec) |spec| self.gpa.free(spec);
            self.active_scalar_spec = null;
            self.active_scalar_idx = null;
            self.active_scalar_range = null;
            if (last) {
                self.current_step = 0;
                self.mesh_bbox = .empty;
                self.scalar_range = .{ .min = 0.0, .max = 0.0 };
            }
        }
        const base_taken = self.takeBaseStep(next.base);
        // The layer is gone, so its slot goes too, also when `takeBaseStep` failed.
        if (self.vk) |*vk| {
            if (index < vk.slotCount()) try vk.removeSlot(index);
        }
        try base_taken;
    }

    /// Writes `{ global_total_steps, global_step, layers }` as the tool result.
    fn writeLayersResult(self: *McpServer, req_alloc: std.mem.Allocator, out_w: *std.Io.Writer, id_val: std.json.Value) !void {
        var payload: std.Io.Writer.Allocating = .init(req_alloc);
        var jw: std.json.Stringify = .{ .writer = &payload.writer };
        try jw.beginObject();
        try jw.objectField("global_total_steps");
        try jw.write(self.timelineTotal());
        try jw.objectField("global_step");
        try jw.write(self.layers.global_step);
        try jw.objectField("layers");
        try self.writeLayersArray(&jw);
        try jw.endObject();
        try writeToolTextResult(out_w, id_val, payload.written());
    }

    /// Writes every layer as `{ layer_id, name, visible, representation, step_count,
    /// active, opacity, color_mode, tint_rgb, offset }`.
    fn writeLayersArray(self: *const McpServer, jw: *std.json.Stringify) !void {
        try jw.beginArray();
        for (self.layers.layers.items, 0..) |*layer, i| {
            try jw.beginObject();
            try jw.objectField("layer_id");
            try jw.write(layer.id);
            try jw.objectField("name");
            try jw.write(layer.name);
            try jw.objectField("visible");
            try jw.write(layer.visible);
            try jw.objectField("representation");
            try jw.write(@tagName(layer.representation));
            try jw.objectField("step_count");
            try jw.write(layer.seq.stepCount());
            try jw.objectField("active");
            try jw.write(i == self.layers.active_layer_index);
            const app = layer.appearance;
            try jw.objectField("opacity");
            try jw.write(finiteF32(app.opacity));
            try jw.objectField("color_mode");
            try jw.write(layerColorModeLabel(app.color_mode));
            try jw.objectField("tint_rgb");
            try jw.write([3]f32{ finiteF32(app.tint_rgb[0]), finiteF32(app.tint_rgb[1]), finiteF32(app.tint_rgb[2]) });
            try jw.objectField("offset");
            try jw.write(app.sanitizedOffset());
            try jw.endObject();
        }
        try jw.endArray();
    }

    /// Writes `layer_stats`: one entry per visible layer with the statistics of its
    /// current local step, refreshed by `syncLayerSlots` (`FR-014`).
    fn writeLayerStatsArray(self: *const McpServer, jw: *std.json.Stringify) !void {
        try jw.beginArray();
        for (self.layers.layers.items) |*layer| {
            if (!layer.visible) continue;
            const st = layer.stats;
            try jw.beginObject();
            try jw.objectField("layer_id");
            try jw.write(layer.id);
            try jw.objectField("name");
            try jw.write(layer.name);
            try jw.objectField("visible");
            try jw.write(layer.visible);
            try jw.objectField("local_step");
            try jw.write(st.local_step);
            try jw.objectField("step_count");
            try jw.write(st.step_count);
            try jw.objectField("step_time");
            if (st.step_time_missing) try jw.write(null) else try writeJsonTime(jw, st.step_time, st.step_time_float32);
            try jw.objectField("vertex_count");
            try jw.write(st.vertex_count);
            try jw.objectField("cell_count");
            try jw.write(st.cell_count);
            try jw.objectField("has_scalar");
            try jw.write(st.has_scalar);
            try jw.objectField("min");
            try jw.write(finiteF32(st.scalar_min));
            try jw.objectField("max");
            try jw.write(finiteF32(st.scalar_max));
            try jw.objectField("mean");
            try jw.write(finiteF64(st.scalar_mean));
            try jw.endObject();
        }
        try jw.endArray();
    }

    /// Fills `rows` with the layer panel rows for the HUD; returns the count used.
    fn fillLayerRows(self: *const McpServer, rows: []studio_overlay.LayerRowView) usize {
        var n: usize = 0;
        for (self.layers.layers.items, 0..) |*layer, i| {
            if (n == rows.len) break;
            rows[n] = .{
                .id = layer.id,
                .name = layer.name,
                .visible = layer.visible,
                .representation = layer.representation,
                .step_count = layer.seq.stepCount(),
                .active = i == self.layers.active_layer_index,
                .opacity = layer.appearance.opacity,
                .color_mode = layer.appearance.color_mode,
                .tint_rgb = layer.appearance.tint_rgb,
                .offset = layer.appearance.offset,
                .stats = layer.stats,
            };
            n += 1;
        }
        return n;
    }

    /// Colorbar range: `scalar_range` (layer 0) with a single layer, otherwise the
    /// active layer's range under `comparison.color_scale` (`FR-010`).
    fn colorbarRange(self: *const McpServer) soa.ScalarRange {
        if (self.layers.layerCount() <= 1) return self.scalar_range;
        return self.layers.effectiveLayerScalarRange(self.layers.active_layer_index);
    }

    /// Writes `<tool> failed: <error>`, or names the layer when a layer step failed
    /// to load: `<tool> failed: failed to load layer <id> (<name>): <error>` (`FR-015`).
    fn writeCallFailure(
        self: *McpServer,
        out_w: *std.Io.Writer,
        id_val: std.json.Value,
        tool: []const u8,
        err: anyerror,
    ) !void {
        if (self.layer_load_failure) |failure| {
            self.layer_load_failure = null;
            return writeToolError(out_w, id_val, "{s} failed: failed to load layer {d} ({s}): {s}", .{
                tool,
                failure.layer_id,
                failure.name(),
                @errorName(failure.err),
            });
        }
        try writeToolError(out_w, id_val, "{s} failed: {s}", .{ tool, @errorName(err) });
    }

    /// Failure of `zvr_render_snapshot` / `zvr_export_media`. A layer step that failed
    /// to load is a JSON-RPC error (`-32603`) with the message
    /// `failed to load layer <id> (<name>): <error>` (005 `cli-and-mcp.md` §2.3,
    /// `FR-015`); any other error stays the tool error `<tool> failed: <error>`.
    fn writeRenderFailure(
        self: *McpServer,
        out_w: *std.Io.Writer,
        id_val: std.json.Value,
        tool: []const u8,
        err: anyerror,
    ) !void {
        if (self.layer_load_failure) |failure| {
            self.layer_load_failure = null;
            var msg_buf: [512]u8 = undefined;
            const msg = std.fmt.bufPrint(&msg_buf, "failed to load layer {d} ({s}): {s}", .{
                failure.layer_id,
                failure.name(),
                @errorName(failure.err),
            }) catch "failed to load layer";
            return writeJsonRpcError(out_w, id_val, JsonRpcErrorCode.internal_error, msg);
        }
        try writeToolError(out_w, id_val, "{s} failed: {s}", .{ tool, @errorName(err) });
    }

    /// What the HUD drawn into the image of `zvr_render_snapshot` shows. With several
    /// layers the rows go to `row_views`.
    fn snapshotUiState(
        self: *McpServer,
        width: u32,
        height: u32,
        vk: *const vk_context.VkContext,
        row_views: *[32]studio_overlay.LayerRowView,
    ) studio_overlay.UiSnapshotState {
        // With several layers the HUD shows the layer table, the comparison HUD, and
        // the colorbar range of `comparison.color_scale`, like the layered export.
        const multi_layer = self.layers.layerCount() > 1;
        const colorbar_range = self.colorbarRange();
        const card = self.snapshotHudFields();
        const row_len = if (multi_layer) self.fillLayerRows(row_views) else 0;
        return .{
            .width = width,
            .height = height,
            .has_dataset = self.current_mesh != null,
            // With several layers the card follows the active layer (`FR-008`).
            .dataset_label = card.dataset_label,
            .vertex_count = card.vertex_count,
            .cell_count = card.cell_count,
            .scalar_min = finiteF32(colorbar_range.min),
            .scalar_max = finiteF32(colorbar_range.max),
            // The shared timeline (equal to the base layer with a single layer).
            .step_index = self.layers.global_step,
            .total_steps = self.timelineTotal(),
            .step_time = card.step_time,
            .step_time_float32 = card.step_time_float32,
            .step_time_missing = card.step_time_missing,
            .is_playing = false,
            .loop_enabled = false,
            .fps = 30.0,
            .slice_enabled = self.slice_enabled,
            .slice_axis = self.slice_axis,
            .slice_pos = finiteF32(self.slice_normalized_pos),
            .cam_basis = self.cam.basisVectors(),
            .toast_text = null,
            // Set by `pushDisplayConfig` (theme for the HUD).
            .display = vk.display,
            .wide_lines_supported = vk.supportsWideLines(),
            .layer_count = if (multi_layer) self.layers.layerCount() else 0,
            .layers = row_views[0..row_len],
            .comparison = if (multi_layer) self.layers.comparison else .{},
        };
    }

    /// Right-HUD card fields of `zvr_render_snapshot`. With two or more layers they
    /// are the active layer's own (`FR-008`), never a sum over the layers; with one
    /// layer they come from the base dataset's current step.
    fn snapshotHudFields(self: *McpServer) SnapshotHudFields {
        if (self.layers.layerCount() > 1 and self.layers.active_layer_index < self.layers.layerCount()) {
            const l = &self.layers.layers.items[self.layers.active_layer_index];
            return .{
                .dataset_label = l.name,
                .vertex_count = l.stats.vertex_count,
                .cell_count = l.stats.cell_count,
                .step_time = l.stats.step_time,
                .step_time_float32 = l.stats.step_time_float32,
                .step_time_missing = l.stats.step_time_missing,
            };
        }
        const meta = if (self.baseSeq()) |s| s.stepMeta(self.current_step) catch null else null;
        return .{
            .dataset_label = if (meta) |m| m.label else "",
            .vertex_count = if (self.current_mesh) |*m| m.vertexCount() else 0,
            .cell_count = if (self.current_mesh) |*m| m.cellCount() else 0,
            .step_time = if (meta) |m| m.time_value else 0.0,
            .step_time_float32 = if (meta) |m| m.time_float32 else false,
        };
    }

    /// Loads the current local step of every layer `i >= 1` that is visible or active
    /// into its step cache (`LayerStepCache`, `FR-004`) and copies its `raw_bbox` / `stats` to the
    /// layer; layer 0 takes them from `current_mesh`. `planSlotSync` reads them for the
    /// unified scalar range and the slice reference box. A layer that fails to load is
    /// recorded in `layer_load_failure` before the error is returned (`FR-015`).
    fn refreshLayerStats(self: *McpServer) !void {
        try self.refreshOverlayStats();
        self.refreshBaseStats();
    }

    fn refreshOverlayStats(self: *McpServer) !void {
        for (self.layers.layers.items, 0..) |*layer, i| {
            // The card shows the active layer also while it is hidden.
            if (i == 0 or (!layer.visible and i != self.layers.active_layer_index)) continue;
            const resolved = self.layers.resolveLocalStep(i, self.layers.global_step);
            _ = layer.step_cache.ensureStepLoaded(self.io, self.gpa, &layer.seq, resolved orelse 0, layer.active_scalar_idx) catch |err| {
                self.layer_load_failure = LayerLoadFailure.init(layer.id, layer.name, err);
                return err;
            };
            layer.raw_bbox = layer.step_cache.raw_bbox;
            layer.stats = layer.step_cache.stats;
            markPreStart(layer, resolved == null);
        }
    }

    fn refreshBaseStats(self: *McpServer) void {
        if (self.layers.layerCount() == 0) return;
        const layer = &self.layers.layers.items[0];
        const mesh = &(self.current_mesh orelse return);
        const meta: ?dataset_sequence.TimestepEntry = layer.seq.stepMeta(self.current_step) catch null;
        layer.raw_bbox = self.mesh_bbox;
        layer.stats = layer_manager.computeMeshStats(mesh, self.current_step, layer.seq.stepCount(), if (meta) |m| m.time_value else 0.0);
        layer.stats.step_time_float32 = if (meta) |m| m.time_float32 else false;
        markPreStart(layer, self.layers.resolveLocalStep(0, self.layers.global_step) == null);
    }

    fn markPreStart(layer: *layer_manager.Layer, pre_start: bool) void {
        layer.pre_start_hidden = layer.visible and pre_start;
        layer.stats.step_time_missing = pre_start or layer.time_axis_missing;
    }

    /// Mirrors the layers onto the GPU slots before a draw by applying
    /// `layer_manager.planSlotSync` (`FR-003`, `specs/005-simulation-comparison/layer_sync.qnt` `atomicMultiLayerSyncInv`):
    /// slots without a layer are trimmed, and slot `i` gets layer `i`'s visibility,
    /// representation, appearance, and effective scalar range. A visible layer
    /// `i >= 1` is uploaded from its step cache when the plan asks for it or its
    /// wireframe edge buffer is missing. Slot 0 follows `current_mesh` through
    /// `syncGpuMeshIfDirty` (not the plan's upload flag), which must run afterwards.
    /// Returns the slice reference box: the union of the visible layers'
    /// offset-shifted boxes, or `mesh_bbox` when that is empty.
    fn syncLayerSlots(self: *McpServer) !soa.BoundingBox {
        const vk = &(self.vk orelse return self.mesh_bbox);
        if (self.layers.layerCount() == 0) return self.mesh_bbox;
        try self.refreshLayerStats();

        var sync_plan = try layer_manager.planSlotSync(self.gpa, &self.layers, vk.slotCount(), false);
        defer sync_plan.deinit(self.gpa);
        try vk.ensureSlotCount(sync_plan.target_slot_count);
        for (0..sync_plan.trim_slot_count) |_| try vk.removeSlot(vk.slotCount() - 1);

        for (sync_plan.actions) |action| {
            const i = action.layer_index;
            const layer = &self.layers.layers.items[i];
            // Representation first: the wireframe edge buffer is built at upload time.
            const reupload = try vk.setSlotRepresentation(i, layer.representation);
            try vk.setSlotVisible(i, action.visible);
            try vk.setSlotAppearance(i, action.appearance);
            try vk.setSlotEffectiveScalarRange(i, action.effective_scalar_range);
            if (i == 0) {
                if (reupload) self.gpu_mesh_dirty = true;
                continue;
            }
            if (!action.visible) continue;
            if (!reupload and !action.needs_mesh_upload) continue;
            const mesh = &(layer.step_cache.mesh orelse continue);
            try vk.uploadSoaMeshToSlot(self.gpa, i, mesh);
            try self.layers.markUploaded(i, action.target_step);
        }
        return if (sync_plan.slice_ref_bbox.isValid()) sync_plan.slice_ref_bbox else self.mesh_bbox;
    }

    fn ensureRenderer(self: *McpServer, width: u32, height: u32) !void {
        if (self.vk == null) {
            var vk = try vk_context.VkContext.init(self.gpa, .{
                .width = width,
                .height = height,
                .enable_validation = true,
                .require_validation = false,
                .prefer_software = self.prefer_software,
            });
            errdefer vk.deinit();
            self.vk = vk;
            self.gpu_mesh_dirty = true;
        }
        if (self.overlay == null) {
            var ov = try studio_overlay.StudioOverlay.init(self.io, self.gpa, self.font_bytes, 1024);
            errdefer ov.deinit();
            self.overlay = ov;
        }
    }

    fn syncGpuMeshIfDirty(self: *McpServer) !void {
        if (!self.gpu_mesh_dirty) return;
        const vk = &(self.vk orelse return);
        if (self.current_mesh) |*mesh| {
            try vk.uploadSoaMesh(self.gpa, mesh);
        }
        self.gpu_mesh_dirty = false;
    }

    /// Takes ownership of `mesh` as the current step mesh, refreshes bounds and
    /// scalar range, and re-applies the active scalar spec (if any).
    fn replaceCurrentMesh(self: *McpServer, mesh: soa.SoaMesh) !void {
        if (self.current_mesh) |*old_m| old_m.deinit(self.gpa);
        self.current_mesh = mesh;
        self.mesh_bbox = self.current_mesh.?.computeBoundingBox();
        self.scalar_range = self.current_mesh.?.computeScalarRange();
        self.gpu_mesh_dirty = true;
        try self.refreshActiveScalar();
    }

    /// Re-parses the current step (restores the parser's default `Vertex.scalar`).
    fn reloadCurrentStepMesh(self: *McpServer) !void {
        const seq = (self.baseSeq() orelse return);
        const mesh = try seq.loadStepMesh(self.io, self.gpa, self.current_step);
        try self.replaceCurrentMesh(mesh);
    }

    /// Resolves `active_scalar_spec` on the current mesh and projects it into
    /// `Vertex.scalar`. A step without that field keeps its default coloring.
    fn refreshActiveScalar(self: *McpServer) !void {
        self.active_scalar_idx = null;
        self.active_scalar_range = null;
        const spec = self.active_scalar_spec orelse return;
        if (self.current_mesh) |*mesh| {
            const field_idx = dataset_sequence.findScalarField(mesh, spec) orelse return;
            const range = (try dataset_sequence.applyActiveScalar(self.gpa, mesh, field_idx)) orelse return;
            self.active_scalar_idx = field_idx;
            self.active_scalar_range = range;
            self.scalar_range = range;
            self.gpu_mesh_dirty = true;
        }
    }

    /// Aspect (width / height) the camera is fitted for when drawing `width` x
    /// `height`: the narrowest pane in a side-by-side comparison of two or more
    /// visible layers, else the whole image (`FR-032`, plan Design 1.1).
    fn drawAspect(self: *const McpServer, width: u32, height: u32) f32 {
        const w: f32 = @floatFromInt(width);
        const h: f32 = @floatFromInt(height);
        const visible = self.layers.visibleLayerCount();
        if (self.layers.comparison.layout != .side_by_side or visible < 2) return w / h;
        const grid = layer_manager.computeComparisonPanes(w, h, visible);
        var aspect: f32 = std.math.inf(f32);
        for (grid.slice()) |pane| aspect = @min(aspect, pane.rect.w / pane.rect.h);
        return aspect;
    }

    /// The camera `zvr_render_snapshot` and `zvr_export_media` draw `width` x
    /// `height` with: `cam` (fitted on load / `preset`, then `zoom`) with its
    /// distance multiplied once by `fitScale(drawAspect)` (`FR-032`, `FR-033`,
    /// plan Design 1.1-1.2). At an aspect of ~0.9626 and wider `fitScale` is 1
    /// and `cam` comes back unchanged to the bit.
    fn drawCamera(self: *const McpServer, width: u32, height: u32) camera.OrbitCamera {
        var cam = self.cam;
        const k = camera.fitScale(self.drawAspect(width, height), cam.fov_y_rad);
        if (k == 1.0) return cam;
        cam.distance = std.math.clamp(cam.distance * k, cam.min_dist, cam.max_dist);
        return cam;
    }

    /// Hands `display` to the renderer. Must run before `syncGpuMeshIfDirty`:
    /// the wireframe edge buffer is built by `uploadSoaMesh` from the current display.
    fn pushDisplayConfig(self: *McpServer) void {
        if (self.vk == null) return;
        var cfg = self.display;
        cfg.active_scalar_idx = self.active_scalar_idx;
        const vk = &self.vk.?;
        if (vk.setDisplayConfig(cfg)) self.gpu_mesh_dirty = true;
    }

    /// Writes the active scalar id (`"point:temp"`) or `null`.
    fn writeActiveScalarId(self: *const McpServer, jw: *std.json.Stringify) !void {
        const field_idx = self.active_scalar_idx orelse return jw.write(null);
        const mesh = &(self.current_mesh orelse return jw.write(null));
        const field = mesh.scalar_fields.get(field_idx) orelse return jw.write(null);
        var buf: [soa.ScalarFieldCatalog.max_name_len + 16]u8 = undefined;
        const id = dataset_sequence.formatScalarId(&buf, field) catch return jw.write(null);
        try jw.write(id);
    }

    fn writeDisplayJson(self: *const McpServer, jw: *std.json.Stringify) !void {
        const d = self.display;
        var bg_buf: [8]u8 = undefined;
        try jw.beginObject();
        try jw.objectField("representation");
        try jw.write(@tagName(d.representation));
        try jw.objectField("theme");
        try jw.write(@tagName(d.theme));
        try jw.objectField("background");
        try jw.write(backgroundLabel(&bg_buf, d));
        try jw.objectField("background_preset");
        try jw.write(@tagName(d.bg_preset));
        try jw.objectField("bg_color_rgb");
        try jw.write([3]f32{ finiteF32(d.bg_color_rgb[0]), finiteF32(d.bg_color_rgb[1]), finiteF32(d.bg_color_rgb[2]) });
        try jw.objectField("point_size");
        try jw.write(finiteF32(d.point_size_px));
        try jw.objectField("line_width");
        try jw.write(finiteF32(d.line_width_px));
        if (self.vk) |*vk| {
            // Without `wideLines` the device draws 1 px lines whatever `line_width` says.
            try jw.objectField("line_width_effective");
            try jw.write(finiteF32(vk.effectiveLineWidth()));
        }
        try jw.objectField("active_scalar");
        try self.writeActiveScalarId(jw);
        try jw.objectField("active_scalar_range");
        if (self.active_scalar_range) |r| {
            try jw.beginObject();
            try jw.objectField("min");
            try jw.write(finiteF32(r.min));
            try jw.objectField("max");
            try jw.write(finiteF32(r.max));
            try jw.endObject();
        } else {
            try jw.write(null);
        }
        // Always written, last (`contracts/cli-and-mcp.md` 2.2).
        try jw.objectField("grid_floor");
        try jw.write(d.show_grid_floor);
        try jw.objectField("bounding_box");
        try jw.write(d.show_bounds_box);
        try jw.endObject();
    }

    /// Builds an SVG snapshot of the current mesh with the current camera and
    /// display settings. Vector output is used up to the default primitive
    /// limit; larger meshes, slice views, and multi-layer or hidden-base views
    /// embed `rgba` (rendered without HUD) as a raster. `hud.colorbar` and
    /// `hud.info` select the vector colorbar and text (SVG has no gizmo).
    /// Caller frees the result with `self.gpa`.
    fn encodeSnapshotSvg(
        self: *McpServer,
        arena: std.mem.Allocator,
        rgba: []const u8,
        width: u32,
        height: u32,
        hud_opts: video_exporter.ExportHudOptions,
    ) ![]u8 {
        const d = self.display;
        const limit = svg_writer.default_max_vector_primitives;
        // Vector primitives are only built for a single layer, where this is `scalar_range`.
        const range = self.colorbarRange();

        var primitives: []const svg_writer.Primitive = &.{};
        // The vector path cannot clip at the slice plane, so slice views stay raster.
        // It projects only `current_mesh` (layer 0), so overlays or a hidden base
        // layer also use the raster that `syncLayerSlots` drew.
        const layer_count = self.layers.layerCount();
        const base_hidden = layer_count > 0 and !self.layers.layers.items[0].visible;
        var force_raster = self.slice_enabled or layer_count > 1 or base_hidden;
        if (!force_raster) {
            if (self.current_mesh) |*mesh| {
                const aspect = @as(f32, @floatFromInt(width)) / @as(f32, @floatFromInt(@max(height, 1)));
                const built = try video_exporter.buildSvgPrimitivesAlloc(arena, mesh, self.drawCamera(width, height).viewProjMatrix(aspect), width, height, .{
                    .representation = d.representation,
                    .scalar_range = range,
                    .color_by_scalar = mesh.has_scalar or range.max > range.min,
                    .default_color = svgColorFromRgb(d.defaultGeometryColor()),
                    .line_width = d.line_width_px,
                    .point_radius = d.point_size_px * 0.5,
                }, limit);
                if (built) |prims| primitives = prims else force_raster = true;
            }
        }
        const used: svg_writer.UsedMode = if (force_raster) .hybrid else svg_writer.resolveMode(.auto, primitives.len, limit);

        var stops: [5]svg_writer.ColorStop = undefined;
        for (&stops, 0..) |*stop, i| {
            const t = @as(f32, @floatFromInt(i)) / 4.0;
            stop.* = .{ .offset = t, .color = video_exporter.viridisColor(t) };
        }

        const text_color = svgHudTextColor(d.bg_color_rgb);
        const card = self.snapshotHudFields();
        const hud = try svg_frames.svgInfoHudAlloc(
            arena,
            .{ .show_hud = true, .hud = hud_opts },
            d.bg_color_rgb,
            card.dataset_label,
            self.layers.global_step,
            self.timelineTotal(),
            card.step_time,
            card.step_time_float32,
            card.step_time_missing,
        );

        const w: f32 = @floatFromInt(width);
        const h: f32 = @floatFromInt(height);
        const res = try svg_writer.encodeSvgAlloc(self.gpa, .{
            .primitives = if (used == .vector) primitives else &.{},
            .raster_rgba = if (used == .hybrid) rgba else null,
            .hud = hud,
        }, .{
            .width = width,
            .height = height,
            .mode = if (used == .hybrid) .hybrid else .auto,
            .max_vector_primitives = limit,
            .background = svgColorFromRgb(d.bg_color_rgb),
            .colorbar = if (hud_opts.colorbar) .{
                .x = w - 72.0,
                .y = h * 0.2,
                .width = 14.0,
                .height = h * 0.6,
                .stops = &stops,
                .min_value = finiteF32(range.min),
                .max_value = finiteF32(range.max),
                .text_color = text_color,
            } else null,
        });
        // `SvgResult.deinit` only frees `bytes`; hand them to the caller.
        return res.bytes;
    }

    fn effectiveBounds(self: *const McpServer) soa.BoundingBox {
        if (self.mesh_bbox.isValid()) return self.mesh_bbox;
        return .{
            .min = .{ -1.0, -1.0, -1.0 },
            .max = .{ 1.0, 1.0, 1.0 },
        };
    }

    fn writeCameraJson(self: *const McpServer, jw: *std.json.Stringify) !void {
        try jw.beginObject();
        try jw.objectField("yaw_deg");
        try jw.write(finiteF32(std.math.radiansToDegrees(self.cam.yaw_rad)));
        try jw.objectField("pitch_deg");
        try jw.write(finiteF32(std.math.radiansToDegrees(self.cam.pitch_rad)));
        try jw.objectField("distance");
        try jw.write(finiteF32(self.cam.distance));
        try jw.objectField("fov_y_deg");
        try jw.write(finiteF32(std.math.radiansToDegrees(self.cam.fov_y_rad)));
        try jw.objectField("target");
        try jw.write([3]f32{
            finiteF32(self.cam.target[0]),
            finiteF32(self.cam.target[1]),
            finiteF32(self.cam.target[2]),
        });
        try jw.endObject();
    }
};

/// Runs the blocking line-delimited JSON-RPC 2.0 MCP server on `stdin`/`stdout`.
/// Never prints diagnostic logs to `stdout`.
pub fn runStdio(
    io: std.Io,
    gpa: std.mem.Allocator,
    font_bytes: []const u8,
    prefer_software: bool,
    ffmpeg: ffmpeg_locator.Resolved,
) !void {
    var server = McpServer.init(io, gpa, font_bytes, prefer_software);
    server.ffmpeg_candidates = ffmpeg.candidates;
    server.ffmpeg_path_missing = ffmpeg.path_missing;
    defer server.deinit();

    var stdin_buf: [64 * 1024]u8 = undefined;
    var stdin_fr: std.Io.File.Reader = .init(.stdin(), io, &stdin_buf);
    const reader = &stdin_fr.interface;

    var stdout_buf: [64 * 1024]u8 = undefined;
    var stdout_fw: std.Io.File.Writer = .init(.stdout(), io, &stdout_buf);
    const out_w = &stdout_fw.interface;

    serveLines(&server, gpa, reader, out_w, max_line_bytes) catch |err| switch (err) {
        error.InputReadFailed => return stdin_fr.err orelse error.ReadFailed,
        else => |e| return e,
    };
}

/// The read-dispatch-write loop of `runStdio` over any reader and writer:
/// one JSON-RPC message per line, a line longer than `line_limit` bytes gets
/// an "invalid request" error and is skipped, and the loop ends at the end of
/// the input. Returns `error.InputReadFailed` when the reader fails, so a
/// caller can tell it from an error that `handleLine` returns.
fn serveLines(
    server: *McpServer,
    gpa: std.mem.Allocator,
    reader: *std.Io.Reader,
    out_w: *std.Io.Writer,
    line_limit: usize,
) !void {
    var line_acc: std.Io.Writer.Allocating = .init(gpa);
    defer line_acc.deinit();

    while (true) {
        line_acc.clearRetainingCapacity();

        const streamed = reader.streamDelimiterLimit(
            &line_acc.writer,
            '\n',
            .limited(line_limit),
        ) catch |err| switch (err) {
            error.StreamTooLong => {
                _ = reader.discardDelimiterInclusive('\n') catch {};
                try writeJsonRpcError(out_w, .null, JsonRpcErrorCode.invalid_request, "Request line too large");
                try out_w.flush();
                continue;
            },
            error.ReadFailed => return error.InputReadFailed,
            error.WriteFailed => return error.OutOfMemory,
        };

        const at_eof = reader.seek == reader.end;
        if (!at_eof) {
            // Consume the trailing '\n' delimiter.
            _ = reader.takeByte() catch {};
        }

        if (at_eof and streamed == 0) break;

        try server.handleLine(line_acc.written(), out_w);
        try out_w.flush();

        if (at_eof) break;
    }
}

// ---------------------------------------------------------------------------
// JSON-RPC 2.0 protocol & schema helpers
// ---------------------------------------------------------------------------

fn handleInitialize(out_w: *std.Io.Writer, id_val: std.json.Value) !void {
    var jw: std.json.Stringify = .{ .writer = out_w };
    try jw.beginObject();
    try jw.objectField("jsonrpc");
    try jw.write("2.0");
    try jw.objectField("id");
    try writeJsonValue(&jw, id_val);
    try jw.objectField("result");
    try jw.beginObject();
    try jw.objectField("protocolVersion");
    try jw.write(protocol_version);
    try jw.objectField("capabilities");
    try jw.beginObject();
    try jw.objectField("tools");
    try jw.beginObject();
    try jw.objectField("listChanged");
    try jw.write(false);
    try jw.endObject();
    try jw.endObject();
    try jw.objectField("serverInfo");
    try jw.beginObject();
    try jw.objectField("name");
    try jw.write(server_name);
    try jw.objectField("version");
    try jw.write(server_version);
    try jw.endObject();
    try jw.endObject();
    try jw.endObject();
    try out_w.writeByte('\n');
}

fn handlePing(out_w: *std.Io.Writer, id_val: std.json.Value) !void {
    var jw: std.json.Stringify = .{ .writer = out_w };
    try jw.beginObject();
    try jw.objectField("jsonrpc");
    try jw.write("2.0");
    try jw.objectField("id");
    try writeJsonValue(&jw, id_val);
    try jw.objectField("result");
    try jw.beginObject();
    try jw.endObject();
    try jw.endObject();
    try out_w.writeByte('\n');
}

fn handleToolsList(out_w: *std.Io.Writer, id_val: std.json.Value) !void {
    var jw: std.json.Stringify = .{ .writer = out_w };
    try jw.beginObject();
    try jw.objectField("jsonrpc");
    try jw.write("2.0");
    try jw.objectField("id");
    try writeJsonValue(&jw, id_val);
    try jw.objectField("result");
    try jw.beginObject();
    try jw.objectField("tools");
    try jw.beginArray();

    // 1. zvr_load_dataset
    try writeToolDef(&jw, "zvr_load_dataset", "Load a VTK (.vtk/.vtu/.vtp/.vti/.vts/.vtr) or CSV file, directory sequence, .pvd collection, or .zip archive; reports scalar fields, time variables, and the recommended representation.",
        \\{"type":"object","properties":{"path":{"type":"string","description":"Path to dataset file, directory, .pvd, .zip, .tar, .tar.gz/.tgz archive, or single .gz file."},"paths":{"type":"array","items":{"type":"string"},"minItems":1,"description":"Several files loaded as one natural-sorted timeseries (base layer 0); used instead of path."},"time_variable":{"type":"string","description":"Time variable to activate (e.g. TimeValue, timestep, t, sequence_index)."}}}
    );

    // 2. zvr_inspect_dataset
    try writeToolDef(&jw, "zvr_inspect_dataset", "Inspect point/cell counts, time values on the active time variable, all scalar field min/max, topology (triangles/lines/points), and centroids for a step or all steps.",
        \\{"type":"object","properties":{"all_steps":{"type":"boolean","description":"Inspect every timestep in the loaded dataset."},"step":{"type":"integer","minimum":0,"description":"0-based timestep index to inspect."}}}
    );

    // 3. zvr_set_camera
    try writeToolDef(&jw, "zvr_set_camera", "Adjust camera preset, orbit angles, zoom factor, or look-at target.",
        \\{"type":"object","properties":{"preset":{"type":"string","enum":["isometric","front","top","side","fit"]},"yaw_deg":{"type":"number"},"pitch_deg":{"type":"number"},"zoom":{"type":"number","exclusiveMinimum":0},"target":{"type":"array","items":{"type":"number"},"minItems":3,"maxItems":3}}}
    );

    // 4. zvr_set_slice
    try writeToolDef(&jw, "zvr_set_slice", "Enable or configure axis-aligned plane slicing on the active dataset.",
        \\{"type":"object","properties":{"enabled":{"type":"boolean"},"axis":{"type":"string","enum":["x","y","z"]},"normalized_pos":{"type":"number","minimum":0.0,"maximum":1.0}},"required":["enabled"]}
    );

    // 5. zvr_set_timestep
    try writeToolDef(&jw, "zvr_set_timestep", "Switch active dataset timestep index.",
        \\{"type":"object","properties":{"step":{"type":"integer","minimum":0}},"required":["step"]}
    );

    // 6. zvr_set_display
    try writeToolDef(&jw, "zvr_set_display", "Change representation, coloring scalar, theme, background, point size, or line width.",
        \\{"type":"object","properties":{"representation":{"type":"string","enum":["auto","surface","wireframe","points"]},"scalar":{"type":"string","description":"name, point:name, or cell:name; empty string or none restores the default coloring."},"theme":{"type":"string","enum":["dark","light"]},"background":{"type":"string","description":"theme|dark|light|black|white or #RRGGBB."},"point_size":{"type":"number","minimum":1,"maximum":32},"line_width":{"type":"number","minimum":1,"maximum":8},"grid_floor":{"type":"boolean","description":"Draw a grid floor under the visible layers."},"bounding_box":{"type":"boolean","description":"Draw the bounding box of the visible layers."}}}
    );

    // 7. zvr_set_time_variable
    try writeToolDef(&jw, "zvr_set_time_variable", "Select the time variable source (TimeValue, timestep, a CSV column, or sequence_index).",
        \\{"type":"object","properties":{"time_variable":{"type":"string"}},"required":["time_variable"]}
    );

    // 8. zvr_render_snapshot
    try writeToolDef(&jw, "zvr_render_snapshot", "Render an offscreen Vulkan snapshot as Base64 PNG, JPG, or SVG with optional HUD and disk save.",
        \\{"type":"object","properties":{"width":{"type":"integer","minimum":64,"maximum":7680},"height":{"type":"integer","minimum":64,"maximum":4320},"save_path":{"type":"string"},"format":{"type":"string","enum":["png","jpg","svg"]},"png_compression":{"type":"string","enum":["store","fast","default","best"]},"jpg_quality":{"type":"integer","minimum":1,"maximum":100},"show_hud":{"type":"boolean"},"show_colorbar":{"type":"boolean"},"show_gizmo":{"type":"boolean"},"show_info":{"type":"boolean"}}}
    );

    // 9. zvr_export_media
    try writeToolDef(&jw, "zvr_export_media", "Export a snapshot, timeseries, turntable, or slice-sweep to PNG/JPG/PPM/SVG, APNG/GIF/Animated SVG/PNG sequence, or MP4/WebM/MKV via ffmpeg.",
        \\{"type":"object","properties":{"output_path":{"type":"string"},"format":{"type":"string","enum":["png","jpg","ppm","svg","apng","gif","animated_svg","png_sequence","mp4","webm","mkv"]},"mode":{"type":"string","enum":["snapshot","timeseries","turntable","slice-sweep"]},"width":{"type":"integer","minimum":64,"maximum":7680},"height":{"type":"integer","minimum":64,"maximum":4320},"fps":{"type":"integer","minimum":1,"maximum":120},"frames":{"type":"integer","minimum":1},"png_compression":{"type":"string","enum":["store","fast","default","best"]},"jpg_quality":{"type":"integer","minimum":1,"maximum":100},"svg_mode":{"type":"string","enum":["auto","vector","hybrid"]},"codec":{"type":"string","enum":["h264","h265","vp9","av1"]},"crf":{"type":"integer","minimum":0,"maximum":63},"encoder_preset":{"type":"string","enum":["fast","medium","slow"]},"loop":{"type":"integer","minimum":0,"maximum":65535},"ffmpeg_fallback":{"type":"string","enum":["fail","png_sequence","png-seq"]},"show_hud":{"type":"boolean"},"show_colorbar":{"type":"boolean"},"show_gizmo":{"type":"boolean"},"show_info":{"type":"boolean"}},"required":["output_path"]}
    );

    // 10. zvr_add_layer
    try writeToolDef(&jw, "zvr_add_layer", "Overlay another dataset (single file, folder, .zip, .tar/.tar.gz, or several sequential paths) as a new layer while keeping the existing layers; all layers share the camera and timeline.",
        \\{"type":"object","properties":{"path":{"type":"string"},"paths":{"type":"array","items":{"type":"string"},"minItems":1},"name":{"type":"string"},"representation":{"type":"string","enum":["auto","surface","wireframe","points"]},"scalar":{"type":"string","description":"name, point:name, or cell:name; empty string or none keeps the default coloring."},"visible":{"type":"boolean"}}}
    );

    // 11. zvr_configure_layer
    try writeToolDef(&jw, "zvr_configure_layer", "Show or hide a layer, change its representation, coloring scalar, opacity, color mode, tint, or 3D offset, make it the active layer, or remove it; without layer_id, returns every layer.",
        \\{"type":"object","properties":{"layer_id":{"type":"integer","minimum":0},"action":{"type":"string","enum":["update","remove","set_active"]},"visible":{"type":"boolean"},"representation":{"type":"string","enum":["auto","surface","wireframe","points"]},"scalar":{"type":"string","description":"name, point:name, or cell:name; empty string or none restores the default coloring."},"opacity":{"type":"number","description":"Layer opacity, clamped to [0.05, 1.0]."},"color_mode":{"type":"string","enum":["scalar","tint"]},"tint_rgb":{"type":"array","items":{"type":"number","minimum":0,"maximum":1},"minItems":3,"maxItems":3,"description":"Solid tint [r, g, b] in [0, 1] used by color_mode tint."},"offset":{"type":"array","items":{"type":"number"},"minItems":3,"maxItems":3,"description":"World-space translation [dx, dy, dz]."}}}
    );

    // 12. zvr_configure_comparison
    try writeToolDef(&jw, "zvr_configure_comparison", "Configure multi-simulation comparison: overlay or synchronized side-by-side layout, unified or per-layer color scale, timeline synchronization mode (step_index or time_value), the comparison stats HUD, and automatic +X spacing or reset of layer offsets.",
        \\{"type":"object","properties":{"layout":{"type":"string","enum":["overlay","side-by-side"]},"color_scale":{"type":"string","enum":["unified","per-layer"]},"time_sync":{"type":"string","enum":["step_index","time_value","step","time"]},"show_compare_hud":{"type":"boolean"},"auto_space_x":{"type":"boolean"},"reset_offsets":{"type":"boolean"}}}
    );

    try jw.endArray();
    try jw.endObject();
    try jw.endObject();
    try out_w.writeByte('\n');
}

fn writeToolDef(
    jw: *std.json.Stringify,
    name: []const u8,
    description: []const u8,
    raw_schema_json: []const u8,
) !void {
    try jw.beginObject();
    try jw.objectField("name");
    try jw.write(name);
    try jw.objectField("description");
    try jw.write(description);
    try jw.objectField("inputSchema");
    try jw.beginWriteRaw();
    try jw.writer.writeAll(raw_schema_json);
    jw.endWriteRaw();
    try jw.endObject();
}

fn writeToolTextResult(out_w: *std.Io.Writer, id_val: std.json.Value, text: []const u8) !void {
    var jw: std.json.Stringify = .{ .writer = out_w };
    try jw.beginObject();
    try jw.objectField("jsonrpc");
    try jw.write("2.0");
    try jw.objectField("id");
    try writeJsonValue(&jw, id_val);
    try jw.objectField("result");
    try jw.beginObject();
    try jw.objectField("content");
    try jw.beginArray();
    try jw.beginObject();
    try jw.objectField("type");
    try jw.write("text");
    try jw.objectField("text");
    try jw.write(text);
    try jw.endObject();
    try jw.endArray();
    try jw.endObject();
    try jw.endObject();
    try out_w.writeByte('\n');
}

fn writeToolError(
    out_w: *std.Io.Writer,
    id_val: std.json.Value,
    comptime fmt: []const u8,
    args: anytype,
) !void {
    var msg_buf: [512]u8 = undefined;
    const msg = std.fmt.bufPrint(&msg_buf, fmt, args) catch "Tool execution failed";
    try writeToolErrorText(out_w, id_val, msg);
}

/// Writes the `zvr_export_media` tool error for a video that ffmpeg could not
/// write under `ffmpeg_fallback = .fail` (`contracts/cli-and-mcp.md` 3.1) and
/// returns true; false when `err` is not one of the three ffmpeg errors. The
/// sentence carries paths, so it is built in `arena`, not in `writeToolError`'s buffer.
fn writeFfmpegFailure(
    arena: std.mem.Allocator,
    out_w: *std.Io.Writer,
    id_val: std.json.Value,
    err: anyerror,
    cfg: video_exporter.ExportConfig,
    format: video_exporter.ExportFormat,
    output_path: []const u8,
) !bool {
    var reason_buf: [64]u8 = undefined;
    const codec = video_exporter.resolveVideoCodec(format, cfg.video_codec) catch null;
    const reason = tool_options.ffmpegFailureReason(&reason_buf, err, codec) orelse return false;
    const frames_dir = try video_exporter.resolveSequenceDirAlloc(arena, output_path);
    var msg: std.Io.Writer.Allocating = .init(arena);
    try msg.writer.print("zvr_export_media failed: {s}. tried ffmpeg: ", .{reason});
    try tool_options.writeTriedFfmpeg(&msg.writer, cfg.ffmpeg_candidates, cfg.ffmpeg_path_missing);
    try msg.writer.print(". Set ffmpeg_fallback to \"png_sequence\" to write a PNG sequence ({s}) instead.", .{frames_dir});
    try writeToolErrorText(out_w, id_val, msg.written());
    return true;
}

/// Writes the tool error `<tool> failed: <sentence>` when `failure` recorded the
/// write that failed with `err` (FR-009; the sentence carries a path, so it may be
/// longer than `writeToolError` holds). Otherwise returns `err` for the caller's
/// usual `<tool> failed: <error>`.
fn writeWriteFailure(
    out_w: *std.Io.Writer,
    id_val: std.json.Value,
    tool: []const u8,
    err: anyerror,
    failure: *const video_exporter.WriteFailure,
) !void {
    var sentence_buf: [video_exporter.write_failure_buf_len]u8 = undefined;
    // The sentence is shared with the GUI: without its marks here (023 FR-015).
    const sentence = video_exporter.formatWriteFailureText(&sentence_buf, err, failure) orelse return err;
    writeToolFailedSentence(out_w, id_val, tool, sentence) catch |e| switch (e) {
        error.MessageTooLong => return err,
        else => return e,
    };
}

/// Writes the tool error `<tool> failed: <sentence>` (`contracts/cli-and-mcp.md`
/// 3.3). `error.MessageTooLong` when it does not fit, so each caller keeps its
/// own fallback.
fn writeToolFailedSentence(out_w: *std.Io.Writer, id_val: std.json.Value, tool: []const u8, sentence: []const u8) !void {
    // The longest sentence (`unknown_extension_buf_len`) and room for `<tool> failed: `.
    var msg_buf: [video_exporter.unknown_extension_buf_len + 512]u8 = undefined;
    const msg = std.fmt.bufPrint(&msg_buf, "{s} failed: {s}", .{ tool, sentence }) catch return error.MessageTooLong;
    try writeToolErrorText(out_w, id_val, msg);
}

/// Writes `bytes` to `path` for `zvr_render_snapshot`, creating the parent folder
/// first (FR-010). The folder, the open, or the write that fails is recorded in
/// `failure` (`data-model.md` 3.2).
/// 026: the image is written under a temporary name next to `path` and
/// renamed on success; a failed write leaves no partial file, keeps a file of
/// the same name, and names `path` in `failure`.
fn writeSnapshotFile(io: std.Io, gpa: std.mem.Allocator, path: []const u8, bytes: []const u8, failure: *video_exporter.WriteFailure) !void {
    const cwd = std.Io.Dir.cwd();
    if (std.fs.path.dirname(path)) |parent| {
        cwd.createDirPath(io, parent) catch |err| return video_exporter.recordedWriteError(failure, parent, err);
    }
    var stage = try staged_output.Staged.begin(io, gpa, path, .file, failure);
    defer stage.deinit();
    writeBytesFile(io, stage.path(), bytes, failure) catch |err| {
        stage.discard();
        stage.rewriteFailure(failure);
        return err;
    };
    try stage.commit(failure);
}

fn writeBytesFile(io: std.Io, path: []const u8, bytes: []const u8, failure: *video_exporter.WriteFailure) !void {
    var file = std.Io.Dir.cwd().createFile(io, path, .{ .truncate = true }) catch |err| return video_exporter.recordedWriteError(failure, path, err);
    defer file.close(io);
    file.writeStreamingAll(io, bytes) catch |err| return video_exporter.recordedWriteError(failure, path, err);
}

/// Writes `msg` as a tool error result (`isError: true`).
fn writeToolErrorText(out_w: *std.Io.Writer, id_val: std.json.Value, msg: []const u8) !void {
    var jw: std.json.Stringify = .{ .writer = out_w };
    try jw.beginObject();
    try jw.objectField("jsonrpc");
    try jw.write("2.0");
    try jw.objectField("id");
    try writeJsonValue(&jw, id_val);
    try jw.objectField("result");
    try jw.beginObject();
    try jw.objectField("isError");
    try jw.write(true);
    try jw.objectField("content");
    try jw.beginArray();
    try jw.beginObject();
    try jw.objectField("type");
    try jw.write("text");
    try jw.objectField("text");
    try jw.write(msg);
    try jw.endObject();
    try jw.endArray();
    try jw.endObject();
    try jw.endObject();
    try out_w.writeByte('\n');
}

fn writeJsonRpcError(
    out_w: *std.Io.Writer,
    id_val: std.json.Value,
    code: i32,
    message: []const u8,
) !void {
    var jw: std.json.Stringify = .{ .writer = out_w };
    try jw.beginObject();
    try jw.objectField("jsonrpc");
    try jw.write("2.0");
    try jw.objectField("id");
    try writeJsonValue(&jw, id_val);
    try jw.objectField("error");
    try jw.beginObject();
    try jw.objectField("code");
    try jw.write(code);
    try jw.objectField("message");
    try jw.write(message);
    try jw.endObject();
    try jw.endObject();
    try out_w.writeByte('\n');
}

fn writeJsonValue(jw: *std.json.Stringify, val: std.json.Value) !void {
    switch (val) {
        .null => try jw.write(null),
        .bool => |b| try jw.write(b),
        .integer => |i| try jw.write(i),
        .float => |f| try jw.write(finiteF64(f)),
        .number_string => |s| {
            try jw.beginWriteRaw();
            try jw.writer.writeAll(s);
            jw.endWriteRaw();
        },
        .string => |s| try jw.write(s),
        else => try jw.write(null),
    }
}

fn isValidJsonRpcId(val: std.json.Value) bool {
    return switch (val) {
        .null, .integer, .float, .number_string, .string => true,
        else => false,
    };
}

// ---------------------------------------------------------------------------
// Argument extraction & math helpers
// ---------------------------------------------------------------------------

const ArgError = tool_options.ArgError;

fn getRequiredString(args: std.json.ObjectMap, key: []const u8) ArgError![]const u8 {
    const val = args.get(key) orelse return error.InvalidArgument;
    if (val != .string or val.string.len == 0) return error.InvalidArgument;
    return val.string;
}

const getOptionalString = tool_options.getOptionalString;

fn getRequiredBool(args: std.json.ObjectMap, key: []const u8) ArgError!bool {
    const val = args.get(key) orelse return error.InvalidArgument;
    if (val != .bool) return error.InvalidArgument;
    return val.bool;
}

const getOptionalBool = tool_options.getOptionalBool;
const getOptionalU32 = tool_options.getOptionalU32;

fn getOptionalF32(args: std.json.ObjectMap, key: []const u8) ArgError!?f32 {
    const val = args.get(key) orelse return null;
    return switch (val) {
        .null => null,
        else => try valueToFiniteF32(val),
    };
}

fn getOptionalVec3(args: std.json.ObjectMap, key: []const u8) ArgError!?[3]f32 {
    const val = args.get(key) orelse return null;
    return switch (val) {
        .null => null,
        .array => |arr| blk: {
            if (arr.items.len != 3) return error.InvalidArgument;
            break :blk .{
                try valueToFiniteF32(arr.items[0]),
                try valueToFiniteF32(arr.items[1]),
                try valueToFiniteF32(arr.items[2]),
            };
        },
        else => error.InvalidArgument,
    };
}

fn valueToFiniteF32(val: std.json.Value) ArgError!f32 {
    const f: f32 = switch (val) {
        .integer => |i| @floatFromInt(i),
        .float => |fl| @floatCast(fl),
        else => return error.InvalidArgument,
    };
    if (!std.math.isFinite(f)) return error.InvalidArgument;
    return f;
}

fn parseCameraPreset(s: []const u8) ?camera.CameraPreset {
    if (std.mem.eql(u8, s, "isometric")) return .isometric;
    if (std.mem.eql(u8, s, "front")) return .front;
    if (std.mem.eql(u8, s, "top")) return .top;
    if (std.mem.eql(u8, s, "side")) return .side;
    return null;
}

fn parseAxis(s: []const u8) ?plane_slice.Axis {
    if (std.mem.eql(u8, s, "x") or std.mem.eql(u8, s, "X")) return .x;
    if (std.mem.eql(u8, s, "y") or std.mem.eql(u8, s, "Y")) return .y;
    if (std.mem.eql(u8, s, "z") or std.mem.eql(u8, s, "Z")) return .z;
    return null;
}

fn parseAnimationMode(s: []const u8) ?video_exporter.AnimationMode {
    if (std.mem.eql(u8, s, "snapshot")) return .snapshot;
    if (std.mem.eql(u8, s, "timeseries")) return .timeseries;
    if (std.mem.eql(u8, s, "turntable")) return .turntable;
    if (std.mem.eql(u8, s, "slice-sweep") or std.mem.eql(u8, s, "slice_sweep")) return .slice_sweep;
    return null;
}

// ---------------------------------------------------------------------------
// Display, scalar, time variable & dataset description helpers (shared with the CLI)
// ---------------------------------------------------------------------------

pub const LayerAction = tool_options.LayerAction;
const LayerLoadFailure = tool_options.LayerLoadFailure;
pub const parseComparisonLayout = tool_options.parseComparisonLayout;
pub const comparisonLayoutLabel = tool_options.comparisonLayoutLabel;
pub const parseColorScale = tool_options.parseColorScale;
pub const colorScaleLabel = tool_options.colorScaleLabel;
pub const parseLayerColorMode = tool_options.parseLayerColorMode;
pub const layerColorModeLabel = tool_options.layerColorModeLabel;
const hasCustomLayerComparison = tool_options.hasCustomLayerComparison;
pub const parseLayerAction = tool_options.parseLayerAction;
const isClearScalarSpec = tool_options.isClearScalarSpec;
pub const parseRepresentation = tool_options.parseRepresentation;
pub const parseTheme = tool_options.parseTheme;
pub const BackgroundSpec = tool_options.BackgroundSpec;
pub const parseBackground = tool_options.parseBackground;
pub const applyBackground = tool_options.applyBackground;
pub const backgroundLabel = tool_options.backgroundLabel;
pub const isPointSizeInRange = tool_options.isPointSizeInRange;
pub const isLineWidthInRange = tool_options.isLineWidthInRange;
const svgColorFromRgb = tool_options.svgColorFromRgb;
const svgHudTextColor = tool_options.svgHudTextColor;
const SnapshotFormat = tool_options.SnapshotFormat;
const parseSnapshotFormat = tool_options.parseSnapshotFormat;
pub const legacyDatasetLabel = dataset_summary.legacyDatasetLabel;
pub const xmlDatasetLabel = dataset_summary.xmlDatasetLabel;
pub const sniffLegacyDatasetLabel = dataset_summary.sniffLegacyDatasetLabel;
pub const stepDatasetFormat = dataset_summary.stepDatasetFormat;
pub const writeScalarFieldsJson = dataset_summary.writeScalarFieldsJson;
pub const writeTimeVariableJson = dataset_summary.writeTimeVariableJson;
pub const TopologySummary = dataset_summary.TopologySummary;
pub const computeTopologySummary = dataset_summary.computeTopologySummary;
pub const writeTopologyJson = dataset_summary.writeTopologyJson;
pub const recommendedRepresentation = dataset_summary.recommendedRepresentation;
const parseExportMediaOptions = tool_options.parseExportMediaOptions;
pub const resolveHudOptions = tool_options.resolveHudOptions;
const hudOptionsArg = tool_options.hudOptionsArg;
const pathListArg = tool_options.pathListArg;
const sliceWorldPosition = dataset_summary.sliceWorldPosition;
const computeCentroid = dataset_summary.computeCentroid;
const finiteF32 = dataset_summary.finiteF32;
const finiteF64 = dataset_summary.finiteF64;
const writeJsonTime = dataset_summary.writeJsonTime;
const parseTimeSync = tool_options.parseTimeSync;
const timeSyncLabel = tool_options.timeSyncLabel;
const sanitizeBoundingBox = dataset_summary.sanitizeBoundingBox;

fn runLineAlloc(server: *McpServer, gpa: std.mem.Allocator, line: []const u8) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    try server.handleLine(line, &aw.writer);
    return try aw.toOwnedSlice();
}

const TestZipEntry = struct {
    name: []const u8,
    data: []const u8,
};

fn buildTestStoreZipAlloc(gpa: std.mem.Allocator, entries: []const TestZipEntry) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);

    const CdRec = struct {
        name: []const u8,
        crc: u32,
        size: u32,
        local_off: u32,
    };
    var cds: std.ArrayList(CdRec) = .empty;
    defer cds.deinit(gpa);

    for (entries) |ent| {
        const crc = std.hash.Crc32.hash(ent.data);
        const sz: u32 = @intCast(ent.data.len);
        const local_off: u32 = @intCast(out.items.len);

        var lfh: [30]u8 = @splat(0);
        @memcpy(lfh[0..4], "PK\x03\x04");
        std.mem.writeInt(u16, lfh[4..6], 20, .little);
        std.mem.writeInt(u32, lfh[14..18], crc, .little);
        std.mem.writeInt(u32, lfh[18..22], sz, .little);
        std.mem.writeInt(u32, lfh[22..26], sz, .little);
        std.mem.writeInt(u16, lfh[26..28], @intCast(ent.name.len), .little);
        try out.appendSlice(gpa, &lfh);
        try out.appendSlice(gpa, ent.name);
        try out.appendSlice(gpa, ent.data);

        try cds.append(gpa, .{
            .name = ent.name,
            .crc = crc,
            .size = sz,
            .local_off = local_off,
        });
    }

    const cd_offset: u32 = @intCast(out.items.len);
    for (cds.items) |rec| {
        var cdh: [46]u8 = @splat(0);
        @memcpy(cdh[0..4], "PK\x01\x02");
        std.mem.writeInt(u16, cdh[4..6], 20, .little);
        std.mem.writeInt(u16, cdh[6..8], 20, .little);
        std.mem.writeInt(u32, cdh[16..20], rec.crc, .little);
        std.mem.writeInt(u32, cdh[20..24], rec.size, .little);
        std.mem.writeInt(u32, cdh[24..28], rec.size, .little);
        std.mem.writeInt(u16, cdh[28..30], @intCast(rec.name.len), .little);
        std.mem.writeInt(u32, cdh[42..46], rec.local_off, .little);
        try out.appendSlice(gpa, &cdh);
        try out.appendSlice(gpa, rec.name);
    }

    const cd_size: u32 = @intCast(out.items.len - cd_offset);
    var eocd: [22]u8 = @splat(0);
    @memcpy(eocd[0..4], "PK\x05\x06");
    std.mem.writeInt(u16, eocd[8..10], @intCast(cds.items.len), .little);
    std.mem.writeInt(u16, eocd[10..12], @intCast(cds.items.len), .little);
    std.mem.writeInt(u32, eocd[12..16], cd_size, .little);
    std.mem.writeInt(u32, eocd[16..20], cd_offset, .little);
    try out.appendSlice(gpa, &eocd);

    return try out.toOwnedSlice(gpa);
}

fn tmpSubPath(
    io: std.Io,
    tmp: std.testing.TmpDir,
    sub_path: []const u8,
    buf: []u8,
) ![]const u8 {
    const dir_len = try tmp.dir.realPath(io, buf);
    if (sub_path.len == 0) return buf[0..dir_len];
    const rest = try std.fmt.bufPrint(buf[dir_len..], "{s}{s}", .{
        std.fs.path.sep_str,
        sub_path,
    });
    return buf[0 .. dir_len + rest.len];
}

const sample_vtk_step1 =
    \\# vtk DataFile Version 3.0
    \\step 1 cube
    \\ASCII
    \\DATASET UNSTRUCTURED_GRID
    \\POINTS 4 float
    \\0.0 0.0 0.0
    \\2.0 0.0 0.0
    \\0.0 2.0 0.0
    \\0.0 0.0 2.0
    \\CELLS 1 5
    \\4 0 1 2 3
    \\CELL_TYPES 1
    \\10
    \\POINT_DATA 4
    \\SCALARS temp float 1
    \\LOOKUP_TABLE default
    \\10.0
    \\20.0
    \\30.0
    \\40.0
    \\
;

const sample_csv_step2 =
    \\x,y,z,scalar
    \\0.0,0.0,0.0,5.0
    \\4.0,0.0,0.0,15.0
    \\0.0,4.0,0.0,25.0
    \\
;

const sample_vtk_step10 =
    \\# vtk DataFile Version 3.0
    \\step 10 triangle
    \\ASCII
    \\DATASET POLYDATA
    \\POINTS 3 float
    \\0.0 0.0 1.0
    \\1.0 0.0 1.0
    \\0.0 1.0 1.0
    \\POLYGONS 1 4
    \\3 0 1 2
    \\POINT_DATA 3
    \\SCALARS pressure float 1
    \\LOOKUP_TABLE default
    \\100.0
    \\200.0
    \\300.0
    \\
;

test "McpServer JSON-RPC protocol: initialize, notification, ping, tools/list, and error codes" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var server = McpServer.init(io, gpa, &.{}, true);
    defer server.deinit();

    // 1. initialize
    {
        const resp = try runLineAlloc(&server, gpa, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2024-11-05\"}}");
        defer gpa.free(resp);

        const parsed = try std.json.parseFromSlice(std.json.Value, gpa, resp, .{});
        defer parsed.deinit();
        const obj = parsed.value.object;
        try std.testing.expectEqualStrings("2.0", obj.get("jsonrpc").?.string);
        try std.testing.expectEqual(@as(i64, 1), obj.get("id").?.integer);
        const res = obj.get("result").?.object;
        try std.testing.expectEqualStrings(protocol_version, res.get("protocolVersion").?.string);
        try std.testing.expectEqualStrings("zvr-mcp", res.get("serverInfo").?.object.get("name").?.string);
        try std.testing.expectEqual(false, res.get("capabilities").?.object.get("tools").?.object.get("listChanged").?.bool);
    }

    // 2. notifications/initialized emits zero bytes
    {
        const resp = try runLineAlloc(&server, gpa, "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}");
        defer gpa.free(resp);
        try std.testing.expectEqual(@as(usize, 0), resp.len);
    }

    // 3. ping
    {
        const resp = try runLineAlloc(&server, gpa, "{\"jsonrpc\":\"2.0\",\"id\":\"ping-1\",\"method\":\"ping\"}");
        defer gpa.free(resp);

        const parsed = try std.json.parseFromSlice(std.json.Value, gpa, resp, .{});
        defer parsed.deinit();
        try std.testing.expectEqualStrings("ping-1", parsed.value.object.get("id").?.string);
        try std.testing.expect(parsed.value.object.get("result").? == .object);
    }

    // 4. tools/list returns all 12 tools in contract order
    {
        const resp = try runLineAlloc(&server, gpa, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}");
        defer gpa.free(resp);

        const parsed = try std.json.parseFromSlice(std.json.Value, gpa, resp, .{});
        defer parsed.deinit();
        const tools = parsed.value.object.get("result").?.object.get("tools").?.array.items;
        try std.testing.expectEqual(@as(usize, 12), tools.len);

        const expected_names = [_][]const u8{
            "zvr_load_dataset",
            "zvr_inspect_dataset",
            "zvr_set_camera",
            "zvr_set_slice",
            "zvr_set_timestep",
            "zvr_set_display",
            "zvr_set_time_variable",
            "zvr_render_snapshot",
            "zvr_export_media",
            "zvr_add_layer",
            "zvr_configure_layer",
            "zvr_configure_comparison",
        };
        for (expected_names, 0..) |ename, i| {
            try std.testing.expectEqualStrings(ename, tools[i].object.get("name").?.string);
            try std.testing.expect(tools[i].object.get("inputSchema").? == .object);
        }
    }

    // 4b. The old `p3_*` names are not accepted (014 FR-007): an unknown tool.
    {
        const resp = try runLineAlloc(&server, gpa, "{\"jsonrpc\":\"2.0\",\"id\":20,\"method\":\"tools/call\",\"params\":{\"name\":\"p3_inspect_dataset\",\"arguments\":{}}}");
        defer gpa.free(resp);
        const parsed = try std.json.parseFromSlice(std.json.Value, gpa, resp, .{});
        defer parsed.deinit();
        try std.testing.expectEqualStrings("Unknown tool", parsed.value.object.get("error").?.object.get("message").?.string);
    }

    // 5. Malformed JSON -> -32700 Parse error
    {
        const resp = try runLineAlloc(&server, gpa, "{not valid json");
        defer gpa.free(resp);
        const parsed = try std.json.parseFromSlice(std.json.Value, gpa, resp, .{});
        defer parsed.deinit();
        try std.testing.expectEqual(@as(i64, -32700), parsed.value.object.get("error").?.object.get("code").?.integer);
    }

    // 6. Invalid Request -> -32600
    {
        const resp = try runLineAlloc(&server, gpa, "{\"jsonrpc\":\"1.0\",\"id\":3,\"method\":\"ping\"}");
        defer gpa.free(resp);
        const parsed = try std.json.parseFromSlice(std.json.Value, gpa, resp, .{});
        defer parsed.deinit();
        try std.testing.expectEqual(@as(i64, -32600), parsed.value.object.get("error").?.object.get("code").?.integer);
        try std.testing.expectEqual(@as(i64, 3), parsed.value.object.get("id").?.integer);
    }

    // 7. Unknown method -> -32601
    {
        const resp = try runLineAlloc(&server, gpa, "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"nonexistent/method\"}");
        defer gpa.free(resp);
        const parsed = try std.json.parseFromSlice(std.json.Value, gpa, resp, .{});
        defer parsed.deinit();
        try std.testing.expectEqual(@as(i64, -32601), parsed.value.object.get("error").?.object.get("code").?.integer);
    }

    // 8. Missing tool name in tools/call -> -32602
    {
        const resp = try runLineAlloc(&server, gpa, "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"tools/call\",\"params\":{}}");
        defer gpa.free(resp);
        const parsed = try std.json.parseFromSlice(std.json.Value, gpa, resp, .{});
        defer parsed.deinit();
        try std.testing.expectEqual(@as(i64, -32602), parsed.value.object.get("error").?.object.get("code").?.integer);
    }
}

test "McpServer dataset load, inspect, camera, slice, and timestep tools on in-memory ZIP" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const zip_bytes = try buildTestStoreZipAlloc(gpa, &.{
        .{ .name = "step_10.vtk", .data = sample_vtk_step10 },
        .{ .name = "step_2.csv", .data = sample_csv_step2 },
        .{ .name = "step_1.vtk", .data = sample_vtk_step1 },
    });
    defer gpa.free(zip_bytes);

    try tmp.dir.writeFile(io, .{ .sub_path = "sim.zip", .data = zip_bytes });
    var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const zip_path = try tmpSubPath(io, tmp, "sim.zip", &path_buf);

    var server = McpServer.init(io, gpa, &.{}, true);
    defer server.deinit();

    // Calling inspect before load returns isError: true cleanly.
    {
        const resp = try runLineAlloc(&server, gpa, "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"tools/call\",\"params\":{\"name\":\"zvr_inspect_dataset\",\"arguments\":{}}}");
        defer gpa.free(resp);
        const parsed = try std.json.parseFromSlice(std.json.Value, gpa, resp, .{});
        defer parsed.deinit();
        try std.testing.expect(parsed.value.object.get("result").?.object.get("isError").?.bool);
    }

    // 1. zvr_load_dataset on ZIP
    {
        var req_aw: std.Io.Writer.Allocating = .init(gpa);
        defer req_aw.deinit();
        var rjw: std.json.Stringify = .{ .writer = &req_aw.writer };
        try rjw.beginObject();
        try rjw.objectField("jsonrpc");
        try rjw.write("2.0");
        try rjw.objectField("id");
        try rjw.write(11);
        try rjw.objectField("method");
        try rjw.write("tools/call");
        try rjw.objectField("params");
        try rjw.beginObject();
        try rjw.objectField("name");
        try rjw.write("zvr_load_dataset");
        try rjw.objectField("arguments");
        try rjw.beginObject();
        try rjw.objectField("path");
        try rjw.write(zip_path);
        try rjw.endObject();
        try rjw.endObject();
        try rjw.endObject();

        const resp = try runLineAlloc(&server, gpa, req_aw.written());
        defer gpa.free(resp);

        const parsed = try std.json.parseFromSlice(std.json.Value, gpa, resp, .{});
        defer parsed.deinit();
        const text = parsed.value.object.get("result").?.object.get("content").?.array.items[0].object.get("text").?.string;
        const summary = try std.json.parseFromSlice(std.json.Value, gpa, text, .{});
        defer summary.deinit();

        const s = summary.value.object;
        try std.testing.expectEqualStrings("zip_archive", s.get("source_kind").?.string);
        try std.testing.expectEqual(@as(i64, 3), s.get("total_steps").?.integer);
        try std.testing.expectEqual(@as(i64, 4), s.get("points").?.integer);
        try std.testing.expectEqual(@as(i64, 1), s.get("cells").?.integer);
    }

    // 2. zvr_inspect_dataset all_steps = true verifies natural sort order step_1 -> step_2 -> step_10
    {
        const resp = try runLineAlloc(&server, gpa, "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"tools/call\",\"params\":{\"name\":\"zvr_inspect_dataset\",\"arguments\":{\"all_steps\":true}}}");
        defer gpa.free(resp);

        const parsed = try std.json.parseFromSlice(std.json.Value, gpa, resp, .{});
        defer parsed.deinit();
        const text = parsed.value.object.get("result").?.object.get("content").?.array.items[0].object.get("text").?.string;
        const info = try std.json.parseFromSlice(std.json.Value, gpa, text, .{});
        defer info.deinit();

        const steps = info.value.object.get("steps").?.array.items;
        try std.testing.expectEqual(@as(usize, 3), steps.len);
        try std.testing.expectEqualStrings("step_1.vtk", steps[0].object.get("label").?.string);
        try std.testing.expectEqualStrings("step_2.csv", steps[1].object.get("label").?.string);
        try std.testing.expectEqualStrings("step_10.vtk", steps[2].object.get("label").?.string);
        try std.testing.expectEqual(@as(i64, 3), steps[2].object.get("points").?.integer);
    }

    // 3. zvr_set_camera
    {
        const resp = try runLineAlloc(&server, gpa, "{\"jsonrpc\":\"2.0\",\"id\":13,\"method\":\"tools/call\",\"params\":{\"name\":\"zvr_set_camera\",\"arguments\":{\"preset\":\"front\",\"yaw_deg\":45.0,\"pitch_deg\":20.0,\"zoom\":2.0}}}");
        defer gpa.free(resp);

        const parsed = try std.json.parseFromSlice(std.json.Value, gpa, resp, .{});
        defer parsed.deinit();
        const text = parsed.value.object.get("result").?.object.get("content").?.array.items[0].object.get("text").?.string;
        const cam_json = try std.json.parseFromSlice(std.json.Value, gpa, text, .{});
        defer cam_json.deinit();
        const yaw_val = switch (cam_json.value.object.get("yaw_deg").?) {
            .float => |f| f,
            .integer => |n| @as(f64, @floatFromInt(n)),
            else => return error.TestUnexpectedResult,
        };
        const pitch_val = switch (cam_json.value.object.get("pitch_deg").?) {
            .float => |f| f,
            .integer => |n| @as(f64, @floatFromInt(n)),
            else => return error.TestUnexpectedResult,
        };
        try std.testing.expectApproxEqAbs(@as(f64, 45.0), yaw_val, 1e-3);
        try std.testing.expectApproxEqAbs(@as(f64, 20.0), pitch_val, 1e-3);
    }

    // 4. zvr_set_slice on tetrahedron at z = 0.25 -> non-zero intersection points
    {
        const resp = try runLineAlloc(&server, gpa, "{\"jsonrpc\":\"2.0\",\"id\":14,\"method\":\"tools/call\",\"params\":{\"name\":\"zvr_set_slice\",\"arguments\":{\"enabled\":true,\"axis\":\"z\",\"normalized_pos\":0.25}}}");
        defer gpa.free(resp);

        const parsed = try std.json.parseFromSlice(std.json.Value, gpa, resp, .{});
        defer parsed.deinit();
        const text = parsed.value.object.get("result").?.object.get("content").?.array.items[0].object.get("text").?.string;
        const slice_json = try std.json.parseFromSlice(std.json.Value, gpa, text, .{});
        defer slice_json.deinit();
        try std.testing.expect(slice_json.value.object.get("enabled").?.bool);
        try std.testing.expectEqualStrings("z", slice_json.value.object.get("axis").?.string);
        try std.testing.expect(slice_json.value.object.get("slice_vertices").?.integer > 0);
    }

    // 5. zvr_set_timestep to step 2 (step_10.vtk) + out-of-range check
    {
        const resp = try runLineAlloc(&server, gpa, "{\"jsonrpc\":\"2.0\",\"id\":15,\"method\":\"tools/call\",\"params\":{\"name\":\"zvr_set_timestep\",\"arguments\":{\"step\":2}}}");
        defer gpa.free(resp);

        const parsed = try std.json.parseFromSlice(std.json.Value, gpa, resp, .{});
        defer parsed.deinit();
        const text = parsed.value.object.get("result").?.object.get("content").?.array.items[0].object.get("text").?.string;
        const step_json = try std.json.parseFromSlice(std.json.Value, gpa, text, .{});
        defer step_json.deinit();
        try std.testing.expectEqual(@as(i64, 2), step_json.value.object.get("step").?.integer);
        try std.testing.expectEqualStrings("step_10.vtk", step_json.value.object.get("label").?.string);

        const err_resp = try runLineAlloc(&server, gpa, "{\"jsonrpc\":\"2.0\",\"id\":16,\"method\":\"tools/call\",\"params\":{\"name\":\"zvr_set_timestep\",\"arguments\":{\"step\":99}}}");
        defer gpa.free(err_resp);
        const err_parsed = try std.json.parseFromSlice(std.json.Value, gpa, err_resp, .{});
        defer err_parsed.deinit();
        try std.testing.expect(err_parsed.value.object.get("result").?.object.get("isError").?.bool);
    }
}

test "McpServer zvr_render_snapshot and zvr_export_media produce valid PNGs with 0 validation errors" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var font_mf = try MappedFile.open(io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer font_mf.close();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const zip_bytes = try buildTestStoreZipAlloc(gpa, &.{
        .{ .name = "step_1.vtk", .data = sample_vtk_step1 },
        .{ .name = "step_10.vtk", .data = sample_vtk_step10 },
    });
    defer gpa.free(zip_bytes);

    try tmp.dir.writeFile(io, .{ .sub_path = "render_test.zip", .data = zip_bytes });
    var zip_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const zip_path = try tmpSubPath(io, tmp, "render_test.zip", &zip_buf);

    var snap_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const snap_path = try tmpSubPath(io, tmp, "snapshot.png", &snap_buf);

    try tmp.dir.createDir(io, "export_seq", .default_dir);
    var export_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const export_dir = try tmpSubPath(io, tmp, "export_seq", &export_buf);

    var server = McpServer.init(io, gpa, font_mf.data, true);
    defer server.deinit();

    // Load dataset.
    {
        var req_aw: std.Io.Writer.Allocating = .init(gpa);
        defer req_aw.deinit();
        var rjw: std.json.Stringify = .{ .writer = &req_aw.writer };
        try rjw.beginObject();
        try rjw.objectField("jsonrpc");
        try rjw.write("2.0");
        try rjw.objectField("id");
        try rjw.write(1);
        try rjw.objectField("method");
        try rjw.write("tools/call");
        try rjw.objectField("params");
        try rjw.beginObject();
        try rjw.objectField("name");
        try rjw.write("zvr_load_dataset");
        try rjw.objectField("arguments");
        try rjw.beginObject();
        try rjw.objectField("path");
        try rjw.write(zip_path);
        try rjw.endObject();
        try rjw.endObject();
        try rjw.endObject();

        const resp = try runLineAlloc(&server, gpa, req_aw.written());
        defer gpa.free(resp);
    }

    // Render snapshot with HUD and save_path.
    {
        var req_aw: std.Io.Writer.Allocating = .init(gpa);
        defer req_aw.deinit();
        var rjw: std.json.Stringify = .{ .writer = &req_aw.writer };
        try rjw.beginObject();
        try rjw.objectField("jsonrpc");
        try rjw.write("2.0");
        try rjw.objectField("id");
        try rjw.write(2);
        try rjw.objectField("method");
        try rjw.write("tools/call");
        try rjw.objectField("params");
        try rjw.beginObject();
        try rjw.objectField("name");
        try rjw.write("zvr_render_snapshot");
        try rjw.objectField("arguments");
        try rjw.beginObject();
        try rjw.objectField("width");
        try rjw.write(160);
        try rjw.objectField("height");
        try rjw.write(120);
        try rjw.objectField("show_hud");
        try rjw.write(true);
        try rjw.objectField("save_path");
        try rjw.write(snap_path);
        try rjw.endObject();
        try rjw.endObject();
        try rjw.endObject();

        const resp = try runLineAlloc(&server, gpa, req_aw.written());
        defer gpa.free(resp);

        const parsed = try std.json.parseFromSlice(std.json.Value, gpa, resp, .{});
        defer parsed.deinit();

        const content = parsed.value.object.get("result").?.object.get("content").?.array.items;
        try std.testing.expectEqual(@as(usize, 2), content.len);

        const img_item = content[0].object;
        try std.testing.expectEqualStrings("image", img_item.get("type").?.string);
        try std.testing.expectEqualStrings("image/png", img_item.get("mimeType").?.string);

        const b64 = img_item.get("data").?.string;
        const dec_len = try std.base64.standard.Decoder.calcSizeForSlice(b64);
        const png_bytes = try gpa.alloc(u8, dec_len);
        defer gpa.free(png_bytes);
        try std.base64.standard.Decoder.decode(png_bytes, b64);

        try std.testing.expect(png_bytes.len > 24);
        try std.testing.expectEqualSlices(u8, "\x89PNG\r\n\x1a\n", png_bytes[0..8]);

        const text_item = content[1].object;
        try std.testing.expectEqualStrings("text", text_item.get("type").?.string);
        const summary = try std.json.parseFromSlice(std.json.Value, gpa, text_item.get("text").?.string, .{});
        defer summary.deinit();
        try std.testing.expectEqual(@as(i64, 0), summary.value.object.get("validation_errors").?.integer);

        var disk_mf = try MappedFile.open(io, snap_path);
        defer disk_mf.close();
        try std.testing.expectEqualSlices(u8, png_bytes, disk_mf.data);
    }

    // Export media turntable PNG sequence.
    {
        var req_aw: std.Io.Writer.Allocating = .init(gpa);
        defer req_aw.deinit();
        var rjw: std.json.Stringify = .{ .writer = &req_aw.writer };
        try rjw.beginObject();
        try rjw.objectField("jsonrpc");
        try rjw.write("2.0");
        try rjw.objectField("id");
        try rjw.write(3);
        try rjw.objectField("method");
        try rjw.write("tools/call");
        try rjw.objectField("params");
        try rjw.beginObject();
        try rjw.objectField("name");
        try rjw.write("zvr_export_media");
        try rjw.objectField("arguments");
        try rjw.beginObject();
        try rjw.objectField("output_path");
        try rjw.write(export_dir);
        try rjw.objectField("mode");
        try rjw.write("turntable");
        try rjw.objectField("width");
        try rjw.write(128);
        try rjw.objectField("height");
        try rjw.write(96);
        try rjw.objectField("frames");
        try rjw.write(3);
        try rjw.endObject();
        try rjw.endObject();
        try rjw.endObject();

        const resp = try runLineAlloc(&server, gpa, req_aw.written());
        defer gpa.free(resp);

        const parsed = try std.json.parseFromSlice(std.json.Value, gpa, resp, .{});
        defer parsed.deinit();
        const text = parsed.value.object.get("result").?.object.get("content").?.array.items[0].object.get("text").?.string;
        const ex = try std.json.parseFromSlice(std.json.Value, gpa, text, .{});
        defer ex.deinit();
        try std.testing.expectEqual(@as(i64, 3), ex.value.object.get("frames_written").?.integer);
    }

    try std.testing.expectEqual(@as(u32, 0), server.vk.?.validationErrorCount());
}

const sample_vtk_cell_time_a =
    \\# vtk DataFile Version 3.0
    \\step a
    \\ASCII
    \\DATASET UNSTRUCTURED_GRID
    \\FIELD FieldData 1
    \\TimeValue 1 1 double
    \\0.5
    \\POINTS 4 float
    \\0 0 0
    \\2 0 0
    \\0 2 0
    \\0 0 2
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
    \\1 2 3 4
    \\
;

const sample_vtk_cell_time_b =
    \\# vtk DataFile Version 3.0
    \\step b
    \\ASCII
    \\DATASET UNSTRUCTURED_GRID
    \\FIELD FieldData 1
    \\TimeValue 1 1 double
    \\1.5
    \\POINTS 4 float
    \\0 0 0
    \\2 0 0
    \\0 2 0
    \\0 0 2
    \\CELLS 1 5
    \\4 0 1 2 3
    \\CELL_TYPES 1
    \\10
    \\CELL_DATA 1
    \\SCALARS pressure float 1
    \\LOOKUP_TABLE default
    \\9.5
    \\POINT_DATA 4
    \\SCALARS temp float 1
    \\LOOKUP_TABLE default
    \\5 6 7 8
    \\
;

/// Formats a `tools/call` request line with `args_json` used verbatim as `arguments`.
fn toolCallLineAlloc(gpa: std.mem.Allocator, id: u32, name: []const u8, args_json: []const u8) ![]u8 {
    return std.fmt.allocPrint(
        gpa,
        "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":\"tools/call\",\"params\":{{\"name\":\"{s}\",\"arguments\":{s}}}}}",
        .{ id, name, args_json },
    );
}

/// Returns `s` as a JSON string literal (quoted and escaped).
fn jsonStringAlloc(gpa: std.mem.Allocator, s: []const u8) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    var jw: std.json.Stringify = .{ .writer = &aw.writer };
    try jw.write(s);
    return try aw.toOwnedSlice();
}

/// Runs one tool call and returns its `result` object. Everything lives in `arena`.
fn callToolResult(server: *McpServer, arena: std.mem.Allocator, id: u32, name: []const u8, args_json: []const u8) !std.json.ObjectMap {
    const line = try toolCallLineAlloc(arena, id, name, args_json);
    const resp = try runLineAlloc(server, arena, line);
    const root = try std.json.parseFromSliceLeaky(std.json.Value, arena, resp, .{});
    return root.object.get("result").?.object;
}

/// Runs one tool call and returns the whole response object. Everything lives in `arena`.
fn callToolResponse(server: *McpServer, arena: std.mem.Allocator, id: u32, name: []const u8, args_json: []const u8) !std.json.ObjectMap {
    const line = try toolCallLineAlloc(arena, id, name, args_json);
    const resp = try runLineAlloc(server, arena, line);
    const root = try std.json.parseFromSliceLeaky(std.json.Value, arena, resp, .{});
    return root.object;
}

/// Checks that `resp` is a JSON-RPC error with `id`, code `-32603`, and `message`, and has no `result`.
fn expectJsonRpcInternalError(resp: std.json.ObjectMap, id: i64, message: []const u8) !void {
    try std.testing.expectEqualStrings("2.0", resp.get("jsonrpc").?.string);
    try std.testing.expectEqual(id, resp.get("id").?.integer);
    try std.testing.expect(resp.get("result") == null);
    const err_obj = resp.get("error").?.object;
    try std.testing.expectEqual(@as(i64, JsonRpcErrorCode.internal_error), err_obj.get("code").?.integer);
    try std.testing.expectEqualStrings(message, err_obj.get("message").?.string);
}

fn isToolError(result: std.json.ObjectMap) bool {
    const v = result.get("isError") orelse return false;
    return v == .bool and v.bool;
}

/// Parses the JSON text of the first `text` content item of a tool result.
fn toolTextJson(arena: std.mem.Allocator, result: std.json.ObjectMap) !std.json.ObjectMap {
    for (result.get("content").?.array.items) |item| {
        if (std.mem.eql(u8, item.object.get("type").?.string, "text")) {
            const v = try std.json.parseFromSliceLeaky(std.json.Value, arena, item.object.get("text").?.string, .{});
            return v.object;
        }
    }
    return error.TestUnexpectedResult;
}

fn jsonNumber(v: std.json.Value) f64 {
    return switch (v) {
        .float => |f| f,
        .integer => |n| @floatFromInt(n),
        else => std.math.nan(f64),
    };
}

test "display, background, and dataset format parsers accept the contract values and reject others" {
    try std.testing.expectEqual(vk_context.RepresentationMode.wireframe, parseRepresentation("wireframe").?);
    try std.testing.expectEqual(vk_context.RepresentationMode.points, parseRepresentation("POINTS").?);
    try std.testing.expect(parseRepresentation("mesh") == null);
    try std.testing.expect(parseRepresentation("") == null);

    try std.testing.expectEqual(design_tokens.ThemeMode.light, parseTheme("light").?);
    try std.testing.expect(parseTheme("blue") == null);

    try std.testing.expectEqual(vk_context.BackgroundPreset.theme_linked, parseBackground("theme").?.preset);
    try std.testing.expectEqual(vk_context.BackgroundPreset.pure_black, parseBackground("black").?.preset);
    const custom = parseBackground("#FF8000").?.custom;
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), custom[0], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 128.0 / 255.0), custom[1], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), custom[2], 1e-6);
    try std.testing.expect(parseBackground("#GG0000") == null);
    try std.testing.expect(parseBackground("#FFF") == null);
    try std.testing.expect(parseBackground("FF8000") == null);
    try std.testing.expect(parseBackground("#+F0000") == null);

    var cfg: vk_context.DisplayConfig = .{};
    applyBackground(&cfg, parseBackground("#ff8000").?);
    var buf: [8]u8 = undefined;
    try std.testing.expectEqualStrings("#ff8000", backgroundLabel(&buf, cfg));
    applyBackground(&cfg, parseBackground("white").?);
    try std.testing.expectEqualStrings("white", backgroundLabel(&buf, cfg));

    try std.testing.expect(isPointSizeInRange(1.0) and isPointSizeInRange(32.0));
    try std.testing.expect(!isPointSizeInRange(0.5) and !isPointSizeInRange(33.0) and !isPointSizeInRange(std.math.nan(f32)));
    try std.testing.expect(isLineWidthInRange(8.0) and !isLineWidthInRange(8.5));

    try std.testing.expectEqualStrings("vtk_polydata", sniffLegacyDatasetLabel(sample_vtk_step10));
    try std.testing.expectEqualStrings("vtk_unstructured_grid", sniffLegacyDatasetLabel(sample_vtk_step1));
    try std.testing.expectEqualStrings("vtk_legacy", sniffLegacyDatasetLabel("# vtk DataFile Version 3.0\nx\nASCII\n"));
    try std.testing.expectEqualStrings("vtp_xml", xmlDatasetLabel(.poly_data));
}

test "McpServer zvr_set_display, zvr_set_time_variable, and extended load/inspect without Vulkan" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const zip_bytes = try buildTestStoreZipAlloc(gpa, &.{
        .{ .name = "step_1.vtk", .data = sample_vtk_cell_time_a },
        .{ .name = "step_2.vtk", .data = sample_vtk_cell_time_b },
    });
    defer gpa.free(zip_bytes);
    try tmp.dir.writeFile(io, .{ .sub_path = "cells.zip", .data = zip_bytes });
    var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const zip_path = try tmpSubPath(io, tmp, "cells.zip", &path_buf);
    const quoted_path = try jsonStringAlloc(arena, zip_path);

    var server = McpServer.init(io, gpa, &.{}, true);
    defer server.deinit();

    // Tools that need a dataset fail cleanly before one is loaded.
    try std.testing.expect(isToolError(try callToolResult(&server, arena, 1, "zvr_set_time_variable", "{\"time_variable\":\"index\"}")));
    try std.testing.expect(isToolError(try callToolResult(&server, arena, 2, "zvr_set_display", "{\"scalar\":\"temp\"}")));

    // Unknown time variable on load is rejected and leaves no dataset loaded.
    {
        const args = try std.fmt.allocPrint(arena, "{{\"path\":{s},\"time_variable\":\"no_such_axis\"}}", .{quoted_path});
        try std.testing.expect(isToolError(try callToolResult(&server, arena, 3, "zvr_load_dataset", args)));
        try std.testing.expect(server.baseSeq() == null);
    }

    // Load with TimeValue as the time variable.
    {
        const args = try std.fmt.allocPrint(arena, "{{\"path\":{s},\"time_variable\":\"TimeValue\"}}", .{quoted_path});
        const result = try callToolResult(&server, arena, 4, "zvr_load_dataset", args);
        try std.testing.expect(!isToolError(result));
        const info = try toolTextJson(arena, result);
        try std.testing.expectEqual(@as(i64, 2), info.get("total_steps").?.integer);
        try std.testing.expectEqualStrings("vtk_unstructured_grid", info.get("dataset_format").?.string);
        try std.testing.expectEqualStrings("surface", info.get("recommended_repr").?.string);
        try std.testing.expect(info.get("active_scalar").? == .null);
        try std.testing.expectEqual(@as(i64, 4), info.get("topology_summary").?.object.get("triangles").?.integer);

        var found_cell = false;
        for (info.get("scalar_fields").?.array.items) |field| {
            if (std.mem.eql(u8, field.object.get("id").?.string, "cell:pressure")) {
                found_cell = true;
                try std.testing.expectEqualStrings("cell", field.object.get("domain").?.string);
                try std.testing.expectApproxEqAbs(@as(f64, 7.5), jsonNumber(field.object.get("max").?), 1e-6);
            }
        }
        try std.testing.expect(found_cell);

        const tv = info.get("time_variable").?.object;
        try std.testing.expectEqualStrings("TimeValue", tv.get("active").?.string);
        var has_index = false;
        for (tv.get("available").?.array.items) |name| {
            if (std.mem.eql(u8, name.string, "sequence_index")) has_index = true;
        }
        try std.testing.expect(has_index);
    }

    // Inspect reports time values on the active time variable and topology per step.
    {
        const info = try toolTextJson(arena, try callToolResult(&server, arena, 5, "zvr_inspect_dataset", "{\"all_steps\":true}"));
        const steps = info.get("steps").?.array.items;
        try std.testing.expectEqual(@as(usize, 2), steps.len);
        try std.testing.expectApproxEqAbs(@as(f64, 1.5), jsonNumber(steps[1].object.get("time_value").?), 1e-9);
        try std.testing.expect(steps[0].object.get("topology_summary").? == .object);
        try std.testing.expect(steps[0].object.get("scalar_fields").? == .array);
    }

    // Switch the time variable.
    {
        const info = try toolTextJson(arena, try callToolResult(&server, arena, 6, "zvr_set_time_variable", "{\"time_variable\":\"index\"}"));
        try std.testing.expectEqualStrings("sequence_index", info.get("active_time_variable").?.string);
        try std.testing.expectEqual(@as(i64, 2), info.get("total_steps").?.integer);
        const range = info.get("time_range").?.object;
        try std.testing.expectApproxEqAbs(@as(f64, 0.0), jsonNumber(range.get("start").?), 1e-9);
        try std.testing.expectApproxEqAbs(@as(f64, 1.0), jsonNumber(range.get("end").?), 1e-9);

        try std.testing.expect(isToolError(try callToolResult(&server, arena, 7, "zvr_set_time_variable", "{\"time_variable\":\"bogus\"}")));
        try std.testing.expect(isToolError(try callToolResult(&server, arena, 8, "zvr_set_time_variable", "{}")));
        try std.testing.expect(isToolError(try callToolResult(&server, arena, 9, "zvr_set_time_variable", "{\"time_variable\":3}")));
    }

    // Display settings, including a cell scalar.
    {
        const info = try toolTextJson(arena, try callToolResult(
            &server,
            arena,
            10,
            "zvr_set_display",
            "{\"representation\":\"wireframe\",\"scalar\":\"cell:pressure\",\"theme\":\"light\",\"background\":\"#ff8000\",\"point_size\":8,\"line_width\":2.5}",
        ));
        try std.testing.expectEqualStrings("wireframe", info.get("representation").?.string);
        try std.testing.expectEqualStrings("light", info.get("theme").?.string);
        try std.testing.expectEqualStrings("#ff8000", info.get("background").?.string);
        try std.testing.expectApproxEqAbs(@as(f64, 8.0), jsonNumber(info.get("point_size").?), 1e-6);
        try std.testing.expectApproxEqAbs(@as(f64, 2.5), jsonNumber(info.get("line_width").?), 1e-6);
        try std.testing.expectEqualStrings("cell:pressure", info.get("active_scalar").?.string);
        try std.testing.expectApproxEqAbs(@as(f64, 7.5), jsonNumber(info.get("active_scalar_range").?.object.get("min").?), 1e-6);
        // The cell value is projected to every vertex of the single cell.
        for (server.current_mesh.?.scalars()) |v| try std.testing.expectApproxEqAbs(@as(f32, 7.5), v, 1e-6);
    }

    // The active scalar follows timestep changes.
    {
        const info = try toolTextJson(arena, try callToolResult(&server, arena, 11, "zvr_set_timestep", "{\"step\":1}"));
        try std.testing.expectEqualStrings("cell:pressure", info.get("active_scalar").?.string);
        try std.testing.expectApproxEqAbs(@as(f64, 9.5), jsonNumber(info.get("scalar_range").?.object.get("max").?), 1e-6);
    }

    // Invalid values are rejected and leave the settings untouched.
    {
        const bad = [_][]const u8{
            "{\"point_size\":0}",
            "{\"point_size\":33}",
            "{\"line_width\":9}",
            "{\"line_width\":\"wide\"}",
            "{\"representation\":\"mesh\"}",
            "{\"theme\":\"blue\"}",
            "{\"background\":\"#GG0000\"}",
            "{\"background\":12}",
            "{\"scalar\":\"point:no_such_field\"}",
            "{\"representation\":\"points\",\"point_size\":-1}",
        };
        for (bad, 0..) |args, i| {
            try std.testing.expect(isToolError(try callToolResult(&server, arena, 20 + @as(u32, @intCast(i)), "zvr_set_display", args)));
        }
        try std.testing.expectEqual(vk_context.RepresentationMode.wireframe, server.display.representation);
        try std.testing.expectEqual(@as(f32, 8.0), server.display.point_size_px);
    }

    // Clearing the scalar restores the parser's default point scalars.
    {
        const info = try toolTextJson(arena, try callToolResult(&server, arena, 40, "zvr_set_display", "{\"scalar\":\"\"}"));
        try std.testing.expect(info.get("active_scalar").? == .null);
        try std.testing.expectEqualSlices(f32, &.{ 5, 6, 7, 8 }, server.current_mesh.?.scalars());
    }

    // Export argument validation happens before Vulkan is started.
    {
        const out_path = try tmpSubPath(io, tmp, "never.png", &path_buf);
        const quoted_out = try jsonStringAlloc(arena, out_path);
        const bad = [_][]const u8{
            "\"format\":\"tiff\"",
            "\"jpg_quality\":0",
            "\"png_compression\":\"max\"",
            "\"svg_mode\":\"raster\"",
            "\"codec\":\"mpeg2\"",
            "\"crf\":64",
            "\"encoder_preset\":\"ultra\"",
            "\"loop\":70000",
            "\"codec\":\"h264\"",
            "\"format\":\"gif\",\"mode\":\"snapshot\"",
            "\"format\":\"webm\",\"mode\":\"timeseries\",\"codec\":\"h264\"",
            "\"format\":\"mp4\",\"mode\":\"timeseries\",\"codec\":\"h264\",\"crf\":60",
        };
        for (bad, 0..) |extra, i| {
            const args = try std.fmt.allocPrint(arena, "{{\"output_path\":{s},{s}}}", .{ quoted_out, extra });
            try std.testing.expect(isToolError(try callToolResult(&server, arena, 50 + @as(u32, @intCast(i)), "zvr_export_media", args)));
        }
        try std.testing.expect(server.vk == null);
    }
}

test "McpServer zvr_render_snapshot jpg/svg and zvr_export_media gif report format and saved_full_path" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var font_mf = try MappedFile.open(io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer font_mf.close();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const zip_bytes = try buildTestStoreZipAlloc(gpa, &.{
        .{ .name = "step_1.vtk", .data = sample_vtk_cell_time_a },
        .{ .name = "step_2.vtk", .data = sample_vtk_cell_time_b },
    });
    defer gpa.free(zip_bytes);
    try tmp.dir.writeFile(io, .{ .sub_path = "cells.zip", .data = zip_bytes });

    var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const quoted_zip = try jsonStringAlloc(arena, try tmpSubPath(io, tmp, "cells.zip", &path_buf));
    const quoted_jpg = try jsonStringAlloc(arena, try tmpSubPath(io, tmp, "snap.jpg", &path_buf));
    const quoted_gif = try jsonStringAlloc(arena, try tmpSubPath(io, tmp, "anim.gif", &path_buf));

    var server = McpServer.init(io, gpa, font_mf.data, true);
    defer server.deinit();

    {
        const args = try std.fmt.allocPrint(arena, "{{\"path\":{s}}}", .{quoted_zip});
        try std.testing.expect(!isToolError(try callToolResult(&server, arena, 1, "zvr_load_dataset", args)));
    }
    // Wireframe needs the edge buffer: setDisplayConfig before uploadSoaMesh.
    try std.testing.expect(!isToolError(try callToolResult(&server, arena, 2, "zvr_set_display", "{\"representation\":\"wireframe\",\"background\":\"white\",\"scalar\":\"temp\"}")));

    // JPG snapshot saved to disk.
    {
        const args = try std.fmt.allocPrint(arena, "{{\"width\":128,\"height\":96,\"format\":\"jpg\",\"jpg_quality\":80,\"save_path\":{s}}}", .{quoted_jpg});
        const result = try callToolResult(&server, arena, 3, "zvr_render_snapshot", args);
        try std.testing.expect(!isToolError(result));
        const img = result.get("content").?.array.items[0].object;
        try std.testing.expectEqualStrings("image/jpeg", img.get("mimeType").?.string);
        const b64 = img.get("data").?.string;
        const bytes = try arena.alloc(u8, try std.base64.standard.Decoder.calcSizeForSlice(b64));
        try std.base64.standard.Decoder.decode(bytes, b64);
        try std.testing.expectEqualSlices(u8, &.{ 0xFF, 0xD8 }, bytes[0..2]);

        const summary = try toolTextJson(arena, result);
        try std.testing.expectEqualStrings("jpg", summary.get("format").?.string);
        try std.testing.expect(std.fs.path.isAbsolute(summary.get("saved_full_path").?.string));
        try std.testing.expectEqualStrings("wireframe", summary.get("display").?.object.get("representation").?.string);
        try std.testing.expectEqual(@as(i64, 0), summary.get("validation_errors").?.integer);
    }

    // SVG snapshot (vector for this tiny mesh), no save path.
    {
        const result = try callToolResult(&server, arena, 4, "zvr_render_snapshot", "{\"width\":128,\"height\":96,\"format\":\"svg\"}");
        try std.testing.expect(!isToolError(result));
        const img = result.get("content").?.array.items[0].object;
        try std.testing.expectEqualStrings("image/svg+xml", img.get("mimeType").?.string);
        const b64 = img.get("data").?.string;
        const bytes = try arena.alloc(u8, try std.base64.standard.Decoder.calcSizeForSlice(b64));
        try std.base64.standard.Decoder.decode(bytes, b64);
        try std.testing.expect(std.mem.indexOf(u8, bytes, "<svg") != null);
        const summary = try toolTextJson(arena, result);
        try std.testing.expectEqualStrings("svg", summary.get("format").?.string);
        try std.testing.expect(summary.get("saved_full_path").? == .null);
    }

    // Snapshot argument rejection.
    try std.testing.expect(isToolError(try callToolResult(&server, arena, 5, "zvr_render_snapshot", "{\"format\":\"gif\"}")));
    try std.testing.expect(isToolError(try callToolResult(&server, arena, 6, "zvr_render_snapshot", "{\"jpg_quality\":101}")));
    try std.testing.expect(isToolError(try callToolResult(&server, arena, 7, "zvr_render_snapshot", "{\"png_compression\":\"max\"}")));

    // Built-in animated GIF export.
    {
        const args = try std.fmt.allocPrint(arena, "{{\"output_path\":{s},\"format\":\"gif\",\"mode\":\"timeseries\",\"width\":96,\"height\":64,\"frames\":2,\"fps\":5,\"loop\":1}}", .{quoted_gif});
        const result = try callToolResult(&server, arena, 8, "zvr_export_media", args);
        try std.testing.expect(!isToolError(result));
        const info = try toolTextJson(arena, result);
        try std.testing.expectEqualStrings("gif", info.get("actual_format").?.string);
        try std.testing.expectEqualStrings("none", info.get("fallback_reason").?.string);
        try std.testing.expectEqual(@as(i64, 2), info.get("frames_written").?.integer);
        try std.testing.expect(info.get("bytes_written").?.integer > 0);
        try std.testing.expect(std.fs.path.isAbsolute(info.get("saved_full_path").?.string));
        const gif = try tmp.dir.readFileAlloc(io, "anim.gif", arena, .limited(4 * 1024 * 1024));
        try std.testing.expectEqualSlices(u8, "GIF89a", gif[0..6]);
        // Not a video: no ffmpeg fields, empty warnings (`EXP-015`, `EXP-016`).
        try std.testing.expect(info.get("ffmpeg_source") == null);
        try std.testing.expectEqual(@as(usize, 0), info.get("warnings").?.array.items.len);
    }

    // Video with the ffmpeg fixed at start-up (`--ffmpeg`): a missing one is a tool
    // error by default (012 FR-005b) and writes nothing; with `ffmpeg_fallback:
    // "png_sequence"` it falls back to the PNG sequence, names the ffmpeg it tried,
    // and H.264 adds the warning.
    {
        server.ffmpeg_candidates = &.{.{ .path = "zvr-no-such-ffmpeg-binary-for-test", .source = .option }};
        const mp4_path = try arena.dupe(u8, try tmpSubPath(io, tmp, "clip.mp4", &path_buf));
        const quoted_mp4 = try jsonStringAlloc(arena, mp4_path);
        const base_args = try std.fmt.allocPrint(arena, "\"output_path\":{s},\"format\":\"mp4\",\"mode\":\"timeseries\",\"codec\":\"h264\",\"width\":96,\"height\":64,\"frames\":2,\"fps\":5", .{quoted_mp4});
        const frames_path = try std.fmt.allocPrint(arena, "{s}_frames", .{mp4_path[0 .. mp4_path.len - ".mp4".len]});
        {
            const fail = try callToolResult(&server, arena, 8, "zvr_export_media", try std.fmt.allocPrint(arena, "{{{s}}}", .{base_args}));
            try std.testing.expect(isToolError(fail));
            const want = try std.fmt.allocPrint(arena, "zvr_export_media failed: ffmpeg not found. tried ffmpeg: option zvr-no-such-ffmpeg-binary-for-test. Set ffmpeg_fallback to \"png_sequence\" to write a PNG sequence ({s}) instead.", .{frames_path});
            try std.testing.expectEqualStrings(want, toolResultText(fail));
            try std.testing.expect(!testPathExists(io, mp4_path));
            try std.testing.expect(!testPathExists(io, frames_path));
        }
        const args = try std.fmt.allocPrint(arena, "{{{s},\"ffmpeg_fallback\":\"png_sequence\"}}", .{base_args});
        const result = try callToolResult(&server, arena, 9, "zvr_export_media", args);
        try std.testing.expect(!isToolError(result));
        const info = try toolTextJson(arena, result);
        try std.testing.expectEqualStrings("png_sequence", info.get("actual_format").?.string);
        try std.testing.expectEqualStrings("ffmpeg_not_found", info.get("fallback_reason").?.string);
        try std.testing.expectEqualStrings("option", info.get("ffmpeg_source").?.string);
        try std.testing.expectEqualStrings("zvr-no-such-ffmpeg-binary-for-test", info.get("ffmpeg_path").?.string);
        const warnings = info.get("warnings").?.array.items;
        try std.testing.expectEqual(@as(usize, 1), warnings.len);
        try std.testing.expectEqualStrings("H.264・H.265 は同梱の ffmpeg に含まれていません。指定した ffmpeg か、PATH にある ffmpeg を使います。", warnings[0].string);

        // 021 FR-004 (`contracts/messages.md` 3, 2a): Windows with no ffmpeg
        // bundled or on PATH. The error names the PATH; a fallback carries no
        // ffmpeg fields.
        server.ffmpeg_candidates = &.{};
        server.ffmpeg_path_missing = true;
        defer server.ffmpeg_path_missing = false;
        const none_fail = try callToolResult(&server, arena, 10, "zvr_export_media", try std.fmt.allocPrint(arena, "{{{s}}}", .{base_args}));
        try std.testing.expect(isToolError(none_fail));
        const want_none = try std.fmt.allocPrint(arena, "zvr_export_media failed: ffmpeg not found. tried ffmpeg: none (ffmpeg.exe not found on PATH). Set ffmpeg_fallback to \"png_sequence\" to write a PNG sequence ({s}) instead.", .{frames_path});
        try std.testing.expectEqualStrings(want_none, toolResultText(none_fail));
        const none_ok = try callToolResult(&server, arena, 11, "zvr_export_media", args);
        try std.testing.expect(!isToolError(none_ok));
        const none_info = try toolTextJson(arena, none_ok);
        try std.testing.expectEqualStrings("png_sequence", none_info.get("actual_format").?.string);
        try std.testing.expectEqualStrings("ffmpeg_not_found", none_info.get("fallback_reason").?.string);
        try std.testing.expect(none_info.get("ffmpeg_source") == null);
        try std.testing.expect(none_info.get("ffmpeg_path") == null);
    }

    try std.testing.expectEqual(@as(u32, 0), server.vk.?.validationErrorCount());
}

test "013 FR-025 (MCP): zvr_render_snapshot's HUD time of a Float32 VTU on TimeValue carries step_time_float32" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var font_mf = try MappedFile.open(io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer font_mf.close();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "f32");
    for ([_]f64{ 0.1, 0.2 }, 0..) |t, k| {
        const xml = try dataset_sequence.test013TimeVtuAlloc(gpa, "Float32", t);
        defer gpa.free(xml);
        var name_buf: [32]u8 = undefined;
        try tmp.dir.writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&name_buf, "f32/s_{d}.vtu", .{k + 1}), .data = xml });
    }
    var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const quoted = try jsonStringAlloc(arena, try tmpSubPath(io, tmp, "f32", &path_buf));

    var server = McpServer.init(io, gpa, font_mf.data, true);
    defer server.deinit();
    const load = try std.fmt.allocPrint(arena, "{{\"path\":{s},\"time_variable\":\"TimeValue\"}}", .{quoted});
    try std.testing.expect(!isToolError(try callToolResult(&server, arena, 1, "zvr_load_dataset", load)));
    const hud = server.snapshotHudFields();
    try std.testing.expect(hud.step_time_float32);
    try std.testing.expectEqual(@as(f64, @as(f32, 0.1)), hud.step_time);
}

test "013 FR-025 (MCP): with a NaN VTU time the JSON of zvr_render_snapshot stays byte for byte as before (step_time 0, as zvr info keeps it in 013)" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var font_mf = try MappedFile.open(io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer font_mf.close();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "nan");
    for ([_]f64{ std.math.nan(f64), 0.2 }, 0..) |t, k| {
        const xml = try dataset_sequence.test013TimeVtuAlloc(gpa, "Float64", t);
        defer gpa.free(xml);
        var name_buf: [32]u8 = undefined;
        try tmp.dir.writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&name_buf, "nan/s_{d}.vtu", .{k + 1}), .data = xml });
    }
    var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const quoted = try jsonStringAlloc(arena, try tmpSubPath(io, tmp, "nan", &path_buf));

    var server = McpServer.init(io, gpa, font_mf.data, true);
    defer server.deinit();
    const load = try std.fmt.allocPrint(arena, "{{\"path\":{s},\"time_variable\":\"TimeValue\"}}", .{quoted});
    try std.testing.expect(!isToolError(try callToolResult(&server, arena, 1, "zvr_load_dataset", load)));
    const layer_args = try std.fmt.allocPrint(arena, "{{\"path\":{s},\"name\":\"b\"}}", .{quoted});
    try std.testing.expect(!isToolError(try callToolResult(&server, arena, 2, "zvr_add_layer", layer_args)));
    const result = try callToolResult(&server, arena, 3, "zvr_render_snapshot", "{\"width\":96,\"height\":64}");
    try std.testing.expect(!isToolError(result));
    var text: []const u8 = "";
    for (result.get("content").?.array.items) |item| {
        if (std.mem.eql(u8, item.object.get("type").?.string, "text")) text = item.object.get("text").?.string;
    }
    errdefer std.debug.print("snapshot JSON: {s}\nhash: 0x{x:0>16}\n", .{ text, std.hash.Wyhash.hash(0, text) });
    try std.testing.expect(std.mem.indexOf(u8, text, "\"step_time\":\"nan\",") != null);
    // Non-finite values are JSON strings (`018` FR-003), never bare `:nan`.
    try std.testing.expect(std.mem.indexOf(u8, text, ":nan") == null);
    // 018 FR-003 updated `LayerStats.step_time` from 0 to `"nan"`; before 018: 0x633cdb607b60ffb4.
    // 028 FR-001 gave the added layer the time axis too, so its `step_time` went from
    // 0 to `"nan"`; before 028: 0xd5c5c95f99529dac.
    try std.testing.expectEqual(@as(u64, 0xbd09c6830a0723d1), std.hash.Wyhash.hash(0, text));
}

/// Loads `vtk_path` into a new server, runs `tool` with `args` (skipped when
/// `tool` is empty), and returns the bytes of the SVG `zvr_export_media` writes
/// to `svg_path` (013 T012).
fn test013ExportSvgAlloc(
    io: std.Io,
    arena: std.mem.Allocator,
    font: []const u8,
    quoted_vtk: []const u8,
    svg_path: []const u8,
    tool: []const u8,
    args: []const u8,
) ![]u8 {
    var server = McpServer.init(io, std.testing.allocator, font, true);
    defer server.deinit();
    const load = try std.fmt.allocPrint(arena, "{{\"path\":{s}}}", .{quoted_vtk});
    try std.testing.expect(!isToolError(try callToolResult(&server, arena, 1, "zvr_load_dataset", load)));
    if (tool.len > 0) try std.testing.expect(!isToolError(try callToolResult(&server, arena, 2, tool, args)));
    const export_args = try std.fmt.allocPrint(arena, "{{\"output_path\":{s},\"format\":\"svg\",\"width\":96,\"height\":64}}", .{try jsonStringAlloc(arena, svg_path)});
    const result = try callToolResult(&server, arena, 3, "zvr_export_media", export_args);
    try std.testing.expect(!isToolError(result));
    try std.testing.expectEqualStrings("svg", (try toolTextJson(arena, result)).get("actual_format").?.string);
    try std.testing.expectEqual(@as(u32, 0), server.vk.?.validationErrorCount());
    return std.Io.Dir.cwd().readFileAlloc(io, svg_path, arena, .limited(4 * 1024 * 1024));
}

test "013 T012 (MCP): zvr_configure_layer sets layer 0 to wireframe and the zvr_export_media SVG of one layer is drawn as lines, like zvr_set_display (research.md 1.2)" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var font_mf = try MappedFile.open(io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer font_mf.close();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "tet.vtk", .data = sample_vtk_cell_time_a });

    var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const quoted_vtk = try jsonStringAlloc(arena, try tmpSubPath(io, tmp, "tet.vtk", &path_buf));
    const display_path = try arena.dupe(u8, try tmpSubPath(io, tmp, "display.svg", &path_buf));
    const layer_path = try arena.dupe(u8, try tmpSubPath(io, tmp, "layer.svg", &path_buf));
    const auto_path = try arena.dupe(u8, try tmpSubPath(io, tmp, "auto.svg", &path_buf));

    // The global default (unchanged by 013) and layer 0's own representation.
    const display = try test013ExportSvgAlloc(io, arena, font_mf.data, quoted_vtk, display_path, "zvr_set_display", "{\"representation\":\"wireframe\"}");
    const layer = try test013ExportSvgAlloc(io, arena, font_mf.data, quoted_vtk, layer_path, "zvr_configure_layer", "{\"layer_id\":0,\"representation\":\"wireframe\"}");
    const auto = try test013ExportSvgAlloc(io, arena, font_mf.data, quoted_vtk, auto_path, "", "");
    // Wireframe differs from auto (faces), so the equality below means lines.
    try std.testing.expect(!std.mem.eql(u8, display, auto));
    try std.testing.expectEqualStrings(display, layer);
}

fn fuzzMcpJsonRpcLine(_: void, smith: *std.testing.Smith) !void {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var buf: [1024]u8 = undefined;
    const len = smith.slice(&buf);
    const input = buf[0..len];

    var server = McpServer.init(io, gpa, &.{}, true);
    defer server.deinit();

    var discard_buf: [256]u8 = undefined;
    var dw = std.Io.Writer.Discarding.init(&discard_buf);
    try server.handleLine(input, &dw.writer);
}

test "fuzz mcp jsonrpc line handler" {
    try std.testing.fuzz({}, fuzzMcpJsonRpcLine, .{});
}

/// Feeds fuzzed `arguments` to the tools added or extended in 003. Without a
/// dataset none of them reaches Vulkan or the file system (`zvr_load_dataset`
/// and `zvr_render_snapshot` are left out for that reason).
fn fuzzMcpToolArguments(_: void, smith: *std.testing.Smith) !void {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var buf: [512]u8 = undefined;
    const len = smith.slice(&buf);
    if (len < 2) return;
    const input = buf[0..len];

    const tools = [_][]const u8{ "zvr_set_display", "zvr_set_time_variable", "zvr_export_media", "zvr_inspect_dataset" };
    const keys = [_][]const u8{
        "representation", "scalar",      "theme",      "background",     "point_size", "line_width",
        "time_variable",  "output_path", "format",     "png_compression", "jpg_quality", "svg_mode",
        "codec",          "crf",         "encoder_preset", "loop",       "mode",       "show_hud",
    };
    const tool = tools[input[0] % tools.len];
    const payload = input[2..];

    var args: std.Io.Writer.Allocating = .init(gpa);
    defer args.deinit();
    if ((input[1] & 1) == 0) {
        // Raw bytes as the `arguments` JSON text (usually a parse error or a wrong type).
        try args.writer.writeAll(if (payload.len == 0) "{}" else payload);
    } else {
        // One known key with the bytes as a JSON string value.
        var jw: std.json.Stringify = .{ .writer = &args.writer };
        try jw.beginObject();
        try jw.objectField(keys[(input[1] >> 1) % keys.len]);
        try jw.write(payload);
        try jw.endObject();
    }

    const line = try toolCallLineAlloc(gpa, 1, tool, args.written());
    defer gpa.free(line);

    var server = McpServer.init(io, gpa, &.{}, true);
    defer server.deinit();

    var discard_buf: [256]u8 = undefined;
    var dw = std.Io.Writer.Discarding.init(&discard_buf);
    try server.handleLine(line, &dw.writer);
    try std.testing.expect(server.vk == null);
}

test "fuzz mcp tool arguments for display, time variable, and export tools" {
    try std.testing.fuzz({}, fuzzMcpToolArguments, .{});
}

test "resolveHudOptions: show_hud sets all elements and per-element flags override (FR-008)" {
    const all_on = resolveHudOptions(null, null, null, null);
    try std.testing.expect(all_on.colorbar and all_on.gizmo and all_on.info);

    const all_off = resolveHudOptions(false, null, null, null);
    try std.testing.expect(!all_off.colorbar and !all_off.gizmo and !all_off.info);

    const no_gizmo = resolveHudOptions(null, null, false, null);
    try std.testing.expect(no_gizmo.colorbar and !no_gizmo.gizmo and no_gizmo.info);

    const only_info = resolveHudOptions(false, null, null, true);
    try std.testing.expect(!only_info.colorbar and !only_info.gizmo and only_info.info);

    const explicit = resolveHudOptions(true, false, true, false);
    try std.testing.expect(!explicit.colorbar and explicit.gizmo and !explicit.info);

    try std.testing.expectEqual(LayerAction.set_active, parseLayerAction("set_active").?);
    try std.testing.expectEqual(LayerAction.remove, parseLayerAction("REMOVE").?);
    try std.testing.expect(parseLayerAction("delete") == null);
}

test "McpServer paths load, zvr_add_layer, zvr_configure_layer, and shared timeline without Vulkan" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "a.vtk", .data = sample_vtk_cell_time_a });
    try tmp.dir.writeFile(io, .{ .sub_path = "b.vtk", .data = sample_vtk_cell_time_b });
    try tmp.dir.writeFile(io, .{ .sub_path = "static.vtk", .data = sample_vtk_step1 });

    var buf_a: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var buf_b: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var buf_s: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path_a = try jsonStringAlloc(arena, try tmpSubPath(io, tmp, "a.vtk", &buf_a));
    const path_b = try jsonStringAlloc(arena, try tmpSubPath(io, tmp, "b.vtk", &buf_b));
    const path_s = try jsonStringAlloc(arena, try tmpSubPath(io, tmp, "static.vtk", &buf_s));

    var server = McpServer.init(io, gpa, &.{}, true);
    defer server.deinit();

    // Layers need a base dataset; neither path nor paths is an argument error.
    {
        const args = try std.fmt.allocPrint(arena, "{{\"path\":{s}}}", .{path_s});
        try std.testing.expect(isToolError(try callToolResult(&server, arena, 1, "zvr_add_layer", args)));
        try std.testing.expect(isToolError(try callToolResult(&server, arena, 2, "zvr_load_dataset", "{}")));
        try std.testing.expect(isToolError(try callToolResult(&server, arena, 3, "zvr_load_dataset", "{\"paths\":[]}")));
        try std.testing.expect(isToolError(try callToolResult(&server, arena, 4, "zvr_configure_layer", "{}")));
    }

    // `paths` loads one sequential base layer (2 steps).
    {
        const args = try std.fmt.allocPrint(arena, "{{\"paths\":[{s},{s}]}}", .{ path_a, path_b });
        const result = try callToolResult(&server, arena, 5, "zvr_load_dataset", args);
        try std.testing.expect(!isToolError(result));
        const info = try toolTextJson(arena, result);
        try std.testing.expectEqual(@as(i64, 2), info.get("total_steps").?.integer);
        try std.testing.expectEqual(@as(usize, 1), server.layers.layerCount());
    }

    // Overlay a static (1-step) layer, hidden, drawn as points.
    {
        const args = try std.fmt.allocPrint(arena, "{{\"path\":{s},\"name\":\"static\",\"representation\":\"points\",\"visible\":false}}", .{path_s});
        const result = try callToolResult(&server, arena, 6, "zvr_add_layer", args);
        try std.testing.expect(!isToolError(result));
        const info = try toolTextJson(arena, result);
        try std.testing.expectEqual(@as(i64, 1), info.get("layer_id").?.integer);
        try std.testing.expectEqualStrings("static", info.get("name").?.string);
        try std.testing.expectEqual(@as(i64, 1), info.get("step_count").?.integer);
        try std.testing.expectEqual(@as(i64, 2), info.get("global_total_steps").?.integer);
        const layers = info.get("layers").?.array.items;
        try std.testing.expectEqual(@as(usize, 2), layers.len);
        try std.testing.expect(layers[0].object.get("active").?.bool);
        try std.testing.expect(!layers[1].object.get("active").?.bool);
        try std.testing.expect(!layers[1].object.get("visible").?.bool);
        try std.testing.expectEqualStrings("points", layers[1].object.get("representation").?.string);
    }

    // Invalid arguments and an unknown scalar leave the layers unchanged.
    {
        const bad_repr = try std.fmt.allocPrint(arena, "{{\"path\":{s},\"representation\":\"mesh\"}}", .{path_s});
        try std.testing.expect(isToolError(try callToolResult(&server, arena, 7, "zvr_add_layer", bad_repr)));
        const bad_scalar = try std.fmt.allocPrint(arena, "{{\"path\":{s},\"scalar\":\"no_such_field\"}}", .{path_s});
        try std.testing.expect(isToolError(try callToolResult(&server, arena, 8, "zvr_add_layer", bad_scalar)));
        try std.testing.expectEqual(@as(usize, 2), server.layers.layerCount());
    }

    // Without layer_id: the layer list; with other fields but no layer_id: an error.
    {
        const info = try toolTextJson(arena, try callToolResult(&server, arena, 9, "zvr_configure_layer", "{}"));
        try std.testing.expectEqual(@as(i64, 2), info.get("global_total_steps").?.integer);
        try std.testing.expectEqual(@as(i64, 0), info.get("global_step").?.integer);
        try std.testing.expectEqual(@as(usize, 2), info.get("layers").?.array.items.len);
        try std.testing.expect(isToolError(try callToolResult(&server, arena, 10, "zvr_configure_layer", "{\"visible\":true}")));
        try std.testing.expect(isToolError(try callToolResult(&server, arena, 11, "zvr_configure_layer", "{\"layer_id\":99}")));
        try std.testing.expect(isToolError(try callToolResult(&server, arena, 12, "zvr_configure_layer", "{\"layer_id\":1,\"action\":\"delete\"}")));
    }

    // Show layer 1 and make it active; color it and the base by a scalar.
    {
        const info = try toolTextJson(arena, try callToolResult(&server, arena, 13, "zvr_configure_layer", "{\"layer_id\":1,\"action\":\"set_active\",\"visible\":true,\"scalar\":\"temp\"}"));
        const layers = info.get("layers").?.array.items;
        try std.testing.expect(layers[1].object.get("visible").?.bool);
        try std.testing.expect(layers[1].object.get("active").?.bool);
        try std.testing.expectEqual(@as(usize, 1), server.layers.active_layer_index);
        try std.testing.expect(server.layers.layers.items[1].active_scalar_idx != null);

        try std.testing.expect(!isToolError(try callToolResult(&server, arena, 14, "zvr_configure_layer", "{\"layer_id\":0,\"scalar\":\"cell:pressure\"}")));
        try std.testing.expect(server.active_scalar_idx != null);
        try std.testing.expect(isToolError(try callToolResult(&server, arena, 15, "zvr_configure_layer", "{\"layer_id\":0,\"scalar\":\"no_such_field\"}")));
    }

    // The timestep is on the shared timeline; the static layer stays at step 0.
    {
        try std.testing.expect(!isToolError(try callToolResult(&server, arena, 16, "zvr_set_timestep", "{\"step\":1}")));
        try std.testing.expectEqual(@as(u32, 1), server.layers.global_step);
        try std.testing.expectEqual(@as(u32, 1), server.current_step);
        try std.testing.expectEqual(@as(u32, 0), server.layers.localStep(1, server.layers.global_step));
        try std.testing.expect(isToolError(try callToolResult(&server, arena, 17, "zvr_set_timestep", "{\"step\":2}")));
    }

    // Remove the overlay, then the base: no dataset is left.
    {
        const info = try toolTextJson(arena, try callToolResult(&server, arena, 18, "zvr_configure_layer", "{\"layer_id\":1,\"action\":\"remove\"}"));
        try std.testing.expectEqual(@as(usize, 1), info.get("layers").?.array.items.len);
        try std.testing.expectEqual(@as(i64, 2), info.get("global_total_steps").?.integer);

        const last = try toolTextJson(arena, try callToolResult(&server, arena, 19, "zvr_configure_layer", "{\"layer_id\":0,\"action\":\"remove\"}"));
        try std.testing.expectEqual(@as(usize, 0), last.get("layers").?.array.items.len);
        try std.testing.expectEqual(@as(i64, 0), last.get("global_total_steps").?.integer);
        try std.testing.expect(server.baseSeq() == null);
        try std.testing.expect(server.current_mesh == null);
    }

    try std.testing.expect(server.vk == null);
}

test "comparison layout, color scale, and color mode parsers follow the 005 contract strings" {
    try std.testing.expectEqual(layer_manager.ComparisonLayoutMode.side_by_side, parseComparisonLayout("side-by-side").?);
    try std.testing.expectEqual(layer_manager.ComparisonLayoutMode.overlay, parseComparisonLayout("Overlay").?);
    try std.testing.expect(parseComparisonLayout("side_by_side") == null);
    try std.testing.expectEqualStrings("side-by-side", comparisonLayoutLabel(.side_by_side));

    try std.testing.expectEqual(layer_manager.ColorScaleMode.global_unified, parseColorScale("unified").?);
    try std.testing.expectEqual(layer_manager.ColorScaleMode.per_layer, parseColorScale("per-layer").?);
    try std.testing.expect(parseColorScale("global") == null);
    try std.testing.expectEqualStrings("per-layer", colorScaleLabel(.per_layer));

    try std.testing.expectEqual(layer_manager.LayerColorMode.solid_tint, parseLayerColorMode("tint").?);
    try std.testing.expectEqual(layer_manager.LayerColorMode.scalar_colormap, parseLayerColorMode("SCALAR").?);
    try std.testing.expect(parseLayerColorMode("solid") == null);
    try std.testing.expectEqualStrings("tint", layerColorModeLabel(.solid_tint));

    // A long multi-byte name is cut before the split character ("ab" + 100 x U+3042:
    // byte 256 is inside a 3-byte sequence, so the cut falls back to 254).
    var long_name: [2 + 3 * 100]u8 = undefined;
    @memcpy(long_name[0..2], "ab");
    for (0..100) |k| @memcpy(long_name[2 + 3 * k ..][0..3], "\u{3042}");
    const failure = LayerLoadFailure.init(7, &long_name, error.InvalidVtk);
    try std.testing.expectEqual(@as(u32, 7), failure.layer_id);
    try std.testing.expectEqual(@as(usize, 254), failure.name().len);
    try std.testing.expect(std.unicode.utf8ValidateSlice(failure.name()));
}

test "McpServer zvr_configure_comparison, zvr_configure_layer appearance, and layer load errors without Vulkan" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "a.vtk", .data = sample_vtk_step1 });
    try tmp.dir.writeFile(io, .{ .sub_path = "b.vtk", .data = sample_vtk_step10 });
    // Opening a single file only maps it; the parse error shows up when its step is loaded.
    try tmp.dir.writeFile(io, .{ .sub_path = "broken.vtk", .data = "# vtk DataFile Version 3.0\nbroken\nASCII\nDATASET NONSENSE\n" });

    var buf_a: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var buf_b: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var buf_x: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path_a = try jsonStringAlloc(arena, try tmpSubPath(io, tmp, "a.vtk", &buf_a));
    const path_b = try jsonStringAlloc(arena, try tmpSubPath(io, tmp, "b.vtk", &buf_b));
    const path_x = try jsonStringAlloc(arena, try tmpSubPath(io, tmp, "broken.vtk", &buf_x));

    var server = McpServer.init(io, gpa, &.{}, true);
    defer server.deinit();

    // Settings made before zvr_load_dataset carry over to the dataset.
    {
        const info = try toolTextJson(arena, try callToolResult(&server, arena, 1, "zvr_configure_comparison", "{\"layout\":\"side-by-side\",\"color_scale\":\"per-layer\"}"));
        try std.testing.expectEqualStrings("side-by-side", info.get("layout").?.string);
        try std.testing.expectEqualStrings("per-layer", info.get("color_scale").?.string);
        try std.testing.expect(info.get("show_compare_hud").?.bool);
        try std.testing.expect(info.get("unified_scalar_range").? == .null);
        try std.testing.expectEqual(@as(i64, 0), info.get("layer_count").?.integer);

        const args = try std.fmt.allocPrint(arena, "{{\"path\":{s}}}", .{path_a});
        try std.testing.expect(!isToolError(try callToolResult(&server, arena, 2, "zvr_load_dataset", args)));
        try std.testing.expectEqual(layer_manager.ComparisonLayoutMode.side_by_side, server.layers.comparison.layout);
    }

    // Invalid comparison arguments change nothing.
    {
        const bad = [_][]const u8{
            "{\"layout\":\"grid\"}",
            "{\"layout\":\"overlay\",\"color_scale\":\"global\"}",
            "{\"show_compare_hud\":\"yes\"}",
            "{\"auto_space_x\":1}",
            "{\"reset_offsets\":\"true\"}",
        };
        for (bad, 0..) |args, i| {
            try std.testing.expect(isToolError(try callToolResult(&server, arena, 10 + @as(u32, @intCast(i)), "zvr_configure_comparison", args)));
        }
        try std.testing.expectEqual(layer_manager.ComparisonLayoutMode.side_by_side, server.layers.comparison.layout);
        try std.testing.expectEqual(layer_manager.ColorScaleMode.per_layer, server.layers.comparison.color_scale);
    }

    // Overlay b.vtk; the unified range spans both layers (temp 10..40, pressure 100..300).
    {
        const args = try std.fmt.allocPrint(arena, "{{\"path\":{s},\"name\":\"model_b\"}}", .{path_b});
        try std.testing.expect(!isToolError(try callToolResult(&server, arena, 20, "zvr_add_layer", args)));
        const info = try toolTextJson(arena, try callToolResult(&server, arena, 21, "zvr_configure_comparison", "{\"layout\":\"overlay\",\"color_scale\":\"unified\",\"show_compare_hud\":false}"));
        try std.testing.expectEqualStrings("overlay", info.get("layout").?.string);
        try std.testing.expectEqualStrings("unified", info.get("color_scale").?.string);
        try std.testing.expect(!info.get("show_compare_hud").?.bool);
        try std.testing.expectEqual(@as(i64, 2), info.get("layer_count").?.integer);
        const range = info.get("unified_scalar_range").?.object;
        try std.testing.expectApproxEqAbs(@as(f64, 10.0), jsonNumber(range.get("min").?), 1e-6);
        try std.testing.expectApproxEqAbs(@as(f64, 300.0), jsonNumber(range.get("max").?), 1e-6);
        try std.testing.expectApproxEqAbs(@as(f64, 200.0), server.layers.layers.items[1].stats.scalar_mean, 1e-6);
    }

    // Per-layer appearance: opacity is clamped, tint / offset are reported back.
    {
        const info = try toolTextJson(arena, try callToolResult(&server, arena, 30, "zvr_configure_layer", "{\"layer_id\":1,\"opacity\":0.01,\"color_mode\":\"tint\",\"tint_rgb\":[1,0.5,0],\"offset\":[3,0,-1]}"));
        const layer = info.get("layers").?.array.items[1].object;
        try std.testing.expectApproxEqAbs(@as(f64, 0.05), jsonNumber(layer.get("opacity").?), 1e-6);
        try std.testing.expectEqualStrings("tint", layer.get("color_mode").?.string);
        try std.testing.expectApproxEqAbs(@as(f64, 0.5), jsonNumber(layer.get("tint_rgb").?.array.items[1]), 1e-6);
        try std.testing.expectApproxEqAbs(@as(f64, -1.0), jsonNumber(layer.get("offset").?.array.items[2]), 1e-6);
        try std.testing.expectEqual(layer_manager.LayerColorMode.solid_tint, server.layers.layers.items[1].appearance.color_mode);

        const bad = [_][]const u8{
            "{\"layer_id\":1,\"opacity\":\"half\"}",
            "{\"layer_id\":1,\"color_mode\":\"solid\"}",
            "{\"layer_id\":1,\"tint_rgb\":[1,0]}",
            "{\"layer_id\":1,\"tint_rgb\":[1.5,0,0]}",
            "{\"layer_id\":1,\"offset\":[0,0,\"x\"]}",
            "{\"opacity\":0.5}",
        };
        for (bad, 0..) |args, i| {
            try std.testing.expect(isToolError(try callToolResult(&server, arena, 31 + @as(u32, @intCast(i)), "zvr_configure_layer", args)));
        }
        try std.testing.expectApproxEqAbs(@as(f32, 0.05), server.layers.layers.items[1].appearance.opacity, 1e-6);
        try std.testing.expectEqual(@as(f32, 3.0), server.layers.layers.items[1].appearance.offset[0]);
    }

    // Auto-space X separates the layers along +X; reset_offsets clears them again.
    {
        _ = try toolTextJson(arena, try callToolResult(&server, arena, 40, "zvr_configure_comparison", "{\"auto_space_x\":true}"));
        const off0 = server.layers.layers.items[0].appearance.offset;
        const off1 = server.layers.layers.items[1].appearance.offset;
        const bbox0 = layer_manager.shiftedBoundingBox(server.layers.layers.items[0].raw_bbox, off0);
        const bbox1 = layer_manager.shiftedBoundingBox(server.layers.layers.items[1].raw_bbox, off1);
        try std.testing.expect(bbox1.min[0] > bbox0.max[0]);

        _ = try toolTextJson(arena, try callToolResult(&server, arena, 41, "zvr_configure_comparison", "{\"reset_offsets\":true}"));
        for (server.layers.layers.items) |*layer| {
            try std.testing.expectEqual([3]f32{ 0.0, 0.0, 0.0 }, layer.appearance.offset);
        }
    }

    // A layer whose step cannot be parsed is named in the error; removing it recovers.
    {
        const args = try std.fmt.allocPrint(arena, "{{\"path\":{s}}}", .{path_x});
        const added = try toolTextJson(arena, try callToolResult(&server, arena, 50, "zvr_add_layer", args));
        try std.testing.expectEqual(@as(i64, 2), added.get("layer_id").?.integer);

        const result = try callToolResult(&server, arena, 51, "zvr_configure_comparison", "{\"layout\":\"side-by-side\"}");
        try std.testing.expect(isToolError(result));
        const msg = result.get("content").?.array.items[0].object.get("text").?.string;
        try std.testing.expect(std.mem.indexOf(u8, msg, "failed to load layer 2 (broken.vtk): ") != null);
        // The failed call changed nothing.
        try std.testing.expectEqual(layer_manager.ComparisonLayoutMode.overlay, server.layers.comparison.layout);

        try std.testing.expect(!isToolError(try callToolResult(&server, arena, 52, "zvr_configure_layer", "{\"layer_id\":2,\"action\":\"remove\"}")));
        try std.testing.expect(!isToolError(try callToolResult(&server, arena, 53, "zvr_configure_comparison", "{\"layout\":\"side-by-side\"}")));
    }

    try std.testing.expect(server.vk == null);
}

test "McpServer multi-layer Vulkan snapshot: layer_stats, shared timeline, side-by-side, tint, offset, and layer load errors" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var font_mf = try MappedFile.open(io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer font_mf.close();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "a.vtk", .data = sample_vtk_cell_time_a });
    try tmp.dir.writeFile(io, .{ .sub_path = "b.vtk", .data = sample_vtk_cell_time_b });
    try tmp.dir.writeFile(io, .{ .sub_path = "static.vtk", .data = sample_vtk_step1 });
    try tmp.dir.writeFile(io, .{ .sub_path = "broken.vtk", .data = "# vtk DataFile Version 3.0\nbroken\nASCII\nDATASET NONSENSE\n" });

    var buf_a: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var buf_b: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var buf_s: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var buf_x: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var buf_png: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var buf_export: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path_a = try jsonStringAlloc(arena, try tmpSubPath(io, tmp, "a.vtk", &buf_a));
    const path_b = try jsonStringAlloc(arena, try tmpSubPath(io, tmp, "b.vtk", &buf_b));
    const path_export = try jsonStringAlloc(arena, try tmpSubPath(io, tmp, "broken_export.png", &buf_export));
    const path_s = try jsonStringAlloc(arena, try tmpSubPath(io, tmp, "static.vtk", &buf_s));
    const path_x = try jsonStringAlloc(arena, try tmpSubPath(io, tmp, "broken.vtk", &buf_x));
    const path_png = try jsonStringAlloc(arena, try tmpSubPath(io, tmp, "compare.png", &buf_png));

    var server = McpServer.init(io, gpa, font_mf.data, true);
    defer server.deinit();

    // Base: 2 steps (temp 1..4, then 5..8). Overlay: 1 step (temp 10..40, mean 25).
    {
        const args = try std.fmt.allocPrint(arena, "{{\"paths\":[{s},{s}]}}", .{ path_a, path_b });
        try std.testing.expect(!isToolError(try callToolResult(&server, arena, 1, "zvr_load_dataset", args)));
        const layer_args = try std.fmt.allocPrint(arena, "{{\"path\":{s},\"name\":\"model_b.vtk\"}}", .{path_s});
        try std.testing.expect(!isToolError(try callToolResult(&server, arena, 2, "zvr_add_layer", layer_args)));
        try std.testing.expect(!isToolError(try callToolResult(&server, arena, 3, "zvr_set_timestep", "{\"step\":1}")));
    }

    // Side-by-Side, unified scale, translucent tinted overlay with an offset.
    try std.testing.expect(!isToolError(try callToolResult(&server, arena, 4, "zvr_configure_comparison", "{\"layout\":\"side-by-side\",\"color_scale\":\"unified\",\"show_compare_hud\":true}")));
    try std.testing.expect(!isToolError(try callToolResult(&server, arena, 5, "zvr_configure_layer", "{\"layer_id\":1,\"opacity\":0.5,\"color_mode\":\"tint\",\"tint_rgb\":[0.96,0.62,0.04],\"offset\":[3,0,0]}")));

    {
        const args = try std.fmt.allocPrint(arena, "{{\"width\":192,\"height\":128,\"save_path\":{s}}}", .{path_png});
        const result = try callToolResult(&server, arena, 6, "zvr_render_snapshot", args);
        try std.testing.expect(!isToolError(result));
        const img = result.get("content").?.array.items[0].object;
        const b64 = img.get("data").?.string;
        const bytes = try arena.alloc(u8, try std.base64.standard.Decoder.calcSizeForSlice(b64));
        try std.base64.standard.Decoder.decode(bytes, b64);
        try std.testing.expectEqualSlices(u8, "\x89PNG\r\n\x1a\n", bytes[0..8]);

        const summary = try toolTextJson(arena, result);
        try std.testing.expectEqual(@as(i64, 0), summary.get("validation_errors").?.integer);
        // Shared timeline: global step 1 of 2 (the overlay stays at its only step).
        try std.testing.expectEqual(@as(i64, 1), summary.get("current_step").?.integer);
        try std.testing.expectEqual(@as(i64, 2), summary.get("total_steps").?.integer);
        try std.testing.expectEqualStrings("side-by-side", summary.get("layout").?.string);
        try std.testing.expectEqualStrings("unified", summary.get("color_scale").?.string);

        const stats = summary.get("layer_stats").?.array.items;
        try std.testing.expectEqual(@as(usize, 2), stats.len);
        const base = stats[0].object;
        try std.testing.expectEqual(@as(i64, 0), base.get("layer_id").?.integer);
        try std.testing.expectEqual(@as(i64, 1), base.get("local_step").?.integer);
        try std.testing.expectEqual(@as(i64, 2), base.get("step_count").?.integer);
        try std.testing.expectApproxEqAbs(@as(f64, 5.0), jsonNumber(base.get("min").?), 1e-6);
        try std.testing.expectApproxEqAbs(@as(f64, 8.0), jsonNumber(base.get("max").?), 1e-6);
        try std.testing.expectApproxEqAbs(@as(f64, 6.5), jsonNumber(base.get("mean").?), 1e-6);
        const over = stats[1].object;
        try std.testing.expectEqual(@as(i64, 1), over.get("layer_id").?.integer);
        try std.testing.expectEqualStrings("model_b.vtk", over.get("name").?.string);
        try std.testing.expect(over.get("visible").?.bool);
        try std.testing.expectEqual(@as(i64, 0), over.get("local_step").?.integer);
        try std.testing.expectEqual(@as(i64, 1), over.get("step_count").?.integer);
        try std.testing.expectEqual(@as(i64, 4), over.get("vertex_count").?.integer);
        try std.testing.expectEqual(@as(i64, 1), over.get("cell_count").?.integer);
        try std.testing.expect(over.get("has_scalar").?.bool);
        try std.testing.expectApproxEqAbs(@as(f64, 10.0), jsonNumber(over.get("min").?), 1e-6);
        try std.testing.expectApproxEqAbs(@as(f64, 40.0), jsonNumber(over.get("max").?), 1e-6);
        try std.testing.expectApproxEqAbs(@as(f64, 25.0), jsonNumber(over.get("mean").?), 1e-6);

        // One GPU slot per layer, the overlay holding its only step.
        const vk = &server.vk.?;
        try std.testing.expectEqual(@as(usize, 2), vk.slotCount());
        try std.testing.expectEqual(@as(?u32, 0), server.layers.layers.items[1].uploaded_step);
    }

    // Hidden layers are left out of layer_stats; an overlay snapshot also renders.
    {
        try std.testing.expect(!isToolError(try callToolResult(&server, arena, 7, "zvr_configure_layer", "{\"layer_id\":1,\"visible\":false}")));
        try std.testing.expect(!isToolError(try callToolResult(&server, arena, 8, "zvr_configure_comparison", "{\"layout\":\"overlay\",\"color_scale\":\"per-layer\"}")));
        const result = try callToolResult(&server, arena, 9, "zvr_render_snapshot", "{\"width\":128,\"height\":96,\"show_hud\":false}");
        try std.testing.expect(!isToolError(result));
        const summary = try toolTextJson(arena, result);
        try std.testing.expectEqual(@as(usize, 1), summary.get("layer_stats").?.array.items.len);
        try std.testing.expectEqualStrings("overlay", summary.get("layout").?.string);
        try std.testing.expectEqual(@as(i64, 0), summary.get("validation_errors").?.integer);
    }

    // A broken layer is a JSON-RPC error naming its layer_id and name (005
    // `cli-and-mcp.md` §2.3) for snapshot and export; removing it renders again.
    {
        const args = try std.fmt.allocPrint(arena, "{{\"path\":{s}}}", .{path_x});
        try std.testing.expect(!isToolError(try callToolResult(&server, arena, 10, "zvr_add_layer", args)));
        const resp = try callToolResponse(&server, arena, 11, "zvr_render_snapshot", "{\"width\":128,\"height\":96}");
        try expectJsonRpcInternalError(resp, 11, "failed to load layer 2 (broken.vtk): UnsupportedDataset");

        const export_args = try std.fmt.allocPrint(arena, "{{\"output_path\":{s},\"width\":128,\"height\":96}}", .{path_export});
        const export_resp = try callToolResponse(&server, arena, 14, "zvr_export_media", export_args);
        try expectJsonRpcInternalError(export_resp, 14, "failed to load layer 2 (broken.vtk): UnsupportedDataset");

        try std.testing.expect(!isToolError(try callToolResult(&server, arena, 12, "zvr_configure_layer", "{\"layer_id\":2,\"action\":\"remove\"}")));
        const again = try callToolResult(&server, arena, 13, "zvr_render_snapshot", "{\"width\":128,\"height\":96}");
        try std.testing.expect(!isToolError(again));
        try std.testing.expectEqual(@as(usize, 2), server.vk.?.slotCount());
    }

    try std.testing.expectEqual(@as(u32, 0), server.vk.?.validationErrorCount());
}

test "McpServer zvr_export_media: an extra layer failing in a later frame is a JSON-RPC error" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var font_mf = try MappedFile.open(io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer font_mf.close();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "a.vtk", .data = sample_vtk_cell_time_a });
    try tmp.dir.writeFile(io, .{ .sub_path = "b.vtk", .data = sample_vtk_cell_time_b });
    // Layer 1: step 0 loads, step 1 (sorted after m0.vtk) does not parse.
    try tmp.dir.writeFile(io, .{ .sub_path = "m0.vtk", .data = sample_vtk_step1 });
    try tmp.dir.writeFile(io, .{ .sub_path = "m1.vtk", .data = "# vtk DataFile Version 3.0\nbroken\nASCII\nDATASET NONSENSE\n" });

    var buf_a: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var buf_b: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var buf_m0: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var buf_m1: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var buf_gif: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path_a = try jsonStringAlloc(arena, try tmpSubPath(io, tmp, "a.vtk", &buf_a));
    const path_b = try jsonStringAlloc(arena, try tmpSubPath(io, tmp, "b.vtk", &buf_b));
    const path_m0 = try jsonStringAlloc(arena, try tmpSubPath(io, tmp, "m0.vtk", &buf_m0));
    const path_m1 = try jsonStringAlloc(arena, try tmpSubPath(io, tmp, "m1.vtk", &buf_m1));
    const path_gif = try jsonStringAlloc(arena, try tmpSubPath(io, tmp, "out.gif", &buf_gif));

    var server = McpServer.init(io, gpa, font_mf.data, true);
    defer server.deinit();

    {
        const args = try std.fmt.allocPrint(arena, "{{\"paths\":[{s},{s}]}}", .{ path_a, path_b });
        try std.testing.expect(!isToolError(try callToolResult(&server, arena, 1, "zvr_load_dataset", args)));
        const layer_args = try std.fmt.allocPrint(arena, "{{\"paths\":[{s},{s}],\"name\":\"model_b\"}}", .{ path_m0, path_m1 });
        try std.testing.expect(!isToolError(try callToolResult(&server, arena, 2, "zvr_add_layer", layer_args)));
    }

    // The current step (0) of every layer loads, so a snapshot succeeds.
    try std.testing.expect(!isToolError(try callToolResult(&server, arena, 3, "zvr_render_snapshot", "{\"width\":96,\"height\":64}")));

    // The timeseries export reaches step 1 of layer 1 in its second frame.
    const args = try std.fmt.allocPrint(arena, "{{\"output_path\":{s},\"format\":\"gif\",\"mode\":\"timeseries\",\"width\":96,\"height\":64,\"frames\":2,\"fps\":5}}", .{path_gif});
    const resp = try callToolResponse(&server, arena, 4, "zvr_export_media", args);
    try expectJsonRpcInternalError(resp, 4, "failed to load layer 1 (model_b): UnsupportedDataset");
}

test "McpServer snapshot HUD card shows the active layer's own counts, not the sum over layers (FR-008)" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // Layer 0: 4 points / 1 cell. Layer 1: 8 points / 2 cells.
    const two_tets =
        \\# vtk DataFile Version 3.0
        \\two tets
        \\ASCII
        \\DATASET UNSTRUCTURED_GRID
        \\POINTS 8 float
        \\0 0 0
        \\1 0 0
        \\0 1 0
        \\0 0 1
        \\3 0 0
        \\4 0 0
        \\3 1 0
        \\3 0 1
        \\CELLS 2 10
        \\4 0 1 2 3
        \\4 4 5 6 7
        \\CELL_TYPES 2
        \\10
        \\10
        \\
    ;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "small.vtk", .data = sample_vtk_step1 });
    try tmp.dir.writeFile(io, .{ .sub_path = "large.vtk", .data = two_tets });
    var buf_s: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var buf_l: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path_s = try jsonStringAlloc(arena, try tmpSubPath(io, tmp, "small.vtk", &buf_s));
    const path_l = try jsonStringAlloc(arena, try tmpSubPath(io, tmp, "large.vtk", &buf_l));

    var server = McpServer.init(io, gpa, &.{}, true);
    defer server.deinit();

    // One layer: the base dataset's own counts.
    try std.testing.expect(!isToolError(try callToolResult(&server, arena, 1, "zvr_load_dataset", try std.fmt.allocPrint(arena, "{{\"path\":{s}}}", .{path_s}))));
    {
        const card = server.snapshotHudFields();
        try std.testing.expectEqual(@as(usize, 4), card.vertex_count);
        try std.testing.expectEqual(@as(usize, 1), card.cell_count);
    }

    try std.testing.expect(!isToolError(try callToolResult(&server, arena, 2, "zvr_add_layer", try std.fmt.allocPrint(arena, "{{\"path\":{s},\"name\":\"large\"}}", .{path_l}))));
    try std.testing.expectEqual(@as(usize, 2), server.layers.visibleLayerCount());
    // The statistics `zvr_render_snapshot` refreshes before drawing (no Vulkan needed).
    try server.refreshLayerStats();

    // Layer 0 active: 4 / 1, not 12 / 3.
    {
        try std.testing.expectEqual(@as(usize, 0), server.layers.active_layer_index);
        const card = server.snapshotHudFields();
        try std.testing.expectEqualStrings(server.layers.layers.items[0].name, card.dataset_label);
        try std.testing.expectEqual(@as(usize, 4), card.vertex_count);
        try std.testing.expectEqual(@as(usize, 1), card.cell_count);
    }

    // Focusing layer 1 through the MCP tool switches the card to 8 / 2.
    try std.testing.expect(!isToolError(try callToolResult(&server, arena, 3, "zvr_configure_layer", "{\"layer_id\":1,\"action\":\"set_active\"}")));
    try std.testing.expectEqual(@as(usize, 1), server.layers.active_layer_index);
    try server.refreshLayerStats();
    {
        const card = server.snapshotHudFields();
        try std.testing.expectEqualStrings("large", card.dataset_label);
        try std.testing.expectEqual(@as(usize, 8), card.vertex_count);
        try std.testing.expectEqual(@as(usize, 2), card.cell_count);
    }
    try std.testing.expect(server.vk == null);
}

// ---------------------------------------------------------------------------
// 009: write failures, the vector SVG warning, and how `output_path` decides
// the format (`contracts/cli-and-mcp.md`)
// ---------------------------------------------------------------------------

/// Text of the first content item of a tool result.
fn toolResultText(result: std.json.ObjectMap) []const u8 {
    return result.get("content").?.array.items[0].object.get("text").?.string;
}

fn testPathExists(io: std.Io, path: []const u8) bool {
    _ = std.Io.Dir.cwd().statFile(io, path, .{}) catch |err| return err != error.FileNotFound;
    return true;
}

/// Hash of the `n` PNG-sequence frames in `dir` (names from
/// `sequenceFramePath`); fails when the folder holds another number of frames.
fn testHashFrames(io: std.Io, gpa: std.mem.Allocator, dir: []const u8, n: u32) !u64 {
    var hasher = std.hash.Wyhash.init(0);
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    for (0..n + 1) |i| {
        const p = try video_exporter.sequenceFramePath(&buf, dir, n, @intCast(i));
        if (i == n) {
            try std.testing.expect(!testPathExists(io, p));
            break;
        }
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, p, gpa, .limited(16 * 1024 * 1024));
        defer gpa.free(bytes);
        hasher.update(bytes);
    }
    return hasher.final();
}

/// Checks that `got` is exactly `prefix ++ path ++ "（" ++ <name> ++ "）"` with
/// `<name>` one of `names` (the error name depends on the OS call that failed).
fn expectSentenceWithName(got: []const u8, prefix: []const u8, path: []const u8, names: []const []const u8) !void {
    const head_ok = std.mem.startsWith(u8, got, prefix) and
        std.mem.startsWith(u8, got[prefix.len..], path) and
        std.mem.startsWith(u8, got[prefix.len + path.len ..], "（");
    if (head_ok and std.mem.endsWith(u8, got, "）")) {
        const name_start = prefix.len + path.len + "（".len;
        if (got.len >= name_start + "）".len) {
            const name = got[name_start .. got.len - "）".len];
            for (names) |n| if (std.mem.eql(u8, n, name)) return;
        }
    }
    std.debug.print("unexpected sentence: \"{s}\"\n  want: \"{s}{s}（{s}|..）\"\n", .{ got, prefix, path, names[0] });
    return error.TestUnexpectedSentence;
}

const folder_error_names = [_][]const u8{ "FileNotFound", "NotDir", "NoDevice", "NetworkNotFound", "PathAlreadyExists" };
const permission_error_names = [_][]const u8{ "AccessDenied", "PermissionDenied", "ReadOnlyFileSystem" };

/// Writes `count` single-tetrahedron steps `step_00.vtk`.. into the folder `sub`
/// of `dir`. Step `k` moves the apex by `0.1 * k`, so every step renders differently.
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

/// Writes a flat `n` x `n` grid of `2 * n * n` triangles (over the 25,000 SVG
/// limit for `n = 120`).
fn writeTestTriangleGrid(io: std.Io, gpa: std.mem.Allocator, dir: std.Io.Dir, sub_path: []const u8, n: usize) !void {
    var text: std.Io.Writer.Allocating = .init(gpa);
    defer text.deinit();
    const w = &text.writer;
    try w.print("# vtk DataFile Version 3.0\n009 grid\nASCII\nDATASET POLYDATA\nPOINTS {d} float\n", .{(n + 1) * (n + 1)});
    for (0..n + 1) |j| {
        for (0..n + 1) |i| {
            const x = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n)) * 2.0 - 1.0;
            const y = @as(f32, @floatFromInt(j)) / @as(f32, @floatFromInt(n)) * 2.0 - 1.0;
            try w.print("{d} {d} 0\n", .{ x, y });
        }
    }
    const tris = 2 * n * n;
    try w.print("POLYGONS {d} {d}\n", .{ tris, tris * 4 });
    for (0..n) |j| {
        for (0..n) |i| {
            const v0 = j * (n + 1) + i;
            const v1 = v0 + 1;
            const v2 = v0 + n + 1;
            const v3 = v2 + 1;
            try w.print("3 {d} {d} {d}\n3 {d} {d} {d}\n", .{ v0, v1, v3, v0, v3, v2 });
        }
    }
    try w.print("POINT_DATA {d}\nSCALARS val float 1\nLOOKUP_TABLE default\n", .{(n + 1) * (n + 1)});
    for (0..n + 1) |_| {
        for (0..n + 1) |i| try w.print("{d}\n", .{i});
    }
    try dir.writeFile(io, .{ .sub_path = sub_path, .data = text.written() });
}

test "SC-009-6/SC-009-7 (MCP): zvr_render_snapshot and zvr_export_media create a missing parent and name the write that failed" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var font_mf = try MappedFile.open(io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer font_mf.close();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "a.vtk", .data = sample_vtk_cell_time_a });
    try tmp.dir.writeFile(io, .{ .sub_path = "blocker", .data = "not a folder" });

    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const d = try tmpSubPath(io, tmp, "", &dir_buf);

    var server = McpServer.init(io, gpa, font_mf.data, true);
    defer server.deinit();
    {
        const args = try std.fmt.allocPrint(arena, "{{\"path\":{s}}}", .{try jsonStringAlloc(arena, try std.fmt.allocPrint(arena, "{s}/a.vtk", .{d}))});
        try std.testing.expect(!isToolError(try callToolResult(&server, arena, 1, "zvr_load_dataset", args)));
    }

    const Tool = struct { name: []const u8, path_key: []const u8, extra: []const u8 };
    const tools = [_]Tool{
        .{ .name = "zvr_render_snapshot", .path_key = "save_path", .extra = "\"width\":64,\"height\":64" },
        .{ .name = "zvr_export_media", .path_key = "output_path", .extra = "\"width\":64,\"height\":64" },
    };
    // A folder name long enough that the sentence passes 512 bytes.
    const long_name: [200]u8 = @splat('l');
    var id: u32 = 10;
    for (tools) |tool| {
        const fail_prefix = try std.fmt.allocPrint(arena, "{s} failed: ", .{tool.name});

        // 1. A missing parent that can be created is created (SC-009-7).
        {
            const out = try std.fmt.allocPrint(arena, "{s}/new/{s}/deep/a.png", .{ d, tool.name });
            const args = try std.fmt.allocPrint(arena, "{{\"{s}\":{s},{s}}}", .{ tool.path_key, try jsonStringAlloc(arena, out), tool.extra });
            const result = try callToolResult(&server, arena, id, tool.name, args);
            id += 1;
            if (isToolError(result)) std.debug.print("{s}: {s}\n", .{ tool.name, toolResultText(result) });
            try std.testing.expect(!isToolError(result));
            try std.testing.expect(testPathExists(io, out));
        }

        // 2. A parent that cannot be created (a file on the way; also as root):
        //    the folder given to `createDirPath`, also past 512 bytes.
        for ([_][]const u8{ "sub", &(long_name ++ "/".* ++ long_name ++ "/".* ++ long_name) }) |sub| {
            const folder = try std.fmt.allocPrint(arena, "{s}/blocker/{s}", .{ d, sub });
            const out = try std.fmt.allocPrint(arena, "{s}/a.png", .{folder});
            const args = try std.fmt.allocPrint(arena, "{{\"{s}\":{s},{s}}}", .{ tool.path_key, try jsonStringAlloc(arena, out), tool.extra });
            const result = try callToolResult(&server, arena, id, tool.name, args);
            id += 1;
            try std.testing.expect(isToolError(result));
            const prefix = try std.fmt.allocPrint(arena, "{s}保存先のフォルダがありません: ", .{fail_prefix});
            try expectSentenceWithName(toolResultText(result), prefix, folder, &folder_error_names);
            // 023 FR-015: no break or join mark of the GUI texts in the reply.
            try std.testing.expect(!@import("ui").phrase_break.hasMark(toolResultText(result)));
        }

        // 3. No space left: `/dev/full` opens and fails every write.
        if (testPathExists(io, "/dev/full")) {
            const args = try std.fmt.allocPrint(arena, "{{\"{s}\":\"/dev/full\",\"format\":\"png\",{s}}}", .{ tool.path_key, tool.extra });
            const result = try callToolResult(&server, arena, id, tool.name, args);
            id += 1;
            try std.testing.expect(isToolError(result));
            const want = try std.fmt.allocPrint(arena, "{s}ディスクの空きが足りません: /dev/full（NoSpaceLeft）", .{fail_prefix});
            try std.testing.expectEqualStrings(want, toolResultText(result));
        } else {
            std.debug.print("SC-009-6 {s} no space: 未確認（/dev/full が無い）\n", .{tool.name});
        }

        // 4. No permission: only as a regular user (`chmod` does not stop root).
        if (builtin.os.tag == .linux and std.os.linux.geteuid() != 0) {
            _ = try tmp.dir.createDirPathStatus(io, "ro", .fromMode(0o555));
            const out = try std.fmt.allocPrint(arena, "{s}/ro/a.png", .{d});
            const args = try std.fmt.allocPrint(arena, "{{\"{s}\":{s},{s}}}", .{ tool.path_key, try jsonStringAlloc(arena, out), tool.extra });
            const result = try callToolResult(&server, arena, id, tool.name, args);
            id += 1;
            try std.testing.expect(isToolError(result));
            const prefix = try std.fmt.allocPrint(arena, "{s}保存先に書き込む権限がありません: ", .{fail_prefix});
            try expectSentenceWithName(toolResultText(result), prefix, out, &permission_error_names);

            // 026: a file of the same name in a folder that cannot be written
            // stays as it was; the sentence names it, not the temporary name.
            const keep_dir = try std.fmt.allocPrint(arena, "{s}/ro_keep_{s}", .{ d, tool.name });
            try std.Io.Dir.cwd().createDirPath(io, keep_dir);
            const keep = try std.fmt.allocPrint(arena, "{s}/a.png", .{keep_dir});
            try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = keep, .data = "keep me" });
            const keep_dir_z = try arena.dupeSentinel(u8, keep_dir, 0);
            try std.testing.expectEqual(@as(c_int, 0), std.c.chmod(keep_dir_z, 0o555));
            // So that the test folder can be removed afterwards.
            defer _ = std.c.chmod(keep_dir_z, 0o755);
            const keep_args = try std.fmt.allocPrint(arena, "{{\"{s}\":{s},{s}}}", .{ tool.path_key, try jsonStringAlloc(arena, keep), tool.extra });
            const keep_result = try callToolResult(&server, arena, id, tool.name, keep_args);
            id += 1;
            try std.testing.expect(isToolError(keep_result));
            try expectSentenceWithName(toolResultText(keep_result), prefix, keep, &permission_error_names);
            const kept = try std.Io.Dir.cwd().readFileAlloc(io, keep, arena, .limited(64));
            try std.testing.expectEqualStrings("keep me", kept);
        } else {
            std.debug.print("SC-009-6 {s} permission: 未確認（root では chmod が効かない）\n", .{tool.name});
        }
    }

    // 5. Failures outside the 3 causes keep the current text.
    {
        const out = try std.fmt.allocPrint(arena, "{s}/never.gif", .{d});
        const args = try std.fmt.allocPrint(arena, "{{\"output_path\":{s},\"mode\":\"snapshot\",\"width\":64,\"height\":64}}", .{try jsonStringAlloc(arena, out)});
        const result = try callToolResult(&server, arena, id, "zvr_export_media", args);
        try std.testing.expect(isToolError(result));
        try std.testing.expectEqualStrings("Invalid export settings: FormatModeMismatch", toolResultText(result));
    }
    try std.testing.expectEqual(@as(u32, 0), server.vk.?.validationErrorCount());
}

test "012 FR-028 (MCP, T049): a video into a folder without write permission is the EXP-020 tool error and starts no ffmpeg" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    // `chmod` does not stop root.
    if (std.os.linux.geteuid() == 0) {
        std.debug.print("012 T049 MCP permission: 未確認（root では chmod が効かない）\n", .{});
        return;
    }
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var font_mf = try MappedFile.open(io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer font_mf.close();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "a.vtk", .data = sample_vtk_cell_time_a });
    _ = try tmp.dir.createDirPathStatus(io, "ro", .fromMode(0o555));
    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const d = try tmpSubPath(io, tmp, "", &dir_buf);
    const fake = try std.fmt.allocPrint(arena, "{s}/ffmpeg", .{d});
    const mark = try std.fmt.allocPrint(arena, "{s}/ffmpeg-started", .{d});
    try video_exporter.writeMarkingFakeFfmpeg(io, gpa, fake, mark);

    var server = McpServer.init(io, gpa, font_mf.data, true);
    defer server.deinit();
    {
        const args = try std.fmt.allocPrint(arena, "{{\"path\":{s}}}", .{try jsonStringAlloc(arena, try std.fmt.allocPrint(arena, "{s}/a.vtk", .{d}))});
        try std.testing.expect(!isToolError(try callToolResult(&server, arena, 1, "zvr_load_dataset", args)));
    }
    const fake_candidates = [_]ffmpeg_locator.Candidate{.{ .path = fake, .source = .option }};
    server.ffmpeg_candidates = &fake_candidates;

    // Default (`fail`) and `png_sequence`: the same sentence, no PNG sequence
    // instead, nothing written, ffmpeg never started (not even `-encoders`).
    var id: u32 = 10;
    for ([_][]const u8{ "a.mp4", "a.mp4", "a.webm" }, [_][]const u8{ "", ",\"ffmpeg_fallback\":\"png_sequence\"", "" }) |name, extra| {
        const out = try std.fmt.allocPrint(arena, "{s}/ro/{s}", .{ d, name });
        const args = try std.fmt.allocPrint(arena, "{{\"output_path\":{s},\"mode\":\"turntable\",\"frames\":2,\"width\":64,\"height\":64{s}}}", .{ try jsonStringAlloc(arena, out), extra });
        const result = try callToolResult(&server, arena, id, "zvr_export_media", args);
        id += 1;
        errdefer std.debug.print("{s}{s}: {s}\n", .{ name, extra, toolResultText(result) });
        try std.testing.expect(isToolError(result));
        try expectSentenceWithName(toolResultText(result), "zvr_export_media failed: 保存先に書き込む権限がありません: ", out, &permission_error_names);
        try std.testing.expect(!testPathExists(io, out));
        try std.testing.expect(!testPathExists(io, try video_exporter.resolveSequenceDirAlloc(arena, out)));
        try std.testing.expect(!testPathExists(io, mark));
    }

    // The fake does leave its mark when the folder is writable.
    {
        const out = try std.fmt.allocPrint(arena, "{s}/ok.mp4", .{d});
        const args = try std.fmt.allocPrint(arena, "{{\"output_path\":{s},\"mode\":\"turntable\",\"frames\":2,\"width\":64,\"height\":64}}", .{try jsonStringAlloc(arena, out)});
        const result = try callToolResult(&server, arena, id, "zvr_export_media", args);
        if (isToolError(result)) std.debug.print("ok.mp4: {s}\n", .{toolResultText(result)});
        try std.testing.expect(!isToolError(result));
        try std.testing.expect(testPathExists(io, out));
        try std.testing.expect(testPathExists(io, mark));
    }
}

test "SC-010-6 (MCP, T023): zvr_export_media names the APNG and Animated SVG write that failed" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var font_mf = try MappedFile.open(io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer font_mf.close();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "a.vtk", .data = sample_vtk_cell_time_a });

    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const d = try tmpSubPath(io, tmp, "", &dir_buf);

    var server = McpServer.init(io, gpa, font_mf.data, true);
    defer server.deinit();
    {
        const args = try std.fmt.allocPrint(arena, "{{\"path\":{s}}}", .{try jsonStringAlloc(arena, try std.fmt.allocPrint(arena, "{s}/a.vtk", .{d}))});
        try std.testing.expect(!isToolError(try callToolResult(&server, arena, 1, "zvr_load_dataset", args)));
    }

    const extra = "\"mode\":\"turntable\",\"frames\":2,\"width\":64,\"height\":64";
    const can_chmod = builtin.os.tag == .linux and std.os.linux.geteuid() != 0;
    if (can_chmod) _ = try tmp.dir.createDirPathStatus(io, "ro", .fromMode(0o555));
    var id: u32 = 10;
    for ([_][]const u8{ "apng", "animated_svg" }, [_][]const u8{ "a.apng", "a.svg" }) |format, name| {
        // No space left: `/dev/full` opens and fails every write.
        if (testPathExists(io, "/dev/full")) {
            const args = try std.fmt.allocPrint(arena, "{{\"output_path\":\"/dev/full\",\"format\":\"{s}\",{s}}}", .{ format, extra });
            const result = try callToolResult(&server, arena, id, "zvr_export_media", args);
            id += 1;
            try std.testing.expect(isToolError(result));
            try std.testing.expectEqualStrings("zvr_export_media failed: ディスクの空きが足りません: /dev/full（NoSpaceLeft）", toolResultText(result));
        } else {
            std.debug.print("SC-010-6 MCP {s} no space: 未確認（/dev/full が無い）\n", .{format});
        }

        // No permission: only as a regular user (`chmod` does not stop root).
        if (can_chmod) {
            const out = try std.fmt.allocPrint(arena, "{s}/ro/{s}", .{ d, name });
            const args = try std.fmt.allocPrint(arena, "{{\"output_path\":{s},\"format\":\"{s}\",{s}}}", .{ try jsonStringAlloc(arena, out), format, extra });
            const result = try callToolResult(&server, arena, id, "zvr_export_media", args);
            id += 1;
            try std.testing.expect(isToolError(result));
            try expectSentenceWithName(toolResultText(result), "zvr_export_media failed: 保存先に書き込む権限がありません: ", out, &permission_error_names);
            try std.testing.expect(!testPathExists(io, out));
        } else {
            std.debug.print("SC-010-6 MCP {s} permission: 未確認（root では chmod が効かない）\n", .{format});
        }
    }

    // FR-011: past the APNG sequence-number limit (`1 << 30` frames) the export
    // fails before drawing, names the error, and writes nothing.
    {
        const out = try std.fmt.allocPrint(arena, "{s}/big.apng", .{d});
        const args = try std.fmt.allocPrint(arena, "{{\"output_path\":{s},\"mode\":\"turntable\",\"frames\":1073741825,\"width\":64,\"height\":64}}", .{try jsonStringAlloc(arena, out)});
        const result = try callToolResult(&server, arena, id, "zvr_export_media", args);
        try std.testing.expect(isToolError(result));
        try std.testing.expectEqualStrings("zvr_export_media failed: InvalidFrameCount", toolResultText(result));
        try std.testing.expect(!testPathExists(io, out));
    }
    try std.testing.expectEqual(@as(u32, 0), server.vk.?.validationErrorCount());
}

test "SC-009-8 (MCP): zvr_export_media puts the vector over-limit warning in warnings once" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var font_mf = try MappedFile.open(io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer font_mf.close();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeTestTriangleGrid(io, gpa, tmp.dir, "grid.vtk", 120);
    try tmp.dir.writeFile(io, .{ .sub_path = "a.vtk", .data = sample_vtk_cell_time_a });

    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const d = try tmpSubPath(io, tmp, "", &dir_buf);

    var server = McpServer.init(io, gpa, font_mf.data, true);
    defer server.deinit();

    const tail = "）が上限（25,000）を超えています。ファイルが大きくなり、開くのに時間がかかることがあります。小さくするには SVG のモードに auto か hybrid を選んでください。";
    const Case = struct { data: []const u8, name: []const u8, extra: []const u8, used: []const u8, warns: bool };
    const cases = [_]Case{
        // 28,800 triangles against the one-image limit of 25,000.
        .{ .data = "grid.vtk", .name = "grid_vector.svg", .extra = "\"svg_mode\":\"vector\"", .used = "vector", .warns = true },
        .{ .data = "grid.vtk", .name = "grid_auto.svg", .extra = "\"svg_mode\":\"auto\"", .used = "hybrid", .warns = false },
        .{ .data = "a.vtk", .name = "tet_vector.svg", .extra = "\"svg_mode\":\"vector\"", .used = "vector", .warns = false },
    };
    var id: u32 = 1;
    for (cases) |case| {
        {
            const args = try std.fmt.allocPrint(arena, "{{\"path\":{s}}}", .{try jsonStringAlloc(arena, try std.fmt.allocPrint(arena, "{s}/{s}", .{ d, case.data }))});
            try std.testing.expect(!isToolError(try callToolResult(&server, arena, id, "zvr_load_dataset", args)));
            id += 1;
        }
        const out = try std.fmt.allocPrint(arena, "{s}/{s}", .{ d, case.name });
        const args = try std.fmt.allocPrint(arena, "{{\"output_path\":{s},\"width\":64,\"height\":64,{s}}}", .{ try jsonStringAlloc(arena, out), case.extra });
        const result = try callToolResult(&server, arena, id, "zvr_export_media", args);
        id += 1;
        try std.testing.expect(!isToolError(result));
        const info = try toolTextJson(arena, result);
        try std.testing.expectEqualStrings(case.used, info.get("svg_used_mode").?.string);
        const warnings = info.get("warnings").?.array.items;
        if (case.warns) {
            try std.testing.expectEqual(@as(usize, 1), warnings.len);
            const text = warnings[0].string;
            const head = "ベクターの要素数（";
            try std.testing.expect(std.mem.startsWith(u8, text, head));
            try std.testing.expect(std.mem.endsWith(u8, text, tail));
            // `<count>` has a `,` every 3 digits and exceeds the limit.
            const count_text = text[head.len .. text.len - tail.len];
            var digits: [32]u8 = undefined;
            var n: usize = 0;
            for (count_text, 0..) |c, k| {
                if ((count_text.len - k) % 4 == 0) {
                    try std.testing.expectEqual(@as(u8, ','), c);
                } else {
                    digits[n] = c;
                    n += 1;
                }
            }
            try std.testing.expect(try std.fmt.parseInt(u64, digits[0..n], 10) > 25_000);
            const svg = try tmp.dir.readFileAlloc(io, case.name, gpa, .limited(64 * 1024 * 1024));
            defer gpa.free(svg);
            try std.testing.expect(std.mem.indexOf(u8, svg, "<image") == null);
        } else {
            try std.testing.expectEqual(@as(usize, 0), warnings.len);
        }
    }
    try std.testing.expectEqual(@as(u32, 0), server.vk.?.validationErrorCount());
}

test "SC-009-9..SC-009-12 (MCP): output_path decides the format, the mode, and the folder; response fields and spellings" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var font_mf = try MappedFile.open(io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer font_mf.close();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeTestTetSeries(io, gpa, tmp.dir, "series10", 10);
    try tmp.dir.writeFile(io, .{ .sub_path = "one.vtk", .data = sample_vtk_cell_time_a });
    for ([_][]const u8{ "auto", "ts", "tt", "tt1" }) |sub| try tmp.dir.createDirPath(io, sub);

    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const d = try tmpSubPath(io, tmp, "", &dir_buf);

    var server = McpServer.init(io, gpa, font_mf.data, true);
    defer server.deinit();
    const missing_ffmpeg = [_]ffmpeg_locator.Candidate{.{ .path = "zvr-no-such-ffmpeg-binary-for-test", .source = .option }};
    const default_ffmpeg = server.ffmpeg_candidates;

    var id: u32 = 1;
    const Export = struct {
        fn call(s: *McpServer, a: std.mem.Allocator, next_id: *u32, dir: []const u8, out: []const u8, extra: []const u8) !std.json.ObjectMap {
            const path = try std.fmt.allocPrint(a, "{s}/{s}", .{ dir, out });
            const args = try std.fmt.allocPrint(a, "{{\"output_path\":{s},\"width\":64,\"height\":64{s}}}", .{ try jsonStringAlloc(a, path), extra });
            const result = try callToolResult(s, a, next_id.*, "zvr_export_media", args);
            next_id.* += 1;
            if (isToolError(result)) std.debug.print("{s}: {s}\n", .{ out, toolResultText(result) });
            return result;
        }
    };

    // 10 steps.
    {
        const args = try std.fmt.allocPrint(arena, "{{\"path\":{s}}}", .{try jsonStringAlloc(arena, try std.fmt.allocPrint(arena, "{s}/series10", .{d}))});
        try std.testing.expect(!isToolError(try callToolResult(&server, arena, id, "zvr_load_dataset", args)));
        id += 1;
    }
    server.ffmpeg_candidates = &missing_ffmpeg;

    // SC-009-9: an existing folder without `mode` gets a timeseries PNG sequence
    // inside it; the bytes match an explicit `timeseries`, not `turntable`.
    const folder_cases = [_]struct { out: []const u8, extra: []const u8 }{
        .{ .out = "auto/", .extra = ",\"frames\":2" },
        .{ .out = "ts/", .extra = ",\"frames\":2,\"mode\":\"timeseries\"" },
        .{ .out = "tt/", .extra = ",\"frames\":2,\"mode\":\"turntable\"" },
    };
    for (folder_cases) |case| {
        const result = try Export.call(&server, arena, &id, d, case.out, case.extra);
        try std.testing.expect(!isToolError(result));
        const info = try toolTextJson(arena, result);
        try std.testing.expectEqualStrings("png_sequence", info.get("actual_format").?.string);
        try std.testing.expectEqual(@as(i64, 2), info.get("frames_written").?.integer);
    }
    const hash_auto = try testHashFrames(io, gpa, try std.fmt.allocPrint(arena, "{s}/auto", .{d}), 2);
    const hash_ts = try testHashFrames(io, gpa, try std.fmt.allocPrint(arena, "{s}/ts", .{d}), 2);
    const hash_tt = try testHashFrames(io, gpa, try std.fmt.allocPrint(arena, "{s}/tt", .{d}), 2);
    try std.testing.expectEqual(hash_ts, hash_auto);
    try std.testing.expect(hash_tt != hash_auto);
    for ([_][]const u8{ "auto_frames", "ts_frames", "tt_frames" }) |sub| {
        try std.testing.expect(!testPathExists(io, try std.fmt.allocPrint(arena, "{s}/{s}", .{ d, sub })));
    }

    // `x.mp4` without `mode` is `timeseries`. No ffmpeg: a tool error by default
    // (012 FR-005b) that writes nothing ...
    {
        const result = try Export.call(&server, arena, &id, d, "x.mp4", ",\"frames\":2");
        try std.testing.expect(isToolError(result));
        const want = try std.fmt.allocPrint(arena, "zvr_export_media failed: ffmpeg not found. tried ffmpeg: option zvr-no-such-ffmpeg-binary-for-test. Set ffmpeg_fallback to \"png_sequence\" to write a PNG sequence ({s}/x_frames) instead.", .{d});
        try std.testing.expectEqualStrings(want, toolResultText(result));
        try std.testing.expect(!testPathExists(io, try std.fmt.allocPrint(arena, "{s}/x.mp4", .{d})));
        try std.testing.expect(!testPathExists(io, try std.fmt.allocPrint(arena, "{s}/x_frames", .{d})));
    }
    // ... and `ffmpeg_fallback: "fail"` is the same.
    {
        const result = try Export.call(&server, arena, &id, d, "x.mp4", ",\"frames\":2,\"ffmpeg_fallback\":\"fail\"");
        try std.testing.expect(isToolError(result));
        try std.testing.expect(std.mem.indexOf(u8, toolResultText(result), "ffmpeg_fallback") != null);
        try std.testing.expect(!testPathExists(io, try std.fmt.allocPrint(arena, "{s}/x_frames", .{d})));
    }
    // An unknown value is a tool error before anything is written.
    for ([_][]const u8{ "png_seq", "FALLBACK", "" }) |value| {
        const result = try Export.call(&server, arena, &id, d, "x.mp4", try std.fmt.allocPrint(arena, ",\"frames\":2,\"ffmpeg_fallback\":\"{s}\"", .{value}));
        try std.testing.expect(isToolError(result));
        const want = try std.fmt.allocPrint(arena, "zvr_export_media: invalid ffmpeg_fallback '{s}' (expected fail or png_sequence)", .{value});
        try std.testing.expectEqualStrings(want, toolResultText(result));
        try std.testing.expect(!testPathExists(io, try std.fmt.allocPrint(arena, "{s}/x_frames", .{d})));
    }
    // With `ffmpeg_fallback: "png_sequence"`: `x_frames`, as before 012.
    {
        const result = try Export.call(&server, arena, &id, d, "x.mp4", ",\"frames\":2,\"ffmpeg_fallback\":\"png_sequence\"");
        try std.testing.expect(!isToolError(result));
        const info = try toolTextJson(arena, result);
        try std.testing.expectEqualStrings("png_sequence", info.get("actual_format").?.string);
        try std.testing.expectEqualStrings("ffmpeg_not_found", info.get("fallback_reason").?.string);
        try std.testing.expect(info.get("encoder") == null);
        try std.testing.expect(info.get("svg_used_mode") == null);
        try std.testing.expectEqual(hash_ts, try testHashFrames(io, gpa, try std.fmt.allocPrint(arena, "{s}/x_frames", .{d}), 2));
    }

    // 012 FR-005b: the other two reasons, with a fake ffmpeg (a `/bin/sh` script)
    // that lists no libx265 (`codec: "h265"`), and one that exits 1 while
    // encoding. Nothing is left behind.
    if (builtin.os.tag == .linux) {
        const fake_ok = try std.fmt.allocPrint(arena, "{s}/ffmpeg-no-x265", .{d});
        try video_exporter.writeFakeFfmpeg(io, fake_ok, "cat > \"$out\"");
        const fake_fail = try std.fmt.allocPrint(arena, "{s}/ffmpeg-fails", .{d});
        try video_exporter.writeFakeFfmpeg(io, fake_fail, ": > \"$out\"\nhead -c 100000 > /dev/null\nexit 1");
        const fake_candidates = [_][1]ffmpeg_locator.Candidate{
            .{.{ .path = fake_ok, .source = .option }},
            .{.{ .path = fake_fail, .source = .option }},
        };
        for (&fake_candidates, [_][]const u8{ ",\"codec\":\"h265\"", "" }, [_][]const u8{ "ffmpeg has no encoder for h265", "ffmpeg failed while encoding" }) |*cands, extra, reason| {
            server.ffmpeg_candidates = cands;
            const result = try Export.call(&server, arena, &id, d, "y.mp4", try std.fmt.allocPrint(arena, ",\"frames\":2{s}", .{extra}));
            try std.testing.expect(isToolError(result));
            const want = try std.fmt.allocPrint(arena, "zvr_export_media failed: {s}. tried ffmpeg: option {s}. Set ffmpeg_fallback to \"png_sequence\" to write a PNG sequence ({s}/y_frames) instead.", .{ reason, cands[0].path, d });
            try std.testing.expectEqualStrings(want, toolResultText(result));
            try std.testing.expect(!testPathExists(io, try std.fmt.allocPrint(arena, "{s}/y.mp4", .{d})));
            try std.testing.expect(!testPathExists(io, try std.fmt.allocPrint(arena, "{s}/y_frames", .{d})));
        }
        server.ffmpeg_candidates = &missing_ffmpeg;
    }
    // A long unknown value is still named in full (not cut by a fixed buffer).
    {
        const long_value = try arena.alloc(u8, 600);
        @memset(long_value, 'x');
        const result = try Export.call(&server, arena, &id, d, "x.mp4", try std.fmt.allocPrint(arena, ",\"ffmpeg_fallback\":\"{s}\"", .{long_value}));
        const want = try std.fmt.allocPrint(arena, "zvr_export_media: invalid ffmpeg_fallback '{s}' (expected fail or png_sequence)", .{long_value});
        try std.testing.expectEqualStrings(want, toolResultText(result));
    }

    // SC-010-1 / T016 (changes 009's T045): without `frames`, a timeseries
    // (`mode: "timeseries"` or no `mode`) writes one frame per step of the shared
    // timeline; `turntable` keeps 60.
    try std.testing.expectEqual(@as(u32, 10), server.timelineTotal());
    for (
        [_][]const u8{ ",\"mode\":\"timeseries\"", "", ",\"mode\":\"turntable\"" },
        [_][]const u8{ "ts_all.gif", "auto_all.gif", "tt60.gif" },
        [_]u32{ server.timelineTotal(), server.timelineTotal(), 60 },
    ) |extra, out, want| {
        const result = try Export.call(&server, arena, &id, d, out, extra);
        try std.testing.expect(!isToolError(result));
        const info = try toolTextJson(arena, result);
        try std.testing.expectEqualStrings("gif", info.get("actual_format").?.string);
        try std.testing.expectEqual(@as(i64, want), info.get("frames_written").?.integer);
    }

    // SC-009-11: an unknown extension, or no extension on a path that is not a
    // folder, fails and writes nothing.
    for ([_][]const u8{ "x.xyz", "out" }, [_]bool{ false, true }) |out, hint| {
        for ([_][]const u8{ "", ",\"mode\":\"turntable\"" }) |extra| {
            const result = try Export.call(&server, arena, &id, d, out, extra);
            try std.testing.expect(isToolError(result));
            const path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ d, out });
            const want = try std.fmt.allocPrint(arena, "zvr_export_media failed: 出力の拡張子から形式を決められません: {s}（UnknownOutputExtension）。format で形式を指定してください。{s}", .{
                path,
                if (hint) "フォルダに書くときは、出力の末尾に / を付けてください。" else "",
            });
            try std.testing.expectEqualStrings(want, toolResultText(result));
            try std.testing.expect(!testPathExists(io, path));
            try std.testing.expect(!testPathExists(io, try std.fmt.allocPrint(arena, "{s}_frames", .{path})));
        }
    }

    // FR-016: `slice_sweep` and `png-seq` are still accepted.
    {
        const result = try Export.call(&server, arena, &id, d, "sweep", ",\"frames\":2,\"mode\":\"slice_sweep\",\"format\":\"png-seq\"");
        try std.testing.expect(!isToolError(result));
        const info = try toolTextJson(arena, result);
        try std.testing.expectEqualStrings("png_sequence", info.get("actual_format").?.string);
        try std.testing.expectEqual(@as(i64, 2), info.get("frames_written").?.integer);
        try std.testing.expectEqual(@as(u32, 2), try testCountFramesIn(io, try std.fmt.allocPrint(arena, "{s}/sweep_frames", .{d}), 2));
    }

    // SC-009-12: `fallback_reason` is always there, `svg_used_mode` only for SVG.
    const FieldCase = struct { out: []const u8, extra: []const u8, svg: bool };
    for ([_]FieldCase{
        .{ .out = "f.png", .extra = "", .svg = false },
        .{ .out = "f.svg", .extra = "", .svg = true },
        .{ .out = "f_anim.svg", .extra = ",\"frames\":2,\"mode\":\"turntable\"", .svg = true },
        .{ .out = "f.gif", .extra = ",\"frames\":2", .svg = false },
    }) |case| {
        const result = try Export.call(&server, arena, &id, d, case.out, case.extra);
        try std.testing.expect(!isToolError(result));
        const info = try toolTextJson(arena, result);
        try std.testing.expectEqualStrings("none", info.get("fallback_reason").?.string);
        try std.testing.expect(info.get("encoder") == null);
        try std.testing.expectEqual(case.svg, info.get("svg_used_mode") != null);
        try std.testing.expect(info.get("warnings").? == .array);
    }
    // `encoder` only when ffmpeg wrote the video.
    server.ffmpeg_candidates = default_ffmpeg;
    {
        const result = try Export.call(&server, arena, &id, d, "real.mp4", ",\"frames\":2,\"ffmpeg_fallback\":\"png_sequence\"");
        try std.testing.expect(!isToolError(result));
        const info = try toolTextJson(arena, result);
        const reason = info.get("fallback_reason").?.string;
        if (std.mem.eql(u8, info.get("actual_format").?.string, "mp4")) {
            try std.testing.expectEqualStrings("none", reason);
            try std.testing.expect(info.get("encoder").?.string.len > 0);
        } else {
            try std.testing.expect(!std.mem.eql(u8, reason, "none"));
            try std.testing.expect(info.get("encoder") == null);
        }
        try std.testing.expect(info.get("svg_used_mode") == null);
    }
    server.ffmpeg_candidates = &missing_ffmpeg;

    // 1 step: `x.mp4` without `mode` is `turntable`.
    {
        const args = try std.fmt.allocPrint(arena, "{{\"path\":{s}}}", .{try jsonStringAlloc(arena, try std.fmt.allocPrint(arena, "{s}/one.vtk", .{d}))});
        try std.testing.expect(!isToolError(try callToolResult(&server, arena, id, "zvr_load_dataset", args)));
        id += 1;
        try std.testing.expect(!isToolError(try Export.call(&server, arena, &id, d, "tt1/", ",\"frames\":2,\"mode\":\"turntable\"")));
        // `png-seq` is read as `png_sequence` (as `format: "png-seq"`).
        try std.testing.expect(!isToolError(try Export.call(&server, arena, &id, d, "one.mp4", ",\"frames\":2,\"ffmpeg_fallback\":\"PNG-SEQ\"")));
        try std.testing.expectEqual(
            try testHashFrames(io, gpa, try std.fmt.allocPrint(arena, "{s}/tt1", .{d}), 2),
            try testHashFrames(io, gpa, try std.fmt.allocPrint(arena, "{s}/one_frames", .{d}), 2),
        );
    }
    try std.testing.expectEqual(@as(u32, 0), server.vk.?.validationErrorCount());

    // `tools/list` keeps the spec's spellings.
    {
        const resp = try runLineAlloc(&server, arena, "{\"jsonrpc\":\"2.0\",\"id\":99,\"method\":\"tools/list\"}");
        const root = try std.json.parseFromSliceLeaky(std.json.Value, arena, resp, .{});
        const tool_list = root.object.get("result").?.object.get("tools").?.array.items;
        const export_tool = for (tool_list) |t| {
            if (std.mem.eql(u8, t.object.get("name").?.string, "zvr_export_media")) break t.object;
        } else return error.TestUnexpectedResult;
        const props = export_tool.get("inputSchema").?.object.get("properties").?.object;
        const Enum = struct {
            fn expect(p: std.json.ObjectMap, key: []const u8, want: []const []const u8) !void {
                const items = p.get(key).?.object.get("enum").?.array.items;
                try std.testing.expectEqual(want.len, items.len);
                for (want, items) |w, item| try std.testing.expectEqualStrings(w, item.string);
            }
        };
        try Enum.expect(props, "mode", &.{ "snapshot", "timeseries", "turntable", "slice-sweep" });
        try Enum.expect(props, "format", &.{ "png", "jpg", "ppm", "svg", "apng", "gif", "animated_svg", "png_sequence", "mp4", "webm", "mkv" });
        try Enum.expect(props, "ffmpeg_fallback", &.{ "fail", "png_sequence", "png-seq" });
        try std.testing.expectEqualStrings("string", props.get("ffmpeg_fallback").?.object.get("type").?.string);
    }
}

test "SC-010-1 (MCP, T016): frames has no upper bound; frames 0 and the tools/list schema" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var font_mf = try MappedFile.open(io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer font_mf.close();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeTestTetSeries(io, gpa, tmp.dir, "series10", 10);

    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const d = try tmpSubPath(io, tmp, "", &dir_buf);

    var server = McpServer.init(io, gpa, font_mf.data, true);
    defer server.deinit();
    {
        const args = try std.fmt.allocPrint(arena, "{{\"path\":{s}}}", .{try jsonStringAlloc(arena, try std.fmt.allocPrint(arena, "{s}/series10", .{d}))});
        try std.testing.expect(!isToolError(try callToolResult(&server, arena, 1, "zvr_load_dataset", args)));
    }

    // Without drawing: `"codec":"h264"` with a GIF fails right after
    // `validateConfig` (before Vulkan), so this sentence means the frame count
    // was accepted; a bound would say `Invalid export settings: InvalidExportConfig`.
    // 9999 was accepted before 010 too.
    const gif = try std.fmt.allocPrint(arena, "{s}/x.gif", .{d});
    const Case = struct { frames: []const u8, want: []const u8 };
    const codec_err = "'codec' requires mp4|webm|mkv output (resolved format: gif)";
    const cases = [_]Case{
        .{ .frames = "9999", .want = codec_err },
        .{ .frames = "10001", .want = codec_err },
        .{ .frames = "20000", .want = codec_err },
        .{ .frames = "4294967295", .want = codec_err },
        .{ .frames = "0", .want = "Export frames 0 out of range (must be >= 1)" },
        .{ .frames = "4294967296", .want = "Invalid 'frames' integer" },
    };
    for (cases, 2..) |case, id| {
        const args = try std.fmt.allocPrint(arena, "{{\"output_path\":{s},\"width\":64,\"height\":64,\"codec\":\"h264\",\"frames\":{s}}}", .{ try jsonStringAlloc(arena, gif), case.frames });
        const result = try callToolResult(&server, arena, @intCast(id), "zvr_export_media", args);
        try std.testing.expect(isToolError(result));
        if (!std.mem.eql(u8, case.want, toolResultText(result))) std.debug.print("frames {s}: {s}\n", .{ case.frames, toolResultText(result) });
        try std.testing.expectEqualStrings(case.want, toolResultText(result));
        try std.testing.expect(!testPathExists(io, gif));
    }

    // `tools/list`: `frames` has `minimum` 1 and no `maximum`; the other ranges stay.
    {
        const resp = try runLineAlloc(&server, arena, "{\"jsonrpc\":\"2.0\",\"id\":99,\"method\":\"tools/list\"}");
        const root = try std.json.parseFromSliceLeaky(std.json.Value, arena, resp, .{});
        const tool_list = root.object.get("result").?.object.get("tools").?.array.items;
        const export_tool = for (tool_list) |t| {
            if (std.mem.eql(u8, t.object.get("name").?.string, "zvr_export_media")) break t.object;
        } else return error.TestUnexpectedResult;
        const props = export_tool.get("inputSchema").?.object.get("properties").?.object;
        const frames = props.get("frames").?.object;
        try std.testing.expectEqualStrings("integer", frames.get("type").?.string);
        try std.testing.expectEqual(@as(i64, 1), frames.get("minimum").?.integer);
        try std.testing.expect(frames.get("maximum") == null);
        const Range = struct { key: []const u8, min: i64, max: i64 };
        for ([_]Range{
            .{ .key = "width", .min = 64, .max = 7680 },
            .{ .key = "height", .min = 64, .max = 4320 },
            .{ .key = "fps", .min = 1, .max = 120 },
            .{ .key = "jpg_quality", .min = 1, .max = 100 },
            .{ .key = "crf", .min = 0, .max = 63 },
            .{ .key = "loop", .min = 0, .max = 65535 },
        }) |r| {
            const p = props.get(r.key).?.object;
            try std.testing.expectEqual(r.min, p.get("minimum").?.integer);
            try std.testing.expectEqual(r.max, p.get("maximum").?.integer);
        }
    }
}

/// Number of PNG frames `frame_0000.png`, `frame_0001.png`, .. in `dir`;
/// `total_frames` only sets the digits of the names (`sequenceFramePath`).
fn testCountFramesIn(io: std.Io, dir: []const u8, total_frames: u32) !u32 {
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var n: u32 = 0;
    while (true) : (n += 1) {
        const p = try video_exporter.sequenceFramePath(&buf, dir, total_frames, n);
        if (!testPathExists(io, p)) return n;
    }
}

// SC-011-3 (T009): the MCP answers and PNGs before 011, taken from the 010 tree.
// 011 adds `"grid_floor":false,"bounding_box":false` at the end of `display`
// and two properties to the `zvr_set_display` schema (`contracts/cli-and-mcp.md`
// 2 節); `sc011_3StripDisplay` and `sc011_3ToolsListHash` drop exactly those,
// so the constants hold before and after the change.
const sc011_3_set_display_default =
    \\{"representation":"auto","theme":"dark","background":"theme","background_preset":"theme_linked","bg_color_rgb":[0.08627451211214066,0.09019608050584793,0.10196078568696976],"point_size":5,"line_width":1.5,"active_scalar":null,"active_scalar_range":null}
;
const sc011_3_set_display_point_size =
    \\{"representation":"auto","theme":"dark","background":"theme","background_preset":"theme_linked","bg_color_rgb":[0.08627451211214066,0.09019608050584793,0.10196078568696976],"point_size":4,"line_width":1.5,"active_scalar":null,"active_scalar_range":null}
;
const sc011_3_tools_list: u64 = 0x151d7c85a24006b0;
const sc011_3_snapshot_json: u64 = 0x2a937beedda4efb7;
const sc011_3_snapshot_png: u64 = 0x57264a0af25ab712;
const sc011_3_export_png: u64 = 0x57264a0af25ab712;

/// The tail 011 adds to every `display` object (`contracts/cli-and-mcp.md` 2.2).
const sc011_3_display_tail = ",\"grid_floor\":false,\"bounding_box\":false}";

/// Returns `text` with each `display` tail that 011 adds replaced by `}`.
fn sc011_3StripDisplay(arena: std.mem.Allocator, text: []const u8) ![]u8 {
    return std.mem.replaceOwned(u8, arena, text, sc011_3_display_tail, "}");
}

/// Hashes a `tools/list` response after dropping `grid_floor` and
/// `bounding_box` from the `zvr_set_display` schema (`contracts/cli-and-mcp.md` 2.3)
/// and the `ffmpeg_fallback` that 012 adds to `zvr_export_media` (012
/// `contracts/cli-and-mcp.md` 3).
fn sc011_3ToolsListHash(arena: std.mem.Allocator, resp: []const u8) !u64 {
    const root = try std.json.parseFromSliceLeaky(std.json.Value, arena, resp, .{});
    for (root.object.get("result").?.object.get("tools").?.array.items) |tool| {
        const name = tool.object.get("name").?.string;
        var props = &tool.object.getPtr("inputSchema").?.object.getPtr("properties").?.object;
        if (std.mem.eql(u8, name, "zvr_export_media")) _ = props.orderedRemove("ffmpeg_fallback");
        if (std.mem.eql(u8, name, "zvr_configure_comparison")) {
            _ = props.orderedRemove("time_sync");
            if (tool.object.getPtr("description")) |desc| {
                desc.* = .{ .string = "Configure multi-simulation comparison: overlay or synchronized side-by-side layout, unified or per-layer color scale, the comparison stats HUD, and automatic +X spacing or reset of layer offsets." };
            }
        }
        if (!std.mem.eql(u8, name, "zvr_set_display")) continue;
        _ = props.orderedRemove("grid_floor");
        _ = props.orderedRemove("bounding_box");
    }
    const text = try std.json.Stringify.valueAlloc(arena, root, .{});
    return std.hash.Wyhash.hash(0, text);
}

/// Returns the PNG of the first `image` content item of a tool result.
fn sc011_3ImageAlloc(arena: std.mem.Allocator, result: std.json.ObjectMap) ![]u8 {
    for (result.get("content").?.array.items) |item| {
        if (!std.mem.eql(u8, item.object.get("type").?.string, "image")) continue;
        const b64 = item.object.get("data").?.string;
        const bytes = try arena.alloc(u8, try std.base64.standard.Decoder.calcSizeForSlice(b64));
        try std.base64.standard.Decoder.decode(bytes, b64);
        return bytes;
    }
    return error.TestUnexpectedResult;
}

/// Returns the text of the first `text` content item of a tool result.
fn sc011_3Text(result: std.json.ObjectMap) ![]const u8 {
    for (result.get("content").?.array.items) |item| {
        if (std.mem.eql(u8, item.object.get("type").?.string, "text")) return item.object.get("text").?.string;
    }
    return error.TestUnexpectedResult;
}

test "SC-011-3 (MCP, T009): tools/list, zvr_set_display, zvr_render_snapshot, and zvr_export_media match the 010 baseline" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var font_mf = try MappedFile.open(io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer font_mf.close();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "t009.vtk", .data = sample_vtk_step1 });
    var vtk_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const vtk_path = try tmpSubPath(io, tmp, "t009.vtk", &vtk_buf);
    var png_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const png_path = try tmpSubPath(io, tmp, "t009.png", &png_buf);

    var server = McpServer.init(io, gpa, font_mf.data, true);
    defer server.deinit();

    const load_args = try std.fmt.allocPrint(arena, "{{\"path\":{s}}}", .{try jsonStringAlloc(arena, vtk_path)});
    try std.testing.expect(!isToolError(try callToolResult(&server, arena, 1, "zvr_load_dataset", load_args)));

    const tools_resp = try runLineAlloc(&server, arena, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}");
    const set_default = try sc011_3Text(try callToolResult(&server, arena, 3, "zvr_set_display", "{}"));
    const set_point = try sc011_3Text(try callToolResult(&server, arena, 4, "zvr_set_display", "{\"point_size\":4}"));
    const snap = try callToolResult(&server, arena, 5, "zvr_render_snapshot", "{\"width\":640,\"height\":360}");
    const export_args = try std.fmt.allocPrint(arena, "{{\"output_path\":{s},\"width\":640,\"height\":360}}", .{try jsonStringAlloc(arena, png_path)});
    try std.testing.expect(!isToolError(try callToolResult(&server, arena, 6, "zvr_export_media", export_args)));
    try std.testing.expectEqual(@as(u32, 0), server.vk.?.validationErrorCount());

    const snap_json = try sc011_3StripDisplay(arena, try sc011_3Text(snap));
    const Got = struct { name: []const u8, got: u64, want: u64 };
    const cases = [_]Got{
        .{ .name = "tools_list", .got = try sc011_3ToolsListHash(arena, tools_resp), .want = sc011_3_tools_list },
        .{ .name = "snapshot_json", .got = std.hash.Wyhash.hash(0, snap_json), .want = sc011_3_snapshot_json },
        .{ .name = "snapshot_png", .got = std.hash.Wyhash.hash(0, try sc011_3ImageAlloc(arena, snap)), .want = sc011_3_snapshot_png },
        .{ .name = "export_png", .got = std.hash.Wyhash.hash(0, try tmp.dir.readFileAlloc(io, "t009.png", arena, .limited(16 * 1024 * 1024))), .want = sc011_3_export_png },
    };
    var mismatch = false;
    for (cases) |c| if (c.got != c.want) {
        std.debug.print("sc011_3 {s}: got 0x{x:0>16}, want 0x{x:0>16}\n", .{ c.name, c.got, c.want });
        mismatch = true;
    };
    if (mismatch) std.debug.print("sc011_3 snapshot_json: {s}\n", .{snap_json});
    try std.testing.expectEqualStrings(sc011_3_set_display_default, try sc011_3StripDisplay(arena, set_default));
    try std.testing.expectEqualStrings(sc011_3_set_display_point_size, try sc011_3StripDisplay(arena, set_point));
    try std.testing.expect(!mismatch);

    // The strip removes exactly what 011 adds and nothing of the 010 answer:
    // the 010 text with the 011 additions put in comes back to the same value.
    try std.testing.expectEqualStrings(sc011_3_set_display_default, try sc011_3StripDisplay(arena, sc011_3_set_display_default));
    {
        const grown = try std.mem.concat(arena, u8, &.{ sc011_3_set_display_default[0 .. sc011_3_set_display_default.len - 1], sc011_3_display_tail });
        try std.testing.expectEqualStrings(sc011_3_set_display_default, try sc011_3StripDisplay(arena, grown));
        // `true` is a real change, not the 011 default: it is not stripped.
        const on = try std.mem.concat(arena, u8, &.{ sc011_3_set_display_default[0 .. sc011_3_set_display_default.len - 1], ",\"grid_floor\":true,\"bounding_box\":false}" });
        try std.testing.expect(!std.mem.eql(u8, sc011_3_set_display_default, try sc011_3StripDisplay(arena, on)));
    }
    // The check holds both before and after T049 adds the two properties
    // (decided by the conductor): `base` is the answer without them, and after
    // T049 the real answer must be `base` with them put in.
    {
        const schema_end = "\"line_width\":{\"type\":\"number\",\"minimum\":1,\"maximum\":8}}";
        const added = ",\"grid_floor\":{\"type\":\"boolean\",\"description\":\"Draw a grid floor under the visible layers.\"},\"bounding_box\":{\"type\":\"boolean\",\"description\":\"Draw the bounding box of the visible layers.\"}}";
        const schema_end_grown = try std.mem.concat(arena, u8, &.{ schema_end[0 .. schema_end.len - 1], added });
        const before_count = std.mem.count(u8, tools_resp, schema_end);
        const after_count = std.mem.count(u8, tools_resp, schema_end_grown);
        try std.testing.expectEqual(@as(usize, 1), before_count + after_count);
        const base = try std.mem.replaceOwned(u8, arena, tools_resp, schema_end_grown, schema_end);
        const grown = try std.mem.replaceOwned(u8, arena, base, schema_end, schema_end_grown);
        try std.testing.expect(!std.mem.eql(u8, base, grown));
        if (after_count == 1) try std.testing.expectEqualStrings(grown, tools_resp);
        const base_hash = try sc011_3ToolsListHash(arena, base);
        try std.testing.expectEqual(base_hash, try sc011_3ToolsListHash(arena, grown));
        try std.testing.expectEqual(base_hash, try sc011_3ToolsListHash(arena, tools_resp));
    }
}

/// Returns the text of a tool error result (`isError: true`).
fn t046ErrorText(result: std.json.ObjectMap) ![]const u8 {
    try std.testing.expect(isToolError(result));
    return sc011_3Text(result);
}

test "T046 (green in T049): zvr_set_display grid_floor and bounding_box set, keep, and reject; display ends with both (FR-014, contracts/cli-and-mcp.md 2.1-2.2)" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var server = McpServer.init(io, gpa, &.{}, true);
    defer server.deinit();

    // Each answer is the `display` object; its last two fields are the guides,
    // after `active_scalar_range` (`contracts/cli-and-mcp.md` 2.2).
    const Step = struct { args: []const u8, tail: []const u8, grid: bool, box: bool };
    const steps = [_]Step{
        // Nothing given: the start values `false` are still written.
        .{ .args = "{}", .tail = "\"active_scalar_range\":null,\"grid_floor\":false,\"bounding_box\":false}", .grid = false, .box = false },
        .{ .args = "{\"grid_floor\":true}", .tail = "\"active_scalar_range\":null,\"grid_floor\":true,\"bounding_box\":false}", .grid = true, .box = false },
        // Omitted: each keeps its value.
        .{ .args = "{\"point_size\":4}", .tail = "\"active_scalar_range\":null,\"grid_floor\":true,\"bounding_box\":false}", .grid = true, .box = false },
        // `null` is the same as omitted, as for the other fields (`getOptionalBool`).
        .{ .args = "{\"grid_floor\":null}", .tail = "\"active_scalar_range\":null,\"grid_floor\":true,\"bounding_box\":false}", .grid = true, .box = false },
        .{ .args = "{\"bounding_box\":true}", .tail = "\"active_scalar_range\":null,\"grid_floor\":true,\"bounding_box\":true}", .grid = true, .box = true },
        .{ .args = "{\"grid_floor\":false,\"bounding_box\":false}", .tail = "\"active_scalar_range\":null,\"grid_floor\":false,\"bounding_box\":false}", .grid = false, .box = false },
        .{ .args = "{\"bounding_box\":true,\"theme\":\"light\"}", .tail = "\"active_scalar_range\":null,\"grid_floor\":false,\"bounding_box\":true}", .grid = false, .box = true },
    };
    for (steps, 0..) |s, n| {
        const result = try callToolResult(&server, arena, @intCast(10 + n), "zvr_set_display", s.args);
        try std.testing.expect(!isToolError(result));
        const text = try sc011_3Text(result);
        if (!std.mem.endsWith(u8, text, s.tail)) {
            std.debug.print("T046 zvr_set_display {s}: {s}\n", .{ s.args, text });
            return error.TestUnexpectedResult;
        }
        // Exactly one of each field, so they are not also written elsewhere.
        try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, text, "\"grid_floor\":"));
        try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, text, "\"bounding_box\":"));
        try std.testing.expectEqual(s.grid, server.display.show_grid_floor);
        try std.testing.expectEqual(s.box, server.display.show_bounds_box);
    }

    // A value that is not a boolean is the same kind of error as the other
    // fields, and nothing changes (every argument is checked first).
    const before = server.display;
    const Bad = struct { args: []const u8, message: []const u8 };
    const bads = [_]Bad{
        .{ .args = "{\"grid_floor\":\"yes\"}", .message = "Invalid 'grid_floor' boolean" },
        .{ .args = "{\"grid_floor\":1}", .message = "Invalid 'grid_floor' boolean" },
        .{ .args = "{\"bounding_box\":\"true\"}", .message = "Invalid 'bounding_box' boolean" },
        .{ .args = "{\"bounding_box\":0}", .message = "Invalid 'bounding_box' boolean" },
        .{ .args = "{\"point_size\":7,\"grid_floor\":true,\"bounding_box\":[]}", .message = "Invalid 'bounding_box' boolean" },
    };
    for (bads, 0..) |b, n| {
        const msg = try t046ErrorText(try callToolResult(&server, arena, @intCast(30 + n), "zvr_set_display", b.args));
        if (!std.mem.eql(u8, msg, b.message)) {
            std.debug.print("T046 zvr_set_display {s}: {s}\n", .{ b.args, msg });
            return error.TestUnexpectedResult;
        }
        try std.testing.expectEqual(before, server.display);
    }
}

test "T046 (green in T049): tools/list adds only grid_floor and bounding_box to the zvr_set_display schema (contracts/cli-and-mcp.md 2.1, 2.3)" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var server = McpServer.init(io, gpa, &.{}, true);
    defer server.deinit();
    // `id` 2, as in the T009 test, so the whole answer can be compared with `sc011_3_tools_list`.
    const resp = try runLineAlloc(&server, arena, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}");

    const root = try std.json.parseFromSliceLeaky(std.json.Value, arena, resp, .{});
    var props: ?std.json.ObjectMap = null;
    for (root.object.get("result").?.object.get("tools").?.array.items) |tool| {
        if (std.mem.eql(u8, tool.object.get("name").?.string, "zvr_set_display")) {
            props = tool.object.get("inputSchema").?.object.get("properties").?.object;
        }
    }
    const p = props orelse return error.TestUnexpectedResult;
    const Want = struct { key: []const u8, description: []const u8 };
    const wants = [_]Want{
        .{ .key = "grid_floor", .description = "Draw a grid floor under the visible layers." },
        .{ .key = "bounding_box", .description = "Draw the bounding box of the visible layers." },
    };
    for (wants) |w| {
        const prop = (p.get(w.key) orelse {
            std.debug.print("T046 tools/list: zvr_set_display has no '{s}'\n", .{w.key});
            return error.TestUnexpectedResult;
        }).object;
        try std.testing.expectEqual(@as(usize, 2), prop.count());
        try std.testing.expectEqualStrings("boolean", prop.get("type").?.string);
        try std.testing.expectEqualStrings(w.description, prop.get("description").?.string);
    }
    // The 6 properties of 010 and the two of 011.
    try std.testing.expectEqual(@as(usize, 8), p.count());
    // Without the two, the whole list is the one of 010 (`sc011_3_tools_list`, T009).
    try std.testing.expectEqual(sc011_3_tools_list, try sc011_3ToolsListHash(arena, resp));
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

test "T046 (green in T047, T049): zvr_export_media after zvr_set_display turns the guides on writes the PNG of the GUI export (SC-011-10)" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var font_mf = try MappedFile.open(io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer font_mf.close();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "step_00.vtk", .data = t046_cube_vtk });
    var vtk_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const vtk_path = try tmpSubPath(io, tmp, "step_00.vtk", &vtk_buf);
    var png_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const png_path = try tmpSubPath(io, tmp, "guides.png", &png_buf);

    var server = McpServer.init(io, gpa, font_mf.data, true);
    defer server.deinit();

    // The view of the load (`contracts/cli-and-mcp.md` 3, T044).
    const load_args = try std.fmt.allocPrint(arena, "{{\"path\":{s}}}", .{try jsonStringAlloc(arena, vtk_path)});
    try std.testing.expect(!isToolError(try callToolResult(&server, arena, 1, "zvr_load_dataset", load_args)));
    const set = try sc011_3Text(try callToolResult(&server, arena, 2, "zvr_set_display", "{\"grid_floor\":true,\"bounding_box\":true}"));
    try std.testing.expect(std.mem.endsWith(u8, set, ",\"grid_floor\":true,\"bounding_box\":true}"));

    // `zvr_render_snapshot` writes the same tail in its `display`.
    const snap = try toolTextJson(arena, try callToolResult(&server, arena, 3, "zvr_render_snapshot", "{\"width\":64,\"height\":64,\"show_hud\":false}"));
    const display = snap.get("display").?.object;
    try std.testing.expect(display.get("grid_floor").?.bool);
    try std.testing.expect(display.get("bounding_box").?.bool);
    try std.testing.expectEqualStrings("bounding_box", display.keys()[display.count() - 1]);
    try std.testing.expectEqualStrings("grid_floor", display.keys()[display.count() - 2]);

    const export_args = try std.fmt.allocPrint(arena, "{{\"output_path\":{s},\"width\":64,\"height\":64,\"show_hud\":false}}", .{try jsonStringAlloc(arena, png_path)});
    try std.testing.expect(!isToolError(try callToolResult(&server, arena, 4, "zvr_export_media", export_args)));
    try std.testing.expectEqual(@as(u32, 0), server.vk.?.validationErrorCount());
    const got = std.hash.Wyhash.hash(0, try tmp.dir.readFileAlloc(io, "guides.png", arena, .limited(16 * 1024 * 1024)));
    if (got != sc011_10_png_guides_on) {
        std.debug.print("sc011_10 zvr_export_media: got 0x{x:0>16}, want 0x{x:0>16}\n", .{ got, sc011_10_png_guides_on });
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

test "T049 fix: zvr_render_snapshot and zvr_export_media with a slice keep the guide range before the cut (FR-014, spec Edge Cases)" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var font_mf = try MappedFile.open(io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer font_mf.close();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "step_00.vtk", .data = t046_cube_vtk });
    var vtk_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const vtk_path = try tmpSubPath(io, tmp, "step_00.vtk", &vtk_buf);

    var server = McpServer.init(io, gpa, font_mf.data, true);
    defer server.deinit();
    const load_args = try std.fmt.allocPrint(arena, "{{\"path\":{s}}}", .{try jsonStringAlloc(arena, vtk_path)});
    try std.testing.expect(!isToolError(try callToolResult(&server, arena, 1, "zvr_load_dataset", load_args)));
    try std.testing.expect(!isToolError(try callToolResult(&server, arena, 2, "zvr_set_display", "{\"bounding_box\":true}")));

    const cube: soa.BoundingBox = .{ .min = .{ -1, -1, -1 }, .max = .{ 1, 1, 1 } };
    const Shot = struct { name: []const u8, slice: []const u8 };
    const shots = [_]Shot{
        .{ .name = "whole", .slice = "{\"enabled\":false}" },
        // y = 0 cuts the cube to a flat cross-section.
        .{ .name = "sliced", .slice = "{\"enabled\":true,\"axis\":\"y\",\"normalized_pos\":0.5}" },
    };
    var rows: [shots.len]?[2]usize = undefined;
    for (shots, 0..) |s, n| {
        const id: u32 = @intCast(10 + 10 * n);
        try std.testing.expect(!isToolError(try callToolResult(&server, arena, id, "zvr_set_slice", s.slice)));
        try std.testing.expect(!isToolError(try callToolResult(&server, arena, id + 1, "zvr_render_snapshot", "{\"width\":64,\"height\":64,\"show_hud\":false}")));
        const after_snapshot = server.vk.?.unionVisibleGuideBBox().?;
        try std.testing.expectEqual(cube, after_snapshot);

        const sub = try std.fmt.allocPrint(arena, "{s}.ppm", .{s.name});
        var out_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const out = try tmpSubPath(io, tmp, sub, &out_buf);
        const export_args = try std.fmt.allocPrint(arena, "{{\"output_path\":{s},\"width\":64,\"height\":64,\"show_hud\":false}}", .{try jsonStringAlloc(arena, out)});
        const res = try callToolResult(&server, arena, id + 2, "zvr_export_media", export_args);
        if (isToolError(res)) std.debug.print("T049 fix {s}: {s}\n", .{ s.name, try sc011_3Text(res) });
        try std.testing.expect(!isToolError(res));
        const after_export = server.vk.?.unionVisibleGuideBBox().?;
        try std.testing.expectEqual(cube, after_export);
        rows[n] = try t049FixDrawnRows(try tmp.dir.readFileAlloc(io, sub, arena, .limited(1024 * 1024)));
        std.debug.print("T049 fix {s}: rows {any}\n", .{ s.name, rows[n] });
    }
    // The box of the cut reaches the same rows as the box of the whole cube...
    try std.testing.expectEqual(rows[0].?, rows[1].?);
    // ...and the flat cross-section alone does not, so the slice is in the
    // export and the rows come from the box.
    {
        try std.testing.expect(!isToolError(try callToolResult(&server, arena, 40, "zvr_set_display", "{\"bounding_box\":false}")));
        var out_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const out = try tmpSubPath(io, tmp, "sliced_no_box.ppm", &out_buf);
        const export_args = try std.fmt.allocPrint(arena, "{{\"output_path\":{s},\"width\":64,\"height\":64,\"show_hud\":false}}", .{try jsonStringAlloc(arena, out)});
        try std.testing.expect(!isToolError(try callToolResult(&server, arena, 41, "zvr_export_media", export_args)));
        const no_box = (try t049FixDrawnRows(try tmp.dir.readFileAlloc(io, "sliced_no_box.ppm", arena, .limited(1024 * 1024)))).?;
        std.debug.print("T049 fix sliced_no_box: rows {any}\n", .{no_box});
        try std.testing.expect(no_box[0] > rows[0].?[0] or no_box[1] < rows[0].?[1]);
    }
    try std.testing.expectEqual(@as(u32, 0), server.vk.?.validationErrorCount());
}

/// The wide plate of `tmp/q8/wide.vtk` (x 0..4, y 0..1, z 0; 40 x 10 quads,
/// point scalar `x`) used for `FR-032` / `FR-033` (SC-011-12, SC-011-13).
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

const T052Image = struct { width: usize, height: usize, rgba: []const u8 };

/// Decodes a PNG of `png_writer` at a level that uses filter 0 on every row
/// (8-bit RGBA, not interlaced, `store` / `fast` / `default`).
fn t052DecodePng(arena: std.mem.Allocator, png: []const u8) !T052Image {
    if (png.len < 8 or !std.mem.eql(u8, png[0..8], "\x89PNG\r\n\x1a\n")) return error.TestUnexpectedResult;
    var pos: usize = 8;
    var width: usize = 0;
    var height: usize = 0;
    var idat: std.ArrayList(u8) = .empty;
    while (pos + 12 <= png.len) {
        const len = std.mem.readInt(u32, png[pos..][0..4], .big);
        const kind = png[pos + 4 ..][0..4];
        const data = png[pos + 8 .. pos + 8 + len];
        if (std.mem.eql(u8, kind, "IHDR")) {
            width = std.mem.readInt(u32, data[0..4], .big);
            height = std.mem.readInt(u32, data[4..8], .big);
            if (data[8] != 8 or data[9] != 6 or data[12] != 0) return error.TestUnexpectedResult;
        } else if (std.mem.eql(u8, kind, "IDAT")) {
            try idat.appendSlice(arena, data);
        }
        pos += 12 + len;
    }
    const window = try arena.alloc(u8, std.compress.flate.max_window_len);
    var in_reader: std.Io.Reader = .fixed(idat.items);
    var decompress: std.compress.flate.Decompress = .init(&in_reader, .zlib, window);
    var raw: std.Io.Writer.Allocating = .init(arena);
    _ = try decompress.reader.streamRemaining(&raw.writer);
    const rows = raw.written();
    const row_bytes = width * 4;
    if (rows.len != (row_bytes + 1) * height) return error.TestUnexpectedResult;
    const rgba = try arena.alloc(u8, row_bytes * height);
    for (0..height) |y| {
        const row = rows[y * (row_bytes + 1) ..][0 .. row_bytes + 1];
        if (row[0] != 0) return error.TestUnexpectedResult;
        @memcpy(rgba[y * row_bytes ..][0..row_bytes], row[1..]);
    }
    return .{ .width = width, .height = height, .rgba = rgba };
}

/// Pixels of column `x` that differ from the top-left pixel (the background).
fn t052ColumnInk(img: T052Image, x: usize) usize {
    const bg = img.rgba[0..4];
    var n: usize = 0;
    for (0..img.height) |y| {
        const o = (y * img.width + x) * 4;
        if (!std.mem.eql(u8, img.rgba[o .. o + 4], bg)) n += 1;
    }
    return n;
}

/// Rows `[top, bottom]` that hold a pixel other than the background.
fn t052InkRows(img: T052Image) ?[2]usize {
    var top: ?usize = null;
    var bottom: usize = 0;
    for (0..img.height) |y| {
        const row = img.rgba[y * img.width * 4 ..][0 .. img.width * 4];
        var ink = false;
        var x: usize = 0;
        while (x < img.width) : (x += 1) {
            if (!std.mem.eql(u8, row[x * 4 ..][0..4], img.rgba[0..4])) ink = true;
        }
        if (ink) {
            if (top == null) top = y;
            bottom = y;
        }
    }
    return if (top) |t| .{ t, bottom } else null;
}

test "T052 (green in T054): drawCamera multiplies the fitted distance once by fitScale of the drawn aspect; side-by-side uses the narrowest pane (FR-032, FR-033)" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "wide.vtk", .data = try t052WidePlateVtk(arena) });
    var vtk_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const vtk_path = try jsonStringAlloc(arena, try tmpSubPath(io, tmp, "wide.vtk", &vtk_buf));

    var server = McpServer.init(io, gpa, &.{}, true);
    defer server.deinit();
    try std.testing.expect(!isToolError(try callToolResult(&server, arena, 1, "zvr_load_dataset", try std.fmt.allocPrint(arena, "{{\"path\":{s}}}", .{vtk_path}))));
    try std.testing.expect(!isToolError(try callToolResult(&server, arena, 2, "zvr_set_camera", "{\"preset\":\"front\",\"zoom\":2}")));
    const cam = server.cam;

    // 0.9626 and wider: the camera as is, to the bit.
    for ([_][2]u32{ .{ 1280, 720 }, .{ 1280, 800 }, .{ 640, 360 }, .{ 64, 64 } }) |wh| {
        try std.testing.expectEqual(cam, server.drawCamera(wh[0], wh[1]));
    }
    // Narrower: only the distance changes, by k(a) once (the zoom stays in `cam`).
    const Case = struct { w: u32, h: u32 };
    for ([_]Case{ .{ .w = 720, .h = 1280 }, .{ .w = 600, .h = 800 }, .{ .w = 64, .h = 128 } }) |c| {
        const got = server.drawCamera(c.w, c.h);
        const k = camera.fitScale(@as(f32, @floatFromInt(c.w)) / @as(f32, @floatFromInt(c.h)), cam.fov_y_rad);
        try std.testing.expect(k > 1.0);
        try std.testing.expectApproxEqRel(cam.distance * k, got.distance, 1e-6);
        var same = got;
        same.distance = cam.distance;
        try std.testing.expectEqual(cam, same);
    }

    // Side-by-side with two visible layers: 1280x720 has panes 640x720 (0.89).
    try std.testing.expect(!isToolError(try callToolResult(&server, arena, 3, "zvr_add_layer", try std.fmt.allocPrint(arena, "{{\"path\":{s}}}", .{vtk_path}))));
    try std.testing.expect(!isToolError(try callToolResult(&server, arena, 4, "zvr_configure_comparison", "{\"layout\":\"side-by-side\"}")));
    try std.testing.expectApproxEqRel(@as(f32, 640.0 / 720.0), server.drawAspect(1280, 720), 1e-6);
    const pane_k = camera.fitScale(640.0 / 720.0, cam.fov_y_rad);
    try std.testing.expect(pane_k > 1.0);
    try std.testing.expectApproxEqRel(cam.distance * pane_k, server.drawCamera(1280, 720).distance, 1e-6);
    // Back to overlay: the whole image again.
    try std.testing.expect(!isToolError(try callToolResult(&server, arena, 5, "zvr_configure_comparison", "{\"layout\":\"overlay\"}")));
    try std.testing.expectEqual(cam, server.drawCamera(1280, 720));
}

test "T052 (green in T054): zvr_render_snapshot at 720x1280 after preset front keeps both ends of the wide plate inside (FR-032, SC-011-12)" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var font_mf = try MappedFile.open(io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer font_mf.close();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "wide.vtk", .data = try t052WidePlateVtk(arena) });
    var vtk_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const vtk_path = try jsonStringAlloc(arena, try tmpSubPath(io, tmp, "wide.vtk", &vtk_buf));

    var server = McpServer.init(io, gpa, font_mf.data, true);
    defer server.deinit();
    try std.testing.expect(!isToolError(try callToolResult(&server, arena, 1, "zvr_load_dataset", try std.fmt.allocPrint(arena, "{{\"path\":{s}}}", .{vtk_path}))));
    try std.testing.expect(!isToolError(try callToolResult(&server, arena, 2, "zvr_set_camera", "{\"preset\":\"front\"}")));
    const snap = try callToolResult(&server, arena, 3, "zvr_render_snapshot", "{\"width\":720,\"height\":1280,\"show_hud\":false}");
    try std.testing.expect(!isToolError(snap));
    const img = try t052DecodePng(arena, try sc011_3ImageAlloc(arena, snap));
    try std.testing.expectEqual(@as(usize, 720), img.width);
    const left = t052ColumnInk(img, 0);
    const right = t052ColumnInk(img, img.width - 1);
    const rows = t052InkRows(img);
    if (left != 0 or right != 0 or rows == null) {
        std.debug.print("T052 snapshot 720x1280: plate pixels in the left column {d}, right column {d}, rows {any}\n", .{ left, right, rows });
        return error.TestUnexpectedResult;
    }
    try std.testing.expectEqual(@as(u32, 0), server.vk.?.validationErrorCount());
}

test "T052 (green in T054): with preset front and zoom 2 or 1, zvr_render_snapshot and zvr_export_media draw the same pixels at 1280x800 (FR-033, SC-011-13)" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var font_mf = try MappedFile.open(io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
    defer font_mf.close();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "wide.vtk", .data = try t052WidePlateVtk(arena) });
    var vtk_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const vtk_path = try jsonStringAlloc(arena, try tmpSubPath(io, tmp, "wide.vtk", &vtk_buf));

    var server = McpServer.init(io, gpa, font_mf.data, true);
    defer server.deinit();
    try std.testing.expect(!isToolError(try callToolResult(&server, arena, 1, "zvr_load_dataset", try std.fmt.allocPrint(arena, "{{\"path\":{s}}}", .{vtk_path}))));

    const Zoom = struct { args: []const u8, name: []const u8 };
    const zooms = [_]Zoom{
        .{ .args = "{\"preset\":\"front\",\"zoom\":2}", .name = "zoom2" },
        .{ .args = "{\"zoom\":1}", .name = "zoom1" },
    };
    var heights: [zooms.len]usize = undefined;
    for (zooms, 0..) |z, n| {
        const id: u32 = @intCast(10 + 10 * n);
        try std.testing.expect(!isToolError(try callToolResult(&server, arena, id, "zvr_set_camera", z.args)));
        const snap = try callToolResult(&server, arena, id + 1, "zvr_render_snapshot", "{\"width\":1280,\"height\":800,\"show_hud\":false}");
        try std.testing.expect(!isToolError(snap));
        const snap_img = try t052DecodePng(arena, try sc011_3ImageAlloc(arena, snap));

        const sub = try std.fmt.allocPrint(arena, "{s}.png", .{z.name});
        var out_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const out = try jsonStringAlloc(arena, try tmpSubPath(io, tmp, sub, &out_buf));
        const res = try callToolResult(&server, arena, id + 2, "zvr_export_media", try std.fmt.allocPrint(arena, "{{\"output_path\":{s},\"width\":1280,\"height\":800,\"mode\":\"snapshot\",\"show_hud\":false}}", .{out}));
        try std.testing.expect(!isToolError(res));
        const export_img = try t052DecodePng(arena, try tmp.dir.readFileAlloc(io, sub, arena, .limited(64 * 1024 * 1024)));

        const snap_rows = t052InkRows(snap_img).?;
        const export_rows = t052InkRows(export_img).?;
        heights[n] = snap_rows[1] - snap_rows[0] + 1;
        if (!std.mem.eql(u8, snap_img.rgba, export_img.rgba)) {
            std.debug.print("T052 {s}: zvr_render_snapshot rows {any}, zvr_export_media rows {any}\n", .{ z.name, snap_rows, export_rows });
            return error.TestUnexpectedResult;
        }
    }
    // zoom 2 draws the plate about twice as tall as zoom 1 (the 010 report: 346 px and 174 px).
    std.debug.print("T052 plate heights: zoom 2 {d} px, zoom 1 {d} px\n", .{ heights[0], heights[1] });
    try std.testing.expect(heights[0] > heights[1] * 19 / 10 and heights[0] < heights[1] * 21 / 10);
    try std.testing.expectEqual(@as(u32, 0), server.vk.?.validationErrorCount());
}

test "pin (refactor step 6): legacyDatasetLabel, computeTopologySummary, writeTopologyJson, and recommendedRepresentation" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    try std.testing.expectEqualStrings("vtk_polydata", legacyDatasetLabel(.polydata));
    try std.testing.expectEqualStrings("vtk_unstructured_grid", legacyDatasetLabel(.unstructured_grid));
    try std.testing.expectEqualStrings("vtk_structured_points", legacyDatasetLabel(.structured_points));
    try std.testing.expectEqualStrings("vtk_structured_grid", legacyDatasetLabel(.structured_grid));
    try std.testing.expectEqualStrings("vtk_rectilinear_grid", legacyDatasetLabel(.rectilinear_grid));

    const gpa = std.testing.allocator;
    var mesh = soa.SoaMesh.empty;
    defer mesh.deinit(gpa);
    const pts = [_][3]f32{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 }, .{ 2, 0, 0 }, .{ 3, 0, 0 } };
    for (pts) |p| try mesh.appendVertex(gpa, .{ .x = p[0], .y = p[1], .z = p[2] });
    try mesh.appendCell(gpa, .tetra, &.{ 0, 1, 2, 3 });
    try mesh.appendCell(gpa, .line, &.{ 4, 5 });
    const topo = try computeTopologySummary(gpa, &mesh);
    try std.testing.expectEqual(TopologySummary{ .triangles = 4, .lines = 1, .points = 6 }, topo);

    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    var jw: std.json.Stringify = .{ .writer = &aw.writer };
    try writeTopologyJson(&jw, topo);
    try std.testing.expectEqualStrings("{\"triangles\":4,\"lines\":1,\"points\":6}", aw.written());

    try std.testing.expectEqualStrings("surface", recommendedRepresentation(topo));
    try std.testing.expectEqualStrings("wireframe", recommendedRepresentation(.{ .triangles = 0, .lines = 1, .points = 6 }));
    try std.testing.expectEqualStrings("points", recommendedRepresentation(.{ .triangles = 0, .lines = 0, .points = 6 }));
    try std.testing.expectEqualStrings("points", recommendedRepresentation(.{ .triangles = 0, .lines = 0, .points = 0 }));
}

test "pin (refactor step 6): stepDatasetFormat, writeScalarFieldsJson, and writeTimeVariableJson on a ZIP and a single file" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const zip_bytes = try buildTestStoreZipAlloc(gpa, &.{
        .{ .name = "step_10.vtk", .data = sample_vtk_step10 },
        .{ .name = "step_2.csv", .data = sample_csv_step2 },
        .{ .name = "step_1.vtk", .data = sample_vtk_step1 },
    });
    defer gpa.free(zip_bytes);
    try tmp.dir.writeFile(io, .{ .sub_path = "sim.zip", .data = zip_bytes });
    try tmp.dir.writeFile(io, .{ .sub_path = "single.vtk", .data = sample_vtk_step10 });

    var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    {
        const zip_path = try tmpSubPath(io, tmp, "sim.zip", &path_buf);
        var seq = try dataset_sequence.DatasetSequence.open(io, gpa, zip_path);
        defer seq.deinit();
        try std.testing.expectEqualStrings("vtk_unstructured_grid", stepDatasetFormat(io, gpa, &seq, 0));
        try std.testing.expectEqualStrings("csv", stepDatasetFormat(io, gpa, &seq, 1));
        try std.testing.expectEqualStrings("vtk_polydata", stepDatasetFormat(io, gpa, &seq, 2));
        try std.testing.expectEqualStrings("unknown", stepDatasetFormat(io, gpa, &seq, 3));

        var aw: std.Io.Writer.Allocating = .init(gpa);
        defer aw.deinit();
        var jw: std.json.Stringify = .{ .writer = &aw.writer };
        try writeTimeVariableJson(&jw, &seq);
        try std.testing.expectEqualStrings("{\"active\":\"sequence_index\",\"kind\":\"sequence_index\",\"available\":[\"sequence_index\"]}", aw.written());

        var mesh = try seq.loadStepMesh(io, gpa, 0);
        defer mesh.deinit(gpa);
        var sw: std.Io.Writer.Allocating = .init(gpa);
        defer sw.deinit();
        var sjw: std.json.Stringify = .{ .writer = &sw.writer };
        try writeScalarFieldsJson(&sjw, &mesh);
        try std.testing.expectEqualStrings("[{\"id\":\"point:temp\",\"name\":\"temp\",\"domain\":\"point\",\"min\":10,\"max\":40}]", sw.written());
    }
    {
        const vtk_path = try tmpSubPath(io, tmp, "single.vtk", &path_buf);
        var seq = try dataset_sequence.DatasetSequence.open(io, gpa, vtk_path);
        defer seq.deinit();
        try std.testing.expectEqualStrings("vtk_polydata", stepDatasetFormat(io, gpa, &seq, 0));
    }
    // A mesh without scalar fields writes an empty array.
    {
        const empty = soa.SoaMesh.empty;
        var aw: std.Io.Writer.Allocating = .init(gpa);
        defer aw.deinit();
        var jw: std.json.Stringify = .{ .writer = &aw.writer };
        try writeScalarFieldsJson(&jw, &empty);
        try std.testing.expectEqualStrings("[]", aw.written());
    }
}

// Pins the current behavior (refactor step R3b): the read-dispatch-write loop of
// `runStdio`, tested through `serveLines` with in-memory readers and writers.
fn serveLinesAlloc(server: *McpServer, gpa: std.mem.Allocator, input: []const u8, line_limit: usize) ![]u8 {
    var in_reader: std.Io.Reader = .fixed(input);
    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    try serveLines(server, gpa, &in_reader, &aw.writer, line_limit);
    return try aw.toOwnedSlice();
}

test "pin (refactor step R3b): serveLines answers one line per request, with or without a final newline" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var server = McpServer.init(io, gpa, &.{}, true);
    defer server.deinit();

    for ([_][]const u8{
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}\n{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\"}\n",
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}\n{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\"}",
    }) |input| {
        const out = try serveLinesAlloc(&server, gpa, input, max_line_bytes);
        defer gpa.free(out);
        try std.testing.expect(std.mem.endsWith(u8, out, "\n"));
        var it = std.mem.splitScalar(u8, out[0 .. out.len - 1], '\n');
        var ids: [2]i64 = undefined;
        var n: usize = 0;
        while (it.next()) |line| : (n += 1) {
            const parsed = try std.json.parseFromSlice(std.json.Value, gpa, line, .{});
            defer parsed.deinit();
            ids[n] = parsed.value.object.get("id").?.integer;
        }
        try std.testing.expectEqual(@as(usize, 2), n);
        try std.testing.expectEqual(@as(i64, 1), ids[0]);
        try std.testing.expectEqual(@as(i64, 2), ids[1]);
    }
}

test "pin (refactor step R3b): serveLines writes nothing for empty input, blank lines and notifications" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var server = McpServer.init(io, gpa, &.{}, true);
    defer server.deinit();

    for ([_][]const u8{
        "",
        "\n\n",
        "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}\n",
    }) |input| {
        const out = try serveLinesAlloc(&server, gpa, input, max_line_bytes);
        defer gpa.free(out);
        try std.testing.expectEqual(@as(usize, 0), out.len);
    }
}

test "pin (refactor step R3b): serveLines answers an over-long line with invalid request and goes on" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var server = McpServer.init(io, gpa, &.{}, true);
    defer server.deinit();

    const ping = "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"ping\"}";
    const long_line: [64]u8 = @splat('x');
    const input = long_line ++ "\n" ++ ping ++ "\n";
    const out = try serveLinesAlloc(&server, gpa, input, ping.len + 1);
    defer gpa.free(out);

    var it = std.mem.splitScalar(u8, out[0 .. out.len - 1], '\n');
    {
        const parsed = try std.json.parseFromSlice(std.json.Value, gpa, it.next().?, .{});
        defer parsed.deinit();
        const obj = parsed.value.object;
        try std.testing.expect(obj.get("id").? == .null);
        const err_obj = obj.get("error").?.object;
        try std.testing.expectEqual(@as(i64, JsonRpcErrorCode.invalid_request), err_obj.get("code").?.integer);
        try std.testing.expectEqualStrings("Request line too large", err_obj.get("message").?.string);
    }
    {
        const parsed = try std.json.parseFromSlice(std.json.Value, gpa, it.next().?, .{});
        defer parsed.deinit();
        try std.testing.expectEqual(@as(i64, 7), parsed.value.object.get("id").?.integer);
    }
    try std.testing.expect(it.next() == null);
}

test "pin (refactor step R3b): serveLines returns InputReadFailed when the reader fails" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var server = McpServer.init(io, gpa, &.{}, true);
    defer server.deinit();

    const Failing = struct {
        fn stream(r: *std.Io.Reader, w: *std.Io.Writer, limit: std.Io.Limit) std.Io.Reader.StreamError!usize {
            _ = r;
            _ = w;
            _ = limit;
            return error.ReadFailed;
        }
    };
    var buf: [16]u8 = undefined;
    var reader: std.Io.Reader = .{
        .vtable = &.{ .stream = Failing.stream },
        .buffer = &buf,
        .seek = 0,
        .end = 0,
    };
    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    try std.testing.expectError(error.InputReadFailed, serveLines(&server, gpa, &reader, &aw.writer, max_line_bytes));
    try std.testing.expectEqual(@as(usize, 0), aw.written().len);
}

test "018 FR-001/FR-002/FR-003 (MCP): unrounded/non-finite time JSON, multi-layer time_variable, and time_sync" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // FR-003: writeJsonTime formatting.
    {
        var aw: std.Io.Writer.Allocating = .init(gpa);
        defer aw.deinit();
        var jw: std.json.Stringify = .{ .writer = &aw.writer };
        try jw.beginArray();
        try writeJsonTime(&jw, @as(f64, @as(f32, 0.1)), true);
        try writeJsonTime(&jw, std.math.nan(f64), false);
        try writeJsonTime(&jw, std.math.inf(f64), false);
        try writeJsonTime(&jw, -std.math.inf(f64), false);
        try jw.endArray();
        try std.testing.expectEqualStrings("[0.1,\"nan\",\"inf\",\"-inf\"]", aw.written());
    }

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    // Layer 0 has no TimeValue; layer 1 has TimeValue.
    try tmp.dir.writeFile(io, .{ .sub_path = "plain.vtk", .data = sample_vtk_step1 });
    try tmp.dir.createDirPath(io, "timed");
    for ([_]f64{ 0.1, 0.2 }, 0..) |t, k| {
        const xml = try dataset_sequence.test013TimeVtuAlloc(gpa, "Float32", t);
        defer gpa.free(xml);
        var name_buf: [32]u8 = undefined;
        try tmp.dir.writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&name_buf, "timed/s_{d}.vtu", .{k + 1}), .data = xml });
    }
    var plain_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var timed_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const plain_q = try jsonStringAlloc(arena, try tmpSubPath(io, tmp, "plain.vtk", &plain_buf));
    const timed_q = try jsonStringAlloc(arena, try tmpSubPath(io, tmp, "timed", &timed_buf));

    var server = McpServer.init(io, gpa, &.{}, true);
    defer server.deinit();
    try std.testing.expect(!isToolError(try callToolResult(&server, arena, 1, "zvr_load_dataset", try std.fmt.allocPrint(arena, "{{\"path\":{s}}}", .{plain_q}))));
    try std.testing.expect(!isToolError(try callToolResult(&server, arena, 2, "zvr_add_layer", try std.fmt.allocPrint(arena, "{{\"path\":{s}}}", .{timed_q}))));

    // FR-002: succeeds because layer 1 has TimeValue; layer 0 gets time_axis_missing.
    const set_tv = try callToolResult(&server, arena, 3, "zvr_set_time_variable", "{\"time_variable\":\"TimeValue\"}");
    try std.testing.expect(!isToolError(set_tv));
    try std.testing.expect(server.layers.layers.items[0].time_axis_missing);
    try std.testing.expect(!server.layers.layers.items[1].time_axis_missing);

    // FR-001: zvr_configure_comparison accepts time_sync.
    const cmp = try callToolResult(&server, arena, 4, "zvr_configure_comparison", "{\"time_sync\":\"time_value\"}");
    try std.testing.expect(!isToolError(cmp));
    try std.testing.expectEqual(layer_manager.TimeSyncMode.time_value, server.layers.comparison.time_sync);
    const cmp_text = try sc011_3Text(cmp);
    try std.testing.expect(std.mem.indexOf(u8, cmp_text, "\"time_sync\":\"time_value\"") != null);
}

test "027 US4-1 (MCP): with time sync, total_steps and zvr_set_timestep follow a removed layer" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const folders = [_][]const u8{ "a", "b", "c" };
    const times = [_][]const f64{ &.{ 0.0, 0.2, 0.4 }, &.{ 0.1, 0.3, 0.5, 0.7 }, &.{ 0.9, 1.1 } };
    var quoted: [folders.len][]const u8 = undefined;
    for (folders, times, &quoted) |folder, ts, *q| {
        try tmp.dir.createDirPath(io, folder);
        for (ts, 0..) |t, k| {
            const xml = try dataset_sequence.test013TimeVtuAlloc(gpa, "Float64", t);
            defer gpa.free(xml);
            var name_buf: [32]u8 = undefined;
            try tmp.dir.writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&name_buf, "{s}/s_{d}.vtu", .{ folder, k }), .data = xml });
        }
        var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        q.* = try jsonStringAlloc(arena, try tmpSubPath(io, tmp, folder, &path_buf));
    }

    var server = McpServer.init(io, gpa, &.{}, true);
    defer server.deinit();
    try std.testing.expect(!isToolError(try callToolResult(&server, arena, 1, "zvr_load_dataset", try std.fmt.allocPrint(arena, "{{\"path\":{s}}}", .{quoted[0]}))));
    try std.testing.expect(!isToolError(try callToolResult(&server, arena, 2, "zvr_add_layer", try std.fmt.allocPrint(arena, "{{\"path\":{s}}}", .{quoted[1]}))));
    // `zvr_set_time_variable` scans the files only when no layer has the axis yet.
    try std.testing.expect(server.layers.layers.items[0].seq.findTimeAxis("TimeValue") != null);
    try std.testing.expectEqual(null, server.layers.layers.items[1].seq.findTimeAxis("TimeValue"));
    try server.layers.layers.items[1].seq.scanTimeSources(io);
    try std.testing.expect(!isToolError(try callToolResult(&server, arena, 3, "zvr_set_time_variable", "{\"time_variable\":\"TimeValue\"}")));
    try std.testing.expect(!isToolError(try callToolResult(&server, arena, 4, "zvr_configure_comparison", "{\"time_sync\":\"time_value\"}")));
    {
        const info = try toolTextJson(arena, try callToolResult(&server, arena, 5, "zvr_configure_layer", "{}"));
        try std.testing.expectEqual(@as(i64, 7), info.get("global_total_steps").?.integer);
        try std.testing.expect(!isToolError(try callToolResult(&server, arena, 6, "zvr_set_timestep", "{\"step\":6}")));
    }

    // A layer that is added and rolled back (unknown scalar) changes nothing.
    {
        const args = try std.fmt.allocPrint(arena, "{{\"path\":{s},\"scalar\":\"no_such_field\"}}", .{quoted[2]});
        try std.testing.expect(isToolError(try callToolResult(&server, arena, 7, "zvr_add_layer", args)));
        const info = try toolTextJson(arena, try callToolResult(&server, arena, 8, "zvr_configure_layer", "{}"));
        try std.testing.expectEqual(@as(i64, 7), info.get("global_total_steps").?.integer);
        try std.testing.expect(isToolError(try callToolResult(&server, arena, 9, "zvr_set_timestep", "{\"step\":7}")));
    }

    // After the removal only the steps of the layer left are accepted.
    {
        const info = try toolTextJson(arena, try callToolResult(&server, arena, 10, "zvr_configure_layer", "{\"layer_id\":1,\"action\":\"remove\"}"));
        try std.testing.expectEqual(@as(i64, 3), info.get("global_total_steps").?.integer);
        try std.testing.expectEqual(@as(i64, 2), info.get("global_step").?.integer);
        try std.testing.expect(isToolError(try callToolResult(&server, arena, 11, "zvr_set_timestep", "{\"step\":3}")));
        const step = try toolTextJson(arena, try callToolResult(&server, arena, 12, "zvr_set_timestep", "{\"step\":2}"));
        try std.testing.expectEqual(@as(i64, 3), step.get("total_steps").?.integer);
        try std.testing.expectEqual(@as(f64, 0.4), step.get("time_value").?.float);
    }
}

/// One folder of VTU steps for the 028 tests. The smallest scalar is `min` plus
/// the step, so it tells which step a response was made from.
const Test028Series = struct {
    name: []const u8,
    /// As written in the file; `null` writes no time.
    times: []const ?[]const u8,
    min: u32,
    /// Edge of the tetrahedron per step.
    sizes: []const f32 = &.{},
};

const test028_a: Test028Series = .{ .name = "a", .times = &.{ "0", "1", "2", "3" }, .min = 10 };
const test028_b: Test028Series = .{ .name = "b", .times = &.{ "0.5", "1.5", "2.5" }, .min = 20 };
const test028_late: Test028Series = .{ .name = "late", .times = &.{ "1", "2" }, .min = 30 };
const test028_early: Test028Series = .{ .name = "early", .times = &.{ "0", "1", "2" }, .min = 40 };
const test028_plain: Test028Series = .{ .name = "plain", .times = &.{ null, null, null, null }, .min = 50 };

/// A server and the data it opens. Every check goes through the tools.
const Test028 = struct {
    tmp: std.testing.TmpDir,
    arena_state: std.heap.ArenaAllocator,
    font: MappedFile,
    server: McpServer,
    calls: u32,

    fn init(self: *Test028, series: []const Test028Series) !void {
        self.tmp = std.testing.tmpDir(.{});
        errdefer self.tmp.cleanup();
        self.arena_state = .init(std.testing.allocator);
        errdefer self.arena_state.deinit();
        for (series) |s| try self.write(s);
        self.font = try MappedFile.open(std.testing.io, "assets/fonts/gen-interface-jp/GenInterfaceJP-Medium.ttf");
        self.server = McpServer.init(std.testing.io, std.testing.allocator, self.font.data, true);
        self.calls = 0;
    }

    fn deinit(self: *Test028) void {
        self.server.deinit();
        self.font.close();
        self.arena_state.deinit();
        self.tmp.cleanup();
    }

    fn writeStep(self: *Test028, sub_path: []const u8, min: usize, size: f32, time: ?[]const u8) !void {
        const arena = self.arena_state.allocator();
        const field = if (time) |t| try std.fmt.allocPrint(arena,
            \\<FieldData><DataArray type="Float64" Name="TimeValue" NumberOfTuples="1" format="ascii">{s}</DataArray></FieldData>
        , .{t}) else "";
        try self.tmp.dir.writeFile(std.testing.io, .{ .sub_path = sub_path, .data = try std.fmt.allocPrint(arena,
            \\<VTKFile type="UnstructuredGrid" version="0.1" byte_order="LittleEndian"><UnstructuredGrid>{s}<Piece NumberOfPoints="4" NumberOfCells="1">
            \\<PointData Scalars="p"><DataArray type="Float32" Name="p" format="ascii">{d} {d} {d} {d}.5</DataArray></PointData>
            \\<Points><DataArray type="Float32" NumberOfComponents="3" format="ascii">0 0 0 {d} 0 0 0 {d} 0 0 0 {d}</DataArray></Points>
            \\<Cells><DataArray type="Int32" Name="connectivity" format="ascii">0 1 2 3</DataArray><DataArray type="Int32" Name="offsets" format="ascii">4</DataArray><DataArray type="UInt8" Name="types" format="ascii">10</DataArray></Cells>
            \\</Piece></UnstructuredGrid></VTKFile>
        , .{ field, min, min, min, min, size, size, size }) });
    }

    fn write(self: *Test028, s: Test028Series) !void {
        const arena = self.arena_state.allocator();
        try self.tmp.dir.createDirPath(std.testing.io, s.name);
        for (s.times, 0..) |time, k| {
            const size = if (s.sizes.len > 0) s.sizes[k] else 1.0;
            try self.writeStep(try std.fmt.allocPrint(arena, "{s}/s_{d}.vtu", .{ s.name, k }), s.min + k, size, time);
        }
    }

    /// `<name>`, a PVD of `count` steps from `start` on, 1 apart. All show one file.
    fn writePvd(self: *Test028, name: []const u8, count: usize, start: f64) !void {
        const arena = self.arena_state.allocator();
        try self.writeStep("pvd_step.vtu", 70, 1.0, null);
        var aw: std.Io.Writer.Allocating = .init(arena);
        try aw.writer.writeAll("<VTKFile type=\"Collection\" version=\"0.1\"><Collection>\n");
        for (0..count) |k| try aw.writer.print("<DataSet timestep=\"{d}\" file=\"pvd_step.vtu\"/>\n", .{start + @as(f64, @floatFromInt(k))});
        try aw.writer.writeAll("</Collection></VTKFile>\n");
        try self.tmp.dir.writeFile(std.testing.io, .{ .sub_path = name, .data = aw.written() });
    }

    fn raw(self: *Test028, tool: []const u8, args: anytype) !std.json.ObjectMap {
        const arena = self.arena_state.allocator();
        const text = if (@TypeOf(args) == @TypeOf(.{})) "{}" else try std.json.Stringify.valueAlloc(arena, args, .{});
        self.calls += 1;
        return callToolResult(&self.server, arena, self.calls, tool, text);
    }

    /// Runs a tool that has to succeed and returns its JSON.
    fn call(self: *Test028, tool: []const u8, args: anytype) !std.json.ObjectMap {
        const result = try self.raw(tool, args);
        if (isToolError(result)) {
            std.debug.print("{s}: {s}\n", .{ tool, try sc011_3Text(result) });
            return error.TestUnexpectedResult;
        }
        return toolTextJson(self.arena_state.allocator(), result);
    }

    fn expectError(self: *Test028, message: []const u8, tool: []const u8, args: anytype) !void {
        const result = try self.raw(tool, args);
        try std.testing.expectEqualStrings(message, try sc011_3Text(result));
        try std.testing.expect(isToolError(result));
    }

    fn path(self: *Test028, name: []const u8) ![]const u8 {
        const buf = try self.arena_state.allocator().alloc(u8, std.Io.Dir.max_path_bytes);
        return tmpSubPath(std.testing.io, self.tmp, name, buf);
    }

    fn load(self: *Test028, name: []const u8) !void {
        _ = try self.call("zvr_load_dataset", .{ .path = try self.path(name) });
    }

    fn add(self: *Test028, name: []const u8) !void {
        _ = try self.call("zvr_add_layer", .{ .path = try self.path(name) });
    }

    fn choose(self: *Test028, time_variable: []const u8) !void {
        _ = try self.call("zvr_set_time_variable", .{ .time_variable = time_variable });
    }

    fn sync(self: *Test028, time_sync: []const u8) !void {
        _ = try self.call("zvr_configure_comparison", .{ .time_sync = time_sync });
    }

    fn step(self: *Test028, global_step: u32) !void {
        _ = try self.call("zvr_set_timestep", .{ .step = global_step });
    }

    fn show(self: *Test028, layer_id: u32, visible: bool) !void {
        _ = try self.call("zvr_configure_layer", .{ .layer_id = layer_id, .visible = visible });
    }

    fn remove(self: *Test028, layer_id: u32) !void {
        _ = try self.call("zvr_configure_layer", .{ .layer_id = layer_id, .action = "remove" });
    }

    /// Loads the first of `names`, adds the others, chooses `TimeValue`, and syncs
    /// by time at `global_step`.
    fn openTimed(self: *Test028, names: []const []const u8, global_step: u32) !void {
        try self.load(names[0]);
        for (names[1..]) |name| try self.add(name);
        try self.choose("TimeValue");
        try self.sync("time_value");
        try self.step(global_step);
    }

    /// What the tools report, on one line: `<global_step>/<total>`, then per layer
    /// `<name>[<local_step>]@<step_time>=<min>` or `<name> hidden`. Layer 0 keeps its
    /// mesh while hidden: `<name>[<step>]=<min> hidden`.
    fn state(self: *Test028) ![]const u8 {
        const arena = self.arena_state.allocator();
        const info = try self.call("zvr_configure_layer", .{});
        const snap = try self.call("zvr_render_snapshot", .{ .width = 64, .height = 64 });
        const base = try self.call("zvr_inspect_dataset", .{});
        const base_step = base.get("current_step").?.integer;
        const base_min = jsonNumber(base.get("steps").?.array.items[0].object.get("scalar_range").?.object.get("min").?);
        try std.testing.expectEqual(info.get("global_step").?.integer, snap.get("current_step").?.integer);
        try std.testing.expectEqual(info.get("global_total_steps").?.integer, snap.get("total_steps").?.integer);

        var aw: std.Io.Writer.Allocating = .init(arena);
        const w = &aw.writer;
        try w.print("{d}/{d}", .{ info.get("global_step").?.integer, info.get("global_total_steps").?.integer });
        const stats = snap.get("layer_stats").?.array.items;
        var shown: usize = 0;
        for (info.get("layers").?.array.items, 0..) |item, i| {
            const name = item.object.get("name").?.string;
            if (!item.object.get("visible").?.bool) {
                if (i == 0) try w.print(" {s}[{d}]={d} hidden", .{ name, base_step, base_min }) else try w.print(" {s} hidden", .{name});
                continue;
            }
            const st = stats[shown].object;
            shown += 1;
            const local = st.get("local_step").?.integer;
            const min = jsonNumber(st.get("min").?);
            try w.print(" {s}[{d}]@", .{ name, local });
            switch (st.get("step_time").?) {
                .null => try w.writeAll("null"),
                .string => |text| try w.writeAll(text),
                else => |v| try w.print("{d}", .{jsonNumber(v)}),
            }
            try w.print("={d}", .{min});
            if (i == 0 and (base_step != local or base_min != min)) try w.print("(inspect [{d}]={d})", .{ base_step, base_min });
        }
        return aw.written();
    }

    /// The SVG `zvr_render_snapshot` returns.
    fn svg(self: *Test028) ![]const u8 {
        const result = try self.raw("zvr_render_snapshot", .{ .width = 96, .height = 64, .format = "svg" });
        try std.testing.expect(!isToolError(result));
        const b64 = result.get("content").?.array.items[0].object.get("data").?.string;
        const bytes = try self.arena_state.allocator().alloc(u8, try std.base64.standard.Decoder.calcSizeForSlice(b64));
        try std.base64.standard.Decoder.decode(bytes, b64);
        return bytes;
    }

    /// The SVG names the layer `name` with the step `step_text` and the time `time`,
    /// and the HUD of the PNG gets the same name and time.
    fn expectHud(self: *Test028, name: []const u8, step_text: []const u8, time: []const u8) !void {
        const arena = self.arena_state.allocator();
        const text = try self.svg();
        errdefer std.debug.print("{s}\n", .{text});
        try std.testing.expect(std.mem.indexOf(u8, text, try std.fmt.allocPrint(arena, ">{s}</text>", .{name})) != null);
        try std.testing.expect(std.mem.indexOf(u8, text, try std.fmt.allocPrint(arena, ">step {s}  t = {s}</text>", .{ step_text, time })) != null);
        var rows: [32]studio_overlay.LayerRowView = undefined;
        const st = self.server.snapshotUiState(96, 64, &self.server.vk.?, &rows);
        var buf: [40]u8 = undefined;
        try std.testing.expectEqualStrings(name, st.dataset_label);
        try std.testing.expectEqualStrings(time, @import("ui").ui_state.stepTimeShown(&buf, st.step_time, st.step_time_float32, st.step_time_missing));
    }

    fn activate(self: *Test028, layer_id: u32) !void {
        _ = try self.call("zvr_configure_layer", .{ .layer_id = layer_id, .action = "set_active" });
    }

    /// The range of the colorbar, as `zvr_configure_comparison` reports it.
    fn expectRange(self: *Test028, min: f64, max: f64) !void {
        const range = (try self.call("zvr_configure_comparison", .{})).get("unified_scalar_range").?.object;
        try std.testing.expectEqual(min, jsonNumber(range.get("min").?));
        try std.testing.expectEqual(max, jsonNumber(range.get("max").?));
    }

    /// The layers as `zvr_configure_layer` lists them, with the active one.
    fn layersText(self: *Test028) ![]const u8 {
        return sc011_3Text(try self.raw("zvr_configure_layer", .{}));
    }

    /// `layer_stats` of a snapshot, as text.
    fn layerStats(self: *Test028) ![]const u8 {
        const snap = try self.call("zvr_render_snapshot", .{ .width = 64, .height = 64 });
        return std.json.Stringify.valueAlloc(self.arena_state.allocator(), snap.get("layer_stats").?, .{});
    }

    fn expectState(self: *Test028, expected: []const u8) !void {
        try std.testing.expectEqualStrings(expected, try self.state());
    }
};

test "028 US1-1/US1-3 (SC-001): the chosen time axis reaches every layer, whatever the order" {
    const When = enum { on_load, before_add, after_add };
    for ([_][2][]const u8{ .{ "a", "b" }, .{ "b", "a" } }) |names| for ([_]When{ .after_add, .before_add, .on_load }) |when| {
        errdefer std.debug.print("{s} first, chosen {s}\n", .{ names[0], @tagName(when) });
        var t: Test028 = undefined;
        try t.init(&.{ test028_a, test028_b });
        defer t.deinit();
        if (when == .on_load) {
            _ = try t.call("zvr_load_dataset", .{ .path = try t.path(names[0]), .time_variable = "TimeValue" });
        } else try t.load(names[0]);
        if (when == .before_add) try t.choose("TimeValue");
        try t.add(names[1]);
        if (when == .after_add) try t.choose("TimeValue");
        try t.sync("time_value");
        try t.step(3);
        try t.expectState(if (names[0][0] == 'a') "3/7 a[1]@1=11 b[1]@1.5=21" else "3/7 b[1]@1.5=21 a[1]@1=11");
    };
}

test "028 US1-2: a layer that became layer 0 without a scan gets the chosen axis" {
    var t: Test028 = undefined;
    try t.init(&.{test028_plain});
    defer t.deinit();
    try t.tmp.dir.createDirPath(std.testing.io, "csv");
    for ([_][]const u8{ "10", "20", "30" }, 0..) |time, k| {
        const arena = t.arena_state.allocator();
        try t.tmp.dir.writeFile(std.testing.io, .{
            .sub_path = try std.fmt.allocPrint(arena, "csv/s_{d}.csv", .{k}),
            .data = try std.fmt.allocPrint(arena, "x,y,z,timestep\n0,0,0,{s}\n1,0,0,{s}\n0,1,0,{s}\n", .{ time, time, time }),
        });
    }
    try t.writePvd("p.pvd", 5, 0.0);
    try t.load("plain");
    try t.add("csv");
    try t.add("p.pvd");
    try t.remove(0);
    try t.choose("timestep");
    try t.sync("time_value");
    try t.step(5);
    try t.expectState("5/8 csv[0]@10=10 p.pvd[4]@4=70");
}

test "028 US1-3: a layer added later gets the axis chosen by name or by number, or none" {
    for ([_][]const u8{ "TimeValue", "1" }) |spec| {
        errdefer std.debug.print("chosen by {s}\n", .{spec});
        var t: Test028 = undefined;
        try t.init(&.{ test028_a, test028_b, test028_plain });
        defer t.deinit();
        try t.load("a");
        try t.choose(spec);
        try t.sync("time_value");
        try t.step(2);
        try t.add("plain");
        try t.expectState("2/4 a[2]@2=12 plain[2]@null=52");
        try t.add("b");
        try t.expectState("4/7 a[2]@2=12 plain[3]@null=53 b[1]@1.5=21");
    }
}

test "028 US1-4: a time variable no layer has changes nothing" {
    var t: Test028 = undefined;
    try t.init(&.{ test028_a, test028_b });
    defer t.deinit();
    try t.load("a");
    try t.sync("time_value");
    try t.step(2);
    const before = try t.state();
    try t.expectError("Unknown time variable 'nope'", "zvr_set_time_variable", .{ .time_variable = "nope" });
    try t.expectState(before);
}

test "028 US1-5: choosing the time axis afterwards reads the steps it moves to" {
    var t: Test028 = undefined;
    try t.init(&.{ test028_a, test028_b });
    defer t.deinit();
    try t.load("a");
    try t.add("b");
    try t.sync("time_value");
    try t.step(3);
    try t.choose("TimeValue");
    try t.expectState("3/7 a[1]@1=11 b[1]@1.5=21");
}

test "028 US2-1/US2-2: hiding, removing, and showing a layer keep the time" {
    var t: Test028 = undefined;
    try t.init(&.{ test028_a, test028_b });
    defer t.deinit();
    try t.openTimed(&.{ "a", "b" }, 4);
    try t.expectState("4/7 a[2]@2=12 b[1]@1.5=21");
    try t.show(1, false);
    try t.expectState("2/4 a[2]@2=12 b hidden");
    // US2-2: a time chosen while `b` is hidden.
    try t.step(2);
    try t.show(1, true);
    try t.expectState("4/7 a[2]@2=12 b[1]@1.5=21");
    try t.remove(1);
    try t.expectState("2/4 a[2]@2=12");
}

test "028 US2-3: the nearest time stands in until a layer has the kept one again" {
    var t: Test028 = undefined;
    try t.init(&.{ test028_a, test028_b });
    defer t.deinit();
    try t.openTimed(&.{ "a", "b" }, 3);
    try t.show(1, false);
    try t.expectState("1/4 a[1]@1=11 b hidden");
    try t.show(1, true);
    try t.expectState("3/7 a[1]@1=11 b[1]@1.5=21");
    // The same with the layer whose mesh the server keeps.
    try t.show(0, false);
    try t.expectState("1/3 a[1]=11 hidden b[1]@1.5=21");
    try t.step(2);
    try t.show(0, true);
    try t.expectState("5/7 a[2]@2=12 b[2]@2.5=22");
    // Without layer 0, `b` is the base; 2 is as near to 1.5 as to 2.5.
    try t.step(4);
    try t.remove(0);
    try t.expectState("1/3 b[1]@1.5=21");
}

test "028 US2-4: adding a layer keeps the time, and one that fails changes nothing" {
    var t: Test028 = undefined;
    try t.init(&.{ test028_a, test028_b });
    defer t.deinit();
    try t.openTimed(&.{"a"}, 2);
    const before = try t.state();
    try t.expectError("Unknown scalar field 'nope'", "zvr_add_layer", .{ .path = try t.path("b"), .scalar = "nope" });
    try t.expectState(before);
    try t.add("b");
    try t.expectState("4/7 a[2]@2=12 b[1]@1.5=21");
    _ = try t.call("zvr_add_layer", .{ .path = try t.path("b"), .name = "c", .visible = false });
    try t.expectState("4/7 a[2]@2=12 b[1]@1.5=21 c hidden");
    // Added hidden, its times are not gone to, also when it has the kept one.
    try t.step(3);
    // The one that failed took the id 1.
    try t.show(2, false);
    try t.expectState("1/4 a[1]@1=11 b hidden c hidden");
    _ = try t.call("zvr_add_layer", .{ .path = try t.path("b"), .name = "d", .visible = false });
    try t.expectState("1/4 a[1]@1=11 b hidden c hidden d hidden");
}

test "028 US2-5: switching the time sync reads the steps it moves to" {
    var t: Test028 = undefined;
    try t.init(&.{ test028_a, test028_late });
    defer t.deinit();
    try t.load("a");
    try t.add("late");
    try t.choose("TimeValue");
    try t.activate(1);
    try t.expectState("0/4 a[0]@0=10 late[0]@1=30");
    const range = (try t.call("zvr_configure_comparison", .{ .time_sync = "time_value" })).get("unified_scalar_range").?.object;
    try std.testing.expectEqual(@as(f64, 11.0), jsonNumber(range.get("min").?));
    try std.testing.expectEqual(@as(f64, 30.5), jsonNumber(range.get("max").?));
    try t.expectState("1/4 a[1]@1=11 late[0]@1=30");
    // The switch goes to the time of the active layer, which is kept from here on.
    try t.show(0, false);
    try t.expectState("0/2 a[1]=11 hidden late[0]@1=30");
    try t.show(0, true);
    try t.expectState("1/4 a[1]@1=11 late[0]@1=30");
    try t.step(3);
    try t.sync("step_index");
    try t.expectState("1/4 a[1]@1=11 late[1]@2=31");
}

test "028 US2-6: with step sync the layers keep the step number" {
    var t: Test028 = undefined;
    try t.init(&.{ test028_a, test028_b });
    defer t.deinit();
    try t.load("a");
    try t.add("b");
    try t.step(3);
    try t.expectState("3/4 a[3]@3=13 b[2]@2=22");
    try t.show(1, false);
    try t.expectState("3/4 a[3]@3=13 b hidden");
    try t.show(1, true);
    try t.expectState("3/4 a[3]@3=13 b[2]@2=22");
    _ = try t.call("zvr_add_layer", .{ .path = try t.path("b"), .name = "c" });
    try t.expectState("3/4 a[3]@3=13 b[2]@2=22 c[2]@2=22");
    try t.remove(0);
    try t.expectState("2/3 b[2]@2=22 c[2]@2=22");
}

test "028 FR-002: only a move sets the time to keep" {
    var t: Test028 = undefined;
    try t.init(&.{ test028_a, test028_b });
    defer t.deinit();
    try t.openTimed(&.{ "a", "b" }, 3);
    // Not a move: the settings it has already, and an export over every step.
    try t.show(1, false);
    try t.sync("time_value");
    try t.choose("timevalue");
    _ = try t.call("zvr_export_media", .{ .output_path = try t.path("out.gif"), .mode = "timeseries", .width = 64, .height = 64 });
    try t.expectState("1/4 a[1]@1=11 b hidden");
    try t.show(1, true);
    try t.expectState("3/7 a[1]@1=11 b[1]@1.5=21");
    // A move: the same number chosen again.
    try t.show(1, false);
    try t.step(1);
    try t.show(1, true);
    try t.expectState("2/7 a[1]@1=11 b[0]@0.5=20");
    // A move: another axis. The number stays, as the times do not compare.
    try t.step(4);
    try t.choose("sequence_index");
    try t.expectState("3/4 a[3]@3=13 b[2]@2=22");
    try t.choose("TimeValue");
    try t.expectState("3/7 a[1]@1=11 b[1]@1.5=21");
    try t.show(1, false);
    try t.show(1, true);
    try t.expectState("3/7 a[1]@1=11 b[1]@1.5=21");
}

test "028 FR-002: a time that appears after the last move is kept from then on" {
    var t: Test028 = undefined;
    try t.init(&.{ test028_plain, test028_a, test028_b });
    defer t.deinit();
    try t.load("plain");
    try t.add("a");
    try t.choose("TimeValue");
    try t.show(1, false);
    try t.sync("time_value");
    try t.step(2);
    // No visible layer has the axis: the step order, with its numbers as times.
    try t.expectState("2/4 plain[2]@2=52 a hidden");
    try t.show(1, true);
    try t.expectState("2/4 plain[2]@null=52 a[2]@2=12");
    try t.add("b");
    try t.expectState("4/7 plain[3]@null=53 a[2]@2=12 b[1]@1.5=21");
}

test "028 FR-002: the chosen axis comes back with a layer that has it" {
    var t: Test028 = undefined;
    try t.init(&.{ test028_a, test028_b, test028_plain });
    defer t.deinit();
    try t.openTimed(&.{ "plain", "a", "b" }, 3);
    try t.show(1, false);
    try t.expectState("1/3 plain[1]@null=51 a hidden b[1]@1.5=21");
    try t.show(2, false);
    try t.expectState("1/4 plain[1]@1=51 a hidden b hidden");
    try t.show(0, false);
    try t.show(2, true);
    try t.show(1, true);
    try t.show(0, true);
    try t.expectState("3/7 plain[3]@null=53 a[1]@1=11 b[1]@1.5=21");
}

test "028 FR-002: step numbers as times stay numbers" {
    var t: Test028 = undefined;
    const long: Test028Series = .{ .name = "long", .times = &.{ null, null, null, null, null, null, null }, .min = 60 };
    try t.init(&.{ test028_plain, long });
    defer t.deinit();
    try t.load("plain");
    try t.add("long");
    try t.sync("time_value");
    try t.step(6);
    try t.show(1, false);
    try t.expectState("3/4 plain[3]@3=53 long hidden");
    try t.show(1, true);
    try t.expectState("3/7 plain[3]@3=53 long[3]@3=63");
}

test "028 FR-003: a dataset loaded with time sync on starts at its earliest time" {
    var t: Test028 = undefined;
    try t.init(&.{ test028_a, .{ .name = "mixed", .times = &.{ "2", "0", "1" }, .min = 80 } });
    defer t.deinit();
    try t.openTimed(&.{"a"}, 3);
    const info = try t.call("zvr_load_dataset", .{ .path = try t.path("mixed"), .time_variable = "TimeValue" });
    try std.testing.expectEqual(@as(i64, 1), info.get("current_step").?.integer);
    try std.testing.expectEqual(@as(f64, 81.0), jsonNumber(info.get("scalar_range").?.object.get("min").?));
    try t.expectState("0/3 mixed[1]@0=81");
    // The time to keep is that one, not the 3 of the dataset before.
    try t.add("a");
    try t.expectState("0/4 mixed[1]@0=81 a[0]@0=10");
    // Without the argument the axis and the time are forgotten.
    try t.load("a");
    try t.expectState("0/4 a[0]@0=10");
    try t.choose("sequence_index");
    try t.expectState("0/4 a[0]@0=10");
}

test "028 FR-003: a step that cannot be read names the layer and changes nothing" {
    // `c` has only the time 1.9, where `a` shows step 1; without `c`, 2 is nearest.
    const c: Test028Series = .{ .name = "c", .times = &.{"1.9"}, .min = 90 };
    const Op = enum { hide, show, add, remove, sync, choose, remove_base };
    for (std.enums.values(Op)) |op| {
        errdefer std.debug.print("{s}\n", .{@tagName(op)});
        var t: Test028 = undefined;
        try t.init(&.{ test028_a, test028_b, test028_late, c });
        defer t.deinit();
        var missing: []const u8 = "a/s_1.vtu";
        var tool: []const u8 = "zvr_configure_layer";
        var layer: []const u8 = "0 (a)";
        const after: []const u8 = switch (op) {
            .hide, .remove => blk: {
                try t.openTimed(&.{ "a", "c" }, 2);
                try t.activate(1);
                missing = "a/s_2.vtu";
                break :blk if (op == .hide) "2/4 a[2]@2=12 c hidden" else "2/4 a[2]@2=12";
            },
            .show => blk: {
                try t.openTimed(&.{ "a", "c" }, 2);
                try t.show(1, false);
                break :blk "2/5 a[1]@1=11 c[0]@1.9=90";
            },
            .add => blk: {
                try t.openTimed(&.{ "a", "c" }, 2);
                try t.remove(1);
                tool = "zvr_add_layer";
                break :blk "2/5 a[1]@1=11 c[0]@1.9=90";
            },
            .sync => blk: {
                try t.load("a");
                try t.add("late");
                try t.choose("TimeValue");
                try t.activate(1);
                tool = "zvr_configure_comparison";
                break :blk "1/4 a[1]@1=11 late[0]@1=30";
            },
            .choose => blk: {
                try t.load("a");
                try t.add("b");
                try t.sync("time_value");
                try t.step(3);
                tool = "zvr_set_time_variable";
                break :blk "3/7 a[1]@1=11 b[1]@1.5=21";
            },
            .remove_base => blk: {
                try t.openTimed(&.{ "a", "b" }, 3);
                missing = "b/s_1.vtu";
                layer = "1 (b)";
                break :blk "1/3 b[1]@1.5=21";
            },
        };
        const before = try t.state();
        const layers_before = try t.layersText();
        const io = std.testing.io;
        try t.tmp.dir.rename(missing, t.tmp.dir, "away.vtu", io);
        const message = try std.fmt.allocPrint(t.arena_state.allocator(), "{s} failed: failed to load layer {s}: FileNotFound", .{ tool, layer });
        for ([_]bool{ true, false }) |fails| {
            if (!fails) try t.tmp.dir.rename("away.vtu", t.tmp.dir, missing, io);
            const c_path = try t.path("c");
            const result = switch (op) {
                .hide => try t.raw(tool, .{ .layer_id = 1, .visible = false }),
                .show => try t.raw(tool, .{ .layer_id = 1, .visible = true }),
                .add => try t.raw(tool, .{ .path = c_path }),
                .remove => try t.raw(tool, .{ .layer_id = 1, .action = "remove" }),
                .sync => try t.raw(tool, .{ .time_sync = "time_value", .layout = "side-by-side" }),
                .choose => try t.raw(tool, .{ .time_variable = "TimeValue" }),
                .remove_base => try t.raw(tool, .{ .layer_id = 0, .action = "remove" }),
            };
            errdefer std.debug.print("{s}\n", .{sc011_3Text(result) catch ""});
            try std.testing.expectEqual(fails, isToolError(result));
            if (fails) try std.testing.expectEqualStrings(message, try sc011_3Text(result));
            try t.expectState(if (fails) before else after);
            if (fails) try std.testing.expectEqualStrings(layers_before, try t.layersText());
        }
    }
}

test "028 FR-003: removing a layer takes its GPU slot also when the new base cannot be colored" {
    var t: Test028 = undefined;
    // Without `c` (1.9), `a` goes on to its step 2, which is colored by `q` again.
    try t.init(&.{ test028_a, test028_b, .{ .name = "c", .times = &.{"1.9"}, .min = 90 } });
    defer t.deinit();
    for ([_][]const u8{ "a/s_1.vtu", "a/s_2.vtu" }) |file| {
        const arena = t.arena_state.allocator();
        const text = try t.tmp.dir.readFileAlloc(std.testing.io, file, arena, .unlimited);
        // Coloring by a cell field allocates; by a point field it only copies.
        const data = try std.mem.replaceOwned(u8, arena, text, "<Points>", "<CellData><DataArray type=\"Float32\" Name=\"q\" format=\"ascii\">5</DataArray></CellData><Points>");
        try t.tmp.dir.writeFile(std.testing.io, .{ .sub_path = file, .data = data });
    }
    try t.openTimed(&.{ "a", "c", "b" }, 4);
    try t.server.setBaseScalarSpec("q");
    try std.testing.expect(t.server.active_scalar_idx != null);
    _ = try t.call("zvr_render_snapshot", .{ .width = 64, .height = 64 });
    try std.testing.expectEqual(3, t.server.vk.?.slotCount());
    const gpa = t.server.gpa;
    var fail_index: usize = 0;
    // Fails one allocation later each time, until the layer is gone.
    while (t.server.layers.layerCount() == 3) : (fail_index += 1) {
        errdefer std.debug.print("fail_index {d}\n", .{fail_index});
        var failing: std.testing.FailingAllocator = .init(gpa, .{ .fail_index = fail_index });
        t.server.gpa = failing.allocator();
        defer t.server.gpa = gpa;
        try std.testing.expectError(error.OutOfMemory, t.server.removeLayerAt(1));
        try std.testing.expectEqual(t.server.layers.layerCount(), t.server.vk.?.slotCount());
    }
    try std.testing.expectEqualStrings("b", t.server.layers.layers.items[1].name);
}

test "028 FR-003: the active layer is read also while it is hidden" {
    var t: Test028 = undefined;
    try t.init(&.{ test028_a, test028_b });
    defer t.deinit();
    try t.load("a");
    try t.add("b");
    try t.show(1, false);
    try t.tmp.dir.deleteFile(std.testing.io, "b/s_1.vtu");
    try t.step(1);
    try t.expectState("1/4 a[1]@1=11 b hidden");
    try t.activate(1);
    const result = try t.raw("zvr_configure_comparison", .{});
    try std.testing.expect(isToolError(result));
    try std.testing.expectEqualStrings("zvr_configure_comparison failed: failed to load layer 1 (b): FileNotFound", try sc011_3Text(result));
    try t.activate(0);
    try t.expectState("1/4 a[1]@1=11 b hidden");
}

test "028 FR-003: a change of the axis that failed leaves the time to keep" {
    var t: Test028 = undefined;
    try t.init(&.{ test028_a, test028_b });
    defer t.deinit();
    try t.openTimed(&.{ "a", "b" }, 3);
    // By number the step 3 would show `a` at 3.
    try t.tmp.dir.deleteFile(std.testing.io, "a/s_3.vtu");
    try t.expectError("zvr_set_time_variable failed: failed to load layer 0 (a): FileNotFound", "zvr_set_time_variable", .{ .time_variable = "sequence_index" });
    try t.expectState("3/7 a[1]@1=11 b[1]@1.5=21");
    try t.show(1, false);
    try t.expectState("1/4 a[1]@1=11 b hidden");
}

test "028 US4-1: a layer that has not started stays out of the shared color range" {
    for ([_][2][]const u8{ .{ "late", "early" }, .{ "early", "late" } }, [_]u32{ 0, 1 }) |names, late| {
        errdefer std.debug.print("late is layer {d}\n", .{late});
        var t: Test028 = undefined;
        try t.init(&.{ test028_early, test028_late });
        defer t.deinit();
        try t.openTimed(&names, 0);
        _ = try t.state();
        try t.expectRange(40.0, 40.5);
        try t.show(late, false);
        _ = try t.state();
        try t.show(late, true);
        _ = try t.state();
        try t.expectRange(40.0, 40.5);
    }
}

test "028 US4-2: a layer without a time to show has none in the texts and the stats" {
    // Not started yet, as layer 0 and as another one.
    for ([_][2][]const u8{ .{ "late", "early" }, .{ "early", "late" } }, [_]u32{ 0, 1 }) |names, late| {
        errdefer std.debug.print("late is layer {d}\n", .{late});
        var t: Test028 = undefined;
        try t.init(&.{ test028_early, test028_late });
        defer t.deinit();
        try t.openTimed(&names, 0);
        try t.activate(late);
        try t.expectState(if (late == 0) "0/3 late[0]@null=30 early[0]@0=40" else "0/3 early[0]@0=40 late[0]@null=30");
        try t.expectHud("late", "1/3", "—");
        // The card shows the active layer also while it is hidden.
        try t.step(2);
        try t.expectHud("late", "3/3", "2");
        try t.show(late, false);
        try t.step(0);
        try t.expectHud("late", "1/3", "—");
        try t.step(1);
        try t.expectHud("late", "2/3", "1");
    }
    // No such time axis, with either sync.
    for ([_][2][]const u8{ .{ "plain", "a" }, .{ "a", "plain" } }, [_]u32{ 0, 1 }) |names, plain| for ([_][]const u8{ "time_value", "step_index" }) |mode| {
        errdefer std.debug.print("plain is layer {d}, {s}\n", .{ plain, mode });
        var t: Test028 = undefined;
        try t.init(&.{ test028_a, test028_plain });
        defer t.deinit();
        try t.openTimed(&names, 3);
        try t.sync(mode);
        try t.activate(plain);
        try t.expectState(if (plain == 0) "3/4 plain[3]@null=53 a[3]@3=13" else "3/4 a[3]@3=13 plain[3]@null=53");
        try t.expectHud("plain", "4/4", "—");
    };
}

test "028 US4-3: the stats of a layer that has not started do not depend on the steps before" {
    for ([_][2][]const u8{ .{ "early", "late" }, .{ "late", "early" } }) |names| {
        errdefer std.debug.print("{s} first\n", .{names[0]});
        var t: Test028 = undefined;
        try t.init(&.{ test028_early, test028_late });
        defer t.deinit();
        try t.openTimed(&names, 0);
        const first = try t.layerStats();
        try t.step(2);
        try std.testing.expect(!std.mem.eql(u8, first, try t.layerStats()));
        try t.step(0);
        try std.testing.expectEqualStrings(first, try t.layerStats());
        try std.testing.expect(std.mem.indexOf(u8, first, "\"local_step\":0,\"step_count\":2,\"step_time\":null,") != null);
    }
}

test "028 US4-4/US4-5: the snapshot texts show the time as it is" {
    var t: Test028 = undefined;
    try t.init(&.{ test028_a, test028_b, .{ .name = "odd", .times = &.{ "nan", "inf", "-inf", "0.123456789" }, .min = 60 } });
    defer t.deinit();
    _ = try t.call("zvr_load_dataset", .{ .path = try t.path("odd"), .time_variable = "TimeValue" });
    for ([_][]const u8{ "s_0.vtu", "s_1.vtu", "s_2.vtu", "s_3.vtu" }, [_][]const u8{ "1/4", "2/4", "3/4", "4/4" }, [_][]const u8{ "nan", "inf", "-inf", "0.123456789" }, 0..) |label, step_text, time, k| {
        try t.step(@intCast(k));
        try t.expectHud(label, step_text, time);
    }
    // With two layers, the active one's name and time.
    try t.openTimed(&.{ "a", "b" }, 3);
    try t.expectHud("a", "4/7", "1");
    try t.activate(1);
    try t.expectHud("b", "4/7", "1.5");
}

test "028 US5-1/US5-2: times past 4,096 stay on the timeline" {
    var t: Test028 = undefined;
    try t.init(&.{});
    defer t.deinit();
    try t.writePvd("p.pvd", 2100, 0.0);
    try t.writePvd("q.pvd", 2100, 0.5);
    try t.writePvd("few.pvd", 1997, 0.5);
    try t.load("p.pvd");
    try t.sync("time_value");
    _ = try t.call("zvr_add_layer", .{ .path = try t.path("q.pvd"), .visible = false });
    try t.show(1, true);
    try t.step(4199);
    try t.expectState("4199/4200 p.pvd[2099]@2099=70 q.pvd[2099]@2099.5=70");
    try t.show(1, false);
    try t.expectState("2099/2100 p.pvd[2099]@2099=70 q.pvd hidden");
    try t.show(1, true);
    try t.expectState("4199/4200 p.pvd[2099]@2099=70 q.pvd[2099]@2099.5=70");
    _ = try t.call("zvr_add_layer", .{ .path = try t.path("few.pvd"), .visible = false });
    try t.expectState("4199/4200 p.pvd[2099]@2099=70 q.pvd[2099]@2099.5=70 few.pvd hidden");
    // 2100 + 1997 = 4097 times.
    try t.remove(1);
    try t.show(2, true);
    try t.expectState("4096/4097 p.pvd[2099]@2099=70 few.pvd[1996]@1996.5=70");
}

test "028 US6-1: the error for an unknown time_sync lists every value it takes" {
    var t: Test028 = undefined;
    try t.init(&.{});
    defer t.deinit();
    try t.expectError("Invalid time_sync 'seconds' (expected step_index|time_value|step|time)", "zvr_configure_comparison", .{ .time_sync = "seconds" });
    for ([_][]const u8{ "step_index", "time_value", "step", "time" }) |mode| try t.sync(mode);
}

test "028 US7-1: the +X spacing is measured on the steps the new time sync shows" {
    // Step 2 of `s` has the edge 1, time 2 shows its step 1 with the edge 3.
    const s: Test028Series = .{ .name = "s", .times = &.{ "0.5", "1.5", "2.5" }, .min = 80, .sizes = &.{ 9.0, 3.0, 1.0 } };
    var offsets: [2]f64 = undefined;
    for (&offsets, [_]bool{ true, false }) |*offset, at_once| {
        var t: Test028 = undefined;
        try t.init(&.{ s, test028_a });
        defer t.deinit();
        try t.load("s");
        try t.add("a");
        try t.choose("TimeValue");
        try t.step(2);
        try t.activate(1);
        if (at_once) {
            _ = try t.call("zvr_configure_comparison", .{ .time_sync = "time_value", .auto_space_x = true });
        } else {
            try t.sync("time_value");
            _ = try t.call("zvr_configure_comparison", .{ .auto_space_x = true });
        }
        try t.expectState("4/7 s[1]@1.5=81 a[2]@2=12");
        const layers = (try t.call("zvr_configure_layer", .{})).get("layers").?.array.items;
        offset.* = jsonNumber(layers[1].object.get("offset").?.array.items[0]) - jsonNumber(layers[0].object.get("offset").?.array.items[0]);
    }
    try std.testing.expectEqual(offsets[1], offsets[0]);
    // `a` starts where `s` ends, or later.
    try std.testing.expect(offsets[0] >= 3.0);
}

test "028 US7-2/US7-3: zvr_set_timestep and zvr_render_snapshot report the shared time and the chosen axis" {
    var t: Test028 = undefined;
    try t.init(&.{ test028_a, test028_b, test028_early, test028_late, test028_plain });
    defer t.deinit();
    const Case = struct { names: []const []const u8, mode: []const u8, step: u32, time: f64 };
    for ([_]Case{
        .{ .names = &.{ "a", "b" }, .mode = "time_value", .step = 1, .time = 0.5 },
        .{ .names = &.{ "late", "early" }, .mode = "time_value", .step = 0, .time = 0.0 },
        .{ .names = &.{ "plain", "a" }, .mode = "time_value", .step = 3, .time = 3.0 },
        // As before 028: layer 0's own time.
        .{ .names = &.{ "b", "a" }, .mode = "step_index", .step = 1, .time = 1.5 },
        .{ .names = &.{"b"}, .mode = "time_value", .step = 1, .time = 1.5 },
    }) |case| {
        errdefer std.debug.print("{s} first, {s}\n", .{ case.names[0], case.mode });
        try t.sync("step_index");
        try t.openTimed(case.names, 0);
        try t.sync(case.mode);
        const moved = try t.call("zvr_set_timestep", .{ .step = case.step });
        try std.testing.expectEqual(case.time, jsonNumber(moved.get("time_value").?));
        try std.testing.expectEqualStrings("TimeValue", moved.get("time_variable").?.string);
        const snap = try t.call("zvr_render_snapshot", .{ .width = 64, .height = 64 });
        try std.testing.expectEqualStrings("TimeValue", snap.get("time_variable").?.string);
    }
    // No visible layer has the axis: the step order.
    try t.openTimed(&.{ "plain", "a" }, 0);
    try t.show(1, false);
    try std.testing.expectEqualStrings("sequence_index", (try t.call("zvr_set_timestep", .{ .step = 1 })).get("time_variable").?.string);
}
