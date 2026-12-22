// P3: 非同期ストリーミング読込 × スライダー連続操作のキャンセル・最新化同期モデル
// 検証対象:
//   1. No-Stale-Overwrite: 古い世代の計算結果が最新描画を上書きしない
//   2. Bounded-Queue: 連続スライダー操作でも待機キューは最新 1 件に畳み込まれる
//   3. Quiescence-Consistency: 処理が落ち着いたとき、描画結果は必ず最新スライダー位置と一致する
//
// 今の基準（2026-12-21、025 で追記）: ジョブの列は今もこのモデルに従う
// （`src/sync/job_queue.zig`。`src/cli/commands.zig` で使う）。GUI の再生の
// 要求の受け渡しは `specs/002-viewer-studio/playback.qnt`、読み込み・再読み込み・
// 先読み・キャッシュは `specs/025-quint-model-review/playback_reload.qnt` を見ること。

module streaming {
  pure val POSITIONS = 0.to(5)
  pure val MAX_EPOCHS = 20

  var latestEpoch: int
  var sliderPos: int

  var pendingEpoch: int
  var pendingPos: int

  // "idle" | "running" | "cancelling"
  var workerState: str
  var workerEpoch: int
  var workerPos: int

  var renderedEpoch: int
  var renderedPos: int

  action init = all {
    latestEpoch' = 0,
    sliderPos' = 0,
    pendingEpoch' = 0,
    pendingPos' = 0,
    workerState' = "idle",
    workerEpoch' = 0,
    workerPos' = 0,
    renderedEpoch' = 0,
    renderedPos' = 0,
  }

  // ユーザーがスライダーを動かす（最新 1 件に畳み込み、実行中ジョブにはキャンセル要求）
  action userMoveSlider(newPos: int): bool = all {
    latestEpoch < MAX_EPOCHS,
    newPos != sliderPos,
    latestEpoch' = latestEpoch + 1,
    sliderPos' = newPos,
    pendingEpoch' = latestEpoch + 1,
    pendingPos' = newPos,
    workerState' = if (workerState == "running") "cancelling" else workerState,
    workerEpoch' = workerEpoch,
    workerPos' = workerPos,
    renderedEpoch' = renderedEpoch,
    renderedPos' = renderedPos,
  }

  // アイドル状態のワーカーが最新の待機ジョブを取り出して実行開始
  action workerStart: bool = all {
    workerState == "idle",
    pendingEpoch > 0,
    workerState' = "running",
    workerEpoch' = pendingEpoch,
    workerPos' = pendingPos,
    pendingEpoch' = 0,
    pendingPos' = 0,
    latestEpoch' = latestEpoch,
    sliderPos' = sliderPos,
    renderedEpoch' = renderedEpoch,
    renderedPos' = renderedPos,
  }

  // キャンセルされずに完了したジョブのみ描画結果を更新
  action workerFinish: bool = all {
    workerState == "running",
    workerEpoch > renderedEpoch,
    workerState' = "idle",
    workerEpoch' = 0,
    workerPos' = 0,
    renderedEpoch' = workerEpoch,
    renderedPos' = workerPos,
    latestEpoch' = latestEpoch,
    sliderPos' = sliderPos,
    pendingEpoch' = pendingEpoch,
    pendingPos' = pendingPos,
  }

  // キャンセル要求を受けたワーカーが途中結果を破棄して即座にアイドルへ復帰
  action workerAckCancel: bool = all {
    workerState == "cancelling",
    workerState' = "idle",
    workerEpoch' = 0,
    workerPos' = 0,
    latestEpoch' = latestEpoch,
    sliderPos' = sliderPos,
    pendingEpoch' = pendingEpoch,
    pendingPos' = pendingPos,
    renderedEpoch' = renderedEpoch,
    renderedPos' = renderedPos,
  }

  action step = any {
    nondet p = POSITIONS.oneOf()
    userMoveSlider(p),
    workerStart,
    workerFinish,
    workerAckCancel,
  }

  // --- Invariants（不変条件） ---

  // 1. 描画世代は最新世代を超えず、負にもならない
  val renderedWithinBounds =
    0 <= renderedEpoch and renderedEpoch <= latestEpoch

  // 2. 待機キューは常に「空 (0)」または「最新世代のみ」（古いジョブが溜まらない）
  val boundedLatestOnlyQueue =
    pendingEpoch == 0 or (pendingEpoch == latestEpoch and pendingPos == sliderPos)

  // 3. 実行中（非キャンセル）のワーカーは常に最新世代を処理している
  val runningIsLatest =
    workerState == "running" implies (
      workerEpoch == latestEpoch and workerPos == sliderPos and pendingEpoch == 0
    )

  // 4. 静止状態（ワーカーがアイドルかつ待機ジョブなし）では、必ず最新スライダー位置が描画済み
  val quiescenceConsistency =
    (workerState == "idle" and pendingEpoch == 0) implies (
      renderedEpoch == latestEpoch and renderedPos == sliderPos
    )

  val allInvariants = and {
    renderedWithinBounds,
    boundedLatestOnlyQueue,
    runningIsLatest,
    quiescenceConsistency,
  }
}
