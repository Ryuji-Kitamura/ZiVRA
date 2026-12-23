//! Multi-layer dataset overlay & multi-simulation comparison state
//! (`specs/004-ux-and-layers` & `specs/005-simulation-comparison` data-model.md,
//! `FR-003`, `FR-004`, `FR-010`..`FR-014`).
//!
//! GPU-free: this module owns each layer's `DatasetSequence`, per-layer step
//! mesh cache (`LayerStepCache`), comparison configuration (`ComparisonConfig`),
//! per-layer appearance (`LayerAppearance`: opacity, color mode, solid tint, 3D offset),
//! statistical summary (`LayerStats`), Side-by-Side split viewport geometry
//! (`computeComparisonPanes`), and the pure slot synchronization planner (`planSlotSync`).

const std = @import("std");
const soa = @import("data").soa_mesh;
const dataset_sequence = @import("dataset_sequence.zig");
const playback_controller = @import("playback_controller.zig");

pub const DatasetSequence = dataset_sequence.DatasetSequence;
pub const RepresentationMode = playback_controller.RepresentationMode;

/// How multiple visible layers are arranged in the 3D viewport (`FR-011`).
pub const ComparisonLayoutMode = enum {
    /// All visible layers share one 3D viewport (overlay + opacity / offset).
    overlay,
    /// Viewport splits into synchronized panes (1 pane per visible layer) with
    /// shared camera orientation and synchronized timeline step.
    side_by_side,
};

/// How scalar color mapping ranges are computed across visible layers (`FR-010`).
pub const ColorScaleMode = enum {
    /// Unify `[min, max]` across all visible layers that carry active scalars
    /// so identical colors represent identical physical values.
    global_unified,
    /// Each layer maps its own local `[min, max]`; colorbar follows the active layer.
    per_layer,
};

/// Per-layer coloring source (`FR-012`).
pub const LayerColorMode = enum {
    /// Scientific colormap (Viridis) driven by the layer's scalar field.
    scalar_colormap,
    /// Solid distinguishing tint color (`tint_rgb`).
    solid_tint,
};

/// How multiple layers synchronize along the shared timeline (`018` FR-001).
pub const TimeSyncMode = enum {
    /// Default: synchronize by step index (`clampLocalStep`).
    step_index,
    /// Synchronize by physical time value (sorted union of visible finite times,
    /// floor match per layer, pre-start hidden before first finite time, tail held).
    time_value,
};

pub const ComparisonConfig = struct {
    layout: ComparisonLayoutMode = .overlay,
    color_scale: ColorScaleMode = .global_unified,
    show_compare_hud: bool = true,
    /// Timeline synchronization mode (`018` FR-001).
    time_sync: TimeSyncMode = .step_index,
    /// Column widths of the side-by-side panes (`013` FR-030). Only the GUI
    /// changes it; CLI and MCP keep the equal split (FR-031).
    pane_split: PaneSplit = .{},
};

/// Normalizes `Float32`-sourced timestamps through shortest decimal round-trip
/// so `f32(0.1)` and `f64(0.1)` compare equal without breaking transitivity (`018` FR-001).
pub fn canonicalTimeValue(t: f64, is_f32: bool) f64 {
    if (!is_f32 or !std.math.isFinite(t)) return t;
    const v32: f32 = @floatCast(t);
    var buf: [32]u8 = undefined;
    const txt = std.fmt.bufPrint(&buf, "{d}", .{v32}) catch return t;
    return std.fmt.parseFloat(f64, txt) catch return t;
}

/// Column widths of the side-by-side panes as fractions of the area
/// (`013` FR-030). Equal unless it was set for the visible layer count of now,
/// so a change of that count goes back to the equal split.
pub const PaneSplit = struct {
    /// Visible layer count the widths were set for; 0 is the equal split.
    visible_count: usize = 0,
    /// Fractions of the first `cols` columns, summing to 1.
    col_fracs: [3]f32 = .{ 0.0, 0.0, 0.0 },

    /// The widths apply to `visible_count` visible layers.
    pub fn activeFor(self: PaneSplit, visible_count: usize) bool {
        const capped = std.math.clamp(visible_count, 1, ComparisonPaneGrid.max_panes);
        return self.visible_count != 0 and self.visible_count == capped and comparisonGridCols(capped) >= 2;
    }
};

/// Column count of the side-by-side grid for `visible_count` visible layers
/// (`computeComparisonPanes`).
fn comparisonGridCols(visible_count: usize) u32 {
    return computeComparisonPanes(1.0, 1.0, visible_count).cols;
}

/// `split` after its divider `divider` (between columns `divider` and
/// `divider + 1`) is dragged to `x_frac` of the area width, for `visible_count`
/// visible layers. Each of the two columns keeps at least `min_frac`.
pub fn paneSplitDragged(split: PaneSplit, visible_count: usize, divider: usize, x_frac: f32, min_frac: f32) PaneSplit {
    const capped = std.math.clamp(visible_count, 1, ComparisonPaneGrid.max_panes);
    const cols: usize = comparisonGridCols(capped);
    if (cols < 2 or divider + 1 >= cols) return split;

    var out: PaneSplit = .{ .visible_count = capped };
    if (split.activeFor(capped)) {
        out.col_fracs = split.col_fracs;
    } else {
        for (0..cols) |c| out.col_fracs[c] = 1.0 / @as(f32, @floatFromInt(cols));
    }
    var left: f32 = 0.0;
    for (0..divider) |c| left += out.col_fracs[c];
    const right = left + out.col_fracs[divider] + out.col_fracs[divider + 1];
    const lo = left + min_frac;
    const hi = right - min_frac;
    const x = if (lo <= hi) std.math.clamp(x_frac, lo, hi) else (left + right) * 0.5;
    out.col_fracs[divider] = x - left;
    out.col_fracs[divider + 1] = right - x;
    return out;
}

/// High-contrast Pro Studio distinguishing tint palette (`data-model.md` §1).
pub const studio_tint_palette = [_][3]f32{
    .{ 0.231, 0.510, 0.965 }, // 0: Studio Blue (#3B82F6)
    .{ 0.961, 0.620, 0.043 }, // 1: Warm Amber  (#F59E0B)
    .{ 0.063, 0.725, 0.506 }, // 2: Emerald     (#10B981)
    .{ 0.957, 0.247, 0.369 }, // 3: Coral Rose  (#F43F5E)
    .{ 0.545, 0.361, 0.965 }, // 4: Violet      (#8B5CF6)
    .{ 0.024, 0.714, 0.831 }, // 5: Cyan        (#06B6D4)
};

/// Swatches of 「カラー」 in the right panel (`013` FR-026, contracts 9): the
/// colors of the reference image and the 6 auto-assigned tints, so a layer's
/// auto tint can always be chosen again. The auto tints and their order stay
/// `studio_tint_palette`.
pub const studio_swatch_palette = [_][3]f32{
    studio_tint_palette[0], // Studio Blue
    .{ 0.067, 0.067, 0.078 }, // Black       (#111114)
    studio_tint_palette[1], // Warm Amber
    studio_tint_palette[3], // Coral Rose
    studio_tint_palette[4], // Violet
    studio_tint_palette[5], // Cyan
    .{ 0.420, 0.447, 0.502 }, // Gray        (#6B7280)
    .{ 0.659, 0.533, 0.408 }, // Brown       (#A88868)
    .{ 0.976, 0.980, 0.984 }, // White       (#F9FAFB)
    studio_tint_palette[2], // Emerald
};

pub fn paletteTint(index: usize) [3]f32 {
    return studio_tint_palette[index % studio_tint_palette.len];
}

pub const min_layer_opacity: f32 = 0.05;
pub const max_layer_opacity: f32 = 1.0;
pub const opaque_threshold: f32 = 0.999;

pub fn clampOpacity(val: f32) f32 {
    if (!std.math.isFinite(val)) return 1.0;
    return std.math.clamp(val, min_layer_opacity, max_layer_opacity);
}

/// Per-layer visual comparison settings (`FR-012`, `FR-013`).
pub const LayerAppearance = struct {
    opacity: f32 = 1.0,
    color_mode: LayerColorMode = .scalar_colormap,
    tint_rgb: [3]f32 = studio_tint_palette[0],
    tint_palette_idx: u8 = 0,
    offset: [3]f32 = .{ 0.0, 0.0, 0.0 },

    pub fn isTranslucent(self: LayerAppearance) bool {
        return clampOpacity(self.opacity) < opaque_threshold;
    }

    pub fn sanitizedOffset(self: LayerAppearance) [3]f32 {
        return .{
            if (std.math.isFinite(self.offset[0])) self.offset[0] else 0.0,
            if (std.math.isFinite(self.offset[1])) self.offset[1] else 0.0,
            if (std.math.isFinite(self.offset[2])) self.offset[2] else 0.0,
        };
    }
};

/// Per-layer summary statistics for the Comparison HUD & MCP snapshot (`FR-014`).
pub const LayerStats = struct {
    has_scalar: bool = false,
    scalar_min: f32 = 0.0,
    scalar_max: f32 = 1.0,
    scalar_mean: f64 = 0.0,
    vertex_count: usize = 0,
    cell_count: usize = 0,
    local_step: u32 = 0,
    step_count: u32 = 1,
    /// As the data has it, also when not finite (shown 「nan」, `013` FR-025);
    /// JSON writers map it to 0 (`finiteF64`).
    step_time: f64 = 0.0,
    /// `step_time` was read as Float32 (`TimestepEntry.time_float32`): shown
    /// through f32 so that 0.1 reads 「0.1」 (`013` FR-025).
    step_time_float32: bool = false,
    /// The layer has no time axis of the chosen name and keeps the step order;
    /// its time shows as 「t=—」 (`013` FR-032).
    step_time_missing: bool = false,
};

/// Computes `LayerStats` (`min`, `max`, `mean`, counts) over `mesh`.
pub fn computeMeshStats(
    mesh: *const soa.SoaMesh,
    local_step: u32,
    step_count: u32,
    step_time: f64,
) LayerStats {
    const v_count = mesh.vertexCount();
    const c_count = mesh.cellCount();
    const scs = mesh.scalars();

    var smin: f32 = std.math.inf(f32);
    var smax: f32 = -std.math.inf(f32);
    var sum: f64 = 0.0;
    var finite_count: usize = 0;
    for (scs) |v| {
        if (std.math.isFinite(v)) {
            smin = @min(smin, v);
            smax = @max(smax, v);
            sum += @as(f64, v);
            finite_count += 1;
        }
    }

    const has_var = finite_count > 0 and (mesh.has_scalar or smax > smin);
    if (finite_count == 0) {
        return .{
            .has_scalar = false,
            .scalar_min = 0.0,
            .scalar_max = 1.0,
            .scalar_mean = 0.0,
            .vertex_count = v_count,
            .cell_count = c_count,
            .local_step = local_step,
            .step_count = @max(step_count, 1),
            .step_time = step_time,
        };
    }

    return .{
        .has_scalar = has_var,
        .scalar_min = smin,
        .scalar_max = smax,
        .scalar_mean = sum / @as(f64, @floatFromInt(finite_count)),
        .vertex_count = v_count,
        .cell_count = c_count,
        .local_step = local_step,
        .step_count = @max(step_count, 1),
        .step_time = step_time,
    };
}

/// Shifts a bounding box by `offset`. Invalid boxes remain `.empty`.
pub fn shiftedBoundingBox(bbox: soa.BoundingBox, offset: [3]f32) soa.BoundingBox {
    if (!bbox.isValid()) return .empty;
    const dx = if (std.math.isFinite(offset[0])) offset[0] else 0.0;
    const dy = if (std.math.isFinite(offset[1])) offset[1] else 0.0;
    const dz = if (std.math.isFinite(offset[2])) offset[2] else 0.0;
    return .{
        .min = .{ bbox.min[0] + dx, bbox.min[1] + dy, bbox.min[2] + dz },
        .max = .{ bbox.max[0] + dx, bbox.max[1] + dy, bbox.max[2] + dz },
    };
}

/// Converts a world-space slice plane `(a, b, c, d)` (`a*x + b*y + c*z + d >= 0`)
/// into the local coordinate space of a layer translated by `offset`:
/// `a*(lx + ox) + b*(ly + oy) + c*(lz + oz) + d == a*lx + b*ly + c*lz + (d + n·offset)`.
pub fn localSlicePlane(world_plane: [4]f32, offset: [3]f32) [4]f32 {
    const ox = if (std.math.isFinite(offset[0])) offset[0] else 0.0;
    const oy = if (std.math.isFinite(offset[1])) offset[1] else 0.0;
    const oz = if (std.math.isFinite(offset[2])) offset[2] else 0.0;
    const shift = world_plane[0] * ox + world_plane[1] * oy + world_plane[2] * oz;
    return .{ world_plane[0], world_plane[1], world_plane[2], world_plane[3] + shift };
}

/// Normalizes a scalar range so degenerate constant fields (`min == max`) never divide by zero.
pub fn safeScalarRange(range: soa.ScalarRange) soa.ScalarRange {
    if (!std.math.isFinite(range.min) or !std.math.isFinite(range.max)) {
        return .{ .min = 0.0, .max = 1.0 };
    }
    const lo = @min(range.min, range.max);
    const hi = @max(range.min, range.max);
    if (hi - lo < 1e-7) {
        return .{ .min = lo - 0.5, .max = hi + 0.5 };
    }
    return .{ .min = lo, .max = hi };
}

/// Single-step parsed mesh memoization owned per layer (`FR-004` / A4).
/// Eliminates redundant disk reads and `.gz` decompression during slice dragging,
/// scalar switching, representation toggling, and offset adjustment.
pub const LayerStepCache = struct {
    cached_step: ?u32 = null,
    cached_scalar_idx: ?usize = null,
    mesh: ?soa.SoaMesh = null,
    raw_bbox: soa.BoundingBox = .empty,
    stats: LayerStats = .{},
    /// Number of full `DatasetSequence.loadStepMesh` parses executed (observable in tests).
    parse_count: u64 = 0,

    /// Drops the parsed mesh, its step / scalar keys, and its bounding box.
    /// `stats` and `parse_count` are kept: `stats` is read only after an
    /// `ensureStepLoaded` that succeeded, which writes it again, so the old value
    /// never reaches the screen (`012` F-003, FR-018). `parse_count` is a test counter.
    pub fn clear(self: *LayerStepCache, gpa: std.mem.Allocator) void {
        if (self.mesh) |*m| {
            m.deinit(gpa);
            self.mesh = null;
        }
        self.cached_step = null;
        self.cached_scalar_idx = null;
        self.raw_bbox = .empty;
    }

    /// Ensures `local_step` of `seq` is parsed in memory with `want_scalar` projected.
    /// Returns `true` if freshly parsed from `seq`, `false` if served from the cache.
    pub fn ensureStepLoaded(
        self: *LayerStepCache,
        io: std.Io,
        gpa: std.mem.Allocator,
        seq: *DatasetSequence,
        local_step: u32,
        want_scalar: ?usize,
    ) !bool {
        // `applyActiveScalar` overwrites `Vertex.scalar`; reverting from a named
        // field (`non-null`) back to parser default (`null`) needs a fresh parse.
        const scalar_reset = self.cached_scalar_idx != null and want_scalar == null;
        var freshly_parsed = false;

        if (scalar_reset or self.cached_step == null or self.cached_step.? != local_step or self.mesh == null) {
            if (self.mesh) |*old_m| {
                old_m.deinit(gpa);
                self.mesh = null;
                self.cached_step = null;
            }
            const loaded = try seq.loadStepMesh(io, gpa, local_step);
            self.raw_bbox = loaded.computeBoundingBox();
            self.mesh = loaded;
            self.cached_step = local_step;
            self.cached_scalar_idx = null;
            self.parse_count += 1;
            freshly_parsed = true;
        }

        if (want_scalar) |field_idx| {
            const already = if (self.cached_scalar_idx) |cur| cur == field_idx else false;
            if (!already) {
                if (dataset_sequence.applyActiveScalar(gpa, &self.mesh.?, field_idx)) |_| {
                    self.cached_scalar_idx = field_idx;
                } else |err| {
                    if (err == error.OutOfMemory) return error.OutOfMemory;
                }
            }
        }

        const meta: ?dataset_sequence.TimestepEntry = seq.stepMeta(local_step) catch null;
        const step_time: f64 = if (meta) |m| m.time_value else 0.0;
        self.stats = computeMeshStats(&self.mesh.?, local_step, seq.stepCount(), step_time);
        self.stats.step_time_float32 = if (meta) |m| m.time_float32 else false;
        return freshly_parsed;
    }
};

