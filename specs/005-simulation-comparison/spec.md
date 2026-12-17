# Feature Specification: Multi-Simulation Comparison Studio, Desktop Polish & Foundation Hardening (`005-simulation-comparison`)

**Feature Branch**: `005-simulation-comparison`  
**Created**: 2026-12-11  
**Status**: Draft  
**Baseline**: `004-ux-and-layers` (`605c622`)  
**Input**: Windows 実機検証フィードバック（5 件）＋ `p3-improve-code-20261211.md` レビュー採用項目（A1〜A4, B1〜B5, C1〜C5, D1〜D2）

---

## User Scenarios & Testing *(mandatory)*

### User Story 1 — 複数シミュレーション結果の定量・視覚比較（Priority: P1）

科学計算ユーザーは、条件の異なる 2 つ以上のシミュレーション結果（例：モデル A とモデル B の時系列 VTK/VTU/アーカイブ）をレイヤーとして読み込み、**同じカラースケールで並べて比較**したり、**半透明・識別色で重ねて差分を視覚確認**したり、**位置をずらして 1 つの 3D 空間内で比較**したりしながら、各レイヤーの統計値（最小・最大・平均・時刻）を一覧で確認したい。

**Why this priority**: レイヤー機能の本来の目的は「複数シミュレーション結果の比較」であり、現状の単純重畳だけでは定量的・視覚的比較ができないため。

**Independent Test**: 2 つの異なるスカラーレンジを持つ VTK/VTU を読み込み、(1) 共通カラースケール統一 ON/OFF で色マッピングとカラーバーが同期すること、(2) Side-by-Side 分割モードで左右別ビューポートに共通カメラ・共通時刻で描画されること、(3) 不透明度（`0.05..1.0`）と単色ティント／カラーマップ切替が機能すること、(4) X/Y/Z 位置オフセットで並列配置できること、(5) 比較 HUD サマリに各レイヤーの min/max/mean・現在時刻・ステップ数が表示されることを自動テスト＋オフスクリーン PNG 目視で検証できる。

**Acceptance Scenarios**:

1. **Given** スカラー範囲 `[0, 10]` のレイヤー 0 と `[5, 25]` のレイヤー 1 が表示されている、**When** 共通カラースケール統一（`global_unified`、既定 ON）が有効、**Then** 両レイヤーが同一レンジ `[0, 25]` で着色され、カラーバーも `[0, 25]` を示す。個別モード（`per_layer`）へ切り替えると各レイヤー独自のレンジで着色され、カラーバーは選択中レイヤーのレンジを示す。
2. **Given** 2 つ以上の可視レイヤーがある、**When** 比較レイアウトを「並べて比較（Side-by-Side / グリッド）」へ切り替える、**Then** ビューポートが可視レイヤー数に応じて分割（2 層＝左右 2 分割、3〜4 層＝2×2 グリッド等）され、全ペインが共通カメラと共通タイムラインで完全同期し、各ペイン左上にレイヤー名ラベルが表示される（開いているパネルやカードに隠れるときは、隠れない位置へずらして表示する）。
3. **Given** 比較レイアウトが「重ね合わせ（Overlay）」、**When** レイヤー 1 の不透明度を `0.45` に下げ、配色モードを「単色ティント（例：オレンジ）」に変更する、**Then** レイヤー 0 が透過して見えつつ、レイヤー 1 が半透明オレンジで明確に区別して描画される。
4. **Given** 同一座標系にある 2 つのシミュレーション結果が読み込まれている、**When** レイヤー 1 に X オフセット（例：`+1.5` または自動並列配置ボタン）を設定する、**Then** レイヤー 1 のみが指定オフセットぶん平行移動して描画され、断面スライスも整合して適用される。
5. **Given** 2 つ以上の可視レイヤーがある、**When** 比較 HUD サマリを開く（または複数レイヤー表示時）、**Then** 各レイヤーの名称・現在ステップ/総ステップ・時刻・スカラー最小/最大/平均値が一覧比較でき、選択中レイヤーを切り替えると右側詳細 HUD のファイル名・頂点数・セル数・時刻・ステップ位置・スカラー変数一覧・スカラー範囲がすべて連動して更新される。

---

