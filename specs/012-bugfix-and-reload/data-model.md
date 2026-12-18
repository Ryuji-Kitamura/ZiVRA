# Data Model: 不具合の直しと、フォルダの再読み込み（`012-bugfix-and-reload`）

型の名前と場所は、2026-12-17 の作業ツリーに合わせる。新しく足すものだけを書く。

---

## 1. 書き出しの確かめ

### 1.1 `ExportModalPhase`（`src/ui/ui_state.zig:182-192`）

今の 5 つ（`closed`・`configuring`・`exporting_progress`・`completed`・`failed`）に 1 つ足す。

- `confirm_fallback`: 動画を書けないので、連番PNG にするかを尋ねている。

### 1.2 `FallbackPrompt`（新規。`ui_state.zig`）

- `reason`: `export_config.FallbackReason`（`ffmpeg_not_found`・`encoder_unavailable`・`ffmpeg_failed`。`none` は入らない）。
- `tried`: 試した ffmpeg の場所の一覧（多くて 4。出どころ `--ffmpeg`・`P3_FFMPEG`・同梱・PATH と、パス）。固定長の配列と数で持ち、確保をしない。
- `codec`: 選んでいたコーデック（文に出す）。

状態の移り方:

```text
configuring --［書き出し］・動画・使える--> exporting_progress（今と同じ）
configuring --［書き出し］・動画・使えない--> confirm_fallback(reason = not_found | encoder_unavailable)
exporting_progress --FfmpegFailed--> confirm_fallback(reason = ffmpeg_failed)
confirm_fallback --［連番PNG で書き出す］--> exporting_progress（形式 = png_sequence）
confirm_fallback --［やめる］・Esc・スクリム--> configuring（設定はそのまま）
```

### 1.3 011 の `ui_shell.qnt` との照らし合わせ（表の試験）

`confirm_fallback` はモーダルの段階の 1 つとして、011 の不変条件に同じ形で当てはまることを、overlay の試験で確かめる。

| 場面 | 確かめること |
|---|---|
| メニューを開いたまま［書き出し］で `confirm_fallback` へ | メニューが閉じている（モーダルの間は一時的な物が無い） |
| `confirm_fallback` で Esc | `configuring` へ戻り、終了しない（Esc は 1 層だけ閉じる） |
| `confirm_fallback` でショートカットのキー（Ctrl+O など） | 何も起きない（モーダルの間は新しい命令を引かない） |
| `confirm_fallback` でスクリムを押す | `configuring` へ戻る |
| `confirm_fallback` へ移った直後 | 描き直しが立っている |

### 1.4 `UiAction`（`ui_state.zig:68` 付近）

- `export_fallback_accept`: ［連番PNG で書き出す］。host が控えた要求（`host.pending_fallback: ?ExportRequest`）の形式を `png_sequence` にして書き出しの流れへ入れる。
- ［やめる］は overlay の中だけで `configuring` に戻すので、新しい action は要らない。

---

## 2. CLI・MCP の指定

- `FfmpegFallback`（`src/export_config/export_config.zig:214`）に、文字列から読む関数を足す。
  - CLI: `fail` → `.fail`、`png-seq` → `.png_sequence`。ほかはエラー（大文字・小文字は区別しない。今の `--format` と同じ）。
  - MCP: `fail` → `.fail`、`png_sequence` → `.png_sequence`。ほかはエラー（`png-seq` も受ける。今の `format: "png-seq"` と同じ、`specs/current/spec.md:1277`）。
- `CameraPreset`（`src/render/camera.zig:7`）に `fit` を足す。`applyPreset(.fit)` は向きを変えない。`parsePreset`（`src/cli/flags.zig:78`）は `fit` を `.fit` にする。

---

## 3. 比較サマリ

- `WidgetKind`（`src/ui/overlay_layout.zig:595`）に 3 つ足す。
  - `compare_hud_header`: カードの見出し。
  - `compare_hud_row`: カードの行（`WidgetId` の番号 = 行の番号）。
  - `pane_label`: 並べて比較のペインの名前の札（番号 = ペインの番号）。
