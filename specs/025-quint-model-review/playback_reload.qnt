// -*- mode: Bluespec; -*-
// Quint Formal Specification for ZiVRA 025-quint-model-review (US1):
// playback, folder reload, layer removal and 1-step prefetch of SEVERAL layers
// together, as the code does them now (with the fixes of 027: #32, #33, the
// stale result in lock 2, and the statistics of a step that was left).
//
// What it represents
//   - Two layers (`LayerManager`), synchronized by step index or by time value
//     (in time-value sync, layer 1 has not started yet at global step 0).
//   - The controller (`PlaybackController`: latest / active / rendered epoch,
//     the single `pending_result`, play and loop flags).
//   - The worker thread of `studioWorkerMain`: one load (`studioWorkerRun`:
//     short lock 1, parse outside the lock, short lock 2, commit) followed
//     EVERY time by `studioWorkerMaybePrefetch` (lock 1, parse, lock 2).
//   - The cache shared by all layers (`StepLruCache`: a byte budget, LRU
//     eviction, an oversized step empties it), the per-layer GPU key
//     (`gpu_keys`), the upload record (`uploaded_step`), which step the
//     layer's statistics and bounds belong to (`stats.local_step`), and the
//     GPU slots.
//   - A result entry carries the key it is meant to draw
//     (`LayerCommitEntry.key`); the UI compares it with the GPU key when it
//     takes the result. Whether a slice is shown is chosen once (`slice_on`).
//   - UI actions that interleave between the worker's lock sections: step
//     selection, playback tick, play / loop, show / hide, sync mode, folder
//     reload, layer removal, Undo of the removal, adding a layer.
//
// Code it follows (line numbers as of `027`)
//   - `src/studio/studio_host.zig`: `setActiveSharedLocked` 268,
//     `evictLayerCacheLocked` 279, `layerSharedRetainedLocked` 296..305,
//     `addLayerFromPaths` 527..541 with `appendLayerLocked` 546..559,
//     `removeLayerAt` 563..590, `restoreLayer` 596..619,
//     `studioWorkerMain` 937..942, `studioWorkerRun` 1049..1390
//     (lock 1: 1066..1166, parse: 1168..1216, lock 2: 1219..1294, entries and
//     commit: 1296..1390), `studioWorkerMaybePrefetch` 1396..1520,
//     `studioWorkerCommit` 1525..1533, `removeStudioLayer` 2557..2615,
//     `reloadFolderLayers` 2894..3093, `.layer_toggle_visible` 3420..3443,
//     `.undo_layer_change` 3484..3516, `.set_time_sync` 3530..3535 with
//     `setTimeSyncLocked` 660..669, `receiveStudioResult` 2658..2745, the
//     event loop (Undo expiry 10958, playback tick 10960, taking the result
//     10965..10969).
//   - `src/mesh/playback_controller.zig`: `bumpLatestLocked` 222..234,
//     `resetDatasetLocked` 262..280, `togglePlay` 380, `toggleLoop` 399,
//     `tickPlaybackNs` 416..454, `tryStartLocked` 456..466,
//     `workerShouldAbort` 495, `workerFinishCommit` 501..528,
//     `workerAbortStale` 531, `takeRenderedResult` 555.
//   - `src/mesh/step_lru_cache.zig`: `getRetained` 80, `latestForLayerRetained`
//     92, `put` 106..134, `evictLayer` 138, `evictDownToBudget` 176..182.
//   - `src/mesh/layer_manager.zig`: `replaceSeq` 865..886, `setVisible`
//     944..955, `resolveLocalStep` 1234..1247, `invalidateAllUploads` 1272.
//
// Sizes are replaced by small numbers (`research.md` R3)
//   - Budget 4 instead of bytes (default 2 GiB). Layer 0's steps weigh 1, 2, 5
//     (5 is over the budget: caching it empties the cache); layer 1's weigh
//     2, 3 (3 is over half the budget: never prefetched).
//   - 3 global steps, at most 3 reloads per layer, layer ids 0..2.
//   What this cannot check: more than two layers (#17: prefetched steps
//   pushing each other out), a reload that changes the number of steps (012's
//   `reload.qnt`), the union timeline and its rebuild when a layer is hidden
//   (018's `time_sync.qnt`; here the local step of a layer is a fixed function
//   of the sync mode and the global step, and the number of global steps does
//   not change), the step chosen again by its time in the same operation (027
//   `stepForTimeLocked`; here a `selectStep` right after it), the values of
//   the statistics and the bounds (only which step they belong to: `info`),
//   the position of the slice plane, the scalar and representation in the GPU
//   key, parse or upload failures, removing layer 0.
//   A UI action is one atomic step, also where the code publishes the new
//   epoch after it has released `loader.mutex` (show / hide: 3441; changing
//   the representation or the scalar does the same and is not an action here);
//   the worker running between the two halves is not represented.
//
// Based on 015's `fast_playback.qnt`. Changed from it
//   - Several layers with ids; a removed layer keeps its `seq_gen` and a new
//     layer gets a new id (015 bumped `seq_gen` for a removal).
//   - Two kinds of stale results: a stale generation (id or `seq_gen`) and a
//     stale epoch. Both are dropped in lock 2; the epoch is also checked
//     outside the locks. A mesh parsed for a stale epoch still enters the
//     cache (015 always cached it).
//   - The cache is bounded by weight with LRU order (015: 2 entries, any victim).
//   - Prefetch starts only while playing, skips per layer, and checks the
//     epoch at four places (015: started whenever nothing was pending).
//   - The controller's `worker_state` and the worker thread's stage are
//     separate: during prefetch the controller is idle and the UI can take
//     the result (`research.md` R4).
//   - `prefetchNonIntrusiveInv` compares the state before and after a prefetch
//     action (015's flag was never set by any action; `research.md` R7).
//
// Until 027 the code broke two properties (#32: the screen did not reach the
// selected step; #33: a null GPU key was unwrapped). The code is fixed and
// `allInvariants` holds them (`convergenceInv`, `alreadyKeyInv`). The flows of
// the two issues are the `run`s at the end, which `quint test` checks.

module playback_reload {
  type Sync = Step | Time
  type WorkerState = Idle | Busy
  // Worker thread stage. TStarted: request claimed, before lock 1. TSnap:
  // after lock 1 (parsing). TParsed: parse done, before lock 2. TLocked: after
  // lock 2, before the commit. PReady: the load is over, prefetch not started.
  // PCollected: after prefetch lock 1. PParsed: prefetch parse done.
  type TPhase = TIdle | TStarted | TSnap | TParsed | TLocked | PReady | PCollected | PParsed
  type Tag =
    | AInit | ASelectStep | APlaybackTick | ATogglePlay | AToggleLoop | AToggleVisible
    | AToggleSync | AReload | ARemoveLayer1 | ARestoreLayer1 | AAddLayer1 | ADropStash
    | AUiTakeResult | AWorkerStart | AWorkerSnapshot | AWorkerParse | AWorkerAbortEpoch
    | AWorkerLock2 | AWorkerCommit | APrefetchSkip | APrefetchCollect | APrefetchParse
    | APrefetchLock2

