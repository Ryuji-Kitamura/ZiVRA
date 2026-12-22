# Data Model: Quint のモデルを今の動きに合わせて見直す

モデルの名前・状態・動作・不変条件・witness と、対応するコードの場所。名前は実装で変えてよいが、変えたら tasks.md の記録に書く。コードの行は `993da9a` のもの。

## 1. `playback_reload.qnt`（US1、FR-001・FR-002）

### 1.1 定数（research.md R3）

- `LAYERS`: レイヤーの位置 0・1。`IDS`: id は 0〜2（0 はレイヤー 0、1・2 はレイヤー 1 に使う）。
- `GLOBAL_STEPS = 3`。`MAX_GEN = 3`。`BUDGET = 4`。
- `SIZE(layer, local)`: レイヤー 0 は 1・2・5、レイヤー 1 は 2・3。上限の半分（2）より大きいメッシュは、先読みの 2 つの確かめ（直前のメッシュ、解析したもの）で飛ばされる（research.md R3）。
- `localStep(sync, layer, g)`: 時刻の値でそろえるとき、レイヤー 1 は `g == 0` でまだ始まっていない（無し）、ほかは `g - 1`。ステップでそろえるときは `min(g, count - 1)`。レイヤー 0 はどちらも `g`。

### 1.2 状態

- レイヤー（`LayerManager`）: 位置ごとに `present`・`id`・`gen`（`seq_gen`）・`visible`・`active_shared`（今のメッシュの `{gen, local}`。先読みの直前のメッシュの大きさの確かめに使う。`studio_host.zig` 289〜298 行目）・`uploaded`（送った記録）。消したレイヤー 1 を戻すための `stash`（id と gen）。そろえ方 `sync`（`Step`・`Time`）。
- コントローラ（`playback_controller.zig`）: `latest`（epoch・step）、`active`（epoch）、`worker_state`（`Idle`・`Busy`）、`rendered_epoch`、`pending`（有無・epoch・中身）、`is_playing`、`loop`。
- キャッシュ（`StepLruCache`）: 鍵 `{id, gen, local}` から `last_use` への対応と、`used`（大きさの合計）。`tick`（使った順の数）。
- GPU の印（`gpu_keys`）: id から `{gen, local}`。画面（GPU のスロット）: 位置ごとに `{id, gen, local, shown}`。
- ワーカーのスレッド（research.md R4）: 段 `t_phase`（`TIdle`・`TSnap`・`TParsed`・`TLocked`（2 回目のロックのあと、コミットの前）・`PCollected`・`PParsed`）、1 回目のロックで写したもの（レイヤーごとの id・gen・local・pre_start・キャッシュにあったか・`already_on_gpu`）、要求の epoch。
- 確かめ用の印（不変条件と witness のためだけ）: 世代の古い結果を捨てた、epoch だけが古い結果をキャッシュに入れた、先読みが使われた、先読みが途中で止まった、再読み込み中に解析が終わった、同じ鍵の `put`、など。印は、その動作のガードと同じ式にせず、動作の前後の状態から決める（research.md R7）。

### 1.3 動作（コードの場所）

- 画面の側（UI のスレッド。1 つの動作は不可分）
  - `selectStep(g)`・`playbackTick`: epoch を 1 つ進める（`bumpLatestLocked`、`playback_controller.zig` 222〜234 行目）。再生の刻みは、画面の側で結果を受け取る前に動く（`studio_host.zig` 10617・10621 行目）。
  - `togglePlay`・`toggleLoop`: 再生と繰り返しの印だけを変え、epoch は進めない（`playback_controller.zig` 380〜405 行目）。
  - `toggleVisible(l)`: 印を変え、隠すときは GPU の印を消し、スロットの表示をすぐ変える。epoch を進めるのは、表示に戻すとき・断面を出しているとき・時間軸に名前があるときだけ（`studio_host.zig` 3070〜3087 行目）。
  - `toggleSync`: `resetDatasetShape` で、`pending` を捨て、再生を止め、ステップを選び直し、epoch を進める（3185〜3192 行目）。
  - `reload`: フォルダで開いたレイヤー（モデルでは、選んだ 1 つか 2 つ）をまとめて替える。それぞれの GPU の印とキャッシュを消し、`gen` を 1 つ進め、`pending` を捨て、epoch を進め、再生中なら再生を戻す（`reloadFolderLayers`、2572〜2740 行目）。スロットの中身はそのまま（次のコミットまで古い世代のメッシュが出る。2743〜2757 行目）。
  - `removeLayer1`: GPU の印とキャッシュを消してから外し、epoch を進める。全体のステップ数が変わらないときは `pending` を捨てない（`removeLayerAt`、534〜558 行目、618〜627 行目）。
  - `restoreLayer1`: 同じ id と gen で戻し、全レイヤーの GPU の印と送った記録を消す（578〜579 行目）。`addLayer1`: 新しい id で足す。
  - `uiTakeResult`: `pending` を受け取り、id で見つかるレイヤーにだけ書く。メッシュがあれば送って GPU の印を書き、`already_on_gpu` なら送った記録だけを書く（10621〜10667 行目）。epoch と gen は確かめない。