### User Story 2 — ストレスのない Windows デスクトップ起動・操作体験（Priority: P1）

Windows 実機ユーザーは、`p3.exe` をダブルクリックした際に黒いコマンドプロンプト画面が一切残らず、ツールバーの「全体表示」と「等角」の違いが直感的に機能し、重複ボタンや誤操作（Esc 連打での誤終了、ファイル選択超過時の無言キャンセル、書き出しファイルの無言上書き）に悩まされずに使いたい。

**Why this priority**: 実機テストで最初に目に入る起動体験・カメラ操作・HUD 連動の違和感を完全に払拭するため。

**Independent Test**: Windows バイナリの PE サブシステムが `IMAGE_SUBSYSTEM_WINDOWS_GUI` であること、CLI 実行時は標準出力へ出力できること、カメラ角度を変更した後に「全体表示」を押すと `yaw_rad`/`pitch_rad` が不変のままフィットし「等角」を押すと等角角度へ遷移すること、ツールバーに「表現」ボタンが存在しないこと、レイヤー切替時に HUD の全項目が変わること、Esc 連打で終了しないことをユニット／統合テストで検証できる。

**Acceptance Scenarios**:

1. **Given** Windows 環境で `p3.exe` をダブルクリック起動する、**When** アプリが立ち上がる、**Then** 黒い cmd ウィンドウは一瞬も開かず残存しない。一方、cmd/PowerShell から `p3.exe inspect ...` や `p3.exe --help` を実行した場合は親コンソールへ結果が出力される。
2. **Given** 3D モデルを任意の角度へ回転・ズームしている、**When** ツールバーの「全体表示」をクリックする、**Then** 現在の `yaw_rad` / `pitch_rad` を保持したまま、全可視レイヤー（オフセット込み）の結合 AABB が画面内に収まる `target` と `distance` へ調整される。「等角」をクリックした場合は等角視点へ回転＋フィットされる。
3. **Given** ツールバーを表示している、**When** ボタン一覧を確認する、**Then** 重複していた「表現」ボタンは削除されており、表現モード変更は「表示設定」パネルおよび各レイヤー行から行う。
4. **Given** 2 レイヤーが読み込まれている、**When** レイヤーパネルでレイヤー 1 をクリックしてアクティブにする、**Then** 右側 HUD のファイル名（`dataset_label`）、頂点数、セル数、現在時刻、ステップ位置、スカラー変数一覧およびスカラーレンジがすべてレイヤー 1 の情報へ切り替わる。
5. **Given** モーダルを開いて Esc キーで閉じた直後に、もう一度 Esc を押す、**When** 何もモーダルが開いていない状態で Esc を押下する、**Then** アプリは誤終了しない（終了はウィンドウの `×` ボタンまたは `Alt+F4` / `Ctrl+Q`）。
6. **Given** 書き出しモーダルで既定名 `p3_export` のまま複数回書き出す、**When** 同名ファイルがすでに存在する、**Then** 無言で上書きせず、連番ファイル名（例：`p3_export_001.png`）を自動採番する（明示的に上書き許可した場合を除く）。

---

### User Story 3 — 土台の性能・正確性・安全性強化（Priority: P1）

ユーザーは、アプリ内ピッカーが仕様どおり「更新日時・新しい順」で正しく並び、大容量 `.tar.gz` や数千件の連番アーカイブを安全かつ低メモリで高速に開け、複数レイヤー読み込み後の断面ドラッグや変数切替が引っかからずに滑らかに動くことを期待する。

**Why this priority**: `p3-improve-code-20261211.md` で発覚した仕様漏れ（`mtime_ns = 0` 固定）と、複数シミュレーション比較時の性能ボトルネック・メモリ安全性を根本解消するため。

**Independent Test**: (a) 異なる `mtime` を持つ一時ファイル群でピッカー一覧を生成し最新順になること、(b) `TarLimits.max_name_bytes` 超過の細工 TAR が `EntryTooLarge` / `InvalidTar` を返すこと、(c) 10,000 件の tar 内 `.pvd` 解決が線形走査せず二分探索で動作すること、(d) 追加レイヤーのキャッシュにより断面移動や変数切替で `loadStepMesh` が再実行されないこと、(e) `planSlotSync` が GUI・書き出し・MCP で一貫した判定を返すことをユニットテスト・ファザーで検証できる。

