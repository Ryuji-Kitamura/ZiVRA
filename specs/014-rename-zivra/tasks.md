# Tasks: 名前を ZiVRA に変える（`014-rename-zivra`）

**Input**: `specs/014-rename-zivra/` の `spec.md`・`plan.md`・`research.md`・`data-model.md`・`contracts/names.md`・`quickstart.md`

**Prerequisites**: `plan.md`・`spec.md`。`.specify/extensions.yml` は無いので、hooks は無し。

**Tests**: 要る。名前が外から見える所（CLI・MCP・環境変数・設定のフォルダ・画面の文字）と ICO の読み取りは、試験を先に直して（または足して）赤にし、実装で緑にする（憲章 V）。

## 書き方

- 形式: `- [X] T001 [P] [US1] 説明（ファイルのパス）。根拠: FR・SC`。`[P]` は並べて進めてよいもの。`[US1]`〜`[US5]` は spec のユーザーストーリー（US1 画面の名前、US2 CLI と MCP、US3 設定と既定の出力、US4 配布と道具、US5 アイコン）。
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

- [X] T001 docker のイメージにタグを足す（`docker tag p3-dev:latest zvr-dev:latest`・`docker tag p3-ffmpeg-build:latest zvr-ffmpeg-build:latest`。古いタグは消さない）。`014-rename-zivra` の分岐元で `zig build test --summary all` を流し、試験の数（013 の最後は 775）を記録に書く。根拠: SC-002、`research.md` 7 節
- [X] T002 [P] worktree を 4 つ作り（`tmp/wt/code`・`ui`・`icon`・`docs`、ブランチ `014-code` など）、worktree 用の docker の入口を作る（`zrun.sh` と同じ枠・上限で、渡したツリーを `/work` に読み取りだけで mount する。scratchpad に置く）。根拠: `plan.md`
- [X] T003 [P] 今の 8 つの Quint のモデル（`specs/001-mvp/streaming.qnt`・`specs/002-viewer-studio/playback.qnt`・`specs/003-cross-platform/ui_viewport.qnt`・`specs/005-simulation-comparison/layer_sync.qnt`・`specs/008-export-progress-ui-scale/export_progress.qnt`・`specs/011-ui-redesign/ui_shell.qnt`・`specs/012-bugfix-and-reload/reload.qnt`・`specs/013-panel-and-preferences/ui_shell.qnt`）が書き換わっていないことを確かめる（013 の記録と sha256 が同じなら、その結果を使う）。根拠: 憲章 III

---

## Phase 2: 基礎（担当 code。ほかの担当がまとめた後に通るための口）

- [X] T004 `build.zig.zon` の `.name` を `.zvr` にし、fingerprint を Zig が示す値に直す（示されなければ記録に書いて相談）。`build.zig` のモジュール名・実行ファイル名・`run` の説明を `zvr` にし、`src/main.zig` の `@import("p3")` を `@import("zvr")` にする。`zig build` が通り、実行ファイルが `zvr`。根拠: FR-002・FR-008、`research.md` 2 節

---

## Phase 3: US2 — CLI と MCP を zvr の名前で使える（P1、担当 code）

- [X] T005 [US2] 試験を先に直す: `--version` が「zvr 0.1.0」（`src/main.zig`・`src/cli/commands.zig`）、MCP の `tools/list` の 12 個が `zvr_` で始まりサーバー名が `zvr-mcp`、`p3_inspect_dataset` が「Unknown tool」（`src/mcp/server.zig`）、`ZVR_FFMPEG` で ffmpeg を見つけ `P3_FFMPEG` では見つけない（`src/export/ffmpeg_locator.zig`）。赤を確かめる。根拠: FR-002〜FR-004・FR-007、`contracts/names.md`
- [X] T006 [US2] 実装: `src/cli/`（`commands.zig`・`flags.zig`・`mesh_io.zig`）、`src/mcp/`（`server.zig`・`tool_options.zig`）、`src/base/version.zig`、`src/root.zig` の名前と、ヘルプ・警告・エラーの文のコマンド名。T005 が緑。根拠: FR-002・FR-003
- [X] T007 [US2] 環境変数を `ZVR_*` にする（`src/export/ffmpeg_locator.zig` ほか、`src/ui/` と `src/platform/window.zig` を除く所。`P3_UI_SCREENSHOT_DIR` は `src/render/vk_context.zig`）。`src/ui/` の中の `P3_FFMPEG` の表示は担当 ui が直す。根拠: FR-004
- [X] T008 [US2] 残りの `src/`（`src/render/`（Vulkan の `pApplicationName`・`pEngineName`）、`src/media/`、`src/export/svg_writer.zig`、`src/mesh/`、`src/studio/`）の名前と、試験の中のデータとしての `p3`（`research.md` 1 節）。担当 code のファイルで `git grep -n -I -E '\bp3\b|P3|p3_|p3-'` が 0 件。根拠: FR-008、SC-001

