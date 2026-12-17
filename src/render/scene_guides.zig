//! Grid floor and bounding-box guide lines in world space (`FR-014`,
//! data-model.md 3.3). Pure: the GPU path (`recordDrawCommands`) and the SVG
//! export both draw the lines built here.

const std = @import("std");
const soa = @import("data").soa_mesh;
const design_tokens = @import("base").design_tokens;

/// Edges of the bounding box.
pub const max_bounds_lines: usize = 12;
/// Grid floor lines along one axis (X or Z).
pub const max_grid_lines_per_axis: usize = 41;
/// Upper bound on all guide lines (12 + 41 * 2 = 94).
pub const max_lines: usize = max_bounds_lines + 2 * max_grid_lines_per_axis;

/// One unlit, single-color line segment in world coordinates.
pub const GuideLine = struct {
    a: [3]f32,
    b: [3]f32,
    rgb: [3]f32,
    opacity: f32,
};

/// Which guides to build and the background they are drawn on.
pub const GuideOptions = struct {
    show_grid_floor: bool = false,
    show_bounds_box: bool = false,
    /// 3D background color (`DisplayConfig.bg_color_rgb`); picks the line gray.
    bg_rgb: [3]f32 = .{ 0.0, 0.0, 0.0 },
};

/// Fixed-capacity list of guide lines (no allocation).
pub const SceneGuides = struct {
    lines: [max_lines]GuideLine = undefined,
    len: usize = 0,

    pub fn slice(self: *const SceneGuides) []const GuideLine {
        return self.lines[0..self.len];
    }
};

/// Line gray on a dark background (relative luminance < 0.5).
const gray_on_dark: f32 = 0.70;
/// Line gray on a light background.
const gray_on_light: f32 = 0.35;
const bounds_box_opacity: f32 = 0.9;
const grid_floor_opacity: f32 = 0.35;

/// Builds the guide lines for `bbox` (the unclipped `view_bbox`). An invalid,
/// non-finite, or zero-size `bbox` yields no lines.
pub fn buildSceneGuides(bbox: soa.BoundingBox, opts: GuideOptions) SceneGuides {
    var out: SceneGuides = .{};
    if (!opts.show_grid_floor and !opts.show_bounds_box) return out;
    if (!isDrawableRange(bbox)) return out;

    const bg = opts.bg_rgb;
    const dark = design_tokens.relativeLuminance(.{ bg[0], bg[1], bg[2], 1.0 }) < 0.5;
    const gray: f32 = if (dark) gray_on_dark else gray_on_light;
    const rgb: [3]f32 = .{ gray, gray, gray };

    if (opts.show_bounds_box) appendBoundsBox(&out, bbox, rgb);
    if (opts.show_grid_floor) appendGridFloor(&out, bbox, rgb);
    return out;
}

fn isDrawableRange(bbox: soa.BoundingBox) bool {
    if (!bbox.isValid()) return false;
    var any_size = false;
    for (0..3) |axis| {
        if (!std.math.isFinite(bbox.min[axis]) or !std.math.isFinite(bbox.max[axis])) return false;
        const size = bbox.max[axis] - bbox.min[axis];
        if (!std.math.isFinite(size)) return false;
        if (size > 0.0) any_size = true;
    }
    return any_size;
}

fn append(out: *SceneGuides, a: [3]f32, b: [3]f32, rgb: [3]f32, opacity: f32) void {
    std.debug.assert(out.len < max_lines);
    out.lines[out.len] = .{ .a = a, .b = b, .rgb = rgb, .opacity = opacity };
    out.len += 1;
}

/// The 12 edges: each corner joined to the corner across each axis it is at the minimum of.
fn appendBoundsBox(out: *SceneGuides, bbox: soa.BoundingBox, rgb: [3]f32) void {
    for (0..8) |corner| {
        for (0..3) |axis| {
            const bit = @as(usize, 1) << @intCast(axis);
            if (corner & bit != 0) continue;
            append(out, cornerPoint(bbox, corner), cornerPoint(bbox, corner | bit), rgb, bounds_box_opacity);
        }
    }
}

/// Corner `index` of `bbox`: bit `axis` set picks `max[axis]`, clear picks `min[axis]`.
fn cornerPoint(bbox: soa.BoundingBox, index: usize) [3]f32 {
    var p: [3]f32 = undefined;
    for (0..3) |axis| {
        p[axis] = if (index & (@as(usize, 1) << @intCast(axis)) != 0) bbox.max[axis] else bbox.min[axis];
    }
    return p;
}

