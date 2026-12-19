//! Structure-of-Arrays (SoA) mesh storage with SIMD bounding-box and scalar-range
//! reduction and VTK cell triangulation.

const std = @import("std");

/// Single mesh vertex stored in Structure-of-Arrays layout via `std.MultiArrayList`.
pub const Vertex = struct {
    x: f32,
    y: f32,
    z: f32,
    scalar: f32 = 0.0,
};

/// Axis-aligned 3D bounding box.
pub const BoundingBox = struct {
    min: [3]f32,
    max: [3]f32,

    pub const empty: BoundingBox = .{
        .min = .{ std.math.inf(f32), std.math.inf(f32), std.math.inf(f32) },
        .max = .{ -std.math.inf(f32), -std.math.inf(f32), -std.math.inf(f32) },
    };

    /// Returns true if the bounding box represents a non-empty, finite or ordered range.
    pub fn isValid(self: BoundingBox) bool {
        return self.min[0] <= self.max[0] and
            self.min[1] <= self.max[1] and
            self.min[2] <= self.max[2];
    }

    /// Expands the bounding box to include the given point.
    pub fn include(self: *BoundingBox, x: f32, y: f32, z: f32) void {
        self.min[0] = @min(self.min[0], x);
        self.min[1] = @min(self.min[1], y);
        self.min[2] = @min(self.min[2], z);
        self.max[0] = @max(self.max[0], x);
        self.max[1] = @max(self.max[1], y);
        self.max[2] = @max(self.max[2], z);
    }

    /// Returns the midpoint of the bounding box, or `{ 0, 0, 0 }` if invalid or non-finite.
    pub fn center(self: BoundingBox) [3]f32 {
        if (!self.isValid()) return .{ 0.0, 0.0, 0.0 };
        const cx = (self.min[0] + self.max[0]) * 0.5;
        const cy = (self.min[1] + self.max[1]) * 0.5;
        const cz = (self.min[2] + self.max[2]) * 0.5;
        if (!std.math.isFinite(cx) or !std.math.isFinite(cy) or !std.math.isFinite(cz)) {
            return .{ 0.0, 0.0, 0.0 };
        }
        return .{ cx, cy, cz };
    }

    /// Returns the size of the bounding box along each axis, or `{ 0, 0, 0 }` if invalid.
    pub fn extent(self: BoundingBox) [3]f32 {
        if (!self.isValid()) return .{ 0.0, 0.0, 0.0 };
        return .{
            self.max[0] - self.min[0],
            self.max[1] - self.min[1],
            self.max[2] - self.min[2],
        };
    }

    /// Returns the Euclidean diagonal length of the bounding box,
    /// or `1.0` if invalid, non-finite, or zero-extent.
    pub fn diagonal(self: BoundingBox) f32 {
        if (!self.isValid()) return 1.0;
        const ext = self.extent();
        if (!std.math.isFinite(ext[0]) or !std.math.isFinite(ext[1]) or !std.math.isFinite(ext[2])) {
            return 1.0;
        }
        const diag = @sqrt(ext[0] * ext[0] + ext[1] * ext[1] + ext[2] * ext[2]);
        if (!std.math.isFinite(diag) or diag <= 0.0) return 1.0;
        return diag;
    }
};

/// Minimum and maximum scalar values across a mesh.
pub const ScalarRange = struct {
    min: f32,
    max: f32,
};

/// VTK cell type identifiers.
pub const CellType = enum(u8) {
    unknown = 0,
    vertex = 1,
    poly_vertex = 2,
    line = 3,
    poly_line = 4,
    triangle = 5,
    triangle_strip = 6,
    polygon = 7,
    pixel = 8,
    quad = 9,
    tetra = 10,
    voxel = 11,
    hexahedron = 12,
    wedge = 13,
    pyramid = 14,

    /// Converts a raw VTK integer cell type ID into `CellType`.
    pub fn fromVtkId(id: i32) CellType {
        return switch (id) {
            1 => .vertex,
            2 => .poly_vertex,
            3 => .line,
            4 => .poly_line,
            5 => .triangle,
            6 => .triangle_strip,
            7 => .polygon,
            8 => .pixel,
            9 => .quad,
            10 => .tetra,
            11 => .voxel,
            12 => .hexahedron,
            13 => .wedge,
            14 => .pyramid,
            else => .unknown,
        };
    }
};

/// Line index extraction mode for `SoaMesh.extractRenderLines`.
pub const LineExtractMode = enum {
    /// Only explicit `line` / `poly_line` cells, emitted in cell order (`LINES` / `POLY_LINE` data).
    explicit_lines_only,
    /// Every unique edge of every cell (wireframe), deduplicated and sorted by `(min, max)` vertex pair.
    all_edges,
};

/// Attribute domain of a named scalar array.
pub const ScalarDomain = enum {
    /// `POINT_DATA`: one value per vertex.
    point,
    /// `CELL_DATA`: one value per cell.
    cell,
};

/// Named scalar array owned by a `ScalarFieldCatalog`.
pub const ScalarField = struct {
    domain: ScalarDomain,
    /// Owned, non-empty, at most `ScalarFieldCatalog.max_name_len` bytes.
    name: []const u8,
    /// Owned contiguous values; length matches the domain element count of the owning mesh.
    values: []f32,
    /// Cached range; `{ 0, 0 }` when `values` is empty or holds no ordered values.
    range: ScalarRange,
};

/// Collection of multiple named `POINT_DATA` / `CELL_DATA` scalar arrays.
/// The same name may appear once per domain (e.g. `point:temp` and `cell:temp`).
pub const ScalarFieldCatalog = struct {
    fields: std.ArrayList(ScalarField) = .empty,

    pub const empty: ScalarFieldCatalog = .{};
    pub const max_name_len: usize = 128;

    /// Frees every field name and value buffer.
    pub fn deinit(self: *ScalarFieldCatalog, gpa: std.mem.Allocator) void {
        for (self.fields.items) |field| {
            gpa.free(field.name);
            gpa.free(field.values);
        }
        self.fields.deinit(gpa);
        self.* = .empty;
    }

    /// Returns the number of registered fields.
    pub fn fieldCount(self: *const ScalarFieldCatalog) usize {
        return self.fields.items.len;
    }

    /// Returns a copy of the field descriptor at `field_idx`, or `null` if out of range.
    /// The returned slices stay valid until the catalog is deinitialized.
    pub fn get(self: *const ScalarFieldCatalog, field_idx: usize) ?ScalarField {
        if (field_idx >= self.fields.items.len) return null;
        return self.fields.items[field_idx];
    }

    /// Returns the index of the field with `domain` and `name`, or `null`.
    pub fn findIndex(self: *const ScalarFieldCatalog, domain: ScalarDomain, name: []const u8) ?usize {
        for (self.fields.items, 0..) |field, i| {
            if (field.domain == domain and std.mem.eql(u8, field.name, name)) return i;
        }
        return null;
    }

    /// Copies `values` and registers a new field, returning its index.
    /// Does not check the length against a mesh; use `SoaMesh.addScalarField` for that.
    pub fn addField(
        self: *ScalarFieldCatalog,
        gpa: std.mem.Allocator,
        domain: ScalarDomain,
        name: []const u8,
        values: []const f32,
    ) !usize {
        try self.validateNewName(domain, name);
        const owned_values = try gpa.dupe(f32, values);
        errdefer gpa.free(owned_values);
        return self.registerOwned(gpa, domain, name, owned_values);
    }

    /// Registers a field taking ownership of `values` (allocated with `gpa`), returning its index.
    /// On error, ownership of `values` stays with the caller.
    pub fn addFieldOwned(
        self: *ScalarFieldCatalog,
        gpa: std.mem.Allocator,
        domain: ScalarDomain,
        name: []const u8,
        values: []f32,
    ) !usize {
        try self.validateNewName(domain, name);
        return self.registerOwned(gpa, domain, name, values);
    }

    /// Registers `<base_name>_mag` holding the Euclidean magnitude of each `num_components`-wide tuple.
    pub fn addVectorMagnitude(
        self: *ScalarFieldCatalog,
        gpa: std.mem.Allocator,
        domain: ScalarDomain,
        base_name: []const u8,
        components: []const f32,
        num_components: usize,
    ) !usize {
        if (num_components == 0 or components.len % num_components != 0) {
            return error.InvalidComponentCount;
        }
        const mag_name = try std.fmt.allocPrint(gpa, "{s}_mag", .{base_name});
        defer gpa.free(mag_name);
        try self.validateNewName(domain, mag_name);

        const tuple_count = components.len / num_components;
        const mags = try gpa.alloc(f32, tuple_count);
        errdefer gpa.free(mags);
        for (mags, 0..) |*m, t| {
            var sum_sq: f32 = 0.0;
            for (components[t * num_components ..][0..num_components]) |c| {
                sum_sq += c * c;
            }
            m.* = @sqrt(sum_sq);
        }
        return self.registerOwned(gpa, domain, mag_name, mags);
    }

    /// Recomputes the cached range of `field_idx` after its values were modified in place.
    pub fn recomputeRange(self: *ScalarFieldCatalog, field_idx: usize) void {
        if (field_idx >= self.fields.items.len) return;
        const field = &self.fields.items[field_idx];
        field.range = computeFieldRange(field.values);
    }

    fn validateNewName(self: *const ScalarFieldCatalog, domain: ScalarDomain, name: []const u8) !void {
        if (name.len == 0 or name.len > max_name_len) return error.InvalidScalarName;
        if (self.findIndex(domain, name) != null) return error.DuplicateScalarField;
    }

    fn registerOwned(
        self: *ScalarFieldCatalog,
        gpa: std.mem.Allocator,
        domain: ScalarDomain,
        name: []const u8,
        owned_values: []f32,
    ) !usize {
        try self.fields.ensureUnusedCapacity(gpa, 1);
        const owned_name = try gpa.dupe(u8, name);
        self.fields.appendAssumeCapacity(.{
            .domain = domain,
            .name = owned_name,
            .values = owned_values,
            .range = computeFieldRange(owned_values),
        });
        return self.fields.items.len - 1;
    }
};

