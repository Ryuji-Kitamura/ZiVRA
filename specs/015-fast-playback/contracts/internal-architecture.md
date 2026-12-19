# Contracts: スレッド不変条件と内部インターフェース（`015-fast-playback`）

本 feature は CLI フラグ・MCP JSON スキーマ・GUI の見た目やメニュー項目を変更しない（外部契約の変更はゼロ）。ここでは FR-006（スレッド間不変条件の明文化）および FR-004・FR-005・FR-011・FR-012 のモジュール間契約を定める。

---

## 1. スレッド所有権とロック不変条件（FR-006・FR-009 / F-004 解消）

Studio 実行時に存在するスレッドは次の 2 種（＋解析セクション内の一時並列チャンクワーカー）：
- **UI スレッド**: ウィンドウイベント、オーバーレイ構築、Vulkan API 呼び出し（`VkContext` / `SwapchainState`）を専有する。
- **Studio worker スレッド**: `PlaybackController` から要求を受け取り、I/O・解析・ジオメトリ前処理・断面計算を行う。一時並列チャンクワーカーはこの内部で `spawn` され、同じ関数スコープ内で必ず全員 `join` される。

### 1.1 共有状態の所有権・保護テーブル

| 状態 / データ | 所有・保護方式 | UI スレッドの規約 | Studio worker スレッドの規約 |
|---|---|---|---|
| `VkContext` / `SwapchainState` / `GpuMeshSlot` | **UI スレッド専有**（ロック不要） | 描画・`uploadPreparedMeshToSlot`・退役バッファ回収を行う | **一切触らない** |
| `StudioHost` / `StudioOverlay` / `LayerRows`（UI 表示用コピー） | **UI スレッド専有**（ロック不要） | 毎フレーム `loader.mutex` 内で `LayerManager` から必要な表示行スナップショットを写し取って描画に使う | **一切触らない** |
| `StudioLoader.layers`（`LayerManager`: レイヤー配列・`seq`・`seq_gen`・`uploaded_step`・`global_step`・`active_scalar_idx`・`comparison`・`appearance`・`raw_bbox`・`stats`） | **`StudioLoader.mutex` で厳密保護** | **読み書きとも必ず `loader.mutex` を取る**（従来の鍵なしアクセス F-004 を全廃） | **極短の Snapshot 区間と Merge 区間でのみ `loader.mutex` を取って触る**。鍵の外へ `*Layer` や `*DatasetSequence` の生ポインタを持ち出してはならない |
| `StudioLoader.step_lru_cache`（`StepLruCache`） | **`StudioLoader.mutex` で厳密保護** | `removeLayer` / `replaceSeq` / `deinit` 時に `loader.mutex` 内で `evict*` / `clear` を呼ぶ | `loader.mutex` 内で `getRetained` / `put` を呼ぶ。取り出した `*SharedMesh` は `retain` 済みのため鍵の外で安全に読める |
| `StudioLoader.gpu_keys` | **`StudioLoader.mutex` で厳密保護** | GPU 転送成功・無効化時に `confirmGpuKey` / `invalidateGpuKey`（鍵内）を呼ぶ | Snapshot 区間（鍵内）で読むのみ |
| `SequenceBacking`（アーカイブ `mmap` / 単一 `.gz` バッファ） | **不変データ ＋ 原子 `ref_count`** | `DatasetSequence.deinit` で `release()` | Snapshot 区間（鍵内）で `retain()` し、鍵の外で読み、解析終了時に `release()` |
| `SharedMesh` / `SharedIndexBuffer` | **構築後完全不変 ＋ 原子 `ref_count`** | `takeRenderedResult` で受け取り、GPU 転送後に `StudioStepPayload.deinit` で `release()`。中身を書き換えない | 鍵の外で新規構築し、以後は一切書き換えない。`retain()` / `release()` のみ行う |
| `PlaybackController`（`latest_req`・`pending_result`・`cancel_epoch_atomic`） | **`ctrl.mutex` ＋ 原子 `cancel_epoch_atomic`** | `userUpdateViewportParams`・`takeRenderedResult`・`playbackSnapshot` 等を呼ぶ | `workerWaitNext`・`workerShouldAbort`（ロックフリー）・`workerFinishCommit` を呼ぶ |

### 1.2 ロック順序不変条件（デッドロック防止）

1. **`ctrl.mutex` を保持したまま `loader.mutex` を取得してはならない（MUST NOT）**。
2. 原則として 2 つの mutex はネストさせない：
   - UI スレッドで `ctrl.playbackSnapshot()` の `current_step` を `loader.layers.setGlobalStep` に反映するときは、先に `const snap = ctrl.playbackSnapshot();` を完了させてから `loader.mutex` を取る。
   - worker スレッドで `studioWorkerCommit(ctrl, ...)` を呼ぶときは、必ず `loader.mutex` を解放してから呼ぶ。
