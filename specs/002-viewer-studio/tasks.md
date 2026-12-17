---
description: "Task list for 002-viewer-studio implementation"
---

# Tasks: P3 Viewer Studio & Automation (`002-viewer-studio`)

**Input**: Design documents from `/specs/002-viewer-studio/` (`spec.md`, `plan.md`, `research.md`, `data-model.md`, `contracts/cli-and-mcp.md`, `quickstart.md`, `playback.qnt`)

**Prerequisites**: `001-mvp` baseline (`a73e331`), `playback.qnt` verified (`quint run` & `quint verify`)

**Tests**: P3 Constitution III requires unit tests (`zig build test`), fuzz targets (`zig build test --fuzz=5K -Doptimize=ReleaseSafe`), shader validation (`spirv-val`), and Vulkan validation (`VK_LAYER_KHRONOS_validation` 0 errors) across all new modules.

**Organization**: Tasks are organized by foundational prerequisites and prioritized user stories (`US1`..`US4`) with `[P]` markers for Swarm parallel execution across non-overlapping files.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (disjoint files, no blocking dependencies within phase)
- **[Story]**: Target user story (`[US1]`, `[US2]`, `[US3]`, `[US4]`)

---

## Phase 1: Setup (Assets & Build Pipeline)

**Purpose**: Bundle `Gen Interface JP` font under SIL OFL 1.1 and register new shader compilation & validation steps in `build.zig`.

- [x] T001 Bundle `GenInterfaceJP-Medium.ttf` (or `Regular.ttf`) and `OFL.txt` under `assets/fonts/gen-interface-jp/` and verify TrueType `glyf`/`cmap` table presence and SIL OFL 1.1 license notice integrity
- [x] T002 Extend `build.zig` to compile and run `glslangValidator -V` + `spirv-val` on `shaders/ui.vert` and `shaders/ui.frag` alongside `shaders/mesh.vert` and `shaders/mesh.frag`, and wire embedded font module imports

---

## Phase 2: Foundational (Core Shading, Sync & Vulkan Validation Zero)

**Purpose**: Shared rendering, normal calculation, swapchain synchronization fix, and Quint-backed playback synchronization required by all user stories.

**⚠️ CRITICAL**: Must complete before final GUI / Export / MCP integration.

- [x] T003 [P] Extend `src/data/soa_mesh.zig` with automatic smooth/face normal computation (`Vertex` normal attribute or computed buffer) and finite-value invariants for `OrbitCamera` / `BoundingBox` (`data-model.md`: `OrbitCamera.target`, `OrbitCamera.distance`)
- [x] T004 [P] Implement `src/render/camera.zig` supporting mouse orbit/pan/zoom, gimbal-clamped `OrbitCamera.pitch_rad` (`[-1.50, 1.50]`), normalized `OrbitCamera.yaw_rad` (`[-pi, pi]`), `OrbitCamera.fov_y_rad` (`[0.2, 1.5]`), auto-fit to `BoundingBox`, and `CameraPreset` (`isometric`, `front`, `top`, `side`) (`data-model.md`: `OrbitCamera`)
- [x] T005 [P] Implement `src/sync/playback_controller.zig` conforming to `specs/002-viewer-studio/playback.qnt` invariants (`epochOrderingInv`, `validStepBoundsInv`, `exactConvergenceInv`) for coalesced `(current_step, slice_enabled, normalized_pos)` jobs (`data-model.md`: `SliceConfig.normalized_pos`, `PlaybackState.current_step`, `PlaybackState.fps`)
- [x] T006 Fix XCB swapchain semaphore reuse (`VUID-vkQueueSubmit-pSignalSemaphores-00067`) in `src/render/vk_context.zig` by allocating per-swapchain-image `render_finished` semaphores indexed by `img_index`, and upgrade `shaders/mesh.vert` + `shaders/mesh.frag` for directional + hemisphere normal lighting with `VK_LAYER_KHRONOS_validation` 0 errors