- ワーカーのスレッド
  - `workerStart`: コントローラが `Idle` で `rendered_epoch < latest.epoch`、スレッドが `TIdle` のとき（`workerWaitAndStart`）。
  - `workerSnapshot`: 1 回目のロック（897〜993 行目）。GPU の印が今のステップと同じなら `already_on_gpu` にして解析しない（966〜972 行目）。
  - `workerParse`・`workerAbortEpoch`: ロックの外。epoch が進んでいれば止める（998〜1043 行目）。
  - `workerLock2`: 2 回目のロック。レイヤーを順に見て、id か gen が違えばそこで止める。それより前のレイヤーは、新しく解析したものをキャッシュに入れ、今のメッシュを書き換える（1049〜1116 行目）。epoch はこの中で確かめない。
  - `workerCommit`: epoch が最新なら `pending` に置く（`workerFinishCommit`）。
  - `prefetchCollect`・`prefetchParse`・`prefetchLock2`・`prefetchSkip`: 1 回の読み込みのあとに必ず通る（`studioWorkerMaybePrefetch`、1216〜1341 行目）。始める条件と、レイヤーごとに飛ばす条件は spec の「調べたこと」のとおり。始め（1218 行目）、解析の途中と後、2 回目のロックの中（1324 行目）で epoch を確かめる。

- 実装のあとの追記（2026-12-22）: モデルを作るときに、コードと照らして次を足した・直した。
  - スレッドの段に `TStarted`（要求を取ってから 1 回目のロックまで）と `PReady`（読み込みのあと、先読みの前）を足して 8 段にした。この 2 つの間にも画面の側が割り込めるため。
  - `dropStash`: 消したことを知らせる表示が消えると、戻すための退避も捨てる（`studio_host.zig` 10613〜10615 行目）。`axis_named`: 隠したときに epoch が進むか（3084 行目）を、始めに 1 度だけ選ぶ。ほかに `next_id`・`loop_on`（`loop` は Quint の予約語）、直前の動作の名前 `last` と動作の前の状態の写し `prev`。
  - `already_on_gpu` は、GPU の印が同じだけでなく、送った記録があることも条件（948・966 行目）。コミットの中身は、2 回目のロックで読み直した GPU の印を使い、解析したレイヤーも、読み直した印が同じならメッシュ無しにする（1087・1163〜1170 行目）。
  - 先読みの直前のメッシュは、まずキャッシュの中でそのレイヤーの最も新しく使ったもの、無ければ今のメッシュ（289〜298 行目）。先読みする次のステップは、`latest` ではなく、終わった読み込みのステップから決める（1222 行目）。先読みの 2 回目のロックは、世代の古いレイヤーだけを飛ばしてほかは続ける（読み込みの側は全体を止める）。
  - モデルで表していないこと: 時刻の値でそろえるとき、全体のステップ数は見えているレイヤーだけで決まる（`layer_manager.zig` 1154 行目）。レイヤー 0 を隠すと数が変わるが、モデルでは変えない（モデルの冒頭に書いた）。画面の側の動作は 1 つずつ不可分にしたので、隠したあとロックの外で epoch を進めるまでの隙間は表していない。

### 1.4 不変条件（FR-002）

