//! Pure vector UI icon geometry builders (`FR-003`).
//!
//! Icons are authored on a 24x24 design grid (origin top-left, +y down) and
//! emitted as `UiVertex` triangle lists for `shaders/ui.vert` / `ui.frag`,
//! so no font glyph or text substitute is needed for symbols:
//! - Strokes (mitered polylines) and filled polygons use the solid mode
//!   (`solid_params`, currently `params.w == 3.0`).
//! - Discs, dots, and rounded bars use the rounded-rect SDF mode
//!   (`params.w == 0.0`, `params.xyz = (half_w, half_h, radius)`), which is
//!   anti-aliased by the existing shader.
//!
//! Stroke vertices carry `uv.y = 0` on the left edge and `uv.y = 1` on the
//! right edge (same convention as `StudioOverlay.emitOrientedLine`) so an
//! anti-aliased stroke mode can be adopted by changing `solid_params` only.

const std = @import("std");
const ui_vertex = @import("render").ui_vertex;

const UiVertex = ui_vertex.UiVertex;
const Vec2 = [2]f32;

/// Side length of the icon design grid.
pub const design_grid: f32 = 24.0;
/// Default stroke width in design units (2px at 24px icon size).
pub const default_stroke_units: f32 = 2.0;
/// Vertex `params` for solid strokes and fills. Single place to switch to an
/// anti-aliased primitive mode once `shaders/ui.frag` provides one (T009).
pub const solid_params = [4]f32{ 0.0, 0.0, 0.0, 3.0 };
/// `params.w` of the rounded-rect SDF mode used for discs and bars.
pub const sdf_mode: f32 = 0.0;

const max_poly_points = 40;
const moon_arc_segments = 16;
const eye_arc_segments = 12;
const eye_lens_points = 2 * eye_arc_segments;
const miter_limit_cos: f32 = 0.5;
const min_stroke_px: f32 = 1.0;
const sqrt2: f32 = 1.41421356;
const ring_segments = 24;
const help_hook_segments = 9;

/// Available vector icons.
pub const Icon = enum {
    folder,
    folder_open,
    folder_download,
    export_file,
    close,
    sun,
    moon,
    surface_mode,
    wireframe_mode,
    points_mode,
    play,
    pause,
    step_forward,
    step_backward,
    check,
    layers,
    eye,
    eye_off,
    sort_desc,
    sort_asc,
    // `011-ui-redesign` shell icons, listed in `shell_icons` (not in
    // `all_icons`). The export mark is `export_file`.
    gear,
    help_circle,
    disclosure_closed,
    disclosure_open,
    fullscreen,
    view_fit_all,
    view_front,
    view_top,
    view_side,
    view_iso,
};

/// Every icon, for iteration in UIs and tests.
pub const all_icons = [_]Icon{
    .folder,
    .folder_open,
    .folder_download,
    .export_file,
    .close,
    .sun,
    .moon,
    .surface_mode,
    .wireframe_mode,
    .points_mode,
    .play,
    .pause,
    .step_forward,
    .step_backward,
    .check,
    .layers,
    .eye,
    .eye_off,
    .sort_desc,
    .sort_asc,
};

/// Icons added by `011-ui-redesign` for the menu bar, toolbar and panels:
/// settings (gear), help (circled ?), section open / closed triangles,
/// full screen, and the five toolbar view buttons shown icon-only below a
/// logical width of 800 (`contracts/screen-layout.md` 2.3): fit all, front,
/// top, side and isometric.
pub const shell_icons = [_]Icon{
    .gear,
    .help_circle,
    .disclosure_closed,
    .disclosure_open,
    .fullscreen,
    .view_fit_all,
    .view_front,
    .view_top,
    .view_side,
    .view_iso,
};

/// Square pixel-space destination box for one icon.
pub const IconBox = struct {
    x: f32,
    y: f32,
    size: f32,

    /// Box of side `size` centered on `(cx, cy)`.
    pub fn centered(cx: f32, cy: f32, size: f32) IconBox {
        return .{ .x = cx - size * 0.5, .y = cy - size * 0.5, .size = size };
    }
};

/// Icon appearance. Use `design_tokens.resolveStyle(...).content` for `color`.
pub const IconStyle = struct {
    color: [4]f32,
    /// Multiplier for every stroke width (1.0 = 2px at 24px).
    stroke_scale: f32 = 1.0,
};

