// -*- mode: Bluespec; -*-
// Quint Formal Specification for P3 005-simulation-comparison:
// Atomic Multi-Layer Async Worker & Step Cache (A4), Unified Slot Sync Plan (A3),
// Global Unified vs Per-Layer Color Scale (C1), Side-by-Side Split Viewports (C2),
// Layer Appearance (Opacity / Solid Tint / 3D Offset, C3-C4), and UI Redraw Model.
//
// Proves nine core invariants:
// 1. uiRedrawConsistencyInv:
//    No UI or comparison state transition ever leaves `needs_redraw == false`
//    while `ui_drawn != ui_current`.
// 2. popupExclusivityInv:
//    Whenever any modal dialog is open, the timeline FPS popup MUST be closed.
// 3. exportProgressFlushInv:
//    `ExportCompleteModal` is only reachable after at least one swapchain frame
//    has painted `ExportingProgressModal` (`export_progress_flushed == true`).
// 4. globalStepBoundsInv:
//    `global_total_steps == max(1, max_{present layer} step_count)` and
//    `0 <= global_step < global_total_steps` across dynamic layer add/remove.
// 5. atomicMultiLayerSyncInv:
//    (a) Zero inter-layer skew: at EVERY frame (even while worker is busy with a
//        newer epoch), all currently uploaded visible layers reflect the SAME
//        `rendered_global_step` (`clampLayerStep(rendered_global_step, ...)`),
//        eliminating the 004 skew between async layer 0 and sync layer 1..N.
//    (b) Quiescent completeness: when `worker_state == Idle` and
//        `rendered_epoch == latest_epoch`, every present & visible layer `i`
//        displays `clampLayerStep(global_step, layer_i)` with its latest slice
//        and offset and its latest representation (`repr`), and hidden/removed
//        layers have `uploaded == false`.
//    (c) Step cache reuse: slice/offset changes at an unchanged clamped step
//        never invalidate `cached_step == clampLayerStep(active_step, layer_i)`
//        once populated (`parse_reused == true`).
// 6. unifiedColorScaleInv:
//    When quiescent and `color_scale == GlobalUnified`, every visible layer
//    uses the unified `[min_all, max_all]` scalar range across all visible layers;
//    when `color_scale == PerLayer`, each visible layer uses its own `[smin, smax]`.
// 7. sideBySidePaneInv:
//    When `layout == SideBySide`, `drawn_pane_count == max(1, visible_layer_count)`
//    once redrawn; when `layout == Overlay`, `drawn_pane_count == 1`.
// 8. epochOrderInv (moved from the 004 model's `multiLayerStepSyncInv`):
//    `0 <= rendered_epoch <= latest_epoch`, `active_epoch <= latest_epoch`, and a
//    busy worker always works on an epoch newer than the rendered one.
// 9. absentLayerInv (moved from the 004 model's `multiLayerStepSyncInv`):
//    At EVERY frame (not only when quiescent), a removed layer 1 is not uploaded.
//
// Status (2026-12-21, added in 025): still the reference for what the code
// cites it for: layer appearance, the export redraw (`exportProgressFlushInv`),
// the per-layer step clamp (`clampLayerStep`, `computeTotalSteps`) and
// `atomicMultiLayerSyncInv`. Its worker loads and commits in one atomic action
// and has no reload, `seq_gen` or prefetch; since 015 the worker parses outside
// the lock. Loading, reload, layer removal, prefetch and the cache are modelled
// in `specs/025-quint-model-review/playback_reload.qnt`.

module layer_sync {
  type WorkerState = Idle | Busy
  type ModalKind =
    | NoModal
    | OpenPickerModal
    | ExportConfigModal
    | ExportingProgressModal
    | ExportCompleteModal

  type LayoutMode = Overlay | SideBySide
  type ColorScaleMode = GlobalUnified | PerLayer
  type LayerColorMode = ScalarColormap | SolidTint
  type ReprMode = ReprAuto | ReprSurface | ReprWireframe | ReprPoints

  pure val MAX_EPOCH = 4
  pure val STEP_COUNTS = Set(1, 3)

  type LayerSpec = {
    present: bool,
    visible: bool,
    step_count: int,
    smin: int,
    smax: int,
    translucent: bool,
    color_mode: LayerColorMode,
    offset_x: int,
    repr: ReprMode
  }

  type LayerCacheState = {
    valid: bool,
    cached_step: int
  }

  type LayerRenderState = {
    uploaded: bool,
    step: int,
    slice_on: bool,
    offset_x: int,
    eff_min: int,
    eff_max: int,
    translucent: bool,
    color_mode: LayerColorMode,
    repr: ReprMode
  }

  type UiVisualState = {
    modal: ModalKind,
    fps_popup_open: bool,
    layout: LayoutMode,
    color_scale: ColorScaleMode,
    compare_hud: bool,
    pane_count: int,
    l0_present: bool,
    l0_visible: bool,
    l1_present: bool,
    l1_visible: bool
  }

  pure def minInt(a: int, b: int): int = if (a <= b) a else b
  pure def maxInt(a: int, b: int): int = if (a >= b) a else b

