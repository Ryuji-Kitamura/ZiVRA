# Tasks: 書き出しが途中で失敗したときに書きかけを残さない

**Input**: Design documents from `/specs/026-export-failure-fixes/`

**Prerequisites**: plan.md、spec.md、research.md（R1〜R12）、data-model.md、contracts/export-failure.md、quickstart.md

**Tests**: spec の FR-011 が自動の試験を求めているので、各ストーリーの中で、試験を先に書いて失敗することを確かめてから直す。

**Organization**: ユーザーストーリーごとにまとめる。US1（書きかけを残さない）が本体。US2（文書だけ）は US1 と別のファイルなので、並べて進められる。US3（モデル）は US1 の決まりが固まってから行う。

## Format: `[ID] [P?] [Story] Description`

- **[P]**: 別のファイルで、終わっていないタスクに頼らないので、並べて進められる。
- **[Story]**: US1〜US3。
- 箱の中で流すときは、scratchpad の台本 `zwt.sh <ボリューム> <コマンド>` を使う（作業ツリーを読み取りだけで渡す。枠は 2 つ。作業ツリーに `.zig-cache` のフォルダが要る）。
- 試験の数・時間などの値は、比べる相手（T001 の基準）と並べて、末尾の「記録」に書く。

---

## Phase 1: Setup

- [X] T001 直す前の基準を取る: 作業ツリー（`b6a6096`）で `zig build test` を箱の中で流し、通った数・飛ばした数・かかった時間を記録に書く。`zig build -Doptimize=ReleaseSafe` の `zvr --version` の起動の時間（控えの片付けを足す前）を 10 回測り、中央値を記録に書く（SC-006 の比べる相手）。
- [X] T002 [P] 書きかけが残ることを確かめている今の試験と、`/dev/full` に書いている試験の場所を、作業ツリーで grep し直して記録に書く（research.md R5・R8 に挙げた行。`src/media/video_exporter.zig`・`src/studio/studio_host.zig`・`src/cli/commands.zig`・`src/mcp/server.zig`）。

---

## Phase 2: Foundational（US1 のすべての形式が使う部品）

- [X] T003 仮の名前と置き換えの部品の試験を先に書く: 新しいファイル `src/media/staged_output.zig`（名前は実装で決めてよい。決めたら記録に書く）に、次の試験を書いて、失敗することを確かめる。
  - 仮の名前（data-model.md 1 節の `temp_path`。research.md R2）: `out.mp4` → `.out.mp4.zvr-tmp`、フォルダ付き、`out_frames/` の末尾の区切り。
  - 置き場の決め方（data-model.md 1 節の `mode`）: 出力先が無い・普通のファイル・フォルダなら `staged`、`/dev/null`・`/dev/full` なら `direct`（Linux だけで流す試験。Windows の `NUL` などの予約された名前の判定は、関数の単体の試験で確かめる）。
  - 置き換え（data-model.md 3 節）: 1 つのファイル（前からあるものが置き換わる）、連番PNG で出力先のフォルダが無い（フォルダごと）・ある（1 枚ずつ移し、ほかのファイルが残る）。
  - 片付け（data-model.md 2 節）: 仮のファイル・仮のフォルダが消え、無いものは飛ばし、`direct` では何もしない。
  - 失敗の文のパスの書き換え（data-model.md 2 節の 4、research.md R4）: 仮のパスと、仮のフォルダの中の画像のパス。
- [X] T004 T003 の部品を `src/media/staged_output.zig` に実装し、`src/root.zig`（または今の書き出しのモジュールの並び）に足して、T003 の試験を通す。消せなかったときは `std.log.warn` に、パスとエラー名を出す（contracts/export-failure.md 1 節）。
- [X] T005 書き出しの控えの試験を先に書く（research.md R12、data-model.md 1 節の `journal_path` と 5 節）: 設定のフォルダを試験用のフォルダに向けて、次を確かめる。
  - 控えを書く・消す（`pending_exports/<pid>-<n>`、中身は仮のパス 1 行）。
  - 起動のときの片付け: 動いていないプロセスの番号の控えは、仮のものと控えが消える。自分のプロセスの番号の控えは残る。中身が `.zvr-tmp` で終わらない控えは、中身のパスを消さない。
  - 設定のフォルダに書けないとき、控えを書く関数が失敗を返さず、警告だけになる。