| 名前 | 中身 |
|---|---|
| `noStaleGenCacheInv` | キャッシュの鍵の `{id, gen}` は、どれも今あるレイヤーの `{id, gen}` と同じ（消すときに消し、戻したときは同じ id と gen なので入ってよい） |
| `noStaleGenGpuInv` | GPU の印の `{id, gen}` は、今あるレイヤーの `{id, gen}` と同じ（スロットの中身は、再読み込みの直後に古い世代が残るので、ここには入れず、`convergenceInv` で落ち着いたときに確かめる） |
| `noStaleGenPendingInv` | `pending` の中身のうち、今ある id のものは、今の gen と同じ |
| `noStaleEpochCommitInv` | `pending` を置いた動作の直前の `latest.epoch` が、`pending` の epoch と同じ（前後の状態から決める） |
| `prefetchNonIntrusiveInv` | 先読みの動作の前後で、`latest`・`active`・`rendered_epoch`・`pending`・画面が変わらない（印ではなく、状態を前後で比べる形にする。research.md R7） |
| `hiddenInv` | 落ち着いたら、スロットに出ているレイヤーは、見えていて、`latest.step` で始まっている（表示を戻した直後とそろえ方を変えた直後は、次のコミットまで古いメッシュが出るので、落ち着いたときだけにする） |
| `cacheBoundedInv` | `used <= BUDGET`、かつ `used` はキャッシュの大きさの合計と同じ |
| `convergenceInv`（`allInvariants` に入れない。下の注） | 落ち着いたら（コントローラが `Idle`、`rendered_epoch == latest.epoch`、`pending` が無い、スレッドが `TIdle`）、見えていて始まっているレイヤーの画面は、`latest.step` のローカルのステップと今の gen |
| `boundsInv` | ステップと gen が範囲の中 |
| `noSameKeyPutInv` | すでにある鍵への `put` は起きない（ワーカーのスレッドは 1 つで、`put` の前に同じ回の 1 回目のロックで無いことを確かめているため。research.md R8） |

注: `convergenceInv` は、research.md R9 の流れで今のコードでは破れるので、`allInvariants` には入れず、`knownViolationConvergence` の名前でモデルに残す。`quint run --invariant=knownViolationConvergence` で違反の流れを出し、記録に書いて issue の候補にする。コードが直ったら `allInvariants` に戻す（利用者が案 A を選んだ。2026-12-21）。ほかにも今のコードで破れる不変条件が見つかったときは、同じ扱いにする。

注（実装のあとに追記、2026-12-22）: research.md R9 の 2 つ目も届いたので、`knownViolationNullGpuKey`（2 回目のロックのあとのコミットで、`already_on_gpu` のレイヤーの GPU の印が無い。1144 行目の `.?`）を足した。同じく `allInvariants` には入れない。

### 1.5 witness

- `witnessNoStaleGenDrop`: 2 回目のロックで、世代が古いので捨てる流れ。
- `witnessNoStaleEpochCached`: epoch だけが古い結果がキャッシュに入る流れ（spec の「調べたこと」の 015 の 3 つ目）。
- `witnessNoPrefetchUsed`: 先読みしたものが次の読み込みで使われる流れ。
- `witnessNoPrefetchAbort`: 先読みが途中で止まる流れ。
- `witnessNoReloadMidParse`: 解析の途中で再読み込みが起きる流れ。
- `witnessNoPreStartSkip`: 時刻の値でそろえて、まだ始まっていないレイヤーを先読みで飛ばす流れ。
- `witnessNoOversizedClear`: 上限より大きいステップでキャッシュが空になる流れ。
- `witnessNoPartialLock2`: 2 回目のロックで、前のレイヤーを書き換えてから後ろのレイヤーで止まる流れ（#16 の 2 つ目）。
- `witnessNoPrefetchPrevTooBig`: 直前のメッシュが上限の半分より大きいので、先読みで飛ばす流れ。
- `witnessNoPrefetchParsedTooBig`: 解析したメッシュが上限の半分より大きいので、2 回目のロックで入れない流れ。
- `witnessNoAlreadyOnGpu`: `already_on_gpu` でメッシュ無しの結果をコミットする流れ。

## 2. `export_fallback.qnt`（US2、FR-003・FR-004）

### 2.1 008 から変えること

