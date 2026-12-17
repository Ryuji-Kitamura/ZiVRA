# Data Model: 画面の配置の作り替えと「?」の説明（`011-ui-redesign`）

**Date**: 2026-12-14 | **Plan**: `specs/011-ui-redesign/plan.md`

型の名前は案で、要件ではない（現行仕様の規則 3）。どの型も、起動の間だけメモリに持ち、ファイルに保存しない（spec の Assumptions。表示のオン・オフは次の起動に持ち越さない）。

---

## 1. 窓の区分（`src/ui/shell_layout.zig`）

### 1.1 `ShellInput`

| 項目 | 型 | 意味 |
|---|---|---|
| `width_px`・`height_px` | `u32` | 窓の物理の大きさ（スワップチェーン） |
| `ui_scale` | `f32` | 拡大率（UI-025。ホストが丸め済み） |
| `left_open`・`right_open` | `bool` | 左右のパネルの開閉（既定はどちらも `true`） |
| `timeline_shown` | `bool` | 再生の帯を出すか（データがあり、共通タイムラインのステップが 2 以上） |

### 1.2 `ShellLayout`（論理ピクセル。`computeShell(ShellInput)` が返す）

| 項目 | 意味 |
|---|---|
| `menu_bar` | 上端の帯。高さ 28 |
| `toolbar` | メニューの帯の下。高さ 44 |
| `left_panel` | `?Rect`。閉じているときは `null`。`scene` の左に並べる |
| `right_panel` | `?Rect`。閉じているときは `null`。`scene` の右端に重ねる |
| `scene` | 3D 表示の領域（論理）。左のパネルの開閉でだけ変わる |
| `scene_visible` | 3D 表示の見えている部分（論理）。`scene` から右のパネルの幅を除いたもの |
| `timeline` | `?Rect`。`scene_visible` の下端から 14 上に重ねる |
| `timeline_compact` | `bool`。`scene_visible` の幅が 470 未満のとき、再生の帯を詰めた形（高さ 88）にする |
| `status_bar` | 下端の帯。高さ 24 |
| `toolbar_compact` | `bool`。ツールバーをアイコンだけにするか（論理の幅 800 未満） |

寸法と丸めの規則は `contracts/screen-layout.md` 2・4 節。

### 1.3 `PixelRect`（`sceneRectPx`・`sceneVisibleRectPx(ShellLayout, ui_scale)` が返す）

- `x`・`y`・`w`・`h` は物理ピクセルの整数（`u32`）。`w`・`h` は 1 以上。
- GUI の viewport・scissor・縦横比・［全体表示］・ペインの分割・パンの高さ・「3D 表示の大きさ」の書き出しは、すべて `sceneRectPx`（`scene`）の同じ 1 つの値を使う（Q7 は案 A（利用者の答え、2026-12-14）。`research.md` 2・3 節）。`sceneVisibleRectPx` は、3D の上に重ねる部品（ギズモ・凡例・比較表・トースト・再生の帯・案内・ペインのラベル）の置き場だけに使う。

不変条件:

- `menu_bar`・`toolbar`・`left_panel`・`scene`・`status_bar` は互いに重ならず、窓の中に収まる（論理の大きさが 800x600 以上のとき）。`right_panel` は `scene` の中の右端にある。
- 論理の大きさが 800x600 以上なら、`scene_visible` は幅 320・高さ 240 以上（FR-025）。

---

## 2. メニューとキー（`src/ui/menu_model.zig`）

### 2.1 `MenuId`

`file`・`edit`・`view`・`help`（左から）。

### 2.2 `Command`（メニューの項目とキーが引く命令）

