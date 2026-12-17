# Implementation Plan: Multi-Simulation Comparison Studio, Desktop Polish & Foundation Hardening (`005-simulation-comparison`)

**Branch**: `005-simulation-comparison` | **Date**: 2026-12-11 | **Spec**: [spec.md](file:///home/kitamura/projects/p3/specs/005-simulation-comparison/spec.md)

**Input**: Feature specification from [specs/005-simulation-comparison/spec.md](file:///home/kitamura/projects/p3/specs/005-simulation-comparison/spec.md), technical decisions from [research.md](file:///home/kitamura/projects/p3/specs/005-simulation-comparison/research.md), data definitions from [data-model.md](file:///home/kitamura/projects/p3/specs/005-simulation-comparison/data-model.md), and contracts from [contracts/cli-and-mcp.md](file:///home/kitamura/projects/p3/specs/005-simulation-comparison/contracts/cli-and-mcp.md).

---

## Summary

`004-ux-and-layers`（コミット `605c622`）のマルチレイヤー基盤を、**「複数のシミュレーション結果を定量的・視覚的に比較するためのプロ仕様デスクトップスタジオ」**へと進化させると同時に、Windows 実機評価フィードバック（5 件）およびコードレビュー採用項目（`A1〜A4`, `B1〜B5`, `C1〜C5`, `D1〜D2`）を手戻りゼロの依存順序で実装する：

1. **Phase 3b — 比較レンダリング基盤・共通同期計画・非同期マルチレイヤーワーカー（`A3` コア, `A4`, `C1〜C5`）**:
   - **128B PushConstant 厳守シェーダ拡張**: `shaders/mesh.frag` の `display_params.w` 符号＋絶対値エンコーディングにより、Vulkan 最小保証 128 bytes を 1 バイトも超えずに **不透明度 `opacity` (`0.05..1.0`)** と **配色モード（Viridis スカラー vs 単色ティント `tint_rgb`）** を表現。3D オフセット `offset: [3]f32` は CPU 側で列優先 `mvp` 平行移動・視点ベクトル `eye - offset`・ローカル断面平面 `d + dot(n, offset)` へ畳み込み、頂点バッファ再転送ゼロで適用。
   - **2 パス不透明／半透明パイプライン & Side-by-Side マルチビューポート**: `MeshPipelines` にアルファブレンド用 3 パイプライン（`depthTest = true`, `depthWrite = false`, `SRC_ALPHA / ONE_MINUS_SRC_ALPHA`）を追加。`overlay` 時は不透明パス → 半透明パスの 2 パス描画、`side_by_side` 時は `computeComparisonPanes` に従い可視レイヤーごとの動的 `VkViewport` / `VkScissor` とペインアスペクト比投影行列で分割描画したのち、フル画面ビューポートへ復帰して UI・1px 区切り線・ペイン名バッジ・比較 HUD サマリを描画。
   - **単一純粋関数 `planSlotSync` と原子マルチレイヤー非同期ワーカー**: `LayerManager` に `LayerStepCache`（ステップ単位 `SoaMesh` メモ化）・`LayerStats`（`min/max/mean`）・`planSlotSync`（共通カラースケール `[min_all, max_all]`・オフセット込み結合 AABB 断面基準・余剰スロット削除）を集約。`addLayerFromPaths` のロック外オープンと、全可視レイヤー `0..N-1` をワーカー側で一括キャッシュ・スライスして単一ペイロードで原子コミットする非同期パイプラインにより、断面ドラッグ時の再パースゼロと再生時のレイヤー間フレームずれゼロ（`atomicMultiLayerSyncInv`）を両立。
2. **Phase 3a — 土台精度・安全性強化 ＆ Windows デスクトップ UX 磨き込み（`A1`, `A2`, `B1〜B5`）**:
   - `std.Io.Dir.statFile` による実 `mtime.nanoseconds` 取得（ピッカー更新日時順の本実装）、`TarLimits.max_name_bytes = 64 KiB`、tar 内 `.pvd` 二分探索 `O((M+N) log N)`、`gunzipAlloc` `ISIZE` 事前確保。
   - Windows `exe.subsystem = .windows` ＋ CLI 実行時のみの動的 `AttachConsole`、`OrbitCamera.fitBoundsKeepOrientation`（「全体表示」と「等角」の分離）、ツールバー重複「表現」ボタン削除、アクティブレイヤーへの右側 HUD 全項目連動、Esc 誤終了抑止、`FNERR_BUFFERTOOSMALL` トースト、GUI 書き出し連番採番（上書き防止）。
3. **Phase 3c — CLI / MCP 比較契約・診断強化・ファザー拡張（`D1`, `D2`, `A3` MCP 接続）**:
   - CLI `--layout` / `--color-scale` / `--layer-opacity` / `--layer-tint` / `--layer-offset` / `--auto-space-x` と未知サブコマンド・ヘッドレス終了コード整備。
   - MCP `p3_configure_comparison` 追加、`p3_configure_layer` 拡張、`p3_render_snapshot` の `layer_stats` とレイヤー名付きエラー、MCP Vulkan 多層スナップショット統合テスト、複数ヘッダ/PAX/LongLink 到達 TAR ファザー、レイヤー削除 1 段 Undo。
4. **Phase 4〜6 — Spec-Kit 全検証ゲート・UI 目視監査・Windows `ReleaseFast` 配布**:
   - `spirv-val`、`quint run` / `quint verify`、`zig build test`（`validation_errors: 0`）、`--fuzz=5K`、比較 UI オフスクリーン PNG 目視検査、5 ターゲットクロスビルド、`p3.exe` 出力。

---

## Technical Context

- **Language/Version**: Zig `0.17.1`（外部 C/C++ FFI ゼロ、`@cImport` 不使用）
- **Graphics & Shaders**: Vulkan `1.4`（動的ロード、`PushConstants` 128 bytes 厳守）、GLSL 450（`glslangValidator -V` + `spirv-val` 検証済み `shaders/spv/*.spv`）
- **Formal Verification**: [layer_sync.qnt](file:///home/kitamura/projects/p3/specs/005-simulation-comparison/layer_sync.qnt)（7 不変条件：`uiRedrawConsistencyInv`, `popupExclusivityInv`, `exportProgressFlushInv`, `globalStepBoundsInv`, `atomicMultiLayerSyncInv`, `unifiedColorScaleInv`, `sideBySidePaneInv`）
- **Targets**: `x86_64-linux`, `aarch64-linux`, `x86_64-windows` (`.windows` GUI subsystem), `aarch64-macos`, `x86_64-macos`

---

## Constitution Check

| Principle | Gate Verification | Status |
|-----------|-------------------|--------|
| **I. 単一言語＋GPU 構成（FFI 境界ゼロ）** | マルチビューポート比較、半透明ブレンド、非同期マルチレイヤーキャッシュ、Win32 `AttachConsole` 動的ロードまですべて純粋 Zig + Vulkan 1.4 で完結。`@cImport` ゼロ。 | PASS |
| **II. 明示的メモリ制御と SoA データ指向設計** | 3D 位置オフセットは GPU SoA 頂点バッファ（`xs, ys, zs`）を一切書き換えず列優先 MVP と断面 `d` 補正で処理。`LayerStepCache` は各レイヤー最大 1 ステップ分の `SoaMesh` のみを明示保持し、`gunzipAlloc` も上限キャップ付き `ISIZE` で事前確保。 | PASS |
| **III. 形式検証・ファジング・Vulkan 検証ゲート** | Quint モデル検査で発見した「非スライス時の UI オフセット変更が実行中ワーカーのコミットで古い値に上書きされる競合」を設計段階で解消（コミット適用時は常に `LayerManager` のライブ `appearance` を参照）。`spirv-val`、`validation_errors: 0`、`>= 5,000` fuzz runs を必須ゲート化。 | PASS |
| **IV. 0.2秒起動・CLI ファースト** | Windows `.windows` サブシステム化後も CLI 実行時は `AttachConsole` / リダイレクト維持で `< 0.2s` 動作を保ち、比較レイアウト・共通スケール・不透明度・オフセットを CLI / MCP に完全公開。 | PASS |
| **V. Spec Kit 自律実装ループ** | `spec.md` → `research.md` / `data-model.md` / `contracts/` → `layer_sync.qnt` 検証 → `plan.md` → `tasks.md` → 実装 → 検証ゲートを遵守。 | PASS |
| **VI. クロスプラットフォーム第一級サポート** | Win32 専用 API（`AttachConsole`, `CommDlgExtendedError`）はすべて `builtin.os.tag == .windows` 分岐＋動的ロードに隔離し、5 ターゲットクロスビルドを維持。 | PASS |

---

## Deep Architecture Design (Phase 3b Core)

### 1. 128-Byte PushConstant Packing & Coordinate Math (`shaders/mesh.frag`, `src/render/vk_context.zig`)

`PushConstants` layout remains **128 bytes** (`@sizeOf(PushConstants) == 128`):
- `mvp: [16]f32` (64B): `translateMvp(view_proj, slot.appearance.offset)` where column 3 (`mvp[12..16]`) is `vp * vec4(ox, oy, oz, 1.0)`.
- `slice_plane: [4]f32` (16B): For world-space slice plane `(a, b, c, d)`, slot receives `(a, b, c, d + a*ox + b*oy + c*oz)` so `dot(n, p_local) + d_local == dot(n, p_world) + d`.
- `scalar_params: [4]f32` (16B): `(effective_min, effective_max, slice_mode, point_size_px)`, where `[effective_min, effective_max]` comes from `planSlotSync` (unified across visible scalar layers when `ColorScaleMode.global_unified`, or slot-local when `.per_layer`).
- `light_params: [4]f32` (16B): `(eye_x - ox, eye_y - oy, eye_z - oz, shading_mode)` so `pc.light_params.xyz - p_local == eye_world - p_world`.
- `display_params: [4]f32` (16B):
  - `rgb`: `slot.appearance.tint_rgb` when `slot.appearance.color_mode == .solid_tint`, or `display.defaultGeometryColor()` when `color_mode == .scalar_colormap` without scalar data.
  - `w` (`encodeColorAndOpacity(use_viridis, opacity)`):
    - `w < 0.0`: Viridis scalar colormap with `alpha = clamp(-w, 0.05, 1.0)`.
    - `w == 0.0`: Legacy Viridis scalar colormap with `alpha = 1.0` (100% backward-compatible).
    - `w > 0.0`: Solid RGB (`display_params.rgb`) with `alpha = clamp(w, 0.05, 1.0)` (`w == 1.0` is legacy opaque default color).

### 2. Opaque / Translucent 2-Pass & Side-by-Side Multi-Viewport Rendering (`src/render/vk_context.zig`)

- **`MeshPipelines`**:
  - Opaque set (`tri`, `line`, `point`): `depthTestEnable = VK_TRUE`, `depthWriteEnable = VK_TRUE`, `blendEnable = VK_FALSE`.
  - Translucent set (`tri_blend`, `line_blend`, `point_blend`): `depthTestEnable = VK_TRUE`, `depthWriteEnable = VK_FALSE`, `blendEnable = VK_TRUE` (`SRC_ALPHA`, `ONE_MINUS_SRC_ALPHA`, alpha `ONE`, `ONE_MINUS_SRC_ALPHA`).
- **`ComparisonLayoutMode.overlay`**:
  1. Full-framebuffer viewport & scissor (`0, 0, fb_width, fb_height`).
  2. Pass 1: Draw all visible slots with `opacity >= 0.999` using opaque pipelines.
  3. Pass 2: Draw all visible slots with `opacity < 0.999` in layer index order using translucent pipelines.
- **`ComparisonLayoutMode.side_by_side`**:
  1. Collect visible layer indices (`vis_indices`). If `vis_indices.len <= 1`, fall back to `.overlay` full-viewport path.
  2. Compute `PaneGrid = layer_manager.computeComparisonPanes(fb_width, fb_height, vis_indices.len)`.
  3. For each pane `p` (`layer_idx = vis_indices[p.item_index]`):
     - Set `VkViewport` and `VkScissor` to `p.rect` (clamped to integer framebuffer bounds, width/height >= 1).
     - Compute `vp = orbit_cam.viewProjMatrix(p.rect.w / @max(p.rect.h, 1.0))` so each pane preserves true 3D aspect ratio without stretching.
     - Draw slot `layer_idx` (opaque or translucent pipeline based on `slot.appearance.opacity`).
  4. **Mandatory Reset**: Restore full-framebuffer `VkViewport` and `VkScissor` (`0, 0, fb_width, fb_height`) before recording the UI overlay draw so pane dividers, pane badges, HUDs, and modals render unclipped.

### 3. Atomic Multi-Layer Async Worker & Live-Appearance Rule (`src/data/layer_manager.zig`, `src/render/vk_context.zig`)

- **Quint-Verified Live-Appearance Rule**:
  - `StudioStepPayload` carries an array of per-layer mesh payloads (`slots: []LayerStepOutput`), the shared world-space `slice_plane`, and `union_shifted_bbox` for `req.epoch`.
  - Each `Layer` in `StudioLoader.layers` holds its own `LayerStepCache` (`cached_step`, `cached_scalar_idx`, `cached_mesh`, `cached_bbox`, `stats`).
  - Under `loader.mutex`, `studioWorkerMain` iterates all `layers.items[0..N]`:
    - Reuses `layer.step_cache.cached_mesh` whenever `cached_step == local_step` and scalar projection hasn't reset to `null` (`0` disk reads / `0` `.gz` inflations during slice dragging, scalar switching, offset nudging, or static-layer timeline playback!).
    - Computes `union_shifted_bbox` across all visible layers (`shiftedBBox(raw_bbox, layer.appearance.offset)`).
    - Slices each visible layer against `localSlicePlane(world_plane, layer.appearance.offset)` with `CancelCtx` checking `workerShouldAbort(req.epoch)` between layers.
  - When the UI thread polls `ctrl.uiPollCommit()`:
    - Uploads changed slot meshes for `0..N` in a single frame (`atomicMultiLayerSyncInv`: zero inter-layer timestep skew).
    - **Always** applies live `layer.appearance` and `planSlotSync` `effective_scalar_range` from `loader.layers` (never overwriting live UI-thread offset/opacity/tint changes made while an unsliced worker job was in flight, per the race caught and verified by Quint!).
  - When `slice_enabled == true`, changing a layer's `offset` or `visible` bumps a `scene_version: u32` / re-triggers `ctrl.userUpdateViewportParams` so the worker re-slices against the updated `union_shifted_bbox` using the in-memory `LayerStepCache`.

---

## Project Structure & Touchpoints

```text
specs/005-simulation-comparison/
├── spec.md                      # FR-001〜FR-015, SC-001〜SC-004
├── checklists/requirements.md   # 要件品質チェックリスト
├── research.md                  # Zig 0.17.1 実ソース裏取り＆技術判断
├── data-model.md                # ComparisonConfig, LayerAppearance, LayerStats, SlotSyncPlan 等
├── contracts/cli-and-mcp.md     # CLI 比較フラグ & MCP 12 ツール契約・後方互換一覧
├── quickstart.md                # 実機＆自動検証シナリオ
├── layer_sync.qnt               # 7 不変条件 Quint 形式仕様（quint run & quint verify 検証済み）
├── plan.md                      # 本アーキテクチャ設計書
└── tasks.md                     # 3b → 3a → 3c → 4〜6 の依存関係順タスク分解

build.zig                        # [3a] Windows .windows GUI サブシステム設定
shaders/
├── mesh.frag                    # [3b] display_params.w 符号・不透明度デコード + alpha 出力
└── spv/mesh.frag.spv            # [3b] glslangValidator -V + spirv-val 検証済みバイナリ
src/
├── data/
│   ├── layer_manager.zig        # [3b] ComparisonConfig, LayerAppearance, LayerStats, LayerStepCache, computeComparisonPanes, planSlotSync
│   └── dataset_sequence.zig     # [3a] Dir.statFile 化 + tar 内 .pvd ソート二分探索
├── io/
│   └── tar_source.zig           # [3a] max_name_bytes=64KiB + gunzipAlloc ISIZE 事前確保 / [3c] 多段ヘッダファザー
├── platform/
│   └── dialog.zig               # [3a] CommDlgExtendedError FNERR_BUFFERTOOSMALL -> DialogResult.too_many
├── render/
│   ├── camera.zig               # [3a] OrbitCamera.fitBoundsKeepOrientation
│   └── vk_context.zig           # [3b] 半透明パイプライン、Side-by-Side 描画、オフセット/ティント、全レイヤー非同期ワーカー / [3a] HUD連動・Esc抑止・非上書き保存
├── ui/
│   └── studio_overlay.zig       # [3b] レイヤー比較コントロール、Side-by-Side 区切り＆ラベル、比較 HUD サマリ / [3a] 実 mtime・表現ボタン削除・全体表示分離
├── export/
│   └── video_exporter.zig       # [3b] 比較設定（共通スケール・Side-by-Side・不透明度・ティント・オフセット）対応
├── cli/
│   └── commands.zig             # [3a] Win32 AttachConsole / [3c] 比較 CLI フラグ＆終了コード整備
└── mcp/
    └── server.zig               # [3c] p3_configure_comparison, layer_stats, planSlotSync 接続, レイヤー名エラー, Vulkan 多層テスト
```

---

## Self-Contained Guardrails (Zig `0.17.1` & Preserved Invariants)

1. **Zig `0.17.1` API**:
   - `std.ArrayList(T) = .empty` (pass `gpa` to `append`, `ensureTotalCapacity`, `toOwnedSlice`, `deinit`).
   - `dir.statFile(io, sub_path, .{})` returns `Stat` with `st.mtime.nanoseconds` (`i96` -> `@as(i128, st.mtime.nanoseconds)`).
   - Zero `@cImport`; dynamic Win32 calls (`kernel32.dll` `AttachConsole`, `comdlg32.dll` `CommDlgExtendedError`) guarded by `if (builtin.os.tag == .windows)`.
2. **PushConstants Size Invariant**:
   - `comptime { std.debug.assert(@sizeOf(PushConstants) == 128); }` MUST hold in `src/render/vk_context.zig`.
3. **Preserved Existing Tests**:
   - `src/platform/dialog.zig` `backendsFor(.windows)` test and `src/ui/studio_overlay.zig` standalone `[フォルダを選択]` picker test MUST stay green.
   - All new struct fields on `UiSnapshotState`, `LayerRowView`, `RenderParams`, and `ExportConfig` MUST carry default values so existing single-layer & multi-layer call sites remain backward-compatible.
