# Tasks: 書き出しの進み具合と表示の拡大率（`008-export-progress-ui-scale`）

**Input**: `specs/008-export-progress-ui-scale/` の `spec.md`・`plan.md`・`research.md`・`data-model.md`・`contracts/`・`quickstart.md`・`export_progress.qnt`

**Prerequisites**: `plan.md`・`spec.md`。`.specify/extensions.yml` は無いので、hooks は無し。

**Tests**: 要る。SC-008-1〜SC-008-7 と FR-001〜FR-012 の確かめ方を、実装より先に置く（末尾の対応表）。

## 書き方

- 形式: `- [ ] T001 [P] [US1] [担当] 説明（ファイルのパス）`。`[P]` は並べて進めてよいもの。`[US1]` は spec のユーザーストーリー（US1 進み具合、US2 注意書き、US3 拡大率、US4 ビルドの道具）。
- 担当（同じファイルを 2 つの担当が直さない）。
  - [書き出し]（Opus）: `src/export/video_exporter.zig`・`src/render/vk_context.zig`。`vk_context.zig` の変更は、拡大率を overlay・push 定数に渡す配線と、窓の拡大率の読み取りの呼び出しも含めて、すべてこの担当が持つ。
  - [拡大率]（Opus）: `src/ui/studio_overlay.zig`・`src/ui/glyph_atlas.zig`・`src/ui/ttf_rasterizer.zig`・`src/ui/vector_icons.zig`（要れば）・`src/platform/window.zig`。新しい `src/ui/ui_scale.zig` と、`src/root.zig` への 1 行（`pub const ui_scale = @import("ui/ui_scale.zig");`。試験を拾うため）もこの担当。
  - [小変更]（Sonnet）: `tools/ffmpeg/build.sh`・`tools/ffmpeg/e2e.sh`・`src/export/ffmpeg_locator.zig`（注意書きの文面とその試験）・`src/mcp/server.zig` と `src/cli/commands.zig` の注意書き関係と、T048 のコメント 1 か所だけ。`specs/current/spec.md` への書き写し。
  - [Quint]（Fable）: `export_progress.qnt`・`specs/005-simulation-comparison/layer_sync.qnt`・`specs/004-ux-and-layers/layer_sync.qnt`（消す）と、それを名前で挙げる文書。
  - [simplify]（Opus。上の実装の担当とは別）: Phase 9 だけ。実装がすべて終わってから、変更全体に 1 回かける。その間、ほかの担当は手を止める。
- 試験を書くタスクは、実装のタスクより前に置く。型・関数の宣言だけ先に置いて試験を赤（失敗）にし、実装で緑にする。
- 作業ツリーは担当の間で共有する。コンパイルが通らない状態で手を離さない（「赤でよい」は、実行時に失敗する試験のこと。宣言と仮の実装を先に置く）。ほかの担当の赤い試験は、試験の名前で見分ける。
- ビルド・試験・quint は Docker の `p3-dev:latest` で行う（ホストには zig も quint も無い）。ffmpeg のビルドの確認だけ `p3-ffmpeg-build:latest`。

```bash
cd /home/kitamura/projects/p3
run() { docker run --rm -v "$PWD":/work -w /work p3-dev:latest "$@"; }
```

- コミットはしない。試験が赤のまま次へ進まない。

## 受け渡しの約束

担当の間で受け渡す名前・引数・既定値。`data-model.md`・`contracts/` にあるものはそれに従う。【新】は、文書に無く、この tasks で決めたもの（実装のときに命名を合わせてよいが、受け渡す相手に知らせる）。

### 1. 拡大率

- `src/ui/ui_scale.zig`（[拡大率]。OS に依存しない）。
  - `pub fn clampUiScale(raw: f32) f32`: NaN・0 以下・1.0 未満は 1.0、4.0 超は 4.0。
  - `pub fn fromDpi(dpi: u32) f32`: `clampUiScale(dpi / 96)`。
  - `pub fn hairlinePx(scale: f32) f32`: `@max(1.0, @round(scale))`。
  - `pub fn textPx(px: u16, scale: f32) u16`: `@round(px × scale)`。
  - 【新】`pub fn atlasDim(scale: f32) u32`: `scale <= 2.0` で 1024、超えると 2048（`data-model.md` 2.6）。
- 窓: `PlatformWindow.contentScale() f32`（`data-model.md` 2.2）。範囲には収めない。値の変化は `redraw_requested` で知らせ、`InputEvent` に種類は足さない。
- 呼ぶ側（[書き出し]）: GUI の主ループが、毎回 `ui_scale.clampUiScale(win.contentScale())` を 1 回読み、前の値と違えば描き直す。その値を `UiSnapshotState.ui_scale` と `RenderParams.ui_scale` の両方に入れる。
- overlay の入力: `UiSnapshotState.ui_scale: f32 = 1.0`（`data-model.md` の `UiSnapshotState.ui_scale`）。呼ぶ側が範囲に収めた値を渡し、overlay は収め直さない。`width`・`height`・ポインタの座標は物理ピクセルのまま。
- overlay の入口で割る: `isPointerOverUi`・`handlePointerDown`・`handlePointerMove`・`handlePointerUp`・`handleScroll` が、`state.ui_scale` で座標を割る。`handleScroll` の `delta_steps` は割らない。
- overlay の出力: `buildVertices`・`buildExportProgressVertices` は物理ピクセルの頂点を返す。`buildExportHudVertices` は `state.ui_scale` に関係なく 1.0 で作る（FR-011）。
- push 定数: `RenderParams.ui_scale: f32 = 1.0`（`data-model.md` の `RenderParams.ui_scale`）。`recordDrawCommands` が `UiPushConstants.hairline_px = ui_scale.hairlinePx(params.ui_scale)` を入れる。
  - 画面の描画: 窓の拡大率を入れる。
  - 書き出し・CLI・MCP・試験のオフスクリーン: 既定の 1.0 のまま。`hairline_px` は 1.0 になる（008 の前は 0 を入れ、shader が 1.0 にしていた。画素は同じ）。
- 書き出し: `exportFromStudioModal` の `win_w`・`win_h` は物理ピクセルのまま。拡大率で割らない。

### 2. 進み具合

- 型は `data-model.md` 1.1・1.2 のとおり（`src/export/video_exporter.zig`）。
  - `ExportStage = enum { frames, finishing }`
  - `ExportProgress = struct { frames_done: u32, frames_total: u32, stage: ExportStage }`
  - `ProgressHook = struct { ctx: *anyopaque, func: *const fn (ctx: *anyopaque, progress: ExportProgress) void }`
  - `ExportConfig.progress: ?ProgressHook = null`。`null` は今の同期の経路（FR-005）。
- 【新】`pub const progress_poll_interval_ns: u64 = 8_000_000`（`video_exporter.zig`）。待っている間にフックを呼ぶ間隔。
- 呼ぶ契機は `contracts/export-progress.md` 1.2 のとおり。フックは、`exportMedia` を呼んだ主スレッドから呼ぶ。
- 試験用の時計の差し込み口（`vk_context.zig`）。
  - `pub const min_redraw_interval_ns: i128 = 33_333_334`
  - `pub fn progressRedrawDue(last_redraw_ns: ?i128, now_ns: i128) bool`（`data-model.md` 1.6）。【新】`now_ns < last_redraw_ns`（時計が戻った）は偽。
  - 【新】`pub const ProgressClock = struct { ctx: *anyopaque, now_ns: *const fn (ctx: *anyopaque) i128, sleep_ns: *const fn (ctx: *anyopaque, ns: u64) void }`。既定値は持たない（本物の時計は `io` が要る。今の主ループと同じ `std.Io.Clock.Timestamp.now(io, .awake)`。`io` を持つものを `ctx` に入れて作る）。試験の時計は、`sleep_ns` で自分の時刻を進める（本当には待たない）。
  - 【新】`pub const ProgressPresenter`: `clock: ProgressClock`、`draw: *const fn (self: *ProgressPresenter, view: studio_overlay.ExportProgressView) void`（試験で差し替える。既定は「カードの頂点を `uploadUiOverlay` で入れてスワップチェーンに 1 回描く」）、【新】`drain: *const fn (self: *ProgressPresenter) ExportEventDrain`（試験で差し替える。既定は `drainWindowEventsDuringExport`。試験の環境には窓が無い）、`last_redraw_ns: ?i128`、最後に描いた `ExportProgress`、覚えた閉じる要求。`fn hook(self: *ProgressPresenter) video_exporter.ProgressHook` と 【新】`fn leave(self: *ProgressPresenter) bool`（書き出しを抜けるときに `drain` をもう 1 回呼んで残りを捨て、覚えた閉じる要求の有無を返す。窓なしで試験できるよう、`exportFromStudioModal` に直接書かない）、`fn finish(self: *ProgressPresenter, frames_total: u32) void`（「全体 / 全体」を描いたことを確かめ、描いていなければ `clock.sleep_ns` で間隔を待って 1 回描く）を持つ。
  - 【新】`spinner_tick: u32 = @truncate(@divFloor(now_ns, 100_000_000))`（100 ミリ秒ごとに 1 進む）。`buildExportProgressVertices` の試験では値を直接渡す。
