# Tasks: 再生を速くする（`015-fast-playback`）

**Input**: `specs/015-fast-playback/` の [spec.md](./spec.md)・[plan.md](./plan.md)・[research.md](./research.md)・[data-model.md](./data-model.md)・[contracts/internal-architecture.md](./contracts/internal-architecture.md)・[quickstart.md](./quickstart.md)

**Prerequisites**: `plan.md`・`spec.md`（査読・Clarifications 反映済み）。

**Tests**: 要る。段 1 の高速パスは参照実装との乱数突合テストを先に書き、段 2 の非同期変更は `fast_playback.qnt` の検証と `-Dsanitize-thread=true` 並行テストを先に固めてから統合する（憲章 III・V）。

## 書き方

- 形式: `- [ ] T001 [P] [US1] 説明（ファイルのパス）。根拠: FR・SC / data-model`。`[P]` は他と競合せず並べて進めてよいもの。
- `[US1]`〜`[US5]` は [spec.md](./spec.md) のユーザーストーリー：
  - `US1`: 再生 1 ステップの内訳を 3 OS 共通の手順で再現性高く測れる（P1 / 段 1）
  - `US2`: legacy BINARY VTK を今と同じ結果・同じエラー仕様のまま速く読める（P1 / 段 1）
  - `US3`: 読み込み中も画面スレッドが長く止まらず、データ競合も解放後参照も起きない（P1 / 段 2）
  - `US4`: 共有メッシュ・複数ステップ LRU キャッシュ・領域再利用で再生が軽くなる（P2 / 段 2）
  - `US5`: 1 ステップ先読みを試して有効性と既定値を判断できる（P3 / 段 2）
- 実行環境は `zvr-dev` docker（4.5GiB 上限想定、Zig 0.17.1、lavapipe/llvmpipe、`VK_LAYER_KHRONOS_validation`、`quint`）。生成データは `.gitignore` 済みの `tmp/bench015/` のみを使う。
- 段 1（Phase 1〜3）と段 2（Phase 4〜7）の間でいったんコミット／PR を切れる構成にしている。

---

# 段 1: 計測・安全網・解析と局所処理の高速化

## Phase 1: ベースラインとベンチマーク（US1）

- [x] T001 [US1] ベースライン確認: 分岐元（`699133e`）で `zig build test --summary all` の試験件数（`014` 完了時は 855 件）と既存 8 つの `.qnt` モデルが無変更であることを確認し、この文書末尾の「実測記録」に書き留める。根拠: SC-003、憲章 III
- [x] T002 [US1] Zig 製ベンチマーク `src/bench/playback_bench.zig` を新規作成し、`build.zig` に `zig build bench` ステップを追加する。`tmp/bench015/` 配下に 500MB 級 legacy BINARY `POLYDATA`（1,600 万点・1,500 万三角形）と複数ステップ小規模列を生成し、ウォームアップ 1 回後の 7 回測定の中央値・最小・最大で `parse`・`triangulate`・`normals`・`clone` を出力する（`--threads=N` / `--suite=parse|playback` 対応）。根拠: FR-001、`research.md` 1 節、`contracts/internal-architecture.md` 2.4 節
- [x] T003 [US1] 変更前の `zig build bench -Doptimize=ReleaseFast` を流し、各工程のベースライン値と `013` 記録（解析 1.02 秒）との差の原因を切り分けて「実測記録」に記入する。`git status -s` に `tmp/` が出ないことを確認する。根拠: FR-001、SC-001

---

## Phase 2: 参照実装テストと二重三角形化解消（US2）

- [x] T004 [P] [US2] `src/parse/vtk_legacy.zig` のテスト内に現行の 1 要素ずつ読む legacy BINARY 読み取り処理を参照実装として残し、乱数生成データ（三角形のみ、`total_ints == num_cells * 4` だが 3 頂点以外が混ざる平均 4 ワード混在、一般混在、VTK 5.x `OFFSETS`/`CONNECTIVITY`、`POINT_DATA` の NaN/Inf、`CELL_DATA` BINARY `SCALARS` の NaN/Inf、範囲外添字、途中切れ、0 頂点/0 セル）で結果・エラー種別を検証するテストを先に追加する。根拠: FR-002、`research.md` 2.2・2.3 節、`contracts/internal-architecture.md` 2.1 節
- [x] T005 [P] [US2] `src/data/soa_mesh.zig` に `computeVertexNormalsWithTriangles(self, gpa, tri_indices)` を追加し、既存の `computeVertexNormals` を委譲実装にする。既存単体テストに加えて、同一メッシュでバイト単位一致するテストを追加する。根拠: FR-004、SC-002、`research.md` 3 節、`contracts/internal-architecture.md` 2.2 節
- [x] T006 [US2] `src/render/vk_context.zig` の `uploadSoaMeshToSlot` を更新し、`extractRenderTriangles` の結果を `computeVertexNormalsWithTriangles` へ渡して二重三角形化を解消する（既存の `uploadSoaMesh` / `uploadSoaMeshToSlot` シグネチャと同期契約は維持）。根拠: FR-004、SC-002、`contracts/internal-architecture.md` 2.3 節

