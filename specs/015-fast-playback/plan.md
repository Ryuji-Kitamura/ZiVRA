# Implementation Plan: 再生を速くする（`015-fast-playback`）

**Branch**: `015-fast-playback` | **Date**: 2026-12-19 | **Spec**: [spec.md](./spec.md)

**Input**: `specs/015-fast-playback/spec.md`。調べたことと方式判断は [research.md](./research.md)、型と状態遷移は [data-model.md](./data-model.md)、スレッド不変条件と後方互換契約は [contracts/internal-architecture.md](./contracts/internal-architecture.md)、検証手順は [quickstart.md](./quickstart.md)。

**Baseline**: 2026-12-19 の作業ツリー（分岐元 `699133e`、`014-rename-zivra` 完了後・試験 855 件）。

## Summary

大きな時系列データ（500MB・1,600 万点・1,500 万三角形級の legacy BINARY VTK）の読み込みと再生を高速化し、複数ステップのバイト上限つき LRU キャッシュを追加し、併せて F-004（画面スレッドの `loader.layers` への鍵なしアクセス）を完全に解消する。影響範囲が大きいため、1 つの feature 内で **段 1（計測・安全網・解析と局所処理の高速化）** と **段 2（スレッド・メモリ・LRU キャッシュ・GPU 転送・先読みの再構成）** の 2 段に分けて段階的に検証・統合する。

- **段 1**:
  - Zig 製の 500MB 基準データ生成＋工程別ベンチマーク（`zig build bench`、出力先 `tmp/bench015/`）を追加する。
  - 現行の要素単位パーサを参照実装としてテストに残し、乱数生成 BINARY `POLYDATA` との等価性テストを先に敷く。
  - `vtk_legacy.zig` に `POINTS`・全 3 頂点 `POLYGONS`（混在時の安全な先頭フォールバックつき）・1 成分 `SCALARS`（一時バッファ二重確保の解消と `POINT_DATA`/`CELL_DATA` 別 NaN 仕様維持）の BINARY 高速パスと、チャンク分割による並列解析（エラー時全スレッド `join` 保証）を追加する。
  - `SoaMesh.computeVertexNormalsWithTriangles` を追加し、三角形化の二重実行を無くす（法線はバイト単位で一致）。
- **段 2**:
  - 新規 Quint モデル `fast_playback.qnt` で「鍵外解析＋世代検証（`Layer.seq_gen`）＋LRU キャッシュ＋1 ステップ先読みキャンセル」の安全性を検証する（既存 8 モデルも無変更で維持）。
  - `SequenceBacking` / `StepInputHandle` でレイヤー削除・`reload` 中の入力バイト列寿命を保証したうえで、I/O・解凍・解析・ジオメトリ前処理・断面計算をすべて `StudioLoader.mutex` の外へ出し、画面スレッドの全 `loader.layers` アクセスを短いロックで保護して F-004 を一掃する。
  - 構築後完全不変の `SharedMesh` と非破壊 `ScalarProjection` により断面オフ時の `cloneSoaMesh`（約 402ms・約 511MB）を全廃し、高速棄却＋`std.mem.eql` 完全一致で静的セルの `SharedIndexBuffer` を使い回す。
  - 全レイヤー横断の複数ステップ `StepLruCache`（既定上限 `2.0 GiB`）と `MeshScratchPool` を導入し、Studio の GPU 転送は毎回の `vkDeviceWaitIdle` をやめて `in_flight_fence` 連動の退役/空きバッファ再利用に移す。最後に 1 ステップ先読みを試行・実測して既定値を確定する。

## Technical Context

**Language/Version**: Zig 0.17.1（憲章 I）

**Primary Dependencies**: Vulkan 1.4（動的ロード）、Zig 標準ライブラリのみ。新規の外部依存は一切追加しない（ベンチマークのデータ生成も Zig で記述）。