- [X] T006 T005 の控えを実装する（置き場所は `src/media/staged_output.zig` か、設定のフォルダの関数のある `src/export_config/export_config.zig` の近く。決めたら記録に書く）。設定のフォルダは `lastExportDirStatePathAlloc` と同じ決め方（`export_config.zig` 1030〜1048 行目）にする。プロセスが動いているかの調べ方は、Linux・macOS は `kill(pid, 0)`、Windows は `OpenProcess`（research.md R12）。T005 の試験を通す。

**Checkpoint**: 部品の試験が通り、まだどの書き出しも部品を使っていない（`zig build test` の結果は T001 と同じ数に、足した試験の数が加わるだけ）。

---

## Phase 3: User Story 1 — 書き出しが途中で失敗しても、出力先に書きかけが現れない（Priority: P1）🎯 MVP

**Goal**: すべての形式とすべての入口で、仮の名前に書いて成功で置き換え、失敗で片付ける（spec の FR-001〜FR-006・FR-012）。

**Independent Test**: quickstart.md 1・2・2.5 を流す。

### 試験（先に書いて、失敗することを確かめる）

- [X] T007 [US1] `src/media/video_exporter.zig` に、途中の描画の失敗の試験を足す（research.md R8）: 動画・GIF・APNG・Animated SVG・連番PNG のそれぞれで、時系列の途中のステップを壊し、出力先に前から同じ名前のファイル（連番PNG は `<名前>_frames` のフォルダと画像）を置いてから書き出す。失敗のあと、前からのものが中身ごと残り、`.zvr-tmp` で終わるものが出力先のフォルダに残らないことを確かめる。進み具合あり（`cfg.progress` を付ける。GUI の補助スレッドの道）と無しの両方で流す（2291 行目の試験の形に合わせる）。
- [X] T008 [US1] `src/media/video_exporter.zig` に、次の試験を足す: 書き込みの失敗（書けないフォルダの中に出力先を置く、など。理由の文のパスが指定した出力先であること）、1 枚の画像（PNG・JPG・PPM・SVG）の失敗、`-o <フォルダ>/`（`sequence_in_place`）の途中の失敗でフォルダの中身が前のまま、動画から切り替えた連番PNG の失敗、成功したときに出力先が置き換わり `.zvr-tmp` が残らないこと、前に残った同じ名前の仮のものが書き始めに片付くこと。
- [X] T009 [US1] 書きかけが残ることを確かめていた試験を、残らないことを確かめる形に直す（spec の SC-003）: `src/media/video_exporter.zig` の 4872 行目からの APNG・GIF の試験（4979〜5000 行目）、5011 行目からの Animated SVG の試験（5069〜5088 行目）、4204〜4223 行目の切り替えた連番PNG の試験（`retry_frames` が在ることを確かめている所）。試験の名前の「keeps what it wrote」も直す。どの行を直したかを記録に書く。
- [X] T010 [P] [US1] `src/mcp/server.zig` に、`zvr_render_snapshot` の `save_path` の試験を足す: 前から同じ名前のファイルを置き、書き込みが失敗したら（`/dev/full` ではなく、仮のファイルの書き込みが失敗する形。作り方は実装で決めて記録に書く）中身ごと残ること、成功したら置き換わること。今の `/dev/full` の試験（4767・4898 行目）は変えずに通ること。
- [X] T011 [P] [US1] `src/cli/commands.zig` に、`zvr view --headless --out` の試験を足す（T010 と同じ確かめ）。今の `/dev/full` の試験（3394・3454 行目）は変えずに通ること。