- exporter の側には、時計の差し込み口を足さない。補助スレッドが遅いときの試験は、`ExportConfig.ffmpeg_candidates`（今ある）に、遅い試験用の ffmpeg（シェルスクリプト）を渡して作る。
- カード: `studio_overlay.ExportProgressView = struct { frames_done: u32, frames_total: u32, stage: video_exporter.ExportStage, spinner_tick: u32 }`（`data-model.md` の `ExportProgressView.*`）と、`StudioOverlay.buildExportProgressVertices(self: *StudioOverlay, state: UiSnapshotState, view: ExportProgressView) ![]const UiVertex`（`contracts/export-progress.md` 4 節）。
- 【新】書き出し中の窓のイベント（`vk_context.zig`）。`loader.mutex` を取らない。
  - `pub fn exportEventAction(ev: window.InputEvent) ExportEventAction`（`ExportEventAction = enum { discard, remember_close, resize }`）: 1 件のイベントの扱いを決める純粋な関数。`contracts/export-progress.md` 3 節の分け方に従う。窓なしで試験できる。
  - `fn drainWindowEventsDuringExport(win: *PlatformWindow) ExportEventDrain`（`ExportEventDrain = struct { close_requested: bool, resized: bool }`）: `pollEvent` を汲み切り、1 件ずつ `exportEventAction` に通すだけ。
- 【新】`RenderParams.skip_mesh: bool = false`: 真のとき 3D を描かない（背景色 → 暗幕 → カードの順）。

### 3. アトラス

- `GlyphAtlas.generation: u32`（`pub`。0 から始まり、棚を作り直すたびに 1 増える。`data-model.md` 2.6）。
- 読み方: 頂点の組み立ての頭で `const gen0 = atlas.generation;` を控え、終わりで `atlas.generation != gen0` なら、出した頂点を捨てて 1 回だけ組み立て直す。`buildVertices`・`buildExportProgressVertices`・`buildExportHudVertices` の 3 つの中で行う。呼ぶ側は気にしない。
- 【新】組み立て直しの後でも `generation` が変わった場合は、その結果を使う（作り直しの直後は棚が空で、1 画面の文字がすべて 1 つのアトラスに入り直す。もう 1 回起きるのは、1 画面の文字が 1 つに入らないときだけ）。
- 一辺（始め）: `StudioOverlay.init(..., atlas_dim)` の呼び出し側が決める。GUI（`vk_context.zig` の `StudioOverlay.init` の呼び出し）は `ui_scale.atlasDim(最初の拡大率)`。CLI・MCP・試験は今の値のまま。
- 一辺（実行中に拡大率が変わったとき。`plan.md`・`data-model.md` に手順が無いので、この tasks で決めた）。
  - 【新】`StudioOverlay.setAtlasDim(self: *StudioOverlay, dim: u32) !void`（[拡大率]）: 今の一辺と同じなら何もしない。違えば、アトラスを新しい一辺で作り直す（棚とグリフの控えを空にし、`generation` を 1 進め、`dirty` を立てる）。
  - 呼ぶ側（[書き出し]、T033）: 主ループで拡大率が変わったら、`overlay.setAtlasDim(ui_scale.atlasDim(新しい拡大率))` を呼ぶ（1024 → 2048 も、2048 → 1024 も。`data-model.md` 2.6 の「2.0 以下は 1024、超えると 2048」のとおり）。GPU の側は、今ある `uploadUiOverlay` が大きさの違いを見て作り直す（`vk_context.zig` の 1344 行付近）。
  - 書き出し中（フックの中）は呼ばない。書き出しを抜けて主ループに戻ってから呼ぶ。その間は、世代による組み立て直し（上）で、壊れたフレームを出さない。
- `ttf_rasterizer.max_px_size`: 64 から 96（`data-model.md` 2.6）。

## 順番と待ち合わせ

- T001 が終わるまで、ほかのすべてのタスクは始めない。T001 は、overlay に手を入れる前にしか採れない 1.0 の頂点（SC-008-5 の比べる元）を固定する。
- [書き出し] が `vk_context.zig` で拡大率をつなぐタスク（T033・T034）は、[拡大率] の受け口のタスク（T008・T009）の後。それまで [書き出し] は、進み具合の作業（Phase 3）を進める。
- Phase 3・4 は Phase 2 の後。T014（フックでカードを上げる試験）は T008 の受け口を使う。
- [拡大率] は、T016（カード）を T028（頂点の拡大）より前に済ませる。T016 で「書き出し中」の 1 件だけハッシュを採り直すので、拡大の変更と混ぜない（T001 の決まり）。
- US2（Phase 5）・US4（Phase 6）・Quint の整理（Phase 7）は、ほかと触るファイルが重ならない。T001 の後なら、Phase 3・4 と並べて進めてよい。
- Phase 8 は、Phase 3〜7 がすべて終わってから。Phase 9 の simplify は、実装がすべて終わってから、[simplify] の担当（実装の担当とは別の Opus）が、変更全体に 1 回かける。その間、ほかの担当は手を止める。

## Phase 1: 準備

**Purpose**: 1.0 の頂点を固定し、基準の試験の件数を控える。

- [x] T001 [拡大率] 拡大率 1.0 の overlay の頂点を試験に固定する（SC-008-5 の比べる元。`src/ui/studio_overlay.zig` の `test`）。代表の画面（ようこそ、メイン＋変数、表示設定＋FPS＋バナー、レイヤー＋並べて比較、書き出しモーダル、ピッカー、書き出し中・完了・失敗）ごとに `buildVertices` の頂点配列をフィールドごとに `std.hash.Wyhash` に畳み（パディングを含めない）、64 ビットの値を定数で持つ。グリフの UV は、アトラスに入れた順で決まるので、画面ごとに新しい overlay（アトラスの一辺 1024）で採る。書き出しモーダルは、H.264・H.265 を選ばない状態で採る（T038 で注意書きの文面が変わるため）。値は、008 の変更が 1 行も入っていない今の作業ツリー（コミット `2d45750` ＋ 006・007 の変更）で採る。008 の間は、この定数を書き換えない。例外は「書き出し中」の 1 件だけ: FR-001 でカードの中身（進捗バー・印）が変わるので、T016 で 1 回だけ採り直し、理由を試験のコメントに書く（spec の SC-008-5 に同じ例外を書いてある。利用者の判断 2026-12-13）。変えたくなったら、止めて判断を待つ。
- [x] T002 [小変更] `p3-dev:latest` と `p3-ffmpeg-build:latest` があることを確かめ、`run zig build test --summary all` の試験の件数（T001 の分を含む）を控える。Phase 8 で、件数が減っていないことの比べる元にする。

## Phase 2: 基礎（受け渡しの口）

**Purpose**: 担当の間の受け渡しの口（型・関数の宣言、試験用の差し込み口）を先に作る。どれも振る舞いを変えない。

- [x] T003 [P] [拡大率] `src/ui/ui_scale.zig` を新規に作り、`src/root.zig` に 1 行足す。宣言（`clampUiScale`・`fromDpi`・`hairlinePx`・`textPx`・`atlasDim`）と試験を先に書く。試験の表: `clampUiScale` は NaN・0・-1・0.5・1.0・1.25・4.0・5.0 を、`fromDpi` は 96・120・144・192・480 を（1.0・1.25・1.5・2.0・4.0）、`hairlinePx` は 1.0・1.25・1.5・2.0 を（1・1・2・2）、`textPx` は 10px の 1.25（13）と 2.0（20）を、`atlasDim` は 2.0（1024）と 2.01（2048）を確かめる。`data-model.md` 2.1 に従う。
- [x] T004 [拡大率] T003 の関数を実装し、試験を緑にする（`src/ui/ui_scale.zig`）。
- [x] T005 [P] [書き出し] `src/export/video_exporter.zig` に、`ExportStage`・`ExportProgress`・`ProgressHook`・`ExportConfig.progress: ?ProgressHook = null`・`progress_poll_interval_ns` を宣言だけ足す（`data-model.md` の `ExportProgress.frames_done`・`ExportProgress.frames_total`・`ExportProgress.stage`・`ProgressHook.ctx`・`ProgressHook.func`）。振る舞いは変えない。今の試験がすべて通ることを確かめる。
- [x] T006 [P] [書き出し] `src/render/vk_context.zig` に、`min_redraw_interval_ns`・`progressRedrawDue`・`ProgressClock`・`ExportEventAction`・`exportEventAction` の宣言と、`progressRedrawDue`・`exportEventAction` の試験を先に書く。試験: まだ描いていない（`null`）は真、前から 33_333_333 ナノ秒は偽、33_333_334 は真、時計が戻ったら偽（`data-model.md` 1.6）。`exportEventAction` は、`InputEvent` の 10 種類すべてを確かめる（`close_requested` は `remember_close`、`resize` は `resize`、ほかの 8 種類は `discard`。`contracts/export-progress.md` 3 節）。
- [x] T007 [書き出し] T006 の `progressRedrawDue`・`exportEventAction` と、本物の時計（`io` を `ctx` に持ち、`std.Io.Clock.Timestamp.now(io, .awake)` を読む。待ちは `io` の sleep）を実装し、試験を緑にする（`src/render/vk_context.zig`）。
- [x] T008 [拡大率] 拡大率の受け口を作る（`src/ui/studio_overlay.zig`）。`UiSnapshotState.ui_scale: f32 = 1.0`（頂点にはまだ使わない）、`ExportProgressView`、`StudioOverlay.buildExportProgressVertices`（仮の実装として空の配列を返す）を足す。T005 の `ExportStage` を使う。T001 のハッシュと今の試験が通ることを確かめる。
- [x] T009 [P] [拡大率] `PlatformWindow.contentScale() f32` を宣言し、全 OS で仮に 1.0 を返す（`src/platform/window.zig`）。本物の読み取りは T032。今の試験が通ることを確かめる。

**Checkpoint**: T008・T009 が終われば、[書き出し] は拡大率の配線（T033・T034）に着手できる。

