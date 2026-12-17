//! Plane slicing engine for `SoaMesh` surfaces, volumetric cells, and point clouds.

const std = @import("std");
const soa = @import("data").soa_mesh;
const dataset_sequence = @import("dataset_sequence.zig");

/// Orthogonal coordinate axis used to construct axis-aligned slice planes.
pub const Axis = enum { x, y, z };

/// Plane equation `a*x + b*y + c*z + d = 0`.
pub const Plane = struct {
    a: f32,
    b: f32,
    c: f32,
    d: f32,

    /// Constructs an axis-aligned plane passing through `pos` on `axis`.
    pub fn fromAxisPos(axis: Axis, pos: f32) Plane {
        return switch (axis) {
            .x => .{ .a = 1.0, .b = 0.0, .c = 0.0, .d = -pos },
            .y => .{ .a = 0.0, .b = 1.0, .c = 0.0, .d = -pos },
            .z => .{ .a = 0.0, .b = 0.0, .c = 1.0, .d = -pos },
        };
    }

    /// Evaluates the signed plane function `a*x + b*y + c*z + d`.
    pub fn signedDistance(self: Plane, x: f32, y: f32, z: f32) f32 {
        return self.a * x + self.b * y + self.c * z + self.d;
    }
};

/// Configuration and cancellation hooks for `sliceMesh`.
pub const SliceOptions = struct {
    slab_tolerance: ?f32 = null,
    cancel_ctx: ?*const anyopaque = null,
    is_cancelled: ?*const fn (*const anyopaque) bool = null,
    /// Index into `source.scalar_fields` to project into the result's `Vertex.scalar`
    /// (see `dataset_sequence.applyActiveScalar`). The result keeps the source's field order,
    /// so the same index stays valid. A `cell` field colors each cut polygon / segment with
    /// the exact value of the cell it came from. `null` keeps the interpolated `Vertex.scalar`.
    /// An out-of-range or malformed field is ignored (interpolated `Vertex.scalar` is kept).
    active_scalar: ?usize = null,
};

/// Summary metrics for a sliced mesh or point-cloud slab.
pub const SliceStats = struct {
    intersection_points: usize,
    intersection_segments: usize,
    bbox: soa.BoundingBox,
    scalar_range: soa.ScalarRange,
};

/// Result returned by `sliceMesh`.
pub const SliceResult = struct {
    mesh: soa.SoaMesh,
    stats: SliceStats,

    /// Releases all memory owned by the sliced mesh.
    pub fn deinit(self: *SliceResult, gpa: std.mem.Allocator) void {
        self.mesh.deinit(gpa);
    }
};

/// Errors returned by `sliceMesh`.
pub const SliceError = error{Cancelled} || std.mem.Allocator.Error;

const cancel_check_interval: usize = 1024;
const denom_epsilon: f32 = 1e-12;

/// Provenance of an output vertex: `value = src[a] + t * (src[b] - src[a])` for point fields.
const VertexSource = struct {
    a: u32,
    b: u32,
    t: f32,
};

/// Output vertex candidate together with its provenance.
const SlicePoint = struct {
    v: soa.Vertex,
    src: VertexSource,
};

/// Result mesh under construction plus the provenance needed to copy `scalar_fields`.
const Output = struct {
    mesh: *soa.SoaMesh,
    /// When false (source has no named fields), no provenance is recorded.
    track_fields: bool,
    /// One entry per output vertex when `track_fields`.
    vert_src: std.ArrayList(VertexSource) = .empty,
    /// Source cell index of each output cell when `track_fields`.
    cell_src: std.ArrayList(usize) = .empty,
    /// Source cell currently being sliced.
    cur_cell: usize = 0,

    fn deinit(self: *Output, gpa: std.mem.Allocator) void {
        self.vert_src.deinit(gpa);
        self.cell_src.deinit(gpa);
    }

    fn appendVertex(self: *Output, gpa: std.mem.Allocator, p: SlicePoint) SliceError!void {
        if (self.track_fields) try self.vert_src.ensureUnusedCapacity(gpa, 1);
        try self.mesh.appendVertex(gpa, p.v);
        if (self.track_fields) self.vert_src.appendAssumeCapacity(p.src);
    }

    fn appendCell(
        self: *Output,
        gpa: std.mem.Allocator,
        cell_type: soa.CellType,
        indices: []const u32,
    ) SliceError!void {
        if (self.track_fields) try self.cell_src.ensureUnusedCapacity(gpa, 1);
        try appendCellSafe(self.mesh, gpa, cell_type, indices);
        if (self.track_fields) self.cell_src.appendAssumeCapacity(self.cur_cell);
    }
};

const tetra_edges = [_][2]usize{
    .{ 0, 1 }, .{ 1, 2 }, .{ 2, 0 },
    .{ 0, 3 }, .{ 1, 3 }, .{ 2, 3 },
};

const hexahedron_edges = [_][2]usize{
    .{ 0, 1 }, .{ 1, 2 }, .{ 2, 3 }, .{ 3, 0 },
    .{ 4, 5 }, .{ 5, 6 }, .{ 6, 7 }, .{ 7, 4 },
    .{ 0, 4 }, .{ 1, 5 }, .{ 2, 6 }, .{ 3, 7 },
};

const voxel_edges = [_][2]usize{
    .{ 0, 1 }, .{ 1, 3 }, .{ 3, 2 }, .{ 2, 0 },
    .{ 4, 5 }, .{ 5, 7 }, .{ 7, 6 }, .{ 6, 4 },
    .{ 0, 4 }, .{ 1, 5 }, .{ 2, 6 }, .{ 3, 7 },
};

const wedge_edges = [_][2]usize{
    .{ 0, 1 }, .{ 1, 2 }, .{ 2, 0 },
    .{ 3, 4 }, .{ 4, 5 }, .{ 5, 3 },
    .{ 0, 3 }, .{ 1, 4 }, .{ 2, 5 },
};

const pyramid_edges = [_][2]usize{
    .{ 0, 1 }, .{ 1, 2 }, .{ 2, 3 }, .{ 3, 0 },
    .{ 0, 4 }, .{ 1, 4 }, .{ 2, 4 }, .{ 3, 4 },
};

