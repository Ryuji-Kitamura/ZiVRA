---

description: "024 のタスク一覧"
---

# Tasks: 現行仕様の食い違いと quint-check の空振りを直す

**Input**: `/specs/024-spec-fixes-quint-check/` の spec.md・plan.md・research.md・data-model.md・contracts/quint-check.md・quickstart.md

**Tests**: spec は新しい自動の試験を求めていない。確かめは quickstart.md の手順で行い、結果を末尾の「記録」に書く。

**Organization**: US1（現行仕様）と US2（quint-check）は別のファイルを直すので、互いに待たない。

## Format: `[ID] [P?] [Story] Description`

- **[P]**: 別のファイルで、まだ済んでいないタスクに依らないので、並べて進められる
- **[Story]**: どのユーザーストーリーのタスクか（US1・US2）
- パスは、作業ツリー（リポジトリの直下）からの相対パス。現行仕様の行の番号は分岐元 `f14da0b` のもの。直す所は、行の番号だけでなく、引いた文で探す（前の直しで行がずれることがあるため。この feature の直しは、末尾の節を除いて行を増やさない）

---

## Phase 1: Setup（直す前の状態を取る）

- [X] T001 直す前の `tools/quint-check.sh` を、メインのリポジトリ（`.git` が読める所。master は `f14da0b`）で、モデルを渡さずに docker の `zvr-dev` の箱で流し、出力と終了コードを scratchpad に保存する（scratchpad の `qc024-before.txt`）。10 個のモデルの typecheck・run・witness の行と、最後の `quint-check: all passed` を確かめる。根拠: quickstart.md 1-1、SC-006
- [X] T002 [P] 直す前の現行仕様の数を取り、記録に書く: `grep -c 'zvr info' specs/current/spec.md`（2 のはず）、QA-002 の行に出る `.qnt` の数（5 のはず）、`git ls-files 'specs/*.qnt' | wc -l`（10 のはず）。根拠: quickstart.md 2

---

## Phase 2: Foundational

この feature には、2 つのストーリーの前に済ませるものは無い。

---

## Phase 3: User Story 1 — 現行仕様を読んで、今の動きを正しく知れる（Priority: P1）🎯

**Goal**: #19 の項目を、`specs/current/spec.md` で直す（直さなくてよい項目は、spec の「調べたこと」に理由がある）。

**Independent Test**: quickstart.md 2 の 1〜5。

- [X] T003 [US1] 冒頭を直す（data-model.md「現行仕様」の「冒頭」）: `specs/current/spec.md` 7 行目の更新日を `2026-12-21` にし、13 行目の対象の一覧の末尾（「013（`specs/013-panel-and-preferences/spec.md`）の差分も反映してあります。」の所）に、014・015・016・018・021・023（それぞれ `specs/NNN-*/spec.md`）と、macOS の Vulkan のローダー（PR #9。末尾の節）を足す。根拠: FR-003
- [X] T004 [US1] DATA-004 の「CLI と MCP は今のまま（自動では探さない。MCP の JSON を変えない）。」（101 行目）を、research.md R3 の形に書き足す。要件の中身は変えない。根拠: FR-002
- [X] T005 [US1] UI-024 の「数を 1 つずつ増減する操作（ループ回数の −／＋、X オフセットの −X／＋X）。」（276 行目）に、Y・Z のずらし（-Y・+Y・-Z・+Z）を足す（data-model.md「要件の本文」の UI-024）。根拠: FR-006
- [X] T006 [US1] UI-027 の左のパネルを直す（data-model.md「要件の本文」の UI-027）: 「位置調整」（353 行目）に「Y のずらし」の -Y・+Y と「Z のずらし」の -Z・+Z を、「比較設定」（354 行目）に「時刻の同期: ステップ・時刻」（選択肢のボタン。DATA-004・LAYER-013。018/FR-001）と、押せる条件を足す。表記は `src/ui/overlay_texts.zig` の `offset_nudge_y_labels`・`offset_nudge_z_labels`・`time_sync_title`・`time_sync_labels` と、`src/ui/studio_overlay.zig` の「Y のずらし」に合わせ、押せる条件は `src/ui/studio_overlay.zig` で確かめてから書く。根拠: FR-006
- [X] T007 [US1] QA-002 の Quint のモデルの一覧（1050 行目）に、`specs/011-ui-redesign/ui_shell.qnt`・`specs/012-bugfix-and-reload/reload.qnt`・`specs/013-panel-and-preferences/ui_shell.qnt`・`specs/015-fast-playback/fast_playback.qnt`・`specs/018-time-and-layers/time_sync.qnt` を足し、出典に 011・012・013・015・018 を足す。モデルの中身や基準の案内は書かない（#20）。根拠: FR-005
- [X] T008 [US1] 「013 の反映で分かった、main からの変化」の節の「`zvr info` の時刻（`{d:.6}`）」（1525 行目）を `zvr inspect` に直す。この節のほかの行は書き換えない。根拠: FR-001、spec の Edge Cases（利用者の決定、2026-12-21）
- [X] T009 [US1] 末尾（「macOS の Vulkan のローダーの、main からの変化（2026-12-19）」の節のあと）に、「015 の反映で分かった、main からの変化（2026-12-21）」の節を足す。材料は research.md R1 の 015 の項目だけ。見出しのすぐ後ろの文に、024 であとから書いたことと、015 の PR #5 のマージの日（2026-12-19）を書く。根拠: FR-004
- [X] T010 [US1] T009 の節のあとに、「016 の反映で分かった、main からの変化（2026-12-21）」の節を足す。材料は research.md R1 の 016 の項目だけ（016 の記録に、現行仕様を確かめた行が無いことも書く）。根拠: FR-004
- [X] T011 [US1] T010 の節のあとに、「018 の反映で分かった、main からの変化（2026-12-21）」の節を足す。材料は research.md R1 の 018 の項目だけ。013 の節の `step_time`（有限でない値は 0）と、CLI・MCP の時刻の軸（最初のレイヤーにだけ当てる）が、018 で変わったことを書く。根拠: FR-004
- [X] T012 [US1] quickstart.md 2 の 1〜3・5 を流し、数と読み比べの結果を記録に書く。根拠: SC-001〜SC-003

