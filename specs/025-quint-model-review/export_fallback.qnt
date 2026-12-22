// -*- mode: Bluespec; -*-
// Quint model for 025-quint-model-review (US2): the GUI export with the
// check before rendering, the `confirm_fallback` modal and its ways out, the
// partial video of a failed encode, and F5 (reload) while the export runs or
// asks (FR-003, FR-004; 012 FR-001..FR-004, FR-025, FR-028; 021 FR-003,
// FR-004). Changed in 026 (FR-010): nothing unfinished is left after a failed
// export, whatever stopped it (026 FR-002).
//
// A copy of the 008 model `specs/008-export-progress-ui-scale/export_progress.qnt`,
// which stays as it is (a record of 008). This model is its successor for the
// flow of the export; the 008 properties (progress, 「仕上げ中」, dropped
// inputs, the deferred close, the join order) are carried over unchanged.
//
// Code this model follows (lines of the working tree of 025, branched from
// `993da9a`; the clean-up of 026 is named by its function, not by lines):
//   - `src/studio/studio_host.zig`
//       2993-3017   `.export_media` (output check, then the ffmpeg check,
//                   then the export) and `.export_fallback_accept`
//       3342-3401   `studioVideoOutputCheck`, `studioVideoPrecheck`,
//                   `studioFallbackPromptAfter`
//       3539-3580   leaving the export: success, `confirm_fallback`, failure
//       1474-1558   events taken during the export (dropped / close remembered)
//       1815-1860   keys: no menu command (F5) while a modal is open or the
//                   export runs; Esc / Space / arrows still pass
//       2579        `reloadFolderLayers` does nothing while the export runs
//                   or asks
//       10898       a close request in the normal event loop quits
//       11151-11152 after the export: a remembered close quits, also when
//                   the export ended in `confirm_fallback`
//   - `src/media/video_exporter.zig` `exportMedia`: since 026 every export
//     writes under a temporary name next to the output
//     (`.<name>.zvr-tmp`; a folder for a PNG sequence) and puts it in place
//     only after it succeeded. When writing fails, whatever the reason (a
//     failed render, ffmpeg, a write error), the temporary file or folder is
//     removed and the output is not touched (026 FR-001, FR-002; 026
//     data-model.md 2 and 3). Before 026 only the video of a failed ffmpeg
//     was deleted (350-354).
//   - `src/media/frame_sink.zig` 224-259 (ffmpeg not found / no encoder is
//     known when the video is opened, before any frame), 333-351 (ffmpeg
//     failed), 353-364 (a failed render stops ffmpeg; `FrameSink.abort`
//     itself deletes nothing, `exportMedia` does),
//     459-498 and 533-582 (the writer thread and its join).
//   - `src/ui/studio_overlay.zig` 1265-1270 (`showExportFallbackPrompt`),
//     1278-1291 (`dismissExportResult`), 1684-1698 and 1713-1716
//     (`handleEscape`), 2703-2716 (`hitTestExportResult`: `×`, ［やめる］,
//     ［連番PNG で書き出す］, outside the card), 3184-3189 (accept).
//
// What changed against the 008 copy (025 data-model.md 2.1):
//   A. Phases `Settings` (the export settings modal), `ConfirmFallback` and
//      `Quit` are new. `Idle` means that no modal is open. `startExport` is
//      replaced by `openSettings` and `submit`.
//   B. `Attempt` is `Video` / `Png` (008: `Primary` / `Fallback`).
//   C. The 008 `WriteError` is split: `EncodeError` (ffmpeg failed, was not
//      found, or has no encoder: asks in `ConfirmFallback`) and `WriteError`
//      (anything else: fails). `fail_kind` is what the writer thread saw.
//   D. `can_fallback`, the silent switch to PNG in `joinAfterAbort`, and the
//      witness `witnessNoFallbackSuccess` are removed: today nothing switches
//      without asking (012 FR-002). A PNG export after the modal is a new
//      export from frame 0 (`confirmAccept`).
//   E. `leaveExport` takes the phase it ends in (`Done` or `ConfirmFallback`);
//      both join the helper and drain the OS queue as in 008.
//   F. `dismissResult` follows the code: the completion modal closes to
//      `Idle`, the failure modal goes back to `Settings` (008: always `Idle`).
//   G. `pumpClose` and `handlePendingClose` are as in 008 except in
//      `ConfirmFallback`, where `windowCloseInConfirm` takes their place and
//      ends in `Quit`.
//   H. `pressF5` and the reload counters are new.
//
// Small numbers instead of the real sizes: 2 frames, a queue of 1, at most
// 2 queued clicks / keys, at most 3 presses of F5. What this cannot check:
//   - time (the redraw throttle), as in 008;
//   - the frame between ［書き出し］ and the blocking export (the 「書き出し中...」
//     frame is presented by the normal event loop first): `submit` is one step;
//   - files of earlier exports: `video_partial` and `on_disk` are about the
//     current request only and are reset by `submit`;
//   - the temporary name and the step that puts it in place: while the
//     export runs, `video_partial` and `on_disk` stand for what is written
//     under the temporary name, and after a success for the output. That a
//     file of the same name from before the export stays untouched is checked
//     by the tests of 026, not here;
//   - the menu itself (it cannot be opened under a modal: 013 `ui_shell.qnt`);
//     F5 is the only way to ask for a reload here;
//   - the reload itself: 025 `playback_reload.qnt`.
//
// The two differences between the code and a requirement that 025 recorded
// were settled in 026:
//   - #35: a close request while `ConfirmFallback` is shown quits the app
//     (`studio_host.zig` 10898, 11151). 012 FR-003 said closing the window is
//     the same as ［やめる］ (back to the settings). 026 took what the code
//     does as right (026 FR-007; 012 FR-003 has a note): the `×` of the main
//     window quits, and the model still follows the code and checks that
//     nothing is left on disk (`quitWritesNothingInv`).
//   - #34: a failed render of a video left the partial file. 026 changed the
//     code (above), so `noPartialVideoInv` has no exception any more,
//     `noPartialOutputInv` is new, and the invariant that 025 kept outside
//     `allInvariants` for this is gone.
//
// Invariants (1-7 are the 008 ones, word for word):
//   1. noStaleInputInv: a click / key posted while the export runs never
//      becomes a UI action, even if it is still in the OS queue when the
//      export ends (008 FR-002).
//   2. closeDeferredInv: a close request is never handled while the export
//      runs, and it is never lost (008 FR-002).
//   3. progressBoundsInv: 0 <= shown <= rendered <= TOTAL, written <= rendered,
//      the queue never exceeds its capacity, and while frames flow every
//      rendered frame is either written or queued.
//   4. finishingInv: 「仕上げ中」 starts only after the last frame was handed
//      over, and a successful export has shown TOTAL / TOTAL on the card
//      before it ends (008 FR-003, SC-008-1).
//   5. shownMonotonicInv: within one attempt the frame count on the card
//      never goes down.
//   6. resultInv: the export reports success only when every frame was
//      written and the file was finished without a write error.
//   7. helperJoinInv: the helper is joined only after it reported its exit,
//      and no helper or queued frame is left once the export is over.
//   8. noSilentFallbackInv: a PNG sequence is written only when the settings
//      chose it or the user chose it in the modal (012 FR-002).
//   9. confirmOnlyForEncodeInv: the modal is shown only for a video whose
//      ffmpeg was unusable before rendering (nothing rendered or written), or
//      whose writer thread failed with an encode error.
//  10. precheckFirstInv: a video is rendered only after the output check and
//      the ffmpeg check passed, and the modal of the check before rendering is
//      shown only after the output check passed (012 FR-028).
//  11. noPartialVideoInv: no partial video is left in the modal, after
//      quitting from it, or in `Settings` / `Idle`, also after a failed
//      render (012 FR-004, 026 FR-002).
//  12. noReloadWhileBusyInv: no reload starts while the export runs or asks
//      (012 FR-025).
//  13. quitWritesNothingInv: quitting from the modal leaves nothing on disk.
//  14. dismissToSettingsInv: every way out of the modal other than
//      ［連番PNG で書き出す］ and closing the window ends in `Settings`
//      (012 FR-003).
//  15. noPartialOutputInv: a failed export leaves nothing on disk, in any
//      format: nothing when the failure modal is shown, and nothing once an
//      aborted export is over (026 FR-002).
module export_fallback {
  type Phase = Idle | Settings | Frames | Finishing | Aborting | Done | ConfirmFallback | Quit
  type Helper = Absent | Running | Exited
  type Attempt = Video | Png
  type Abort = NoAbort | RenderError | EncodeError | WriteError
  type Outcome = Pending | Ok | Err
  // What the writer thread failed with.
  type FailKind = NoFail | FfmpegFailed | FfmpegNotFound | EncoderUnavailable | OtherError
  type ConfirmReason = NoConfirm | Precheck | Midway
  // How the `confirm_fallback` modal was dismissed.
  type Dismiss = NotDismissed | Cancel | CloseX | Scrim | Esc

