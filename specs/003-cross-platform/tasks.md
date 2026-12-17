---
description: "Task list for 003-cross-platform implementation (20 agreed items across Design System, Line/Repr Rendering, Full VTK/Scalar/Time, 11-Format Media Export, 3-OS Support & GUI Automated/Visual Testing)"
---

# Tasks: P3 Modern Design System, Full VTK, Multi-Format Media Export & Cross-Platform Native Support (`003-cross-platform`)

**Input**: Design documents from `/specs/003-cross-platform/` ([spec.md](file:///home/kitamura/projects/p3/specs/003-cross-platform/spec.md), [plan.md](file:///home/kitamura/projects/p3/specs/003-cross-platform/plan.md), [research.md](file:///home/kitamura/projects/p3/specs/003-cross-platform/research.md), [data-model.md](file:///home/kitamura/projects/p3/specs/003-cross-platform/data-model.md), [contracts/cli-and-mcp.md](file:///home/kitamura/projects/p3/specs/003-cross-platform/contracts/cli-and-mcp.md), [quickstart.md](file:///home/kitamura/projects/p3/specs/003-cross-platform/quickstart.md), [ui_viewport.qnt](file:///home/kitamura/projects/p3/specs/003-cross-platform/ui_viewport.qnt))

**Prerequisites**: `002-viewer-studio` baseline (`6671755`), `ui_viewport.qnt` verified (`quint run` & `quint verify` -> `[ok] No violation found`)

**Tests**: P3 Constitution Principles III & VI require unit tests (`zig build test`), automated GUI event-to-pixel-diff integration tests, visual PNG screenshot inspection (`read_file`), `>= 5,000` fuzz runs per parser (`zig build test -Doptimize=ReleaseSafe --fuzz=5K`), `spirv-val`, `VK_LAYER_KHRONOS_validation` 0 errors, `< 0.2s` CLI cold start, and 5-target cross-compilation (`x86_64-linux`, `aarch64-linux`, `x86_64-windows`, `aarch64-macos`, `x86_64-macos`).

**Organization**: Tasks are grouped by foundational platform/data prerequisites and prioritized user stories (`US1`..`US5`), with `[P]` markers denoting disjoint-file tasks safe for parallel subagent waves.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Parallelizable across disjoint files with no intra-wave blocking dependencies
- **[Story]**: Target user story (`[US1]`..`[US5]`)

---

## Phase 1: Setup & Portable Cross-Platform Build Pipeline

**Purpose**: Remove Linux-hardcoded tool/link paths in `build.zig`, update `.gitignore` for local export artifacts, and establish verified SPIR-V caching so native and 3-OS cross-builds share one clean build graph.

- [x] T001 Update `.gitignore` to ignore local GUI export outputs (`p3_snapshot*.png`, `p3_export_frames/`) and make `build.zig` portable by resolving `glslangValidator` / `spirv-val` via `PATH` or `-Dglslang` / `-Dspirv-val` options (falling back to validated `shaders/spv/*.spv` during cross-compilation) and removing hardcoded Linux-only `linkSystemLibrary("vulkan"/"xcb")` in favor of runtime dynamic loading (`FR-015`)

---

## Phase 2: Foundational (OS Abstraction Layer, Extended SoA Mesh & Quint Sync Core)

**Purpose**: Core OS boundary (`src/platform/`), line/multi-scalar mesh primitives (`SoaMesh`), and `ui_viewport.qnt`-aligned viewport epoch state required by all downstream stories.

- [x] T002 [P] [US5] Implement cross-platform memory-mapped file abstraction in `src/platform/mmap.zig` (POSIX `mmap` for Linux/macOS + Win32 `CreateFileMappingW`/`MapViewOfFile` for Windows) and delegate `src/io/mmap_file.zig` to it (`FR-014`)
- [x] T003 [P] [US1] [US5] Implement OS shortcut path & dialog helpers in `src/platform/paths.zig` (auto-detecting WSLg `/mnt/c/Users/<user>/Downloads` alongside `~/Downloads`) and `src/platform/dialog.zig` (Linux `zenity`/`kdialog`, Windows dialog helper, macOS `osascript`, with clean fallback signal to in-app visual picker) (`FR-007`, `FR-010`, `FR-014`)
- [x] T004 [P] [US5] Implement cross-platform windowing, pointer/drop `InputEvent` stream, and Vulkan surface abstraction in `src/platform/window.zig` covering Linux XCB (`VK_KHR_xcb_surface` + `Xdnd`), Windows Win32 (`VK_KHR_win32_surface` + `WM_DROPFILES`), and macOS Cocoa/MoltenVK (`VK_EXT_metal_surface` + `VK_KHR_portability_enumeration`) (`FR-014`)
- [x] T005 [P] [US2] [US3] Extend `src/data/soa_mesh.zig` with `extractRenderLines` (`.explicit_lines_only` for `line`/`poly_line` and `.all_edges` wireframe extraction), structured/rectilinear grid topology builders, and `ScalarFieldCatalog` supporting multiple named `POINT_DATA` and `CELL_DATA` scalar arrays with 8-wide SIMD range computation (`FR-005`, `FR-011`, `FR-012`)
- [x] T006 [P] [US2] [US3] Extend `src/sync/playback_controller.zig` to match `specs/003-cross-platform/ui_viewport.qnt` invariants (`epochOrderingInv`, `exactConvergenceInv`) across composite `(step, slice_cfg, representation, active_scalar_idx, time_axis_id)` requests (`FR-005`, `FR-012`, `FR-013`)

**Checkpoint**: OS boundary (`src/platform/`), line & multi-scalar `SoaMesh`, and Quint-backed controller compile cleanly across host and cross-targets.

---

## Phase 3: User Story 1 - デザインシステム準拠の触覚的モダン日本語GUIと即時応答操作 (Priority: P1) 🎯

**Goal**: Introduce systematic Dark/Light Design Tokens, full `Default / Hover / Pressed / Active / Disabled` State Layers, vector UI icons, 1px hairline borders + SDF drop shadows, WSLg `[ダウンロード]` shortcut, and 1-frame immediate modal close & hover redraw responsiveness.

**Independent Test**: Run `zig build test` synthetic UI event sequence verifying hover highlight, pressed state, Dark/Light theme switch, WSLg Downloads shortcut detection, and 1-frame modal dismissal via `[閉じる]`, top-right `×`, and outside click without any mouse drag.

- [x] T007 [P] [US1] Implement Dark & Light semantic token palettes, 8px spacing scale, corner radius scale, and State Layer color math (`Default / Hover / Pressed / Active / Disabled`) in `src/ui/design_tokens.zig` (`FR-001`, `FR-002`, `FR-003`)
- [x] T008 [P] [US1] Implement pure vector UI icon geometry builders (folder open, export, close `×`, sun/moon theme, surface/wireframe/points modes, play/pause/step, checkmarks, folder shortcuts) in `src/ui/vector_icons.zig` (`FR-003`)
- [x] T009 [P] [US1] Upgrade 2D UI shaders `shaders/ui.vert` and `shaders/ui.frag` to render SDF soft drop shadows, 1px hairline borders, State Layer alpha overlays, and anti-aliased vector icon primitives, passing `glslangValidator -V` and `spirv-val` (`FR-002`, `FR-003`)
- [x] T010 [US1] Refactor `src/ui/studio_overlay.zig` to consume `DesignTokens` and `vector_icons`, return `UiEventResult { action, consumed, visual_changed }` conforming to `uiRedrawConsistencyInv` (`ui_viewport.qnt`), add top-right `×` modal close buttons, fix outside-click & `[閉じる]` immediate redraw, track non-dragging pointer hover across all widgets, and display WSLg `[ダウンロード]` shortcuts in the file/folder picker (`FR-001`..`FR-004`, `FR-010`)

**Checkpoint**: UI overlay delivers unmistakable tactile click/hover feedback and instant modal dismissal in both Dark and Light themes.

---

## Phase 4: User Story 2 - 線分描画・表現モード切替（面/線/点・粒子）と表示カスタマイズ (Priority: P1) 🎯

**Goal**: Render polyline datasets like `hello.vtk` (`POLYDATA` `LINES`) crisply via a dedicated Vulkan `LINE_LIST` pipeline, support live switching between `Auto / Surface / Wireframe / Points`, and expose the Display Settings card (background color presets, particle size slider, line width).

**Independent Test**: Load `hello.vtk` (lines-only) and a 3D mesh in offscreen & GUI tests across `Auto`, `Surface`, `Wireframe`, and `Points` modes with dark/light/black/white backgrounds and varying `point_size_px`, confirming non-empty geometry pixels and `validation_errors: 0`.

- [x] T011 [P] [US2] Upgrade `shaders/mesh.vert` and `shaders/mesh.frag` to support push-constant `point_size_px` (`gl_PointSize`), unlit/high-contrast line & particle shading mode vs lit surface mode, and non-scalar theme-contrasting default colors, validated via `spirv-val` (`FR-005`, `FR-006`)
- [x] T012 [US2] Add `VK_PRIMITIVE_TOPOLOGY_LINE_LIST` graphics pipeline, line index buffer upload, `DisplayConfig` (`RepresentationMode`: `auto | surface | wireframe | points`, background presets, `point_size_px`, `line_width_px`), and `platform/window` event loop wiring (forwarding non-drag `pointer_move` and honoring `UiEventResult.visual_changed` -> `needs_redraw = true`) in `src/render/vk_context.zig`, plus the Display Settings card in `src/ui/studio_overlay.zig` (`FR-004`, `FR-005`, `FR-006`)

**Checkpoint**: `hello.vtk` renders clear connected lines immediately on open, and users can switch between Surface, Wireframe/Lines, and Particles with custom background and particle size.

---

## Phase 5: User Story 3 - 全主要VTK形式・CELL_DATA・複数スカラー変数・時間変数の自在な選択 (Priority: P2)

**Goal**: Support all 5 Legacy `.vtk` dataset types (ASCII & Big-Endian Binary) and all 5 XML VTK grid types (`.vtu`, `.vtp`, `.vti`, `.vts`, `.vtr`) plus `.pvd`, `CELL_DATA` & multi-scalar variable switching, and `TimeValue` / CSV column / sequence-index time variable selection.

**Independent Test**: Parse & slice fixtures for all 10 Legacy (5 ASCII + 5 Binary) and 5 XML VTK grid formats, switch between `point:*` and `cell:*` scalars and time variables in `DatasetSequence`, and pass 5,000+ fuzz runs per parser with 0 crashes or leaks.

- [x] T013 [P] [US3] Extend `src/parse/vtk_legacy.zig` to parse Big-Endian `BINARY` as well as `ASCII`, add `STRUCTURED_GRID` and `RECTILINEAR_GRID` alongside `POLYDATA`/`UNSTRUCTURED_GRID`/`STRUCTURED_POINTS`, extract `FieldData` `TimeValue`/`TIME`, populate multiple named `POINT_DATA` & `CELL_DATA` scalar arrays, and expand `std.testing.fuzz` coverage (`FR-011`, `FR-012`, `FR-013`)
- [x] T014 [P] [US3] Extend `src/parse/vtu_xml.zig` (and `src/io/zip_source.zig` extension filter) to parse `.vtp` (`PolyData`), `.vti` (`ImageData`), `.vts` (`StructuredGrid`), and `.vtr` (`RectilinearGrid`) in addition to `.vtu` (`UnstructuredGrid`) across Inline/Appended Raw/Base64/Zlib/LZ4 encodings, including `FieldData` `TimeValue`, `CELL_DATA`, multiple scalar arrays, and `std.testing.fuzz` targets (`FR-011`, `FR-012`, `FR-013`)
- [x] T015 [US3] Extend `src/parse/csv_parser.zig`, `src/mesh/plane_slice.zig`, and `src/data/dataset_sequence.zig` with `TimeAxisDescriptor` (`TimeValue` / `.pvd` `timestep` / selectable CSV numeric column / sequence index) and active `point`/`cell` scalar projection, and wire scalar & time-variable selector controls into `src/ui/studio_overlay.zig` (`FR-012`, `FR-013`)

**Checkpoint**: Every major Legacy & XML VTK format, `CELL_DATA` field, and time variable source can be inspected, switched, sliced, and rendered.

---

## Phase 6: User Story 4 - 保存先指定と多彩な静止画・アニメーション/動画フォーマット＆圧縮・コーデック制御 (Priority: P2)

**Goal**: Provide a clear GUI Export Modal with destination folder selection, last-folder persistence, full output path toast notification, and 11 output formats: pure-Zig `PNG` (4 compression levels), `JPG` (quality `1..100`), `PPM`, `SVG` (2D vector & hybrid), `APNG`, `Animated GIF`, JS-free CSS `Animated SVG`, `PNG Sequence`, plus `ffmpeg` `MP4 / WebM / MKV` with `H.264 / H.265 / VP9 / AV1`, CRF quality, and speed presets.

**Independent Test**: Export a test dataset to all 8 built-in formats (`PNG` store/fast/default/best, `JPG`, `PPM`, `SVG`, `APNG`, `GIF`, `Animated SVG`, `PNG Sequence`) verifying magic headers/chunks/frame counts and compression size ordering, plus unit-test `ffmpeg` codec/CRF/preset argument construction and graceful fallback when `ffmpeg` is absent.

- [x] T016 [P] [US4] Extend `src/export/png_writer.zig` with configurable `PngCompressionLevel` (`store`, `fast`, `default`, `best`) and implement pure-Zig `APNG` multi-frame encoder (`acTL`/`fcTL`/`fdAT` chunks with CRC32) in `src/export/apng_writer.zig` (`FR-008`, `FR-009`)
- [x] T017 [P] [US4] Implement pure-Zig baseline YCbCr `JPG` encoder (8x8 FDCT, quality `1..100` quantization scaling, Huffman coding) in `src/export/jpeg_writer.zig` (`FR-008`)
- [x] T018 [P] [US4] Implement pure-Zig `Animated GIF` (GIF89a) encoder (256-color palette quantization, variable-width LZW compression, Netscape loop extension) in `src/export/gif_writer.zig` (`FR-009`)
- [x] T019 [P] [US4] Implement pure-Zig `SVG` and JavaScript-free CSS `@keyframes` `Animated SVG` encoder (MVP 2D projected `<line>`/`<polygon>`/`<circle>` depth-sorted vector output + vector `<linearGradient>` colorbar & `<text>` HUD, with automatic primitive-count safety guard/hybrid `<image>` fallback for heavy meshes) in `src/export/svg_writer.zig` (`FR-008`, `FR-009`)
- [x] T020 [US4] Integrate all 11 export formats and `ffmpeg` `MP4 / WebM / MKV` × `H.264 / H.265 / VP9 / AV1` × `CRF` × `fast/medium/slow` pipeline in `src/export/video_exporter.zig`, and build the Export Settings & Destination Folder Picker Modal (with last-directory memory and saved full-path banner) in `src/ui/studio_overlay.zig` (`FR-007`, `FR-008`, `FR-009`)

**Checkpoint**: Users can choose where files are saved, see the exact output path, and export to any still, vector, animated-image, or modern video format with fine compression control.

---

## Phase 7: CLI, MCP 9-Tool Expansion & Cross-Cutting Verification Gates (US1–US5)

**Purpose**: Expose all `003` capabilities in CLI & MCP, execute automated GUI event-to-redraw pixel-diff tests, visually inspect rendered UI screenshots, pass 5K+ fuzzing & `< 0.2s` startup benchmarks, and verify all 5 cross-compilation targets.

- [x] T021 [P] [US2] [US3] [US4] Update `src/cli/commands.zig` and `src/mcp/server.zig` (`p3_set_display`, `p3_set_time_variable`, extended `p3_load_dataset` / `p3_inspect_dataset` / `p3_render_snapshot` / `p3_export_media` per `contracts/cli-and-mcp.md`) with subprocess & JSON-RPC fuzz tests (`FR-005`..`FR-013`)
- [x] T022 [US1] [US2] Register all new modules in `src/root.zig` and add automated GUI event-to-redraw pixel-diff integration tests (`zig build test`) covering hover highlight, button pressed State Layer, 1-frame modal close (`×`, `[閉じる]`, outside click), Dark/Light theme toggle, and `hello.vtk` line rendering (`FR-016`, `SC-001`)
- [x] T023 [US1] [US2] [US4] Render offscreen high-DPI UI PNG screenshots (welcome screen, Dark & Light themes, `hello.vtk` line view, file picker with WSLg Downloads shortcut, export modal with format/codec controls, completion full-path banner) and visually inspect every PNG via `read_file` to verify typography, icon alignment, contrast, and zero overlap (`FR-016`, `SC-001`)
- [x] T024 [US5] Execute full Constitution completion gates: `quint run` & `quint verify` on `ui_viewport.qnt` + `playback.qnt`, `zig build test --summary all`, `zig build test -Doptimize=ReleaseSafe --fuzz=5K` across all parsers, 5-target cross-builds (`x86_64-linux`, `aarch64-linux`, `x86_64-windows`, `aarch64-macos`, `x86_64-macos`), `ReleaseFast` `< 0.2s` cold-start benchmark, and live WSLg GUI `validation_errors: 0` verification (`FR-015`, `FR-017`, `SC-001`..`SC-005`)

---

## Dependencies & Parallel Execution Plan

### Wave Structure (For Parallel `p3_worker` Subagents During Implementation)

```text
Wave 1 (Build & Foundation — Strictly Disjoint Files):
  Worker W1: T001 + T002 + T003 (build.zig, .gitignore, src/platform/mmap.zig, paths.zig, dialog.zig, src/io/mmap_file.zig)
  Worker W2: T004 (src/platform/window.zig — Linux XCB / Win32 / macOS Cocoa+MoltenVK abstraction)
  Worker W3: T005 + T006 (src/data/soa_mesh.zig, src/sync/playback_controller.zig)
  Worker W4: T007 + T008 (src/ui/design_tokens.zig, src/ui/vector_icons.zig)

Wave 2 (Shaders, Full VTK Parsers & Pure-Zig Media Encoders — Strictly Disjoint Files):
  Worker W5: T009 + T011 (shaders/ui.vert, shaders/ui.frag, shaders/mesh.vert, shaders/mesh.frag + spirv-val)
  Worker W6: T013 (src/parse/vtk_legacy.zig — ASCII + Big-Endian Binary, 5 dataset types, TimeValue, CELL_DATA + fuzz)
  Worker W7: T014 (src/parse/vtu_xml.zig, src/io/zip_source.zig — VTU/VTP/VTI/VTS/VTR, TimeValue, CELL_DATA + fuzz)
  Worker W8: T016 + T017 (src/export/png_writer.zig, src/export/apng_writer.zig, src/export/jpeg_writer.zig)
  Worker W9: T018 + T019 (src/export/gif_writer.zig, src/export/svg_writer.zig)

Wave 3 (Core Integration — Sequential/Coordinated Across Shared Files):
  Worker W10: T015 (src/parse/csv_parser.zig, src/mesh/plane_slice.zig, src/data/dataset_sequence.zig)
  Worker W11: T010 + T012 + T020 (src/ui/studio_overlay.zig, src/render/vk_context.zig, src/export/video_exporter.zig)
  Worker W12: T021 (src/cli/commands.zig, src/mcp/server.zig)

Wave 4 (Orchestrator Automated GUI Tests, Visual Screenshot Audit & 3-OS Gates):
  Orchestrator: T022 + T023 + T024 (src/root.zig, GUI pixel-diff tests, PNG visual inspection, 5K fuzzers, 5-target cross-build, <0.2s benchmark, live WSLg validation_errors: 0)
```
