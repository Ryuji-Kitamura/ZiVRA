# Tasks: CLI と MCP の時刻の扱いの不具合をまとめて直す

**Input**: Design documents from `/specs/028-cli-mcp-time-fixes/`

**Prerequisites**: plan.md、spec.md、research.md（R1〜R13）、data-model.md、contracts/cli-mcp.md、quickstart.md

**Tests**: spec の FR-014 が自動の試験を求めているので、各ストーリーの中で、試験を先に書いて、直す前のコードで失敗することを確かめてから直す。

**Organization**: ユーザーストーリーごとにまとめる。US1・US2・US4・US6 と US7 の MCP の分は、どれも `src/mcp/server.zig` を触るので、この順に進める。US3（`src/cli/commands.zig`）、US5 の共用の関数（`src/mesh/layer_manager.zig`）、US7 の GUI の分は別のファイルなので、並べて進められる。

## Format: `[ID] [P?] [Story] Description`

- **[P]**: 別のファイルで、終わっていないタスクに頼らないので、並べて進められる。
- **[Story]**: US1〜US7。
- 行番号は分岐元 `07ed17b` のもの。取り込んだ 027 の直しで、`src/studio/studio_host.zig` の 710 行目より後ろは 6 行ずつ後ろにずれている。直すとさらにずれるので、名前と中身で探す。
- 関数と欄の名前は、試作のもの（data-model.md）。
- 箱の中で流す。箱の枠は 2 つ（1 箱 4.5GiB）なので、同時に流す確かめは 2 つまで。
- 足す試験の名前は `028` で始め、どの US のどの番号かを入れる。`zig build test -Dtest-filter="028"` で、足した分だけを流せる。
- MCP の試験は、`callToolResult` でツールの呼び出しから応答まで通す。描いたステップは、番号だけでなく最小値でも確かめる（FR-014）。
- 今ある試験で書き換えるのは、research.md R12 の 1 件だけ（SC-006）。ほかに書き換えないと通らないものが出たら、先に進まず、理由を記録に書いて相談する。
- 直す前に出た値と直したあとの値は、比べられる形で末尾の「記録」に書く。

---

## Phase 1: Setup

- [X] T001 直す前の基準を取る: 027 の直しを取り込んだコードのままで `zig build test --summary all` を流し、通った数を記録に書く。`run test cached` の行は合計に入らないので、`cached` の分を足した数（974 件の見込み）で書く。

---

## Phase 2: Foundational（モデルと、どのストーリーも使う道具。動きは変えない）

- [X] T002 `specs/018-time-and-layers/time_sync.qnt` を直す（research.md R11、data-model.md 7 節）: `kept_time`、`toggleVisible` の選び直し、`seek`・`toggleSyncMode`・`toggleMissingAxis` での書き換え、`keptTimeInv`、`witnessNoNearbyTime`、`run` の 3 つの流れ。`tools/quint-check.sh specs/018-time-and-layers/time_sync.qnt` が `all passed` になることを確かめる。
- [X] T003 T002 の直しを 1 つずつ戻した写しで、quickstart.md 1 に挙げた違反と失敗が見つかることを確かめ、記録に書く。写しはリポジトリに入れない。
- [X] T004 [P] `src/mcp/server.zig` に、028 の試験の道具を足す。
  - データを書く: 時刻・最小値・大きさをステップごとに決められる VTU のフォルダ（時刻なし・NaN・無限大・負の無限大も）、`timestep` の列を持つ CSV、ステップの数を決められる PVD（ファイルは使い回す）。
  - 状態を読む: `zvr_configure_layer`（変更なしで呼ぶ）・`zvr_render_snapshot`・`zvr_inspect_dataset` の応答から、`global_step`・全体の数・レイヤーごとの `local_step`・`step_time`・最小値をまとめて比べる。
- [X] T005 [P] `src/mesh/layer_manager.zig` に `takeAt`・`putBack` を足し、`Layer.deinit` を `pub` にする（data-model.md 4 節）。`removeAt` は `takeAt` を使う形にし、動きは変えない。取り出して戻すと、並び・`active_layer_index`・全体の数が元と同じになる試験を足す。

**Checkpoint**: 動きは何も変わっていない。どのストーリーの試験も書ける。

---

## Phase 3: User Story 1 — 時刻を選ぶと、時刻を持つすべてのレイヤーに当たる（Priority: P1）🎯 MVP

**Goal**: 足した順・選んだ時期・走査したかどうかによらず、選んだ時刻が全レイヤーに当たる（FR-001）。

**Independent Test**: `zig build test -Dtest-filter="028 US1"`。

