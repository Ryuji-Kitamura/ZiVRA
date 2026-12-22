# Tasks: Quint のモデルを今の動きに合わせて見直す

**Input**: Design documents from `/specs/025-quint-model-review/`

**Prerequisites**: plan.md、spec.md、research.md（R1〜R9）、data-model.md、contracts/models.md、quickstart.md

**Tests**: モデルの確かめ（`tools/quint-check.sh`・`quint run`）と、不変条件を 1 つずつ壊す確かめ（SC-003）を、各ストーリーの中で行う。アプリの試験は変えない。

**Organization**: ユーザーストーリーごとにまとめる。US1（再生のモデル）と US2（書き出しのモデル）は別のファイルなので、並べて進められる。US3（案内と QA-002）は US1・US2 のモデルの名前が決まってから行う。

## Format: `[ID] [P?] [Story] Description`

- **[P]**: 別のファイルで、終わっていないタスクに頼らないので、並べて進められる。
- **[Story]**: US1〜US3。
- 箱の中で流すときは、scratchpad の台本 `zwt.sh <ボリューム> <コマンド>` を使う（作業ツリーを読み取りだけで渡す。枠は 2 つ）。

---

## Phase 1: Setup

- [X] T001 直す前の基準を取る: メインのリポジトリ（`master` の `993da9a`、`.git` が読める所）で、`tools/quint-check.sh` をモデルを渡さずに箱の中で流し、出力を scratchpad に保存する。確かめの行 66 行がすべて ok で、`all passed` であること（024 の記録と同じか）を記録に書く。根拠: quickstart.md 3-2
- [X] T002 箱の中の `quint --version` と、`quint run --help` で `--invariant`・`--max-samples`・`--max-steps` が使えることを確かめ、版を記録に書く。

---

## Phase 2: Foundational

なし（2 つのモデルは、それぞれ写すもとのモデルから始める）。

---

## Phase 3: User Story 1 — 複数のレイヤーの再生・再読み込み・先読みを一緒に確かめられる（Priority: P1）🎯 MVP

**Goal**: `specs/025-quint-model-review/playback_reload.qnt` を、data-model.md 1 節のとおりに作る。

**Independent Test**: quickstart.md 1・2 を、このモデルについて流す。