/// Appends the triangles of `icon` fitted into `box` to `out`.
/// Nothing is emitted when `box.size` is not positive.
pub fn emitIcon(
    gpa: std.mem.Allocator,
    out: *std.ArrayList(UiVertex),
    icon: Icon,
    box: IconBox,
    style: IconStyle,
) !void {
    if (!(box.size > 0.0)) return;
    var pen = Pen{
        .gpa = gpa,
        .out = out,
        .ox = box.x,
        .oy = box.y,
        .scale = box.size / design_grid,
        .color = style.color,
        .stroke_scale = style.stroke_scale,
    };
    const w = default_stroke_units;

    switch (icon) {
        .folder => {
            try pen.polyline(&.{ .{ 3.0, 6.0 }, .{ 9.5, 6.0 }, .{ 11.5, 8.0 }, .{ 21.0, 8.0 }, .{ 21.0, 18.0 }, .{ 3.0, 18.0 } }, true, w);
        },
        .folder_open => {
            try pen.polyline(&.{ .{ 19.0, 10.5 }, .{ 19.0, 8.0 }, .{ 11.5, 8.0 }, .{ 9.5, 6.0 }, .{ 3.0, 6.0 }, .{ 3.0, 18.0 } }, false, w);
            try pen.polyline(&.{ .{ 3.0, 18.0 }, .{ 6.5, 10.5 }, .{ 22.0, 10.5 }, .{ 18.5, 18.0 } }, true, w);
        },
        .folder_download => {
            try pen.polyline(&.{ .{ 3.0, 6.0 }, .{ 9.5, 6.0 }, .{ 11.5, 8.0 }, .{ 21.0, 8.0 }, .{ 21.0, 18.0 }, .{ 3.0, 18.0 } }, true, w);
            try pen.polyline(&.{ .{ 12.0, 10.5 }, .{ 12.0, 14.5 } }, false, w * 0.75);
            try pen.polyline(&.{ .{ 9.75, 13.0 }, .{ 12.0, 15.25 }, .{ 14.25, 13.0 } }, false, w * 0.75);
        },
        .export_file => {
            try pen.polyline(&.{ .{ 4.0, 14.0 }, .{ 4.0, 20.0 }, .{ 20.0, 20.0 }, .{ 20.0, 14.0 } }, false, w);
            try pen.polyline(&.{ .{ 12.0, 16.0 }, .{ 12.0, 6.5 } }, false, w);
            try pen.polyline(&.{ .{ 7.5, 9.0 }, .{ 12.0, 4.5 }, .{ 16.5, 9.0 } }, false, w);
        },
        .close => try pen.cross(.{ 12.0, 12.0 }, 6.0, w),
        .sun => {
            try pen.disc(.{ 12.0, 12.0 }, 4.0);
            for (0..8) |i| {
                const angle = @as(f32, @floatFromInt(i)) * (std.math.pi / 4.0);
                const d = Vec2{ @cos(angle), @sin(angle) };
                try pen.polyline(&.{
                    .{ 12.0 + d[0] * 7.0, 12.0 + d[1] * 7.0 },
                    .{ 12.0 + d[0] * 9.0, 12.0 + d[1] * 9.0 },
                }, false, w);
            }
        },
        .moon => try pen.crescent(.{ 12.0, 12.0 }, 8.0, .{ 16.5, 7.5 }, 6.5),
        .surface_mode => {
            try pen.fillConvex(&.{ .{ 4.0, 17.0 }, .{ 9.0, 7.0 }, .{ 20.0, 7.0 }, .{ 15.0, 17.0 } });
        },
        .wireframe_mode => {
            const thin = w * 0.75;
            try pen.polyline(&.{ .{ 4.0, 17.0 }, .{ 9.0, 7.0 }, .{ 20.0, 7.0 }, .{ 15.0, 17.0 } }, true, thin);
            try pen.polyline(&.{ .{ 6.5, 12.0 }, .{ 17.5, 12.0 } }, false, thin);
            try pen.polyline(&.{ .{ 9.0, 7.0 }, .{ 15.0, 17.0 } }, false, thin);
        },
        .points_mode => {
            // 3x3 lattice on the same parallelogram as surface / wireframe.
            const a = Vec2{ 4.0, 17.0 };
            const ab = Vec2{ 11.0, 0.0 };
            const ad = Vec2{ 5.0, -10.0 };
            for (0..3) |iu| {
                for (0..3) |iv| {
                    const u = @as(f32, @floatFromInt(iu)) * 0.5;
                    const v = @as(f32, @floatFromInt(iv)) * 0.5;
                    try pen.disc(.{ a[0] + u * ab[0] + v * ad[0], a[1] + u * ab[1] + v * ad[1] }, 1.75);
                }
            }
        },
        .play => try pen.fillConvex(&.{ .{ 8.0, 5.0 }, .{ 19.0, 12.0 }, .{ 8.0, 19.0 } }),
        .pause => {
            try pen.roundedBar(6.5, 5.0, 4.0, 14.0, 1.0);
            try pen.roundedBar(13.5, 5.0, 4.0, 14.0, 1.0);
        },
        .step_forward => {
            try pen.fillConvex(&.{ .{ 5.5, 6.0 }, .{ 15.0, 12.0 }, .{ 5.5, 18.0 } });
            try pen.roundedBar(16.0, 6.0, 2.5, 12.0, 1.0);
        },
        .step_backward => {
            try pen.fillConvex(&.{ .{ 18.5, 6.0 }, .{ 18.5, 18.0 }, .{ 9.0, 12.0 } });
            try pen.roundedBar(5.5, 6.0, 2.5, 12.0, 1.0);
        },
        .check => {
            try pen.polyline(&.{ .{ 5.0, 12.5 }, .{ 10.0, 17.5 }, .{ 19.0, 7.0 } }, false, w);
        },
        .layers => {
            // Top sheet as a diamond, two lower sheets as chevrons.
            try pen.polyline(&.{ .{ 12.0, 3.0 }, .{ 21.0, 8.0 }, .{ 12.0, 13.0 }, .{ 3.0, 8.0 } }, true, w);
            try pen.polyline(&.{ .{ 3.0, 12.0 }, .{ 12.0, 17.0 }, .{ 21.0, 12.0 } }, false, w);
            try pen.polyline(&.{ .{ 3.0, 16.0 }, .{ 12.0, 21.0 }, .{ 21.0, 16.0 } }, false, w);
        },
        .eye => {
            const lens = eyeLens();
            try pen.polyline(&lens, true, w);
            try pen.disc(.{ 12.0, 12.0 }, 3.0);
        },
        .eye_off => {
            const lens = eyeLens();
            try pen.polyline(&lens, true, w);
            try pen.disc(.{ 12.0, 12.0 }, 3.0);
            try pen.polyline(&.{ .{ 4.0, 4.0 }, .{ 20.0, 20.0 } }, false, w);
        },
        .sort_desc => {
            // Down arrow with bars getting shorter (largest / newest first).
            try pen.polyline(&.{ .{ 7.0, 4.5 }, .{ 7.0, 18.5 } }, false, w);
            try pen.polyline(&.{ .{ 3.5, 15.0 }, .{ 7.0, 18.5 }, .{ 10.5, 15.0 } }, false, w);
            try pen.polyline(&.{ .{ 13.0, 6.0 }, .{ 21.0, 6.0 } }, false, w);
            try pen.polyline(&.{ .{ 13.0, 12.0 }, .{ 18.5, 12.0 } }, false, w);
            try pen.polyline(&.{ .{ 13.0, 18.0 }, .{ 16.0, 18.0 } }, false, w);
        },
        .sort_asc => {
            // Up arrow with bars getting longer (smallest / A first).
            try pen.polyline(&.{ .{ 7.0, 19.5 }, .{ 7.0, 5.5 } }, false, w);
            try pen.polyline(&.{ .{ 3.5, 9.0 }, .{ 7.0, 5.5 }, .{ 10.5, 9.0 } }, false, w);
            try pen.polyline(&.{ .{ 13.0, 6.0 }, .{ 16.0, 6.0 } }, false, w);
            try pen.polyline(&.{ .{ 13.0, 12.0 }, .{ 18.5, 12.0 } }, false, w);
            try pen.polyline(&.{ .{ 13.0, 18.0 }, .{ 21.0, 18.0 } }, false, w);
        },
        .gear => {
            // Eight teeth on one closed outline, and the hub ring.
            const teeth = 8;
            var outline: [teeth * 4]Vec2 = undefined;
            for (0..teeth) |i| {
                const mid = @as(f32, @floatFromInt(i)) * (2.0 * std.math.pi / @as(f32, teeth));
                const angles = [4]f32{ mid - 0.38, mid - 0.2, mid + 0.2, mid + 0.38 };
                const radii = [4]f32{ 6.5, 9.0, 9.0, 6.5 };
                for (angles, radii, 0..) |a, r, k| {
                    outline[i * 4 + k] = .{ 12.0 + r * @cos(a), 12.0 + r * @sin(a) };
                }
            }
            try pen.polyline(&outline, true, w * 0.75);
            try pen.polyline(&circlePoints(.{ 12.0, 12.0 }, 3.0), true, w * 0.75);
        },
        .help_circle => {
            try pen.polyline(&circlePoints(.{ 12.0, 12.0 }, 9.0), true, w * 0.75);
            // Hook of "?": from the left of a small arc over the top, then down.
            var hook: [help_hook_segments + 2]Vec2 = undefined;
            for (0..help_hook_segments) |i| {
                const t = @as(f32, @floatFromInt(i)) / @as(f32, help_hook_segments - 1);
                const a = std.math.pi + t * (std.math.pi * 1.35);
                hook[i] = .{ 12.0 + 2.75 * @cos(a), 9.75 + 2.75 * @sin(a) };
            }
            hook[help_hook_segments] = .{ 12.0, 13.25 };
            hook[help_hook_segments + 1] = .{ 12.0, 14.25 };
            try pen.polyline(&hook, false, w * 0.75);
            try pen.disc(.{ 12.0, 17.0 }, 1.1);
        },
        .disclosure_closed => try pen.fillConvex(&.{ .{ 9.0, 6.5 }, .{ 16.0, 12.0 }, .{ 9.0, 17.5 } }),
        .disclosure_open => try pen.fillConvex(&.{ .{ 6.5, 9.0 }, .{ 17.5, 9.0 }, .{ 12.0, 16.0 } }),
        .fullscreen => try pen.cornerBrackets(4.0, 20.0, 5.0, w),
        .view_fit_all => {
            // Thin corner hooks reaching the box edge (unlike `fullscreen`)
            // around a small filled square: the whole model framed.
            try pen.cornerBrackets(3.0, 21.0, 5.0, w * 0.75);
            try pen.roundedBar(8.0, 8.0, 8.0, 8.0, 1.0);
        },
        .view_front => {
            try pen.fillConvex(&oblique_cube.front);
            try pen.obliqueCube(w * 0.75);
        },
        .view_top => {
            try pen.fillConvex(&oblique_cube.top);
            try pen.obliqueCube(w * 0.75);
        },
        .view_side => {
            try pen.fillConvex(&oblique_cube.side);
            try pen.obliqueCube(w * 0.75);
        },
        .view_iso => {
            // Isometric cube: a regular hexagon and the three inner edges
            // meeting at the center, so three faces show (no fill).
            const thin = w * 0.75;
            var hex: [6]Vec2 = undefined;
            for (0..6) |i| {
                const a = -std.math.pi / 2.0 + @as(f32, @floatFromInt(i)) * (std.math.pi / 3.0);
                hex[i] = .{ 12.0 + 9.0 * @cos(a), 12.0 + 9.0 * @sin(a) };
            }
            try pen.polyline(&hex, true, thin);
            // hex[1] upper right, hex[3] bottom, hex[5] upper left.
            try pen.polyline(&.{ hex[5], .{ 12.0, 12.0 }, hex[1] }, false, thin);
            try pen.polyline(&.{ .{ 12.0, 12.0 }, hex[3] }, false, thin);
        },
    }
}

