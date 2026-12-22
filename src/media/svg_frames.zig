//! SVG shapes and the SVG / Animated SVG assembly (moved from `src/media/video_exporter.zig`
//! in refactor step G6).

const std = @import("std");
const layer_manager = @import("mesh").layer_manager;
const soa = @import("data").soa_mesh;
const vk_context = @import("render").vk_context;
const scene_guides = @import("render").scene_guides;
const playback_controller = @import("mesh").playback_controller;
const svg_writer = @import("export").svg_writer;
const ui_state = @import("ui").ui_state;
const export_config = @import("export_config");
const frame_render = @import("frame_render.zig");
const frame_sink = @import("frame_sink.zig");

const ExportConfig = export_config.ExportConfig;
const FrameRenderer = frame_render.FrameRenderer;
const SvgOverLimit = export_config.SvgOverLimit;
const effectiveHud = export_config.effectiveHud;
const fileWriteError = frame_sink.fileWriteError;
const flushCloseAndSize = frame_sink.flushCloseAndSize;
const frameState = frame_render.frameState;
const recordedWriteError = export_config.recordedWriteError;
const stream_write_buf_len = frame_sink.stream_write_buf_len;
const svgHudVisibility = export_config.svgHudVisibility;
const syncLayerSlots = frame_render.syncLayerSlots;

/// Same 5-stop piecewise Viridis as `shaders/mesh.frag`.
const viridis_stops = [5][3]f32{
    .{ 0.2670, 0.0049, 0.3294 },
    .{ 0.2297, 0.3224, 0.5457 },
    .{ 0.1276, 0.5669, 0.5506 },
    .{ 0.3692, 0.7889, 0.3829 },
    .{ 0.9932, 0.9062, 0.1439 },
};

pub fn viridisColor(t: f32) svg_writer.Color {
    const safe_t = if (std.math.isFinite(t)) t else 0.0;
    const x = std.math.clamp(safe_t, 0.0, 1.0) * 4.0;
    const i: usize = @min(@as(usize, @intFromFloat(@floor(x))), 3);
    const f = x - @as(f32, @floatFromInt(i));
    var rgb: [3]u8 = undefined;
    for (0..3) |k| {
        const c = viridis_stops[i][k] + (viridis_stops[i + 1][k] - viridis_stops[i][k]) * f;
        rgb[k] = unitToByte(c);
    }
    return .{ .r = rgb[0], .g = rgb[1], .b = rgb[2] };
}

fn unitToByte(c: f32) u8 {
    return @intFromFloat(@round(std.math.clamp(c, 0.0, 1.0) * 255.0));
}

fn colorFromRgb(rgb: [3]f32) svg_writer.Color {
    return .{ .r = unitToByte(rgb[0]), .g = unitToByte(rgb[1]), .b = unitToByte(rgb[2]) };
}

/// How `buildSvgPrimitivesAlloc` draws the mesh.
pub const SvgMeshStyle = struct {
    representation: playback_controller.RepresentationMode = .auto,
    scalar_range: soa.ScalarRange = .{ .min = 0.0, .max = 1.0 },
    /// Viridis by `Vertex.scalar`; otherwise `default_color`.
    color_by_scalar: bool = true,
    default_color: svg_writer.Color = svg_writer.Color.white,
    line_width: f32 = 1.5,
    point_radius: f32 = 2.5,
    /// Shades triangle fills by their face normal (`shadeFaceColor`); lines and points stay flat.
    face_shading: bool = true,

    fn colorFor(self: SvgMeshStyle, scalar: f32) svg_writer.Color {
        if (!self.color_by_scalar) return self.default_color;
        const span = self.scalar_range.max - self.scalar_range.min;
        const t = if (span > 0.0) (scalar - self.scalar_range.min) / span else 0.0;
        return viridisColor(t);
    }
};

/// Two-sided face lighting for SVG `<polygon>` fills (research.md, FR-009):
/// `clamp(ambient + diffuse * |n . l|, 0, 1)`.
pub const svg_light_ambient: f32 = 0.32;
const svg_light_diffuse: f32 = 0.68;
/// Light direction in camera space: right, up, toward the viewer.
pub const svg_light_camera = [3]f32{ 0.35, 0.45, 0.82 };

fn vec3Dot(a: [3]f32, b: [3]f32) f32 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

fn vec3Sub(a: [3]f32, b: [3]f32) [3]f32 {
    return .{ a[0] - b[0], a[1] - b[1], a[2] - b[2] };
}

fn vec3Cross(a: [3]f32, b: [3]f32) [3]f32 {
    return .{
        a[1] * b[2] - a[2] * b[1],
        a[2] * b[0] - a[0] * b[2],
        a[0] * b[1] - a[1] * b[0],
    };
}

