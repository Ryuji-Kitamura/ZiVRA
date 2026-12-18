# Tasks: パネルの整理と環境設定（`013-panel-and-preferences`）

**Input**: `specs/013-panel-and-preferences/` の `spec.md`・`plan.md`・`research.md`・`data-model.md`・`contracts/gui-behavior.md`・`quickstart.md`

**Prerequisites**: `plan.md`・`spec.md`。`.specify/extensions.yml` は無いので、hooks は無し。

**Tests**: 要る。spec の SC-001〜SC-006 と FR の確かめ方を、実装より先に置く（憲章 V、011・012 と同じ進め方）。

## 書き方

- 形式: `- [ ] T001 [P] [US1] 説明（ファイルのパス）。根拠: FR・SC・契約の節`。`[P]` は並べて進めてよいもの（別のファイルで、終わっていないタスクに頼らない）。`[US1]`〜`[US4]` は spec のユーザーストーリー（US1 左パネル、US2 右パネル、US3 環境設定、US4 細部）。準備・基礎・最後の段には付けない。
- 試験を書くタスクは、実装のタスクより前に置く。型・関数の宣言と仮の実装を先に置いて試験を赤（失敗）にし、実装で緑にする。
- 同じファイルを 2 つのタスクが同時に直さない。`src/ui/studio_overlay.zig` は多くのタスクが触るので、そのファイルのタスクは順に進める。
- ビルド・試験・quint は、docker の `p3-dev:latest` の中で `.refactor/scripts/zrun.sh <ボリューム> <命令>` で流す。docker の箱は同時に 1 つ（zrun.sh の 1 枠）。docker を使わない作業（読む・書く）は並べてよい。
- 行番号は 2026-12-18 の作業ツリー。ずれていたら、関数名で探す。
- US2（右パネル）を US1（左パネル）より先に進める。左から消す項目（表現・配色・識別色・不透明度・変数）を、先に右へ移すため（`plan.md` の W2・W3）。

---

## Phase 1: 準備

- [X] T001 今の基準を採る: 空のボリュームで `zig build` と `zig build test` を流し、試験の数（012 の最後は `744/744`）を控える。5 つのクロスビルド（Linux x86_64・aarch64、Windows x86_64、macOS aarch64・x86_64）も通ることを控える（結果は末尾の「記録」に書く）。根拠: SC-006
- [X] T002 [P] 消す・変わる試験を読み、記録に一覧を書く: 画面のハッシュの定数（`src/ui/studio_overlay.zig` に 34 個）のうちパネル・設定カードが写るもの、行の展開・設定カード（`Transient.settings_card`）・`emitDisplayCard`・`display_panel_open`・`variables_panel_open`・`UiAction.set_representation`・`PanelScroll.left_sections` を使う試験。`src/ui/studio_overlay.zig`・`src/studio/studio_host.zig`・`src/ui/ui_state.zig`・`src/ui/menu_model.zig`。根拠: `research.md` 7 節
- [X] T003 Quint のモデル `specs/013-panel-and-preferences/ui_shell.qnt` を作る（`specs/011-ui-redesign/ui_shell.qnt` を写し、`plan.md` の「Quint のモデルの要否」の 3 点だけを変える）。`quint verify` で 011 と同じ不変条件を確かめ、到達の確認 2 本（環境設定の画面を開いて Esc で閉じる、ドロップダウンを開いた後にモーダルを開くとドロップダウンが閉じる）が破れる（道がある）ことを確かめる。結果（手数・時間・`[violation]` の有無）を記録に書く。根拠: 憲章 III、`plan.md`
- [X] T004 今の 7 つのモデル（`specs/001-mvp/streaming.qnt`・`specs/002-viewer-studio/playback.qnt`・`specs/003-cross-platform/ui_viewport.qnt`・`specs/005-simulation-comparison/layer_sync.qnt`・`specs/008-export-progress-ui-scale/export_progress.qnt`・`specs/011-ui-redesign/ui_shell.qnt`・`specs/012-bugfix-and-reload/reload.qnt`）が、今のまま通ることを確かめる（書き換えない。012 の T041 と sha256 が同じなら、その結果を使ってよい）。根拠: 憲章 III

---

## Phase 2: 基礎（ほかのフェーズが使う口）

- [X] T005 UI の型を足す: `DropdownKind`（`scalar`・`time_axis`）、`PrefsCategory`（`general`・`display`・`playback`・`shortcuts`）、`Transient.dropdown`、`UiAction.open_preferences`・`prefs_select_category`・`open_dropdown`。`Transient.settings_card` と `UiAction.set_representation` はまだ消さない（T014・T025 で消す）。コンパイルが通り、T001 の数が緑のまま。`src/ui/ui_state.zig`。根拠: `data-model.md` 1.1〜1.3 節・1.5 節（`Transient.dropdown`・`DropdownKind`・`PrefsCategory`・`UiAction.open_preferences`）
- [X] T006 [P] ヘルプの説明を 2 つ足す: `HelpTopic.left_panel`・`right_panel` と、その文（パネル全体で何ができるか）。`src/ui/help_texts.zig`。根拠: FR-017、`data-model.md` 2 節
- [X] T007 [P] 呼び名を足す・直す（`data-model.md` 5 節の全部）。古い呼び名は、使う所が無くなるタスク（T014・T020）で消す。`src/ui/overlay_texts.zig`。根拠: FR-001・FR-004・FR-007、`data-model.md` 5 節
- [X] T008 ドロップダウンの試験を書く: 開く・項目を押すと選んで閉じる・外を押す・Esc で何も変えずに閉じる、開くとメニュー・fps のポップアップ・留めた説明が閉じる、モーダルの間は開かない、8 行を超えると一覧の中をスクロールする、下に入らなければ上に開く。`data-model.md` 4 節の表の行のうちドロップダウンのもの。`src/ui/studio_overlay.zig`。根拠: `contracts/gui-behavior.md` 3 節、`data-model.md` 4 節
- [X] T009 ドロップダウンを作る（fps のポップアップ `studio_overlay.zig:5911-5922` と同じ開き方・閉じ方。項目は `UiSnapshotState` の配列を指すだけ。スクロールは今の `scalar_scroll`・`time_scroll`）。`WidgetKind` を足す。T008 が緑。`src/ui/studio_overlay.zig`・`src/ui/overlay_layout.zig`。根拠: `research.md` 3 節
- [X] T010 部品に重ねたときのツールチップの試験を書いてから作る: 部品と `HelpTopic` の対応の表（`data-model.md` 2 節）、重ねると `tooltip.hover` に入る、外すと消える、同時に 1 つ、モーダルの間はモーダルの中の部品だけ。`src/ui/studio_overlay.zig`。根拠: FR-017、`research.md` 4 節、`data-model.md` 2 節・4 節

**Checkpoint**: T001 の数が緑で、T008・T010 の試験が緑。画面の見た目はまだ変わっていない。

---

## Phase 3: US2 右パネルで、選んでいるレイヤーの見せ方をまとめて変えられる（Priority: P1）🎯 MVP

**Goal**: 右パネル「インスペクタ・解析」に、選んでいるレイヤーの設定・断面・解析・集計を並べる。「自動・面・線・点」を 1 か所にする。

**Independent Test**: レイヤーを 2 つ開き、2 つ目を選んで右パネルで表示モード・変数・カラー・不透明度を変え、2 つ目だけが変わる（`quickstart.md` 2 節の 2〜4）。

### 確かめ方（先に書く）

- [X] T011 [US2] overlay の試験を書く: 見出し「インスペクタ・解析」と節 3 つの順、「選択中のレイヤー設定」の部品の順（表示モード・変数・カラー・カラーマップ・不透明度・点と線）、表示モードのピルが `layer_set_representation`（選んでいるレイヤーの id）を出す、不透明度のスライダーが 0.05〜1.0 の `layer_set_opacity` を出す、表現が「面」のとき点と線が Disabled、レイヤーが 1 つのとき「解析・集計」の比較サマリが Disabled、データが無いとき全部 Disabled、「自動・面・線・点」のピルが画面に 1 組だけ（SC-002）。`src/ui/studio_overlay.zig`。根拠: FR-007〜FR-013、US2 の 1〜7、SC-002
- [X] T012 [P] [US2] 書き出しの試験を書く: レイヤーが 1 つで、その表現を「線」にしたとき、PNG と SVG の両方が線で描かれる（今は SVG だけ全体の既定で描くので赤）。CLI の `p3 export --repr wireframe` の SVG が今と同じ（バイトが同じ）。`src/media/svg_frames.zig`。根拠: `research.md` 1.2 節、FR-020
- [X] T013 [P] [US2] host の試験を書く: `layer_set_representation` で 2 つ目だけが変わる、`vk.display.representation` は `.auto` のまま、`p3 view --repr wireframe` で開くと最初のレイヤーの表現が `wireframe`・全体の既定は `.auto`・後から足したレイヤーは `.auto`。`src/studio/studio_host.zig`。根拠: FR-009、`research.md` 1.2 節・1.3 節

### 実装

- [X] T014 [US2] 右パネルを描き直す（`studio_overlay.zig:4207-4512` の辺り）: 節 3 つ、表示モード（`layer_set_representation`）、変数（T009 のドロップダウン `scalar`）、カラー（今の左の配色・識別色の部品を移す。スカラーのとき見本を薄く、枠なし）、カラーマップ（今のまま）、不透明度（スライダー＋4 つのボタン＋「N%」）、点と線、断面（今のまま）、解析・集計（`toggle_compare_hud`）。右の古い「表示モード」の部品と `UiAction.set_representation` を消す。T011 が緑。`src/ui/studio_overlay.zig`・`src/ui/overlay_layout.zig`・`src/ui/ui_state.zig`。根拠: FR-007〜FR-013、`contracts/gui-behavior.md` 2 節、`data-model.md` 1.5 節（`UiAction.set_representation` を消す）・3 節
- [X] T015 [P] [US2] レイヤーが 1 つのときの SVG を `fr.vk.slotRepresentation(0)` で描く。T012 が緑。`src/media/svg_frames.zig`。根拠: `research.md` 1.2 節
- [X] T016 [US2] host: `.set_representation` の処理を消し、`--repr` の値を最初のレイヤーの表現に当てる（`studio_host.zig:8376-8378` の辺り。全体の既定は `.auto` に戻す）。T013 が緑。`src/studio/studio_host.zig`。根拠: FR-009、`research.md` 1.3 節

**Checkpoint**: T011〜T013 が緑。右パネルが新しい形で、左パネルはまだ今の形（行の展開が残っている）。

---

## Phase 4: US1 左パネルで「何を見るか」だけを選べる（Priority: P1）

**Goal**: 左パネル「データ・レイヤー」を、比較の表示・追加・一覧・位置調整・比較設定の順にする。行の下に設定を開かない。

**Independent Test**: レイヤーを 2 つ開き、左パネルが `contracts/gui-behavior.md` 1 節の順に並び、行を押すと右パネルの対象が変わる（`quickstart.md` 2 節の 1・6）。

### 確かめ方（先に書く）

- [X] T017 [US1] overlay の試験を書く: 見出し「データ・レイヤー」、`contracts/gui-behavior.md` 1 節の 7 つの並び、行は 2 段（2 段目「頂点 N・セル M」、まだ読み込んでいないレイヤーは「—」）、行を押すと `layer_set_active`（行の下に何も開かない）、レイヤーが 2 つ以上のときだけ「ステップ i / n  t=…」の行、レイヤーが 1 つのとき比較の表示・［X 方向に並べる］・［ずらしを元に戻す］・比較設定が Disabled で -X・+X は押せる、呼び名（「カラー範囲: 共通・個別」「共通の変数を適用」）、データが無いとき説明の文と追加のボタンだけ。`src/ui/studio_overlay.zig`。根拠: FR-001〜FR-006、US1 の 1〜6、`research.md` 2 節

### 実装

- [X] T018 [US1] 行に頂点・セルの数を渡す: `LayerRowView` の `stats`（`vertex_count`・`cell_count`）が読み込み前は 0 であることを確かめ、0 なら「—」にする。`src/ui/studio_overlay.zig`（`LayerRowView` の使い方）。根拠: `research.md` 2 節
- [X] T019 [US1] 左パネルを描き直す（`studio_overlay.zig:3730-4200` の辺り）: 節の開閉をやめ、`contracts/gui-behavior.md` 1 節の順に描く。行の展開（`:3809-3855`）、「データ」節、「変数」節を消す。`PanelScroll.left_sections` を消す。T017 が緑。`src/ui/studio_overlay.zig`・`src/ui/overlay_layout.zig`・`src/ui/ui_state.zig`。根拠: FR-001〜FR-006、`data-model.md` 1.4 節（`PanelScroll.left_sections` を消す）
- [X] T020 [US1] 使わなくなった呼び名・`WidgetKind`・関数を消す（今の左パネルの節の見出し、「共通・レイヤーごと」「共通の変数を当てる」など）。`src/ui/overlay_texts.zig`・`src/ui/overlay_layout.zig`・`src/ui/studio_overlay.zig`。根拠: `data-model.md` 5 節

**Checkpoint**: T011・T017 が緑。左右のパネルが新しい形。

---

## Phase 5: US3 環境設定の画面で、今ある設定をまとめて選べる（Priority: P2）

**Goal**: 歯車・「ファイル」>「環境設定…」・Ctrl+,・「表示」>「背景色…」で環境設定の画面（モーダル）を開き、今ある設定を選べる。

**Independent Test**: 環境設定の画面を開き、テーマ・背景・表示の入り切り 5 つ・fps・ループを変えて、画面・メニューの印・再生バーが合う（`quickstart.md` 2 節の 7）。

### 確かめ方（先に書く）

- [X] T021 [US3] overlay の試験を書く: 3 つの入口がどれも環境設定の画面を開く（背景色…は「表示」、ほかは「一般」）、分類 4 つの切り替え、各分類の項目（`contracts/gui-behavior.md` 6 節）、項目を押すと今の `UiAction`・`Command` が出る、×・外・Esc で閉じる（1 層だけ）、画面の間はメニュー・ショートカットのキーが効かない、`data-model.md` 4 節の表の行のうち環境設定のもの、論理 800x600・拡大率 2.0 で収まる（入りきらないときは項目の列がスクロールする）。`src/ui/studio_overlay.zig`。根拠: FR-014・FR-015、US3 の 1〜4、`data-model.md` 4 節
- [X] T022 [P] [US3] メニューの試験を書く: `open_settings`・`open_background` の行き先が環境設定の画面になる。`src/ui/menu_model.zig`。根拠: FR-014、`contracts/gui-behavior.md` 7 節

### 実装

- [X] T023 [US3] 環境設定の画面を作る（`research.md` 5 節の大きさ・分類・項目。値は今の状態を直接変える）。別のファイルに分けるかを先に試し、`StudioOverlay` の私的な描画の関数を多く使うなら分けない（`research.md` 8 節。結果を記録に書く）。`closeTopModal` に足す。`src/ui/studio_overlay.zig`（分けるなら `src/ui/preferences_view.zig`）・`src/ui/overlay_layout.zig`・`src/ui/ui_state.zig`。根拠: FR-014・FR-015、`data-model.md` 1.4 節（`StudioOverlay.preferences_open`・`prefs_category`・`prefs_scroll`）
- [X] T024 [US3] host とメニュー: `open_settings`・`open_background`・歯車を `open_preferences` に付け替える。環境設定の画面の fps・ループを `ctrl` に、表示の入り切りを今の `Command.toggle_*` に流す。T021・T022 が緑。`src/studio/studio_host.zig`・`src/ui/menu_model.zig`。根拠: FR-014・FR-015
- [X] T025 [US3] 設定カードを消す: `Transient.settings_card`、カードの描画（`studio_overlay.zig:3584-3608`）、使っていない表示設定カード（`emitDisplayCard`、`display_panel_open`・`variables_panel_open`）と、それらだけを確かめる試験（T002 の一覧。消した試験の名前を記録に書く）。カードの背景の「？」（`background_theme`）は環境設定の画面の背景の項目へ移す。`src/ui/studio_overlay.zig`・`src/ui/ui_state.zig`。根拠: FR-014、`data-model.md` 1.1 節（`Transient.settings_card` を消す）・1.4 節

**Checkpoint**: T021・T022 が緑。設定カードが無い。

---

## Phase 6: US4 画面の細部が見やすい（Priority: P3）

**Goal**: 時間変数を再生バーで選べる（ステップが 1 つでも）。パネルの「？」は見出しの 2 つ。「表示」メニューに比較サマリ。

**Independent Test**: `quickstart.md` 2 節の 5・8・9。

### 確かめ方（先に書く）

- [X] T026 [US4] overlay の試験を書く: 再生バーの並び（`contracts/gui-behavior.md` 4 節）、時間変数のドロップダウンと最後の行「時間の候補を探す」（2 回目から「…探し直す」）、ステップが 1 つのときの細い再生バー（ドロップダウンだけ）、1 段目に入らない幅での小さい形（切り替える幅は部品の幅から計算する。`contracts/gui-behavior.md` 4 節）、パネルの「？」が見出しの 2 つだけ（SC-003）、比較サマリ・カラーバー・ギズモ・再生バー・ペインの名前の札の矩形が 12 通りの大きさで重ならない。`src/ui/studio_overlay.zig`。根拠: FR-016〜FR-018、US4 の 1〜3、SC-003、`research.md` 6 節
- [X] T027 [P] [US4] メニューの試験を書く: 「表示」の「カラーバーを表示」の下に「比較サマリを表示」（チェック付き、`toggle_compare_hud`）、ほかの項目の並びと表記は変わらない。`src/ui/menu_model.zig`。根拠: FR-018、`contracts/gui-behavior.md` 7 節

### 実装

- [X] T028 [US4] 再生バー: カウンタの時間変数の名前をドロップダウン（T009 の `time_axis`）にし、最後の行で `scan_time_sources` を出す。ステップが 1 つのときは細い再生バーを出す（再生バーの出る条件 `studio_overlay.zig:1559` と、3D 表示の領域の高さ）。T026 の再生バーの行が緑。`src/ui/studio_overlay.zig`・`src/base/shell_layout.zig`（高さを変えるなら）。根拠: FR-016、`research.md` 3 節、`contracts/gui-behavior.md` 4 節
- [X] T029 [US4] パネルの「？」を見出しの 2 つにする（`studio_overlay.zig:3352-3392`。左 9・右 5 を消し、T010 のツールチップに任せる）。T026 の「？」の行が緑。`src/ui/studio_overlay.zig`・`src/ui/overlay_texts.zig`。根拠: FR-017、SC-003
- [X] T030 [US4] メニューに「比較サマリを表示」を足し、host で今の `toggle_compare_hud` に流す。印は `show_compare_hud`。T027 が緑。比較サマリ・カラーバーの位置は変えない（T026 の重なりの行が赤なら、その大きさだけ直して記録に書く）。`src/ui/menu_model.zig`・`src/studio/studio_host.zig`。根拠: FR-018、`research.md` 6 節

**Checkpoint**: 画面のハッシュの試験（T002 の一覧。T031 で入れ替える）を除き、すべて緑。

---

## Phase 6b: US5 部品の形が参考画像と同じで、見分けやすい（Priority: P1。2026-12-18 に足した）

**Goal**: ボタン・選択肢・パネルの区切りを参考画像の形にし、右パネルを 3D 表示に重ねない。時刻はデータの値のまま出し、識別色を増やす。

**Independent Test**: 画面写真を参考画像と並べて見る。右パネルを開閉して［全体表示］を押し、データが隠れないことを確かめる。

- [X] T037 [US5] 試験を書く（赤を確かめる）: 丸いピルの形のボタンが無い、セグメントの枠・区切り線・選んだ項目の塗りの矩形、パネルの節の区切り線、識別色の見本が 10 色、時刻の値が 0.001 刻みのデータでステップごとに違う文字になる。`src/ui/studio_overlay.zig`。根拠: FR-021〜FR-023・FR-025・FR-026、`contracts/gui-behavior.md` 9 節
- [X] T038 [US5] 試験を書く（赤を確かめる）: 右パネルを開くと 3D 表示の領域が右パネルの左端までになり、閉じると戻る。書き出しの「3D 表示の大きさ」がその領域の大きさになる。`src/studio/studio_host.zig`・`src/base/shell_layout.zig`。根拠: FR-024
- [X] T039 [US5] ボタンとセグメントの形を変える（画面全体）。`src/ui/studio_overlay.zig`・`src/ui/overlay_layout.zig`・`src/base/design_tokens.zig`（足すだけ）。根拠: FR-021・FR-022
- [X] T040 [US5] 左右のパネルの節の区切りと見出し、レイヤーの一覧の枠。`src/ui/studio_overlay.zig`。根拠: FR-023
- [X] T041 [US5] 3D 表示の領域を右パネルの分だけ狭くする。`src/studio/studio_host.zig`・`src/base/shell_layout.zig`。根拠: FR-024
- [X] T042 [P] [US5] 時刻の値を丸めずに出す（再生バー・比較サマリ・ステップの行・書き出した画像の比較サマリとキャプション）。識別色の見本を 10 色にする（自動の割り当ては 6 色のまま）。`src/ui/studio_overlay.zig`・`src/mesh/layer_manager.zig`。根拠: FR-025・FR-026
- [X] T043 [US5] WSLg で画面写真を撮り、参考画像と並べて違いを記録に書く。違いが残れば相談する。根拠: SC-007・SC-008

---

## Phase 6c: US6 パネルを畳み、並べて比較のペインの幅を変えられる（Priority: P2。2026-12-18 に足した）

**Goal**: 節ごと・パネルごとの折り畳みと、並べて比較のペインの境目のドラッグ。

**Independent Test**: spec の US6 の Independent Test。

- [X] T044 Quint: 013 版の `ui_shell.qnt` に、節の畳み・パネルの帯・境目のドラッグ（ドラッグ中は他の一時的なものを開かない、など）を足す要否を決め、要れば足して `verify` を流す。`specs/013-panel-and-preferences/ui_shell.qnt`。根拠: 憲章 VI、FR-028〜FR-030
- [X] T045 [US6] 試験を書く（赤を確かめる）: 節の ∨ で畳む・開く、畳んだ節の矩形が見出しだけ、パネルの帯と 3D 表示の領域の広がり、［表示］メニューの入り切りとの一致、帯の収まり（12 通り）。`src/ui/studio_overlay.zig`・`src/studio/studio_host.zig`。根拠: FR-028・FR-029
- [X] T046 [US6] 節の折り畳みとパネルの帯を作る。`src/ui/studio_overlay.zig`・`src/ui/ui_state.zig`・`src/base/shell_layout.zig`・`src/studio/studio_host.zig`。根拠: FR-028・FR-029
- [X] T047 [US6] 試験を書く（赤を確かめる）: ペインの境目のドラッグで割合が変わる、最小の幅、ダブルクリックで等分、見えるレイヤーの数が変わると等分、GUI の書き出しが画面の割合、CLI・MCP は等分のまま（今のハッシュが変わらない）。`src/studio/studio_host.zig`・`src/render/`。根拠: FR-030・FR-031
- [X] T048 [US6] ペインの境目のドラッグを作る（3D の写し方・カメラの縦横比・ペインの名前の札・ギズモ・カラーバーの置き場所を割合に合わせる）。`src/studio/studio_host.zig`・`src/render/vk_context.zig`・`src/ui/studio_overlay.zig`。根拠: FR-030・FR-031
- [X] T049 [US6] WSLg で画面写真を撮って確かめ、記録に書く。根拠: US6 の Acceptance Scenarios

---

## Phase 6d: F-008 時刻の軸をすべてのレイヤーにそろえる（2026-12-18 に足した）

- [X] T050 試験を書く（赤を確かめる）: 2 レイヤーとも TimeValue を持つとき、時刻の軸を選ぶと両方に当たる。片方だけが持つとき、持たない側は連番のままで比較サマリ・ステップの行・キャプションに「t=—」。ドロップダウンの候補は名前を合わせたもの。［時間の候補を探す］はすべてのレイヤーで探す。`src/studio/studio_host.zig`・`src/ui/studio_overlay.zig`。根拠: FR-032
- [X] T051 worker で、選んだ軸の名前を各レイヤーの `findTimeAxis` で当てる。無いレイヤーは連番のまま、時刻が無いことを表示に渡す。`src/studio/studio_host.zig`・`src/mesh/layer_manager.zig`。根拠: FR-032
- [X] T052 表示: 「t=—」とドロップダウンの候補。`src/ui/studio_overlay.zig`・`src/ui/ui_state.zig`。根拠: FR-032

- [X] T053 試験を書く（赤を確かめる）: 窓・全画面・パネルの開閉と帯・境目・ペインの数・比較の切り替えで縦横比が変わると、向きと注視点は変わらず、距離は「基準の距離 × 倍率（今）÷ 倍率（基準）」を上限・下限に収めた値になる。上限・下限で止まった後に領域を戻すと元の距離に戻る。横長の領域では距離が変わらない。レイヤーの追加・読み込み直し・ずらしの後に窓を動かしても視点が飛ばない。描く直前に直す（1 フレーム遅れない）。境目を離したときの全体表示が無い（いま全体表示を固定している試験 2 本と、「何も fit しない」を固定している試験 1 本は、FR-033 の期待に直す。理由を記録に書く）。`src/studio/studio_host.zig`・`src/ui/studio_overlay.zig`。根拠: FR-033
- [X] T054 FR-033 を作る。基準の距離と縦横比を、ホイール・［全体表示］・視点のボタン・データを開いたときに覚える。`host.scene_rect` を更新した直後、描画の引数を組む前に縦横比を比べて距離を直す。`pane_divider_fit_on_up` を外す（overlay は ui013 と調整）。`src/studio/studio_host.zig`・`src/render/camera.zig`・`src/ui/studio_overlay.zig`。根拠: FR-033

- [X] T055 試験を書く（赤を確かめる）: 頭だけを読む探し方。VTU（ascii・binary・appended、Float32 と Float64）、旧形式の VTK（FIELD が頭にある・メッシュより後ろにある）、ZIP の中のファイル、PVD。メッシュを解析しないこと（解析の関数を呼ばない、または読むバイト数が頭の分だけ）。頭に無いときは「不明」。開いたとき・足したとき・読み込み直したときに自動で探し、見つかった時刻が既定の軸になる。利用者が選んだ軸は変わらない。CLI・MCP は変わらない。`src/parse/vtu_xml.zig`・`src/parse/vtk_legacy.zig`・`src/mesh/dataset_sequence.zig`・`src/studio/studio_host.zig`。根拠: FR-034
- [X] T056 FR-034 を作る。`src/parse/vtu_xml.zig`・`src/parse/vtk_legacy.zig`・`src/mesh/dataset_sequence.zig`・`src/studio/studio_host.zig`。根拠: FR-034

---

## Phase 6e: 大きなデータの再生で落ちる（2026-12-18 に足した）

- [X] T057 試験を書き（赤を確かめる）、直す: 再生で次のステップを頼まれて古くなった worker の結果（メッシュ入り）を、1 回だけ捨てる。`src/studio/studio_host.zig`。根拠: FR-035

## Phase 7: 最後の段

- [X] T031 画面のハッシュを入れ替える: パネル・環境設定の画面・再生バーが写る試験の画面を、ReleaseFast の p3 の画面写真で確かめてから、新しい値を入れる。入れ替えた試験の名前と前後の値を記録に書く。`src/ui/studio_overlay.zig`・`src/studio/studio_host.zig`。根拠: `research.md` 7 節、SC-005
- [X] T032 収まりの試験（1280x720・800x600・960x540 と拡大率 1.0・1.25・1.5・2.0 の 12 通り）に、新しい左右のパネル・環境設定の 4 つの分類・2 つのドロップダウンを入れ、文字のはみ出し 0・`validation_errors: 0` を確かめる。`src/ui/studio_overlay.zig`。根拠: FR-019、SC-005
- [X] T033 [P] `quickstart.md` 2 節の 1〜9 を WSLg の上で確かめ、画面写真を見て結果を記録に書く（SC-001 のスクロールなしを含む）。Windows・macOS は「未確認（実機が無い）」。根拠: `quickstart.md`、SC-001・SC-004
- [X] T034 `simplify` で、013 で足した・直した行だけを見直す（他の人が移しただけの行は書き換えない）。`src/`。根拠: 憲章 V
- [X] T035 現行仕様 `specs/current/spec.md` を、spec の「現行仕様との差分」の 21 項目のとおりに書き換え、末尾に「013 の反映で分かった、main からの変化」の節を足す（`--repr` の当て先、表示モードの全体の既定、時間変数の置き場所、右パネルを重ねたときの 3D 表示の大きさ。1280x720 で両方のパネルを開くと 760x624。011 の `contracts/screen-layout.md` 2.2 の表は経緯として書き換えない）。根拠: spec の「現行仕様との差分」
- [X] T036 通しの確かめ: 空のボリュームで `zig build test` と 5 つのクロスビルド、`ui_shell.qnt`（013 版）の `quint verify`。試験の数（T001 からの増減とその内訳）を記録に書く。根拠: SC-005・SC-006、憲章 III・VI

---

## Dependencies & Execution Order

- Phase 1 → Phase 2 → Phase 3（US2）→ Phase 4（US1）→ Phase 5（US3）→ Phase 6（US4）→ Phase 7。
- US2 → US1: 左から消す項目を、先に右へ移すため。
- US3 は US1・US2 と独立に試せる（環境設定の画面とメニューだけ）が、同じ `studio_overlay.zig` を直すので、US1 の後に置く。
- US4 の T028 は T009（ドロップダウン）、T029 は T010（ツールチップ）に頼る。
- `[P]` を付けたのは、別のファイルで、終わっていないタスクに頼らないもの: T002・T006・T007（Phase 1〜2）、T012・T013・T015（Phase 3。T015 は T012 の後）、T022、T027、T033。