/// Viewport rectangle in pixels (origin top-left) for one Side-by-Side pane (`FR-011`).
pub const PaneRect = struct {
    x: f32,
    y: f32,
    w: f32,
    h: f32,
};

pub const ComparisonPane = struct {
    /// Ordinal index into the visible layer list (`0..pane_count - 1`).
    visible_ordinal: usize,
    rect: PaneRect,
};

pub const ComparisonPaneGrid = struct {
    pub const max_panes: usize = 9;

    cols: u32 = 1,
    rows: u32 = 1,
    count: usize = 1,
    panes: [max_panes]ComparisonPane = undefined,

    pub fn slice(self: *const ComparisonPaneGrid) []const ComparisonPane {
        return self.panes[0..self.count];
    }
};

/// `computeComparisonPanes` with the column widths of `split` when it applies
/// to `visible_count` (`013` FR-030); the equal split otherwise.
pub fn computeComparisonPanesSplit(width: f32, height: f32, visible_count: usize, split: PaneSplit) ComparisonPaneGrid {
    var out = computeComparisonPanes(width, height, visible_count);
    if (!split.activeFor(visible_count)) return out;

    const safe_w = @max(width, 1.0);
    // Left edge of each column and the right edge of the last, in whole pixels.
    var edges: [4]f32 = .{ 0.0, 0.0, 0.0, 0.0 };
    var acc: f32 = 0.0;
    for (0..out.cols) |c| {
        edges[c] = @floor(acc * safe_w);
        acc += split.col_fracs[c];
    }
    edges[out.cols] = safe_w;
    for (out.panes[0..out.count]) |*pane| {
        const col = pane.visible_ordinal % out.cols;
        pane.rect.x = edges[col];
        pane.rect.w = @max(edges[col + 1] - edges[col], 1.0);
    }
    return out;
}

/// Computes the synchronized split-viewport grid (`1×1`, `2×1`, `2×2`, `3×2`, `3×3`)
/// for `visible_count` visible layers (`data-model.md` §4, `FR-011`).
pub fn computeComparisonPanes(width: f32, height: f32, visible_count: usize) ComparisonPaneGrid {
    const safe_w = @max(width, 1.0);
    const safe_h = @max(height, 1.0);
    const capped = std.math.clamp(visible_count, 1, ComparisonPaneGrid.max_panes);

    const grid_dims: struct { cols: u32, rows: u32 } = switch (capped) {
        1 => .{ .cols = 1, .rows = 1 },
        2 => .{ .cols = 2, .rows = 1 },
        3, 4 => .{ .cols = 2, .rows = 2 },
        5, 6 => .{ .cols = 3, .rows = 2 },
        else => .{ .cols = 3, .rows = 3 },
    };

    var out: ComparisonPaneGrid = .{
        .cols = grid_dims.cols,
        .rows = grid_dims.rows,
        .count = capped,
    };

    const cols_f: f32 = @floatFromInt(grid_dims.cols);
    const rows_f: f32 = @floatFromInt(grid_dims.rows);
    const cell_w = @floor(safe_w / cols_f);
    const cell_h = @floor(safe_h / rows_f);

    for (0..capped) |idx| {
        const col: u32 = @intCast(idx % grid_dims.cols);
        const row: u32 = @intCast(idx / grid_dims.cols);
        const x0 = @as(f32, @floatFromInt(col)) * @max(cell_w, 1.0);
        const y0 = @as(f32, @floatFromInt(row)) * @max(cell_h, 1.0);
        const w = if (col + 1 == grid_dims.cols) @max(safe_w - x0, 1.0) else @max(cell_w, 1.0);
        const h = if (row + 1 == grid_dims.rows) @max(safe_h - y0, 1.0) else @max(cell_h, 1.0);
        out.panes[idx] = .{
            .visible_ordinal = idx,
            .rect = .{ .x = x0, .y = y0, .w = w, .h = h },
        };
    }
    return out;
}

/// Per-layer instruction produced by `planSlotSync` (`FR-003` / A3).
pub const SlotSyncAction = struct {
    layer_index: usize,
    visible: bool,
    target_step: u32,
    needs_mesh_upload: bool,
    effective_scalar_range: soa.ScalarRange,
    appearance: LayerAppearance,
};

/// Unified slot synchronization plan shared across GUI, Exporter, and MCP (`FR-003`).
pub const SlotSyncPlan = struct {
    target_slot_count: usize,
    trim_slot_count: usize,
    unified_scalar_range: ?soa.ScalarRange,
    slice_ref_bbox: soa.BoundingBox,
    actions: []SlotSyncAction,

    pub fn deinit(self: *SlotSyncPlan, gpa: std.mem.Allocator) void {
        gpa.free(self.actions);
        self.* = undefined;
    }
};

/// Pure synchronization planner (`FR-003` / 案 23):
/// - Computes trailing GPU slots to trim (`existing_slot_count -| layers.len`),
/// - Computes the union of all visible layers' offset-shifted bounding boxes as the
///   shared slice & camera-fit reference,
/// - Computes the unified `[min_all, max_all]` scalar range across visible scalar layers,
/// - Assigns each slot's `effective_scalar_range`, `target_step`, and `needs_mesh_upload`.
pub fn planSlotSync(
    gpa: std.mem.Allocator,
    lm: *const LayerManager,
    existing_slot_count: usize,
    force_all_visible: bool,
) error{OutOfMemory}!SlotSyncPlan {
    const count = lm.layerCount();
    const actions = try gpa.alloc(SlotSyncAction, count);
    errdefer gpa.free(actions);

    var unified_min: f32 = std.math.inf(f32);
    var unified_max: f32 = -std.math.inf(f32);
    var any_scalar = false;
    var slice_bbox: soa.BoundingBox = .empty;
    for (lm.layers.items, 0..) |*layer, i| {
        if (!layer.visible) continue;
        if (lm.resolveLocalStep(i, lm.global_step) == null) continue;
        if (layer.stats.has_scalar and std.math.isFinite(layer.stats.scalar_min) and std.math.isFinite(layer.stats.scalar_max)) {
            unified_min = @min(unified_min, layer.stats.scalar_min);
            unified_max = @max(unified_max, layer.stats.scalar_max);
            any_scalar = true;
        }
        const sb = shiftedBoundingBox(layer.raw_bbox, layer.appearance.offset);
        if (sb.isValid()) {
            slice_bbox.include(sb.min[0], sb.min[1], sb.min[2]);
            slice_bbox.include(sb.max[0], sb.max[1], sb.max[2]);
        }
    }
    const unified: ?soa.ScalarRange = if (any_scalar) .{ .min = unified_min, .max = unified_max } else null;

    for (lm.layers.items, 0..) |*layer, i| {
        const resolved = lm.resolveLocalStep(i, lm.global_step);
        const target = resolved orelse 0;
        const draw_visible = layer.visible and resolved != null;
        const local_range: soa.ScalarRange = if (layer.stats.has_scalar)
            .{ .min = layer.stats.scalar_min, .max = layer.stats.scalar_max }
        else
            .{ .min = 0.0, .max = 1.0 };

        const eff_range: soa.ScalarRange = switch (lm.comparison.color_scale) {
            .global_unified => if (unified) |u| safeScalarRange(u) else safeScalarRange(local_range),
            .per_layer => safeScalarRange(local_range),
        };

        actions[i] = .{
            .layer_index = i,
            .visible = draw_visible,
            .target_step = target,
            .needs_mesh_upload = draw_visible and (force_all_visible or layer.uploaded_step == null or layer.uploaded_step.? != target),
            .effective_scalar_range = eff_range,
            .appearance = layer.appearance,
        };
    }

    return .{
        .target_slot_count = count,
        .trim_slot_count = existing_slot_count -| count,
        .unified_scalar_range = unified,
        .slice_ref_bbox = slice_bbox,
        .actions = actions,
    };
}

/// Returns the shared timeline length `max(1, max_i step_counts[i])`
/// (`layer_sync.qnt` `computeTotalSteps`).
pub fn computeGlobalTotal(step_counts: []const u32) u32 {
    var total: u32 = 1;
    for (step_counts) |count| {
        total = @max(total, count);
    }
    return total;
}

/// Returns the local step a layer with `step_count` steps shows at `global_step`:
/// `min(global_step, step_count - 1)` (`layer_sync.qnt` `clampLayerStep`).
/// A `step_count` of `0` yields `0`.
pub fn clampLocalStep(global_step: u32, step_count: u32) u32 {
    if (step_count == 0) return 0;
    return @min(global_step, step_count - 1);
}

/// One time axis candidate of `LayerManager.timeAxisCandidates` (`013` FR-032).
pub const TimeAxisCandidate = struct {
    kind: dataset_sequence.TimeVariableKind,
    name: []const u8,
};

/// One overlaid dataset (data-model.md `Layer`).
pub const Layer = struct {
    /// Monotonically increasing unique identifier.
    id: u32,
    /// Display name in the layer panel (file or folder name), owned.
    name: []u8,
    /// Representative input path, owned.
    source_path: []u8,
    /// Owned dataset sequence (`stepCount() >= 1`).
    seq: DatasetSequence,
    visible: bool = true,
    representation: RepresentationMode = .auto,
    /// Scalar field used for coloring, or `null`.
    active_scalar_idx: ?usize = null,
    /// Local step currently uploaded to the layer's GPU slot, or `null`.
    uploaded_step: ?u32 = null,
    /// Visual comparison appearance (`opacity`, `color_mode`, `tint_rgb`, `offset`).
    appearance: LayerAppearance = .{},
    /// Latest step statistics (`min`, `max`, `mean`, vertex/cell counts, step time).
    stats: LayerStats = .{},
    /// Unshifted local bounding box of the latest loaded step.
    raw_bbox: soa.BoundingBox = .empty,
    /// Single-step parsed `SoaMesh` cache (`FR-004`).
    step_cache: LayerStepCache = .{},
    /// Monotonically incremented on every `replaceSeq` so unlocked worker parses
    /// can detect stale results (`015` FR-009).
    seq_gen: u64 = 0,
    /// The layer has no time axis of the name given last to
    /// `LayerManager.applyTimeAxisByName` and keeps the step order (`013` FR-032).
    time_axis_missing: bool = false,
    /// True when the layer is hidden at the current `global_step` solely because
    /// `time_value` sync has not yet reached its first finite timestamp (`018` FR-001).
    /// Independent of `visible` (eye icon stays ON and Side-by-Side pane stays allocated).
    pre_start_hidden: bool = false,

    pub fn deinit(self: *Layer, gpa: std.mem.Allocator) void {
        self.step_cache.clear(gpa);
        self.seq.deinit();
        gpa.free(self.name);
        gpa.free(self.source_path);
    }
};