- [X] T003 [US1] `specs/015-fast-playback/fast_playback.qnt` を `specs/025-quint-model-review/playback_reload.qnt` に写し、module の名前を `playback_reload` にし、冒頭のコメントを contracts/models.md「冒頭のコメント」のとおりに書き直す（表すもの、コードの場所と行、小さい数に置き換えたことと確かめられないこと、015 から変えた所）。写した直後に typecheck を通す。
- [X] T004 [US1] 定数と状態を data-model.md 1.1・1.2 のとおりにする: レイヤーの位置 2 つ（`present`・`id`・`gen`・`visible`・`active_shared`・`uploaded`）、`stash`、`sync`、コントローラ（`latest`・`active`・`worker_state`・`rendered_epoch`・`pending`・`is_playing`・`loop`）、キャッシュ（鍵から `last_use`、`used`、`tick`）、GPU の印、スロット、ワーカーのスレッド（`t_phase` の 6 つの段と、写し取ったもの、`already_on_gpu`）、確かめ用の印。015 の `CACHE_CAP` と件数の上限は外す。`specs/025-quint-model-review/playback_reload.qnt`
- [X] T005 [US1] 画面の側の動作を data-model.md 1.3 のとおりに書く（`selectStep`・`playbackTick`・`togglePlay`・`toggleLoop`・`toggleVisible`・`toggleSync`・`reload`・`removeLayer1`・`restoreLayer1`・`addLayer1`・`uiTakeResult`）。epoch を進めるかどうかと `pending` を捨てるかどうかは、data-model.md の各行の条件のとおりにする。`specs/025-quint-model-review/playback_reload.qnt`
- [X] T006 [US1] ワーカーの動作を data-model.md 1.3 のとおりに書く（`workerStart`・`workerSnapshot`・`workerParse`・`workerAbortEpoch`・`workerLock2`・`workerCommit`）。`workerLock2` はレイヤーを位置の順に見て、途中で止まったときは前のレイヤーの書き換えを残す。LRU の追い出しは、`last_use` の小さいものから `used <= BUDGET` になるまで行い、上限より大きいものはキャッシュを空にして入れない（`step_lru_cache.zig` 113〜119・176〜182 行目）。`specs/025-quint-model-review/playback_reload.qnt`
- [X] T007 [US1] 先読みの動作を data-model.md 1.3 のとおりに書く（`prefetchCollect`・`prefetchParse`・`prefetchLock2`・`prefetchSkip`）。始める条件、レイヤーごとに飛ばす 5 つの条件、上限の半分の 2 つの確かめ、epoch の確かめの 4 か所を、spec の「調べたこと」と research.md R3 のとおりにする。`specs/025-quint-model-review/playback_reload.qnt`
- [X] T008 [US1] 不変条件を data-model.md 1.4 のとおりに書き、`allInvariants` にまとめる。`convergenceInv` は `allInvariants` に入れず `knownViolationConvergence` にする（data-model.md 1.4 の注）。確かめ用の印は、動作のガードと同じ式にせず、前後の状態から決める（research.md R7）。`specs/025-quint-model-review/playback_reload.qnt`
- [X] T009 [US1] witness を data-model.md 1.5 のとおりに、行の頭の `val witness…` で書く（contracts/models.md）。`specs/025-quint-model-review/playback_reload.qnt`
- [X] T010 [US1] モデルを箱の中で流す（quickstart.md 1-1）: typecheck、`allInvariants` の `quint run`、すべての witness。witness に届かないときは、`--max-samples`・`--max-steps` を増やすか、モデルの誤りを直す。すべて通った数を記録に書く。
- [X] T011 [US1] `knownViolationConvergence` を `quint run` で流し、research.md R9 の流れ（`already_on_gpu` と受け取っていない `pending`）で違反が出ることを確かめ、出た流れを記録に書く。出ないときは、モデルかコードの読み方の誤りとして調べ、結果を記録に書く。research.md R9 の 2 つ目（隠したときの `confirmed_gpu_key`）も、届くかを確かめて記録に書く。根拠: spec の Edge Cases、research.md R9
- [X] T012 [US1] 不変条件を 1 つずつ壊す（quickstart.md 2）: data-model.md 1.4 の不変条件ごとに、それだけを破る流れを足した写しを scratchpad に作り、`quint run --invariant=<名前>` で違反が見つかることを確かめる。どう壊し、何歩で見つかったかを記録に書く。写しはリポジトリに入れない。根拠: SC-003

**Checkpoint**: 再生のモデルが通り、壊すとどの不変条件も違反を見つける。

---

## Phase 4: User Story 2 — 書き出しの確かめの画面と、書き出し中の操作を一緒に確かめられる（Priority: P2）

**Goal**: `specs/025-quint-model-review/export_fallback.qnt` を、data-model.md 2 節のとおりに作る。

**Independent Test**: quickstart.md 1・2 を、このモデルについて流す。

- [X] T013 [P] [US2] `specs/008-export-progress-ui-scale/export_progress.qnt` を `specs/025-quint-model-review/export_fallback.qnt` に写し、module の名前を `export_fallback` にし、冒頭のコメントを contracts/models.md のとおりに書き直す（008 から変えた所は data-model.md 2.1）。写した直後に typecheck を通す。
- [X] T014 [US2] 段・`attempt`・`abort_reason`・足す変数・消すものを、data-model.md 2.1 のとおりにする（`can_fallback`、自動の切り替えの枝、`witnessNoFallbackSuccess` を消す）。`specs/025-quint-model-review/export_fallback.qnt`
- [X] T015 [US2] 動作を data-model.md 2.2 のとおりにする（`openSettings`・`submit`・`joinAfterAbort` の 3 つの枝・`confirmAccept`・`confirmDismiss`・`windowCloseInConfirm`・`pressF5`・Esc）。008 の `Frames`・`Finishing`・`Aborting` の動作は変えない。`specs/025-quint-model-review/export_fallback.qnt`
- [X] T016 [US2] 不変条件と witness を data-model.md 2.3・2.4 のとおりにする。008 から持ち越すものは中身を変えず、名前の段や変数の言い換えだけを合わせる。`specs/025-quint-model-review/export_fallback.qnt`
- [X] T017 [US2] モデルを箱の中で流し（quickstart.md 1-1）、すべての witness に届く数を記録に書く。
- [X] T018 [US2] 不変条件を 1 つずつ壊して、違反が見つかることを確かめ、記録に書く（quickstart.md 2）。少なくとも、確かめの画面を通らずに PNG を始める流れと、確かめの画面の間に F5 で再読み込みが始まる流れを含める。根拠: SC-003
- [X] T019 [US2] 確かめの画面で窓を閉じるとアプリを閉じる件（research.md R5。012/FR-003 との違い）を、記録の「issue の候補」に書く。

