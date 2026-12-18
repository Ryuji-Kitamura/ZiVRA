# Tasks: 不具合の直しと、フォルダの再読み込み（`012-bugfix-and-reload`）

**Input**: `specs/012-bugfix-and-reload/` の `spec.md`・`plan.md`・`research.md`・`data-model.md`・`contracts/`（`cli-and-mcp.md`・`gui-behavior.md`）・`quickstart.md`

**Prerequisites**: `plan.md`・`spec.md`。`.specify/extensions.yml` は無いので、hooks は無し。

**Tests**: 要る。spec の SC-001〜SC-008・SC-001a と FR の確かめ方を、実装より先に置く（憲章 V、011 と同じ進め方）。

## 書き方

- 形式: `- [ ] T001 [P] [US1] 説明（ファイルのパス）。根拠: FR・SC・契約の節`。`[P]` は並べて進めてよいもの（別のファイルで、終わっていないタスクに頼らない）。`[US1]`〜`[US5]` は spec のユーザーストーリー（US1 ffmpeg が無いときの確かめ、US2 フォルダの画面、US3 比較サマリ、US4 識別色、US5 再読み込み）。準備・基礎・F-001〜F-003・最後の段には付けない。
- 試験を書くタスクは、実装のタスクより前に置く。型・関数の宣言と仮の実装を先に置いて試験を赤（失敗）にし、実装で緑にする。「今のコードで緑のはず」と書いたものは、赤にならなくてよい。
- 同じファイルを 2 つのタスクが同時に直さない。`[P]` は、ファイルが重ならないものだけに付けた。
- ビルド・試験・quint は、docker の `p3-dev:latest` の中で `.refactor/scripts/zrun.sh <ボリューム> <命令>` で流す。docker の箱は同時に 1 つ（zrun.sh の 1 枠）。docker を使わない作業（読む・書く）は並べてよい。
- 行番号は 2026-12-17 の作業ツリー。ずれていたら、関数名で探す。

---

## Phase 1: 準備

- [X] T001 今の基準を採る: 空のボリュームで `zig build` と `zig build test` を流し、`702/702 tests passed` を控える。5 つのクロスビルド（Linux x86_64・aarch64、Windows x86_64、macOS aarch64・x86_64）も通ることを控える（結果は `specs/012-bugfix-and-reload/tasks.md` の末尾の「記録」に書く）。根拠: SC-008
- [X] T002 [P] 書き換える試験を読み、tasks の記録に一覧を書く: `src/cli/commands.zig` の `:3498`・`:3632`・`:2278` の試験、`src/mcp/server.zig` の `:3557`・`:4651` の試験、`src/studio/studio_host.zig` の `:2994`・`:3365` の試験（動画の形式を書き出すか）、`src/ui/help_texts.zig:174`・`src/ui/studio_overlay.zig:12473`（「比較表」）。根拠: `research.md` 1.4 節・4 節
- [X] T003 Quint のモデル `specs/012-bugfix-and-reload/reload.qnt` を作り、`quint verify` で不変条件 4 つ（`plan.md` の「Quint のモデルの要否」）と到達の確認 2 本を確かめる。結果（手数・時間・`[violation]` の有無）を記録に書く。根拠: 憲章 III、`plan.md`
- [X] T004 今の 6 つのモデル（`specs/001-mvp/streaming.qnt`・`specs/002-viewer-studio/playback.qnt`・`specs/003-cross-platform/ui_viewport.qnt`・`specs/005-simulation-comparison/layer_sync.qnt`・`specs/008-export-progress-ui-scale/export_progress.qnt`・`specs/011-ui-redesign/ui_shell.qnt`）が、今のまま通ることを確かめる（書き換えない）。根拠: 憲章 III

---

## Phase 2: 基礎（ほかのフェーズが使う口）

- [X] T005 [P] `FfmpegFallback` を文字列から読む関数を足し、値の表の試験を置く（CLI の綴り `fail`・`png-seq`、MCP の綴り `fail`・`png_sequence`・`png-seq`、大文字、空、知らない値）。`src/export_config/export_config.zig`。根拠: `data-model.md` 2 節（`FfmpegFallback` の読み取り）、`contracts/cli-and-mcp.md` 1 節・3 節
- [X] T006 [P] 事前の確かめの関数を公開する: 候補・コーデックを受けて、使える ffmpeg か、理由（`ffmpeg_not_found`・`encoder_unavailable`）と試した候補の一覧を返す（中身は `chooseFfmpeg`）。偽の probe を渡す試験を置く。`src/media/ffmpeg_job.zig`。根拠: FR-001、`research.md` 1.2 節
- [X] T007 [P] `DatasetSequence.opened_from_directory`（bool）を足し、`openDirectory` を通ったときだけ `true` にする。フォルダ → `true`、ファイル 1 つ・ファイル複数・ZIP・tar・PVD・`.gz` → `false` を確かめる試験を置く。`src/mesh/dataset_sequence.zig`。根拠: `data-model.md` 4.1 節（`DatasetSequence.opened_from_directory`）、`research.md` 3.1 節
- [X] T008 [P] UI の型の宣言だけを足す（中身は後のフェーズ）: `ExportModalPhase.confirm_fallback`、`FallbackPrompt`（`reason`・`tried`・`codec`）、`UiAction.export_fallback_accept`・`toggle_compare_hud_collapsed` を `src/ui/ui_state.zig` に、`WidgetKind.compare_hud_header`・`compare_hud_row`・`pane_label` を `src/ui/overlay_layout.zig` に。網羅の `switch`（`dismissExportResult`・`exportResultShown`・`closeTopModal`・`studioEscapeTarget`・`pendingExportStep` など、`research.md` に挙げたもの）は、今の段階と同じ扱いで通るようにしておく。コンパイルが通り、702 件が緑のまま。根拠: `data-model.md` 1.1 節（`ExportModalPhase.confirm_fallback`）・1.2 節（`FallbackPrompt.reason`・`FallbackPrompt.tried`・`FallbackPrompt.codec`）・1.4 節・3 節

**Checkpoint**: 702 件が緑で、新しい試験（T005〜T007）が緑。

---

## Phase 3: US1 ffmpeg が無いときは、書き出す前に知らされ、続けるかを選べる（Priority: P1）🎯 MVP

**Goal**: GUI は書き出しの前に確かめて尋ねる。CLI・MCP は既定で失敗にし、指定があるときだけ連番PNG にする。