### 実装

- [X] T012 [US1] `exportMedia`（`src/media/video_exporter.zig`）で、親フォルダを作ったあと（205〜209 行目のあと）に置き場を決め（data-model.md 1 節の `mode`）、`staged` なら前の残りを消し、控えを書き（data-model.md 1 節の `journal_path`）、書く処理（315〜364 行目の `switch`）に `temp_path` を渡す。書く処理の失敗はその場で受けて片付け（data-model.md 2 節）、成功したら置き換える（data-model.md 3 節）。どちらのあとも控えを消す。片付けの範囲は書く処理の失敗だけ（research.md R3）。連番PNG のパスの寿命（313 行目の `errdefer gpa.free(out.path)`）に気をつける。
- [X] T013 [US1] 連番PNG を `temp_path` のフォルダに書くようにする: `src/media/frame_sink.zig` の `writeSequenceInto`（426〜431 行目）と `FrameSink.open` の `.png_sequence`（213 行目から）。結果のパス（`out.path`）は出力先のフォルダにする（data-model.md 4 節）。`sequence_in_place` のときは、出力先のフォルダが前からあることを data-model.md 1 節の `final_dir_existed` に入れる。
- [X] T014 [US1] 012 の ffmpeg の失敗のときの削除（`src/media/video_exporter.zig` 350〜351 行目）を、出力先ではなく動画の `temp_path` を消す形にする。連番PNG への切り替えでは、動画の仮のファイルを片付けてから、連番PNG の新しい置き場で書く（research.md R7）。
- [X] T015 [US1] Animated SVG・SVG の 1 枚（`src/media/svg_frames.zig` の `writeAnimatedSvg` 591 行目・`writeSvgStill` 534 行目）と、1 枚の画像（`frame_sink.zig` の `writeFrame` の `.still`）が `temp_path` に書くことを確かめる。今の関数が受け取るパスを `exportMedia` から仮のパスで渡すだけで済むなら、関数は変えない。変えたら記録に書く。
- [X] T016 [US1] 失敗の文のパスを、利用者が指定した出力先に書き換える（research.md R4。`WriteFailure` に記録されたパスを、T004 の部品で書き換える）。GUI の失敗の画面・CLI の標準エラー・MCP のエラーの今の試験が、変えずに通ることを確かめる。
- [X] T017 [P] [US1] `src/mcp/server.zig` の `writeSnapshotFile`（2573〜2581 行目）を、T004・T006 の部品で仮の名前に書いて置き換える形にする（research.md R9）。T010 の試験を通す。
- [X] T018 [P] [US1] `src/cli/commands.zig` の `zvr view --headless --out`（1483 行目の `writePpm` の呼び出し）を、T017 と同じ形にする。T011 の試験を通す。
- [X] T019 [US1] `src/main.zig` で、`zvr.commands.run` の前に、起動のときの控えの片付け（data-model.md 5 節）を呼ぶ。GUI・CLI・MCP のどれもここを通る。失敗しても起動は止めない。
- [X] T020 [US1] `zig build test` を箱の中で流し、T007〜T011 と、T001 の基準の試験がすべて通ることを確かめる。通った数・飛ばした数を T001 と並べて記録に書く。
- [X] T021 [US1] quickstart.md 2（CLI で手で確かめる）と 2.5（起動のときの片付けと起動の時間）を流す。起動の時間を T001 と同じ測り方で、控えが 0 件・10 件のときに測り、記録に書く（SC-006）。目に見えて延びたら、先に進まず相談する（plan の憲章 IV）。

**Checkpoint**: US1 の試験と、今の試験がすべて通る。

---

## Phase 4: User Story 2 — 確かめの画面で本体の窓を閉じたときの動きが、仕様と合っている（Priority: P2）

**Goal**: 文書を今の動きに合わせる（spec の FR-007・FR-008。コードは変えない）。