- [X] T006 [US1] `src/mcp/server.zig` に US1 の 1〜5 の試験を足す（quickstart.md 3 の US1）。`zvr_load_dataset` の `time_variable` で選んでからレイヤーを足す場合も（FR-001）。直す前の値（全体の数が 4・3・4・7 など）で失敗することを記録に書く。US1 の 4 は、直す前から通る。
- [X] T007 [US1] `src/mcp/server.zig` に、時刻の指定を覚える欄 `McpServer.time_spec`（data-model.md 1 節）と、`scanForTimeSpec`・`applyTimeSpec`・`sameTimeAxes` を足す（research.md R2）。`deinit` で放す。
- [X] T008 [US1] `src/mcp/server.zig` に、レイヤー 0 のメッシュを「読めてから入れ替える」道（`loadBaseStep`・`takeBaseStep`）と、失敗したときに戻す道（`timelineState`・`restoreTimeline`）を足す（research.md R4）。満たす不変は data-model.md 1 節。
- [X] T009 [US1] `src/mcp/server.zig` の `callSetTimeVariable`（858〜886 行目）・`callLoadDataset`・`callAddLayer` を、T007・T008 の関数を使う形にする。失敗は、レイヤーを名指した `writeCallFailure` で返す（contracts/cli-mcp.md 1.4）。
- [X] T010 [US1] `src/mcp/server.zig` の試験「013 FR-025 (MCP): with a NaN VTU time the JSON of zvr_render_snapshot ...」のハッシュを新しい値に書き換える。応答の違いが、足したレイヤーの `step_time`（0 → `"nan"`）だけであることを、前と後の JSON を比べて記録に書く（research.md R12）。
- [X] T011 [US1] `zig build test -Dtest-filter="028"` と、`018`・`027` の試験が通ることを確かめる。

**Checkpoint**: いちばんふつうの手順（読み込む → 足す → 時刻を選ぶ）で、正しくそろう。

---

## Phase 4: User Story 2 — レイヤーを隠しても消しても、見ている時刻が変わらない（Priority: P1）

**Goal**: 選んでいた時刻を保ち（FR-002）、番号とメッシュを合わせ（FR-003）、番号が範囲を出ない（FR-004）。失敗したら何も変えない。

**Independent Test**: `zig build test -Dtest-filter="028 US2"`。

- [X] T012 [US2] `src/mcp/server.zig` に US2 の 1〜6 の試験を足す（quickstart.md 3 の US2。「動かした」とみなす・みなさない操作、覚えた時刻が無いまま時刻が現れる流れ、時刻の並びが順でないデータの読み込み、番号だけの 4 と 7 ステップも）。直す前の値で失敗することを記録に書く。US2 の 6 は、直す前から通る。
- [X] T013 [US2] `src/mcp/server.zig` に、失敗の試験を足す: ファイルを消してから、隠す・見せる・足す・消す・そろえ方の切り替え・時刻の軸の切り替え。エラーがレイヤーを名指し、状態が呼ぶ前と同じで、ファイルを戻すと成功する。レイヤー 0 を消したあとに基になるレイヤーのファイルが無い場合と、足すときのスカラーの名前が無い場合も。
- [X] T014 [US2] `src/mcp/server.zig` に、選んでいた時刻の欄 `McpServer.kept_time`（data-model.md 1 節）と、`timelineHasTimes`・`noteMoved`・`settleTimeline` を足し、data-model.md 2 節の表のとおり、どの操作からも呼ぶ（research.md R3）。
- [X] T015 [US2] `src/mcp/server.zig` の見せる・隠す（1566 行目）を `setLayerVisible` に、削除（1700〜1732 行目）を `takeAt`・`putBack`（T005）を使う形に、追加（1448 行目）を data-model.md 2 節の順にする。
- [X] T016 [US2] `src/mcp/server.zig` の `refreshLayerStats` を `refreshOverlayStats` と `refreshBaseStats` に分け、`callConfigureComparison`（1612〜1640 行目）を、切り替える → 統計を読む → 応答を作る、の順にする。`callLoadDataset` は、引き継いだそろえ方で最初に見えるステップを読む（contracts/cli-mcp.md 1.2）。
- [X] T017 [US2] `zig build test -Dtest-filter="028"` で US1・US2 の試験が通ることを確かめる。直しを 1 つずつ外した写し（`kept_time` を使わない、時刻が現れたときに覚えない、レイヤー 0 を読み直さない、失敗で戻さない）で、足した試験が落ちることを記録に書く。

**Checkpoint**: MCP の時刻のずれは無い（SC-001・SC-002）。ここで利用者に途中の結果を見せる。

---

## Phase 5: User Story 3 — `zvr view --headless` が、複数レイヤーの時刻の設定に従う（Priority: P2）

**Goal**: `--layer` があるとき、`zvr export` と同じ決め方でステップを選ぶ（FR-005）。

**Independent Test**: `zig build test -Dtest-filter="028 US3"`。

