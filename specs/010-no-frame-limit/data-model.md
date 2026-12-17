# Data Model: 書き出しのフレーム数の上限を無くす（`010-no-frame-limit`）

**Spec**: `specs/010-no-frame-limit/spec.md`

この文書は、010 で足す・変える型と関数を書く。差分に書かない型は、今のまま変わらない。関数の名前は案で、実装のときにリポジトリの命名に合わせて決める。

---

## 1. 書き出しの設定（`src/export/video_exporter.zig`。EXP-022・EXP-023）

### 1.1 `sequenceFramePath`（公開。純粋な関数）

連番PNG のファイルのパスを作る、ただ 1 つの関数（FR-012）。

- 形: `pub fn sequenceFramePath(buf: []u8, dir: []const u8, total_frames: u32, frame_idx: u32) error{NameTooLong}![]const u8`
- `buf` に入らないときは `error.NameTooLong`。`bufPrint` の `error.NoSpaceLeft` をそのまま返さない（`NoSpaceLeft` は EXP-020 の「ディスクの空きが足りません」に当たる名前で、長すぎるパスが空き不足に見えるため）。本番では `recordedWriteError` で記録しない（EXP-020 の対象外。エラー名で返る）。
- 出力: `<dir>/frame_<番号>.png`。区切りは今と同じ `/`。
- 番号の桁: `max(4, total_frames の 10 進の桁数)`。0 で埋める（FR-010）。

  | `total_frames` | 桁 | 例（`frame_idx = 0`） |
  |---|---|---|
  | 1〜9,999 | 4 | `frame_0000.png` |
  | 10,000〜99,999 | 5 | `frame_00000.png` |
  | 100,000〜999,999 | 6 | `frame_000000.png` |
  | 4,294,967,295（`u32` の最大） | 10 | `frame_0000000000.png` |

- 桁を求める所は、この関数の中だけに置く（ほかの関数から桁を求めない）。
- 置き場: 呼び出し側が持つ。本番（`FrameSink.writeFrame`）は `[std.fs.max_path_bytes]u8` を使う（今の `allocPrint` をやめる）。
- 呼ぶ所: 本番の 1 か所（`FrameSink.writeFrame` の `png_sequence`）と、試験の補助 8 か所（`research.md` 7 節）。
- `total_frames == 0` は来ない（`validateConfig` が断る）。来ても 4 桁で作る。

### 1.2 `resolveFrameCount`（公開。純粋な関数）

`--frames`（MCP は `frames`）を省いたときのフレーム数を決める（FR-002〜FR-004）。

- 形: `pub fn resolveFrameCount(explicit: ?u32, mode: AnimationMode, total_steps: u32) u32`
- 規則:
  - `explicit` があれば、その値（`0` もそのまま返す。`0` を断るのは `validateConfig` と MCP の検査）。
  - `explicit == null` かつ `mode == .timeseries`: `max(1, total_steps)`。上限で丸めない。
  - `explicit == null` でほかの `mode`: `60`（`ExportConfig.frame_count` の既定と同じ値）。
- 呼ぶ所: CLI（`commands.zig`、`plan.applyTo` の後）と MCP（`server.zig`、`plan.applyTo` の後）。`mode` は `resolveOutputPlan` が決めた後の値を渡す。

### 1.3 `validateConfig`（`video_exporter.zig:881`）

- `cfg.frame_count < 1` だけを `error.InvalidExportConfig` にする。上限の条件を消す。
- 形式ごとの限り（APNG の通し番号）は見ない（`exportMedia` の中の 2.3 で見る）。

### 1.4 `ExportConfig.frame_count`

- 型は今と同じ `u32`、既定も今と同じ `60`。範囲は `1` 以上（上限なし）。

### 1.5 ターンテーブルの角度と断面スイープの位置（FR-013。純粋な関数）