  pure val TOTAL: int = 2
  pure val QUEUE_CAP: int = 1
  // Clicks / keys the user may post in one run (bounds the state space).
  pure val MAX_INPUTS: int = 2
  // Presses of F5 in one run (bounds the state space).
  pure val MAX_F5: int = 3

  var phase: Phase
  var attempt: Attempt
  var abort_reason: Abort
  var result: Outcome

  // The request of the last ［書き出し］: the format chosen in the settings,
  // and what the checks will find (chosen when it is submitted).
  var chosen: Attempt
  // The video file can be made (`studioVideoOutputCheck`).
  var dest_ok: bool
  // An ffmpeg that can encode it was found (`studioVideoPrecheck`).
  var ffmpeg_ok: bool
  // The modal's text can be built after a failed export
  // (`studioFallbackPromptAfter`).
  var prompt_ok: bool
  var confirm_reason: ConfirmReason
  // The PNG export was started with ［連番PNG で書き出す］.
  var png_started_by_user: bool
  var last_dismiss: Dismiss

  // Frames handed over by the main thread / waiting in the queue / written.
  var rendered: int
  var queued: int
  var written: int
  // Frame count last drawn on the progress card, and the one before it.
  var shown: int
  var prev_shown: int

  var helper: Helper
  var writer_failed: bool
  var fail_kind: FailKind
  // The helper was joined while it was still running (must stay false).
  var joined_running: bool

