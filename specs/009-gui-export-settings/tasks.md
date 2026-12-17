# Tasks: GUI の書き出しの設定と書き出しの扱いのそろえ（`009-gui-export-settings`）

**Input**: `specs/009-gui-export-settings/` の `spec.md`・`plan.md`・`research.md`・`data-model.md`・`contracts/`（`export-modal.md`・`cli-and-mcp.md`）・`quickstart.md`

**Prerequisites**: `plan.md`・`spec.md`。`.specify/extensions.yml` は無いので、hooks は無し。Quint のモデルは足さない（plan の「Quint のモデルの要否」）。

**Tests**: 要る。SC-009-1〜SC-009-13 と FR-001〜FR-016 の確かめ方を、実装より先に置く（末尾の対応表）。

## 書き方

- 形式: `- [ ] T001 [P] [US1] [担当] 説明（ファイルのパス）`。`[P]` は並べて進めてよいもの。`[US1]` は spec のユーザーストーリー（US1 大きさ、US2 動きの種類、US3 失敗の理由と保存先のフォルダ、US4 ベクター SVG の上限の警告、US5 CLI・MCP の形式の決め方）。
- 担当（同じファイルを 2 つの担当が直さない）。
  - [画面]（Opus）: `src/ui/studio_overlay.zig` だけ。
  - [GUI接続]（Opus）: `src/render/vk_context.zig` だけ。
  - [書き出し]（Opus）: `src/export/video_exporter.zig` だけ。`src/export/svg_writer.zig` は plan が「変えない」としている（上限の数えは `video_exporter.zig` の `prepareSvgFrame` の結果で行う）。要ると分かったときだけ、この担当が触り、理由を記す。
  - [CLI・MCP]（Opus）: `src/cli/commands.zig` と `src/mcp/server.zig`。
  - [小変更]（Sonnet）: `tools/wslg/x11.py`（新規）・`tools/ffmpeg/e2e.sh`（要るときだけ）・`specs/current/spec.md` への書き写し。
  - [指揮者]（メインのセッション）: 変える前の件数の控え（T003）、WSLg の窓の確認（T020・W6）、検証の段 W2〜W5 の実行と結果の記録、未確認の欄、現行仕様への書き写しの確かめ。仕様・plan の食い違いの判断。W2〜W5 は subagent に任せず、背景のコマンドで 2〜3 本ずつ同時に流す。コードは直さない。
  - [simplify]（Opus。実装の担当とは別）: Phase 10 だけ。実装がすべて終わってから、変更全体に 1 回かける。その間、ほかの担当は手を止める。
  - [improve]（Opus。実装の担当とは別）: Phase 11 の案出しだけ。コードは書き換えない。
  - [査読]（Fable。作り手とは別の新しい Fable）: Phase 11 の improve-code の案の査読だけ。渡すのは、範囲（009 で足した・変えた行）・コード・仕様（`spec.md`・`plan.md`・`contracts/`）だけで、指揮者や作り手の判断は渡さない。
  - [converge]（Opus。実装に関わっていない新しい Opus）: Phase 14 の converge だけ。
- 試験を書くタスクは、実装のタスクより前に置く。型・関数の宣言と仮の実装を先に置いて試験を赤（失敗）にし、実装で緑にする。
- 作業ツリーは担当の間で共有する。コンパイルが通らない状態で手を離さない（「赤でよい」は、実行時に失敗する試験のこと）。ほかの担当の赤い試験は、試験の名前で見分ける。
- ビルド・試験・quint は Docker の `p3-dev:latest` で行う（ホストには zig も quint も無い）。

```bash
cd /home/kitamura/projects/p3
run() { docker run --rm -v "$PWD":/work -w /work p3-dev:latest "$@"; }
```

- コミットはしない。試験が赤のまま次の段へ進まない。
- `data-model.md` の項目を使うタスクは、`data-model.md` の `Entity.field` で名前を挙げる。文書にある制約（範囲・桁数・列挙）はタスクに書き写さず、文書に従う。

## 受け渡しの約束

担当の間で受け渡す名前・引数。`data-model.md`・`contracts/` にあるものはそれに従う（命名は実装のときに合わせてよい。変えたら受け取る担当に知らせる）。

### 1. [書き出し] が出すもの（`src/export/video_exporter.zig`）

- Phase 2（T006）で宣言と仮の実装を先に出す。実装はストーリーごと（T026・T035・T043）。
  - `ExportError.UnknownOutputExtension`、`ExportConfig.sequence_in_place`・`ExportConfig.failure`、`WriteFailure`（`data-model.md` の `WriteFailure.path_buf`・`WriteFailure.path_len`・`WriteFailure.recorded`・`WriteFailure.err_name`）、`ExportResult.svg_over_limit`・`SvgOverLimit`（`SvgOverLimit.count`・`SvgOverLimit.limit`）。
  - `formatWriteFailure`・`formatUnknownExtension`・`formatSvgOverLimit`・`resolveOutputPlan`（`OutputPlan`）・`recordWriteFailure`（`data-model.md` 3.2。`exportMedia` を通らずに書く `p3_render_snapshot` が使う記録の口）。仮の実装は、文を作る関数は `null`・空、`resolveOutputPlan` は `error.InvalidOutputPath`、`recordWriteFailure` は何もしない。
  - `defaultMovingMode(total_steps)` は仮でなく、T006 で本物を実装する（[画面] の `effectiveAnimMode` が使う）。
- 受け取る担当: [CLI・MCP]（すべて。`recordWriteFailure` は T028）、[GUI接続]（`failure`・`svg_over_limit`・`formatWriteFailure`・`formatSvgOverLimit`）、[画面]（`defaultMovingMode`）。

### 2. [画面] が出すもの（`src/ui/studio_overlay.zig`）

- Phase 2（T007）で宣言と仮の実装を先に出す。実装は T012・T017・T018・T030・T038。
  - `ExportSizeChoice`・`export_size_presets`・`GuiAnimMode`・`ExportSettings.size_choice`・`ExportSettings.custom_width`・`ExportSettings.custom_height`・`ExportSettings.anim_choice`、`ExportTextFocus`。
  - `effectiveAnimMode`・`resolveGuiExport`（`GuiExportPlan`。`data-model.md` 1.3・1.4）。ホストが `loader.mutex` を持った中で 1 回だけ呼ぶ。
  - `setExportResultWarning(text)` と、それが入れる `export_result_warning`（`data-model.md` 2.4。`setExportResultFfmpeg` と同じ形）。[GUI接続] の T034 が `export_result_warning` を読むので、宣言は T007 で先に出す。
- 変えない入口: `isTextInputActive()`・`finishExportFailed`・`finishExportCompletedWithReason`・`ExportRequest`（[GUI接続] が今使っているもの）。`export_name_focused` を `ExportTextFocus` に置き換えても、これらの名前と引数は変えない（`vk_context.zig` は `export_name_focused` を直接使っていない）。

### 3. [GUI接続] が使うもの

- `exportFromStudioModal`（`vk_context.zig:5758`）が、`loader.mutex` を持った中で `resolveGuiExport` を 1 回呼び、大きさ・種類・フレーム数を `ExportConfig` に入れる。窓の大きさは、進み具合のカード（EXP-017）にだけ使い続ける。
- 失敗: `ExportConfig.failure` に自分のバッファを渡し、008 の補助スレッドを join した後にだけ読む（`data-model.md` 3.2）。文は `formatWriteFailure`。

## 順番と待ち合わせ

- T001・T002・T003 が終わるまで、実装のタスク（T006 以降のうち「確かめ方」でないもの）は始めない。この 3 つは、変える前の値（モーダルのハッシュ、`mode` を指定した書き出しの画素、試験の件数）を、変更が 1 行も入っていない今の作業ツリーで採る（008 の T001 と同じ考え方）。
- T004（`x11.py`）は T020（WSLg でモーダルを写す）の前。ほかと触るファイルが重ならない。
- Phase 2 のあと、ストーリーごとの「確かめ方」は、担当どうしで並べて書いてよい（赤でよい）。
- [書き出し] は、ほかの担当が使う実装を先に済ませる: T026（US3）→ T035（US4）→ T043（US5）。この 3 つが終わるまで、[CLI・MCP]・[GUI接続] の対応する実装（T027〜T029、T036〜T039、T044・T045）の試験は赤のまま。
- [画面] は、同じファイルなので次の順に直列で進める: T008 → T009 → T010 → T012 → T014・T015 → T017 → T018 → T021 → T025 → T030 → T033 → T038。plan の 7 節の順（配置 → 動きの行 → 大きさの行 → 「その他」の入力 → ホストの決定）に従うので、US2（Phase 4）を US1（Phase 5）より前に置いている。
- `sc0085_hash_export_modal` の 1 件は、T009 から T021 の間、赤になる（配置と行が変わる途中のため）。名前で見分け、T021 で 1 回だけ採り直す。ほかの 8 件は、各段の最後に変わっていないことを確かめる。
- Phase 9（W2）は、Phase 4〜8 がすべて終わってから。simplify（Phase 10）は W2 の後、improve-code（Phase 11）は W3 の後、W5（Phase 12）は W4 の後。

## Phase 1: 準備

**Purpose**: 変える前の値と、道具を固定する。

- [x] T001 [画面] 変える前のモーダルのハッシュを記録する（`src/ui/studio_overlay.zig` の `sc0085_hash_*` の上のコメント）。今の作業ツリーで `sc0085` の試験が通ることを先に確かめ、9 つの値（`welcome`・`main_variables`・`display_fps_banner`・`layers_side_by_side`・`export_modal`・`picker`・`exporting`・`completed`・`failed`）をコメントに「009 の前の値」として並べる。`export_modal` の前の値は `0x22f7efd780661264`。009 の間、`export_modal` の 1 件を除いて定数を書き換えない。理由と新しい値は T021 で足す。 → 記録（2026-12-13）: 変える前の作業ツリーで SC-008-5 の試験 4/4 通過。9 件の値をコメントに記録。
- [x] T002 [書き出し] `mode` を指定した書き出しの結果を、変える前の作業ツリーで試験に固定する（SC-009-13 の比べる元。`src/export/video_exporter.zig` の `test`）。固定する出力: `snapshot` の PNG、`turntable` の連番PNG（3 フレーム）、`timeseries` の連番PNG、`slice_sweep` の GIF、SVG の `vector`（上限以内）・`auto`（上限超過でハイブリッドに切り替わる）・`hybrid`、Animated SVG。PNG・GIF はデコードした画素を、SVG はバイト列を、`std.hash.Wyhash` に畳んで 64 ビットの値で持つ。データは試験の中で作る小さなメッシュ（上限超過は三角形 25,000 超）。llvmpipe で毎回同じ値になることを 2 回流して確かめる。009 の間、これらの定数を書き換えない。 → 記録（2026-12-13）: 試験「SC-009-13: exports with an explicit mode keep their pre-009 pixels and SVG bytes on llvmpipe」で 8 件（sc009_13_*）を固定。009 の名前が 0 件の作業ツリーで採り、3 回流して同じ値。緑 1/1。
- [x] T003 [指揮者] `p3-dev:latest` があることを確かめ、`run zig build test --summary all` の試験の件数（T001・T002 の分を含む）を控える（このタスクの行の末尾に書く）。W2〜W5 で件数が減っていないことの比べる元にする。 → 記録（2026-12-13）: p3-dev:latest あり。`zig build test --summary all` は 14/14 steps・388/388 通過（008 の終わりの 385 件に、T002・T007 と、並べて進めている担当が足した試験を含む）。W2〜W5 では 388 件を下回らないことを見る。
- [x] T004 [P] [小変更] `tools/wslg/x11.py` をリポジトリに入れる。元は `/tmp/claude-1000/s/797938149917/scratchpad/wslg/x11.py`。中身は変えずに写し、先頭に使い方の docstring（PEP 257）が無ければ 1 つだけ足す（命令 `info`・`shot`・`click`・`sclick`・`raise`・`lower`・`close`・`resize`、`DISPLAY=:0` が要ること、キーを送る命令が無いこと）。`python3 -I -m py_compile tools/wslg/x11.py` が通ることを確かめる。 → 記録（2026-12-13）: docstring を足した。py_compile 通過。
- [x] T005 [P] [小変更] `tools/ffmpeg/e2e.sh` に、MP4 の大きさの確かめを足す（SC-009-1 の MP4 の部分。analyze の段階の利用者の判断）。`p3 export` の `--format mp4 --mode turntable --frames 2` で、1280x720・1920x1080・2560x1440・3840x2160・64x64・7680x4320 を書き、本物の `ffprobe` で幅・高さが指定どおりであることを見る（奇数の大きさは無いので埋めは起きない）。7680x4320 がエンコーダの制限や時間で通らないときは、理由を行の末尾に書き、[指揮者] に知らせる。今の CLI で通るので、009 の実装の前に足してよい。あわせて、e2e.sh の `p3 export` の呼び出しをすべて読み、`--mode` を省いた動きの形式・知らない拡張子・`-o <dir>/` に頼るものが無いことを確かめる（今は 156 行の `--mode turntable` だけのはず）。あれば、結果を [指揮者] に知らせ、009 の仕様に合わせて直す。無ければ、このタスクの行の末尾に「影響なし」と書く。 → 記録（2026-12-13）: e2e.sh に SC-009-1 の節（MP4 6 通り × 2 項目）を足した。p3-dev・--network none で ok 47・FAIL 0（足す前は 35）、7680x4320 も av1,7680,4320,2 で通過、全体 2 分 49 秒。影響なし（p3 export はどれも --mode turntable と既知の拡張子）。

