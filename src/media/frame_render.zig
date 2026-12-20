//! Export frame rendering shared by the SVG and the frame writers (moved from `src/media/video_exporter.zig`
//! in refactor step G67core).

const std = @import("std");
const dataset_sequence = @import("mesh").dataset_sequence;
const layer_manager = @import("mesh").layer_manager;
const soa = @import("data").soa_mesh;
const plane_slice = @import("mesh").plane_slice;
const camera = @import("render").camera;
const vk_context = @import("render").vk_context;
const studio_overlay = @import("ui").studio_overlay;
const export_config = @import("export_config");

const ExportConfig = export_config.ExportConfig;
const ExportProgress = export_config.ExportProgress;
const ProgressHook = export_config.ProgressHook;
const effectiveHud = export_config.effectiveHud;
const noteLayerLoadFailure = export_config.noteLayerLoadFailure;
const rasterHudVisible = export_config.rasterHudVisible;

pub const MeshCache = struct {
    gpa: std.mem.Allocator,
    /// GPU slot this cache uploads into: `0` goes through `uploadSoaMesh` (the
    /// single-mesh path), other indices through `uploadSoaMeshToSlot`.
    slot_index: usize = 0,
    step_idx: ?u32 = null,
    mesh: ?soa.SoaMesh = null,
    bbox: soa.BoundingBox = .empty,
    scalar_range: soa.ScalarRange = .{ .min = 0.0, .max = 1.0 },
    step_time: f64 = 0.0,
    /// `step_time` is a widened f32 (`TimestepEntry.time_float32`, 013 FR-025).
    step_time_float32: bool = false,
    /// The layer has no time axis of the chosen name (`Layer.time_axis_missing`,
    /// `013` FR-032); set by `renderLayeredFrame`.
    step_time_missing: bool = false,
    label: []const u8 = "",
    raw_verts: usize = 0,
    raw_cells: usize = 0,
    uploaded_step: ?u32 = null,
    uploaded_slice_enabled: bool = false,
    /// Slice plane of the uploaded mesh (`{0, 0, 1, 0}` when not sliced).
    active_slice_plane: [4]f32 = .{ 0.0, 0.0, 1.0, 0.0 },
    /// Sliced mesh last uploaded (kept so SVG output can project the same geometry).
    sliced: ?plane_slice.SliceResult = null,
    /// Requested scalar (`ExportConfig.active_scalar_spec` / `active_scalar_idx`).
    scalar_spec: ?[]const u8 = null,
    scalar_idx: ?usize = null,
    /// Field projected into the loaded step's `Vertex.scalar`; `null` = parser default.
    active_field: ?usize = null,

    pub fn deinit(self: *MeshCache) void {
        self.clearSliced();
        if (self.mesh) |*m| {
            m.deinit(self.gpa);
            self.mesh = null;
        }
        self.step_idx = null;
    }

    fn clearSliced(self: *MeshCache) void {
        if (self.sliced) |*s| {
            s.deinit(self.gpa);
            self.sliced = null;
        }
    }

    /// Mesh currently on the GPU (sliced or full). Valid after `ensureUploaded`.
    pub fn displayMesh(self: *const MeshCache) *const soa.SoaMesh {
        if (self.uploaded_slice_enabled) {
            if (self.sliced) |*s| return &s.mesh;
        }
        return &self.mesh.?;
    }

    pub fn ensureStepLoaded(
        self: *MeshCache,
        io: std.Io,
        seq: *const dataset_sequence.DatasetSequence,
        step_idx: u32,
    ) !void {
        if (self.step_idx == step_idx and self.mesh != null) return;
        if (self.mesh) |*old| {
            old.deinit(self.gpa);
            self.mesh = null;
            self.step_idx = null;
        }
        var loaded = try seq.loadStepMesh(io, self.gpa, step_idx);
        errdefer loaded.deinit(self.gpa);
        const meta = try seq.stepMeta(step_idx);
        self.bbox = loaded.computeBoundingBox();
        self.scalar_range = loaded.computeScalarRange();
        self.active_field = null;
        const want_field: ?usize = if (self.scalar_spec) |spec|
            dataset_sequence.findScalarField(&loaded, spec)
        else
            self.scalar_idx;
        if (want_field) |field_idx| {
            if (dataset_sequence.applyActiveScalar(self.gpa, &loaded, field_idx)) |maybe_range| {
                if (maybe_range) |range| self.scalar_range = range;
                self.active_field = field_idx;
            } else |err| {
                if (err == error.OutOfMemory) return error.OutOfMemory;
                // Missing or malformed field in this step: keep the default `Vertex.scalar`.
            }
        }
        self.step_time = meta.time_value;
        self.step_time_float32 = meta.time_float32;
        self.label = meta.label;
        self.raw_verts = loaded.vertexCount();
        self.raw_cells = loaded.cellCount();
        self.mesh = loaded;
        self.step_idx = step_idx;
        self.uploaded_step = null;
    }

    pub fn ensureUploaded(
        self: *MeshCache,
        io: std.Io,
        seq: *const dataset_sequence.DatasetSequence,
        vk: *vk_context.VkContext,
        step_idx: u32,
        slice_enabled: bool,
        slice_axis: plane_slice.Axis,
        slice_pos: f32,
    ) !void {
        try self.ensureStepLoaded(io, seq, step_idx);
        const plane: ?plane_slice.Plane = if (slice_enabled) slicePlaneFor(self.bbox, slice_axis, slice_pos) else null;
        try self.ensureUploadedWithPlane(vk, step_idx, plane);
    }

    /// Uploads the loaded step (`ensureStepLoaded` first), sliced by `plane` when
    /// set, unless the same step and plane are already on the GPU.
    fn ensureUploadedWithPlane(
        self: *MeshCache,
        vk: *vk_context.VkContext,
        step_idx: u32,
        plane: ?plane_slice.Plane,
    ) !void {
        const slice_enabled = plane != null;
        const coeffs: [4]f32 = if (plane) |p| .{ p.a, p.b, p.c, p.d } else .{ 0.0, 0.0, 1.0, 0.0 };

        const need_upload = self.uploaded_step == null or
            self.uploaded_step.? != step_idx or
            self.uploaded_slice_enabled != slice_enabled or
            (slice_enabled and !std.mem.eql(f32, &self.active_slice_plane, &coeffs));

        if (!need_upload) return;

        const src = &self.mesh.?;
        self.active_slice_plane = coeffs;
        if (plane) |p| {
            var sliced = try plane_slice.sliceMesh(self.gpa, src, p, .{ .active_scalar = self.active_field });
            errdefer sliced.deinit(self.gpa);
            try self.uploadMesh(vk, &sliced.mesh);
            // Guides span the range before the cut (FR-014, spec Edge Cases); the
            // upload has just reset it to the sliced mesh.
            try vk.setSlotGuideBBox(self.slot_index, self.bbox);
            self.clearSliced();
            self.sliced = sliced;
        } else {
            try self.uploadMesh(vk, src);
            self.clearSliced();
        }

        self.uploaded_step = step_idx;
        self.uploaded_slice_enabled = slice_enabled;
    }

    fn uploadMesh(self: *const MeshCache, vk: *vk_context.VkContext, mesh: *const soa.SoaMesh) !void {
        if (self.slot_index == 0) {
            try vk.uploadSoaMesh(self.gpa, mesh);
        } else {
            try vk.uploadSoaMeshToSlot(self.gpa, self.slot_index, mesh);
        }
    }
};

