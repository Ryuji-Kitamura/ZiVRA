// -*- mode: Bluespec; -*-
// Quint model for P3 008-export-progress-ui-scale:
// GUI export with progress redraws, window-message pumping, and a write-side
// helper thread (EXP-017, EXP-007, FR-001..FR-003).
//
// Actors:
//   - main thread: renders frames (Vulkan), hands them to a bounded queue,
//     pumps window messages, and redraws the progress card. It never waits
//     for the helper in one blocking call: it polls (and keeps pumping) until
//     the helper reports its exit, and joins only then.
//   - write-side helper thread: takes frames from the queue, writes them
//     (ffmpeg pipe / encoder / PNG), then finishes the file (ffmpeg wait).
//   - OS / user: posts clicks, keys, and the window's close request.
//
// Failure paths:
//   - a write fails (ffmpeg died, disk full): the main thread notices, waits
//     for the helper to exit, and either starts over as a PNG sequence
//     (`ffmpeg_failed` fallback, frame count restarts at 0) or fails.
//   - rendering a frame fails: the main thread stops the helper and fails.
//
// Not modeled (checked by unit tests instead, see research.md):
//   - time: the redraw throttle of FR-004 (at most 30 per second, at least
//     one per 0.5 s) is a pure function of a clock. Because of the throttle
//     `redrawProgress` may skip counts; the model lets it run at any time.
//   - the display scale (US3) has no concurrency.
//
// Invariants:
//   1. noStaleInputInv: a click / key posted while the export runs never
//      becomes a UI action, even if it is still in the OS queue when the
//      export ends (FR-002).
//   2. closeDeferredInv: a close request is never handled while the export
//      runs, and it is never lost (FR-002).
//   3. progressBoundsInv: 0 <= shown <= rendered <= TOTAL, written <= rendered,
//      the queue never exceeds its capacity, and while frames flow every
//      rendered frame is either written or queued.
//   4. finishingInv: 「仕上げ中」 starts only after the last frame was handed
//      over, and a successful export has shown TOTAL / TOTAL on the card
//      before it ends (FR-003, SC-008-1).
//   5. shownMonotonicInv: within one attempt the frame count on the card
//      never goes down.
//   6. resultInv: the export reports success only when every frame was
//      written and the file was finished without a write error.
//   7. helperJoinInv: the helper is joined only after it reported its exit,
//      and no helper or queued frame is left once the export is over.
//
// Status (2026-12-21, added in 025): the automatic switch to a PNG sequence
// after a write error (`joinAfterAbort`, `can_fallback`,
// `witnessNoFallbackSuccess`) is gone since 012: the GUI checks ffmpeg before
// drawing and asks in a `confirm_fallback` modal, and a PNG choice starts a new
// export. The export flow is now modelled in
// `specs/025-quint-model-review/export_fallback.qnt`. This model is still cited
// for the helper thread's stop (`helperStop`, `src/media/frame_sink.zig`).
module export_progress {
  type Phase = Idle | Frames | Finishing | Aborting | Done
  type Helper = Absent | Running | Exited
  type Attempt = Primary | Fallback
  type Abort = NoAbort | RenderError | WriteError
  type Outcome = Pending | Ok | Err

  pure val TOTAL: int = 2
  pure val QUEUE_CAP: int = 1
  // Clicks / keys the user may post in one run (bounds the state space).
  pure val MAX_INPUTS: int = 2

  var phase: Phase
  var attempt: Attempt
  // The format is a video with `ffmpeg_fallback = png_sequence`.
  var can_fallback: bool
  var abort_reason: Abort
  var result: Outcome

  // Frames handed over by the main thread / waiting in the queue / written.
  var rendered: int
  var queued: int
  var written: int
  // Frame count last drawn on the progress card, and the one before it.
  var shown: int
  var prev_shown: int

  var helper: Helper
  var writer_failed: bool
  // The helper was joined while it was still running (must stay false).
  var joined_running: bool

  // Clicks / keys in the OS queue, by when they were posted.
  var q_during: int
  var q_normal: int
  var inputs_posted: int
  // Inputs posted during the export that became UI actions (must stay 0).
  var stale_handled: int

  // The close request: posted to the OS queue / remembered by the host.
  var os_close: bool
  var close_pending: bool
  var close_requested: bool
  var closed: bool

  pure def exporting(p: Phase): bool = p == Frames or p == Finishing or p == Aborting

