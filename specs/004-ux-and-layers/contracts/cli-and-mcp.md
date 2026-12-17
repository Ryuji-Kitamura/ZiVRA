# Contracts: CLI & MCP Interfaces (`004-ux-and-layers`)

`001-mvp`、`002-viewer-studio`、`003-cross-platform` の全 CLI サブコマンドおよび既存 MCP 9 ツールの後方互換性を 100% 維持したうえで、引数なしダブルクリック GUI 起動、ファイル/フォルダ/複数連番パス直接起動、`.tar` / `.tar.gz` / `.tgz` / `.gz` 対応、周囲 UI（HUD）要素別エクスポートフラグ、およびマルチレイヤー制御を追加する。

---

## 1. CLI Contract (`p3` / `p3.exe`)

```text
# 1) ダブルクリック起動 / D&D 直接起動（新規）
p3                                         # 引数なし -> 直接 3D Studio GUI を起動
p3 <path-or-folder-or-archive> [path2...]  # サブコマンド省略パス指定 -> 連番または単一データとして GUI で直接開く
p3 --help | -h | help                      # CLI ヘルプを表示して終了 (exit 0)

# 2) 既存サブコマンド（すべて .tar / .tar.gz / .tgz / .vtk.gz / .vtu.gz / .csv.gz / フォルダ対応）
p3 inspect <path> [--step <N> | --all-steps] [--time-var <name|index>] [--json]

p3 slice   <path> --axis <x|y|z> --pos <float> -o <out.vtk|out.vtu|out.csv>
           [--step <N>] [--scalar <name|point:name|cell:name>]

p3 convert <path> -o <out.vtk|out.vtu|out.csv> [--step <N>]

p3 view    [<path>...] [--layer <overlay-path>...]
           [--width <W>] [--height <H>] [--fps <5..120>]
           [--repr <auto|surface|wireframe|points>]
           [--scalar <name|point:name|cell:name>]
           [--time-var <TimeValue|timestep|col_name|index>]
           [--theme <dark|light>] [--bg <theme|dark|light|black|white|#RRGGBB>]
           [--point-size <1..32>] [--line-width <1..8>]
           [--headless] [--software] [--frames <N>]

p3 export  <path> [--layer <overlay-path>...] -o <output-file-or-dir>
           [--format <png|jpg|ppm|svg|apng|gif|animated-svg|png-seq|mp4|webm|mkv>]
           [--mode <snapshot|timeseries|turntable|slice-sweep>]
           [--width <W>] [--height <H>] [--fps <1..120>] [--frames <N>]
           [--png-level <store|fast|default|best>]
           [--jpg-quality <1..100>]
           [--svg-mode <auto|vector|hybrid>] [--svg-max-primitives <N>]
           [--codec <h264|h265|vp9|av1>] [--crf <0..63>] [--encoder-preset <fast|medium|slow>]
           [--loop <0|N>]
           [--repr <auto|surface|wireframe|points>]
           [--scalar <name|point:name|cell:name>]
           [--time-var <TimeValue|timestep|col_name|index>]
           [--theme <dark|light>] [--bg <theme|dark|light|black|white|#RRGGBB>]
           [--point-size <1..32>] [--line-width <1..8>]
           [--preset <isometric|front|top|side>] [--yaw <deg>] [--pitch <deg>] [--zoom <factor>]
           [--slice-axis <x|y|z>] [--slice-pos <0.0..1.0>] [--step <N>]
           [--no-hud] [--no-colorbar] [--no-gizmo] [--no-info]
           [--software]

p3 mcp     [--software]
```

### CLI Behavior Rules
1. **対応入力ソース一覧**:
   - 単一ファイル: `.vtk`（Legacy ASCII/Binary 5種）、`.vtu`, `.vtp`, `.vti`, `.vts`, `.vtr`, `.pvd`, `.csv`
   - 単一 Gzip 圧縮ファイル: `.vtk.gz`, `.vtu.gz`, `.vtp.gz`, `.vti.gz`, `.vts.gz`, `.vtr.gz`, `.csv.gz`
   - アーカイブ（一時ファイルゼロ・インメモリ展開）: `.zip`, `.tar`, `.tar.gz`, `.tgz`
   - ディレクトリ（フォルダ丸ごと連番読込）および複数連番ファイルパス配列（自然順ソート結合）