/// Axis-aligned slice plane at normalized `pos` (`0..1`) across `bbox`;
/// world position `0` when `bbox` is invalid or flat on `axis`.
pub fn slicePlaneFor(bbox: soa.BoundingBox, axis: plane_slice.Axis, pos: f32) plane_slice.Plane {
    const ax_idx: usize = switch (axis) {
        .x => 0,
        .y => 1,
        .z => 2,
    };
    const min_v = bbox.min[ax_idx];
    const max_v = bbox.max[ax_idx];
    const world_pos = if (bbox.isValid() and max_v > min_v)
        min_v + (max_v - min_v) * pos
    else
        0.0;
    return plane_slice.Plane.fromAxisPos(axis, world_pos);
}

/// Sends `ExportConfig.progress` reports at the points of
/// `contracts/export-progress.md` 1.2. Without a hook it reports nothing.
/// Called only from the thread that called `exportMedia`.
pub const ProgressReporter = struct {
    hook: ?ProgressHook,
    /// The last report; `frames_total` never changes.
    last: ExportProgress,

    pub fn init(hook: ?ProgressHook, total: u32) ProgressReporter {
        return .{ .hook = hook, .last = .{ .frames_done = 0, .frames_total = total, .stage = .frames } };
    }

    /// An attempt starts (again, for a PNG-sequence retry): `{0, total, frames}`.
    fn start(self: *ProgressReporter) void {
        self.last.frames_done = 0;
        self.last.stage = .frames;
        self.emit();
    }

    /// `done` frames were handed to the writer. Handing the last one reports
    /// `{total, total, finishing}` directly (no `{total, total, frames}` first).
    fn handed(self: *ProgressReporter, done: u32) void {
        self.last.frames_done = done;
        self.last.stage = if (done >= self.last.frames_total) .finishing else .frames;
        self.emit();
    }

    /// Sends `last` (again, while still waiting).
    fn emit(self: *const ProgressReporter) void {
        if (self.hook) |h| h.func(h.ctx, self.last);
    }
};

