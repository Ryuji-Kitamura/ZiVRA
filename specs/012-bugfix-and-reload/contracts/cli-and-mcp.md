# Contract: CLI と MCP（`012-bugfix-and-reload`）

## 1. CLI `p3 export` の `--ffmpeg-fallback`

- 書式: `--ffmpeg-fallback <fail|png-seq>`。既定は `fail`。大文字・小文字は区別しない。
- 知らない値: 標準エラーに `error: invalid --ffmpeg-fallback '<値>' (expected fail or png-seq)`、終了コード `2`（今の引数の誤りと同じ）。
- 動画でない形式（`png`・`gif` など）に付けても、何も起きない（エラーにしない）。
- 使い方の文（`src/cli/flags.zig:58-72`）の `[--ffmpeg <path>]` の後に `[--ffmpeg-fallback <fail|png-seq>]` を足す。

### 1.1 `fail` で書けないとき

標準エラーに次の 3 行を出し、終了コード `1`。何も書かない（途中の失敗は、書きかけの動画を消してから）。

```text
error: export failed: <理由>
tried ffmpeg: <出どころ> <パス>[, <出どころ> <パス>...]
hint: add --ffmpeg-fallback png-seq to write a PNG sequence (<名前>_frames) instead
```

- `<理由>`: `ffmpeg not found` / `ffmpeg has no encoder for <codec>` / `ffmpeg failed while encoding`。
- `<出どころ>`: 今の結果の文（`ffmpeg: <source> <path>`、`src/cli/commands.zig:1948-1967`）と同じ綴り（`FfmpegSource.jsonName`: `option`・`env`・`bundled`・`path`。`src/export/ffmpeg_locator.zig:20-33`）。
- `tried ffmpeg` には、書き出しに渡した候補をすべて並べる（2026-12-17 の実装。途中で失敗した `ffmpeg failed while encoding` のときも同じで、実際に動いたのが 1 つでも、ほかの候補まで出ることがある）。
- `<名前>_frames` には、連番PNG にしたときに書くフォルダのパス（`-o`・`output_path` を土台にしたもの。例 `/tmp/x/out_frames`）を出す。

### 1.2 `png-seq` で切り替えたとき

今と同じ（標準出力の `fallback_reason:` と `ffmpeg:` の行、終了コード `0`）。

## 2. CLI `--preset fit`

- `--preset <isometric|front|top|side|fit>`。`fit` は向きを変えずに全体を収める。向きは `--yaw`・`--pitch`（無ければ既定の向き）。
- MCP の `p3_set_camera` の `preset: "fit"` と同じカメラになる（spec SC-001a）。
- 使い方の文の `--preset` の選択肢に `fit` を足す。

## 3. MCP `p3_export_media` の `ffmpeg_fallback`

- 入力: `ffmpeg_fallback`（文字列、任意）。`fail`（既定）・`png_sequence`（`png-seq` も同じ）。
- `tools/list` の入力スキーマ（`src/mcp/server.zig:2340`）に `"ffmpeg_fallback":{"type":"string","enum":["fail","png_sequence","png-seq"]}` を足す。
- 知らない値: ツールのエラー `p3_export_media: invalid ffmpeg_fallback '<値>' (expected fail or png_sequence)`。

### 3.1 `fail` で書けないとき

ツールのエラー（`"isError": true`）として、次の文を 1 つの text で返す。何も書かない。

```text
p3_export_media failed: <理由>. tried ffmpeg: <出どころ> <パス>[, ...]. Set ffmpeg_fallback to "png_sequence" to write a PNG sequence (<名前>_frames) instead.
```

`<理由>` と `<出どころ>` は 1.1 と同じ。

### 3.2 応答（成功のとき）

- `fallback_reason` の値の種類は変えない（MCP-004）。`fail` で成功したときは、いつも `none`。
- `png_sequence` で切り替えたときは、今と同じ（`actual_format: "png_sequence"`、`fallback_reason` に理由、`ffmpeg_source`・`ffmpeg_path`）。