/// Ordered set of layers plus the shared timeline and comparison config.
pub const LayerManager = struct {
    layers: std.ArrayList(Layer) = .empty,
    next_id: u32 = 0,
    /// Focused layer for colorbar / scalar editing; `< layers.items.len` when non-empty.
    active_layer_index: usize = 0,
    /// Shared timeline step; always `< globalTotalSteps()`.
    global_step: u32 = 0,
    /// Multi-simulation comparison view configuration (`FR-010`, `FR-011`, `FR-014`).
    comparison: ComparisonConfig = .{},
    /// Sorted unique finite canonical timestamps across visible layers for `time_value` sync (`018` FR-001).
    time_timeline: std.ArrayList(f64) = .empty,

    pub const IndexError = error{IndexOutOfBounds};

    /// Releases every layer (cache, sequence, and strings) and the layer list.
    pub fn deinit(self: *LayerManager, gpa: std.mem.Allocator) void {
        for (self.layers.items) |*layer| {
            layer.deinit(gpa);
        }
        self.layers.deinit(gpa);
        self.time_timeline.deinit(gpa);
        self.* = .{};
    }

    /// Returns the number of layers.
    pub fn layerCount(self: *const LayerManager) usize {
        return self.layers.items.len;
    }

    /// Goes back to the equal split when the visible layer count is no longer
    /// `before` (`013` FR-030), so that hiding a layer and showing it again does
    /// not bring the old widths back. Every change of the layer list or of a
    /// layer's visibility calls it with the count from before the change.
    pub fn resetPaneSplitIfCountChanged(self: *LayerManager, before: usize) void {
        if (self.visibleLayerCount() != before) self.comparison.pane_split = .{};
    }

    /// Gives every layer its time axis named `name` (`findTimeAxis`, `013`
    /// FR-032). A layer without one keeps the step order and is marked
    /// `time_axis_missing`.
    pub fn applyTimeAxisByName(self: *LayerManager, name: []const u8) void {
        for (self.layers.items) |*layer| {
            const found = layer.seq.findTimeAxis(name);
            const id = found orelse layer.seq.findTimeAxis(dataset_sequence.sequence_index_name) orelse 0;
            if (id != layer.seq.activeTimeAxis()) layer.seq.selectTimeAxis(id) catch {};
            layer.time_axis_missing = found == null;
        }
        self.time_timeline.clearRetainingCapacity();
    }

    /// Rebuilds the cached sorted unique finite canonical timestamp union across all
    /// visible layers that have the chosen time axis (`018` FR-001). Without
    /// memory it is left empty, and the times are found without it (`028` FR-010).
    pub fn rebuildTimeTimeline(self: *LayerManager, gpa: std.mem.Allocator) error{OutOfMemory}!void {
        self.time_timeline.clearRetainingCapacity();
        if (self.comparison.time_sync != .time_value) {
            for (self.layers.items) |*layer| layer.pre_start_hidden = false;
            return;
        }
        errdefer self.time_timeline.clearRetainingCapacity();
        for (self.layers.items) |*layer| {
            if (!layer.visible or layer.time_axis_missing) continue;
            for (layer.seq.entries) |e| {
                const ct = canonicalTimeValue(e.time_value, e.time_float32);
                if (std.math.isFinite(ct)) {
                    try self.time_timeline.append(gpa, ct);
                }
            }
        }
        if (self.time_timeline.items.len > 1) {
            std.mem.sort(f64, self.time_timeline.items, {}, std.sort.asc(f64));
            var write: usize = 1;
            for (self.time_timeline.items[1..]) |t| {
                if (t != self.time_timeline.items[write - 1]) {
                    self.time_timeline.items[write] = t;
                    write += 1;
                }
            }
            self.time_timeline.items.len = write;
        }
        self.clampGlobalStep();
        self.refreshPreStartFlags();
    }

    /// Updates each layer's `pre_start_hidden` flag for the current `global_step`.
    pub fn refreshPreStartFlags(self: *LayerManager) void {
        for (self.layers.items, 0..) |*layer, i| {
            layer.pre_start_hidden = self.comparison.time_sync == .time_value and
                layer.visible and
                self.resolveLocalStep(i, self.global_step) == null;
        }
    }

    /// The step of the time timeline nearest to `time`, the earlier one of two as
    /// near; `null` when the timeline is empty (`018` FR-001).
    pub fn nearestTimelineStep(self: *const LayerManager, time: f64) ?u32 {
        const times = self.time_timeline.items;
        if (times.len == 0) return null;
        var best: usize = 0;
        for (times, 0..) |cand, i| {
            if (@abs(cand - time) < @abs(times[best] - time)) best = i;
        }
        return @intCast(best);
    }

    /// Switches timeline synchronization mode and returns the nearest position
    /// matching the active layer's current time/step (`018` FR-001).
    pub fn setTimeSyncMode(self: *LayerManager, gpa: std.mem.Allocator, mode: TimeSyncMode) error{OutOfMemory}!u32 {
        const old_mode = self.comparison.time_sync;
        const old_global = self.global_step;
        if (old_mode == mode) {
            try self.rebuildTimeTimeline(gpa);
            return self.global_step;
        }

        const active_idx: ?usize = if (self.active_layer_index < self.layers.items.len and self.layers.items[self.active_layer_index].visible)
            self.active_layer_index
        else blk: {
            for (self.layers.items, 0..) |l, i| {
                if (l.visible) break :blk i;
            }
            break :blk null;
        };

        var anchor_local: u32 = 0;
        var anchor_time: ?f64 = null;
        if (active_idx) |ai| {
            const al = &self.layers.items[ai];
            const loc = self.resolveLocalStep(ai, old_global) orelse 0;
            anchor_local = loc;
            if (!al.time_axis_missing and loc < al.seq.entries.len) {
                const e = al.seq.entries[loc];
                const ct = canonicalTimeValue(e.time_value, e.time_float32);
                if (std.math.isFinite(ct)) anchor_time = ct;
            }
        }

        self.comparison.time_sync = mode;
        try self.rebuildTimeTimeline(gpa);

        const next_step: u32 = if (mode == .time_value and self.time_timeline.items.len > 0) blk: {
            break :blk self.nearestTimelineStep(anchor_time orelse break :blk 0) orelse 0;
        } else @min(anchor_local, self.globalTotalSteps() - 1);

        self.setGlobalStep(next_step);
        return self.global_step;
    }

    /// The time axis candidates (`013` FR-032): those of the visible layers in
    /// layer order, each name once (case-insensitive, as `findTimeAxis`); those
    /// of every layer when none is visible. Fills `out` and returns the count.
    /// The names stay valid until the next `scanTimeSources`.
    pub fn timeAxisCandidates(self: *const LayerManager, out: []TimeAxisCandidate) usize {
        const any_visible = self.visibleLayerCount() > 0;
        var n: usize = 0;
        for (self.layers.items) |*layer| {
            if (any_visible and !layer.visible) continue;
            next: for (layer.seq.timeAxis().available_sources) |src| {
                for (out[0..n]) |c| {
                    if (std.ascii.eqlIgnoreCase(c.name, src.name)) continue :next;
                }
                if (n >= out.len) return n;
                out[n] = .{ .kind = src.kind, .name = src.name };
                n += 1;
            }
        }
        return n;
    }

    /// Returns the number of currently visible layers.
    pub fn visibleLayerCount(self: *const LayerManager) usize {
        var n: usize = 0;
        for (self.layers.items) |*layer| {
            if (layer.visible) n += 1;
        }
        return n;
    }

    /// Appends a layer that takes ownership of the already opened `seq`. `name` and
    /// `source_path` are copied. Assigns a distinct round-robin Pro Studio tint color.
    /// Returns the new layer id.
    pub fn addLayer(
        self: *LayerManager,
        gpa: std.mem.Allocator,
        seq: DatasetSequence,
        name: []const u8,
        source_path: []const u8,
    ) error{OutOfMemory}!u32 {
        const name_copy = try gpa.dupe(u8, name);
        errdefer gpa.free(name_copy);
        const path_copy = try gpa.dupe(u8, source_path);
        errdefer gpa.free(path_copy);

        const id = self.next_id;
        const pal_idx: u8 = @intCast(id % studio_tint_palette.len);
        const step_count = seq.stepCount();
        const visible_before = self.visibleLayerCount();
        try self.layers.append(gpa, .{
            .id = id,
            .name = name_copy,
            .source_path = path_copy,
            .seq = seq,
            .appearance = .{
                .tint_rgb = studio_tint_palette[pal_idx],
                .tint_palette_idx = pal_idx,
            },
            .stats = .{ .step_count = @max(step_count, 1) },
        });
        self.next_id += 1;
        self.time_timeline.clearRetainingCapacity();
        if (self.comparison.time_sync == .time_value) self.rebuildTimeTimeline(gpa) catch {};
        self.clampGlobalStep();
        self.resetPaneSplitIfCountChanged(visible_before);
        return id;
    }

    /// Opens `paths` as one layer and appends it.
    pub fn addFromPaths(
        self: *LayerManager,
        io: std.Io,
        gpa: std.mem.Allocator,
        paths: []const []const u8,
        name: ?[]const u8,
    ) !u32 {
        var seq = if (paths.len == 1)
            try DatasetSequence.open(io, gpa, paths[0])
        else
            try DatasetSequence.openPaths(io, gpa, paths);
        errdefer seq.deinit();

        const source_path = paths[0];
        const layer_name = name orelse defaultLayerName(source_path);
        return self.addLayer(gpa, seq, layer_name, source_path);
    }

    /// Replaces the dataset of the layer at `index` with `new_seq` (owned from
    /// now on) and releases the old one (`012` FR-020, `data-model.md` 4.2). The
    /// id, name, source path, appearance, representation, and visibility are
    /// kept. Every record keyed by a step index is dropped (`step_cache`,
    /// `uploaded_step`), since the same index may name another file now
    /// (`025` `playback_reload.qnt` `noStaleGenCacheInv`, `noStaleGenGpuInv`).
    /// With a known `scalar_field_count`, a scalar index outside it becomes 0
    /// (`null` when there is no field); `null` keeps the index (the count is
    /// known only after a step is parsed). The time timeline is counted again
    /// (`027` FR-005). The caller drops its own per-layer GPU key and resets the
    /// timeline shape.
    pub fn replaceSeq(
        self: *LayerManager,
        gpa: std.mem.Allocator,
        index: usize,
        new_seq: DatasetSequence,
        scalar_field_count: ?usize,
    ) IndexError!void {
        if (index >= self.layers.items.len) return error.IndexOutOfBounds;
        const layer = &self.layers.items[index];
        layer.step_cache.clear(gpa);
        layer.seq.deinit();
        layer.seq = new_seq;
        layer.seq_gen += 1;
        layer.uploaded_step = null;
        layer.stats.step_count = @max(new_seq.stepCount(), 1);
        if (scalar_field_count) |count| {
            if (layer.active_scalar_idx) |idx| {
                if (idx >= count) layer.active_scalar_idx = if (count > 0) 0 else null;
            }
        }
        self.rebuildTimeTimeline(gpa) catch {};
        self.clampGlobalStep();
    }

    /// Removes the layer at `index`, releasing its cache, sequence, and strings.
    /// Fixes up `active_layer_index`, counts the time timeline again (`027`
    /// FR-005), and clamps `global_step` to the new total.
    pub fn removeAt(self: *LayerManager, gpa: std.mem.Allocator, index: usize) IndexError!void {
        var removed = try self.takeAt(gpa, index);
        removed.deinit(gpa);
    }

    /// `removeAt`, with the layer handed to the caller: `putBack` or `Layer.deinit` it.
    pub fn takeAt(self: *LayerManager, gpa: std.mem.Allocator, index: usize) IndexError!Layer {
        if (index >= self.layers.items.len) return error.IndexOutOfBounds;
        const visible_before = self.visibleLayerCount();
        const taken = self.layers.orderedRemove(index);

        const len = self.layers.items.len;
        if (len == 0) {
            self.active_layer_index = 0;
        } else if (index < self.active_layer_index) {
            self.active_layer_index -= 1;
        } else if (self.active_layer_index >= len) {
            self.active_layer_index = len - 1;
        }
        self.rebuildTimeTimeline(gpa) catch {};
        self.clampGlobalStep();
        self.resetPaneSplitIfCountChanged(visible_before);
        return taken;
    }

    /// Undoes `takeAt` right after it, but for the timeline, `global_step`, and the
    /// split of the panes.
    pub fn putBack(self: *LayerManager, index: usize, layer: Layer, active_layer_index: usize) void {
        self.layers.insertAssumeCapacity(index, layer);
        self.active_layer_index = active_layer_index;
        self.time_timeline.clearRetainingCapacity();
    }

    /// Removes the layer with `id`. Returns `false` when no layer has that id.
    pub fn removeById(self: *LayerManager, gpa: std.mem.Allocator, id: u32) bool {
        const index = self.findIndexById(id) orelse return false;
        self.removeAt(gpa, index) catch unreachable;
        return true;
    }

    /// Returns the index of the layer with `id`, or `null`.
    pub fn findIndexById(self: *const LayerManager, id: u32) ?usize {
        for (self.layers.items, 0..) |layer, i| {
            if (layer.id == id) return i;
        }
        return null;
    }

    /// Returns the focused layer, or `null` when there are no layers.
    pub fn activeLayer(self: *LayerManager) ?*Layer {
        if (self.active_layer_index >= self.layers.items.len) return null;
        return &self.layers.items[self.active_layer_index];
    }

    pub fn activeLayerConst(self: *const LayerManager) ?*const Layer {
        if (self.active_layer_index >= self.layers.items.len) return null;
        return &self.layers.items[self.active_layer_index];
    }

    /// Focuses the layer at `index` for colorbar / scalar editing.
    pub fn setActive(self: *LayerManager, index: usize) IndexError!void {
        if (index >= self.layers.items.len) return error.IndexOutOfBounds;
        self.active_layer_index = index;
    }

    /// Shows or hides the layer at `index` (eye icon). Hiding drops the upload record.
    pub fn setVisible(self: *LayerManager, index: usize, visible: bool) IndexError!void {
        if (index >= self.layers.items.len) return error.IndexOutOfBounds;
        const layer = &self.layers.items[index];
        const visible_before = self.visibleLayerCount();
        layer.visible = visible;
        if (!visible) {
            layer.uploaded_step = null;
            layer.pre_start_hidden = false;
        }
        self.time_timeline.clearRetainingCapacity();
        self.resetPaneSplitIfCountChanged(visible_before);
    }

    /// Sets the representation mode of the layer at `index`.
    pub fn setRepresentation(self: *LayerManager, index: usize, mode: RepresentationMode) IndexError!void {
        if (index >= self.layers.items.len) return error.IndexOutOfBounds;
        self.layers.items[index].representation = mode;
    }

    /// Sets the coloring scalar of the layer at `index` and requests a re-upload.
    pub fn setActiveScalar(self: *LayerManager, index: usize, scalar_idx: ?usize) IndexError!void {
        if (index >= self.layers.items.len) return error.IndexOutOfBounds;
        const layer = &self.layers.items[index];
        layer.active_scalar_idx = scalar_idx;
        layer.uploaded_step = null;
    }

    /// Sets layer opacity (`[0.05, 1.0]`). GPU push-constant update only (no mesh re-upload!).
    pub fn setOpacity(self: *LayerManager, index: usize, opacity: f32) IndexError!void {
        if (index >= self.layers.items.len) return error.IndexOutOfBounds;
        self.layers.items[index].appearance.opacity = clampOpacity(opacity);
    }

    /// Sets layer color mode (`.scalar_colormap` / `.solid_tint`). No mesh re-upload.
    pub fn setColorMode(self: *LayerManager, index: usize, mode: LayerColorMode) IndexError!void {
        if (index >= self.layers.items.len) return error.IndexOutOfBounds;
        self.layers.items[index].appearance.color_mode = mode;
    }

    /// Sets the solid distinguishing tint of layer `index` to swatch `palette_index`
    /// of `studio_tint_palette` (wrapped into range).
    pub fn setTintPaletteIndex(self: *LayerManager, index: usize, palette_index: usize) IndexError!void {
        if (index >= self.layers.items.len) return error.IndexOutOfBounds;
        const app = &self.layers.items[index].appearance;
        const idx: u8 = @intCast(palette_index % studio_tint_palette.len);
        app.tint_palette_idx = idx;
        app.tint_rgb = studio_tint_palette[idx];
    }

    /// Sets the solid distinguishing tint of layer `index` to swatch
    /// `swatch_index` of `studio_swatch_palette` (wrapped into range);
    /// `tint_palette_idx` stays as it is (`013` FR-026).
    pub fn setTintSwatchIndex(self: *LayerManager, index: usize, swatch_index: usize) IndexError!void {
        if (index >= self.layers.items.len) return error.IndexOutOfBounds;
        self.layers.items[index].appearance.tint_rgb = studio_swatch_palette[swatch_index % studio_swatch_palette.len];
    }

    /// Explicitly sets `tint_rgb` on layer `index`.
    pub fn setTintRgb(self: *LayerManager, index: usize, rgb: [3]f32) IndexError!void {
        if (index >= self.layers.items.len) return error.IndexOutOfBounds;
        self.layers.items[index].appearance.tint_rgb = .{
            std.math.clamp(if (std.math.isFinite(rgb[0])) rgb[0] else 0.5, 0.0, 1.0),
            std.math.clamp(if (std.math.isFinite(rgb[1])) rgb[1] else 0.5, 0.0, 1.0),
            std.math.clamp(if (std.math.isFinite(rgb[2])) rgb[2] else 0.5, 0.0, 1.0),
        };
    }

    /// Sets the 3D world-space translation offset on layer `index` (`FR-013`).
    pub fn setOffset(self: *LayerManager, index: usize, offset: [3]f32) IndexError!void {
        if (index >= self.layers.items.len) return error.IndexOutOfBounds;
        self.layers.items[index].appearance.offset = .{
            if (std.math.isFinite(offset[0])) offset[0] else 0.0,
            if (std.math.isFinite(offset[1])) offset[1] else 0.0,
            if (std.math.isFinite(offset[2])) offset[2] else 0.0,
        };
    }

    /// Nudges layer `index`'s offset along `axis` (`0` = X, `1` = Y, `2` = Z) (`018` FR-004).
    pub fn nudgeOffsetAxis(self: *LayerManager, index: usize, axis: u2, delta: f32) IndexError!void {
        if (index >= self.layers.items.len) return error.IndexOutOfBounds;
        if (axis > 2 or !std.math.isFinite(delta)) return;
        var cur = self.layers.items[index].appearance.sanitizedOffset();
        cur[axis] += delta;
        self.layers.items[index].appearance.offset = cur;
    }

    /// Nudges layer `index`'s X offset by `delta_x`.
    pub fn nudgeOffsetX(self: *LayerManager, index: usize, delta_x: f32) IndexError!void {
        return self.nudgeOffsetAxis(index, 0, delta_x);
    }

    /// Automatically arranges all visible layers side-by-side along +X without overlap (`FR-013`).
    /// Uses each layer's `raw_bbox` (or unit width `1.0` if not yet loaded) with a 20% gap.
    pub fn autoSpaceLayersX(self: *LayerManager) void {
        var cursor_x: f32 = 0.0;
        var first = true;
        for (self.layers.items) |*layer| {
            if (!layer.visible) continue;
            const bbox = layer.raw_bbox;
            const width_x = if (bbox.isValid()) @max(bbox.max[0] - bbox.min[0], 0.25) else 1.0;
            const local_min_x = if (bbox.isValid()) bbox.min[0] else -0.5;
            const local_center_x = if (bbox.isValid()) (bbox.min[0] + bbox.max[0]) * 0.5 else 0.0;

            if (first) {
                layer.appearance.offset = .{ -local_center_x, 0.0, 0.0 };
                cursor_x = (-local_center_x + local_min_x) + width_x;
                first = false;
            } else {
                const gap = @max(width_x * 0.25, 0.2);
                const desired_min_x = cursor_x + gap;
                const ox = desired_min_x - local_min_x;
                layer.appearance.offset = .{ ox, 0.0, 0.0 };
                cursor_x = desired_min_x + width_x;
            }
        }
    }

    /// Resets every layer's 3D translation offset back to `{ 0, 0, 0 }`.
    pub fn resetLayerOffsets(self: *LayerManager) void {
        for (self.layers.items) |*layer| {
            layer.appearance.offset = .{ 0.0, 0.0, 0.0 };
        }
    }

    /// Applies the scalar field matching `spec` (e.g. `"point:temp"` or `"temp"`) across
    /// every layer whose cached mesh contains that field (`FR-010`). Returns the number
    /// of layers updated.
    pub fn applyCommonScalarBySpec(self: *LayerManager, spec: []const u8) usize {
        var updated: usize = 0;
        for (self.layers.items) |*layer| {
            if (layer.step_cache.mesh) |*m| {
                if (dataset_sequence.findScalarField(m, spec)) |idx| {
                    if (layer.active_scalar_idx != idx) {
                        layer.active_scalar_idx = idx;
                        layer.uploaded_step = null;
                    }
                    updated += 1;
                }
            }
        }
        return updated;
    }

    /// Returns the union `[min_all, max_all]` across all visible layers carrying valid scalars,
    /// or `null` if no visible layer has scalar data (`FR-010`).
    pub fn unifiedVisibleScalarRange(self: *const LayerManager) ?soa.ScalarRange {
        var umin: f32 = std.math.inf(f32);
        var umax: f32 = -std.math.inf(f32);
        var any = false;
        for (self.layers.items) |*layer| {
            if (!layer.visible or layer.pre_start_hidden or !layer.stats.has_scalar) continue;
            if (std.math.isFinite(layer.stats.scalar_min) and std.math.isFinite(layer.stats.scalar_max)) {
                umin = @min(umin, layer.stats.scalar_min);
                umax = @max(umax, layer.stats.scalar_max);
                any = true;
            }
        }
        return if (any) .{ .min = umin, .max = umax } else null;
    }

    /// Returns the effective color-mapping range for layer `index` under `comparison.color_scale`.
    /// Assumes `index < layerCount()`: callers pass a list position or
    /// `active_layer_index`. Under `global_unified` the shared range is returned
    /// without checking `index`; the only out-of-range call (`active_layer_index`
    /// 0 with no layers) has no shared range and gets `{ 0, 1 }` (`012` F-003, FR-018).
    pub fn effectiveLayerScalarRange(self: *const LayerManager, index: usize) soa.ScalarRange {
        if (self.comparison.color_scale == .global_unified) {
            if (self.unifiedVisibleScalarRange()) |u| return safeScalarRange(u);
        }
        if (index < self.layers.items.len and self.layers.items[index].stats.has_scalar) {
            const st = self.layers.items[index].stats;
            return safeScalarRange(.{ .min = st.scalar_min, .max = st.scalar_max });
        }
        return .{ .min = 0.0, .max = 1.0 };
    }

    /// Returns the union of all visible (non-pre-start-hidden) layers' offset-shifted bounding boxes.
    pub fn unionVisibleShiftedBBox(self: *const LayerManager) soa.BoundingBox {
        var out: soa.BoundingBox = .empty;
        for (self.layers.items) |*layer| {
            if (!layer.visible or layer.pre_start_hidden) continue;
            const sb = shiftedBoundingBox(layer.raw_bbox, layer.appearance.offset);
            if (sb.isValid()) {
                out.include(sb.min[0], sb.min[1], sb.min[2]);
                out.include(sb.max[0], sb.max[1], sb.max[2]);
            }
        }
        return out;
    }

    /// Times `nextTimes` finds in one pass.
    const times_per_pass = 4096;

    /// The times of the time timeline later than `after`, each once, earliest
    /// first: as many as `buf` holds. For a timeline not rebuilt yet, or
    /// without memory for it (`028` FR-010).
    fn nextTimes(self: *const LayerManager, after: f64, buf: *[times_per_pass]f64) []const f64 {
        var n: usize = 0;
        for (self.layers.items) |*layer| {
            if (!layer.visible or layer.time_axis_missing) continue;
            for (layer.seq.entries) |e| {
                const ct = canonicalTimeValue(e.time_value, e.time_float32);
                if (!std.math.isFinite(ct) or ct <= after) continue;
                if (n == buf.len and ct >= buf[n - 1]) continue;
                // Where `ct` goes in the sorted `buf[0..n]`.
                var lo: usize = n;
                if (n > 0 and ct <= buf[n - 1]) {
                    lo = 0;
                    var hi: usize = n;
                    while (lo < hi) {
                        const mid = lo + (hi - lo) / 2;
                        if (buf[mid] < ct) lo = mid + 1 else hi = mid;
                    }
                    if (buf[lo] == ct) continue;
                }
                // A full `buf` drops its latest time.
                if (n < buf.len) n += 1;
                @memmove(buf[lo + 1 .. n], buf[lo .. n - 1]);
                buf[lo] = ct;
            }
        }
        return buf[0..n];
    }

    /// The number of times of the time timeline and the one at `step` (the
    /// last one for a later `step`), without the cached list. `null` when no
    /// time is finite.
    fn countTimes(self: *const LayerManager, step: u32) ?struct { total: u32, at: f64 } {
        var buf: [times_per_pass]f64 = undefined;
        var total: u32 = 0;
        var at: ?f64 = null;
        var after = -std.math.inf(f64);
        while (true) {
            const times = self.nextTimes(after, &buf);
            if (times.len == 0) break;
            if (step >= total) at = times[@min(step - total, times.len - 1)];
            total += @intCast(times.len);
            after = times[times.len - 1];
            if (times.len < buf.len) break;
        }
        return .{ .total = total, .at = at orelse return null };
    }

    /// Returns the shared timeline length:
    /// - `step_index`: `max(1, max_i stepCount_i)`.
    /// - `time_value`: unique finite canonical timestamps across visible layers (fallback to `step_index` if empty).
    pub fn globalTotalSteps(self: *const LayerManager) u32 {
        if (self.comparison.time_sync == .time_value) {
            if (self.time_timeline.items.len > 0) {
                return @intCast(self.time_timeline.items.len);
            }
            if (self.countTimes(0)) |found| return found.total;
        }
        var total: u32 = 1;
        for (self.layers.items) |*layer| {
            total = @max(total, layer.seq.stepCount());
        }
        return total;
    }

    /// Returns the union timeline timestamp at `global_step` when in `time_value` sync mode
    /// and a non-empty finite union timeline exists; otherwise `null` (`018` FR-001).
    pub fn timelineTimeAt(self: *const LayerManager, global_step: u32) ?f64 {
        if (self.comparison.time_sync != .time_value) return null;
        if (self.time_timeline.items.len > 0) {
            return self.time_timeline.items[@min(global_step, @as(u32, @intCast(self.time_timeline.items.len - 1)))];
        }
        return if (self.countTimes(global_step)) |found| found.at else null;
    }

    /// Seeks the shared timeline, clamping `step` to `[0, globalTotalSteps() - 1]`.
    pub fn setGlobalStep(self: *LayerManager, step: u32) void {
        self.global_step = @min(step, self.globalTotalSteps() - 1);
        self.refreshPreStartFlags();
    }

    const FloorLookup = union(enum) {
        /// No finite timestamps exist in the layer (caller falls back to `clampLocalStep`).
        no_finite_times,
        /// Every finite timestamp in the layer is strictly greater than `target_t` (pre-start hidden).
        pre_start,
        /// Step index of the latest finite time `<= target_t` (tail held after end).
        step: u32,
    };

    fn resolveFloorStep(entries: []const dataset_sequence.TimestepEntry, target_t: f64) FloorLookup {
        var has_finite = false;
        var best_idx: ?u32 = null;
        var best_t: f64 = -std.math.inf(f64);

        for (entries, 0..) |e, i| {
            const ct = canonicalTimeValue(e.time_value, e.time_float32);
            if (!std.math.isFinite(ct)) continue;
            has_finite = true;
            if (ct <= target_t) {
                if (best_idx == null or ct >= best_t) {
                    best_idx = @intCast(i);
                    best_t = ct;
                }
            }
        }
        if (!has_finite) return .no_finite_times;
        if (best_idx) |idx| return .{ .step = idx };
        return .pre_start;
    }

    /// Resolves the local step for layer `index` at `global_step` (`018` FR-001).
    /// Returns `null` when the layer is pre-start hidden in `time_value` mode.
    pub fn resolveLocalStep(self: *const LayerManager, index: usize, global_step: u32) ?u32 {
        if (index >= self.layers.items.len) return 0;
        const layer = &self.layers.items[index];
        if (self.comparison.time_sync == .time_value and !layer.time_axis_missing) {
            if (self.timelineTimeAt(global_step)) |target_t| {
                return switch (resolveFloorStep(layer.seq.entries, target_t)) {
                    .step => |s| s,
                    .pre_start => null,
                    .no_finite_times => clampLocalStep(global_step, layer.seq.stepCount()),
                };
            }
        }
        return clampLocalStep(global_step, layer.seq.stepCount());
    }

    /// Returns the local step the layer at `index` shows at `global_step` (0 when pre-start hidden).
    pub fn localStep(self: *const LayerManager, index: usize, global_step: u32) u32 {
        return self.resolveLocalStep(index, global_step) orelse 0;
    }

    /// Returns `true` when the layer at `index` is visible, not pre-start hidden,
    /// and its uploaded step differs from its target local step at `global_step`.
    pub fn needsUpload(self: *const LayerManager, index: usize) bool {
        if (index >= self.layers.items.len) return false;
        const layer = &self.layers.items[index];
        if (!layer.visible) return false;
        const target = self.resolveLocalStep(index, self.global_step) orelse return false;
        const uploaded = layer.uploaded_step orelse return true;
        return uploaded != target;
    }

    /// Records that `local_step` of the layer at `index` is now on the GPU.
    pub fn markUploaded(self: *LayerManager, index: usize, local_step: u32) IndexError!void {
        if (index >= self.layers.items.len) return error.IndexOutOfBounds;
        self.layers.items[index].uploaded_step = local_step;
    }

    /// Drops every upload record so all visible layers are re-uploaded.
    pub fn invalidateAllUploads(self: *LayerManager) void {
        for (self.layers.items) |*layer| {
            layer.uploaded_step = null;
        }
    }

    fn clampGlobalStep(self: *LayerManager) void {
        self.global_step = @min(self.global_step, self.globalTotalSteps() - 1);
    }
};

