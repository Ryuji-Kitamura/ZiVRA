# Feature Specification: P3 MVP - 超高速 VTK / CSV パーサ CLI ＆ Vulkan 最小3Dプレビュー

**Feature Branch**: `001-mvp`
**Created**: 2026-12-09
**Status**: Draft

## Overview
Zig 単一言語＋Vulkan 構成で、数 GB の `.vtk`（Legacy ASCII/Binary）および数値 `.csv` を `mmap` ＋ SIMD（`@Vector`）で高速パースし、CLI でサマリー・断面抽出データを即座に出力するとともに、Vulkan 最小 3D ビューアでメッシュ／点群を表示する MVP。

## User Scenarios & Testing

### User Story 1 - 超高速パース ＆ 統計・断面抽出 CLI (Priority: P1)
ユーザーが CLI で `.vtk` または `.csv` ファイルを指定すると、0.2 秒以内の起動オーバーヘッドでファイルをパースし、頂点数・セル数・バウンディングボックス・指定座標での平面断面（Plane Slice）結果を出力する。

**Acceptance Scenarios**:
1. **Given** 有効な `.vtk` または `.csv` ファイルがある, **When** `p3 inspect <file>` を実行する, **Then** `std.MultiArrayList`（SoA）にパースされ、メタデータと統計値が高速に出力される。
2. **Given** 不正または途中で切れた破損ファイルが渡された, **When** パーサを実行する, **Then** パニックやメモリ破壊を起こさず、明確なエラーを返して安全終了する。

### User Story 2 - Vulkan 最小 3D ビューアとリアルタイム断面スライス (Priority: P2)
パース済み SoA バッファを Vulkan 頂点バッファへ転送し、ウィンドウ上でカメラ回転・スライダーによる断面位置変更が即座に反映される（GPU なし環境では `llvmpipe` 上で動作検証可能）。

## Formal Verification & Quality Gates
- **Quint (`specs/001-mvp/streaming.qnt`)**: 非同期ストリーミング読込中にスライダー操作（断面位置変更）が連続発生した際の、メッシュ再構築キューのキャンセル・最新化同期をモデル検査する。
- **Zig Fuzzing (`std.testing.fuzz`) ＋ Sanitizer**: ランダム破損させた VTK / CSV バイト列に対する連続ファジングを実行し、クラッシュ・境界外アクセスゼロを確認する。
- **Vulkan Validation**: `spirv-val` および `VK_LAYER_KHRONOS_validation` エラーゼロを確認する。
