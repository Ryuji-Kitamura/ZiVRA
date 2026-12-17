# Data Model: `004-ux-and-layers`

本ドキュメントは `003-cross-platform` のデータモデルを後方互換で拡張し、`004-ux-and-layers` で導入・刷新される全エンティティと不変条件を定義する。

---

## 1. Archive & Multi-Path Dataset Input (`src/io/tar_source.zig`, `src/data/dataset_sequence.zig`)

### `TarLimits`
| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `max_entry_bytes` | `u64` | `512 * 1024 * 1024` (512 MiB) | 単一 tar エントリまたは単一 `.gz` 解凍後の最大許容バイト数 |
| `max_total_uncompressed_bytes` | `u64` | `2 * 1024 * 1024 * 1024` (2 GiB) | `.tar.gz` / `.tgz` 全体の最大許容展開バイト数（Gzip/Tar Bomb 防御） |
| `max_entries` | `u32` | `10_000` | アーカイブ内の最大許容ファイルエントリ数 |

### `TarEntryInfo` & `TarArchive`
| Field | Type | Constraints | Description |
|-------|------|-------------|-------------|
| `name` | `[]const u8` | UTF-8、PAX `path` / GNU LongLink 解決済み | アーカイブ内相対パス（`._*`, `__MACOSX/`, ディレクトリ除外済み） |
| `data_offset` | `usize` | `data_offset + size <= backing_bytes.len` | 展開済み連続 TAR バッファ内のペイロード開始位置 |
| `size` | `u64` | `<= limits.max_entry_bytes` | エントリの実バイト長 |
| `backing_bytes` | `[]const u8` | `.tar` は `MappedFile` 参照、`.tar.gz` は所有バッファ | ゼロコピー切り出し元の TAR バイト列 |
| `owns_backing` | `bool` | `.tar.gz` / `.tgz` 時は `true` | `deinit` 時に `backing_bytes` を `gpa.free` するか |

### Extended `SourceKind` & `EntrySource` (`src/data/dataset_sequence.zig`)
- `SourceKind`:
  - `single_file`: 単一ディスクファイルまたは単一 `.gz`（`.vtk.gz`, `.vtu.gz`, `.csv.gz` 等）
  - `file_list`: ディレクトリ走査（`openDirectory`）または複数ファイル一括指定（`openPaths`）で自然順ソートされた連番ファイル列
  - `pvd_collection`: ディスク上または `.zip` / `.tar` / `.tar.gz` 内の `.pvd` タイムステップコレクション
  - `zip_archive`: インメモリ `.zip` アーカイブ
  - `tar_archive`: インメモリ `.tar` / `.tar.gz` / `.tgz` アーカイブ
- `EntrySource`:
  - `disk_path: []const u8`
  - `zip_entry: zip_source.ZipEntryInfo`
  - `tar_entry: tar_source.TarEntryInfo`
  - `owned_bytes: []u8`（単一 `.vtk.gz` 等の解凍済みインメモリデータ）

---

## 2. Pro Desktop Studio Design Tokens (`src/ui/design_tokens.zig`)

### Refreshed `DesignTokens` (Neutral Charcoal & Tight Desktop Geometry)
| Field | Dark Value (Default) | Light Value | Constraints / Change from `003` |
|-------|----------------------|-------------|---------------------------------|
| `surface_canvas` | `#16171A` (`1.00`) | `#F3F4F6` (`1.00`) | 青みスレート `#12161F` を排した無彩色ニュートラルチャコール |
| `surface_card` | `#1E2024` (`0.94`) | `#FFFFFF` (`0.96`) | フローティングパネル・ツールバー背景 |
| `surface_modal` | `#24262B` (`0.98`) | `#FFFFFF` (`0.99`) | モーダル・ポップアップ高階層サーフェス |
| `surface_control` | `#2C2F36` (`0.96`) | `#E5E7EB` (`1.00`) | ボタン・セグメント・入力欄サーフェス |
| `surface_row_alt` | `#22242A` (`0.82`) | `#F9FAFB` (`0.90`) | ファイルピッカー・レイヤーリスト交互行 |
| `border_hairline` | `rgba(255,255,255,0.11)` | `rgba(17,24,39,0.13)` | 1px 構造境界線（旧スレート青境界を無彩色化） |
| `border_strong` | `rgba(255,255,255,0.24)` | `rgba(17,24,39,0.30)` | フォーカス・アクティブ・ポップアップ外枠 |
| `accent_primary` | `#3B82F6` (`1.00`) | `#1D4ED8` (`1.00`) | 蛍光シアン `#4CC9F0` を排した落ち着いたスタジオブルー |
| `accent_container` | `#1E3A5F` (`0.96`) | `#DBEAFE` (`1.00`) | 選択中行・アクティブトグル背景 |
| `text_on_accent` | `#FFFFFF` (`1.00`) | `#FFFFFF` (`1.00`) | プライマリボタン上の高視認白文字 |
| `radius_sm` / `md` / `lg` | `4.0 / 6.0 / 8.0` | `4.0 / 6.0 / 8.0` | 旧 `6 / 10 / 14` ＆ピル乱用を引き締めたプロツール角丸 |
| `shadow_blur_card` / `modal` | `8.0 / 16.0` | `8.0 / 16.0` | 旧 `16 / 32` の過剰なぼかし影を半減してシャープ化 |