/// Structure-of-Arrays mesh containing vertex coordinates, scalar attribute, and CSR-style cell topology.
pub const SoaMesh = struct {
    vertices: std.MultiArrayList(Vertex) = .empty,
    /// Cumulative end offset of each cell in `cell_connectivity`.
    cell_offsets: std.ArrayList(u32) = .empty,
    cell_connectivity: std.ArrayList(u32) = .empty,
    cell_types: std.ArrayList(CellType) = .empty,
    has_scalar: bool = false,
    /// Named `POINT_DATA` / `CELL_DATA` scalar arrays, independent of `Vertex.scalar`.
    scalar_fields: ScalarFieldCatalog = .empty,

    pub const empty: SoaMesh = .{};

    /// Releases all backing buffers.
    pub fn deinit(self: *SoaMesh, gpa: std.mem.Allocator) void {
        self.scalar_fields.deinit(gpa);
        self.vertices.deinit(gpa);
        self.cell_offsets.deinit(gpa);
        self.cell_connectivity.deinit(gpa);
        self.cell_types.deinit(gpa);
        self.* = .empty;
    }

    /// Pre-allocates capacity for at least `count` vertices.
    pub fn reserveVertices(self: *SoaMesh, gpa: std.mem.Allocator, count: usize) !void {
        try self.vertices.ensureTotalCapacity(gpa, count);
    }

    /// Pre-allocates capacity for cells and connectivity indices.
    pub fn reserveCells(
        self: *SoaMesh,
        gpa: std.mem.Allocator,
        cell_count: usize,
        conn_count: usize,
    ) !void {
        try self.cell_offsets.ensureTotalCapacity(gpa, cell_count);
        try self.cell_types.ensureTotalCapacity(gpa, cell_count);
        try self.cell_connectivity.ensureTotalCapacity(gpa, conn_count);
    }

    /// Appends a single vertex to the SoA storage.
    pub fn appendVertex(self: *SoaMesh, gpa: std.mem.Allocator, v: Vertex) !void {
        try self.vertices.append(gpa, v);
    }

    /// Appends a cell and its vertex indices atomically.
    pub fn appendCell(
        self: *SoaMesh,
        gpa: std.mem.Allocator,
        cell_type: CellType,
        indices: []const u32,
    ) !void {
        const end_offset = std.math.cast(u32, self.cell_connectivity.items.len + indices.len) orelse
            return error.ConnectivityOverflow;
        try self.cell_offsets.ensureUnusedCapacity(gpa, 1);
        try self.cell_types.ensureUnusedCapacity(gpa, 1);
        try self.cell_connectivity.ensureUnusedCapacity(gpa, indices.len);

        self.cell_connectivity.appendSliceAssumeCapacity(indices);
        self.cell_offsets.appendAssumeCapacity(end_offset);
        self.cell_types.appendAssumeCapacity(cell_type);
    }

    /// Returns the number of vertices in the mesh.
    pub fn vertexCount(self: *const SoaMesh) usize {
        return self.vertices.len;
    }

    /// Returns the number of cells in the mesh.
    pub fn cellCount(self: *const SoaMesh) usize {
        return self.cell_types.items.len;
    }

    /// Returns the vertex index slice for cell `cell_idx`.
    pub fn cellIndices(self: *const SoaMesh, cell_idx: usize) []const u32 {
        const start: usize = if (cell_idx == 0) 0 else self.cell_offsets.items[cell_idx - 1];
        const end: usize = self.cell_offsets.items[cell_idx];
        return self.cell_connectivity.items[start..end];
    }

    /// Returns the contiguous slice of vertex X coordinates.
    pub fn xs(self: *const SoaMesh) []const f32 {
        return self.vertices.slice().items(.x);
    }

    /// Returns the contiguous slice of vertex Y coordinates.
    pub fn ys(self: *const SoaMesh) []const f32 {
        return self.vertices.slice().items(.y);
    }

    /// Returns the contiguous slice of vertex Z coordinates.
    pub fn zs(self: *const SoaMesh) []const f32 {
        return self.vertices.slice().items(.z);
    }

    /// Returns the contiguous slice of vertex scalar values.
    pub fn scalars(self: *const SoaMesh) []const f32 {
        return self.vertices.slice().items(.scalar);
    }

    /// Returns a mutable slice of vertex scalar values.
    pub fn scalarsMut(self: *SoaMesh) []f32 {
        return self.vertices.slice().items(.scalar);
    }

    /// Computes the axis-aligned bounding box using 8-wide SIMD reduction.
    /// Returns `BoundingBox.empty` when the mesh has no vertices.
    pub fn computeBoundingBox(self: *const SoaMesh) BoundingBox {
        if (self.vertexCount() == 0) return .empty;
        const rx = simdMinMax(self.xs());
        const ry = simdMinMax(self.ys());
        const rz = simdMinMax(self.zs());
        return .{
            .min = .{ rx.min, ry.min, rz.min },
            .max = .{ rx.max, ry.max, rz.max },
        };
    }

    /// Computes the minimum and maximum scalar values using 8-wide SIMD reduction.
    /// Returns `{ .min = 0, .max = 0 }` when the mesh has no vertices.
    pub fn computeScalarRange(self: *const SoaMesh) ScalarRange {
        if (self.vertexCount() == 0) return .{ .min = 0.0, .max = 0.0 };
        return simdMinMax(self.scalars());
    }

    /// Triangulates all renderable surface and volumetric cells into an owned triangle index buffer.
    /// Cells with insufficient indices or out-of-bounds vertex indices are skipped safely.
    pub fn extractRenderTriangles(self: *const SoaMesh, gpa: std.mem.Allocator) ![]u32 {
        var tris: std.ArrayList(u32) = .empty;
        errdefer tris.deinit(gpa);

        const v_count = self.vertexCount();
        const c_count = self.cellCount();
        if (v_count == 0 or c_count == 0) return try tris.toOwnedSlice(gpa);

        for (0..c_count) |ci| {
            const ctype = self.cell_types.items[ci];
            const idx = self.cellIndices(ci);
            switch (ctype) {
                .triangle => {
                    if (idx.len < 3 or !indicesInBounds(idx[0..3], v_count)) continue;
                    try appendTri(&tris, gpa, idx[0], idx[1], idx[2]);
                },
                .quad => {
                    if (idx.len < 4 or !indicesInBounds(idx[0..4], v_count)) continue;
                    try appendQuad(&tris, gpa, idx[0], idx[1], idx[2], idx[3]);
                },
                .pixel => {
                    // VTK_PIXEL ordering: 0=(0,0), 1=(1,0), 2=(0,1), 3=(1,1) -> CCW perimeter 0,1,3,2.
                    if (idx.len < 4 or !indicesInBounds(idx[0..4], v_count)) continue;
                    try appendQuad(&tris, gpa, idx[0], idx[1], idx[3], idx[2]);
                },
                .polygon => {
                    if (idx.len < 3 or !indicesInBounds(idx, v_count)) continue;
                    for (1..idx.len - 1) |k| {
                        try appendTri(&tris, gpa, idx[0], idx[k], idx[k + 1]);
                    }
                },
                .triangle_strip => {
                    if (idx.len < 3 or !indicesInBounds(idx, v_count)) continue;
                    for (0..idx.len - 2) |k| {
                        if (k & 1 == 0) {
                            try appendTri(&tris, gpa, idx[k], idx[k + 1], idx[k + 2]);
                        } else {
                            try appendTri(&tris, gpa, idx[k + 1], idx[k], idx[k + 2]);
                        }
                    }
                },
                .tetra => {
                    if (idx.len < 4 or !indicesInBounds(idx[0..4], v_count)) continue;
                    try appendTri(&tris, gpa, idx[0], idx[1], idx[3]);
                    try appendTri(&tris, gpa, idx[1], idx[2], idx[3]);
                    try appendTri(&tris, gpa, idx[2], idx[0], idx[3]);
                    try appendTri(&tris, gpa, idx[0], idx[2], idx[1]);
                },
                .hexahedron => {
                    if (idx.len < 8 or !indicesInBounds(idx[0..8], v_count)) continue;
                    const hex_faces = [6][4]usize{
                        .{ 0, 4, 7, 3 }, // -x
                        .{ 1, 2, 6, 5 }, // +x
                        .{ 0, 1, 5, 4 }, // -y
                        .{ 3, 7, 6, 2 }, // +y
                        .{ 0, 3, 2, 1 }, // -z
                        .{ 4, 5, 6, 7 }, // +z
                    };
                    for (hex_faces) |f| {
                        try appendQuad(&tris, gpa, idx[f[0]], idx[f[1]], idx[f[2]], idx[f[3]]);
                    }
                },
                .voxel => {
                    if (idx.len < 8 or !indicesInBounds(idx[0..8], v_count)) continue;
                    const voxel_faces = [6][4]usize{
                        .{ 0, 4, 6, 2 }, // -x
                        .{ 1, 3, 7, 5 }, // +x
                        .{ 0, 1, 5, 4 }, // -y
                        .{ 2, 6, 7, 3 }, // +y
                        .{ 0, 2, 3, 1 }, // -z
                        .{ 4, 5, 7, 6 }, // +z
                    };
                    for (voxel_faces) |f| {
                        try appendQuad(&tris, gpa, idx[f[0]], idx[f[1]], idx[f[2]], idx[f[3]]);
                    }
                },
                .wedge => {
                    if (idx.len < 6 or !indicesInBounds(idx[0..6], v_count)) continue;
                    try appendTri(&tris, gpa, idx[0], idx[1], idx[2]);
                    try appendTri(&tris, gpa, idx[3], idx[5], idx[4]);
                    try appendQuad(&tris, gpa, idx[0], idx[3], idx[4], idx[1]);
                    try appendQuad(&tris, gpa, idx[1], idx[4], idx[5], idx[2]);
                    try appendQuad(&tris, gpa, idx[2], idx[5], idx[3], idx[0]);
                },
                .pyramid => {
                    if (idx.len < 5 or !indicesInBounds(idx[0..5], v_count)) continue;
                    try appendQuad(&tris, gpa, idx[0], idx[3], idx[2], idx[1]);
                    try appendTri(&tris, gpa, idx[0], idx[1], idx[4]);
                    try appendTri(&tris, gpa, idx[1], idx[2], idx[4]);
                    try appendTri(&tris, gpa, idx[2], idx[3], idx[4]);
                    try appendTri(&tris, gpa, idx[3], idx[0], idx[4]);
                },
                .unknown, .vertex, .poly_vertex, .line, .poly_line => {},
            }
        }

        return try tris.toOwnedSlice(gpa);
    }

    /// Extracts an owned `LINE_LIST` index buffer (pairs of vertex indices).
    ///
    /// - `.explicit_lines_only`: `line` and `poly_line` cells as consecutive segments
    ///   `(v0,v1), (v1,v2), ...` in cell order. A `line` cell with more than 2 indices is
    ///   treated as a chain as well.
    /// - `.all_edges`: unique edges of every cell (surface, volume, and line cells), each
    ///   emitted as `(min, max)` and sorted ascending by that pair. `vertex` / `poly_vertex`
    ///   cells contribute no edges.
    ///
    /// Cells with insufficient indices or out-of-bounds vertex indices are skipped safely,
    /// following the same rules as `extractRenderTriangles`.
    pub fn extractRenderLines(self: *const SoaMesh, gpa: std.mem.Allocator, mode: LineExtractMode) ![]u32 {
        return switch (mode) {
            .explicit_lines_only => try self.extractExplicitLines(gpa),
            .all_edges => try self.extractAllEdges(gpa),
        };
    }

    fn extractExplicitLines(self: *const SoaMesh, gpa: std.mem.Allocator) ![]u32 {
        var lines: std.ArrayList(u32) = .empty;
        errdefer lines.deinit(gpa);

        const v_count = self.vertexCount();
        const c_count = self.cellCount();
        if (v_count == 0 or c_count == 0) return try lines.toOwnedSlice(gpa);

        for (0..c_count) |ci| {
            switch (self.cell_types.items[ci]) {
                .line, .poly_line => {
                    const idx = self.cellIndices(ci);
                    if (idx.len < 2 or !indicesInBounds(idx, v_count)) continue;
                    for (0..idx.len - 1) |k| {
                        try lines.appendSlice(gpa, &.{ idx[k], idx[k + 1] });
                    }
                },
                else => {},
            }
        }

        return try lines.toOwnedSlice(gpa);
    }

    fn extractAllEdges(self: *const SoaMesh, gpa: std.mem.Allocator) ![]u32 {
        var keys: std.ArrayList(u64) = .empty;
        defer keys.deinit(gpa);

        var lines: std.ArrayList(u32) = .empty;
        errdefer lines.deinit(gpa);

        const v_count = self.vertexCount();
        const c_count = self.cellCount();
        if (v_count == 0 or c_count == 0) return try lines.toOwnedSlice(gpa);

        for (0..c_count) |ci| {
            const ctype = self.cell_types.items[ci];
            const idx = self.cellIndices(ci);
            switch (ctype) {
                .line, .poly_line => {
                    if (idx.len < 2 or !indicesInBounds(idx, v_count)) continue;
                    for (0..idx.len - 1) |k| {
                        try appendEdgeKey(&keys, gpa, idx[k], idx[k + 1]);
                    }
                },
                .triangle => {
                    if (idx.len < 3 or !indicesInBounds(idx[0..3], v_count)) continue;
                    try appendEdgeLoop(&keys, gpa, idx[0..3]);
                },
                .quad => {
                    if (idx.len < 4 or !indicesInBounds(idx[0..4], v_count)) continue;
                    try appendEdgeLoop(&keys, gpa, idx[0..4]);
                },
                .pixel => {
                    // VTK_PIXEL perimeter order is 0,1,3,2 (see `extractRenderTriangles`).
                    if (idx.len < 4 or !indicesInBounds(idx[0..4], v_count)) continue;
                    const perimeter = [4]u32{ idx[0], idx[1], idx[3], idx[2] };
                    try appendEdgeLoop(&keys, gpa, &perimeter);
                },
                .polygon => {
                    if (idx.len < 3 or !indicesInBounds(idx, v_count)) continue;
                    try appendEdgeLoop(&keys, gpa, idx);
                },
                .triangle_strip => {
                    if (idx.len < 3 or !indicesInBounds(idx, v_count)) continue;
                    for (0..idx.len - 1) |k| {
                        try appendEdgeKey(&keys, gpa, idx[k], idx[k + 1]);
                    }
                    for (0..idx.len - 2) |k| {
                        try appendEdgeKey(&keys, gpa, idx[k], idx[k + 2]);
                    }
                },
                .tetra => {
                    if (idx.len < 4 or !indicesInBounds(idx[0..4], v_count)) continue;
                    try appendEdgeTable(&keys, gpa, idx, &tetra_edges);
                },
                .hexahedron => {
                    if (idx.len < 8 or !indicesInBounds(idx[0..8], v_count)) continue;
                    try appendEdgeTable(&keys, gpa, idx, &hexahedron_edges);
                },
                .voxel => {
                    if (idx.len < 8 or !indicesInBounds(idx[0..8], v_count)) continue;
                    try appendEdgeTable(&keys, gpa, idx, &voxel_edges);
                },
                .wedge => {
                    if (idx.len < 6 or !indicesInBounds(idx[0..6], v_count)) continue;
                    try appendEdgeTable(&keys, gpa, idx, &wedge_edges);
                },
                .pyramid => {
                    if (idx.len < 5 or !indicesInBounds(idx[0..5], v_count)) continue;
                    try appendEdgeTable(&keys, gpa, idx, &pyramid_edges);
                },
                .unknown, .vertex, .poly_vertex => {},
            }
        }

        std.mem.sort(u64, keys.items, {}, struct {
            fn lessThan(_: void, a: u64, b: u64) bool {
                return a < b;
            }
        }.lessThan);

        var prev: ?u64 = null;
        for (keys.items) |key| {
            if (prev) |p| {
                if (p == key) continue;
            }
            prev = key;
            const lo: u32 = @intCast(key >> 32);
            const hi: u32 = @intCast(key & 0xFFFF_FFFF);
            try lines.appendSlice(gpa, &.{ lo, hi });
        }

        return try lines.toOwnedSlice(gpa);
    }

    /// Returns the element count of `domain` (`vertexCount()` or `cellCount()`).
    pub fn domainLength(self: *const SoaMesh, domain: ScalarDomain) usize {
        return switch (domain) {
            .point => self.vertexCount(),
            .cell => self.cellCount(),
        };
    }

    /// Copies `values` into a new named scalar field after checking its length against `domain`.
    /// Returns the field index in `scalar_fields`.
    pub fn addScalarField(
        self: *SoaMesh,
        gpa: std.mem.Allocator,
        domain: ScalarDomain,
        name: []const u8,
        values: []const f32,
    ) !usize {
        if (values.len != self.domainLength(domain)) return error.ScalarLengthMismatch;
        return self.scalar_fields.addField(gpa, domain, name, values);
    }

    /// Like `addScalarField` but takes ownership of `values` (allocated with `gpa`) on success.
    pub fn addScalarFieldOwned(
        self: *SoaMesh,
        gpa: std.mem.Allocator,
        domain: ScalarDomain,
        name: []const u8,
        values: []f32,
    ) !usize {
        if (values.len != self.domainLength(domain)) return error.ScalarLengthMismatch;
        return self.scalar_fields.addFieldOwned(gpa, domain, name, values);
    }

    /// Registers `<base_name>_mag` from an interleaved `num_components`-wide vector array.
    pub fn addVectorMagnitudeField(
        self: *SoaMesh,
        gpa: std.mem.Allocator,
        domain: ScalarDomain,
        base_name: []const u8,
        components: []const f32,
        num_components: usize,
    ) !usize {
        const expected = std.math.mul(usize, self.domainLength(domain), num_components) catch
            return error.ScalarLengthMismatch;
        if (num_components == 0 or components.len != expected) return error.ScalarLengthMismatch;
        return self.scalar_fields.addVectorMagnitude(gpa, domain, base_name, components, num_components);
    }

    /// Appends `x_len * y_len * z_len` vertices on the Cartesian product of the coordinate arrays
    /// (`RECTILINEAR_GRID`), with X varying fastest, then Y, then Z.
    pub fn appendRectilinearPoints(
        self: *SoaMesh,
        gpa: std.mem.Allocator,
        x_coords: []const f32,
        y_coords: []const f32,
        z_coords: []const f32,
    ) !void {
        if (x_coords.len == 0 or y_coords.len == 0 or z_coords.len == 0) {
            return error.InvalidGridDimensions;
        }
        const xy = std.math.mul(usize, x_coords.len, y_coords.len) catch return error.InvalidGridDimensions;
        const total = std.math.mul(usize, xy, z_coords.len) catch return error.InvalidGridDimensions;
        if (total > std.math.maxInt(usize) - self.vertexCount()) return error.InvalidGridDimensions;
        const new_len = self.vertexCount() + total;
        try self.reserveVertices(gpa, new_len);
        for (z_coords) |z| {
            for (y_coords) |y| {
                for (x_coords) |x| {
                    try self.appendVertex(gpa, .{ .x = x, .y = y, .z = z });
                }
            }
        }
    }

    /// Appends `dims[0] * dims[1] * dims[2]` vertices on a uniform lattice
    /// (`STRUCTURED_POINTS` / `ImageData`), with X varying fastest, then Y, then Z.
    pub fn appendUniformGridPoints(
        self: *SoaMesh,
        gpa: std.mem.Allocator,
        dims: [3]u32,
        origin: [3]f32,
        spacing: [3]f32,
    ) !void {
        if (dims[0] == 0 or dims[1] == 0 or dims[2] == 0) return error.InvalidGridDimensions;
        const xy = std.math.mul(usize, dims[0], dims[1]) catch return error.InvalidGridDimensions;
        const total = std.math.mul(usize, xy, dims[2]) catch return error.InvalidGridDimensions;
        if (total > std.math.maxInt(usize) - self.vertexCount()) return error.InvalidGridDimensions;
        const new_len = self.vertexCount() + total;
        try self.reserveVertices(gpa, new_len);
        for (0..@as(usize, dims[2])) |k| {
            const z = origin[2] + spacing[2] * @as(f32, @floatFromInt(k));
            for (0..@as(usize, dims[1])) |j| {
                const y = origin[1] + spacing[1] * @as(f32, @floatFromInt(j));
                for (0..@as(usize, dims[0])) |i| {
                    const x = origin[0] + spacing[0] * @as(f32, @floatFromInt(i));
                    try self.appendVertex(gpa, .{ .x = x, .y = y, .z = z });
                }
            }
        }
    }

    /// Appends implicit cells for a structured lattice whose vertices are already stored with
    /// point index `i + nx * (j + ny * k)` (`STRUCTURED_GRID`, `RECTILINEAR_GRID`, `STRUCTURED_POINTS`).
    ///
    /// Axes with a single point are collapsed: 3 active axes produce `hexahedron`, 2 produce
    /// `quad`, 1 produces `line`, and a single point produces one `vertex` cell. Cells are
    /// emitted with i varying fastest so their order matches VTK `CELL_DATA`. The cell count
    /// is the product of `max(n - 1, 1)` over the three axes.
    ///
    /// Requires `dims[0] * dims[1] * dims[2] == vertexCount()`.
    pub fn appendStructuredCells(self: *SoaMesh, gpa: std.mem.Allocator, dims: [3]u32) !void {
        if (dims[0] == 0 or dims[1] == 0 or dims[2] == 0) return error.InvalidGridDimensions;
        const xy = std.math.mul(u64, dims[0], dims[1]) catch return error.InvalidGridDimensions;
        const total = std.math.mul(u64, xy, dims[2]) catch return error.InvalidGridDimensions;
        if (total != self.vertexCount()) return error.GridVertexCountMismatch;
        _ = std.math.cast(u32, total) orelse return error.ConnectivityOverflow;

        const strides = [3]u32{ 1, dims[0], dims[0] * dims[1] };
        var active: [3]usize = undefined;
        var active_len: usize = 0;
        for (0..3) |axis| {
            if (dims[axis] > 1) {
                active[active_len] = axis;
                active_len += 1;
            }
        }

        const cell_dims = [3]u32{ @max(dims[0] - 1, 1), @max(dims[1] - 1, 1), @max(dims[2] - 1, 1) };
        const cell_count: usize = @as(usize, cell_dims[0]) * @as(usize, cell_dims[1]) * @as(usize, cell_dims[2]);
        const per_cell: usize = switch (active_len) {
            0 => 1,
            1 => 2,
            2 => 4,
            else => 8,
        };
        const conn_count = std.math.mul(usize, cell_count, per_cell) catch return error.ConnectivityOverflow;
        _ = std.math.cast(u32, self.cell_connectivity.items.len + conn_count) orelse
            return error.ConnectivityOverflow;
        try self.reserveCells(
            gpa,
            self.cellCount() + cell_count,
            self.cell_connectivity.items.len + conn_count,
        );

        for (0..@as(usize, cell_dims[2])) |k| {
            for (0..@as(usize, cell_dims[1])) |j| {
                for (0..@as(usize, cell_dims[0])) |i| {
                    const base: u32 = @intCast(i * strides[0] + j * strides[1] + k * strides[2]);
                    switch (active_len) {
                        0 => try self.appendCell(gpa, .vertex, &.{base}),
                        1 => {
                            const sa = strides[active[0]];
                            try self.appendCell(gpa, .line, &.{ base, base + sa });
                        },
                        2 => {
                            const sa = strides[active[0]];
                            const sb = strides[active[1]];
                            try self.appendCell(gpa, .quad, &.{ base, base + sa, base + sa + sb, base + sb });
                        },
                        else => {
                            const sx = strides[0];
                            const sy = strides[1];
                            const sz = strides[2];
                            try self.appendCell(gpa, .hexahedron, &.{
                                base,
                                base + sx,
                                base + sx + sy,
                                base + sy,
                                base + sz,
                                base + sx + sz,
                                base + sx + sy + sz,
                                base + sy + sz,
                            });
                        },
                    }
                }
            }
        }
    }

    /// Builds a complete `RECTILINEAR_GRID` (points and implicit cells) into an empty mesh.
    pub fn buildRectilinearGrid(
        self: *SoaMesh,
        gpa: std.mem.Allocator,
        x_coords: []const f32,
        y_coords: []const f32,
        z_coords: []const f32,
    ) !void {
        if (self.vertexCount() != 0 or self.cellCount() != 0) return error.MeshNotEmpty;
        const dims = [3]u32{
            std.math.cast(u32, x_coords.len) orelse return error.InvalidGridDimensions,
            std.math.cast(u32, y_coords.len) orelse return error.InvalidGridDimensions,
            std.math.cast(u32, z_coords.len) orelse return error.InvalidGridDimensions,
        };
        try self.appendRectilinearPoints(gpa, x_coords, y_coords, z_coords);
        try self.appendStructuredCells(gpa, dims);
    }

    /// Builds a complete uniform grid (`STRUCTURED_POINTS` / `ImageData`) into an empty mesh.
    pub fn buildUniformGrid(
        self: *SoaMesh,
        gpa: std.mem.Allocator,
        dims: [3]u32,
        origin: [3]f32,
        spacing: [3]f32,
    ) !void {
        if (self.vertexCount() != 0 or self.cellCount() != 0) return error.MeshNotEmpty;
        try self.appendUniformGridPoints(gpa, dims, origin, spacing);
        try self.appendStructuredCells(gpa, dims);
    }

    /// Computes area-weighted smooth vertex normals from triangulated render faces.
    /// Degenerate faces, non-finite coordinates, and isolated/point-cloud vertices
    /// receive the fallback normal `{ 0.0, 0.0, 1.0 }`.
    pub fn computeVertexNormals(self: *const SoaMesh, gpa: std.mem.Allocator) ![][3]f32 {
        if (self.vertexCount() == 0) {
            return try gpa.alloc([3]f32, 0);
        }
        const indices = try self.extractRenderTriangles(gpa);
        defer gpa.free(indices);
        return self.computeVertexNormalsWithTriangles(gpa, indices);
    }

    /// Computes area-weighted smooth vertex normals using caller-supplied
    /// triangle indices (from `extractRenderTriangles`), avoiding duplicate
    /// triangulation. Produces bit-identical output to `computeVertexNormals`.
    pub fn computeVertexNormalsWithTriangles(
        self: *const SoaMesh,
        gpa: std.mem.Allocator,
        indices: []const u32,
    ) ![][3]f32 {
        const v_count = self.vertexCount();
        const normals = try gpa.alloc([3]f32, v_count);
        errdefer gpa.free(normals);
        @memset(normals, .{ 0.0, 0.0, 0.0 });

        if (v_count == 0) return normals;

        const x_slice = self.xs();
        const y_slice = self.ys();
        const z_slice = self.zs();

        var tri: usize = 0;
        while (tri + 2 < indices.len) : (tri += 3) {
            const idx0 = indices[tri];
            const idx1 = indices[tri + 1];
            const idx2 = indices[tri + 2];

            const p0x = x_slice[idx0];
            const p0y = y_slice[idx0];
            const p0z = z_slice[idx0];
            const p1x = x_slice[idx1];
            const p1y = y_slice[idx1];
            const p1z = z_slice[idx1];
            const p2x = x_slice[idx2];
            const p2y = y_slice[idx2];
            const p2z = z_slice[idx2];

            if (!isFinite3(p0x, p0y, p0z) or
                !isFinite3(p1x, p1y, p1z) or
                !isFinite3(p2x, p2y, p2z))
            {
                continue;
            }

            const e1x = p1x - p0x;
            const e1y = p1y - p0y;
            const e1z = p1z - p0z;
            const e2x = p2x - p0x;
            const e2y = p2y - p0y;
            const e2z = p2z - p0z;

            const nx = e1y * e2z - e1z * e2y;
            const ny = e1z * e2x - e1x * e2z;
            const nz = e1x * e2y - e1y * e2x;

            if (!isFinite3(nx, ny, nz)) continue;

            for ([3]u32{ idx0, idx1, idx2 }) |vi| {
                normals[vi][0] += nx;
                normals[vi][1] += ny;
                normals[vi][2] += nz;
            }
        }

        for (normals) |*n| {
            const len_sq = n[0] * n[0] + n[1] * n[1] + n[2] * n[2];
            if (!std.math.isFinite(len_sq) or len_sq <= 1e-24) {
                n.* = .{ 0.0, 0.0, 1.0 };
                continue;
            }
            const len = @sqrt(len_sq);
            const inv = 1.0 / len;
            if (!std.math.isFinite(len) or !std.math.isFinite(inv)) {
                n.* = .{ 0.0, 0.0, 1.0 };
                continue;
            }
            const ux = n[0] * inv;
            const uy = n[1] * inv;
            const uz = n[2] * inv;
            if (!isFinite3(ux, uy, uz)) {
                n.* = .{ 0.0, 0.0, 1.0 };
                continue;
            }
            n.* = .{ ux, uy, uz };
        }

        return normals;
    }
};