**Checkpoint**: 現行仕様が直り、SC-001〜SC-003 の数が合う。

---

## Phase 4: User Story 2 — quint-check が、確かめていないのに「通った」と言わない（Priority: P1）

**Goal**: `tools/quint-check.sh` を contracts/quint-check.md のとおりにする。

**Independent Test**: quickstart.md 1 の 2〜6。

- [X] T013 [P] [US2] `tools/quint-check.sh` の、モデルを渡されないときに一覧を作る所（37〜39 行目）を、research.md R4 と data-model.md「quint-check の状態の移り」のとおりに直す: `git ls-files` の結果を変数に受け、失敗したら contracts/quint-check.md の 1 つ目の文を標準エラーに出して終了コード 2。続けて、確かめるモデルが 0 個なら `quint-check: no models to check` を標準エラーに出して終了コード 2。冒頭の説明（2〜20 行目）は変えない。コメントは英語（台本の既存のコメントに合わせる）。根拠: FR-007・FR-008・FR-009
- [X] T014 [US2] `bash -n tools/quint-check.sh` を流す。shellcheck は手元にも箱にも無いので「未確認（道具が無い）」と記録に書く。根拠: quickstart.md 1-6
- [X] T015 [US2] 失敗の 2 つの場合を、scratchpad の写しで流す（quickstart.md 1-3・1-4）: 読めない先を指す `.git` ファイルを置いた写しと、空の git リポジトリの写し。どちらも終了コード 2、決まった文が標準エラーに出て、`all passed` が出ないことを確かめる。写しは確かめたら消す。根拠: SC-005
- [X] T016 [US2] 直した台本を、メインのリポジトリと同じ中身の所で、モデルを渡さずに箱の中で流し、T001 の出力と行ごとに比べる（quickstart.md 1-2）。作業ツリーは `.git` を箱の中から読めないので、メインのリポジトリに直した台本を写すのではなく、scratchpad に `git clone` した写しの `tools/quint-check.sh` を直した中身に替えて流す。モデルを 1 つ渡した場合（quickstart.md 1-5）も流す。根拠: SC-006、FR-009

**Checkpoint**: 台本が、失敗の 2 つの場合に 2 で終わり、今の動きは変わらない。

---

## Phase 5: Polish & Cross-Cutting Concerns