**Independent Test**: quickstart.md 4 の、本体の × の部分。

- [X] T022 [P] [US2] `specs/current/spec.md` の EXP-002 の GUI の項目（803 行目）に、確かめの画面で本体の × を押したら何も書かずにアプリを終えること、書き出し中に × を押してその書き出しが確かめの画面になる場面で終わったら、確かめの画面を出さずにアプリを終えることを書く（contracts/export-failure.md 2 節）。
- [X] T023 [P] [US2] `specs/012-bugfix-and-reload/spec.md` の Edge Cases（194 行目）と FR-003（217 行目）の後ろに、026 で決め直したこと（本体の × はアプリを終える）の注を足す。本文は書き換えない。`git diff` で足した行だけであることを確かめる。

---

## Phase 5: User Story 3 — モデルで直ったことを確かめられる（Priority: P3）

**Goal**: 025 の書き出しのモデルを、US1 の決まりに合わせる（spec の FR-010、research.md R10、data-model.md 6 節）。

**Independent Test**: quickstart.md 3。

- [X] T024 [US3] `specs/025-quint-model-review/export_fallback.qnt` の `joinAfterAbort` を、どの理由の中断でも `video_partial' = false`・`on_disk' = 0` にする。`noPartialVideoInv` から `or abort_reason == RenderError` を外し、`noPartialOutputInv`（research.md R10 の 2 つの式）を足して `allInvariants` に入れる。`knownViolationNoPartialVideo` を消す。
- [X] T025 [US3] 同じファイルのコメントを直す（research.md R10 に挙げた 31〜33・72〜78・641〜646・747〜748・1070〜1082 行目。行は T024 のあとでずれるので、内容で探す）。仮の名前で書くことと、#35 は今の動きを正としたことを書く。
- [X] T026 [US3] `tools/quint-check.sh specs/025-quint-model-review/export_fallback.qnt` を箱の中で流し、`all passed` を確かめる。かかった時間を記録に書く。
- [X] T027 [US3] 写しで壊す確かめ（spec の US3 の 2）: `joinAfterAbort` で描画の失敗のあとに片付けない写しで `noPartialVideoInv` の違反が、どの中断でも片付けない写しで `noPartialOutputInv` の違反が見つかることを、scratchpad の写しで確かめる。写しはリポジトリに入れない。

---

## Phase 6: Polish & Cross-Cutting Concerns

- [X] T028 `specs/current/spec.md` の EXP-009（825 行目）に、出力先の決まり（仮の名前で書いて置き換える、失敗したら仮のものを消して出力先に触らない、普通のファイルでない出力先は直接書く、強制終了の残りは次の起動か次の同じ名前の書き出しで片付く、控えを書けないときは残りうる）を書く（spec の FR-009、research.md R11）。
- [X] T029 `specs/current/spec.md` の末尾（018 の節のあと）に「026 の反映で分かった、main からの変化（2026-12-22）」の節を足す（research.md R11 に挙げたこと、控えのフォルダができること、ログの警告が増えることを含める）。010・012 の節（1461・1495・1497 行目）は変えない。
- [X] T030 5 ターゲットのクロスビルドを流す（憲章 VI。今の手順のとおり）。Windows の実機での確かめ（`rename` の置き換え、`OpenProcess`、`%APPDATA%` の控え、エクスプローラーに見える仮のファイル）は、#27 に足す項目として記録に書く（issue への書き込みは利用者に聞いてから）。
- [X] T031 全部のモデルを流す（quickstart.md 3 の最後。モデルを渡さない `tools/quint-check.sh` を、`.git` の読める clone で流す）。`all passed` と、`grep -n knownViolation specs/025-quint-model-review/export_fallback.qnt` が何も出さないことを確かめる（SC-004）。
- [X] T032 quickstart.md 4（文書）を確かめ、spec・plan・research・data-model・contracts に、実装で決めたこと（ファイルの名前、関数の置き場所、試験の作り方）と食い違う記述が無いかを見て直す。