**Checkpoint**: 書き出しのモデルが通り、壊すとどの不変条件も違反を見つける。

---

## Phase 5: User Story 3 — どのモデルを基準にすればよいかが分かる（Priority: P3）

**Goal**: 既存のモデルの冒頭の案内、quint-check の確かめの数、QA-002 を直す。

**Independent Test**: quickstart.md 3・4。

- [X] T020 [P] [US3] 001・002・003・005・008・011・012・015 のモデルの冒頭のコメントに、data-model.md 3 節の表の「冒頭に書くこと」を足す。動作・不変条件・witness の行は変えない。`specs/001-mvp/streaming.qnt`・`specs/002-viewer-studio/playback.qnt`・`specs/003-cross-platform/ui_viewport.qnt`・`specs/005-simulation-comparison/layer_sync.qnt`・`specs/008-export-progress-ui-scale/export_progress.qnt`・`specs/011-ui-redesign/ui_shell.qnt`・`specs/012-bugfix-and-reload/reload.qnt`・`specs/015-fast-playback/fast_playback.qnt`。根拠: FR-005・FR-006
- [X] T021 [US3] `tools/quint-check.sh` の `args_for` に、T010・T017 で決めた数の `specs/025-*` の行を足す（contracts/models.md「台本の確かめの数」）。冒頭のコメントの説明（`--steps` の例）に 025 を足すかは、ほかのモデルの書き方に合わせる。ほかの行は変えない。根拠: FR-007
- [X] T022 [US3] 現行仕様の QA-002（`specs/current/spec.md` 1050 行目付近）のモデルの一覧に、新しい 2 つを足し、今の基準のモデル（data-model.md 3 節の表で「今の基準」「一部」のものと、025 の 2 つ）が分かるように書く。根拠: FR-008

**Checkpoint**: 既存のモデルの案内と QA-002 がそろう。

---

## Phase 6: Polish & Cross-Cutting Concerns

- [X] T023 既存のモデルの差分がコメントだけであることを確かめる（quickstart.md 4-2）。`git diff master -- 'specs/0*/*.qnt'` の追加と削除の行が、どれも `//` で始まること。
- [X] T024 コミットしたあと、scratchpad に `git clone` した写しで、`tools/quint-check.sh` をモデルを渡さずに流す（quickstart.md 3）。12 個のモデルがすべて確かめられ、`FAIL` が 0 行で `all passed`。既存の 10 個の行の結果が T001 と同じであること。全体の時間を記録に書き、plan.md の目安（5 分以内）と比べる。コミットは利用者に聞いてから行う。
- [X] T025 `quint verify` を、新しい 2 つのモデルで、手元で流せる歩数で流し、歩数と結果を記録に書く（research.md R7）。流せない・時間がかかりすぎるときは、その理由を「未確認（理由）」と書く。
- [X] T026 spec の「調べたこと」の 008・012・015 の食い違いの各項目について、新しいモデルで直したか、直さない理由を、記録に 1 か所にまとめる（quickstart.md 4-3）。根拠: SC-004
- [X] T027 範囲を確かめる: `git diff --stat master` に `src/` と試験のファイルが出ないこと（FR-009）。
- [X] T028 「issue の候補」を記録にまとめる（R9 の `already_on_gpu` の流れ、R9 の 2 つ目の結果、R5 の窓を閉じる件、R6 のコードのコメントが古いモデルを指している件、そのほか実装で見つかったもの）。issue を作るかは利用者に聞く。
- [X] T029 タスクに [X] を付け、末尾の「記録」に、T001・T002・T010〜T012・T017〜T019・T023〜T028 の結果を、比べた相手と実際の値つきで書く。