**Checkpoint**: Foundation ready — 3D lit rendering, camera math, swapchain validation-clean sync, and Quint-verified playback controller are tested.

---

## Phase 3: User Story 1 - 初心者にやさしいモダン日本語3Dビューア操作 (Priority: P1) 🎯 MVP

**Goal**: Deliver a non-ParaView, zero-terminal-UI modern Japanese 3D viewer using bundled `Gen Interface JP` dynamic Vulkan glyph atlas, mouse 3D controls, XYZ gizmo, scalar color bar, drag-and-drop, and click-only file opening.

**Independent Test**: Launch `p3 view --software` (with or without a file argument), load a mesh via drag-and-drop or file picker without typing paths, orbit/pan/zoom, click camera presets, toggle plane slice card, verify crisp Japanese labels & monospaced numbers, and confirm `validation_errors: 0`.

- [x] T007 [P] [US1] Implement pure-Zig TrueType outline parser & scanline AA rasterizer in `src/ui/ttf_rasterizer.zig` supporting `cmap` format 4/12, compound glyphs, fallback tofu glyph (`U+25A1`), and `std.testing.fuzz` target for malformed TTF tables (`data-model.md`: `GlyphKey.codepoint`, `GlyphKey.px_size`)
- [x] T008 [P] [US1] Implement on-demand shelf-packed `R8_UNORM` texture cache in `src/ui/glyph_atlas.zig` supporting proportional Japanese text and tabular/fixed-advance numeric labels (`data-model.md`: `GlyphMetrics.uv_min`, `GlyphMetrics.size_px`, `GlyphMetrics.advance_px`)
- [x] T009 [P] [US1] Write 2D rounded-card SDF & glyph-atlas shaders `shaders/ui.vert` and `shaders/ui.frag` passing `glslangValidator -V` and `spirv-val`
- [x] T010 [US1] Implement beginner-friendly floating card UI & widgets in `src/ui/studio_overlay.zig` (top Japanese toolbar, one-touch X/Y/Z slice card, scalar color bar legend, clickable XYZ orientation gizmo, welcome drop screen, OS dialog helper + click-only visual file picker modal — strictly zero terminal/path-typing UI)
- [x] T011 [US1] Integrate 2D UI overlay pass, X11 mouse drag/wheel events, and XDND drag-and-drop file loading into `src/render/vk_context.zig`, verifying `validation_errors: 0` across resize and 100+ interactive frames

**Checkpoint**: User Story 1 is independently usable and testable as a polished beginner-friendly Japanese 3D viewer.

---

## Phase 4: User Story 2 - ZIPアーカイブの直接読み込みと時系列アニメーション再生 (Priority: P2)

**Goal**: Load `.zip` archives directly in memory (zero temp files on disk), parse `.pvd` and numbered file sequences in natural sort order, and play/seek animations smoothly via the bottom timeline bar.

**Independent Test**: Pass a `.zip` containing `step_1.vtk .. step_10.vtk` to `p3 inspect` and `p3 view --software`, confirm zero temp files created, natural ordering (`step_2` before `step_10`), responsive Play/Pause/Step/Loop/FPS/Seek controls, and 5K+ fuzz runs with 0 crashes.

- [x] T012 [P] [US2] Implement zero-temp-file `mmap` ZIP reader & natural-sort entry indexer in `src/io/zip_source.zig` using `std.zip` + `std.compress.flate`, enforcing `ZipLimits` (`max_entry_bytes <= 512 MiB`, `max_entries <= 10_000`, `verify_crc32`), `__MACOSX` filtering, and `std.testing.fuzz` target (`data-model.md`: `ZipLimits.max_entry_bytes`, `ZipLimits.max_entries`, `ZipLimits.verify_crc32`, `TimestepEntry.uncompressed_size`)
- [x] T013 [P] [US2] Implement ParaView `.pvd` XML collection parser in `src/parse/pvd_parser.zig` with finite `timestep` parsing and `std.testing.fuzz` target (`data-model.md`: `TimestepEntry.time_value`, `TimestepEntry.label`)
- [x] T014 [US2] Implement unified `DatasetSequence` loader in `src/data/dataset_sequence.zig` supporting `single_file`, `file_list` (natural-sorted sequence), `pvd_collection`, and `zip_archive` with per-step `ArenaAllocator` decoding (`data-model.md`: `TimestepEntry.index`, `TimestepEntry.format`)
- [x] T015 [US2] Connect `DatasetSequence` and `PlaybackController` to the bottom timeline bar in `src/ui/studio_overlay.zig`, `src/render/vk_context.zig`, and `src/cli/commands.zig` (`p3 inspect <zip> --all-steps`, `p3 slice <zip> --step N`, `p3 view <zip>`)

