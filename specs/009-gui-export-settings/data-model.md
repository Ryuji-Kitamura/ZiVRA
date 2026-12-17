# Data Model: GUI の書き出しの設定と書き出しの扱いのそろえ（`009-gui-export-settings`）

**Spec**: `specs/009-gui-export-settings/spec.md`

この文書は、009 で足す・変える型と状態を書く。差分に書かない型は、今のまま変わらない。型の名前は案で、実装のときにリポジトリの命名に合わせて決める。

---

## 1. GUI の書き出しの設定（EXP-018・EXP-019）

### 1.1 `ExportSizeChoice`（`src/ui/studio_overlay.zig`）

大きさの行の選択。

- `window`: 「窓の大きさ」。既定。
- `hd`: 1280 × 720。
- `full_hd`: 1920 × 1080。
- `wqhd`: 2560 × 1440。
- `uhd`: 3840 × 2160。
- `custom`: 「その他」。値は `ExportSettings.custom_width`・`custom_height`。

よく使う 4 つの値は、1 つの表（`export_size_presets`）に持ち、ラベルもそこから作る（「1920 × 1080」）。

### 1.2 `ExportSettings` に足すもの（`src/ui/studio_overlay.zig:288`）

- `size_choice: ExportSizeChoice = .window`
- `custom_width: u16 = 1280`、`custom_height: u16 = 720`: 「その他」の値。いつも範囲（幅 `64..7680`、高さ `64..4320`）の中。
  - 「その他」を選んだとき、それまで選んでいた大きさ（`window` なら、そのときの窓の大きさを範囲に丸めたもの）を入れる（FR-002）。
- `anim_choice: ?GuiAnimMode = null`: 種類の選択。`null` は「まだ選んでいない」（FR-007 の初期値の規則を使う）。
- `GuiAnimMode`: `timeseries`・`turntable`・`slice_sweep`。`video_exporter.AnimationMode` の 3 つに 1 対 1 で対応する（`snapshot` は含まない）。

守ること。

- `ExportSettings` は overlay が起動の間持ち、モーダルを閉じても消えない（今と同じ）。次の起動には持ち越さない（FR-004・FR-007）。
- `applyTo` は、今と同じく形式の設定だけを `ExportConfig` に写す。大きさと種類は写さない（1.3 で決める）。

### 1.3 `resolveGuiExport`（`src/ui/studio_overlay.zig`。純粋な関数）

書き出しを始める時点に、ホスト（`vk_context.zig` の `exportFromStudioModal`）が `loader.mutex` を持った中で 1 回だけ呼ぶ。

- 入力:
  - `settings: ExportSettings`
  - `total_steps: u32`: 共通タイムラインのステップ数（マルチレイヤーは `globalTotalSteps()`）。
  - `window_w: u32`、`window_h: u32`: そのときのスワップチェーンの大きさ（物理ピクセル）。
- 出力 `GuiExportPlan`:
  - `width: u32`、`height: u32`: `window` は窓の大きさを範囲に丸めたもの、`custom` は `custom_width`・`custom_height`、ほかは表の値。
  - `mode: AnimationMode`: 静止画の形式は `snapshot`。動きの形式は、`effectiveAnimMode`（1.4）。
  - `frame_count: u32`: `timeseries` は `total_steps`（1 以上）、`turntable`・`slice_sweep` は 60、`snapshot` は 1。
- ホストは、ほかの値（fps・断面・ステップ・HUD・レイヤー）を今と同じく画面の状態から入れる。断面スイープの軸は `latest_req.slice.axis`。

### 1.4 `effectiveAnimMode`（純粋な関数）と、全組み合わせ

- `anim_choice == null`: `total_steps >= 2` なら `timeseries`、そうでなければ `turntable`。
- `anim_choice == timeseries` かつ `total_steps <= 1`: `turntable`。
- それ以外: `anim_choice` のとおり。

モーダルの表示も同じ関数で決める（選択状態は `effectiveAnimMode` の結果に付け、「時系列」の Disabled は `total_steps <= 1`）。

試験で確かめる組み合わせ（すべて）:

