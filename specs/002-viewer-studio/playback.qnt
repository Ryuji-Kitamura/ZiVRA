// -*- mode: Bluespec; -*-
// Quint Formal Specification for P3 002-viewer-studio:
// Unified Time-Series Playback + Plane Slice Async Cancellation & Coalescing Model
//
// Models a UI / Timeline / MCP controller updating a composite viewport request
// (timestep_idx, slice_enabled, slice_pos) while a background worker loads/slices
// the latest requested state without blocking the render thread or leaking stale frames.
//
// Status (2026-12-21, added in 025): still the reference for the playback
// controller (`src/mesh/playback_controller.zig` says it conforms to this
// model). The worker side (two-lock parsing, `seq_gen`, reload, layer removal,
// prefetch, the byte-bounded LRU cache) is modelled in
// `specs/025-quint-model-review/playback_reload.qnt`.

module playback {
  type WorkerState = Idle | Busy

  pure val MAX_EPOCH = 5
  pure val MAX_TIMESTEPS = 4
  pure val POSITIONS = Set(0, 1, 2)

  type JobReq = {
    epoch: int,
    step: int,
    slice_on: bool,
    slice_pos: int
  }

  // Latest request submitted by user/timeline/MCP
  var latest_req: JobReq

  // Request currently processed by background worker
  var worker_state: WorkerState
  var active_req: JobReq

  // Most recent completed result uploaded to GPU / viewport
  var rendered_req: JobReq

  // Playhead state
  var is_playing: bool
  var total_steps: int

  action init = all {
    total_steps' = 3,
    is_playing' = false,
    latest_req' = { epoch: 0, step: 0, slice_on: false, slice_pos: 1 },
    worker_state' = Idle,
    active_req' = { epoch: 0, step: 0, slice_on: false, slice_pos: 1 },
    rendered_req' = { epoch: 0, step: 0, slice_on: false, slice_pos: 1 },
  }

  // User drags timeline seek bar or changes slice slider/toggle
  action userUpdateViewport(new_step: int, new_slice_on: bool, new_pos: int): bool = all {
    latest_req.epoch < MAX_EPOCH,
    new_step >= 0,
    new_step < total_steps,
    latest_req' = {
      epoch: latest_req.epoch + 1,
      step: new_step,
      slice_on: new_slice_on,
      slice_pos: new_pos,
    },
    is_playing' = is_playing,
    total_steps' = total_steps,
    worker_state' = worker_state,
    active_req' = active_req,
    rendered_req' = rendered_req,
  }

  // Playhead timer advances to next frame (looping)
  action playbackTick: bool = all {
    is_playing == true,
    latest_req.epoch < MAX_EPOCH,
    val next_step = (latest_req.step + 1) % total_steps
    latest_req' = {
      epoch: latest_req.epoch + 1,
      step: next_step,
      slice_on: latest_req.slice_on,
      slice_pos: latest_req.slice_pos,
    },
    is_playing' = is_playing,
    total_steps' = total_steps,
    worker_state' = worker_state,
    active_req' = active_req,
    rendered_req' = rendered_req,
  }

  // Toggle play/pause
  action togglePlay: bool = all {
    is_playing' = not(is_playing),
    total_steps' = total_steps,
    latest_req' = latest_req,
    worker_state' = worker_state,
    active_req' = active_req,
    rendered_req' = rendered_req,
  }

  // Worker picks up latest coalesced request
  action workerStart: bool = all {
    worker_state == Idle,
    rendered_req.epoch < latest_req.epoch,
    worker_state' = Busy,
    active_req' = latest_req,
    latest_req' = latest_req,
    rendered_req' = rendered_req,
    is_playing' = is_playing,
    total_steps' = total_steps,
  }

  // Worker finishes and commits only if not superseded by a newer epoch
  action workerFinishCommit: bool = all {
    worker_state == Busy,
    active_req.epoch == latest_req.epoch,
    worker_state' = Idle,
    rendered_req' = active_req,
    active_req' = active_req,
    latest_req' = latest_req,
    is_playing' = is_playing,
    total_steps' = total_steps,
  }

  // Worker aborts/discards stale work when superseded by a newer epoch
  action workerAbortStale: bool = all {
    worker_state == Busy,
    active_req.epoch < latest_req.epoch,
    worker_state' = Idle,
    rendered_req' = rendered_req,
    active_req' = active_req,
    latest_req' = latest_req,
    is_playing' = is_playing,
    total_steps' = total_steps,
  }

  // Idle stutter step once converged and paused
  action idleQuiescent: bool = all {
    worker_state == Idle,
    is_playing == false,
    rendered_req.epoch == latest_req.epoch,
    worker_state' = worker_state,
    rendered_req' = rendered_req,
    active_req' = active_req,
    latest_req' = latest_req,
    is_playing' = is_playing,
    total_steps' = total_steps,
  }

  action step = any {
    nondet s = Set(0, 1, 2).oneOf()
    nondet on = Set(false, true).oneOf()
    nondet p = POSITIONS.oneOf()
    userUpdateViewport(s, on, p),
    playbackTick,
    togglePlay,
    workerStart,
    workerFinishCommit,
    workerAbortStale,
    idleQuiescent,
  }

  // Safety invariants
  val epochOrderingInv = and {
    rendered_req.epoch >= 0,
    rendered_req.epoch <= latest_req.epoch,
    active_req.epoch <= latest_req.epoch,
    (worker_state == Busy) implies (active_req.epoch > rendered_req.epoch),
  }

  val validStepBoundsInv = and {
    latest_req.step >= 0,
    latest_req.step < total_steps,
    rendered_req.step >= 0,
    rendered_req.step < total_steps,
    active_req.step >= 0,
    active_req.step < total_steps,
  }

  val exactConvergenceInv = (
    (worker_state == Idle and rendered_req.epoch == latest_req.epoch)
      implies (rendered_req == latest_req)
  )

  val allInvariants = and {
    epochOrderingInv,
    validStepBoundsInv,
    exactConvergenceInv,
  }
}