- `pub fn turntableYawOffset(frame_idx: u32, total_frames: u32) f64`: `2π × f64(frame_idx) / f64(total_frames)`。
- `pub fn sweepPosition(frame_idx: u32, total_frames: u32) f64`: `f64(frame_idx) / f64(total_frames - 1)`。`total_frames <= 1` は呼ばない（`frameState` が今と同じく `cfg.slice_pos` を使う）。
- `frameState`（`video_exporter.zig:2714-2746`）の使い方:
  - ターンテーブル: `cam.yaw_rad = @floatCast(@as(f64, base_cam.yaw_rad) + turntableYawOffset(i, N))`、その後に今と同じく `cam.clampState()`。
  - 断面スイープ: `slice_pos = @floatCast(sweepPosition(i, N))`。
- 型の境目: `FrameState.cam.yaw_rad`・`FrameState.slice_pos` は今と同じ `f32`。`f32` に直すのは上の 2 か所だけ。`camera.zig`・`plane_slice` は変えない（案 X。利用者の答え、2026-12-14）。
- 値の決まり（FR-013）: どのフレームも、フレーム番号から計算し直す（前のフレームに足さない）。`f32` の値は、正しい値から丸めの分（ターンテーブルは `clampState` の折り返しを含めて `1 × 10^-6` ラジアン未満。断面スイープは ULP の半分以下）しかずれず、フレームの順に戻らない（ターンテーブルは 1 周の折り返しを除く）。隣り合う値が同じになることは許す。
- 10,000 フレーム以下の値: 断面スイープの `f32` の値は main と同じ。ターンテーブルは一部のフレームで最大約 `9.5 × 10^-7` ラジアン変わる（利用者が受け入れた。`research.md` 13 節）。

## 2. APNG の書き手（`src/export/apng_writer.zig`。FR-006・FR-008・FR-011）

### 2.1 `ApngEncoder` に足すもの

- `sink: ?*std.Io.Writer = null`: 書き先。`null` なら今と同じくすべて `out` に溜める。
- `out` の意味: 書き先があるときは「流す前の段取り」。流した後は空にする（容量は残す）。
- 作り方:
  - `init(gpa, width, height, frame_count, opts)`: 今のまま（書き先なし）。
  - `initToWriter(gpa, sink, width, height, frame_count, opts)`: 新しい。`init` と同じヘッダを作り、すぐ流す。
- 流す時点: `initToWriter` の後、`addFrame` の後、`finish` の後。
- 終わり方:
  - `finishAlloc`: 今のまま。書き先があるときは `error.FrameCountMismatch` でなく新しい `error.StreamingEncoder` を返す（使い方の誤り）。
  - `finish`: 新しい。書き先があるときだけ使う。`IEND` を書いて流す。書き先の `flush` はしない（ファイルを持つ呼び出し側が行う）。
  - `finishToFile`・`writeApngFile`・`encodeApngAlloc`: 今のまま。

### 2.2 エラー

- `Error` に足すもの: `WriteFailed`（書き先の失敗）、`SequenceNumberOverflow`（2.3）、`StreamingEncoder`（2.1）。
- `WriteFailed` の本当の原因は、書き先を持つ呼び出し側（`FrameSink`）が `std.Io.File.Writer.err` から取り出す（GIF の `gifWriteError` と同じ）。
- 失敗の後: 書き手は何もしない。`FrameSink.deinit` は、緩衝を流さずにファイルを閉じる（GIF と同じ）。書きかけのファイルは残る。

### 2.3 通し番号の検査（FR-011）

- `pub fn checkFrameCount(frame_count: u32) Error!void`: `frame_count == 0` または `frame_count > 1 << 30` なら `error.InvalidFrameCount`。`init`・`initToWriter` と、`exportMedia` の `.apng` の分かれ目（`writeFrames` の前）が呼ぶ。今の `frame_count > maxInt(i32)` の条件は、この条件に含まれる。
- `fn sequenceNumbersFor(is_first: bool, zdata_len: usize) u64`（純粋な関数）: 1 フレームが使う通し番号の数。`is_first` なら `1`（`fcTL` だけ）、そうでなければ `1 + max(1, ceil(zdata_len / max_chunk_payload))`。
- `addFrame` の検査: 圧縮した後、何かを `out` に足す前に、`next_seq + sequenceNumbersFor(...) - 1 > maxInt(i32)` なら `error.SequenceNumberOverflow` を返す（`u64` で計算）。このとき `out`・`next_seq`・`frames_written` は変えない。