## Phase 3: US1 書き出しの進み具合（P1）

**Goal**: GUI の書き出しの間、カードの数・進捗バー・動き続ける印が進み、窓が応じ続ける（FR-001〜FR-005）。

**Independent Test**: 60 フレームの書き出しで、数が 1 ずつ増えて「60 / 60」で終わること（SC-008-1）、フックの呼ばれる間隔が 0.5 秒を超えないこと（SC-008-2）、フックの有無で書き出したファイルのバイトが一致すること。

### 確かめ方（先に書く）

- [x] T010 [US1] [書き出し] 重なっている書き出しの試験を整理する（`research.md` 8.3）。`src/render/vk_context.zig` の「video_exporter headless snapshot and animation export ...」と `src/export/video_exporter.zig` の「exportMedia renders headless PNG snapshot, PPM snapshot, and PNG-sequence turntable ...」は、PNG・PPM・連番PNG を同じ形で書き出して同じことを見ている。後者にだけある 15 行の確認を前者へ寄せ、後者を消して 1 つにまとめる。確かめる内容は減らさない（寄せる前後で、確認の式の一覧を比べる）。名前の「turntable」は中身（`slice_sweep`）に合わせる。
- [x] T011 [P] [US1] [拡大率] 進み具合のカードの試験を書く（`src/ui/studio_overlay.zig`。赤でよい）。
  - `buildExportProgressVertices`: `frames` で見出し「書き出し中...」、`finishing` で「仕上げ中...」。進捗バーの満ちた矩形の幅が `frames_done / frames_total`（12 / 60 で 0.2、`finishing` で 1.0）。数「12 / 60 フレーム」のグリフ。`spinner_tick` と `spinner_tick + 8` で頂点が同じ、`spinner_tick + 1` で違う。`frames_total = 0` で落ちない。使う入力は `state.width`・`height`・`ui_scale`・`display` だけ（`data-model.md` の `ExportProgressView.frames_done`・`ExportProgressView.frames_total`・`ExportProgressView.stage`・`ExportProgressView.spinner_tick`）。
  - `buildVertices` の `exporting_progress`（最初のフレーム）: 見出し「書き出し中...」、空の進捗バー、印があり、数の行は出ない。
  - 今の「export phases: 書き出し中... -> 書き出し完了 / failure」の試験（EXP-007・EXP-013）に、数と「仕上げ中」を足す。
- [x] T012 [US1] [書き出し] フックの呼ばれ方の試験を書く（`src/export/video_exporter.zig`。赤でよい）。
  - 契機: 始めに `{0, 全体, frames}`、1 枚渡すごとに `{渡した数, 全体, frames}`、最後に `{全体, 全体, finishing}`、待っている間は直前と同じ値で `progress_poll_interval_ns` ごと。1 回の試行の中で `frames_done` が減らない。`finishing` のとき `frames_done == frames_total`。
  - SC-008-2: 読み始める前に 1 秒待つ試験用の ffmpeg（シェルスクリプト。Linux の試験だけ）を `ffmpeg_candidates` に渡し、フックの呼ばれる間隔が 0.5 秒を超えないこと。
  - 静止画（1 フレーム）と SVG・アニメーション SVG（補助スレッドを使わず、フレームごとにフックを呼ぶ）。
- [x] T013 [US1] [書き出し] 失敗の経路の試験を書く（`src/export/video_exporter.zig`。赤でよい）。途中で終了コード 1 を返す試験用の ffmpeg で、連番PNG にやり直すこと、`{0, 全体, frames}` から数え直すこと、結果（`ExportResult`・切り替えの理由・消すファイル）が `progress = null` のときと同じこと。描画の失敗で補助スレッドが join され、`std.testing.allocator` でメモリが漏れないこと。
- [x] T014 [US1] [書き出し] フックの有無でバイトが一致する試験を書く（`src/export/video_exporter.zig`）。PNG・JPG・APNG・GIF・連番PNG・動画で、同じ設定の出力が一致すること。フックは、拡大率 1.25・HUD ありで、実際にカードの頂点を `uploadUiOverlay` で入れる形にする（空のフックでは、カードがファイルに写らないことを確かめられない）。動画は、標準入力をそのままファイルに書く試験用の ffmpeg で比べる（Linux の試験だけ）。T016 の前は、カードが空の配列なので、T016 の後にもう一度流す。前提: exporter は、フレームを描く前に毎回 HUD を上げ直す（HUD なしのときは空にする。今の `video_exporter.zig` の 2070・2072・2205・2207 行）。フックが上げたカードは、次のフレームの前に必ず上書きされる。T017・T018 でこの順を変えない。
- [x] T015 [US1] [書き出し] 進み具合の統合試験を書く（`src/render/vk_context.zig`。赤でよい。EXP-AC09・EXP-013・SC-008-1）。`ProgressPresenter` に、1 フレームごとに 40 ミリ秒進む試験用の時計と、描いた `ExportProgressView` を記録する `draw` を渡して、60 フレームを書き出す。
  - 数が 1 ずつ増え、最後に「60 / 60」を描くこと。描き直しの間隔が `min_redraw_interval_ns` 以上、0.5 秒以下であること。
  - 仕上げが速い（時計が進まない）ときも、成功で戻る前に「全体 / 全体」を描いていること（`finish`）。
  - `finishing` の間も、描き直し続けること。
  - 仕上げが速いときの `finish` の待ちは、試験の時計の `sleep_ns` を通ること（本当に待たない。試験が止まらない）。
  - 書き出し中のイベント: 試験用の `drain`（決めた順のイベントを `exportEventAction` に通す）を渡し、クリック・キー・ホイール・ドロップは捨て、閉じる要求は覚え（`close_requested`）、書き出しを抜けるとき（`leave`）に残りを捨て、覚えた閉じる要求を返すこと（`noStaleInputInv`・`closeDeferredInv`）。本物の窓からの汲み取りは、試験の環境に窓が無いので見られない（未確認の欄）。
  - `RenderParams.skip_mesh`: カードの頂点を上げ、`skip_mesh = true` でオフスクリーンに描くと、カードの外の画素が背景色に暗幕を重ねた 1 色で、メッシュが写らないこと。`false` では今と同じ画素。
  - 今の 3 つのカード画像の試験（書き出し中・完了のカードを描いて保存するだけの箇所。今は 6972〜6984 行付近）に、確かめる式を足す。`validation_errors` は 0。
  - 「`pendingExportStep` ... presented」の試験は残す。

### 実装

- [x] T016 [P] [US1] [拡大率] 進み具合のカードを実装する（`src/ui/studio_overlay.zig`）。`buildExportProgressVertices` の本体（背景色 → 暗幕 → 中央のカード。カードの位置と大きさは今の `layout.export_result_card`。見出し 18px、進捗バーは幅がカードの幅から左右 20px ずつ引いた値・高さ 6px・角丸、数 13px の等幅の数字、動き続ける印は直径 16px で 8 本の線を `emitOrientedLine` だけで描く）と、`exporting_progress` の最初のフレーム。T011 を緑にする。shader は変えない。T001 のハッシュのうち「書き出し中」の 1 件だけを、ここで採り直す（ほかの画面のハッシュが変わっていないことを確かめる）。T028 より前に行う。
- [x] T017 [P] [US1] [書き出し] 書き込みの側を「開く・1 枚書く・仕上げる」の 1 つの形にそろえる（`src/export/video_exporter.zig`。動画・APNG・GIF・連番PNG・静止画。SVG・アニメーション SVG は今の関数のまま）。振る舞いは変えない。同期の経路と補助スレッドの経路で同じコードを使う。T010 の後の試験と、今の試験がすべて通ることを確かめる。
- [x] T018 [US1] [書き出し] フックと補助スレッドを実装する（`src/export/video_exporter.zig`。`data-model.md` 1.3 の `slot`・`no_more`・`stop`・`exited`・`outcome`、`std.Io.Mutex`・`std.Io.Condition`、長さ 1 の待ち行列）。`progress == null` は補助スレッドを作らず、今と同じ順で同期に書く。補助スレッドは `vk`・`overlay`・`seq`・`cfg.layers` に触れない。補助スレッドが終わりを知らせてから join する。T012・T014 を緑にする。
- [x] T019 [US1] [書き出し] 失敗の経路を実装する（`src/export/video_exporter.zig`）。動画の書き込みの失敗は、補助スレッドを join してから連番PNG でやり直し、数を 0 に戻す。描画の失敗は、補助スレッドに中断を求め、終わりを待ってからエラーを返す。結果は `null` のときと同じ。T013 を緑にする。
- [x] T020 [US1] [書き出し] `RenderParams.skip_mesh` と `ProgressPresenter`、`drainWindowEventsDuringExport`（`exportEventAction` を回すだけ）を実装する（`src/render/vk_context.zig`）。描き直しは `progressRedrawDue` が真のときだけ。スワップチェーンが `error.OutOfDate` なら作り直す。作り直し・描画に失敗したら、その書き出しの間は描くのをやめ、イベントの処理だけ続ける。最小化（大きさ 0）は描かない。描き直すたびに `ui_scale.clampUiScale(win.contentScale())` を読み直し、その値をカードの `UiSnapshotState.ui_scale` と `RenderParams.ui_scale` に入れる（`ExportEventDrain` は拡大率を持たない）。書き出すファイルの大きさは、始めたときのまま。T015 のうち `ProgressPresenter` の部分を緑にする。
- [x] T021 [US1] [書き出し] `exportFromStudioModal` につなぐ（`src/render/vk_context.zig`）。`cfg.progress` に `ProgressPresenter.hook()` を入れ、成功で戻る前に `finish` を呼び、戻ったら `ProgressPresenter.leave` でイベントをもう 1 回汲み切って残りを捨て、覚えた閉じる要求をいつもどおり扱う。CLI・MCP の経路（`progress = null`）は変えない。T015 を全部緑にする。

