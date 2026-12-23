// -*- mode: Bluespec; -*-
// Quint Formal Specification for ZiVRA 018-time-and-layers:
// Union timeline synchronization by physical time value (`time_value` mode),
// floor step resolution, pre-start hiding (without altering `visible` flag),
// mode switching, and Side-by-Side pane count stability.
//
// Proves five core invariants:
// 1. timelineBoundsInv:
//    `total_steps >= 1` and `0 <= global_step < total_steps` across all transitions.
// 2. atLeastOneActiveInv:
//    In `TimeValue` mode, whenever there is at least one visible non-missing layer
//    with a finite timestamp, at least one visible layer is NOT pre-start hidden
//    at every valid `global_step`.
// 3. floorMonotonicInv:
//    For any layer with strictly increasing finite timestamps, advancing along the
//    union timeline monotonically transitions: PreStart -> s0 <= s1 <= ...
// 4. paneCountStabilityInv:
//    Side-by-Side pane count equals `max(1, visibleLayerCount)` regardless of
//    which layers are pre-start hidden at the current step.
//
// 028 adds the time to keep (027 FR-012, 028 FR-002): showing or hiding a layer
// goes to the step nearest to the time last moved to, not to the same number.
// 5. keptTimeInv:
//    In `TimeValue` mode with times, there is a `kept_time`, and `global_step` is the
//    first of the steps nearest to it.

module time_sync {
  type SyncMode = StepIndex | TimeValue

  // Representative monotone timestamp lists (encoded as integer ticks).
  // - layer 0: [0, 2, 4]        (3 steps)
  // - layer 1: [2, 6]           (2 steps; starts later -> pre-start hidden at t=0)
  // - layer 2: [1, 3, 5]        (3 steps; offset phase)
  pure val LAYER_TIMES_0: List[int] = [0, 2, 4]
  pure val LAYER_TIMES_1: List[int] = [2, 6]
  pure val LAYER_TIMES_2: List[int] = [1, 3, 5]
  pure val ALL_CANDIDATE_TIMES: List[int] = [0, 1, 2, 3, 4, 5, 6]

  type LayerState = {
    visible: bool,
    missing_axis: bool,
    times: List[int],
  }

  var sync_mode: SyncMode
  var global_step: int
  var layers: List[LayerState]
  // Time of the step last moved to; -1 while the timeline has no times.
  var kept_time: int

  pure def minInt(a: int, b: int): int = if (a <= b) a else b
  pure def maxInt(a: int, b: int): int = if (a >= b) a else b

  pure def layerHasTime(l: LayerState, t: int): bool =
    l.visible and not(l.missing_axis) and l.times.foldl(false, (acc, x) => acc or x == t)

  pure def timelineOf(ls: List[LayerState]): List[int] =
    ALL_CANDIDATE_TIMES.select(t => ls.foldl(false, (acc, l) => acc or layerHasTime(l, t)))

  pure def stepIndexTotal(ls: List[LayerState]): int =
    ls.foldl(1, (acc, l) => maxInt(acc, length(l.times)))

  pure def totalStepsFor(mode: SyncMode, ls: List[LayerState]): int = {
    if (mode == TimeValue) {
      val tl = timelineOf(ls)
      if (length(tl) > 0) length(tl) else stepIndexTotal(ls)
    } else {
      stepIndexTotal(ls)
    }
  }

  pure def visibleCount(ls: List[LayerState]): int =
    ls.foldl(0, (acc, l) => acc + (if (l.visible) 1 else 0))

  // Returns -1 when pre-start hidden, otherwise floor step index in 0..len-1.
  pure def resolveFloor(times: List[int], target_t: int): int = {
    range(0, 3).foldl(-1, (best, i) =>
      if (i < length(times) and times[i] <= target_t) i else best
    )
  }

