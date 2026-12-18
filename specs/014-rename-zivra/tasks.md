# Tasks: 名前を ZiVRA に変える（`014-rename-zivra`）

**Input**: `specs/014-rename-zivra/` の `spec.md`・`plan.md`・`research.md`・`data-model.md`・`contracts/names.md`・`quickstart.md`

**Prerequisites**: `plan.md`・`spec.md`。`.specify/extensions.yml` は無いので、hooks は無し。

**Tests**: 要る。名前が外から見える所（CLI・MCP・環境変数・設定のフォルダ・画面の文字）と ICO の読み取りは、試験を先に直して（または足して）赤にし、実装で緑にする（憲章 V）。

## 書き方

- 形式: `- [ ] T001 [P] [US1] 説明（ファイルのパス）。根拠: FR・SC`。`[P]` は並べて進めてよいもの。`[US1]`〜`[US5]` は spec のユーザーストーリー（US1 画面の名前、US2 CLI と MCP、US3 設定と既定の出力、US4 配布と道具、US5 アイコン）。
- 並べて進めるため、ファイルの持ち主を 4 つに分ける。持ち主のほかは、そのファイルを直さない。
  - 担当 code: `build.zig.zon`、`build.zig` の名前の行、`src/` のうち `src/ui/` と `src/platform/window.zig` を除く全部
  - 担当 ui: `src/ui/` の全部
  - 担当 icon: `assets/icon/`、`tools/icon/`、`src/platform/icon_ico.zig`（新規）、`src/platform/window.zig`、`build.zig` のアイコンの行
  - 担当 docs: 上の 3 つ以外（`tools/`（`tools/icon/` を除く）、`packaging/`、`.github/`、`README.md`、`.gitignore`、`specs/current/spec.md`、`specs/backlog.md`、`.specify/memory/constitution.md`）
- 担当ごとに git の worktree（`tmp/wt/<担当>`、ブランチ `014-<担当>`）で作業し、最後に `014-rename-zivra` にまとめる。
- ビルド・試験は docker の中で流し、同時に動く箱は 2 つまで（`tmp/locks` の slot1・slot2、箱ごとに 4.5GiB）。worktree は `.refactor/scripts/zrun.sh` では流せない（ルートのツリーを mount するため）ので、同じ枠を使う worktree 用の入口（T002）で流す。ボリュームは担当ごとに `zvr-014-<担当>`。
- 行番号は 2026-12-18 の `c9d6f4e`。ずれていたら名前で探す。

---

## Phase 1: 準備

- [ ] T001 docker のイメージにタグを足す（`docker tag p3-dev:latest zvr-dev:latest`・`docker tag p3-ffmpeg-build:latest zvr-ffmpeg-build:latest`。古いタグは消さない）。`014-rename-zivra` の分岐元で `zig build test --summary all` を流し、試験の数（013 の最後は 775）を記録に書く。根拠: SC-002、`research.md` 7 節
- [ ] T002 [P] worktree を 4 つ作り（`tmp/wt/code`・`ui`・`icon`・`docs`、ブランチ `014-code` など）、worktree 用の docker の入口を作る（`zrun.sh` と同じ枠・上限で、渡したツリーを `/work` に読み取りだけで mount する。scratchpad に置く）。根拠: `plan.md`
- [ ] T003 [P] 今の 8 つの Quint のモデル（`specs/001-mvp/streaming.qnt`・`specs/002-viewer-studio/playback.qnt`・`specs/003-cross-platform/ui_viewport.qnt`・`specs/005-simulation-comparison/layer_sync.qnt`・`specs/008-export-progress-ui-scale/export_progress.qnt`・`specs/011-ui-redesign/ui_shell.qnt`・`specs/012-bugfix-and-reload/reload.qnt`・`specs/013-panel-and-preferences/ui_shell.qnt`）が書き換わっていないことを確かめる（013 の記録と sha256 が同じなら、その結果を使う）。根拠: 憲章 III

---

## Phase 2: 基礎（担当 code。ほかの担当がまとめた後に通るための口）

- [ ] T004 `build.zig.zon` の `.name` を `.zvr` にし、fingerprint を Zig が示す値に直す（示されなければ記録に書いて相談）。`build.zig` のモジュール名・実行ファイル名・`run` の説明を `zvr` にし、`src/main.zig` の `@import("p3")` を `@import("zvr")` にする。`zig build` が通り、実行ファイルが `zvr`。根拠: FR-002・FR-008、`research.md` 2 節

---

## Phase 3: US2 — CLI と MCP を zvr の名前で使える（P1、担当 code）