/// Slices `source` with `plane`.
///
/// When `source.cellCount() == 0`, extracts a point-cloud slab within `slab_tolerance`
/// (or 1% of the largest bounding-box extent, floored at `1e-4`).
/// When `source.cellCount() > 0`, intersects cells with `plane` and interpolates coordinates
/// and scalars along crossed edges.
///
/// Every entry of `source.scalar_fields` is copied to the result in the same order:
/// `point` fields are interpolated like `Vertex.scalar`, and each output cell takes the
/// `cell` field value of the source cell it was cut from (`cell` fields of a point-cloud slab
/// are empty because the slab has no cells).
pub fn sliceMesh(
    gpa: std.mem.Allocator,
    source: *const soa.SoaMesh,
    plane: Plane,
    opts: SliceOptions,
) SliceError!SliceResult {
    try checkCancelled(opts);

    var result_mesh: soa.SoaMesh = .{ .has_scalar = source.has_scalar };
    errdefer result_mesh.deinit(gpa);

    var out: Output = .{
        .mesh = &result_mesh,
        .track_fields = source.scalar_fields.fieldCount() > 0,
    };
    defer out.deinit(gpa);

    const v_count = source.vertexCount();
    const c_count = source.cellCount();

    if (v_count == 0) {
        return .{
            .mesh = result_mesh,
            .stats = .{
                .intersection_points = 0,
                .intersection_segments = 0,
                .bbox = .empty,
                .scalar_range = .{ .min = 0.0, .max = 0.0 },
            },
        };
    }

    if (c_count == 0) {
        try slicePointCloud(gpa, source, plane, opts, &out);
    } else {
        try sliceCells(gpa, source, plane, opts, &out);
    }

    if (out.track_fields) try transferScalarFields(gpa, source, &out);
    if (opts.active_scalar) |field_idx| {
        if (dataset_sequence.applyActiveScalar(gpa, &result_mesh, field_idx)) |_| {} else |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            // Out-of-range or malformed field: keep the interpolated `Vertex.scalar`.
        }
    }

    const bbox = result_mesh.computeBoundingBox();
    const scalar_range = if (result_mesh.has_scalar)
        result_mesh.computeScalarRange()
    else
        soa.ScalarRange{ .min = 0.0, .max = 0.0 };

    return .{
        .mesh = result_mesh,
        .stats = .{
            .intersection_points = result_mesh.vertexCount(),
            .intersection_segments = result_mesh.cellCount(),
            .bbox = bbox,
            .scalar_range = scalar_range,
        },
    };
}

/// Copies every source scalar field into the result, keeping the catalog order and indices.
fn transferScalarFields(gpa: std.mem.Allocator, source: *const soa.SoaMesh, out: *const Output) SliceError!void {
    const dst = out.mesh;
    for (source.scalar_fields.fields.items) |field| {
        const vals = try gpa.alloc(f32, dst.domainLength(field.domain));
        switch (field.domain) {
            .point => {
                for (vals, out.vert_src.items) |*v, s| v.* = interpolateFieldValue(field.values, s);
            },
            .cell => {
                for (vals, out.cell_src.items) |*v, ci| {
                    v.* = if (ci < field.values.len) field.values[ci] else 0.0;
                }
            },
        }
        if (dst.scalar_fields.addFieldOwned(gpa, field.domain, field.name, vals)) |_| {} else |err| {
            gpa.free(vals);
            if (err == error.OutOfMemory) return error.OutOfMemory;
            // Unreachable in practice: source names are already valid and unique per domain.
        }
    }
}

fn interpolateFieldValue(values: []const f32, s: VertexSource) f32 {
    if (s.a >= values.len or s.b >= values.len) return 0.0;
    const va = values[s.a];
    const vb = values[s.b];
    if (s.a == s.b) return va;
    return va + s.t * (vb - va);
}

fn checkCancelled(opts: SliceOptions) SliceError!void {
    if (opts.is_cancelled) |cb| {
        const ctx: *const anyopaque = opts.cancel_ctx orelse @ptrCast(&opts);
        if (cb(ctx)) return error.Cancelled;
    }
}

fn slicePointCloud(
    gpa: std.mem.Allocator,
    source: *const soa.SoaMesh,
    plane: Plane,
    opts: SliceOptions,
    out: *Output,
) SliceError!void {
    const bbox = source.computeBoundingBox();
    const ext = bbox.extent();
    const tol = opts.slab_tolerance orelse
        @max(@as(f32, 1e-4), @max(ext[0], @max(ext[1], ext[2])) * 0.01);

    const xs = source.xs();
    const ys = source.ys();
    const zs = source.zs();

    for (0..source.vertexCount()) |vi| {
        if (vi % cancel_check_interval == 0) try checkCancelled(opts);
        const d = plane.signedDistance(xs[vi], ys[vi], zs[vi]);
        if (@abs(d) <= tol) {
            const vi32 = std.math.cast(u32, vi) orelse return error.OutOfMemory;
            try out.appendVertex(gpa, fetchVertex(source, vi32));
        }
    }
}

fn sliceCells(
    gpa: std.mem.Allocator,
    source: *const soa.SoaMesh,
    plane: Plane,
    opts: SliceOptions,
    out: *Output,
) SliceError!void {
    const v_count = source.vertexCount();
    const c_count = source.cellCount();
    const xs = source.xs();
    const ys = source.ys();
    const zs = source.zs();

    var pts: std.ArrayList(SlicePoint) = .empty;
    defer pts.deinit(gpa);

    var poly_indices: std.ArrayList(u32) = .empty;
    defer poly_indices.deinit(gpa);

    for (0..c_count) |ci| {
        if (ci % cancel_check_interval == 0) try checkCancelled(opts);
        out.cur_cell = ci;

        const ctype = source.cell_types.items[ci];
        const idx = source.cellIndices(ci);

        switch (ctype) {
            .unknown => {},
            .vertex, .poly_vertex => {
                if (!indicesInBounds(idx, v_count)) continue;
                for (idx) |vi| {
                    const d = plane.signedDistance(xs[vi], ys[vi], zs[vi]);
                    if (d == 0.0) {
                        try appendSingleVertexCell(gpa, out, fetchVertex(source, vi));
                    }
                }
            },
            .line => {
                if (idx.len < 2 or !indicesInBounds(idx[0..2], v_count)) continue;
                try sliceSegment(gpa, source, plane, idx[0], idx[1], out);
            },
            .poly_line => {
                if (idx.len < 2 or !indicesInBounds(idx, v_count)) continue;
                for (0..idx.len - 1) |k| {
                    try sliceSegment(gpa, source, plane, idx[k], idx[k + 1], out);
                }
            },
            .triangle => {
                if (idx.len < 3 or !indicesInBounds(idx[0..3], v_count)) continue;
                try slicePolygon(gpa, source, plane, idx[0..3], out, &pts, &poly_indices);
            },
            .quad => {
                if (idx.len < 4 or !indicesInBounds(idx[0..4], v_count)) continue;
                try slicePolygon(gpa, source, plane, idx[0..4], out, &pts, &poly_indices);
            },
            .pixel => {
                if (idx.len < 4 or !indicesInBounds(idx[0..4], v_count)) continue;
                const pixel_ring = [4]u32{ idx[0], idx[1], idx[3], idx[2] };
                try slicePolygon(gpa, source, plane, &pixel_ring, out, &pts, &poly_indices);
            },
            .polygon => {
                if (idx.len < 3 or !indicesInBounds(idx, v_count)) continue;
                try slicePolygon(gpa, source, plane, idx, out, &pts, &poly_indices);
            },
            .triangle_strip => {
                if (idx.len < 3 or !indicesInBounds(idx, v_count)) continue;
                for (0..idx.len - 2) |k| {
                    const tri = if (k & 1 == 0)
                        [3]u32{ idx[k], idx[k + 1], idx[k + 2] }
                    else
                        [3]u32{ idx[k + 1], idx[k], idx[k + 2] };
                    try slicePolygon(gpa, source, plane, &tri, out, &pts, &poly_indices);
                }
            },
            .tetra => {
                if (idx.len < 4 or !indicesInBounds(idx[0..4], v_count)) continue;
                try sliceVolumetricCell(gpa, source, plane, idx[0..4], &tetra_edges, out, &pts, &poly_indices);
            },
            .hexahedron => {
                if (idx.len < 8 or !indicesInBounds(idx[0..8], v_count)) continue;
                try sliceVolumetricCell(gpa, source, plane, idx[0..8], &hexahedron_edges, out, &pts, &poly_indices);
            },
            .voxel => {
                if (idx.len < 8 or !indicesInBounds(idx[0..8], v_count)) continue;
                try sliceVolumetricCell(gpa, source, plane, idx[0..8], &voxel_edges, out, &pts, &poly_indices);
            },
            .wedge => {
                if (idx.len < 6 or !indicesInBounds(idx[0..6], v_count)) continue;
                try sliceVolumetricCell(gpa, source, plane, idx[0..6], &wedge_edges, out, &pts, &poly_indices);
            },
            .pyramid => {
                if (idx.len < 5 or !indicesInBounds(idx[0..5], v_count)) continue;
                try sliceVolumetricCell(gpa, source, plane, idx[0..5], &pyramid_edges, out, &pts, &poly_indices);
            },
        }
    }
}

