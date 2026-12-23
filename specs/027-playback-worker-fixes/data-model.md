# Data Model: 再生と読み込みのワーカーの不具合をまとめて直す

コードの行は分岐元 `8d96b59`。理由は [research.md](./research.md)。

## 1. 結果の印（`LayerCommitEntry.key`）

- 型は今と同じ `WorkerGpuKey`（世代・ステップ・断面の有無・面・スカラー）。
- 意味を、「この結果が描くはずのもの」にそろえる。見えていて開始しているレイヤーの結果には、メッシュつき・「GPU に載っている」・失敗のどれでも、その要求の `next_key` を入れる。
- 2 回目のロックで読み直した印（`LayerWorkItem.confirmed_gpu_key`）は、結果の組み立ての比べ（1163〜1170 行目）だけに使う。null でもよい。

### 1 回目のロックで「GPU に載っている」とする条件

今の条件（断面なし・送った記録あり・印が `flat_key` と同じ）に、`layer.stats.local_step` が描くステップ（`local_step`）と同じことを足す（FR-011）。違えば、キャッシュを引く今の道に進む。

## 2. 画面の側の受け取り（`receiveStudioResult`）

入力は、結果 1 つと、その要求の番号。レイヤーごとに、今の順（スロットの見せる・隠す → 中身 → 表示の形）で処理する。

| 結果 | 今の `gpu_keys` | 送った記録・印 | 出し直し |
|---|---|---|---|
| レイヤーが無い、または見えていない | — | 変えない（今と同じ） | しない |
| メッシュつき、転送できた | — | 両方を結果のものにする（今と同じ） | しない |
| メッシュつき、転送に失敗 | — | 印を消し、トースト（今と同じ） | しない |
| GPU に載っている | `key` と同じ | 送った記録を書く（今と同じ） | しない |
| GPU に載っている | `key` と違う、または無い | どちらも書かない | する |
| 読み込みの失敗 | — | トースト（今と同じ） | しない |

- 出し直しは、結果 1 つにつき多くて 1 回。その結果の番号が最新のときだけ、`ctrl.userUpdateViewportParams(ctrl.latestParams())` を呼ぶ。
- 表示の形の切り替えで転送し直す今の道（`need_wireframe_retry`）は変えない。両方が要るときも、呼ぶのは 1 回。

## 3. 2 回目のロック

1. 捨てるかを決める。次のどれかなら捨てる。
   - `ctrl.workerShouldAbort(req.epoch)` が真。
   - どれかのレイヤーが無い、または `seq_gen` が違う。
2. レイヤーを順に見る。無い・世代が違うレイヤーに当たったら止まる。
   - キャッシュへの put・`parse_count`・`setActiveSharedLocked`: 捨てるときも行う（今と同じ）。
   - `pre_start_hidden`・`raw_bbox`・`stats`: 捨てないときだけ書く。
3. `pending_auto_space_x`・範囲の和・断面の位置: 捨てないときだけ（今は、番号が古いだけのときにも行う）。
4. 捨てるなら `workerAbortStale` で終わる。

## 4. 全体のステップ数

### 時刻の一覧（`LayerManager.time_timeline`）

- `replaceSeq`・`removeAt`・`detachLayerInto`・`reinsertStashedLayer` は、並びを変えたあと、`global_step` を切り詰める前に `rebuildTimeTimeline` を呼ぶ。
- `rebuildTimeTimeline` は、確保に失敗したら一覧を空にする。
- `setVisible` は今のまま（消すだけ）。GUI は次の `refreshTimelineLocked` で作り直し、MCP は数えるときにその場で作る。

### `StudioLoader.refreshTimelineLocked(time_axis_id)`

- 時刻の値でそろえるときだけ働く。`scanLayerHeadsLocked` → `applyTimeAxisLocked` → `rebuildTimeTimeline` の順（ワーカーの 1 回目のロックと同じ）。`loader.mutex` を持って呼ぶ。

### 画面に渡す所

| 操作 | 数え直す所 | 数が変わったときの再生 |
|---|---|---|
| 見せる・隠す | 印とスロットを変えたあと、同じロックの中 | 続ける |
| 削除（レイヤー 0 以外） | `syncTimelineShapeLocked` | 続ける（ステップ番号でそろえるときは、今と同じく止まる） |
| 元に戻す・足す（レイヤー 0 以外） | `syncTimelineShapeLocked` | 止まる（今と同じ） |
| レイヤー 0 の削除・元に戻す | `resetPrimaryShapeLocked` | 止まる（今と同じ） |
| 再読み込み | 入れ替えのあと、`resetDatasetShape` の前。入れ替えで使っている時刻の軸を失ったレイヤーがあれば、全体の走査を頼み直す（どちらのそろえ方でも、頭を読んでから見る）。時刻の値でそろえていて、それが見えているときは、数え直さず、前に渡した数のまま（`StudioLoader.total_after_scan`。research.md R5 の 2 段目の例外） | 続ける（今と同じ） |
| 結果の受け取り | `studioShapeSyncLocked`（`StudioShapeSync.total_steps`） | 続ける |

- `StudioLoader.total_after_scan`: 再読み込みが立て、ワーカーが全体の走査を終えたとき（と、レイヤー 0 の削除・元に戻すで走査の印を消すとき）に下ろす。立っている間、時刻の値でそろえていれば、`syncTimelineShapeLocked` と再読み込みは数を渡し直さない。
- `StudioShapeSync.total_steps`: 時刻の値でそろえるときだけ、受け取ったときに数えた数を入れる。`applyStudioShapeSync` が、画面に渡してある数と違うときだけ渡し直す。同じ数なら何もしないので、繰り返さない。

