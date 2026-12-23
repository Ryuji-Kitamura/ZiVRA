# Tasks: 再生と読み込みのワーカーの不具合をまとめて直す

**Input**: Design documents from `/specs/027-playback-worker-fixes/`

**Prerequisites**: plan.md、spec.md、research.md（R1〜R11）、data-model.md、quickstart.md

**Tests**: spec の FR-009 が自動の試験を求めているので、各ストーリーの中で、試験を先に書いて、直す前のコードで失敗することを確かめてから直す。

**Organization**: ユーザーストーリーごとにまとめる。US1〜US3 は同じワーカーの流れ（`src/studio/studio_host.zig`）を触るので、この順に進める。US4 の `layer_manager.zig`・`server.zig` の分と、US5 のモデルは別のファイルなので、並べて進められる。

## Format: `[ID] [P?] [Story] Description`

- **[P]**: 別のファイルで、終わっていないタスクに頼らないので、並べて進められる。
- **[Story]**: US1〜US5。
- 行番号は分岐元 `8d96b59` のもの。直すとずれるので、名前と中身で探す。
- 箱の中で流すときは、scratchpad の台本 `zwt.sh <ボリューム> <コマンド>` を使う（作業ツリーを読み取りだけで渡す。枠は 2 つ。作業ツリーに `.zig-cache` のフォルダが要る）。
- 足す試験の名前は `027` で始め、どの US のどの番号かを入れる。`zig build test -Dtest-filter="027"` で、足した分だけを流せる。
- 今ある試験は書き換えない（SC-005）。書き換えないと通らないものが出たら、先に進まず、理由を記録に書いて相談する。
- 試験の数・仕事の数などの値は、比べる相手（T001・T005 の基準）と並べて、末尾の「記録」に書く。

---

## Phase 1: Setup

- [X] T001 直す前の基準を取る: 作業ツリー（コードは `8d96b59` のまま）で `zig build test --summary all` を箱の中で流し、通った数と時間を記録に書く。`run test cached` の行は合計に入らないので、`cached` の分を足した数（933 件の見込み）で書く。

---

## Phase 2: Foundational（どのストーリーの試験も使う口。動きは変えない）

- [X] T002 `src/studio/studio_host.zig` の `StudioWorkerCtx`（760 行目あたり）に、割り込みの口 `StudioWorkerCtx.test_hook`（data-model.md 6 節）を足し、`studioWorkerRun` の 2 か所（1040 行目の確かめのあとと、1119 行目の確かめのあと）から呼ぶ。今ある `StudioWorkerCtx{ .ctrl, .loader }` の書き方は、変えずに通ること。
- [X] T003 `src/studio/studio_host.zig` のイベントループの受け取り（10624〜10697 行目）を、関数 `receiveStudioResult`（data-model.md 2 節）に移し、イベントループから呼ぶ。トーストは `StudioText.toast` に替える。この時点では中身を変えない（「GPU に載っている」の比べは T011）。戻り値で、転送した回数と、要求を出し直したかを返す（T005 と US2 の 4 が使う）。
- [X] T004 `src/studio/studio_host.zig` に、027 の試験の道具を足す（research.md R7）。環境は `GuiExportTestEnv`、操作は `testT087Act` を使う。
  - ワーカーを 1 回流す（割り込みの口つき）、結果を 1 つ受け取る（`receiveStudioResult` と、イベントループの受け取りのあとの `catalog.refreshLocked`・`studioShapeSyncLocked`・`applyStudioShapeSync`・`setTimeAxis`）、落ち着くまで回す（上限の回数を超えたら失敗にする）。
  - 転送を失敗させて受け取る（結果の `shared` を外し、片付けの前に戻す）。
  - データ: 時刻がファイルの頭にあるもの（今の `test012WriteStep`）、時刻がメッシュの後ろにあるもの（頭の走査では見つからないことを試験の中で確かめる）、スカラーの最大がステップごとに違うもの。
- [X] T005 仕事の数の基準を取る（SC-006。quickstart.md 2 の最後）: `src/studio/studio_host.zig` に、食い違いの起きない再生（レイヤー 1 つと 2 つ、ステップを順に進めて 1 周）で、要求の番号の進み・`parse_count`・キャッシュの当たり・転送の数を固定する試験を足す。直す前のコードで通る値を固定し、記録に書く。キャッシュの当たりは `StepLruCache.hit_count` で数える。
- [X] T006 `zig build test` を流し、T001 の数に T005 の試験が加わるだけであることを確かめる。

**Checkpoint**: 動きは何も変わっていない。どのストーリーの試験も書ける。

---

## Phase 3: User Story 1 — 読み込みの途中で GPU の印が消えても、アプリが落ちない（Priority: P1）🎯 MVP

**Goal**: 印を null のまま開く所を無くす（FR-001）。

**Independent Test**: `zig build test -Dtest-filter="027 US1"`。

- [X] T007 [US1] `src/studio/studio_host.zig` に US1 の試験を足し、直す前のコードで `attempt to use null value` で落ちることを確かめて、記録に書く。
  - US1 の 1・3: `parsed` で、本物の操作（`.layer_toggle_visible`）でレイヤーを隠す。時刻の軸の名前あり・なしの両方、レイヤー 2 つ。落ちず、隠したレイヤーのスロットは描かれず、もう 1 つは選んだステップを描く。
  - US1 の 2: そのあと見せると、選んだステップを描く。`parsed` の中で隠してすぐ見せた場合も、落ちずに選んだステップを描く（spec の Edge Cases。描くところは T011 のあとに通る見込み）。
  - US1 の 4: `parsed` で、古い結果の転送を失敗させる。落ちない。
- [X] T008 [US1] `studioWorkerRun` の結果の組み立て（1129〜1200 行目）で、`LayerCommitEntry.key`（data-model.md 1 節）に、見えていて開始しているどのレイヤーでも `next_key` を入れる。`confirmed_gpu_key.?`（1144 行目）を無くし、`LayerWorkItem.confirmed_gpu_key` は data-model.md 1 節のとおり比べだけに使う（research.md R2）。
- [X] T009 [US1] `zig build test -Dtest-filter="027"` で US1 の試験が通り、T005 の数が変わらないことを確かめる。`src/studio/studio_host.zig` で、ほかに `gpu_keys` の値を `.?` で開く所が無いことを grep で確かめ、記録に書く。