/// Per-export state shared by the format writers.
pub const FrameRenderer = struct {
    io: std.Io,
    gpa: std.mem.Allocator,
    seq: *const dataset_sequence.DatasetSequence,
    vk: *vk_context.VkContext,
    overlay: *studio_overlay.StudioOverlay,
    cache: *MeshCache,
    base_cam: camera.OrbitCamera,
    cfg: ExportConfig,
    total_frames: u32,
    /// Multi-layer source (`ExportConfig.layers`); `null` = single `seq` / `cache`.
    layers: ?*layer_manager.LayerManager = null,
    /// Caches of layers `1..`, one per extra GPU slot (`cache` is layer 0).
    extra_caches: []MeshCache = &.{},
    /// Progress reports of this export (`ExportConfig.progress`); `null` reports nothing.
    progress: ?*ProgressReporter = null,

    pub fn reportStart(self: *const FrameRenderer) void {
        if (self.progress) |p| p.start();
    }

    pub fn reportHanded(self: *const FrameRenderer, done: u32) void {
        if (self.progress) |p| p.handed(done);
    }

    pub fn reportAgain(self: *const FrameRenderer) void {
        if (self.progress) |p| p.emit();
    }

    pub fn render(self: *const FrameRenderer, frame_idx: u32) ![]u8 {
        if (self.layers != null) return renderLayeredFrame(self, self.cfg, frame_idx);
        return renderFrameForIndex(self.io, self.gpa, self.seq, self.vk, self.overlay, self.cache, self.base_cam, self.cfg, frame_idx, self.total_frames);
    }

    /// Raster for SVG hybrid output: the vector colorbar and text replace the HUD.
    pub fn renderWithoutHud(self: *const FrameRenderer, frame_idx: u32) ![]u8 {
        var cfg = self.cfg;
        cfg.show_hud = false;
        if (self.layers != null) return renderLayeredFrame(self, cfg, frame_idx);
        return renderFrameForIndex(self.io, self.gpa, self.seq, self.vk, self.overlay, self.cache, self.base_cam, cfg, frame_idx, self.total_frames);
    }

    /// Cache of layer `index` (multi-layer mode).
    pub fn layerCache(self: *const FrameRenderer, index: usize) *MeshCache {
        return if (index == 0) self.cache else &self.extra_caches[index - 1];
    }

    /// Cache whose label, time, and scalar range the HUD shows in multi-layer mode:
    /// the active layer when it is visible and loaded, else the first such layer.
    pub fn hudCache(self: *const FrameRenderer) ?*MeshCache {
        const lm = self.layers.?;
        const active = lm.active_layer_index;
        if (active < lm.layerCount() and lm.layers.items[active].visible and self.layerCache(active).mesh != null) {
            return self.layerCache(active);
        }
        for (lm.layers.items, 0..) |*layer, i| {
            if (layer.visible and self.layerCache(i).mesh != null) return self.layerCache(i);
        }
        return null;
    }

    /// Right-HUD card fields in multi-layer mode: label, counts, and time of
    /// `hudCache` (the active layer), never a sum over the layers (`FR-008`).
    pub fn layeredHudFields(self: *const FrameRenderer) LayeredHudFields {
        const hc = self.hudCache() orelse return .{};
        return .{
            .dataset_label = hc.label,
            .vertex_count = hc.raw_verts,
            .cell_count = hc.raw_cells,
            .step_time = hc.step_time,
            .step_time_float32 = hc.step_time_float32,
            .step_time_missing = hc.step_time_missing,
        };
    }
};

