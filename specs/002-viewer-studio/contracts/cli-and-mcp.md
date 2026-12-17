# Contracts: CLI & MCP Interfaces (`002-viewer-studio`)

## 1. CLI Contract (`p3`)

既存 `001-mvp` サブコマンド（`inspect`, `slice`, `convert`, `view`）の後方互換性を完全に維持しつつ、`.zip` / `.pvd` / 連番対応および `export`・`mcp` サブコマンドを追加する。

```text
p3 inspect <path-or-zip> [--step <N> | --all-steps] [--json]
p3 slice   <path-or-zip> --axis <x|y|z> --pos <float> -o <out.vtk|out.vtu|out.csv> [--step <N>]
p3 convert <path-or-zip> -o <out.vtk|out.vtu|out.csv> [--step <N>]
p3 view    [<path-or-zip>] [--width <W>] [--height <H>] [--fps <F>] [--headless] [--software] [--frames <N>]
p3 export  <path-or-zip> -o <out.png|out.ppm|out.mp4|out_dir/>
           [--mode <snapshot|timeseries|turntable|slice-sweep>]
           [--width <W>] [--height <H>] [--fps <F>] [--frames <N>]
           [--preset <isometric|front|top|side>] [--yaw <deg>] [--pitch <deg>] [--zoom <factor>]
           [--slice-axis <x|y|z>] [--slice-pos <0.0..1.0>] [--step <N>] [--no-hud] [--software]
p3 mcp     [--software]
```

- `p3 view` は引数なしで起動した場合もエラーにせず、「ファイルをここにドラッグ＆ドロップ、または［開く］をクリック」という初心者向けウェルカム画面（Gen Interface JP 描画）を即座に表示する。

---

## 2. MCP Server Contract (`p3 mcp`)

- **Transport**: `stdio`（標準入力から1行1メッセージの JSON-RPC 2.0 を読み取り、標準出力へ JSON-RPC 2.0 レスポンスを1行で出力。ログは一切 `stdout` に混入させず `stderr` のみに出力）。
- **Protocol Version**: `"2024-11-05"`（およびクライアント要求バージョンへの互換ネゴシエーション）。
- **Supported Methods**:
  - `initialize`
  - `notifications/initialized`
  - `ping`
  - `tools/list`
  - `tools/call`

### Exposed MCP Tools

1. **`p3_load_dataset`**
   - Input: `{ "path": string }`（単一ファイル、ディレクトリ、`.pvd`、`.zip` いずれも可）
   - Output JSON: `{ "source_kind": string, "total_steps": u32, "current_step": u32, "points": usize, "cells": usize, "bbox": { "min": [f32;3], "max": [f32;3] }, "scalar_range": { "min": f32, "max": f32 } }`
2. **`p3_inspect_dataset`**
   - Input: `{ "all_steps"?: bool, "step"?: u32 }`
   - Output JSON: 指定ステップまたは全ステップの点数・セル数・時刻・スカラー最小/最大・重心一覧（AIが異常ステップやピーク時刻を走査可能）
3. **`p3_set_camera`**
   - Input: `{ "preset"?: "isometric"|"front"|"top"|"side"|"fit", "yaw_deg"?: f32, "pitch_deg"?: f32, "zoom"?: f32, "target"?: [f32; 3] }`
   - Output JSON: 更新後のカメラパラメータ
4. **`p3_set_slice`**
   - Input: `{ "enabled": bool, "axis"?: "x"|"y"|"z", "normalized_pos"?: f32 }`
   - Output JSON: 更新後のスライス状態と切り出しポリゴン頂点数
5. **`p3_set_timestep`**
   - Input: `{ "step": u32 }`
   - Output JSON: 移動先ステップの時刻・ラベル・スカラー範囲
6. **`p3_render_snapshot`**
   - Input: `{ "width"?: u32, "height"?: u32, "save_path"?: string, "show_hud"?: bool }`
   - Output Content:
     - `{ "type": "image", "data": "<base64-encoded PNG>", "mimeType": "image/png" }`
     - `{ "type": "text", "text": "<JSON summary of current step, camera, slice, scalar range, and optional save_path>" }`
7. **`p3_export_media`**
   - Input: `{ "output_path": string, "mode": "snapshot"|"timeseries"|"turntable"|"slice-sweep", "width"?: u32, "height"?: u32, "fps"?: u32, "frames"?: u32 }`
   - Output JSON: `{ "output_path": string, "actual_format": "png"|"ppm"|"mp4"|"png_sequence", "frames_written": u32, "elapsed_ms": f64 }`