- [X] T018 [P] [US3] `src/cli/commands.zig` に US3 の 1〜4 の試験を足す（quickstart.md 3 の US3。late を先に置く場合、時刻の並びが順でないデータ、`time_variable:` の行も）。画像は、描かれるはずのファイルだけを置いたフォルダの画像と 1 バイトずつ比べる（SC-003）。データは、ステップと画像の対応が分かるよう、大きさがどれも違うものにする。直す前に失敗することを記録に書く。US3 の 3 は、直す前の画像の値を先に固定する。
- [X] T019 [US3] `src/cli/commands.zig` の `view --headless`（1342〜1420 行目）を、`--layer` があるときだけ `LayerManager` でステップを決める形にする（research.md R8、data-model.md 6 節）。断面の位置は、描かれる最初のレイヤーから決める。標準出力の `time_variable:` は、選んだ軸の名前にする（FR-012、contracts/cli-mcp.md 2.1）。効かないフラグの警告は、`flags.zig` の `hasSettings` を変えずに決める。
- [X] T020 [US3] 同じデータと時刻のフラグの組み合わせで、`zvr view --headless` と `zvr export --mode snapshot` の終了コードと、描かれたレイヤーが食い違わないことを確かめ、記録に書く（SC-003）。

---

## Phase 6: User Story 4 — 画像と応答に出る時刻と範囲が、そのレイヤーの本当の状態を表す（Priority: P2）

**Goal**: 開始前・時刻なし・有限でない時刻を、レイヤーの順によらず正しく出す（FR-006・FR-007・FR-008・FR-009、SC-004）。

**Independent Test**: `zig build test -Dtest-filter="028 US4"`。

- [X] T021 [US4] `src/mcp/server.zig` に US4 の 1〜5 の試験を足す（quickstart.md 3 の US4）。直す前の値で失敗することを記録に書く。
- [X] T022 [US4] `src/mcp/server.zig` に `markPreStart` を足し、`refreshOverlayStats`・`refreshBaseStats`（T016）の両方で、`Layer.pre_start_hidden` と `LayerStats.step_time_missing`（data-model.md 3 節）を付ける。開始前のレイヤーは先頭のステップを、隠していても選んでいるレイヤーは今のステップを読む（research.md R5、FR-007）。
- [X] T023 [US4] `src/mcp/server.zig` の `writeLayerStats` で、印の付いたレイヤーの `layer_stats[*].step_time` を `null` にする（contracts/cli-mcp.md 1.1、FR-008）。`SnapshotHudFields` に `step_time_missing` を足し、`finiteF64` で時刻を 0 にしている 3 か所（1904・1913・2201 行目）を外す。時刻でない数値の `finiteF64` は残す。
- [X] T024 [US4] `src/mcp/server.zig` の `renderSnapshotSvg`（2190〜2205 行目）の文字を、`svg_frames.svgInfoHudAlloc` に `snapshotHudFields` の値を渡して作る（research.md R6）。`zig build test -Dtest-filter="028"` を流す。

---

## Phase 7: User Story 5 — 時刻の数が多くても、時刻の値でそろう（Priority: P2）

**Goal**: 時刻の数の上限をなくす（FR-010）。

**Independent Test**: `zig build test -Dtest-filter="028 US5"`。

- [X] T025 [P] [US5] `src/mesh/layer_manager.zig` に、一覧があるときと無いときの、全体の数と各ステップの時刻を比べる試験を足す（quickstart.md 3 の US5 の件数。確保が必ず失敗する確保器の場合も）。4,097 件以上で失敗することを記録に書く。
- [X] T026 [US5] `src/mesh/layer_manager.zig` の `computeStackTimeline`（1134〜1158 行目）を、`nextTimes`・`countTimes` に置き換える（research.md R7、data-model.md 4 節）。
- [X] T027 [US5] `src/studio/studio_host.zig` のワーカー（1092〜1093 行目）で、時刻の一覧を作り直してからステップを選ぶ。2,100 ステップの PVD × 2 でステップ 3,500 を見て、そろえ方をステップに戻すと、選んでいるレイヤーのステップ（2,099）のままになる試験を足す。直す前は 1,799 になることを記録に書く。
- [X] T028 [US5] `src/mcp/server.zig` に US5 の 1・2 の試験を足す: 2,100 ステップの PVD × 2 で、隠して見せ直す・`visible: false` で足す。全体が 4,200 で、最後のステップを選べる（SC-005）。T026 を戻した写しで失敗することを確かめ、出た値を記録に書く。

---

## Phase 8: User Story 6 — エラー文が、使える値をすべて挙げる（Priority: P3）

**Goal**: `time_sync` のエラー文が 4 つの値を挙げる（FR-011）。

**Independent Test**: `zig build test -Dtest-filter="028 US6"`。

- [X] T029 [US6] `src/mcp/server.zig` のエラー文（1615 行目）を contracts/cli-mcp.md 1.4 の形にし、試験を足す。直す前に失敗することを確かめる。

---

## Phase 9: User Story 7 — 自動の間隔・応答の時刻・GUI の再生の帯の時刻が、見ている時刻のもの（Priority: P3）

**Goal**: 自動の間隔と応答の時刻は切り替えたあとの値（FR-012）、GUI の「=値」は全体の時刻（FR-016）。

**Independent Test**: `zig build test -Dtest-filter="028 US7"`。

