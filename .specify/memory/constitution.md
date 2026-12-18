# ZiVRA (VTK / CSV 大規模科学データ高速処理・3D ビューア＆CLI) Constitution

## Core Principles

### I. 単一言語＋GPU 構成による FFI 境界ゼロ設計（Zig ＋ Vulkan）
- ホスト側コードは **Zig** 単一言語で完結させ、I/O・圧縮解凍・メッシュ演算・Vulkan API 呼び出しのすべてを一貫して記述する（FFI 境界ゼロ）。
- 将来の外部 C ライブラリ連携（HDF5 / NetCDF 等）が必要な場合のみ `@cImport` を局所的に使用する。

### II. 明示的メモリ制御と SoA データ指向設計
- 隠れたヒープ確保を排除し、`ArenaAllocator` と `mmap` を基本とする。
- `.vtk` / `.vtu`（XML 内 Base64 ＋ Zlib/LZ4 ブロック圧縮）および巨大 CSV は、ポータブル SIMD（`@Vector`）による並列スキャン・解凍を行う。
- 頂点・属性データは `std.MultiArrayList`（SoA レイアウト）で保持し、Vulkan 頂点バッファへゼロコピーに近い形で直結させる。
- 非構造格子の複雑なグラフ参照は、別言語を持ち込まず **Generational Arena（配列インデックス＋世代番号）** で実装する。

### III. 形式検証・ファジング・Vulkan 検証ゲート（NON-NEGOTIABLE）
- **Quint（設計フェーズ）**: 大容量ファイルの非同期ストリーミング読み込み中にスライダー操作（断面位置・閾値変更）が連続発生した際の、メッシュ再構築キューのキャンセル・最新化同期制御をモデル検査する。
- **Zig 組み込みファジング（`std.testing.fuzz`）＋ Sanitizer**: ランダムに破損させた VTK / `.vtu` / CSV バイト列を大量投入するファジングを自律テストループに組み込み、カスタム SIMD パーサ・解凍器が不正入力で絶対にパニック・メモリ破壊しないことを保証する。
- **Vulkan 検証**: シェーダーは `spirv-val` で検証し、開発・テスト時は `VK_LAYER_KHRONOS_validation` を常時有効化する（GPU なし環境では `llvmpipe` でヘッドレス／ソフトウェア描画テストを行う）。

### IV. 0.2秒起動・CLI ファースト
- GUI ビューアと同じ高速パース／断面抽出コアを、即座にバッチ処理・形式変換できる CLI サブコマンドとしても提供する。

### V. Spec Kit 自律実装ループ
- `spec.md` → `quint` 検証 → Zig 実装 → `zig build test` / `std.testing.fuzz` / `spirv-val` のサイクルで自己修正を回す。

## Technical Stack & Constraints
- **Language & Graphics**: Zig (0.17+), Vulkan 1.4 (`llvmpipe` / hardware GPU)
- **Verification**: `quint`, `std.testing.fuzz`, `spirv-val`, `VK_LAYER_KHRONOS_validation`

### VI. クロスプラットフォーム第一級サポート（Windows / macOS / Linux）
- **Linux (x86_64/aarch64)・Windows (x86_64)・macOS (Apple Silicon/x86_64)** の 3 OS を第一級ターゲットとする。
- OS 依存処理（メモリマップ I/O、ウィンドウ・Vulkan サーフェス・ネイティブファイルダイアログ・D&D、macOS MoltenVK / `VK_KHR_portability_enumeration`）は薄い OS 抽象層に隔離し、パーサ・SIMD・SoA・断面演算・UI アトラス計算は 100% OS 非依存に保つ。
- ツールパス（`glslangValidator` / `spirv-val`）の OS 固定ハードコードを禁止し、3 OS 向けクロスビルド通過を完了ゲートとする。