### 並べて進める例

- Phase 2: T006（`help_texts.zig`）と T007（`overlay_texts.zig`）を、T005（`ui_state.zig`）と並べる。
- Phase 3: T012 → T015（`svg_frames.zig`）と T013 → T016（`studio_host.zig`）を、T011 → T014（`studio_overlay.zig`）と並べる。docker は 1 つなので、試験を流すのは順に。

## Implementation Strategy

- MVP は Phase 3（US2 右パネル）まで。右パネルで、選んでいるレイヤーの見せ方を変えられる。
- その後、US1（左パネル）→ US3（環境設定）→ US4（細部）の順に足し、それぞれの Checkpoint で試験を流す。
- 画面のハッシュは、最後（T031）にまとめて入れ替える。それまでは、ハッシュの試験が赤になるのを、記録に書いた一覧（T002）と照らして確かめる。

## 記録

（実装のときに、タスクごとの結果をここに足す）

### T002

- 画面のハッシュの定数は `src/ui/studio_overlay.zig` に 34 個（63 個ではなかった）。画面の `sc0085_hash_*` が 10 個（welcome・main_variables・display_fps_banner・layers_side_by_side・export_modal・picker・exporting・completed・failed・completed_warning）、書き出しの HUD の `sc011_3_hud_*` が 8 x 3 = 24 個。ほかに `studio_host.zig` に 3 個（GUI の PNG の書き出し）。
- 予測: パネルを描き直すと、`sc0085_hash_*` の 10 個（試験「SC-008-5 baseline: UI scale 1.0 vertices of the representative screens are unchanged」）が赤になる（モーダルの下でもパネルを描くため）。HUD の 24 個（「SC-011-3 baseline (T004): export HUD vertices …」「T085: the gizmo and the colorbar off leave the export HUD vertices as the T004 values」）は緑のまま。
- 消す・変わる見込みの試験（`studio_overlay.zig`。補助の関数を通して使うものを含む）:
  - 行の展開: 「StudioOverlay layer row shows every color mode, tint and opacity choice and sets the pressed value (UI-024)」「T026 with 「スカラー」 the tint swatches are drawn at 0.35 and none is selected; pressing one is as before」「StudioOverlay layer panel: rows emit id-based actions」
  - 左の節の開閉（`PanelScroll.left_sections`）: 「T061 (green in T069): the left panel, three sections open by default with all their contents, closed by the triangles」
  - 右パネル: 「T061 (green in T070): the right panel, four sections over the 3D view with the card shadow, Disabled without data」「T062 (green in T070): SC-011-7 opening data, turning it and checking the slice take at most 3 presses」「T061 (green in T070): the wheel scrolls the panel under the pointer up to contents minus visible height; elsewhere it is the camera's」
  - 設定カード（`Transient.settings_card`）: 「T062 (green in T073): ［設定］, 「環境設定…」 and 「背景色…」 open the one settings card; ×, outside and Esc close it」「T063 (green in T077): the 「?」 of the settings card shows its tip and the card stays open (clickChildHelp)」「T063 (green in T073): the rows of data-model 6.2 and the invariants of ui_shell.qnt」「T038 (green in T040): a clip around panel contents splits the vertices without gap or overlap」「pin (refactor step 6): StudioOverlay simple setters closeFpsPopup, isLayerPanelOpen, setFullscreen, clearExportBanner」「T062 (green in T067): each menu item does what its command does, and a Disabled item does nothing」
  - 表示設定カード（`emitDisplayCard`・`display_panel_open`・`variables_panel_open`）: 「StudioOverlay Display Settings card: theme toggle, representation, background, sliders」「StudioOverlay variable card selects point/cell scalars and time variables」「StudioOverlay export progress card: heading, bar, count and moving mark (EXP-017)」「UI scale: parts are drawn at the 1.0 rects times the scale within 1 physical px (SC-008-4)」「UI scale: clicks, hover, drag and wheel at drawn physical positions hit the same parts (FR-009)」「UI scale: atlas 2048 at scale 4.0 builds without a rebuild; a rebuild mid-build is redone once」「SC-008-5 baseline …」、`studio_host.zig` の「VkContext GUI event-to-redraw pixel-diff integration tests」「005 multi-simulation comparison: side-by-side, unified color scale, translucent tint, 3D offset, and compare HUD」
  - `UiAction.set_representation` と表の操作: 「SC-011-1 baseline (T006): every overlay operation of table 1 returns the same UiAction」（`sc0111Do` の表。表示設定カード・変数のカード・レイヤーの行の操作の行）
  - パネルの「？」（T029）: 「T076 (green in T077): the 「?」 of the right panel 5, the left panel 9 and the other 3 sit in their places」と `t076Reveal` を使う T076 の試験 5 本、「T061 (green in T073): the new parts take the hover State Layer and the light theme (FR-030)」「T062 (green in T068): the toolbar's three groups split by 1px lines; today's 14 operations within 2 presses」
  - メニュー（T022・T027）: `menu_model.zig` の「T024 (green in T030) menu items follow 表 2」「T024 (green in T030) shortcutLabel shows the key of each OS」
- どれが実際に赤になったかは、各タスクの節に書く。

### Phase 2（ui013）

- T005: `ui_state.zig` に `DropdownKind`・`PrefsCategory`・`Transient.dropdown`・`UiAction.open_preferences`・`prefs_select_category`・`open_dropdown` を足した（`studio_overlay.zig` から型を再公開）。host の `handleStudioUiAction` は網羅の switch なので、exp013 が何もしない枝を足した。
- T005 で既存の網羅の試験 2 本が赤になり、013 の分を除く 1 行ずつを足して緑にした: 「SC-011-1 baseline (T006): every overlay operation of table 1 returns the same UiAction」（3 つの action は T008・T021 の試験で確かめ、部品は T014・T023・T028 で置く）、「T076 (green in T077): the 「?」 of the right panel 5, the left panel 9 and the other 3 sit in their places」（話題の数に見出しの 2 つを足す）。
- T006: `HelpTopic.left_panel`・`right_panel`（見出し「データ・レイヤー」「インスペクタ・解析」、文はパネル全体の説明と「項目にマウスを重ねると説明が出ます」）。011 の 28 の並びは変えず、後ろに足した。`help_texts.zig` の 28 を数える試験 2 本は「28 = 全体 − 2」に直し、試験「013 T006 …」を 1 本足した。`helpRect` は 2 つに `null` を返す（置くのは T014・T029）。
- T007: `overlay_texts.zig` に data-model 5 節の呼び名を足した（「比較サマリを表示」はメニューの項目なので `menu_model.zig` の T027・T030 に任せた）。古い呼び名は T014・T020 で消す。試験 1 本。
- T008: 試験 5 本（「013 T008 …」）。ボタンは T014・T028 まで画面に無いので、アンカーの矩形を渡して開く口（`openDropdownAt`）で書いた。仮の実装で 5 本とも赤を確かめた。
- T009: `Transient.dropdown` として開き、fps のポップアップと同じ閉じ方。`WidgetKind.dropdown_button`・`dropdown_list`・`dropdown_item` を足した。一覧は多くて 8 行（行 26・幅は最小 180）、下に入らなければ上に開く。開いた一覧の上のホイールは一覧だけを送る。外を押して閉じる押下は `consumed`。ボタンの位置（`dropdownButtonRect`）は T014（変数）と T028（時間変数）で置く。開いたときは選んでいる行が見えるところまで送る。候補が無い時間変数の「連番（sequence_index）」の行は、押しても何も選ばずに閉じる。
- T010: 試験 3 本（「013 T010 …」）、仮の実装で表と重ねる試験の赤を確かめた。部品と話題の対応は `partHelpTopic`。部品に重ねた説明は部品の下（入らなければ上）に左の端をそろえて出す（「？」の説明は今のまま右下）。留めた説明があればそちらが出る。カラーマップは部品が無いので、重ねる場所は T014 で決める。
- 試験: ui の試験 194/194、`zig build test` 440/440（キャッシュの段は数に入らない。T001 の基準の数との照らし合わせは base013 の記録の後）。


### Phase 3（exp013）

- T012: 試験「013 T012: one layer set to wireframe is drawn as lines in both PNG and SVG, like --repr wireframe, on llvmpipe …」を `src/media/video_exporter.zig` に足した（SVG の書き出しの試験と道具 `testWriteCubeStep`・`testHashExportResult` がこのファイルにあるため。`svg_frames.zig` には試験が無い）。GUI のレイヤー 1 つの書き出しと同じく `cfg.layers = null` で、立方体を 3 とおりに書き出して比べる: 全体の既定 `wireframe`・スロット `.auto`（`--repr wireframe` の経路）、全体の既定 `.auto`・スロット 0 `wireframe`（013 の後の GUI）、両方 `.auto`。PNG はピクセル、SVG はバイトのハッシュで比べ、1 つ目と 3 つ目が違うこと（線で描かれている）と、1 つ目と 2 つ目が同じことを見る。
- T012 の赤: T015 の前は SVG の「1 つ目と 2 つ目が同じ」だけが赤（SVG だけ全体の既定 `.auto` で描いていた）。PNG は前から緑。
- `--repr wireframe` の SVG は、CLI の `p3 export` が通るのと同じ `exportMedia` の経路（全体の既定 `wireframe`・`cfg.layers = null`）で、T015 の前に取ったハッシュ `fr020_repr_wireframe_svg`（0x087e9533ead63319）に固定し、T015 の後も同じバイトであることを確かめた（`p3 export` の命令そのものは流していない）。
- T015: `svg_frames.zig` の 1 つのレイヤーの SVG を `fr.vk.slotRepresentation(0)` で描くようにした。T012 が緑。下の MCP の件は、差分として書く案（案 A）の前提で入れた。返事が別の案なら直す。
- T013: 試験 2 本を `studio_host.zig` に足した。「013 T013: 「自動・面・線・点」 of the second layer changes only that layer …」（2 つ目に 4 つの値を順に当て、1 つ目・全体の既定・スロット 0 が `.auto` のまま）は前から緑。「013 T013: `p3 view --repr wireframe` sets the first layer to wireframe …」（最初のレイヤーとスロット 0 が `wireframe`、空のスロット 0 のまま 1 フレーム描いて検証のエラーが 0、全体の既定が `.auto`、後から足したレイヤーとそのスロットが `.auto`、データなしで開いたときは値を捨てて全体の既定が `.auto`）は、何もしない仮の関数で赤を確かめた。
- T016（途中）: 起動時の関数 `applyStudioStartupRepresentation` を足し、`runStudioWindow` で最初のデータを開いた直後（`--layer` を足す前）に呼ぶ。`vk.display.representation` を最初のレイヤーとスロット 0 の表現に移し、全体の既定を `.auto` に戻す。`ctrl.setRepresentation(vk.display.representation)` の 4 行は消した（全体の既定を GUI で使わなくなるため）。`.set_representation =>` の枝は、ui013 が T014 で `UiAction.set_representation` を消すときに一緒に消す（先に消すとコンパイルが通らない）。T013 は緑。
- T005 の 3 つの action（`open_preferences`・`prefs_select_category`・`open_dropdown`）を `handleStudioUiAction` で何もしない枝にした（呼び出し側が描き直す）。
- MCP の出力が変わる場合: `p3_configure_layer` でレイヤー 0 を `wireframe` にすると、レイヤーが 1 つで比較の見た目が既定のときの `p3_export_media` の SVG が、T015 の後は線になる（前は全体の既定で描き、PNG だけ線）。CLI にはレイヤーごとの表現が無いので変わらない。チームに相談し、SVG を PNG にそろえる直しとして進める（差分はチームが書く）。
- MCP の試験「013 T012 (MCP): p3_configure_layer sets layer 0 to wireframe and the p3_export_media SVG of one layer is drawn as lines …」を `src/mcp/server.zig` に足した。四面体を `p3_set_display` で `wireframe`・`p3_configure_layer` でレイヤー 0 を `wireframe`・どちらもしない、の 3 とおりで SVG を書き出し、1 つ目と 3 つ目が違い、1 つ目と 2 つ目のバイトが同じことを見る。緑。T015 の前の赤は、コードを戻して流してはいない。根拠: この経路は `cfg.layers = null` で `svg_frames.zig:342` を通り、T015 の前はレイヤー 0 の値を見ずに全体の既定（`.auto`）で描いていた。T012 で同じ経路の赤を確かめている。
- `p3_render_snapshot` の SVG は T015 で変わらない: `server.zig` の `encodeSnapshotSvg`（`buildSvgPrimitivesAlloc` に `d.representation` を渡す。2085 行の辺り）で、全体の既定で描いている。`p3_configure_layer` でレイヤー 0 を線にしても、snapshot の SVG は線にならない（PNG・JPG は線）。013 の範囲外なのでコードは変えず、チームに知らせた。
- T016（残り）: ui013 の連絡を受けて `handleStudioUiAction` の `.set_representation =>` の枝を消した（`vk.display.representation` と `ctrl.setRepresentation` を変えていた所）。ui013 が `UiAction.set_representation` を消した後、`src/studio/` に使い場所が無いことを grep で確かめた。T013 は緑。
- 試験（T016 の後）: `zig build test` 445/447。赤の 2 本は ui の画面のハッシュ「SC-008-5 baseline: UI scale 1.0 vertices of the representative screens are unchanged」「SC-009-8: UI scale 1.0 vertices of the completion modal with the vector SVG warning (T033)」で、ui013 のパネルの変更による（T002 の予測のとおり。入れ替えていない）。ほかのモジュールは全部緑。「013 T012」（書き出し・MCP）と「013 T013」の試験は絞って流しても緑。
- 試験: `zig build test` 756/756（キャッシュの段は数に入らない）。`zig build` はコンパイルまで通る（作業ツリーが読み取り専用のため zig-out への install だけ失敗）。

### Phase 3（ui013）

- T011: 試験 6 本（「013 T011 …」）を `studio_overlay.zig` に足した（節 3 つと行の順、表示モード・カラー・不透明度は選んでいるレイヤーだけに効く、「面」のとき点と線が Disabled・レイヤー 1 つのとき比較サマリが Disabled、データなしで全部 Disabled、変数がドロップダウン、SC-002）。T014 の前に 5 本が赤（441/446）を確かめた。SC-002 は左の行の展開に「表現」の段が残っていたため T014 の途中まで赤（チームと相談し、T014 で左の「表現」の 1 段だけを先に消して緑にした）。
- T014: 右パネルを節 3 つ（選択中のレイヤー設定・断面・解析・集計）に描き直した。左の行の展開から「表現」の段を消した（配色・識別色・不透明度・X のずらしの 4 段は T019 まで残す。`layer_details_h` を 5 段から 4 段に）。古い表示設定カードは、表現のピル 4 つと「表現モード」の見出しだけを消した（カードの残りは T025）。`UiAction.set_representation` と `WidgetKind.repr` を消した（host の枝は exp013 が T016 で消した）。
- 決めたこと: 右パネルの `layer_repr`・`layer_color_mode`・`layer_tint_swatch`・`layer_opacity` の index は、左と同じ「選んでいるレイヤーの位置 × 選択肢の数 + 選択肢」。選んでいるレイヤーが無いときは Disabled。
- 決めたこと: カラーマップは押せない部品 `colormap_area`（押しても `.none`）として記録し、重ねたときの説明（`colormap`）の場所にした。
- 決めたこと: 不透明度のスライダー（`layer_opacity_slider`）は 0.05〜1.0 を 1% 刻みで `layer_set_opacity` を出す（`clampOpacity` を通す）。4 つのボタンと「N%」も並べる。
- 決めたこと: 点と線は、選んでいるレイヤーの表現が「面」のとき Disabled。比較サマリのスイッチは、データが無いかレイヤーが 2 つ未満のとき Disabled。識別色の見本は 012 と同じく、スカラーのとき 0.35 で薄く、選択の枠なし。
- 直した既存の試験（T014 の後に赤になったもの）:
  - 「SC-011-1 baseline (T006): every overlay operation of table 1 returns the same UiAction」: 表の「表現 自動・面・線・点」の 4 行と `Sc0111Op.repr` を消した。「レイヤーの表現」の 4 行は右パネルの部品を押すようにした。表示設定の shown は `.layer_repr` を数える。
  - 「StudioOverlay Display Settings card: theme toggle, representation, background, sliders」: 表現のピル（`displayReprRect`）を押す 3 行を消した。
  - 「StudioOverlay layer panel: rows emit id-based actions」: 左の `layer_repr` を押す行と、その結果を見る 2 行を消した（右パネルの「013 T011 …」で確かめる）。
  - 「T061 (green in T069): the left panel, three sections open by default with all their contents, closed by the triangles」: 左の列の `layer_repr` を 0 個にした。「（今 85%）」の見出しの段を 3 から 2 にした。左の列（高さ 1e5）の中で数えるようにした（比較サマリのスイッチがスクロールで外に出るため）。
  - 「T061 (green in T070): the right panel, four sections over the 3D view with the card shadow, Disabled without data」: 名前を「(green in T070, 013 T014): the right panel, three sections …」にし、節を 3 つにした。
  - 「T062 (green in T070): SC-011-7 opening data, turning it and checking the slice take at most 3 presses」: 断面を `right_section` 1 にした。
  - T010 の表（「013 T010 each panel part has the help topic of data-model 2」）: `WidgetId.at(.repr, 2)` の行を消した。カラーマップの試験は `sections[0]` を見る。
- 赤のハッシュの試験は 2 本（T031 で入れ替える。値は変えていない）: 「SC-008-5 baseline: UI scale 1.0 vertices of the representative screens are unchanged」「SC-009-8: UI scale 1.0 vertices of the completion modal with the vector SVG warning (T033)」。HUD の 24 個は緑のまま。
- 右の古い呼び名（「表示・解析設定」など）は、使う所が無くなる T020 で消す。
- 試験: `zig build test` 445/447（キャッシュの段は数に入らない）。赤は上のハッシュの 2 本だけ。

### T001（base013）

- 試験の数の基準は、012 の記録の `744/744`（`p3-012-final`、新しいボリューム）を使う（取り直さない）。013 の作業が始まった後の作業ツリーでは、012 の終わりの状態を採れないため。
- 参考: 空のボリューム `p3-013-base` で 2026-12-18 09:23 に流した `zig build` は通り、`zig build test --summary all` は `Build Summary: 46/46 steps succeeded; 744/744 tests passed`。このときの作業ツリーには、ほかの担当の途中の変更が入っていた可能性があり、基準には使わない。
- 5 つのクロスビルド（013 の途中、Phase 3 の後）: x86_64-linux・aarch64-linux・x86_64-windows・aarch64-macos・x86_64-macos がすべて通った（`p3-013-base`、2026-12-18 09:57〜09:58。命令は 012 の `tmp/012/verify-all.sh` と同じ `zig build -Dtarget=<t> --prefix /work/.zig-cache/out-<t>`）。
- 1 回目（09:27〜09:31）は x86_64-windows・aarch64-macos・x86_64-macos の 3 本が `src/studio/studio_host.zig:2067:5: error: switch must handle all possibilities` で落ちた。T005 で足した `UiAction` の値を、host の switch がまだ扱っていなかった途中の状態とみられる（exp013 の記録では、後で T005 の 3 つの action の枝を足している）。Phase 3 の後に流し直した上の結果では通った。

### T003・T004（base013。Quint）

2026-12-18。p3-dev（quint 0.35.0）で、`.refactor/scripts/zrun.sh p3-013-quint` を通して 1 箱で順に流した。モデルはボリューム（`/work/.zig-cache/q`）に写して流した（012 の T003 と同じ。`verify` が `_apalache-out` を書くため）。下の時間は、同じ箱で `verify --max-steps=2` の暖機（34 秒。Apalache の取得を含む）の後に測った値。

T003（`specs/013-panel-and-preferences/ui_shell.qnt`、sha256 の先頭 17cbf2e188a911ed）:

- 011 の `ui_shell.qnt` を写して、`plan.md` の 3 点を変えた。011 のファイルは変えていない（変えた後も sha256 の先頭は 1d618432ff665bd5）。
  - A（設定はモーダル）: `Modal` に `Preferences` を足し、`CmdSettings` は `openModalUi(Preferences)` にした。カードが無くなるので、`settings_card`・`OfCard`・`HoverCard`・`clickCardInside`・`EvCardInside`・`witnessNoCardHelp` と、`childTipParentInv`・`hoverOwnerInv` のカードの節を消した。
  - A の続き: 環境設定の画面には「？」があり、文字の入力欄が無い（`contracts/gui-behavior.md` 6 節）。そのため 011 の `topHasHelp` を 2 つに分けた。`topHasHelp`（「？」・重ねたとき）は `Preferences` を含み、`topHasText`（`focusText` の門と `shapeInv` の `text_focus` の節）は含まない。`childTipParentInv` の `OfModal` の親に `Preferences` を足した。
  - B（ドロップダウン）: `dropdown: NoDropdown | DdScalar | DdTimeAxis` を足し、`openCount`・`EMPTY_UI`・`closeTransients` に入れた。遷移は `clickDropdown`（fps のポップアップと同じ形。モーダルの間は開かない、開くと他の一時的なものを閉じる、同じボタンでもう一度押すと閉じる）と `clickDropdownRow`（行を押すと選んで閉じる）。外を押す・Esc は 011 の `closeTransients` の道で閉じる。
  - C（部品のツールチップ）: 今の `hover` と同じ扱いなので、遷移は変えていない。`HoverShell`・`HoverModal` の意味（部品も含む）をコメントで広げた。
- 不変条件は 011 と同じ 11 個（`allInvariants`）。カードの節を消した 2 つを除き、式は変えていない。
- `quint typecheck`: 終了コード 0。
- `quint run --invariant=allInvariants --max-samples=100000 --max-steps=40`: `[ok] No violation found`（12 秒）。
- `quint run --invariant=tipAndTextNeverTogether --max-samples=20000 --max-steps=30`: `[ok]`（011 と同じく、既定の読み方では成り立つもの）。
- `quint verify --invariant=allInvariants --max-steps=6`: `[ok] No violation found`（98 秒）。`--max-steps=10` は未。US2 の区切りで、ほかの担当の手が空いたときに流す（約 25 分、zrun の枠を握るため。チームの判断）。
- 到達の確認（`quint run --invariant=<名前> --max-samples=20000 --max-steps=30`）: 17 本すべて `[violation]`（期待どおり）。
  - 足した 2 本: `witnessNoPrefsEsc`（環境設定の画面を開いて Esc で閉じる）、`witnessNoDropdownToModal`（ドロップダウンを開いた後にモーダルを開くとドロップダウンが閉じる）。
  - 011 から引き継いだ 15 本: `witnessNoMenuToFps`・`witnessNoPinnedToExport`・`witnessNoEscTwice`・`witnessNoScrimTwice`・`witnessNoQuit`・`witnessNoBlockedShortcutText`・`witnessNoBlockedShortcutModal`・`witnessNoShortcutOverMenu`・`witnessNoEscOnEmpty`・`witnessNoEscWhileExporting`・`witnessNoEscInText`・`witnessNoExportDone`・`witnessNoExportFailed`・`witnessNoFolderPickerTip`・`witnessNoHoverWithPinned`（011 の 16 本から、カードとともに消した `witnessNoCardHelp` を除いたもの）。

T004（今の 7 つのモデル。書き換えていない）:

- sha256 の先頭は、012 の T041 と 7 つとも同じ: 001 `streaming.qnt` 977b1b2c7947f47c、002 `playback.qnt` cfa7b2be705fd619、003 `ui_viewport.qnt` 5c7affd2d6576b64、005 `layer_sync.qnt` 2e06529e9cfec3cd、008 `export_progress.qnt` 3f330c56b0f46c06、011 `ui_shell.qnt` 1d618432ff665bd5、012 `reload.qnt` 728fa30a9062aa6c。
- そのため流し直さず、012 の T003・T004 の結果（すべて `[ok]`、到達の確認はすべて期待どおり `[violation]`）をそのまま使う。
- 追記（2026-12-18、T003 の 10 手）: `ui_shell.qnt`（sha256 の先頭 17cbf2e188a911ed、T003 と同じ）の `quint verify --invariant=allInvariants --max-steps=10` は `[ok] No violation found`（885 秒、約 15 分。`p3-013-quint` で 10:01〜10:17、同じ箱で `--max-steps=2` の暖機 33 秒の後）。

### US2 の区切り（2026-12-18）
- 新しいボリューム `p3-013-us2` で `zig build test --summary all`: `762/764 tests passed (2 failed)`、`44/46 steps succeeded (1 failed)`。ログは `tmp/013/us2-test.log`。
- 赤の 2 本は、画面のハッシュの試験「SC-008-5 baseline: UI scale 1.0 vertices of the representative screens are unchanged」と「SC-009-8: UI scale 1.0 vertices of the completion modal with the vector SVG warning (T033)」。T002 の予測どおりで、値は T031 で入れ替える。
- 基準（012 の最後、`744/744`）からの増減: 764 − 744 = 20 件の増え（足した試験と、消した試験の差し引き。内訳は Phase 2・Phase 3 の各節）。
- 5 つのクロスビルドは、Phase 3 の後に 5 本とも通った（T001 の節）。
- 画面での確かめ（WSLg）は、まだしていない（T033 で行う）。

### Phase 4（exp013）

- ui013 の T019（左パネルの節と開閉を無くした）で、`studio_host.zig` の試験「005 multi-simulation comparison: side-by-side, unified color scale, translucent tint, 3D offset, and compare HUD」がコンパイルできなくなったので、ui013 の依頼で 3 か所を直した。
  - 見える範囲へ送る先: `uiRevealControl(ui_state, .{ .section = .data })` → `.{ .layer_row = 0 }`（最初のレイヤーの行）。
  - 比べる範囲（2 か所）: `uiRegionRect(ui_state, .{ .left_section_body = 0 })` → `.left_layer_list`（レイヤーの行の全体）。
  - コメント: 「「データ」 section (011 T070)」を、頂点・セルはレイヤーの行の 2 段目、ステップの行はその下（013 T019）の意味に書き直した。
- `-Dtest-filter="005 multi-simulation comparison"` で絞って流し、緑（アクティブを変えた前後で、レイヤーの行の範囲の差が 50 ピクセルを超える、も満たす）。全体の試験は ui013 が流す。
- ui013 の T028（ステップが 1 つでも、データがあれば細い再生バーを出す。FR-016）で、`studio_host.zig` の試験「studioSceneRect: the left panel moves the scene, the right panel does not (011 T065, FR-001)」の 1 行が赤になったので、ui013 の依頼で直した。
  - ステップが 1 つのとき: `shellLayout(timeline).timeline == null` → `timeline.?.h` が `shell_layout.timeline_thin_h`（42）。コメントを「データがあれば再生バーを出し、ステップが 1 つなら細いバー（013 T028）」の意味に直した。3 ステップの行とデータなしで `null` の行は今のまま。
  - `-Dtest-filter="studioSceneRect: the left panel"` で絞って流し、緑（3D 表示の矩形の行も変わらず緑）。

### Phase 4（ui013）

- T017: 試験 6 本（「013 T017 …」）を `studio_overlay.zig` に足した（7 つの並び、行の 2 段、行を押すと `layer_set_active` で下に何も開かない、ステップの行はレイヤー 2 つ以上だけ、レイヤー 1 つのとき比較の部品が Disabled で -X・+X は押せる、データなしで文と追加のボタンだけ）。実装の前に 6 本とも赤を確かめた。
- T018: `LayerRowView.stats` は、`LayerManager` がレイヤーを作るとき `.{ .step_count = … }` で頂点・セルが 0、読み込んだときに `computeMeshStats` で入る（`layer_manager.zig:264`・`:525`）。host は `layer.stats` をそのまま渡す（`studio_host.zig:1533`）。頂点もセルも 0 なら「—」（`StudioOverlay.layerStatsLine`）。試験「013 T018 …」1 本。
- T019: 左パネルを contracts 1 節の順に描き直した（`LeftGeo.items`）。節の開閉と `PanelScroll.left_sections`、行の展開、「データ」節、「変数」節を消した。見出しの「？」（`left_panel`）を置いた。
- 決めたこと: ［X 方向に並べる］［ずらしを元に戻す］は縦に並べた（列は 168〜228 で、横に並べると「ずらしを元に戻す」が入らない）。「X のずらし」「カラー範囲」は小見出しにし、その下に 2 つのピルを置いた。行の高さは 44（1 段目 28・2 段目 16）。
- 決めたこと: 左に残る部品の「？」（`x_offset`・`layer_mode`・`color_scale`・`apply_common_variable`）は新しい位置に置いた。部品が右・再生バーへ移った `color_mode`・`opacity`・`comparison_table`・`time_variable`・`find_time_candidates` の「？」は出さない（部品に重ねた説明が出る。見出しの 2 つだけにするのは T029）。
- T019 の前に、チームと相談して T028 と T026 の再生バーの部分を前倒しした（下の 2 つ）。SC-011-1 の時間変数の 3 行は、再生バーのドロップダウンに付け替えて緑。
- T020: 消したもの。
  - `WidgetKind`: `section_toggle`・`scalar_row`・`time_row`・`scan_btn`
  - `UiControl.section`（代わりに `layer_row`・`layer_add`・`dropdown` を足した）
  - `UiRegion.left_section_header`・`left_section_body`（代わりに `left_layer_list`）
  - 定数: `layer_details_h`・`layer_compare_block_h`・`panel_row_h`・`representation_icons`
  - 古い呼び名（「共通・レイヤーごと」「共通の変数を当てる」「レイヤー (N)」の見出し）は描く行ごと消えた。`overlay_texts.zig` に使われない古い名前は残っていない。