**Checkpoint**: 落ちない（#33）。転送に失敗したあとに選んだステップへ追いつくところは US2。

---

## Phase 4: User Story 2 — 前のステップに戻すと、表示がそのステップに追いつく（Priority: P1）

**Goal**: 受け取りで今の印と比べ、違えば 1 回だけ出し直す（FR-002・FR-003）。

**Independent Test**: `zig build test -Dtest-filter="027 US2"`。

- [X] T010 [US2] `src/studio/studio_host.zig` に US2 の試験を足し、GPU の印が 1・送った記録が 0 のまま落ち着いて失敗することを確かめて、記録に書く。
  - US2 の 1: 断面なし、`parsed` で古い結果を受け取る。
  - US2 の 2: 断面あり、`locked` で古い結果を受け取る。
  - US2 の 3: レイヤー 2 つで、前へ・次へ・スライダーを混ぜた決めた並び。落ち着いたあと、どのレイヤーも印と送った記録が選んだステップ。
  - US2 の 4: 断面ありの流れで、増えた仕事が、要求 1 回・転送 1 回・解析 0 回（キャッシュにあるとき）。断面なしの流れは「まで」で見る（T016 のあとは、要求を出し直さずに落ち着く。research.md R8）。食い違っていないレイヤーは転送しない。もっと新しい要求があるときは出し直さない。
  - US1 の 4 の続き: 転送の失敗のあと、落ち着いたら選んだステップを描く。転送が失敗し続けても、要求の番号が増え続けない。
- [X] T011 [US2] `receiveStudioResult` の「GPU に載っている」の結果の扱いを、data-model.md 2 節の表のとおりにする（research.md R2）。比べるのは `LayerCommitEntry.key`（data-model.md 1 節）と今の `gpu_keys`。呼ぶ側から、その要求の番号を渡す。
- [X] T012 [US2] `zig build test -Dtest-filter="027"` で US1・US2 の試験が通り、T005 の数が変わらないことを確かめる。

**Checkpoint**: #33 と #32 が直っている。ここで、利用者に途中の結果を見せる。

---

## Phase 5: User Story 3 — 古くなった読み込みの結果で、レイヤーの情報が書き換わらない（Priority: P2）

**Goal**: 捨てる結果で書き換えない（FR-004）。落ち着いたあとの統計と範囲を、描いているステップのものにする（FR-011）。

**Independent Test**: `zig build test -Dtest-filter="027 US3"`。

- [X] T013 [US3] `src/studio/studio_host.zig` に US3 の試験を足し、直す前に失敗する値を記録に書く（1〜3・5。4 は直す前から通る）。
  - US3 の 1〜3: `parsed` で、番号を進める・2 番目のレイヤーを再読み込みする・「時刻の同期」を切り替える。再読み込みはフォルダのレイヤーを全部入れ替えるので、2 番目だけの世代を変えるために、1 番目はファイルで、2 番目はフォルダで開く。比べる相手は、`parsed` の時点の値（research.md R3 の「試験の注意」）。`pending_auto_space_x` が残り、読み終えたメッシュがキャッシュに入ることも見る。
  - US3 の 4: 古くならない要求では、統計・範囲・開始前で隠す印・`pending_auto_space_x` が今と同じに書き換わる。
  - US3 の 5: スカラーの最大がステップごとに違うデータで、`locked` で前のステップへ戻す。落ち着いたあとの統計・範囲・`unifiedVisibleScalarRange` が、描いているステップのもの。増えた仕事は転送 1 回まで。
- [X] T014 [US3] `studioWorkerRun` の 2 回目のロック（1045〜1117 行目）を、data-model.md 3 節のとおりにする（research.md R3）。
- [X] T015 [US3] `StudioLoader.setTimeSyncLocked`（data-model.md 5 節）を作り、`.set_time_sync`（3174〜3195 行目）から呼ぶ。ロックを持ったまま呼んだとき、放す前に前の番号が古いと分かる試験も `src/studio/studio_host.zig` に足す（research.md R4）。
- [X] T016 [US3] 1 回目のロックで「GPU に載っている」とする条件（966 行目）に、統計のステップの比べを足す（data-model.md 1 節の「1 回目のロックで…」、research.md R11）。スカラーを変える所が、どれも GPU の印を消していることを grep で確かめ、記録に書く。
- [X] T017 [US3] `zig build test -Dtest-filter="027"` で US1〜US3 の試験が通り、T005 の数が変わらないことを確かめる。

**Checkpoint**: ワーカーの流れの直しは、ここまで。

---

## Phase 6: User Story 4 — レイヤーの並びや見え方が変わったあとに、ステップ数が今のレイヤーのものになる（Priority: P2）

**Goal**: 時刻の値でそろえるときのステップ数を、今のレイヤーの時刻から数える（FR-005）。

**Independent Test**: `zig build test -Dtest-filter="027 US4"`。

### 試験（先に書いて、失敗することを確かめる）

- [X] T018 [P] [US4] `src/mesh/layer_manager.zig` に、時刻の値でそろえて `replaceSeq`・`removeAt` をしたあとの `globalTotalSteps` と `global_step` の試験を足す（research.md R1 の MCP の流れ。直す前は 7 のまま、正しくは 5 と 3）。`rebuildTimeTimeline` の途中で確保に失敗したら、一覧が空になる試験も足す。
- [X] T019 [P] [US4] `src/mcp/server.zig` に、時刻の値でそろえてレイヤーを削除したあとの `total_steps` と、`zvr_set_timestep` が受け付ける範囲の試験を足す。追加の巻き戻し（1452 行目）のあとの数も確かめる。巻き戻しを試験から起こせないときは、理由を記録に書き、T018 の `removeAt` の試験で代える。
- [X] T020 [US4] `src/studio/studio_host.zig` に GUI の試験を足す。数は、画面に渡した `total_steps` で見る。
  - US4 の 1・2・4: 時刻の違う 2 つのフォルダで、隠す・見せる・消す（元に戻せる・戻せない）・元に戻すの直後。レイヤー 0 も。時刻の軸を片方だけが持つ場合も、直後と落ち着いたあとが同じ数。
  - US4 の 3: 再読み込みの直後。時刻が後ろにあるデータでは、直後は前の数のまま、選んでいるステップ（6）が動かず、走査の結果を受け取ったあとに新しい数になる。レイヤー 0 がファイルで、2 番目だけがフォルダの場合も流す（research.md R5。直す前は、2 番目が時刻の軸を失ったまま残る）。
  - US4 の 6: 時刻の軸の切り替えと、レイヤーの追加の、落ち着いたあと。
  - 再生しながら隠す・見せる・消す・再読み込みすると、再生が続く。元に戻す・足すは、数が変われば止まる（data-model.md 4 節の表）。
  - 全部のレイヤーを隠して見せ直すと、選んでいるステップと数が元のまま。
  - US4 の 5: ステップ番号でそろえるとき、同じ操作での数と再生の状態。直す前のコードで通る値を固定する。