  // An unfinished video file of this request is on disk.
  var video_partial: bool
  // Files of this request on disk: PNG frames, or 1 for the video file.
  var on_disk: int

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

  // F5: presses, where it was pressed, and the reloads that started.
  var f5_pressed: int
  var f5_in_export: bool
  var f5_in_confirm: bool
  var reloads: int
  // Reloads that started while the export ran or asked (must stay 0).
  var reloads_while_busy: int

  pure def exporting(p: Phase): bool = p == Frames or p == Finishing or p == Aborting

  // `studioModalOpen` (`studio_host.zig` 1856-1860): the export modal is in
  // any phase but `closed`.
  pure def modalOpen(p: Phase): bool = p != Idle and p != Quit

  // The export runs or asks (012 FR-025). Used by the counters only, never by
  // a guard.
  pure def busy(p: Phase): bool = exporting(p) or p == ConfirmFallback

  pure def isEncodeFail(k: FailKind): bool =
    k == FfmpegFailed or k == FfmpegNotFound or k == EncoderUnavailable

  // What the writer thread can fail with. A video that cannot be opened
  // (no ffmpeg, no encoder, or another error) fails before its first frame
  // (`frame_sink.zig` 224-259); afterwards only ffmpeg can fail (a broken
  // pipe or its exit code, 333-351). A PNG frame fails with a write error.
  pure def failKinds(a: Attempt, w: int): Set[FailKind] =
    if (a == Png) Set(OtherError)
    else if (w == 0) Set(FfmpegFailed, FfmpegNotFound, EncoderUnavailable, OtherError)
    else Set(FfmpegFailed)

  action init = all {
    phase' = Idle,
    attempt' = Video,
    abort_reason' = NoAbort,
    result' = Pending,
    chosen' = Video,
    dest_ok' = true,
    ffmpeg_ok' = true,
    prompt_ok' = true,
    confirm_reason' = NoConfirm,
    png_started_by_user' = false,
    last_dismiss' = NotDismissed,
    rendered' = 0,
    queued' = 0,
    written' = 0,
    shown' = 0,
    prev_shown' = 0,
    helper' = Absent,
    writer_failed' = false,
    fail_kind' = NoFail,
    joined_running' = false,
    video_partial' = false,
    on_disk' = 0,
    q_during' = 0,
    q_normal' = 0,
    inputs_posted' = 0,
    stale_handled' = 0,
    os_close' = false,
    close_pending' = false,
    close_requested' = false,
    closed' = false,
    f5_pressed' = 0,
    f5_in_export' = false,
    f5_in_confirm' = false,
    reloads' = 0,
    reloads_while_busy' = 0,
  }

  action keepExportKind = all {
    attempt' = attempt,
    abort_reason' = abort_reason,
    result' = result,
  }

  action keepRequest = all {
    chosen' = chosen,
    dest_ok' = dest_ok,
    ffmpeg_ok' = ffmpeg_ok,
    prompt_ok' = prompt_ok,
    confirm_reason' = confirm_reason,
    png_started_by_user' = png_started_by_user,
    last_dismiss' = last_dismiss,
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
    fail_kind' = fail_kind,
    joined_running' = joined_running,
  }

