# Implementation Plan: P3 Modern Design System, Full VTK, Multi-Format Media Export & Cross-Platform Native Support (`003-cross-platform`)

**Branch**: `003-cross-platform` | **Date**: 2026-12-09 | **Spec**: [spec.md](file:///home/kitamura/projects/p3/specs/003-cross-platform/spec.md)

**Input**: Feature specification from [specs/003-cross-platform/spec.md](file:///home/kitamura/projects/p3/specs/003-cross-platform/spec.md)

## Summary

`001-mvp` および `002-viewer-studio` の単一バイナリ（Zig `0.17.1` + Vulkan `1.4` + `Gen Interface JP` 同梱）を基盤に、ユーザーとの実機レビューで合意した全20項目を以下の5本柱で統合設計する：

1. **モダン・デザインシステム＆即応触覚UI**: セマンティックデザイントークン（8pxグリッド、Surface/Text階層、1pxヘアライン、ソフトドロップシャドウ、ダーク/ライトテーマ）、`Default/Hover/Pressed/Active/Disabled` State Layer、純粋ベクターアイコン、モーダル1フレーム即閉鎖＆非ドラッグ時ホバー追従（Quint形式検証済み `ui_viewport.qnt` 準拠）、およびWSLg Windowsダウンロードショートカット。
2. **線分レンダリング・表現モード切替・表示設定カード**: `VK_PRIMITIVE_TOPOLOGY_LINE_LIST` パイプライン新設による `hello.vtk`（`POLYDATA` `LINES`）の完全可視化、`Auto / Surface / Wireframe / Points` 4表現モード切替、背景色プリセット・粒子サイズ・線幅リアルタイム変更。
3. **全主要VTKファミリー・`CELL_DATA`・複数スカラー・時間変数選択**: Legacy `.vtk`（ASCII & Big-Endian Binary の全5種: `POLYDATA`, `UNSTRUCTURED_GRID`, `STRUCTURED_POINTS`, `STRUCTURED_GRID`, `RECTILINEAR_GRID`）＋ XML VTK（`.vtu`, `.vtp`, `.vti`, `.vts`, `.vtr`, `.pvd`）、`POINT_DATA`/`CELL_DATA` 複数名前付きスカラー切替、および `TimeValue`/`timestep`/CSV任意列/連番インデックスの時間変数認識・切替。
4. **保存先指定＆全11形式メディア書き出し**: 保存先フォルダ選択・記憶・フルパス通知に加え、FFIゼロ純粋Zig内蔵エンコーダ8形式（`PNG` 圧縮4段階、`JPG` 品質 `1..100`、`PPM`、`SVG` 2Dベクター/ハイブリッド、`APNG`、`Animated GIF`、JS不要 CSS `@keyframes` `Animated SVG`、`連番PNG`）と `ffmpeg` パイプ連携3コンテナ×4コーデック（`MP4/WebM/MKV` × `H.264/H.265/VP9/AV1` + CRF品質 + 速度プリセット）。
5. **3 OS クロスプラットフォーム抽象層＆GUI自動・視覚テストゲート**: `src/platform/` による Linux / Windows / macOS 分離とハードコードパスを排除した `build.zig` 5ターゲットクロスビルド通過、および `zig build test` 内での合成ポインタイベント→ピクセル差分自動統合テスト＋PNGスクリーンショット視覚検査。

## Technical Context

**Language/Version**: Zig `0.17.1`（`@cImport` 不使用、OS境界のみ `src/platform/` 内の明示的 `extern` ABI 宣言）

**Primary Dependencies**: Vulkan `1.4`（ランタイム `std.DynLib` 動的ロード: Linux `libvulkan.so.1` / Windows `vulkan-1.dll` / macOS `libvulkan.1.dylib` or `libMoltenVK.dylib`）、GLSL 450（`PATH` または `-Dglslang` / `-Dspirv-val` で解決＋検証済みSPIR-Vフォールバック）、同梱 `Gen Interface JP` (SIL OFL 1.1)、任意外部連携 `ffmpeg`（不在時は純粋Zig内蔵 `APNG` / `GIF` / `Animated SVG` / `PNG Sequence` で単一バイナリ完結）

**Storage**: ローカルファイルシステム（OS抽象読み取り専用メモリマップ `src/platform/mmap.zig` + `ArenaAllocator` インメモリ展開、一時ファイルゼロ）

**Testing**:
- `quint run` & `quint verify` ([ui_viewport.qnt](file:///home/kitamura/projects/p3/specs/003-cross-platform/ui_viewport.qnt) & [playback.qnt](file:///home/kitamura/projects/p3/specs/002-viewer-studio/playback.qnt))
- `zig build test`（単体テスト + 合成GUIイベント→オフスクリーンピクセル差分統合テスト + 11フォーマット出力検証）
- `zig build test -Doptimize=ReleaseSafe --fuzz=5K`（Legacy ASCII/Binary VTK, XML VTK 5種, PVD, CSV, ZIP, TTF, MCP JSON-RPC）
- `spirv-val` + `VK_LAYER_KHRONOS_validation` (`validation_errors: 0`)
- 5ターゲットクロスビルド（`x86_64-linux`, `aarch64-linux`, `x86_64-windows`, `aarch64-macos`, `x86_64-macos`）
- オフスクリーンUIスクリーンショットPNG視覚検査（`read_file`）

**Target Platform**: Linux (`x86_64`, `aarch64` / WSLg `llvmpipe` 含む)、Windows (`x86_64`)、macOS (`aarch64`, `x86_64` via MoltenVK)

**Project Type**: Cross-Platform Desktop 3D Scientific Visualization Studio + High-Speed CLI + Built-in MCP Server (Single Self-Contained Binary `p3` / `p3.exe`)

**Performance Goals**: コールドスタート＆10万点CLI走査 `< 0.2s`、GUIホバー/モーダル閉鎖応答 `1 frame`（追加ドラッグ不要・遅延ゼロ）、60fpsインタラクティブ描画

**Constraints**: C/C++サードパーティライブラリ（libpng, libjpeg, giflib, FreeType, VTK C++, GTK/Qt 等）へのFFI依存ゼロ、`VK_LAYER_KHRONOS_validation` エラー `0` 件、GUI内のターミナル風パス手入力UIゼロ、`/usr/bin/...` 等のOS固定パスハードコードゼロ

**Scale/Scope**: 単一ポリライン（`hello.vtk` 22頂点）〜数百万要素・数千ステップの時系列構造/非構造格子データセット

## Constitution Check

*GATE: Passed before Phase 0 research and re-verified after Phase 1 design.*

| Principle | Gate Verification | Status |
|-----------|-------------------|--------|
| **I. 単一言語＋GPU構成による FFI 境界ゼロ設計（Zig + Vulkan）** | JPEG DCT/Huffman、APNG、GIF LZW/量子化、ベクター/CSSアニメSVG、Legacy Binary VTK、XML `.vtp/.vti/.vts/.vtr`、デザインシステムUIのすべてを純粋Zig＋Vulkan 1.4で実装し、外部C/C++ライブラリFFI追加はゼロ。 | PASS |
| **II. 明示的メモリ制御と SoA データ指向設計** | 複数スカラー配列（`POINT_DATA`/`CELL_DATA`）も連続 `[]f32` スライスで保持して8レーンSIMD縮約を適用。OS別メモリマップも `ArenaAllocator` と組み合わせてゼロコピー走査を維持。 | PASS |
| **III. 形式検証・ファジング・Vulkan 検証ゲート** | UI再描画一貫性と非同期ビューポート収束を統合した `specs/003-cross-platform/ui_viewport.qnt` を作成し、`quint run` (1,000 samples) および `quint verify` (Apalache 10 steps) で `[ok] No violation found` を確認済み。全拡張パーサに5,000回以上の `std.testing.fuzz`、全シェーダに `spirv-val`、全パイプライン（面・線・点・2D UI）に `VK_LAYER_KHRONOS_validation` 0エラーを課す。 | PASS |
| **IV. 0.2秒起動・CLI ファースト** | 動的ロード化とオンデマンド初期化により `< 0.2s` 起動を維持し、すべての新機能（表現切替・スカラー選択・時間変数選択・11形式書き出し）を `p3 inspect / view / export / mcp` から利用可能にする。 | PASS |
| **V. Spec Kit 自律実装ループ** | `spec.md` → `ui_viewport.qnt` 検証 → `research.md` / `data-model.md` / `contracts/` / `plan.md` → `tasks.md` の順で仕様を確定し、実装前にユーザー承認ゲートを置く。 | PASS |
| **VI. クロスプラットフォーム第一級サポート（Windows / macOS / Linux）** | OS依存処理を `src/platform/` に完全隔離し、`build.zig` から固定パスとLinux専用リンク指定を排除して 3 OS（5ターゲット）クロスビルド通過を完了ゲートに設定。 | PASS |

## Project Structure

### Documentation (this feature)

```text
specs/003-cross-platform/
├── spec.md                      # 全20項目統合 機能仕様書（US1〜US5, FR-001〜FR-017, SC-001〜SC-005）
├── checklists/
│   └── requirements.md          # 全20項目トレーサビリティ＆品質チェックリスト
├── ui_viewport.qnt              # UI即応再描画保証＋非同期マルチ属性収束の Quint 形式仕様（検証通過済み）
├── plan.md                      # 本実装計画書
├── research.md                  # Phase 0 技術設計判断（デザインシステム・線描画・全VTK・11形式出力・3OS抽象層・GUI自動試験）
├── data-model.md                # Phase 1 エンティティ・トークン・スキーマ定義
├── quickstart.md                # Phase 1 3OSビルド・全形式エクスポート・MCP連携クイックスタート
├── contracts/
│   └── cli-and-mcp.md           # Phase 1 CLI拡張オプション & MCP 9ツール JSON-RPC コントラクト
└── tasks.md                     # Phase 2 並列実装タスク分解
```

### Source Code (repository root)

```text
build.zig                        # 更新: PATH/オプションによるポータブルシェーダ検証 + 3OS動的ロード構成
.gitignore                       # 更新: p3_snapshot*.png, p3_export_frames/ 等のローカル出力除外

shaders/
├── mesh.vert                    # 拡張: gl_PointSize 粒子サイズ制御・線分/セルスカラー対応
├── mesh.frag                    # 拡張: 面ライティング / 線・粒子フラット高視認シェーディング切替
├── ui.vert                      # 拡張: ソフトシャドウ・ヘアライン境界・ベクターアイコン頂点属性対応
├── ui.frag                      # 拡張: SDF角丸＋1pxボーダー＋ドロップシャドウ＋State Layer合成
└── spv/                         # 新規: spirv-val 検証済みフォールバック SPIR-V キャッシュ（クロスビルド用）

src/
├── main.zig
├── root.zig                     # 更新: 新規モジュール＆全単体/ファズ/GUI統合テスト登録
├── platform/                    # 新規: Constitution Principle VI 薄いOS抽象層
│   ├── mmap.zig                 # POSIX mmap / Windows CreateFileMappingW+MapViewOfFile
│   ├── paths.zig                # ホーム/Downloads解決 + WSLg Windows Downloads 自動検出
│   ├── dialog.zig               # Linux/Windows/macOS ネイティブファイル・フォルダ選択 + 内蔵フォールバック連携
│   └── window.zig               # Linux XCB / Windows Win32 / macOS Cocoa+MoltenVK ウィンドウ・入力・D&D・Surface抽象
├── io/
│   ├── mmap_file.zig            # 更新: src/platform/mmap.zig 委譲へ薄層化
│   └── zip_source.zig           # 更新: .vtp/.vti/.vts/.vtr 自動抽出対象追加
├── data/
│   ├── soa_mesh.zig             # 拡張: extractRenderLines, ScalarFieldCatalog (POINT_DATA/CELL_DATA), 構造格子ヘルパ
│   ├── gen_arena.zig
│   └── dataset_sequence.zig     # 拡張: TimeAxisDescriptor（TimeValue / timestep / CSV列 / index 認識＆切替）
├── parse/
│   ├── simd_scan.zig
│   ├── csv_parser.zig           # 拡張: 数値列カタログ保持＆時間変数列選択サポート
│   ├── vtk_legacy.zig           # 拡張: ASCII + Big-Endian BINARY, 全5 DATASET 種別, FieldData TimeValue, CELL_DATA (+ fuzz)
│   ├── vtu_xml.zig              # 拡張: .vtu/.vtp/.vti/.vts/.vtr 全5 XML VTK グリッド種別 + CELL_DATA + TimeValue (+ fuzz)
│   └── pvd_parser.zig
├── mesh/
│   └── plane_slice.zig          # 拡張: アクティブスカラー（point/cell）を保持した断面抽出
├── sync/
│   ├── job_queue.zig
│   └── playback_controller.zig  # 拡張: ui_viewport.qnt 準拠（repr / scalar_id / time_axis_id エポック統合）
├── render/
│   ├── camera.zig
│   └── vk_context.zig           # 拡張: platform/window 経由3OS対応、LINE_LIST パイプライン、DisplayConfig、合成InputEvent注入テストAPI
├── ui/
│   ├── design_tokens.zig        # 新規: Dark/Light セマンティックトークン、8pxグリッド、State Layer定数
│   ├── vector_icons.zig         # 新規: 純粋ベクターUIアイコンプリミティブ生成器
│   ├── ttf_rasterizer.zig
│   ├── glyph_atlas.zig
│   └── studio_overlay.zig       # 拡張: State Layer全適用、即時モーダル閉鎖(×/外側)、表示設定カード、変数/時間セレクタ、保存先ピッカー＆完了パス通知
├── export/
│   ├── png_writer.zig           # 拡張: PNG圧縮レベル4段階 (store/fast/default/best)
│   ├── jpeg_writer.zig          # 新規: 純粋Zig ベースライン JPEG エンコーダ (quality 1..100)
│   ├── apng_writer.zig          # 新規: 純粋Zig APNG エンコーダ (acTL/fcTL/fdAT)
│   ├── gif_writer.zig           # 新規: 純粋Zig Animated GIF89a エンコーダ (256色量子化 + LZW + loop)
│   ├── svg_writer.zig           # 新規: 純粋Zig 2Dベクター/ハイブリッド SVG & JS不要 CSS @keyframes Animated SVG エンコーダ
│   └── video_exporter.zig       # 拡張: 全11形式統合ディスパッチ + ffmpeg MP4/WebM/MKV × H.264/H.265/VP9/AV1 × CRF/preset
├── mcp/
│   └── server.zig               # 拡張: p3_set_display / p3_set_time_variable 追加（計9ツール）+ 全フォーマット出力対応
└── cli/
    └── commands.zig             # 拡張: --repr, --scalar, --time-var, --theme, --bg, --point-size, --format, --codec, --crf 等
```

## Complexity Tracking

憲法違反（Constitution Check 違反）は `0` 件のため、例外正当化項目なし。
