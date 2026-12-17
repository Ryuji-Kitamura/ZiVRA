# Technical Research & Design Decisions: `005-simulation-comparison`

**Date**: 2026-12-11  
**Target Toolchain**: Zig `0.17.1` (verified directly against `/home/kitamura/.local/share/mise/installs/zig/0.17.1/lib/std/`)  
**Scope**: Lightweight design decisions finalized here; deep Vulkan multi-viewport / alpha-blend pipeline & multi-layer async worker synchronization details are scoped for the subsequent `plan.md` + `layer_sync.qnt` phase.

---

## 1. Zig `0.17.1` `Dir.statFile` & Real `mtime` for File Picker (`FR-001` / A1)

- **Verified API**:
  - `std.Io.Dir.statFile(dir: Dir, io: Io, sub_path: []const u8, options: StatFileOptions) StatFileError!Stat` (`lib/std/Io/Dir.zig:902`)
  - `std.Io.File.Stat.mtime: std.Io.Timestamp` (`lib/std/Io/File.zig:82`)
  - `std.Io.Timestamp.nanoseconds: i96` (`lib/std/Io.zig:1022`)
- **Decision**:
  - Replace the current 3-syscall `openFile` -> `f.stat` -> `close` sequence in `StudioOverlay.refreshFilePickerEntries` (`src/ui/studio_overlay.zig:4224`) and `DatasetSequence` (`src/data/dataset_sequence.zig:950`) with `dir.statFile(io, ent.name, .{})`.
  - Assign `mtime_ns = @as(i128, st.mtime.nanoseconds)` (widening `i96` -> `i128` is lossless) and `size_bytes = @intCast(st.size)`.
  - Extract a pure `buildPickerEntryFromStat(name, is_dir, stat)` helper so unit tests can exercise both real `tmpDir` files with distinct timestamps and deterministic synthetic `mtime` values.

---

## 2. `.tar` / `.tar.gz` Safety, Complexity & Memory (`FR-002` / A2)

- **LongLink (`'L'`) / PAX (`'x'`) Name Cap**:
  - Add `max_name_bytes: usize = 64 * 1024` to `TarLimits` in `src/io/tar_source.zig`.
  - Check `if (size > limits.max_name_bytes) return error.EntryTooLarge;` **before** `gpa.dupe` for both `'L'` and `'x'` records so an adversarial `.tar` cannot force an OOM allocation.