/// See `FrameRenderer.layeredHudFields`.
const LayeredHudFields = struct {
    dataset_label: []const u8 = "",
    vertex_count: usize = 0,
    cell_count: usize = 0,
    step_time: f64 = 0.0,
    step_time_float32: bool = false,
    step_time_missing: bool = false,
};

/// Size of the file at `path`, or 0 if it cannot be read.
pub fn fileSize(io: std.Io, path: []const u8) u64 {
    const file = std.Io.Dir.cwd().openFile(io, path, .{}) catch return 0;
    defer file.close(io);
    const st = file.stat(io) catch return 0;
    return st.size;
}

/// Step, camera, and slice of frame `frame_idx` (shared by raster and SVG output).
const FrameState = struct {
    step_idx: u32,
    cam: camera.OrbitCamera,
    slice_enabled: bool,
    slice_pos: f32,
};

/// Turntable angle of frame `frame_idx` of `total_frames` from the start angle:
/// `2π × frame_idx / total_frames`, from the frame number every time (FR-013).
pub fn turntableYawOffset(frame_idx: u32, total_frames: u32) f64 {
    return 2.0 * std.math.pi * (@as(f64, @floatFromInt(frame_idx)) / @as(f64, @floatFromInt(total_frames)));
}

/// Slice-sweep position of frame `frame_idx` of `total_frames`:
/// `frame_idx / (total_frames - 1)` (FR-013). Not for `total_frames <= 1`.
pub fn sweepPosition(frame_idx: u32, total_frames: u32) f64 {
    return @as(f64, @floatFromInt(frame_idx)) / @as(f64, @floatFromInt(total_frames - 1));
}

pub fn frameState(
    cfg: ExportConfig,
    total_steps: u32,
    base_cam: camera.OrbitCamera,
    frame_idx: u32,
    total_frames: u32,
) FrameState {
    const step_idx: u32 = switch (cfg.mode) {
        .timeseries => @intCast((@as(u64, frame_idx) * @as(u64, total_steps)) / @as(u64, total_frames)),
        .snapshot, .turntable, .slice_sweep => @min(cfg.step, total_steps - 1),
    };

    var cam = base_cam;
    if (cfg.mode == .turntable) {
        cam.yaw_rad = @floatCast(@as(f64, base_cam.yaw_rad) + turntableYawOffset(frame_idx, total_frames));
        cam.clampState();
    }

    const slice_enabled = switch (cfg.mode) {
        .slice_sweep => true,
        else => cfg.slice_enabled,
    };
    const slice_pos: f32 = switch (cfg.mode) {
        .slice_sweep => if (total_frames > 1)
            @floatCast(sweepPosition(frame_idx, total_frames))
        else
            cfg.slice_pos,
        else => cfg.slice_pos,
    };

    return .{ .step_idx = step_idx, .cam = cam, .slice_enabled = slice_enabled, .slice_pos = slice_pos };
}