- [X] T030 [US7] `src/mcp/server.zig` に US7 の 1〜3 の MCP の試験を足す（1 回で頼む・2 回に分けて頼む間隔、`zvr_set_timestep` の `time_value`、`zvr_set_timestep` と `zvr_render_snapshot` の `time_variable`）。1 回で頼む間隔は T016 で直っているので、直す前の値は T001 のコードの写しで取る。
- [X] T031 [US7] `src/mcp/server.zig` に `timeVariableName` を足し、`callSetTimestep`（707〜738 行目）と `callRenderSnapshot`（1158 行目）の応答を contracts/cli-mcp.md 1.2 の形にする（research.md R9）。
- [X] T032 [P] [US7] `src/cli/commands.zig` の `export` で、`--auto-space-x` を時刻の軸を当てたあとに測る（1817〜1840 行目）。大きさがステップごとに変わるデータで、2 つのレイヤーの範囲が重ならない試験を足し、直す前に失敗することを確かめる。`--auto-space-x` を付けない書き出しが、直す前と 1 バイトも違わないことも見て、記録に書く（FR-013）。
- [X] T033 [P] [US7] `src/ui/ui_state.zig` に `UiSnapshotState.timeline_time`（data-model.md 5 節）を足し、`src/ui/studio_overlay.zig` の再生の帯の「=値」だけがそれを読む形にし、`src/studio/studio_host.zig` の 2 か所（11118・11322 行目あたり）で `union_time` を渡す（research.md R10）。
- [X] T034 [US7] `src/studio/studio_host.zig` と `src/ui/studio_overlay.zig` に US7 の 4〜6 の試験を足す: 全体のどのステップでも、選ぶレイヤーを変えて「=値」の文字が変わらない（SC-007）。左のパネルのステップの行は、選んでいるレイヤーの時刻のまま。ステップ番号でそろえているときと、レイヤーが 1 つのときは、直す前と同じ。T033 を外した写しで失敗することを確かめる。

---

## Phase 10: Polish & Cross-Cutting Concerns

- [X] T035 `specs/current/spec.md` を直す（FR-015）: DATA-004・LAYER-012・LAYER-013・MCP-002・MCP-005 と、MCP のツールごとの節のうち変わる所。末尾に「028 の反映で分かった、main からの変化」の節を足す。027 の節は書き換えない。
- [X] T036 `src/mcp/server.zig`・`src/cli/commands.zig`・`src/mesh/layer_manager.zig`・`src/studio/studio_host.zig`・`src/ui/` の差分を、別の担当に、差分と spec だけを渡して査読してもらい、指摘を直して記録に書く。
- [X] T037 `zig build test --summary all` を流し、T001 の 974 件のうち書き換えたのが T010 の 1 件だけで、全部通ることと、足した試験の数を記録に書く（SC-006）。`git diff` で、ほかの今ある試験の行が変わっていないことを確かめる。FR-013 の「変えないもの」が、今ある試験と、直す前から通る試験（quickstart.md 2 の 4 つ）で守られていることも見る。`zig fmt --check` は、触った Zig のファイルで流す。`src/ui/ui_state.zig` と `src/ui/studio_overlay.zig` は分岐元から整形に合っていない所があるので、足した行だけを合わせ、ほかの行は直さない。
- [X] T038 [P] 5 ターゲットのクロスビルドを流す（憲章 VI。`.github/workflows/ci.yml` 103 行目のターゲット）。
- [X] T039 [P] 全部のモデルを流す（引数なしの `tools/quint-check.sh`）。`all passed` を確かめる。
- [X] T040 速さを測る（quickstart.md 4）: `zvr view --headless` の時間を、直す前の版と同じビルドの種類で比べる。
- [X] T041 実際の窓で、再生の帯の「=値」と左のパネルを見る（quickstart.md 5）。
- [X] T042 `specs/028-cli-mcp-time-fixes/` の spec・plan・research・data-model・contracts・quickstart と `specs/018-time-and-layers/contracts/cli-mcp-gui.md` に、実装で決めたことと食い違う記述が無いかを見る。028 の文書は直し、018 の文書は書き換えずに、食い違いを現行仕様の 028 の節に書く。

---

## Dependencies & Execution Order

- Phase 1 → Phase 2 → US1 → US2。憲章 V の順に、モデル（T002・T003）を実装より先に済ませる。
- US4 は US2 のあと（T022 は T016 の 2 つの関数を使う）。US6 と、US7 の MCP の分（T030・T031）は US4 のあと。どれも `src/mcp/server.zig` なので、並べない。
- US3 は Phase 2 のあとなら始められる。T032 は `src/cli/commands.zig` なので、US3 のあと。
- US5 の T025・T026 は T005 のあと（同じ `layer_manager.zig`）。T027 は T026 のあと。T028 は US2 と T026 のあと。
- US7 の GUI の分（T033・T034）は、T027 のあと（同じ `studio_host.zig`）。
- Polish は全部のあと。T036 の査読を直してから、T037〜T041 を流す。T042 は最後。