---

## Dependencies & Execution Order

- Phase 1 → Phase 2 → US1（Phase 3）。US1 の中は、試験（T007〜T011）→ 実装（T012〜T019）→ 確かめ（T020・T021）。
- US2（T022・T023）は、ほかに頼らないので、いつでも進められる。
- US3（T024〜T027）は、US1 の決まり（仮のものを消す時点）が T012 で固まってから。
- Polish の T028・T029 は US1 のあと、T031 は US3 のあと、T032 は最後。

## Parallel Example

- T010 と T011（別のファイルの試験）、T017 と T018（別のファイルの実装）は並べられる。
- US2 の T022 と T023 は、US1 の作業と並べられる。

## Implementation Strategy

- MVP は US1（#34 そのもの）。T021 まで終えたら、利用者に途中の結果を見せる。
- US2 は文書だけなので、US1 の待ち時間に進める。
- コミット・push・PR は、それぞれ利用者に聞いてから行う。

## 記録

（実装のときに、ここへ足す）

### US2・US3

- T022（2026-12-22）: `specs/current/spec.md` の EXP-002 の GUI の項目（803 行目）の末尾に、3 つの文を足した（確かめの画面で本体の窓の `×` を押したら何も書かずにアプリを終える。書き出し中に `×` を押してその書き出しが確かめの画面になる場面で終わったら、確かめの画面を出さずに終える。確かめの画面の右上の `×` は［やめる］と同じ）。変えたのはこの 1 行だけで、EXP-002 の「出典」の行と EXP-009 は触っていない。コードの今の動きは `src/studio/studio_host.zig` の 10895 行目（`.close_requested => running = false`）と 11148〜11149 行目（`exit.close_requested` なら `running = false`）で確かめた（分岐元 `b6a6096` と同じ中身のとき）。
- T023（2026-12-22）: `specs/012-bugfix-and-reload/spec.md` の Edge Cases（194 行目）と FR-003（217 行目）のすぐ下に、注を 1 行ずつ足した。`git diff --numstat` は「足した 2 行・消した 0 行」で、本文は変えていない。
- T024（2026-12-22）: `joinAfterAbort` から `val deleted` を外し、どの理由の中断でも `video_partial' = false`・`on_disk' = 0` にした。`noPartialVideoInv` から `or abort_reason == RenderError` を外した。`noPartialOutputInv`（research.md R10 の 2 つの式）を 15 番として足し、`allInvariants` に入れた（14 個 → 15 個）。「Broken by the code today」の節を `knownViolationNoPartialVideo` ごと消した。`grep -c knownViolation` は 0（直す前は 2）。
- T025（2026-12-22）: コメントは内容で探して直した。冒頭の対象の説明、コードの場所（`video_exporter.zig` と `frame_sink.zig` の項目）、「What this cannot check」（仮の名前と置き換えの手順は表していないこと）、「Known difference … (not fixed in 025)」の 2 項目（#35 は今の動きを正とした、#34 は直した）、不変条件の一覧の 11 番と 15 番、`joinAfterAbort` と `helperStop` のコメント。research.md R10 の「747〜748 行目」は、`helperStop` のコメント（直す前の 754〜755 行目）のことだった。コメントの中の `src` の行は 025 の作業ツリーのまま残し、026 の片付けは行ではなく関数の名前（`exportMedia`）と 026 の data-model.md 2・3 節で指した。US1 の実装のあとの行に合わせ直すのは、未確認（US1 が実装中で、行が決まっていないため）。
- T026（2026-12-22）: `tools/quint-check.sh specs/025-quint-model-review/export_fallback.qnt` を箱の中（quint 0.35.0）で流し、`quint-check: all passed`。ok の行は 14（typecheck 1、`allInvariants` の run 1（10 万サンプル・40 ステップ）、witness 12（100 万サンプル・40 ステップ。12 個とも reached））で、025 で全部のモデルを流したときの、このモデルの 14 行と同じ数。かかった時間は 1 分 32 秒（枠待ちと箱の起動を含む）。025 は全部のモデルで 4 分 15 秒で、このモデルだけの時間の記録は無い。verify（Apalache）は流していない（T026 の範囲の外）。
- T027（2026-12-22）: scratchpad の写しで確かめた（リポジトリには入れていない）。`quint run --max-samples=100000 --max-steps=40` で、不変条件を 1 つずつ指定した。
  - 写し A（`joinAfterAbort` で、描画の失敗（`RenderError`）のあとだけ片付けない）: `noPartialVideoInv` が `[violation]`（2.3 秒）。`noPartialOutputInv` も `[violation]`（0.3 秒）。
  - 写し B（`joinAfterAbort` で、どの中断でも片付けない）: `noPartialOutputInv` が `[violation]`（0.1 秒）。`noPartialVideoInv` も `[violation]`（0.3 秒）。
  - 直したモデル（同じ引数）: `noPartialVideoInv` が `[ok]`（24.9 秒）、`noPartialOutputInv` が `[ok]`（21.2 秒）。