/// Base name of `path` (trailing separators ignored), or `path` itself when that is empty.
fn defaultLayerName(path: []const u8) []const u8 {
    const base = std.fs.path.basename(path);
    return if (base.len > 0) base else path;
}

/// Builds a file-free sequence with `step_count` steps for tests.
fn testSequence(gpa: std.mem.Allocator, step_count: u32) !DatasetSequence {
    const entries = try gpa.alloc(dataset_sequence.TimestepEntry, step_count);
    var filled: usize = 0;
    errdefer {
        for (entries[0..filled]) |entry| gpa.free(entry.label);
        gpa.free(entries);
    }
    for (entries, 0..) |*entry, i| {
        entry.* = .{
            .index = @intCast(i),
            .time_value = @floatFromInt(i),
            .label = try gpa.dupe(u8, "step.vtk"),
            .format = .vtk_legacy,
            .uncompressed_size = 0,
        };
        filled += 1;
    }
    return .{
        .gpa = gpa,
        .kind = if (step_count == 1) .single_file else .file_list,
        .entries = entries,
        .sources = &.{},
    };
}

fn testAddLayer(mgr: *LayerManager, gpa: std.mem.Allocator, step_count: u32, name: []const u8) !u32 {
    var seq = try testSequence(gpa, step_count);
    errdefer seq.deinit();
    return mgr.addLayer(gpa, seq, name, name);
}

test "computeGlobalTotal and clampLocalStep follow layer_sync.qnt" {
    try std.testing.expectEqual(@as(u32, 1), computeGlobalTotal(&.{}));
    try std.testing.expectEqual(@as(u32, 10), computeGlobalTotal(&.{ 1, 10 }));
    try std.testing.expectEqual(@as(u32, 1), computeGlobalTotal(&.{ 0, 1 }));

    try std.testing.expectEqual(@as(u32, 0), clampLocalStep(7, 1));
    try std.testing.expectEqual(@as(u32, 7), clampLocalStep(7, 10));
    try std.testing.expectEqual(@as(u32, 9), clampLocalStep(42, 10));
    try std.testing.expectEqual(@as(u32, 0), clampLocalStep(5, 0));
}

test "LayerManager syncs a static layer with a 10-step series without re-uploading it" {
    const gpa = std.testing.allocator;
    var mgr: LayerManager = .{};
    defer mgr.deinit(gpa);

    try std.testing.expectEqual(@as(u32, 1), mgr.globalTotalSteps());

    const wall = try testAddLayer(&mgr, gpa, 1, "wall.vtk");
    const cells = try testAddLayer(&mgr, gpa, 10, "cells");
    try std.testing.expect(wall != cells);
    try std.testing.expectEqual(@as(u32, 10), mgr.globalTotalSteps());

    // Initial upload of both layers at step 0.
    for (0..mgr.layerCount()) |i| {
        try std.testing.expect(mgr.needsUpload(i));
        try mgr.markUploaded(i, mgr.localStep(i, mgr.global_step));
        try std.testing.expect(!mgr.needsUpload(i));
    }

    var step: u32 = 1;
    while (step < 10) : (step += 1) {
        mgr.setGlobalStep(step);
        try std.testing.expectEqual(@as(u32, 0), mgr.localStep(0, mgr.global_step));
        try std.testing.expectEqual(step, mgr.localStep(1, mgr.global_step));
        // The static layer never needs a re-upload; the series needs one every step.
        try std.testing.expect(!mgr.needsUpload(0));
        try std.testing.expect(mgr.needsUpload(1));
        try mgr.markUploaded(1, mgr.localStep(1, mgr.global_step));
    }

    // Seeking past the end clamps to the last global step.
    mgr.setGlobalStep(100);
    try std.testing.expectEqual(@as(u32, 9), mgr.global_step);
}

test "LayerManager clamps global_step and fixes the active index after removal" {
    const gpa = std.testing.allocator;
    var mgr: LayerManager = .{};
    defer mgr.deinit(gpa);

    const a = try testAddLayer(&mgr, gpa, 3, "a");
    const b = try testAddLayer(&mgr, gpa, 10, "b");
    const c = try testAddLayer(&mgr, gpa, 1, "c");

    mgr.setGlobalStep(8);
    try mgr.setActive(2);

    // Removing a layer before the active one shifts the active index down.
    try std.testing.expect(mgr.removeById(gpa, b));
    try std.testing.expectEqual(@as(usize, 1), mgr.active_layer_index);
    try std.testing.expectEqual(c, mgr.activeLayer().?.id);
    // The 10-step layer is gone: total is now 3, so step 8 clamps to 2.
    try std.testing.expectEqual(@as(u32, 3), mgr.globalTotalSteps());
    try std.testing.expectEqual(@as(u32, 2), mgr.global_step);

    // Removing the active last layer moves focus to the new last layer.
    try mgr.removeAt(gpa, 1);
    try std.testing.expectEqual(@as(usize, 0), mgr.active_layer_index);
    try std.testing.expectEqual(a, mgr.activeLayer().?.id);

    try std.testing.expect(!mgr.removeById(gpa, b));
    try std.testing.expectError(error.IndexOutOfBounds, mgr.removeAt(gpa, 5));

    try mgr.removeAt(gpa, 0);
    try std.testing.expectEqual(@as(usize, 0), mgr.layerCount());
    try std.testing.expectEqual(@as(usize, 0), mgr.active_layer_index);
    try std.testing.expect(mgr.activeLayer() == null);
    try std.testing.expectEqual(@as(u32, 1), mgr.globalTotalSteps());
    try std.testing.expectEqual(@as(u32, 0), mgr.global_step);

    // Ids keep increasing after removals.
    const d = try testAddLayer(&mgr, gpa, 1, "d");
    try std.testing.expect(d > c);
}

test "LayerManager visibility toggle and scalar change drive needsUpload" {
    const gpa = std.testing.allocator;
    var mgr: LayerManager = .{};
    defer mgr.deinit(gpa);

    _ = try testAddLayer(&mgr, gpa, 5, "series");
    try mgr.markUploaded(0, 0);
    try std.testing.expect(!mgr.needsUpload(0));

    // Hidden layers never need an upload and drop their upload record.
    try mgr.setVisible(0, false);
    mgr.setGlobalStep(3);
    try std.testing.expect(!mgr.needsUpload(0));
    try std.testing.expect(mgr.layers.items[0].uploaded_step == null);

    // Showing it again requests the current local step.
    try mgr.setVisible(0, true);
    try std.testing.expect(mgr.needsUpload(0));
    try mgr.markUploaded(0, 3);
    try std.testing.expect(!mgr.needsUpload(0));

    // Representation changes keep the upload; scalar changes request a new one.
    try mgr.setRepresentation(0, .wireframe);
    try std.testing.expectEqual(RepresentationMode.wireframe, mgr.layers.items[0].representation);
    try std.testing.expect(!mgr.needsUpload(0));
    try mgr.setActiveScalar(0, 1);
    try std.testing.expect(mgr.needsUpload(0));
    try mgr.markUploaded(0, 3);

    mgr.invalidateAllUploads();
    try std.testing.expect(mgr.needsUpload(0));

    try std.testing.expectError(error.IndexOutOfBounds, mgr.setVisible(1, true));
    try std.testing.expect(!mgr.needsUpload(1));
    try std.testing.expectEqual(@as(u32, 0), mgr.localStep(1, 3));
}