fn sliceSegment(
    gpa: std.mem.Allocator,
    source: *const soa.SoaMesh,
    plane: Plane,
    idx0: u32,
    idx1: u32,
    out: *Output,
) SliceError!void {
    const v0 = fetchVertex(source, idx0);
    const v1 = fetchVertex(source, idx1);
    const d0 = plane.signedDistance(v0.v.x, v0.v.y, v0.v.z);
    const d1 = plane.signedDistance(v1.v.x, v1.v.y, v1.v.z);
    if (!std.math.isFinite(d0) or !std.math.isFinite(d1)) return;

    if (d0 == 0.0 and d1 == 0.0) {
        const base = std.math.cast(u32, out.mesh.vertexCount()) orelse return error.OutOfMemory;
        try out.appendVertex(gpa, v0);
        try out.appendVertex(gpa, v1);
        try out.appendCell(gpa, .line, &.{ base, base + 1 });
        return;
    }

    if (d0 == 0.0) {
        try appendSingleVertexCell(gpa, out, v0);
        return;
    }

    if (d1 == 0.0) {
        try appendSingleVertexCell(gpa, out, v1);
        return;
    }

    if ((d0 >= 0.0) != (d1 >= 0.0)) {
        const p = interpolateEdge(v0, d0, v1, d1);
        try appendSingleVertexCell(gpa, out, p);
    }
}

fn slicePolygon(
    gpa: std.mem.Allocator,
    source: *const soa.SoaMesh,
    plane: Plane,
    poly: []const u32,
    out: *Output,
    pts: *std.ArrayList(SlicePoint),
    poly_indices: *std.ArrayList(u32),
) SliceError!void {
    pts.clearRetainingCapacity();

    const eps_sq = cellMergeEpsSq(source, poly);
    var all_coplanar = true;

    for (0..poly.len) |i| {
        const idx_prev = poly[(i + poly.len - 1) % poly.len];
        const idx0 = poly[i];
        const idx1 = poly[(i + 1) % poly.len];
        const v_prev = fetchVertex(source, idx_prev);
        const v0 = fetchVertex(source, idx0);
        const v1 = fetchVertex(source, idx1);
        const d_prev = plane.signedDistance(v_prev.v.x, v_prev.v.y, v_prev.v.z);
        const d0 = plane.signedDistance(v0.v.x, v0.v.y, v0.v.z);
        const d1 = plane.signedDistance(v1.v.x, v1.v.y, v1.v.z);
        if (!std.math.isFinite(d_prev) or !std.math.isFinite(d0) or !std.math.isFinite(d1)) return;

        if (d0 != 0.0) all_coplanar = false;

        if (d0 == 0.0) {
            const on_coplanar_edge = (d_prev == 0.0) or (d1 == 0.0);
            const crosses_at_vertex = (d_prev > 0.0) != (d1 > 0.0);
            if (on_coplanar_edge or crosses_at_vertex) {
                try addUniquePoint(pts, gpa, v0, eps_sq);
            }
        } else if (d1 != 0.0 and (d0 >= 0.0) != (d1 >= 0.0)) {
            const p = interpolateEdge(v0, d0, v1, d1);
            try addUniquePoint(pts, gpa, p, eps_sq);
        }
    }

    if (pts.items.len < 2) return;

    if (pts.items.len == 2) {
        const base = std.math.cast(u32, out.mesh.vertexCount()) orelse return error.OutOfMemory;
        try out.appendVertex(gpa, pts.items[0]);
        try out.appendVertex(gpa, pts.items[1]);
        try out.appendCell(gpa, .line, &.{ base, base + 1 });
        return;
    }

    if (all_coplanar) {
        try emitSurfacePolygon(gpa, out, pts.items, poly_indices);
        return;
    }

    // Non-convex polygon crossed multiple times: emit consecutive line segments.
    const pair_count = pts.items.len / 2;
    for (0..pair_count) |k| {
        const base = std.math.cast(u32, out.mesh.vertexCount()) orelse return error.OutOfMemory;
        try out.appendVertex(gpa, pts.items[k * 2]);
        try out.appendVertex(gpa, pts.items[k * 2 + 1]);
        try out.appendCell(gpa, .line, &.{ base, base + 1 });
    }
}

fn sliceVolumetricCell(
    gpa: std.mem.Allocator,
    source: *const soa.SoaMesh,
    plane: Plane,
    verts: []const u32,
    edges: []const [2]usize,
    out: *Output,
    pts: *std.ArrayList(SlicePoint),
    poly_indices: *std.ArrayList(u32),
) SliceError!void {
    pts.clearRetainingCapacity();

    const eps_sq = cellMergeEpsSq(source, verts);

    for (verts) |vi| {
        const v = fetchVertex(source, vi);
        const d = plane.signedDistance(v.v.x, v.v.y, v.v.z);
        if (!std.math.isFinite(d)) return;
        if (d == 0.0) {
            try addUniquePoint(pts, gpa, v, eps_sq);
        }
    }

    for (edges) |edge| {
        const v0 = fetchVertex(source, verts[edge[0]]);
        const v1 = fetchVertex(source, verts[edge[1]]);
        const d0 = plane.signedDistance(v0.v.x, v0.v.y, v0.v.z);
        const d1 = plane.signedDistance(v1.v.x, v1.v.y, v1.v.z);
        if (!std.math.isFinite(d0) or !std.math.isFinite(d1)) return;

        if (d0 != 0.0 and d1 != 0.0 and (d0 >= 0.0) != (d1 >= 0.0)) {
            const p = interpolateEdge(v0, d0, v1, d1);
            try addUniquePoint(pts, gpa, p, eps_sq);
        }
    }

    if (pts.items.len < 2) return;

    if (pts.items.len == 2) {
        const base = std.math.cast(u32, out.mesh.vertexCount()) orelse return error.OutOfMemory;
        try out.appendVertex(gpa, pts.items[0]);
        try out.appendVertex(gpa, pts.items[1]);
        try out.appendCell(gpa, .line, &.{ base, base + 1 });
        return;
    }

    orderPointsInPlane(pts.items, plane);
    try emitSurfacePolygon(gpa, out, pts.items, poly_indices);
}