- [X] T017 範囲を確かめる: `git diff --stat master...HEAD` に `src/` と試験のファイルが出ないこと（quickstart.md 3）。根拠: SC-007
- [X] T018 #19 の 5 つの項目ごとに、直したタスク（T003〜T011）か、直さなくてよい理由（spec の「調べたこと」）を、記録に 1 か所にまとめる（PR の本文の材料。quickstart.md 2-4）。根拠: SC-004
- [X] T019 タスクに [X] を付け、末尾の「記録」に、T001・T002・T012・T014〜T018 の結果を、比べた相手と実際の値つきで書く。

## 追加（実装の途中で決まったもの）

- [X] T020 [US1] DATA-005 の「フォルダの再読み込み」（111 行目）のトーストの書式を、018 の書式（`<レイヤーの名前>: 再読み込みしました（N ステップ）…`）に直し、「書き方は 013 の後に決める」を、018 で決まったことに書き換える。実装の途中で見つけ、利用者が 024 で直すと決めた（2026-12-21）。根拠: FR-010

---

## Dependencies & Execution Order

- T001 は T013 より前（直す前の出力を取るため）。T002 は T003〜T011 より前。
- US1（T003〜T012）と US2（T013〜T016）は別のファイルなので、互いに待たない。
- US1 の中: T003〜T008 は同じファイルの別の所なので、1 つずつ順に行う（[P] を付けない）。T009 → T010 → T011 は節の並び順。T012 は T003〜T011 のあと。
- US2 の中: T013 → T014 → T015・T016。
- T017〜T019 は両方のストーリーのあと。

## Parallel Example

```text
# Setup のあと、2 つのストーリーを並べて進められる
T003〜T012（specs/current/spec.md）
T013〜T016（tools/quint-check.sh）
```

## Implementation Strategy

- 2 つのストーリーはどちらも P1 で小さいので、MVP を分けず、両方を 1 つの PR にする（利用者の決定、2026-12-21）。
- 進め方: T001・T002 → US2（台本。短い）→ US1（文書）→ Polish。
- push と PR は、すべて済んだあとで利用者に聞く。

---

## 記録

（2026-12-21。分岐元 `f14da0b`）

- T001（直す前の quint-check）: メインのリポジトリ（master `f14da0b`、手元の変更なし）で、モデルを渡さずに `zvr-dev` の箱で流した。確かめの行 66 行がすべて `ok`（10 個のモデルの typecheck・run・witness）、`FAIL` 0 行、最後の行は `quint-check: all passed`、終了コード 0、2 分 18 秒。出力は scratchpad の `qc024-before.txt`。
- T002（直す前の現行仕様の数）: `zvr info` 2 か所（32 行目・1525 行目）、QA-002 の行の `.qnt` 5 個、`git ls-files 'specs/*.qnt'` 10 個。
- T003〜T011: 現行仕様を直した。どの直しも行を増やしていない（末尾の 3 節を除く）ので、行の番号は分岐元のまま。
  - T006: 「時刻の同期」が押せる条件は、`src/ui/studio_overlay.zig` の `layerCompareShown`（レイヤーが 2 つ以上）で、「カラー範囲」と同じ。Y・Z のずらしは、X と同じく選んでいるレイヤーがあれば押せる（`active == null` のときだけ押せない）。並びは、コードのとおり「カラー範囲」→「時刻の同期」→［共通の変数を適用］。［ずらしを元に戻す］が 3 軸を戻すことは、018 の spec.md の Clarifications による。
  - T009: 015 の解析の時間は、015 の tasks.md の「実測記録」の中央値（T003 の 1,724.25ms、T009 の 1 スレッド 377.43ms・8 スレッド 169.35ms）。書いている途中で、一度 1,726ms と書き違え、また 377ms がどのスレッドの数かを書いていなかったので、記録と照らして直した。「メモリの使用量は main より増えることがある」と一度書いたが、記録に無い推論なので消した。
  - T011: 018 の節の `time_axis_missing` は、DATA-004（93 行目。018 で直した所）にある名前。コードでも `src/studio/studio_host.zig` と `src/mcp/server.zig` のレイヤーの印の名前で、MCP の比較の統計では `step_time_missing` として出る。