**Storage**: N/A（設定の永続化変更なし。読み込みスレッド数・LRU 上限・先読み切り替えは内部設定 `LoaderPerfConfig` のみで、GUI 環境設定は `019` の範囲）。ベンチマークの一時データは `.gitignore` 済みの `tmp/bench015/` に置く。

**Testing**: `zig build test`（lavapipe/llvmpipe、`VK_LAYER_KHRONOS_validation`）、`std.testing.fuzz`、`-Dsanitize-thread=true` 並行テスト、`zig build bench -Doptimize=ReleaseFast`、`quint`（新規 `fast_playback.qnt` ＋既存 8 モデル）、5 ターゲットのクロスビルド。

**Target Platform**: Linux（x86_64・aarch64）、Windows（x86_64）、macOS（Apple Silicon・x86_64）

**Project Type**: デスクトップ 3D ビューア＆CLI / MCP サーバー（単一実行ファイル `zvr`）

**Performance Goals**:
- 500MB 基準 BINARY `POLYDATA`（`ReleaseFast`・温キャッシュ・7 回中央値）で解析時間を変更前の **1/2 以下**（1 スレッド参考目標 360ms 以下、並列化でさらに短縮）。
- 断面オフ再生時の `cloneSoaMesh` 丸ごとコピー **0 回**。
- `StepLruCache` 上限（既定 `2.0 GiB`）に収まるデータの 2 周目ループ再生での再解析 **0 回**。
- 500MB ステップ解析中の画面スレッドの `StudioLoader.mutex` 最大待ち時間 **50ms 以下**（従来約 710ms）。
- 4.5GiB 環境で OOM を起こさずに 500MB×複数ステップの連続再生が回ること。

**Constraints**:
- シェーダー（`shaders/`）と描画画素、GUI の見た目・文言、CLI フラグ、MCP ツールのスキーマ・応答は一切変えない。
- 起動時間（憲章 IV の 0.2 秒）に影響する起動時スレッドプール生成や事前確保を行わない。
- CLI / MCP / 動画・画像書き出しの既存 `uploadSoaMesh` / `uploadSoaMeshToSlot` 経路および `McpServer` の `LayerStepCache` を壊さない。
- `scanTimeSources`（［時間の候補を探す］全ステップ走査）の高速化は `016`、GUI 環境設定への露出は `019`、GPU 頂点バッファメモリ種別見直しは実機確保後とし、本 feature では触らない。

**Scale/Scope**:
- 新規ファイル: `src/bench/playback_bench.zig`、`src/mesh/shared_mesh.zig`、`src/mesh/step_lru_cache.zig`、`specs/015-fast-playback/fast_playback.qnt`（計 4 ファイル）。
- 変更ファイル: `build.zig`、`src/parse/vtk_legacy.zig`、`src/data/soa_mesh.zig`、`src/mesh/root.zig`、`src/mesh/dataset_sequence.zig`、`src/mesh/layer_manager.zig`、`src/mesh/playback_controller.zig`（必要に応じた補助 API / doc のみ）、`src/render/vk_context.zig`、`src/studio/studio_host.zig`、`specs/backlog.md`（および確認後の `specs/current/spec.md`）。

## Constitution Check

*GATE: Phase 0 の前に確認し、Phase 1 設計完了後に再確認する。*