- [ ] T005 [US2] 試験を先に直す: `--version` が「zvr 0.1.0」（`src/main.zig`・`src/cli/commands.zig`）、MCP の `tools/list` の 12 個が `zvr_` で始まりサーバー名が `zvr-mcp`、`p3_inspect_dataset` が「Unknown tool」（`src/mcp/server.zig`）、`ZVR_FFMPEG` で ffmpeg を見つけ `P3_FFMPEG` では見つけない（`src/export/ffmpeg_locator.zig`）。赤を確かめる。根拠: FR-002〜FR-004・FR-007、`contracts/names.md`
- [ ] T006 [US2] 実装: `src/cli/`（`commands.zig`・`flags.zig`・`mesh_io.zig`）、`src/mcp/`（`server.zig`・`tool_options.zig`）、`src/base/version.zig`、`src/root.zig` の名前と、ヘルプ・警告・エラーの文のコマンド名。T005 が緑。根拠: FR-002・FR-003
- [ ] T007 [US2] 環境変数を `ZVR_*` にする（`src/export/ffmpeg_locator.zig` ほか、`src/ui/` と `src/platform/window.zig` を除く所。`P3_UI_SCREENSHOT_DIR` は `src/render/vk_context.zig`）。`src/ui/` の中の `P3_FFMPEG` の表示は担当 ui が直す。根拠: FR-004
- [ ] T008 [US2] 残りの `src/`（`src/render/`（Vulkan の `pApplicationName`・`pEngineName`）、`src/media/`、`src/export/svg_writer.zig`、`src/mesh/`、`src/studio/`）の名前と、試験の中のデータとしての `p3`（`research.md` 1 節）。担当 code のファイルで `git grep -n -I -E '\bp3\b|P3|p3_|p3-'` が 0 件。根拠: FR-008、SC-001

---

## Phase 4: US3 — 設定と既定の出力が新しい名前（P2、担当 code と ui）

- [ ] T009 [US3] 試験を先に直す: 設定のフォルダが `ZiVRA`（Linux・Windows・macOS の 3 つ、`src/export_config/export_config.zig`・`src/media/video_exporter.zig` の試験）、既定の出力の名前の例が `zvr_export`（`src/media/video_exporter.zig` の連番の試験など）。GUI の既定の名前（`src/ui/overlay_layout.zig:631`）は担当 ui。赤を確かめる。担当 code。根拠: FR-005・FR-006
- [ ] T010 [US3] 実装: `src/export_config/export_config.zig:983-1003` のフォルダ名、既定の出力の名前。T009 が緑。担当 code。根拠: FR-005・FR-006
- [ ] T011 [P] [US3] `src/ui/studio_overlay.zig:9110` の設定のフォルダ名を `ZiVRA` にする（試験も）。担当 ui。根拠: FR-005

---

## Phase 5: US1 — 画面で ZiVRA という名前が見える（P1、担当 ui と icon）

- [ ] T012 [US1] 試験を先に直す: ヘルプのメニューの項目が「ZiVRA について」（`src/ui/menu_model.zig:141`・`:401`）、カードの見出しと 1 行目（`src/ui/overlay_texts.zig:53`、`src/ui/studio_overlay.zig:4057`）、データを開く前の見出しが「ZiVRA」（`src/ui/studio_overlay.zig:2051`・`:6966`）。赤を確かめる。担当 ui。根拠: FR-001
- [ ] T013 [US1] 実装: `src/ui/` の名前（上の 5 か所、`overlay_layout.zig` の説明、`P3_FFMPEG` の表示「指定（ZVR_FFMPEG）」と試験のパスの例）。画面のハッシュの試験の定数が変わるものは、変わった理由（文字が変わっただけ）を記録に書いて直す。`src/ui/` で名前としての `p3` が 0 件。担当 ui。根拠: FR-001・FR-004、SC-001
- [ ] T014 [P] [US1] 窓のタイトルを「ZiVRA」にする（`src/platform/window.zig:137`）。担当 icon。根拠: FR-001

---

## Phase 6: US5 — ZiVRA のアイコンが OS に出る（P3、担当 icon）

- [ ] T015 [P] [US5] `tools/icon/build.sh` を作る: `assets/icon/zvr_icon.svg` を、`zvr-dev` の ffmpeg（`--network none`）で 16・32・48px は `bgra` の生の画素、256px は PNG に描き、Python（`-I`、標準ライブラリだけ）で `assets/icon/zvr.ico` にまとめる（16・32・48px は 32bpp の BMP、256px は PNG）。SVG は `C:\Users\USER\Downloads\zvr_icon.svg` から写す。2 回流して同じバイト列になることを確かめる。根拠: FR-014、`research.md` 5 節
- [ ] T016 [US5] ICO の読み取りの試験を先に書く: 作った `zvr.ico` から 32px と 48px を取り出せる（幅・高さ・左上と中央の画素）、PNG の項目は読み飛ばす、壊れた目録（数・オフセット・大きさが外を指す、32bpp でない、高さが合わない）はエラーでパニックしない、`std.testing.fuzz` の試験。`src/platform/icon_ico.zig`。根拠: FR-015、`data-model.md` 2 節、憲章 III
- [ ] T017 [US5] ICO の読み取りを作る（`src/platform/icon_ico.zig`）。T016 が緑。根拠: `data-model.md` 2 節
- [ ] T018 [US5] `build.zig` に、`.ico` の埋め込み（`addAnonymousImport`）と、`assets/icon/zvr.rc` の `addWin32ResourceFile` を足す（名前の行は担当 code が直すので触らない）。`assets/icon/zvr.rc` を作る。根拠: FR-015、`research.md` 3 節・4 節
- [ ] T019 [US5] 窓にアイコンを渡す（`src/platform/window.zig`）: Win32 は `WNDCLASSEXW` の `hIcon`・`hIconSm` に `LoadIconW(hinst, 1)`、X11 は `_NET_WM_ICON` に 32px と 48px、macOS は `setApplicationIconImage:`。渡せないときはエラーにしない。根拠: FR-015、`research.md` 3 節・4 節