  action keepDisk = all {
    video_partial' = video_partial,
    on_disk' = on_disk,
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

  action keepReload = all {
    f5_pressed' = f5_pressed,
    f5_in_export' = f5_in_export,
    f5_in_confirm' = f5_in_confirm,
    reloads' = reloads,
    reloads_while_busy' = reloads_while_busy,
  }

  // ---------------------------------------------------------------------
  // Main thread: the settings, the checks, and the modal
  // ---------------------------------------------------------------------

  // ［画像保存］ / ［動画出力］ open the export settings
  // (`studio_host.zig` 2982-2989).
  action openSettings = all {
    phase == Idle,
    not(closed),
    not(close_pending),
    phase' = Settings,
    keepExportKind,
    keepRequest,
    keepCounts,
    keepHelper,
    keepDisk,
    keepInputs,
    keepClose,
    keepReload,
  }

  // Esc / `×` / ［閉じる］ on the settings (`studio_overlay.zig` 1713-1716).
  action closeSettings = all {
    phase == Settings,
    not(closed),
    not(close_pending),
    phase' = Idle,
    last_dismiss' = NotDismissed,
    chosen' = chosen,
    dest_ok' = dest_ok,
    ffmpeg_ok' = ffmpeg_ok,
    prompt_ok' = prompt_ok,
    confirm_reason' = confirm_reason,
    png_started_by_user' = png_started_by_user,
    keepExportKind,
    keepCounts,
    keepHelper,
    keepDisk,
    keepInputs,
    keepClose,
    keepReload,
  }

  // ［書き出し］ (`.export_media`, `studio_host.zig` 2990-3007). A video is
  // checked first: the output file (2993; a file that cannot be made fails
  // with nothing rendered, 012 FR-028), then ffmpeg (2996-3001; an unusable
  // one asks in `confirm_fallback` with nothing rendered, 012 FR-001).
  // Otherwise the export starts after the first 「書き出し中...」 frame was
  // presented (3003-3006, 008 EXP-007). A PNG sequence chosen in the settings
  // is not checked.
  action submit = all {
    phase == Settings,
    not(closed),
    not(close_pending),
    nondet fmt = oneOf(Set(Video, Png))
    nondet d = oneOf(Set(true, false))
    nondet f = oneOf(Set(true, false))
    nondet p = oneOf(Set(true, false))
    val target: Phase =
      if (fmt == Video and not(d)) Done
      else if (fmt == Video and not(f)) ConfirmFallback
      else Frames
    all {
      phase' = target,
      attempt' = fmt,
      abort_reason' = NoAbort,
      result' = if (target == Done) Err else Pending,
      chosen' = fmt,
      dest_ok' = d,
      ffmpeg_ok' = f,
      prompt_ok' = p,
      confirm_reason' = if (target == ConfirmFallback) Precheck else NoConfirm,
      png_started_by_user' = false,
      last_dismiss' = NotDismissed,
      rendered' = 0,
      queued' = 0,
      written' = 0,
      shown' = 0,
      prev_shown' = 0,
      helper' = if (target == Frames) Running else Absent,
      writer_failed' = false,
      fail_kind' = NoFail,
      joined_running' = joined_running,
      // A new request has a new file name (`resolveNonClobberPathAlloc`).
      video_partial' = false,
      on_disk' = 0,
      keepInputs,
      keepClose,
      keepReload,
    },
  }

  // ［連番PNG で書き出す］ / ［連番PNG で書き直す］ (`studio_overlay.zig`
  // 2712-2714, 3184-3189; `.export_fallback_accept`, `studio_host.zig`
  // 3008-3017): the kept request starts again as a PNG sequence, as a new
  // export from frame 0.
  action confirmAccept = all {
    phase == ConfirmFallback,
    not(closed),
    not(close_pending),
    phase' = Frames,
    attempt' = Png,
    abort_reason' = NoAbort,
    result' = Pending,
    png_started_by_user' = true,
    chosen' = chosen,
    dest_ok' = dest_ok,
    ffmpeg_ok' = ffmpeg_ok,
    prompt_ok' = prompt_ok,
    confirm_reason' = confirm_reason,
    last_dismiss' = last_dismiss,
    rendered' = 0,
    queued' = 0,
    written' = 0,
    shown' = 0,
    prev_shown' = 0,
    helper' = Running,
    writer_failed' = false,
    fail_kind' = NoFail,
    joined_running' = joined_running,
    keepDisk,
    keepInputs,
    keepClose,
    keepReload,
  }

  // The phase a dismissed modal goes to (`dismissExportResult`,
  // `studio_overlay.zig` 1282-1287: `confirm_fallback` -> `configuring`).
  pure def dismissTarget(how: Dismiss): Phase = Settings

  // ［やめる］ (`modal_close_btn`), `×` (`modal_close_x`), a click outside the
  // card (`hitTestExportResult` returns no widget, `studio_overlay.zig`
  // 2703-2716), or Esc (`handleEscape`, 1694-1697; `studio_host.zig` 1763,
  // 1830): back to the settings, which are kept. Nothing is written.
  action confirmDismiss(how: Dismiss): bool = all {
    phase == ConfirmFallback,
    not(closed),
    not(close_pending),
    phase' = dismissTarget(how),
    last_dismiss' = how,
    chosen' = chosen,
    dest_ok' = dest_ok,
    ffmpeg_ok' = ffmpeg_ok,
    prompt_ok' = prompt_ok,
    confirm_reason' = confirm_reason,
    png_started_by_user' = png_started_by_user,
    keepExportKind,
    keepCounts,
    keepHelper,
    keepDisk,
    keepInputs,
    keepClose,
    keepReload,
  }

  // A close request while the modal is shown quits the app: taken by the
  // normal event loop (`studio_host.zig` 10898), or remembered during an
  // export that ended in the modal (11151-11152). 012 FR-003 asks for
  // ［やめる］ instead; see the head of this file.
  action windowCloseInConfirm = all {
    phase == ConfirmFallback,
    not(closed),
    os_close or close_pending,
    phase' = Quit,
    os_close' = false,
    close_pending' = false,
    close_requested' = close_requested,
    closed' = true,
    keepExportKind,
    keepRequest,
    keepCounts,
    keepHelper,
    keepDisk,
    keepInputs,
    keepReload,
  }

  // ---------------------------------------------------------------------
  // Main thread: the export (as in 008)
  // ---------------------------------------------------------------------

  // Render one frame and hand it over. With a full queue this is not enabled:
  // the main thread keeps pumping and redrawing instead of blocking
  // (`frame_sink.zig` 537-555).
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
    keepRequest,
    keepHelper,
    keepDisk,
    keepInputs,
    keepClose,
    keepReload,
  }