### 実装

- [X] T021 [US4] `src/mesh/layer_manager.zig` の `replaceSeq`・`removeAt` で一覧を作り直し、`rebuildTimeTimeline` は失敗したら一覧を空にする（data-model.md 4 節の `LayerManager.time_timeline`、research.md R5 の 1 段目）。T018・T019 を通す。
- [X] T022 [US4] `src/studio/studio_host.zig` に `StudioLoader.refreshTimelineLocked`（data-model.md 4 節）を足し、`syncTimelineShapeLocked`・`resetPrimaryShapeLocked` から使う。`detachLayerInto`・`reinsertStashedLayer` も、選んでいるステップを切り詰める前に一覧を作り直す。再生を続けるか止めるかは、data-model.md 4 節の表のとおり（research.md R6）。
- [X] T023 [US4] `.layer_toggle_visible`（3067〜3088 行目）で、時刻の値でそろえるときだけ、同じロックの中で数え直して渡す（data-model.md 4 節の表）。
- [X] T024 [US4] `reloadFolderLayers`（2574〜2740 行目）で、入れ替えのあとに数え直して渡す。全体の走査を頼み直す条件（2 番目以降だけが入れ替わる場合を足す）と、そのときに前の数を保つことは、data-model.md 4 節の表と research.md R5 の 2 段目の例外のとおり。
- [X] T025 [US4] `StudioShapeSync.total_steps`（data-model.md 4 節）を足し、`studioShapeSyncLocked`・`applyStudioShapeSync` で、受け取ったときに数を合わせる（research.md R5 の 3 段目）。
- [X] T026 [US4] `zig build test -Dtest-filter="027"` で全部の 027 の試験が通り、T005 の数が変わらないことを確かめる。

**Checkpoint**: コードの動きの直しは、ここまで。

---

## Phase 7: User Story 5 — コードのコメントとモデルが、今の基準を指している（Priority: P3）

**Goal**: 直したコードをモデルで守る（FR-006・FR-007）。

**Independent Test**: quickstart.md 3 と 4 の 1 つ目。

- [X] T027 [P] [US5] `specs/025-quint-model-review/playback_reload.qnt` の動作と不変条件を直す（data-model.md 7 節の「足すもの」「変えるもの」「消すもの」、research.md R8）。結果の印は data-model.md 7 節の `Entry.key`、統計のステップは data-model.md 7 節の `Layer.info`。#32（断面なし・あり）・#33・動かしてすぐ戻す流れを `run` で書く。
- [X] T028 [P] [US5] `tools/quint-check.sh` に、`run` を持つモデルで `quint test` を流す段を足す（witness のあと、`--verify` の前）。冒頭の使い方のコメントも直す。`run` を持たないモデルの出力は変えない。この台本の段を説明しているほかの文書があるかを grep で確かめ、あれば記録に書いて合わせる（feature の記録の文書は書き換えない）。
- [X] T029 [US5] T027 のファイルの冒頭のコメントを直す（research.md R9、data-model.md 7 節の「範囲の外」）。コードの行は、US1〜US4 を直したあとの行にする。
- [X] T030 [US5] コードのコメントの 4 か所を直す（spec の FR-006、research.md R9。`src/studio/studio_host.zig` 873・1214・2570 行目、`src/mesh/layer_manager.zig` 855 行目）。quickstart.md 4 の grep で確かめる（SC-007）。
- [X] T031 [US5] `tools/quint-check.sh specs/025-quint-model-review/playback_reload.qnt` が `all passed` になることと、`grep -n knownViolation specs/*/*.qnt` が何も出さないことを確かめ、時間を記録に書く（SC-004）。
- [X] T032 [US5] 直しを 1 つずつ戻した写しで、quickstart.md 3 に挙げた違反と失敗が見つかることを確かめる。写しは scratchpad に置き、リポジトリに入れない。

---

## Phase 8: Polish & Cross-Cutting Concerns

- [X] T033 `specs/current/spec.md` を直す（FR-008）: QA-002 の `knownViolation` の注（1059 行目）と、末尾の「027 の反映で分かった、main からの変化」の節。節には、落ちなくなったこと、表示が追いつくこと、統計と色の範囲、時刻の値でそろえるときのステップ数（GUI の各操作と、MCP の `total_steps`）、全体の走査が要るデータの再読み込みの例外を書く。ほかの節は変えない（`git diff` で確かめる）。
- [X] T034 `zig build test --summary all` を流し、T001 の 933 件が書き換えなしで全部通ることと、足した試験の数を記録に書く（SC-005・FR-010）。`git diff` で、今ある試験の行が変わっていないことを確かめる。`zig fmt --check` も通す。
- [X] T035 5 ターゲットのクロスビルドを流す（憲章 VI。`.github/workflows/ci.yml` 103 行目のターゲット）。割り込みの口が、試験でないビルドで空になることも、ここで確かめられる。
- [X] T036 全部のモデルを流す（引数なしの `tools/quint-check.sh` を、`.git` の読める clone で流す）。`all passed` を確かめる。
- [X] T037 spec・plan・research・data-model・quickstart に、実装で決めたことと食い違う記述が無いかを見て直す。範囲の外で見つけた 2 つ（research.md R10）は、issue の文面の案を記録に書く（起票は利用者に聞いてから）。

---