/// Oblique cube on the design grid for the front / top / side view icons:
/// the front square (4,8)-(16,20) and the back square shifted by (+4, -4).
/// Each view icon fills the face it looks at and strokes the same outline.
const oblique_cube = struct {
    const front = [4]Vec2{ .{ 4.0, 8.0 }, .{ 16.0, 8.0 }, .{ 16.0, 20.0 }, .{ 4.0, 20.0 } };
    const top = [4]Vec2{ .{ 4.0, 8.0 }, .{ 8.0, 4.0 }, .{ 20.0, 4.0 }, .{ 16.0, 8.0 } };
    const side = [4]Vec2{ .{ 16.0, 8.0 }, .{ 20.0, 4.0 }, .{ 20.0, 16.0 }, .{ 16.0, 20.0 } };
    /// Silhouette (closed) of the three visible faces.
    const outline = [6]Vec2{ .{ 4.0, 8.0 }, .{ 8.0, 4.0 }, .{ 20.0, 4.0 }, .{ 20.0, 16.0 }, .{ 16.0, 20.0 }, .{ 4.0, 20.0 } };
    /// Inner visible edges: front top and right edges, and the top-right edge.
    const inner = [3]Vec2{ .{ 4.0, 8.0 }, .{ 16.0, 8.0 }, .{ 16.0, 20.0 } };
    const ridge = [2]Vec2{ .{ 16.0, 8.0 }, .{ 20.0, 4.0 } };
};

