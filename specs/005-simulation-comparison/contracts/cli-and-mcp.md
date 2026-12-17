# CLI & MCP Interface Contracts: `005-simulation-comparison`

**Baseline**: `specs/004-ux-and-layers/contracts/cli-and-mcp.md`  
**Created**: 2026-12-11

---

## 1. CLI Contract (`src/cli/commands.zig`)

### 1.1 Startup & Exit-Code Semantics (Documented Surface & D2 Alignment)

| Invocation | Behavior | Exit Code |
|---|---|---|
| `p3` (display available) | Launch GUI in welcome state (zero console window on Windows `.windows` subsystem) | `0` |
| `p3` (headless / no display) | Print usage to stdout/stderr (no crash) | `0` |
| `p3 --help` / `-h` / `help` | Print CLI usage (attaches parent console on Windows if stdout not redirected) | `0` |
| `p3 <existing-path-or-paths...>` | Launch GUI with loaded file / folder / sequential multi-file dataset | `0` |
| `p3 <unknown-word>` (does not exist AND contains no `/` `\` separator AND no supported dataset/archive extension) | Print `unknown subcommand: <word>` to stderr | `2` |
| `p3 view <path...>` | Launch GUI with one or more sequential files / folder / archive | `0` |

### 1.2 New Comparison Flags on `p3 view` and `p3 export` (`FR-015`)

All existing `p3 export` / `p3 view` / `p3 inspect` flags remain backward-compatible. New optional flags:

| Flag | Values | Default | Description |
|---|---|---|---|
| `--layout` | `overlay` \| `side-by-side` | `overlay` | Multi-layer viewport layout (`FR-011`) |
| `--color-scale` | `unified` \| `per-layer` | `unified` | Shared global scalar range vs per-layer range (`FR-010`) |
| `--compare-hud` / `--no-compare-hud` | boolean | `true` (when >=2 layers) | Include/hide comparison stats summary HUD (`FR-014`) |
| `--layer-opacity` | `<index>:<0.05..1.0>` (repeatable) | `1.0` | Set opacity for layer `<index>` (`FR-012`) |
| `--layer-color-mode` | `<index>:<scalar\|tint>` (repeatable) | `scalar` | Set coloring mode for layer `<index>` (`FR-012`) |
| `--layer-tint` | `<index>:#RRGGBB` (repeatable) | auto palette | Set solid tint RGB for layer `<index>` (`FR-012`) |
| `--layer-offset` | `<index>:<dx>,<dy>,<dz>` (repeatable) | `0,0,0` | Set 3D world-space translation offset for layer `<index>` (`FR-013`) |
| `--auto-space-x` | flag | off | Automatically arrange visible layers along +X without overlap (`FR-013`) |

Example:
```bash
p3 export model_a.tar.gz --layer model_b.tar.gz \
  --layout side-by-side --color-scale unified \
  --layer-opacity 1:0.85 -o compare.png
```

---

## 2. MCP Server Contract (`src/mcp/server.zig`)

Total MCP tools: **12** (11 existing from `004-ux-and-layers` + 1 new `p3_configure_comparison`).

### 2.1 New Tool: `p3_configure_comparison`

Configures global multi-simulation comparison settings.

**Input Schema**:
```json
{
  "type": "object",
  "properties": {
    "layout": { "type": "string", "enum": ["overlay", "side-by-side"] },
    "color_scale": { "type": "string", "enum": ["unified", "per-layer"] },
    "show_compare_hud": { "type": "boolean" },
    "auto_space_x": { "type": "boolean" },
    "reset_offsets": { "type": "boolean" }
  }
}
```

**Response**:
```json
{
  "layout": "side-by-side",
  "color_scale": "unified",
  "show_compare_hud": true,
  "unified_scalar_range": { "min": 0.0, "max": 25.0 },
  "layer_count": 2
}
```

### 2.2 Extended Tool: `p3_configure_layer`

Adds optional appearance and offset fields (fully backward-compatible with `004-ux-and-layers`):
- `opacity` (`number`, clamped to `[0.05, 1.0]`)
- `color_mode` (`"scalar"` | `"tint"`)
- `tint_rgb` (`[r, g, b]` in `[0.0, 1.0]`)
- `offset` (`[dx, dy, dz]`)

### 2.3 Extended Tool: `p3_render_snapshot` & Error Diagnostics (`FR-014`, `FR-015` / 案 2・20)

- **Unified Timeline Reporting**: `current_step` and `total_steps` in `p3_render_snapshot` reflect the **shared global timeline** (matching `p3_set_timestep`), eliminating the prior mismatch where `p3_render_snapshot` reported layer 0 while `p3_set_timestep` reported global steps.
- **Comparison Statistics (`layer_stats`)**: `p3_render_snapshot` returns an array `layer_stats`:
  ```json
  "layer_stats": [
    {
      "layer_id": 1,
      "name": "model_a.vtu",
      "visible": true,
      "local_step": 4,
      "step_count": 12,
      "step_time": 0.4,
      "vertex_count": 1024,
      "cell_count": 512,
      "has_scalar": true,
      "min": 0.0,
      "max": 10.0,
      "mean": 4.82
    }
  ]
  ```
- **Actionable Layer Load Errors (案 20)**: If syncing or loading an extra layer fails during `p3_render_snapshot` or `p3_export_media`, the MCP JSON-RPC error message MUST include `layer_id`, `name`, and the underlying Zig error name (e.g. `"failed to load layer 2 (model_b.vtu): InvalidVtu"`).

---

## 3. Documented Backward-Compatibility Surface Notes (案 2)

For maintainers auditing `003` -> `004` -> `005` changes:
1. `p3` with no arguments: GUI launch when a display is present; prints usage with exit code `0` when headless.
2. `p3 <path...>`: launches GUI when `<path>` exists or looks like a path/dataset; unknown bare words fail with exit code `2`.
3. `p3_load_dataset`: accepts either `path` (string) or `paths` (string array).
4. `p3_render_snapshot` / `p3_export_media`: `show_hud` acts as a master default; individual `show_colorbar` / `show_gizmo` / `show_info` override it when explicitly provided.
5. `p3_render_snapshot`: adds `show_colorbar`, `show_gizmo`, `show_info`, `layout`, `color_scale`, and `layer_stats` fields.