- `anim_choice`: `null`・`timeseries`・`turntable`・`slice_sweep`（4）
- `total_steps`: 1・2・10（3）
- 形式の種類: 静止画・アニメ・動画（3）
- `size_choice`: 6、窓の大きさ: 範囲の中・幅が 64 未満・高さが 4320 より大きい（3）

## 2. 書き出しモーダルの状態（`src/ui/studio_overlay.zig`）

### 2.1 `WidgetKind` に足すもの

- `export_anim_mode`（添字 0..2）: 動きの選択肢。
- `export_size_choice`（添字 0..5）: 大きさの選択肢。並びは 1.1 の順。
- `export_size_field`（添字 0 = 幅、1 = 高さ）: 「その他」の入力欄。

### 2.2 入力欄のフォーカス

今の `export_name_focused: bool` を、1 つの値に置き換える。この節の値の持ち主は `StudioOverlay`（`StudioOverlay.export_text_focus`・`StudioOverlay.size_edit`・`StudioOverlay.size_edit_len`・`StudioOverlay.size_edit_before`）。`ExportSettings`（1.2）には入れない。

- `ExportTextFocus`: `none`・`name`・`width`・`height`。`StudioOverlay.export_text_focus` の型。
- `isTextInputActive()` は、`export_modal_open and focus != none`（ピッカーのときは今と同じ）。
- `handleTextKey`:
  - `name`: 今と同じ（Enter は書き出しを実行する）。
  - `width`・`height`: 欄にフォーカスが移ったときは、今の値を全部選んだ状態（反転表示）にする。選んだ状態で最初に数字か Backspace を受けたら、編集の文字列を空にしてから扱う（spec.md Clarifications の implement の段階）。数字だけを編集の文字列に足す。Enter で確定してフォーカスを外す（書き出しは実行しない）。Escape で編集の前の値に戻してフォーカスを外す。
- 編集の文字列: `StudioOverlay.size_edit: [8]u8`、`StudioOverlay.size_edit_len: u8`、編集の前の値 `StudioOverlay.size_edit_before: u16`。フォーカスが `width` か `height` の間だけ意味を持つ。
- 確定（`commitSizeEdit`）: 空なら `size_edit_before` に戻す。そうでなければ整数にして範囲に丸め、`custom_width` か `custom_height` に入れる。
  - 確定の契機は次の 5 つ（plan 2 節・`research.md` 4 節もこの 5 つにそろえる）: Enter、欄の外のクリック、ほかの欄へのフォーカスの移動、［書き出し］（`exportRequest` の最初）、モーダルを閉じる。

### 2.3 `VisualState` に足すもの

- `export_size_choice`、`export_anim_choice`、`export_text_focus`（今の `export_name_focused` を置き換える）、`export_size_edit_gen: u32`（編集の文字列が変わるたびに増やす）。
- 「窓の大きさ」のラベルは `UiSnapshotState.width`・`height` から作る。窓が変わると、今と同じく描き直しが起きる。

### 2.3.1 モーダルの形（analyze の段階の利用者の判断、案 B）

- `ExportModalDensity`: `standard`・`compact`。持たずに、毎フレームのレイアウトで `exportModalDensity(sh: f32) ExportModalDensity` から決める（`sh` は論理の高さ。`sh < 598` なら `compact`）。純粋な関数。
- 形ごとの数（行の間隔・部品の高さ・カードの高さ・各行の y）は `contracts/export-modal.md` 1.1・1.3・1.4。当たり判定と描画は、同じ形の数を使う。
- 窓の大きさが変わると形も変わることがあるので、`VisualState` には足さない（窓の大きさの変化で、今と同じく描き直しが起きる）。

### 2.4 完了のモーダルに足すもの

- `export_result_warning: std.ArrayList(u8)`: vector の上限の警告（3.3）。空なら出さない。
- `finishExportCompletedWithReason` の後に `setExportResultWarning(text)` で入れる（`setExportResultFfmpeg` と同じ形）。

## 3. 書き出しの結果と失敗（`src/export/video_exporter.zig`）

### 3.1 `ExportConfig` に足すもの

- `sequence_in_place: bool = false`: 連番PNG を `output_path` のフォルダの中にそのまま書く（`-o <dir>/`。FR-014）。`false` は今と同じ（`resolveSequenceDirAlloc` の名前）。
- `failure: ?*WriteFailure = null`: 書き込みで失敗したときの記録（3.2）。