/// `ring_segments` points on a circle (design units), for closed strokes.
fn circlePoints(center: Vec2, radius: f32) [ring_segments]Vec2 {
    var pts: [ring_segments]Vec2 = undefined;
    for (&pts, 0..) |*p, i| {
        const a = @as(f32, @floatFromInt(i)) * (2.0 * std.math.pi / @as(f32, ring_segments));
        p.* = .{ center[0] + radius * @cos(a), center[1] + radius * @sin(a) };
    }
    return pts;
}

/// Almond eye outline on the design grid: two circular arcs meeting at
/// `(2, 12)` and `(22, 12)`, peaking at `y = 5.5` and `y = 18.5`.
/// Points run along the upper arc left to right, then the lower arc back.
fn eyeLens() [eye_lens_points]Vec2 {
    const half_chord: f32 = 10.0;
    const sagitta: f32 = 6.5;
    const radius = (half_chord * half_chord + sagitta * sagitta) / (2.0 * sagitta);
    // Distance from the eye axis (y = 12) to each arc's circle center.
    const center_offset = radius - sagitta;
    const span = std.math.atan2(half_chord, center_offset);
    var pts: [eye_lens_points]Vec2 = undefined;
    for (0..eye_arc_segments) |i| {
        const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(eye_arc_segments));
        const s = -span + 2.0 * span * t;
        pts[i] = .{ 12.0 + radius * @sin(s), 12.0 + center_offset - radius * @cos(s) };
        pts[eye_arc_segments + i] = .{ 12.0 - radius * @sin(s), 12.0 - center_offset + radius * @cos(s) };
    }
    return pts;
}

// ---------------------------------------------------------------------------
// Geometry helpers
// ---------------------------------------------------------------------------

fn add(a: Vec2, b: Vec2) Vec2 {
    return .{ a[0] + b[0], a[1] + b[1] };
}

fn sub(a: Vec2, b: Vec2) Vec2 {
    return .{ a[0] - b[0], a[1] - b[1] };
}

fn scaled(a: Vec2, k: f32) Vec2 {
    return .{ a[0] * k, a[1] * k };
}

fn dot(a: Vec2, b: Vec2) f32 {
    return a[0] * b[0] + a[1] * b[1];
}

fn length(a: Vec2) f32 {
    return @sqrt(dot(a, a));
}

/// Unit direction from `a` to `b` (`+x` for degenerate segments).
fn direction(a: Vec2, b: Vec2) Vec2 {
    const d = sub(b, a);
    const len = length(d);
    if (len < 1e-6) return .{ 1.0, 0.0 };
    return scaled(d, 1.0 / len);
}

/// Left-hand normal (`(-dy, dx)`) of a unit direction.
fn perp(d: Vec2) Vec2 {
    return .{ -d[1], d[0] };
}

/// Offset from a joint to the left stroke edge for a mitered join.
fn miterOffset(n0: Vec2, n1: Vec2, half_w: f32) Vec2 {
    const m = add(n0, n1);
    const len = length(m);
    if (len < 1e-4) return scaled(n0, half_w);
    const unit = scaled(m, 1.0 / len);
    const cos_half = @max(dot(unit, n0), miter_limit_cos);
    return scaled(unit, half_w / cos_half);
}

fn wrapAngle(angle: f32) f32 {
    const tau: f32 = 2.0 * std.math.pi;
    var a = angle;
    while (a < 0.0) a += tau;
    while (a >= tau) a -= tau;
    return a;
}

const Arc = struct {
    start: f32,
    sweep: f32,

    fn point(self: Arc, center: Vec2, radius: f32, t: f32) Vec2 {
        const angle = self.start + self.sweep * t;
        return .{ center[0] + radius * @cos(angle), center[1] + radius * @sin(angle) };
    }
};

/// Arc on the circle at `center` from `from` to `to` that passes through
/// the direction `through_angle`.
fn arcThrough(center: Vec2, from: Vec2, to: Vec2, through_angle: f32) Arc {
    const a0 = std.math.atan2(from[1] - center[1], from[0] - center[0]);
    const a1 = std.math.atan2(to[1] - center[1], to[0] - center[0]);
    const ccw = wrapAngle(a1 - a0);
    const t = wrapAngle(through_angle - a0);
    const sweep = if (t <= ccw) ccw else ccw - 2.0 * std.math.pi;
    return .{ .start = a0, .sweep = sweep };
}

/// The two intersection points of two circles, or `null` if they do not cross.
fn circleIntersections(c1: Vec2, r1: f32, c2: Vec2, r2: f32) ?[2]Vec2 {
    const d_vec = sub(c2, c1);
    const d = length(d_vec);
    if (d < 1e-6 or d > r1 + r2 or d < @abs(r1 - r2)) return null;
    const a = (r1 * r1 - r2 * r2 + d * d) / (2.0 * d);
    const h = @sqrt(@max(r1 * r1 - a * a, 0.0));
    const unit = scaled(d_vec, 1.0 / d);
    const mid = add(c1, scaled(unit, a));
    const n = perp(unit);
    return .{ add(mid, scaled(n, h)), sub(mid, scaled(n, h)) };
}