## Phase 9: 範囲の外としていた 3 つ（2026-12-23 に利用者が 027 で直すと決めた。research.md R10）

**Goal**: 選んでいる時刻を保つ（US6、FR-012）。時刻の軸の切り替えとレイヤーの追加の隙間を塞ぐ（US3 の 6）。ステップ番号でそろえているときも、再読み込みで失った時刻を探し直す（US4 の 7）。

**Independent Test**: `zig build test -Dtest-filter="027 US"`。行番号は `203b246` のもの。

- [X] T038 spec・research（R4・R5・R10・R12）・data-model（4・5 節）・quickstart・plan に、決まったことを書く。
- [X] T039 [US6] `src/studio/studio_host.zig` に US4 の 7 と US6 の 1〜5 の試験を足し、`203b246` のコードで失敗することを確かめる（US6 の 5 は「今と同じ」を守る試験なので、前から通る）。
- [X] T040 [US6] `src/mesh/layer_manager.zig` に `nearestTimelineStep` を切り出し、`setTimeSyncMode` と共用する。同じ近さなら早いほうを選ぶことを、試験で固定する。
- [X] T041 [US6] `src/studio/studio_host.zig` に `StudioLoader.kept_time`・`chosenTimeLocked`・`stepForTimeLocked`（data-model.md 4 節）を足し、見せる・隠す・削除・元に戻す・追加・再読み込み・結果の受け取りで使う。
- [X] T042 [US3] `src/studio/studio_host.zig` に `setTimeAxisLocked`・`appendLayerLocked`（data-model.md 5 節）を切り出し、ロックを持ったまま番号が進むことの試験を足す。
- [X] T043 [US4] `src/studio/studio_host.zig` の `reloadFolderLayers`（2769〜2955 行目）で、ステップ番号でそろえているときも、頭を読んでから、失った時刻の軸を探し直す。
- [X] T044 `specs/025-quint-model-review/playback_reload.qnt` の冒頭の「表していないもの」と行番号を、今のコードに合わせる。動作と不変条件は変えない。
- [X] T045 `specs/current/spec.md` の DATA-005 の選び直しと、末尾の 027 の節を直す。
- [X] T046 直しを 1 つずつ外した写しで、足した試験が落ちることを確かめる。全部の試験・`zig fmt --check`・5 ターゲットのクロスビルド・`tools/quint-check.sh` を流し直す。
- [X] T047 [US6] `src/studio/studio_host.zig`・`src/mesh/dataset_sequence.zig` の差分を査読し、指摘を直す。足した試験が、直す前に失敗することを確かめる（記録の「査読」）。

---

## Phase 10: User Story 7 — データが無い間、CPU を使い続けない（Priority: P3）

**Goal**: レイヤーが無い間、ワーカーは次の要求まで待つ（FR-013、research.md R13）。T047 のあとの確かめで見つけ、2026-12-23 に利用者が 027 で直すと決めた。

**Independent Test**: `zig build test -Dtest-filter="027 US7"`。

- [X] T048 [US7] `src/studio/studio_host.zig` と `src/mesh/playback_controller.zig` に、US7 の 1〜3 の試験を足し、直す前に失敗することを確かめる。
- [X] T049 [US7] `src/mesh/playback_controller.zig` に `workerFinishEmpty`（data-model.md 4 節の「要求の終わり方」）を足し、`src/studio/studio_host.zig` の `studioWorkerRun` で、レイヤーが無いときに使う。
- [X] T050 spec・research・data-model・quickstart・plan・`specs/current/spec.md`・`specs/025-quint-model-review/playback_reload.qnt` の行番号を合わせ、全部の試験・`zig fmt --check`・クロスビルド・`tools/quint-check.sh` を流し直す。CPU の時間を測り直す。

---

## Phase 11: US6 の直し漏れ — 時刻の軸を選ばずに開いた PVD（028 の plan で見つけ、2026-12-23 に利用者が 027 で直すと決めた）

**Independent Test**: `zig build test -Dtest-filter="027 US6-6"`。

- [X] T051 [US6] `src/studio/studio_host.zig` に US6 の 6 の試験を足し、直す前に失敗することを確かめる。
- [X] T052 [US6] `src/studio/studio_host.zig` の `timelineHasShownAxisLocked` で、軸の名前が無いときに、番号でない軸を持つ見えているレイヤーを探す（research.md R12）。
- [X] T053 spec・research・data-model・quickstart・plan・`specs/025-quint-model-review/playback_reload.qnt` の行番号を合わせ、全部の試験・`zig fmt --check`・クロスビルド・`tools/quint-check.sh` を流し直す。

---

## Dependencies & Execution Order

- Phase 1 → Phase 2 → US1 → US2 → US3。どれも `studioWorkerRun` と `receiveStudioResult` を触るので、並べない。
- US4 は Phase 2 のあとなら始められる。T018・T019・T021 は `studio_host.zig` を触らないので、US1〜US3 と並べられる。T020・T022〜T025 は `studio_host.zig` なので、US3 のあと。
- US5 の T027・T028 は、設計（data-model.md 7 節）が決まっているので、いつでも進められる。T029 はコードの行が決まる US4 のあと。T030 は US4 のあと。
- Polish は全部のあと。T037 は最後。

## Parallel Example

- US1〜US3 を進めている間に、T018 → T021（`layer_manager.zig`）、T019（`server.zig`）、T027・T028（モデルと台本）を進められる。
- 箱の枠は 2 つなので、同時に流す確かめは 2 つまで。

## Implementation Strategy

- MVP は US1（落ちない）。US2 は同じ受け取りの直しで、US1 の 4 の残りも仕上がるので、T012 まで続けて進め、そこで利用者に途中の結果を見せる。
- US3 → US4 → US5 の順に足す。どの Checkpoint でも、今ある試験は通ったままにする。
- コミット・push・PR・issue への書き込みは、それぞれ利用者に聞いてから行う。

## 記録

手元の箱（1 箱 4.5GiB、Vulkan は llvmpipe）で流した（2026-12-23）。試験の数は、`zig build test --summary all` の合計（使い回しの分を含まない）に、`run test cached` の分を足したもの。

### T001 直す前の基準