## Parallel Example

- `src/mcp/server.zig` の担当が US1 → US2 → US4 → US6 → US7 と進む間に、別の担当が US3 → T032（`src/cli/commands.zig`）、もう 1 人が T025 → T026 → T027 → T033 → T034（共用の関数と GUI）を進められる。
- 箱の枠は 2 つなので、同時に流す確かめは 2 つまで。

## Implementation Strategy

- MVP は US1。US2 は同じ道具（T008）を使い、応答の時刻のずれを仕上げるので、T017 まで続けて進め、そこで途中の結果を利用者に見せる。
- US3・US4・US5 → US6・US7 の順に足す。どの Checkpoint でも、今ある試験は（T010 の 1 件のほか）書き換えずに通ったままにする。
- 設計はリポジトリの外の写しで試作してあるので、その差分を土台に使ってよい。写しは `07ed17b` からのものなので、ファイルごと写さず、差分で当てる（丸ごと写すと、027 の US6 の 6 の直しと試験が消える）。試験を先に書き、直す前に失敗することを確かめる順は変えない。
- コミット・push・PR・issue への書き込みは、それぞれ利用者に聞いてから行う。

## 記録

### T001〜T005（2026-12-23）

- T001: 027 の直しを取り込んだ `64185a5` のままで全試験が通った。19 個の試験の実行ファイルは、027 の `2ce1c92` で流したものと中身が同じなので、どれも `run test cached`。件数は 974 件（027 で流したときの 724 件＋cached 250 件と同じ）。
- T002: `tools/quint-check.sh specs/018-time-and-layers/time_sync.qnt` は `all passed`。`witness` 2 つに届き、`run` の 3 つの流れ（`hideKeepsTimeTest`・`showComesBackTest`・`showKeepsTimeTest`）が通る。
- T003（写しはリポジトリの外）:
  - `toggleVisible` を番号のままに戻す: `allInvariants` の違反が見つかり、3 つの流れも全部失敗した。
  - 時刻が現れたときに覚えるのをやめる: `allInvariants` の違反が見つかった。3 つの流れは通る。
- T004: `src/mcp/server.zig` の `Test028`・`Test028Series`。状態は 1 行の文字にして比べる。例 `3/7 a[1]@1=11 b[1]@1.5=21` は、`global_step` 3、全体 7、a はステップ 1・時刻 1・最小値 11。レイヤー 0 は、`zvr_inspect_dataset` の `current_step` と最小値も同じかを見る。
- T005: `takeAt`・`putBack` と、試験「028: a layer taken out and put back leaves the layers as they were」。`removeAt` を使う今ある試験も通る。並べて見る枠（`pane_split`）は MCP から変えられないので、`putBack` では戻さない。

### T006・T012・T013: 直す前の値（`fdb5d2e` の `server.zig` に試験だけを足して流した）

先に足した MCP の試験 24 件のうち 22 件が失敗した。US1 の 4 と US2 の 6 の 2 件は、直す前から通る（変えない動きの確かめ）。US1〜US2 の失敗と、出た値（期待 → 直す前）:

- US1 の 1・3（a を読み込む → b を足す → 時刻を選ぶ）: `3/7 a[1]@1=11 b[1]@1.5=21` → `3/4 a[3]@3=13 b[2]@2=22`
- US1 の 2: 全体が 8 ステップ → 5 ステップ（ステップ 5 を選べない）
- US1 の 3（時刻を持たないレイヤーを足す）: `plain[2]@null` → `plain[2]@2`
- US1 の 5: `3/7 a[1]@1=11 b[1]@1.5=21` → `3/4 a[3]@3=13 b[2]@2=22`
- US2 の 1・2: 全体が 7 ステップ → 4 ステップ（ステップ 4 を選べない）
- US2 の 3（b を隠す）: `1/4 a[1]@1=11` → `3/4 a[3]@3=13`
- US2 の 4（b を足す）: `4/7 a[2]@2=12 b[1]@1.5=21` → `2/4 a[2]@2=12 b[2]@2=22`
- US2 の 5: `late[0]@1` → `late[0]@0`（時刻の軸が late に当たっていない）
- FR-002（「動かした」とみなす・みなさない操作）: `1/4 a[1]@1=11` → `3/4 a[3]@3=13`
- FR-002（時刻があとから現れる）: `plain[2]@null` → `plain[2]@2`。FR-002（軸を持つレイヤーを見せ直す）: `plain[3]@null` → `plain[3]@3`
- FR-002（番号だけの 4 と 7 ステップ）: `3/4` → `6/4`（番号が全体の数を超える）
- FR-003（時刻の並びが 2・0・1 のデータを読み込む）: 最初のステップが 1 → 0
- FR-003（ファイルを読めない）: 隠す操作がエラー → 成功と返る

### T010