  // Rendering a frame failed: ask the helper to stop (kills ffmpeg;
  // `frame_sink.zig` 546-549, 558-560).
  action renderFail = all {
    phase == Frames,
    rendered < TOTAL,
    phase' = Aborting,
    abort_reason' = RenderError,
    attempt' = attempt,
    result' = result,
    keepRequest,
    keepCounts,
    keepHelper,
    keepDisk,
    keepInputs,
    keepClose,
    keepReload,
  }

  // The last frame was handed over: the card shows 「仕上げ中」 while the
  // helper drains the queue and finishes the file (`no_more`,
  // `frame_sink.zig` 557-563).
  action beginFinishing = all {
    phase == Frames,
    not(writer_failed),
    rendered == TOTAL,
    phase' = Finishing,
    keepCounts,
    keepExportKind,
    keepRequest,
    keepHelper,
    keepDisk,
    keepInputs,
    keepClose,
    keepReload,
  }

  // The main thread sees the helper's failure flag. A video whose ffmpeg
  // failed, was not found, or has no encoder comes back as one of the three
  // `Ffmpeg...` errors (`video_exporter.zig` 369-383, `applyVideoFallback`
  // with `.fail`); everything else is a plain error.
  action noticeWriteFail = all {
    phase == Frames or phase == Finishing,
    writer_failed,
    phase' = Aborting,
    abort_reason' = if (attempt == Video and isEncodeFail(fail_kind)) EncodeError else WriteError,
    attempt' = attempt,
    result' = result,
    keepRequest,
    keepCounts,
    keepHelper,
    keepDisk,
    keepInputs,
    keepClose,
    keepReload,
  }

  // Redraw the card with the count handed over so far (008 FR-001, FR-003;
  // `ProgressPresenter.onProgress`, `studio_host.zig` 1514-1520, called for
  // every frame and while waiting, `frame_sink.zig` 500-515).
  action redrawProgress = all {
    exporting(phase),
    shown' = rendered,
    prev_shown' = shown,
    rendered' = rendered,
    queued' = queued,
    written' = written,
    phase' = phase,
    keepExportKind,
    keepRequest,
    keepHelper,
    keepDisk,
    keepInputs,
    keepClose,
    keepReload,
  }

  // Leaves the export for `p` (`Done` or `ConfirmFallback`): joins the
  // helper, frees queued frames, and drains the OS queue once. Clicks / keys
  // still in the queue are dropped; a close request in the queue is
  // remembered (`ProgressPresenter.leave`, `studio_host.zig` 1553-1558, 3562).
  // The caller sets `confirm_reason`, `video_partial` and `on_disk`.
  action leaveExport(p: Phase, r: Outcome): bool = all {
    phase' = p,
    result' = r,
    attempt' = attempt,
    abort_reason' = abort_reason,
    chosen' = chosen,
    dest_ok' = dest_ok,
    ffmpeg_ok' = ffmpeg_ok,
    prompt_ok' = prompt_ok,
    png_started_by_user' = png_started_by_user,
    last_dismiss' = last_dismiss,
    helper' = Absent,
    writer_failed' = writer_failed,
    fail_kind' = fail_kind,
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
    keepReload,
  }