---

## Dependencies & Execution Order

- Phase 1 → Phase 3・Phase 4（並べて進められる）→ Phase 5 → Phase 6。
- US1 の中: T003 → T004 → T005・T006・T007（同じファイルなので順に）→ T008 → T009 → T010 → T011・T012。
- US2 の中: T013 → T014 → T015 → T016 → T017 → T018・T019。
- US3: T020 は US1・US2 と別のファイルなので先に進められるが、008・015 の案内に新しいモデルの名前を書くので、名前は data-model.md のとおりに決め打ちにする。T021 は T010・T017 のあと。T022 は T010・T017 のあと。
- Phase 6: T024 はコミットのあと（コミットは利用者に聞く）。

## Parallel Example

```text
US1 の T003〜T012 と、US2 の T013〜T019 は別のファイルなので並べて進められる。
箱の枠は 2 つなので、T010 と T017 の quint の実行は同時に 2 つまで。
T020（既存のモデルの冒頭）は、US1・US2 と並べて進められる。
```

## Implementation Strategy

- MVP は US1（再生のモデル）。#16 を直すときの土台になり、今のコードで破れる流れ（R9）もここで確かめる。
- US2 は 008 を写して変える量が少ないので、US1 と並べて進める。
- US3 は名前と数が決まってから。
- 今のコードで破れる不変条件が新しく見つかったら、data-model.md 1.4 の注のとおり `knownViolation…` にして、記録と issue の候補に書き、利用者に知らせる。

## 記録

- T001（2026-12-21）: メインのリポジトリ（`master` の `993da9a`）で、直す前の `tools/quint-check.sh` をモデルを渡さずに流した。確かめの行 66 行がすべて ok、FAIL 0 行、`quint-check: all passed`、2 分 14 秒。024 の直す前の出力（2 分 18 秒）と、時間の行と終了コードの行を除いて同じ。出力は scratchpad の `qc025-before.txt`。
- T002: 箱の中の quint は 0.35.0。`quint run` に `--invariant`・`--invariants`・`--max-samples`・`--max-steps` がある。
- T020: 001・002・003・005・008・011・012・015 の 8 つのモデルの冒頭に、data-model.md 3 節の表の案内を足した（001 は日本語、ほかは英語。もとの冒頭のコメントの言葉に合わせた）。`git diff master -- 'specs/0*/*.qnt'` は 52 行の追加だけで、どれも `//` で始まる。案内に書いた名前（005 の `atomicMultiLayerSyncInv` など、008 の `helperStop`、012 の `findStep`・`reselectInv`）は、どれもモデルにあり、コードの言及（`src/media/frame_sink.zig` 450 行目、`src/mesh/reload.zig` 15 行目、`src/cli/commands.zig` 965 行目の `job_queue`）も確かめた。
- T013〜T016（2026-12-22）: `export_fallback.qnt` を 008 から写して作った。data-model.md 2 節のほかに、変数 `chosen`・`fail_kind`・`last_dismiss`・`f5_pressed`・`f5_in_export`・`f5_in_confirm`・`reloads`、不変条件 `precheckFirstInv`・`dismissToSettingsInv`、witness `witnessNoReloadIdle`・`witnessNoQuitFromConfirm` を足した（data-model.md 2.3・2.4 に追記）。結果の画面を閉じたあとは、成功なら `Idle`、失敗なら `Settings`（`src/ui/studio_overlay.zig` 1276〜1291 行目。008 はどちらも `Idle`）。`noPartialVideoInv` は描画の失敗のあとを除いた形にし、data-model の最初の書き方は `knownViolationNoPartialVideo` に残した（利用者と決めた案 A）。
- T017: `--max-samples=100000 --max-steps=40` で `allInvariants` に違反なし。witness 12 個はすべて届いた。`witnessNoPngAfterConfirm` だけ届きにくく（上限 100 万本で 12 回、15〜38 秒、約 6 万〜14 万本）、このモデルの witness の上限を 100 万本にした（利用者と決めた案 A。`tools/quint-check.sh` の `args_for` に行を足した）。足したあとに台本でこのモデルだけを流し、typecheck・`allInvariants`・witness 12 個がすべて ok、`quint-check: all passed`、1 分 15 秒。`quint run --invariant=knownViolationNoPartialVideo` は 8 個目の状態で違反になった（`RenderError` のあと `Settings` で `video_partial: true`）。`quint verify` は 10 歩で ok（74 秒）。20 歩は 12 分で終わらず止めたので、未確認（時間）。
- T018: 14 個の不変条件を 1 つずつ壊した写しで、どれも違反が見つかった（seed 1、100000×40。6〜22 歩）。確かめの画面を通らずに PNG を始める動作を足すと `noSilentFallbackInv` が 22 歩で破れる。F5 は、キーのガード（`studio_host.zig` 1821 行目）と `reloadFolderLayers` のガード（2579 行目）の両方を外すと、確かめの画面で再読み込みが始まり `noReloadWhileBusyInv` が 11 歩で破れる。片方だけ外した 2 つの写しでは違反が出ない（ガードが 2 重）。写しは scratchpad の `us2/`。
- T019: issue の候補
  - 確かめの画面で窓を閉じると、設定の画面に戻らずにアプリが終わる（`src/studio/studio_host.zig` 10895 行目の `.close_requested => running = false`。書き出し中に閉じる要求があり、その書き出しが確かめの画面で終わったときも 11148〜11149 行目で終わる）。012 の FR-003（spec.md 217 行目）は「窓を閉じるも同じ（設定の画面へ戻る）」。モデルはコードに合わせ、何も残らないことだけを `quitWritesNothingInv` で確かめる。
  - 描画が途中で失敗した動画は、書きかけのファイルが残る（`src/media/frame_sink.zig` 353〜364・577〜581 行目。消すのは `src/media/video_exporter.zig` 351 行目の `ffmpeg_failed` の枝だけ）。`knownViolationNoPartialVideo`。コードの読みとモデルだけで、実行では起こしていないので未確認（描画の失敗を起こす手段を用意していない）。
