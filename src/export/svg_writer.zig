//! Pure-Zig SVG and JavaScript-free CSS `@keyframes` Animated SVG encoder.
//!
//! - Vector mode: caller-projected 2D `<line>` / `<polygon>` / `<circle>`
//!   primitives are depth-sorted (painter's algorithm, farthest first) and
//!   written as plain SVG elements.
//! - Hybrid mode: when the primitive count exceeds the safety limit (or
//!   hybrid is forced), the caller-rendered RGBA frame is embedded as a
//!   Base64 PNG `<image>` (encoded with `png_writer.encodePngAlloc`), with the
//!   vector `<linearGradient>` colorbar and `<text>` HUD drawn on top.
//! - Animated SVG: every frame is a `<g class="p3f">` group whose
//!   `visibility` is switched by per-frame `@keyframes` with
//!   `steps(1, end)`. No `<script>` is emitted, so the file also plays inside
//!   `<img>` tags and Markdown previews.
//!
//! This module never renders: projection inputs (a column-major
//! view-projection matrix, as returned by `OrbitCamera.viewProjMatrix`, or
//! already projected screen coordinates) and raster fallbacks are supplied by
//! the caller.

const std = @import("std");
const png_writer = @import("png_writer.zig");

/// Single-image vector primitive limit (`svg_max_vector_primitives`, data-model.md).
pub const default_max_vector_primitives: u32 = 25_000;
/// Animated SVG total vector primitive limit across all frames (data-model.md).
pub const default_max_animated_primitives: u32 = 100_000;
/// Maximum vertices stored inline in a `Polygon` (triangulate larger polygons).
pub const max_polygon_points: usize = 8;

pub const SvgError = error{
    InvalidDimensions,
    InvalidBufferSize,
    CompressionFailed,
    OutOfMemory,
    /// Hybrid output was selected but the frame has no `raster_rgba`.
    RasterRequired,
    NoFrames,
    FrameCountMismatch,
    AlreadyFinished,
    /// Writing to the sink of `AnimatedSvgWriter.initToWriter` failed.
    WriteFailed,
    /// `finishAlloc` was called on a writer created with `initToWriter`, or
    /// `finish` on one created with `init`.
    StreamingEncoder,
};

pub const Color = struct {
    r: u8,
    g: u8,
    b: u8,
    a: u8 = 255,

    pub const white: Color = .{ .r = 255, .g = 255, .b = 255 };
    pub const black: Color = .{ .r = 0, .g = 0, .b = 0 };
};

/// Screen-space line in pixels (origin top-left, Y down).
/// `depth` follows Vulkan NDC: 0 = near, 1 = far; larger depth is drawn first.
pub const Line = struct {
    x0: f32,
    y0: f32,
    x1: f32,
    y1: f32,
    depth: f32 = 0.0,
    color: Color = Color.white,
    width: f32 = 1.0,
};

pub const Polygon = struct {
    points: [max_polygon_points][2]f32 = undefined,
    count: u8 = 0,
    depth: f32 = 0.0,
    fill: Color = Color.white,
    stroke: ?Color = null,
    stroke_width: f32 = 0.5,

    /// Copies up to `max_polygon_points` screen-space points.
    pub fn init(points: []const [2]f32, depth: f32, fill: Color, stroke: ?Color) Polygon {
        var poly: Polygon = .{ .depth = depth, .fill = fill, .stroke = stroke };
        const n = @min(points.len, max_polygon_points);
        for (points[0..n], 0..) |p, i| poly.points[i] = p;
        poly.count = @intCast(n);
        return poly;
    }
};

pub const Circle = struct {
    cx: f32,
    cy: f32,
    r: f32,
    depth: f32 = 0.0,
    fill: Color = Color.white,
};

pub const Primitive = union(enum) {
    line: Line,
    polygon: Polygon,
    circle: Circle,

    pub fn depth(self: Primitive) f32 {
        const d = switch (self) {
            .line => |l| l.depth,
            .polygon => |p| p.depth,
            .circle => |c| c.depth,
        };
        return if (std.math.isFinite(d)) d else 0.0;
    }
};

/// `--svg-mode <auto|vector|hybrid>` / MCP `svg_mode`.
pub const SvgMode = enum {
    auto,
    vector,
    hybrid,

    pub fn parse(text: []const u8) ?SvgMode {
        if (std.mem.eql(u8, text, "auto")) return .auto;
        if (std.mem.eql(u8, text, "vector")) return .vector;
        if (std.mem.eql(u8, text, "hybrid")) return .hybrid;
        return null;
    }
};

/// The output kind actually produced.
pub const UsedMode = enum { vector, hybrid };

/// Resolves the output kind before rendering.
/// - `auto`: vector while `primitive_count <= limit`, otherwise hybrid.
/// - `vector`: always vector (explicit user choice, no guard).
/// - `hybrid`: always hybrid.
/// Callers render a raster frame only when this returns `.hybrid`.
pub fn resolveMode(mode: SvgMode, primitive_count: usize, limit: u32) UsedMode {
    return switch (mode) {
        .vector => .vector,
        .hybrid => .hybrid,
        .auto => if (primitive_count <= limit) .vector else .hybrid,
    };
}

pub const ColorStop = struct {
    /// Position along the bar, `0` = `min_value` (bottom), `1` = `max_value` (top).
    offset: f32,
    color: Color,
};

/// Vertical vector colorbar drawn with a `<linearGradient>`.
pub const Colorbar = struct {
    x: f32,
    y: f32,
    width: f32 = 16.0,
    height: f32 = 200.0,
    stops: []const ColorStop,
    min_value: f64,
    max_value: f64,
    title: []const u8 = "",
    text_color: Color = Color.white,
    font_size: f32 = 12.0,
};

pub const TextAnchor = enum { start, middle, end };

pub const HudText = struct {
    x: f32,
    y: f32,
    text: []const u8,
    size: f32 = 14.0,
    color: Color = Color.white,
    anchor: TextAnchor = .start,
    bold: bool = false,
};

/// One image (or one animation frame).
pub const SvgFrame = struct {
    /// Projected screen-space primitives (any order; sorted by depth here).
    primitives: []const Primitive = &.{},
    /// RGBA8 render of the same view (`width * height * 4`), required for hybrid output.
    raster_rgba: ?[]const u8 = null,
    /// Per-frame HUD text (e.g. time label); drawn inside the frame.
    hud: []const HudText = &.{},
};

/// Which vector HUD elements are written (the SVG part of
/// `video_exporter.ExportHudOptions`; SVG output has no orientation gizmo).
pub const HudVisibility = struct {
    /// `colorbar` gradient, its min / max labels, and its title.
    colorbar: bool = true,
    /// Dataset name and step / time text (`SvgFrame.hud` and `SvgOptions.hud`).
    info: bool = true,
};

pub const SvgOptions = struct {
    width: u32,
    height: u32,
    mode: SvgMode = .auto,
    /// Single-image vector limit; ignored by the animated writer.
    max_vector_primitives: u32 = default_max_vector_primitives,
    /// Full-canvas background; `null` keeps it transparent.
    background: ?Color = null,
    colorbar: ?Colorbar = null,
    /// Static HUD text drawn above all frames.
    hud: []const HudText = &.{},
    /// Hides `colorbar` and / or all HUD text even when they are set.
    hud_visibility: HudVisibility = .{},
    font_family: []const u8 = "Gen Interface JP, sans-serif",

    /// `colorbar` when it is set and visible.
    fn visibleColorbar(self: SvgOptions) ?Colorbar {
        if (!self.hud_visibility.colorbar) return null;
        return self.colorbar;
    }
};

pub const AnimatedSvgOptions = struct {
    base: SvgOptions,
    fps: u32 = 30,
    /// `0` loops forever; otherwise the animation plays `loop_count` times and
    /// stops on the last frame.
    loop_count: u16 = 0,
    /// Total vector primitives across all frames before frames fall back to rasters.
    max_total_primitives: u32 = default_max_animated_primitives,
};

pub const SvgResult = struct {
    bytes: []u8,
    used_mode: UsedMode,
    primitives_written: usize,
    frames_written: u32,
    /// Frames emitted as embedded PNG `<image>` elements.
    raster_frames: u32,

    pub fn deinit(self: *SvgResult, gpa: std.mem.Allocator) void {
        gpa.free(self.bytes);
    }
};

// ---------------------------------------------------------------------------
// Projection helpers (column-major matrices, Vulkan NDC: Y down, depth 0..1)
// ---------------------------------------------------------------------------

pub const Projected = struct {
    x: f32,
    y: f32,
    depth: f32,
};