2. **連番結合 vs レイヤー重ね合わせの明確な区別**:
   - 位置引数として複数のファイルパス（`p3 file_01.vtk file_02.vtk` または `p3 view file_01.vtk file_02.vtk`）を渡した場合は、**1つのレイヤー内の連番時系列データ（`openPaths`）** として読み込む。
   - `--layer <overlay-path>`（複数指定可）を渡した場合は、**別レイヤー（重ね合わせ表示）** として追加読み込みし、共通カメラ・共通タイムライン上で同時描画・同時書き出しを行う。
3. **周囲 UI（HUD）個別フラグの優先規則**:
   - 既定値は `{ colorbar = true, gizmo = true, info = true }`。
   - `--no-colorbar` はカラーバーのみ OFF、`--no-gizmo` は方位ギズモのみ OFF、`--no-info` は情報・時刻テキストのみ OFF にする。
   - `--no-hud` は3要素すべてを一括で OFF にする。

---

## 2. MCP Server Contract (`p3 mcp`)

既存の 9 ツールを後方互換拡張し、マルチレイヤー操作用の 2 ツール（`p3_add_layer` / `p3_configure_layer`）を加えた計 **11 ツール** を公開する。

### Extended Existing MCP Tools

1. **`p3_load_dataset`** *(extended input & archive support)*
   - Input: `{ "path"?: string, "paths"?: [string], "time_variable"?: string }`
     - `path` に `.tar` / `.tar.gz` / `.tgz` / `.vtk.gz` / フォルダを指定可能。`paths` 配列指定時は `DatasetSequence.openPaths` で連番時系列としてベースレイヤー（レイヤー0）に読み込む。
2. **`p3_render_snapshot`** *(extended HUD options)*
   - Input:
     ```json
     {
       "width"?: u32,
       "height"?: u32,
       "save_path"?: string,
       "format"?: "png" | "jpg" | "svg",
       "png_compression"?: "store" | "fast" | "default" | "best",
       "jpg_quality"?: u8,
       "show_hud"?: bool,
       "show_colorbar"?: bool,
       "show_gizmo"?: bool,
       "show_info"?: bool
     }
     ```
   - `show_hud: false` は全 HUD を OFF にし、個別指定（`show_colorbar`, `show_gizmo`, `show_info`）がある場合はそれぞれの要素を個別 ON/OFF する。
3. **`p3_export_media`** *(extended HUD options)*
   - Input: 既存パラメータ + `"show_colorbar"?: bool`, `"show_gizmo"?: bool`, `"show_info"?: bool`（ラスタ画像・動画・ベクター/ハイブリッド SVG すべてに反映）。

### New Multi-Layer MCP Tools

10. **`p3_add_layer`** *(NEW)*
    - Description: 既存のレイヤーを保持したまま、新しいデータセット（単一 VTK / フォルダ / `.zip` / `.tar.gz` / 複数連番パス）を別レイヤーとして重ね合わせ追加する。
    - Input:
      ```json
      {
        "path"?: string,
        "paths"?: [string],
        "name"?: string,
        "representation"?: "auto" | "surface" | "wireframe" | "points",
        "scalar"?: string,
        "visible"?: bool
      }
      ```
    - Output JSON:
      ```json
      {
        "layer_id": u32,
        "name": string,
        "step_count": u32,
        "global_total_steps": u32,
        "layers": [
          { "layer_id": u32, "name": string, "visible": bool, "representation": string, "step_count": u32, "active": bool }
        ]
      }
      ```

11. **`p3_configure_layer`** *(NEW)*
    - Description: 指定レイヤーの表示 ON/OFF（目アイコン相当）、表現モード、色付けスカラー変数、アクティブ対象切替、またはレイヤー削除を実行する（引数省略時は現在の全レイヤー一覧を返す）。
    - Input:
      ```json
      {
        "layer_id": u32,
        "action"?: "update" | "remove" | "set_active",
        "visible"?: bool,
        "representation"?: "auto" | "surface" | "wireframe" | "points",
        "scalar"?: string
      }
      ```
    - Output JSON: 更新後の `global_total_steps`, `global_step`, および全 `layers` 状態配列。
