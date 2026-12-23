//! The interactive 3D Studio window host: worker, progress, keys, UI actions,
//! GUI exports, and their tests (moved from `src/render/vk_context.zig` in refactor step S5).

const std = @import("std");
const builtin = @import("builtin");
const soa = @import("data").soa_mesh;
const camera = @import("render").camera;
const plane_slice = @import("mesh").plane_slice;
const dataset_sequence = @import("mesh").dataset_sequence;
const playback_controller = @import("mesh").playback_controller;
const glyph_atlas = @import("font").glyph_atlas;
const studio_overlay = @import("ui").studio_overlay;
const video_exporter = @import("media").video_exporter;
const ffmpeg_job = @import("media").ffmpeg_job;
const ffmpeg_locator = @import("export").ffmpeg_locator;
const window = @import("platform").window;
const menu_model = @import("ui").menu_model;
const dialog = @import("platform").dialog;
const layer_manager = @import("mesh").layer_manager;
const reload = @import("mesh").reload;
const shared_mesh = @import("mesh").shared_mesh;
const step_lru_cache = @import("mesh").step_lru_cache;
const ui_scale = @import("base").ui_scale;
const shell_layout = @import("base").shell_layout;
const process_memory = @import("platform").process_memory;
const vk_context = @import("render").vk_context;

const DisplayConfig = vk_context.DisplayConfig;
const PushConstants = vk_context.PushConstants;
const RenderParams = vk_context.RenderParams;
const SwapchainState = vk_context.SwapchainState;
const VkContext = vk_context.VkContext;
const c = vk_context.c;
const countNonBackgroundPixels = vk_context.countNonBackgroundPixels;
const default_font_bytes = vk_context.default_font_bytes;
const testSaveOptionalScreenshot = vk_context.testSaveOptionalScreenshot;
const testT039Camera = vk_context.testT039Camera;
const testT039CubeMesh = vk_context.testT039CubeMesh;
const testT039DiffCount = vk_context.testT039DiffCount;
const testT039Inside = vk_context.testT039Inside;
const testWriteTriangleVtk = vk_context.testWriteTriangleVtk;

/// Options for launching the interactive 3D Studio window.
pub const StudioWindowOptions = struct {
    title: [*:0]const u8 = "ZiVRA",
    initial_slice_enabled: bool = false,
    initial_slice_axis: plane_slice.Axis = .z,
    initial_slice_pos: f32 = 0.5,
    initial_fps: f32 = 15.0,
    max_frames: ?u32 = null,
    prefer_software: bool = false,
    font_bytes: ?[]const u8 = null,
    /// Initial coloring scalar for `initial_path` (`name` / `point:name` / `cell:name`,
    /// `view --scalar`). Resolved on the first rendered step; unknown names show a toast.
    initial_scalar: ?[]const u8 = null,
    /// Initial time variable for `initial_path` (`DatasetSequence.findTimeAxis` spec,
    /// `view --time-var`). Scans time sources on the worker when not found right after open.
    initial_time_var: ?[]const u8 = null,
    /// Positional dataset paths. Two or more open as ONE sequential layer
    /// (`DatasetSequence.openPaths`, natural-sorted) and replace `initial_path`;
    /// with fewer, `initial_path` is opened as before.
    initial_paths: []const []const u8 = &.{},
    /// `--layer <path>` entries, each opened as one extra overlay layer
    /// (`LayerManager.addFromPaths`) after the primary dataset.
    layer_paths: []const []const u8 = &.{},
    /// `--layout` / `--color-scale` / `--compare-hud` (FR-015).
    initial_comparison: layer_manager.ComparisonConfig = .{},
    /// Appearance per layer index (0 = positional paths, 1.. = each `--layer`);
    /// empty keeps the `LayerManager.addLayer` defaults.
    initial_layer_appearances: []const layer_manager.LayerAppearance = &.{},
    /// `--auto-space-x`: `autoSpaceLayersX` runs once the worker has loaded the first step.
    initial_auto_space_x: bool = false,
    /// Where GUI video exports look for ffmpeg (`ffmpeg_locator.resolve`, `EXP-014`).
    ffmpeg_candidates: []const ffmpeg_locator.Candidate = &ffmpeg_locator.default_candidates,
    /// Internal loader performance settings (`015`: threads, LRU budget, prefetch).
    perf: step_lru_cache.LoaderPerfConfig = .{},
    /// `ffmpeg_locator.Resolved.path_missing`: 「探した場所」 says `PATH` had no
    /// `ffmpeg.exe` (021 FR-004).
    ffmpeg_path_missing: bool = false,
};

/// Summary metrics returned when `runStudioWindow` exits.
pub const StudioRunStats = struct {
    frames_rendered: u32,
    validation_errors: u32,
    final_step: u32,
};

const WorkerGpuKey = struct {
    seq_gen: u64 = 0,
    local_step: u32,
    slice_enabled: bool,
    local_plane: [4]f32,
    scalar_idx: ?usize,

    fn eql(a: WorkerGpuKey, b: WorkerGpuKey) bool {
        const sc_same = if (a.scalar_idx) |av|
            (if (b.scalar_idx) |bv| av == bv else false)
        else
            b.scalar_idx == null;
        if (a.seq_gen != b.seq_gen or a.local_step != b.local_step or a.slice_enabled != b.slice_enabled or !sc_same) return false;
        if (!a.slice_enabled) return true;
        return std.mem.eql(f32, &a.local_plane, &b.local_plane);
    }
};

const LayerPayloadKind = enum {
    none,
    shared_full,
    owned_sliced,
};

const LayerCommitEntry = struct {
    layer_id: u32,
    visible: bool = false,
    pre_start_hidden: bool = false,
    local_step: u32 = 0,
    key: WorkerGpuKey = .{ .local_step = 0, .slice_enabled = false, .local_plane = .{ 0, 0, 0, 0 }, .scalar_idx = null },
    has_mesh: bool = false,
    already_on_gpu: bool = false,
    failed: bool = false,
    payload_kind: LayerPayloadKind = .none,
    shared: ?*shared_mesh.SharedMesh = null,
    scalar_proj: shared_mesh.ScalarProjection = .{},
    sliced_mesh: soa.SoaMesh = .empty,
    /// Range of the step's mesh before the CPU slice that made `sliced_mesh`
    /// (`VkContext.setSlotGuideBBox`); `null` when not cut.
    guide_bbox: ?soa.BoundingBox = null,
    stats: layer_manager.LayerStats = .{},

    fn deinitPayload(self: *LayerCommitEntry, gpa: std.mem.Allocator) void {
        if (self.shared) |s| {
            s.release();
            self.shared = null;
        }
        self.scalar_proj.deinit(gpa);
        if (self.payload_kind == .owned_sliced) {
            self.sliced_mesh.deinit(gpa);
        }
        self.payload_kind = .none;
        self.has_mesh = false;
    }
};

/// `StudioHost.loading_layer` is no longer waited for once the worker commits
/// `layer_id` with a mesh, as already on the GPU, or as failed.
fn loadingLayerCommitted(loading_layer: ?u32, layer_id: u32, entry: *const LayerCommitEntry) bool {
    return loading_layer == layer_id and (entry.has_mesh or entry.already_on_gpu or entry.failed);
}

/// `StudioHost.loading_layer` is no longer waited for when the layer `id`
/// being added is gone from `layers` or hidden.
fn loadingLayerAbandoned(layers: *const layer_manager.LayerManager, id: u32) bool {
    const i = layers.findIndexById(id);
    return i == null or !layers.layers.items[i.?].visible;
}

/// Uploads the mesh of a worker entry to `slot_index`, with the range before
/// its CPU slice for the scene guides (`setSlotGuideBBox`).
fn uploadStudioEntry(vk: *VkContext, gpa: std.mem.Allocator, slot_index: usize, entry: *const LayerCommitEntry) !void {
    switch (entry.payload_kind) {
        .shared_full => {
            const s = entry.shared orelse return error.InvalidState;
            try vk.uploadPreparedMeshToSlot(gpa, slot_index, .{
                .mesh = &s.mesh,
                .normals = s.normals,
                .tri_indices = s.tri_indices.indices,
                .topology_id = s.tri_indices.topology_id,
                .explicit_line_indices = s.explicit_line_indices,
                .scalars = entry.scalar_proj.values,
                .bbox = s.raw_bbox,
                .scalar_range = entry.scalar_proj.range,
                .has_scalar = entry.scalar_proj.has_scalar,
            });
        },
        .owned_sliced => try vk.uploadSoaMeshToSlot(gpa, slot_index, &entry.sliced_mesh),
        .none => return,
    }
    try vk.setSlotGuideBBox(slot_index, entry.guide_bbox);
}

const StudioStepPayload = struct {
    entries: []LayerCommitEntry = &.{},
    union_shifted_bbox: soa.BoundingBox = .empty,
    slice_plane_world: [4]f32 = .{ 0.0, 0.0, 1.0, 0.0 },
    slice_enabled: bool = false,
    gpa: std.mem.Allocator,

    fn deinit(self: *StudioStepPayload) void {
        for (self.entries) |*e| {
            e.deinitPayload(self.gpa);
        }
        if (self.entries.len > 0) self.gpa.free(self.entries);
        self.entries = &.{};
    }

    fn deinitFn(p: StudioStepPayload) void {
        var copy = p;
        copy.deinit();
    }
};

const StudioCtrl = playback_controller.PlaybackController(StudioStepPayload);

const StudioLoader = struct {
    io: std.Io,
    gpa: std.mem.Allocator,
    mutex: std.Io.Mutex = .init,
    /// Multi-layer manager (`FR-003`, `FR-004`, `FR-010`..`FR-014`). Every layer
    /// owns its own `LayerStepCache` (`step_cache`) so both primary and extra
    /// layers are cached and sliced asynchronously by `studioWorkerMain` and
    /// committed atomically in one `StudioStepPayload` (`atomicMultiLayerSyncInv`).
    layers: layer_manager.LayerManager = .{},
    /// Confirmed GPU upload keys per `layer.id` (set by UI thread after upload succeeds).
    gpu_keys: std.AutoHashMapUnmanaged(u32, WorkerGpuKey) = .empty,
    /// Cross-layer byte-bounded LRU cache holding immutable `SharedMesh` handles (`015` FR-012).
    step_cache: ?step_lru_cache.StepLruCache = null,
    /// Latest committed `SharedMesh` per `layer.id` (kept for catalog, common scalar, and oversized static-cell reuse).
    active_shared: std.AutoHashMapUnmanaged(u32, *shared_mesh.SharedMesh) = .empty,
    /// Internal performance settings (`015` FR-005, FR-012, FR-013).
    perf: step_lru_cache.LoaderPerfConfig = .{},
    /// Set by the UI thread; the worker runs `scanTimeSources` on its next request.
    scan_requested: bool = false,
    /// Set by the worker when a scan finished; cleared by the UI thread (toast).
    scan_done: bool = false,
    /// `scanTimeSources` has run for the current dataset.
    time_scanned: bool = false,
    /// Scalar field / time axis counts last given to `StudioCtrl.resetDatasetShape`.
    shape_scalar_count: usize = 0,
    shape_time_count: u32 = 1,
    pending_scalar: ?[]const u8 = null,
    pending_time_var: ?[]const u8 = null,
    /// Name of the time axis chosen in the 「時間変数」 list (`013` FR-032): the
    /// worker gives it to every layer by name. Empty: the candidate at the
    /// request's `time_axis_id`.
    /// Owned and whole (not cut to `StudioCatalog.name_cap`).
    time_axis_name: std.ArrayList(u8) = .empty,
    /// The time axis found in the heads of the steps (`013` FR-034), used
    /// while nothing is chosen. Owned.
    default_time_axis_name: std.ArrayList(u8) = .empty,
    /// Owns the time axis name a folder reload selects again after its scan
    /// (`pending_time_var` points here; the old sequence is gone by then).
    reload_time_var_buf: [StudioCatalog.name_cap * 2]u8 = undefined,
    /// The pending scan was started by a folder reload: its 「時間変数の候補」
    /// toast would hide the reload toast, so it is not shown.
    scan_quiet: bool = false,
    /// A folder reload replaced the file lists and its first result has not
    /// been taken yet: a shape reset that result brings keeps playback (`012` T048).
    reload_shape_pending: bool = false,
    /// A folder reload lost times only a whole scan finds: with time sync the
    /// controller keeps its total until that scan is done (`027` FR-005).
    total_after_scan: bool = false,
    /// With time sync, the time the user chose and the step that shows it, the
    /// nearest one when no visible layer has that time (`027` FR-012). Only the
    /// UI thread uses it.
    kept_time: ?struct { step: u32, time: f64 } = null,
    /// `--auto-space-x`: the worker runs `autoSpaceLayersX` once after the first
    /// step has filled each layer's `raw_bbox`.
    pending_auto_space_x: bool = false,

    fn lruCacheLocked(self: *StudioLoader) *step_lru_cache.StepLruCache {
        if (self.step_cache == null) {
            self.step_cache = step_lru_cache.StepLruCache.init(self.gpa, self.perf.lru_budget_bytes);
        }
        return &self.step_cache.?;
    }

    fn setActiveSharedLocked(self: *StudioLoader, layer_id: u32, shared: *shared_mesh.SharedMesh) void {
        if (self.active_shared.get(layer_id)) |old| {
            if (old == shared) return;
            old.release();
        }
        const retained = shared.retain();
        self.active_shared.put(self.gpa, layer_id, retained) catch {
            retained.release();
        };
    }

    fn evictLayerCacheLocked(self: *StudioLoader, layer_id: u32) void {
        if (self.step_cache) |*cache| cache.evictLayer(layer_id);
        if (self.active_shared.fetchRemove(layer_id)) |kv| kv.value.release();
    }

    fn clearAllCachesLocked(self: *StudioLoader) void {
        if (self.step_cache) |*cache| cache.clear();
        var it = self.active_shared.valueIterator();
        while (it.next()) |ptr| ptr.*.release();
        self.active_shared.clearRetainingCapacity();
    }

    fn layerCachedMeshLocked(self: *const StudioLoader, layer_id: u32) ?*const soa.SoaMesh {
        const s = self.active_shared.get(layer_id) orelse return null;
        return &s.mesh;
    }

    fn layerSharedRetainedLocked(self: *StudioLoader, layer_id: u32, seq_gen: u64) ?*shared_mesh.SharedMesh {
        if (self.step_cache) |*cache| {
            if (cache.latestForLayerRetained(layer_id, seq_gen)) |s| return s;
        }
        if (self.layers.findIndexById(layer_id)) |idx| {
            if (self.layers.layers.items[idx].seq_gen == seq_gen) {
                if (self.active_shared.get(layer_id)) |s| return s.retain();
            }
        }
        return null;
    }

    fn deinit(self: *StudioLoader) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.clearAllCachesLocked();
        if (self.step_cache) |*cache| cache.deinit();
        self.step_cache = null;
        self.active_shared.deinit(self.gpa);
        self.gpu_keys.deinit(self.gpa);
        self.layers.deinit(self.gpa);
        self.time_axis_name.deinit(self.gpa);
        self.default_time_axis_name.deinit(self.gpa);
    }

    /// The time axis name chosen in the list, or `null` (`013` FR-032).
    fn chosenTimeAxisName(self: *const StudioLoader) ?[]const u8 {
        return if (self.time_axis_name.items.len > 0) self.time_axis_name.items else null;
    }

    /// The axis every layer gets by name: the chosen one, else the one found
    /// in the heads (`013` FR-034), else `null`.
    fn shownTimeAxisName(self: *const StudioLoader) ?[]const u8 {
        if (self.chosenTimeAxisName()) |name| return name;
        return if (self.default_time_axis_name.items.len > 0) self.default_time_axis_name.items else null;
    }

    /// Reads the heads of the layers opened, added or reloaded since the last
    /// pass (`013` FR-034); the first time found becomes the default axis.
    /// Caller holds `mutex` (the worker).
    fn scanLayerHeadsLocked(self: *StudioLoader) void {
        for (self.layers.layers.items) |*layer| {
            if (layer.seq.head_scanned) continue;
            const found = layer.seq.scanHeadTimeSources(self.io) catch false;
            if (!found or self.default_time_axis_name.items.len > 0) continue;
            for (layer.seq.timeAxis().available_sources) |src| {
                if (src.kind != .field_time_value) continue;
                self.default_time_axis_name.appendSlice(self.gpa, src.name) catch self.default_time_axis_name.clearRetainingCapacity();
                break;
            }
        }
    }

    fn hasDataset(self: *StudioLoader) bool {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.layers.layerCount() > 0;
    }

    fn primarySeq(self: *StudioLoader) ?*dataset_sequence.DatasetSequence {
        if (self.layers.layers.items.len == 0) return null;
        return &self.layers.layers.items[0].seq;
    }

    fn primaryCachedMeshLocked(self: *StudioLoader) ?*const soa.SoaMesh {
        if (self.layers.layers.items.len == 0) return null;
        return self.layerCachedMeshLocked(self.layers.layers.items[0].id);
    }

    fn confirmGpuKey(self: *StudioLoader, io: std.Io, layer_id: u32, key: WorkerGpuKey) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.gpu_keys.put(self.gpa, layer_id, key) catch {};
    }

    fn invalidateGpuKey(self: *StudioLoader, io: std.Io, layer_id: u32) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        _ = self.gpu_keys.remove(layer_id);
    }

    fn clearAllGpuKeys(self: *StudioLoader, io: std.Io) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.gpu_keys.clearRetainingCapacity();
    }

    /// Drops primary scan/pending state, caches, and confirmed GPU keys. Caller holds `mutex`.
    fn resetPrimaryCacheLocked(self: *StudioLoader) void {
        self.clearAllCachesLocked();
        self.gpu_keys.clearRetainingCapacity();
        self.scan_requested = false;
        self.scan_done = false;
        self.time_scanned = false;
        self.pending_scalar = null;
        self.pending_time_var = null;
        self.scan_quiet = false;
        self.reload_shape_pending = false;
        self.total_after_scan = false;
    }

    /// Keeps the name of time axis candidate `id` as the chosen one (`013`
    /// FR-032). An `id` past the candidates keeps nothing. Caller holds `mutex`.
    fn chooseTimeAxisLocked(self: *StudioLoader, id: u32) void {
        var buf: [StudioCatalog.max_items]layer_manager.TimeAxisCandidate = undefined;
        const cands = buf[0..self.layers.timeAxisCandidates(&buf)];
        if (id >= cands.len) return;
        self.time_axis_name.clearRetainingCapacity();
        // Without memory nothing is chosen: the request's id still applies.
        self.time_axis_name.appendSlice(self.gpa, cands[id].name) catch self.time_axis_name.clearRetainingCapacity();
    }

    /// The user chose time axis candidate `id`; the worker gives it to every
    /// layer. The new epoch comes before the caller releases `mutex`, so a
    /// result of the old axis is dropped at lock 2 (`027` FR-004). Caller holds
    /// `mutex`.
    fn setTimeAxisLocked(self: *StudioLoader, ctrl: *StudioCtrl, id: u32) void {
        self.chooseTimeAxisLocked(id);
        self.kept_time = null;
        _ = ctrl.setTimeAxis(id);
    }

    /// Number of time axis candidates (`StudioCatalog.time_axis_count`, `013`
    /// FR-032). Caller holds `mutex`.
    fn timeAxisCandidateCountLocked(self: *const StudioLoader) u32 {
        var buf: [StudioCatalog.max_items]layer_manager.TimeAxisCandidate = undefined;
        return @intCast(@max(self.layers.timeAxisCandidates(&buf), 1));
    }

    /// Index of the candidate named `name` (case-insensitive), or `null`.
    /// Caller holds `mutex`.
    fn timeAxisCandidateIndexLocked(self: *const StudioLoader, name: []const u8) ?u32 {
        var buf: [StudioCatalog.max_items]layer_manager.TimeAxisCandidate = undefined;
        for (buf[0..self.layers.timeAxisCandidates(&buf)], 0..) |cand, i| {
            if (std.ascii.eqlIgnoreCase(cand.name, name)) return @intCast(i);
        }
        return null;
    }

    /// Candidate index of the CLI-style time variable `spec` (`findTimeAxis` on
    /// layer 0 first, so `index` and axis numbers work as before; then the
    /// candidate names of every visible layer, `013` FR-032). Caller holds `mutex`.
    fn timeAxisSpecIndexLocked(self: *const StudioLoader, spec: []const u8) ?u32 {
        if (self.layers.layerCount() > 0) {
            const seq0 = &self.layers.layers.items[0].seq;
            if (seq0.findTimeAxis(spec)) |id| {
                if (self.timeAxisCandidateIndexLocked(seq0.timeAxis().available_sources[id].name)) |i| return i;
            }
        }
        return self.timeAxisCandidateIndexLocked(spec);
    }

    /// Gives every layer the chosen time axis by name, or the candidate at `id`
    /// when none was chosen (`013` FR-032). Caller holds `mutex`.
    fn applyTimeAxisLocked(self: *StudioLoader, id: u32) void {
        if (self.shownTimeAxisName()) |name| {
            // While no visible layer has it, the step order; the name is kept
            // for when one is shown again (`013` FR-032).
            self.layers.applyTimeAxisByName(if (self.timeAxisCandidateIndexLocked(name) != null) name else dataset_sequence.sequence_index_name);
            return;
        }
        var buf: [StudioCatalog.max_items]layer_manager.TimeAxisCandidate = undefined;
        const cands = buf[0..self.layers.timeAxisCandidates(&buf)];
        if (cands.len == 0) return;
        // The name is borrowed from a sequence; `selectTimeAxis` keeps its
        // candidates.
        self.layers.applyTimeAxisByName(cands[@min(id, cands.len - 1)].name);
    }

    fn loadDatasetPath(
        self: *StudioLoader,
        path: []const u8,
        ctrl: *StudioCtrl,
        slice_cfg: StudioCtrl.SliceConfig,
    ) !void {
        var new_seq = try dataset_sequence.DatasetSequence.open(self.io, self.gpa, path);
        errdefer new_seq.deinit();
        try self.replaceAllLayers(new_seq, path, ctrl, slice_cfg);
    }

    fn loadDatasetPaths(
        self: *StudioLoader,
        paths: []const []const u8,
        ctrl: *StudioCtrl,
        slice_cfg: StudioCtrl.SliceConfig,
    ) !void {
        if (paths.len == 1) return self.loadDatasetPath(paths[0], ctrl, slice_cfg);
        var new_seq = try dataset_sequence.DatasetSequence.openPaths(self.io, self.gpa, paths);
        errdefer new_seq.deinit();
        try self.replaceAllLayers(new_seq, paths[0], ctrl, slice_cfg);
    }

    fn replaceAllLayers(
        self: *StudioLoader,
        new_seq: dataset_sequence.DatasetSequence,
        source_path: []const u8,
        ctrl: *StudioCtrl,
        slice_cfg: StudioCtrl.SliceConfig,
    ) !void {
        var new_layers: layer_manager.LayerManager = .{};
        _ = try new_layers.addLayer(self.gpa, new_seq, std.fs.path.basename(source_path), source_path);

        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        const prev_cmp = self.layers.comparison;
        self.resetPrimaryCacheLocked();
        // New data: nothing chosen, nothing found yet (`013` FR-032, FR-034).
        self.time_axis_name.clearRetainingCapacity();
        self.default_time_axis_name.clearRetainingCapacity();
        self.kept_time = null;
        self.layers.deinit(self.gpa);
        self.layers = new_layers;
        self.layers.comparison = prev_cmp;
        self.shape_scalar_count = 0;
        self.shape_time_count = self.timeAxisCandidateCountLocked();
        const representation = ctrl.latestParams().representation;
        _ = ctrl.resetDatasetShape(.{
            .total_steps = self.layers.globalTotalSteps(),
            .scalar_field_count = 0,
            .time_axis_count = self.shape_time_count,
        }, .{
            .step = 0,
            .slice = slice_cfg,
            .representation = representation,
        });
    }

    /// Opens `paths` OUTSIDE `self.mutex` (`FR-004` / 案 13: inflating a 2 GiB
    /// `.tar.gz` never stalls the worker or UI lock), then appends the layer under
    /// `self.mutex` and wakes the worker to load and commit the new layer atomically.
    fn addLayerFromPaths(self: *StudioLoader, paths: []const []const u8, ctrl: *StudioCtrl) !usize {
        std.debug.assert(paths.len > 0);
        var new_seq = if (paths.len == 1)
            try dataset_sequence.DatasetSequence.open(self.io, self.gpa, paths[0])
        else
            try dataset_sequence.DatasetSequence.openPaths(self.io, self.gpa, paths);
        errdefer new_seq.deinit();

        const base_name = std.fs.path.basename(paths[0]);
        const layer_name = if (base_name.len > 0) base_name else paths[0];

        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.appendLayerLocked(ctrl, new_seq, layer_name, paths[0]);
    }

    /// Appends a layer, which owns `new_seq` unless this fails, and returns its
    /// index. The new epoch comes before the caller releases `mutex`, as in
    /// `setTimeAxisLocked`. Caller holds `mutex`.
    fn appendLayerLocked(
        self: *StudioLoader,
        ctrl: *StudioCtrl,
        new_seq: dataset_sequence.DatasetSequence,
        name: []const u8,
        source_path: []const u8,
    ) !usize {
        const time = self.chosenTimeLocked(ctrl.latestParams().step);
        _ = try self.layers.addLayer(self.gpa, new_seq, name, source_path);
        self.syncTimelineShapeLocked(ctrl, time, false);
        // Wake worker even if `globalTotalSteps` did not change (e.g. adding a 1-step layer).
        _ = ctrl.userUpdateViewportParams(ctrl.latestParams());
        return self.layers.layerCount() - 1;
    }

    /// Removes the layer at `index`. With `stash`, the layer is moved into it
    /// (kept alive for `restoreLayer`, `FR-015`) instead of being released.
    fn removeLayerAt(
        self: *StudioLoader,
        index: usize,
        ctrl: *StudioCtrl,
        slice_cfg: StudioCtrl.SliceConfig,
        stash: ?*layer_manager.LayerManager,
    ) !void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        const time = self.chosenTimeLocked(ctrl.latestParams().step);
        if (index < self.layers.layerCount()) {
            const removed_id = self.layers.layers.items[index].id;
            _ = self.gpu_keys.remove(removed_id);
            self.evictLayerCacheLocked(removed_id);
        }
        if (stash) |st| {
            try detachLayerInto(&self.layers, self.gpa, index, st);
        } else {
            try self.layers.removeAt(self.gpa, index);
        }
        if (index != 0) {
            self.syncTimelineShapeLocked(ctrl, time, self.layers.comparison.time_sync == .time_value);
            _ = ctrl.userUpdateViewportParams(ctrl.latestParams());
            return;
        }
        self.resetPrimaryShapeLocked(ctrl, slice_cfg, time);
    }

    /// Puts the layer stashed by `removeLayerAt` back at list position `index`
    /// (clamped), focused again when `make_active`. Slots follow list positions,
    /// so every GPU key and upload record is dropped and the worker commits all
    /// visible layers again. Returns the restored position.
    fn restoreLayer(
        self: *StudioLoader,
        stash: *layer_manager.LayerManager,
        index: usize,
        make_active: bool,
        ctrl: *StudioCtrl,
        slice_cfg: StudioCtrl.SliceConfig,
    ) !usize {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        const time = self.chosenTimeLocked(ctrl.latestParams().step);
        const pos = try reinsertStashedLayer(&self.layers, self.gpa, stash, index, make_active);
        self.gpu_keys.clearRetainingCapacity();
        self.layers.invalidateAllUploads();
        self.requestLostTimesLocked();
        if (pos != 0) {
            self.syncTimelineShapeLocked(ctrl, time, false);
            _ = ctrl.userUpdateViewportParams(ctrl.latestParams());
            return pos;
        }
        self.resetPrimaryShapeLocked(ctrl, slice_cfg, time);
        return pos;
    }

    /// Layer 0 changed (removed or put back): primary scan state and the
    /// controller's dataset shape start over, at the step for `time`
    /// (`stepForTimeLocked`). Caller holds `mutex`.
    fn resetPrimaryShapeLocked(self: *StudioLoader, ctrl: *StudioCtrl, slice_cfg: StudioCtrl.SliceConfig, time: ?f64) void {
        self.resetPrimaryCacheLocked();
        self.shape_scalar_count = 0;
        const latest = ctrl.latestParams();
        if (self.primarySeq() != null) {
            self.requestLostTimesLocked();
            // The request below starts at axis 0.
            self.refreshTimelineLocked(0);
            self.shape_time_count = self.timeAxisCandidateCountLocked();
            _ = ctrl.resetDatasetShape(.{
                .total_steps = self.totalStepsLocked(ctrl),
                .scalar_field_count = 0,
                .time_axis_count = self.shape_time_count,
            }, .{
                .step = self.stepForTimeLocked(time, latest.step),
                .slice = latest.slice,
                .representation = latest.representation,
            });
        } else {
            self.shape_time_count = 1;
            // For the last layer put back by Undo; opening data forgets it.
            self.kept_time = if (time) |t| .{ .step = 0, .time = t } else null;
            _ = ctrl.resetDataset(1, slice_cfg);
        }
    }

    fn syncTimelineShape(self: *StudioLoader, ctrl: *StudioCtrl) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.syncTimelineShapeLocked(ctrl, self.chosenTimeLocked(ctrl.latestParams().step), false);
    }

    /// Switches the timeline synchronization mode and gives the controller the
    /// step and total of the new mode. The new epoch comes before the caller
    /// releases `mutex`, so a worker result of the old mode is dropped at lock 2
    /// (`027` FR-004). Caller holds `mutex`.
    fn setTimeSyncLocked(self: *StudioLoader, ctrl: *StudioCtrl, mode: layer_manager.TimeSyncMode) void {
        var params = ctrl.latestParams();
        params.step = self.layers.setTimeSyncMode(self.gpa, mode) catch self.layers.global_step;
        self.kept_time = null;
        _ = ctrl.resetDatasetShape(.{
            .total_steps = self.layers.globalTotalSteps(),
            .scalar_field_count = self.shape_scalar_count,
            .time_axis_count = self.shape_time_count,
        }, params);
    }

    /// With time sync, counts the time timeline again after the layers changed:
    /// reads the heads not read yet and selects the shown axis (`time_axis_id`
    /// when none is shown) first, so the total is the one the worker will find
    /// (`027` FR-005). Step sync counts files, nothing to do. Caller holds `mutex`.
    fn refreshTimelineLocked(self: *StudioLoader, time_axis_id: u32) void {
        if (self.layers.comparison.time_sync != .time_value) return;
        self.scanLayerHeadsLocked();
        self.applyTimeAxisLocked(time_axis_id);
        self.layers.rebuildTimeTimeline(self.gpa) catch {};
    }

    /// The total is not known before the pending scan. Caller holds `mutex`.
    fn totalWaitsForScanLocked(self: *const StudioLoader) bool {
        return self.total_after_scan and self.layers.comparison.time_sync == .time_value;
    }

    /// The total to give the controller: the old one while it waits for a scan.
    /// Caller holds `mutex`.
    fn totalStepsLocked(self: *const StudioLoader, ctrl: *StudioCtrl) u32 {
        return if (self.totalWaitsForScanLocked()) ctrl.playbackSnapshot().total_steps else self.layers.globalTotalSteps();
    }

    /// Asks for a whole scan while a layer needs it to have the time axis in use
    /// again (`DatasetSequence.needs_time_scan`). With time sync, the total waits
    /// for it when that layer is visible (`027` FR-005). Caller holds `mutex`.
    fn requestLostTimesLocked(self: *StudioLoader) void {
        for (self.layers.layers.items) |*layer| {
            if (!layer.seq.needs_time_scan) continue;
            self.scan_requested = true;
            self.scan_quiet = true;
            if (layer.visible and self.layers.comparison.time_sync == .time_value) self.total_after_scan = true;
        }
    }

    /// The time timeline holds times of the shown axis: `false` when the step
    /// order stands in for it (no visible layer has the axis), when the worker
    /// has not given the layers a new axis yet, or when nothing is visible.
    /// Caller holds `mutex`.
    fn timelineHasShownAxisLocked(self: *const StudioLoader) bool {
        const name = self.shownTimeAxisName() orelse {
            // The first candidate stands in (`timestep` of a PVD).
            for (self.layers.layers.items) |*layer| {
                if (layer.visible and !layer.time_axis_missing and layer.seq.timeAxis().kind != .sequence_index) return true;
            }
            return false;
        };
        if (std.ascii.eqlIgnoreCase(name, dataset_sequence.sequence_index_name)) return false;
        for (self.layers.layers.items) |*layer| {
            if (!layer.visible or layer.time_axis_missing) continue;
            return std.ascii.eqlIgnoreCase(layer.seq.timeAxis().name, name);
        }
        return false;
    }

    /// The time the user chose, shown by the controller's `step`: `null` with
    /// step sync, without times, and for a step chosen while a scan has to find
    /// the times. Asked before the layers change (`027` FR-012). Caller holds
    /// `mutex`.
    fn chosenTimeLocked(self: *const StudioLoader, step: u32) ?f64 {
        if (self.layers.comparison.time_sync != .time_value) return null;
        if (self.kept_time) |kept| if (kept.step == step) return kept.time;
        if (self.total_after_scan or !self.timelineHasShownAxisLocked()) return null;
        return self.layers.timelineTimeAt(step);
    }

    /// The step nearest to `time` (`chosenTimeLocked`) on the time timeline
    /// counted again, or `step` without a time or a timeline to look it up in
    /// (also while a scan has to find the times).
    /// Remembers `time`, so it comes back with the layers that have it (`027`
    /// FR-012). Caller holds `mutex`.
    fn stepForTimeLocked(self: *StudioLoader, time: ?f64, step: u32) u32 {
        self.kept_time = null;
        const t = time orelse return step;
        var next = step;
        if (!self.totalWaitsForScanLocked()) {
            const nearest = if (self.timelineHasShownAxisLocked()) self.layers.nearestTimelineStep(t) else null;
            next = nearest orelse @min(step, self.layers.globalTotalSteps() - 1);
            if (next != step) self.layers.setGlobalStep(next);
        }
        self.kept_time = .{ .step = next, .time = t };
        return next;
    }

    /// The user or playback went to `step`: a time kept for another step is no
    /// longer the one chosen, also when the step comes back before a result does.
    fn noteStepMoved(self: *StudioLoader, step: u32) void {
        if (self.kept_time) |kept| if (kept.step != step) {
            self.kept_time = null;
        };
    }

    /// Gives the controller the total of the layers and the step for `time`
    /// (`stepForTimeLocked`) when one of them changed, unless a scan has to find
    /// them first (`totalWaitsForScanLocked`). A new total stops playback,
    /// unless `keep_playing`. Caller holds `mutex`.
    fn syncTimelineShapeLocked(self: *StudioLoader, ctrl: *StudioCtrl, time: ?f64, keep_playing: bool) void {
        if (self.layers.layerCount() == 0) return;
        const latest = ctrl.latestParams();
        self.refreshTimelineLocked(latest.time_axis_id);
        var params = latest;
        params.step = self.stepForTimeLocked(time, latest.step);
        if (self.totalWaitsForScanLocked()) return;
        const total = self.layers.globalTotalSteps();
        const before = ctrl.playbackSnapshot();
        const same_total = before.total_steps == total;
        if (same_total and params.step == latest.step) return;
        defer if ((keep_playing or same_total) and before.is_playing) ctrl.setPlaying(true);
        _ = ctrl.resetDatasetShape(.{
            .total_steps = total,
            .scalar_field_count = self.shape_scalar_count,
            .time_axis_count = self.shape_time_count,
        }, params);
    }
};

/// UI-thread copy of the scalar field and time axis names shown in the variable card.
/// Fixed storage so `UiSnapshotState` slices stay valid for a whole event batch.
const StudioCatalog = struct {
    const max_items = 32;
    const name_cap = 64;

    scalar_names: [max_items][name_cap]u8 = undefined,
    scalar_items: [max_items]studio_overlay.ScalarChoice = undefined,
    scalar_len: usize = 0,
    /// Real field count of the listed mesh (may exceed `max_items`).
    scalar_field_count: usize = 0,
    /// Real field count of layer 0's cached mesh (the controller's scalar shape).
    primary_scalar_count: usize = 0,
    time_names: [max_items][name_cap]u8 = undefined,
    time_items: [max_items]studio_overlay.TimeAxisChoice = undefined,
    time_len: usize = 0,
    time_axis_count: u32 = 1,
    total_steps: u32 = 1,
    scanned: bool = false,

    fn scalars(self: *const StudioCatalog) []const studio_overlay.ScalarChoice {
        return self.scalar_items[0..self.scalar_len];
    }

    fn timeAxes(self: *const StudioCatalog) []const studio_overlay.TimeAxisChoice {
        return self.time_items[0..self.time_len];
    }

    /// Copies at most `name_cap` bytes of `name`, cut on a UTF-8 boundary.
    fn copyName(dst: *[name_cap]u8, name: []const u8) []const u8 {
        var n = @min(name.len, name_cap);
        if (n < name.len) {
            while (n > 0 and (name[n] & 0xC0) == 0x80) n -= 1;
        }
        @memcpy(dst[0..n], name[0..n]);
        return dst[0..n];
    }

    /// Refreshes the copy from `loader`. The caller holds `loader.mutex`.
    /// Reads scalar choices directly from the active layer's in-memory `LayerStepCache`.
    fn refreshLocked(self: *StudioCatalog, loader: *StudioLoader, list_active_scalars: bool) void {
        self.primary_scalar_count = 0;
        if (loader.primaryCachedMeshLocked()) |m| {
            self.primary_scalar_count = m.scalar_fields.fields.items.len;
        }

        if (list_active_scalars) {
            const active_idx = loader.layers.active_layer_index;
            if (active_idx < loader.layers.layerCount()) {
                const al = &loader.layers.layers.items[active_idx];
                if (al.visible) {
                    if (loader.layerCachedMeshLocked(al.id)) |m| {
                        self.setScalarsFromMesh(m);
                    } else {
                        self.clearScalars();
                    }
                } else {
                    self.clearScalars();
                }
            } else {
                self.clearScalars();
            }
        }

        self.time_len = 0;
        self.time_axis_count = 1;
        self.scanned = loader.time_scanned;
        if (loader.primarySeq() != null) {
            // Shared timeline of every layer (`globalTotalSteps`).
            self.total_steps = loader.layers.globalTotalSteps();
            // The names of the visible layers, each once (`013` FR-032).
            var buf: [max_items]layer_manager.TimeAxisCandidate = undefined;
            const cands = buf[0..loader.layers.timeAxisCandidates(&buf)];
            self.time_axis_count = @intCast(@max(cands.len, 1));
            for (cands) |cand| {
                const name = copyName(&self.time_names[self.time_len], cand.name);
                self.time_items[self.time_len] = .{ .kind = cand.kind, .name = name };
                self.time_len += 1;
            }
        }
    }

    /// Lists the scalar fields of `mesh` (the active layer's latest step).
    fn setScalarsFromMesh(self: *StudioCatalog, mesh: *const soa.SoaMesh) void {
        self.scalar_len = 0;
        const fields = mesh.scalar_fields.fields.items;
        self.scalar_field_count = fields.len;
        for (fields) |field| {
            if (self.scalar_len >= max_items) break;
            const name = copyName(&self.scalar_names[self.scalar_len], field.name);
            self.scalar_items[self.scalar_len] = .{ .domain = field.domain, .name = name };
            self.scalar_len += 1;
        }
    }

    fn clearScalars(self: *StudioCatalog) void {
        self.scalar_len = 0;
        self.scalar_field_count = 0;
    }
};

/// CLI comparison settings (FR-015), applied before the worker starts.
/// Appearance indices follow registration order, so a layer that failed to
/// load shifts the later indices. `initial_auto_space_x` arms
/// `pending_auto_space_x`, consumed by the worker after its first pass.
fn applyStudioStartupComparison(loader: *StudioLoader, opts: StudioWindowOptions) void {
    loader.mutex.lockUncancelable(loader.io);
    defer loader.mutex.unlock(loader.io);
    loader.layers.comparison = opts.initial_comparison;
    for (opts.initial_layer_appearances, 0..) |app, k| {
        if (k >= loader.layers.layers.items.len) break;
        loader.layers.layers.items[k].appearance = app;
    }
    loader.pending_auto_space_x = opts.initial_auto_space_x;
}

/// `view --repr` (`013` FR-009, `research.md` 1.3): the representation the
/// caller preset in `vk.display` becomes the first layer's own, and the global
/// default goes back to `.auto`, so layers added later start in `.auto`.
/// Without a layer (the welcome screen) the value is dropped.
fn applyStudioStartupRepresentation(vk: *VkContext, loader: *StudioLoader) void {
    const mode = vk.display.representation;
    vk.display.representation = .auto;
    if (mode == .auto) return;
    loader.mutex.lockUncancelable(loader.io);
    defer loader.mutex.unlock(loader.io);
    loader.layers.setRepresentation(0, mode) catch return;
    // Before the first upload, so that the wireframe edges are built with it.
    vk.ensureSlotCount(1) catch return;
    _ = vk.setSlotRepresentation(0, mode) catch {};
}

/// Where `studioWorkerRun` calls a test's hook. The worker holds no lock there.
const StudioWorkerStage = enum {
    /// After the unlocked parse and its epoch check, before short lock 2.
    parsed,
    /// After short lock 2 and its epoch check, before the commit entries.
    locked,
};

/// Lets a test act as the UI thread at a fixed point of a worker pass (`027`).
const StudioWorkerTestHook = struct {
    ptr: *anyopaque,
    run: *const fn (*anyopaque, StudioWorkerStage) void,
};

const StudioWorkerCtx = struct {
    ctrl: *StudioCtrl,
    loader: *StudioLoader,
    test_hook: if (builtin.is_test) ?StudioWorkerTestHook else void = if (builtin.is_test) null else {},

    fn reached(self: *const StudioWorkerCtx, stage: StudioWorkerStage) void {
        if (!builtin.is_test) return;
        if (self.test_hook) |hook| hook.run(hook.ptr, stage);
    }
};

fn studioWorkerMain(ctx: *const StudioWorkerCtx) void {
    while (ctx.ctrl.workerWaitAndStart()) |req| {
        studioWorkerRun(ctx, req);
        studioWorkerMaybePrefetch(ctx, req);
    }
}

fn computeLayerStatsFromProjection(
    mesh: *const soa.SoaMesh,
    proj: *const shared_mesh.ScalarProjection,
    local_step: u32,
    step_count: u32,
    step_time: f64,
    time_float32: bool,
    time_missing: bool,
) layer_manager.LayerStats {
    var sum: f64 = 0.0;
    var finite_count: usize = 0;
    for (proj.values) |v| {
        if (std.math.isFinite(v)) {
            sum += @as(f64, v);
            finite_count += 1;
        }
    }
    const has_var = finite_count > 0 and (proj.has_scalar or proj.range.max > proj.range.min);
    if (finite_count == 0) {
        return .{
            .has_scalar = false,
            .scalar_min = 0.0,
            .scalar_max = 1.0,
            .scalar_mean = 0.0,
            .vertex_count = mesh.vertexCount(),
            .cell_count = mesh.cellCount(),
            .local_step = local_step,
            .step_count = @max(step_count, 1),
            .step_time = step_time,
            .step_time_float32 = time_float32,
            .step_time_missing = time_missing,
        };
    }
    return .{
        .has_scalar = has_var,
        .scalar_min = proj.range.min,
        .scalar_max = proj.range.max,
        .scalar_mean = @floatCast(sum / @as(f64, @floatFromInt(finite_count))),
        .vertex_count = mesh.vertexCount(),
        .cell_count = mesh.cellCount(),
        .local_step = local_step,
        .step_count = @max(step_count, 1),
        .step_time = step_time,
        .step_time_float32 = time_float32,
        .step_time_missing = time_missing,
    };
}

/// Cancels a slice when the worker's request is no longer the latest.
const StudioWorkerCancelCtx = struct {
    ctrl: *StudioCtrl,
    epoch: u64,
    fn isCancelled(ptr: *const anyopaque) bool {
        const c_ctx: *const @This() = @ptrCast(@alignCast(ptr));
        return c_ctx.ctrl.workerShouldAbort(c_ctx.epoch);
    }
};

const LayerWorkItem = struct {
    layer_id: u32 = 0,
    seq_gen: u64 = 0,
    visible: bool = false,
    pre_start_hidden: bool = false,
    local_step: u32 = 0,
    active_scalar_idx: ?usize = null,
    offset: [3]f32 = .{ 0, 0, 0 },
    step_count: u32 = 1,
    step_time: f64 = 0.0,
    time_float32: bool = false,
    time_axis_missing: bool = false,
    uploaded: bool = false,
    confirmed_gpu_key: ?WorkerGpuKey = null,
    already_on_gpu: bool = false,
    failed: bool = false,
    freshly_parsed: bool = false,
    input: ?dataset_sequence.StepInputHandle = null,
    prev_shared: ?*shared_mesh.SharedMesh = null,
    shared: ?*shared_mesh.SharedMesh = null,
    scalar_proj: shared_mesh.ScalarProjection = .{},
    stats: layer_manager.LayerStats = .{},

    fn deinit(self: *LayerWorkItem, gpa: std.mem.Allocator) void {
        if (self.input) |*inp| {
            inp.deinit(gpa);
            self.input = null;
        }
        if (self.prev_shared) |ps| {
            ps.release();
            self.prev_shared = null;
        }
        if (self.shared) |s| {
            s.release();
            self.shared = null;
        }
        self.scalar_proj.deinit(gpa);
    }
};

/// Loads and commits one claimed request `req` using the 2-lock unlocked pipeline
/// (`015` FR-009..FR-012, `025` `playback_reload.qnt`):
///   1. Short lock 1: snapshot metadata, check LRU cache / GPU key, acquire `StepInputHandle`.
///   2. Unlocked: I/O, parallel parse, `SharedMesh` (static-cell reuse + normals), `ScalarProjection`.
///   3. Short lock 2: re-validate `layer_id` & `seq_gen`, insert into `StepLruCache`, compute `union_bbox`.
///   4. Unlocked: optional CPU slice (outside lock), build zero-copy `StudioStepPayload`.
///   5. Commit outside `loader.mutex`.
fn studioWorkerRun(ctx: *const StudioWorkerCtx, req: StudioCtrl.ViewportRequest) void {
    const CancelCtx = StudioWorkerCancelCtx;
    const gpa = ctx.loader.gpa;
    const io = ctx.loader.io;
    if (ctx.ctrl.workerShouldAbort(req.epoch)) {
        ctx.ctrl.workerAbortStale();
        return;
    }

    var work_list: std.ArrayList(LayerWorkItem) = .empty;
    defer {
        for (work_list.items) |*w| w.deinit(gpa);
        work_list.deinit(gpa);
    }

    var parse_threads: u32 = 1;

    // ---- Short Lock 1: Snapshot ----
    {
        ctx.loader.mutex.lockUncancelable(io);
        defer ctx.loader.mutex.unlock(io);

        const n_layers = ctx.loader.layers.layerCount();
        const maybe_seq = ctx.loader.primarySeq();
        if (n_layers == 0 or maybe_seq == null or maybe_seq.?.stepCount() == 0) {
            ctx.ctrl.workerFinishEmpty(req);
            return;
        }

        // Before a whole scan, so that only what the heads have becomes the default.
        ctx.loader.scanLayerHeadsLocked();
        if (ctx.loader.scan_requested) {
            ctx.loader.scan_requested = false;
            // Every layer (`013` FR-032). Full-scan speedup belongs to `016`.
            for (ctx.loader.layers.layers.items) |*layer| layer.seq.scanTimeSources(io) catch {};
            ctx.loader.time_scanned = true;
            ctx.loader.scan_done = true;
            ctx.loader.total_after_scan = false;
        }
        ctx.loader.applyTimeAxisLocked(req.time_axis_id);

        // Sync layer 0 scalar selection from the controller request (`set_active_scalar` / `--scalar`).
        ctx.loader.layers.layers.items[0].active_scalar_idx = req.active_scalar_idx;
        // The timeline first: seeking without it reads every time (`028` FR-010).
        ctx.loader.layers.rebuildTimeTimeline(gpa) catch {};
        ctx.loader.layers.setGlobalStep(req.step);
        parse_threads = ctx.loader.perf.effectiveParseThreads();

        work_list.ensureTotalCapacity(gpa, n_layers) catch {
            ctx.ctrl.workerAbortStale();
            return;
        };

        const lru = ctx.loader.lruCacheLocked();
        for (ctx.loader.layers.layers.items, 0..) |*layer, layer_idx| {
            const resolved_local = ctx.loader.layers.resolveLocalStep(layer_idx, req.step);
            const pre_start = layer.visible and resolved_local == null;
            const local_step = resolved_local orelse 0;
            const meta: ?dataset_sequence.TimestepEntry = if (!pre_start) (layer.seq.stepMeta(local_step) catch null) else null;
            var item = LayerWorkItem{
                .layer_id = layer.id,
                .seq_gen = layer.seq_gen,
                .visible = layer.visible,
                .pre_start_hidden = pre_start,
                .local_step = local_step,
                .active_scalar_idx = layer.active_scalar_idx,
                .offset = layer.appearance.offset,
                .step_count = layer.seq.stepCount(),
                .step_time = if (meta) |m| m.time_value else 0.0,
                .time_float32 = if (meta) |m| m.time_float32 else false,
                .time_axis_missing = layer.time_axis_missing or pre_start,
                .uploaded = layer.uploaded_step != null,
                .confirmed_gpu_key = ctx.loader.gpu_keys.get(layer.id),
                .stats = layer.stats,
            };
            // Time axis changes can keep the GPU geometry identical (`already_on_gpu`),
            // so always refresh time fields on `item.stats` (`013` FR-032, `018` FR-001).
            item.stats.step_time = item.step_time;
            item.stats.step_time_float32 = item.time_float32;
            item.stats.step_time_missing = item.time_axis_missing;

            if (layer.visible and !pre_start) {
                const flat_key = WorkerGpuKey{
                    .seq_gen = layer.seq_gen,
                    .local_step = local_step,
                    .slice_enabled = false,
                    .local_plane = .{ 0, 0, 0, 0 },
                    .scalar_idx = layer.active_scalar_idx,
                };
                // The statistics and the range may be of another step: a pass that
                // passed lock 2 before the user stepped back wrote them (`027` FR-011).
                if (!req.slice.enabled and item.uploaded and layer.stats.local_step == local_step) {
                    if (item.confirmed_gpu_key) |confirmed| {
                        if (WorkerGpuKey.eql(confirmed, flat_key)) {
                            item.already_on_gpu = true;
                        }
                    }
                }
                if (!item.already_on_gpu) {
                    const cache_key = step_lru_cache.StepCacheKey{
                        .layer_id = layer.id,
                        .seq_gen = layer.seq_gen,
                        .local_step = local_step,
                    };
                    if (lru.getRetained(cache_key)) |cached| {
                        item.shared = cached;
                    } else {
                        item.input = layer.seq.acquireStepInput(gpa, local_step) catch null;
                        if (item.input == null) {
                            item.failed = true;
                        } else {
                            item.prev_shared = ctx.loader.layerSharedRetainedLocked(layer.id, layer.seq_gen);
                        }
                    }
                }
            }
            work_list.appendAssumeCapacity(item);
        }
    }

    // ---- Unlocked Phase 1: I/O, Parse, SharedMesh, ScalarProjection ----
    var aborted = false;
    const parse_opts: dataset_sequence.ParseOptions = .{ .max_threads = parse_threads };
    for (work_list.items) |*item| {
        if (ctx.ctrl.workerShouldAbort(req.epoch)) {
            aborted = true;
            break;
        }
        if (!item.visible or item.pre_start_hidden or item.already_on_gpu or item.failed) continue;

        if (item.shared == null) {
            const inp = if (item.input) |*h| h else {
                item.failed = true;
                continue;
            };
            var raw = inp.loadMesh(io, gpa, parse_opts) catch {
                item.failed = true;
                continue;
            };
            const shared = shared_mesh.SharedMesh.createFromMesh(gpa, &raw, item.prev_shared) catch {
                raw.deinit(gpa);
                item.failed = true;
                continue;
            };
            raw.deinit(gpa); // moved out (empty no-op)
            item.shared = shared;
            item.freshly_parsed = true;
        }

        const shared = item.shared.?;
        item.scalar_proj = shared_mesh.ScalarProjection.project(gpa, shared, item.active_scalar_idx) catch {
            item.failed = true;
            continue;
        };
        item.stats = computeLayerStatsFromProjection(
            &shared.mesh,
            &item.scalar_proj,
            item.local_step,
            item.step_count,
            item.step_time,
            item.time_float32,
            item.time_axis_missing,
        );
    }

    if (aborted or ctx.ctrl.workerShouldAbort(req.epoch)) {
        ctx.ctrl.workerAbortStale();
        return;
    }

    ctx.reached(.parsed);
    // ---- Short Lock 2: Validate `seq_gen`, update LRU cache & layer stats, compute `union_bbox` ----
    var union_bbox: soa.BoundingBox = .empty;
    var world_plane: [4]f32 = .{ 0.0, 0.0, 1.0, 0.0 };
    {
        ctx.loader.mutex.lockUncancelable(io);
        defer ctx.loader.mutex.unlock(io);

        // Whether the result is dropped is decided before anything is written: a
        // dropped one leaves the layers as they are (`027` FR-004, `025`
        // `playback_reload.qnt` `lock2FreshInv`).
        aborted = ctx.ctrl.workerShouldAbort(req.epoch) or for (work_list.items) |*item| {
            const idx = ctx.loader.layers.findIndexById(item.layer_id) orelse break true;
            if (ctx.loader.layers.layers.items[idx].seq_gen != item.seq_gen) break true;
        } else false;

        const lru = ctx.loader.lruCacheLocked();
        for (work_list.items) |*item| {
            const idx = ctx.loader.layers.findIndexById(item.layer_id) orelse break;
            const layer = &ctx.loader.layers.layers.items[idx];
            if (layer.seq_gen != item.seq_gen) break;
            // The parsed meshes are valid for their key even when the result is dropped.
            if (item.visible and !item.failed and item.shared != null) {
                const shared = item.shared.?;
                if (item.freshly_parsed) {
                    const cache_key = step_lru_cache.StepCacheKey{
                        .layer_id = item.layer_id,
                        .seq_gen = item.seq_gen,
                        .local_step = item.local_step,
                    };
                    lru.put(cache_key, shared) catch {};
                    lru.parse_count += 1;
                }
                ctx.loader.setActiveSharedLocked(item.layer_id, shared);
            }
            if (aborted) continue;
            if (item.visible and item.pre_start_hidden) {
                layer.pre_start_hidden = true;
                layer.stats = item.stats;
            } else if (item.visible and !item.failed and (item.shared != null or item.already_on_gpu)) {
                layer.pre_start_hidden = false;
                if (item.shared) |shared| layer.raw_bbox = shared.raw_bbox;
                layer.stats = item.stats;
            }
            item.offset = layer.appearance.offset;
            item.uploaded = layer.uploaded_step != null;
            item.confirmed_gpu_key = ctx.loader.gpu_keys.get(item.layer_id);
        }

        if (!aborted) {
            if (ctx.loader.pending_auto_space_x) {
                ctx.loader.pending_auto_space_x = false;
                ctx.loader.layers.autoSpaceLayersX();
                for (work_list.items) |*item| {
                    if (ctx.loader.layers.findIndexById(item.layer_id)) |idx| {
                        item.offset = ctx.loader.layers.layers.items[idx].appearance.offset;
                    }
                }
            }
            union_bbox = ctx.loader.layers.unionVisibleShiftedBBox();
            if (req.slice.enabled and union_bbox.isValid()) {
                const ax_idx: usize = switch (req.slice.axis) {
                    .x => 0,
                    .y => 1,
                    .z => 2,
                };
                const min_v = union_bbox.min[ax_idx];
                const max_v = union_bbox.max[ax_idx];
                const world_pos = if (max_v > min_v)
                    min_v + (max_v - min_v) * req.slice.normalized_pos
                else
                    0.0;
                const pl = plane_slice.Plane.fromAxisPos(req.slice.axis, world_pos);
                world_plane = .{ pl.a, pl.b, pl.c, pl.d };
            }
        }
    }

    if (aborted or ctx.ctrl.workerShouldAbort(req.epoch)) {
        ctx.ctrl.workerAbortStale();
        return;
    }

    ctx.reached(.locked);
    // ---- Unlocked Phase 2: Build commit entries + CPU slice outside lock ----
    const n_layers = work_list.items.len;
    const entries = gpa.alloc(LayerCommitEntry, n_layers) catch {
        ctx.ctrl.workerAbortStale();
        return;
    };
    for (entries) |*e| e.* = .{ .layer_id = 0 };

    for (work_list.items, 0..) |*item, i| {
        entries[i].layer_id = item.layer_id;
        entries[i].visible = item.visible and !item.pre_start_hidden;
        entries[i].stats = item.stats;
        entries[i].local_step = item.local_step;

        if (ctx.ctrl.workerShouldAbort(req.epoch)) {
            aborted = true;
            break;
        }
        if (!item.visible or item.pre_start_hidden) continue;

        // What this result draws, also when it carries no mesh: the Studio loop
        // compares it with what the GPU holds then (`receiveStudioResult`).
        const local_pl = layer_manager.localSlicePlane(world_plane, item.offset);
        const next_key = WorkerGpuKey{
            .seq_gen = item.seq_gen,
            .local_step = item.local_step,
            .slice_enabled = req.slice.enabled,
            .local_plane = if (req.slice.enabled) local_pl else .{ 0, 0, 0, 0 },
            .scalar_idx = item.active_scalar_idx,
        };
        entries[i].key = next_key;
        if (item.already_on_gpu) {
            entries[i].already_on_gpu = true;
            continue;
        }
        if (item.failed or item.shared == null) {
            entries[i].failed = true;
            continue;
        }

        if (item.uploaded) {
            if (item.confirmed_gpu_key) |confirmed| {
                if (WorkerGpuKey.eql(confirmed, next_key)) {
                    entries[i].already_on_gpu = true;
                    continue;
                }
            }
        }

        const shared = item.shared.?;
        if (req.slice.enabled) {
            const cancel_ctx = CancelCtx{ .ctrl = ctx.ctrl, .epoch = req.epoch };
            var sliced = plane_slice.sliceMesh(
                gpa,
                &shared.mesh,
                .{ .a = local_pl[0], .b = local_pl[1], .c = local_pl[2], .d = local_pl[3] },
                .{
                    .cancel_ctx = &cancel_ctx,
                    .is_cancelled = CancelCtx.isCancelled,
                    .active_scalar = item.active_scalar_idx,
                },
            ) catch {
                aborted = true;
                break;
            };
            entries[i].payload_kind = .owned_sliced;
            entries[i].sliced_mesh = sliced.mesh;
            entries[i].has_mesh = true;
            entries[i].guide_bbox = shared.raw_bbox;
            sliced.mesh = .empty;
        } else {
            // Zero-copy transfer of the immutable `SharedMesh` handle and scalar projection!
            entries[i].payload_kind = .shared_full;
            entries[i].shared = shared;
            item.shared = null;
            entries[i].scalar_proj = item.scalar_proj;
            item.scalar_proj = .{};
            entries[i].has_mesh = true;
        }
    }

    const payload = StudioStepPayload{
        .entries = entries,
        .union_shifted_bbox = union_bbox,
        .slice_plane_world = world_plane,
        .slice_enabled = req.slice.enabled,
        .gpa = gpa,
    };
    studioWorkerCommit(ctx.ctrl, req, payload, aborted);
}

/// Optional 1-step ahead prefetch during playback (`015` FR-013,
/// `025` `playback_reload.qnt`).
/// Never touches `PlaybackController` pending/rendered state or `active_shared`.
fn studioWorkerMaybePrefetch(ctx: *const StudioWorkerCtx, base_req: StudioCtrl.ViewportRequest) void {
    if (!ctx.loader.perf.enable_prefetch) return;
    if (ctx.ctrl.workerShouldAbort(base_req.epoch)) return;

    const snap_pb = ctx.ctrl.playbackSnapshot();
    if (!snap_pb.is_playing or snap_pb.total_steps <= 1) return;
    const next_step: u32 = if (base_req.step + 1 < snap_pb.total_steps)
        base_req.step + 1
    else if (snap_pb.loop_enabled)
        0
    else
        return;

    const gpa = ctx.loader.gpa;
    const io = ctx.loader.io;
    const PrefetchItem = struct {
        layer_id: u32,
        seq_gen: u64,
        local_step: u32,
        input: dataset_sequence.StepInputHandle,
        prev_shared: ?*shared_mesh.SharedMesh,
        parsed: ?*shared_mesh.SharedMesh = null,

        fn deinit(self: *@This(), alloc: std.mem.Allocator) void {
            self.input.deinit(alloc);
            if (self.prev_shared) |ps| ps.release();
            if (self.parsed) |s| s.release();
        }
    };

    var items: std.ArrayList(PrefetchItem) = .empty;
    defer {
        for (items.items) |*it| it.deinit(gpa);
        items.deinit(gpa);
    }
    var parse_threads: u32 = 1;
    var budget: usize = 0;

    // Short lock 1: collect uncached next-step handles if within 2x budget guard.
    {
        ctx.loader.mutex.lockUncancelable(io);
        defer ctx.loader.mutex.unlock(io);
        parse_threads = ctx.loader.perf.effectiveParseThreads();
        budget = ctx.loader.perf.lru_budget_bytes;
        const lru = ctx.loader.lruCacheLocked();
        for (ctx.loader.layers.layers.items, 0..) |*layer, li| {
            if (!layer.visible) continue;
            const cur_local = ctx.loader.layers.resolveLocalStep(li, base_req.step);
            const next_local = ctx.loader.layers.resolveLocalStep(li, next_step) orelse continue;
            if (cur_local != null and next_local == cur_local.?) continue;
            const cache_key = step_lru_cache.StepCacheKey{
                .layer_id = layer.id,
                .seq_gen = layer.seq_gen,
                .local_step = next_local,
            };
            if (lru.map.contains(cache_key)) continue;
            const prev_shared = ctx.loader.layerSharedRetainedLocked(layer.id, layer.seq_gen);
            if (prev_shared) |ps| {
                if (ps.approx_bytes > budget / 2) {
                    ps.release();
                    continue;
                }
            }
            const inp = layer.seq.acquireStepInput(gpa, next_local) catch {
                if (prev_shared) |ps| ps.release();
                continue;
            };
            items.append(gpa, .{
                .layer_id = layer.id,
                .seq_gen = layer.seq_gen,
                .local_step = next_local,
                .input = inp,
                .prev_shared = prev_shared,
            }) catch {
                var tmp = PrefetchItem{
                    .layer_id = layer.id,
                    .seq_gen = layer.seq_gen,
                    .local_step = next_local,
                    .input = inp,
                    .prev_shared = prev_shared,
                };
                tmp.deinit(gpa);
                continue;
            };
        }
    }

    if (items.items.len == 0) return;

    // Unlocked parse.
    const parse_opts: dataset_sequence.ParseOptions = .{ .max_threads = parse_threads };
    for (items.items) |*it| {
        if (ctx.ctrl.workerShouldAbort(base_req.epoch)) return;
        var raw = it.input.loadMesh(io, gpa, parse_opts) catch continue;
        const shared = shared_mesh.SharedMesh.createFromMesh(gpa, &raw, it.prev_shared) catch {
            raw.deinit(gpa);
            continue;
        };
        raw.deinit(gpa);
        it.parsed = shared;
    }

    if (ctx.ctrl.workerShouldAbort(base_req.epoch)) return;

    // Short lock 2: insert into LRU cache ONLY if generation & epoch still match.
    {
        ctx.loader.mutex.lockUncancelable(io);
        defer ctx.loader.mutex.unlock(io);
        if (ctx.ctrl.workerShouldAbort(base_req.epoch)) return;
        const lru = ctx.loader.lruCacheLocked();
        for (items.items) |*it| {
            const shared = it.parsed orelse continue;
            const idx = ctx.loader.layers.findIndexById(it.layer_id) orelse continue;
            if (ctx.loader.layers.layers.items[idx].seq_gen != it.seq_gen) continue;
            if (shared.approx_bytes > lru.budget_bytes / 2) continue;
            const cache_key = step_lru_cache.StepCacheKey{
                .layer_id = it.layer_id,
                .seq_gen = it.seq_gen,
                .local_step = it.local_step,
            };
            lru.put(cache_key, shared) catch {};
            lru.parse_count += 1;
        }
    }
}

/// Hands the meshes of one worker pass to `ctrl`, or frees them when the pass
/// was `aborted`. A stale result is freed by `workerFinishCommit` itself
/// (`StudioStepPayload.deinitFn`), so it is not freed here again.
fn studioWorkerCommit(ctrl: *StudioCtrl, req: StudioCtrl.ViewportRequest, payload: StudioStepPayload, aborted: bool) void {
    if (aborted) {
        var p = payload;
        p.deinit();
        ctrl.workerAbortStale();
        return;
    }
    _ = ctrl.workerFinishCommit(req, payload);
}

/// Dataset label and toast storage of the Studio window, shared by the event
/// loop and the action helpers.
const StudioText = struct {
    label_buf: *[256]u8,
    label_len: *usize,
    toast_buf: *[160]u8,
    toast_len: *usize,
    toast_remaining_ns: *i96,

    fn toast(self: StudioText, comptime fmt: []const u8, args: anytype) void {
        self.toast_len.* = formatToast(self.toast_buf, fmt, args);
        self.toast_remaining_ns.* = 3 * std.time.ns_per_s;
    }

    /// Like `toast`, but shown for `seconds` (the Undo toast stays longer).
    fn toastFor(self: StudioText, seconds: u8, comptime fmt: []const u8, args: anytype) void {
        self.toast_len.* = formatToast(self.toast_buf, fmt, args);
        self.toast_remaining_ns.* = @as(i96, seconds) * std.time.ns_per_s;
    }

    fn clearToast(self: StudioText) void {
        self.toast_len.* = 0;
        self.toast_remaining_ns.* = 0;
    }

    /// Toast text currently on screen (empty when none).
    fn shown(self: StudioText) []const u8 {
        return self.toast_buf[0..self.toast_len.*];
    }

    fn setLabel(self: StudioText, name: []const u8) void {
        self.label_len.* = @min(name.len, self.label_buf.len);
        @memcpy(self.label_buf[0..self.label_len.*], name[0..self.label_len.*]);
    }
};

/// What GPU slot 0 holds from the worker's layer 0 results. A result with the
/// same key is not uploaded again (static layer 0 under a longer timeline).
const Slot0Key = struct {
    local_step: u32,
    slice: StudioCtrl.SliceConfig,
    scalar_idx: ?usize,

    fn eql(a: Slot0Key, b: Slot0Key) bool {
        const scalar_same = if (a.scalar_idx) |av|
            (if (b.scalar_idx) |bv| av == bv else false)
        else
            b.scalar_idx == null;
        return a.local_step == b.local_step and StudioCtrl.SliceConfig.eql(a.slice, b.slice) and scalar_same;
    }
};

/// Takes the window's raw content scale `raw` (FR-007). When it differs from
/// `cur.*` after `clampUiScale`, stores it, switches the glyph atlas to
/// `atlasDim` of it, and returns `true` (the screen must be redrawn). On an
/// atlas failure the atlas keeps its side; a full atlas is rebuilt within one
/// vertex build (`GlyphAtlas.generation`).
fn applyUiScaleChange(overlay: *studio_overlay.StudioOverlay, cur: *f32, raw: f32) bool {
    const new_scale = ui_scale.clampUiScale(raw);
    if (new_scale == cur.*) return false;
    cur.* = new_scale;
    const dim = ui_scale.atlasDim(new_scale);
    overlay.setAtlasDim(dim) catch |err| std.log.warn(
        "ui scale {d}: glyph atlas stays at its old side, resizing to {d} failed: {s}",
        .{ new_scale, dim, @errorName(err) },
    );
    return true;
}

/// `true` when a layer 0 result with key `next` must be uploaded into slot 0:
/// nothing known is on the GPU (`prev == null`), the key changed, or the slot
/// still lacks the wireframe edge buffer (`needs_edges`).
fn slot0UploadNeeded(prev: ?Slot0Key, next: Slot0Key, needs_edges: bool) bool {
    const p = prev orelse return true;
    return needs_edges or !Slot0Key.eql(p, next);
}

/// Shortest gap between two progress-card redraws during a GUI export: 1/30 s,
/// rounded up (FR-004, `data-model.md` 1.6).
pub const min_redraw_interval_ns: i128 = 33_333_334;

/// Whether the progress card may be drawn again at `now_ns` (FR-004). `null`
/// (nothing drawn yet) is due. A clock that went backwards is not due.
pub fn progressRedrawDue(last_redraw_ns: ?i128, now_ns: i128) bool {
    const last = last_redraw_ns orelse return true;
    if (now_ns < last) return false;
    return now_ns - last >= min_redraw_interval_ns;
}

/// Clock used while presenting export progress (`data-model.md` 1.6). Has no
/// default because the real clock needs an `io` (see `IoProgressClock`); a test
/// clock advances its own time in `sleep_ns` instead of waiting.
pub const ProgressClock = struct {
    ctx: *anyopaque,
    now_ns: *const fn (ctx: *anyopaque) i128,
    sleep_ns: *const fn (ctx: *anyopaque, ns: u64) void,
};

/// The real `ProgressClock`: the `.awake` clock of `io`, like the Studio event
/// loop. Must outlive every `ProgressClock` made from it.
pub const IoProgressClock = struct {
    io: std.Io,

    pub fn clock(self: *IoProgressClock) ProgressClock {
        return .{ .ctx = self, .now_ns = nowNs, .sleep_ns = sleepNs };
    }

    fn nowNs(ctx: *anyopaque) i128 {
        const self: *IoProgressClock = @ptrCast(@alignCast(ctx));
        return std.Io.Clock.Timestamp.now(self.io, .awake).raw.nanoseconds;
    }

    fn sleepNs(ctx: *anyopaque, ns: u64) void {
        const self: *IoProgressClock = @ptrCast(@alignCast(ctx));
        // A canceled sleep only shortens the wait before the next redraw.
        std.Io.sleep(self.io, .fromNanoseconds(ns), .awake) catch {};
    }
};

/// Window events taken during a GUI export, folded by `exportEventAction`.
pub const ExportEventDrain = struct {
    close_requested: bool = false,
    resized: bool = false,

    /// Folds one event; `false` when it is dropped (FR-002).
    pub fn add(self: *ExportEventDrain, ev: window.InputEvent) bool {
        switch (exportEventAction(ev)) {
            .discard => return false,
            .remember_close => self.close_requested = true,
            .resize => self.resized = true,
        }
        return true;
    }
};

/// Body of the GUI progress hook (`data-model.md` 1.8). Kept out of
/// `exportFromStudioModal` so it can be tested without a window: tests replace
/// `clock`, `draw`, and `drain`.
pub const ProgressPresenter = struct {
    clock: ProgressClock,
    /// Draws the card once (the GUI default uploads it and presents it).
    draw: *const fn (self: *ProgressPresenter, view: studio_overlay.ExportProgressView) void,
    /// Takes every pending window event (the GUI default reads the window).
    drain: *const fn (self: *ProgressPresenter) ExportEventDrain,
    /// What `draw` and `drain` work on (the GUI default: `GuiProgressTarget`).
    ctx: *anyopaque,
    last_redraw_ns: ?i128 = null,
    /// Last progress drawn on the card; `draw` sets it to `null` when the card
    /// did not reach the screen (minimized, out of date, or a failure).
    last_drawn: ?video_exporter.ExportProgress = null,
    close_requested: bool = false,
    /// Set by `draw` when the swapchain cannot be drawn to; events are still taken.
    drawing_disabled: bool = false,

    pub fn hook(self: *ProgressPresenter) video_exporter.ProgressHook {
        return .{ .ctx = self, .func = onProgress };
    }

    /// Every hook call: take the window events, then redraw when due (FR-004).
    fn onProgress(ctx: *anyopaque, progress: video_exporter.ExportProgress) void {
        const self: *ProgressPresenter = @ptrCast(@alignCast(ctx));
        if (self.drain(self).close_requested) self.close_requested = true;
        if (self.drawing_disabled) return;
        const now = self.clock.now_ns(self.clock.ctx);
        if (progressRedrawDue(self.last_redraw_ns, now)) self.drawAt(progress, now);
    }

    /// Records the redraw first, so `draw` can clear `last_drawn` when the
    /// card did not reach the screen (`contracts/export-progress.md` 2.5).
    fn drawAt(self: *ProgressPresenter, progress: video_exporter.ExportProgress, now_ns: i128) void {
        self.last_redraw_ns = now_ns;
        self.last_drawn = progress;
        self.draw(self, .{
            .frames_done = progress.frames_done,
            .frames_total = progress.frames_total,
            .stage = progress.stage,
            .spinner_tick = spinnerTick(now_ns),
        });
    }

    /// Before a successful export returns: makes sure 「total / total」 was
    /// drawn, waiting out the redraw interval on `clock` when needed.
    pub fn finish(self: *ProgressPresenter, frames_total: u32) void {
        if (self.drawing_disabled) return;
        if (self.last_drawn) |d| {
            if (d.frames_done == frames_total) return;
        }
        var now = self.clock.now_ns(self.clock.ctx);
        if (self.last_redraw_ns) |last| {
            if (!progressRedrawDue(last, now)) {
                const wait: i128 = @max(0, last + min_redraw_interval_ns - now);
                self.clock.sleep_ns(self.clock.ctx, @intCast(wait));
                now = self.clock.now_ns(self.clock.ctx);
            }
        }
        self.drawAt(.{ .frames_done = frames_total, .frames_total = frames_total, .stage = .finishing }, now);
    }

    /// Leaving the export: drains the window once more so clicks and keys
    /// queued during the export are dropped, and returns whether a close was
    /// requested at any time during the export.
    pub fn leave(self: *ProgressPresenter) bool {
        if (self.drain(self).close_requested) self.close_requested = true;
        return self.close_requested;
    }
};

/// Spinner position: one step every 100 ms of `now_ns`.
fn spinnerTick(now_ns: i128) u32 {
    return @truncate(@as(u128, @bitCast(@divFloor(now_ns, 100_000_000))));
}

/// Takes every pending event from `win` during a GUI export and folds them
/// with `exportEventAction`. Never touches `StudioLoader.mutex`; a dropped
/// file path is released by the next `pollEvent`.
fn drainWindowEventsDuringExport(win: *window.PlatformWindow) ExportEventDrain {
    var out: ExportEventDrain = .{};
    while (win.pollEvent()) |ev| _ = out.add(ev);
    return out;
}

/// What the GUI `ProgressPresenter` draws on and reads from: the card is
/// uploaded with `uploadUiOverlay` and presented once on the swapchain, with
/// no 3D (`RenderParams.skip_mesh`). The exported file is never resized.
const GuiProgressTarget = struct {
    vk: *VkContext,
    sw: *SwapchainState,
    surface: c.VkSurfaceKHR,
    win: *window.PlatformWindow,
    overlay: *studio_overlay.StudioOverlay,
    /// The screen taken when the export began (`studioExportScreenState`);
    /// `null` draws the card over the bare minimal state (`progressCardState`).
    screen: ?studio_overlay.UiSnapshotState = null,
    /// The event loop's memory value, read again while the export runs (FR-009).
    memory: ?*StudioMemoryMeter = null,
    /// The window changed size: rebuild the swapchain before drawing.
    needs_recreate: bool = false,

    fn presenter(self: *GuiProgressTarget, clock: ProgressClock) ProgressPresenter {
        return .{ .clock = clock, .draw = drawCard, .drain = drainEvents, .ctx = self };
    }

    fn drainEvents(p: *ProgressPresenter) ExportEventDrain {
        const self: *GuiProgressTarget = @ptrCast(@alignCast(p.ctx));
        const out = drainWindowEventsDuringExport(self.win);
        if (out.resized) self.needs_recreate = true;
        return out;
    }

    /// Rebuilds the swapchain after a resize event or `error.OutOfDate`, like
    /// the event loop. `false` when the window is minimized (size 0): nothing
    /// is drawn then.
    fn fitSwapchain(self: *GuiProgressTarget) !bool {
        const fb = self.win.framebufferSize();
        if (fb.w == 0 or fb.h == 0) return false;
        if (self.needs_recreate) {
            // Stays set when the rebuild fails, so the event loop rebuilds it.
            try self.sw.recreate(self.vk, self.surface, fb.w, fb.h);
            self.needs_recreate = false;
        }
        return true;
    }

    /// Draws the card once. A card that did not reach the screen is not
    /// counted as drawn (`last_drawn = null`). Any failure stops drawing for
    /// the rest of the export (`drawing_disabled`); events are still taken.
    fn drawCard(p: *ProgressPresenter, view: studio_overlay.ExportProgressView) void {
        const self: *GuiProgressTarget = @ptrCast(@alignCast(p.ctx));
        if (self.memory) |m| _ = m.tick(@intCast(p.clock.now_ns(p.clock.ctx)));
        const shown = self.drawCardOrFail(view) catch |err| blk: {
            std.log.warn("export: the progress card is no longer drawn: {s}", .{@errorName(err)});
            p.drawing_disabled = true;
            break :blk false;
        };
        if (!shown) p.last_drawn = null;
    }

    fn cardState(self: *const GuiProgressTarget, width: u32, height: u32, scale: f32) studio_overlay.UiSnapshotState {
        const mb = if (self.memory) |m| m.mb else null;
        return progressScreenState(self.vk, self.screen, mb, width, height, scale);
    }

    /// `true` when the card was presented.
    fn drawCardOrFail(self: *GuiProgressTarget, view: studio_overlay.ExportProgressView) !bool {
        if (!try self.fitSwapchain()) return false;
        // Read again on every redraw: the window may have moved to another screen.
        const scale = ui_scale.clampUiScale(self.win.contentScale());
        const state = self.cardState(self.sw.extent.width, self.sw.extent.height, scale);
        const verts = try self.overlay.buildExportProgressVertices(state, view);
        try self.vk.uploadUiOverlay(self.overlay.atlasPtr(), verts);
        self.sw.drawFrame(self.vk, studioProgressRenderParams(self.overlay, scale)) catch |err| switch (err) {
            // Rebuilt before the next redraw.
            error.OutOfDate => {
                self.needs_recreate = true;
                return false;
            },
            else => return err,
        };
        return true;
    }
};

/// State of one progress screen: the copy taken when the export began with
/// the swapchain's current size and scale, the current memory and
/// `activity = .exporting` (FR-009), or `progressCardState` without a copy.
fn progressScreenState(
    vk: *const VkContext,
    screen: ?studio_overlay.UiSnapshotState,
    memory_mb: ?u32,
    width: u32,
    height: u32,
    scale: f32,
) studio_overlay.UiSnapshotState {
    var state = screen orelse return progressCardState(vk, width, height, scale);
    state.width = width;
    state.height = height;
    state.ui_scale = scale;
    state.activity = .exporting;
    state.memory_mb = memory_mb;
    return state;
}

/// Overlay state the progress card is built from: a `width` x `height`
/// swapchain (physical pixels), never the export size (`FR-005`, `EXP-017`).
fn progressCardState(vk: *const VkContext, width: u32, height: u32, scale: f32) studio_overlay.UiSnapshotState {
    return .{
        .width = width,
        .height = height,
        .has_dataset = true,
        .dataset_label = "",
        .vertex_count = 0,
        .cell_count = 0,
        .scalar_min = 0.0,
        .scalar_max = 1.0,
        .step_index = 0,
        .total_steps = 1,
        .step_time = 0.0,
        .is_playing = false,
        .loop_enabled = false,
        .fps = 0.0,
        .slice_enabled = false,
        .slice_axis = .z,
        .slice_pos = 0.0,
        .cam_basis = (camera.OrbitCamera{}).basisVectors(),
        .display = vk.display,
        .wide_lines_supported = vk.supportsWideLines(),
        .ui_scale = scale,
    };
}

/// What a GUI export does with one window event (`contracts/export-progress.md` 3).
pub const ExportEventAction = enum {
    /// Clicks, keys, wheel, pointer moves, and drops are not export operations (FR-002).
    discard,
    /// Handled after the export returns (`closeDeferredInv`).
    remember_close,
    /// Rebuild the swapchain and draw the card at the new size; the exported
    /// file keeps its size.
    resize,
};

/// Classifies one event taken from the window during a GUI export. Pure, so it
/// is testable without a window. Never touches `StudioLoader.mutex`.
pub fn exportEventAction(ev: window.InputEvent) ExportEventAction {
    return switch (ev) {
        .close_requested => .remember_close,
        .resize => .resize,
        .pointer_move, .pointer_down, .pointer_up, .wheel, .file_drop, .file_drop_batch, .key_down, .key_up => .discard,
    };
}

/// What the event loop does with a stored export request after a frame
/// (`layer_sync.qnt` `exportProgressFlushInv`).
const PendingExportStep = enum {
    /// Keep the request; draw (another) frame first.
    wait,
    /// The 「書き出し中...」 card was built and presented: run the blocking export.
    run,
    /// The overlay left `exporting_progress` without an export: drop the request.
    drop,
};

/// Decides `PendingExportStep`. `presented` is `true` only right after
/// `drawFrame` returned without error for a vertex buffer built in this phase
/// (`painted`, `StudioOverlay.isExportProgressPainted`).
fn pendingExportStep(phase: studio_overlay.ExportModalPhase, painted: bool, presented: bool) PendingExportStep {
    if (phase != .exporting_progress) return .drop;
    return if (painted and presented) .run else .wait;
}

/// What a bare `Escape` (no text field focused) closes in the Studio window.
const StudioEscapeTarget = enum {
    export_result,
    fps_popup,
    file_picker,
    export_modal,
    /// Nothing open (or the undismissable progress card): Escape is ignored and
    /// never exits the app (`FR-009`).
    nothing,
};

/// Top-most dismissable modal / popup for `Escape`, in the order the user sees them.
fn studioEscapeTarget(
    phase: studio_overlay.ExportModalPhase,
    fps_popup_open: bool,
    file_picker_open: bool,
    export_modal_open: bool,
) StudioEscapeTarget {
    if (phase == .completed or phase == .failed or phase == .confirm_fallback) return .export_result;
    // The progress card cannot be dismissed.
    if (phase == .exporting_progress) return .nothing;
    if (fps_popup_open) return .fps_popup;
    if (file_picker_open) return .file_picker;
    if (export_modal_open) return .export_modal;
    return .nothing;
}

/// What a key press does in the Studio window (`studioKeyAction`).
const StudioKeyAction = union(enum) {
    none,
    /// Into the export modal's file-name field (`StudioOverlay.handleTextKey`).
    text_key: studio_overlay.TextKey,
    /// Closes the top-most modal / popup (`studioEscapeTarget`).
    escape,
    toggle_play,
    /// `OrbitCamera.orbitDrag(dx, dy)`.
    orbit: [2]f32,
    /// Ctrl+Z: same as clicking the layer-removal toast (`FR-015`).
    undo_layer_change,
    /// Moves the slice by this much of the range and turns it on.
    slice_step: f32,
    /// A menu command by its shortcut (`menu_model.commandForKey`, `FR-020`).
    command: menu_model.Command,
};

/// Inputs of `studioKeyAction`.
const StudioKeyInput = struct {
    key: window.KeyEvent,
    mods: window.Modifiers = .{},
    os: std.Target.Os.Tag = builtin.os.tag,
    /// A modal or popup is open.
    modal_open: bool = false,
    /// The export modal's file-name field takes keys (`isTextInputActive`).
    text_input: bool = false,
    /// The export progress card is up.
    exporting: bool = false,
};

/// Action for one key press (011 `T064`・`T074`). While typing, keys go to
/// the file-name field. Otherwise the menu shortcuts (`commandForKey`,
/// `FR-020`) come first, only with nothing modal and no export; then the
/// existing keys (`FR-013`), which act with a modal open too. `q` alone does
/// not quit (`FR-029`).
fn studioKeyAction(in: StudioKeyInput) StudioKeyAction {
    const k = in.key;
    if (in.text_input) {
        // The export modal's file-name field takes keys before the shortcuts.
        return switch (k.key) {
            .character => if (k.codepoint != 0) .{ .text_key = .{ .char = k.codepoint } } else .none,
            .space => .{ .text_key = .{ .char = ' ' } },
            .backspace => .{ .text_key = .backspace },
            .enter => .{ .text_key = .enter },
            .escape => .{ .text_key = .escape },
            else => .none,
        };
    }
    if (!in.modal_open and !in.exporting) {
        if (menu_model.commandForKey(k.key, k.codepoint, in.mods, menu_model.osOf(in.os))) |cmd| {
            // Ctrl+Z (and Command+Z) stays the existing undo below.
            if (cmd != .undo_layer_removal) return .{ .command = cmd };
        }
    }
    // macOS: Command+Z undoes like Ctrl+Z (`FR-013`).
    const undo_mod = in.mods.ctrl or (in.os == .macos and in.mods.super);
    return switch (k.key) {
        .escape => .escape,
        .space => .toggle_play,
        .left => .{ .orbit = .{ -15.0, 0.0 } },
        .right => .{ .orbit = .{ 15.0, 0.0 } },
        .up => .{ .orbit = .{ 0.0, -15.0 } },
        .down => .{ .orbit = .{ 0.0, 15.0 } },
        .character => switch (k.codepoint) {
            'z', 'Z' => if (undo_mod) .undo_layer_change else .none,
            '[' => .{ .slice_step = -0.05 },
            ']' => .{ .slice_step = 0.05 },
            else => .none,
        },
        else => .none,
    };
}

/// Left and right panel state after Ctrl+B (`FR-020`, 表 2): both close
/// when either is open, both open when both are closed.
fn studioSidePanelsToggled(view: studio_overlay.ShellView) [2]bool {
    const any_open = view.left_open or view.right_open;
    return .{ !any_open, !any_open };
}

/// A modal is open (spec: the in-app picker, the export settings, and the
/// exporting / completed / failed cards; `013` the preferences). Menus,
/// popups and cards are not.
fn studioModalOpen(overlay: *const studio_overlay.StudioOverlay) bool {
    // `isExportModalOpen` is false on the exporting / completed / failed
    // cards, so the phase covers those.
    return overlay.isFilePickerOpen() or overlay.isExportModalOpen() or overlay.exportModalPhase() != .closed or
        overlay.isPreferencesOpen();
}

/// Result of `studioMemoryPoll`.
const StudioMemoryPoll = struct {
    /// Ask the OS for the resident memory now (once a second).
    query: bool = false,
    /// The status bar's value changed: draw again.
    redraw: bool = false,
};

/// Whether to read the process memory and redraw the status bar (011
/// `T086`・`T089`): `last_query_ns` is when it was last read (`null` = never),
/// `prev_mb` the shown value and `cur_mb` the value just read (`prev_mb`
/// when not read).
fn studioMemoryPoll(last_query_ns: ?i96, now_ns: i96, prev_mb: ?u64, cur_mb: ?u64) StudioMemoryPoll {
    const query = if (last_query_ns) |last| now_ns - last >= std.time.ns_per_s else true;
    return .{ .query = query, .redraw = prev_mb != cur_mb };
}

/// The status bar's memory value, read through `studioMemoryPoll` by the
/// event loop and by the export progress screen (FR-009: at least every 2 s).
const StudioMemoryMeter = struct {
    last_query_ns: ?i96 = null,
    mb: ?u32 = null,

    /// Reads the memory when it is due; `true` when the shown value changed.
    fn tick(self: *StudioMemoryMeter, now_ns: i96) bool {
        const prev: ?u64 = if (self.mb) |v| v else null;
        if (!studioMemoryPoll(self.last_query_ns, now_ns, prev, prev).query) return false;
        self.last_query_ns = now_ns;
        self.mb = process_memory.residentMegabytes(process_memory.residentBytes());
        const cur: ?u64 = if (self.mb) |v| v else null;
        return studioMemoryPoll(self.last_query_ns, now_ns, prev, cur).redraw;
    }
};

/// Status bar activity (011 `T086`・`T089`, `data-model.md` 7, `research.md`
/// 7): 「書き出し中」 while the export runs, 「読み込み中」 while the worker is
/// busy with a layer or a layer is being added, else 「準備完了」. With no
/// layer the worker is busy only while it drops its request, which loads
/// nothing (T094 finding 1).
fn studioActivity(exporting: bool, worker_busy: bool, layer_count: usize, adding_layer: bool) studio_overlay.UiSnapshotState.Activity {
    if (exporting) return .exporting;
    if ((worker_busy and layer_count > 0) or adding_layer) return .loading;
    return .ready;
}

/// Toast when the OS did not accept full screen (spec Edge Cases).
const fullscreen_refused_toast = "全画面にできませんでした";

/// F11 / 「表示」>「全画面表示」 (011 `T086`・`T089`, `FR-016`): asks `win`
/// (`PlatformWindow` or a test double with `setFullscreen(on) bool`) for the
/// other state, writes `ShellView.fullscreen` only when it accepted, and
/// otherwise shows `fullscreen_refused_toast`. Not remembered: the next
/// start is a window again.
fn studioToggleFullscreen(win: anytype, overlay: *studio_overlay.StudioOverlay, text: StudioText) void {
    const on = !overlay.shellView().fullscreen;
    if (win.setFullscreen(on)) {
        overlay.setFullscreen(on);
    } else {
        text.toast("{s}", .{fullscreen_refused_toast});
    }
}

/// Copy of `state` the exporting screen is drawn from (011 `T086`・`T089`,
/// `FR-009`, `research.md` 7): `activity = .exporting`, and the names and
/// lists copied into `arena` (one per export), so a time-series export that
/// reads other steps does not change the bands and panels under the scrim.
/// Each draw puts the current size, scale and memory on it
/// (`GuiProgressTarget.cardState`).
fn studioExportScreenState(arena: std.mem.Allocator, state: studio_overlay.UiSnapshotState) !studio_overlay.UiSnapshotState {
    var out = state;
    out.activity = .exporting;
    out.dataset_label = try arena.dupe(u8, state.dataset_label);
    out.toast_text = if (state.toast_text) |t| try arena.dupe(u8, t) else null;
    out.gpu_name = try arena.dupe(u8, state.gpu_name);
    const scalars = try arena.dupe(studio_overlay.ScalarChoice, state.scalar_choices);
    for (scalars) |*sc| sc.name = try arena.dupe(u8, sc.name);
    out.scalar_choices = scalars;
    const axes = try arena.dupe(studio_overlay.TimeAxisChoice, state.time_axis_choices);
    for (axes) |*ax| ax.name = try arena.dupe(u8, ax.name);
    out.time_axis_choices = axes;
    const rows = try arena.dupe(studio_overlay.LayerRowView, state.layers);
    for (rows) |*row| row.name = try arena.dupe(u8, row.name);
    out.layers = rows;
    return out;
}

/// Frame parameters of the export progress screen (011 `T086`・`T089`,
/// `FR-009`): no 3D, drawn in the overlay's segments of the last build (the
/// panels are clipped as in the event loop).
fn studioProgressRenderParams(overlay: *const studio_overlay.StudioOverlay, scale: f32) RenderParams {
    return .{ .skip_mesh = true, .ui_scale = scale, .ui_segments = overlay.drawSegments() };
}

/// Aspect (`w / h`) the camera fit uses for the area `rect` (`data-model.md`
/// 10): the smallest pane's in a side-by-side comparison of two or more
/// visible layers, otherwise `rect`'s. A GUI export passes its size as `rect`.
/// Only the tests call it; the Studio uses `studioFitAspectSplit` (`013` FR-030).
fn studioFitAspect(rect: shell_layout.PixelRect, side_by_side: bool, visible_count: usize) f32 {
    return studioFitAspectSplit(rect, side_by_side, visible_count, .{});
}

/// `studioFitAspect` with the column widths `split` (`013` FR-030).
fn studioFitAspectSplit(rect: shell_layout.PixelRect, side_by_side: bool, visible_count: usize, split: layer_manager.PaneSplit) f32 {
    const w: f32 = @floatFromInt(@max(rect.w, 1));
    const h: f32 = @floatFromInt(@max(rect.h, 1));
    if (!side_by_side or visible_count < 2) return w / h;
    const grid = layer_manager.computeComparisonPanesSplit(w, h, visible_count, split);
    var smallest: f32 = std.math.inf(f32);
    for (grid.slice()) |pane| smallest = @min(smallest, @max(pane.rect.w, 1.0) / @max(pane.rect.h, 1.0));
    return smallest;
}

/// Physical rect of the 3D scene area of the screen `state` (`sceneRectPx`,
/// `FR-001`): the viewport, scissor, aspect, panes, pan height, and the
/// 「3D 表示の大きさ」 export size all use it. Each open panel narrows it
/// (`013` FR-024).
/// The overlay's `shellLayout` is the one place the regions are computed
/// (plan Design 1).
fn studioSceneRect(overlay: *const studio_overlay.StudioOverlay, state: studio_overlay.UiSnapshotState) shell_layout.PixelRect {
    return shell_layout.sceneRectPx(overlay.shellLayout(state), state.ui_scale);
}

/// Viewport height (physical px) a pan drag scales by (`OrbitCamera.panDrag`):
/// the scene rect's (`research.md` 2), the window's without one.
fn studioPanViewportH(window_h: u32, scene_rect: ?shell_layout.PixelRect) f32 {
    const h = if (scene_rect) |r| r.h else window_h;
    return @floatFromInt(@max(h, 1));
}

/// Factor on the screen camera's distance for a GUI export of `export_w` x
/// `export_h` (011 `T087`・`T090`, plan Design 1.1):
/// `fitScale(export aspect) / fitScale(fit_aspect)` at the camera's
/// `fov_y_rad`; 1.0 for a camera never fitted (`fit_aspect == null`), and
/// when both aspects are 0.9626 or wider.
/// Only the tests call it; the Studio uses `studioExportFitFactorSplit`
/// (`013` FR-030).
fn studioExportFitFactor(export_w: u32, export_h: u32, side_by_side: bool, visible_count: usize, fit_aspect: ?f32, fov: f32) f32 {
    return studioExportFitFactorSplit(export_w, export_h, side_by_side, visible_count, .{}, fit_aspect, fov);
}

/// `studioExportFitFactor` with the column widths `split` of the screen,
/// which the GUI export keeps (`013` FR-031).
fn studioExportFitFactorSplit(export_w: u32, export_h: u32, side_by_side: bool, visible_count: usize, split: layer_manager.PaneSplit, fit_aspect: ?f32, fov: f32) f32 {
    const fitted = fit_aspect orelse return 1.0;
    const export_aspect = studioFitAspectSplit(.{ .x = 0, .y = 0, .w = export_w, .h = export_h }, side_by_side, visible_count, split);
    return camera.fitScale(export_aspect, fov) / camera.fitScale(fitted, fov);
}

/// Aspect the screen's camera fits use now (FR-032): the last drawn scene
/// area (`host.scene_rect`), the smallest pane side by side. 1.0 (the 010
/// distance) before the first frame.
fn studioHostFitAspect(host: *const StudioHost, lm: *const layer_manager.LayerManager) f32 {
    const rect = host.scene_rect orelse return 1.0;
    return studioFitAspectSplit(rect, lm.comparison.layout == .side_by_side, lm.visibleLayerCount(), lm.comparison.pane_split);
}

/// Camera fitted when data was opened (011 `T087`・`T090`, FR-032): layer 0's
/// box `src`, with two or more layers together with the visible slots
/// (`unionVisibleBBox`), at the isometric view and the aspect of
/// `studioHostFitAspect`, which becomes `host.fit_aspect`.
fn studioFitOpened(vk: *const VkContext, lm: *const layer_manager.LayerManager, src: soa.BoundingBox, host: *StudioHost) camera.OrbitCamera {
    const aspect = studioHostFitAspect(host, lm);
    var fit_box = src;
    if (lm.layerCount() >= 2) {
        if (vk.unionVisibleBBox()) |u| {
            fit_box.include(u.min[0], u.min[1], u.min[2]);
            fit_box.include(u.max[0], u.max[1], u.max[2]);
        }
    }
    const fitted = camera.OrbitCamera.fitToBoundsAspect(fit_box, .isometric, aspect);
    studioRememberFit(host, &fitted, aspect);
    return fitted;
}

/// The zoom the user last set (`013` FR-033): the distance and the aspect it
/// was set at, by the wheel, a fit (［全体表示］, 「視点を初期に戻す」, the view
/// buttons, opening data, ［X方向に自動配置］ and ［位置をリセット］).
const StudioViewRef = struct {
    distance: f32,
    aspect: f32,
};

/// A fit at `aspect` (`fitToBoundsAspect` and the like): `cam`'s distance
/// becomes the reference of `studioFollowAspect`, and `aspect` the
/// `fit_aspect` of the GUI export.
fn studioRememberFit(host: *StudioHost, cam: *const camera.OrbitCamera, aspect: f32) void {
    host.fit_aspect = aspect;
    host.view_ref = .{ .distance = cam.distance, .aspect = aspect };
}

/// The wheel (`013` FR-033): zooms, and the new distance is the reference at
/// the aspect the distance was last set for (`fit_aspect`). Before any fit
/// nothing is remembered.
fn studioWheelZoom(host: *StudioHost, cam: *camera.OrbitCamera, steps: f32) void {
    cam.zoomWheel(steps);
    if (host.fit_aspect) |aspect| host.view_ref = .{ .distance = cam.distance, .aspect = aspect };
}

/// `013` FR-033: called each frame after `host.scene_rect` is set and before
/// the frame is drawn. The distance is the reference distance x k(now) /
/// k(reference) (`camera.fitScale` of `studioHostFitAspect`), clamped; it is
/// computed from the reference every time, so a clamp does not stay and
/// nothing multiplies up. Target and angles stay. `fit_aspect` becomes the
/// aspect of now, so that the GUI export does not multiply the factor twice.
/// Nothing without data or before the first fit.
fn studioFollowAspect(host: *StudioHost, lm: *const layer_manager.LayerManager, cam: *camera.OrbitCamera, has_dataset: bool) void {
    if (!has_dataset) return;
    const ref = host.view_ref orelse return;
    const now = studioHostFitAspect(host, lm);
    cam.distance = ref.distance * (camera.fitScale(now, cam.fov_y_rad) / camera.fitScale(ref.aspect, cam.fov_y_rad));
    cam.clampState();
    host.fit_aspect = now;
}

/// The candidate the 「時間変数」 list shows for the axis every layer has by
/// name (`StudioLoader.shownTimeAxisName`); the step order while no visible
/// layer has it (`013` FR-032). `null` when no name is in effect. Caller
/// holds `loader.mutex`.
fn studioShownTimeAxisIdLocked(loader: *const StudioLoader) ?u32 {
    const name = loader.shownTimeAxisName() orelse return null;
    return loader.timeAxisCandidateIndexLocked(name) orelse
        loader.timeAxisCandidateIndexLocked(dataset_sequence.sequence_index_name);
}

/// UI-thread state the Studio action helpers share with the event loop
/// (native dialogs, export progress flush, multi-layer sync).
const StudioHost = struct {
    /// Layer added by ［+ ファイル追加］ / ［+ フォルダ追加］ whose first worker
    /// result has not come back yet (「読み込み中」, `research.md` 7). Cleared
    /// by that result (uploaded, already on the GPU, or failed) or when the
    /// layer is gone.
    loading_layer: ?u32 = null,
    /// Physical 3D scene area of the last drawn frame (`sceneRectPx`); the
    /// camera fits take their aspect from it (011 `T087`・`T090`, FR-032).
    /// `null` before the first frame.
    scene_rect: ?shell_layout.PixelRect = null,
    /// Aspect the screen camera was last fitted to (`data-model.md` 10);
    /// `null` = never fitted: a GUI export keeps the distance (factor 1).
    fit_aspect: ?f32 = null,
    /// `studioFollowAspect`'s reference (`013` FR-033); `null` before the first fit.
    view_ref: ?StudioViewRef = null,
    /// Export request waiting until one frame showing 「書き出し中...」 has been
    /// presented. Its slices stay valid while the overlay is in `exporting_progress`.
    pending_export: ?studio_overlay.ExportRequest = null,
    /// Video request kept while the `confirm_fallback` modal asks about a PNG
    /// sequence (`012` FR-002, FR-004); ［連番PNG で書き出す］ exports it as one.
    /// Borrows like `pending_export` (the overlay keeps the folder and the name
    /// in `confirm_fallback`). Left stale after ［やめる］; replaced by the next prompt.
    pending_fallback: ?studio_overlay.ExportRequest = null,
    /// Where GUI video exports look for ffmpeg (`StudioOptions.ffmpeg_candidates`).
    ffmpeg_candidates: []const ffmpeg_locator.Candidate = &ffmpeg_locator.default_candidates,
    /// `StudioWindowOptions.ffmpeg_path_missing`.
    ffmpeg_path_missing: bool = false,
    /// The in-app picker is the fallback of ［+ ファイル追加］ / ［+ フォルダ追加］:
    /// its next `load_path` adds a layer instead of replacing the layers.
    /// Cleared when the picker closes.
    pending_layer_add: bool = false,
    /// The scalar choices must be listed again for the active layer.
    catalog_dirty: bool = false,
    /// What slot 0 holds; `null` = upload the next layer 0 result.
    slot0_key: ?Slot0Key = null,
    /// Slice plane the extra layers were last cut with (`null` = not sliced).
    extra_plane: ?[4]f32 = null,
    /// A blocking call (native dialog, export) ran; the frame clock is reset so
    /// playback and toasts do not jump.
    blocked: bool = false,
    /// A native dialog ran and may have swallowed the pointer release: the
    /// pointer router drops its drag once.
    reset_drag: bool = false,
    /// One-step Undo of the last layer-panel removal (`FR-015`): a one-layer
    /// manager owning the detached `Layer` (sequence, cache, and appearance kept).
    undo_stash: layer_manager.LayerManager = .{},
    /// List position the stashed layer had.
    undo_index: usize = 0,
    /// The stashed layer was the active (focused) one.
    undo_was_active: bool = false,
    /// Text of the removal toast; Undo is offered only while it is on screen.
    undo_toast_buf: [160]u8 = undefined,
    undo_toast_len: usize = 0,
    /// 「終了」 / Ctrl+Q ran: the loop ends as on the window's close button.
    quit_requested: bool = false,

    fn hasUndo(self: *const StudioHost) bool {
        return self.undo_stash.layerCount() > 0;
    }

    /// The removal toast of the stashed layer is the toast on screen.
    fn undoToastShown(self: *const StudioHost, toast: []const u8) bool {
        return self.hasUndo() and toast.len > 0 and
            std.mem.eql(u8, toast, self.undo_toast_buf[0..self.undo_toast_len]);
    }

    /// Releases the stashed layer (`gpa` = the loader's allocator).
    fn dropUndo(self: *StudioHost, gpa: std.mem.Allocator) void {
        self.undo_stash.deinit(gpa);
        self.undo_toast_len = 0;
    }
};

/// Rows of the layer panel (`UiSnapshotState.layers`). Names are copied so the
/// slices stay valid for a whole event batch even when a layer is removed.
const StudioLayerRows = struct {
    const max_rows = StudioCatalog.max_items;

    names: [max_rows][StudioCatalog.name_cap]u8 = undefined,
    rows: [max_rows]studio_overlay.LayerRowView = undefined,
    len: usize = 0,
    /// Real layer count (may exceed `max_rows`).
    count: usize = 0,

    fn refresh(self: *StudioLayerRows, lm: *const layer_manager.LayerManager) void {
        self.count = lm.layerCount();
        self.len = 0;
        for (lm.layers.items, 0..) |*layer, i| {
            if (self.len >= max_rows) break;
            self.rows[self.len] = .{
                .id = layer.id,
                .name = StudioCatalog.copyName(&self.names[self.len], layer.name),
                .visible = layer.visible,
                .representation = layer.representation,
                .step_count = layer.seq.stepCount(),
                .active = i == lm.active_layer_index,
                .opacity = layer.appearance.opacity,
                .color_mode = layer.appearance.color_mode,
                .tint_rgb = layer.appearance.tint_rgb,
                .offset = layer.appearance.offset,
                .stats = layer.stats,
            };
            self.len += 1;
        }
    }

    fn view(self: *const StudioLayerRows) []const studio_overlay.LayerRowView {
        return self.rows[0..self.len];
    }
};

/// Toast for `dialog.Result.too_many` (Win32 `FNERR_BUFFERTOOSMALL`, `FR-009`).
const too_many_files_toast = "選択したファイルが多すぎます。フォルダごと開いてください";

/// `dialog.show`, with out-of-memory treated as "no native dialog" (the in-app
/// picker is used). Blocks until the user closes the dialog.
fn showNativeDialog(io: std.Io, gpa: std.mem.Allocator, req: dialog.Request) dialog.Result {
    return dialog.show(io, gpa, req) catch .unavailable;
}

/// What the toolbar ［フォルダを開く］ does with the native folder dialog result.
const OpenFolderOutcome = union(enum) {
    /// Load this folder as one sequential dataset (`loadPrimaryPaths`).
    load: []const u8,
    /// Cancelled: close the fallback picker, change nothing else.
    close_picker,
    /// No native dialog: keep the in-app picker open.
    keep_picker,
};

fn openFolderOutcome(res: dialog.Result) OpenFolderOutcome {
    return switch (res) {
        .selected => |paths| if (paths.len > 0) .{ .load = paths[0] } else .close_picker,
        // `.too_many` only comes from the multi-file open dialog.
        .cancelled, .too_many => .close_picker,
        .unavailable => .keep_picker,
    };
}

/// Removes GPU slots from the end until at most `count` remain.
fn trimStudioSlots(vk: *VkContext, count: usize) void {
    while (vk.slotCount() > count) {
        vk.removeSlot(vk.slotCount() - 1) catch return;
    }
}

/// Loads `paths` as the new primary dataset, replacing every layer (open,
/// D&D, picker, startup). Two or more paths form ONE sequential layer
/// (`DatasetSequence.openPaths`). Returns `false` after showing the error toast.
fn loadPrimaryPaths(
    vk: *VkContext,
    loader: *StudioLoader,
    ctrl: *StudioCtrl,
    host: *StudioHost,
    text: StudioText,
    has_dataset: *bool,
    has_fitted_cam: *bool,
    paths: []const []const u8,
    fail_label: []const u8,
) bool {
    if (paths.len == 0) return false;
    const cur_sc = ctrl.debugState().latest_req.slice;
    loader.loadDatasetPaths(paths, ctrl, cur_sc) catch |err| {
        text.toast("{s}: {s}", .{ fail_label, @errorName(err) });
        return false;
    };
    // The stashed layer belongs to the replaced set (its id may be reused).
    host.dropUndo(loader.gpa);
    // One layer now: slot 0 only, back to the defaults of a fresh slot.
    trimStudioSlots(vk, 1);
    if (vk.slotCount() > 0) {
        vk.setSlotVisible(0, true) catch {};
        _ = vk.setSlotRepresentation(0, .auto) catch false;
    }
    host.slot0_key = null;
    host.extra_plane = null;
    host.catalog_dirty = true;
    has_dataset.* = true;
    has_fitted_cam.* = false;
    const base = std.fs.path.basename(paths[0]);
    text.setLabel(base);
    if (paths.len >= 2) {
        text.toast("読込: {s} ほか {d} 件（連番）", .{ base, paths.len - 1 });
    } else {
        text.toast("読込: {s}", .{base});
    }
    return true;
}

/// Adds `paths` as one extra layer (［+ ファイル追加］ / ［+ フォルダ追加］,
/// `--layer`). Without any layer loaded, `paths` become the primary dataset.
fn addLayerPaths(
    vk: *VkContext,
    loader: *StudioLoader,
    ctrl: *StudioCtrl,
    host: *StudioHost,
    text: StudioText,
    has_dataset: *bool,
    has_fitted_cam: *bool,
    paths: []const []const u8,
) void {
    if (paths.len == 0) return;
    if (!loader.hasDataset()) {
        _ = loadPrimaryPaths(vk, loader, ctrl, host, text, has_dataset, has_fitted_cam, paths, "読み込みに失敗しました");
        return;
    }
    const index = loader.addLayerFromPaths(paths, ctrl) catch |err| {
        text.toast("レイヤーの追加に失敗しました: {s}", .{@errorName(err)});
        return;
    };
    // Slot index == layer index; `syncExtraLayers` uploads the new slot.
    const layer_info: struct { count: usize, id: u32, name_buf: [256]u8, name_len: usize } = blk: {
        loader.mutex.lockUncancelable(loader.io);
        defer loader.mutex.unlock(loader.io);
        const l = &loader.layers.layers.items[index];
        var nb: [256]u8 = undefined;
        const nlen = @min(l.name.len, nb.len);
        @memcpy(nb[0..nlen], l.name[0..nlen]);
        break :blk .{ .count = loader.layers.layerCount(), .id = l.id, .name_buf = nb, .name_len = nlen };
    };
    vk.ensureSlotCount(layer_info.count) catch |err| {
        text.toast("GPU への転送に失敗しました: {s}", .{@errorName(err)});
        return;
    };
    vk.setSlotVisible(index, true) catch {};
    _ = vk.setSlotRepresentation(index, .auto) catch false;
    host.loading_layer = layer_info.id;
    text.toast("レイヤー追加: {s}", .{layer_info.name_buf[0..layer_info.name_len]});
}

/// Seconds the layer-removal (Undo) toast stays on screen (`FR-015`).
const undo_toast_seconds: u8 = 6;

/// Moves the layer at `index` of `lm` into the empty `stash` without releasing
/// it, with the same active-index / timeline fix-up as `LayerManager.removeAt`.
fn detachLayerInto(
    lm: *layer_manager.LayerManager,
    gpa: std.mem.Allocator,
    index: usize,
    stash: *layer_manager.LayerManager,
) !void {
    if (index >= lm.layers.items.len) return error.IndexOutOfBounds;
    try stash.layers.ensureUnusedCapacity(gpa, 1);
    const visible_before = lm.visibleLayerCount();
    stash.layers.appendAssumeCapacity(lm.layers.orderedRemove(index));
    const len = lm.layers.items.len;
    if (len == 0) {
        lm.active_layer_index = 0;
    } else if (index < lm.active_layer_index) {
        lm.active_layer_index -= 1;
    } else if (lm.active_layer_index >= len) {
        lm.active_layer_index = len - 1;
    }
    lm.rebuildTimeTimeline(gpa) catch {};
    lm.setGlobalStep(lm.global_step);
    lm.resetPaneSplitIfCountChanged(visible_before);
}

/// Inverse of `detachLayerInto`: moves the layer held by `stash` back into
/// `lm` at `index` (clamped to the end), focused when `make_active` (or when
/// it is the only layer). Returns its position.
fn reinsertStashedLayer(
    lm: *layer_manager.LayerManager,
    gpa: std.mem.Allocator,
    stash: *layer_manager.LayerManager,
    index: usize,
    make_active: bool,
) !usize {
    if (stash.layers.items.len == 0) return error.NothingToUndo;
    try lm.layers.ensureUnusedCapacity(gpa, 1);
    const layer = stash.layers.pop().?;
    const was_empty = lm.layers.items.len == 0;
    const pos = @min(index, lm.layers.items.len);
    const visible_before = lm.visibleLayerCount();
    lm.layers.insertAssumeCapacity(pos, layer);
    if (make_active or was_empty) {
        lm.active_layer_index = pos;
    } else if (pos <= lm.active_layer_index) {
        lm.active_layer_index += 1;
    }
    lm.rebuildTimeTimeline(gpa) catch {};
    lm.setGlobalStep(lm.global_step);
    lm.resetPaneSplitIfCountChanged(visible_before);
    return pos;
}

/// Removes the layer at `index` and its GPU slot (same index). The layer is
/// kept for a one-step Undo while its removal toast is on screen (`FR-015`).
fn removeStudioLayer(
    vk: *VkContext,
    loader: *StudioLoader,
    ctrl: *StudioCtrl,
    host: *StudioHost,
    text: StudioText,
    has_dataset: *bool,
    index: usize,
) void {
    const cur_sc = ctrl.debugState().latest_req.slice;
    // One step only: an older stashed layer is released first.
    host.dropUndo(loader.gpa);
    const was_active = blk: {
        loader.mutex.lockUncancelable(loader.io);
        defer loader.mutex.unlock(loader.io);
        break :blk index == loader.layers.active_layer_index;
    };
    if (loader.removeLayerAt(index, ctrl, cur_sc, &host.undo_stash)) |_| {
        host.undo_index = index;
        host.undo_was_active = was_active;
        if (host.hasUndo()) {
            text.toastFor(undo_toast_seconds, "クリックか Ctrl+Z で元に戻す（レイヤー削除: {s}）", .{host.undo_stash.layers.items[0].name});
            const shown = text.shown();
            @memcpy(host.undo_toast_buf[0..shown.len], shown);
            host.undo_toast_len = shown.len;
        }
    } else |_| {
        // No memory for the stash: remove without Undo, as before.
        loader.removeLayerAt(index, ctrl, cur_sc, null) catch return;
    }
    const remaining = blk: {
        loader.mutex.lockUncancelable(loader.io);
        defer loader.mutex.unlock(loader.io);
        const cnt = loader.layers.layerCount();
        var nb: [256]u8 = undefined;
        var nlen: usize = 0;
        if (cnt > 0) {
            const nm = loader.layers.layers.items[0].name;
            nlen = @min(nm.len, nb.len);
            @memcpy(nb[0..nlen], nm[0..nlen]);
        }
        break :blk .{ .count = cnt, .name_buf = nb, .name_len = nlen };
    };
    if (index < vk.slotCount()) vk.removeSlot(index) catch {};
    trimStudioSlots(vk, remaining.count);
    host.catalog_dirty = true;
    if (index != 0) return;

    // The next layer (if any) is the primary dataset now; the worker uploads it
    // into slot 0 for the reset request.
    host.slot0_key = null;
    vk.display.active_scalar_idx = null;
    if (remaining.count == 0) {
        has_dataset.* = false;
        text.setLabel("");
    } else {
        text.setLabel(remaining.name_buf[0..remaining.name_len]);
    }
}

/// Shows the native folder dialog when the overlay has just opened its folder
/// picker (export modal ［フォルダを選択］). `.selected` sets the export folder and
/// closes the picker, `.cancelled` closes it, `.unavailable` keeps the in-app
/// picker. The overlay's own behavior is unchanged; the host intercepts after it.
fn interceptFolderPicker(io: std.Io, gpa: std.mem.Allocator, overlay: *studio_overlay.StudioOverlay, host: *StudioHost) void {
    const cur_dir = overlay.exportDir();
    const start_dir: ?[]const u8 = if (cur_dir.len > 0 and std.fs.path.isAbsolute(cur_dir)) cur_dir else null;
    var res = showNativeDialog(io, gpa, .{
        .kind = .choose_folder,
        .title = "書き出し先フォルダを選択",
        .start_dir = start_dir,
    });
    defer res.deinit(gpa);
    host.blocked = true;
    host.reset_drag = true;
    switch (res) {
        .selected => |paths| {
            overlay.closeFilePicker();
            if (paths.len > 0 and overlay.isExportModalOpen()) overlay.setExportDir(paths[0]) catch {};
        },
        // `.too_many` only comes from the multi-file open dialog.
        .cancelled, .too_many => overlay.closeFilePicker(),
        .unavailable => {},
    }
}

/// What `receiveStudioResult` did, for the tests.
const StudioReceived = struct {
    /// Layers uploaded to the GPU.
    uploads: u32 = 0,
    /// The latest request was issued again.
    requested: bool = false,
};

/// The Studio loop's part of the worker result of request `epoch`: uploads each
/// layer's mesh into its slot and records what the GPU holds (`uploaded_step`,
/// `StudioLoader.gpu_keys`). A layer the worker found on the GPU may show
/// something else by now (an older result, a failed upload, hidden and shown
/// again): it is not recorded, and the request is issued again once, unless a
/// newer one is already there (`027` FR-002, `025` `playback_reload.qnt`
/// `convergenceInv`).
fn receiveStudioResult(
    vk: *VkContext,
    gpa: std.mem.Allocator,
    loader: *StudioLoader,
    ctrl: *StudioCtrl,
    host: *StudioHost,
    text: StudioText,
    payload: *StudioStepPayload,
    epoch: u64,
) StudioReceived {
    const io = loader.io;
    var out: StudioReceived = .{};
    const n_layers = blk: {
        loader.mutex.lockUncancelable(io);
        defer loader.mutex.unlock(io);
        break :blk loader.layers.layerCount();
    };
    trimStudioSlots(vk, n_layers);
    vk.ensureSlotCount(n_layers) catch {};

    var need_wireframe_retry = false;
    var need_catch_up = false;
    for (payload.entries) |*entry| {
        const slot_info: ?struct { idx: usize, visible: bool, repr: layer_manager.RepresentationMode } = blk: {
            loader.mutex.lockUncancelable(io);
            defer loader.mutex.unlock(io);
            const idx = loader.layers.findIndexById(entry.layer_id) orelse break :blk null;
            const layer = &loader.layers.layers.items[idx];
            break :blk .{ .idx = idx, .visible = layer.visible, .repr = layer.representation };
        };
        const info = slot_info orelse continue;
        const idx = info.idx;
        if (loadingLayerCommitted(host.loading_layer, entry.layer_id, entry)) host.loading_layer = null;
        const draw_vis = info.visible and entry.visible;
        vk.setSlotVisible(idx, draw_vis) catch {};
        if (!draw_vis) continue;

        if (entry.has_mesh) {
            if (uploadStudioEntry(vk, gpa, idx, entry)) |_| {
                out.uploads += 1;
                loader.mutex.lockUncancelable(io);
                if (loader.layers.findIndexById(entry.layer_id)) |cur_idx| {
                    loader.layers.markUploaded(cur_idx, entry.local_step) catch {};
                }
                loader.gpu_keys.put(loader.gpa, entry.layer_id, entry.key) catch {};
                loader.mutex.unlock(io);
            } else |err| {
                loader.invalidateGpuKey(io, entry.layer_id);
                text.toast("GPU への転送に失敗しました: {s}", .{@errorName(err)});
            }
        } else if (entry.already_on_gpu) {
            loader.mutex.lockUncancelable(io);
            defer loader.mutex.unlock(io);
            const on_gpu = if (loader.gpu_keys.get(entry.layer_id)) |held| held.eql(entry.key) else false;
            if (!on_gpu) {
                need_catch_up = true;
            } else if (loader.layers.findIndexById(entry.layer_id)) |cur_idx| {
                loader.layers.markUploaded(cur_idx, entry.local_step) catch {};
            }
        } else if (entry.failed) {
            var nm_buf: [256]u8 = undefined;
            var nm_len: usize = 0;
            loader.mutex.lockUncancelable(io);
            if (loader.layers.findIndexById(entry.layer_id)) |cur_idx| {
                const nm = loader.layers.layers.items[cur_idx].name;
                nm_len = @min(nm.len, nm_buf.len);
                @memcpy(nm_buf[0..nm_len], nm[0..nm_len]);
            }
            loader.mutex.unlock(io);
            text.toast("レイヤーの読み込みに失敗しました: {s}", .{nm_buf[0..nm_len]});
        }

        if (vk.setSlotRepresentation(idx, info.repr) catch false) {
            loader.mutex.lockUncancelable(io);
            if (loader.layers.findIndexById(entry.layer_id)) |cur_idx| {
                loader.layers.layers.items[cur_idx].uploaded_step = null;
            }
            _ = loader.gpu_keys.remove(entry.layer_id);
            loader.mutex.unlock(io);
            need_wireframe_retry = true;
        }
    }
    if (need_wireframe_retry or (need_catch_up and ctrl.debugState().latest_req.epoch == epoch)) {
        _ = ctrl.userUpdateViewportParams(ctrl.latestParams());
        out.requested = true;
    }
    return out;
}

/// A dataset shape change the Studio loop found after taking a result.
const StudioShapeSync = struct {
    shape: ?StudioCtrl.DatasetShape = null,
    /// The change came with the first result of a folder reload: playback
    /// that was on goes on (`012` T048).
    keep_playing: bool = false,
    /// With time sync, the total of the layers after the result (`027` FR-005):
    /// a time axis choice or a scan changes it without changing `shape`.
    total_steps: ?u32 = null,
    /// The step for the time the user chose (`StudioLoader.stepForTimeLocked`),
    /// or `null` to stay: a scan can put that time at another step.
    step: ?u32 = null,
};

/// The Studio loop's shape check after `catalog.refreshLocked`: layer 0's
/// scalar field or time axis count changed, so the controller's shape is reset.
/// Caller holds `loader.mutex`.
fn studioShapeSyncLocked(loader: *StudioLoader, catalog: *const StudioCatalog) StudioShapeSync {
    // Only the first result after a reload: later shape changes (the user's
    // own choices) stop playback as before.
    var out: StudioShapeSync = .{ .keep_playing = loader.reload_shape_pending };
    loader.reload_shape_pending = false;
    if (loader.primarySeq() != null and loader.layers.comparison.time_sync == .time_value) out.total_steps = catalog.total_steps;
    if (loader.primarySeq() != null and (loader.shape_scalar_count != catalog.primary_scalar_count or
        loader.shape_time_count != catalog.time_axis_count))
    {
        // Only the time axis candidates changed (a layer shown or hidden, `013`
        // FR-032): not a new dataset, so playback goes on.
        if (loader.shape_scalar_count == catalog.primary_scalar_count) out.keep_playing = true;
        loader.shape_scalar_count = catalog.primary_scalar_count;
        loader.shape_time_count = catalog.time_axis_count;
        out.shape = .{
            .total_steps = catalog.total_steps,
            .scalar_field_count = catalog.primary_scalar_count,
            .time_axis_count = catalog.time_axis_count,
        };
    }
    return out;
}

/// `studioShapeSyncLocked` with the step for the time the user chose. Caller
/// holds `loader.mutex`.
fn studioShapeAndStepSyncLocked(loader: *StudioLoader, ctrl: *StudioCtrl, catalog: *const StudioCatalog) StudioShapeSync {
    var out = studioShapeSyncLocked(loader, catalog);
    const shown = ctrl.latestParams().step;
    out.step = loader.stepForTimeLocked(loader.chosenTimeLocked(shown), shown);
    return out;
}

/// Resets the controller to `sync.shape`, keeping step / slice /
/// representation / selections. Playback stops, unless `sync.keep_playing`
/// and it was on. A new total or step alone (`sync.total_steps`, `sync.step`)
/// keeps playback.
fn applyStudioShapeSync(ctrl: *StudioCtrl, sync: StudioShapeSync) void {
    const before = ctrl.playbackSnapshot();
    const latest = ctrl.latestParams();
    var params = latest;
    params.step = sync.step orelse latest.step;
    const shape = sync.shape orelse shape: {
        const total = sync.total_steps orelse return;
        if (total == before.total_steps and params.step == latest.step) return;
        break :shape StudioCtrl.DatasetShape{
            .total_steps = total,
            .scalar_field_count = before.scalar_field_count,
            .time_axis_count = before.time_axis_count,
        };
    };
    _ = ctrl.resetDatasetShape(shape, params);
    if ((sync.keep_playing or sync.shape == null) and before.is_playing) ctrl.setPlaying(true);
}

/// Toast of a folder reload (`contracts/gui-behavior.md` 5): one sentence per
/// layer joined by 「 / 」, cut on a UTF-8 boundary to the toast buffer.
const ReloadToast = struct {
    const cap = 160;

    buf: [cap]u8 = undefined,
    len: usize = 0,
    full: bool = false,

    fn add(self: *ReloadToast, comptime fmt: []const u8, args: anytype) void {
        if (self.full) return;
        var tmp: [cap + 4]u8 = undefined;
        const part = std.fmt.bufPrint(&tmp, fmt, args) catch tmp[0..];
        var n = @min(part.len, cap - self.len);
        if (n < part.len) {
            self.full = true;
            while (n > 0 and (part[n] & 0xC0) == 0x80) n -= 1;
        }
        @memcpy(self.buf[self.len..][0..n], part[0..n]);
        self.len += n;
    }

    fn text(self: *const ReloadToast) []const u8 {
        return self.buf[0..self.len];
    }
};

/// What `reloadFolderLayers` did. `null` from it = nothing at all (export).
const FolderReload = struct {
    /// Layer 0 got a new file list.
    primary_replaced: bool = false,
    /// Layers that got a new file list.
    replaced: usize = 0,
    toast: ReloadToast = .{},
};

/// One layer opened from a folder, as `reloadFolderLayers` saw it.
const FolderReloadTarget = struct {
    id: u32,
    /// Owned copies: the old sequence is released by `replaceSeq`.
    path: []u8,
    shown: []u8,
    /// The layer showed `global step` itself, not its clamped last step.
    in_range: bool,
    is_active: bool,
    /// The file list was swapped, and the old one had the shown time axis after
    /// a scan of every file (or was waiting for that scan).
    replaced: bool = false,
    had_axis: bool = false,
    new_seq: ?dataset_sequence.DatasetSequence = null,
    failure: enum { none, no_data, cannot_open } = .none,
    /// Files lost and added (`reload.countMissing`), and the new local step
    /// of the file shown (`reload.findStepByName`).
    missing: usize = 0,
    added: usize = 0,
    local: u32 = 0,

    fn deinit(self: *FolderReloadTarget, gpa: std.mem.Allocator) void {
        if (self.new_seq) |*sq| sq.deinit();
        self.new_seq = null;
        gpa.free(self.path);
        gpa.free(self.shown);
    }
};

/// 「再読み込み」 / F5 (`012` US5, FR-019..FR-026, `plan.md` Design 6): builds the
/// file list of every layer opened from a folder again. Opening runs outside
/// `loader.mutex`; the swap (`replaceSeq`, the layer's GPU key dropped) and
/// `resetDatasetShape` (new total, the result of the old lists dropped by a new
/// epoch) run inside it, so the worker never loads a step of the old list into
/// the new one (`025` `playback_reload.qnt` `noStaleGenPendingInv`,
/// `noStaleGenCacheInv`). The step shown is kept by file name
/// (`reload.findStepByName`, `012` `reload.qnt` `reselectInv`), or by its time
/// with time sync (`027` FR-012); playback goes on. Layers held by the Undo
/// stash are not in `loader.layers` and are left alone. Does nothing while an
/// export runs or asks about its fallback (FR-025).
fn reloadFolderLayers(
    loader: *StudioLoader,
    ctrl: *StudioCtrl,
    export_phase: studio_overlay.ExportModalPhase,
) !?FolderReload {
    if (export_phase == .exporting_progress or export_phase == .confirm_fallback) return null;
    const io = loader.io;
    const gpa = loader.gpa;
    var out: FolderReload = .{};

    var targets: std.ArrayList(FolderReloadTarget) = .empty;
    defer {
        for (targets.items) |*t| t.deinit(gpa);
        targets.deinit(gpa);
    }

    // 2. What each folder layer shows now (`latest.step`, clamped per layer).
    const latest = ctrl.latestParams();
    {
        loader.mutex.lockUncancelable(io);
        defer loader.mutex.unlock(io);
        const lm = &loader.layers;
        for (lm.layers.items, 0..) |*layer, i| {
            if (!layer.seq.opened_from_directory) continue;
            const count = layer.seq.stepCount();
            if (count == 0) continue;
            const local = lm.resolveLocalStep(i, latest.step) orelse 0;
            const path = try gpa.dupe(u8, layer.source_path);
            errdefer gpa.free(path);
            const shown = try gpa.dupe(u8, layer.seq.entries[local].label);
            errdefer gpa.free(shown);
            try targets.append(gpa, .{
                .id = layer.id,
                .path = path,
                .shown = shown,
                .in_range = latest.step < count,
                .is_active = i == lm.active_layer_index,
            });
        }
    }
    if (targets.items.len == 0) {
        out.toast.add("再読み込みできるのは、フォルダで開いたデータだけです", .{});
        return out;
    }

    // 3. Open outside the lock. A failed layer keeps its old list (FR-023).
    for (targets.items) |*t| {
        var seq = dataset_sequence.DatasetSequence.open(io, gpa, t.path) catch |err| {
            t.failure = if (err == error.NoSupportedDatasets) .no_data else .cannot_open;
            continue;
        };
        // The folder became a file of the same name: not a folder any more.
        if (!seq.opened_from_directory) {
            seq.deinit();
            t.failure = .cannot_open;
            continue;
        }
        t.new_seq = seq;
    }

    // 4..6. Swap under the lock, choose the step, and reset the timeline.
    loader.mutex.lockUncancelable(io);
    defer loader.mutex.unlock(io);
    const lm = &loader.layers;

    // Everything that can fail comes first, before any layer is changed.
    for (targets.items) |*t| {
        const new_seq = if (t.new_seq) |*sq| sq else continue;
        const idx = lm.findIndexById(t.id) orelse continue;
        const old_labels = try stepLabelsAlloc(gpa, &lm.layers.items[idx].seq);
        defer gpa.free(old_labels);
        const new_labels = try stepLabelsAlloc(gpa, new_seq);
        defer gpa.free(new_labels);
        t.missing = reload.countMissing(old_labels, new_labels);
        t.added = reload.countMissing(new_labels, old_labels);
        t.local = @intCast(reload.findStepByName(new_labels, t.shown));
    }

    const time = loader.chosenTimeLocked(latest.step);
    var step: ?u32 = null;
    var step_from_active = false;
    var time_name: ?[]const u8 = null;
    for (targets.items) |*t| {
        const base = std.fs.path.basename(t.path);
        if (out.toast.len > 0) out.toast.add(" / ", .{});
        switch (t.failure) {
            .none => {},
            .no_data => {
                out.toast.add("フォルダにデータがありません: {s}", .{base});
                continue;
            },
            .cannot_open => {
                out.toast.add("フォルダを開けません: {s}", .{base});
                continue;
            },
        }
        // Only the UI thread adds or removes layers, and it is here.
        const idx = lm.findIndexById(t.id) orelse continue;

        if (idx == 0) {
            // The chosen name, also when layer 0 does not have it (`013` FR-032).
            const axis_name = loader.chosenTimeAxisName() orelse lm.layers.items[0].seq.timeAxis().name;
            if (axis_name.len <= loader.reload_time_var_buf.len) {
                @memcpy(loader.reload_time_var_buf[0..axis_name.len], axis_name);
                time_name = loader.reload_time_var_buf[0..axis_name.len];
            }
        }

        _ = loader.gpu_keys.remove(t.id);
        loader.evictLayerCacheLocked(t.id);
        // The scalar field count is known only after a step is parsed: layer 0
        // follows the controller's shape, the others draw the default scalar
        // when their index is out of range.
        if (loader.shownTimeAxisName()) |name| {
            const old = &lm.layers.items[idx].seq;
            t.had_axis = old.needs_time_scan or ((loader.time_scanned or old.whole_scanned) and old.findTimeAxis(name) != null);
        }
        lm.replaceSeq(gpa, idx, t.new_seq.?, null) catch unreachable;
        t.new_seq = null;
        t.replaced = true;
        out.replaced += 1;
        if (idx == 0) out.primary_replaced = true;

        // The global step follows the active layer, else the first layer, that
        // showed the global step itself (not its clamped last step).
        if (t.in_range and (step == null or (t.is_active and !step_from_active))) {
            step = t.local;
            step_from_active = t.is_active;
        }

        out.toast.add("{s}: 再読み込みしました（{d} ステップ）", .{ lm.layers.items[idx].name, lm.layers.items[idx].seq.stepCount() });
        if (t.added > 0) out.toast.add("、{d} 個のファイルが増えました", .{t.added});
        if (t.missing > 0) out.toast.add("、{d} 個のファイルが見つからなくなりました", .{t.missing});
    }
    if (out.replaced == 0) return out;
    loader.refreshTimelineLocked(latest.time_axis_id);

    // After a scan of every file: the shown axis may be one the heads do not
    // give, and a new list has lost it until the next scan. With time sync the
    // total and the step for `time` are known only then: the old ones stay
    // (`027` FR-005, FR-012).
    var lost_axis = false;
    if (loader.shownTimeAxisName()) |name| {
        // With step sync `refreshTimelineLocked` read no heads.
        for (targets.items) |*t| if (t.replaced and t.had_axis) {
            loader.scanLayerHeadsLocked();
            break;
        };
        for (targets.items) |*t| {
            if (!t.replaced or !t.had_axis) continue;
            const seq = &lm.layers.items[lm.findIndexById(t.id) orelse continue].seq;
            if (seq.findTimeAxis(name) != null) continue;
            seq.needs_time_scan = true;
            lost_axis = true;
        }
    }
    loader.requestLostTimesLocked();

    var params = latest;
    if (loader.totalWaitsForScanLocked() or (time != null and loader.timelineHasShownAxisLocked())) {
        params.step = loader.stepForTimeLocked(time, latest.step);
    } else {
        // Chosen by the file: no time to come back to.
        loader.kept_time = null;
        params.step = step orelse latest.step;
    }
    if (out.primary_replaced) {
        // Time candidates hold one value per step (`TimeSourceOption.values`):
        // a scanned list is scanned again and its axis chosen by name after the
        // scan (`pending_time_var`); until then axis 0. An unscanned list keeps
        // its base candidates (`findTimeAxis` as at startup).
        if (loader.time_scanned or lost_axis) {
            loader.time_scanned = false;
            loader.scan_requested = true;
            loader.scan_quiet = true;
            loader.pending_time_var = time_name;
            params.time_axis_id = 0;
        } else {
            params.time_axis_id = if (time_name) |name| loader.timeAxisSpecIndexLocked(name) orelse 0 else 0;
            loader.shape_time_count = loader.timeAxisCandidateCountLocked();
        }
    }
    const before = ctrl.playbackSnapshot();
    // Always a new epoch, even with the same total (FR-026: same names, new content).
    _ = ctrl.resetDatasetShape(.{
        .total_steps = loader.totalStepsLocked(ctrl),
        .scalar_field_count = loader.shape_scalar_count,
        .time_axis_count = loader.shape_time_count,
    }, params);
    if (before.is_playing) ctrl.setPlaying(true);
    loader.reload_shape_pending = true;
    return out;
}

/// The step labels of `seq` in step order (natural filename order for a folder).
fn stepLabelsAlloc(gpa: std.mem.Allocator, seq: *const dataset_sequence.DatasetSequence) ![]const []const u8 {
    const labels = try gpa.alloc([]const u8, seq.entries.len);
    for (seq.entries, labels) |entry, *label| label.* = entry.label;
    return labels;
}

/// 「再読み込み」 on the UI thread: `reloadFolderLayers`, then the host state
/// that follows layer 0 and the toast.
fn runFolderReload(
    export_phase: studio_overlay.ExportModalPhase,
    ctrl: *StudioCtrl,
    loader: *StudioLoader,
    host: *StudioHost,
    text: StudioText,
) void {
    const res = reloadFolderLayers(loader, ctrl, export_phase) catch |err| {
        text.toast("再読み込みできませんでした: {s}", .{@errorName(err)});
        return;
    } orelse return;
    if (res.primary_replaced) host.slot0_key = null;
    if (res.replaced > 0) host.catalog_dirty = true;
    text.toast("{s}", .{res.toast.text()});
}

fn handleStudioUiAction(
    vk: *VkContext,
    io: std.Io,
    gpa: std.mem.Allocator,
    act: studio_overlay.UiAction,
    overlay: *studio_overlay.StudioOverlay,
    ctrl: *StudioCtrl,
    loader: *StudioLoader,
    cam: *camera.OrbitCamera,
    host: *StudioHost,
    text: StudioText,
    has_dataset: *bool,
    has_fitted_cam: *bool,
) !void {
    switch (act) {
        .none => {},
        // Menu commands only the host can run (`FR-020`).
        .command => |cmd| switch (cmd) {
            // As the window's close button: the loop ends after this batch.
            .quit => host.quit_requested = true,
            // FR-017: the view of opening data, fitted at the aspect of now.
            .reset_view => if (has_dataset.*) {
                loader.mutex.lockUncancelable(io);
                const fit_box = vk.unionVisibleBBox() orelse loader.layers.unionVisibleShiftedBBox();
                const aspect = studioHostFitAspect(host, &loader.layers);
                loader.mutex.unlock(io);
                cam.* = camera.OrbitCamera.fitToBoundsAspect(fit_box, .isometric, aspect);
                studioRememberFit(host, cam, aspect);
            },
            // FR-014: the screen and the GUI export draw with `vk.display`.
            .toggle_grid_floor => vk.display.show_grid_floor = !vk.display.show_grid_floor,
            .toggle_bounds_box => vk.display.show_bounds_box = !vk.display.show_bounds_box,
            // `012` FR-019..FR-026: the folder layers' file lists, read again.
            .reload => runFolderReload(overlay.exportModalPhase(), ctrl, loader, host, text),
            // Full screen needs the window: the event loop runs it
            // (`studioToggleFullscreen`). The rest are the overlay's.
            .toggle_fullscreen,
            .open_file,
            .open_folder,
            .export_media,
            .open_settings,
            .undo_layer_removal,
            .toggle_left_panel,
            .toggle_right_panel,
            .toggle_side_panels,
            .toggle_gizmo,
            .toggle_colorbar,
            .toggle_compare_hud,
            .open_background,
            .show_shortcuts,
            .show_about,
            => {},
        },
        .open_file => {
            // Opening a primary dataset, never the layer-add fallback.
            host.pending_layer_add = false;
            overlay.openFilePicker();
            // Native Explorer / dialog first; the in-app picker only when unavailable.
            var res = showNativeDialog(io, gpa, .{ .kind = .open_file, .title = "データを開く" });
            defer res.deinit(gpa);
            host.blocked = true;
            host.reset_drag = true;
            switch (res) {
                .selected => |paths| {
                    overlay.closeFilePicker();
                    _ = loadPrimaryPaths(vk, loader, ctrl, host, text, has_dataset, has_fitted_cam, paths, "読み込みに失敗しました");
                },
                .cancelled => overlay.closeFilePicker(),
                .too_many => {
                    overlay.closeFilePicker();
                    text.toast("{s}", .{too_many_files_toast});
                },
                .unavailable => {},
            }
        },
        .open_folder => {
            // Toolbar ［フォルダを開く］ (004 `FR-006`): the chosen folder becomes the
            // primary dataset, the same load as ［このフォルダを開く］ / a folder argument.
            host.pending_layer_add = false;
            if (!overlay.isFilePickerOpen()) {
                overlay.openFilePicker();
                overlay.picker_for_open_folder = true;
            }
            var res = showNativeDialog(io, gpa, .{ .kind = .choose_folder, .title = "フォルダを開く" });
            defer res.deinit(gpa);
            host.blocked = true;
            host.reset_drag = true;
            switch (openFolderOutcome(res)) {
                .load => |folder| {
                    overlay.closeFilePicker();
                    _ = loadPrimaryPaths(vk, loader, ctrl, host, text, has_dataset, has_fitted_cam, &.{folder}, "読み込みに失敗しました");
                },
                .close_picker => overlay.closeFilePicker(),
                // No native dialog: the in-app picker stays open for ［このフォルダを開く］.
                .keep_picker => {},
            }
        },
        .load_path => |path| {
            overlay.closeFilePicker();
            if (host.pending_layer_add) {
                host.pending_layer_add = false;
                addLayerPaths(vk, loader, ctrl, host, text, has_dataset, has_fitted_cam, &.{path});
            } else {
                _ = loadPrimaryPaths(vk, loader, ctrl, host, text, has_dataset, has_fitted_cam, &.{path}, "読み込みに失敗しました");
            }
        },
        .apply_preset => |preset| {
            loader.mutex.lockUncancelable(io);
            const fit_box = vk.unionVisibleBBox() orelse loader.layers.unionVisibleShiftedBBox();
            const aspect = studioHostFitAspect(host, &loader.layers);
            loader.mutex.unlock(io);
            cam.applyPresetAspect(fit_box, preset, aspect);
            studioRememberFit(host, cam, aspect);
        },
        .fit_camera => {
            // ［全体表示］: same bounds as ［等角］, but the view angles stay (`FR-006`).
            loader.mutex.lockUncancelable(io);
            const fit_box = vk.unionVisibleBBox() orelse loader.layers.unionVisibleShiftedBBox();
            const aspect = studioHostFitAspect(host, &loader.layers);
            loader.mutex.unlock(io);
            if (fit_box.isValid()) {
                cam.fitBoundsKeepOrientationAspect(fit_box, aspect);
                studioRememberFit(host, cam, aspect);
            }
        },
        .toggle_slice => {
            var sc = ctrl.debugState().latest_req.slice;
            sc.enabled = !sc.enabled;
            _ = ctrl.updateSlice(sc);
        },
        .set_slice_axis => |axis| {
            var sc = ctrl.debugState().latest_req.slice;
            sc.axis = axis;
            _ = ctrl.updateSlice(sc);
        },
        .set_slice_pos => |pos| {
            var sc = ctrl.debugState().latest_req.slice;
            sc.normalized_pos = pos;
            _ = ctrl.updateSlice(sc);
        },
        .toggle_play => {
            _ = ctrl.togglePlay();
        },
        .step_delta => |delta| {
            _ = ctrl.stepDelta(delta);
            loader.noteStepMoved(ctrl.latestParams().step);
        },
        .set_step => |step| {
            _ = ctrl.setStep(step);
            loader.noteStepMoved(ctrl.latestParams().step);
        },
        .toggle_loop => {
            _ = ctrl.toggleLoop();
        },
        .set_fps => |fps| {
            // Also the FPS popup choice (5 - 120 fps).
            ctrl.setFps(fps);
        },
        .set_background_preset => |preset| {
            vk.display.setBackgroundPreset(preset);
        },
        .set_point_size => |px| {
            vk.display.setPointSize(px);
        },
        .set_line_width => |px| {
            vk.display.setLineWidth(px);
        },
        .set_theme => |theme| {
            vk.display.setTheme(theme);
        },
        .set_active_scalar => |idx| {
            const is_primary: bool = blk: {
                loader.mutex.lockUncancelable(io);
                defer loader.mutex.unlock(io);
                const lm = &loader.layers;
                const active = lm.active_layer_index;
                if (active == 0 or active >= lm.layerCount()) {
                    vk.display.active_scalar_idx = idx;
                    if (lm.layerCount() > 0) {
                        lm.setActiveScalar(0, idx) catch {};
                        _ = loader.gpu_keys.remove(lm.layers.items[0].id);
                    }
                    break :blk true;
                }
                lm.setActiveScalar(active, idx) catch {};
                _ = loader.gpu_keys.remove(lm.layers.items[active].id);
                break :blk false;
            };
            if (is_primary) {
                _ = ctrl.setActiveScalar(idx);
            } else {
                _ = ctrl.userUpdateViewportParams(ctrl.latestParams());
            }
        },
        .set_time_axis => |id| {
            // Chosen by name; the worker gives it to every layer (`013` FR-032).
            loader.mutex.lockUncancelable(io);
            defer loader.mutex.unlock(io);
            loader.setTimeAxisLocked(ctrl, id);
        },
        .scan_time_sources => {
            const has_seq = blk: {
                loader.mutex.lockUncancelable(io);
                defer loader.mutex.unlock(io);
                const present = loader.primarySeq() != null;
                if (present) loader.scan_requested = true;
                // The user asked for this scan: its candidates toast is shown.
                loader.scan_quiet = false;
                break :blk present;
            };
            if (has_seq) {
                // Re-publishing the current axis bumps the epoch and wakes the worker.
                _ = ctrl.setTimeAxis(ctrl.latestParams().time_axis_id);
                text.toast("時間変数を検出中（全ステップを読み込みます）", .{});
            } else {
                text.toast("データが読み込まれていません", .{});
            }
        },
        .folder_selected => {
            // Destination folder picker result. When it was opened from the export
            // modal, the overlay has already made it the modal's destination folder.
        },
        .save_snapshot => {
            // ［画像保存］ opens the export modal with a still format preselected.
            overlay.openExportModal(.still);
        },
        .export_video => {
            // ［動画出力］ opens the export modal with an animation / video format.
            overlay.openExportModal(.video);
        },
        .export_media => |req| {
            // `012` FR-028: a video file that cannot be made fails first, with
            // its EXP-020 sentence; no ffmpeg is asked and nothing is rendered.
            if (studioVideoOutputCheck(io, gpa, req, overlay, text)) return;
            // `012` FR-001: a video whose ffmpeg cannot encode it asks first;
            // nothing is rendered or written.
            if (studioVideoPrecheck(io, gpa, req.settings, host.ffmpeg_candidates, host.ffmpeg_path_missing)) |prompt| {
                overlay.showExportFallbackPrompt(prompt);
                host.pending_fallback = req;
                // `ffmpeg -encoders` ran (blocking).
                host.blocked = true;
                return;
            }
            // Not exported in this frame: the event loop first presents one frame
            // showing 「書き出し中...」 (`exportProgressFlushInv`), then runs it.
            if (overlay.exportModalPhase() != .exporting_progress) overlay.beginExportProgress();
            host.pending_export = req;
        },
        .export_fallback_accept => {
            // The kept video request, as a PNG sequence (`<名前>_frames`).
            var req = host.pending_fallback orelse {
                reportExportFailure(overlay, text, "書き出しの設定が見つかりません", .{});
                return;
            };
            host.pending_fallback = null;
            req.settings.setFormat(.png_sequence);
            if (overlay.exportModalPhase() != .exporting_progress) overlay.beginExportProgress();
            host.pending_export = req;
        },
        // `012` US3: declared only.
        .toggle_compare_hud_collapsed => {},
        .toggle_layer_panel => {
            // The overlay has already flipped the panel; only a redraw is needed.
        },
        // `013`: the overlay has already opened the modal, category, or list;
        // only a redraw is needed.
        .open_preferences, .prefs_select_category, .open_dropdown => {},
        // `013` FR-030: the screen and the GUI export draw the panes with it.
        .set_pane_split => |split| {
            loader.mutex.lockUncancelable(io);
            defer loader.mutex.unlock(io);
            loader.layers.comparison.pane_split = split;
        },
        .layer_add_files => {
            var res = showNativeDialog(io, gpa, .{ .kind = .open_file, .title = "レイヤーに追加するファイル" });
            defer res.deinit(gpa);
            host.blocked = true;
            host.reset_drag = true;
            switch (res) {
                // Two or more files form one sequential layer.
                .selected => |paths| addLayerPaths(vk, loader, ctrl, host, text, has_dataset, has_fitted_cam, paths),
                .cancelled => {},
                .too_many => text.toast("{s}", .{too_many_files_toast}),
                .unavailable => {
                    overlay.openFilePicker();
                    host.pending_layer_add = true;
                },
            }
        },
        .layer_add_folder => {
            var res = showNativeDialog(io, gpa, .{ .kind = .choose_folder, .title = "レイヤーに追加するフォルダ" });
            defer res.deinit(gpa);
            host.blocked = true;
            host.reset_drag = true;
            switch (res) {
                .selected => |paths| if (paths.len > 0) {
                    addLayerPaths(vk, loader, ctrl, host, text, has_dataset, has_fitted_cam, paths[0..1]);
                },
                // `.too_many` only comes from the multi-file open dialog.
                .cancelled, .too_many => {},
                .unavailable => {
                    // The open-file picker's ［このフォルダを開く］ returns the folder as `load_path`.
                    overlay.openFilePicker();
                    host.pending_layer_add = true;
                },
            }
        },
        .layer_toggle_visible => |id| {
            const slice_on = ctrl.latestParams().slice.enabled;
            const outcome: ?struct { visible: bool, time_axis_named: bool } = blk: {
                loader.mutex.lockUncancelable(io);
                defer loader.mutex.unlock(io);
                const lm = &loader.layers;
                const index = lm.findIndexById(id) orelse break :blk null;
                const visible = !lm.layers.items[index].visible;
                const time = loader.chosenTimeLocked(ctrl.latestParams().step);
                lm.setVisible(index, visible) catch {};
                if (!visible) _ = loader.gpu_keys.remove(id);
                if (index < vk.slotCount()) vk.setSlotVisible(index, visible) catch {};
                syncLiveSlotAppearances(vk, lm);
                // Only the visible layers are on the time timeline (`027` FR-005).
                if (lm.comparison.time_sync == .time_value) loader.syncTimelineShapeLocked(ctrl, time, true);
                break :blk .{ .visible = visible, .time_axis_named = loader.shownTimeAxisName() != null };
            };
            const res = outcome orelse return;
            host.catalog_dirty = true;
            // `013` FR-032: hiding the layers that have the axis puts the others
            // on the step order, which only the worker does.
            if (res.visible or slice_on or res.time_axis_named) {
                _ = ctrl.userUpdateViewportParams(ctrl.latestParams());
            }
        },
        .layer_set_active => |id| {
            const ok = blk: {
                loader.mutex.lockUncancelable(io);
                defer loader.mutex.unlock(io);
                const lm = &loader.layers;
                const index = lm.findIndexById(id) orelse break :blk false;
                lm.setActive(index) catch {};
                break :blk true;
            };
            if (!ok) return;
            host.catalog_dirty = true;
        },
        .layer_set_representation => |r| {
            const reupload = blk: {
                loader.mutex.lockUncancelable(io);
                defer loader.mutex.unlock(io);
                const lm = &loader.layers;
                const index = lm.findIndexById(r.id) orelse break :blk false;
                lm.setRepresentation(index, r.mode) catch {};
                const need = vk.setSlotRepresentation(index, r.mode) catch false;
                if (need) {
                    lm.layers.items[index].uploaded_step = null;
                    _ = loader.gpu_keys.remove(r.id);
                }
                break :blk need;
            };
            if (reupload) {
                _ = ctrl.userUpdateViewportParams(ctrl.latestParams());
            }
        },
        .layer_remove => |id| {
            const maybe_index: ?usize = blk: {
                loader.mutex.lockUncancelable(io);
                defer loader.mutex.unlock(io);
                break :blk loader.layers.findIndexById(id);
            };
            const index = maybe_index orelse return;
            removeStudioLayer(vk, loader, ctrl, host, text, has_dataset, index);
        },
        .undo_layer_change => {
            // Only while the removal toast is still on screen (one step, `FR-015`).
            if (!host.undoToastShown(text.shown())) return;
            const cur_sc = ctrl.debugState().latest_req.slice;
            const pos = loader.restoreLayer(&host.undo_stash, host.undo_index, host.undo_was_active, ctrl, cur_sc) catch |err| {
                text.toast("元に戻せませんでした: {s}", .{@errorName(err)});
                return;
            };
            host.dropUndo(loader.gpa);
            const restored: struct { count: usize, name_buf: [256]u8, name_len: usize } = blk: {
                loader.mutex.lockUncancelable(io);
                defer loader.mutex.unlock(io);
                var nb: [256]u8 = undefined;
                const nm = loader.layers.layers.items[pos].name;
                const nlen = @min(nm.len, nb.len);
                @memcpy(nb[0..nlen], nm[0..nlen]);
                break :blk .{ .count = loader.layers.layerCount(), .name_buf = nb, .name_len = nlen };
            };
            // Slot index == layer index: the worker re-uploads every visible slot.
            vk.ensureSlotCount(restored.count) catch |err| {
                text.toast("GPU への転送に失敗しました: {s}", .{@errorName(err)});
                return;
            };
            host.slot0_key = null;
            host.extra_plane = null;
            host.catalog_dirty = true;
            const restored_name = restored.name_buf[0..restored.name_len];
            if (pos == 0) {
                // Layer 0 is the primary dataset again (`resetDatasetShape` cleared the scalar).
                has_dataset.* = true;
                vk.display.active_scalar_idx = null;
                text.setLabel(restored_name);
            }
            text.toast("元に戻しました: {s}", .{restored_name});
        },
        .set_comparison_layout => |mode| {
            loader.mutex.lockUncancelable(io);
            defer loader.mutex.unlock(io);
            loader.layers.comparison.layout = mode;
        },
        .set_color_scale_mode => |mode| {
            loader.mutex.lockUncancelable(io);
            defer loader.mutex.unlock(io);
            loader.layers.comparison.color_scale = mode;
            syncLiveSlotAppearances(vk, &loader.layers);
        },
        .set_time_sync => |mode| {
            loader.mutex.lockUncancelable(io);
            defer loader.mutex.unlock(io);
            loader.setTimeSyncLocked(ctrl, mode);
            syncLiveSlotAppearances(vk, &loader.layers);
        },
        .toggle_compare_hud => {
            loader.mutex.lockUncancelable(io);
            defer loader.mutex.unlock(io);
            loader.layers.comparison.show_compare_hud = !loader.layers.comparison.show_compare_hud;
        },
        .apply_common_scalar => {
            var spec_buf: [soa.ScalarFieldCatalog.max_name_len + 16]u8 = undefined;
            var spec_len: usize = 0;
            var has_spec = false;
            var has_active_mesh = false;
            var updated: usize = 0;
            var primary_scalar: ?usize = null;
            var has_primary = false;
            {
                loader.mutex.lockUncancelable(io);
                defer loader.mutex.unlock(io);
                const lm = &loader.layers;
                if (lm.activeLayer()) |al| {
                    if (loader.layerCachedMeshLocked(al.id)) |m| {
                        has_active_mesh = true;
                        if (al.active_scalar_idx) |idx| {
                            if (idx < m.scalar_fields.fields.items.len) {
                                const f = m.scalar_fields.fields.items[idx];
                                const sp = dataset_sequence.formatScalarId(&spec_buf, f) catch f.name;
                                spec_len = sp.len;
                                has_spec = true;
                            }
                        }
                        if (has_spec) {
                            const spec = spec_buf[0..spec_len];
                            for (lm.layers.items) |*layer| {
                                if (loader.layerCachedMeshLocked(layer.id)) |lm_mesh| {
                                    if (dataset_sequence.findScalarField(lm_mesh, spec)) |idx| {
                                        if (layer.active_scalar_idx != idx) {
                                            layer.active_scalar_idx = idx;
                                            layer.uploaded_step = null;
                                        }
                                        updated += 1;
                                    }
                                }
                            }
                            if (lm.layerCount() > 0) {
                                has_primary = true;
                                primary_scalar = lm.layers.items[0].active_scalar_idx;
                                vk.display.active_scalar_idx = primary_scalar;
                            }
                            loader.gpu_keys.clearRetainingCapacity();
                        } else {
                            for (lm.layers.items) |*l| {
                                l.active_scalar_idx = null;
                                l.uploaded_step = null;
                            }
                            loader.gpu_keys.clearRetainingCapacity();
                        }
                    }
                }
            }
            if (has_active_mesh) {
                if (has_spec) {
                    var next_p = ctrl.latestParams();
                    if (has_primary) next_p.active_scalar_idx = primary_scalar;
                    _ = ctrl.userUpdateViewportParams(next_p);
                    text.toast("共通変数を {d} レイヤーに適用: {s}", .{ updated, spec_buf[0..spec_len] });
                } else {
                    vk.display.active_scalar_idx = null;
                    _ = ctrl.setActiveScalar(null);
                    text.toast("全レイヤーを既定スカラーへ戻しました", .{});
                }
            }
        },
        .layers_auto_space_x => {
            const slice_on = ctrl.latestParams().slice.enabled;
            {
                loader.mutex.lockUncancelable(io);
                defer loader.mutex.unlock(io);
                loader.layers.autoSpaceLayersX();
                syncLiveSlotAppearances(vk, &loader.layers);
                if (vk.unionVisibleBBox()) |ub| {
                    const aspect = studioHostFitAspect(host, &loader.layers);
                    cam.applyPresetAspect(ub, .isometric, aspect);
                    studioRememberFit(host, cam, aspect);
                }
            }
            if (slice_on) {
                _ = ctrl.userUpdateViewportParams(ctrl.latestParams());
            }
        },
        .layers_reset_offsets => {
            const slice_on = ctrl.latestParams().slice.enabled;
            {
                loader.mutex.lockUncancelable(io);
                defer loader.mutex.unlock(io);
                loader.layers.resetLayerOffsets();
                syncLiveSlotAppearances(vk, &loader.layers);
                if (vk.unionVisibleBBox()) |ub| {
                    const aspect = studioHostFitAspect(host, &loader.layers);
                    cam.applyPresetAspect(ub, .isometric, aspect);
                    studioRememberFit(host, cam, aspect);
                }
            }
            if (slice_on) {
                _ = ctrl.userUpdateViewportParams(ctrl.latestParams());
            }
        },
        .layer_set_color_mode => |req_cm| {
            loader.mutex.lockUncancelable(io);
            defer loader.mutex.unlock(io);
            const lm = &loader.layers;
            const index = lm.findIndexById(req_cm.id) orelse return;
            lm.setColorMode(index, req_cm.mode) catch {};
            syncLiveSlotAppearances(vk, lm);
        },
        .layer_set_tint => |req_tint| {
            loader.mutex.lockUncancelable(io);
            defer loader.mutex.unlock(io);
            const lm = &loader.layers;
            const index = lm.findIndexById(req_tint.id) orelse return;
            lm.setTintSwatchIndex(index, req_tint.palette_index) catch {};
            // Choosing a swatch also selects solid tint mode, so the color shows at once.
            lm.setColorMode(index, .solid_tint) catch {};
            syncLiveSlotAppearances(vk, lm);
        },
        .layer_set_opacity => |req_op| {
            loader.mutex.lockUncancelable(io);
            defer loader.mutex.unlock(io);
            const lm = &loader.layers;
            const index = lm.findIndexById(req_op.id) orelse return;
            lm.setOpacity(index, req_op.opacity) catch {};
            syncLiveSlotAppearances(vk, lm);
        },
        .layer_nudge_offset_x => |req_nudge| {
            nudgeLayerOffsetAxis(io, ctrl, loader, vk, req_nudge.id, 0, req_nudge.dir);
        },
        .layer_nudge_offset_y => |req_nudge| {
            nudgeLayerOffsetAxis(io, ctrl, loader, vk, req_nudge.id, 1, req_nudge.dir);
        },
        .layer_nudge_offset_z => |req_nudge| {
            nudgeLayerOffsetAxis(io, ctrl, loader, vk, req_nudge.id, 2, req_nudge.dir);
        },
    }
}

/// `012` FR-028: shows the failure modal with the EXP-020 sentence and returns
/// true when `req` is a video whose output file cannot be made (the same path
/// the export would use, `exportFromStudioModalFitted`). A missing folder is
/// left to the export, which makes it first.
fn studioVideoOutputCheck(
    io: std.Io,
    gpa: std.mem.Allocator,
    req: studio_overlay.ExportRequest,
    overlay: *studio_overlay.StudioOverlay,
    text: StudioText,
) bool {
    if (req.settings.format.kind() != .video) return false;
    const desired_path = video_exporter.buildOutputPathAlloc(gpa, req.dir, req.file_name, req.settings.format) catch return false;
    defer gpa.free(desired_path);
    const output_path = video_exporter.resolveNonClobberPathAlloc(io, gpa, desired_path) catch return false;
    defer gpa.free(output_path);
    var failure: video_exporter.WriteFailure = .{};
    video_exporter.checkVideoOutputWritable(io, output_path, &failure) catch |err| {
        if (err == error.FileNotFound) return false;
        var reason_buf: [video_exporter.write_failure_buf_len]u8 = undefined;
        if (video_exporter.formatWriteFailure(&reason_buf, err, &failure)) |reason| {
            overlay.finishExportFailed(reason) catch text.toast("{s}", .{reason});
        } else {
            reportExportFailure(overlay, text, "書き出しに失敗しました: {s}", .{@errorName(err)});
        }
        return true;
    };
    return false;
}

/// `012` FR-001: the `confirm_fallback` prompt when `settings` is a video that
/// no ffmpeg in `candidates` can encode (the same choice as the export,
/// `ffmpeg_job.checkVideoFfmpeg`), else `null` (not a video, usable, or a
/// container / codec error the export reports itself).
fn studioVideoPrecheck(
    io: std.Io,
    gpa: std.mem.Allocator,
    settings: studio_overlay.ExportSettings,
    candidates: []const ffmpeg_locator.Candidate,
    path_missing: bool,
) ?studio_overlay.FallbackPrompt {
    if (settings.format.kind() != .video) return null;
    const codec = video_exporter.resolveVideoCodec(settings.format, settings.video_codec) catch return null;
    const check = ffmpeg_job.checkVideoFfmpeg(candidates, codec, builtin.os.tag == .windows, ffmpeg_job.ProbeCtx{ .io = io, .gpa = gpa }, ffmpeg_job.probeWithCtx);
    if (check.usable()) return null;
    return studio_overlay.FallbackPrompt.init(check.reason, codec, check.tried, path_missing);
}

/// The `confirm_fallback` prompt for a video export that returned `reason`
/// (`012` FR-004; the exporter has already deleted the partial file). The
/// places are checked again to list the ones tried.
fn studioFallbackPromptAfter(
    io: std.Io,
    gpa: std.mem.Allocator,
    reason: video_exporter.FallbackReason,
    settings: studio_overlay.ExportSettings,
    candidates: []const ffmpeg_locator.Candidate,
    path_missing: bool,
) ?studio_overlay.FallbackPrompt {
    const codec = video_exporter.resolveVideoCodec(settings.format, settings.video_codec) catch return null;
    const check = ffmpeg_job.checkVideoFfmpeg(candidates, codec, builtin.os.tag == .windows, ffmpeg_job.ProbeCtx{ .io = io, .gpa = gpa }, ffmpeg_job.probeWithCtx);
    return studio_overlay.FallbackPrompt.init(reason, codec, check.tried, path_missing);
}

/// Shows the export failure modal with `fmt`, or a toast if that runs out of memory.
fn reportExportFailure(
    overlay: *studio_overlay.StudioOverlay,
    text: StudioText,
    comptime fmt: []const u8,
    args: anytype,
) void {
    var buf: [160]u8 = undefined;
    const len = formatToast(&buf, fmt, args);
    overlay.finishExportFailed(buf[0..len]) catch text.toast(fmt, args);
}

/// What the event loop does after `exportFromStudioModal`. Whether the
/// swapchain must be rebuilt is read from the `GuiProgressTarget` the
/// presenter draws on (`needs_recreate`).
const StudioExportExit = struct {
    /// The window was asked to close during the export (`closeDeferredInv`).
    close_requested: bool = false,
    /// The video could not be encoded: the overlay is in `confirm_fallback`
    /// and the caller keeps the request (`StudioHost.pending_fallback`).
    fallback_prompt: bool = false,
};

/// Export modal ［書き出し］: renders with the modal settings into the chosen
/// folder and remembers the folder after success (`saveLastExportDir`). Runs
/// only after a frame showing 「書き出し中...」 has been presented. Every exit
/// leaves `exporting_progress`: the completion modal shows the full saved path
/// (and any PNG-sequence fallback, or the vector SVG over-limit warning), and
/// every failure shows the failure modal (a failed write as its
/// `formatWriteFailure` sentence alone), except a video ffmpeg could not
/// encode, which asks about a PNG sequence (`confirm_fallback`, `012` FR-004). Size, motion, and frame count come
/// from `studio_overlay.resolveGuiExport`; `win_w` x `win_h` matters only for
/// 「3D 表示の大きさ」 (the w and h of `studioSceneRect`), and
/// the progress card stays at the swapchain size whatever the export size
/// (`FR-005`, `EXP-017`).
/// With two or more layers every visible layer is exported (`ExportConfig.layers`).
/// While exporting, `presenter` redraws the progress card and takes window
/// events (`contracts/export-progress.md` 2); after a successful export it
/// draws 「total / total」, and after any export it drains the window once
/// more. What the event loop must do afterwards is returned.
/// The camera counts as never fitted (`fit_aspect = null`,
/// `exportFromStudioModalFitted`).
fn exportFromStudioModal(
    vk: *VkContext,
    presenter: *ProgressPresenter,
    io: std.Io,
    gpa: std.mem.Allocator,
    req: studio_overlay.ExportRequest,
    overlay: *studio_overlay.StudioOverlay,
    ctrl: *StudioCtrl,
    loader: *StudioLoader,
    cam: *const camera.OrbitCamera,
    text: StudioText,
    win_w: u32,
    win_h: u32,
    ffmpeg_candidates: []const ffmpeg_locator.Candidate,
) StudioExportExit {
    return exportFromStudioModalFitted(vk, presenter, io, gpa, req, overlay, ctrl, loader, cam, null, text, win_w, win_h, ffmpeg_candidates, false);
}

/// `exportFromStudioModal` for a screen camera last fitted at `fit_aspect`
/// (`StudioHost.fit_aspect`): the export's distance is multiplied by
/// `studioExportFitFactor` (011 `T087`・`T090`, plan Design 1.1).
fn exportFromStudioModalFitted(
    vk: *VkContext,
    presenter: *ProgressPresenter,
    io: std.Io,
    gpa: std.mem.Allocator,
    req: studio_overlay.ExportRequest,
    overlay: *studio_overlay.StudioOverlay,
    ctrl: *StudioCtrl,
    loader: *StudioLoader,
    cam: *const camera.OrbitCamera,
    fit_aspect: ?f32,
    text: StudioText,
    win_w: u32,
    win_h: u32,
    ffmpeg_candidates: []const ffmpeg_locator.Candidate,
    /// `StudioWindowOptions.ffmpeg_path_missing`, for the 「探した場所」 of the prompt.
    ffmpeg_path_missing: bool,
) StudioExportExit {
    const format = req.settings.format;
    const desired_path = video_exporter.buildOutputPathAlloc(gpa, req.dir, req.file_name, format) catch |err| {
        reportExportFailure(overlay, text, "出力先のパスを作れません: {s}", .{@errorName(err)});
        return .{};
    };
    defer gpa.free(desired_path);
    // GUI exports never overwrite silently: an existing name gets `_001`.. (`FR-009`).
    const output_path = video_exporter.resolveNonClobberPathAlloc(io, gpa, desired_path) catch |err| {
        reportExportFailure(overlay, text, "出力先のファイル名を決められません: {s}", .{@errorName(err)});
        return .{};
    };
    defer gpa.free(output_path);

    loader.mutex.lockUncancelable(io);
    defer loader.mutex.unlock(io);
    const seq_ptr = loader.primarySeq() orelse {
        reportExportFailure(overlay, text, "データが読み込まれていません", .{});
        return .{};
    };
    const lm = &loader.layers;
    const multi_layer = lm.layerCount() >= 2;

    const pb = ctrl.playbackSnapshot();
    // The time axis of the screen on every layer, by name; `pb.time_axis_id`
    // is a candidate, not an axis of layer 0 (`013` FR-032).
    loader.applyTimeAxisLocked(pb.time_axis_id);
    const sc = ctrl.debugState().latest_req.slice;
    // The shared timeline (`globalTotalSteps()` with two or more layers), the
    // same count the modal shows.
    const steps = if (multi_layer) lm.globalTotalSteps() else seq_ptr.stepCount();
    // Decided once, under `loader.mutex` (`data-model.md` 1.3).
    const plan = studio_overlay.resolveGuiExport(req.settings, steps, win_w, win_h);
    const fps_u32: u32 = @intFromFloat(@round(std.math.clamp(pb.fps, 1.0, 120.0)));
    // Filled by the export, from its writer thread too; read only after
    // `exportMedia` returned, which joins that thread (`data-model.md` 3.2).
    var failure: video_exporter.WriteFailure = .{};
    const base_cfg = video_exporter.ExportConfig{
        .width = plan.width,
        .height = plan.height,
        .fps = fps_u32,
        .frame_count = plan.frame_count,
        .mode = plan.mode,
        // A slice sweep draws the slice during the export even when it is OFF
        // on the screen; the screen's slice itself is not changed.
        .slice_enabled = sc.enabled,
        .slice_axis = sc.axis,
        .slice_pos = sc.normalized_pos,
        .step = pb.current_step,
        .show_hud = true,
        // The latest selection, even if the worker has not rendered it yet.
        .active_scalar_idx = pb.active_scalar_idx,
        .time_axis_id = seq_ptr.activeTimeAxis(),
        .ffmpeg_candidates = ffmpeg_candidates,
    };
    var cfg = req.settings.applyTo(base_cfg);
    // `012` FR-002: never switch to a PNG sequence silently; a failure asks.
    cfg.ffmpeg_fallback = .fail;
    // Use the layered comparison export path whenever multiple layers are present
    // or the single layer uses non-default comparison appearance (opacity / tint / offset).
    cfg.layers = if (multi_layer or hasCustomLayerComparison(lm)) lm else null;
    cfg.progress = presenter.hook();
    cfg.failure = &failure;
    // The screen's distance carries k(fit_aspect); the export's size wants
    // k(its aspect) (FR-032, plan Design 1.1).
    var export_cam = cam.*;
    export_cam.distance *= studioExportFitFactorSplit(plan.width, plan.height, lm.comparison.layout == .side_by_side, lm.visibleLayerCount(), lm.comparison.pane_split, fit_aspect, cam.fov_y_rad);
    const exported = video_exporter.exportMedia(
        io,
        gpa,
        seq_ptr,
        vk,
        overlay,
        output_path,
        cfg,
        export_cam,
    );
    // Success shows 「total / total」 before the completion modal (SC-008-1).
    if (exported) |r| presenter.finish(r.frames_written) else |_| {}
    // Clicks and keys still queued must not reach the result modal (`noStaleInputInv`).
    var exit: StudioExportExit = .{ .close_requested = presenter.leave() };
    var res = exported catch |err| {
        // `012` FR-004: ffmpeg failed (or vanished since the check): ask
        // whether to write a PNG sequence instead.
        const fallback_reason: ?video_exporter.FallbackReason = switch (err) {
            error.FfmpegFailed => .ffmpeg_failed,
            error.FfmpegNotFound => .ffmpeg_not_found,
            error.FfmpegEncoderUnavailable => .encoder_unavailable,
            else => null,
        };
        if (fallback_reason) |reason| {
            if (studioFallbackPromptAfter(io, gpa, reason, req.settings, ffmpeg_candidates, ffmpeg_path_missing)) |prompt| {
                overlay.showExportFallbackPrompt(prompt);
                exit.fallback_prompt = true;
                return exit;
            }
        }
        var reason_buf: [video_exporter.write_failure_buf_len]u8 = undefined;
        if (video_exporter.formatWriteFailure(&reason_buf, err, &failure)) |reason| {
            overlay.finishExportFailed(reason) catch text.toast("{s}", .{reason});
        } else {
            reportExportFailure(overlay, text, "書き出しに失敗しました: {s}", .{@errorName(err)});
        }
        return exit;
    };
    defer res.deinit(gpa);

    if (overlay.exportStatePath()) |state_path| {
        video_exporter.saveLastExportDir(io, state_path, video_exporter.exportDirOf(res.saved_full_path)) catch {};
    }
    // The completion modal carries the result; no banner or toast on top of it.
    overlay.finishExportCompletedWithReason(res.saved_full_path, res.fallback_reason) catch {
        text.toast("保存しました: {s}", .{res.saved_full_path});
        return exit;
    };
    overlay.setExportResultFfmpeg(res.ffmpeg) catch |err|
        std.log.warn("export: the completion modal has no ffmpeg line: {s}", .{@errorName(err)});
    // Empty when within the limit, so no warning is left from an earlier export.
    var warning_buf: [video_exporter.svg_over_limit_buf_len]u8 = undefined;
    const warning = if (res.svg_over_limit) |info| video_exporter.formatSvgOverLimit(&warning_buf, info) else "";
    overlay.setExportResultWarning(warning) catch |err|
        std.log.warn("export: the completion modal has no SVG warning: {s}", .{@errorName(err)});
    text.clearToast();
    return exit;
}

/// Right-HUD fields that follow the focused layer (`FR-008`).
const StudioHudFields = struct {
    dataset_label: []const u8,
    vertex_count: usize,
    cell_count: usize,
    step_time: f64,
    /// `step_time` is a widened f32 (`LayerStats.step_time_float32`, 013 FR-025).
    step_time_float32: bool = false,
    /// The layer has no time axis of the chosen name (`LayerStats.step_time_missing`, `013` FR-032).
    step_time_missing: bool = false,
};

/// HUD fields of the active row of `rows` when two or more layers are loaded,
/// so focusing another layer updates them at once; `primary` (layer 0's label
/// and the latest worker statistics) otherwise. `rows` names are copies, so the
/// label stays valid for the whole event batch.
fn activeLayerHudFields(
    rows: []const studio_overlay.LayerRowView,
    layer_count: usize,
    primary: StudioHudFields,
) StudioHudFields {
    if (layer_count < 2) return primary;
    for (rows) |row| {
        if (!row.active) continue;
        return .{
            .dataset_label = row.name,
            .vertex_count = row.stats.vertex_count,
            .cell_count = row.stats.cell_count,
            .step_time = row.stats.step_time,
            .step_time_float32 = row.stats.step_time_float32,
            .step_time_missing = row.stats.step_time_missing,
        };
    }
    return primary;
}

/// Colorbar range shown in the right HUD: follows `lm.comparison.color_scale`
/// (`global_unified` across visible layers, or `per_layer` for the active layer).
fn activeLayerScalarRange(vk: *const VkContext, lm: *const layer_manager.LayerManager) soa.ScalarRange {
    if (lm.comparison.color_scale == .global_unified) {
        if (lm.unifiedVisibleScalarRange()) |u| return layer_manager.safeScalarRange(u);
    }
    const i = lm.active_layer_index;
    if (i < lm.layerCount() and i < vk.layer_slots.items.len) {
        return vk.layer_slots.items[i].scalar_range;
    }
    return vk.primaryScalarRange();
}

/// Applies live `LayerAppearance` and effective scalar ranges from `lm` to all GPU slots
/// (`layer_sync.qnt` live-appearance & `unifiedColorScaleInv` rules).
fn nudgeLayerOffsetAxis(
    io: std.Io,
    ctrl: *StudioCtrl,
    loader: *StudioLoader,
    vk: *VkContext,
    layer_id: u32,
    axis: u2,
    dir: i8,
) void {
    const slice_on = ctrl.latestParams().slice.enabled;
    {
        loader.mutex.lockUncancelable(io);
        defer loader.mutex.unlock(io);
        const lm = &loader.layers;
        const index = lm.findIndexById(layer_id) orelse return;
        const bbox = lm.layers.items[index].raw_bbox;
        const span = if (bbox.isValid()) @max(bbox.diagonal() * 0.25, 0.1) else 0.5;
        const delta = @as(f32, @floatFromInt(dir)) * span;
        lm.nudgeOffsetAxis(index, axis, delta) catch {};
        syncLiveSlotAppearances(vk, lm);
    }
    if (slice_on) {
        _ = ctrl.userUpdateViewportParams(ctrl.latestParams());
    }
}

fn syncLiveSlotAppearances(vk: *VkContext, lm: *const layer_manager.LayerManager) void {
    const unified = if (lm.comparison.color_scale == .global_unified)
        lm.unifiedVisibleScalarRange()
    else
        null;
    const n = @min(lm.layerCount(), vk.slotCount());
    for (0..n) |i| {
        const layer = &lm.layers.items[i];
        vk.setSlotAppearance(i, layer.appearance) catch {};
        const eff: ?soa.ScalarRange = if (unified) |u|
            layer_manager.safeScalarRange(u)
        else
            null;
        vk.setSlotEffectiveScalarRange(i, eff) catch {};
    }
}

fn hasCustomLayerComparison(lm: *const layer_manager.LayerManager) bool {
    if (lm.comparison.layout != .overlay) return true;
    for (lm.layers.items) |*l| {
        const a = l.appearance;
        if (a.isTranslucent() or a.color_mode != .scalar_colormap) return true;
        if (@abs(a.offset[0]) > 1e-6 or @abs(a.offset[1]) > 1e-6 or @abs(a.offset[2]) > 1e-6) return true;
    }
    return false;
}

/// Coloring scalar shown in the variable card: the active extra layer's own
/// choice, or the controller's (`primary_idx`) for layer 0.
fn activeLayerScalarIdx(lm: *const layer_manager.LayerManager, primary_idx: ?usize) ?usize {
    const i = lm.active_layer_index;
    if (i > 0 and i < lm.layerCount()) return lm.layers.items[i].active_scalar_idx;
    return primary_idx;
}

fn formatToast(buf: *[160]u8, comptime fmt: []const u8, args: anytype) usize {
    const formatted = std.fmt.bufPrint(buf, fmt, args) catch |err| switch (err) {
        error.NoSpaceLeft => return buf.len,
    };
    return formatted.len;
}

/// Decodes the first local filesystem path from an XDnD `text/uri-list` or `STRING` payload,
/// stripping `file://` / `file://localhost` and percent-decoding `%XX` sequences.
pub fn decodeFileUriAlloc(gpa: std.mem.Allocator, raw: []const u8) !?[]u8 {
    var line_it = std.mem.tokenizeAny(u8, raw, "\r\n");
    var candidate: ?[]const u8 = null;
    while (line_it.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \t\x00");
        if (trimmed.len == 0 or trimmed[0] == '#') continue;
        candidate = trimmed;
        break;
    }
    const line = candidate orelse return null;

    var path_part = line;
    if (std.mem.startsWith(u8, path_part, "file://localhost/")) {
        path_part = path_part["file://localhost".len..];
    } else if (std.mem.startsWith(u8, path_part, "file:///")) {
        path_part = path_part["file://".len..];
    } else if (std.mem.startsWith(u8, path_part, "file://")) {
        path_part = path_part["file://".len..];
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

test "VkContext offscreen triangle cube render on llvmpipe with validation" {
    const gpa = std.testing.allocator;
    _ = &VkContext.runXcbWindow;
    _ = &runStudioWindow;

    var ctx = try VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = true,
        .prefer_software = true,
        .width = 160,
        .height = 120,
    });
    defer ctx.deinit();

    try std.testing.expectEqual(@as(usize, 128), @sizeOf(PushConstants));
    try std.testing.expect(ctx.deviceName().len > 0);

    var mesh = soa.SoaMesh.empty;
    defer mesh.deinit(gpa);

    // Unit cube [-1, 1]^3 with scalar values varying across vertices.
    try mesh.appendVertex(gpa, .{ .x = -1, .y = -1, .z = -1, .scalar = 0.0 });
    try mesh.appendVertex(gpa, .{ .x = 1, .y = -1, .z = -1, .scalar = 1.0 });
    try mesh.appendVertex(gpa, .{ .x = 1, .y = 1, .z = -1, .scalar = 2.0 });
    try mesh.appendVertex(gpa, .{ .x = -1, .y = 1, .z = -1, .scalar = 3.0 });
    try mesh.appendVertex(gpa, .{ .x = -1, .y = -1, .z = 1, .scalar = 4.0 });
    try mesh.appendVertex(gpa, .{ .x = 1, .y = -1, .z = 1, .scalar = 5.0 });
    try mesh.appendVertex(gpa, .{ .x = 1, .y = 1, .z = 1, .scalar = 6.0 });
    try mesh.appendVertex(gpa, .{ .x = -1, .y = 1, .z = 1, .scalar = 7.0 });
    try mesh.appendCell(gpa, .hexahedron, &.{ 0, 1, 2, 3, 4, 5, 6, 7 });

    try ctx.uploadSoaMesh(gpa, &mesh);

    const frame1 = try ctx.renderOffscreenFrame(gpa, .{});
    defer gpa.free(frame1);
    try std.testing.expectEqual(@as(usize, 160 * 120 * 4), frame1.len);
    const lit1 = countNonBackgroundPixels(frame1);
    try std.testing.expect(lit1 > 50);

    const frame2 = try ctx.renderOffscreenFrame(gpa, .{
        .camera = .{ .yaw_rad = 1.4, .pitch_rad = 0.7, .zoom = 1.2 },
        .slice_plane = .{ 1.0, 0.0, 0.0, 0.0 },
        .slice_enabled = true,
    });
    defer gpa.free(frame2);
    const lit2 = countNonBackgroundPixels(frame2);
    try std.testing.expect(lit2 > 20);
    try std.testing.expect(!std.mem.eql(u8, frame1, frame2));

    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

test "VkContext.writePpm returns the error under WriteFailed, so a PPM export names a full disk (009 SC-009-6, FR-009)" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    // `/dev/full` takes the open and fails every write with ENOSPC.
    _ = std.Io.Dir.cwd().statFile(io, "/dev/full", .{}) catch return error.SkipZigTest;
    const rgba: [64 * 64 * 4]u8 = @splat(0x80);
    try std.testing.expectError(error.NoSpaceLeft, VkContext.writePpm(io, "/dev/full", &rgba, 64, 64));

    // Through `exportMedia`: recorded, and turned into the FR-009 sentence.
    var ctx = try VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = true,
        .prefer_software = true,
        .width = 64,
        .height = 64,
    });
    defer ctx.deinit();
    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, default_font_bytes, 512);
    defer overlay.deinit();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    const cube = try std.fs.path.join(gpa, &.{ root, "cube.vtk" });
    defer gpa.free(cube);
    try testWriteGuiCubeStep(io, gpa, cube, 0);
    var seq = try dataset_sequence.DatasetSequence.open(io, gpa, cube);
    defer seq.deinit();
    var failure: video_exporter.WriteFailure = .{};
    const result = video_exporter.exportMedia(io, gpa, &seq, &ctx, &overlay, "/dev/full", .{
        .width = 64,
        .height = 64,
        .format = .ppm,
        .failure = &failure,
    }, null);
    if (result) |r| {
        var res = r;
        res.deinit(gpa);
        return error.TestExpectedError;
    } else |err| {
        var buf: [video_exporter.write_failure_buf_len]u8 = undefined;
        const sentence = video_exporter.formatWriteFailure(&buf, err, &failure) orelse {
            std.debug.print("no sentence for {t} (recorded={}, err_name={s})\n", .{ err, failure.recorded, failure.err_name });
            return error.TestExpectedSentence;
        };
        try std.testing.expectEqualStrings("ディスクの空きが足りません: /dev/full（NoSpaceLeft）", sentence);
    }
    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

test "VkContext.uploadUiOverlay renders 2D HUD quad with R8_UNORM atlas and zero validation errors" {
    const gpa = std.testing.allocator;

    var ctx = try VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = true,
        .prefer_software = true,
        .width = 128,
        .height = 96,
    });
    defer ctx.deinit();

    var atlas = try glyph_atlas.GlyphAtlas.init(gpa, default_font_bytes, 256);
    defer atlas.deinit();

    // Solid white texel at (0.5/256, 0.5/256)
    const white_uv: f32 = 0.5 / 256.0;
    const verts = [_]studio_overlay.UiVertex{
        .{ .pos_px = .{ 8, 8 }, .uv = .{ -1, -1 }, .color = .{ 0.2, 0.8, 0.9, 1.0 }, .params = .{ 24, 16, 4, 0.0 } },
        .{ .pos_px = .{ 56, 8 }, .uv = .{ 1, -1 }, .color = .{ 0.2, 0.8, 0.9, 1.0 }, .params = .{ 24, 16, 4, 0.0 } },
        .{ .pos_px = .{ 56, 40 }, .uv = .{ 1, 1 }, .color = .{ 0.2, 0.8, 0.9, 1.0 }, .params = .{ 24, 16, 4, 0.0 } },
        .{ .pos_px = .{ 8, 8 }, .uv = .{ -1, -1 }, .color = .{ 0.2, 0.8, 0.9, 1.0 }, .params = .{ 24, 16, 4, 0.0 } },
        .{ .pos_px = .{ 56, 40 }, .uv = .{ 1, 1 }, .color = .{ 0.2, 0.8, 0.9, 1.0 }, .params = .{ 24, 16, 4, 0.0 } },
        .{ .pos_px = .{ 8, 40 }, .uv = .{ -1, 1 }, .color = .{ 0.2, 0.8, 0.9, 1.0 }, .params = .{ 24, 16, 4, 0.0 } },
        .{ .pos_px = .{ 70, 10 }, .uv = .{ white_uv, white_uv }, .color = .{ 1.0, 1.0, 1.0, 1.0 }, .params = .{ 0, 0, 0, 1.0 } },
        .{ .pos_px = .{ 90, 10 }, .uv = .{ white_uv, white_uv }, .color = .{ 1.0, 1.0, 1.0, 1.0 }, .params = .{ 0, 0, 0, 1.0 } },
        .{ .pos_px = .{ 90, 30 }, .uv = .{ white_uv, white_uv }, .color = .{ 1.0, 1.0, 1.0, 1.0 }, .params = .{ 0, 0, 0, 1.0 } },
    };

    try ctx.uploadUiOverlay(&atlas, &verts);
    try std.testing.expect(!atlas.dirty);

    const frame = try ctx.renderOffscreenFrame(gpa, .{});
    defer gpa.free(frame);
    try std.testing.expect(countNonBackgroundPixels(frame) > 100);

    try ctx.uploadUiOverlay(null, &.{});
    const cleared = try ctx.renderOffscreenFrame(gpa, .{});
    defer gpa.free(cleared);
    try std.testing.expectEqual(@as(usize, 0), countNonBackgroundPixels(cleared));
    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

test "pendingExportStep runs the export only after the progress card was presented" {
    // `layer_sync.qnt` `exportProgressFlushInv`.
    try std.testing.expectEqual(PendingExportStep.wait, pendingExportStep(.exporting_progress, false, false));
    try std.testing.expectEqual(PendingExportStep.wait, pendingExportStep(.exporting_progress, false, true));
    try std.testing.expectEqual(PendingExportStep.wait, pendingExportStep(.exporting_progress, true, false));
    try std.testing.expectEqual(PendingExportStep.run, pendingExportStep(.exporting_progress, true, true));
    // Left the progress phase without exporting: the request is dropped, never run.
    try std.testing.expectEqual(PendingExportStep.drop, pendingExportStep(.closed, true, true));
    try std.testing.expectEqual(PendingExportStep.drop, pendingExportStep(.configuring, false, true));
    try std.testing.expectEqual(PendingExportStep.drop, pendingExportStep(.completed, true, true));
    try std.testing.expectEqual(PendingExportStep.drop, pendingExportStep(.failed, true, true));
}

test "progressRedrawDue redraws at most every 1/30 s and never on a clock that went back (FR-004)" {
    try std.testing.expectEqual(@as(i128, 33_333_334), min_redraw_interval_ns);
    // Nothing drawn yet: due at any time.
    try std.testing.expect(progressRedrawDue(null, 0));
    try std.testing.expect(progressRedrawDue(null, -5));
    const last: i128 = 1_000_000_000;
    try std.testing.expect(!progressRedrawDue(last, last));
    try std.testing.expect(!progressRedrawDue(last, last + 33_333_333));
    try std.testing.expect(progressRedrawDue(last, last + 33_333_334));
    try std.testing.expect(progressRedrawDue(last, last + 500_000_000));
    // The clock went backwards.
    try std.testing.expect(!progressRedrawDue(last, last - 1));
    try std.testing.expect(!progressRedrawDue(last, last - 33_333_334));
}

test "exportEventAction keeps only close and resize during an export (contracts/export-progress.md 3)" {
    const Case = struct { ev: window.InputEvent, want: ExportEventAction };
    const cases = [_]Case{
        .{ .ev = .{ .pointer_move = .{ .x = 1, .y = 2 } }, .want = .discard },
        .{ .ev = .{ .pointer_down = .{ .x = 1, .y = 2, .button = .left } }, .want = .discard },
        .{ .ev = .{ .pointer_up = .{ .x = 1, .y = 2, .button = .left } }, .want = .discard },
        .{ .ev = .{ .wheel = .{ .delta_y = 1 } }, .want = .discard },
        .{ .ev = .{ .file_drop = .{ .path = "a.vtk" } }, .want = .discard },
        .{ .ev = .{ .file_drop_batch = .{ .paths = &.{ "a.vtk", "b.vtk" } } }, .want = .discard },
        .{ .ev = .{ .resize = .{ .w = 640, .h = 480 } }, .want = .resize },
        .{ .ev = .close_requested, .want = .remember_close },
        .{ .ev = .{ .key_down = .{ .key = .escape } }, .want = .discard },
        .{ .ev = .{ .key_up = .{ .key = .enter } }, .want = .discard },
    };
    // Every `InputEvent` variant is listed once.
    try std.testing.expectEqual(@typeInfo(window.InputEvent).@"union".field_names.len, cases.len);
    var seen = std.EnumSet(std.meta.Tag(window.InputEvent)).empty;
    for (cases) |case| {
        seen.insert(std.meta.activeTag(case.ev));
        try std.testing.expectEqual(case.want, exportEventAction(case.ev));
    }
    try std.testing.expectEqual(cases.len, seen.count());
}

test "IoProgressClock reads the awake clock and sleep_ns waits" {
    var real: IoProgressClock = .{ .io = std.testing.io };
    const clk = real.clock();
    const t0 = clk.now_ns(clk.ctx);
    clk.sleep_ns(clk.ctx, 2_000_000);
    const t1 = clk.now_ns(clk.ctx);
    try std.testing.expect(t1 >= t0 + 2_000_000);
}

/// Test `ProgressClock`: every `now_ns` read moves the time by `step_ns`;
/// `sleep_ns` moves it by the requested amount without waiting.
const TestProgressClock = struct {
    now: i128 = 1_000_000_000,
    step_ns: i128,
    sleeps: u32 = 0,
    /// Sum of every `sleep_ns` request.
    slept_ns: u64 = 0,

    fn clock(self: *TestProgressClock) ProgressClock {
        return .{ .ctx = self, .now_ns = nowNs, .sleep_ns = sleepNs };
    }

    fn nowNs(ctx: *anyopaque) i128 {
        const self: *TestProgressClock = @ptrCast(@alignCast(ctx));
        const t = self.now;
        self.now += self.step_ns;
        return t;
    }

    fn sleepNs(ctx: *anyopaque, ns: u64) void {
        const self: *TestProgressClock = @ptrCast(@alignCast(ctx));
        self.sleeps += 1;
        self.slept_ns += ns;
        self.now += ns;
    }
};

/// Records what a `ProgressPresenter` draws, and replays scripted window
/// events through `exportEventAction` (a test environment has no window).
const TestProgressScreen = struct {
    gpa: std.mem.Allocator,
    clock: *TestProgressClock,
    views: std.ArrayList(studio_overlay.ExportProgressView) = .empty,
    /// Clock time of each draw.
    times: std.ArrayList(i128) = .empty,
    /// One batch of events per `drain` call; later calls get nothing.
    event_batches: []const []const window.InputEvent = &.{},
    drains: usize = 0,
    discarded: usize = 0,
    out_of_memory: bool = false,
    /// `false`: every draw misses the screen, like a minimized window or
    /// `error.OutOfDate` (`GuiProgressTarget.drawCard` clears `last_drawn`).
    shown: bool = true,
    /// The draw call with this number (1-based) fails, like a swapchain that
    /// cannot be rebuilt: nothing is recorded and drawing stops.
    fail_at_draw: ?usize = null,
    draw_calls: usize = 0,
    /// `d` per `drain` and `w` per recorded draw, in call order.
    calls: std.ArrayList(u8) = .empty,

    fn deinit(self: *TestProgressScreen) void {
        self.views.deinit(self.gpa);
        self.times.deinit(self.gpa);
        self.calls.deinit(self.gpa);
    }

    fn presenter(self: *TestProgressScreen) ProgressPresenter {
        return .{ .clock = self.clock.clock(), .draw = draw, .drain = drain, .ctx = self };
    }

    fn draw(p: *ProgressPresenter, view: studio_overlay.ExportProgressView) void {
        const self: *TestProgressScreen = @ptrCast(@alignCast(p.ctx));
        self.draw_calls += 1;
        if (self.fail_at_draw == self.draw_calls) {
            p.drawing_disabled = true;
            p.last_drawn = null;
            return;
        }
        if (!self.shown) p.last_drawn = null;
        self.calls.append(self.gpa, 'w') catch {
            self.out_of_memory = true;
        };
        self.views.append(self.gpa, view) catch {
            self.out_of_memory = true;
        };
        self.times.append(self.gpa, self.clock.now) catch {
            self.out_of_memory = true;
        };
    }

    fn drain(p: *ProgressPresenter) ExportEventDrain {
        const self: *TestProgressScreen = @ptrCast(@alignCast(p.ctx));
        var out: ExportEventDrain = .{};
        if (self.drains < self.event_batches.len) {
            for (self.event_batches[self.drains]) |ev| {
                if (!out.add(ev)) self.discarded += 1;
            }
        }
        self.drains += 1;
        self.calls.append(self.gpa, 'd') catch {
            self.out_of_memory = true;
        };
        return out;
    }
};

fn testProgress(done: u32, total: u32, stage: video_exporter.ExportStage) video_exporter.ExportProgress {
    return .{ .frames_done = done, .frames_total = total, .stage = stage };
}

test "ProgressPresenter redraws at most every 1/30 s and ends on total / total (FR-004, SC-008-1)" {
    const gpa = std.testing.allocator;
    // 10 ms per clock read: a redraw is due on every 4th report.
    var clk: TestProgressClock = .{ .step_ns = 10_000_000 };
    var screen: TestProgressScreen = .{ .gpa = gpa, .clock = &clk };
    defer screen.deinit();
    var p = screen.presenter();
    const hook = p.hook();

    const total: u32 = 12;
    hook.func(hook.ctx, testProgress(0, total, .frames));
    var k: u32 = 1;
    while (k < total) : (k += 1) hook.func(hook.ctx, testProgress(k, total, .frames));
    try std.testing.expect(!screen.out_of_memory);
    // The first report is drawn at once (nothing drawn yet).
    try std.testing.expect(screen.views.items.len >= 2);
    try std.testing.expectEqual(@as(u32, 0), screen.views.items[0].frames_done);
    // Fewer draws than reports, never closer than 1/30 s.
    try std.testing.expect(screen.views.items.len < total);
    for (screen.times.items[1..], screen.times.items[0 .. screen.times.items.len - 1]) |t, prev| {
        try std.testing.expect(t - prev >= min_redraw_interval_ns);
    }
    for (screen.views.items) |v| try std.testing.expectEqual(total, v.frames_total);

    // The last report arrives too soon to be drawn; `finish` waits on the clock
    // (no real sleep) and draws total / total once.
    const draws_before = screen.views.items.len;
    p.last_redraw_ns = clk.now;
    hook.func(hook.ctx, testProgress(total, total, .finishing));
    try std.testing.expectEqual(draws_before, screen.views.items.len);
    p.finish(total);
    try std.testing.expectEqual(@as(u32, 1), clk.sleeps);
    try std.testing.expectEqual(draws_before + 1, screen.views.items.len);
    const last = screen.views.items[screen.views.items.len - 1];
    try std.testing.expectEqual(total, last.frames_done);
    try std.testing.expectEqual(video_exporter.ExportStage.finishing, last.stage);

    // Already drawn: `finish` neither waits nor draws again.
    p.finish(total);
    try std.testing.expectEqual(@as(u32, 1), clk.sleeps);
    try std.testing.expectEqual(draws_before + 1, screen.views.items.len);
}

test "ProgressPresenter drops input, remembers close, and drains once more on leave (noStaleInputInv, closeDeferredInv)" {
    const gpa = std.testing.allocator;
    var clk: TestProgressClock = .{ .step_ns = 40_000_000 };
    const batches = [_][]const window.InputEvent{
        &.{
            .{ .pointer_down = .{ .x = 10, .y = 10, .button = .left } },
            .{ .key_down = .{ .key = .escape } },
            .{ .wheel = .{ .delta_y = 1 } },
            .{ .file_drop = .{ .path = "late.vtk" } },
            .close_requested,
        },
        &.{.{ .resize = .{ .w = 800, .h = 600 } }},
        // Still in the OS queue when the export returns.
        &.{
            .{ .pointer_up = .{ .x = 10, .y = 10, .button = .left } },
            .{ .key_up = .{ .key = .escape } },
        },
    };
    var screen: TestProgressScreen = .{ .gpa = gpa, .clock = &clk, .event_batches = &batches };
    defer screen.deinit();
    var p = screen.presenter();
    const hook = p.hook();

    hook.func(hook.ctx, testProgress(0, 2, .frames));
    try std.testing.expect(p.close_requested);
    hook.func(hook.ctx, testProgress(1, 2, .frames));
    try std.testing.expectEqual(@as(usize, 2), screen.drains);
    // The export goes on after the close request.
    hook.func(hook.ctx, testProgress(2, 2, .finishing));
    try std.testing.expect(p.leave());
    try std.testing.expectEqual(@as(usize, 4), screen.drains);
    // Clicks, keys, wheel, and drops were all dropped, including the late ones.
    try std.testing.expectEqual(@as(usize, 6), screen.discarded);
}

test "ExportEventDrain.add folds every event the way exportEventAction says" {
    var out: ExportEventDrain = .{};
    try std.testing.expect(!out.add(.{ .pointer_down = .{ .x = 1, .y = 2, .button = .left } }));
    try std.testing.expect(!out.add(.{ .key_down = .{ .key = .escape } }));
    try std.testing.expect(!out.close_requested and !out.resized);
    try std.testing.expect(out.add(.{ .resize = .{ .w = 640, .h = 480 } }));
    try std.testing.expect(out.resized and !out.close_requested);
    try std.testing.expect(out.add(.close_requested));
    try std.testing.expect(out.close_requested);
}

test "ProgressPresenter after drawing is disabled: keeps draining, stops drawing, finish returns at once" {
    const gpa = std.testing.allocator;
    var clk: TestProgressClock = .{ .step_ns = 40_000_000 };
    const batches = [_][]const window.InputEvent{
        &.{},
        &.{.close_requested},
    };
    // The 3rd draw fails (the swapchain cannot be rebuilt).
    var screen: TestProgressScreen = .{ .gpa = gpa, .clock = &clk, .event_batches = &batches, .fail_at_draw = 3 };
    defer screen.deinit();
    var p = screen.presenter();
    const hook = p.hook();

    const total: u32 = 6;
    var k: u32 = 0;
    while (k < total) : (k += 1) hook.func(hook.ctx, testProgress(k, total, .frames));
    hook.func(hook.ctx, testProgress(total, total, .finishing));
    try std.testing.expect(!screen.out_of_memory);
    try std.testing.expect(p.drawing_disabled);
    // Two cards reached the screen; every report still drained the window.
    try std.testing.expectEqual(@as(usize, 2), screen.views.items.len);
    try std.testing.expectEqual(@as(usize, 3), screen.draw_calls);
    try std.testing.expectEqual(@as(usize, total + 1), screen.drains);
    // `finish` neither waits nor draws.
    p.finish(total);
    try std.testing.expectEqual(@as(u32, 0), clk.sleeps);
    try std.testing.expectEqual(@as(usize, 3), screen.draw_calls);
    // The close requested before drawing stopped is still returned.
    try std.testing.expect(p.leave());
    try std.testing.expectEqual(@as(usize, total + 2), screen.drains);
}

test "ProgressPresenter.finish draws total / total again when the last redraw missed the screen (contract 2.5)" {
    const gpa = std.testing.allocator;
    var clk: TestProgressClock = .{ .step_ns = 40_000_000 };
    var screen: TestProgressScreen = .{ .gpa = gpa, .clock = &clk };
    defer screen.deinit();
    var p = screen.presenter();
    const hook = p.hook();

    const total: u32 = 4;
    var k: u32 = 0;
    while (k < total) : (k += 1) hook.func(hook.ctx, testProgress(k, total, .frames));
    // The 「total / total」 redraw misses the screen (resize, `error.OutOfDate`).
    screen.shown = false;
    hook.func(hook.ctx, testProgress(total, total, .finishing));
    try std.testing.expect(p.last_drawn == null);
    const draws_before = screen.views.items.len;
    // The window is back: `finish` waits out the interval and draws once more.
    screen.shown = true;
    p.last_redraw_ns = clk.now;
    p.finish(total);
    try std.testing.expectEqual(@as(u32, 1), clk.sleeps);
    try std.testing.expectEqual(draws_before + 1, screen.views.items.len);
    const last = screen.views.items[screen.views.items.len - 1];
    try std.testing.expectEqual(total, last.frames_done);
    try std.testing.expectEqual(video_exporter.ExportStage.finishing, last.stage);
    try std.testing.expect(p.last_drawn != null);
}

test "ProgressPresenter.finish while minimized waits at most 1/30 s and tries one draw" {
    const gpa = std.testing.allocator;
    var clk: TestProgressClock = .{ .step_ns = 1_000_000 };
    var screen: TestProgressScreen = .{ .gpa = gpa, .clock = &clk, .shown = false };
    defer screen.deinit();
    var p = screen.presenter();
    const hook = p.hook();

    const total: u32 = 3;
    var k: u32 = 0;
    while (k <= total) : (k += 1) hook.func(hook.ctx, testProgress(k, total, if (k == total) .finishing else .frames));
    const tries_before = screen.views.items.len;
    p.finish(total);
    try std.testing.expectEqual(@as(u32, 1), clk.sleeps);
    try std.testing.expect(clk.slept_ns > 0);
    try std.testing.expect(clk.slept_ns <= @as(u64, @intCast(min_redraw_interval_ns)));
    try std.testing.expectEqual(tries_before + 1, screen.views.items.len);
    try std.testing.expect(p.last_drawn == null);
}

test "applyUiScaleChange switches the glyph atlas side only when the clamped scale changes (FR-007, T033)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, default_font_bytes, ui_scale.atlasDim(1.0));
    defer overlay.deinit();
    const atlas = overlay.atlasPtr();
    var cur: f32 = 1.0;

    try std.testing.expect(!applyUiScaleChange(&overlay, &cur, 1.0));
    // Below the range: clamped to 1.0, nothing changes.
    try std.testing.expect(!applyUiScaleChange(&overlay, &cur, 0.5));
    try std.testing.expectEqual(@as(u32, 1024), atlas.width);

    const gen = atlas.generation;
    try std.testing.expect(applyUiScaleChange(&overlay, &cur, 2.5));
    try std.testing.expectEqual(@as(f32, 2.5), cur);
    try std.testing.expectEqual(@as(u32, 2048), atlas.width);
    try std.testing.expectEqual(@as(u32, 2048), atlas.height);
    try std.testing.expectEqual(gen + 1, atlas.generation);

    try std.testing.expect(!applyUiScaleChange(&overlay, &cur, 2.5));
    try std.testing.expectEqual(gen + 1, atlas.generation);

    try std.testing.expect(applyUiScaleChange(&overlay, &cur, 1.5));
    try std.testing.expectEqual(@as(f32, 1.5), cur);
    try std.testing.expectEqual(@as(u32, 1024), atlas.width);
    try std.testing.expectEqual(gen + 2, atlas.generation);

    // NaN becomes 1.0: a new scale, but the side stays 1024.
    try std.testing.expect(applyUiScaleChange(&overlay, &cur, std.math.nan(f32)));
    try std.testing.expectEqual(@as(f32, 1.0), cur);
    try std.testing.expectEqual(@as(u32, 1024), atlas.width);
    try std.testing.expectEqual(gen + 2, atlas.generation);
}

test "exportFromStudioModal: finish on success only, leave after every export, close request returned (T021, closeDeferredInv)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    try testWriteTriangleVtk(io, tmp.dir, "a.vtk", 0.0, "pressure");
    // Step 2 of the failing series cannot be read, so its frame fails to render.
    try tmp.dir.writeFile(io, .{ .sub_path = "broken.vtk", .data = "not a vtk file\n" });
    const a_path = try std.fs.path.join(gpa, &.{ root, "a.vtk" });
    defer gpa.free(a_path);
    const broken_path = try std.fs.path.join(gpa, &.{ root, "broken.vtk" });
    defer gpa.free(broken_path);

    var ctx = try VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = true,
        .prefer_software = true,
        .width = 64,
        .height = 64,
    });
    defer ctx.deinit();
    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, default_font_bytes, 512);
    defer overlay.deinit();
    var label_buf: [256]u8 = undefined;
    var label_len: usize = 0;
    var toast_buf: [160]u8 = undefined;
    var toast_len: usize = 0;
    var toast_remaining_ns: i96 = 0;
    const text: StudioText = .{
        .label_buf = &label_buf,
        .label_len = &label_len,
        .toast_buf = &toast_buf,
        .toast_len = &toast_len,
        .toast_remaining_ns = &toast_remaining_ns,
    };
    const cam: camera.OrbitCamera = .{};
    // A PNG sequence never starts ffmpeg; the list only has to be valid.
    const unused_ffmpeg = [_]ffmpeg_locator.Candidate{.{ .path = "/nonexistent/ffmpeg", .source = .option }};

    const Case = struct {
        paths: []const []const u8,
        file_name: []const u8,
        /// Frames of the export: one step is a 60-frame turntable.
        total: u32,
        ok: bool,
        batches: []const []const window.InputEvent,
    };
    const close_first = [_][]const window.InputEvent{&.{.close_requested}};
    const cases = [_]Case{
        .{ .paths = &.{a_path}, .file_name = "ok", .total = 60, .ok = true, .batches = &close_first },
        .{ .paths = &.{ a_path, broken_path }, .file_name = "broken", .total = 2, .ok = false, .batches = &.{} },
    };
    for (cases) |case| {
        const total = case.total;
        var loader = StudioLoader{ .io = io, .gpa = gpa };
        defer loader.deinit();
        var ctrl = StudioCtrl.init(io, 1, StudioStepPayload.deinitFn);
        defer ctrl.deinit();
        try loader.loadDatasetPaths(case.paths, &ctrl, ctrl.debugState().latest_req.slice);

        // 40 ms per clock read: every report is drawn, so each one ends in a draw.
        var clk: TestProgressClock = .{ .step_ns = 40_000_000 };
        var screen: TestProgressScreen = .{ .gpa = gpa, .clock = &clk, .event_batches = case.batches };
        defer screen.deinit();
        var p = screen.presenter();

        overlay.beginExportProgress();
        var settings: studio_overlay.ExportSettings = .{};
        settings.setFormat(.png_sequence);
        const exit = exportFromStudioModal(&ctx, &p, io, gpa, .{ .settings = settings, .dir = root, .file_name = case.file_name }, &overlay, &ctrl, &loader, &cam, text, 64, 64, &unused_ffmpeg);
        try std.testing.expect(!screen.out_of_memory);
        if (overlay.exportModalPhase() != (if (case.ok) studio_overlay.ExportModalPhase.completed else .failed))
            std.debug.print("export {s} ended {t}: {s}\n", .{ case.file_name, overlay.exportModalPhase(), overlay.export_result_text.items });
        try std.testing.expectEqual(case.batches.len > 0, exit.close_requested);
        try std.testing.expectEqual(
            if (case.ok) studio_overlay.ExportModalPhase.completed else .failed,
            overlay.exportModalPhase(),
        );
        // `leave` drains once more after the export: the calls end in a drain.
        const calls = screen.calls.items;
        try std.testing.expect(calls.len >= 2);
        try std.testing.expectEqual(@as(u8, 'd'), calls[calls.len - 1]);
        try std.testing.expectEqual(@as(u8, 'w'), calls[calls.len - 2]);
        var drew_total = false;
        for (screen.views.items) |v| {
            try std.testing.expectEqual(total, v.frames_total);
            if (v.frames_done == total) drew_total = true;
        }
        // 「total / total」 on success only.
        try std.testing.expectEqual(case.ok, drew_total);
        if (case.ok) {
            const last = screen.views.items[screen.views.items.len - 1];
            try std.testing.expectEqual(total, last.frames_done);
            try std.testing.expectEqual(video_exporter.ExportStage.finishing, last.stage);
        }
        try std.testing.expectEqual(@as(usize, 0), toast_len);
    }
    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

/// Studio state for the 009 GUI export tests, set up in place: a renderer
/// whose offscreen target starts at 64 x 64, an overlay, a loader with
/// `paths` loaded, a controller, and the toast fields `StudioText` needs.
const GuiExportTestEnv = struct {
    io: std.Io,
    gpa: std.mem.Allocator,
    ctx: VkContext,
    overlay: studio_overlay.StudioOverlay,
    loader: StudioLoader,
    ctrl: StudioCtrl,
    cam: camera.OrbitCamera = .{},
    label_buf: [256]u8 = undefined,
    label_len: usize = 0,
    toast_buf: [160]u8 = undefined,
    toast_len: usize = 0,
    toast_remaining_ns: i96 = 0,

    fn init(self: *GuiExportTestEnv, io: std.Io, gpa: std.mem.Allocator, paths: []const []const u8) !void {
        self.* = .{
            .io = io,
            .gpa = gpa,
            .ctx = undefined,
            .overlay = undefined,
            .loader = .{ .io = io, .gpa = gpa },
            .ctrl = StudioCtrl.init(io, 1, StudioStepPayload.deinitFn),
        };
        errdefer self.ctrl.deinit();
        errdefer self.loader.deinit();
        self.ctx = try VkContext.init(gpa, .{
            .enable_validation = true,
            .require_validation = true,
            .prefer_software = true,
            .width = 64,
            .height = 64,
        });
        errdefer self.ctx.deinit();
        self.overlay = try studio_overlay.StudioOverlay.init(io, gpa, default_font_bytes, 512);
        errdefer self.overlay.deinit();
        try self.loader.loadDatasetPaths(paths, &self.ctrl, self.ctrl.debugState().latest_req.slice);
    }

    fn deinit(self: *GuiExportTestEnv) void {
        self.ctrl.deinit();
        self.loader.deinit();
        self.overlay.deinit();
        self.ctx.deinit();
    }

    fn text(self: *GuiExportTestEnv) StudioText {
        return .{
            .label_buf = &self.label_buf,
            .label_len = &self.label_len,
            .toast_buf = &self.toast_buf,
            .toast_len = &self.toast_len,
            .toast_remaining_ns = &self.toast_remaining_ns,
        };
    }

    /// Presses ［書き出し］ with `settings` for `dir` / `file_name` on a
    /// `win_w` x `win_h` swapchain, the way the event loop does.
    fn exportWith(
        self: *GuiExportTestEnv,
        p: *ProgressPresenter,
        settings: studio_overlay.ExportSettings,
        dir: []const u8,
        file_name: []const u8,
        win_w: u32,
        win_h: u32,
        ffmpeg: []const ffmpeg_locator.Candidate,
    ) void {
        self.overlay.beginExportProgress();
        _ = exportFromStudioModal(&self.ctx, p, self.io, self.gpa, .{ .settings = settings, .dir = dir, .file_name = file_name }, &self.overlay, &self.ctrl, &self.loader, &self.cam, self.text(), win_w, win_h, ffmpeg);
    }

    /// `exportWith` and a presenter that records nothing.
    fn exportGui(
        self: *GuiExportTestEnv,
        settings: studio_overlay.ExportSettings,
        dir: []const u8,
        file_name: []const u8,
        win_w: u32,
        win_h: u32,
        ffmpeg: []const ffmpeg_locator.Candidate,
    ) void {
        var clk: TestProgressClock = .{ .step_ns = 40_000_000 };
        var screen: TestProgressScreen = .{ .gpa = self.gpa, .clock = &clk };
        defer screen.deinit();
        var p = screen.presenter();
        self.exportWith(&p, settings, dir, file_name, win_w, win_h, ffmpeg);
    }

    /// Saved path of the completion modal; a failure is printed and fails the test.
    fn expectCompleted(self: *GuiExportTestEnv, what: []const u8) ![]const u8 {
        if (self.overlay.exportModalPhase() != .completed) {
            std.debug.print("{s}: export ended {t}: {s}\n", .{ what, self.overlay.exportModalPhase(), self.overlay.export_result_text.items });
            return error.TestExpectedCompletedExport;
        }
        return self.overlay.export_result_text.items;
    }
};

/// Writes step `k` of a 3D test series: a hexahedron moved by `0.25 * k`
/// along z with its scalars shifted, so every step draws differently.
fn testWriteGuiCubeStep(io: std.Io, gpa: std.mem.Allocator, path: []const u8, k: u32) !void {
    const corners = [8][3]f32{
        .{ -1, -1, -1 }, .{ 1, -1, -1 }, .{ 1, 1, -1 }, .{ -1, 1, -1 },
        .{ -1, -1, 1 },  .{ 1, -1, 1 },  .{ 1, 1, 1 },  .{ -1, 1, 1 },
    };
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    const w = &out.writer;
    try w.writeAll("# vtk DataFile Version 3.0\n009 GUI cube\nASCII\nDATASET UNSTRUCTURED_GRID\nPOINTS 8 float\n");
    const dz = 0.25 * @as(f32, @floatFromInt(k));
    for (corners) |corner| try w.print("{d} {d} {d}\n", .{ corner[0], corner[1], corner[2] + dz });
    try w.writeAll("CELLS 1 9\n8 0 1 2 3 4 5 6 7\nCELL_TYPES 1\n12\nPOINT_DATA 8\nSCALARS val float 1\nLOOKUP_TABLE default\n");
    for (0..8) |i| try w.print("{d}\n", .{i + 3 * k});
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = out.written() });
}

/// Writes `count` cube steps `<dir>/step_NN.vtk` and returns their paths (owned).
fn testWriteGuiCubeSeries(io: std.Io, gpa: std.mem.Allocator, dir: []const u8, count: u32) ![][]u8 {
    const paths = try gpa.alloc([]u8, count);
    var made: usize = 0;
    errdefer {
        for (paths[0..made]) |p| gpa.free(p);
        gpa.free(paths);
    }
    for (paths, 0..) |*p, k| {
        p.* = try std.fmt.allocPrint(gpa, "{s}/step_{d:0>2}.vtk", .{ dir, k });
        made += 1;
        try testWriteGuiCubeStep(io, gpa, p.*, @intCast(k));
    }
    return paths;
}

fn testFreePaths(gpa: std.mem.Allocator, paths: [][]u8) void {
    for (paths) |p| gpa.free(p);
    gpa.free(paths);
}

/// Side of the SC-009-8 grid in cells: `2 * 120 * 120 = 28,800` triangles,
/// above the 25,000 SVG primitive limit of one image.
const test_gui_grid_cells: u32 = 120;

/// Writes a flat `test_gui_grid_cells` x `test_gui_grid_cells` triangle grid colored by x.
fn testWriteGuiTriangleGrid(io: std.Io, gpa: std.mem.Allocator, path: []const u8) !void {
    const n = test_gui_grid_cells;
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    const w = &out.writer;
    try w.print("# vtk DataFile Version 3.0\n009 GUI grid\nASCII\nDATASET POLYDATA\nPOINTS {d} float\n", .{(n + 1) * (n + 1)});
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
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = out.written() });
}

/// Bytes of frame `idx` of a `total_frames`-frame PNG sequence in `dir` (owned).
fn testReadFrameAlloc(io: std.Io, gpa: std.mem.Allocator, dir: []const u8, total_frames: u32, idx: u32) ![]u8 {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = try video_exporter.sequenceFramePath(&buf, dir, total_frames, idx);
    return std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(64 * 1024 * 1024));
}

/// Frame `idx` of a `total_frames`-frame PNG sequence exists in `dir`.
fn testFrameExists(io: std.Io, dir: []const u8, total_frames: u32, idx: u32) bool {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = video_exporter.sequenceFramePath(&buf, dir, total_frames, idx) catch return false;
    _ = std.Io.Dir.cwd().statFile(io, path, .{}) catch return false;
    return true;
}

/// `gui_dir` holds exactly `frames` PNG frames, each with the same bytes as
/// the frame of the same number in `cli_dir`.
fn testExpectSameFrames(io: std.Io, gpa: std.mem.Allocator, what: []const u8, gui_dir: []const u8, cli_dir: []const u8, frames: u32) !void {
    var i: u32 = 0;
    while (i < frames) : (i += 1) {
        const a = testReadFrameAlloc(io, gpa, gui_dir, frames, i) catch |err| {
            std.debug.print("{s}: GUI frame {d} of {d}: {t}\n", .{ what, i, frames, err });
            return err;
        };
        defer gpa.free(a);
        const b = try testReadFrameAlloc(io, gpa, cli_dir, frames, i);
        defer gpa.free(b);
        if (!std.mem.eql(u8, a, b)) {
            std.debug.print("{s}: frame {d} differs from the direct exportMedia\n", .{ what, i });
            return error.TestExpectedSameFrames;
        }
    }
    if (testFrameExists(io, gui_dir, frames, frames)) {
        std.debug.print("{s}: more than {d} frames\n", .{ what, frames });
        return error.TestUnexpectedFrameCount;
    }
}

/// Frames `a` and `b` of the `frames`-frame sequence in `dir` differ (the
/// camera or the slice moved).
fn testExpectFramesDiffer(io: std.Io, gpa: std.mem.Allocator, what: []const u8, dir: []const u8, frames: u32, a: u32, b: u32) !void {
    const fa = try testReadFrameAlloc(io, gpa, dir, frames, a);
    defer gpa.free(fa);
    const fb = try testReadFrameAlloc(io, gpa, dir, frames, b);
    defer gpa.free(fb);
    if (std.mem.eql(u8, fa, fb)) {
        std.debug.print("{s}: frames {d} and {d} are the same\n", .{ what, a, b });
        return error.TestExpectedDifferentFrames;
    }
}

/// Width and height from the IHDR chunk of the PNG at `path`.
fn testPngSize(io: std.Io, gpa: std.mem.Allocator, path: []const u8) ![2]u32 {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(1024 * 1024 * 1024));
    defer gpa.free(bytes);
    if (bytes.len < 24 or !std.mem.eql(u8, bytes[12..16], "IHDR")) return error.TestBadPng;
    return .{ std.mem.readInt(u32, bytes[16..20], .big), std.mem.readInt(u32, bytes[20..24], .big) };
}

/// `width` and `height` attributes of the `<svg` element of the file at `path`.
fn testSvgSize(io: std.Io, gpa: std.mem.Allocator, path: []const u8) ![2]u32 {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(256 * 1024 * 1024));
    defer gpa.free(bytes);
    const svg_at = std.mem.indexOf(u8, bytes, "<svg ") orelse return error.TestBadSvg;
    const head_end = std.mem.indexOfScalarPos(u8, bytes, svg_at, '>') orelse return error.TestBadSvg;
    const head = bytes[svg_at..head_end];
    var out: [2]u32 = undefined;
    for ([_][]const u8{ " width=\"", " height=\"" }, 0..) |key, i| {
        const at = (std.mem.indexOf(u8, head, key) orelse return error.TestBadSvg) + key.len;
        const end = std.mem.indexOfScalarPos(u8, head, at, '"') orelse return error.TestBadSvg;
        out[i] = try std.fmt.parseInt(u32, head[at..end], 10);
    }
    return out;
}

/// Fake ffmpeg body that keeps its arguments in `<output>.args`, drops the
/// frames, and writes a one-byte output file.
const test_ffmpeg_keep_args = "echo \"$*\" > \"$out.args\"\ncat > /dev/null\nprintf x > \"$out\"";

/// Arguments the fake ffmpeg got for the video at `video_path` (owned).
/// ffmpeg writes under the temporary name (026), so `.args` follows that name.
fn testReadFfmpegArgsAlloc(io: std.Io, gpa: std.mem.Allocator, video_path: []const u8) ![]u8 {
    const temp = try @import("media").staged_output.tempPathAlloc(gpa, video_path);
    defer gpa.free(temp);
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = try std.fmt.bufPrint(&buf, "{s}.args", .{temp});
    return std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(64 * 1024));
}

fn testExpectContains(what: []const u8, haystack: []const u8, needle: []const u8) !void {
    if (std.mem.indexOf(u8, haystack, needle) == null) {
        std.debug.print("{s}: \"{s}\" has no \"{s}\"\n", .{ what, haystack, needle });
        return error.TestExpectedSubstring;
    }
}

test "GUI export motion: time series, turntable, and slice sweep frames match a direct exportMedia (009 T011, SC-009-5, FR-008)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    try tmp.dir.createDirPath(io, "data");
    const data_dir = try std.fs.path.join(gpa, &.{ root, "data" });
    defer gpa.free(data_dir);
    const steps = try testWriteGuiCubeSeries(io, gpa, data_dir, 10);
    defer testFreePaths(gpa, steps);

    var env: GuiExportTestEnv = undefined;
    try env.init(io, gpa, steps);
    defer env.deinit();
    // Current step 4; the screen's slice is OFF on the y axis.
    _ = env.ctrl.setStep(4);
    const screen_slice: StudioCtrl.SliceConfig = .{ .enabled = false, .axis = .y, .normalized_pos = 0.3 };
    _ = env.ctrl.updateSlice(screen_slice);
    // A PNG sequence never starts ffmpeg; the list only has to be valid.
    const unused_ffmpeg = [_]ffmpeg_locator.Candidate{.{ .path = "/nonexistent/ffmpeg", .source = .option }};

    // fps: the playback fps rounded into 1..120 (FR-008), seen in the video arguments.
    if (builtin.os.tag == .linux) {
        const fake_ffmpeg = try std.fs.path.join(gpa, &.{ root, "ffmpeg" });
        defer gpa.free(fake_ffmpeg);
        try video_exporter.writeFakeFfmpeg(io, fake_ffmpeg, test_ffmpeg_keep_args);
        const ffmpeg = [_]ffmpeg_locator.Candidate{.{ .path = fake_ffmpeg, .source = .option }};
        const FpsCase = struct { fps: f32, want: []const u8 };
        for ([_]FpsCase{ .{ .fps = 0.5, .want = " -r 1 " }, .{ .fps = 24.4, .want = " -r 24 " }, .{ .fps = 120.0, .want = " -r 120 " } }, 0..) |fc, i| {
            env.ctrl.setFps(fc.fps);
            var settings: studio_overlay.ExportSettings = .{};
            settings.setFormat(.mp4);
            var name_buf: [32]u8 = undefined;
            const name = try std.fmt.bufPrint(&name_buf, "fps{d}", .{i});
            env.exportGui(settings, root, name, 64, 64, &ffmpeg);
            const video = try env.expectCompleted(name);
            const args = try testReadFfmpegArgsAlloc(io, gpa, video);
            defer gpa.free(args);
            try testExpectContains(name, args, fc.want);
        }
    }

    // Two layers of 1 and 10 steps: the modal and the export both use the
    // shared timeline (`globalTotalSteps()` = 10), so a time series has 10 frames.
    {
        const single = try std.fs.path.join(gpa, &.{ root, "single.vtk" });
        defer gpa.free(single);
        try testWriteGuiCubeStep(io, gpa, single, 0);
        var multi: GuiExportTestEnv = undefined;
        try multi.init(io, gpa, &.{single});
        defer multi.deinit();
        _ = try multi.loader.addLayerFromPaths(steps, &multi.ctrl);
        try std.testing.expectEqual(@as(u32, 10), multi.loader.layers.globalTotalSteps());
        // What the event loop hands to the modal as `UiSnapshotState.total_steps`.
        try std.testing.expectEqual(@as(u32, 10), multi.ctrl.playbackSnapshot().total_steps);
        var settings: studio_overlay.ExportSettings = .{};
        settings.setFormat(.png_sequence);
        settings.anim_choice = .timeseries;
        multi.exportGui(settings, root, "multi", 64, 64, &unused_ffmpeg);
        const dir = try multi.expectCompleted("multi");
        try std.testing.expect(testFrameExists(io, dir, 10, 9));
        try std.testing.expect(!testFrameExists(io, dir, 10, 10));
        try std.testing.expectEqual(@as(u32, 0), multi.ctx.validationErrorCount());
    }

    const Case = struct {
        name: []const u8,
        choice: studio_overlay.GuiAnimMode,
        mode: video_exporter.AnimationMode,
        frames: u32,
        /// Two frames that differ when the camera, the step, or the slice moves.
        differ: [2]u32,
    };
    const cases = [_]Case{
        .{ .name = "timeseries", .choice = .timeseries, .mode = .timeseries, .frames = 10, .differ = .{ 0, 9 } },
        .{ .name = "turntable", .choice = .turntable, .mode = .turntable, .frames = 60, .differ = .{ 0, 15 } },
        .{ .name = "slice_sweep", .choice = .slice_sweep, .mode = .slice_sweep, .frames = 60, .differ = .{ 0, 30 } },
    };
    for (cases) |case| {
        var settings: studio_overlay.ExportSettings = .{};
        settings.setFormat(.png_sequence);
        settings.anim_choice = case.choice;
        const gui_dir_parent = try std.fs.path.join(gpa, &.{ root, "gui" });
        defer gpa.free(gui_dir_parent);
        env.exportGui(settings, gui_dir_parent, case.name, 64, 64, &unused_ffmpeg);
        const gui_dir = try gpa.dupe(u8, try env.expectCompleted(case.name));
        defer gpa.free(gui_dir);
        // The screen's slice is the same after the export (the GUI does not move it).
        try std.testing.expect(StudioCtrl.SliceConfig.eql(screen_slice, env.ctrl.debugState().latest_req.slice));
        try std.testing.expectEqual(@as(u32, 4), env.ctrl.playbackSnapshot().current_step);

        // The same export through `exportMedia` directly, as the CLI would ask for it.
        const pb = env.ctrl.playbackSnapshot();
        const cli_path = try std.fmt.allocPrint(gpa, "{s}/cli/{s}", .{ root, case.name });
        defer gpa.free(cli_path);
        const cli_cfg = settings.applyTo(.{
            .width = 64,
            .height = 64,
            .fps = 15,
            .frame_count = case.frames,
            .mode = case.mode,
            .slice_enabled = false,
            .slice_axis = .y,
            .slice_pos = 0.3,
            .step = 4,
            .show_hud = true,
            .active_scalar_idx = pb.active_scalar_idx,
            .time_axis_id = pb.time_axis_id,
        });
        var cli_res = try video_exporter.exportMedia(io, gpa, env.loader.primarySeq().?, &env.ctx, &env.overlay, cli_path, cli_cfg, env.cam);
        defer cli_res.deinit(gpa);
        try std.testing.expectEqual(case.frames, cli_res.frames_written);

        try testExpectSameFrames(io, gpa, case.name, gui_dir, cli_res.output_path, case.frames);
        try testExpectFramesDiffer(io, gpa, case.name, gui_dir, case.frames, case.differ[0], case.differ[1]);
    }
    try std.testing.expectEqual(@as(u32, 0), env.ctx.validationErrorCount());
}

/// Progress presenter for the GUI size test: builds the card the way
/// `GuiProgressTarget` does for a `sw_w` x `sw_h` swapchain and records how
/// far the scrim and the vertices from the scrim on (the card) reach, and the
/// offscreen (export) size at that moment. The bands and panels under the
/// scrim (011 FR-009) are not measured: the right panel's shadow reaches past
/// the window's right edge (011 T086, plan 8).
const CardExtentProbe = struct {
    clk: TestProgressClock = .{ .step_ns = 40_000_000 },
    vk: *VkContext,
    overlay: *studio_overlay.StudioOverlay,
    sw_w: u32,
    sw_h: u32,
    draws: usize = 0,
    /// Reach of the scrim quad (the whole window).
    scrim_min: [2]f32 = .{ std.math.inf(f32), std.math.inf(f32) },
    scrim_max: [2]f32 = .{ -std.math.inf(f32), -std.math.inf(f32) },
    /// Reach of the vertices from the scrim on (the scrim and the card).
    min: [2]f32 = .{ std.math.inf(f32), std.math.inf(f32) },
    max: [2]f32 = .{ -std.math.inf(f32), -std.math.inf(f32) },
    offscreen: [2]u32 = .{ 0, 0 },
    failed: ?anyerror = null,

    fn presenter(self: *CardExtentProbe) ProgressPresenter {
        return .{ .clock = self.clk.clock(), .draw = draw, .drain = drain, .ctx = self };
    }

    fn draw(p: *ProgressPresenter, view: studio_overlay.ExportProgressView) void {
        const self: *CardExtentProbe = @ptrCast(@alignCast(p.ctx));
        const verts = self.overlay.buildExportProgressVertices(progressCardState(self.vk, self.sw_w, self.sw_h, 1.0), view) catch |err| {
            self.failed = err;
            return;
        };
        const at = testScrimStart(verts, self.overlay.tok.scrim) orelse {
            self.failed = error.TestExpectedScrim;
            return;
        };
        if (verts.len - at < 6) {
            self.failed = error.TestExpectedScrim;
            return;
        }
        self.draws += 1;
        self.offscreen = .{ self.vk.width, self.vk.height };
        for (verts[at .. at + 6]) |v| for (0..2) |i| {
            self.scrim_min[i] = @min(self.scrim_min[i], v.pos_px[i]);
            self.scrim_max[i] = @max(self.scrim_max[i], v.pos_px[i]);
        };
        for (verts[at..]) |v| for (0..2) |i| {
            self.min[i] = @min(self.min[i], v.pos_px[i]);
            self.max[i] = @max(self.max[i], v.pos_px[i]);
        };
    }

    fn drain(p: *ProgressPresenter) ExportEventDrain {
        _ = p;
        return .{};
    }
};

/// Index of the first vertex of the full-window scrim quad (a solid, mode 3,
/// of the `scrim` color starting at 0, 0), `null` without one.
fn testScrimStart(verts: []const studio_overlay.UiVertex, scrim: [4]f32) ?usize {
    for (verts, 0..) |v, i| {
        if (v.params[3] == 3.0 and std.meta.eql(v.color, scrim) and v.pos_px[0] == 0.0 and v.pos_px[1] == 0.0) return i;
    }
    return null;
}

test "GUI export size: the chosen size, not the 1280 x 720 window, for PNG, SVG, and MP4; the card keeps the window size (009 T016, SC-009-1, FR-005)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    try tmp.dir.createDirPath(io, "data");
    const data_dir = try std.fs.path.join(gpa, &.{ root, "data" });
    defer gpa.free(data_dir);
    // Two steps: a moving export is a 2-frame time series, small even at 7680 x 4320.
    const steps = try testWriteGuiCubeSeries(io, gpa, data_dir, 2);
    defer testFreePaths(gpa, steps);

    var env: GuiExportTestEnv = undefined;
    try env.init(io, gpa, steps);
    defer env.deinit();

    const video = builtin.os.tag == .linux;
    const fake_ffmpeg = try std.fs.path.join(gpa, &.{ root, "ffmpeg" });
    defer gpa.free(fake_ffmpeg);
    if (video) try video_exporter.writeFakeFfmpeg(io, fake_ffmpeg, test_ffmpeg_keep_args);
    const ffmpeg = [_]ffmpeg_locator.Candidate{.{ .path = fake_ffmpeg, .source = .option }};

    const win_w: u32 = 1280;
    const win_h: u32 = 720;
    const SizeCase = struct { choice: studio_overlay.ExportSizeChoice, w: u16, h: u16 };
    const sizes = [_]SizeCase{
        .{ .choice = .hd, .w = 1280, .h = 720 },
        .{ .choice = .full_hd, .w = 1920, .h = 1080 },
        .{ .choice = .wqhd, .w = 2560, .h = 1440 },
        .{ .choice = .uhd, .w = 3840, .h = 2160 },
        .{ .choice = .custom, .w = 64, .h = 64 },
        .{ .choice = .custom, .w = 7680, .h = 4320 },
    };
    const formats = [_]video_exporter.ExportFormat{ .png, .svg, .mp4 };
    for (sizes) |size| {
        for (formats) |format| {
            if (format == .mp4 and !video) continue;
            var settings: studio_overlay.ExportSettings = .{};
            settings.setFormat(format);
            settings.size_choice = size.choice;
            if (size.choice == .custom) {
                settings.custom_width = size.w;
                settings.custom_height = size.h;
            }
            var name_buf: [64]u8 = undefined;
            const name = try std.fmt.bufPrint(&name_buf, "{d}x{d}_{t}", .{ size.w, size.h, format });

            var probe: CardExtentProbe = .{ .vk = &env.ctx, .overlay = &env.overlay, .sw_w = win_w, .sw_h = win_h };
            var p = probe.presenter();
            env.exportWith(&p, settings, root, name, win_w, win_h, &ffmpeg);
            const path = try env.expectCompleted(name);

            const want = [2]u32{ size.w, size.h };
            const got: [2]u32 = switch (format) {
                .png => try testPngSize(io, gpa, path),
                .svg => try testSvgSize(io, gpa, path),
                else => blk: {
                    const args = try testReadFfmpegArgsAlloc(io, gpa, path);
                    defer gpa.free(args);
                    var want_buf: [32]u8 = undefined;
                    try testExpectContains(name, args, try std.fmt.bufPrint(&want_buf, " -s {d}x{d} ", .{ size.w, size.h }));
                    break :blk want;
                },
            };
            if (!std.mem.eql(u32, &want, &got)) {
                std.debug.print("{s}: wrote {d}x{d}\n", .{ name, got[0], got[1] });
                return error.TestUnexpectedExportSize;
            }

            // The card is drawn for the window, while the offscreen target has
            // the export size (raster formats render through it): the scrim
            // covers the window exactly, and the card stays inside it.
            if (probe.failed) |err| return err;
            if (probe.draws == 0) {
                std.debug.print("{s}: the progress card was never drawn\n", .{name});
                return error.TestExpectedProgressDraws;
            }
            const win_max = [2]f32{ @floatFromInt(win_w), @floatFromInt(win_h) };
            try std.testing.expectEqual([2]f32{ 0, 0 }, probe.scrim_min);
            try std.testing.expectEqual(win_max, probe.scrim_max);
            try std.testing.expectEqual([2]f32{ 0, 0 }, probe.min);
            try std.testing.expectEqual(win_max, probe.max);
            if (format != .svg) try std.testing.expectEqual(want, probe.offscreen);
        }
    }
    try std.testing.expectEqual(@as(u32, 0), env.ctx.validationErrorCount());
}

/// Pre-011 values of the GUI export (taken before any 011 change, 011 T007,
/// SC-011-3, FR-012). Do not change them during 011.
/// `resolveGuiExport` with each size choice except 「窓の大きさ」, as `{ width, height }`.
const sc011_3_gui_size_hd = [2]u32{ 1280, 720 };

const sc011_3_gui_size_full_hd = [2]u32{ 1920, 1080 };

const sc011_3_gui_size_wqhd = [2]u32{ 2560, 1440 };

const sc011_3_gui_size_uhd = [2]u32{ 3840, 2160 };

/// 「その他」 at its first value (`ExportSettings` default) and at 64 x 64.
const sc011_3_gui_size_custom_default = [2]u32{ 1280, 720 };

const sc011_3_gui_size_custom_64 = [2]u32{ 64, 64 };

/// `std.hash.Wyhash.hash(0, bytes)` of the PNG written through
/// `exportFromStudioModal`: one 1-step cube layer (`testWriteGuiCubeSeries`),
/// 「その他」 64 x 64, llvmpipe, dark theme, default background.
/// `isometric_hud_off`: the camera of `applyPreset(.isometric)` on the cube's
/// box and every HUD element off (the conditions of 011 T044).
const sc011_3_gui_png_isometric_hud_off: u64 = 0xb770bb6212f6f573;

/// `default_hud_on`: the default `OrbitCamera` and the default HUD (all on).
const sc011_3_gui_png_default_hud_on: u64 = 0xa8b68c0036d1a8c4;

test "SC-011-3: GUI export sizes and PNG keep their pre-011 values on llvmpipe (011 T007, FR-012)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    // Sizes: every choice but 「窓の大きさ」 ignores the window, for a still and a moving format.
    const SizeCase = struct { name: []const u8, choice: studio_overlay.ExportSizeChoice, custom: ?[2]u16 = null, want: [2]u32 };
    const size_cases = [_]SizeCase{
        .{ .name = "hd", .choice = .hd, .want = sc011_3_gui_size_hd },
        .{ .name = "full_hd", .choice = .full_hd, .want = sc011_3_gui_size_full_hd },
        .{ .name = "wqhd", .choice = .wqhd, .want = sc011_3_gui_size_wqhd },
        .{ .name = "uhd", .choice = .uhd, .want = sc011_3_gui_size_uhd },
        .{ .name = "custom_default", .choice = .custom, .want = sc011_3_gui_size_custom_default },
        .{ .name = "custom_64", .choice = .custom, .custom = .{ 64, 64 }, .want = sc011_3_gui_size_custom_64 },
    };
    const windows = [_][2]u32{ .{ 1280, 720 }, .{ 800, 1000 } };
    // Every mismatch is printed before failing, so one run shows all the values.
    var mismatches: u32 = 0;
    for (size_cases) |sc| {
        for ([_]video_exporter.ExportFormat{ .png, .gif }) |format| {
            for (windows) |win| {
                var settings: studio_overlay.ExportSettings = .{};
                settings.setFormat(format);
                settings.size_choice = sc.choice;
                if (sc.custom) |wh| {
                    settings.custom_width = wh[0];
                    settings.custom_height = wh[1];
                }
                const plan = studio_overlay.resolveGuiExport(settings, 3, win[0], win[1]);
                const got = [2]u32{ plan.width, plan.height };
                if (!std.mem.eql(u32, &sc.want, &got)) {
                    std.debug.print("sc011_3_gui_size_{s} ({t}, window {d}x{d}): {{ {d}, {d} }}\n", .{ sc.name, format, win[0], win[1], got[0], got[1] });
                    mismatches += 1;
                    continue;
                }
                // Motion and frame count stay those of the format and the 3 steps.
                const want_mode: video_exporter.AnimationMode = if (format == .png) .snapshot else .timeseries;
                try std.testing.expectEqual(want_mode, plan.mode);
                try std.testing.expectEqual(@as(u32, if (format == .png) 1 else 3), plan.frame_count);
            }
        }
    }

    // PNG through the GUI export path.
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    try tmp.dir.createDirPath(io, "data");
    const data_dir = try std.fs.path.join(gpa, &.{ root, "data" });
    defer gpa.free(data_dir);
    const steps = try testWriteGuiCubeSeries(io, gpa, data_dir, 1);
    defer testFreePaths(gpa, steps);

    var env: GuiExportTestEnv = undefined;
    try env.init(io, gpa, steps);
    defer env.deinit();

    const PngCase = struct { name: []const u8, isometric: bool, hud: video_exporter.ExportHudOptions, want: u64 };
    const png_cases = [_]PngCase{
        .{ .name = "isometric_hud_off", .isometric = true, .hud = .{ .colorbar = false, .gizmo = false, .info = false }, .want = sc011_3_gui_png_isometric_hud_off },
        .{ .name = "default_hud_on", .isometric = false, .hud = .{}, .want = sc011_3_gui_png_default_hud_on },
    };
    // A PNG never runs ffmpeg, but the export needs a candidate.
    const unused_ffmpeg = [_]ffmpeg_locator.Candidate{.{ .path = "/nonexistent/ffmpeg", .source = .option }};
    // Step 0 of `testWriteGuiCubeStep`.
    const cube_box: soa.BoundingBox = .{ .min = .{ -1, -1, -1 }, .max = .{ 1, 1, 1 } };
    for (png_cases) |pc| {
        env.cam = .{};
        if (pc.isometric) env.cam.applyPreset(cube_box, .isometric);
        var settings: studio_overlay.ExportSettings = .{};
        settings.setFormat(.png);
        settings.size_choice = .custom;
        settings.custom_width = 64;
        settings.custom_height = 64;
        settings.hud = pc.hud;
        env.exportGui(settings, root, pc.name, 1280, 720, &unused_ffmpeg);
        const path = try env.expectCompleted(pc.name);
        try std.testing.expectEqual([2]u32{ 64, 64 }, try testPngSize(io, gpa, path));
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(1024 * 1024));
        defer gpa.free(bytes);
        const got = std.hash.Wyhash.hash(0, bytes);
        if (got != pc.want) {
            std.debug.print("sc011_3_gui_png_{s}: 0x{x:0>16}\n", .{ pc.name, got });
            mismatches += 1;
        }
    }
    if (mismatches != 0) return error.TestUnexpectedGuiExportBaseline;
    try std.testing.expectEqual(@as(u32, 0), env.ctx.validationErrorCount());
}

test "GUI export failure: a write failure shows only the formatWriteFailure sentence; other failures keep their text (009 T024, SC-009-6, SC-009-7)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    const cube = try std.fs.path.join(gpa, &.{ root, "cube.vtk" });
    defer gpa.free(cube);
    try testWriteGuiCubeStep(io, gpa, cube, 0);
    try tmp.dir.writeFile(io, .{ .sub_path = "afile", .data = "not a folder\n" });
    const unused_ffmpeg = [_]ffmpeg_locator.Candidate{.{ .path = "/nonexistent/ffmpeg", .source = .option }};

    var env: GuiExportTestEnv = undefined;
    try env.init(io, gpa, &.{cube});
    defer env.deinit();
    var settings: studio_overlay.ExportSettings = .{};
    settings.setFormat(.png);

    // The parent folders do not exist and can be made: made, and the export succeeds.
    const fresh = try std.fmt.allocPrint(gpa, "{s}/new/deeper", .{root});
    defer gpa.free(fresh);
    env.exportGui(settings, fresh, "out", 64, 64, &unused_ffmpeg);
    const saved = try env.expectCompleted("new parent folders");
    try std.testing.expectEqual([2]u32{ 64, 64 }, try testPngSize(io, gpa, saved));

    // A failure that is not a write (a step that cannot be read) keeps the
    // pre-009 text 「書き出しに失敗しました: {エラー名}」.
    try tmp.dir.writeFile(io, .{ .sub_path = "broken.vtk", .data = "not a vtk file\n" });
    const broken = try std.fs.path.join(gpa, &.{ root, "broken.vtk" });
    defer gpa.free(broken);
    var bad: GuiExportTestEnv = undefined;
    try bad.init(io, gpa, &.{ cube, broken });
    defer bad.deinit();
    var seq_settings: studio_overlay.ExportSettings = .{};
    seq_settings.setFormat(.png_sequence);
    seq_settings.anim_choice = .timeseries;
    bad.exportGui(seq_settings, root, "broken", 64, 64, &unused_ffmpeg);
    try std.testing.expectEqual(studio_overlay.ExportModalPhase.failed, bad.overlay.exportModalPhase());
    try std.testing.expect(std.mem.startsWith(u8, bad.overlay.export_result_text.items, "書き出しに失敗しました: "));

    // The parent folder cannot be made (a file on the way): the sentence alone,
    // naming the folder given to `createDirPath`.
    const blocked = try std.fmt.allocPrint(gpa, "{s}/afile/sub", .{root});
    defer gpa.free(blocked);
    env.exportGui(settings, blocked, "out", 64, 64, &unused_ffmpeg);
    try std.testing.expectEqual(studio_overlay.ExportModalPhase.failed, env.overlay.exportModalPhase());
    const want = try std.fmt.allocPrint(gpa, "保存先のフォルダがありません: {s}（NotDir）", .{blocked});
    defer gpa.free(want);
    try std.testing.expectEqualStrings(want, env.overlay.export_result_text.items);
    try std.testing.expectEqual(@as(u32, 0), env.ctx.validationErrorCount());
}

test "GUI export into a folder without search permission shows only the permission sentence, not PathAlreadyExists (009 T065, SC-009-6, FR-009)" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    // `chmod` does not stop root.
    if (std.os.linux.geteuid() == 0) {
        std.debug.print("009 T065 GUI permission: 未確認（root では chmod が効かない）\n", .{});
        return;
    }
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    const cube = try std.fs.path.join(gpa, &.{ root, "cube.vtk" });
    defer gpa.free(cube);
    try testWriteGuiCubeStep(io, gpa, cube, 0);
    const unused_ffmpeg = [_]ffmpeg_locator.Candidate{.{ .path = "/nonexistent/ffmpeg", .source = .option }};

    // Read and write, but no search (x): nothing inside can be looked up or made.
    _ = try tmp.dir.createDirPathStatus(io, "noexec", .fromMode(0o600));
    // Searchable again before `tmp.cleanup` removes it.
    defer tmp.dir.setFilePermissions(io, "noexec", .fromMode(0o700), .{}) catch {};
    const dir = try std.fs.path.join(gpa, &.{ root, "noexec" });
    defer gpa.free(dir);

    var env: GuiExportTestEnv = undefined;
    try env.init(io, gpa, &.{cube});
    defer env.deinit();
    var settings: studio_overlay.ExportSettings = .{};
    settings.setFormat(.png);
    env.exportGui(settings, dir, "out", 64, 64, &unused_ffmpeg);
    try std.testing.expectEqual(studio_overlay.ExportModalPhase.failed, env.overlay.exportModalPhase());
    const want = try std.fmt.allocPrint(gpa, "保存先に書き込む権限がありません: {s}/out.png（AccessDenied）", .{dir});
    defer gpa.free(want);
    try std.testing.expectEqualStrings(want, env.overlay.export_result_text.items);
    try std.testing.expectEqual(@as(u32, 0), env.ctx.validationErrorCount());
}

test "GUI APNG and Animated SVG into a folder without write permission show only the EXP-020 sentence (010 T024, SC-010-6, FR-009)" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    // `chmod` does not stop root.
    if (std.os.linux.geteuid() == 0) {
        std.debug.print("010 T024 GUI permission: 未確認（root では chmod が効かない）\n", .{});
        return;
    }
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    const cube = try std.fs.path.join(gpa, &.{ root, "cube.vtk" });
    defer gpa.free(cube);
    try testWriteGuiCubeStep(io, gpa, cube, 0);
    const unused_ffmpeg = [_]ffmpeg_locator.Candidate{.{ .path = "/nonexistent/ffmpeg", .source = .option }};

    // Read and search, but no write: the output file cannot be created.
    _ = try tmp.dir.createDirPathStatus(io, "readonly", .fromMode(0o500));
    // Writable again before `tmp.cleanup` removes it.
    defer tmp.dir.setFilePermissions(io, "readonly", .fromMode(0o700), .{}) catch {};
    const dir = try std.fs.path.join(gpa, &.{ root, "readonly" });
    defer gpa.free(dir);

    var env: GuiExportTestEnv = undefined;
    try env.init(io, gpa, &.{cube});
    defer env.deinit();
    const Case = struct { format: video_exporter.ExportFormat, ext: []const u8 };
    for ([_]Case{
        .{ .format = .apng, .ext = ".apng" },
        .{ .format = .animated_svg, .ext = ".svg" },
    }) |case| {
        var settings: studio_overlay.ExportSettings = .{};
        settings.setFormat(case.format);
        env.exportGui(settings, dir, "out", 64, 64, &unused_ffmpeg);
        if (env.overlay.exportModalPhase() != .failed) {
            std.debug.print("{t}: export ended {t}: {s}\n", .{ case.format, env.overlay.exportModalPhase(), env.overlay.export_result_text.items });
            return error.TestExpectedFailedExport;
        }
        const want = try std.fmt.allocPrint(gpa, "保存先に書き込む権限がありません: {s}/out{s}（AccessDenied）", .{ dir, case.ext });
        defer gpa.free(want);
        try std.testing.expectEqualStrings(want, env.overlay.export_result_text.items);
    }
    try std.testing.expectEqual(@as(u32, 0), env.ctx.validationErrorCount());
}

test "GUI APNG and Animated SVG on a full disk show only the EXP-020 sentence (010 T024, SC-010-6, FR-009)" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    // `/dev/full` takes the open and fails every write with ENOSPC.
    _ = std.Io.Dir.cwd().statFile(io, "/dev/full", .{}) catch {
        std.debug.print("010 T024 GUI full disk: 未確認（/dev/full が無い）\n", .{});
        return;
    };
    const probe: [4]u8 = @splat(0);
    if (VkContext.writePpm(io, "/dev/full", &probe, 1, 1)) |_| {
        std.debug.print("010 T024 GUI full disk: 未確認（/dev/full に書ける）\n", .{});
        return;
    } else |err| if (err != error.NoSpaceLeft) {
        std.debug.print("010 T024 GUI full disk: 未確認（/dev/full への書き込みが {t}）\n", .{err});
        return;
    }

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    const cube = try std.fs.path.join(gpa, &.{ root, "cube.vtk" });
    defer gpa.free(cube);
    try testWriteGuiCubeStep(io, gpa, cube, 0);
    const unused_ffmpeg = [_]ffmpeg_locator.Candidate{.{ .path = "/nonexistent/ffmpeg", .source = .option }};

    var env: GuiExportTestEnv = undefined;
    try env.init(io, gpa, &.{cube});
    defer env.deinit();
    for ([_]video_exporter.ExportFormat{ .apng, .animated_svg }) |format| {
        var settings: studio_overlay.ExportSettings = .{};
        settings.setFormat(format);
        // What `exportFromStudioModal` does after it has named the output.
        // Its naming (`buildOutputPathAlloc` -> `<dir>/<name>.apng`, and
        // `resolveNonClobberPathAlloc`, which gives an existing name `_001`)
        // cannot name `/dev/full` itself, so only that part is skipped here.
        var clk: TestProgressClock = .{ .step_ns = 40_000_000 };
        var screen: TestProgressScreen = .{ .gpa = gpa, .clock = &clk };
        defer screen.deinit();
        var presenter = screen.presenter();
        env.overlay.beginExportProgress();
        {
            env.loader.mutex.lockUncancelable(io);
            defer env.loader.mutex.unlock(io);
            const seq_ptr = env.loader.primarySeq() orelse return error.TestExpectedDataset;
            const lm = &env.loader.layers;
            const multi_layer = lm.layerCount() >= 2;
            const pb = env.ctrl.playbackSnapshot();
            const sc = env.ctrl.debugState().latest_req.slice;
            const steps = if (multi_layer) lm.globalTotalSteps() else seq_ptr.stepCount();
            const plan = studio_overlay.resolveGuiExport(settings, steps, 64, 64);
            const fps_u32: u32 = @intFromFloat(@round(std.math.clamp(pb.fps, 1.0, 120.0)));
            var failure: video_exporter.WriteFailure = .{};
            const base_cfg = video_exporter.ExportConfig{
                .width = plan.width,
                .height = plan.height,
                .fps = fps_u32,
                .frame_count = plan.frame_count,
                .mode = plan.mode,
                .slice_enabled = sc.enabled,
                .slice_axis = sc.axis,
                .slice_pos = sc.normalized_pos,
                .step = pb.current_step,
                .show_hud = true,
                .active_scalar_idx = pb.active_scalar_idx,
                .time_axis_id = pb.time_axis_id,
                .ffmpeg_candidates = &unused_ffmpeg,
            };
            var cfg = settings.applyTo(base_cfg);
            cfg.layers = if (multi_layer or hasCustomLayerComparison(lm)) lm else null;
            cfg.progress = presenter.hook();
            cfg.failure = &failure;
            const exported = video_exporter.exportMedia(io, gpa, seq_ptr, &env.ctx, &env.overlay, "/dev/full", cfg, env.cam);
            _ = presenter.leave();
            if (exported) |r| {
                var res = r;
                res.deinit(gpa);
                std.debug.print("{t}: the export to /dev/full succeeded\n", .{format});
                return error.TestExpectedFailedExport;
            } else |err| {
                var reason_buf: [video_exporter.write_failure_buf_len]u8 = undefined;
                if (video_exporter.formatWriteFailure(&reason_buf, err, &failure)) |reason| {
                    env.overlay.finishExportFailed(reason) catch env.text().toast("{s}", .{reason});
                } else {
                    reportExportFailure(&env.overlay, env.text(), "書き出しに失敗しました: {s}", .{@errorName(err)});
                }
            }
        }
        try std.testing.expectEqual(studio_overlay.ExportModalPhase.failed, env.overlay.exportModalPhase());
        try std.testing.expectEqualStrings("ディスクの空きが足りません: /dev/full（NoSpaceLeft）", env.overlay.export_result_text.items);
    }
    try std.testing.expectEqual(@as(u32, 0), env.ctx.validationErrorCount());
}

test "GUI export vector SVG over the limit hands the warning to the completion modal; within the limit and auto do not (009 T034, SC-009-8, FR-011)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    const grid = try std.fs.path.join(gpa, &.{ root, "grid.vtk" });
    defer gpa.free(grid);
    try testWriteGuiTriangleGrid(io, gpa, grid);
    const cube = try std.fs.path.join(gpa, &.{ root, "cube.vtk" });
    defer gpa.free(cube);
    try testWriteGuiCubeStep(io, gpa, cube, 0);
    const unused_ffmpeg = [_]ffmpeg_locator.Candidate{.{ .path = "/nonexistent/ffmpeg", .source = .option }};

    var env: GuiExportTestEnv = undefined;
    try env.init(io, gpa, &.{grid});
    defer env.deinit();
    var settings: studio_overlay.ExportSettings = .{};
    settings.setFormat(.svg);

    // `vector` over 25,000 primitives: the warning reaches the modal.
    settings.svg_mode = .vector;
    env.exportGui(settings, root, "over_vector", 256, 256, &unused_ffmpeg);
    _ = try env.expectCompleted("over_vector");
    const warning = env.overlay.export_result_warning.items;
    const head = "ベクターの要素数（";
    const tail = "）が上限（25,000）を超えています。ファイルが大きくなり、開くのに時間がかかることがあります。小さくするには SVG のモードに auto か hybrid を選んでください。";
    if (!std.mem.startsWith(u8, warning, head) or !std.mem.endsWith(u8, warning, tail)) {
        std.debug.print("over_vector: warning \"{s}\"\n", .{warning});
        return error.TestExpectedSvgWarning;
    }

    // `auto` over the limit switches to hybrid: no warning, and none left from before.
    settings.svg_mode = .auto;
    env.exportGui(settings, root, "over_auto", 256, 256, &unused_ffmpeg);
    _ = try env.expectCompleted("over_auto");
    try std.testing.expectEqualStrings("", env.overlay.export_result_warning.items);

    // `vector` within the limit: no warning.
    try env.loader.loadDatasetPaths(&.{cube}, &env.ctrl, env.ctrl.debugState().latest_req.slice);
    settings.svg_mode = .vector;
    env.exportGui(settings, root, "within_vector", 256, 256, &unused_ffmpeg);
    _ = try env.expectCompleted("within_vector");
    try std.testing.expectEqualStrings("", env.overlay.export_result_warning.items);
    try std.testing.expectEqual(@as(u32, 0), env.ctx.validationErrorCount());
}

test "GUI export progress: 60 frames count up one by one to 60 / 60 and keep redrawing while finishing (SC-008-1, EXP-013)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const tmp_dir = "/tmp/zvr-vk-export-progress-test";
    std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};
    try std.Io.Dir.cwd().createDirPath(io, tmp_dir);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_dir ++ "/cube.vtk", .data = video_exporter.progress_cube_vtk });

    // Linux: a 60-frame video whose ffmpeg takes 0.3 s to finish (FR-003).
    // Elsewhere: a PNG sequence (no `/bin/sh`), without the finishing check.
    const video = builtin.os.tag == .linux;
    const fake_ffmpeg = tmp_dir ++ "/ffmpeg";
    if (video) try video_exporter.writeFakeFfmpeg(io, fake_ffmpeg, "cat > \"$out\"\nsleep 0.3");

    var seq = try dataset_sequence.DatasetSequence.open(io, gpa, tmp_dir ++ "/cube.vtk");
    defer seq.deinit();
    var ctx = try VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = true,
        .prefer_software = true,
        .width = 128,
        .height = 96,
    });
    defer ctx.deinit();
    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, default_font_bytes, 512);
    defer overlay.deinit();

    // 40 ms per clock read: every report is due, so every count is drawn.
    var clk: TestProgressClock = .{ .step_ns = 40_000_000 };
    var screen: TestProgressScreen = .{ .gpa = gpa, .clock = &clk };
    defer screen.deinit();
    var p = screen.presenter();

    const total: u32 = 60;
    var res = try video_exporter.exportMedia(io, gpa, &seq, &ctx, &overlay, if (video) tmp_dir ++ "/out.mp4" else tmp_dir ++ "/out", .{
        .width = 64,
        .height = 64,
        .fps = 30,
        .frame_count = total,
        .mode = .turntable,
        .format = if (video) .mp4 else .png_sequence,
        .ffmpeg_candidates = &.{.{ .path = fake_ffmpeg, .source = .option }},
        .progress = p.hook(),
    }, null);
    defer res.deinit(gpa);
    p.finish(total);
    try std.testing.expect(!p.leave());
    try std.testing.expectEqual(if (video) video_exporter.ExportFormat.mp4 else .png_sequence, res.actual_format);

    try std.testing.expect(!screen.out_of_memory);
    const views = screen.views.items;
    if (views.len == 0) {
        std.debug.print("the progress card was never drawn\n", .{});
        return error.TestExpectedProgressDraws;
    }
    // Counts go up by 0 or 1, every count 0..60 is drawn, and the last is 60 / 60.
    var seen: [total + 1]bool = @splat(false);
    var prev: ?studio_overlay.ExportProgressView = null;
    for (views) |v| {
        try std.testing.expectEqual(total, v.frames_total);
        if (prev) |pv| {
            if (v.frames_done != pv.frames_done and v.frames_done != pv.frames_done + 1) {
                std.debug.print("card went from {d} to {d} frames\n", .{ pv.frames_done, v.frames_done });
                return error.TestUnexpectedProgressDraw;
            }
        }
        seen[v.frames_done] = true;
        prev = v;
    }
    for (seen, 0..) |s, n| if (!s) {
        std.debug.print("count {d} / {d} was never drawn\n", .{ n, total });
        return error.TestUnexpectedProgressDraw;
    };
    try std.testing.expectEqual(total, views[views.len - 1].frames_done);
    try std.testing.expectEqual(video_exporter.ExportStage.finishing, views[views.len - 1].stage);
    // Redraw gaps stay within FR-004 on the test clock.
    for (screen.times.items[1..], screen.times.items[0 .. screen.times.items.len - 1]) |t, pt| {
        try std.testing.expect(t - pt >= min_redraw_interval_ns);
        try std.testing.expect(t - pt <= 500 * std.time.ns_per_ms);
    }
    if (video) {
        // 「仕上げ中...」 is redrawn while ffmpeg finishes, with the spinner moving.
        var finishing_draws: usize = 0;
        var ticks = std.AutoHashMap(u32, void).init(gpa);
        defer ticks.deinit();
        for (views) |v| if (v.stage == .finishing) {
            finishing_draws += 1;
            try ticks.put(v.spinner_tick, {});
        };
        try std.testing.expect(finishing_draws >= 2);
        try std.testing.expect(ticks.count() >= 2);
    }
    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

test "RenderParams.skip_mesh draws no 3D: the background, and on the exporting screen the bands and panels under the scrim and the card (011 T086, FR-009)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    // Large enough that the scene area shows above and below the card.
    const w: u32 = 800;
    const h: u32 = 600;

    var ctx = try VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = true,
        .prefer_software = true,
        .width = w,
        .height = h,
    });
    defer ctx.deinit();
    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, default_font_bytes, 512);
    defer overlay.deinit();

    var mesh = soa.SoaMesh.empty;
    defer mesh.deinit(gpa);
    try mesh.appendVertex(gpa, .{ .x = -1, .y = -1, .z = -1, .scalar = 0.0 });
    try mesh.appendVertex(gpa, .{ .x = 1, .y = -1, .z = -1, .scalar = 1.0 });
    try mesh.appendVertex(gpa, .{ .x = 1, .y = 1, .z = -1, .scalar = 2.0 });
    try mesh.appendVertex(gpa, .{ .x = -1, .y = 1, .z = -1, .scalar = 3.0 });
    try mesh.appendVertex(gpa, .{ .x = -1, .y = -1, .z = 1, .scalar = 4.0 });
    try mesh.appendVertex(gpa, .{ .x = 1, .y = -1, .z = 1, .scalar = 5.0 });
    try mesh.appendVertex(gpa, .{ .x = 1, .y = 1, .z = 1, .scalar = 6.0 });
    try mesh.appendVertex(gpa, .{ .x = -1, .y = 1, .z = 1, .scalar = 7.0 });
    try mesh.appendCell(gpa, .hexahedron, &.{ 0, 1, 2, 3, 4, 5, 6, 7 });
    try ctx.uploadSoaMesh(gpa, &mesh);

    // No UI: `false` is the default frame with the mesh, `true` is the background alone.
    try ctx.uploadUiOverlay(null, &.{});
    const plain = try ctx.renderOffscreenFrame(gpa, .{});
    defer gpa.free(plain);
    const plain_false = try ctx.renderOffscreenFrame(gpa, .{ .skip_mesh = false });
    defer gpa.free(plain_false);
    try std.testing.expectEqualSlices(u8, plain, plain_false);
    try std.testing.expect(countNonBackgroundPixels(plain) > 50);
    const bare = try ctx.renderOffscreenFrame(gpa, .{ .skip_mesh = true });
    defer gpa.free(bare);
    try std.testing.expectEqual(@as(usize, 0), countNonBackgroundPixels(bare));

    // The exporting screen (011 FR-009): the menu bar, the toolbar, the panels
    // and the status bar under the scrim, the card over it, and no 3D. Drawn
    // with the frame parameters of `GuiProgressTarget`.
    var state = testUiState(w, h, ctx.display, 1.0);
    state.activity = .exporting;
    const view: studio_overlay.ExportProgressView = .{ .frames_done = 12, .frames_total = 60, .stage = .frames, .spinner_tick = 0 };
    const verts = try overlay.buildExportProgressVertices(state, view);
    try std.testing.expect(verts.len > 0);
    try ctx.uploadUiOverlay(overlay.atlasPtr(), verts);
    const params = studioProgressRenderParams(&overlay, 1.0);
    try std.testing.expect(params.skip_mesh);
    const card = try ctx.renderOffscreenFrame(gpa, params);
    defer gpa.free(card);
    // The same screen with the mesh, to see where the 3D would be.
    var meshed_params = params;
    meshed_params.skip_mesh = false;
    const meshed = try ctx.renderOffscreenFrame(gpa, meshed_params);
    defer gpa.free(meshed);

    const shell = overlay.shellLayout(state);
    const card_rect = overlay.computeLayout(state).export_result_card;
    const vis = shell.scene_visible;
    // Keeps clear of the panel and card shadows.
    const margin: f32 = 32.0;
    const Px = struct {
        fn at(rgba: []const u8, x: f32, y: f32) []const u8 {
            const i = (@as(usize, @intFromFloat(y)) * w + @as(usize, @intFromFloat(x))) * 4;
            return rgba[i .. i + 4];
        }
    };
    // The visible scene area above and below the card: one color, the
    // background under the scrim (the 3D is not drawn).
    const under = Px.at(card, vis.x + vis.w * 0.5, vis.y + margin);
    try std.testing.expect(!std.mem.eql(u8, under, Px.at(bare, vis.x + vis.w * 0.5, vis.y + margin)));
    const bands = [_][2]f32{
        .{ vis.y + margin, card_rect.y - margin },
        .{ card_rect.y + card_rect.h + margin, vis.y + vis.h - margin },
    };
    var mesh_shows = false;
    for (bands) |band| {
        try std.testing.expect(band[0] < band[1]);
        var y = band[0];
        while (y < band[1]) : (y += 1.0) {
            var x = vis.x + margin;
            while (x < vis.x + vis.w - margin) : (x += 1.0) {
                if (!std.mem.eql(u8, under, Px.at(card, x, y))) {
                    std.debug.print("exporting screen: the scene area is not one color at {d}, {d}\n", .{ x, y });
                    return error.TestUnexpectedResult;
                }
                if (!std.mem.eql(u8, under, Px.at(meshed, x, y))) mesh_shows = true;
            }
        }
    }
    try std.testing.expect(mesh_shows);
    // The card, the bands and the panels are drawn: each differs from the scene area.
    const left = shell.left_panel orelse return error.TestExpectedLeftPanel;
    const right = shell.right_panel orelse return error.TestExpectedRightPanel;
    const drawn = [_]struct { what: []const u8, x: f32, y: f32 }{
        .{ .what = "card", .x = card_rect.x + card_rect.w * 0.5, .y = card_rect.y + 8.0 },
        .{ .what = "menu bar", .x = shell.menu_bar.x + shell.menu_bar.w - 4.0, .y = shell.menu_bar.y + 2.0 },
        .{ .what = "toolbar", .x = shell.toolbar.x + shell.toolbar.w * 0.5, .y = shell.toolbar.y + 2.0 },
        .{ .what = "left panel", .x = left.x + 4.0, .y = left.y + left.h - 4.0 },
        .{ .what = "right panel", .x = right.x + right.w - 4.0, .y = right.y + right.h - 4.0 },
        .{ .what = "status bar", .x = shell.status_bar.x + shell.status_bar.w * 0.5, .y = shell.status_bar.y + 2.0 },
    };
    for (drawn) |d| {
        if (std.mem.eql(u8, under, Px.at(card, d.x, d.y))) {
            std.debug.print("exporting screen: no {s} at {d}, {d}\n", .{ d.what, d.x, d.y });
            return error.TestUnexpectedResult;
        }
    }
    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

test "T086 (green in T089): 「読み込み中」 while the worker is busy or a layer is being added, 「書き出し中」 during the export (FR-009, research.md 7)" {
    const A = studio_overlay.UiSnapshotState.Activity;
    try std.testing.expectEqual(A.ready, studioActivity(false, false, 1, false));
    try std.testing.expectEqual(A.loading, studioActivity(false, true, 1, false));
    try std.testing.expectEqual(A.loading, studioActivity(false, false, 1, true));
    try std.testing.expectEqual(A.loading, studioActivity(false, true, 1, true));
    // The export screen says 「書き出し中」 whatever the worker does.
    try std.testing.expectEqual(A.exporting, studioActivity(true, false, 1, false));
    try std.testing.expectEqual(A.exporting, studioActivity(true, true, 1, true));
}

test "T089 fix: no data is 「準備完了」 even while the worker re-claims its request (FR-009, T094 finding 1)" {
    const A = studio_overlay.UiSnapshotState.Activity;
    // With no layer the worker drops the request at once without catching up
    // (`studioWorkerMain`), so it is busy for part of every loop: not loading.
    try std.testing.expectEqual(A.ready, studioActivity(false, true, 0, false));
    try std.testing.expectEqual(A.ready, studioActivity(false, false, 0, false));
    // Adding a layer to an empty window is loading (FR-009).
    try std.testing.expectEqual(A.loading, studioActivity(false, true, 0, true));
    try std.testing.expectEqual(A.exporting, studioActivity(true, true, 0, false));
}

test "T086 (green in T089): the memory is read once a second, and the status bar is drawn again only when the MB value changed (FR-009, research.md 7)" {
    const s = std.time.ns_per_s;
    // Never read: read now.
    try std.testing.expect(studioMemoryPoll(null, 0, null, null).query);
    try std.testing.expect(studioMemoryPoll(null, 5 * s, null, null).query);
    // Once a second.
    try std.testing.expect(!studioMemoryPoll(0, s - 1, 100, 100).query);
    try std.testing.expect(studioMemoryPoll(0, s, 100, 100).query);
    try std.testing.expect(studioMemoryPoll(0, 3 * s, 100, 100).query);
    try std.testing.expect(!studioMemoryPoll(2 * s, 2 * s + s / 2, 100, 100).query);
    // Drawn again only when the shown value changes (「メモリ: —」 is `null`).
    try std.testing.expect(!studioMemoryPoll(0, s, 100, 100).redraw);
    try std.testing.expect(studioMemoryPoll(0, s, 100, 101).redraw);
    try std.testing.expect(studioMemoryPoll(0, s, null, 100).redraw);
    try std.testing.expect(studioMemoryPoll(0, s, 100, null).redraw);
    try std.testing.expect(!studioMemoryPoll(0, s, null, null).redraw);
}

test "T089: 「グリッド床を表示」 and 「境界ボックスを表示」 turn DisplayConfig.show_grid_floor and show_bounds_box on and off, one at a time (FR-014, FR-015)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    const steps = try testWriteGuiCubeSeries(io, gpa, root, 1);
    defer testFreePaths(gpa, steps);
    var env: GuiExportTestEnv = undefined;
    try env.init(io, gpa, steps);
    defer env.deinit();
    var host: StudioHost = .{};
    defer host.dropUndo(gpa);
    var has_dataset = true;
    var has_fitted_cam = true;

    try std.testing.expect(!env.ctx.display.show_grid_floor and !env.ctx.display.show_bounds_box);
    const Want = struct { cmd: menu_model.Command, grid: bool, box: bool };
    const seq = [_]Want{
        .{ .cmd = .toggle_grid_floor, .grid = true, .box = false },
        .{ .cmd = .toggle_bounds_box, .grid = true, .box = true },
        .{ .cmd = .toggle_grid_floor, .grid = false, .box = true },
        .{ .cmd = .toggle_bounds_box, .grid = false, .box = false },
    };
    for (seq) |want| {
        try handleStudioUiAction(&env.ctx, io, gpa, .{ .command = want.cmd }, &env.overlay, &env.ctrl, &env.loader, &env.cam, &host, env.text(), &has_dataset, &has_fitted_cam);
        try std.testing.expectEqual(want.grid, env.ctx.display.show_grid_floor);
        try std.testing.expectEqual(want.box, env.ctx.display.show_bounds_box);
    }
    try std.testing.expectEqual(@as(u32, 0), env.ctx.validationErrorCount());
}

test "013 T030: 「表示」→「比較サマリを表示」 turns comparison.show_compare_hud off and on through the host (FR-018)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    var env: GuiExportTestEnv = undefined;
    try testT087PlateLayers(&env, io, gpa, tmp.dir, root);
    defer env.deinit();
    var host: StudioHost = .{};
    defer host.dropUndo(gpa);

    try std.testing.expect(env.loader.layers.comparison.show_compare_hud);
    for ([_]bool{ false, true }) |want| {
        var rows: StudioLayerRows = .{};
        rows.refresh(&env.loader.layers);
        var st = testUiState(1280, 720, .{}, 1.0);
        st.has_dataset = true;
        st.layers = rows.view();
        st.layer_count = rows.count;
        st.comparison = env.loader.layers.comparison;
        // Open 「表示」 and press the item, as the pointer does.
        const view_r = env.overlay.uiControlRect(st, .{ .menu = .view }).?;
        _ = env.overlay.handlePointerDown(view_r.x + view_r.w * 0.5, view_r.y + view_r.h * 0.5, st);
        _ = env.overlay.handlePointerUp(view_r.x + view_r.w * 0.5, view_r.y + view_r.h * 0.5, st);
        const item_r = env.overlay.uiControlRect(st, .{ .command = .toggle_compare_hud }).?;
        const down = env.overlay.handlePointerDown(item_r.x + item_r.w * 0.5, item_r.y + item_r.h * 0.5, st);
        _ = env.overlay.handlePointerUp(item_r.x + item_r.w * 0.5, item_r.y + item_r.h * 0.5, st);
        try std.testing.expectEqual(studio_overlay.UiAction.toggle_compare_hud, down.action);
        try testT087Act(&env, &host, down.action);
        try std.testing.expectEqual(want, env.loader.layers.comparison.show_compare_hud);
    }
    try std.testing.expectEqual(@as(u32, 0), env.ctx.validationErrorCount());
}

test "013 T032: the panels, the four kinds of preferences and both lists draw with no validation error at 800x600, 960x540 and 1280x720 by 1.0, 1.25, 1.5 and 2.0, scrolled to the start and to the end, on llvmpipe (FR-019, SC-011-2)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var ctx = try VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = true,
        .prefer_software = true,
        .width = 64,
        .height = 64,
    });
    defer ctx.deinit();
    const rows = [_]studio_overlay.LayerRowView{
        .{ .id = 1, .name = "a.vtu", .visible = true, .representation = .auto, .step_count = 10, .active = true },
        .{ .id = 2, .name = "b.vtu", .visible = true, .representation = .surface, .step_count = 10, .active = false },
    };
    // More choices than the rows shown, one name too long for its button.
    var scalars: [10]studio_overlay.ScalarChoice = undefined;
    var times: [10]studio_overlay.TimeAxisChoice = undefined;
    const names = [_][]const u8{ "pressure_coefficient_time_averaged_over_last_cycle", "v1", "v2", "v3", "v4", "v5", "v6", "v7", "v8", "v9" };
    for (names, &scalars, &times) |name, *s, *t| {
        s.* = .{ .domain = .point, .name = name };
        t.* = .{ .kind = .csv_column, .name = name };
    }
    const sizes = [_][2]u32{ .{ 800, 600 }, .{ 960, 540 }, .{ 1280, 720 } };
    const scales = [_]f32{ 1.0, 1.25, 1.5, 2.0 };
    var frames: u32 = 0;
    for (sizes) |size| for (scales) |scale| for (std.enums.values(studio_overlay.StudioOverlay.FitScene)) |scene| for ([_]bool{ false, true }) |to_end| {
        errdefer std.debug.print("T032 {d}x{d}@{d} {t} to_end={}\n", .{ size[0], size[1], scale, scene, to_end });
        const w: u32 = @intFromFloat(@round(@as(f32, @floatFromInt(size[0])) * scale));
        const h: u32 = @intFromFloat(@round(@as(f32, @floatFromInt(size[1])) * scale));
        var st = testUiState(w, h, ctx.display, scale);
        st.total_steps = 10;
        st.layers = &rows;
        st.layer_count = rows.len;
        st.scalar_choices = &scalars;
        st.time_axis_choices = &times;
        st.wide_lines_supported = ctx.supportsWideLines();
        var overlay = try studio_overlay.StudioOverlay.init(io, gpa, default_font_bytes, 1024);
        defer overlay.deinit();
        try std.testing.expect(try overlay.openFitScene(scene, st, to_end));
        const verts = try overlay.buildVertices(st);
        try ctx.ensureOffscreenExtent(w, h);
        try ctx.uploadUiOverlay(overlay.atlasPtr(), verts);
        const frame = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = .{} });
        gpa.free(frame);
        try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
        frames += 1;
    };
    try std.testing.expectEqual(@as(u32, 3 * 4 * 7 * 2), frames);
}

test "013 T024: while the preferences are open, studioModalOpen is true and the menu shortcuts (Ctrl+O) do not run; Esc closes them (FR-014)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    const steps = try testWriteGuiCubeSeries(io, gpa, root, 1);
    defer testFreePaths(gpa, steps);
    var env: GuiExportTestEnv = undefined;
    try env.init(io, gpa, steps);
    defer env.deinit();
    var host: StudioHost = .{};
    defer host.dropUndo(gpa);

    var st = testUiState(1280, 720, .{}, 1.0);
    st.has_dataset = true;
    for ([_]menu_model.Command{ .open_settings, .open_background }) |cmd| {
        errdefer std.debug.print("  ^ T024 {s}\n", .{@tagName(cmd)});
        try std.testing.expect(!studioModalOpen(&env.overlay));
        try std.testing.expectEqual(StudioKeyAction{ .command = .open_file }, testT064Key(.character, 'o', .{ .ctrl = true }, .linux, studioModalOpen(&env.overlay), false, false));
        // Menu, gear and Ctrl+, : the overlay opens the screen itself.
        const act = env.overlay.runKeyCommand(cmd, st);
        try std.testing.expect(env.overlay.isPreferencesOpen());
        try testT087Act(&env, &host, act);
        try std.testing.expect(studioModalOpen(&env.overlay));
        try std.testing.expect(testT064Key(.character, 'o', .{ .ctrl = true }, .linux, studioModalOpen(&env.overlay), false, false) != .command);
        // Esc closes the screen and the shortcuts work again.
        try std.testing.expect(env.overlay.handleEscape());
        try std.testing.expect(!env.overlay.isPreferencesOpen());
        try std.testing.expect(!studioModalOpen(&env.overlay));
    }
}

/// Presses `control` of `env.overlay` (down, then up) the way the pointer
/// does, and returns the action of the press (`.none` when neither gave one).
fn test013Press(env: *GuiExportTestEnv, st: studio_overlay.UiSnapshotState, control: studio_overlay.UiControl) !studio_overlay.UiAction {
    const r = env.overlay.uiControlRect(st, control) orelse return error.TestControlNotShown;
    const x = r.x + r.w * 0.5;
    const y = r.y + r.h * 0.5;
    const down = env.overlay.handlePointerDown(x, y, st);
    const up = env.overlay.handlePointerUp(x, y, st);
    return if (down.action != .none) down.action else up.action;
}

/// The Studio loop's snapshot of `env` with its layers, playback and display.
fn test013State(env: *GuiExportTestEnv, rows: *StudioLayerRows) studio_overlay.UiSnapshotState {
    rows.refresh(&env.loader.layers);
    const pb = env.ctrl.playbackSnapshot();
    var st = testUiState(1280, 720, env.ctx.display, 1.0);
    st.has_dataset = true;
    st.layers = rows.view();
    st.layer_count = rows.count;
    st.comparison = env.loader.layers.comparison;
    st.fps = pb.fps;
    st.loop_enabled = pb.loop_enabled;
    return st;
}

test "013 T024: the parts of the preferences reach the host: fps and loop to ctrl, the display switches to DisplayConfig and the comparison (FR-014, FR-015)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    var env: GuiExportTestEnv = undefined;
    try testT087PlateLayers(&env, io, gpa, tmp.dir, root);
    defer env.deinit();
    var host: StudioHost = .{};
    defer host.dropUndo(gpa);
    var rows: StudioLayerRows = .{};

    // 再生: fps 5 (the first choice) and the loop switch.
    try testT087Act(&env, &host, env.overlay.runKeyCommand(.open_settings, test013State(&env, &rows)));
    try std.testing.expect(env.overlay.isPreferencesOpen());
    _ = try test013Press(&env, test013State(&env, &rows), .{ .prefs = .{ .category = .playback } });
    const fps_act = try test013Press(&env, test013State(&env, &rows), .{ .prefs = .{ .fps = 0 } });
    try std.testing.expect(std.meta.eql(studio_overlay.UiAction{ .set_fps = studio_overlay.fps_popup_presets[0] }, fps_act));
    try testT087Act(&env, &host, fps_act);
    try std.testing.expectEqual(studio_overlay.fps_popup_presets[0], env.ctrl.playbackSnapshot().fps);
    const loop_before = env.ctrl.playbackSnapshot().loop_enabled;
    const loop_act = try test013Press(&env, test013State(&env, &rows), .{ .prefs = .{ .toggle = .loop } });
    try std.testing.expectEqual(studio_overlay.UiAction.toggle_loop, loop_act);
    try testT087Act(&env, &host, loop_act);
    try std.testing.expectEqual(!loop_before, env.ctrl.playbackSnapshot().loop_enabled);

    // 表示: grid floor, bounding box and the comparison summary.
    _ = try test013Press(&env, test013State(&env, &rows), .{ .prefs = .{ .category = .display } });
    try std.testing.expect(!env.ctx.display.show_grid_floor and !env.ctx.display.show_bounds_box);
    for ([_]studio_overlay.UiControl{ .{ .prefs = .{ .toggle = .grid_floor } }, .{ .prefs = .{ .toggle = .bounds_box } } }) |control| {
        const act = try test013Press(&env, test013State(&env, &rows), control);
        try testT087Act(&env, &host, act);
    }
    try std.testing.expect(env.ctx.display.show_grid_floor and env.ctx.display.show_bounds_box);
    try std.testing.expect(env.loader.layers.comparison.show_compare_hud);
    const hud_act = try test013Press(&env, test013State(&env, &rows), .{ .prefs = .{ .toggle = .compare_hud } });
    try std.testing.expectEqual(studio_overlay.UiAction.toggle_compare_hud, hud_act);
    try testT087Act(&env, &host, hud_act);
    try std.testing.expect(!env.loader.layers.comparison.show_compare_hud);
    // The screen stays open through the presses.
    try std.testing.expect(env.overlay.isPreferencesOpen());
    try std.testing.expectEqual(@as(u32, 0), env.ctx.validationErrorCount());
}

/// Wide plate x 0..4, y 0..1 at z = 0 (SC-011-12).
const test_plate_box: soa.BoundingBox = .{ .min = .{ 0, 0, 0 }, .max = .{ 4, 1, 0 } };

/// `test_plate_box` as a legacy VTK file with one quad.
fn testWritePlateVtk(io: std.Io, dir: std.Io.Dir, name: []const u8) !void {
    try dir.writeFile(io, .{ .sub_path = name, .data =
        \\# vtk DataFile Version 3.0
        \\plate
        \\ASCII
        \\DATASET POLYDATA
        \\POINTS 4 float
        \\0 0 0
        \\4 0 0
        \\4 1 0
        \\0 1 0
        \\POLYGONS 1 5
        \\4 0 1 2 3
        \\POINT_DATA 4
        \\SCALARS s float 1
        \\LOOKUP_TABLE default
        \\0 1 2 3
        \\
    });
}

/// `test_plate_box` as a mesh for the GPU slots.
fn testPlateMesh(gpa: std.mem.Allocator) !soa.SoaMesh {
    var mesh = soa.SoaMesh.empty;
    errdefer mesh.deinit(gpa);
    try mesh.appendVertex(gpa, .{ .x = 0, .y = 0, .z = 0, .scalar = 0.0 });
    try mesh.appendVertex(gpa, .{ .x = 4, .y = 0, .z = 0, .scalar = 1.0 });
    try mesh.appendVertex(gpa, .{ .x = 4, .y = 1, .z = 0, .scalar = 2.0 });
    try mesh.appendVertex(gpa, .{ .x = 0, .y = 1, .z = 0, .scalar = 3.0 });
    try mesh.appendCell(gpa, .quad, &.{ 0, 1, 2, 3 });
    return mesh;
}

/// Two plate layers side by side, as the Studio has them once the worker
/// uploaded their first step: `a.vtk` (layer 0) and `b.vtk` in `root`, both
/// plates in the GPU slots.
fn testT087PlateLayers(env: *GuiExportTestEnv, io: std.Io, gpa: std.mem.Allocator, dir: std.Io.Dir, root: []const u8) !void {
    try testWritePlateVtk(io, dir, "a.vtk");
    try testWritePlateVtk(io, dir, "b.vtk");
    const a = try std.fs.path.join(gpa, &.{ root, "a.vtk" });
    defer gpa.free(a);
    const b = try std.fs.path.join(gpa, &.{ root, "b.vtk" });
    defer gpa.free(b);
    try env.init(io, gpa, &[_][]const u8{a});
    errdefer env.deinit();
    _ = try env.loader.addLayerFromPaths(&[_][]const u8{b}, &env.ctrl);
    try testRunStudioWorker(&env.ctrl, &env.loader);
    env.loader.layers.comparison.layout = .side_by_side;
    var plate = try testPlateMesh(gpa);
    defer plate.deinit(gpa);
    try env.ctx.ensureSlotCount(2);
    for (0..2) |i| {
        try env.ctx.uploadSoaMeshToSlot(gpa, i, &plate);
        try env.ctx.setSlotVisible(i, true);
    }
}

/// Runs `act` the way the event loop does.
fn testT087Act(env: *GuiExportTestEnv, host: *StudioHost, act: studio_overlay.UiAction) !void {
    var has_dataset = true;
    var has_fitted_cam = true;
    try handleStudioUiAction(&env.ctx, env.io, env.gpa, act, &env.overlay, &env.ctrl, &env.loader, &env.cam, host, env.text(), &has_dataset, &has_fitted_cam);
}

/// Runs the request `host.pending_export` the way the event loop does after
/// the 「書き出し中...」 frame, keeping it as `pending_fallback` when the
/// export ends in `confirm_fallback` (`012` FR-004).
fn test012RunPending(env: *GuiExportTestEnv, host: *StudioHost) !StudioExportExit {
    const req = host.pending_export orelse return error.TestExpectedPendingExport;
    host.pending_export = null;
    var clk: TestProgressClock = .{ .step_ns = 40_000_000 };
    var screen: TestProgressScreen = .{ .gpa = env.gpa, .clock = &clk };
    defer screen.deinit();
    var p = screen.presenter();
    const exit = exportFromStudioModal(&env.ctx, &p, env.io, env.gpa, req, &env.overlay, &env.ctrl, &env.loader, &env.cam, env.text(), 64, 64, host.ffmpeg_candidates);
    if (exit.fallback_prompt) host.pending_fallback = req;
    return exit;
}

/// ［書き出し］ in the export modal: the overlay shows 「書き出し中...」 and
/// returns its request, which the host handles.
fn test012Submit(env: *GuiExportTestEnv, host: *StudioHost) !void {
    const req: studio_overlay.ExportRequest = .{
        .settings = env.overlay.export_settings,
        .dir = env.overlay.exportDir(),
        .file_name = env.overlay.exportFileName(),
    };
    env.overlay.beginExportProgress();
    try testT087Act(env, host, .{ .export_media = req });
}

/// Nothing named `name` (file or folder) is in `dir`.
fn test012Absent(io: std.Io, dir: std.Io.Dir, name: []const u8) !void {
    errdefer std.debug.print("{s} exists\n", .{name});
    try std.testing.expectError(error.FileNotFound, dir.statFile(io, name, .{}));
}

test "021 FR-004: the GUI prompt names a PATH without ffmpeg.exe (StudioWindowOptions.ffmpeg_path_missing)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    try tmp.dir.createDirPath(io, "data");
    try tmp.dir.createDirPath(io, "out");
    const data_dir = try std.fs.path.join(gpa, &.{ root, "data" });
    defer gpa.free(data_dir);
    const out_dir = try std.fs.path.join(gpa, &.{ root, "out" });
    defer gpa.free(out_dir);
    const steps = try testWriteGuiCubeSeries(io, gpa, data_dir, 3);
    defer testFreePaths(gpa, steps);

    var env: GuiExportTestEnv = undefined;
    try env.init(io, gpa, steps);
    defer env.deinit();
    // As `runStudioWindow` builds it from `StudioWindowOptions` (Windows, nothing bundled).
    const opts: StudioWindowOptions = .{ .ffmpeg_candidates = &.{}, .ffmpeg_path_missing = true };
    var host: StudioHost = .{ .ffmpeg_candidates = opts.ffmpeg_candidates, .ffmpeg_path_missing = opts.ffmpeg_path_missing };
    defer host.dropUndo(gpa);

    env.overlay.openExportModal(.video);
    env.overlay.export_settings.setFormat(.mp4);
    try env.overlay.setExportDir(out_dir);
    try env.overlay.setExportFileName("clip");
    try test012Submit(&env, &host);
    try std.testing.expectEqual(studio_overlay.ExportModalPhase.confirm_fallback, env.overlay.exportModalPhase());
    const prompt = env.overlay.export_fallback.?;
    try std.testing.expectEqual(video_exporter.FallbackReason.ffmpeg_not_found, prompt.reason);
    try std.testing.expectEqual(@as(u8, 0), prompt.tried_count);
    try std.testing.expect(prompt.path_missing);
    try std.testing.expectEqual(@as(usize, 1), prompt.lineCount());
}

test "GUI export asks before a video no ffmpeg can encode: PNG sequence, ［やめる］・Esc・scrim keep the settings, a failure in the middle asks again (012 T011, FR-001..FR-004, SC-001)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    try tmp.dir.createDirPath(io, "data");
    try tmp.dir.createDirPath(io, "out");
    const data_dir = try std.fs.path.join(gpa, &.{ root, "data" });
    defer gpa.free(data_dir);
    const out_dir = try std.fs.path.join(gpa, &.{ root, "out" });
    defer gpa.free(out_dir);
    var out = try tmp.dir.openDir(io, "out", .{});
    defer out.close(io);
    const steps = try testWriteGuiCubeSeries(io, gpa, data_dir, 3);
    defer testFreePaths(gpa, steps);

    var env: GuiExportTestEnv = undefined;
    try env.init(io, gpa, steps);
    defer env.deinit();
    const missing = [_]ffmpeg_locator.Candidate{
        .{ .path = "/nonexistent/zvr-012/ffmpeg", .source = .bundled },
        .{ .path = "/nonexistent/zvr-012/bin/ffmpeg", .source = .path },
    };
    var host: StudioHost = .{ .ffmpeg_candidates = &missing };
    defer host.dropUndo(gpa);
    const ui = testUiState(1280, 720, .{}, 1.0);

    env.overlay.openExportModal(.video);
    env.overlay.export_settings.setFormat(.mp4);
    env.overlay.export_settings.crf = 30;
    try env.overlay.setExportDir(out_dir);
    try env.overlay.setExportFileName("clip");
    const settings_before = env.overlay.export_settings;

    // Not usable: asks; nothing is rendered (no export pending) or written.
    try test012Submit(&env, &host);
    try std.testing.expectEqual(studio_overlay.ExportModalPhase.confirm_fallback, env.overlay.exportModalPhase());
    try std.testing.expect(host.pending_export == null);
    try std.testing.expect(host.pending_fallback != null);
    const prompt = env.overlay.export_fallback.?;
    try std.testing.expectEqual(video_exporter.FallbackReason.ffmpeg_not_found, prompt.reason);
    try std.testing.expectEqual(@as(u8, 2), prompt.tried_count);
    try std.testing.expectEqualStrings("/nonexistent/zvr-012/bin/ffmpeg", prompt.tried[1].path);
    try std.testing.expectEqual(settings_before.video_codec, prompt.codec);
    try test012Absent(io, out, "clip.mp4");
    try test012Absent(io, out, "clip_frames");
    // A modal: shortcuts do not run (Ctrl+O), Esc goes to the prompt.
    try std.testing.expect(studioModalOpen(&env.overlay));
    try std.testing.expect(testT064Key(.character, 'o', .{ .ctrl = true }, .linux, studioModalOpen(&env.overlay), false, false) != .command);
    try std.testing.expectEqual(StudioEscapeTarget.export_result, studioEscapeTarget(.confirm_fallback, false, false, false));

    // ［やめる］, Esc, and the scrim: back to the settings, kept as they were.
    const Cancel = enum { button, escape, scrim };
    for (std.enums.values(Cancel)) |how| {
        if (env.overlay.exportModalPhase() != .confirm_fallback) try test012Submit(&env, &host);
        try std.testing.expectEqual(studio_overlay.ExportModalPhase.confirm_fallback, env.overlay.exportModalPhase());
        const card = env.overlay.exportResultCard(env.overlay.computeLayout(ui));
        switch (how) {
            .button => {
                const r = studio_overlay.StudioOverlay.pickerCloseRect(card);
                const down = env.overlay.handlePointerDown(r.x + r.w * 0.5, r.y + r.h * 0.5, ui);
                _ = env.overlay.handlePointerUp(r.x + r.w * 0.5, r.y + r.h * 0.5, ui);
                try std.testing.expect(down.action == .none and down.visual_changed);
            },
            .escape => try std.testing.expect(env.overlay.handleEscape()),
            .scrim => {
                const down = env.overlay.handlePointerDown(4.0, 4.0, ui);
                _ = env.overlay.handlePointerUp(4.0, 4.0, ui);
                try std.testing.expect(down.action == .none and down.visual_changed);
            },
        }
        errdefer std.debug.print("cancel by {t}\n", .{how});
        try std.testing.expectEqual(studio_overlay.ExportModalPhase.configuring, env.overlay.exportModalPhase());
        try std.testing.expect(env.overlay.isExportModalOpen());
        try std.testing.expectEqual(settings_before, env.overlay.export_settings);
        try std.testing.expectEqualStrings(out_dir, env.overlay.exportDir());
        try std.testing.expectEqualStrings("clip", env.overlay.exportFileName());
        try std.testing.expect(host.pending_export == null);
        try test012Absent(io, out, "clip.mp4");
        try test012Absent(io, out, "clip_frames");
    }

    // ［連番PNG で書き出す］: the same request as a PNG sequence, `clip_frames`.
    try test012Submit(&env, &host);
    {
        const card = env.overlay.exportResultCard(env.overlay.computeLayout(ui));
        const r = studio_overlay.StudioOverlay.exportFallbackAcceptRect(card);
        const down = env.overlay.handlePointerDown(r.x + r.w * 0.5, r.y + r.h * 0.5, ui);
        _ = env.overlay.handlePointerUp(r.x + r.w * 0.5, r.y + r.h * 0.5, ui);
        try std.testing.expect(down.action == .export_fallback_accept);
        try testT087Act(&env, &host, down.action);
    }
    try std.testing.expectEqual(studio_overlay.ExportModalPhase.exporting_progress, env.overlay.exportModalPhase());
    try std.testing.expect(host.pending_fallback == null);
    try std.testing.expectEqual(video_exporter.ExportFormat.png_sequence, host.pending_export.?.settings.format);
    const seq_exit = try test012RunPending(&env, &host);
    try std.testing.expect(!seq_exit.fallback_prompt);
    const seq_path = try env.expectCompleted("accept");
    try std.testing.expectEqualStrings("clip_frames", std.fs.path.basename(seq_path));
    try std.testing.expect(testFrameExists(io, seq_path, 3, 0));
    try test012Absent(io, out, "clip.mp4");
    // The modal's own settings stay MP4.
    try std.testing.expectEqual(video_exporter.ExportFormat.mp4, env.overlay.export_settings.format);
    env.overlay.dismissExportResult();

    if (builtin.os.tag != .linux) return;

    // Usable: as before (no question, the video is written).
    const fake_ok = try std.fs.path.join(gpa, &.{ root, "ffmpeg_ok" });
    defer gpa.free(fake_ok);
    try video_exporter.writeFakeFfmpeg(io, fake_ok, test_ffmpeg_keep_args);
    const ok = [_]ffmpeg_locator.Candidate{.{ .path = fake_ok, .source = .option }};
    host.ffmpeg_candidates = &ok;
    env.overlay.openExportModal(.video);
    try env.overlay.setExportFileName("good");
    try test012Submit(&env, &host);
    try std.testing.expectEqual(studio_overlay.ExportModalPhase.exporting_progress, env.overlay.exportModalPhase());
    try std.testing.expectEqual(video_exporter.ExportFormat.mp4, host.pending_export.?.settings.format);
    _ = try test012RunPending(&env, &host);
    const video = try env.expectCompleted("usable");
    try std.testing.expectEqualStrings("good.mp4", std.fs.path.basename(video));
    env.overlay.dismissExportResult();

    // Usable but no H.265 encoder: encoder_unavailable, naming the codec.
    env.overlay.openExportModal(.video);
    try std.testing.expect(env.overlay.export_settings.setCodec(.h265));
    try test012Submit(&env, &host);
    try std.testing.expectEqual(studio_overlay.ExportModalPhase.confirm_fallback, env.overlay.exportModalPhase());
    try std.testing.expectEqual(video_exporter.FallbackReason.encoder_unavailable, env.overlay.export_fallback.?.reason);
    try std.testing.expectEqual(video_exporter.VideoCodec.h265, env.overlay.export_fallback.?.codec);
    try std.testing.expectEqual(@as(u8, 1), env.overlay.export_fallback.?.tried_count);
    env.overlay.dismissExportResult();
    try std.testing.expect(env.overlay.export_settings.setCodec(.av1));

    // ffmpeg fails in the middle: asks again (ffmpeg_failed), the partial
    // video is gone; ［連番PNG で書き直す］ writes `broken_frames`.
    const fake_fail = try std.fs.path.join(gpa, &.{ root, "ffmpeg_fail" });
    defer gpa.free(fake_fail);
    try video_exporter.writeFakeFfmpeg(io, fake_fail, ": > \"$out\"\nhead -c 100000 > /dev/null\nexit 1");
    const failing = [_]ffmpeg_locator.Candidate{.{ .path = fake_fail, .source = .env }};
    host.ffmpeg_candidates = &failing;
    try env.overlay.setExportFileName("broken");
    try test012Submit(&env, &host);
    try std.testing.expectEqual(studio_overlay.ExportModalPhase.exporting_progress, env.overlay.exportModalPhase());
    const fail_exit = try test012RunPending(&env, &host);
    try std.testing.expect(fail_exit.fallback_prompt);
    try std.testing.expectEqual(studio_overlay.ExportModalPhase.confirm_fallback, env.overlay.exportModalPhase());
    const failed_prompt = env.overlay.export_fallback.?;
    try std.testing.expectEqual(video_exporter.FallbackReason.ffmpeg_failed, failed_prompt.reason);
    try std.testing.expectEqual(@as(u8, 1), failed_prompt.tried_count);
    try std.testing.expectEqualStrings(fake_fail, failed_prompt.tried[0].path);
    try test012Absent(io, out, "broken.mp4");
    try test012Absent(io, out, "broken_frames");
    try testT087Act(&env, &host, .export_fallback_accept);
    _ = try test012RunPending(&env, &host);
    const rewritten = try env.expectCompleted("rewrite");
    try std.testing.expectEqualStrings("broken_frames", std.fs.path.basename(rewritten));
    try test012Absent(io, out, "broken.mp4");
    try std.testing.expectEqual(@as(u32, 0), env.ctx.validationErrorCount());
}

test "GUI video into a folder without write permission shows the EXP-020 sentence, not the PNG-sequence prompt, and starts no ffmpeg (012 T049, FR-028)" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    // `chmod` does not stop root.
    if (std.os.linux.geteuid() == 0) {
        std.debug.print("012 T049 GUI permission: 未確認（root では chmod が効かない）\n", .{});
        return;
    }
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    try tmp.dir.createDirPath(io, "data");
    _ = try tmp.dir.createDirPathStatus(io, "ro", .fromMode(0o555));
    const data_dir = try std.fs.path.join(gpa, &.{ root, "data" });
    defer gpa.free(data_dir);
    const ro_dir = try std.fs.path.join(gpa, &.{ root, "ro" });
    defer gpa.free(ro_dir);
    var ro = try tmp.dir.openDir(io, "ro", .{});
    defer ro.close(io);
    const steps = try testWriteGuiCubeSeries(io, gpa, data_dir, 3);
    defer testFreePaths(gpa, steps);
    const fake = try std.fs.path.join(gpa, &.{ root, "ffmpeg" });
    defer gpa.free(fake);
    const mark = try std.fs.path.join(gpa, &.{ root, "ffmpeg-started" });
    defer gpa.free(mark);
    try video_exporter.writeMarkingFakeFfmpeg(io, gpa, fake, mark);
    const candidates = [_]ffmpeg_locator.Candidate{.{ .path = fake, .source = .option }};

    var env: GuiExportTestEnv = undefined;
    try env.init(io, gpa, steps);
    defer env.deinit();
    var host: StudioHost = .{ .ffmpeg_candidates = &candidates };
    defer host.dropUndo(gpa);

    // ［書き出し］: the failure modal with the sentence, no prompt, no export.
    env.overlay.openExportModal(.video);
    env.overlay.export_settings.setFormat(.mp4);
    try env.overlay.setExportDir(ro_dir);
    try env.overlay.setExportFileName("clip");
    try test012Submit(&env, &host);
    if (host.pending_export != null) _ = try test012RunPending(&env, &host);
    {
        errdefer std.debug.print("submit: {t}: {s}\n", .{ env.overlay.exportModalPhase(), env.overlay.export_result_text.items });
        try std.testing.expectEqual(studio_overlay.ExportModalPhase.failed, env.overlay.exportModalPhase());
        const want = try std.fmt.allocPrint(gpa, "保存先に書き込む権限がありません: {s}/clip.mp4（AccessDenied）", .{ro_dir});
        defer gpa.free(want);
        try std.testing.expectEqualStrings(want, env.overlay.export_result_text.items);
    }
    try std.testing.expect(host.pending_fallback == null);
    try std.testing.expect(env.overlay.export_fallback == null);
    try test012Absent(io, ro, "clip.mp4");
    try test012Absent(io, ro, "clip_frames");
    try test012Absent(io, tmp.dir, "ffmpeg-started");
    env.overlay.dismissExportResult();

    // The export body alone (no check at ［書き出し］) fails the same way.
    var settings: studio_overlay.ExportSettings = .{};
    settings.setFormat(.webm);
    env.exportGui(settings, ro_dir, "body", 64, 64, &candidates);
    {
        errdefer std.debug.print("body: {t}: {s}\n", .{ env.overlay.exportModalPhase(), env.overlay.export_result_text.items });
        try std.testing.expectEqual(studio_overlay.ExportModalPhase.failed, env.overlay.exportModalPhase());
        const want = try std.fmt.allocPrint(gpa, "保存先に書き込む権限がありません: {s}/body.webm（AccessDenied）", .{ro_dir});
        defer gpa.free(want);
        try std.testing.expectEqualStrings(want, env.overlay.export_result_text.items);
    }
    try test012Absent(io, ro, "body.webm");
    try test012Absent(io, ro, "body_frames");
    try test012Absent(io, tmp.dir, "ffmpeg-started");
    try std.testing.expectEqual(@as(u32, 0), env.ctx.validationErrorCount());
}

/// Every corner of `box` projects inside a view of `aspect` (|NDC x| and
/// |NDC y| below 1): both ends of the plate are inside the pane.
fn testBoxInsideView(cam: camera.OrbitCamera, box: soa.BoundingBox, aspect: f32) bool {
    const m = cam.viewProjMatrix(aspect);
    for (0..8) |i| {
        const p = [3]f32{
            if (i & 1 == 0) box.min[0] else box.max[0],
            if (i & 2 == 0) box.min[1] else box.max[1],
            if (i & 4 == 0) box.min[2] else box.max[2],
        };
        var clip: [4]f32 = undefined;
        for (0..4) |r| clip[r] = m[r] * p[0] + m[4 + r] * p[1] + m[8 + r] * p[2] + m[12 + r];
        if (!(clip[3] > 0.0)) return false;
        if (!(@abs(clip[0] / clip[3]) < 1.0) or !(@abs(clip[1] / clip[3]) < 1.0)) return false;
    }
    return true;
}

/// The camera frames `box` in a pane of `aspect`, and `host.fit_aspect` is that aspect.
fn testT087ExpectFitted(what: []const u8, cam: camera.OrbitCamera, host: *const StudioHost, box: soa.BoundingBox, aspect: f32) !void {
    if (!testBoxInsideView(cam, box, aspect)) {
        std.debug.print("{s}: the plate leaves a pane of aspect {d} (distance {d})\n", .{ what, aspect, cam.distance });
        return error.TestUnexpectedResult;
    }
    if (host.fit_aspect == null or host.fit_aspect.? != aspect) {
        std.debug.print("{s}: fit_aspect {?d}, want {d}\n", .{ what, host.fit_aspect, aspect });
        return error.TestUnexpectedResult;
    }
}

test "T087 (green in T090): the GUI export factor is fitScale(export aspect) / fitScale(fit_aspect), the smallest pane side by side (FR-032, plan Design 1.1)" {
    const fov = std.math.degreesToRadians(@as(f32, 45.0));
    const k = camera.fitScale;
    const tol: f32 = 1e-6;
    // Both 0.9626 or wider: the screen's distance.
    try std.testing.expectEqual(@as(f32, 1.0), studioExportFitFactor(1280, 720, false, 1, 1.6, fov));
    try std.testing.expectEqual(@as(f32, 1.0), studioExportFitFactor(64, 64, false, 1, 1.0, fov));
    // Never fitted (`null`): the factor is 1, the distance is kept.
    try std.testing.expectEqual(@as(f32, 1.0), studioExportFitFactor(1280, 720, false, 1, null, fov));
    try std.testing.expectEqual(@as(f32, 1.0), studioExportFitFactor(720, 1280, false, 1, null, fov));
    // A portrait export of a screen fitted wide.
    try std.testing.expectApproxEqRel(k(720.0 / 1280.0, fov), studioExportFitFactor(720, 1280, false, 1, 1.6, fov), tol);
    // A wide export of a screen fitted to a 510 x 704 pane.
    const pane: f32 = 510.0 / 704.0;
    try std.testing.expectApproxEqRel(1.0 / k(pane, fov), studioExportFitFactor(1280, 720, false, 1, pane, fov), tol);
    // Side by side: the export's smallest pane (two of 1280 x 720 are narrower than 0.9626).
    const export_pane = studioFitAspect(.{ .x = 0, .y = 0, .w = 1280, .h = 720 }, true, 2);
    try std.testing.expect(export_pane < 0.9626);
    try std.testing.expectApproxEqRel(k(export_pane, fov) / k(pane, fov), studioExportFitFactor(1280, 720, true, 2, pane, fov), tol);
}

test "T087 (green in T090): a wide plate keeps both ends inside the panes of a 1280 x 800 side-by-side window (380 x 704 with the left panel, 496 x 704 without; 013 FR-024, FR-029) on opening data, the view buttons, ［全体表示］, and the layer offset buttons (SC-011-12, FR-032)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    var env: GuiExportTestEnv = undefined;
    try testT087PlateLayers(&env, io, gpa, tmp.dir, root);
    defer env.deinit();
    var host: StudioHost = .{};
    defer host.dropUndo(gpa);
    try std.testing.expectEqual(@as(usize, 2), env.loader.layers.visibleLayerCount());

    for ([_]bool{ true, false }) |left_open| {
        env.overlay.setLeftOpen(left_open);
        const rect = studioSceneRect(&env.overlay, testUiState(1280, 800, .{}, 1.0));
        host.scene_rect = rect;
        const aspect = studioFitAspect(rect, true, 2);
        // The right panel is open: the panes split the area left of it (013
        // FR-024); the closed left panel leaves its band of 28 (FR-029).
        const want: f32 = (if (left_open) @as(f32, 380.0) else 496.0) / 704.0;
        try std.testing.expectApproxEqAbs(want, aspect, 2.0 / 704.0);

        // Opening data.
        host.fit_aspect = null;
        env.cam = studioFitOpened(&env.ctx, &env.loader.layers, test_plate_box, &host);
        try testT087ExpectFitted("opening data", env.cam, &host, env.ctx.unionVisibleBBox().?, aspect);
        // The view buttons.
        for ([_]camera.CameraPreset{ .isometric, .front, .top, .side }) |preset| {
            host.fit_aspect = null;
            try testT087Act(&env, &host, .{ .apply_preset = preset });
            try testT087ExpectFitted(@tagName(preset), env.cam, &host, env.ctx.unionVisibleBBox().?, aspect);
        }
        // ［全体表示］ from the front.
        env.cam = camera.OrbitCamera.fitToBounds(test_plate_box, .front);
        host.fit_aspect = null;
        try testT087Act(&env, &host, .fit_camera);
        try testT087ExpectFitted("fit", env.cam, &host, env.ctx.unionVisibleBBox().?, aspect);
        // ［X 方向に自動配置］ and ［オフセットをリセット］.
        host.fit_aspect = null;
        try testT087Act(&env, &host, .layers_auto_space_x);
        try testT087ExpectFitted("auto space x", env.cam, &host, env.ctx.unionVisibleBBox().?, aspect);
        host.fit_aspect = null;
        try testT087Act(&env, &host, .layers_reset_offsets);
        try testT087ExpectFitted("reset offsets", env.cam, &host, env.ctx.unionVisibleBBox().?, aspect);
    }
    try std.testing.expectEqual(@as(u32, 0), env.ctx.validationErrorCount());
}

test "T087 (green in T090): 「視点を初期に戻す」 returns to the view of opening data at the aspect of the moment and sets fit_aspect; a later left panel change makes the distance follow the aspect (FR-017, FR-032, 013 FR-033)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    var env: GuiExportTestEnv = undefined;
    try testT087PlateLayers(&env, io, gpa, tmp.dir, root);
    defer env.deinit();
    var host: StudioHost = .{};
    defer host.dropUndo(gpa);

    env.overlay.setLeftOpen(true);
    const rect = studioSceneRect(&env.overlay, testUiState(1280, 800, .{}, 1.0));
    host.scene_rect = rect;
    const aspect = studioFitAspect(rect, true, 2);
    const opened = studioFitOpened(&env.ctx, &env.loader.layers, test_plate_box, &host);
    try std.testing.expectEqual(@as(?f32, aspect), host.fit_aspect);

    // Moved away, then back to the view of opening data.
    env.cam = opened;
    env.cam.orbitDrag(40.0, 10.0);
    env.cam.zoomWheel(3.0);
    host.fit_aspect = null;
    try testT087Act(&env, &host, .{ .command = .reset_view });
    try std.testing.expectEqual(opened.target, env.cam.target);
    try std.testing.expectEqual(opened.distance, env.cam.distance);
    try std.testing.expectEqual(opened.yaw_rad, env.cam.yaw_rad);
    try std.testing.expectEqual(opened.pitch_rad, env.cam.pitch_rad);
    try std.testing.expectEqual(@as(?f32, aspect), host.fit_aspect);

    // The left panel closes (013 FR-033, which replaced 「fits nothing
    // again」): the distance follows the wider panes from the fit, and
    // fit_aspect becomes their aspect; target and angles stay.
    const kept = env.cam;
    env.overlay.setLeftOpen(false);
    const wide_rect = studioSceneRect(&env.overlay, testUiState(1280, 800, .{}, 1.0));
    host.scene_rect = wide_rect;
    const wide_aspect = studioFitAspect(wide_rect, true, 2);
    studioFollowAspect(&host, &env.loader.layers, &env.cam, true);
    try std.testing.expectEqual(@as(?f32, wide_aspect), host.fit_aspect);
    try std.testing.expectApproxEqRel(kept.distance * camera.fitScale(wide_aspect, kept.fov_y_rad) / camera.fitScale(aspect, kept.fov_y_rad), env.cam.distance, 1e-6);
    try std.testing.expectEqual(kept.target, env.cam.target);

    // 「視点を初期に戻す」 now fits at the wider panes, as opening data would.
    try std.testing.expect(wide_aspect != aspect);
    var probe_host: StudioHost = .{ .scene_rect = wide_rect };
    const reopened = studioFitOpened(&env.ctx, &env.loader.layers, test_plate_box, &probe_host);
    try testT087Act(&env, &host, .{ .command = .reset_view });
    try std.testing.expectEqual(reopened.distance, env.cam.distance);
    try std.testing.expectEqual(@as(?f32, wide_aspect), host.fit_aspect);
    try std.testing.expectEqual(@as(u32, 0), env.ctx.validationErrorCount());
}

/// PNG bytes of a GUI export of `env.cam` with `fit_aspect` (64 x 64, HUD off).
fn testT087ExportPng(env: *GuiExportTestEnv, root: []const u8, name: []const u8, fit_aspect: ?f32) ![]u8 {
    const unused_ffmpeg = [_]ffmpeg_locator.Candidate{.{ .path = "/nonexistent/ffmpeg", .source = .option }};
    var settings: studio_overlay.ExportSettings = .{};
    settings.setFormat(.png);
    settings.size_choice = .custom;
    settings.custom_width = 64;
    settings.custom_height = 64;
    settings.hud = .{ .colorbar = false, .gizmo = false, .info = false };
    var clk: TestProgressClock = .{ .step_ns = 40_000_000 };
    var screen: TestProgressScreen = .{ .gpa = env.gpa, .clock = &clk };
    defer screen.deinit();
    var p = screen.presenter();
    env.overlay.beginExportProgress();
    _ = exportFromStudioModalFitted(&env.ctx, &p, env.io, env.gpa, .{ .settings = settings, .dir = root, .file_name = name }, &env.overlay, &env.ctrl, &env.loader, &env.cam, fit_aspect, env.text(), 1280, 720, &unused_ffmpeg, false);
    const path = try env.expectCompleted(name);
    return std.Io.Dir.cwd().readFileAlloc(env.io, path, env.gpa, .limited(1024 * 1024));
}

test "T087 (green in T090): a GUI export multiplies the screen camera's distance by fitScale(export) / fitScale(fit_aspect) (FR-032, plan Design 1.1)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    try testWritePlateVtk(io, tmp.dir, "a.vtk");
    const a = try std.fs.path.join(gpa, &.{ root, "a.vtk" });
    defer gpa.free(a);
    var env: GuiExportTestEnv = undefined;
    try env.init(io, gpa, &[_][]const u8{a});
    defer env.deinit();

    // The screen camera fitted to a 510 x 704 pane, exported at 64 x 64.
    const pane: f32 = 510.0 / 704.0;
    const fitted = camera.OrbitCamera.fitToBoundsAspect(test_plate_box, .front, pane);
    const factor = camera.fitScale(1.0, fitted.fov_y_rad) / camera.fitScale(pane, fitted.fov_y_rad);
    try std.testing.expect(factor < 1.0);

    env.cam = fitted;
    const with_fit = try testT087ExportPng(&env, root, "with_fit", pane);
    defer gpa.free(with_fit);
    // Never fitted: the camera as is.
    const as_is = try testT087ExportPng(&env, root, "as_is", null);
    defer gpa.free(as_is);
    // The camera already at the factor's distance, never fitted.
    var scaled = fitted;
    scaled.distance = fitted.distance * studioExportFitFactor(64, 64, false, 1, pane, fitted.fov_y_rad);
    env.cam = scaled;
    const pre_scaled = try testT087ExportPng(&env, root, "pre_scaled", null);
    defer gpa.free(pre_scaled);

    try std.testing.expect(!std.mem.eql(u8, with_fit, as_is));
    try std.testing.expectEqualSlices(u8, pre_scaled, with_fit);
    try std.testing.expectEqual(@as(u32, 0), env.ctx.validationErrorCount());
}

/// `PlatformWindow.setFullscreen` stand-in: records the requests and answers `accept`.
const TestFullscreenWindow = struct {
    accept: bool,
    calls: u32 = 0,
    last: ?bool = null,

    fn setFullscreen(self: *TestFullscreenWindow, on: bool) bool {
        self.calls += 1;
        self.last = on;
        return self.accept;
    }
};

test "T086 (green in T089): F11 and 「表示」>「全画面表示」 ask the window for full screen; a refusal keeps the screen and shows 「全画面にできませんでした」; full screen is not remembered (FR-016)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, default_font_bytes, 512);
    defer overlay.deinit();
    const state = testUiState(1280, 800, .{}, 1.0);
    _ = try overlay.buildVertices(state);

    // F11 and the menu item reach the same command.
    try std.testing.expectEqualDeep(StudioKeyAction{ .command = .toggle_fullscreen }, studioKeyAction(.{ .key = .{ .key = .f11 } }));
    try std.testing.expectEqualDeep(studio_overlay.UiAction{ .command = .toggle_fullscreen }, overlay.runKeyCommand(.toggle_fullscreen, state));

    // Not remembered: no start-up option, and a new window starts as a window.
    try std.testing.expect(!@hasField(StudioWindowOptions, "fullscreen"));
    try std.testing.expect(!overlay.shellView().fullscreen);

    var label_buf: [256]u8 = undefined;
    var label_len: usize = 0;
    var toast_buf: [160]u8 = undefined;
    var toast_len: usize = 0;
    var toast_ns: i96 = 0;
    const text = StudioText{ .label_buf = &label_buf, .label_len = &label_len, .toast_buf = &toast_buf, .toast_len = &toast_len, .toast_remaining_ns = &toast_ns };

    // Accepted: on, then off again; no toast.
    var win: TestFullscreenWindow = .{ .accept = true };
    studioToggleFullscreen(&win, &overlay, text);
    try std.testing.expectEqual(@as(u32, 1), win.calls);
    try std.testing.expectEqual(@as(?bool, true), win.last);
    try std.testing.expect(overlay.shellView().fullscreen);
    studioToggleFullscreen(&win, &overlay, text);
    try std.testing.expectEqual(@as(u32, 2), win.calls);
    try std.testing.expectEqual(@as(?bool, false), win.last);
    try std.testing.expect(!overlay.shellView().fullscreen);
    try std.testing.expectEqualStrings("", text.shown());

    // Refused: asked once, the screen stays a window, and the toast says so.
    var refusing: TestFullscreenWindow = .{ .accept = false };
    studioToggleFullscreen(&refusing, &overlay, text);
    try std.testing.expectEqual(@as(u32, 1), refusing.calls);
    try std.testing.expectEqual(@as(?bool, true), refusing.last);
    try std.testing.expect(!overlay.shellView().fullscreen);
    try std.testing.expectEqualStrings("全画面にできませんでした", text.shown());
}

test "T106 full screen follows ShellView.fullscreen, not the window: after the window's real state drifts, F11 asks for the opposite of the mark, and a window that accepts without changing still turns the mark on (I-14, FR-016)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, default_font_bytes, 512);
    defer overlay.deinit();
    const state = testUiState(1280, 800, .{}, 1.0);
    _ = try overlay.buildVertices(state);

    var label_buf: [256]u8 = undefined;
    var label_len: usize = 0;
    var toast_buf: [160]u8 = undefined;
    var toast_len: usize = 0;
    var toast_ns: i96 = 0;
    const text = StudioText{ .label_buf = &label_buf, .label_len = &label_len, .toast_buf = &toast_buf, .toast_len = &toast_len, .toast_remaining_ns = &toast_ns };

    // A window with a real state the host never reads: it always accepts,
    // and changes `real` only when `honor`.
    const OsWindow = struct {
        real: bool = false,
        honor: bool = true,
        asked: ?bool = null,

        fn setFullscreen(self: *@This(), on: bool) bool {
            self.asked = on;
            if (self.honor) self.real = on;
            return true;
        }
    };
    var win: OsWindow = .{};
    studioToggleFullscreen(&win, &overlay, text);
    try std.testing.expect(win.real and overlay.shellView().fullscreen);

    // The window leaves full screen without the host: the mark stays on.
    win.real = false;
    try std.testing.expect(overlay.shellView().fullscreen);
    // F11 asks from the mark (off), though the window is a window already.
    studioToggleFullscreen(&win, &overlay, text);
    try std.testing.expectEqual(@as(?bool, false), win.asked);
    try std.testing.expect(!win.real and !overlay.shellView().fullscreen);
    // The next F11 is full screen again.
    studioToggleFullscreen(&win, &overlay, text);
    try std.testing.expectEqual(@as(?bool, true), win.asked);
    try std.testing.expect(win.real and overlay.shellView().fullscreen);

    // The window enters full screen without the host: the mark stays off,
    // and F11 asks for full screen.
    studioToggleFullscreen(&win, &overlay, text);
    try std.testing.expect(!win.real and !overlay.shellView().fullscreen);
    win.real = true;
    try std.testing.expect(!overlay.shellView().fullscreen);
    studioToggleFullscreen(&win, &overlay, text);
    try std.testing.expectEqual(@as(?bool, true), win.asked);
    try std.testing.expect(win.real and overlay.shellView().fullscreen);

    // A window that accepts but stays a window: the mark turns on alone.
    studioToggleFullscreen(&win, &overlay, text);
    try std.testing.expect(!win.real and !overlay.shellView().fullscreen);
    win.honor = false;
    studioToggleFullscreen(&win, &overlay, text);
    try std.testing.expectEqual(@as(?bool, true), win.asked);
    try std.testing.expect(!win.real and overlay.shellView().fullscreen);
    // No drift shows a toast.
    try std.testing.expectEqualStrings("", text.shown());
}

test "T106 studioExportScreenState copies every slice of UiSnapshotState, and every slice in their elements, into the arena (I-04, FR-009)" {
    var label = "cube.vtk".*;
    var layer_name = "layer-a".*;
    var scalar_name = "pressure".*;
    var axis_name = "TimeValue".*;
    var gpu = "Test GPU".*;
    var toast = "toast".*;
    var rows = [_]studio_overlay.LayerRowView{.{ .id = 1, .name = &layer_name, .visible = true, .representation = .auto, .step_count = 2, .active = true }};
    var scalars = [_]studio_overlay.ScalarChoice{.{ .domain = .point, .name = &scalar_name }};
    var axes = [_]studio_overlay.TimeAxisChoice{.{ .kind = .field_time_value, .name = &axis_name }};
    var state = testUiState(1280, 800, .{}, 1.0);
    state.dataset_label = &label;
    state.layers = &rows;
    state.layer_count = rows.len;
    state.scalar_choices = &scalars;
    state.time_axis_choices = &axes;
    state.gpu_name = &gpu;
    state.toast_text = &toast;

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const copy = try studioExportScreenState(arena.allocator(), state);

    // Every slice field (optional or not), found by type: a field added
    // later fails here until this test fills it and the copy dupes it.
    const info = @typeInfo(studio_overlay.UiSnapshotState).@"struct";
    inline for (info.field_names, info.field_types) |name, T| {
        const S = switch (@typeInfo(T)) {
            .optional => |o| o.child,
            else => T,
        };
        if (comptime testIsSlice(S)) {
            const src: S = if (@typeInfo(T) == .optional) @field(state, name).? else @field(state, name);
            const dst: S = if (@typeInfo(T) == .optional) @field(copy, name).? else @field(copy, name);
            try testExpectSliceCopied(name, src, dst);
            const E = @typeInfo(S).pointer.child;
            if (@typeInfo(E) == .@"struct") {
                const e_info = @typeInfo(E).@"struct";
                inline for (e_info.field_names, e_info.field_types) |e_name, ET| {
                    if (comptime testIsSlice(ET)) {
                        for (src, dst) |se, de| try testExpectSliceCopied(name ++ "." ++ e_name, @field(se, e_name), @field(de, e_name));
                    }
                }
            }
        }
    }
}

fn testIsSlice(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .pointer => |p| p.size == .slice,
        else => false,
    };
}

/// `dst` holds what `src` holds, at another address (copied, not borrowed).
fn testExpectSliceCopied(comptime name: []const u8, src: anytype, dst: @TypeOf(src)) !void {
    if (src.len == 0 or dst.len != src.len or src.ptr == dst.ptr) {
        std.debug.print("{s}: src.len {d}, dst.len {d}, same address {any}\n", .{ name, src.len, dst.len, src.ptr == dst.ptr });
        return error.TestUnexpectedResult;
    }
    if (@TypeOf(src) == []const u8) try std.testing.expectEqualStrings(src, dst);
}

test "T106 loadingLayerCommitted: the layer being added stops being waited for when its entry has a mesh, is already on the GPU, or failed (I-09)" {
    try std.testing.expect(loadingLayerCommitted(7, 7, &.{ .layer_id = 7, .has_mesh = true }));
    try std.testing.expect(loadingLayerCommitted(7, 7, &.{ .layer_id = 7, .already_on_gpu = true }));
    try std.testing.expect(loadingLayerCommitted(7, 7, &.{ .layer_id = 7, .failed = true }));
    // Hidden or aborted: none of the three, still waited for.
    try std.testing.expect(!loadingLayerCommitted(7, 7, &.{ .layer_id = 7 }));
    // Another layer's entry, or nothing being added.
    try std.testing.expect(!loadingLayerCommitted(7, 8, &.{ .layer_id = 8, .has_mesh = true }));
    try std.testing.expect(!loadingLayerCommitted(null, 7, &.{ .layer_id = 7, .has_mesh = true }));
}

test "T106 loadingLayerAbandoned: the layer being added stops being waited for when it is gone or hidden (I-09)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    var lm: layer_manager.LayerManager = .{};
    defer lm.deinit(gpa);
    for ([_][]const u8{ "a.vtk", "b.vtk" }) |name| {
        try testWriteTriangleVtk(io, tmp.dir, name, 0.0, "p");
        const path = try std.fs.path.join(gpa, &.{ root, name });
        defer gpa.free(path);
        _ = try lm.addFromPaths(io, gpa, &.{path}, null);
    }
    const a = lm.layers.items[0].id;
    const b = lm.layers.items[1].id;
    try std.testing.expect(!loadingLayerAbandoned(&lm, a));
    try std.testing.expect(!loadingLayerAbandoned(&lm, b));
    try lm.setVisible(1, false);
    try std.testing.expect(!loadingLayerAbandoned(&lm, a));
    try std.testing.expect(loadingLayerAbandoned(&lm, b));
    // An id no layer has (removed).
    try std.testing.expect(loadingLayerAbandoned(&lm, @max(a, b) + 1));
}

test "T106 the screen camera's default fov_y_rad is the 45 degrees studioExportFitFactor wrote before, bit for bit (I-10, FR-032)" {
    const before: u32 = @bitCast(std.math.degreesToRadians(@as(f32, 45.0)));
    const default_cam: camera.OrbitCamera = .{};
    try std.testing.expectEqual(before, @as(u32, @bitCast(default_cam.fov_y_rad)));
    try std.testing.expectEqual(@as(u32, 0x3f490fdb), before);
    // The factor at the camera's field of view is the one at 45 degrees.
    const pane: f32 = 510.0 / 704.0;
    const fov45 = std.math.degreesToRadians(@as(f32, 45.0));
    try std.testing.expectEqual(studioExportFitFactor(720, 1280, false, 1, pane, fov45), studioExportFitFactor(720, 1280, false, 1, pane, default_cam.fov_y_rad));
}

test "T086 (green in T089): the exporting screen draws a copy of the state taken when the export began, which reading other steps does not change (FR-009, research.md 7)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, default_font_bytes, 512);
    defer overlay.deinit();

    // The host's names and lists (borrowed for the frame).
    var label = "cube.vtk".*;
    var layer_name = "layer-a".*;
    var scalar_name = "pressure".*;
    var axis_name = "TimeValue".*;
    var gpu = "Test GPU".*;
    var toast = "toast".*;
    var rows = [_]studio_overlay.LayerRowView{.{ .id = 1, .name = &layer_name, .visible = true, .representation = .auto, .step_count = 2, .active = true }};
    var scalars = [_]studio_overlay.ScalarChoice{.{ .domain = .point, .name = &scalar_name }};
    var axes = [_]studio_overlay.TimeAxisChoice{.{ .kind = .field_time_value, .name = &axis_name }};
    var state = testUiState(1280, 800, .{}, 1.0);
    state.dataset_label = &label;
    state.layers = &rows;
    state.layer_count = rows.len;
    state.scalar_choices = &scalars;
    state.time_axis_choices = &axes;
    state.gpu_name = &gpu;
    state.toast_text = &toast;
    state.memory_mb = 123;

    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const copy = try studioExportScreenState(arena.allocator(), state);
    try std.testing.expectEqual(studio_overlay.UiSnapshotState.Activity.exporting, copy.activity);
    try std.testing.expectEqual(state.width, copy.width);
    try std.testing.expectEqual(state.height, copy.height);
    try std.testing.expectEqual(state.memory_mb, copy.memory_mb);

    const view: studio_overlay.ExportProgressView = .{ .frames_done = 3, .frames_total = 10, .stage = .frames, .spinner_tick = 0 };
    const before = try gpa.dupe(studio_overlay.UiVertex, try overlay.buildExportProgressVertices(copy, view));
    defer gpa.free(before);

    // A time-series export reads other steps: the host's names and lists change.
    @memset(&label, 'x');
    @memset(&layer_name, 'x');
    @memset(&scalar_name, 'x');
    @memset(&axis_name, 'x');
    @memset(&gpu, 'x');
    @memset(&toast, 'x');
    rows[0].step_count = 9;
    rows[0].active = false;
    scalars[0].domain = .cell;
    try std.testing.expectEqualSlices(studio_overlay.UiVertex, before, try overlay.buildExportProgressVertices(copy, view));
}

test "T086 (green in T089): the export progress frame is drawn in the overlay's segments, the panels clipped as on the screen (FR-009)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, default_font_bytes, 512);
    defer overlay.deinit();
    var state = testUiState(1280, 800, .{}, 1.0);
    state.activity = .exporting;
    _ = try overlay.buildExportProgressVertices(state, .{ .frames_done = 3, .frames_total = 10, .stage = .frames, .spinner_tick = 0 });
    const segs = overlay.drawSegments();
    // The panels open clips on this screen.
    try std.testing.expect(segs.len > 1);

    const params = studioProgressRenderParams(&overlay, 1.5);
    try std.testing.expect(params.skip_mesh);
    try std.testing.expectEqual(@as(f32, 1.5), params.ui_scale);
    try std.testing.expectEqual(segs.len, params.ui_segments.len);
    try std.testing.expectEqual(segs.ptr, params.ui_segments.ptr);
}

/// Minimal Studio state for drawing the overlay in tests.
fn testUiState(w: u32, h: u32, display: DisplayConfig, scale: f32) studio_overlay.UiSnapshotState {
    return .{
        .width = w,
        .height = h,
        .has_dataset = true,
        .dataset_label = "cube.vtk",
        .vertex_count = 8,
        .cell_count = 1,
        .scalar_min = 0.0,
        .scalar_max = 7.0,
        .step_index = 0,
        .total_steps = 1,
        .step_time = 0.0,
        .is_playing = false,
        .loop_enabled = false,
        .fps = 15.0,
        .slice_enabled = false,
        .slice_axis = .z,
        .slice_pos = 0.5,
        .cam_basis = (camera.OrbitCamera{}).basisVectors(),
        .display = display,
        .ui_scale = scale,
    };
}

test "UI scale of the GUI does not change exported PNG pixels (SC-008-6, FR-011)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const tmp_dir = "/tmp/zvr-vk-export-ui-scale-test";
    std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};
    try std.Io.Dir.cwd().createDirPath(io, tmp_dir);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_dir ++ "/cube.vtk", .data = video_exporter.progress_cube_vtk });

    var seq = try dataset_sequence.DatasetSequence.open(io, gpa, tmp_dir ++ "/cube.vtk");
    defer seq.deinit();
    var ctx = try VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = true,
        .prefer_software = true,
        .width = 320,
        .height = 240,
    });
    defer ctx.deinit();

    const scales = [_]f32{ 1.0, 1.25 };
    var pngs: [scales.len][]u8 = undefined;
    var done: usize = 0;
    defer for (pngs[0..done]) |b| gpa.free(b);
    for (scales, 0..) |scale, i| {
        // The GUI overlay has drawn its screen at `scale` before the export.
        var overlay = try studio_overlay.StudioOverlay.init(io, gpa, default_font_bytes, ui_scale.atlasDim(scale));
        defer overlay.deinit();
        try ctx.uploadUiOverlay(overlay.atlasPtr(), try overlay.buildVertices(testUiState(320, 240, ctx.display, scale)));
        const out = try std.fmt.allocPrint(gpa, "{s}/scale_{d}.png", .{ tmp_dir, i });
        defer gpa.free(out);
        var res = try video_exporter.exportMedia(io, gpa, &seq, &ctx, &overlay, out, .{
            .width = 160,
            .height = 120,
            .mode = .snapshot,
            .show_hud = true,
        }, null);
        defer res.deinit(gpa);
        pngs[i] = try std.Io.Dir.cwd().readFileAlloc(io, out, gpa, .limited(1024 * 1024));
        done += 1;
    }
    try std.testing.expectEqualSlices(u8, pngs[0], pngs[1]);
    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

/// Approximate stroke width (px) of a white hairline ring on a dark
/// background, summed along the row through the middle of its left edge.
fn testRingWidthPx(rgba: []const u8, w: u32, y: u32, x_from: u32, x_to: u32, bg_r: u8) f32 {
    var sum: f32 = 0.0;
    var x = x_from;
    while (x < x_to) : (x += 1) {
        const i = (@as(usize, y) * w + x) * 4;
        const r: f32 = @floatFromInt(rgba[i]);
        const bg: f32 = @floatFromInt(bg_r);
        sum += @max(0.0, (r - bg) / (255.0 - bg));
    }
    return sum;
}

test "RenderParams.ui_scale sets the hairline ring width: 2 px at 2.0, 1 px by default (FR-008)" {
    const gpa = std.testing.allocator;
    const w: u32 = 160;
    const h: u32 = 160;
    var ctx = try VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = true,
        .prefer_software = true,
        .width = w,
        .height = h,
    });
    defer ctx.deinit();
    // One mode-5 (hairline) rect, 80 x 80 px at (40, 40), white.
    const white = [4]f32{ 1.0, 1.0, 1.0, 1.0 };
    const params = [4]f32{ 40.0, 40.0, 0.0, 5.0 };
    const v = struct {
        fn at(x: f32, y: f32, u: f32, vv: f32, col: [4]f32, p: [4]f32) studio_overlay.UiVertex {
            return .{ .pos_px = .{ x, y }, .uv = .{ u, vv }, .color = col, .params = p };
        }
    }.at;
    const verts = [_]studio_overlay.UiVertex{
        v(40, 40, -1, -1, white, params), v(120, 40, 1, -1, white, params), v(120, 120, 1, 1, white, params),
        v(40, 40, -1, -1, white, params), v(120, 120, 1, 1, white, params), v(40, 120, -1, 1, white, params),
    };
    // No glyphs: the atlas texture is only put in its readable layout.
    try ctx.uploadUiOverlay(null, &verts);

    const bg_r: u8 = @intFromFloat(@round(ctx.display.clearColor()[0] * 255.0));
    const default_frame = try ctx.renderOffscreenFrame(gpa, .{ .skip_mesh = true });
    defer gpa.free(default_frame);
    const scaled_frame = try ctx.renderOffscreenFrame(gpa, .{ .skip_mesh = true, .ui_scale = 2.0 });
    defer gpa.free(scaled_frame);

    const w1 = testRingWidthPx(default_frame, w, 80, 30, 60, bg_r);
    const w2 = testRingWidthPx(scaled_frame, w, 80, 30, 60, bg_r);
    if (@abs(w1 - 1.0) > 0.25 or @abs(w2 - 2.0) > 0.25) {
        std.debug.print("hairline ring width: {d:.2} px by default (want 1), {d:.2} px at ui_scale 2.0 (want 2)\n", .{ w1, w2 });
        return error.TestUnexpectedHairlineWidth;
    }
    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

test "Studio UI at scales 1.25, 2.0, and 4.0 draws with zero validation errors" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const w: u32 = 1280;
    const h: u32 = 800;
    var ctx = try VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = true,
        .prefer_software = true,
        .width = w,
        .height = h,
    });
    defer ctx.deinit();
    for ([_]f32{ 1.25, 2.0, 4.0 }) |scale| {
        var overlay = try studio_overlay.StudioOverlay.init(io, gpa, default_font_bytes, ui_scale.atlasDim(scale));
        defer overlay.deinit();
        const verts = try overlay.buildVertices(testUiState(w, h, ctx.display, scale));
        try std.testing.expect(verts.len > 0);
        try ctx.uploadUiOverlay(overlay.atlasPtr(), verts);
        const frame = try ctx.renderOffscreenFrame(gpa, .{ .ui_scale = scale });
        defer gpa.free(frame);
        try std.testing.expect(countNonBackgroundPixels(frame) > 0);
    }
    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

test "slot0UploadNeeded skips re-uploading an unchanged layer 0 step" {
    const base = Slot0Key{ .local_step = 0, .slice = .{}, .scalar_idx = null };
    // Nothing known on the GPU yet.
    try std.testing.expect(slot0UploadNeeded(null, base, false));
    // Static layer 0 while a longer layer advances the shared timeline: same local step.
    try std.testing.expect(!slot0UploadNeeded(base, base, false));
    // Wireframe edges still missing.
    try std.testing.expect(slot0UploadNeeded(base, base, true));

    var next_step = base;
    next_step.local_step = 1;
    try std.testing.expect(slot0UploadNeeded(base, next_step, false));

    var sliced = base;
    sliced.slice.enabled = true;
    try std.testing.expect(slot0UploadNeeded(base, sliced, false));

    var scalar = base;
    scalar.scalar_idx = 2;
    try std.testing.expect(slot0UploadNeeded(base, scalar, false));
    try std.testing.expect(!slot0UploadNeeded(scalar, scalar, false));
    var other_scalar = base;
    other_scalar.scalar_idx = 3;
    try std.testing.expect(slot0UploadNeeded(scalar, other_scalar, false));
}

test "011 T016 placeholders: new fields default off, key actions as in 010 but q (011 T074)" {
    const cfg: DisplayConfig = .{};
    try std.testing.expect(!cfg.show_grid_floor);
    try std.testing.expect(!cfg.show_bounds_box);
    const params: RenderParams = .{};
    try std.testing.expectEqual(@as(?shell_layout.PixelRect, null), params.scene_rect);

    const Case = struct { in: StudioKeyInput, want: StudioKeyAction };
    const cases = [_]Case{
        .{ .in = .{ .key = .{ .key = .escape } }, .want = .escape },
        .{ .in = .{ .key = .{ .key = .space } }, .want = .toggle_play },
        .{ .in = .{ .key = .{ .key = .left } }, .want = .{ .orbit = .{ -15.0, 0.0 } } },
        .{ .in = .{ .key = .{ .key = .right } }, .want = .{ .orbit = .{ 15.0, 0.0 } } },
        .{ .in = .{ .key = .{ .key = .up } }, .want = .{ .orbit = .{ 0.0, -15.0 } } },
        .{ .in = .{ .key = .{ .key = .down } }, .want = .{ .orbit = .{ 0.0, 15.0 } } },
        // `q` alone no longer quits (011 T074, FR-029); Ctrl+Q is a menu command.
        .{ .in = .{ .key = .{ .key = .character, .codepoint = 'q' } }, .want = .none },
        .{ .in = .{ .key = .{ .key = .character, .codepoint = 'Q' } }, .want = .none },
        .{ .in = .{ .key = .{ .key = .character, .codepoint = 'z' } }, .want = .none },
        .{ .in = .{ .key = .{ .key = .character, .codepoint = 'z' }, .mods = .{ .ctrl = true } }, .want = .undo_layer_change },
        .{ .in = .{ .key = .{ .key = .character, .codepoint = '[' } }, .want = .{ .slice_step = -0.05 } },
        .{ .in = .{ .key = .{ .key = .character, .codepoint = ']' } }, .want = .{ .slice_step = 0.05 } },
        .{ .in = .{ .key = .{ .key = .enter } }, .want = .none },
        // The file-name field takes keys before the shortcuts.
        .{ .in = .{ .key = .{ .key = .character, .codepoint = 'q' }, .text_input = true }, .want = .{ .text_key = .{ .char = 'q' } } },
        .{ .in = .{ .key = .{ .key = .space }, .text_input = true }, .want = .{ .text_key = .{ .char = ' ' } } },
        .{ .in = .{ .key = .{ .key = .backspace }, .text_input = true }, .want = .{ .text_key = .backspace } },
        .{ .in = .{ .key = .{ .key = .enter }, .text_input = true }, .want = .{ .text_key = .enter } },
        .{ .in = .{ .key = .{ .key = .escape }, .text_input = true }, .want = .{ .text_key = .escape } },
        .{ .in = .{ .key = .{ .key = .left }, .text_input = true }, .want = .none },
    };
    for (cases) |c_| try std.testing.expectEqualDeep(c_.want, studioKeyAction(c_.in));

    // The placeholder's 「never reads」 lines were dropped in 011 T089: the
    // memory is read now, and the T086 test checks the real values.

    try std.testing.expectEqual(@as(f32, 2.0), studioFitAspect(.{ .x = 0, .y = 0, .w = 1280, .h = 640 }, false, 2));
    // Two panes side by side: each 640 x 640.
    try std.testing.expectEqual(@as(f32, 1.0), studioFitAspect(.{ .x = 0, .y = 0, .w = 1280, .h = 640 }, true, 2));
    // The placeholder's 「export factor 1」 line was dropped in 011 T090: the
    // factor is real now, and the T087 test checks its values.
}

/// Opaque solid quad (the atlas's white texel at (0, 0) of a 256 atlas).
fn testT039Quad(x0: f32, y0: f32, x1: f32, y1: f32, color: [4]f32) [6]studio_overlay.UiVertex {
    const uv: f32 = 0.5 / 256.0;
    const p = [4]f32{ 0, 0, 0, 1.0 };
    return .{
        .{ .pos_px = .{ x0, y0 }, .uv = .{ uv, uv }, .color = color, .params = p },
        .{ .pos_px = .{ x1, y0 }, .uv = .{ uv, uv }, .color = color, .params = p },
        .{ .pos_px = .{ x1, y1 }, .uv = .{ uv, uv }, .color = color, .params = p },
        .{ .pos_px = .{ x0, y0 }, .uv = .{ uv, uv }, .color = color, .params = p },
        .{ .pos_px = .{ x1, y1 }, .uv = .{ uv, uv }, .color = color, .params = p },
        .{ .pos_px = .{ x0, y1 }, .uv = .{ uv, uv }, .color = color, .params = p },
    };
}

/// Marks in `mask` (`w` x `h`) the pixels a clipped segment's vertices may
/// reach outside its clip: the pixel box of the vertices minus the clip.
/// Returns how many pixels it marked. A null clip marks nothing (011 T069).
fn testT069MarkOutsideClip(mask: []bool, w: u32, h: u32, verts: []const studio_overlay.UiVertex, seg: studio_overlay.UiDrawSegment) usize {
    const clip = seg.clip orelse return 0;
    if (seg.vertex_count == 0) return 0;
    var min_x: f32 = std.math.inf(f32);
    var min_y: f32 = std.math.inf(f32);
    var max_x: f32 = -std.math.inf(f32);
    var max_y: f32 = -std.math.inf(f32);
    for (verts[seg.first_vertex..][0..seg.vertex_count]) |v| {
        min_x = @min(min_x, v.pos_px[0]);
        min_y = @min(min_y, v.pos_px[1]);
        max_x = @max(max_x, v.pos_px[0]);
        max_y = @max(max_y, v.pos_px[1]);
    }
    const x0: u32 = @intFromFloat(std.math.clamp(@floor(min_x), 0.0, @as(f32, @floatFromInt(w))));
    const y0: u32 = @intFromFloat(std.math.clamp(@floor(min_y), 0.0, @as(f32, @floatFromInt(h))));
    const x1: u32 = @intFromFloat(std.math.clamp(@ceil(max_x), 0.0, @as(f32, @floatFromInt(w))));
    const y1: u32 = @intFromFloat(std.math.clamp(@ceil(max_y), 0.0, @as(f32, @floatFromInt(h))));
    var count: usize = 0;
    var y = y0;
    while (y < y1) : (y += 1) {
        var x = x0;
        while (x < x1) : (x += 1) {
            if (testT039Inside(clip, x, y)) continue;
            const i = @as(usize, y) * w + x;
            if (!mask[i]) count += 1;
            mask[i] = true;
        }
    }
    return count;
}

/// Pixels of `a` and `b` (both `w` x `h`) that differ where `mask` is `marked`.
fn testT069MaskDiffCount(a: []const u8, b: []const u8, mask: []const bool, marked: bool) usize {
    var count: usize = 0;
    for (mask, 0..) |m, p| {
        if (m != marked) continue;
        if (!std.mem.eql(u8, a[p * 4 ..][0..4], b[p * 4 ..][0..4])) count += 1;
    }
    return count;
}

test "scene_rect null keeps the whole-framebuffer frame, and one null-clip UI segment keeps the single draw (011 T039, SC-011-3)" {
    // The T007 PNG (`sc011_3_gui_png_*`) goes through the export path, which
    // never sets `scene_rect`; the T007 test itself checks those hashes.
    const gpa = std.testing.allocator;
    const w: u32 = 160;
    const h: u32 = 120;
    var ctx = try VkContext.init(gpa, .{ .enable_validation = true, .require_validation = true, .prefer_software = true, .width = w, .height = h });
    defer ctx.deinit();
    var mesh = try testT039CubeMesh(gpa);
    defer mesh.deinit(gpa);
    try ctx.uploadSoaMesh(gpa, &mesh);
    var atlas = try glyph_atlas.GlyphAtlas.init(gpa, default_font_bytes, 256);
    defer atlas.deinit();
    const quad = testT039Quad(10, 10, 60, 40, .{ 0.9, 0.2, 0.2, 1.0 });
    try ctx.uploadUiOverlay(&atlas, &quad);
    const cam = testT039Camera();

    const default_frame = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam });
    defer gpa.free(default_frame);
    try std.testing.expect(countNonBackgroundPixels(default_frame) > 100);
    const null_frame = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam, .scene_rect = null });
    defer gpa.free(null_frame);
    try std.testing.expectEqualSlices(u8, default_frame, null_frame);

    const one = [_]studio_overlay.UiDrawSegment{.{ .first_vertex = 0, .vertex_count = quad.len, .clip = null }};
    const one_frame = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam, .ui_segments = &one });
    defer gpa.free(one_frame);
    try std.testing.expectEqualSlices(u8, default_frame, one_frame);
    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

test "UI segments of the overlay build draw the same screen as one draw (011 T039, data-model 4.1)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const w: u32 = 320;
    const h: u32 = 240;
    var ctx = try VkContext.init(gpa, .{ .enable_validation = true, .require_validation = true, .prefer_software = true, .width = w, .height = h });
    defer ctx.deinit();
    var mesh = try testT039CubeMesh(gpa);
    defer mesh.deinit(gpa);
    try ctx.uploadSoaMesh(gpa, &mesh);
    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, default_font_bytes, 512);
    defer overlay.deinit();
    const verts = try overlay.buildVertices(testUiState(w, h, ctx.display, 1.0));
    try ctx.uploadUiOverlay(overlay.atlasPtr(), verts);
    const segs = overlay.drawSegments();
    try std.testing.expect(segs.len >= 1);
    var total: usize = 0;
    for (segs) |s| total += s.vertex_count;
    try std.testing.expectEqual(verts.len, total);
    const cam = testT039Camera();

    const one = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam });
    defer gpa.free(one);
    const split = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam, .ui_segments = segs });
    defer gpa.free(split);

    // At 320x240 the left panel's contents run below its visible part, so its
    // clipped segment has vertices outside the clip (011 T069). There one
    // draw and the split draw differ by design, so the comparison leaves out
    // each clipped segment's vertex box outside its clip. That set must not
    // be empty, and the split draw must cut something in it, or this test no
    // longer goes through a clipped segment.
    const mask = try gpa.alloc(bool, @as(usize, w) * h);
    defer gpa.free(mask);
    @memset(mask, false);
    var marked: usize = 0;
    for (segs) |s| marked += testT069MarkOutsideClip(mask, w, h, verts, s);
    try std.testing.expect(marked > 0);
    try std.testing.expect(testT069MaskDiffCount(one, split, mask, true) > 0);
    // Everywhere else the split draw is the one draw, pixel for pixel.
    try std.testing.expectEqual(@as(usize, 0), testT069MaskDiffCount(one, split, mask, false));

    // Outside its clip, a clipped segment leaves the pixels as the other
    // segments draw them (background, 3D, or the UI below): the split draw
    // equals the split draw without that segment there.
    const seg_mask = try gpa.alloc(bool, @as(usize, w) * h);
    defer gpa.free(seg_mask);
    var rest: std.ArrayList(studio_overlay.UiDrawSegment) = .empty;
    defer rest.deinit(gpa);
    for (segs, 0..) |s, k| {
        @memset(seg_mask, false);
        if (testT069MarkOutsideClip(seg_mask, w, h, verts, s) == 0) continue;
        rest.clearRetainingCapacity();
        try rest.appendSlice(gpa, segs[0..k]);
        try rest.appendSlice(gpa, segs[k + 1 ..]);
        const without = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam, .ui_segments = rest.items });
        defer gpa.free(without);
        try std.testing.expectEqual(@as(usize, 0), testT069MaskDiffCount(split, without, seg_mask, true));
    }
    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

test "scene_rect: the UI still draws over the whole framebuffer, outside the rect too (011 T039, FR-001)" {
    const gpa = std.testing.allocator;
    const w: u32 = 160;
    const h: u32 = 120;
    var ctx = try VkContext.init(gpa, .{ .enable_validation = true, .require_validation = true, .prefer_software = true, .width = w, .height = h });
    defer ctx.deinit();
    var atlas = try glyph_atlas.GlyphAtlas.init(gpa, default_font_bytes, 256);
    defer atlas.deinit();
    try ctx.uploadUiOverlay(null, &.{});
    const bare = try ctx.renderOffscreenFrame(gpa, .{});
    defer gpa.free(bare);
    // The quad lies left of the rect, as a panel does.
    const quad_rect: shell_layout.PixelRect = .{ .x = 4, .y = 20, .w = 40, .h = 60 };
    const quad = testT039Quad(4, 20, 44, 80, .{ 0.2, 0.8, 0.3, 1.0 });
    try ctx.uploadUiOverlay(&atlas, &quad);
    const frame = try ctx.renderOffscreenFrame(gpa, .{ .scene_rect = .{ .x = 60, .y = 10, .w = 90, .h = 100 } });
    defer gpa.free(frame);
    try std.testing.expectEqual(@as(usize, quad_rect.w * quad_rect.h), testT039DiffCount(bare, frame, w, h, quad_rect, true));
    try std.testing.expectEqual(@as(usize, 0), testT039DiffCount(bare, frame, w, h, quad_rect, false));
    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

test "studioPanViewportH: a pan scales by the scene rect's height (011 T039, green in T042)" {
    // No rect: the window's height, as in 010.
    try std.testing.expectEqual(@as(f32, 720.0), studioPanViewportH(720, null));
    // 1280 x 720 at scale 1 with both panels open: the scene is 1020 x 624 (plan Design 1).
    try std.testing.expectEqual(@as(f32, 624.0), studioPanViewportH(720, .{ .x = 0, .y = 72, .w = 1020, .h = 624 }));
}

test "UI segments: each draw keeps to its clip, and a null clip draws over the whole framebuffer again (011 T039, green in T041)" {
    const gpa = std.testing.allocator;
    const w: u32 = 160;
    const h: u32 = 120;
    var ctx = try VkContext.init(gpa, .{ .enable_validation = true, .require_validation = true, .prefer_software = true, .width = w, .height = h });
    defer ctx.deinit();
    var mesh = try testT039CubeMesh(gpa);
    defer mesh.deinit(gpa);
    try ctx.uploadSoaMesh(gpa, &mesh);
    var atlas = try glyph_atlas.GlyphAtlas.init(gpa, default_font_bytes, 256);
    defer atlas.deinit();
    const cam = testT039Camera();

    try ctx.uploadUiOverlay(null, &.{});
    const base = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam });
    defer gpa.free(base);

    // Segment 0: a quad over the whole frame, clipped to the left strip (as a panel's body).
    // Segment 1: a small quad on the right with a null clip (the scissor is back to the whole frame).
    const clip: shell_layout.PixelRect = .{ .x = 0, .y = 16, .w = 60, .h = 80 };
    const small: shell_layout.PixelRect = .{ .x = 120, .y = 40, .w = 30, .h = 40 };
    const full_quad = testT039Quad(0, 0, @floatFromInt(w), @floatFromInt(h), .{ 0.9, 0.2, 0.2, 1.0 });
    const small_quad = testT039Quad(120, 40, 150, 80, .{ 0.2, 0.3, 0.9, 1.0 });
    const verts = full_quad ++ small_quad;
    try ctx.uploadUiOverlay(&atlas, &verts);
    const segs = [_]studio_overlay.UiDrawSegment{
        .{ .first_vertex = 0, .vertex_count = full_quad.len, .clip = clip },
        .{ .first_vertex = full_quad.len, .vertex_count = small_quad.len, .clip = null },
    };
    const frame = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam, .ui_segments = &segs });
    defer gpa.free(frame);

    try std.testing.expectEqual(@as(usize, clip.w * clip.h), testT039DiffCount(base, frame, w, h, clip, true));
    try std.testing.expectEqual(@as(usize, small.w * small.h), testT039DiffCount(base, frame, w, h, small, true));
    // Outside both: the frame without UI, 3D included.
    var outside: usize = 0;
    var y: u32 = 0;
    while (y < h) : (y += 1) {
        var x: u32 = 0;
        while (x < w) : (x += 1) {
            if (testT039Inside(clip, x, y) or testT039Inside(small, x, y)) continue;
            const i = (@as(usize, y) * w + x) * 4;
            if (!std.mem.eql(u8, base[i .. i + 4], frame[i .. i + 4])) outside += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 0), outside);
    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

/// `std.hash.Wyhash.hash(0, bytes)` of the PNG with the grid floor and the
/// bounding box on (011 T044, SC-011-10, FR-014), the value the GUI export,
/// `zvr export`, and `zvr_export_media` must all write: the conditions of
/// `sc011_3_gui_png_isometric_hud_off` (one 1-step cube layer of
/// `testWriteGuiCubeStep(0)`, 64 x 64, `applyPreset(.isometric)` on the cube's
/// box, every HUD element off, dark theme, default background, llvmpipe) with
/// `DisplayConfig.show_grid_floor` and `show_bounds_box` on.
/// Taken on llvmpipe once 011 T047 drew the lines. Do not change it during 011.
const sc011_10_png_guides_on: u64 = 0x6889f211f154f5d0;

/// Exports the 64 x 64 isometric, HUD-off PNG of `sc011_3_gui_png_isometric_hud_off`
/// through the GUI path with the guides set as given, and returns its hash.
fn testT044GuiPngHash(env: *GuiExportTestEnv, root: []const u8, name: []const u8, grid: bool, box: bool) !u64 {
    const unused_ffmpeg = [_]ffmpeg_locator.Candidate{.{ .path = "/nonexistent/ffmpeg", .source = .option }};
    env.cam = .{};
    env.cam.applyPreset(.{ .min = .{ -1, -1, -1 }, .max = .{ 1, 1, 1 } }, .isometric);
    env.ctx.display.show_grid_floor = grid;
    env.ctx.display.show_bounds_box = box;
    var settings: studio_overlay.ExportSettings = .{};
    settings.setFormat(.png);
    settings.size_choice = .custom;
    settings.custom_width = 64;
    settings.custom_height = 64;
    settings.hud = .{ .colorbar = false, .gizmo = false, .info = false };
    env.exportGui(settings, root, name, 1280, 720, &unused_ffmpeg);
    const path = try env.expectCompleted(name);
    try std.testing.expectEqual([2]u32{ 64, 64 }, try testPngSize(env.io, env.gpa, path));
    const bytes = try std.Io.Dir.cwd().readFileAlloc(env.io, path, env.gpa, .limited(1024 * 1024));
    defer env.gpa.free(bytes);
    return std.hash.Wyhash.hash(0, bytes);
}

test "guides off: the GUI export PNG keeps its T007 value (011 T044, FR-012)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    try tmp.dir.createDirPath(io, "data");
    const data_dir = try std.fs.path.join(gpa, &.{ root, "data" });
    defer gpa.free(data_dir);
    const steps = try testWriteGuiCubeSeries(io, gpa, data_dir, 1);
    defer testFreePaths(gpa, steps);
    var env: GuiExportTestEnv = undefined;
    try env.init(io, gpa, steps);
    defer env.deinit();

    // Both default off.
    try std.testing.expect(!env.ctx.display.show_grid_floor and !env.ctx.display.show_bounds_box);
    try std.testing.expectEqual(sc011_3_gui_png_isometric_hud_off, try testT044GuiPngHash(&env, root, "off", false, false));
    try std.testing.expectEqual(@as(u32, 0), env.ctx.validationErrorCount());
}

test "guides on: the GUI export PNG takes the value the CLI and MCP share (011 T044, green in T047)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    try tmp.dir.createDirPath(io, "data");
    const data_dir = try std.fs.path.join(gpa, &.{ root, "data" });
    defer gpa.free(data_dir);
    const steps = try testWriteGuiCubeSeries(io, gpa, data_dir, 1);
    defer testFreePaths(gpa, steps);
    var env: GuiExportTestEnv = undefined;
    try env.init(io, gpa, steps);
    defer env.deinit();

    const got = try testT044GuiPngHash(&env, root, "on", true, true);
    if (got != sc011_10_png_guides_on) std.debug.print("sc011_10_png_guides_on: 0x{x:0>16}\n", .{got});
    try std.testing.expect(got != sc011_3_gui_png_isometric_hud_off);
    try std.testing.expectEqual(sc011_10_png_guides_on, got);
    try std.testing.expectEqual(@as(u32, 0), env.ctx.validationErrorCount());
}

test "screen path: with the slice on, the worker's cut mesh keeps the uncut range for the guides (011 T047 fix)" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    const cube_path = try std.fs.path.join(gpa, &.{ root, "cube.vtk" });
    defer gpa.free(cube_path);
    try testWriteGuiCubeStep(io, gpa, cube_path, 0);

    var ctx = try VkContext.init(gpa, .{ .enable_validation = true, .require_validation = true, .prefer_software = true, .width = 64, .height = 64 });
    defer ctx.deinit();
    const cube: soa.BoundingBox = .{ .min = .{ -1, -1, -1 }, .max = .{ 1, 1, 1 } };

    for ([_]bool{ true, false }) |slice_on| {
        var loader = StudioLoader{ .io = io, .gpa = gpa };
        defer loader.deinit();
        var ctrl = StudioCtrl.init(io, 1, StudioStepPayload.deinitFn);
        defer ctrl.deinit();
        try loader.loadDatasetPaths(&.{cube_path}, &ctrl, ctrl.debugState().latest_req.slice);
        var vp = ctrl.latestParams();
        vp.slice = .{ .enabled = slice_on, .axis = .z, .normalized_pos = 0.5 };
        _ = ctrl.userUpdateViewportParams(vp);
        try testRunStudioWorker(&ctrl, &loader);

        // What the event loop does with the worker's result.
        const rendered = ctrl.takeRenderedResult() orelse return error.TestExpectedRenderedResult;
        var payload = rendered.payload;
        defer payload.deinit();
        try ctx.ensureSlotCount(loader.layers.layerCount());
        var uploaded: usize = 0;
        for (payload.entries) |*entry| {
            if (!entry.has_mesh) continue;
            const idx = loader.layers.findIndexById(entry.layer_id) orelse continue;
            try uploadStudioEntry(&ctx, gpa, idx, entry);
            uploaded += 1;
        }
        try std.testing.expectEqual(@as(usize, 1), uploaded);

        const view = ctx.unionVisibleBBox().?;
        if (slice_on) {
            // The camera range is the flat section; the guides keep the cube.
            try std.testing.expectEqual(view.min[2], view.max[2]);
        } else {
            try std.testing.expectEqualDeep(cube, view);
        }
        try std.testing.expectEqualDeep(@as(?soa.BoundingBox, cube), ctx.unionVisibleGuideBBox());
    }
    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

fn testT064Key(key: window.Key, codepoint: u21, mods: window.Modifiers, os: std.Target.Os.Tag, modal: bool, text: bool, exporting: bool) StudioKeyAction {
    return studioKeyAction(.{
        .key = .{ .key = key, .codepoint = codepoint },
        .mods = mods,
        .os = os,
        .modal_open = modal,
        .text_input = text,
        .exporting = exporting,
    });
}

/// Ctrl+Z / Command+Z: the existing undo, or the menu's 「取り消し」 (the same).
fn testT064IsUndo(a: StudioKeyAction) bool {
    return switch (a) {
        .undo_layer_change => true,
        .command => |cmd| cmd == .undo_layer_removal,
        else => false,
    };
}

fn testT064IsQuit(a: StudioKeyAction) bool {
    return switch (a) {
        .command => |cmd| cmd == .quit,
        else => false,
    };
}

test "existing keys act the same with a modal open and not while typing (011 T064, FR-013)" {
    const Case = struct { key: window.Key, cp: u21 = 0, want: StudioKeyAction };
    const cases = [_]Case{
        .{ .key = .escape, .want = .escape },
        .{ .key = .space, .want = .toggle_play },
        .{ .key = .left, .want = .{ .orbit = .{ -15.0, 0.0 } } },
        .{ .key = .right, .want = .{ .orbit = .{ 15.0, 0.0 } } },
        .{ .key = .up, .want = .{ .orbit = .{ 0.0, -15.0 } } },
        .{ .key = .down, .want = .{ .orbit = .{ 0.0, 15.0 } } },
        .{ .key = .character, .cp = '[', .want = .{ .slice_step = -0.05 } },
        .{ .key = .character, .cp = ']', .want = .{ .slice_step = 0.05 } },
    };
    for ([_]std.Target.Os.Tag{ .linux, .windows, .macos }) |os| {
        for ([_]bool{ false, true }) |modal| {
            for (cases) |c_| try std.testing.expectEqualDeep(c_.want, testT064Key(c_.key, c_.cp, .{}, os, modal, false, false));
        }
        // Typing: Esc only stops the text input, the others reach the field or nothing.
        try std.testing.expectEqualDeep(StudioKeyAction{ .text_key = .escape }, testT064Key(.escape, 0, .{}, os, true, true, false));
        try std.testing.expectEqualDeep(StudioKeyAction{ .text_key = .{ .char = ' ' } }, testT064Key(.space, 0, .{}, os, true, true, false));
        try std.testing.expectEqualDeep(StudioKeyAction{ .text_key = .{ .char = '[' } }, testT064Key(.character, '[', .{}, os, true, true, false));
        try std.testing.expectEqualDeep(StudioKeyAction.none, testT064Key(.left, 0, .{}, os, true, true, false));
    }
    // Ctrl+Z undoes with and without a modal, not while typing (Linux, Windows).
    for ([_]std.Target.Os.Tag{ .linux, .windows }) |os| {
        for ([_]bool{ false, true }) |modal| try std.testing.expect(testT064IsUndo(testT064Key(.character, 'z', .{ .ctrl = true }, os, modal, false, false)));
        try std.testing.expect(!testT064IsUndo(testT064Key(.character, 'z', .{ .ctrl = true }, os, true, true, false)));
    }
}

test "macOS: Command+Z undoes like Ctrl+Z, with a modal too, not while typing (011 T064, green in T074)" {
    for ([_]window.Modifiers{ .{ .ctrl = true }, .{ .super = true } }) |mods| {
        for ([_]bool{ false, true }) |modal| try std.testing.expect(testT064IsUndo(testT064Key(.character, 'z', mods, .macos, modal, false, false)));
        try std.testing.expect(!testT064IsUndo(testT064Key(.character, 'z', mods, .macos, true, true, false)));
    }
}

test "new shortcuts run their command only with nothing modal and no typing (011 T064, green in T074)" {
    const Case = struct { cp: u21, shift: bool = false, key: window.Key = .character, primary: bool = true, want: menu_model.Command };
    const cases = [_]Case{
        .{ .cp = 'o', .want = .open_file },
        .{ .cp = 'O', .shift = true, .want = .open_folder },
        .{ .cp = 'e', .want = .export_media },
        .{ .cp = ',', .want = .open_settings },
        .{ .cp = 'q', .want = .quit },
        .{ .cp = 'b', .want = .toggle_side_panels },
        .{ .cp = 0, .key = .f11, .primary = false, .want = .toggle_fullscreen },
    };
    for ([_]std.Target.Os.Tag{ .linux, .windows, .macos }) |os| {
        for (cases) |c_| {
            var mods: window.Modifiers = .{ .shift = c_.shift };
            if (c_.primary) {
                if (os == .macos) mods.super = true else mods.ctrl = true;
            }
            const free = testT064Key(c_.key, c_.cp, mods, os, false, false, false);
            const want = StudioKeyAction{ .command = c_.want };
            if (!std.meta.eql(want, free)) std.debug.print("{t} {u} {t}: got {any}\n", .{ os, c_.cp, c_.key, free });
            try std.testing.expectEqualDeep(want, free);
            // Not with a modal open, not while typing, not during an export.
            for ([_][3]bool{ .{ true, false, false }, .{ true, true, false }, .{ false, false, true } }) |st| {
                const got = testT064Key(c_.key, c_.cp, mods, os, st[0], st[1], st[2]);
                try std.testing.expect(got != .command);
                try std.testing.expect(!testT064IsQuit(got));
            }
        }
    }
}

test "012 T030 F5 is Command.reload only with nothing modal, no typing, and no export (FR-019, data-model.md 4.4)" {
    for ([_]std.Target.Os.Tag{ .linux, .windows, .macos }) |os| {
        try std.testing.expectEqualDeep(StudioKeyAction{ .command = .reload }, testT064Key(.f5, 0, .{}, os, false, false, false));
        // Typing, a modal (with and without typing), an export.
        for ([_][3]bool{ .{ false, true, false }, .{ true, false, false }, .{ true, true, false }, .{ false, false, true } }) |st| {
            const got = testT064Key(.f5, 0, .{}, os, st[0], st[1], st[2]);
            try std.testing.expect(got != .command);
        }
    }
}

test "quit: q alone never quits; Ctrl+Q only with nothing modal, no typing, no export (011 T064, green in T074)" {
    for ([_]std.Target.Os.Tag{ .linux, .windows, .macos }) |os| {
        const primary: window.Modifiers = if (os == .macos) .{ .super = true } else .{ .ctrl = true };
        for ([_]u21{ 'q', 'Q' }) |cp| {
            for ([_]bool{ false, true }) |modal| {
                try std.testing.expect(!testT064IsQuit(testT064Key(.character, cp, .{ .shift = cp == 'Q' }, os, modal, false, false)));
            }
        }
        try std.testing.expect(testT064IsQuit(testT064Key(.character, 'q', primary, os, false, false, false)));
        try std.testing.expect(!testT064IsQuit(testT064Key(.character, 'q', primary, os, true, false, false)));
        try std.testing.expect(!testT064IsQuit(testT064Key(.character, 'q', primary, os, true, true, false)));
        try std.testing.expect(!testT064IsQuit(testT064Key(.character, 'q', primary, os, false, false, true)));
    }
}

test "Esc goes to the overlay's handleEscape, and with nothing open closes nothing (011 T064, FR-028)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    // Every state but typing hands Esc to the overlay (the loop calls `handleEscape`).
    for ([_]bool{ false, true }) |modal| try std.testing.expectEqualDeep(StudioKeyAction.escape, testT064Key(.escape, 0, .{}, .linux, modal, false, false));
    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, default_font_bytes, 512);
    defer overlay.deinit();
    try std.testing.expect(!overlay.handleEscape());
}

test "Ctrl+B closes both panels when either is open and opens both when both are closed (011 T064, green in T074)" {
    const Case = struct { left: bool, right: bool, want: [2]bool };
    const cases = [_]Case{
        .{ .left = true, .right = true, .want = .{ false, false } },
        .{ .left = true, .right = false, .want = .{ false, false } },
        .{ .left = false, .right = true, .want = .{ false, false } },
        .{ .left = false, .right = false, .want = .{ true, true } },
    };
    for (cases) |c_| try std.testing.expectEqual(c_.want, studioSidePanelsToggled(.{ .left_open = c_.left, .right_open = c_.right }));
}

test "the window title is ZiVRA (011 T064, FR-019; 014 FR-001)" {
    const opts: StudioWindowOptions = .{};
    try std.testing.expectEqualStrings("ZiVRA", std.mem.span(opts.title));
}

test "studioSceneRect: each open panel narrows the scene (011 T065, FR-001; 013 FR-024)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, default_font_bytes, 512);
    defer overlay.deinit();

    // Logical 1280 x 720 with both panels open: 760 x 624, up to the right
    // panel's left edge (013 FR-024).
    const st = testUiState(1280, 720, .{}, 1.0);
    try std.testing.expectEqual(shell_layout.PixelRect{ .x = 260, .y = 72, .w = 760, .h = 624 }, studioSceneRect(&overlay, st));
    // A closed panel leaves its band (013 FR-029, `shell_layout.panel_band_w`).
    overlay.setRightOpen(false);
    try std.testing.expectEqual(shell_layout.PixelRect{ .x = 260, .y = 72, .w = 992, .h = 624 }, studioSceneRect(&overlay, st));
    overlay.setLeftOpen(false);
    try std.testing.expectEqual(shell_layout.PixelRect{ .x = 28, .y = 72, .w = 1224, .h = 624 }, studioSceneRect(&overlay, st));
    overlay.setRightOpen(true);
    try std.testing.expectEqual(shell_layout.PixelRect{ .x = 28, .y = 72, .w = 992, .h = 624 }, studioSceneRect(&overlay, st));
    overlay.setLeftOpen(true);
    // Scale 2: the same logical layout in physical pixels.
    try std.testing.expectEqual(shell_layout.PixelRect{ .x = 520, .y = 144, .w = 1520, .h = 1248 }, studioSceneRect(&overlay, testUiState(2560, 1440, .{}, 2.0)));
    // The playback bar shows with data; with one step it is the thin bar (013 T028).
    var timeline = st;
    try std.testing.expectEqual(shell_layout.timeline_thin_h, overlay.shellLayout(timeline).timeline.?.h);
    timeline.total_steps = 3;
    try std.testing.expect(overlay.shellLayout(timeline).timeline != null);
    timeline.has_dataset = false;
    try std.testing.expect(overlay.shellLayout(timeline).timeline == null);
}

test "013 T038: with the right panel open the 3D view ends at its left edge; the panes, the fit aspect, and the parts over the 3D view are in that area (FR-024)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, default_font_bytes, 512);
    defer overlay.deinit();

    var rows = [_]studio_overlay.LayerRowView{
        .{ .id = 1, .name = "run_a", .visible = true, .representation = .auto, .step_count = 3, .active = true },
        .{ .id = 2, .name = "run_b", .visible = true, .representation = .auto, .step_count = 3, .active = false },
    };
    var st = testUiState(1280, 720, .{}, 1.0);
    st.total_steps = 3;
    st.layers = &rows;
    st.layer_count = rows.len;
    st.comparison.layout = .side_by_side;
    st.comparison.show_compare_hud = true;

    for ([_]bool{ true, false }) |right_open| {
        overlay.setRightOpen(right_open);
        const shell = overlay.shellLayout(st);
        const scene = studioSceneRect(&overlay, st);
        if (right_open) {
            // The right edge of the 3D view is the right panel's left edge.
            const panel = shell.right_panel orelse return error.TestUnexpectedNull;
            try std.testing.expectEqual(@as(u32, @intFromFloat(panel.x)), scene.x + scene.w);
            try std.testing.expectEqual(shell_layout.PixelRect{ .x = 260, .y = 72, .w = 760, .h = 624 }, scene);
        } else {
            // Up to the band of the closed right panel (013 FR-029).
            try std.testing.expectEqual(shell_layout.PixelRect{ .x = 260, .y = 72, .w = 992, .h = 624 }, scene);
        }
        // The two panes split that area: the fit aspect is half its width over its height.
        const half_w: f32 = @as(f32, @floatFromInt(scene.w)) * 0.5;
        try std.testing.expectApproxEqAbs(half_w / @as(f32, @floatFromInt(scene.h)), studioFitAspect(scene, true, 2), 1.0 / 624.0);
        // 「3D 表示の大きさ」 is that area's size.
        var label_buf: [64]u8 = undefined;
        var want_buf: [64]u8 = undefined;
        const want_label = try std.fmt.bufPrint(&want_buf, "3D 表示の大きさ（{d} × {d}）", .{ scene.w, scene.h });
        try std.testing.expectEqualStrings(want_label, overlay.exportSizeChoiceText(&label_buf, .window, st));

        // The pane labels, the gizmo, the comparison summary, and the color bar
        // are inside the 3D view (logical = physical at scale 1).
        _ = try overlay.buildVertices(st);
        const area: studio_overlay.Rect = .{
            .x = @floatFromInt(scene.x),
            .y = @floatFromInt(scene.y),
            .w = @floatFromInt(scene.w),
            .h = @floatFromInt(scene.h),
        };
        const parts = [_]studio_overlay.UiRegion{ .{ .pane_label = 0 }, .{ .pane_label = 1 }, .gizmo, .compare_table, .legend };
        for (parts) |part| {
            errdefer std.debug.print("  ^ 013 T038 {s} right_open={}\n", .{ @tagName(part), right_open });
            const r = overlay.uiRegionRect(st, part) orelse return error.TestUnexpectedNull;
            try std.testing.expect(r.x >= area.x - 0.5 and r.y >= area.y - 0.5);
            try std.testing.expect(r.x + r.w <= area.x + area.w + 0.5 and r.y + r.h <= area.y + area.h + 0.5);
        }
    }
}

test "013 T047 (FR-033): a divider drag narrows the pane and the distance follows its aspect, with no 全体表示; a double click (equal again) brings the first distance back" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    var env: GuiExportTestEnv = undefined;
    try testT087PlateLayers(&env, io, gpa, tmp.dir, root);
    defer env.deinit();
    var host: StudioHost = .{ .scene_rect = .{ .x = 0, .y = 72, .w = 800, .h = 600 } };
    defer host.dropUndo(gpa);
    const fov = env.cam.fov_y_rad;

    try testT087Act(&env, &host, .fit_camera);
    const equal_dist = env.cam.distance;
    // Away from the fit: the view the user set stays as it is (no 全体表示).
    env.cam.panDrag(30.0, 10.0, 600.0);
    const moved = env.cam;
    try std.testing.expectApproxEqAbs(@as(f32, 400.0 / 600.0), host.fit_aspect.?, 1e-4);
    // The drag sends the widths; the next frame follows the narrow pane.
    try testT087Act(&env, &host, .{ .set_pane_split = .{ .visible_count = 2, .col_fracs = .{ 0.25, 0.75, 0.0 } } });
    studioFollowAspect(&host, &env.loader.layers, &env.cam, true);
    try std.testing.expectApproxEqAbs(@as(f32, 200.0 / 600.0), host.fit_aspect.?, 1e-4);
    try std.testing.expectApproxEqRel(equal_dist * camera.fitScale(host.fit_aspect.?, fov) / camera.fitScale(400.0 / 600.0, fov), env.cam.distance, 1e-5);
    try std.testing.expectEqual(moved.target, env.cam.target);
    // A double click: equal again, the first distance.
    try testT087Act(&env, &host, .{ .set_pane_split = .{} });
    studioFollowAspect(&host, &env.loader.layers, &env.cam, true);
    try std.testing.expectApproxEqAbs(@as(f32, 400.0 / 600.0), host.fit_aspect.?, 1e-4);
    try std.testing.expectEqual(equal_dist, env.cam.distance);
    try std.testing.expectEqual(moved.target, env.cam.target);
}

test "013 T053: when the aspect of the 3D area changes, the distance is the reference distance x k(now) / k(reference), clamped; target and angles stay; back to the first area gives the first distance (FR-033)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    var env: GuiExportTestEnv = undefined;
    try testT087PlateLayers(&env, io, gpa, tmp.dir, root);
    defer env.deinit();
    const lm = &env.loader.layers;
    const wide: shell_layout.PixelRect = .{ .x = 0, .y = 72, .w = 800, .h = 600 };
    const narrow: shell_layout.PixelRect = .{ .x = 0, .y = 72, .w = 400, .h = 600 };
    var host: StudioHost = .{ .scene_rect = wide };
    defer host.dropUndo(gpa);
    const fov = env.cam.fov_y_rad;
    const k = struct {
        fn of(rect: shell_layout.PixelRect, f: f32) f32 {
            return camera.fitScale(studioFitAspect(rect, true, 2), f);
        }
    };

    // Nothing set yet: nothing follows.
    const untouched = env.cam;
    host.scene_rect = narrow;
    studioFollowAspect(&host, lm, &env.cam, true);
    try std.testing.expectEqual(untouched.distance, env.cam.distance);
    host.scene_rect = wide;

    try testT087Act(&env, &host, .fit_camera);
    env.cam.orbitDrag(40.0, 10.0);
    env.cam.panDrag(30.0, 10.0, 600.0);
    const ref = env.cam;

    // Narrower: farther by the ratio; target and angles as they were.
    host.scene_rect = narrow;
    studioFollowAspect(&host, lm, &env.cam, true);
    const narrow_dist = env.cam.distance;
    try std.testing.expectApproxEqRel(ref.distance * k.of(narrow, fov) / k.of(wide, fov), narrow_dist, 1e-6);
    try std.testing.expectEqual(ref.target, env.cam.target);
    try std.testing.expectEqual(ref.yaw_rad, env.cam.yaw_rad);
    try std.testing.expectEqual(ref.pitch_rad, env.cam.pitch_rad);
    try std.testing.expectEqual(studioFitAspect(narrow, true, 2), host.fit_aspect.?);
    // Every frame computes from the reference: the same area, the same bits.
    studioFollowAspect(&host, lm, &env.cam, true);
    try std.testing.expectEqual(narrow_dist, env.cam.distance);
    // Back: the first distance.
    host.scene_rect = wide;
    studioFollowAspect(&host, lm, &env.cam, true);
    try std.testing.expectEqual(ref.distance, env.cam.distance);

    // Stopped at the upper limit, then back: the first distance again.
    env.cam.max_dist = ref.distance * 1.01;
    host.scene_rect = narrow;
    studioFollowAspect(&host, lm, &env.cam, true);
    try std.testing.expectEqual(env.cam.max_dist, env.cam.distance);
    host.scene_rect = wide;
    studioFollowAspect(&host, lm, &env.cam, true);
    try std.testing.expectEqual(ref.distance, env.cam.distance);
    env.cam.max_dist = ref.max_dist;

    // The wheel sets a new reference at the aspect it was used at.
    host.scene_rect = narrow;
    studioFollowAspect(&host, lm, &env.cam, true);
    studioWheelZoom(&host, &env.cam, 2.0);
    const wheeled = env.cam.distance;
    host.scene_rect = wide;
    studioFollowAspect(&host, lm, &env.cam, true);
    try std.testing.expectApproxEqRel(wheeled * k.of(wide, fov) / k.of(narrow, fov), env.cam.distance, 1e-6);

    // No data: nothing follows.
    const before_no_data = env.cam.distance;
    host.scene_rect = narrow;
    studioFollowAspect(&host, lm, &env.cam, false);
    try std.testing.expectEqual(before_no_data, env.cam.distance);
}

test "013 T053: between two wide areas (k = 1) the distance does not change (FR-033)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    var env: GuiExportTestEnv = undefined;
    try testT087PlateLayers(&env, io, gpa, tmp.dir, root);
    defer env.deinit();
    const lm = &env.loader.layers;
    // Panes of 800 x 600 and 650 x 600: both wider than 0.9626.
    var host: StudioHost = .{ .scene_rect = .{ .x = 0, .y = 72, .w = 1600, .h = 600 } };
    defer host.dropUndo(gpa);
    try testT087Act(&env, &host, .fit_camera);
    const fitted = env.cam.distance;
    host.scene_rect = .{ .x = 0, .y = 72, .w = 1300, .h = 600 };
    studioFollowAspect(&host, lm, &env.cam, true);
    try std.testing.expectEqual(fitted, env.cam.distance);
}

test "013 T053: a GUI export after the area got narrow shows the same range as one from the wide area (no factor twice, FR-033)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    var env: GuiExportTestEnv = undefined;
    try testT087PlateLayers(&env, io, gpa, tmp.dir, root);
    defer env.deinit();
    const lm = &env.loader.layers;
    var host: StudioHost = .{ .scene_rect = .{ .x = 0, .y = 72, .w = 800, .h = 600 } };
    defer host.dropUndo(gpa);
    const fov = env.cam.fov_y_rad;
    try testT087Act(&env, &host, .fit_camera);
    const sbs = lm.comparison.layout == .side_by_side;
    const wide_export = env.cam.distance * studioExportFitFactorSplit(1280, 720, sbs, 2, lm.comparison.pane_split, host.fit_aspect, fov);
    host.scene_rect = .{ .x = 0, .y = 72, .w = 400, .h = 600 };
    studioFollowAspect(&host, lm, &env.cam, true);
    const narrow_export = env.cam.distance * studioExportFitFactorSplit(1280, 720, sbs, 2, lm.comparison.pane_split, host.fit_aspect, fov);
    try std.testing.expectApproxEqRel(wide_export, narrow_export, 1e-5);
}

test "013 T047: the camera fit and the GUI export use the column widths of the panes; a change of the visible layer count goes back to equal (FR-030, FR-031)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    var env: GuiExportTestEnv = undefined;
    try testT087PlateLayers(&env, io, gpa, tmp.dir, root);
    defer env.deinit();
    var host: StudioHost = .{ .scene_rect = .{ .x = 0, .y = 72, .w = 800, .h = 600 } };
    defer host.dropUndo(gpa);
    const lm = &env.loader.layers;
    const fov = (camera.OrbitCamera{}).fov_y_rad;

    // Equal: two 400 x 600 panes.
    try std.testing.expectApproxEqAbs(@as(f32, 400.0 / 600.0), studioHostFitAspect(&host, lm), 1e-4);
    // 1 : 3: the narrow pane (200 x 600) decides the fit, and the export of
    // 1280 x 720 keeps 1 : 3 (its narrow pane is 320 x 720).
    lm.comparison.pane_split = .{ .visible_count = 2, .col_fracs = .{ 0.25, 0.75, 0.0 } };
    try std.testing.expectApproxEqAbs(@as(f32, 200.0 / 600.0), studioHostFitAspect(&host, lm), 1e-4);
    const fitted = studioHostFitAspect(&host, lm);
    try std.testing.expectApproxEqRel(
        camera.fitScale(320.0 / 720.0, fov) / camera.fitScale(fitted, fov),
        studioExportFitFactorSplit(1280, 720, true, 2, lm.comparison.pane_split, fitted, fov),
        1e-4,
    );
    // Three visible layers: the split set for two does not apply (equal 2 x 2).
    try std.testing.expect(!lm.comparison.pane_split.activeFor(3));
    try std.testing.expectEqual(
        studioFitAspect(host.scene_rect.?, true, 3),
        studioFitAspectSplit(host.scene_rect.?, true, 3, lm.comparison.pane_split),
    );
    // Hiding a layer and showing it again (2 → 1 → 2) ends at equal, not 1 : 3.
    try std.testing.expect(lm.comparison.pane_split.activeFor(2));
    try lm.setVisible(1, false);
    try lm.setVisible(1, true);
    try std.testing.expectEqual(layer_manager.PaneSplit{}, lm.comparison.pane_split);
    try std.testing.expectApproxEqAbs(@as(f32, 400.0 / 600.0), studioHostFitAspect(&host, lm), 1e-4);
}

test "013 FR-030: removing a layer and undoing it, or opening data again and adding a layer, ends at the equal split, not the old widths" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    var env: GuiExportTestEnv = undefined;
    try testT087PlateLayers(&env, io, gpa, tmp.dir, root);
    defer env.deinit();
    const lm = &env.loader.layers;
    const split: layer_manager.PaneSplit = .{ .visible_count = 2, .col_fracs = .{ 0.25, 0.75, 0.0 } };
    const slice_cfg = env.ctrl.debugState().latest_req.slice;

    // Removed with Undo kept (2 → 1), then undone (1 → 2).
    var stash: layer_manager.LayerManager = .{};
    defer stash.deinit(gpa);
    lm.comparison.pane_split = split;
    try env.loader.removeLayerAt(1, &env.ctrl, slice_cfg, &stash);
    _ = try env.loader.restoreLayer(&stash, 1, false, &env.ctrl, slice_cfg);
    try std.testing.expectEqual(@as(usize, 2), lm.visibleLayerCount());
    try std.testing.expectEqual(layer_manager.PaneSplit{}, lm.comparison.pane_split);

    // 「開く」 keeps the comparison settings, not the widths of the old layers.
    const a = try std.fs.path.join(gpa, &.{ root, "a.vtk" });
    defer gpa.free(a);
    const b = try std.fs.path.join(gpa, &.{ root, "b.vtk" });
    defer gpa.free(b);
    lm.comparison.pane_split = split;
    try env.loader.loadDatasetPaths(&.{a}, &env.ctrl, slice_cfg);
    try std.testing.expectEqual(layer_manager.ComparisonLayoutMode.side_by_side, lm.comparison.layout);
    _ = try env.loader.addLayerFromPaths(&.{b}, &env.ctrl);
    try std.testing.expectEqual(layer_manager.PaneSplit{}, lm.comparison.pane_split);
}

test "「3D 表示の大きさ」 exports at the scene rect of the export's start, narrowed by each open panel (011 T080, SC-011-11; 013 FR-024)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    const cube = try std.fs.path.join(gpa, &.{ root, "cube.vtk" });
    defer gpa.free(cube);
    try testWriteGuiCubeStep(io, gpa, cube, 0);
    const unused_ffmpeg = [_]ffmpeg_locator.Candidate{.{ .path = "/nonexistent/ffmpeg", .source = .option }};

    var env: GuiExportTestEnv = undefined;
    try env.init(io, gpa, &.{cube});
    defer env.deinit();

    // The choice opened first is the renamed 「窓の大きさ」 (FR-012).
    const first: studio_overlay.ExportSettings = .{};
    try std.testing.expectEqual(studio_overlay.ExportSizeChoice.window, first.size_choice);

    // Logical 1280 x 720, one step: the scene rect of plan Design 1, without
    // the right panel's part when it is open (013 FR-024) and the band of
    // 28 of each closed panel (FR-029).
    const st = testUiState(1280, 720, env.ctx.display, 1.0);
    const Case = struct { left: bool, right: bool, want: [2]u32 };
    const cases = [_]Case{
        .{ .left = true, .right = true, .want = .{ 760, 624 } },
        .{ .left = true, .right = false, .want = .{ 992, 624 } },
        .{ .left = false, .right = true, .want = .{ 992, 624 } },
        .{ .left = false, .right = false, .want = .{ 1224, 624 } },
    };
    for (cases, 0..) |c_, i| {
        env.overlay.setLeftOpen(c_.left);
        env.overlay.setRightOpen(c_.right);
        // What the event loop passes when ［書き出し］ starts the export.
        const scene = studioSceneRect(&env.overlay, st);
        try std.testing.expectEqual(c_.want, [2]u32{ scene.w, scene.h });

        var settings: studio_overlay.ExportSettings = .{};
        settings.setFormat(.png);
        settings.size_choice = .window;
        const plan = studio_overlay.resolveGuiExport(settings, 1, scene.w, scene.h);
        try std.testing.expectEqual(c_.want, [2]u32{ plan.width, plan.height });

        // The file is that size too (SC-011-11).
        var name_buf: [32]u8 = undefined;
        const name = try std.fmt.bufPrint(&name_buf, "scene_{d}", .{i});
        env.exportGui(settings, root, name, scene.w, scene.h, &unused_ffmpeg);
        const path = try env.expectCompleted(name);
        try std.testing.expectEqual(c_.want, try testPngSize(io, gpa, path));
        env.overlay.dismissExportResult();

        // The four sizes and 「その他」 ignore the scene rect, as in 011 T007.
        const fixed = [_]struct { choice: studio_overlay.ExportSizeChoice, want: [2]u32 }{
            .{ .choice = .hd, .want = sc011_3_gui_size_hd },
            .{ .choice = .full_hd, .want = sc011_3_gui_size_full_hd },
            .{ .choice = .wqhd, .want = sc011_3_gui_size_wqhd },
            .{ .choice = .uhd, .want = sc011_3_gui_size_uhd },
            .{ .choice = .custom, .want = sc011_3_gui_size_custom_default },
        };
        for (fixed) |f| {
            settings.size_choice = f.choice;
            const fp = studio_overlay.resolveGuiExport(settings, 1, scene.w, scene.h);
            try std.testing.expectEqual(f.want, [2]u32{ fp.width, fp.height });
        }
    }
    // Scale 2: the same layout in physical pixels.
    env.overlay.setLeftOpen(true);
    env.overlay.setRightOpen(false);
    const scene2 = studioSceneRect(&env.overlay, testUiState(2560, 1440, env.ctx.display, 2.0));
    var s2: studio_overlay.ExportSettings = .{};
    s2.setFormat(.png);
    const plan2 = studio_overlay.resolveGuiExport(s2, 1, scene2.w, scene2.h);
    try std.testing.expectEqual([2]u32{ 1984, 1248 }, [2]u32{ plan2.width, plan2.height });
    try std.testing.expectEqual(@as(u32, 0), env.ctx.validationErrorCount());
}

test "the 「（W × H）」 of 「3D 表示の大きさ」 is the scene rect the export uses (011 T080, SC-011-11)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, default_font_bytes, 512);
    defer overlay.deinit();

    const Case = struct { left: bool, right: bool, w: u32, h: u32, scale: f32, steps: u32, want: ?[2]u32 };
    const cases = [_]Case{
        // Logical 1280 x 720, one step: the four panel states (plan Design 1,
        // 013 FR-024; a closed panel leaves its band of 28, FR-029).
        .{ .left = true, .right = true, .w = 1280, .h = 720, .scale = 1.0, .steps = 1, .want = .{ 760, 624 } },
        .{ .left = true, .right = false, .w = 1280, .h = 720, .scale = 1.0, .steps = 1, .want = .{ 992, 624 } },
        .{ .left = false, .right = true, .w = 1280, .h = 720, .scale = 1.0, .steps = 1, .want = .{ 992, 624 } },
        .{ .left = false, .right = false, .w = 1280, .h = 720, .scale = 1.0, .steps = 1, .want = .{ 1224, 624 } },
        // Scale 2: physical pixels.
        .{ .left = true, .right = false, .w = 2560, .h = 1440, .scale = 2.0, .steps = 1, .want = .{ 1984, 1248 } },
        // With the playback bar (3 steps): whatever the scene rect is, both agree.
        .{ .left = true, .right = true, .w = 1280, .h = 720, .scale = 1.0, .steps = 3, .want = null },
    };
    for (cases) |c_| {
        overlay.setLeftOpen(c_.left);
        overlay.setRightOpen(c_.right);
        var st = testUiState(c_.w, c_.h, .{}, c_.scale);
        st.total_steps = c_.steps;
        // What the event loop passes to the export when ［書き出し］ starts it.
        const scene = studioSceneRect(&overlay, st);
        if (c_.want) |w| try std.testing.expectEqual(w, [2]u32{ scene.w, scene.h });

        var want_buf: [64]u8 = undefined;
        const want = try std.fmt.bufPrint(&want_buf, "3D 表示の大きさ（{d} × {d}）", .{ scene.w, scene.h });
        var buf: [64]u8 = undefined;
        try std.testing.expectEqualStrings(want, overlay.exportSizeChoiceText(&buf, .window, st));

        // The size the export resolves is the one the choice shows.
        var settings: studio_overlay.ExportSettings = .{};
        settings.setFormat(.png);
        settings.size_choice = .window;
        const plan = studio_overlay.resolveGuiExport(settings, c_.steps, scene.w, scene.h);
        try std.testing.expectEqual([2]u32{ scene.w, scene.h }, [2]u32{ plan.width, plan.height });
    }
}

test "pan drag scales by the scene rect's height, whatever the right panel (011 T065, research 2)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, default_font_bytes, 512);
    defer overlay.deinit();
    const st = testUiState(1280, 720, .{}, 1.0);

    for ([_]bool{ true, false }) |right_open| {
        overlay.setRightOpen(right_open);
        var cam = testT039Camera();
        var want = cam;
        var router: StudioPointerRouter = .{ .drag_mode = .pan, .last_mx = 700.0, .last_my = 300.0 };
        _ = router.handleMove(&overlay, &cam, st, 710.0, 320.0);
        want.panDrag(10.0, 20.0, 624.0);
        try std.testing.expectEqualDeep(want, cam);
    }
}

test "studioEscapeTarget closes the top-most modal and never exits (FR-009)" {
    // Nothing open: Escape is ignored (the app keeps running).
    try std.testing.expectEqual(StudioEscapeTarget.nothing, studioEscapeTarget(.closed, false, false, false));
    try std.testing.expectEqual(StudioEscapeTarget.nothing, studioEscapeTarget(.exporting_progress, false, false, true));
    try std.testing.expectEqual(StudioEscapeTarget.export_result, studioEscapeTarget(.completed, true, true, false));
    try std.testing.expectEqual(StudioEscapeTarget.export_result, studioEscapeTarget(.failed, false, false, false));
    try std.testing.expectEqual(StudioEscapeTarget.fps_popup, studioEscapeTarget(.closed, true, true, false));
    try std.testing.expectEqual(StudioEscapeTarget.file_picker, studioEscapeTarget(.configuring, false, true, true));
    try std.testing.expectEqual(StudioEscapeTarget.export_modal, studioEscapeTarget(.configuring, false, false, true));
}

test "activeLayerHudFields follows the focused layer row (FR-008)" {
    const primary = StudioHudFields{ .dataset_label = "base.vtu", .vertex_count = 3, .cell_count = 1, .step_time = 0.5 };
    var rows = [_]studio_overlay.LayerRowView{
        .{
            .id = 0,
            .name = "base.vtu",
            .visible = true,
            .representation = .auto,
            .step_count = 10,
            .active = true,
            .stats = .{ .vertex_count = 3, .cell_count = 1, .step_time = 0.5 },
        },
        .{
            .id = 1,
            .name = "modified.vtu",
            .visible = true,
            .representation = .auto,
            .step_count = 4,
            .active = false,
            .stats = .{ .vertex_count = 120, .cell_count = 40, .step_time = 0.3 },
        },
    };
    // One layer: the primary label and the latest worker stats.
    const single = activeLayerHudFields(rows[0..1], 1, primary);
    try std.testing.expectEqualStrings("base.vtu", single.dataset_label);
    try std.testing.expectEqual(@as(usize, 3), single.vertex_count);

    // Focusing layer 1 switches label, counts, and time at once.
    rows[0].active = false;
    rows[1].active = true;
    const focused = activeLayerHudFields(&rows, 2, primary);
    try std.testing.expectEqualStrings("modified.vtu", focused.dataset_label);
    try std.testing.expectEqual(@as(usize, 120), focused.vertex_count);
    try std.testing.expectEqual(@as(usize, 40), focused.cell_count);
    try std.testing.expectEqual(@as(f64, 0.3), focused.step_time);

    // No active row (list truncated): fall back to the primary values.
    rows[1].active = false;
    const fallback = activeLayerHudFields(&rows, 2, primary);
    try std.testing.expectEqualStrings("base.vtu", fallback.dataset_label);
}

test "detachLayerInto / reinsertStashedLayer undo one layer removal (FR-015)" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    const vtk = "# vtk DataFile Version 3.0\nlayer\nASCII\nDATASET POLYDATA\nPOINTS 1 float\n0 0 0\n";

    var lm: layer_manager.LayerManager = .{};
    defer lm.deinit(gpa);
    for ([_][]const u8{ "a.vtk", "b.vtk", "c.vtk" }) |name| {
        try tmp.dir.writeFile(io, .{ .sub_path = name, .data = vtk });
        const path = try std.fs.path.join(gpa, &.{ root, name });
        defer gpa.free(path);
        _ = try lm.addFromPaths(io, gpa, &.{path}, null);
    }
    try lm.setActive(1);
    lm.layers.items[1].appearance.opacity = 0.45;
    const b_id = lm.layers.items[1].id;

    var stash: layer_manager.LayerManager = .{};
    defer stash.deinit(gpa);

    // Removing the focused middle layer: same fix-up as `LayerManager.removeAt`.
    try detachLayerInto(&lm, gpa, 1, &stash);
    try std.testing.expectEqual(@as(usize, 2), lm.layerCount());
    try std.testing.expectEqual(@as(usize, 1), stash.layerCount());
    try std.testing.expectEqualStrings("c.vtk", lm.layers.items[1].name);
    try std.testing.expectEqual(@as(usize, 1), lm.active_layer_index);

    // Undo: same position, same id / appearance, focused again.
    try lm.setActive(0);
    try std.testing.expectEqual(@as(usize, 1), try reinsertStashedLayer(&lm, gpa, &stash, 1, true));
    try std.testing.expectEqual(@as(usize, 3), lm.layerCount());
    try std.testing.expectEqual(@as(usize, 0), stash.layerCount());
    try std.testing.expectEqual(b_id, lm.layers.items[1].id);
    try std.testing.expectEqual(@as(f32, 0.45), lm.layers.items[1].appearance.opacity);
    try std.testing.expectEqual(@as(usize, 1), lm.active_layer_index);

    // An unfocused layer 0 comes back without stealing the focus.
    try detachLayerInto(&lm, gpa, 0, &stash);
    try std.testing.expectEqual(@as(usize, 0), lm.active_layer_index);
    try std.testing.expectEqual(@as(usize, 0), try reinsertStashedLayer(&lm, gpa, &stash, 0, false));
    try std.testing.expectEqualStrings("a.vtk", lm.layers.items[0].name);
    try std.testing.expectEqual(@as(usize, 1), lm.active_layer_index);

    try std.testing.expectError(error.NothingToUndo, reinsertStashedLayer(&lm, gpa, &stash, 0, false));
    try std.testing.expectError(error.IndexOutOfBounds, detachLayerInto(&lm, gpa, 3, &stash));
}

/// Runs `studioWorkerMain` until the controller is quiescent (every layer's
/// first step parsed), then shuts it down. The loader stays loaded.
fn testRunStudioWorker(ctrl: *StudioCtrl, loader: *StudioLoader) !void {
    const worker_ctx = StudioWorkerCtx{ .ctrl = ctrl, .loader = loader };
    _ = ctrl.userUpdateViewportParams(ctrl.latestParams());
    const th = try std.Thread.spawn(.{}, studioWorkerMain, .{&worker_ctx});
    ctrl.waitForQuiescence();
    ctrl.requestShutdown();
    th.join();
}

/// Loads `a.vtk` as the primary dataset and `b.vtk` as layer 2 (both at
/// x = 0..1, so they overlap until Auto-Space X), the way the Studio does.
fn testLoadTwoStudioLayers(io: std.Io, gpa: std.mem.Allocator, root: []const u8, loader: *StudioLoader, ctrl: *StudioCtrl) !void {
    const a = try std.fs.path.join(gpa, &.{ root, "a.vtk" });
    defer gpa.free(a);
    const b = try std.fs.path.join(gpa, &.{ root, "b.vtk" });
    defer gpa.free(b);
    _ = io;
    try loader.loadDatasetPaths(&.{a}, ctrl, ctrl.debugState().latest_req.slice);
    _ = try loader.addLayerFromPaths(&.{b}, ctrl);
}

test "initial_auto_space_x: the worker spaces the layers along X without overlap after its first pass (005 T014 d)" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    try testWriteTriangleVtk(io, tmp.dir, "a.vtk", 0.0, "pressure");
    try testWriteTriangleVtk(io, tmp.dir, "b.vtk", 0.0, "temperature");

    for ([_]bool{ true, false }) |auto_space| {
        var loader = StudioLoader{ .io = io, .gpa = gpa };
        defer loader.deinit();
        var ctrl = StudioCtrl.init(io, 1, StudioStepPayload.deinitFn);
        defer ctrl.deinit();
        try testLoadTwoStudioLayers(io, gpa, root, &loader, &ctrl);

        // The Studio's startup path for `--auto-space-x`.
        applyStudioStartupComparison(&loader, .{ .initial_auto_space_x = auto_space });
        try std.testing.expectEqual(auto_space, loader.pending_auto_space_x);
        try testRunStudioWorker(&ctrl, &loader);

        loader.mutex.lockUncancelable(io);
        defer loader.mutex.unlock(io);
        const lm = &loader.layers;
        try std.testing.expect(!loader.pending_auto_space_x);
        const l0 = &lm.layers.items[0];
        const l1 = &lm.layers.items[1];
        try std.testing.expect(l0.raw_bbox.isValid() and l1.raw_bbox.isValid());
        const max0 = l0.raw_bbox.max[0] + l0.appearance.offset[0];
        const min1 = l1.raw_bbox.min[0] + l1.appearance.offset[0];
        if (auto_space) {
            // Layer 2 starts right of layer 1's shifted extent, with a gap.
            try std.testing.expect(min1 > max0 + 0.1);
            try std.testing.expectEqual(@as(f32, 0.0), l1.appearance.offset[1]);
            try std.testing.expectEqual(@as(f32, 0.0), l1.appearance.offset[2]);
        } else {
            // Without the flag the offsets stay at zero and the layers overlap.
            try std.testing.expectEqual([3]f32{ 0.0, 0.0, 0.0 }, l1.appearance.offset);
            try std.testing.expect(min1 < max0);
        }
    }
}

test "013 T013: 「自動・面・線・点」 of the second layer changes only that layer; the global default stays .auto (FR-009, research.md 1.2)" {
    const RepresentationMode = layer_manager.RepresentationMode;
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    var env: GuiExportTestEnv = undefined;
    try testT087PlateLayers(&env, io, gpa, tmp.dir, root);
    defer env.deinit();
    var host: StudioHost = .{};
    defer host.dropUndo(gpa);

    const layers = env.loader.layers.layers.items;
    for ([_]RepresentationMode{ .wireframe, .points, .surface, .auto }) |mode| {
        try testT087Act(&env, &host, .{ .layer_set_representation = .{ .id = layers[1].id, .mode = mode } });
        try std.testing.expectEqual(RepresentationMode.auto, layers[0].representation);
        try std.testing.expectEqual(mode, layers[1].representation);
        try std.testing.expectEqual(RepresentationMode.auto, env.ctx.display.representation);
        try std.testing.expectEqual(RepresentationMode.auto, env.ctx.slotRepresentation(0));
        try std.testing.expectEqual(mode, env.ctx.slotRepresentation(1));
    }
    try std.testing.expectEqual(@as(u32, 0), env.ctx.validationErrorCount());
}

test "013 T013: `zvr view --repr wireframe` sets the first layer to wireframe, the global default stays .auto, and a later layer starts in .auto (FR-009, research.md 1.3)" {
    const RepresentationMode = layer_manager.RepresentationMode;
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    try testWritePlateVtk(io, tmp.dir, "a.vtk");
    try testWritePlateVtk(io, tmp.dir, "b.vtk");
    const a = try std.fs.path.join(gpa, &.{ root, "a.vtk" });
    defer gpa.free(a);
    const b = try std.fs.path.join(gpa, &.{ root, "b.vtk" });
    defer gpa.free(b);

    var env: GuiExportTestEnv = undefined;
    try env.init(io, gpa, &[_][]const u8{a});
    defer env.deinit();
    // `zvr view` presets the context's display (`commands.zig`, `setDisplayConfig`).
    env.ctx.display.representation = .wireframe;
    applyStudioStartupRepresentation(&env.ctx, &env.loader);

    const lm = &env.loader.layers;
    try std.testing.expectEqual(RepresentationMode.wireframe, lm.layers.items[0].representation);
    try std.testing.expectEqual(RepresentationMode.auto, env.ctx.display.representation);
    // Slot 0 has the mode before its first upload, and a frame drawn with the
    // slot still empty (before the worker's first result) is valid.
    try std.testing.expectEqual(RepresentationMode.wireframe, env.ctx.slotRepresentation(0));
    const frame = try env.ctx.renderOffscreenFrame(gpa, .{});
    gpa.free(frame);
    try std.testing.expectEqual(@as(u32, 0), env.ctx.validationErrorCount());

    // A layer added later starts in 「自動」 (decided by the kind of data).
    _ = try env.loader.addLayerFromPaths(&[_][]const u8{b}, &env.ctrl);
    try testRunStudioWorker(&env.ctrl, &env.loader);
    try std.testing.expectEqual(RepresentationMode.auto, lm.layers.items[1].representation);
    try env.ctx.ensureSlotCount(2);
    for (lm.layers.items, 0..) |layer, i| _ = try env.ctx.setSlotRepresentation(i, layer.representation);
    try std.testing.expectEqual(RepresentationMode.wireframe, env.ctx.slotRepresentation(0));
    try std.testing.expectEqual(RepresentationMode.auto, env.ctx.slotRepresentation(1));

    // The welcome screen (no data): the value has no layer to go to.
    var empty = StudioLoader{ .io = io, .gpa = gpa };
    defer empty.deinit();
    env.ctx.display.representation = .points;
    applyStudioStartupRepresentation(&env.ctx, &empty);
    try std.testing.expectEqual(RepresentationMode.auto, env.ctx.display.representation);
    try std.testing.expectEqual(@as(u32, 0), env.ctx.validationErrorCount());
}

test "right HUD scalar list follows the active layer (005 FR-008)" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    try testWriteTriangleVtk(io, tmp.dir, "a.vtk", 0.0, "pressure");
    try testWriteTriangleVtk(io, tmp.dir, "b.vtk", 0.0, "temperature");

    var loader = StudioLoader{ .io = io, .gpa = gpa };
    defer loader.deinit();
    var ctrl = StudioCtrl.init(io, 1, StudioStepPayload.deinitFn);
    defer ctrl.deinit();
    try testLoadTwoStudioLayers(io, gpa, root, &loader, &ctrl);
    try testRunStudioWorker(&ctrl, &loader);

    const Has = struct {
        fn name(choices: []const studio_overlay.ScalarChoice, want: []const u8) bool {
            for (choices) |ch| {
                if (std.mem.indexOf(u8, ch.name, want) != null) return true;
            }
            return false;
        }
    };
    // Same refresh the Studio loop runs when `catalog_dirty` is set (the
    // `layer_set_active` action sets it).
    var catalog: StudioCatalog = .{};
    loader.mutex.lockUncancelable(io);
    defer loader.mutex.unlock(io);
    catalog.refreshLocked(&loader, true);
    try std.testing.expect(Has.name(catalog.scalars(), "pressure"));
    try std.testing.expect(!Has.name(catalog.scalars(), "temperature"));

    try loader.layers.setActive(1);
    catalog.refreshLocked(&loader, true);
    try std.testing.expect(Has.name(catalog.scalars(), "temperature"));
    try std.testing.expect(!Has.name(catalog.scalars(), "pressure"));

    try loader.layers.setActive(0);
    catalog.refreshLocked(&loader, true);
    try std.testing.expect(Has.name(catalog.scalars(), "pressure"));
}

test "toolbar ［フォルダを開く］ loads the chosen folder as one sequential dataset; cancel does nothing (004 FR-006)" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    for ([_][]const u8{ "step_1.vtk", "step_2.vtk", "step_10.vtk" }, 0..) |name, k| {
        try testWriteTriangleVtk(io, tmp.dir, name, @floatFromInt(k), "p");
    }

    var folder: [4096]u8 = @splat(0);
    @memcpy(folder[0..root.len], root);
    var paths = [_][]u8{folder[0..root.len]};
    const sel: dialog.Result = .{ .selected = &paths };
    const outcome = openFolderOutcome(sel);
    try std.testing.expectEqualStrings(root, outcome.load);
    try std.testing.expectEqual(OpenFolderOutcome.close_picker, openFolderOutcome(.cancelled));
    try std.testing.expectEqual(OpenFolderOutcome.keep_picker, openFolderOutcome(.unavailable));

    // The `.load` path is `loadPrimaryPaths(&.{folder})`, the same load as the
    // picker's ［このフォルダを開く］ (`load_path`) and a folder argument.
    var loader = StudioLoader{ .io = io, .gpa = gpa };
    defer loader.deinit();
    var ctrl = StudioCtrl.init(io, 1, StudioStepPayload.deinitFn);
    defer ctrl.deinit();
    try loader.loadDatasetPaths(&.{outcome.load}, &ctrl, ctrl.debugState().latest_req.slice);
    try std.testing.expectEqual(@as(usize, 1), loader.layers.layerCount());
    try std.testing.expectEqual(@as(usize, 3), loader.primarySeq().?.stepCount());
}

/// Writes `step_<k>.vtk`: one triangle at x = 10 k .. 10 k + 1 plus `x_shift`
/// (a test tells the files apart by `raw_bbox`), with a dataset-level
/// `TimeValue` of `k / 10` when `with_time`.
fn test012WriteStep(io: std.Io, dir: std.Io.Dir, k: u32, x_shift: f32, with_time: bool) !void {
    var name_buf: [32]u8 = undefined;
    const name = try std.fmt.bufPrint(&name_buf, "step_{d}.vtk", .{k});
    const x0 = @as(f32, @floatFromInt(k)) * 10.0 + x_shift;
    var buf: [512]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try w.writeAll("# vtk DataFile Version 3.0\ntri\nASCII\nDATASET POLYDATA\n");
    if (with_time) try w.print("FIELD FieldData 1\nTimeValue 1 1 double\n{d}\n", .{@as(f64, @floatFromInt(k)) / 10.0});
    try w.print("POINTS 3 float\n{d} 0 0\n{d} 0 0\n{d} 1 0\nPOLYGONS 1 4\n3 0 1 2\n", .{ x0, x0 + 1.0, x0 + 0.5 });
    try dir.writeFile(io, .{ .sub_path = name, .data = w.buffered() });
}

fn test012DeleteStep(io: std.Io, dir: std.Io.Dir, k: u32) !void {
    var name_buf: [32]u8 = undefined;
    try dir.deleteFile(io, try std.fmt.bufPrint(&name_buf, "step_{d}.vtk", .{k}));
}

/// Claims the latest request and runs one worker pass on this thread, as the
/// worker thread would. Returns the committed result, if any.
fn test012WorkerPass(ctrl: *StudioCtrl, loader: *StudioLoader) ?StudioCtrl.RenderedResult {
    const req = ctrl.workerTryStart() orelse return null;
    const ctx = StudioWorkerCtx{ .ctrl = ctrl, .loader = loader };
    studioWorkerRun(&ctx, req);
    return ctrl.takeRenderedResult();
}

/// The UI's part of a result without a GPU: every mesh counts as uploaded
/// (`markUploaded`, `confirmGpuKey`), as in the Studio loop.
fn test012Receive(loader: *StudioLoader, res: *StudioCtrl.RenderedResult) void {
    defer res.payload.deinit();
    for (res.payload.entries) |entry| {
        const idx = loader.layers.findIndexById(entry.layer_id) orelse continue;
        if (entry.has_mesh or entry.already_on_gpu) loader.layers.markUploaded(idx, entry.local_step) catch {};
        if (entry.has_mesh) loader.confirmGpuKey(loader.io, entry.layer_id, entry.key);
    }
}

/// Runs a worker pass and receives it; fails when nothing was committed.
fn test012Show(ctrl: *StudioCtrl, loader: *StudioLoader) !void {
    var res = test012WorkerPass(ctrl, loader) orelse return error.TestNothingCommitted;
    test012Receive(loader, &res);
}

/// Label of the file layer `index` shows at the latest requested step.
fn test012ShownLabel(ctrl: *StudioCtrl, loader: *StudioLoader, index: usize) []const u8 {
    const seq = &loader.layers.layers.items[index].seq;
    const local = layer_manager.clampLocalStep(ctrl.latestParams().step, seq.stepCount());
    return seq.entries[local].label;
}

const Test012Env = struct {
    tmp: std.testing.TmpDir,
    root_buf: [4096]u8 = undefined,
    root: []const u8 = "",
    loader: StudioLoader,
    ctrl: StudioCtrl,

    fn init(self: *Test012Env) !void {
        const io = std.testing.io;
        self.tmp = std.testing.tmpDir(.{});
        self.root = self.root_buf[0..try self.tmp.dir.realPath(io, &self.root_buf)];
        self.loader = .{ .io = io, .gpa = std.testing.allocator };
        self.ctrl = StudioCtrl.init(io, 1, StudioStepPayload.deinitFn);
    }

    fn deinit(self: *Test012Env) void {
        self.ctrl.deinit();
        self.loader.deinit();
        self.tmp.cleanup();
    }

    /// `<root>/<sub>` with `step_<k>.vtk` for every `k` in `steps`.
    fn makeFolder(self: *Test012Env, sub: []const u8, steps: []const u32, with_time: bool) !std.Io.Dir {
        const io = std.testing.io;
        try self.tmp.dir.createDirPath(io, sub);
        const dir = try self.tmp.dir.openDir(io, sub, .{});
        for (steps) |k| try test012WriteStep(io, dir, k, 0.0, with_time);
        return dir;
    }

    fn path(self: *Test012Env, sub: []const u8) ![]u8 {
        return std.fs.path.join(std.testing.allocator, &.{ self.root, sub });
    }

    fn reload(self: *Test012Env) !FolderReload {
        return (try reloadFolderLayers(&self.loader, &self.ctrl, .closed)) orelse error.TestReloadSkipped;
    }
};

test "012 T031 reload: added files keep the shown file by name; settings, order, and other layers stay (US5 1, 2, FR-020, FR-021, reselectInv, cacheGenInv)" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var env: Test012Env = undefined;
    try env.init();
    defer env.deinit();
    var run_a = try env.makeFolder("run_a", &.{ 1, 2, 3 }, false);
    defer run_a.close(io);
    var run_b = try env.makeFolder("run_b", &.{ 1, 2, 3 }, false);
    defer run_b.close(io);
    var single = try env.makeFolder("single", &.{7}, false);
    defer single.close(io);

    const a = try env.path("run_a");
    defer gpa.free(a);
    const b = try env.path("run_b");
    defer gpa.free(b);
    const f = try std.fs.path.join(gpa, &.{ env.root, "single", "step_7.vtk" });
    defer gpa.free(f);
    try env.loader.loadDatasetPaths(&.{a}, &env.ctrl, env.ctrl.debugState().latest_req.slice);
    _ = try env.loader.addLayerFromPaths(&.{f}, &env.ctrl);
    _ = try env.loader.addLayerFromPaths(&.{b}, &env.ctrl);
    try env.loader.layers.setOpacity(0, 0.5);
    try env.loader.layers.setTintPaletteIndex(2, 4);
    const ids = [_]u32{ env.loader.layers.layers.items[0].id, env.loader.layers.layers.items[1].id, env.loader.layers.layers.items[2].id };
    const app0 = env.loader.layers.layers.items[0].appearance;
    const app2 = env.loader.layers.layers.items[2].appearance;

    // Show step_2.vtk (index 1) and let the UI take it.
    _ = env.ctrl.setStep(1);
    try test012Show(&env.ctrl, &env.loader);
    try std.testing.expectEqualStrings("step_2.vtk", test012ShownLabel(&env.ctrl, &env.loader, 0));
    const epoch_before = env.ctrl.debugState().latest_req.epoch;

    // A file before and a file after: step_2.vtk moves to index 2.
    try test012WriteStep(io, run_a, 0, 0.0, false);
    try test012WriteStep(io, run_a, 4, 0.0, false);
    const res = try env.reload();
    try std.testing.expectEqualStrings("run_a: 再読み込みしました（5 ステップ）、2 個のファイルが増えました / run_b: 再読み込みしました（3 ステップ）", res.toast.text());
    try std.testing.expect(res.primary_replaced);
    try std.testing.expectEqual(@as(usize, 2), res.replaced);

    const st = env.ctrl.debugState();
    try std.testing.expect(st.latest_req.epoch > epoch_before);
    try std.testing.expectEqual(@as(u32, 5), st.total_steps);
    try std.testing.expectEqual(@as(u32, 2), st.latest_req.step);
    try std.testing.expectEqualStrings("step_2.vtk", test012ShownLabel(&env.ctrl, &env.loader, 0));
    try std.testing.expectEqualStrings("step_3.vtk", test012ShownLabel(&env.ctrl, &env.loader, 2));
    try env.ctrl.checkInvariants();

    // Same ids, order, names, and appearance; the file layer was not read again.
    const lm = &env.loader.layers;
    for (ids, 0..) |id, i| try std.testing.expectEqual(id, lm.layers.items[i].id);
    try std.testing.expectEqualStrings("run_a", lm.layers.items[0].name);
    try std.testing.expectEqualStrings("step_7.vtk", lm.layers.items[1].name);
    try std.testing.expectEqualStrings("run_b", lm.layers.items[2].name);
    try std.testing.expectEqual(app0, lm.layers.items[0].appearance);
    try std.testing.expectEqual(app2, lm.layers.items[2].appearance);
    try std.testing.expect(lm.layers.items[0].seq.opened_from_directory);
    try std.testing.expect(lm.layers.items[1].uploaded_step != null);
    try std.testing.expect(env.loader.gpu_keys.get(ids[1]) != null);
    try std.testing.expect(env.loader.gpu_keys.get(ids[0]) == null);

    // The new index 2 is read from step_2.vtk, not from the cache of the old index.
    var after = test012WorkerPass(&env.ctrl, &env.loader) orelse return error.TestNothingCommitted;
    defer test012Receive(&env.loader, &after);
    try std.testing.expect(after.payload.entries[0].has_mesh);
    try std.testing.expectEqual(@as(u32, 2), after.payload.entries[0].local_step);
    try std.testing.expectEqual(@as(f32, 20.0), lm.layers.items[0].raw_bbox.min[0]);
    try std.testing.expect(after.payload.entries[1].already_on_gpu);
}

test "012 T031 reload: lost files are counted, a lost shown file moves to the one before it (US5 3, 4, FR-021, FR-022, staleResultInv, globalStepBoundsInv)" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var env: Test012Env = undefined;
    try env.init();
    defer env.deinit();
    var run = try env.makeFolder("run", &.{ 1, 2, 3, 4 }, false);
    defer run.close(io);
    const p = try env.path("run");
    defer gpa.free(p);
    try env.loader.loadDatasetPaths(&.{p}, &env.ctrl, env.ctrl.debugState().latest_req.slice);
    _ = env.ctrl.setStep(1);
    try test012Show(&env.ctrl, &env.loader);

    // A file not shown is lost: one fewer step, the same file.
    try test012DeleteStep(io, run, 4);
    var res = try env.reload();
    try std.testing.expectEqualStrings("run: 再読み込みしました（3 ステップ）、1 個のファイルが見つからなくなりました", res.toast.text());
    try std.testing.expectEqual(@as(u32, 3), env.ctrl.debugState().total_steps);
    try std.testing.expectEqualStrings("step_2.vtk", test012ShownLabel(&env.ctrl, &env.loader, 0));
    try test012Show(&env.ctrl, &env.loader);

    // The shown file is lost: the one before it, read from its own file.
    try test012DeleteStep(io, run, 2);
    res = try env.reload();
    try std.testing.expect(std.mem.endsWith(u8, res.toast.text(), "1 個のファイルが見つからなくなりました"));
    try std.testing.expectEqualStrings("step_1.vtk", test012ShownLabel(&env.ctrl, &env.loader, 0));
    try std.testing.expectEqual(@as(u32, 0), env.ctrl.debugState().latest_req.step);
    try test012Show(&env.ctrl, &env.loader);
    try std.testing.expectEqual(@as(f32, 10.0), env.loader.layers.layers.items[0].raw_bbox.min[0]);

    // Nothing before it: the first file.
    try test012WriteStep(io, run, 5, 0.0, false);
    try test012DeleteStep(io, run, 1);
    res = try env.reload();
    try std.testing.expectEqualStrings("step_3.vtk", test012ShownLabel(&env.ctrl, &env.loader, 0));
    try std.testing.expectEqual(@as(u32, 0), env.ctrl.debugState().latest_req.step);
    try env.ctrl.checkInvariants();
}

test "012 T031 reload: an empty or missing folder keeps the old list; no folder layer does nothing (US5 5, 6, FR-023, FR-024)" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var env: Test012Env = undefined;
    try env.init();
    defer env.deinit();

    // Only a file layer: nothing is read again, and the epoch stays.
    var single = try env.makeFolder("single", &.{1}, false);
    defer single.close(io);
    const f = try std.fs.path.join(gpa, &.{ env.root, "single", "step_1.vtk" });
    defer gpa.free(f);
    try env.loader.loadDatasetPaths(&.{f}, &env.ctrl, env.ctrl.debugState().latest_req.slice);
    var epoch = env.ctrl.debugState().latest_req.epoch;
    var res = try env.reload();
    try std.testing.expectEqualStrings("再読み込みできるのは、フォルダで開いたデータだけです", res.toast.text());
    try std.testing.expectEqual(@as(usize, 0), res.replaced);
    try std.testing.expectEqual(epoch, env.ctrl.debugState().latest_req.epoch);

    var run = try env.makeFolder("run", &.{ 1, 2 }, false);
    const p = try env.path("run");
    defer gpa.free(p);
    try env.loader.loadDatasetPaths(&.{p}, &env.ctrl, env.ctrl.debugState().latest_req.slice);
    _ = env.ctrl.setStep(1);
    try test012Show(&env.ctrl, &env.loader);

    // No data left: the old list stays.
    try test012DeleteStep(io, run, 1);
    try test012DeleteStep(io, run, 2);
    epoch = env.ctrl.debugState().latest_req.epoch;
    res = try env.reload();
    try std.testing.expectEqualStrings("フォルダにデータがありません: run", res.toast.text());
    try std.testing.expectEqual(@as(usize, 0), res.replaced);
    try std.testing.expectEqual(@as(u32, 2), env.loader.layers.layers.items[0].seq.stepCount());
    try std.testing.expectEqual(epoch, env.ctrl.debugState().latest_req.epoch);
    try std.testing.expect(env.loader.layers.layers.items[0].uploaded_step != null);

    // The folder is gone.
    run.close(io);
    try env.tmp.dir.deleteTree(io, "run");
    res = try env.reload();
    try std.testing.expectEqualStrings("フォルダを開けません: run", res.toast.text());
    try std.testing.expectEqual(@as(u32, 2), env.loader.layers.layers.items[0].seq.stepCount());
    try std.testing.expectEqualStrings("step_2.vtk", test012ShownLabel(&env.ctrl, &env.loader, 0));

    // A file now has the folder's name: it is not opened as a folder.
    try env.tmp.dir.writeFile(io, .{ .sub_path = "run", .data = "x" });
    res = try env.reload();
    try std.testing.expectEqualStrings("フォルダを開けません: run", res.toast.text());
    try std.testing.expect(env.loader.layers.layers.items[0].seq.opened_from_directory);
}

test "012 T031 reload: new content under the same names is read again, playback goes on, and exports block it (FR-025, FR-026, cacheGenInv)" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var env: Test012Env = undefined;
    try env.init();
    defer env.deinit();
    var run = try env.makeFolder("run", &.{ 1, 2 }, false);
    defer run.close(io);
    const p = try env.path("run");
    defer gpa.free(p);
    try env.loader.loadDatasetPaths(&.{p}, &env.ctrl, env.ctrl.debugState().latest_req.slice);
    try test012Show(&env.ctrl, &env.loader);

    // Without a reload the same request is already on the GPU (the reload
    // below must not be served from it).
    _ = env.ctrl.userUpdateViewportParams(env.ctrl.latestParams());
    {
        var again = test012WorkerPass(&env.ctrl, &env.loader) orelse return error.TestNothingCommitted;
        defer test012Receive(&env.loader, &again);
        try std.testing.expect(again.payload.entries[0].already_on_gpu);
    }

    // Same names, new content, while playing.
    try test012WriteStep(io, run, 1, 5.0, false);
    env.ctrl.setPlaying(true);
    const epoch = env.ctrl.debugState().latest_req.epoch;
    const res = try env.reload();
    try std.testing.expectEqualStrings("run: 再読み込みしました（2 ステップ）", res.toast.text());
    const st = env.ctrl.debugState();
    try std.testing.expect(st.latest_req.epoch > epoch);
    try std.testing.expect(st.is_playing);
    try std.testing.expectEqual(@as(u32, 0), st.latest_req.step);
    var after = test012WorkerPass(&env.ctrl, &env.loader) orelse return error.TestNothingCommitted;
    defer test012Receive(&env.loader, &after);
    try std.testing.expect(after.payload.entries[0].has_mesh);
    try std.testing.expect(!after.payload.entries[0].already_on_gpu);
    try std.testing.expectEqual(@as(f32, 15.0), env.loader.layers.layers.items[0].raw_bbox.min[0]);

    // During an export and its fallback question: nothing, not even a toast.
    try test012WriteStep(io, run, 3, 0.0, false);
    for ([_]studio_overlay.ExportModalPhase{ .exporting_progress, .confirm_fallback }) |phase| {
        const e = env.ctrl.debugState().latest_req.epoch;
        try std.testing.expect((try reloadFolderLayers(&env.loader, &env.ctrl, phase)) == null);
        try std.testing.expectEqual(@as(u32, 2), env.loader.layers.layers.items[0].seq.stepCount());
        try std.testing.expectEqual(e, env.ctrl.debugState().latest_req.epoch);
    }
}

test "012 T031 reload while the worker holds a request of the old list: its result never reaches the UI (staleResultInv, globalStepBoundsInv)" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var env: Test012Env = undefined;
    try env.init();
    defer env.deinit();
    var run = try env.makeFolder("run", &.{ 1, 2, 3, 4 }, false);
    defer run.close(io);
    const p = try env.path("run");
    defer gpa.free(p);
    try env.loader.loadDatasetPaths(&.{p}, &env.ctrl, env.ctrl.debugState().latest_req.slice);
    try test012Show(&env.ctrl, &env.loader);

    // A result of the old list committed but not yet taken: dropped.
    _ = env.ctrl.setStep(1);
    {
        const req = env.ctrl.workerTryStart().?;
        const ctx = StudioWorkerCtx{ .ctrl = &env.ctrl, .loader = &env.loader };
        studioWorkerRun(&ctx, req);
    }
    try std.testing.expect(env.ctrl.debugState().has_pending_result);
    try test012WriteStep(io, run, 0, 0.0, false);
    _ = try env.reload();
    try std.testing.expect(env.ctrl.takeRenderedResult() == null);

    // The last step is being loaded when the list shrinks: the claimed request
    // is aborted, every step index stays inside the new total.
    _ = env.ctrl.setStep(4);
    const req = env.ctrl.workerTryStart().?;
    try std.testing.expectEqual(@as(u32, 4), req.step);
    try test012DeleteStep(io, run, 4);
    try test012DeleteStep(io, run, 3);
    _ = try env.reload();
    var st = env.ctrl.debugState();
    try std.testing.expectEqual(@as(u32, 3), st.total_steps);
    try std.testing.expect(st.active_req.step < st.total_steps);
    try std.testing.expect(st.rendered_req.step < st.total_steps);
    try std.testing.expectEqual(@as(u32, 2), st.latest_req.step);
    try std.testing.expectEqualStrings("step_2.vtk", test012ShownLabel(&env.ctrl, &env.loader, 0));
    try env.ctrl.checkInvariants();

    // The old request finishes into nothing; the next one loads step_2.vtk.
    const ctx = StudioWorkerCtx{ .ctrl = &env.ctrl, .loader = &env.loader };
    studioWorkerRun(&ctx, req);
    try std.testing.expect(env.ctrl.takeRenderedResult() == null);
    try std.testing.expect(!env.ctrl.workerFinishCommit(req, .{ .entries = &.{}, .gpa = gpa }));
    st = env.ctrl.debugState();
    try std.testing.expectEqual(StudioCtrl.WorkerState.idle, st.worker_state);
    try test012Show(&env.ctrl, &env.loader);
    try std.testing.expectEqual(@as(f32, 20.0), env.loader.layers.layers.items[0].raw_bbox.min[0]);
    try env.ctrl.checkInvariants();
}

/// Writes `dir` with two one-point VTU steps whose field array `field_name`
/// holds `times` (Float64); `TimeValue` makes it a time (013 FR-032).
fn test013WriteFieldFolder(env: *Test012Env, dir: []const u8, field_name: []const u8, times: [2]f64) ![]u8 {
    return test034WriteFieldFolder(env, dir, field_name, times, false);
}

/// `test013WriteFieldFolder`, with `<FieldData>` after the piece when `late`
/// (only a whole scan finds it, not the head scan; 013 FR-034).
fn test034WriteFieldFolder(env: *Test012Env, dir: []const u8, field_name: []const u8, times: [2]f64, late: bool) ![]u8 {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    try env.tmp.dir.createDirPath(io, dir);
    for (times, 0..) |t, k| {
        const xml = if (late)
            try dataset_sequence.test034LateFieldVtuAlloc(gpa, field_name, t)
        else
            try dataset_sequence.test013FieldVtuAlloc(gpa, "Float64", field_name, t);
        defer gpa.free(xml);
        var name_buf: [64]u8 = undefined;
        try env.tmp.dir.writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&name_buf, "{s}/s_{d}.vtu", .{ dir, k + 1 }), .data = xml });
    }
    return env.path(dir);
}

/// Opens `dirs` as layers (the first as the data, the rest added), runs
/// 「時間変数を検出」 with one worker pass, and returns the catalog the loop
/// builds after it.
fn test013OpenScanned(env: *Test012Env, paths: []const []const u8, catalog: *StudioCatalog) !void {
    try env.loader.loadDatasetPaths(&.{paths[0]}, &env.ctrl, env.ctrl.debugState().latest_req.slice);
    for (paths[1..]) |p| _ = try env.loader.addLayerFromPaths(&.{p}, &env.ctrl);
    env.loader.scan_requested = true;
    try test012Show(&env.ctrl, &env.loader);
    env.loader.mutex.lockUncancelable(env.loader.io);
    defer env.loader.mutex.unlock(env.loader.io);
    catalog.refreshLocked(&env.loader, false);
}

/// Index of the candidate `name` in `catalog`, or an error.
fn test013TimeChoice(catalog: *const StudioCatalog, name: []const u8) !u32 {
    var found: ?u32 = null;
    for (catalog.timeAxes(), 0..) |item, i| {
        if (!std.ascii.eqlIgnoreCase(item.name, name)) continue;
        // Each name once.
        if (found != null) return error.TestDuplicateTimeChoice;
        found = @intCast(i);
    }
    return found orelse error.TestNoTimeChoice;
}

/// Chooses candidate `id` as the Studio loop does and runs one worker pass;
/// the caller frees the result.
fn test013ChooseTime(env: *Test012Env, catalog: *const StudioCatalog, id: u32) !StudioCtrl.RenderedResult {
    _ = env.ctrl.resetDatasetShape(.{ .total_steps = 2, .time_axis_count = catalog.time_axis_count }, env.ctrl.latestParams());
    _ = env.ctrl.setTimeAxis(id);
    return test012WorkerPass(&env.ctrl, &env.loader) orelse error.TestNothingCommitted;
}

test "013 T050: the chosen time axis goes by name to every layer; a layer without it keeps the step order and is marked missing; the scan covers every layer (FR-032)" {
    const gpa = std.testing.allocator;
    var env: Test012Env = undefined;
    try env.init();
    defer env.deinit();
    // After the piece: only ［時間の候補を探す］ finds them (013 FR-034).
    const dir_b = try test034WriteFieldFolder(&env, "b", "TimeValue", .{ 5.0, 6.0 }, true);
    defer gpa.free(dir_b);
    const dir_c = try test034WriteFieldFolder(&env, "c", "TimeValue", .{ 7.0, 8.0 }, true);
    defer gpa.free(dir_c);
    const dir_a = try test013WriteFieldFolder(&env, "a", "Other", .{ 1.0, 2.0 });
    defer gpa.free(dir_a);
    var catalog: StudioCatalog = .{};
    try test013OpenScanned(&env, &.{ dir_b, dir_c, dir_a }, &catalog);

    // ［時間の候補を探す］ looked at every layer.
    for (env.loader.layers.layers.items[0..2]) |*layer| {
        try std.testing.expect(layer.seq.findTimeAxis("TimeValue") != null);
    }
    var res = try test013ChooseTime(&env, &catalog, try test013TimeChoice(&catalog, "TimeValue"));
    defer res.payload.deinit();
    const want = [_]struct { t: f64, missing: bool }{
        .{ .t = 5.0, .missing = false },
        .{ .t = 7.0, .missing = false },
        // No TimeValue: step 1 of the step order, marked for 「t=—」.
        .{ .t = 0.0, .missing = true },
    };
    for (want, res.payload.entries, 0..) |w, e, i| {
        errdefer std.debug.print("  ^ T050 layer {d}\n", .{i});
        try std.testing.expectEqual(w.t, e.stats.step_time);
        try std.testing.expectEqual(w.missing, e.stats.step_time_missing);
    }
    // The step order chosen by the user is not 「missing」.
    var res_seq = try test013ChooseTime(&env, &catalog, try test013TimeChoice(&catalog, dataset_sequence.sequence_index_name));
    defer res_seq.payload.deinit();
    for (res_seq.payload.entries) |e| try std.testing.expect(!e.stats.step_time_missing);
}

test "013 T050: a time axis only a later layer has is a candidate, and choosing it times that layer and marks the first one missing (FR-032)" {
    const gpa = std.testing.allocator;
    var env: Test012Env = undefined;
    try env.init();
    defer env.deinit();
    const dir_a = try test013WriteFieldFolder(&env, "a", "Other", .{ 1.0, 2.0 });
    defer gpa.free(dir_a);
    const dir_b = try test013WriteFieldFolder(&env, "b", "TimeValue", .{ 5.0, 6.0 });
    defer gpa.free(dir_b);
    var catalog: StudioCatalog = .{};
    try test013OpenScanned(&env, &.{ dir_a, dir_b }, &catalog);

    var res = try test013ChooseTime(&env, &catalog, try test013TimeChoice(&catalog, "TimeValue"));
    defer res.payload.deinit();
    try std.testing.expect(res.payload.entries[0].stats.step_time_missing);
    try std.testing.expectEqual(@as(f64, 0.0), res.payload.entries[0].stats.step_time);
    try std.testing.expect(!res.payload.entries[1].stats.step_time_missing);
    try std.testing.expectEqual(@as(f64, 5.0), res.payload.entries[1].stats.step_time);
}

test "013 T050: hiding every layer that has the chosen time axis shows the step order without 「t=—」; showing one again brings the axis back (FR-032)" {
    const gpa = std.testing.allocator;
    var env: Test012Env = undefined;
    try env.init();
    defer env.deinit();
    const dir_a = try test013WriteFieldFolder(&env, "a", "Other", .{ 1.0, 2.0 });
    defer gpa.free(dir_a);
    const dir_b = try test013WriteFieldFolder(&env, "b", "TimeValue", .{ 5.0, 6.0 });
    defer gpa.free(dir_b);
    var catalog: StudioCatalog = .{};
    try test013OpenScanned(&env, &.{ dir_a, dir_b }, &catalog);
    const id = try test013TimeChoice(&catalog, "TimeValue");
    {
        env.loader.mutex.lockUncancelable(env.loader.io);
        defer env.loader.mutex.unlock(env.loader.io);
        env.loader.chooseTimeAxisLocked(id);
    }
    var res = try test013ChooseTime(&env, &catalog, id);
    res.payload.deinit();

    try env.loader.layers.setVisible(1, false);
    _ = env.ctrl.userUpdateViewportParams(env.ctrl.latestParams());
    var hidden = test012WorkerPass(&env.ctrl, &env.loader) orelse return error.TestNothingCommitted;
    defer hidden.payload.deinit();
    try std.testing.expect(!hidden.payload.entries[0].stats.step_time_missing);
    try std.testing.expectEqual(dataset_sequence.TimeVariableKind.sequence_index, env.loader.layers.layers.items[0].seq.timeAxis().kind);
    {
        env.loader.mutex.lockUncancelable(env.loader.io);
        defer env.loader.mutex.unlock(env.loader.io);
        catalog.refreshLocked(&env.loader, false);
    }
    try std.testing.expectError(error.TestNoTimeChoice, test013TimeChoice(&catalog, "TimeValue"));

    try env.loader.layers.setVisible(1, true);
    _ = env.ctrl.userUpdateViewportParams(env.ctrl.latestParams());
    var shown = test012WorkerPass(&env.ctrl, &env.loader) orelse return error.TestNothingCommitted;
    defer shown.payload.deinit();
    try std.testing.expect(shown.payload.entries[0].stats.step_time_missing);
    try std.testing.expect(!shown.payload.entries[1].stats.step_time_missing);
    try std.testing.expectEqual(@as(f64, 5.0), shown.payload.entries[1].stats.step_time);
}

test "013 T050: a time axis whose name is longer than the list shows (65 bytes and more) is chosen and given by its whole name (FR-032)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var env: Test012Env = undefined;
    try env.init();
    defer env.deinit();
    const long = "physical_time_in_seconds_since_the_start_of_the_run_of_the_solver_x";
    try std.testing.expect(long.len > StudioCatalog.name_cap);
    try env.tmp.dir.createDirPath(io, "c");
    for ([_][]const u8{ "0.5", "1.5" }, 0..) |t, k| {
        var name_buf: [32]u8 = undefined;
        var data_buf: [256]u8 = undefined;
        try env.tmp.dir.writeFile(io, .{
            .sub_path = try std.fmt.bufPrint(&name_buf, "c/p_{d}.csv", .{k + 1}),
            .data = try std.fmt.bufPrint(&data_buf, "x,y,z,{s}\n0,0,0,{s}\n", .{ long, t }),
        });
    }
    const dir_c = try env.path("c");
    defer gpa.free(dir_c);
    var catalog: StudioCatalog = .{};
    try test013OpenScanned(&env, &.{dir_c}, &catalog);
    var id: ?u32 = null;
    for (catalog.timeAxes(), 0..) |item, i| {
        if (std.mem.startsWith(u8, long, item.name) and item.name.len > 8) id = @intCast(i);
    }
    // Chosen by the list, and by the id alone (nothing chosen yet).
    for ([_]bool{ false, true }) |choose| {
        if (choose) {
            env.loader.mutex.lockUncancelable(io);
            defer env.loader.mutex.unlock(io);
            env.loader.chooseTimeAxisLocked(id orelse return error.TestNoTimeChoice);
        }
        var res = try test013ChooseTime(&env, &catalog, id orelse return error.TestNoTimeChoice);
        defer res.payload.deinit();
        errdefer std.debug.print("T050 long name, chosen by the list: {}\n", .{choose});
        try std.testing.expect(!res.payload.entries[0].stats.step_time_missing);
        try std.testing.expectEqual(@as(f64, 0.5), res.payload.entries[0].stats.step_time);
    }
}

test "013 T050: hiding a layer changes the time axis candidates without stopping playback (FR-032)" {
    const gpa = std.testing.allocator;
    var env: Test012Env = undefined;
    try env.init();
    defer env.deinit();
    const dir_a = try test013WriteFieldFolder(&env, "a", "Other", .{ 1.0, 2.0 });
    defer gpa.free(dir_a);
    const dir_b = try test013WriteFieldFolder(&env, "b", "TimeValue", .{ 5.0, 6.0 });
    defer gpa.free(dir_b);
    var catalog: StudioCatalog = .{};
    try test013OpenScanned(&env, &.{ dir_a, dir_b }, &catalog);
    const io = env.loader.io;
    const Sync = struct {
        fn run(e: *Test012Env, cat: *StudioCatalog) void {
            e.loader.mutex.lockUncancelable(e.loader.io);
            const sync = blk: {
                defer e.loader.mutex.unlock(e.loader.io);
                cat.refreshLocked(&e.loader, false);
                break :blk studioShapeSyncLocked(&e.loader, cat);
            };
            applyStudioShapeSync(&e.ctrl, sync);
        }
    };
    Sync.run(&env, &catalog);
    const count_shown = catalog.time_axis_count;
    env.ctrl.setPlaying(true);
    try std.testing.expect(env.ctrl.playbackSnapshot().is_playing);

    {
        env.loader.mutex.lockUncancelable(io);
        defer env.loader.mutex.unlock(io);
        try env.loader.layers.setVisible(1, false);
    }
    Sync.run(&env, &catalog);
    // The candidates did change (TimeValue is gone) ...
    try std.testing.expect(catalog.time_axis_count < count_shown);
    try std.testing.expectEqual(catalog.time_axis_count, env.loader.shape_time_count);
    // ... and playback goes on.
    try std.testing.expect(env.ctrl.playbackSnapshot().is_playing);
}

test "013 T050: removing layer 0 keeps the chosen time axis for the other layers (FR-032)" {
    const gpa = std.testing.allocator;
    var env: Test012Env = undefined;
    try env.init();
    defer env.deinit();
    const dir_a = try test013WriteFieldFolder(&env, "a", "Other", .{ 1.0, 2.0 });
    defer gpa.free(dir_a);
    const dir_b = try test013WriteFieldFolder(&env, "b", "TimeValue", .{ 5.0, 6.0 });
    defer gpa.free(dir_b);
    var catalog: StudioCatalog = .{};
    try test013OpenScanned(&env, &.{ dir_a, dir_b }, &catalog);
    {
        env.loader.mutex.lockUncancelable(env.loader.io);
        defer env.loader.mutex.unlock(env.loader.io);
        env.loader.chooseTimeAxisLocked(try test013TimeChoice(&catalog, dataset_sequence.sequence_index_name));
    }
    var res = try test013ChooseTime(&env, &catalog, try test013TimeChoice(&catalog, dataset_sequence.sequence_index_name));
    res.payload.deinit();

    try env.loader.removeLayerAt(0, &env.ctrl, env.ctrl.debugState().latest_req.slice, null);
    _ = env.ctrl.userUpdateViewportParams(env.ctrl.latestParams());
    var after = test012WorkerPass(&env.ctrl, &env.loader) orelse return error.TestNothingCommitted;
    defer after.payload.deinit();
    // Still the step order the user chose, not the TimeValue found in the head.
    try std.testing.expectEqual(@as(f64, 0.0), after.payload.entries[0].stats.step_time);
}

/// The worker's entry of layer `id` in `res`, or an error.
fn test034Entry(res: *const StudioCtrl.RenderedResult, id: u32) !LayerCommitEntry {
    for (res.payload.entries) |e| {
        if (e.layer_id == id) return e;
    }
    return error.TestNoEntry;
}

test "013 T033: hiding the only layer with the time axis by its eye icon (the action, as on the screen) shows the step order on the other layer and the list points at it; showing it again brings the axis back (FR-032)" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp_env: Test012Env = undefined;
    try tmp_env.init();
    defer tmp_env.deinit();
    const dir_c = try test013WriteFieldFolder(&tmp_env, "c", "TimeValue", .{ 0.1, 0.35 });
    defer gpa.free(dir_c);
    const dir_b = try test013WriteFieldFolder(&tmp_env, "b", "Other", .{ 1.0, 2.0 });
    defer gpa.free(dir_b);

    var env: GuiExportTestEnv = undefined;
    try env.init(io, gpa, &.{dir_c});
    defer env.deinit();
    _ = try env.loader.addLayerFromPaths(&.{dir_b}, &env.ctrl);
    _ = env.ctrl.userUpdateViewportParams(env.ctrl.latestParams());
    var opened = test012WorkerPass(&env.ctrl, &env.loader) orelse return error.TestNothingCommitted;
    opened.payload.deinit();
    const id_c = env.loader.layers.layers.items[0].id;
    const id_b = env.loader.layers.layers.items[1].id;
    var host: StudioHost = .{};
    defer host.dropUndo(gpa);
    var catalog: StudioCatalog = .{};
    const Sync = struct {
        /// The part of the loop after a worker result: the list, the shape,
        /// and the list's choice.
        fn run(e: *GuiExportTestEnv, cat: *StudioCatalog) void {
            e.loader.mutex.lockUncancelable(e.io);
            var shown: ?u32 = null;
            const sync = blk: {
                defer e.loader.mutex.unlock(e.io);
                cat.refreshLocked(&e.loader, false);
                const sy = studioShapeSyncLocked(&e.loader, cat);
                shown = studioShownTimeAxisIdLocked(&e.loader);
                break :blk sy;
            };
            applyStudioShapeSync(&e.ctrl, sync);
            if (shown) |id| _ = e.ctrl.setTimeAxis(id);
            // The worker takes what this asked for, as it does at once on the screen.
            if (test012WorkerPass(&e.ctrl, &e.loader)) |r| {
                var res = r;
                res.payload.deinit();
            }
        }
    };
    Sync.run(&env, &catalog);

    // The eye icon of layer c: the screen asks the worker again.
    try testT087Act(&env, &host, .{ .layer_toggle_visible = id_c });
    var hidden = test012WorkerPass(&env.ctrl, &env.loader) orelse return error.TestNothingCommitted;
    defer hidden.payload.deinit();
    const b_hidden = try test034Entry(&hidden, id_b);
    try std.testing.expect(!b_hidden.stats.step_time_missing);
    try std.testing.expectEqual(@as(f64, 0.0), b_hidden.stats.step_time);
    Sync.run(&env, &catalog);
    // The list points at the step order, not past its end.
    const shown_id = env.ctrl.latestParams().time_axis_id;
    try std.testing.expect(shown_id < catalog.timeAxes().len);
    try std.testing.expectEqualStrings(dataset_sequence.sequence_index_name, catalog.timeAxes()[shown_id].name);

    // Shown again: TimeValue, and 「—」 on b.
    try testT087Act(&env, &host, .{ .layer_toggle_visible = id_c });
    var shown = test012WorkerPass(&env.ctrl, &env.loader) orelse return error.TestNothingCommitted;
    defer shown.payload.deinit();
    try std.testing.expectEqual(@as(f64, 0.1), (try test034Entry(&shown, id_c)).stats.step_time);
    try std.testing.expect((try test034Entry(&shown, id_b)).stats.step_time_missing);
    Sync.run(&env, &catalog);
    try std.testing.expectEqualStrings("TimeValue", catalog.timeAxes()[env.ctrl.latestParams().time_axis_id].name);
}

test "013 T050: a folder reload of layer 0 keeps the chosen time axis even when layer 0 does not have it (FR-032)" {
    const gpa = std.testing.allocator;
    var env: Test012Env = undefined;
    try env.init();
    defer env.deinit();
    const dir_a = try test013WriteFieldFolder(&env, "a", "Other", .{ 1.0, 2.0 });
    defer gpa.free(dir_a);
    const dir_b = try test013WriteFieldFolder(&env, "b", "TimeValue", .{ 5.0, 6.0 });
    defer gpa.free(dir_b);
    var catalog: StudioCatalog = .{};
    try test013OpenScanned(&env, &.{ dir_a, dir_b }, &catalog);
    const id = try test013TimeChoice(&catalog, "TimeValue");
    {
        env.loader.mutex.lockUncancelable(env.loader.io);
        defer env.loader.mutex.unlock(env.loader.io);
        env.loader.chooseTimeAxisLocked(id);
    }
    var res = try test013ChooseTime(&env, &catalog, id);
    res.payload.deinit();

    _ = try env.reload();
    // After the scan the loop chooses this name again (`pending_time_var`).
    try std.testing.expectEqualStrings("TimeValue", env.loader.pending_time_var.?);
}

test "013 T050: a GUI export after choosing a time axis only a later layer has times the layers as the screen does on llvmpipe (FR-032)" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp_env: Test012Env = undefined;
    try tmp_env.init();
    defer tmp_env.deinit();
    const dir_a = try test013WriteFieldFolder(&tmp_env, "a", "Other", .{ 1.0, 2.0 });
    defer gpa.free(dir_a);
    const dir_b = try test013WriteFieldFolder(&tmp_env, "b", "TimeValue", .{ 5.0, 6.0 });
    defer gpa.free(dir_b);
    const out_dir = try tmp_env.path("out");
    defer gpa.free(out_dir);
    try tmp_env.tmp.dir.createDirPath(io, "out");

    var env: GuiExportTestEnv = undefined;
    try env.init(io, gpa, &.{dir_a});
    defer env.deinit();
    _ = try env.loader.addLayerFromPaths(&.{dir_b}, &env.ctrl);
    env.loader.scan_requested = true;
    try test012Show(&env.ctrl, &env.loader);
    var catalog: StudioCatalog = .{};
    {
        env.loader.mutex.lockUncancelable(io);
        defer env.loader.mutex.unlock(io);
        catalog.refreshLocked(&env.loader, false);
    }
    const id = try test013TimeChoice(&catalog, "TimeValue");
    _ = env.ctrl.resetDatasetShape(.{ .total_steps = 2, .time_axis_count = catalog.time_axis_count }, env.ctrl.latestParams());
    {
        env.loader.mutex.lockUncancelable(io);
        defer env.loader.mutex.unlock(io);
        env.loader.chooseTimeAxisLocked(id);
    }
    _ = env.ctrl.setTimeAxis(id);
    try test012Show(&env.ctrl, &env.loader);
    env.loader.layers.comparison.show_compare_hud = true;
    // The stats below come from the export, not from the screen.
    for (env.loader.layers.layers.items) |*layer| layer.stats = .{};

    var settings: studio_overlay.ExportSettings = .{};
    settings.setFormat(.png);
    settings.size_choice = .custom;
    settings.custom_width = 64;
    settings.custom_height = 64;
    const unused_ffmpeg = [_]ffmpeg_locator.Candidate{.{ .path = "/nonexistent/ffmpeg", .source = .option }};
    env.exportGui(settings, out_dir, "t050", 64, 64, &unused_ffmpeg);
    _ = try env.expectCompleted("T050 export");
    try std.testing.expectEqual(@as(u32, 0), env.ctx.validationErrorCount());
    // The rows of the comparison summary: layer 0 has no TimeValue (「t=—」),
    // layer 1 is at its TimeValue 5, as on the screen.
    const layers = env.loader.layers.layers.items;
    try std.testing.expect(layers[0].stats.step_time_missing);
    try std.testing.expect(!layers[1].stats.step_time_missing);
    try std.testing.expectEqual(@as(f64, 5.0), layers[1].stats.step_time);

    // The caption of the active layer 0 in an SVG reads 「t = —」.
    try env.loader.layers.setActive(0);
    var svg_settings: studio_overlay.ExportSettings = .{};
    svg_settings.setFormat(.svg);
    svg_settings.size_choice = .custom;
    svg_settings.custom_width = 64;
    svg_settings.custom_height = 64;
    env.exportGui(svg_settings, out_dir, "t050", 64, 64, &unused_ffmpeg);
    const svg_path = try env.expectCompleted("T050 SVG export");
    const svg = try std.Io.Dir.cwd().readFileAlloc(io, svg_path, gpa, .limited(1 << 20));
    defer gpa.free(svg);
    errdefer std.debug.print("T050 SVG: {s}\n", .{svg_path});
    try std.testing.expect(std.mem.indexOf(u8, svg, "t = \u{2014}<") != null);
}

test "013 T050: the playback bar and the step line take 「—」 from the active layer's row (activeLayerHudFields, FR-032)" {
    var rows = [_]studio_overlay.LayerRowView{
        .{ .id = 1, .name = "a", .visible = true, .representation = .auto, .step_count = 2, .active = true },
        .{ .id = 2, .name = "b", .visible = true, .representation = .auto, .step_count = 2, .active = false },
    };
    rows[0].stats.step_time_missing = true;
    const primary: StudioHudFields = .{ .dataset_label = "a", .vertex_count = 1, .cell_count = 1, .step_time = 0.0 };
    try std.testing.expect(activeLayerHudFields(&rows, rows.len, primary).step_time_missing);
    rows[0].active = false;
    rows[1].active = true;
    try std.testing.expect(!activeLayerHudFields(&rows, rows.len, primary).step_time_missing);
}

/// Opens `paths` as layers (the first as the data, the rest added) and runs
/// one worker pass, with no ［時間の候補を探す］; the caller frees the result.
fn test034Open(env: *Test012Env, paths: []const []const u8) !StudioCtrl.RenderedResult {
    try env.loader.loadDatasetPaths(&.{paths[0]}, &env.ctrl, env.ctrl.debugState().latest_req.slice);
    for (paths[1..]) |p| _ = try env.loader.addLayerFromPaths(&.{p}, &env.ctrl);
    _ = env.ctrl.userUpdateViewportParams(env.ctrl.latestParams());
    return test012WorkerPass(&env.ctrl, &env.loader) orelse error.TestNothingCommitted;
}

test "013 T055: opening data finds TimeValue in the heads and times every layer by it, without ［時間の候補を探す］; a layer whose time is not in the head shows 「t=—」 (FR-034)" {
    const gpa = std.testing.allocator;
    var env: Test012Env = undefined;
    try env.init();
    defer env.deinit();
    const dir_a = try test013WriteFieldFolder(&env, "a", "TimeValue", .{ 1.5, 2.5 });
    defer gpa.free(dir_a);
    const dir_b = try test013WriteFieldFolder(&env, "b", "TimeValue", .{ 5.0, 6.0 });
    defer gpa.free(dir_b);
    const dir_late = try test034WriteFieldFolder(&env, "late", "TimeValue", .{ 7.0, 8.0 }, true);
    defer gpa.free(dir_late);
    var res = try test034Open(&env, &.{ dir_a, dir_b, dir_late });
    defer res.payload.deinit();
    try std.testing.expect(!env.loader.time_scanned);
    const want = [_]struct { t: f64, missing: bool }{
        .{ .t = 1.5, .missing = false },
        .{ .t = 5.0, .missing = false },
        // Not in the head: not read (「不明」), the step order.
        .{ .t = 0.0, .missing = true },
    };
    for (want, res.payload.entries, 0..) |w, e, i| {
        errdefer std.debug.print("  ^ T055 layer {d}\n", .{i});
        try std.testing.expectEqual(w.t, e.stats.step_time);
        try std.testing.expectEqual(w.missing, e.stats.step_time_missing);
    }
    var catalog: StudioCatalog = .{};
    {
        env.loader.mutex.lockUncancelable(env.loader.io);
        defer env.loader.mutex.unlock(env.loader.io);
        catalog.refreshLocked(&env.loader, false);
    }
    _ = try test013TimeChoice(&catalog, "TimeValue");
}

test "013 T055: data whose heads have no time and nothing chosen shows the step order as it is, not 「t=—」 (FR-034)" {
    const gpa = std.testing.allocator;
    var env: Test012Env = undefined;
    try env.init();
    defer env.deinit();
    const dir_late = try test034WriteFieldFolder(&env, "late", "TimeValue", .{ 7.0, 8.0 }, true);
    defer gpa.free(dir_late);
    const dir_none = try test013WriteFieldFolder(&env, "none", "Other", .{ 1.0, 2.0 });
    defer gpa.free(dir_none);
    var res = try test034Open(&env, &.{ dir_late, dir_none });
    defer res.payload.deinit();
    for (res.payload.entries) |e| {
        try std.testing.expectEqual(@as(f64, 0.0), e.stats.step_time);
        try std.testing.expect(!e.stats.step_time_missing);
    }
    try std.testing.expectEqual(dataset_sequence.TimeVariableKind.sequence_index, env.loader.layers.layers.items[0].seq.timeAxis().kind);
}

test "013 T055: a layer added or reloaded later is read by its head too; an axis the user chose stays (FR-034)" {
    const gpa = std.testing.allocator;
    var env: Test012Env = undefined;
    try env.init();
    defer env.deinit();
    const dir_a = try test013WriteFieldFolder(&env, "a", "TimeValue", .{ 1.5, 2.5 });
    defer gpa.free(dir_a);
    const dir_b = try test013WriteFieldFolder(&env, "b", "TimeValue", .{ 5.0, 6.0 });
    defer gpa.free(dir_b);
    var first = try test034Open(&env, &.{dir_a});
    first.payload.deinit();

    // Added after the first pass.
    _ = try env.loader.addLayerFromPaths(&.{dir_b}, &env.ctrl);
    _ = env.ctrl.userUpdateViewportParams(env.ctrl.latestParams());
    var added = test012WorkerPass(&env.ctrl, &env.loader) orelse return error.TestNothingCommitted;
    defer added.payload.deinit();
    try std.testing.expectEqual(@as(f64, 5.0), added.payload.entries[1].stats.step_time);

    // Reloaded: the new sequence is read by its head as well.
    _ = try env.reload();
    _ = env.ctrl.userUpdateViewportParams(env.ctrl.latestParams());
    var reloaded = test012WorkerPass(&env.ctrl, &env.loader) orelse return error.TestNothingCommitted;
    defer reloaded.payload.deinit();
    try std.testing.expectEqual(@as(f64, 1.5), reloaded.payload.entries[0].stats.step_time);
    try std.testing.expectEqual(@as(f64, 5.0), reloaded.payload.entries[1].stats.step_time);

    // The user chooses the step order; a layer added later keeps it.
    var catalog: StudioCatalog = .{};
    {
        env.loader.mutex.lockUncancelable(env.loader.io);
        defer env.loader.mutex.unlock(env.loader.io);
        catalog.refreshLocked(&env.loader, false);
        env.loader.chooseTimeAxisLocked(try test013TimeChoice(&catalog, dataset_sequence.sequence_index_name));
    }
    const dir_c = try test013WriteFieldFolder(&env, "c", "TimeValue", .{ 7.0, 8.0 });
    defer gpa.free(dir_c);
    _ = try env.loader.addLayerFromPaths(&.{dir_c}, &env.ctrl);
    _ = env.ctrl.userUpdateViewportParams(env.ctrl.latestParams());
    var chosen = test012WorkerPass(&env.ctrl, &env.loader) orelse return error.TestNothingCommitted;
    defer chosen.payload.deinit();
    for (chosen.payload.entries) |e| {
        try std.testing.expectEqual(@as(f64, 0.0), e.stats.step_time);
        try std.testing.expect(!e.stats.step_time_missing);
    }
}

/// What `test013TimeValueView` returns: layer 0's stats from the worker,
/// the card the loop builds from them, and the snapshot.
const Test013TimeView = struct {
    stats: layer_manager.LayerStats,
    primary: StudioHudFields,
    st: studio_overlay.UiSnapshotState,
};

/// Opens a folder of two VTU steps with `type_name` times `times`, adds it again
/// as a second layer, picks TimeValue after 「時間変数を検出」 and runs one worker
/// pass, as the Studio loop does (013 FR-025). Fills `rows`; the snapshot
/// points into it.
fn test013TimeValueView(env: *Test012Env, type_name: []const u8, times: [2]f64, rows: *StudioLayerRows) !Test013TimeView {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    try env.tmp.dir.createDirPath(io, type_name);
    for (times, 0..) |t, k| {
        const xml = try dataset_sequence.test013TimeVtuAlloc(gpa, type_name, t);
        defer gpa.free(xml);
        var name_buf: [32]u8 = undefined;
        try env.tmp.dir.writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&name_buf, "{s}/s_{d}.vtu", .{ type_name, k + 1 }), .data = xml });
    }
    const p = try env.path(type_name);
    defer gpa.free(p);
    try env.loader.loadDatasetPaths(&.{p}, &env.ctrl, env.ctrl.debugState().latest_req.slice);
    _ = try env.loader.addLayerFromPaths(&.{p}, &env.ctrl);

    env.loader.scan_requested = true;
    try test012Show(&env.ctrl, &env.loader);
    const seq0 = env.loader.primarySeq().?;
    const tv = seq0.findTimeAxis("TimeValue") orelse return error.TestNoTimeValue;
    env.loader.shape_time_count = seq0.timeAxisCount();
    _ = env.ctrl.resetDatasetShape(.{ .total_steps = 2, .time_axis_count = env.loader.shape_time_count }, env.ctrl.latestParams());
    _ = env.ctrl.setTimeAxis(tv);
    var res = test012WorkerPass(&env.ctrl, &env.loader) orelse return error.TestNothingCommitted;
    defer res.payload.deinit();

    // The worker's stats of layer 0 (the loop's `active_step_time`).
    const stats = res.payload.entries[0].stats;
    rows.refresh(&env.loader.layers);
    const primary: StudioHudFields = .{
        .dataset_label = "s_1.vtu",
        .vertex_count = stats.vertex_count,
        .cell_count = stats.cell_count,
        .step_time = stats.step_time,
        .step_time_float32 = stats.step_time_float32,
    };
    const hud = activeLayerHudFields(rows.view(), rows.count, primary);
    var st = testUiState(1280, 720, .{}, 1.0);
    st.total_steps = 2;
    st.layers = rows.view();
    st.layer_count = rows.count;
    st.step_time = hud.step_time;
    st.step_time_float32 = hud.step_time_float32;
    return .{ .stats = stats, .primary = primary, .st = st };
}

test "013 FR-025: a Float32 VTU time shows as 0.1 in the playback bar and the step line once TimeValue is the axis; the worker's stats carry step_time_float32" {
    const ui_state = @import("ui").ui_state;
    var env: Test012Env = undefined;
    try env.init();
    defer env.deinit();
    var rows: StudioLayerRows = .{};
    const v = try test013TimeValueView(&env, "Float32", .{ 0.1, 0.2 }, &rows);
    try std.testing.expect(v.stats.step_time_float32);
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("0.1", ui_state.stepTimeText(&buf, v.st.step_time, v.st.step_time_float32));
    try std.testing.expectEqualStrings("ステップ: 1 / 2  t=0.1", studio_overlay.activeLayerStepLine(&buf, v.st).?);
    // With one layer the loop passes `primary` itself.
    try std.testing.expect(activeLayerHudFields(rows.view(), 1, v.primary).step_time_float32);
}

test "013 FR-025: a NaN VTU time reaches the playback bar, the step line and the comparison summary as 「nan」, not 0" {
    const ui_state = @import("ui").ui_state;
    var env: Test012Env = undefined;
    try env.init();
    defer env.deinit();
    var rows: StudioLayerRows = .{};
    const v = try test013TimeValueView(&env, "Float64", .{ std.math.nan(f64), 0.2 }, &rows);
    try std.testing.expect(std.math.isNan(v.stats.step_time));
    try std.testing.expectEqual(@as(usize, 2), rows.count);
    var buf: [64]u8 = undefined;
    // The playback bar (「=nan」).
    try std.testing.expectEqualStrings("nan", ui_state.stepTimeText(&buf, v.st.step_time, v.st.step_time_float32));
    try std.testing.expectEqualStrings("ステップ: 1 / 2  t=nan", studio_overlay.activeLayerStepLine(&buf, v.st).?);
    // The comparison summary writes 「t=」 from each row's stats. Both layers
    // are on TimeValue (013 FR-032: the axis goes to every layer by name).
    for (rows.view()) |row| {
        try std.testing.expectEqualStrings("nan", ui_state.stepTimeText(&buf, row.stats.step_time, row.stats.step_time_float32));
    }
}

test "012 T031 reload of a scanned folder scans its time candidates again and keeps the time axis by name (research.md 3.3)" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var env: Test012Env = undefined;
    try env.init();
    defer env.deinit();
    var run = try env.makeFolder("run", &.{ 1, 2, 3 }, true);
    defer run.close(io);
    const p = try env.path("run");
    defer gpa.free(p);
    try env.loader.loadDatasetPaths(&.{p}, &env.ctrl, env.ctrl.debugState().latest_req.slice);

    // 「時間変数を検出」, then choose TimeValue as the Studio loop does.
    env.loader.scan_requested = true;
    try test012Show(&env.ctrl, &env.loader);
    try std.testing.expect(env.loader.time_scanned);
    const seq0 = env.loader.primarySeq().?;
    const tv = seq0.findTimeAxis("TimeValue") orelse return error.TestNoTimeValue;
    try std.testing.expect(tv != 0);
    env.loader.shape_time_count = seq0.timeAxisCount();
    _ = env.ctrl.resetDatasetShape(.{ .total_steps = 3, .time_axis_count = env.loader.shape_time_count }, env.ctrl.latestParams());
    _ = env.ctrl.setTimeAxis(tv);
    try test012Show(&env.ctrl, &env.loader);
    try std.testing.expectEqualStrings("TimeValue", env.loader.primarySeq().?.timeAxis().name);

    try test012WriteStep(io, run, 4, 0.0, true);
    _ = try env.reload();
    try std.testing.expect(env.loader.scan_requested);
    try std.testing.expect(env.loader.scan_quiet);
    try std.testing.expectEqualStrings("TimeValue", env.loader.pending_time_var.?);

    // The worker scans the new list; the Studio loop then picks the axis by name.
    try test012Show(&env.ctrl, &env.loader);
    const seq1 = env.loader.primarySeq().?;
    try std.testing.expect(env.loader.time_scanned);
    const tv1 = seq1.findTimeAxis(env.loader.pending_time_var.?) orelse return error.TestNoTimeValue;
    try std.testing.expectEqual(@as(usize, 4), seq1.timeAxis().available_sources[tv1].values.len);
    _ = env.ctrl.setTimeAxis(tv1);
    try test012Show(&env.ctrl, &env.loader);
    try std.testing.expectEqualStrings("TimeValue", env.loader.primarySeq().?.timeAxis().name);
    try std.testing.expectEqual(@as(f64, 0.4), env.loader.primarySeq().?.entries[3].time_value);
}

test "012 T031 runFolderReload: the toast, slot 0 and the scalar list start over; one toast for a folder that is gone among others (contracts/gui-behavior.md 5, FR-025)" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var env: Test012Env = undefined;
    try env.init();
    defer env.deinit();
    var run_a = try env.makeFolder("run_a", &.{ 1, 2 }, false);
    defer run_a.close(io);
    var run_b = try env.makeFolder("run_b", &.{1}, false);
    run_b.close(io);
    const a = try env.path("run_a");
    defer gpa.free(a);
    const b = try env.path("run_b");
    defer gpa.free(b);
    try env.loader.loadDatasetPaths(&.{a}, &env.ctrl, env.ctrl.debugState().latest_req.slice);
    _ = try env.loader.addLayerFromPaths(&.{b}, &env.ctrl);
    try test012Show(&env.ctrl, &env.loader);

    var host: StudioHost = .{};
    defer host.dropUndo(gpa);
    host.slot0_key = .{ .local_step = 0, .slice = .{}, .scalar_idx = null };
    var label_buf: [256]u8 = undefined;
    var label_len: usize = 0;
    var toast_buf: [160]u8 = undefined;
    var toast_len: usize = 0;
    var toast_ns: i96 = 0;
    const text = StudioText{ .label_buf = &label_buf, .label_len = &label_len, .toast_buf = &toast_buf, .toast_len = &toast_len, .toast_remaining_ns = &toast_ns };

    // During an export: no reload and no toast.
    try test012WriteStep(io, run_a, 3, 0.0, false);
    text.toast("before", .{});
    for ([_]studio_overlay.ExportModalPhase{ .exporting_progress, .confirm_fallback }) |phase| {
        runFolderReload(phase, &env.ctrl, &env.loader, &host, text);
        try std.testing.expectEqualStrings("before", text.shown());
        try std.testing.expect(host.slot0_key != null);
        try std.testing.expect(!host.catalog_dirty);
    }

    // One folder read again, the other gone: one sentence each.
    try env.tmp.dir.deleteTree(io, "run_b");
    runFolderReload(.closed, &env.ctrl, &env.loader, &host, text);
    try std.testing.expectEqualStrings("run_a: 再読み込みしました（3 ステップ）、1 個のファイルが増えました / フォルダを開けません: run_b", text.shown());
    try std.testing.expectEqual(@as(i96, 3 * std.time.ns_per_s), toast_ns);
    try std.testing.expect(host.slot0_key == null);
    try std.testing.expect(host.catalog_dirty);
    try std.testing.expectEqual(@as(u32, 3), env.ctrl.debugState().total_steps);
    try std.testing.expectEqual(@as(u32, 1), env.loader.layers.layers.items[1].seq.stepCount());
}

test "012 T031 reload of two folder layers whose shown files move apart: the active layer, else the first, that was not clamped decides the global step (FR-021)" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var env: Test012Env = undefined;
    try env.init();
    defer env.deinit();
    var run_a = try env.makeFolder("run_a", &.{ 1, 2, 3 }, false);
    defer run_a.close(io);
    var run_b = try env.makeFolder("run_b", &.{ 1, 2, 3 }, false);
    defer run_b.close(io);
    const a = try env.path("run_a");
    defer gpa.free(a);
    const b = try env.path("run_b");
    defer gpa.free(b);
    try env.loader.loadDatasetPaths(&.{a}, &env.ctrl, env.ctrl.debugState().latest_req.slice);
    _ = try env.loader.addLayerFromPaths(&.{b}, &env.ctrl);
    _ = env.ctrl.setStep(1);

    // Both show step_2.vtk; after the reload run_a has it at 2, run_b at 1.
    // The active layer (run_b) decides.
    try env.loader.layers.setActive(1);
    try test012WriteStep(io, run_a, 0, 0.0, false);
    _ = try env.reload();
    try std.testing.expectEqual(@as(u32, 1), env.ctrl.debugState().latest_req.step);
    try std.testing.expectEqualStrings("step_2.vtk", test012ShownLabel(&env.ctrl, &env.loader, 1));
    try std.testing.expectEqualStrings("step_1.vtk", test012ShownLabel(&env.ctrl, &env.loader, 0));

    // The active layer (run_b, one file left) shows its clamped last file at
    // step 3: the first layer that was not clamped (run_a, step_3.vtk) decides.
    _ = env.ctrl.setStep(3);
    try test012DeleteStep(io, run_b, 2);
    try test012DeleteStep(io, run_b, 3);
    _ = try env.reload();
    try std.testing.expectEqualStrings("step_3.vtk", test012ShownLabel(&env.ctrl, &env.loader, 0));
    try test012WriteStep(io, run_a, 5, 0.0, false);
    try test012WriteStep(io, run_b, 4, 0.0, false);
    _ = try env.reload();
    try std.testing.expectEqual(@as(u32, 3), env.ctrl.debugState().latest_req.step);
    try std.testing.expectEqualStrings("step_3.vtk", test012ShownLabel(&env.ctrl, &env.loader, 0));
    try std.testing.expectEqualStrings("step_4.vtk", test012ShownLabel(&env.ctrl, &env.loader, 1));
    try env.ctrl.checkInvariants();
}

test "012 T031 reload of a folder layer clamped at its last file keeps the global step of a longer file-list layer (FR-021)" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var env: Test012Env = undefined;
    try env.init();
    defer env.deinit();
    var files = try env.makeFolder("files", &.{ 1, 2, 3, 4, 5 }, false);
    defer files.close(io);
    var run = try env.makeFolder("run", &.{ 1, 2 }, false);
    defer run.close(io);
    var paths: [5][]u8 = undefined;
    for (&paths, 1..) |*pth, k| {
        var name_buf: [32]u8 = undefined;
        pth.* = try std.fs.path.join(gpa, &.{ env.root, "files", try std.fmt.bufPrint(&name_buf, "step_{d}.vtk", .{k}) });
    }
    defer for (paths) |pth| gpa.free(pth);
    const r = try env.path("run");
    defer gpa.free(r);
    // Layer 0 is several chosen files (not a folder), so only `run` is read again.
    try env.loader.loadDatasetPaths(&paths, &env.ctrl, env.ctrl.debugState().latest_req.slice);
    _ = try env.loader.addLayerFromPaths(&.{r}, &env.ctrl);
    try env.loader.layers.setActive(1);
    _ = env.ctrl.setStep(4);

    try test012WriteStep(io, run, 3, 0.0, false);
    const res = try env.reload();
    try std.testing.expect(!res.primary_replaced);
    try std.testing.expectEqual(@as(usize, 1), res.replaced);
    try std.testing.expectEqual(@as(u32, 4), env.ctrl.debugState().latest_req.step);
    try std.testing.expectEqualStrings("step_5.vtk", test012ShownLabel(&env.ctrl, &env.loader, 0));
    try std.testing.expectEqualStrings("step_3.vtk", test012ShownLabel(&env.ctrl, &env.loader, 1));
}

/// Writes `step_<k>.vtk` with `fields` point scalars named f0, f1, ... (one
/// triangle at x = 10 k).
fn test012WriteFieldsStep(io: std.Io, dir: std.Io.Dir, k: u32, fields: u32) !void {
    var name_buf: [32]u8 = undefined;
    const name = try std.fmt.bufPrint(&name_buf, "step_{d}.vtk", .{k});
    const x0 = @as(f32, @floatFromInt(k)) * 10.0;
    var buf: [1024]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try w.print("# vtk DataFile Version 3.0\ntri\nASCII\nDATASET POLYDATA\nPOINTS 3 float\n{d} 0 0\n{d} 0 0\n{d} 1 0\nPOLYGONS 1 4\n3 0 1 2\nPOINT_DATA 3\n", .{ x0, x0 + 1.0, x0 + 0.5 });
    for (0..fields) |f| try w.print("SCALARS f{d} float 1\nLOOKUP_TABLE default\n0 1 2\n", .{f});
    try dir.writeFile(io, .{ .sub_path = name, .data = w.buffered() });
}

/// The Studio loop's part after a result: the scalar list and the shape check.
fn test012LoopShape(ctrl: *StudioCtrl, loader: *StudioLoader, catalog: *StudioCatalog) StudioShapeSync {
    const sync = blk: {
        loader.mutex.lockUncancelable(loader.io);
        defer loader.mutex.unlock(loader.io);
        catalog.refreshLocked(loader, true);
        break :blk studioShapeSyncLocked(loader, catalog);
    };
    applyStudioShapeSync(ctrl, sync);
    return sync;
}

test "012 T048 a reload whose new files change the scalar count keeps playing at the shown file; other shape changes still stop playback" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var env: Test012Env = undefined;
    try env.init();
    defer env.deinit();
    var run = try env.makeFolder("run", &.{}, false);
    defer run.close(io);
    for ([_]u32{ 1, 2, 3 }) |k| try test012WriteFieldsStep(io, run, k, 1);
    const p = try env.path("run");
    defer gpa.free(p);
    try env.loader.loadDatasetPaths(&.{p}, &env.ctrl, env.ctrl.debugState().latest_req.slice);
    var catalog: StudioCatalog = .{};
    try test012Show(&env.ctrl, &env.loader);
    try std.testing.expect(test012LoopShape(&env.ctrl, &env.loader, &catalog).shape != null);
    try std.testing.expectEqual(@as(usize, 1), env.loader.shape_scalar_count);

    // Playing at step_2.vtk; new files with two scalars, one before it.
    _ = env.ctrl.setStep(1);
    env.ctrl.setPlaying(true);
    try test012WriteFieldsStep(io, run, 0, 2);
    for ([_]u32{ 1, 2, 3 }) |k| try test012WriteFieldsStep(io, run, k, 2);
    _ = try env.reload();
    try std.testing.expect(env.ctrl.debugState().is_playing);
    try test012Show(&env.ctrl, &env.loader);
    const sync = test012LoopShape(&env.ctrl, &env.loader, &catalog);
    try std.testing.expect(sync.shape != null);
    try std.testing.expectEqual(@as(usize, 2), env.loader.shape_scalar_count);
    const st = env.ctrl.debugState();
    try std.testing.expect(st.is_playing);
    try std.testing.expectEqual(@as(u32, 2), st.latest_req.step);
    try std.testing.expectEqualStrings("step_2.vtk", test012ShownLabel(&env.ctrl, &env.loader, 0));
    try std.testing.expectEqual(@as(usize, 2), st.scalar_field_count);

    // Not after a reload: a shape change stops playback as before.
    env.loader.shape_scalar_count = 5;
    try std.testing.expect(env.ctrl.debugState().is_playing);
    const other = test012LoopShape(&env.ctrl, &env.loader, &catalog);
    try std.testing.expect(other.shape != null);
    try std.testing.expect(!other.keep_playing);
    try std.testing.expect(!env.ctrl.debugState().is_playing);
}

test "012 T048 a reload whose rescan changes the time candidate count keeps playing at the shown file" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var env: Test012Env = undefined;
    try env.init();
    defer env.deinit();
    var run = try env.makeFolder("run", &.{ 1, 2, 3 }, false);
    defer run.close(io);
    const p = try env.path("run");
    defer gpa.free(p);
    try env.loader.loadDatasetPaths(&.{p}, &env.ctrl, env.ctrl.debugState().latest_req.slice);
    var catalog: StudioCatalog = .{};

    // 「時間変数を検出」 on files without TimeValue, and the shape settles.
    env.loader.scan_requested = true;
    try test012Show(&env.ctrl, &env.loader);
    _ = test012LoopShape(&env.ctrl, &env.loader, &catalog);
    try std.testing.expect(env.loader.time_scanned);
    const before = env.loader.shape_time_count;

    // Playing at step_2.vtk; the files get a TimeValue, one more before it.
    _ = env.ctrl.setStep(1);
    env.ctrl.setPlaying(true);
    try test012WriteStep(io, run, 0, 0.0, true);
    for ([_]u32{ 1, 2, 3 }) |k| try test012WriteStep(io, run, k, 0.0, true);
    _ = try env.reload();
    try std.testing.expect(env.loader.scan_requested);
    try test012Show(&env.ctrl, &env.loader);
    const sync = test012LoopShape(&env.ctrl, &env.loader, &catalog);
    try std.testing.expect(sync.shape != null);
    try std.testing.expect(sync.keep_playing);
    try std.testing.expect(env.loader.shape_time_count > before);
    const st = env.ctrl.debugState();
    try std.testing.expect(st.is_playing);
    try std.testing.expectEqual(env.loader.shape_time_count, st.time_axis_count);
    try std.testing.expectEqual(@as(u32, 2), st.latest_req.step);
    try std.testing.expectEqualStrings("step_2.vtk", test012ShownLabel(&env.ctrl, &env.loader, 0));
}

test "decodeFileUriAlloc parses XDnD file:// URIs and percent encoding" {
    const gpa = std.testing.allocator;

    const p1 = (try decodeFileUriAlloc(gpa, "file:///tmp/my%20data/step%231.vtk\r\nfile:///other.vtk\r\n")).?;
    defer gpa.free(p1);
    try std.testing.expectEqualStrings("/tmp/my data/step#1.vtk", p1);

    const p2 = (try decodeFileUriAlloc(gpa, "file://localhost/home/user/test.vtu\n")).?;
    defer gpa.free(p2);
    try std.testing.expectEqualStrings("/home/user/test.vtu", p2);

    try std.testing.expectEqual(@as(?[]u8, null), try decodeFileUriAlloc(gpa, "# comment\r\n  \r\n"));
}

test "video_exporter headless snapshot and animation export on llvmpipe with validation" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    try std.testing.expectError(error.InvalidExportConfig, video_exporter.validateConfig(.{ .width = 32 }, "out.png", 1));
    try std.testing.expectError(error.EmptyDataset, video_exporter.validateConfig(.{}, "out.png", 0));

    const seq_dir = try video_exporter.resolveSequenceDirAlloc(gpa, "/tmp/demo/video.mp4");
    defer gpa.free(seq_dir);
    try std.testing.expectEqualStrings("/tmp/demo/video_frames", seq_dir);

    const tmp_dir = "/tmp/zvr-vk-video-exporter-test";
    std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};
    try std.Io.Dir.cwd().createDirPath(io, tmp_dir);

    const vtk_path = tmp_dir ++ "/cube.vtk";
    const vtk_content =
        \\# vtk DataFile Version 3.0
        \\Test cube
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
        \\0 1 2 3 4 5 6 7
        \\
    ;
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = vtk_path, .data = vtk_content });

    var seq = try dataset_sequence.DatasetSequence.open(io, gpa, vtk_path);
    defer seq.deinit();

    var ctx = try VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = true,
        .prefer_software = true,
        .width = 128,
        .height = 96,
    });
    defer ctx.deinit();

    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, default_font_bytes, 512);
    defer overlay.deinit();

    // 1. PNG snapshot without HUD
    const png_out = tmp_dir ++ "/snap.png";
    var res_png = try video_exporter.exportMedia(io, gpa, &seq, &ctx, &overlay, png_out, .{
        .width = 96,
        .height = 72,
        .mode = .snapshot,
        .show_hud = false,
    }, null);
    defer res_png.deinit(gpa);
    try std.testing.expectEqual(video_exporter.ActualFormat.png, res_png.actual_format);
    try std.testing.expectEqual(@as(u32, 1), res_png.frames_written);

    const png_bytes = try std.Io.Dir.cwd().readFileAlloc(io, png_out, gpa, .limited(1024 * 1024));
    defer gpa.free(png_bytes);
    try std.testing.expect(png_bytes.len > 16);
    try std.testing.expectEqualSlices(u8, &.{ 0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n' }, png_bytes[0..8]);

    // 2. PPM snapshot with HUD
    const ppm_out = tmp_dir ++ "/snap.ppm";
    var res_ppm = try video_exporter.exportMedia(io, gpa, &seq, &ctx, &overlay, ppm_out, .{
        .width = 96,
        .height = 72,
        .mode = .snapshot,
        .show_hud = true,
    }, null);
    defer res_ppm.deinit(gpa);
    try std.testing.expectEqual(video_exporter.ActualFormat.ppm, res_ppm.actual_format);

    // 3. Slice sweep PNG sequence
    const seq_out = tmp_dir ++ "/sweep_out";
    var res_seq = try video_exporter.exportMedia(io, gpa, &seq, &ctx, &overlay, seq_out, .{
        .width = 96,
        .height = 72,
        .fps = 10,
        .frame_count = 3,
        .mode = .slice_sweep,
        .format = .png_sequence,
        .show_hud = true,
    }, null);
    defer res_seq.deinit(gpa);
    try std.testing.expectEqual(video_exporter.ActualFormat.png_sequence, res_seq.actual_format);
    try std.testing.expectEqual(@as(u32, 3), res_seq.frames_written);

    const f0 = try std.Io.Dir.cwd().readFileAlloc(io, tmp_dir ++ "/sweep_out_frames/frame_0000.png", gpa, .limited(1024 * 1024));
    defer gpa.free(f0);
    try std.testing.expectEqualSlices(u8, &.{ 0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n' }, f0[0..8]);

    // 4. Turntable to .mp4 (either mp4 via ffmpeg or automatic png_sequence fallback)
    const mp4_out = tmp_dir ++ "/turn.mp4";
    var res_mp4 = try video_exporter.exportMedia(io, gpa, &seq, &ctx, &overlay, mp4_out, .{
        .width = 96,
        .height = 72,
        .fps = 15,
        .frame_count = 3,
        .mode = .turntable,
        .show_hud = true,
    }, null);
    defer res_mp4.deinit(gpa);
    try std.testing.expect(res_mp4.actual_format == .mp4 or res_mp4.actual_format == .png_sequence);
    try std.testing.expectEqual(@as(u32, 3), res_mp4.frames_written);

    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

const StudioPointerRouter = struct {
    const DragMode = enum { none, orbit, pan, ui };
    const StepResult = struct {
        ui_act: studio_overlay.UiAction = .none,
        needs_redraw: bool = false,
    };

    drag_mode: DragMode = .none,
    last_mx: f32 = 0.0,
    last_my: f32 = 0.0,

    fn handleMove(
        self: *StudioPointerRouter,
        overlay: *studio_overlay.StudioOverlay,
        cam: *camera.OrbitCamera,
        ui_state: studio_overlay.UiSnapshotState,
        x: f32,
        y: f32,
    ) StepResult {
        var out: StepResult = .{};
        // Forwarded even without a drag so hover state stays current (FR-004).
        const res = overlay.handlePointerMove(x, y, ui_state);
        if (res.visual_changed) out.needs_redraw = true;
        out.ui_act = res.action;
        switch (self.drag_mode) {
            .orbit => {
                cam.orbitDrag(x - self.last_mx, y - self.last_my);
                self.last_mx = x;
                self.last_my = y;
                out.needs_redraw = true;
            },
            .pan => {
                cam.panDrag(x - self.last_mx, y - self.last_my, studioPanViewportH(ui_state.height, studioSceneRect(overlay, ui_state)));
                self.last_mx = x;
                self.last_my = y;
                out.needs_redraw = true;
            },
            .ui, .none => {},
        }
        return out;
    }

    fn handleDownLeft(
        self: *StudioPointerRouter,
        overlay: *studio_overlay.StudioOverlay,
        ui_state: studio_overlay.UiSnapshotState,
        x: f32,
        y: f32,
        shift_down: bool,
    ) StepResult {
        var out: StepResult = .{};
        const res = overlay.handlePointerDown(x, y, ui_state);
        if (res.visual_changed) out.needs_redraw = true;
        if (res.consumed or res.action != .none) {
            self.drag_mode = .ui;
            out.ui_act = res.action;
            out.needs_redraw = true;
        } else {
            self.drag_mode = if (shift_down) .pan else .orbit;
            self.last_mx = x;
            self.last_my = y;
        }
        return out;
    }

    fn handleDownPan(
        self: *StudioPointerRouter,
        overlay: *studio_overlay.StudioOverlay,
        ui_state: studio_overlay.UiSnapshotState,
        x: f32,
        y: f32,
    ) void {
        if (!overlay.isPointerOverUi(x, y, ui_state)) {
            self.drag_mode = .pan;
            self.last_mx = x;
            self.last_my = y;
        }
    }

    fn handleUpLeft(
        self: *StudioPointerRouter,
        overlay: *studio_overlay.StudioOverlay,
        ui_state: studio_overlay.UiSnapshotState,
        x: f32,
        y: f32,
    ) StepResult {
        var out: StepResult = .{};
        const res = overlay.handlePointerUp(x, y, ui_state);
        if (res.visual_changed) out.needs_redraw = true;
        out.ui_act = res.action;
        self.drag_mode = .none;
        return out;
    }
};

fn testRectDiffCount(a: []const u8, b: []const u8, width: u32, height: u32, rect: studio_overlay.Rect) usize {
    const x0: u32 = @intFromFloat(@max(0.0, @floor(rect.x)));
    const y0: u32 = @intFromFloat(@max(0.0, @floor(rect.y)));
    const x1: u32 = @min(width, @as(u32, @intFromFloat(@ceil(rect.x + rect.w))));
    const y1: u32 = @min(height, @as(u32, @intFromFloat(@ceil(rect.y + rect.h))));
    var diff: usize = 0;
    var y = y0;
    while (y < y1) : (y += 1) {
        var x = x0;
        while (x < x1) : (x += 1) {
            const idx = (@as(usize, y) * @as(usize, width) + @as(usize, x)) * 4;
            if (@abs(@as(i16, a[idx]) - @as(i16, b[idx])) > 2 or
                @abs(@as(i16, a[idx + 1]) - @as(i16, b[idx + 1])) > 2 or
                @abs(@as(i16, a[idx + 2]) - @as(i16, b[idx + 2])) > 2)
            {
                diff += 1;
            }
        }
    }
    return diff;
}

fn testMeanLuma(rgba: []const u8) f64 {
    var sum: f64 = 0.0;
    var i: usize = 0;
    var count: usize = 0;
    while (i + 3 < rgba.len) : (i += 4) {
        const luma = 0.2126 * @as(f64, @floatFromInt(rgba[i])) +
            0.7152 * @as(f64, @floatFromInt(rgba[i + 1])) +
            0.0722 * @as(f64, @floatFromInt(rgba[i + 2]));
        sum += luma;
        count += 1;
    }
    return if (count > 0) sum / @as(f64, @floatFromInt(count)) else 0.0;
}

test "VkContext GUI event-to-redraw pixel-diff integration tests" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const width: u32 = 1280;
    const height: u32 = 720;

    const screenshot_dir: ?[]const u8 = if (builtin.link_libc) blk: {
        const raw = std.c.getenv("ZVR_UI_SCREENSHOT_DIR");
        break :blk if (raw) |ptr| std.mem.span(ptr) else null;
    } else null;

    var ctx = try VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = true,
        .prefer_software = true,
        .width = width,
        .height = height,
    });
    defer ctx.deinit();

    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, default_font_bytes, 1024);
    defer overlay.deinit();

    // 0. Welcome screen (Dark & Light)
    var cam: camera.OrbitCamera = .{};
    var ui_state = studio_overlay.UiSnapshotState{
        .width = width,
        .height = height,
        .has_dataset = false,
        .dataset_label = "",
        .vertex_count = 0,
        .cell_count = 0,
        .scalar_min = 0.0,
        .scalar_max = 1.0,
        .step_index = 0,
        .total_steps = 1,
        .step_time = 0.0,
        .is_playing = false,
        .loop_enabled = true,
        .fps = 15.0,
        .slice_enabled = false,
        .slice_axis = .z,
        .slice_pos = 0.5,
        .cam_basis = cam.basisVectors(),
        .display = ctx.display,
        .wide_lines_supported = ctx.supportsWideLines(),
    };
    {
        const wverts = try overlay.buildVertices(ui_state);
        try ctx.uploadUiOverlay(overlay.atlasPtr(), wverts);
        const wdark = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam });
        defer gpa.free(wdark);
        try testSaveOptionalScreenshot(io, gpa, screenshot_dir, "01_welcome_dark.png", wdark, width, height);

        ui_state.display.setTheme(.light);
        _ = ctx.setDisplayConfig(ui_state.display);
        const wverts_l = try overlay.buildVertices(ui_state);
        try ctx.uploadUiOverlay(overlay.atlasPtr(), wverts_l);
        const wlight = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam });
        defer gpa.free(wlight);
        try testSaveOptionalScreenshot(io, gpa, screenshot_dir, "02_welcome_light.png", wlight, width, height);
        try std.testing.expect(testMeanLuma(wlight) > testMeanLuma(wdark) + 30.0);

        ui_state.display.setTheme(.dark);
        _ = ctx.setDisplayConfig(ui_state.display);
    }

    // 1. Load a POLY_LINE mesh (hello.vtk pattern) and exercise hover, press, and modal dismissal
    var mesh = soa.SoaMesh.empty;
    defer mesh.deinit(gpa);
    const ring_pts = [_][3]f32{
        .{ -1.0, -0.8, 0.0 },
        .{ -0.4, 0.9, 0.1 },
        .{ 0.3, -0.7, -0.1 },
        .{ 0.9, 0.8, 0.0 },
    };
    for (ring_pts) |p| {
        try mesh.appendVertex(gpa, .{ .x = p[0], .y = p[1], .z = p[2] });
    }
    try mesh.appendCell(gpa, .poly_line, &.{ 0, 1, 2, 3 });
    try ctx.uploadSoaMesh(gpa, &mesh);
    cam.applyPreset(ctx.layer_slots.items[0].mesh_bbox, .isometric);

    ui_state.has_dataset = true;
    ui_state.dataset_label = "hello.vtk";
    ui_state.vertex_count = mesh.vertexCount();
    ui_state.cell_count = mesh.cellCount();
    ui_state.cam_basis = cam.basisVectors();
    ui_state.display = ctx.display;

    const layout = overlay.computeLayout(ui_state);
    const open_btn = overlay.uiControlRect(ui_state, .{ .command = .open_file }).?;
    const open_cx = open_btn.x + open_btn.w * 0.5;
    const open_cy = open_btn.y + open_btn.h * 0.5;

    var router: StudioPointerRouter = .{};

    // The idle pointer: the center of the visible 3D area. (4, 4) was clear of
    // every part before 011; the 011 menu bar covers it, and the gizmo moved
    // under the picker's × (011 T066a).
    const idle_rect = overlay.uiRegionRect(ui_state, .scene_visible).?;
    const idle_x = idle_rect.x + idle_rect.w * 0.5;
    const idle_y = idle_rect.y + idle_rect.h * 0.5;

    // Baseline idle frame (pointer away from all buttons)
    _ = router.handleMove(&overlay, &cam, ui_state, idle_x, idle_y);
    try ctx.uploadUiOverlay(overlay.atlasPtr(), try overlay.buildVertices(ui_state));
    const frame_idle = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam });
    defer gpa.free(frame_idle);
    try std.testing.expect(countNonBackgroundPixels(frame_idle) > 200);

    // 2. Hover highlight without dragging -> needs_redraw == true & button pixels change
    const hover_res = router.handleMove(&overlay, &cam, ui_state, open_cx, open_cy);
    try std.testing.expect(hover_res.needs_redraw);
    try ctx.uploadUiOverlay(overlay.atlasPtr(), try overlay.buildVertices(ui_state));
    const frame_hover = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam });
    defer gpa.free(frame_hover);
    try std.testing.expect(testRectDiffCount(frame_idle, frame_hover, width, height, open_btn) > 20);

    // 3. Pressed State Layer -> needs_redraw == true & button pixels change further
    const down_res = router.handleDownLeft(&overlay, ui_state, open_cx, open_cy, false);
    try std.testing.expect(down_res.needs_redraw);
    try ctx.uploadUiOverlay(overlay.atlasPtr(), try overlay.buildVertices(ui_state));
    const frame_pressed = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam });
    defer gpa.free(frame_pressed);
    try std.testing.expect(testRectDiffCount(frame_hover, frame_pressed, width, height, open_btn) > 20);

    // Release opens file picker modal -> move pointer away back to idle coords
    _ = router.handleUpLeft(&overlay, ui_state, open_cx, open_cy);
    try std.testing.expect(overlay.isFilePickerOpen());
    _ = router.handleMove(&overlay, &cam, ui_state, idle_x, idle_y);
    try ctx.uploadUiOverlay(overlay.atlasPtr(), try overlay.buildVertices(ui_state));
    const frame_modal = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam });
    defer gpa.free(frame_modal);
    try testSaveOptionalScreenshot(io, gpa, screenshot_dir, "04_file_picker_modal.png", frame_modal, width, height);
    try std.testing.expect(testRectDiffCount(frame_idle, frame_modal, width, height, layout.picker_card) > 5000);

    // 4. 1-frame immediate modal close via ×, ［閉じる］, and outside click (zero drag)
    const x_rect = studio_overlay.StudioOverlay.modalCloseXRect(layout.picker_card);
    const close_rect = studio_overlay.StudioOverlay.pickerCloseRect(layout.picker_card);
    const close_points = [_][2]f32{
        .{ x_rect.x + x_rect.w * 0.5, x_rect.y + x_rect.h * 0.5 },
        .{ close_rect.x + close_rect.w * 0.5, close_rect.y + close_rect.h * 0.5 },
        .{ layout.picker_card.x - 80.0, layout.picker_card.y + 80.0 },
    };
    for (close_points) |pt| {
        overlay.openFilePicker();
        try std.testing.expect(overlay.isFilePickerOpen());
        const d = router.handleDownLeft(&overlay, ui_state, pt[0], pt[1], false);
        try std.testing.expect(d.needs_redraw);
        try std.testing.expect(!overlay.isFilePickerOpen());
        _ = router.handleUpLeft(&overlay, ui_state, pt[0], pt[1]);
        // Back to the idle pointer, as for `frame_idle` (011 T066a).
        _ = router.handleMove(&overlay, &cam, ui_state, idle_x, idle_y);

        try ctx.uploadUiOverlay(overlay.atlasPtr(), try overlay.buildVertices(ui_state));
        const after_close = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam });
        defer gpa.free(after_close);
        try std.testing.expect(testRectDiffCount(frame_modal, after_close, width, height, layout.picker_card) > 5000);
        try std.testing.expectEqual(@as(usize, 0), testRectDiffCount(frame_idle, after_close, width, height, layout.picker_card));
    }

    // 4b. ［フォルダを開く］ (004 FR-006): without a native dialog the in-app
    // picker opens in open-file mode, titled for a folder, with ［このフォルダを開く］.
    // Since 011 T068 it is an item of the 「ファイル」 menu, not a toolbar button.
    {
        const file_menu = overlay.uiControlRect(ui_state, .{ .menu = .file }).?;
        const mx = file_menu.x + file_menu.w * 0.5;
        const my = file_menu.y + file_menu.h * 0.5;
        _ = router.handleDownLeft(&overlay, ui_state, mx, my, false);
        _ = router.handleUpLeft(&overlay, ui_state, mx, my);
        const folder_btn = overlay.uiControlRect(ui_state, .{ .command = .open_folder }).?;
        const fx = folder_btn.x + folder_btn.w * 0.5;
        const fy = folder_btn.y + folder_btn.h * 0.5;
        const fd = router.handleDownLeft(&overlay, ui_state, fx, fy, false);
        try std.testing.expect(fd.needs_redraw);
        _ = router.handleUpLeft(&overlay, ui_state, fx, fy);
        try std.testing.expect(overlay.isFilePickerOpen());
        try std.testing.expectEqual(studio_overlay.PickerMode.open_file, overlay.pickerMode());
        try std.testing.expect(overlay.picker_for_open_folder);
        _ = router.handleMove(&overlay, &cam, ui_state, idle_x, idle_y);
        try ctx.uploadUiOverlay(overlay.atlasPtr(), try overlay.buildVertices(ui_state));
        const frame_folder = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam });
        defer gpa.free(frame_folder);
        try testSaveOptionalScreenshot(io, gpa, screenshot_dir, "04b_open_folder_picker.png", frame_folder, width, height);
        // The menu closed with the picker open.
        try std.testing.expect(overlay.uiRegionRect(ui_state, .menu_dropdown) == null);
        // Not the ［開く］ picker: the title differs (「開くフォルダを選択」, not
        // 「ファイルを選択」). The highlighted toolbar button compared before
        // 011 T068 is gone.
        try std.testing.expect(testRectDiffCount(frame_modal, frame_folder, width, height, layout.picker_card) > 20);
        overlay.closeFilePicker();
    }

    // 5. Preferences (全般, `013` FR-014) + hello.vtk screenshot + Dark/Light toggle
    try std.testing.expect(std.meta.eql(studio_overlay.UiAction{ .open_preferences = .general }, overlay.runKeyCommand(.open_settings, ui_state)));
    try ctx.uploadUiOverlay(overlay.atlasPtr(), try overlay.buildVertices(ui_state));
    const frame_display_dark = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam });
    defer gpa.free(frame_display_dark);
    try testSaveOptionalScreenshot(io, gpa, screenshot_dir, "03_hello_lines_display_dark.png", frame_display_dark, width, height);

    const theme_rect = overlay.uiControlRect(ui_state, .{ .prefs = .{ .theme = 1 } }).?; // ライト (`UI-024`)
    const theme_res = router.handleDownLeft(
        &overlay,
        ui_state,
        theme_rect.x + theme_rect.w * 0.5,
        theme_rect.y + theme_rect.h * 0.5,
        false,
    );
    try std.testing.expect(theme_res.needs_redraw);
    try std.testing.expectEqual(studio_overlay.UiAction{ .set_theme = .light }, theme_res.ui_act);
    _ = router.handleUpLeft(&overlay, ui_state, theme_rect.x + theme_rect.w * 0.5, theme_rect.y + theme_rect.h * 0.5);

    ui_state.display.setTheme(.light);
    _ = ctx.setDisplayConfig(ui_state.display);
    try ctx.uploadUiOverlay(overlay.atlasPtr(), try overlay.buildVertices(ui_state));
    const frame_display_light = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam });
    defer gpa.free(frame_display_light);
    try testSaveOptionalScreenshot(io, gpa, screenshot_dir, "03b_hello_lines_display_light.png", frame_display_light, width, height);
    try std.testing.expect(testMeanLuma(frame_display_light) > testMeanLuma(frame_display_dark) + 30.0);

    // 6. Export Modal screenshot (Dark theme, with 3 granular HUD toggles)
    ui_state.display.setTheme(.dark);
    _ = ctx.setDisplayConfig(ui_state.display);
    try std.testing.expect(overlay.handleEscape());
    try std.testing.expect(!overlay.isPreferencesOpen());
    overlay.openExportModal(.video);
    try ctx.uploadUiOverlay(overlay.atlasPtr(), try overlay.buildVertices(ui_state));
    const frame_export = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam });
    defer gpa.free(frame_export);
    try testSaveOptionalScreenshot(io, gpa, screenshot_dir, "05_export_modal.png", frame_export, width, height);

    // 6b. H.264 chosen: the warning under the video settings (`EXP-016`).
    const saved_settings = overlay.export_settings;
    overlay.export_settings.setFormat(.mp4);
    try std.testing.expect(overlay.export_settings.setCodec(.h264));
    try ctx.uploadUiOverlay(overlay.atlasPtr(), try overlay.buildVertices(ui_state));
    const frame_export_h264 = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam });
    defer gpa.free(frame_export_h264);
    try testSaveOptionalScreenshot(io, gpa, screenshot_dir, "05b_export_modal_h264_warning.png", frame_export_h264, width, height);
    overlay.export_settings = saved_settings;

    // 7. Export Progress & Completed Modal screenshots (FR-010)
    overlay.beginExportProgress();
    try ctx.uploadUiOverlay(overlay.atlasPtr(), try overlay.buildVertices(ui_state));
    const frame_export_prog = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam });
    defer gpa.free(frame_export_prog);
    try testSaveOptionalScreenshot(io, gpa, screenshot_dir, "08a_export_progress_modal.png", frame_export_prog, width, height);

    try overlay.finishExportCompleted("C:\\Users\\kitamura\\Downloads\\rbc_overlay.mp4");
    // Which ffmpeg wrote it (`EXP-015`).
    try overlay.setExportResultFfmpeg(.{ .path = "C:\\Program Files\\ZiVRA\\ffmpeg.exe", .source = .bundled });
    try ctx.uploadUiOverlay(overlay.atlasPtr(), try overlay.buildVertices(ui_state));
    const frame_export_done = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam });
    defer gpa.free(frame_export_done);
    try testSaveOptionalScreenshot(io, gpa, screenshot_dir, "08_export_completed_modal.png", frame_export_done, width, height);
    overlay.dismissExportResult();

    // The three export cards each change the picture: modal, 「書き出し中...」, completed.
    try ctx.uploadUiOverlay(null, &.{});
    const frame_no_ui = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam });
    defer gpa.free(frame_no_ui);
    for ([_][]const u8{ frame_export, frame_export_prog, frame_export_done }) |f| {
        try std.testing.expect(!std.mem.eql(u8, f, frame_no_ui));
    }
    try std.testing.expect(!std.mem.eql(u8, frame_export, frame_export_prog));
    try std.testing.expect(!std.mem.eql(u8, frame_export_prog, frame_export_done));

    // 7b. Progress card redrawn during the export (FR-001): no 3D behind it, and
    // the bar and the count follow the frames.
    const card_12 = try overlay.buildExportProgressVertices(ui_state, .{ .frames_done = 12, .frames_total = 60, .stage = .frames, .spinner_tick = 0 });
    try ctx.uploadUiOverlay(overlay.atlasPtr(), card_12);
    const frame_card_12 = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam, .skip_mesh = true });
    defer gpa.free(frame_card_12);
    try testSaveOptionalScreenshot(io, gpa, screenshot_dir, "08b_export_progress_card.png", frame_card_12, width, height);
    const card_48 = try overlay.buildExportProgressVertices(ui_state, .{ .frames_done = 48, .frames_total = 60, .stage = .frames, .spinner_tick = 0 });
    try ctx.uploadUiOverlay(overlay.atlasPtr(), card_48);
    const frame_card_48 = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam, .skip_mesh = true });
    defer gpa.free(frame_card_48);
    const card_fin = try overlay.buildExportProgressVertices(ui_state, .{ .frames_done = 60, .frames_total = 60, .stage = .finishing, .spinner_tick = 3 });
    try ctx.uploadUiOverlay(overlay.atlasPtr(), card_fin);
    const frame_card_fin = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam, .skip_mesh = true });
    defer gpa.free(frame_card_fin);
    try testSaveOptionalScreenshot(io, gpa, screenshot_dir, "08c_export_finishing_card.png", frame_card_fin, width, height);
    try std.testing.expect(!std.mem.eql(u8, frame_card_12, frame_card_48));
    try std.testing.expect(!std.mem.eql(u8, frame_card_48, frame_card_fin));
    try std.testing.expect(!std.mem.eql(u8, frame_card_12, frame_export_prog));
    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());

    // 8. YouTube-style FPS selector popup screenshot (FR-007)
    ui_state.total_steps = 12;
    ui_state.step_index = 4;
    ui_state.fps = 30.0;
    overlay.fps_popup_open = true;
    try ctx.uploadUiOverlay(overlay.atlasPtr(), try overlay.buildVertices(ui_state));
    const frame_fps = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam });
    defer gpa.free(frame_fps);
    try testSaveOptionalScreenshot(io, gpa, screenshot_dir, "06_fps_popup.png", frame_fps, width, height);
    overlay.fps_popup_open = false;

    // 9. Multi-layer VTK overlay + Layer panel screenshot (FR-011)
    var mesh2 = soa.SoaMesh.empty;
    defer mesh2.deinit(gpa);
    const tri_pts = [_][3]f32{
        .{ -0.7, -0.5, 0.35 },
        .{ 0.7, -0.5, 0.35 },
        .{ 0.0, 0.85, 0.35 },
        .{ 0.0, 0.0, -0.65 },
    };
    const tri_scalars = [_]f32{ 0.1, 0.45, 0.95, 0.7 };
    for (tri_pts, tri_scalars) |p, s| {
        try mesh2.appendVertex(gpa, .{ .x = p[0], .y = p[1], .z = p[2], .scalar = s });
    }
    try mesh2.appendCell(gpa, .triangle, &.{ 0, 1, 2 });
    try mesh2.appendCell(gpa, .triangle, &.{ 0, 1, 3 });
    try mesh2.appendCell(gpa, .triangle, &.{ 1, 2, 3 });
    try mesh2.appendCell(gpa, .triangle, &.{ 2, 0, 3 });
    try ctx.ensureSlotCount(2);
    try ctx.uploadSoaMeshToSlot(gpa, 1, &mesh2);
    const layer_rows = [_]studio_overlay.LayerRowView{
        .{ .id = 1, .name = "hello.vtk", .visible = true, .representation = .wireframe, .step_count = 1, .active = false },
        .{ .id = 2, .name = "rbc_0004.vtu", .visible = true, .representation = .surface, .step_count = 12, .active = true },
    };
    ui_state.layers = &layer_rows;
    ui_state.layer_count = layer_rows.len;
    overlay.layer_panel_open = true;
    try ctx.uploadUiOverlay(overlay.atlasPtr(), try overlay.buildVertices(ui_state));
    const frame_layers = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam });
    defer gpa.free(frame_layers);
    try testSaveOptionalScreenshot(io, gpa, screenshot_dir, "07_layers_multilayer.png", frame_layers, width, height);

    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

test "012 T022 the 比較サマリ card open and folded draws with two visible layers and zero validation errors (FR-009..FR-013, SC-003)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const width: u32 = 1280;
    const height: u32 = 720;

    var ctx = try VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = true,
        .prefer_software = true,
        .width = width,
        .height = height,
    });
    defer ctx.deinit();

    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, default_font_bytes, 1024);
    defer overlay.deinit();

    var meshes: [2]soa.SoaMesh = .{ .{ .has_scalar = true }, .{ .has_scalar = true } };
    defer for (&meshes) |*m| m.deinit(gpa);
    for (&meshes, 0..) |*m, k| {
        const z: f32 = @floatFromInt(k);
        for ([_][3]f32{ .{ -0.7, -0.6, z * 0.2 }, .{ 0.7, -0.6, z * 0.2 }, .{ 0.0, 0.8, z * 0.2 } }, [_]f32{ 0.0, 5.0, 10.0 }) |pt, sc| {
            try m.appendVertex(gpa, .{ .x = pt[0], .y = pt[1], .z = pt[2], .scalar = sc + z * 5.0 });
        }
        try m.appendCell(gpa, .triangle, &.{ 0, 1, 2 });
    }
    try ctx.ensureSlotCount(2);
    for (&meshes, 0..) |*m, k| try ctx.uploadSoaMeshToSlot(gpa, k, m);
    var cam: camera.OrbitCamera = .{};
    cam.applyPreset(ctx.unionVisibleBBox().?, .front);

    const st0 = layer_manager.computeMeshStats(&meshes[0], 0, 3, 0.0);
    const st1 = layer_manager.computeMeshStats(&meshes[1], 0, 3, 0.0);
    var rows = [_]studio_overlay.LayerRowView{
        .{ .id = 0, .name = "run_a", .visible = true, .representation = .surface, .step_count = 3, .active = true, .tint_rgb = layer_manager.paletteTint(0), .stats = st0 },
        .{ .id = 1, .name = "run_b", .visible = true, .representation = .surface, .step_count = 3, .active = false, .tint_rgb = layer_manager.paletteTint(1), .stats = st1 },
    };
    var ui_state = testUiState(width, height, ctx.display, 1.0);
    ui_state.has_dataset = true;
    ui_state.dataset_label = "run_a";
    ui_state.total_steps = 3;
    ui_state.cam_basis = cam.basisVectors();
    ui_state.layer_count = 2;
    ui_state.layers = &rows;
    ui_state.comparison = .{ .layout = .overlay, .color_scale = .global_unified, .show_compare_hud = true };

    var frames: [2][]u8 = undefined;
    for ([_]bool{ false, true }, 0..) |collapsed, k| {
        overlay.compare_hud_collapsed = collapsed;
        try ctx.uploadUiOverlay(overlay.atlasPtr(), try overlay.buildVertices(ui_state));
        frames[k] = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam });
    }
    defer for (frames) |f| gpa.free(f);
    // Folding changes the card on screen.
    try std.testing.expect(testRectDiffCount(frames[0], frames[1], width, height, .{ .x = 0, .y = 0, .w = 1280, .h = 720 }) > 0);
    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

test "005 multi-simulation comparison: side-by-side, unified color scale, translucent tint, 3D offset, and compare HUD" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const width: u32 = 1280;
    const height: u32 = 720;

    const screenshot_dir: ?[]const u8 = if (builtin.link_libc) blk: {
        const raw = std.c.getenv("ZVR_UI_SCREENSHOT_DIR");
        break :blk if (raw) |ptr| std.mem.span(ptr) else null;
    } else null;

    var ctx = try VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = true,
        .prefer_software = true,
        .width = width,
        .height = height,
    });
    defer ctx.deinit();

    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, default_font_bytes, 1024);
    defer overlay.deinit();
    overlay.layer_panel_open = true;

    var m0 = soa.SoaMesh{ .has_scalar = true };
    defer m0.deinit(gpa);
    for ([_][3]f32{ .{ -0.75, -0.65, -0.1 }, .{ 0.75, -0.65, -0.1 }, .{ 0.0, 0.85, -0.1 } }, [_]f32{ 0.0, 5.0, 10.0 }) |p, s| {
        try m0.appendVertex(gpa, .{ .x = p[0], .y = p[1], .z = p[2], .scalar = s });
    }
    try m0.appendCell(gpa, .triangle, &.{ 0, 1, 2 });

    var m1 = soa.SoaMesh{ .has_scalar = true };
    defer m1.deinit(gpa);
    for ([_][3]f32{ .{ -0.65, -0.55, 0.15 }, .{ 0.65, -0.55, 0.15 }, .{ 0.0, 0.75, 0.15 } }, [_]f32{ 5.0, 15.0, 25.0 }) |p, s| {
        try m1.appendVertex(gpa, .{ .x = p[0], .y = p[1], .z = p[2], .scalar = s });
    }
    try m1.appendCell(gpa, .triangle, &.{ 0, 1, 2 });

    try ctx.ensureSlotCount(2);
    try ctx.uploadSoaMeshToSlot(gpa, 0, &m0);
    try ctx.uploadSoaMeshToSlot(gpa, 1, &m1);

    var cam: camera.OrbitCamera = .{};
    cam.applyPreset(ctx.unionVisibleBBox().?, .front);

    const st0 = layer_manager.computeMeshStats(&m0, 2, 10, 0.2);
    // Layer 2 has its own step count, so its local step differs from layer 1's
    // (the right HUD step line follows the active layer, FR-008).
    const st1 = layer_manager.computeMeshStats(&m1, 3, 4, 0.75);

    // The layer manager the Studio keeps; the worker copies each layer's
    // `raw_bbox` and `stats` from its step cache (`studioWorkerMain` pass 1).
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [4096]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    var lm: layer_manager.LayerManager = .{};
    defer lm.deinit(gpa);
    for ([_][]const u8{ "case_baseline.vtk", "case_modified.vtk" }) |name| {
        try testWriteTriangleVtk(io, tmp.dir, name, 0.0, "p");
        const path = try std.fs.path.join(gpa, &.{ root, name });
        defer gpa.free(path);
        _ = try lm.addFromPaths(io, gpa, &.{path}, null);
    }
    lm.comparison = .{ .layout = .overlay, .color_scale = .global_unified, .show_compare_hud = true };
    lm.layers.items[0].raw_bbox = m0.computeBoundingBox();
    lm.layers.items[1].raw_bbox = m1.computeBoundingBox();
    lm.layers.items[0].stats = st0;
    lm.layers.items[1].stats = st1;
    var rows = [_]studio_overlay.LayerRowView{
        .{
            .id = 10,
            .name = "case_baseline.vtu",
            .visible = true,
            .representation = .surface,
            .step_count = 10,
            .active = true,
            .tint_rgb = layer_manager.paletteTint(0),
            .stats = st0,
        },
        .{
            .id = 11,
            .name = "case_modified.vtu",
            .visible = true,
            .representation = .surface,
            .step_count = 4,
            .active = false,
            .tint_rgb = layer_manager.paletteTint(1),
            .stats = st1,
        },
    };

    var ui_state = studio_overlay.UiSnapshotState{
        .width = width,
        .height = height,
        .has_dataset = true,
        .dataset_label = "case_baseline.vtu",
        .vertex_count = 3,
        .cell_count = 1,
        .scalar_min = 0.0,
        .scalar_max = 25.0,
        .step_index = 2,
        .total_steps = 10,
        .step_time = 0.2,
        .is_playing = false,
        .loop_enabled = true,
        .fps = 30.0,
        .slice_enabled = false,
        .slice_axis = .x,
        .slice_pos = 0.5,
        .cam_basis = cam.basisVectors(),
        .display = ctx.display,
        .layer_count = 2,
        .layers = &rows,
        .comparison = .{ .layout = .overlay, .color_scale = .global_unified, .show_compare_hud = true },
    };

    // 1. Unified vs Per-Layer scalar range changes rendered mesh colors (C1)
    try ctx.setSlotEffectiveScalarRange(0, .{ .min = 0.0, .max = 25.0 });
    try ctx.setSlotEffectiveScalarRange(1, .{ .min = 0.0, .max = 25.0 });
    try ctx.uploadUiOverlay(null, &.{});
    const frame_unified = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam });
    defer gpa.free(frame_unified);

    try ctx.setSlotEffectiveScalarRange(0, null);
    try ctx.setSlotEffectiveScalarRange(1, null);
    const frame_per_layer = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam });
    defer gpa.free(frame_per_layer);
    try std.testing.expect(testRectDiffCount(frame_unified, frame_per_layer, width, height, .{ .x = 400, .y = 150, .w = 480, .h = 420 }) > 500);

    // 2. Side-by-Side split viewport renders geometry in both left and right panes (C2)
    try ctx.setSlotEffectiveScalarRange(0, .{ .min = 0.0, .max = 25.0 });
    try ctx.setSlotEffectiveScalarRange(1, .{ .min = 0.0, .max = 25.0 });
    ui_state.comparison.layout = .side_by_side;
    try ctx.uploadUiOverlay(overlay.atlasPtr(), try overlay.buildVertices(ui_state));
    const frame_sbs = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam, .layout = .side_by_side });
    defer gpa.free(frame_sbs);
    try testSaveOptionalScreenshot(io, gpa, screenshot_dir, "09_side_by_side_compare.png", frame_sbs, width, height);
    try std.testing.expect(testRectDiffCount(frame_unified, frame_sbs, width, height, .{ .x = 0, .y = 0, .w = 1280, .h = 720 }) > 15_000);

    // 3. (T014 c) Overlay mode with a 50 % translucent solid-tint layer (C3). The
    // appearance is set on the layer manager and pushed to the GPU slots by
    // `syncLiveSlotAppearances`, as the Studio loop does.
    ui_state.comparison.layout = .overlay;
    try std.testing.expectEqual(layer_manager.ComparisonLayoutMode.overlay, lm.comparison.layout);
    lm.layers.items[1].appearance.color_mode = .solid_tint;
    lm.layers.items[1].appearance.tint_rgb = layer_manager.paletteTint(1);
    lm.layers.items[1].appearance.opacity = 1.0;
    syncLiveSlotAppearances(&ctx, &lm);
    try ctx.uploadUiOverlay(null, &.{});
    const frame_opaque_tint = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam });
    defer gpa.free(frame_opaque_tint);

    // 005 US1/AC3: layer 1 at opacity 0.45 with a solid tint.
    lm.layers.items[1].appearance.opacity = 0.45;
    syncLiveSlotAppearances(&ctx, &lm);
    try std.testing.expectEqual(@as(f32, 0.45), ctx.layer_slots.items[1].appearance.opacity);
    for (&rows, lm.layers.items) |*row, *layer| {
        row.opacity = layer.appearance.opacity;
        row.color_mode = layer.appearance.color_mode;
        row.tint_rgb = layer.appearance.tint_rgb;
        row.offset = layer.appearance.offset;
    }
    try ctx.uploadUiOverlay(overlay.atlasPtr(), try overlay.buildVertices(ui_state));
    const frame_translucent = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam });
    defer gpa.free(frame_translucent);
    try testSaveOptionalScreenshot(io, gpa, screenshot_dir, "10_translucent_tint_overlay.png", frame_translucent, width, height);
    try std.testing.expect(testRectDiffCount(frame_opaque_tint, frame_translucent, width, height, .{ .x = 450, .y = 200, .w = 380, .h = 320 }) > 1_000);

    // 4. (T014 d) Auto-Space X: `autoSpaceLayersX` places the layers side by side
    // from their `raw_bbox`; the offsets shift the slots without re-upload (C4).
    lm.layers.items[1].appearance.opacity = 1.0;
    lm.layers.items[1].appearance.color_mode = .scalar_colormap;
    lm.autoSpaceLayersX();
    syncLiveSlotAppearances(&ctx, &lm);
    {
        const off0 = lm.layers.items[0].appearance.offset[0];
        const off1 = lm.layers.items[1].appearance.offset[0];
        try std.testing.expect(off1 > off0);
        try std.testing.expect(lm.layers.items[1].raw_bbox.min[0] + off1 > lm.layers.items[0].raw_bbox.max[0] + off0);
        try std.testing.expectEqual(off1, ctx.layer_slots.items[1].appearance.offset[0]);
    }
    for (&rows, lm.layers.items) |*row, *layer| {
        row.opacity = layer.appearance.opacity;
        row.color_mode = layer.appearance.color_mode;
        row.offset = layer.appearance.offset;
    }
    cam.applyPreset(ctx.unionVisibleBBox().?, .isometric);
    ui_state.cam_basis = cam.basisVectors();
    try ctx.uploadUiOverlay(overlay.atlasPtr(), try overlay.buildVertices(ui_state));
    const frame_offset = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam });
    defer gpa.free(frame_offset);
    try testSaveOptionalScreenshot(io, gpa, screenshot_dir, "11_offset_parallel_compare.png", frame_offset, width, height);
    try std.testing.expect(testRectDiffCount(frame_unified, frame_offset, width, height, .{ .x = 320, .y = 140, .w = 640, .h = 440 }) > 5_000);

    // 5. StudioOverlay comparison controls hit-testing (C1..C5)
    const sbs_btn = overlay.uiRevealControl(ui_state, .{ .compare = .side_by_side }).?;
    const hit_sbs = overlay.handlePointerDown(sbs_btn.x + sbs_btn.w * 0.5, sbs_btn.y + sbs_btn.h * 0.5, ui_state);
    _ = overlay.handlePointerUp(sbs_btn.x + sbs_btn.w * 0.5, sbs_btn.y + sbs_btn.h * 0.5, ui_state);
    try std.testing.expectEqual(studio_overlay.UiAction{ .set_comparison_layout = .side_by_side }, hit_sbs.action);

    const auto_btn = overlay.uiRevealControl(ui_state, .{ .compare = .auto_space }).?;
    const hit_auto = overlay.handlePointerDown(auto_btn.x + auto_btn.w * 0.5, auto_btn.y + auto_btn.h * 0.5, ui_state);
    _ = overlay.handlePointerUp(auto_btn.x + auto_btn.w * 0.5, auto_btn.y + auto_btn.h * 0.5, ui_state);
    try std.testing.expectEqual(studio_overlay.UiAction.layers_auto_space_x, hit_auto.action);

    // 6. Active-layer HUD sync (FR-008): focusing layer 2 rebinds the right HUD through
    // `activeLayerHudFields`, the helper the Studio loop uses; the card's step line
    // reads the active row (layer 1: 3 / 10, layer 2: 4 / 4).
    var step_buf: [96]u8 = undefined;
    try std.testing.expectEqualStrings("ステップ: 3 / 10  t=0.2", studio_overlay.activeLayerStepLine(&step_buf, ui_state).?);
    // The vertex and cell counts are on the second line of each layer row and
    // the step line is right below the rows (013 T019). 5. scrolled the panel
    // to the comparison controls, so bring the rows back into view and draw the
    // layer-1 frame at that scroll: both frames compared below must share it.
    _ = overlay.uiRevealControl(ui_state, .{ .layer_row = 0 }).?;
    try ctx.uploadUiOverlay(overlay.atlasPtr(), try overlay.buildVertices(ui_state));
    const frame_before_hud = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam });
    defer gpa.free(frame_before_hud);
    const data_body_before = overlay.uiRegionRect(ui_state, .left_layer_list).?;
    const step_rect_before = overlay.uiRegionRect(ui_state, .data_step_line).?;
    try lm.setActive(1);
    rows[0].active = false;
    rows[1].active = true;
    rows[1].color_mode = .scalar_colormap;
    try std.testing.expectEqualStrings("ステップ: 4 / 4  t=0.75", studio_overlay.activeLayerStepLine(&step_buf, ui_state).?);
    const primary_hud: StudioHudFields = .{
        .dataset_label = ui_state.dataset_label,
        .vertex_count = ui_state.vertex_count,
        .cell_count = ui_state.cell_count,
        .step_time = ui_state.step_time,
    };
    const hud = activeLayerHudFields(&rows, rows.len, primary_hud);
    try std.testing.expectEqualStrings("case_modified.vtu", hud.dataset_label);
    ui_state.dataset_label = hud.dataset_label;
    ui_state.vertex_count = hud.vertex_count;
    ui_state.cell_count = hud.cell_count;
    ui_state.step_time = hud.step_time;
    try ctx.uploadUiOverlay(overlay.atlasPtr(), try overlay.buildVertices(ui_state));
    const frame_active_hud = try ctx.renderOffscreenFrame(gpa, .{ .orbit_camera = cam });
    defer gpa.free(frame_active_hud);
    try testSaveOptionalScreenshot(io, gpa, screenshot_dir, "12_active_layer_hud_sync.png", frame_active_hud, width, height);
    const data_body = overlay.uiRegionRect(ui_state, .left_layer_list).?;
    const step_rect = overlay.uiRegionRect(ui_state, .data_step_line).?;
    // Same rects: the scroll did not move between the two frames.
    try std.testing.expectEqual(data_body_before, data_body);
    try std.testing.expectEqual(step_rect_before, step_rect);
    try std.testing.expect(testRectDiffCount(frame_before_hud, frame_active_hud, width, height, data_body) > 50);
    try std.testing.expect(testRectDiffCount(frame_before_hud, frame_active_hud, width, height, step_rect) > 30);

    try std.testing.expectEqual(@as(u32, 0), ctx.validationErrorCount());
}

// ---------------------------------------------------------------------------
// Vulkan 1.4 C ABI bindings (translated from system headers for Zig 0.17.1).
// Entry points forward to runtime-loaded dispatch tables (see `Dispatch`).
// ---------------------------------------------------------------------------

test "pin (refactor step 6): ProgressPresenter.hook and ProgressPresenter.finish" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    const gpa = std.testing.allocator;
    var clk: TestProgressClock = .{ .step_ns = 10_000_000 };
    var screen: TestProgressScreen = .{ .gpa = gpa, .clock = &clk };
    defer screen.deinit();
    var p: ProgressPresenter = screen.presenter();
    const hook = p.hook();
    try std.testing.expectEqual(@intFromPtr(&p), @intFromPtr(hook.ctx));

    // First report: drawn at once at the clock's start (1 s, spinner tick 10).
    hook.func(hook.ctx, testProgress(0, 5, .frames));
    // 10 ms later: not due.
    hook.func(hook.ctx, testProgress(1, 5, .frames));
    try std.testing.expectEqual(@as(usize, 1), screen.views.items.len);
    try std.testing.expectEqual(@as(usize, 2), screen.drains);
    try std.testing.expectEqual(studio_overlay.ExportProgressView{ .frames_done = 0, .frames_total = 5, .stage = .frames, .spinner_tick = 10 }, screen.views.items[0]);
    try std.testing.expectEqual(@as(?i128, 1_000_000_000), p.last_redraw_ns);

    // `finish` reads 1.02 s, sleeps 13_333_334 ns, and draws 5 / 5 at 1_043_333_334 ns.
    p.finish(5);
    try std.testing.expectEqual(@as(u32, 1), clk.sleeps);
    try std.testing.expectEqual(@as(u64, 13_333_334), clk.slept_ns);
    try std.testing.expectEqual(@as(usize, 2), screen.views.items.len);
    try std.testing.expectEqual(studio_overlay.ExportProgressView{ .frames_done = 5, .frames_total = 5, .stage = .finishing, .spinner_tick = 10 }, screen.views.items[1]);
    try std.testing.expectEqual(@as(?i128, 1_043_333_334), p.last_redraw_ns);
    try std.testing.expectEqualSlices(u8, "dwdw", screen.calls.items);

    // 5 / 5 already drawn: nothing more.
    p.finish(5);
    try std.testing.expectEqual(@as(usize, 2), screen.views.items.len);
    try std.testing.expectEqual(@as(u32, 1), clk.sleeps);
}

/// Launches the full interactive 3D Studio window (`platform/window.zig`) with
/// mouse orbit/pan/zoom, background dataset loading & plane slicing via
/// `PlaybackController`, Japanese HUD/file-picker overlay via `StudioOverlay`,
/// OS drag-and-drop, display settings (`DisplayConfig`), and PNG/MP4 export.
pub fn runStudioWindow(
    vk: *VkContext,
    io: std.Io,
    gpa: std.mem.Allocator,
    initial_path: ?[]const u8,
    opts: StudioWindowOptions,
) !StudioRunStats {
    var pw = try vk.openPresentWindow(gpa, opts.title);
    defer pw.deinit(vk);
    const win = pw.win;
    const surface = pw.surface;

    // The window may be larger than requested (Win32 Per-Monitor DPI scales the
    // initial client area), so the swapchain starts from the real framebuffer size.
    const fb_size = win.framebufferSize();
    var sw = try SwapchainState.init(vk, surface, fb_size.w, fb_size.h);
    defer sw.deinit(vk.device, vk.command_pool);

    // UI scale of the window (FR-007), read again every loop iteration; the
    // atlas starts at the side that fits glyphs at this scale.
    var cur_ui_scale = ui_scale.clampUiScale(win.contentScale());
    var overlay = try studio_overlay.StudioOverlay.init(
        io,
        gpa,
        opts.font_bytes orelse default_font_bytes,
        ui_scale.atlasDim(cur_ui_scale),
    );
    defer overlay.deinit();
    // Remembered export folder (`last_export_dir`); without a config folder the
    // export modal starts in the working folder.
    overlay.initExportStateFromProcessEnv() catch {};

    var loader = StudioLoader{
        .io = io,
        .gpa = gpa,
        .perf = opts.perf,
    };
    defer loader.deinit();

    var ctrl = StudioCtrl.init(io, 1, StudioStepPayload.deinitFn);
    defer ctrl.deinit();

    ctrl.setFps(opts.initial_fps);
    const init_slice: StudioCtrl.SliceConfig = .{
        .enabled = opts.initial_slice_enabled,
        .axis = opts.initial_slice_axis,
        .normalized_pos = opts.initial_slice_pos,
    };

    var dataset_label_buf: [256]u8 = undefined;
    var dataset_label_len: usize = 0;
    var has_dataset = false;

    var toast_buf: [160]u8 = undefined;
    var toast_len: usize = 0;
    var toast_remaining_ns: i96 = 0;

    var catalog: StudioCatalog = .{};
    var layer_rows: StudioLayerRows = .{};
    var host: StudioHost = .{ .ffmpeg_candidates = opts.ffmpeg_candidates, .ffmpeg_path_missing = opts.ffmpeg_path_missing };
    defer host.dropUndo(gpa);
    const text = StudioText{
        .label_buf = &dataset_label_buf,
        .label_len = &dataset_label_len,
        .toast_buf = &toast_buf,
        .toast_len = &toast_len,
        .toast_remaining_ns = &toast_remaining_ns,
    };
    var has_fitted_cam = false;

    // Two or more positional paths form ONE sequential layer (`openPaths`);
    // otherwise `initial_path` opens as before.
    var single_initial: [1][]const u8 = undefined;
    const initial_list: []const []const u8 = blk: {
        if (opts.initial_paths.len >= 2) break :blk opts.initial_paths;
        const p = initial_path orelse break :blk &.{};
        single_initial[0] = p;
        break :blk single_initial[0..];
    };
    if (initial_list.len > 0) {
        // `loadPrimaryPaths` starts from the latest requested slice.
        _ = ctrl.updateSlice(init_slice);
        if (loadPrimaryPaths(vk, &loader, &ctrl, &host, text, &has_dataset, &has_fitted_cam, initial_list, "読み込みに失敗しました")) {
            // No load toast at startup (only failures are reported).
            text.clearToast();

            // `view --scalar` / `--time-var`. The scalar field count is known only after
            // the worker parses the first step, so the scalar is resolved then.
            const initial_axis: ?u32 = blk: {
                loader.mutex.lockUncancelable(io);
                defer loader.mutex.unlock(io);
                loader.pending_scalar = opts.initial_scalar;
                const spec = opts.initial_time_var orelse break :blk null;
                const seq = loader.primarySeq() orelse break :blk null;
                if (seq.findTimeAxis(spec)) |id| {
                    // One layer: its axis number is the candidate's (`013` FR-032).
                    loader.chooseTimeAxisLocked(id);
                    break :blk id;
                }
                // `TimeValue` and CSV columns appear only after a scan; the worker runs it
                // for the first request.
                loader.pending_time_var = spec;
                loader.scan_requested = true;
                break :blk null;
            };
            if (initial_axis) |id| _ = ctrl.setTimeAxis(id);
        }
    } else {
        _ = ctrl.resetDataset(1, init_slice);
    }
    // Before `--layer`: only the first layer takes `--repr`.
    applyStudioStartupRepresentation(vk, &loader);
    // `--layer <path>`: each path is one extra overlay layer.
    for (opts.layer_paths) |layer_path| {
        addLayerPaths(vk, &loader, &ctrl, &host, text, &has_dataset, &has_fitted_cam, &.{layer_path});
    }
    applyStudioStartupComparison(&loader, opts);

    const worker_ctx = StudioWorkerCtx{
        .ctrl = &ctrl,
        .loader = &loader,
    };
    const worker_thread = try std.Thread.spawn(.{}, studioWorkerMain, .{&worker_ctx});
    defer {
        ctrl.requestShutdown();
        worker_thread.join();
    }

    // Fitted at the aspect `host.fit_aspect` (`data-model.md` 10).
    var cam: camera.OrbitCamera = .{};
    var active_step_time: f64 = 0.0;
    var active_step_time_float32 = false;
    var active_step_time_missing = false;
    var active_raw_verts: usize = 0;
    var active_raw_cells: usize = 0;
    var active_slice_plane: [4]f32 = .{ 0.0, 0.0, 1.0, 0.0 };
    var active_slice_enabled: bool = opts.initial_slice_enabled;
    // Layer 0's source bounds waiting for the first camera fit.
    var fit_source: ?soa.BoundingBox = null;

    var running = true;
    var needs_redraw = true;
    var frames_rendered: u32 = 0;

    var router: StudioPointerRouter = .{};
    // Status bar values (FR-009): memory read once a second, and the
    // activity of the last drawn frame (a change draws again).
    var memory_meter: StudioMemoryMeter = .{};
    var drawn_activity: ?studio_overlay.UiSnapshotState.Activity = null;

    var last_tick = std.Io.Clock.Timestamp.now(io, .awake);

    while (running) {
        const now_tick = std.Io.Clock.Timestamp.now(io, .awake);
        const dt_ns = last_tick.durationTo(now_tick).raw.nanoseconds;
        last_tick = now_tick;

        // The window may have moved to a screen with another scale. Never
        // during an export: that runs inside one iteration of this loop.
        if (applyUiScaleChange(&overlay, &cur_ui_scale, win.contentScale())) needs_redraw = true;

        if (toast_remaining_ns > 0) {
            toast_remaining_ns -= dt_ns;
            if (toast_remaining_ns <= 0) {
                toast_remaining_ns = 0;
                toast_len = 0;
                needs_redraw = true;
            }
        }
        // Undo lives only while its removal toast is on screen (expired or
        // replaced by another toast: the stashed layer is released).
        if (host.hasUndo() and !host.undoToastShown(text.shown())) host.dropUndo(gpa);

        if (ctrl.tickPlaybackNs(dt_ns)) {
            loader.noteStepMoved(ctrl.latestParams().step);
            needs_redraw = true;
        }

        if (ctrl.takeRenderedResult()) |rendered| {
            var payload = rendered.payload;
            defer payload.deinit();

            _ = receiveStudioResult(vk, gpa, &loader, &ctrl, &host, text, &payload, rendered.req.epoch);

            // Live-appearance rule (`layer_sync.qnt`): always apply live LayerAppearance
            // and unified/per-layer effective scalar ranges from `loader.layers`.
            const active_entry_idx: ?usize = blk: {
                loader.mutex.lockUncancelable(io);
                defer loader.mutex.unlock(io);
                syncLiveSlotAppearances(vk, &loader.layers);
                if (payload.entries.len == 0) break :blk null;
                break :blk @min(loader.layers.active_layer_index, payload.entries.len - 1);
            };

            if (active_entry_idx) |active_idx| {
                const ae = &payload.entries[active_idx];
                active_step_time = ae.stats.step_time;
                active_step_time_float32 = ae.stats.step_time_float32;
                active_step_time_missing = ae.stats.step_time_missing;
                active_raw_verts = ae.stats.vertex_count;
                active_raw_cells = ae.stats.cell_count;
            }
            active_slice_enabled = payload.slice_enabled;
            active_slice_plane = payload.slice_plane_world;
            if (!has_fitted_cam and payload.union_shifted_bbox.isValid()) {
                fit_source = payload.union_shifted_bbox;
            }

            // Scalar / time variable names for the variable card, and the dataset
            // shape the controller clamps `setActiveScalar` / `setTimeAxis` against.
            var shape_sync: StudioShapeSync = .{};
            var scan_finished = false;
            var scan_quiet = false;
            var initial_scalar_idx: ?usize = null;
            var initial_time_axis: ?u32 = null;
            var missing_scalar: ?[]const u8 = null;
            var missing_time_var: ?[]const u8 = null;
            {
                loader.mutex.lockUncancelable(io);
                defer loader.mutex.unlock(io);
                catalog.refreshLocked(&loader, true);
                shape_sync = studioShapeAndStepSyncLocked(&loader, &ctrl, &catalog);
                scan_finished = loader.scan_done;
                loader.scan_done = false;
                if (scan_finished) {
                    scan_quiet = loader.scan_quiet;
                    loader.scan_quiet = false;
                }

                if (loader.pending_scalar) |spec| {
                    if (loader.primaryCachedMeshLocked()) |m| {
                        loader.pending_scalar = null;
                        if (dataset_sequence.findScalarField(m, spec)) |idx| {
                            initial_scalar_idx = idx;
                        } else {
                            missing_scalar = spec;
                        }
                    }
                }
                if (loader.pending_time_var) |spec| {
                    if (scan_finished) {
                        loader.pending_time_var = null;
                        if (loader.timeAxisSpecIndexLocked(spec)) |id| {
                            loader.chooseTimeAxisLocked(id);
                            initial_time_axis = id;
                        } else {
                            missing_time_var = spec;
                        }
                    }
                }
                // The candidates changed (a scan, a layer shown, hidden, added or
                // removed): the list keeps showing the chosen name (`013` FR-032).
                if (initial_time_axis == null) {
                    if (studioShownTimeAxisIdLocked(&loader)) |id| {
                        if (id != ctrl.latestParams().time_axis_id) initial_time_axis = id;
                    }
                }
            }
            applyStudioShapeSync(&ctrl, shape_sync);
            // After `resetDatasetShape`: it sets the counts these ids are clamped against.
            if (initial_time_axis) |id| _ = ctrl.setTimeAxis(id);
            if (initial_scalar_idx) |idx| {
                vk.display.active_scalar_idx = idx;
                loader.mutex.lockUncancelable(io);
                if (loader.layers.layerCount() > 0) loader.layers.layers.items[0].active_scalar_idx = idx;
                loader.mutex.unlock(io);
                _ = ctrl.setActiveScalar(idx);
            }
            if (scan_finished and !scan_quiet) {
                toast_len = formatToast(&toast_buf, "時間変数の候補: {d} 件", .{catalog.time_len});
                toast_remaining_ns = 3 * std.time.ns_per_s;
            }
            if (missing_scalar) |spec| {
                toast_len = formatToast(&toast_buf, "スカラー変数が見つかりません: {s}", .{spec});
                toast_remaining_ns = 3 * std.time.ns_per_s;
            } else if (missing_time_var) |spec| {
                toast_len = formatToast(&toast_buf, "時間変数が見つかりません: {s}", .{spec});
                toast_remaining_ns = 3 * std.time.ns_per_s;
            }
            needs_redraw = true;
        }

        // Scalar choices for a newly focused layer (or after a layer change):
        // read directly from the in-memory `LayerStepCache` without re-parsing!
        if (host.catalog_dirty) {
            host.catalog_dirty = false;
            var shown_time_axis: ?u32 = null;
            {
                loader.mutex.lockUncancelable(io);
                defer loader.mutex.unlock(io);
                catalog.refreshLocked(&loader, true);
                shown_time_axis = studioShownTimeAxisIdLocked(&loader);
            }
            // `013` FR-032: the list follows its candidates at once (a layer
            // shown or hidden), not only after the worker's result.
            if (shown_time_axis) |id| {
                if (id != ctrl.latestParams().time_axis_id) _ = ctrl.setTimeAxis(id);
            }
            needs_redraw = true;
        }

        const snap_pb = ctrl.playbackSnapshot();
        const snap_dbg = ctrl.debugState();
        const cur_slice = snap_dbg.latest_req.slice;
        const ui_layer_snap = blk: {
            loader.mutex.lockUncancelable(io);
            defer loader.mutex.unlock(io);
            loader.layers.setGlobalStep(snap_pb.current_step);
            syncLiveSlotAppearances(vk, &loader.layers);
            if (fit_source) |src| {
                fit_source = null;
                cam = studioFitOpened(vk, &loader.layers, src, &host);
                has_fitted_cam = true;
                needs_redraw = true;
            }
            layer_rows.refresh(&loader.layers);
            // A layer being added that is gone or hidden is no longer waited for.
            if (host.loading_layer) |id| {
                if (loadingLayerAbandoned(&loader.layers, id)) host.loading_layer = null;
            }
            break :blk .{
                .scalar_range = activeLayerScalarRange(vk, &loader.layers),
                .active_scalar_idx = activeLayerScalarIdx(&loader.layers, snap_pb.active_scalar_idx),
                .comparison = loader.layers.comparison,
                .union_time = loader.layers.timelineTimeAt(snap_pb.current_step),
            };
        };
        const hud = activeLayerHudFields(layer_rows.view(), layer_rows.count, .{
            .dataset_label = dataset_label_buf[0..dataset_label_len],
            .vertex_count = if (active_raw_verts > 0) active_raw_verts else vk.primaryVertexCount(),
            .cell_count = active_raw_cells,
            .step_time = ui_layer_snap.union_time orelse active_step_time,
            .step_time_float32 = if (ui_layer_snap.union_time != null) false else active_step_time_float32,
            .step_time_missing = if (ui_layer_snap.union_time != null) false else active_step_time_missing,
        });
        const activity = studioActivity(overlay.exportModalPhase() == .exporting_progress, snap_dbg.worker_state == .busy, layer_rows.count, host.loading_layer != null);
        if (drawn_activity != activity) needs_redraw = true;
        if (memory_meter.tick(now_tick.raw.nanoseconds)) needs_redraw = true;
        const ui_state = studio_overlay.UiSnapshotState{
            .width = sw.extent.width,
            .height = sw.extent.height,
            .ui_scale = cur_ui_scale,
            .has_dataset = has_dataset,
            .dataset_label = hud.dataset_label,
            .vertex_count = hud.vertex_count,
            .cell_count = hud.cell_count,
            .scalar_min = ui_layer_snap.scalar_range.min,
            .scalar_max = ui_layer_snap.scalar_range.max,
            .step_index = snap_pb.current_step,
            .total_steps = snap_pb.total_steps,
            .step_time = hud.step_time,
            .step_time_float32 = hud.step_time_float32,
            .step_time_missing = hud.step_time_missing,
            .timeline_time = ui_layer_snap.union_time,
            .is_playing = snap_pb.is_playing,
            .loop_enabled = snap_pb.loop_enabled,
            .fps = snap_pb.fps,
            .slice_enabled = cur_slice.enabled,
            .slice_axis = cur_slice.axis,
            .slice_pos = cur_slice.normalized_pos,
            .cam_basis = cam.basisVectors(),
            .toast_text = if (toast_len > 0) toast_buf[0..toast_len] else null,
            .toast_undo = host.undoToastShown(text.shown()),
            .display = vk.display,
            .wide_lines_supported = vk.supportsWideLines(),
            .scalar_choices = catalog.scalars(),
            .active_scalar_idx = ui_layer_snap.active_scalar_idx,
            .time_axis_choices = catalog.timeAxes(),
            .active_time_axis = snap_pb.time_axis_id,
            .time_sources_scanned = catalog.scanned,
            .layer_count = layer_rows.count,
            .layers = layer_rows.view(),
            .comparison = ui_layer_snap.comparison,
            .activity = activity,
            .memory_mb = memory_meter.mb,
            .gpu_name = vk.deviceName(),
        };

        while (win.pollEvent()) |ev| {
            var ui_act: studio_overlay.UiAction = .none;
            // The overlay opens its folder picker itself (export modal ［フォルダを選択］);
            // the host notices the transition and offers the native dialog first.
            const picker_was_open = overlay.isFilePickerOpen();
            switch (ev) {
                .close_requested => running = false,
                .resize => |r| {
                    if (r.w != sw.extent.width or r.h != sw.extent.height) {
                        try sw.recreate(vk, surface, r.w, r.h);
                        needs_redraw = true;
                    }
                },
                .file_drop => |drop| {
                    // `drop.path` is only valid until the next `pollEvent`; the loader copies it.
                    _ = loadPrimaryPaths(vk, &loader, &ctrl, &host, text, &has_dataset, &has_fitted_cam, &.{drop.path}, "D&D での読み込みに失敗しました");
                    needs_redraw = true;
                },
                .file_drop_batch => |batch| {
                    // Several files in one drop: ONE sequential layer (`openPaths`),
                    // replacing the layers like a single drop. The paths are only valid
                    // until the next `pollEvent`; the loader copies what it keeps.
                    _ = loadPrimaryPaths(vk, &loader, &ctrl, &host, text, &has_dataset, &has_fitted_cam, batch.paths, "D&D での読み込みに失敗しました");
                    needs_redraw = true;
                },
                .pointer_move => |p| {
                    const r = router.handleMove(&overlay, &cam, ui_state, p.x, p.y);
                    if (r.needs_redraw) needs_redraw = true;
                    ui_act = r.ui_act;
                },
                .pointer_down => |b| switch (b.button) {
                    .left => {
                        // The double click on a pane divider (`013` FR-030).
                        overlay.setEventTime(now_tick.raw.nanoseconds);
                        const r = router.handleDownLeft(&overlay, ui_state, b.x, b.y, win.modifiers().shift);
                        if (r.needs_redraw) needs_redraw = true;
                        ui_act = r.ui_act;
                    },
                    .middle, .right => {
                        router.handleDownPan(&overlay, ui_state, b.x, b.y);
                    },
                    .other => {},
                },
                .pointer_up => |b| {
                    if (b.button == .left) {
                        const r = router.handleUpLeft(&overlay, ui_state, b.x, b.y);
                        if (r.needs_redraw) needs_redraw = true;
                        ui_act = r.ui_act;
                    }
                    router.drag_mode = .none;
                },
                .wheel => |w| {
                    const pos = win.pointerPosition();
                    if (!overlay.handleScroll(pos.x, pos.y, w.delta_y, ui_state)) {
                        studioWheelZoom(&host, &cam, w.delta_y);
                    }
                    needs_redraw = true;
                },
                .key_down => |k| switch (studioKeyAction(.{
                    .key = k,
                    .mods = win.modifiers(),
                    .modal_open = studioModalOpen(&overlay),
                    .text_input = overlay.isTextInputActive(),
                    .exporting = overlay.exportModalPhase() == .exporting_progress,
                })) {
                    .none => {},
                    // The export modal's file-name field takes keys before the shortcuts.
                    .text_key => |tk| {
                        const res = overlay.handleTextKey(tk);
                        if (res.visual_changed) needs_redraw = true;
                        ui_act = res.action;
                    },
                    // Closes the top-most one only; never exits the app (`FR-028`).
                    .escape => if (overlay.handleEscape()) {
                        needs_redraw = true;
                    },
                    .toggle_play => {
                        _ = ctrl.togglePlay();
                        needs_redraw = true;
                    },
                    .orbit => |d| {
                        cam.orbitDrag(d[0], d[1]);
                        needs_redraw = true;
                    },
                    // Ctrl+Z: same as clicking the layer-removal toast (`FR-015`).
                    .undo_layer_change => ui_act = .undo_layer_change,
                    .slice_step => |delta| {
                        var sc = ctrl.debugState().latest_req.slice;
                        sc.enabled = true;
                        sc.normalized_pos = std.math.clamp(sc.normalized_pos + delta, 0.0, 1.0);
                        _ = ctrl.updateSlice(sc);
                        needs_redraw = true;
                    },
                    // As the menu item, nothing while it is Disabled (`FR-020`).
                    .command => |cmd| {
                        ui_act = overlay.runKeyCommand(cmd, ui_state);
                        needs_redraw = true;
                    },
                },
                .key_up => {},
            }
            if (!picker_was_open and overlay.isFilePickerOpen() and overlay.pickerMode() == .choose_folder) {
                interceptFolderPicker(io, gpa, &overlay, &host);
                needs_redraw = true;
            }
            if (ui_act == .command and ui_act.command == .toggle_fullscreen) {
                // F11 / 「表示」>「全画面表示」 (FR-016): the size change comes as a resize event.
                studioToggleFullscreen(win, &overlay, text);
                needs_redraw = true;
            } else if (ui_act != .none) {
                try handleStudioUiAction(
                    vk,
                    io,
                    gpa,
                    ui_act,
                    &overlay,
                    &ctrl,
                    &loader,
                    &cam,
                    &host,
                    text,
                    &has_dataset,
                    &has_fitted_cam,
                );
                needs_redraw = true;
                if (host.quit_requested) running = false;
            }
            // The layer-add fallback ends with the picker (closed or confirmed).
            if (host.pending_layer_add and !overlay.isFilePickerOpen()) host.pending_layer_add = false;
            if (host.reset_drag) {
                // A native dialog may have swallowed the pointer release.
                host.reset_drag = false;
                router.drag_mode = .none;
            }
        }
        // OS repaint requests (X11 Expose, Win32 WM_PAINT, initial show).
        if (win.takeRedrawRequest()) needs_redraw = true;

        if (needs_redraw or opts.max_frames != null) {
            // Actions of this batch may have added / removed layers.
            const pb_now = ctrl.playbackSnapshot();
            const dbg_now = ctrl.debugState();
            const sl_now = dbg_now.latest_req.slice;
            const draw_layer_snap = blk: {
                loader.mutex.lockUncancelable(io);
                defer loader.mutex.unlock(io);
                layer_rows.refresh(&loader.layers);
                break :blk .{
                    .scalar_range = activeLayerScalarRange(vk, &loader.layers),
                    .active_scalar_idx = activeLayerScalarIdx(&loader.layers, pb_now.active_scalar_idx),
                    .comparison = loader.layers.comparison,
                    .union_time = loader.layers.timelineTimeAt(pb_now.current_step),
                };
            };
            const hud_now = activeLayerHudFields(layer_rows.view(), layer_rows.count, .{
                .dataset_label = dataset_label_buf[0..dataset_label_len],
                .vertex_count = if (active_raw_verts > 0) active_raw_verts else vk.primaryVertexCount(),
                .cell_count = active_raw_cells,
                .step_time = draw_layer_snap.union_time orelse active_step_time,
                .step_time_float32 = if (draw_layer_snap.union_time != null) false else active_step_time_float32,
                .step_time_missing = if (draw_layer_snap.union_time != null) false else active_step_time_missing,
            });
            const draw_ui_state = studio_overlay.UiSnapshotState{
                .width = sw.extent.width,
                .height = sw.extent.height,
                .ui_scale = cur_ui_scale,
                .has_dataset = has_dataset,
                .dataset_label = hud_now.dataset_label,
                .vertex_count = hud_now.vertex_count,
                .cell_count = hud_now.cell_count,
                .scalar_min = draw_layer_snap.scalar_range.min,
                .scalar_max = draw_layer_snap.scalar_range.max,
                .step_index = pb_now.current_step,
                .total_steps = pb_now.total_steps,
                .step_time = hud_now.step_time,
                .step_time_float32 = hud_now.step_time_float32,
                .step_time_missing = hud_now.step_time_missing,
                .timeline_time = draw_layer_snap.union_time,
                .is_playing = pb_now.is_playing,
                .loop_enabled = pb_now.loop_enabled,
                .fps = pb_now.fps,
                .slice_enabled = sl_now.enabled,
                .slice_axis = sl_now.axis,
                .slice_pos = sl_now.normalized_pos,
                .cam_basis = cam.basisVectors(),
                .toast_text = if (toast_len > 0) toast_buf[0..toast_len] else null,
                .toast_undo = host.undoToastShown(text.shown()),
                .display = vk.display,
                .wide_lines_supported = vk.supportsWideLines(),
                .scalar_choices = catalog.scalars(),
                .active_scalar_idx = draw_layer_snap.active_scalar_idx,
                .time_axis_choices = catalog.timeAxes(),
                .active_time_axis = pb_now.time_axis_id,
                .time_sources_scanned = catalog.scanned,
                .layer_count = layer_rows.count,
                .layers = layer_rows.view(),
                .comparison = draw_layer_snap.comparison,
                // Actions of this batch may have started an export or added a layer.
                .activity = studioActivity(overlay.exportModalPhase() == .exporting_progress, dbg_now.worker_state == .busy, layer_rows.count, host.loading_layer != null),
                .memory_mb = memory_meter.mb,
                .gpu_name = vk.deviceName(),
            };
            drawn_activity = draw_ui_state.activity;
            // The camera fits of this window's actions use this area (FR-032).
            host.scene_rect = studioSceneRect(&overlay, draw_ui_state);
            // `013` FR-033: before this frame's camera is used, whatever changed the area.
            {
                loader.mutex.lockUncancelable(io);
                defer loader.mutex.unlock(io);
                studioFollowAspect(&host, &loader.layers, &cam, has_dataset);
            }
            const verts = try overlay.buildVertices(draw_ui_state);
            try vk.uploadUiOverlay(overlay.atlasPtr(), verts);

            // Point size comes from `vk.display` (Display Settings card).
            const render_params = RenderParams{
                .slice_plane = active_slice_plane,
                .slice_enabled = active_slice_enabled,
                .orbit_camera = cam,
                .layout = draw_layer_snap.comparison.layout,
                .pane_split = draw_layer_snap.comparison.pane_split,
                .ui_scale = cur_ui_scale,
                .ui_segments = overlay.drawSegments(),
                .scene_rect = studioSceneRect(&overlay, draw_ui_state),
            };
            sw.drawFrame(vk, render_params) catch |err| switch (err) {
                error.OutOfDate => {
                    try sw.recreate(vk, surface, sw.extent.width, sw.extent.height);
                    continue;
                },
                else => return err,
            };
            frames_rendered += 1;
            needs_redraw = false;

            // `exportProgressFlushInv`: the blocking export starts only after a frame
            // showing 「書き出し中...」 was presented (this `drawFrame` returned without
            // error for vertices built in `exporting_progress`).
            if (host.pending_export) |req| {
                switch (pendingExportStep(overlay.exportModalPhase(), overlay.isExportProgressPainted(), true)) {
                    .wait => needs_redraw = true,
                    .drop => host.pending_export = null,
                    .run => {
                        host.pending_export = null;
                        var real_clock: IoProgressClock = .{ .io = io };
                        // The bands and panels under the scrim are drawn from a copy
                        // of this frame's state, in an arena of this export (FR-009).
                        var screen_arena = std.heap.ArenaAllocator.init(gpa);
                        defer screen_arena.deinit();
                        const screen = studioExportScreenState(screen_arena.allocator(), draw_ui_state) catch null;
                        var target: GuiProgressTarget = .{ .vk = vk, .sw = &sw, .surface = surface, .win = win, .overlay = &overlay, .screen = screen, .memory = &memory_meter };
                        var presenter = target.presenter(real_clock.clock());
                        // 「3D 表示の大きさ」 is the scene area's physical size (SC-011-11).
                        const scene = studioSceneRect(&overlay, draw_ui_state);
                        const exit = exportFromStudioModalFitted(vk, &presenter, io, gpa, req, &overlay, &ctrl, &loader, &cam, host.fit_aspect, text, scene.w, scene.h, opts.ffmpeg_candidates, opts.ffmpeg_path_missing);
                        // Read after the last drain in `leave`, so a late resize counts.
                        if (target.needs_recreate) {
                            const fb = win.framebufferSize();
                            if (fb.w > 0 and fb.h > 0) try sw.recreate(vk, surface, fb.w, fb.h);
                        }
                        if (exit.close_requested) running = false;
                        if (exit.fallback_prompt) host.pending_fallback = req;
                        // The slots hold export meshes now: upload every layer again
                        // through a fresh atomic worker request.
                        host.slot0_key = null;
                        loader.mutex.lockUncancelable(io);
                        loader.gpu_keys.clearRetainingCapacity();
                        loader.layers.invalidateAllUploads();
                        loader.mutex.unlock(io);
                        _ = ctrl.userUpdateViewportParams(ctrl.latestParams());
                        host.blocked = true;
                        needs_redraw = true;
                    },
                }
            }

            if (opts.max_frames) |limit| {
                if (frames_rendered >= limit) {
                    running = false;
                }
            }
        } else {
            // PlatformWindow has no blocking wait; idle briefly instead of spinning.
            std.Io.sleep(io, .fromMilliseconds(4), .awake) catch {};
        }

        if (host.blocked) {
            // Time spent in a native dialog or an export is not playback time.
            host.blocked = false;
            last_tick = std.Io.Clock.Timestamp.now(io, .awake);
        }
    }

    _ = c.vkDeviceWaitIdle(vk.device);
    const final_pb = ctrl.playbackSnapshot();
    return .{
        .frames_rendered = frames_rendered,
        .validation_errors = vk.validationErrorCount(),
        .final_step = final_pb.current_step,
    };
}

test "013 T057: a worker result with a mesh that went stale while it was made (playback asked for the next step) is freed once, not twice" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var ctrl = StudioCtrl.init(io, 1, StudioStepPayload.deinitFn);
    defer ctrl.deinit();
    _ = ctrl.resetDataset(4, .{});
    const req = ctrl.workerTryStart().?;
    // Playback moves on while the worker still makes the meshes of `req`.
    _ = ctrl.setStep(1);

    const entries = try gpa.alloc(LayerCommitEntry, 1);
    entries[0] = .{ .layer_id = 1, .visible = true, .has_mesh = true, .payload_kind = .owned_sliced };
    try entries[0].sliced_mesh.appendVertex(gpa, .{ .x = 0, .y = 0, .z = 0 });
    studioWorkerCommit(&ctrl, req, .{ .entries = entries, .gpa = gpa }, false);

    try std.testing.expect(ctrl.takeRenderedResult() == null);
    try std.testing.expectEqual(StudioCtrl.WorkerState.idle, ctrl.debugState().worker_state);
    try ctrl.checkInvariants();
}

test "015 FR-013: 1-step prefetch populates next step in LRU cache, respects budget guard, and ignores stale seek" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "seq", .default_dir);

    for (0..3) |s| {
        var name_buf: [32]u8 = undefined;
        const sub = try std.fmt.bufPrint(&name_buf, "seq/step_{d}.vtk", .{s});
        var data_buf: [256]u8 = undefined;
        const body = try std.fmt.bufPrint(
            &data_buf,
            "# vtk DataFile Version 3.0\ns{d}\nASCII\nDATASET POLYDATA\nPOINTS 3 float\n0 0 0\n1 0 0\n0 {d} 0\nPOLYGONS 1 4\n3 0 1 2\n",
            .{ s, s + 1 },
        );
        try tmp.dir.writeFile(io, .{ .sub_path = sub, .data = body });
    }
    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir_len = try tmp.dir.realPath(io, &dir_buf);
    const dir_path = try std.fmt.bufPrint(dir_buf[dir_len..], "{s}seq", .{std.fs.path.sep_str});
    const full_dir = dir_buf[0 .. dir_len + dir_path.len];

    // 1. Prefetch ON: after step 0 plays, step 1 is already in StepLruCache -> advancing costs 0 parses!
    {
        var loader = StudioLoader{ .io = io, .gpa = gpa, .perf = .{ .enable_prefetch = true } };
        defer loader.deinit();
        var ctrl = StudioCtrl.init(io, 1, StudioStepPayload.deinitFn);
        defer ctrl.deinit();
        try loader.loadDatasetPath(full_dir, &ctrl, .{});
        _ = ctrl.togglePlay();

        const req0 = ctrl.workerTryStart().?;
        const wctx = StudioWorkerCtx{ .ctrl = &ctrl, .loader = &loader };
        studioWorkerRun(&wctx, req0);
        if (ctrl.takeRenderedResult()) |r| {
            var p = r.payload;
            p.deinit();
        }
        studioWorkerMaybePrefetch(&wctx, req0);
        const parses_after_s0 = loader.lruCacheLocked().parse_count;
        try std.testing.expectEqual(@as(u64, 2), parses_after_s0); // step 0 + prefetched step 1

        // Advance to step 1 -> must hit LRU cache (parse_count stays 2).
        _ = ctrl.setStep(1);
        const req1 = ctrl.workerTryStart().?;
        studioWorkerRun(&wctx, req1);
        if (ctrl.takeRenderedResult()) |r| {
            var p = r.payload;
            p.deinit();
        }
        try std.testing.expectEqual(@as(u64, 2), loader.lruCacheLocked().parse_count);
        try std.testing.expect(loader.lruCacheLocked().hit_count >= 1);
    }

    // 2. Budget guard: tiny budget (< approx_bytes * 2) suppresses prefetch cleanly.
    {
        var loader = StudioLoader{
            .io = io,
            .gpa = gpa,
            .perf = .{ .enable_prefetch = true, .lru_budget_bytes = 64 },
        };
        defer loader.deinit();
        var ctrl = StudioCtrl.init(io, 1, StudioStepPayload.deinitFn);
        defer ctrl.deinit();
        try loader.loadDatasetPath(full_dir, &ctrl, .{});
        _ = ctrl.togglePlay();

        const req0 = ctrl.workerTryStart().?;
        const wctx = StudioWorkerCtx{ .ctrl = &ctrl, .loader = &loader };
        studioWorkerRun(&wctx, req0);
        if (ctrl.takeRenderedResult()) |r| {
            var p = r.payload;
            p.deinit();
        }
        studioWorkerMaybePrefetch(&wctx, req0);
        try std.testing.expectEqual(@as(u64, 1), loader.lruCacheLocked().parse_count);
    }
}

test "015 FR-008/FR-009: concurrent StudioLoader stress test (no races, no UAF, clean convergence)" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "seq", .default_dir);

    for (0..4) |s| {
        var name_buf: [32]u8 = undefined;
        const sub = try std.fmt.bufPrint(&name_buf, "seq/step_{d}.vtk", .{s});
        var data_buf: [320]u8 = undefined;
        const body = try std.fmt.bufPrint(
            &data_buf,
            "# vtk DataFile Version 3.0\ns{d}\nASCII\nDATASET POLYDATA\nPOINTS 3 float\n0 0 0\n1 0 0\n0 {d} 0\nPOLYGONS 1 4\n3 0 1 2\nPOINT_DATA 3\nSCALARS p float 1\nLOOKUP_TABLE default\n0.0 {d}.0 1.0\n",
            .{ s, s + 1, s },
        );
        try tmp.dir.writeFile(io, .{ .sub_path = sub, .data = body });
    }
    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir_len = try tmp.dir.realPath(io, &dir_buf);
    const dir_path = try std.fmt.bufPrint(dir_buf[dir_len..], "{s}seq", .{std.fs.path.sep_str});
    const full_dir = dir_buf[0 .. dir_len + dir_path.len];

    var loader = StudioLoader{
        .io = io,
        .gpa = gpa,
        .perf = .{ .enable_prefetch = true, .lru_budget_bytes = 64 * 1024 },
    };
    defer loader.deinit();
    var ctrl = StudioCtrl.init(io, 1, StudioStepPayload.deinitFn);
    defer ctrl.deinit();
    try loader.loadDatasetPath(full_dir, &ctrl, .{});

    const wctx = StudioWorkerCtx{ .ctrl = &ctrl, .loader = &loader };
    const worker_thread = try std.Thread.spawn(.{}, studioWorkerMain, .{&wctx});
    defer {
        ctrl.requestShutdown();
        worker_thread.join();
    }

    var rows: StudioLayerRows = .{};
    var catalog: StudioCatalog = .{};

    // Hammer the worker with concurrent seeks, toggles, layer add/remove, reload, and UI snapshots.
    for (0..40) |i| {
        const snap = ctrl.playbackSnapshot();
        {
            loader.mutex.lockUncancelable(io);
            defer loader.mutex.unlock(io);
            loader.layers.setGlobalStep(snap.current_step);
            rows.refresh(&loader.layers);
            catalog.refreshLocked(&loader, true);
        }

        _ = ctrl.setStep(@intCast(i % 4));
        if (i % 5 == 0) _ = ctrl.togglePlay();
        if (i % 7 == 0) _ = ctrl.setActiveScalar(if (i % 14 == 0) 0 else null);

        if (i == 10 or i == 25) {
            _ = try loader.addLayerFromPaths(&.{full_dir}, &ctrl);
        }
        if (i == 18 or i == 33) {
            const cnt = blk: {
                loader.mutex.lockUncancelable(io);
                defer loader.mutex.unlock(io);
                break :blk loader.layers.layerCount();
            };
            if (cnt > 1) {
                try loader.removeLayerAt(cnt - 1, &ctrl, ctrl.latestParams().slice, null);
            }
        }
        if (i == 15 or i == 30) {
            var new_seq = try dataset_sequence.DatasetSequence.open(io, gpa, full_dir);
            errdefer new_seq.deinit();
            {
                loader.mutex.lockUncancelable(io);
                defer loader.mutex.unlock(io);
                if (loader.layers.layerCount() > 0) {
                    const id0 = loader.layers.layers.items[0].id;
                    _ = loader.gpu_keys.remove(id0);
                    loader.evictLayerCacheLocked(id0);
                    try loader.layers.replaceSeq(gpa, 0, new_seq, null);
                } else {
                    new_seq.deinit();
                }
            }
            _ = ctrl.userUpdateViewportParams(ctrl.latestParams());
        }

        if (ctrl.takeRenderedResult()) |rendered| {
            var payload = rendered.payload;
            defer payload.deinit();
            loader.mutex.lockUncancelable(io);
            for (payload.entries) |*entry| {
                if (loader.layers.findIndexById(entry.layer_id)) |idx| {
                    loader.layers.markUploaded(idx, entry.local_step) catch {};
                    if (entry.has_mesh) {
                        loader.gpu_keys.put(loader.gpa, entry.layer_id, entry.key) catch {};
                    }
                }
            }
            loader.mutex.unlock(io);
        }
        std.Io.sleep(io, .fromMilliseconds(1), .awake) catch {};
    }

    // Drain and verify invariants.
    try ctrl.checkInvariants();
}

test "018 FR-001/FR-004 (Studio): time_value sync hides pre-start layer keeping eye ON, and Y/Z nudges move offsets" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDirPath(io, "early");
    try tmp.dir.createDirPath(io, "late");
    for ([_]f64{ 0.0, 2.0 }, 0..) |t, k| {
        const xml = try dataset_sequence.test013TimeVtuAlloc(gpa, "Float64", t);
        defer gpa.free(xml);
        var buf: [32]u8 = undefined;
        try tmp.dir.writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&buf, "early/s_{d}.vtu", .{k + 1}), .data = xml });
    }
    for ([_]f64{ 1.0, 3.0 }, 0..) |t, k| {
        const xml = try dataset_sequence.test013TimeVtuAlloc(gpa, "Float64", t);
        defer gpa.free(xml);
        var buf: [32]u8 = undefined;
        try tmp.dir.writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&buf, "late/s_{d}.vtu", .{k + 1}), .data = xml });
    }
    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const root = dir_buf[0..try tmp.dir.realPath(io, &dir_buf)];
    const early_path = try std.fmt.allocPrint(gpa, "{s}/early", .{root});
    defer gpa.free(early_path);
    const late_path = try std.fmt.allocPrint(gpa, "{s}/late", .{root});
    defer gpa.free(late_path);

    var env: GuiExportTestEnv = undefined;
    try env.init(io, gpa, &.{early_path});
    defer env.deinit();
    var host: StudioHost = .{};
    defer host.dropUndo(gpa);

    var seq_late = try dataset_sequence.DatasetSequence.open(io, gpa, late_path);
    if (seq_late.findTimeAxis("TimeValue")) |id| try seq_late.selectTimeAxis(id) else {
        try seq_late.scanTimeSources(io);
        try seq_late.selectTimeAxis(seq_late.findTimeAxis("TimeValue").?);
    }
    {
        const seq_early = &env.loader.layers.layers.items[0].seq;
        if (seq_early.findTimeAxis("TimeValue")) |id| try seq_early.selectTimeAxis(id) else {
            try seq_early.scanTimeSources(io);
            try seq_early.selectTimeAxis(seq_early.findTimeAxis("TimeValue").?);
        }
    }
    const id1 = try env.loader.layers.addLayer(gpa, seq_late, "late", late_path);

    try testT087Act(&env, &host, .{ .set_time_sync = .time_value });
    try std.testing.expectEqual(layer_manager.TimeSyncMode.time_value, env.loader.layers.comparison.time_sync);
    env.loader.layers.global_step = 0; // t = 0.0 < late's first time 1.0
    env.loader.layers.refreshPreStartFlags();
    try std.testing.expect(!env.loader.layers.layers.items[0].pre_start_hidden);
    try std.testing.expect(env.loader.layers.layers.items[1].pre_start_hidden);
    try std.testing.expect(env.loader.layers.layers.items[1].visible); // eye stays ON

    // FR-004: Y and Z nudges move the active layer's offset along Y and Z.
    const before = env.loader.layers.layers.items[1].appearance.offset;
    try testT087Act(&env, &host, .{ .layer_nudge_offset_y = .{ .id = id1, .dir = 1 } });
    try testT087Act(&env, &host, .{ .layer_nudge_offset_z = .{ .id = id1, .dir = -1 } });
    const after = env.loader.layers.layers.items[1].appearance.offset;
    try std.testing.expect(after[1] > before[1]);
    try std.testing.expect(after[2] < before[2]);
}

// ---- 027: the worker and the Studio loop, in an order the test decides ----

const Test027Kind = enum {
    plain,
    /// `TimeValue` before the mesh: the head scan finds it.
    timed,
    /// `TimeValue` after the mesh: only the whole scan finds it.
    late_time,
    /// Point scalars 0, m / 2 and m with m = 100 (k + 1).
    scalar,
    /// Points with the columns `t` (`k / 10`) and `u` (`10 k`), two time axes
    /// the whole scan finds.
    csv,
    /// `plain` steps, opened by the `all.pvd` that gives them the time `k / 10`.
    pvd,
};

const Test027Data = struct {
    name: []const u8,
    steps: []const u32,
    kind: Test027Kind = .plain,
    /// Opens the first file instead of the folder.
    as_file: bool = false,
};

/// Writes `step_<k>.vtk` as `test012WriteStep` does (x = 10 k .. 10 k + 1, time
/// `k / 10`), in the form `kind` asks for.
fn test027WriteStep(io: std.Io, dir: std.Io.Dir, k: u32, kind: Test027Kind) !void {
    if (kind == .plain or kind == .timed or kind == .pvd) return test012WriteStep(io, dir, k, 0.0, kind == .timed);
    var name_buf: [32]u8 = undefined;
    const name = try std.fmt.bufPrint(&name_buf, "step_{d}.{s}", .{ k, if (kind == .csv) "csv" else "vtk" });
    const x0 = @as(f32, @floatFromInt(k)) * 10.0;
    var buf: [512]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    if (kind == .csv) {
        try w.writeAll("x,y,z,t,u\n");
        for (0..3) |i| try w.print("{d},0,0,{d},{d}\n", .{ x0 + @as(f32, @floatFromInt(i)), @as(f64, @floatFromInt(k)) / 10.0, 10 * k });
        return dir.writeFile(io, .{ .sub_path = name, .data = w.buffered() });
    }
    try w.writeAll("# vtk DataFile Version 3.0\ntri\nASCII\nDATASET POLYDATA\n");
    try w.print("POINTS 3 float\n{d} 0 0\n{d} 0 0\n{d} 1 0\nPOLYGONS 1 4\n3 0 1 2\n", .{ x0, x0 + 1.0, x0 + 0.5 });
    if (kind == .late_time) {
        try w.print("FIELD FieldData 1\nTimeValue 1 1 double\n{d}\n", .{@as(f64, @floatFromInt(k)) / 10.0});
    } else {
        const top = (k + 1) * 100;
        try w.print("POINT_DATA 3\nSCALARS p float 1\nLOOKUP_TABLE default\n0 {d} {d}\n", .{ top / 2, top });
    }
    try dir.writeFile(io, .{ .sub_path = name, .data = w.buffered() });
}

/// The worker thread and the Studio loop on one thread. `work` is one worker
/// pass, `receive` the loop's part of one result, and `workAct` runs an action
/// of the UI thread in the middle of a pass (`StudioWorkerTestHook`).
const Test027 = struct {
    const Act = *const fn (*Test027) anyerror!void;
    const LayerInfo = struct { stats: layer_manager.LayerStats, raw_bbox: soa.BoundingBox, pre_start_hidden: bool };
    const Work = struct { epoch: u64, parses: u64, hits: u64, uploads: u64 };

    tmp: std.testing.TmpDir,
    env: GuiExportTestEnv = undefined,
    host: StudioHost = .{},
    catalog: StudioCatalog = .{},
    uploads: u64 = 0,
    /// Results whose receipt issued the request again.
    requested: u32 = 0,
    /// Every mesh, whole or cut, fails to upload while this is on.
    fail_uploads: bool = false,
    at: ?StudioWorkerStage = null,
    act: Act = undefined,
    act_error: ?anyerror = null,
    /// The layer `act` works on.
    target: usize = 0,
    noted: [2]LayerInfo = undefined,
    prng: std.Random.DefaultPrng = .init(27),

    fn init(self: *Test027, data: []const Test027Data) !void {
        self.* = .{ .tmp = std.testing.tmpDir(.{}) };
        errdefer self.tmp.cleanup();
        for (data) |d| try self.writeAll(d);
        {
            const path = try self.pathAlloc(data[0]);
            defer std.testing.allocator.free(path);
            try self.env.init(std.testing.io, std.testing.allocator, &.{path});
        }
        errdefer self.env.deinit();
        for (data[1..]) |d| try self.addLayer(d);
        try self.settle();
    }

    fn deinit(self: *Test027) void {
        self.host.dropUndo(std.testing.allocator);
        self.env.deinit();
        self.tmp.cleanup();
    }

    fn write(self: *Test027, folder: []const u8, k: u32, kind: Test027Kind) !void {
        const io = std.testing.io;
        try self.tmp.dir.createDirPath(io, folder);
        var dir = try self.tmp.dir.openDir(io, folder, .{});
        defer dir.close(io);
        try test027WriteStep(io, dir, k, kind);
    }

    fn writeAll(self: *Test027, d: Test027Data) !void {
        for (d.steps) |k| try self.write(d.name, k, d.kind);
        if (d.kind != .pvd) return;
        var buf: [1024]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        try w.writeAll("<VTKFile type=\"Collection\" version=\"0.1\"><Collection>\n");
        for (d.steps) |k| try w.print("<DataSet timestep=\"{d}\" file=\"step_{d}.vtk\"/>\n", .{ @as(f64, @floatFromInt(k)) / 10.0, k });
        try w.writeAll("</Collection></VTKFile>\n");
        var path_buf: [64]u8 = undefined;
        try self.tmp.dir.writeFile(std.testing.io, .{ .sub_path = try std.fmt.bufPrint(&path_buf, "{s}/all.pvd", .{d.name}), .data = w.buffered() });
    }

    fn pathAlloc(self: *Test027, d: Test027Data) ![]u8 {
        var root_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const root = root_buf[0..try self.tmp.dir.realPath(std.testing.io, &root_buf)];
        if (d.kind == .pvd) return std.fs.path.join(std.testing.allocator, &.{ root, d.name, "all.pvd" });
        if (!d.as_file) return std.fs.path.join(std.testing.allocator, &.{ root, d.name });
        var file_buf: [32]u8 = undefined;
        const file = try std.fmt.bufPrint(&file_buf, "step_{d}.vtk", .{d.steps[0]});
        return std.fs.path.join(std.testing.allocator, &.{ root, d.name, file });
    }

    fn addLayer(self: *Test027, d: Test027Data) !void {
        const path = try self.pathAlloc(d);
        defer std.testing.allocator.free(path);
        _ = try self.env.loader.addLayerFromPaths(&.{path}, &self.env.ctrl);
    }

    fn onStage(ptr: *anyopaque, stage: StudioWorkerStage) void {
        const self: *Test027 = @ptrCast(@alignCast(ptr));
        if (self.at != stage) return;
        self.at = null;
        self.act(self) catch |err| {
            self.act_error = err;
        };
    }

    /// One turn of `studioWorkerMain`. `false` when there is no request.
    fn work(self: *Test027) !bool {
        const req = self.env.ctrl.workerTryStart() orelse return false;
        const ctx = StudioWorkerCtx{
            .ctrl = &self.env.ctrl,
            .loader = &self.env.loader,
            .test_hook = .{ .ptr = self, .run = onStage },
        };
        studioWorkerRun(&ctx, req);
        studioWorkerMaybePrefetch(&ctx, req);
        if (self.act_error) |err| return err;
        return true;
    }

    /// `work`, with `act` at `stage`.
    fn workAct(self: *Test027, stage: StudioWorkerStage, act: Act) !void {
        self.at = stage;
        self.act = act;
        try std.testing.expect(try self.work());
        try std.testing.expectEqual(null, self.at);
    }

    /// The Studio loop's part of one result, up to the shape and time axis
    /// changes. `false` when there is no result.
    fn receive(self: *Test027) bool {
        const env = &self.env;
        var res = env.ctrl.takeRenderedResult() orelse return false;
        defer res.payload.deinit();
        var kept: [4]struct { kind: LayerPayloadKind = .none, shared: ?*shared_mesh.SharedMesh = null } = @splat(.{});
        if (self.fail_uploads) for (res.payload.entries, 0..) |*entry, i| {
            kept[i] = .{ .kind = entry.payload_kind, .shared = entry.shared };
            entry.payload_kind = .shared_full;
            entry.shared = null;
        };
        const got = receiveStudioResult(&env.ctx, env.gpa, &env.loader, &env.ctrl, &self.host, env.text(), &res.payload, res.req.epoch);
        if (self.fail_uploads) for (res.payload.entries, 0..) |*entry, i| {
            entry.payload_kind = kept[i].kind;
            entry.shared = kept[i].shared;
        };
        self.uploads += got.uploads;
        if (got.requested) self.requested += 1;

        var shape_sync: StudioShapeSync = .{};
        var axis: ?u32 = null;
        {
            env.loader.mutex.lockUncancelable(env.io);
            defer env.loader.mutex.unlock(env.io);
            self.catalog.refreshLocked(&env.loader, true);
            shape_sync = studioShapeAndStepSyncLocked(&env.loader, &env.ctrl, &self.catalog);
            const scanned = env.loader.scan_done;
            env.loader.scan_done = false;
            if (scanned) {
                env.loader.scan_quiet = false;
                if (env.loader.pending_time_var) |spec| {
                    env.loader.pending_time_var = null;
                    if (env.loader.timeAxisSpecIndexLocked(spec)) |id| {
                        env.loader.chooseTimeAxisLocked(id);
                        axis = id;
                    }
                }
            }
            if (axis == null) {
                if (studioShownTimeAxisIdLocked(&env.loader)) |id| {
                    if (id != env.ctrl.latestParams().time_axis_id) axis = id;
                }
            }
        }
        applyStudioShapeSync(&env.ctrl, shape_sync);
        if (axis) |id| _ = env.ctrl.setTimeAxis(id);
        return true;
    }

    fn receiveAct(self: *Test027) !void {
        try std.testing.expect(self.receive());
    }

    /// Works and receives until nothing is left to do.
    fn settle(self: *Test027) !void {
        for (0..50) |_| {
            const worked = try self.work();
            const received = self.receive();
            if (worked or received) continue;
            return std.testing.expectEqual(@as(u32, 0), self.env.ctx.validationErrorCount());
        }
        return error.TestNeverSettles;
    }

    fn do(self: *Test027, act: studio_overlay.UiAction) !void {
        try testT087Act(&self.env, &self.host, act);
    }

    /// Moves to `step` and waits.
    fn show(self: *Test027, step: u32) !void {
        try self.do(.{ .set_step = step });
        try self.settle();
    }

    fn reload(self: *Test027) !void {
        const res = try reloadFolderLayers(&self.env.loader, &self.env.ctrl, .closed);
        try std.testing.expect(res.?.replaced > 0);
    }

    fn layer(self: *Test027, index: usize) *layer_manager.Layer {
        return &self.env.loader.layers.layers.items[index];
    }

    fn chooseTimeAxis(self: *Test027, name: []const u8) !void {
        const id = blk: {
            self.env.loader.mutex.lockUncancelable(self.env.io);
            defer self.env.loader.mutex.unlock(self.env.io);
            break :blk self.env.loader.timeAxisCandidateIndexLocked(name) orelse return error.TestNoSuchTimeAxis;
        };
        try self.do(.{ .set_time_axis = id });
    }

    fn info(self: *Test027, index: usize) LayerInfo {
        const l = self.layer(index);
        return .{ .stats = l.stats, .raw_bbox = l.raw_bbox, .pre_start_hidden = l.pre_start_hidden };
    }

    fn note(self: *Test027) void {
        for (&self.noted, 0..) |*n, i| n.* = self.info(i);
    }

    fn expectAsNoted(self: *Test027) !void {
        for (self.noted, 0..) |n, i| try std.testing.expectEqual(n, self.info(i));
    }

    fn workDone(self: *Test027) Work {
        const lru = self.env.loader.lruCacheLocked();
        return .{
            .epoch = self.env.ctrl.debugState().latest_req.epoch,
            .parses = lru.parse_count,
            .hits = lru.hit_count,
            .uploads = self.uploads,
        };
    }

    /// The work since `before`.
    fn workSince(self: *Test027, before: Work) Work {
        const now = self.workDone();
        return .{
            .epoch = now.epoch - before.epoch,
            .parses = now.parses - before.parses,
            .hits = now.hits - before.hits,
            .uploads = now.uploads - before.uploads,
        };
    }

    /// The layer's slot is drawn, and both the GPU key and the upload record
    /// name `local_step`.
    fn expectDrawn(self: *Test027, index: usize, local_step: u32) !void {
        const l = self.layer(index);
        try std.testing.expect(self.env.ctx.layer_slots.items[index].visible);
        const key = self.env.loader.gpu_keys.get(l.id) orelse return error.TestNoGpuKey;
        try std.testing.expectEqual(local_step, key.local_step);
        try std.testing.expectEqual(@as(?u32, local_step), l.uploaded_step);
    }

    fn expectNotDrawn(self: *Test027, index: usize) !void {
        try std.testing.expect(!self.env.ctx.layer_slots.items[index].visible);
        try std.testing.expectEqual(null, self.env.loader.gpu_keys.get(self.layer(index).id));
    }

    /// The total the controller (the time slider) has, and whether it plays.
    fn expectTotal(self: *Test027, total: u32, playing: bool) !void {
        const snap = self.env.ctrl.playbackSnapshot();
        try std.testing.expectEqual(total, snap.total_steps);
        try std.testing.expectEqual(playing, snap.is_playing);
    }

    /// `expectTotal` now and after settling: no wrong total in between.
    fn expectTotalStays(self: *Test027, total: u32, playing: bool) !void {
        try self.expectTotal(total, playing);
        try self.settle();
        try self.expectTotal(total, playing);
    }

    /// Waits, and sets the time sync by `TimeValue`.
    fn startTimeSync(self: *Test027, kind: Test027Kind) !void {
        if (kind == .late_time) {
            try self.do(.scan_time_sources);
            try self.settle();
            try self.chooseTimeAxis("TimeValue");
            try self.settle();
        }
        try self.do(.{ .set_time_sync = .time_value });
        try self.settle();
    }

    /// The controller (the time slider) is at `step`, which is `time`.
    fn expectTime(self: *Test027, step: u32, time: f64) !void {
        try std.testing.expectEqual(step, self.env.ctrl.latestParams().step);
        try std.testing.expectEqual(@as(?f64, time), self.env.loader.layers.timelineTimeAt(step));
    }

    /// `expectTime` now and after settling: no wrong time in between.
    fn expectTimeStays(self: *Test027, step: u32, time: f64) !void {
        try self.expectTime(step, time);
        try self.settle();
        try self.expectTime(step, time);
    }

    fn hideTarget(self: *Test027) !void {
        try self.do(.{ .layer_toggle_visible = self.layer(self.target).id });
    }

    fn hideAndShowTarget(self: *Test027) !void {
        try self.hideTarget();
        try self.hideTarget();
    }

    /// A step button, the slider, a receipt, or nothing.
    fn randomAct(self: *Test027) !void {
        const rand = self.prng.random();
        switch (rand.uintLessThan(u32, 6)) {
            0 => try self.do(.{ .step_delta = 1 }),
            1 => try self.do(.{ .step_delta = -1 }),
            2 => try self.do(.{ .set_step = rand.uintLessThan(u32, 4) }),
            3, 4 => _ = self.receive(),
            else => {},
        }
    }
};

test "027 SC-006: steps played in order cost the same requests, parses, cache hits and uploads as before" {
    const one = [_]Test027Data{.{ .name = "a", .steps = &.{ 0, 1, 2, 3 } }};
    const two = one ++ [_]Test027Data{.{ .name = "b", .steps = &.{ 4, 5, 6 } }};
    // Values measured before `027`. The first lap fills the cache, the second reads it.
    const Case = struct { data: []const Test027Data, laps: [2]Test027.Work };
    for ([_]Case{
        .{ .data = &one, .laps = .{
            .{ .epoch = 4, .parses = 3, .hits = 3, .uploads = 4 },
            .{ .epoch = 4, .parses = 0, .hits = 4, .uploads = 4 },
        } },
        .{ .data = &two, .laps = .{
            .{ .epoch = 4, .parses = 5, .hits = 5, .uploads = 7 },
            .{ .epoch = 4, .parses = 0, .hits = 7, .uploads = 7 },
        } },
    }) |case| {
        var t: Test027 = undefined;
        try t.init(case.data);
        defer t.deinit();
        t.env.ctrl.setPlaying(true);
        for (case.laps) |lap| {
            const before = t.workDone();
            for ([_]u32{ 1, 2, 3, 0 }) |step| {
                try t.show(step);
                try t.expectDrawn(0, step);
            }
            try std.testing.expectEqual(lap, t.workSince(before));
        }
    }
}

test "027 US1-1/US1-2/US1-3: a layer hidden while the worker loads is not drawn, and comes back" {
    // Without a named time axis, hiding issues no request (US1-3).
    for ([_]Test027Kind{ .timed, .plain }) |kind| {
        for ([_]usize{ 1, 0 }) |target| {
            var t: Test027 = undefined;
            try t.init(&.{ .{ .name = "a", .steps = &.{ 1, 2, 3 }, .kind = kind }, .{ .name = "b", .steps = &.{ 4, 5, 6 }, .kind = kind } });
            defer t.deinit();
            try t.show(1);
            t.target = target;
            _ = t.env.ctrl.userUpdateViewportParams(t.env.ctrl.latestParams());
            try t.workAct(.parsed, Test027.hideTarget);
            try t.settle();
            try t.expectNotDrawn(target);
            try t.expectDrawn(1 - target, 1);

            try t.hideTarget();
            try t.settle();
            try t.expectDrawn(0, 1);
            try t.expectDrawn(1, 1);
        }
    }
}

test "027 US1: a layer hidden and shown again while the worker loads is drawn" {
    var t: Test027 = undefined;
    try t.init(&.{ .{ .name = "a", .steps = &.{ 1, 2, 3 } }, .{ .name = "b", .steps = &.{ 4, 5, 6 } } });
    defer t.deinit();
    try t.show(1);
    t.target = 1;
    _ = t.env.ctrl.userUpdateViewportParams(t.env.ctrl.latestParams());
    try t.workAct(.parsed, Test027.hideAndShowTarget);
    try t.settle();
    try t.expectDrawn(0, 1);
    try t.expectDrawn(1, 1);
}

test "027 US1-4: a failed upload while the worker loads neither crashes nor leaves another step" {
    var t: Test027 = undefined;
    try t.init(&.{.{ .name = "a", .steps = &.{ 1, 2, 3 } }});
    defer t.deinit();
    _ = t.env.ctrl.setStep(1);
    try std.testing.expect(try t.work());
    _ = t.env.ctrl.setStep(0);
    t.fail_uploads = true;
    try t.workAct(.parsed, Test027.receiveAct);
    t.fail_uploads = false;
    try std.testing.expect(t.env.toast_len > 0);
    try t.settle();
    try t.expectDrawn(0, 0);

    // Uploads that keep failing do not issue requests over and over.
    _ = t.env.ctrl.setStep(2);
    const before = t.workDone();
    t.fail_uploads = true;
    try t.settle();
    t.fail_uploads = false;
    try std.testing.expectEqual(@as(u64, 0), t.workSince(before).epoch);
}

test "027 US2-1/US2-4: an old result received while the worker loads the step before it" {
    var t: Test027 = undefined;
    try t.init(&.{.{ .name = "a", .steps = &.{ 1, 2, 3 } }});
    defer t.deinit();
    _ = t.env.ctrl.setStep(1);
    try std.testing.expect(try t.work());
    _ = t.env.ctrl.setStep(0);
    try t.workAct(.parsed, Test027.receiveAct);
    const before = t.workDone();
    try t.settle();
    try t.expectDrawn(0, 0);
    const extra = t.workSince(before);
    try std.testing.expect(extra.epoch <= 1);
    try std.testing.expect(extra.uploads <= 1);
    try std.testing.expectEqual(@as(u64, 0), extra.parses);
}

/// Steps 0 -> 1 -> 0 with a slice, where the result of step 1 arrives after
/// the pass for step 0 has found step 0 on the GPU. Leaves that pass's result.
fn test027SliceBack(t: *Test027) !void {
    try t.show(0);
    _ = t.env.ctrl.updateSlice(.{ .enabled = true, .axis = .y, .normalized_pos = 0.5 });
    try t.settle();
    _ = t.env.ctrl.setStep(1);
    try std.testing.expect(try t.work());
    _ = t.env.ctrl.setStep(0);
    try t.workAct(.locked, Test027.receiveAct);
}

test "027 US2-2/US2-4: with a slice, the layer that shows another step is requested again once" {
    var t: Test027 = undefined;
    // Layer 1 has one step, so it always shows the right one.
    try t.init(&.{ .{ .name = "a", .steps = &.{ 1, 2, 3 } }, .{ .name = "b", .steps = &.{4} } });
    defer t.deinit();

    try test027SliceBack(&t);
    var before = t.workDone();
    const requested = t.requested;
    try t.settle();
    try t.expectDrawn(0, 0);
    try t.expectDrawn(1, 0);
    const extra = t.workSince(before);
    try std.testing.expectEqual(@as(u64, 1), extra.epoch);
    try std.testing.expectEqual(@as(u64, 1), extra.uploads);
    try std.testing.expectEqual(@as(u64, 0), extra.parses);
    try std.testing.expectEqual(requested + 1, t.requested);

    // A newer request already loads what it needs.
    try test027SliceBack(&t);
    _ = t.env.ctrl.setStep(2);
    before = t.workDone();
    try std.testing.expect(t.receive());
    try std.testing.expectEqual(@as(u64, 0), t.workSince(before).epoch);
    try t.settle();
    try t.expectDrawn(0, 2);
}

test "027 US2-2/US1-4: with a slice, a layer whose old result failed to upload is requested again once" {
    var t: Test027 = undefined;
    try t.init(&.{.{ .name = "a", .steps = &.{ 1, 2, 3 } }});
    defer t.deinit();
    // `test027SliceBack`, but the result of step 1 fails to upload.
    _ = t.env.ctrl.updateSlice(.{ .enabled = true, .axis = .y, .normalized_pos = 0.5 });
    try t.settle();
    _ = t.env.ctrl.setStep(1);
    try std.testing.expect(try t.work());
    _ = t.env.ctrl.setStep(0);
    t.fail_uploads = true;
    try t.workAct(.locked, Test027.receiveAct);
    t.fail_uploads = false;
    try std.testing.expectEqual(null, t.env.loader.gpu_keys.get(t.layer(0).id));
    const requested = t.requested;
    try t.settle();
    try t.expectDrawn(0, 0);
    try std.testing.expectEqual(requested + 1, t.requested);
}

test "027 US2-3: every visible layer shows the chosen step after going back and forth" {
    var t: Test027 = undefined;
    try t.init(&.{ .{ .name = "a", .steps = &.{ 1, 2, 3, 4 } }, .{ .name = "b", .steps = &.{ 5, 6 } } });
    defer t.deinit();
    t.env.ctrl.setPlaying(true);
    for (0..60) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        _ = t.env.ctrl.updateSlice(.{ .enabled = round % 2 == 1, .axis = .y, .normalized_pos = 0.5 });
        for (0..12) |_| {
            try t.randomAct();
            const rand = t.prng.random();
            t.at = switch (rand.uintLessThan(u32, 3)) {
                0 => .parsed,
                1 => .locked,
                else => null,
            };
            t.act = Test027.randomAct;
            _ = try t.work();
            t.at = null;
        }
        try t.settle();
        const step = t.env.ctrl.latestParams().step;
        try t.expectDrawn(0, step);
        try t.expectDrawn(1, @min(step, 1));
        for (0..2) |i| try std.testing.expectEqual(t.layer(i).uploaded_step.?, t.layer(i).stats.local_step);
    }
}

test "027 US3-1: a pass whose request is old at lock 2 changes no layer information" {
    var t: Test027 = undefined;
    try t.init(&.{ .{ .name = "a", .steps = &.{ 1, 2, 3 } }, .{ .name = "b", .steps = &.{ 4, 5, 6 } } });
    defer t.deinit();
    t.env.loader.pending_auto_space_x = true;
    _ = t.env.ctrl.setStep(1);
    try t.workAct(.parsed, struct {
        fn act(q: *Test027) !void {
            _ = q.env.ctrl.setStep(2);
            q.note();
        }
    }.act);
    try std.testing.expect(!t.receive());
    try t.expectAsNoted();
    try std.testing.expect(t.env.loader.pending_auto_space_x);

    // The meshes it had parsed are kept.
    try t.settle();
    const before = t.workDone();
    try t.show(1);
    try std.testing.expectEqual(@as(u64, 0), t.workSince(before).parses);
}

test "027 US3-2: a layer reloaded during the pass leaves the layers before it as they were" {
    var t: Test027 = undefined;
    // Only layer 1 was opened from a folder, so only its generation changes.
    try t.init(&.{ .{ .name = "a", .steps = &.{1}, .kind = .scalar, .as_file = true }, .{ .name = "b", .steps = &.{ 4, 5, 6 } } });
    defer t.deinit();
    t.env.loader.pending_auto_space_x = true;
    // Layer 0 has one step: loading it again gives the pass a range to write.
    t.layer(0).raw_bbox = .empty;
    _ = t.env.loader.gpu_keys.remove(t.layer(0).id);
    _ = t.env.ctrl.setStep(1);
    try t.workAct(.parsed, struct {
        fn act(q: *Test027) !void {
            try q.reload();
            q.note();
        }
    }.act);
    try std.testing.expect(!t.receive());
    try t.expectAsNoted();
    try std.testing.expect(t.env.loader.pending_auto_space_x);
    try t.settle();
    try std.testing.expect(t.layer(0).raw_bbox.isValid());
}

test "027 US3-3: a time sync switched during the pass leaves the layers as the new mode has them" {
    var t: Test027 = undefined;
    try t.init(&.{ .{ .name = "a", .steps = &.{ 0, 2, 4 }, .kind = .timed }, .{ .name = "b", .steps = &.{ 1, 3, 5, 7 }, .kind = .timed } });
    defer t.deinit();
    t.env.loader.pending_auto_space_x = true;
    _ = t.env.ctrl.setStep(1);
    try t.workAct(.parsed, struct {
        fn act(q: *Test027) !void {
            try q.do(.{ .set_time_sync = .time_value });
            q.note();
        }
    }.act);
    try std.testing.expect(!t.receive());
    try t.expectAsNoted();
    try std.testing.expect(t.env.loader.pending_auto_space_x);
    // At the first time, `b` has not started yet.
    try t.settle();
    try t.show(0);
    try std.testing.expect(!t.layer(0).pre_start_hidden);
    try std.testing.expect(t.layer(1).pre_start_hidden);
}

test "027 US3-3: the time sync switch makes the running request old before it releases the lock" {
    var t: Test027 = undefined;
    try t.init(&.{test027_a});
    defer t.deinit();
    const running = t.env.ctrl.debugState().latest_req.epoch;
    try std.testing.expect(!t.env.ctrl.workerShouldAbort(running));
    t.env.loader.mutex.lockUncancelable(t.env.io);
    defer t.env.loader.mutex.unlock(t.env.io);
    t.env.loader.setTimeSyncLocked(&t.env.ctrl, .time_value);
    try std.testing.expect(t.env.ctrl.workerShouldAbort(running));
}

test "027 US3-6: a time axis choice and an added layer make the running request old before they release the lock" {
    var t: Test027 = undefined;
    try t.init(&.{test027_a});
    defer t.deinit();
    const loader = &t.env.loader;
    const ctrl = &t.env.ctrl;
    try t.write("b", 1, .timed);
    const path = try t.pathAlloc(test027_b);
    defer std.testing.allocator.free(path);
    var new_seq = try dataset_sequence.DatasetSequence.open(t.env.io, t.env.gpa, path);

    loader.mutex.lockUncancelable(t.env.io);
    defer loader.mutex.unlock(t.env.io);
    for (0..2) |i| {
        errdefer std.debug.print("operation {d}\n", .{i});
        const running = ctrl.debugState().latest_req.epoch;
        try std.testing.expect(!ctrl.workerShouldAbort(running));
        if (i == 0) {
            const index = loader.appendLayerLocked(ctrl, new_seq, "b", path) catch |err| {
                new_seq.deinit();
                return err;
            };
            try std.testing.expectEqual(@as(usize, 1), index);
        } else {
            loader.setTimeAxisLocked(ctrl, 0);
        }
        try std.testing.expect(ctrl.workerShouldAbort(running));
    }
}

test "027 US3-4: a pass that is not old writes the layer information" {
    var t: Test027 = undefined;
    try t.init(&.{ .{ .name = "a", .steps = &.{ 0, 2, 4 }, .kind = .timed }, .{ .name = "b", .steps = &.{ 1, 3, 5, 7 }, .kind = .timed } });
    defer t.deinit();
    try t.do(.{ .set_time_sync = .time_value });
    try t.show(0);
    try std.testing.expect(t.layer(1).pre_start_hidden);
    try std.testing.expect(t.layer(1).stats.step_time_missing);

    t.env.loader.pending_auto_space_x = true;
    try t.show(3); // time 0.3: step 1 of both
    try std.testing.expect(!t.layer(1).pre_start_hidden);
    for ([_]f32{ 20.0, 30.0 }, 0..) |x, i| {
        try std.testing.expectEqual(@as(u32, 1), t.layer(i).stats.local_step);
        try std.testing.expectEqual(x, t.layer(i).raw_bbox.min[0]);
    }
    try std.testing.expect(!t.env.loader.pending_auto_space_x);
    try std.testing.expect(t.layer(1).appearance.offset[0] != 0.0);
}

test "027 US3-5: statistics and ranges are those of the drawn step after a quick step back" {
    var t: Test027 = undefined;
    try t.init(&.{.{ .name = "a", .steps = &.{ 0, 1, 2 }, .kind = .scalar }});
    defer t.deinit();
    const before = t.workDone();
    _ = t.env.ctrl.setStep(1);
    try t.workAct(.locked, struct {
        fn act(q: *Test027) !void {
            _ = q.env.ctrl.setStep(0);
        }
    }.act);
    try t.settle();
    try t.expectDrawn(0, 0);
    try std.testing.expectEqual(@as(u32, 0), t.layer(0).stats.local_step);
    try std.testing.expectEqual(@as(f32, 100.0), t.layer(0).stats.scalar_max);
    try std.testing.expectEqual(@as(f32, 50.0), t.layer(0).stats.scalar_mean);
    try std.testing.expectEqual(@as(f32, 0.0), t.layer(0).raw_bbox.min[0]);
    const shared = t.env.loader.layers.unifiedVisibleScalarRange().?;
    try std.testing.expectEqual(@as(f32, 0.0), shared.min);
    try std.testing.expectEqual(@as(f32, 100.0), shared.max);
    // Two requests of the user and step 1 parsed: the GPU still holds step 0.
    const extra = t.workSince(before);
    try std.testing.expectEqual(@as(u64, 2), extra.epoch);
    try std.testing.expectEqual(@as(u64, 1), extra.parses);
    try std.testing.expectEqual(@as(u64, 0), extra.uploads);
}

const test027_a: Test027Data = .{ .name = "a", .steps = &.{ 0, 2, 4 }, .kind = .timed };
const test027_b: Test027Data = .{ .name = "b", .steps = &.{ 1, 3, 5, 7 }, .kind = .timed };

test "027 US4-1/US4-2/US4-4: with time sync, the total follows the layers at once" {
    var t: Test027 = undefined;
    try t.init(&.{ test027_a, test027_b });
    defer t.deinit();
    try t.do(.{ .set_time_sync = .time_value });
    try t.settle();
    try t.expectTotal(7, false);

    for ([_]usize{ 1, 0 }, [_]u32{ 3, 4 }) |target, without| {
        errdefer std.debug.print("layer {d}\n", .{target});
        t.target = target;
        t.env.ctrl.setPlaying(true);
        try t.hideTarget();
        try t.expectTotalStays(without, true);
        try t.hideTarget();
        try t.expectTotalStays(7, true);
        // Layer 0 is the primary dataset: removing it stops playback, and so
        // does putting a layer back.
        try t.do(.{ .layer_remove = t.layer(target).id });
        try t.expectTotalStays(without, target != 0);
        t.env.ctrl.setPlaying(true);
        try t.do(.undo_layer_change);
        try t.expectTotalStays(7, false);
    }

    // Removed for good (no memory for Undo).
    try t.env.loader.removeLayerAt(1, &t.env.ctrl, .{}, null);
    try t.expectTotalStays(3, false);
}

test "027 US4: with a time axis in one layer only, the total does not change after the operation" {
    const plain_a: Test027Data = .{ .name = "a", .steps = &.{ 0, 2, 4 } };
    const plain_b: Test027Data = .{ .name = "b", .steps = &.{ 1, 3, 5, 7 } };
    for ([_][2]Test027Data{ .{ test027_a, plain_b }, .{ plain_a, test027_b } }) |data| {
        var t: Test027 = undefined;
        try t.init(&data);
        defer t.deinit();
        try t.do(.{ .set_time_sync = .time_value });
        try t.settle();
        for ([_]usize{ 1, 0 }) |target| {
            t.target = target;
            for (0..4) |op| {
                errdefer std.debug.print("layer {d}, operation {d}\n", .{ target, op });
                switch (op) {
                    0, 1 => try t.hideTarget(),
                    2 => try t.do(.{ .layer_remove = t.layer(target).id }),
                    else => try t.do(.undo_layer_change),
                }
                const total = t.env.ctrl.playbackSnapshot().total_steps;
                try t.settle();
                try t.expectTotal(total, false);
                try std.testing.expectEqual(t.env.loader.layers.globalTotalSteps(), total);
            }
        }
    }
}

test "027 US4/US6-3: hiding every layer and showing them again keeps the step, its time and the total" {
    var t: Test027 = undefined;
    try t.init(&.{ test027_a, test027_b });
    defer t.deinit();
    try t.startTimeSync(.timed);
    try t.show(6);
    try t.expectTime(6, 0.7);
    // Without `a`: 0.7 of `b`. Nothing visible: no times, the step stays. `a`
    // alone: its nearest time, 0.4.
    for ([_]usize{ 0, 1, 0, 1 }, [_]u32{ 3, 3, 2, 6 }) |target, step| {
        t.target = target;
        try t.hideTarget();
        try t.settle();
        try std.testing.expectEqual(step, t.env.ctrl.latestParams().step);
    }
    try t.expectTime(6, 0.7);
    try t.expectTotal(7, false);
    try t.expectDrawn(0, 2); // time 0.4
    try t.expectDrawn(1, 3); // time 0.7
}

test "027 US4-3: with time sync, a reload shows the total of the new files" {
    // Times in the file heads: at once.
    {
        var t: Test027 = undefined;
        try t.init(&.{ test027_a, test027_b });
        defer t.deinit();
        try t.do(.{ .set_time_sync = .time_value });
        try t.settle();
        t.env.ctrl.setPlaying(true);
        try t.write("b", 9, .timed);
        try t.reload();
        try t.expectTotalStays(8, true);
    }
    // Times only the whole scan finds: the old total until it is done. Layer 0
    // is reloaded too, or it is a file and only layer 1 is.
    const Case = struct { a: Test027Data, total: u32 };
    for ([_]Case{
        .{ .a = .{ .name = "a", .steps = &.{ 0, 2, 4 }, .kind = .late_time }, .total = 7 },
        .{ .a = .{ .name = "a", .steps = &.{0}, .kind = .late_time, .as_file = true }, .total = 5 },
    }) |case| {
        errdefer std.debug.print("total {d}\n", .{case.total});
        var t: Test027 = undefined;
        try t.init(&.{ case.a, .{ .name = "b", .steps = &.{ 1, 3, 5, 7 }, .kind = .late_time } });
        defer t.deinit();
        for (0..2) |i| try std.testing.expectEqual(null, t.layer(i).seq.findTimeAxis("TimeValue"));
        try t.do(.scan_time_sources);
        try t.settle();
        try t.chooseTimeAxis("TimeValue");
        try t.settle();
        try t.do(.{ .set_time_sync = .time_value });
        try t.show(case.total - 1);
        try t.expectTotal(case.total, false);
        t.env.ctrl.setPlaying(true);
        try t.write("b", 9, .late_time);
        try t.reload();
        try t.expectTotal(case.total, true);
        try std.testing.expectEqual(case.total - 1, t.env.ctrl.latestParams().step);
        try t.settle();
        try t.expectTotal(case.total + 1, true);
        try std.testing.expectEqual(case.total - 1, t.env.ctrl.latestParams().step);
        for (0..2) |i| try std.testing.expect(!t.layer(i).time_axis_missing);
    }
}

test "027 US4-3: an operation before the scan keeps the old total and the step" {
    var t: Test027 = undefined;
    try t.init(&.{
        .{ .name = "a", .steps = &.{ 0, 2, 4 }, .kind = .late_time },
        .{ .name = "b", .steps = &.{ 1, 3, 5, 7 }, .kind = .late_time },
    });
    defer t.deinit();
    try t.do(.scan_time_sources);
    try t.settle();
    try t.chooseTimeAxis("TimeValue");
    try t.settle();
    try t.do(.{ .set_time_sync = .time_value });
    try t.show(6);
    t.env.ctrl.setPlaying(true);
    try t.write("b", 9, .late_time);
    try t.reload();
    for (0..2) |_| {
        try t.hideTarget();
        try t.expectTotal(7, true);
        try std.testing.expectEqual(@as(u32, 6), t.env.ctrl.latestParams().step);
    }
    try t.settle();
    try t.expectTotal(8, true);
    try std.testing.expectEqual(@as(u32, 6), t.env.ctrl.latestParams().step);

    // After the scan the operations count again.
    try t.hideTarget();
    try t.expectTotalStays(5, true);

    // Step sync does not wait for the scan.
    try t.reload();
    try t.do(.{ .set_time_sync = .step_index });
    try t.write("b", 11, .late_time);
    try t.reload();
    try t.expectTotalStays(6, false);
}

test "027 US4-6: with time sync, the total follows another time axis and an added layer" {
    var t: Test027 = undefined;
    try t.init(&.{ test027_a, test027_b });
    defer t.deinit();
    try t.do(.{ .set_time_sync = .time_value });
    try t.settle();
    t.env.ctrl.setPlaying(true);
    for ([_][]const u8{ dataset_sequence.sequence_index_name, "TimeValue" }, [_]u32{ 4, 7 }) |name, total| {
        try t.chooseTimeAxis(name);
        try t.settle();
        try t.expectTotal(total, true);
    }
    const added: Test027Data = .{ .name = "c", .steps = &.{ 8, 10 }, .kind = .timed };
    for (added.steps) |k| try t.write(added.name, k, added.kind);
    try t.addLayer(added);
    try t.expectTotalStays(9, false);
}

test "027 US4-5: with step sync, the totals and playback are as before" {
    var t: Test027 = undefined;
    try t.init(&.{ test027_a, test027_b });
    defer t.deinit();
    const Op = enum { hide, show, remove, undo, reload };
    // Values measured before `027`: the same right after the operation and settled.
    const Row = struct { target: usize, op: Op, total: u32, playing: bool };
    for ([_]Row{
        .{ .target = 1, .op = .hide, .total = 4, .playing = true },
        .{ .target = 1, .op = .show, .total = 4, .playing = true },
        .{ .target = 1, .op = .remove, .total = 3, .playing = false },
        .{ .target = 1, .op = .undo, .total = 4, .playing = false },
        .{ .target = 0, .op = .hide, .total = 4, .playing = true },
        .{ .target = 0, .op = .show, .total = 4, .playing = true },
        .{ .target = 0, .op = .remove, .total = 4, .playing = false },
        .{ .target = 0, .op = .undo, .total = 4, .playing = false },
        .{ .target = 1, .op = .reload, .total = 5, .playing = true },
    }) |row| {
        errdefer std.debug.print("layer {d}, {s}\n", .{ row.target, @tagName(row.op) });
        t.target = row.target;
        t.env.ctrl.setPlaying(true);
        switch (row.op) {
            .hide, .show => try t.hideTarget(),
            .remove => try t.do(.{ .layer_remove = t.layer(row.target).id }),
            .undo => try t.do(.undo_layer_change),
            .reload => {
                try t.write("b", 9, .timed);
                try t.reload();
            },
        }
        try t.expectTotalStays(row.total, row.playing);
    }
}

test "027 US4-5: with step sync, reloading only a later layer asks for no scan" {
    var t: Test027 = undefined;
    try t.init(&.{ .{ .name = "a", .steps = &.{0}, .kind = .timed, .as_file = true }, test027_b });
    defer t.deinit();
    try t.do(.scan_time_sources);
    try t.settle();
    try t.chooseTimeAxis("TimeValue");
    try t.settle();
    try t.write("b", 9, .timed);
    try t.reload();
    try std.testing.expect(!t.env.loader.scan_requested);
    try t.expectTotalStays(5, false);
    try std.testing.expect(!t.layer(1).time_axis_missing);
}

test "027 US4-7: with step sync, a reload finds again the time that only a whole scan gives" {
    var t: Test027 = undefined;
    try t.init(&.{
        .{ .name = "a", .steps = &.{0}, .kind = .late_time, .as_file = true },
        .{ .name = "b", .steps = &.{ 1, 3, 5, 7 }, .kind = .late_time },
    });
    defer t.deinit();
    try t.do(.scan_time_sources);
    try t.settle();
    try t.chooseTimeAxis("TimeValue");
    try t.show(2);
    try std.testing.expect(!t.layer(1).stats.step_time_missing);
    t.env.ctrl.setPlaying(true);
    try t.write("b", 9, .late_time);
    try t.reload();
    try t.expectTotalStays(5, true);
    try std.testing.expect(!t.layer(1).time_axis_missing);
    try std.testing.expect(!t.layer(1).stats.step_time_missing);
    try std.testing.expectEqual(@as(u32, 2), t.env.ctrl.latestParams().step);
    try std.testing.expectEqual(@as(f64, 0.5), t.layer(1).stats.step_time);
}

test "027 US4-7: the time is found again after layer 0 was removed or put back" {
    const Case = struct { sync: layer_manager.TimeSyncMode, waiting: bool };
    for ([_]Case{
        .{ .sync = .step_index, .waiting = false },
        .{ .sync = .time_value, .waiting = false },
        .{ .sync = .step_index, .waiting = true },
        .{ .sync = .time_value, .waiting = true },
    }) |case| {
        errdefer std.debug.print("{s}, waiting {}\n", .{ @tagName(case.sync), case.waiting });
        var t: Test027 = undefined;
        try t.init(&.{
            .{ .name = "a", .steps = &.{0}, .kind = .late_time, .as_file = true },
            .{ .name = "b", .steps = &.{ 1, 3, 5, 7 }, .kind = .late_time },
        });
        defer t.deinit();
        try t.startTimeSync(.late_time);
        if (case.sync == .step_index) try t.do(.{ .set_time_sync = .step_index });
        // Time 0.5.
        try t.show(if (case.sync == .time_value) 3 else 2);
        if (!case.waiting) {
            try t.do(.{ .layer_remove = t.layer(0).id });
            try t.settle();
            try t.do(.undo_layer_change);
            try t.settle();
        }
        try t.write("b", 2, .late_time);
        try t.reload();
        if (case.waiting) {
            // Before the worker scans: `b` alone, and the scan still comes.
            const total = t.env.ctrl.playbackSnapshot().total_steps;
            try t.do(.{ .layer_remove = t.layer(0).id });
            if (case.sync == .time_value) try t.expectTotal(total, false);
        }
        try t.settle();
        const b = t.layer(if (case.waiting) 0 else 1);
        try std.testing.expect(!b.time_axis_missing);
        try std.testing.expectEqual(@as(f64, 0.5), b.stats.step_time);
        try t.expectTotal(if (case.waiting or case.sync == .step_index) 5 else 6, false);
    }
}

test "027 US4-7: a layer put back after the scan it needed is scanned" {
    for ([_]layer_manager.TimeSyncMode{ .step_index, .time_value }) |sync| for ([_]usize{ 0, 1 }) |index| {
        errdefer std.debug.print("{s}, layer {d}\n", .{ @tagName(sync), index });
        const file: Test027Data = .{ .name = "a", .steps = &.{0}, .kind = .late_time, .as_file = true };
        const folder: Test027Data = .{ .name = "b", .steps = &.{ 1, 3, 5, 7 }, .kind = .late_time };
        var t: Test027 = undefined;
        try t.init(if (index == 0) &.{ folder, file } else &.{ file, folder });
        defer t.deinit();
        try t.startTimeSync(.late_time);
        if (sync == .step_index) try t.do(.{ .set_time_sync = .step_index });
        // Time 0.5.
        try t.show(if (sync == .time_value) 3 else 2);
        try t.reload();
        try t.do(.{ .layer_remove = t.layer(index).id });
        try t.settle();
        try t.do(.undo_layer_change);
        try t.settle();
        try std.testing.expect(!t.layer(index).time_axis_missing);
        if (sync == .time_value) try t.expectTime(3, 0.5);
    };
}

test "027 US4-7: without a search for times, a reload that loses them asks for no scan" {
    var t: Test027 = undefined;
    try t.init(&.{ .{ .name = "a", .steps = &.{0}, .kind = .timed, .as_file = true }, test027_b });
    defer t.deinit();
    for (test027_b.steps) |k| try t.write("b", k, .plain);
    try t.reload();
    try std.testing.expect(!t.env.loader.scan_requested);
    try t.settle();
    try std.testing.expect(t.layer(1).time_axis_missing);
}

test "027 US6-1: with time sync, a reload keeps the time shown" {
    for ([_]Test027Kind{ .timed, .late_time }) |kind| {
        errdefer std.debug.print("{s}\n", .{@tagName(kind)});
        var t: Test027 = undefined;
        try t.init(&.{ .{ .name = "a", .steps = &.{ 0, 5, 8 }, .kind = kind }, .{ .name = "b", .steps = &.{ 1, 6, 9 }, .kind = kind } });
        defer t.deinit();
        try t.startTimeSync(kind);
        // The same files. The local step of the file shown is 0.
        try t.show(1);
        try t.reload();
        try t.settle();
        try t.expectTime(1, 0.1);
        // A new file before the time shown.
        try t.show(3);
        try t.expectTime(3, 0.6);
        try t.write("a", 2, kind);
        try t.reload();
        // Only the scan finds the times: the step stays until it is done.
        if (kind == .late_time) try std.testing.expectEqual(@as(u32, 3), t.env.ctrl.latestParams().step) else try t.expectTime(4, 0.6);
        try t.settle();
        try t.expectTime(4, 0.6);
        // The file shown is gone: the nearest time.
        try t.tmp.dir.deleteFile(std.testing.io, "b/step_6.vtk");
        try t.reload();
        try t.settle();
        try t.expectTime(3, 0.5);
    }
}

test "027 US6-2/US6-3: with time sync, hiding or removing a layer keeps the nearest time, and it comes back" {
    const Op = enum { hide, remove };
    // `a` has 0, 0.4, 0.8 and `b` 0.1, 0.3, 0.7: the step before, and the step
    // and time without `target`.
    const Case = struct { target: usize, before: u32, time: f64, without: u32, nearest: f64 };
    for ([_]Case{
        .{ .target = 0, .before = 1, .time = 0.1, .without = 0, .nearest = 0.1 },
        .{ .target = 0, .before = 0, .time = 0.0, .without = 0, .nearest = 0.1 },
        .{ .target = 0, .before = 3, .time = 0.4, .without = 1, .nearest = 0.3 },
        .{ .target = 1, .before = 1, .time = 0.1, .without = 0, .nearest = 0.0 },
        .{ .target = 1, .before = 2, .time = 0.3, .without = 1, .nearest = 0.4 },
        .{ .target = 1, .before = 3, .time = 0.4, .without = 1, .nearest = 0.4 },
    }) |case| for ([_]Op{ .hide, .remove }) |op| {
        errdefer std.debug.print("{s} layer {d} at step {d}\n", .{ @tagName(op), case.target, case.before });
        var t: Test027 = undefined;
        try t.init(&.{ .{ .name = "a", .steps = &.{ 0, 4, 8 }, .kind = .timed }, .{ .name = "b", .steps = &.{ 1, 3, 7 }, .kind = .timed } });
        defer t.deinit();
        try t.startTimeSync(.timed);
        try t.show(case.before);
        try t.expectTimeStays(case.before, case.time);
        t.target = case.target;
        switch (op) {
            .hide => try t.hideTarget(),
            .remove => try t.do(.{ .layer_remove = t.layer(case.target).id }),
        }
        try t.expectTimeStays(case.without, case.nearest);
        switch (op) {
            .hide => try t.hideTarget(),
            .remove => try t.do(.undo_layer_change),
        }
        try t.expectTimeStays(case.before, case.time);
        for (0..2) |i| {
            const l = t.layer(i);
            if (!l.pre_start_hidden) try t.expectDrawn(i, t.env.loader.layers.localStep(i, case.before));
        }
    };
}

test "027 US6-3: a step the user chose after a layer was hidden is kept instead" {
    var t: Test027 = undefined;
    try t.init(&.{ .{ .name = "a", .steps = &.{ 0, 4 }, .kind = .timed }, .{ .name = "b", .steps = &.{1}, .kind = .timed } });
    defer t.deinit();
    try t.startTimeSync(.timed);
    try t.show(1);
    t.target = 1;
    try t.hideTarget();
    try t.expectTimeStays(0, 0.0);
    // Away and back to the same step: 0 is now the user's choice, also when no
    // result came in between.
    try t.show(1);
    try t.show(0);
    try t.hideTarget();
    try t.expectTimeStays(0, 0.0);
    try t.show(1);
    try t.hideTarget();
    try t.expectTimeStays(0, 0.0);
    for ([_]i32{ 1, -1 }) |delta| try t.do(.{ .step_delta = delta });
    try t.hideTarget();
    try t.expectTimeStays(0, 0.0);
    // A move that goes nowhere is no choice.
    try t.show(1);
    try t.hideTarget();
    try t.do(.{ .step_delta = -1 });
    try t.hideTarget();
    try t.expectTimeStays(1, 0.1);
}

test "027 US6-3: the only layer removed and put back shows its time again" {
    var t: Test027 = undefined;
    try t.init(&.{test027_b});
    defer t.deinit();
    try t.startTimeSync(.timed);
    try t.show(2);
    try t.do(.{ .layer_remove = t.layer(0).id });
    _ = try t.work();
    try std.testing.expectEqual(@as(u32, 0), t.env.ctrl.latestParams().step);
    try t.do(.undo_layer_change);
    try t.expectTimeStays(2, 0.5);

    // Other data opened instead: nothing of the removed layer is left.
    try t.do(.{ .layer_remove = t.layer(0).id });
    _ = try t.work();
    for ([_]u32{ 0, 5 }) |k| try t.write("other", k, .timed);
    const path = try t.pathAlloc(.{ .name = "other", .steps = &.{}, .kind = .timed });
    defer std.testing.allocator.free(path);
    try t.env.loader.loadDatasetPath(path, &t.env.ctrl, t.env.ctrl.debugState().latest_req.slice);
    try t.settle();
    try t.reload();
    try t.expectTimeStays(0, 0.0);
}

test "027 US6-4: with time sync, an added layer does not move the time shown" {
    var t: Test027 = undefined;
    try t.init(&.{.{ .name = "a", .steps = &.{ 2, 4 }, .kind = .timed }});
    defer t.deinit();
    try t.startTimeSync(.timed);
    try t.show(1);
    const added: Test027Data = .{ .name = "c", .steps = &.{ 0, 1, 3 }, .kind = .timed };
    for (added.steps) |k| try t.write(added.name, k, added.kind);
    try t.addLayer(added);
    try t.expectTotal(5, false);
    try t.expectTimeStays(4, 0.4);
}

test "027 US6-5: the step stays where there is no time to keep" {
    // Another time axis: its times mean something else.
    {
        var t: Test027 = undefined;
        try t.init(&.{ test027_a, test027_b });
        defer t.deinit();
        try t.startTimeSync(.timed);
        try t.show(2);
        try t.chooseTimeAxis(dataset_sequence.sequence_index_name);
        // Before the worker gives the layers the axis.
        t.target = 1;
        try t.hideTarget();
        try std.testing.expectEqual(@as(u32, 2), t.env.ctrl.latestParams().step);
        try t.settle();
        try std.testing.expectEqual(@as(u32, 2), t.env.ctrl.latestParams().step);
        try t.hideTarget();
        try t.settle();
        try std.testing.expectEqual(@as(u32, 2), t.env.ctrl.latestParams().step);
    }
    // From one named axis to another, before the worker gives it to the layers.
    {
        var t: Test027 = undefined;
        try t.init(&.{ .{ .name = "a", .steps = &.{ 0, 2, 4 }, .kind = .csv }, .{ .name = "b", .steps = &.{ 1, 3, 5, 7 }, .kind = .csv } });
        defer t.deinit();
        try t.do(.scan_time_sources);
        try t.settle();
        try t.chooseTimeAxis("t");
        try t.settle();
        try t.do(.{ .set_time_sync = .time_value });
        try t.show(2);
        try t.expectTime(2, 0.2);
        try t.chooseTimeAxis("u");
        t.target = 1;
        try t.hideTarget();
        try t.expectTimeStays(2, 40.0);
    }
    // The times are gone, and back without the file shown: by name both times.
    {
        var t: Test027 = undefined;
        try t.init(&.{.{ .name = "a", .steps = &.{ 1, 4, 9 }, .kind = .timed }});
        defer t.deinit();
        try t.startTimeSync(.timed);
        try t.show(1);
        for ([_]u32{ 1, 4, 9 }) |k| try t.write("a", k, .plain);
        try t.reload();
        try t.settle();
        try std.testing.expectEqual(@as(u32, 1), t.env.ctrl.latestParams().step);
        try t.tmp.dir.deleteFile(std.testing.io, "a/step_4.vtk");
        for ([_]u32{ 1, 5, 9 }) |k| try t.write("a", k, .timed);
        try t.reload();
        try t.expectTimeStays(0, 0.1);
    }
    // No times, or none any more: a reload keeps the file (`012` FR-021).
    for ([_]Test027Kind{ .plain, .timed }) |kind| {
        errdefer std.debug.print("{s}\n", .{@tagName(kind)});
        var t: Test027 = undefined;
        try t.init(&.{.{ .name = "a", .steps = &.{ 1, 2, 3 }, .kind = kind }});
        defer t.deinit();
        try t.startTimeSync(kind);
        try t.show(1);
        for (0..4) |k| try t.write("a", @intCast(k), .plain);
        try t.reload();
        try t.settle();
        try std.testing.expectEqual(@as(u32, 2), t.env.ctrl.latestParams().step);
    }
}

test "027 US6-6: the times of a PVD are kept without choosing its axis" {
    const Op = enum { hide, remove };
    // `a` has 0, 0.4, 0.8 and `b` 0.1, 0.3, 0.7, as in US6-2.
    for ([_]Op{ .hide, .remove }) |op| for ([_]usize{ 0, 1 }) |target| {
        errdefer std.debug.print("{s} layer {d}\n", .{ @tagName(op), target });
        var t: Test027 = undefined;
        try t.init(&.{ .{ .name = "a", .steps = &.{ 0, 4, 8 }, .kind = .pvd }, .{ .name = "b", .steps = &.{ 1, 3, 7 }, .kind = .pvd } });
        defer t.deinit();
        try std.testing.expectEqual(null, t.env.loader.shownTimeAxisName());
        try t.startTimeSync(.pvd);
        try t.show(3);
        try t.expectTimeStays(3, 0.4);
        t.target = target;
        switch (op) {
            .hide => try t.hideTarget(),
            .remove => try t.do(.{ .layer_remove = t.layer(target).id }),
        }
        try t.expectTimeStays(1, if (target == 0) 0.3 else 0.4);
        switch (op) {
            .hide => try t.hideTarget(),
            .remove => try t.do(.undo_layer_change),
        }
        try t.expectTimeStays(3, 0.4);
    };
    var t: Test027 = undefined;
    try t.init(&.{.{ .name = "a", .steps = &.{ 2, 4 }, .kind = .pvd }});
    defer t.deinit();
    try t.startTimeSync(.pvd);
    try t.show(1);
    const added: Test027Data = .{ .name = "c", .steps = &.{ 0, 1, 3 }, .kind = .pvd };
    try t.writeAll(added);
    try t.addLayer(added);
    try t.expectTimeStays(4, 0.4);
}

test "027 US7: without data the worker takes each request once and waits" {
    // Started without data, as the Studio does.
    {
        var loader = StudioLoader{ .io = std.testing.io, .gpa = std.testing.allocator };
        defer loader.deinit();
        var ctrl = StudioCtrl.init(std.testing.io, 1, StudioStepPayload.deinitFn);
        defer ctrl.deinit();
        _ = ctrl.resetDataset(1, .{});
        const ctx = StudioWorkerCtx{ .ctrl = &ctrl, .loader = &loader };
        studioWorkerRun(&ctx, ctrl.workerTryStart().?);
        try std.testing.expectEqual(null, ctrl.workerTryStart());
    }
    // The last layer removed, then an operation, then Undo.
    var t: Test027 = undefined;
    try t.init(&.{test027_b});
    defer t.deinit();
    try t.show(2);
    try t.do(.{ .layer_remove = t.layer(0).id });
    try std.testing.expect(try t.work());
    try std.testing.expect(!try t.work());
    try t.do(.{ .step_delta = 1 });
    try std.testing.expect(try t.work());
    try std.testing.expect(!try t.work());
    try t.do(.undo_layer_change);
    try t.settle();
    try std.testing.expectEqual(@as(?u32, 0), t.layer(0).uploaded_step);
}

test "027 US7: a waiting worker loads the data opened later" {
    var t: Test027 = undefined;
    try t.init(&.{test027_b});
    defer t.deinit();
    try t.do(.{ .layer_remove = t.layer(0).id });
    const ctx = StudioWorkerCtx{ .ctrl = &t.env.ctrl, .loader = &t.env.loader };
    const th = try std.Thread.spawn(.{}, studioWorkerMain, .{&ctx});
    defer th.join();
    defer t.env.ctrl.requestShutdown();
    t.env.ctrl.waitForQuiescence();
    const path = try t.pathAlloc(test027_b);
    defer std.testing.allocator.free(path);
    try t.env.loader.loadDatasetPath(path, &t.env.ctrl, .{});
    t.env.ctrl.waitForQuiescence();
    try std.testing.expect(t.receive());
    try std.testing.expectEqual(@as(?u32, 0), t.layer(0).uploaded_step);
}

/// Writes the PVD `name` with `n` steps of the times `start`, `start + 1`, ...
/// over the four files of the folder `m`. Returns its path.
fn test028WritePvd(t: *Test027, name: []const u8, n: u32, start: f64) ![]u8 {
    const gpa = std.testing.allocator;
    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    try aw.writer.writeAll("<VTKFile type=\"Collection\" version=\"0.1\"><Collection>\n");
    for (0..n) |k| try aw.writer.print("<DataSet timestep=\"{d}\" file=\"m/step_{d}.vtk\"/>\n", .{ start + @as(f64, @floatFromInt(k)), k % 4 });
    try aw.writer.writeAll("</Collection></VTKFile>\n");
    try t.tmp.dir.writeFile(std.testing.io, .{ .sub_path = name, .data = aw.written() });
    var root_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const root = root_buf[0..try t.tmp.dir.realPath(std.testing.io, &root_buf)];
    return std.fs.path.join(gpa, &.{ root, name });
}

/// `Test027.init` with the layers `a.pvd` (the times 0, 1, ...) and `b.pvd`
/// (`start_b`, `start_b + 1`, ...) of `n` steps each.
fn test028InitPvds(t: *Test027, n: u32, start_b: f64) !void {
    const gpa = std.testing.allocator;
    t.* = .{ .tmp = std.testing.tmpDir(.{}) };
    errdefer t.tmp.cleanup();
    for (0..4) |k| try t.write("m", @intCast(k), .plain);
    const a = try test028WritePvd(t, "a.pvd", n, 0.0);
    defer gpa.free(a);
    const b = try test028WritePvd(t, "b.pvd", n, start_b);
    defer gpa.free(b);
    try t.env.init(std.testing.io, gpa, &.{a});
    errdefer t.env.deinit();
    _ = try t.env.loader.addLayerFromPaths(&.{b}, &t.env.ctrl);
    try t.settle();
}

/// Makes layer `active` the active one, shows `step`, and expects the time
/// after 「=」 on the playback bar and after 「t=」 on the step line of the
/// left panel. The state is filled as the Studio loop fills it.
fn test028ExpectShown(t: *Test027, active: usize, step: u32, bar: []const u8, line: []const u8) !void {
    const ui_state = @import("ui").ui_state;
    errdefer std.debug.print("layer {d} active, step {d}\n", .{ active, step });
    try t.do(.{ .layer_set_active = t.layer(active).id });
    try t.show(step);
    const lm = &t.env.loader.layers;
    const pb = t.env.ctrl.playbackSnapshot();
    try std.testing.expectEqual(step, pb.current_step);
    var rows: StudioLayerRows = .{};
    rows.refresh(lm);
    const union_time = lm.timelineTimeAt(pb.current_step);
    const first = t.layer(0).stats;
    const hud = activeLayerHudFields(rows.view(), rows.count, .{
        .dataset_label = "",
        .vertex_count = first.vertex_count,
        .cell_count = first.cell_count,
        .step_time = union_time orelse first.step_time,
        .step_time_float32 = if (union_time != null) false else first.step_time_float32,
        .step_time_missing = if (union_time != null) false else first.step_time_missing,
    });
    var st = testUiState(1280, 720, .{}, 1.0);
    st.step_index = pb.current_step;
    st.total_steps = pb.total_steps;
    st.layers = rows.view();
    st.layer_count = rows.count;
    st.step_time = hud.step_time;
    st.step_time_float32 = hud.step_time_float32;
    st.step_time_missing = hud.step_time_missing;
    st.timeline_time = union_time;
    var buf: [96]u8 = undefined;
    try std.testing.expectEqualStrings(bar, ui_state.timelineValueText(&buf, st));
    // No step line with one layer.
    const shown = ui_state.activeLayerStepLine(&buf, st) orelse return std.testing.expectEqualStrings(line, "");
    try std.testing.expectEqualStrings(line, shown[std.mem.lastIndexOf(u8, shown, "t=").? + 2 ..]);
}

test "028 US5: with more than 4,096 times, going back to step sync keeps the step of the active layer (FR-010)" {
    var t: Test027 = undefined;
    // `a` ends at the time 2,099, and `b` runs from 1,500.5 to 3,599.5.
    try test028InitPvds(&t, 2100, 1500.5);
    defer t.deinit();
    try t.do(.{ .layer_set_active = t.layer(0).id });
    try t.startTimeSync(.pvd);
    try t.expectTotal(4200, false);
    try t.show(3500);
    try t.expectTimeStays(3500, 2900.5);
    try t.expectDrawn(0, 2099);
    try t.expectDrawn(1, 1400);

    try t.do(.{ .set_time_sync = .step_index });
    try t.settle();
    try std.testing.expectEqual(@as(u32, 2099), t.env.ctrl.latestParams().step);
    try t.expectTotal(2100, false);
    try t.expectDrawn(0, 2099);
    try t.expectDrawn(1, 2099);
}

test "028 US7-4/US7-5: with time sync, the playback bar shows the time of the timeline whichever layer is active (FR-016)" {
    const Case = struct { start_b: f64, bar: []const []const u8, a: []const []const u8, b: []const []const u8 };
    for ([_]Case{
        // `b` between the times of `a` (US7-4).
        .{
            .start_b = 0.5,
            .bar = &.{ "0", "0.5", "1", "1.5", "2", "2.5", "3", "3.5" },
            .a = &.{ "0", "0", "1", "1", "2", "2", "3", "3" },
            .b = &.{ "—", "0.5", "0.5", "1.5", "1.5", "2.5", "2.5", "3.5" },
        },
        // `b` starts late, at the time 2 of `a` (US7-5).
        .{
            .start_b = 2.0,
            .bar = &.{ "0", "1", "2", "3", "4", "5" },
            .a = &.{ "0", "1", "2", "3", "3", "3" },
            .b = &.{ "—", "—", "2", "3", "4", "5" },
        },
    }) |case| {
        var t: Test027 = undefined;
        try test028InitPvds(&t, 4, case.start_b);
        defer t.deinit();
        try t.startTimeSync(.pvd);
        try t.expectTotal(@intCast(case.bar.len), false);
        for (case.bar, case.a, case.b, 0..) |bar, a, b, step| {
            try test028ExpectShown(&t, 0, @intCast(step), bar, a);
            try test028ExpectShown(&t, 1, @intCast(step), bar, b);
        }
    }
}

test "028 US7: with time sync, the playback bar of a layer without the time axis shows the time of the timeline (FR-016)" {
    var t: Test027 = undefined;
    // `a` has the times 0.1, 0.2, 0.3 and `b` none.
    try t.init(&.{ .{ .name = "a", .steps = &.{ 1, 2, 3 }, .kind = .timed }, .{ .name = "b", .steps = &.{ 4, 5, 6, 7 } } });
    defer t.deinit();
    try t.startTimeSync(.timed);
    try t.expectTotal(3, false);
    for ([_][]const u8{ "0.1", "0.2", "0.3" }, 0..) |time, step| {
        try test028ExpectShown(&t, 0, @intCast(step), time, time);
        try test028ExpectShown(&t, 1, @intCast(step), time, "—");
    }
}

test "028 US7-6: with step sync, the playback bar shows the time of the active layer as before (FR-016)" {
    var t: Test027 = undefined;
    try test028InitPvds(&t, 4, 0.5);
    defer t.deinit();
    for ([_][]const u8{ "0", "1", "2", "3" }, [_][]const u8{ "0.5", "1.5", "2.5", "3.5" }, 0..) |a, b, step| {
        try test028ExpectShown(&t, 0, @intCast(step), a, a);
        try test028ExpectShown(&t, 1, @intCast(step), b, b);
    }
}

test "028 US7-6: with one layer, the playback bar shows a Float32 time as before (FR-016)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    for ([_]layer_manager.TimeSyncMode{ .step_index, .time_value }) |sync| {
        var t: Test027 = .{ .tmp = std.testing.tmpDir(.{}) };
        defer t.tmp.cleanup();
        try t.tmp.dir.createDirPath(io, "f");
        for ([_]f64{ 0.1, 0.3, 0.7 }, 0..) |time, k| {
            const xml = try dataset_sequence.test013TimeVtuAlloc(gpa, "Float32", time);
            defer gpa.free(xml);
            var name_buf: [32]u8 = undefined;
            try t.tmp.dir.writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&name_buf, "f/s_{d}.vtu", .{k}), .data = xml });
        }
        const path = try t.pathAlloc(.{ .name = "f", .steps = &.{} });
        defer gpa.free(path);
        try t.env.init(io, gpa, &.{path});
        defer t.env.deinit();
        defer t.host.dropUndo(gpa);
        try t.settle();
        try t.do(.scan_time_sources);
        try t.settle();
        try t.chooseTimeAxis("TimeValue");
        try t.do(.{ .set_time_sync = sync });
        try t.settle();
        for ([_][]const u8{ "0.1", "0.3", "0.7" }, 0..) |time, step| {
            try test028ExpectShown(&t, 0, @intCast(step), time, "");
            try std.testing.expect(t.layer(0).stats.step_time_float32);
        }
    }
}
