# Specification Quality Checklist: P3 Pro Desktop Studio UX, Native Explorer & Archive Workflow, Crisp HiDPI Typography, Export Feedback & Multi-Layer Synchronized Overlay (`004-ux-and-layers`)

**Purpose**: Validate specification completeness, clarity, traceability across all 11 user-agreed improvements, and alignment with Constitution Principles I–VI before task breakdown and implementation
**Created**: 2026-12-11
**Feature**: [spec.md](file:///home/kitamura/projects/p3/specs/004-ux-and-layers/spec.md)

## Content Quality

- [x] Written clearly in Japanese for direct user review and readable standalone in any environment (even without Zig or Spec-Kit installed)
- [x] Directly addresses every real-device Windows review finding without introducing ParaView-style complex pipeline trees or terminal-like UI
- [x] Preserves Constitution Principle I (Pure-Zig + Vulkan 1.4, zero external C/C++ library FFI) and Principle VI (OS-specific code isolated in `src/platform/`, 5-target cross-build)
- [x] All mandatory sections (`User Scenarios & Testing`, `Edge Cases`, `Requirements`, `Key Entities`, `Success Criteria`, `Assumptions`) completed

## 11-Item Scope Coverage Verification (Dependency-Ordered Phases 1–5)

- [x] 1. Pure-Zig `.tar` / `.tar.gz` / `.tgz` / single `.gz` (`.vtk.gz`, `.vtu.gz`, `.csv.gz`, etc.) zero-temp-file loading -> `US1`, `FR-001`, `SC-001`
- [x] 2. Multi-file sequential VTK batch loading (`openPaths` natural sort) & whole-folder loading (`openDirectory`) -> `US1`, `FR-002`, `SC-001`
- [x] 3. Double-click `p3.exe` direct GUI launch (`args.len <= 1`) & file / folder / multi-file drag-and-drop launch + `WM_DROPFILES` batching -> `US1`, `FR-003`, `SC-001`
- [x] 4. Crisp text rendering & Windows HiDPI (`SetProcessDpiAwarenessContext` Per-Monitor V2, `@round` integer pixel snapping, `ui.frag` glyph contrast/gamma shaping) -> `US2`, `FR-004`, `SC-002`
- [x] 5. De-"AI-ifying" Visual UI redesign (neutral charcoal grey surfaces replacing blue-slate + neon cyan, restrained studio-blue accent, crisp `4/6/8px` radii, 1px borders, grouped toolbar separators) -> `US2`, `FR-005`, `SC-002`
- [x] 6. Zero-console-flash Win32 native Explorer dialogs (`GetOpenFileNameW` multi-select + `SHBrowseForFolderW`) + overhauled in-app file picker (**modified-time newest-first default** / name sort toggle, Windows `\` & drive root `navigateUp`, draggable scrollbar, extension badges, search filter & `[このフォルダを開く]`) -> `US1`, `FR-006`, `SC-003`
- [x] 7. YouTube-style upward FPS selector popup (`5 / 15 / 24 / 30 / 60 / 120 fps` 1-click selection) -> `US3`, `FR-007`, `SC-003`
- [x] 8. Per-element surrounding UI (HUD) toggles during export (`colorbar`, `gizmo`, `info` across GUI / CLI / MCP) -> `US4`, `FR-008`, `SC-004`
- [x] 9. Vector SVG face-normal diffuse+ambient lighting shading & `ExportHudOptions` sync -> `US4`, `FR-009`, `SC-004`
- [x] 10. Pre-export 1-frame `"書き出し中..."` progress overlay & post-export `"書き出し完了"` confirmation modal with full saved path -> `US4`, `FR-010`, `SC-004`
- [x] 11. Drawing-app style Multi-Layer VTK overlay (`LayerManager`, `+ ファイル追加` / `+ フォルダ追加`, per-layer eye visibility / representation / scalar, shared camera & synchronized multi-layer playback and export) -> `US5`, `FR-011`, `SC-005`

## Requirement Completeness & Readiness

- [x] No `[NEEDS CLARIFICATION]` markers remain
- [x] All functional requirements (`FR-001`..`FR-012`) are unambiguous and directly testable
- [x] All measurable outcomes (`SC-001`..`SC-005`) have concrete pass/fail verification gates
- [x] Ready for Step 2 (`layer_sync.qnt`, `research.md`, `data-model.md`, `contracts/cli-and-mcp.md`, `quickstart.md`, `plan.md`)