**Independent Test**: ffmpeg を見つからない場所にして、GUI・CLI・MCP から MP4 を書き出し、`quickstart.md` 2〜4 節の結果になる。

### 確かめ方（先に書く）

- [X] T009 [P] [US1] CLI の試験を書き換える・足す: 既定ではエラー（終了コード `1`、標準エラーの 3 行、ファイルができない）、`--ffmpeg-fallback png-seq` で今と同じ結果、知らない値で終了コード `2`。T002 の CLI の 3 件を、この形に直す。`src/cli/commands.zig`。根拠: FR-005・FR-005a、`contracts/cli-and-mcp.md` 1 節、SC-001
- [X] T010 [P] [US1] MCP の試験を書き換える・足す: 既定ではツールのエラー（文に `ffmpeg_fallback` の案内）、`ffmpeg_fallback: "png_sequence"` で今と同じ応答（`fallback_reason: "ffmpeg_not_found"`）、`tools/list` のスキーマに `ffmpeg_fallback`、知らない値のエラー。T002 の MCP の 2 件を、この形に直す。`src/mcp/server.zig`。根拠: FR-005・FR-005b・FR-005c、`contracts/cli-and-mcp.md` 3 節
- [X] T011 [US1] GUI の書き出しの段階の試験を書く: 偽の確かめ（使えない）で［書き出し］→ `confirm_fallback`（描画の回数 0、ファイル 0）、［連番PNG で書き出す］→ `<名前>_frames`、［やめる］・Esc・スクリム → `configuring`（設定が残る）、使えるときは今と同じ、途中の失敗（偽の ffmpeg が 0 以外で終わる）→ `confirm_fallback`（理由 `ffmpeg_failed`、書きかけが消えている）。`src/studio/studio_host.zig`。根拠: FR-001〜FR-004、US1 の 1〜5、SC-001
- [X] T012 [US1] overlay の試験を書く: 確かめの画面の文（`contracts/gui-behavior.md` 1 節、理由 3 つ）、ボタン 2 つの当たり判定、論理 800x600・拡大率 2.0 で収まること、`data-model.md` 1.3 節の表の 5 行（011 の `ui_shell.qnt` の不変条件との照らし合わせ）。`src/ui/studio_overlay.zig`。根拠: FR-002・FR-003、`data-model.md` 1.3 節

### 実装

- [X] T013 [P] [US1] CLI: `--ffmpeg-fallback` を読み（T005 の関数）、既定 `.fail` を渡す。`FfmpegNotFound`・`FfmpegEncoderUnavailable`・`FfmpegFailed` を `contracts/cli-and-mcp.md` 1.1 節の 3 行に直す。使い方の文に足す。`src/cli/commands.zig`・`src/cli/flags.zig`。根拠: FR-005a
- [X] T014 [P] [US1] MCP: `parseExportMediaOptions` に `ffmpeg_fallback` を足し、既定 `.fail` を渡す。エラーの文（`contracts/cli-and-mcp.md` 3.1 節）、`tools/list` のスキーマ。`src/mcp/tool_options.zig`・`src/mcp/server.zig`。根拠: FR-005b・FR-005c
- [X] T015 [US1] GUI の host: `.export_media` を受けた所（`studio_host.zig:1960`）で、動画なら T006 の関数で確かめる。使えなければ `host.pending_fallback` に要求を控え、`FallbackPrompt` を overlay に渡して `confirm_fallback` へ。使えれば `.fail` を渡して今の流れへ。`export_fallback_accept` で形式を `png_sequence` にして流れへ入れる。書き出しが `FfmpegFailed` を返したら `confirm_fallback`（`ffmpeg_failed`）へ。`src/studio/studio_host.zig`。根拠: FR-001〜FR-004、`plan.md` Design 1 節、`data-model.md` 1.2 節（`FallbackPrompt.reason`・`FallbackPrompt.tried`）
- [X] T016 [US1] GUI の overlay: `confirm_fallback` の画面を描き（今の完了・失敗の枠）、当たり判定と Esc・スクリムを足す。文は `ui_state.zig` に置く。`src/ui/studio_overlay.zig`・`src/ui/ui_state.zig`。根拠: FR-002・FR-003、`contracts/gui-behavior.md` 1 節、`data-model.md` 1.1 節（`ExportModalPhase.confirm_fallback`）・1.2 節（`FallbackPrompt.codec`）
- [X] T047 [US1] 書き出しで ffmpeg を起動する所に `.create_no_window = true` を足す（Windows 以外では使われない）。Windows x86_64 のクロスビルドが通ることを確かめ、実機での確認（SC-009）を記録に「未確認（実機が無い）」と書く。`src/media/frame_sink.zig`。根拠: FR-027、SC-009
- [X] T017 [US1] README の「使える ffmpeg が無いときは、連番PNG で保存します。」（`README.md:57`）を、GUI は尋ねること、CLI・MCP は指定があるときだけ連番PNG にすることに書き換える。`README.md`。根拠: spec の「現行仕様との差分」

**Checkpoint**: T009〜T012 が緑。`quickstart.md` 2・3 節を CLI・MCP で流して、期待どおり。

---

## Phase 4: US2 見慣れた画面でフォルダを選べる（Priority: P1）

**Goal**: Windows のフォルダの選択を、エクスプローラーの形の画面にする。

**Independent Test**: Windows の実機で `quickstart.md` 5 節（利用者が確かめる）。手元では、クロスビルドと関数表の試験まで。

### 確かめ方（先に書く）

- [X] T018 [US2] 関数表の試験を書く: `IFileOpenDialog` の関数表の項目の数が 29、`IShellItem` が 8、GUID 3 つの値（`research.md` 2 節）。OS に依存しない形で、宣言だけを確かめる。`src/platform/dialog.zig`。根拠: FR-006、`research.md` 2 節

### 実装

- [X] T019 [US2] Windows の `chooseFolder` を、`IFileOpenDialog`（`FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST`、`SetFolder` に `start_dir`、`GetResult` → `GetDisplayName(SIGDN_FILESYSPATH)` → `CoTaskMemFree`、キャンセルは `0x800704C7`）で書き、作れなければ今の `SHBrowseForFolderW` へ下がる。PowerShell とアプリ内ピッカーへの下がり方は今のまま。`src/platform/dialog.zig`。根拠: FR-006〜FR-008、`plan.md` Design 2 節
- [X] T020 [US2] Windows x86_64 のクロスビルドが通ることを確かめ、実機での確認を記録に「未確認（実機が無い）」と書く。根拠: 憲章 VI