fn isFinite3(x: f32, y: f32, z: f32) bool {
    return std.math.isFinite(x) and std.math.isFinite(y) and std.math.isFinite(z);
}

fn simdMinMax(data: []const f32) ScalarRange {
    std.debug.assert(data.len > 0);
    var vmin: @Vector(8, f32) = @splat(data[0]);
    var vmax: @Vector(8, f32) = @splat(data[0]);

    var i: usize = 0;
    while (i + 8 <= data.len) : (i += 8) {
        const v: @Vector(8, f32) = data[i..][0..8].*;
        vmin = @min(vmin, v);
        vmax = @max(vmax, v);
    }

    var min_val = @reduce(.Min, vmin);
    var max_val = @reduce(.Max, vmax);

    while (i < data.len) : (i += 1) {
        min_val = @min(min_val, data[i]);
        max_val = @max(max_val, data[i]);
    }
    return .{ .min = min_val, .max = max_val };
}

fn indicesInBounds(indices: []const u32, vertex_count: usize) bool {
    for (indices) |idx| {
        if (idx >= vertex_count) return false;
    }
    return true;
}

fn appendTri(tris: *std.ArrayList(u32), gpa: std.mem.Allocator, a: u32, b: u32, c: u32) !void {
    try tris.appendSlice(gpa, &.{ a, b, c });
}

