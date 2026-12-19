# Feature Specification: 017 VTKHDF の static mesh を読む

**Feature Branch**: `017-vtkhdf-static-mesh`（予定）
**Created**: 2026-12-20
**Status**: Draft（精査前）

> [!IMPORTANT]
> **精査前ドラフト**: 次のステップ（`plan.md` 作成・設計・実装）に進む前に、本仕様書の要件・エッジケース・未決事項（特に HDF5 依存の取り込み方針・対応データセット種別・クロスビルド方針）を必ず精査・確定すること。

---

## 背景と目的

時系列シミュレーションデータにおいて、点座標とセル接続が全ステップで変わらない（static mesh）にもかかわらず毎ステップ全ジオメトリを読み直すコストは大きい。VTKHDF 形式（`.vtkhdf` / `.hdf`）は時系列と static mesh を単一ファイルで表現でき、ParaView 5.13 以降でも標準的に使われている。

本 feature では VTKHDF 形式を読み込めるようにし、static mesh（点・セル不変）の時系列では 2 ステップ目以降に点・セルの再読み込みを省略してスカラー値のみを読み込むことで、大規模時系列の再生を高速化する（点・セルの共有は `015` の共有メッシュ基盤を活用する）。

---

## User Scenarios & Testing *(mandatory)*

### User Story 1 — 単一ステップおよび時系列の VTKHDF ファイルを開いて表示・再生できる（Priority: P1）

利用者が GUI・CLI・MCP から `.vtkhdf` ファイルを開いたとき、既存の VTK 形式と同様に 3D 表示・タイムステップ再生・スカラー切替・書き出しができる。

**Acceptance Scenarios**:
1. **Given** 単一ステップの VTKHDF（UnstructuredGrid または PolyData）ファイル、**When** ZiVRA で開く、**Then** 頂点・セル・PointData / CellData スカラーが正しく表示される。
2. **Given** 複数ステップと `Steps` グループを持つ時系列 VTKHDF ファイル、**When** ZiVRA で開く、**Then** 全ステップ数と時刻軸（`Values`）が認識され、シークおよび連続再生ができる。

### User Story 2 — static mesh の時系列では 2 ステップ目以降にスカラーのみを読み込む（Priority: P1）

点座標とセル接続がステップ間で変化しない VTKHDF 時系列を再生するとき、2 ステップ目以降で点座標・セル接続の再読み込みおよび再三角形化を省略し、変化したスカラー配列のみを読み込んで高速に切り替えられる。

**Acceptance Scenarios**:
1. **Given** `Steps` の点オフセット・セルオフセットが全ステップで不変（static mesh）な VTKHDF ファイル、**When** ステップ 0 からステップ 1 以降へ進める、**Then** 点座標・セル接続・三角形インデックスを再読み込みせず、新ステップのスカラー配列のみ読み込んで表示を更新する。
2. **Given** ステップ間で点座標やセル接続が変化する（dynamic mesh）VTKHDF ファイル、**When** ステップを進める、**Then** 通常の全読み込み経路にフォールバックし、誤って古いジオメトリを使い回さない。

### User Story 3 — 形式判別・エラー処理・既存形式との共存（Priority: P2）

拡張子またはファイル先頭マジックバイトで VTKHDF を判別し、未対応の HDF5 ファイルや破損ファイルに対して安全にエラーを返す。既存の legacy VTK / VTK XML / CSV / アーカイブ読み込みに回帰がない。

**Acceptance Scenarios**:
1. **Given** VTKHDF 仕様に準拠しない一般の HDF5 ファイルまたは途中切断ファイル、**When** 開く、**Then** パニックやクラッシュを起こさず、分かりやすいエラーを返す。
2. **Given** 既存の `.vtk` / `.vtu` / `.pvd` / `.zip` / `.tar.gz` / `.csv` ファイル、**When** 開く、**Then** 従来と同一の動作を維持する。

---

## Edge Cases