| 命令 | メニュー | Linux・Windows | macOS | 区分 |
|---|---|---|---|---|
| `open_file` | ファイル | Ctrl+O | ⌘O | 実行 |
| `open_folder` | ファイル | Ctrl+Shift+O | ⇧⌘O | 実行 |
| `export_media` | ファイル | Ctrl+E | ⌘E | 実行（データが無いとき Disabled） |
| `open_settings` | ファイル | Ctrl+, | ⌘, | 実行 |
| `quit` | ファイル | Ctrl+Q | ⌘Q | 実行 |
| `reset_view` | 編集 | なし | なし | 実行（データが無いとき Disabled） |
| `undo_layer_removal` | 編集 | Ctrl+Z | ⌘Z（Ctrl+Z も受け付ける） | 実行（戻せる物が無いとき Disabled） |
| `toggle_left_panel` | 表示 | なし | なし | オン・オフ |
| `toggle_right_panel` | 表示 | なし | なし | オン・オフ |
| `toggle_side_panels` | （メニューの項目は無く、「左のパネル」の横に表記） | Ctrl+B | ⌘B | 実行 |
| `toggle_gizmo` | 表示 | なし | なし | オン・オフ |
| `toggle_colorbar` | 表示 | なし | なし | オン・オフ |
| `toggle_grid_floor` | 表示 | なし | なし | オン・オフ |
| `toggle_bounds_box` | 表示 | なし | なし | オン・オフ |
| `toggle_fullscreen` | 表示 | F11 | F11 | オン・オフ |
| `open_background` | 表示 | なし | なし | 実行（設定カード） |
| `show_shortcuts` | ヘルプ | なし | なし | 実行 |
| `show_about` | ヘルプ | なし | なし | 実行 |

- `commandForKey(key, codepoint, mods, os) ?Command`: 英字は大文字・小文字を同じに扱う。macOS は `mods.super`、ほかは `mods.ctrl` を見る。Alt を押しているときは引かない（Alt+F4 は OS が扱う）。
- `shortcutLabel(cmd, os) []const u8`: メニューに添える表記。

### 2.3 `MenuState`（overlay が持つ）

| 項目 | 型 | 意味 |
|---|---|---|
| `open` | `?MenuId` | 開いているメニュー |
| `hover_item` | `?usize` | カーソルの下の項目 |

---

## 3. 表示のオン・オフ

### 3.1 `DisplayConfig` に足す項目（`src/render/vk_context.zig:104`）

| 項目 | 型 | 既定 | 使う所 |
|---|---|---|---|
| `show_grid_floor` | `bool` | `false` | GUI の画面・GUI の書き出し・CLI・MCP |
| `show_bounds_box` | `bool` | `false` | 同上 |

`DisplayConfig` は GUI・CLI・MCP・書き出しが共有するので、3 つの入口で同じ値の決まりになる。

### 3.2 `ShellView`（GUI の画面だけのオン・オフ。overlay とホストが持つ）

| 項目 | 型 | 既定 |
|---|---|---|
| `left_open`・`right_open` | `bool` | `true` |
| `show_gizmo` | `bool` | `true` |
| `show_colorbar` | `bool` | `true` |
| `fullscreen` | `bool` | `false` |

書き出しの HUD（EXP-005 の 3 つのトグル）とは別。CLI・MCP には持たない。

- 持ち主: `ShellView` は overlay（`StudioOverlay`）だけが持つ。`vk_context.zig` は自分の写しを持たず、overlay の関数（`shellView()` など。命名は実装で）で読む（`ShellInput` を作るとき、ギズモ・カラーバーを描くかを決めるとき、Ctrl+B・「表示」メニューの命令を実行するとき）。変えるのも overlay の関数を通す（`setLeftOpen` など）。2 か所に持って食い違うことを防ぐため。`fullscreen` だけは、OS の窓が受け付けたかで決まるので、`setFullscreen` が `true` を返したときに `vk_context.zig` が overlay の関数で書き込む。

### 3.3 `SceneGuides`（`src/render/scene_guides.zig`）