/// Projects a world-space point with a column-major view-projection matrix
/// (same layout as `OrbitCamera.viewProjMatrix`) to pixel coordinates.
/// Returns `null` for points behind the camera (`w <= 0`) or non-finite results.
pub fn projectPoint(mvp: [16]f32, p: [3]f32, width: u32, height: u32) ?Projected {
    const m = mvp;
    const cx = m[0] * p[0] + m[4] * p[1] + m[8] * p[2] + m[12];
    const cy = m[1] * p[0] + m[5] * p[1] + m[9] * p[2] + m[13];
    const cz = m[2] * p[0] + m[6] * p[1] + m[10] * p[2] + m[14];
    const cw = m[3] * p[0] + m[7] * p[1] + m[11] * p[2] + m[15];
    if (!std.math.isFinite(cw) or cw <= 1e-6) return null;

    const ndc_x = cx / cw;
    const ndc_y = cy / cw;
    const ndc_z = cz / cw;
    if (!std.math.isFinite(ndc_x) or !std.math.isFinite(ndc_y) or !std.math.isFinite(ndc_z)) return null;

    const w: f32 = @floatFromInt(width);
    const h: f32 = @floatFromInt(height);
    return .{
        .x = (ndc_x * 0.5 + 0.5) * w,
        .y = (ndc_y * 0.5 + 0.5) * h,
        .depth = ndc_z,
    };
}

/// Projects a world-space segment; `null` if either end is behind the camera.
pub fn projectLine(mvp: [16]f32, a: [3]f32, b: [3]f32, width: u32, height: u32, color: Color, line_width: f32) ?Primitive {
    const pa = projectPoint(mvp, a, width, height) orelse return null;
    const pb = projectPoint(mvp, b, width, height) orelse return null;
    return .{ .line = .{
        .x0 = pa.x,
        .y0 = pa.y,
        .x1 = pb.x,
        .y1 = pb.y,
        .depth = (pa.depth + pb.depth) * 0.5,
        .color = color,
        .width = line_width,
    } };
}

/// Projects a world-space polygon (3..`max_polygon_points` vertices);
/// `null` if it is degenerate or any vertex is behind the camera.
pub fn projectPolygon(mvp: [16]f32, points: []const [3]f32, width: u32, height: u32, fill: Color, stroke: ?Color) ?Primitive {
    if (points.len < 3 or points.len > max_polygon_points) return null;
    var screen: [max_polygon_points][2]f32 = undefined;
    var depth_sum: f32 = 0.0;
    for (points, 0..) |p, i| {
        const pp = projectPoint(mvp, p, width, height) orelse return null;
        screen[i] = .{ pp.x, pp.y };
        depth_sum += pp.depth;
    }
    const depth_avg = depth_sum / @as(f32, @floatFromInt(points.len));
    return .{ .polygon = Polygon.init(screen[0..points.len], depth_avg, fill, stroke) };
}

/// Projects a world-space point as a screen-space circle of `radius_px`.
pub fn projectCircle(mvp: [16]f32, center: [3]f32, radius_px: f32, width: u32, height: u32, fill: Color) ?Primitive {
    const pc = projectPoint(mvp, center, width, height) orelse return null;
    return .{ .circle = .{ .cx = pc.x, .cy = pc.y, .r = radius_px, .depth = pc.depth, .fill = fill } };
}

// ---------------------------------------------------------------------------
// Output buffer helpers
// ---------------------------------------------------------------------------

const Out = struct {
    gpa: std.mem.Allocator,
    list: std.ArrayList(u8) = .empty,
    /// Destination of `drain`; `null` keeps everything in `list`.
    sink: ?*std.Io.Writer = null,

    fn deinit(self: *Out) void {
        self.list.deinit(self.gpa);
    }

    /// Writes `list` to `sink` and empties it (keeping its capacity).
    /// Does nothing without a sink.
    fn drain(self: *Out) error{WriteFailed}!void {
        const sink = self.sink orelse return;
        try sink.writeAll(self.list.items);
        self.list.clearRetainingCapacity();
    }

    fn raw(self: *Out, s: []const u8) error{OutOfMemory}!void {
        try self.list.appendSlice(self.gpa, s);
    }

    fn fmt(self: *Out, comptime format: []const u8, args: anytype) error{OutOfMemory}!void {
        var buf: [512]u8 = undefined;
        if (std.fmt.bufPrint(&buf, format, args)) |s| {
            try self.list.appendSlice(self.gpa, s);
        } else |_| {
            const s = try std.fmt.allocPrint(self.gpa, format, args);
            defer self.gpa.free(s);
            try self.list.appendSlice(self.gpa, s);
        }
    }

    /// Appends `s` with the five XML special characters escaped and ASCII
    /// control characters dropped (valid for both text and attribute values).
    fn esc(self: *Out, s: []const u8) error{OutOfMemory}!void {
        for (s) |c| {
            switch (c) {
                '&' => try self.raw("&amp;"),
                '<' => try self.raw("&lt;"),
                '>' => try self.raw("&gt;"),
                '"' => try self.raw("&quot;"),
                '\'' => try self.raw("&apos;"),
                0...0x1F, 0x7F => {},
                else => try self.list.append(self.gpa, c),
            }
        }
    }

    fn color(self: *Out, c: Color) error{OutOfMemory}!void {
        try self.fmt("rgb({d},{d},{d})", .{ c.r, c.g, c.b });
    }

    fn num(self: *Out, v: f32) error{OutOfMemory}!void {
        try self.fmt("{d:.2}", .{coord(v)});
    }
};

fn coord(v: f32) f32 {
    if (!std.math.isFinite(v)) return 0.0;
    return std.math.clamp(v, -1.0e6, 1.0e6);
}

fn alphaFraction(a: u8) f32 {
    return @as(f32, @floatFromInt(a)) / 255.0;
}

fn allFinite(values: []const f32) bool {
    for (values) |v| {
        if (!std.math.isFinite(v)) return false;
    }
    return true;
}

fn validateDims(width: u32, height: u32) SvgError!void {
    if (width == 0 or height == 0) return error.InvalidDimensions;
    _ = std.math.mul(usize, @as(usize, width) * 4, @as(usize, height)) catch return error.InvalidDimensions;
}

const gradient_id = "zvr-colorbar-gradient";

fn writeHeader(out: *Out, opts: SvgOptions) error{OutOfMemory}!void {
    try out.raw("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n");
    try out.fmt(
        "<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\" width=\"{d}\" height=\"{d}\" viewBox=\"0 0 {d} {d}\" font-family=\"",
        .{ opts.width, opts.height, opts.width, opts.height },
    );
    try out.esc(opts.font_family);
    try out.raw("\">\n");
}

fn writeBackground(out: *Out, opts: SvgOptions) error{OutOfMemory}!void {
    const bg = opts.background orelse return;
    try out.raw("<rect x=\"0\" y=\"0\" width=\"100%\" height=\"100%\" fill=\"");
    try out.color(bg);
    try out.raw("\"/>\n");
}

fn writeColorbarDefs(out: *Out, cb: Colorbar) error{OutOfMemory}!void {
    try out.raw("<defs>\n<linearGradient id=\"" ++ gradient_id ++ "\" x1=\"0\" y1=\"1\" x2=\"0\" y2=\"0\">\n");
    for (cb.stops) |stop| {
        const off = if (std.math.isFinite(stop.offset)) std.math.clamp(stop.offset, 0.0, 1.0) else 0.0;
        try out.fmt("<stop offset=\"{d:.4}\" stop-color=\"", .{off});
        try out.color(stop.color);
        try out.raw("\"");
        if (stop.color.a != 255) try out.fmt(" stop-opacity=\"{d:.3}\"", .{alphaFraction(stop.color.a)});
        try out.raw("/>\n");
    }
    try out.raw("</linearGradient>\n</defs>\n");
}

fn writeText(out: *Out, t: HudText) error{OutOfMemory}!void {
    if (!std.math.isFinite(t.x) or !std.math.isFinite(t.y)) return;
    try out.raw("<text x=\"");
    try out.num(t.x);
    try out.raw("\" y=\"");
    try out.num(t.y);
    try out.raw("\" font-size=\"");
    try out.num(t.size);
    try out.raw("\" fill=\"");
    try out.color(t.color);
    try out.raw("\"");
    if (t.color.a != 255) try out.fmt(" fill-opacity=\"{d:.3}\"", .{alphaFraction(t.color.a)});
    switch (t.anchor) {
        .start => {},
        .middle => try out.raw(" text-anchor=\"middle\""),
        .end => try out.raw(" text-anchor=\"end\""),
    }
    if (t.bold) try out.raw(" font-weight=\"bold\"");
    try out.raw(">");
    try out.esc(t.text);
    try out.raw("</text>\n");
}

fn writeColorbar(out: *Out, cb: Colorbar) error{OutOfMemory}!void {
    if (!allFinite(&.{ cb.x, cb.y, cb.width, cb.height })) return;
    try out.raw("<g class=\"zvr-colorbar\">\n<rect x=\"");
    try out.num(cb.x);
    try out.raw("\" y=\"");
    try out.num(cb.y);
    try out.raw("\" width=\"");
    try out.num(cb.width);
    try out.raw("\" height=\"");
    try out.num(cb.height);
    try out.raw("\" fill=\"url(#" ++ gradient_id ++ ")\" stroke=\"");
    try out.color(cb.text_color);
    try out.raw("\" stroke-width=\"1\"/>\n");

    var buf: [64]u8 = undefined;
    const label_x = cb.x + cb.width + 6.0;
    const max_label = valueLabel(&buf, cb.max_value);
    try writeText(out, .{ .x = label_x, .y = cb.y + cb.font_size * 0.35, .text = max_label, .size = cb.font_size, .color = cb.text_color });
    const min_label = valueLabel(&buf, cb.min_value);
    try writeText(out, .{ .x = label_x, .y = cb.y + cb.height + cb.font_size * 0.35, .text = min_label, .size = cb.font_size, .color = cb.text_color });
    if (cb.title.len > 0) {
        try writeText(out, .{ .x = cb.x, .y = cb.y - cb.font_size * 0.8, .text = cb.title, .size = cb.font_size, .color = cb.text_color, .bold = true });
    }
    try out.raw("</g>\n");
}