- 今ある試験「013 FR-025 (MCP): with a NaN VTU time the JSON of zvr_render_snapshot stays byte for byte as before ...」のハッシュを、`0xd5c5c95f99529dac` から `0xbd09c6830a0723d1` に書き換えた。
- 直したあとの JSON で、足したレイヤーの `"step_time":"nan"` だけを `"step_time":0` に戻すと、ハッシュは `0xd5c5c95f99529dac` になった。違いはこの 1 か所だけ。

### T021・T028〜T030: 直す前の値（同じ流し方。値を取るため、`SnapshotHudFields` に既定値 `false` の欄だけを足した）

- US4 の 1: 色の範囲の下が 40 → 30（まだ始まっていない late が入る）
- US4 の 2: `0/3 late[0]@null=30` → `0/2 late[0]@1=30`
- US4 の 3: 開始前の late の `step_time` が `null` → 数値
- US4 の 4: 時刻が `nan` → `0.0000`
- US5 の 1: 全体が 4,200 → 2,100（ステップ 4,199 を選べない）
- US6 の 1: `(expected step_index|time_value|step|time)` → `(expected step_index|time_value)`
- US7 の 1: `4/7 s[1]@1.5=81 a[2]@2=12` → `0/3 s[0]@0.5=82 a[0]@0=10`
- US7 の 2: `time_value` が 0.5 → 1

### T011・T017: 直したあと

- `zig build test -Dtest-filter="028"` は 29 件すべて通った。絞り込まずに流したとき、`018`・`027` を含む今ある試験で落ちたのは T010 の 1 件だけで、それは上のとおり書き換えた。
- 直しを 1 つずつ外した写し 35 通り（US1・US2 の 24 通りと、US4・US7 の 11 通り）を流し、どれでも足した試験が落ちることを確かめた。T017 に挙げた 4 つの結果:
  - `kept_time` を使わない: 9 件が落ちた（US1 の 3、US2 の 1〜4、FR-002 の 3 件、FR-003、US5）
  - 時刻が現れたときに覚えない: 1 件（FR-002）
  - レイヤー 0 を読み直さない: 7 件（US1 の 5、US2 の 5、FR-002 の 3 件、FR-003、US7 の 1）
  - 失敗で戻さない: 2 件（US2 の 4、FR-003）
- はじめは、次の 4 つを外しても落ちる試験が無かった。確かめを足して、落ちるようにした。
  - データを読み込み直したときに時刻を覚え直す → 読み込んだあとにレイヤーを足す
  - そろえ方を切り替えたときに時刻を覚える → 切り替えたあとにレイヤーを隠す
  - 失敗したときに、覚えた時刻を元へ戻す → 時刻の軸の切り替えが失敗したあとにレイヤーを隠す（試験「028 FR-003: a change of the axis that failed leaves the time to keep」を足した）
  - 消すのに失敗したときに、選んでいるレイヤーを元へ戻す → `zvr_configure_layer` の応答を、前と後で丸ごと比べる
- T036 の直しのあとに、T036 の 2 通りを足した 37 通りを流し直した。36 通りで試験が落ちた。落ちなかった 1 通り（`zvr_add_layer` の `visible: false` を、ステップを選んだあとに当てる）は、前は 4,096 件の試験で落ちていたが、T026 で上限が無くなって落ちなくなっていた。「028 US2-4」に確かめを足して、落ちるようにした（隠して足したレイヤーが、覚えている時刻を持っていても、そこへ移らない）。

### T028: T026 を戻した写しについて

- T026（`nextTimes`・`countTimes`）を入れる前のコードに MCP の直しだけを入れても、US5 の 1・2 の試験は通る。MCP は、レイヤー・軸・そろえ方が変わるたびに時刻の一覧を作り直す形（T014）になり、一覧が無いときの道を通らなくなったため。タスクに書いた「T026 を戻した写しで失敗する」は起きない。
- 直す前のコードでは失敗する（全体が 4,200 のはずが 2,100。上の記録）。一覧が無いときの道は、`layer_manager.zig` の試験（T025）が確かめる。

### T038（2026-12-23）

- 5 ターゲット（x86_64-linux・aarch64-linux・x86_64-windows・aarch64-macos・x86_64-macos）とも rc=0。

### T039〜T041（2026-12-23）

- T039: 12 個のモデルを引数で渡して `tools/quint-check.sh` を流し、`all passed`（4 分 42 秒）。作業ツリーを箱に渡すと `git ls-files` が使えないので、モデルの一覧は外で取って渡した。
- T040（Debug の版。直す前は `fdb5d2e`。ほかの箱を止めて、交互に 12 回ずつ流した中央値を 2 回取った）。どれも、2 回の間の揺れより差が小さく、遅くなっていない。
  - 2,100 ステップの PVD × 2 の `zvr view --headless --time-sync time`: 直す前 309ms・335ms、直したあと 299ms・323ms
  - a と b（4 と 3 ステップ）: 134ms・143ms、138ms・140ms
  - a だけ（`--layer` なし）: 149ms・131ms、143ms・138ms
  - `zvr --version`: 16ms・15ms、17ms・15ms