- 入力: 範囲（`soa.BoundingBox`。`recordDrawCommands` の `view_bbox` = `unionVisibleBBox`。ずらし込み、断面の前）、`show_grid_floor`、`show_bounds_box`、背景の色。
- 出力: 線の並び（世界座標の両端・色・不透明度）。
  - 境界ボックス: 12 本。色は背景が暗いとき 0.70、明るいとき 0.35 の灰色、不透明度 0.9。
  - グリッド床: X・Z それぞれ多くても 41 本。同じ灰色、不透明度 0.35。
- 「背景が暗い」は、背景の色の相対輝度が 0.5 未満。
- 範囲が無効・大きさが 0 のときは、空の並び。

---

## 4. UI の描画の区切り（`src/ui/studio_overlay.zig`・`src/render/vk_context.zig`）

### 4.1 `UiDrawSegment`

| 項目 | 型 | 意味 |
|---|---|---|
| `first_vertex` | `u32` | 頂点の並びの中の始まり |
| `vertex_count` | `u32` | 頂点の数 |
| `clip` | `?PixelRect` | 切り抜きの矩形（物理）。`null` は窓全体 |

- `buildVertices` の形（引数と、頂点の並びを返すこと）は今のまま変えない。呼ぶ所（今の試験を含む）を直さずに済ませるため。区切りの並びは、別の関数（`drawSegments()`。命名は実装で）で渡す。返すのは、最後の `buildVertices` で作った区切りで、次の `buildVertices` まで使える。パネルの中身は、パネルの内側の矩形で切り抜く区切りにする。区切りを作らなかったときは、`clip = null` の 1 区切り（頂点の全部）。
- `recordDrawCommands`（`vk_context.zig:2465`）は区切りごとに `vkCmdSetScissor` してから描く。区切りが 1 つ（`clip = null`）なら、今と同じ 1 回の描画。

### 4.2 `PanelScroll`

| 項目 | 型 | 意味 |
|---|---|---|
| `left_offset`・`right_offset` | `f32` | 論理ピクセルのスクロールの量。中身の高さ − 見える高さ を上限に丸める |
| `left_sections` | `[3]bool` | 「データ」「レイヤー (N)」「変数」の節の開閉（既定はすべて開く） |

ホイールはカーソルの下のパネルをスクロールする。パネルの外のホイールは今と同じくズーム。

---

## 5. 説明書き（`src/ui/help_texts.zig`）

### 5.1 `HelpTopic`

付け先ごとの値（`contracts/help-texts.md` の一覧と同じ並び）。各値は、見出し（部品の名前）と文面（120 文字以内）を持つ。

### 5.2 `TooltipState`（overlay が持つ）

| 項目 | 型 | 意味 |
|---|---|---|
| `hover` | `?HelpTopic` | カーソルが乗っている「?」 |
| `pinned` | `?HelpTopic` | 押して出したままにしている「?」（パネル・ツールバー・再生の帯のもの。`Transient` の `tooltip_pinned`） |
| `child_tip` | `?HelpTopic` | 設定カード・モーダルの中で、押して出したままにしている「?」（6 節） |

- 出すのは `child_tip`、無ければ `pinned`、無ければ `hover`。同時に 1 つ（FR-021）。
- `hover` は、モーダルを開くとき・書き出しを始めるとき・親（設定カード・モーダル）を閉じるときに、その場で `null` にする。カーソルが動く出来事を待たない（待つと、閉じた後の画面に前の説明書きが 1 フレーム残る）。`ui_shell.qnt` の `hoverOwnerInv`。
- 置き場所: 「?」の右下に出し、窓からはみ出すときは左・上へ折り返す。幅は論理 280、文字 12px、折り返しは文字の送り幅で行う（`contracts/help-texts.md` 1 節）。

---

## 6. 開いている物の排他（FR-028）

### 6.1 `Transient`（同時に 1 つだけ）

`none`・`menu`（`MenuId` つき）・`fps_popup`・`settings_card`・`help_card`（ショートカット一覧・p3 について）・`tooltip_pinned`（パネル・ツールバー・再生の帯の「?」を押して出したもの）。