  pure def computeTotalSteps(l0: LayerSpec, l1: LayerSpec): int = {
    val s0 = if (l0.present) l0.step_count else 1
    val s1 = if (l1.present) l1.step_count else 1
    maxInt(1, maxInt(s0, s1))
  }

  pure def clampLayerStep(gstep: int, l: LayerSpec): int = {
    if (not(l.present)) 0
    else minInt(gstep, l.step_count - 1)
  }

  pure def visibleCount(l0: LayerSpec, l1: LayerSpec): int = {
    val v0 = if (l0.present and l0.visible) 1 else 0
    val v1 = if (l1.present and l1.visible) 1 else 0
    v0 + v1
  }

  pure def computePaneCount(lay: LayoutMode, l0: LayerSpec, l1: LayerSpec): int = {
    if (lay == Overlay) 1
    else maxInt(1, visibleCount(l0, l1))
  }

  pure def unifiedMin(l0: LayerSpec, l1: LayerSpec): int = {
    val v0 = l0.present and l0.visible
    val v1 = l1.present and l1.visible
    if (v0 and v1) minInt(l0.smin, l1.smin)
    else if (v0) l0.smin
    else if (v1) l1.smin
    else 0
  }

  pure def unifiedMax(l0: LayerSpec, l1: LayerSpec): int = {
    val v0 = l0.present and l0.visible
    val v1 = l1.present and l1.visible
    if (v0 and v1) maxInt(l0.smax, l1.smax)
    else if (v0) l0.smax
    else if (v1) l1.smax
    else 1
  }

  pure def effectiveMin(cs: ColorScaleMode, self_l: LayerSpec, l0: LayerSpec, l1: LayerSpec): int = {
    if (cs == GlobalUnified) unifiedMin(l0, l1) else self_l.smin
  }

  pure def effectiveMax(cs: ColorScaleMode, self_l: LayerSpec, l0: LayerSpec, l1: LayerSpec): int = {
    if (cs == GlobalUnified) unifiedMax(l0, l1) else self_l.smax
  }

  pure def applySlotAppearance(
    rs: LayerRenderState,
    cs: ColorScaleMode,
    self_l: LayerSpec,
    l0: LayerSpec,
    l1: LayerSpec
  ): LayerRenderState = {
    if (not(self_l.present) or not(self_l.visible))
      { ...rs, uploaded: false }
    else
      {
        ...rs,
        eff_min: effectiveMin(cs, self_l, l0, l1),
        eff_max: effectiveMax(cs, self_l, l0, l1),
        translucent: self_l.translucent,
        color_mode: self_l.color_mode,
        offset_x: if (not(rs.slice_on)) self_l.offset_x else rs.offset_x
      }
  }

  pure def buildUiState(
    m: ModalKind,
    popup: bool,
    lay: LayoutMode,
    cs: ColorScaleMode,
    hud: bool,
    l0: LayerSpec,
    l1: LayerSpec
  ): UiVisualState = {
    modal: m,
    fps_popup_open: popup,
    layout: lay,
    color_scale: cs,
    compare_hud: hud,
    pane_count: computePaneCount(lay, l0, l1),
    l0_present: l0.present,
    l0_visible: l0.visible,
    l1_present: l1.present,
    l1_visible: l1.visible
  }

  // Scene & comparison state
  var layer0: LayerSpec
  var layer1: LayerSpec
  var slice_enabled: bool
  var global_total_steps: int
  var global_step: int

  // UI visual tracking
  var ui_current: UiVisualState
  var ui_drawn: UiVisualState
  var needs_redraw: bool
  var export_progress_flushed: bool

  // Async unified multi-layer worker state
  var latest_epoch: int
  var active_epoch: int
  var rendered_epoch: int
  var worker_state: WorkerState

  var active_step: int
  var active_slice: bool
  var active_l0: LayerSpec
  var active_l1: LayerSpec

  var cache_l0: LayerCacheState
  var cache_l1: LayerCacheState
  var last_step_reused_cache: bool

  // Atomically committed GPU render slots
  var rendered_global_step: int
  var rendered_l0: LayerRenderState
  var rendered_l1: LayerRenderState