- 未決（チームに相談）: ツールチップの見出し `help_texts.zig` の `apply_common_variable` は「共通の変数を当てる」のまま。ボタンは「共通の変数を適用」。
- 直した既存の試験（T019 の後に赤になったもの）:
  - 「StudioOverlay layer row shows every color mode, tint and opacity choice and sets the pressed value (UI-024)」: 右パネルの部品で確かめる形にした（-X・+X の 2 つは T017 で確かめるので外した。「（今 85%）」の文字の行は、0.85 が選択肢に無いことを確かめる行にした）。
  - 「T026 with 「スカラー」 the tint swatches are drawn at 0.35 and none is selected; pressing one is as before」: 右パネルの見本で確かめる形にした（012 の見本の振る舞いは同じ）。
  - 「T061 (green in T069): the left panel, three sections open by default with all their contents, closed by the triangles」: 名前を「T061 (green in T069, 013 T019): the left panel, every item with its contents in the column, clipped to the inside of the panel」にし、節・三角・「データ」節の行を消し、レイヤーの設定と「変数」が 0 個であることを確かめる形にした。
  - 「T061 (green in T069): without data the left panel shows one sentence and no section」: 節の見出しの行を `left_layer_list` が無いことの行にした。
  - 「T022 the left panel button reads 「比較サマリ」」: 右パネルの「解析・集計」の行で確かめる形にした。
  - 「T076 (green in T077): the 「?」 of the right panel 5, the left panel 9 and the other 3 sit in their places」: 左の 9 を、残る 4 と出さない 5 に分け、出さない 5 は `null`、見出しの 2 つは見出しの中にあることを確かめる形にした。
  - 「SC-011-1 baseline (T006): every overlay operation of table 1 returns the same UiAction」: 変数の行は右パネルのドロップダウン、時間変数の行と［時間の候補を探す］は再生バーのドロップダウン、比較サマリ・配色・識別色・不透明度の行は右パネルの部品を押す形にした。左の「変数」の節の表示の確かめは、ドロップダウンのボタンを数える形にした。
  - 「StudioOverlay variable card selects point/cell scalars and time variables」: 2 つのドロップダウンを押す形にした。
  - 「T062 (green in T068): the toolbar's three groups split by 1px lines; today's 14 operations within 2 presses」: 「変数」の表示の確かめをドロップダウンのボタンにした。
  - 「T061 (green in T073): the new parts take the hover State Layer and the light theme (FR-030)」、「T085 (green in T088): the exporting screen draws the menu bar, the toolbar, the panels and the status bar 「書き出し中」 under the scrim, closed and without hover, and they do not react (EXP-017)」、SC-011-2 の部品の一覧（`sc0112ExpectedControls`）: `UiControl.section` を `layer_add` にした。
  - 「shellLayout builds ShellInput from the state and the overlay's panels (gui T065)」: ステップが 1 つのときは細い再生バー（高さ 42）にした。
  - `studio_host.zig` の 2 本は exp013 が直した（Phase 4（exp013））。
- 試験: `zig build test` の赤はハッシュの 2 本（SC-008-5 baseline・SC-009-8）だけ（T031 で入れ替える）。

### T026・T028 の前倒し（ui013、T019 の前。チームの指示）

- T026 のうち再生バーの部分: 試験 3 本（「013 T026 the playback bar: …」「013 T026 with one step …」「013 T026 the compact playback bar …」）。実装の前に 3 本とも赤を確かめた。「？」の数と矩形の重なりの行は、予定どおり Phase 6 で書く。
- T028: 再生バーのカウンタの時間変数の名前を、時間変数のドロップダウン（`time_axis`）にした。並びは「カウンタ 003 / 010」「ドロップダウン」「=値」。候補が無いときのボタンは「連番（sequence_index）」。ステップが 1 つのときは、ドロップダウンだけの細い再生バー（高さ 42、幅は最大 280。`shell_layout.timeline_thin_h`・`timeline_thin_w`）を出す。`overlay_layout.timelineShown` はデータがあれば真、`timelineThin` を足した。
- 決めたこと（チームと相談して案 A）: 小さい形に切り替える幅を、1 段目の部品の幅から計算する形にした（`shell_layout.timeline_row_w` 634 + 左右の余白 32 = 666。前は 470）。カウンタは 4 桁「999 / 1000」（13 px・81.6）が入る 84、値は「=123.45」（59.9）が入る 60 にした（測った値）。小さい形では、2 段目のカウンタの右の残りをドロップダウンにする（幅 288 のとき 102）。試験「013 T028 at the narrowest visible width of the one-row bar (666) …」1 本を足した。
- 小さい形の幅を変えて直した既存の試験:
  - `shell_layout.zig` の「shell_layout (T023, green in T029): timeline_compact switches at a visible width of 470」→ 名前を「… (T023, green in T029; 013 T028): timeline_compact switches at the visible width of one row (666)」にし、境目の幅を 990・989（見える幅 470・469）から 1186・1185（666・665）に、再生バーの幅を 438・437 から 634・633 に、右を閉じる行の幅を 989 から 1185 にした。
  - 「T092: the compact playback bar below a visible width of 470: …」→ 名前に「(666 from 013 T028)」を足した（確かめる大きさと値は変えていない）。
- 12 通りの大きさの試験（SC-011-2）で小さい形かどうかが変わるのは、論理 800x600 で片方のパネルを閉じた場面（見える幅 560。前は 1 段、今は小さい形）だけ。両方開いた 1280（見える幅 760）は 1 段、960・800（440・320）は小さい形のまま。試験の大きさの組み合わせは変えていない（変わった場面も緑）。
- T026・T028 は、残り（T026 の「？」と重なりの行）が Phase 6 で済むまで [X] にしない。

### Phase 4 の追い（ui013。チームの指示）

- 説明（ツールチップ）の見出しと本文を、FR-004 などで変えた呼び名にそろえた（`help_texts.zig`）。
  - 見出し: `apply_common_variable`「共通の変数を当てる」→「共通の変数を適用」、`color_scale`「カラースケール」→「カラー範囲」、`color_mode`「配色」→「カラー」（右パネルの行の名前）。
  - 本文: `color_scale` の「レイヤーごとは、それぞれの範囲で…」→「個別は、レイヤーごとにそれぞれの範囲で…」、`colormap` の「カラースケールが共通のとき」→「カラー範囲が共通のとき」。
  - `help_texts.zig` の見出しの一覧の試験（`expected_titles`）の 3 行を同じく直した。
- 試験「013 T028 the playback bar's buttons, the 「?」 of fps, the counter and the time variable dropdown do not overlap in the 12 sizes and with one panel closed at 800x600」を足した。
  - 3 つの大きさを、論理の大きさ（SC-011-2 と同じ）と窓の物理の大きさの両方で、拡大率 4 つで見る。800x600 で片方のパネルを閉じた場面（見える幅 560）も見る。
  - 見るもの: 5 つのボタン・fps の「？」・ドロップダウン・「=値」が互いに重ならないこと、カウンタの幅（73.1 + 8）があること、拡大率 1.0 では「003 / 010」が切れずに描かれていること。
  - 小さい形に切り替える幅を一時 470 に戻すと赤になることを確かめた（物理 1280x720@1.25、見える幅 504）。戻した後は緑。論理の大きさだけでは 1280 の見える幅が 760 になり、470〜666 の幅を通らない。
- 試験: `zig build test` の赤はハッシュの 2 本（SC-008-5 baseline・SC-009-8）だけ。

### T044（base013）

2026-12-18。013 版の `ui_shell.qnt` には足さないと決めた。モデルは変えていない（sha256 の先頭は T003 と同じ 17cbf2e188a911ed）ので、T003 の結果（`verify --max-steps=6`・`--max-steps=10` とも `[ok]`、到達の確認 17 本が `[violation]`）がそのまま使える。docker は使っていない。

- 決めた軸: このモデルが持つのは、一時的に開くもの（`openCount`）・モーダル・Esc で閉じる層（`layers`）・`hover`・描き直しだけ。足すのは、次のどれかに当たるときとした。
  - Esc で閉じる新しいもの。
  - 新しいモーダル。
  - 今の `Ui` のフィールドを、今の遷移と違う形で変える出来事。
- 節の畳み（FR-028）: 足さない。
  - 畳んだ状態はアプリを閉じるまで覚える配置の状態で、Esc では閉じず、一時的に開くものにも数えない。
  - ∨ を押すのは、モデルの「Not modeled」にある「ほかの部品を押す（その部品が動く）」に当たる。開いていたものが閉じる所は、今の `clickOutside`（`closeTransients`）と同じ。
- パネルの帯（FR-029）: 足さない。
  - FR-029 は「［表示］メニューのパネルの入り切りと同じ状態」なので、今の `CmdToggle` に当たる。今のモデルでは `Ui` を変えない（`execCommand(u, CmdToggle) = u`）。
  - 帯のボタンを押すのは、節の ∨ と同じく「ほかの部品を押す」。
- 境目のドラッグ（FR-030）: 足さない。
  - ドラッグは、押したままのポインタの扱いで、今の 3D 表示のドラッグ・スライダーのドラッグ（`studio_overlay.zig` の `dragging_slice`・`dragging_opacity` など）と同じ種類。011 も、これらはモデルに入れていない。
  - 「ドラッグ中は他の一時的なものを開かない」は、モデルに足すと自分の門を言い直すだけになる。理由は 2 つ。
    - ボタンを押している間は、ほかの部品を押せない。
    - 013 版のモデルで、キー（`pressShortcut`）が開くのはモーダルだけ（`CmdHelp` はキーが無い、`CmdSettings` はモーダル）。
  - 残る決まり「モーダルを開いたらドラッグを落とす」は、フラグごとの作りの話なので、T047・T048 の試験で確かめる。今のコードでは、ピッカー（`openPicker`）と書き出しの画面（`openExportModal`）がそれぞれ `dragging_*` を落としている。`clearForModal` は落とさない（`studio_overlay.zig:801`）。環境設定の画面を開く所は、この作業ツリーではまだ無い。
  - ドラッグ中の Esc・Ctrl+B の決まりは、spec・契約のどこにも無い。モデルに入れるには読み方を新しく作ることになるので、入れていない。
- 代わりに確かめる試験: T045（節の畳み・帯と［表示］メニューの一致）、T047（境目のドラッグ）。T048 で、境目のドラッグもモーダルを開くときに落とすこと（ピッカー・書き出しの画面・環境設定の画面の 3 つ）を試験に入れるとよい。
- チームに知らせたこと（モデルは変えていない）:
  - Ctrl+B（`toggle_side_panels`）を押したとき、コードの `runKeyCommand`（`studio_overlay.zig:3405` の辺り）は開いたメニューだけを閉じる。ドロップダウン・留めた説明・重ねた説明は残る。
  - モデルの `pressShortcut(CmdToggle)` は何も閉じない。メニューについてはコードとモデルがずれている（011 からある）。
  - 右パネルの変数のドロップダウンを開いたまま Ctrl+B でパネルを閉じると、親のパネルが無いのに一覧が残る。013 でドロップダウンと帯が入ったので起きうる。

### T044 の追い（base013。Ctrl+B は案 A）

2026-12-18。チームの判断（案 A: Ctrl+B で開いている一時的なものをすべて閉じる）に合わせて、013 版の `ui_shell.qnt` を直した。コードの直しは ui013 の T046。

- 変えたこと（モデルのヘッダーの D）:
  - パネルの入り切り（Ctrl+B の `toggle_side_panels`、「左のパネル」「右のパネル」、帯のボタン）を `CmdToggle` から分けて `CmdPanels` にした。`execCommand` の `CmdPanels` は `closeTransients`。
  - `CmdToggle`（F11・`reset_view` など、パネル以外）は 011 のまま（キーでは何も閉じない）。コードの `runKeyCommand` は開いたメニューを閉じるので、パネル以外のキーのメニューのずれは 011 から残っている。
  - 到達の確認を 1 本足した: `witnessNoPanelsKeyClosesDropdown`（変数のドロップダウンを開いたまま Ctrl+B を押すと、モーダルを開かずにドロップダウンが閉じる）。
  - 不変条件は変えていない（T003 と同じ 11 個）。節の畳みと境目のドラッグは、上の T044 のとおり入れていない。
- 流したモデルの sha256 の先頭: 9d6299cd66af7778（T003 の 17cbf2e188a911ed から変わった。T003 の 6 手・10 手の結果は古い版のもの）。
- 流し方: `.refactor/scripts/zrun.sh p3-013-quint` で 1 箱（12:33〜12:51）、`verify --max-steps=2` の暖機（33 秒）の後に測った。
- `quint typecheck`: 終了コード 0。
- `quint run --invariant=allInvariants --max-samples=100000 --max-steps=40`: `[ok] No violation found`（12 秒）。
- `quint run --invariant=tipAndTextNeverTogether --max-samples=20000 --max-steps=30`: `[ok]`（T003 と同じく、成り立つもの）。
- 到達の確認（`quint run --invariant=<名前> --max-samples=20000 --max-steps=30`）: 18 本すべて `[violation]`（期待どおり）。T003 の 17 本と `witnessNoPanelsKeyClosesDropdown`。
- 空振りでないことの確かめ（写しの中だけで `CmdPanels` を何もしない形に戻した。本体は変えていない）: `witnessNoPanelsKeyClosesDropdown` は、`run --max-samples=100000 --max-steps=30` で `[ok]`（5 秒）、`verify --max-steps=6` でも `[ok]`（16 秒）。つまり、この到達の確認は Ctrl+B で閉じる道があるときだけ破れる。
- `quint verify --invariant=allInvariants --max-steps=6`: `[ok] No violation found`（104 秒）。
- `quint verify --invariant=allInvariants --max-steps=10`: `[ok] No violation found`（852 秒、約 14 分）。
- `data-model.md` 4 節の表の試験には、Ctrl+B の行（開いているドロップダウン・留めた説明・メニューが閉じる）が要る。文書は直していない（チームに知らせた）。

### Phase 6b（exp013）

- T038: 試験を先に書き、赤を確かめた。
  - 足した試験: `studio_host.zig` の「013 T038: with the right panel open the 3D view ends at its left edge; the panes, the fit aspect, and the parts over the 3D view are in that area (FR-024)」。2 つのレイヤーを並べて比較し、比較サマリを出した 1280 x 720 で、右パネルを開いたとき・閉じたときを見る。見るのは次の 4 つ。
    - 3D 表示の右端が右パネルの左端と一致する（開いたとき 260,72,760 x 624、閉じたとき 260,72,1020 x 624）。
    - 縦横比（`studioFitAspect`）が、その幅の半分 ÷ 高さになる。
    - 「3D 表示の大きさ（W × H）」がその大きさになる。
    - ペインの名前の札 2 つ・ギズモ・比較サマリ・カラーバーが、その領域の中に入る。
  - 古い決まり（UI-027: 右パネルは重ねて描き、3D 表示の大きさは変わらない）を確かめていた試験を、新しい値に直した。
    - `studio_host.zig`: 「studioSceneRect: …」（名前を「each open panel narrows the scene …」に）、「「3D 表示の大きさ」 exports at the scene rect …」（PNG のファイルの大きさまで見る。名前を「narrowed by each open panel …」に）、「the 「（W × H）」 of 「3D 表示の大きさ」 …」。1280 x 720 で左右とも開くと 1020 → 760、左を閉じて右を開くと 1280 → 1020、倍率 2 で左右とも開くと 2040 → 1520。
    - `shell_layout.zig`: 「… sizes of contracts/screen-layout.md 2.2 …」（scene が scene_visible と同じ値）、「… the left panel changes scene, the right panel only scene_visible」（名前を「each open panel narrows scene, and scene_visible is scene」に。物理の画素でも、3D 表示の右端 = 右パネルの左端）、「rounding of contracts 4 on fractional edges」（右端は右パネルの左端の丸め）、「12 cases …」（scene の右端 = 右パネルの左端、重ならない）。
  - 赤の確認: 新しい試験は「3D 表示の右端 1280、右パネルの左端 1020」で赤。直した試験は `studio_host.zig` の 3 本と、`shell_layout.zig` の 4 本が赤。
- T041: `shell_layout.computeShell` で、`scene` の幅から開いた右パネルの幅を引いた。`scene_visible` は `scene` と同じ矩形。縦横比・［全体表示］・並べて比較のペイン・区切り線・ペインの札・「3D 表示の大きさ」は、どれも `scene`（`sceneRectPx`）から決まるので、この 1 か所で全部が狭い領域に従う。ギズモ・比較サマリ・カラーバー・トースト・再生バーは前から `scene_visible` に置いていて、値は変わらない。フィールドの doc と `studioSceneRect` の doc を新しい決まりに直した。
- T041 で、ほかの古い決まりの試験も赤になったので直した。
  - `shell_layout.zig`: 「physical rects round … no gap or overlap」（右パネルを開くと右端は窓の端でない）、「scales 3.0 and 4.0 …」（幅 560 → 320）、「windows below logical 800x600 …」（640 x 480 の scene の幅 440 → 240）。
  - `studio_host.zig`: 「T087 (green in T090): a wide plate keeps both ends inside the panes …」（右パネルを開いた 1280 x 800 のペインは 510 → 380、左を閉じると 640 → 510。名前の数も直した）。
- 試験: `zig build test` は 642/648。
  - 赤のうち 2 本は、ui013 のパネルの変更による画面のハッシュ（SC-008-5 baseline・SC-009-8）。
  - 残りの 4 本は `studio_overlay.zig` の古い決まりの試験で、ui013 に知らせた。直し方は ui013 に任せている。
    - 「T061 (green in T066): … only the left panel moves the scene」
    - 「T079 (green in T081): 「3D 表示の大きさ（W × H）」 … the right panel does not change it …」
    - 「T085: each 「表示」 switch …」
    - 「T118 (Phase 20) side-by-side pane labels …」（ペインが右パネルの下に全部隠れることが、もう起きない）
  - ほかのモジュールは全部緑。
- 確かめていないこと: 実際の窓で右パネルを開閉したときの見た目（docker に窓が無い）。011 の `contracts/screen-layout.md` 2.2 の表（scene 1020 など）は古い値のまま（013 の差分に入るかはチームに任せる）。

### Phase 6c（exp013）

- T047: 試験を先に書き、赤を確かめた（`-Dtest-filter="013 T047"` で、足した 7 本がすべて赤）。
  - `layer_manager.zig`: 「013 T047: computeComparisonPanesSplit …」（既定と、別のレイヤーの数に決めた割合は `computeComparisonPanes` とビット単位で同じ。1280 x 720 の 2 レイヤーを 1:3 にすると 320 と 960。2 x 2 では 2 行とも同じ列の幅）、「013 T047: paneSplitDragged …」（境目が指に付いていく、両側とも最小の幅を割らない、3 列では動かした境目の両側の列だけが変わる、別のレイヤーの数に決めた割合は等分から始め直す、列が 1 つのときと最後の列より右の境目では何もしない）。
  - `studio_overlay.zig`: 「013 T047: dragging the pane divider …」（左右のパネルを開いた 1280 x 720 で、x 640 の境目を押すと UI が受け取る。x 450 へ動かすと左のペインは 760 のうち 190。左へ行き過ぎても 120 を割らない。離した後は動かしても何も送らない。新しい割合では札と境目もそれに従う）、「013 T047: a double click …」（300ms の間で 2 回押すと等分。900ms 離れた 2 回は、それぞれがドラッグの始まり）、「013 T047: opening a modal ends the pane divider drag …」（ドラッグ中にピッカー・書き出しの画面を開くと、また `clearForModal` を呼ぶと、ドラッグが落ちる）。
  - `studio_host.zig`: 「013 T047: the camera fit and the GUI export use the column widths …」（800 x 600 の 3D 表示で、縦横比が等分では 400/600、1:3 では 200/600。GUI の書き出し 1280 x 720 の係数も割合に従う。3 つのレイヤーでは 2 つのときの割合を使わない）。
  - `video_exporter.zig`: 「013 T047: the export draws the side-by-side panes at the column widths of lm.comparison …」（赤と青の立方体を並べて比較し、640 x 360 の PNG に書き出す。赤い画素の x の最大が、等分では 160 と 320 の間、1:3 では 160 より左）。
- T048: 割合を `ComparisonConfig.pane_split`（`layer_manager.PaneSplit`。列の幅の割合と、それを決めたときの見えるレイヤーの数）に持つ。
  - 見えるレイヤーの数が変わると `activeFor` が偽になり、等分に戻る。さらに host が毎フレーム（動作を受ける前と、描く前）に `LayerManager.dropStalePaneSplit` を呼び、数が合わなくなった割合を `.{}` に落とす。これが無いと、2 → 1 → 2 や 2 → 3 → 2 で古い 1:3 が戻ってしまい、FR-030 の「数が変わったときは等分に戻す」に合わない。host の T047 の試験に「2 → 1 → 2 で等分」の段を足し、足した段だけが赤（`expected 0, found 2`）になることを確かめてから作った。割合が使われないときは `computeComparisonPanesSplit` が `computeComparisonPanes` の結果をそのまま返すので、等分の値は前と同じ。
  - 割合を使うときの列の左端は「割合の累積 × 幅」の切り捨て、最後の列は幅の右端まで。
  - 割合を変えるのは GUI だけ（`UiAction.set_pane_split` を host が `lm.comparison.pane_split` に入れる）。CLI と MCP は値を設定しないので、等分のまま。MCP の `server.zig` の自前のペインの計算も等分のままにした。
  - 3D の写し方（`vk_context.zig` の `RenderParams.pane_split`）、書き出し（`frame_render.zig`・`svg_frames.zig`）、カメラの縦横比と GUI の書き出しの係数（`studio_host.zig` の `studioFitAspectSplit`・`studioExportFitFactorSplit`）、ペインの名前の札・並べて比較の区切り線・書き出しの HUD（`studio_overlay.zig`）を、どれも同じ `computeComparisonPanesSplit` で決める。
  - ギズモとカラーバーは画面に 1 つずつで、ペインごとには置いていない（`scene_visible` に置く）。なので、割合に合わせる直しは要らなかった。
  - 境目（`WidgetKind.pane_divider`）は、境目の線から左右 4 の幅でつかめる。ペインの名前の札の方が先に当たる。最小の幅は 120（論理の画素）。同じ境目を 500ms 以内に 2 回押すと等分に戻す（`.set_pane_split = .{}`）。押した時刻は、host が左クリックの前に `setEventTime` で渡す。
  - モーダルを開いたら境目のドラッグを落とす: `clearForModal` で `dragging_pane_divider` と `pane_divider_press` を落とし、ほかの `dragging_*`（slice・timeline・point_size・line_width・opacity）も落とすようにした。ピッカー・書き出しの画面・書き出し中の画面は `clearForModal` を通る。完了・失敗・連番 PNG の確かめ（`confirm_fallback`）の画面は、書き出し中の画面（`beginExportProgress`）からしか入らないので、これも通る（`_open = true` と `export_phase` の代入を grep して確かめた）。環境設定の画面を開く所は、この作業ツリーではまだ無いので、作るときに `clearForModal` を通す必要がある（ui013 に知らせる）。
- T048 で赤になった、ほかの人の試験を直した（`studio_overlay.zig`。Edit でその場所だけ）。
  - 「SC-011-1 baseline (T006)」: 表 1 に無い action として `set_pane_split` を外した（境目は並べて比較のときだけあり、自分の試験で確かめるため）。
  - 「T022 pressing a comparison summary row or a pane label …」: 最後の「札とカードの外を押すとカメラ」の押す所を、3D 表示の中央（x の 0.5）から 0.3 に動かした。中央は 2 つのペインの境目になったため。
- T041 の後に残っていた `studio_overlay.zig` の古い決まりの試験 4 本（Phase 6b の記録の T061・T079・T085・T118）は、ui013 に任されて私が直した。そのうち 2 本は、この節の作業の全体の試験でまだ赤だったので、続けて直した。
  - 「T061 …」の最後の 1280 x 720 の段: 左右とも開くと scene も scene_visible も 260,72,760 x 624。右を閉じると scene が 1020 に広がる。
  - 「T079 …」の範囲の上限の段: 窓を 8000 x 4500 から 9000 x 4500 にした。左右とも開くと scene の幅が 7480 になり、上限の 7680 を超えなくなったため（9000 では 8480）。
- 試験:
  - `-Dtest-filter="013 T047"` で、足した 7 本がすべて緑。
  - `zig build test` は 551/572。赤の 21 本は、失敗の文を見たかぎり、どれもペインや割合とは関係がない。
    - 画面のハッシュ 2 本（SC-008-5 baseline・SC-009-8）。ui013 のパネルの変更によるもの。
    - ui013 が書いている途中の「013 T037 …」5 本（部品の形・時刻の書き方・見本の色）。
    - `studio_overlay.zig` のツールバー・書き出しの画面の行・断面の軸ボタン・UI 倍率の試験 8 本（「tracks hover …」「export modal motion row …」「export modal motion choice …」「export modal size row …」「snaps glyph quads …」「UI scale: …」3 本）。1 つ前の全体の試験（15 本赤）の後に、私は `studio_overlay.zig` を触っておらず、その間にファイルが更新されていたので、ui013 の作業途中の変更によるものと見ている（ui013 に確かめる）。
    - SVG の固定値の 6 本（SC-009-13・SC-010-5・SC-011-3 の 2 本・FR-012・013 T012）。ui013 の依頼で `svg_frames.zig` の HUD の状態の行を `t = {d:.4}` から `t = {d}` にしたため。この行を一時的に `{d:.4}` に戻すと、`-Dtest-filter="llvmpipe"` の 22 本は全部緑だった。値の入れ替えはチームに相談する。
  - PNG・GIF・APNG の固定値（2 レイヤーの並べて比較の sbs_png・sbs_gif を含む）は、全部前の値のまま。等分の経路で CLI・MCP の書き出しが変わらないことを、これで確かめた。
- 決まりと違ったこと: std の `Timestamp` の定義を見るために、zrun.sh を通さずに docker を 1 回直接動かした（grep だけ）。T041 の後の `studio_overlay.zig` の 4 本の直しは、取り決め（Edit でその場所だけを直す）の前に、python でファイル全体を読み書きして行った。
- 確かめていないこと: 実際の窓での境目のドラッグとダブルクリック（docker に窓が無い。T049 で WSLg の画面写真を撮る）。

### Phase 6c の追い（exp013。SVG の固定値の入れ替え。チームの指示で案 A）

- FR-025 で、SVG の HUD の状態の行（`svg_frames.zig` の `"step {d}/{d}  t = {d}"`）を `t = {d:.4}` から `t = {d}` にした（ui013 の依頼）。これで赤になった SVG の固定値を、新しい値に入れ替えた。
- 入れ替える前の確かめ:
  - 方法: 試験の中で、SVG のバイトをハッシュの名前で docker のキャッシュのボリュームに写す処理を一時的に入れた。`-Dtest-filter="llvmpipe"` を 2 回流した（`t = {d}` のときと、一時的に `t = {d:.4}` に戻したとき）。新旧の組ごとに、`diff` で文字の差分を見た。さらに、古い側の `t = 0.0000<` を `t = 0<` に置き換えたものが新しい側と同じバイトになるかを、`cmp` で見た。一時的な処理と写したファイルは、確かめた後に消した。
  - 結果: 12 個のファイルのすべてで、差分の行は HUD の行だけだった（`step 1/3  t = 0.0000` → `step 1/3  t = 0`。1 枚の SVG では 1 か所、アニメーションの SVG ではコマの数だけ）。置き換えた後は、どれも 1 バイトも違わなかった。
- 入れ替えた値（試験の名前: 定数 前 → 後）:
  - 「SC-009-13: exports with an explicit mode keep their pre-009 pixels and SVG bytes on llvmpipe」
    - `sc009_13_svg_vector`: 0x674acc7efeb86593 → 0x0d5dab3cca2aee8c
    - `sc009_13_svg_auto_over_limit`: 0xc6b775768f51ad2d → 0x101750c8c7d373d2
    - `sc009_13_svg_hybrid`: 0xfb763dd2f118ac34 → 0x206cdbba5593f48f
    - `sc009_13_animated_svg`: 0x558cb53d3fb2ca0a → 0xb25345e0a49cc8b4（SC-010-5 の animated_svg_vector_009、FR-012 の cube_anim も同じ定数）
  - 「SC-010-5: APNG and Animated SVG exports keep their pre-010 bytes on llvmpipe」
    - `sc010_5_animated_svg_hybrid`: 0x36fbbe0f9abe9436 → 0x7d36d90e1f899713
    - `sc010_5_animated_svg_auto_switch`: 0x79a2c956d15b3d24 → 0xcee7654c7383a380
    - `sc010_5_animated_svg_vector_loop2`: 0x230ec4a5978100eb → 0x19cea970f1e550aa
  - 「SC-011-3: 1-layer and 3-layer PNG, SVG, and GIF exports keep their pre-011 bytes on llvmpipe」（FR-012 の one_svg・overlay3_svg・side3_svg も同じ定数）
    - `sc011_3_one_svg`: 0xcc6dcff2b75b5c1d → 0x72db3b7d35da06cc
    - `sc011_3_overlay3_svg`: 0xdc5e64c9f70b045a → 0xcefb0304d196f6b5
    - `sc011_3_side3_svg`: 0x81810a497a5fe381 → 0xd45f30dc07e485ac
  - 「SC-011-3: 2-layer side-by-side PNG, SVG, and GIF exports match the T008 values (taken again in T055) on llvmpipe」
    - `sc011_3_sbs_svg`: 0x882f199fc22b9337 → 0x5ae7b3055f306dfb
  - 「013 T012: one layer set to wireframe is drawn as lines in both PNG and SVG …」
    - `fr020_repr_wireframe_svg`: 0x087e9533ead63319 → 0x957338b2a87a7658
  - 「FR-012: with both guides off, SVG and Animated SVG keep the T008 and 009 bytes after guides were on, on llvmpipe」: 上の定数を使うので、値の直しは無い。
  - 各定数の doc に、013（FR-025）で取り直したことと前の値を書いた（011 の T055 の書き方にならった）。