### Top Toolbar Functional Groups
| Group | Controls | Visual Separator |
|-------|----------|------------------|
| `1. File`（ファイル） | `[開く]` / `[フォルダを開く]`（FR-006・US1/AC4） | `1px` 縦ヘアラインセパレータ |
| `2. Camera` | `[全体表示]` / `[正面]` / `[上面]` / `[側面]` / `[等角]` | `1px` 縦ヘアラインセパレータ |
| `3. Visualization`（表示・断面・レイヤー） | `[表現: 自動/面/線/点]` / `[変数]` / `[表示設定]` / `[断面]` / `[レイヤー (N)]`（FR-005・US2/AC3） | `1px` 縦ヘアラインセパレータ |
| `4. System & Export` | `[テーマ]` / `[書き出し]`（プライマリブルー強調） | 右端配置 |

---

## 3. Explorer Dialogs, File Picker & FPS Selector (`src/platform/dialog.zig`, `src/ui/studio_overlay.zig`)

### `DialogResult` (Extended for Multi-Select)
| Variant | Payload | Description |
|---------|---------|-------------|
| `selected` | `[][]u8` (`paths.len >= 1`) | 選択された1個以上のファイルまたは1個のフォルダの UTF-8 フルパス配列 |
| `cancelled` | `void` | ユーザーがネイティブダイアログでキャンセルを押下（アプリ内ピッカーへフォールバックせず即終了） |
| `unavailable` | `void` | ヘッドレス環境等でネイティブダイアログ利用不可（アプリ内ピッカーへ自動フォールバック） |

### `FilePickerSortOrder` & `PickerEntry`
| Field | Type | Default / Constraints | Description |
|-------|------|-----------------------|-------------|
| `sort_order` | `enum { modified_desc, name_asc }` | **`.modified_desc`（既定）** | 更新日時・新しい順（既定）または自然順の名前昇順（いずれもディレクトリ先頭固定） |
| `kind_badge` | `enum { dir, vtk, xml_vtk, archive, csv }` | 拡張子から自動分類 | 行左端に表示するアイコン＆拡張子バッジ（`DIR`, `VTK`, `VTU`, `TAR.GZ`, `ZIP`, `CSV`） |
| `mtime_ns` | `i128` | 取得失敗時は `0` | OS ファイル更新時刻（`.modified_desc` 比較キー、同値時は自然順名前でタイブレーク） |
| `size_bytes` | `u64` | ファイルサイズ | 人間可読サイズ表示（`KB` / `MB`）用 |
| `scroll_offset` | `usize` | `0 <= offset <= max_scroll` | マウスホイールおよび右端スクロールバードラッグと双方向同期 |
| `search_query` | `[128]u8` + `len` | 部分一致（大文字小文字無視） | ファイル名リアルタイム絞り込み文字列 |

### `FpsPopupState`
| Field | Type | Default / Values | Description |
|-------|------|------------------|-------------|
| `is_open` | `bool` | `false`（モーダル開放時は強制 `false`） | タイムライン `fps` ボタン直上のポップアップ開閉状態 |
| `presets` | `[6]f32` | `{ 5.0, 15.0, 24.0, 30.0, 60.0, 120.0 }` | YouTube 風ワンクリック選択候補（60fps超の `120 fps` 含む） |

---

## 4. Granular Export HUD, Shaded Vector SVG & Progress/Completion Modals (`src/export/*.zig`, `src/ui/studio_overlay.zig`)

