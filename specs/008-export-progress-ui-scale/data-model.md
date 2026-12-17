# Data Model: 書き出しの進み具合と表示の拡大率（`008-export-progress-ui-scale`）

**Spec**: `specs/008-export-progress-ui-scale/spec.md`

この文書は、008 で足す・変える型と状態を書く。差分に書かない型は、今のまま変わらない。型の名前は案で、実装のときにリポジトリの命名に合わせて決める。

---

## 1. 書き出しの進み具合（EXP-017）

### 1.1 `ExportProgress`（`src/export/video_exporter.zig`）

書き出しを呼んだ側へ知らせる、進み具合の 1 回分。

- `frames_done: u32`: 書き込み側へ渡し終えたフレームの数。`0..frames_total`。
- `frames_total: u32`: 全体のフレームの数。静止画は 1。
- `stage: ExportStage`: 段階。
  - `frames`: フレームを描いている。
  - `finishing`: 最後のフレームを渡し終え、ファイルの仕上げを待っている（US1 の受け入れシナリオ 3）。

守ること。

- 1 回の試行（1.4）の中で、`frames_done` は減らない。
- `stage == finishing` のとき、`frames_done == frames_total`。

### 1.2 `ProgressHook`（`src/export/video_exporter.zig`）

- `ctx: *anyopaque`: 呼び出し側の状態。
- `func: *const fn (ctx: *anyopaque, progress: ExportProgress) void`: 進み具合を受け取る関数。エラーを返さない。
- 置き場所: `ExportConfig.progress: ?ProgressHook = null`。
  - `null`（CLI・MCP・今の試験）: 補助スレッドを作らず、今と同じ順で同期に書く（FR-005）。
  - `null` 以外（GUI）: 書き込みと仕上げを補助スレッドで行い、主スレッドは `func` を呼び続ける。
- 呼ぶ契機と間隔は `contracts/export-progress.md` に書く。

### 1.3 フレームの受け渡し（`src/export/video_exporter.zig` の内部）

主スレッドと補助スレッドの間の、長さ 1 の待ち行列。

- `slot: ?[]u8`: 渡した RGBA の 1 フレーム。持ち主は、取り出すまで待ち行列、取り出した後は補助スレッド。
- `no_more: bool`: 主スレッドが最後のフレームを渡し終えた。
- `stop: bool`: 主スレッドが中断を求めた（描画の失敗）。
- `exited: bool`: 補助スレッドが、自分の最後の処理として立てる。主スレッドは、これが立ってから join する。
- `outcome`: 補助スレッドの結果。成功（書いたバイト数、使ったエンコーダと ffmpeg）、切り替え（`FallbackReason`）、エラーのどれか。
- 排他: `std.Io.Mutex` と `std.Io.Condition`（既存の `StudioLoader` と同じ型）。
- メモリの上限: 同時に生きるフレームは、待ち行列の 1 枚と、補助スレッドが書いている 1 枚の、多くても 2 枚。今は 1 枚。3840x2160 では 1 枚が約 33MB、上限の 7680x4320 では約 133MB。

### 1.4 書き出しの状態（主スレッドから見たもの）

`export_progress.qnt` の `Phase` と同じ。

- `Idle`: 書き出していない。
- `Frames`: フレームを描いて渡している。
- `Finishing`: 渡し終え、補助スレッドの終わりを待っている。
- `Aborting`: 失敗に気づき、補助スレッドの終わりを待っている。
- `Done`: 結果（成功・失敗）が決まった。

遷移。

- `Idle → Frames`: 「書き出し中...」のフレームを出した後（EXP-007）。
- `Frames → Finishing`: 最後のフレームを渡した。
- `Frames / Finishing → Aborting`: 補助スレッドが書き込みの失敗を知らせた、または描画に失敗した。
- `Finishing → Done（成功）`: 補助スレッドが終わり、失敗が無く、カードに「全体 / 全体」を描き終えている。
- `Aborting → Frames（やり直し）`: 動画の書き込みの失敗で、連番PNG への切り替えが許されているとき（今の `ffmpeg_failed` と同じ）。`frames_done` は 0 に戻る。試行が変わる。
- `Aborting → Done（失敗）`: 上のほか。

### 1.5 `ExportProgressView`（`src/ui/studio_overlay.zig`）

進み具合のカードを描くための入力。

- `frames_done: u32`・`frames_total: u32`・`stage`: 1.1 と同じ。
- `spinner_tick: u32`: 動き続ける印の向き。時計から決める（100 ミリ秒ごとに 1 進む）。試験では値を直接渡す。

カードの中身。