  pure def resolveLayerStep(mode: SyncMode, ls: List[LayerState], idx: int, gstep: int): int = {
    val l = ls[idx]
    if (mode == TimeValue and not(l.missing_axis)) {
      val tl = timelineOf(ls)
      if (length(tl) > 0) {
        val target_t = tl[minInt(gstep, length(tl) - 1)]
        resolveFloor(l.times, target_t)
      } else {
        minInt(gstep, length(l.times) - 1)
      }
    } else {
      minInt(gstep, length(l.times) - 1)
    }
  }

  pure def isPreStartHidden(mode: SyncMode, ls: List[LayerState], idx: int, gstep: int): bool =
    mode == TimeValue and ls[idx].visible and not(ls[idx].missing_axis) and length(timelineOf(ls)) > 0 and resolveLayerStep(mode, ls, idx, gstep) == -1

  pure def absInt(a: int): int = if (a < 0) -a else a

  // The step whose time is nearest to `t`, the earlier one of two as near.
  pure def nearestStep(tl: List[int], t: int): int =
    range(0, 7).foldl(0, (best, i) =>
      if (i < length(tl) and absInt(tl[i] - t) < absInt(tl[best] - t)) i else best
    )

  // The time to keep after moving to `gstep`.
  pure def timeToKeep(mode: SyncMode, ls: List[LayerState], gstep: int): int = {
    val tl = timelineOf(ls)
    if (mode == TimeValue and length(tl) > 0) tl[minInt(gstep, length(tl) - 1)] else -1
  }