/// Emits design-grid shapes as `UiVertex` triangles into the caller's list.
const Pen = struct {
    gpa: std.mem.Allocator,
    out: *std.ArrayList(UiVertex),
    ox: f32,
    oy: f32,
    scale: f32,
    color: [4]f32,
    stroke_scale: f32,

    fn map(self: *const Pen, p: Vec2) Vec2 {
        return .{ self.ox + p[0] * self.scale, self.oy + p[1] * self.scale };
    }

    fn strokePx(self: *const Pen, width_units: f32) f32 {
        return @max(min_stroke_px, width_units * self.stroke_scale * self.scale);
    }

    fn vertex(self: *const Pen, p: Vec2, uv: Vec2) UiVertex {
        return .{ .pos_px = p, .uv = uv, .color = self.color, .params = solid_params };
    }

    /// Solid triangle from pixel-space points.
    fn triPx(self: *Pen, a: Vec2, b: Vec2, c: Vec2) !void {
        const uv = Vec2{ 0.5, 0.5 };
        try self.out.appendSlice(self.gpa, &.{ self.vertex(a, uv), self.vertex(b, uv), self.vertex(c, uv) });
    }

    /// Filled convex polygon (design units), fan-triangulated from `pts[0]`.
    fn fillConvex(self: *Pen, pts: []const Vec2) !void {
        std.debug.assert(pts.len >= 3);
        const p0 = self.map(pts[0]);
        for (1..pts.len - 1) |i| {
            try self.triPx(p0, self.map(pts[i]), self.map(pts[i + 1]));
        }
    }

    /// Filled polygon that is star-shaped around `center` (design units).
    fn fillStar(self: *Pen, center: Vec2, ring: []const Vec2) !void {
        std.debug.assert(ring.len >= 3);
        const c = self.map(center);
        for (0..ring.len) |i| {
            const j = if (i + 1 == ring.len) 0 else i + 1;
            try self.triPx(c, self.map(ring[i]), self.map(ring[j]));
        }
    }

    /// Mitered polyline stroke (design units) with square caps on open ends.
    /// Consecutive segments of one polyline share joint vertices, so they do
    /// not double-blend at joints. Separate primitives of one icon (e.g. an
    /// arrow shaft and its head) may still overlap.
    fn polyline(self: *Pen, pts: []const Vec2, closed: bool, width_units: f32) !void {
        std.debug.assert(pts.len >= 2 and pts.len <= max_poly_points);
        const n = pts.len;
        const half_w = self.strokePx(width_units) * 0.5;

        var px: [max_poly_points]Vec2 = undefined;
        for (pts, 0..) |p, i| px[i] = self.map(p);

        var left: [max_poly_points]Vec2 = undefined;
        var right: [max_poly_points]Vec2 = undefined;
        for (0..n) |i| {
            const prev_i = if (i == 0) n - 1 else i - 1;
            const next_i = if (i + 1 == n) 0 else i + 1;
            const has_prev = closed or i > 0;
            const has_next = closed or i + 1 < n;

            var joint = px[i];
            var offset: Vec2 = undefined;
            if (has_prev and has_next) {
                const n0 = perp(direction(px[prev_i], px[i]));
                const n1 = perp(direction(px[i], px[next_i]));
                offset = miterOffset(n0, n1, half_w);
            } else if (has_next) {
                const d = direction(px[i], px[next_i]);
                offset = scaled(perp(d), half_w);
                joint = sub(joint, scaled(d, half_w));
            } else {
                const d = direction(px[prev_i], px[i]);
                offset = scaled(perp(d), half_w);
                joint = add(joint, scaled(d, half_w));
            }
            left[i] = add(joint, offset);
            right[i] = sub(joint, offset);
        }

        const seg_count = if (closed) n else n - 1;
        for (0..seg_count) |i| {
            const j = if (i + 1 == n) 0 else i + 1;
            const l0 = self.vertex(left[i], .{ 0.0, 0.0 });
            const l1 = self.vertex(left[j], .{ 1.0, 0.0 });
            const r1 = self.vertex(right[j], .{ 1.0, 1.0 });
            const r0 = self.vertex(right[i], .{ 0.0, 1.0 });
            try self.out.appendSlice(self.gpa, &.{ l0, l1, r1, l0, r1, r0 });
        }
    }

    /// Rounded-rect SDF quad (pixel space), anti-aliased by `ui.frag` mode 0.
    fn sdfQuadPx(self: *Pen, x0: f32, y0: f32, x1: f32, y1: f32, radius_px: f32) !void {
        const params = [4]f32{ (x1 - x0) * 0.5, (y1 - y0) * 0.5, radius_px, sdf_mode };
        const tl = UiVertex{ .pos_px = .{ x0, y0 }, .uv = .{ -1.0, -1.0 }, .color = self.color, .params = params };
        const tr = UiVertex{ .pos_px = .{ x1, y0 }, .uv = .{ 1.0, -1.0 }, .color = self.color, .params = params };
        const br = UiVertex{ .pos_px = .{ x1, y1 }, .uv = .{ 1.0, 1.0 }, .color = self.color, .params = params };
        const bl = UiVertex{ .pos_px = .{ x0, y1 }, .uv = .{ -1.0, 1.0 }, .color = self.color, .params = params };
        try self.out.appendSlice(self.gpa, &.{ tl, tr, br, tl, br, bl });
    }

    /// Filled anti-aliased disc (design units).
    fn disc(self: *Pen, center: Vec2, radius: f32) !void {
        const c = self.map(center);
        const r = radius * self.scale;
        try self.sdfQuadPx(c[0] - r, c[1] - r, c[0] + r, c[1] + r, r);
    }

    /// Filled anti-aliased rounded bar (design units, top-left + size).
    fn roundedBar(self: *Pen, x: f32, y: f32, w: f32, h: f32, radius: f32) !void {
        const p0 = self.map(.{ x, y });
        const p1 = self.map(.{ x + w, y + h });
        try self.sdfQuadPx(p0[0], p0[1], p1[0], p1[1], radius * self.scale);
    }

    /// Filled diagonal cross `×` as one 12-vertex star polygon, so the arms
    /// do not overlap (no double blending at the center).
    fn cross(self: *Pen, center: Vec2, arm: f32, width_units: f32) !void {
        // Half width in design units, consistent with the px clamp of strokes.
        const half_w = self.strokePx(width_units) * 0.5 / self.scale;
        var ring: [12]Vec2 = undefined;
        for (0..4) |k| {
            const theta = std.math.pi / 4.0 + @as(f32, @floatFromInt(k)) * (std.math.pi / 2.0);
            const d = Vec2{ @cos(theta), @sin(theta) };
            const nrm = perp(d);
            const inner_dir = Vec2{ @cos(theta - std.math.pi / 4.0), @sin(theta - std.math.pi / 4.0) };
            const tip = add(center, scaled(d, arm * sqrt2));
            ring[k * 3 + 0] = add(center, scaled(inner_dir, half_w * sqrt2));
            ring[k * 3 + 1] = sub(tip, scaled(nrm, half_w));
            ring[k * 3 + 2] = add(tip, scaled(nrm, half_w));
        }
        try self.fillStar(center, &ring);
    }

    /// Line drawing of `oblique_cube` (visible edges only).
    fn obliqueCube(self: *Pen, width_units: f32) !void {
        try self.polyline(&oblique_cube.outline, true, width_units);
        try self.polyline(&oblique_cube.inner, false, width_units);
        try self.polyline(&oblique_cube.ridge, false, width_units);
    }

    /// Hooks at the four corners of the square `lo..hi` with arms `arm` long,
    /// top-left, top-right, bottom-right, bottom-left (`fullscreen`, `view_fit_all`).
    fn cornerBrackets(self: *Pen, lo: f32, hi: f32, arm: f32, width_units: f32) !void {
        try self.polyline(&.{ .{ lo, lo + arm }, .{ lo, lo }, .{ lo + arm, lo } }, false, width_units);
        try self.polyline(&.{ .{ hi - arm, lo }, .{ hi, lo }, .{ hi, lo + arm } }, false, width_units);
        try self.polyline(&.{ .{ hi, hi - arm }, .{ hi, hi }, .{ hi - arm, hi } }, false, width_units);
        try self.polyline(&.{ .{ lo + arm, hi }, .{ lo, hi }, .{ lo, hi - arm } }, false, width_units);
    }

    /// Crescent: area of circle (c1, r1) outside circle (c2, r2), emitted as
    /// a quad strip between the outer and inner arcs.
    fn crescent(self: *Pen, c1: Vec2, r1: f32, c2: Vec2, r2: f32) !void {
        const hits = circleIntersections(c1, r1, c2, r2) orelse return;
        // Both arcs pass through the side facing away from c2.
        const away = std.math.atan2(c1[1] - c2[1], c1[0] - c2[0]);
        const outer = arcThrough(c1, hits[0], hits[1], away);
        const inner = arcThrough(c2, hits[0], hits[1], away);
        var prev_o = self.map(outer.point(c1, r1, 0.0));
        var prev_i = self.map(inner.point(c2, r2, 0.0));
        for (1..moon_arc_segments + 1) |s| {
            const t = @as(f32, @floatFromInt(s)) / @as(f32, @floatFromInt(moon_arc_segments));
            const o = self.map(outer.point(c1, r1, t));
            const i_pt = self.map(inner.point(c2, r2, t));
            try self.triPx(prev_o, o, i_pt);
            try self.triPx(prev_o, i_pt, prev_i);
            prev_o = o;
            prev_i = i_pt;
        }
    }
};

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