**Checkpoint**: User Stories 1 & 2 work seamlessly together — dropping a `.zip` onto the window immediately reveals the timeline player and animates smoothly.

---

## Phase 5: User Story 3 - 高画質画像・動画エクスポート (Priority: P3)

**Goal**: Export crisp high-resolution snapshots (PNG / PPM) and animations (MP4 via `ffmpeg` pipe or automatic PNG sequence fallback for `timeseries`, `turntable`, and `slice-sweep`) via Vulkan offscreen rendering from both GUI and CLI.

**Independent Test**: Run `p3 export` headless (`--software`) on a `.zip` and single mesh to generate a `1280x720` PNG (with color bar & Japanese/numeric HUD) and a multi-frame MP4 / PNG sequence, verifying valid PNG headers/CRC, non-black pixels, and `validation_errors: 0`.

- [x] T016 [P] [US3] Implement pure-Zig lossless RGBA PNG encoder (zlib stream + CRC32 chunks) and binary PPM writer in `src/export/png_writer.zig` with roundtrip unit tests
- [x] T017 [US3] Implement offscreen RGBA readback + HUD composition in `src/render/vk_context.zig` and multi-mode media exporter (`snapshot`, `timeseries`, `turntable`, `slice_sweep` with `ffmpeg` pipe & `png_sequence` auto-fallback) in `src/export/video_exporter.zig` enforcing `ExportConfig` bounds (`data-model.md`: `ExportConfig.width`, `ExportConfig.height`, `ExportConfig.fps`, `ExportConfig.frame_count`, `ExportConfig.show_hud`)
- [x] T018 [US3] Wire `p3 export` CLI subcommand in `src/cli/commands.zig` and GUI `[画像保存]` / `[動画書き出し]` buttons & progress indicator in `src/ui/studio_overlay.zig`

**Checkpoint**: High-res PNG and MP4/sequence exports work from both headless CLI and GUI buttons.

---

## Phase 6: User Story 4 - MCP連携によるAIからの自動操作・走査 (Priority: P4)

**Goal**: Expose a built-in stdio JSON-RPC 2.0 MCP server (`p3 mcp`) enabling AI agents to load datasets/ZIPs, scan statistics across timesteps, adjust camera/slice/timestep, capture rendered PNG snapshots (Base64 `image/png`), and export media.

**Independent Test**: Spawn `p3 mcp --software` in an integration test, exchange JSON-RPC messages (`initialize` -> `tools/list` -> `p3_load_dataset` on `.zip` -> `p3_inspect_dataset` -> `p3_set_camera` -> `p3_set_slice` -> `p3_render_snapshot` -> `p3_export_media`), verify valid JSON-RPC responses, Base64 PNG payload, clean `stdout` isolation, and 5K+ fuzz runs on malformed JSON-RPC lines.

- [x] T019 [P] [US4] Implement stdio JSON-RPC 2.0 MCP server and all 7 contract tools (`p3_load_dataset`, `p3_inspect_dataset`, `p3_set_camera`, `p3_set_slice`, `p3_set_timestep`, `p3_render_snapshot`, `p3_export_media`) with lazy headless Vulkan initialization and `std.testing.fuzz` parser target in `src/mcp/server.zig` (`contracts/cli-and-mcp.md`)
- [x] T020 [US4] Wire `p3 mcp [--software]` subcommand in `src/cli/commands.zig` and `src/root.zig`, adding end-to-end stdio subprocess contract tests

