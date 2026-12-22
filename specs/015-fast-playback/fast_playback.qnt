// -*- mode: Bluespec; -*-
// Quint Formal Specification for ZiVRA 015-fast-playback:
// Unlocked async parsing with per-layer sequence generation (`seq_gen`),
// byte-bounded multi-step LRU cache (`StepLruCache`), and cancellable
// 1-step prefetch while UI operations (`selectStep`, `reload`, `removeLayer`)
// may interleave freely between worker lock sections.
//
// Status (2026-12-21, added in 025): superseded by
// `specs/025-quint-model-review/playback_reload.qnt`. This model has one layer,
// counts the cache limit in entries (2) and evicts any entry, while the code
// counts bytes and evicts the least recently used entries until the total fits.
// Its prefetch conditions and its handling of an epoch-stale parse also differ
// from the code (see `specs/025-quint-model-review/spec.md`).

module fast_playback {
  type Phase = Steady | Replaced
  type WorkerMode = WIdle | WDemand | WPrefetch

  type Req = { epoch: int, step: int }
  type CacheEntry = { gen: int, step: int }
  type Key = { valid: bool, gen: int, step: int }
  type Res = { valid: bool, epoch: int, gen: int, step: int, skip: bool }

  pure val MAX_EPOCH = 5
  pure val MAX_GEN = 3
  pure val CACHE_CAP = 2
  pure val STEPS = Set(0, 1, 2)

  pure val NO_KEY: Key = { valid: false, gen: 0, step: 0 }
  pure val NO_RES: Res = { valid: false, epoch: 0, gen: 0, step: 0, skip: false }

  pure def clampStep(s: int, n: int): int = if (s < n) s else n - 1

  // ---- state ----
  var present: bool
  var seq_gen: int
  var total: int
  var phase: Phase

  var latest: Req
  var active: Req
  var rendered_epoch: int
  var pending: Res
  var is_playing: bool

  var cache: Set[CacheEntry]

  var worker_mode: WorkerMode
  var w_epoch: int
  var w_gen: int
  var w_step: int
  var w_oversized: bool

  var gpu_key: Key
  var shown: Key

  // monitors for invariants and witnesses
  var bad_upload: bool
  var prefetch_touched_display: bool
  var stale_parse_dropped: bool
  var lru_hit_served: bool
  var prefetch_aborted: bool