/// `null` for zero-length or non-finite vectors.
pub fn vec3Normalize(v: [3]f32) ?[3]f32 {
    const len = @sqrt(vec3Dot(v, v));
    if (!std.math.isFinite(len) or !(len > 0.0)) return null;
    const n = [3]f32{ v[0] / len, v[1] / len, v[2] / len };
    if (!std.math.isFinite(n[0]) or !std.math.isFinite(n[1]) or !std.math.isFinite(n[2])) return null;
    return n;
}

/// World-space direction of `svg_light_camera` for the column-major
/// view-projection `mvp` (`OrbitCamera.viewProjMatrix` layout). The camera
/// axes come from the matrix rows: row 0 is screen right, row 1 is screen down
/// (Vulkan clip Y), and the view direction is row 3 (`w`) for a perspective
/// projection or row 2 (depth) for an orthographic one.
/// `null` when the matrix has no usable axes.
pub fn svgLightDirection(mvp: [16]f32) ?[3]f32 {
    const m = mvp;
    const right = vec3Normalize(.{ m[0], m[4], m[8] }) orelse return null;
    const down = vec3Normalize(.{ m[1], m[5], m[9] }) orelse return null;
    const forward = vec3Normalize(.{ m[3], m[7], m[11] }) orelse
        vec3Normalize(.{ m[2], m[6], m[10] }) orelse return null;
    const l = svg_light_camera;
    var dir: [3]f32 = undefined;
    for (0..3) |k| {
        dir[k] = l[0] * right[k] - l[1] * down[k] - l[2] * forward[k];
    }
    return vec3Normalize(dir);
}

fn scaleChannel(c: u8, k: f32) u8 {
    return unitToByte(@as(f32, @floatFromInt(c)) / 255.0 * k);
}

/// `base` lit by `light` (world space) on the triangle `pts`; both faces are
/// lit alike. Degenerate or non-finite triangles, and `light == null`, keep `base`.
pub fn shadeFaceColor(base: svg_writer.Color, pts: [3][3]f32, light: ?[3]f32) svg_writer.Color {
    const l = light orelse return base;
    const n = vec3Normalize(vec3Cross(vec3Sub(pts[1], pts[0]), vec3Sub(pts[2], pts[0]))) orelse return base;
    const ndl = @abs(vec3Dot(n, l));
    if (!std.math.isFinite(ndl)) return base;
    const k = std.math.clamp(svg_light_ambient + svg_light_diffuse * ndl, 0.0, 1.0);
    return .{ .r = scaleChannel(base.r, k), .g = scaleChannel(base.g, k), .b = scaleChannel(base.b, k), .a = base.a };
}

