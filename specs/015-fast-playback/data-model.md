# Data Model: 再生を速くする（`015-fast-playback`）

型の名前と場所は 2026-12-19 の作業ツリー（分岐元 `699133e`）に合わせる。新しく足す型と、既存の型に足す項目を書く。

---

## 1. 内部読み込み設定（FR-005・FR-012・FR-013）

### 1.1 `LoaderPerfConfig`（新規。`src/mesh/step_lru_cache.zig` または `src/mesh/root.zig` 公開）

GUI には出さない内部設定構造体。`StudioOptions` と `playback_bench.zig`・単体テストから注入できる。

- `parse_threads: u32 = 0`
  - `0`: 自動（`min(std.Thread.getCpuCount() catch 1, 8)`）。
  - `1`: スレッドを作らず呼び出しスレッドのみで直列解析。
  - `2..64`: 指定上限スレッド数。
- `lru_budget_bytes: usize = 2 * 1024 * 1024 * 1024`（既定 `2.0 GiB`）
  - `StepLruCache` と `MeshScratchPool` が保持できる合計バイト数の上限。
- `enable_prefetch: bool = true`（段 2 終盤の FR-013 実測で既定値を最終確定）
  - 再生中の 1 ステップ先読みを有効にするか。

### 1.2 `ParseOptions`（新規。`src/parse/vtk_legacy.zig`）

- `max_threads: u32 = 1`
- `min_parallel_elements: usize = 262_144`
  - これ未満のセクションは `max_threads > 1` でも 1 スレッドで読む。

---

## 2. 共有メッシュと事前計算ジオメトリ（FR-010・FR-011）

### 2.1 `SharedIndexBuffer`（新規。`src/mesh/shared_mesh.zig`）

静的セル構成を持つ連続ステップ間で三角形インデックス配列 `[]u32` を共有する原子参照カウント付きハンドル。

- `ref_count: std.atomic.Value(u32)`（初期値 `1`）
- `gpa: std.mem.Allocator`
- `topology_id: u64`（プロセス内単調増加の非ゼロ ID。GPU スロット側の再転送省略判定に使う）
- `indices: []u32`（`extractRenderTriangles` の結果）
- 操作:
  - `retain()`: `fetchAdd(1, .monotonic)`
  - `release()`: `fetchSub(1, .acq_rel) == 1` のとき `indices` と自身を `gpa` で解放。

### 2.2 `SharedMesh`（新規。`src/mesh/shared_mesh.zig`）

一度構築されたら **完全不変** のメッシュと描画準備データを保持する原子参照カウント付きハンドル。

- `ref_count: std.atomic.Value(u32)`（初期値 `1`）
- `gpa: std.mem.Allocator`
- `mesh: soa.SoaMesh`（構築後は `scalarsMut()` を含め書き換え禁止）
- `all_triangles: bool`（全セルが 3 頂点 `.triangle` であることが確定しているとき `true`）
- `raw_bbox: soa.BoundingBox`
- `default_scalar_range: soa.ScalarRange`
- `normals: [][3]f32`（worker が鍵の外で事前計算した頂点法線）
- `tri_indices: *SharedIndexBuffer`（三角形インデックス。前ステップとセル完全一致なら前ステップの `*SharedIndexBuffer` を `retain`）
- `explicit_line_indices: []u32`（`extractRenderLines(.explicit_lines_only)` の結果）
- `approx_bytes: usize`（頂点・セル・名前付きスカラー・法線・専用インデックスの合計確保バイト数。LRU 上限計算に使う）

### 2.3 `ScalarProjection`（新規。`src/mesh/shared_mesh.zig`）

`SharedMesh.mesh` を書き換えずにアクティブスカラーを GPU 転送へ渡す表現。

- `values: []const f32`（長さ `mesh.vertexCount()`）
- `owned_cell_avg: ?[]f32 = null`
  - `want_scalar == null`: `values = shared.mesh.scalars()`, `owned_cell_avg = null`
  - `field.domain == .point`: `values = field.values`, `owned_cell_avg = null`
  - `field.domain == .cell`: 頂点平均を計算した新規 `buf` を `owned_cell_avg = buf`, `values = buf` に持つ（`deinit` 時に `owned_cell_avg` のみ解放）。
- `range: soa.ScalarRange`
- `has_scalar: bool`