- 見出し: `frames` のとき「書き出し中...」、`finishing` のとき「仕上げ中...」。
- 進捗バー: 幅の割合は `frames_done / frames_total`。`finishing` では満ちたまま。
- 数: 「12 / 60 フレーム」。数字は等幅（`tabular_nums`）。
- 動き続ける印: 8 本の短い線を円に並べ、`spinner_tick` の位置から順に薄くする。今の頂点の種類（`emitOrientedLine`）だけで描く。shader は変えない。

### 1.6 描き直しの間隔（`src/render/vk_context.zig` の純粋関数）

- `min_redraw_interval_ns = 33_333_334`（1/30 秒を切り上げた値）。
- `progressRedrawDue(last_redraw_ns: ?i128, now_ns: i128) bool`: 前に描いてから `min_redraw_interval_ns` 以上たっていれば真。まだ描いていなければ真。
- 時計を引数で受けるので、試験用の時計で確かめられる（利用者の判断 2026-12-12: 上限を優先し、フレームが速いときは数が飛んでよい）。
- `now_ns < last_redraw_ns`（時計が戻った）は偽。
- `ProgressClock`: `ctx`・`now_ns(ctx) i128`・`sleep_ns(ctx, ns)`。既定値は持たない（本物の時計は `io` が要るため、呼ぶ側が作る）。試験の時計は `sleep_ns` で自分の時刻を進め、本当には待たない。
- `spinner_tick`: `now_ns` を 100 ミリ秒で割った値（`@truncate`）。

### 1.8 書き出し中の表示を受け持つもの（`src/render/vk_context.zig`）

- `ProgressPresenter`: GUI のフックの中身。窓なしで試験できるよう、`exportFromStudioModal` に直接書かない。
  - 持つもの: `clock: ProgressClock`、`draw`（カードを 1 回描く。試験で差し替える）、`drain`（窓のイベントを汲み切る。試験で差し替える）、`last_redraw_ns: ?i128`、最後に描いた `ExportProgress`、覚えた閉じる要求。
  - `hook() ProgressHook`: `ExportConfig.progress` に入れる値。
  - `finish(frames_total)`: 成功で戻る前に「全体 / 全体」を描いたことを確かめ、描いていなければ `clock.sleep_ns` で間隔を待って 1 回描く。
  - `leave() bool`: 書き出しを抜けるときに `drain` をもう 1 回呼んで残りを捨て、覚えた閉じる要求の有無を返す。
  - 描き直すたびに、窓の拡大率（`clampUiScale(win.contentScale())`）を読み直し、その値でカードを描く（1.7 の「拡大率の変化」）。
- `exportEventAction(ev: InputEvent) ExportEventAction`（`discard`・`remember_close`・`resize`）: 1 件のイベントの扱いを決める純粋な関数（1.7 の分け方）。
- `drainWindowEventsDuringExport(win) ExportEventDrain`（`close_requested: bool`・`resized: bool`）: `pollEvent` を汲み切り、1 件ずつ `exportEventAction` に通す。`loader.mutex` を取らない。
- `RenderParams.skip_mesh: bool = false`: 真のとき 3D を描かない（背景色 → 暗幕 → カードの順）。

### 1.7 書き出し中の窓のイベントの扱い（主スレッド）

- クリック・キー・ホイール・ポインタの移動・ファイルのドロップ: 捨てる（FR-002）。ドロップのパスは、次の `pollEvent` が解放する（今の決まりのまま）。
- 閉じる要求: `close_deferred = true` として覚え、書き出しが終わってから、いつもどおり扱う。
- 大きさの変化: スワップチェーンを作り直し、新しい大きさでカードを描く。書き出すファイルの大きさは変えない。
- 拡大率の変化: 新しい拡大率でカードを描く。
- 書き出しを抜けるとき: OS の待ち行列を 1 回汲み切り、残っていたクリック・キーを捨てる。閉じる要求は覚える（`noStaleInputInv`・`closeDeferredInv`）。

---

## 2. 表示の拡大率（UI-025）

### 2.1 拡大率の値（`src/ui/ui_scale.zig`、新規。OS に依存しない）

- 型は `f32`。範囲は `1.0..4.0`。
- `clampUiScale(raw: f32) f32`: 範囲に収める。NaN・0 以下・1.0 未満は 1.0、4.0 を超える値は 4.0。
- `fromDpi(dpi: u32) f32`: `dpi / 96` を `clampUiScale` に通す（Windows）。
- `hairlinePx(scale: f32) f32`: `@max(1.0, @round(scale))`（FR-008。1.25 は 1、1.5 と 2.0 は 2）。
- `textPx(px: u16, scale: f32) u16`: `@round(px × scale)`。

### 2.2 窓から読む値（`src/platform/window.zig`）

