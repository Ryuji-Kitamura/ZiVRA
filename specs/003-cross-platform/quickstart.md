# Quickstart & Verification Scenarios: `003-cross-platform`

## 1. 3 OS クロスビルド検証（Linux / Windows / macOS）

```bash
# ホスト（Linux x86_64）ネイティブビルド＆全自動テスト（GUIイベント統合テスト含む）
zig build test --summary all
zig build -Doptimize=ReleaseFast

# 3 OS / 5 ターゲット クロスビルド完了ゲート
zig build -Dtarget=x86_64-linux
zig build -Dtarget=aarch64-linux
zig build -Dtarget=x86_64-windows
zig build -Dtarget=aarch64-macos
zig build -Dtarget=x86_64-macos
```

## 2. `hello.vtk`（線分データ）・表現モード・テーマ・表示設定の確認

```bash
# 線分のみの POLYDATA (hello.vtk) を自動ライン表現＋ライトテーマで開く
./zig-out/bin/p3 view /mnt/c/Users/kitamura/Downloads/hello.vtk --theme light --line-width 2.0 --software

# 粒子（点群）モード・大きめ粒子サイズ・純黒背景で表示
./zig-out/bin/p3 view simulation.vtu --repr points --point-size 10 --bg black --scalar cell:pressure --software
```

## 3. 全主要 VTK 形式・スカラー変数・時間変数の走査

```bash
# 利用可能な全スカラー変数（POINT_DATA / CELL_DATA）と時間変数候補（TimeValue / CSV列 等）をJSON確認
./zig-out/bin/p3 inspect results.zip --all-steps --time-var TimeValue --json
```

## 4. 多彩な静止画・内蔵アニメーション・高圧縮動画エクスポート

```bash
# 1) PNG（最高圧縮） / JPG（品質92） / ベクターSVG 静止画出力
./zig-out/bin/p3 export hello.vtk -o out/hello_best.png --png-level best --software
./zig-out/bin/p3 export wing.vtp  -o out/wing_q92.jpg   --jpg-quality 92 --software
./zig-out/bin/p3 export hello.vtk -o out/hello_vec.svg  --format svg --theme light --software

# 2) ffmpeg 不要！単一バイナリ内蔵アニメーション出力（APNG / GIF / CSS Animated SVG）
./zig-out/bin/p3 export results.zip -o out/anim.apng --mode timeseries --fps 15 --png-level fast --software
./zig-out/bin/p3 export results.zip -o out/anim.gif  --mode turntable  --frames 36 --fps 15 --software
./zig-out/bin/p3 export hello.vtk   -o out/spin.svg  --format animated-svg --mode turntable --frames 24 --fps 12 --software

# 3) ffmpeg 連携コーデック・CRF品質・速度プリセット指定動画出力
./zig-out/bin/p3 export results.zip -o out/h265_hq.mp4  --codec h265 --crf 18 --encoder-preset slow --software
./zig-out/bin/p3 export results.zip -o out/vp9_web.webm --codec vp9  --crf 24 --encoder-preset medium --software
./zig-out/bin/p3 export results.zip -o out/av1_compact.mkv --codec av1 --crf 28 --encoder-preset fast --software
```
