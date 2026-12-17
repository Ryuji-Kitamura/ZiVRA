# Data Model: `003-cross-platform`

## 1. Design System & Tactile UI State (`src/ui/design_tokens.zig`, `src/ui/studio_overlay.zig`)

### `ThemeMode`
- `dark`: モダン・ダークスタジオテーマ（既定、長時間の3D可視化で色知覚を妨げない低彩度ダークグレー階層）
- `light`: 高コントラスト・ライトスタジオテーマ（論文・スライド作成や明るい環境向け）

### `WidgetState`
- `default`: 通常待機状態
- `hover`: ポインタ重なり状態（`+8%` State Layer オーバーレイ＋ボーダー強調）
- `pressed`: マウスボタン押下中（`+14%` State Layer オーバーレイ＋視覚的押し込み）
- `active`: トグルONまたは現在選択中（アクセントコンテナ色＋プライマリ境界）
- `disabled`: 操作不可状態（不透明度 `38%`、ホバー/押下無効）

### `DesignTokens`
| Field | Type | Constraints | Description |
|-------|------|-------------|-------------|
| `surface_canvas` | `[4]f32` | RGBA `[0.0, 1.0]` | 3Dビューポート連動の標準キャンバス背景色 |
| `surface_card` | `[4]f32` | RGBA `[0.0, 1.0]` | フローティングカード背景（半透明グラス対応） |
| `surface_modal` | `[4]f32` | RGBA `[0.0, 1.0]` | モーダルダイアログ高階層サーフェス |
| `surface_control` | `[4]f32` | RGBA `[0.0, 1.0]` | ボタン・ピル・スライダー軌道サーフェス |
| `border_hairline` | `[4]f32` | `1.0px` 相当 | カード・ボタン外周の1pxヘアライン境界色 |
| `shadow_color` | `[4]f32` | alpha `<= 0.45` | SDFソフトドロップシャドウ色 |
| `text_primary` | `[4]f32` | コントラスト比 `>= 7.0` | 主要日本語ラベル・数値テキスト色 |
| `text_secondary` | `[4]f32` | コントラスト比 `>= 4.5` | 補助ラベル・単位・ショートカット説明色 |
| `accent_primary` | `[4]f32` | RGBA `[0.0, 1.0]` | プライマリアクション・アクティブ強調色 |
| `state_hover_alpha` | `f32` | `0.06 <= a <= 0.12` | Hover 時に重畳する State Layer 不透明度 |
| `state_pressed_alpha` | `f32` | `0.12 <= a <= 0.20` | Pressed 時に重畳する State Layer 不透明度 |
| `grid_unit_px` | `f32` | `8.0` | スペーシング基準単位（`4 / 8 / 12 / 16 / 24 / 32`） |
| `radius_sm` / `md` / `lg` | `f32` | `6.0 / 10.0 / 14.0` | 角丸半径スケール |

### `InputEvent` & `UiEventResult`
| Entity / Field | Type | Description |
|----------------|------|-------------|
| `InputEvent` | `union(enum)` | `pointer_move: {x, y}`, `pointer_down: {x, y, button}`, `pointer_up: {x, y, button}`, `wheel: {delta_y}`, `file_drop: {path}`, `resize: {w, h}`, `close_requested` |
| `UiEventResult.action` | `UiAction` | 実行すべきコマンド（ファイル読込、書き出し実行、表現切替、変数切替 等） |
| `UiEventResult.consumed` | `bool` | 3Dカメラ操作へイベントを伝播させずUI側で消費したか |
| `UiEventResult.visual_changed` | `bool` | ホバー・押下・モーダル開閉・スライダー移動等により **次フレームの再描画が必須か**（`true` なら必ず `needs_redraw = true`） |

---

## 2. Extended Mesh, Multi-Scalar & Time Axis (`src/data/soa_mesh.zig`, `src/data/dataset_sequence.zig`)

### `MeshFormat`
- **Legacy VTK (`.vtk` ASCII & Big-Endian BINARY)**:
  - `vtk_polydata` (`DATASET POLYDATA`)
  - `vtk_unstructured_grid` (`DATASET UNSTRUCTURED_GRID`)
  - `vtk_structured_points` (`DATASET STRUCTURED_POINTS`)
  - `vtk_structured_grid` (`DATASET STRUCTURED_GRID`)
  - `vtk_rectilinear_grid` (`DATASET RECTILINEAR_GRID`)