**Checkpoint**: T010〜T015 の試験が通る。`validation_errors: 0`。

## Phase 4: US3 表示の拡大率（P1）

**Goal**: GUI が OS の拡大率で、文字・部品をまとめて大きく、にじまずに描き、位置とクリックが合う（FR-007〜FR-011）。

**Independent Test**: 拡大率 1.25・1.5・2.0 で、部品の矩形が 1.0 の拡大率倍（誤差 1 物理ピクセル以内）、グリフが整数の物理ピクセル、部品の中心のクリックが当たること（SC-008-4）。1.0 の頂点が T001 のハッシュと同じこと（SC-008-5）。書き出した画像が拡大率に関係なく同じこと（SC-008-6）。

### 確かめ方（先に書く）

- [x] T022 [US3] [拡大率] overlay の試験その 1（`src/ui/studio_overlay.zig`。赤でよい）。拡大率 1.25・1.5・2.0 で、(a) ボタン・カード・行・スライダー・モーダルなどの矩形が、1.0 の矩形の拡大率倍と誤差 1 物理ピクセル以内（文字の幅で決まる位置は含めない）、(b) 細い矩形（区切り線・キャレット）の太さが `max(1, round(太さ × 拡大率))` で、位置が整数、(c) 並べて比較の区切り線が、描画と同じ物理の大きさで決めた分け方の境界と一致（2 列・物理の幅 1279・2.0 倍で 639）、(d) 窓が小さいとき、論理の大きさ（`width / ui_scale`）で今の「小さい窓」の扱いになる、(e) ツールバーのラベルがボタンに収まる。「toolbar labels fit their buttons」の余白の試験は 1.0 のまま残す。
- [x] T023 [US3] [拡大率] overlay の試験その 2（`src/ui/studio_overlay.zig`。赤でよい）。(a) 「snaps glyph quads to whole pixels ...」を、拡大率 1.0・1.25・1.5・2.0 のそれぞれで、すべてのグリフ頂点の小数誤差が `0.0px` になるよう広げる（UI-021）、(b) 各部品の中心（物理ピクセル）をクリックすると、その部品が反応する。ホバー（`handlePointerMove`）、ドラッグ（スライダーのつまみを物理で動かした量と値）、ホイール（一覧の上での `handleScroll`）も、描いた位置の部品に効く（FR-009。1.25・1.5・2.0）、(c) `buildExportHudVertices` の頂点が、`state.ui_scale` が 1.0 でも 1.25 でも同じ（FR-011）、(d) アイコンの線の太さが、拡大率 1.0 のときの太さの拡大率倍に縁の分を足した値になり、（拡大率 − 1）物理ピクセル太らない、(e) 拡大率 4.0・アトラスの一辺 2048（`atlasDim(4.0)`）で、1 回の組み立ての中にアトラスの作り直しが残らない、(f) 小さいアトラス（一辺 256 など）で組み立ての途中に作り直しを起こし、返った頂点のグリフの UV が、返った時点のアトラスの中身と合う（作り直す前の UV が残らない。T031 の組み立て直し）、(g) `StudioOverlay.setAtlasDim`: 同じ一辺では `generation` が変わらず、違う一辺では一辺が変わって `generation` が 1 増え、`dirty` が立ち、その後の組み立てが通る。
- [x] T024 [P] [US3] [拡大率] アトラスの試験（`src/ui/glyph_atlas.zig`・`src/ui/ttf_rasterizer.zig`。赤でよい）。小さいアトラスで溢れさせると `generation` が 1 増えること。`max_px_size` が 96 で、72px（18px × 4.0）が切られないこと。
- [x] T025 [P] [US3] [拡大率] 窓の試験（`src/platform/window.zig`。赤でよい）。`WM_DPICHANGED` の `wParam` の下位 16 ビットから DPI を取り出す関数（【新】`win32DpiFromWParam(wparam: usize) u32`）と、DPI から拡大率への換算（120 → 1.25 など。`ui_scale.fromDpi`）。今の「win32 DPI scaling ...」の試験は残す。
- [x] T026 [P] [US3] [書き出し] 描画の試験（`src/render/vk_context.zig`。赤でよい）。`RenderParams.ui_scale` を宣言し（既定 1.0、まだ使わない）、(a) SC-008-6: 同じデータ・設定で、GUI の overlay の `ui_scale` が 1.0 と 1.25 のときに書き出した PNG の画素が一致すること、(b) オフスクリーンの描画に `ui_scale = 2.0` を明示して渡すと、ヘアラインの輪が 2 物理ピクセル、既定（渡さない）では 008 の前と同じ 1 ピクセルであること（スワップチェーンへの描画は、試験の環境に窓が無いので見られない。未確認の欄）、(c) 拡大率 1.25・2.0・4.0 の UI を描いて `validation_errors: 0`。

### 実装

- [x] T027 [US3] [拡大率] 文字の下回りを実装する（`src/ui/ttf_rasterizer.zig`・`src/ui/glyph_atlas.zig`）。`max_px_size` を 96 に上げ、`GlyphAtlas.generation` を足す（`data-model.md` の `GlyphAtlas.generation`・`ttf_rasterizer.max_px_size`）。T024 を緑にする。
- [x] T028 [US3] [拡大率] overlay の出力を物理ピクセルにする（`src/ui/studio_overlay.zig`、アイコンは `src/ui/vector_icons.zig` に物理の箱を渡す形が要れば）。レイアウトと当たり判定は、論理の画面（`width / ui_scale` × `height / ui_scale`、小数のまま）で今のまま計算する。頂点が配列に入る `emitQuad`・`emitOrientedLine`・`emitIconAA` と `emitTextLeft` で、位置・`params` の半幅・半高・角丸・影の `uv` に `ui_scale` を掛ける（アトラスの `uv` には掛けない）。アイコンは物理の箱（中心と大きさを拡大率倍したもの）から作る。`ui_scale == 1.0` は今と同じ頂点になる（T001 が通る）。
- [x] T029 [US3] [拡大率] 文字の置き方と細い線を実装する（`src/ui/studio_overlay.zig`）。文字は `ui_scale.textPx` の大きさでラスタライズし、物理ピクセルの整数に置く。文字の幅は、その大きさで測って `ui_scale` で割り、レイアウトに使う。細い矩形（区切り線 3 か所・キャレット 2 か所）は太さ `max(1, round(太さ × 拡大率))`・位置は整数。ヘアラインの輪を付ける矩形は、`ui_scale` が 1.0 でないとき端を整数にそろえる。並べて比較の区切り線は、描画と同じ物理の大きさで `computeComparisonPanes` を呼んで決める。拡大率 1.0 では、この処理を通さない。
- [x] T030 [US3] [拡大率] 入力の 5 つの入口で `state.ui_scale` で割る（`src/ui/studio_overlay.zig`。`isPointerOverUi`・`handlePointerDown`・`handlePointerMove`・`handlePointerUp`・`handleScroll`）。`delta_steps` は変えない。
- [x] T031 [US3] [拡大率] `buildExportHudVertices` を `ui_scale` に関係なく 1.0 にし、3 つの頂点の組み立て関数（`buildVertices`・`buildExportProgressVertices`・`buildExportHudVertices`）に、アトラスの世代による 1 回だけの組み立て直しを入れる（`src/ui/studio_overlay.zig`）。`StudioOverlay.setAtlasDim` を実装する。T022・T023 を緑にする。
- [x] T032 [P] [US3] [拡大率] 窓の拡大率の読み取りを実装する（`src/platform/window.zig`）。Win32: 窓を作ったときの `GetDpiForWindow`（無い環境ではシステムの DPI）を `Win32Native` に保持し、`WM_DPICHANGED` で `lParam` の矩形に `SetWindowPos` で合わせ、新しい DPI を保持して `redraw_requested` を立てる。macOS: 今ある `CocoaNative.scale`（`backingScaleFactor`）を返し、変化で `redraw_requested` を立てる。X11・その他: 1.0。ポインタの座標・`framebufferSize`・`resize` の値は物理ピクセルのまま。T025 を緑にする。
- [x] T033 [US3] [書き出し] 拡大率を配線する（`src/render/vk_context.zig`）。T008・T009（拡大率の受け口）の後。US1 の `vk_context.zig` の作業（T020・T021）と同じ担当なので、その後に行う。GUI の主ループが `ui_scale.clampUiScale(win.contentScale())` を毎回読み、`UiSnapshotState.ui_scale` を作るすべての箇所と `RenderParams.ui_scale` に入れる。前の値と違えば描き直し、`overlay.setAtlasDim(ui_scale.atlasDim(新しい値))` を呼ぶ（書き出し中は呼ばず、抜けてから。受け渡しの約束 3）。書き出し中のカードの描き直しでも、描き直すたびに同じ式で拡大率を読み直す（T020。`ExportEventDrain` は拡大率を持たないので、イベントでは知らない）。ポインタの座標は物理のまま渡す。
- [x] T034 [US3] [書き出し] push 定数とアトラスの一辺を配線する（`src/render/vk_context.zig`）。`recordDrawCommands` が `UiPushConstants.hairline_px` に `ui_scale.hairlinePx(params.ui_scale)` を入れる（`data-model.md` の `RenderParams.ui_scale`）。GUI の `StudioOverlay.init` の呼び出しに `ui_scale.atlasDim(最初の拡大率)` を渡す。オフスクリーン・書き出しは既定の 1.0 のまま。T026 を緑にする。
- [x] T035 [US3] [拡大率] 拡大した見た目を目で確かめる。試験用の描画で、拡大率 1.25・2.0 の画面（メイン、書き出しモーダル、ピッカー、書き出し中のカード）を PNG に保存して見て、にじみ・はみ出し・部品のずれが無いことを確かめる。見つけた点は直す。Linux（X11）は拡大率 1.0 なので、画面での確認はできない（「未確認の欄」に書く）。