  action init = all {
    phase' = Idle,
    attempt' = Primary,
    can_fallback' = false,
    abort_reason' = NoAbort,
    result' = Pending,
    rendered' = 0,
    queued' = 0,
    written' = 0,
    shown' = 0,
    prev_shown' = 0,
    helper' = Absent,
    writer_failed' = false,
    joined_running' = false,
    q_during' = 0,
    q_normal' = 0,
    inputs_posted' = 0,
    stale_handled' = 0,
    os_close' = false,
    close_pending' = false,
    close_requested' = false,
    closed' = false,
  }

  action keepExportKind = all {
    attempt' = attempt,
    can_fallback' = can_fallback,
    abort_reason' = abort_reason,
    result' = result,
  }

  action keepCounts = all {
    rendered' = rendered,
    queued' = queued,
    written' = written,
    shown' = shown,
    prev_shown' = prev_shown,
  }

  action keepHelper = all {
    helper' = helper,
    writer_failed' = writer_failed,
    joined_running' = joined_running,
  }

  action keepInputs = all {
    q_during' = q_during,
    q_normal' = q_normal,
    inputs_posted' = inputs_posted,
    stale_handled' = stale_handled,
  }

  action keepClose = all {
    os_close' = os_close,
    close_pending' = close_pending,
    close_requested' = close_requested,
    closed' = closed,
  }

  // ---------------------------------------------------------------------
  // Main thread: the export
  // ---------------------------------------------------------------------

  // ［書き出し］ after the first 「書き出し中...」 frame was presented (EXP-007).
  action startExport = all {
    phase == Idle,
    not(closed),
    nondet fb = oneOf(Set(true, false))
    all {
      phase' = Frames,
      attempt' = Primary,
      can_fallback' = fb,
      abort_reason' = NoAbort,
      result' = Pending,
      rendered' = 0,
      queued' = 0,
      written' = 0,
      shown' = 0,
      prev_shown' = 0,
      helper' = Running,
      writer_failed' = false,
      joined_running' = joined_running,
      keepInputs,
      keepClose,
    },
  }

  // Render one frame and hand it over. With a full queue this is not enabled:
  // the main thread keeps pumping and redrawing instead of blocking.
  action renderFrame = all {
    phase == Frames,
    not(writer_failed),
    rendered < TOTAL,
    queued < QUEUE_CAP,
    rendered' = rendered + 1,
    queued' = queued + 1,
    written' = written,
    shown' = shown,
    prev_shown' = prev_shown,
    phase' = phase,
    keepExportKind,
    keepHelper,
    keepInputs,
    keepClose,
  }

  // Rendering a frame failed: ask the helper to stop (kills ffmpeg).
  action renderFail = all {
    phase == Frames,
    rendered < TOTAL,
    phase' = Aborting,
    abort_reason' = RenderError,
    attempt' = attempt,
    can_fallback' = can_fallback,
    result' = result,
    keepCounts,
    keepHelper,
    keepInputs,
    keepClose,
  }

  // The last frame was handed over: the card shows 「仕上げ中」 while the
  // helper drains the queue and finishes the file.
  action beginFinishing = all {
    phase == Frames,
    not(writer_failed),
    rendered == TOTAL,
    phase' = Finishing,
    keepCounts,
    keepExportKind,
    keepHelper,
    keepInputs,
    keepClose,
  }

  // The main thread sees the helper's failure flag.
  action noticeWriteFail = all {
    phase == Frames or phase == Finishing,
    writer_failed,
    phase' = Aborting,
    abort_reason' = WriteError,
    attempt' = attempt,
    can_fallback' = can_fallback,
    result' = result,
    keepCounts,
    keepHelper,
    keepInputs,
    keepClose,
  }

  // Redraw the card with the count handed over so far (FR-001, FR-003).
  action redrawProgress = all {
    exporting(phase),
    shown' = rendered,
    prev_shown' = shown,
    rendered' = rendered,
    queued' = queued,
    written' = written,
    phase' = phase,
    keepExportKind,
    keepHelper,
    keepInputs,
    keepClose,
  }

  // Leaves the export: joins the helper, frees queued frames, and drains the
  // OS queue once. Clicks / keys still in the queue are dropped; a close
  // request in the queue is remembered.
  action leaveExport(r: Outcome): bool = all {
    phase' = Done,
    result' = r,
    attempt' = attempt,
    can_fallback' = can_fallback,
    abort_reason' = abort_reason,
    helper' = Absent,
    writer_failed' = writer_failed,
    joined_running' = (joined_running or helper != Exited),
    queued' = 0,
    rendered' = rendered,
    written' = written,
    shown' = shown,
    prev_shown' = prev_shown,
    q_during' = 0,
    q_normal' = 0,
    inputs_posted' = inputs_posted,
    stale_handled' = stale_handled,
    os_close' = false,
    close_pending' = (close_pending or os_close),
    close_requested' = close_requested,
    closed' = closed,
  }