  action keepDoc = all {
    present' = present, seq_gen' = seq_gen, total' = total, phase' = phase,
  }
  action keepCtl = all {
    latest' = latest, active' = active, rendered_epoch' = rendered_epoch,
    pending' = pending, is_playing' = is_playing,
  }
  action keepCache = all { cache' = cache }
  action keepWorker = all {
    worker_mode' = worker_mode, w_epoch' = w_epoch, w_gen' = w_gen,
    w_step' = w_step, w_oversized' = w_oversized,
  }
  action setWorkerIdle = all {
    worker_mode' = WIdle, w_epoch' = 0, w_gen' = 0, w_step' = 0, w_oversized' = false,
  }
  action keepGpu = all { gpu_key' = gpu_key, shown' = shown }
  action keepMon = all {
    bad_upload' = bad_upload,
    prefetch_touched_display' = prefetch_touched_display,
    stale_parse_dropped' = stale_parse_dropped,
    lru_hit_served' = lru_hit_served,
    prefetch_aborted' = prefetch_aborted,
  }

  action init = all {
    present' = true,
    seq_gen' = 0,
    total' = 3,
    phase' = Steady,
    latest' = { epoch: 1, step: 0 },
    active' = { epoch: 0, step: 0 },
    rendered_epoch' = 0,
    pending' = NO_RES,
    is_playing' = false,
    cache' = Set(),
    worker_mode' = WIdle,
    w_epoch' = 0,
    w_gen' = 0,
    w_step' = 0,
    w_oversized' = false,
    gpu_key' = NO_KEY,
    shown' = NO_KEY,
    bad_upload' = false,
    prefetch_touched_display' = false,
    stale_parse_dropped' = false,
    lru_hit_served' = false,
    prefetch_aborted' = false,
  }

  // ---- UI actions (may interleave while worker parses OUTSIDE loader.mutex) ----
  action selectStep(s: int): bool = all {
    phase == Steady,
    latest.epoch < MAX_EPOCH,
    s >= 0, s < total,
    latest' = { epoch: latest.epoch + 1, step: s },
    active' = active, rendered_epoch' = rendered_epoch, pending' = pending, is_playing' = is_playing,
    keepDoc, keepCache, keepWorker, keepGpu, keepMon,
  }

  action playbackTick: bool = all {
    phase == Steady,
    is_playing,
    latest.epoch < MAX_EPOCH,
    val ns = (latest.step + 1) % total
    latest' = { epoch: latest.epoch + 1, step: ns },
    active' = active, rendered_epoch' = rendered_epoch, pending' = pending, is_playing' = is_playing,
    keepDoc, keepCache, keepWorker, keepGpu, keepMon,
  }

  action togglePlay: bool = all {
    phase == Steady,
    is_playing' = not(is_playing),
    latest' = latest, active' = active, rendered_epoch' = rendered_epoch, pending' = pending,
    keepDoc, keepCache, keepWorker, keepGpu, keepMon,
  }

  // Phase 1 of reload (`LayerManager.replaceSeq` under loader.mutex):
  // bumps seq_gen and evicts cache + gpu_key for this layer.
  action reloadReplace: bool = all {
    phase == Steady,
    seq_gen < MAX_GEN,
    present' = true,
    seq_gen' = seq_gen + 1,
    total' = total,
    phase' = Replaced,
    cache' = Set(),
    gpu_key' = NO_KEY,
    shown' = shown,
    keepCtl, keepWorker, keepMon,
  }

  // Phase 2 of reload (`resetDatasetShape`): updates total, clamps step, bumps epoch, drops pending.
  action reloadReset(new_total: int): bool = all {
    phase == Replaced,
    latest.epoch < MAX_EPOCH,
    new_total >= 1, new_total <= 3,
    total' = new_total,
    phase' = Steady,
    present' = present,
    seq_gen' = seq_gen,
    val clamped = clampStep(latest.step, new_total)
    all {
      latest' = { epoch: latest.epoch + 1, step: clamped },
      active' = active,
      rendered_epoch' = rendered_epoch,
      pending' = NO_RES,
      is_playing' = is_playing,
    },
    keepCache, keepWorker, keepGpu, keepMon,
  }

  // Layer removed and re-added with a new seq_gen while worker may still be parsing outside lock.
  action removeAndReaddLayer(new_total: int): bool = all {
    phase == Steady,
    seq_gen < MAX_GEN,
    latest.epoch < MAX_EPOCH,
    new_total >= 1, new_total <= 3,
    present' = true,
    seq_gen' = seq_gen + 1,
    total' = new_total,
    phase' = Steady,
    latest' = { epoch: latest.epoch + 1, step: 0 },
    active' = active,
    rendered_epoch' = rendered_epoch,
    pending' = NO_RES,
    is_playing' = is_playing,
    cache' = Set(),
    gpu_key' = NO_KEY,
    shown' = NO_KEY,
    keepWorker, keepMon,
  }

  // ---- Worker actions ----
  // Short lock 1: snapshot `(seq_gen, local_step)`, serve LRU hit directly, else unlock and parse.
  action workerSnapshot(oversized: bool): bool = all {
    worker_mode == WIdle,
    phase == Steady,
    rendered_epoch < latest.epoch,
    val local = clampStep(latest.step, total)
    val entry = { gen: seq_gen, step: local }
    val hit = cache.contains(entry)
    val skip = gpu_key.valid and gpu_key.gen == seq_gen and gpu_key.step == local
    if (hit or skip) all {
      setWorkerIdle,
      active' = latest,
      rendered_epoch' = latest.epoch,
      pending' = { valid: true, epoch: latest.epoch, gen: seq_gen, step: local, skip: skip },
      latest' = latest, is_playing' = is_playing,
      lru_hit_served' = true,
      bad_upload' = bad_upload,
      prefetch_touched_display' = prefetch_touched_display,
      stale_parse_dropped' = stale_parse_dropped,
      prefetch_aborted' = prefetch_aborted,
      keepDoc, keepCache, keepGpu,
    } else all {
      worker_mode' = WDemand,
      w_epoch' = latest.epoch,
      w_gen' = seq_gen,
      w_step' = local,
      w_oversized' = oversized,
      active' = latest,
      latest' = latest, rendered_epoch' = rendered_epoch, pending' = pending, is_playing' = is_playing,
      keepDoc, keepCache, keepGpu, keepMon,
    },
  }

  action workerAbortDemand: bool = all {
    worker_mode == WDemand,
    latest.epoch > w_epoch,
    setWorkerIdle,
    keepDoc, keepCtl, keepCache, keepGpu, keepMon,
  }

  // Short lock 2: re-validate `w_gen == seq_gen` and `present` before inserting into cache or committing.
  action workerFinishParse: bool = all {
    worker_mode == WDemand,
    val valid_gen = present and phase == Steady and w_gen == seq_gen
    val entry = { gen: w_gen, step: w_step }
    if (not(valid_gen)) all {
      setWorkerIdle,
      stale_parse_dropped' = true,
      bad_upload' = bad_upload,
      prefetch_touched_display' = prefetch_touched_display,
      lru_hit_served' = lru_hit_served,
      prefetch_aborted' = prefetch_aborted,
      keepDoc, keepCtl, keepCache, keepGpu,
    } else if (w_epoch != latest.epoch) all {
      // Stale epoch, same generation: safe to keep in cache if not oversized, never commit to pending.
      setWorkerIdle,
      stale_parse_dropped' = true,
      bad_upload' = bad_upload,
      prefetch_touched_display' = prefetch_touched_display,
      lru_hit_served' = lru_hit_served,
      prefetch_aborted' = prefetch_aborted,
      if (w_oversized) all { cache' = Set() }
      else if (cache.contains(entry) or cache.size() < CACHE_CAP) all { cache' = cache.union(Set(entry)) }
      else all {
        nondet victim = cache.oneOf()
        cache' = cache.exclude(Set(victim)).union(Set(entry)),
      },
      keepDoc, keepCtl, keepGpu,
    } else all {
      setWorkerIdle,
      rendered_epoch' = w_epoch,
      pending' = { valid: true, epoch: w_epoch, gen: w_gen, step: w_step, skip: false },
      latest' = latest, active' = active, is_playing' = is_playing,
      if (w_oversized) all { cache' = Set() }
      else if (cache.contains(entry) or cache.size() < CACHE_CAP) all { cache' = cache.union(Set(entry)) }
      else all {
        nondet victim = cache.oneOf()
        cache' = cache.exclude(Set(victim)).union(Set(entry)),
      },
      keepDoc, keepGpu, keepMon,
    },
  }

  // UI consumes `pending` result and uploads to GPU (or keeps existing buffer on skip).
  action uiTakeResult: bool = all {
    pending.valid,
    phase == Steady,
    val bad = (pending.gen != seq_gen)
    all {
      bad_upload' = (bad_upload or bad),
      prefetch_touched_display' = prefetch_touched_display,
      stale_parse_dropped' = stale_parse_dropped,
      lru_hit_served' = lru_hit_served,
      prefetch_aborted' = prefetch_aborted,
      gpu_key' = { valid: true, gen: pending.gen, step: pending.step },
      shown' = { valid: true, gen: pending.gen, step: pending.step },
      pending' = NO_RES,
      latest' = latest, active' = active, rendered_epoch' = rendered_epoch, is_playing' = is_playing,
      keepDoc, keepCache, keepWorker,
    },
  }

  // ---- 1-step prefetch (never touches pending / shown / rendered_epoch / latest) ----
  action prefetchStart: bool = all {
    worker_mode == WIdle,
    phase == Steady,
    is_playing,
    rendered_epoch == latest.epoch,
    not(pending.valid),
    total > 1,
    val next_step = (latest.step + 1) % total
    all {
      not(cache.contains({ gen: seq_gen, step: next_step })),
      worker_mode' = WPrefetch,
      w_epoch' = latest.epoch,
      w_gen' = seq_gen,
      w_step' = next_step,
      w_oversized' = false,
      keepDoc, keepCtl, keepCache, keepGpu, keepMon,
    },
  }

  action prefetchAbort: bool = all {
    worker_mode == WPrefetch,
    (latest.epoch > w_epoch) or (phase != Steady) or (w_gen != seq_gen),
    setWorkerIdle,
    prefetch_aborted' = true,
    bad_upload' = bad_upload,
    prefetch_touched_display' = prefetch_touched_display,
    stale_parse_dropped' = stale_parse_dropped,
    lru_hit_served' = lru_hit_served,
    keepDoc, keepCtl, keepCache, keepGpu,
  }

  action prefetchFinish: bool = all {
    worker_mode == WPrefetch,
    val valid = present and phase == Steady and w_gen == seq_gen and w_epoch == latest.epoch
    val entry = { gen: w_gen, step: w_step }
    all {
      setWorkerIdle,
      if (not(valid)) all {
        cache' = cache,
        prefetch_aborted' = true,
      } else if (cache.contains(entry) or cache.size() < CACHE_CAP) all {
        cache' = cache.union(Set(entry)),
        prefetch_aborted' = prefetch_aborted,
      } else all {
        nondet victim = cache.oneOf()
        cache' = cache.exclude(Set(victim)).union(Set(entry)),
        prefetch_aborted' = prefetch_aborted,
      },
      bad_upload' = bad_upload,
      prefetch_touched_display' = prefetch_touched_display,
      stale_parse_dropped' = stale_parse_dropped,
      lru_hit_served' = lru_hit_served,
      keepDoc, keepCtl, keepGpu,
    },
  }

  action step = any {
    nondet s = STEPS.oneOf()
    selectStep(s),
    playbackTick,
    togglePlay,
    reloadReplace,
    nondet nt = Set(1, 2, 3).oneOf()
    reloadReset(nt),
    nondet rt = Set(1, 2, 3).oneOf()
    removeAndReaddLayer(rt),
    nondet ov = Set(false, true).oneOf()
    workerSnapshot(ov),
    workerAbortDemand,
    workerFinishParse,
    uiTakeResult,
    prefetchStart,
    prefetchAbort,
    prefetchFinish,
  }

  // ---- Safety invariants ----
  val noStaleCacheInv = cache.forall(e => e.gen == seq_gen)
  val noStaleUploadInv = not(bad_upload)
  val prefetchNonIntrusiveInv = not(prefetch_touched_display)
  val exactConvergenceInv = (
    (phase == Steady and not(is_playing) and worker_mode == WIdle and not(pending.valid) and rendered_epoch == latest.epoch and shown.valid)
      implies (shown.gen == seq_gen and shown.step == latest.step)
  )
  val stepBoundsInv = (phase == Steady) implies (latest.step >= 0 and latest.step < total)
  val cacheBoundedInv = cache.size() <= CACHE_CAP

  val allInvariants = and {
    noStaleCacheInv,
    noStaleUploadInv,
    prefetchNonIntrusiveInv,
    exactConvergenceInv,
    stepBoundsInv,
    cacheBoundedInv,
  }

  // ---- Reachability witnesses (must be violated by `quint run`) ----
  val witnessNoStaleDrop = not(stale_parse_dropped)
  val witnessNoLruHit = not(lru_hit_served)
  val witnessNoPrefetchAbort = not(prefetch_aborted)
}