/// Projects `mesh` with the column-major `mvp` into SVG primitives. Triangle
/// fills are shaded by their face normal against a camera-fixed light
/// (`shadeFaceColor`, unless `style.face_shading` is `false`); lines and
/// points keep flat colors:
/// - `auto`: triangles, explicit lines, and `vertex` / `poly_vertex` cells;
///   a mesh with none of these is drawn as points
/// - `surface`: triangles and explicit lines
/// - `wireframe`: every unique cell edge
/// - `points`: every vertex
/// Returns `null` without projecting anything when the candidate count
/// exceeds `budget` (`null` = no limit), so huge meshes never allocate a
/// vector frame that would be replaced by a raster anyway. Caller owns the
/// returned slice.
pub fn buildSvgPrimitivesAlloc(
    gpa: std.mem.Allocator,
    mesh: *const soa.SoaMesh,
    mvp: [16]f32,
    width: u32,
    height: u32,
    style: SvgMeshStyle,
    budget: ?usize,
) !?[]svg_writer.Primitive {
    const xs = mesh.xs();
    const ys = mesh.ys();
    const zs = mesh.zs();
    const sc = mesh.scalars();
    const repr = style.representation;

    const tris: []const u32 = if (repr == .auto or repr == .surface)
        try mesh.extractRenderTriangles(gpa)
    else
        &.{};
    defer gpa.free(tris);

    const line_mode: soa.LineExtractMode = if (repr == .wireframe) .all_edges else .explicit_lines_only;
    const lines: []const u32 = if (repr != .points)
        try mesh.extractRenderLines(gpa, line_mode)
    else
        &.{};
    defer gpa.free(lines);

    var vertex_cell_points: usize = 0;
    if (repr == .auto) {
        for (mesh.cell_types.items, 0..) |ct, ci| {
            if (ct == .vertex or ct == .poly_vertex) vertex_cell_points += mesh.cellIndices(ci).len;
        }
    }
    const has_geometry = tris.len >= 3 or lines.len >= 2 or vertex_cell_points > 0;
    const all_points = repr == .points or (repr == .auto and !has_geometry);
    const candidates = tris.len / 3 + lines.len / 2 + (if (all_points) xs.len else vertex_cell_points);
    if (budget) |limit| {
        if (candidates > limit) return null;
    }

    var out: std.ArrayList(svg_writer.Primitive) = .empty;
    errdefer out.deinit(gpa);
    try out.ensureTotalCapacity(gpa, candidates);

    const light: ?[3]f32 = if (style.face_shading) svgLightDirection(mvp) else null;
    var t: usize = 0;
    while (t + 2 < tris.len) : (t += 3) {
        var pts: [3][3]f32 = undefined;
        var s_sum: f32 = 0.0;
        for (0..3) |k| {
            const id = tris[t + k];
            pts[k] = .{ xs[id], ys[id], zs[id] };
            s_sum += sc[id];
        }
        const fill = shadeFaceColor(style.colorFor(s_sum / 3.0), pts, light);
        if (svg_writer.projectPolygon(mvp, &pts, width, height, fill, null)) |p| {
            try out.append(gpa, p);
        }
    }

    var l: usize = 0;
    while (l + 1 < lines.len) : (l += 2) {
        const a = lines[l];
        const b = lines[l + 1];
        const color = style.colorFor((sc[a] + sc[b]) * 0.5);
        if (svg_writer.projectLine(mvp, .{ xs[a], ys[a], zs[a] }, .{ xs[b], ys[b], zs[b] }, width, height, color, style.line_width)) |p| {
            try out.append(gpa, p);
        }
    }

    if (all_points) {
        for (0..xs.len) |id| {
            try appendPointPrimitive(gpa, &out, mvp, .{ xs[id], ys[id], zs[id] }, sc[id], width, height, style);
        }
    } else if (vertex_cell_points > 0) {
        for (mesh.cell_types.items, 0..) |ct, ci| {
            if (ct != .vertex and ct != .poly_vertex) continue;
            for (mesh.cellIndices(ci)) |id| {
                if (id >= xs.len) continue;
                try appendPointPrimitive(gpa, &out, mvp, .{ xs[id], ys[id], zs[id] }, sc[id], width, height, style);
            }
        }
    }

    return try out.toOwnedSlice(gpa);
}

fn appendPointPrimitive(
    gpa: std.mem.Allocator,
    out: *std.ArrayList(svg_writer.Primitive),
    mvp: [16]f32,
    p: [3]f32,
    scalar: f32,
    width: u32,
    height: u32,
    style: SvgMeshStyle,
) !void {
    if (svg_writer.projectCircle(mvp, p, style.point_radius, width, height, style.colorFor(scalar))) |prim| {
        try out.append(gpa, prim);
    }
}

/// Aspect (width / height) the fitted camera is made for (FR-032, plan
/// Design 1.1): the output, or with side-by-side layers the narrowest pane of
/// `computeComparisonPanes`, sized as the panes are drawn (rounded).
pub fn exportFitAspect(cfg: ExportConfig, layers: ?*layer_manager.LayerManager) f32 {
    const w: f32 = @floatFromInt(cfg.width);
    const h: f32 = @floatFromInt(@max(cfg.height, 1));
    const lm = layers orelse return w / h;
    const vis_total = lm.visibleLayerCount();
    if (lm.comparison.layout != .side_by_side or vis_total < 2) return w / h;
    const grid = layer_manager.computeComparisonPanesSplit(w, h, vis_total, lm.comparison.pane_split);
    var narrowest: f32 = std.math.inf(f32);
    for (grid.slice()) |pane| {
        const pw = @max(1.0, @round(pane.rect.w));
        const ph = @max(1.0, @round(pane.rect.h));
        narrowest = @min(narrowest, pw / ph);
    }
    return narrowest;
}

fn writeBytesFile(io: std.Io, path: []const u8, bytes: []const u8) !void {
    var file = try std.Io.Dir.cwd().createFile(io, path, .{ .truncate = true });
    defer file.close(io);
    try file.writeStreamingAll(io, bytes);
}

const SvgPrep = struct {
    primitives: []const svg_writer.Primitive,
    /// The frame had more candidates than the budget and was not projected.
    over_budget: bool = false,
    hud: []const svg_writer.HudText,
    scalar_range: soa.ScalarRange,
};

/// Which primitives `prepareSvgFrame` builds.
const PrimitivePlan = union(enum) {
    /// Forced hybrid output: no vector geometry.
    skip,
    /// Explicit `vector` mode: no guard.
    unlimited,
    /// `auto` mode: give up (raster) above this many candidates.
    budget: usize,
};