const test_color = [4]f32{ 0.9, 0.8, 0.7, 0.6 };

const Bounds = struct {
    min: Vec2,
    max: Vec2,
};

fn boundsOf(verts: []const UiVertex) Bounds {
    var b = Bounds{ .min = .{ std.math.inf(f32), std.math.inf(f32) }, .max = .{ -std.math.inf(f32), -std.math.inf(f32) } };
    for (verts) |v| {
        b.min[0] = @min(b.min[0], v.pos_px[0]);
        b.min[1] = @min(b.min[1], v.pos_px[1]);
        b.max[0] = @max(b.max[0], v.pos_px[0]);
        b.max[1] = @max(b.max[1], v.pos_px[1]);
    }
    return b;
}

test "emitIcon produces finite in-box triangles for every icon" {
    const gpa = std.testing.allocator;
    var verts: std.ArrayList(UiVertex) = .empty;
    defer verts.deinit(gpa);

    const box = IconBox{ .x = 100.0, .y = 50.0, .size = 24.0 };
    // Miter joints extend at most one stroke width beyond the design shape.
    const margin = default_stroke_units * (box.size / design_grid);
    for (all_icons) |icon| {
        verts.clearRetainingCapacity();
        try emitIcon(gpa, &verts, icon, box, .{ .color = test_color });
        try std.testing.expect(verts.items.len > 0);
        try std.testing.expectEqual(@as(usize, 0), verts.items.len % 3);
        for (verts.items) |v| {
            try std.testing.expect(std.math.isFinite(v.pos_px[0]) and std.math.isFinite(v.pos_px[1]));
            try std.testing.expect(v.pos_px[0] >= box.x - margin and v.pos_px[0] <= box.x + box.size + margin);
            try std.testing.expect(v.pos_px[1] >= box.y - margin and v.pos_px[1] <= box.y + box.size + margin);
            try std.testing.expectEqual(test_color, v.color);
            const mode = v.params[3];
            try std.testing.expect(mode == solid_params[3] or mode == sdf_mode);
        }
    }
}

test "emitIcon appends without clearing and skips empty boxes" {
    const gpa = std.testing.allocator;
    var verts: std.ArrayList(UiVertex) = .empty;
    defer verts.deinit(gpa);

    try emitIcon(gpa, &verts, .close, .{ .x = 0.0, .y = 0.0, .size = 0.0 }, .{ .color = test_color });
    try emitIcon(gpa, &verts, .close, .{ .x = 0.0, .y = 0.0, .size = -8.0 }, .{ .color = test_color });
    try std.testing.expectEqual(@as(usize, 0), verts.items.len);

    try emitIcon(gpa, &verts, .play, .{ .x = 0.0, .y = 0.0, .size = 24.0 }, .{ .color = test_color });
    const after_play = verts.items.len;
    try std.testing.expectEqual(@as(usize, 3), after_play);
    try emitIcon(gpa, &verts, .pause, .{ .x = 0.0, .y = 0.0, .size = 24.0 }, .{ .color = test_color });
    try std.testing.expectEqual(after_play + 12, verts.items.len);
}