**Checkpoint**: T018 が緑、Windows のクロスビルドが通る。

---

## Phase 5: US3 比較サマリが、名前も操作も分かりやすい（Priority: P2）

**Goal**: 呼び名を「比較サマリ」にそろえ、カードの行・見出し、ペインの名前の札を押せるようにする。

**Independent Test**: レイヤーを 2 つ開き、`quickstart.md` 4 節の 2 を確かめる。

### 確かめ方（先に書く）

- [X] T021 [P] [US3] ヘルプの試験を直す: 見出しの期待値（`help_texts.zig:174`）を「比較サマリ」に、説明の文（`contracts/gui-behavior.md` 3 節）。`src/ui/help_texts.zig`。根拠: FR-009
- [X] T022 [US3] overlay の試験を書く: 左パネルのボタンの文が「比較サマリ」、カードの見出しを押すと折りたたむ・開く（高さ 28px）、行を押すと `.layer_set_active` がその行の id、ペインの名前の札を押すと同じ、押してもカメラが動かない、折りたたんだカードと開いたカードを描いた場面で `validation_errors: 0`、書き出しの HUD は折りたたみに関係なく開いた形。試験の名前 `studio_overlay.zig:12473` を直す。011 の網羅の試験（SC-011-1、`studio_overlay.zig:13048` 付近）で US1 の作業のときに確かめの対象から外した `toggle_compare_hud_collapsed` を、対象に戻す。`src/ui/studio_overlay.zig`。根拠: FR-009〜FR-013、US3 の 1〜5、SC-003・SC-004

### 実装

- [X] T023 [P] [US3] ヘルプの見出しと説明を「比較サマリ」に変える。`src/ui/help_texts.zig`。根拠: FR-009
- [X] T024 [US3] 行の矩形の関数 `compareHudRowRect` を `src/ui/overlay_layout.zig` に作り、描画（`studio_overlay.zig:6528-6529`）と当たり判定で使う。見出し・行・ペインの名前の札（`paneLabelRects`）の当たり判定を `.card` の前に足す。`compare_hud_collapsed` と三角のアイコン、折りたたんだ高さ。左パネルのボタンの文。`src/ui/overlay_layout.zig`・`src/ui/studio_overlay.zig`。根拠: FR-009〜FR-013、`data-model.md` 3 節（`StudioOverlay.compare_hud_collapsed`）、`plan.md` Design 3 節
- [X] T025 [US3] ショートカット・メニューの一覧の文に「比較表」があれば「比較サマリ」に変える（`src/ui/overlay_texts.zig`・`src/ui/menu_model.zig` を検索して確かめる）。根拠: FR-009

**Checkpoint**: T021・T022 が緑。

---

## Phase 6: US4 スカラーのときに、単色の色が選ばれているように見えない（Priority: P2）

**Goal**: スカラーのときは見本を薄く、枠を付けない。左パネルの行に識別色の丸。

**Independent Test**: `quickstart.md` 4 節の 3。

### 確かめ方（先に書く）

- [X] T026 [US4] overlay の試験を書く: 配色がスカラーのとき、見本の頂点の色の透明度が 0.35 で、選択の枠の頂点が無い。押すと単色になる（今と同じ）。単色のときは今と同じ。左パネルの行に識別色の丸（直径 8px、色は `tint_rgb`）があり、名前の矩形が 14px 右へずれる。`src/ui/studio_overlay.zig`。根拠: FR-014・FR-015、US4 の 1〜4、SC-005

### 実装

- [X] T027 [US4] 見本の描き方を配色で分け、左パネルの行に丸を描き、`layerNameRect` をずらす。`src/ui/studio_overlay.zig`。根拠: FR-014・FR-015、`contracts/gui-behavior.md` 4 節、`plan.md` Design 4 節

**Checkpoint**: T026 が緑。

---

## Phase 7: US5 フォルダに増えたファイルを、開き直さずに取り込める（Priority: P2）

**Goal**: ［再読み込み］（F5）で、フォルダで開いたレイヤーの一覧を作り直し、同じファイルを表示し続ける。

**Independent Test**: `quickstart.md` 4 節の 4。

### 確かめ方（先に書く）

- [X] T028 [P] [US5] `src/mesh/reload.zig`（新規）に `findStepByName`・`countMissing` の宣言と、`data-model.md` 4.3 節の表の 6 行の試験を置く。`src/root.zig` に足す。根拠: FR-021・FR-022、`data-model.md` 4.3 節、`reload.qnt` の不変条件
- [X] T029 [P] [US5] `LayerManager.replaceSeq` の試験を書く: 設定（`id`・`name`・`source_path`・`appearance`・`representation`・`visible`）が残る、`step_cache` が空、`uploaded_step` が null、`stats.step_count` が新しい数、スカラーの番号が範囲の外なら 0。`src/mesh/layer_manager.zig`。根拠: `data-model.md` 4.2 節（`LayerManager.replaceSeq`）
- [X] T030 [P] [US5] `menu_model` の試験を書く: F5 で `Command.reload`（3 つの OS）、「ファイル」メニューの「フォルダを開く…」の下に「再読み込み」（表記 `F5`）、文字の入力中・モーダルの間は引かない。`src/ui/menu_model.zig`。根拠: FR-019、`data-model.md` 4.4 節（`Command.reload`）
- [X] T031 [US5] host の試験を書く（一時フォルダに `.vtk` を書いて開く）: ファイルを足して再読み込み → ステップ数が増え、同じファイルを表示。表示していないファイルを消す → トースト「1 個のファイルが見つからなくなりました」。表示していたファイルを消す → 前のファイル。データが無くなった・フォルダが消えた → 前の一覧のまま、トースト。フォルダで開いたものが無い → 何もせずトースト。同じ名前の中身を書き換える → 新しい中身。再生中 → 再生が続く。書き出しの段階の間 → 何もしない。読み込みの途中で再読み込み → 古い結果が表示に入らない（`epoch`）。識別色・名前・順番が残る。時間軸を名前で選び直す。一覧が縮む再読み込みを、最後のステップを読み込んでいる途中に行っても、番号が新しい総数の中に収まる（`reload.qnt` の `globalStepBoundsInv`。T003 の mutation で見つかった道）。`src/studio/studio_host.zig`。根拠: FR-019〜FR-026、US5 の 1〜7、Edge Cases、SC-006・SC-007、`contracts/gui-behavior.md` 5 節

### 実装