### US1・Phase 2・仕上げ（2026-12-22。中断のメモを含む）

- T001: 直す前（`b6a6096` を `git archive` で取り出し、新しいキャッシュ）の `zig build test` は 918 件がすべて通過、4 分 7 秒。起動の時間は T021 で、同じ回に直す前と後を並べて測った。
- T002: research.md R5・R8 に挙げた行は、作業ツリーの grep と合っていた。
- T003〜T006: 部品は `src/media/staged_output.zig`（仮の名前・置き換え・片付け・控え）。試験 14 件が通過。控えの置き場は `last_export_dir` と同じフォルダの `pending_exports/`。ログの警告は今の書き出しと同じ英語の形（`export: could not ...`）。
- 実装で決めたこと（research.md R1・R5 に書いた）: 出力先がシンボリックリンクなら直接書く。前からある同じ名前のファイルが読み取りだけなら、今と同じく権限の失敗にする（書き始める前に書き込みで開いて確かめる）。
- T007〜T011・T009: 026 の試験を `video_exporter.zig`（末尾の「026」の節）・`server.zig`・`commands.zig` に足し、書きかけが残ることを確かめていた 3 か所（APNG・GIF、Animated SVG、切り替えた連番PNG）を直した。試験用の偽の ffmpeg が `<出力>.args` に書く GUI の試験 2 件は、仮の名前の側を読むように補助の関数（`studio_host.zig` の `testReadFfmpegArgsAlloc`）を直した。
- T012〜T019: `exportMedia`・`writeSequenceStaged`（`frame_sink.writeSequenceInto` を置き換え）・012 の削除・MCP の `writeSnapshotFile`・`zvr view --out`・`main.zig` の起動のときの片付け。
- T021: CLI で、途中のステップを壊したフォルダを書き出した。偽の ffmpeg が 32768 バイト（2 フレーム）を受け取ってから失敗し、前からのファイル（GIF・APNG・MP4・`-o seq/`）が中身ごと残り、仮のものと控えは 0 個。壊していないデータでは成功して置き換わった。起動のときの片付けで、動いていないプロセスの控えの仮のもの 3 個と控え 4 個が消え、`.zvr-tmp` で終わらない `out.gif` は残った。起動の時間（`zvr --version`、ReleaseSafe、30 回の中央値、2 巡）: 直す前 2.70 ms・3.00 ms、直したあと 2.78 ms・2.86 ms。控え 10 件のときも 3.1〜3.7 ms。
- T028・T029: 現行仕様の EXP-009 に決まりを足し、末尾に 026 の節を足した。
- T030: 5 ターゲットのクロスビルドはすべて通った（2 分 2 秒）。Windows の実機の確かめ（`rename` の置き換え、`OpenProcess`、`%APPDATA%` の控え、エクスプローラーに見える仮のファイル）は #27 に足す項目（issue への書き込みは利用者に聞いてから）。
- T031: 全部のモデル（clone、直した `export_fallback.qnt` を入れた）で `quint-check: all passed`、5 分 47 秒。`grep -c knownViolation` は 0。
- モデルのコメントの行番号を、直したあとのコードに合わせた（`studio_host.zig` 10895→10898、11148→11151、`frame_sink.zig` の 424 行目より後ろは 10 行前へ、`video_exporter.zig` 349-355→369-383）。