  // `act`: local step of the layer's current mesh (`active_shared`), -1 = none.
  // `uploaded`: `uploaded_step`, -1 = null.
  // `info`: local step the layer's statistics and bounds (`stats`, `raw_bbox`)
  // belong to, -1 = none. Their values are not represented.
  type Layer = { present: bool, id: int, gen: int, visible: bool, act: int, uploaded: int, info: int }
  type Stash = { valid: bool, id: int, gen: int, visible: bool }
  type Req = { epoch: int, step: int }
  type GKey = { valid: bool, gen: int, local: int }
  // `key`: what this result is meant to draw (`LayerCommitEntry.key`, the
  // request's `next_key`).
  type Entry = { valid: bool, id: int, gen: int, local: int, visible: bool, has_mesh: bool, already: bool, key: GKey }
  type Pending = { valid: bool, epoch: int, es: int -> Entry }
  // `pf`: put by prefetch and not used by a load yet (monitor only).
  type CEntry = { id: int, gen: int, local: int, lu: int, pf: bool }
  type Cache = { es: Set[CEntry], used: int }
  type Slot = { has: bool, id: int, gen: int, local: int, vis: bool }
  // What the worker copied in lock 1 (`LayerWorkItem`) plus what lock 2 reads
  // again (`up2` = `item.uploaded`, `key2` = `item.confirmed_gpu_key`).
  type Item = {
    valid: bool, id: int, gen: int, local: int, visible: bool, pre: bool,
    already: bool, cached: bool, parse: bool, up2: bool, key2: GKey,
  }
  type Mon = {
    stale_gen_drop: bool, stale_epoch_cached: bool, prefetch_used: bool,
    prefetch_abort: bool, reload_mid_parse: bool, pre_start_skip: bool,
    oversized_clear: bool, partial_lock2: bool, pf_prev_too_big: bool,
    pf_parsed_too_big: bool, already_commit: bool, same_key_put: bool,
  }
  type Snap = {
    latest: Req, active: Req, rendered_epoch: int, pending: Pending,
    slots: int -> Slot, gpu: int -> GKey,
  }
  type Lock2 = {
    ls: int -> Layer, c: Cache, t: int, its: int -> Item, aborted: bool,
    wrote: bool, partial: bool, same: bool, clear: bool, put: bool,
  }
  type PfPick = { it: Item, pre: bool, big: bool }

  pure val LAYERS = Set(0, 1)
  pure val IDS = Set(0, 1, 2)
  pure val GLOBAL_STEPS = 3
  pure val STEPS = Set(0, 1, 2)
  pure val MAX_GEN = 3
  pure val BUDGET = 4

  pure val NO_KEY: GKey = { valid: false, gen: 0, local: 0 }
  pure val NO_ENTRY: Entry = { valid: false, id: 0, gen: 0, local: 0, visible: false, has_mesh: false, already: false, key: NO_KEY }
  pure val NO_PENDING: Pending = { valid: false, epoch: 0, es: Map(0 -> NO_ENTRY, 1 -> NO_ENTRY) }
  pure val NO_STASH: Stash = { valid: false, id: 0, gen: 0, visible: false }
  pure val NO_SLOT: Slot = { has: false, id: 0, gen: 0, local: 0, vis: false }
  // `ensureSlotCount` adds empty, visible slots (`vk_context.zig` 1331..1336).
  pure val FRESH_SLOT: Slot = { has: false, id: 0, gen: 0, local: 0, vis: true }
  pure val NO_ITEM: Item = {
    valid: false, id: 0, gen: 0, local: 0, visible: false, pre: false,
    already: false, cached: false, parse: false, up2: false, key2: NO_KEY,
  }
  pure val NO_ITEMS: int -> Item = Map(0 -> NO_ITEM, 1 -> NO_ITEM)
  pure val NO_REQ: Req = { epoch: 0, step: 0 }
  pure val NO_MON: Mon = {
    stale_gen_drop: false, stale_epoch_cached: false, prefetch_used: false,
    prefetch_abort: false, reload_mid_parse: false, pre_start_skip: false,
    oversized_clear: false, partial_lock2: false, pf_prev_too_big: false,
    pf_parsed_too_big: false, already_commit: false, same_key_put: false,
  }

  // Weight of a step. Id 0 is layer 0; ids 1 and 2 are layer 1.
  pure def sizeOf(id: int, local: int): int =
    if (id == 0) (if (local == 0) 1 else if (local == 1) 2 else 5)
    else (if (local == 0) 2 else 3)

  // `resolveLocalStep`: -1 = not started yet (time-value sync only).
  pure def localStep(sy: Sync, l: int, g: int): int =
    if (l == 0) g
    else if (sy == Step) (if (g < 1) g else 1)
    else g - 1

  pure def bump(r: Req, s: int): Req = { epoch: r.epoch + 1, step: s }

  // ---- StepLruCache (pure) ----
  pure def cacheHas(c: Cache, id: int, gen: int, local: int): bool =
    c.es.exists(e => e.id == id and e.gen == gen and e.local == local)

  pure def weightOf(es: Set[CEntry]): int = es.fold(0, (a, e) => a + sizeOf(e.id, e.local))

  // `getRetained` on a hit: the entry becomes the most recently used.
  pure def cacheTouch(c: Cache, id: int, gen: int, local: int, t: int): Cache = {
    es: c.es.map(e => if (e.id == id and e.gen == gen and e.local == local) { ...e, lu: t, pf: false } else e),
    used: c.used,
  }

  // `evictLayer` (`used_bytes` goes down by each removed entry).
  pure def cacheEvictId(c: Cache, id: int): Cache = {
    val gone = c.es.filter(e => e.id == id)
    { es: c.es.exclude(gone), used: c.used - weightOf(gone) }
  }

  pure def evictOnce(c: Cache, maxb: int): Cache =
    if (c.used > maxb and c.es.size() > 0) {
      val victim = c.es.filter(e => c.es.forall(o => o.lu >= e.lu))
      { es: c.es.exclude(victim), used: c.used - weightOf(victim) }
    } else c

  // `evictDownToBudget`: least recently used first, until `used <= maxb`.
  // Weights are >= 1, so the cache never holds more than BUDGET (4) entries.
  pure def evictDown(c: Cache, maxb: int): Cache =
    1.to(BUDGET).fold(c, (acc, _) => evictOnce(acc, maxb))

  // `put` (`step_lru_cache.zig` 106..134).
  pure def cachePut(c: Cache, id: int, gen: int, local: int, t: int, pf: bool): Cache = {
    val sz = sizeOf(id, local)
    if (cacheHas(c, id, gen, local)) {
      // Replacing an existing key (the same weight here), then all entries
      // go when the budget is exceeded (line 113).
      val c2 = cacheTouch(c, id, gen, local, t)
      if (c2.used > BUDGET) evictDown(c2, 0) else c2
    } else if (sz > BUDGET) {
      { es: Set(), used: 0 }
    } else {
      val c2 = evictDown(c, BUDGET - sz)
      { es: c2.es.union(Set({ id: id, gen: gen, local: local, lu: t, pf: pf })), used: c2.used + sz }
    }
  }