### `ExportHudOptions`
| Field | Type | Default | CLI Flag (`false` 化) | Description |
|-------|------|---------|-----------------------|-------------|
| `colorbar` | `bool` | `true` | `--no-colorbar` / `--no-hud` | スカラーカラーバー・変数名・最小/最大目盛の出力有無（ラスタ＆SVG共通） |
| `gizmo` | `bool` | `true` | `--no-gizmo` / `--no-hud` | XYZ 3軸方位ギズモの出力有無 |
| `info` | `bool` | `true` | `--no-info` / `--no-hud` | データ名・ステップ番号・時刻値・FPS情報ラベルの出力有無（ラスタ＆SVG共通） |

### `ExportModalPhase` (`layer_sync.qnt` 準拠)
- `closed`: 書き出しモーダル非表示
- `configuring`: フォーマット・品質・保存先・`ExportHudOptions` 3トグルを設定中
- `exporting_progress`: 画面中央に **「書き出し中...」** カードを表示（最低1フレームのスワップチェーン描画フラッシュ後にブロッキング書き出しを開始）
- `completed`: 画面中央に **「書き出し完了」** モーダルを表示（保存先フルパス明示＋`[OK / 閉じる]` ボタン）
- `failed`: 画面中央にエラー理由を日本語表示するモーダル（`[閉じる]` で `configuring` または `closed` へ復帰）

---

## 5. Multi-Layer VTK Overlay & GPU Mesh Slots (`src/render/vk_context.zig`, `src/ui/studio_overlay.zig`)

### `GpuMeshSlot`
| Field | Type | Description |
|-------|------|-------------|
| `xs_buf`, `ys_buf`, `zs_buf` | `GpuBuffer` | レイヤー固有の SoA 頂点座標 GPU バッファ |
| `scalars_buf`, `normals_buf` | `GpuBuffer` | レイヤー固有のスカラー値・法線ベクトル GPU バッファ |
| `index_buf` | `GpuBuffer` | 三角形サーフェスインデックスバッファ（`index_count: u32`） |
| `line_index_buf`, `edge_index_buf` | `GpuBuffer` | 明示ラインセル / 全セルワイヤーフレームエッジインデックスバッファ |
| `vertex_count` | `u32` | アップロード済み頂点数 |
| `mesh_bbox` | `soa.BoundingBox` | このレイヤー単体の 3D バウンディングボックス |
| `scalar_range` | `soa.ScalarRange` | このレイヤーの現在選択スカラーの最小・最大値 |
| `mesh_color_from_scalar` | `bool` | スカラー変化がある場合は Viridis、一様/無スカラー時はテーマ対比デフォルト色 |
| `representation` | `RepresentationMode` | このレイヤー固有の表現モード（`auto \| surface \| wireframe \| points`） |
| `visible` | `bool` | `true` のレイヤーのみ 3D 描画パスおよび書き出しパスで描画される |

### `Layer` & `LayerManager`
| Field | Type | Constraints | Description |
|-------|------|-------------|-------------|
| `id` | `u32` | 単調増加の一意識別子 | レイヤー操作ターゲット指定用ID |
| `name` | `[]u8` | 非空 UTF-8（ファイル名またはフォルダ名） | レイヤーパネルに表示するレイヤー名称 |
| `source_path` | `[]u8` | 代表入力パス | インスペクト・MCP応答・再読込参照用パス |
| `seq` | `DatasetSequence` | `stepCount() >= 1` | レイヤー固有のデータセットシーケンス（単一・連番・フォルダ・ZIP・TAR/GZ） |
| `visible` | `bool` | default `true` | 目アイコンによる表示 ON/OFF 状態 |
| `representation` | `RepresentationMode` | default `.auto` | レイヤーごとの描画表現モード |
| `active_scalar_idx` | `?usize` | `< scalar_fields.len` or `null` | レイヤーごとの色付けスカラー変数インデックス |
| `uploaded_step` | `?u32` | `< seq.stepCount()` or `null` | 現在 `GpuMeshSlot` にアップロード済みのローカルステップ番号（不要な再アップロード回避用） |
| `active_layer_index` | `usize` | `layers.len > 0` のとき `< layers.len` | レイヤーパネルで現在フォーカス中（カラーバー・変数切替対象）のレイヤー |
| `global_total_steps` | `u32` | `max(1, max_i layers[i].seq.stepCount())` | 共通タイムラインの総ステップ数（`layer_sync.qnt` `globalStepBoundsInv`） |
| `global_step` | `u32` | `0 <= global_step < global_total_steps` | 現在の共通再生ステップ（各可視レイヤー `i` は `min(global_step, stepCount_i - 1)` を描画） |