- 分岐元 `8d96b59`: 683 件 ＋ 使い回し 9 組 250 件 ＝ 933 件が全部通過（50 / 50 steps、1 分 27 秒、キャッシュあり）。

### T005・T006 仕事の数の基準（SC-006）と、土台だけの確かめ

- 測り方: 3 ステップのレイヤー 1 つと、それに別のレイヤーを足した 2 つで、再生中にして、ステップを順に進めて 2 周する。1 周目はキャッシュを満たし、2 周目はキャッシュから読む。先読みも含む。

| レイヤー | 周 | 要求の番号の進み | 解析 | キャッシュの当たり | 転送 |
|---|---|---|---|---|---|
| 1 つ | 1 周目 | 4 | 3 | 3 | 4 |
| 1 つ | 2 周目 | 4 | 0 | 4 | 4 |
| 2 つ | 1 周目 | 4 | 5 | 5 | 7 |
| 2 つ | 2 周目 | 4 | 0 | 7 | 7 |

- この値を試験に固定した。直す前のコードと、全部直したあとのコードの両方で、同じ値で通る。
- 土台（割り込みの口と `receiveStudioResult` の切り出し）に、直す前から通る試験 3 件だけを足した形で、`zig build test` は全部通過（50 / 50 steps、失敗 0）。

### T007・T010・T013・T018〜T020 直す前のコードで失敗すること

GUI の試験は、土台に試験を足して流した（20 件のうち 6 件通過、12 件失敗、2 件 panic。20 件は、名前に 027 を含むものとして一緒に選ばれる分を含む）。

- US1 の 1〜3、US1 の 4: どちらも `panic: attempt to use null value`。
- US2 の 1・2: GPU の印のステップが、正しくは 0 のところ 1。US2 の 3（決めた並び 60 回）: 1 回目で、描いているステップと統計のステップが食い違う。
- US3 の 1・3・5: 捨てた結果の統計のステップ（正しくは 0 のところ 1）が残る。US3 の 2: 捨てた結果の範囲が残る。
- US4 の 1・2・4: 画面に渡したステップ数が、正しくは 3 のところ 7。片方のレイヤーだけに時刻の軸があるとき: 正しくは 3 のところ 4。US4 の 3: 正しくは 8 のところ 7。US4 の 6: 正しくは 4 のところ 7。
- `layer_manager.zig`: `replaceSeq` のあと、正しくは 5 のところ 7。一覧を作る途中で確保に失敗すると、正しくは 0 件のところ 17 件が残る。
- `server.zig`（MCP）: 追加の巻き戻しのあと、正しくは 7 のところ 8。巻き戻しは、無い変数の名前を `scalar` に渡して起こした。
- 直す前から通るもの: US1 の「隠してすぐ見せる」、US3 の 4、US4 の「全部隠す」、US4 の 5（ステップ番号でそろえるとき。表の値は直す前のコードで測った）、SC-006。

### T009・T012・T016・T017・T026 直したあと

- `-Dtest-filter="027"` の失敗の数は、US1 のあと 12（panic は 0）、US2 のあと 9、US3 のあと 5（このうち 1 は、増えた転送の数を 1 と書いた試験の側の誤り。下の US3 の 5）、US4 のあと 0。SC-006 の値は、どの段でも変わらない。
- US3 の 5 の試験は、増えた転送を 0 回に直した。GPU には前のステップが載ったままで、キャッシュから統計を読み直すだけなので、転送は要らない（spec の「転送 1 回まで」の中）。
- `gpu_keys` の値を `.?` で開く所は、製品のコードにはもう無い（`confirmed_gpu_key` は `if` で開くだけ）。
- スカラーを変える所（`.set_active_scalar`、`.apply_common_scalar`、レイヤー 0 の入れ替え）は、どれも同じロックの中で GPU の印を消す。起動のときの `--scalar` は印を消さないが、印にスカラーの番号が入っていて違う印になるので、読み直す。
- 時刻の軸の走査: MCP の `zvr_set_time_variable` は、どのレイヤーにも軸が無いときだけ走査する（#16 の 4 つ目。まとまり B）。MCP の試験では、2 番目のレイヤーを試験の側で走査してから使った。

### T030 コメント（SC-007）

- `grep -rnE "fast_playback.qnt|staleResultInv|cacheGenInv" src` は、`studio_host.zig` の「012 T031」の試験の名前 4 つだけ（直す前は、ほかにコメントの 4 か所）。

### T027・T031 モデル（SC-004）

- `allInvariants` は 14 個（025 の 9 個に、`convergenceInv`・`alreadyKeyInv`・`uploadRecordInv`・`lock2FreshInv`・`infoInv` を足した）。witness は 025 と同じ 11 個。`run` の流れは 4 つ（`issue32Test`・`issue32SliceTest`・`issue33Test`・`infoStepBackTest`）。
- `tools/quint-check.sh specs/025-quint-model-review/playback_reload.qnt`: `quint-check: all passed`（`allInvariants` 違反なし、witness 11 個すべてに届く、`test ok (4 passing)`）。時間は、2 回流して 78 秒と 94 秒（箱の起動を含む。並べてほかの確かめも流していた）。
- `grep -n knownViolation specs/*/*.qnt` は何も出さない。

### T029 モデルのコメントの行番号

- コードの行を、027 のコード（T008〜T025 と査読の直しのあと）の行に合わせ、指す行の中身を 1 つずつ確かめた。コメントのほかは変えていない。合わせたあとのモデルも `quint-check: all passed`。

### T028 台本

- `run` を持つモデルは、12 個のうち `playback_reload.qnt` だけ。`run` を持たない `specs/005-simulation-comparison/layer_sync.qnt` の出力は、分岐元の台本と同じ（3 行と終了コード）。
- 台本の段を説明しているほかの文書: `specs/current/spec.md` の QA-002（T033 で `quint test` の行を足した）。ほかは feature の記録（024・025 の `contracts/`）なので書き換えない。

### T032 直しを 1 つずつ戻した写し

