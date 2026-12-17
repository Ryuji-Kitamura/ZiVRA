# Data Model: `002-viewer-studio`

## 1. `DatasetSequence` & `ZipArchiveSource` (`src/io/zip_source.zig`, `src/data/dataset_sequence.zig`)

### `SourceKind`
- `single_file`: 単一の `.vtk` / `.vtu` / `.csv` ファイル
- `file_list`: ディレクトリまたはワイルドカード・連番検出による複数ファイル系列
- `pvd_collection`: ParaView `.pvd` XML コレクションが参照する複数ステップ系列
- `zip_archive`: `.zip` アーカイブ内の1つ以上の対応エントリ系列

### `TimestepEntry`
| Field | Type | Constraints | Description |
|-------|------|-------------|-------------|
| `index` | `u32` | `0 <= index < total_steps` | 0始まりのステップ番号 |
| `time_value` | `f64` | `std.math.isFinite(time_value)` | 時刻値（`.pvd` の `timestep` 属性、または連番インデックス） |
| `label` | `[]const u8` | 非空 UTF-8、`len <= 256` | UI表示用の短いファイル/エントリ名 |
| `format` | `MeshFormat` | `.vtk_legacy \| .vtu_xml \| .csv` | パーサー種別 |
| `uncompressed_size` | `u64` | `<= max_entry_bytes` (既定 `512 MiB`) | 展開後バイトサイズ上限検査用 |

### `ZipLimits`
| Field | Type | Constraints | Description |
|-------|------|-------------|-------------|
| `max_entry_bytes` | `u64` | `> 0`, default `536_870_912` (`512 MiB`) | 単一エントリの最大展開サイズ（ZIPボム防止） |
| `max_entries` | `u32` | `> 0`, default `10_000` | アーカイブ内の最大走査エントリ数 |
| `verify_crc32` | `bool` | default `true` | 展開データのCRC32整合性検証フラグ |

---

## 2. `ViewportState` & `CameraController` (`src/render/camera.zig`, `src/ui/viewport_state.zig`)

### `CameraPreset`
- `isometric` (初期デフォルト斜め俯瞰)
- `front` (+Z 方向から見る正面)
- `top` (+Y または +Z 上方からの上面)
- `side` (+X 側面)

### `OrbitCamera`
| Field | Type | Constraints | Description |
|-------|------|-------------|-------------|
| `target` | `[3]f32` | 各成分 finite | 回転中心（初期値は `BoundingBox` 中心） |
| `distance` | `f32` | `min_dist <= distance <= max_dist`, `> 0` | 注視点からの距離 |
| `yaw_rad` | `f32` | `[-pi, pi]` 正規化 | 水平オービット角 |
| `pitch_rad` | `f32` | `[-1.50, 1.50]` クランプ（ジンバルロック防止） | 垂直エレベーション角 |
| `fov_y_rad` | `f32` | `0.2 <= fov_y_rad <= 1.5` | 垂直視野角（既定 `45 deg`） |

### `SliceConfig`
| Field | Type | Constraints | Description |
|-------|------|-------------|-------------|
| `enabled` | `bool` | `true \| false` | 断面スライス有効フラグ |
| `axis` | `Axis` | `.x \| .y \| .z` | 切断法線軸 |
| `normalized_pos` | `f32` | `0.0 <= normalized_pos <= 1.0` | バウンディングボックス内の正規化切断位置 |

### `PlaybackState`
| Field | Type | Constraints | Description |
|-------|------|-------------|-------------|
| `current_step` | `u32` | `0 <= current_step < total_steps` | 現在選択中のタイムステップ |
| `is_playing` | `bool` | `true \| false` | 自動再生中フラグ |
| `loop_enabled` | `bool` | default `true` | 末尾到達時の先頭ループフラグ |
| `fps` | `f32` | `0.5 <= fps <= 120.0`, default `15.0` | 再生フレームレート |

---

## 3. `GlyphAtlas` & UI Theme (`src/ui/ttf_rasterizer.zig`, `src/ui/glyph_atlas.zig`, `src/ui/overlay.zig`)

### `GlyphKey`
| Field | Type | Constraints | Description |
|-------|------|-------------|-------------|
| `codepoint` | `u21` | 有効 Unicode スカラー値 | UTF-8 デコード済み文字コード（未収録時は `U+25A1` / fallback glyph） |
| `px_size` | `u16` | `10 <= px_size <= 64` | ピクセルフォントサイズ（例: 本文 `16`, 見出し `20`, 目盛 `14`） |

### `GlyphMetrics`
| Field | Type | Constraints | Description |
|-------|------|-------------|-------------|
| `uv_min` / `uv_max` | `[2]f32` | `[0.0, 1.0]` | Vulkan `R8_UNORM` アトラス上のUV座標 |
| `size_px` | `[2]u16` | `<= atlas_dim` | ラスタライズ済みビットマップ幅・高さ |
| `bearing_px` | `[2]i16` | finite | ベースライン基準オフセット |
| `advance_px` | `f32` | `>= 0.0` | 次の文字への送り幅（数値モード時は等幅アドバンス） |

---

## 4. `ExportJob` (`src/export/png_writer.zig`, `src/export/video_exporter.zig`)

### `ExportFormat`
- `png`: 可逆圧縮 RGBA PNG
- `ppm`: Binary PPM (P6)
- `mp4`: `ffmpeg` パイプ経由 H.264 MP4（不在時は `png_sequence` へフォールバック）
- `png_sequence`: 指定ディレクトリ配下の連番 PNG (`frame_0000.png` ..)

### `AnimationMode`
- `none`: 単一静止画フレーム
- `timeseries`: `step_start .. step_end` を順次レンダリング
- `turntable`: `frame_count` かけて `yaw_rad` を $2\pi$ 回転
- `slice_sweep`: `frame_count` かけて `normalized_pos` を `0.0 -> 1.0` スイープ

### `ExportConfig`
| Field | Type | Constraints | Description |
|-------|------|-------------|-------------|
| `width` | `u32` | `64 <= width <= 7680` | 出力ピクセル幅 |
| `height` | `u32` | `64 <= height <= 4320` | 出力ピクセル高さ |
| `fps` | `u32` | `1 <= fps <= 120`, default `30` | 動画フレームレート |
| `frame_count` | `u32` | `1 <= frame_count <= 10_000` | `turntable` / `slice_sweep` 時の総フレーム数 |
| `show_hud` | `bool` | default `true` | カラーバー・時刻ラベルの焼き込み有無 |