fn appendQuad(
    tris: *std.ArrayList(u32),
    gpa: std.mem.Allocator,
    a: u32,
    b: u32,
    c: u32,
    d: u32,
) !void {
    try tris.appendSlice(gpa, &.{ a, b, c, a, c, d });
}

/// Returns the range of `values` using `simdMinMax`, or `{ 0, 0 }` when empty or unordered (all NaN).
fn computeFieldRange(values: []const f32) ScalarRange {
    if (values.len == 0) return .{ .min = 0.0, .max = 0.0 };
    const r = simdMinMax(values);
    if (!(r.min <= r.max)) return .{ .min = 0.0, .max = 0.0 };
    return r;
}

// Local vertex pairs of each cell edge, matching the vertex orders used by `extractRenderTriangles`.
const tetra_edges = [_][2]u8{
    .{ 0, 1 }, .{ 1, 2 }, .{ 2, 0 }, .{ 0, 3 }, .{ 1, 3 }, .{ 2, 3 },
};
const hexahedron_edges = [_][2]u8{
    .{ 0, 1 }, .{ 1, 2 }, .{ 2, 3 }, .{ 3, 0 },
    .{ 4, 5 }, .{ 5, 6 }, .{ 6, 7 }, .{ 7, 4 },
    .{ 0, 4 }, .{ 1, 5 }, .{ 2, 6 }, .{ 3, 7 },
};
const voxel_edges = [_][2]u8{
    .{ 0, 1 }, .{ 1, 3 }, .{ 3, 2 }, .{ 2, 0 },
    .{ 4, 5 }, .{ 5, 7 }, .{ 7, 6 }, .{ 6, 4 },
    .{ 0, 4 }, .{ 1, 5 }, .{ 2, 6 }, .{ 3, 7 },
};
const wedge_edges = [_][2]u8{
    .{ 0, 1 }, .{ 1, 2 }, .{ 2, 0 },
    .{ 3, 4 }, .{ 4, 5 }, .{ 5, 3 },
    .{ 0, 3 }, .{ 1, 4 }, .{ 2, 5 },
};
const pyramid_edges = [_][2]u8{
    .{ 0, 1 }, .{ 1, 2 }, .{ 2, 3 }, .{ 3, 0 },
    .{ 0, 4 }, .{ 1, 4 }, .{ 2, 4 }, .{ 3, 4 },
};