**Acceptance Scenarios**:

1. **Given** 更新日時の異なる複数 VTK ファイルがあるフォルダをアプリ内ピッカーで開く、**When** 既定の「更新日時順」が有効、**Then** `std.Io.Dir.statFile` から取得した実 `mtime.nanoseconds` に基づいて新しいファイルが上に並ぶ。
2. **Given** 2 つ以上のレイヤーを読み込んだ状態で断面スライダをドラッグする、またはスカラー変数を切り替える、**When** 同じステップのまま表示パラメータを変更する、**Then** 追加レイヤーはキャッシュ済み `SoaMesh` を再利用し、ディスク読み込み・`.gz` 展開・パースを繰り返さない。
3. **Given** `.tar.gz` レイヤーを追加する、**When** ファイルを開いて展開している間、**Then** `DatasetSequence.open` は `loader.mutex` の外で実行され、ワーカーや他操作のロック待ちを引き起こさない。
4. **Given** Windows ネイティブ Explorer で選択バッファ上限を超える大量ファイルを選択する、**When** `GetOpenFileNameW` が `FNERR_BUFFERTOOSMALL` を返す、**Then** 無言キャンセルではなく「選択ファイルが多すぎます。フォルダごと開いてください」とトースト通知する。

---

### User Story 4 — CLI / MCP での比較ワークフロー＆契約整合（Priority: P2）

自動化スクリプトや AI エージェント（MCP）は、CLI や MCP ツール経由で比較レイアウト（Overlay / Side-by-Side）、共通カラースケール、レイヤー別の不透明度・ティント・位置オフセットを指定してスナップショットや動画を書き出し、各レイヤーの統計サマリ（min/max/mean）やエラー発生時の対象レイヤー名を取得したい。

**Why this priority**: GUI だけでなく CLI・MCP からも複数シミュレーション比較を再現・自動化でき、かつ後方互換性の変化点を明確にするため。

**Independent Test**: CLI `p3 export a.vtk --layer b.vtk --layout side-by-side --color-scale unified --layer-opacity 1:0.5 -o out.png` が成功し、MCP `p3_configure_comparison` / `p3_configure_layer` / `p3_render_snapshot`（Vulkan 統合テスト含む）が `layer_stats` とレイヤー名付きエラーを返すことを自動テストで検証できる。

---

### Edge Cases

