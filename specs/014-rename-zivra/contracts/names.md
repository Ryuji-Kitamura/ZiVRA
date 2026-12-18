# Contract: 外から見える名前（`014-rename-zivra`）

スクリプトと MCP のクライアントが頼る名前。014 の後はこれだけを受け付け、古い名前（`p3`・`p3_*`・`P3_*`）は受け付けない。

## CLI

- 実行ファイル: `zvr`（Windows は `zvr.exe`）。サブコマンド・フラグ・終了コード・出力の形は変えない。
- `zvr --version` → `zvr 0.1.0`

## MCP（`zvr mcp`）

- `serverInfo.name`: `zvr-mcp`
- ツール: `zvr_add_layer`・`zvr_configure_comparison`・`zvr_configure_layer`・`zvr_export`・`zvr_export_media`・`zvr_inspect_dataset`・`zvr_load_dataset`・`zvr_render_snapshot`・`zvr_set_camera`・`zvr_set_display`・`zvr_set_slice`・`zvr_set_timestep`・`zvr_set_time_variable`（13 個。引数と返り値は今と同じ）
- `p3_*` を呼ぶと、今の知らないツールと同じ「Unknown tool」の JSON-RPC のエラー。

## 環境変数

- `ZVR_FFMPEG`: ffmpeg の場所（今の `P3_FFMPEG` と同じ意味・同じ順で探す）
- `ZVR_UI_SCREENSHOT_DIR`・`ZVR_XDND_DATA`: 試験と開発用
- `ZVR_BIN`: `tools/` のスクリプトが使う実行ファイルの場所

## 設定のフォルダ

- Linux・BSD: `$XDG_CONFIG_HOME/ZiVRA`（無いか相対パスなら `~/.config/ZiVRA`）
- Windows: `%APPDATA%\ZiVRA`（無ければ `%USERPROFILE%\AppData\Roaming\ZiVRA`）
- macOS: `~/Library/Application Support/ZiVRA`

## 既定の出力の名前

- GUI の書き出しの既定の名前: `zvr_export`（例: `zvr_export.png`、連番PNG は `zvr_export_frames/`、重なると `zvr_export_001.png`）