---

## Phase 4: US3 — 設定と既定の出力が新しい名前（P2、担当 code と ui）

- [X] T009 [US3] 試験を先に直す: 設定のフォルダが `ZiVRA`（Linux・Windows・macOS の 3 つ、`src/export_config/export_config.zig`・`src/media/video_exporter.zig` の試験）、既定の出力の名前の例が `zvr_export`（`src/media/video_exporter.zig` の連番の試験など）。GUI の既定の名前（`src/ui/overlay_layout.zig:631`）は担当 ui。赤を確かめる。担当 code。根拠: FR-005・FR-006
- [X] T010 [US3] 実装: `src/export_config/export_config.zig:983-1003` のフォルダ名、既定の出力の名前。T009 が緑。担当 code。根拠: FR-005・FR-006
- [X] T011 [P] [US3] `src/ui/studio_overlay.zig:9110` の設定のフォルダ名を `ZiVRA` にする（試験も）。担当 ui。根拠: FR-005

---

## Phase 5: US1 — 画面で ZiVRA という名前が見える（P1、担当 ui と icon）

- [X] T012 [US1] 試験を先に直す: ヘルプのメニューの項目が「ZiVRA について」（`src/ui/menu_model.zig:141`・`:401`）、カードの見出しと 1 行目（`src/ui/overlay_texts.zig:53`、`src/ui/studio_overlay.zig:4057`）、データを開く前の見出しが「ZiVRA」（`src/ui/studio_overlay.zig:2051`・`:6966`）。赤を確かめる。担当 ui。根拠: FR-001
- [X] T013 [US1] 実装: `src/ui/` の名前（上の 5 か所、`overlay_layout.zig` の説明、`P3_FFMPEG` の表示「指定（ZVR_FFMPEG）」と試験のパスの例）。画面のハッシュの試験の定数が変わるものは、変わった理由（文字が変わっただけ）を記録に書いて直す。`src/ui/` で名前としての `p3` が 0 件。担当 ui。根拠: FR-001・FR-004、SC-001
- [X] T014 [P] [US1] 窓のタイトルを「ZiVRA」にする（`src/platform/window.zig:137`）。担当 icon。根拠: FR-001

---

## Phase 6: US5 — ZiVRA のアイコンが OS に出る（P3、担当 icon）

- [X] T015 [P] [US5] `tools/icon/build.sh` を作る: `assets/icon/zvr_icon.svg` を、`zvr-dev` の ffmpeg（`--network none`）で 16・32・48px は `bgra` の生の画素、256px は PNG に描き、Python（`-I`、標準ライブラリだけ）で `assets/icon/zvr.ico` にまとめる（16・32・48px は 32bpp の BMP、256px は PNG）。SVG は `C:\Users\USER\Downloads\zvr_icon.svg` から写す。2 回流して同じバイト列になることを確かめる。根拠: FR-014、`research.md` 5 節
- [X] T016 [US5] ICO の読み取りの試験を先に書く: 作った `zvr.ico` から 32px と 48px を取り出せる（幅・高さ・左上と中央の画素）、PNG の項目は読み飛ばす、壊れた目録（数・オフセット・大きさが外を指す、32bpp でない、高さが合わない）はエラーでパニックしない、`std.testing.fuzz` の試験。`src/platform/icon_ico.zig`。根拠: FR-015、`data-model.md` 2 節、憲章 III
- [X] T017 [US5] ICO の読み取りを作る（`src/platform/icon_ico.zig`）。T016 が緑。根拠: `data-model.md` 2 節
- [X] T018 [US5] `build.zig` に、`.ico` の埋め込み（`addAnonymousImport`）と、`assets/icon/zvr.rc` の `addWin32ResourceFile` を足す（名前の行は担当 code が直すので触らない）。`assets/icon/zvr.rc` を作る。根拠: FR-015、`research.md` 3 節・4 節
- [X] T019 [US5] 窓にアイコンを渡す（`src/platform/window.zig`）: Win32 は `WNDCLASSEXW` の `hIcon`・`hIconSm` に `LoadIconW(hinst, 1)`、X11 は `_NET_WM_ICON` に 32px と 48px、macOS は `setApplicationIconImage:`。渡せないときはエラーにしない。根拠: FR-015、`research.md` 3 節・4 節