  // The helper finished the file: success. The main thread leaves only
  // after the card has shown TOTAL / TOTAL (it redraws once more if the
  // throttle skipped the last count; `studio_host.zig` 3560).
  action joinAfterFinish = all {
    phase == Finishing,
    helper == Exited,
    not(writer_failed),
    shown == TOTAL,
    leaveExport(Done, Ok),
    confirm_reason' = confirm_reason,
    keepDisk,
  }

  // The helper exited after an abort (`studio_host.zig` 3563-3587). A video
  // that ended with an encode error asks in `confirm_fallback` (3564-3577)
  // when the modal's text can be built (3573); everything else shows the
  // failure modal. Whatever stopped the export (a failed render, ffmpeg, a
  // write error), `exportMedia` removes what was written under the temporary
  // name before it returns the error, so nothing of this request is on disk
  // afterwards (026 FR-002, 026 data-model.md 2). Before 026 only the video
  // of a failed ffmpeg was deleted.
  action joinAfterAbort = all {
    phase == Aborting,
    helper == Exited,
    val asks = abort_reason == EncodeError and attempt == Video and prompt_ok
    all {
      leaveExport(if (asks) ConfirmFallback else Done, if (asks) Pending else Err),
      confirm_reason' = if (asks) Midway else confirm_reason,
      video_partial' = false,
      on_disk' = 0,
    },
  }

  // The completion modal closes (［OK］ / `×` / outside / Esc); the failure
  // modal goes back to the settings, which are kept (`dismissExportResult`,
  // `studio_overlay.zig` 1278-1291).
  action dismissResult = all {
    phase == Done,
    not(closed),
    phase' = if (result == Ok) Idle else Settings,
    result' = Pending,
    attempt' = attempt,
    abort_reason' = abort_reason,
    keepRequest,
    keepCounts,
    keepHelper,
    keepDisk,
    keepInputs,
    keepClose,
    keepReload,
  }

  // ---------------------------------------------------------------------
  // Helper thread (as in 008; `frame_sink.zig` 449-488)
  // ---------------------------------------------------------------------