const SvgOutcome = struct {
    bytes: u64,
    used_mode: svg_writer.UsedMode,
    /// `vector` mode wrote more primitives than the limit (`data-model.md` 3.3).
    over_limit: ?SvgOverLimit = null,
};

/// Uploads frame `frame_idx` and projects the uploaded mesh per `plan`.
/// Memory comes from `arena`.
fn prepareSvgFrame(fr: *const FrameRenderer, arena: std.mem.Allocator, frame_idx: u32, plan: PrimitivePlan) !SvgPrep {
    if (fr.layers != null) return prepareLayeredSvgFrame(fr, arena, frame_idx, plan);
    const cfg = fr.cfg;
    const total_steps = fr.seq.stepCount();
    const st = frameState(cfg, total_steps, fr.base_cam, frame_idx, fr.total_frames);
    try fr.cache.ensureUploaded(fr.io, fr.seq, fr.vk, st.step_idx, st.slice_enabled, cfg.slice_axis, st.slice_pos);

    const mesh = fr.cache.displayMesh();
    const range = mesh.computeScalarRange();
    const display = fr.vk.display;

    var primitives: []const svg_writer.Primitive = &.{};
    var over_budget = false;
    const budget: ?usize = switch (plan) {
        .skip => null,
        .unlimited => null,
        .budget => |n| n,
    };
    const guides = svgSceneGuides(fr.vk);
    const guide_lines = guides.slice();
    if (plan != .skip) build: {
        // The guide lines count toward the same limit as the mesh (FR-014).
        var mesh_budget = budget;
        if (!reserveGuideBudget(&mesh_budget, guide_lines.len)) {
            over_budget = true;
            break :build;
        }
        const aspect = @as(f32, @floatFromInt(cfg.width)) / @as(f32, @floatFromInt(@max(cfg.height, 1)));
        const vp = st.cam.viewProjMatrix(aspect);
        const built = try buildSvgPrimitivesAlloc(arena, mesh, vp, cfg.width, cfg.height, .{
            // Slot 0's own mode, or the global default when it is `.auto`, as
            // the raster export draws it (013 `research.md` 1.2).
            .representation = fr.vk.slotRepresentation(0),
            .scalar_range = range,
            .color_by_scalar = mesh.has_scalar or range.max > range.min,
            .default_color = colorFromRgb(display.defaultGeometryColor()),
            .line_width = display.line_width_px,
            // Same size as the raster export (`DisplayConfig.point_size_px` is a diameter).
            .point_radius = display.point_size_px * 0.5,
        }, mesh_budget);
        const prims = built orelse {
            over_budget = true;
            break :build;
        };
        if (guide_lines.len == 0) {
            primitives = prims;
        } else {
            var all: std.ArrayList(svg_writer.Primitive) = .fromOwnedSlice(prims);
            try appendSvgGuidePrimitives(arena, &all, guide_lines, vp, cfg.width, cfg.height, null);
            primitives = all.items;
        }
    }

    return .{
        .primitives = primitives,
        .over_budget = over_budget,
        .hud = try svgInfoHudAlloc(arena, cfg, display.bg_color_rgb, fr.cache.label, st.step_idx, total_steps, fr.cache.step_time, fr.cache.step_time_float32, false),
        .scalar_range = range,
    };
}

/// Width of the guide lines in SVG: 1 px, not `DisplayConfig.line_width_px`
/// (research.md 4).
const svg_guide_line_width: f32 = 1.0;

/// Grid floor and bounding box (FR-014) per `vk.display`, over the same range
/// as the GPU path (`unionVisibleGuideBBox`: offsets included, before the
/// slice). Call after the frame's meshes are uploaded. Empty when nothing
/// visible holds vertices.
fn svgSceneGuides(vk: *const vk_context.VkContext) scene_guides.SceneGuides {
    return vk.sceneGuides();
}

/// Takes `count` guide lines from the primitive budget `remaining` (`null`:
/// no limit). Returns `false`, leaving `remaining` as it was, when they do not fit.
fn reserveGuideBudget(remaining: *?usize, count: usize) bool {
    const r = remaining.* orelse return true;
    if (count > r) return false;
    remaining.* = r - count;
    return true;
}

/// Where `appendSvgGuidePrimitives` puts the lines of one side-by-side pane.
const SvgGuidePane = struct {
    /// Top-left corner of the pane in the image.
    dx: f32,
    dy: f32,
};