/// Grid on the X-Z plane at the lowest Y of `bbox` (research.md 4). The
/// spacing is the largest 1, 2, 5 x 10^k at most L / 10 (L = larger of the X
/// and Z sizes); the grid covers the X-Z range rounded outward to the spacing
/// plus one more spacing on each side.
fn appendGridFloor(out: *SceneGuides, bbox: soa.BoundingBox, rgb: [3]f32) void {
    const size_x: f64 = bbox.max[0] - bbox.min[0];
    const size_z: f64 = bbox.max[2] - bbox.min[2];
    const spacing = gridSpacing(@max(size_x, size_z)) orelse return;

    const x = gridSpan(bbox.min[0], bbox.max[0], spacing) orelse return;
    const z = gridSpan(bbox.min[2], bbox.max[2], spacing) orelse return;
    const y = bbox.min[1];
    const x0: f32 = @floatCast(x.first * spacing);
    const x1: f32 = @floatCast((x.first + @as(f64, @floatFromInt(x.count - 1))) * spacing);
    const z0: f32 = @floatCast(z.first * spacing);
    const z1: f32 = @floatCast((z.first + @as(f64, @floatFromInt(z.count - 1))) * spacing);

    for (0..x.count) |i| {
        const xi: f32 = @floatCast((x.first + @as(f64, @floatFromInt(i))) * spacing);
        append(out, .{ xi, y, z0 }, .{ xi, y, z1 }, rgb, grid_floor_opacity);
    }
    for (0..z.count) |j| {
        const zj: f32 = @floatCast((z.first + @as(f64, @floatFromInt(j))) * spacing);
        append(out, .{ x0, y, zj }, .{ x1, y, zj }, rgb, grid_floor_opacity);
    }
}

/// Largest 1, 2, 5 x 10^k that is at most `size / 10`, or null when `size`
/// is not a positive finite value.
fn gridSpacing(size: f64) ?f64 {
    if (!std.math.isFinite(size) or size <= 0.0) return null;
    const target = size / 10.0;
    // Start one decade above the estimate so a rounded-down log10 cannot skip a candidate.
    var k = @floor(std.math.log10(target)) + 1.0;
    while (k >= -340.0) : (k -= 1.0) {
        const decade = std.math.pow(f64, 10.0, k);
        for ([_]f64{ 5.0, 2.0, 1.0 }) |m| {
            const s = m * decade;
            if (s > 0.0 and s <= target * (1.0 + 1e-9)) return s;
        }
    }
    return null;
}

const GridSpan = struct { first: f64, count: usize };

/// Grid line indices (in units of `spacing`) covering `[lo, hi]` rounded
/// outward plus one spacing on each side; null when over the per-axis limit.
fn gridSpan(lo: f32, hi: f32, spacing: f64) ?GridSpan {
    const first = @floor(@as(f64, lo) / spacing) - 1.0;
    const last = @ceil(@as(f64, hi) / spacing) + 1.0;
    const n = last - first + 1.0;
    if (!std.math.isFinite(n) or n < 2.0 or n > @as(f64, @floatFromInt(max_grid_lines_per_axis))) return null;
    return .{ .first = first, .count = @intFromFloat(n) };
}

// ---------------------------------------------------------------------------
// Unit tests
// ---------------------------------------------------------------------------

const bounds_opacity: f32 = 0.9;
const grid_opacity: f32 = 0.35;

fn testBox(min: [3]f32, max: [3]f32) soa.BoundingBox {
    return .{ .min = min, .max = max };
}

fn countWithOpacity(lines: []const GuideLine, opacity: f32) usize {
    var n: usize = 0;
    for (lines) |line| {
        if (line.opacity == opacity) n += 1;
    }
    return n;
}

fn isCorner(bbox: soa.BoundingBox, p: [3]f32) bool {
    for (0..3) |axis| {
        if (p[axis] != bbox.min[axis] and p[axis] != bbox.max[axis]) return false;
    }
    return true;
}

fn cornerIndex(bbox: soa.BoundingBox, p: [3]f32) usize {
    var idx: usize = 0;
    for (0..3) |axis| {
        if (p[axis] == bbox.max[axis]) idx |= @as(usize, 1) << @intCast(axis);
    }
    return idx;
}

/// Grid line positions along `axis` (0 = X, 2 = Z) for lines parallel to the
/// other floor axis, sorted ascending. Returns the count written to `out`.
fn gridPositions(lines: []const GuideLine, axis: usize, out: []f32) usize {
    var n: usize = 0;
    for (lines) |line| {
        if (line.opacity != grid_opacity) continue;
        if (line.a[axis] != line.b[axis]) continue;
        out[n] = line.a[axis];
        n += 1;
    }
    std.mem.sort(f32, out[0..n], {}, std.sort.asc(f32));
    return n;
}

