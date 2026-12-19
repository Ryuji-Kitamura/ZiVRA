//! Immutable reference-counted mesh wrappers and non-destructive scalar
//! projection for `015-fast-playback` (FR-010, FR-011).
//!
//! Once constructed via `SharedMesh.createFromMesh`, the embedded `SoaMesh`,
//! precomputed normals, and indices are strictly immutable so the LRU cache,
//! worker thread, and UI thread can share them without `cloneSoaMesh`.

const std = @import("std");
const soa = @import("data").soa_mesh;

var next_topology_id: std.atomic.Value(u64) = .init(1);

fn allocTopologyId() u64 {
    return next_topology_id.fetchAdd(1, .monotonic);
}

/// Atomic reference-counted triangle index buffer with a unique `topology_id`
/// for safe static-cell reuse across consecutive timesteps.
pub const SharedIndexBuffer = struct {
    ref_count: std.atomic.Value(u32),
    gpa: std.mem.Allocator,
    topology_id: u64,
    indices: []u32,

    /// Takes ownership of `indices` (allocated with `gpa`).
    pub fn create(gpa: std.mem.Allocator, indices: []u32) !*SharedIndexBuffer {
        const self = try gpa.create(SharedIndexBuffer);
        self.* = .{
            .ref_count = .init(1),
            .gpa = gpa,
            .topology_id = allocTopologyId(),
            .indices = indices,
        };
        return self;
    }

    pub fn retain(self: *SharedIndexBuffer) *SharedIndexBuffer {
        _ = self.ref_count.fetchAdd(1, .monotonic);
        return self;
    }

    pub fn release(self: *SharedIndexBuffer) void {
        if (self.ref_count.fetchSub(1, .acq_rel) == 1) {
            const gpa = self.gpa;
            if (self.indices.len > 0) gpa.free(self.indices);
            gpa.destroy(self);
        }
    }
};

/// Returns `true` iff `mesh` has at least one cell, `cell_connectivity.len == cell_count * 3`,
/// and every cell is `.triangle` with cumulative offset `3 * (i + 1)`.
pub fn isAllTriangles(mesh: *const soa.SoaMesh) bool {
    const c_count = mesh.cellCount();
    if (c_count == 0) return false;
    if (mesh.cell_connectivity.items.len != c_count * 3) return false;
    if (mesh.cell_types.items.len != c_count or mesh.cell_offsets.items.len != c_count) return false;
    for (mesh.cell_types.items, mesh.cell_offsets.items, 0..) |ct, off, i| {
        if (ct != .triangle) return false;
        if (off != (i + 1) * 3) return false;
    }
    return true;
}

/// Exact structural equality check for cell topology (NEVER hash-only).
/// Performs fast count rejection before full `std.mem.eql` comparison.
pub fn cellsEqual(
    a: *const soa.SoaMesh,
    b: *const soa.SoaMesh,
    a_all_tris: bool,
    b_all_tris: bool,
) bool {
    if (a.vertexCount() != b.vertexCount()) return false;
    if (a.cellCount() != b.cellCount()) return false;
    if (a.cell_connectivity.items.len != b.cell_connectivity.items.len) return false;
    if (a.cellCount() == 0) return true;

    if (a_all_tris and b_all_tris) {
        std.debug.assert(a.cell_connectivity.items.len == a.cellCount() * 3);
        return std.mem.eql(u32, a.cell_connectivity.items, b.cell_connectivity.items);
    }
    return std.mem.eql(soa.CellType, a.cell_types.items, b.cell_types.items) and
        std.mem.eql(u32, a.cell_offsets.items, b.cell_offsets.items) and
        std.mem.eql(u32, a.cell_connectivity.items, b.cell_connectivity.items);
}

fn estimateSharedBytes(
    mesh: *const soa.SoaMesh,
    normals: []const [3]f32,
    tri_indices: []const u32,
    explicit_lines: []const u32,
) usize {
    var total: usize = 0;
    total += mesh.vertexCount() * @sizeOf(soa.Vertex);
    total += mesh.cell_types.items.len * @sizeOf(soa.CellType);
    total += mesh.cell_offsets.items.len * @sizeOf(u32);
    total += mesh.cell_connectivity.items.len * @sizeOf(u32);
    for (mesh.scalar_fields.fields.items) |f| {
        total += f.name.len;
        total += f.values.len * @sizeOf(f32);
    }
    total += normals.len * @sizeOf([3]f32);
    total += tri_indices.len * @sizeOf(u32);
    total += explicit_lines.len * @sizeOf(u32);
    return total;
}