/// Projects `guides` with `vp` into `out`. `vp` carries no layer offset: the
/// range already holds it. With `pane`, each line is cut to the
/// `width` x `height` pane (as the GPU scissors each pane; a line wholly
/// outside is dropped) and moved to the pane's corner. The SVG writer sorts
/// the lines by depth together with the mesh primitives.
fn appendSvgGuidePrimitives(
    arena: std.mem.Allocator,
    out: *std.ArrayList(svg_writer.Primitive),
    guides: []const scene_guides.GuideLine,
    vp: [16]f32,
    width: u32,
    height: u32,
    pane: ?SvgGuidePane,
) !void {
    try out.ensureUnusedCapacity(arena, guides.len);
    for (guides) |g| {
        var color = colorFromRgb(g.rgb);
        color.a = @intFromFloat(@round(std.math.clamp(g.opacity, 0.0, 1.0) * 255.0));
        var prim = svg_writer.projectLine(vp, g.a, g.b, width, height, color, svg_guide_line_width) orelse continue;
        if (pane) |p| {
            const l = &prim.line;
            const cut = clipSegmentToRect(.{ l.x0, l.y0, l.x1, l.y1 }, @floatFromInt(width), @floatFromInt(height)) orelse continue;
            l.x0 = cut[0] + p.dx;
            l.y0 = cut[1] + p.dy;
            l.x1 = cut[2] + p.dx;
            l.y1 = cut[3] + p.dy;
        }
        out.appendAssumeCapacity(prim);
    }
}

/// Cuts the segment `seg` (`x0, y0, x1, y1`) to the rectangle from `(0, 0)` to
/// `(w, h)` (Liang-Barsky). Returns `null` when no part of it is inside.
pub fn clipSegmentToRect(seg: [4]f32, w: f32, h: f32) ?[4]f32 {
    const x0 = seg[0];
    const y0 = seg[1];
    const ddx = seg[2] - x0;
    const ddy = seg[3] - y0;
    var t0: f32 = 0.0;
    var t1: f32 = 1.0;
    // Each edge as p * t <= q: left, right, top, bottom.
    const ps = [4]f32{ -ddx, ddx, -ddy, ddy };
    const qs = [4]f32{ x0, w - x0, y0, h - y0 };
    for (ps, qs) |p, q| {
        if (p == 0.0) {
            if (q < 0.0) return null;
            continue;
        }
        const t = q / p;
        if (p < 0.0) {
            if (t > t1) return null;
            t0 = @max(t0, t);
        } else {
            if (t < t0) return null;
            t1 = @min(t1, t);
        }
    }
    return .{ x0 + t0 * ddx, y0 + t0 * ddy, x0 + t1 * ddx, y0 + t1 * ddy };
}

/// Dataset name and step / time text of one SVG frame; empty when
/// `effectiveHud(cfg).info` is `false`. The time is shown as the data's own
/// (`ui_state.stepTimeText`; a widened f32 when `step_time_float32`, 013
/// FR-025), 「—」 when `step_time_missing` (013 FR-032). Memory comes from `arena`.
pub fn svgInfoHudAlloc(
    arena: std.mem.Allocator,
    cfg: ExportConfig,
    bg: [3]f32,
    label: []const u8,
    step_idx: u32,
    total_steps: u32,
    step_time: f64,
    step_time_float32: bool,
    step_time_missing: bool,
) ![]const svg_writer.HudText {
    var hud: std.ArrayList(svg_writer.HudText) = .empty;
    if (effectiveHud(cfg).info) {
        const text_color = hudTextColor(bg);
        try hud.append(arena, .{ .x = 16.0, .y = 28.0, .text = label, .size = 16.0, .color = text_color, .bold = true });
        var t_buf: [40]u8 = undefined;
        const t_str = ui_state.stepTimeShown(&t_buf, step_time, step_time_float32, step_time_missing);
        const status = try std.fmt.allocPrint(arena, "step {d}/{d}  t = {s}", .{ step_idx + 1, total_steps, t_str });
        try hud.append(arena, .{ .x = 16.0, .y = 50.0, .text = status, .size = 13.0, .color = text_color });
    }
    return try hud.toOwnedSlice(arena);
}

fn hudTextColor(bg: [3]f32) svg_writer.Color {
    const luma = 0.2126 * bg[0] + 0.7152 * bg[1] + 0.0722 * bg[2];
    return if (luma > 0.5) .{ .r = 20, .g = 24, .b = 32 } else .{ .r = 235, .g = 238, .b = 243 };
}

pub fn viridisColorStops() [5]svg_writer.ColorStop {
    var stops: [5]svg_writer.ColorStop = undefined;
    for (0..5) |i| {
        const t = @as(f32, @floatFromInt(i)) / 4.0;
        stops[i] = .{ .offset = t, .color = viridisColor(t) };
    }
    return stops;
}

/// `stops` must outlive the returned options.
fn svgBaseOptions(fr: *const FrameRenderer, stops: []const svg_writer.ColorStop, range: soa.ScalarRange) svg_writer.SvgOptions {
    return svgOptionsFor(fr.cfg, fr.vk.display.bg_color_rgb, stops, range);
}

