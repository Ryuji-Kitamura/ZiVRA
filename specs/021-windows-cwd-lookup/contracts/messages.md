# Contract: 書き出しに失敗したときの文と、ダイアログ・DLL（`021-windows-cwd-lookup`）

元にした契約: `specs/012-bugfix-and-reload/contracts/cli-and-mcp.md` の 1.1・3.1、`gui-behavior.md` の 1・2。ここに書かないことは、元の契約のまま。

変わるのは Windows で `path_missing` が真のとき（`data-model.md`）だけ。Linux と macOS では `path_missing` は常に偽なので、文は今と同じ（FR-005）。

## 1. CLI `zvr export`（`--ffmpeg-fallback fail`）

`tried ffmpeg` の行だけが変わる。

```text
error: export failed: <理由>
tried ffmpeg: <候補の並び><PATH の注記>
hint: add --ffmpeg-fallback png-seq to write a PNG sequence (<名前>_frames) instead
```

- `<候補の並び>`: 今と同じ `<出どころ> <パス>[, <出どころ> <パス>...]`。候補が 0 件なら `none`。
- `<PATH の注記>`: `path_missing` が真なら、`, path (ffmpeg.exe not found on PATH)`。候補が 0 件なら、前の `, ` を付けずに ` (ffmpeg.exe not found on PATH)`。偽なら何も付けない。

例（Windows、同梱だけがあり PATH に無い、H.264）:

```text
error: export failed: ffmpeg has no encoder for h264
tried ffmpeg: bundled C:\Program Files\ZiVRA\ffmpeg.exe, path (ffmpeg.exe not found on PATH)
hint: add --ffmpeg-fallback png-seq to write a PNG sequence (C:\out\a_frames) instead
```

例（Windows、同梱も PATH も無い）:

```text
error: export failed: ffmpeg not found
tried ffmpeg: none (ffmpeg.exe not found on PATH)
hint: add --ffmpeg-fallback png-seq to write a PNG sequence (C:\out\a_frames) instead
```

終了コード（`1`）と、何も書かないことは今と同じ。

## 2. CLI `zvr export`（`--ffmpeg-fallback png-seq`）

標準出力の `ffmpeg:` の行は、今と同じく試した ffmpeg（指定したもの、または最後に試したもの）を出す。試したものが無いとき（候補が 0 件）は、今と同じく `ffmpeg:` の行を出さない（`cli/commands.zig:1971` は `res.ffmpeg` が `null` なら出さない）。`fallback_reason:` の行（`ffmpeg_not_found`）は今と同じに出る。

## 2a. 候補が 0 件で、連番PNG に切り替えたとき（CLI・MCP・GUI）

試した ffmpeg が無い（`fallback.ffmpeg` が `null`）。今も、動画でない書き出しでは同じ `null` の経路を通っていて、どの出し方も「出さない」になっている。021 でもそれを使う。

- CLI: `ffmpeg:` の行を出さない（`cli/commands.zig:1971`）。`fallback_reason:   ffmpeg_not_found` は出る。
- MCP: 応答の `ffmpeg_source`・`ffmpeg_path` の欄を出さない（`mcp/server.zig:1325`）。`fallback_reason` は `ffmpeg_not_found`。
- GUI: 完了の画面の、使った ffmpeg の表示を出さない（`studio_overlay.zig` の `export_result_ffmpeg` が空のとき）。
- 現行仕様 EXP-015 は「連番PNG に切り替えたときは、試した ffmpeg … と切り替えの理由を出す（MUST）」としている。試したものが無いときは理由だけを出すことを、FR-009 で EXP-015 に足す。

## 3. MCP `zvr_export_media`（`ffmpeg_fallback` が `fail`）

ツールのエラーの text の `tried ffmpeg:` の後ろを、1 と同じ書き方にする。

```text
zvr_export_media failed: <理由>. tried ffmpeg: <候補の並び><PATH の注記>. Set ffmpeg_fallback to "png_sequence" to write a PNG sequence (<名前>_frames) instead.
```

- 応答の JSON の形（`isError`、text が 1 つ）は変えない。新しい欄は足さない。
- 成功のとき（`png_sequence` で切り替えたときを含む）の `ffmpeg_source`・`ffmpeg_path` は今と同じ。

## 4. GUI の確かめの画面（`confirm_fallback`）

「探した場所」の行だけが変わる。

- 試した候補の行は今と同じ（「探した場所: <出どころの表示> <パス>」）。
- `path_missing` が真なら、試した候補の行の後に 1 行足す: 「探した場所: PATH（ffmpeg.exe は見つかりませんでした）」。
- 候補が 0 件なら、この 1 行だけになる。
- 行の数: Windows の候補は指定が無ければ多くて 2 つ（同梱・PATH）なので、足しても 2 行で、`FallbackPrompt.max_tried`（4 行）に収まる。指定（`--ffmpeg`・`ZVR_FFMPEG`）があるときは `path_missing` が偽なので足さない。
- 文字の長さ: 論理 800x600、拡大率 2.0 でもモーダルに収まること（012 と同じ確かめ）。

## 5. Windows のダイアログの予備の経路（PowerShell）

- 起動するプログラム: `<システムのフォルダ>\WindowsPowerShell\v1.0\powershell.exe`。システムのフォルダは `std.os.windows.getSystemDirectoryWtf16Le()` の値。
- 引数（`-NoProfile`・`-STA`・`-Command` とスクリプト）は今と同じ。
- そのパスにファイルが無いときは起動に失敗するので、今の「起動に失敗したとき」と同じく次の手段（アプリ内ピッカー）へ進む（前もってファイルの有無は見ない）。システムのフォルダが取れないときは、PowerShell を起動しない。
- 画面の順（エクスプローラーの形 → フォルダーの参照 → PowerShell → アプリ内ピッカー）は今と同じ。

## 6. Windows の DLL を探す順

- 起動の最初（`main` の最初の文）で、作業フォルダを DLL を探す順から外す（`SetDllDirectoryW` に空の文字列）。
- アプリのフォルダ・システムのフォルダ・Windows のフォルダ・PATH は残る。
- 設定に失敗しても、何も出さずに起動を続ける。
- `vulkan-1.dll` が読めないときのエラー（`error.LibraryNotFound`）と、その後の案内は今と同じ。