**Checkpoint**: T022〜T026 の試験が通る。T001 のハッシュが変わっていない。

## Phase 5: US2 H.264・H.265 の注意書き（P2）

**Goal**: GUI・CLI・MCP の注意書きが新しい 1 文になる（FR-006）。

**Independent Test**: 3 つの出し先で文面が固定の文字列と 100% 一致する（SC-008-3）。

- [x] T036 [P] [US2] [小変更] 注意書きの試験を、定数どうしの比べから固定の文字列に変える（赤でよい）。`src/export/ffmpeg_locator.zig` に、文面「H.264・H.265 は同梱の ffmpeg に含まれていません。指定した ffmpeg か、PATH にある ffmpeg を使います。」そのものを書いた試験を 1 つ足す。`src/mcp/server.zig` の `warnings` の試験は、`h26x_warning` ではなく同じ固定の文字列と比べる。
- [x] T037 [P] [US2] [拡大率] `src/ui/studio_overlay.zig` の「export modal shows the H.264 / H.265 warning ...」の `h26x_warning` との比べを、同じ固定の文字列との比べに変える（1 行。欄の高さの試験は変えない）。
- [x] T038 [US2] [小変更] `ffmpeg_locator.h26x_warning` の 2 文目（特許の文）を消す（`src/export/ffmpeg_locator.zig`）。GUI・CLI・MCP はこの定数だけを参照しているので、ほかは変えない。GUI の注意書きの欄の高さ（2 行分）は変えない。`README.md` の説明は残す。T036・T037 を緑にする。
- [x] T039 [P] [US2] [小変更] `tools/ffmpeg/e2e.sh` の H.264 の注意書きの確認を、行の頭の一致（`grep -c '^warning: ...'`）から、行の全体の一致（`grep -cx`）に変える。後ろに文が続かないことを見る。

## Phase 6: US4 ビルドの道具の確認（P3）

**Goal**: 道具が足りないとき、ソースを取りに行く前に、足りない道具とパッケージ名がすべて出て止まる（FR-012）。

**Independent Test**: 道具が 1 つ足りない環境で `tools/ffmpeg/build.sh` を動かし、ダウンロードの前に名前とパッケージ名が出て、終了コード 3 で止まる（SC-008-7）。

- [x] T040 [US4] [小変更] `tools/ffmpeg/e2e.sh` に、道具の確認の節を足す（赤でよい。ffmpeg の同梱物を使う節とは独立に動くようにする）。(a) `dirname` だけを置いたフォルダを PATH にして（`build.sh` は 15 行で `dirname` を使う。今は空の PATH で `dirname: command not found`・終了コード 1 になることを 2026-12-13 に確かめた）、`x86_64-windows` で `contracts/cli-and-tools.md` 2.3 の形の出力、並ぶ道具が 2.2 の「すべてのターゲット」と `x86_64-windows` の一覧の全部（`perl`・`xz`・`gzip`・`nproc`・`x86_64-w64-mingw32-nm` を含む）、終了コード 3、`dist/` と作業フォルダが作られないこと、(b) 必要な道具の見せかけ（`exit 0` するスクリプト）を並べた PATH から `x86_64-w64-mingw32-ar` だけを抜くと、その 1 つだけが「パッケージ: mingw-w64」で出ること、(c) macOS 向けは `zig`・`llvm-nm`・`llvm-strip` を確かめ、スクリプトが作るラッパーは確かめないこと、を見る。`bash` は絶対パスで呼ぶ。(b)(c) の見せかけの PATH にも、本物の `dirname` を入れる（`exit 0` するだけの `dirname` では 15 行の `cd` が失敗する）。
- [x] T041 [US4] [小変更] `tools/ffmpeg/build.sh` に道具の確認を足す。ターゲットの名前を確かめた後・作業フォルダを作る前（今の `mkdir` の前）に置く（`contracts/cli-and-tools.md` 2.1）。道具と Ubuntu のパッケージ名の対応表（`contracts/cli-and-tools.md` 2.2。`perl`・`xz`・`gzip`・`nproc`・各ターゲットの `nm` を含め、`python3` は確かめない）を持ち、足りないものをすべて集めて標準エラーに出し、終了コード 3 で止まる。そろっているときは何も出さない。今は 19 行の `jobs="$(nproc)"` が `case` より前にあり、`nproc` が無いと確認に届く前に止まる。`nproc` の呼び出しを、道具の確認の後へ移す（確認より前で、確かめる対象の道具を呼ばない）。macOS 向けは、`case` の中でラッパーを作っている（`mkdir`・`cat`・`chmod`。今の 55〜75 行付近）。確認は、これより前に済ませる（ラッパーを作った後では、足りないときにもラッパーのフォルダができてしまう）。道具の確認の中は bash の組み込みだけで書く（`sort`・`tr`・`cat` などを使わない。パッケージ名の重複も組み込みで消す）。`bash -n` を通し、T040 を緑にする。

**Checkpoint**: T040 が通る。

## Phase 7: 検証の整理と Quint のモデル（`research.md` 8 節）

**Purpose**: 004 のモデルにしか無い検査を 005 へ移して 004 を消し、005 の `exportProgressFlushInv` を直す。ほかのファイルと重ならないので、T001 の後なら Phase 3〜6 と並べて進めてよい。順序は plan 5 節のとおり。

- [x] T042 [P] [Quint] 004 の `multiLayerStepSyncInv` にしか無い検査を、005 の `specs/005-simulation-comparison/layer_sync.qnt` へ移す。新しい不変条件は `allInvariants` に入れる。
  - 世代の順序（`rendered_epoch >= 0`・`rendered_epoch <= latest_epoch`・`active_epoch <= latest_epoch`・`Busy` なら `active_epoch > rendered_epoch`）: 005 には世代の変数（`latest_epoch`・`active_epoch`・`rendered_epoch`）がもうあるので、不変条件 `epochOrderInv` として足すだけ。005 の写しに足して `quint run --max-samples=20000 --max-steps=30` で `[ok]` を確かめた（2026-12-13。`verify` はまだ）。
  - 層が無いときの扱い（`not(layer1.present)` なら、いつでも `rendered_l1.uploaded == false`）: これも 004 にしか無い（005 は、落ち着いたときだけ見ている）。同じ写しで `[ok]` を確かめた。`epochOrderInv` と並べて `absentLayerInv` として足す。
  - 表現（`rendered_l*.repr == layer*.repr`）: 005 には `repr` が 1 件も無い。`LayerSpec` と `LayerRenderState`（とワーカーが持つ写し）に `repr: ReprMode`（004 と同じ `ReprAuto` ほか）を足し、`addSecondLayer` が `repr` を選べるようにし、`workerCommitAtomic` で写す。`atomicMultiLayerSyncInv` の落ち着いたときの条件に `rendered_l*.repr == layer*.repr` を足す。コードでは、表現が変わった層は `uploaded_step = null` にして読み込み直しを求めている（`vk_context.zig` の 1985〜1993 行を読んだ範囲）。モデルでは世代を進める形にする。実装の前に、表現を変える操作の入口（`layer_manager.zig` の 605 行付近と、その呼び出し元）を読んで、合うことを確かめる。
  - `quint typecheck`・`quint run --invariant=allInvariants --max-samples=1000`・`quint verify --invariant=allInvariants --max-steps=10`（005 の quickstart と同じ引数。今は verify が約 160 秒）が違反なしで通ることを確かめる。`repr` を足して verify が終わらない・通らないときは、止めて判断を待つ（`plan.md` の Risks）。
  - 結果（2026-12-13。`p3-dev`、quint 0.35.0、写しで実行し、リポジトリのファイルと `cmp` で同じことを確かめた）: `epochOrderInv`・`absentLayerInv` を足し、`repr` を `LayerSpec`・`LayerRenderState` に足した（`addSecondLayer(sc, r)`、`workerCommitAtomic` が `active_l*.repr` を写す）。不変条件は 7 個から 9 個。`typecheck` は終了コード 0。`run --max-samples=1000` は `[ok]`（1.4 秒）、`run --max-samples=20000 --max-steps=30` は `[ok]`（6.8 秒）、`verify --max-steps=10` は `[ok]`（306 秒。足す前は約 160 秒）。
  - 表現を変える操作の入口（`vk_context.zig` の 5286〜5296 行）を読んだ。コードは、スロットの表現をその場で変え、ワイヤーフレームの辺が GPU に無いときだけ読み込み直す。モデルは 004 と同じく、いつも世代を進めて読み込み直す形にした（コードより厳しい側の写し方）。