/// SVG options for `cfg` on background `bg`; the colorbar follows
/// `effectiveHud(cfg).colorbar`. `stops` must outlive the returned options.
pub fn svgOptionsFor(cfg: ExportConfig, bg: [3]f32, stops: []const svg_writer.ColorStop, range: soa.ScalarRange) svg_writer.SvgOptions {
    const hud = effectiveHud(cfg);
    const w: f32 = @floatFromInt(cfg.width);
    const h: f32 = @floatFromInt(cfg.height);
    return .{
        .width = cfg.width,
        .height = cfg.height,
        .mode = cfg.svg_mode,
        .max_vector_primitives = cfg.svg_max_vector_primitives orelse svg_writer.default_max_vector_primitives,
        .background = colorFromRgb(bg),
        .colorbar = if (hud.colorbar) .{
            .x = w - 72.0,
            .y = h * 0.2,
            .width = 14.0,
            .height = h * 0.6,
            .stops = stops,
            .min_value = range.min,
            .max_value = range.max,
            .text_color = hudTextColor(bg),
        } else null,
        .hud_visibility = svgHudVisibility(hud),
    };
}

pub fn writeSvgStill(fr: *const FrameRenderer, path: []const u8) !SvgOutcome {
    const cfg = fr.cfg;
    var arena_state = std.heap.ArenaAllocator.init(fr.gpa);
    defer arena_state.deinit();

    const limit = cfg.svg_max_vector_primitives orelse svg_writer.default_max_vector_primitives;
    const plan: PrimitivePlan = switch (cfg.svg_mode) {
        .hybrid => .skip,
        .vector => .unlimited,
        .auto => .{ .budget = limit },
    };
    fr.reportStart();
    const prep = try prepareSvgFrame(fr, arena_state.allocator(), 0, plan);
    const used: svg_writer.UsedMode = if (prep.over_budget)
        .hybrid
    else
        svg_writer.resolveMode(cfg.svg_mode, prep.primitives.len, limit);

    const raster: ?[]u8 = if (used == .hybrid) try fr.renderWithoutHud(0) else null;
    defer if (raster) |r| fr.gpa.free(r);
    fr.reportHanded(1);

    const stops = viridisColorStops();
    const empty: []const svg_writer.Primitive = &.{};
    var opts = svgBaseOptions(fr, &stops, prep.scalar_range);
    // Make the writer agree with the decision made here (it re-resolves the mode).
    opts.mode = if (used == .hybrid) .hybrid else cfg.svg_mode;
    var res = try svg_writer.encodeSvgAlloc(fr.gpa, .{
        .primitives = if (used == .vector) prep.primitives else empty,
        .raster_rgba = raster,
        .hud = prep.hud,
    }, opts);
    defer res.deinit(fr.gpa);

    writeBytesFile(fr.io, path, res.bytes) catch |err| return recordedWriteError(fr.cfg.failure, path, err);
    return .{
        .bytes = res.bytes.len,
        .used_mode = res.used_mode,
        .over_limit = vectorOverLimit(cfg.svg_mode, prep.primitives.len, limit),
    };
}

/// `SvgOverLimit` when explicit `vector` output built more than `limit`
/// primitives (FR-011); `auto` and `hybrid` never warn.
fn vectorOverLimit(mode: svg_writer.SvgMode, count: usize, limit: u32) ?SvgOverLimit {
    if (mode != .vector or count <= limit) return null;
    return .{ .count = count, .limit = limit };
}