  // Write one queued frame (`writerRun`, `frame_sink.zig` 474-486). ffmpeg
  // has made the video file by then.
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
    video_partial' = (attempt == Video),
    on_disk' = if (attempt == Video) 1 else on_disk + 1,
    phase' = phase,
    keepExportKind,
    keepRequest,
    keepHelper,
    keepInputs,
    keepClose,
    keepReload,
  }

  // A write or the finishing step failed: set the flag and exit. Queued
  // frames stay in the queue until the main thread frees them. An ffmpeg
  // that failed had started, so its file may be there (`writerRun`,
  // `frame_sink.zig` 465-469, 484; `finishVideo`, 333-351).
  action writeFail = all {
    helper == Running,
    phase == Frames or phase == Finishing,
    not(writer_failed),
    nondet k = oneOf(failKinds(attempt, written))
    all {
      helper' = Exited,
      writer_failed' = true,
      fail_kind' = k,
      joined_running' = joined_running,
      video_partial' = (video_partial or k == FfmpegFailed),
      on_disk' = if (k == FfmpegFailed) 1 else on_disk,
      phase' = phase,
      keepExportKind,
      keepRequest,
      keepCounts,
      keepInputs,
      keepClose,
      keepReload,
    },
  }

  // Every frame was written and the file was finished (ffmpeg exited with 0;
  // `frame_sink.zig` 483, 333-351).
  action helperFinish = all {
    helper == Running,
    phase == Finishing,
    not(writer_failed),
    queued == 0,
    helper' = Exited,
    writer_failed' = writer_failed,
    fail_kind' = fail_kind,
    joined_running' = joined_running,
    video_partial' = false,
    on_disk' = on_disk,
    phase' = phase,
    keepExportKind,
    keepRequest,
    keepCounts,
    keepInputs,
    keepClose,
    keepReload,
  }

  // The main thread asked the helper to stop (`stop`, `frame_sink.zig`
  // 473-477). What was written under the temporary name is still there
  // (`FrameSink.abort`, 353-364, deletes nothing); `joinAfterAbort` removes it.
  action helperStop = all {
    helper == Running,
    phase == Aborting,
    helper' = Exited,
    writer_failed' = writer_failed,
    fail_kind' = fail_kind,
    joined_running' = joined_running,
    phase' = phase,
    keepExportKind,
    keepRequest,
    keepCounts,
    keepDisk,
    keepInputs,
    keepClose,
    keepReload,
  }

  // ---------------------------------------------------------------------
  // OS / user and the main thread's message pump
  // ---------------------------------------------------------------------

  // The user clicks or presses a key (the OS queue; taken by `win.pollEvent`,
  // `studio_host.zig` 10889, or by the export's drain, 1474-1487).
  action userInput = all {
    not(closed),
    inputs_posted < MAX_INPUTS,
    inputs_posted' = inputs_posted + 1,
    q_during' = if (exporting(phase)) q_during + 1 else q_during,
    q_normal' = if (exporting(phase)) q_normal else q_normal + 1,
    stale_handled' = stale_handled,
    phase' = phase,
    keepExportKind,
    keepRequest,
    keepCounts,
    keepHelper,
    keepDisk,
    keepClose,
    keepReload,
  }

  // The user presses F5 (「再読み込み」).
  //   - During the export it is a key in the OS queue like any other, and is
  //     dropped there (`exportEventAction`, `studio_host.zig` 1718-1724).
  //   - Otherwise it is a menu command only while no modal is open
  //     (1821-1826, `studioModalOpen` 1856-1860), and `reloadFolderLayers`
  //     itself does nothing while the export runs or asks (2579).
  // The reload is one step here (025 `playback_reload.qnt` models it).
  action pressF5 = all {
    not(closed),
    f5_pressed < MAX_F5,
    f5_pressed' = f5_pressed + 1,
    if (exporting(phase)) all {
      inputs_posted < MAX_INPUTS,
      inputs_posted' = inputs_posted + 1,
      q_during' = q_during + 1,
      q_normal' = q_normal,
      stale_handled' = stale_handled,
      f5_in_export' = true,
      f5_in_confirm' = f5_in_confirm,
      reloads' = reloads,
      reloads_while_busy' = reloads_while_busy,
    } else {
      val is_command = not(modalOpen(phase))
      val reload_runs = not(phase == Frames or phase == Finishing or phase == Aborting or phase == ConfirmFallback)
      val started = is_command and reload_runs
      all {
        keepInputs,
        f5_in_export' = f5_in_export,
        f5_in_confirm' = (f5_in_confirm or phase == ConfirmFallback),
        reloads' = if (started) reloads + 1 else reloads,
        reloads_while_busy' = if (started and busy(phase)) reloads_while_busy + 1 else reloads_while_busy,
      }
    },
    phase' = phase,
    keepExportKind,
    keepRequest,
    keepCounts,
    keepHelper,
    keepDisk,
    keepClose,
  }

  // The user presses the window's close button (once; `.close_requested`).
  action userClose = all {
    not(close_requested),
    os_close' = true,
    close_requested' = true,
    close_pending' = close_pending,
    closed' = closed,
    phase' = phase,
    keepExportKind,
    keepRequest,
    keepCounts,
    keepHelper,
    keepDisk,
    keepInputs,
    keepReload,
  }

  // Export in progress: a click / key taken from the OS is dropped
  // (`exportEventAction`, `studio_host.zig` 1718-1724).
  action pumpInputDuringExport = all {
    exporting(phase),
    q_during + q_normal > 0,
    q_during' = if (q_normal > 0) q_during else q_during - 1,
    q_normal' = if (q_normal > 0) q_normal - 1 else q_normal,
    inputs_posted' = inputs_posted,
    stale_handled' = stale_handled,
    phase' = phase,
    keepExportKind,
    keepRequest,
    keepCounts,
    keepHelper,
    keepDisk,
    keepClose,
    keepReload,
  }

  // Normal event loop: a click / key becomes a UI action (`studio_host.zig`
  // 10889 and below).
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
    keepRequest,
    keepCounts,
    keepHelper,
    keepDisk,
    keepClose,
    keepReload,
  }

  // The close request is taken from the OS queue: remembered during the
  // export (`.remember_close`, `studio_host.zig` 1720, 1483), handled at once
  // otherwise (10898; in the modal: `windowCloseInConfirm`).
  action pumpClose = all {
    os_close,
    not(closed),
    phase != ConfirmFallback,
    os_close' = false,
    close_requested' = close_requested,
    close_pending' = exporting(phase),
    closed' = not(exporting(phase)),
    phase' = phase,
    keepExportKind,
    keepRequest,
    keepCounts,
    keepHelper,
    keepDisk,
    keepInputs,
    keepReload,
  }

  // Event loop after the export: a remembered close is handled as usual
  // (`studio_host.zig` 11151; in the modal: `windowCloseInConfirm`).
  action handlePendingClose = all {
    not(exporting(phase)),
    phase != ConfirmFallback,
    close_pending,
    close_pending' = false,
    closed' = true,
    os_close' = os_close,
    close_requested' = close_requested,
    phase' = phase,
    keepExportKind,
    keepRequest,
    keepCounts,
    keepHelper,
    keepDisk,
    keepInputs,
    keepReload,
  }

  action step = any {
    openSettings,
    closeSettings,
    submit,
    confirmAccept,
    nondet how = oneOf(Set(Cancel, CloseX, Scrim, Esc))
    confirmDismiss(how),
    windowCloseInConfirm,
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
    pressF5,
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

  // 8.
  val noSilentFallbackInv: bool =
    not((exporting(phase) or phase == Done) and attempt == Png) or chosen == Png or png_started_by_user

  // 9.
  val confirmOnlyForEncodeInv: bool = phase != ConfirmFallback or and {
    chosen == Video,
    attempt == Video,
    or {
      and {
        confirm_reason == Precheck,
        not(ffmpeg_ok),
        not(writer_failed),
        rendered == 0,
        written == 0,
        on_disk == 0,
      },
      and {
        confirm_reason == Midway,
        writer_failed,
        isEncodeFail(fail_kind),
      },
    },
  }

  // 10.
  val precheckFirstInv: bool = and {
    not(exporting(phase) and attempt == Video) or (dest_ok and ffmpeg_ok),
    not(phase == ConfirmFallback and confirm_reason == Precheck) or dest_ok,
  }

  // 11.
  val noPartialVideoInv: bool = and {
    not(phase == ConfirmFallback or phase == Quit) or not(video_partial),
    not((phase == Settings or phase == Idle) and video_partial),
  }

  // 12.
  val noReloadWhileBusyInv: bool = reloads_while_busy == 0

  // 13.
  val quitWritesNothingInv: bool = phase != Quit or on_disk == 0

  // 14.
  val dismissToSettingsInv: bool = last_dismiss == NotDismissed or phase == Settings

  // 15. Not "nothing on disk in `Settings`": after a PNG sequence succeeded,
  // `openSettings` goes back to the settings with its files in place.
  val noPartialOutputInv: bool = and {
    not(phase == Done and result == Err) or on_disk == 0,
    on_disk == 0 or exporting(phase) or abort_reason == NoAbort,
  }

  val allInvariants: bool = and {
    noStaleInputInv,
    closeDeferredInv,
    progressBoundsInv,
    finishingInv,
    shownMonotonicInv,
    resultInv,
    helperJoinInv,
    noSilentFallbackInv,
    confirmOnlyForEncodeInv,
    precheckFirstInv,
    noPartialVideoInv,
    noReloadWhileBusyInv,
    quitWritesNothingInv,
    dismissToSettingsInv,
    noPartialOutputInv,
  }

  // ---------------------------------------------------------------------
  // Reachability witnesses: each of these must be VIOLATED by `quint run`
  // (the state it forbids is reachable), otherwise the invariants above
  // could hold only because the model never gets there.
  // ---------------------------------------------------------------------

  // A successful export exists.
  val witnessNoSuccess: bool = result != Ok
  // A failed export exists.
  val witnessNoFailure: bool = result != Err
  // A close request taken during the export is still remembered when it ends.
  val witnessNoDeferredClose: bool = not(close_pending and phase == Done)
  // The main thread waits with a full queue.
  val witnessNoFullQueue: bool = not(phase == Frames and queued == QUEUE_CAP and rendered < TOTAL)
  // An input posted during the export is still queued when the export ends.
  val witnessNoLateInput: bool = not(phase == Finishing and helper == Exited and q_during > 0)
  // The check before rendering asks.
  val witnessNoPrecheckConfirm: bool = not(phase == ConfirmFallback and confirm_reason == Precheck)
  // An export that failed on the way asks.
  val witnessNoMidwayConfirm: bool = not(phase == ConfirmFallback and confirm_reason == Midway)
  // A PNG export chosen in the modal succeeds.
  val witnessNoPngAfterConfirm: bool = not(result == Ok and attempt == Png and png_started_by_user)
  // Esc on the modal goes back to the settings.
  val witnessNoEscBack: bool = not(phase == Settings and last_dismiss == Esc)
  // F5 was pressed during an export and while the modal was shown, and no
  // reload started there.
  val witnessNoF5Ignored: bool = not(f5_in_export and f5_in_confirm and reloads_while_busy == 0)
  // F5 with no modal open starts a reload (`noReloadWhileBusyInv` is not
  // true only because nothing ever reloads).
  val witnessNoReloadIdle: bool = reloads == 0
  // The app quits from the modal after an export failed on the way
  // (`quitWritesNothingInv` is checked on a state that exists).
  val witnessNoQuitFromConfirm: bool = not(phase == Quit and confirm_reason == Midway)
}
