# Data Model: 名前を ZiVRA に変える（`014-rename-zivra`）

データの形は変わらない。変わるのは名前と、アイコンの読み取りだけ。

## 1. 名前の対応

- 見せる名前: `P3`・`P3 Viewer`・`P3 3D Studio`・`p3 について` → `ZiVRA`・`ZiVRA`・`ZiVRA`・`ZiVRA について`
- 実行ファイル: `p3`・`p3.exe` → `zvr`・`zvr.exe`
- MCP: サーバー `p3-mcp` → `zvr-mcp`、ツール `p3_<名前>` → `zvr_<名前>`（13 個。`<名前>` は変えない）
- 環境変数: `P3_FFMPEG`・`P3_UI_SCREENSHOT_DIR`・`P3_XDND_DATA`・`P3_BIN` → `ZVR_` を頭にしたもの
- 設定のフォルダ: `p3` → `ZiVRA`（中のファイル名は変えない）
- 既定の出力: GUI の書き出しの既定の名前 `p3_export`（`p3_export.png`・連番PNG の `p3_export_frames/` など）→ `zvr_export`。`.gitignore` の `p3_snapshot*.png` → `zvr_snapshot*.png`
- Zig: モジュール `p3` → `zvr`、パッケージ `.p3` → `.zvr`
- Vulkan: `pApplicationName` `p3` → `zvr`、`pEngineName` `p3-vulkan` → `zvr-vulkan`
- docker のイメージ: `p3-dev`・`p3-ffmpeg-build` → `zvr-dev`・`zvr-ffmpeg-build`

## 2. アイコン（`IconImage`）

- `.ico` の目録（`ICONDIR` と `ICONDIRENTRY`）から、幅と高さが求めるもの（32・48）で、中身が BMP（`BITMAPINFOHEADER`、32bpp、圧縮なし）の画像を探す。
- 取り出したもの: 幅、高さ、上の行から並べた ARGB（u32）の画素。X11 の `_NET_WM_ICON` にそのまま並べられる形。
- 守ること: 目録の数・オフセット・大きさがファイルの外を指すとき、BMP の高さが幅の 2 倍（画素と AND マスク）でないとき、32bpp でないときは、エラーを返す（パニックしない。壊れた入力の試験を足す）。PNG の項目は読み飛ばす。