---

## Phase 7: US4 — 配布物と開発の道具が新しい名前で動く（P2、担当 docs）

- [ ] T020 [P] [US4] `tools/`（`package.sh`・`export/long_frames.sh`・`ffmpeg/`・`wslg/x11.py`・`devenv/Dockerfile`）の実行ファイル名・`ZVR_*`・イメージ名（`zvr-dev`・`zvr-ffmpeg-build`）・説明の文。根拠: FR-010
- [ ] T021 [P] [US4] `packaging/windows/zivra.iss` の `AppExeName` と説明、`.github/workflows/release.yml` の `p3.exe`・`p3-win64.exe`・tar の `p3` を `zvr` にする（配布物の `ZiVRA-…` の名前はそのまま）。根拠: FR-009
- [ ] T022 [P] [US4] `README.md`（題名と本文の見せる名前は ZiVRA、コマンド・環境変数・MCP は zvr）、`.gitignore` の既定の出力の名前。根拠: FR-001・FR-011
- [ ] T023 [P] [US4] `specs/current/spec.md`・`specs/backlog.md` を新しい名前にし、`.specify/memory/constitution.md` の題名を ZiVRA にする。過去の spec は書き換えない。根拠: FR-011

---

## Phase 8: まとめと確かめ

- [ ] T024 4 つの担当のブランチを `014-rename-zivra` にまとめる（ぶつかったら担当の分け方に沿って直す）。worktree を片付ける。
- [ ] T025 `zig build test --summary all` がすべて通る（分岐元の 855 と、T016 で足した試験）。根拠: SC-002、FR-012
- [ ] T026 [P] 5 つのクロスビルド（x86_64-linux・aarch64-linux・x86_64-windows・aarch64-macos・x86_64-macos）が通り、x86_64-windows の `zvr.exe` に ICON のリソースが入っている。根拠: 憲章 VI、FR-015
- [ ] T027 [P] 名前の残り: `quickstart.md` 1 の `git grep` が 0 件（残すものは件数と理由を記録）。根拠: SC-001
- [ ] T028 `quickstart.md` 4〜7・9・10 を確かめる（CLI・MCP・環境変数・設定のフォルダ・配布物・アイコンの作り直し）。根拠: SC-004
- [ ] T029 WSLg の GUI（ReleaseFast、`--software`）で、窓のタイトル・見出し・ヘルプの項目とカードが「ZiVRA」で、窓のアイコンが出ることを画面写真で確かめる（`quickstart.md` 8）。根拠: SC-003・SC-005
- [ ] T030 記録を書き、PR を作る（`014-rename-zivra` → `master`）。PR の作成は、利用者に確かめてから。

---

## Phase 9: マージの後（FR-013。リポジトリの外。利用者に確かめてから）

- [ ] T031 手元のフォルダを `/home/kitamura/projects/zivra` に変え、Claude のメモの置き場所を新しいパスに移し、`.refactor/scripts` のパスとイメージ名を直す。古いタグ（`p3-dev`・`p3-ffmpeg-build`）を消し、古いボリューム（`p3-*`）を利用者に確かめてから消す。根拠: FR-013

---

## 依存と並べ方

- Phase 1 → Phase 2（T004）→ 各担当。T004 は担当 code の worktree で最初にする。ほかの担当は T004 を待たずに始めてよい（まとめるときに名前の行が合う）。
- 担当 code: T004 → T005 → T006 → T007 → T008 → T009 → T010
- 担当 ui: T012 → T013 → T011
- 担当 icon: T015 → T016 → T017 → T018 → T014 → T019
- 担当 docs: T020・T021・T022・T023（どれも並べてよい。docker は要らない）
- docker を使うのは code・ui・icon の 3 つで、同時に 2 つまで（枠が空くのを待つ）。
- Phase 8 は、4 つの担当が終わってから。

## 記録

（作業の結果を、ここから下に節を足して書く）
