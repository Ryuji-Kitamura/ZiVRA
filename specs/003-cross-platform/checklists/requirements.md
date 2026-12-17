# Specification Quality Checklist: P3 Modern Design System, Full VTK, Multi-Format Media Export & Cross-Platform Native Support (`003-cross-platform`)

**Purpose**: Validate specification completeness, clarity, and alignment with all 20 user-agreed items and Constitution Principles I–VI before implementation planning
**Created**: 2026-12-09
**Feature**: [spec.md](file:///home/kitamura/projects/p3/specs/003-cross-platform/spec.md)

## Content Quality

- [x] Written clearly in Japanese for direct user review
- [x] Focused on user experience, tactile GUI responsiveness, format interoperability, and multi-OS portability
- [x] Zero ParaView-style dense pipeline trees and zero terminal/path-typing UI in GUI
- [x] All mandatory sections (`User Scenarios & Testing`, `Requirements`, `Success Criteria`, `Assumptions`) completed

## 20-Item Scope Coverage Verification

- [x] 1. Design System introduction (semantic tokens, 8px grid, surface/text hierarchy, nijibox design-system reference principles) -> `US1`, `FR-001`
- [x] 2. State Layers (`Default / Hover / Pressed / Active / Disabled` tactile feedback) -> `US1`, `FR-002`
- [x] 3. Visual polish, 1px hairline borders, soft shadows, vector icons + `Gen Interface JP`, Dark/Light themes -> `US1`, `FR-003`
- [x] 4. Immediate modal close fix (`[閉じる]`, top-right `×`, outside click -> instant 1-frame redraw) -> `US1`, `FR-004`, `SC-001`
- [x] 5. Hover tracking fix (non-dragging pointer motion forwarded + redraw on hover transition) -> `US1`, `FR-004`, `SC-001`
- [x] 6. Line rendering (`VK_PRIMITIVE_TOPOLOGY_LINE_LIST` for `hello.vtk` `POLYDATA` `LINES`) -> `US2`, `FR-005`, `SC-002`
- [x] 7. Representation mode switching (`Auto / Surface / Wireframe(Lines) / Points(Particles)`) in GUI/CLI/MCP -> `US2`, `FR-005`, `SC-002`
- [x] 8. Display settings card (background color presets, particle size slider, line width) -> `US2`, `FR-006`
- [x] 9. Export destination picker, last-folder persistence, and full output path display -> `US4`, `FR-007`
- [x] 10. Still image formats & compression controls (`PNG` store/fast/default/best, `JPG` quality `1..100`, `PPM`, `SVG` vector/hybrid) -> `US4`, `FR-008`, `SC-003`
- [x] 11. Animation/video formats & codec controls (`APNG`, `Animated GIF`, JS-free `Animated SVG`, `PNG Sequence`, plus `ffmpeg` `MP4/WebM/MKV` x `H.264/H.265/VP9/AV1` x CRF/preset) -> `US4`, `FR-009`, `SC-003`
- [x] 12. WSLg file picker `[ダウンロード]` shortcut (`/mnt/c/Users/<user>/Downloads` auto-detection) -> `US1`, `FR-010`
- [x] 13. Full major VTK formats (Legacy ASCII/Binary 5 dataset types + XML `.vtu/.vtp/.vti/.vts/.vtr/.pvd`) -> `US3`, `FR-011`, `SC-002`
- [x] 14. `CELL_DATA` support & multi-scalar variable switching -> `US3`, `FR-012`
- [x] 15. Time variable recognition (`TimeValue` / `timestep` / CSV column / index) & switching -> `US3`, `FR-013`
- [x] 16. Cross-platform OS abstraction layer (`src/platform/` for Linux / Windows / macOS) -> `US5`, `FR-014`
- [x] 17. Portable `build.zig` (no `/usr/bin/...` hardcoding) & 3-OS cross-compilation gate -> `US5`, `FR-015`, `SC-004`
- [x] 18. GUI event-to-redraw automated integration tests (`zig build test` pixel-diff & `needs_redraw` assertions) -> `US1`, `FR-016`, `SC-001`
- [x] 19. UI offscreen PNG screenshot visual verification -> `FR-016`, `SC-001`
- [x] 20. Constitution quality gates (Quint, 5K+ fuzzers, `spirv-val`, `VK_LAYER_KHRONOS_validation` 0 errors, `< 0.2s` startup) -> `FR-017`, `SC-005`

## Requirement Completeness & Readiness

- [x] No `[NEEDS CLARIFICATION]` markers remain
- [x] All requirements (`FR-001`..`FR-017`) are unambiguous and testable
- [x] All measurable outcomes (`SC-001`..`SC-005`) have concrete pass/fail criteria
- [x] Ready for Quint formal modeling, `plan.md`, and `tasks.md`