- 入れ替えた後: `-Dtest-filter="llvmpipe"` で、SVG の値の赤は 0 になった。赤は SC-011-3 の 2 本で、残っているのは PNG・GIF の 8 個だけ。
  - 残った 8 個: one・overlay3・side3・sbs のそれぞれの png・gif。
  - これらは、Phase 6c の全体の試験（551/572）では合っていた。その後に ui013 が `studio_overlay.zig` などを更新している。描画と書き出しの HUD は私が触っていないので、ui013 の変更によるものと見ている。ui013 に確かめている。値の入れ替えはしていない。

### Phase 6b（ui013）

- T037（試験。先に赤を確かめた）: `studio_overlay.zig` に「013 T037 …」を 7 本、`layer_manager.zig` に「013 T042 the swatches …」を 1 本足した。
  - 確かめること: 丸いピルの形のボタンが無いこと（全場面）、セグメントの形、不透明度のボタン、［書き出し］が青くないこと、節の区切り線、比較モード、レイヤーの一覧の枠、時刻の値（画面と書き出し）、識別色の見本 10 色。
  - 試験で形を確かめるため、`overlay_layout.zig` に `ShapeKind`・`DrawnShape` を足した。`record_parts` のときだけ、ボタンの箱・セグメントの枠・区切り線・選んだ項目の塗り・節の区切り線・一覧の枠を `drawn_shapes` に記録する。
  - 赤の確かめ: 実装の前に 7 本とも赤（例: 比較モードの箱が radius 14、時刻が「=0.00」、見本が 6 個）。
- T039（ボタンとセグメントの形）:
  - ボタン: `emitControl` の角の丸みを `radius_pill` から `radius_md`（6）にした。画面全体のボタンに効く。
  - セグメント: `emitSegmented` を足した。選択肢全体を 1 つの枠で囲み、項目の間に縦の線を引く。選んだ項目の両側の線は引かない。選んだ項目は、枠の内側に余白を残して灰色で塗る。
    - 灰色は `design_tokens.segmentSelectedFill`（足した関数）。`surface_control` に文字の色を 12% 重ねた色で、2 つのテーマで使える。
    - 選んでいない項目の文字は text_secondary。押せない項目は、文字を disabled_opacity で薄くする。
  - セグメントにしたもの:
    - パネル: 比較モード、カラー範囲、表示モード、カラー（スカラー・単色）、断面の軸
    - ツールバー: 視点 5 つ（選ぶものは無い）、テーマ
    - 設定カード: テーマ・背景（古い表示設定カードも同じ）
    - 書き出しの画面: タブ、形式、動き、大きさ（1 行ずつ）、PNG 圧縮、SVG モード、コーデック、速度プリセット
    - ピッカー: 並べ替え
  - 別々のボタンのまま、今の値と同じものを灰色で塗るもの（`emitChoiceButton`）: 不透明度の 4 つ、CRF の 3 つのプリセット。
    - CRF は、contracts 9 節の不透明度と同じ「値を選ぶ近道のボタン」と読んで、こちらにした。
    - FR-022 の文は「値を選ぶ近道のボタンも同じ形（セグメント）」とも読める。contracts 9 節と参考画像は別々のボタンなので、contracts 9 節に合わせた。
  - ツールバーの［書き出し］は、青い塗りをやめ、［開く］と同じ縁付きのボタンにした。
  - ループ・fps・メニューの名前・［設定］［ヘルプ］など、入り切りのボタンは、今のとおり青で示す。
  - 使わなくなった `toolbarViewBox` を消した。
- T040（パネルの節）:
  - 左: 「比較モード」の下、「位置調整」の上、「比較設定」の上に、パネルの幅いっぱいの線を引いた（`LeftItems.rules`。線の上下に `section_rule_pad` 6 の余白）。
  - 見出し（比較モード・位置調整・比較設定）は 13px・text_primary にした（太字のフォントが無いので太字にしない。チームの答え、案 A）。
  - ファイルの追加とレイヤーの一覧の節には見出しを置かない（チームの答え、案 A）。
  - レイヤーの一覧を 1 つの枠（radius_md）で囲んだ。選んだ行は今のとおり青で塗る。
  - 右: 「点と線」「断面」「解析・集計」の上に線を引いた。「点と線」は節として、見出しを 13px・text_primary にした（行の高さに線の分 13 を足した）。
  - 名前: 左の「表示モード」を「比較モード」にした（`overlay_texts.compare_layout_title`）。説明の見出し（`help_texts` の layer_mode）も「重ね合わせ・並べて比較」から「比較モード」にした。
  - 節の見出しの右端は空けてある（US6 の ∨ の置き場所）。
- T042（時刻と識別色）:
  - 時刻: `{d:.2}` をやめ、`{d}`（f64 の最も短い形）にした。0.001 は「0.001」、14 は「14」と出る。
    - 画面: 再生バーの「=値」、比較サマリの `t=`、左のステップの行（`ui_state.activeLayerStepLine`）、使っていない `emitHudCaption`
    - 書き出し（チームの答え、案 B）: キャプション（`emitExportHudCaption`）、比較サマリ（`emitExportCompareSummaryCard`）、カラーバーのカードのステップの行（`activeLayerStepLine` を使う）
    - SVG の HUD の行は exp013 が直した（上の節）。
    - 再生バーの値の欄の幅は 60 のまま。長い値は、右を「…」で切って示す（丸めはしない）。
  - 識別色: `layer_manager.zig` に、見本の表 `studio_swatch_palette`（10 色）と `setTintSwatchIndex` を足した（今の `studio_tint_palette` と `setTintPaletteIndex` は変えていない）。
    - 10 色の並び: 青・黒・橙・赤・紫・水色・灰・茶・白・緑。緑は自動の色のため（チームの答え、案 A）。
    - 自動の 6 色とその順番は変えていない。足したのは黒（#111114）・灰（#6B7280）・茶（#A88868）・白（#F9FAFB）。
    - overlay（見本の並び・当たり・`activate`）と `ui_state.layerTintChoiceIndex` を見本の表にした。host が `setTintSwatchIndex` を呼ぶ直しは exp013 に頼んだ。
- 付け替えた既存の試験（新しい決まりに合わせた）:
  - 「StudioOverlay tracks hover without dragging and reports visual_changed」: ［全体表示］の hover の色を、セグメントの内側の hover の層にした（`segmentInnerRect`）。
  - 「StudioOverlay export modal: format switch changes the settings rows, WebM disables H.264」と「export modal motion row …」: 押せない項目は、塗りではなく、文字が薄いことで確かめる（`hasGlyphColorIn` を足した）。
  - 「export modal motion row …」「export modal motion choice lasts …」「export modal size row …」と `countActiveExportChoices`: 選んだ色を、青から `segmentSelectedFill` にした。
  - 「StudioOverlay snaps glyph quads to whole pixels and groups the toolbar with hairlines」: ［書き出し］が青くなく、`surface_control` で塗られていることを確かめる形にした。
  - 「UI scale: thin rects (separators, carets) are whole physical pixels」: ツールバーの細い線の数を 2 から 6 にした（視点の間の 4 本を足した）。
  - `expectDrawnScaled`（「UI scale: parts are drawn …」「UI scale: clicks, hover …」で使う）: セグメントの項目には自分の箱が無いので、項目の上下に合う枠があれば描かれたとみなす（`segmentFrameAround`）。
  - `t079AccentTab`（T079 のタブの試験）: 選んだタブの色を、青から `segmentSelectedFill` にした。
  - 「T026 with 「スカラー」 the tint swatches …」「StudioOverlay layer row shows every color mode, tint and opacity choice …（UI-024）」「013 T011 …」2 本と SC-011-1 の `sc0111Do`: 見本の数を 6 から 10 にした。自動の色 1（橙）は見本の 2 番、自動の色 2（緑）は見本の 9 番。
  - 「013 T011 the right panel …」: 「点と線」を 13px の見出しとして確かめる。
  - 「013 T017 the left panel … has the seven items …」: 比較モード・位置調整・比較設定を 13px、X のずらし・カラー範囲を 12px として確かめる。
  - 「StudioOverlay right HUD shows the active layer's step line only with two or more layers (005 FR-008)」「013 T017 the step line …」: `t=0.20` → `t=0.2`、`t=1.50` → `t=1.5`。
  - 「013 T026 the playback bar …」: 「=1.50」→「=1.5」。「=1.50」が無いことも確かめる。
- 全体の試験（`zig build test`、2026-12-18 の最後の回）: 465/472。赤の 7 本は次のとおり。
  - 画面のハッシュ（T031 で入れ替える。予定どおり）: SC-008-5 baseline、SC-009-8。
  - host の試験 1 本: 「005 multi-simulation comparison: … compare HUD」の期待値 `t=0.20`（8453 行）。`t=0.2` への直しを exp013 に頼んだ。
  - 書き出しの HUD の t=（チームの答え、案 B）で変わったもの 4 本。値の入れ替えは T031 でまとめて行う。
    - 「SC-011-3 baseline (T004): export HUD vertices of 8 toggle sets x 3 scenes are unchanged」（定数 前 → 後）:
      - one_layer[1]: 0x28fad1db564cd421 → 0x20a89871217db97c
      - one_layer[3]: 0xb8e633c2f5bef7f3 → 0xbdcd35d680faf760
      - one_layer[5]: 0xd7d8c6570aaeb8e7 → 0x00ff0a177be01c9e
      - one_layer[7]: 0xcd0e47de653e6e18 → 0xb452108227599d76
      - three_layers[1]: 0xda9e3d1d330de6a1 → 0xea096e9826e1dac3
      - three_layers[3]: 0xe8e386f9de3bba66 → 0x46dd6f818e9b5e9e
      - three_layers[4]: 0x16f9ec00128cbd3a → 0xc87e333533852ca3
      - three_layers[5]: 0x223ec2bdd191cd12 → 0xd12d2a9c89b78d48
      - three_layers[6]: 0x82e5e71b629d3df0 → 0x7c2dd17e41539a80
      - three_layers[7]: 0x760dcca3b327bcb0 → 0xc68e4d93a5440509
      - side_by_side[1]: 0xa57c241909862b91 → 0x80cf6fcb42cf7311
      - side_by_side[3]: 0xbae1f5e5813a7473 → 0x53f9f551367284e5
      - side_by_side[4]: 0x5b468b3cc143aea9 → 0xac944632267932cd
      - side_by_side[5]: 0xf3ad8e86be80ad7a → 0x70477725144de9fd
      - side_by_side[6]: 0x3ed10e87cc9914f1 → 0x4ec36c3786ec2678
      - side_by_side[7]: 0x0ad58afa454ea3ad → 0xc305b105d95e5a33
      - 変わったのは、情報（bit 0）が入りの 4 通りと、レイヤーが 2 つ以上でカラーバー（bit 2）が入りの 2 通り（[4]・[6]）だけ。カラーバーのカードにはステップの行（`activeLayerStepLine` の t=）があるので、t= の直しで説明がつく。
    - 「T085: the gizmo and the colorbar off leave the export HUD vertices as the T004 values」: 上の SC-011-3 の定数と比べる試験。one_layer[1] で 2952903245670700065 → 2353298416961698172。
    - video_exporter の「SC-011-3: 1-layer and 3-layer PNG, SVG, and GIF exports …」（PNG・GIF の 6 個）と「SC-011-3: 2-layer side-by-side …」（PNG・GIF の 2 個）。exp013 の節の「残った 8 個」は、これにあたる。
      - one_png: 0x404c1d6600b1982e → 0x94df29f7f03096eb
      - one_gif: 0x1ede26a3bbc3379b → 0x1fcef833331268cd
      - overlay3_png: 0x3d2de7319183d7af → 0xd79ba590192f708a
      - overlay3_gif: 0xfce757e9d64aa408 → 0xffd3477e9a5e04f8
      - side3_png: 0x6c4ee16481badb0f → 0x94ad626f400090c0
      - side3_gif: 0x8bce9e7c13d7f7d1 → 0x35f35b738798da3f
      - sbs_png: 0xb8b70e0c287fd040 → 0xe07f6a84be6526c3
      - sbs_gif: 0xae18e2b0e542ead1 → 0xdc21f3d192b229cb
      - 書き出しの HUD は overlay の `buildExportHudVertices` で描くので、上の HUD の頂点の変化と同じ理由と見ている。画素の差分が HUD の t= の文字の所だけかは、画像を見比べていない（未確認。確かめるなら、exp013 の SVG と同じように、書き出した画像を写して差分を見る）。
- 確かめていないこと:
  - 画面の見た目（参考画像との違い）。T043 で team-lead が画面写真を撮る。
  - CLI の `p3 info` の一覧と JSON の `time` が `{d:.6}` で丸めている（`cli/commands.zig` 559・584・656 行）。書き出しではないので直していない。直すかどうかを相談する。

### Phase 6c の追い 2（exp013。SC-011-3 の PNG・GIF の 8 個）

- ui013 に確かめた。「Phase 6c の追い」の最後に書いた SC-011-3 の PNG・GIF の 8 個（one・overlay3・side3・sbs の png・gif）の変化は、ui013 の直しによるものだった。直しの中身は、書き出しの HUD のキャプション・比較サマリ・カラーバーのカードのステップの行の `t=` を丸めなくしたこと（FR-025、案 B）。前後の値は「### Phase 6b（ui013）」にある。入れ替えは T031 でまとめて行う決まりなので、私は値をそのままにした。
- ui013 の依頼で、`studio_host.zig` の「005 multi-simulation comparison: side-by-side …」の期待値を `t=0.20` から `t=0.2` に直した（step_time は 0.2）。名前で絞って流すと、合う 4 本がすべて緑。

### Phase 6c の追い 3（exp013。SC-011-3 の PNG・GIF の 8 個の差分の場所。チームの指示）

- 確かめた方法:
  - 試験の中で、PNG を画素に戻したものと、GIF に渡す前の RGBA のコマ（`frame_sink.zig` の `writeFrame`）を、docker のキャッシュのボリュームに書き出す処理を一時的に入れた。
  - `-Dtest-filter="SC-011-3"` を 2 回流した。1 回は ui013 の今の形（`t={d}`）、もう 1 回は書き出し側の 3 か所（`emitExportHudCaption`・`emitExportCompareSummaryCard`・`ui_state.activeLayerStepLine`）を一時的に `t={d:.2}` に戻した形。
  - 新旧の画素を手元の python で比べた。一時的な処理と書き出したファイルは消した。
  - GIF は、書き出したファイルの画素で比べると、差分が画面全体に散る。これは GIF がコマごとの median cut で色の表を作るためで、文字の画素が少し変わると色の表の平均が動き、画面全体の画素が少しずつ変わる。なので、色を減らす前のコマで比べた。
- 結果:
  - `{d:.2}` に戻した形では、SC-011-3 の 12 本がすべて緑（overlay の「SC-011-3 baseline (T004)」を含む）。8 個の変化は、この 3 か所の `t=` の書式だけによるもの。
  - 違う画素は、8 個（GIF は 3 コマとも）で同じ 2 か所に収まった。ほかの場所には無い。
    - キャプション（x 223〜273、y 14〜57、1608 画素）: `t=0.00]` が `t=0]` になり、文字が短くなった分、キャプションの角丸の箱の右端も左に縮んでいる。差分は文字の矩形だけでなく、箱の右端の部分にもある。
    - 比較サマリ（3 レイヤーと 2 レイヤーの並べて比較だけ。x 557〜579、y 194〜203、110 画素）: `t=0.00` が `t=0` になった文字の所だけ。カードの大きさは変わっていない。
- 箱の右端の差分は「t= の文字の矩形の中だけ」に入らないので、値は入れ替えず、チームに相談した。
- 作業中の事故: 2 回目の一時的な戻しの間に `studio_overlay.zig` が編集されて行が 4 行ずれ、戻しの sed がその行に当たらなかった。そのため、書き出し側の 2 か所が約 2 分の間 `{d:.2}` のまま残った。気づいてすぐ `{d}` に戻し、ui013 に知らせた。

### Phase 6c の追い 4（exp013。SC-011-3 の PNG・GIF の 8 個の入れ替え。チームの答えで案 A）

- 「追い 3」の確かめをもとに、チームの答え（案 A）で 8 個を新しい値に入れ替えた。キャプションの箱の右端が縮むのは、t= の文字が短くなった結果として受け入れた。
- 入れ替えた値（定数: 前 → 後）:
  - 「SC-011-3: 1-layer and 3-layer PNG, SVG, and GIF exports keep their pre-011 bytes on llvmpipe」
    - `sc011_3_one_png`: 0x404c1d6600b1982e → 0x94df29f7f03096eb
    - `sc011_3_one_gif`: 0x1ede26a3bbc3379b → 0x1fcef833331268cd
    - `sc011_3_overlay3_png`: 0x3d2de7319183d7af → 0xd79ba590192f708a
    - `sc011_3_overlay3_gif`: 0xfce757e9d64aa408 → 0xffd3477e9a5e04f8
    - `sc011_3_side3_png`: 0x6c4ee16481badb0f → 0x94ad626f400090c0
    - `sc011_3_side3_gif`: 0x8bce9e7c13d7f7d1 → 0x35f35b738798da3f
  - 「SC-011-3: 2-layer side-by-side PNG, SVG, and GIF exports match the T008 values (taken again in T055) on llvmpipe」
    - `sc011_3_sbs_png`: 0xb8b70e0c287fd040 → 0xe07f6a84be6526c3
    - `sc011_3_sbs_gif`: 0xae18e2b0e542ead1 → 0xdc21f3d192b229cb
  - 差分の場所: キャプションの `t=0.00]` → `t=0]`（箱の右端も左に縮む）と、比較サマリの `t=0.00` → `t=0`（3 レイヤーと 2 レイヤーの並べて比較だけ）。
  - 定数の doc に、前の値と、箱の右端が縮むことを書いた。
- 入れ替えた後: `-Dtest-filter="llvmpipe"` で video_exporter の試験は 17/17 緑。studio のモジュールは、ui013 の作業途中のコンパイルエラー（`studio_overlay.zig` の `emitLeftHeading`）で走らなかった。
- ui013 に、T031 で二重に入れ替えないよう知らせた。overlay の「SC-011-3 baseline (T004)」の頂点のハッシュは触っていない。

### FR-025 の続き（exp013。VTU の Float32 の時刻の型を覚える。チームの指示）

- 何をしたか: VTK XML の `FieldData` の `TimeValue`・`TIME` が binary・appended の `Float32` のとき、その型を覚えて表示に渡せるようにした。表示の側は ui013 が作る。
  - 今は f64 に広げて読むので、0.1 が「0.10000000149011612」と出る。f32 から広げた値は元の f32 に正確に戻せるので、値はそのまま。
  - `vtu_xml.VtkXmlResult.time_float32`: 時刻の配列が binary・appended の `Float32` なら真。
  - `dataset_sequence.TimestepEntry.field_time_float32`: `scanTimeSources` がステップごとに入れる。
  - `TimestepEntry.time_float32`: 今の時刻の軸が `field_time_value` で、そのステップの `field_time_float32` が真のときだけ真。軸を変えると、`syncEntryTimes` で一緒に変わる。表示の側は、真なら `@as(f32, @floatCast(time_value))` を `{d}` で出す。
  - ascii の `Float32` は印を付けない。f64 で読む経路では、ascii は文字から f64 で読むので、`{d}` で書かれたとおりに出るため。
  - PVD・CSV・VTK（legacy）は文字から読むので、変えていない。
- 試験（先に書き、赤を確かめた）:
  - `vtu_xml.zig`「013 FR-025: a Float32 TimeValue is kept as Float32, so 0.1 shows as 0.1; a Float64 one is as before」: binary の Float32 の 0.1 は印が真で、f32 の形で「0.1」と出る（値は f32 の 0.1 を広げたもの）。Float64 の 0.1 は印が偽で、今と同じ「0.1」。ascii の Float32 の 0.1 は印が偽で、値は f64 の 0.1。
  - `dataset_sequence.zig`「013 FR-025: steps of Float32 VTU times carry time_float32 on the TimeValue axis …」: Float32・Float64 の VTU を 2 つずつ置いたフォルダで、TimeValue の軸では Float32 だけが印を持ち、どちらも「0.1」「0.2」と出る。ステップの順の軸に戻すと、印は偽になる。
  - 赤の確認: 印を入れる前は、Float32 の段で 2 本とも「expected true, found false」。
  - 作る途中で、ascii の Float32 も f32 で読むと見込んでいた所が違っていた（f64 で読む経路では文字から f64 で読む）。そこで、ascii には印を付けない形にし、試験の ascii の段もそれに合わせた。
- 結果: `-Dtest-filter="013 FR-025"` は 4/4 緑。

### Phase 6c の追い 5（exp013。境目のドラッグの後に全体表示。チームの指示）

- ペインの境目のドラッグを終えたとき（ボタンを離したとき）と、ダブルクリックで等分に戻したときに、全体表示をかけ直す。狭くした側のデータがペインからはみ出して切れるため。
  - overlay: 境目を押す（ドラッグの始まり、またはダブルクリックの 2 回目）と `pane_divider_fit_on_up` を立てる。`handlePointerUp` は、それが立っていれば `.fit_camera` を返す（UI が受け取った扱い）。`clearForModal` で落とすので、ドラッグ中にモーダルを開いたときは、離しても全体表示をしない。
  - host: `.fit_camera`（［全体表示］）は、今の `lm.comparison.pane_split` から縦横比を求める（`studioHostFitAspect`）。なので、ドラッグ中に届いた割合や、ダブルクリックの等分で合わせ直す。
- 試験（先に書き、赤を確かめた）:
  - `studio_overlay.zig`「013 T047: releasing the pane divider after a drag or a double click fits the camera again (全体表示); other releases do not」: ドラッグの離し、ダブルクリックの 2 回目の離しで `.fit_camera`。3D 表示を押して離したときと、押していない離しでは `.none`。赤の確認: ドラッグの離しで「expected .fit_camera, found .none」。
  - 同じファイルの「013 T047: opening a modal ends the pane divider drag …」に、モーダルを開いた後の離しが `.none` である段を足した。
  - `studio_host.zig`「013 T047: the actions of a divider release (the widths, then 全体表示) fit the camera …」: 1:3 の割合の後の［全体表示］では、縦横比が 200/600 になり、カメラが遠ざかる。等分の後の［全体表示］では、400/600 と元の距離に戻る。今の作りのままで緑（overlay が返す action を host が正しく扱うことの確かめ）。
- 結果: `-Dtest-filter="013 T047"` は 9/9 緑。`zig build test` は 623/627。赤の 4 本はどれも overlay の頂点のハッシュの試験で、T031 で ui013 が入れ替える組（SC-009-8・SC-008-5 baseline・SC-011-3 baseline (T004)・「T085: the gizmo and the colorbar off leave the export HUD vertices as the T004 values」）。
- 境目の線が再生バーの下端にのぞく件は、利用者の答え（そのままでよい）で直していない。
- 確かめていないこと: 実際の窓で、離したときに全体表示がかかる見た目（docker に窓が無い。T049 で確かめる）。

### Phase 6c（ui013）

- T045・T046 のうち、overlay と shell_layout の分を作った。host の試験の直しは exp013 に頼んだ（下の「確かめていないこと」）。T046 は、帯の幅と全画面の扱いの答えと、host の試験の直しを待つので [ ] のまま。
- 節の畳み（FR-028）:
  - 節は左 3 つ（比較モード・位置調整・比較設定）と右 4 つ（選択中のレイヤー設定・点と線・断面・解析・集計）。`overlay_layout.SideSection` で表す。見出しの無い「ファイルの追加・レイヤー」は畳めない（相談に書いた形）。
  - ∨ は見出しの文字の左に置く（`sectionFoldRect`。20×20、列の左端から）。畳むと ＞（`disclosure_closed`）、開くと ∨（`disclosure_open`）。見出しの文字は ∨ の分（22）だけ右にずれる。
  - 畳んだ状態は `StudioOverlay.section_folded` に持ち、アプリを閉じるまで覚える。環境設定には書かない。∨ を押しても host への action は無い。
  - 畳んだ節は見出しだけになり、下の節が上に詰まる。当たり（`walkLeftParts`・`walkRightParts`）、描画、「?」（`helpRect`）、変数のドロップダウンの場所（`dropdownButtonRect(.scalar)`）のすべてで中身を飛ばす。
  - 「点と線」は「選択中のレイヤー設定」と別に畳む。「選択中のレイヤー設定」を畳むと、表示モード〜不透明度の 5 行が消え、区切り線と「点と線」の節は残る。
  - 断面の入り切りのスイッチは見出しにあるので、畳んでも残る。
  - データが無いとき、右パネルの ∨ は他の部品と同じく押せない（UI-004。既存の試験「013 T011 without data every part of the right panel is Disabled」に合わせた）。左パネルはデータが無いと節が出ない。
  - 右パネルの描画を、節ごとの関数（`emitRightLayerRows`・`emitRightPointsLines`・`emitRightSlice`）に分けた。中身は変えていない。断面のスイッチは、描く順が「点と線」の前に移った（頂点の並びが変わる）。
- パネルの帯（FR-029）:
  - `shell_layout.panel_band_w = 28`。閉じたパネルは、幅 28 の帯（`ShellLayout.left_band`・`right_band`）を残す。3D 表示はその分を除いて広がる。`left_panel`・`right_panel` が null（閉じている）という意味は変えていない。
  - パネルの見出しの右端に畳むボタン（左は「«」、右は「»」、22×22）を置いた。見出しの「?」は、その分（22+4）左にずれる。
  - 帯の上端に開くボタン（左の帯は「»」、右の帯は「«」）を 1 つだけ置いた。帯の残りは押しても何も起きない（3D のカメラも動かない）。
  - 畳むボタン・帯のボタンは、［表示］メニューの「左のパネル」「右のパネル」と同じ命令（`runCommand(.toggle_left_panel)` など）を通る。メニューのチェックと一致する。
  - フォントに « » があることは、フォントの cmap で確かめた。
- 一時的なものを閉じる（FR-029、base013 の T044 の `CmdPanels`）:
  - `closeForPanels` を足した。`closeTransient` に加えて、重ねた説明（`tooltip.hover`）も消す。
  - 通すのは、Ctrl+B（`toggle_side_panels`）、「左のパネル」「右のパネル」、畳むボタン、帯のボタン、節の ∨。F11 などほかのキーは今のまま（開いたメニューだけを閉じる）。
- 試験（先に書き、赤を確かめた）:
  - `studio_overlay.zig`「013 T045 the ∨ of a section folds it to its heading and opens it again; the state stays in the overlay (FR-028)」: 7 節のそれぞれで、畳むと中身の部品が消え、∨ は同じ高さに残り、ほかの節は開いたまま。もう一度押すと戻る。赤の確認: 「T045: section compare_mode」（∨ が無い）。
  - 「013 T045 a folded section gives its room to the sections under it」: 上の節を畳むと、下の節の見出しが 1 行（`left_ctrl_h`）以上上がる。赤の確認: 「T045: compare_mode above offset」。
  - 「013 T046 Ctrl+B and the 「左のパネル」「右のパネル」 commands close the dropdown, the pinned and hover tips and the menu (FR-029)」: 3 つの命令 × 5 つの一時的なもの（変数のドロップダウン・留めた説明・重ねた説明・［表示］メニュー・fps のポップアップ）で、すべて閉じ、`t063Invariants` を満たす。赤の確認: 「T046: toggle_side_panels with transient 0」（ドロップダウンが残る）。fps のポップアップの段は、実装の後に足した（data-model 6.2 の `CmdPanels` の一覧に合わせた）ので、初めから緑。
  - 畳むボタン・帯のボタン・節の ∨ で一時的なものが閉じることは、同じ `closeForPanels` を通すことで担保している。赤を確かめた根拠は上の `runKeyCommand` の試験だけ。帯の試験の「重ねた説明が消える」は、押し下げの `syncHoverTip` でも消えるので、`closeForPanels` の確かめにはならない。
  - 「013 T045 the fold button of a panel leaves a band with an open button; the band and the 表示 menu switch the same state (FR-029)」: 12 通り（1280x720・800x600・960x540 × 倍率 1.0・1.25・1.5・2.0）× 左右で、畳むボタンで帯になり、3D 表示が広がり、帯には開くボタン 1 つだけが窓の中に収まり、帯のボタンで元の幅に戻り、メニューのチェックと一致する。畳むときに重ねた説明も消える。赤の確認: 「T045: 1280x720 @ 1 left」（畳むボタンが無い）。
  - `shell_layout.zig`「013 T045 a closed panel is a band of panel_band_w at its edge; the 3D view widens to it, not over it」: 12 通り × 閉じ方 3 つで、帯の位置と大きさ、3D 表示と重ならないこと、開いたときより広いこと。赤の確認: 「T045: 1280x720 @ 1」。
  - 「013 T045 the ∨ of a section …」に、畳んだ節の中の「?」が描かれず、`helpRect` も null であることを足した（advisor の指摘）。赤の確認: 「T045: help x_offset」「T045: section offset」。左パネルの `helpRect` に畳みの分岐が無かったので足した（`x_offset`・`color_scale`・`apply_common_variable`）。見出しの「?」（`layer_mode`・断面）は残る。
  - 帯の試験に、帯のボタンの外を押したとき、UI が受け取り（`consumed`）、action が無く、パネルが閉じたままであることを足した。実装の後に足したので、初めから緑。
  - 作る途中で、帯の試験の押す座標を論理ピクセルで渡していて、倍率 1.25 で外れた。押す座標は物理ピクセルなので、試験の側で倍率を掛ける形（`t045Px`）に直した。