### 中断（2026-12-22、利用者の依頼で止めた）

- T020（新しいキャッシュで全部の試験）が、GUI の進み具合の試験（`studio_host.zig` の「GUI export progress: 60 frames ...」）で止まった。偽の ffmpeg は 6 フレーム（98304 バイト）を受け取って次を待ち、試験の本体のスレッドはすべて `futex_do_wait` だった。42 分で止めた。キャッシュありの全部の実行（その前の回）では、この試験は通っていた。
- この試験だけを 20 回ずつ流して比べる途中で止めた。直す前のコードは 20 回とも通過（止まり 0）。直したあとのコードは流している途中で止めたので、結果は無い。
- 再開のときにすること: 直したあとのコードでこの試験を 20 回流し（台本は scratchpad の `i026/rep.sh`）、止まるかを確かめる。止まるなら 026 の変更が原因として直す（仮の名前のファイルを ffmpeg と補助スレッドが扱う所を疑う）。止まらないなら、まれに起きる止まり方として、直す前でも起きるかを回数を増やして確かめ、相談の形で出す。そのあと T020・T032 を行う。

### 再開（2026-12-22）

- 止まった GUI の進み具合の試験を、直したあとのコードで単独で 20 回流した: 20 回とも通過（止まり 0）。GUI の試験の 1 本（124 件）を、直す前と後で 6 回ずつまるごと流した: どちらも 6 回とも通過、1 回 33〜36 秒。止まりは再現しなかった。中断の節の 42 分の止まりの原因は、未確認（再現しないため）。
- T020: 新しいキャッシュ（ボリューム zvr-026full2）で `zig build test --summary all`: 933/933 が通過、飛ばした数 0、Build Summary 50/50、3 分 9 秒。T001 の基準（918）から 15 件増えた（`staged_output.zig` の 14 件と、`video_exporter.zig` の「026 US1」の 1 件）。"failed command:" の行と ffmpeg の失敗の文は、試験が出す既存の出力で、まとめは成功。
- T032: 実装で決めたことに合わせて直した: plan.md（`staged_output.zig` の置き場所、`writeSequenceInto` の注）、research.md R1・R5・R8・R10（シンボリックリンク、読み取りだけのファイル、置き場所、R10 の行番号の誤り）、data-model.md 1・2 節（出力先のフォルダがあるかは置き換えのときに調べる、`writeSequenceStaged`）、contracts の 1 節（シンボリックリンク、警告の文の形）。quickstart 4: `git diff` で、現行仕様は EXP-002 の 1 行の書き換えのほかは足した行だけ（17 行足し・1 行消し）、010・012 の節は変わっていない。012 の spec は 2 行足し・0 行消し。

### 振る舞いの変化の了承（2026-12-22）

- 報告で出した 4 つ（CLI・MCP で同じ名前に書いて失敗したとき前のファイルが残る、書き出しの間だけ仮のファイルと控えができる、`export:` の警告が増える、シンボリックリンクの出力先は直接書く）を、そのまま進めると決めた。GUI は同じ名前があると `_001` などの新しい名前で書く（FR-009）ので、1 つ目と 4 つ目は CLI・MCP だけの話。GUI でシンボリックリンクの名前を選んだときの動きは、試験でも手でも確かめていない。
