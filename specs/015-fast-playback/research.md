# Research: 再生を速くする（`015-fast-playback`）

行番号は 2026-12-19 の作業ツリー（分岐元 `699133e`）。[spec.md](./spec.md) の「背景と調べたこと」と重複する説明は省き、設計で決めた方式・根拠・却下した代替案をまとめる。

---

## 1. ベンチマークと 500MB 基準データの生成（FR-001）

- **Decision**: 新規の計測用実行ターゲット `src/bench/playback_bench.zig` を `build.zig` の `zig build bench` ステップとして追加する。基準データは `tmp/bench015/`（`.gitignore` 15 行目の `/tmp/` で除外済み）に生成し、ページキャッシュ温め（ウォームアップ 1 回）後の 7 回測定の中央値・最小・最大を出力する。
- **Rationale**:
  - Python 等の外部スクリプトに依存しないため、Linux・Windows・macOS のすべてで同じコマンド `zig build bench -Doptimize=ReleaseFast` で動く（憲章 I・VI）。
  - 計測対象を (1) `parse`（`vtk_legacy`）、(2) `triangulate`（`extractRenderTriangles`）、(3) `normals`（`computeVertexNormalsWithTriangles`）、(4) `clone_or_share`（現行コピー vs `SharedMesh` 参照取得 + スカラー投影）、(5) `lru_second_loop`（複数ステップ 2 周目再生）、(6) `gpu_upload`（Vulkan 利用可能時のみ）に分けて同じバイナリ内で測ることで、013 記録（解析 1.02 秒）と試作（解析 1.32 秒）の差（アロケータや `DatasetSequence.openStepBytes` の有無など）を正確に切り分けられる。
- **Alternatives considered**: Python スクリプトで `.vtk` を作って CLI を外から `time` で測る案。起動・終了やオフスクリーン描画が混ざって工程別の内訳が取れず、Windows 環境で Python 依存が増えるため採らない。

---

## 2. `vtk_legacy.zig` BINARY 高速パスと安全性（FR-002・FR-003）

### 2.1 `POINTS` の一括 SoA 変換
- **Decision**: `format == .binary` かつデータ型が `float` または `double` のとき、`SoaMesh.vertices` を `resize(gpa, n)` で一括確保し、`xs`・`ys`・`zs`・`scalars`（初期値 `0.0`）の各 SoA スライスに直接ビッグエンディアン `@byteSwap` 変換して書き込む。非有限値（NaN/Inf）は IEEE-754 指数部検査（`!std.math.isFinite`）で検出し、`error.InvalidNumber` を返す。
- **Rationale**: 現行（`src/parse/vtk_legacy.zig:581-589`）は 1,600 万頂点のループ内で毎回 `readScalarAsF32`（`format` と `dt` の二重 `switch` + 残りバイト境界チェック）と `appendVertex`（容量チェック）を呼んでいる。一括確保＋型別の専用ループに分けるだけで分岐と容量チェックがループ外へ出る。

### 2.2 `POLYGONS` 全三角形高速パスと「平均 4 ワードの混在セル」罠の回避
- **Decision**: `format == .binary`、`kind == .polygons`、かつヘッダが legacy 4.x 形式（VTK 5.x `OFFSETS` でない）で `total_ints == num_cells * 4` のときのみ高速パスの候補とする。ただし **`total_ints == num_cells * 4` でも「四角形（1+4=5）＋2 頂点セル（1+2=3）＝計 8」のように 3 頂点以外のセルが混ざる入力があり得る** ため、書き込み確定前に各 4 ワード先頭がビッグエンディアンの `3` であり、続く 3 添字が `0 <= idx < v_count` であることを検査する。途中で `k != 3` を見つけた場合は `reader.pos` をセクション先頭に戻し、メッシュを汚さず既存の `parsePolySection` にフォールバックする。すべて `k == 3` なら `cell_types` を `.triangle` で一括埋め、`cell_offsets` を `3, 6, 9, ...`、`cell_connectivity` に 3 添字を直接書き込む。
- **Rationale**: 事前またはチャンク検査で `k != 3` を弾いて巻き戻せば、混在セルでの振る舞いとエラー種別が既存実装と 100% 一致する。さらに `SoaMesh` に `all_triangles: bool`（または高速検査結果）を残せるため、後の三角形化や静的セル比較も高速になる。
- **Alternatives considered**: 書き込みながら途中で `k != 3` に当たったら途中から既存ループに切り替える案。並列化（FR-005）時にチャンクごとの出力オフセットが定まらなくなるため、全セル `k == 3` 確認（または不一致時の先頭フォールバック）の方が単純で並列化とも相性が良い。