fn emitSurfacePolygon(
    gpa: std.mem.Allocator,
    out: *Output,
    points: []const SlicePoint,
    poly_indices: *std.ArrayList(u32),
) SliceError!void {
    std.debug.assert(points.len >= 3);
    const base = std.math.cast(u32, out.mesh.vertexCount()) orelse return error.OutOfMemory;
    const end_check = std.math.cast(u32, out.mesh.vertexCount() + points.len) orelse return error.OutOfMemory;
    _ = end_check;

    poly_indices.clearRetainingCapacity();
    try poly_indices.ensureTotalCapacity(gpa, points.len);

    for (points, 0..) |p, k| {
        try out.appendVertex(gpa, p);
        poly_indices.appendAssumeCapacity(base + @as(u32, @intCast(k)));
    }

    const ctype: soa.CellType = if (points.len == 3) .triangle else .polygon;
    try out.appendCell(gpa, ctype, poly_indices.items);
}

fn appendSingleVertexCell(
    gpa: std.mem.Allocator,
    out: *Output,
    p: SlicePoint,
) SliceError!void {
    const base = std.math.cast(u32, out.mesh.vertexCount()) orelse return error.OutOfMemory;
    try out.appendVertex(gpa, p);
    try out.appendCell(gpa, .vertex, &.{base});
}

fn appendCellSafe(
    mesh: *soa.SoaMesh,
    gpa: std.mem.Allocator,
    cell_type: soa.CellType,
    indices: []const u32,
) SliceError!void {
    mesh.appendCell(gpa, cell_type, indices) catch |err| switch (err) {
        error.ConnectivityOverflow => return error.OutOfMemory,
        error.OutOfMemory => return error.OutOfMemory,
    };
}

fn fetchVertex(source: *const soa.SoaMesh, idx: u32) SlicePoint {
    return .{
        .v = .{
            .x = source.xs()[idx],
            .y = source.ys()[idx],
            .z = source.zs()[idx],
            .scalar = if (source.has_scalar) source.scalars()[idx] else 0.0,
        },
        .src = .{ .a = idx, .b = idx, .t = 0.0 },
    };
}

/// Interpolates between two source vertices (both from `fetchVertex`).
fn interpolateEdge(p0: SlicePoint, d0: f32, p1: SlicePoint, d1: f32) SlicePoint {
    const v0 = p0.v;
    const v1 = p1.v;
    const denom = d0 - d1;
    const t: f32 = if (@abs(denom) < denom_epsilon)
        0.5
    else if (d0 == 0.0)
        0.0
    else if (d1 == 0.0)
        1.0
    else
        std.math.clamp(d0 / denom, @as(f32, 0.0), @as(f32, 1.0));

    return .{
        .v = .{
            .x = v0.x + t * (v1.x - v0.x),
            .y = v0.y + t * (v1.y - v0.y),
            .z = v0.z + t * (v1.z - v0.z),
            .scalar = v0.scalar + t * (v1.scalar - v0.scalar),
        },
        .src = .{ .a = p0.src.a, .b = p1.src.a, .t = t },
    };
}

fn cellMergeEpsSq(source: *const soa.SoaMesh, indices: []const u32) f32 {
    var bbox: soa.BoundingBox = .empty;
    const xs = source.xs();
    const ys = source.ys();
    const zs = source.zs();
    for (indices) |idx| {
        bbox.include(xs[idx], ys[idx], zs[idx]);
    }
    const ext = bbox.extent();
    const diag_sq = ext[0] * ext[0] + ext[1] * ext[1] + ext[2] * ext[2];
    return @max(@as(f32, 1e-24), diag_sq * 1e-12);
}

fn addUniquePoint(
    pts: *std.ArrayList(SlicePoint),
    gpa: std.mem.Allocator,
    p: SlicePoint,
    eps_sq: f32,
) SliceError!void {
    for (pts.items) |existing| {
        const dx = p.v.x - existing.v.x;
        const dy = p.v.y - existing.v.y;
        const dz = p.v.z - existing.v.z;
        if (dx * dx + dy * dy + dz * dz <= eps_sq) return;
    }
    try pts.append(gpa, p);
}

fn orderPointsInPlane(points: []SlicePoint, plane: Plane) void {
    if (points.len <= 3) return;

    var cx: f32 = 0.0;
    var cy: f32 = 0.0;
    var cz: f32 = 0.0;
    for (points) |p| {
        cx += p.v.x;
        cy += p.v.y;
        cz += p.v.z;
    }
    const inv_n: f32 = 1.0 / @as(f32, @floatFromInt(points.len));
    cx *= inv_n;
    cy *= inv_n;
    cz *= inv_n;

    var nx = plane.a;
    var ny = plane.b;
    var nz = plane.c;
    const n_len = @sqrt(nx * nx + ny * ny + nz * nz);
    if (n_len < denom_epsilon or !std.math.isFinite(n_len)) {
        nx = 0.0;
        ny = 0.0;
        nz = 1.0;
    } else {
        nx /= n_len;
        ny /= n_len;
        nz /= n_len;
    }

    // Build orthonormal tangent basis (u, v) perpendicular to plane normal.
    const hx: f32 = if (@abs(nx) < 0.9) 1.0 else 0.0;
    const hy: f32 = if (@abs(nx) < 0.9) 0.0 else 1.0;
    const hz: f32 = 0.0;

    var ux = hy * nz - hz * ny;
    var uy = hz * nx - hx * nz;
    var uz = hx * ny - hy * nx;
    const u_len = @sqrt(ux * ux + uy * uy + uz * uz);
    ux /= u_len;
    uy /= u_len;
    uz /= u_len;

    const vx = ny * uz - nz * uy;
    const vy = nz * ux - nx * uz;
    const vz = nx * uy - ny * ux;

    const SortCtx = struct {
        cx: f32,
        cy: f32,
        cz: f32,
        ux: f32,
        uy: f32,
        uz: f32,
        vx: f32,
        vy: f32,
        vz: f32,

        fn angle(self: @This(), p: SlicePoint) f32 {
            const dx = p.v.x - self.cx;
            const dy = p.v.y - self.cy;
            const dz = p.v.z - self.cz;
            const pu = dx * self.ux + dy * self.uy + dz * self.uz;
            const pv = dx * self.vx + dy * self.vy + dz * self.vz;
            return std.math.atan2(pv, pu);
        }

        fn lessThan(self: @This(), a: SlicePoint, b: SlicePoint) bool {
            return self.angle(a) < self.angle(b);
        }
    };

    std.sort.insertion(SlicePoint, points, SortCtx{
        .cx = cx,
        .cy = cy,
        .cz = cz,
        .ux = ux,
        .uy = uy,
        .uz = uz,
        .vx = vx,
        .vy = vy,
        .vz = vz,
    }, SortCtx.lessThan);
}

fn indicesInBounds(indices: []const u32, vertex_count: usize) bool {
    for (indices) |idx| {
        if (idx >= vertex_count) return false;
    }
    return true;
}

// ---------------------------------------------------------------------------
// Unit tests
// ---------------------------------------------------------------------------