- **HDF5 の圧縮フィルタ・チャンク格納**: gzip（DEFLATE）やチャンク格納されたデータセットの扱い（対応範囲と未対応フィルタ時のエラーメッセージ）。
- **マルチパート / マルチブロック（`PartitionedDataSetCollection` 等）**: 初回対応スコープに含めるか、未対応エラーとするか。
- **時間軸の優先順位**: VTKHDF 内の `Steps/Values` を既定の時刻軸として扱い、既存のステップ順軸と切り替えられること。
- **クロスビルド（5 ターゲット）**: `x86_64-linux` / `aarch64-linux` / `x86_64-windows` / `aarch64-macos` / `x86_64-macos` すべてで依存ライブラリを含めてビルドできること。
- **ライセンス・配布サイズ**: HDF5 依存を追加する場合のライセンス表記および配布バイナリへの影響。

---

## Requirements *(mandatory)*

- **FR-001（形式判別と読み込み）**: VTKHDF ファイル（`.vtkhdf` 等）を判別し、`UnstructuredGrid` および `PolyData` の頂点・セル・PointData / CellData スカラーを読み込めること。
- **FR-002（時系列対応）**: VTKHDF の `Steps` メタデータから総ステップ数・各ステップの時刻値・ステップごとのオフセットを読み取り、既存のシーケンス操作（再生・シーク・時刻軸選択）に統合すること。
- **FR-003（static mesh のスカラー差分読み込み）**: ステップ間で点・セルのオフセットが変わらない場合、先行ステップの共有ジオメトリ・トポロジを再利用し、スカラーデータのみを読み込むこと。点・セルが変わるステップでは通常読み込みを行うこと。
- **FR-004（安全な異常系処理）**: 不正な HDF5 構造・未対応データセット型・範囲外オフセット・破損データに対し、メモリリークやパニックを起こさず解析エラーを返すこと。
- **FR-005（CLI / MCP / GUI 統合）**: GUI・CLI（`info` / 書き出し等）・MCP から既存形式と同様に VTKHDF を扱えること。

---

## Success Criteria *(mandatory)*

- **SC-001（正確性）**: 単一ステップ・static mesh 時系列・dynamic mesh 時系列の VTKHDF テストデータに対し、同一内容の VTK XML / legacy VTK と頂点・セル・スカラー・時刻が一致すること。
- **SC-002（static mesh 性能）**: 大規模 static mesh VTKHDF（例: 数百 MB 級）で、2 ステップ目以降の読み込み時間が初回ステップの読み込み時間に対して大幅に短縮されること（定量目標は精査時に確定）。
- **SC-003（回帰・安全性）**: 新規テスト・異常系テスト・既存全ユニットテストが 100% 通過すること。
- **SC-004（クロスビルド）**: 5 ターゲットのクロスビルドがすべて成功すること。

---

## 未決事項（次のステップに進む前に精査すること）

1. **HDF5 依存の取り込み方針（最重要）**: C の `libhdf5` を静的/動的リンクするか（憲章 I は HDF5 に限り局所 `@cImport` を許容）、最小限の純 Zig HDF5 リーダーを書くか、ビルドと 5 ターゲットクロスコンパイルの現実解を決める必要がある。
2. **対応する VTKHDF データセット種別**: `UnstructuredGrid` / `PolyData` のみで始めるか、`ImageData` / `OverlappingAMR` / `PartitionedDataSetCollection` まで含めるか。
3. **対応する HDF5 フィルタ**: 無圧縮・DEFLATE（zlib）以外（Shuffle、Fletcher32、LZ4 プラグイン等）をどこまで対応するか。
4. **アーカイブ内 VTKHDF**: `.zip` / `.tar` 内の `.vtkhdf` に対応するかどうか（ランダムアクセス前提の HDF5 との相性）。
5. **SC-002 の具体的な定量基準**: テストデータ規模と目標倍率。

---

## Out of Scope

- VTKHDF 形式への書き出し（エクスポート）
- 汎用 HDF5 ブラウザ機能（VTKHDF 仕様以外の任意 HDF5 ツリー表示）