test "LayerManager.addFromPaths rejects an empty path list and copies names" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var mgr: LayerManager = .{};
    defer mgr.deinit(gpa);

    try std.testing.expectError(error.NoSupportedDatasets, mgr.addFromPaths(io, gpa, &.{}, null));
    try std.testing.expectEqual(@as(usize, 0), mgr.layerCount());
    try std.testing.expectEqual(@as(u32, 0), mgr.next_id);

    try std.testing.expectEqualStrings("step_1.vtk", defaultLayerName("data/run/step_1.vtk"));

    var name_buf = [_]u8{ 'w', 'a', 'l', 'l' };
    _ = try testAddLayer(&mgr, gpa, 1, &name_buf);
    name_buf[0] = 'x';
    try std.testing.expectEqualStrings("wall", mgr.layers.items[0].name);
}

test "012 T029 LayerManager.replaceSeq keeps the layer settings and drops every step-keyed record (data-model.md 4.2)" {
    const gpa = std.testing.allocator;
    var mgr: LayerManager = .{};
    defer mgr.deinit(gpa);
    _ = try testAddLayer(&mgr, gpa, 3, "run_a");
    _ = try testAddLayer(&mgr, gpa, 5, "run_b");
    try mgr.setActive(1);
    mgr.setGlobalStep(4);

    const before = mgr.layers.items[1];
    try mgr.setOpacity(1, 0.4);
    try mgr.setColorMode(1, .solid_tint);
    try mgr.setTintPaletteIndex(1, 3);
    try mgr.setOffset(1, .{ 1.5, 0.0, -2.0 });
    try mgr.setRepresentation(1, .wireframe);
    try mgr.setVisible(1, false);
    try mgr.setVisible(1, true);
    try mgr.setActiveScalar(1, 4);
    try mgr.markUploaded(1, 4);
    const layer = &mgr.layers.items[1];
    layer.step_cache.cached_step = 4;
    layer.step_cache.cached_scalar_idx = 4;
    layer.step_cache.raw_bbox = .{ .min = .{ 0, 0, 0 }, .max = .{ 1, 1, 1 } };
    const appearance = layer.appearance;

    // A shorter list: the global step is clamped into it, and a known field
    // count puts an out-of-range scalar back to 0.
    try mgr.replaceSeq(gpa, 1, try testSequence(gpa, 2), 2);
    const got = &mgr.layers.items[1];
    try std.testing.expectEqual(before.id, got.id);
    try std.testing.expectEqualStrings("run_b", got.name);
    try std.testing.expectEqualStrings("run_b", got.source_path);
    try std.testing.expectEqual(appearance, got.appearance);
    try std.testing.expectEqual(RepresentationMode.wireframe, got.representation);
    try std.testing.expect(got.visible);
    try std.testing.expectEqual(@as(u32, 2), got.seq.stepCount());
    try std.testing.expectEqual(@as(?u32, null), got.step_cache.cached_step);
    try std.testing.expectEqual(@as(?usize, null), got.step_cache.cached_scalar_idx);
    try std.testing.expect(got.step_cache.mesh == null);
    try std.testing.expect(!got.step_cache.raw_bbox.isValid());
    try std.testing.expectEqual(@as(?u32, null), got.uploaded_step);
    try std.testing.expectEqual(@as(u32, 2), got.stats.step_count);
    try std.testing.expectEqual(@as(?usize, 0), got.active_scalar_idx);
    try std.testing.expectEqual(@as(usize, 1), mgr.active_layer_index);
    try std.testing.expectEqual(@as(u32, 3), mgr.globalTotalSteps());
    try std.testing.expectEqual(@as(u32, 2), mgr.global_step);
    try std.testing.expect(mgr.needsUpload(1));

    // The other layer is untouched.
    try std.testing.expectEqualStrings("run_a", mgr.layers.items[0].name);
    try std.testing.expectEqual(@as(u32, 3), mgr.layers.items[0].seq.stepCount());

    // An unknown count keeps the scalar; a count of 0 drops it.
    try mgr.setActiveScalar(1, 7);
    try mgr.replaceSeq(gpa, 1, try testSequence(gpa, 6), null);
    try std.testing.expectEqual(@as(?usize, 7), mgr.layers.items[1].active_scalar_idx);
    try std.testing.expectEqual(@as(u32, 6), mgr.layers.items[1].stats.step_count);
    try mgr.replaceSeq(gpa, 1, try testSequence(gpa, 6), 0);
    try std.testing.expectEqual(@as(?usize, null), mgr.layers.items[1].active_scalar_idx);
    // A scalar inside the count stays.
    try mgr.setActiveScalar(1, 1);
    try mgr.replaceSeq(gpa, 1, try testSequence(gpa, 6), 2);
    try std.testing.expectEqual(@as(?usize, 1), mgr.layers.items[1].active_scalar_idx);

    var spare = try testSequence(gpa, 1);
    defer spare.deinit();
    try std.testing.expectError(error.IndexOutOfBounds, mgr.replaceSeq(gpa, 2, spare, null));
}

test "005 planSlotSync unifies color scale, trims excess slots, and shifts slice bounds" {
    const gpa = std.testing.allocator;
    var mgr: LayerManager = .{};
    defer mgr.deinit(gpa);

    _ = try testAddLayer(&mgr, gpa, 3, "sim_a.vtk");
    _ = try testAddLayer(&mgr, gpa, 5, "sim_b.vtk");
    // Distinct auto-assigned tints from studio_tint_palette.
    try std.testing.expect(!std.mem.eql(f32, &mgr.layers.items[0].appearance.tint_rgb, &mgr.layers.items[1].appearance.tint_rgb));

    mgr.layers.items[0].raw_bbox = .{ .min = .{ 0.0, 0.0, 0.0 }, .max = .{ 1.0, 1.0, 1.0 } };
    mgr.layers.items[0].stats = .{ .has_scalar = true, .scalar_min = 0.0, .scalar_max = 10.0, .scalar_mean = 4.5 };

    mgr.layers.items[1].raw_bbox = .{ .min = .{ 0.0, 0.0, 0.0 }, .max = .{ 2.0, 1.0, 1.0 } };
    mgr.layers.items[1].stats = .{ .has_scalar = true, .scalar_min = 5.0, .scalar_max = 25.0, .scalar_mean = 15.0 };
    try mgr.setOffset(1, .{ 3.0, 0.0, 0.0 });
    try mgr.setOpacity(1, 0.45);
    try mgr.setColorMode(1, .solid_tint);

    var plan = try planSlotSync(gpa, &mgr, 4, false);
    defer plan.deinit(gpa);

    try std.testing.expectEqual(@as(usize, 2), plan.target_slot_count);
    try std.testing.expectEqual(@as(usize, 2), plan.trim_slot_count);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), plan.unified_scalar_range.?.min, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 25.0), plan.unified_scalar_range.?.max, 1e-5);
    // Both layers share [0, 25] in global_unified mode.
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), plan.actions[0].effective_scalar_range.min, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 25.0), plan.actions[0].effective_scalar_range.max, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), plan.actions[1].effective_scalar_range.min, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 25.0), plan.actions[1].effective_scalar_range.max, 1e-5);
    // Shifted union AABB spans [0, 5] on X.
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), plan.slice_ref_bbox.min[0], 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 5.0), plan.slice_ref_bbox.max[0], 1e-5);
    try std.testing.expect(plan.actions[1].appearance.isTranslucent());

    // Switch to per_layer color scale.
    mgr.comparison.color_scale = .per_layer;
    var plan_local = try planSlotSync(gpa, &mgr, 2, false);
    defer plan_local.deinit(gpa);
    try std.testing.expectApproxEqAbs(@as(f32, 10.0), plan_local.actions[0].effective_scalar_range.max, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 5.0), plan_local.actions[1].effective_scalar_range.min, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 25.0), plan_local.actions[1].effective_scalar_range.max, 1e-5);
}

test "013 FR-025: LayerStepCache stats carry step_time_float32 of the step on a Float32 TimeValue axis; the step order axis does not" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "seq", .default_dir);
    for ([_]f64{ 0.1, 0.2 }, 0..) |t, k| {
        const xml = try dataset_sequence.test013TimeVtuAlloc(gpa, "Float32", t);
        defer gpa.free(xml);
        var name_buf: [32]u8 = undefined;
        try tmp.dir.writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&name_buf, "seq/s_{d}.vtu", .{k + 1}), .data = xml });
    }
    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir_len = try tmp.dir.realPath(io, &dir_buf);
    const rest = try std.fmt.bufPrint(dir_buf[dir_len..], "{s}seq", .{std.fs.path.sep_str});
    var seq = try dataset_sequence.DatasetSequence.open(io, gpa, dir_buf[0 .. dir_len + rest.len]);
    defer seq.deinit();
    try seq.scanTimeSources(io);

    var cache: LayerStepCache = .{};
    defer cache.clear(gpa);
    _ = try cache.ensureStepLoaded(io, gpa, &seq, 1, null);
    try std.testing.expect(!cache.stats.step_time_float32);

    try seq.selectTimeAxis(seq.findTimeAxis("TimeValue") orelse return error.TestUnexpectedResult);
    _ = try cache.ensureStepLoaded(io, gpa, &seq, 1, null);
    try std.testing.expect(cache.stats.step_time_float32);
    try std.testing.expectEqual(@as(f64, @as(f32, 0.2)), cache.stats.step_time);
}

test "013 T047: computeComparisonPanesSplit follows the column widths set for the visible count, else it is computeComparisonPanes (FR-030, FR-031)" {
    // The default split and a split set for another count are the equal split, bit for bit.
    const two: PaneSplit = .{ .visible_count = 2, .col_fracs = .{ 0.25, 0.75, 0.0 } };
    for ([_]usize{ 1, 2, 3, 4, 5, 6, 7, 9 }) |n| {
        const want = computeComparisonPanes(1013.0, 611.0, n);
        const got = computeComparisonPanesSplit(1013.0, 611.0, n, .{});
        try std.testing.expectEqualDeep(want.slice(), got.slice());
        if (n != 2) try std.testing.expectEqualDeep(want.slice(), computeComparisonPanesSplit(1013.0, 611.0, n, two).slice());
    }
    // Two layers at 1 : 3.
    const g2 = computeComparisonPanesSplit(1280.0, 720.0, 2, two);
    try std.testing.expectEqual(@as(usize, 2), g2.count);
    try std.testing.expectEqual(PaneRect{ .x = 0, .y = 0, .w = 320, .h = 720 }, g2.panes[0].rect);
    try std.testing.expectEqual(PaneRect{ .x = 320, .y = 0, .w = 960, .h = 720 }, g2.panes[1].rect);
    // Four layers (2 x 2): both rows share the column widths.
    const four: PaneSplit = .{ .visible_count = 4, .col_fracs = .{ 0.6, 0.4, 0.0 } };
    const g4 = computeComparisonPanesSplit(1000.0, 800.0, 4, four);
    for ([_]usize{ 0, 2 }) |i| {
        try std.testing.expectApproxEqAbs(@as(f32, 600.0), g4.panes[i].rect.w, 1e-3);
        try std.testing.expectApproxEqAbs(@as(f32, 600.0), g4.panes[i + 1].rect.x, 1e-3);
        try std.testing.expectApproxEqAbs(@as(f32, 400.0), g4.panes[i + 1].rect.w, 1e-3);
    }
    try std.testing.expectApproxEqAbs(@as(f32, 400.0), g4.panes[2].rect.y, 1e-3);
}

test "013 FR-030: a change of the visible layer count (setVisible, addLayer, removeAt) goes back to the equal split at once; the same count keeps the widths" {
    const gpa = std.testing.allocator;
    var mgr: LayerManager = .{};
    defer mgr.deinit(gpa);
    _ = try testAddLayer(&mgr, gpa, 3, "a");
    _ = try testAddLayer(&mgr, gpa, 3, "b");
    const split: PaneSplit = .{ .visible_count = 2, .col_fracs = .{ 0.25, 0.75, 0.0 } };

    // Hidden and shown again with no frame in between: not the old 1 : 3.
    mgr.comparison.pane_split = split;
    try mgr.setVisible(1, false);
    try mgr.setVisible(1, true);
    try std.testing.expectEqual(PaneSplit{}, mgr.comparison.pane_split);
    // The same count (hiding a hidden layer, showing a shown one) keeps it.
    mgr.comparison.pane_split = split;
    try mgr.setVisible(1, true);
    try std.testing.expectEqual(split, mgr.comparison.pane_split);
    // A third layer, then removed again: equal.
    const c = try testAddLayer(&mgr, gpa, 3, "c");
    try std.testing.expectEqual(PaneSplit{}, mgr.comparison.pane_split);
    mgr.comparison.pane_split = .{ .visible_count = 3, .col_fracs = .{ 0.25, 0.75, 0.0 } };
    try std.testing.expect(mgr.removeById(gpa, c));
    try std.testing.expectEqual(PaneSplit{}, mgr.comparison.pane_split);
    // Removing a hidden layer keeps the count and the widths.
    _ = try testAddLayer(&mgr, gpa, 3, "d");
    try mgr.setVisible(2, false);
    mgr.comparison.pane_split = split;
    try mgr.removeAt(gpa, 2);
    try std.testing.expectEqual(split, mgr.comparison.pane_split);
}

test "013 T047: paneSplitDragged moves one divider, keeps both columns at least min_frac, and starts from equal for another count (FR-030)" {
    const eq3: f32 = 1.0 / 3.0;
    // Two layers: the divider follows the pointer.
    const a = paneSplitDragged(.{}, 2, 0, 0.3, 0.1);
    try std.testing.expect(a.activeFor(2));
    try std.testing.expect(!a.activeFor(3));
    try std.testing.expectApproxEqAbs(@as(f32, 0.3), a.col_fracs[0], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.7), a.col_fracs[1], 1e-6);
    // Not narrower than min_frac on either side.
    const left = paneSplitDragged(a, 2, 0, 0.01, 0.1);
    try std.testing.expectApproxEqAbs(@as(f32, 0.1), left.col_fracs[0], 1e-6);
    const right = paneSplitDragged(a, 2, 0, 1.5, 0.1);
    try std.testing.expectApproxEqAbs(@as(f32, 0.9), right.col_fracs[0], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.1), right.col_fracs[1], 1e-6);
    // Three columns (5 layers): the second divider moves only the last two columns.
    const b = paneSplitDragged(.{}, 5, 1, 0.9, 0.05);
    try std.testing.expectApproxEqAbs(eq3, b.col_fracs[0], 1e-6);
    try std.testing.expectApproxEqAbs(0.9 - eq3, b.col_fracs[1], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.1), b.col_fracs[2], 1e-6);
    // A split set for 2 layers starts again from equal for 5.
    const c = paneSplitDragged(a, 5, 0, 0.2, 0.05);
    try std.testing.expectApproxEqAbs(@as(f32, 0.2), c.col_fracs[0], 1e-6);
    try std.testing.expectApproxEqAbs(2.0 * eq3 - 0.2, c.col_fracs[1], 1e-6);
    try std.testing.expectApproxEqAbs(eq3, c.col_fracs[2], 1e-6);
    // One column (1 layer) or a divider past the last column: nothing to drag.
    try std.testing.expect(!paneSplitDragged(.{}, 1, 0, 0.3, 0.1).activeFor(1));
    try std.testing.expect(!paneSplitDragged(.{}, 2, 1, 0.3, 0.1).activeFor(2));
}

