---
description: "Dependency-ordered task list for 005-simulation-comparison (Multi-Simulation Comparison, Async Multi-Layer Cache, Desktop Polish & Foundation Hardening)"
---

# Tasks: Multi-Simulation Comparison Studio, Desktop Polish & Foundation Hardening (`005-simulation-comparison`)

**Input**: Design documents from `/specs/005-simulation-comparison/` ([spec.md](file:///home/kitamura/projects/p3/specs/005-simulation-comparison/spec.md), [plan.md](file:///home/kitamura/projects/p3/specs/005-simulation-comparison/plan.md), [research.md](file:///home/kitamura/projects/p3/specs/005-simulation-comparison/research.md), [data-model.md](file:///home/kitamura/projects/p3/specs/005-simulation-comparison/data-model.md), [contracts/cli-and-mcp.md](file:///home/kitamura/projects/p3/specs/005-simulation-comparison/contracts/cli-and-mcp.md), [quickstart.md](file:///home/kitamura/projects/p3/specs/005-simulation-comparison/quickstart.md), [layer_sync.qnt](file:///home/kitamura/projects/p3/specs/005-simulation-comparison/layer_sync.qnt))

**Prerequisites**: `004-ux-and-layers` baseline (`605c622`), `specs/005-simulation-comparison/layer_sync.qnt` verified (`quint run` & `quint verify`)

---

## Phase 3b: 比較機能コア・Vulkan マルチビューポート／半透明描画・非同期マルチレイヤーキャッシュ（`A3` コア, `A4`, `C1〜C5`） — *[Recommended: Carbon]*

**Purpose**: 複数シミュレーション比較の中核となるデータ構造（`ComparisonConfig`, `LayerAppearance`, `LayerStats`, `LayerStepCache`, `planSlotSync`）と Vulkan 描画パイプライン・非同期マルチレイヤーワーカーを先に確立し、後続の UX 修正（3a）や CLI/MCP 公開（3c）がそのまま利用できる土台を完成させる。

- [x] T001 [P] [US1] Extend `shaders/mesh.frag` to decode packed `color_source` + `opacity` (`0.05..1.0`) from `pc.display_params.w` while keeping `PushConstants` strictly at 128 bytes and backward-compatible with `0.0` / `1.0`, output `vec4(color, alpha)`, and recompile + validate `shaders/spv/mesh.frag.spv` via `glslangValidator -V` and `spirv-val` (`FR-012`, `SC-002`, `SC-004`)
- [x] T002 [P] [US1] [US3] Extend `src/data/layer_manager.zig` with `ComparisonLayoutMode` (`overlay` / `side_by_side`), `ColorScaleMode` (`global_unified` default / `per_layer`), `LayerColorMode` (`scalar_colormap` / `solid_tint`), `ComparisonConfig`, `LayerAppearance` (round-robin Pro Studio tint palette, `opacity`, `offset`), `LayerStats` (`computeMeshStats` min/max/mean), `LayerStepCache` (single-step `SoaMesh` memoization), `autoSpaceLayersX` / `resetLayerOffsets`, `computeComparisonPanes` (`1×1`..`3×3`), `shiftedBoundingBox` / `localSlicePlane`, and pure `planSlotSync` + unit tests (`FR-003`, `FR-004`, `FR-010`..`FR-014`)
- [x] T003 [US1] [US3] Upgrade `src/render/vk_context.zig` for multi-simulation comparison & atomic async multi-layer loading:
  - Add alpha-blended pipelines (`tri_blend`, `line_blend`, `point_blend` with `depthWriteEnable = VK_FALSE`, `SRC_ALPHA / ONE_MINUS_SRC_ALPHA`) to `MeshPipelines`,
  - Add `LayerAppearance` & `effective_scalar_range` to `GpuMeshSlot` and `ComparisonLayoutMode` to `RenderParams`,
  - Implement CPU-folded `translateMvp(vp, offset)`, `eye - offset`, `localSlicePlane`, 2-pass opaque -> translucent draw ordering in `overlay` mode, and dynamic per-pane `VkViewport`/`VkScissor` + pane-aspect projection + full-window UI viewport restore in `side_by_side` mode,
  - Move `DatasetSequence.open` / `openPaths` outside `loader.mutex` in `addLayerFromPaths` (`FR-004` / 案 13), and unify `studioWorkerMain` + `StudioStepPayload` to cache & slice all visible layers `0..N-1` atomically via `LayerStepCache` and `planSlotSync` while preserving live UI `LayerAppearance` on commit (`FR-003`, `FR-004`, `FR-010`..`FR-013`, `SC-002`, `SC-003`)
- [x] T004 [US1] Implement comparison UI controls & HUD in `src/ui/studio_overlay.zig` and sync `src/export/video_exporter.zig`:
  - Add comparison controls in the **「レイヤー」** panel (layout **重ね合わせ / 並べて比較**, color scale **共通レンジ / 個別レンジ** + common scalar apply, **X並列配置 / 位置リセット**, per-layer **スカラー / 単色** tint cycle, opacity control, and `-X / +X` offset nudge),
  - Render Side-by-Side 1px hairline pane dividers + top-left pane layer badges (shifted clear of open panels/cards that would cover them), and the **比較 HUD サマリ** card (`min / max / mean` + `step / time` per visible layer),
  - Wire comparison actions in `vk_context.zig` and propagate `ComparisonConfig` / `planSlotSync` / `LayerAppearance` into `src/export/video_exporter.zig` (raster + vector SVG) + unit/integration tests (`FR-010`..`FR-014`, `SC-002`)

**Checkpoint (End of 3b)**: 共通カラースケール統一・Side-by-Side 分割ビューポート・半透明＆単色ティント・3D 位置オフセット・比較 HUD サマリ・全レイヤー非同期ステップキャッシュが GUI とエクスポータで動作し、`zig build test` が全件通過する。

---

## Phase 3a: 土台精度・安全性改善 ＆ Windows デスクトップ UX 磨き込み（`A1`, `A2`, `B1〜B5`） — *[Recommended: Neon]*

**Purpose**: ピッカー実 `mtime` 並び替え、`.tar`/`.gz` 計算量・メモリ保護、Windows 黒コンソール完全解消、全体表示／等角分離、重複ボタン削除、アクティブレイヤー HUD 完全連動、誤操作防止を実装する。

- [x] T005 [P] [US3] Replace `openFile`+`stat`+`close` with `std.Io.Dir.statFile` in `src/ui/studio_overlay.zig` (`refreshFilePickerEntries`) and `src/data/dataset_sequence.zig`, populate real `PickerEntry.mtime_ns = @as(i128, st.mtime.nanoseconds)`, extract pure `buildPickerEntryFromStat`, and add a real-directory `modified_desc` ordering test (`FR-001`, `SC-003`)
- [x] T006 [P] [US3] Harden `.tar` / `.gz` in `src/io/tar_source.zig` and `src/data/dataset_sequence.zig`: add `TarLimits.max_name_bytes = 64 * 1024` guarding `'L'` and `'x'` headers before allocation, pre-size `gunzipAlloc` output buffer via capped `ISIZE` (`@min(isize, max_out, compressed_len * 1032)`), and add characterization tests + sorted binary-search `O((M+N) log N)` lookup for TAR-internal `.pvd` resolution (`FR-002`, `SC-003`)
- [x] T007 [P] [US2] Set `exe.subsystem = .windows` for Windows targets in `build.zig` and add dynamic `kernel32.dll` `AttachConsole(ATTACH_PARENT_PROCESS)` (preserving already-valid redirected `STD_OUTPUT_HANDLE` / `STD_ERROR_HANDLE`) for CLI subcommands in `src/cli/commands.zig` so double-clicking `p3.exe` creates zero console window (`FR-005`, `SC-001`)
- [x] T008 [US2] Separate `全体表示` from `等角` and clean up toolbar & active-layer HUD:
  - Add `OrbitCamera.fitBoundsKeepOrientation(bbox)` in `src/render/camera.zig` and `UiAction.fit_camera` in `src/ui/studio_overlay.zig` + `src/render/vk_context.zig`,
  - Remove the redundant `表現` button from `toolbar_buttons` in `src/ui/studio_overlay.zig` (updating toolbar button tests),
  - Bind all right-HUD fields (`dataset_label`, `vertex_count`, `cell_count`, `step_time`, `scalar_choices`, `scalar_min`/`scalar_max`) to the focused active layer in `src/render/vk_context.zig` (`FR-006`, `FR-007`, `FR-008`, `SC-001`)
- [x] T009 [US2] [US3] Add accidental-action & silent-failure guards:
  - Stop `Escape` from exiting the app when no modal/popup is open in `src/render/vk_context.zig` (keep window close / `Ctrl+Q`),
  - Detect `CommDlgExtendedError() == 0x3003` (`FNERR_BUFFERTOOSMALL`) in `src/platform/dialog.zig` returning `DialogResult.too_many` and show Japanese toast in `src/render/vk_context.zig`,
  - Add `resolveNonClobberPathAlloc` (`_001`..`_999` auto-numbering) for GUI exports in `src/export/video_exporter.zig` / `src/render/vk_context.zig` so existing files are not silently overwritten (`FR-009`, `SC-001`)

**Checkpoint (End of 3a)**: Windows 実機での黒窓残存・カメラ操作・HUD 連動・ピッカー更新日時順・誤終了・無言失敗がすべて解消される。

---

## Phase 3c: CLI / MCP 比較契約・テスト強化・Undo 導線（`D1`, `D2`, `A3` MCP 接続） — *[Recommended: Neon]*

**Purpose**: 比較ワークフローを CLI と MCP 12 ツールへ完全公開し、ファザー多段ヘッダ到達・MCP Vulkan 多層テスト・レイヤー構成復元テストで安全網を完成させる。

- [x] T010 [P] [US4] Add CLI comparison flags (`--layout`, `--color-scale`, `--compare-hud`/`--no-compare-hud`, `--layer-opacity`, `--layer-color-mode`, `--layer-tint`, `--layer-offset`, `--auto-space-x`) and D2 exit-code rules (unknown bare word -> exit `2`, headless no-arg `p3` -> usage + exit `0`) with characterization tests in `src/cli/commands.zig` (`FR-015`)
- [x] T011 [P] [US4] Extend `src/mcp/server.zig` to use `layer_manager.planSlotSync`, add `p3_configure_comparison` (12 MCP tools total), extend `p3_configure_layer` (`opacity`, `color_mode`, `tint_rgb`, `offset`), include `layer_stats` + global timeline `current_step`/`total_steps` in `p3_render_snapshot`, include `layer_id` and `name` in layer load errors, and add Vulkan-backed multi-layer MCP snapshot integration tests (`FR-003`, `FR-014`, `FR-015`)
- [x] T012 [P] [US3] [US4] Upgrade `"fuzz tar archive reader"` in `src/io/tar_source.zig` to repair multi-block header checksums / mutate multi-entry PAX+LongLink seeds (`>= 5,000` runs), and add 1-step layer removal Undo toast (`UiAction.undo_layer_change`) or multi-layer D&D prompt (`FR-002`, `FR-015`)

---

## Phase 4–6: Spec-Kit 検証ゲート・UI 目視監査・Windows `ReleaseFast` 配布 — *[Recommended: Neon -> Hydrogen]*

- [x] T013 [US1]..[US4] Run full automated verification gates: `spirv-val` on all shaders, `quint run` & `quint verify` on `specs/005-simulation-comparison/layer_sync.qnt`, `zig build test --summary all` (`validation_errors: 0`), and `zig build test -Doptimize=ReleaseSafe --fuzz=5K` across `zip_source`, `tar_source`, and `gzip` fuzzers (`SC-003`, `SC-004`)
- [x] T014 [US1] [US2] Generate offscreen PNG screenshots covering (a) toolbar without `表現` + active-layer HUD sync, (b) Side-by-Side 2-pane synchronized comparison with pane labels, (c) Overlay mode with 45% (opacity `0.45`, US1/AC3) translucent solid-tint layer, (d) Auto-Space X offset comparison, and (e) Comparison HUD stats table (`min / max / mean`), and visually inspect every PNG via `read_file` (`SC-001`, `SC-002`)
- [x] T015 [US1]..[US4] Run 5-target cross-builds (`x86_64-linux`, `aarch64-linux`, `x86_64-windows`, `aarch64-macos`, `x86_64-macos`), verify Windows PE GUI subsystem header, build `zig build -Dtarget=x86_64-windows -Doptimize=ReleaseFast`, and copy `zig-out/bin/p3.exe` to `/mnt/c/Users/kitamura/Downloads/p3.exe` (`SC-001`, `SC-004`)