- T003〜T009（2026-12-22）: `playback_reload.qnt` を 015 から写して作った。動作は画面の側 12 個（data-model.md 1.3 に `dropStash` を足した）、ワーカー 10 個。不変条件 9 個を `allInvariants` に、witness 11 個を data-model.md 1.4・1.5 の名前のまま書いた。`knownViolationConvergence` のほかに `knownViolationNullGpuKey` を足した。スレッドの段は 8 つ（`TStarted`・`PReady` を足した）。data-model.md 1.3 の末尾に、コードと照らして足した・直した点を追記した。
- T010: typecheck ok。`allInvariants` は `--max-samples=20000 --max-steps=30` で違反なし（5〜7 秒）。300000×40 でも違反なし（108 秒）。witness 11 個は 20000×30 ですべて届いたが、seed を変えて 8 回ずつ流すと遅いもの（`witnessNoPreStartSkip`・`witnessNoPrefetchUsed`）は約 1 万本目で届くので、witness の上限は 20 万本にした。`args_for` の行を足したあとに台本でこのモデルだけを流し、typecheck・`allInvariants`・witness 11 個がすべて ok、`quint-check: all passed`、41 秒。`quint verify` は 3 歩 24 秒、4 歩 46 秒、5 歩 56〜82 秒で ok。6・8・10 歩は 240 秒で終わらなかったので、未確認（時間）。台本の verify は 5 歩にした。
- T011: `knownViolationConvergence` は、乱択では 20000×30 で出ず（3 回）、300000×40 `--seed=1` で 1 回出た（240 秒）。再現は `--seed=0x6942f85 --max-samples=1 --max-steps=40` で、自分でも流して違反を確かめた。research.md R9 の 1 つ目の流れを直接書いた写し（scratchpad の `us1/r9/m.qnt`）を `quint test` で流して通った（ステップ 0 を受け取る → 1 を選びコミット（受け取らない）→ 0 を選ぶ → 1 回目のロックで 2 つとも `already_on_gpu` → 古い `pending` を受け取る（画面と GPU の印が 1）→ コミット → 受け取る。落ち着いて、要求は 0、画面は 1）。R9 の 2 つ目は `knownViolationNullGpuKey` として 20000×30 で違反になり（2〜4 秒。自分でも流した）、流れは 1 回目のロック（`already_on_gpu`）→ 隠す（時間軸に名前が無く epoch は進まない）→ 解析 → 2 回目のロック（読み直した GPU の印が無い）→ コミットで 1144 行目の `.?`。コードでも、2 回目のロックは GPU の印を読み直す（`studio_host.zig` 1087 行目）が見えているかは読み直さないことを確かめた。時間軸に名前があるときはモデルでは届かない（50000×30）が、画面の側の動作を不可分にしたモデルなので、隠したあと epoch を進めるまでの隙間は未確認（モデルが表していない）。アプリでの実行は未確認（025 ではコードを動かさない）。
- T012: 不変条件 9 個と `noSameKeyPutInv` を 1 つずつ壊した写しで、どれも違反が見つかった（20000×30 `--seed=7`。歩数は乱択の流れで最短ではない）。2 回目のロックで gen を確かめない → `noStaleGenCacheInv` 11 歩。再読み込みで GPU の印を消さない → `noStaleGenGpuInv` 13 歩。再読み込みで `pending` を捨てない → `noStaleGenPendingInv` 9 歩。コミットで epoch を確かめない → `noStaleEpochCommitInv` 12 歩。先読みの 2 回目のロックが `rendered_epoch` を書く → `prefetchNonIntrusiveInv` 12 歩。受け取りでまだ始まっていない印を見ない → `hiddenInv` 23 歩（隠してもスロットを変えない壊し方でも 21 歩）。`put` で追い出さない → `cacheBoundedInv` 15 歩。ループで末尾から 0 に戻さない → `boundsInv` 17 歩。先読みの 1 回目のロックでキャッシュを見ない → `noSameKeyPutInv` 29 歩。写しは scratchpad の `us1/mkmut.py` で作り直せる。
- T021: `args_for` に `specs/025-*/playback_reload.qnt`（run 20000×30、verify 5 歩、witness 200000×30）と `specs/025-*/export_fallback.qnt`（run 100000×40、verify 10 歩、witness 1000000×40）の 2 行を足した。ほかの行は変えていない。冒頭のコメントの `--steps` の例は、記録した数より大きい歩数を挙げるためのもので、025 は台本の歩数より大きい歩数が終わらなかったので足さない。
- T022: `specs/current/spec.md` の QA-002 のモデルの一覧を 10 個から 12 個にし、「今の基準」（013・018・025 の 2 つ）、「一部が今の基準」（001・002・003・005・008・012。範囲つき）、「今の基準でない」（011・015。後継つき）に分けた。名前が `knownViolation` で始まるものは検証に含めないことも書いた。出典に 025 を足した。
- T023: `git diff master -- 'specs/0*/*.qnt'` は 8 ファイルで追加 52 行・削除 0 行。追加の行はどれも `//` で始まる（`//` で始まらない行は 0 行）。
- T026: spec の「調べたこと」の食い違いの扱い。
  - 008 の自動の切り替え（`joinAfterAbort`・`witnessNoFallbackSuccess`）: `export_fallback.qnt` で消し、描く前の確かめ・途中の失敗の確かめの画面・新しい書き出しとしての PNG・閉じ方・F5 の抑止・出力先を先に確かめる順を表した（data-model.md 2 節）。008 は中身を変えず、冒頭に案内を書いた。
  - 008 の確かめの画面の中身を作れないとき（3573 行目）: `prompt_ok` で表したが、コードを読むかぎり届かない（`resolveVideoCodec` は形式とコーデックだけで決まり、同じ値で先に通っている）。実行では未確認。
  - 012 のロックとキャッシュの前提: `playback_reload.qnt` で、ロックの外の解析、2 回のロック、`seq_gen`、共有の LRU、2 回目のロックで前のレイヤーを書き換えてから止まる流れ（`witnessNoPartialLock2`）を表した。012 は中身を変えず、選び直しは今も基準と冒頭に書いた。
  - 015 のキャッシュの上限: バイト数の上限と、最も長く使われていないものから上限に収まるまで追い出すことを、小さい数（上限 4、大きさ 1・2・5 と 2・3）で表した（`cacheBoundedInv`・`witnessNoOversizedClear`）。
  - 015 の先読みの条件: 始める条件、レイヤーごとの 5 つの飛ばす条件、上限の半分の 2 つの確かめ、epoch の確かめを表した（`witnessNoPreStartSkip`・`witnessNoPrefetchPrevTooBig`・`witnessNoPrefetchParsedTooBig`・`witnessNoPrefetchAbort`）。
  - 015 の古い結果の 2 つの種類: 世代が古いものは捨て（`noStaleGenCacheInv`・`noStaleGenGpuInv`・`noStaleGenPendingInv`）、epoch だけが古いものがキャッシュに入る流れを `witnessNoStaleEpochCached` で表した。
  - 015 のレイヤーの削除: `seq_gen` を変えず、新しい id で足す形にした（`removeLayer1`・`restoreLayer1`・`addLayer1`）。
  - 015 のレイヤー 1 つ・再読み込みで再生が止まって戻る所: レイヤーを 2 つにし、`reload` で再生を戻す形にした。
  - 機能をまたぐ組み合わせ（時刻でそろえる再生と先読み・再読み込み、複数のレイヤーとロックの外の解析、削除と先読み、書き出しの確かめの画面と Esc と F5）: 2 つの新しいモデルで一緒に表した。
  - 直さないもの: #17（先読みの合計が上限を超える無駄）は正しさの問題ではないので表さない。時刻でそろえるとき見えているレイヤーだけで全体のステップ数が決まること（`layer_manager.zig` 1154 行目）は、モデルで変えない。