## Phase 2: 基礎（受け渡しの口）

**Purpose**: 担当の間の受け渡しの口（型・関数の宣言と仮の実装）を先に作る。振る舞いは変えない。

- [x] T006 [書き出し] `src/export/video_exporter.zig` に、受け渡しの約束 1 の宣言と仮の実装を足す（`recordWriteFailure` を含む）。`defaultMovingMode`（`data-model.md` 4.2）だけは本物を実装し、試験を書く（ステップ 0・1 は `turntable`、2・10 は `timeseries`）。ほかは仮の実装で、今の試験がすべて通り、T002 の値が変わっていないことを確かめる。 → 記録（2026-12-13）: 宣言と仮の実装を足した。defaultMovingMode は本物で、試験が緑。名前: `MessageEntry = enum { cli, mcp }`（formatUnknownExtension の第 3 引数）、`WriteFailure.path()`。全体 388/388 通過、T002 の 8 件は変わらず。
- [x] T007 [P] [画面] `src/ui/studio_overlay.zig` に、受け渡しの約束 2 の宣言と仮の実装を足す（`data-model.md` の `ExportSettings.size_choice`・`ExportSettings.custom_width`・`ExportSettings.custom_height`・`ExportSettings.anim_choice`、`ExportSizeChoice`、`GuiAnimMode`、`ExportTextFocus`、`resolveGuiExport` は今の振る舞い＝窓の大きさ・今の規則の種類を返す仮、`export_result_warning` は宣言だけで常に空、`setExportResultWarning` は何もしない）。今の試験が通り、T001 の 9 つのハッシュが変わっていないことを確かめる。 → 記録（2026-12-13）: 宣言と仮の実装を足し、試験 1 件（resolveGuiExport の今の振る舞い）を足した。387 件中 386 件通過（赤は T002 の値がまだ入っていない [書き出し] の 1 件）。SC-008-5 の 9 件は変わらず。T003 より前に行った（T003 の件数はこの 1 件を含めて数える）。

**Checkpoint**: T006・T007 が終われば、[CLI・MCP]・[GUI接続] は、各ストーリーの「確かめ方」を書き始められる。

## Phase 3: モーダルの配置をそろえる（US1・US2 の土台）

**Purpose**: 「動き」「大きさ」の 2 行を、高さ 586 のカードのまま論理 800x600 に収める。すべての行を「左にラベル、右に操作」の形にそろえる（`contracts/export-modal.md` 1 節。plan の利用者の判断 案 A）。

**Independent Test**: 拡大率 1.0・1.25・1.5・2.0 と論理 1280x720・1024x768・800x600 で、部品が収まり重ならない（SC-009-3 の前半）。

- [x] T008 [画面] 配置の試験を書く（`src/ui/studio_overlay.zig`。赤でよい）。`contracts/export-modal.md` 5 節の組み合わせ（標準の形と詰めた形の 2 つ。`exportModalDensity` の境（論理の高さ 597・598）も含む。拡大率 4 × 論理の窓 4（1280x720・1024x768・800x600・960x540。960x540 は詰めた形）× 形式 PNG・GIF・MP4・WebM・PPM × 「その他」の有無）で、1 節の部品の矩形がカードに収まり重ならないこと。今ある 2 件（「controls stay inside the card without overlapping」「HUD toggles fit the card」）の位置の前提は新しい配置に合わせて直す（自分たちの試験。確かめる内容は減らさない）。大きさ・動きの部品はまだ無いので、その部分は T012・T017・T018 で緑になる。 → 記録（2026-12-13）: 配置の試験 4 件を足し、既存 2 件に 960x540 を足した（［閉じる］は `exportFooterCloseRect`。確かめる内容は減らしていない）。「export modal」の試験は 13 件中 6 件が赤（想定どおり）。きつい幅を実測: 「窓の大きさ（7680 × 4320）」148.7 ≤ 152、「3840 × 2160」72.8 ≤ 77、ラベルの列「保存先フォルダ」75.1 ≤ 84。
- [x] T009 [画面] 今ある部品の配置を、標準の形と詰めた形の 2 つで（`data-model.md` 2.3.1 の `exportModalDensity`、`contracts/export-modal.md` 1.1・1.3・1.4。論理の高さ 598 未満で詰めた形）、新しい形（ラベルの列 84、操作の列、行の間隔 36。形式ごとの設定の行、注意書きの欄、JPG の数、CRF の「23（0〜51）」、ファイル名の欄の案内文）にそろえる（`src/ui/studio_overlay.zig`。`contracts/export-modal.md` 1.2〜1.5）。動き・大きさの行の場所（標準の形は y = 166・202・238、詰めた形は 144・176・208）は空けておく。この段で `export_modal` のハッシュが赤になるのは想定どおり。ほかの 8 件は変わらないことを確かめる。 → 記録（2026-12-13）: 標準の形（586・36・30）と詰めた形（516・32・28）を `ExportModalMetrics` の 1 つの表にし、当たり判定と描画が同じ表を引く。T009 の配置の試験と既存の 2 件が緑。全体 389/393（赤は T012・T017・T018 の配置 3 件と export_modal のハッシュ 1 件で想定どおり）。ほかの 8 件のハッシュは変わらず。800x600・960x540 を写して目で確かめた。

## Phase 4: US2 アニメーションの種類を選ぶ（P1）

**Goal**: 動きの形式で「時系列」「ターンテーブル」「断面スイープ」を選べ、種類ごとのフレームが書き出される（FR-006〜FR-008）。

**Independent Test**: 10 ステップの時系列データで、3 つの種類の GIF を書き出し、フレーム数（10・60・60）、ターンテーブルでカメラが 1 周すること、断面スイープで断面が 0.0 から 1.0 まで動き、画面の断面が変わらないこと。

### 確かめ方（先に書く）

- [x] T010 [US2] [画面] 動きの行と決定の試験を書く（`src/ui/studio_overlay.zig`。赤でよい）。 → 記録（2026-12-13）: 試験 3 件（名前に T010）を足し、赤を確認。全組み合わせの resolveGuiExport、動きの行（11 形式 × ステップ 1・2・10 × 選択 4。選択はちょうど 1 つ、静止画は案内文、1 ステップは時系列が Disabled）、記憶は起動の間だけ。
  - `effectiveAnimMode`: `data-model.md` 1.4 の全組み合わせ（`ExportSettings.anim_choice` 4 × `total_steps` 1・2・10 × 形式の種類 3 × `ExportSettings.size_choice` 6 × 窓の大きさ 3）で `resolveGuiExport` の `GuiExportPlan.mode`・`GuiExportPlan.frame_count`・`GuiExportPlan.width`・`GuiExportPlan.height`（窓の大きさは範囲に丸める）を確かめる。
  - 動きの形式（APNG・GIF・Animated SVG・連番PNG・MP4・WebM・MKV）で 3 つの選択肢が出て、選択状態が `effectiveAnimMode` の 1 つだけ。静止画の形式（PNG・JPG・PPM・SVG）では選択肢が出ず、「静止画は、今のステップを 1 枚書き出します」が出る。`total_steps <= 1` で「時系列」が Disabled になり、押しても変わらず、選択状態は「ターンテーブル」。
  - 選んだ種類は、閉じて開いても残り、新しい overlay（次の起動）では未選択に戻る。「時系列」を覚えていて `total_steps` が 1 のデータでは「ターンテーブル」として示し、書き出す。
- [x] T011 [P] [US2] [GUI接続] 3 つの種類の書き出しの試験を書く（`src/render/vk_context.zig`。赤でよい。SC-009-5）。GUI の経路（`resolveGuiExport` → `exportMedia`）で、10 ステップのデータ・今のステップ 4 から、時系列は 10 フレーム、ターンテーブルは 60 フレームでステップ 4 のままカメラが 1 周、断面スイープは `y` 軸の断面が位置 0.0 から 1.0 の 60 フレーム。断面を OFF にして断面スイープを書き出し、書き出しの後に画面の断面の ON/OFF・軸・位置が変わらないこと。同じ種類・大きさ・フレーム数・視点・断面・ステップを指定した CLI の書き出し（`exportMedia` を直接）と、フレームの画素が一致すること。fps が再生の fps を `1..120` に丸めた値であることも確かめる（FR-008）。マルチレイヤー（ステップ数 1 と 10 の 2 レイヤー）では、モーダルに渡る `total_steps` とホストの決定が同じ共通タイムラインのステップ数（`globalTotalSteps()`＝10）を使い、時系列が 10 フレームになることを確かめる（FR-006・FR-007 の「共通タイムライン」）。`exportFromStudioModal` は窓なしで呼べる（今の試験 `vk_context.zig:6844` が呼んでいる）ので、同じ形で呼ぶ。plan 3 節の「断面が OFF でも書き出しの間だけ断面を描く」は、tasks の段階でコードを読んで成り立つことを確かめた（`video_exporter.zig` の `frameState` が `slice_sweep` で `slice_enabled` を真にし、位置を `frame/(total-1)` にする。単一レイヤーの `renderFrameForIndex`・`prepareSvgFrame`、マルチレイヤーの `syncLayerSlots` のすべてが、この値と `cfg.slice_axis` で描く）。試験では、断面 OFF の断面スイープのフレームどうしが違うこと（断面が動いている）を確かめる。画面の断面が変わらないことは、書き出しの後の `ctrl` の要求（`latest_req.slice` の `enabled`・`axis`・`normalized_pos`）が書き出しの前と同じであることで確かめる（書き出しの後の GPU の載せ直しは、イベントループ側 `vk_context.zig:2420-2425` が `ctrl.latestParams()` で行う。今のまま）。 → 記録（2026-12-13）: 試験「GUI export motion: … (009 T011, SC-009-5, FR-008)」。配線の前は赤（turntable のフレームが CLI と違う）、T013 の後に緑。