- **XML VTK**:
  - `vtu_xml` (`.vtu` `UnstructuredGrid`)
  - `vtp_xml` (`.vtp` `PolyData`)
  - `vti_xml` (`.vti` `ImageData`)
  - `vts_xml` (`.vts` `StructuredGrid`)
  - `vtr_xml` (`.vtr` `RectilinearGrid`)
  - `pvd_xml` (`.pvd` `Collection`)
- **Tabular**:
  - `csv` (`.csv` / `.tsv`)

### `ScalarDomain` & `ScalarField`
| Field | Type | Constraints | Description |
|-------|------|-------------|-------------|
| `domain` | `enum { point, cell }` | `point`: `len == vertexCount()`, `cell`: `len == cellCount()` | 点属性（`POINT_DATA`）かセル属性（`CELL_DATA`）か |
| `name` | `[]const u8` | 非空 UTF-8、`len <= 128` | 変数名（例: `temperature`, `pressure`） |
| `values` | `[]f32` | 長さは所属ドメイン要素数と一致 | SIMD min/max 走査可能な連続 `f32` 配列 |
| `range` | `ScalarRange` | `min <= max` (空時は `0..0`) | キャッシュ済み最小値・最大値 |

### `TimeVariableKind` & `TimeAxisDescriptor`
| Field | Type | Constraints | Description |
|-------|------|-------------|-------------|
| `kind` | `enum` | `field_time_value \| pvd_timestep \| csv_column \| sequence_index` | 時間変数のデータソース種別 |
| `name` | `[]const u8` | 例: `"TimeValue"`, `"timestep"`, `"t"`, `"step_index"` | UI・CLI・MCPに表示する時間変数名 |
| `available_sources` | `[]TimeSourceOption` | `len >= 1`（常に `sequence_index` を含む） | ユーザーが切替可能な時間変数候補一覧 |

---

## 3. Display Settings & Representation (`src/render/vk_context.zig`, `src/ui/studio_overlay.zig`)

### `RepresentationMode`
- `auto`: 面セルがあれば `surface`（＋独立 `line`/`poly_line` セルも描画）、面が0で線分セルがあれば `wireframe`、両方0なら `points`
- `surface`: 三角形化サーフェス描画（法線ライティング付き）
- `wireframe`: 全セルエッジおよびラインセルを `VK_PRIMITIVE_TOPOLOGY_LINE_LIST` で線分描画
- `points`: 全頂点を `VK_PRIMITIVE_TOPOLOGY_POINT_LIST` で粒子描画

### `BackgroundPreset`
- `theme_linked`: 現在のテーマ（Dark / Light）の `surface_canvas` に自動連動（既定）
- `dark_studio`: `#16171A`（004 で青みスレート `#12161F` から無彩色ニュートラルチャコールへ変更。004/spec.md FR-005）
- `light_studio`: `#F4F6FA`
- `pure_black`: `#000000`
- `pure_white`: `#FFFFFF`
- `custom`: 任意の `[3]f32` RGB値

### `DisplayConfig`
| Field | Type | Constraints | Description |
|-------|------|-------------|-------------|
| `representation` | `RepresentationMode` | default `.auto` | 3Dジオメトリ表現モード |
| `theme` | `ThemeMode` | default `.dark` | UI全体のテーマ |
| `bg_preset` | `BackgroundPreset` | default `.theme_linked` | 3D背景色プリセット |
| `bg_color_rgb` | `[3]f32` | 各成分 `[0.0, 1.0]` | 実効3D背景色 |
| `point_size_px` | `f32` | `1.0 <= size <= 32.0`, default `5.0` | 点・粒子モード時のピクセル径（`gl_PointSize`） |
| `line_width_px` | `f32` | `1.0 <= width <= 8.0`, default `1.5` | 線分描画時の目標線幅 |
| `active_scalar_idx` | `?usize` | `< scalar_fields.len` or `null` | 現在色付けに使用中のスカラー変数インデックス |

---

## 4. Multi-Format Media Export (`src/export/*.zig`)

### `ExportFormat`
- **Still Images (純粋Zig内蔵)**:
  - `png`: 可逆 RGBA PNG
  - `jpg`: ベースライン YCbCr JPEG (JFIF)
  - `ppm`: Binary PPM (P6)
  - `svg`: 2D投影ベクターSVG（大規模メッシュ時はラスタ `<image>`＋ベクターカラーバー/テキストのハイブリッド）
- **Built-in Animations (純粋Zig内蔵・外部ツール不要)**:
  - `apng`: Animated PNG (`acTL` / `fcTL` / `fdAT`)
  - `gif`: Animated GIF89a (256色量子化 + LZW + ループ)
  - `animated_svg`: JavaScript不使用・純粋 CSS `@keyframes` フレーム切替アニメーションSVG
  - `png_sequence`: 連番PNGディレクトリ (`frame_0000.png`..)