fn valueLabel(buf: []u8, v: f64) []const u8 {
    if (!std.math.isFinite(v)) return "n/a";
    const clamped = std.math.clamp(v, -1.0e15, 1.0e15);
    return std.fmt.bufPrint(buf, "{d:.3}", .{clamped}) catch "?";
}

fn writePrimitive(out: *Out, prim: Primitive) error{OutOfMemory}!bool {
    switch (prim) {
        .line => |l| {
            if (!allFinite(&.{ l.x0, l.y0, l.x1, l.y1, l.width })) return false;
            try out.raw("<line x1=\"");
            try out.num(l.x0);
            try out.raw("\" y1=\"");
            try out.num(l.y0);
            try out.raw("\" x2=\"");
            try out.num(l.x1);
            try out.raw("\" y2=\"");
            try out.num(l.y1);
            try out.raw("\" stroke=\"");
            try out.color(l.color);
            try out.raw("\" stroke-width=\"");
            try out.num(l.width);
            try out.raw("\"");
            if (l.color.a != 255) try out.fmt(" stroke-opacity=\"{d:.3}\"", .{alphaFraction(l.color.a)});
            try out.raw("/>\n");
        },
        .polygon => |p| {
            if (p.count < 3) return false;
            for (p.points[0..p.count]) |pt| {
                if (!std.math.isFinite(pt[0]) or !std.math.isFinite(pt[1])) return false;
            }
            try out.raw("<polygon points=\"");
            for (p.points[0..p.count], 0..) |pt, i| {
                if (i > 0) try out.raw(" ");
                try out.num(pt[0]);
                try out.raw(",");
                try out.num(pt[1]);
            }
            try out.raw("\" fill=\"");
            try out.color(p.fill);
            try out.raw("\"");
            if (p.fill.a != 255) try out.fmt(" fill-opacity=\"{d:.3}\"", .{alphaFraction(p.fill.a)});
            if (p.stroke) |s| {
                try out.raw(" stroke=\"");
                try out.color(s);
                try out.raw("\" stroke-width=\"");
                try out.num(p.stroke_width);
                try out.raw("\"");
            }
            try out.raw("/>\n");
        },
        .circle => |c| {
            if (!allFinite(&.{ c.cx, c.cy, c.r }) or c.r <= 0.0) return false;
            try out.raw("<circle cx=\"");
            try out.num(c.cx);
            try out.raw("\" cy=\"");
            try out.num(c.cy);
            try out.raw("\" r=\"");
            try out.num(c.r);
            try out.raw("\" fill=\"");
            try out.color(c.fill);
            try out.raw("\"");
            if (c.fill.a != 255) try out.fmt(" fill-opacity=\"{d:.3}\"", .{alphaFraction(c.fill.a)});
            try out.raw("/>\n");
        },
    }
    return true;
}

fn depthGreater(prims: []const Primitive, a: u32, b: u32) bool {
    return prims[a].depth() > prims[b].depth();
}

/// Writes primitives far-to-near. Returns the number of elements written.
fn writeSortedPrimitives(out: *Out, order: *std.ArrayList(u32), prims: []const Primitive) error{OutOfMemory}!usize {
    order.clearRetainingCapacity();
    try order.ensureTotalCapacity(out.gpa, prims.len);
    for (0..prims.len) |i| order.appendAssumeCapacity(@intCast(i));
    // Stable sort keeps the caller's order for equal depths.
    std.mem.sort(u32, order.items, prims, depthGreater);

    try out.raw("<g stroke-linecap=\"round\" stroke-linejoin=\"round\">\n");
    var written: usize = 0;
    for (order.items) |idx| {
        if (try writePrimitive(out, prims[idx])) written += 1;
    }
    try out.raw("</g>\n");
    return written;
}

fn writeRasterImage(out: *Out, rgba: []const u8, width: u32, height: u32) SvgError!void {
    const png = try png_writer.encodePngAlloc(out.gpa, rgba, width, height);
    defer out.gpa.free(png);

    const b64 = try out.gpa.alloc(u8, std.base64.standard.Encoder.calcSize(png.len));
    defer out.gpa.free(b64);
    _ = std.base64.standard.Encoder.encode(b64, png);

    try out.fmt(
        "<image x=\"0\" y=\"0\" width=\"{d}\" height=\"{d}\" preserveAspectRatio=\"none\" xlink:href=\"data:image/png;base64,",
        .{ width, height },
    );
    try out.raw(b64);
    try out.raw("\"/>\n");
}

/// Writes `texts` unless `opts.hud_visibility.info` hides them.
fn writeInfoTexts(out: *Out, opts: SvgOptions, texts: []const HudText) error{OutOfMemory}!void {
    if (!opts.hud_visibility.info) return;
    for (texts) |t| try writeText(out, t);
}

fn writeOverlay(out: *Out, opts: SvgOptions) error{OutOfMemory}!void {
    if (opts.visibleColorbar()) |cb| try writeColorbar(out, cb);
    try writeInfoTexts(out, opts, opts.hud);
}

// ---------------------------------------------------------------------------
// Single image
// ---------------------------------------------------------------------------

/// Encodes one SVG image. In auto mode the output is vector while
/// `frame.primitives.len <= opts.max_vector_primitives`, otherwise hybrid
/// (which needs `frame.raster_rgba`; call `resolveMode` first to decide
/// whether to render it). Caller frees `result.bytes`.
pub fn encodeSvgAlloc(gpa: std.mem.Allocator, frame: SvgFrame, opts: SvgOptions) SvgError!SvgResult {
    try validateDims(opts.width, opts.height);
    const used = resolveMode(opts.mode, frame.primitives.len, opts.max_vector_primitives);
    if (used == .hybrid and frame.raster_rgba == null) return error.RasterRequired;

    var out = Out{ .gpa = gpa };
    errdefer out.deinit();
    var order: std.ArrayList(u32) = .empty;
    defer order.deinit(gpa);

    try writeHeader(&out, opts);
    if (opts.visibleColorbar()) |cb| try writeColorbarDefs(&out, cb);
    try writeBackground(&out, opts);

    var written: usize = 0;
    switch (used) {
        .vector => written = try writeSortedPrimitives(&out, &order, frame.primitives),
        .hybrid => try writeRasterImage(&out, frame.raster_rgba.?, opts.width, opts.height),
    }
    try writeInfoTexts(&out, opts, frame.hud);
    try writeOverlay(&out, opts);
    try out.raw("</svg>\n");

    return .{
        .bytes = try out.list.toOwnedSlice(gpa),
        .used_mode = used,
        .primitives_written = written,
        .frames_written = 1,
        .raster_frames = if (used == .hybrid) 1 else 0,
    };
}

// ---------------------------------------------------------------------------
// Animated SVG
// ---------------------------------------------------------------------------