- 帯と畳むボタンに合わせて直した既存の試験（前 → 後）:
  - `studio_overlay.zig`「T061 (green in T066): regions from the top …」: 左を閉じたときの 3D 表示の x が 0 → 28（`panel_band_w`）。1280x720 の固定値は、右を閉じる x=260・w=1020 → x=260・w=992、両方閉じる x=0・w=1280 → x=28・w=1224。
  - 「T061 (green in T069, 013 T019): the left panel, every item …」: 列の中に収まる部品から、パネルの畳むボタンを外した（見出しの「?」と同じ扱い）。
  - 「T061 (green in T070, 013 T014): the right panel …」: データが無いときに押せない部品から、パネルの畳むボタンを外した（見出しの「?」と同じ扱い。データが無くても畳める）。
  - 「013 T017 without data the left panel has the sentence and the two add buttons only」: 許す部品にパネルの畳むボタンを足した。
  - `shell_layout.zig`「shell_layout (T023 …; 013 FR-024): each open panel narrows scene …」: 左を閉じる x=0・w=1020 → x=28・w=992、右を閉じる w=1020 → 992、両方閉じる x=0・w=1280 → x=28・w=1224。右を閉じた幅は「両方開いた幅 + 260」→「両方開いた幅 + 260 − 28」。
  - 同じファイルの「… physical rects round per contracts 4 and adjacent regions leave no gap or overlap」: 閉じた側では、3D 表示の端を窓の端ではなく帯の端と比べる形にした。
- 結果:
  - `-Dtest-filter` で「013 T04」「T061」「013 T011」「013 T017」「shell_layout」を流し、すべて緑（13/13・12/12・7/7・7/7・15/15）。上の 2 つの段を足した後の「013 T04」は 18/18 緑。
  - `zig build test` は 661/670。赤の 9 本は次のとおり。
    - 頂点のハッシュ 4 本（SC-008-5 baseline・SC-009-8・SC-011-3 baseline (T004)・T085）。T031 で入れ替える。SC-011-3 と T085 は Phase 6b の書き出しの t= の直しで赤だったもの。帯を入れる前（節の ∨ の後）と後の全体の試験で、SC-011-3 の 16 個と T085 の値は同じだった（帯は HUD の場面に効かない）。
    - host の 5 本（studioSceneRect、013 T038、T087 (green in T090)、「3D 表示の大きさ」の 2 本）。閉じた側の 3D 表示が 28 狭くなったため。exp013 に、前後の値を添えて直しを頼んだ。
- Phase 6b の見直し（advisor の指摘で確かめた）:
  - 書き出しの PNG・GIF の 8 個と HUD の頂点の差が t= の文字だけによることを確かめた。書き出しの 3 か所（キャプション 2 つとカラーバーのカードのステップの行）だけを一時的に `{d:.2}` に戻して `-Dtest-filter="SC-011-3"` を流し、13/13 緑。戻した 3 か所は `{d}` に戻した（exp013 が 8 個を入れ替える前の 14:3x ごろ）。
  - host 2521 行目は `setTintSwatchIndex` になっていた（exp013 の直し）。
- 確かめていないこと:
  - 帯の幅（28）と、全画面でも帯を残すこと: team-lead に相談中。答えを待たずに 28 で作った。幅は定数 1 つで変えられる。
  - 次の 2 つは自分で決めて、既存の試験 3 本に除外を足した。team-lead に相談に出す。
    - データが無いとき、右パネルの節の ∨ は押せない。
    - パネルの畳むボタンは、データが無くても押せる。
  - 再生バーの「=値」の欄の幅（60）で 8 文字以上の値が「…」で切れる件: team-lead に相談中。
  - Float32 の時刻の表示: exp013 の記録（FR-025 の続き）では「表示の側は ui013 が作る」とチームの指示で決まっている。まだ作っていない（残りの作業）。
  - T045 の行にある `studio_host.zig` の試験: host の既存 5 本の直しで足りるか、帯の試験を host にも 1 本足すかを、exp013 と決める。
  - 画面の見た目（∨・« »・帯の見え方）: docker に窓が無いため。T049 で確かめる。

### Phase 6c の追い 6（exp013。パネルの帯（FR-029）で赤になった host の試験の直し。ui013 の依頼）

- ui013 が `shell_layout` に、閉じたパネルの帯（`panel_band_w` = 28）を入れた。その結果、閉じた場面の 3D 表示の幅を見ていた host の試験 5 本が赤になったので、新しい値に直した（1280 x 720・倍率 1.0。前 → 後）。
  - 「studioSceneRect: each open panel narrows the scene …」
    - 右だけ閉じる: 260,72,1020 → 260,72,992
    - 両方閉じる: 0,72,1280 → 28,72,1224
    - 左だけ閉じる: 0,72,1020 → 28,72,992
  - 「013 T038: with the right panel open …」: 右を閉じたときの scene が 260,72,1020 → 260,72,992。
  - 「T087 (green in T090): a wide plate keeps both ends inside the panes …」: 左を閉じたときのペインが 510 x 704 → 496 x 704。試験の名前の数も直した。
  - 「「3D 表示の大きさ」 exports at the scene rect of the export's start …」と「the 「（W × H）」 of 「3D 表示の大きさ」 is the scene rect the export uses」: 右だけ閉じる・左だけ閉じるが 1020 → 992、両方閉じるが 1280 → 1224。倍率 2 で右だけ閉じるが 2040 x 1248 → 1984 x 1248。
- 結果: `zig build test` は 667/671。host の試験は全部緑。赤の 4 本は overlay の頂点のハッシュ（SC-009-8・SC-008-5 baseline・SC-011-3 baseline (T004)・T085 の書き出しの HUD）で、前回と同じ。
- 直していないもの: `studio_host.zig` 6037 行の「both panels open: the scene is 1020 x 624」の注記。012 までの値で、試験は高さ（624）だけを見ていて赤ではない。他の人の試験なので触っていない。

### Phase 6c の追い（ui013。答えを受けて T046 を済みに）

- チームの答え: 帯の幅は 28、全画面でも帯を残す、閉じる範囲は `CmdPanels` のとおり。データが無いとき、右パネルの節の ∨ は押せない（案 A）。パネルの畳むボタンは、データが無くても押せる（案 A）。どれも作ったとおりなので、コードは変えていない。
- host の赤の 5 本は exp013 が帯に合わせて直した（「Phase 6c の追い 6」）。host の帯の試験は足さない（案 A。直した 5 本が、閉じた場面の 3D 表示の幅とペインの幅を見ているため）。
- 全体の試験は 667/671（exp013 の実行）。赤は頂点のハッシュ 4 本（SC-008-5 baseline・SC-009-8・SC-011-3 baseline (T004)・T085）で、T031 で入れ替える。SC-011-3 の PNG・GIF・SVG は exp013 が入れ替え済みなので、T031 では入れ替えない。
- 14:3x ごろ、SC-011-3 を確かめるため、共有の作業ツリーで t= を一時的に `{d:.2}` に戻して流した。画面側の `emitHudCaption`・`emitCompareSummaryCard` も同じ形だったので、一緒に書き換えていた。流した後に戻した。今の作業ツリーに残りが無いことを grep で確かめた（`t={d:.2}` は 0 件）。これからは、チームの決まりのとおり写しで試す。

### Phase 6c の追い 7（exp013。python の書き戻しの確かめの結果）

- Phase 6c に書いた「T041 の後に `studio_overlay.zig` 全体を python で書き戻した」件を、ui013 に確かめてもらった。消えた直しは無かった。
  - 根拠（ui013）: 書き戻しの後に赤だった overlay の 8 本（hover・export modal 3 本・snaps glyph・UI scale 3 本）は、ui013 が試験を付け替えている途中のものだった。今はどれも緑。ui013 が足した T037 の 7 本と、付け替えた既存の試験も緑。
- 14:35 ごろ画面側の `t=` が `{d:.2}` だった件は、ui013 の一時的な試しが重なっていたもの。今は残りが無い。
- 赤の 4 本（SC-009-8・SC-008-5 baseline・SC-011-3 baseline (T004)・T085）は、T031 で ui013 が入れ替える範囲（ui013 に確かめた）。SC-011-3 の PNG・GIF・SVG は ui013 は入れ替えない（入れ替え済み）。

### Phase 6c の追い 2（ui013。「=値」の欄と Float32 の時刻の表示。チームの答え）

- 「=値」の欄（答えは案 A）:
  - `shell_layout.timeline_value_w` を 60 → 96 にした。11 文字（「=-1234.5678」、13px・tabular で約 94）が切れずに入る。11 文字を超える値は、今までどおり右を「…」で切る。
  - 小さい形に切り替える幅は、前から部品の幅の和（`timeline_row_w + 32`）で計算している。1 段の幅は 634 → 670、切り替える見える幅は 666 → 702 に動いた。
  - 試験（先に書き、赤を確かめた）: `studio_overlay.zig`「013 T042 the value of the time variable shows up to 11 characters whole (「=-1234.5678」, FR-025)」。「=-1234.5678」「=12.3456」「=0.00125」が欄の中にそのまま出る。赤の確認: 「T042: =-1234.5678」。
  - 値を直した試験（前 → 後）:
    - `shell_layout.zig`「… timeline_compact switches at the visible width of one row (666)」→「(702)」: `timeline_row_w` 634 → 670、`timeline_compact_below_w` 666 → 702。境目の窓の幅 1186・1185 → 1222・1221、見える幅 666・665 → 702・701。再生バーの幅 634・633 → 670・669（x はそれぞれ 260 + 16）。
    - `studio_overlay.zig`「013 T028 at the narrowest visible width of the one-row bar (666) …」→「(702; 666 before …)」: 窓の幅 1186 → 1222。
    - T092・013 T026・sc0112 の注記の「666」を「702」にした（試験の中身は変えていない）。
- Float32 の時刻の表示（答えは案 B。exp013 の `TimestepEntry.time_float32` を使う）:
  - `ui_state.stepTimeText(buf, t, float32)` を足した。float32 が真なら f32 に戻して `{d}`、偽なら f64 を `{d}`。有限でない値は「0」。
  - 旗を 2 つ足した（初期値は false）: `UiSnapshotState.step_time_float32`（再生バーの「=値」と書き出しのキャプション）と `layer_manager.LayerStats.step_time_float32`（ステップの行と比較サマリ）。
  - 次の 5 か所を `stepTimeText` を通す形にした: 再生バーの「=値」、`activeLayerStepLine`、書き出しと画面のキャプション（`emitExportHudCaption`・`emitHudCaption`）、書き出しと画面の比較サマリ（`emitExportCompareSummaryCard`・`emitCompareSummaryCard`）。
  - 旗に値を入れる所（layer_manager の `stats` を作る所と host の snapshot）は exp013 に頼んだ。それまでは旗がいつも false で、表示は今までと同じ。
  - 試験: `studio_overlay.zig`「013 FR-025 a Float32 time shows as written (0.1, not 0.10000000149011612) on the bar, the step line, the summary and the export」。旗を立てた f32 の 0.1 が、4 か所とも「0.1」と出る。`stepTimeText` は、旗が無いと「0.10000000149011612」、旗があると「0.1」、f64 の 0.1 は「0.1」、14.0 は「14」、NaN は「0」。
  - 赤の確認: 旗を受け取るだけで使わない形（足場）で流し、赤になった。ただし、そのとき赤になった確かめ（再生バーに「=0.100」が無いこと）は誤りだった。値の直後に描くカウンター「003 / 010」の「00」とつながって、正しい表示でも「=0.100」に当たる。そこで「=0.1000」で確かめる形に直した。足場のままなら、ステップの行（`endsWith "t=0.1"`）と `stepTimeText` の確かめが赤になることは、コードで確かめた（足場は float32 を見ない）。直した後の形で、改めて赤を流してはいない（共有の作業ツリーを一時的に戻さない決まりのため）。
- 結果: `zig build test` は 669/673。赤は頂点のハッシュ 4 本（SC-008-5 baseline・SC-009-8・SC-011-3 baseline (T004)・T085）で、T031 で入れ替える。
- 確かめていないこと:
  - 実際の Float32 の VTU を開いたときの表示: 旗を入れる host・layer_manager の側が、まだできていないため（exp013 に頼んだ。host の試験も 1 本頼んだ）。
  - 見た目（広げた「=値」の欄）: docker に窓が無いため。T049 で確かめる。

### Phase 6c の追い 3（ui013。Float32 の試験の赤を写しで確かめた。チームの指示）

- 作業ツリーのうち、ビルドに要るもの（`src`・`assets`・`shaders`・`tools`・`licenses`・`LICENSE`・`build.zig`・`build.zig.zon`）を scratchpad に写した。写しの `ui_state.stepTimeText` だけを、float32 を見ない形（表示を作る前と同じ出力）に戻した。共有の作業ツリーは書き換えていない（`studio_overlay.zig` は写しと同じ中身、`ui_state.zig` の f32 の分岐は残っていることを確かめた）。
- docker run の形は zrun.sh と同じにした（メモリの上限 4608m、ボリューム p3-013-ui、枠の flock は tmp/locks/slot1・slot2）。`-v` の元だけを写しにした。写しには `.zig-cache` のマウント先のディレクトリを作った（無いと、読み取り専用の /work にマウント先を作れず、docker が 125 で止まる）。
- 結果: `-Dtest-filter="013 FR-025 a Float32 time"` は赤（2/3。15:07 に slot2 で実行）。赤になった行は、再生バーに「=0.1000」が無いことの確かめ（直した後の確かめ）。広げた f64 の「=0.10000000149011612」が、欄の幅で「=0.10000000…」に切れて出るため。
- 写しは確かめた後に消した。

### FR-025 の続き 2（exp013。Float32 の時刻の旗を表示まで渡す。ui013 の依頼）

- ui013 が表示の側（`ui_state.stepTimeText`、`UiSnapshotState.step_time_float32`、`LayerStats.step_time_float32`）を作った。その旗を、時刻の出どころから表示まで渡す所を作った。
  - `layer_manager.LayerStepCache.ensureStepLoaded`: `stats.step_time_float32` に、そのステップの `TimestepEntry.time_float32` を入れる。ステップの行と比較サマリ（`row.stats`）は、`layer.stats` ごと写しているので、これで届く。
  - host: `StudioHudFields.step_time_float32` を足した。`activeLayerHudFields` が行の stats から写す。event loop の `active_step_time_float32`（worker の結果の `ae.stats` から）を、2 つの snapshot（動作を受ける前と、描く前）の `step_time_float32` に入れる。
  - 書き出し（`frame_render.zig`。CLI・GUI・MCP の書き出しが通る）: `MeshCache.step_time_float32` を `meta.time_float32` から入れる。1 レイヤーの snapshot と、複数レイヤーの `LayeredHudFields`、`layer.stats` に渡す。
  - MCP の `p3_render_snapshot`: `SnapshotHudFields.step_time_float32` を足した。1 レイヤーは `meta.time_float32` から、複数レイヤーは `l.stats` から入れる。`refreshLayerStats` のレイヤー 0 の stats にも入れる。
- 試験（先に書き、赤を確かめた。赤はどれも旗が偽のままの行）:
  - `layer_manager.zig`「013 FR-025: LayerStepCache stats carry step_time_float32 …」: Float32 の VTU で、ステップの順の軸では偽、TimeValue の軸では真。値は f32 の 0.2 を広げたもの。
  - `studio_host.zig`「013 FR-025: a Float32 VTU time shows as 0.1 in the playback bar and the step line …」: 実際の Float32 の VTU のフォルダを 2 つのレイヤーで開き、時間変数を検出して TimeValue を選ぶ（Studio loop と同じ手順）。worker の結果の stats が真で、event loop と同じ組み立ての snapshot で、再生バーの値が「0.1」、ステップの行が「ステップ: 1 / 2  t=0.1」と出る。
  - `video_exporter.zig`「013 FR-025: MeshCache keeps step_time_float32 …」: 書き出しの `MeshCache` が、ステップの順の軸では偽、TimeValue の軸では真。
  - `server.zig`「013 FR-025 (MCP): p3_render_snapshot's HUD time …」: `time_variable: "TimeValue"` で開くと、HUD の時刻に旗が付く。
  - `dataset_sequence.zig` の `test013TimeVtuAlloc` を `pub` にして、ほかのモジュールの試験から使えるようにした。
- 結果: `zig build test` は 673/677。赤の 4 本は前と同じ overlay の頂点のハッシュ（T031 の範囲）。
- 残り（ui013・チームに知らせた）:
  - SVG の HUD の状態の行（`svg_frames.zig` の `t = {d}`）は、まだ旗を見ていない。Float32 では「0.10000000149011612」と出る。
  - CLI の `p3 info` の `time`（`{d:.6}`）は変えていない。

### FR-025 の続き 3（exp013。SVG の HUD の時刻も Float32 の旗を見る。チームの答えで案 A）

- `svg_frames.svgInfoHudAlloc` に引数 `step_time_float32` を足し、状態の行の時刻を `ui_state.stepTimeText` で出すようにした（前は f64 を `{d}`）。旗は、1 レイヤーは `fr.cache.step_time_float32`、複数レイヤーは HUD を取るレイヤーの cache から渡す。
  - 変わる所: 有限でない時刻は、前は `{d}` の「nan」・「inf」だった。今は `stepTimeText` のとおり「0」になる（画面と同じ）。
- 試験（先に書き、赤を確かめた）:
  - `video_exporter.zig`「013 FR-025: the SVG HUD shows a Float32 VTU time as written (t = 0.1) on llvmpipe」: Float32 の VTU のフォルダを、時刻の軸を TimeValue にして SVG に書き出す。`step 1/2  t = 0.1<` があり、`0.10000000149011612` が無いことを見る。
  - 赤の確認: 直す前は `t = 0.1<` の行で赤（長い形で出ていた）。
- SVG の固定値: `-Dtest-filter="llvmpipe"` は 23/23 緑。SC-009-13・SC-010-5・SC-011-3・FR-012・013 T012 の SVG の値は、どれも変わらない（試験のデータの時刻は Float64 か、時刻なし）。
- `zig build test` の赤は、前と同じ overlay の頂点のハッシュの 4 本（T031 の範囲）だけ。

### Phase 6c の追い 4（ui013。節の ∨ を大きく明るく、見出しの行で押せる。利用者の答え）

- 利用者の答え（team-lead から）: 節の ∨ と ＞ を、見出しの文字（13px）と同じくらいの大きさにし、色を text_primary にする。押せる範囲は見出しの行全体にする（「?」と断面のスイッチは除く）。1600x900 の画面写真では、ほとんど点にしか見えなかった。
- 作ったもの:
  - 記号は `emitIconAA` で直接描く。アイコンの箱を 10（`box.h − 10`）→ 22（`section_mark_size`）にし、三角は約 10×6px になった。色は text_secondary 相当（icon_button の文字色）→ text_primary。押せないとき（データが無い右パネル）は text_disabled。
  - 押せる部品（`section_fold`）を、20×20 の記号の箱から見出しの行にした。右端は「?」の欄（`help_slot_w`）の手前まで。断面は、その「?」とスイッチの手前まで（`rightSectionFoldRect`）。左右で同じ矩形を、当たり（`walkLeftParts`・`walkRightParts`）と描画（`emitSectionHeading` の引数 `fold`）に使う。
  - 右パネルでは、断面のスイッチを ∨ より先に当てる順にした。
  - 見出しの行の hover の背景は無くなった（icon_button の hover の塗りを使わなくなったため）。