---

## Phase 7: US4 — 配布物と開発の道具が新しい名前で動く（P2、担当 docs）

- [X] T020 [P] [US4] `tools/`（`package.sh`・`export/long_frames.sh`・`ffmpeg/`・`wslg/x11.py`・`devenv/Dockerfile`）の実行ファイル名・`ZVR_*`・イメージ名（`zvr-dev`・`zvr-ffmpeg-build`）・説明の文。根拠: FR-010
- [X] T021 [P] [US4] `packaging/windows/zivra.iss` の `AppExeName` と説明、`.github/workflows/release.yml` の `p3.exe`・`p3-win64.exe`・tar の `p3` を `zvr` にする（配布物の `ZiVRA-…` の名前はそのまま）。根拠: FR-009
- [X] T022 [P] [US4] `README.md`（題名と本文の見せる名前は ZiVRA、コマンド・環境変数・MCP は zvr）、`.gitignore` の既定の出力の名前。根拠: FR-001・FR-011
- [X] T023 [P] [US4] `specs/current/spec.md`・`specs/backlog.md` を新しい名前にし、`.specify/memory/constitution.md` の題名を ZiVRA にする。過去の spec は書き換えない。根拠: FR-011

---

## Phase 8: まとめと確かめ

- [X] T024 4 つの担当のブランチを `014-rename-zivra` にまとめる（ぶつかったら担当の分け方に沿って直す）。worktree を片付ける。
- [X] T025 `zig build test --summary all` がすべて通る（分岐元の 855 と、T016 で足した試験）。根拠: SC-002、FR-012
- [X] T026 [P] 5 つのクロスビルド（x86_64-linux・aarch64-linux・x86_64-windows・aarch64-macos・x86_64-macos）が通り、x86_64-windows の `zvr.exe` に ICON のリソースが入っている。根拠: 憲章 VI、FR-015
- [X] T027 [P] 名前の残り: `quickstart.md` 1 の `git grep` が 0 件（残すものは件数と理由を記録）。根拠: SC-001
- [X] T028 `quickstart.md` 4〜7・9・10 を確かめる（CLI・MCP・環境変数・設定のフォルダ・配布物・アイコンの作り直し）。根拠: SC-004
- [X] T029 WSLg の GUI（ReleaseFast、`--software`）で、窓のタイトル・見出し・ヘルプの項目とカードが「ZiVRA」で、窓のアイコンが出ることを画面写真で確かめる（`quickstart.md` 8）。根拠: SC-003・SC-005
- [X] T030 記録を書き、PR を作る（`014-rename-zivra` → `master`）。PR の作成は、利用者に確かめてから。

---

## Phase 9: マージの後（FR-013。リポジトリの外。利用者に確かめてから）

- [X] T031 手元のフォルダを `/home/kitamura/projects/zivra` に変え、Claude のメモの置き場所を新しいパスに移し、`.refactor/scripts` のパスとイメージ名を直す。古いタグ（`p3-dev`・`p3-ffmpeg-build`）を消し、古いボリューム（`p3-*`）を利用者に確かめてから消す。根拠: FR-013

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

### 準備（T001〜T003。team-lead。2026-12-18）

- T001: `zvr-dev:latest`・`zvr-ffmpeg-build:latest` のタグを足した（イメージは `p3-dev`・`p3-ffmpeg-build` と同じ。古いタグは残した）。分岐元（`c9d6f4e` に 014 の文書を足した `515bf5f`）を空のボリューム `zvr-014-base` で流すと、46/46 steps・855/855 tests passed。013 の記録の 775 は、cached の 3 つの試験の実行ファイルを数えていない値だった。
- T002: worktree を 4 つ（`tmp/wt/code`・`ui`・`icon`・`docs`）作った。docker の入口は scratchpad の `zrun_wt.sh`（`zrun.sh` と同じ枠と上限で、渡したツリーを読み取りだけで mount する）。
- T003: 8 つのモデルの sha256 の先頭は、013 の記録と同じ（001 977b1b2c7947f47c、002 cfa7b2be705fd619、003 5c7affd2d6576b64、005 2e06529e9cfec3cd、008 3f330c56b0f46c06、011 1d618432ff665bd5、012 728fa30a9062aa6c、013 9d6299cd66af7778）。モデルは書き換えていないので、013 の結果をそのまま使う。

