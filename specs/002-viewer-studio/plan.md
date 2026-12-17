# Implementation Plan: P3 Viewer Studio & Automation (`002-viewer-studio`)

**Branch**: `002-viewer-studio` | **Date**: 2026-12-09 | **Spec**: [spec.md](file:///home/kitamura/projects/p3/specs/002-viewer-studio/spec.md)

**Input**: Feature specification from [specs/002-viewer-studio/spec.md](file:///home/kitamura/projects/p3/specs/002-viewer-studio/spec.md)

## Summary

`001-mvp` で構築した単一バイナリ高速パーサー・断面計算・Vulkan 1.4 描画基盤の上に、以下8項目を統合した `002-viewer-studio` を構築する：

1. **非ParaView・非ターミナル風モダン日本語GUI**: パス/コマンド手入力を一切廃し、ドラッグ＆ドロップ・ファイル選択ボタン・角丸グラスカードUIで構成。
2. **`Gen Interface JP` フォント同梱と動的テクスチャアトラス描画**: SIL OFL 1.1 ライセンス準拠で `@embedFile` 同梱し、純粋Zig TTFラスタライザ＋オンデマンド `R8_UNORM` アトラスで `< 0.2s` 起動と鮮明な日本語・等幅数値描画を両立。
3. **直感的3D操作・ライティング・方位ギズモ・カラーバー**: マウスオービット/パン/ズーム、視点プリセット、法線シェーディング、XYZギズモ、物理量カラーバー凡例。
4. **時系列アニメーション再生**: 連番ファイル・`.pvd`・`.zip` を統一した `DatasetSequence` と、Quint形式検証済み (`playback.qnt`) の非同期キャンセル付き再生タイムライン。
5. **一時ファイルなしの `.zip` 直接読み込み**: `mmap` + `std.zip` + `std.compress.flate` によるゼロ一時ファイル展開、自然順ソート、ZIPボム/CRC32防御＋ファジング検証。
6. **Vulkan 画像・動画エクスポート**: 純粋Zig PNG/PPMエンコーダと `ffmpeg` パイプ（または連番PNG自動フォールバック）による静止画・時系列・ターンテーブル・断面スイープ書き出し（GUI / CLI両対応）。
7. **AI操作連携 (`p3 mcp`)**: 標準入出力 JSON-RPC 2.0 MCPサーバーを単一バイナリに内蔵し、AIエージェントからのデータ走査・カメラ/断面/ステップ操作・PNGスナップショット取得・動画出力を提供。
8. **XCB スワップチェーン同期修正**: スワップチェーンイメージ毎の `render_finished` セマフォ配列化により `VUID-vkQueueSubmit-pSignalSemaphores-00067` を解消し、GUI/ヘッドレス双方で `validation_errors: 0` を達成。

## Technical Context

**Language/Version**: Zig `0.17.1` (`@cImport` 不使用、明示的 `C_Bindings` ABI 定義)

**Primary Dependencies**: Vulkan `1.4` (`libvulkan.so.1`, `libxcb.so.1` 動的ロード)、GLSL 450 (`glslangValidator`, `spirv-val`)、`Gen Interface JP` (SIL OFL 1.1 同梱フォント)、任意外部プロセス連携 (`ffmpeg` 動画エンコード時 / `zenity` OSファイルダイアログ時、不在時は純粋Zig内蔵フォールバック)

**Storage**: ローカルファイルシステム (`mmap` 読み取り専用マッピング + インメモリ `ArenaAllocator` 展開、一時ファイル生成ゼロ)

**Testing**: `quint run` & `quint verify` (`specs/002-viewer-studio/playback.qnt`), `zig build test`, `zig build test --fuzz=5K -Doptimize=ReleaseSafe`, `spirv-val`, `VK_LAYER_KHRONOS_validation` (`llvmpipe` オフスクリーン & XCB GUI)

**Target Platform**: Linux x86_64 (ネイティブGPU環境、WSLg `llvmpipe` ソフトウェア描画環境、およびディスプレイなしヘッドレスCI環境)

**Project Type**: CLI & Desktop 3D Visualization App + Built-in MCP Server (Single Static/Self-Contained Binary `p3`)

**Performance Goals**: コールドスタート & 10万点CLI走査 `< 0.2s`、GUI操作 `60 fps`（タイムラインシーク中もUIメインスレッド無停止）

**Constraints**: C/C++ GUI/フォント/画像ライブラリへのFFI依存ゼロ、`VK_LAYER_KHRONOS_validation` エラー `0` 件、GUI内のターミナル風テキスト手入力UIゼロ

**Scale/Scope**: 単一メッシュ〜数千ステップの時系列ZIPアーカイブ（各ステップ数十万〜数百万要素規模）

## Constitution Check

*GATE: Passed before Phase 0 research and re-verified after Phase 1 design.*

| Principle | Gate Verification | Status |
|-----------|-------------------|--------|
| **I. Single-Binary Native Simplicity (Zig + Vulkan, FFI-Zero)** | TTFラスタライズ、PNG出力、ZIP展開、PVD XML解析、2D UI描画、MCP JSON-RPC すべて純粋Zig＋Vulkan 1.4で実装し、C/C++サードパーティFFI追加はゼロ。 | PASS |
| **II. Explicit Memory & Data-Oriented Architecture** | `.zip` は `MappedFile` (`mmap`) でマップし、対象ステップ展開はステップ単位の `ArenaAllocator` で一括解放。メッシュは `SoaMesh` (`MultiArrayList`)、動的リソースは `GenArena` で管理。 | PASS |
| **III. Verification-Driven Quality Gates** | 時系列＋スライス協調モデル `specs/002-viewer-studio/playback.qnt` を `quint run` (1,000 samples) & `quint verify` (Apalache 10 steps) で検証済み (`No violation found`)。新規パーサー群（ZIP, PVD, TTF, MCP JSON）に `std.testing.fuzz` を課し、全シェーダに `spirv-val`、全描画パスに `VK_LAYER_KHRONOS_validation` エラー `0` を義務化。 | PASS |
| **IV. Instant Startup (`< 0.2s`) & CLI-First Ergonomics** | 同梱フォントはオンデマンドグリフラスタライズにより初期コストほぼゼロ。`p3 mcp` も描画要求まで Vulkan 初期化を遅延。`p3 export` / `p3 inspect <.zip>` でヘッドレス自動化をファーストクラス維持。 | PASS |
| **V. Spec-Driven Autonomous Execution** | `spec.md` → `playback.qnt` / `plan.md` / `research.md` / `data-model.md` / `contracts/` → `tasks.md` の順序を厳守し、各タスクに検証コマンド付き DoD を定義。 | PASS |

## Project Structure

### Documentation (this feature)

```text
specs/002-viewer-studio/
├── spec.md                      # 機能仕様書（P1〜P4 ユーザーストーリー & 要件）
├── checklists/
│   └── requirements.md          # 仕様品質検証チェックリスト
├── playback.qnt                 # 時系列再生＋断面スライス非同期協調の Quint 形式仕様
├── plan.md                      # 本実装計画書
├── research.md                  # Phase 0 技術選定・設計判断
├── data-model.md                # Phase 1 エンティティ・制約定義
├── quickstart.md                # Phase 1 実行・MCP連携クイックスタート
├── contracts/
│   └── cli-and-mcp.md           # Phase 1 CLI & MCP JSON-RPC コントラクト定義
└── tasks.md                     # Phase 2 タスク分解（/speckit.tasks 出力）
```

### Source Code (repository root)

```text
assets/
└── fonts/
    └── gen-interface-jp/
        ├── GenInterfaceJP-Medium.ttf   # @embedFile 同梱日本語UIフォント
        └── OFL.txt                     # SIL Open Font License 1.1 ライセンス全文

shaders/
├── mesh.vert                    # 3Dメッシュ頂点シェーダ（法線・スカラー値出力へ拡張）
├── mesh.frag                    # 3Dメッシュフラグメントシェーダ（半球+ディレクショナル陰影・カラーマップ）
├── ui.vert                      # 2DモダンカードUI / カラーバー / ギズモ / グリフ描画頂点シェーダ
└── ui.frag                      # 角丸SDFカード・アンチエイリアスグリフアトラス描画フラグメントシェーダ

src/
├── main.zig                     # エントリポイント
├── root.zig                     # モジュール公開・全単体/ファズテスト集約ルート
├── io/
│   ├── mmap_file.zig            # 既存: 読み取り専用 mmap ラッパ
│   └── zip_source.zig           # 新規: 一時ファイル不要のインメモリ ZIP 走査・自然順抽出・ボム防御
├── data/
│   ├── soa_mesh.zig             # 拡張: 頂点/面法線自動計算サポート
│   ├── gen_arena.zig            # 既存: 世代付きハンドルアリーナ
│   └── dataset_sequence.zig     # 新規: 単一 / 連番 / .pvd / .zip 統合タイムステップ系列モデル
├── parse/
│   ├── simd_scan.zig            # 既存: SIMD バイトスキャナ
│   ├── csv_parser.zig           # 既存: CSV パーサー
│   ├── vtk_legacy.zig           # 既存: Legacy VTK パーサー
│   ├── vtu_xml.zig              # 既存: VTU XML / LZ4 パーサー
│   └── pvd_parser.zig           # 新規: ParaView .pvd 時系列コレクションパーサー (+ fuzz)
├── mesh/
│   └── plane_slice.zig          # 既存: 平面スライサー
├── sync/
│   ├── job_queue.zig            # 既存: エポックベース非同期キャンセルキュー
│   └── playback_controller.zig  # 新規: playback.qnt 準拠の時系列再生＋スライス統合コントローラ
├── render/
│   ├── camera.zig               # 新規: オービット/パン/ズーム・視点プリセット・自動フィット計算
│   └── vk_context.zig           # 拡張: スワップチェーン別セマフォ修正、XDND/マウス入力、2D UIパス統合、RGBAリードバック
├── ui/
│   ├── ttf_rasterizer.zig       # 新規: 純粋Zig TrueType グリフアウトラインラスタライザ (+ fuzz)
│   ├── glyph_atlas.zig          # 新規: オンデマンド Vulkan R8_UNORM 動的グリフアトラス（日本語＋等幅数値）
│   └── studio_overlay.zig       # 新規: 非ParaView/非ターミナル風モダンUI（ツールバー・断面カード・タイムライン・カラーバー・XYZギズモ・クリック式ファイルピッカー）
├── export/
│   ├── png_writer.zig           # 新規: 純粋Zig 可逆 PNG / PPM エンコーダ
│   └── video_exporter.zig       # 新規: 静止画 & 動画 (timeseries / turntable / slice-sweep, ffmpeg パイプ + 連番PNGフォールバック)
├── mcp/
│   └── server.zig               # 新規: stdio JSON-RPC 2.0 MCP サーバー (+ fuzz)
└── cli/
    └── commands.zig             # 拡張: ZIP対応、export サブコマンド、mcp サブコマンド、引数なしウェルカムGUI起動
```

## Complexity Tracking

憲法違反（Constitution Check 違反）は 0 件のため、例外正当化項目なし。