- **TAR-internal `.pvd` Lookup (`O(M·N)` -> `O((M+N) log N)`)**:
  - In `src/data/dataset_sequence.zig` (`buildTarSequence`), build a temporary sorted index array of normalized entry indices (`std.mem.sort`, comparing normalized path with `\` -> `/`, tie-breaking by original entry index).
  - Resolve each `.pvd` `<DataSet file="..."/>` via binary search (`O(log N)` worst-case, immune to hash-flooding DoS).
  - Preserve exact behavior: exact match takes precedence over `\`-normalized match, and duplicate names return the earliest entry index (locked by characterization tests before refactoring).
- **`gunzipAlloc` Initial Capacity (`ISIZE` Cap)**:
  - RFC 1952 stores uncompressed size mod $2^{32}$ in the last 4 bytes (`ISIZE`, little-endian `u32`).
  - Pre-allocate `out.ensureTotalCapacity(gpa, cap)` where `cap = @min(@as(u64, isize_u32), max_output_bytes, @as(u64, compressed.len) * 1032)` (1032 is the theoretical maximum DEFLATE compression ratio).
  - If the actual inflated size exceeds `cap` (e.g. >4 GiB wrap or multi-member gzip), `ArrayList` grows normally up to `max_output_bytes`. Peak memory for a 2 GiB `.tar.gz` drops from ~5 GiB to ~2 GiB.
- **TAR Fuzzer Reachability**:
  - Enhance `"fuzz tar archive reader"` in `src/io/tar_source.zig` to repair header checksums on multiple 512-byte blocks (and/or mutate a valid multi-entry seed containing `'L'` and `'x'` headers) so the fuzzer reaches PAX/LongLink/multi-entry code paths.

---

## 3. Windows Zero-Console GUI Subsystem (`FR-005` / B1)

- **Verified API**:
  - `std.Build.Step.Compile.subsystem: ?std.zig.Subsystem` (`lib/std/Build/Step/Compile.zig:185`).
- **Decision**:
  - In `build.zig`, set `if (target.result.os.tag == .windows) exe.subsystem = .windows;`.
  - When launched by double-click (or D&D onto `p3.exe`), Windows creates **zero** console window — not even a 1-frame flash.
  - For CLI invocations (`--help`, `-h`, `help`, `inspect`, `export`, `mcp`), add a tiny `attachParentConsoleIfNeeded()` helper in `src/cli/commands.zig` (Windows-only, dynamically loading `kernel32.dll` `AttachConsole(ATTACH_PARENT_PROCESS = 0xFFFFFFFF)` and `GetStdHandle`):
    - If `GetStdHandle(STD_OUTPUT_HANDLE)` is already valid (e.g. stdout redirected to a pipe or file in CI/PowerShell), leave it untouched.
    - Otherwise call `AttachConsole(0xFFFFFFFF)` so output prints cleanly to the invoking `cmd.exe` / PowerShell terminal.
    - Note: Pure Zig dynamic lookup (`std.DynLib.open("kernel32.dll")`), zero `@cImport`.

---

## 4. Camera "Fit All" vs "Isometric" Separation (`FR-006` / B2)

- **Current Bug**:
  - `src/ui/studio_overlay.zig:1978` maps both `.fit_all` and `.preset_iso` to `UiAction{ .apply_preset = .isometric }`.
- **Decision**:
  - Add `OrbitCamera.fitBoundsKeepOrientation(self: *OrbitCamera, bbox: soa.BoundingBox) void` in `src/render/camera.zig`: updates `target = bbox.center()`, `distance = @max(bbox.diagonal(), 1e-4) * 1.35`, `min_dist`, `max_dist`, while preserving `yaw_rad`, `pitch_rad`, and `fov_y_rad`.
  - Add `UiAction.fit_camera` (distinct from `.apply_preset`). Toolbar `全体表示` emits `.fit_camera`; `等角` emits `.{ .apply_preset = .isometric }`.
  - Bounding box used for fitting includes each visible layer's `offset` (`shiftedBBox(slot.mesh_bbox, slot.offset)`).

---

## 5. Toolbar Cleanup, Active-Layer HUD & Accidental-Action Guards (`FR-007`..`FR-009` / B3–B5)

- **Remove Redundant Toolbar Button (`FR-007`)**:
  - Remove the `表現` (`.cycle_representation`) button from `toolbar_specs` in `src/ui/studio_overlay.zig`. Update toolbar index tests accordingly.
- **Active-Layer HUD Sync (`FR-008`)**:
  - In `src/render/vk_context.zig`, derive `dataset_label`, `vertex_count`, `cell_count`, `step_time`, `step_index` (or local clamped step), and `scalar_min` / `scalar_max` from the active layer (`loader.layers.activeLayer()`) instead of hardcoding layer 0's `dataset_label_buf` / `active_raw_verts` / `active_raw_cells`.
- **Escape Key Guard (`FR-009`)**:
  - In `src/render/vk_context.zig`, when `ev == .key_escape` and no modal/popup/picker is open, do **not** set `running = false`. Users exit via window close button, `Alt+F4`, or `Ctrl+Q`.
- **Win32 `FNERR_BUFFERTOOSMALL` (`FR-009`)**:
  - In `src/platform/dialog.zig`, call `CommDlgExtendedError()` from `comdlg32.dll` when `GetOpenFileNameW` returns `0`. If `0x3003` (`FNERR_BUFFERTOOSMALL`), return `DialogResult.too_many` instead of `.cancelled`, and display a clear Japanese toast in `vk_context.zig`.
- **Non-Destructive Default Export Naming (`FR-009`)**:
  - Add `resolveNonClobberPathAlloc(io, gpa, desired_path)` used by GUI exports when the target file already exists: appends `_001`, `_002`, ... before the extension (e.g. `p3_export.png` -> `p3_export_001.png`) up to `_999`. CLI explicit `-o <path>` continues to overwrite as expected in scripts.

---

## 6. PushConstant Budget & Shader Notes for Comparison Features (Handoff to `plan.md`)

- **Observed Constraint**:
  - `shaders/mesh.vert` and `shaders/mesh.frag` currently use exactly **128 bytes** of push constants (`mat4 mvp` 64B + 4 × `vec4` 64B = 128B, the Vulkan guaranteed minimum `maxPushConstantsSize`).
- **Key Findings for `plan.md` (Next Heavy Phase)**:
  1. **Layer 3D Offset (`C4`)**: Can be folded completely on CPU into `mvp = vp * translate(offset)` and slice plane `d' = d + dot(n, offset)` — **0 extra push-constant bytes**.
  2. **Layer Opacity & Solid Tint (`C3`)**:
     - `display_params.rgb` already carries the solid color (`default_r, default_g, default_b`), so it directly serves as `tint_rgb` when `color_mode == .solid_tint`.
     - `opacity` (`0.05..1.0`) and `color_source` (1 bit: colormap vs solid tint) can be packed into `display_params.w` (e.g., positive `+opacity` for colormap, negative `-opacity` for solid tint, or `abs(w)` = opacity & sign = color source) — keeping push constants strictly at **128 bytes** with full Vulkan 1.4 portability!
     - Alpha-blended pipelines (`blendEnable = VK_TRUE`, `depthWriteEnable = VK_FALSE`) for slots with `opacity < 0.999` vs opaque pipelines (`blendEnable = VK_FALSE`, `depthWriteEnable = VK_TRUE`) for `opacity >= 0.999` will be designed in `plan.md`.
  3. **Side-by-Side Split Viewports (`C2`)**:
     - Dynamic `vkCmdSetViewport` + `vkCmdSetScissor` per visible layer pane inside the same `VkRenderPass`, using each pane's aspect ratio for `cam.viewProjectionMatrix(pane_w, pane_h)`.
     - Pane borders & pane layer-name badges drawn in the single full-screen UI overlay pass on top.
  4. **Async Multi-Layer Worker & `planSlotSync` (`A3` / `A4`)**:
     - Exact thread ownership, cancellation epoch, and `layer_sync.qnt` invariants for multi-layer async loading will be designed and formally verified in the next phase (`layer_sync.qnt` + `plan.md`).