- **I（Zig 単一・FFI 境界ゼロ）**: **適合**。ベンチマークデータ生成・並列チャンクワーカー・参照カウント・LRU キャッシュ・Vulkan fence 管理まですべて Zig 単一言語で記述し、`@cImport` や外部スクリプト依存を追加しない。
- **II（明示的メモリ制御と SoA データ指向設計）**: **適合**。`SoaMesh` の `std.MultiArrayList` SoA スライスへ直接ビッグエンディアン変換して書き込み、構築後は `SharedMesh` としてゼロコピー共有する。LRU キャッシュと `MeshScratchPool` は明示的なバイト上限（既定 `2.0 GiB`）で管理する。
- **III（形式検証・ファジング・Vulkan 検証ゲート。NON-NEGOTIABLE）**: **適合**。
  - Quint: 鍵外解析・世代検証・LRU・先読みキャンセルを検査する `specs/015-fast-playback/fast_playback.qnt` を実装前に作成・検証し、既存 8 モデルも通す。
  - ファジング＋Sanitizer: `vtk_legacy.zig` の既存 `std.testing.fuzz` に加え、参照実装との乱数生成突合テストと `-Dsanitize-thread=true` 並行テストを組み込む。
  - Vulkan 検証: シェーダー不変。`uploadPreparedMeshToSlot` と退役バッファ再利用を含む全 Vulkan テストで `VK_LAYER_KHRONOS_validation` の `validation_errors == 0` を確認する。
- **IV（0.2 秒起動・CLI ファースト）**: **適合**。常駐スレッドプールを作らず、大データ解析時のみチャンクワーカーを起動する。`vtk_legacy.zig` の高速パスと `uploadSoaMeshToSlot` の二重三角形化解消は CLI・MCP にもそのまま効く。
- **V（Spec Kit 自律実装ループ）**: **適合**。`spec.md`（査読・Clarifications 反映済み）→ `plan.md` / `research.md` / `data-model.md` / `contracts/` / `quickstart.md` → `tasks.md` → `fast_playback.qnt` 検証 → 段 1・段 2 実装の順で回す。
- **VI（3 OS 第一級サポート）**: **適合**。OS 固有のスレッド API やメモリ API を直接呼ばず Zig `std.Thread` / `std.Io` / `std.atomic` のみを使う。5 ターゲットクロスビルド通過を段 1・段 2 それぞれの完了ゲートとする。

違反は無い（Complexity Tracking は空）。

**Phase 1 設計後の再確認（2026-12-19）**: `research.md`・`data-model.md`・`contracts/internal-architecture.md`・`quickstart.md` 作成後も、上記 6 原則すべてに適合していることを確認した。

### Quint モデルの設計（`specs/015-fast-playback/fast_playback.qnt`）

既存の `002/playback.qnt`・`005/layer_sync.qnt`・`012/reload.qnt` は経緯として書き換えず維持し、`015` で新しく導入する非同期構造を `fast_playback.qnt` でモデル検査する。

- **モデル化する状態**:
  - レイヤー存在フラグ、ファイルリスト世代 `seq_gen`、ステップ総数 `total`。
  - `PlaybackController`: `latest` (`epoch`, `step`), `active`, `rendered_epoch`, `pending`, `is_playing`。
  - `StepLruCache`: 容量上限（例: 2 エントリ）つきの `(seq_gen, step)` セット＋単一巨大ステップ（上限超過でキャッシュに残らないケース）フラグ。
  - `Studio worker`: `Idle` | `ParsingDemand(snap_gen, step)` | `ParsingPrefetch(base_epoch, snap_gen, next_step)`。
  - `GPU`: `gpu_key` (`valid`, `seq_gen`, `step`), `shown` (`valid`, `seq_gen`, `step`)。
- **遷移**:
  - `selectStep` / `playbackTick`、`reloadReplace`＋`reloadReset`（worker が `ParsingDemand` や `ParsingPrefetch` で鍵の外にいる最中にも発火可能！）、`removeAndReaddLayer`、`workerSnapshot`（鍵内：LRU ヒットなら即結果構築、ミスなら `ParsingDemand` へ）、`workerFinishParse`（鍵内：`seq_gen` 再検証して一致時のみ LRU 登録＆コミット、不一致なら破棄）、`workerAbortDemand`、`uiTakeResult`、`prefetchStart`、`prefetchFinish`（鍵内：`seq_gen` 一致時のみ LRU 登録、`pending` は絶対に触らない）、`prefetchAbort`。