- T041（WSLg の窓、`--software`、1280×720。a と b を `--time-var TimeValue --time-sync time` で開き、［▶|］で全体の 2 番目のステップ（時刻 0.5）へ）:
  - a を選んでいるとき: 再生の帯は、直す前「=0」、直したあと「=0.5」。左のパネルは、どちらも「t=0」。
  - b を選んでいるとき: 再生の帯は「=0.5」、左のパネルは「t=0.5」。
  - `validation_errors: 0`。

### T018〜T020・T032（CLI）

- 直す前の値:
  - US3 の 1: plain と a に `--time-var TimeValue` で、終了コード 0 のはずが 2（`error: unknown time variable 'TimeValue'`）。
  - US3 の 2: early と late の画像が、early の先頭だけの画像と違う（`0xfb02e1359baaf6d1`。期待は `0x4ad16d59657d427e`）。
  - US3 の 4: `--time-sync` だけなのに、効かないフラグの警告が出る。
  - US7 の 1（`--auto-space-x`）: 手でずらした画像と違う（`0x90cabc9c8c9cafd5`。期待は `0x29023c28130c7759`）。
  - US3 の 3 は、直す前の画像と出力の値を固定してから直したので、直す前から通る。
- 直したあと: 5 件とも通る。`--time-sync step`・`--time-sync` なし・`--time-var` なし・`--layer` なしの画像と出力、`--auto-space-x` を付けない書き出しは、直す前と 1 バイトも違わない（FR-013）。
- 実行ファイルで、試験に無い 3 つも見た（直す前 → 直したあと）:
  - 時刻を持つ PVD だけを、`--time-var` なし・`--time-sync time` で重ねる（1 つは時刻 1 から始まる）: 始まっていないほうも描いた → 始まっているほうだけの画像と同じ。`--time-sync` なしの画像は同じ。
  - 最初のレイヤーが開始前のとき: 点の数が違うデータ（最初のレイヤーは 5 点と 2 セル、もう 1 つは 4 点と 1 セル）で、`vertices`・`cells` の行は、どちらも最初のレイヤーの先頭のステップの値（5 と 2）。
  - 開けない `--layer` と、無い `--time-var` を同時に付ける: `unknown time variable`（終了コード 2）→ `failed to open layer`（終了コード 1）。先に見つかる誤りが変わり、`zvr export` と同じになった。
- T020: `zvr view --headless` と `zvr export --mode snapshot` を、同じ試験の中で比べた。
  - 終了コード: plain と a の `TimeValue` はどちらも 0、無い名前はどちらも 2 で、エラー文も同じ。
  - 描かれたレイヤー: early＋late・late＋early・時刻の並びが順でないデータ＋late の 3 通りで、どちらも、描かれるはずのファイルだけを置いた画像と同じ。
- 直しを 1 つずつ外した写し 8 通りは、どれでも試験が落ちる（断面を最初のレイヤーで決める、間隔を軸の前に測る、開始前のレイヤーを描く（レイヤー 0 とそれ以外）、`time_variable:` をレイヤー 0 の軸にする、いつも先頭のファイルを描く、`--time-sync` で警告を出す、`--time-sync` を渡さない）。

### T025〜T027・T033・T034（共用の関数と GUI）

- 直す前の値:
  - 一覧が無いときの全体の数: 4,097 件が 2,052、同じ時刻が混じる 4,096 件が 2,754、一覧を作るメモリが足りない 4,097 件が 2,052。
  - 2,100 ステップの PVD × 2 でステップ 3,500 を見て、そろえ方をステップに戻す: 2,099 のはずが 1,799。
  - 再生の帯の「=値」: まだ始まっていない b を選んだステップ 0 で、「0」のはずが「—」。
- 直す前から通るもの（変えない動きの確かめ）: Float32 と Float64 の同じ時刻が 1 つになる、ステップ番号でそろえているときと、レイヤーが 1 つのときの「=値」。
- 直しを外した写し:
  - `nextTimes`・`countTimes` を戻す、同じ時刻を 1 つにする所を外す、入れ物がいっぱいのときの入れ替えを外す、帯の「=値」を戻す、左のパネルの行まで全体の時刻にする: どれも試験が落ちる。
  - ワーカーの 2 行の順だけを戻す: 落ちない。選ばれるステップは同じで、変わるのは速さだけなので（research.md R7）。
  - `studio_host.zig` のループの 2 か所で `timeline_time` を渡すのをやめる: 落ちない。試験はループを通らないため。描くほうの 1 か所は、実際の窓で確かめた（T041）。もう 1 か所は、クリックなどの当たりを決めるための状態で、画面の文字には出ない。
- 帯の文字を決める所を、関数 `timelineValueText`（`src/ui/ui_state.zig`）に分けた。試験から文字を比べるため。

### T036（2026-12-23）: 査読

差分と spec だけを渡した別の担当の指摘は 6 件。どれも確かめてから扱いを決めた。