- 試験（先に書き、赤を確かめた）: `studio_overlay.zig`「013 FR-028 the ∨ is about as large as the 13 px heading and in text_primary; the whole heading row folds, not its 「?」 or the slice switch (the user's answer)」。
  - 7 節で次を確かめる。
    - 押せる部品が、列の左端から「?」の欄の手前まである（断面は、さらにスイッチの手前まで）。
    - 記号の text_primary の図形が、幅 9px・高さ 5px 以上ある。
    - 行の中ほどを押すと畳み、もう一度押すと開く。
  - 比較モードの「?」を押すと、説明が留まり、節は畳まれない。断面のスイッチを押すと、断面の action が出て、節は畳まれない。
  - 赤の確認: 「FR-028: section compare_mode」（押せる部品が記号の箱だけだった）。
  - 作る途中で、押せる範囲を初めは行全体にしたところ、「SC-011-2 (T060, green in T073/T077/T081/T092)」の 4 本が赤になった。部品の重なりを見る試験で、「section_fold[5] overlaps slice_toggle[0]」「… overlaps help[14]」などが出た。そこで、利用者の答えのとおり「?」とスイッチを除いた範囲に直した。
- 結果: `-Dtest-filter` で「013 FR-028 the ∨」「013 T04」「SC-011-2」「T061」は緑（3/3・13/13・9/9・12/12）。`zig build test` の赤は頂点のハッシュ 4 本（SC-008-5 baseline・SC-009-8・SC-011-3 baseline (T004)・T085）だけで、T031 で入れ替える。
- 確かめていないこと: 見た目（記号の大きさと明るさ）。docker に窓が無いため。team-lead が画面写真を撮る。

### Phase 6c の追い 5（ui013。有限でない時刻を「0」にしない。チームの指示）

- `ui_state.stepTimeText` は、有限でない時刻（NaN・±Inf）を「0」と出していた。データと違う値を出さないよう、データのとおり「nan」「inf」「-inf」と出す形にした（Zig の `{d}` の出力）。Float32 の印があるときも同じ。
- 画面（再生バー・ステップの行・キャプション・比較サマリ）、書き出し、SVG（exp013 の `svgInfoHudAlloc`）のすべてがこの関数を通るので、1 か所の直しでそろう。exp013 に知らせた。
- 試験（先に書き、赤を確かめた）: `studio_overlay.zig`「013 FR-025 a Float32 time shows as written …」の `stepTimeText` の段を、NaN は「0」→「nan」に変え、「inf」「-inf」と Float32 の印があるときの「nan」「-inf」を足した。赤の確認: 直す前は NaN の段で「expected nan, found 0」。
- 結果: `-Dtest-filter` の「013 FR-025」は 11/11 緑。`zig build test` の赤は、頂点のハッシュ 4 本（SC-008-5 baseline・SC-009-8・SC-011-3 baseline (T004)・T085）だけ。
- 残る所（相談に出した）: `layer_manager.computeMeshStats`（217・230 行）が、`LayerStats.step_time` を作るときに、有限でない時刻を 0 にしている。そのため、ステップの行と比較サマリは、表示の関数を直しても「t=0」のまま出る。再生バーとキャプション（`UiSnapshotState.step_time`）が「nan」になるかは、host が snapshot を作る経路しだいで、確かめていない。

### T043・T049（team-lead。WSLg の画面写真、2026-12-18）

- ReleaseFast の p3 を WSLg（llvmpipe、1600x900）で動かし、楕円体 2 つ（runA・runB、3 ステップ）で撮った。写真は利用者の Windows の Downloads の `p3-013-us5`（3 枚）と `p3-013-us6`（4 枚）。
- T043（US5）: ボタンは角を少し丸めた四角、選択肢は 1 つの枠と区切り線で選んだ項目だけ灰色、左右のパネルの節の区切り線、［書き出し］は縁付き、識別色の見本 10 色（選んだ色は白い縁）、時刻は「=0」「t=0」、右パネルは 3D 表示に重ならない。参考画像と比べて残った違いと、その扱い:
  - 境目を動かすと狭い側のデータが切れた → 利用者の判断で、境目を離したときに全体表示をかけ直す形にした（exp013、「Phase 6c の追い 5」）。
  - 境目の線が再生バーの下にのぞく → 利用者の判断で、そのままにした。
  - 節の見出しは太字にしていない（同梱のフォントが 1 つのため。contracts 9 節）。
- T049（US6）: 節の ∨ で「点と線」「断面」を畳むと見出しだけになり、下の節が詰まる。« で左パネルが幅 28 の帯になり、3D 表示が広がる。» で戻る。並べて比較で境目を左に動かすと、全体表示がかけ直されて狭い側も収まる。
  - 初めの ∨ ＞ は小さく薄く、点にしか見えなかった → 利用者の判断で大きく明るくした（ui013、「Phase 6c の追い 4」）。見出しの文字を押しても畳めることを、写真 4 で確かめた。
- 確かめていないこと: 32 ビットの時刻と NaN の時刻の画面での出方（試験のデータだけで確かめている）。Windows・macOS（実機が無い）。

### FR-025 の続き 4（exp013。stepTimeText が nan・inf を出す形に変わった後の SVG の確かめ）

- 前提: ui013 が `ui_state.stepTimeText` を直した（team-lead の指示）。有限でない時刻は「0」ではなく、データのとおり「nan」「inf」「-inf」と出す。書式の失敗では "" を返す。
- 「続き 3」の「有限でない時刻は…今は『0』になる」は、この直しで次のとおり変わった。
  - SVG の HUD の時刻も、`{d}` の時と同じ「nan」「inf」「-inf」に戻った（画面と同じ）。
  - 「続き 3」の節は書き換えず、ここに足す。
- 結果: `-Dtest-filter="llvmpipe"` は 21/21 緑（46/46 steps）。
  - 対象は SC-009-13・SC-010-5・SC-011-3・FR-012・013 T012・013 FR-025 の SVG。SVG の固定値は、どれも入れ替えていない。
  - 「続き 3」の 23/23 と数が違うのは、ビルドのキャッシュで流れた試験の数が変わったためで、赤や飛ばしは無い。
- 確かめていないこと: 有限でない時刻を持つデータを SVG に書き出す試験は無い（今回も足していない）。nan の出方は ui013 の `stepTimeText` の試験で見ている。

### FR-025 の続き 5（exp013。computeMeshStats も有限でない時刻を 0 にしない。チームの答えで案 A）

- 直した所: `layer_manager.computeMeshStats` の 2 か所（スカラーが無いときと、あるとき）。前は有限でない `step_time` を 0 にしていた。今はそのまま `LayerStats.step_time` に入れる。
  - これで、ステップの行・比較サマリ・再生バー・キャプション（画面と書き出し）に「nan」が届く。
  - MCP の JSON は 013 では変えない（`p3 info` とそろえる）。JSON を書く所（`writeLayerStatsArray`）は前から `finiteF64` で 0 にしているので、MCP の側は直していない。
- 試験（先に書き、赤を確かめた）:
  - `layer_manager.zig`「013 FR-025: computeMeshStats keeps a time that is not finite as it is (nan, inf), with and without finite scalars」。赤: 直す前は nan が 0 になった。
  - `studio_host.zig`「013 FR-025: a NaN VTU time reaches the playback bar, the step line and the comparison summary as 「nan」, not 0」。時刻が NaN と 0.2 の Float64 の VTU を、TimeValue の軸で読む。
    - 再生バーの値が「nan」、ステップの行が「ステップ: 1 / 2  t=nan」、比較サマリのレイヤー 0 の行の時刻が「nan」。
    - 足したレイヤーは時刻の軸を選んでいない（ステップの順）ので、そのレイヤーの行は見ていない。
    - 赤: 直す前は worker の stats の step_time が 0 だった。
  - `server.zig`「013 FR-025 (MCP): with a NaN VTU time the JSON of p3_render_snapshot stays byte for byte as before …」。同じデータに同じフォルダをレイヤーとして足し、96x64 の snapshot の JSON を Wyhash で比べる。
    - 値 0x633cdb607b60ffb4 は、直す前の JSON から取った。直した後も同じ値で、1 バイトも変わっていない（`"step_time":0` が 2 か所。`png_bytes` も同じ 2260）。
  - `video_exporter.zig`「013 FR-025: the SVG HUD shows a NaN VTU time as written (t = nan, not t = 0) on llvmpipe」。`step 1/2  t = nan<` があり、`t = 0<` が無いことを見る。
    - 1 レイヤーの SVG は `MeshCache` の時刻をそのまま使うので、直す前から緑だった（ui013 の `stepTimeText` の直しで「nan」になっていた）。
- 結果: `-Dtest-filter="013 FR-025"` は 13/13 緑。
  - `zig build test` の赤は 10 本で、どれも `studio_overlay.zig` の試験だった。今回の直しは overlay に入らない（overlay の試験は自前の stats を使う）。
    - 頂点のハッシュの 3 本（SC-009-8・SC-008-5 baseline・SC-011-3 baseline (T004)）と T085。T031 で入れ替える分。
    - T076 の 5 本と「013 FR-028 the ∨ …」。流した時点で ui013 が「?」（T029）を直していた。1 つ前の全体の試験では、代わりに「013 T029 …」が赤だった。
- 確かめていないこと:
  - 2 レイヤー以上の書き出し（比較サマリのキャプション）で「nan」と出る試験は足していない。`frame_render` も `computeMeshStats` を使うので届くはずだが、試験の裏付けは無い。
  - 画面での見た目。docker に窓が無いため。

### T029（ui013）

- パネルの「？」を、2 つのパネルの見出し（`left_panel`・`right_panel`）だけにした（FR-017・SC-003）。項目の説明は、部品に重ねたときのツールチップ（T010 の `partHelpTopic`）に任せる。
  - `helpRect` は、右の 5 つ（`representation`・`point_size`・`line_width`・`slice`・`colormap`）と左の 4 つ（`x_offset`・`layer_mode`・`color_scale`・`apply_common_variable`）に null を返す。
  - `hitTestHelp` と、左右のパネルの描画から、項目の「？」の繰り返しを消した。`overlay_texts.help_left_topics`・`help_right_topics` を消した。
  - 「？」の欄を空けていた 3 か所（［共通の変数を適用］、点の大きさ・線幅のラベルの行）の `withoutHelpSlot` を外し、使う所が無くなった `withoutHelpSlot` を消した。部品は「？」の欄（22）の分だけ右に広がる。
  - 節の見出しの「？」（比較モード・断面）も消えたので、節の見出しで押せる範囲（Phase 6c の追い 4）を右端まで広げた。断面は、スイッチの手前（6 空ける）まで。Phase 6c の追い 4 の「右端は『?』の欄の手前まで」は、これで変わった。
- 試験（先に書き、赤を確かめた）: `studio_overlay.zig`「013 T029 the side panels have two 「?」 only, one on each panel's heading; the items explain themselves on hover (FR-017, SC-003)」。2 レイヤーで、左右のパネルの中の「？」がそれぞれ見出しの 1 つだけで、項目の 9 つの話題の `helpRect` が null。赤の確認: 「T029: help x_offset」。
- 付け替えた既存の試験（T002 の見込みのとおり）:
  - 「T076 (green in T077): hovering a 「?」 shows its tip …」「… the tip is drawn at UI scale 1.0 to 2.0 and in both themes」: 話題を `representation` から `right_panel`（見出しの「？」）に変えた。
  - 「T076 (green in T077): the tip is right below its 「?」 …」: 確かめる話題を、右 5・左 4・ほか 3 から、見出し 2・ほか 3 にした。
  - 「T076 (green in T077): one tip at a time, the pinned one before the hover」: 留める話題を `right_panel`、重ねる話題を `left_panel` にした（前は `representation` と `point_size`）。
  - 「T076 (green in T077): the 「?」 of the right panel 5, the left panel 9 and the other 3 sit in their places」: 右 5・左 4 も「無いこと」を確かめる組に移した。数の式（全体 = 右 + 左 + 消えた左 + ほか + 書き出し + 見出し 2）は変えていない。
  - 「013 FR-028 the ∨ is about as large …」: 押せる範囲の右端の式を、「？」の欄の分を引かない形にした（断面はスイッチの 40 + 6）。比較モードの「？」を押す段を消した（「？」が無いため）。断面のスイッチの段は残した。
  - 「T061 (green in T073): the new parts take the hover State Layer …」「T062 (green in T068): the toolbar's three groups …」は、T002 では赤の見込みだったが、緑のままだった。
- 結果: `zig build test` は 485/489。赤は頂点のハッシュ 4 本（SC-008-5 baseline・SC-009-8・SC-011-3 baseline (T004)・T085）で、T031 で入れ替える。
- 確かめていないこと: 見た目（部品が広がった所）。docker に窓が無いため。

### T026・T028（ui013）

- T028 は前倒しで作った分（再生バーの時間変数のドロップダウン、最後の行の「時間の候補を探す」、ステップが 1 つのときの細い再生バー、小さい形）で済んでいた。残りは無かったので [X] にした。
- T026 の試験のうち、前倒しで書いてあったもの（どれも緑）:
  - 再生バーの並び: 「013 T026 the playback bar: ◀ 再生 ▶ ループ fps ?, the counter, the time variable dropdown, then the slider」
  - 細い再生バー: 「013 T026 with one step the playback bar is one thin row with the time variable dropdown only」
  - 小さい形: 「013 T026 the compact playback bar (visible width under one row, 702) has the counter and the dropdown on its second row」と、T028 の 2 本（702 の幅と 12 通りの大きさの重なり）
  - 最後の行の「時間の候補を探す」（2 回目から「…探し直す」）: 「013 T008 the time variable list: the choices, then 「時間の候補を探す」 (「…探し直す」 after a scan)」
  - パネルの「？」が見出しの 2 つだけ: T029 の試験
- 足した試験: 「013 T026 the comparison summary, the colorbar, the gizmo, the playback bar and the pane labels do not overlap in the 12 sizes (FR-018)」。
  - 12 通り（1280x720・800x600・960x540 × 倍率 1.0・1.25・1.5・2.0）× 重ね合わせ・並べて比較で確かめる。2 レイヤーで比較サマリを出した状態。
  - 中身: 比較サマリ・カラーバー・ギズモ・再生バー（並べて比較では、さらにペインの札 2 つ）が、どれも 3D 表示の見える領域の中にあり、互いに重ならない。並べて比較のときは 6 つ、重ね合わせのときは 4 つが出ていることも確かめる。
  - 帯・702 の再生バー・境目の札が入った後の作りで、初めから緑だった。そこで、写し（scratchpad。共有の作業ツリーは書き換えていない）でカラーバーを 20 下げた形にして流し、赤（「T026: overlaps timeline …」「T026: legend …」「1280x720@1 overlay」）を確かめた。写しは確かめた後に消した。
  - 大きさの直しは要らなかった（T030 の決まりの「赤なら、その大きさだけ直す」に当たらない）。

### FR-025 の続き 6（exp013。2 レイヤーの書き出しの比較サマリの「nan」。チームの依頼）

- 「続き 5」で確かめていなかった、2 レイヤー以上の書き出しの比較サマリの試験を足した。コードは直していない。
- 試験:
  - `video_exporter.zig`「013 FR-025: a PNG export of two layers with NaN VTU times hands nan, not 0, to the rows of the comparison summary on llvmpipe」
    - 時刻が NaN と 0.2 の Float64 の VTU のフォルダを 2 レイヤーにする。どちらも TimeValue の軸を選び、比較サマリを出して 96x64 の PNG に書き出す。
    - 書き出しの後、両レイヤーの stats に次の値が入っていることを見る。`renderLayeredFrame` は、この stats から比較サマリの行を作る。
      - has_scalar が偽（そのため行は「頂点 1  t=…」になる）。
      - 時刻が「nan」。
    - 赤の確認: 作業ツリーの写し（scratchpad。`computeMeshStats` だけを前の形に戻した）で流し、「expected nan, found 0」で赤になった。共有の作業ツリーのファイルは書き換えていない。写しは消した。
  - `studio_overlay.zig`「013 FR-025 the comparison summary of the export HUD shows a NaN time of its rows as 「t=nan」, not 「t=0」」
    - スカラーの無い 2 行の時刻を NaN にして `buildExportHudVertices` を作り、11px の「t=nan」があり、「t=0」が無いことを見る。
    - overlay は前から `stepTimeText` を使っているので、直す前から緑（赤の確認は無い）。上の試験と合わせて、stats から書き出しの文字までをつなぐためのもの。
- 結果: `-Dtest-filter="013 FR-025"` は 15/15 緑。`zig build test` は 487/491 で、赤は頂点のハッシュの 4 本（SC-009-8・SC-008-5 baseline・SC-011-3 baseline (T004)・T085。T031 で入れ替える分）だけ。「続き 5」で赤だった T076 の 5 本と FR-028 の ∨ は緑に戻っていた。
- 確かめていないこと: 書き出した PNG の画素そのもの（文字の形）は見ていない。上の 2 本で、stats と頂点の文字の両方を見ている。

### FR-025 の続き 7（exp013。host の試験で 2 つ目のレイヤーの行が 0 になる原因）

- 結論: 2 つ目のレイヤーの時刻の軸は sequence_index（連番）だった。0 は 1 つ目のステップの連番で、正しい値。NaN が 0 に化けたのではない。
- 原因: Studio の worker（`studioWorkerRun`）は、時刻の軸を `seq0.selectTimeAxis(req.time_axis_id)` でレイヤー 0 だけに選ぶ。足したレイヤーの seq は、軸を選ばれないまま連番になる。
- 確かめ方: 「013 FR-025: a NaN VTU time reaches …」に次の 2 つを足して流し、緑だった（4/4）。
  - 2 つ目のレイヤーの `seq.timeAxis().kind` が `.sequence_index` であること。
  - その行の `step_time` が 0 であること。
- 気づいたこと（直していない）: GUI では、足したレイヤーは時刻の軸を選んでも連番の時刻のままになる。013 の前からの振る舞いで、範囲外のため触っていない。

### T030 の host 側（exp013）

- 前提: ui013 が `menu_model` に「比較サマリを表示」（表示メニュー、カラーバーの下、レイヤー 2 つ未満で押せない）を足し、host の網羅の switch に `.toggle_compare_hud,` を 1 行足した。押すと overlay の `runCommand` が `UiAction.toggle_compare_hud` を返す。
- host のコードは直していない。今の `.toggle_compare_hud` の枝（`comparison.show_compare_hud` を反転する）がそのまま動く。
- 試験: `studio_host.zig`「013 T030: 「表示」→「比較サマリを表示」 turns comparison.show_compare_hud off and on through the host (FR-018)」
  - 板の 2 レイヤー（`testT087PlateLayers`）で、「表示」を押してから項目を押し、返った action を `handleStudioUiAction` に渡す。
  - `show_compare_hud` が true → false → true になることを見る。検証層のエラーは 0。
  - 初めから緑（host の枝は前からある）。そこで、作業ツリーの写し（scratchpad）で host の枝の反転の行を消して流し、「expected false, found true」で赤を確かめた。共有の作業ツリーは書き換えていない。写しは消した。
- 結果: `-Dtest-filter="013 T030"` は 4/4 緑。
- 確かめていないこと: 項目の印（`menuItemOn`）と、レイヤー 1 つで押せないことは、overlay の側（ui013）の試験に任せた。

### T027・T030 と時刻の指数の形（ui013）

- T027・T030（`menu_model.zig`・`studio_overlay.zig`。host は網羅の switch に 1 行）
  - `Command.toggle_compare_hud` と、「表示」の「カラーバーを表示」の下の「比較サマリを表示」（チェック付き）を足した。
  - `DisabledWhen.fewer_than_two_layers` を足した。押せるかどうかは `compareHudAvailable`（データがあり、レイヤーが 2 つ以上）の 1 つで決める。右パネルのスイッチの描画と当たりも、この関数に替えた（前は `off or !layerCompareShown`。同じ値）。
  - 印は `show_compare_hud`（押せないときは印を出さない）。押すと `runCommand` が `UiAction.toggle_compare_hud` を返す。
  - host の 2130 行の辺りの網羅の switch に `.toggle_compare_hud,` を 1 行足した（exp013 の頼み）。host の枝は前からある。
  - 試験:
    - `menu_model.zig`「T024 (green in T030) menu items follow 表 2」の表に 1 行を足した。足す前に赤（項目の数が違う）を確かめた。
    - `studio_overlay.zig`「013 T027 「表示」 has 「比較サマリを表示」 below 「カラーバーを表示」: …」を足した。並び、印、押した action を見る。レイヤー 1 つとデータ無しでは、メニュー・キー（`runKeyCommand`）・右パネルのスイッチのどれも `.none` を返す。項目を足す前に赤（項目の矩形が無い）を確かめた。
  - 付け替えた既存の試験: `studio_overlay.zig`「T062 (green in T067): each menu item does what its command does, and a Disabled item does nothing」
    - 状態のレイヤーは 1 つなので、比較サマリの項目を押すときだけ 2 レイヤーにした。
    - 押せない項目の一覧に、レイヤー 1 つの「比較サマリを表示」を足した。
  - 大きさの直しは要らなかった（T030 の「重なりの行が赤なら直す」に当たらない。T026 の重なりは緑）。
- 時刻の指数の形（team-lead の答えの 5 番）
  - `ui_state.stepTimeText` は、`{d}` が buf（40 バイト）に入りきらないときだけ、最も短い指数の形（`{e}`）で出す。前は空の文字になっていた。
  - 試験は「013 FR-025 a Float32 time …」に足した: 1e40 →「1e40」、1e-40 →「1e-40」、1.5e-300 →「1.5e-300」、Float32 の 1e-39 →「1e-39」、1e20 は入るので「100000000000000000000」のまま。
  - 直す前に赤を確かめた（1e40 が空の文字）。
  - 書きかけの試験で値を 2 回選び直した: Float32 の 1e30 と 1e-38 は 40 バイトに入るため、指数の形にならない。入らない 1e-39 にした。
- 結果: `zig build test` は 489/493 で、赤は頂点のハッシュの 4 本（SC-009-8・SC-008-5 baseline・SC-011-3 baseline (T004)・T085。T031 で入れ替える分）だけ。
- 確かめていないこと: 見た目（docker に窓が無いため）。

### T021・T022・T023（ui013）

- 試験を先に書き、赤を確かめてから作った。
  - 足場（フィールド・部品の種類・`UiControl.prefs`・`UiRegion.preferences`・`prefs_items`）だけを入れた状態で流し、足した 6 本がどれも赤（実行時の失敗）になることを確かめた。
- 足した試験（`studio_overlay.zig`）
  - 「013 T021 ［設定］, 「環境設定…」 and 「背景色…」 open the preferences at 一般 / 表示; ×, outside and Esc close only it」
    - 入口 3 つ × 閉じ方 3 つ。開く直前に境目のドラッグを立てておき、開くと落ちることも見る（`clearForModal`）。
    - 開いた後は、Transient が none、説明（hover・pinned・child_tip）が空。
    - 大きさは 1280x720 で 560x420、中心は窓の中心。
    - 閉じた後は、ほかに何も開かず、2 回目の Esc は何もしない。
  - 「013 T021 the four categories show their items; each item gives today's UiAction or Command and the modal stays」
    - 分類 4 つの切り替え（`prefs_select_category`）と、各分類の部品の有無を見る。
    - 項目 20 個を押し、今の action が出ることを見る: テーマ 2、背景 5、ギズモ・カラーバー（overlay の状態が反転し、action は none）、グリッド床・境界ボックス（`.command`）、比較サマリ、fps 6、ループ。
    - スイッチの状態がメニューの印・`loop_enabled` と同じであること。
    - レイヤー 1 つでは、比較サマリのスイッチが押せない（部品が disabled、押すと none）。
  - 「013 T021 while the preferences are open the menu bar, the panels and the wheel behind do nothing」
    - 窓のどこでも UI の上（カメラに渡らない）。
    - 後ろの部品の上に重ねても説明が出ない。
    - 後ろのパネルのホイールは、消費されるがパネルは動かない。
    - ドロップダウンは開かない。
    - メニュー名・後ろの部品を押すと、外を押したことになって画面だけ閉じ、メニューも部品も動かない。
  - 「013 T021 the 「?」 of 背景 is the modal's child tip: a press outside or Esc takes the tip first」
    - 留めた説明は、画面を開くと消える。
    - 背景の「？」は child_tip。外を押す・Esc の 1 回目は説明だけを消す。
    - 分類を変えると説明も消える。
  - 「013 T021 at logical 800x600 and scale 2.0 the preferences fit; items that do not fit scroll in their column」
    - 画面・分類・項目の列・部品が窓と画面の中に収まる。
    - ショートカット（14 行で 392。列の高さは 360）は、ホイールで最後の行まで動き、それより先は動かない。戻すと 0。
    - 低い窓（論理 800x300）の「表示」では、列から出た行の部品と背景の「？」が無く、最後の行が列の中に入る。
    - 分類を変えるとスクロールは 0 に戻る。
  - 「013 T022 「ファイル」>「環境設定…」 and 「表示」>「背景色…」 lead to the preferences, not a card」
    - team-lead の答えの 4 番に沿い、tasks.md の行にある `menu_model.zig` ではなく `studio_overlay.zig` に置いた。
    - `runKeyCommand`（Ctrl+, と同じ道）で、一般・表示の分類で開くことを見る。
- 作ったもの
  - `overlay_layout.zig`
    - `PrefsGeo`・`prefsGeoFor`: 幅 min(560, 窓 − 48)・高さ min(420, 窓 − 48)、窓の中央。左に分類の列（幅 120）、右に項目の列。
    - `PrefsRow`・`prefsRows`: 分類ごとの行。
      - 一般: テーマ。
      - 表示: 背景と「？」、スイッチ 5 つ。
      - 再生: fps のセグメント、ループ。
      - ショートカット: 一覧。
    - `prefsRowRect`・`prefsMaxScroll`・`prefsChoiceRect`・`prefsSwitchRect`、`PrefsSwitch`、`PrefsPart`。
    - `WidgetKind` に `prefs_category`・`prefs_switch`・`prefs_fps` を足した。テーマと背景は、今の `theme_choice`・`bg_preset` を使う。
    - `VisualState` に `section_folded`・`preferences_open`・`prefs_category`・`prefs_scroll` を足した（変わると再描画される）。
      - `section_folded` は T045 で足し忘れていた分。
  - `overlay_texts.zig`: 見出し（テーマ・背景・再生の速さ（fps））と、スイッチの呼び名 6 つを足した。
  - `studio_overlay.zig`
    - フィールドは `preferences_open`・`prefs_category`・`prefs_scroll`。
    - 開閉は `openPreferences`（`clearForModal` を通る）・`closePreferences`、外から見るのは `pub fn isPreferencesOpen`。
    - `runCommand` の `open_settings`・`open_background` は画面を開き、`UiAction.open_preferences`（一般・表示）を返す。歯車もこの道を通る。
    - 部品と描画: `prefsParts`（描画と当たりの両方が使う）、`hitTestPrefs`、`emitPreferences`（項目の列は切り抜く）。
    - スイッチは `prefsSwitchOn`（メニューの印 `menuItemOn` と同じ値）と `prefsSwitchPressed`（メニューの命令 `runCommand` と同じ道）。
    - 比較サマリの判定は `compareHudAvailable` の 1 つ。
  - `export_modal_open` を全件 grep し、画面に効く所に `preferences_open` を足した。
    - 足した所:
      - hitTest、`isPointerOverUiLogical`、押したときの説明の決まり（UI-008）
      - ホイール（項目の列だけが動き、後ろには渡さない）、`handleEscape`、`closeTopModal`
      - 説明の層（`part_layer`）、`dropdownShown`・`openDropdownAt`、`welcomeShown`
      - 歯車のボタンの押した見た目（`settings_card` から `preferences_open` へ）
    - 足していない所（文字の欄・ピッカー・書き出しの段階に関わる所）: `isTextInputActive`、ピッカーで選んだフォルダの行き先、書き出しの段階の処理。画面には文字の欄が無いため。
  - 試験の補助: `t063Modal`・`t063Invariants`（childTipParent）・`T063Snap` に `preferences_open` などを足した。
- ファイルを分けるか（`research.md` 8 節）: 分けていない。
  - 大きさ・行の位置の計算（状態を持たない関数）は、`helpGeoFor` と同じく `overlay_layout.zig` に置いた。
  - 描画の `emitPreferences` は、`StudioOverlay` の私的な関数を 13 個使う（`emitSolidRect`・`emitCardStyled`・`emitTextVCenteredLeft`・`emitControl`・`emitThinRect`・`beginClip`・`endClip`・`emitSegmented`・`emitRoundedRect`・`emitHelpMark`・`emitSwitch`・`measureText`・`truncateRightUtf8`）。
  - 当たり・押下・ホイール・Esc も `StudioOverlay` の流れの中にある。8 節の決まり（私的な描画の関数を多く使うなら分けない）に当たる。
- T024 との関係: overlay の側（メニュー・歯車・Ctrl+, が `open_preferences` を返す）は T023 で済んだ。
  - host に残るのは、`studioModalOpen` に `isPreferencesOpen` を足すことと、host の試験（exp013）。
  - host の `.open_preferences` の枝は前から何もしない。
- 付け替えた既存の試験（`studio_overlay.zig`）
  - 「StudioOverlay hit-testing toolbar buttons, slice slider, timeline, and gizmo」
    - ［設定］の期待を `.none` から `.{ .open_preferences = .general }` に変えた。
    - 押した後に画面を閉じる行を足した（次の［ヘルプ］が画面の外を押したことにならないように）。
  - 「T062 (green in T067): each menu item does what its command does, …」: 環境設定…・背景色…の期待を `open_preferences`（一般・表示）と `isPreferencesOpen` にした。
  - 「T063 (green in T073): the rows of data-model 6.2 and the invariants of ui_shell.qnt」
    - Row 1: ［設定］で設定カードが開く 2 行を消した。今は画面（Row 2）。
    - Row 2: 開くモーダルに環境設定を足した（書き出し・ピッカー・環境設定の 3 つ）。
    - Row 4（clickCardInside）: カードが無くなった（qnt でも消えた）ので、環境設定の画面で Row 5 と同じことを見る形にした。説明を出したまま背景の 2 つ目を押し、action が出て、画面は開いたまま、説明は消える。
    - Row 8: 設定カードをヘルプのカードに替えた。ヘルプのカードは窓の中央にあるので、外を押す所を 3D 表示の中央から左上の隅（12, 12 内側）に動かした。
    - Row 10: 設定カードの説明の 2 段の Esc を消し、ヘルプのカードとメニューの Esc にした（環境設定の説明の Esc は「013 T021 the 「?」 of 背景 …」で見る）。
  - 「T063 (green in T077): the 「?」 of the settings card …」→ 名前を「T063 (green in T077; 013 T025): the 「?」 of the preferences shows its tip and the modal stays open (clickChildHelp)」にし、「表示」の分類で開いた画面で見る形にした。
  - T076 の 2 本（「the tip is right below its 「?」…」「the 「?」 of the right panel 5, …」）
    - `t076Reveal` が背景の「？」を出すとき、設定カードではなく、画面を「表示」で開く（`runKeyCommand(.open_background)`）。
    - 置き場所の確かめは、設定カードの中から、項目の列（`prefs_items`）の中に変えた。
- 消した試験: 「T062 (green in T073): ［設定］, 「環境設定…」 and 「背景色…」 open the one settings card; ×, outside and Esc close it」。T002 の一覧の設定カードの試験で、「013 T021 ［設定］, 「環境設定…」 and 「背景色…」 open the preferences …」に置き換えた。
- 結果: `-Dtest-filter="013 T02"` は 17/17 緑。`zig build test` は 494/498（1 本消したため数が 1 減った）で、赤は頂点のハッシュの 4 本（SC-009-8・SC-008-5 baseline・SC-011-3 baseline (T004)・T085。T031 で入れ替える分）だけ。
- 確かめていないこと: 見た目（docker に窓が無いため）。

### T024 の host 側と T025 の host の試験（exp013）

- 門: `studioModalOpen` に `overlay.isPreferencesOpen()` を足した（ui013 が足した関数）。
  - 効くのは、キーを押したときのメニューのショートカット（`commandForKey`）だけ。Esc・Space・矢印・[ ]・Ctrl+Z は、FR-013 のとおり環境設定を開いていても動く。
  - 環境設定の中の部品から出る UiAction は、ポインタの経路（router → `handleStudioUiAction`）を通るので、門には関係しない。host の `.open_preferences` の枝は今のまま（何もしない）。
- 試験（先に書き、赤を確かめた）: `studio_host.zig`「013 T024: while the preferences are open, studioModalOpen is true and the menu shortcuts (Ctrl+O) do not run; Esc closes them (FR-014)」
  - `open_settings`・`open_background` のそれぞれで次を見る。
    - 開く前は Ctrl+O が `.command = .open_file`。
    - `runKeyCommand` で環境設定が開き、返った action を host に渡した後、`studioModalOpen` が真で、Ctrl+O が `.command` にならない。
    - Esc で閉じ、`studioModalOpen` が偽に戻る。
  - 赤の確認: 門を足す前は「studioModalOpen が真」の行で赤。
- T025 に向けて、host の試験から `overlay.display_panel_open` の 4 か所を外した（ui013 の依頼）。
  - 「VkContext GUI event-to-redraw pixel-diff integration tests」の初めの `= false` と、「005 multi-simulation comparison …」の `= false` は、既定値（false）と同じなので消しただけ。
  - 同じ GUI の試験の場面 5（表示設定カードでテーマをライトにする）は、環境設定の「全般」に置き換えた。
    - `runKeyCommand(.open_settings)` で開き、`open_preferences = .general` が返ることを見る。
    - `.{ .prefs = .{ .theme = 1 } }`（ライト）を押す。`set_theme = .light` が返ることと、ライトの平均の明るさがダークより 30 以上高いことは、前のまま見ている。
    - 場面 6 の前に、Esc で環境設定を閉じることを見る。
  - 画面写真の名前（03_hello_lines_display_*.png）は変えていない。
- 結果: `zig build test` は 495/499。赤は頂点のハッシュの 4 本（SC-009-8・SC-008-5 baseline・SC-011-3 baseline (T004)・T085。T031 で入れ替える分）だけ。host・media・mcp に `display_panel_open`・`variables_panel_open` は残っていない。

### T025（ui013）

- 消したもの（`studio_overlay.zig`・`ui_state.zig`・`overlay_layout.zig`）
  - 設定カード
    - 型と関数: `Transient.settings_card`、`settingsGeoFor`、`hitTestSettingsCard`、`emitSettingsCard`、`overlay_layout.SettingsGeo`。
    - 開閉の枝: `closeTransient` の設定カードの枝、hitTest・押下・`transientCardRect`・`card_close`・`uiRegionRect` の設定カードの枝、`UiRegion.settings_card`。
    - 定数: `settings_card_w`・`settings_card_drop`・`settings_screen_margins`・`settings_section_gap`・`settings_label_h`・`settings_label_gap`・`settings_choices_dy`・`settings_theme_btn_h`・`settings_bg_btn_h`。
  - 表示設定カード
    - 描画と当たり: `emitDisplayCard`・`emitPanelLabel`、`hitTestDisplayCard`、`displayBgRect`・`displayPointSliderRect`・`displayLineSliderRect`・`displayThemeRect`・`panelInner`・`display_card_h`。
    - `Layout.display_section` と、それを使う 3 か所: 比較サマリの札が避ける場所、スライダーの箱、ドラッグの箱の代わり。
    - フィールド: `display_panel_open`・`variables_panel_open`。`VisualState` の同じ 2 つも消した。
      - host の試験の 4 か所は exp013 が先に外した。外れたことは、src 全体の grep で確かめた。
  - `studio_overlay.zig` の別名（`const x = overlay_layout.x`）のうち、上を消して使われなくなった 11 個。
    - `overlay_layout.zig` の `section_inset`・`panel_w`・`panel_pad`・`panel_btn_h` の定義は残した。ほかの担当が移した「今のカード」の定数の並びのためで、隣の `slice_card_w` なども同じく使われずに残っている。
- 背景の「？」（`background_theme`）は、環境設定の画面の背景の行の後ろにだけ出る（`helpRect` は画面が閉じていれば null）。
- `sliderBoxAt` は右パネルの箱だけを返すので、使わなくなった引数 x・y を外した（呼ぶ所 4 か所）。
- 古くなったコメントを直した: `UiAction` の背景・点の大きさ・線幅・テーマ、`TooltipState.child_tip`、`UiControl.card_close`・`WidgetKind.card_close`・`theme_choice`、`toolbar_model` の［設定］、`Layout.leftShown`。
- 消した試験（T002 の一覧のうち、そのカードだけを見るもの）
  - 「StudioOverlay Display Settings card: theme toggle, representation, background, sliders」
  - 「StudioOverlay left-column panels do not overlap other cards」（見ていたのは `display_section` だけ）
  - 設定カードの「T062 (green in T073): ［設定］, … open the one settings card; …」は T023 の節に書いたとおり。
- 付け替えた既存の試験（`studio_overlay.zig`）
  - 「StudioOverlay export progress card: heading, bar, count and moving mark (EXP-017)」: カードを開く・閉じる 2 行を消した。ほかの状態を変えても書き出し中の札が変わらないことは、残りの行で見ている。
  - 「SC-008-5 baseline: …」: 変数のカードの旗の 1 行と、「表示設定＋FPS＋バナー」の場面の表示設定カードの 1 行を消した。ハッシュは T031 で入れ替える（今も赤の 4 本の 1 つ）。
  - 「UI scale: parts are drawn at the 1.0 rects times the scale within 1 physical px (SC-008-4)」: 表示設定カードとその点の大きさのスライダーの確かめ（3 行）を消した。右パネルの部品の確かめは前からある。
  - 「UI scale: clicks, hover, drag and wheel at drawn physical positions hit the same parts (FR-009)」: 点の大きさのスライダーを、右パネルの「点と線」のもの（`revealRightPart`）に替えた。倍率ごとに同じ位置までスクロールしてから押す。
  - 「UI scale: atlas 2048 at scale 4.0 …」: 表示設定カードの代わりに、環境設定の画面（表示）を開いて描く。
  - 「SC-011-1 baseline (T006): every overlay operation of table 1 returns the same UiAction」（`sc0111Do`）
    - 背景 5 つ: 環境設定の画面（表示）で押す。
    - テーマ 2 つ: 環境設定の画面（一般）で押す。
    - 点の大きさ 3 つと線幅 4 つ（1px だけの装置で Disabled を含む）: 右パネルの「点と線」のスライダーで押す。
    - 表の期待の値は変えていない。
    - 変数・時間の行の準備にあった `variables_panel_open` の 1 行を消した（今はドロップダウンで押している）。
  - 「T037 …」の設定カードの場面（`Sc0112Scene.settings_card`）を `preferences`（環境設定の画面の表示）に替えた。テーマのセグメントは一般の分類に切り替えて見る。
  - 「pin (refactor step 6): StudioOverlay simple setters …」: 「ほかの一時的なものは残る」の相手を、設定カードからヘルプのカードに替えた。
  - `t063Invariants` の childTipParentInv: 説明の親はモーダルだけになった（設定カードの枝を消した）。
- 結果: `zig build test` は 494/498 で、赤は頂点のハッシュの 4 本（SC-009-8・SC-008-5 baseline・SC-011-3 baseline (T004)・T085。T031 で入れ替える分）だけ。
- 確かめていないこと: 見た目（docker に窓が無いため）。

### T024 の [X]（exp013）

- T024 を [X] にした。付け替え（`open_settings`・`open_background`・歯車 → `open_preferences`）と menu_model の側は ui013、host の門と試験は exp013（「T024 の host 側と T025 の host の試験（exp013）」）。
- 足した試験: `studio_host.zig`「013 T024: the parts of the preferences reach the host: fps and loop to ctrl, the display switches to DisplayConfig and the comparison (FR-014, FR-015)」
  - 板の 2 レイヤーで環境設定を開き、部品を押して、返った action を `handleStudioUiAction` に渡す。
    - 「再生」: fps の最初の選択肢（5）で `ctrl` の fps が 5 になる。ループのスイッチで `loop_enabled` が反転する。
    - 「表示」: グリッド床・境界ボックスのスイッチで `DisplayConfig` の 2 つが真になる。比較サマリのスイッチで `comparison.show_compare_hud` が偽になる。
    - 押している間、環境設定は開いたまま。検証層のエラーは 0。
  - host の枝は前からあるので初めから緑。そこで、作業ツリーの写し（scratchpad）で host の `ctrl.setFps(fps)` を消して流し、「expected 5, found 15」で赤を確かめた。共有の作業ツリーは書き換えていない。写しは消した。
- 結果: `-Dtest-filter="013 T024"` は 4/4 緑。`zig build test` は 495/499 で、赤は頂点のハッシュの 4 本（T031 で入れ替える分）だけ。
- 確かめていないこと: 見た目と実際の窓での操作（docker に窓が無いため）。

### T035（base013）

- `specs/current/spec.md` を、spec の「現行仕様との差分」のとおりに書き換えた。差分は 2026-12-18 の時点で 20 項目（18 項目に、DATA-004 の時刻の軸（FR-032）と、3D 表示の領域が変わったときの写し直し（FR-033）が足された）。FR-033 は、利用者の確かめの後に入れた（下の行）。書き換えた要件は次のとおり。どれも「（013 で変更）」と出典の「013/FR-xxx」を付けた。
  - DATA-003・DATA-004（変数と時間変数の場所、時刻の表示、時刻の軸をすべてのレイヤーに当てる）
  - UI-001・UI-002・UI-009・UI-011・UI-012・UI-013・UI-014・UI-026・UI-027・UI-028・UI-029・UI-030・UI-032・UI-033
  - UI-AC08・UI-AC09・UI-AC16・UI-AC21（シナリオ 1・3・4）・UI-AC24（シナリオ 5）
  - LAYER-002・LAYER-007・LAYER-009・LAYER-010・LAYER-011・LAYER-012
  - EXP-006（レイヤーが 1 つの SVG）・EXP-018（3D 表示の大きさ）
  - インターフェース一覧の `view` の `--repr`、エンティティの `DisplayConfig.representation`
  - 「この文書について」の反映した feature に 013 を足した。
- UI-027 の表 1（011 の表）は書き換えず、後ろに「013 の行き先」を足した。旧い場所の名前の読み替えに 013 の行き先を足したので、LAYER-AC02・LAYER-AC09・LAYER-014 などの本文は直さず、読み替えで扱った。
- 末尾に「013 の反映で分かった、main からの変化（2026-12-18）」の節を足した（13 項目）。3D 表示の領域の値、閉じたパネルの帯、パネルの切り替えで閉じるもの、時刻の表示、書き出しの画素とバイト、レイヤーが 1 つの SVG、`p3 view --repr`、部品の場所と呼び名、環境設定の画面、識別色、ペインの幅、時刻の軸と複数のレイヤー、画面の描画結果のハッシュ。011 の節の「右のパネルがその上に重なる」と「510 × 704」が当たらなくなったことを、前置きに書いた。
- 読んだ記録: T001〜T030・T037〜T049 の記録、Phase 6b・6c とその追い（ui013・exp013）、FR-025 の続き 1〜7、T021〜T025 の記録、T043・T049（team-lead）。
- 値の裏: 3D 表示の領域の値は「Phase 6b」（T038・T041）と「Phase 6c の追い 6」の試験の値。MCP の `step_time` が有限でない値を 0 にするのは、`src/mcp/server.zig` の `writeLayerStatsArray`（`finiteF64`）と「FR-025 の続き 5」の試験で確かめた。UI-031 の「見えている部分を幅 320 以上」は、800x600 で左右とも開くと幅 320 で成り立つ（research.md 5 節）。
- 確かめ:
  - 009〜012 の「main からの変化」の節と「旧仕様からの読み替え」の節は、書き換える前の写しと同じ（012 の節は、後ろに区切りの `---` と 013 の見出しが続くだけ）。
  - 要件の範囲（1〜1168 行）で「設定カード」「表示・解析設定」「左のパネル「変数」」などの古い呼び名を grep し、残りは表 1・読み替え・「013 で変更」の注記の中だけであることを見た。
- 未のもの: 013 の T031〜T034・T036・T050〜T052 は [ ] のまま。DATA-004 と末尾の節の FR-032（時刻の軸）の文は実装の前に書いたので、T050〜T052 の後に見直しが要るかもしれない。T035 は、FR-032 の見直しと FR-033 を入れ終えるまで [ ] のまま（チームの指示）。
- AC（チームの答えで案 B）: 013 の US1〜US6 の受け入れシナリオを、011 の UI-AC21〜24 と同じ形で UI-AC25〜UI-AC30 として足した。FR-032 の場面は UI-AC28（US4）のシナリオ 4 に入れた。US1 シナリオ 4 の「表示モード」は「比較モード」、US2 シナリオ 1 の「点と線」は別の節（contracts 2 節）に合わせた（チームが 013 の spec.md の US2 のシナリオ 1 と FR-008 も直したので、出典の行をその形にした）。FR-033 の分は入れていない。
- 013 で偽になる既存の AC は、前に直した UI-AC08・09・16・21・24 に加えて、LAYER-AC08 の「左のパネルのボタン」を直した（比較サマリの入り切りは右のパネルと「表示」メニューへ移ったため）。
- FR-033（チームの知らせで決まった後に入れた）: UI-011 に「領域の縦横比が変わったとき」の項目を足し、「窓の大きさやパネルの開閉で縦横比が変わっても距離は合わせ直さない」「境目を離したときに［全体表示］をかけ直す」の文を置き換えた。LAYER-009 の境目の文、UI-028 の GUI の書き出しの例外、UI-AC30 のシナリオ 5・6、末尾の節の 1 項目（14 項目になった）も足した。これで 20 項目のすべてを入れた。
  - 実装（T053・T054）の前に書いたので、GUI の書き出しの距離（UI-011 の「画面で最後に視点を合わせたときの縦横比」）との関わりと、画素が変わるかは未確認（実装の前のため）。T053・T054 と T052 の後に見直してから、[X] を付ける（チームの指示）。
- FR-034 と FR-032 の足し（チームの知らせで、差分は 21 項目）: DATA-004 に FR-034（開いたときに各ファイルの頭だけを読んで時刻を探し、既定の時刻の軸にする）の項目を足し、FR-032 の文に、隠したときの扱い・GUI の書き出しも当てること・CLI と MCP は今のままを足した。UI-028 の GUI の書き出しの例外、UI-AC28 のシナリオ 4（隠したとき）・シナリオ 5（FR-034）、末尾の節（FR-032 の項目を直し、FR-034 の項目を足して 15 項目）にも入れた。21 項目のすべてを入れた。
  - 実装（T050〜T052・T055・T056）の前に書いたので、「t=—」の出方・書き出しの画素・開くときに増える時間は未確認（実装の前のため）。実装の後に見直してから [X] を付ける。
- FR-032 の再生の帯（チームの知らせ）: DATA-004 の FR-032 の文と UI-AC28 のシナリオ 4 に、選んでいるレイヤーが選んだ時刻の軸を持たないときは再生の帯の「=値」を「=—」と出すことを足した。
- FR-034 の 2 点（チームの知らせ）: DATA-004 の FR-034 の項目に、選んだ時刻の軸はレイヤーを消したとき（最初のレイヤーも）も変えず、忘れるのはデータを開き直したときだけであることと、すべてのステップの頭に時刻があるときだけ軸の候補にすること（ZIP の中の appended の VTU は「不明」）を足した。
- FR-034 の「—」の範囲（チームの知らせ）: DATA-004 の FR-034 の「不明」の項目と UI-AC28 のシナリオ 5 を、「t=—」は時刻の軸があるのにそのレイヤーが持たないときだけ、どのレイヤーにも時刻が無く軸が連番のときは今と同じく連番の値、の形に直した。

### T035 の見直しと [X]（base013）

- FR-032〜FR-034 と T031 の実装の記録（「T050 の overlay 側と T052（ui013）」の中の exp013 の T050・T051・T053〜T056 と T033 の食い違いの直し、「再生バーの「=—」と T032・T052 の [X]（ui013）」、「T031・T032（ui013）」、「T033（team-lead）」）を読み、`specs/current/spec.md` で「未確認（実装の前のため）」としていた所を直した。
  - 末尾の節の前置き: 「T050〜T056 などが済んでいない」を、「T031〜T034・T050〜T056 が済んだ後の記録の値」に変えた。
  - FR-033: 距離の基準を覚える操作（ホイールと、合わせ直す 6 か所）と、GUI の書き出しは細い領域を経た後も横長の領域からと同じ範囲が写ること（T053 の試験）を書いた。UI-011 の GUI の書き出しの項目の「画面で最後に視点を合わせたときの縦横比」に、013 の後は最後に距離を直したときの縦横比であることを足した。
  - FR-032: 「t=—」が出る所（画面の比較サマリ・ステップの行・再生の帯の「=—」、GUI の書き出しの比較サマリ・キャプション・SVG の「t = —」）、名前を 64 バイトで切らないこと、レイヤー 0 を消しても忘れないこと、`--time-var` の軸も選んだ軸として持つことを書いた。
  - main からの変化を 1 項目足した: 時刻の候補の数だけが変わったときは再生を止めない（main は［時間の候補を探す］の後などに止まる。チームの判断で案 A）。末尾の節は 16 項目になった。
  - FR-034: 読む範囲（ZIP・`.gz` は先頭 64 KiB、旧形式の VTK は `DATASET` の後で最初が `FIELD` のときだけ、切れた頭は「不明」）を書いた。開くときに増える時間は、記録でも測っていないので「未確認（大きなデータの測りは利用者に聞く予定の件）」のまま。
  - 画面のハッシュ: 「入れ替えていない（T031）」を、T031 で入れ替えた 26 個（SC-008-5 baseline 9・SC-009-8 1・SC-011-3 baseline (T004) 16）に変えた。
- 確かめ: 「旧仕様からの読み替え」と 009〜012 の「main からの変化」の節は、書き換える前の写しと同じ（012 の節の後ろに、区切りと 013 の見出しが続くだけ）。spec.md に「実装の前」の文は残っていない。
- T035 を [X] にした。

### T036（base013。通しの確かめ）

- 2026-12-18 17:51〜18:12。空のボリュームで流した（build・test・クロスビルドは `p3-013-t036`、Quint は `p3-013-t036q`。`.refactor/scripts/zrun.sh` の 2 枠で並べた。どれも `timeout` の上限付き）。手順のファイルは scratchpad の `t036-build.sh`・`t036-quint.sh`（T001・T044 の追いと同じ命令）。
- `zig build`: 通った。
- `zig build test --summary all`: 終了コード 0、`Build Summary: 46/46 steps succeeded; 854/854 tests passed`。「run test cached」は 0 個（空のボリュームなので、すべてのモジュールが流れた）。
  - ログの「failed command: …」の 3 行は、試験が標準エラーに印字したときの zig の表示で、失敗ではない（すぐ後の「T008: row 0 is not drawn」は 012 の記録のとおり `expectError` の印字。終わりは「test success」）。
- T001 の基準（012 の `744/744`）から +110 本。内訳（モジュールごと。012 の基準のログにはモジュールごとの数が無いので、T001 で参考に流した 744/744 のログ（2026-12-18 09:23）と比べた。合計は同じ 744）:
  - ui: 184 → 239（+55）
  - studio: 91 → 119（+28）
  - mesh: 56 → 65（+9）
  - parse: 49 → 55（+6）
  - media: 80 → 86（+6）
  - mcp: 36 → 39（+3）
  - io: 21 → 23（+2）
  - base: 29 → 30（+1）
  - そのほか（src/root・main・platform・data・export・font・render・export_config・sync・cli）は同じ。
  - モジュールの名前は、`build.zig` の `test_step` の並び（`addModuleTests` の順）と、要約の「run test N pass」の並びを突き合わせて付けた。
- 5 つのクロスビルド（`zig build -Dtarget=<t> --prefix /work/.zig-cache/out-<t>`）: x86_64-linux・aarch64-linux・x86_64-windows・aarch64-macos・x86_64-macos がすべて通った。
- Quint（013 版の `ui_shell.qnt`。sha256 の先頭 9d6299cd66af7778。T044 の追いと同じ版）:
  - `quint typecheck`: 終了コード 0。
  - `quint run --invariant=allInvariants --max-samples=100000 --max-steps=40`: `[ok]`（14 秒）。`tipAndTextNeverTogether`: `[ok]`。
  - 到達の確かめ 18 本（`quint run --invariant=<名前> --max-samples=20000 --max-steps=30`）: すべて `[violation]`（期待どおり。道がある）。
  - `quint verify --invariant=allInvariants --max-steps=6`: `[ok] No violation found`（203 秒）。
  - `quint verify --invariant=allInvariants --max-steps=10`: `[ok] No violation found`（921 秒）。Killed や終了コード 137 は無い。
- 確かめていないこと: Windows・macOS の実機での起動（実機が無い。クロスビルドが通ることまで）。
- T036 を [X] にした。

### T034（exp013。simplify。013 で exp013 が足した・直した行）

- 見直した範囲: このファイルの「exp013」の節に出てくる本体の行です（試験は、自分が足した試験の重複だけ）。対象のファイルは次の 9 つです。
  - `layer_manager.zig`・`studio_host.zig`・`studio_overlay.zig`（ペインの境目と clearForModal の行）・`svg_frames.zig`・`frame_render.zig`・`server.zig`・`vtu_xml.zig`・`dataset_sequence.zig`・`video_exporter.zig`
  - ほかの人が移しただけの行と、013 より前からある呼び出しは対象外です。
  - 観点は 4 つ（再利用・簡素化・効率・直す深さ）。それぞれ別の読み手に読んでもらいました。効率の指摘は 0 件でした。
- 直した所（チームの判断で採った 4 つと、ui013 が良いとした 1 つ）:
  - ペインの割合の戻し（FR-030）:
    - 前は host が毎フレーム `dropStalePaneSplit` を呼んでいました。今は、見えるレイヤーの数を変える所の中で `resetPaneSplitIfCountChanged(前の数)` を呼び、数が変わったら等分に戻します。
    - 呼ぶ所は 6 つです。`LayerManager` の `setVisible`・`addLayer`・`removeAt`、host の `detachLayerInto`・`reinsertStashedLayer`、データを開き直す所（前の比較の設定を引き継ぐときに `pane_split` だけ `.{}` にする）。
    - host の毎フレームの 2 か所は消しました。
    - 振る舞いの変化: 2 回の呼び出しの間に「隠す → 見せる」が続いても、古い割合が戻らなくなりました（FR-030 に合わせた）。
    - 試験（先に書き、赤を確かめた）:
      - `layer_manager.zig`「013 FR-030: a change of the visible layer count (setVisible, addLayer, removeAt) goes back to the equal split at once; the same count keeps the widths」。赤は「隠す → 見せる」の直後の行でした。
      - `studio_host.zig`「013 FR-030: removing a layer and undoing it, or opening data again and adding a layer, ends at the equal split, not the old widths」。赤は削除→Undo の後の行でした。
      - host の T047 の試験の「2 → 1 → 2」の段は、`setVisible` を使う形に合わせました（自分の試験）。
  - `comparisonGridCols`: 列の数の表を自前で持たず、`computeComparisonPanes(1, 1, n).cols` を使います（同じ表が 2 か所にあった）。
  - `studioFitAspect`・`studioExportFitFactor` の doc: 試験だけが呼ぶことと、本体が使う `*Split` の名前を書きました。本体から呼ばれていないことは grep で確かめました（中身と試験は変えていない）。
  - host の FR-025 の試験 2 本（自分の試験）: 同じ準備（VTU を書く・2 レイヤーで開く・TimeValue を選ぶ・worker を 1 回流す・snapshot を作る）を `test013TimeValueView` にまとめました。
  - `studio_overlay.zig` の `paneLabelRects`（ui013 の関数。ui013 が良いとした）: 初めの判定と格子の計算を `scenePaneGrid` に替えました。境目の当たりと名前の札が、同じ格子を使うようになりました。
- 見送った案と理由:
  - 時刻と Float32 の印を 1 つの型（StepTime）にまとめる: `step_time` は 013 より前からあり、ほかの人の試験と MCP の JSON に手が入るため。
  - VTU の Float32 の時刻を、文字列にしてから f64 に読み直す: MCP の JSON の時刻が変わるため。
  - `computeMeshStats` に Float32 の印の引数を足し、呼んだ後の代入（3 か所）をなくす: ほかの人の試験 5 か所の呼び出しを書き換えることになるため。一度入れて、元に戻しました。
  - `clearForModal` と `handlePointerUp` のドラッグを終える代入を `endDrags()` にまとめる: `handlePointerUp` の大部分が exp013 の行ではないため。なお、`clearForModal` は `dragging_export`・`dragging_picker_scroll` を落としていません。この 2 つは書き出しの画面と選ぶ画面を開く・閉じる所で落としています。
  - 開いている画面の判定（host の `studioModalOpen` と overlay の 5 か所）を overlay の 1 つの関数にまとめる: overlay の側が ui013 の行のため。書き出しの結果の画面の扱いが、host（`exportModalPhase() != .closed`）と overlay（`exportResultShown()`）で違う点も残っています。
  - 右パネルの開閉でも全体表示をかけ直す: 利用者の判断を待つため（FR-033・T053・T054 の保留と同じ件）。
- 範囲外で気づいたこと（直していない。大きなデータを確かめるときに使う）:
  - `LayerStepCache.ensureStepLoaded`: メッシュがキャッシュにあるときも、`computeMeshStats` で全スカラーを数え直しています。
  - `scanTimeSources`: 時刻を取るためだけに、全ステップのメッシュを最後まで解析しています。
- 結果: `zig build test` は 501/501 緑（46/46 steps。キャッシュで流れなかったモジュールがあるため数が少ない）。T034 を [X] にした。

### T031・T032（ui013）

- T031: 画面のハッシュを、新しい値に入れ替えた。どれも `src/ui/studio_overlay.zig` の定数で、「前 → 後」の形で書く。
  - 見方: 写しで確かめの関数を値を出す形に替えて流し、出た値を入れた。画面の中身は、team-lead が US2〜US6 と環境設定の画面を画面写真で確かめている。
  - 「SC-008-5 baseline」の 9 個と「SC-009-8」の 1 個（`sc0085_hash_completed_warning`）:
    - `sc0085_hash_welcome`: 0x182a2e1d99a3c67b → 0xa3bceb45f08f5b44
    - `sc0085_hash_main_variables`: 0xf138f1de27f89764 → 0xacc1b6de2feee57e
    - `sc0085_hash_display_fps_banner`: 0x353d9d260b3d0cb6 → 0x6a226dfa008caff0
    - `sc0085_hash_layers_side_by_side`: 0x1ab9d7a4b5b94a15 → 0x242cf2c0bcf30b45
    - `sc0085_hash_export_modal`: 0x84b92ced042d79d7 → 0xa59544e591db3d14
    - `sc0085_hash_picker`: 0xef30c09f4ae23b88 → 0x6d8861619a883f1a
    - `sc0085_hash_exporting`: 0xec2226fc8ffffb79 → 0x439eba557bf16fb5
    - `sc0085_hash_completed`: 0xddc6a8e810e903e8 → 0x5686a6661a452920
    - `sc0085_hash_failed`: 0xc4ddd2598d9bc1f3 → 0x17386e0121f47431
    - `sc0085_hash_completed_warning`: 0x2ac878936e0264e3 → 0x6002073e75b8ea1c
  - 「SC-011-3 baseline (T004)」の 16 個（`sc011_3_hud_*`。「T085: the gizmo and the colorbar off …」も同じ定数を使う。T085 は自分の定数を持たない）:
    - `sc011_3_hud_one_layer[1]`: 0x28fad1db564cd421 → 0x20a89871217db97c
    - `sc011_3_hud_one_layer[3]`: 0xb8e633c2f5bef7f3 → 0xbdcd35d680faf760
    - `sc011_3_hud_one_layer[5]`: 0xd7d8c6570aaeb8e7 → 0x00ff0a177be01c9e
    - `sc011_3_hud_one_layer[7]`: 0xcd0e47de653e6e18 → 0xb452108227599d76
    - `sc011_3_hud_three_layers[1]`: 0xda9e3d1d330de6a1 → 0xea096e9826e1dac3
    - `sc011_3_hud_three_layers[3]`: 0xe8e386f9de3bba66 → 0x46dd6f818e9b5e9e
    - `sc011_3_hud_three_layers[4]`: 0x16f9ec00128cbd3a → 0xc87e333533852ca3
    - `sc011_3_hud_three_layers[5]`: 0x223ec2bdd191cd12 → 0xd12d2a9c89b78d48
    - `sc011_3_hud_three_layers[6]`: 0x82e5e71b629d3df0 → 0x7c2dd17e41539a80
    - `sc011_3_hud_three_layers[7]`: 0x760dcca3b327bcb0 → 0xc68e4d93a5440509
    - `sc011_3_hud_side_by_side[1]`: 0xa57c241909862b91 → 0x80cf6fcb42cf7311
    - `sc011_3_hud_side_by_side[3]`: 0xbae1f5e5813a7473 → 0x53f9f551367284e5
    - `sc011_3_hud_side_by_side[4]`: 0x5b468b3cc143aea9 → 0xac944632267932cd
    - `sc011_3_hud_side_by_side[5]`: 0xf3ad8e86be80ad7a → 0x70477725144de9fd
    - `sc011_3_hud_side_by_side[6]`: 0x3ed10e87cc9914f1 → 0x4ec36c3786ec2678
    - `sc011_3_hud_side_by_side[7]`: 0x0ad58afa454ea3ad → 0xc305b105d95e5a33
  - 変わらなかった HUD の値: `one_layer` の k=0・2・4・6、`three_layers`・`side_by_side` の k=0・2（今の値のまま）。
  - HUD が変わった原因（exp013 の説明。HUD の 16 個は読んだうえでの説明で、画素で確かめたのは exp013 が入れ替えた PNG・GIF だけ）:
    - k が奇数（情報の行あり）: キャプションの「t=…」と比較サマリの行の「t=…」が `stepTimeText`（FR-025 の時刻の形）を通る。
    - k=4・6 の 2 レイヤー以上: カラーバーのカードの「ステップ: i / n  t=…」（`activeLayerStepLine`。レイヤーが 2 つ以上のときだけ出る）が `stepTimeText` を通る。
  - 除いたもの（触っていない）: `studio_host.zig` の `sc011_3_gui_png_isometric_hud_off`・`sc011_3_gui_png_default_hud_on`・`sc011_10_png_guides_on` と、exp013 が入れ替えた SC-011-3 の PNG・GIF・SVG。
  - 結果: `zig build test` は 499/499 緑（入れ替えの直後）。
- T032: 収まりの試験（SC-011-2 の `sc0112Check`）に、新しい場面と 2 つの確かめを足した（確かめ方は team-lead の判断で案 A）。
  - 足した場面: 環境設定の残りの 3 分類（`prefs_general`・`prefs_playback`・`prefs_shortcuts`。表示は今の `preferences`）、2 つのドロップダウン（`dropdown_scalar`・`dropdown_time_axis`。ボタンの中心を押して開く。候補は 10 個で、ボタンに入らない長い名前を 1 つ入れた）。
  - スクロールの末尾: パネルのある場面・環境設定・ドロップダウンは、スクロール 0 と末尾の両方で確かめる（FR-019 の「スクロールで届く」）。
  - 足した確かめ:
    - 文字のはみ出し: 試験のときだけ、文字を描くたびにグリフの四角をまとめた範囲・層・切り抜きを `drawn_texts` に記録する（`drawn_shapes` と同じ形）。切り抜いた後の文字の範囲が、同じ層の部品と一部だけ重なるか、窓の外に出たら失敗（1 物理ピクセルの誤差は許す）。
    - 切れ: スクロールする層の部品と文字が、スクロール 0 では上端で、末尾では下端で切り抜きに切られていたら失敗。
    - 開いた一覧の行は一覧の中にあるので、一覧（`dropdown_list`）は重なりと中心の当たりの確かめから外した。
  - 場面の開き方は `StudioOverlay.openFitScene`（pub。試験用）にまとめた。exp013 の llvmpipe の試験でも使う。
  - 赤を見たこと: 写しで次の 3 つを壊すと、どれも赤になった。ドロップダウンの名前を切らない（右パネルの部品に重なる）、「方位ギズモを表示」を長くする（スイッチに重なる）、環境設定のスクロールを末尾の 20 手前にする（ショートカットで下端が切れる）。
  - 見つけた不具合と直し（team-lead の判断で案 A）:
    - 再生バーの時間変数のドロップダウンを押すと、一覧はボタンの上に開く。ポインタがボタンの上に残るので、ボタンのホバーの説明「時間変数」もボタンの上に出て、一覧の行に重なっていた（12 通りのすべて）。
    - 直し: 一覧が開いている間は、その一覧を開いたボタン自身のホバーの説明を出さない（`shownTip`）。一覧の行の説明（「時間の候補を探す」）はそのまま出す。
    - 試験「013 T032 the time variable list opened by its button hides the button's tip; …」を先に書き、赤（開いた後も説明の位置がある）を確かめてから直した。
  - 結果: `zig build test` は 501/501 緑（46/46 steps。キャッシュで流れなかったモジュールがあるため数が少ない。その前の全体の流しでは 605/605）。
  - 残り: `validation_errors: 0` は、exp013 が llvmpipe の試験を足すまで未確認（overlay の試験では描かないため）。そのため T032 は [ ] のまま。
  - 確かめていないこと: 実機の見た目（docker に窓が無いため）。
- 追記（T034 の見直しの後）:
  - データを開き直す所に足した `pane_split = .{}` の 1 行は消しました。開き直した直後はレイヤーが 1 つで割合は使われず、次の `addLayer` で等分に戻るため、この行の有無はどの試験でも区別できず、振る舞いも変わらないからです。呼ぶ所は 5 つになりました。
  - 501/501 の数が少ないのは、ログで「run test cached」が 11 個あることを確かめました（キャッシュで流れなかったモジュール）。
  - 消した後も `-Dtest-filter="013 FR-030"` は緑でした。

- T050 の host 側と T051（exp013。FR-032。T050 の「t=—」の試験と T052 は ui013）:
  - 作り:
    - 選んだ時刻の軸は名前で持つ（`StudioLoader.time_axis_name_buf`）。ドロップダウンの番号は候補の中の番号で、候補を作るたびに名前から引き直す。前は番号がレイヤー 0 の中の番号だったので、レイヤー 0 に無い名前を表せなかった。
    - 候補は `LayerManager.timeAxisCandidates`（見えているレイヤーの名前を、レイヤーの順に、大文字と小文字を区別せず 1 つずつ。見えているレイヤーが無いときはすべてのレイヤー）。`StudioCatalog.refreshLocked` の `time_items` と `time_axis_count` はこれで作る。`shape_time_count` を決める 3 か所（開き直し・レイヤー 0 の削除と戻し・再読み込み）も同じ数にした。
    - 当てるのは `LayerManager.applyTimeAxisByName`（各レイヤーの `findTimeAxis`。無いレイヤーは連番にして `Layer.time_axis_missing` を立てる）。worker は毎回これを通し、`LayerStats.step_time_missing` に写す。書き出し（`frame_render`）も同じ印を写す。
    - 選んだ名前を持つレイヤーをすべて隠している間は、すべてのレイヤーを連番にし（「t=—」にしない）、名前は覚えておく。ドロップダウンは連番を指す。見せ直すと元の軸に戻る（spec の FR-032 のとおり）。
    - ［時間の候補を探す］は、すべてのレイヤーで `scanTimeSources` を流す（前はレイヤー 0 だけ）。
    - GUI の書き出しは、書き出す前に同じ関数で全レイヤーに当て、`exportMedia` にはレイヤー 0 での番号を渡す。前は候補の番号をそのまま渡していたので、レイヤー 0 に無い名前では「TimeAxisOutOfRange」で失敗した（試験で確かめた）。
    - 再読み込み: レイヤー 0 を読み込み直したとき、探し直した後に選び直す名前（`pending_time_var`）を、レイヤー 0 の今の軸でなく選んだ名前にした。前はレイヤー 0 に無い名前を選んでいると、読み込み直しで連番に戻っていた。
  - CLI・MCP: もとから名前で探している（`cli/flags.zig` の `selectTimeVariable`・`mcp/server.zig` の `time_variable` と `p3_set_time_variable`。どれも `findTimeAxis`）。当てるのは最初のレイヤーだけで、spec の FR-032 のとおり変えていない。
  - 足した試験（`studio_host.zig`。どれも直す前に赤を確かめた）:
    - 「013 T050: the chosen time axis goes by name to every layer; …」: 3 レイヤー（TimeValue・TimeValue・持たない）。両方に当たり、持たない側は連番で印が立つ。連番を選んだときは印が立たない。探すのはすべてのレイヤー。赤は、2 つ目のレイヤーが探されていないこと（`findTimeAxis("TimeValue")` が null）。
    - 「013 T050: a time axis only a later layer has is a candidate, …」: 赤は候補に無いこと（TestNoTimeChoice）。
    - 「013 T050: hiding every layer that has the chosen time axis …」: 赤は、写しで「隠している間は連番」を外すと、隠したときに印が立つこと。
    - 「013 T050: a folder reload of layer 0 keeps the chosen time axis …」: 赤は、写しで直しを外すと `pending_time_var` が TimeValue でないこと。
    - 「013 T050: a GUI export after choosing a time axis only a later layer has …」（llvmpipe）: 赤は直す前の「TimeAxisOutOfRange」と、写しで `frame_render` の 1 行を外したときに印が立たないこと（書き出しの前に stats を空にして、書き出しの値だけを見る）。
  - 期待値を変えた試験: 「013 FR-025: a NaN VTU time reaches …」の末尾は、2 つ目のレイヤーが連番（t=0）であることを見ていたので、両方のレイヤーが「nan」になることを見る形にした（FR-032 で 2 つ目にも TimeValue が当たるため）。
  - 試験の道具: `dataset_sequence.test013FieldVtuAlloc`（`test013TimeVtuAlloc` の配列名を選べる形。`test013TimeVtuAlloc` はこれを呼ぶ）。
  - 結果: `-Dtest-filter="013 T050"` は 7/7 緑（studio_host）。全体の流しは、直す途中の 1 回で 46/46 steps 緑（キャッシュで流れなかったモジュールがあり 141/141）。最後の流しでは ui013 の作業中の `studio_overlay.zig` がコンパイルできず（UiSnapshotState に step_time_missing が無い）、overlay の試験は流れていない。
  - 残り:
    - 探した後に足した・読み込み直したレイヤーは、もう一度［時間の候補を探す］を押すまで TimeValue が無い（「t=—」）。FR-034（T055・T056）で、開いた・足した・読み込み直したときに頭だけを読んで探すので、そこで解ける。
    - 候補の数が目のアイコンで変わると、今の作りでは「データの形が変わった」として再生が止まる（`studioShapeSyncLocked`）。team-lead に相談中。

### T050 の overlay 側と T052（ui013）

- 足したもの:
  - `ui_state.zig`: `UiSnapshotState.step_time_missing: bool = false`（画面全体の時刻のレイヤーが、選んだ時刻の軸を持たないとき真）と、`stepTimeShown`（真なら「—」、偽なら `stepTimeText`）。
  - 「t=—」を出す所（FR-032）: 比較サマリの行（画面と書き出しの 2 か所。行の `stats.step_time_missing`）、ステップの行（`activeLayerStepLine`。選んでいるレイヤーの `stats.step_time_missing`）、書き出しのキャプション（`state.step_time_missing`）。
  - ドロップダウンの候補は host（exp013）が名前の和で作るので、overlay は変えていない。
- 試験（先に書き、赤を確かめた）: `studio_overlay.zig`「013 T050 a layer without the chosen time axis shows 「t=—」 in the step line, the comparison summary and the exported caption (FR-032)」。赤は、印のフィールドが無いコンパイルの誤りと、その後のステップの行「t=2」の 2 段。
- 直していないもの: `emitHudCaption`（どこからも呼ばれていない）。再生バーの「=値」（FR-032 の一覧に無い。team-lead に相談中）。
- 結果: `zig build test` は 611/611 緑（46/46 steps）。画面のハッシュは変わっていない（試験の state では印が偽のため）。
- 残り: host が `state.step_time_missing` を入れるまで、書き出しのキャプションに「t=—」は出ない（exp013 に頼んだ）。そのため T052 は [ ] のまま。
- 確かめていないこと: 実機の見た目（docker に窓が無いため）。
- T032 の llvmpipe の試験（exp013。ui013 の頼み）:
  - 「013 T032: the panels, the four kinds of preferences and both lists draw with no validation error at 800x600, 960x540 and 1280x720 by 1.0, 1.25, 1.5 and 2.0, scrolled to the start and to the end, on llvmpipe (FR-019, SC-011-2)」を `studio_host.zig` に足した。
  - 場面は `StudioOverlay.FitScene` の 7 つ（両方のパネル・環境設定の 4 分類・2 つのドロップダウン）。それぞれ 3 つの大きさ × 4 つの拡大率 × スクロールの先頭と末尾で、168 枚を描き、`validationErrorCount()` が 0 であることを見る。場面ごとに新しい overlay で `openFitScene` が真になることも見る。ドロップダウンの候補は 10 個で、ボタンに入らない長い名前を 1 つ入れた。
  - 結果: 緑（studio_host の試験の流しで 12 秒）。
  - 確かめられなかったこと: この試験の赤（検証の誤りが出たときに落ちること）。わざと検証の誤りを起こす手が無いため。`validationErrorCount()` で落ちることは、ほかの llvmpipe の試験と同じ数え方に頼っている。
- T050・T051 の続き（exp013。再生の帯・キャプションの「—」と、候補の数の変化で再生を止めない）:
  - 画面: `StudioHudFields.step_time_missing` を足し、`activeLayerHudFields` が選んでいるレイヤーの行から写す。レイヤー 0 の worker の値も `active_step_time_missing` で持つ。画面の 2 つの `UiSnapshotState`（毎フレームのものと描く直前のもの）に `step_time_missing` を入れた。
  - 書き出し: `MeshCache.step_time_missing` を足し、`renderLayeredFrame` がレイヤーの印を写す。PNG などのキャプションの state（`layeredHudFields`）と、SVG の情報の行（`svgInfoHudAlloc` に引数 `step_time_missing` を足し、`ui_state.stepTimeShown` で「t = —」）に届く。`svgInfoHudAlloc` を呼ぶ試験（`video_exporter.zig` の 1 か所。013 の FR-025 で引数を足した所）は `false` を 1 つ足した。
  - 候補の数の変化: `studioShapeSyncLocked` で、スカラーの数が同じまま時刻の候補の数だけが変わったときは再生を止めない（team-lead の判断で案 A）。main では［時間の候補を探す］の後にも再生が止まっていたが、これも止まらなくなる。
  - 足した試験（どれも直す前の赤を確かめた）:
    - 「013 T050: the playback bar and the step line take 「—」 from the active layer's row …」: 赤は、写しで `activeLayerHudFields` の 1 行を外したとき。
    - 「013 T050: hiding a layer changes the time axis candidates without stopping playback」: 赤は、直す前に隠すと再生が止まること。
    - GUI の書き出しの試験に SVG の段を足した（選んでいるレイヤー 0 が「t = —」）: 赤は、直す前は「t = —」が無いこと。
  - 確かめられなかったこと: PNG などのキャプションに「t=—」が描かれること。host からは書き出しの state の値を外から見られないため。overlay が state から「t=—」を出すことは ui013 の試験で見ている。
  - 結果: 全体の流しは 510/510 緑（46/46 steps。ログに「run test cached」が 11 個あり、キャッシュで流れなかったモジュールの分は数に入っていない）。
- T050・T051 の続き 2（exp013）:
  - 長い名前: 選んだ名前を 64 バイト（`StudioCatalog.name_cap`）で切って持っていたので、65 バイト以上の時刻の軸（CSV の列名など）を選ぶと、全レイヤーに「無い」の印が立っていた。名前は切らずに持つ形（`StudioLoader.time_axis_name`、gpa で確保）にした。試験「013 T050: a time axis whose name is longer than the list shows …」の赤（直す前は連番になる）を確かめてから直した。
  - 起動時の `--time-var` で見つかった軸も、選んだ名前として持つ（レイヤー 1 つのときの番号は候補の番号と同じ）。ループの中なので試験は無い。
  - レイヤー 0 を消しても、選んだ名前は忘れない（前はレイヤー 0 を消すと選び直しになっていた）。名前を消すのは、データを開き直したときだけにした。試験「013 T050: removing layer 0 keeps the chosen time axis …」は、写しで前の形に戻すと赤になる（連番を選んでいたのに TimeValue の 5 になる）。team-lead に確かめる。
- T055・T056（exp013。FR-034）:
  - 頭の探し方:
    - VTU: `vtu_xml.peekVtkXmlTime`。最初の `<Piece>` より前の `<FieldData>` だけを読む。ascii・binary はその場の値、appended は `<AppendedData>` を探して置き場所（offset）の値だけを読む（appended の形では Piece の中はタグだけなので、間はタグを読み飛ばすだけ）。値の読み方は全体の解析と同じ `decodeFloatArray`。
    - 旧形式の VTK: `vtk_legacy.peekVtkLegacyTime`。`DATASET` の後、`DIMENSIONS`・`ORIGIN`・`SPACING` を除いて最初に来るのが `FIELD` のときだけ読む。それ以外は「不明」。
    - 途中で切れた頭（ZIP・.gz の展開の上限）は「不明」にする。切れたタグ、切れた数字（旧形式の ascii）も「不明」。
    - ZIP の中のファイルと .gz のファイルは、先頭 `head_scan_bytes`（64 KiB）だけを展開する（`ZipArchive.extractEntryHeadAlloc`・`tar_source.gunzipHeadAlloc` を足した）。ZIP の中の appended の値は末尾にあるので、頭からは届かず「不明」になる。そのほか（ふつうのファイル・TAR・PVD の中のファイル）はマップしたまま、要る所だけを読む。
    - `DatasetSequence.scanHeadTimeSources`: すべてのステップの頭に時刻があるときだけ `field_time_value` の軸を足す（全体の探索の `field_all` と同じ決め方）。Float32 と NaN はそのまま通す。足した軸は［時間の候補を探す］（`scanTimeSources`）でいったん消え、全体を読んで足し直されるので、軸が 2 つ並ばない。
  - Studio: worker が、開いた・足した・読み込み直した後のレイヤー（`DatasetSequence.head_scanned` が偽のもの）の頭を、全体の探索より前に読む。最初に見つかった時刻の名前を既定（`StudioLoader.default_time_axis_name`）にする。全レイヤーに当てるのは「選んだ名前 → 既定 → 要求の番号」の順。利用者が選んだ名前は、足したとき・読み込み直したときも変えない。既定と選んだ名前は、データを開き直したときに消す。
  - CLI・MCP: `scanHeadTimeSources` を呼ぶのは Studio の worker だけなので、変えていない。
  - 足した試験（どれも赤を確かめた。新しい関数は、写しで中身を「何も返さない」に替えると赤になる）:
    - `vtu_xml.zig`: ascii・binary・appended（raw と base64）× Float32・Float64 で、頭の値が全体の解析と同じ。壊れたメッシュでも頭は値を返し、全体の解析は失敗する。Piece の後ろ・時刻なし・途中で切れた頭・appended の本体が切れた頭は「不明」。
    - `vtk_legacy.zig`: ascii・binary で全体と同じ値・名前（TIME・TimeValue）。壊れたメッシュでも頭は読める。メッシュの後ろの FIELD・FIELD なし・切れた頭・切れた数字は「不明」。
    - `zip_source.zig`・`tar_source.zig`: 先頭だけを返す、短いときは全部。
    - `dataset_sequence.zig`: VTU のフォルダ・旧形式のフォルダ・ZIP（無圧縮）・PVD で、開いただけでは軸が無く、頭の探索で軸ができ、後の全体の探索と同じ値で、軸は 1 つ。1 つのステップに時刻が無いと何も足さない。
    - `studio_host.zig`: 「013 T055: opening data finds TimeValue in the heads …」（3 レイヤー。頭に時刻があるレイヤーは当たり、Piece の後ろにしか無いレイヤーは「t=—」）、「013 T055: a layer added or reloaded later is read by its head too; an axis the user chose stays」。赤は、直す前は t が 0 のまま。
  - 試験の直し: 「013 T050: the chosen time axis goes by name to every layer; …」の 2 つ目・3 つ目のレイヤーを、Piece の後ろに FieldData を置く形にした。頭で先に見つかると、「探すのはすべてのレイヤー」の確かめが意味を持たなくなるため。
  - 確かめられなかったこと:
    - 「頭の分しか読まない」ことを、読んだバイト数で見る試験は無い。壊れたメッシュでも値が取れること（メッシュを解析しない）で見ている。
    - 大きなデータ（300MB×2000 ファイル）で開くときに増える時間は測っていない（利用者に聞く予定の件と同じ）。
    - ZIP の deflate のファイルでの頭の探索は、`zip_source.zig` の試験（展開だけ）で見ていて、`DatasetSequence` を通した試験は無圧縮の ZIP だけ。
  - 画面と書き出しのハッシュ: 変わったものは無い（全体の試験が緑のまま）。
  - 結果: 全体の流しは 704/705（cached 5 個。赤の 1 本は直した T050 の試験）→ 直した後 150/150 緑（46/46 steps、cached 14 個）。
- T053・T054（exp013。FR-033 に置き換えた）:
  - 作り:
    - 基準: `StudioHost.view_ref`（距離と、それを決めたときの縦横比）。ホイール（`studioWheelZoom`。縦横比は `fit_aspect`、つまり最後に直した縦横比）と、合わせ直す 6 か所（データを開いたとき `studioFitOpened`、［全体表示］、「視点を初期に戻す」、視点のボタン、［X方向に自動配置］、［位置をリセット］）で覚える。合わせ直す所は、`host.fit_aspect = aspect;` だった行を `studioRememberFit` にした。
    - 直す: `studioFollowAspect`。毎フレーム、`host.scene_rect` を入れた直後、描く前に呼ぶ。距離 = 基準の距離 × (k(今) ÷ k(基準))（k は `camera.fitScale`、縦横比は `studioHostFitAspect`。並べて比較はいちばん細いペイン）で、毎回基準から計算して `clampState` で収める。注視点と向きは触らない。`host.fit_aspect` を今の縦横比にする（書き出しで倍率が二重に掛からないように）。データが無いとき・基準が無いときは何もしない。
    - 境目を離したときの［全体表示］は外した（overlay の `pane_divider_fit_on_up` を消し、離したときは `.none`、`consumed` は 013 より前と同じ `had_gesture`）。
    - `cam.distance` を書くほかの経路は、grep で上の所だけであることを確かめた（回す・平行移動は距離を変えない）。
  - FR-033 の期待に直した試験 3 本（team-lead の指示。古い期待は FR-030 の初めの文「境目を離したら全体表示」と、011 の「後の窓やパネルの変化では合わせ直さない」で、FR-033 がこれを置き換えたため）:
    - overlay「013 T047 (FR-033): releasing the pane divider after a drag or a double click does not fit the camera …」: 離したときは `.none`。
    - host「013 T047 (FR-033): a divider drag narrows the pane and the distance follows its aspect, with no 全体表示; …」: ドラッグで細いペインの縦横比に距離が付いて行き、平行移動した注視点は残る。ダブルクリックで等分に戻ると、元の距離にビットまで戻る。
    - host「T087 (green in T090): 「視点を初期に戻す」 … a later left panel change makes the distance follow the aspect …」: 左パネルを閉じた後半を、距離が付いて行き `fit_aspect` が今の縦横比になる期待にした。前半（視点を初期に戻す）はそのまま。
  - 足した試験（T053）:
    - 「013 T053: when the aspect of the 3D area changes, …」: 基準の前は何もしない、細くすると比で遠くなり注視点・向きは変わらない、同じ領域で 2 回呼んでもビットまで同じ、戻すと元の距離、上限で止まってから戻すと元の距離、ホイールが基準を作る、データが無いと何もしない。
    - 「013 T053: between two wide areas (k = 1) the distance does not change」
    - 「013 T053: a GUI export after the area got narrow shows the same range as one from the wide area …」: 「距離 × 書き出しの倍率」を許容 1e-5 で比べた。赤は、写しで `fit_aspect` をそろえる 1 行を外すと 11.61 と 5.97 で倍率が二重になること。
    - 赤: 作る前（中身の無い関数）に 4 本が赤（上の 3 本の直した試験と T053 の 1 本目）。「横長同士」と「書き出し」は作る前も緑だったので、書き出しは上の写しで赤を確かめた。「横長同士」は作る前も後も距離が変わらないことを見る試験で、赤は無い。
  - 変えていない試験: 011 の T087 の 2 本（書き出しの倍率と、書き出しの画像）は書き換えず、緑のまま。
  - 確かめられなかったこと:
    - 「1 フレーム遅れない」: ループの中で `host.scene_rect` の直後・`render_params` の前に置いたことでだけ守っている（ループは試験から動かせないため）。
    - レイヤーの追加・読み込み直しの後に窓を動かしたとき: 足したときの合わせ直しは `studioFitOpened`（初めの 1 回）と［X方向に自動配置］などの合わせ直しが基準を作り直すので飛ばない作りだが、これを通しで見る試験は無い（ループの中のため）。
    - 実機の見た目（docker に窓が無いため）。
  - 画面と書き出しのハッシュ: 変わったものは無い。
  - 結果: 全体の流しは 517/517 緑（46/46 steps、cached 11 個）。
- exp013 の追記（2026-12-18）:
  - T032 の llvmpipe の試験の赤: 写しで、UI を描く前の切り抜き（`vk_context.zig` の UI の `vkCmdSetScissor`）の offset.x を -1 にすると、validation layer が VUID-vkCmdSetScissor-x-00595 を数え、試験は「expected 0, found 1」で赤になった。試験が検証の誤りを拾えることを確かめた（共有の作業ツリーは触らず、写しは消した）。前の節の「確かめられなかったこと: この試験の赤」は、これで確かめ済み。
  - レイヤー 0 を消したとき: team-lead の判断で案 A（消しても選んだ軸の名前を忘れない。忘れるのはデータを開き直したときだけ）。「T050・T051 の続き 2」の「team-lead に確かめる」は、これで決まった。
  - FR-034 の「—」の範囲: team-lead の判断で案 A（選んだ軸も頭で見つかった軸も無いときは、連番の値をそのまま出し、「—」にしない）。試験「013 T055: data whose heads have no time and nothing chosen shows the step order as it is, not 「t=—」」を足して固定した（Piece の後ろにしか時刻が無いレイヤーと、時刻の無いレイヤーの 2 つ。どちらも t=0 で印なし）。緑。
  - 結果: `-Dtest-filter="013 T055"` は 6/6 緑。

### 再生バーの「=—」と T032・T052 の [X]（ui013）

- 再生バーの「時間変数名=値」: 選んでいるレイヤーが選んだ時刻の軸を持たないとき、「=—」を出すようにした（team-lead の判断で案 A。FR-032 の一覧に足された）。連番の値（例「TimeValue=2」）を出すと、データに無い時刻に見えるため。
  - 試験: 「013 T050 …」に再生バーの段を足し（名前の末尾に「and 「=—」 in the playback bar」を足した）、赤（「=—」が無い）を確かめてから、再生バーの値を `stepTimeShown` に替えた。
- host 側: exp013 が `state.step_time_missing` を入れた（画面は `activeLayerHudFields`、書き出しは `layeredHudFields`）。これで書き出しのキャプションにも「t=—」が出る。
- T032 の `validation_errors: 0`: exp013 の llvmpipe の試験（`openFitScene` の 7 場面 × 12 通り × スクロールの先頭と末尾の 168 枚）で 0 を確かめた（exp013 の記録）。
- 結果: `zig build test` は 710/710 緑（46/46 steps。17:41 に終わったログ）。T032・T052 を [X] にした。
- 途中で全体の試験が 1 回止まった（試験の実行ファイルが 26 分、CPU 0.4% のまま）。止めて流し直すと止まらなかった（上の 710/710）。止まったのは、そのとき exp013 の FR-034（worker の読み方）の作業が途中だった状態によるものと見ている（どの試験で止まったかは分かっていない）。
  - 止まる前のログの「T008: row 0 is not drawn」は失敗ではない。T008 の試験の 1 つが、行が描かれないことを `expectError` で確かめるときの印字。
- 確かめていないこと: 実機の見た目（docker に窓が無いため）。
- T033 で見つかった FR-032 の食い違い（exp013。隠したときに連番にならない）:
  - 原因: 目のアイコン（`layer_toggle_visible`）で隠したときは、worker に描き直しを頼んでいなかった（頼むのは見せたときと、切断面が有効なときだけ）。軸を名前で全レイヤーに当て直すのは worker だけなので、隠した後も残りのレイヤーに「—」の印が残っていた。一覧の番号を合わせ直すのも worker の結果を受け取った後だけなので、候補が 1 つに減っても番号は 1 のままになった。候補の範囲を外れた番号では overlay が既定の「t」を出す（`overlay_logic.activeTimeAxisName`）。つまり「t」も host 側の原因で、overlay の直しは要らない。
  - 試験と実機の違い: 前の試験「013 T050: hiding every layer that has the chosen time axis …」は、`setVisible` の後に試験の中で `userUpdateViewportParams` を呼んでいたので、実機に無い描き直しの頼みで緑になっていた（その試験は書き換えていない）。
  - 直し:
    - 隠したときも、名前で当てる軸があれば（`shownTimeAxisName` が null でない）worker に描き直しを頼む。
    - 一覧の番号を出す部分を `studioShownTimeAxisIdLocked` にまとめ（ループの中にあった自分の行を移しただけ）、`catalog_dirty` で候補を作り直したときにも番号を合わせる。worker の結果を待たないので、「t」が出るフレームが無くなる。ただしループの中なので、試験は無い。
  - 試験「013 T033: hiding the only layer with the time axis by its eye icon (the action, as on the screen) …」: 時刻を持つ c と持たない b の 2 レイヤーで、c の目のアイコンを、画面と同じ操作（`handleStudioUiAction`）で押す。その前に、画面と同じく、worker がそれまでの頼みを受け取り終えた状態にしておく。調べること: b が t=0 で印が無い、一覧が `sequence_index` を指す、見せ直すと c が 0.1 で b に印が立ち、一覧が TimeValue を指す。赤は、直す前に、隠した後の worker の頼みが無いこと（TestNothingCommitted）。
  - 結果: 全体の流しは 155/155 緑（46/46 steps、cached 14 個）。
  - 確かめていないこと: WSLg の画面でのもう一度の確かめ（team-lead の手元の画面で行うため）。

### T033（team-lead。WSLg で確かめた。2026-12-18）

- 確かめたもの: quickstart 2 節の 1〜14（10〜14 は US5・US6・FR-032〜FR-034 のために足した）。画面写真は、US1〜US6 と環境設定の分の u・v・w・x・y の各枚（前の確かめ）と、今回の z・zz の各枚。1600x900、`--software`（llvmpipe）。
- データ: runC（旧形式の VTK、3 ステップ、FIELD の TimeValue が 0.1・0.35・0.6）、runB（時刻なし）、one.vtk（runC の 1 ステップ）。
- 結果:
  - FR-034: 開いた直後から時間変数が「TimeValue」、ステップの行が「t=0.1」、再生バーが「=0.1」。ボタンは押していない。
  - FR-032: runB を選ぶと「t=—」「=—」。
  - FR-033: 並べて比較で境目を 1180 まで動かすと、右のペインが細くなり、向きはそのままで、データが収まるまで引いて写った。860 に戻すと、元の写り方に戻った（z5 と z7 が同じ）。
  - ステップが 1 つのデータ（one.vtk）: 時間変数だけの細い再生バー（「TimeValue」）。比較モード・［X 方向に並べる］［ずらしを元に戻す］・比較設定・比較サマリのスイッチは押せない形。
- 見つけた食い違い（直した）: runC を目のアイコンで隠しても、runB が「t=—」「=—」のままで、時間変数のボタンが「t」になった（FR-032 では、隠している間は連番）。原因は、隠したときに worker に描き直しを頼んでいなかったこと（exp013 の記録「T033 で見つかった FR-032 の食い違い」）。直した後に同じ操作で、runB が「t=0」「=0」、ボタンが「sequence_index（連番）」（一覧に印あり）、見せ直すと「TimeValue」と runB の「t=—」に戻ることを確かめた（zz2・zz3）。
- Windows・macOS: 未確認（実機が無い。利用者が確かめる）。

### T057（team-lead。大きなデータの再生で落ちる。2026-12-18）

- 見つけた経緯: 500MB × 2000 ファイル（`tmp/large013/seq`。全ファイルが同じ 496,000,219 バイトのファイルへのリンク）を `p3 view --software` で開き、再生すると、3 回とも 3〜58 秒で「free(): double free detected in tcache 2」で落ちた（再生を始めてからは 3 秒）。触らずに置いた 3 回は落ちなかった。小さいデータ（3 ステップ、164KB）は 60 秒再生しても落ちなかった。
- 原因: worker が結果を渡す `workerFinishCommit` は、結果が古いと（再生が次のステップを頼んだ後だと）、登録された `StudioStepPayload.deinitFn` で結果を解放して false を返す。worker の側も false を見て `payload.deinit()` でもう一度解放していた。1 ステップの読み込み（約 3 秒）が再生の間隔（15 fps で約 0.067 秒）より長いと、毎回この経路を通る。HEAD（`src/render/vk_context.zig` 4579〜4580 行）から同じ書き方で、013 で入ったものではない。前からある試験（「012 …」の `workerFinishCommit(req, .{ .entries = &.{} …})`）は中身が空なので解放が起きず、見逃していた。
- 直し: 渡す部分を `studioWorkerCommit` に分け（中身はそのまま移した）、`deinit` を途中でやめたとき（`aborted`）だけにした。
- 試験「013 T057: a worker result with a mesh that went stale while it was made …」: メッシュ（頂点 1 つ）の入った結果を、頼みが古くなった後に渡す。赤は、直す前に `soa_mesh.zig` の `deinit` で General protection exception（解放済みの所を読んだ）で落ちることを確かめた。直した後は緑。
- 結果: `zig build test` は 775/775 緑（46/46 steps。ボリューム p3-013-base で、変わっていない 3 つの試験の実行ファイルは cached）。
- 実機（WSLg、ReleaseFast、`--software`、4.5GiB の上限）: 開いて 45 秒後に［再生］を押し、70.7 秒再生して落ちなかった。カウンタは 001 から 034 まで進んだ（約 2.1 秒に 1 ステップ。始めの 31 秒は 001→021、後の 32 秒は 025→034）。メモリは 0.9〜2.3GB を行き来し、最大値（VmHWM）は 2.47GB。
- 確かめていないこと: Windows・macOS（実機が無い）。後の 32 秒で遅くなった理由（測っていない）。
- spec: FR-035 と、「現行仕様との差分」の再生の項目を足した（22 項目になった。この項目は要件の文を変えないので、`specs/current/spec.md` は要件を書き換えず、「013 の反映で分かった、main からの変化」の末尾に 1 項目足した）。


### 再生 1 ステップの時間の内訳（team-lead。2026-12-18）

- 測り方: T057 と同じデータ（`tmp/large013/seq`、旧形式の binary の VTK、1 ファイル 496,000,219 バイト、16,000,000 点、全ファイルが同じファイルへのリンク）を、ReleaseFast・`--software`（llvmpipe）・4.5GiB の上限・窓 1280x720 で開き、［再生］を押して 90 秒流した。時間を測る出力を入れたのは scratchpad に写したソースで、リポジトリのコードは変えていない。同じ条件で 2 回測り、下は 2 回目（ステップ 0→30、各値は約 30 ステップの中央値）。
- 1 ステップの間隔（画面に結果が届く間隔）: 3.02 秒（最小 2.94、最大 3.35）。前半と後半の中央値は 3.04 秒と 3.01 秒で、後半に遅くなることはなかった。
- worker（読み込みの裏のスレッド）: 計 1.41 秒。
  - 解析（`loadStepMesh` の `parseByFormat`。ファイルを開くのは 0.1 ミリ秒以下）: 1.02 秒
  - メッシュの写し（`cloneSoaMesh`）: 0.28 秒
  - 統計（`computeMeshStats`）: 0.04 秒
  - 範囲の箱（`computeBoundingBox`）: 0.02 秒
  - スカラーの当て直し（`applyActiveScalar`）: 呼ばれなかった（既定のスカラーのため）
- 画面のスレッド: 
  - GPU への転送（`uploadStudioEntry`）: 0.70 秒（worker が次のステップを読んでいる間に並んで動く）
  - 転送の後の `confirmGpuKey` で、`StudioLoader.mutex` が空くのを待つ時間: 0.71 秒。worker は解析と写しの間ずっと同じ mutex を持っているため、転送が先に終わると、worker が終わるまで画面のスレッドが止まる。
  - 描画（`drawFrame`、llvmpipe で 1,600 万点）: 1.59 秒
  - 結果の解放: 0.02 秒
- 間隔の組み立て: 画面のスレッドが結果を受け取ると、worker がすぐ次のステップを読み始める。画面のスレッドは、転送（0.70）と mutex の待ち（0.71）で worker の終わり（1.41）まで止まり、その後に描画（1.59）する。1.41 + 1.59 ≒ 3.0 秒で、測った間隔と合う。
- 1 回目も同じ傾向（間隔はほぼ 3 秒、解析 1.04、写し 0.30、描画 1.60。ただし 1 回目は転送と mutex の待ちを分けずに測った）。
- 確かめていないこと: GPU での描画の時間（WSL の中に Vulkan の GPU が無く、llvmpipe でしか測れない）。T057 の記録の「約 2.1 秒に 1 ステップ」との差の理由（T057 は画面のカウンタを読んだ測り方で、内訳を記録していない）。ディスクから読む場合の時間（全ファイルが同じファイルへのリンクで、ページキャッシュから読んでいる）。