test "emitIcon scales linearly with the box size" {
    const gpa = std.testing.allocator;
    var small: std.ArrayList(UiVertex) = .empty;
    defer small.deinit(gpa);
    var large: std.ArrayList(UiVertex) = .empty;
    defer large.deinit(gpa);

    try emitIcon(gpa, &small, .play, .{ .x = 0.0, .y = 0.0, .size = 24.0 }, .{ .color = test_color });
    try emitIcon(gpa, &large, .play, .{ .x = 0.0, .y = 0.0, .size = 48.0 }, .{ .color = test_color });
    try std.testing.expectEqual(small.items.len, large.items.len);
    for (small.items, large.items) |s, l| {
        try std.testing.expectApproxEqAbs(s.pos_px[0] * 2.0, l.pos_px[0], 1e-4);
        try std.testing.expectApproxEqAbs(s.pos_px[1] * 2.0, l.pos_px[1], 1e-4);
    }
}

test "close icon is centered, symmetric, and widens with stroke_scale" {
    const gpa = std.testing.allocator;
    var verts: std.ArrayList(UiVertex) = .empty;
    defer verts.deinit(gpa);

    const box = IconBox.centered(200.0, 120.0, 24.0);
    try std.testing.expectApproxEqAbs(@as(f32, 188.0), box.x, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 108.0), box.y, 1e-6);

    try emitIcon(gpa, &verts, .close, box, .{ .color = test_color });
    // 12-vertex star fan -> 12 triangles.
    try std.testing.expectEqual(@as(usize, 36), verts.items.len);
    const thin = boundsOf(verts.items);
    try std.testing.expectApproxEqAbs(@as(f32, 200.0), (thin.min[0] + thin.max[0]) * 0.5, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 120.0), (thin.min[1] + thin.max[1]) * 0.5, 1e-3);
    try std.testing.expectApproxEqAbs(thin.max[0] - thin.min[0], thin.max[1] - thin.min[1], 1e-3);

    verts.clearRetainingCapacity();
    try emitIcon(gpa, &verts, .close, box, .{ .color = test_color, .stroke_scale = 2.0 });
    const thick = boundsOf(verts.items);
    try std.testing.expect(thick.max[0] - thick.min[0] > thin.max[0] - thin.min[0]);
}

test "polyline emits one quad per segment with shared mitered joints" {
    const gpa = std.testing.allocator;
    var verts: std.ArrayList(UiVertex) = .empty;
    defer verts.deinit(gpa);

    var pen = Pen{
        .gpa = gpa,
        .out = &verts,
        .ox = 0.0,
        .oy = 0.0,
        .scale = 1.0,
        .color = test_color,
        .stroke_scale = 1.0,
    };
    try pen.polyline(&.{ .{ 0.0, 0.0 }, .{ 10.0, 0.0 }, .{ 10.0, 10.0 }, .{ 0.0, 10.0 } }, true, 2.0);
    try std.testing.expectEqual(@as(usize, 4 * 6), verts.items.len);
    // Square outline of width 2 centered on the path spans [-1, 11].
    const b = boundsOf(verts.items);
    try std.testing.expectApproxEqAbs(@as(f32, -1.0), b.min[0], 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 11.0), b.max[0], 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, -1.0), b.min[1], 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 11.0), b.max[1], 1e-4);
    // Joint shared by segment 0 (end) and segment 1 (start).
    try std.testing.expectEqual(verts.items[1].pos_px, verts.items[6].pos_px);

    verts.clearRetainingCapacity();
    try pen.polyline(&.{ .{ 0.0, 0.0 }, .{ 10.0, 0.0 } }, false, 2.0);
    try std.testing.expectEqual(@as(usize, 6), verts.items.len);
    // Square caps extend half the width past both ends.
    const cap = boundsOf(verts.items);
    try std.testing.expectApproxEqAbs(@as(f32, -1.0), cap.min[0], 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 11.0), cap.max[0], 1e-4);
    try std.testing.expectEqual(solid_params, verts.items[0].params);
}

test "circleIntersections and crescent geometry" {
    try std.testing.expect(circleIntersections(.{ 0.0, 0.0 }, 1.0, .{ 5.0, 0.0 }, 1.0) == null);
    try std.testing.expect(circleIntersections(.{ 0.0, 0.0 }, 5.0, .{ 0.5, 0.0 }, 1.0) == null);

    const hits = circleIntersections(.{ 0.0, 0.0 }, 5.0, .{ 8.0, 0.0 }, 5.0).?;
    try std.testing.expectApproxEqAbs(@as(f32, 4.0), hits[0][0], 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 4.0), hits[1][0], 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 3.0), @abs(hits[0][1]), 1e-4);
    try std.testing.expectApproxEqAbs(-hits[0][1], hits[1][1], 1e-4);

    const gpa = std.testing.allocator;
    var verts: std.ArrayList(UiVertex) = .empty;
    defer verts.deinit(gpa);
    try emitIcon(gpa, &verts, .moon, .{ .x = 0.0, .y = 0.0, .size = 24.0 }, .{ .color = test_color });
    try std.testing.expectEqual(@as(usize, moon_arc_segments * 6), verts.items.len);
    // Outer arc runs through the lower-left, away from the cut-out circle.
    const b = boundsOf(verts.items);
    try std.testing.expectApproxEqAbs(@as(f32, 4.0), b.min[0], 0.2);
    try std.testing.expectApproxEqAbs(@as(f32, 20.0), b.max[1], 0.2);
    // Every vertex lies on or inside the outer circle and on or outside the inner one.
    for (verts.items) |v| {
        const d1 = length(sub(v.pos_px, .{ 12.0, 12.0 }));
        const d2 = length(sub(v.pos_px, .{ 16.5, 7.5 }));
        try std.testing.expect(d1 <= 8.0 + 1e-3);
        try std.testing.expect(d2 >= 6.5 - 1e-3);
    }
}