- [x] T043 [Quint] 移した検査が、壊すと破れることを確かめる。作業ツリーを汚さないよう写しで、世代の順序（`rendered_epoch` が `latest_epoch` を超える）、層が無いときの扱い（`removeSecondLayer` の後も `rendered_l1.uploaded` が真のまま）、`repr`（`workerCommitAtomic` が `repr` を写さない）を 1 か所ずつ壊し、対応する不変条件が `[violation]` になることを見る。結果をこのタスクに書く。
  - 結果（2026-12-13。`quint run --max-samples=20000 --max-steps=30`、写しで実行）。4 通りとも `[violation]`（期待どおり）。
    - `workerCommitAtomic` で `rendered_epoch' = active_epoch + 1` にする → `epochOrderInv` が `[violation]`。
    - `workerStart` の `rendered_epoch < latest_epoch` を外す → `epochOrderInv` が `[violation]`。
    - `removeSecondLayer` で `rendered_l1' = rendered_l1` にする → `absentLayerInv` が `[violation]`。
    - `workerCommitAtomic` で層 1 の `repr` を写さない（`ReprAuto` のまま）→ `atomicMultiLayerSyncInv` が `[violation]`。
- [x] T044 [Quint] 005 の `exportProgressFlushInv` を直す。`finishExport` の `export_progress_flushed' = true`（今は 419 行付近）をやめ、値を変えない形にする。3 通りを確かめる: 直した形（ガードあり）は `[ok]`、ガードを外すと `[violation]`、今までの形ではガードを外しても `[ok]` だったこと（直す前の確認）。
  - 結果（2026-12-13。`quint run --invariant=exportProgressFlushInv --max-samples=20000 --max-steps=30`、写しで実行）。`finishExport` の代入を `export_progress_flushed' = export_progress_flushed` に直した。
    - 直した形（ガードあり）: `[ok]`（5.2 秒）。
    - 直した形からガード 2 つ（`ui_drawn.modal == ExportingProgressModal`・`export_progress_flushed == true`）を外す: `[violation]`。
    - 直す前の形からガード 2 つを外す: `[ok]`（直す前は、ガードを外しても破れなかった）。
    - 直した後の 005 の全体（T042 の分を含む最終形）: `typecheck` は終了コード 0、`run --invariant=allInvariants --max-samples=1000` は `[ok]`（0.7 秒）、`verify --invariant=allInvariants --max-steps=10` は `[ok]`（168 秒）。
- [x] T045 [Quint] `specs/004-ux-and-layers/layer_sync.qnt` を消す。T042〜T044 が済んでから。削除は `set -euo pipefail`・`rm -f -- "${F:?}"` の形で、対象のパスを確かめてから行う。
  - 結果（2026-12-13）: 消した。`git status --short` に `D specs/004-ux-and-layers/layer_sync.qnt` が出る。
- [x] T046 [Quint] 004 の `layer_sync.qnt` を名前で挙げる文書を洗い出す（`grep -rn '004-ux-and-layers/layer_sync' specs`）。`specs/current/spec.md` は T062、008 の文書は変えない。残る 004 の文書（`spec.md`・`plan.md`・`research.md`・`data-model.md`・`quickstart.md`・`tasks.md`・`checklists/`）は、過去の feature の記録なので本文は書き換えない。`quickstart.md` の quint のコマンドも含めて、004 の文書は 1 行も変えない（利用者の判断 2026-12-13: spec-kit の規約に従う。`specs/current/spec.md` の「この文書について」に「`specs/NNN-*/` は経緯として残し、書き換えない」とある）。名指している箇所の一覧（ファイルと行）だけをこのタスクに書く。
  - 利用者の判断（2026-12-13）: 004 の文書は、`quickstart.md` も含めて 1 行も変えない。変えていない。
  - 一覧（`grep -rn 'layer_sync' specs/004-ux-and-layers`。消したモデルを名指す箇所。ファイルと行）。
    - `specs/004-ux-and-layers/spec.md`: 156 行。
    - `specs/004-ux-and-layers/plan.md`: 27・50・52・64 行。
    - `specs/004-ux-and-layers/research.md`: 98・114・129 行。
    - `specs/004-ux-and-layers/data-model.md`: 104・141 行。
    - `specs/004-ux-and-layers/quickstart.md`: 7・8 行（quint のコマンド。このままでは動かない。同じコマンドは 005 の `quickstart.md` の 50・51 行にある）。
    - `specs/004-ux-and-layers/tasks.md`: 7・9・68・79・92 行。
    - `specs/004-ux-and-layers/checklists/requirements.md`: 33 行。
  - 004 の外で、004 のモデルをパスで名指すのは `specs/current/spec.md` の 596 行（QA-002）だけ。T062 で直す。005 の文書と `src/` の `layer_sync.qnt` は、005 のモデルを指している（`src/` の `multiLayerStepSyncInv` の 3 か所は T047・T048）。
- [x] T047 [書き出し] `src/export/video_exporter.zig` の、消した 004 の不変条件 `multiLayerStepSyncInv` を名指すコメント 2 か所（303 行・2084 行付近）を、005 で同じこと（層ごとのステップの一致）を見ている `atomicMultiLayerSyncInv`（今もある名前）に直す（コメントの文面だけ）。T045 と同じ時期に行う。
- [x] T048 [小変更] `src/mcp/server.zig` の、同じく `multiLayerStepSyncInv` を名指すコメント 1 か所（1809 行付近）を、`atomicMultiLayerSyncInv` に直す（コメントの文面だけ）。T045 と同じ時期に行う。

## Phase 8: 実装の確認

**Purpose**: 実装の直後に全体の試験を流す。

- [x] T049 [小変更] `run zig build test --summary all` を流す。試験の件数が T002 の件数より減っていないこと、`validation_errors: 0`、T001 のハッシュ（「書き出し中」の 1 件は T016 で採り直した後の値）が変わっていないことを確かめる。失敗は、該当するファイルの担当へ戻す（担当を越えて直さない）。

## Phase 9: simplify（006〜008 のまだコミットしていない変更全体）

**Purpose**: 実装がすべて終わってから、実装の担当とは別の [simplify] の担当が、変更全体に 1 回かける。その間、ほかの担当は手を止める（同じファイルを 2 つの担当が直さない）。

- [x] T050 [simplify] `/simplify` を、006・007・008 のまだコミットしていない変更全体に対して行う。振る舞いを変えない。T001 のハッシュ、`ExportProgress`・`ProgressHook` などの受け渡しの約束の名前、`contracts/` の決まりを変えない。変えたファイルと理由を一覧にする。
- [x] T051 [小変更] T049 と同じ確認を、simplify の後にもう一度行う。

## Phase 10: improve-code（査読つき）

**Purpose**: 提案までを出し、査読してから、採るものだけを直す。

- [x] T052 [拡大率] `/improve-code` を、008 で足した・変えた行（`ExportProgress` まわり、`ProgressPresenter`、`ui_scale.zig`、overlay の拡大、アトラスの世代、`build.sh` の道具の確認）に対して行い、改善案の一覧（効果・トレードオフ・根拠つき）を出す。コードは書き換えない。
- [x] T053 [書き出し] T052 の一覧を査読する。各案を、(a) 008 の範囲内か、(b) 他の人が移しただけのコード・テストを書き換えていないか、(c) 振る舞いが変わらないか、で採る・採らないに分ける。範囲外・移しただけのコードは採らない。main から振る舞いが変わって、監視・発報・ログの数え方に効く案は、採らずに「相談が必要」の案として別に出す。
- [x] T054 [書き出し] 採った案のうち、`src/export/video_exporter.zig`・`src/render/vk_context.zig` の分を直す（無ければ省く）。
- [x] T055 [拡大率] 採った案のうち、`src/ui/`・`src/platform/window.zig` の分を直す（無ければ省く）。
- [x] T056 [小変更] 採った案のうち、`tools/ffmpeg/`・`ffmpeg_locator.zig`・注意書き関係の分を直す（無ければ省く）。
- [x] T057 [小変更] T049 と同じ確認を、improve-code の反映の後にもう一度行う。

## Phase 11: 全部の確認と現行仕様への書き写し

**Purpose**: 完了のゲート。コマンドは Docker の `p3-dev:latest`（ffmpeg のビルドの確認は `p3-ffmpeg-build:latest`）で行う。

- [x] T058 [小変更] 全部の確認（Quint 以外）。
  - `run zig build test --summary all`: すべて通る。`validation_errors: 0`。
  - `spirv-val`: `shaders/spv/` のすべてが通る。`git diff --stat -- shaders/` が空（shader を変えていない）。
  - 5 ターゲットのクロスビルド（`for t in x86_64-linux aarch64-linux x86_64-windows aarch64-macos x86_64-macos; do run zig build -Dtarget="$t" || echo "FAILED: $t"; done`）: 5 つとも終了コード 0。
  - `tools/ffmpeg/e2e.sh`: 今までの 22 項目と、T039・T040 の分がすべて通る。