fn renderFrameForIndex(
    io: std.Io,
    gpa: std.mem.Allocator,
    seq: *const dataset_sequence.DatasetSequence,
    vk: *vk_context.VkContext,
    overlay: *studio_overlay.StudioOverlay,
    cache: *MeshCache,
    base_cam: camera.OrbitCamera,
    cfg: ExportConfig,
    frame_idx: u32,
    total_frames: u32,
) ![]u8 {
    const total_steps = seq.stepCount();
    const st = frameState(cfg, total_steps, base_cam, frame_idx, total_frames);
    const step_idx = st.step_idx;
    const cam = st.cam;
    const slice_enabled = st.slice_enabled;
    const slice_pos = st.slice_pos;

    try cache.ensureUploaded(io, seq, vk, step_idx, slice_enabled, cfg.slice_axis, slice_pos);

    const hud = effectiveHud(cfg);
    if (rasterHudVisible(hud)) {
        const ui_state = studio_overlay.UiSnapshotState{
            .width = cfg.width,
            .height = cfg.height,
            .has_dataset = true,
            .dataset_label = cache.label,
            .vertex_count = cache.raw_verts,
            .cell_count = cache.raw_cells,
            .scalar_min = cache.scalar_range.min,
            .scalar_max = cache.scalar_range.max,
            .step_index = step_idx,
            .total_steps = total_steps,
            .step_time = cache.step_time,
            .step_time_float32 = cache.step_time_float32,
            .is_playing = cfg.mode != .snapshot,
            .loop_enabled = false,
            .fps = @floatFromInt(cfg.fps),
            .slice_enabled = slice_enabled,
            .slice_axis = cfg.slice_axis,
            .slice_pos = slice_pos,
            .cam_basis = cam.basisVectors(),
            .toast_text = null,
            .display = vk.display,
            .wide_lines_supported = vk.supportsWideLines(),
        };
        const verts = try overlay.buildExportHudVertices(ui_state, hud);
        try vk.uploadUiOverlay(overlay.atlasPtr(), verts);
    } else {
        try vk.uploadUiOverlay(null, &.{});
    }

    return try vk.renderOffscreenFrame(gpa, .{
        .slice_plane = cache.active_slice_plane,
        .slice_enabled = slice_enabled,
        .point_size = vk.display.point_size_px,
        .orbit_camera = cam,
    });
}

/// Brings every GPU slot in line with the layers for frame state `st`
/// (`layer_sync.qnt` `atomicMultiLayerSyncInv`): each visible layer `i` holds its
/// local step `localStep(i, st.step_idx)` in slot `i` with the layer's
/// representation; hidden layers get a hidden slot and no upload. All layers are
/// sliced by one shared plane across the union of the visible layers' bounds.
/// Returns that plane for `RenderParams.slice_plane`.
pub fn syncLayerSlots(fr: *const FrameRenderer, cfg: ExportConfig, st: FrameState) ![4]f32 {
    const lm = fr.layers.?;
    const vk = fr.vk;
    lm.setGlobalStep(st.step_idx);
    try vk.ensureSlotCount(lm.layerCount());
    while (vk.slotCount() > lm.layerCount()) {
        try vk.removeSlot(vk.slotCount() - 1);
    }

    for (lm.layers.items, 0..) |*layer, i| {
        if (!layer.visible) continue;
        const c = fr.layerCache(i);
        const local = lm.resolveLocalStep(i, st.step_idx) orelse {
            layer.pre_start_hidden = true;
            c.step_time_missing = true;
            layer.stats.step_time_missing = true;
            continue;
        };
        layer.pre_start_hidden = false;
        c.ensureStepLoaded(fr.io, &layer.seq, local) catch |err| {
            noteLayerLoadFailure(cfg, i);
            return err;
        };
        layer.raw_bbox = c.bbox;
        c.step_time_missing = layer.time_axis_missing;
        if (c.mesh) |*m| {
            layer.stats = layer_manager.computeMeshStats(m, local, layer.seq.stepCount(), c.step_time);
            layer.stats.step_time_float32 = c.step_time_float32;
            layer.stats.step_time_missing = layer.time_axis_missing;
        }
    }

    var sync_plan = try layer_manager.planSlotSync(fr.gpa, lm, vk.slotCount(), false);
    defer sync_plan.deinit(fr.gpa);

    const world_plane: ?plane_slice.Plane = if (st.slice_enabled)
        slicePlaneFor(sync_plan.slice_ref_bbox, cfg.slice_axis, st.slice_pos)
    else
        null;
    const world_coeffs: [4]f32 = if (world_plane) |p| .{ p.a, p.b, p.c, p.d } else .{ 0.0, 0.0, 1.0, 0.0 };

    for (lm.layers.items, 0..) |*layer, i| {
        const action = sync_plan.actions[i];
        const reupload = try vk.setSlotRepresentation(i, layer.representation);
        try vk.setSlotVisible(i, action.visible);
        try vk.setSlotAppearance(i, action.appearance);
        try vk.setSlotEffectiveScalarRange(i, action.effective_scalar_range);
        if (!action.visible) continue;

        const c = fr.layerCache(i);
        if (reupload) c.uploaded_step = null;
        const local_plane: ?plane_slice.Plane = if (world_plane != null) blk: {
            const lp = layer_manager.localSlicePlane(world_coeffs, action.appearance.offset);
            break :blk .{ .a = lp[0], .b = lp[1], .c = lp[2], .d = lp[3] };
        } else null;
        try c.ensureUploadedWithPlane(vk, action.target_step, local_plane);
        try lm.markUploaded(i, action.target_step);
    }

    return world_coeffs;
}