---

## Phase 3: legacy BINARY 高速パス・並列解析・段 1 ゲート（US2）

- [x] T007 [US2] `src/parse/vtk_legacy.zig` に BINARY 高速パスを追加する（`POINTS` `float`/`double` の SoA 直接 `@byteSwap` 変換、`POLYGONS` legacy 4.x 全セル `k == 3` 検証＋不一致時の先頭巻き戻しフォールバック、`SCALARS` 1 成分の `addFieldOwned` による 64MB 二重確保解消）。`POINTS`・`POINT_DATA` `SCALARS` の `InvalidNumber` と `CELL_DATA` BINARY `SCALARS` の非有限値許容を厳密に維持し、T004 が緑になることを確認する。根拠: FR-003、SC-001、`research.md` 2 節
- [x] T008 [US2] `src/parse/vtk_legacy.zig` に `ParseOptions`（`data-model.md` 1.2 節：`max_threads`・`min_parallel_elements`）と `parseVtkLegacyWithOptions` / `parseVtkLegacyFullWithOptions` を追加し、しきい値以上の BINARY `POINTS`・全三角形 `POLYGONS`・`SCALARS` をチャンク分割並列化する。全スレッド `join` 後に先頭チャンク順でエラーを集約する実装にし、1 スレッド時との結果一致・エラー/OOM 時のリークゼロとデッドロックゼロのテストを通す。根拠: FR-005、`research.md` 4 節、`data-model.md` 1.2 節
- [x] T009 [US1] [US2] **段 1 完了ゲート**: `zig build bench -Doptimize=ReleaseFast -- --threads=1` と `--threads=8` で改善値（変更前の 1/2 以下）を「実測記録」に記入し、`zig build test --summary all`（`std.testing.fuzz` 含む）と 5 ターゲットのクロスビルド（`x86_64-linux`・`aarch64-linux`・`x86_64-windows`・`aarch64-macos`・`x86_64-macos`）を通す。根拠: SC-001、SC-002、SC-003、SC-005

---

# 段 2: スレッド・メモリ・LRU キャッシュ・GPU 転送・先読みの再構成

## Phase 4: 形式検証・TSan 環境・基礎部品（US3・US4）

- [x] T010 [P] [US3] [US4] [US5] `specs/015-fast-playback/fast_playback.qnt` を新規作成し、`quint run --invariant=allInvariants --max-samples=2000` および `quint verify --invariant=allInvariants` を通す（`noStaleCacheInv`・`noStaleDisplayInv`・`prefetchNonIntrusiveInv`・`exactConvergenceInv`・`stepBoundsInv` と、鍵外解析中 `reload` 破棄・LRU ヒット・先読み中断の witness を確認）。あわせて既存 8 つの `.qnt` モデルを `quint run` で再確認する。根拠: FR-007、SC-004、`plan.md`「Quint モデルの設計」
- [x] T011 [P] [US3] `build.zig` に `-Dsanitize-thread=bool` オプションを追加し、テストモジュールに `.sanitize_thread` を配線する。根拠: FR-008、`research.md` 10 節、`contracts/internal-architecture.md` 2.4 節
- [x] T012 [P] [US4] `src/mesh/shared_mesh.zig` を新規作成し、`SharedIndexBuffer`（`topology_id`・原子参照カウント）・`SharedMesh`（構築後不変・`approx_bytes`）・`ScalarProjection`（`null`/`.point` ゼロコピー借用、`.cell` 平均配列生成）・静的セル完全一致判定（高速棄却＋`std.mem.eql`、両方 `all_triangles` 時は `cell_connectivity` 比較）と単体テストを実装する。根拠: FR-010、FR-011、`data-model.md` 2 節
- [x] T013 [P] [US4] `src/mesh/step_lru_cache.zig` を新規作成し、`LoaderPerfConfig`（`parse_threads`・`lru_budget_bytes`・`enable_prefetch`）・`StepCacheKey`・`StepLruCache`（全レイヤー横断バイト上限、MRU/LRU 追い出し、単一巨大ステップ通過、`evictLayer`/`evictStaleGen`）・`MeshScratchPool` と単体テスト（2 周目ヒット・上限追い出し・単一巨大ステップ表示・解放後残存参照）を実装し、`src/mesh/root.zig` から公開する。根拠: FR-012、SC-006、`data-model.md` 1・3 節