- 段 `phase`: 008 の `Idle`・`Frames`・`Finishing`・`Aborting`・`Done` に、`Settings`（書き出しの設定の画面）・`ConfirmFallback`・`Quit` を足す。`Idle` はモーダルが何も開いていない状態にする。
- `attempt`: `Video`・`Png`（008 の `Primary`・`Fallback` を言い換える）。
- `abort_reason`: 008 の `WriteError` を、`EncodeError`（確かめの画面へ）と `WriteError`（失敗）に分ける（research.md R5）。`EncodeError` は、ffmpeg が失敗した（書きかけを消す）、途中で見つからなくなった、エンコーダが使えない、の 3 つ。書きかけを消すのは、ffmpeg が失敗したときだけ（`video_exporter.zig` 350〜354 行目。ほかの 2 つは書きかけを作らない）。
- 足す変数: `dest_ok`（出力先の確かめの結果。ffmpeg の確かめより先に行う。`studio_host.zig` 2993 行目）、`ffmpeg_ok`（描く前の確かめの結果。書き出しを始めるときに選ぶ）、`prompt_ok`（確かめの画面の中身を作れたか。作れなければ失敗の画面。3573 行目）、`on_disk`（出力先に残っている枚数か書きかけの有無）、`confirm_reason`（`Precheck`・`Midway`）、`video_partial`（書きかけの動画がある）、`png_started_by_user`（PNG の書き出しが、確かめの画面で選んで始まった）、`reloads_while_busy`（書き出し中か確かめの画面の間に再読み込みが始まった数）。
- 消すもの: `can_fallback` と、`joinAfterAbort` の自動の切り替えの枝、`witnessNoFallbackSuccess`。

### 2.2 動作

- `openSettings`（`Idle` → `Settings`）、`submit`（`Settings` → ffmpeg が使えれば `Frames`（`Video`）、使えなければ `ConfirmFallback`（`Precheck`、0 枚））。PNG を設定で選んでいたときは、そのまま `Frames`（`Png`）。
- 008 の `Frames`・`Finishing`・`Aborting` の動作はそのまま。`joinAfterAbort` は、`EncodeError` で `Video` なら書きかけを消して `ConfirmFallback`（`Midway`）、ほかは失敗。
- `confirmAccept`（`ConfirmFallback` → `Frames`（`Png`）、数は 0 から）、`confirmDismiss(how)`（`how` は［やめる］・`×`・スクリム・Esc。`Settings` へ）、`windowCloseInConfirm`（`Quit`）。
- `pressF5`: どの段でも押せる。再読み込みが始まるのは `Idle` のときだけ。モーダル（設定の画面・確かめの画面）が開いているときは、メニューのコマンドとして受け付けない（`studio_host.zig` 1821〜1826・1856〜1860 行目）。`reloadFolderLayers` も、書き出し中と確かめの画面では何もしない（2579 行目）。書き出し中は 008 と同じく入力として捨てる。Esc・Space・矢印はモーダルの間も通る（1830〜1843 行目）が、このモデルでは Esc だけを表す。

### 2.3 不変条件（FR-004）

- 008 から持ち越す: `noStaleInputInv`・`closeDeferredInv`・`progressBoundsInv`・`finishingInv`・`shownMonotonicInv`・`resultInv`・`helperJoinInv`。
- 足す
  - `noSilentFallbackInv`: `attempt == Png` で書き出しているなら、設定で PNG を選んだか、確かめの画面で選んだ（`png_started_by_user`）。
  - `confirmOnlyForEncodeInv`: `ConfirmFallback` に入ったのは、描く前の確かめで使えなかったか、`EncodeError` のときだけ。
  - `noPartialVideoInv`: `ConfirmFallback`・`Quit` では、書きかけの動画が無い。`Settings`・`Idle` では、描画の失敗（`RenderError`）のあとを除いて、書きかけの動画が無い（下の注を参照）。
  - `noReloadWhileBusyInv`: `reloads_while_busy == 0`。
  - `quitWritesNothingInv`: 確かめの画面から `Quit` に来たとき、出力先に何も残っていない（`on_disk` が空。途中の失敗のあとは、書きかけを消しているか、作っていない）。
  - `precheckFirstInv`: 動画を描くのは、出力先と ffmpeg の確かめが両方通ったあとだけ。描く前の確かめの画面は、出力先の確かめが通ったあとにだけ出る（出力先 → ffmpeg の順。`studio_host.zig` 2993〜3001 行目）。
  - `dismissToSettingsInv`: 確かめの画面を［連番PNG で書き出す］以外の方法で閉じたら、設定の画面に戻る（FR-004）。