- T027: `git diff --stat master -- src build.zig tests` は空。変えたのは `specs/` の下と `tools/quint-check.sh` だけ（FR-009）。
- T028: issue の候補（issue を作るかは利用者に聞く）
  1. 前のステップに戻すと、表示が選んだステップに追いつかないまま落ち着く（research.md R9 の 1 つ目、`knownViolationConvergence`。`studio_host.zig` 966〜972・1143〜1147・10617〜10667 行目）。
  2. 時間軸に名前が無いとき、読み込みの途中でレイヤーを隠すと、コミットの組み立てで `confirmed_gpu_key.?` が null を開く（R9 の 2 つ目、`knownViolationNullGpuKey`。1087・1144 行目、隠す処理は 3076 行目）。安全確認つきのビルドではアプリが落ちる。アプリでの実行は未確認。
  3. 描画が途中で失敗した動画は、書きかけのファイルが残る（`knownViolationNoPartialVideo`。`frame_sink.zig` 353〜364・577〜581 行目）。
  4. 確かめの画面で窓を閉じると、設定の画面に戻らずにアプリが終わる（`studio_host.zig` 10895・11148〜11149 行目。012/FR-003 との違い。T019）。
  5. コードのコメントが、今の基準でないモデルを指している（`studio_host.zig` 873・1214 行目の 015 `fast_playback.qnt` など。research.md R6）。後継の `playback_reload.qnt` を指すように直す。