/// Incremental CSS `@keyframes` Animated SVG writer.
///
/// The output kind is fixed once in `init` (`used_mode`, normally
/// `resolveMode(opts.base.mode, estimated_total_primitives, opts.max_total_primitives)`).
/// As a hard guard, in `.vector` mode with `opts.base.mode == .auto`, a frame
/// that would push the running total above `opts.max_total_primitives` is
/// written as a raster `<image>` instead (it must carry `raster_rgba`,
/// otherwise `error.RasterRequired`). `opts.base.mode == .vector` disables
/// the guard.
pub const AnimatedSvgWriter = struct {
    gpa: std.mem.Allocator,
    out: Out,
    order: std.ArrayList(u32) = .empty,
    opts: AnimatedSvgOptions,
    frame_count: u32,
    used_mode: UsedMode,
    frames_written: u32 = 0,
    primitives_written: usize = 0,
    vector_total: usize = 0,
    raster_frames: u32 = 0,
    finished: bool = false,

    pub fn init(gpa: std.mem.Allocator, opts: AnimatedSvgOptions, frame_count: u32, used_mode: UsedMode) SvgError!AnimatedSvgWriter {
        return initOut(.{ .gpa = gpa }, opts, frame_count, used_mode);
    }

    /// Like `init`, but streams the document to `sink` as it is built: the
    /// head here, each frame in `addFrame`, and the end in `finish`, which
    /// replaces `finishAlloc`. Only about one frame (or `style_drain_bytes`)
    /// is buffered at a time. `sink` is never flushed; flush it after
    /// `finish`. On any error, stop writing and call `deinit`.
    pub fn initToWriter(gpa: std.mem.Allocator, sink: *std.Io.Writer, opts: AnimatedSvgOptions, frame_count: u32, used_mode: UsedMode) SvgError!AnimatedSvgWriter {
        return initOut(.{ .gpa = gpa, .sink = sink }, opts, frame_count, used_mode);
    }

    fn initOut(out_init: Out, opts: AnimatedSvgOptions, frame_count: u32, used_mode: UsedMode) SvgError!AnimatedSvgWriter {
        try validateDims(opts.base.width, opts.base.height);
        if (frame_count == 0) return error.NoFrames;

        var out = out_init;
        errdefer out.deinit();

        try writeHeader(&out, opts.base);
        try writeAnimationStyle(&out, frame_count, opts.fps, opts.loop_count);
        if (opts.base.visibleColorbar()) |cb| try writeColorbarDefs(&out, cb);
        try writeBackground(&out, opts.base);
        try out.drain();

        return .{
            .gpa = out.gpa,
            .out = out,
            .opts = opts,
            .frame_count = frame_count,
            .used_mode = used_mode,
        };
    }

    pub fn deinit(self: *AnimatedSvgWriter) void {
        self.out.deinit();
        self.order.deinit(self.gpa);
    }

    pub fn addFrame(self: *AnimatedSvgWriter, frame: SvgFrame) SvgError!void {
        if (self.finished) return error.AlreadyFinished;
        if (self.frames_written >= self.frame_count) return error.FrameCountMismatch;

        const guard_active = self.opts.base.mode == .auto;
        const over_budget = self.vector_total + frame.primitives.len > self.opts.max_total_primitives;
        const as_raster = switch (self.used_mode) {
            .hybrid => true,
            .vector => guard_active and over_budget,
        };
        if (as_raster and frame.raster_rgba == null) return error.RasterRequired;

        const out = &self.out;
        try out.fmt("<g id=\"p3f{d}\" class=\"p3f\">\n", .{self.frames_written});
        if (as_raster) {
            try writeRasterImage(out, frame.raster_rgba.?, self.opts.base.width, self.opts.base.height);
            self.raster_frames += 1;
        } else {
            const written = try writeSortedPrimitives(out, &self.order, frame.primitives);
            self.primitives_written += written;
            self.vector_total += frame.primitives.len;
        }
        try writeInfoTexts(out, self.opts.base, frame.hud);
        try out.raw("</g>\n");
        try out.drain();
        self.frames_written += 1;
    }

    /// Writes the end of a document started with `initToWriter` to its sink
    /// (without flushing it). The result has empty `bytes`. All
    /// `frame_count` frames must have been added. Fails with
    /// `error.StreamingEncoder` on a writer created with `init`.
    pub fn finish(self: *AnimatedSvgWriter) SvgError!SvgResult {
        if (self.out.sink == null) return error.StreamingEncoder;
        if (self.finished) return error.AlreadyFinished;
        if (self.frames_written != self.frame_count) return error.FrameCountMismatch;

        try writeOverlay(&self.out, self.opts.base);
        try self.out.raw("</svg>\n");
        try self.out.drain();
        self.finished = true;

        return .{
            .bytes = &.{},
            .used_mode = self.resultMode(),
            .primitives_written = self.primitives_written,
            .frames_written = self.frames_written,
            .raster_frames = self.raster_frames,
        };
    }

    fn resultMode(self: *const AnimatedSvgWriter) UsedMode {
        return if (self.raster_frames > 0) .hybrid else .vector;
    }

    /// Closes the document and returns it. All `frame_count` frames must have been added.
    pub fn finishAlloc(self: *AnimatedSvgWriter) SvgError!SvgResult {
        if (self.out.sink != null) return error.StreamingEncoder;
        if (self.finished) return error.AlreadyFinished;
        if (self.frames_written != self.frame_count) return error.FrameCountMismatch;

        try writeOverlay(&self.out, self.opts.base);
        try self.out.raw("</svg>\n");
        self.finished = true;

        return .{
            .bytes = try self.out.list.toOwnedSlice(self.gpa),
            .used_mode = self.resultMode(),
            .primitives_written = self.primitives_written,
            .frames_written = self.frames_written,
            .raster_frames = self.raster_frames,
        };
    }
};

/// `writeAnimationStyle` drains its output once this much is buffered.
const style_drain_bytes: usize = 64 * 1024;

/// Formats `numerator / denominator` rounded half-up to `decimals` decimal
/// places, as the integer part, ".", and the zero-padded fraction. Integer
/// arithmetic only, so the result is the exact quotient correctly rounded.
/// `numerator` is at most `maxInt(u32) * 100` here, so the scaled value stays
/// far below `maxInt(u128)` and the text fits in `buf`.
fn formatRoundedQuotient(buf: *[32]u8, numerator: u64, denominator: u32, decimals: u8) []const u8 {
    std.debug.assert(denominator > 0 and decimals <= 8);
    const scale = std.math.powi(u128, 10, decimals) catch unreachable;
    const d: u128 = denominator;
    const q = (2 * @as(u128, numerator) * scale + d) / (2 * d);
    return std.fmt.bufPrint(buf, "{[int]d}.{[frac]d:0>[width]}", .{
        .int = q / scale,
        .frac = q % scale,
        .width = @as(usize, decimals),
    }) catch unreachable;
}

/// Formats the `@keyframes` position of boundary `k` (`0..frame_count`), that
/// is `k * 100 / frame_count` percent, rounded half-up to `decimals` decimal
/// places (for up to 10,000 frames it equals the pre-010 `{d:.5}` of the `f64`
/// quotient).
fn formatKeyframePosition(buf: *[32]u8, k: u64, frame_count: u32, decimals: u8) []const u8 {
    std.debug.assert(frame_count > 0 and k <= frame_count);
    return formatRoundedQuotient(buf, k * 100, frame_count, decimals);
}

/// Decimal places of the `@keyframes` positions for `frame_count` frames:
/// `max(5, digits(frame_count) - 2)`, so that neighbouring positions differ.
fn keyframePositionDecimals(frame_count: u32) u8 {
    if (frame_count == 0) return 5;
    const digits: u8 = std.math.log10_int(frame_count) + 1;
    return @max(5, digits -| 2);
}

/// Emits the `<style>` block: frame `i` is visible during
/// `[i / N, (i + 1) / N)` of each cycle. `steps(1, end)` holds each keyframe
/// value until the next keyframe, so `visibility` switches without blending.
/// With a finite loop count, `forwards` keeps the last frame visible at the end.
fn writeAnimationStyle(out: *Out, frame_count: u32, fps: u32, loop_count: u16) error{ OutOfMemory, WriteFailed }!void {
    const safe_fps: u32 = if (fps == 0) 1 else fps;
    var duration_buf: [32]u8 = undefined;

    try out.raw("<style>\n.p3f{visibility:hidden;animation-timing-function:steps(1,end);animation-fill-mode:forwards;");
    try out.raw("animation-duration:");
    try out.raw(formatRoundedQuotient(&duration_buf, frame_count, safe_fps, 4));
    try out.raw("s;");
    if (loop_count == 0) {
        try out.raw("animation-iteration-count:infinite;");
    } else {
        try out.fmt("animation-iteration-count:{d};", .{loop_count});
    }
    try out.raw("}\n#p3f0{visibility:visible;}\n");

    const decimals = keyframePositionDecimals(frame_count);
    var pos_buf: [32]u8 = undefined;
    for (0..frame_count) |i| {
        const is_first = i == 0;
        const is_last = i + 1 == frame_count;

        try out.fmt("@keyframes p3k{d}{{", .{i});
        if (is_first) {
            try out.raw("0%{visibility:visible}");
        } else {
            try out.raw("0%{visibility:hidden}");
            try out.raw(formatKeyframePosition(&pos_buf, i, frame_count, decimals));
            try out.raw("%{visibility:visible}");
        }
        if (is_last) {
            try out.raw("100%{visibility:visible}");
        } else {
            try out.raw(formatKeyframePosition(&pos_buf, i + 1, frame_count, decimals));
            try out.raw("%{visibility:hidden}100%{visibility:hidden}");
        }
        try out.raw("}\n");
        try out.fmt("#p3f{d}{{animation-name:p3k{d};}}\n", .{ i, i });
        if (out.list.items.len >= style_drain_bytes) try out.drain();
    }
    try out.raw("</style>\n");
}

/// Convenience wrapper: counts primitives over all `frames`, resolves the mode
/// with `opts.max_total_primitives`, and encodes the whole animation.
pub fn encodeAnimatedSvgAlloc(gpa: std.mem.Allocator, frames: []const SvgFrame, opts: AnimatedSvgOptions) SvgError!SvgResult {
    if (frames.len == 0) return error.NoFrames;
    if (frames.len > std.math.maxInt(u32)) return error.FrameCountMismatch;

    var total: usize = 0;
    for (frames) |f| total += f.primitives.len;
    const used = resolveMode(opts.base.mode, total, opts.max_total_primitives);

    var writer = try AnimatedSvgWriter.init(gpa, opts, @intCast(frames.len), used);
    defer writer.deinit();
    for (frames) |f| try writer.addFrame(f);
    return try writer.finishAlloc();
}

// ---------------------------------------------------------------------------
// Unit tests
// ---------------------------------------------------------------------------