### 3.2 `WriteFailure`

- `path_buf: [std.fs.max_path_bytes]u8`、`path_len: usize`: 失敗した書き込み先のパス。
- `recorded: bool`: 書き込みの所で失敗したときだけ `true`。
- 書く所: フォルダを作る（`createDirPath`）、ファイルを開く・書く（静止画・APNG・GIF・SVG）、連番のフォルダと各ファイル、ffmpeg の出力のパス（やり直しの前）。データの読み込み・描画・ffmpeg の起動の失敗では書かない。
- 持ち主は呼び出し側（GUI・CLI・MCP）。`exportMedia` は書くだけで、確保しない。
- 書くスレッドと読むスレッド: GUI（008 の補助スレッドがあるとき）は、書き込みの失敗を補助スレッドが記録し、主スレッドは補助スレッドを join した後にだけ読む（008 の `helperJoinInv`: join は補助スレッドが終わりを知らせた後）。join の前には読まない。CLI・MCP は同期の経路なので、同じスレッドで書いて読む。
- やり直しのとき: 動画が失敗して連番PNG でやり直す（`ffmpeg_failed`）ときは、やり直しを始める前に `recorded` を偽に戻す。やり直しが書き込み以外（データの読み込みなど）で失敗したときに、前の試行の記録で「保存先のフォルダがありません」などと出さないため。
- `recordWriteFailure(failure: ?*WriteFailure, path: []const u8, err: anyerror) void`（公開）: 記録の口。`failure` が `null` なら何もしない。`path` を `path_buf` に写し（長すぎるときは切る）、`recorded` を真、`err_name` を `@errorName(err)` にする。`exportMedia` の中の書く所はすべてこの関数で記録する。渡すパスは、`createDirPath` の失敗では「`createDirPath` に渡したフォルダのパス」（連番のフォルダなら、そのフォルダ。親フォルダを作るときは、その親フォルダ）、ファイルを開く・書くの失敗では、そのファイルのパス。`exportMedia` を通らずに書く `p3_render_snapshot`（`server.zig:1007` の `createFile`・`writeStreamingAll`）と、その親フォルダを作る `createDirPath` も、この関数で記録してから `formatWriteFailure` で文にする。
- `err_name: []const u8`: 記録したときのエラー名。`formatWriteFailure` は、返ってきたエラーとこの名前が一致するときだけ文を作る（記録の後に別の原因で失敗したときに、記録を使わないため）。

### 3.3 `ExportResult` に足すもの

- `svg_over_limit: ?SvgOverLimit = null`
- `SvgOverLimit`: `count: usize`（作った要素の数。Animated SVG はフレームの合計）、`limit: u32`（比べた上限）。`svg_mode == .vector` で `count > limit` のときだけ入る。

### 3.4 文を作る関数

- `formatWriteFailure(buf: []u8, err: anyerror, failure: *const WriteFailure) ?[]const u8`
  - `failure.recorded` が偽、`@errorName(err)` が `failure.err_name` と違う、またはエラー名が原因の表（`research.md` 7 節）に無いときは `null`（呼び出し側は今の出し方にする）。
  - 文の形は `contracts/cli-and-mcp.md` 3 節。
- `formatUnknownExtension(buf: []u8, path: []const u8, entry: enum { cli, mcp }) []const u8`: FR-013 の文。`entry` で `--format`・`format` を言い分ける（`contracts/cli-and-mcp.md` 3.2）。パスが長くて `buf` に入らないときは、パスの先頭の側を `…` で切って収め、空の文を返さない（同 3.2）。
- `formatSvgOverLimit(buf: []u8, info: SvgOverLimit) []const u8`: FR-011 の文。数は 3 桁ごとに `,`。

## 4. CLI・MCP の形式の決め方（EXP-021）

### 4.1 `resolveOutputPlan`（`src/export/video_exporter.zig`。純粋な関数）