test "emitIcon accepts the studio overlay vertex list" {
    // Guards the integration contract: icons share `StudioOverlay`'s vertex type.
    try std.testing.expectEqual(@as(usize, 48), @sizeOf(UiVertex));
    try std.testing.expectEqual(@as(usize, 20), all_icons.len);
}

test "eye icons are centered and eye_off adds one slash quad" {
    const gpa = std.testing.allocator;
    var verts: std.ArrayList(UiVertex) = .empty;
    defer verts.deinit(gpa);

    const box = IconBox{ .x = 0.0, .y = 0.0, .size = 24.0 };
    try emitIcon(gpa, &verts, .eye, box, .{ .color = test_color });
    // Closed lens: one quad per point, plus the pupil SDF quad.
    try std.testing.expectEqual(@as(usize, eye_lens_points * 6 + 6), verts.items.len);
    const b = boundsOf(verts.items);
    try std.testing.expectApproxEqAbs(@as(f32, 12.0), (b.min[0] + b.max[0]) * 0.5, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 12.0), (b.min[1] + b.max[1]) * 0.5, 1e-3);

    const eye_len = verts.items.len;
    verts.clearRetainingCapacity();
    try emitIcon(gpa, &verts, .eye_off, box, .{ .color = test_color });
    try std.testing.expectEqual(eye_len + 6, verts.items.len);

    const lens = eyeLens();
    try std.testing.expectApproxEqAbs(@as(f32, 2.0), lens[0][0], 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 12.0), lens[0][1], 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 22.0), lens[eye_arc_segments][0], 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 12.0), lens[eye_arc_segments][1], 1e-4);
}

test "T030 shell icons produce finite in-box triangles" {
    const gpa = std.testing.allocator;
    var verts: std.ArrayList(UiVertex) = .empty;
    defer verts.deinit(gpa);

    const box = IconBox{ .x = 100.0, .y = 50.0, .size = 24.0 };
    // Miter joints extend at most one stroke width beyond the design shape.
    const margin = default_stroke_units * (box.size / design_grid);
    for (shell_icons) |icon| {
        verts.clearRetainingCapacity();
        try emitIcon(gpa, &verts, icon, box, .{ .color = test_color });
        try std.testing.expect(verts.items.len > 0);
        try std.testing.expectEqual(@as(usize, 0), verts.items.len % 3);
        for (verts.items) |v| {
            try std.testing.expect(std.math.isFinite(v.pos_px[0]) and std.math.isFinite(v.pos_px[1]));
            try std.testing.expect(v.pos_px[0] >= box.x - margin and v.pos_px[0] <= box.x + box.size + margin);
            try std.testing.expect(v.pos_px[1] >= box.y - margin and v.pos_px[1] <= box.y + box.size + margin);
            try std.testing.expectEqual(test_color, v.color);
            const mode = v.params[3];
            try std.testing.expect(mode == solid_params[3] or mode == sdf_mode);
        }
    }
}

test "T030 shell icons are new, distinct from all_icons, and the export mark is export_file" {
    // 10 = the five T030 icons + the five toolbar view icons added in T092
    // (`contracts/screen-layout.md` 2.3: icon-only below a logical width of 800).
    try std.testing.expectEqual(@as(usize, 10), shell_icons.len);
    try std.testing.expectEqual(all_icons.len + shell_icons.len, std.enums.values(Icon).len);
    for (shell_icons) |icon| {
        for (all_icons) |old| try std.testing.expect(icon != old);
    }
    try std.testing.expect(std.mem.indexOfScalar(Icon, &all_icons, .export_file) != null);
}

test "T030 disclosure triangles point right when closed and down when open" {
    const gpa = std.testing.allocator;
    var verts: std.ArrayList(UiVertex) = .empty;
    defer verts.deinit(gpa);
    const box = IconBox{ .x = 0.0, .y = 0.0, .size = 24.0 };

    try emitIcon(gpa, &verts, .disclosure_closed, box, .{ .color = test_color });
    const closed = boundsOf(verts.items);
    try std.testing.expect(closed.max[1] - closed.min[1] > closed.max[0] - closed.min[0]);
    verts.clearRetainingCapacity();
    try emitIcon(gpa, &verts, .disclosure_open, box, .{ .color = test_color });
    const open = boundsOf(verts.items);
    try std.testing.expect(open.max[0] - open.min[0] > open.max[1] - open.min[1]);
}

test "T092 the five view icons differ from each other and from fullscreen" {
    const gpa = std.testing.allocator;
    const views = [_]Icon{ .view_fit_all, .view_front, .view_top, .view_side, .view_iso };
    // `fullscreen` is also four corner hooks, so fit all must not match it.
    const compared = views ++ [_]Icon{.fullscreen};
    var lists: [compared.len]std.ArrayList(UiVertex) = undefined;
    for (&lists) |*l| l.* = .empty;
    defer for (&lists) |*l| l.deinit(gpa);

    const box = IconBox{ .x = 10.0, .y = 20.0, .size = 24.0 };
    for (compared, &lists) |icon, *l| try emitIcon(gpa, l, icon, box, .{ .color = test_color });
    for (0..compared.len) |i| {
        for (i + 1..compared.len) |j| {
            const a = lists[i].items;
            const b = lists[j].items;
            var same = a.len == b.len;
            if (same) {
                for (a, b) |va, vb| {
                    if (va.pos_px[0] != vb.pos_px[0] or va.pos_px[1] != vb.pos_px[1] or va.params[3] != vb.params[3]) {
                        same = false;
                        break;
                    }
                }
            }
            try std.testing.expect(!same);
        }
    }
}