  // The helper finished the file: success. The main thread leaves only
  // after the card has shown TOTAL / TOTAL (it redraws once more if the
  // throttle skipped the last count).
  action joinAfterFinish = all {
    phase == Finishing,
    helper == Exited,
    not(writer_failed),
    shown == TOTAL,
    leaveExport(Ok),
  }

  // The helper exited after an abort. A write error of the first attempt
  // starts over as a PNG sequence when the fallback is allowed; the frame
  // count restarts at 0. Everything else fails.
  action joinAfterAbort = all {
    phase == Aborting,
    helper == Exited,
    if (abort_reason == WriteError and attempt == Primary and can_fallback) all {
      phase' = Frames,
      attempt' = Fallback,
      can_fallback' = can_fallback,
      abort_reason' = NoAbort,
      result' = result,
      rendered' = 0,
      queued' = 0,
      written' = 0,
      shown' = 0,
      prev_shown' = 0,
      helper' = Running,
      writer_failed' = false,
      joined_running' = joined_running,
      keepInputs,
      keepClose,
    } else leaveExport(Err),
  }

  // Back to idle once the completion / failure modal is dismissed.
  action dismissResult = all {
    phase == Done,
    not(closed),
    phase' = Idle,
    result' = Pending,
    attempt' = attempt,
    can_fallback' = can_fallback,
    abort_reason' = abort_reason,
    keepCounts,
    keepHelper,
    keepInputs,
    keepClose,
  }

  // ---------------------------------------------------------------------
  // Helper thread
  // ---------------------------------------------------------------------

  // Write one queued frame.
  action writeFrame = all {
    helper == Running,
    phase == Frames or phase == Finishing,
    not(writer_failed),
    queued > 0,
    queued' = queued - 1,
    written' = written + 1,
    rendered' = rendered,
    shown' = shown,
    prev_shown' = prev_shown,
    phase' = phase,
    keepExportKind,
    keepHelper,
    keepInputs,
    keepClose,
  }

  // A write or the finishing step failed: set the flag and exit. Queued
  // frames stay in the queue until the main thread frees them.
  action writeFail = all {
    helper == Running,
    phase == Frames or phase == Finishing,
    not(writer_failed),
    helper' = Exited,
    writer_failed' = true,
    joined_running' = joined_running,
    phase' = phase,
    keepExportKind,
    keepCounts,
    keepInputs,
    keepClose,
  }

  // Every frame was written and the file was finished (ffmpeg exited with 0).
  action helperFinish = all {
    helper == Running,
    phase == Finishing,
    not(writer_failed),
    queued == 0,
    helper' = Exited,
    writer_failed' = writer_failed,
    joined_running' = joined_running,
    phase' = phase,
    keepExportKind,
    keepCounts,
    keepInputs,
    keepClose,
  }

  // The main thread asked the helper to stop.
  action helperStop = all {
    helper == Running,
    phase == Aborting,
    helper' = Exited,
    writer_failed' = writer_failed,
    joined_running' = joined_running,
    phase' = phase,
    keepExportKind,
    keepCounts,
    keepInputs,
    keepClose,
  }

  // ---------------------------------------------------------------------
  // OS / user and the main thread's message pump
  // ---------------------------------------------------------------------

  // The user clicks or presses a key.
  action userInput = all {
    not(closed),
    inputs_posted < MAX_INPUTS,
    inputs_posted' = inputs_posted + 1,
    q_during' = if (exporting(phase)) q_during + 1 else q_during,
    q_normal' = if (exporting(phase)) q_normal else q_normal + 1,
    stale_handled' = stale_handled,
    phase' = phase,
    keepExportKind,
    keepCounts,
    keepHelper,
    keepClose,
  }

  // The user presses the window's close button (once).
  action userClose = all {
    not(close_requested),
    os_close' = true,
    close_requested' = true,
    close_pending' = close_pending,
    closed' = closed,
    phase' = phase,
    keepExportKind,
    keepCounts,
    keepHelper,
    keepInputs,
  }