fn countOccurrences(haystack: []const u8, needle: []const u8) usize {
    var count: usize = 0;
    var pos: usize = 0;
    while (std.mem.indexOfPos(u8, haystack, pos, needle)) |idx| {
        count += 1;
        pos = idx + needle.len;
    }
    return count;
}

const test_stops = [_]ColorStop{
    .{ .offset = 0.0, .color = .{ .r = 0, .g = 0, .b = 255 } },
    .{ .offset = 0.5, .color = .{ .r = 0, .g = 255, .b = 0 } },
    .{ .offset = 1.0, .color = .{ .r = 255, .g = 0, .b = 0 } },
};

fn testPrimitives() [7]Primitive {
    const tri = [_][2]f32{ .{ 10, 10 }, .{ 50, 10 }, .{ 30, 40 } };
    const quad = [_][2]f32{ .{ 60, 60 }, .{ 90, 60 }, .{ 90, 90 }, .{ 60, 90 } };
    return .{
        .{ .line = .{ .x0 = 0, .y0 = 0, .x1 = 10, .y1 = 10, .depth = 0.2, .color = .{ .r = 1, .g = 2, .b = 3 } } },
        .{ .line = .{ .x0 = 5, .y0 = 0, .x1 = 15, .y1 = 10, .depth = 0.9, .color = .{ .r = 9, .g = 9, .b = 9 } } },
        .{ .line = .{ .x0 = 7, .y0 = 0, .x1 = 17, .y1 = 10, .depth = 0.5 } },
        .{ .polygon = Polygon.init(&tri, 0.4, .{ .r = 200, .g = 10, .b = 10, .a = 128 }, Color.black) },
        .{ .polygon = Polygon.init(&quad, 0.6, .{ .r = 10, .g = 200, .b = 10 }, null) },
        .{ .circle = .{ .cx = 20, .cy = 20, .r = 3, .depth = 0.1 } },
        .{ .circle = .{ .cx = 30, .cy = 30, .r = 2, .depth = 0.3 } },
    };
}

test "vector SVG: element counts, depth order, colorbar gradient, and XML escaping" {
    const gpa = std.testing.allocator;
    const prims = testPrimitives();
    const hud = [_]HudText{.{ .x = 4, .y = 16, .text = "a<b & \"c\" 'd'\x01" }};

    var res = try encodeSvgAlloc(gpa, .{ .primitives = &prims, .hud = &hud }, .{
        .width = 128,
        .height = 96,
        .background = Color.black,
        .colorbar = .{ .x = 100, .y = 10, .stops = &test_stops, .min_value = -1.5, .max_value = 2.25, .title = "T<emp>" },
    });
    defer res.deinit(gpa);
    const svg = res.bytes;

    try std.testing.expectEqual(UsedMode.vector, res.used_mode);
    try std.testing.expectEqual(@as(usize, 7), res.primitives_written);
    try std.testing.expectEqual(@as(usize, 3), countOccurrences(svg, "<line "));
    try std.testing.expectEqual(@as(usize, 2), countOccurrences(svg, "<polygon "));
    try std.testing.expectEqual(@as(usize, 2), countOccurrences(svg, "<circle "));
    try std.testing.expectEqual(@as(usize, 1), countOccurrences(svg, "<linearGradient "));
    try std.testing.expectEqual(@as(usize, 3), countOccurrences(svg, "<stop "));
    try std.testing.expectEqual(@as(usize, 0), countOccurrences(svg, "<image "));
    try std.testing.expectEqual(@as(usize, 0), countOccurrences(svg, "<script"));
    try std.testing.expect(std.mem.startsWith(u8, svg, "<?xml"));
    try std.testing.expect(std.mem.endsWith(u8, svg, "</svg>\n"));

    // Far (depth 0.9) line precedes near (depth 0.2) line.
    const far_idx = std.mem.indexOf(u8, svg, "rgb(9,9,9)").?;
    const near_idx = std.mem.indexOf(u8, svg, "rgb(1,2,3)").?;
    try std.testing.expect(far_idx < near_idx);

    try std.testing.expect(std.mem.indexOf(u8, svg, "a&lt;b &amp; &quot;c&quot; &apos;d&apos;</text>") != null);
    try std.testing.expect(std.mem.indexOf(u8, svg, "T&lt;emp&gt;") != null);
    try std.testing.expect(std.mem.indexOf(u8, svg, "a<b") == null);
    try std.testing.expect(std.mem.indexOf(u8, svg, "fill-opacity=\"0.502\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, svg, "Gen Interface JP, sans-serif") != null);
}

fn testRaster(comptime width: u32, comptime height: u32) [width * height * 4]u8 {
    var px: [width * height * 4]u8 = undefined;
    for (0..width * height) |i| {
        px[i * 4 + 0] = @intCast((i * 13) % 256);
        px[i * 4 + 1] = @intCast((i * 7) % 256);
        px[i * 4 + 2] = 128;
        px[i * 4 + 3] = 255;
    }
    return px;
}

test "SVG primitive limit switches to hybrid PNG <image> with vector colorbar and HUD" {
    const gpa = std.testing.allocator;
    const prims = testPrimitives();
    const raster = testRaster(8, 6);
    const hud = [_]HudText{.{ .x = 2, .y = 12, .text = "t=0.50" }};
    const opts: SvgOptions = .{
        .width = 8,
        .height = 6,
        .max_vector_primitives = 4,
        .colorbar = .{ .x = 1, .y = 1, .width = 2, .height = 4, .stops = &test_stops, .min_value = 0, .max_value = 1 },
        .hud = &hud,
    };

    try std.testing.expectEqual(UsedMode.hybrid, resolveMode(.auto, prims.len, 4));
    try std.testing.expectEqual(UsedMode.vector, resolveMode(.auto, 4, 4));
    try std.testing.expectError(error.RasterRequired, encodeSvgAlloc(gpa, .{ .primitives = &prims }, opts));

    var res = try encodeSvgAlloc(gpa, .{ .primitives = &prims, .raster_rgba = &raster }, opts);
    defer res.deinit(gpa);
    const svg = res.bytes;

    try std.testing.expectEqual(UsedMode.hybrid, res.used_mode);
    try std.testing.expectEqual(@as(u32, 1), res.raster_frames);
    try std.testing.expectEqual(@as(usize, 1), countOccurrences(svg, "<image "));
    try std.testing.expectEqual(@as(usize, 0), countOccurrences(svg, "<line "));
    try std.testing.expectEqual(@as(usize, 0), countOccurrences(svg, "<polygon "));
    try std.testing.expectEqual(@as(usize, 1), countOccurrences(svg, "<linearGradient "));
    try std.testing.expect(countOccurrences(svg, "<text ") >= 3);

    // The embedded payload decodes to a PNG.
    const prefix = "data:image/png;base64,";
    const start = std.mem.indexOf(u8, svg, prefix).? + prefix.len;
    const end = std.mem.indexOfScalarPos(u8, svg, start, '"').?;
    const b64 = svg[start..end];
    const dec_len = try std.base64.standard.Decoder.calcSizeForSlice(b64);
    const png = try gpa.alloc(u8, dec_len);
    defer gpa.free(png);
    try std.base64.standard.Decoder.decode(png, b64);
    try std.testing.expectEqualSlices(u8, &.{ 0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n' }, png[0..8]);

    // Forced modes.
    var forced_vec = try encodeSvgAlloc(gpa, .{ .primitives = &prims }, .{ .width = 8, .height = 6, .mode = .vector, .max_vector_primitives = 4 });
    defer forced_vec.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 3), countOccurrences(forced_vec.bytes, "<line "));

    var forced_hyb = try encodeSvgAlloc(gpa, .{ .primitives = prims[0..1], .raster_rgba = &raster }, .{ .width = 8, .height = 6, .mode = .hybrid });
    defer forced_hyb.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 1), countOccurrences(forced_hyb.bytes, "<image "));

    try std.testing.expectError(error.InvalidDimensions, encodeSvgAlloc(gpa, .{}, .{ .width = 0, .height = 6 }));
    try std.testing.expectError(error.InvalidBufferSize, encodeSvgAlloc(gpa, .{ .raster_rgba = raster[0..10] }, .{ .width = 8, .height = 6, .mode = .hybrid }));
}

