// -*- mode: Bluespec; -*-
// Quint Formal Specification for P3 012-bugfix-and-reload:
// GUI "再読み込み" (reload) of one layer's DatasetSequence while the single
// Studio worker thread may hold a load / result for the old file list.
//
// Implementation being modelled (plan.md "Quint のモデルの要否", research.md 3.2,
// data-model.md 4):
//   - The worker loads a step while holding `loader.mutex` for the whole disk
//     read (`studio_host.zig` studioWorkerMain). Its step cache
//     (`LayerStepCache.cached_step`) and the GPU key (`WorkerGpuKey.local_step`,
//     `loader.gpu_keys[id]`, `uploaded_step`) decide a hit by the step index ONLY.
//   - Reload = two UI-thread steps with the worker free to run in between:
//       1. reloadReplace: under `loader.mutex`, `LayerManager.replaceSeq` swaps the
//          file list, clears `step_cache`, `uploaded_step`, and the host clears
//          `loader.gpu_keys[id]`.
//       2. reloadReset: `PlaybackController.resetDatasetShape` sets the new total,
//          drops `pending_result`, and bumps `epoch` with the step chosen by
//          `reload.findStepByName` (the file shown before, or the last file before
//          it in natural order, or 0).
//   - `workerFinishCommit` stores a result only when its epoch is the latest;
//     the UI takes `pending_result` (`takeRenderedResult`) and uploads it, or keeps
//     the GPU buffer when the worker reported `already_on_gpu`.
//   - No list generation number exists in the implementation. `list_gen` below is
//     a ghost variable used only by the invariants to tell old and new lists apart
//     (research.md 3.2: `epoch` alone must be enough).
//
// File names are the integers in NAMES, ordered as the natural order of the
// names (`naturalLessThan`: a1 < a2 < a9 < a10). A file list is a non-empty set
// of names; step i is the name with exactly i smaller names in the set. A reload
// to any non-empty set covers adding, removing and rewriting files (rewriting =
// same names, new list_gen). An empty result is not applied (FR-023), so it is
// not a transition here.
//
// Invariants (plan.md, 4):
// 1. staleResultInv: a result the UI uploads (or keeps via already_on_gpu) is
//    always of the current list generation; between reloads no pending result of
//    an old generation is waiting to be taken.
// 2. cacheGenInv: the step cache and the GPU key can only hit for the same
//    generation and the same step (a valid entry always has gen == list_gen).
// 3. reselectInv: right after a reload, the selected step names the file shown
//    before if it still exists; otherwise the last remaining file before it in
//    natural order; if none, step 0.
// 4. globalStepBoundsInv: 0 <= step < total at every point (same form as 005),
//    and total == number of files whenever no reload is half done.
//
// Witnesses (plan.md, 2; each must be VIOLATED by `quint run`):
//   - witnessNoStaleDrop: a load of the old list is in flight / pending during a
//     reload and its result is discarded.
//   - witnessNoMoveToPrev: the shown file disappears and the selection moves to
//     the previous remaining file.
//
// Mutation switches (both must be true in the checked model; set one to false in
// a copy to see an invariant fail):
//   CLEAR_CACHES: reloadReplace clears step_cache / uploaded_step / gpu_keys.
//   BUMP_EPOCH:   reloadReset bumps epoch and drops pending_result.
//
// Status (2026-12-21, added in 025): the reselection of the shown step by file
// name (`findStep`, `reselectInv`) is still the reference (`src/mesh/reload.zig`).
// The lock and cache assumptions below changed in 015: the worker now parses
// outside `loader.mutex` between two short locks, `seq_gen` exists and is in
// the GPU key and the cache key, and the cache is a byte-bounded LRU shared by
// all layers. Reload against the current worker is modelled in
// `specs/025-quint-model-review/playback_reload.qnt`.

module reload {
  type WorkerState = Idle | Busy | Loaded
  type Phase = Steady | Replaced

  type Req = { epoch: int, step: int }
  type Key = { valid: bool, step: int, gen: int }
  type Res = { valid: bool, epoch: int, step: int, gen: int, skip: bool }

  pure val NAMES = Set(0, 1, 2, 3)
  pure val MAX_EPOCH = 5
  pure val MAX_GEN = 2

  pure val CLEAR_CACHES = true
  pure val BUMP_EPOCH = true

  pure val NO_KEY: Key = { valid: false, step: 0, gen: 0 }
  pure val NO_RES: Res = { valid: false, epoch: 0, step: 0, gen: 0, skip: false }

  // ---- helpers on a file list (a set of names in natural order) ----
  pure def rank(fs: Set[int], x: int): int = fs.filter(y => y < x).size()

  pure def nameAt(fs: Set[int], i: int): int =
    NAMES.fold(-1, (acc, x) => if (fs.contains(x) and rank(fs, x) == i) x else acc)

  // Same rule as `reload.findStepByName`: the index of `name` if present, else of
  // the last name before it, else 0.
  pure def findStep(fs: Set[int], name: int): int =
    val le = fs.filter(y => y <= name).size()
    if (le > 0) le - 1 else 0