---

## Phase 5: 入力寿命保証・鍵外解析・F-004 完全解消（US3・US4）

- [x] T014 [P] [US3] `src/mesh/dataset_sequence.zig` に `SequenceBacking`（`.zip`/`.tar`/単一展開 `.gz` の原子参照カウント延命）・`StepInputHandle`（ディスクパス複製または `backing.retain()`）・`loadStepMeshWithOptions` を追加し、`DatasetSequence.deinit()` 後も解析中のハンドルが use-after-free しない単体テストを通す。根拠: FR-009、`research.md` 5 節、`data-model.md` 4.2 節
- [x] T015 [P] [US3] `src/mesh/layer_manager.zig` の `Layer` に `seq_gen: u64 = 0` を追加し、`replaceSeq` で単調増加させる（既存の `LayerStepCache` は `McpServer` 互換のため維持）。単体テストで `replaceSeq` ごとの `seq_gen` 更新を確認する。根拠: FR-009、SC-004、`data-model.md` 4.1 節
- [x] T016 [US3] [US4] `src/studio/studio_host.zig` の `StudioLoader` と `studioWorkerMain` を組み替える：`WorkerGpuKey` に `seq_gen` を追加、`StudioOptions` に `LoaderPerfConfig` を配線、worker を「Snapshot（鍵内）→ I/O・解析・前処理・静的セル再利用・法線・断面スライス（鍵外）→ Merge（鍵内：`layer_id`＋`seq_gen` 再検証＆`StepLruCache.put`）」に分割し、`LayerCommitEntry` を `shared_full` / `owned_sliced` のコピーなし表現に切り替えて `cloneSoaMesh` を廃止する。`scanTimeSources` は現状維持（`016` 範囲）。根拠: FR-006、FR-009、FR-010、FR-011、SC-006、`data-model.md` 5.1・6 節
- [x] T017 [US3] `src/studio/studio_host.zig` の UI スレッド側における `loader.layers` への鍵なしアクセス全箇所（`uploaded_step`・`global_step`・`active_scalar_idx`・`comparison`・`raw_bbox`・`stats`・UI アクション `:2283`〜`:2723`・`takeRenderedResult` 以降 `:9956`〜`:10113`）を `contracts/internal-architecture.md` 1 節のロック順序規約に従って `loader.mutex` 保護（またはスナップショット分離）に直し、F-004 を完全解消する。根拠: FR-006、FR-009、SC-004
- [x] T018 [US3] Vulkan 非ロードのヘッドレス並行ストレステスト（再生・シーク・レイヤー追加/削除・`reload`・スカラー切替を `StudioLoader` + `PlaybackController` + `StepLruCache` に対して同時実行）と、500MB 解析中の UI 鍵待ち時間計測テストを `src/studio/studio_host.zig` に追加する。`zig build test -Dsanitize-thread=true -Dtest-filter="concurrent"` を流し、続けて Vulkan 込み `studio` テストでの TSan 動作可否も「実測記録」に記録する。根拠: FR-008、SC-004、SC-006

---

## Phase 6: fence ベース GPU バッファ再利用と 1 ステップ先読み（US4・US5）

- [x] T019 [US4] `src/render/vk_context.zig` の `GpuBuffer` に `capacity`、`GpuMeshSlot` に `uploaded_topology_id`、`VkContext` に `retired_buffers` / `free_buffers` を追加する。`SwapchainState.drawFrame` の `in_flight_fence` 完了確認で退役バッファを回収し、Studio 向けに `vkDeviceWaitIdle` を呼ばない `uploadPreparedMeshToSlot`（`topology_id` 一致時の `index_buf` 再転送省略、`.wireframe` 辺生成維持）を実装して `src/studio/studio_host.zig` の `uploadStudioEntry` から接続する。CLI / MCP / 書き出し用の `uploadSoaMesh` / `uploadSoaMeshToSlot` は既存契約を維持し、`VK_LAYER_KHRONOS_validation` で `validation_errors == 0` を確認する。根拠: FR-011、FR-012、SC-003、`data-model.md` 5.2 節、`contracts/internal-architecture.md` 2.3 節
- [x] T020 [US5] `src/studio/studio_host.zig` の `studioWorkerMain` に 1 ステップ先読みを実装する（要求コミット直後、`enable_prefetch`・再生中・未キャンセル・未キャッシュ・`直近ステップ×2 <= lru_budget_bytes` のときのみ次ステップを鍵外解析して `StepLruCache` へ投入、`ctrl` へはコミットしない）。シーク/`reload`/削除でのキャンセルテストと、500MB および中規模複数ステップでの先読み ON/OFF 比較計測を行い、既定値（`true`/`false`）を確定して「実測記録」に書く。根拠: FR-013、SC-006、`research.md` 9 節

