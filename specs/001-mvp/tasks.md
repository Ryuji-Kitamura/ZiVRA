# Tasks: P3 MVP - 超高速 VTK / CSV パーサ CLI ＆ Vulkan 最小3Dプレビュー

**Input**: `/specs/001-mvp/plan.md`, `/specs/001-mvp/spec.md`

## Phase 0: 形式仕様ゲート（Formal Verification First）

- [x] **T000** [US2] `specs/001-mvp/streaming.qnt` を作成し、大容量ファイル非同期読込×スライダー連続操作時のキャンセル・最新化同期（No-Stale-Overwrite / Bounded-Queue）を Quint でモデル検査する

## Phase 1: Milestone 1 - 爆速パーサ ＆ CLI の開通 (Priority: P1)

- [x] **T001** [US1] Zig プロジェクト雛形（`build.zig`, `build.zig.zon`, `src/main.zig`）を構築し、`zig build test` が通ることを確認する
- [x] **T002** [P] [US1] `src/io/mmap_file.zig` に `mmap` 読み取りラッパー（空ファイル・存在しないファイル・権限エラーの安全ハンドリング含む）を実装する
- [x] **T003** [P] [US1] `src/data/soa_mesh.zig` に `std.MultiArrayList` ベースの SoA 頂点コンテナ（`x, y, z, scalar`）とバウンディングボックス集計を実装する
- [x] **T004** [US1] `src/parse/simd_scan.zig` に `@Vector` を用いた高速改行・区切り文字スキャナを実装し、スカラー版と結果一致テストを作成する
- [x] **T005** [US1] `src/parse/csv_parser.zig` に数値 CSV パーサと `std.testing.fuzz` ターゲットを実装する
- [x] **T006** [US1] `src/parse/vtk_legacy.zig` に Legacy VTK（ASCII `POINTS` / `POLYDATA` / `UNSTRUCTURED_GRID`）パーサと `std.testing.fuzz` ターゲットを実装する
- [x] **T007** [US1] `src/cli/commands.zig` に `p3 inspect <file>` サブコマンドを実装し、サンプル CSV/VTK での E2E 動作と起動・パース速度を検証する

## Phase 2: Milestone 2 - 断面演算 ＆ 非同期制御・圧縮対応 (Priority: P2)

- [x] **T008** [P] [US2] `src/data/gen_arena.zig` に Generational Arena（配列インデックス＋世代番号）を実装し、無効世代参照の検出テストを追加する
- [x] **T009** [P] [US2] `src/sync/job_queue.zig` に `streaming.qnt` と 1 対 1 対応する epoch ベース非同期キャンセル制御を実装し、マルチスレッド競合テストを通す
- [x] **T010** [US1] `src/mesh/plane_slice.zig` に平面断面スライス演算（`ax + by + cz + d = 0`）を実装し、`p3 slice` CLI サブコマンドへ接続する
- [x] **T011** [US1] `src/parse/vtk_legacy.zig` の Binary 形式および `src/parse/vtu_xml.zig`（Base64 + Zlib/LZ4 ブロック解凍）を実装し、破損データファジングを通す

## Phase 3: Milestone 3 - Vulkan 3D ビューア統合 (Priority: P2)

- [x] **T012** [P] [US2] `shaders/mesh.vert`, `shaders/mesh.frag` を作成し、`glslangValidator` ＋ `spirv-val` を `build.zig` のテストステップに組み込む
- [x] **T013** [US2] `src/render/vk_context.zig` に Vulkan 1.4 初期化（`VK_LAYER_KHRONOS_validation` 有効・`llvmpipe` フォールバック対応）とオフスクリーン単体テストを実装する
- [x] **T014** [US2] SoA 頂点バッファの GPU 転送、カメラ回転、断面スライダー連携（`job_queue.zig` 接続）を統合し、ビューア起動を確認する