  pure def clampStep(s: int, n: int): int = if (s < n) s else n - 1

  // ---- state ----
  // layer content (UI-owned, changed under loader.mutex)
  var files: Set[int]
  var list_gen: int          // ghost: generation of `files`
  var phase: Phase
  var exporting: bool

  // PlaybackController
  var latest: Req
  var active: Req
  var rendered_epoch: int
  var total: int
  var pending: Res           // pending_result

  // worker
  var worker: WorkerState
  var payload: Res           // result built under loader.mutex, not yet committed

  // caches keyed by step index
  var cache: Key             // LayerStepCache
  var gpu_key: Key           // loader.gpu_keys[id] + uploaded_step
  var shown: Key             // what the GPU buffer on screen holds

  // monitors for invariants and witnesses
  var pre_name: int          // shown file name when the last reload started
  var after_reload: bool     // the selected step is the one chosen by the last reload
  var bad_upload: bool
  var stale_dropped: bool
  var moved_to_prev: bool

  // ---- frame actions ----
  action keepDoc = all {
    files' = files, list_gen' = list_gen, phase' = phase, exporting' = exporting,
  }
  action keepCtl = all {
    latest' = latest, active' = active, rendered_epoch' = rendered_epoch,
    total' = total, pending' = pending,
  }
  action keepWorker = all { worker' = worker, payload' = payload }
  action keepCaches = all { cache' = cache, gpu_key' = gpu_key, shown' = shown }
  action keepMon = all {
    pre_name' = pre_name, after_reload' = after_reload, bad_upload' = bad_upload,
    stale_dropped' = stale_dropped, moved_to_prev' = moved_to_prev,
  }

  action init = all {
    nondet fs = NAMES.powerset().filter(s => s.size() > 0).oneOf()
    all {
      files' = fs,
      list_gen' = 0,
      phase' = Steady,
      exporting' = false,
      latest' = { epoch: 1, step: 0 },
      active' = { epoch: 0, step: 0 },
      rendered_epoch' = 0,
      total' = fs.size(),
      pending' = NO_RES,
      worker' = Idle,
      payload' = NO_RES,
      cache' = NO_KEY,
      gpu_key' = NO_KEY,
      shown' = NO_KEY,
      pre_name' = -1,
      after_reload' = false,
      bad_upload' = false,
      stale_dropped' = false,
      moved_to_prev' = false,
    },
  }

  // User picks a step on the timeline (userUpdateViewport).
  action selectStep(s: int): bool = all {
    phase == Steady,
    latest.epoch < MAX_EPOCH,
    s >= 0, s < total,
    latest' = { epoch: latest.epoch + 1, step: s },
    active' = active, rendered_epoch' = rendered_epoch, total' = total, pending' = pending,
    after_reload' = false,
    pre_name' = pre_name, bad_upload' = bad_upload,
    stale_dropped' = stale_dropped, moved_to_prev' = moved_to_prev,
    keepDoc, keepWorker, keepCaches,
  }

  // Worker claims the latest request (tryStartLocked).
  action workerStart: bool = all {
    worker == Idle,
    rendered_epoch < latest.epoch,
    worker' = Busy,
    active' = latest,
    payload' = NO_RES,
    latest' = latest, rendered_epoch' = rendered_epoch, total' = total, pending' = pending,
    keepDoc, keepCaches, keepMon,
  }

  // Worker aborts before / while loading (workerShouldAbort -> workerAbortStale).
  action workerAbort: bool = all {
    worker == Busy,
    latest.epoch > active.epoch,
    worker' = Idle,
    payload' = NO_RES,
    keepDoc, keepCtl, keepCaches, keepMon,
  }

  // Worker loads the step under loader.mutex (one atomic step: the UI cannot
  // replace the list while the worker holds the mutex). Hits are decided by the
  // step index only, as in the implementation.
  action workerLoad: bool = all {
    worker == Busy,
    val local = clampStep(active.step, files.size())
    val hit = cache.valid and cache.step == local
    val gen = if (hit) cache.gen else list_gen
    val skip = gpu_key.valid and gpu_key.step == local
    all {
      cache' = { valid: true, step: local, gen: gen },
      payload' = { valid: true, epoch: active.epoch, step: local, gen: gen, skip: skip },
      worker' = Loaded,
    },
    gpu_key' = gpu_key, shown' = shown,
    keepDoc, keepCtl, keepMon,
  }

  // workerFinishCommit: stored only when the epoch is still the latest.
  action workerCommit: bool = all {
    worker == Loaded,
    worker' = Idle,
    payload' = NO_RES,
    if (payload.epoch == latest.epoch) all {
      pending' = payload,
      rendered_epoch' = latest.epoch,
      stale_dropped' = stale_dropped,
    } else all {
      pending' = pending,
      rendered_epoch' = rendered_epoch,
      stale_dropped' = (stale_dropped or payload.gen != list_gen),
    },
    active' = active, latest' = latest, total' = total,
    pre_name' = pre_name, after_reload' = after_reload, bad_upload' = bad_upload,
    moved_to_prev' = moved_to_prev,
    keepDoc, keepCaches,
  }

  // UI takes pending_result and uploads it (or keeps the buffer on already_on_gpu).
  action uiReceive: bool = all {
    phase == Steady,
    pending.valid,
    pending' = NO_RES,
    if (pending.skip) all {
      shown' = shown,
      gpu_key' = gpu_key,
      bad_upload' = (bad_upload or not(shown.valid) or shown.gen != list_gen),
    } else all {
      shown' = { valid: true, step: pending.step, gen: pending.gen },
      gpu_key' = { valid: true, step: pending.step, gen: pending.gen },
      bad_upload' = (bad_upload or pending.gen != list_gen),
    },
    cache' = cache,
    latest' = latest, active' = active, rendered_epoch' = rendered_epoch, total' = total,
    pre_name' = pre_name, after_reload' = after_reload,
    stale_dropped' = stale_dropped, moved_to_prev' = moved_to_prev,
    keepDoc, keepWorker,
  }

  // Export start / end. Reload does nothing while exporting.
  action toggleExport: bool = all {
    phase == Steady,
    exporting' = not(exporting),
    files' = files, list_gen' = list_gen, phase' = phase,
    keepCtl, keepWorker, keepCaches, keepMon,
  }

  // Reload, part 1 (UI thread, under loader.mutex): replaceSeq + cache clearing.
  action reloadReplace(fs: Set[int]): bool = all {
    phase == Steady,
    not(exporting),
    list_gen < MAX_GEN,
    latest.epoch < MAX_EPOCH,
    fs.size() > 0,
    files' = fs,
    list_gen' = list_gen + 1,
    phase' = Replaced,
    exporting' = exporting,
    pre_name' = nameAt(files, latest.step),
    if (CLEAR_CACHES) all {
      cache' = NO_KEY,
      gpu_key' = NO_KEY,
    } else all {
      cache' = cache,
      gpu_key' = gpu_key,
    },
    shown' = shown,
    after_reload' = after_reload, bad_upload' = bad_upload,
    stale_dropped' = stale_dropped, moved_to_prev' = moved_to_prev,
    keepCtl, keepWorker,
  }

  // Reload, part 2 (UI thread): resetDatasetShape with the reselected step.
  action reloadReset: bool = all {
    phase == Replaced,
    val n = files.size()
    val s = findStep(files, pre_name)
    all {
      total' = n,
      active' = { ...active, step: clampStep(active.step, n) },
      if (BUMP_EPOCH) all {
        latest' = { epoch: latest.epoch + 1, step: s },
        pending' = NO_RES,
        stale_dropped' = (stale_dropped or (pending.valid and pending.gen != list_gen)),
      } else all {
        latest' = { ...latest, step: s },
        pending' = pending,
        stale_dropped' = stale_dropped,
      },
      moved_to_prev' = (moved_to_prev or
        (not(files.contains(pre_name)) and files.exists(x => x < pre_name))),
    },
    rendered_epoch' = rendered_epoch,
    phase' = Steady,
    files' = files, list_gen' = list_gen, exporting' = exporting,
    after_reload' = true,
    pre_name' = pre_name, bad_upload' = bad_upload,
    keepWorker, keepCaches,
  }