### 実装

- [x] T012 [US2] [画面] 動きの行と、`effectiveAnimMode`・`resolveGuiExport`（`GuiExportPlan.width`・`GuiExportPlan.height`・`GuiExportPlan.mode`・`GuiExportPlan.frame_count`）の本物を実装する（`src/ui/studio_overlay.zig`。`data-model.md` 1.3・1.4・2.1 の `export_anim_mode`、`contracts/export-modal.md` 2 節）。`defaultMovingMode`（T006）を使う。T010 を緑にし、T008 の動きの部分が緑になることを確かめる。 → 記録（2026-12-13）: 動きの行と effectiveAnimMode・resolveGuiExport の本物を入れた（snapshot 1、timeseries は max(steps,1)、ほかは 60）。T010 の 3 件と T012 の配置の試験が緑。全体 396/399（赤は T017・T018 の配置 2 件と export_modal のハッシュ 1 件）。ほかの 8 件のハッシュは変わらず。
- [x] T013 [US2] [GUI接続] `exportFromStudioModal` が、`loader.mutex` を持った中で `resolveGuiExport` を 1 回呼び、種類・フレーム数・断面スイープの軸（`latest_req.slice.axis`）を `ExportConfig` に入れる（`src/render/vk_context.zig`）。大きさは、この段ではまだ窓の大きさのまま（T019 で変える）。`ExportConfig.slice_enabled` は今の画面の値のまま渡す。T011 を緑にする。 → 記録（2026-12-13）: exportFromStudioModal が loader.mutex の中で resolveGuiExport を 1 回呼び、width・height・mode・frame_count を ExportConfig に入れる。

## Phase 5: US1 書き出す大きさを選ぶ（P1）

**Goal**: 「窓の大きさ」・よく使う 4 つの大きさ・「その他」から選び、選んだ大きさで静止画・アニメーション・動画・SVG が書き出される（FR-001〜FR-005）。

**Independent Test**: 窓を 1280x720 にしたまま「1920 × 1080」を選んで PNG・MP4 を書き出し、ファイルの大きさが 1920x1080 になること。「その他」で 800x600 を入れても同じ。

### 確かめ方（先に書く）

- [x] T014 [US1] [画面] 大きさの行の試験を書く（`src/ui/studio_overlay.zig`。赤でよい。SC-009-3 の後半・SC-009-4）。 → 記録（2026-12-13）: 試験 2 件（大きさの行、クリック 2 回で 1920x1080）を足し、赤を確認。拡大率 1.0〜2.0・論理 800x600 でラベルの幅が部品の幅−16 以下であることも見る。
  - 初めて開くと「窓の大きさ」だけが選択状態。ラベルは「窓の大きさ（W × H）」で、W・H は `UiSnapshotState.width`・`height` を範囲に丸めたもの（幅 64 未満・高さ 4320 超の窓も）。窓の大きさが変わるとラベルがすぐ変わる。
  - 窓の大きさがよく使う大きさと同じでも、選択状態は 1 つだけ。選択状態の部品の数（大きさの行で 1、動きの行で 1、静止画は 0）。
  - 押すと `ExportSettings.size_choice` が変わる。閉じて開いても残り、新しい overlay では「窓の大きさ」に戻る。「その他」に移るときは、それまでの大きさを `ExportSettings.custom_width`・`ExportSettings.custom_height` に入れる（`window` なら窓の大きさを範囲に丸めた値）。「その他」を選んだときだけ、幅・高さの欄と範囲の表示（「64〜7680」「64〜4320」）が出る。
  - 「窓の大きさ」と選択肢のラベルが、拡大率 1.0〜2.0・論理 800x600 でも省略されずに描かれる（`measureText` が部品の幅 − 16 以下。「窓の大きさ」は `7680 × 4320` で測る）。
  - クリック 2 回（「1920 × 1080」・［書き出し］）で `ExportRequest` が返り、`resolveGuiExport` の大きさが 1920x1080 になる（拡大率 1.0・1.25・1.5・2.0 の座標で）。
- [x] T015 [US1] [画面] 「その他」の入力の試験を書く（`src/ui/studio_overlay.zig`。赤でよい。SC-009-2）。幅に `10`・`9999`、高さに `10`・`9999` を入れて確定すると `64`・`7680`・`64`・`4320` が欄に示される。数字でないもの・空は直前の値に戻る。全角の数字は半角になる。5 桁まで。確定の契機（Enter、欄の外のクリック、ほかの欄へのフォーカスの移動、［書き出し］、モーダルを閉じる）。Escape で編集の前の値に戻る。打ち込んで確定した幅・高さは、閉じて開いても残り、新しい overlay（次の起動）では残らない（FR-004）。編集中に［書き出し］を押すと、確定して範囲に丸めてから `ExportRequest` を返す。丸めた後の値で `resolveGuiExport` の `width`・`height` が `64`・`7680`・`64`・`4320` になる（SC-009-2 の「その大きさで書き出される」。ファイルの大きさは T016 の 64x64・7680x4320 で確かめる）。Enter は、ファイル名の欄では書き出しを実行し、幅・高さの欄では実行しない。ファイル名の欄の今の入力の試験が、`ExportTextFocus` への置き換え後も通ること。 → 記録（2026-12-13）: 「その他」の欄の試験 1 件を足し、赤を確認（丸め、数字以外・空、全角→半角、5 桁、確定の 5 つの契機、Escape、起動の間だけ、編集中の［書き出し］、Enter）。
- [x] T016 [P] [US1] [GUI接続] GUI の経路の大きさの試験を書く（`src/render/vk_context.zig`。赤でよい。SC-009-1）。窓を 1280x720 のままにして、よく使う 4 つの大きさと「その他」の 64x64・7680x4320 で、PNG・SVG の大きさが選んだ大きさになること。MP4 は、偽の ffmpeg に渡る大きさの引数が選んだ大きさ（奇数の埋めを除く）であることで確かめる（実際の MP4 の大きさは T005 の `tools/ffmpeg/e2e.sh`。analyze の段階の利用者の判断）。窓の大きさは変わらないこと。書き出しの間に描く進み具合のカードの大きさが、書き出しの大きさではなくスワップチェーンの大きさであること（FR-005・EXP-017）。7680x4320 は、メモリが足りたら SC-009-1 のとおり大きさの一致を確かめる。llvmpipe のメモリが足りないときは、クラッシュせず失敗に移ることを確かめ、その組み合わせを「未確認（llvmpipe のメモリ不足。要った量と使えた量を書く）」として [指揮者] に知らせる。[指揮者] は利用者に判断を仰ぐ（SC は変えない）。 → 記録（2026-12-13）: 試験「GUI export size: … (009 T016, SC-009-1, FR-005)」。配線の前は赤（1920x1080 の PNG が 1280x720）、今は緑。7680x4320 も PNG・SVG・偽の ffmpeg の -s で一致し、llvmpipe のメモリは足りた（試験の最大 RSS 853MB）。

### 実装

- [x] T017 [US1] [画面] 大きさの行を実装する（`src/ui/studio_overlay.zig`。`data-model.md` 1.1・2.1 の `export_size_choice`、`contracts/export-modal.md` 3.1・3.3）。よく使う 4 つは `export_size_presets` の 1 つの表から、ラベルも作る。T014 を緑にする。 → 記録（2026-12-13）: 大きさの行（1 段目「窓の大きさ」168 とよく使う 4 つ各 93、2 段目「その他」72）を入れた。T014 の 2 件と T017 の配置の試験が緑。T014 の試験の押す位置の誤りを 1 か所直した（確かめる内容は同じ）。ほかの 8 件のハッシュは変わらず。
- [x] T018 [US1] [画面] 「その他」の入力欄を実装する（`src/ui/studio_overlay.zig`。`data-model.md` 2.2 の `StudioOverlay.export_text_focus`・`StudioOverlay.size_edit`・`StudioOverlay.size_edit_len`・`StudioOverlay.size_edit_before`・`commitSizeEdit`、`contracts/export-modal.md` 3.2・3.4）。`export_name_focused` を `StudioOverlay.export_text_focus`（`ExportTextFocus`）に置き換え、`isTextInputActive()` の名前と意味は変えない。T015 を緑にし、T008 がすべて緑になることを確かめる。 → 記録（2026-12-13）: 「その他」の欄の入力と確定の 5 つの契機、`export_text_focus` を入れた。欄を押すと全部選んだ状態（反転表示）にする（implement の段階の利用者の判断、案 3）。試験「export modal 「その他」 field selects its value on focus …」を足し、選んだ状態を無効にすると赤になることも確かめた。T015・T018 の配置・T008 の 4 件が緑。全体 408/417（[画面] の赤は export_modal のハッシュだけ）。
- [x] T019 [US1] [GUI接続] `exportFromStudioModal` が、`resolveGuiExport` の `width`・`height` を `ExportConfig` に入れる（`src/render/vk_context.zig`）。進み具合のカード（EXP-017）は、窓の大きさのまま描く。窓の大きさ・表示の拡大率は、書き出すファイルの大きさに影響しない（FR-005）。T016 を緑にする。 → 記録（2026-12-13）: 進み具合のカードは progressCardState でスワップチェーンの大きさから作る（中身は今のまま）。
- [x] T020 [US1] [指揮者] WSLg の窓で、配置を目で確かめる（`quickstart.md` 6.1 の 1・5・6・7 に当たる部分だけ。`tools/wslg/x11.py` は T004）。T018・T019 の後のビルドを、`DISPLAY=:0` で `--width 1280 --height 800` と `resize 800 600`・`resize 960 540` で起動し、モーダルを写して、行・ラベルが切れず重ならないことを見る。800x600 は標準の形（カード 586）、960x540 は詰めた形（カード 516、フッターの［書き出し］が窓の中）になっていることを、写した画面で見る。見た目が決まりと違えば、[画面] に戻す。 → 記録（2026-12-13）: 18:09 のビルド（T018 の後）を wave.pvd・`--software` で WSLg に出して写した。1280x800: カード 680×586、大きさの行に「窓の大きさ（1280 × 800）」と 4 つ、2 段目に「その他」、選択は「窓の大きさ」だけ。MP4・「その他」で「幅 1920 × 高さ 1080 px」と範囲「幅 64〜7680・高さ 64〜4320」。1000x640 でラベルが「窓の大きさ（1000 × 640）」に変わった。800x600: 標準の形（カードの高さ 586）で、全部品が窓に収まり重ならない。960x540: 詰めた形（カードの高さ 516）で、フッターの［書き出し］が窓の中。「その他」を開いた 960x540・800x600 も切れ・重なり無し。幅の欄を押すと値が反転表示になった。写しは /tmp/claude-1000/s/797938149917/scratchpad/t020/。決まりとの違いは無し。
- [x] T021 [US1] [画面] `sc0085_hash_export_modal` を 1 回だけ採り直す（`src/ui/studio_overlay.zig`）。T020 で見た画面と、T008 の試験が通る配置であることを照らしてから、新しい値を定数にし、T001 のコメントに理由（配置を「左にラベル、右に操作」にそろえ、動き・大きさの行を足した）と前の値 `0x22f7efd780661264` を足す。ほかの 8 件が T001 の値のまま通ることを確かめる。 → 記録（2026-12-13）: `sc0085_hash_export_modal` を 0x22f7efd780661264 から 0x9d9e0c6b811dc524 に採り直し、T001 のコメントに理由と前の値を足した。SC-008-5 の 9 件が同じ実行で緑（ほかの 8 件は T001 の値のまま）。全体 409/417（[画面] の赤は 0 件）。