- **`ffmpeg` Video Containers**:
  - `mp4`: MPEG-4 Part 14 (`.mp4`)
  - `webm`: WebM (`.webm`)
  - `mkv`: Matroska (`.mkv`)

### `PngCompressionLevel`
- `store` (レベル0: 無圧縮 DEFLATE store ブロック、最高速)
- `fast` (高速圧縮)
- `default` (標準バランス、既定)
- `best` (高圧縮率)

### `VideoCodec` & `EncoderPreset`
- `VideoCodec`: `h264` (`libx264`), `h265` (`libx265`), `vp9` (`libvpx-vp9`), `av1` (`libsvtav1` / `libaom-av1`)
- `EncoderPreset`: `fast`, `medium` (既定), `slow`

### `MediaExportOptions`
| Field | Type | Constraints | Description |
|-------|------|-------------|-------------|
| `output_path` | `[]const u8` | 非空パス | 保存先ファイルまたはディレクトリ（GUIでは選択フォルダ＋自動拡張子補完、前回フォルダ記憶） |
| `format` | `ExportFormat` | 上記11種 | 出力ファイル形式（省略時は拡張子から自動推論） |
| `anim_mode` | `AnimationMode` | `snapshot \| timeseries \| turntable \| slice_sweep` | 静止画またはアニメーション種別 |
| `width` / `height` | `u32` | `64..7680` / `64..4320` | 出力解像度 |
| `fps` | `u32` | `1..120`, default `30` | アニメーション/動画フレームレート |
| `frame_count` | `u32` | `1..10_000` | 総フレーム数（`timeseries` 省略時は `total_steps`） |
| `png_compression` | `PngCompressionLevel` | default `.default` | PNG / APNG / 連番PNG の圧縮レベル |
| `jpeg_quality` | `u8` | `1..100`, default `90` | JPG 出力品質 |
| `svg_max_vector_primitives` | `u32` | default `25_000` (単枚) / `100_000` (アニメ総計) | 純粋ベクター出力の上限要素数（超過時は自動でハイブリッド `<image>` モード） |
| `video_codec` | `VideoCodec` | default `.h264` (`.webm` 時は `.vp9`) | `ffmpeg` 動画コーデック |
| `crf` | `u8` | `0..63`, default `23` | 動画品質/圧縮率（小さいほど高画質: 高画質 `18`, 標準 `23`, 軽量 `28`） |
| `encoder_preset` | `EncoderPreset` | default `.medium` | エンコード速度・圧縮効率トレードオフ |
| `loop_count` | `u16` | `0` = 無限ループ (既定) | `APNG` / `GIF` / `Animated SVG` のループ回数 |
| `show_hud` | `bool` | default `true` | カラーバー・変数名・時刻ラベルの描画有無 |

---

## 5. Cross-Platform Abstraction (`src/platform/*.zig`)

### `ShortcutDir`
| Field | Type | Description |
|-------|------|-------------|
| `label_jp` | `[]const u8` | ピッカー上の表示名（例: `"ホーム"`, `"ダウンロード"`, `"Windows ダウンロード"`, `"カレント"`） |
| `abs_path` | `[]const u8` | 実在確認済みの絶対パス（WSL環境では `/mnt/c/Users/<user>/Downloads` を自動登録） |

### `PlatformCapabilities`
| OS Target | Memory Map | Window & Vulkan Surface | Drag & Drop | Native File/Folder Dialog |
|-----------|------------|-------------------------|-------------|---------------------------|
| `linux` (`x86_64`, `aarch64`) | `std.posix.mmap` | XCB (`libxcb.so.1`) + `VK_KHR_xcb_surface` | X11 `Xdnd` v5 | `zenity` / `kdialog` -> 内蔵クリックピッカー |
| `windows` (`x86_64`) | `CreateFileMappingW` + `MapViewOfFile` | Win32 (`user32.dll`) + `VK_KHR_win32_surface` | `WM_DROPFILES` (`DragQueryFileW`) | Win32 / PowerShell Dialog -> 内蔵クリックピッカー |
| `macos` (`aarch64`, `x86_64`) | `std.posix.mmap` | Cocoa (`libobjc`) + `CAMetalLayer` + `VK_EXT_metal_surface` + `VK_KHR_portability_enumeration` | `NSFilenamesPboardType` / URL Drop | `osascript` Cocoa Dialog -> 内蔵クリックピッカー |