- モーダルは、ピッカー・書き出しの設定・書き出し中・完了・失敗のどれか 1 つ。ただし、書き出しの設定の上にフォルダのピッカーが重なる状態（`picker_over`。書き出しの設定の［フォルダを選択］で開く）がある。このとき、いちばん上はピッカー。
- カード・モーダルの中の「?」を押して出した説明書きは、`Transient` に入れず、そのカード・モーダルの子として持つ（`child_tip`）。spec の FR-028（利用者の答え、2026-12-14）のとおり、親と同時に開いていてよく、親を閉じると消える。
  - 親になるもの: 設定カード（`Transient` の `settings_card`）、ピッカー・書き出しの設定（モーダル）。

### 6.2 遷移

| 出来事 | `Transient` | モーダルとその中の説明書き |
|---|---|---|
| どれかを開く | 開いた物になる（前の物は閉じる） | モーダルが開いている間は開けない |
| モーダルを開く（ピッカー・書き出し） | `none` | 開く（`child_tip` は無し） |
| 設定カード・モーダルの中の「?」を押す | 変わらない（設定カードは開いたまま） | `child_tip` が出る（もう一度押すと消える） |
| 設定カードの中の、説明書きの外を押す | 変わらない（設定カードは開いたまま） | `child_tip` だけ消える。押した所が部品なら、その部品は今と同じに動く |
| モーダル（ピッカー・書き出しの設定）の中の、説明書きの外の部品や文字の欄を押す | 変わらない（`none` のまま） | `child_tip` だけ消える（設定カードの行と同じ扱い）。部品・文字の欄は今と同じに動く |
| 説明書きを出したモーダルで、スクリム（カードの外）を押す | 変わらない | 1 回目は `child_tip` だけが消え、モーダルは開いたまま（利用者の答え、2026-12-14）。`child_tip` が無いときにスクリムを押すと、今と同じくモーダルを閉じる（UI-008） |
| 書き出しの設定の［フォルダを選択］ | 変わらない | 書き出しの設定の上にピッカーを開く（`picker_over`）。書き出しの設定の `child_tip` は消える |
| 外を押す（開いている物の外） | `none`（`child_tip` も消える）。押した所が部品なら、その部品は今と同じに動く。何も無い 3D 表示を押したときは閉じるだけ（今の FPS のポップアップと同じ。`studio_overlay.zig:2671-2682`） | `child_tip` があれば消える |
| Esc（文字を打っている間） | 変わらない | 文字の入力をやめるだけで、`child_tip` もモーダルも閉じない（今のコードと FR-013。`ui_shell.qnt` の `ESC_TEXT_FIRST`） |
| Esc（文字を打っていない間） | `child_tip` があれば、それだけを消す。無ければ、`Transient` が `none` でなければ `none` | `Transient` が `none` のとき: `child_tip` があれば消す。無ければ、いちばん上のモーダルを閉じる（今と同じ。`picker_over` のときはピッカーを先に閉じ、書き出しの設定は開いたまま。今の `closeTopModal`） |
| 何も開いていない Esc | 変わらない | 変わらない（アプリを終えない。UI-018） |

- 書き出し中（008 の `exporting`）は、どれも開けない（今と同じく入力を書き出しの操作として扱わない）。書き出し中のカードに「?」は無い。
- どの遷移も、描き直しを立てる（003 の `uiRedrawConsistencyInv` と同じ）。
- Quint のモデル（`ui_shell.qnt`）の状態と不変条件は plan の「Quint のモデルの要否」。この表の行は、モデルの遷移と 1 対 1 に対応する（T063 で照らす）。

---

## 7. 状態の帯（`src/ui/studio_overlay.zig` の `UiSnapshotState` に足す）