- [X] T032 [P] [US5] `findStepByName`・`countMissing` を実装する（自然な順は `zip_source.naturalLessThan`）。`src/mesh/reload.zig`。根拠: `research.md` 3.4 節
- [X] T033 [P] [US5] `LayerManager.replaceSeq` を実装する。`src/mesh/layer_manager.zig`。根拠: `data-model.md` 4.2 節（`LayerManager.replaceSeq`）、`research.md` 3.2 節
- [X] T034 [P] [US5] `Command.reload`、F5、「ファイル」メニューの項目、ショートカットの一覧を足す。`src/ui/menu_model.zig`・`src/ui/overlay_texts.zig`。根拠: FR-019、`data-model.md` 4.4 節（`Command.reload`）
- [X] T035 [US5] host の再読み込みを、`plan.md` Design 6 節の 7 つの手順で実装する（open は鍵の外、差し替えは鍵の中、`gpu_keys[id]` を消す、`resetDatasetShape`、時間の候補の探し直しと名前での選び直し、再生の継続、トースト）。`undo_stash` の層は対象にしない。`src/studio/studio_host.zig`。根拠: FR-019〜FR-026、`research.md` 3.2〜3.4 節、`data-model.md` 4.1 節（`DatasetSequence.opened_from_directory`）

**Checkpoint**: T028〜T031 が緑。`reload.qnt` の不変条件と、T031 の試験が対応している（記録に対応表を書く）。

---

## Phase 8: F-001〜F-003（.refactor/findings.md）

**Goal**: CLI の `--preset fit` を MCP と同じ意味にする。F-002・F-003 の doc コメントを今の動きに合わせる。

### 確かめ方（先に書く）

- [X] T036 [P] CLI の `--preset fit` の試験を書く: `parsePreset("fit")` が `.fit`、CLI の書き出しと MCP の `p3_set_camera {preset:"fit"}` → 描画で、同じデータ・同じ大きさのカメラ（target・distance・yaw・pitch）が同じ。今の CLI の `fit`（等角として受ける）と画素が同じかを比べ、結果を記録に書く。`src/cli/commands.zig`・`src/render/camera.zig`。根拠: FR-016、SC-001a、`research.md` 5 節

### 実装

- [X] T037 `CameraPreset.fit` を足し、`applyPreset(.fit)` は向きを変えない。書き出しで `.fit` のときは、向きを入れてから `fitBoundsKeepOrientationAspect` で収める。`parsePreset` と使い方の文に `fit`。`src/render/camera.zig`・`src/media/video_exporter.zig`・`src/cli/flags.zig`。根拠: FR-016、`data-model.md` 2 節（`CameraPreset.fit`）、`contracts/cli-and-mcp.md` 2 節
- [X] T038 [P] doc コメントだけを直す（動きと試験は変えない）: `activeLayerRow`（`src/ui/ui_state.zig:706`）の条件、`SliceConfig.eql`（`src/mesh/playback_controller.zig`）の NaN は入らない前提、`LayerStepCache.clear`・`effectiveLayerScalarRange`（`src/mesh/layer_manager.zig`）と `defaultCodecFor`（`src/export_config/export_config.zig`）の前提。根拠: FR-017・FR-018、spec の「調べたこと」の F-001〜F-003

**Checkpoint**: T036 が緑。

---

## Phase 9: 最後の段

- [X] T039 `zig build test` をすべて流し、件数（702 + 足した数）と、書き換えた試験の一覧を記録に書く。根拠: SC-008
- [X] T040 5 つのクロスビルドを流す。根拠: 憲章 VI
- [X] T041 `quint verify` で `reload.qnt` と今の 6 つのモデルを流す。根拠: 憲章 III
- [X] T042 `quickstart.md` 2・3 節（CLI・MCP）を、ReleaseFast のビルドで流して、結果を記録に書く。根拠: SC-001・SC-001a
- [X] T043 `quickstart.md` 4 節（GUI）を WSLg で確かめる。確かめられなかったものは「未確認（理由）」と記録に書く。根拠: SC-002〜SC-007
- [X] T044 変更全体に simplify を 1 回かける（実装の担当とは別）。直したら T039 をもう一度流す。
- [X] T045 現行仕様に反映する: `specs/current/spec.md` の該当の要件（EXP-002・EXP-014・EXP-015・EXP-AC02・EXP-AC06・MCP-004・UI-015・UI-AC10・LAYER-012・LAYER-017・LAYER-AC08・DATA-005、UI の節のメニューとショートカット、CLI と MCP の対応表の［全体表示］、CLI の引数の一覧（`specs/current/spec.md:968` の `--preset <isometric|front|top|side>` に `|fit`、`--ffmpeg-fallback`）、「比較表」「比較 HUD」の呼び名）を直し、末尾に「012 の反映で分かった、main からの変化（2026-12-xx）」の節を足す（既存の節は書き換えない）。`specs/current/spec.md`。根拠: spec の「現行仕様との差分」
- [X] T046 `.refactor/findings.md` の末尾に、F-001〜F-003 を 012 で片付けたことを、新しい節で足す（既存の節は書き換えない）。根拠: findings.md の「扱いの決定」

---

## 追加（2026-12-18）

- [X] T048 [US5] 再読み込みのあと、時間の候補の数・スカラーの数が変わって表示の形を作り直したときも、再生していたら再生を続ける。先に試験（形が変わる再読み込みの前後で再生中のまま）を書く。`src/studio/studio_host.zig`。根拠: spec の Edge Cases「再生中に再読み込みした」、利用者の決定（2026-12-18）
- [X] T049 [US1] 動画の書き出しで、ffmpeg を起動する前に保存先のファイルを作れるかを確かめ、作れなければ EXP-020 の文（`recordWriteFailure`・`formatWriteFailure`）で失敗する。先に試験を書く（書き込みできないフォルダ（モード 0555、docker の中は uid 1000）に MP4 を書く: CLI は終了コード 1 で EXP-020 の文・ffmpeg を起動しない、MCP はツールのエラーで EXP-020 の文、GUI は確かめの画面ではなく失敗の画面に EXP-020 の文、どれもファイルが残らない。空きが無い場合は `/dev/full` が無いので未確認と書く）。根拠: FR-028、利用者の決定（2026-12-18）

## Dependencies & Execution Order

- Phase 1 → Phase 2 → Phase 3〜8 → Phase 9。
- Phase 3〜8 は、Phase 2 の後なら互いに頼らない。ただし同じファイルを直すので、次の順で 1 つずつ進める。
  - `src/ui/studio_overlay.zig`: T012・T016（US1）→ T022・T024（US3）→ T026・T027（US4）。
  - `src/studio/studio_host.zig`: T011・T015（US1）→ T031・T035（US5）。
  - `src/cli/commands.zig`: T009・T013（US1）→ T036（F-001）。