/// Strictly immutable, atomic reference-counted mesh bundle shared across
/// `StepLruCache`, the Studio worker, and UI commit payloads.
pub const SharedMesh = struct {
    ref_count: std.atomic.Value(u32),
    gpa: std.mem.Allocator,
    mesh: soa.SoaMesh,
    all_triangles: bool,
    raw_bbox: soa.BoundingBox,
    default_scalar_range: soa.ScalarRange,
    normals: [][3]f32,
    tri_indices: *SharedIndexBuffer,
    explicit_line_indices: []u32,
    approx_bytes: usize,

    /// Builds a `SharedMesh` from `owned_mesh`. On success, `owned_mesh` is moved
    /// into the returned handle and reset to `.empty`; on error, `owned_mesh` remains
    /// owned by the caller.
    ///
    /// When `prev_for_reuse` is non-null and its cell topology matches byte-for-byte,
    /// its `SharedIndexBuffer` is retained and reused (skipping triangulation).
    pub fn createFromMesh(
        gpa: std.mem.Allocator,
        owned_mesh: *soa.SoaMesh,
        prev_for_reuse: ?*const SharedMesh,
    ) !*SharedMesh {
        const all_tris = isAllTriangles(owned_mesh);

        var tri_buf: *SharedIndexBuffer = undefined;
        var tri_reused = false;
        if (prev_for_reuse) |prev| {
            if (cellsEqual(&prev.mesh, owned_mesh, prev.all_triangles, all_tris)) {
                tri_buf = prev.tri_indices.retain();
                tri_reused = true;
            }
        }
        if (!tri_reused) {
            const extracted = try owned_mesh.extractRenderTriangles(gpa);
            errdefer gpa.free(extracted);
            tri_buf = try SharedIndexBuffer.create(gpa, extracted);
        }
        errdefer tri_buf.release();

        const normals = try owned_mesh.computeVertexNormalsWithTriangles(gpa, tri_buf.indices);
        errdefer gpa.free(normals);

        const line_indices = try owned_mesh.extractRenderLines(gpa, .explicit_lines_only);
        errdefer gpa.free(line_indices);

        const self = try gpa.create(SharedMesh);
        const bbox = owned_mesh.computeBoundingBox();
        const sc_range = owned_mesh.computeScalarRange();
        const bytes = estimateSharedBytes(owned_mesh, normals, tri_buf.indices, line_indices);

        self.* = .{
            .ref_count = .init(1),
            .gpa = gpa,
            .mesh = owned_mesh.*,
            .all_triangles = all_tris,
            .raw_bbox = bbox,
            .default_scalar_range = sc_range,
            .normals = normals,
            .tri_indices = tri_buf,
            .explicit_line_indices = line_indices,
            .approx_bytes = bytes,
        };
        owned_mesh.* = .empty;
        return self;
    }

    pub fn retain(self: *SharedMesh) *SharedMesh {
        _ = self.ref_count.fetchAdd(1, .monotonic);
        return self;
    }

    pub fn release(self: *SharedMesh) void {
        if (self.ref_count.fetchSub(1, .acq_rel) == 1) {
            const gpa = self.gpa;
            self.tri_indices.release();
            if (self.normals.len > 0) gpa.free(self.normals);
            if (self.explicit_line_indices.len > 0) gpa.free(self.explicit_line_indices);
            self.mesh.deinit(gpa);
            gpa.destroy(self);
        }
    }
};

fn computeSliceScalarRange(values: []const f32) soa.ScalarRange {
    if (values.len == 0) return .{ .min = 0.0, .max = 1.0 };
    var min_v: f32 = std.math.inf(f32);
    var max_v: f32 = -std.math.inf(f32);
    var found = false;
    for (values) |v| {
        if (!std.math.isFinite(v)) continue;
        if (!found) {
            min_v = v;
            max_v = v;
            found = true;
        } else {
            min_v = @min(min_v, v);
            max_v = @max(max_v, v);
        }
    }
    if (!found) return .{ .min = 0.0, .max = 1.0 };
    return .{ .min = min_v, .max = max_v };
}

