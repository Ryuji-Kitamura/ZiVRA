# Quickstart & Verification Scenarios: `002-viewer-studio`

## 1. 初心者向け日本語GUIの起動（ファイル指定なし / ZIP直接指定）

```bash
# ウェルカム画面からドラッグ＆ドロップまたは「開く」ボタンで操作（GPUなしWSLg環境でも --software で動作）
./zig-out/bin/p3 view --software

# ZIPアーカイブを解凍せずそのまま時系列アニメーション表示
./zig-out/bin/p3 view simulation_results.zip --software
```

## 2. 高画質画像・動画エクスポート（CLI / ヘッドレス対応）

```bash
# フルHDカラーバー付きPNG静止画書き出し
./zig-out/bin/p3 export simulation_results.zip -o snapshot.png --width 1920 --height 1080 --preset isometric --slice-axis z --slice-pos 0.5 --software

# 時系列アニメーションMP4書き出し（ffmpegが無い環境では自動で連番PNGフォルダへフォールバック）
./zig-out/bin/p3 export simulation_results.zip -o movie.mp4 --mode timeseries --fps 20 --width 1280 --height 720 --software

# 単一メッシュの360度ターンテーブル動画書き出し
./zig-out/bin/p3 export wing.vtu -o turntable.mp4 --mode turntable --frames 90 --fps 30 --software
```

## 3. AIエージェント連携（MCPサーバー登録設定例）

MCP対応クライアントの設定ファイル（`mcp_config.json` 等）に以下を追加するだけでAI操作が有効になる：

```json
{
  "mcpServers": {
    "p3-viewer": {
      "command": "/home/kitamura/projects/p3/zig-out/bin/p3",
      "args": ["mcp", "--software"]
    }
  }
}
```