/// Appends the undirected edge `(a, b)` as a `(min << 32) | max` key; degenerate edges are dropped.
fn appendEdgeKey(keys: *std.ArrayList(u64), gpa: std.mem.Allocator, a: u32, b: u32) !void {
    if (a == b) return;
    const lo: u64 = @min(a, b);
    const hi: u64 = @max(a, b);
    try keys.append(gpa, (lo << 32) | hi);
}

/// Appends the edges of the closed polygon `loop`.
fn appendEdgeLoop(keys: *std.ArrayList(u64), gpa: std.mem.Allocator, loop: []const u32) !void {
    for (loop, 0..) |a, k| {
        const b = loop[(k + 1) % loop.len];
        try appendEdgeKey(keys, gpa, a, b);
    }
}

/// Appends the edges listed in `table` (local vertex pairs) of cell indices `idx`.
fn appendEdgeTable(
    keys: *std.ArrayList(u64),
    gpa: std.mem.Allocator,
    idx: []const u32,
    table: []const [2]u8,
) !void {
    for (table) |e| {
        try appendEdgeKey(keys, gpa, idx[e[0]], idx[e[1]]);
    }
}

// ---------------------------------------------------------------------------
// Unit tests
// ---------------------------------------------------------------------------

test "BoundingBox empty, include, center, extent" {
    var bbox = BoundingBox.empty;
    try std.testing.expect(!bbox.isValid());
    try std.testing.expectEqual([3]f32{ 0.0, 0.0, 0.0 }, bbox.center());
    try std.testing.expectEqual([3]f32{ 0.0, 0.0, 0.0 }, bbox.extent());

    bbox.include(-2.0, 3.0, 1.0);
    try std.testing.expect(bbox.isValid());
    bbox.include(4.0, -1.0, 5.0);
    try std.testing.expectEqual([3]f32{ -2.0, -1.0, 1.0 }, bbox.min);
    try std.testing.expectEqual([3]f32{ 4.0, 3.0, 5.0 }, bbox.max);
    try std.testing.expectEqual([3]f32{ 1.0, 1.0, 3.0 }, bbox.center());
    try std.testing.expectEqual([3]f32{ 6.0, 4.0, 4.0 }, bbox.extent());
}

test "CellType.fromVtkId" {
    try std.testing.expectEqual(CellType.vertex, CellType.fromVtkId(1));
    try std.testing.expectEqual(CellType.triangle, CellType.fromVtkId(5));
    try std.testing.expectEqual(CellType.quad, CellType.fromVtkId(9));
    try std.testing.expectEqual(CellType.tetra, CellType.fromVtkId(10));
    try std.testing.expectEqual(CellType.voxel, CellType.fromVtkId(11));
    try std.testing.expectEqual(CellType.hexahedron, CellType.fromVtkId(12));
    try std.testing.expectEqual(CellType.wedge, CellType.fromVtkId(13));
    try std.testing.expectEqual(CellType.pyramid, CellType.fromVtkId(14));
    try std.testing.expectEqual(CellType.unknown, CellType.fromVtkId(0));
    try std.testing.expectEqual(CellType.unknown, CellType.fromVtkId(99));
    try std.testing.expectEqual(CellType.unknown, CellType.fromVtkId(-1));
}

test "SoaMesh empty mesh returns invalid bbox and zero scalar range" {
    const gpa = std.testing.allocator;
    var mesh = SoaMesh.empty;
    defer mesh.deinit(gpa);

    const bbox = mesh.computeBoundingBox();
    try std.testing.expect(!bbox.isValid());

    const range = mesh.computeScalarRange();
    try std.testing.expectEqual(@as(f32, 0.0), range.min);
    try std.testing.expectEqual(@as(f32, 0.0), range.max);

    const tris = try mesh.extractRenderTriangles(gpa);
    defer gpa.free(tris);
    try std.testing.expectEqual(@as(usize, 0), tris.len);
}

test "SoaMesh SIMD bounding box and scalar range match scalar reference across tail sizes" {
    const gpa = std.testing.allocator;
    const lengths = [_]usize{ 1, 3, 7, 8, 9, 16, 23 };

    for (lengths) |len| {
        var mesh = SoaMesh.empty;
        defer mesh.deinit(gpa);
        try mesh.reserveVertices(gpa, len);

        var expected_bbox = BoundingBox.empty;
        var expected_min_s: f32 = std.math.inf(f32);
        var expected_max_s: f32 = -std.math.inf(f32);

        for (0..len) |i| {
            const fi: f32 = @floatFromInt(i);
            const x = if (i % 2 == 0) fi * 1.5 - 5.0 else -fi * 0.75 + 2.0;
            const y = @sin(fi * 0.9) * 10.0;
            const z = fi * 0.25 - 3.0;
            const s = (fi - 4.5) * 2.25;
            try mesh.appendVertex(gpa, .{ .x = x, .y = y, .z = z, .scalar = s });

            expected_bbox.include(x, y, z);
            expected_min_s = @min(expected_min_s, s);
            expected_max_s = @max(expected_max_s, s);
        }

        const got_bbox = mesh.computeBoundingBox();
        try std.testing.expect(got_bbox.isValid());
        try std.testing.expectEqual(expected_bbox.min, got_bbox.min);
        try std.testing.expectEqual(expected_bbox.max, got_bbox.max);

        const got_range = mesh.computeScalarRange();
        try std.testing.expectEqual(expected_min_s, got_range.min);
        try std.testing.expectEqual(expected_max_s, got_range.max);
    }

    // Also verify scalarsMut modifies underlying storage.
    var mesh = SoaMesh.empty;
    defer mesh.deinit(gpa);
    try mesh.appendVertex(gpa, .{ .x = 0, .y = 0, .z = 0, .scalar = 1.0 });
    try mesh.appendVertex(gpa, .{ .x = 1, .y = 0, .z = 0, .scalar = 2.0 });
    mesh.scalarsMut()[1] = 42.0;
    const range = mesh.computeScalarRange();
    try std.testing.expectEqual(@as(f32, 1.0), range.min);
    try std.testing.expectEqual(@as(f32, 42.0), range.max);
}