---

## Phase 7: 総合検証と文書更新

- [x] T021 [US1]〜[US5] `quickstart.md` の全項目（`zig build test --summary all`、`std.testing.fuzz`、`zig build bench -Doptimize=ReleaseFast -- --suite=playback`、Quint 全 9 モデル、5 ターゲットのクロスビルド）を通して最終数値を「実測記録」にまとめる。根拠: SC-001〜SC-006
- [x] T022 [P] `specs/current/spec.md` に外部仕様変更がないことを確認（必要なら注記のみ）し、`specs/backlog.md` の該当候補に `015` と実施日（2026-12-19 など）を追記する。根拠: FR-014

---

## 依存関係

- **段 1**:
  - `T001` → `T002` → `T003`（ベースライン確保）
  - `T004` と `T005` は並列可。`T005` → `T006`、`T004` → `T007` → `T008`
  - `T003`・`T006`・`T008` → `T009`（段 1 ゲート）
- **段 2**:
  - `T010`・`T011`・`T012`・`T013`・`T014`・`T015` はすべて並列可
  - `T010`・`T012`・`T013`・`T014`・`T015` → `T016` → `T017` → `T018`
  - `T012`・`T016` → `T019`
  - `T016`・`T019` → `T020`
  - `T018`・`T019`・`T020` → `T021` → `T022`

## 実装戦略（MVP ファースト）

1. **段 1 完了（`T001`〜`T009`）**: スレッド構造を変えずに解析・法線の高速化と安全性網を先に取り込み、単体で大きな効果を出す。
2. **段 2 コア（`T010`〜`T018`）**: Quint 検証と基礎部品を固めてから、鍵外解析・F-004 完全解消・`cloneSoaMesh` 廃止・LRU キャッシュを一気に統合し、TSan と鍵待ち時間を検証する。
3. **段 2 仕上げ（`T019`〜`T022`）**: GPU fence 再利用と 1 ステップ先読みを入れて最終検証・台帳更新で完了する。

---

## 実測記録（実装時に記入）

- **環境**: ホスト実行（Zig `0.17.1`、Quint `0.35.0`、`zvr-dev` docker イメージ未配置）。
- **ベースライン試験件数（T001）**: `46/46 steps succeeded; 863/863 tests passed`（既存 8 つの `.qnt` ファイルは無変更を確認）。
- **変更前ベンチマーク（T003）**: `tmp/bench015/base.vtk`（`496,000,195 bytes`、16,000,000 点、15,000,000 三角形、16,000,000 float スカラー、ウォームアップ 1 回＋本計測 7 回、`ReleaseFast`、checksum `0x234c713b0cd7afc1`、`gen_ms=815.2`）
  - `parse`: median **1724.25 ms** (min=1696.56, max=1822.82)
  - `triangulate`: median **164.16 ms** (min=160.91, max=176.53)
  - `normals_old`: median **536.27 ms** (min=519.94, max=651.33)
  - `clone`: median **515.24 ms** (min=476.83, max=563.44)
  - 注: `013` 記録（1.02s）・試作（1.32s）との差は、測定環境（ホスト CPU / ページ割り当て条件 / 毎回新規 `SoaMesh` 確保＋`POINT_DATA 16M` float 含むファイル構成）による。
- **段 1 後ベンチマーク（T009）**: 同一データ・checksum **`0x234c713b0cd7afc1`**（変更前と完全一致）
  - **1 スレッド** (`--threads=1`):
    - `parse`: median **377.43 ms** (min=365.22, max=399.94) — ベースライン比 **4.57 倍**（目標 1/2 = 862ms 以下を大幅達成）
    - `triangulate`: median **161.61 ms** (min=156.65, max=167.63)
    - `normals_old`: median **568.71 ms** (min=559.41, max=586.43)
    - `normals_wt`: median **408.22 ms** (min=403.69, max=439.90) — 二重三角形化 **160.49 ms** 削減
    - `clone`: median **506.98 ms** (min=491.79, max=585.40)
  - **8 スレッド** (`--threads=8`):
    - `parse`: median **169.35 ms** (min=157.34, max=228.08) — ベースライン比 **10.18 倍**、1 スレッド比 **2.23 倍**
    - `triangulate`: median **178.35 ms** (min=171.32, max=230.01)
    - `normals_old`: median **587.63 ms** (min=567.35, max=751.42)
    - `normals_wt`: median **414.03 ms** (min=400.35, max=526.60)
    - `clone`: median **542.96 ms** (min=498.99, max=660.33)