- 注（2026-12-22、実装のあとに追記）: 描画が途中で失敗した動画は、ffmpeg を止めるだけで書きかけを消さない（`src/media/frame_sink.zig` 353〜364・577〜581 行目。消すのは `video_exporter.zig` 351 行目の `ffmpeg_failed` の枝だけ）。そのため、上の 2.3 の最初の書き方（`ConfirmFallback`・`Settings`・`Idle` のどこでも書きかけが無い）は今のコードで破れる。この書き方は `knownViolationNoPartialVideo` として `allInvariants` の外に残し、`noPartialVideoInv` は描画の失敗のあとを除いた形にした（利用者と決めた案 A）。コードが直ったら、`noPartialVideoInv` をもとの書き方に戻す。
- 変数の追加（実装のあとに追記）: 2.1 の変数に加えて、`chosen`（設定で選んだ形式）・`fail_kind`（書き込み側が見た失敗）・`last_dismiss`（確かめの画面の閉じ方）・`f5_pressed`・`f5_in_export`・`f5_in_confirm`・`reloads` を足した。`abort_reason` には 008 の `RenderError` も残る。結果の画面を閉じると、成功なら `Idle`、失敗なら `Settings` に戻る（`src/ui/studio_overlay.zig` 1276〜1291 行目。008 はどちらも `Idle`）。

### 2.4 witness

- 008 から持ち越す: `witnessNoSuccess`・`witnessNoFailure`・`witnessNoDeferredClose`・`witnessNoFullQueue`・`witnessNoLateInput`。
- 足す: `witnessNoPrecheckConfirm`（描く前に分かる）、`witnessNoMidwayConfirm`（途中で失敗する）、`witnessNoPngAfterConfirm`（PNG を選んで書き出しが終わる）、`witnessNoEscBack`（Esc で設定の画面に戻る）、`witnessNoF5Ignored`（書き出し中と確かめの画面の両方で F5 を押す）、`witnessNoReloadIdle`（`Idle` で再読み込みが始まる。`noReloadWhileBusyInv` が、再読み込みに届かないから通るだけにならないため）、`witnessNoQuitFromConfirm`（途中の失敗の確かめの画面から `Quit` に来る。`quitWritesNothingInv` のため）。
- `witnessNoPngAfterConfirm` は届きにくい（12 回で 15〜38 秒、約 6 万〜14 万本）。このモデルだけ、witness の上限を 100 万本にする（利用者と決めた案 A。T021）。

## 3. 既存のモデルの案内（FR-005・FR-006）

冒頭のコメントに足す。動作・不変条件・witness は変えない。

| モデル | 今の基準か | 冒頭に書くこと |
|---|---|---|
| 001 `streaming.qnt` | 一部（ジョブの列） | `src/sync/job_queue.zig` が今も従っている（5 か所。`src/cli/commands.zig` 965 行目で使う）。GUI の再生と読み込みは、002 の `playback.qnt`（コントローラ）と 025 の `playback_reload.qnt`（読み込み） |
| 002 `playback.qnt` | コントローラは今も基準 | `playback_controller.zig` が従うと書いている。読み込み・キャッシュ・先読みは 025 の `playback_reload.qnt` |
| 003 `ui_viewport.qnt` | ビューポートの要求は今も基準 | `playback_controller.zig` が従うと書いている。画面の部品の重なりと Esc の順は 013 の `ui_shell.qnt` |
| 005 `layer_sync.qnt` | 一部（外観・書き出しの描き直し・ステップの頭打ち・複数レイヤーの同期の描画） | コードが今も指している範囲（外観、書き出しの描き直し、ステップの頭打ち、`atomicMultiLayerSyncInv`。`src/` の 12 か所）を書く。読み込み・コミット・再読み込み・先読みの後継は 025 の `playback_reload.qnt`（利用者が案 A を選んだ。2026-12-21） |
| 008 `export_progress.qnt` | 一部（書き込み側のスレッドの止め方 `helperStop`。`src/media/frame_sink.zig` が指している） | 自動の切り替えは今は無い。書き出しの流れの後継は 025 の `export_fallback.qnt`。違う点は 2.1 |
| 011 `ui_shell.qnt` | 違う（ただし `src/ui/studio_overlay.zig` の 011 の試験が今も指している） | 後継は 013 の `ui_shell.qnt` |
| 012 `reload.qnt` | 一部（選び直し `findStep`・`reselectInv`） | `reload.zig` が今も指している。ロックとキャッシュの前提は 015 で変わり、後継は 025 の `playback_reload.qnt` |
| 013 `ui_shell.qnt` | 今の基準 | 変えない |
| 015 `fast_playback.qnt` | 違う（件数の上限、1 つのレイヤー） | 後継は 025 の `playback_reload.qnt`。違う点は spec の「調べたこと」 |
| 018 `time_sync.qnt` | 今の基準（時間軸とそろえ方） | 変えない（#20 と FR-005・FR-006 に挙がっていないため） |