- **全可視レイヤーでスカラーが存在しない／定数スカラーの場合**: 共通カラースケール統一時は `min == max` のゼロ除算を防ぎ `[min - 0.5, max + 0.5]` またはデフォルト色へ安全にフォールバックする。
- **Side-by-Side モードで可視レイヤーが 0 または 1 の場合**: 分割せず単一フルビューポートとして描画する（0 層ならウェルカム表示）。
- **Side-by-Side モードでの可視レイヤーが 3 層以上の場合**: グリッド配置（2 層: `2×1`、3〜4 層: `2×2`、5〜6 層: `3×2`、最大 9 ペイン `3×3`、それ以上は先頭 9 可視レイヤーまたはスクロール／警告）とし、各ペインのアスペクト比に合わせて投影行列を計算する。
- **半透明レイヤーが複数重なる場合**: 不透明レイヤー（`opacity >= 0.999`）を深度書込 ON で先に描画し、半透明レイヤー（`opacity < 0.999`）を深度テスト ON・深度書込 OFF・アルファブレンド ON でレイヤー順に描画する。
- **位置オフセットと断面スライスの併用**: オフセット設定時、断面平面は各レイヤーのローカル座標または共通ワールド座標で一貫して適用される（`planSlotSync` で単一ルール化）。
- **GUI サブシステム（`.windows`）でのパイプ／リダイレクト実行**: `AttachConsole(ATTACH_PARENT_PROCESS)` が失敗した場合（例：stdout がファイルやパイプへリダイレクト済み）でも、既存の標準ハンドル（`STD_OUTPUT_HANDLE` / `STD_ERROR_HANDLE`）が有効ならそのまま出力を壊さない。
- **GNU LongLink (`'L'`) / PAX (`'x'`) が 64 KiB を超える細工 TAR**: ヒープ確保前に `error.EntryTooLarge`（または `error.InvalidTar`）を返し OOM を起こさない。
- **非存在引数の CLI 起動（D2）**: `p3 inspct x.vtk` のようにファイルが存在せず、パス区切り文字（`/` `\`）も対応拡張子も含まない場合は `unknown subcommand` として終了コード 2 を返す。ヘッドレス環境での引数なし `p3` は使い方（usage）を表示して終了コード 0 を返す。

---

## Requirements *(mandatory)*

### Functional Requirements

#### Group A: 土台修正（バグ・性能・構造の統一）

- **FR-001（ピッカー実 `mtime` ＆ `statFile` 化 / A1）**: `StudioOverlay.refreshFilePickerEntries` および `DatasetSequence` のディレクトリ走査は、`std.Io.Dir.statFile` を用いて 1 システムコールでファイルサイズと `mtime.nanoseconds` を取得しなければならない（MUST）。`PickerEntry.mtime_ns` に実更新時刻を格納し、既定の `FilePickerSortOrder.modified_desc` が実際に新しい順で並ぶことを自動テストで検証しなければならない（MUST）。
- **FR-002（`.tar` / `.gz` 安全性・計算量改善 / A2）**:
  - `TarLimits` に `max_name_bytes: usize = 64 * 1024` を追加し、GNU LongLink (`'L'`) および PAX (`'x'`) の名前読み込みが上限を超える場合は確保前に明示エラーを返さなければならない（MUST）。
  - tar 内 `.pvd` のエントリ参照解決（`findTarEntryNormalized`）はエントリ配列のソート＋二分探索（最悪 $O((M+N)\log N)$）を用い、完全一致優先・先出優先の振る舞いを保持しなければならない（MUST）。
  - `gunzipAlloc` は gzip 末尾 4 バイトの `ISIZE` を `@min(isize, max_out, compressed_len * 1032)` でキャップした初期容量で事前確保し、大容量展開時のピークメモリを抑制しなければならない（MUST）。
  - `tar_source` のファザーは複数ヘッダ・PAX・LongLink に到達するようチェックサム補正またはシード変異を行うように強化しなければならない（MUST）。
- **FR-003（マルチレイヤー同期ロジック共通化 `planSlotSync` / A3）**: `src/data/layer_manager.zig` に GPU 非依存の純粋関数 `planSlotSync` を導入し、GUI（`vk_context.zig`）・書き出し（`video_exporter.zig`）・MCP（`server.zig`）の 3 箇所が同一のスロット同期規則（余剰スロット削除、可視性、断面基準＝全可視レイヤー結合 AABB、再アップロード判定）を共有しなければならない（MUST）。
- **FR-004（追加レイヤーのキャッシュ＆非同期ロード / A4）**:
  - `addLayerFromPaths` の `DatasetSequence.open` は `loader.mutex` の外で実行しなければならない（MUST）。
  - 追加レイヤーごとにステップ単位のパース済み `SoaMesh` キャッシュを保持し、同一ステップでの断面移動・スカラー変更・表示切替・オフセット変更時に再パース／再展開を行わないこと（MUST）。
  - 時系列再生時のフレーム落ちおよびレイヤー間ステップずれを防ぐため、追加レイヤーのステップ読み込み・スライス処理をワーカー側へ移行する設計を `plan.md` / `layer_sync.qnt` で定義し検証する（SHOULD → `plan.md` で確定）。

#### Group B: デスクトップ UX・起動・ツールバー改善

- **FR-005（Windows GUI サブシステム化＋CLI アタッチ / B1）**: `build.zig` は Windows ターゲット（`target.result.os.tag == .windows`）で `exe.subsystem = .windows` を設定しなければならない（MUST）。CLI サブコマンド（`--help`, `inspect`, `export`, `mcp` 等）実行時のみ、標準出力ハンドルが無効な場合に `kernel32.dll` の `AttachConsole(ATTACH_PARENT_PROCESS)` を動的ロードして呼び出し、ダブルクリック起動時に cmd ウィンドウが一瞬も開かないようにしなければならない（MUST）。
- **FR-006（全体表示と等角の分離 / B2）**: `OrbitCamera` に現在の `yaw_rad` / `pitch_rad` を維持して AABB にフィットする `fitBoundsKeepOrientation(bbox)` を追加し、ツールバーの「全体表示」はこれを使用し、「等角」は従来の等角回転＋フィット（`applyPreset(..., .isometric)`）を行うように分離しなければならない（MUST）。
- **FR-007（ツールバー整理 / B3）**: トップツールバーから重複している「表現」ボタンを削除しなければならない（MUST）。表現モード切替は「表示設定」パネルおよび「レイヤー」パネル内の各レイヤー行から操作する。
- **FR-008（選択中レイヤーの HUD 完全連動 / B4）**: アクティブレイヤーが変更されたとき、右側 HUD カードに表示される **ファイル名（`dataset_label`）、頂点数、セル数、現在時刻、ステップ位置、スカラー変数一覧、スカラーレンジ** がすべてアクティブレイヤー（または共通カラースケール設定）へ即座に連動しなければならない（MUST）。
- **FR-009（誤操作・無言失敗の防止 / B5）**:
  - どのモーダル・ポップアップも開いていない状態で `Escape` キーを押してもアプリを終了してはならない（MUST）。
  - Win32 `GetOpenFileNameW` が `FNERR_BUFFERTOOSMALL` を返した場合、`DialogResult.too_many` を返し、GUI は「選択ファイルが多すぎます。フォルダごと開いてください」とトースト通知しなければならない（MUST）。
  - 書き出し出力先に同名ファイルがすでに存在する場合（GUI からの書き出し時）、無言で上書きせず連番ファイル名（例：`p3_export_001.png`）を自動生成しなければならない（MUST）。

#### Group C: 複数シミュレーション結果の比較機能（レイヤー仕様刷新）

- **FR-010（共通カラースケール統一 / C1）**: 複数レイヤー表示時のカラースケールモード `ColorScaleMode`（`global_unified` 既定 / `per_layer`）を提供しなければならない（MUST）。`global_unified` 時は全可視レイヤーの有効スカラー範囲の和集合 `[min_all, max_all]` で全可視レイヤーを着色しカラーバーへ表示する。また、全レイヤーに共通するスカラー変数を一括切替できる操作を提供しなければならない（MUST）。
- **FR-011（並べて比較 Side-by-Side / グリッド / C2）**: 比較レイアウトモード `ComparisonLayoutMode`（`overlay` / `side_by_side`）を提供しなければならない（MUST）。`side_by_side` 時は可視レイヤー数に応じて 3D ビューポートを分割（2 層: 左右 2 分割、3〜4 層: 2×2 等）し、全ペインでカメラ姿勢とタイムラインステップを完全同期し、各ペインにレイヤー名ラベルと 1px 区切り線を描画しなければならない（MUST）。画像／動画書き出しでも同一レイアウトを再現しなければならない（MUST）。
- **FR-012（レイヤー別の識別色・不透明度 / C3）**: 各レイヤーに `opacity: f32`（`0.05..1.0`、既定 `1.0`）および `color_mode: LayerColorMode`（`scalar_colormap` / `solid_tint`）とプリセット識別色（シアン／オレンジ／グリーン／マゼンタ／イエロー／ライトブルー等、追加時に自動割当）を持たせ、重ね合わせ時に視覚的に区別できなければならない（MUST）。
- **FR-013（レイヤー間の位置オフセット / C4）**: 各レイヤーに 3D ワールド空間の位置オフセット `offset: [3]f32`（既定 `{0, 0, 0}`）を持たせ、レイヤーパネルから X/Y/Z オフセットの調整および「並べて自動配置（Auto-Space X）」／「オフセットリセット」を実行できなければならない（MUST）。オフセットは結合 AABB・全体表示・断面スライス・書き出しすべてに一貫して反映される（MUST）。
- **FR-014（比較 HUD サマリ / C5）**: 複数レイヤー読み込み時に、各可視レイヤーの統計情報 `LayerStats`（`min`, `max`, `mean`, `vertex_count`, `cell_count`, `local_step`, `step_count`, `step_time`）を計算し、比較 HUD サマリ（折りたたみ／トグル可能なコンパクト比較テーブル）として一覧表示できなければならない（MUST）。

#### Group D: テスト・契約・安全網

- **FR-015（CLI/MCP 契約拡張・テスト・耐障害性 / D1・D2）**:
  - CLI に `--layout <overlay|side-by-side>`、`--color-scale <unified|per-layer>`、`--layer-opacity <idx:val>`、`--layer-tint <idx:#rrggbb>`、`--layer-offset <idx:x,y,z>` を追加する（MUST）。
  - MCP に `p3_configure_comparison` を追加し、`p3_configure_layer` へ `opacity` / `color_mode` / `tint_rgb` / `offset` を追加、`p3_render_snapshot` の返却 JSON へ `layer_stats` を含め、レイヤー読み込み失敗エラーには `layer_id` と `name` を含めなければならない（MUST）。
  - MCP の Vulkan 多層描画統合テスト、CLI 変化点の特性テスト（非存在かつ拡張子/区切りなし引数の終了コード 2、ヘッドレス引数なしの usage＋終了コード 0）を追加し、全テストで `validation_errors: 0` を維持しなければならない（MUST）。
  - レイヤーパネルからの削除操作（`×`）または D&D 置き換え時の誤操作対策として、直前構成の復元（Undo トースト）または複数レイヤー時の D&D「レイヤーとして追加」導線を検討・提供する（SHOULD）。