- 直したもの:
  - PNG の見出しの「—」を守る試験が無い: 見出しの元になる値を作る所を関数 `snapshotUiState`（`src/mcp/server.zig`）に分け、試験（`expectHud`）がその値を読むようにした。`step_time_missing` を渡す行を消した写しは、「028 US4-2」が落ちる。
  - レイヤーを消すとき、新しいレイヤー 0 の色付けでメモリが足りないと、GPU の枠だけが残る: 失敗しても枠を消すようにした。試験「028 FR-003: removing a layer takes its GPU slot also ...」を足した。前の順に戻した写しは、この試験が落ちる。
  - 説明文の食い違い: `setLayerVisible`・`refreshLayerStats`・`expectHud`（`src/mcp/server.zig`）、`putBack`（`src/mesh/layer_manager.zig`）、`--time-sync` の警告の所（`src/cli/commands.zig`）。
- 仕様の文のとおりに作ったが、直す前は成功した・警告が出た呼び出しの結果が変わるので、利用者に確かめ、今のままにすると決めたもの（2026-12-23。動きは現行仕様の 028 の節に書いた）:
  - 隠して選んでいるレイヤーのファイルが読めないと、`zvr_render_snapshot` と `zvr_configure_comparison` がエラーになる（research.md R5 で決めた動き。FR-003 と Edge Cases の「メッシュの読み直しに失敗したとき」）。直す前の `fdb5d2e` で流すと、ステップ番号でそろえているときは成功した。レイヤー 0 は、隠していても直す前からエラー。今の動きを試験「028 FR-003: the active layer is read also while it is hidden」に書いた。
  - `--layer` が無い `zvr view --headless --time-sync time` は、効かないのに警告が出ない（FR-005 の「`--time-sync` だけを付けたときに警告を出してはならない」）。直す前は警告が出た。画像は直す前と同じ。`zvr export` は、直す前も今も警告を出さない。
- 自動の試験で守れていないもの（FR-014 のうち FR-016 の一部。これも利用者に確かめ、今のままにすると決めた。2026-12-23）:
  - `studio_host.zig` のループの 2 か所で `timeline_time` を渡していること。渡す値・帯がそれを読むこと・左のパネルが変わらないことは試験で守っているが、2 か所とも消しても試験は落ちない。この状態のほかの欄と同じく、窓のループの中で詰めるので、試験からは通らない。描くほうの 1 か所は、実際の窓で確かめた（T041）。
  - 時刻を詰める所を関数に分けて、ループと試験の両方から呼んでも、ループの呼び出しを消したことには気づけない。欄の既定値を無くすと、渡し忘れはコンパイルで見つかるが、今ある試験の道具と、`frame_render.zig` に行を足すことになる。
- 査読で「未確認」だったもの: 書き換えたハッシュの理由は T010 に、5 ターゲットの組み立ては T038 に書いた。

### T037（2026-12-23。T036 の直しのあとに流した）

- 全試験: 1,018 件すべて通る（走ったもの 767 件、中身が変わらずキャッシュ済みのもの 251 件）。分岐元の 974 件に、44 件を足した。そのあと「028 US2-4」に確かめを足してもう一度流し、全部通った（件数は同じ）。
  - MCP 27 件（先に書いた 24、外した写しで見逃しに気づいて足した 1、T036 で足した 2）
  - CLI 5 件、`layer_manager.zig` 5 件、`studio_host.zig` 5 件、`studio_overlay.zig` 2 件
- 今ある試験の行の変更: `git diff` で、消えた・変わった行がどの試験の中かを調べた。T010 の 1 行（固定のハッシュ）だけ。
- FR-013（変えないもの）: 今ある 973 件がそのまま通ることと、直す前から通る試験（US1 の 4・US2 の 6・US3 の 3・US7 の 6）が、直したあとも通ることで守られている。
- 整形: 触った 6 つの Zig のファイルで、`zig fmt` に合わない行の数は分岐元と同じ（`commands.zig` 28、`server.zig` 6、`layer_manager.zig` 0、`studio_host.zig` 0、`studio_overlay.zig` 240、`ui_state.zig` 7）。足した行は合っている。
- クロスビルド: T036 の直しのあとにもう一度流し、5 ターゲットとも通る。

### T042（2026-12-23）

- 直したもの: `data-model.md`（再生の帯の文字を決める関数、エラーのあとに前と同じになる条件）、`research.md` R7（逆順のデータの時間）、`contracts/cli-mcp.md`（読めないレイヤーのエラーに `zvr_render_snapshot`、`--layer` が無いときの警告）、`quickstart.md`（PNG の値を見る関数の名前）、`plan.md`（`ui_state.zig` に足すもの）。`spec.md` に食い違いは無い。
- 018 の契約（`cli-mcp-gui.md`）との食い違いは 1 つ: 2.1 の `step_time` に `null` が無い。書き換えず、現行仕様の 028 の節に書いた。