test "unit triangle sliced at z = 0.5 yields interpolated segment and scalar" {
    const gpa = std.testing.allocator;
    var mesh: soa.SoaMesh = .{ .has_scalar = true };
    defer mesh.deinit(gpa);

    try mesh.appendVertex(gpa, .{ .x = 0.0, .y = 0.0, .z = 0.0, .scalar = 10.0 });
    try mesh.appendVertex(gpa, .{ .x = 1.0, .y = 0.0, .z = 0.0, .scalar = 20.0 });
    try mesh.appendVertex(gpa, .{ .x = 0.0, .y = 1.0, .z = 1.0, .scalar = 30.0 });
    try mesh.appendCell(gpa, .triangle, &.{ 0, 1, 2 });

    const plane = Plane.fromAxisPos(.z, 0.5);
    var res = try sliceMesh(gpa, &mesh, plane, .{});
    defer res.deinit(gpa);

    try std.testing.expect(res.mesh.has_scalar);
    try std.testing.expectEqual(@as(usize, 2), res.stats.intersection_points);
    try std.testing.expectEqual(@as(usize, 1), res.stats.intersection_segments);
    try std.testing.expectEqual(soa.CellType.line, res.mesh.cell_types.items[0]);
    try std.testing.expectEqualSlices(u32, &.{ 0, 1 }, res.mesh.cellIndices(0));

    // Edge (1,2): (0.5, 0.5, 0.5, scalar=25.0); Edge (2,0): (0.0, 0.5, 0.5, scalar=20.0).
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), res.mesh.xs()[0], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), res.mesh.ys()[0], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), res.mesh.zs()[0], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 25.0), res.mesh.scalars()[0], 1e-5);

    try std.testing.expectApproxEqAbs(@as(f32, 0.0), res.mesh.xs()[1], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), res.mesh.ys()[1], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), res.mesh.zs()[1], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 20.0), res.mesh.scalars()[1], 1e-5);

    try std.testing.expectApproxEqAbs(@as(f32, 20.0), res.stats.scalar_range.min, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 25.0), res.stats.scalar_range.max, 1e-5);
}

test "coplanar vertex, edge, triangle, and tiny denominator produce no NaN and clean output" {
    const gpa = std.testing.allocator;

    // Case 1: Single vertex touching plane from positive side -> 0 segments.
    {
        var mesh: soa.SoaMesh = .{ .has_scalar = true };
        defer mesh.deinit(gpa);
        try mesh.appendVertex(gpa, .{ .x = 0.0, .y = 0.0, .z = 0.0, .scalar = 1.0 });
        try mesh.appendVertex(gpa, .{ .x = 1.0, .y = 0.0, .z = 1.0, .scalar = 2.0 });
        try mesh.appendVertex(gpa, .{ .x = 0.0, .y = 1.0, .z = 1.0, .scalar = 3.0 });
        try mesh.appendCell(gpa, .triangle, &.{ 0, 1, 2 });

        var res = try sliceMesh(gpa, &mesh, Plane.fromAxisPos(.z, 0.0), .{});
        defer res.deinit(gpa);
        try std.testing.expectEqual(@as(usize, 0), res.stats.intersection_points);
        try std.testing.expectEqual(@as(usize, 0), res.stats.intersection_segments);
    }

    // Case 2: Single vertex on plane with opposite-sign opposite edge -> 1 line segment.
    {
        var mesh: soa.SoaMesh = .{ .has_scalar = true };
        defer mesh.deinit(gpa);
        try mesh.appendVertex(gpa, .{ .x = 0.0, .y = 0.0, .z = 0.0, .scalar = 1.0 });
        try mesh.appendVertex(gpa, .{ .x = 1.0, .y = 0.0, .z = -1.0, .scalar = 2.0 });
        try mesh.appendVertex(gpa, .{ .x = 1.0, .y = 2.0, .z = 1.0, .scalar = 4.0 });
        try mesh.appendCell(gpa, .triangle, &.{ 0, 1, 2 });

        var res = try sliceMesh(gpa, &mesh, Plane.fromAxisPos(.z, 0.0), .{});
        defer res.deinit(gpa);
        try std.testing.expectEqual(@as(usize, 2), res.stats.intersection_points);
        try std.testing.expectEqual(@as(usize, 1), res.stats.intersection_segments);
        try std.testing.expectApproxEqAbs(@as(f32, 0.0), res.mesh.zs()[0], 1e-6);
        try std.testing.expectApproxEqAbs(@as(f32, 0.0), res.mesh.zs()[1], 1e-6);
    }

    // Case 3: Coplanar edge (d0 == 0, d1 == 0, d2 > 0) -> 1 line segment along edge.
    {
        var mesh: soa.SoaMesh = .{ .has_scalar = false };
        defer mesh.deinit(gpa);
        try mesh.appendVertex(gpa, .{ .x = 0.0, .y = 0.0, .z = 0.0 });
        try mesh.appendVertex(gpa, .{ .x = 2.0, .y = 0.0, .z = 0.0 });
        try mesh.appendVertex(gpa, .{ .x = 1.0, .y = 1.0, .z = 1.0 });
        try mesh.appendCell(gpa, .triangle, &.{ 0, 1, 2 });

        var res = try sliceMesh(gpa, &mesh, Plane.fromAxisPos(.z, 0.0), .{});
        defer res.deinit(gpa);
        try std.testing.expectEqual(@as(usize, 2), res.stats.intersection_points);
        try std.testing.expectEqual(@as(usize, 1), res.stats.intersection_segments);
    }

    // Case 4: Fully coplanar triangle + near-zero denominator guard (|d0 - d1| < 1e-12).
    {
        var mesh: soa.SoaMesh = .{ .has_scalar = true };
        defer mesh.deinit(gpa);
        try mesh.appendVertex(gpa, .{ .x = 0.0, .y = 0.0, .z = 0.0, .scalar = 1.0 });
        try mesh.appendVertex(gpa, .{ .x = 1.0, .y = 0.0, .z = 0.0, .scalar = 2.0 });
        try mesh.appendVertex(gpa, .{ .x = 0.0, .y = 1.0, .z = 0.0, .scalar = 3.0 });
        try mesh.appendCell(gpa, .triangle, &.{ 0, 1, 2 });

        // Tiny crossing around z = 0 with |d0 - d1| < 1e-12.
        try mesh.appendVertex(gpa, .{ .x = 0.0, .y = 0.0, .z = 1e-14, .scalar = 4.0 });
        try mesh.appendVertex(gpa, .{ .x = 1.0, .y = 0.0, .z = -1e-14, .scalar = 6.0 });
        try mesh.appendVertex(gpa, .{ .x = 0.0, .y = 1.0, .z = 1.0, .scalar = 8.0 });
        try mesh.appendCell(gpa, .triangle, &.{ 3, 4, 5 });

        var res = try sliceMesh(gpa, &mesh, Plane.fromAxisPos(.z, 0.0), .{});
        defer res.deinit(gpa);
        try std.testing.expect(res.stats.intersection_points >= 3);
        for (0..res.mesh.vertexCount()) |i| {
            try std.testing.expect(!std.math.isNan(res.mesh.xs()[i]));
            try std.testing.expect(!std.math.isNan(res.mesh.ys()[i]));
            try std.testing.expect(!std.math.isNan(res.mesh.zs()[i]));
            try std.testing.expect(!std.math.isNan(res.mesh.scalars()[i]));
        }
    }
}