/// Non-destructive view of the active scalar array for a `SharedMesh`.
///
/// - `null` (parser default) and `.point` fields borrow straight from `SharedMesh` (0 copies).
/// - `.cell` fields allocate an independent vertex-averaged array owned by `owned_cell_avg`.
pub const ScalarProjection = struct {
    values: []const f32 = &.{},
    owned_cell_avg: ?[]f32 = null,
    range: soa.ScalarRange = .{ .min = 0.0, .max = 1.0 },
    has_scalar: bool = false,

    pub fn deinit(self: *ScalarProjection, gpa: std.mem.Allocator) void {
        if (self.owned_cell_avg) |buf| {
            gpa.free(buf);
            self.owned_cell_avg = null;
        }
        self.values = &.{};
    }

    pub fn project(
        gpa: std.mem.Allocator,
        shared: *const SharedMesh,
        field_idx: ?usize,
    ) !ScalarProjection {
        const mesh = &shared.mesh;
        const idx = field_idx orelse {
            return .{
                .values = mesh.scalars(),
                .owned_cell_avg = null,
                .range = shared.default_scalar_range,
                .has_scalar = mesh.has_scalar,
            };
        };
        const field = mesh.scalar_fields.get(idx) orelse {
            return .{
                .values = mesh.scalars(),
                .owned_cell_avg = null,
                .range = shared.default_scalar_range,
                .has_scalar = mesh.has_scalar,
            };
        };
        if (field.values.len != mesh.domainLength(field.domain)) {
            return .{
                .values = mesh.scalars(),
                .owned_cell_avg = null,
                .range = shared.default_scalar_range,
                .has_scalar = mesh.has_scalar,
            };
        }

        switch (field.domain) {
            .point => return .{
                .values = field.values,
                .owned_cell_avg = null,
                .range = field.range,
                .has_scalar = true,
            },
            .cell => {
                const v_count = mesh.vertexCount();
                const out = try gpa.alloc(f32, v_count);
                errdefer gpa.free(out);
                const sums = try gpa.alloc(f64, v_count);
                defer gpa.free(sums);
                const counts = try gpa.alloc(u32, v_count);
                defer gpa.free(counts);
                @memset(sums, 0.0);
                @memset(counts, 0);

                for (field.values, 0..) |value, ci| {
                    if (!std.math.isFinite(value)) continue;
                    for (mesh.cellIndices(ci)) |vi| {
                        if (vi >= v_count) continue;
                        sums[vi] += value;
                        counts[vi] += 1;
                    }
                }
                for (out, sums, counts) |*s, sum, count| {
                    s.* = if (count == 0)
                        field.range.min
                    else
                        @floatCast(sum / @as(f64, @floatFromInt(count)));
                }
                return .{
                    .values = out,
                    .owned_cell_avg = out,
                    .range = computeSliceScalarRange(out),
                    .has_scalar = true,
                };
            },
        }
    }
};

// ---------------------------------------------------------------------------
// Unit tests
// ---------------------------------------------------------------------------

fn makeTestTriMesh(gpa: std.mem.Allocator, z_offset: f32, second_tri: [3]u32) !soa.SoaMesh {
    var m = soa.SoaMesh.empty;
    errdefer m.deinit(gpa);
    try m.appendVertex(gpa, .{ .x = 0.0, .y = 0.0, .z = z_offset, .scalar = 1.0 });
    try m.appendVertex(gpa, .{ .x = 1.0, .y = 0.0, .z = z_offset, .scalar = 2.0 });
    try m.appendVertex(gpa, .{ .x = 1.0, .y = 1.0, .z = z_offset, .scalar = 3.0 });
    try m.appendVertex(gpa, .{ .x = 0.0, .y = 1.0, .z = z_offset, .scalar = 4.0 });
    try m.appendCell(gpa, .triangle, &.{ 0, 1, 2 });
    try m.appendCell(gpa, .triangle, &second_tri);
    m.has_scalar = true;
    _ = try m.addScalarField(gpa, .point, "temp", &.{ 10.0, 20.0, 30.0, 40.0 });
    _ = try m.addScalarField(gpa, .cell, "pressure", &.{ 100.0, 200.0 });
    return m;
}