- `UiAction` に `toggle_compare_hud_collapsed` を足す（overlay の中で処理し、host は描き直すだけ）。行と札は今の `.layer_set_active = id` を返す。
- `StudioOverlay.compare_hud_collapsed: bool`（既定 `false`）。起動の間だけ持つ。書き出しの HUD には効かない。
- 行の矩形: `overlay_layout.compareHudRowRect(card, row_idx)` を新しく作り、描画（`studio_overlay.zig:6528-6529`）と当たり判定の両方で使う。

---

## 4. 再読み込み

### 4.1 `DatasetSequence.opened_from_directory`（新規。`src/mesh/dataset_sequence.zig`）

- `opened_from_directory: bool = false`。`openDirectory` を通ったときだけ `true`。
- 今の `.kind`（型 `SourceKind = { single_file, file_list, pvd_collection, zip_archive, tar_archive }`、`dataset_sequence.zig:16`）と、CLI・MCP が `source_kind` として出す値は変えない。
- 当初は新しい enum `source_kind` を足す案だったが、今の型の名前（`SourceKind`）と、CLI・MCP の出力の名前（`source_kind`）にぶつかるため、2026-12-17 の実装（T007）で bool 1 つに変えた。
- 再読み込みの対象は `opened_from_directory == true` の層だけ。

### 4.2 `LayerManager.replaceSeq`（新規。`src/mesh/layer_manager.zig`）

- 入力: 層の番号、新しい `DatasetSequence`。
- 動き: 古い `seq` を `deinit` し、新しいものを入れる。`step_cache.clear`、`uploaded_step = null`、`stats.step_count` を新しい数に。スカラーの番号（`active_scalar_idx`）が新しい中身で範囲の外なら 0。ただし、差し替えの時点ではメッシュを読んでいないのでスカラーの数が分からないことが多い。そのため、引数 `scalar_field_count: ?usize` で数が分かるときだけ確かめる。host は `null` を渡し、範囲の外の番号は今の流れ（`sanitizeScalarIdx`、読み込みで `ScalarFieldOutOfRange` を無視して既定のスカラーで描く）に任せる（2026-12-17 の実装で決めた）。
- 残すもの: `id`・`name`・`source_path`・`appearance`（配色・識別色・不透明度・ずらし）・`representation`・`visible`。
- 呼ぶ側（host）が、`loader.gpu_keys[id]` を消し、`resetDatasetShape` を呼ぶ。

### 4.3 `src/mesh/reload.zig`（新規。純粋な関数）

- `findStepByName(labels: []const []const u8, name: []const u8) usize`: 同じ名前があればその番号。無ければ、自然な順で `name` より前にある最後の番号。それも無ければ 0。空の一覧では 0。
- `countMissing(old: []const []const u8, new: []const []const u8) usize`: 古い一覧にあって新しい一覧に無い名前の数。

表の試験（`reload.qnt` の不変条件と照らす）:

| 古い一覧 | 表示 | 新しい一覧 | 選ぶ番号 | 消えた数 |
|---|---|---|---|---|
| a1, a2, a3 | a2 | a1, a2, a3, a4 | 1（a2） | 0 |
| a1, a2, a3 | a2 | a0, a1, a2, a3 | 2（a2） | 0 |
| a1, a2, a3 | a2 | a1, a3 | 0（a1） | 1 |
| a1, a2, a3 | a1 | a2, a3 | 0（a2。前が無いので最初） | 1 |
| a1, a2, a10 | a10 | a1, a2, a9 | 2（a9。自然な順で a10 より前） | 1 |
| a1 | a1 | （空） | 0（再読み込みは行わず、前の一覧を残す。FR-023） | — |

### 4.4 `Command.reload`（`src/ui/menu_model.zig:49-69`）

- キー: F5（`commandForKey`、`:165-170`。修飾キー無し、OS で同じ）。
- メニュー: 「ファイル」の「フォルダを開く…」の下に「再読み込み」、表記は `F5`。
- 文字の入力中・モーダルの間は引かない（今の命令と同じ）。