### 担当 code（T004〜T010。2026-12-18）

- fingerprint: `.name` を `.zvr` にするとビルドが止まり、Zig が新しい値 `0x6149faf486b8eca7` を示したので、それにした。
- 試験を 2 つ足した（`ZVR_FFMPEG` を読み `P3_FFMPEG` を読まない、`--version` と `--help` の名前）。MCP の試験に、`p3_inspect_dataset` が「Unknown tool」になる確かめを足した。赤（857 中 852 が通過、落ちたのは先に直した 5 つ）を確かめてから実装した。
- 窓のタイトルの既定（`src/studio/studio_host.zig:43`）を「P3 3D Studio」から「ZiVRA」にし、試験を直した（FR-001。spec を書いたときは `window.zig` の "P3" だけを見ていた）。
- 置き換えた基準のハッシュは 19 個。17 個は、SVG のカラーバーの `class`・`id` を `p3-colorbar` → `zvr-colorbar` にしたための SVG のバイト列の変化。2 個は MCP の `tools/list` と CLI の `--help` の基準。PNG・GIF の画素のハッシュは変わっていない。SVG の変化は spec の「現行仕様との差分」に足した。
- MCP のツールは 13 個でなく 12 個だった（spec を書いたときに `p3_export.png` の一部を数えた）。spec・契約・現行仕様を 12 個に直した。
- 残した `p3`: 古い名前が効かないことを確かめる試験の文字（`src/cli/commands.zig:4656`、`src/export/ffmpeg_locator.zig:207`・`:219`、`src/mcp/server.zig:2914`・`:2916`）と、レイヤー 3 の範囲の変数 `p3`（`src/mesh/layer_manager.zig:1855-1857`。名前ではない）。

### 担当 ui（T011〜T013。2026-12-18）

- メニュー「ZiVRA について」、カードの見出し「ZiVRA について」と 1 行目「ZiVRA」、データが無いときの HUD の見出し「ZiVRA」、設定のフォルダ `ZiVRA`、「指定（ZVR_FFMPEG）」、GUI の書き出しの既定の名前 `zvr_export`。試験を 1 つ足した（HUD の見出し）。T062 の試験に「P3 が写っていない」確かめを足した。
- 変わった画面のハッシュの定数は 4 個（`sc0085_hash_display_fps_banner`・`sc0085_hash_export_modal`・`sc0085_hash_completed`・`sc0085_hash_completed_warning`）。変わったのは画面に写るファイル名とパスの文字（`p3_export` → `zvr_export`、`/opt/p3/` → `/opt/zvr/`）だけで、それらだけを `p3` に戻すと元の値で通ることを確かめた。前の値は定数のコメントに残した。
- 赤を確かめた 1 回目の流しで、1 つの試験の実行ファイルが全スレッド futex 待ちのまま 32 分止まり、箱を止めた。その後の 5 回と、まとめた後の T025 は止まらなかった。どの試験だったかは未確認（実行ファイルの中を調べる手段が無かったため）。

### 担当 icon（T014〜T019。2026-12-18）

- `assets/icon/zvr_icon.svg`（21,303 バイト、利用者が用意したもの）、`assets/icon/zvr.ico`（77,640 バイト。16・32・48px は 32bpp BMP と AND マスク、256px は PNG）、`assets/icon/zvr.rc`、`tools/icon/build.sh`、`src/platform/icon_ico.zig`（試験 5 つ。fuzz を含む）。
- `window.zig`: タイトル「ZiVRA」、Win32 の `hIcon`・`hIconSm`（`LoadIconW(hinst, 1)`）、X11 の `_NET_WM_ICON`（32・48px）、macOS の `setApplicationIconImage:`。このファイルの中の `P3_XDND_DATA`（X の属性名）と ObjC のクラス名（`P3MetalView`・`P3WindowDelegate`）も `ZVR_XDND_DATA`・`ZvrMetalView`・`ZvrWindowDelegate` にした。

### 担当 docs（T020〜T023。team-lead。2026-12-18）

- `tools/`、`zivra.iss`、`release.yml`、README、`.gitignore`、憲章の題名、backlog、現行仕様を新しい名前にした。`tools/wslg/x11.py` は「zivra」を含む窓を探す。現行仕様の末尾に「014 の反映で分かった、main からの変化」の節を足し、古い名前のまま残した 3 つ（元にした分析のファイル名、利用者の報告の引用、「確認状況」の行のイメージ名）を理由つきで書いた。
- spec の誤りを直した: 書き出しの既定の名前は `p3_snapshot` でなく `p3_export`（FR-006）。