**Checkpoint**: Any MCP-capable AI assistant can inspect, slice, view, and export 3D datasets autonomously through `p3 mcp`.

---

## Phase 7: Polish & Cross-Cutting Verification Gates

**Purpose**: Final Constitution quality gates across all modules (`< 0.2s` startup benchmark, 5K+ fuzz suite, Quint verification, SPIR-V + Vulkan validation 0 errors, and WSLg GUI smoke test).

- [x] T021 Register all new modules and fuzz targets in `src/root.zig` and run `zig build test --summary all` + `zig build test --fuzz=5K -Doptimize=ReleaseSafe` across all existing + new fuzz targets (TTF, ZIP, PVD, MCP JSON-RPC)
- [x] T022 Build `ReleaseFast` binary (`zig build -Doptimize=ReleaseFast`) and verify all `quickstart.md` E2E scenarios: `< 0.2s` cold-start CLI benchmark, `.zip` headless PNG/video export, `p3 mcp` session, and live XCB GUI (`DISPLAY=:0 --software`) `validation_errors: 0`

---

## Dependencies & Execution Order

### Phase Dependencies

1. **Phase 1 (Setup: `T001`–`T002`)**: Starts immediately.
2. **Phase 2 (Foundational: `T003`–`T006`)**: Depends on Phase 1; `T003`, `T004`, `T005`, `T006` touch separate files and run in parallel.
3. **User Story Leaf Modules (Swarm Parallel Wave)**:
   - Once Phase 2 completes, independent modules across stories can execute in parallel:
     - **US1 Font & UI Shaders**: `T007` (`ttf_rasterizer.zig`), `T008` (`glyph_atlas.zig`), `T009` (`ui.vert`/`ui.frag`)
     - **US2 ZIP & PVD Sources**: `T012` (`zip_source.zig`), `T013` (`pvd_parser.zig`)
     - **US3 PNG Encoder**: `T016` (`png_writer.zig`)
     - **US4 MCP Protocol Core**: `T019` (`mcp/server.zig` protocol/json layer)
4. **Integration Wave**:
   - `T010` → `T011` (US1 GUI overlay + XCB integration)
   - `T014` → `T015` (US2 `DatasetSequence` + timeline integration)
   - `T017` → `T018` (US3 Vulkan readback + video exporter + CLI/GUI wiring)
   - `T019` → `T020` (US4 MCP render/export wiring + E2E test)
5. **Phase 7 (Polish & Gates: `T021`–`T022`)**: Runs after all stories integrate.

### Parallel Swarm Execution Plan (When Implementation Starts)

```text
Wave 1 (Setup & Foundation Parallel):
  Worker A: T001 + T002 (Gen Interface JP asset + build.zig shader rules)
  Worker B: T003 + T004 (SoA normals + OrbitCamera)
  Worker C: T005 (PlaybackController matching playback.qnt)
  Worker D: T006 (XCB per-image semaphore fix + lit 3D mesh shaders)

Wave 2 (Core Feature Modules Parallel):
  Worker E: T007 + T008 (Pure-Zig TTF rasterizer + dynamic Vulkan GlyphAtlas)
  Worker F: T009 + T010 (2D SDF UI shaders + beginner-friendly StudioOverlay)
  Worker G: T012 + T013 + T014 (In-memory ZIP source + PVD parser + DatasetSequence)
  Worker H: T016 (Pure-Zig PNG/PPM encoder)

Wave 3 (Integration & MCP Parallel):
  Worker I: T011 + T015 + T017 + T018 (vk_context UI/XDND/timeline/offscreen export + CLI export)
  Worker J: T019 + T020 (p3 mcp JSON-RPC server + 7 AI tools + E2E tests)

Wave 4 (Orchestrator Final Verification):
  Orchestrator: T021 + T022 (Unit tests, 5K fuzzers, <0.2s benchmark, XCB validation_errors: 0)
```