### 2.3 `SCALARS` の一時バッファ二重確保の解消と NaN 仕様維持
- **Decision**: `format == .binary`、`dt` が `float` または `double`、`num_comp == 1` のとき、`[]f32` を 1 回だけ確保してビッグエンディアン変換し、`domain == .point` なら `!allFinite(values)` で `error.InvalidNumber` を返したうえで `@memcpy(mesh.scalarsMut(), values)` し、そのまま `mesh.scalar_fields.addFieldOwned` に所有権を渡す（`domain == .cell` は非有限値検査をせずそのまま `addFieldOwned` に渡す）。
- **Rationale**: 現行（`vtk_legacy.zig:873-888`）は `readValueBuffer` で 64MB 確保 → `registerScalar`（内部で `addField` → `gpa.dupe`）でもう 64MB 確保 → 最初の 64MB を `free` しており、不要な 64MB 確保・コピー・ページフォールトが発生している。`addFieldOwned` は既に `soa_mesh.zig:205` に実装済みなので、そのまま使える。

---

## 3. 二重三角形化の解消（FR-004）

- **Decision**: `SoaMesh` に `computeVertexNormalsWithTriangles(self, gpa, tri_indices: []const u32) ![][3]f32` を追加し、既存の `computeVertexNormals(self, gpa)` は `extractRenderTriangles` を呼んで委譲する。
- **Rationale**: 外積の計算式・加算順・正規化しきい値・孤立頂点の `{0, 0, 1}` フォールバックを一切変えないため、浮動小数点の丸め誤差を含めて **バイト単位で従来と完全一致** する。既存の呼び出し元と単体テスト（`soa_mesh.zig:1229` 等）も壊さない。

---

## 4. 解析のマルチスレッド化とエラー時合流（FR-005）

- **Decision**:
  - `vtk_legacy.zig` に `ParseOptions = struct { max_threads: u32 = 1 }` と `parseVtkLegacyWithOptions` を追加する。`DatasetSequence.loadStepMeshWithOptions` から内部設定 `LoaderPerfConfig.parse_threads`（既定値: `0` = `min(std.Thread.getCpuCount() catch 1, 8)`、単体テストや CLI 単発で 1 スレッド固定にしたい箇所は `1` 指定可能）を渡す。
  - 要素数がしきい値（`262,144` 要素）未満のセクションはスレッド起動オーバーヘッドを避けて 1 スレッドで処理する。
  - しきい値以上の BINARY `POINTS`・全三角形 `POLYGONS`・`SCALARS` では、事前確保した出力スライスを固定チャンクに分割して `std.Thread.spawn` で並列変換する。各ワーカーは自分の担当スライスだけに書き、エラー（`InvalidNumber` / `InvalidCellIndex` / `NonTriangleCell`）が出たら自分の `ChunkResult` に記録して終了する。親スレッドは **起動に成功した全スレッドを必ず `join()` した後** で `ChunkResult` を先頭チャンク順に検査する。
- **Rationale**: チャンク順にエラーを集約するため、何スレッドで実行しても返るエラー種別が決定的になり、途中で `try` 抜けして未 `join` スレッドがスタックフレームや解放済みメモリを触る事故が起きない。
- **Alternatives considered**: 常時スレッドプールをプロセス起動時に立ち上げる案。憲章 IV（0.2 秒起動・CLI ファースト）に悪影響を与える恐れがあるため、大きな BINARY セクションを読むときだけ（または Studio の worker 内だけ）使う形にする。

---

## 5. 鍵の外での解析と入力バイト列の寿命保証（FR-009）

- **Decision**: `DatasetSequence` からロック中に軽量に取り出せ、ロック解放後に安全にバイト列を読める `StepInputHandle` を導入する。
  - `EntrySource.disk_path`: ロック中にパス文字列（と `MeshFormat`）だけを複製してロックを放し、ロックの外で `MappedFile.open`（`.gz` なら展開）して解析する。
  - `EntrySource.zip_entry` / `tar_entry` / `owned_bytes`: アーカイブや展開済み単一 `.gz` のバッキングメモリを原子参照カウント付きの `SequenceBacking`（`ref_count: std.atomic.Value(u32)`）で保持する。worker はロック中に `backing.retain()` とエントリ情報（値コピー）だけを取得してロックを放し、ロックの外で ZIP 展開・解析を行い、終わったら `backing.release()` する。
- **Rationale**:
  - どの入力形式（単一ファイル、連番フォルダ、`.pvd`、`.zip`、`.tar`、`.tar.gz`、`.vtk.gz`）でも、I/O・解凍・解析のすべてが `StudioLoader.mutex` の外へ出る。
  - 解析中に画面スレッドが `removeAt`（レイヤー削除）や `replaceSeq`（`reload`）を呼んで `DatasetSequence.deinit()` を走らせても、`SequenceBacking` は `ref_count` が 0 になるまで `munmap` / `free` されないため、use-after-free が構造的に起きない。かつ 500MB の入力バイト列を余分にコピーする必要もない。