/// Expected grid spacing for floor size `l`: the largest 1, 2, 5 x 10^k
/// that is at most `l / 10` (research.md 4).
fn expectedSpacing(l: f64) f64 {
    const target = l / 10.0;
    var k = @floor(std.math.log10(target)) + 1.0;
    while (true) : (k -= 1.0) {
        const p = std.math.pow(f64, 10.0, k);
        for ([_]f64{ 5.0, 2.0, 1.0 }) |m| {
            if (m * p <= target * (1.0 + 1e-9)) return m * p;
        }
    }
}

test "T032 scene guides: both off or invalid / zero-size ranges give no lines" {
    const good = testBox(.{ -1.0, -2.0, -3.0 }, .{ 3.0, 2.0, 5.0 });
    try std.testing.expectEqual(@as(usize, 0), buildSceneGuides(good, .{}).slice().len);

    const on: GuideOptions = .{ .show_grid_floor = true, .show_bounds_box = true };
    const nan = std.math.nan(f32);
    const inf = std.math.inf(f32);
    const empties = [_]soa.BoundingBox{
        soa.BoundingBox.empty,
        testBox(.{ 1.0, 0.0, 0.0 }, .{ 0.0, 1.0, 1.0 }),
        testBox(.{ 2.0, 3.0, 4.0 }, .{ 2.0, 3.0, 4.0 }),
        testBox(.{ nan, 0.0, 0.0 }, .{ 1.0, 1.0, 1.0 }),
        testBox(.{ -inf, 0.0, 0.0 }, .{ inf, 1.0, 1.0 }),
        testBox(.{ 0.0, 0.0, 0.0 }, .{ 1.0, inf, 1.0 }),
    };
    for (empties) |bbox| {
        try std.testing.expectEqual(@as(usize, 0), buildSceneGuides(bbox, on).slice().len);
    }
}

test "T032 scene guides: bounds box is the 12 edges joining the 8 corners" {
    const bbox = testBox(.{ -1.0, -2.0, -3.0 }, .{ 3.0, 2.0, 5.0 });
    const guides = buildSceneGuides(bbox, .{ .show_bounds_box = true });
    const lines = guides.slice();
    try std.testing.expectEqual(@as(usize, max_bounds_lines), lines.len);

    var degree: [8]u8 = @splat(0);
    var seen: [8][8]bool = @splat(@splat(false));
    for (lines) |line| {
        try std.testing.expectEqual(bounds_opacity, line.opacity);
        try std.testing.expect(isCorner(bbox, line.a));
        try std.testing.expect(isCorner(bbox, line.b));
        const ia = cornerIndex(bbox, line.a);
        const ib = cornerIndex(bbox, line.b);
        // An edge joins corners that differ along exactly one axis.
        try std.testing.expectEqual(@as(u32, 1), @popCount(ia ^ ib));
        try std.testing.expect(!seen[ia][ib]);
        seen[ia][ib] = true;
        seen[ib][ia] = true;
        degree[ia] += 1;
        degree[ib] += 1;
    }
    for (degree) |d| try std.testing.expectEqual(@as(u8, 3), d);
}