---

## 3. 複数ステップ LRU キャッシュと再利用プール（FR-012）

### 3.1 `StepCacheKey` / `StepLruCache`（新規。`src/mesh/step_lru_cache.zig`）

`StudioLoader` が 1 つ所有する、全レイヤー横断のバイト上限つき LRU キャッシュ。

- `StepCacheKey`:
  - `layer_id: u32`
  - `seq_gen: u64`
  - `local_step: u32`
- エントリ `Entry`:
  - `key: StepCacheKey`
  - `shared: *SharedMesh`（キャッシュ保持分の `ref_count` +1 を持つ）
  - `prev: ?usize`, `next: ?usize`（MRU ⇄ LRU の双方向リンク）
- `StepLruCache` フィールド:
  - `gpa: std.mem.Allocator`
  - `budget_bytes: usize`
  - `used_bytes: usize = 0`
  - `parse_count: u64 = 0`（試験・ベンチマーク観測用カウンタ）
  - `hit_count: u64 = 0`（試験・ベンチマーク観測用カウンタ）
- 振る舞い・検証規則:
  - `getRetained(key) ?*SharedMesh`: ヒット時は MRU 先頭へ移し、`shared.retain()` して返す（ロック解放後にキャッシュから追い出されても worker 側の参照は生きる）。
  - `put(key, shared: *SharedMesh)`:
    1. 同じ `key` が既にあれば古い方を `release` して差し替える。
    2. `shared.approx_bytes > budget_bytes`（単一ステップが上限超過）の場合：既存の全エントリを追い出して `used_bytes = 0` にし、この巨大ステップ自体はキャッシュに登録しない（呼び出し元の参照だけで表示まで通し、表示後に解放される）。
    3. `used_bytes + shared.approx_bytes > budget_bytes` の間、LRU 末尾から順に追い出して `shared.release()` する。
    4. `shared.retain()` して MRU 先頭へ挿入し、`used_bytes += shared.approx_bytes`。
  - `evictLayer(layer_id: u32)` / `evictStaleGen(layer_id: u32, current_gen: u64)`:
    - レイヤー削除時・`reload`（`replaceSeq`）時に該当エントリを即座にキャッシュから外して `release()` する。

### 3.2 `MeshScratchPool`（新規。`src/mesh/shared_mesh.zig` または `step_lru_cache.zig`）

直前に解放された大容量バッファ（頂点配列・法線配列）を最大 1 セット保持し、次のステップ解析/法線計算で再利用して初回ゼロクリアのページフォールトを抑える。`StepLruCache` が上限逼迫時はプールから先に解放する。

---

## 4. 鍵外解析のための入力ハンドルと世代番号（FR-009）

### 4.1 `Layer.seq_gen`（追加。`src/mesh/layer_manager.zig`）

- `Layer` に `seq_gen: u64 = 0` を追加する。
- `LayerManager.replaceSeq`（`reload`）のたびに `layer.seq_gen += 1` する。
- `WorkerGpuKey`（`src/studio/studio_host.zig`）にも `seq_gen: u64 = 0` を含め、万一 `gpu_keys` のクリアと前後しても別世代で誤ヒットしないようにする。

### 4.2 `SequenceBacking` / `StepInputHandle`（追加。`src/mesh/dataset_sequence.zig`）

`StudioLoader.mutex` の中で取得し、ロック解放後に安全にバイト列を開くための軽量ハンドル。

- `SequenceBacking`:
  - `.zip` / `.tar` / 単一展開済み `.gz` の `MappedFile`・アーカイブ目次・`owned_bytes` を包む原子参照カウント（`ref_count: std.atomic.Value(u32)`）構造体。
  - `DatasetSequence.deinit()` は `backing.release()` を呼ぶだけにし、worker が解析中なら worker 側の `release()` まで `munmap` / `free` を遅らせる。
- `StepInputHandle`:
  - `format: MeshFormat`
  - `source`: `union(enum) { disk_path: []u8, archive_ref: struct { backing: *SequenceBacking, entry: ArchiveEntryRef } }`
  - `deinit(gpa)`: `disk_path` の解放または `backing.release()`。

---

## 5. Studio コミットペイロードと GPU スロット転送（FR-010・FR-011・FR-012）

### 5.1 `LayerCommitEntry`（変更。`src/studio/studio_host.zig:99-112`）

