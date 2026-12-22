# Data Model: 書き出しが途中で失敗したときに書きかけを残さない

## 1. 出力の置き場（`src/media/staged_output.zig` の `Staged`）

1 回の書き出しで、`exportMedia`（と、`exportMedia` を通らない 2 つの書き込み）が自分で持つ記録（research.md R3）。

- `final_path`: 利用者が指定した出力先（GUI は名前を変えて決めたもの）。
- `mode`: 次のどれか（research.md R5）。
  - `staged`: 仮の名前に書いて、成功したら置き換える。
  - `direct`: 出力先がすでにあり、普通のファイルでもフォルダでもないので、直接書く。
- `temp_path`: `staged` のときの仮のパス。`final_path` と同じフォルダの `.<final_path の名前>.zvr-tmp`（research.md R2）。
- `journal_path`: `staged` のときの控えのファイル（ZiVRA の設定のフォルダの `pending_exports/<pid>-<n>`。research.md R12）。書けなかったら空。
- `kind`: 1 つのファイル（`file`）か、連番PNG のフォルダ（`dir`）か。
- 連番PNG で出力先のフォルダがあるかは、記録に持たず、置き換えるとき（3 節）に調べる（実装のときに決めた。書いている間にフォルダが作られても、置き換えの時点の状態で決まる）。

決まり:
- 書き始める前に、`temp_path` に前の残り（ファイルかフォルダ）があれば消す。
- 仮のものを作る前に控えを書く。書き出しが終わったら（成功でも失敗でも）控えを消す。
- 書く処理には `temp_path`（`direct` なら `final_path`）を渡す。
- 書く処理が成功したら、3 節のとおり置き換える。失敗したら 2 節のとおり片付ける。
- 012 の連番PNG への切り替えでは、動画の `temp_path` を片付けてから、連番PNG の新しい記録で書く。

## 2. 失敗のあとの片付け

1. `staged` なら `temp_path` を消す（連番PNG はフォルダの中の画像を消してからフォルダを消す）。無いもの（FileNotFound）は飛ばす。
2. `direct` なら何もしない（出力先を消さない）。
3. 消せなかったら、パスとエラー名を `std.log.warn` に出し、続ける。返す失敗は、もとの失敗のまま（FR-004）。
4. `WriteFailure` に記録されたパスが `temp_path`（またはその中の画像）なら、`final_path`（またはその中の同じ名前）に書き換える（research.md R4）。

## 3. 成功したときの置き換え

- 1 つのファイルの形式: `rename(temp_path, final_path)`。前からあった `final_path` は置き換わる（今と同じ結果）。
- 連番PNG:
  - 出力先のフォルダが無い: `rename(temp_path, final_path)`（フォルダごと）。
  - 出力先のフォルダがある: 仮のフォルダの画像を 1 枚ずつ `rename` で `final_path` に移し、空になった仮のフォルダを消す。
- 置き換えに失敗したら、失敗として知らせ（理由の文のパスは `final_path`）、2 節のとおり残った仮のものを消す。

## 4. 書く処理に渡すパス（コードの場所）

- 動画: ffmpeg の出力のパス（`src/media/frame_sink.zig` の `openVideo`、`buildFfmpegArgv` の `output_path`）。012 の ffmpeg の失敗のときの削除（`src/media/video_exporter.zig` 350〜351 行目）も `temp_path` を消す。
- GIF・APNG: `FrameSink.open` の `.gif`・`.apng`（`frame_sink.zig` 173・195 行目から）。
- Animated SVG: `writeAnimatedSvg`（`src/media/svg_frames.zig` 598 行目）。SVG の 1 枚は `writeSvgStill`。
- 1 枚の画像: `FrameSink.writeFrame` の `.still`（`frame_sink.zig` 277〜283 行目）。
- 連番PNG: `FrameSink.open` の `.png_sequence`（213 行目から）と `writeFrame` の `.png_sequence`（287〜293 行目）。`writeSequenceInto`（426〜431 行目）は 026 で消し、`video_exporter.zig` の `writeSequenceStaged` に置き換えた。結果のパス（`out.path`）は `final_path` にする。
- `exportMedia` を通らない書き込み: MCP の `writeSnapshotFile`（`src/mcp/server.zig` 2573〜2581 行目）、CLI の `zvr view --headless --out`（`src/cli/commands.zig` 1483 行目）。

## 5. 起動のときの片付け（research.md R12）

1. ZiVRA の設定のフォルダの `pending_exports/` の控えを 1 つずつ読む。
2. 控えの名前のプロセスの番号が動いていれば、飛ばす。
3. 動いていなければ、中身の仮のパスが `.zvr-tmp` で終わるときだけ、2 節の 1 と同じに消す。そのあと控えを消す。
4. どこで失敗しても `std.log.warn` を出して続け、起動は止めない。

## 6. モデル（`specs/025-quint-model-review/export_fallback.qnt`）

- 変える動作: `joinAfterAbort`（どの理由の中断でも `video_partial' = false`・`on_disk' = 0`）。
- 変える不変条件: `noPartialVideoInv`（`or abort_reason == RenderError` を外す）。
- 足す不変条件: `noPartialOutputInv`（research.md R10 の 2 つの式）。
- 消すもの: `knownViolationNoPartialVideo`。
- 直すコメント: research.md R10 に挙げた行。
- 変えないもの: `writeFail`・`windowCloseInConfirm`・`quitWritesNothingInv`・ほかの動作と不変条件・witness。