test "animated SVG: CSS @keyframes per frame, loop count, no script" {
    const gpa = std.testing.allocator;
    const prims = testPrimitives();
    const hud0 = [_]HudText{.{ .x = 2, .y = 12, .text = "step 0" }};
    const hud1 = [_]HudText{.{ .x = 2, .y = 12, .text = "step 1" }};
    const frames = [_]SvgFrame{
        .{ .primitives = prims[0..2], .hud = &hud0 },
        .{ .primitives = prims[2..4], .hud = &hud1 },
        .{ .primitives = prims[4..7] },
    };

    var res = try encodeAnimatedSvgAlloc(gpa, &frames, .{
        .base = .{ .width = 64, .height = 48, .colorbar = .{ .x = 50, .y = 5, .stops = &test_stops, .min_value = 0, .max_value = 1 } },
        .fps = 10,
    });
    defer res.deinit(gpa);
    const svg = res.bytes;

    try std.testing.expectEqual(UsedMode.vector, res.used_mode);
    try std.testing.expectEqual(@as(u32, 3), res.frames_written);
    try std.testing.expectEqual(@as(usize, 7), res.primitives_written);
    try std.testing.expectEqual(@as(usize, 3), countOccurrences(svg, "@keyframes "));
    try std.testing.expectEqual(@as(usize, 3), countOccurrences(svg, "class=\"p3f\""));
    try std.testing.expectEqual(@as(usize, 3), countOccurrences(svg, "<line "));
    try std.testing.expectEqual(@as(usize, 1), countOccurrences(svg, "<linearGradient "));
    try std.testing.expectEqual(@as(usize, 0), countOccurrences(svg, "<script"));
    try std.testing.expect(std.mem.indexOf(u8, svg, "steps(1,end)") != null);
    try std.testing.expect(std.mem.indexOf(u8, svg, "animation-iteration-count:infinite;") != null);
    try std.testing.expect(std.mem.indexOf(u8, svg, "animation-duration:0.3000s;") != null);
    try std.testing.expect(std.mem.indexOf(u8, svg, "@keyframes p3k1{0%{visibility:hidden}33.33333%{visibility:visible}66.66667%{visibility:hidden}100%{visibility:hidden}}") != null);
    try std.testing.expect(std.mem.indexOf(u8, svg, "@keyframes p3k2{0%{visibility:hidden}66.66667%{visibility:visible}100%{visibility:visible}}") != null);

    var looped = try encodeAnimatedSvgAlloc(gpa, &frames, .{ .base = .{ .width = 64, .height = 48 }, .loop_count = 2 });
    defer looped.deinit(gpa);
    try std.testing.expect(std.mem.indexOf(u8, looped.bytes, "animation-iteration-count:2;") != null);

    try std.testing.expectError(error.NoFrames, encodeAnimatedSvgAlloc(gpa, &.{}, .{ .base = .{ .width = 64, .height = 48 } }));
}

test "animated SVG total primitive limit falls back to raster frames" {
    const gpa = std.testing.allocator;
    const prims = testPrimitives();
    const raster = testRaster(8, 6);
    const frames = [_]SvgFrame{
        .{ .primitives = prims[0..3], .raster_rgba = &raster },
        .{ .primitives = prims[0..3], .raster_rgba = &raster },
        .{ .primitives = prims[0..3], .raster_rgba = &raster },
    };
    const opts: AnimatedSvgOptions = .{ .base = .{ .width = 8, .height = 6 }, .max_total_primitives = 5 };

    var res = try encodeAnimatedSvgAlloc(gpa, &frames, opts);
    defer res.deinit(gpa);
    try std.testing.expectEqual(UsedMode.hybrid, res.used_mode);
    try std.testing.expectEqual(@as(u32, 3), res.raster_frames);
    try std.testing.expectEqual(@as(usize, 3), countOccurrences(res.bytes, "<image "));
    try std.testing.expectEqual(@as(usize, 0), countOccurrences(res.bytes, "<line "));
    try std.testing.expectEqual(@as(usize, 3), countOccurrences(res.bytes, "@keyframes "));

    // Incremental writer with an underestimated budget: the running-total guard
    // switches the third frame to a raster.
    var writer = try AnimatedSvgWriter.init(gpa, .{ .base = .{ .width = 8, .height = 6 }, .max_total_primitives = 7 }, 3, .vector);
    defer writer.deinit();
    for (frames) |f| try writer.addFrame(f);
    var mixed = try writer.finishAlloc();
    defer mixed.deinit(gpa);
    try std.testing.expectEqual(@as(u32, 1), mixed.raster_frames);
    try std.testing.expectEqual(@as(usize, 6), countOccurrences(mixed.bytes, "<line "));
    try std.testing.expectEqual(@as(usize, 1), countOccurrences(mixed.bytes, "<image "));

    // Missing raster under the guard is an error; frame count is enforced.
    var strict = try AnimatedSvgWriter.init(gpa, .{ .base = .{ .width = 8, .height = 6 }, .max_total_primitives = 2 }, 1, .vector);
    defer strict.deinit();
    try std.testing.expectError(error.RasterRequired, strict.addFrame(.{ .primitives = prims[0..3] }));
    try std.testing.expectError(error.FrameCountMismatch, strict.finishAlloc());
}

test "HudVisibility hides the colorbar and HUD text in still and animated SVG" {
    const gpa = std.testing.allocator;
    const prims = testPrimitives();
    const frame_hud = [_]HudText{.{ .x = 2, .y = 12, .text = "frame-info" }};
    const static_hud = [_]HudText{.{ .x = 2, .y = 30, .text = "static-info" }};
    const cb: Colorbar = .{ .x = 50, .y = 5, .stops = &test_stops, .min_value = 0, .max_value = 1, .title = "cb-title" };

    for ([_]bool{ false, true }) |show_colorbar| {
        for ([_]bool{ false, true }) |show_info| {
            const base: SvgOptions = .{
                .width = 64,
                .height = 48,
                .colorbar = cb,
                .hud = &static_hud,
                .hud_visibility = .{ .colorbar = show_colorbar, .info = show_info },
            };
            const cb_count: usize = if (show_colorbar) 1 else 0;
            const info_count: usize = if (show_info) 1 else 0;

            var still = try encodeSvgAlloc(gpa, .{ .primitives = &prims, .hud = &frame_hud }, base);
            defer still.deinit(gpa);
            try std.testing.expectEqual(cb_count, countOccurrences(still.bytes, "<linearGradient "));
            try std.testing.expectEqual(cb_count, countOccurrences(still.bytes, "class=\"zvr-colorbar\""));
            try std.testing.expectEqual(cb_count, countOccurrences(still.bytes, "cb-title"));
            try std.testing.expectEqual(info_count, countOccurrences(still.bytes, "frame-info"));
            try std.testing.expectEqual(info_count, countOccurrences(still.bytes, "static-info"));
            // Geometry is never affected.
            try std.testing.expectEqual(@as(usize, 2), countOccurrences(still.bytes, "<polygon "));

            const frames = [_]SvgFrame{
                .{ .primitives = prims[0..3], .hud = &frame_hud },
                .{ .primitives = prims[3..5], .hud = &frame_hud },
            };
            var anim = try encodeAnimatedSvgAlloc(gpa, &frames, .{ .base = base });
            defer anim.deinit(gpa);
            try std.testing.expectEqual(cb_count, countOccurrences(anim.bytes, "<linearGradient "));
            try std.testing.expectEqual(cb_count, countOccurrences(anim.bytes, "class=\"zvr-colorbar\""));
            try std.testing.expectEqual(info_count * 2, countOccurrences(anim.bytes, "frame-info"));
            try std.testing.expectEqual(info_count, countOccurrences(anim.bytes, "static-info"));
            try std.testing.expectEqual(@as(usize, 2), countOccurrences(anim.bytes, "<polygon "));
        }
    }
}

test "projectPoint maps column-major clip space to pixels and rejects w <= 0" {
    const identity = [16]f32{
        1, 0, 0, 0,
        0, 1, 0, 0,
        0, 0, 1, 0,
        0, 0, 0, 1,
    };
    const center = projectPoint(identity, .{ 0, 0, 0.5 }, 200, 100).?;
    try std.testing.expectApproxEqAbs(@as(f32, 100), center.x, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 50), center.y, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), center.depth, 1e-6);

    const corner = projectPoint(identity, .{ 1, 1, 0 }, 200, 100).?;
    try std.testing.expectApproxEqAbs(@as(f32, 200), corner.x, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 100), corner.y, 1e-4);

    // Translation lives in m[12..15] (column-major).
    var shifted = identity;
    shifted[12] = 0.5;
    const moved = projectPoint(shifted, .{ 0, 0, 0 }, 200, 100).?;
    try std.testing.expectApproxEqAbs(@as(f32, 150), moved.x, 1e-4);

    var behind = identity;
    behind[15] = -1.0;
    try std.testing.expect(projectPoint(behind, .{ 0, 0, 0 }, 200, 100) == null);

    const line = projectLine(identity, .{ -1, -1, 0.2 }, .{ 1, 1, 0.6 }, 10, 10, Color.white, 1.0).?;
    try std.testing.expectApproxEqAbs(@as(f32, 0.4), line.depth(), 1e-6);
    const poly = projectPolygon(identity, &.{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 } }, 10, 10, Color.white, null).?;
    try std.testing.expectEqual(@as(u8, 3), poly.polygon.count);
    try std.testing.expect(projectPolygon(identity, &.{ .{ 0, 0, 0 }, .{ 1, 0, 0 } }, 10, 10, Color.white, null) == null);
    try std.testing.expect(projectCircle(behind, .{ 0, 0, 0 }, 2.0, 10, 10, Color.white) == null);
}

/// Pre-010 bytes of the Animated SVG writer alone, without rendering (taken
/// before any 010 change, T003). Do not change them during 010.
const sc010_5_svg_style_n10000: u64 = 0x01ffd5f832f7f0cf;
const sc010_5_svg_vector_loop0: u64 = 0x40638e957f2de86d;
const sc010_5_svg_vector_loop2: u64 = 0xb4bfa1e91b479896;
const sc010_5_svg_raster_loop0: u64 = 0x1a4f4e5c5bb8c2c2;
const sc010_5_svg_raster_loop2: u64 = 0x67dffac324ecc077;
const sc010_5_svg_mixed_loop0: u64 = 0xf161a85228be8269;

