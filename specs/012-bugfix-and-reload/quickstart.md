# Quickstart: 012 の確かめ方

ビルドと試験は、今までと同じく docker の `p3-dev:latest` の中で動かす（`.refactor/scripts/zrun.sh <ボリューム> <命令>`。docker の箱は同時に 1 つ）。

## 1. 自動の確かめ

1. `zig build` と `zig build test`: 試験がすべて通る。数は 702 件から、足した試験の分だけ増える。書き換えた試験は `research.md` 1.4 節の 4 件と、呼び名の 2 件。
2. 5 つのクロスビルド（Linux x86_64・aarch64、Windows x86_64、macOS aarch64・x86_64）が通る。
3. `quint verify specs/012-bugfix-and-reload/reload.qnt` が不変条件を破らない。今の 6 つのモデルも今のまま通る。

## 2. CLI（ffmpeg が無い環境）

ffmpeg を見つからないようにする（`PATH` に入れず、`--ffmpeg` に無いパスを渡す）。

- `p3 export data.vtk -o out.mp4 --ffmpeg /nonexistent/ffmpeg`
  - 期待: 終了コード `1`、標準エラーに `contracts/cli-and-mcp.md` 1.1 の 3 行、`out.mp4` も `out_frames` もできない。
- `p3 export data.vtk -o out.mp4 --ffmpeg /nonexistent/ffmpeg --ffmpeg-fallback png-seq`
  - 期待: 終了コード `0`、`out_frames/` に連番PNG、標準出力に `fallback_reason:   ffmpeg_not_found`。
- `p3 export data.vtk -o a.png --preset fit` と、MCP で `p3_set_camera {preset:"fit"}` → `p3_render_snapshot` の画像が同じ（同じ大きさ・同じデータ）。

## 3. MCP

- `p3_export_media {output_path:"x.mp4"}`（ffmpeg が無い）: `isError: true`、文に `ffmpeg_fallback` の案内。
- `p3_export_media {output_path:"x.mp4", ffmpeg_fallback:"png_sequence"}`: 今と同じ成功、`fallback_reason: "ffmpeg_not_found"`。

## 4. GUI（Linux の WSLg で、利用者か Claude が操作する）

1. ffmpeg が無い状態で GUI を開き、MP4 を書き出す → 確かめの画面（`contracts/gui-behavior.md` 1 節）。［やめる］で設定の画面に戻り、ファイルができていない。［連番PNG で書き出す］で `<名前>_frames` ができる。
2. レイヤーを 2 つ開き、比較サマリのボタンの名前、カードの行・見出し、並べて比較の名前の札を押して、アクティブなレイヤーと折りたたみが変わる。カメラは動かない。
3. 配色を「スカラー」にして、識別色の見本が薄く、枠が無い。左パネルの行に識別色の丸がある。
4. 3 つの `.vtk` があるフォルダを開き、2 つ目を表示する。4 つ目を足して F5 → ステップ数 4、2 つ目のまま。2 つ目を消して F5 → 1 つ目を表示、トーストに「1 個のファイルが見つからなくなりました」。

## 5. Windows の実機（利用者が確かめる）

手元は Linux なので、Claude は Windows の実機で動かせない。次を「未確認（実機が無い）」として残し、利用者に確かめてもらう。

1. 「ファイル」>「フォルダを開く…」、レイヤーパネルの［+ フォルダ追加］、書き出しの画面の［フォルダを選択］で、エクスプローラーの形の画面が出る。
2. 前に選んだフォルダが最初に開く。
3. 選んだフォルダが読み込まれる（保存先になる）。キャンセルで何も変わらない。