- [x] T059 [Quint] Quint の全モデルの `typecheck`・`run`・`verify` を流す: `specs/001-mvp/streaming.qnt`・`specs/002-viewer-studio/playback.qnt`・`specs/003-cross-platform/ui_viewport.qnt`・`specs/005-simulation-comparison/layer_sync.qnt`・`specs/008-export-progress-ui-scale/export_progress.qnt`（004 は消えている）。引数はモデルごと。008 は、`run --invariant=allInvariants --max-samples=100000 --max-steps=40` と `verify --invariant=allInvariants --max-steps=20`（約 270 秒）。001・002・003・005 は、今までと同じ `run --invariant=allInvariants --max-samples=1000` と `verify --invariant=allInvariants --max-steps=10`（003・004・005 は quickstart・plan に書かれた引数。001・002 は引数の記録が無いので同じ値にそろえる。所要は、005 が今 約 160 秒、003 が約 28 秒、001 が約 25 秒、002 が約 28 秒。001・002 は 2026-12-13 に写しで流して `[ok]`）。008 は到達の確認（`witnessNoSuccess` など 6 つが `[violation]`）も流す。実装でモデルとずれた点があれば、モデルを直して流し直す。
- [x] T060 [小変更] `tools/ffmpeg/build.sh` の道具の確認を、5 ターゲット（`x86_64-linux`・`aarch64-linux`・`x86_64-windows`・`aarch64-macos`・`x86_64-macos`）のそれぞれで確かめる。
  - `p3-dev`（道具が無い。リポジトリは読み取り専用で渡す）: 先に `command -v` で、そのターゲットの一覧（`contracts/cli-and-tools.md` 2.2）のうち `p3-dev` に無いものを控える。出た道具がそれと一致して、`exit=3`（`p3-dev` には `curl`・`tar`・`zig` などがあるので、一覧の全部は出ない）。ダウンロードは始まらず、何も作られない。
  - `p3-ffmpeg-build`（道具がある。`--network none`）: そのターゲットの `ar` を PATH から隠すと、その 1 つだけが出て `exit=3`。隠さないと、道具の確認を通って、ソースの取得（ネットワークなしで失敗）まで進む。
- [x] T061 [小変更] 下の「未確認の欄」を、実際に確かめた結果で埋める。確かめられなかったものは「未確認（理由）」のまま残す。
- [x] T062 [小変更] `specs/current/spec.md` に、008 の差分を書き写す。最後の段階（T058〜T061 の後）に行う。
  - 追加（ADDED）: UI-025・UI-AC20・EXP-017・PLAT-008。
  - 変更（MODIFIED）: EXP-007・EXP-013・EXP-AC09・EXP-016（477 行付近の文面）・UI-007・UI-021・UI-AC12・QA-002（Quint の一覧から 004 を外し、008 の `export_progress.qnt` を足す）・LAYER-016（`specs/005-simulation-comparison/layer_sync.qnt`）。
  - `ExportConfig` の説明に `progress` を足す。007 の反映（T001）と同じ形で、確認状況の行に日付と結果を書く。
  - 削除（REMOVED）: なし。

## 未確認の欄

実機・環境の都合で確かめられないものは、ここに「未確認（理由）」と書く。確かめられたものは、確かめた方法と結果に書き換える。

- Windows の 125% の見た目（FR-007・FR-008・US3 の 1）: 未確認（手元の Windows が、スマートアプリコントロールで署名の無い exe を止めるため。Code Integrity のイベント 3118）。代わりに T035 の試験用の描画で見る。
- 窓を拡大率の違う画面へ移したときの描き直し（`WM_DPICHANGED`、FR-010・US3 の 4）: 未確認（同上）。T025 で DPI の取り出しと換算だけを試験する。
- Windows で、書き出し中に窓が「応答なし」にならないこと（FR-002・US1 の 2）: 未確認（同上）。T015 で、窓のイベントを汲むフックが書き出しの間に呼ばれ続けることまでを試験する。
- Windows で、窓をドラッグしている間の挙動（描き直しが止まり、離すと続きから進む。利用者の判断 2026-12-12、案 A）: 未確認（同上。主スレッドが OS の中で止まるのは、`research.md` 3 節の読みであり、実機で見ていない）。
- 書き出し中の、スワップチェーンへのカードの描画・`error.OutOfDate` での作り直し・最小化で描かないこと・本物の窓からのイベントの汲み取り（T020・T021）、拡大率が変わったときの主ループの描き直しとアトラスの一辺の切り替え（T033）: 未確認（試験の環境 `p3-dev` に窓が無く、`PlatformWindow` を作る試験が今も 1 件も無いため）。自動で見るのは、時計・描画・イベントを差し替えた `ProgressPresenter`（T015）、`exportEventAction`（T006）、オフスクリーンの描画（T015・T026）、`setAtlasDim`（T023）まで。
- macOS の `backingScaleFactor` を使った拡大の見た目: 未確認（macOS の実機が無いため）。クロスビルドが通ることまでを確かめる。
- Linux（X11）の拡大率: 拡大率は 1.0 のままで、確かめられるのは 1.0 の見た目だけ（Assumptions）。
- `python3`・`perl` が無いときの `build.sh` の表示: 未確認（各ライブラリの configure・cmake まで進める必要があるため。`python3` は確かめない決め。`perl` は確かめる）。
- Windows の実機での、ffmpeg の調べ（`ffmpeg -encoders`）の所要時間: 未確認（実機で動かせないため。`p3-dev` では初回 256 ミリ秒、2 回目以降 31 ミリ秒）。

## 依存と並べ方

- T001 → すべて。
- Phase 2: T003 → T004。T005 → T008。T006 → T007。T003・T005・T006・T009 は並べてよい。
- Phase 3: T010・T011 → T012〜T015（T010 は `video_exporter.zig`・`vk_context.zig` の試験を触るので、T012〜T015 より前）。T016（[拡大率]）と T017（[書き出し]）は並べてよい。T017 → T018 → T019 → T020 → T021。T020 は T016 の後。T014 は T008 の後。
- Phase 4: T022 → T023（同じファイル）。T024・T025・T026 は並べてよい。T016 → T028。T027 → T028 → T029 → T030 → T031（同じファイル）。T032 は T025 の後で、T028〜T031 と並べてよい。T033・T034 は T008・T009・T021 の後（T033 → T034）。T035 は T031・T034 の後。
- Phase 5〜7 は、T001 の後ならほかの Phase と並べてよい。Phase 7 の中は T042 → T043・T044 → T045 → T046。T047・T048 は T045 と同じ時期（T042 の名前を待たない）。
- Phase 8 は Phase 3〜7 のすべての後。Phase 9 → Phase 10 → Phase 11。T062 は最後。

### 並べて進める例

- 最初の分かれ目（T001・T002 の後）: [拡大率]（T003→T004、T008、T009）、[書き出し]（T005、T006→T007）、[小変更]（T036・T039→T038、T040→T041）、[Quint]（T042→T043・T044→T045→T046）を、同時に進める。
- Phase 3・4 の間: [書き出し] は T017〜T021 を進め、[拡大率] は T016 のあと T022〜T032 を進める。[書き出し] は T021 の後で T033・T034 に入る。

## 進め方

- 先に終わらせる: T001 → Phase 2 → US1（Phase 3）。進み具合が止まって見える不安が、この feature の出発点。
- 次に US3（Phase 4）。US2・US4・Quint の整理は、手の空いた担当が並べて進める。
- 1 つのストーリーが終わるごとに、そのストーリーの試験が通ることを見てから次へ進む。

## 試験の対応表

### 成功の基準（SC）

| 基準 | 確かめる試験 |
|---|---|
| SC-008-1 | ・T015（60 フレーム、試験用の時計、数が 1 ずつ増えて「60 / 60」、間隔が範囲内）<br>・T012（フックの契機と値） |
| SC-008-2 | ・T012（読み始めまで 1 秒待つ試験用の ffmpeg で、フックの間隔が 0.5 秒以下）<br>・Windows の実機は未確認の欄 |
| SC-008-3 | ・T036（`ffmpeg_locator.zig` の固定の文字列、`server.zig` の `warnings`）<br>・T037（GUI の注意書きの行）<br>・T039（`e2e.sh`、CLI の標準エラーの行の全体一致） |
| SC-008-4 | ・T022（部品の矩形が拡大率倍、誤差 1 物理ピクセル以内）<br>・T023（グリフの小数誤差 0.0px、部品の中心のクリック）<br>・T035（目視） |
| SC-008-5 | ・T001（1.0 の頂点のハッシュ。変更前に固定）<br>・T049・T051・T057・T058（変更後に同じ値で通ること） |
| SC-008-6 | ・T026（GUI の拡大率 1.0 と 1.25 で書き出した PNG の画素が一致）<br>・T023（HUD の頂点が拡大率に関係なく同じ） |
| SC-008-7 | ・T040（`e2e.sh` の道具の確認の節）<br>・T060（5 ターゲットのそれぞれ） |

### 機能要件（FR）

| 要件 | 確かめる試験 |
|---|---|
| FR-001 | ・T011（カードの見出し・バー・数・印）<br>・T015（フレームごとの描き直し） |
| FR-002 | ・T006（`exportEventAction`。イベントの種類ごとの扱い）<br>・T015（書き出し中のイベントの扱い、抜けるときの破棄）<br>・T012（フックが呼ばれ続ける）<br>・`export_progress.qnt`（`noStaleInputInv`・`closeDeferredInv`。T059）<br>・Windows の「応答なし」は未確認の欄 |
| FR-003 | ・T011（`finishing` のカード）<br>・T012（`{全体, 全体, finishing}`）<br>・T015（`finishing` の間の描き直し） |
| FR-004 | ・T006・T007（`progressRedrawDue`）<br>・T015（時計での間隔）<br>・T012（0.5 秒以下） |
| FR-005 | ・T014（フックの有無でバイト一致）<br>・T013（結果が `null` のときと同じ）<br>・T049（CLI・MCP の今の試験が通る）<br>・T058（`e2e.sh`） |
| FR-006 | ・T036・T037・T039（SC-008-3 と同じ） |
| FR-007 | ・T003・T004（範囲、DPI の換算）<br>・T022（各部品の拡大）<br>・T025（DPI の取り出し）<br>・Windows の 125% は未確認の欄 |
| FR-008 | ・T023（グリフの整数の物理ピクセル）<br>・T022（細い矩形の太さ）<br>・T003（`hairlinePx`）<br>・T026（`hairline_px` の値） |
| FR-009 | ・T023（部品の中心のクリック、ホバー、ドラッグ、ホイール） |
| FR-010 | ・T025（`WM_DPICHANGED` の DPI の取り出し）<br>・T023（`setAtlasDim`）<br>・移った後の描き直しは未確認の欄 |
| FR-011 | ・T023（HUD の頂点）<br>・T026（PNG の画素） |
| FR-012 | ・T040（`e2e.sh`）<br>・T060（5 ターゲット） |