test "T032 scene guides: grid floor spacing, extent, and height" {
    const Case = struct { min: [3]f32, max: [3]f32 };
    const cases = [_]Case{
        // Flat plate (z size 0): L = 4, spacing 0.2.
        .{ .min = .{ 0.0, 0.0, 0.0 }, .max = .{ 4.0, 1.0, 0.0 } },
        // L = 8 (Z), spacing 0.5.
        .{ .min = .{ -1.0, -2.0, -3.0 }, .max = .{ 3.0, 2.0, 5.0 } },
        // L = 10 exactly, spacing 1.
        .{ .min = .{ 0.0, 0.0, 0.0 }, .max = .{ 10.0, 1.0, 3.0 } },
        // L just under 10, spacing 0.5.
        .{ .min = .{ 0.0, 0.0, 0.0 }, .max = .{ 9.9, 1.0, 3.0 } },
        // L = 20 and 50, spacing 2 and 5.
        .{ .min = .{ 0.0, 5.0, 0.0 }, .max = .{ 1.0, 6.0, 20.0 } },
        .{ .min = .{ -25.0, 0.0, -25.0 }, .max = .{ 25.0, 0.5, 25.0 } },
        // Off-grid origin and small size: L = 0.37, spacing 0.02.
        .{ .min = .{ 0.013, -0.5, 0.21 }, .max = .{ 0.383, 0.5, 0.3 } },
        // Large size: L = 1234, spacing 100.
        .{ .min = .{ -600.0, 0.0, -10.0 }, .max = .{ 634.0, 1.0, 10.0 } },
    };

    for (cases) |c| {
        const bbox = testBox(c.min, c.max);
        const guides = buildSceneGuides(bbox, .{ .show_grid_floor = true });
        const lines = guides.slice();
        try std.testing.expect(lines.len > 0);
        try std.testing.expectEqual(lines.len, countWithOpacity(lines, grid_opacity));

        const l: f64 = @max(c.max[0] - c.min[0], c.max[2] - c.min[2]);
        const s = expectedSpacing(l);
        const tol = s * 1e-3;

        for (lines) |line| {
            // On the floor plane (lowest Y of the range), parallel to X or Z.
            try std.testing.expectEqual(c.min[1], line.a[1]);
            try std.testing.expectEqual(c.min[1], line.b[1]);
            const along_x = line.a[2] == line.b[2];
            const along_z = line.a[0] == line.b[0];
            try std.testing.expect(along_x != along_z);
        }

        for ([_]usize{ 0, 2 }) |axis| {
            var pos: [max_lines]f32 = undefined;
            const n = gridPositions(lines, axis, &pos);
            try std.testing.expect(n >= 2);
            try std.testing.expect(n <= max_grid_lines_per_axis);
            for (1..n) |i| {
                try std.testing.expectApproxEqAbs(s, @as(f64, pos[i] - pos[i - 1]), tol);
            }
            // Range rounded outward to the spacing, then one more spacing out.
            const lo = @floor(@as(f64, c.min[axis]) / s) * s - s;
            const hi = @ceil(@as(f64, c.max[axis]) / s) * s + s;
            try std.testing.expectApproxEqAbs(lo, @as(f64, pos[0]), tol);
            try std.testing.expectApproxEqAbs(hi, @as(f64, pos[n - 1]), tol);
        }

        // Each line spans the whole grid along its direction.
        var xs: [max_lines]f32 = undefined;
        var zs: [max_lines]f32 = undefined;
        const nx = gridPositions(lines, 0, &xs);
        const nz = gridPositions(lines, 2, &zs);
        for (lines) |line| {
            const axis: usize = if (line.a[0] == line.b[0]) 2 else 0;
            const lo = if (axis == 0) xs[0] else zs[0];
            const hi = if (axis == 0) xs[nx - 1] else zs[nz - 1];
            try std.testing.expectApproxEqAbs(lo, @min(line.a[axis], line.b[axis]), @as(f32, @floatCast(tol)));
            try std.testing.expectApproxEqAbs(hi, @max(line.a[axis], line.b[axis]), @as(f32, @floatCast(tol)));
        }
    }
}

test "T032 scene guides: line counts stay within 41 per axis and 94 in all" {
    const on: GuideOptions = .{ .show_grid_floor = true, .show_bounds_box = true };
    var size: f32 = 0.0013;
    while (size < 2.0e6) : (size *= 1.37) {
        for ([_]f32{ 0.0, 0.37, -123.4 }) |origin| {
            for ([_]f32{ 1.0, 0.5, 0.01 }) |z_ratio| {
                const bbox = testBox(
                    .{ origin, origin, origin },
                    .{ origin + size, origin + size * 0.5, origin + size * z_ratio },
                );
                const guides = buildSceneGuides(bbox, on);
                const lines = guides.slice();
                try std.testing.expect(lines.len <= max_lines);
                try std.testing.expectEqual(max_bounds_lines, countWithOpacity(lines, bounds_opacity));
                var pos: [max_lines]f32 = undefined;
                try std.testing.expect(gridPositions(lines, 0, &pos) <= max_grid_lines_per_axis);
                try std.testing.expect(gridPositions(lines, 2, &pos) <= max_grid_lines_per_axis);
                try std.testing.expect(countWithOpacity(lines, grid_opacity) > 0);
                for (lines) |line| {
                    for (0..3) |axis| {
                        try std.testing.expect(std.math.isFinite(line.a[axis]));
                        try std.testing.expect(std.math.isFinite(line.b[axis]));
                    }
                }
            }
        }
    }
}

