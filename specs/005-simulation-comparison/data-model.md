# Data Model: `005-simulation-comparison`

**Created**: 2026-12-11  
**Baseline**: `specs/004-ux-and-layers/data-model.md`

---

## 1. Comparison View Configuration (`src/data/layer_manager.zig` & `src/ui/studio_overlay.zig`)

```zig
/// How multiple visible layers are arranged in the 3D viewport (FR-011).
pub const ComparisonLayoutMode = enum {
    /// All visible layers share one 3D viewport (classic overlay + opacity/offset).
    overlay,
    /// Viewport is split into synchronized panes (1 pane per visible layer) with
    /// shared camera orientation and synchronized timeline step.
    side_by_side,
};

/// How scalar color mapping ranges are computed across visible layers (FR-010).
pub const ColorScaleMode = enum {
    /// Default: unify [min, max] across all visible layers that have active scalars
    /// so identical colors represent identical physical values.
    global_unified,
    /// Each layer maps its own local [min, max]; colorbar follows the active layer.
    per_layer,
};

/// Per-layer coloring source (FR-012).
pub const LayerColorMode = enum {
    /// Scientific colormap (Viridis) driven by the layer's scalar field.
    scalar_colormap,
    /// Solid distinguishing tint color (`tint_rgb`), ideal for geometric overlay comparison.
    solid_tint,
};

pub const ComparisonConfig = struct {
    layout: ComparisonLayoutMode = .overlay,
    color_scale: ColorScaleMode = .global_unified,
    show_compare_hud: bool = true,
};
```

### Default Palette for Auto-Assigned Layer Tints (`FR-012`)

When a new layer is added, its default `tint_rgb` is picked round-robin from a high-contrast, colorblind-conscious Pro Studio palette:
0. Studio Blue: `{ 0.231, 0.510, 0.965 }` (`#3B82F6`)
1. Warm Amber: `{ 0.961, 0.620, 0.043 }` (`#F59E0B`)
2. Emerald: `{ 0.063, 0.725, 0.506 }` (`#10B981`)
3. Coral Rose: `{ 0.957, 0.247, 0.369 }` (`#F43F5E`)
4. Violet: `{ 0.545, 0.361, 0.965 }` (`#8B5CF6`)
5. Cyan: `{ 0.024, 0.714, 0.831 }` (`#06B6D4`)

---

## 2. Per-Layer Appearance, Statistics & Step Cache (`src/data/layer_manager.zig`)

```zig
pub const LayerAppearance = struct {
    /// Clamped to [0.05, 1.0]. Values < 0.999 use the alpha-blended render pass.
    opacity: f32 = 1.0,
    color_mode: LayerColorMode = .scalar_colormap,
    tint_rgb: [3]f32 = .{ 0.231, 0.510, 0.965 },
    /// World-space translation offset applied to this layer (FR-013).
    offset: [3]f32 = .{ 0.0, 0.0, 0.0 },
};

/// Per-layer summary statistics for the Comparison HUD & MCP snapshot (FR-014).
pub const LayerStats = struct {
    has_scalar: bool = false,
    scalar_min: f32 = 0.0,
    scalar_max: f32 = 0.0,
    scalar_mean: f64 = 0.0,
    vertex_count: usize = 0,
    cell_count: usize = 0,
    local_step: u32 = 0,
    step_count: u32 = 1,
    step_time: f64 = 0.0,
};

/// Single-step parsed mesh cache owned per extra layer (FR-004 / A4).
/// Invalidated on step change, layer removal/replacement, or scalar reset.
pub const LayerStepCache = struct {
    cached_step: ?u32 = null,
    cached_scalar_id: ?[]u8 = null,
    mesh: ?soa.SoaMesh = null,
};
```

### Additions to `Layer` (`src/data/layer_manager.zig`)
- `appearance: LayerAppearance = .{}`
- `stats: LayerStats = .{}`
- `step_cache: LayerStepCache = .{}`

### Additions to `LayerRowView` (`src/ui/studio_overlay.zig`)
- `opacity: f32`
- `color_mode: LayerColorMode`
- `tint_rgb: [3]f32`
- `offset: [3]f32`
- `stats: LayerStats`