- **Alternatives considered**: ロックの中で `openStepBytes` の結果を丸ごと `gpa.dupe` してロックを放す案。500MB の余分な確保と `memcpy` がロックの中で走るため、メモリも鍵保持時間も悪化するので採らない。

---

## 6. F-004（画面スレッドの鍵なしアクセス）の完全解消とロック順序（FR-006・FR-009）

- **Decision**:
  1. worker が `StudioLoader.mutex` を握る区間を、I/O・解析・法線・三角形化・断面計算を含まない **2 回の極短クリティカルセクション**（① 要求スナップショット取得＋キャッシュ照会、② 世代確認＋キャッシュ登録＋`raw_bbox`/`stats` 反映）だけに限定する（各 1ms 未満）。
  2. そのうえで、画面スレッドが `loader.layers` を読み書きする全箇所（`takeRenderedResult`、UI アクション処理、毎フレームの `setGlobalStep` / `syncLiveSlotAppearances` / `layer_rows.refresh` 等）を `loader.mutex` で保護する（または `takeRenderedResult` とフレーム描画用のスナップショット読み出しを 1 回のロックにまとめる）。
  3. **デッドロック防止のロック順序規約**: `StudioLoader.mutex` と `PlaybackController.mutex` は **原則ネストしない**（`ctrl.playbackSnapshot()` 等を先に呼んで値を取り出してから `loader.mutex` を取る。やむを得ず連続する場合は必ず `loader.mutex` → `ctrl.mutex` の一方向のみとし、逆順を禁止する）。
- **Rationale**: worker が解析中に鍵を持たなくなるため、画面スレッドが毎フレーム鍵を取っても待ち時間はマイクロ秒〜数ミリ秒以下に収まり、画面停止を起こさずに F-004 の全箇所を一掃できる。

---

## 7. Quint モデルの方針（FR-007）

- **Decision**: 過去の spec のモデル（`002/playback.qnt`・`005/layer_sync.qnt`・`012/reload.qnt` を含む既存 8 モデル）は経緯として書き換えずそのまま通ることを確かめ、`015` のフォルダに新規モデル `specs/015-fast-playback/fast_playback.qnt` を作成して検証する。
- **Rationale**:
  - `012`（`reload.qnt` 23〜25 行目、`012/research.md` 3.2 節）では「worker が読み込み中ずっと `loader.mutex` を握るため、層ごとの世代番号 `seq_gen` は不要で `epoch` だけで足りる」ことを証明していた。
  - `015` では worker が鍵を放して解析するため、解析中に `reloadReplace`（`replaceSeq`）が割り込むと、`epoch` が進む前や先読み完了時に古い世代のメッシュが新しい世代の同じ `local_step` としてキャッシュに入る経路が生まれる。これを防ぐには層ごとの単調増加世代番号 `seq_gen: u64` が必須になる。
  - `fast_playback.qnt` では worker の動きを `workerSnapshot`（鍵内）→ `workerParse`（鍵外：`reload`・`removeLayer`・`selectStep` が割り込み可能）→ `workerCommit`（鍵内で `layer_id`・`seq_gen` 検査）に分割し、さらに `StepLruCache` のヒット/追い出しと 1 ステップ先読み（`prefetchStart` / `prefetchFinish` / `prefetchAbort`）を含めて、古い世代のキャッシュ汚染ゼロ・古い表示ゼロ・ステップ境界不変条件をモデル検査する。

---

## 8. 共有メッシュ `SharedMesh`・複数ステップ LRU キャッシュ・再利用（FR-010・FR-011・FR-012）

### 8.1 不変 `SharedMesh` と非破壊スカラー投影
- **Decision**: 解析直後の `SoaMesh` を原子参照カウント付きの `SharedMesh` に包み、構築後は `SoaMesh` を一切書き換えない。スカラー選択（`active_scalar_idx`）は `SoaMesh.scalarsMut()` を上書きする代わりに、次の非破壊ビュー `ScalarView` として扱う：
  - `null`（既定）: `mesh.scalars()` を借用（追加確保 0）
  - `.point` フィールド: `mesh.scalar_fields.items[idx].values` を直接借用（追加確保 0）
  - `.cell` フィールド: 頂点平均した `[]f32` を独立バッファとして生成して `LayerCommitEntry` に持たせる。
- **Rationale**: これにより `cloneSoaMesh`（約 402ms・約 511MB）が不要になるだけでなく、名前付きスカラーから既定スカラー（`null`）へ戻したときの再解析すら不要になる。既存の `LayerStepCache` は `McpServer`（シングルスレッド）の互換維持のため残し、Studio の非同期ローダは `StepLruCache` + `SharedMesh` を使う。