## 3. Animated SVG の書き手（`src/export/svg_writer.zig`。FR-007・FR-008）

### 3.1 `Out` に足すもの

- `sink: ?*std.Io.Writer = null`: 書き先。`null` なら今と同じくすべて `list` に溜める。
- `fn drain(self: *Out) error{WriteFailed}!void`: 書き先があれば `list.items` を書いて、`list` を空にする（容量は残す）。書き先が無ければ何もしない。
- `raw`・`fmt`・`esc`・`color` は今のまま（`list` に足す）。

### 3.2 `AnimatedSvgWriter` に足すもの

- 作り方:
  - `init(gpa, opts, frame_count, used_mode)`: 今のまま（書き先なし）。
  - `initToWriter(gpa, sink, opts, frame_count, used_mode)`: 新しい。`init` と同じ先頭を作り、流す。
- 流す時点: `initToWriter` の中（`writeAnimationStyle` の途中を含む）、`addFrame` の後、`finish` の後。
- 終わり方:
  - `finishAlloc`: 今のまま。書き先があるときは `error.StreamingEncoder` を返す。
  - `finish`: 新しい。`finishAlloc` と同じ末尾（カラーバー・全体の HUD・`</svg>`）を書いて流し、`bytes` の無い `SvgResult`（`used_mode`・`primitives_written`・`frames_written`・`raster_frames`）を返す。
- `SvgError` に足すもの: `WriteFailed`、`StreamingEncoder`。

### 3.3 `writeAnimationStyle`

- 形: `fn writeAnimationStyle(out: *Out, frame_count: u32, fps: u32, loop_count: u16) error{ OutOfMemory, WriteFailed }!void`
- フレームごとの 2 行（`@keyframes p3k{i}{…}` と `#p3f{i}{animation-name:p3k{i};}`）を書くたびに、`out.list.items.len >= style_drain_bytes` なら `out.drain()` を呼ぶ。
- `const style_drain_bytes: usize = 64 * 1024`。
- 切り替えの位置の小数の桁: `keyframePositionDecimals(frame_count)`。

### 3.4 `keyframePositionDecimals`（純粋な関数）

- 形: `fn keyframePositionDecimals(frame_count: u32) u8`
- 規則: `max(5, frame_count の 10 進の桁数 - 2)`。

  | `frame_count` | 桁 |
  |---|---|
  | 1〜9,999,999 | 5（今と同じ） |
  | 10,000,000〜99,999,999 | 6 |
  | 100,000,000〜999,999,999 | 7 |
  | 1,000,000,000〜4,294,967,295 | 8 |

- 位置は、整数だけで計算する（2026-12-14 に変更。`research.md` 5 節）。`q = round_half_up(i × 100 × 10^桁 / N)` を `u128` で求め（最大でも約 `4.3 × 10^19`）、`q / 10^桁` と、`q % 10^桁` を桁の数だけ 0 で埋めたものを `.` でつないで書く。どの N でも、本当の値を正しく四捨五入した文字列になる。
- N が 10,000 以下では、今の `f64` の式と `{d:.5}` で書いた文字列と同じになる（`research.md` 5 節。全数で確かめた）。

## 4. 書き出しの経路（`src/export/video_exporter.zig`）

### 4.1 `FrameSink` の `apng`（FR-006・FR-009）

GIF の `GifState`（`video_exporter.zig:1992-2001`）と同じ形にする。

