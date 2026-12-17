# Quickstart & Verification Scenarios: `005-simulation-comparison`

**Created**: 2026-12-11

---

## 1. Windows Zero-Console Launch & Camera Controls (`SC-001`)

1. Double-click `p3.exe` from Windows Explorer:
   - Verify **no** black `cmd.exe` window appears or remains open.
2. From `cmd.exe` or PowerShell, run:
   ```powershell
   .\p3.exe --help
   .\p3.exe inspect sample.vtk
   ```
   - Verify output prints cleanly to the terminal.
3. Load a dataset, rotate the 3D view arbitrarily, then click **`全体表示`**:
   - Verify the model re-centers and fits without resetting your viewing angle.
4. Click **`等角`**:
   - Verify the camera rotates to the isometric preset and fits.
5. Verify the top toolbar has **no** duplicate `表現` button, and pressing `Esc` with no modal open does **not** close the app.

---

## 2. Multi-Simulation Comparison Workflow (`SC-002`)

1. Open simulation A (`model_a.tar.gz`) and add simulation B (`model_b.tar.gz`) via **`レイヤー`** -> **`+ ファイル追加`**.
2. Click layer 2 in the **`レイヤー`** panel:
   - Verify the right HUD updates **all** fields (filename, vertex count, cell count, time, step position, scalar choices, scalar range).
3. Verify **共通カラースケール（統一）** is ON by default so both layers share `[min_all, max_all]`; toggle to **個別** and observe per-layer scaling.
4. Switch layout from **重ね合わせ** to **並べて比較（Side-by-Side）**:
   - Drag the camera in one pane and scrub the timeline; verify both panes stay 100% synchronized.
5. Switch back to **重ね合わせ**, set layer 2 opacity to `45%` (`0.45`, US1/AC3) and color mode to **単色ティント**:
   - Verify layer 1 is visible through translucent layer 2.
6. Click **X 自動並列配置（Auto-Space X）** and then **リセット**:
   - Verify layer 2 translates cleanly without overlapping layer 1 and resets back to `{0, 0, 0}`.
7. Inspect the **比較 HUD サマリ** showing `min / max / mean` and step time for each visible layer.
8. Export PNG twice using the default filename `p3_export`:
   - Verify the second export saves as `p3_export_001.png` without silently overwriting `p3_export.png`.

---

## 3. Automated Verification Gates (`SC-003`, `SC-004`)

```bash
# 1. Recompile & validate shaders (if mesh.frag / ui.frag modified)
glslangValidator -V shaders/mesh.frag -o shaders/spv/mesh.frag.spv && spirv-val shaders/spv/mesh.frag.spv

# 2. Formal verification (Quint simulation + Apalache)
quint run --invariant=allInvariants --max-samples=1000 specs/005-simulation-comparison/layer_sync.qnt
quint verify --invariant=allInvariants --max-steps=10 specs/005-simulation-comparison/layer_sync.qnt

# 3. Full unit + Vulkan + MCP multi-layer test suite (validation_errors == 0)
zig build test --summary all

# 4. ReleaseSafe fuzzing (including enhanced multi-header TAR & gzip fuzzers)
zig build test -Doptimize=ReleaseSafe -Dtest-filter="fuzz tar archive reader" --fuzz=5K
zig build test -Doptimize=ReleaseSafe -Dtest-filter="fuzz gzip decoder" --fuzz=5K

# 5. Offscreen PNG visual audit (Overlay, Side-by-Side, Translucent Tint, Offset, Compare HUD)
P3_UI_SCREENSHOT_DIR=/tmp/p3_005_audit zig build test -Dtest-filter="VkContext GUI event-to-redraw pixel-diff integration tests"

# 6. 5-target cross-build + Windows ReleaseFast GUI binary
zig build -Dtarget=x86_64-linux
zig build -Dtarget=aarch64-linux
zig build -Dtarget=x86_64-windows
zig build -Dtarget=aarch64-macos
zig build -Dtarget=x86_64-macos
zig build -Dtarget=x86_64-windows -Doptimize=ReleaseFast
```