- **検証する不変条件（`allInvariants`）**:
  1. `noStaleCacheInv`: キャッシュ内の全有効エントリの世代は現在のレイヤーの `seq_gen` と一致する（鍵外解析中に `reload` が起きても古い世代のエントリがキャッシュに混入しない）。
  2. `noStaleDisplayInv`: `reload` が完了して静止（または `takeRenderedResult` 反映）した画面 `shown` に古い `seq_gen` のデータが表示されない。
  3. `prefetchNonIntrusiveInv`: 先読み遷移によって `rendered_epoch` や `shown` や `latest.step` が変化することは一切ない。
  4. `exactConvergenceInv`: `is_playing == false` かつ `worker == Idle` かつ `pending` 空の静止状態で、`shown` は常に現在の `(seq_gen, latest.step)` に一致する。
  5. `stepBoundsInv`: どの時点でも `0 <= latest.step < total`。
- **到達確認（witness）**:
  - 鍵外解析中に `reload` が割り込み、`seq_gen` 不一致で解析結果がキャッシュに入れられず破棄される道。
  - 2 周目ループまたは先読み直後の `playbackTick` で `StepLruCache` にヒットし、鍵外解析を飛ばして即コミットされる道。
  - 先読み解析中に `selectStep` が来て先読みが中断される道。

## Project Structure

### Documentation (this feature)

```text
specs/015-fast-playback/
├── spec.md                              # 要件定義（査読・Clarifications 反映済み）
├── plan.md                              # この文書
├── research.md                          # Phase 0: 10 項目の技術判断と根拠
├── data-model.md                        # Phase 1: 型・LRU・共有メッシュ・状態遷移
├── quickstart.md                        # Phase 1: 段 1 / 段 2 の実行・検証手順
├── contracts/
│   └── internal-architecture.md         # Phase 1: スレッド所有権・ロック順序・後方互換契約
├── checklists/
│   └── requirements.md                  # 仕様品質チェックリスト
├── fast_playback.qnt                    # 段 2 着手時に作成・検証する Quint モデル
└── tasks.md                             # 次フェーズ（/speckit-tasks）で作成
```

### Source Code (repository root)

```text
build.zig                                # 変更: `bench` ステップ追加、`-Dsanitize-thread` オプション追加
src/
├── bench/
│   └── playback_bench.zig               # 新規: 500MB BINARY POLYDATA 生成（tmp/bench015/）と工程別 7 回中央値ベンチマーク
├── parse/
│   └── vtk_legacy.zig                   # 変更: POINTS/POLYGONS(全三角形)/SCALARS BINARY 高速パス、ParseOptions 並列チャンク解析、参照実装突合テスト
├── data/
│   └── soa_mesh.zig                     # 変更: computeVertexNormalsWithTriangles 追加（既存 computeVertexNormals は委譲）
├── mesh/
│   ├── root.zig                         # 変更: shared_mesh / step_lru_cache の公開
│   ├── shared_mesh.zig                  # 新規: SharedMesh、SharedIndexBuffer、ScalarProjection、静的セル完全一致比較
│   ├── step_lru_cache.zig               # 新規: StepLruCache（バイト上限・LRU 追い出し・巨大単一ステップ通過）、MeshScratchPool、LoaderPerfConfig
│   ├── dataset_sequence.zig             # 変更: SequenceBacking（参照カウント寿命保証）、StepInputHandle、ParseOptions 受け渡し
│   └── layer_manager.zig                # 変更: Layer.seq_gen 追加（replaceSeq で更新。既存 LayerStepCache は MCP 用に維持）
├── render/
│   └── vk_context.zig                   # 変更: uploadSoaMeshToSlot の二重三角形化解消、GpuBuffer.capacity と retired/free バッファプール、uploadPreparedMeshToSlot 追加
└── studio/
    └── studio_host.zig                  # 変更: 鍵外解析・世代検証・F-004 全箇所ロック保護・SharedMesh/StepLruCache 統合・1 ステップ先読み・並行テスト
specs/
├── current/spec.md                      # 確認: 外部仕様変更なしの確認（必要なら内部キャッシュの注記のみ）
└── backlog.md                           # 変更: 該当候補に 015 と実施日を追記
```