  // Weight of `layerSharedRetainedLocked`: the layer's most recently used
  // cache entry of this generation, else its current mesh, else 0 (none).
  pure def prevWeight(c: Cache, L: Layer): int = {
    val mine = c.es.filter(e => e.id == L.id and e.gen == L.gen)
    if (mine.size() > 0) weightOf(mine.filter(e => mine.forall(o => o.lu <= e.lu)))
    else if (L.act >= 0) sizeOf(L.id, L.act)
    else 0
  }

  // ---- state ----
  var layers: int -> Layer
  var stash: Stash
  var sync: Sync
  var next_id: int
  // Chosen once: a time axis is found by name, so hiding a layer also
  // publishes a new epoch (`studio_host.zig` 3441).
  var axis_named: bool
  // Chosen once: a slice is shown. Hiding a layer also publishes a new epoch
  // (3441), and lock 1 never decides `already_on_gpu` (1139).
  var slice_on: bool

  var latest: Req
  var active: Req
  var worker_state: WorkerState
  var rendered_epoch: int
  var pending: Pending
  var is_playing: bool
  var loop_on: bool

  var cache: Cache
  var tick: int

  var gpu: int -> GKey
  var slots: int -> Slot

  var t_phase: TPhase
  var w_req: Req
  var items: int -> Item

  // Monitors: used only by invariants and witnesses.
  var mon: Mon
  var last: Tag
  var prev: Snap

  action keepLayers = all { layers' = layers, stash' = stash, sync' = sync, next_id' = next_id }
  action keepCtl = all {
    latest' = latest, active' = active, worker_state' = worker_state,
    rendered_epoch' = rendered_epoch, pending' = pending, is_playing' = is_playing,
    loop_on' = loop_on,
  }
  action keepCache = all { cache' = cache, tick' = tick }
  action keepGpu = all { gpu' = gpu, slots' = slots }
  action keepThread = all { t_phase' = t_phase, w_req' = w_req, items' = items }
  action threadIdle = all { t_phase' = TIdle, w_req' = NO_REQ, items' = NO_ITEMS }
  action keepMon = all { mon' = mon }
  // Every action records its name and the state it started from.
  action stamp(tag: Tag): bool = all {
    last' = tag,
    prev' = {
      latest: latest, active: active, rendered_epoch: rendered_epoch,
      pending: pending, slots: slots, gpu: gpu,
    },
    axis_named' = axis_named,
    slice_on' = slice_on,
  }

  action init = {
    nondet named = Set(false, true).oneOf()
    nondet sl = Set(false, true).oneOf()
    initWith(named, sl)
  }

  // The `run`s start from a fixed choice.
  action initWith(named: bool, sl: bool): bool = all {
    layers' = Map(
      0 -> { present: true, id: 0, gen: 0, visible: true, act: -1, uploaded: -1, info: -1 },
      1 -> { present: true, id: 1, gen: 0, visible: true, act: -1, uploaded: -1, info: -1 }
    ),
    stash' = NO_STASH,
    sync' = Step,
    next_id' = 2,
    axis_named' = named,
    slice_on' = sl,
    latest' = { epoch: 1, step: 0 },
    active' = NO_REQ,
    worker_state' = Idle,
    rendered_epoch' = 0,
    pending' = NO_PENDING,
    is_playing' = false,
    loop_on' = false,
    cache' = { es: Set(), used: 0 },
    tick' = 0,
    gpu' = Map(0 -> NO_KEY, 1 -> NO_KEY, 2 -> NO_KEY),
    slots' = Map(0 -> FRESH_SLOT, 1 -> FRESH_SLOT),
    t_phase' = TIdle,
    w_req' = NO_REQ,
    items' = NO_ITEMS,
    mon' = NO_MON,
    last' = AInit,
    prev' = {
      latest: { epoch: 1, step: 0 }, active: NO_REQ, rendered_epoch: 0, pending: NO_PENDING,
      slots: Map(0 -> FRESH_SLOT, 1 -> FRESH_SLOT),
      gpu: Map(0 -> NO_KEY, 1 -> NO_KEY, 2 -> NO_KEY),
    },
  }

  // ---- UI thread (each action is atomic) ----

  // `setStep` -> `bumpLatestLocked` (`playback_controller.zig` 345, 222..234):
  // always a new epoch, also for the same step.
  action selectStep(g: int): bool = all {
    latest' = bump(latest, g),
    active' = active, worker_state' = worker_state, rendered_epoch' = rendered_epoch,
    pending' = pending, is_playing' = is_playing, loop_on' = loop_on,
    keepLayers, keepCache, keepGpu, keepThread, keepMon, stamp(ASelectStep),
  }

  // `tickPlaybackNs` (`playback_controller.zig` 416..454), called before the
  // result is taken (`studio_host.zig` 10960). Without loop, the step before
  // the last advances and stops; at the last step it stops without an epoch.
  action playbackTick: bool = all {
    is_playing,
    if (loop_on) all {
      latest' = bump(latest, (latest.step + 1) % GLOBAL_STEPS),
      is_playing' = is_playing,
    } else if (latest.step + 1 >= GLOBAL_STEPS) all {
      latest' = latest,
      is_playing' = false,
    } else all {
      latest' = bump(latest, latest.step + 1),
      is_playing' = (latest.step + 1 != GLOBAL_STEPS - 1),
    },
    active' = active, worker_state' = worker_state, rendered_epoch' = rendered_epoch,
    pending' = pending, loop_on' = loop_on,
    keepLayers, keepCache, keepGpu, keepThread, keepMon, stamp(APlaybackTick),
  }

  // `togglePlay` / `toggleLoop` (`playback_controller.zig` 380..405): no epoch.
  action togglePlay: bool = all {
    is_playing' = not(is_playing),
    latest' = latest, active' = active, worker_state' = worker_state,
    rendered_epoch' = rendered_epoch, pending' = pending, loop_on' = loop_on,
    keepLayers, keepCache, keepGpu, keepThread, keepMon, stamp(ATogglePlay),
  }

  action toggleLoop: bool = all {
    loop_on' = not(loop_on),
    latest' = latest, active' = active, worker_state' = worker_state,
    rendered_epoch' = rendered_epoch, pending' = pending, is_playing' = is_playing,
    keepLayers, keepCache, keepGpu, keepThread, keepMon, stamp(AToggleLoop),
  }

  // `.layer_toggle_visible` (`studio_host.zig` 3420..3443) with `setVisible`
  // (`layer_manager.zig` 944..955). Hiding drops the upload record and the GPU
  // key; the slot follows at once. A new epoch only when showing, or when a
  // time axis has a name (or the slice is on).
  action toggleVisible(l: int): bool = all {
    layers.get(l).present,
    val L = layers.get(l)
    val nv = not(L.visible)
    all {
      layers' = layers.set(l, { ...L, visible: nv, uploaded: if (nv) L.uploaded else -1 }),
      gpu' = if (nv) gpu else gpu.set(L.id, NO_KEY),
      slots' = slots.set(l, { ...slots.get(l), vis: nv }),
      latest' = if (nv or axis_named or slice_on) bump(latest, latest.step) else latest,
    },
    stash' = stash, sync' = sync, next_id' = next_id,
    active' = active, worker_state' = worker_state, rendered_epoch' = rendered_epoch,
    pending' = pending, is_playing' = is_playing, loop_on' = loop_on,
    keepCache, keepThread, keepMon, stamp(AToggleVisible),
  }