### まとめと確かめ（T024〜T029。team-lead。2026-12-18）

- T024: 4 つのブランチを `014-rename-zivra` にまとめた（ぶつかりは無し。`build.zig` は自動でまとまった）。worktree と 4 つのブランチを消した。
- T025: 空のボリューム `zvr-014-final` で 46/46 steps・863/863 tests passed。ソースの試験の宣言は 853 → 861（足した 8 つ: code 2、icon 5、ui 1）で、実行の件数の増え（855 → 863）と合う。
- T026: 5 つのクロスビルドがすべて通った（`zvr-014-cross`）。実行ファイルは `zvr`（Windows は `zvr.exe`）。`zvr.exe` の `.rsrc`（78,336 バイト）に ICON（3）と GROUP_ICON（14）の型がある。
- T027: `git grep -n -I -E '\bp3\b|P3|p3_|p3-' -- . ':!specs/0*' ':!specs/current/spec.md'` の残りは、spec-kit の優先度の「P3」（`.claude/`・`.gemini/`・`.specify/templates/`）、上の担当 code・ui の意図して残した試験の文字とレイヤー 3 の変数、`studio_overlay.zig:12353` の前の値を書いたコメントだけ。`specs/current/spec.md` の残りは、014 の節に書いた 3 つと、名前の変化を書いた文だけ。
- T028（ReleaseFast の `zvr`、`--software`）:
  - `zvr --version` → `zvr 0.1.0`。`zvr inspect`（3 点の VTK）は今と同じ形の出力。
  - `zvr mcp`: `serverInfo.name` が `zvr-mcp`、ツールは 12 個ですべて `zvr_` で始まり、`p3_` は無い。`p3_inspect_dataset` は `-32602`「Unknown tool」。
  - `ZVR_FFMPEG` だけを入れると「tried ffmpeg: env …」、`P3_FFMPEG` だけでは「bundled …, path ffmpeg」（読まない）。
  - `tools/icon/build.sh` を流し直しても `zvr.ico` の sha256 の先頭は 116554549f2cfa78 のままで、`git status` に差が出ない。
  - 確かめていないこと: 設定のフォルダが `ZiVRA` に書かれること（試験の `export_config`・`studio_overlay` の 3 OS の期待値で確かめたが、GUI で書き出して見てはいない）。`tools/package.sh` の実行（同梱の ffmpeg のビルドが要るため。`bash -n` で文法だけ確かめた）。
- T029（WSLg、1280x720）: 窓の名前が「ZiVRA」、`_NET_WM_ICON` に 32px と 48px があり、48px を取り出すと「ZV」のアイコン。［ヘルプ］の項目「ZiVRA について」、カードの見出し「ZiVRA について」と 1 行目「ZiVRA」（版 0.1.0 とライセンスの行は今と同じ）。`validation_errors: 0`。データが無いときの HUD の見出しは、ようこその画面では写らないので、試験（「014 FR-001: the HUD caption without data says ZiVRA」）で確かめた。
- 確かめていないこと: Windows・macOS の実機（exe・タスクバー・ショートカット・Dock のアイコン、名前の表示）。macOS で `.ico` のバイト列からアイコンを作れるか。利用者が確かめる。

### 後片付け（T001・T030・T031 のチェック。2026-12-19）

- T001 と T030 は済んでいたが、チェックを付け忘れていた。T001 は上の「準備」の節に記録がある（分岐元で 855/855 tests passed）。T030 は PR #2 で `master` にマージされた（`68eec52`）。
- T031:
  - 手元のフォルダは `/home/kitamura/projects/zivra`、Claude のメモの置き場所も新しいパスの下にある。古いイメージのタグ（`p3-dev`・`p3-ffmpeg-build`）は残っていない（`docker image ls` に出るのは `zvr-dev`・`zvr-ffmpeg-build` だけ）。
  - `.refactor/scripts`（git の管理外）で、古いパス（`/home/kitamura/projects/p3`）、キャッシュ用のボリューム名（`p3-refactor-*` → `zvr-refactor-*`）、モジュール名（`p3` → `zvr`。`build.zig` の `addModule("zvr", …)` に合わせた）を直した。イメージ名は前から `zvr-dev` だった。`.sh` は `bash -n`、`.py` は `py_compile` で文法だけ確かめた（流してはいない）。
  - 古いボリュームのうち `p3-012-*`（5 個）は、012 の Windows の実機の確かめが済むまで残すと利用者が決めている（2026-12-18）。消すのはその後。