## Phase 6: US3 失敗の理由が日本語で分かる（P2）

**Goal**: 書き込めない失敗が、GUI・CLI・MCP のすべてで、原因ごとの日本語の文（パスと Zig のエラー名つき）になる。保存先の親フォルダは 4 つの入口のすべてで作る（FR-009・FR-010）。

**Independent Test**: 権限の無い保存先・空きの無い保存先・作れない親フォルダで、4 つの入口が同じ文を返すこと。親フォルダが無く作れるときは、4 つの入口とも成功すること。

### 確かめ方（先に書く）

- [x] T022 [US3] [書き出し] 文と記録の試験を書く（`src/export/video_exporter.zig`。赤でよい）。 → 記録（2026-12-13）: 試験 2 件（「FR-009: formatWriteFailure …」「FR-010: exportMedia creates …」）を足し、赤を確認。権限は uid 1000 のコンテナで chmod が効き、読み取り専用のフォルダをフックあり・なしで試す（root のときは未確認を出して飛ばす）。空きは /dev/full で作れた（PNG・SVG）。
  - `formatWriteFailure`: `contracts/cli-and-mcp.md` 3.1 の表のエラー名すべて（権限 3・空き 2・フォルダ 4 と、フォルダを作るときの `PathAlreadyExists`）が、それぞれの文（全角の括弧、パスをそのまま）になる。`WriteFailure.recorded` が偽、`@errorName(err)` が `WriteFailure.err_name` と違う、表に無いエラー名は `null`。
  - 動画から連番PNG へのやり直しで書けないとき: 偽の ffmpeg を失敗させ（`ffmpeg_failed`）、`<名前>_frames` を作れない場所（途中がファイル）にすると、記録されたパスが `<名前>_frames` のフォルダで、文が「保存先のフォルダがありません」になる（spec の Edge Cases）。
  - `exportMedia`: 親フォルダが無く作れるときは、静止画・APNG・GIF・SVG・連番PNG のすべてで作って成功する。作れないとき（途中がファイル。root でも起きる）は「保存先のフォルダがありません」の文になり、記録されたパスが失敗した書き込み先（フォルダを作れないときは、`createDirPath` に渡したフォルダのパス。`data-model.md` 3.2）。動画が失敗して連番PNG でやり直すとき、やり直しの前に `recorded` を偽に戻し、やり直しが書き込み以外で失敗したときに前の記録を使わない。書き込み以外の失敗（データの読み込み・描画）では記録しない。
  - 権限の無い保存先は、root では `chmod` が効かないので、一般の利用者で流せるときだけ確かめる。空きの無い保存先は、小さな tmpfs か `/dev/full` のような手段で作れるときだけ確かめる。どちらも作れなければ、「未確認（理由）」を行の末尾に書き、エラー名ごとの文は上の表の試験で確かめる。
- [x] T023 [P] [US3] [CLI・MCP] 入口ごとの試験を書く（`src/cli/commands.zig`・`src/mcp/server.zig`。赤でよい。SC-009-6・SC-009-7 の CLI・MCP の部分）。CLI は標準エラーが `error: export failed: <文>` の 1 行で終了コード `1`。`p3_export_media` は `p3_export_media failed: <文>`、`p3_render_snapshot` は `p3_render_snapshot failed: <文>`（返し方は今と同じ）。`p3_render_snapshot` は、親フォルダが無く作れるときに作って成功し、作れないときに「保存先のフォルダがありません」。3.1 に当たらない失敗とレイヤーの読み込みエラー（MCP-003）は、今の文面のまま。 → 記録（2026-12-13）: CLI・MCP の試験 2 件を足し、赤を確認（p3_render_snapshot は FileNotFound）。途中がファイル・/dev/full・長いパス・権限（uid 1000 で流れる）を含む。
- [x] T024 [P] [US3] [GUI接続] GUI の失敗の文の試験を書く（`src/render/vk_context.zig`。赤でよい）。書き込みの失敗のとき、overlay に渡る文が `formatWriteFailure` の文だけ（前置きなし）になる。書き込み以外の失敗は、今の「書き出しに失敗しました: {エラー名}」のまま。親フォルダが無く作れるときは成功する（GUI の入口の SC-009-7）。 → 記録（2026-12-13）: 試験「GUI export failure: … (009 T024, SC-009-6, SC-009-7)」が緑。途中がファイルの保存先で「保存先のフォルダがありません: <tmp>/afile/sub（NotDir）」だけが出る。tasks に無い追加: GUI では resolveNonClobberPathAlloc の pathExists が NotDir を「在る」と数え、PathAlreadyExists で止まっていたため、[書き出し] が NotDir を「無い」と数えるように直した（試験「SC-009-6: resolveNonClobberPathAlloc keeps a path whose way passes through a file」、直す前は赤）。全体 415/421（赤 6 件は US5 の T040〜T042）。
- [x] T025 [P] [US3] [画面] 失敗のモーダルの試験を書く（`src/ui/studio_overlay.zig`）。長いパスを含む文が、折り返して多くて 4 行で切れずに出る。［閉じる］で設定に戻る（今と同じ）。`sc0085_hash_failed` は変わらない。 → 記録（2026-12-13）: 試験「export failure modal wraps a long write-failure sentence over at most 4 lines without cutting it (T025)」を足した（1280x720・800x600・960x540。2〜4 行で元の文に戻る、各行が欄の幅以下、字形がカードの縁より 8 px 内側、［閉じる］で設定に戻る）。今のコードで緑（最初の赤は、字形の余白 5 px をはみ出しと数えた基準の誤りで、基準を直した）。sc0085_hash_failed は変わらず。

### 実装

- [x] T026 [US3] [書き出し] 失敗のパスの記録・文・親フォルダの作成を実装する（`src/export/video_exporter.zig`。`data-model.md` 3.1・3.2・3.4、`contracts/cli-and-mcp.md` 2・3 節）。書く所は、フォルダを作る・ファイルを開く・書く・連番のフォルダとファイル・ffmpeg の出力のパス（やり直しの前）。`exportMedia` は確保せず、記録の持ち主は呼び出し側。`formatWriteFailure` を実装し、T022 を緑にする。 → 記録（2026-12-13）: T022 の 2 件が緑。全体 389/393（赤 4 件は [画面] の作業途中）。SC-009-13 は緑のまま。GIF の最後の flush の失敗は、WriteFailed でなく元のエラーを返すようにした（FR-009 の範囲）。PPM の空き不足は vk_context.zig の writePpm で WriteFailed になるため、[GUI接続] に渡した。
- [x] T027 [US3] [CLI・MCP] `src/cli/commands.zig` で、`ExportConfig.failure` に自分のバッファを渡し、失敗したときに `formatWriteFailure` の文を `error: export failed: ` の後ろに出す（文が `null` なら今の出し方）。終了コードは `1` のまま。 → 記録（2026-12-13）: CLI は ExportConfig.failure を渡し、文があれば `error: export failed: <文>`（終了コード 1）。「SC-009-6/SC-009-7 (CLI)」が緑（uid 1000 で権限の場合も、/dev/full で空きの場合も通った）。
- [x] T028 [US3] [CLI・MCP] `src/mcp/server.zig` で、`p3_export_media` を CLI と同じようにつなぐ。`p3_render_snapshot`（`server.zig:1007` 付近。`exportMedia` を通らずに書く）は、`save_path` の親フォルダを `createDirPath` で作ってから `createFile`・`writeStreamingAll` で書き、この 3 つの失敗を `recordWriteFailure`（`data-model.md` 3.2）で記録して、`formatWriteFailure` の文を `p3_render_snapshot failed: ` の後ろに出す（文が `null` なら今の出し方）。T023 を緑にする（T026 の後）。 → 記録（2026-12-13）: p3_export_media はレイヤーの読み込みの失敗を先に見てから文を返す。p3_render_snapshot は writeSnapshotFile で親フォルダを作り、3 か所の失敗を recordWriteFailure で記録。長い文のため writeToolErrorText を足した。「SC-009-6/SC-009-7 (MCP)」が緑。
- [x] T029 [US3] [GUI接続] `src/render/vk_context.zig` で、GUI の書き出しが `ExportConfig.failure` を渡し、補助スレッドを join した後にだけ読んで、文を `finishExportFailed` に渡す。join の前に読まない（`data-model.md` 3.2）。T024 を緑にする。 → 記録（2026-12-13）: failure は exportMedia が返った後にだけ読み、文を finishExportFailed に直接渡す。T024 は「途中がファイル」の 1 件を除き緑（その 1 件は [書き出し] の pathExists の直し待ち）。tasks に無い追加: writePpm が WriteFailed の代わりに元のエラー（NoSpaceLeft など）を返すようにし、試験「VkContext.writePpm returns the error under WriteFailed …」を足した（直す前は赤、後は緑。writePpm の試験 6/6）。CLI のスクリーンショットも、書けないときのエラー名が WriteFailed から元の名前になる。
- [x] T030 [US3] [画面] T025 が赤のときだけ、失敗のモーダルの本文の折り返しを直す（`src/ui/studio_overlay.zig`。`contracts/export-modal.md` 4.2）。緑のときは、このタスクの行の末尾に「変更なし」と書く。 → 変更なし（T025 が緑）。

## Phase 7: US4 ベクター SVG で上限を超えたら警告が出る（P2）

**Goal**: `vector` は選んだとおりベクターで書き、要素数が上限を超えたら警告を出す（FR-011）。

**Independent Test**: 三角形が 25,000 を超えるメッシュを `vector` で書き出し、`<image` が無い SVG ができて警告が 1 回出ること。上限以内の `vector`・上限超過の `auto` は今と同じバイト列で警告なし。

### 確かめ方（先に書く）