- 入力:
  - `format: ?ExportFormat`: `--format`・`format`。省いたら `null`。
  - `mode: ?AnimationMode`: `--mode`・`mode`。省いたら `null`。
  - `output_path: []const u8`
  - `path_is_dir: bool`: `output_path` が既にあるフォルダか（呼び出し側が調べる）。
  - `path_type: std.fs.path.PathType`: パスの区切りの規則。呼び出し側は、Windows の実行ファイルでは `.windows`（`/` と `\` の両方が区切り）、ほかでは `.posix`（`/` だけ）を渡す。区切りかは、`path_type` で分けて `std.fs.path.PathType.isSep(.windows, u8, c)`・`isSep(.posix, u8, c)` を呼ぶ（zig 0.17.1 の `isSep` は規則を comptime で受けるため。`isSepWindows` という関数は無い）。試験は Linux の上で `.windows` も渡し、Windows の規則（`out\` で終わる）を表で確かめる。
    - `.uefi` は p3 のターゲットに無い（5 ターゲットは Linux・Windows・macOS）。`switch` では `.windows` を分け、`.posix`・`.uefi` は `else` で `.posix` の規則（`/` だけ）にまとめる。
  - `total_steps: u32`
- 出力 `OutputPlan`: `format: ExportFormat`、`mode: AnimationMode`、`sequence_in_place: bool`。
- エラー: `UnknownOutputExtension`（新しい）、`FormatModeMismatch`（今と同じ。`mode` を指定したときの組み合わせ）、`InvalidOutputPath`（空のパス）。
- 規則の表は `contracts/cli-and-mcp.md` 1 節。

### 4.2 `defaultMovingMode(total_steps: u32) AnimationMode`

- `total_steps >= 2` なら `timeseries`、そうでなければ `turntable`。GUI の 1.4 の `null` の規則と同じ関数を使う。

### 4.3 `ExportError` に足すもの

- `UnknownOutputExtension`

### 4.4 呼び出し側

- CLI（`commands.zig`）: `--mode` を `?AnimationMode` で持つ。ステップ数が分かった後（`2565`。マルチレイヤーでは共通タイムラインのステップ数 `globalTotalSteps()`＝`max(1, 各レイヤーのステップ数の最大)`、1 レイヤーでは `stepCount()`。今の `total_steps` がこの値）に `resolveOutputPlan` を呼び、結果を `cfg.format`・`cfg.mode`・`cfg.sequence_in_place` に入れる。`mode` が `timeseries` になり `--frames` を省いていれば、フレーム数をステップ数にする（今の `2567` を、決まった後の `mode` で行う）。
- MCP（`server.zig`）: `mode` を `?AnimationMode` で持ち、`validateConfig` の前に `resolveOutputPlan` を呼ぶのは CLI と同じ。ステップ数は `timelineTotal()`（共通タイムラインのステップ数 `globalTotalSteps()`）。`path_is_dir` は `output_path` を調べる。フレーム数は今と同じで、`frames` を省くと種類にかかわらず 60（CLI のようにステップ数にはしない。`contracts/cli-and-mcp.md` 1.4）。

## 5. 状態の移り変わり（書き出しモーダル）

008 の `ExportModalPhase`（`closed`・`configuring`・`exporting_progress`・`completed`・`failed`）は変えない。009 で足す状態は、すべて `configuring` の中だけで変わる。

- `configuring` の中:
  - 大きさの選択肢を押す → `size_choice` が変わる。`custom` に移るときは、それまでの大きさを `custom_width`・`custom_height` に入れる。
  - よく使う大きさ（または「窓の大きさ」）を経て「その他」に戻ると、前に打ち込んだ値は、その前の選択の大きさで上書きされる（FR-002 の「それまで選んでいた大きさ」）。「その他」から離れずに閉じて開いたときは、打ち込んだ値が残る（FR-004）。
  - 「その他」の欄を押す → フォーカスがその欄に移る（ほかの欄は確定する）。
  - 動きの選択肢を押す → `anim_choice` が変わる（Disabled の「時系列」は押せない）。
- ［書き出し］・ファイル名の欄の Enter → 編集中の欄を確定してから `exporting_progress` に移り、`ExportRequest` を返す。
- `exporting_progress`・`completed`・`failed` の間は、大きさ・種類・フォーカスは変わらない（008 と同じく入力を書き出しの操作として扱わない）。
- ［閉じる］・×・外側のクリック → 編集中の欄を確定して `closed`。選択は残る。
