// -*- mode: Bluespec; -*-
// Quint Formal Specification for P3 004-ux-and-layers:
// Multi-Layer Heterogeneous Timestep Synchronized Playback,
// Modal / FPS-Popup Mutual Exclusion, Pre-Export 1-Frame Progress Flush,
// and UI Redraw Consistency Model.
//
// Proves five core invariants:
// 1. uiRedrawConsistencyInv:
//    No UI transition (modal open/close, FPS popup open/pick/close, picker sort toggle,
//    layer add/remove/visibility toggle) ever leaves `needs_redraw == false`
//    while `ui_drawn != ui_current`.
// 2. popupExclusivityInv:
//    Whenever any modal dialog (OpenPicker, ExportConfig, ExportingProgress,
//    ExportComplete) is open, the timeline FPS selector popup MUST be closed.
// 3. exportProgressFlushInv:
//    Blocking media export completion (`ExportCompleteModal`) is only reachable
//    after at least one swapchain frame has actually painted `ExportingProgressModal`
//    (`export_progress_flushed == true`), preventing frozen/unannounced export hangs.
// 4. globalStepBoundsInv:
//    `global_total_steps == max(1, max_{present layer} step_count)` and `global_step`
//    always remains within `[0, global_total_steps - 1]` even when layers with
//    larger step counts are removed dynamically.
// 5. multiLayerStepSyncInv:
//    When the async worker is quiescent (`worker_state == Idle` and
//    `rendered_epoch == latest_epoch`), every present & visible layer `i` displays
//    exact clamped step `min(global_step, layer_i.step_count - 1)`, and every
//    removed or hidden layer has `gpu_uploaded == false` / `drawn == false`.

module layer_sync {
  type WorkerState = Idle | Busy
  type ModalKind =
    | NoModal
    | OpenPickerModal
    | ExportConfigModal
    | ExportingProgressModal
    | ExportCompleteModal

  type PickerSort = SortModifiedDesc | SortNameAsc
  type ReprMode = ReprAuto | ReprSurface | ReprWireframe | ReprPoints

  pure val MAX_EPOCH = 5
  pure val STEP_COUNTS = Set(1, 2, 3)
  pure val FPS_CHOICES = Set(5, 15, 24, 30, 60, 120)

  type LayerSpec = {
    present: bool,
    visible: bool,
    step_count: int,
    repr: ReprMode
  }

  type LayerRenderState = {
    uploaded: bool,
    step: int,
    repr: ReprMode
  }