test "005 computeComparisonPanes, autoSpaceLayersX, localSlicePlane, and computeMeshStats" {
    const gpa = std.testing.allocator;

    const g2 = computeComparisonPanes(1280.0, 720.0, 2);
    try std.testing.expectEqual(@as(usize, 2), g2.count);
    try std.testing.expectEqual(@as(u32, 2), g2.cols);
    try std.testing.expectEqual(@as(u32, 1), g2.rows);
    try std.testing.expectApproxEqAbs(@as(f32, 640.0), g2.panes[0].rect.w, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 640.0), g2.panes[1].rect.x, 1e-3);

    const g4 = computeComparisonPanes(1000.0, 800.0, 4);
    try std.testing.expectEqual(@as(u32, 2), g4.cols);
    try std.testing.expectEqual(@as(u32, 2), g4.rows);
    try std.testing.expectEqual(@as(usize, 4), g4.count);

    // Local slice plane shifts d by dot(n, offset).
    const lp = localSlicePlane(.{ 1.0, 0.0, 0.0, -2.5 }, .{ 3.0, 4.0, 5.0 });
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), lp[3], 1e-5);

    // Auto-space separates overlapping layers cleanly along +X, and reset restores zero.
    var mgr: LayerManager = .{};
    defer mgr.deinit(gpa);
    _ = try testAddLayer(&mgr, gpa, 1, "a");
    _ = try testAddLayer(&mgr, gpa, 1, "b");
    mgr.layers.items[0].raw_bbox = .{ .min = .{ -1.0, -1.0, 0.0 }, .max = .{ 1.0, 1.0, 0.0 } };
    mgr.layers.items[1].raw_bbox = .{ .min = .{ -1.0, -1.0, 0.0 }, .max = .{ 1.0, 1.0, 0.0 } };
    mgr.autoSpaceLayersX();
    const b0 = shiftedBoundingBox(mgr.layers.items[0].raw_bbox, mgr.layers.items[0].appearance.offset);
    const b1 = shiftedBoundingBox(mgr.layers.items[1].raw_bbox, mgr.layers.items[1].appearance.offset);
    try std.testing.expect(b1.min[0] > b0.max[0]);
    mgr.resetLayerOffsets();
    try std.testing.expectEqual(@as(f32, 0.0), mgr.layers.items[1].appearance.offset[0]);

    // Mesh stats min / max / mean.
    var mesh = soa.SoaMesh{ .has_scalar = true };
    defer mesh.deinit(gpa);
    try mesh.appendVertex(gpa, .{ .x = 0, .y = 0, .z = 0, .scalar = 2.0 });
    try mesh.appendVertex(gpa, .{ .x = 1, .y = 0, .z = 0, .scalar = 4.0 });
    try mesh.appendVertex(gpa, .{ .x = 0, .y = 1, .z = 0, .scalar = 12.0 });
    const st = computeMeshStats(&mesh, 2, 10, 0.25);
    try std.testing.expect(st.has_scalar);
    try std.testing.expectApproxEqAbs(@as(f32, 2.0), st.scalar_min, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 12.0), st.scalar_max, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f64, 6.0), st.scalar_mean, 1e-9);
}

test "013 FR-025: computeMeshStats keeps a time that is not finite as it is (nan, inf), with and without finite scalars" {
    const gpa = std.testing.allocator;
    var with_scalar = soa.SoaMesh{ .has_scalar = true };
    defer with_scalar.deinit(gpa);
    try with_scalar.appendVertex(gpa, .{ .x = 0, .y = 0, .z = 0, .scalar = 2.0 });
    var no_scalar = soa.SoaMesh{ .has_scalar = true };
    defer no_scalar.deinit(gpa);
    try no_scalar.appendVertex(gpa, .{ .x = 0, .y = 0, .z = 0, .scalar = std.math.nan(f32) });
    for ([_]*const soa.SoaMesh{ &with_scalar, &no_scalar }) |mesh| {
        try std.testing.expect(std.math.isNan(computeMeshStats(mesh, 0, 2, std.math.nan(f64)).step_time));
        try std.testing.expectEqual(std.math.inf(f64), computeMeshStats(mesh, 0, 2, std.math.inf(f64)).step_time);
        try std.testing.expectEqual(-std.math.inf(f64), computeMeshStats(mesh, 0, 2, -std.math.inf(f64)).step_time);
        try std.testing.expectEqual(@as(f64, 0.25), computeMeshStats(mesh, 0, 2, 0.25).step_time);
    }
}

test "pin (refactor step 6): min_layer_opacity, max_layer_opacity, clampOpacity, LayerAppearance.sanitizedOffset, safeScalarRange" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    try std.testing.expectEqual(@as(f32, 0.05), min_layer_opacity);
    try std.testing.expectEqual(@as(f32, 1.0), max_layer_opacity);

    try std.testing.expectEqual(@as(f32, 0.05), clampOpacity(0.0));
    try std.testing.expectEqual(@as(f32, 0.05), clampOpacity(-3.0));
    try std.testing.expectEqual(@as(f32, 0.5), clampOpacity(0.5));
    try std.testing.expectEqual(@as(f32, 1.0), clampOpacity(2.0));
    try std.testing.expectEqual(@as(f32, 1.0), clampOpacity(std.math.nan(f32)));
    try std.testing.expectEqual(@as(f32, 1.0), clampOpacity(-std.math.inf(f32)));

    const app: LayerAppearance = .{ .offset = .{ 1.5, std.math.nan(f32), std.math.inf(f32) } };
    const off = app.sanitizedOffset();
    try std.testing.expectEqual(@as(f32, 1.5), off[0]);
    try std.testing.expectEqual(@as(f32, 0.0), off[1]);
    try std.testing.expectEqual(@as(f32, 0.0), off[2]);
    const finite_app: LayerAppearance = .{ .offset = .{ -2.0, 3.0, 4.0 } };
    try std.testing.expectEqual([3]f32{ -2.0, 3.0, 4.0 }, finite_app.sanitizedOffset());

    const swapped = safeScalarRange(.{ .min = 5.0, .max = 2.0 });
    try std.testing.expectEqual(@as(f32, 2.0), swapped.min);
    try std.testing.expectEqual(@as(f32, 5.0), swapped.max);
    const flat = safeScalarRange(.{ .min = 3.0, .max = 3.0 });
    try std.testing.expectEqual(@as(f32, 2.5), flat.min);
    try std.testing.expectEqual(@as(f32, 3.5), flat.max);
    const non_finite = safeScalarRange(.{ .min = std.math.nan(f32), .max = 1.0 });
    try std.testing.expectEqual(@as(f32, 0.0), non_finite.min);
    try std.testing.expectEqual(@as(f32, 1.0), non_finite.max);
    const ok = safeScalarRange(.{ .min = -1.0, .max = 4.0 });
    try std.testing.expectEqual(@as(f32, -1.0), ok.min);
    try std.testing.expectEqual(@as(f32, 4.0), ok.max);
}

test "pin (refactor step 6): LayerStepCache.clear drops the mesh and keys but keeps parse_count and stats" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    const gpa = std.testing.allocator;
    var cache: LayerStepCache = .{
        .cached_step = 4,
        .cached_scalar_idx = 1,
        .raw_bbox = .{ .min = .{ 0.0, 0.0, 0.0 }, .max = .{ 1.0, 1.0, 1.0 } },
        .stats = .{ .vertex_count = 3, .scalar_max = 9.0 },
        .parse_count = 7,
    };
    defer cache.clear(gpa);
    cache.mesh = soa.SoaMesh.empty;
    try cache.mesh.?.appendVertex(gpa, .{ .x = 0, .y = 0, .z = 0, .scalar = 1.0 });

    cache.clear(gpa);
    try std.testing.expect(cache.mesh == null);
    try std.testing.expectEqual(@as(?u32, null), cache.cached_step);
    try std.testing.expectEqual(@as(?usize, null), cache.cached_scalar_idx);
    try std.testing.expect(!cache.raw_bbox.isValid());
    try std.testing.expectEqual(std.math.inf(f32), cache.raw_bbox.min[0]);
    try std.testing.expectEqual(@as(u64, 7), cache.parse_count);
    try std.testing.expectEqual(@as(usize, 3), cache.stats.vertex_count);
    try std.testing.expectEqual(@as(f32, 9.0), cache.stats.scalar_max);

    // Clearing an already empty cache is a no-op.
    cache.clear(gpa);
    try std.testing.expect(cache.mesh == null);
    try std.testing.expectEqual(@as(u64, 7), cache.parse_count);
}

test "pin (refactor step 6): LayerStepCache.ensureStepLoaded parses once per step and re-parses on scalar reset" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "seq", .default_dir);
    try tmp.dir.writeFile(io, .{
        .sub_path = "seq/s_1.vtk",
        .data =
        \\# vtk DataFile Version 3.0
        \\S1
        \\ASCII
        \\DATASET POLYDATA
        \\POINTS 2 float
        \\0 0 0
        \\1 2 3
        \\POINT_DATA 2
        \\SCALARS temp float 1
        \\LOOKUP_TABLE default
        \\1.0 3.0
        \\
        ,
    });
    try tmp.dir.writeFile(io, .{
        .sub_path = "seq/s_2.vtk",
        .data =
        \\# vtk DataFile Version 3.0
        \\S2
        \\ASCII
        \\DATASET POLYDATA
        \\POINTS 3 float
        \\0 0 0
        \\2 0 0
        \\0 4 0
        \\POINT_DATA 3
        \\SCALARS temp float 1
        \\LOOKUP_TABLE default
        \\10.0 20.0 30.0
        \\
        ,
    });

    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir_len = try tmp.dir.realPath(io, &dir_buf);
    const rest = try std.fmt.bufPrint(dir_buf[dir_len..], "{s}seq", .{std.fs.path.sep_str});
    const dir_path = dir_buf[0 .. dir_len + rest.len];

    var seq = try DatasetSequence.open(io, gpa, dir_path);
    defer seq.deinit();
    try std.testing.expectEqual(@as(u32, 2), seq.stepCount());

    var cache: LayerStepCache = .{};
    defer cache.clear(gpa);

    // First load parses step 0.
    try std.testing.expect(try cache.ensureStepLoaded(io, gpa, &seq, 0, null));
    try std.testing.expectEqual(@as(u64, 1), cache.parse_count);
    try std.testing.expectEqual(@as(?u32, 0), cache.cached_step);
    try std.testing.expectEqual(@as(?usize, null), cache.cached_scalar_idx);
    try std.testing.expectEqual(@as(usize, 2), cache.stats.vertex_count);
    try std.testing.expect(cache.stats.has_scalar);
    try std.testing.expectEqual(@as(f32, 1.0), cache.stats.scalar_min);
    try std.testing.expectEqual(@as(f32, 3.0), cache.stats.scalar_max);
    try std.testing.expectEqual(@as(u32, 0), cache.stats.local_step);
    try std.testing.expectEqual(@as(u32, 2), cache.stats.step_count);
    try std.testing.expectEqual(@as(f64, 0.0), cache.stats.step_time);
    try std.testing.expectEqual([3]f32{ 0.0, 0.0, 0.0 }, cache.raw_bbox.min);
    try std.testing.expectEqual([3]f32{ 1.0, 2.0, 3.0 }, cache.raw_bbox.max);

    // Same step, same (null) scalar: served from the cache.
    try std.testing.expect(!try cache.ensureStepLoaded(io, gpa, &seq, 0, null));
    try std.testing.expectEqual(@as(u64, 1), cache.parse_count);

    // Projecting a named field does not re-parse.
    try std.testing.expect(!try cache.ensureStepLoaded(io, gpa, &seq, 0, 0));
    try std.testing.expectEqual(@as(u64, 1), cache.parse_count);
    try std.testing.expectEqual(@as(?usize, 0), cache.cached_scalar_idx);

    // Reverting to the default (null) scalar forces a fresh parse.
    try std.testing.expect(try cache.ensureStepLoaded(io, gpa, &seq, 0, null));
    try std.testing.expectEqual(@as(u64, 2), cache.parse_count);
    try std.testing.expectEqual(@as(?usize, null), cache.cached_scalar_idx);

    // Another step parses again and refreshes the stats.
    try std.testing.expect(try cache.ensureStepLoaded(io, gpa, &seq, 1, 0));
    try std.testing.expectEqual(@as(u64, 3), cache.parse_count);
    try std.testing.expectEqual(@as(?u32, 1), cache.cached_step);
    try std.testing.expectEqual(@as(?usize, 0), cache.cached_scalar_idx);
    try std.testing.expectEqual(@as(usize, 3), cache.stats.vertex_count);
    try std.testing.expectEqual(@as(f32, 10.0), cache.stats.scalar_min);
    try std.testing.expectEqual(@as(f32, 30.0), cache.stats.scalar_max);
    try std.testing.expectApproxEqAbs(@as(f64, 20.0), cache.stats.scalar_mean, 1e-9);
    try std.testing.expectEqual(@as(u32, 1), cache.stats.local_step);
    try std.testing.expectEqual(@as(f64, 1.0), cache.stats.step_time);
    try std.testing.expectEqual([3]f32{ 2.0, 4.0, 0.0 }, cache.raw_bbox.max);
}

test "pin (refactor step 6): ComparisonPaneGrid.slice returns the first count panes" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    const grid: ComparisonPaneGrid = computeComparisonPanes(900.0, 600.0, 3);
    const panes = grid.slice();
    try std.testing.expectEqual(@as(usize, 3), panes.len);
    try std.testing.expectEqual(@as(usize, 2), panes[2].visible_ordinal);
    try std.testing.expectEqual(@as(f32, 0.0), panes[2].rect.x);
    try std.testing.expectEqual(@as(f32, 300.0), panes[2].rect.y);
    try std.testing.expectEqual(@as(f32, 450.0), panes[2].rect.w);
    try std.testing.expectEqual(@as(f32, 300.0), panes[2].rect.h);
    try std.testing.expectEqual(@as(f32, 450.0), panes[1].rect.x);

    // Zero visible layers still yields one pane.
    const one: ComparisonPaneGrid = computeComparisonPanes(100.0, 50.0, 0);
    try std.testing.expectEqual(@as(usize, 1), one.slice().len);
    try std.testing.expectEqual(@as(f32, 100.0), one.slice()[0].rect.w);

    // A default grid with count 0 gives an empty slice.
    const empty_grid: ComparisonPaneGrid = .{ .count = 0 };
    try std.testing.expectEqual(@as(usize, 0), empty_grid.slice().len);
}

test "pin (refactor step 6): SlotSyncPlan.deinit frees the actions of a planned sync" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    const gpa = std.testing.allocator;
    var mgr: LayerManager = .{};
    defer mgr.deinit(gpa);
    _ = try testAddLayer(&mgr, gpa, 2, "only");

    var plan: SlotSyncPlan = try planSlotSync(gpa, &mgr, 3, false);
    try std.testing.expectEqual(@as(usize, 1), plan.target_slot_count);
    try std.testing.expectEqual(@as(usize, 2), plan.trim_slot_count);
    try std.testing.expectEqual(@as(usize, 1), plan.actions.len);
    try std.testing.expect(plan.unified_scalar_range == null);
    // std.testing.allocator reports a leak if deinit does not free `actions`.
    plan.deinit(gpa);

    var manual: SlotSyncPlan = .{
        .target_slot_count = 0,
        .trim_slot_count = 0,
        .unified_scalar_range = null,
        .slice_ref_bbox = .empty,
        .actions = try gpa.alloc(SlotSyncAction, 4),
    };
    try std.testing.expectEqual(@as(usize, 4), manual.actions.len);
    manual.deinit(gpa);
}