- T012（直した後の現行仕様の数）: `zvr info` は 32 行目の 1 か所だけ（SC-001。直す前は 2 か所）。QA-002 の `.qnt` は 10 個で、`git ls-files` の 10 個と同じ（SC-003。直す前は 5 個）。014・015・016・018・021・023・macOS の Vulkan のローダーの 7 つは、どれも 13 行目の一覧と末尾の節の両方にある（SC-002。023 の節は 2 つ）。新しい 3 つの節は、research.md R1 の材料と読み比べ、材料に無いことを書いていないことを確かめた。018 の節の「複数のレイヤーを開いた CLI の出力と MCP の JSON は、時刻の値が変わることがある」は、FR-002（全レイヤーに当てる）から言えることとして書いた。
- T013〜T015（台本）: `bash -n` は通った。shellcheck は未確認（手元にも `zvr-dev` の箱にも無いため）。失敗の 2 つの場合を、scratchpad の写しで手元の bash で流した。
  - 読めない先を指す `.git` ファイルを置いた写し: 終了コード 2。標準エラーは git の `fatal: not a git repository: ...` と `quint-check: could not list the models with git ls-files; pass the model files as arguments` の 2 行。標準出力は空（`all passed` なし）。
  - 空の git リポジトリの写し: 終了コード 2。標準エラーは `quint-check: no models to check` の 1 行。標準出力は空。
- T016（直した後の quint-check）: メインのリポジトリを scratchpad に `git clone` し（`f14da0b`）、台本だけを直した中身に替えて、同じく箱で流した。出力は、時間の行（`real`・`user`・`sys`）と箱の枠の行（`[zwt] ...`）を除いて、T001 と 68 行すべて同じ（`diff` で差なし）。終了コード 0、2 分 18 秒。出力は scratchpad の `qc024-after.txt`。モデルを 1 つ（`specs/018-time-and-layers/time_sync.qnt`）渡したときは、そのモデルの 3 行（typecheck・run・witness）だけが確かめられ、`all passed`、終了コード 0。
  - 1 回目は、写しに `.zig-cache` のフォルダが無く、箱が読み取り専用の `/work` にマウントの先を作れずに起動しなかった（終了コード 125。台本は流れていない）。フォルダを作って流し直した。
- T017（範囲）: `git diff --stat master` に出るのは、`specs/024-spec-fixes-quint-check/` の 8 ファイル、`specs/current/spec.md`、`tools/quint-check.sh` だけ。`src/` と試験のファイルは無い（SC-007）。
- T018（#19 の 5 つの項目の行き先。SC-004）
  - 1524 行目の `zvr info`（実際は 1525 行目）: T008 でその場で `zvr inspect` に直した。
  - DATA-004 の 93 行目と 101 行目の食い違い: 中身は食い違っていなかった（spec の「調べたこと」）。101 行目が何について「今のまま」かを書いていなかったので、T004 で書き足した。
  - 13 行目の対象の一覧と末尾の変更記録の抜け、013 の節の古い説明: T003 で一覧と更新日を直し、T009〜T011 で 015・016・018 の節を足した。抜けていたのは 015・016・018 の 3 つ（017・019・020 は未実装）。013 の節の古い説明（`step_time`、CLI・MCP の時刻の軸）は書き換えず、018 の節に変わったことを書いた。
  - QA-002 のモデルの一覧: T007 で 10 個にした。
  - UI-024・UI-027・インターフェース一覧の 018 の反映: T005・T006 で UI-024 と UI-027 を直した。`--time-sync` は、LAYER-013 とインターフェース一覧（LAYER-013 を指す）に反映済みだった（spec の「調べたこと」）。
- 実装の途中で見つけたこと（spec の範囲の外。利用者に聞く）: DATA-005 の「フォルダの再読み込み」（111 行目）は、トーストを「再読み込みしました（<ステップ数> ステップ）」と書き、「どのレイヤーの文かを示す書き方は 013 の後に決める」としている。018 で `<層名>: 再読み込みしました（N ステップ）` に変わり（018/FR-005。今のコードの `src/studio/studio_host.zig` 2698 行目と、その試験も同じ書式）、要件の本文が古いまま。018 の tasks.md の T014 が挙げた直す所にも DATA-005 があるが、この行は直っていない。T011 の 018 の節には、この変化を書いた。
- T020（2026-12-21。利用者の決定）: DATA-005 の 111 行目を、今のコードの書式（`src/studio/studio_host.zig` 2698 行目の `"{s}: 再読み込みしました（{d} ステップ）"`）に合わせて直した。3 秒・増えた／消えたファイルの文・「 / 」でつなぐことは変えていない。
- CHANGELOG（`CHANGELOG.md` の `[Unreleased]`）への 024 の行は、この PR では足さず、リリースの PR で扱う（利用者の決定、2026-12-21）。