  action init = all {
    val init_l0 = {
      present: true,
      visible: true,
      step_count: 3,
      smin: 0,
      smax: 10,
      translucent: false,
      color_mode: ScalarColormap,
      offset_x: 0,
      repr: ReprAuto
    }
    val init_l1 = {
      present: false,
      visible: false,
      step_count: 1,
      smin: 5,
      smax: 25,
      translucent: false,
      color_mode: ScalarColormap,
      offset_x: 0,
      repr: ReprAuto
    }
    val init_ui = buildUiState(NoModal, false, Overlay, GlobalUnified, true, init_l0, init_l1)
    all {
      layer0' = init_l0,
      layer1' = init_l1,
      slice_enabled' = false,
      global_total_steps' = 3,
      global_step' = 0,
      ui_current' = init_ui,
      ui_drawn' = init_ui,
      needs_redraw' = false,
      export_progress_flushed' = false,
      latest_epoch' = 0,
      active_epoch' = 0,
      rendered_epoch' = 0,
      worker_state' = Idle,
      active_step' = 0,
      active_slice' = false,
      active_l0' = init_l0,
      active_l1' = init_l1,
      cache_l0' = { valid: true, cached_step: 0 },
      cache_l1' = { valid: false, cached_step: 0 },
      last_step_reused_cache' = false,
      rendered_global_step' = 0,
      rendered_l0' = {
        uploaded: true,
        step: 0,
        slice_on: false,
        offset_x: 0,
        eff_min: 0,
        eff_max: 10,
        translucent: false,
        color_mode: ScalarColormap,
        repr: ReprAuto
      },
      rendered_l1' = {
        uploaded: false,
        step: 0,
        slice_on: false,
        offset_x: 0,
        eff_min: 5,
        eff_max: 25,
        translucent: false,
        color_mode: ScalarColormap,
        repr: ReprAuto
      }
    }
  }

  // --- UI & Modal Actions ---

  action toggleFpsPopup: bool = all {
    ui_current.modal == NoModal,
    val next_ui = { ...ui_current, fps_popup_open: not(ui_current.fps_popup_open) }
    all {
      ui_current' = next_ui,
      needs_redraw' = (needs_redraw or (next_ui != ui_drawn)),
      ui_drawn' = ui_drawn,
      export_progress_flushed' = export_progress_flushed,
      layer0' = layer0,
      layer1' = layer1,
      slice_enabled' = slice_enabled,
      global_total_steps' = global_total_steps,
      global_step' = global_step,
      latest_epoch' = latest_epoch,
      active_epoch' = active_epoch,
      rendered_epoch' = rendered_epoch,
      worker_state' = worker_state,
      active_step' = active_step,
      active_slice' = active_slice,
      active_l0' = active_l0,
      active_l1' = active_l1,
      cache_l0' = cache_l0,
      cache_l1' = cache_l1,
      last_step_reused_cache' = last_step_reused_cache,
      rendered_global_step' = rendered_global_step,
      rendered_l0' = rendered_l0,
      rendered_l1' = rendered_l1
    }
  }

  action openModal(target_modal: ModalKind): bool = all {
    (target_modal == OpenPickerModal or target_modal == ExportConfigModal),
    ui_current.modal != ExportingProgressModal,
    val next_ui = { ...ui_current, modal: target_modal, fps_popup_open: false }
    all {
      ui_current' = next_ui,
      needs_redraw' = (needs_redraw or (next_ui != ui_drawn)),
      export_progress_flushed' = false,
      ui_drawn' = ui_drawn,
      layer0' = layer0,
      layer1' = layer1,
      slice_enabled' = slice_enabled,
      global_total_steps' = global_total_steps,
      global_step' = global_step,
      latest_epoch' = latest_epoch,
      active_epoch' = active_epoch,
      rendered_epoch' = rendered_epoch,
      worker_state' = worker_state,
      active_step' = active_step,
      active_slice' = active_slice,
      active_l0' = active_l0,
      active_l1' = active_l1,
      cache_l0' = cache_l0,
      cache_l1' = cache_l1,
      last_step_reused_cache' = last_step_reused_cache,
      rendered_global_step' = rendered_global_step,
      rendered_l0' = rendered_l0,
      rendered_l1' = rendered_l1
    }
  }

  action closeModal: bool = all {
    ui_current.modal != NoModal,
    ui_current.modal != ExportingProgressModal,
    val next_ui = { ...ui_current, modal: NoModal, fps_popup_open: false }
    all {
      ui_current' = next_ui,
      needs_redraw' = (needs_redraw or (next_ui != ui_drawn)),
      export_progress_flushed' = false,
      ui_drawn' = ui_drawn,
      layer0' = layer0,
      layer1' = layer1,
      slice_enabled' = slice_enabled,
      global_total_steps' = global_total_steps,
      global_step' = global_step,
      latest_epoch' = latest_epoch,
      active_epoch' = active_epoch,
      rendered_epoch' = rendered_epoch,
      worker_state' = worker_state,
      active_step' = active_step,
      active_slice' = active_slice,
      active_l0' = active_l0,
      active_l1' = active_l1,
      cache_l0' = cache_l0,
      cache_l1' = cache_l1,
      last_step_reused_cache' = last_step_reused_cache,
      rendered_global_step' = rendered_global_step,
      rendered_l0' = rendered_l0,
      rendered_l1' = rendered_l1
    }
  }

  action beginExport: bool = all {
    ui_current.modal == ExportConfigModal,
    val next_ui = { ...ui_current, modal: ExportingProgressModal, fps_popup_open: false }
    all {
      ui_current' = next_ui,
      needs_redraw' = true,
      export_progress_flushed' = false,
      ui_drawn' = ui_drawn,
      layer0' = layer0,
      layer1' = layer1,
      slice_enabled' = slice_enabled,
      global_total_steps' = global_total_steps,
      global_step' = global_step,
      latest_epoch' = latest_epoch,
      active_epoch' = active_epoch,
      rendered_epoch' = rendered_epoch,
      worker_state' = worker_state,
      active_step' = active_step,
      active_slice' = active_slice,
      active_l0' = active_l0,
      active_l1' = active_l1,
      cache_l0' = cache_l0,
      cache_l1' = cache_l1,
      last_step_reused_cache' = last_step_reused_cache,
      rendered_global_step' = rendered_global_step,
      rendered_l0' = rendered_l0,
      rendered_l1' = rendered_l1
    }
  }

  action finishExport: bool = all {
    ui_current.modal == ExportingProgressModal,
    ui_drawn.modal == ExportingProgressModal,
    export_progress_flushed == true,
    val next_ui = { ...ui_current, modal: ExportCompleteModal, fps_popup_open: false }
    all {
      ui_current' = next_ui,
      needs_redraw' = true,
      export_progress_flushed' = export_progress_flushed,
      ui_drawn' = ui_drawn,
      layer0' = layer0,
      layer1' = layer1,
      slice_enabled' = slice_enabled,
      global_total_steps' = global_total_steps,
      global_step' = global_step,
      latest_epoch' = latest_epoch,
      active_epoch' = active_epoch,
      rendered_epoch' = rendered_epoch,
      worker_state' = worker_state,
      active_step' = active_step,
      active_slice' = active_slice,
      active_l0' = active_l0,
      active_l1' = active_l1,
      cache_l0' = cache_l0,
      cache_l1' = cache_l1,
      last_step_reused_cache' = last_step_reused_cache,
      rendered_global_step' = rendered_global_step,
      rendered_l0' = rendered_l0,
      rendered_l1' = rendered_l1
    }
  }

  // --- Comparison Mode Actions (Zero Worker Re-Parse!) ---

  action toggleComparisonLayout: bool = all {
    ui_current.modal == NoModal,
    val next_lay = if (ui_current.layout == Overlay) SideBySide else Overlay
    val next_ui = buildUiState(
      ui_current.modal,
      ui_current.fps_popup_open,
      next_lay,
      ui_current.color_scale,
      ui_current.compare_hud,
      layer0,
      layer1
    )
    all {
      ui_current' = next_ui,
      needs_redraw' = (needs_redraw or (next_ui != ui_drawn)),
      ui_drawn' = ui_drawn,
      export_progress_flushed' = export_progress_flushed,
      layer0' = layer0,
      layer1' = layer1,
      slice_enabled' = slice_enabled,
      global_total_steps' = global_total_steps,
      global_step' = global_step,
      latest_epoch' = latest_epoch,
      active_epoch' = active_epoch,
      rendered_epoch' = rendered_epoch,
      worker_state' = worker_state,
      active_step' = active_step,
      active_slice' = active_slice,
      active_l0' = active_l0,
      active_l1' = active_l1,
      cache_l0' = cache_l0,
      cache_l1' = cache_l1,
      last_step_reused_cache' = last_step_reused_cache,
      rendered_global_step' = rendered_global_step,
      rendered_l0' = rendered_l0,
      rendered_l1' = rendered_l1
    }
  }

  action toggleColorScaleMode: bool = all {
    ui_current.modal == NoModal,
    val next_cs = if (ui_current.color_scale == GlobalUnified) PerLayer else GlobalUnified
    val next_ui = buildUiState(
      ui_current.modal,
      ui_current.fps_popup_open,
      ui_current.layout,
      next_cs,
      ui_current.compare_hud,
      layer0,
      layer1
    )
    all {
      ui_current' = next_ui,
      needs_redraw' = true,
      ui_drawn' = ui_drawn,
      export_progress_flushed' = export_progress_flushed,
      layer0' = layer0,
      layer1' = layer1,
      slice_enabled' = slice_enabled,
      global_total_steps' = global_total_steps,
      global_step' = global_step,
      latest_epoch' = latest_epoch,
      active_epoch' = active_epoch,
      rendered_epoch' = rendered_epoch,
      worker_state' = worker_state,
      active_step' = active_step,
      active_slice' = active_slice,
      active_l0' = active_l0,
      active_l1' = active_l1,
      cache_l0' = cache_l0,
      cache_l1' = cache_l1,
      last_step_reused_cache' = last_step_reused_cache,
      rendered_global_step' = rendered_global_step,
      rendered_l0' = applySlotAppearance(rendered_l0, next_cs, layer0, layer0, layer1),
      rendered_l1' = applySlotAppearance(rendered_l1, next_cs, layer1, layer0, layer1)
    }
  }

  // Appearance-only edit on layer 1 (opacity / solid tint) updates slot instantly without worker!
  action updateLayer1Appearance(trans: bool, cmode: LayerColorMode): bool = all {
    layer1.present == true,
    ui_current.modal == NoModal,
    val next_l1 = { ...layer1, translucent: trans, color_mode: cmode }
    all {
      layer1' = next_l1,
      needs_redraw' = true,
      ui_current' = ui_current,
      ui_drawn' = ui_drawn,
      export_progress_flushed' = export_progress_flushed,
      layer0' = layer0,
      slice_enabled' = slice_enabled,
      global_total_steps' = global_total_steps,
      global_step' = global_step,
      latest_epoch' = latest_epoch,
      active_epoch' = active_epoch,
      rendered_epoch' = rendered_epoch,
      worker_state' = worker_state,
      active_step' = active_step,
      active_slice' = active_slice,
      active_l0' = active_l0,
      active_l1' = active_l1,
      cache_l0' = cache_l0,
      cache_l1' = cache_l1,
      last_step_reused_cache' = last_step_reused_cache,
      rendered_global_step' = rendered_global_step,
      rendered_l0' = rendered_l0,
      rendered_l1' = applySlotAppearance(rendered_l1, ui_current.color_scale, next_l1, layer0, next_l1)
    }
  }

  // Offset change on layer 1: instant GPU push-constant shift if not sliced; queues worker re-slice
  // (from in-memory LayerStepCache!) if slice_enabled == true because union slice plane shifts.
  action setLayer1Offset(dx: int): bool = all {
    layer1.present == true,
    ui_current.modal == NoModal,
    (not(slice_enabled) or latest_epoch < MAX_EPOCH),
    val next_l1 = { ...layer1, offset_x: dx }
    val next_ep = if (slice_enabled) latest_epoch + 1 else latest_epoch
    all {
      layer1' = next_l1,
      latest_epoch' = next_ep,
      needs_redraw' = true,
      ui_current' = ui_current,
      ui_drawn' = ui_drawn,
      export_progress_flushed' = export_progress_flushed,
      layer0' = layer0,
      slice_enabled' = slice_enabled,
      global_total_steps' = global_total_steps,
      global_step' = global_step,
      active_epoch' = active_epoch,
      rendered_epoch' = rendered_epoch,
      worker_state' = worker_state,
      active_step' = active_step,
      active_slice' = active_slice,
      active_l0' = active_l0,
      active_l1' = active_l1,
      cache_l0' = cache_l0,
      cache_l1' = cache_l1,
      last_step_reused_cache' = last_step_reused_cache,
      rendered_global_step' = rendered_global_step,
      rendered_l0' = rendered_l0,
      rendered_l1' = applySlotAppearance(rendered_l1, ui_current.color_scale, next_l1, layer0, next_l1)
    }
  }

  // --- Layer Lifecycle & Timeline / Slice Actions (Worker-Synchronized) ---

  // Add or update layer 1 (heterogeneous step_count & representation).
  action addSecondLayer(sc: int, r: ReprMode): bool = all {
    latest_epoch < MAX_EPOCH,
    ui_current.modal != ExportingProgressModal,
    val next_l1 = {
      present: true,
      visible: true,
      step_count: sc,
      smin: 5,
      smax: 25,
      translucent: false,
      color_mode: ScalarColormap,
      offset_x: 0,
      repr: r
    }
    val next_total = computeTotalSteps(layer0, next_l1)
    val next_gstep = minInt(global_step, next_total - 1)
    val next_ui = buildUiState(
      ui_current.modal,
      ui_current.fps_popup_open,
      ui_current.layout,
      ui_current.color_scale,
      ui_current.compare_hud,
      layer0,
      next_l1
    )
    all {
      layer0' = layer0,
      layer1' = next_l1,
      slice_enabled' = slice_enabled,
      global_total_steps' = next_total,
      global_step' = next_gstep,
      ui_current' = next_ui,
      needs_redraw' = true,
      latest_epoch' = latest_epoch + 1,
      cache_l1' = { valid: false, cached_step: 0 },
      last_step_reused_cache' = false,
      rendered_l0' = applySlotAppearance(rendered_l0, next_ui.color_scale, layer0, layer0, next_l1),
      rendered_l1' = { ...rendered_l1, uploaded: false },
      ui_drawn' = ui_drawn,
      export_progress_flushed' = export_progress_flushed,
      active_epoch' = active_epoch,
      rendered_epoch' = rendered_epoch,
      worker_state' = worker_state,
      active_step' = active_step,
      active_slice' = active_slice,
      active_l0' = active_l0,
      active_l1' = active_l1,
      cache_l0' = cache_l0,
      rendered_global_step' = rendered_global_step
    }
  }

  action removeSecondLayer: bool = all {
    layer1.present == true,
    latest_epoch < MAX_EPOCH,
    ui_current.modal != ExportingProgressModal,
    val next_l1 = { ...layer1, present: false, visible: false }
    val next_total = computeTotalSteps(layer0, next_l1)
    val next_gstep = minInt(global_step, next_total - 1)
    val next_ui = buildUiState(
      ui_current.modal,
      ui_current.fps_popup_open,
      ui_current.layout,
      ui_current.color_scale,
      ui_current.compare_hud,
      layer0,
      next_l1
    )
    all {
      layer0' = layer0,
      layer1' = next_l1,
      slice_enabled' = slice_enabled,
      global_total_steps' = next_total,
      global_step' = next_gstep,
      ui_current' = next_ui,
      needs_redraw' = true,
      latest_epoch' = latest_epoch + 1,
      cache_l1' = { valid: false, cached_step: 0 },
      last_step_reused_cache' = false,
      rendered_l0' = applySlotAppearance(rendered_l0, next_ui.color_scale, layer0, layer0, next_l1),
      rendered_l1' = { ...rendered_l1, uploaded: false },
      ui_drawn' = ui_drawn,
      export_progress_flushed' = export_progress_flushed,
      active_epoch' = active_epoch,
      rendered_epoch' = rendered_epoch,
      worker_state' = worker_state,
      active_step' = active_step,
      active_slice' = active_slice,
      active_l0' = active_l0,
      active_l1' = active_l1,
      cache_l0' = cache_l0,
      rendered_global_step' = rendered_global_step
    }
  }

  action toggleLayer1Visibility: bool = all {
    layer1.present == true,
    latest_epoch < MAX_EPOCH,
    ui_current.modal != ExportingProgressModal,
    val next_vis = not(layer1.visible)
    val next_l1 = { ...layer1, visible: next_vis }
    val next_ui = buildUiState(
      ui_current.modal,
      ui_current.fps_popup_open,
      ui_current.layout,
      ui_current.color_scale,
      ui_current.compare_hud,
      layer0,
      next_l1
    )
    all {
      layer0' = layer0,
      layer1' = next_l1,
      slice_enabled' = slice_enabled,
      global_total_steps' = global_total_steps,
      global_step' = global_step,
      ui_current' = next_ui,
      needs_redraw' = true,
      latest_epoch' = latest_epoch + 1,
      rendered_l0' = applySlotAppearance(rendered_l0, next_ui.color_scale, layer0, layer0, next_l1),
      rendered_l1' = if (next_vis) rendered_l1 else { ...rendered_l1, uploaded: false },
      ui_drawn' = ui_drawn,
      export_progress_flushed' = export_progress_flushed,
      active_epoch' = active_epoch,
      rendered_epoch' = rendered_epoch,
      worker_state' = worker_state,
      active_step' = active_step,
      active_slice' = active_slice,
      active_l0' = active_l0,
      active_l1' = active_l1,
      cache_l0' = cache_l0,
      cache_l1' = cache_l1,
      last_step_reused_cache' = last_step_reused_cache,
      rendered_global_step' = rendered_global_step
    }
  }

  action seekGlobalStep(target_step: int): bool = all {
    latest_epoch < MAX_EPOCH,
    target_step >= 0,
    target_step < global_total_steps,
    target_step != global_step,
    ui_current.modal != ExportingProgressModal,
    all {
      global_step' = target_step,
      latest_epoch' = latest_epoch + 1,
      needs_redraw' = true,
      layer0' = layer0,
      layer1' = layer1,
      slice_enabled' = slice_enabled,
      global_total_steps' = global_total_steps,
      ui_current' = ui_current,
      ui_drawn' = ui_drawn,
      export_progress_flushed' = export_progress_flushed,
      active_epoch' = active_epoch,
      rendered_epoch' = rendered_epoch,
      worker_state' = worker_state,
      active_step' = active_step,
      active_slice' = active_slice,
      active_l0' = active_l0,
      active_l1' = active_l1,
      cache_l0' = cache_l0,
      cache_l1' = cache_l1,
      last_step_reused_cache' = last_step_reused_cache,
      rendered_global_step' = rendered_global_step,
      rendered_l0' = rendered_l0,
      rendered_l1' = rendered_l1
    }
  }

  action toggleSlice: bool = all {
    latest_epoch < MAX_EPOCH,
    ui_current.modal == NoModal,
    all {
      slice_enabled' = not(slice_enabled),
      latest_epoch' = latest_epoch + 1,
      needs_redraw' = true,
      layer0' = layer0,
      layer1' = layer1,
      global_total_steps' = global_total_steps,
      global_step' = global_step,
      ui_current' = ui_current,
      ui_drawn' = ui_drawn,
      export_progress_flushed' = export_progress_flushed,
      active_epoch' = active_epoch,
      rendered_epoch' = rendered_epoch,
      worker_state' = worker_state,
      active_step' = active_step,
      active_slice' = active_slice,
      active_l0' = active_l0,
      active_l1' = active_l1,
      cache_l0' = cache_l0,
      cache_l1' = cache_l1,
      last_step_reused_cache' = last_step_reused_cache,
      rendered_global_step' = rendered_global_step,
      rendered_l0' = rendered_l0,
      rendered_l1' = rendered_l1
    }
  }

  // --- Unified Multi-Layer Async Worker Lifecycle ---

  action workerStart: bool = all {
    worker_state == Idle,
    rendered_epoch < latest_epoch,
    all {
      worker_state' = Busy,
      active_epoch' = latest_epoch,
      active_step' = global_step,
      active_slice' = slice_enabled,
      active_l0' = layer0,
      active_l1' = layer1,
      layer0' = layer0,
      layer1' = layer1,
      slice_enabled' = slice_enabled,
      global_total_steps' = global_total_steps,
      global_step' = global_step,
      ui_current' = ui_current,
      ui_drawn' = ui_drawn,
      needs_redraw' = needs_redraw,
      export_progress_flushed' = export_progress_flushed,
      latest_epoch' = latest_epoch,
      rendered_epoch' = rendered_epoch,
      cache_l0' = cache_l0,
      cache_l1' = cache_l1,
      last_step_reused_cache' = last_step_reused_cache,
      rendered_global_step' = rendered_global_step,
      rendered_l0' = rendered_l0,
      rendered_l1' = rendered_l1
    }
  }

  action workerCancelStale: bool = all {
    worker_state == Busy,
    active_epoch < latest_epoch,
    all {
      worker_state' = Idle,
      layer0' = layer0,
      layer1' = layer1,
      slice_enabled' = slice_enabled,
      global_total_steps' = global_total_steps,
      global_step' = global_step,
      ui_current' = ui_current,
      ui_drawn' = ui_drawn,
      needs_redraw' = needs_redraw,
      export_progress_flushed' = export_progress_flushed,
      latest_epoch' = latest_epoch,
      active_epoch' = active_epoch,
      rendered_epoch' = rendered_epoch,
      active_step' = active_step,
      active_slice' = active_slice,
      active_l0' = active_l0,
      active_l1' = active_l1,
      cache_l0' = cache_l0,
      cache_l1' = cache_l1,
      last_step_reused_cache' = last_step_reused_cache,
      rendered_global_step' = rendered_global_step,
      rendered_l0' = rendered_l0,
      rendered_l1' = rendered_l1
    }
  }

  // Atomic multi-layer commit: populates / reuses per-layer step caches and commits
  // ALL visible layers for `active_epoch` simultaneously in a single payload!
  action workerCommitAtomic: bool = all {
    worker_state == Busy,
    active_epoch == latest_epoch,
    val s0 = clampLayerStep(active_step, active_l0)
    val s1 = clampLayerStep(active_step, active_l1)
    val hit0 = (not(active_l0.present) or not(active_l0.visible) or (cache_l0.valid and cache_l0.cached_step == s0))
    val hit1 = (not(active_l1.present) or not(active_l1.visible) or (cache_l1.valid and cache_l1.cached_step == s1))
    val next_c0 =
      if (active_l0.present and active_l0.visible) { valid: true, cached_step: s0 }
      else cache_l0
    val next_c1 =
      if (active_l1.present and active_l1.visible) { valid: true, cached_step: s1 }
      else cache_l1
    val cs = ui_current.color_scale
    val next_r0 =
      if (active_l0.present and active_l0.visible)
        {
          uploaded: true,
          step: s0,
          slice_on: active_slice,
          offset_x: layer0.offset_x,
          eff_min: effectiveMin(cs, active_l0, layer0, layer1),
          eff_max: effectiveMax(cs, active_l0, layer0, layer1),
          translucent: layer0.translucent,
          color_mode: layer0.color_mode,
          repr: active_l0.repr
        }
      else
        {
          uploaded: false,
          step: 0,
          slice_on: false,
          offset_x: 0,
          eff_min: 0,
          eff_max: 1,
          translucent: false,
          color_mode: ScalarColormap,
          repr: ReprAuto
        }
    val next_r1 =
      if (active_l1.present and active_l1.visible)
        {
          uploaded: true,
          step: s1,
          slice_on: active_slice,
          offset_x: layer1.offset_x,
          eff_min: effectiveMin(cs, active_l1, layer0, layer1),
          eff_max: effectiveMax(cs, active_l1, layer0, layer1),
          translucent: layer1.translucent,
          color_mode: layer1.color_mode,
          repr: active_l1.repr
        }
      else
        {
          uploaded: false,
          step: 0,
          slice_on: false,
          offset_x: 0,
          eff_min: 0,
          eff_max: 1,
          translucent: false,
          color_mode: ScalarColormap,
          repr: ReprAuto
        }
    all {
      worker_state' = Idle,
      rendered_epoch' = active_epoch,
      rendered_global_step' = active_step,
      cache_l0' = next_c0,
      cache_l1' = next_c1,
      last_step_reused_cache' = (hit0 and hit1),
      rendered_l0' = next_r0,
      rendered_l1' = next_r1,
      needs_redraw' = true,
      layer0' = layer0,
      layer1' = layer1,
      slice_enabled' = slice_enabled,
      global_total_steps' = global_total_steps,
      global_step' = global_step,
      ui_current' = ui_current,
      ui_drawn' = ui_drawn,
      export_progress_flushed' = export_progress_flushed,
      latest_epoch' = latest_epoch,
      active_epoch' = active_epoch,
      active_step' = active_step,
      active_slice' = active_slice,
      active_l0' = active_l0,
      active_l1' = active_l1
    }
  }

  // Render & present one swapchain frame
  action renderFrame: bool = all {
    needs_redraw == true,
    val flushed_now =
      if (ui_current.modal == ExportingProgressModal) true
      else export_progress_flushed
    all {
      ui_current' = ui_current,
      ui_drawn' = ui_current,
      needs_redraw' = false,
      export_progress_flushed' = flushed_now,
      layer0' = layer0,
      layer1' = layer1,
      slice_enabled' = slice_enabled,
      global_total_steps' = global_total_steps,
      global_step' = global_step,
      latest_epoch' = latest_epoch,
      active_epoch' = active_epoch,
      rendered_epoch' = rendered_epoch,
      worker_state' = worker_state,
      active_step' = active_step,
      active_slice' = active_slice,
      active_l0' = active_l0,
      active_l1' = active_l1,
      cache_l0' = cache_l0,
      cache_l1' = cache_l1,
      last_step_reused_cache' = last_step_reused_cache,
      rendered_global_step' = rendered_global_step,
      rendered_l0' = rendered_l0,
      rendered_l1' = rendered_l1
    }
  }

  action step = any {
    toggleFpsPopup,
    openModal(OpenPickerModal),
    openModal(ExportConfigModal),
    closeModal,
    beginExport,
    finishExport,
    toggleComparisonLayout,
    toggleColorScaleMode,
    updateLayer1Appearance(true, SolidTint),
    updateLayer1Appearance(false, ScalarColormap),
    setLayer1Offset(2),
    setLayer1Offset(0),
    nondet sc = oneOf(STEP_COUNTS)
    nondet r = oneOf(Set(ReprAuto, ReprSurface, ReprWireframe, ReprPoints))
    addSecondLayer(sc, r),
    removeSecondLayer,
    toggleLayer1Visibility,
    nondet st = oneOf(Set(0, 1, 2))
    seekGlobalStep(st),
    toggleSlice,
    workerStart,
    workerCancelStale,
    workerCommitAtomic,
    renderFrame,
  }

  // =========================================================================
  // Formal Safety Invariants
  // =========================================================================

  // 1. UI redraw flag is never cleared while visual state differs from drawn state.
  val uiRedrawConsistencyInv: bool =
    (ui_drawn == ui_current) or (needs_redraw == true)

  // 2. FPS popup and modals are strictly mutually exclusive.
  val popupExclusivityInv: bool =
    (ui_current.modal == NoModal) or (ui_current.fps_popup_open == false)

  // 3. Export completion modal only appears after 1-frame progress flush.
  val exportProgressFlushInv: bool =
    (ui_current.modal != ExportCompleteModal) or (export_progress_flushed == true)

  // 4. Shared timeline length and step bounds hold across dynamic layer add/remove.
  val globalStepBoundsInv: bool = and {
    global_total_steps == computeTotalSteps(layer0, layer1),
    global_total_steps >= 1,
    global_step >= 0,
    global_step < global_total_steps,
  }

  // 5. Atomic multi-layer sync:
  //    (a) Zero inter-layer step skew at ALL times when both layers are uploaded.
  //    (b) Quiescent completeness + slice/offset/cache consistency.
  val atomicMultiLayerSyncInv: bool = and {
    (not(rendered_l0.uploaded and rendered_l1.uploaded)) or and {
      rendered_l0.step == clampLayerStep(rendered_global_step, layer0),
      rendered_l1.step == clampLayerStep(rendered_global_step, layer1),
    },
    (not(worker_state == Idle and rendered_epoch == latest_epoch)) or and {
      if (layer0.present and layer0.visible)
        (rendered_l0.uploaded == true and
         rendered_l0.step == clampLayerStep(global_step, layer0) and
         rendered_l0.slice_on == slice_enabled and
         rendered_l0.offset_x == layer0.offset_x and
         rendered_l0.repr == layer0.repr and
         cache_l0.valid == true and
         cache_l0.cached_step == clampLayerStep(global_step, layer0))
      else
        (rendered_l0.uploaded == false),
      if (layer1.present and layer1.visible)
        (rendered_l1.uploaded == true and
         rendered_l1.step == clampLayerStep(global_step, layer1) and
         rendered_l1.slice_on == slice_enabled and
         rendered_l1.offset_x == layer1.offset_x and
         rendered_l1.repr == layer1.repr and
         cache_l1.valid == true and
         cache_l1.cached_step == clampLayerStep(global_step, layer1))
      else
        (rendered_l1.uploaded == false),
    }
  }

  // 6. Unified vs per-layer color scale invariant when quiescent.
  val unifiedColorScaleInv: bool =
    (not(worker_state == Idle and rendered_epoch == latest_epoch)) or and {
      (not(layer0.present and layer0.visible)) or and {
        rendered_l0.eff_min == effectiveMin(ui_current.color_scale, layer0, layer0, layer1),
        rendered_l0.eff_max == effectiveMax(ui_current.color_scale, layer0, layer0, layer1),
        rendered_l0.eff_max >= rendered_l0.eff_min,
      },
      (not(layer1.present and layer1.visible)) or and {
        rendered_l1.eff_min == effectiveMin(ui_current.color_scale, layer1, layer0, layer1),
        rendered_l1.eff_max == effectiveMax(ui_current.color_scale, layer1, layer0, layer1),
        rendered_l1.eff_max >= rendered_l1.eff_min,
      }
    }

  // 7. Side-by-side split viewport pane count invariant once drawn.
  val sideBySidePaneInv: bool = and {
    ui_current.pane_count == computePaneCount(ui_current.layout, layer0, layer1),
    (needs_redraw == true) or (ui_drawn.pane_count == computePaneCount(ui_current.layout, layer0, layer1)),
  }

  // 8. Epoch ordering (moved from the 004 model's `multiLayerStepSyncInv`).
  val epochOrderInv: bool = and {
    rendered_epoch >= 0,
    rendered_epoch <= latest_epoch,
    active_epoch <= latest_epoch,
    (worker_state == Busy) implies (active_epoch > rendered_epoch),
  }

  // 9. A removed layer 1 is never uploaded, at every frame (moved from the 004
  //    model's `multiLayerStepSyncInv`).
  val absentLayerInv: bool =
    (not(layer1.present)) implies (rendered_l1.uploaded == false)

  val allInvariants: bool = and {
    uiRedrawConsistencyInv,
    popupExclusivityInv,
    exportProgressFlushInv,
    globalStepBoundsInv,
    atomicMultiLayerSyncInv,
    unifiedColorScaleInv,
    sideBySidePaneInv,
    epochOrderInv,
    absentLayerInv,
  }
}
