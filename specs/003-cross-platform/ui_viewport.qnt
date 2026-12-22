// -*- mode: Bluespec; -*-
// Quint Formal Specification for P3 003-cross-platform:
// Tactile UI State Layer / Modal Immediate Dismissal Redraw Guarantee
// + Multi-Scalar / Representation / Time-Axis Async Viewport Coalescing Model.
//
// Proves two critical guarantees:
// 1. UI Redraw Invariant (uiRedrawConsistencyInv):
//    Any visual UI transition — hover target change, button press/release,
//    modal open, or modal close (via [x], [Close], or outside click) —
//    NEVER leaves stale visual state on screen without `needs_redraw == true`.
//    (Directly prevents the 002 bug where closing the modal mutated state
//    before `isPointerOverUi` was checked, leaving `needs_redraw == false`.)
// 2. Async Viewport Epoch Convergence (epochOrderingInv & exactConvergenceInv):
//    Rapid changes to timestep, plane slice, active scalar field, time variable,
//    or representation mode coalesce monotonically and converge without stale commits.
//
// Status (2026-12-21, added in 025): the viewport request part is still the
// reference (`src/mesh/playback_controller.zig` cites it). The UI layer part
// (what opens over the window and the Esc order) is now
// `specs/013-panel-and-preferences/ui_shell.qnt`; loading and caching is
// `specs/025-quint-model-review/playback_reload.qnt`.

module ui_viewport {
  type WorkerState = Idle | Busy
  type ModalKind = NoModal | OpenPickerModal | ExportModal
  type ReprMode = ReprAuto | ReprSurface | ReprWireframe | ReprPoints

  pure val MAX_EPOCH = 5
  pure val WIDGETS = Set(0, 1, 2, 3) // 0 = none/background, 1..3 = interactive controls
  pure val SCALARS = Set(0, 1)       // e.g. 0 = point:temp, 1 = cell:pressure
  pure val TIME_AXES = Set(0, 1)     // e.g. 0 = FieldData TimeValue, 1 = sequence index

  type UiVisualState = {
    modal: ModalKind,
    hovered_widget: int,
    pressed_widget: int,
    dark_theme: bool
  }

  type ViewportReq = {
    epoch: int,
    step: int,
    slice_on: bool,
    repr: ReprMode,
    scalar_id: int,
    time_axis_id: int
  }

  // Current logical UI state vs last painted UI state on swapchain
  var ui_current: UiVisualState
  var ui_drawn: UiVisualState
  var needs_redraw: bool

  // Async mesh/scalar/slice/time worker pipeline
  var total_steps: int
  var latest_req: ViewportReq
  var active_req: ViewportReq
  var rendered_req: ViewportReq
  var worker_state: WorkerState

  action init = all {
    val init_ui = {
      modal: NoModal,
      hovered_widget: 0,
      pressed_widget: 0,
      dark_theme: true,
    }
    val init_req = {
      epoch: 0,
      step: 0,
      slice_on: false,
      repr: ReprAuto,
      scalar_id: 0,
      time_axis_id: 0,
    }
    all {
      ui_current' = init_ui,
      ui_drawn' = init_ui,
      needs_redraw' = false,
      total_steps' = 3,
      latest_req' = init_req,
      active_req' = init_req,
      rendered_req' = init_req,
      worker_state' = Idle,
    }
  }

  // Non-dragging pointer motion updates hover state and marks dirty whenever visual state differs
  action pointerMove(target_widget: int): bool = all {
    val next_ui = { ...ui_current, hovered_widget: target_widget }
    all {
      ui_current' = next_ui,
      needs_redraw' = (needs_redraw or (next_ui != ui_drawn)),
      ui_drawn' = ui_drawn,
      total_steps' = total_steps,
      latest_req' = latest_req,
      active_req' = active_req,
      rendered_req' = rendered_req,
      worker_state' = worker_state,
    }
  }

  // Pointer press on widget or outside active modal (target_widget == 0 closes modal immediately)
  action pointerDown(target_widget: int): bool = all {
    val next_modal =
      if (ui_current.modal != NoModal and target_widget == 0) NoModal
      else ui_current.modal
    val next_pressed =
      if (ui_current.modal != NoModal and target_widget == 0) 0
      else target_widget
    val next_ui = {
      ...ui_current,
      modal: next_modal,
      hovered_widget: target_widget,
      pressed_widget: next_pressed,
    }
    all {
      ui_current' = next_ui,
      needs_redraw' = (needs_redraw or (next_ui != ui_drawn)),
      ui_drawn' = ui_drawn,
      total_steps' = total_steps,
      latest_req' = latest_req,
      active_req' = active_req,
      rendered_req' = rendered_req,
      worker_state' = worker_state,
    }
  }

  // Pointer release completes click action (open/close modal or toggle theme)
  action pointerUp(next_modal: ModalKind, toggle_theme: bool): bool = all {
    val next_theme = if (toggle_theme) not(ui_current.dark_theme) else ui_current.dark_theme
    val next_ui = {
      ...ui_current,
      modal: next_modal,
      pressed_widget: 0,
      dark_theme: next_theme,
    }
    all {
      ui_current' = next_ui,
      needs_redraw' = (needs_redraw or (next_ui != ui_drawn)),
      ui_drawn' = ui_drawn,
      total_steps' = total_steps,
      latest_req' = latest_req,
      active_req' = active_req,
      rendered_req' = rendered_req,
      worker_state' = worker_state,
    }
  }