test "pin (refactor step 6): LayerManager.addLayer, activeLayerConst, setTintPaletteIndex, setTintRgb, nudgeOffsetX" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    const gpa = std.testing.allocator;
    var mgr: LayerManager = .{};
    defer mgr.deinit(gpa);

    try std.testing.expect(mgr.activeLayerConst() == null);

    {
        var seq0 = try testSequence(gpa, 4);
        errdefer seq0.deinit();
        try std.testing.expectEqual(@as(u32, 0), try mgr.addLayer(gpa, seq0, "alpha", "/data/alpha.vtk"));
    }
    {
        var seq1 = try testSequence(gpa, 1);
        errdefer seq1.deinit();
        try std.testing.expectEqual(@as(u32, 1), try mgr.addLayer(gpa, seq1, "beta", "/data/beta"));
    }
    try std.testing.expectEqual(@as(u32, 2), mgr.next_id);
    try std.testing.expectEqual(@as(usize, 2), mgr.layerCount());
    try std.testing.expectEqualStrings("alpha", mgr.layers.items[0].name);
    try std.testing.expectEqualStrings("/data/alpha.vtk", mgr.layers.items[0].source_path);
    try std.testing.expectEqual(@as(u8, 0), mgr.layers.items[0].appearance.tint_palette_idx);
    try std.testing.expectEqual(@as(u8, 1), mgr.layers.items[1].appearance.tint_palette_idx);
    try std.testing.expectEqual([3]f32{ 0.961, 0.620, 0.043 }, mgr.layers.items[1].appearance.tint_rgb);
    try std.testing.expectEqual(@as(u32, 4), mgr.layers.items[0].stats.step_count);
    try std.testing.expectEqual(@as(u32, 1), mgr.layers.items[1].stats.step_count);
    try std.testing.expectEqual(@as(f32, 1.0), mgr.layers.items[0].appearance.opacity);
    try std.testing.expectEqual(@as(u32, 0), mgr.global_step);

    try std.testing.expectEqual(@as(u32, 0), mgr.activeLayerConst().?.id);
    try mgr.setActive(1);
    try std.testing.expectEqual(@as(u32, 1), mgr.activeLayerConst().?.id);
    mgr.active_layer_index = 5;
    try std.testing.expect(mgr.activeLayerConst() == null);
    mgr.active_layer_index = 0;

    try mgr.setTintPaletteIndex(0, 8);
    try std.testing.expectEqual(@as(u8, 2), mgr.layers.items[0].appearance.tint_palette_idx);
    try std.testing.expectEqual([3]f32{ 0.063, 0.725, 0.506 }, mgr.layers.items[0].appearance.tint_rgb);
    try std.testing.expectError(error.IndexOutOfBounds, mgr.setTintPaletteIndex(2, 0));

    try mgr.setTintRgb(1, .{ -1.0, 2.0, std.math.nan(f32) });
    try std.testing.expectEqual([3]f32{ 0.0, 1.0, 0.5 }, mgr.layers.items[1].appearance.tint_rgb);
    // setTintRgb leaves tint_palette_idx untouched.
    try std.testing.expectEqual(@as(u8, 1), mgr.layers.items[1].appearance.tint_palette_idx);
    try std.testing.expectError(error.IndexOutOfBounds, mgr.setTintRgb(2, .{ 0.0, 0.0, 0.0 }));

    mgr.layers.items[0].appearance.offset = .{ std.math.nan(f32), 2.0, std.math.inf(f32) };
    try mgr.nudgeOffsetX(0, 1.5);
    try std.testing.expectEqual([3]f32{ 1.5, 2.0, 0.0 }, mgr.layers.items[0].appearance.offset);
    try mgr.nudgeOffsetX(0, -0.5);
    try std.testing.expectEqual([3]f32{ 1.0, 2.0, 0.0 }, mgr.layers.items[0].appearance.offset);
    try mgr.nudgeOffsetX(0, std.math.inf(f32));
    try std.testing.expectEqual([3]f32{ 1.0, 2.0, 0.0 }, mgr.layers.items[0].appearance.offset);
    try std.testing.expectError(error.IndexOutOfBounds, mgr.nudgeOffsetX(9, 1.0));
}

test "pin (refactor step 6): LayerManager.applyCommonScalarBySpec updates layers whose cached mesh has the field" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    const gpa = std.testing.allocator;
    var mgr: LayerManager = .{};
    defer mgr.deinit(gpa);
    _ = try testAddLayer(&mgr, gpa, 1, "a");
    _ = try testAddLayer(&mgr, gpa, 1, "b");
    _ = try testAddLayer(&mgr, gpa, 1, "c");

    // Layer 0: [cell:pressure, point:temp]; layer 1: [point:temp]; layer 2: no cached mesh.
    mgr.layers.items[0].step_cache.mesh = soa.SoaMesh.empty;
    const m0 = &mgr.layers.items[0].step_cache.mesh.?;
    try m0.appendVertex(gpa, .{ .x = 0, .y = 0, .z = 0, .scalar = 0.0 });
    _ = try m0.addScalarField(gpa, .cell, "pressure", &.{});
    _ = try m0.addScalarField(gpa, .point, "temp", &.{5.0});

    mgr.layers.items[1].step_cache.mesh = soa.SoaMesh.empty;
    const m1 = &mgr.layers.items[1].step_cache.mesh.?;
    try m1.appendVertex(gpa, .{ .x = 0, .y = 0, .z = 0, .scalar = 0.0 });
    _ = try m1.addScalarField(gpa, .point, "temp", &.{6.0});

    // Hidden layers are updated too.
    try mgr.setVisible(1, false);
    for (0..3) |i| try mgr.markUploaded(i, 0);

    try std.testing.expectEqual(@as(usize, 2), mgr.applyCommonScalarBySpec("temp"));
    try std.testing.expectEqual(@as(?usize, 1), mgr.layers.items[0].active_scalar_idx);
    try std.testing.expectEqual(@as(?u32, null), mgr.layers.items[0].uploaded_step);
    try std.testing.expectEqual(@as(?usize, 0), mgr.layers.items[1].active_scalar_idx);
    try std.testing.expectEqual(@as(?u32, null), mgr.layers.items[1].uploaded_step);
    try std.testing.expectEqual(@as(?usize, null), mgr.layers.items[2].active_scalar_idx);
    try std.testing.expectEqual(@as(?u32, 0), mgr.layers.items[2].uploaded_step);

    // Re-applying the same field counts the layers but keeps their upload record.
    try mgr.markUploaded(0, 0);
    try std.testing.expectEqual(@as(usize, 2), mgr.applyCommonScalarBySpec("point:temp"));
    try std.testing.expectEqual(@as(?u32, 0), mgr.layers.items[0].uploaded_step);

    try std.testing.expectEqual(@as(usize, 1), mgr.applyCommonScalarBySpec("cell:pressure"));
    try std.testing.expectEqual(@as(?usize, 0), mgr.layers.items[0].active_scalar_idx);
    try std.testing.expectEqual(@as(?u32, null), mgr.layers.items[0].uploaded_step);
    try std.testing.expectEqual(@as(?usize, 0), mgr.layers.items[1].active_scalar_idx);

    try std.testing.expectEqual(@as(usize, 0), mgr.applyCommonScalarBySpec("missing"));
    try std.testing.expectEqual(@as(?usize, 0), mgr.layers.items[0].active_scalar_idx);
}

test "pin (refactor step 6): LayerManager.unifiedVisibleScalarRange, effectiveLayerScalarRange, unionVisibleShiftedBBox" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    const gpa = std.testing.allocator;
    var mgr: LayerManager = .{};
    defer mgr.deinit(gpa);

    // No layers.
    try std.testing.expect(mgr.unifiedVisibleScalarRange() == null);
    const none = mgr.effectiveLayerScalarRange(0);
    try std.testing.expectEqual(@as(f32, 0.0), none.min);
    try std.testing.expectEqual(@as(f32, 1.0), none.max);
    try std.testing.expect(!mgr.unionVisibleShiftedBBox().isValid());

    _ = try testAddLayer(&mgr, gpa, 1, "a");
    _ = try testAddLayer(&mgr, gpa, 1, "b");
    _ = try testAddLayer(&mgr, gpa, 1, "c");
    _ = try testAddLayer(&mgr, gpa, 1, "d");
    const unit: soa.BoundingBox = .{ .min = .{ 0.0, 0.0, 0.0 }, .max = .{ 1.0, 1.0, 1.0 } };

    mgr.layers.items[0].stats = .{ .has_scalar = true, .scalar_min = 0.0, .scalar_max = 10.0 };
    mgr.layers.items[0].raw_bbox = unit;
    mgr.layers.items[0].appearance.offset = .{ 2.0, 0.0, 0.0 };

    mgr.layers.items[1].stats = .{ .has_scalar = true, .scalar_min = -5.0, .scalar_max = 3.0 };
    mgr.layers.items[1].raw_bbox = .{ .min = .{ -10.0, -10.0, -10.0 }, .max = .{ 10.0, 10.0, 10.0 } };
    mgr.layers.items[1].visible = false;

    mgr.layers.items[2].stats = .{ .has_scalar = true, .scalar_min = 4.0, .scalar_max = 4.0 };
    mgr.layers.items[2].raw_bbox = unit;
    mgr.layers.items[2].appearance.offset = .{ 0.0, -3.0, 0.0 };

    // Layer 3: visible with a non-finite range and an invalid bbox.
    mgr.layers.items[3].stats = .{ .has_scalar = true, .scalar_min = std.math.nan(f32), .scalar_max = 100.0 };

    const unified = mgr.unifiedVisibleScalarRange().?;
    try std.testing.expectEqual(@as(f32, 0.0), unified.min);
    try std.testing.expectEqual(@as(f32, 10.0), unified.max);

    // global_unified: every index (even hidden or out of range) maps to the unified range.
    const g1 = mgr.effectiveLayerScalarRange(1);
    try std.testing.expectEqual(@as(f32, 0.0), g1.min);
    try std.testing.expectEqual(@as(f32, 10.0), g1.max);
    const g9 = mgr.effectiveLayerScalarRange(9);
    try std.testing.expectEqual(@as(f32, 0.0), g9.min);
    try std.testing.expectEqual(@as(f32, 10.0), g9.max);

    mgr.comparison.color_scale = .per_layer;
    const p1 = mgr.effectiveLayerScalarRange(1);
    try std.testing.expectEqual(@as(f32, -5.0), p1.min);
    try std.testing.expectEqual(@as(f32, 3.0), p1.max);
    const p2 = mgr.effectiveLayerScalarRange(2);
    try std.testing.expectEqual(@as(f32, 3.5), p2.min);
    try std.testing.expectEqual(@as(f32, 4.5), p2.max);
    const p3 = mgr.effectiveLayerScalarRange(3);
    try std.testing.expectEqual(@as(f32, 0.0), p3.min);
    try std.testing.expectEqual(@as(f32, 1.0), p3.max);
    const p9 = mgr.effectiveLayerScalarRange(9);
    try std.testing.expectEqual(@as(f32, 0.0), p9.min);
    try std.testing.expectEqual(@as(f32, 1.0), p9.max);

    // Union of visible shifted boxes: layer 0 at x+2, layer 2 at y-3 (hidden layer 1 ignored).
    const ub = mgr.unionVisibleShiftedBBox();
    try std.testing.expectEqual([3]f32{ 0.0, -3.0, 0.0 }, ub.min);
    try std.testing.expectEqual([3]f32{ 3.0, 1.0, 1.0 }, ub.max);

    // No visible scalar layer: global_unified falls back to the layer's own range.
    mgr.comparison.color_scale = .global_unified;
    for (mgr.layers.items) |*layer| layer.visible = false;
    try std.testing.expect(mgr.unifiedVisibleScalarRange() == null);
    const fb = mgr.effectiveLayerScalarRange(1);
    try std.testing.expectEqual(@as(f32, -5.0), fb.min);
    try std.testing.expectEqual(@as(f32, 3.0), fb.max);
    try std.testing.expect(!mgr.unionVisibleShiftedBBox().isValid());
}

test "013 T042 the swatches are the 10 colors of contracts 9 with every auto tint; the auto tints stay 6 in their order (FR-026)" {
    try std.testing.expectEqual(@as(usize, 10), studio_swatch_palette.len);
    try std.testing.expectEqual(@as(usize, 6), studio_tint_palette.len);
    for (studio_tint_palette) |auto| {
        var found = false;
        for (studio_swatch_palette) |sw| {
            if (std.meta.eql(sw, auto)) found = true;
        }
        try std.testing.expect(found);
    }
    // Black, gray, brown and white are new.
    try std.testing.expect(studio_swatch_palette[1][0] < 0.1);
    try std.testing.expect(studio_swatch_palette[8][0] > 0.95);

    const gpa = std.testing.allocator;
    var mgr: LayerManager = .{};
    defer mgr.deinit(gpa);
    for (0..7) |_| _ = try testAddLayer(&mgr, gpa, 1, "a.vtk");
    for (mgr.layers.items, 0..) |l, i| {
        try std.testing.expectEqual(studio_tint_palette[i % 6], l.appearance.tint_rgb);
    }
    try mgr.setTintSwatchIndex(0, 1);
    try std.testing.expectEqual(studio_swatch_palette[1], mgr.layers.items[0].appearance.tint_rgb);
    try std.testing.expectEqual(@as(u8, 0), mgr.layers.items[0].appearance.tint_palette_idx);
    try mgr.setTintSwatchIndex(1, 12);
    try std.testing.expectEqual(studio_swatch_palette[2], mgr.layers.items[1].appearance.tint_rgb);
    try std.testing.expectError(error.IndexOutOfBounds, mgr.setTintSwatchIndex(7, 0));
}

test "015 FR-009: Layer.seq_gen starts at 0 and increments on every replaceSeq" {
    const gpa = std.testing.allocator;
    var mgr: LayerManager = .{};
    defer mgr.deinit(gpa);

    _ = try testAddLayer(&mgr, gpa, 2, "a.vtk");
    try std.testing.expectEqual(@as(u64, 0), mgr.layers.items[0].seq_gen);

    const new_seq1 = try testSequence(gpa, 3);
    try mgr.replaceSeq(gpa, 0, new_seq1, null);
    try std.testing.expectEqual(@as(u64, 1), mgr.layers.items[0].seq_gen);

    const new_seq2 = try testSequence(gpa, 1);
    try mgr.replaceSeq(gpa, 0, new_seq2, null);
    try std.testing.expectEqual(@as(u64, 2), mgr.layers.items[0].seq_gen);
}