- ストーリーの間の依存は無い（US5 の再読み込みは、US1 の確かめの段階の間は何もしない、と T031 で確かめるだけ）。

### 並べてよい例

- Phase 2: T005・T006・T007・T008 は別のファイルなので並べてよい。
- US1: T009（CLI）・T010（MCP）は並べてよい。実装の T013・T014 も同じ。
- US5: T028・T029・T030 は並べてよい。実装の T032・T033・T034 も同じ。
- US2（`dialog.zig`）・F-001〜F-003 は、ほかのストーリーと並べてよい（ファイルが重ならない。T037 の `video_exporter.zig` だけは、ほかに直すタスクが無い）。

## Implementation Strategy

- MVP: Phase 1・2 → Phase 3（US1）。利用者が最初に挙げた不具合で、CLI・MCP の振る舞いも変わるので、先に固める。
- 次に US2（P1）。Windows の実機での確認は利用者に頼むので、早めに渡す。
- そのあと US3・US4（UI の中だけ、小さい）、US5（再読み込み）、F-001〜F-003。
- 最後に Phase 9。

## 記録

（実装の間に、基準の値・書き換えた試験・quint の結果・未確認の欄を書き足す）

### T002（書き換える試験。2026-12-17 に読んだ）

- CLI `src/cli/commands.zig:2278`「cli zip inspect, export png/sequence e2e」: 手順 4（`:2443` から）は ffmpeg を指定せず MP4 を書き、終了コード `0` と `frames_written: 3` を見る。ffmpeg の有無で結果が変わる。既定が「失敗」になると、ffmpeg の無い環境で `1` になる。直し方: 引数に `--ffmpeg-fallback png-seq` を足して、今の確かめ（どちらでも 0）を保つ。
- CLI `:3498`「SC-009-9..SC-009-11 (CLI)」と `:3632`「SC-010-1 (CLI, T015)」: ffmpeg を見つからなくして、MP4 が連番PNG になることを見る。直し方: 既定でエラーになる呼び出しを足し、今の期待は `--ffmpeg-fallback png-seq` を付けた呼び出しで残す（T009）。
- MCP `src/mcp/server.zig:3557`「p3_render_snapshot jpg/svg and p3_export_media gif ...」と `:4651`「SC-009-9..SC-009-12 (MCP)」: 同じく `ffmpeg_not_found` を期待している。直し方は CLI と同じ（`ffmpeg_fallback: "png_sequence"`、T010）。
- GUI `src/studio/studio_host.zig:2994`: 連番PNG だけを書き、ffmpeg を動かさない（`:3032` の注記）。変えなくてよい。
- GUI `:3365`: 偽の ffmpeg（`writeFakeFfmpeg`。`-encoders` に答える、`video_exporter.zig:1712`）で MP4 を書く。書き出しの本体（`exportGui` → `exportFromStudioModal`）を直接呼ぶので、`.export_media` の受け口の事前の確かめは通らない。GUI が `.fail` を渡すようにしても、偽の ffmpeg が答えるので結果は変わらない見込み（T015 の後に確かめる）。
- 呼び名: `src/ui/help_texts.zig:174`（見出しの期待値）、`src/ui/studio_overlay.zig:12473`（試験の表の名前「比較表の表示」）。US3 で直す。

- 追記（2026-12-17、T009 の後）: CLI `:3632`「SC-010-1 (CLI, T015)」は書き出しが GIF とフォルダだけで動画が無く、既定が `fail` になっても結果が変わらないため、書き換えなかった（緑のまま）。上の一覧と `research.md` 1.4 節の「書き換える」は、この 1 件については当たらない。
- 追記（同）: 011 の基準のハッシュを比べる試験も影響を受けたので、ハッシュを取る前に 012 で足した分を落とす形にした。CLI の help（`commands.zig` の `sc011_3NormalizeAlloc`、` [--ffmpeg-fallback <fail|png-seq>]` を落とす）と MCP の tools/list（`server.zig` の `sc011_3ToolsListHash`、`p3_export_media` の `ffmpeg_fallback` を落とす）。T037 で `--preset` に `fit` を足すときも、同じ扱いが要る。

### T001（基準。2026-12-17、コードを変える前）

- 空のボリューム（`p3-012-base`）で `zig build` と 5 つのクロスビルド（x86_64-linux・aarch64-linux・x86_64-windows・aarch64-macos・x86_64-macos）がすべて通った（`tmp/012/baseline.sh`、ログ `tmp/012/baseline.log`、rc=0）。
- 空のボリューム（`p3-012-base2`）で `zig build test --summary all`: `Build Summary: 46/46 steps succeeded; 702/702 tests passed`。

### T003・T004（Quint）

2026-12-17。p3-dev（quint 0.35.0）で、`.refactor/scripts/zrun.sh p3-012-quint` を通して 1 箱ずつ流した。リポジトリは読み取り専用で渡されるので、モデルはボリューム（`/work/.zig-cache/q`・`q4`）に写して、そこで流した（`verify` が `_apalache-out` を書くため）。箱の中の 1 本目の `verify` は、Apalache の取得を含むので長い（2 手の暖機で 41 秒）。下の時間は、暖機の後に同じ箱で測った値。

T003（`specs/012-bugfix-and-reload/reload.qnt`、sha256 の先頭 728fa30a9062aa6c）:

- モデルの範囲:
  - 層は 1 つ。読み込みのスレッドは 1 本。読み込み（`workerLoad`）は `loader.mutex` を握った 1 手。
  - 再読み込みは UI の 2 手。`reloadReplace`（鍵の中で一覧を差し替え、`step_cache`・`uploaded_step`・`gpu_keys[id]` を消す）と `reloadReset`（`resetDatasetShape`。総数・`pending_result` の破棄・`epoch` を進める・選び直した番号）。2 手の間に読み込みのスレッドが動ける。
  - ファイル名は 0〜3 の整数で、自然な順を表す。一覧は空でない名前の集合で、足す・消す・中身を変える（同じ名前で世代が変わる）をまとめて 1 つの遷移にした。空の一覧（FR-023）は遷移にしていない。
  - `list_gen` は実装に無い、確かめのためだけの変数。実装は `epoch` だけで古い結果を捨てる。
  - 「表示しているファイル名」は `latest.step`（時間軸の今の番号）の名前。画面の GPU の中身（`shown`）ではない。
  - 書き出しの間は、再読み込みを止めるガードだけ。対応する不変条件は無い。
  - `data-model.md` 4.3 節の表の 5 行目（a10 と a9 の自然な順）と 6 行目（空の一覧）は、モデルの外。T028 の試験だけで確かめる。