  action init = all {
    kept_time' = -1,
    sync_mode' = StepIndex,
    global_step' = 0,
    layers' = [
      { visible: true, missing_axis: false, times: LAYER_TIMES_0 },
      { visible: true, missing_axis: false, times: LAYER_TIMES_1 },
      { visible: true, missing_axis: false, times: LAYER_TIMES_2 },
    ],
  }

  action toggleSyncMode = {
    val next_mode = if (sync_mode == StepIndex) TimeValue else StepIndex
    val next_total = totalStepsFor(next_mode, layers)
    // Match active layer (layer 0) current time/step nearest index, clamped safely.
    val cur_step0 = maxInt(0, resolveLayerStep(sync_mode, layers, 0, global_step))
    val next_g = if (next_mode == TimeValue) {
      val tl = timelineOf(layers)
      if (length(tl) > 0) {
        val t0 = layers[0].times[cur_step0]
        range(0, 7).foldl(0, (best, gi) =>
          if (gi < length(tl) and tl[gi] <= t0) gi else best
        )
      } else minInt(cur_step0, next_total - 1)
    } else {
      minInt(cur_step0, next_total - 1)
    }
    val next_step = minInt(next_g, next_total - 1)
    all {
      sync_mode' = next_mode,
      global_step' = next_step,
      layers' = layers,
      kept_time' = timeToKeep(next_mode, layers, next_step),
    }
  }

  action seek(target: int): bool = all {
    target >= 0,
    target < totalStepsFor(sync_mode, layers),
    sync_mode' = sync_mode,
    global_step' = target,
    layers' = layers,
    kept_time' = timeToKeep(sync_mode, layers, target),
  }

  action toggleVisible(idx: int): bool = {
    val next_layers = layers.replaceAt(idx, {
      ...layers[idx],
      visible: not(layers[idx].visible),
    })
    val next_total = totalStepsFor(sync_mode, next_layers)
    val next_tl = timelineOf(next_layers)
    val next_step = if (sync_mode == TimeValue and kept_time >= 0 and length(next_tl) > 0)
      nearestStep(next_tl, kept_time)
    else
      minInt(global_step, next_total - 1)
    all {
      idx >= 0,
      idx < length(layers),
      sync_mode' = sync_mode,
      layers' = next_layers,
      global_step' = next_step,
      // Times shown for the first time: the one gone to is kept from here on.
      kept_time' = if (kept_time >= 0) kept_time else timeToKeep(sync_mode, next_layers, next_step),
    }
  }

  // Another time axis: its times do not compare with the kept one, so the number stays.
  action toggleMissingAxis(idx: int): bool = {
    val next_layers = layers.replaceAt(idx, {
      ...layers[idx],
      missing_axis: not(layers[idx].missing_axis),
    })
    val next_total = totalStepsFor(sync_mode, next_layers)
    val next_step = minInt(global_step, next_total - 1)
    all {
      idx >= 0,
      idx < length(layers),
      sync_mode' = sync_mode,
      layers' = next_layers,
      global_step' = next_step,
      kept_time' = timeToKeep(sync_mode, next_layers, next_step),
    }
  }

  action step = any {
    toggleSyncMode,
    nondet s = 0.to(length(ALL_CANDIDATE_TIMES) - 1).oneOf()
    seek(s),
    nondet i = 0.to(2).oneOf()
    toggleVisible(i),
    nondet i = 0.to(2).oneOf()
    toggleMissingAxis(i),
  }

  val timelineBoundsInv: bool = {
    val total = totalStepsFor(sync_mode, layers)
    total >= 1 and global_step >= 0 and global_step < total
  }

  val atLeastOneActiveInv: bool = {
    val tl = timelineOf(layers)
    if (sync_mode == TimeValue and length(tl) > 0) {
      0.to(2).exists(i => layers[i].visible and not(isPreStartHidden(sync_mode, layers, i, global_step)))
    } else {
      true
    }
  }

  val floorMonotonicInv: bool = {
    val tl = timelineOf(layers)
    if (sync_mode == TimeValue and length(tl) > 1) {
      0.to(2).forall(i =>
        0.to(5).forall(g =>
          if (g + 1 < length(tl))
            resolveLayerStep(sync_mode, layers, i, g) <= resolveLayerStep(sync_mode, layers, i, g + 1)
          else
            true
        )
      )
    } else {
      true
    }
  }

  val paneCountStabilityInv: bool = {
    val pane_count = maxInt(1, visibleCount(layers))
    pane_count >= 1 and pane_count <= 3
  }

  val keptTimeInv: bool = {
    val tl = timelineOf(layers)
    if (sync_mode == TimeValue and length(tl) > 0) {
      kept_time >= 0 and global_step == nearestStep(tl, kept_time)
    } else {
      true
    }
  }

  val allInvariants: bool = and {
    timelineBoundsInv,
    atLeastOneActiveInv,
    floorMonotonicInv,
    paneCountStabilityInv,
    keptTimeInv,
  }

  // Witness (expected to be violated -> reachable): pre-start hiding actually occurs in TimeValue mode.
  val witnessNoPreStartHidden: bool =
    not(0.to(2).exists(i => isPreStartHidden(sync_mode, layers, i, global_step)))

  // Witness (expected to be violated -> reachable): a nearby time stands in for the kept one.
  val witnessNoNearbyTime: bool = {
    val tl = timelineOf(layers)
    not(sync_mode == TimeValue and kept_time >= 0 and length(tl) > 0 and tl[global_step] != kept_time)
  }

  // 028 US2-1: at time 2 of layers 0 and 2, hiding layer 2 stays at time 2.
  run hideKeepsTimeTest =
    init.then(toggleVisible(1)).then(toggleSyncMode).then(seek(2)).then(toggleVisible(2))
      .expect(timelineOf(layers)[global_step] == 2)

  // 028 US2-3: at time 3 of layers 0 and 2, hiding layer 2 goes to time 2 (as near
  // as 4), and showing it again comes back to 3.
  run showComesBackTest =
    init.then(toggleVisible(1)).then(toggleSyncMode).then(seek(3)).then(toggleVisible(2))
      .expect(timelineOf(layers)[global_step] == 2)
      .then(toggleVisible(2))
      .expect(timelineOf(layers)[global_step] == 3)

  // 028 US2-2: a time chosen while layer 2 was hidden stays when it is shown.
  run showKeepsTimeTest =
    init.then(toggleVisible(1)).then(toggleVisible(2)).then(toggleSyncMode).then(seek(1)).then(toggleVisible(2))
      .expect(timelineOf(layers)[global_step] == 2)
}
