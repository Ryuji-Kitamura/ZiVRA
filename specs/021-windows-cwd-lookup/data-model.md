# Data Model: Windows で、作業フォルダに置かれたプログラムを動かさない（`021-windows-cwd-lookup`）

新しく保存するデータは無い。変わるのは、ffmpeg の候補を作る処理の返り値と、それを持ち回る 3 つの構造体の欄。

## ffmpeg_locator.Resolved（新しい型）

`ffmpeg_locator.resolve` の返り値。

| 欄 | 型 | 意味 |
|---|---|---|
| `candidates` | `[]const Candidate` | 試す ffmpeg の並び（今の返り値と同じ）。Windows では 0 件になり得る。 |
| `path_missing` | `bool` | Windows で、指定（`--ffmpeg`・`ZVR_FFMPEG`）が無く、PATH の絶対パスの項目のどこにも `ffmpeg.exe` のファイルが無かったとき真。PATH が設定されていないときも真。Windows のほかでは常に偽。 |

決まり:
- `path_missing` が真のとき、`candidates` に出どころが `path` の候補は無い。
- Windows では、出どころが `option`・`env` でない候補は、すべて絶対パス。
- Windows のほかでは、今と同じ並び（PATH に無いときの区切りの無い `"ffmpeg"` を含む）。

## Candidate（今のまま）

`path`（文字列）と `source`（`option`・`env`・`bundled`・`path`）。変えない。

## 欄を足す構造体

| 構造体 | 足す欄 | 既定 | 使う所 |
|---|---|---|---|
| `export_config.ExportConfig` | `ffmpeg_path_missing: bool` | `false` | `zvr export` の失敗の文（`cli/commands.zig:1994-1996`） |
| `studio_host.StudioWindowOptions` と `StudioHost` | `ffmpeg_path_missing: bool` | `false` | GUI の確かめの画面（`studioVideoPrecheck`・`studioFallbackPromptAfter`） |
| `mcp_server.McpServer` | `ffmpeg_path_missing: bool` | `false` | `zvr_export_media` の失敗の文（`mcp/server.zig:2452-2454`） |
| `ui_state.FallbackPrompt` | `path_missing: bool` | `false` | 確かめの画面の「探した場所」の行 |

既定を `false` にするので、欄を指定しない今の呼び出しと試験は、今と同じ文になる。

## ExportConfig の確かめ（`validateConfig`）

| 確かめ | 今 | 021 |
|---|---|---|
| 候補が 0 件 | エラー（`InvalidExportConfig`） | 許す |
| パスが空の候補がある | エラー | エラー（今のまま） |

## 起動の手前の確かめ（`chooseFfmpeg`）

`windows` が真のとき、次の候補は起動せずに飛ばす。
- 出どころが `bundled`・`path` で、`std.fs.path.isAbsoluteWindows` が偽のもの。

飛ばした候補は、起動に失敗した候補（`probe_fn` が `null` を返したもの）と同じに扱う。`checkVideoFfmpeg` は呼んだ回数から「試した候補」を並びの先頭からの範囲として数えている（`ffmpeg_job.zig:243-246`）ので、飛ばした候補も 1 回と数えて、この数え方を保つ。製品の経路では `resolve` がこの候補を作らないので、飛ばすのは試験の既定の値などから届いたときだけ。このとき失敗の文の「試した ffmpeg」には、飛ばした候補も並ぶ（spec FR-004 の例外として書く）。

`option`・`env` の候補は、区切りの無い名前でも今と同じに起動する（spec の Clarifications）。