- `quint typecheck`: 終了コード 0。
- `quint run --invariant=allInvariants --max-samples=100000 --max-steps=30`: `[ok] No violation found`（約 19 秒）。
- `quint verify --invariant=allInvariants`:
  - `--max-steps=12`: `[ok]`（50 秒）
  - `--max-steps=16`: `[ok]`（150 秒）
  - `--max-steps=20`: `[ok]`（435 秒）
  - 手数の理由: 世代ごとに「読む → 確定 → 受け取る」まで行く道は、最初の表示 4 手、再読み込み 2 手と表示 4 手を 2 回（`MAX_GEN = 2`）で 16 手。20 手はその上に余裕を見た。くり返し流すゲートには `--max-steps=12`（約 1 分）を、モデルを変えたときは `--max-steps=20`（約 7 分）を使う。
- 到達の確認（`quint run --invariant=<名前> --max-samples=20000 --max-steps=30`）: `witnessNoStaleDrop`（読み込みの途中の再読み込みで古い結果が捨てられる）、`witnessNoMoveToPrev`（表示していたファイルが消えて前のファイルに移る）の 2 本とも `[violation]`（期待どおり）。
- モデルが空振りでないことの確かめ（写しの中だけで 1 か所を変えた。本体は変えていない）:
  - `m_cache`（`CLEAR_CACHES = false`、キャッシュを消さない）: `verify --max-steps=12` で `cacheGenInv` が 3 手目で破れる。`verify --invariant=staleResultInv --max-steps=16` でも 8 手目で破れる（古い世代のメッシュが表示に入る）。
  - `m_epoch`（`BUMP_EPOCH = false`、`epoch` を進めず `pending_result` を残す）: `verify --max-steps=12` で 5 手目に破れる。`run` では `staleResultInv`・`cacheGenInv` が破れる。
  - `m_find`（選び直しを常に 0 にする）: `verify --max-steps=12` で 2 手目に破れる（`reselectInv`）。
  - `m_clamp`（`resetDatasetShape` で `active_req.step` を縮めない）: `verify --max-steps=12` で 4 手目に破れる（`globalStepBoundsInv`）。

T004（今の 6 つのモデル。書き換えていない。引数は 011 の tasks.md の T111 と同じ）:

- 流したファイルの sha256 の先頭: 001 `streaming.qnt` 977b1b2c7947f47c、002 `playback.qnt` cfa7b2be705fd619、003 `ui_viewport.qnt` 5c7affd2d6576b64、005 `layer_sync.qnt` 2e06529e9cfec3cd、008 `export_progress.qnt` 3f330c56b0f46c06、011 `ui_shell.qnt` 1d618432ff665bd5（011 の T002 の記録と同じ）。005 は作業ツリーで HEAD から変わっている（`git diff --stat` で 53 行足し、16 行消し）ので、HEAD ではなく今の作業ツリーのものを流した。
- 6 つとも `typecheck` は終了コード 0。
- `run --invariant=allInvariants`（001・002・003・005 は `--max-samples=1000`、008・011 は `--max-samples=100000 --max-steps=40`）: 6 つとも `[ok] No violation found`。
- `verify --invariant=allInvariants`:
  - 001: `[ok]`（`--max-steps=10`、43 秒）
  - 002: `[ok]`（`--max-steps=10`、10 秒）
  - 003: `[ok]`（`--max-steps=10`、12 秒）
  - 005: `[ok]`（`--max-steps=10`、213 秒）
  - 008: `[ok]`（`--max-steps=20`、327 秒）
  - 011: `[ok]`（`--max-steps=6`、194 秒）
- 011 の到達の確認 15 本（`011-ui-redesign/quickstart.md` 3 節の名前、`--max-samples=20000 --max-steps=30`）: 15 本とも `[violation]`（期待どおり）。
- 011 の完了のとき（T111、2026-12-15）と同じく、すべて `[ok]`。

`reload.qnt` の不変条件と、実装の試験の対応（T028・T031 に置く試験）:

- `staleResultInv`（受け取る結果は今の世代のものだけ）:
  - T031「読み込みの途中で再読み込み → 古い結果が表示に入らない（`epoch`）」。
  - T031「表示していたファイルを消す → 前のファイル」で、前のメッシュではなく前のファイルの中身が出ること。
- `cacheGenInv`（キャッシュは同じ世代の同じ番号だけで当たる）:
  - T031「同じ名前の中身を書き換える → 新しい中身」（`step_cache`・`gpu_keys` が古い中身を当たりにしない）。
  - T031「ファイルを足して再読み込み → 同じファイルを表示」（番号がずれても前の番号のキャッシュを使わない）。
- `reselectInv`（同じ名前、無ければ前のファイル、それも無ければ 0）:
  - T028 の表の 1〜4 行目（`findStepByName`）。5 行目は同じ規則に自然な順の比較が加わるもので、比較の部分はモデルの外。
  - T031「ファイルを足して再読み込み → 同じファイル」「表示していたファイルを消す → 前のファイル」。
- `globalStepBoundsInv`（番号は 0〜総数-1、総数はファイルの数）:
  - T031「表示していないファイルを消す」で総数が減ること。
  - `m_clamp` の結果から、一覧が縮む再読み込みを、最後のステップの読み込みの途中で行う試験（番号が新しい総数の中に収まり、範囲の外を読まない）。T031 に足すとよい。

### US1 の区切り（2026-12-17。Phase 1・2・3 が済んだ所）

- 空のボリューム（`p3-012-us1`）で `zig build test --summary all`: `Build Summary: 46/46 steps succeeded; 711/711 tests passed`（T001 の 702 件から 9 件増えた。書き換えた試験は T002 の追記のとおり）。
- 5 つのクロスビルド（x86_64-linux・aarch64-linux・x86_64-windows・aarch64-macos・x86_64-macos）がすべて通った（`tmp/012/verify-us1.sh`、ログ `tmp/012/verify-us1.log`）。T047（`create_no_window`）を含む。
- 試験の出力に `failed command:` の見出しが 2 回出るが、どちらも成功した試験が標準エラーに書いたもの（MCP の試験の補助 `Export.call` が、ツールのエラーの文を書く）で、Build Summary は全件成功。
- 未確認（Windows の実機が無い）: T047 で書き出しの間にコマンドプロンプトが出なくなったこと（SC-009）。US2 の確かめと一緒に利用者に頼む。
- 未確認（GUI を手で動かしていない）: 確かめの画面の見た目。`quickstart.md` 4 節は T043 で WSLg で確かめる。

