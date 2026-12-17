# Quickstart & Verification Scenarios: `004-ux-and-layers`

## 1. 形式検証・シェーダ検証・ファジング・5ターゲットクロスビルド

```bash
# 1) Quint 形式仕様モデルのシミュレーション＆Apalache記号モデル検査
quint run --invariant=allInvariants --max-samples=1000 specs/004-ux-and-layers/layer_sync.qnt
quint verify --invariant=allInvariants --max-steps=10 specs/004-ux-and-layers/layer_sync.qnt

# 2) UI フラグメントシェーダ再コンパイル＆SPIR-V検証
glslangValidator -V shaders/ui.frag -o shaders/spv/ui.frag.spv
spirv-val shaders/spv/ui.frag.spv

# 3) 全ユニットテスト・GUI合成イベント統合テスト・Vulkan Validation (errors == 0)
zig build test --summary all

# 4) 3 OS / 5 ターゲット クロスビルド完了ゲート + Windows ReleaseFast 実機バイナリ出力
zig build -Dtarget=x86_64-linux
zig build -Dtarget=aarch64-linux
zig build -Dtarget=x86_64-windows
zig build -Dtarget=aarch64-macos
zig build -Dtarget=x86_64-macos
zig build -Dtarget=x86_64-windows -Doptimize=ReleaseFast
```

## 2. ダブルクリック起動・`.tar.gz`・連番複数ファイル・フォルダ直接起動

```bash
# 引数なし起動（Windows では p3.exe ダブルクリック相当）-> 直接 3D Studio GUI が開く
./zig-out/bin/p3

# .tar.gz アーカイブや単一 .vtk.gz、フォルダ丸ごと、または連番複数ファイルを直接渡して GUI 起動
./zig-out/bin/p3 /mnt/c/Users/kitamura/Downloads/rbc_vtk.tar.gz
./zig-out/bin/p3 ./sim_output_dir/
./zig-out/bin/p3 step_0001.vtk step_0002.vtk step_0003.vtk

# CLI inspect でも .tar.gz / .tgz / .vtk.gz を一時ファイルゼロで高速走査
./zig-out/bin/p3 inspect /mnt/c/Users/kitamura/Downloads/rbc_vtk.tar.gz --all-steps --json
```

## 3. 周囲 UI（HUD）の個別 ON/OFF 指定＆面法線シェーディング付きベクター SVG 書き出し

```bash
# カラーバーだけ残し、方位ギズモと情報・時刻テキストを消して PNG 書き出し
./zig-out/bin/p3 export carotid.vtk -o out/colorbar_only.png --no-gizmo --no-info --software

# 面法線ライティング陰影付きの立体ベクター SVG 出力（情報ラベルのみ OFF）
./zig-out/bin/p3 export carotid.vtk -o out/carotid_shaded.svg --format svg --svg-mode vector --no-info --software
```

## 4. お絵かきソフト風マルチレイヤー重ね合わせ表示＆同時再生エクスポート

```bash
# 静止血管壁 (carotid.vtk) と 時系列赤血球アーカイブ (rbc_vtk.tar.gz) を別レイヤーとして重ねて起動
./zig-out/bin/p3 view carotid.vtk --layer /mnt/c/Users/kitamura/Downloads/rbc_vtk.tar.gz --fps 60

# マルチレイヤー重ね合わせのまま時系列アニメーション（APNG / MP4）を一括書き出し
./zig-out/bin/p3 export carotid.vtk \
  --layer /mnt/c/Users/kitamura/Downloads/rbc_vtk.tar.gz \
  -o out/vessel_and_rbc.apng --mode timeseries --fps 30 --no-gizmo --software
```