  // User updates viewport parameters (step, slice, representation, scalar field, or time variable)
  action updateViewportReq(
    new_step: int,
    new_slice: bool,
    new_repr: ReprMode,
    new_scalar: int,
    new_time_axis: int
  ): bool = all {
    latest_req.epoch < MAX_EPOCH,
    new_step >= 0,
    new_step < total_steps,
    latest_req' = {
      epoch: latest_req.epoch + 1,
      step: new_step,
      slice_on: new_slice,
      repr: new_repr,
      scalar_id: new_scalar,
      time_axis_id: new_time_axis,
    },
    ui_current' = ui_current,
    ui_drawn' = ui_drawn,
    needs_redraw' = true,
    total_steps' = total_steps,
    active_req' = active_req,
    rendered_req' = rendered_req,
    worker_state' = worker_state,
  }

  action workerStart: bool = all {
    worker_state == Idle,
    rendered_req.epoch < latest_req.epoch,
    worker_state' = Busy,
    active_req' = latest_req,
    latest_req' = latest_req,
    rendered_req' = rendered_req,
    total_steps' = total_steps,
    ui_current' = ui_current,
    ui_drawn' = ui_drawn,
    needs_redraw' = needs_redraw,
  }

  action workerFinishCommit: bool = all {
    worker_state == Busy,
    active_req.epoch == latest_req.epoch,
    worker_state' = Idle,
    rendered_req' = active_req,
    needs_redraw' = true,
    active_req' = active_req,
    latest_req' = latest_req,
    total_steps' = total_steps,
    ui_current' = ui_current,
    ui_drawn' = ui_drawn,
  }

  action workerAbortStale: bool = all {
    worker_state == Busy,
    active_req.epoch < latest_req.epoch,
    worker_state' = Idle,
    rendered_req' = rendered_req,
    active_req' = active_req,
    latest_req' = latest_req,
    total_steps' = total_steps,
    ui_current' = ui_current,
    ui_drawn' = ui_drawn,
    needs_redraw' = needs_redraw,
  }

  // Swapchain / offscreen render pass flushes pending UI & viewport changes
  action renderFrame: bool = all {
    needs_redraw == true,
    ui_drawn' = ui_current,
    needs_redraw' = false,
    ui_current' = ui_current,
    total_steps' = total_steps,
    latest_req' = latest_req,
    active_req' = active_req,
    rendered_req' = rendered_req,
    worker_state' = worker_state,
  }

  action idleQuiescent: bool = all {
    needs_redraw == false,
    worker_state == Idle,
    rendered_req.epoch == latest_req.epoch,
    ui_current' = ui_current,
    ui_drawn' = ui_drawn,
    needs_redraw' = needs_redraw,
    total_steps' = total_steps,
    latest_req' = latest_req,
    active_req' = active_req,
    rendered_req' = rendered_req,
    worker_state' = worker_state,
  }

  action step = any {
    nondet w = WIDGETS.oneOf()
    pointerMove(w),
    nondet w2 = WIDGETS.oneOf()
    pointerDown(w2),
    nondet m = Set(NoModal, OpenPickerModal, ExportModal).oneOf()
    nondet t = Set(false, true).oneOf()
    pointerUp(m, t),
    nondet s = Set(0, 1, 2).oneOf()
    nondet sl = Set(false, true).oneOf()
    nondet r = Set(ReprAuto, ReprSurface, ReprWireframe, ReprPoints).oneOf()
    nondet sc = SCALARS.oneOf()
    nondet ta = TIME_AXES.oneOf()
    updateViewportReq(s, sl, r, sc, ta),
    workerStart,
    workerFinishCommit,
    workerAbortStale,
    renderFrame,
    idleQuiescent,
  }

  // Invariant 1: No silent UI mutation without scheduling a frame redraw.
  // If needs_redraw is false, the drawn screen MUST match current logical UI state
  // (including closed modals, hover highlight, pressed state, and theme).
  val uiRedrawConsistencyInv = (
    (needs_redraw == false) implies (ui_drawn == ui_current)
  )

  // Invariant 2: Monotonic epoch ordering across rapid scalar/repr/time/slice updates.
  val epochOrderingInv = and {
    rendered_req.epoch >= 0,
    rendered_req.epoch <= latest_req.epoch,
    active_req.epoch <= latest_req.epoch,
    (worker_state == Busy) implies (active_req.epoch > rendered_req.epoch),
  }

  // Invariant 3: Valid step bounds at all times.
  val validStepBoundsInv = and {
    latest_req.step >= 0,
    latest_req.step < total_steps,
    active_req.step >= 0,
    active_req.step < total_steps,
    rendered_req.step >= 0,
    rendered_req.step < total_steps,
  }

  // Invariant 4: Quiescent worker guarantees rendered viewport equals latest request.
  val exactConvergenceInv = (
    (worker_state == Idle and rendered_req.epoch == latest_req.epoch)
      implies (rendered_req == latest_req)
  )

  val allInvariants = and {
    uiRedrawConsistencyInv,
    epochOrderingInv,
    validStepBoundsInv,
    exactConvergenceInv,
  }
}