test "tetrahedron and voxel sliced at z = 0.5 yield valid cross-sections in [0,1]x[0,1]x{0.5}" {
    const gpa = std.testing.allocator;
    const plane = Plane.fromAxisPos(.z, 0.5);

    // Tetrahedron: (0,0,0), (1,0,0), (0,1,0), (0,0,1) -> triangle at z = 0.5.
    {
        var mesh: soa.SoaMesh = .{ .has_scalar = true };
        defer mesh.deinit(gpa);
        try mesh.appendVertex(gpa, .{ .x = 0.0, .y = 0.0, .z = 0.0, .scalar = 0.0 });
        try mesh.appendVertex(gpa, .{ .x = 1.0, .y = 0.0, .z = 0.0, .scalar = 0.0 });
        try mesh.appendVertex(gpa, .{ .x = 0.0, .y = 1.0, .z = 0.0, .scalar = 0.0 });
        try mesh.appendVertex(gpa, .{ .x = 0.0, .y = 0.0, .z = 1.0, .scalar = 10.0 });
        try mesh.appendCell(gpa, .tetra, &.{ 0, 1, 2, 3 });

        var res = try sliceMesh(gpa, &mesh, plane, .{});
        defer res.deinit(gpa);

        try std.testing.expectEqual(@as(usize, 3), res.stats.intersection_points);
        try std.testing.expectEqual(@as(usize, 1), res.stats.intersection_segments);
        try std.testing.expectEqual(soa.CellType.triangle, res.mesh.cell_types.items[0]);

        for (0..res.mesh.vertexCount()) |i| {
            try std.testing.expect(res.mesh.xs()[i] >= 0.0 and res.mesh.xs()[i] <= 1.0);
            try std.testing.expect(res.mesh.ys()[i] >= 0.0 and res.mesh.ys()[i] <= 1.0);
            try std.testing.expectApproxEqAbs(@as(f32, 0.5), res.mesh.zs()[i], 1e-6);
            try std.testing.expectApproxEqAbs(@as(f32, 5.0), res.mesh.scalars()[i], 1e-5);
        }

        const tris = try res.mesh.extractRenderTriangles(gpa);
        defer gpa.free(tris);
        try std.testing.expectEqual(@as(usize, 3), tris.len);
    }

    // Unit voxel [0,1]^3 -> ordered quad at z = 0.5 with interpolated scalars.
    {
        var mesh: soa.SoaMesh = .{ .has_scalar = true };
        defer mesh.deinit(gpa);
        for (0..8) |i| {
            const fx: f32 = if (i & 1 != 0) 1.0 else 0.0;
            const fy: f32 = if (i & 2 != 0) 1.0 else 0.0;
            const fz: f32 = if (i & 4 != 0) 1.0 else 0.0;
            try mesh.appendVertex(gpa, .{
                .x = fx,
                .y = fy,
                .z = fz,
                .scalar = fz * 100.0 + fx * 10.0,
            });
        }
        try mesh.appendCell(gpa, .voxel, &.{ 0, 1, 2, 3, 4, 5, 6, 7 });

        var res = try sliceMesh(gpa, &mesh, plane, .{});
        defer res.deinit(gpa);

        try std.testing.expectEqual(@as(usize, 4), res.stats.intersection_points);
        try std.testing.expectEqual(@as(usize, 1), res.stats.intersection_segments);
        try std.testing.expectEqual(soa.CellType.polygon, res.mesh.cell_types.items[0]);

        for (0..res.mesh.vertexCount()) |i| {
            const x = res.mesh.xs()[i];
            const y = res.mesh.ys()[i];
            const z = res.mesh.zs()[i];
            try std.testing.expect(x >= 0.0 and x <= 1.0);
            try std.testing.expect(y >= 0.0 and y <= 1.0);
            try std.testing.expectApproxEqAbs(@as(f32, 0.5), z, 1e-6);
            try std.testing.expectApproxEqAbs(50.0 + x * 10.0, res.mesh.scalars()[i], 1e-4);
        }

        const tris = try res.mesh.extractRenderTriangles(gpa);
        defer gpa.free(tris);
        try std.testing.expectEqual(@as(usize, 6), tris.len);
    }
}

test "point-cloud slab extraction uses default and custom slab_tolerance and handles empty source" {
    const gpa = std.testing.allocator;

    // Empty mesh.
    {
        var empty_mesh = soa.SoaMesh.empty;
        defer empty_mesh.deinit(gpa);
        var res = try sliceMesh(gpa, &empty_mesh, Plane.fromAxisPos(.x, 0.0), .{});
        defer res.deinit(gpa);
        try std.testing.expectEqual(@as(usize, 0), res.stats.intersection_points);
        try std.testing.expectEqual(@as(usize, 0), res.stats.intersection_segments);
        try std.testing.expect(!res.stats.bbox.isValid());
    }

    // Point cloud spanning [0, 10] in X -> default tolerance = 10 * 0.01 = 0.1.
    var cloud: soa.SoaMesh = .{ .has_scalar = true };
    defer cloud.deinit(gpa);
    try cloud.appendVertex(gpa, .{ .x = 0.0, .y = 0.0, .z = 0.0, .scalar = 1.0 });
    try cloud.appendVertex(gpa, .{ .x = 4.95, .y = 1.0, .z = 0.0, .scalar = 2.0 });
    try cloud.appendVertex(gpa, .{ .x = 5.05, .y = 2.0, .z = 0.0, .scalar = 3.0 });
    try cloud.appendVertex(gpa, .{ .x = 5.30, .y = 3.0, .z = 0.0, .scalar = 4.0 });
    try cloud.appendVertex(gpa, .{ .x = 10.0, .y = 4.0, .z = 0.0, .scalar = 5.0 });

    const plane = Plane.fromAxisPos(.x, 5.0);

    // Default tolerance (0.1): keeps 4.95 and 5.05.
    {
        var res = try sliceMesh(gpa, &cloud, plane, .{});
        defer res.deinit(gpa);
        try std.testing.expect(res.mesh.has_scalar);
        try std.testing.expectEqual(@as(usize, 2), res.stats.intersection_points);
        try std.testing.expectEqual(@as(usize, 0), res.stats.intersection_segments);
        try std.testing.expectApproxEqAbs(@as(f32, 2.0), res.stats.scalar_range.min, 1e-6);
        try std.testing.expectApproxEqAbs(@as(f32, 3.0), res.stats.scalar_range.max, 1e-6);
    }

    // Custom tolerance (0.5): keeps 4.95, 5.05, and 5.30.
    {
        var res = try sliceMesh(gpa, &cloud, plane, .{ .slab_tolerance = 0.5 });
        defer res.deinit(gpa);
        try std.testing.expectEqual(@as(usize, 3), res.stats.intersection_points);
        try std.testing.expectApproxEqAbs(@as(f32, 2.0), res.stats.scalar_range.min, 1e-6);
        try std.testing.expectApproxEqAbs(@as(f32, 4.0), res.stats.scalar_range.max, 1e-6);
    }
}