test "T032 scene guides: gray follows background relative luminance, opacity per kind" {
    const bbox = testBox(.{ 0.0, 0.0, 0.0 }, .{ 4.0, 1.0, 2.0 });
    const Case = struct { bg: [3]f32, gray: f32 };
    const cases = [_]Case{
        .{ .bg = .{ 0.0, 0.0, 0.0 }, .gray = 0.70 },
        .{ .bg = .{ 1.0, 1.0, 1.0 }, .gray = 0.35 },
        // Dark studio and light studio presets (vk_context.zig BackgroundPreset).
        .{ .bg = .{ 0x16.0 / 255.0, 0x17.0 / 255.0, 0x1A.0 / 255.0 }, .gray = 0.70 },
        .{ .bg = .{ 0xF4.0 / 255.0, 0xF6.0 / 255.0, 0xFA.0 / 255.0 }, .gray = 0.35 },
        // sRGB gray 0.70 has relative luminance ~0.45 (< 0.5): dark.
        .{ .bg = .{ 0.70, 0.70, 0.70 }, .gray = 0.70 },
        // sRGB gray 0.76 has relative luminance ~0.54 (>= 0.5): light.
        .{ .bg = .{ 0.76, 0.76, 0.76 }, .gray = 0.35 },
        // Pure green: relative luminance 0.7152: light.
        .{ .bg = .{ 0.0, 1.0, 0.0 }, .gray = 0.35 },
        // Pure red: relative luminance 0.2126: dark.
        .{ .bg = .{ 1.0, 0.0, 0.0 }, .gray = 0.70 },
    };
    for (cases) |c| {
        const guides = buildSceneGuides(bbox, .{
            .show_grid_floor = true,
            .show_bounds_box = true,
            .bg_rgb = c.bg,
        });
        const lines = guides.slice();
        try std.testing.expectEqual(max_bounds_lines, countWithOpacity(lines, bounds_opacity));
        try std.testing.expect(countWithOpacity(lines, grid_opacity) > 0);
        try std.testing.expectEqual(lines.len, countWithOpacity(lines, bounds_opacity) + countWithOpacity(lines, grid_opacity));
        for (lines) |line| {
            for (line.rgb) |ch| try std.testing.expectEqual(c.gray, ch);
        }
    }
}

test "T032 scene guides: each switch adds only its own lines" {
    const bbox = testBox(.{ -1.0, -2.0, -3.0 }, .{ 3.0, 2.0, 5.0 });
    const box_only = buildSceneGuides(bbox, .{ .show_bounds_box = true });
    const grid_only = buildSceneGuides(bbox, .{ .show_grid_floor = true });
    const both = buildSceneGuides(bbox, .{ .show_grid_floor = true, .show_bounds_box = true });

    try std.testing.expectEqual(max_bounds_lines, box_only.slice().len);
    try std.testing.expectEqual(@as(usize, 0), countWithOpacity(box_only.slice(), grid_opacity));
    try std.testing.expect(grid_only.slice().len > 0);
    try std.testing.expectEqual(@as(usize, 0), countWithOpacity(grid_only.slice(), bounds_opacity));
    try std.testing.expectEqual(box_only.slice().len + grid_only.slice().len, both.slice().len);
    try std.testing.expect(both.slice().len <= max_lines);
}

test "T032 scene guides: lines follow the range (time series) and are deterministic" {
    const on: GuideOptions = .{ .show_grid_floor = true, .show_bounds_box = true };
    const step0 = testBox(.{ 0.0, 0.0, 0.0 }, .{ 4.0, 1.0, 2.0 });
    const step1 = testBox(.{ 10.0, -3.0, 0.0 }, .{ 14.0, -2.0, 2.0 });

    const a0 = buildSceneGuides(step0, on);
    const a1 = buildSceneGuides(step0, on);
    try std.testing.expectEqual(a0.slice().len, a1.slice().len);
    for (a0.slice(), a1.slice()) |x, y| try std.testing.expectEqual(x, y);

    const b = buildSceneGuides(step1, on);
    for (b.slice()) |line| {
        if (line.opacity == bounds_opacity) {
            try std.testing.expect(isCorner(step1, line.a));
            try std.testing.expect(isCorner(step1, line.b));
        } else {
            try std.testing.expectEqual(step1.min[1], line.a[1]);
            try std.testing.expectEqual(step1.min[1], line.b[1]);
        }
    }
    var xs: [max_lines]f32 = undefined;
    const nx = gridPositions(b.slice(), 0, &xs);
    try std.testing.expect(nx > 0);
    try std.testing.expect(xs[0] > 9.0 and xs[nx - 1] < 15.0);
}