### 8.2 静的セル同一判定と `SharedIndexBuffer`
- **Decision**: 断面オフ時、worker は鍵の外で三角形化（`extractRenderTriangles`）と法線計算（`computeVertexNormalsWithTriangles`）と明示線抽出を行う。その際、同一レイヤー・同一 `seq_gen` の直前メッシュが存在すれば、① 頂点数・セル数・接続配列長の一致を確認したのち、② `cell_types`・`cell_offsets`・`cell_connectivity` の 3 スライスを `std.mem.eql` で完全一致比較する（両方とも `all_triangles == true` の場合は `cell_types` と `cell_offsets` が頂点数・セル数から一意に決まるため `cell_connectivity` の `std.mem.eql` のみで完全一致が保証される）。一致すれば一意な `topology_id: u64` を持つ `SharedIndexBuffer` を `retain()` して共有し、GPU スロット側も `uploaded_topology_id == topology_id` なら `index_buf` の転送を省略する。
- **Rationale**: ハッシュ衝突による不正添字参照リスクがゼロであり、180MB の `memcmp` は数 ms で終わるため、三角形化（約 118ms）と `index_buf` 転送（180MB）の両方を安全に省ける。

### 8.3 複数ステップ `StepLruCache` と領域再利用プール
- **Decision**: `StudioLoader` 全体で 1 つのバイト上限付き `StepLruCache`（既定上限 `2.0 GiB`）を持つ。キーは `(layer_id, seq_gen, local_step)`。複数レイヤーを開いた場合も合計メモリが 1 つの上限で管理される。4.5GiB 環境で GPU バッファ（ダブルバッファ時 約 1.25GiB）と解析作業領域（約 0.8GiB）を除いた残りとして `2.0 GiB` を既定にする。さらに、追い出されて `ref_count == 0` になった大容量バッファ（頂点・法線配列）を 1 ステップ分だけ `MeshScratchPool`（上限の枠内）に保持して次ステップの確保に再利用できるようにし、OS への返却→再 `mmap` によるゼロクリアページフォールトを抑える。

### 8.4 fence ベースの GPU スロット転送（`vkDeviceWaitIdle` 廃止）
- **Decision**:
  - `GpuBuffer` に `capacity: c.VkDeviceSize` を足し、必要サイズ以上の既存 `HOST_VISIBLE | HOST_COHERENT` バッファがあれば `vkFreeMemory` / `vkAllocateMemory` せずに再利用する。
  - `VkContext` に退役バッファ待機リスト（またはスロットごとの 2 面バッファ）を持たせ、スワップチェーン描画の `in_flight_fence` が未完了（`VK_NOT_READY`）の間は直前フレームが参照中のバッファを壊さずに待機リストへ退避し、fence 完了確認済み（`VK_SUCCESS`）の空きバッファを再利用して書き込む。これにより Studio の再生アップロードから `vkDeviceWaitIdle` を無くす。
  - CLI / MCP / 書き出しの単発オフスクリーン経路（`uploadSoaMesh` / `uploadSoaMeshToSlot`）は既存の呼び出し契約をそのまま維持し、Studio は `uploadPreparedMeshToSlot` を呼ぶ。

---

## 9. 1 ステップ先読み（FR-013）

- **Decision**: worker が要求 `req` をコミットした直後、`enable_prefetch == true`・再生中・未キャンセル・対象ステップ未キャッシュ・かつ「直近ステップのメモリ量 × 2 ≤ `lru_budget_bytes`」のときに限り、次の 1 ステップを鍵の外で解析して `StepLruCache` に入れる（`PlaybackController` への描画コミットはしない）。途中で `workerShouldAbort(req.epoch)` が真になったら即中断する。既定値はベンチマークと 500MB / 中規模データ双方の実測を見て `true`（上限超過時は自動抑制されるため安全）を第 1 候補とし、実測後に確定記録する。
- **Rationale**: 新しいスレッドをもう 1 本増やさず既存の Studio worker の空き時間を使うため、スレッド競合が増えず、シーク時は `epoch` 監視だけで即座に最新要求へ切り替えられる。

---

## 10. ThreadSanitizer の確認方針（FR-008）

- **Decision**: `build.zig` に `-Dsanitize-thread=true` オプション（テストモジュールの `.sanitize_thread = true`）を追加する。まず Vulkan ドライバ（`llvmpipe` の JIT スレッド等）をロードしないヘッドレス並行テスト（`StudioLoader` + `PlaybackController` + `StepLruCache` のマルチスレッド負荷テスト）を TSan 有効で実行し、続けて Vulkan 込みの `studio` テストでも動作可否を確認して `tasks.md` に記録する。
- **Rationale**: `dlopen` される外部 C/C++ ドライバ（Mesa/LLVM）が TSan 非計装で偽陽性やクラッシュを出す場合でも、ZiVRA 自身のスレッド同期コード（F-004 修正箇所すべて）を確実に TSan で検査できる。