/// Streams frames into `AnimatedSvgWriter`, which writes them to the file as
/// they are added (FR-007). In `auto` mode, once a frame would exceed the
/// remaining total primitive budget, that frame and all later ones are rendered
/// and embedded as rasters (the writer is switched to `.hybrid`, so frames over
/// budget are never projected). The colorbar range is taken from frame 0.
///
/// The file is opened before frame 0 is prepared. On a failure part way, the
/// file is closed without writing out the buffer; `exportMedia` then removes
/// it (`path` is the temporary name, 026).
pub fn writeAnimatedSvg(fr: *const FrameRenderer, path: []const u8) !SvgOutcome {
    const cfg = fr.cfg;
    const io = fr.io;
    const limit = cfg.svg_max_vector_primitives orelse svg_writer.default_max_animated_primitives;
    const initial_mode: svg_writer.UsedMode = if (cfg.svg_mode == .hybrid) .hybrid else .vector;
    const stops = viridisColorStops();

    const file = std.Io.Dir.cwd().createFile(io, path, .{ .truncate = true }) catch |err|
        return recordedWriteError(cfg.failure, path, err);
    var file_open = true;
    defer if (file_open) file.close(io);
    var write_buf: [stream_write_buf_len]u8 = undefined;
    var file_writer = file.writer(io, &write_buf);

    var first_arena = std.heap.ArenaAllocator.init(fr.gpa);
    defer first_arena.deinit();
    const first_plan: PrimitivePlan = switch (cfg.svg_mode) {
        .hybrid => .skip,
        .vector => .unlimited,
        .auto => .{ .budget = limit },
    };
    fr.reportStart();
    const first = try prepareSvgFrame(fr, first_arena.allocator(), 0, first_plan);

    var writer = svg_writer.AnimatedSvgWriter.initToWriter(fr.gpa, &file_writer.interface, .{
        .base = svgBaseOptions(fr, &stops, first.scalar_range),
        .fps = cfg.fps,
        .loop_count = cfg.loop_count,
        .max_total_primitives = limit,
    }, fr.total_frames, initial_mode) catch |err| return fileWriteError(cfg.failure, path, &file_writer, err);
    defer writer.deinit();

    addAnimatedSvgFrame(fr, &writer, first, 0) catch |err| return fileWriteError(cfg.failure, path, &file_writer, err);
    fr.reportHanded(1);
    var fi: u32 = 1;
    while (fi < fr.total_frames) : (fi += 1) {
        var arena_state = std.heap.ArenaAllocator.init(fr.gpa);
        defer arena_state.deinit();
        const plan: PrimitivePlan = if (writer.used_mode == .hybrid)
            .skip
        else if (cfg.svg_mode == .vector)
            .unlimited
        else
            .{ .budget = limit -| writer.vector_total };
        const prep = try prepareSvgFrame(fr, arena_state.allocator(), fi, plan);
        addAnimatedSvgFrame(fr, &writer, prep, fi) catch |err| return fileWriteError(cfg.failure, path, &file_writer, err);
        fr.reportHanded(fi + 1);
    }

    // `bytes` of a streamed result is empty; nothing to free.
    const res = writer.finish() catch |err| return fileWriteError(cfg.failure, path, &file_writer, err);
    return .{
        .bytes = try flushCloseAndSize(io, cfg.failure, path, file, &file_writer, &file_open),
        .used_mode = res.used_mode,
        // `vector` frames are never switched to rasters, so this is every frame's count.
        .over_limit = vectorOverLimit(cfg.svg_mode, writer.vector_total, limit),
    };
}

fn addAnimatedSvgFrame(
    fr: *const FrameRenderer,
    writer: *svg_writer.AnimatedSvgWriter,
    prep: SvgPrep,
    frame_idx: u32,
) !void {
    // An unprojected frame carries no primitives, so the writer's own guard
    // would not see the overflow; switch it to raster frames explicitly.
    if (prep.over_budget) writer.used_mode = .hybrid;
    const need_raster = writer.used_mode == .hybrid;
    const raster: ?[]u8 = if (need_raster) try fr.renderWithoutHud(frame_idx) else null;
    defer if (raster) |r| fr.gpa.free(r);
    try writer.addFrame(.{
        .primitives = prep.primitives,
        .raster_rgba = raster,
        .hud = prep.hud,
    });
}

fn applySvgPrimitivePaneAndOpacity(prims: []svg_writer.Primitive, dx: f32, dy: f32, alpha: u8) void {
    for (prims) |*prim| {
        switch (prim.*) {
            .line => |*l| {
                l.x0 += dx;
                l.y0 += dy;
                l.x1 += dx;
                l.y1 += dy;
                l.color.a = alpha;
            },
            .polygon => |*p| {
                for (p.points[0..p.count]) |*pt| {
                    pt[0] += dx;
                    pt[1] += dy;
                }
                p.fill.a = alpha;
                if (p.stroke) |*s| s.a = alpha;
            },
            .circle => |*c| {
                c.cx += dx;
                c.cy += dy;
                c.fill.a = alpha;
            },
        }
    }
}