- T025: `tools/quint-check.sh --verify` を新しい 2 つのモデルで流し、`playback_reload.qnt` の verify（5 歩）と `export_fallback.qnt` の verify（10 歩）が ok、`quint-check: all passed`、全体で 3 分 43 秒。より多い歩数は、`playback_reload.qnt` の 6・8・10 歩が 240 秒、`export_fallback.qnt` の 20 歩が 12 分で終わらなかったので、未確認（時間）。
- T024: コミット `dcbb189` を scratchpad に clone した写しで、`tools/quint-check.sh` をモデルを渡さずに流した。12 個のモデルがすべて確かめられ、確かめの行 93 行がすべて ok（T001 の 66 行に、025 の 27 行が加わった）、`FAIL` は 0 行、`quint-check: all passed`、4 分 15 秒（plan.md の目安の 5 分以内。T001 の 2 分 14 秒より 2 分 1 秒長い）。既存の 10 個の行は、時間と枠の行を除いて T001 の出力と同じ。出力は scratchpad の `qc025-after.txt`。
- T028 の続き: 利用者の了承を得て、5 つの候補を GitHub Issues に作った（2026-12-22）。#32（`knownViolationConvergence`）、#33（`knownViolationNullGpuKey`）、#34（`knownViolationNoPartialVideo`）、#35（確かめの画面で窓を閉じるとアプリが終わる）、#36（コードのコメントが古いモデルを指している）。
- T029: すべてのタスクに [X] を付けた。