/// Frames for the SC-010-5 snapshots: the vector frames carry HUD text, and
/// every frame carries a raster so the same frames serve the raster cases.
fn sc010_5Frames(prims: *const [7]Primitive, raster: []const u8, hud: *const [2][1]HudText) [3]SvgFrame {
    return .{
        .{ .primitives = prims[0..2], .raster_rgba = raster, .hud = &hud[0] },
        .{ .primitives = prims[2..4], .raster_rgba = raster, .hud = &hud[1] },
        .{ .primitives = prims[4..7], .raster_rgba = raster },
    };
}

fn sc010_5HashAnimated(gpa: std.mem.Allocator, frames: []const SvgFrame, opts: AnimatedSvgOptions) !u64 {
    var res = try encodeAnimatedSvgAlloc(gpa, frames, opts);
    defer res.deinit(gpa);
    return std.hash.Wyhash.hash(0, res.bytes);
}

test "SC-010-5: Animated SVG writer bytes keep their pre-010 values" {
    const gpa = std.testing.allocator;

    // `<style>` alone for 10,000 frames (the largest count before 010).
    var style = Out{ .gpa = gpa };
    defer style.deinit();
    try writeAnimationStyle(&style, 10_000, 30, 0);

    const prims = testPrimitives();
    const raster = testRaster(8, 6);
    const hud = [2][1]HudText{
        .{.{ .x = 2, .y = 12, .text = "step 0" }},
        .{.{ .x = 2, .y = 12, .text = "step 1" }},
    };
    const frames = sc010_5Frames(&prims, &raster, &hud);
    const base: SvgOptions = .{
        .width = 8,
        .height = 6,
        .background = Color.black,
        .colorbar = .{ .x = 1, .y = 1, .width = 2, .height = 4, .stops = &test_stops, .min_value = 0, .max_value = 1, .title = "v" },
        .hud = &.{.{ .x = 2, .y = 30, .text = "static" }},
    };
    var hybrid_base = base;
    hybrid_base.mode = .hybrid;

    // Mixed: the running-total guard turns the third frame into a raster.
    var writer = try AnimatedSvgWriter.init(gpa, .{ .base = base, .fps = 10, .max_total_primitives = 4 }, 3, .vector);
    defer writer.deinit();
    for (frames) |f| try writer.addFrame(f);
    var mixed = try writer.finishAlloc();
    defer mixed.deinit(gpa);
    try std.testing.expectEqual(@as(u32, 1), mixed.raster_frames);

    const Case = struct { name: []const u8, got: u64, want: u64 };
    const cases = [_]Case{
        .{ .name = "style_n10000", .got = std.hash.Wyhash.hash(0, style.list.items), .want = sc010_5_svg_style_n10000 },
        .{ .name = "vector_loop0", .got = try sc010_5HashAnimated(gpa, &frames, .{ .base = base, .fps = 10 }), .want = sc010_5_svg_vector_loop0 },
        .{ .name = "vector_loop2", .got = try sc010_5HashAnimated(gpa, &frames, .{ .base = base, .fps = 10, .loop_count = 2 }), .want = sc010_5_svg_vector_loop2 },
        .{ .name = "raster_loop0", .got = try sc010_5HashAnimated(gpa, &frames, .{ .base = hybrid_base, .fps = 10 }), .want = sc010_5_svg_raster_loop0 },
        .{ .name = "raster_loop2", .got = try sc010_5HashAnimated(gpa, &frames, .{ .base = hybrid_base, .fps = 10, .loop_count = 2 }), .want = sc010_5_svg_raster_loop2 },
        .{ .name = "mixed_loop0", .got = std.hash.Wyhash.hash(0, mixed.bytes), .want = sc010_5_svg_mixed_loop0 },
    };
    var mismatches: usize = 0;
    for (cases) |c| {
        if (c.got == c.want) continue;
        std.debug.print("SC-010-5 svg_{s}: got 0x{x:0>16}, want 0x{x:0>16}\n", .{ c.name, c.got, c.want });
        mismatches += 1;
    }
    try std.testing.expectEqual(@as(usize, 0), mismatches);
}

/// Streams `frames` through `initToWriter` / `addFrame` / `finish` into memory.
/// Checks that the staging buffer is empty after every step. Caller frees
/// the returned bytes.
fn sc010_5StreamAnimated(gpa: std.mem.Allocator, frames: []const SvgFrame, opts: AnimatedSvgOptions, used_mode: UsedMode) !struct { bytes: []u8, result: SvgResult } {
    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    var writer = try AnimatedSvgWriter.initToWriter(gpa, &aw.writer, opts, @intCast(frames.len), used_mode);
    defer writer.deinit();
    try std.testing.expectEqual(@as(usize, 0), writer.out.list.items.len);
    for (frames) |f| {
        try writer.addFrame(f);
        try std.testing.expectEqual(@as(usize, 0), writer.out.list.items.len);
    }
    try std.testing.expectError(error.StreamingEncoder, writer.finishAlloc());
    const result = try writer.finish();
    try std.testing.expectEqual(@as(usize, 0), writer.out.list.items.len);
    try std.testing.expectEqual(@as(usize, 0), result.bytes.len);
    return .{ .bytes = try aw.toOwnedSlice(), .result = result };
}

test "SC-010-5: streamed Animated SVG matches the pre-010 bytes and finishAlloc" {
    const gpa = std.testing.allocator;
    const prims = testPrimitives();
    const raster = testRaster(8, 6);
    const hud = [2][1]HudText{
        .{.{ .x = 2, .y = 12, .text = "step 0" }},
        .{.{ .x = 2, .y = 12, .text = "step 1" }},
    };
    const frames = sc010_5Frames(&prims, &raster, &hud);
    // Same options as the T003 snapshot test.
    const base: SvgOptions = .{
        .width = 8,
        .height = 6,
        .background = Color.black,
        .colorbar = .{ .x = 1, .y = 1, .width = 2, .height = 4, .stops = &test_stops, .min_value = 0, .max_value = 1, .title = "v" },
        .hud = &.{.{ .x = 2, .y = 30, .text = "static" }},
    };
    var hybrid_base = base;
    hybrid_base.mode = .hybrid;

    const Case = struct { name: []const u8, opts: AnimatedSvgOptions, used_mode: UsedMode, want: u64 };
    const cases = [_]Case{
        .{ .name = "vector_loop0", .opts = .{ .base = base, .fps = 10 }, .used_mode = .vector, .want = sc010_5_svg_vector_loop0 },
        .{ .name = "vector_loop2", .opts = .{ .base = base, .fps = 10, .loop_count = 2 }, .used_mode = .vector, .want = sc010_5_svg_vector_loop2 },
        .{ .name = "raster_loop0", .opts = .{ .base = hybrid_base, .fps = 10 }, .used_mode = .hybrid, .want = sc010_5_svg_raster_loop0 },
        .{ .name = "raster_loop2", .opts = .{ .base = hybrid_base, .fps = 10, .loop_count = 2 }, .used_mode = .hybrid, .want = sc010_5_svg_raster_loop2 },
        .{ .name = "mixed_loop0", .opts = .{ .base = base, .fps = 10, .max_total_primitives = 4 }, .used_mode = .vector, .want = sc010_5_svg_mixed_loop0 },
    };
    for (cases) |c| {
        errdefer std.debug.print("SC-010-5 streamed svg_{s}\n", .{c.name});

        var alloc_writer = try AnimatedSvgWriter.init(gpa, c.opts, frames.len, c.used_mode);
        defer alloc_writer.deinit();
        for (frames) |f| try alloc_writer.addFrame(f);
        var alloc_res = try alloc_writer.finishAlloc();
        defer alloc_res.deinit(gpa);

        const streamed = try sc010_5StreamAnimated(gpa, &frames, c.opts, c.used_mode);
        defer gpa.free(streamed.bytes);

        try std.testing.expectEqual(c.want, std.hash.Wyhash.hash(0, streamed.bytes));
        try std.testing.expectEqualSlices(u8, alloc_res.bytes, streamed.bytes);
        try std.testing.expectEqual(alloc_res.used_mode, streamed.result.used_mode);
        try std.testing.expectEqual(alloc_res.primitives_written, streamed.result.primitives_written);
        try std.testing.expectEqual(alloc_res.frames_written, streamed.result.frames_written);
        try std.testing.expectEqual(alloc_res.raster_frames, streamed.result.raster_frames);
    }

    // `encodeAnimatedSvgAlloc` (no sink) gives the same bytes as the streamed vector case.
    var wrapped = try encodeAnimatedSvgAlloc(gpa, &frames, .{ .base = base, .fps = 10 });
    defer wrapped.deinit(gpa);
    try std.testing.expectEqual(sc010_5_svg_vector_loop0, std.hash.Wyhash.hash(0, wrapped.bytes));
}