### 検証の棚卸し（`research.md` 8 節）で直すと決めたもの

- 重なっている書き出しの試験の整理: T010。
- 注意書きの文面を固定の文字列で確かめる試験: T036・T037。
- `e2e.sh` の一致を行の全体にする: T039。
- 書き出しの始まりから完了までの統合試験（確かめる式の無い画像の試験を含む）: T015。
- 拡大率ごとの試験への広げ直し（グリフが整数）: T023。
- 書き出し中・完了のカードの試験に数・仕上げ中を足す: T011。
- 005 の `exportProgressFlushInv` の直し: T044。
- 004 の `layer_sync.qnt` の整理（検査を 005 へ移す → 消す）と、名前で挙げる文書: T042〜T048、T062（QA-002・LAYER-016）。
- 名前だけ古い試験（`studio_overlay.zig` の 2 件）: `research.md` 8.3 が「008 では扱わない」としているので入れない。

## 実施の記録（2026-12-13）

上の各タスクの本文は書いたときのまま残し、実際に行ったことと、本文と違った点をここに書く。

### 本文と違った点

- T010: 後者（`video_exporter.zig` の試験）にだけある確認は無かった。後者の確認の式 9 個は、すべて前者（`vk_context.zig` の「video_exporter headless snapshot and animation export on llvmpipe with validation」の 14 個）に同じ形で入っていた。そのため後者を消すだけにした。寄せた式は 0 個で、試験の件数は 1 減った。前者の名前は変えていない（前者の 4 番は本物の turntable の mp4 のため）。
- T058: `tools/ffmpeg/e2e.sh` の項目は「22 項目と T039・T040 の分」ではなく、35 項目だった。T040・T041 の道具の確認、improve-code の T1（誤ったターゲット名の確認）を含む。
- T059: 005 の `verify` の所要は、約 160 秒ではなく約 250 秒だった。T042 で `repr` を足したため。

### 追加したこと（Phase 9・10）

- simplify（T050）: 振る舞いを変えずに、重複・古いコメント・要らない引数を減らした。黙ってエラーを捨てていた 4 か所（`setAtlasDim` の失敗、カードの描画の失敗、完了画面の ffmpeg の行、書き込みスレッドを起こせないとき）は、`std.log.warn` で原因を出す形にした。`build.sh`・`e2e.sh` は、止まったときに行・終了コード・コマンドを出す。
- improve-code（T052〜T056）: 27 案を出し、査読で「採る 13・採らない 11・相談 3」に分けた。
  - 採った案: E1〜E5、S1、S4、T1、T3、T4、T7、C2、C3。
  - 相談した案: T5 は 008 で入れた（利用者の判断 2026-12-13）。C7c・C7d（と、それに付く C7a・C7b）は今は行わない（利用者の判断 2026-12-13、下の「見送った候補」）。
  - C2 で、拡大率 2.0 と 4.0 で長い名前（漢字 255 字）が並ぶと文字が崩れる不具合を直した。直す前のコードで落ちる試験を足した。拡大率 1.0 は今の経路のままで、SC-008-5 の 9 個の定数は変わらない。

### 全部の確認の結果（T057〜T060、`p3-dev`・`p3-ffmpeg-build`）

- `zig build test --summary all`: 385/385 通過。T002 の 340 件から減っていない。
- `spirv-val`: `shaders/spv/` の 4 ファイルとも通過した。`git diff HEAD -- shaders/` は空。
- 5 ターゲットのクロスビルド（x86_64-linux・aarch64-linux・x86_64-windows・aarch64-macos・x86_64-macos）: すべて終了コード 0。
- `tools/ffmpeg/e2e.sh`（`p3-dev`、`--network none`）: 35 項目すべて ok、`all checks passed`。
- Quint（quint 0.35.0）:
  - 001・002・003・005: `typecheck` は通過。`run --invariant=allInvariants --max-samples=1000` と `verify --invariant=allInvariants --max-steps=10` は、すべて `[ok]`。`verify` の所要は、001 が 50 秒、002 が 37 秒、003 が 32 秒、005 が 247 秒。
  - 008: `run --max-samples=100000 --max-steps=40` は `[ok]`、`verify --max-steps=20` は `[ok]`（257 秒）。到達の確認 6 つ（`witnessNoSuccess`・`witnessNoFallbackSuccess`・`witnessNoFailure`・`witnessNoDeferredClose`・`witnessNoFullQueue`・`witnessNoLateInput`）は、すべて `[violation]`（期待どおり）。
  - 004 の `layer_sync.qnt` は T045 で消した。
- T060（`build.sh` の道具の確認）:
  - `p3-dev`: 5 ターゲットとも、`p3-dev` に無い道具だけが出て `exit=3`。作業フォルダは作られなかった。
  - `p3-ffmpeg-build`: 道具を 1 つ隠すと、その 1 つだけが出て `exit=3` になった。隠したのは、Linux・Windows 向けが `ar`、macOS 向けが `llvm-nm`（macOS 向けの `ar` はスクリプトが作るラッパーで、確認の対象外のため）。隠さないと、確認を通ってソースの取得まで進み、ネットワークが無いので `exit=6` で止まった。

### 未確認の欄への追記

- 窓を隠したとき・最小化したときの書き出し時間（improve-code の E1）: 未確認。手元の Windows は署名の無い exe を止め、macOS の実機は無いため。カードの描き直しは書き出しの主スレッドで走るので、表示が止まる環境では書き出しも遅れるおそれがある。
- `std.log.warn` で足した 4 つのログが実際に出ること: 未確認。失敗を起こす手段（メモリ不足、スレッドを起こせない、描画の失敗）が試験に無いため。ビルドが通ることで、書き方が正しいことまでは確かめた。
- `build.sh` の、道具の確認より後のビルド本体: 未確認。ネットワークの無い環境で確かめたため（T060）。

### 見送った候補（利用者の判断 2026-12-13、案 C「今はやらない」）

- ffmpeg が使えなかったときの原因（例: 同梱の ffmpeg に実行の権限が無い）が、CLI・MCP・GUI のどこにも出ず、「ffmpeg が見つからない」とだけ報告される（improve-code の C7a〜C7d）。直すと 008 より前からある出力が変わり、現行仕様 EXP-015 の書き足しも要る。

### 現行仕様への書き写し（T062）で決めたこと

- FR-011（書き出しの HUD は拡大率の影響を受けない）は、spec の「現行仕様との差分」の一覧に無いので、`specs/current/spec.md` には書き写していない。足さずにこのままにする（利用者の判断 2026-12-13、案 B）。実装と試験（SC-008-6、T023・T026）は FR-011 を満たしている。

### WSLg の窓での確認（2026-12-13、quickstart 6.1）

- 動かしたもの: `zig-out/bin/p3`（13:25 のビルド。最後のコードの変更 13:00 より後）を、WSLg（`DISPLAY=:0`）で `p3 view <60 ステップの .pvd> --software --width 1280 --height 800 --ffmpeg dist/ffmpeg/x86_64-linux/ffmpeg` として起動した。描画は llvmpipe。
- 操作: 窓へ合成したクリックを送り、窓の中身を XGetImage で写して見た。データは 80×80×80 点の構造格子を 60 ステップ並べたもの（試験用に作った）。
- 確かめたこと（quickstart 6.1 の番号）:
  - 1・2: MP4（AV1）で、カードに進捗バーと「13 / 60 フレーム」のような数が出て、数が進んだ。2 秒おきに写した 22 枚の画面は、すべて中身が違った（印が回り、数が進む）。
  - 4: 60 / 60 の後に「仕上げ中...」が出て、その間も印が回り（0.1 秒おきに写した画面が変わる）、「書き出し完了」に移った。完了の表示には、保存先と使った ffmpeg が出た。
  - 5: 書き出しの途中で、窓の × と同じ閉じる要求（`WM_DELETE_WINDOW`）を送った。14:28:32 に送り、p3 は書き出しを続け、ファイルができた 14:29:31 に終わった。終わるまでの 59 秒、窓の描き直しは続いた。
  - 6: PNG でも同じカード（「0 / 1 フレーム」）が出て、「書き出し完了」に移った。
  - 書き出しの途中で窓を 1280×800 から 1000×640 に縮めた。カードは新しい大きさの中央に描き直され、書き出しは続いた。動画は書き出しを始めたときの 1280×800 のまま。
  - できた MP4 は 3 本とも、`ffprobe` で AV1・1280×800・60 フレーム。窓を縮めた回の動画は、1 回目とバイト単位で同じ。
  - p3 の終わりの出力は `validation_errors: 0`。
- 確かめられなかったこと:
  - 3（ほかの窓の後ろから前へ出したときの描き直し）: 未確認。X の窓を後ろへ回して前へ戻す要求は送れたが、WSLg では窓の重なりを Windows 側で扱うため、窓が本当に隠れて描き直しが要る状態になったかを確かめられない。
  - 最小化したときに描かないこと: 未確認。同じ理由で、WSLg の最小化を X の側から起こして確かめる手段が無いため。
  - Windows の「応答なし」: 未確認（Windows の窓でしか出ない表示のため）。WSLg では、書き出しの間も描き直しが止まらず、大きさの変更と閉じる要求に応えることまでを確かめた。