test "mid-slice cancellation returns error.Cancelled with zero memory leaks" {
    const gpa = std.testing.allocator;

    var mesh: soa.SoaMesh = .{ .has_scalar = true };
    defer mesh.deinit(gpa);

    // Build > 1024 triangles so partial vertices/cells are allocated before cancellation triggers.
    const tri_count: usize = 1500;
    try mesh.reserveVertices(gpa, tri_count * 3);
    try mesh.reserveCells(gpa, tri_count, tri_count * 3);
    for (0..tri_count) |i| {
        const base: u32 = @intCast(i * 3);
        const fi: f32 = @floatFromInt(i);
        try mesh.appendVertex(gpa, .{ .x = fi, .y = 0.0, .z = 0.0, .scalar = 1.0 });
        try mesh.appendVertex(gpa, .{ .x = fi, .y = 1.0, .z = 0.0, .scalar = 2.0 });
        try mesh.appendVertex(gpa, .{ .x = fi, .y = 0.5, .z = 1.0, .scalar = 3.0 });
        try mesh.appendCell(gpa, .triangle, &.{ base, base + 1, base + 2 });
    }

    const CancelState = struct {
        checks: usize = 0,
        cancel_on_check: usize,

        fn isCancelled(ctx: *const anyopaque) bool {
            const self: *@This() = @constCast(@ptrCast(@alignCast(ctx)));
            self.checks += 1;
            return self.checks >= self.cancel_on_check;
        }
    };

    // Cancel after initial check so partial result_mesh allocations exist before errdefer runs.
    var state = CancelState{ .cancel_on_check = 2 };
    const err = sliceMesh(gpa, &mesh, Plane.fromAxisPos(.z, 0.5), .{
        .cancel_ctx = &state,
        .is_cancelled = CancelState.isCancelled,
    });
    try std.testing.expectError(error.Cancelled, err);
    try std.testing.expectEqual(@as(usize, 2), state.checks);

    // Immediate cancellation also works cleanly even without cancel_ctx.
    const AlwaysCancel = struct {
        fn check(_: *const anyopaque) bool {
            return true;
        }
    };
    try std.testing.expectError(
        error.Cancelled,
        sliceMesh(gpa, &mesh, Plane.fromAxisPos(.z, 0.5), .{
            .is_cancelled = AlwaysCancel.check,
        }),
    );
}

test "oblique slice of hexahedron produces 6-vertex hexagon, plus wedge, pyramid, and 2D/1D cells" {
    const gpa = std.testing.allocator;

    // Oblique plane x + y + z - 1.5 = 0 through unit hexahedron [0,1]^3 -> 6-gon.
    {
        var hex: soa.SoaMesh = .{ .has_scalar = true };
        defer hex.deinit(gpa);
        try hex.appendVertex(gpa, .{ .x = 0, .y = 0, .z = 0, .scalar = 0 });
        try hex.appendVertex(gpa, .{ .x = 1, .y = 0, .z = 0, .scalar = 1 });
        try hex.appendVertex(gpa, .{ .x = 1, .y = 1, .z = 0, .scalar = 2 });
        try hex.appendVertex(gpa, .{ .x = 0, .y = 1, .z = 0, .scalar = 1 });
        try hex.appendVertex(gpa, .{ .x = 0, .y = 0, .z = 1, .scalar = 1 });
        try hex.appendVertex(gpa, .{ .x = 1, .y = 0, .z = 1, .scalar = 2 });
        try hex.appendVertex(gpa, .{ .x = 1, .y = 1, .z = 1, .scalar = 3 });
        try hex.appendVertex(gpa, .{ .x = 0, .y = 1, .z = 1, .scalar = 2 });
        try hex.appendCell(gpa, .hexahedron, &.{ 0, 1, 2, 3, 4, 5, 6, 7 });

        const oblique = Plane{ .a = 1.0, .b = 1.0, .c = 1.0, .d = -1.5 };
        var res = try sliceMesh(gpa, &hex, oblique, .{});
        defer res.deinit(gpa);

        try std.testing.expectEqual(@as(usize, 6), res.stats.intersection_points);
        try std.testing.expectEqual(@as(usize, 1), res.stats.intersection_segments);
        try std.testing.expectEqual(soa.CellType.polygon, res.mesh.cell_types.items[0]);
        for (0..6) |i| {
            const sum = res.mesh.xs()[i] + res.mesh.ys()[i] + res.mesh.zs()[i];
            try std.testing.expectApproxEqAbs(@as(f32, 1.5), sum, 1e-5);
            try std.testing.expectApproxEqAbs(@as(f32, 1.5), res.mesh.scalars()[i], 1e-5);
        }
    }

    // Wedge + pyramid + quad + pixel + triangle_strip + line + concave grazing quad.
    {
        var mesh: soa.SoaMesh = .{ .has_scalar = false };
        defer mesh.deinit(gpa);

        // Wedge vertices 0..5 (z = 0 and z = 1).
        try mesh.appendVertex(gpa, .{ .x = 0, .y = 0, .z = 0 });
        try mesh.appendVertex(gpa, .{ .x = 1, .y = 0, .z = 0 });
        try mesh.appendVertex(gpa, .{ .x = 0, .y = 1, .z = 0 });
        try mesh.appendVertex(gpa, .{ .x = 0, .y = 0, .z = 1 });
        try mesh.appendVertex(gpa, .{ .x = 1, .y = 0, .z = 1 });
        try mesh.appendVertex(gpa, .{ .x = 0, .y = 1, .z = 1 });
        try mesh.appendCell(gpa, .wedge, &.{ 0, 1, 2, 3, 4, 5 });

        // Pyramid vertices 6..10.
        try mesh.appendVertex(gpa, .{ .x = 2, .y = 0, .z = 0 });
        try mesh.appendVertex(gpa, .{ .x = 3, .y = 0, .z = 0 });
        try mesh.appendVertex(gpa, .{ .x = 3, .y = 1, .z = 0 });
        try mesh.appendVertex(gpa, .{ .x = 2, .y = 1, .z = 0 });
        try mesh.appendVertex(gpa, .{ .x = 2.5, .y = 0.5, .z = 1 });
        try mesh.appendCell(gpa, .pyramid, &.{ 6, 7, 8, 9, 10 });

        // Triangle strip (2 triangles -> 2 line segments at z = 0.5).
        try mesh.appendVertex(gpa, .{ .x = 4, .y = 0, .z = 0 });
        try mesh.appendVertex(gpa, .{ .x = 4, .y = 1, .z = 1 });
        try mesh.appendVertex(gpa, .{ .x = 5, .y = 0, .z = 0 });
        try mesh.appendVertex(gpa, .{ .x = 5, .y = 1, .z = 1 });
        try mesh.appendCell(gpa, .triangle_strip, &.{ 11, 12, 13, 14 });

        // Line crossing z = 0.5 -> 1 vertex cell.
        try mesh.appendCell(gpa, .line, &.{ 11, 12 });

        // Concave quad with grazing vertex at z = 0.5: (6,0,0.5), (7,0,0), (6.5,0.5,1), (6,1,0).
        try mesh.appendVertex(gpa, .{ .x = 6.0, .y = 0.0, .z = 0.5 });
        try mesh.appendVertex(gpa, .{ .x = 7.0, .y = 0.0, .z = 0.0 });
        try mesh.appendVertex(gpa, .{ .x = 6.5, .y = 0.5, .z = 1.0 });
        try mesh.appendVertex(gpa, .{ .x = 6.0, .y = 1.0, .z = 0.0 });
        try mesh.appendCell(gpa, .quad, &.{ 15, 16, 17, 18 });

        var res = try sliceMesh(gpa, &mesh, Plane.fromAxisPos(.z, 0.5), .{});
        defer res.deinit(gpa);

        // Expect: 1 wedge tri + 1 pyramid quad + 2 strip lines + 1 vertex + 1 concave quad line = 6 cells.
        try std.testing.expectEqual(@as(usize, 6), res.stats.intersection_segments);
        try std.testing.expectEqual(soa.CellType.triangle, res.mesh.cell_types.items[0]);
        try std.testing.expectEqual(soa.CellType.polygon, res.mesh.cell_types.items[1]);
        try std.testing.expectEqual(soa.CellType.line, res.mesh.cell_types.items[2]);
        try std.testing.expectEqual(soa.CellType.line, res.mesh.cell_types.items[3]);
        try std.testing.expectEqual(soa.CellType.vertex, res.mesh.cell_types.items[4]);
        try std.testing.expectEqual(soa.CellType.line, res.mesh.cell_types.items[5]);
    }
}