- **段 1 テスト・クロスビルド（T009）**:
  - `zig build test --summary all`: `46/46 steps succeeded`（新規 4 件追加、`data` 18→19・`parse` 55→58。キャッシュ分 163 件を含め合計 **867 件**、再実行分 704/704 pass）。
  - 5 ターゲットクロスビルド（`x86_64-linux`・`aarch64-linux`・`x86_64-windows`・`aarch64-macos`・`x86_64-macos`）: **全 5 ターゲット成功**。
- **TSan 動作可否と結果（T011 / T018）**: Zig 0.17.1 ホストで `-Dsanitize-thread=true` がリンク・実行成功。
  - T011 スモーク `PlaybackController`: `46/46 steps; 4/4 tests passed`（データ競合 0）。
  - T018 ヘッドレス並行ストレステスト `015 FR-008`: `46/46 steps; 4/4 tests passed`（データ競合 0）。
  - Vulkan/lavapipe 込みテスト `015 FR-011`: `46/46 steps; 3/3 tests passed`、`MaxRSS: 252M`（データ競合 0、無害な freedreno stderr 警告のみ）。
- **Quint 検証（T010）**: `specs/015-fast-playback/fast_playback.qnt` — `quint run` 2,000 サンプル `[ok]`、Apalache `quint verify --max-steps=8` **`NoError`（70.7s）**、witness 3 本（`witnessNoStaleDrop`・`witnessNoLruHit`・`witnessNoPrefetchAbort`）すべて到達確認。既存 8 モデルも無変更（`git diff --name-only specs/` 空）かつ `quint run` 500 サンプルすべて `[ok]`。
- **鍵待ち最大時間・LRU 2 周目 `parse_count`・`cloneSoaMesh` 回数（T018 / T021）**: `zig build bench -Doptimize=ReleaseFast -- --suite=playback --threads=8`
  - 500MB（`496,000,195 bytes`）鍵外解析＋`SharedMesh` 構築（`980.33 ms`）中の 1ms 周期 mutex 取得待ち: `ticks=854`、**`max_wait_ms=0.001`**（目標 `<= 50.0 ms`、`ok=true`）。
  - 4 ステップ（`1,070,616 bytes`/step）2 周再生: `loop1_parses=4`、**`loop2_parses=0`**、`hits=4`、`misses=4`、**`clone_count=0`**、`shared_topo_steps=3/3`（ステップ 1〜3 がステップ 0 の `topology_id` を再利用）。
  - 予算ガード（既定 `2.0 GiB`）: 500MB 単一ステップの `shared_approx_bytes=947,000,008`（約 903 MiB）<= `half_budget=1,073,741,824`（`prefetch_allowed=true`）。
- **先読み ON/OFF 比較と確定既定値（T020）**: 4 ステップ冷状態・simulated display `5 ms` / frame
  - `enable_prefetch=false`: `total_ms=29.56`（`demand_parses=4`、`prefetch_parses=0`、`hits=0`）
  - `enable_prefetch=true`: **`total_ms=22.46`**（-7.10 ms / -24.0%、`demand_parses=1`、`prefetch_parses=3`、`hits=3`）
  - 確定既定値: **`enable_prefetch = true`**（予算ガード `approx_bytes <= budget / 2` で過大なメモリ消費を防ぎつつ複数ステップの待機時間を短縮）。
- **最終テスト・クロスビルド・仕様確認（T021 / T022）**:
  - `zig build test --summary all`: **`46/46 steps succeeded`**（修正後再実行分 159/159 pass、`studio` 122/122、`cli` 34/34、前段で `mesh` 71/71・`render` 41/41・`ui` 240/240・`mcp` 86/86・`media` 39/39 等も全件通過、`validation_errors == 0`）。
  - 5 ターゲットクロスビルド（`x86_64-linux`・`aarch64-linux`・`x86_64-windows`・`aarch64-macos`・`x86_64-macos`）: **全 5 ターゲット成功**。
  - `specs/current/spec.md`: 外部振る舞い（CLI / MCP / GUI / シェーダ）の変更がないため改定不要を確認。
  - `specs/backlog.md`: 該当候補へ `（015 で実施、2026-12-19）` / `（015 で内部設定を実施・GUI は 019、2026-12-19）` を追記済み（既存行の削除なし）。