| 戻した所 | 見つかるもの |
|---|---|
| 結果の印（2 回目のロックで読み直した印に戻す） | `issue33Test` が失敗。`alreadyKeyInv` の違反（20 万本 × 30 歩で 33 秒。台本の 2 万本では、見つかる回と見つからない回がある） |
| 受け取りの比べと出し直し | `issue32SliceTest` が失敗 |
| 出し直しだけ | `issue32SliceTest` が失敗 |
| 2 回目のロックの番号の確かめ | `lock2FreshInv` の違反（1 秒未満）。流れは 4 つとも通る |
| 統計のステップの比べ | `infoStepBackTest`・`issue32Test` が失敗 |
| 全部（直す前の形） | 流れが 4 つとも失敗 |

- 受け取りの比べ・出し直しを外した写しは、`issue32SliceTest` の流れの終わりで `convergenceInv` が破れ、統計のステップの比べを外した写しは、`infoStepBackTest` の流れの終わりで `infoInv` が破れる（SC-004 の「対応する不変条件の違反」。どちらも、破れていることを `expect` に書いた流れが通ることで確かめた）。乱択では、30 万本 × 40 歩を 80 秒で打ち切った範囲では見つからなかった。
- 台本にこの写しを通すと、`FAIL` と終了コード 1 になる（結果の印、統計のステップの比べ、全部、の 3 つで確かめた）。

### T033 現行仕様

- QA-002 の `knownViolation` の注を、今はどのモデルにも残っていない形に直し、`quint test` の行を足した。末尾に「027 の反映で分かった、main からの変化」の節を足した。`git diff specs/current/spec.md` は、この 2 か所だけ。

### T034 全部の試験（SC-005・FR-010）

- 958 件が全部通過（50 / 50 steps）。T001 の 933 件に、足した 25 件（`studio_host.zig` 22、`layer_manager.zig` 2、`server.zig` 1）が加わった数。
  - 数え方: 査読の前の版を 705 件 ＋ 使い回し 9 組 250 件 ＝ 955 件で流し、査読のあとの版（`studio_host.zig` の試験が 3 件増えただけ）を流し直した（184 件 ＋ 使い回し 15 組。失敗 0）。
- `git diff` で、今ある試験の行は 1 行も変わっていない（消えた行に試験は無い）。
- `zig fmt --check`: `studio_host.zig`・`layer_manager.zig` は指摘なし。`server.zig` の 3 行と、ほかの 18 ファイルの指摘は、分岐元からあるもの（CI は `zig fmt` を確かめていない）。

### T035 クロスビルド（憲章 VI）

- `x86_64-linux`・`aarch64-linux`・`x86_64-windows`・`aarch64-macos`・`x86_64-macos` の 5 つとも通過（手元の箱の `zig build -Dtarget=…`。査読のあとの版でも流し直した）。3 OS の実機では動かしていない。

### T036 全部のモデル

- 引数なしの `tools/quint-check.sh`（作業ツリーの写しの clone で流した）: `quint-check: all passed`。12 個のモデルの `allInvariants` に違反なし、witness 69 個すべてに届く、`quint test` は `playback_reload.qnt` の 4 つが通る。241 秒。

### 査読（別の担当に、差分だけを渡して見てもらった）

- 直したもの（どちらも、先に試験を足して、直す前に失敗することを確かめた）
  - ステップ番号でそろえているときも、2 番目以降だけが入れ替わる再読み込みで全体の走査を頼み直していた（FR-005 の「変えてはならない」に反する）。時刻の値でそろえているときだけにした。
  - 前の数を保っている間に、見せる・隠すなどの操作をすると、仮の一覧で数え直して渡していた（正しくは 7 のところ 5。選んでいるステップも切り詰められる）。`StudioLoader.total_after_scan` を足し、走査が終わるまで渡し直さない。間に「時刻の同期」をステップに切り替えて再読み込みしたときは、前の数を保たない（保つと、正しくは 6 のところ 5 のまま）。
- 試験の弱い所として足したもの: 断面ありで、古い結果の転送が失敗して GPU の印が無くなったとき、要求を 1 回だけ出し直す。
- 直しを 1 つずつ外した写しで、027 の試験が落ちることを確かめた。

| 外した所 | 落ちた試験 |
|---|---|
| 受け取りの比べ | US2 の 2、US2 の 2（転送の失敗）、US2 の 3 |
| 出し直し | US2 の 2、US2 の 2（転送の失敗）、US2 の 3 |
| 2 回目のロックの番号の確かめ | US3 の 1、US3 の 3 |
| 統計のステップの比べ | US2 の 3、US3 の 5 |

- 知っておくこと: US2 の 1 と US1 の 4（断面なし）は、T016 のあとは受け取りの比べを通らずに落ち着く（research.md R8）。US1 の 1 の「時刻の軸の名前あり」の回と「隠してすぐ見せる」は、操作の中で番号が進むので、直す前のコードでも落ちない（落ちたのは「名前なし」の回）。
  - US3 の 2 は、再読み込みが同じロックの中で番号も進めるので、世代の先読みだけを外しても通る。
  - US3 の 3 の 1 つ目は、切り替えの操作が終わってから 2 回目のロックに進むので、番号をロックの外で進める元の形でも通る。ロックの中で進むことは、2 つ目の試験が見ている。US1 の 4 の後半（転送が失敗し続けても番号が増え続けない）は、メッシュつきの失敗では元から出し直さないので、T011 の出し直しを足しても変わらないことの確かめ（どちらもコードの読み）。
- 残した隙間: 走査を待つ間に「時刻の同期」をステップに切り替え、すぐ時刻に戻すと、走査が終わるまで仮の一覧の数になり、選んでいるステップが動くことがある（コードの読み）。走査の結果を受け取ると、数は合う。
- 落ちる・固まる・出し直しが止まらない・参照の数え間違いは、見つからなかった。

### T037 範囲の外で見つけたもの（起票はまだ。利用者に聞いてから）

research.md R10 の 2 つと、査読の直しで残したもの 1 つ。文面の案:

1. 題: 時刻の値でそろえているとき、再読み込みやレイヤーを隠す操作で、選んでいる時刻がずれる
   - 起きること: 「時刻の同期」を「時刻」にして、時刻が交互にある 2 つのフォルダ（A は 0・0.2・0.4、B は 0.1・0.3・0.5・0.7）を開く。全体のステップ 1（時刻 0.1）を選んで F5 を押すと、ステップ 0（時刻 0）に移る。ステップ 2（時刻 0.2）を選んで A を隠すと、番号は 2 のままで、時刻は 0.5 になる。
   - 期待: 選んでいた時刻か、それにいちばん近い時刻に残る（「時刻の同期」を切り替えたときと同じ決め方）。
   - 原因: `reloadFolderLayers` が、レイヤーの中のステップの番号を、全体の番号としてそのまま使う。隠す・消すときは、番号を頭打ちにするだけで、時刻で選び直さない。
   - 確かめたこと: 再読み込みは、手元の写しで再現した。027 の前からの動き。
2. 題: 時間変数を切り替えた直後に、古い読み込みの結果がレイヤーの情報に書かれることがある
   - 起きること: 読み込みの途中で時間変数を切り替えると、切り替える前の軸で読んだ結果の統計と、開始前で隠す印が、いったんレイヤーに書かれることがある。次の読み込みで直るので、見えるのは一瞬の見込み。
   - 原因: `.set_time_axis` が、軸の名前をロックの中で変え、要求の番号はロックを放したあとで進める。その間にワーカーが 2 回目のロックを通ると、古い結果だと分からない。「時刻の同期」の切り替えは、027 で 1 つのロックの中にまとめた。
   - 同じ種類: レイヤーの追加（`addLayerFromPaths`）も、番号をロックを放したあとで進める。次の読み込みで直る見込み。
   - 確かめたこと: コードの読みだけ。再現はしていない。
3. 題: ステップ番号でそろえているとき、再読み込みのあと 2 番目のレイヤーの時刻が「t=—」のままになる
   - 起きること: レイヤー 0 をファイルで、2 番目をフォルダで開き、［時間の候補を探す］でしか見つからない時刻を選んで F5 を押すと、2 番目のレイヤーの時刻が「t=—」になり、もう一度［時間の候補を探す］を押すまで戻らない。
   - 期待: 再読み込みのあとも時刻が出る。レイヤー 0 がフォルダのときと、時刻の値でそろえているとき（027 で直した）は、探し直すので戻る。
   - 原因: `reloadFolderLayers` が走査を頼み直すのは、レイヤー 0 が入れ替わったときと、時刻の値でそろえているときだけ。027 では、FR-005 の「ステップ番号でそろえるときの動きは、変えてはならない」に従って直していない。
   - 確かめたこと: 手元の写しの試験で、直す前のコードと 027 のコードの両方で、2 番目のレイヤーに時刻の軸が無い印が付いたまま残った。

### T038〜T046 範囲の外としていた 3 つ（T037 の文面の 3 件を、起票せずに 027 で直した）

- 直す前（`203b246`）に試験だけを足すと、5 件が失敗した。

| 試験 | 正しい値 | 直す前の値 |
|---|---|---|
| US4 の 7（再読み込みのあと、2 番目のレイヤーに時刻の軸がある） | ある | 無い |
| US6 の 1（時刻 0.1 を選んで再読み込みしたときのステップ） | 1 | 0 |
| US6 の 2（時刻 0.1 を選んで、それを持たないレイヤーを隠したときのステップ） | 0 | 1 |
| US6 の 3（0.1 を持つレイヤーを隠して、ほかの時刻 0・0.4 が残ったときのステップ） | 0 | 1 |
| US6 の 4（時刻 0.4 を選んで、0・0.1・0.3 のレイヤーを足したときのステップ） | 4 | 1 |

- 書き直した試験は 1 件（027 で足した「全部隠して見せ直す」）。片方を隠した時点で、番号でなく時刻を保つようになったため、途中のステップを時刻で決まる値にした。最後に元のステップと時刻に戻ることは、前と同じに確かめる。`8d96b59` からある試験は書き換えていない。
- 直しを 1 つずつ外した写しで、落ちた試験（査読の指摘を直したあとの、最終の版で流した）。

| 外した所 | 落ちた試験 |
|---|---|
| もとの時刻を覚えておくこと | 7 件: US4（全部隠して見せ直す）、US4 の 7（2 件）、US6 の 1、US6 の 2・3、US6 の 3（2 件） |
| ステップを動かしたら、覚えた時刻を使わないこと | 11 件: 上の 7 件、US3 の 3・4、US6 の 4・5 |
| 一覧が選んだ軸のものかの確かめ | US6 の 5 |
| 結果を受け取ったときの選び直し | 3 件: US4 の 7（2 件）、US6 の 1 |
| ステップ番号のとき、頭を読んでから見ること | US4 の 5（走査を頼まない） |
| 軸の切り替えで番号を進めること | 4 件: US3 の 6、US4 の 3（2 件）、US4 の 6 |
| 使える時刻が無くなった再読み込みで、ファイルの名前に戻すこと | US6 の 5 |
| 足したレイヤーで番号を進めること | US3 の 6 |

- モデルの動作は変えていない。レイヤーの操作と一緒にステップを選び直すことは、操作のすぐあとの `selectStep` で表せる（research.md R12）。
- 画面のスレッドで頭を読むこと（research.md R5）が、ステップ番号でそろえているときの再読み込みにも加わる。読むのは、［時間の候補を探す］を済ませていて、時刻の軸を使っているときだけ。

#### 査読（T047）

- 指摘は 6 件（中 3・低 3）。どれも直した。先に試験を足し、T046 までのコードで 4 件が失敗することを確かめた。

| 指摘 | 直し方 | 守る試験 |
|---|---|---|
| 結果が届く前に［次へ］［前へ］で元の番号に戻すと、動かす前の時刻に戻る | ステップを動かした時点で控えを捨てる（`noteStepMoved`） | US6 の 3（隠したあとに選んだステップ） |
| 時刻が無くなった再読み込みのあと、時刻が戻った再読み込みで、ファイルの名前でなく古い時刻で選ぶ | ファイルの名前で選んだら控えを捨てる | US6 の 5 |
| レイヤー 0 を消した・元に戻したあとの再読み込みで、失った時刻を探し直さない。待つ間に消したときも、頼みが消える | 走査済みと、探し直しが要ることを、レイヤーの一覧ごとに持つ（`whole_scanned`・`needs_time_scan`） | US4 の 7（3 件） |
| 受け取ったあとのステップの選び直しが、イベントループと試験に別々に書いてある | 1 つの関数（`studioShapeAndStepSyncLocked`）にまとめ、両方から呼ぶ | US6 の 1 |
| 名前のある軸から別の名前のある軸へ切り替える試験が無い。ロックの試験が失敗したときに二重解放になる | 試験を足す・直す | US6 の 5、US3 の 6 |
| レイヤーが 1 つだけのとき、消して元に戻すとステップ 0 になる | 最後のレイヤーを消したとき、時刻を控えておく | US6 の 3（1 つだけのレイヤー） |