test "slice carries point and cell scalar fields and projects the active cell scalar" {
    const gpa = std.testing.allocator;

    // Two unit voxels side by side along X: [0,1] and [1,2], vertex id = x + 3 * (y + 2 * z).
    var mesh: soa.SoaMesh = .{ .has_scalar = false };
    defer mesh.deinit(gpa);
    for (0..2) |z| {
        for (0..2) |y| {
            for (0..3) |x| {
                try mesh.appendVertex(gpa, .{
                    .x = @floatFromInt(x),
                    .y = @floatFromInt(y),
                    .z = @floatFromInt(z),
                });
            }
        }
    }
    const vid = struct {
        fn f(x: u32, y: u32, z: u32) u32 {
            return x + 3 * (y + 2 * z);
        }
    }.f;
    for ([_]u32{ 0, 1 }) |x0| {
        try mesh.appendCell(gpa, .voxel, &.{
            vid(x0, 0, 0), vid(x0 + 1, 0, 0), vid(x0, 1, 0), vid(x0 + 1, 1, 0),
            vid(x0, 0, 1), vid(x0 + 1, 0, 1), vid(x0, 1, 1), vid(x0 + 1, 1, 1),
        });
    }

    var point_vals: [12]f32 = undefined;
    for (&point_vals, 0..) |*v, i| v.* = mesh.zs()[i] * 100.0 + mesh.xs()[i];
    const point_idx = try mesh.addScalarField(gpa, .point, "temp", &point_vals);
    const cell_idx = try mesh.addScalarField(gpa, .cell, "pressure", &.{ 10.0, 20.0 });

    // Without an active scalar: fields are copied in order, Vertex.scalar is not enabled.
    {
        var res = try sliceMesh(gpa, &mesh, Plane.fromAxisPos(.z, 0.5), .{});
        defer res.deinit(gpa);

        try std.testing.expect(!res.mesh.has_scalar);
        try std.testing.expectEqual(@as(usize, 2), res.mesh.cellCount());
        try std.testing.expectEqual(@as(usize, 8), res.mesh.vertexCount());
        try std.testing.expectEqual(@as(usize, 2), res.mesh.scalar_fields.fieldCount());

        const pf = res.mesh.scalar_fields.get(point_idx).?;
        try std.testing.expectEqual(soa.ScalarDomain.point, pf.domain);
        try std.testing.expectEqualStrings("temp", pf.name);
        for (pf.values, 0..) |v, i| {
            try std.testing.expectApproxEqAbs(50.0 + res.mesh.xs()[i], v, 1e-4);
        }

        const cf = res.mesh.scalar_fields.get(cell_idx).?;
        try std.testing.expectEqual(soa.ScalarDomain.cell, cf.domain);
        try std.testing.expectEqualSlices(f32, &.{ 10.0, 20.0 }, cf.values);
        try std.testing.expectEqual(@as(f32, 10.0), cf.range.min);
        try std.testing.expectEqual(@as(f32, 20.0), cf.range.max);
    }

    // Active cell scalar: every vertex of each cut polygon takes its source cell value.
    {
        var res = try sliceMesh(gpa, &mesh, Plane.fromAxisPos(.z, 0.5), .{ .active_scalar = cell_idx });
        defer res.deinit(gpa);

        try std.testing.expect(res.mesh.has_scalar);
        for (0..res.mesh.cellCount()) |ci| {
            const expected = res.mesh.scalar_fields.get(cell_idx).?.values[ci];
            for (res.mesh.cellIndices(ci)) |vi| {
                try std.testing.expectEqual(expected, res.mesh.scalars()[vi]);
            }
        }
        try std.testing.expectEqual(@as(f32, 10.0), res.stats.scalar_range.min);
        try std.testing.expectEqual(@as(f32, 20.0), res.stats.scalar_range.max);
    }

    // Active point scalar on the slice; an out-of-range index is ignored.
    {
        var res = try sliceMesh(gpa, &mesh, Plane.fromAxisPos(.z, 0.5), .{ .active_scalar = point_idx });
        defer res.deinit(gpa);
        try std.testing.expect(res.mesh.has_scalar);
        try std.testing.expectApproxEqAbs(@as(f32, 50.0), res.stats.scalar_range.min, 1e-4);
        try std.testing.expectApproxEqAbs(@as(f32, 52.0), res.stats.scalar_range.max, 1e-4);

        var ignored = try sliceMesh(gpa, &mesh, Plane.fromAxisPos(.z, 0.5), .{ .active_scalar = 99 });
        defer ignored.deinit(gpa);
        try std.testing.expect(!ignored.mesh.has_scalar);
    }
}

test "point-cloud slab carries point fields and leaves cell fields empty" {
    const gpa = std.testing.allocator;
    var cloud = soa.SoaMesh.empty;
    defer cloud.deinit(gpa);
    try cloud.appendVertex(gpa, .{ .x = 0.0, .y = 0.0, .z = 0.0 });
    try cloud.appendVertex(gpa, .{ .x = 5.0, .y = 1.0, .z = 0.0 });
    try cloud.appendVertex(gpa, .{ .x = 10.0, .y = 2.0, .z = 0.0 });
    const idx = try cloud.addScalarField(gpa, .point, "id", &.{ 1.0, 2.0, 3.0 });
    _ = try cloud.addScalarField(gpa, .cell, "empty", &.{});

    var res = try sliceMesh(gpa, &cloud, Plane.fromAxisPos(.x, 5.0), .{ .active_scalar = idx });
    defer res.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 1), res.mesh.vertexCount());
    try std.testing.expectEqual(@as(usize, 2), res.mesh.scalar_fields.fieldCount());
    try std.testing.expectEqualSlices(f32, &.{2.0}, res.mesh.scalar_fields.get(idx).?.values);
    try std.testing.expectEqual(@as(usize, 0), res.mesh.scalar_fields.get(1).?.values.len);
    try std.testing.expect(res.mesh.has_scalar);
    try std.testing.expectEqualSlices(f32, &.{2.0}, res.mesh.scalars());
}