test "015 FR-010/FR-011: SharedMesh reuses SharedIndexBuffer on exact cell match and rejects differing connectivity" {
    const gpa = std.testing.allocator;

    var m1 = try makeTestTriMesh(gpa, 0.0, .{ 0, 2, 3 });
    defer m1.deinit(gpa);
    const s1 = try SharedMesh.createFromMesh(gpa, &m1, null);
    defer s1.release();
    try std.testing.expect(s1.all_triangles);
    try std.testing.expectEqual(@as(usize, 0), m1.vertexCount()); // moved out

    // Same topology, different vertex coordinates -> reuses exact SharedIndexBuffer!
    var m2 = try makeTestTriMesh(gpa, 5.0, .{ 0, 2, 3 });
    defer m2.deinit(gpa);
    const s2 = try SharedMesh.createFromMesh(gpa, &m2, s1);
    defer s2.release();
    try std.testing.expectEqual(s1.tri_indices, s2.tri_indices);
    try std.testing.expectEqual(s1.tri_indices.topology_id, s2.tri_indices.topology_id);
    try std.testing.expectEqual(@as(u32, 2), s1.tri_indices.ref_count.load(.acquire));

    // Same vertex/cell/connectivity lengths, different diagonal -> MUST NOT reuse!
    var m3 = try makeTestTriMesh(gpa, 5.0, .{ 1, 3, 2 });
    defer m3.deinit(gpa);
    const s3 = try SharedMesh.createFromMesh(gpa, &m3, s1);
    defer s3.release();
    try std.testing.expect(s1.tri_indices != s3.tri_indices);
    try std.testing.expect(s1.tri_indices.topology_id != s3.tri_indices.topology_id);
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 2, 1, 3, 2 }, s3.tri_indices.indices);
}

test "015 FR-010: ScalarProjection is zero-copy for default/point and non-destructive for cell" {
    const gpa = std.testing.allocator;
    const ds = @import("dataset_sequence.zig");

    var m = try makeTestTriMesh(gpa, 0.0, .{ 0, 2, 3 });
    defer m.deinit(gpa);
    const shared = try SharedMesh.createFromMesh(gpa, &m, null);
    defer shared.release();

    // Default (null): borrows mesh.scalars().
    var p_def = try ScalarProjection.project(gpa, shared, null);
    defer p_def.deinit(gpa);
    try std.testing.expect(p_def.owned_cell_avg == null);
    try std.testing.expectEqual(shared.mesh.scalars().ptr, p_def.values.ptr);
    try std.testing.expect(p_def.has_scalar);

    // Point field (index 0): zero-copy borrow of field.values.
    var p_pt = try ScalarProjection.project(gpa, shared, 0);
    defer p_pt.deinit(gpa);
    try std.testing.expect(p_pt.owned_cell_avg == null);
    try std.testing.expectEqual(shared.mesh.scalar_fields.get(0).?.values.ptr, p_pt.values.ptr);
    try std.testing.expectEqualSlices(f32, &.{ 10, 20, 30, 40 }, p_pt.values);

    // Cell field (index 1): matches applyActiveScalar without mutating shared.mesh.scalars().
    var p_cell = try ScalarProjection.project(gpa, shared, 1);
    defer p_cell.deinit(gpa);
    try std.testing.expect(p_cell.owned_cell_avg != null);
    try std.testing.expectEqualSlices(f32, &.{ 1, 2, 3, 4 }, shared.mesh.scalars());

    var ref = try makeTestTriMesh(gpa, 0.0, .{ 0, 2, 3 });
    defer ref.deinit(gpa);
    _ = try ds.applyActiveScalar(gpa, &ref, 1);
    try std.testing.expectEqualSlices(f32, ref.scalars(), p_cell.values);

    // Out-of-range index falls back to default without failing.
    var p_oor = try ScalarProjection.project(gpa, shared, 99);
    defer p_oor.deinit(gpa);
    try std.testing.expectEqual(shared.mesh.scalars().ptr, p_oor.values.ptr);
}
