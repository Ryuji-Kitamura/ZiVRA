# Contracts: CLI & MCP Interfaces (`003-cross-platform`)

`001-mvp` および `002-viewer-studio` のすべての CLI サブコマンド・MCP ツールの後方互換性を 100% 維持したうえで、全主要 VTK 形式、表現モード・表示設定、複数スカラー（`POINT_DATA` / `CELL_DATA`）、時間変数選択、および全 11 フォーマット対応のメディア書き出し設定を追加する。

---

## 1. CLI Contract (`p3`)

```text
p3 inspect <path-or-zip> [--step <N> | --all-steps] [--time-var <name|index>] [--json]

p3 slice   <path-or-zip> --axis <x|y|z> --pos <float> -o <out.vtk|out.vtu|out.csv>
           [--step <N>] [--scalar <name|point:name|cell:name>]

p3 convert <path-or-zip> -o <out.vtk|out.vtu|out.csv> [--step <N>]

p3 view    [<path-or-zip>] [--width <W>] [--height <H>] [--fps <F>]
           [--repr <auto|surface|wireframe|points>]
           [--scalar <name|point:name|cell:name>]
           [--time-var <TimeValue|timestep|col_name|index>]
           [--theme <dark|light>] [--bg <theme|dark|light|black|white|#RRGGBB>]
           [--point-size <1..32>] [--line-width <1..8>]
           [--headless] [--software] [--frames <N>]

p3 export  <path-or-zip> -o <output-file-or-dir>
           [--format <png|jpg|ppm|svg|apng|gif|animated-svg|png-seq|mp4|webm|mkv>]
           [--mode <snapshot|timeseries|turntable|slice-sweep>]
           [--width <W>] [--height <H>] [--fps <F>] [--frames <N>]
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
           [--slice-axis <x|y|z>] [--slice-pos <0.0..1.0>] [--step <N>] [--no-hud] [--software]

p3 mcp     [--software]
```

### CLI Behavior Rules
1. **対応入力フォーマット**:
   - Legacy `.vtk`（ASCII / Big-Endian Binary）: `POLYDATA`, `UNSTRUCTURED_GRID`, `STRUCTURED_POINTS`, `STRUCTURED_GRID`, `RECTILINEAR_GRID`
   - XML VTK: `.vtu`, `.vtp`, `.vti`, `.vts`, `.vtr`, `.pvd`
   - Tabular / Archive: `.csv`, `.zip`（上記すべてのフォーマットをインメモリ直接展開）
2. **フォーマット自動推論**:
   - `--format` 省略時は `-o` の拡張子（`.png`, `.jpg`/`.jpeg`, `.ppm`, `.svg`, `.apng`, `.gif`, `.mp4`, `.webm`, `.mkv`、またはディレクトリ名なら `png-seq`）から自動判定する。`.svg` で `--mode` が `timeseries` / `turntable` / `slice-sweep` の場合は自動的に `animated-svg` として出力する。
3. **`p3 inspect --json` 拡張出力フィールド**:
   - 既存フィールドに加え、`dataset_format`、`scalar_fields: [{ "name": string, "domain": "point"|"cell", "min": f32, "max": f32 }]`、`active_scalar`、`time_variable: { "active": string, "available": [string] }`、`topology_summary: { "triangles": usize, "lines": usize, "points": usize }` を出力する。

---

## 2. MCP Server Contract (`p3 mcp`)

既存の 7 ツールを後方互換拡張するとともに、表示設定・変数切替ツールを追加して計 **9 ツール** とする。

### Updated & New MCP Tools

1. **`p3_load_dataset`** *(extended output)*
   - Input: `{ "path": string, "time_variable"?: string }`
   - Output JSON: 既存フィールド + `"dataset_format"`, `"scalar_fields": [{ "id": "point:temp", "name": "temp", "domain": "point"|"cell", "min": f32, "max": f32 }]`, `"active_scalar": string|null`, `"time_variable": { "active": string, "available": [string] }`, `"recommended_repr": "surface"|"wireframe"|"points"`
2. **`p3_inspect_dataset`** *(extended)*
   - Input: `{ "all_steps"?: bool, "step"?: u32 }`
   - Output JSON: ステップ毎の時刻値（現在選択中の `time_variable` に基づく）、全スカラー変数の min/max、セル構成（面/線/点）統計
3. **`p3_set_camera`** *(unchanged)*
   - Input: `{ "preset"?: "isometric"|"front"|"top"|"side"|"fit", "yaw_deg"?: f32, "pitch_deg"?: f32, "zoom"?: f32, "target"?: [f32; 3] }`
4. **`p3_set_slice`** *(unchanged)*
   - Input: `{ "enabled": bool, "axis"?: "x"|"y"|"z", "normalized_pos"?: f32 }`
5. **`p3_set_timestep`** *(unchanged)*
   - Input: `{ "step": u32 }`
6. **`p3_set_display`** *(NEW)*
   - Input:
     ```json
     {
       "representation"?: "auto" | "surface" | "wireframe" | "points",
       "scalar"?: string,
       "theme"?: "dark" | "light",
       "background"?: "theme" | "dark" | "light" | "black" | "white" | string,
       "point_size"?: f32,
       "line_width"?: f32
     }
     ```
   - Output JSON: 更新後の `DisplayConfig` とアクティブスカラー範囲
7. **`p3_set_time_variable`** *(NEW)*
   - Input: `{ "time_variable": string }`（例: `"TimeValue"`, `"timestep"`, `"t"`, `"sequence_index"`）
   - Output JSON: `{ "active_time_variable": string, "total_steps": u32, "time_range": { "start": f64, "end": f64 } }`
8. **`p3_render_snapshot`** *(extended)*
   - Input: `{ "width"?: u32, "height"?: u32, "save_path"?: string, "format"?: "png"|"jpg"|"svg", "png_compression"?: "store"|"fast"|"default"|"best", "jpg_quality"?: u8, "show_hud"?: bool }`
   - Output Content: Base64画像ブロック (`image/png`, `image/jpeg`, または `image/svg+xml`) ＋ 現在の表示モード・変数・保存フルパスを含むJSONサマリテキスト
9. **`p3_export_media`** *(extended)*
   - Input:
     ```json
     {
       "output_path": string,
       "format"?: "png"|"jpg"|"ppm"|"svg"|"apng"|"gif"|"animated_svg"|"png_sequence"|"mp4"|"webm"|"mkv",
       "mode"?: "snapshot"|"timeseries"|"turntable"|"slice-sweep",
       "width"?: u32,
       "height"?: u32,
       "fps"?: u32,
       "frames"?: u32,
       "png_compression"?: "store"|"fast"|"default"|"best",
       "jpg_quality"?: u8,
       "svg_mode"?: "auto"|"vector"|"hybrid",
       "codec"?: "h264"|"h265"|"vp9"|"av1",
       "crf"?: u8,
       "encoder_preset"?: "fast"|"medium"|"slow",
       "loop"?: u16,
       "show_hud"?: bool
     }
     ```
   - Output JSON: `{ "saved_full_path": string, "actual_format": string, "codec"?: string, "frames_written": u32, "bytes_written": u64, "elapsed_ms": f64 }`
