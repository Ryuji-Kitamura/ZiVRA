# Contract: 表示の拡大率（`008-export-progress-ui-scale`）

**Spec**: `specs/008-export-progress-ui-scale/spec.md`（FR-007〜FR-011、UI-025、UI-007、UI-021）

**型**: `data-model.md` の 2 節

---

## 1. 窓（`src/platform/window.zig`）

### 1.1 `PlatformWindow.contentScale() f32`

- 窓が今ある画面の、論理ピクセルに対する物理ピクセルの倍率を返す。範囲には収めない（収めるのは呼ぶ側）。
- Win32: 窓の DPI ÷ 96。窓を作ったときに `GetDpiForWindow` で読み、`WM_DPICHANGED` で更新する。`GetDpiForWindow` が無い環境では、システムの DPI を使う（今の初めの大きさの決め方と同じ）。
- macOS: `backingScaleFactor`。
- X11・その他: 1.0。

### 1.2 拡大率の変化（FR-010）

- Win32 の `WM_DPICHANGED`: OS が示す矩形（`lParam`）に `SetWindowPos` で合わせ、新しい DPI（`wParam` の下位 16 ビット）を保持し、`redraw_requested` を立てる。大きさの変化は、今までどおり `WM_SIZE` から `resize` のイベントで届く。
- macOS: `backingScaleFactor` が変わったとき（今も追っている）に、`redraw_requested` を立てる。
- `InputEvent` の種類は足さない。

### 1.3 変えないこと

- ポインタの座標、`framebufferSize`、`resize` のイベントの値は、物理ピクセルのまま。
- 初めの窓の大きさの決め方。

---

## 2. overlay（`src/ui/studio_overlay.zig`）

### 2.1 入力

- `UiSnapshotState.ui_scale: f32 = 1.0`。GUI は `clampUiScale(win.contentScale())` を入れる。
- `UiSnapshotState.width`・`height` は物理ピクセル。

### 2.2 出力（`buildVertices`）

- `UiVertex.pos_px`: 物理ピクセル。
- `UiVertex.params` の半幅・半高・角丸、影（モード 6）の `uv`: 物理ピクセル。
- 文字（モード 1）: `round(px × ui_scale)` の大きさでラスタライズしたグリフ。四隅の座標は整数の物理ピクセル（UI-007・UI-021）。
- 細い矩形（論理の太さが 2 未満。区切り線・キャレット）: 太さは `max(1, round(太さ × ui_scale))` 物理ピクセル。位置は整数の物理ピクセル。
- ヘアラインの輪を付ける矩形: 端を整数の物理ピクセルにそろえる（`ui_scale` が 1.0 でないとき）。
- 並べて比較の区切り線: 描画と同じ物理の大きさで分け方を計算した位置に置く（3D のビューポートの境界と一致する）。
- アイコン（モード 4）: 物理の箱（中心と大きさを `ui_scale` 倍したもの）から作る。`params.x`（縁を外へ押す量）は 0.5 物理ピクセルのまま。線の太さは「1.0 のときの太さから縁の分を除いたもの」の `ui_scale` 倍に、縁の分を足したものになる。
- レイアウト: 論理の画面（`width / ui_scale` × `height / ui_scale`）で今の計算をした結果を、`ui_scale` 倍したもの。各部品（ボタン・カード・行・スライダーなど、当たり判定を持つものと枠）の矩形は、拡大率 1.0 のときの `ui_scale` 倍と、誤差 1 物理ピクセル以内で一致する（SC-008-4）。
- 文字の幅で決まる位置（中央寄せ、キャレット、右寄せの列、ボタンの中のアイコン、省略の切れ目）: 実際に描く大きさの文字の幅で決める。1.0 のときの `ui_scale` 倍とは、数ピクセル違うことがある。
- `ui_scale == 1.0`: 008 の前と同じ頂点（SC-008-5）。

### 2.3 当たり判定

- `isPointerOverUi`・`handlePointerDown`・`handlePointerMove`・`handlePointerUp`・`handleScroll` は、物理ピクセルの座標を受け取り、入口で `ui_scale` で割る。
- 描いた部品の矩形（物理）の中の点は、その部品に当たる（FR-009）。
- ホイールの量（`delta_steps`）は変えない。

### 2.4 書き出しの HUD（FR-011）

- `buildExportHudVertices` は、`state.ui_scale` の値に関係なく 1.0 で作る。
- GUI の拡大率が 1.0 でも 1.25 でも、同じ設定の書き出しは画素が一致する（SC-008-6）。

### 2.5 拡大しないもの

- 3D の点の大きさ・線幅（表示設定カードの値）。
- 並べて比較のペインの分け方（物理の描画先の大きさから決める。今と同じ）。
- 書き出すファイルの大きさ（窓の物理ピクセル。今と同じ）。

---

## 3. 描画（`src/render/vk_context.zig`）

- `RenderParams.ui_scale: f32 = 1.0`。
- `recordDrawCommands` は、`UiPushConstants.hairline_px` に `max(1, round(ui_scale))` を入れる。
- 画面の描画: 窓の拡大率を渡す。
- オフスクリーンの描画（書き出し・CLI・MCP・試験）: 既定の 1.0。008 の前と同じ画素になる。
- shader（`shaders/ui.vert`・`ui.frag`）は変えない。

---

## 4. 範囲（`src/ui/ui_scale.zig`）

- 扱う範囲は `1.0..4.0`。1.0 未満・NaN・0 以下は 1.0、4.0 を超える値は 4.0。
- 例: DPI 96 → 1.0、120 → 1.25、144 → 1.5、192 → 2.0、480 → 4.0（5.0 を収める）。