  // Export in progress: a click / key taken from the OS is dropped.
  action pumpInputDuringExport = all {
    exporting(phase),
    q_during + q_normal > 0,
    q_during' = if (q_normal > 0) q_during else q_during - 1,
    q_normal' = if (q_normal > 0) q_normal - 1 else q_normal,
    inputs_posted' = inputs_posted,
    stale_handled' = stale_handled,
    phase' = phase,
    keepExportKind,
    keepCounts,
    keepHelper,
    keepClose,
  }

  // Normal event loop: a click / key becomes a UI action.
  action pumpInputIdle = all {
    not(exporting(phase)),
    not(closed),
    q_during + q_normal > 0,
    q_during' = if (q_normal > 0) q_during else q_during - 1,
    q_normal' = if (q_normal > 0) q_normal - 1 else q_normal,
    stale_handled' = if (q_normal > 0) stale_handled else stale_handled + 1,
    inputs_posted' = inputs_posted,
    phase' = phase,
    keepExportKind,
    keepCounts,
    keepHelper,
    keepClose,
  }

  // The close request is taken from the OS queue: remembered during the
  // export, handled at once otherwise.
  action pumpClose = all {
    os_close,
    not(closed),
    os_close' = false,
    close_requested' = close_requested,
    close_pending' = exporting(phase),
    closed' = not(exporting(phase)),
    phase' = phase,
    keepExportKind,
    keepCounts,
    keepHelper,
    keepInputs,
  }

  // Event loop after the export: a remembered close is handled as usual.
  action handlePendingClose = all {
    not(exporting(phase)),
    close_pending,
    close_pending' = false,
    closed' = true,
    os_close' = os_close,
    close_requested' = close_requested,
    phase' = phase,
    keepExportKind,
    keepCounts,
    keepHelper,
    keepInputs,
  }

  action step = any {
    startExport,
    renderFrame,
    renderFail,
    beginFinishing,
    noticeWriteFail,
    redrawProgress,
    joinAfterFinish,
    joinAfterAbort,
    dismissResult,
    writeFrame,
    writeFail,
    helperFinish,
    helperStop,
    userInput,
    userClose,
    pumpInputDuringExport,
    pumpInputIdle,
    pumpClose,
    handlePendingClose,
  }

  // 1.
  val noStaleInputInv: bool = stale_handled == 0

  // 2.
  val closeDeferredInv: bool = and {
    not(closed and exporting(phase)),
    // A requested close is in the OS queue, remembered, or handled.
    not(close_requested) or os_close or close_pending or closed,
  }

  // 3.
  val progressBoundsInv: bool = and {
    0 <= shown,
    shown <= rendered,
    0 <= written,
    written <= rendered,
    rendered <= TOTAL,
    0 <= queued,
    queued <= QUEUE_CAP,
    not(phase == Frames or phase == Finishing) or rendered == written + queued,
  }

  // 4.
  val finishingInv: bool = and {
    phase != Finishing or rendered == TOTAL,
    result != Ok or shown == TOTAL,
  }

  // 5.
  val shownMonotonicInv: bool = prev_shown <= shown

  // 6.
  val resultInv: bool = and {
    result != Ok or (written == TOTAL and not(writer_failed) and phase == Done),
    (result == Pending) == (phase != Done),
  }

  // 7.
  val helperJoinInv: bool = and {
    not(joined_running),
    (helper == Absent) == not(exporting(phase)),
    exporting(phase) or queued == 0,
  }

  val allInvariants: bool = and {
    noStaleInputInv,
    closeDeferredInv,
    progressBoundsInv,
    finishingInv,
    shownMonotonicInv,
    resultInv,
    helperJoinInv,
  }

  // ---------------------------------------------------------------------
  // Reachability witnesses: each of these must be VIOLATED by `quint run`
  // (the state it forbids is reachable), otherwise the invariants above
  // could hold only because the model never gets there.
  // ---------------------------------------------------------------------

  // A successful export exists.
  val witnessNoSuccess: bool = result != Ok
  // A PNG-sequence fallback that succeeds exists.
  val witnessNoFallbackSuccess: bool = not(result == Ok and attempt == Fallback)
  // A failed export exists.
  val witnessNoFailure: bool = result != Err
  // A close request taken during the export is still remembered when it ends.
  val witnessNoDeferredClose: bool = not(close_pending and phase == Done)
  // The main thread waits with a full queue.
  val witnessNoFullQueue: bool = not(phase == Frames and queued == QUEUE_CAP and rendered < TOTAL)
  // An input posted during the export is still queued when the export ends.
  val witnessNoLateInput: bool = not(phase == Finishing and helper == Exited and q_during > 0)
}