test "SoaMesh extractRenderTriangles triangulates all supported cell types" {
    const gpa = std.testing.allocator;
    var mesh = SoaMesh.empty;
    defer mesh.deinit(gpa);

    try mesh.reserveVertices(gpa, 8);
    for (0..8) |i| {
        const fi: f32 = @floatFromInt(i);
        try mesh.appendVertex(gpa, .{ .x = fi, .y = fi * 2.0, .z = fi * 3.0 });
    }

    try mesh.reserveCells(gpa, 10, 48);
    try mesh.appendCell(gpa, .triangle, &.{ 0, 1, 2 }); // 1 tri = 3
    try mesh.appendCell(gpa, .quad, &.{ 0, 1, 2, 3 }); // 2 tris = 6
    try mesh.appendCell(gpa, .polygon, &.{ 0, 1, 2, 3, 4 }); // 3 tris = 9
    try mesh.appendCell(gpa, .triangle_strip, &.{ 0, 1, 2, 3, 4 }); // 3 tris = 9
    try mesh.appendCell(gpa, .tetra, &.{ 0, 1, 2, 3 }); // 4 tris = 12
    try mesh.appendCell(gpa, .hexahedron, &.{ 0, 1, 2, 3, 4, 5, 6, 7 }); // 12 tris = 36
    try mesh.appendCell(gpa, .voxel, &.{ 0, 1, 2, 3, 4, 5, 6, 7 }); // 12 tris = 36
    try mesh.appendCell(gpa, .wedge, &.{ 0, 1, 2, 3, 4, 5 }); // 8 tris = 24
    try mesh.appendCell(gpa, .pyramid, &.{ 0, 1, 2, 3, 4 }); // 6 tris = 18
    try mesh.appendCell(gpa, .line, &.{ 0, 1 }); // 0 tris = 0

    try std.testing.expectEqual(@as(usize, 10), mesh.cellCount());
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 2, 3 }, mesh.cellIndices(1));

    const tris = try mesh.extractRenderTriangles(gpa);
    defer gpa.free(tris);

    // 1 + 2 + 3 + 3 + 4 + 12 + 12 + 8 + 6 = 51 triangles = 153 indices.
    try std.testing.expectEqual(@as(usize, 51 * 3), tris.len);
    for (tris) |idx| {
        try std.testing.expect(idx < mesh.vertexCount());
    }

    // Verify triangle strip winding flips on odd index.
    // Offset before triangle_strip: 3 (tri) + 6 (quad) + 9 (poly) = 18
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 2, 2, 1, 3, 2, 3, 4 }, tris[18..27]);
}

test "SoaMesh extractRenderTriangles skips invalid or out-of-bounds cells safely" {
    const gpa = std.testing.allocator;
    var mesh = SoaMesh.empty;
    defer mesh.deinit(gpa);

    for (0..4) |i| {
        try mesh.appendVertex(gpa, .{ .x = @floatFromInt(i), .y = 0, .z = 0 });
    }

    // Valid triangle.
    try mesh.appendCell(gpa, .triangle, &.{ 0, 1, 2 });
    // Out-of-bounds vertex index.
    try mesh.appendCell(gpa, .triangle, &.{ 0, 1, 99 });
    // Too few indices for quad.
    try mesh.appendCell(gpa, .quad, &.{ 0, 1, 2 });
    // Out-of-bounds hexahedron.
    try mesh.appendCell(gpa, .hexahedron, &.{ 0, 1, 2, 3, 0, 1, 2, 4 });

    const tris = try mesh.extractRenderTriangles(gpa);
    defer gpa.free(tris);

    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 2 }, tris);
}

test "BoundingBox.diagonal handles valid, 2D, zero-extent, empty, and non-finite boxes" {
    const empty_box = BoundingBox.empty;
    try std.testing.expectEqual(@as(f32, 1.0), empty_box.diagonal());

    var point_box = BoundingBox.empty;
    point_box.include(3.0, -2.0, 5.0);
    try std.testing.expectEqual(@as(f32, 1.0), point_box.diagonal());

    var box_3d = BoundingBox.empty;
    box_3d.include(0.0, 0.0, 0.0);
    box_3d.include(3.0, 4.0, 12.0);
    try std.testing.expectApproxEqAbs(@as(f32, 13.0), box_3d.diagonal(), 1e-5);

    var box_2d = BoundingBox.empty;
    box_2d.include(0.0, 0.0, 2.0);
    box_2d.include(3.0, 4.0, 2.0);
    try std.testing.expectApproxEqAbs(@as(f32, 5.0), box_2d.diagonal(), 1e-5);

    const inf_box = BoundingBox{
        .min = .{ -std.math.inf(f32), 0.0, 0.0 },
        .max = .{ std.math.inf(f32), 1.0, 1.0 },
    };
    try std.testing.expectEqual(@as(f32, 1.0), inf_box.diagonal());
    try std.testing.expectEqual([3]f32{ 0.0, 0.0, 0.0 }, inf_box.center());
}

test "SoaMesh.computeVertexNormals computes smooth/face normals and point-cloud fallback" {
    const gpa = std.testing.allocator;

    // 1. Triangle mesh: two triangles forming a folded roof along Y axis.
    var mesh = SoaMesh.empty;
    defer mesh.deinit(gpa);

    try mesh.appendVertex(gpa, .{ .x = -1.0, .y = 0.0, .z = 0.0 }); // 0
    try mesh.appendVertex(gpa, .{ .x = 0.0, .y = 0.0, .z = 1.0 }); // 1
    try mesh.appendVertex(gpa, .{ .x = 0.0, .y = 1.0, .z = 1.0 }); // 2
    try mesh.appendVertex(gpa, .{ .x = 1.0, .y = 0.0, .z = 0.0 }); // 3
    // Isolated vertex 4 (no cells) -> fallback {0, 0, 1}.
    try mesh.appendVertex(gpa, .{ .x = 5.0, .y = 5.0, .z = 5.0 }); // 4

    try mesh.appendCell(gpa, .triangle, &.{ 0, 1, 2 });
    try mesh.appendCell(gpa, .triangle, &.{ 1, 3, 2 });

    const normals = try mesh.computeVertexNormals(gpa);
    defer gpa.free(normals);

    try std.testing.expectEqual(@as(usize, 5), normals.len);

    // Triangle (0,1,2): e1=(1,0,1), e2=(1,1,1) -> e1 x e2 = (-1, 0, 1) -> normalized (-sqrt(2)/2, 0, sqrt(2)/2).
    const inv_sqrt2: f32 = 1.0 / @sqrt(2.0);
    try std.testing.expectApproxEqAbs(-inv_sqrt2, normals[0][0], 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), normals[0][1], 1e-5);
    try std.testing.expectApproxEqAbs(inv_sqrt2, normals[0][2], 1e-5);

    // Triangle (1,3,2): e1=(1,0,-1), e2=(0,1,0) -> e1 x e2 = (1, 0, 1) -> normalized (sqrt(2)/2, 0, sqrt(2)/2).
    try std.testing.expectApproxEqAbs(inv_sqrt2, normals[3][0], 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), normals[3][1], 1e-5);
    try std.testing.expectApproxEqAbs(inv_sqrt2, normals[3][2], 1e-5);

    // Shared vertices 1 and 2 accumulate (-1, 0, 1) + (1, 0, 1) = (0, 0, 2) -> (0, 0, 1).
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), normals[1][0], 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), normals[1][1], 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), normals[1][2], 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), normals[2][0], 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), normals[2][1], 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), normals[2][2], 1e-5);

    // Isolated vertex 4 receives fallback {0, 0, 1}.
    try std.testing.expectEqual([3]f32{ 0.0, 0.0, 1.0 }, normals[4]);

    // 2. Pure point cloud + degenerate triangle -> all fallback {0, 0, 1}.
    var cloud = SoaMesh.empty;
    defer cloud.deinit(gpa);
    try cloud.appendVertex(gpa, .{ .x = 0.0, .y = 0.0, .z = 0.0 });
    try cloud.appendVertex(gpa, .{ .x = 1.0, .y = 0.0, .z = 0.0 });
    try cloud.appendVertex(gpa, .{ .x = 2.0, .y = 0.0, .z = 0.0 });
    try cloud.appendCell(gpa, .vertex, &.{0});
    try cloud.appendCell(gpa, .triangle, &.{ 0, 1, 2 }); // Collinear degenerate face.

    const cloud_normals = try cloud.computeVertexNormals(gpa);
    defer gpa.free(cloud_normals);
    try std.testing.expectEqual(@as(usize, 3), cloud_normals.len);
    for (cloud_normals) |n| {
        try std.testing.expectEqual([3]f32{ 0.0, 0.0, 1.0 }, n);
    }

    // 3. Empty mesh returns empty slice.
    var empty_mesh = SoaMesh.empty;
    defer empty_mesh.deinit(gpa);
    const empty_normals = try empty_mesh.computeVertexNormals(gpa);
    defer gpa.free(empty_normals);
    try std.testing.expectEqual(@as(usize, 0), empty_normals.len);
}