- [x] T031 [US4] [書き出し] 上限の試験を書く（`src/export/video_exporter.zig`。赤でよい）。`vector` で 1 枚の上限（25,000）超過 → `ExportResult.svg_over_limit` が入り、SVG に `<image` が無い。上限以内・`auto`・`hybrid` では `null`。Animated SVG はフレームの合計が 100,000 を超えたときだけ入る。`--svg-max-primitives` の値で比べる。`formatSvgOverLimit` の文（`data-model.md` の `SvgOverLimit.count`・`SvgOverLimit.limit` を 3 桁ごとの `,` で）。T002 の `vector`（上限以内）・`auto`（超過）・`hybrid` のバイト列が変わらない。 → 記録（2026-12-13）: 試験 2 件（「FR-011: formatSvgOverLimit …」「FR-011: vector SVG over the limit …」）を足し、赤を確認。10 の場合（vector の超過、auto・hybrid・上限以内は null、上限 1・30,000、Animated SVG の 86,400 と 115,200）を見る。SC-009-13 は緑のまま。
- [x] T032 [P] [US4] [CLI・MCP] 入口の試験を書く（`src/cli/commands.zig`・`src/mcp/server.zig`。赤でよい）。CLI は `--svg-mode vector` で標準エラーに `warning: <文>` が 1 回、終了コード `0`。`p3_export_media` は `warnings` に同じ文が 1 回入り、`svg_used_mode` が `vector`。上限以内の `vector` と、上限超過の `auto` は警告なし。 → 記録（2026-12-13）: 「SC-009-8 (CLI)」「SC-009-8 (MCP)」を足し、警告 0 件で赤を確認。
- [x] T033 [P] [US4] [画面] 完了のモーダルの試験を書く（`src/ui/studio_overlay.zig`。赤でよい）。警告があるとき、カードの高さが 248 になり、パスの下に 3 行（`status_warning`）が出て、［OK］［閉じる］が下へ 48 移る。3 行に入らないときは 3 行目を「…」で切る。警告が無いときは、今と同じ（`sc0085_hash_completed` が変わらない）。新しい場面の頂点のハッシュを足す（`sc0085_hash_completed_warning`。値は T038 の後に採る）。 → 記録（2026-12-13）: 試験 2 件（警告の 3 行と 248 のカード、`sc0085_hash_completed_warning`（T038 で採る。T001 の 9 件とは別））を足し、赤を確認。248 のカードは縦の中央に置く（contracts 4.1 に書き足した）。3 行目の切りは「…」で、共有の truncateRightUtf8（「...」）は変えない。
- [x] T034 [P] [US4] [GUI接続] GUI の経路の試験を書く（`src/render/vk_context.zig`。赤でよい）。`vector` で上限超過の書き出しの後、警告の文が overlay の `setExportResultWarning` に渡ること（overlay の `export_result_warning`（`data-model.md` 2.4）で見る。T038 の後に緑になる）。上限以内・`auto` では渡さないこと。 → 記録（2026-12-13）: 試験「GUI export vector SVG over the limit hands the warning to the completion modal; within the limit and auto do not (009 T034, SC-009-8, FR-011)」を足した。T038 の前は赤（警告が空）、後は緑。

### 実装

- [x] T035 [US4] [書き出し] `svg_mode == .vector` でも、`prepareSvgFrame` が作った要素の数（Animated SVG はフレームの合計）を上限と比べ、超えたら `ExportResult.svg_over_limit` に入れる（`src/export/video_exporter.zig`。`data-model.md` 3.3）。書く SVG は変えない。`formatSvgOverLimit` を実装し、T031 を緑にする。 → 記録（2026-12-13）: T031 の 2 件が緑。全体 392/396（赤 4 件は [画面] の作業途中）。SC-009-13 は緑のまま。vector のときだけ、静止画は primitives.len、Animated SVG は全フレームの合計を上限と比べる。書く SVG は変えていない。
- [x] T036 [US4] [CLI・MCP] `src/cli/commands.zig` で、書き出しの後、結果の出力の前に `warning: <文>` を標準エラーに出す（文は `formatSvgOverLimit`。EXP-016 の注意書きと同じ形）。 → 記録（2026-12-13）: CLI は書き出しの後、結果の前に標準エラーへ `warning: <文>`。「SC-009-8 (CLI)」が緑。
- [x] T037 [US4] [CLI・MCP] `src/mcp/server.zig` で、`p3_export_media` の `warnings` に文を足す。T032 を緑にする。 → 記録（2026-12-13）: MCP は warnings に同じ文を足す。「SC-009-8 (MCP)」が緑。
- [x] T038 [US4] [画面] 完了のモーダルに警告を出す（`src/ui/studio_overlay.zig`。`data-model.md` 2.4、`contracts/export-modal.md` 4.1）。T033 を緑にし、`sc0085_hash_completed_warning` の値を採る（T001 の 9 件とは別の新しい定数）。 → 記録（2026-12-13）: 完了のモーダルの警告を入れた（248 のカード、y=130 から 3 行、3 行目は「…」で切る。当たり判定と描画は `exportResultCard` を共有。入れ直し・空の文・完了・失敗で古い警告を消す）。T033 の 2 件が緑、`sc0085_hash_completed_warning` = 0xc499ceb58014c77f（800x600 で写して確かめてから採った）。[GUI接続] の T034 も緑。全体 413/420。
- [x] T039 [US4] [GUI接続] `src/render/vk_context.zig` で、`finishExportCompletedWithReason` の後に `setExportResultWarning` を呼び、文は `formatSvgOverLimit` で作る。T034 を緑にする（T035・T038 の後）。 → 記録（2026-12-13）: 上限の警告は、超えていないときも空の文で setExportResultWarning を呼ぶ。T034 の試験「GUI export vector SVG over the limit hands the warning to the completion modal …」が [画面] の T038 の後に緑（vector の超過で警告あり、auto・上限以内で空）。

## Phase 8: US5 CLI・MCP の形式の決め方が一覧とそろう（P3）

**Goal**: `mode` を省いたときと `-o` にフォルダを渡したときが、仕様の一覧のとおりになる。知らない拡張子は失敗する（FR-012〜FR-016）。

**Independent Test**: 10 ステップのデータで `-o x.mp4` が `timeseries`、1 ステップで `turntable`。`-o <既存のフォルダ>/` が、そのフォルダの中に連番PNG を書く。`-o x.xyz` が日本語の理由で失敗する。

### 確かめ方（先に書く）