  // Stutter once nothing is left to do.
  action quiescent: bool = all {
    phase == Steady,
    worker == Idle,
    not(pending.valid),
    rendered_epoch == latest.epoch,
    keepDoc, keepCtl, keepWorker, keepCaches, keepMon,
  }

  action step = any {
    nondet s = Set(0, 1, 2, 3).oneOf()
    selectStep(s),
    workerStart,
    workerAbort,
    workerLoad,
    workerCommit,
    uiReceive,
    toggleExport,
    nondet fs = NAMES.powerset().oneOf()
    reloadReplace(fs),
    reloadReset,
    quiescent,
  }

  // ---- invariants ----
  val staleResultInv: bool = and {
    not(bad_upload),
    (phase == Steady and pending.valid) implies pending.gen == list_gen,
  }

  val cacheGenInv: bool = and {
    cache.valid implies cache.gen == list_gen,
    gpu_key.valid implies gpu_key.gen == list_gen,
  }

  val reselectInv: bool =
    (phase == Steady and after_reload) implies {
      val n = nameAt(files, latest.step)
      if (files.contains(pre_name))
        n == pre_name
      else if (files.exists(x => x < pre_name))
        n < pre_name and not(files.exists(y => n < y and y < pre_name))
      else
        latest.step == 0
    }

  val globalStepBoundsInv: bool = and {
    total >= 1,
    latest.step >= 0, latest.step < total,
    active.step >= 0, active.step < total,
    phase == Steady implies total == files.size(),
  }

  val allInvariants: bool = and {
    staleResultInv,
    cacheGenInv,
    reselectInv,
    globalStepBoundsInv,
  }

  // ---- reachability witnesses (must be VIOLATED by `quint run`) ----
  val witnessNoStaleDrop: bool = not(stale_dropped)
  val witnessNoMoveToPrev: bool = not(moved_to_prev)
}