| 項目 | 型 | 意味 |
|---|---|---|
| `activity` | `enum { ready, loading, exporting }`（既定 `.ready`） | 「準備完了」「読み込み中」「書き出し中」（`research.md` 7 節）。`exporting` の間は、書き出し中の画面のスクリムの下に帯とパネルも描く |
| `memory_mb` | `?u32`（既定 `null`） | プロセスの常駐メモリ（MB、切り捨て）。`null` は「—」 |
| `gpu_name` | `[]const u8`（既定 `""`） | `VkContext.deviceName()` |

`src/platform/process_memory.zig` の `residentBytes() ?u64` が値を返す（OS ごとの方法は `research.md` 7 節）。

3 項目に既定値を持たせるのは、`UiSnapshotState` を作っている今の試験とコードを直さずにコンパイルを通すため。

---

## 8. 書き出しの HUD の配置（`src/ui/export_hud_layout.zig`）

- `computeExportHudLayout(state) ExportHudLayout`: 今の `computeLayout` の式のうち、`gizmo_box`・`gizmo_center`・`scalar_card`・`compare_card` と、その計算に使う値を、式を変えずに移したもの。
- 描く関数: 今の `emitScalarCard`・`emitGizmo`・`emitCompareSummaryCard`・`emitSideBySideOverlay`・`emitHudCaption` の中身を、`ExportHudLayout` を取る書き出し専用の関数として残す（`research.md` 1 節）。
- `buildExportHudVertices` は、この配置と書き出し専用の関数だけを使う。
- 不変条件: 同じ `UiSnapshotState` から作る書き出しの HUD の頂点は、この feature の前と同じ（`research.md` 1 節）。

---

## 9. 書き出しのモーダルのタブ（`src/ui/studio_overlay.zig`）

- `ExportTab`: `still`（PNG・JPG・PPM・SVG）・`animation`（APNG・GIF・アニメSVG・連番PNG）・`video`（MP4・WebM・MKV）。`ExportFormat.kind()` の 3 つ（`video_exporter.zig:47`）と同じ分け方。
- 表示するタブは、選んでいる形式（`ExportSettings.format`。009 の記憶のまま）から決まる。タブを別に覚える項目は足さない。
- タブを押すと、`ExportSettings.format` をそのタブの最初の形式（`still` は PNG、`animation` は APNG、`video` は MP4）にする（Q9 は案 B（利用者の答え、2026-12-14））。今のタブ（選んでいる形式の `kind()` と同じタブ）を押したときは、何も変えない（同じ日の答え）。形式を変えたときの、形式ごとの設定の扱いは、今の形式のボタンを押したときと同じ（009）。
- 選んでいるタブの形式は、すべて同時に並べる（UI-024 の読み方。spec の差分）。
- 選べる形式は今と同じ 11 個（PPM を含む）。

---

## 10. 縦横比を見る距離（`src/render/camera.zig`、FR-032）

- `fitScale(aspect: f32, fov_y_rad: f32) f32`: 倍率 k(a)。a ≥ 約 0.9626（45° のとき）で 1.0、それより縦長で 1 より大きい。a が有限でない・0 以下のときは 1.0（今の `viewProjMatrix` の扱いと同じく、壊れた値で落ちない）。
- `fitToBoundsAspect(bbox, preset, aspect)`・`fitBoundsKeepOrientationAspect(bbox, aspect)`・`applyPresetAspect(bbox, preset, aspect)`: 今の関数の距離に k(a) を掛けたもの。`min_dist`・`max_dist` は今のまま（対角線から決まる）。
- 不変条件: a ≥ 0.9626 では、今の関数とビットまで同じ `OrbitCamera` を返す。
- 縦横比の求め方: 描く領域。並べて比較では、`computeComparisonPanes` のペインの中のいちばん小さい `w ÷ h`。
- GUI のカメラと一緒に `fit_aspect: ?f32`（最後に視点を合わせたときの縦横比。合わせていなければ `null` で倍率 1）を持つ。GUI の書き出しは距離に `fitScale(書き出し) ÷ fitScale(fit_aspect)` を掛ける（plan の Design 1.1）。