---

## 3. Pure Slot Synchronization Plan (`planSlotSync`, `FR-003` / A3)

Shared by `src/render/vk_context.zig`, `src/export/video_exporter.zig`, and `src/mcp/server.zig`:

```zig
pub const SlotSyncAction = struct {
    layer_index: usize,
    visible: bool,
    target_step: u32,
    needs_mesh_upload: bool,
    effective_scalar_range: soa.ScalarRange,
    appearance: LayerAppearance,
};

pub const SlotSyncPlan = struct {
    /// Number of GPU slots that should exist (`layers.len`).
    target_slot_count: usize,
    /// Trailing GPU slots to release (`existing_slots - layers.len`, or 0).
    trim_slot_count: usize,
    /// Unified scalar range across all visible layers (used when `global_unified`).
    unified_scalar_range: ?soa.ScalarRange,
    /// Active slice reference bounding box (union of all visible shifted bboxes).
    slice_ref_bbox: ?soa.BoundingBox,
    /// Per-layer instructions (up to `max_plan_layers` or allocated slice).
    actions: []SlotSyncAction,
};
```

**Invariants**:
- All 3 hosts (GUI, Exporter, MCP) compute slice reference bounds from the **union of all visible layers' offset-adjusted bounding boxes**, eliminating the prior discrepancy between layer-0-only (GUI/MCP) and all-visible (Exporter).
- All 3 hosts trim excess GPU slots whenever `existing_slot_count > layers.len`.
- When `color_scale == .global_unified`, every visible slot receives `unified_scalar_range` (with degenerate `min == max` widened safely to `[min - 0.5, max + 0.5]`).

---

## 4. Split Viewport Layout Geometry (`FR-011` / C2)

Pure helper `computeComparisonPanes(viewport_rect: Rect, visible_count: usize) PaneGrid`:
- `visible_count <= 1`: 1 pane (`1×1`), full `viewport_rect`.
- `visible_count == 2`: 2 panes (`2 cols × 1 row`), left/right split with 1px hairline divider.
- `visible_count == 3..4`: `2 cols × 2 rows`.
- `visible_count == 5..6`: `3 cols × 2 rows`.
- `visible_count >= 7`: `3 cols × 3 rows` (capped at 9 simultaneous panes).

Each pane records `{ layer_index: usize, rect: Rect, label: []const u8 }`.

---

## 5. Foundation Extensions (`FR-002`, `FR-009`)

### `TarLimits` (`src/io/tar_source.zig`)
```zig
pub const TarLimits = struct {
    max_entry_bytes: u64 = 512 * 1024 * 1024,
    max_total_uncompressed_bytes: u64 = 2 * 1024 * 1024 * 1024,
    max_entries: u32 = 10_000,
    /// Maximum length of a GNU LongLink ('L') or PAX ('x') path payload (FR-002).
    max_name_bytes: usize = 64 * 1024,
};
```

### `DialogResult` (`src/platform/dialog.zig`)
```zig
pub const DialogResult = union(enum) {
    selected: [][]u8,
    cancelled,
    unavailable,
    /// Win32 `FNERR_BUFFERTOOSMALL` (too many files selected at once; FR-009).
    too_many,
};
```

### `UiAction` Additions (`src/ui/studio_overlay.zig`)
- `fit_camera`: fit bounds keeping current `yaw_rad` / `pitch_rad` (`FR-006`).
- `set_comparison_layout: ComparisonLayoutMode` (`FR-011`).
- `set_color_scale_mode: ColorScaleMode` (`FR-010`).
- `toggle_compare_hud` (`FR-014`).
- `set_common_scalar: []const u8` (`FR-010`).
- `layer_set_opacity: struct { id: u32, opacity: f32 }` (`FR-012`).
- `layer_set_color_mode: struct { id: u32, mode: LayerColorMode }` (`FR-012`).
- `layer_cycle_tint: u32` (`FR-012`).
- `layer_set_offset: struct { id: u32, offset: [3]f32 }` (`FR-013`).
- `layers_auto_space_x` / `layers_reset_offsets` (`FR-013`).
- `undo_layer_change` (`FR-015` SHOULD / D2).
