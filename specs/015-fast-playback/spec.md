# Feature Specification: 再生を速くする

**Feature Branch**: `015-fast-playback`
**Created**: 2026-12-19
**Status**: Draft
**Input**: [backlog.md](file:///home/kitamura/projects/p3/specs/backlog.md) の「実施する feature の分け方」の `015 再生を速くする`。大きな時系列データ（500MB 級の legacy BINARY VTK）の読み込みと再生を速くし、複数ステップの LRU キャッシュを足し、併せて F-004（画面スレッドの鍵なしアクセス）を直す。1 つの feature として段 1（計測・安全網・解析と局所処理の高速化）と段 2（スレッド・メモリ・LRU キャッシュ・GPU 転送の再構成）に分けて進める。読み込みのスレッド数・キャッシュ上限・先読み切り替えは内部構成にとどめ、GUI の環境設定には出さない（`019` の範囲）。

## 背景と調べたこと（`specs/backlog.md` と現行コードの突合）

- 500MB・1,600 万点・1,500 万三角形の legacy BINARY VTK（`llvmpipe`・013 `tasks.md` の記録）では 1 ステップ約 3.02 秒（解析 1.02 秒、写し 0.28 秒、描画 1.59 秒、`StudioLoader.mutex` の待ち 0.71 秒）。
- improve-code の試作測定（Zig 0.17.1・ReleaseFast・14 コア・WSL2・ページキャッシュ上・7 回の中央値）では解析 1,322ms（`013` 記録 1.02 秒との差は未確認）、`cloneSoaMesh` 402ms、法線計算 440ms。
- [studio_host.zig](file:///home/kitamura/projects/p3/src/studio/studio_host.zig#L680-L832) で worker が解析・写しの間ずっと `StudioLoader.mutex` を保持しているため、画面スレッドが `confirmGpuKey` 等で最大 0.71 秒ほど待たされる。
- 画面スレッドが `loader.mutex` を取らずに `loader.layers` を読み書きしている箇所が、`uploaded_step`・`global_step`（`:9970`・`:9985`・`:10104`）だけでなく、`active_scalar_idx`（`:10068`）、`comparison`、`raw_bbox` / `stats`（`layer_rows.refresh`・`syncLiveSlotAppearances`・`unionVisibleShiftedBBox`）、各種 UI アクション処理（`:2283`〜`:2723`）にも広がっている（F-004）。鍵を足すだけで直すと画面が最大 1.4 秒ほど止まるため、解析を鍵の外へ出す変更と同時に整理する必要がある。
- [dataset_sequence.zig](file:///home/kitamura/projects/p3/src/mesh/dataset_sequence.zig#L704-L716) の `loadStepMesh` は `mmap` スライス等を参照するため、鍵の外で解析する際は、解析中にレイヤー削除（`munmap`）や `reload` が起きても入力バイト列が解放されない寿命保証が不可欠。なお、同じ worker ロック内にある `scanTimeSources`（［時間の候補を探す］の全ステップ走査）の高速化は `016` の範囲。
- 現行の [vtk_legacy.zig](file:///home/kitamura/projects/p3/src/parse/vtk_legacy.zig#L553-L896) はビッグエンディアン値の 1 要素ずつの変換・分岐・容量確認が重い。試作で一括読み出し経路にすると解析 1,322ms → 約 360ms（`POINTS` 146・`POLYGONS` 169・`SCALARS` 44）。ただし `POINTS` と `POINT_DATA` の `SCALARS` は非有限値（NaN/Inf）を `error.InvalidNumber` にする一方、`CELL_DATA` の BINARY `SCALARS` は非有限値を許容している仕様差を壊してはならない。
- [soa_mesh.zig](file:///home/kitamura/projects/p3/src/data/soa_mesh.zig#L850-L860) の `computeVertexNormals` と [vk_context.zig](file:///home/kitamura/projects/p3/src/render/vk_context.zig#L1121-L1127) の `uploadSoaMeshToSlot` で `extractRenderTriangles` が 2 回走っている（試作で法線 440ms → 251ms）。また `uploadSoaMesh` / `uploadSoaMeshToSlot` は Studio だけでなく CLI（[commands.zig](file:///home/kitamura/projects/p3/src/cli/commands.zig#L1388)）・MCP（[server.zig](file:///home/kitamura/projects/p3/src/mcp/server.zig#L1903)）・書き出し（[frame_render.zig](file:///home/kitamura/projects/p3/src/media/frame_render.zig#L171)）からも呼ばれ、三角形以外に明示線とワイヤーフレーム辺のインデックスも扱っている。
- 現行の `LayerStepCache`（[layer_manager.zig](file:///home/kitamura/projects/p3/src/mesh/layer_manager.zig#L274-L344)）はレイヤーごとに 1 ステップしか保持しない。複数ステップの LRU キャッシュに拡張すれば、上限に収まる時系列データの 2 周目以降のループ再生で再解析をゼロにできる。
- `llvmpipe` では描画（1.59 秒）が律速だが、GPU 搭載 PC の実測が無いため描画・頂点バッファのメモリ種別見直しは保留（`015` の対象外）。

## Clarifications

### Session 2026-12-19

- Q: 段 1・段 2 は feature を分けるか？ → A: 1 つの `015-fast-playback` として進め、タスク・PR を段 1 / 段 2 に分ける。
- Q: 読み込みスレッド数と時系列キャッシュの上限は GUI の環境設定まで含めるか？ → A: 含めない。内部構成（既定値と内部の指定口・ベンチマーク/テスト用指定）にとどめ、GUI からの設定は `019 環境設定` で扱う。
- Q: 時系列キャッシュの上限は、複数ステップの LRU キャッシュを新設するか、1 ステップ＋先読みの上限管理にとどめるか？ → A: 複数ステップを保持する LRU キャッシュを足し、バイト上限で管理する。
- Q: worker ロック内の `scanTimeSources`（［時間の候補を探す］全ステップ走査）はどう扱うか？ → A: [backlog.md](file:///home/kitamura/projects/p3/specs/backlog.md#L136) のとおり `016` の範囲とし、`015` では対象外（現状維持）とする。
- Q: 頂点バッファのメモリ種別選び直し・描画高速化・面ごとの陰影変更は？ → A: `015` には入れない（[backlog.md](file:///home/kitamura/projects/p3/specs/backlog.md) の決定どおり）。

## User Scenarios & Testing *(mandatory)*

### User Story 1 — 再生 1 ステップの内訳を 3 OS 共通の手順で再現性高く測れる（Priority: P1 / 段 1）

開発者が、外部スクリプト言語に頼らず Zig のビルドステップから 500MB 級の legacy BINARY VTK データを `.gitignore` 対象の `tmp/` 配下に生成し、1 ステップの内訳（解析・法線・三角形化・写し/共有・転送等）を同じ条件で測れる。

**Why this priority**: 高速化の前後比較と、013 の記録（1.02 秒）と試作（1.32 秒）の差を確認するための土台になるため。

**Independent Test**: `zig build` のデータ生成・ベンチマーク手順を `ReleaseFast` で流すと、`tmp/` 配下にデータが生成され、各工程の時間（中央値を含む）が出力される。

**Acceptance Scenarios**:

1. **Given** クリーンなチェックアウト、**When** `zig build` のベンチマーク用ステップを実行する、**Then** リポジトリの追跡対象を汚さずに `tmp/` 配下へ基準データを生成し、解析・法線・三角形化・コピー/共有等の内訳時間が数値で出力される。
2. **Given** 変更前後の計測、**When** ページキャッシュを温めた状態で 7 回測定の中央値を比較する、**Then** 工程ごとの改善量と退行有無を判定できる。

---

### User Story 2 — legacy BINARY VTK を今と同じ結果・同じエラー仕様のまま速く読める（Priority: P1 / 段 1）

利用者が大きな legacy BINARY の `POLYDATA` 時系列を開いて再生（または CLI / MCP で処理）すると、読み込む結果（座標・セル・スカラー・法線・エラー種別）は従来と一致したまま、解析と法線計算の待ち時間が短縮される。

**Why this priority**: 出力の正しさを壊さずに worker や CLI バッチ処理の律速部分を大きく削れるため（試作で解析 3.6 倍、法線 1.75 倍）。

**Independent Test**: 参照実装（現行の 1 要素ずつ読む経路）と高速パスを、乱数生成した BINARY `POLYDATA`（三角形のみ・混在・`POINT_DATA`/`CELL_DATA` の NaN・範囲外添字・途中切れ）で突き合わせるテストと、ベンチマークの前後比較を通す。

**Acceptance Scenarios**:

1. **Given** 三角形のみで構成された legacy 4.x 形式 BINARY `POLYDATA`（`float`/`double`）、**When** 高速パスで読み込む、**Then** 参照実装と同一のメッシュデータ・法線が得られる（法線はバイト単位で一致）。
2. **Given** 三角形以外が混ざった `POLYGONS`、VTK 5.x（`OFFSETS`/`CONNECTIVITY`）、ASCII、または対象外の型・成分構成、**When** 読み込む、**Then** 既存経路へ安全にフォールバックし、参照実装と同一の結果が得られる。
3. **Given** `POINTS` または `POINT_DATA` の `SCALARS` に非有限値（NaN/Inf）が含まれる入力、範囲外添字、または途中で切れた入力、**When** 読み込む、**Then** パニックやメモリ破壊を起こさず従来と同じ種類のエラー（`InvalidNumber`・`InvalidCellIndex`・`TruncatedFile` 等。検出順の差は許容）を返し、`CELL_DATA` の BINARY `SCALARS` の非有限値は従来どおり許容する。
4. **Given** 並列解析を有効にした状態（内部構成でスレッド数を指定可能）、**When** 正常データまたは途中でエラー/OOM になるデータを読み込む、**Then** 正常時は 1 スレッド時と同一の結果が得られ、異常時も全ワーカースレッドの終了を待ってからリーク・デッドロックなくエラーを返す。

---

### User Story 3 — 読み込み中も画面スレッドが長く止まらず、データ競合も解放後参照も起きない（Priority: P1 / 段 2）

利用者が大きな時系列を再生しながらカメラ操作・スライダー操作・レイヤー追加/削除・再読み込みを行っても、解析のために画面スレッドが長時間ブロックされず、また画面スレッドと worker スレッドの間でデータ競合（F-004 全箇所）や解放済みメモリの参照が起きない。

**Why this priority**: 現状は `confirmGpuKey` 等で最大 0.71 秒待たされ、F-004 の鍵なし読み書きも複数残っているため。

**Independent Test**: Quint モデル（`playback.qnt`・`layer_sync.qnt`・`reload.qnt`）の検証と、読み込み中にシーク・レイヤー削除・`reload`・表示設定変更を同時実行するテスト（動作環境が許せば ThreadSanitizer つき）を通す。

**Acceptance Scenarios**:

1. **Given** worker が大きなステップを解析中、**When** 画面スレッドが描画・UI 操作・`confirmGpuKey` を実行する、**Then** 解析の間ずっと `StudioLoader.mutex` を待たされることがなく、500MB データ読み込み中でも画面スレッドの鍵待ちが短い差し替え区間（最大 50ms 以下）に収まる。
2. **Given** worker が鍵の外で解析している最中、**When** 画面スレッドでそのレイヤーの削除（`removeLayer`）または再読み込み（`reload`）が起きる、**Then** 解析中の入力バイト列は解析が終わるまで解放されず（use-after-free しない）、再ロック時にレイヤー ID と世代番号の不一致を検知して古い結果を破棄する。
3. **Given** 画面スレッドと worker スレッドが同時に動いている、**When** `loader.layers` 配下の全状態（`uploaded_step`・`global_step`・`active_scalar_idx`・`comparison`・`raw_bbox`・`stats` 等）を参照・更新する、**Then** 明文化した不変条件とロック（またはスレッド専有状態の分離）に従い、データ競合が一切起きない（F-004 完全解消）。

---

### User Story 4 — 共有メッシュ・複数ステップ LRU キャッシュ・領域再利用で再生が軽くなる（Priority: P2 / 段 2）

利用者が時系列を再生すると、断面オフ時の毎ステップの丸ごとコピー（`cloneSoaMesh`）が無くなり、キャッシュ上限に収まるデータは 2 周目以降のループ再生で再解析ゼロになり、大きなデータでもバッファ再利用・静的セルのインデックス再利用・fence ベースの GPU 転送によりページフォールトと待機が減る。

**Why this priority**: `cloneSoaMesh`（約 402ms・約 511MB/ステップ）の廃止と LRU キャッシュ・領域再利用は再生速度に直結し、先読みの前提にもなるため。

**Independent Test**: 共有メッシュの参照カウント・非破壊性（`applyActiveScalar` 等）のテスト、LRU キャッシュのヒット/追い出し/上限テスト、静的セル同一判定のテスト、CLI/MCP/書き出し経路の回帰テスト、Vulkan 検証レイヤつきの再生テストを通す。

**Acceptance Scenarios**:

1. **Given** 断面オフで読み込み済みメッシュがキャッシュと描画パイプラインから共有参照されている、**When** アクティブスカラーを切り替える、**Then** 共有中のメッシュを破壊せず新しいスカラー配列（または非共有コピー）を使い、全参照が外れるまで解放しない。断面オン時は `plane_slice.sliceMesh` が生成したメッシュをコピーせずそのまま受け渡す。
2. **Given** 時系列キャッシュのバイト上限に全ステップが収まるデータ、**When** ループ再生で 2 周目に入る、**Then** LRU キャッシュから供給され、`loadStepMesh` の再解析回数が 0 になる。上限を超える大きなデータでは最も古い未使用エントリから追い出され、上限を超過しない。
3. **Given** 断面オフで前ステップとセル構成が完全一致する次ステップへ進む、**When** worker で描画準備を行う、**Then** 高速棄却＋バイト列完全一致（`std.mem.eql`）を確認したうえで三角形インデックスバッファを使い回し、Studio 以外の呼び出し元（CLI / MCP / 書き出し）やワイヤーフレーム・明示線の描画も壊さない。
4. **Given** Studio で GPU 転送が連続する、**When** フレームを描画・更新する、**Then** 転送ごとの `vkDeviceWaitIdle` 呼び出しをやめ、描画フレームの fence で読み終わりを確認したバッファ領域を再利用する。

---

### User Story 5 — 1 ステップ先読みを試して有効性と既定値を判断できる（Priority: P3 / 段 2）

メモリ削減と LRU キャッシュ導入（US4）の完了後、内部構成で 1 ステップ先読みを動かして再生し、シーク・再読み込み・レイヤー削除時のキャンセルを含めて安全に動くことと、速度・メモリ上限（4.5GiB 目安）の釣り合いを実測して既定値を決める。

**Why this priority**: 先に共有化・再利用・LRU 上限管理を入れて初めて 4.5GiB の枠内で安全に先読みを試せるため。

**Independent Test**: Quint モデルで先読みとキャンセルの安全性を検証し、再生・シーク・LRU 上限との協調テストとベンチマーク比較を行う。

**Acceptance Scenarios**:

1. **Given** 先読みが有効で次のステップをバックグラウンド解析中、**When** 利用者が別ステップへシーク、再読み込み、またはレイヤー削除を行う、**Then** 不要になった先読み要求/結果はキャンセルまたは破棄され、画面には要求したステップだけが表示される。
2. **Given** 現在ステップだけでキャッシュ上限の大半を占めるデータ、**When** 先読み可否を判定する、**Then** 上限を超過する無理な先読みを抑制する（または不要な過去エントリを先に解放しても入らない場合は先読みしない）。

---

### Edge Cases

- **解析中にレイヤー削除（`removeLayer`）または `reload` が発生**: 入力バイト列は解析完了まで有効に保たれ、再ロック時に世代・レイヤー ID 不一致で結果を安全に破棄する。
- **セル同一判定で頂点数やハッシュだけ一致して中身が異なるデータ**: ハッシュのみの一致判定を禁止し、必ず `cell_types`・オフセット・`cell_connectivity` の完全一致（`std.mem.eql`）を確認するため、不正インデックスは絶対に再利用されない。
- **三角形以外が 1 つだけ混ざった `POLYGONS`**: 高速パスを中断して既存経路へ戻る（または事前検査で分岐する）ことで、参照実装と同じ結果にする。
- **極端に小さいデータ・0 頂点・0 セル**: 並列解析の分割、法線計算、バッファ再利用でゼロ除算・範囲外アクセスしない。
- **単一スレッド指定（スレッド数 = 1）**: スレッド生成を行わず決定的に動く。
- **キャッシュ上限より 1 ステップ自体が大きい場合**: 現在表示に必要なステップは必ず読み込み・表示でき、過去ステップの保持と先読みだけを行わない（デッドロックや無限追い出しにならない）。
- **ワイヤーフレーム切り替え時・明示線のみのデータ（点群/線メッシュ）**: `extractRenderLines` の明示線およびワイヤーフレーム辺の生成・再アップロード（`setSlotRepresentation`）が従来どおり動く。
- **ThreadSanitizer が Zig 0.17.1 のこのコードで動かない場合**: 原因を `tasks.md` に記録し、Quint 検証と並行ストレステスト（反復実行）で代替する。
- **3 OS クロスビルド（憲章 VI）**: Linux / Windows / macOS の 5 ターゲットすべてでビルドが通る（OS 固有 API を直に呼ばず Zig `std` を使う）。

## Requirements *(mandatory)*

### Functional Requirements

#### 段 1: 計測・安全網・解析と局所処理の高速化
- **FR-001（Zig 製ベンチマークとデータ生成）**: 外部スクリプト言語に依存せず `build.zig` のステップから 500MB 級の基準 legacy BINARY `POLYDATA` を `.gitignore` 対象の `tmp/` 配下に生成し、1 ステップの内訳（解析・法線・三角形化・写し/共有等）を計測できるようにしなければならない（MUST）。
- **FR-002（参照実装と等価性テスト）**: 高速化前の 1 要素ずつ読む legacy BINARY 読み取り処理を参照実装としてテスト内に残し、乱数生成データ（三角形のみ・混在・`POINT_DATA`/`CELL_DATA` の NaN・範囲外添字・途中切れ）で高速パスとの結果・エラー種別の一致を検証しなければならない（MUST）。
- **FR-003（legacy BINARY 一括読み出し高速パス）**: `src/parse/vtk_legacy.zig` にビッグエンディアン変換を含む `POINTS`・`SCALARS`・（legacy 4.x 形式で全セル 3 頂点時の）`POLYGONS` の高速パスを追加し、条件外（ASCII、混在セル、VTK 5.x `OFFSETS`/`CONNECTIVITY`、対象外データ型等）は既存経路へフォールバックしなければならない（MUST）。`POINTS` および `POINT_DATA` `SCALARS` の非有限値エラー（`error.InvalidNumber`）と、`CELL_DATA` BINARY `SCALARS` の非有限値許容の仕様を厳密に維持しなければならない（MUST）。
- **FR-004（二重三角形化の解消）**: `src/data/soa_mesh.zig` の `computeVertexNormals` が生成済み三角形インデックスを受け取れるようにし（既存シグネチャまたはラッパとの互換を維持）、転送経路での二重三角形化を無くさなければならない（MUST）。法線結果はバイト単位で従来と一致しなければならない（MUST）。
- **FR-005（解析のマルチスレッド化と内部設定）**: 高速パス導入後、`POINTS` 等の解析を複数スレッドに分割できるようにし、読み込みスレッド数を内部構成（既定値＋ベンチマーク/テスト用指定）として持たなければならない（MUST）。いずれかのスレッドでエラーや OOM が起きた場合も全スレッドを合流させてからメモリリークなくエラーを返さなければならない（MUST）。GUI の環境設定には出さない。

#### 段 2: スレッド・メモリ・LRU キャッシュ・GPU 転送の再構成
- **FR-006（全共有状態の棚卸しと不変条件の明文化）**: `StudioLoader` と `loader.layers` 配下の全フィールド（`uploaded_step`・`global_step`・`active_scalar_idx`・`comparison`・`raw_bbox`・`stats`・レイヤー配列・共有メッシュ・世代番号）について、画面スレッドと worker スレッドの所有権・ロック規約・不変条件を設計文書に書き出さなければならない（MUST）。
- **FR-007（Quint モデル作成・検証）**: 憲章 III と過去 spec 保全の運用に従い、既存の [playback.qnt](file:///home/kitamura/projects/p3/specs/002-viewer-studio/playback.qnt)・[layer_sync.qnt](file:///home/kitamura/projects/p3/specs/005-simulation-comparison/layer_sync.qnt)・[reload.qnt](file:///home/kitamura/projects/p3/specs/012-bugfix-and-reload/reload.qnt) がそのまま通ることを維持したうえで、鍵の外での解析・世代検証による差し替え・LRU キャッシュ・先読みとキャンセルを統合した新規モデル `specs/015-fast-playback/fast_playback.qnt` を作成し、検証を通さなければならない（MUST）。
- **FR-008（ThreadSanitizer 確認）**: `studio` のテストを ThreadSanitizer つきで実行できるか確認し、動作すれば実行してデータ競合ゼロを確認する（できない場合は理由と並行ストレステスト結果を `tasks.md` に記録する）（MUST）。
- **FR-009（解析の鍵外移動・入力寿命保証・F-004 完全解消）**: `src/studio/studio_host.zig` の読み込み処理で、レイヤー削除や `reload` が並行して起きても解析中の入力バイト列が解放されない寿命保証（鍵外でのファイルオープン、またはマッピング/展開バッファの延命・所有）を設けたうえで、鍵の外で解析し、短い鍵の中でレイヤー ID と世代番号を再検証して結果を反映しなければならない（MUST）。同時に `loader.layers` に対する画面スレッドの鍵なしアクセス（F-004 全箇所）をロック保護または状態分離によって完全に解消しなければならない（MUST）。なお `scanTimeSources` の全ステップ走査高速化は `016` の範囲とし、本 feature では対象外とする。
- **FR-010（参照カウントによる共有メッシュ）**: 断面オフ再生時の `cloneSoaMesh` による丸ごとコピーを廃止し、読み込んだメッシュを参照カウントで共有しなければならない（MUST）。共有中のメッシュを破壊的に書き換えてはならず、`applyActiveScalar` 等でスカラーを切り替える際は共有中なら非破壊（別スカラーバッファまたはコピーオンライト）で扱わなければならない（MUST）。断面オン時は `plane_slice.sliceMesh` の生成メッシュをコピーせず移動する。
- **FR-011（法線・三角形化の worker 移管、静的セル再利用、非 Studio 互換）**: Studio の断面オフ経路では法線計算と三角形化を worker スレッドへ移し、前ステップとセル構成が一致する場合（高速棄却＋`cell_types`/オフセット/`cell_connectivity` の `std.mem.eql` 完全一致が必須）は三角形インデックスバッファを使い回さなければならない（MUST）。CLI / MCP / 書き出しなど worker を通らない `uploadSoaMesh` / `uploadSoaMeshToSlot` 呼び出し元、および明示線・ワイヤーフレーム辺の描画は従来どおり動作しなければならない（MUST）。
- **FR-012（複数ステップ LRU キャッシュ・領域再利用・fence ベース GPU 転送）**: 従来の 1 ステップ `LayerStepCache` を複数ステップ保持可能な **LRU キャッシュ** に拡張し、内部構成のバイト上限（再利用バッファ・先読み分と合わせて 4.5GiB 目安の範囲内）を超えないよう古い未使用ステップを追い出さなければならない（MUST）。ただし単一ステップが上限を超える場合でも現在表示ステップの読み込みは妨げない。併せてステップ間の大きな作業領域の再利用でページフォールトを減らし、Studio のスワップチェーン描画経路での GPU 転送は毎回の `vkDeviceWaitIdle` をやめてフレームの fence で読み終わりを確認してからバッファを再利用しなければならない（MUST）。GUI の環境設定には出さない。
- **FR-013（1 ステップ先読みの試行）**: FR-010・FR-012 の完了後、内部構成で切り替え可能な 1 ステップ先読み（シーク・`reload`・削除時のキャンセルと LRU 上限協調付き）を実装・検証し、実測結果に基づいて既定値（有効/無効）を決定して記録しなければならない（MUST）。
- **FR-014（仕様台帳と backlog の更新）**: 実装完了時に [specs/current/spec.md](file:///home/kitamura/projects/p3/specs/current/spec.md) への外部仕様影響がないことを確認（必要な注記があれば反映）し、[backlog.md](file:///home/kitamura/projects/p3/specs/backlog.md) の該当候補に `015` と実施日を書き足さなければならない（MUST）。

### Key Entities

- **共有メッシュ（参照カウント付きメッシュハンドル）**: 頂点座標・セル接続・スカラー・事前計算済み法線/インデックス（任意）を保持し、LRU キャッシュと描画コミットの間でコピーせず共有される不変データ単位。
- **複数ステップ LRU キャッシュ**: レイヤー（またはローダ全体）の時系列ステップをバイト上限内で保持し、直近参照順に管理・追い出しを行うキャッシュ。単一巨大ステップ時は現在ステップのみを通す。
- **読み込みスナップショット / 世代**: worker が鍵の外へ出る前に確保する「レイヤー ID・列の世代番号・対象ステップ・寿命が保証された入力データ」。再ロック時に世代が変わっていれば結果を破棄する。
- **内部読み込み設定**: 読み込みスレッド数、LRU キャッシュ上限（バイト）、先読みの有効/無効を保持する内部設定構造体（GUI 非公開）。

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: 同一環境・500MB 基準 legacy BINARY `POLYDATA`・`ReleaseFast`・ページキャッシュ温め後の 7 回中央値ベンチマークで、解析時間が変更前の **1/2 以下**（参考目標: 1 スレッド約 360ms 以下、並列化でさらなる短縮）になり、かつ小規模データ・ASCII・混在ポリゴンで有意な退行がないこと。
- **SC-002**: 転送経路での二重三角形化が解消され、法線計算結果が従来とバイト単位で完全一致すること。
- **SC-003**: 参照実装との乱数等価性テスト、CLI / MCP / 書き出しを含む既存の `zig build test`、`std.testing.fuzz`、`spirv-val`、`VK_LAYER_KHRONOS_validation` 検証がすべて通ること。
- **SC-004**: 新規の `fast_playback.qnt` および既存の `playback.qnt`・`layer_sync.qnt`・`reload.qnt` を含む全 Quint モデルの検証が通り、`loader.layers` への鍵なし競合アクセス（F-004 全箇所）がゼロになっていること。
- **SC-005**: 5 ターゲットのクロスビルド（`x86_64-linux`・`aarch64-linux`・`x86_64-windows`・`aarch64-macos`・`x86_64-macos`）がすべて通ること。
- **SC-006**: (a) 断面オフ再生時の `cloneSoaMesh` 全コピー回数が **0 回** になること、(b) LRU キャッシュ上限に収まる時系列データの 2 周目ループ再生での再解析回数が **0 回** になること、(c) 500MB ステップ読み込み中の画面スレッドの `StudioLoader.mutex` 最大待ち時間が **50ms 以下**（従来約 710ms）に収まり、実測値（メモリ使用量・各工程時間・先読み有無の比較）が `tasks.md` に記録されていること。

## Assumptions

- 本仕様では GUI の見た目や環境設定 UI、CLI/MCP の公開フラグ・JSON スキーマは変更しない（`018`・`019` と競合させない）。
- `llvmpipe` 環境では描画（約 1.59 秒）が律速するため、性能改善の合否判定は工程別の内訳時間・キャッシュヒット時の解析回数・鍵待ち時間・メモリ使用量で行う。
- データ生成・並列化・キャッシュ管理はすべて Zig 標準ライブラリのみで記述し、外部依存を追加しない（憲章 I・VI）。
- `015` 完了後、`017`（VTKHDF）・`018`（時刻とレイヤー）・`020`（描画とカラーマップ）がここで導入する共有メッシュ・LRU キャッシュ・スレッド不変条件を利用する前提。