/// Multi-layer counterpart of `renderFrameForIndex`: draws every visible layer of
/// `fr.layers` at frame `frame_idx` into one offscreen image (including Side-by-Side,
/// unified color scale, translucent solid tints, 3D offsets, and Comparison HUD).
fn renderLayeredFrame(fr: *const FrameRenderer, cfg: ExportConfig, frame_idx: u32) ![]u8 {
    const lm = fr.layers.?;
    const vk = fr.vk;
    const total_steps = lm.globalTotalSteps();
    const st = frameState(cfg, total_steps, fr.base_cam, frame_idx, fr.total_frames);
    const slice_plane = try syncLayerSlots(fr, cfg, st);

    const hud = effectiveHud(cfg);
    const need_ui = rasterHudVisible(hud) or (lm.comparison.layout == .side_by_side and lm.visibleLayerCount() >= 2);
    if (need_ui) {
        var row_views: [32]studio_overlay.LayerRowView = undefined;
        var row_len: usize = 0;
        for (lm.layers.items, 0..) |*layer, i| {
            if (row_len < row_views.len) {
                row_views[row_len] = .{
                    .id = layer.id,
                    .name = layer.name,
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
                row_len += 1;
            }
        }
        const card = fr.layeredHudFields();
        const range = lm.effectiveLayerScalarRange(lm.active_layer_index);
        const ui_state = studio_overlay.UiSnapshotState{
            .width = cfg.width,
            .height = cfg.height,
            .has_dataset = true,
            .dataset_label = card.dataset_label,
            // Counts of the same layer as the label, not a sum (`FR-008`).
            .vertex_count = card.vertex_count,
            .cell_count = card.cell_count,
            .scalar_min = range.min,
            .scalar_max = range.max,
            .step_index = st.step_idx,
            .total_steps = total_steps,
            .step_time = card.step_time,
            .step_time_float32 = card.step_time_float32,
            .step_time_missing = card.step_time_missing,
            .is_playing = cfg.mode != .snapshot,
            .loop_enabled = false,
            .fps = @floatFromInt(cfg.fps),
            .slice_enabled = st.slice_enabled,
            .slice_axis = cfg.slice_axis,
            .slice_pos = st.slice_pos,
            .cam_basis = st.cam.basisVectors(),
            .toast_text = null,
            .display = vk.display,
            .wide_lines_supported = vk.supportsWideLines(),
            .layer_count = lm.layerCount(),
            .layers = row_views[0..row_len],
            .comparison = lm.comparison,
        };
        const verts = try fr.overlay.buildExportHudVertices(ui_state, hud);
        try vk.uploadUiOverlay(fr.overlay.atlasPtr(), verts);
    } else {
        try vk.uploadUiOverlay(null, &.{});
    }

    return try vk.renderOffscreenFrame(fr.gpa, .{
        .slice_plane = slice_plane,
        .slice_enabled = st.slice_enabled,
        .point_size = vk.display.point_size_px,
        .orbit_camera = st.cam,
        .layout = lm.comparison.layout,
        // The GUI's column widths; CLI and MCP keep the equal split (`013` FR-031).
        .pane_split = lm.comparison.pane_split,
    });
}
