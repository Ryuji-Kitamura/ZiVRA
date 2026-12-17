# Implementation Plan: P3 MVP - 超高速 VTK / CSV パーサ CLI ＆ Vulkan 最小3Dプレビュー

**Branch**: `001-mvp` | **Date**: 2026-12-09 | **Spec**: [spec.md](./spec.md)

**Input**: Feature specification from `/specs/001-mvp/spec.md`

## Summary

Zig 単一言語＋Vulkan による「FFI 境界ゼロのモジュラーモノリス」として、数 GB の `.vtk` / `.vtu` / `.csv` を `mmap` ＋ポータブル SIMD（`@Vector`）で高速パースし、`std.MultiArrayList`（SoA）で保持するコアエンジンを構築する。
開発は **マイルストーン 1（爆速 CLI）→ マイルストーン 2（断面演算・圧縮・Quint 同期検証）→ マイルストーン 3（Vulkan 3D ビューア統合）** の 3 段階で進め、各マイルストーン単体で実用価値と自動検証ゲートを満たす状態を維持する。

## Technical Context

- **Language/Version**: Zig `0.17.1`
- **Graphics / Compute**: Vulkan `1.4`（開発・CI は `llvmpipe` + `VK_LAYER_KHRONOS_validation` + `spirv-val`）
- **Primary Dependencies**: Zig 標準ライブラリ中心（`std.MultiArrayList`, `std.heap.ArenaAllocator`, `@Vector`, `std.posix.mmap`, `std.compress`）＋ Vulkan C ヘッダ（`@cImport`）
- **Testing & Verification**: `zig build test`, `std.testing.fuzz`, AddressSanitizer, `quint`（0.35+）, `spirv-val`
- **Target Platform**: Linux x86_64（WSL2 含む）、将来的に macOS / Windows へ `zig cc` でクロスビルド
- **Project Type**: 単一バイナリ（CLI ＋ ネイティブ 3D ビューア）
- **Performance Goals**: 起動時間 `< 0.2s`、パース速度はディスク読み込み帯域に肉薄、3D 描画は実 GPU で `120fps` 目標
- **Constraints**: FFI 境界ゼロ（Zig 単一言語）、隠れたヒープ確保の禁止、破損ファイルでのパニック・メモリ破壊ゼロ

## Constitution Check

| 原則 | 適合状況 | 適用内容 |
| :--- | :---: | :--- |
| I. 単一言語＋GPU（FFI ゼロ） | ✅ | ホスト側すべてを Zig で実装、Vulkan のみ `@cImport` |
| II. 明示的メモリ制御と SoA | ✅ | `mmap` + `ArenaAllocator` + `@Vector` SIMD + `std.MultiArrayList` + Generational Arena |
| III. 形式検証・ファジングゲート | ✅ | `streaming.qnt`（Quint）+ `std.testing.fuzz` + `spirv-val` + Validation Layer |
| IV. 0.2秒起動・CLI ファースト | ✅ | マイルストーン 1 で CLI（`p3 inspect`）を最優先開通 |
| V. Spec Kit 自律ループ | ✅ | `spec.md` → `plan.md` → `tasks.md` → 検証器パス → コミット |

## Project Structure (Modular Monolith)

```text
p3/
├── build.zig                  # ビルド・単体テスト・ファジング・シェーダー検証統合
├── build.zig.zon              # パッケージ定義
├── specs/001-mvp/
│   ├── spec.md                # 機能仕様
│   ├── plan.md                # 本実装計画
│   ├── tasks.md               # 実行タスク一覧
│   └── streaming.qnt          # Quint 状態遷移モデル（非同期読込×スライダーキャンセル）
├── shaders/
│   ├── mesh.vert              # 頂点シェーダー
│   └── mesh.frag              # フラグメントシェーダー
└── src/
    ├── main.zig               # エントリポイント（CLI サブコマンド / ビューア起動振り分け）
    ├── io/
    │   └── mmap_file.zig      # mmap ベースのゼロコピー読み取り基盤
    ├── data/
    │   ├── soa_mesh.zig       # std.MultiArrayList ベースの SoA 頂点・属性コンテナ
    │   └── gen_arena.zig      # 非構造格子向け Generational Arena
    ├── parse/
    │   ├── simd_scan.zig      # @Vector による改行・区切り文字高速スキャン
    │   ├── csv_parser.zig     # 数値 CSV パーサ ＋ fuzz ターゲット
    │   ├── vtk_legacy.zig     # Legacy VTK (ASCII/Binary) パーサ ＋ fuzz ターゲット
    │   └── vtu_xml.zig        # XML .vtu (Base64 + Zlib/LZ4 並列解凍) パーサ
    ├── mesh/
    │   └── plane_slice.zig    # 平面断面スライス（Plane Slicing）演算
    ├── sync/
    │   └── job_queue.zig      # Quint モデル準拠の epoch ベース非同期キャンセル制御
    ├── cli/
    │   └── commands.zig       # inspect / slice / convert サブコマンド
    └── render/
        └── vk_context.zig     # Vulkan 1.4 初期化・ヘッドレス/ウィンドウ描画
```

## Milestones & Definition of Done

### Milestone 1：爆速パーサ ＆ CLI の開通（GUI なし）
- **ゴール**: `p3 inspect <file.csv|file.vtk>` が 0.2 秒以内の起動オーバーヘッドで動作し、頂点数・バウンディングボックス・処理時間を表示する。
- **完了条件**:
  - `zig build test` が全パス
  - CSV / Legacy VTK パーサに対して `std.testing.fuzz` でクラッシュ・メモリエラー 0 件

### Milestone 2：断面演算 ＆ 非同期制御・圧縮対応
- **ゴール**: `p3 slice <file> --axis z --pos 0.5` で断面抽出データを出力でき、`.vtu` 圧縮ファイルと非同期スライダーキャンセル制御が動作する。
- **完了条件**:
  - `specs/001-mvp/streaming.qnt` が `quint run` および `quint verify` で不変条件違反 0 件
  - `src/sync/job_queue.zig` の単体テストが Quint モデルの不変条件（No-Stale-Overwrite）と一致
  - `.vtu`（Base64 + Zlib）パースと平面スライスのテスト全パス

### Milestone 3：Vulkan 3D ビューア統合
- **ゴール**: SoA 頂点バッファを Vulkan へ直接転送し、`llvmpipe` 上でエラーゼロの最小 3D 描画（ヘッドレス出力およびウィンドウ表示）を完了する。
- **完了条件**:
  - 全シェーダーが `spirv-val` をパス
  - `VK_LAYER_KHRONOS_validation` 有効状態でバリデーションエラー 0 件