test "015 FR-004: computeVertexNormalsWithTriangles is bit-identical to computeVertexNormals" {
    const gpa = std.testing.allocator;

    // Mixed triangles, quads, non-finite coordinate vertex, and isolated vertex.
    var mesh = SoaMesh.empty;
    defer mesh.deinit(gpa);
    try mesh.appendVertex(gpa, .{ .x = -1.0, .y = 0.0, .z = 0.0 });
    try mesh.appendVertex(gpa, .{ .x = 0.3, .y = -0.2, .z = 1.1 });
    try mesh.appendVertex(gpa, .{ .x = 0.7, .y = 1.4, .z = 0.5 });
    try mesh.appendVertex(gpa, .{ .x = 1.2, .y = 0.1, .z = -0.3 });
    try mesh.appendVertex(gpa, .{ .x = 0.0, .y = 2.0, .z = 0.2 });
    try mesh.appendVertex(gpa, .{ .x = std.math.nan(f32), .y = 0.0, .z = 0.0 });
    try mesh.appendVertex(gpa, .{ .x = 9.0, .y = 9.0, .z = 9.0 });

    try mesh.appendCell(gpa, .triangle, &.{ 0, 1, 2 });
    try mesh.appendCell(gpa, .quad, &.{ 1, 3, 4, 2 });
    try mesh.appendCell(gpa, .triangle, &.{ 5, 0, 1 }); // non-finite skipped

    const tris = try mesh.extractRenderTriangles(gpa);
    defer gpa.free(tris);
    const n_old = try mesh.computeVertexNormals(gpa);
    defer gpa.free(n_old);
    const n_new = try mesh.computeVertexNormalsWithTriangles(gpa, tris);
    defer gpa.free(n_new);
    try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(n_old), std.mem.sliceAsBytes(n_new));

    // Point cloud.
    var cloud = SoaMesh.empty;
    defer cloud.deinit(gpa);
    try cloud.appendVertex(gpa, .{ .x = 0.0, .y = 0.0, .z = 0.0 });
    try cloud.appendVertex(gpa, .{ .x = 1.0, .y = 2.0, .z = 3.0 });
    const c_tris = try cloud.extractRenderTriangles(gpa);
    defer gpa.free(c_tris);
    const c_old = try cloud.computeVertexNormals(gpa);
    defer gpa.free(c_old);
    const c_new = try cloud.computeVertexNormalsWithTriangles(gpa, c_tris);
    defer gpa.free(c_new);
    try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(c_old), std.mem.sliceAsBytes(c_new));

    // Empty mesh.
    var empty_mesh = SoaMesh.empty;
    defer empty_mesh.deinit(gpa);
    const e_tris = try empty_mesh.extractRenderTriangles(gpa);
    defer gpa.free(e_tris);
    const e_old = try empty_mesh.computeVertexNormals(gpa);
    defer gpa.free(e_old);
    const e_new = try empty_mesh.computeVertexNormalsWithTriangles(gpa, e_tris);
    defer gpa.free(e_new);
    try std.testing.expectEqual(@as(usize, 0), e_new.len);
    try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(e_old), std.mem.sliceAsBytes(e_new));
}

test "SoaMesh extractRenderLines explicit_lines_only emits line and poly_line segments in cell order" {
    const gpa = std.testing.allocator;
    var mesh = SoaMesh.empty;
    defer mesh.deinit(gpa);

    for (0..5) |i| {
        try mesh.appendVertex(gpa, .{ .x = @floatFromInt(i), .y = 0, .z = 0 });
    }
    try mesh.appendCell(gpa, .line, &.{ 0, 1 });
    try mesh.appendCell(gpa, .triangle, &.{ 0, 1, 2 }); // ignored in this mode
    try mesh.appendCell(gpa, .poly_line, &.{ 1, 2, 3, 4 });
    try mesh.appendCell(gpa, .line, &.{ 0, 99 }); // out of bounds -> skipped
    try mesh.appendCell(gpa, .poly_line, &.{3}); // too few indices -> skipped

    const lines = try mesh.extractRenderLines(gpa, .explicit_lines_only);
    defer gpa.free(lines);
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 1, 2, 2, 3, 3, 4 }, lines);

    var empty_mesh = SoaMesh.empty;
    defer empty_mesh.deinit(gpa);
    const none = try empty_mesh.extractRenderLines(gpa, .all_edges);
    defer gpa.free(none);
    try std.testing.expectEqual(@as(usize, 0), none.len);
}

test "SoaMesh extractRenderLines all_edges deduplicates shared edges and sorts pairs" {
    const gpa = std.testing.allocator;
    var mesh = SoaMesh.empty;
    defer mesh.deinit(gpa);

    for (0..4) |i| {
        try mesh.appendVertex(gpa, .{ .x = @floatFromInt(i), .y = 0, .z = 0 });
    }
    try mesh.appendCell(gpa, .triangle, &.{ 0, 1, 2 });
    try mesh.appendCell(gpa, .triangle, &.{ 2, 1, 3 }); // shares edge (1,2)
    try mesh.appendCell(gpa, .line, &.{ 3, 0 });
    try mesh.appendCell(gpa, .vertex, &.{0}); // no edges
    try mesh.appendCell(gpa, .triangle, &.{ 0, 1, 42 }); // out of bounds -> skipped

    const lines = try mesh.extractRenderLines(gpa, .all_edges);
    defer gpa.free(lines);
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 0, 2, 0, 3, 1, 2, 1, 3, 2, 3 }, lines);
}

test "SoaMesh extractRenderLines all_edges edge counts per cell type" {
    const gpa = std.testing.allocator;
    const Case = struct {
        ctype: CellType,
        indices: []const u32,
        edges: usize,
    };
    const cases = [_]Case{
        .{ .ctype = .triangle, .indices = &.{ 0, 1, 2 }, .edges = 3 },
        .{ .ctype = .quad, .indices = &.{ 0, 1, 2, 3 }, .edges = 4 },
        .{ .ctype = .pixel, .indices = &.{ 0, 1, 2, 3 }, .edges = 4 },
        .{ .ctype = .polygon, .indices = &.{ 0, 1, 2, 3, 4 }, .edges = 5 },
        .{ .ctype = .triangle_strip, .indices = &.{ 0, 1, 2, 3 }, .edges = 5 },
        .{ .ctype = .tetra, .indices = &.{ 0, 1, 2, 3 }, .edges = 6 },
        .{ .ctype = .hexahedron, .indices = &.{ 0, 1, 2, 3, 4, 5, 6, 7 }, .edges = 12 },
        .{ .ctype = .voxel, .indices = &.{ 0, 1, 2, 3, 4, 5, 6, 7 }, .edges = 12 },
        .{ .ctype = .wedge, .indices = &.{ 0, 1, 2, 3, 4, 5 }, .edges = 9 },
        .{ .ctype = .pyramid, .indices = &.{ 0, 1, 2, 3, 4 }, .edges = 8 },
        .{ .ctype = .poly_vertex, .indices = &.{ 0, 1, 2 }, .edges = 0 },
    };

    for (cases) |c| {
        var mesh = SoaMesh.empty;
        defer mesh.deinit(gpa);
        for (0..8) |i| {
            try mesh.appendVertex(gpa, .{ .x = @floatFromInt(i), .y = 0, .z = 0 });
        }
        try mesh.appendCell(gpa, c.ctype, c.indices);
        const lines = try mesh.extractRenderLines(gpa, .all_edges);
        defer gpa.free(lines);
        try std.testing.expectEqual(c.edges * 2, lines.len);
    }

    // VTK_PIXEL uses perimeter 0,1,3,2: no diagonal (0,3) or (1,2).
    var pixel = SoaMesh.empty;
    defer pixel.deinit(gpa);
    for (0..4) |i| {
        try pixel.appendVertex(gpa, .{ .x = @floatFromInt(i), .y = 0, .z = 0 });
    }
    try pixel.appendCell(gpa, .pixel, &.{ 0, 1, 2, 3 });
    const pixel_lines = try pixel.extractRenderLines(gpa, .all_edges);
    defer gpa.free(pixel_lines);
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 0, 2, 1, 3, 2, 3 }, pixel_lines);
}

test "SoaMesh buildRectilinearGrid generates i-fastest points and quad cells for a 2D grid" {
    const gpa = std.testing.allocator;
    var mesh = SoaMesh.empty;
    defer mesh.deinit(gpa);

    try mesh.buildRectilinearGrid(gpa, &.{ 0.0, 1.0, 2.0 }, &.{ 0.0, 1.0 }, &.{5.0});
    try std.testing.expectEqual(@as(usize, 6), mesh.vertexCount());
    try std.testing.expectEqual(@as(f32, 1.0), mesh.xs()[4]);
    try std.testing.expectEqual(@as(f32, 1.0), mesh.ys()[4]);
    try std.testing.expectEqual(@as(f32, 5.0), mesh.zs()[4]);

    try std.testing.expectEqual(@as(usize, 2), mesh.cellCount());
    try std.testing.expectEqual(CellType.quad, mesh.cell_types.items[0]);
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 4, 3 }, mesh.cellIndices(0));
    try std.testing.expectEqualSlices(u32, &.{ 1, 2, 5, 4 }, mesh.cellIndices(1));

    const tris = try mesh.extractRenderTriangles(gpa);
    defer gpa.free(tris);
    try std.testing.expectEqual(@as(usize, 4 * 3), tris.len);

    // 3x2 lattice: 4 edges along X + 3 edges along Y.
    const lines = try mesh.extractRenderLines(gpa, .all_edges);
    defer gpa.free(lines);
    try std.testing.expectEqual(@as(usize, 7 * 2), lines.len);
}