- [x] T040 [US5] [書き出し] 決め方の試験を書く（`src/export/video_exporter.zig`。赤でよい。SC-009-9〜SC-009-11）。 → 記録（2026-12-13）: 試験「SC-009-9: resolveOutputPlan…」「SC-009-11: formatUnknownExtension…」「SC-009-10: exportMedia writes a PNG sequence into the folder…」を足し、赤を確認。今ある inferFormat の試験は、知らない拡張子をエラーにする形に直した（T043 まで赤）。SC-009-13 は緑のまま。
  - `resolveOutputPlan`: `contracts/cli-and-mcp.md` 1 節の全組み合わせ。`data-model.md` の `OutputPlan` の `format`・`mode`・`sequence_in_place` を、`format` 省略・指定 × `mode` 省略・`snapshot`・動きの種類 × パスの種類（フォルダ・区切りで終わる・静止画の拡張子・動きの拡張子・知らない拡張子・拡張子なし・空）× ステップ 1・2 以上で確かめる。区切りの規則（`data-model.md` 4.1 の `path_type`）も表に入れ、`.posix` では `out/` だけ、`.windows` では `out/` と `out\` の両方がフォルダになり、`.posix` の `out\` は拡張子なしで `UnknownOutputExtension` になることを、Linux の上で確かめる。`FormatModeMismatch` になるのは `mode` を指定した組み合わせだけ。
  - `exportMedia`: `sequence_in_place` で連番がフォルダの中に書かれ、`<名前>_frames` が作られない。ffmpeg が無いときの動画の切り替えは、今のまま `<名前>_frames`。
  - 今の試験の扱い: `resolveSequenceDirAlloc` の `out_dir/` → `out_dir_frames`（`video_exporter.zig:2798`）は残す。`inferFormat` の試験のうち、知らない拡張子を PNG・連番PNG にするものは、エラーに直す。
- [x] T041 [P] [US5] [CLI・MCP] CLI の試験を書く（`src/cli/commands.zig`。赤でよい）。`-o <既存のフォルダ>/` を `--mode` ありなし両方で、フォルダの中に連番PNG ができて `<フォルダ名>_frames` が無い。10 ステップの `-o x.mp4` が `timeseries`（フレーム数がステップ数）、1 ステップが `turntable`。`-o x.gif`（`--mode` なし）が成功する（今の `FormatModeMismatch` を確かめる行、`commands.zig:3411` 付近は直す）。`-o x.png`・`-o x.svg` は今と同じ `snapshot`。`--mode timeseries`（`--frames` なし）の 10 ステップのデータが 10 フレーム（今と同じ。SC-009-13）。`-o x.xyz`・`-o out`（無いパス）は、何も書かず `1` で、文は `contracts/cli-and-mcp.md` 3.2（拡張子が無いときは `/` の案内つき）。`--format png -o x.xyz` は `x.xyz` に PNG を書く。マルチレイヤーのときは共通タイムラインのステップ数（`globalTotalSteps()`）で決める（spec の Edge Cases、`data-model.md` 4.4。今の `commands.zig:2565` の `total_steps` がこの値）。ステップ数の違う 2 レイヤー（例 1 と 10）で `-o x.mp4` が `timeseries`・10 フレームになることを試験に入れる。 → 記録（2026-12-13）: 「SC-009-9..SC-009-11 (CLI)」を足し、赤を確認。既存の -o x.gif の試験は --mode snapshot を足して直した（FormatModeMismatch で Vulkan の前に失敗することは今も確かめる）。
- [x] T042 [P] [US5] [CLI・MCP] MCP の試験を書く（`src/mcp/server.zig`。赤でよい。SC-009-12 を含む）。`{"output_path": "x.mp4"}`（`mode` なし）が成功し、`timeseries`・`turntable` がステップ数で決まる（`frames` を省いたときのフレーム数は今と同じ 60。T045 の注記）。`mode: "timeseries"`（`frames` なし）の 10 ステップのデータが 60 フレーム（今と同じ。SC-009-13）。`{"output_path": "<既存のフォルダ>/"}`（`mode` なし）が、そのフォルダの中に連番PNG を書き `timeseries`（SC-009-9）。`{"output_path": "x.xyz"}` が `isError` で `contracts/cli-and-mcp.md` 3.2 の MCP の文。`{"output_path": "out"}`（無いパス、拡張子なし）が、何も書かずに `isError` で、文の後ろに `/` の案内が付く。応答の 3 項目: `fallback_reason` が常に入る、`encoder` は動画を ffmpeg で書いたときだけ、`svg_used_mode` は SVG・Animated SVG のときだけ。綴り `mode: "slice_sweep"`・`format: "png-seq"` の受け付け。`tools/list` の説明が仕様の綴りのまま。 → 記録（2026-12-13）: 「SC-009-9..SC-009-12 (MCP)」を足し、赤を確認。server.zig の export_seq は書き先が中に変わるが、確かめるのは frames_written=3 だけで変わらない。

### 実装

- [x] T043 [US5] [書き出し] `resolveOutputPlan` と `ExportConfig.sequence_in_place` の扱い、`UnknownOutputExtension`、`formatUnknownExtension`（`contracts/cli-and-mcp.md` 3.2。CLI と MCP で `--format`・`format` を言い分ける）、`inferFormat` の見直しを実装する（`src/export/video_exporter.zig`。`data-model.md` 4.1・4.3、`contracts/cli-and-mcp.md` 1・2 節）。`validateConfig`・`exportMedia` の中の `resolveFormat` は、決まった形式と種類をそのまま通す。T040 を緑にする。 → 記録（2026-12-13）: resolveOutputPlan・formatUnknownExtension・sequence_in_place・inferFormat の見直しを入れた。T040 の 3 件・inferFormat の試験・SC-009-13 が緑。全体 417/421。FR-013 で既存の試験 2 件が赤（vk_context の「video_exporter headless snapshot and animation export on llvmpipe with validation」は拡張子なし・format なしの sweep_out、server の「McpServer p3_render_snapshot and p3_export_media produce valid PNGs…」は export_seq）。inferFormat は仕様どおりのままにし、vk_context の試験に format を足す（[GUI接続]）、MCP の試験は T045 の後に見直す（[CLI・MCP]）とした。 [GUI接続] は slice_sweep の exportMedia に `.format = .png_sequence` を足した（書き先は今までどおり sweep_out_frames、3 フレーム・PNG の頭・validation の期待は変えていない。4/4 通過）。
- [x] T044 [US5] [CLI・MCP] `src/cli/commands.zig` の `--mode` を `?AnimationMode` で持ち、ステップ数が分かった後・Vulkan を起こす前に `resolveOutputPlan` を呼ぶ。`mode` が `timeseries` になり `--frames` を省いていれば、フレーム数をステップ数にする（今の `2567` 付近を、決まった後の `mode` で行う）。`-o` がフォルダかは `std.Io.Dir` で調べて渡す。`path_type` は、Windows の実行ファイルでは `.windows`、ほかでは `.posix` を渡す。`UnknownOutputExtension` のときは、何も書かずに `error: export failed: <formatUnknownExtension の文>` を出し、終了コード `1`。T041 を緑にする。 → 記録（2026-12-13）: --mode を ?AnimationMode にし、ステップ数が分かった直後・Vulkan の前に resolveOutputPlan を呼ぶ（フォルダは openDir で調べ、path_type は Windows で .windows、ほかは .posix）。UnknownOutputExtension は何も書かずに `error: export failed: <文>`、終了コード 1。「SC-009-9..SC-009-11 (CLI)」が緑。
- [x] T045 [US5] [CLI・MCP] `src/mcp/server.zig` の `p3_export_media` で同じようにつなぐ（`mode` は省いたかを区別する。ステップ数は `timelineTotal()`。`path_is_dir`・`path_type` は CLI と同じ。フレーム数は今の MCP と同じ（`frames` を省くと 60。今の `server.zig:1153-1155` は `mode: "timeseries"` を指定しても 60）で、ここでは変えない。`contracts/cli-and-mcp.md` 1.4 の MCP の行のとおり（FR-012 の「ほかの既定値は今と同じ」と SC-009-13）。）`UnknownOutputExtension` のときは `p3_export_media failed: <formatUnknownExtension の文>`。応答の 3 項目（`fallback_reason`・`encoder`・`svg_used_mode`）は今の実装のまま（`contracts/cli-and-mcp.md` 5 節）で、T042 が固定する。`tools/list` の説明は変えない。T042 を緑にする。 → 記録（2026-12-13）: mode を省くと null にし、validateConfig の前に resolveOutputPlan を呼ぶ（ステップ数は timelineTotal()、frames の既定は 60 のまま）。UnknownOutputExtension は `p3_export_media failed: <文>`。「SC-009-9..SC-009-12 (MCP)」が緑。既存の「McpServer p3_render_snapshot and p3_export_media produce valid PNGs…」は試験を直さずに通った（export_seq は既にあるフォルダ）。全体 421/421。

## Phase 9: W2 実装の直後の試験

**Purpose**: 実装がすべて終わった直後に、`zig build test` だけを流す。

- [x] T046 [指揮者] `run zig build test --summary all` を流す。試験の件数が T003 の件数より減っていないこと、`validation_errors: 0`、T001 のハッシュ（`export_modal` は T021 の新しい値、ほかの 8 件は変わらない）、T002 の値（SC-009-13）が変わっていないことを確かめる。落ちたときは、下の「進め方」の「落ちたとき」に従う。 → 記録（2026-12-13）: W2。p3-dev で `zig build test --summary all` は 14/14 steps・421/421 通過（T003 の 388 件から増えた）。root と、一般の利用者（uid 1000、新しいキャッシュ）の両方で流し、後者では権限の試験も飛ばされずに通った。SC-008-5 の 9 件（export_modal は T021 の 0x9d9e0c6b811dc524、ほかは T001 の値）、新しい completed_warning、SC-009-13 の 8 件がすべて緑。validation の試験も緑。

## Phase 10: simplify → W3

**Purpose**: 実装がすべて終わってから、実装の担当とは別の [simplify] の担当が、009 の変更全体に 1 回かける。その間、ほかの担当は手を止める。

- [x] T047 [simplify] `/simplify` を、009 のまだコミットしていない変更全体に対して行う。振る舞いを変えない。T001 のハッシュ、T002 の値、受け渡しの約束の名前、`contracts/` の決まりを変えない。他の人が移しただけのコード・テストは書き換えない。変えたファイルと理由を一覧にする。 → 記録（2026-12-13）: 4 ファイルを直した（vk_context.zig は変えていない）。studio_overlay: 大きさの表を exportSizePreset と comptimePrint で作り exportSizePresetOf で引く、export_size_choice_count、GuiAnimMode.selectable、範囲の文字列を定数から作る、「その他」欄の補助関数 4 つ。video_exporter: native_path_type・isExistingDir・recordedWriteError を pub にし、OutputPlan.applyTo を足した。commands・server: 写しを消して共用、CLI のエラー文の print を 1 回に。名前は消さず足しただけ。見送り: data-model に名前のある状態、上限内の空の警告（T039）、警告の「…」の O(n²)（ハッシュに効くおそれ）、009 より前の resolveFormat、writeSnapshotFile の移動（T028）、試験の共有モジュール化など。変える前の写しは /tmp/claude-1000/s/797938149917/scratchpad/simp-before/。
- [x] T048 [指揮者] W3: `run zig build test --summary all` だけを、T046 と同じ見方で流す。 → 記録（2026-12-13）: W3。新しいキャッシュ・uid 1000 で 14/14 steps・421/421 通過（T046 と同じ件数）。SC-008-5 の定数 9 件と completed_warning は T046 と同じ値。

## Phase 11: improve-code（Opus の案出し、Fable の査読）→ W4

**Purpose**: 提案までを出し、査読してから、採るものだけを直す。

- [x] T049 [improve] `/improve-code` を、009 で足した・変えた行（`src/export/video_exporter.zig` の失敗の記録・決め方、`src/ui/studio_overlay.zig` の配置・大きさ・入力欄、`src/render/vk_context.zig` の決定、`src/cli/commands.zig`・`src/mcp/server.zig` の配線）に対して行い、改善案の一覧（効果・トレードオフ・根拠つき）を出す。コードは書き換えない。 → 記録（2026-12-13）: 案 10 件（段 3 が 2、段 5 が 5、段 6 が 3）。一覧は /tmp/claude-1000/s/797938149917/scratchpad/improve-009/proposals.md。どれも sc0085_hash_*・sc009_13_* に効かない。421/421 を確かめた。
- [x] T050 [査読] T049 の一覧を、作り手とは別の新しい Fable が査読する（渡すものは「書き方」の [査読] のとおり）。各案を、(a) 009 の範囲内か、(b) 他の人が移しただけのコード・テストを書き換えていないか、(c) 振る舞いが変わらないか、で採る・採らないに分ける。範囲外・移しただけのコードは採らない。main から振る舞いが変わって、監視・発報・ログの数え方に効く案は、採らずに「相談が必要」の案として別に出す。 → 記録（2026-12-13）: 新しい Fable が査読。採る 8 件（案 1・2・5・6 の前半・7・8・9・10）、採らない 1（案 6 の後半。009 より前の行）、相談が必要 2 件。案 3（GUI の時系列が 10,000 ステップを超えると失敗。main から）は利用者の判断で 009 では今のまま、上限は後の feature で 72,000 に上げる（spec Clarifications）。案 4（長いパスで知らない拡張子の文が空）は利用者の判断で案 B、パスの先頭を「…」で切って文を出す（contracts 3.2・data-model 3.4 に書き足し）。結果は同じフォルダの review.md。
- [x] T051 [P] [書き出し] 採った案のうち、`src/export/video_exporter.zig` の分を直す（無ければ省く）。 → 記録（2026-12-13）: 案 5（write_failure_buf_len・unknown_extension_buf_len（値は今のまま）・svg_over_limit_buf_len と、最長の文が入ることの試験）、案 9（hasTimeline）、案 8（movingModeFor。静止画の 2 か所はそのまま）、案 2 → 案 4（試験「SC-009-11: formatUnknownExtension cuts the head of a path too long…」を先に書いて赤を確かめ、入らないときはパスの先頭を「…」にして末尾を UTF-8 の区切りから残す）。sc009_13_* は書き換えていない。
- [x] T052 [P] [画面] 採った案のうち、`src/ui/studio_overlay.zig` の分を直す（無ければ省く）。 → 記録（2026-12-13）: 案 1（試験「the GUI export size range is the range validateConfig accepts (FR-003)」）・案 7（`60` に名前）・案 9（selectable が video_exporter の閾値を使う）・案 10（範囲の定数に名前）を入れた。009 より前の行と sc0085_hash_* は書き換えていない。uid 1000 で 423/424（赤は [書き出し] の作業途中の案 4 の試験 1 件）。
- [x] T053 [P] [GUI接続] 採った案のうち、`src/render/vk_context.zig` の分を直す（無ければ省く）。 → 記録（2026-12-13）: 案 5: vk_context.zig の 3 か所の置き場を定数に（失敗の文と試験は write_failure_buf_len = max_path_bytes + 256、警告は svg_over_limit_buf_len = 512。今より小さくなるが、査読の条件どおりで、文が必ず入ることは [書き出し] の試験で確かめている）。uid 1000 で 422/423（赤は [書き出し] の作業途中の案 4 の試験 1 件。vk_context の試験はすべて緑）。
- [x] T054 [P] [CLI・MCP] 採った案のうち、`src/cli/commands.zig`・`src/mcp/server.zig` の分を直す（無ければ省く）。 → 記録（2026-12-13）: 案 5: commands.zig と server.zig の 3 か所ずつの置き場を video_exporter の write_failure_buf_len・unknown_extension_buf_len・svg_over_limit_buf_len に（大きさは今と同じ）。案 6 の前半: MCP の「<tool> failed: <文>」を writeToolFailedSentence にまとめた（置き場 max_path_bytes + 1024、入らないときの扱いは今のまま）。案 6 の後半は行わない。uid 1000 で 14/14 steps・422/422 通過。
- [x] T055 [指揮者] W4: `run zig build test --summary all` だけを、T046 と同じ見方で流す。 → 記録（2026-12-13）: W4。新しいキャッシュ・uid 1000 で 14/14 steps・424/424 通過（W3 の 421 に、案 1・案 5・案 2 の試験 3 件）。SC-008-5 の定数 9 件と completed_warning は W3 と同じ値、sc009_13_* の 8 件は simplify の前の写しと同じ値。

## Phase 12: W5 全部の確認

**Purpose**: 完了のゲート。コマンドは Docker の `p3-dev:latest` で行う。指揮者が背景のコマンドで 2〜3 本ずつ同時に流す。

- [x] T056 [指揮者] 全部の確認（Quint 以外）。 → 記録（2026-12-13）: zig test は W4 と同じソースで 14/14 steps・424/424（T003 の 388 から増えた）。spirv-val は shaders/spv の 4 つすべて通過、`git status --short shaders/` は空。5 ターゲットのクロスビルド（x86_64-linux・aarch64-linux・x86_64-windows・aarch64-macos・x86_64-macos）はすべて終了コード 0。`tools/ffmpeg/e2e.sh`（`--network none`）は ok 47・FAIL 0 で all checks passed（T005 と同じ件数）。
  - `run zig build test --summary all`: すべて通る。`validation_errors: 0`。件数が T003 より減っていない。
  - `spirv-val`: `shaders/spv/` のすべてが通る。`git diff --stat -- shaders/` が空（shader を変えていない）。
  - 5 ターゲットのクロスビルド（`for t in x86_64-linux aarch64-linux x86_64-windows aarch64-macos x86_64-macos; do run zig build -Dtarget="$t" || echo "FAILED: $t"; done`）: 5 つとも終了コード 0。
  - `tools/ffmpeg/e2e.sh`: すべて通る（T005 の結果と合わせる）。
- [x] T057 [指揮者] Quint の全モデルの `typecheck`・`run`・`verify` を流す: `specs/001-mvp/streaming.qnt`・`specs/002-viewer-studio/playback.qnt`・`specs/003-cross-platform/ui_viewport.qnt`・`specs/005-simulation-comparison/layer_sync.qnt`・`specs/008-export-progress-ui-scale/export_progress.qnt`。009 は新しいモデルを足さず、どれも直していないので、結果が 008 の完了のときと同じ（`[ok]`）であることを確かめる。引数は 008 の tasks.md の T059 と同じ（008 は `run --invariant=allInvariants --max-samples=100000 --max-steps=40` と `verify --invariant=allInvariants --max-steps=20`、約 270 秒。001・002・003・005 は `run --invariant=allInvariants --max-samples=1000` と `verify --invariant=allInvariants --max-steps=10`）。 → 記録（2026-12-13）: p3-dev で、モデルを容器の中に写して流した（読み取り専用で渡した 1 回目は verify が `_apalache-out` を作れずに止まった）。5 つとも typecheck・run・verify が終了コード 0。verify は 001 [ok]（30 秒）、002 [ok]（8 秒）、003 [ok]（10 秒）、005 [ok]（195 秒）、008 [ok]（183 秒）。008 の完了のときと同じ。
- [x] T058 [指揮者] `quickstart.md` の 4 節（CLI）・5 節（MCP）を手で流し、期待のとおりになることを確かめる（権限の無い保存先は `-u 1000:1000` で）。`quickstart.md` 2 節の対応が T040〜T042・T022〜T024 の試験で足りているかも見る。 → 記録（2026-12-13）: e2e.sh が作った 19:53 の zig-out/bin/p3 を、p3-dev・uid 1000・`--network none` で流した。データは 10 ステップの ts.pvd（12³）、1 ステップの one.vtk、三角形 3,942,108 の big.vtk（/tmp/claude-1000/s/797938149917/scratchpad/t058/）。CLI: a.mp4 は 10 フレーム（av1, 1280x720）、b.gif は turntable の 60 フレーム、`-o dir/` は dir の中に 10 枚で dir_frames は無い、c.xyz と拡張子なしは 4 節の文と exit=1（拡張子なしは「末尾に / を」の案内つき）、v.svg は「ベクターの要素数（3,942,108）が上限（25,000）を超えています。…」の warning と exit=0（<image 0 件、<polygon 3,942,108 件）。親フォルダの作成、途中がファイル（NotDir）、読み取り専用フォルダ（AccessDenied）、/dev/full（NoSpaceLeft）も文のとおり。MCP: mode なしの m.mp4 は成功で fallback_reason none・encoder・codec あり・svg_used_mode なし（frames 省略は決めたとおり 60）、m.xyz は isError true と 5 節の文、p3_render_snapshot は /tmp/o/new/dir を作って成功、`slice_sweep`＋`png-seq` は成功（フォルダでない /tmp/o/s は契約 1 節のとおり s_frames）、vector の v.svg は svg_used_mode vector と warnings の文。権限（AccessDenied）と途中がファイル（NotDir）の MCP の文も確かめた。quickstart 2 節の対応は T022〜T024・T040〜T042 の試験で足りている。

## Phase 13: W6 WSLg の窓の確認

**Purpose**: `quickstart.md` 6 節を、WSLg の窓で行う（`tools/wslg/x11.py`。T004）。

- [x] T059 [指揮者] `quickstart.md` 6.1（大きさ）・6.2（動き）・6.3（失敗と警告）を、写した画面と、できたファイルの `file`・`ffprobe` で確かめる。p3 の終わりの出力が `validation_errors: 0`。確かめられなかったものは「未確認（理由）」にする（下の「未確認の欄」）。 → 記録（2026-12-13）: e2e.sh が作った 19:53 の zig-out/bin/p3 を WSLg に出し、合成のクリックと撮影で確かめた（写しは /tmp/claude-1000/s/797938149917/scratchpad/t059/shots/、データは t058/d/）。6.1: 大きさの行は「窓の大きさ（1280 × 800）」と 4 つ・2 段目に「その他」で、選択は 1 つ。「1920 × 1080」を選んで PNG を書くと 1920 x 1080（窓は 1280x800 のまま）。開き直しても「1920 × 1080」が選ばれたまま。「その他」で 1920・1080 と範囲が出る。5〜7（1000x640・800x600・960x540）は T020 で確かめた。6.2: 10 ステップの ts.pvd で MP4 を選ぶと「時系列」が選択。GIF のターンテーブルは 60 フレーム（1280x800）で、0 枚目と 30 枚目でカメラの向きが違う。断面を y 軸・OFF にして断面スイープの GIF は 60 フレームで、断面が下から上へ動き、書き出しの後も画面の断面は OFF。1 ステップの one.vtk で MP4 を選ぶと「時系列」が Disabled、「ターンテーブル」が選択。6.3: 保存先を一時的に chmod 555 にして PNG を書くと「書き出し失敗」に「保存先に書き込む権限がありません: …/p3_export_002.png（AccessDenied）」、［閉じる］で設定に戻る。セル 117,649 の big50.vtk を SVG・ベクターで書くと、完了のモーダルにパスの下 3 行の警告「ベクターの要素数（1,411,788）が上限（25,000）を超えています。…」（SVG に <image 0 件、<polygon 1,411,788 件）。validation_errors: ホストには Khronos の検証の層が無いので、p3-dev の中から WSLg に出し（VK_LOADER_DEBUG=layer で VK_LAYER_KHRONOS_validation の読み込みを確かめた）、1920x1080 の PNG と時系列の MP4（av1, 1920x1080, 10 フレーム）を書いてから WM_DELETE_WINDOW で閉じ、validation_errors: 0。

## Phase 14: converge と現行仕様への書き写し

- [x] T060 [converge] 実装に関わっていない新しい Opus が `/speckit-converge` を行い、spec・plan・この tasks に対して、まだ作っていない作業が残っていないかを見る。残りは、このファイルの末尾に新しい節として足す（既存の節は書き換えない）。 → 記録（2026-12-13）: 新しい Opus が converge。所見 3 件（重 0・中 1・軽 2）。中 1（GUI で探索の権限が無いフォルダが FR-009 の文にならない）は末尾の節に T064〜T066 として足した。軽 1（フレーム数の上限の定数）は利用者の判断に合わせて採らず、末尾の節に理由を書いた。軽 2（writePpm のエラー名の変化が `p3 view --out` にも及ぶ）は利用者に相談。試験は 424/424。
- [x] T061 [指揮者] 下の「未確認の欄」を、実際に確かめた結果で埋める。確かめられなかったものは「未確認（理由）」のまま残す。 → 記録（2026-12-13）: 下の「未確認の欄」を、確かめた結果に書き換えた。残る未確認は 3 件（Windows の 125%・WSLg の拡大率・WSLg での打ち込み）。
- [x] T062 [小変更] `specs/current/spec.md` に、009 の差分を書き写す。最後の段階（T056〜T061 の後）に行う。 → 記録（2026-12-13）: Sonnet が書き写した。新しい要件 EXP-018〜021・EXP-AC11・AC12、変えた要件 EXP-003・MCP-004、インターフェース一覧の 2 か所、「実装が仕様より広く受け付けるもの」に 1 項、末尾に新しい節「009 の反映で分かった、main からの変化（2026-12-13）」（`p3 view --out` のエラー名、GUI の時系列の 10,000 ステップ、CLI・MCP のエラーの文字列）。
  - 追加（ADDED）: EXP-018・EXP-019・EXP-020・EXP-021・EXP-AC11・EXP-AC12。
  - 変更（MODIFIED）: EXP-003（`vector` の上限）、MCP-004（応答の 3 項目と `mode` を省いたとき）、インターフェース一覧の「形式の自動判定」、同 `p3_export_media` の出力、「実装が仕様より広く受け付けるもの」（`slice_sweep`・`png-seq`）。
  - 確認状況の行に日付と結果を書く（008 の反映と同じ形）。削除（REMOVED）: なし。
- [x] T063 [指揮者] T062 の書き写しを確かめる。`spec.md` の「現行仕様との差分」の各項目が `specs/current/spec.md` に入っていること、ほかの節を書き換えていないこと（`git diff -- specs/current/spec.md` で見る）。違いがあれば [小変更] に戻す。 → 記録（2026-12-13）: 書き写しの前の控え（008 の書き写しもまだコミットしていないので `git diff` ではなく控えと比べた）との差分で、差分の節の項目がすべて入り、既存の節は書き換えていないことを確かめた。EXP-021 に FR-014 が要件として足されていたので、差分の節のとおり FR-012・FR-013 だけに戻させた（FR-014 はインターフェース一覧の「形式の自動判定」に入っている）。

## 未確認の欄

実機・環境の都合で確かめられないものは、ここに「未確認（理由）」と書く。確かめられたものは、確かめた方法と結果に書き換える。

- Windows の 125% の見た目（`quickstart.md` 6 節）: 未確認（今のコードから作った Windows 版の p3.exe を手元の Windows で起動すると「Invalid argument」で止まり、Code Integrity の記録にスマートアプリコントロールのイベント 3118 が出た。2026-12-13 20:18、008 と同じ）。代わりに T008 の配置の試験（拡大率 1.25・1.5・2.0）が緑。
- WSLg（X11）の拡大率: 未確認（WSLg の拡大率は 1.0 のままで変えられない。008 と同じ）。1.0 の見た目は T020・T059 で確かめた。
- 「その他」の欄への打ち込みを WSLg で行うこと: 未確認（`x11.py` にキーを送る命令が無い）。打ち込み・確定・丸めは T015 の試験が緑。WSLg では、押すと全部選んだ状態（反転の色）になることまで T020 で確かめた。
- 空きの無いファイルシステム・権限の無い保存先: 作れた。試験は uid 1000 のコンテナで流し、権限は chmod、空きは /dev/full（T022・T064・T065。root では未確認を出して飛ばすので、W2〜W4・T066 は uid 1000 で流した）。GUI の窓でも、chmod 555 の保存先で「保存先に書き込む権限がありません」（T059）、64KB の tmpfs を保存先にして「ディスクの空きが足りません: /full/p3_export.png（NoSpaceLeft）」が出ることを確かめた（p3-dev から WSLg に出した。写しは t059/shots/h1_nospace.png）。
- 7680x4320 の GUI の書き出しで llvmpipe のメモリが足りるか: 足りた（T016。PNG・SVG・偽の ffmpeg の -s が 7680x4320 で一致し、試験の最大 RSS は 853MB）。
- 7680x4320 の MP4 を `tools/ffmpeg/e2e.sh` で書けるか: 書けた（T005。ffprobe で av1,7680,4320,2。W5 の e2e.sh も ok 47・FAIL 0）。

## 依存と並べ方

- T001・T002・T003 → すべての実装。T004 → T020、T059。T005 はいつでも。
- Phase 2: T006 と T007 は並べてよい（ファイルが別）。
- Phase 3: T008 → T009（同じファイル）。T009 は T007 の後。
- Phase 4: T010・T011 は並べてよい。T010 → T012（T008・T009 の後）。T012 → T013。T011 は T013 が緑にする。
- Phase 5: T014 → T015（同じファイル）、T016 は並べてよい。T017 → T018（同じファイル。T012 の後）。T019 は T013・T017 の後。T020 は T018・T019 の後。T021 は T020 の後。
- Phase 6: T022・T023・T024・T025 は並べてよい（別のファイル）。T026 → T027・T028・T029 は並べてよい。T030 は T025 の後。
- Phase 7: T031〜T034 は並べてよい。T035 → T036・T037。T038 は T033 の後（T030 の後）。T039 は T035・T038 の後。
- Phase 8: T040〜T042 は並べてよい。T043 → T044・T045 は並べてよい。
- [書き出し] の実装は T026 → T035 → T043 の順（同じファイル）。その間、[CLI・MCP]・[GUI接続] は、ストーリーごとの試験を書き、前のストーリーの配線を進める。
- Phase 9（T046）は Phase 4〜8 のすべての後。T047 → T048 → T049 → T050 → T051〜T054（並べてよい）→ T055 → T056〜T058 → T059 → T060 → T061 → T062 → T063。

### 並べて進める例

- 最初の分かれ目（T001〜T003 の後）: [書き出し]（T006）、[画面]（T007）、[小変更]（T004・T005）を同時に進める。
- Phase 4〜5 の間: [画面] は T008 → T021 を直列に進め、[GUI接続] は T011・T013・T016・T019、[書き出し] は T022・T026 を進める。
- Phase 6〜8: [書き出し] が T026・T035・T043 を順に出す間に、[CLI・MCP] と [GUI接続] が、すでに出た分の配線を進める。

## 進め方

- 先に終わらせる: T001〜T003 → Phase 2 → Phase 3 → US2（Phase 4）→ US1（Phase 5）。大きさと種類が、この feature の出発点（重い食い違い 2 件）。
- 次に US3・US4（P2）。US5（P3）は、[書き出し]・[CLI・MCP] の手が空いたら並べて進めてよい（GUI と独立）。
- 1 つのストーリーが終わるごとに、そのストーリーの試験が通ることと、T001・T002 の値が変わっていないことを見てから次へ進む。
- 担当ごとのファイルの割り振りと、つなぎ目の順番は、冒頭の「書き方」「受け渡しの約束」「順番と待ち合わせ」のとおり。同じファイルを 2 つの担当が直さない。担当を越える直しが要るときは、直さずに、その担当へ知らせる。
- tasks.md への書き込み: 実装の間は指揮者がまとめて行う。担当は結果を指揮者に報告し、行の末尾の記録とチェック（`[x]`）は指揮者が書く。
- 落ちたとき（W2〜W6 のどれか、またはストーリーの区切りの確認で落ちたとき）: 原因の調べは Opus に任せる。直しはそのファイルの担当が行い、落ちた段からやり直す（例: W4 で落ちたら、直した後に W4 から流す）。

## 試験の対応表

### 成功の基準（SC）

| 基準 | 確かめる試験 |
|---|---|
| SC-009-1 | ・T016（GUI の経路の大きさ。PNG・SVG と、偽の ffmpeg に渡る大きさ）<br>・T005（MP4 の実際の大きさ、`tools/ffmpeg/e2e.sh` の本物の `ffprobe`）<br>・T010（`resolveGuiExport` の全組み合わせ） |
| SC-009-2 | ・T015（範囲の外の値の丸め）<br>・T010（窓の大きさが範囲の外のとき） |
| SC-009-3 | ・T008（部品が収まり重ならない。拡大率 4 × 論理の窓 4。960x540 を含む）<br>・T014（ラベルが省略されない、選択状態が 1 つ、窓の大きさの数字）<br>・T020・T059（WSLg の目視。拡大率 1.0 だけ）<br>・Windows の 125% は未確認の欄 |
| SC-009-4 | ・T014（クリック 2 回） |
| SC-009-5 | ・T011（フレーム数、ステップ、向き、断面の位置、CLI との一致）<br>・T010（`effectiveAnimMode` の全組み合わせ） |
| SC-009-6 | ・T022（文の表、`exportMedia`）<br>・T023（CLI・MCP の 2 つ）<br>・T024（GUI）<br>・権限・空きの実環境は未確認の欄（作れないとき） |
| SC-009-7 | ・T022・T023・T024（4 つの入口で親フォルダを作って成功） |
| SC-009-8 | ・T031（`svg_over_limit`、`<image` が無い、上限以内・`auto` が同じバイト列）<br>・T032（CLI の標準エラー、MCP の `warnings`）<br>・T033・T034（GUI） |
| SC-009-9 | ・T040（`resolveOutputPlan`）<br>・T041（CLI）<br>・T042（MCP） |
| SC-009-10 | ・T040（`sequence_in_place`、ffmpeg が無いときの `_frames`）<br>・T041 |
| SC-009-11 | ・T040・T041・T042（知らない拡張子、`--format` を指定したとき） |
| SC-009-12 | ・T042（`fallback_reason`・`encoder`・`svg_used_mode` の入る条件） |
| SC-009-13 | ・T002（変える前に固定）<br>・T031（SVG の 3 つのモード）<br>・T041（CLI `--mode timeseries` の `--frames` 省略で 10 フレーム）<br>・T042（MCP `mode: "timeseries"` の `frames` 省略で 60 フレーム）<br>・T046・T048・T055・T056（変更後に同じ値で通ること） |

### 機能要件（FR）

| 要件 | 確かめる試験 |
|---|---|
| FR-001 | ・T014（選択肢の並び、窓の大きさのラベル）<br>・T008（拡大率ごとの収まり） |
| FR-002 | ・T015（範囲の丸め、初期値、「その他」に移るときの値） |
| FR-003 | ・T014（ラベル、選択状態が 1 つ）<br>・T008（デザイントークン・拡大率・小さい窓）<br>・T014（1 回押すだけで決まる） |
| FR-004 | ・T014（初期値と記憶、次の起動に持ち越さない） |
| FR-005 | ・T016（静止画・動画・SVG が選んだ大きさ、窓・拡大率が影響しない、進み具合のカードはスワップチェーンの大きさ）<br>・T010（窓の大きさのときの値）<br>・T005（MP4 の実際の大きさ） |
| FR-006 | ・T010（動きの形式で 3 つ、静止画で出ない、時系列の Disabled） |
| FR-007 | ・T010（初期値、記憶、覚えた時系列とステップ 1） |
| FR-008 | ・T011（種類ごとのフレーム、画面の断面が変わらない）<br>・T010（フレーム数） |
| FR-009 | ・T022（文の表）<br>・T023（CLI・MCP）<br>・T024・T025（GUI） |
| FR-010 | ・T022（`exportMedia`）<br>・T023（`p3_render_snapshot` を含む）<br>・T024（GUI） |
| FR-011 | ・T031・T032・T033・T034 |
| FR-012 | ・T040・T041・T042 |
| FR-013 | ・T040・T041・T042（文は `contracts/cli-and-mcp.md` 3.2） |
| FR-014 | ・T040（フォルダの中へ、`_frames` の扱い、Windows の区切り）<br>・T041（CLI）<br>・T042（MCP の `output_path`） |
| FR-015 | ・T042 |
| FR-016 | ・T042（綴りの受け付けと `tools/list` の説明） |

### 変わる・残す今の試験

- 直す: `sc0085_hash_export_modal`（T021。値は新しく）、「controls stay inside the card without overlapping」・「HUD toggles fit the card」（T008。配置の前提）、`commands.zig:3411` 付近の `-o x.gif` が `FormatModeMismatch`（T041）、`inferFormat` の知らない拡張子の試験（T040）。
- 残す（変わらないことを確かめる）: `sc0085` の ほかの 8 件（T001・T021・T046）、`video_exporter.zig:2798` の `out_dir/` → `out_dir_frames`（T040）、T002 の値。

## converge で見つかった作業（2026-12-13）

**Purpose**: T060 の converge（実装に関わっていない Opus）で見つかった、まだ仕様に届いていない所を埋める。根拠と確かめ方は、converge の担当から指揮者への報告（SendMessage）にある。

### GUI で、探索の権限が無い保存先フォルダの失敗が FR-009 の文にならない（中）

- [x] T064 [US3] [書き出し] 試験を先に書く（`src/export/video_exporter.zig`。赤でよい。FR-009・SC-009-6）。探索（x）の権限が無いフォルダ（`chmod 600` など。uid 1000 で流す。root では chmod が効かないので、今の試験と同じく「未確認」を出して飛ばす）の中のパスを `resolveNonClobberPathAlloc` に渡すと、今は `statFile` の `AccessDenied` を「在る」と数えて 999 個の名前をすべて使用中とみなし、`error.PathAlreadyExists` を返す。仕様どおりなら、GUI はこの保存先でも書き出しに進み、`exportMedia` の書き込みの失敗として「保存先に書き込む権限がありません: <パス>（AccessDenied）」の文になる。試験は、この保存先で `PathAlreadyExists` にならないこと（書き出しに進めること）と、既にあるファイルを上書きしないという今の約束（`pathExists` のコメント）が崩れないことの両方を確かめる。 → 記録（2026-12-13）: 試験「SC-009-6: resolveNonClobberPathAlloc keeps a path in a folder that cannot be searched, and nothing is overwritten」を足し、uid 1000 で赤（PathAlreadyExists）を確認。既存ファイルが書けず中身が変わらないこと、権限を戻すと _001 に進むことも見る。root では未確認を出して飛ばす。
- [x] T065 [P] [US3] [GUI接続] GUI の経路の試験を書く（`src/render/vk_context.zig`。赤でよい。FR-009・SC-009-6 の GUI の入口）。T024 の試験と同じ形で、`exportFromStudioModal` に探索の権限が無いフォルダを保存先として渡すと、失敗のモーダルの文が `formatWriteFailure` の「保存先に書き込む権限がありません: …（AccessDenied）」だけになり、「出力先のファイル名を決められません: PathAlreadyExists」（`vk_context.zig:5799`）にならないこと。root のときは飛ばして「未確認（root では chmod が効かない）」を出す。 → 記録（2026-12-13）: 試験「GUI export into a folder without search permission shows only the permission sentence, not PathAlreadyExists (009 T065, SC-009-6, FR-009)」を足し、uid 1000 で赤（「出力先のファイル名を決められません: PathAlreadyExists」）を確認。root では未確認を出して通る。
- [x] T066 [US3] [書き出し] T064 を緑にする（`src/export/video_exporter.zig` の `pathExists`・`resolveNonClobberPathAlloc`。T064 の後）。直し方は担当が決める。T024 で `NotDir` を「無い」と数えるようにした直しと同じ場所。T065 も緑になることを確かめ、`sc009_13_*` の 8 件が変わっていないことを見る。 → 記録（2026-12-13）: `pathExists` が `statFile` の `AccessDenied` も「無い」と数えるようにした（そのフォルダの中は書くために開けないので、上書きは起きない。T064 で確かめる）。指揮者が uid 1000・新しいキャッシュで全体を流し、14/14 steps・426/426（W4 の 424 に T064・T065 の 2 件）、exit 0。T064・T065 は未確認を出さずに緑。`sc009_13_*` の 8 件は simplify の前と同じ。

### 採らなかった所見（指揮者、2026-12-13）

- フレーム数の上限を名前の付いた定数 1 つにまとめる（converge の軽 1。案は T067・T068）: 利用者の判断（009 では今のまま、上限の変更は後の feature）に合わせ、定数にまとめるのも後の feature で行う。spec.md の Clarifications の文面が「009 の作業」とも読めたので、指揮者が「その feature で」と分かる文面に直した。