test "018 FR-001/FR-004: time_value union timeline, Float32 canonical equality, pre-start hiding, mode switch, and 3-axis nudge" {
    const gpa = std.testing.allocator;
    var mgr: LayerManager = .{};
    defer mgr.deinit(gpa);

    // Layer 0: Float64 [0.0, 0.1, 0.2, 0.3]
    var seq_a = try testSequence(gpa, 4);
    seq_a.entries[0].time_value = 0.0;
    seq_a.entries[1].time_value = 0.1;
    seq_a.entries[2].time_value = 0.2;
    seq_a.entries[3].time_value = 0.3;
    _ = try mgr.addLayer(gpa, seq_a, "a", "a");
    mgr.layers.items[0].stats = .{ .has_scalar = true, .scalar_min = 0.0, .scalar_max = 10.0 };
    mgr.layers.items[0].raw_bbox = .{ .min = .{ 0, 0, 0 }, .max = .{ 1, 1, 1 } };

    // Layer 1: Float32-sourced [0.1, 0.2] -> starts at 0.1 (pre-start hidden at t=0.0!)
    // and Float32 0.1 must unify with Float64 0.1.
    var seq_b = try testSequence(gpa, 2);
    seq_b.entries[0].time_value = @as(f64, @as(f32, 0.1));
    seq_b.entries[0].time_float32 = true;
    seq_b.entries[1].time_value = @as(f64, @as(f32, 0.2));
    seq_b.entries[1].time_float32 = true;
    _ = try mgr.addLayer(gpa, seq_b, "b", "b");
    mgr.layers.items[1].stats = .{ .has_scalar = true, .scalar_min = -50.0, .scalar_max = 100.0 };
    mgr.layers.items[1].raw_bbox = .{ .min = .{ 10, 0, 0 }, .max = .{ 20, 1, 1 } };

    // Layer 2: NaN-only + missing axis fallback.
    var seq_c = try testSequence(gpa, 2);
    seq_c.entries[0].time_value = std.math.nan(f64);
    seq_c.entries[1].time_value = std.math.inf(f64);
    _ = try mgr.addLayer(gpa, seq_c, "c", "c");

    // Default is step_index.
    try std.testing.expectEqual(TimeSyncMode.step_index, mgr.comparison.time_sync);
    try std.testing.expectEqual(@as(u32, 4), mgr.globalTotalSteps());

    // Switch from step 1 of layer 0 (t=0.1) to time_value -> union = [0.0, 0.1, 0.2, 0.3] (NOT 5 or 6!).
    mgr.setGlobalStep(1);
    const landed = try mgr.setTimeSyncMode(gpa, .time_value);
    try std.testing.expectEqual(@as(u32, 4), mgr.globalTotalSteps());
    try std.testing.expectEqual(@as(u32, 1), landed);
    try std.testing.expectEqual(@as(?f64, 0.1), mgr.timelineTimeAt(1));

    // At t=0.0: layer 1 is pre-start hidden (visible flag stays ON, excluded from unified scale & bbox).
    mgr.setGlobalStep(0);
    try std.testing.expect(mgr.layers.items[1].visible);
    try std.testing.expect(mgr.layers.items[1].pre_start_hidden);
    try std.testing.expectEqual(@as(?u32, 0), mgr.resolveLocalStep(0, 0));
    try std.testing.expectEqual(@as(?u32, null), mgr.resolveLocalStep(1, 0));
    try std.testing.expectEqual(@as(?u32, 0), mgr.resolveLocalStep(2, 0)); // NaN-only fallback
    const ur0 = mgr.unifiedVisibleScalarRange().?;
    try std.testing.expectEqual(@as(f32, 0.0), ur0.min);
    try std.testing.expectEqual(@as(f32, 10.0), ur0.max);
    try std.testing.expectEqual(@as(f32, 1.0), mgr.unionVisibleShiftedBBox().max[0]);

    var plan0 = try planSlotSync(gpa, &mgr, 3, false);
    defer plan0.deinit(gpa);
    try std.testing.expect(plan0.actions[0].visible);
    try std.testing.expect(!plan0.actions[1].visible);
    try std.testing.expectEqual(@as(usize, 3), mgr.visibleLayerCount()); // Side-by-Side panes stay allocated

    // At t=0.1: layer 1 becomes active at step 0 (Float32 == Float64!).
    mgr.setGlobalStep(1);
    try std.testing.expect(!mgr.layers.items[1].pre_start_hidden);
    try std.testing.expectEqual(@as(?u32, 0), mgr.resolveLocalStep(1, 1));
    try std.testing.expectEqual(@as(f32, 100.0), mgr.unifiedVisibleScalarRange().?.max);

    // At t=0.3: layer 1 holds tail step 1.
    mgr.setGlobalStep(3);
    try std.testing.expectEqual(@as(?u32, 1), mgr.resolveLocalStep(1, 3));

    // Switch back to step_index follows active layer's local step (3).
    const back = try mgr.setTimeSyncMode(gpa, .step_index);
    try std.testing.expectEqual(@as(u32, 3), back);
    try std.testing.expect(!mgr.layers.items[1].pre_start_hidden);

    // 3-axis offset nudge + reset.
    try mgr.nudgeOffsetAxis(0, 0, 1.0);
    try mgr.nudgeOffsetAxis(0, 1, -2.5);
    try mgr.nudgeOffsetAxis(0, 2, 3.25);
    try std.testing.expectEqual([3]f32{ 1.0, -2.5, 3.25 }, mgr.layers.items[0].appearance.offset);
    mgr.resetLayerOffsets();
    try std.testing.expectEqual([3]f32{ 0.0, 0.0, 0.0 }, mgr.layers.items[0].appearance.offset);
}

/// `testSequence` with `times` as the time values of its steps.
fn testTimedSequence(gpa: std.mem.Allocator, times: []const f64) !DatasetSequence {
    const seq = try testSequence(gpa, @intCast(times.len));
    for (seq.entries, times) |*entry, t| entry.time_value = t;
    return seq;
}

test "027 US4-1/US4-3: replacing or removing a layer counts the time timeline again" {
    const gpa = std.testing.allocator;
    var mgr: LayerManager = .{};
    defer mgr.deinit(gpa);
    _ = try mgr.addLayer(gpa, try testTimedSequence(gpa, &.{ 0.0, 2.0, 4.0 }), "a", "a");
    _ = try mgr.addLayer(gpa, try testTimedSequence(gpa, &.{ 1.0, 3.0, 5.0, 7.0 }), "b", "b");
    _ = try mgr.setTimeSyncMode(gpa, .time_value);
    try std.testing.expectEqual(@as(u32, 7), mgr.globalTotalSteps());

    mgr.setGlobalStep(6);
    try mgr.replaceSeq(gpa, 1, try testTimedSequence(gpa, &.{ 1.0, 3.0 }), null);
    try std.testing.expectEqual(@as(u32, 5), mgr.globalTotalSteps());
    try std.testing.expectEqual(@as(u32, 4), mgr.global_step);
    try std.testing.expectEqual(@as(?f64, 4.0), mgr.timelineTimeAt(4));

    try mgr.removeAt(gpa, 1);
    try std.testing.expectEqual(@as(u32, 3), mgr.globalTotalSteps());
    try std.testing.expectEqual(@as(u32, 2), mgr.global_step);

    // Step sync has no time timeline.
    _ = try mgr.setTimeSyncMode(gpa, .step_index);
    try mgr.replaceSeq(gpa, 0, try testTimedSequence(gpa, &.{ 0.0, 0.0, 0.0, 0.0 }), null);
    try std.testing.expectEqual(@as(u32, 4), mgr.globalTotalSteps());
    try std.testing.expectEqual(@as(u32, 2), mgr.global_step);
}

test "027 US4: a time timeline that runs out of memory is empty, not cut short" {
    const gpa = std.testing.allocator;
    var mgr: LayerManager = .{};
    defer mgr.deinit(gpa);
    var times: [100]f64 = undefined;
    for (&times, 0..) |*t, i| t.* = @floatFromInt(i);
    _ = try mgr.addLayer(gpa, try testTimedSequence(gpa, &times), "a", "a");
    _ = try mgr.setTimeSyncMode(gpa, .time_value);
    mgr.time_timeline.clearAndFree(gpa);

    // The first block of the list fits, the next one does not.
    var failing: std.testing.FailingAllocator = .init(gpa, .{ .fail_index = 1, .resize_fail_index = 0 });
    try std.testing.expectError(error.OutOfMemory, mgr.rebuildTimeTimeline(failing.allocator()));
    try std.testing.expectEqual(@as(usize, 0), mgr.time_timeline.items.len);
    try std.testing.expectEqual(@as(u32, 100), mgr.globalTotalSteps());
}

test "027 US6: the step nearest to a time is the earlier one of two as near" {
    const gpa = std.testing.allocator;
    var mgr: LayerManager = .{};
    defer mgr.deinit(gpa);
    try std.testing.expectEqual(null, mgr.nearestTimelineStep(0.0));
    try mgr.time_timeline.appendSlice(gpa, &.{ 0.0, 1.0, 4.0 });
    for ([_]f64{ -1.0, 0.0, 0.5, 0.75, 1.0, 2.5, 3.0, 9.0 }, [_]u32{ 0, 0, 0, 1, 1, 1, 2, 2 }) |time, step| {
        try std.testing.expectEqual(@as(?u32, step), mgr.nearestTimelineStep(time));
    }
}

test "028: a layer taken out and put back leaves the layers as they were" {
    const gpa = std.testing.allocator;
    for (0..3) |index| {
        errdefer std.debug.print("layer {d}\n", .{index});
        var mgr: LayerManager = .{};
        defer mgr.deinit(gpa);
        for ([_][]const u8{ "a", "b", "c" }, 0..) |name, i| {
            const start: f64 = @floatFromInt(i);
            _ = try mgr.addLayer(gpa, try testTimedSequence(gpa, &.{ start, start + 0.5, start + 10.0 }), name, name);
        }
        _ = try mgr.setTimeSyncMode(gpa, .time_value);
        try mgr.setActive(index);
        const total = mgr.globalTotalSteps();
        try std.testing.expectEqual(@as(u32, 9), total);

        const taken = try mgr.takeAt(gpa, index);
        try std.testing.expectEqual(@as(usize, 2), mgr.layerCount());
        try std.testing.expectEqual(@as(u32, 6), mgr.globalTotalSteps());

        mgr.putBack(index, taken, index);
        try std.testing.expectEqual(index, mgr.active_layer_index);
        for ([_][]const u8{ "a", "b", "c" }, mgr.layers.items) |name, *layer| try std.testing.expectEqualStrings(name, layer.name);
        try std.testing.expectEqual(total, mgr.globalTotalSteps());
        try mgr.rebuildTimeTimeline(gpa);
        try std.testing.expectEqual(total, mgr.globalTotalSteps());
    }
}

const Test028Order = enum { ascending, descending, shuffled };

/// Layers `a` (0, 1, ...) and `b` (0.5, 1.5, ...) with `n` finite times in
/// all, so step `s` of the time timeline is `s / 2`. Each also has the three
/// times that are not finite. `repeats` gives times again, those of the layer
/// and of the other one, which add no step.
fn test028AddLayers(mgr: *LayerManager, gpa: std.mem.Allocator, n: u32, order: Test028Order, repeats: bool) !void {
    var prng: std.Random.DefaultPrng = .init(28);
    for ([_][]const u8{ "a", "b" }, 0..) |name, k| {
        const shift = 0.5 * @as(f64, @floatFromInt(k));
        var times: std.ArrayList(f64) = .empty;
        defer times.deinit(gpa);
        for (0..(n + 1 - k) / 2) |i| try times.append(gpa, @as(f64, @floatFromInt(i)) + shift);
        if (repeats) {
            for (0..(n + 1 - k) / 2) |i| {
                if (i % 7 == 0) try times.append(gpa, @as(f64, @floatFromInt(i)) + shift);
            }
            for (0..(n + k) / 2) |i| {
                if (i % 5 == 0) try times.append(gpa, @as(f64, @floatFromInt(i)) + 0.5 - shift);
            }
        }
        try times.appendSlice(gpa, &.{ std.math.nan(f64), std.math.inf(f64), -std.math.inf(f64) });
        switch (order) {
            .ascending => {},
            .descending => std.mem.reverse(f64, times.items),
            .shuffled => prng.random().shuffle(f64, times.items),
        }
        _ = try mgr.addLayer(gpa, try testTimedSequence(gpa, times.items), name, name);
    }
    mgr.comparison.time_sync = .time_value;
}

/// The total and the time of the steps are those of `test028AddLayers(n)`.
/// With many steps, only those around a multiple of 4,096 and the last one,
/// and every `stride`-th.
fn test028ExpectTimes(mgr: *const LayerManager, n: u32, stride: u32) !void {
    if (n == 0) {
        var most: u32 = 1;
        for (mgr.layers.items) |*layer| most = @max(most, layer.seq.stepCount());
        try std.testing.expectEqual(most, mgr.globalTotalSteps());
        return std.testing.expectEqual(null, mgr.timelineTimeAt(0));
    }
    try std.testing.expectEqual(n, mgr.globalTotalSteps());
    for (0..n + 2) |i| {
        const step: u32 = @intCast(i);
        if (n > 64 and step % stride != 0 and (step + 2) % 4096 > 3 and step + 2 < n) continue;
        errdefer std.debug.print("step {d}\n", .{step});
        try std.testing.expectEqual(@as(?f64, 0.5 * @as(f64, @floatFromInt(@min(step, n - 1)))), mgr.timelineTimeAt(step));
    }
    try std.testing.expectEqual(mgr.timelineTimeAt(n - 1), mgr.timelineTimeAt(std.math.maxInt(u32)));
}

/// `test028ExpectTimes` with the time timeline, and without it.
fn test028ExpectSameWithoutList(gpa: std.mem.Allocator, n: u32, order: Test028Order, repeats: bool, stride: u32) !void {
    errdefer std.debug.print("{d} times, {s}, repeats {}\n", .{ n, @tagName(order), repeats });
    var mgr: LayerManager = .{};
    defer mgr.deinit(gpa);
    try test028AddLayers(&mgr, gpa, n, order, repeats);
    try mgr.rebuildTimeTimeline(gpa);
    try std.testing.expectEqual(@as(usize, n), mgr.time_timeline.items.len);
    try test028ExpectTimes(&mgr, n, stride);
    mgr.time_timeline.clearRetainingCapacity();
    errdefer std.debug.print("without the time timeline\n", .{});
    try test028ExpectTimes(&mgr, n, stride);
}

test "028 US5-2: the total and the times are the same without the time timeline, for any number of times (FR-010)" {
    for ([_]u32{ 0, 1, 4096, 4097, 8192, 8193 }) |n| {
        try test028ExpectSameWithoutList(std.testing.allocator, n, .ascending, false, 997);
    }
}

test "028 US5: a time given twice or out of order is one step without the time timeline (FR-010)" {
    const gpa = std.testing.allocator;
    for ([_]Test028Order{ .ascending, .descending, .shuffled }) |order| {
        for ([_]u32{ 0, 1, 2, 5, 64 }) |n| {
            try test028ExpectSameWithoutList(gpa, n, order, false, 1);
            try test028ExpectSameWithoutList(gpa, n, order, true, 1);
        }
    }
    // Slow out of order: few steps.
    try test028ExpectSameWithoutList(gpa, 4096, .ascending, true, 997);
    try test028ExpectSameWithoutList(gpa, 8193, .ascending, true, 997);
    try test028ExpectSameWithoutList(gpa, 4097, .descending, false, 4096);
    try test028ExpectSameWithoutList(gpa, 8193, .shuffled, true, 4096);
}

test "028 US5: a Float32 time and the same Float64 time are one step without the time timeline" {
    const gpa = std.testing.allocator;
    var mgr: LayerManager = .{};
    defer mgr.deinit(gpa);
    // 0.1 and 0.3 read as Float32 and widened, and 0.1 and 0.2 as Float64.
    _ = try mgr.addLayer(gpa, try testTimedSequence(gpa, &.{ @as(f32, 0.1), @as(f32, 0.3) }), "a", "a");
    for (mgr.layers.items[0].seq.entries) |*entry| entry.time_float32 = true;
    _ = try mgr.addLayer(gpa, try testTimedSequence(gpa, &.{ 0.1, 0.2 }), "b", "b");
    mgr.comparison.time_sync = .time_value;
    for (0..2) |pass| {
        if (pass == 0) try mgr.rebuildTimeTimeline(gpa) else mgr.time_timeline.clearRetainingCapacity();
        try std.testing.expectEqual(@as(u32, 3), mgr.globalTotalSteps());
        for ([_]f64{ 0.1, 0.2, 0.3 }, 0..) |time, step| {
            try std.testing.expectEqual(@as(?f64, time), mgr.timelineTimeAt(@intCast(step)));
        }
    }
}

test "028 US5: a time timeline without memory still syncs by time (FR-010)" {
    const gpa = std.testing.allocator;
    var mgr: LayerManager = .{};
    defer mgr.deinit(gpa);
    try test028AddLayers(&mgr, gpa, 4097, .ascending, false);
    try mgr.rebuildTimeTimeline(gpa);
    mgr.time_timeline.clearAndFree(gpa);

    var failing: std.testing.FailingAllocator = .init(gpa, .{ .fail_index = 0, .resize_fail_index = 0 });
    try std.testing.expectError(error.OutOfMemory, mgr.rebuildTimeTimeline(failing.allocator()));
    try std.testing.expectEqual(@as(usize, 0), mgr.time_timeline.items.len);
    // Not the 2,052 steps of `a`.
    try test028ExpectTimes(&mgr, 4097, 997);
    // The last step is the time 2,048 of `a`; `b` ends at 2,047.5.
    mgr.setGlobalStep(4096);
    try std.testing.expectEqual(@as(u32, 4096), mgr.global_step);
    try std.testing.expectEqual(@as(?u32, 2048), mgr.resolveLocalStep(0, 4096));
    try std.testing.expectEqual(@as(?u32, 2047), mgr.resolveLocalStep(1, 4096));
}