test "SC-010-8: writeAnimationStyle drains every style_drain_bytes and keeps the bytes" {
    const gpa = std.testing.allocator;
    // A few thousand frames give several drains without a large `<style>`.
    const frame_count: u32 = 5_000;

    var plain = Out{ .gpa = gpa };
    defer plain.deinit();
    try writeAnimationStyle(&plain, frame_count, 30, 0);
    try std.testing.expect(plain.list.items.len > 4 * style_drain_bytes);

    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    var streamed = Out{ .gpa = gpa, .sink = &aw.writer };
    defer streamed.deinit();
    try writeAnimationStyle(&streamed, frame_count, 30, 0);
    // Drained while writing: only the tail is still buffered, and the buffer
    // never held more than one drain's worth plus two lines.
    try std.testing.expect(streamed.list.items.len < style_drain_bytes);
    try std.testing.expect(streamed.list.capacity < 2 * style_drain_bytes);
    try std.testing.expect(aw.written().len >= 4 * style_drain_bytes);
    try streamed.drain();
    try std.testing.expectEqual(@as(usize, 0), streamed.list.items.len);
    try std.testing.expectEqualSlices(u8, plain.list.items, aw.written());
}

test "SC-010-8: the staging buffer does not grow with the frame count" {
    const gpa = std.testing.allocator;
    const prims = testPrimitives();
    const raster = testRaster(8, 6);
    const frame_count: u32 = 200;
    // The running-total guard turns the second half into rasters.
    const opts: AnimatedSvgOptions = .{ .base = .{ .width = 8, .height = 6 }, .max_total_primitives = prims.len * frame_count / 2 };

    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    var writer = try AnimatedSvgWriter.initToWriter(gpa, &aw.writer, opts, frame_count, .vector);
    defer writer.deinit();
    const capacity_after_init = writer.out.list.capacity;
    for (0..frame_count) |_| {
        try writer.addFrame(.{ .primitives = &prims, .raster_rgba = &raster });
        try std.testing.expectEqual(@as(usize, 0), writer.out.list.items.len);
    }
    try std.testing.expectEqual(capacity_after_init, writer.out.list.capacity);
    var res = try writer.finish();
    defer res.deinit(gpa);
    try std.testing.expectEqual(frame_count, res.frames_written);
    try std.testing.expectEqual(frame_count / 2, res.raster_frames);
    try std.testing.expectEqual(@as(usize, frame_count), countOccurrences(aw.written(), "class=\"p3f\""));
}

test "finish on a writer without a sink is StreamingEncoder" {
    const gpa = std.testing.allocator;
    var writer = try AnimatedSvgWriter.init(gpa, .{ .base = .{ .width = 8, .height = 6 } }, 1, .vector);
    defer writer.deinit();
    try writer.addFrame(.{});
    try std.testing.expectError(error.StreamingEncoder, writer.finish());
    // The writer is untouched and can still be finished in memory.
    var res = try writer.finishAlloc();
    defer res.deinit(gpa);
    try std.testing.expect(std.mem.endsWith(u8, res.bytes, "</svg>\n"));
}

test "SC-010-8: initToWriter reports a failing sink as WriteFailed" {
    const gpa = std.testing.allocator;
    var buf: [16]u8 = undefined;
    var small: std.Io.Writer = .fixed(&buf);
    try std.testing.expectError(error.WriteFailed, AnimatedSvgWriter.initToWriter(gpa, &small, .{ .base = .{ .width = 8, .height = 6 } }, 3, .vector));
}

test "SC-010-8: keyframePositionDecimals grows past 10,000,000 frames" {
    const Case = struct { frame_count: u32, want: u8 };
    const cases = [_]Case{
        .{ .frame_count = 1, .want = 5 },
        .{ .frame_count = 10_000, .want = 5 },
        .{ .frame_count = 9_999_999, .want = 5 },
        .{ .frame_count = 10_000_000, .want = 6 },
        .{ .frame_count = 99_999_999, .want = 6 },
        .{ .frame_count = 100_000_000, .want = 7 },
        .{ .frame_count = 999_999_999, .want = 7 },
        .{ .frame_count = 1_000_000_000, .want = 8 },
        .{ .frame_count = std.math.maxInt(u32), .want = 8 },
    };
    for (cases) |c| {
        errdefer std.debug.print("frame_count {d}\n", .{c.frame_count});
        try std.testing.expectEqual(c.want, keyframePositionDecimals(c.frame_count));
    }
}

test "SC-010-5: keyframe positions with 5 decimals match the pre-010 {d:.5}" {
    // Every boundary `k = 0..N` of each `N` below.
    const counts = [_]u32{ 1, 2, 3, 10, 99, 100, 1_000, 9_999, 10_000 };
    var buf: [32]u8 = undefined;
    var old_buf: [32]u8 = undefined;
    for (counts) |n| {
        try std.testing.expectEqual(@as(u8, 5), keyframePositionDecimals(n));
        const nf = @as(f64, @floatFromInt(n));
        for (0..@as(usize, n) + 1) |k| {
            const old = try std.fmt.bufPrint(&old_buf, "{d:.5}", .{@as(f64, @floatFromInt(k)) * 100.0 / nf});
            try std.testing.expectEqualStrings(old, formatKeyframePosition(&buf, k, n, keyframePositionDecimals(n)));
        }
    }
}

test "SC-010-8: neighbouring keyframe positions never collide (sampled)" {
    // Sampled, not exhaustive, to keep `zig build test` short (tasks.md T027):
    // for each `N`, the pairs `(k, k + 1)` with `k` in `0..1000`,
    // `N - 1000..N - 1`, `N / 2 - 500..N / 2 + 500`, and 100,000 values from a
    // fixed-seed PRNG in `0..N - 1`.

    // A pair that an `f64` quotient rounded to the same string
    // ("49.9999934"); the exact values are 49.99999334999... and 49.99999344999....
    var a_buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("49.9999933", formatKeyframePosition(&a_buf, 499_999_933, 999_999_999, 7));
    try std.testing.expectEqualStrings("49.9999934", formatKeyframePosition(&a_buf, 499_999_934, 999_999_999, 7));
    // Zero-padded fraction, `0`, and `100` at the largest precision.
    try std.testing.expectEqualStrings("0.00000002", formatKeyframePosition(&a_buf, 1, std.math.maxInt(u32), 8));
    try std.testing.expectEqualStrings("0.00000000", formatKeyframePosition(&a_buf, 0, std.math.maxInt(u32), 8));
    try std.testing.expectEqualStrings("100.00000000", formatKeyframePosition(&a_buf, std.math.maxInt(u32), std.math.maxInt(u32), 8));
    const counts = [_]u32{ 9_999_999, 10_000_000, 99_999_999, 100_000_000, 999_999_999, 1_000_000_000, std.math.maxInt(u32) };
    var prng = std.Random.DefaultPrng.init(0x0010_5eed);
    const random = prng.random();
    for (counts) |n| {
        const decimals = keyframePositionDecimals(n);
        const last: u64 = n - 1;
        const half: u64 = n / 2;
        const ranges = [_][2]u64{ .{ 0, 1_000 }, .{ last - 1_000, last + 1 }, .{ half - 500, half + 500 } };
        for (ranges) |r| {
            var k = r[0];
            while (k < r[1]) : (k += 1) try expectDistinctPositions(k, n, decimals);
        }
        for (0..100_000) |_| try expectDistinctPositions(random.uintLessThan(u64, n), n, decimals);
    }
}

fn expectDistinctPositions(k: u64, frame_count: u32, decimals: u8) !void {
    var a_buf: [32]u8 = undefined;
    var b_buf: [32]u8 = undefined;
    const a = formatKeyframePosition(&a_buf, k, frame_count, decimals);
    const b = formatKeyframePosition(&b_buf, k + 1, frame_count, decimals);
    if (std.mem.eql(u8, a, b)) {
        std.debug.print("N {d}: positions {d} and {d} are both {s}\n", .{ frame_count, k, k + 1, a });
        return error.TestExpectedDistinct;
    }
}

test "010 T032: animation-duration in integers equals the pre-010 f64 {d:.4}" {
    // Every pair of `N = 1..10,000` and `fps = 1..120`. The f64 side is the
    // pre-010 `writeAnimationStyle` expression.
    var want_buf: [64]u8 = undefined;
    var got_buf: [32]u8 = undefined;
    var fps: u32 = 1;
    while (fps <= 120) : (fps += 1) {
        var n: u32 = 1;
        while (n <= 10_000) : (n += 1) {
            const duration_s = @as(f64, @floatFromInt(n)) / @as(f64, @floatFromInt(fps));
            const want = try std.fmt.bufPrint(&want_buf, "{d:.4}", .{duration_s});
            const got = formatRoundedQuotient(&got_buf, n, fps, 4);
            if (!std.mem.eql(u8, want, got)) {
                std.debug.print("N {d}, fps {d}: f64 {s}, integer {s}\n", .{ n, fps, want, got });
                return error.TestExpectedEqual;
            }
        }
    }
    // The largest duration still fits the buffer.
    try std.testing.expectEqualStrings("4294967295.0000", formatRoundedQuotient(&got_buf, std.math.maxInt(u32), 1, 4));
}