  type UiVisualState = {
    modal: ModalKind,
    fps_popup_open: bool,
    fps: int,
    picker_sort: PickerSort,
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

  var layer0: LayerSpec
  var layer1: LayerSpec
  var global_total_steps: int
  var global_step: int

  var ui_current: UiVisualState
  var ui_drawn: UiVisualState
  var needs_redraw: bool
  var export_progress_flushed: bool

  var latest_epoch: int
  var active_epoch: int
  var rendered_epoch: int
  var worker_state: WorkerState

  var active_step: int
  var active_l0: LayerSpec
  var active_l1: LayerSpec

  var rendered_l0: LayerRenderState
  var rendered_l1: LayerRenderState

  pure def buildUiState(
    m: ModalKind,
    popup: bool,
    fps_val: int,
    sort_val: PickerSort,
    l0: LayerSpec,
    l1: LayerSpec
  ): UiVisualState = {
    modal: m,
    fps_popup_open: popup,
    fps: fps_val,
    picker_sort: sort_val,
    l0_present: l0.present,
    l0_visible: l0.visible,
    l1_present: l1.present,
    l1_visible: l1.visible,
  }

  action init = all {
    val init_l0 = { present: true, visible: true, step_count: 3, repr: ReprAuto }
    val init_l1 = { present: false, visible: false, step_count: 1, repr: ReprAuto }
    val init_ui = buildUiState(NoModal, false, 15, SortModifiedDesc, init_l0, init_l1)
    all {
      layer0' = init_l0,
      layer1' = init_l1,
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
      active_l0' = init_l0,
      active_l1' = init_l1,
      rendered_l0' = { uploaded: true, step: 0, repr: ReprAuto },
      rendered_l1' = { uploaded: false, step: 0, repr: ReprAuto },
    }
  }

  // Toggle or open FPS popup (only allowed when no modal dialog is open)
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
      global_total_steps' = global_total_steps,
      global_step' = global_step,
      latest_epoch' = latest_epoch,
      active_epoch' = active_epoch,
      rendered_epoch' = rendered_epoch,
      worker_state' = worker_state,
      active_step' = active_step,
      active_l0' = active_l0,
      active_l1' = active_l1,
      rendered_l0' = rendered_l0,
      rendered_l1' = rendered_l1,
    }
  }

  // Pick a target FPS from the YouTube-style popup; auto-closes the popup immediately
  action selectFpsFromPopup(new_fps: int): bool = all {
    ui_current.modal == NoModal,
    ui_current.fps_popup_open == true,
    val next_ui = { ...ui_current, fps: new_fps, fps_popup_open: false }
    all {
      ui_current' = next_ui,
      needs_redraw' = (needs_redraw or (next_ui != ui_drawn)),
      ui_drawn' = ui_drawn,
      export_progress_flushed' = export_progress_flushed,
      layer0' = layer0,
      layer1' = layer1,
      global_total_steps' = global_total_steps,
      global_step' = global_step,
      latest_epoch' = latest_epoch,
      active_epoch' = active_epoch,
      rendered_epoch' = rendered_epoch,
      worker_state' = worker_state,
      active_step' = active_step,
      active_l0' = active_l0,
      active_l1' = active_l1,
      rendered_l0' = rendered_l0,
      rendered_l1' = rendered_l1,
    }
  }

  // Open OpenPicker or ExportConfig modal (auto-closes FPS popup for exclusivity)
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
      global_total_steps' = global_total_steps,
      global_step' = global_step,
      latest_epoch' = latest_epoch,
      active_epoch' = active_epoch,
      rendered_epoch' = rendered_epoch,
      worker_state' = worker_state,
      active_step' = active_step,
      active_l0' = active_l0,
      active_l1' = active_l1,
      rendered_l0' = rendered_l0,
      rendered_l1' = rendered_l1,
    }
  }

  // Toggle file picker sort order (default SortModifiedDesc <-> SortNameAsc)
  action togglePickerSort: bool = all {
    ui_current.modal == OpenPickerModal,
    val next_sort =
      if (ui_current.picker_sort == SortModifiedDesc) SortNameAsc else SortModifiedDesc
    val next_ui = { ...ui_current, picker_sort: next_sort }
    all {
      ui_current' = next_ui,
      needs_redraw' = (needs_redraw or (next_ui != ui_drawn)),
      ui_drawn' = ui_drawn,
      export_progress_flushed' = export_progress_flushed,
      layer0' = layer0,
      layer1' = layer1,
      global_total_steps' = global_total_steps,
      global_step' = global_step,
      latest_epoch' = latest_epoch,
      active_epoch' = active_epoch,
      rendered_epoch' = rendered_epoch,
      worker_state' = worker_state,
      active_step' = active_step,
      active_l0' = active_l0,
      active_l1' = active_l1,
      rendered_l0' = rendered_l0,
      rendered_l1' = rendered_l1,
    }
  }

  // Start export from ExportConfigModal: enters ExportingProgressModal and demands 1-frame flush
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
      global_total_steps' = global_total_steps,
      global_step' = global_step,
      latest_epoch' = latest_epoch,
      active_epoch' = active_epoch,
      rendered_epoch' = rendered_epoch,
      worker_state' = worker_state,
      active_step' = active_step,
      active_l0' = active_l0,
      active_l1' = active_l1,
      rendered_l0' = rendered_l0,
      rendered_l1' = rendered_l1,
    }
  }

  // Complete export ONLY after ExportingProgressModal has been painted onto the screen
  action finishExport: bool = all {
    ui_current.modal == ExportingProgressModal,
    ui_drawn.modal == ExportingProgressModal,
    export_progress_flushed == true,
    val next_ui = { ...ui_current, modal: ExportCompleteModal, fps_popup_open: false }
    all {
      ui_current' = next_ui,
      needs_redraw' = true,
      export_progress_flushed' = true,
      ui_drawn' = ui_drawn,
      layer0' = layer0,
      layer1' = layer1,
      global_total_steps' = global_total_steps,
      global_step' = global_step,
      latest_epoch' = latest_epoch,
      active_epoch' = active_epoch,
      rendered_epoch' = rendered_epoch,
      worker_state' = worker_state,
      active_step' = active_step,
      active_l0' = active_l0,
      active_l1' = active_l1,
      rendered_l0' = rendered_l0,
      rendered_l1' = rendered_l1,
    }
  }

  // Dismiss any dismissible modal or popup ([OK/Close], [x], or outside click)
  action dismissModalOrPopup: bool = all {
    ui_current.modal != ExportingProgressModal,
    (ui_current.modal != NoModal or ui_current.fps_popup_open == true),
    val next_ui = { ...ui_current, modal: NoModal, fps_popup_open: false }
    all {
      ui_current' = next_ui,
      needs_redraw' = (needs_redraw or (next_ui != ui_drawn)),
      export_progress_flushed' =
        if (ui_current.modal == ExportCompleteModal) false else export_progress_flushed,
      ui_drawn' = ui_drawn,
      layer0' = layer0,
      layer1' = layer1,
      global_total_steps' = global_total_steps,
      global_step' = global_step,
      latest_epoch' = latest_epoch,
      active_epoch' = active_epoch,
      rendered_epoch' = rendered_epoch,
      worker_state' = worker_state,
      active_step' = active_step,
      active_l0' = active_l0,
      active_l1' = active_l1,
      rendered_l0' = rendered_l0,
      rendered_l1' = rendered_l1,
    }
  }

  // Add or update overlay layer 1 (heterogeneous step_count & representation)
  action addOrUpdateLayer1(steps: int, r: ReprMode): bool = all {
    latest_epoch < MAX_EPOCH,
    val next_l1 = { present: true, visible: true, step_count: steps, repr: r }
    val next_total = computeTotalSteps(layer0, next_l1)
    val next_gstep = minInt(global_step, next_total - 1)
    val next_ui = buildUiState(
      ui_current.modal,
      ui_current.fps_popup_open,
      ui_current.fps,
      ui_current.picker_sort,
      layer0,
      next_l1
    )
    all {
      layer0' = layer0,
      layer1' = next_l1,
      global_total_steps' = next_total,
      global_step' = next_gstep,
      ui_current' = next_ui,
      ui_drawn' = ui_drawn,
      needs_redraw' = true,
      export_progress_flushed' = export_progress_flushed,
      latest_epoch' = latest_epoch + 1,
      active_epoch' = active_epoch,
      rendered_epoch' = rendered_epoch,
      worker_state' = worker_state,
      active_step' = active_step,
      active_l0' = active_l0,
      active_l1' = active_l1,
      rendered_l0' = rendered_l0,
      rendered_l1' = rendered_l1,
    }
  }

  // Toggle visibility (eye icon) on layer 0 or layer 1
  action toggleLayerVisibility(slot: int): bool = all {
    latest_epoch < MAX_EPOCH,
    (slot == 0 and layer0.present) or (slot == 1 and layer1.present),
    val next_l0 = if (slot == 0) { ...layer0, visible: not(layer0.visible) } else layer0
    val next_l1 = if (slot == 1) { ...layer1, visible: not(layer1.visible) } else layer1
    val next_ui = buildUiState(
      ui_current.modal,
      ui_current.fps_popup_open,
      ui_current.fps,
      ui_current.picker_sort,
      next_l0,
      next_l1
    )
    all {
      layer0' = next_l0,
      layer1' = next_l1,
      global_total_steps' = global_total_steps,
      global_step' = global_step,
      ui_current' = next_ui,
      ui_drawn' = ui_drawn,
      needs_redraw' = true,
      export_progress_flushed' = export_progress_flushed,
      latest_epoch' = latest_epoch + 1,
      active_epoch' = active_epoch,
      rendered_epoch' = rendered_epoch,
      worker_state' = worker_state,
      active_step' = active_step,
      active_l0' = active_l0,
      active_l1' = active_l1,
      rendered_l0' = rendered_l0,
      rendered_l1' = rendered_l1,
    }
  }

  // Remove layer 1 and re-clamp global_step if layer 1 had more steps than layer 0
  action removeLayer1: bool = all {
    latest_epoch < MAX_EPOCH,
    layer1.present == true,
    val next_l1 = { present: false, visible: false, step_count: 1, repr: ReprAuto }
    val next_total = computeTotalSteps(layer0, next_l1)
    val next_gstep = minInt(global_step, next_total - 1)
    val next_ui = buildUiState(
      ui_current.modal,
      ui_current.fps_popup_open,
      ui_current.fps,
      ui_current.picker_sort,
      layer0,
      next_l1
    )
    all {
      layer0' = layer0,
      layer1' = next_l1,
      global_total_steps' = next_total,
      global_step' = next_gstep,
      ui_current' = next_ui,
      ui_drawn' = ui_drawn,
      needs_redraw' = true,
      export_progress_flushed' = export_progress_flushed,
      latest_epoch' = latest_epoch + 1,
      active_epoch' = active_epoch,
      rendered_epoch' = rendered_epoch,
      worker_state' = worker_state,
      active_step' = active_step,
      active_l0' = active_l0,
      active_l1' = active_l1,
      rendered_l0' = rendered_l0,
      rendered_l1' = { uploaded: false, step: 0, repr: ReprAuto },
    }
  }

  // Scrub or advance synchronized global timeline step
  action seekGlobalStep(target_step: int): bool = all {
    latest_epoch < MAX_EPOCH,
    target_step >= 0,
    target_step < global_total_steps,
    global_step' = target_step,
    latest_epoch' = latest_epoch + 1,
    needs_redraw' = true,
    layer0' = layer0,
    layer1' = layer1,
    global_total_steps' = global_total_steps,
    ui_current' = ui_current,
    ui_drawn' = ui_drawn,
    export_progress_flushed' = export_progress_flushed,
    active_epoch' = active_epoch,
    rendered_epoch' = rendered_epoch,
    worker_state' = worker_state,
    active_step' = active_step,
    active_l0' = active_l0,
    active_l1' = active_l1,
    rendered_l0' = rendered_l0,
    rendered_l1' = rendered_l1,
  }

  action workerStart: bool = all {
    worker_state == Idle,
    rendered_epoch < latest_epoch,
    worker_state' = Busy,
    active_epoch' = latest_epoch,
    active_step' = global_step,
    active_l0' = layer0,
    active_l1' = layer1,
    layer0' = layer0,
    layer1' = layer1,
    global_total_steps' = global_total_steps,
    global_step' = global_step,
    ui_current' = ui_current,
    ui_drawn' = ui_drawn,
    needs_redraw' = needs_redraw,
    export_progress_flushed' = export_progress_flushed,
    latest_epoch' = latest_epoch,
    rendered_epoch' = rendered_epoch,
    rendered_l0' = rendered_l0,
    rendered_l1' = rendered_l1,
  }

  action workerFinishCommit: bool = all {
    worker_state == Busy,
    active_epoch == latest_epoch,
    worker_state' = Idle,
    rendered_epoch' = active_epoch,
    rendered_l0' = {
      uploaded: (active_l0.present and active_l0.visible),
      step: clampLayerStep(active_step, active_l0),
      repr: active_l0.repr,
    },
    rendered_l1' = {
      uploaded: (active_l1.present and active_l1.visible),
      step: clampLayerStep(active_step, active_l1),
      repr: active_l1.repr,
    },
    needs_redraw' = true,
    layer0' = layer0,
    layer1' = layer1,
    global_total_steps' = global_total_steps,
    global_step' = global_step,
    ui_current' = ui_current,
    ui_drawn' = ui_drawn,
    export_progress_flushed' = export_progress_flushed,
    latest_epoch' = latest_epoch,
    active_epoch' = active_epoch,
    active_step' = active_step,
    active_l0' = active_l0,
    active_l1' = active_l1,
  }

  action workerAbortStale: bool = all {
    worker_state == Busy,
    active_epoch < latest_epoch,
    worker_state' = Idle,
    layer0' = layer0,
    layer1' = layer1,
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
    active_l0' = active_l0,
    active_l1' = active_l1,
    rendered_l0' = rendered_l0,
    rendered_l1' = rendered_l1,
  }

  // Swapchain frame presentation flushes pending UI state (including ExportingProgressModal)
  action renderFrame: bool = all {
    needs_redraw == true,
    ui_drawn' = ui_current,
    needs_redraw' = false,
    export_progress_flushed' = (
      export_progress_flushed or (ui_current.modal == ExportingProgressModal)
    ),
    ui_current' = ui_current,
    layer0' = layer0,
    layer1' = layer1,
    global_total_steps' = global_total_steps,
    global_step' = global_step,
    latest_epoch' = latest_epoch,
    active_epoch' = active_epoch,
    rendered_epoch' = rendered_epoch,
    worker_state' = worker_state,
    active_step' = active_step,
    active_l0' = active_l0,
    active_l1' = active_l1,
    rendered_l0' = rendered_l0,
    rendered_l1' = rendered_l1,
  }

  action idleQuiescent: bool = all {
    needs_redraw == false,
    worker_state == Idle,
    rendered_epoch == latest_epoch,
    layer0' = layer0,
    layer1' = layer1,
    global_total_steps' = global_total_steps,
    global_step' = global_step,
    ui_current' = ui_current,
    ui_drawn' = ui_drawn,
    needs_redraw' = needs_redraw,
    export_progress_flushed' = export_progress_flushed,
    latest_epoch' = latest_epoch,
    active_epoch' = active_epoch,
    rendered_epoch' = rendered_epoch,
    worker_state' = worker_state,
    active_step' = active_step,
    active_l0' = active_l0,
    active_l1' = active_l1,
    rendered_l0' = rendered_l0,
    rendered_l1' = rendered_l1,
  }

  action step = any {
    toggleFpsPopup,
    nondet f = FPS_CHOICES.oneOf()
    selectFpsFromPopup(f),
    nondet m = Set(OpenPickerModal, ExportConfigModal).oneOf()
    openModal(m),
    togglePickerSort,
    beginExport,
    finishExport,
    dismissModalOrPopup,
    nondet sc = STEP_COUNTS.oneOf()
    nondet r = Set(ReprAuto, ReprSurface, ReprWireframe, ReprPoints).oneOf()
    addOrUpdateLayer1(sc, r),
    nondet slot = Set(0, 1).oneOf()
    toggleLayerVisibility(slot),
    removeLayer1,
    nondet gs = Set(0, 1, 2).oneOf()
    seekGlobalStep(gs),
    workerStart,
    workerFinishCommit,
    workerAbortStale,
    renderFrame,
    idleQuiescent,
  }

  // Invariant 1: No silent UI mutation without scheduling a frame redraw.
  val uiRedrawConsistencyInv = (
    (needs_redraw == false) implies (ui_drawn == ui_current)
  )

  // Invariant 2: Mutual exclusion between modal dialogs and timeline FPS popup.
  val popupExclusivityInv = (
    (ui_current.modal != NoModal) implies (ui_current.fps_popup_open == false)
  )

  // Invariant 3: ExportCompleteModal is never reached without flushing ExportingProgressModal first.
  val exportProgressFlushInv = (
    (ui_current.modal == ExportCompleteModal) implies (export_progress_flushed == true)
  )

  // Invariant 4: Global timeline bounds always track max step count across active layers.
  val globalStepBoundsInv = and {
    global_total_steps == computeTotalSteps(layer0, layer1),
    global_total_steps >= 1,
    global_step >= 0,
    global_step < global_total_steps,
  }

  // Invariant 5: Epoch monotonicity + exact multi-layer clamped step convergence when quiescent.
  val multiLayerStepSyncInv = and {
    rendered_epoch >= 0,
    rendered_epoch <= latest_epoch,
    active_epoch <= latest_epoch,
    (worker_state == Busy) implies (active_epoch > rendered_epoch),
    (not(layer1.present)) implies (rendered_l1.uploaded == false),
    (worker_state == Idle and rendered_epoch == latest_epoch) implies and {
      rendered_l0.uploaded == (layer0.present and layer0.visible),
      rendered_l1.uploaded == (layer1.present and layer1.visible),
      (layer0.present and layer0.visible)
        implies (rendered_l0.step == clampLayerStep(global_step, layer0) and rendered_l0.repr == layer0.repr),
      (layer1.present and layer1.visible)
        implies (rendered_l1.step == clampLayerStep(global_step, layer1) and rendered_l1.repr == layer1.repr),
    }
  }

  val allInvariants = and {
    uiRedrawConsistencyInv,
    popupExclusivityInv,
    exportProgressFlushInv,
    globalStepBoundsInv,
    multiLayerStepSyncInv,
  }
}