### 選んでいる時刻（`StudioLoader.kept_time`: ステップと時刻の 1 組、または無し）

| 関数 | すること |
|---|---|
| `chosenTimeLocked(step)` | 並びを変える前に、選んでいる時刻を返す。控えのステップが `step` と同じなら控えの時刻、違えば一覧の時刻。ステップ番号でそろえるとき、軸の時刻が無いとき、走査を待つ間に動かしたステップでは null |
| `stepForTimeLocked(time, step)` | 一覧を作り直したあとに、`time` にいちばん近いステップを返し、控えを書き直す。`time` が null なら `step` のまま、控えは無し。走査を待つ間は、`step` のまま時刻だけ控える |
| `noteStepMoved(step)` | 利用者か再生がステップを動かしたとき、控えのステップと違えば控えを捨てる |
| `timelineHasShownAxisLocked()` | 一覧が、選んだ名前の軸で数えたものか。名前が無いときは、見えているレイヤーに番号でない軸があるか。連番で代えているとき、ワーカーがまだ軸を当てていないとき、何も見えていないときは偽 |

- 渡す所は、上の表と同じ。`syncTimelineShapeLocked` は、数が同じでもステップが変われば渡し直す（再生は続ける）。結果の受け取りでは、`StudioShapeSync.step` で渡す。
- 控えを消すのは、データを開いたとき、「時刻の同期」か時刻の軸を切り替えたとき、再読み込みでファイルの名前からステップを選んだとき、ステップを動かしたとき。最後のレイヤーを消したときは、ステップ 0 と時刻の組にして残す（元に戻したときのため）。
- 控えを使うのは画面のスレッドだけ。

### 時刻の探し直し（`DatasetSequence`）

| 印 | 意味 |
|---|---|
| `whole_scanned` | `scanTimeSources`（全体の走査）を済ませた |
| `needs_time_scan` | 再読み込みで、走査を済ませた一覧と入れ替わり、使っている時刻の軸を失った。`scanTimeSources` が消す |

- `requestLostTimesLocked` は、`needs_time_scan` のレイヤーがあれば走査を頼み、それが見えていて時刻の値でそろえていれば、数を待たせる（`total_after_scan`）。再読み込み・レイヤー 0 の削除・元に戻す、で呼ぶ。
- 待つ間に画面へ渡す数は、前に渡した数（`totalStepsLocked`）。

### 要求の終わり方（`PlaybackController`）

| 終わり方 | 使うとき | 済ませた印（`rendered_req`） |
|---|---|---|
| `workerFinishCommit(req, payload)` | 結果ができた | 最新の要求なら進める |
| `workerFinishEmpty(req)` | レイヤーが無く、読み込むものが無い | 最新の要求なら進める |
| `workerAbortStale()` | 古くなった要求を捨てる | 進めない（次に最新の要求を取る） |

## 5. 番号をロックの中で進める操作

### 「時刻の同期」の切り替え（`StudioLoader.setTimeSyncLocked(ctrl, mode)`）

- `loader.mutex` を持って呼ぶ。そろえ方を変え、数え直し、`ctrl.resetDatasetShape` を呼ぶまでを、ロックを放さずに行う。渡す値（ステップ・数・スカラーの数・軸の数）は今と同じ。

### 時刻の軸の切り替えとレイヤーの追加（`setTimeAxisLocked(ctrl, id)`・`appendLayerLocked(ctrl, new_seq, name, source_path)`）

- どちらも `loader.mutex` を持って呼び、番号を進めるまでをロックを放さずに行う。ファイルを開くのは、今と同じくロックの外。

## 6. 割り込みの口（`StudioWorkerCtx.test_hook`）

- 試験のビルドでは `?StudioWorkerTestHook`（既定は null）、ほかのビルドでは `void`。
- `parsed`: 解析と番号の確かめのあと、2 回目のロックの前。`locked`: 2 回目のロックと番号の確かめのあと、結果の組み立ての前。どちらもロックを持っていない。

## 7. モデル（`playback_reload.qnt`）

- 足すもの
  - `Entry.key`（世代とステップ）、`slice_on`（はじめに 1 回選ぶ）、`initWith(named, slice)`。
  - `Layer.info`: 統計と範囲が、どのステップのものか（無ければ -1）。値そのものは表さない。
  - 不変条件: `convergenceInv`・`alreadyKeyInv`・`uploadRecordInv`・`lock2FreshInv`・`infoInv` を `allInvariants` に入れる。
  - 決め打ちの流れ: `issue32Test`・`issue32SliceTest`・`issue33Test`・`infoStepBackTest`。
- 変えるもの
  - `uiTakeResult`: 2 節の表のとおり。
  - `workerLock2`: 番号が古ければ捨てる。キャッシュと `act` は今と同じ。捨てないときだけ `info` を書く。`stale_epoch_cached` の数え方を合わせる。
  - `snapItem`: 「GPU に載っている」とする条件に、`info` が描くステップと同じことを足す（1 節）。`slice_on` のときは「GPU に載っている」としない。`toggleVisible`: `slice_on` のときも番号を進める。
- 消すもの: `knownViolationConvergence`・`knownViolationNullGpuKey`・`unwrapsNull`・`null_key_unwrap`。
- 範囲の外として冒頭に書くもの: 時刻の一覧とステップ数、統計と範囲の値（どのステップのものかだけを表す）、読み込みと転送の失敗、面の位置、番号をロックの外で進める操作（見せる・隠す、表示の形、スカラー）の途中の隙間、レイヤーの操作と一緒に選び直したステップ（R12）。