- 直しを 1 つずつ外した写し 8 つ（軸の切り替えで控えを消す・レイヤーに軸が当たったかを見る・元に戻すときに探し直す・走査していなければ探し直さない・レイヤーごとの印を見る・ファイルの名前で選んだら控えを消す・レイヤー 0 が変わったら探し直す・動かしたら控えを消す）は、どれも表の試験のどれかが失敗した。
- 最後のレイヤーを消したあとに別のデータを開くと、控えが残らないことも、US6 の 3（1 つだけのレイヤー）の試験で確かめる。データを開く道は、どれも `replaceAllLayers` を通って控えを捨てる。
- 試験で通していない所: イベントループの中の 2 行（結果を受け取ったあとの `studioShapeAndStepSyncLocked` の呼び出しと、再生でステップが進んだときの `noteStepMoved` の呼び出し）。試験はイベントループを動かさず、同じ関数を試験の側から呼ぶ。
- 確かめ: 試験は 970 件（`8d96b59` の 933 件と、027 で足した 37 件）で、落ちたものは無い。全部を流した回では 720 件が走り、残りの 250 件は、実行ファイルが前に通ったときと同じなので zig が省いた（`run test cached`）。5 ターゲットのクロスビルドと `zig fmt --check`（`studio_host.zig`・`layer_manager.zig`）も通過。`dataset_sequence.zig` は 282 行目の字下げが `zig fmt` の形と違うが、`203b246` からあり、足した行ではないので直していない。
- モデル: `tools/quint-check.sh specs/025-quint-model-review/playback_reload.qnt` は all passed（witness 11 件、`quint test` 4 件）。T044 で変えたのはコメントだけで、動作と不変条件は `203b246` と同じ。
- 査読のあとの確かめで見つけたもの（Phase 10 で直した）: レイヤーが 1 つも無い間、ワーカーが待たずに回り続け、CPU の 1 コアを使い切る。1 回目のロックで「レイヤーが無い」と分かると、要求を済ませた印を付けずに終わり、すぐ同じ要求を取り直すため。分岐元 `8d96b59` で測った、1,000 ミリ秒あたりの CPU の時間:

| 状態 | CPU の時間 |
|---|---|
| レイヤーがあり、何もしていない | 0 ミリ秒 |
| 最後のレイヤーを消したあと | 1,000 ミリ秒 |
| データを開かずに起動したとき（同じ初期化をしてワーカーだけを動かした） | 999 ミリ秒 |

### T048〜T050 データが無い間の CPU（US7）

- 直す前（`workerFinishEmpty` を足しただけで、使わない版）では、「データが無いとき、要求を 1 回だけ取る」試験が失敗した（同じ要求がもう一度返った）。
- 直したあとの、1,000 ミリ秒あたりの CPU の時間（上の表と同じ測り方）: 最後のレイヤーを消したあと 0 ミリ秒（直す前は 1,000）、データを開かずに起動したとき 0 ミリ秒（直す前は 999）、レイヤーがあって何もしていないとき 0 ミリ秒（直す前と同じ）。
- 確かめ: 試験は 973 件（T047 の 970 件と、足した 3 件）で、落ちたものは無い。722 件が走り、251 件は zig が省いた（`run test cached`）。5 ターゲットのクロスビルド、`zig fmt --check`（`studio_host.zig`・`playback_controller.zig`）、`tools/quint-check.sh specs/025-quint-model-review/playback_reload.qnt`（all passed）も通過。
- モデルは、レイヤー 0 がいつもある形なので、この流れを表していない。試験で確かめる。
- 今ある試験「T089 fix: no data is 「準備完了」…」（011）のコメントは、直す前の動き（要求を取り直し続ける）を理由に書いている。試験の中身は今も正しいので、書き換えていない（SC-005）。

### T051〜T053 時刻の軸を選ばずに開いた PVD（US6 の 6）

- 直す前: 時刻 0・0.4・0.8 の a と、0.1・0.3・0.7 の b で、ステップ 3（時刻 0.4）を選ぶ。a か b を隠す・消すと、どれもステップ 1 になるはずが、残ったレイヤーの最後のステップ 2 になった。レイヤーを足す場合（時刻 0.2・0.4 の a でステップ 1 を選び、0・0.1・0.3 の c を足す）は、ステップ 4 になるはずが 1 のまま。隠す・消す・足すを別々の試験に分けた写しで、5 つとも失敗することを確かめた。
- 直したあと: 5 つとも通り、見せる・元に戻すで、ステップ 3・時刻 0.4 に戻る。実際の窓でも確かめた: 時刻の無いファイルを指す PVD 2 つ（0〜3 と 0.5〜2.5）で、時刻 2（「005/007」「=2」）のとき 2 つ目を隠すと、直す前は「004/004」「=3」、直したあとは「003/004」「=2」。見せ直すと「005/007」「=2」に戻る。
- 確かめ: 試験は 974 件（T048〜T050 の 973 件と、足した 1 件）で、落ちたものは無い。724 件が走り、250 件は zig が省いた（`run test cached`）。今ある試験は書き換えていない（試験の道具に、PVD を書く種類 `pvd` を足した）。5 ターゲットのクロスビルド、`zig fmt --check`（`studio_host.zig`）、`tools/quint-check.sh specs/025-quint-model-review/playback_reload.qnt`（all passed）も通過。そのあと `timelineHasShownAxisLocked` の条件を 1 つ（軸を持たないレイヤーを飛ばす。`rebuildTimeTimeline` と同じ）足し、変わったモジュールの 198 件と `zig fmt --check`、実際の窓を流し直した。クロスビルドとモデルは、その前のコードで流した。