---

### Key Entities

- **`ComparisonConfig`**: `layout: ComparisonLayoutMode`（`.overlay` / `.side_by_side`）、`color_scale: ColorScaleMode`（`.global_unified` / `.per_layer`）、`show_compare_hud: bool`。
- **`LayerAppearance`**: `opacity: f32`、`color_mode: LayerColorMode`（`.scalar_colormap` / `.solid_tint`）、`tint_rgb: [3]f32`、`offset: [3]f32`。
- **`LayerStats`**: `min: f32`、`max: f32`、`mean: f64`、`vertex_count: usize`、`cell_count: usize`、`local_step: u32`、`step_count: u32`、`step_time: f64`。
- **`SlotSyncPlan`**: `layer_manager.planSlotSync` が返す純粋データ構造（各スロットの可視性・表現・オフセット・実効スカラーレンジ・要再アップロードフラグ・削除すべき余剰スロット数）。
- **`TarLimits`**: 既存 3 上限に加え `max_name_bytes: usize = 64 * 1024`。
- **`DialogResult`**: `.selected` / `.cancelled` / `.unavailable` に加え `.too_many`。

---

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001（Windows 起動・操作品質）**: Windows `ReleaseFast` バイナリが `IMAGE_SUBSYSTEM_WINDOWS_GUI` としてビルドされ、ダブルクリック起動時に cmd ウィンドウが一切開かない。「全体表示」押下時のカメラ角度誤差が `0.0 rad`、ツールバーに「表現」ボタンが存在しない、Esc 単独押下でアプリが終了しない、レイヤー切替時に HUD の全 7 項目（FR-008）が更新される。
- **SC-002（複数シミュレーション比較の完全性）**: 2 レイヤーのオフスクリーン PNG 生成および目視検証で、(a) 共通カラースケール統一、(b) Side-by-Side 分割ビューポート、(c) 半透明＋単色ティント重畳、(d) X オフセット並列配置、(e) 比較 HUD サマリ（min/max/mean）のすべてが文字欠け・重なり・Vulkan validation error ゼロで描画される。
- **SC-003（土台性能・正確性・安全性）**:
  - ピッカーの実 `mtime` 並び替えテストが通過する。
  - 同一ステップでの断面・変数変更時に追加レイヤーの `loadStepMesh` 呼び出し回数が `0` 回（キャッシュヒット）になる。
  - `tar_source` のファザー（複数ヘッダ・PAX・LongLink 到達）および `gzip` ファザーが各 `>= 5,000` runs でクラッシュ・OOM・リーク `0`。
  - 10,000 エントリ規模の tar 内 `.pvd` 解決が二分探索で動作する。
- **SC-004（Constitution 完了ゲート）**: `spirv-val` 全シェーダ通過、`quint run` & `quint verify` 違反ゼロ、`zig build test --summary all` 全テスト通過（Vulkan validation errors: `0`）、5 ターゲットクロスビルド成功、Windows `ReleaseFast` `p3.exe` 生成。
