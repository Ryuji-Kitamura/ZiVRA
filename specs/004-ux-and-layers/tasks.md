---
description: "Dependency-ordered task list for 004-ux-and-layers (11 user-agreed UX, typography, Pro Studio UI, Explorer, Export feedback, SVG shading, and Multi-Layer VTK improvements)"
---

# Tasks: P3 Pro Desktop Studio UX, Native Explorer & Archive Workflow, Crisp HiDPI Typography, Export Feedback & Multi-Layer Synchronized Overlay (`004-ux-and-layers`)

**Input**: Design documents from `/specs/004-ux-and-layers/` ([spec.md](file:///home/kitamura/projects/p3/specs/004-ux-and-layers/spec.md), [plan.md](file:///home/kitamura/projects/p3/specs/004-ux-and-layers/plan.md), [research.md](file:///home/kitamura/projects/p3/specs/004-ux-and-layers/research.md), [data-model.md](file:///home/kitamura/projects/p3/specs/004-ux-and-layers/data-model.md), [contracts/cli-and-mcp.md](file:///home/kitamura/projects/p3/specs/004-ux-and-layers/contracts/cli-and-mcp.md), [quickstart.md](file:///home/kitamura/projects/p3/specs/004-ux-and-layers/quickstart.md), [layer_sync.qnt](file:///home/kitamura/projects/p3/specs/004-ux-and-layers/layer_sync.qnt))

**Prerequisites**: `003-cross-platform` baseline (`003f51a`), `layer_sync.qnt` verified (`quint run` & `quint verify` -> `[ok] No violation found`)

**Self-Contained Notes (No Zig / Spec-Kit CLI Required to Read)**:
- タスクは手戻りが一切発生しない **Phase 1 → Phase 6 の依存関係順** に並んでいます。
- Zig `0.17.1` の API 規約（Unmanaged `std.ArrayList(T) = .empty`、`std.Io`、`std.compress.flate.Decompress`、C FFI 禁止）および破壊してはならない既存テスト不変条件（`dialog.zig:244`、`studio_overlay.zig:4421`）は [plan.md](file:///home/kitamura/projects/p3/specs/004-ux-and-layers/plan.md) に明記されています。

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Disjoint files within the same phase; safe to implement in parallel
- **[Story]**: Target user story (`[US1]`..`[US5]`)

---

## Phase 1: データ入力基盤（`.tar` / `.tar.gz` / `.tgz` / `.gz` ＆ 連番複数ファイル/フォルダ読込）

**Purpose**: 先に読み込み基盤と対応拡張子判定を確定させることで、後続の D&D 起動・Win32 Explorer フィルタ・アプリ内ピッカー・マルチレイヤー追加がすべて同じ入力 API を再利用できるようにする。

- [x] T001 [P] [US1] Implement pure-Zig in-memory `.tar` / `.tar.gz` / `.tgz` / single `.gz` archive reader in `src/io/tar_source.zig`: use `std.compress.flate.Decompress` (`.gzip` container, `flate.max_window_len` buffer) with `max_entry_bytes` (`512 MiB`) / `max_total_uncompressed_bytes` (`2 GiB`) / `max_entries` (`10_000`) bomb guards + 1-byte overflow probe, parse POSIX ustar / PAX `typeflag='x'` / GNU LongLink `typeflag='L'` with checksum validation, skip directories and AppleDouble (`._*`, `__MACOSX/`, `.DS_Store`), and add unit + `std.testing.fuzz` tests (`>= 5,000` runs) (`FR-001`, `FR-012`)
- [x] T002 [US1] Update dataset/archive extension helpers in `src/platform/paths.zig` (`.tar`, `.tar.gz`, `.tgz`, `.gz`, `.vtk.gz`, `.vtu.gz`, `.vtp.gz`, `.vti.gz`, `.vts.gz`, `.vtr.gz`, `.csv.gz`) and extend `src/data/dataset_sequence.zig`: add `SourceKind.tar_archive` + `EntrySource.tar_entry` / `owned_bytes`, support `.tar`/`.tar.gz`/`.tgz` (including archive-internal `.pvd` resolution & `1F 8B` magic-byte detection) and single `.gz` files in `DatasetSequence.open`, add `DatasetSequence.openPaths(io, gpa, paths)` to natural-sort multiple sequential files into one timeseries, and add unit tests (`FR-001`, `FR-002`, `SC-001`)

**Checkpoint**: 単一/連番/フォルダ/ZIP に加え、`.tar` / `.tar.gz` / `.tgz` / `.vtk.gz` 等が一時ファイルゼロで `DatasetSequence` から読み込める。

---

## Phase 2: 起動体験・文字鮮明化・脱「AI っぽい UI」デザイン刷新

**Purpose**: ダブルクリック直接起動・D&D 一括投入を整え、同時に文字滲み（HiDPI / ピクセルスナップ / シェーダ）と「AI っぽい UI」（青みスレート＋蛍光シアン＋丸すぎる角丸・ピル乱用）を刷新し、Phase 3〜5 の新パネル群を最初からプロ仕様デザインで構築できるようにする。

- [x] T003 [P] [US1] Update `src/cli/commands.zig` startup dispatch: launch `runView` directly (welcome state) when `args.len <= 1` (double-click `p3.exe` behavior), preserve `--help` / `-h` / `help` CLI usage exit, and route positional file/folder/multi-file arguments (`args[1..]`) not matching known subcommands directly into `runView` (`FR-003`, `SC-001`)
- [x] T004 [P] [US1] [US2] Update `src/platform/window.zig`: call `SetProcessDpiAwarenessContext` (`DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 = -4`, fallback `SetProcessDPIAware`) dynamically via `user32.dll` before `CreateWindowExW` and scale initial window dimensions by system/window DPI (`GetDpiForSystem` / `GetDpiForWindow`); extend Win32 `WM_DROPFILES` (`DragQueryFileW(hdrop, 0xFFFFFFFF, ...)`) and Linux XCB `Xdnd` (`text/uri-list`) to emit multi-file batch drop payloads for sequential/folder loading (`FR-003`, `FR-004`)
- [x] T005 [P] [US2] Update `shaders/ui.frag` (`UI_MODE_GLYPH` branch) to apply glyph alpha coverage contrast/gamma shaping (`pow(clamp(a, 0.0, 1.0), 0.72)`) for crisp CJK/ASCII strokes, then recompile and validate `shaders/spv/ui.frag.spv` via `glslangValidator -V` and `spirv-val` (`FR-004`, `SC-002`)
- [x] T006 [P] [US2] Redesign `src/ui/design_tokens.zig` to eliminate AI-ish Tailwind blue-slate + neon cyan + puffy pills/shadows: introduce neutral charcoal surfaces (`#16171A`, `#1E2024`, `#24262B`, `#2C2F36`), restrained studio-blue accent (`#3B82F6`), crisp `4 / 6 / 8px` corner radii, reduced shadow blur (`8 / 16px`), and 1px hairline structure; add vector icons for layers, eye visibility (on/off), and sort order in `src/ui/vector_icons.zig` (`FR-005`, `SC-002`)
- [x] T007 [US2] Update `src/ui/studio_overlay.zig` to snap all glyph quad coordinates (`gx`, `gy`) with `@round(...)` in `emitTextLeft` (zero subpixel blur) and reorganize the top toolbar into 4 functionally grouped sections separated by 1px vertical hairlines (File | Camera | Visualization, Slice & Layers | Theme & Primary Export; 004 FR-005) (`FR-004`, `FR-005`, `SC-002`)

**Checkpoint**: `p3.exe` のダブルクリック起動と文字の鮮明さ、プロ仕様の無彩色チャコール UI 土台が完成する。

---

## Phase 3: ファイル選択（ネイティブ Explorer ＋ アプリ内ピッカー刷新）＆ YouTube 風 FPS ポップアップ

**Purpose**: Windows 実機で黒いコンソールを出さずに標準エクスプローラーを開けるようにし、フォールバック用アプリ内ピッカーも「更新日時・新しい順デフォルト」と Windows パス対応を備えた実用的なエクスプローラー風 UI へ刷新する。あわせてタイムラインの FPS 変更を YouTube 風ポップアップ化する。

- [x] T008 [P] [US1] Implement zero-console-flash Win32 native Explorer dialogs in `src/platform/dialog.zig`: dynamically load `comdlg32.dll` (`GetOpenFileNameW` with `OFN_ALLOWMULTISELECT | OFN_EXPLORER` and `.tar`/`.tar.gz`/`.tgz`/`.gz` filters returning multi-path `DialogResult.selected`) and `shell32.dll` / `ole32.dll` (`SHBrowseForFolderW` + `SHGetPathFromIDListW` + `CoTaskMemFree`) at the top of `dialog.show` when `native_os == .windows`, preserving `backendsFor(.windows)` unit test invariant (`dialog.zig:244`) (`FR-006`, `SC-003`)
- [x] T009 [US1] [US3] Overhaul the in-app file picker and add the YouTube-style FPS selector popup in `src/ui/studio_overlay.zig`:
  - Add `FilePickerSortOrder` (`modified_desc` default / `name_asc` toggle button, always keeping directories first) using entry `mtime_ns`,
  - Fix `navigateUp` and path joining for Windows `\` separators and drive roots (`C:\`),
  - Add draggable scrollbar + item count, file-type/extension badges (`DIR`, `VTK`, `VTU`, `TAR.GZ`, `ZIP`, `CSV`), filename search filter, path input bar, and `[このフォルダを開く]` action,
  - Replace 1-click FPS cycling with an upward popup menu (`5 / 15 / 24 / 30 / 60 / 120 fps`) that shows an active checkmark and closes immediately on pick, modal open, or outside click (`popupExclusivityInv`) (`FR-006`, `FR-007`, `SC-003`)
- [x] T010 [US1] [US3] Wire `dialog.show` (preferring native Explorer on `.open_file` / `.open_folder` / `.choose_export_folder`, falling back to the in-app picker only on `.unavailable`), multi-file D&D batch loading (`DatasetSequence.openPaths`), and FPS popup selection actions in `src/render/vk_context.zig` (`FR-003`, `FR-006`, `FR-007`)

**Checkpoint**: ネイティブ Explorer と刷新ピッカーの双方で「更新日時順デフォルト」「複数連番・tar.gz・フォルダ選択」ができ、FPS も `5〜120 fps` から1クリック選択できる。

---

## Phase 4: 書き出し個別 HUD・ベクター SVG 面法線陰影・進捗＆完了モーダル

**Purpose**: 書き出し時に「カラーバー／方位ギズモ／情報・時刻」を個別 ON/OFF できるようにし、ベクター SVG 出力ののっぺり感を面法線ライティングで解消し、さらに「書き出し中...」→「書き出し完了（保存先フルパス）」ダイアログで安心感ある書き出し体験を実現する。

- [x] T011 [P] [US4] Introduce `ExportHudOptions { colorbar: bool = true, gizmo: bool = true, info: bool = true }` across `src/export/svg_writer.zig` and `src/export/video_exporter.zig`; update `buildSvgPrimitivesAlloc` to apply camera-aligned two-sided face-normal diffuse + ambient lighting (`ambient + diffuse * abs(dot(n, l))`) to `<polygon>` fills so vector SVGs preserve 3D depth, and connect `ExportHudOptions.colorbar` / `info` to `prepareSvgFrame` and raster/video export HUD rendering (`FR-008`, `FR-009`, `SC-004`)
- [x] T012 [US4] Add the 3 individual HUD toggles (**「カラーバー」「方位ギズモ」「情報・時刻」**) to the Export Settings Modal and implement `ExportModalPhase` (`configuring` -> `exporting_progress`「書き出し中...」 -> `completed`「書き出し完了」with saved full path + `[OK / 閉じる]` / `failed`) in `src/ui/studio_overlay.zig`; wire `VkContext` in `src/render/vk_context.zig` to guarantee 1 swapchain frame flush of `exporting_progress` before blocking on `video_exporter.exportMedia` (`layer_sync.qnt` `exportProgressFlushInv`), while preserving the standalone `StudioOverlay` `[フォルダを選択]` unit test (`studio_overlay.zig:4421`) (`FR-008`, `FR-010`, `SC-004`)

**Checkpoint**: 書き出しモーダルで HUD 要素を個別に消せ、ベクター SVG が立体的に出力され、GUI 書き出し時に「書き出し中...」と「書き出し完了」モーダルが確実に表示される。

---

## Phase 5: お絵かきソフト風マルチレイヤー VTK 重ね合わせ＆同期再生・一括書き出し

**Purpose**: 複数の異なる VTK / アーカイブ / 連番フォルダをお絵かきソフトのレイヤーのように重ね合わせ、個別表示 ON/OFF・表現モード・スカラー切替を行いつつ、共通カメラ・共通タイムライン上で同時描画・同時再生・同時書き出しできるようにする。

- [x] T013 [US5] Refactor `VkContext` mesh GPU buffers in `src/render/vk_context.zig` into `GpuMeshSlot` (`xs_buf`, `ys_buf`, `zs_buf`, `scalars_buf`, `normals_buf`, `index_buf`, `line_index_buf`, `edge_index_buf`, counts, `mesh_bbox`, `scalar_range`, `mesh_color_from_scalar`, `representation`, `visible`) backed by `layer_slots: std.ArrayList(GpuMeshSlot)`, keep `uploadSoaMesh` as a backward-compatible wrapper over `layer_slots[0]`, and draw all visible slots sequentially within the shared depth-buffered `VkRenderPass` (both swapchain and offscreen render paths) (`FR-011`, `SC-005`)
- [x] T014 [US5] Implement `Layer` & `LayerManager` in `src/data/layer_manager.zig` (or integrated into `vk_context.zig` + `root.zig`) and add the **「レイヤー」** UI panel in `src/ui/studio_overlay.zig`: support `[+ ファイル追加]` / `[+ フォルダ追加]` (via native dialog or in-app picker), per-layer eye visibility toggle, active layer focus selection (for colorbar/scalar editing), per-layer `RepresentationMode`, layer removal, union AABB camera fit across visible layers, and heterogeneous timestep sync (`global_total_steps = max stepCount`, per-layer clamped step `@min(global_step, stepCount - 1)` skipping redundant re-uploads for static layers per `layer_sync.qnt` `multiLayerStepSyncInv`) (`FR-011`, `SC-005`)
- [x] T015 [US4] [US5] Integrate multi-layer rendering into `src/export/video_exporter.zig` (offscreen raster + vector SVG multi-layer projection across synchronized timesteps) and expose Phase 4–5 features in `src/cli/commands.zig` (`--layer <path>...`, `--no-colorbar`, `--no-gizmo`, `--no-info`) and `src/mcp/server.zig` (`paths` array in `p3_load_dataset`, granular `show_colorbar`/`show_gizmo`/`show_info` in `p3_render_snapshot`/`p3_export_media`, and new `p3_add_layer` & `p3_configure_layer` tools -> 11 MCP tools total) (`FR-008`, `FR-011`, `SC-004`, `SC-005`)

**Checkpoint**: 静止メッシュ＋時系列連番などの複数データをレイヤー重ね合わせで同時表示・同期再生・一括書き出しできる。

---

## Phase 6: Spec-Kit 検証ゲート＆Windows `ReleaseFast` 実機バイナリ生成

**Purpose**: すべての新機能・GUI 状態遷移・パーサ・シェーダ・クロスビルド・実機バイナリが Constitution Principles I–VI の品質基準を 100% 満たすことを検証する。

- [x] T016 [US1]..[US5] Register `tar_source` and `layer_manager` tests in `src/root.zig`, and add automated unit + synthetic GUI event integration tests (`zig build test`) covering: (a) `.tar`/`.tar.gz`/`.tgz`/`.vtk.gz` and `openPaths` natural sorting, (b) `args.len <= 1` GUI launch routing, (c) `@round` glyph coordinate integrality (`0.0px` fractional error), (d) picker `modified_desc` default sort + `name_asc` toggle + Windows `\`/`C:\` `navigateUp`, (e) FPS popup open/pick `120 fps`/exclusivity, (f) `ExportHudOptions` 8 combinations + vector SVG normal shading variance + 1-frame `exporting_progress` -> `completed` modal transition, and (g) multi-layer visibility toggle & heterogeneous step sync (`FR-001`..`FR-012`, `SC-001`..`SC-005`)
- [x] T017 [US2] [US3] [US4] [US5] Generate offscreen high-DPI PNG screenshots of the redesigned neutral-charcoal Pro Studio UI (crisp typography, 4-group toolbar, overhauled picker with `更新日時順` badge, YouTube-style FPS popup, Layer panel with multi-layer overlay, and `書き出し完了` modal) and visually inspect every PNG via `read_file` (`FR-004`, `FR-005`, `SC-002`)
- [x] T018 [US1]..[US5] Run full Constitution completion gates: `spirv-val shaders/spv/ui.frag.spv`, `quint run` & `quint verify` on `specs/004-ux-and-layers/layer_sync.qnt`, `zig build test --summary all` (`validation_errors: 0`), `zig build test -Doptimize=ReleaseSafe --fuzz=5K` (including `tar_source` / `gzip` fuzzer), 5-target cross-builds (`x86_64-linux`, `aarch64-linux`, `x86_64-windows`, `aarch64-macos`, `x86_64-macos`), and `zig build -Dtarget=x86_64-windows -Doptimize=ReleaseFast` copied to `/mnt/c/Users/kitamura/Downloads/p3.exe` (`FR-012`, `SC-001`..`SC-005`)

---

## Dependencies & Execution Strategy

```text
Phase 1 (Data Input Foundation):
  T001 (tar_source.zig) ──▶ T002 (paths.zig + dataset_sequence.zig)

Phase 2 (Launch, Crisp HiDPI Text, De-AI UI):
  [Parallel] T003 (commands.zig), T004 (window.zig), T005 (ui.frag + spv), T006 (design_tokens.zig + vector_icons.zig)
  ──▶ T007 (studio_overlay.zig @round & grouped toolbar)

Phase 3 (Explorer Dialogs, Picker Overhaul, FPS Popup):
  T008 (dialog.zig) + T009 (studio_overlay.zig picker & FPS popup) ──▶ T010 (vk_context.zig wiring)

Phase 4 (Granular Export HUD, Shaded Vector SVG, Progress/Complete Modals):
  T011 (svg_writer.zig + video_exporter.zig) ──▶ T012 (studio_overlay.zig + vk_context.zig 1-frame flush)

Phase 5 (Multi-Layer VTK Overlay & Sync Playback):
  T013 (vk_context.zig GpuMeshSlot array) ──▶ T014 (LayerManager + studio_overlay.zig Layer panel) ──▶ T015 (video_exporter + CLI + MCP)

Phase 6 (Verification Gates & Windows ReleaseFast Binary):
  T016 (root.zig + automated tests) ──▶ T017 (PNG visual audit) ──▶ T018 (spirv-val + quint + 5K fuzz + 5-target cross-build + p3.exe)
```