## 進め方（2 段構成・W0〜W5）

### 段 1: 計測・安全網・解析と局所処理の高速化（スレッド構造は変えない）
- **W0（ベースライン計測と参照実装テスト）**:
  - `src/bench/playback_bench.zig` と `build.zig` の `bench` ステップを作り、変更前の 500MB 基準データ内訳（解析・三角形化・法線・`cloneSoaMesh`）を測って記録する（013 記録 1.02 秒と試作 1.32 秒の差も確認）。
  - `vtk_legacy.zig` に参照実装と乱数生成 BINARY `POLYDATA` 突合テストを先に追加する。
- **W1（局所高速化と並列解析）**:
  - `soa_mesh.zig` の `computeVertexNormalsWithTriangles` と `vk_context.zig` の二重三角形化解消を入れる（バイト単位一致確認）。
  - `vtk_legacy.zig` の `POINTS`・`POLYGONS`・`SCALARS` BINARY 高速パスを入れ、続けて `ParseOptions` によるチャンク並列解析（エラー時全スレッド `join` テスト含む）を入れる。
  - 段 1 時点でのベンチマーク改善値、`zig build test`、ファジング、5 ターゲットクロスビルドを確認する（ここで段 1 として区切りコミット／PR 可能）。

### 段 2: スレッド・メモリ・LRU キャッシュ・GPU 転送・先読みの再構成
- **W2（形式検証と基礎部品）**:
  - `specs/015-fast-playback/fast_playback.qnt` を作成し、`quint run` / `quint verify`（および既存 8 モデル）を通す。
  - `build.zig` に `-Dsanitize-thread` を追加して TSan の動作範囲を確認する。
  - `shared_mesh.zig`（`SharedMesh`・`SharedIndexBuffer`・`ScalarProjection`・セル完全一致判定）と `step_lru_cache.zig`（`StepLruCache`・`MeshScratchPool`・`LoaderPerfConfig`）を作り、単体テストを固める。
- **W3（鍵外解析・入力寿命保証・F-004 完全解消）**:
  - `dataset_sequence.zig` に `SequenceBacking` / `StepInputHandle`、`layer_manager.zig` に `Layer.seq_gen` を入れる。
  - `studio_host.zig` の worker を Snapshot（鍵内）→ 解析/前処理/スライス（鍵外）→ Merge（鍵内：`seq_gen` 検証・`StepLruCache` 登録）に組み替え、同時に画面スレッドの全 `loader.layers` アクセスを `loader.mutex` で保護して F-004 を解消する。
  - ヘッドレス並行ストレステスト（TSan つき）と鍵待ち時間（≤ 50ms）を確認する。
- **W4（fence ベース GPU バッファ再利用と 1 ステップ先読み）**:
  - `vk_context.zig` に退役/空き `GpuBuffer` プールと `uploadPreparedMeshToSlot`（`vkDeviceWaitIdle` なし、`topology_id` 一致時の `index_buf` 転送省略）を入れ、`studio_host.zig` から接続する（`validation_errors == 0` を確認）。
  - 1 ステップ先読みを実装し、500MB データおよび LRU に収まる複数ステップデータで先読み ON/OFF の速度・メモリ使用量を実測して既定値を確定する。
- **W5（総合検証と文書更新）**:
  - `quickstart.md` の全項目（全テスト、ファジング、Quint 全 9 モデル、5 ターゲットクロスビルド、ベンチマーク最終値）を通し、`tasks.md`・`specs/backlog.md`・`specs/current/spec.md` を仕上げる。

## Complexity Tracking

なし（憲章違反なし）。