### Phase 4〜8 の区切り（2026-12-18。US2〜US5 と F-001〜F-003 が済んだ所）

- 空のボリューム（`p3-012-all`）で `zig build test --summary all`: `Build Summary: 46/46 steps succeeded; 739/739 tests passed`（US1 の区切りの 711 件から 28 件増えた）。5 つのクロスビルドもすべて通った（`tmp/012/verify-all.sh`、ログ `tmp/012/verify-all.log`）。
- T036: CLI `--preset fit` と MCP の fit は、3 つの条件（640x360 向きの指定なし、640x360 yaw 30・pitch 10、360x640 yaw -50・pitch 25）でカメラが許容差 1e-6 で同じ、画像（PPM 691215 バイト）は MCP とも今までの CLI の fit（等角）とも 0 バイト違い。MCP の `fit` の処理（`server.zig` の `parseCameraPreset`・`callSetCamera`）は別の道のまま変えていない（同じ結果になることを試験で確かめた）。
- T034: F5 は修飾キー無しのときだけ。SC-008-5 の基準のハッシュのうち `layers_side_by_side` を、比較サマリの見た目を意図して変えたため書き換えた（`0xe6493daa8701b53b` → `0x1ab9d7a4b5b94a15`、ほかの 9 画面は同じ値）。
- T035: 計画の手順 7 の `userUpdateViewportParams` は呼んでいない（`resetDatasetShape` が新しい世代を出して読み込みのスレッドを起こすため）。仮に決めた 3 点は `spec.md` の FR-021 と `data-model.md` 4.2 節に書いた。
- T031 の mutation: キャッシュを消さない（2 本が赤）、`epoch` を進めない（3 本が赤）、番号を収めない（1 本が赤）。
- 未確認（Windows の実機が無い）: US2 のフォルダの画面（3 か所）、SC-009。
- 相談中（2026-12-18）: 再読み込みで時間の候補の数・スカラーの数が変わると再生が止まる（spec の Edge Cases「再生は止めず」に合わない場合）。層が 2 つ以上のときのトーストの文に、フォルダ名が入らない。
- 決定（2026-12-18、利用者）: 再生が止まる件は直す（案 A。T048）。層が 2 つ以上のときのトーストの文は、012 では今のまま（層ごとの文を「 / 」でつなぐ）にし、どの層の文かを示す書き方（名前か番号か）は 013 の画面の整理の後に決める。

### T041（Quint。2026-12-18）

- `reload.qnt` と今の 6 つのモデルの sha256 の先頭は、T003・T004 で流したときと同じ（reload 728fa30a9062aa6c、001 977b1b2c7947f47c、002 cfa7b2be705fd619、003 5c7affd2d6576b64、005 2e06529e9cfec3cd、008 3f330c56b0f46c06、011 1d618432ff665bd5）。モデルは T003・T004 の後に変わっていないので、T003・T004 の結果（すべて `[ok]`、到達の確認はすべて期待どおり `[violation]`）をそのまま使う。

### T039・T040（2026-12-18、T044・T048・T049 の後）

- 空のボリューム（`p3-012-final`）で `zig build test --summary all`: `Build Summary: 46/46 steps succeeded; 744/744 tests passed`（T001 の 702 件から 42 件増えた）。
- 5 つのクロスビルド（x86_64-linux・aarch64-linux・x86_64-windows・aarch64-macos・x86_64-macos）がすべて通った（`tmp/012/verify-all.sh`、ログ `tmp/012/verify-final.log`）。
- 書き換えた今の試験: T002 の追記のとおり（CLI 2 件・MCP 2 件の ffmpeg の既定、011 の基準のハッシュの試験 2 件（012 で足した分を落としてから比べる）、SC-008-5 の `layers_side_by_side` のハッシュ、`help_texts.zig` の見出しの期待値、SC-011-1 の表の名前と行）。

### T042・T043（quickstart 2〜4 節。2026-12-18）

- ビルド: ボリューム `p3-012-qs` で `zig build -Doptimize=ReleaseFast --prefix /work/.zig-cache/out`（台本 `tmp/qs012/run.sh`、ログ `tmp/qs012/t042.log`）。データは 8 点 1 セルの立方体の `.vtk`。quickstart の命令との違い: 容器に GPU が無いので `--software` を足した。容器の `/usr/bin/ffmpeg` を見つけさせないため、p3 を `PATH=/nonexistent-path` で動かした。MCP の書き出しは `mode: turntable`・`frames: 4` を足した。
- T042 2 節 1: 終了コード `1`。標準エラーは次の 3 行で、`contracts/cli-and-mcp.md` 1.1 と同じ。`out.mp4`・`out_frames` はできていない（`ls | grep out` に出たのは `stdout.txt` だけ）。
  - `error: export failed: ffmpeg not found`
  - `tried ffmpeg: option /nonexistent/ffmpeg`
  - `hint: add --ffmpeg-fallback png-seq to write a PNG sequence (out_frames) instead`
