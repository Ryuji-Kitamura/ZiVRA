# Data Model: パネルの整理と環境設定（013）

すべて UI のスレッドだけで変わる状態。保存はしない（起動の間だけ）。

## 1. 足す・変える型（`src/ui/ui_state.zig`）

### 1.1 `Transient`

- 足す: `dropdown: DropdownKind`。
- 消す: `settings_card`（環境設定の画面に置き換える）。
- そのまま: `none`・`menu`・`fps_popup`・`help_card`・`tooltip_pinned`。
- 決まり: 今と同じく、一時的に開くものは多くて 1 つ。モーダルを開くと閉じる。

### 1.2 `DropdownKind`（新しい型）

- `scalar`: 右パネルの「変数」。項目は `UiSnapshotState.scalar_choices`（先頭は既定）。
- `time_axis`: 再生バーの時間変数。項目は `UiSnapshotState.time_axis_choices`、最後の行に「時間の候補を探す」。

### 1.3 `PrefsCategory`（新しい型）

- `general`・`display`・`playback`・`shortcuts`。

### 1.4 `StudioOverlay` のフィールド

- 足す: `preferences_open: bool`、`prefs_category: PrefsCategory`、`prefs_scroll: f32`。
- 消す: `display_panel_open`・`variables_panel_open`（本番では立たない。試験だけが立てる）。
- 変える: `PanelScroll.left_sections`（節の開閉）を消す。`left_offset`・`right_offset` は残す。
- `closeTopModal` の順: 書き出しの結果 → ピッカー → 書き出しの画面 → 環境設定の画面。環境設定の画面と書き出しの画面・ピッカーは同時に開かない（環境設定の画面の間はメニューの命令が効かない。今の `modal_open` の門と同じ）。

### 1.5 `UiAction`

- 足す: `open_preferences: PrefsCategory`、`prefs_select_category: PrefsCategory`、`open_dropdown: DropdownKind`。
- 消す: `set_representation`（GUI からは出さない。`research.md` 1.2）。
- 使い方を変える: `layer_set_opacity` は、ボタンの 4 つの値のほかに、スライダーの値（0.05〜1.0、`layer_manager.clampOpacity`）も運ぶ。`layer_set_representation` は右パネルから出す。
- そのまま使う: `set_active_scalar`・`set_time_axis`・`scan_time_sources`・`set_theme`・`set_background_preset`・`set_fps`・`toggle_loop`・`toggle_compare_hud`・`layer_set_color_mode`・`layer_set_tint`・`layer_nudge_offset_x`・`set_comparison_layout`・`set_color_scale_mode`・`apply_common_scalar`・`layers_auto_space_x`・`layers_reset_offsets`（呼び名は今の型のまま）。

## 2. 部品とツールチップの対応（`help_texts.HelpTopic`）

今のパネルの 14 個の説明（`help_texts.zig` の `representation`〜`find_time_candidates`）は消さず、部品に重ねたときに出す。

- 左パネル: 比較の表示 → `layer_mode`。カラー範囲 → `color_scale`。［共通の変数を適用］→ `apply_common_variable`。位置調整の X のずらし → `x_offset`。
- 右パネル: 表示モード → `representation`。変数 → 今は説明が無い（013 でも足さない）。カラー → `color_mode`。不透明度 → `opacity`。点の大きさ・線幅 → `point_size`・`line_width`。断面のスイッチ → `slice`。カラーマップ → `colormap`。解析・集計の比較サマリ → `comparison_table`。
- 再生バー: 時間変数のドロップダウン → `time_variable`。その中の「時間の候補を探す」の行 → `find_time_candidates`。fps の「？」（`playback_fps`）は今のまま。
- 足す: `left_panel`・`right_panel`（見出しの「？」。パネル全体の説明）。

## 3. 右パネルの「点と線」の押せる・押せない

- 選んでいるレイヤーの表現が `.surface` のときは Disabled。`.auto`・`.wireframe`・`.points` のときは押せる。
- 太い線を描けない GPU では、今と同じく線幅は「1 px 固定」で Disabled。

## 4. 013 版 `ui_shell.qnt` と実装の対応（表の試験）

- `CmdSettings` → `open_preferences(.general)`。開くと `Transient` は `none`、`tooltip` は空。
- 環境設定の画面の Esc・×・外を押す → 閉じる（1 層だけ）。環境設定の画面の中の「？」は `child_tip`。
- ドロップダウンを開く → 他の一時的なもの（メニュー・fps のポップアップ・留めた説明）を閉じる。モーダルの間は開かない。
- ドロップダウンの外を押す・Esc → ドロップダウンだけ閉じる。
- 部品に重ねたときのツールチップ → `tooltip.hover`。モーダルの間は、モーダルの中の部品だけ。
- `CmdPanels`（Ctrl+B・［表示］メニューの「左のパネル」「右のパネル」・パネルの帯のボタン）→ パネルの入り切りと同時に、一時的なもの（メニュー・ドロップダウン・fps のポップアップ・留めた説明・重ねた説明）をすべて閉じる（2026-12-18 に足した。FR-029）。

## 5. 呼び名（`src/ui/overlay_texts.zig`）

- 左パネルの見出し: 「データ」→「データ・レイヤー」。
- 右パネルの見出し: 「表示・解析設定」→「インスペクタ・解析」。
- 右パネルの節: 「選択中のレイヤー設定」「断面」「解析・集計」。
- 左パネルの節: 「位置調整」「比較設定」。
- 「共通・レイヤーごと」→「カラー範囲: 共通・個別」。「共通の変数を当てる」→「共通の変数を適用」。
- 環境設定の画面の題: 「環境設定」。分類: 「一般」「表示」「再生」「ショートカット」。
- 「表示」メニューに「比較サマリを表示」。