断面オフ（共有メッシュ）と断面オン（スライス生成メッシュ）の両方をコピーなしで運ぶ。

- `payload_kind: enum { none, shared_full, owned_sliced } = .none`
- `shared: ?*SharedMesh = null`（`.shared_full` のとき保持、`StudioStepPayload.deinit` で `release()`）
- `scalar_proj: ScalarProjection = .{}`（`.shared_full` のアクティブスカラー投影）
- `sliced_mesh: soa.SoaMesh = .empty`（`.owned_sliced` のとき保持、`deinit` で解放）
- （既存の `layer_id`, `visible`, `local_step`, `key`, `already_on_gpu`, `failed`, `guide_bbox`, `stats` は維持）

### 5.2 `GpuBuffer` / `RetiredGpuBuffers` / `GpuMeshSlot`（変更。`src/render/vk_context.zig`）

- `GpuBuffer`:
  - `capacity: c.VkDeviceSize = 0` を追加（`size` は現在の有効バイト数、`capacity` は確保済み `VkDeviceMemory` バイト数）。
- `GpuMeshSlot`:
  - `uploaded_topology_id: u64 = 0` を追加（`SharedIndexBuffer.topology_id` と一致し頂点数が整合するとき、`index_buf` の再書き込みを省略）。
- `VkContext`:
  - `retired_buffers: std.ArrayList(GpuBuffer) = .empty` と `free_buffers: std.ArrayList(GpuBuffer) = .empty` を追加。
  - `SwapchainState.drawFrame` が `in_flight_fence` の完了を確認したタイミングで `retired_buffers` を `free_buffers`（再利用プール、上限超過分は `destroy`）へ回収する。
  - `uploadPreparedMeshToSlot`（Studio 専用の新規関数）は `vkDeviceWaitIdle` を呼ばず、旧バッファを `retired_buffers` に移し、`free_buffers` から容量の合うバッファを取り出して（無ければ新規作成して）マップ先に書き込む。
  - 既存の `uploadSoaMesh` / `uploadSoaMeshToSlot`（CLI / MCP / 書き出し / 既存テスト用）はシグネチャも同期契約も変えない。

---

## 6. 状態遷移（worker と UI の非同期協調、`fast_playback.qnt` 対応）

```text
[Worker Idle]
   │ 新規 ViewportRequest (epoch E)
   ▼
1. lock(loader.mutex)  [< 0.1ms]
   - head 未走査レイヤーの head 走査・時刻軸適用
   - 表示レイヤーごとに (layer_id, seq_gen, local_step, active_scalar_idx, offset) を取得
   - gpu_keys 一致なら already_on_gpu マーク
   - StepLruCache ヒットなら SharedMesh.retain()、ミスなら StepInputHandle を取得
   unlock(loader.mutex)
   │
   ▼
2. 鍵の外で並列/重い処理を実行 [0ms〜数百ms、UI スレッドはブロックされない]
   - ミス分を StepInputHandle から読み込み + parseVtkLegacyWithOptions
   - 断面オフなら直前 SharedMesh とセル完全一致比較 → 三角形化(または再利用) + 法線計算 → SharedMesh 構築
   - アクティブスカラーの投影（.cell のみ平均配列計算）
   - (epoch が進んでいたら途中で破棄して 1 へ戻る)
   │
   ▼
3. lock(loader.mutex)  [< 0.5ms]
   - 各レイヤーについて findIndexById(id) と layer.seq_gen == snap.seq_gen を再検証
     - 不一致（削除済み / reload 済み）なら新 SharedMesh をキャッシュに入れず破棄
     - 一致なら StepLruCache.put() し、layer.raw_bbox / layer.stats を更新
   - unionVisibleShiftedBBox() で断面の世界平面を確定
   unlock(loader.mutex)
   │
   ▼
4. (断面オンのレイヤーがある場合のみ、鍵の外で)
   - retain 済みの SharedMesh に対して plane_slice.sliceMesh を実行（キャンセル監視つき）
   │
   ▼
5. studioWorkerCommit(ctrl, req, payload)
   │
   ▼
6. (enable_prefetch かつ再生中かつ未キャンセルかつ予算内なら)
   - next_step について 1〜3 のキャッシュ投入だけを実行（ctrl へはコミットしない）
```