  // `.set_time_sync` -> `setTimeSyncLocked` (`studio_host.zig` 3530..3535,
  // 660..669): `resetDatasetShape`, inside the lock, drops `pending`, stops
  // playback and publishes the step chosen again by `setTimeSyncMode` (any
  // step here). GPU keys and upload records stay.
  action toggleSync(g: int): bool = all {
    sync' = if (sync == Step) Time else Step,
    latest' = bump(latest, g),
    pending' = NO_PENDING,
    is_playing' = false,
    layers' = layers, stash' = stash, next_id' = next_id,
    active' = active, worker_state' = worker_state, rendered_epoch' = rendered_epoch,
    loop_on' = loop_on,
    keepCache, keepGpu, keepThread, keepMon, stamp(AToggleSync),
  }

  // `reloadFolderLayers` (`studio_host.zig` 2894..3093): every layer in `sel`
  // (the folder layers whose folder opened; a failed one keeps its old list)
  // loses its GPU key, its cache entries and its current mesh, and gets the
  // next `seq_gen` (`replaceSeq` also drops the upload record). Then
  // `resetDatasetShape` drops `pending` and publishes a new epoch; playback
  // goes on (stopped by the reset, then `setPlaying(true)`). The slots keep
  // the old generation's mesh until the next commit.
  action reload(sel: Set[int]): bool = all {
    sel.forall(l => layers.get(l).present and layers.get(l).gen < MAX_GEN),
    layers' = layers.keys().mapBy(l => {
      val L = layers.get(l)
      if (sel.contains(l)) { ...L, gen: L.gen + 1, act: -1, uploaded: -1, info: -1 } else L
    }),
    gpu' = gpu.keys().mapBy(id =>
      if (sel.exists(l => layers.get(l).id == id)) NO_KEY else gpu.get(id)),
    cache' = sel.fold(cache, (c, l) => cacheEvictId(c, layers.get(l).id)),
    tick' = tick,
    latest' = bump(latest, latest.step),
    pending' = NO_PENDING,
    mon' = {
      ...mon,
      reload_mid_parse: mon.reload_mid_parse or
        (t_phase == TSnap and sel.exists(l => items.get(l).parse and items.get(l).id == layers.get(l).id)),
    },
    stash' = stash, sync' = sync, next_id' = next_id,
    active' = active, worker_state' = worker_state, rendered_epoch' = rendered_epoch,
    is_playing' = is_playing, loop_on' = loop_on,
    slots' = slots,
    keepThread, stamp(AReload),
  }

  // `removeStudioLayer` -> `removeLayerAt` (`studio_host.zig` 2557..2615,
  // 563..590) for layer 1: GPU key, cache entries and current mesh dropped,
  // the layer moved to the Undo stash (an older stash is released), its slot
  // removed, a new epoch. The global step count does not change in this model,
  // so `syncTimelineShapeLocked` (760..777) returns early and `pending` stays
  // (with time sync the code may count another total and drop it).
  action removeLayer1: bool = all {
    layers.get(1).present,
    val L = layers.get(1)
    all {
      stash' = { valid: true, id: L.id, gen: L.gen, visible: L.visible },
      layers' = layers.set(1, { present: false, id: L.id, gen: 0, visible: false, act: -1, uploaded: -1, info: -1 }),
      gpu' = gpu.set(L.id, NO_KEY),
      cache' = cacheEvictId(cache, L.id),
    },
    tick' = tick,
    slots' = slots.set(1, NO_SLOT),
    latest' = bump(latest, latest.step),
    sync' = sync, next_id' = next_id,
    active' = active, worker_state' = worker_state, rendered_epoch' = rendered_epoch,
    pending' = pending, is_playing' = is_playing, loop_on' = loop_on,
    keepThread, keepMon, stamp(ARemoveLayer1),
  }

  // `.undo_layer_change` -> `restoreLayer` (`studio_host.zig` 3484..3516,
  // 596..619): the same id and `seq_gen` come back; EVERY GPU key and upload
  // record is dropped (609..610); a new, empty slot; a new epoch.
  action restoreLayer1: bool = all {
    stash.valid,
    not(layers.get(1).present),
    layers' = Map(
      0 -> { ...layers.get(0), uploaded: -1 },
      1 -> { present: true, id: stash.id, gen: stash.gen, visible: stash.visible, act: -1, uploaded: -1, info: -1 }
    ),
    stash' = NO_STASH,
    gpu' = gpu.keys().mapBy(id => NO_KEY),
    slots' = slots.set(1, FRESH_SLOT),
    latest' = bump(latest, latest.step),
    sync' = sync, next_id' = next_id,
    active' = active, worker_state' = worker_state, rendered_epoch' = rendered_epoch,
    pending' = pending, is_playing' = is_playing, loop_on' = loop_on,
    keepCache, keepThread, keepMon, stamp(ARestoreLayer1),
  }

  // `addLayerPaths` -> `addLayerFromPaths` (`studio_host.zig` 2460..2497,
  // 527..541, 546..559): a new id, `seq_gen` 0, a new epoch. Its toast replaces the
  // removal toast, so the Undo stash is released (10958).
  action addLayer1: bool = all {
    not(layers.get(1).present),
    IDS.contains(next_id),
    layers' = layers.set(1, { present: true, id: next_id, gen: 0, visible: true, act: -1, uploaded: -1, info: -1 }),
    next_id' = next_id + 1,
    stash' = NO_STASH,
    slots' = slots.set(1, FRESH_SLOT),
    gpu' = gpu,
    latest' = bump(latest, latest.step),
    sync' = sync,
    active' = active, worker_state' = worker_state, rendered_epoch' = rendered_epoch,
    pending' = pending, is_playing' = is_playing, loop_on' = loop_on,
    keepCache, keepThread, keepMon, stamp(AAddLayer1),
  }

  // The removal toast expires: the stashed layer is released (`studio_host.zig` 10958).
  action dropStash: bool = all {
    stash.valid,
    stash' = NO_STASH,
    layers' = layers, sync' = sync, next_id' = next_id,
    keepCtl, keepCache, keepGpu, keepThread, keepMon, stamp(ADropStash),
  }

  // `takeRenderedResult`, then `receiveStudioResult` (`studio_host.zig`
  // 10965..10969, 2658..2745).
  // Entries are matched by layer id only: `seq_gen` is not checked here. A
  // mesh is uploaded and its key recorded. `already_on_gpu` writes the upload
  // record only when the GPU key still equals the entry's key; when it does
  // not (an older result was taken in between, or the layer was hidden),
  // nothing is written and, if the result is the latest request's, the
  // request is published once more (at most one new epoch per result).
  action uiTakeResult: bool = all {
    pending.valid,
    val hit = LAYERS.mapBy(l =>
      pending.es.get(l).valid and layers.get(l).present and layers.get(l).id == pending.es.get(l).id)
    val draw = LAYERS.mapBy(l =>
      hit.get(l) and layers.get(l).visible and pending.es.get(l).visible)
    all {
      slots' = LAYERS.mapBy(l => {
        val e = pending.es.get(l)
        val s = slots.get(l)
        if (not(hit.get(l))) s
        else if (not(draw.get(l))) { ...s, vis: false }
        else if (e.has_mesh) { has: true, id: e.id, gen: e.gen, local: e.local, vis: true }
        else { ...s, vis: true }
      }),
      layers' = LAYERS.mapBy(l => {
        val e = pending.es.get(l)
        val L = layers.get(l)
        if (draw.get(l) and (e.has_mesh or (e.already and gpu.get(e.id) == e.key))) { ...L, uploaded: e.local } else L
      }),
      gpu' = IDS.mapBy(id =>
        if (LAYERS.exists(l => draw.get(l) and pending.es.get(l).has_mesh and pending.es.get(l).id == id)) {
          val e = if (pending.es.get(0).valid and pending.es.get(0).id == id) pending.es.get(0) else pending.es.get(1)
          { valid: true, gen: e.gen, local: e.local }
        } else gpu.get(id)),
      val again = pending.epoch == latest.epoch and LAYERS.exists(l => draw.get(l) and pending.es.get(l).already
        and gpu.get(pending.es.get(l).id) != pending.es.get(l).key)
      latest' = if (again) bump(latest, latest.step) else latest,
    },
    pending' = NO_PENDING,
    stash' = stash, sync' = sync, next_id' = next_id,
    active' = active, worker_state' = worker_state,
    rendered_epoch' = rendered_epoch, is_playing' = is_playing, loop_on' = loop_on,
    keepCache, keepThread, keepMon, stamp(AUiTakeResult),
  }

  // ---- Worker thread: one load (`studioWorkerRun`) ----

  // `workerWaitAndStart` -> `tryStartLocked` (`playback_controller.zig` 456..466).
  action workerStart: bool = all {
    t_phase == TIdle,
    worker_state == Idle,
    rendered_epoch < latest.epoch,
    worker_state' = Busy,
    active' = latest,
    t_phase' = TStarted,
    w_req' = latest,
    items' = NO_ITEMS,
    latest' = latest, rendered_epoch' = rendered_epoch, pending' = pending,
    is_playing' = is_playing, loop_on' = loop_on,
    keepLayers, keepCache, keepGpu, keepMon, stamp(AWorkerStart),
  }

  // One layer of lock 1 (`studio_host.zig` 1103..1162). `already_on_gpu` needs
  // no slice, the upload record, a GPU key equal to this step, and statistics
  // of this step (1119, 1135..1145); such a layer is not looked up in the cache.
  pure def snapItem(l: int, L: Layer, sy: Sync, g: int, gk: GKey, c: Cache, sl: bool): Item =
    if (not(L.present)) NO_ITEM
    else {
      val loc = localStep(sy, l, g)
      val pre = L.visible and loc < 0
      val local = if (loc < 0) 0 else loc
      val shown = L.visible and not(pre)
      val already = shown and not(sl) and L.uploaded >= 0 and gk.valid and gk.gen == L.gen and gk.local == local and L.info == local
      val hit = shown and not(already) and cacheHas(c, L.id, L.gen, local)
      {
        valid: true, id: L.id, gen: L.gen, local: local, visible: L.visible, pre: pre,
        already: already, cached: hit, parse: shown and not(already) and not(hit),
        up2: false, key2: NO_KEY,
      }
    }

  // Short lock 1 (`studio_host.zig` 1066..1166). A cache hit becomes the most
  // recently used entry (`getRetained`).
  action workerSnapshot: bool = all {
    t_phase == TStarted,
    val i0 = snapItem(0, layers.get(0), sync, w_req.step, gpu.get(layers.get(0).id), cache, slice_on)
    val i1 = snapItem(1, layers.get(1), sync, w_req.step, gpu.get(layers.get(1).id), cache, slice_on)
    val used_pf = cache.es.exists(e => e.pf and
      ((i0.cached and e.id == i0.id and e.gen == i0.gen and e.local == i0.local) or
       (i1.cached and e.id == i1.id and e.gen == i1.gen and e.local == i1.local)))
    val c1 = if (i0.cached) cacheTouch(cache, i0.id, i0.gen, i0.local, tick) else cache
    val t1 = if (i0.cached) tick + 1 else tick
    all {
      cache' = if (i1.cached) cacheTouch(c1, i1.id, i1.gen, i1.local, t1) else c1,
      tick' = if (i1.cached) t1 + 1 else t1,
      items' = Map(0 -> i0, 1 -> i1),
      mon' = { ...mon, prefetch_used: mon.prefetch_used or used_pf },
    },
    t_phase' = TSnap,
    w_req' = w_req,
    keepLayers, keepCtl, keepGpu, stamp(AWorkerSnapshot),
  }

  // Parse outside the lock (`studio_host.zig` 1168..1211).
  action workerParse: bool = all {
    t_phase == TSnap,
    t_phase' = TParsed,
    w_req' = w_req, items' = items,
    keepLayers, keepCtl, keepCache, keepGpu, keepMon, stamp(AWorkerParse),
  }

  // `workerShouldAbort` -> `workerAbortStale`, checked OUTSIDE the locks: at
  // the start (1053), while and after parsing (1172, 1213), after lock 2 and
  // while building the entries (1296, 1316), and in `workerFinishCommit`.
  // A check that passed just before the epoch moved lets the thread go on,
  // so the other worker actions do not look at the epoch, except `workerLock2`
  // (checked under the lock) and `workerCommit`.
  action workerAbortEpoch: bool = all {
    t_phase == TStarted or t_phase == TSnap or t_phase == TParsed or t_phase == TLocked,
    latest.epoch > w_req.epoch,
    worker_state' = Idle,
    t_phase' = PReady,
    w_req' = w_req,
    items' = NO_ITEMS,
    latest' = latest, active' = active, rendered_epoch' = rendered_epoch,
    pending' = pending, is_playing' = is_playing, loop_on' = loop_on,
    keepLayers, keepCache, keepGpu, keepMon, stamp(AWorkerAbortEpoch),
  }

  // One layer of lock 2 (`studio_host.zig` 1235..1265). A layer that is gone
  // or has another `seq_gen` stops the loop; what the layers before it wrote
  // (cache entry, current mesh) stays (#16).
  pure def lock2Item(a: Lock2, l: int, gk: int -> GKey): Lock2 = {
    val it = a.its.get(l)
    val L = a.ls.get(l)
    if (a.aborted or not(it.valid)) a
    else if (not(L.present) or L.id != it.id or L.gen != it.gen) { ...a, aborted: true, partial: a.wrote }
    else {
      val has_shared = it.visible and not(it.pre) and (it.cached or it.parse)
      val fresh = has_shared and it.parse
      {
        ls: a.ls.set(l, { ...L, act: if (has_shared) it.local else L.act }),
        c: if (fresh) cachePut(a.c, it.id, it.gen, it.local, a.t, false) else a.c,
        t: if (fresh) a.t + 1 else a.t,
        its: a.its.set(l, { ...it, up2: L.uploaded >= 0, key2: gk.get(it.id) }),
        aborted: false,
        wrote: a.wrote or has_shared,
        partial: false,
        same: a.same or (fresh and cacheHas(a.c, it.id, it.gen, it.local)),
        clear: a.clear or (fresh and sizeOf(it.id, it.local) > BUDGET and a.c.es.size() > 0),
        put: a.put or fresh,
      }
    }
  }

  // Short lock 2 (`studio_host.zig` 1219..1294). The result is dropped when
  // the request is stale (`workerShouldAbort`, checked under the lock) or a
  // layer is gone or has another `seq_gen`. The cache entries and the current
  // meshes are written either way; `info` (statistics and bounds) only when
  // the result is kept. A dropped load ends (`workerAbortStale`, 1296..1299).
  action workerLock2: bool = all {
    t_phase == TParsed,
    val a0: Lock2 = {
      ls: layers, c: cache, t: tick, its: items, aborted: false,
      wrote: false, partial: false, same: false, clear: false, put: false,
    }
    val a1 = lock2Item(lock2Item(a0, 0, gpu), 1, gpu)
    val a = { ...a1, aborted: a1.aborted or latest.epoch > w_req.epoch }
    all {
      layers' = if (a.aborted) a.ls else LAYERS.mapBy(l => {
        val it = items.get(l)
        val L = a.ls.get(l)
        if (it.valid and it.visible and not(it.pre) and (it.cached or it.parse)) { ...L, info: it.local } else L
      }),
      cache' = a.c,
      tick' = a.t,
      items' = if (a.aborted) NO_ITEMS else a.its,
      t_phase' = if (a.aborted) PReady else TLocked,
      worker_state' = if (a.aborted) Idle else worker_state,
      mon' = {
        ...mon,
        stale_gen_drop: mon.stale_gen_drop or a1.aborted,
        partial_lock2: mon.partial_lock2 or a.partial,
        same_key_put: mon.same_key_put or a.same,
        oversized_clear: mon.oversized_clear or a.clear,
        stale_epoch_cached: mon.stale_epoch_cached or
          (a.put and not(a1.aborted) and latest.epoch > w_req.epoch),
      },
    },
    w_req' = w_req,
    stash' = stash, sync' = sync, next_id' = next_id,
    latest' = latest, active' = active, rendered_epoch' = rendered_epoch,
    pending' = pending, is_playing' = is_playing, loop_on' = loop_on,
    keepGpu, stamp(AWorkerLock2),
  }

  // One commit entry (`studio_host.zig` 1310..1349). A parsed layer whose key,
  // read again in lock 2, already equals the new one is also sent without a
  // mesh (1342..1349). The entry's `key` is the request's own key, never the
  // one read again in lock 2 (which may be null).
  pure def mkEntry(it: Item): Entry =
    if (not(it.valid)) NO_ENTRY
    else {
      val shown = it.visible and not(it.pre)
      val again = it.up2 and it.key2.valid and it.key2.gen == it.gen and it.key2.local == it.local
      {
        valid: true, id: it.id, gen: it.gen, local: it.local, visible: shown,
        has_mesh: shown and not(it.already) and not(again),
        already: shown and (it.already or again),
        key: { valid: true, gen: it.gen, local: it.local },
      }
    }

  // Entries, then `studioWorkerCommit` -> `workerFinishCommit`
  // (`studio_host.zig` 1302..1390, 1525..1533; `playback_controller.zig`
  // 501..528): placed as `pending` (replacing one not taken yet) only when the
  // request is still the latest. A stale one ends in `workerAbortEpoch`.
  action workerCommit: bool = all {
    t_phase == TLocked,
    w_req.epoch == latest.epoch,
    pending' = { valid: true, epoch: w_req.epoch, es: LAYERS.mapBy(l => mkEntry(items.get(l))) },
    rendered_epoch' = latest.epoch,
    mon' = {
      ...mon,
      already_commit: mon.already_commit or LAYERS.exists(l => items.get(l).valid and items.get(l).already),
    },
    worker_state' = Idle,
    t_phase' = PReady,
    w_req' = w_req,
    items' = NO_ITEMS,
    latest' = latest, active' = active, is_playing' = is_playing, loop_on' = loop_on,
    keepLayers, keepCache, keepGpu, stamp(AWorkerCommit),
  }

  // ---- Worker thread: prefetch (`studioWorkerMaybePrefetch`), after every load ----

  // The next global step from the step of the load just done (1402..1407);
  // -1 = none (the last step without loop).
  def prefetchNext: int =
    if (w_req.step + 1 < GLOBAL_STEPS) w_req.step + 1
    else if (loop_on) 0
    else -1

  // Returns before lock 1 (`studio_host.zig` 1397..1407): the epoch moved,
  // not playing, or no next step. (`enable_prefetch` is taken as on.)
  action prefetchSkip: bool = all {
    t_phase == PReady,
    latest.epoch > w_req.epoch or not(is_playing) or prefetchNext < 0,
    threadIdle,
    keepLayers, keepCtl, keepCache, keepGpu, keepMon, stamp(APrefetchSkip),
  }

  // One layer of prefetch lock 1 (`studio_host.zig` 1439..1482): skipped when
  // hidden, not started at the next step, on the same local step, already in
  // the cache (`map.contains`: the LRU order is not touched), or when the
  // layer's previous mesh weighs more than half the budget.
  pure def pfPick(l: int, L: Layer, sy: Sync, cur_g: int, next_g: int, c: Cache): PfPick = {
    val cur = localStep(sy, l, cur_g)
    val nxt = localStep(sy, l, next_g)
    if (not(L.present) or not(L.visible)) { it: NO_ITEM, pre: false, big: false }
    else if (nxt < 0) { it: NO_ITEM, pre: true, big: false }
    else if (cur >= 0 and nxt == cur) { it: NO_ITEM, pre: false, big: false }
    else if (cacheHas(c, L.id, L.gen, nxt)) { it: NO_ITEM, pre: false, big: false }
    else if (prevWeight(c, L) > BUDGET / 2) { it: NO_ITEM, pre: false, big: true }
    else { it: { ...NO_ITEM, valid: true, id: L.id, gen: L.gen, local: nxt }, pre: false, big: false }
  }

  // Prefetch lock 1 (`studio_host.zig` 1434..1483), after the checks of
  // 1397..1407 passed; nothing collected ends the prefetch. An epoch that
  // moves between the check of line 1398 and this lock is not represented
  // (the cache is not changed here, and the parse checks the epoch again).
  action prefetchCollect: bool = all {
    t_phase == PReady,
    latest.epoch == w_req.epoch,
    is_playing,
    prefetchNext >= 0,
    val p0 = pfPick(0, layers.get(0), sync, w_req.step, prefetchNext, cache)
    val p1 = pfPick(1, layers.get(1), sync, w_req.step, prefetchNext, cache)
    all {
      t_phase' = if (p0.it.valid or p1.it.valid) PCollected else TIdle,
      w_req' = if (p0.it.valid or p1.it.valid) w_req else NO_REQ,
      items' = Map(0 -> p0.it, 1 -> p1.it),
      mon' = {
        ...mon,
        pre_start_skip: mon.pre_start_skip or p0.pre or p1.pre,
        pf_prev_too_big: mon.pf_prev_too_big or p0.big or p1.big,
      },
    },
    keepLayers, keepCtl, keepCache, keepGpu, stamp(APrefetchCollect),
  }

  // Prefetch parse outside the lock (`studio_host.zig` 1485..1498): stops
  // when the epoch moved.
  action prefetchParse: bool = all {
    t_phase == PCollected,
    val stale = latest.epoch > w_req.epoch
    all {
      t_phase' = if (stale) TIdle else PParsed,
      w_req' = if (stale) NO_REQ else w_req,
      items' = if (stale) NO_ITEMS else items,
      mon' = { ...mon, prefetch_abort: mon.prefetch_abort or stale },
    },
    keepLayers, keepCtl, keepCache, keepGpu, stamp(APrefetchParse),
  }

  // One layer of prefetch lock 2 (`studio_host.zig` 1506..1518): a layer that
  // is gone or has another `seq_gen` is skipped (the others go on); a mesh
  // over half the budget is not cached.
  pure def pfFits(it: Item, L: Layer): bool =
    it.valid and L.present and L.id == it.id and L.gen == it.gen

  // Prefetch lock 2 (`studio_host.zig` 1500..1519): the epoch is checked
  // inside the lock (1504). Only the cache changes.
  action prefetchLock2: bool = all {
    t_phase == PParsed,
    val stale = latest.epoch > w_req.epoch
    val ok0 = not(stale) and pfFits(items.get(0), layers.get(0))
    val ok1 = not(stale) and pfFits(items.get(1), layers.get(1))
    val put0 = ok0 and sizeOf(items.get(0).id, items.get(0).local) <= BUDGET / 2
    val put1 = ok1 and sizeOf(items.get(1).id, items.get(1).local) <= BUDGET / 2
    val c1 = if (put0) cachePut(cache, items.get(0).id, items.get(0).gen, items.get(0).local, tick, true) else cache
    val t1 = if (put0) tick + 1 else tick
    all {
      cache' = if (put1) cachePut(c1, items.get(1).id, items.get(1).gen, items.get(1).local, t1, true) else c1,
      tick' = if (put1) t1 + 1 else t1,
      mon' = {
        ...mon,
        prefetch_abort: mon.prefetch_abort or stale,
        pf_parsed_too_big: mon.pf_parsed_too_big or (ok0 and not(put0)) or (ok1 and not(put1)),
        same_key_put: mon.same_key_put or
          (put0 and cacheHas(cache, items.get(0).id, items.get(0).gen, items.get(0).local)) or
          (put1 and cacheHas(c1, items.get(1).id, items.get(1).gen, items.get(1).local)),
      },
    },
    threadIdle,
    keepLayers, keepCtl, keepGpu, stamp(APrefetchLock2),
  }

  action uiStep = any {
    nondet g = STEPS.oneOf()
    selectStep(g),
    playbackTick,
    togglePlay,
    toggleLoop,
    nondet l = LAYERS.oneOf()
    toggleVisible(l),
    nondet g = STEPS.oneOf()
    toggleSync(g),
    nondet sel = Set(Set(0), Set(1), Set(0, 1)).oneOf()
    reload(sel),
    removeLayer1,
    restoreLayer1,
    addLayer1,
    dropStash,
    uiTakeResult,
  }

  action workerStep = any {
    workerStart,
    workerSnapshot,
    workerParse,
    workerAbortEpoch,
    workerLock2,
    workerCommit,
    prefetchSkip,
    prefetchCollect,
    prefetchParse,
    prefetchLock2,
  }

  // Two groups, so that a random run gives the worker every other step
  // (one load takes 5 worker actions). The reachable states are the same as
  // with one flat list.
  action step = any {
    uiStep,
    workerStep,
  }

  // ---- Safety invariants ----

  def currentGen(id: int, gen: int): bool =
    LAYERS.exists(l => layers.get(l).present and layers.get(l).id == id and layers.get(l).gen == gen)

  def idPresent(id: int): bool =
    LAYERS.exists(l => layers.get(l).present and layers.get(l).id == id)

  // Nothing is requested, running or waiting to be taken.
  val settled = and {
    worker_state == Idle,
    t_phase == TIdle,
    rendered_epoch == latest.epoch,
    not(pending.valid),
  }

  // A stale generation (another file's content) stays nowhere: not in the
  // cache, not in the GPU keys, not in a result waiting to be taken.
  val noStaleGenCacheInv = cache.es.forall(e => currentGen(e.id, e.gen))
  val noStaleGenGpuInv = IDS.forall(id => gpu.get(id).valid implies currentGen(id, gpu.get(id).gen))
  val noStaleGenPendingInv = pending.valid implies LAYERS.forall(l => {
    val e = pending.es.get(l)
    (e.valid and idPresent(e.id)) implies currentGen(e.id, e.gen)
  })

  // A result is placed only for the request that was the latest just before.
  val noStaleEpochCommitInv =
    (pending.valid and pending != prev.pending) implies pending.epoch == prev.latest.epoch

  // A prefetch action leaves the requests, the result and the screen as they were.
  val prefetchNonIntrusiveInv =
    (last == APrefetchSkip or last == APrefetchCollect or last == APrefetchParse or last == APrefetchLock2)
      implies and {
        latest == prev.latest,
        active == prev.active,
        rendered_epoch == prev.rendered_epoch,
        pending == prev.pending,
        slots == prev.slots,
        gpu == prev.gpu,
      }

  // Once settled, a slot that draws a mesh belongs to a layer that is shown
  // and has started at the selected step.
  val hiddenInv = settled implies LAYERS.forall(l =>
    (slots.get(l).has and slots.get(l).vis) implies and {
      layers.get(l).present,
      layers.get(l).visible,
      localStep(sync, l, latest.step) >= 0,
    })

  val cacheBoundedInv = cache.used <= BUDGET and cache.used == weightOf(cache.es)

  val boundsInv = and {
    STEPS.contains(latest.step),
    STEPS.contains(w_req.step),
    LAYERS.forall(l => layers.get(l).gen >= 0 and layers.get(l).gen <= MAX_GEN),
    LAYERS.forall(l => layers.get(l).act < (if (l == 0) 3 else 2)),
    cache.es.forall(e => e.local >= 0 and e.local < (if (e.id == 0) 3 else 2)),
    LAYERS.forall(l => slots.get(l).has implies
      (slots.get(l).local >= 0 and slots.get(l).local < (if (l == 0) 3 else 2))),
  }

  // `put` never meets a key that is already there, so the branch that empties
  // the whole cache on a replaced key (`step_lru_cache.zig` 113) is not reached.
  val noSameKeyPutInv = not(mon.same_key_put)

  // Once settled, every shown, started layer draws its step of the selected
  // global step in its current generation (#32).
  val convergenceInv = settled implies LAYERS.forall(l => {
    val L = layers.get(l)
    val s = slots.get(l)
    (L.present and L.visible and localStep(sync, l, latest.step) >= 0) implies and {
      s.has, s.vis, s.id == L.id, s.gen == L.gen, s.local == localStep(sync, l, latest.step),
    }
  })

  // A result that says `already_on_gpu` carries the key of its own step (#33:
  // never a key read again later, which may be null).
  val alreadyKeyInv = pending.valid implies LAYERS.forall(l => {
    val e = pending.es.get(l)
    e.already implies (e.key.valid and e.key.gen == e.gen and e.key.local == e.local)
  })

  // The upload record and the GPU key name the same step.
  val uploadRecordInv = LAYERS.forall(l => {
    val L = layers.get(l)
    (L.present and L.uploaded >= 0 and gpu.get(L.id).valid) implies gpu.get(L.id).local == L.uploaded
  })

  // Only the request that was the latest just before gets through lock 2.
  val lock2FreshInv =
    (last == AWorkerLock2 and t_phase == TLocked) implies w_req.epoch == prev.latest.epoch

  // Once settled, the statistics and bounds of every shown, started layer are
  // those of its step of the selected global step.
  val infoInv = settled implies LAYERS.forall(l => {
    val L = layers.get(l)
    (L.present and L.visible and localStep(sync, l, latest.step) >= 0) implies
      L.info == localStep(sync, l, latest.step)
  })

  val allInvariants = and {
    noStaleGenCacheInv,
    noStaleGenGpuInv,
    noStaleGenPendingInv,
    noStaleEpochCommitInv,
    prefetchNonIntrusiveInv,
    hiddenInv,
    cacheBoundedInv,
    boundsInv,
    noSameKeyPutInv,
    convergenceInv,
    alreadyKeyInv,
    uploadRecordInv,
    lock2FreshInv,
    infoInv,
  }

  // ---- Reachability witnesses (must be violated by `quint run`) ----
  val witnessNoStaleGenDrop = not(mon.stale_gen_drop)
  val witnessNoStaleEpochCached = not(mon.stale_epoch_cached)
  val witnessNoPrefetchUsed = not(mon.prefetch_used)
  val witnessNoPrefetchAbort = not(mon.prefetch_abort)
  val witnessNoReloadMidParse = not(mon.reload_mid_parse)
  val witnessNoPreStartSkip = not(mon.pre_start_skip)
  val witnessNoOversizedClear = not(mon.oversized_clear)
  val witnessNoPartialLock2 = not(mon.partial_lock2)
  val witnessNoPrefetchPrevTooBig = not(mon.pf_prev_too_big)
  val witnessNoPrefetchParsedTooBig = not(mon.pf_parsed_too_big)
  val witnessNoAlreadyOnGpu = not(mon.already_commit)

  // ---- Fixed flows (`quint test`) ----
  // The flows of #32 and #33 and of a step left and selected again, as
  // sequences of actions: a random run rarely finds them. Each starts with
  // step 0 loaded and taken, without a named time axis.

  // What a flow must end in.
  val flowEnd = and { settled, convergenceInv, alreadyKeyInv }

  // #32 without a slice. The result of step 1 waits; step 0 is selected again
  // and lock 1 runs while the GPU still holds step 0; then the UI takes the
  // waiting result. The statistics are those of step 1, so lock 1 does not
  // decide `already_on_gpu` and step 0 comes back with its mesh.
  run issue32Test =
    initWith(false, false)
      .then(workerStart).then(workerSnapshot).then(workerParse).then(workerLock2).then(workerCommit)
      .then(uiTakeResult).then(prefetchSkip)
      .expect(settled and convergenceInv)
      .then(selectStep(1))
      .then(workerStart).then(workerSnapshot).then(workerParse).then(workerLock2).then(workerCommit).then(prefetchSkip)
      .then(selectStep(0))
      .then(workerStart).then(workerSnapshot)
      .then(uiTakeResult)
      .then(workerParse).then(workerLock2).then(workerCommit).then(prefetchSkip)
      .then(uiTakeResult)
      .expect(and { flowEnd, infoInv })

  // #32 with a slice. The entry becomes `already_on_gpu` from the key read
  // again in lock 2; the UI takes the waiting result of step 1 before the
  // commit. Taking the result of step 0 finds another GPU key and publishes
  // the request once more (not settled); the next load brings the mesh.
  run issue32SliceTest =
    initWith(false, true)
      .then(workerStart).then(workerSnapshot).then(workerParse).then(workerLock2).then(workerCommit)
      .then(uiTakeResult).then(prefetchSkip)
      .then(selectStep(1))
      .then(workerStart).then(workerSnapshot).then(workerParse).then(workerLock2).then(workerCommit).then(prefetchSkip)
      .then(selectStep(0))
      .then(workerStart).then(workerSnapshot).then(workerParse).then(workerLock2)
      .then(uiTakeResult)
      .then(workerCommit).then(prefetchSkip)
      .then(uiTakeResult)
      .expect(not(settled))
      .then(workerStart).then(workerSnapshot).then(workerParse).then(workerLock2).then(workerCommit).then(prefetchSkip)
      .then(uiTakeResult)
      .expect(flowEnd)

  // #33. Layer 0 is hidden between lock 1 (which decided `already_on_gpu`) and
  // lock 2: its GPU key is gone and no new epoch is published. The result
  // still carries its own key; showing the layer again loads it.
  run issue33Test =
    initWith(false, false)
      .then(workerStart).then(workerSnapshot).then(workerParse).then(workerLock2).then(workerCommit)
      .then(uiTakeResult).then(prefetchSkip)
      .then(selectStep(0))
      .then(workerStart).then(workerSnapshot)
      .then(toggleVisible(0))
      .then(workerParse).then(workerLock2).then(workerCommit).then(prefetchSkip)
      .expect(alreadyKeyInv)
      .then(uiTakeResult)
      .expect(flowEnd)
      .then(toggleVisible(0))
      .then(workerStart).then(workerSnapshot).then(workerParse).then(workerLock2).then(workerCommit).then(prefetchSkip)
      .then(uiTakeResult)
      .expect(flowEnd)

  // A step left and selected again. Step 1 gets through lock 2 (statistics of
  // step 1), then step 0 is selected before the result is placed. Step 0 is
  // still on the GPU, but its statistics are loaded again.
  run infoStepBackTest =
    initWith(false, false)
      .then(workerStart).then(workerSnapshot).then(workerParse).then(workerLock2).then(workerCommit).then(prefetchSkip)
      .then(uiTakeResult)
      .then(selectStep(1))
      .then(workerStart).then(workerSnapshot).then(workerParse).then(workerLock2)
      .then(selectStep(0)).then(workerAbortEpoch).then(prefetchSkip)
      .then(workerStart).then(workerSnapshot).then(workerParse).then(workerLock2).then(workerCommit).then(prefetchSkip)
      .then(uiTakeResult)
      .expect(and { convergenceInv, infoInv })
}