/// Multi-layer counterpart of `prepareSvgFrame`: projects every visible layer
/// honoring unified/per-layer color scale, solid tint, opacity, 3D offset, and
/// Side-by-Side split panes.
fn prepareLayeredSvgFrame(fr: *const FrameRenderer, arena: std.mem.Allocator, frame_idx: u32, plan: PrimitivePlan) !SvgPrep {
    const cfg = fr.cfg;
    const lm = fr.layers.?;
    const total_steps = lm.globalTotalSteps();
    const st = frameState(cfg, total_steps, fr.base_cam, frame_idx, fr.total_frames);
    _ = try syncLayerSlots(fr, cfg, st);
    const display = fr.vk.display;
    const guides = svgSceneGuides(fr.vk);
    const guide_lines = guides.slice();

    const hc = fr.hudCache();
    const range = lm.effectiveLayerScalarRange(lm.active_layer_index);

    var primitives: []const svg_writer.Primitive = &.{};
    var over_budget = false;
    if (plan != .skip) {
        var remaining: ?usize = switch (plan) {
            .skip, .unlimited => null,
            .budget => |n| n,
        };
        const vis_total = lm.visibleLayerCount();
        const split_mode = lm.comparison.layout == .side_by_side and vis_total >= 2;
        const pane_grid = if (split_mode)
            layer_manager.computeComparisonPanesSplit(@floatFromInt(cfg.width), @floatFromInt(cfg.height), vis_total, lm.comparison.pane_split)
        else
            layer_manager.ComparisonPaneGrid{};

        var all: std.ArrayList(svg_writer.Primitive) = .empty;
        var vis_ord: usize = 0;
        for (lm.layers.items, 0..) |*layer, i| {
            if (!layer.visible) continue;
            defer vis_ord += 1;
            if (split_mode and vis_ord >= pane_grid.count) break;

            const c = fr.layerCache(i);
            if (c.mesh == null) continue;
            const mesh = c.displayMesh();
            const app = layer.appearance;
            const eff_range = lm.effectiveLayerScalarRange(i);
            const local_range = mesh.computeScalarRange();

            const proj_w: u32 = if (split_mode)
                @max(1, @as(u32, @intFromFloat(@round(pane_grid.panes[vis_ord].rect.w))))
            else
                cfg.width;
            const proj_h: u32 = if (split_mode)
                @max(1, @as(u32, @intFromFloat(@round(pane_grid.panes[vis_ord].rect.h))))
            else
                cfg.height;
            const dx: f32 = if (split_mode) pane_grid.panes[vis_ord].rect.x else 0.0;
            const dy: f32 = if (split_mode) pane_grid.panes[vis_ord].rect.y else 0.0;

            const aspect = @as(f32, @floatFromInt(proj_w)) / @as(f32, @floatFromInt(@max(proj_h, 1)));
            const mvp = vk_context.translateMvp(st.cam.viewProjMatrix(aspect), app.sanitizedOffset());
            const base_rgb = if (app.color_mode == .solid_tint) app.tint_rgb else display.defaultGeometryColor();
            const color_by_scalar = (app.color_mode == .scalar_colormap) and (mesh.has_scalar or local_range.max > local_range.min);

            const built = try buildSvgPrimitivesAlloc(arena, mesh, mvp, proj_w, proj_h, .{
                .representation = fr.vk.slotRepresentation(i),
                .scalar_range = eff_range,
                .color_by_scalar = color_by_scalar,
                .default_color = colorFromRgb(base_rgb),
                .line_width = display.line_width_px,
                .point_radius = display.point_size_px * 0.5,
            }, remaining);
            const prims = built orelse {
                over_budget = true;
                break;
            };
            const alpha_u8: u8 = @intFromFloat(@round(layer_manager.clampOpacity(app.opacity) * 255.0));
            if (dx != 0.0 or dy != 0.0 or alpha_u8 != 255) {
                applySvgPrimitivePaneAndOpacity(prims, dx, dy, alpha_u8);
            }
            try all.appendSlice(arena, prims);
            if (remaining) |r| remaining = r -| prims.len;
            // Every pane gets the guides of the same range (research.md 4).
            if (split_mode and guide_lines.len > 0) {
                if (!reserveGuideBudget(&remaining, guide_lines.len)) {
                    over_budget = true;
                    break;
                }
                const pane_vp = st.cam.viewProjMatrix(aspect);
                try appendSvgGuidePrimitives(arena, &all, guide_lines, pane_vp, proj_w, proj_h, .{ .dx = dx, .dy = dy });
            }
        }
        if (!split_mode and !over_budget and guide_lines.len > 0) {
            if (reserveGuideBudget(&remaining, guide_lines.len)) {
                const aspect = @as(f32, @floatFromInt(cfg.width)) / @as(f32, @floatFromInt(@max(cfg.height, 1)));
                try appendSvgGuidePrimitives(arena, &all, guide_lines, st.cam.viewProjMatrix(aspect), cfg.width, cfg.height, null);
            } else {
                over_budget = true;
            }
        }
        if (!over_budget) primitives = all.items;
    }

    return .{
        .primitives = primitives,
        .over_budget = over_budget,
        .hud = try svgInfoHudAlloc(
            arena,
            cfg,
            display.bg_color_rgb,
            if (hc) |c| c.label else "",
            st.step_idx,
            total_steps,
            if (hc) |c| c.step_time else 0.0,
            if (hc) |c| c.step_time_float32 else false,
            if (hc) |c| c.step_time_missing else false,
        ),
        .scalar_range = range,
    };
}