- `PlatformWindow.contentScale() f32`: 窓が今ある画面の拡大率。
  - Win32: 窓を作ったときの `GetDpiForWindow` の値を `Win32Native` のフィールドに保持し、`WM_DPICHANGED` の `wParam` で更新する。
  - macOS: `CocoaNative.scale`（`backingScaleFactor`）。
  - X11・その他: 1.0。
- 変わったときは `redraw_requested` を立てる。`InputEvent` に種類は足さない（主ループが毎回 `contentScale()` を読んで、前の値と比べる）。

### 2.3 `UiSnapshotState.ui_scale: f32 = 1.0`（`src/ui/studio_overlay.zig`）

- 頂点を作るとき・入力を扱うときに、毎回渡す。overlay の状態としては持たない。
- GUI は `clampUiScale(win.contentScale())` を入れる。
- 書き出しの HUD（`buildExportHudVertices`）は、渡された値に関係なく 1.0 で作る（FR-011）。
- `width`・`height` は今と同じ物理ピクセル。レイアウトは、論理の大きさ（`width / ui_scale`、`height / ui_scale`。小数のまま）で計算する。

### 2.4 座標の決まり

- 論理ピクセル: 今の定数（余白・高さ・角丸など）の単位。レイアウトと当たり判定に使う。
- 物理ピクセル: 頂点（`UiVertex.pos_px`）、`params` の半幅・半高・角丸、影の `uv`、ポインタの座標の単位。
- 変換。
  - 出力: 頂点を出す所で `× ui_scale`。
  - 入力: `isPointerOverUi`・`handlePointerDown`・`handlePointerMove`・`handlePointerUp`・`handleScroll` の 5 つの入口で `÷ ui_scale`。
  - 文字: `textPx` の大きさでラスタライズし、グリフの原点を物理ピクセルで `@round` する。文字の幅は、物理で測って `÷ ui_scale` した値をレイアウトに使う。
  - 細い矩形（論理の太さが 2 未満。区切り線・キャレット）: 太さを `max(1, round(太さ × ui_scale))`、位置を物理ピクセルの整数にそろえる。拡大率 1.0 では、この処理を通さない。
  - アイコン: 物理の箱から作る（論理で作って拡大すると線が太る）。
- `ui_scale == 1.0` のときは、今と同じ頂点を出す（SC-008-5）。

### 2.5 `RenderParams.ui_scale: f32 = 1.0`（`src/render/vk_context.zig`）

- `recordDrawCommands` が、`UiPushConstants` の `hairline_px` に `hairlinePx(ui_scale)` を入れる。
- 画面の描画は窓の拡大率、オフスクリーン（書き出し・CLI・MCP）は既定の 1.0。

### 2.6 文字のアトラス（`src/ui/glyph_atlas.zig`・`src/ui/ttf_rasterizer.zig`）

- `max_px_size`: 64 から 96 に上げる（最大の UI 文字 18px × 4.0 = 72px が切られないようにする）。
- アトラスの一辺: 拡大率が 2.0 以下は今と同じ 1024、2.0 を超えるときは 2048。根拠は `research.md` の実測。
- `GlyphAtlas.generation: u32`: 棚を作り直すたびに 1 増える。
- 1 回の頂点の組み立ての途中で `generation` が変わったときは、その組み立てを 1 回だけやり直す（出し済みの UV が壊れたまま描かない）。
- 一辺の切り替え: `StudioOverlay.setAtlasDim(dim: u32) !void`。今の一辺と同じなら何もしない。違えば、アトラスを新しい一辺で作り直す（棚とグリフの控えを空にし、`generation` を 1 進め、`dirty` を立てる）。GUI の主ループが、拡大率が変わったときに `atlasDim(新しい拡大率)` で呼ぶ（2.0 以下へ戻ったときは 1024 に戻す）。書き出し中は呼ばず、書き出しを抜けてから呼ぶ。始めの一辺は `StudioOverlay.init` に渡す（GUI は最初の拡大率で決め、CLI・MCP・試験は今の値）。
- `atlasDim(scale: f32) u32`（`src/ui/ui_scale.zig`）: `scale <= 2.0` で 1024、超えると 2048。

---

## 3. 注意書きの文面（EXP-016）

- `ffmpeg_locator.h26x_warning`（`src/export/ffmpeg_locator.zig`）: 「H.264・H.265 は同梱の ffmpeg に含まれていません。指定した ffmpeg か、PATH にある ffmpeg を使います。」
- GUI・CLI・MCP はこの定数だけを参照する（今もそうなっている）。

---

## 4. ビルドの道具の確認（PLAT-008）

`tools/ffmpeg/build.sh` の中の対応表。道具の名前と、Ubuntu のパッケージ名の組。一覧は `contracts/cli-and-tools.md` に書く。