test "SoaMesh buildUniformGrid and appendStructuredCells collapse degenerate axes" {
    const gpa = std.testing.allocator;

    // 3D: one hexahedron with VTK ordering.
    {
        var mesh = SoaMesh.empty;
        defer mesh.deinit(gpa);
        try mesh.buildUniformGrid(gpa, .{ 2, 2, 2 }, .{ 0.0, 0.0, 0.0 }, .{ 1.0, 2.0, 3.0 });
        try std.testing.expectEqual(@as(usize, 8), mesh.vertexCount());
        try std.testing.expectEqual(@as(f32, 1.0), mesh.xs()[7]);
        try std.testing.expectEqual(@as(f32, 2.0), mesh.ys()[7]);
        try std.testing.expectEqual(@as(f32, 3.0), mesh.zs()[7]);
        try std.testing.expectEqual(@as(usize, 1), mesh.cellCount());
        try std.testing.expectEqual(CellType.hexahedron, mesh.cell_types.items[0]);
        try std.testing.expectEqualSlices(u32, &.{ 0, 1, 3, 2, 4, 5, 7, 6 }, mesh.cellIndices(0));

        const tris = try mesh.extractRenderTriangles(gpa);
        defer gpa.free(tris);
        try std.testing.expectEqual(@as(usize, 12 * 3), tris.len);
    }

    // 2D in the Y-Z plane: quads use strides of the active axes.
    {
        var mesh = SoaMesh.empty;
        defer mesh.deinit(gpa);
        try mesh.buildUniformGrid(gpa, .{ 1, 3, 2 }, .{ 0.0, 0.0, 0.0 }, .{ 1.0, 1.0, 1.0 });
        try std.testing.expectEqual(@as(usize, 2), mesh.cellCount());
        try std.testing.expectEqualSlices(u32, &.{ 0, 1, 4, 3 }, mesh.cellIndices(0));
        try std.testing.expectEqualSlices(u32, &.{ 1, 2, 5, 4 }, mesh.cellIndices(1));
    }

    // 1D: line cells.
    {
        var mesh = SoaMesh.empty;
        defer mesh.deinit(gpa);
        try mesh.buildUniformGrid(gpa, .{ 3, 1, 1 }, .{ 0.0, 0.0, 0.0 }, .{ 0.5, 1.0, 1.0 });
        try std.testing.expectEqual(@as(usize, 2), mesh.cellCount());
        try std.testing.expectEqual(CellType.line, mesh.cell_types.items[1]);
        try std.testing.expectEqualSlices(u32, &.{ 1, 2 }, mesh.cellIndices(1));
        try std.testing.expectEqual(@as(f32, 1.0), mesh.xs()[2]);

        const lines = try mesh.extractRenderLines(gpa, .explicit_lines_only);
        defer gpa.free(lines);
        try std.testing.expectEqualSlices(u32, &.{ 0, 1, 1, 2 }, lines);
    }

    // 0D: a single vertex cell.
    {
        var mesh = SoaMesh.empty;
        defer mesh.deinit(gpa);
        try mesh.buildUniformGrid(gpa, .{ 1, 1, 1 }, .{ 0.0, 0.0, 0.0 }, .{ 1.0, 1.0, 1.0 });
        try std.testing.expectEqual(@as(usize, 1), mesh.cellCount());
        try std.testing.expectEqual(CellType.vertex, mesh.cell_types.items[0]);
    }

    // Error paths.
    {
        var mesh = SoaMesh.empty;
        defer mesh.deinit(gpa);
        try mesh.appendUniformGridPoints(gpa, .{ 2, 2, 1 }, .{ 0.0, 0.0, 0.0 }, .{ 1.0, 1.0, 1.0 });
        try std.testing.expectError(error.GridVertexCountMismatch, mesh.appendStructuredCells(gpa, .{ 3, 2, 1 }));
        try std.testing.expectError(error.InvalidGridDimensions, mesh.appendStructuredCells(gpa, .{ 0, 2, 1 }));
        try std.testing.expectError(
            error.MeshNotEmpty,
            mesh.buildUniformGrid(gpa, .{ 2, 2, 1 }, .{ 0.0, 0.0, 0.0 }, .{ 1.0, 1.0, 1.0 }),
        );
        try std.testing.expectError(
            error.InvalidGridDimensions,
            mesh.appendRectilinearPoints(gpa, &.{}, &.{1.0}, &.{1.0}),
        );
        try std.testing.expectEqual(@as(usize, 0), mesh.cellCount());
    }
}

test "ScalarFieldCatalog holds multiple point and cell fields with SIMD ranges" {
    const gpa = std.testing.allocator;
    var mesh = SoaMesh.empty;
    defer mesh.deinit(gpa);

    // 11 vertices exercises one 8-wide SIMD block plus a scalar tail.
    for (0..11) |i| {
        try mesh.appendVertex(gpa, .{ .x = @floatFromInt(i), .y = 0, .z = 0 });
    }
    try mesh.appendCell(gpa, .triangle, &.{ 0, 1, 2 });
    try mesh.appendCell(gpa, .triangle, &.{ 2, 3, 4 });

    var temp: [11]f32 = undefined;
    var ref_min: f32 = std.math.inf(f32);
    var ref_max: f32 = -std.math.inf(f32);
    for (&temp, 0..) |*t, i| {
        const fi: f32 = @floatFromInt(i);
        t.* = @sin(fi * 1.3) * 50.0 + fi;
        ref_min = @min(ref_min, t.*);
        ref_max = @max(ref_max, t.*);
    }

    const temp_idx = try mesh.addScalarField(gpa, .point, "temperature", &temp);
    const pres_idx = try mesh.addScalarField(gpa, .cell, "pressure", &.{ -2.5, 7.0 });
    // Same name in a different domain is allowed.
    const cell_temp_idx = try mesh.addScalarField(gpa, .cell, "temperature", &.{ 1.0, 1.0 });

    try std.testing.expectEqual(@as(usize, 3), mesh.scalar_fields.fieldCount());
    try std.testing.expectEqual(temp_idx, mesh.scalar_fields.findIndex(.point, "temperature").?);
    try std.testing.expectEqual(pres_idx, mesh.scalar_fields.findIndex(.cell, "pressure").?);
    try std.testing.expectEqual(cell_temp_idx, mesh.scalar_fields.findIndex(.cell, "temperature").?);
    try std.testing.expect(mesh.scalar_fields.findIndex(.point, "pressure") == null);
    try std.testing.expect(mesh.scalar_fields.get(99) == null);

    const temp_field = mesh.scalar_fields.get(temp_idx).?;
    try std.testing.expectEqual(ScalarDomain.point, temp_field.domain);
    try std.testing.expectEqualStrings("temperature", temp_field.name);
    try std.testing.expectEqual(ref_min, temp_field.range.min);
    try std.testing.expectEqual(ref_max, temp_field.range.max);

    const pres_field = mesh.scalar_fields.get(pres_idx).?;
    try std.testing.expectEqual(ScalarDomain.cell, pres_field.domain);
    try std.testing.expectEqual(@as(f32, -2.5), pres_field.range.min);
    try std.testing.expectEqual(@as(f32, 7.0), pres_field.range.max);

    // In-place edit followed by recomputeRange.
    pres_field.values[0] = -10.0;
    mesh.scalar_fields.recomputeRange(pres_idx);
    try std.testing.expectEqual(@as(f32, -10.0), mesh.scalar_fields.get(pres_idx).?.range.min);

    // Validation errors leave the catalog unchanged.
    try std.testing.expectError(error.DuplicateScalarField, mesh.addScalarField(gpa, .point, "temperature", &temp));
    try std.testing.expectError(error.ScalarLengthMismatch, mesh.addScalarField(gpa, .cell, "bad_len", &temp));
    try std.testing.expectError(error.InvalidScalarName, mesh.addScalarField(gpa, .cell, "", &.{ 0.0, 0.0 }));
    const long_name: [ScalarFieldCatalog.max_name_len + 1]u8 = @splat('a');
    try std.testing.expectError(error.InvalidScalarName, mesh.addScalarField(gpa, .cell, &long_name, &.{ 0.0, 0.0 }));
    try std.testing.expectEqual(@as(usize, 3), mesh.scalar_fields.fieldCount());

    // Owned registration transfers the buffer.
    const owned = try gpa.alloc(f32, 2);
    owned[0] = 3.0;
    owned[1] = 4.0;
    const owned_idx = try mesh.addScalarFieldOwned(gpa, .cell, "owned", owned);
    try std.testing.expectEqual(@as(f32, 4.0), mesh.scalar_fields.get(owned_idx).?.range.max);

    // Existing Vertex.scalar path is untouched.
    try std.testing.expect(!mesh.has_scalar);
}

test "ScalarFieldCatalog vector magnitude registration and empty-range handling" {
    const gpa = std.testing.allocator;
    var mesh = SoaMesh.empty;
    defer mesh.deinit(gpa);

    try mesh.appendVertex(gpa, .{ .x = 0, .y = 0, .z = 0 });
    try mesh.appendVertex(gpa, .{ .x = 1, .y = 0, .z = 0 });

    const vel = [_]f32{ 3.0, 4.0, 0.0, 0.0, 0.0, 2.0 };
    const mag_idx = try mesh.addVectorMagnitudeField(gpa, .point, "velocity", &vel, 3);
    const mag = mesh.scalar_fields.get(mag_idx).?;
    try std.testing.expectEqualStrings("velocity_mag", mag.name);
    try std.testing.expectApproxEqAbs(@as(f32, 5.0), mag.values[0], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 2.0), mag.values[1], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 2.0), mag.range.min, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 5.0), mag.range.max, 1e-6);

    try std.testing.expectError(error.ScalarLengthMismatch, mesh.addVectorMagnitudeField(gpa, .point, "v2", vel[0..5], 3));
    try std.testing.expectError(error.ScalarLengthMismatch, mesh.addVectorMagnitudeField(gpa, .point, "v3", &vel, 0));
    try std.testing.expectError(error.DuplicateScalarField, mesh.addVectorMagnitudeField(gpa, .point, "velocity", &vel, 3));

    // Catalog-level empty field (cell domain on a mesh without cells) has range 0..0.
    const empty_idx = try mesh.addScalarField(gpa, .cell, "no_cells", &.{});
    const empty_field = mesh.scalar_fields.get(empty_idx).?;
    try std.testing.expectEqual(@as(usize, 0), empty_field.values.len);
    try std.testing.expectEqual(@as(f32, 0.0), empty_field.range.min);
    try std.testing.expectEqual(@as(f32, 0.0), empty_field.range.max);

    // All-NaN values collapse to 0..0 so `min <= max` always holds.
    var catalog = ScalarFieldCatalog.empty;
    defer catalog.deinit(gpa);
    const nan = std.math.nan(f32);
    const nan_idx = try catalog.addField(gpa, .point, "nan", &.{ nan, nan });
    try std.testing.expectEqual(@as(f32, 0.0), catalog.get(nan_idx).?.range.min);
    try std.testing.expectError(error.InvalidComponentCount, catalog.addVectorMagnitude(gpa, .point, "w", &.{ 1.0, 2.0 }, 3));
}