- `ApngState`: `path`、`file: std.Io.File`、`file_open: bool = true`、`write_buf: [16 * 1024]u8`、`file_writer: std.Io.File.Writer`、`enc: apng_writer.ApngEncoder`、`enc_live: bool = false`。
- `open`: ファイルを `createFile(.{ .truncate = true })` で開く（失敗は `recordedWriteError(path)`）→ `file.writer(io, &write_buf)` → `ApngEncoder.initToWriter(gpa, &file_writer.interface, …)`。`initToWriter` の `WriteFailed` は、ファイルの本当のエラーに戻して記録する。
- `writeFrame`: `enc.addFrame(rgba)`。`WriteFailed` だけを戻して記録する。`SequenceNumberOverflow`・`CompressionFailed`・`OutOfMemory` は記録しない。
- `finish`: `enc.finish()` → `file_writer.flush()` → ファイルを閉じる → 大きさをファイルから読む。どこで失敗しても、`WriteFailed` は戻して記録する。
- `deinit`: `enc_live` なら `enc.deinit()`、`file_open` なら閉じる（緩衝は流さない）。
- `apngWriteError(state, err)`: `error.WriteFailed` を `file_writer.err orelse error.WriteFailed` に置き換える（`gifWriteError` と同じ）。
- `FrameSink` は補助スレッドの中で `open` されることがある（008 の経路）。持つものは `SinkSettings` と自分のファイルだけで、今と同じ。

### 4.2 `exportMedia` の `.apng`（FR-011）

- `writeFrames` を呼ぶ前に `apng_writer.checkFrameCount(total_frames)` を呼ぶ。失敗は `error.InvalidFrameCount` をそのまま返す（記録しない）。

### 4.3 `writeAnimatedSvg`（FR-007・FR-009）

- 初めに（`prepareSvgFrame` の前に）ファイルを開き、16KB の `std.Io.File.Writer` を作る。失敗は `recordedWriteError(path)`。
- `AnimatedSvgWriter.initToWriter(gpa, &file_writer.interface, …)` で書き手を作る。
- 全フレームの後、`writer.finish()` → `file_writer.flush()` → 閉じる → 大きさをファイルから読む。
- `WriteFailed` は、`file_writer.err orelse error.WriteFailed` に戻して `recordedWriteError(path)` で記録する。
- 途中で失敗したとき（描画・読み込み・書き込み）: 緩衝を流さずにファイルを閉じる。書きかけのファイルは残る。
- `SvgOutcome.bytes` は、ファイルの大きさ（今は `res.bytes.len`。同じ値）。
- `writeBytesFile` は、1 枚の SVG（`writeSvgStill`）が今のまま使う。

### 4.4 `FrameSink.writeFrame` の `png_sequence`（FR-010・FR-012）

- `sequenceFramePath(&buf, ps.dir, settings.total_frames, frame_idx)` で名前を作る。`settings.total_frames` は `SinkSettings` に今からある値。

## 5. 入口（EXP-022）

### 5.1 CLI（`src/cli/commands.zig`）

- `commands.zig:2590-2592` を `cfg.frame_count = resolveFrameCount(if (frames_explicit) cfg.frame_count else null, cfg.mode, total_steps)` にする。
- `--frames` の読み取り（`:2398-2410`）は変えない（`u32` に入らない値は今と同じ `error: invalid --frames '<値>'`、終了コード `2`）。

### 5.2 MCP（`src/mcp/server.zig`）

- `max_frames`（`:44`）を消す。`min_frames` は残す。
- `frames` は `getOptionalU32(args, "frames")` の結果を `?u32` のまま持つ（今の `orelse 60` をやめる）。
- 範囲の検査: `frames` があり `< min_frames` なら `Export frames {d} out of range (must be >= 1)`。
- `cfg.frame_count` は、`plan.applyTo(&cfg)` の後に `resolveFrameCount(frames, cfg.mode, self.timelineTotal())` で入れる（`validateConfig` の前）。
- `tools/list` のスキーマ: `"frames":{"type":"integer","minimum":1}`。

### 5.3 GUI

- 本番のコードは変えない。`resolveGuiExport`（`studio_overlay.zig:506-510`）は、時系列のフレーム数をステップ数そのままにしている。