3. 万一同一スコープで連続取得が必要な場合は **`loader.mutex` → `ctrl.mutex` の順のみ** を許す。

### 1.3 世代整合性不変条件（キャッシュ汚染・古い表示の防止）

1. `LayerManager.replaceSeq` は必ず同一 `loader.mutex` 区間内で `layer.seq_gen += 1`、`step_lru_cache.evictLayer(layer.id)`、`layer.uploaded_step = null`、`gpu_keys.remove(layer.id)` を行う。
2. worker が鍵の外で構築した `SharedMesh` を `StepLruCache` に登録してよいのは、再ロック時に `findIndexById(snap.layer_id)` が存在し、**かつ `layer.seq_gen == snap.seq_gen`** のときだけである。不一致ならキャッシュに入れず即 `release()` する。

---

## 2. モジュール・API 後方互換契約（FR-003・FR-004・FR-005・FR-011・FR-012）

### 2.1 `src/parse/vtk_legacy.zig`
- 既存の `parseVtkLegacy(gpa, data)`・`parseVtkLegacyFull(gpa, data)` のシグネチャと返り値・エラー型 `ParseError` は維持する。
- 新規の `parseVtkLegacyWithOptions(gpa, data, opts: ParseOptions)`・`parseVtkLegacyFullWithOptions(gpa, data, opts: ParseOptions)` を追加する。
- 高速パスが返す `SoaMesh` の頂点座標・セル種別・セル接続・スカラー値・スカラーカタログは、すべての有効入力に対して参照実装と完全一致する。
- エラー入力に対する方針：
  - `POINTS` の非有限値 → `error.InvalidNumber`
  - `POINT_DATA` `SCALARS` の非有限値 → `error.InvalidNumber`
  - `CELL_DATA` BINARY `SCALARS` の非有限値 → エラーにしない（現行維持）
  - 負または `>= vertexCount()` のセル頂点添字 → `error.InvalidCellIndex`
  - バイト不足 → `error.TruncatedFile`
  - 複数エラーが同時に入る壊れた入力で、セクション内のどのエラーを先に検出するか（検出順）のみ参照実装と異なってよいが、返るエラーは必ず `ParseError` の正当な要素であり、パニック・リーク・未合流スレッドを残してはならない。

### 2.2 `src/data/soa_mesh.zig`
- 既存の `computeVertexNormals(self: *const SoaMesh, gpa: std.mem.Allocator) ![][3]f32` は維持する。
- 新規の `computeVertexNormalsWithTriangles(self: *const SoaMesh, gpa: std.mem.Allocator, tri_indices: []const u32) ![][3]f32` を追加し、同一メッシュとその `extractRenderTriangles` 結果に対して `computeVertexNormals` と **バイト単位で完全一致** する結果を返す。

### 2.3 `src/render/vk_context.zig`
- 既存の `uploadSoaMesh(self, gpa, mesh)` および `uploadSoaMeshToSlot(self, gpa, slot_index, mesh)` は維持する（CLI `src/cli/commands.zig`、MCP `src/mcp/server.zig`、動画/画像書き出し `src/media/frame_render.zig`、既存の描画テストは無変更で動く）。`uploadSoaMeshToSlot` 内部の二重三角形化だけは `computeVertexNormalsWithTriangles` で解消する。
- Studio 向けに新規の `uploadPreparedMeshToSlot(self, gpa, slot_index, prepared: PreparedMeshUpload)` を追加する：
  - 事前計算済みの `xs`, `ys`, `zs`, `scalars`, `normals`, `tri_indices` (`topology_id` 付き), `explicit_line_indices`, `bbox`, `scalar_range`, `has_scalar` を受け取り、`vkDeviceWaitIdle` なしで退役/空きバッファプールを使って転送する。
  - スロットの実効表現が `.wireframe` で三角形が存在するときのみ、従来どおり `extractRenderLines(.all_edges)` で `edge_index_buf` を構築する（表示モードが後から `.wireframe` に切り替わった場合の再アップロード契約 `setSlotRepresentation` → `true` も現行どおり維持する）。

### 2.4 `build.zig`
- 既存の `zig build`、`zig build run`、`zig build test`（`-Dtest-filter=...` 含む）、5 ターゲットのクロスビルドを壊さない。
- 追加オプション・ステップ：
  - `-Dsanitize-thread=bool`（既定 `false`）：テストモジュールに `.sanitize_thread = true` を渡す。
  - `zig build bench`：`src/bench/playback_bench.zig` をビルド・実行する（`--` 以降でデータパスやスレッド数・反復数を指定可能、既定出力先は `tmp/bench015/`）。