- T042 2 節 2（`--ffmpeg-fallback png-seq`）: 終了コード `0`。`out_frames/` に `frame_0000.png`〜の 60 枚。標準出力に `fallback_reason:   ffmpeg_not_found` と `ffmpeg:            option /nonexistent/ffmpeg`。
- T042 2 節 3（`--preset fit`）: CLI の `a.png` と、MCP の `p3_set_camera {preset:"fit"}` → `p3_render_snapshot` の `b.png` を比べた（どちらも 640x480、HUD・カラーバー・ギズモ・情報なし）。大きさ（640x480）、画素の生データ、ファイルの sha256（`a58870df…`）がすべて同じ。
- T042 3 節 1（`ffmpeg_fallback` なし）: `isError: true`。文は `p3_export_media failed: ffmpeg not found. tried ffmpeg: option /nonexistent/ffmpeg. Set ffmpeg_fallback to "png_sequence" to write a PNG sequence (/work/.zig-cache/qs/x5_frames) instead.`。`x5.mp4`・`x5_frames` はできていない。
- T042 3 節 2（`ffmpeg_fallback: "png_sequence"`）: 成功。応答は `actual_format: "png_sequence"`、`fallback_reason: "ffmpeg_not_found"`、`ffmpeg_source: "option"`、`ffmpeg_path: "/nonexistent/ffmpeg"`、`frames_written: 4`。
- T042 FR-028（保存先はモード 0555 のフォルダ `ro/`）:
  - CLI（`p3 export data.vtk -o ro/z.mp4`）: 終了コード `1`。標準エラーは `error: export failed: 保存先に書き込む権限がありません: ro/z.mp4（AccessDenied）`。ffmpeg が無いとき（PATH なし）も、あるとき（`/usr/bin/ffmpeg`）も同じ文。`ro/` は空のまま。連番PNG のフォルダもできていない。
  - MCP: `isError: true`、`p3_export_media failed: 保存先に書き込む権限がありません: /work/.zig-cache/qs/ro/w.mp4（AccessDenied）`。ffmpeg がある・無いの両方で同じ。
  - ffmpeg を起動しないこと: 引数を記録してから本物の ffmpeg に渡す偽の ffmpeg（`--ffmpeg`）で確かめた（ログ `tmp/qs012/t042-fake.log`）。`ro/` へ書き出すと、記録が 1 行も無い（`-encoders` の問い合わせも走らない）。対照として書けるフォルダへ書き出すと、`-hide_banner -encoders` と書き出しの 2 回の起動が記録された。
- T043 のやり方: T042 で作ったものと同じ p3（ReleaseFast、21,483,352 バイト）を容器から取り出し、ホストで WSLg に出した（T113 は容器の中から出していたが、今回はホストで動かした。ホストには ffmpeg が無い）。起動は `p3 view … --software --ffmpeg /nonexistent/ffmpeg --width 1280 --height 800`（台本 `tmp/qs012/gui/launch.sh`、`HOME` と作業フォルダは `tmp/qs012/gui/` の下）。操作は `x11.py` の `sclick`・`move`・`key`・`shot` で行った。3 回の起動とも、終わりの出力は `validation_errors: 0`（Ctrl+Q で終わらせた）。
- T043 4 節 1: MP4 で［書き出し］を押すと、確かめの画面が出た。文は `contracts/gui-behavior.md` 1 節と同じで、次のとおり。［やめる］を押すと設定の画面（動画・MP4）に戻り、保存先は空のまま。もう一度書き出して［連番PNG で書き出す］を押すと「書き出し完了 …/out/p3_export_frames」になり、`p3_export_frames` に 60 枚できた。
  - 見出し「動画を書き出せません」
  - 本文「ffmpeg が見つかりません。」
  - 「探した場所: 指定（--ffmpeg） /nonexistent/ffmpeg」
  - 「連番PNG（p3_export_frames）でなら書き出せます。」
  - ボタンは右から［やめる］［連番PNG で書き出す］
- T043 4 節 2: `a.vtk --layer b.vtk --compare-hud` で開いた。左パネルのボタンの名前は「比較サマリ」、カードの見出しは「比較サマリ（共通レンジ）」。カメラが動かないことは、3D 表示のうちカードの外（x 270〜740、y 75〜770）の画素を、押す前と比べて確かめた。
  - カードの b.vtk の行を押す: アクティブが b.vtk に変わった（左パネルの強調、「データ」の名前、カードの行の強調）。左パネルでは a.vtk が畳まれ、b.vtk が開いた。3D の画素の違いは 0。
  - 見出しを押す: カードが畳まれ、右端が ▶ になった（3D の違いは 0）。もう一度押すと開いた（▼）。
  - 「並べて比較」で、左のペインの名前の札「a.vtk」を押す: アクティブが a.vtk に変わり、折りたたみも入れ替わった。違った画素は、カードの中の行の強調の移動（x 760〜767、y 230〜299）だけで、右のペインの 3D の違いは 0。
  - ドラッグは確かめていない（`x11.py` の `sclick` は同じ点で押して離すだけ）。
- T043 4 節 3: 配色が「スカラー」のとき、識別色の見本は薄く、選択の枠が無い（3 倍に拡大して見た）。対照として「単色」にすると、見本が濃くなり、1 つ目に白い枠が付いた。左パネルのレイヤーの行には、目のアイコンと名前の間に識別色の丸がある（a.vtk は青、b.vtk は橙）。丸は 8x8 画素（x 54〜61）。
- T043 4 節 4: `s1.vtk`・`s2.vtk`・`s3.vtk`（大きさ 0.5・1・1.5 倍の立方体）のフォルダを開き、［次へ］で「002 / 003」にした。F5 は `x11.py key F5` で効いた（メニューは使っていない）。
  - `s4.vtk` を足して F5: 「002 / 004」。トーストは「再読み込みしました（4 ステップ）、1 個のファイルが増えました」。3D は前と画素が同じ（2 つ目のまま）。
  - `s2.vtk` を消して F5: 「001 / 003」。トーストは「再読み込みしました（3 ステップ）、1 個のファイルが見つからなくなりました」。3D は開いた直後の 1 つ目と画素が同じ。
- 補足（同じ日）: 上の「容器に GPU が無いので `--software` を足した」は、GPU の有無を調べた上の理由ではない。T113 の記録と同じ指定にした。FR-028 で確かめたのは、ffmpeg を 1 度も起動しないこと、ファイルができないこと、文と終了コード。「1 枚も描かない」は直接は見ていない。4 節 4 のフォルダは `p3 view <フォルダ>` の引数で開いた（「フォルダを開く…」の画面は使っていない）。メニューの「再読み込み」は押していない。4 節 3 の透明度 0.35 の値そのものは測っていない（単色との見比べだけ）。

### 確かめの画面の空き（2026-12-18、T043 の後に利用者が決めた）

- T043 で、確かめの画面の「探した場所」と「連番PNG（…）でなら書き出せます。」の間に大きな空きが見つかった（探した場所の 4 行分の場所をいつも取るため）。利用者の決定（案 A）で、「連番PNG…」の行を探した場所の最後の行のすぐ下（+6px）に置くようにした（`src/ui/studio_overlay.zig` の `FallbackPromptLines.frames`）。枠の高さとボタンの位置は変えない。探した場所が 4 つのときは前と同じ位置。
- 試験: T012 の試験に、探した場所が 1〜4 つのそれぞれで「連番PNG…」の行が最後の行のすぐ下にあることを足した。`zig build test --summary all`（ボリューム `p3-012-final`、キャッシュの済んだ段は数に入らない）: `46/46 steps succeeded; 427/427 tests passed`。
