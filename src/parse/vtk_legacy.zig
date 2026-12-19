//! Legacy VTK (ASCII and big-endian BINARY) parser producing `SoaMesh`.
//! Supports `POLYDATA`, `UNSTRUCTURED_GRID` (VTK 4.x `CELLS`/`CELL_TYPES` and
//! VTK 5.x `OFFSETS`/`CONNECTIVITY`), `STRUCTURED_POINTS`, `STRUCTURED_GRID`, and
//! `RECTILINEAR_GRID` datasets. Named `POINT_DATA` / `CELL_DATA` arrays (`SCALARS`,
//! `FIELD` arrays, and `VECTORS` magnitudes) are registered in `SoaMesh.scalar_fields`,
//! and a dataset-level `FIELD` `TimeValue` / `TIME` array is reported as the step time.

const std = @import("std");
const soa = @import("data").soa_mesh;
const simd = @import("simd_scan.zig");

/// Errors returned by `parseVtkLegacy`.
pub const ParseError = error{
    InvalidHeader,
    UnsupportedFormat,
    UnsupportedDataset,
    InvalidNumber,
    InvalidCellIndex,
    TruncatedFile,
    UnexpectedEof,
    InvalidCount,
    OutOfMemory,
};

/// Data encoding declared on line 3 of a Legacy VTK file.
pub const Format = enum {
    ascii,
    /// Big-endian binary payloads.
    binary,
};

/// `DATASET` type of a Legacy VTK file.
pub const DatasetType = enum {
    polydata,
    unstructured_grid,
    structured_points,
    structured_grid,
    rectilinear_grid,
};

/// `FIELD` array names recognized as the step time, in the form they are reported.
pub const time_array_names = [_][]const u8{ "TimeValue", "TIME" };

/// Result of `parseVtkLegacyDetailed`: the mesh plus file-level metadata.
pub const LegacyParseResult = struct {
    mesh: soa.SoaMesh,
    format: Format,
    dataset: DatasetType,
    /// First finite value of the dataset-level `FIELD` array named `TimeValue` or `TIME`.
    time_value: ?f64 = null,
    /// Name of the array `time_value` came from (an entry of `time_array_names`,
    /// static memory), or `null` when the file has no time array.
    time_variable_name: ?[]const u8 = null,

    /// Releases the mesh.
    pub fn deinit(self: *LegacyParseResult, gpa: std.mem.Allocator) void {
        self.mesh.deinit(gpa);
        self.* = undefined;
    }
};

/// Step time found in dataset-level field data.
const TimeInfo = struct {
    value: ?f64 = null,
    name: ?[]const u8 = null,
};

/// Implicit geometry of structured datasets, materialized on first need.
const StructuredState = struct {
    dims: ?[3]u64 = null,
    origin: [3]f32 = .{ 0.0, 0.0, 0.0 },
    spacing: [3]f32 = .{ 1.0, 1.0, 1.0 },
    /// Owned `X_COORDINATES` / `Y_COORDINATES` / `Z_COORDINATES` of `RECTILINEAR_GRID`.
    coords: [3]?[]f32 = .{ null, null, null },
    generated: bool = false,

    fn deinit(self: *StructuredState, gpa: std.mem.Allocator) void {
        for (self.coords) |maybe_coords| {
            if (maybe_coords) |c| gpa.free(c);
        }
        self.coords = .{ null, null, null };
    }
};

const AttrDomain = enum {
    none,
    point,
    cell,
};

const PolySectionKind = enum {
    vertices,
    lines,
    polygons,
    triangle_strips,
};

const VtkDataType = enum {
    char,
    unsigned_char,
    short,
    unsigned_short,
    int,
    unsigned_int,
    long,
    unsigned_long,
    float,
    double,

    fn fromStr(s: []const u8) ?VtkDataType {
        if (std.ascii.eqlIgnoreCase(s, "float")) return .float;
        if (std.ascii.eqlIgnoreCase(s, "double")) return .double;
        if (std.ascii.eqlIgnoreCase(s, "int") or std.ascii.eqlIgnoreCase(s, "vtktypeint32")) return .int;
        if (std.ascii.eqlIgnoreCase(s, "unsigned_int") or std.ascii.eqlIgnoreCase(s, "vtktypeuint32")) return .unsigned_int;
        if (std.ascii.eqlIgnoreCase(s, "short")) return .short;
        if (std.ascii.eqlIgnoreCase(s, "unsigned_short")) return .unsigned_short;
        if (std.ascii.eqlIgnoreCase(s, "char")) return .char;
        if (std.ascii.eqlIgnoreCase(s, "unsigned_char")) return .unsigned_char;
        if (std.ascii.eqlIgnoreCase(s, "long") or std.ascii.eqlIgnoreCase(s, "vtktypeint64")) return .long;
        if (std.ascii.eqlIgnoreCase(s, "unsigned_long") or std.ascii.eqlIgnoreCase(s, "vtktypeuint64")) return .unsigned_long;
        return null;
    }

    fn byteSize(self: VtkDataType) u64 {
        return switch (self) {
            .char, .unsigned_char => 1,
            .short, .unsigned_short => 2,
            .int, .unsigned_int, .float => 4,
            .long, .unsigned_long, .double => 8,
        };
    }
};

const max_points: u64 = 64 * 1024 * 1024;
const max_cells: u64 = 64 * 1024 * 1024;
const max_cell_ints: u64 = 128 * 1024 * 1024;
const max_structured_points_with_data: u64 = 16_000_000;
const max_structured_points_no_data: u64 = 1_000_000;

const Reader = struct {
    data: []const u8,
    pos: usize = 0,

    fn remaining(self: *const Reader) usize {
        return self.data.len - self.pos;
    }

    fn nextLine(self: *Reader) ?[]const u8 {
        if (self.pos >= self.data.len) return null;
        const start = self.pos;
        const end = if (simd.findNewlineSimd(self.data, start)) |nl| blk: {
            self.pos = nl + 1;
            break :blk nl;
        } else blk: {
            self.pos = self.data.len;
            break :blk self.data.len;
        };
        var line = self.data[start..end];
        if (line.len > 0 and line[line.len - 1] == '\r') {
            line = line[0 .. line.len - 1];
        }
        return line;
    }

    fn nextNonEmptyLine(self: *Reader) ?[]const u8 {
        while (self.nextLine()) |line| {
            const trimmed = std.mem.trim(u8, line, " \t\r");
            if (trimmed.len > 0) return trimmed;
        }
        return null;
    }

    fn nextToken(self: *Reader) ?[]const u8 {
        var i = self.pos;
        while (i < self.data.len and isAsciiSpace(self.data[i])) : (i += 1) {}
        if (i >= self.data.len) {
            self.pos = self.data.len;
            return null;
        }
        const start = i;
        while (i < self.data.len and !isAsciiSpace(self.data[i])) : (i += 1) {}
        self.pos = i;
        return self.data[start..i];
    }

    fn readBytes(self: *Reader, n: usize) ParseError![]const u8 {
        if (n > self.remaining()) return error.TruncatedFile;
        const slice = self.data[self.pos .. self.pos + n];
        self.pos += n;
        return slice;
    }
};

fn isAsciiSpace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\r' or c == '\n';
}

/// Options controlling parallel BINARY fast-path parsing (`015` FR-005).
pub const ParseOptions = struct {
    /// Maximum worker threads (1 = single-threaded; clamped to 64 internally).
    max_threads: u32 = 1,
    /// Minimum element count required in a section before spawning threads.
    min_parallel_elements: usize = 262_144,
};

const max_parallel_workers: usize = 64;

fn parallelChunkCount(count: usize, opts: ParseOptions) usize {
    if (opts.max_threads <= 1 or count < opts.min_parallel_elements) return 1;
    const clamped = @min(@as(usize, opts.max_threads), max_parallel_workers);
    return @min(clamped, count);
}

/// Parses an ASCII or big-endian BINARY Legacy VTK buffer into an `SoaMesh`.
/// Use `parseVtkLegacyDetailed` to also obtain the dataset type and step time.
pub fn parseVtkLegacy(gpa: std.mem.Allocator, data: []const u8) ParseError!soa.SoaMesh {
    return parseVtkLegacyWithOptions(gpa, data, .{});
}

/// Parses a Legacy VTK buffer with caller-supplied `ParseOptions`.
pub fn parseVtkLegacyWithOptions(
    gpa: std.mem.Allocator,
    data: []const u8,
    opts: ParseOptions,
) ParseError!soa.SoaMesh {
    const result = try parseVtkLegacyDetailedWithOptions(gpa, data, opts);
    return result.mesh;
}

/// Parses an ASCII or big-endian BINARY Legacy VTK buffer, returning the mesh together
/// with its encoding, `DATASET` type, and dataset-level `FIELD` `TimeValue` / `TIME`.
/// The caller owns the result and must call `LegacyParseResult.deinit`.
pub fn parseVtkLegacyDetailed(gpa: std.mem.Allocator, data: []const u8) ParseError!LegacyParseResult {
    return parseVtkLegacyDetailedWithOptions(gpa, data, .{});
}

/// Detailed Legacy VTK parse with caller-supplied `ParseOptions`.
pub fn parseVtkLegacyDetailedWithOptions(
    gpa: std.mem.Allocator,
    data: []const u8,
    opts: ParseOptions,
) ParseError!LegacyParseResult {
    var reader = Reader{ .data = data };

    // Line 1: "# vtk DataFile Version ..."
    const line1 = reader.nextLine() orelse return error.InvalidHeader;
    if (!std.mem.startsWith(u8, line1, "# vtk DataFile Version")) {
        return error.InvalidHeader;
    }

    // Line 2: title (may be empty)
    _ = reader.nextLine() orelse return error.InvalidHeader;

    // Line 3: ASCII or BINARY (case-insensitive trim)
    const fmt_line = std.mem.trim(u8, reader.nextLine() orelse return error.InvalidHeader, " \t\r");
    const format: Format = if (std.ascii.eqlIgnoreCase(fmt_line, "ASCII"))
        .ascii
    else if (std.ascii.eqlIgnoreCase(fmt_line, "BINARY"))
        .binary
    else
        return error.UnsupportedFormat;

    // Line 4 (skipping blank lines): DATASET <TYPE>
    const dataset_line = reader.nextNonEmptyLine() orelse return error.InvalidHeader;
    var ds_toks = std.mem.tokenizeAny(u8, dataset_line, " \t");
    const ds_kw = ds_toks.next() orelse return error.InvalidHeader;
    if (!std.ascii.eqlIgnoreCase(ds_kw, "DATASET")) return error.InvalidHeader;
    const ds_type_str = ds_toks.next() orelse return error.UnsupportedDataset;
    if (ds_toks.next() != null) return error.InvalidHeader;

    const dataset: DatasetType = if (std.ascii.eqlIgnoreCase(ds_type_str, "POLYDATA"))
        .polydata
    else if (std.ascii.eqlIgnoreCase(ds_type_str, "UNSTRUCTURED_GRID"))
        .unstructured_grid
    else if (std.ascii.eqlIgnoreCase(ds_type_str, "STRUCTURED_POINTS"))
        .structured_points
    else if (std.ascii.eqlIgnoreCase(ds_type_str, "STRUCTURED_GRID"))
        .structured_grid
    else if (std.ascii.eqlIgnoreCase(ds_type_str, "RECTILINEAR_GRID"))
        .rectilinear_grid
    else
        return error.UnsupportedDataset;

    var mesh: soa.SoaMesh = .empty;
    errdefer mesh.deinit(gpa);

    var scratch_indices: std.ArrayList(u32) = .empty;
    defer scratch_indices.deinit(gpa);

    var structured: StructuredState = .{};
    defer structured.deinit(gpa);

    var time: TimeInfo = .{};

    var has_points = false;
    var attr_domain: AttrDomain = .none;
    var attr_count: usize = 0;

    while (reader.nextNonEmptyLine()) |line| {
        var toks = std.mem.tokenizeAny(u8, line, " \t");
        const kw = toks.next() orelse continue;

        if (std.ascii.eqlIgnoreCase(kw, "DIMENSIONS")) {
            if (!isStructured(dataset) or structured.generated or has_points) return error.InvalidHeader;
            const nx = try parseCount64(toks.next() orelse return error.InvalidHeader);
            const ny = try parseCount64(toks.next() orelse return error.InvalidHeader);
            const nz = try parseCount64(toks.next() orelse return error.InvalidHeader);
            if (toks.next() != null) return error.InvalidHeader;
            if (nx == 0 or ny == 0 or nz == 0) return error.InvalidCount;
            const xy = std.math.mul(u64, nx, ny) catch return error.InvalidCount;
            const total = std.math.mul(u64, xy, nz) catch return error.InvalidCount;
            if (total > max_structured_points_with_data) return error.InvalidCount;
            structured.dims = .{ nx, ny, nz };
        } else if (std.ascii.eqlIgnoreCase(kw, "ORIGIN")) {
            if (dataset != .structured_points or structured.generated) return error.InvalidHeader;
            structured.origin[0] = try parseFiniteF32(toks.next() orelse return error.InvalidHeader);
            structured.origin[1] = try parseFiniteF32(toks.next() orelse return error.InvalidHeader);
            structured.origin[2] = try parseFiniteF32(toks.next() orelse return error.InvalidHeader);
            if (toks.next() != null) return error.InvalidHeader;
        } else if (std.ascii.eqlIgnoreCase(kw, "SPACING") or std.ascii.eqlIgnoreCase(kw, "ASPECT_RATIO")) {
            if (dataset != .structured_points or structured.generated) return error.InvalidHeader;
            structured.spacing[0] = try parseFiniteF32(toks.next() orelse return error.InvalidHeader);
            structured.spacing[1] = try parseFiniteF32(toks.next() orelse return error.InvalidHeader);
            structured.spacing[2] = try parseFiniteF32(toks.next() orelse return error.InvalidHeader);
            if (toks.next() != null) return error.InvalidHeader;
        } else if (coordinateAxis(kw)) |axis| {
            if (dataset != .rectilinear_grid or structured.generated) return error.InvalidHeader;
            if (structured.coords[axis] != null) return error.InvalidHeader;
            structured.coords[axis] = try parseCoordinates(gpa, &reader, format, &toks, structured.dims, axis);
            attr_domain = .none;
        } else if (std.ascii.eqlIgnoreCase(kw, "POINTS")) {
            if (dataset == .structured_points or dataset == .rectilinear_grid or has_points) {
                return error.InvalidHeader;
            }
            if (dataset == .structured_grid) {
                const dims = structured.dims orelse return error.InvalidHeader;
                try parsePoints(gpa, &reader, format, &toks, &mesh, opts);
                if (dims[0] * dims[1] * dims[2] != mesh.vertexCount()) return error.InvalidCount;
                mesh.appendStructuredCells(gpa, dimsToU32(dims)) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => return error.InvalidCount,
                };
                structured.generated = true;
            } else {
                try parsePoints(gpa, &reader, format, &toks, &mesh, opts);
            }
            has_points = true;
            attr_domain = .none;
        } else if (std.ascii.eqlIgnoreCase(kw, "VERTICES")) {
            if (dataset != .polydata) return error.InvalidHeader;
            try parsePolySection(gpa, &reader, format, &toks, .vertices, &mesh, &scratch_indices, opts);
            attr_domain = .none;
        } else if (std.ascii.eqlIgnoreCase(kw, "LINES")) {
            if (dataset != .polydata) return error.InvalidHeader;
            try parsePolySection(gpa, &reader, format, &toks, .lines, &mesh, &scratch_indices, opts);
            attr_domain = .none;
        } else if (std.ascii.eqlIgnoreCase(kw, "POLYGONS")) {
            if (dataset != .polydata) return error.InvalidHeader;
            try parsePolySection(gpa, &reader, format, &toks, .polygons, &mesh, &scratch_indices, opts);
            attr_domain = .none;
        } else if (std.ascii.eqlIgnoreCase(kw, "TRIANGLE_STRIPS")) {
            if (dataset != .polydata) return error.InvalidHeader;
            try parsePolySection(gpa, &reader, format, &toks, .triangle_strips, &mesh, &scratch_indices, opts);
            attr_domain = .none;
        } else if (std.ascii.eqlIgnoreCase(kw, "CELLS")) {
            if (dataset != .unstructured_grid) return error.InvalidHeader;
            try parseUnstructuredCells(gpa, &reader, format, &toks, &mesh, &scratch_indices);
            attr_domain = .none;
        } else if (std.ascii.eqlIgnoreCase(kw, "CELL_TYPES")) {
            if (dataset != .unstructured_grid) return error.InvalidHeader;
            try parseCellTypes(&reader, format, &toks, &mesh);
            attr_domain = .none;
        } else if (std.ascii.eqlIgnoreCase(kw, "POINT_DATA")) {
            const count64 = try parseCount64(toks.next() orelse return error.InvalidHeader);
            if (toks.next() != null) return error.InvalidHeader;
            try ensureStructuredGeometry(gpa, &structured, dataset, &reader, &mesh, count64);
            if (count64 != mesh.vertexCount()) return error.InvalidCount;
            attr_domain = .point;
            attr_count = @intCast(count64);
        } else if (std.ascii.eqlIgnoreCase(kw, "CELL_DATA")) {
            const count64 = try parseCount64(toks.next() orelse return error.InvalidHeader);
            if (toks.next() != null) return error.InvalidHeader;
            try ensureStructuredGeometry(gpa, &structured, dataset, &reader, &mesh, null);
            if (count64 > max_cells) return error.InvalidCount;
            if (count64 != mesh.cellCount()) return error.InvalidCount;
            attr_domain = .cell;
            attr_count = @intCast(count64);
        } else if (std.ascii.eqlIgnoreCase(kw, "SCALARS")) {
            if (attr_domain == .none) return error.InvalidHeader;
            try parseScalars(gpa, &reader, format, &toks, attr_domain, attr_count, &mesh, opts);
        } else if (std.ascii.eqlIgnoreCase(kw, "COLOR_SCALARS")) {
            if (attr_domain == .none) return error.InvalidHeader;
            _ = toks.next() orelse return error.InvalidHeader; // name
            const ncomp = try parseCount64(toks.next() orelse return error.InvalidHeader);
            if (ncomp == 0 or ncomp > 64) return error.InvalidCount;
            const dt: VtkDataType = if (format == .binary) .unsigned_char else .float;
            try skipDataValues(&reader, format, dt, @as(u64, attr_count) * ncomp);
        } else if (std.ascii.eqlIgnoreCase(kw, "VECTORS")) {
            if (attr_domain == .none) return error.InvalidHeader;
            const name = toks.next() orelse return error.InvalidHeader;
            const dt_str = toks.next() orelse return error.InvalidHeader;
            const dt = VtkDataType.fromStr(dt_str) orelse return error.InvalidHeader;
            const values = try readValueBuffer(gpa, &reader, format, dt, @as(u64, attr_count) * 3);
            defer gpa.free(values);
            try registerVectorMagnitude(gpa, &mesh, attr_domain, name, values, 3);
        } else if (std.ascii.eqlIgnoreCase(kw, "NORMALS")) {
            if (attr_domain == .none) return error.InvalidHeader;
            _ = toks.next() orelse return error.InvalidHeader; // name
            const dt_str = toks.next() orelse return error.InvalidHeader;
            const dt = VtkDataType.fromStr(dt_str) orelse return error.InvalidHeader;
            try skipDataValues(&reader, format, dt, @as(u64, attr_count) * 3);
        } else if (std.ascii.eqlIgnoreCase(kw, "TENSORS")) {
            if (attr_domain == .none) return error.InvalidHeader;
            _ = toks.next() orelse return error.InvalidHeader; // name
            const dt_str = toks.next() orelse return error.InvalidHeader;
            const dt = VtkDataType.fromStr(dt_str) orelse return error.InvalidHeader;
            try skipDataValues(&reader, format, dt, @as(u64, attr_count) * 9);
        } else if (std.ascii.eqlIgnoreCase(kw, "TCOORDS")) {
            if (attr_domain == .none) return error.InvalidHeader;
            _ = toks.next() orelse return error.InvalidHeader; // name
            const dim = try parseCount64(toks.next() orelse return error.InvalidHeader);
            if (dim == 0 or dim > 4) return error.InvalidCount;
            const dt_str = toks.next() orelse return error.InvalidHeader;
            const dt = VtkDataType.fromStr(dt_str) orelse return error.InvalidHeader;
            try skipDataValues(&reader, format, dt, @as(u64, attr_count) * dim);
        } else if (std.ascii.eqlIgnoreCase(kw, "LOOKUP_TABLE")) {
            if (attr_domain == .none) return error.InvalidHeader;
            _ = toks.next() orelse return error.InvalidHeader; // table name
            if (toks.next()) |size_tok| {
                const lut_size = try parseCount64(size_tok);
                try skipLookupTable(&reader, format, lut_size);
            }
        } else if (std.ascii.eqlIgnoreCase(kw, "FIELD")) {
            // Outside POINT_DATA / CELL_DATA this is dataset-level field data (e.g. TimeValue).
            _ = toks.next() orelse return error.InvalidHeader; // field name
            const num_arrays = try parseCount64(toks.next() orelse return error.InvalidHeader);
            if (num_arrays > 1024) return error.InvalidCount;
            try parseFieldArrays(gpa, &reader, format, num_arrays, attr_domain, attr_count, &mesh, &time);
        } else {
            return error.InvalidHeader;
        }
    }

    try ensureStructuredGeometry(gpa, &structured, dataset, &reader, &mesh, null);

    return .{
        .mesh = mesh,
        .format = format,
        .dataset = dataset,
        .time_value = time.value,
        .time_variable_name = time.name,
    };
}

fn isStructured(dataset: DatasetType) bool {
    return switch (dataset) {
        .structured_points, .structured_grid, .rectilinear_grid => true,
        .polydata, .unstructured_grid => false,
    };
}

/// Returns 0, 1, or 2 for `X_COORDINATES`, `Y_COORDINATES`, or `Z_COORDINATES`.
fn coordinateAxis(kw: []const u8) ?usize {
    if (std.ascii.eqlIgnoreCase(kw, "X_COORDINATES")) return 0;
    if (std.ascii.eqlIgnoreCase(kw, "Y_COORDINATES")) return 1;
    if (std.ascii.eqlIgnoreCase(kw, "Z_COORDINATES")) return 2;
    return null;
}

/// Converts validated grid dimensions (product at most `max_structured_points_with_data`).
fn dimsToU32(dims: [3]u64) [3]u32 {
    return .{ @intCast(dims[0]), @intCast(dims[1]), @intCast(dims[2]) };
}

/// Checks the implicit point count of a structured grid before generating it.
/// With `point_data_count`, the count must match and be backed by enough remaining bytes;
/// otherwise the smaller `max_structured_points_no_data` limit applies.
fn checkStructuredSize(dims: [3]u64, remaining: usize, point_data_count: ?u64) ParseError!void {
    if (dims[0] == 0 or dims[1] == 0 or dims[2] == 0) return error.InvalidCount;
    const xy = std.math.mul(u64, dims[0], dims[1]) catch return error.InvalidCount;
    const total = std.math.mul(u64, xy, dims[2]) catch return error.InvalidCount;
    if (point_data_count) |count| {
        if (count != total) return error.InvalidCount;
        if (total > max_structured_points_with_data or total > remaining) {
            return error.TruncatedFile;
        }
    } else if (total > max_structured_points_no_data) {
        return error.InvalidCount;
    }
}

/// Generates the implicit points and cells of `STRUCTURED_POINTS` / `RECTILINEAR_GRID`
/// once, before the first attribute section or at end of file. No-op for other datasets
/// or when already generated; `STRUCTURED_GRID` must have read its `POINTS` by then.
fn ensureStructuredGeometry(
    gpa: std.mem.Allocator,
    st: *StructuredState,
    dataset: DatasetType,
    reader: *const Reader,
    mesh: *soa.SoaMesh,
    point_data_count: ?u64,
) ParseError!void {
    if (st.generated) return;
    switch (dataset) {
        .polydata, .unstructured_grid => return,
        .structured_grid => return error.InvalidHeader,
        .structured_points => {
            const dims = st.dims orelse return error.InvalidHeader;
            try checkStructuredSize(dims, reader.remaining(), point_data_count);
            try generateStructuredPoints(gpa, dims, st.origin, st.spacing, mesh);
            mesh.appendStructuredCells(gpa, dimsToU32(dims)) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return error.InvalidCount,
            };
        },
        .rectilinear_grid => {
            const xc = st.coords[0] orelse return error.InvalidHeader;
            const yc = st.coords[1] orelse return error.InvalidHeader;
            const zc = st.coords[2] orelse return error.InvalidHeader;
            const dims = [3]u64{ xc.len, yc.len, zc.len };
            if (st.dims) |declared| {
                if (!std.mem.eql(u64, &declared, &dims)) return error.InvalidCount;
            }
            try checkStructuredSize(dims, reader.remaining(), point_data_count);
            mesh.buildRectilinearGrid(gpa, xc, yc, zc) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return error.InvalidCount,
            };
        },
    }
    st.generated = true;
}

/// Parses `<n> <dataType>` and `n` finite coordinates of one `RECTILINEAR_GRID` axis.
/// Returns an owned slice.
fn parseCoordinates(
    gpa: std.mem.Allocator,
    reader: *Reader,
    format: Format,
    toks: *std.mem.TokenIterator(u8, .any),
    declared_dims: ?[3]u64,
    axis: usize,
) ParseError![]f32 {
    const n64 = try parseCount64(toks.next() orelse return error.InvalidHeader);
    const dt_str = toks.next() orelse return error.InvalidHeader;
    if (toks.next() != null) return error.InvalidHeader;
    const dt = VtkDataType.fromStr(dt_str) orelse return error.InvalidHeader;
    if (n64 == 0 or n64 > max_structured_points_with_data) return error.InvalidCount;
    if (declared_dims) |dims| {
        if (dims[axis] != n64) return error.InvalidCount;
    }

    const coords = try readValueBuffer(gpa, reader, format, dt, n64);
    errdefer gpa.free(coords);
    if (!allFinite(coords)) return error.InvalidNumber;
    return coords;
}

fn generateStructuredPoints(
    gpa: std.mem.Allocator,
    dims: [3]u64,
    origin: [3]f32,
    spacing: [3]f32,
    mesh: *soa.SoaMesh,
) ParseError!void {
    const nx: usize = @intCast(dims[0]);
    const ny: usize = @intCast(dims[1]);
    const nz: usize = @intCast(dims[2]);
    const total: usize = nx * ny * nz;
    try mesh.reserveVertices(gpa, total);

    for (0..nz) |kz| {
        const z = origin[2] + @as(f32, @floatFromInt(kz)) * spacing[2];
        if (!std.math.isFinite(z)) return error.InvalidNumber;
        for (0..ny) |ky| {
            const y = origin[1] + @as(f32, @floatFromInt(ky)) * spacing[1];
            if (!std.math.isFinite(y)) return error.InvalidNumber;
            for (0..nx) |kx| {
                const x = origin[0] + @as(f32, @floatFromInt(kx)) * spacing[0];
                if (!std.math.isFinite(x)) return error.InvalidNumber;
                try mesh.appendVertex(gpa, .{ .x = x, .y = y, .z = z });
            }
        }
    }
}

fn parsePoints(
    gpa: std.mem.Allocator,
    reader: *Reader,
    format: Format,
    toks: *std.mem.TokenIterator(u8, .any),
    mesh: *soa.SoaMesh,
    opts: ParseOptions,
) ParseError!void {
    const n64 = try parseCount64(toks.next() orelse return error.InvalidHeader);
    const dt_str = toks.next() orelse return error.InvalidHeader;
    if (toks.next() != null) return error.InvalidHeader;
    const dt = VtkDataType.fromStr(dt_str) orelse return error.InvalidHeader;

    // Fuzz-safety guard before any reservation.
    if (n64 > max_points) return error.TruncatedFile;
    const elem_size = dt.byteSize();
    switch (format) {
        .binary => {
            const bytes_needed = n64 * 3 * elem_size;
            if (bytes_needed > reader.remaining()) return error.TruncatedFile;
        },
        .ascii => {
            if (n64 * 5 > reader.remaining()) return error.TruncatedFile;
        },
    }

    const n: usize = @intCast(n64);
    if (n == 0) return;

    if (format == .binary and (dt == .float or dt == .double)) {
        const bytes_needed: usize = @intCast(n64 * 3 * elem_size);
        const raw = reader.data[reader.pos .. reader.pos + bytes_needed];
        const base = mesh.vertices.len;
        try mesh.vertices.resize(gpa, base + n);
        errdefer mesh.vertices.shrinkRetainingCapacity(base);

        const slice = mesh.vertices.slice();
        const xs = slice.items(.x)[base..];
        const ys = slice.items(.y)[base..];
        const zs = slice.items(.z)[base..];
        const scalars = slice.items(.scalar)[base..];
        @memset(scalars, 0.0);

        if (!runBinaryPointsParallel(raw, dt, xs, ys, zs, opts)) {
            return error.InvalidNumber;
        }
        reader.pos += bytes_needed;
        return;
    }

    try mesh.reserveVertices(gpa, mesh.vertices.len + n);

    for (0..n) |_| {
        const x = try readScalarAsF32(reader, format, dt);
        const y = try readScalarAsF32(reader, format, dt);
        const z = try readScalarAsF32(reader, format, dt);
        if (!std.math.isFinite(x) or !std.math.isFinite(y) or !std.math.isFinite(z)) {
            return error.InvalidNumber;
        }
        try mesh.appendVertex(gpa, .{ .x = x, .y = y, .z = z });
    }
}

/// Decodes big-endian BINARY `float` or `double` XYZ triples into disjoint SoA slices.
/// Returns `false` if any decoded coordinate is non-finite (NaN or Inf).
fn decodeBinaryPointsChunk(raw: []const u8, dt: VtkDataType, xs: []f32, ys: []f32, zs: []f32) bool {
    const n = xs.len;
    if (dt == .float) {
        for (0..n) |i| {
            const off = i * 12;
            const x: f32 = @bitCast(std.mem.readInt(u32, raw[off..][0..4], .big));
            const y: f32 = @bitCast(std.mem.readInt(u32, raw[off + 4 ..][0..4], .big));
            const z: f32 = @bitCast(std.mem.readInt(u32, raw[off + 8 ..][0..4], .big));
            if (!std.math.isFinite(x) or !std.math.isFinite(y) or !std.math.isFinite(z)) {
                return false;
            }
            xs[i] = x;
            ys[i] = y;
            zs[i] = z;
        }
    } else {
        for (0..n) |i| {
            const off = i * 24;
            const x: f32 = @floatCast(@as(f64, @bitCast(std.mem.readInt(u64, raw[off..][0..8], .big))));
            const y: f32 = @floatCast(@as(f64, @bitCast(std.mem.readInt(u64, raw[off + 8 ..][0..8], .big))));
            const z: f32 = @floatCast(@as(f64, @bitCast(std.mem.readInt(u64, raw[off + 16 ..][0..8], .big))));
            if (!std.math.isFinite(x) or !std.math.isFinite(y) or !std.math.isFinite(z)) {
                return false;
            }
            xs[i] = x;
            ys[i] = y;
            zs[i] = z;
        }
    }
    return true;
}

const TriChunkStatus = enum {
    ok,
    non_triangle,
    invalid_index,
};

/// Decodes big-endian BINARY `(3, i0, i1, i2)` triangle tuples into disjoint output slices.
/// Stops immediately on `k != 3` (caller rolls back and falls back to the general loop)
/// or on negative / out-of-bounds vertex index.
fn decodeBinaryTrianglesChunk(
    raw: []const u8,
    v_count: u32,
    conn_offset_base: usize,
    offsets: []u32,
    conn: []u32,
) TriChunkStatus {
    const n = offsets.len;
    for (0..n) |i| {
        const off = i * 16;
        const k = std.mem.readInt(u32, raw[off..][0..4], .big);
        if (k != 3) return .non_triangle;
        const v0 = std.mem.readInt(u32, raw[off + 4 ..][0..4], .big);
        const v1 = std.mem.readInt(u32, raw[off + 8 ..][0..4], .big);
        const v2 = std.mem.readInt(u32, raw[off + 12 ..][0..4], .big);
        if (v0 >= v_count or v1 >= v_count or v2 >= v_count) return .invalid_index;
        const c_off = i * 3;
        conn[c_off] = v0;
        conn[c_off + 1] = v1;
        conn[c_off + 2] = v2;
        offsets[i] = @intCast(conn_offset_base + c_off + 3);
    }
    return .ok;
}

/// Decodes big-endian BINARY `float` or `double` scalar values into `dst`.
/// Returns `true` iff every decoded value is finite.
fn decodeBinaryScalarsChunk(raw: []const u8, dt: VtkDataType, dst: []f32) bool {
    var all_fin = true;
    if (dt == .float) {
        for (dst, 0..) |*out, i| {
            const v: f32 = @bitCast(std.mem.readInt(u32, raw[i * 4 ..][0..4], .big));
            if (!std.math.isFinite(v)) all_fin = false;
            out.* = v;
        }
    } else {
        for (dst, 0..) |*out, i| {
            const v: f32 = @floatCast(@as(f64, @bitCast(std.mem.readInt(u64, raw[i * 8 ..][0..8], .big))));
            if (!std.math.isFinite(v)) all_fin = false;
            out.* = v;
        }
    }
    return all_fin;
}

fn runBinaryPointsParallel(
    raw: []const u8,
    dt: VtkDataType,
    xs: []f32,
    ys: []f32,
    zs: []f32,
    opts: ParseOptions,
) bool {
    const n = xs.len;
    const workers = parallelChunkCount(n, opts);
    if (workers <= 1) return decodeBinaryPointsChunk(raw, dt, xs, ys, zs);

    const stride: usize = if (dt == .float) 12 else 24;
    const ChunkJob = struct {
        raw: []const u8,
        dt: VtkDataType,
        xs: []f32,
        ys: []f32,
        zs: []f32,
        ok: bool = true,
        fn run(self: *@This()) void {
            self.ok = decodeBinaryPointsChunk(self.raw, self.dt, self.xs, self.ys, self.zs);
        }
    };

    var jobs: [max_parallel_workers]ChunkJob = undefined;
    var threads: [max_parallel_workers]std.Thread = undefined;
    const chunk_len = (n + workers - 1) / workers;
    var active: usize = 0;
    for (0..workers) |w| {
        const start = w * chunk_len;
        if (start >= n) break;
        const end = @min(start + chunk_len, n);
        jobs[active] = .{
            .raw = raw[start * stride .. end * stride],
            .dt = dt,
            .xs = xs[start..end],
            .ys = ys[start..end],
            .zs = zs[start..end],
        };
        active += 1;
    }

    var spawned: usize = 0;
    var sync_from: usize = active;
    for (1..active) |w| {
        threads[spawned] = std.Thread.spawn(.{}, ChunkJob.run, .{&jobs[w]}) catch {
            sync_from = w;
            break;
        };
        spawned += 1;
    }
    jobs[0].run();
    for (sync_from..active) |w| jobs[w].run();
    for (0..spawned) |t| threads[t].join();

    for (0..active) |w| {
        if (!jobs[w].ok) return false;
    }
    return true;
}

fn runBinaryTrianglesParallel(
    raw: []const u8,
    v_count: u32,
    conn_base: usize,
    offsets: []u32,
    conn: []u32,
    opts: ParseOptions,
) TriChunkStatus {
    const n = offsets.len;
    const workers = parallelChunkCount(n, opts);
    if (workers <= 1) return decodeBinaryTrianglesChunk(raw, v_count, conn_base, offsets, conn);

    const ChunkJob = struct {
        raw: []const u8,
        v_count: u32,
        conn_offset_base: usize,
        offsets: []u32,
        conn: []u32,
        status: TriChunkStatus = .ok,
        fn run(self: *@This()) void {
            self.status = decodeBinaryTrianglesChunk(
                self.raw,
                self.v_count,
                self.conn_offset_base,
                self.offsets,
                self.conn,
            );
        }
    };

    var jobs: [max_parallel_workers]ChunkJob = undefined;
    var threads: [max_parallel_workers]std.Thread = undefined;
    const chunk_len = (n + workers - 1) / workers;
    var active: usize = 0;
    for (0..workers) |w| {
        const start = w * chunk_len;
        if (start >= n) break;
        const end = @min(start + chunk_len, n);
        jobs[active] = .{
            .raw = raw[start * 16 .. end * 16],
            .v_count = v_count,
            .conn_offset_base = conn_base + start * 3,
            .offsets = offsets[start..end],
            .conn = conn[start * 3 .. end * 3],
        };
        active += 1;
    }

    var spawned: usize = 0;
    var sync_from: usize = active;
    for (1..active) |w| {
        threads[spawned] = std.Thread.spawn(.{}, ChunkJob.run, .{&jobs[w]}) catch {
            sync_from = w;
            break;
        };
        spawned += 1;
    }
    jobs[0].run();
    for (sync_from..active) |w| jobs[w].run();
    for (0..spawned) |t| threads[t].join();

    // Mixed cells can misalign later chunks, so ANY `.non_triangle` takes priority.
    var saw_invalid_index = false;
    for (0..active) |w| {
        switch (jobs[w].status) {
            .non_triangle => return .non_triangle,
            .invalid_index => saw_invalid_index = true,
            .ok => {},
        }
    }
    return if (saw_invalid_index) .invalid_index else .ok;
}

fn runBinaryScalarsParallel(raw: []const u8, dt: VtkDataType, dst: []f32, opts: ParseOptions) bool {
    const n = dst.len;
    const workers = parallelChunkCount(n, opts);
    if (workers <= 1) return decodeBinaryScalarsChunk(raw, dt, dst);

    const stride: usize = if (dt == .float) 4 else 8;
    const ChunkJob = struct {
        raw: []const u8,
        dt: VtkDataType,
        dst: []f32,
        all_fin: bool = true,
        fn run(self: *@This()) void {
            self.all_fin = decodeBinaryScalarsChunk(self.raw, self.dt, self.dst);
        }
    };

    var jobs: [max_parallel_workers]ChunkJob = undefined;
    var threads: [max_parallel_workers]std.Thread = undefined;
    const chunk_len = (n + workers - 1) / workers;
    var active: usize = 0;
    for (0..workers) |w| {
        const start = w * chunk_len;
        if (start >= n) break;
        const end = @min(start + chunk_len, n);
        jobs[active] = .{
            .raw = raw[start * stride .. end * stride],
            .dt = dt,
            .dst = dst[start..end],
        };
        active += 1;
    }

    var spawned: usize = 0;
    var sync_from: usize = active;
    for (1..active) |w| {
        threads[spawned] = std.Thread.spawn(.{}, ChunkJob.run, .{&jobs[w]}) catch {
            sync_from = w;
            break;
        };
        spawned += 1;
    }
    jobs[0].run();
    for (sync_from..active) |w| jobs[w].run();
    for (0..spawned) |t| threads[t].join();

    var all_fin = true;
    for (0..active) |w| {
        if (!jobs[w].all_fin) all_fin = false;
    }
    return all_fin;
}

fn parsePolySection(
    gpa: std.mem.Allocator,
    reader: *Reader,
    format: Format,
    toks: *std.mem.TokenIterator(u8, .any),
    kind: PolySectionKind,
    mesh: *soa.SoaMesh,
    scratch: *std.ArrayList(u32),
    opts: ParseOptions,
) ParseError!void {
    const num_cells64 = try parseCount64(toks.next() orelse return error.InvalidHeader);
    const total_ints64 = try parseCount64(toks.next() orelse return error.InvalidHeader);
    if (toks.next() != null) return error.InvalidHeader;

    try validateCellHeaderBounds(format, num_cells64, total_ints64, reader.remaining(), true);

    const num_cells: usize = @intCast(num_cells64);
    const total_ints: usize = @intCast(total_ints64);
    const cell_base = mesh.cellCount();
    const conn_base = mesh.cell_connectivity.items.len;
    try mesh.reserveCells(
        gpa,
        cell_base + num_cells,
        conn_base + (total_ints - num_cells),
    );

    const v_count = mesh.vertexCount();

    if (format == .binary and kind == .polygons and num_cells > 0 and total_ints == num_cells * 4) {
        if (std.math.cast(u32, conn_base + num_cells * 3) == null) return error.InvalidCount;
        const v_count_u32: u32 = @intCast(v_count);
        const start_pos = reader.pos;
        const bytes_needed = total_ints * 4;
        const raw = reader.data[start_pos .. start_pos + bytes_needed];

        mesh.cell_types.items.len = cell_base + num_cells;
        mesh.cell_offsets.items.len = cell_base + num_cells;
        mesh.cell_connectivity.items.len = conn_base + num_cells * 3;

        const status = runBinaryTrianglesParallel(
            raw,
            v_count_u32,
            conn_base,
            mesh.cell_offsets.items[cell_base..],
            mesh.cell_connectivity.items[conn_base..],
            opts,
        );
        switch (status) {
            .ok => {
                @memset(mesh.cell_types.items[cell_base..], .triangle);
                reader.pos = start_pos + bytes_needed;
                return;
            },
            .invalid_index => {
                mesh.cell_types.items.len = cell_base;
                mesh.cell_offsets.items.len = cell_base;
                mesh.cell_connectivity.items.len = conn_base;
                return error.InvalidCellIndex;
            },
            .non_triangle => {
                // Mixed polygon section whose average size happened to be 4 ints/cell;
                // roll back lengths and fall through to the exact general loop.
                mesh.cell_types.items.len = cell_base;
                mesh.cell_offsets.items.len = cell_base;
                mesh.cell_connectivity.items.len = conn_base;
                reader.pos = start_pos;
            },
        }
    }

    var ints_read: usize = 0;

    for (0..num_cells) |_| {
        const k_i64 = try readInt32TokenOrBin(reader, format);
        if (k_i64 < 1) return error.InvalidCellIndex;
        const k: usize = @intCast(k_i64);
        if (k > total_ints - (ints_read + 1)) return error.TruncatedFile;

        scratch.clearRetainingCapacity();
        try scratch.ensureTotalCapacity(gpa, k);
        for (0..k) |_| {
            const idx_i64 = try readInt32TokenOrBin(reader, format);
            if (idx_i64 < 0 or @as(u64, @intCast(idx_i64)) >= v_count) {
                return error.InvalidCellIndex;
            }
            scratch.appendAssumeCapacity(@intCast(idx_i64));
        }
        ints_read += 1 + k;

        const ctype: soa.CellType = switch (kind) {
            .vertices => if (k == 1) .vertex else .poly_vertex,
            .lines => if (k == 2) .line else .poly_line,
            .polygons => if (k == 3) .triangle else if (k == 4) .quad else .polygon,
            .triangle_strips => .triangle_strip,
        };
        mesh.appendCell(gpa, ctype, scratch.items) catch |err| switch (err) {
            error.ConnectivityOverflow => return error.InvalidCount,
            error.OutOfMemory => return error.OutOfMemory,
        };
    }

    if (ints_read != total_ints) return error.InvalidCount;
}

fn parseUnstructuredCells(
    gpa: std.mem.Allocator,
    reader: *Reader,
    format: Format,
    toks: *std.mem.TokenIterator(u8, .any),
    mesh: *soa.SoaMesh,
    scratch: *std.ArrayList(u32),
) ParseError!void {
    const a64 = try parseCount64(toks.next() orelse return error.InvalidHeader);
    const b64 = try parseCount64(toks.next() orelse return error.InvalidHeader);
    if (toks.next() != null) return error.InvalidHeader;

    // Detect VTK 5.x OFFSETS / CONNECTIVITY format vs legacy VTK 4.x <n> <size>.
    const saved_pos = reader.pos;
    const maybe_next_line = reader.nextNonEmptyLine();
    if (maybe_next_line) |next_line| {
        var next_toks = std.mem.tokenizeAny(u8, next_line, " \t");
        if (next_toks.next()) |first_tok| {
            if (std.ascii.eqlIgnoreCase(first_tok, "OFFSETS")) {
                try parseUnstructuredCellsV5(
                    gpa,
                    reader,
                    format,
                    a64,
                    b64,
                    &next_toks,
                    mesh,
                    scratch,
                );
                return;
            }
        }
    }
    reader.pos = saved_pos;

    // Legacy VTK 4.x CELLS <numCells> <totalInts>.
    try validateCellHeaderBounds(format, a64, b64, reader.remaining(), true);

    const num_cells: usize = @intCast(a64);
    const total_ints: usize = @intCast(b64);
    try mesh.reserveCells(
        gpa,
        mesh.cellCount() + num_cells,
        mesh.cell_connectivity.items.len + (total_ints - num_cells),
    );

    const v_count = mesh.vertexCount();
    var ints_read: usize = 0;

    for (0..num_cells) |_| {
        const k_i64 = try readInt32TokenOrBin(reader, format);
        if (k_i64 < 1) return error.InvalidCellIndex;
        const k: usize = @intCast(k_i64);
        if (k > total_ints - (ints_read + 1)) return error.TruncatedFile;

        scratch.clearRetainingCapacity();
        try scratch.ensureTotalCapacity(gpa, k);
        for (0..k) |_| {
            const idx_i64 = try readInt32TokenOrBin(reader, format);
            if (idx_i64 < 0 or @as(u64, @intCast(idx_i64)) >= v_count) {
                return error.InvalidCellIndex;
            }
            scratch.appendAssumeCapacity(@intCast(idx_i64));
        }
        ints_read += 1 + k;

        mesh.appendCell(gpa, defaultCellTypeForCount(k), scratch.items) catch |err| switch (err) {
            error.ConnectivityOverflow => return error.InvalidCount,
            error.OutOfMemory => return error.OutOfMemory,
        };
    }

    if (ints_read != total_ints) return error.InvalidCount;
}

fn parseUnstructuredCellsV5(
    gpa: std.mem.Allocator,
    reader: *Reader,
    format: Format,
    n_offsets64: u64,
    n_conn64: u64,
    offsets_toks: *std.mem.TokenIterator(u8, .any),
    mesh: *soa.SoaMesh,
    scratch: *std.ArrayList(u32),
) ParseError!void {
    const off_dt_str = offsets_toks.next() orelse return error.InvalidHeader;
    if (offsets_toks.next() != null) return error.InvalidHeader;
    const off_dt = VtkDataType.fromStr(off_dt_str) orelse return error.InvalidHeader;

    if (n_offsets64 == 0 or n_offsets64 > max_cells + 1 or n_conn64 > max_cell_ints) {
        return error.TruncatedFile;
    }
    switch (format) {
        .binary => {
            if (n_offsets64 * off_dt.byteSize() > reader.remaining()) return error.TruncatedFile;
        },
        .ascii => {
            if (n_offsets64 > reader.remaining()) return error.TruncatedFile;
        },
    }

    const n_offsets: usize = @intCast(n_offsets64);
    const n_cells: usize = n_offsets - 1;
    const n_conn: usize = @intCast(n_conn64);

    scratch.clearRetainingCapacity();
    try scratch.ensureTotalCapacity(gpa, n_offsets);

    var prev_off: u64 = 0;
    for (0..n_offsets) |i| {
        const off = try readIntegerAsI64(reader, format, off_dt);
        if (off < 0) return error.InvalidCount;
        const off_u64: u64 = @intCast(off);
        if (i == 0 and off_u64 != 0) return error.InvalidCount;
        if (off_u64 < prev_off or off_u64 > n_conn64) return error.InvalidCount;
        if (i > 0 and off_u64 == prev_off) return error.InvalidCellIndex;
        prev_off = off_u64;
        scratch.appendAssumeCapacity(@intCast(off_u64));
    }
    if (prev_off != n_conn64) return error.InvalidCount;

    const conn_line = reader.nextNonEmptyLine() orelse return error.TruncatedFile;
    var conn_toks = std.mem.tokenizeAny(u8, conn_line, " \t");
    const conn_kw = conn_toks.next() orelse return error.InvalidHeader;
    if (!std.ascii.eqlIgnoreCase(conn_kw, "CONNECTIVITY")) return error.InvalidHeader;
    const conn_dt_str = conn_toks.next() orelse return error.InvalidHeader;
    if (conn_toks.next() != null) return error.InvalidHeader;
    const conn_dt = VtkDataType.fromStr(conn_dt_str) orelse return error.InvalidHeader;

    switch (format) {
        .binary => {
            if (n_conn64 * conn_dt.byteSize() > reader.remaining()) return error.TruncatedFile;
        },
        .ascii => {
            if (n_conn64 > reader.remaining()) return error.TruncatedFile;
        },
    }

    var conn_buf: std.ArrayList(u32) = .empty;
    defer conn_buf.deinit(gpa);
    try conn_buf.ensureTotalCapacity(gpa, n_conn);

    const v_count = mesh.vertexCount();
    for (0..n_conn) |_| {
        const idx = try readIntegerAsI64(reader, format, conn_dt);
        if (idx < 0 or @as(u64, @intCast(idx)) >= v_count) {
            return error.InvalidCellIndex;
        }
        conn_buf.appendAssumeCapacity(@intCast(idx));
    }

    try mesh.reserveCells(gpa, mesh.cellCount() + n_cells, mesh.cell_connectivity.items.len + n_conn);
    for (0..n_cells) |ci| {
        const start = scratch.items[ci];
        const end = scratch.items[ci + 1];
        const cell_slice = conn_buf.items[start..end];
        mesh.appendCell(gpa, defaultCellTypeForCount(cell_slice.len), cell_slice) catch |err| switch (err) {
            error.ConnectivityOverflow => return error.InvalidCount,
            error.OutOfMemory => return error.OutOfMemory,
        };
    }
}

fn parseCellTypes(
    reader: *Reader,
    format: Format,
    toks: *std.mem.TokenIterator(u8, .any),
    mesh: *soa.SoaMesh,
) ParseError!void {
    const n64 = try parseCount64(toks.next() orelse return error.InvalidHeader);
    if (toks.next() != null) return error.InvalidHeader;
    if (n64 > max_cells) return error.TruncatedFile;
    if (n64 != mesh.cellCount()) return error.InvalidCount;

    switch (format) {
        .binary => {
            if (n64 * 4 > reader.remaining()) return error.TruncatedFile;
        },
        .ascii => {
            if (n64 > reader.remaining()) return error.TruncatedFile;
        },
    }

    const n: usize = @intCast(n64);
    for (0..n) |i| {
        const raw_id = try readInt32TokenOrBin(reader, format);
        const id_i32 = std.math.cast(i32, raw_id) orelse return error.InvalidNumber;
        mesh.cell_types.items[i] = soa.CellType.fromVtkId(id_i32);
    }
}

/// Parses a `SCALARS` section. Point scalars are also written to `Vertex.scalar`
/// (first component; a later `SCALARS` section overwrites an earlier one), and the
/// first component of every section is registered as a named field of `domain`.
fn parseScalars(
    gpa: std.mem.Allocator,
    reader: *Reader,
    format: Format,
    toks: *std.mem.TokenIterator(u8, .any),
    domain: AttrDomain,
    count: usize,
    mesh: *soa.SoaMesh,
    opts: ParseOptions,
) ParseError!void {
    const name = toks.next() orelse return error.InvalidHeader;
    const dt_str = toks.next() orelse return error.InvalidHeader;
    const dt = VtkDataType.fromStr(dt_str) orelse return error.InvalidHeader;
    const num_comp: u64 = if (toks.next()) |comp_tok| try parseCount64(comp_tok) else 1;
    if (toks.next() != null) return error.InvalidHeader;
    if (num_comp == 0 or num_comp > 64) return error.InvalidCount;

    // Optional LOOKUP_TABLE <name> [size]
    try consumeOptionalLookupTable(reader, format);

    const total_vals = @as(u64, count) * num_comp;
    switch (format) {
        .binary => {
            if (total_vals * dt.byteSize() > reader.remaining()) return error.TruncatedFile;
        },
        .ascii => {
            if (total_vals > reader.remaining()) return error.TruncatedFile;
        },
    }

    if (format == .binary and num_comp == 1 and (dt == .float or dt == .double)) {
        if (total_vals > max_points * 9) return error.TruncatedFile;
        const bytes_needed: usize = @intCast(total_vals * dt.byteSize());
        const raw = reader.data[reader.pos .. reader.pos + bytes_needed];

        const values = try gpa.alloc(f32, count);
        var owns_values = true;
        defer if (owns_values) gpa.free(values);

        const all_fin = runBinaryScalarsParallel(raw, dt, values, opts);
        reader.pos += bytes_needed;

        if (domain == .point) {
            if (!all_fin) return error.InvalidNumber;
            @memcpy(mesh.scalarsMut(), values);
            mesh.has_scalar = true;
        }
        if (toScalarDomain(domain)) |scalar_domain| {
            if (all_fin and values.len == mesh.domainLength(scalar_domain)) {
                if (mesh.scalar_fields.addFieldOwned(gpa, scalar_domain, name, values)) |_| {
                    owns_values = false;
                } else |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => {},
                }
            }
        }
        return;
    }

    const values = try readValueBuffer(gpa, reader, format, dt, total_vals);
    defer gpa.free(values);

    const ncomp_usize: usize = @intCast(num_comp);
    if (domain == .point) {
        if (!allFinite(values)) return error.InvalidNumber;
        const scalars = mesh.scalarsMut();
        for (0..count) |i| {
            scalars[i] = values[i * ncomp_usize];
        }
        mesh.has_scalar = true;
    }

    if (ncomp_usize == 1) {
        try registerScalar(gpa, mesh, domain, name, values);
    } else {
        const first = try gpa.alloc(f32, count);
        defer gpa.free(first);
        for (first, 0..) |*v, i| {
            v.* = values[i * ncomp_usize];
        }
        try registerScalar(gpa, mesh, domain, name, first);
    }
}

/// Reads `total_vals` values converted to `f32` into a new buffer owned by the caller.
/// ASCII values must be finite (as when they were only skipped); BINARY values are
/// returned as stored so callers decide how to treat non-finite payloads.
fn readValueBuffer(
    gpa: std.mem.Allocator,
    reader: *Reader,
    format: Format,
    dt: VtkDataType,
    total_vals: u64,
) ParseError![]f32 {
    if (total_vals > max_points * 9) return error.TruncatedFile;
    switch (format) {
        .binary => {
            if (total_vals * dt.byteSize() > reader.remaining()) return error.TruncatedFile;
        },
        .ascii => {
            if (total_vals > reader.remaining()) return error.TruncatedFile;
        },
    }

    const values = try gpa.alloc(f32, @intCast(total_vals));
    errdefer gpa.free(values);
    for (values) |*v| {
        v.* = try readScalarAsF32(reader, format, dt);
        if (format == .ascii and !std.math.isFinite(v.*)) return error.InvalidNumber;
    }
    return values;
}

fn allFinite(values: []const f32) bool {
    for (values) |v| {
        if (!std.math.isFinite(v)) return false;
    }
    return true;
}

fn toScalarDomain(domain: AttrDomain) ?soa.ScalarDomain {
    return switch (domain) {
        .none => null,
        .point => .point,
        .cell => .cell,
    };
}

/// Registers `values` as a named field of `domain`. Arrays that cannot be registered
/// (non-finite values, duplicate or over-long names, length mismatch) are skipped so that
/// files which parsed before named fields existed keep parsing.
fn registerScalar(
    gpa: std.mem.Allocator,
    mesh: *soa.SoaMesh,
    domain: AttrDomain,
    name: []const u8,
    values: []const f32,
) ParseError!void {
    const scalar_domain = toScalarDomain(domain) orelse return;
    if (!allFinite(values)) return;
    _ = mesh.addScalarField(gpa, scalar_domain, name, values) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return,
    };
}

/// Registers `<name>_mag` from interleaved `num_components`-wide tuples, skipping the
/// array under the same conditions as `registerScalar`.
fn registerVectorMagnitude(
    gpa: std.mem.Allocator,
    mesh: *soa.SoaMesh,
    domain: AttrDomain,
    name: []const u8,
    components: []const f32,
    num_components: usize,
) ParseError!void {
    const scalar_domain = toScalarDomain(domain) orelse return;
    if (!allFinite(components)) return;
    _ = mesh.addVectorMagnitudeField(gpa, scalar_domain, name, components, num_components) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return,
    };
}

fn consumeOptionalLookupTable(reader: *Reader, format: Format) ParseError!void {
    switch (format) {
        .binary => {
            // In BINARY mode, never skip newlines blindly because binary payload
            // could start with 0x0a. Only consume LOOKUP_TABLE if literally present.
            const rem = reader.data[reader.pos..];
            if (rem.len > 12 and std.ascii.eqlIgnoreCase(rem[0..12], "LOOKUP_TABLE") and
                (rem[12] == ' ' or rem[12] == '\t'))
            {
                const line = std.mem.trim(u8, reader.nextLine() orelse return, " \t\r");
                var toks = std.mem.tokenizeAny(u8, line, " \t");
                _ = toks.next(); // LOOKUP_TABLE
                _ = toks.next() orelse return error.InvalidHeader; // table name
                if (toks.next()) |size_tok| {
                    const lut_size = try parseCount64(size_tok);
                    try skipLookupTable(reader, format, lut_size);
                }
            }
        },
        .ascii => {
            const saved_pos = reader.pos;
            if (reader.nextNonEmptyLine()) |line| {
                var toks = std.mem.tokenizeAny(u8, line, " \t");
                if (toks.next()) |kw| {
                    if (std.ascii.eqlIgnoreCase(kw, "LOOKUP_TABLE")) {
                        _ = toks.next() orelse return error.InvalidHeader;
                        if (toks.next()) |size_tok| {
                            const lut_size = try parseCount64(size_tok);
                            try skipLookupTable(reader, format, lut_size);
                        }
                        return;
                    }
                }
            }
            reader.pos = saved_pos;
        },
    }
}

fn skipLookupTable(reader: *Reader, format: Format, lut_size: u64) ParseError!void {
    if (lut_size > max_points) return error.TruncatedFile;
    switch (format) {
        .binary => {
            const bytes_needed = lut_size * 4;
            if (bytes_needed > reader.remaining()) return error.TruncatedFile;
            reader.pos += @intCast(bytes_needed);
        },
        .ascii => {
            try skipDataValues(reader, format, .float, lut_size * 4);
        },
    }
}

/// The dataset-level `FIELD` time read from the head of a legacy VTK file
/// only (`013` FR-034): the `FIELD` block must come before the mesh (only
/// `DIMENSIONS` / `ORIGIN` / `SPACING` may come first); the mesh is not
/// parsed. `null` when the head has no time, the block comes later, or `data`
/// (possibly a cut prefix) ends before the value. The name is an entry of
/// `time_array_names`, as `LegacyParseResult.time_variable_name`.
pub fn peekVtkLegacyTime(gpa: std.mem.Allocator, data: []const u8) ParseError!?struct { value: f64, name: []const u8 } {
    var reader = Reader{ .data = data };
    const line1 = reader.nextLine() orelse return null;
    if (!std.mem.startsWith(u8, line1, "# vtk DataFile Version")) return error.InvalidHeader;
    _ = reader.nextLine() orelse return null;
    const fmt_line = std.mem.trim(u8, reader.nextLine() orelse return null, " \t\r");
    const format: Format = if (std.ascii.eqlIgnoreCase(fmt_line, "ASCII"))
        .ascii
    else if (std.ascii.eqlIgnoreCase(fmt_line, "BINARY"))
        .binary
    else
        return error.UnsupportedFormat;
    const dataset_line = reader.nextNonEmptyLine() orelse return null;
    if (!std.ascii.startsWithIgnoreCase(dataset_line, "DATASET")) return error.InvalidHeader;

    while (reader.nextNonEmptyLine()) |line| {
        var toks = std.mem.tokenizeAny(u8, line, " \t");
        const kw = toks.next() orelse continue;
        if (std.ascii.eqlIgnoreCase(kw, "DIMENSIONS") or std.ascii.eqlIgnoreCase(kw, "ORIGIN") or
            std.ascii.eqlIgnoreCase(kw, "SPACING") or std.ascii.eqlIgnoreCase(kw, "ASPECT_RATIO")) continue;
        if (!std.ascii.eqlIgnoreCase(kw, "FIELD")) return null;
        _ = toks.next() orelse return null; // field name
        const num_arrays = parseCount64(toks.next() orelse return null) catch return null;
        if (num_arrays > 1024) return error.InvalidCount;
        // Dataset level: nothing is added to the mesh.
        var mesh: soa.SoaMesh = .empty;
        defer mesh.deinit(gpa);
        var time: TimeInfo = .{};
        parseFieldArrays(gpa, &reader, format, num_arrays, .none, 0, &mesh, &time) catch |err| switch (err) {
            error.TruncatedFile => if (time.value == null) return null,
            else => return err,
        };
        const value = time.value orelse return null;
        // At the end of a cut prefix the last number may be cut too.
        if (reader.pos >= data.len) return null;
        return .{ .value = value, .name = time.name.? };
    }
    return null;
}

/// Parses the `<name> <numComponents> <numTuples> <dataType>` arrays of a `FIELD` block.
///
/// - Dataset level (`domain == .none`): the first finite value of the first array named
///   `TimeValue` or `TIME` becomes the step time; other arrays are skipped.
/// - Inside `POINT_DATA` / `CELL_DATA`: arrays with `count` tuples are registered as named
///   fields (1 component as is, more components as `<name>_mag`); others are skipped.
fn parseFieldArrays(
    gpa: std.mem.Allocator,
    reader: *Reader,
    format: Format,
    num_arrays: u64,
    domain: AttrDomain,
    count: usize,
    mesh: *soa.SoaMesh,
    time: *TimeInfo,
) ParseError!void {
    for (0..@as(usize, @intCast(num_arrays))) |_| {
        const line = reader.nextNonEmptyLine() orelse return error.TruncatedFile;
        var toks = std.mem.tokenizeAny(u8, line, " \t");
        const name = toks.next() orelse return error.InvalidHeader;
        const num_comp = try parseCount64(toks.next() orelse return error.InvalidHeader);
        const num_tuples = try parseCount64(toks.next() orelse return error.InvalidHeader);
        const dt_str = toks.next() orelse return error.InvalidHeader;
        if (num_comp == 0 or num_comp > 64) return error.InvalidCount;
        if (num_tuples > max_points) return error.TruncatedFile;
        const dt = VtkDataType.fromStr(dt_str) orelse return error.InvalidHeader;
        const total_vals = num_comp * num_tuples;

        if (domain == .none) {
            const time_name = matchTimeArrayName(name);
            if (time_name != null and time.value == null and total_vals > 0) {
                if (total_vals > max_points * 9) return error.TruncatedFile;
                const t = try readScalarAsF64(reader, format, dt);
                try skipDataValues(reader, format, dt, total_vals - 1);
                if (std.math.isFinite(t)) {
                    time.value = t;
                    time.name = time_name;
                }
            } else {
                try skipDataValues(reader, format, dt, total_vals);
            }
        } else if (num_tuples == count) {
            const values = try readValueBuffer(gpa, reader, format, dt, total_vals);
            defer gpa.free(values);
            if (num_comp == 1) {
                try registerScalar(gpa, mesh, domain, name, values);
            } else {
                try registerVectorMagnitude(gpa, mesh, domain, name, values, @intCast(num_comp));
            }
        } else {
            try skipDataValues(reader, format, dt, total_vals);
        }
    }
}

/// Returns the matching entry of `time_array_names` (static memory), or `null`.
fn matchTimeArrayName(name: []const u8) ?[]const u8 {
    for (time_array_names) |candidate| {
        if (std.mem.eql(u8, name, candidate)) return candidate;
    }
    return null;
}

fn skipDataValues(reader: *Reader, format: Format, dt: VtkDataType, total_vals: u64) ParseError!void {
    if (total_vals > max_points * 9) return error.TruncatedFile;
    switch (format) {
        .binary => {
            const bytes_needed = total_vals * dt.byteSize();
            if (bytes_needed > reader.remaining()) return error.TruncatedFile;
            reader.pos += @intCast(bytes_needed);
        },
        .ascii => {
            if (total_vals > reader.remaining()) return error.TruncatedFile;
            for (0..@as(usize, @intCast(total_vals))) |_| {
                const val = try readScalarAsF32(reader, format, dt);
                if (!std.math.isFinite(val)) return error.InvalidNumber;
            }
        },
    }
}

fn validateCellHeaderBounds(
    format: Format,
    num_cells: u64,
    total_ints: u64,
    remaining_bytes: usize,
    enforce_min_two_per_cell: bool,
) ParseError!void {
    if (num_cells > max_cells or total_ints > max_cell_ints) return error.TruncatedFile;
    if (num_cells == 0) {
        if (total_ints != 0) return error.InvalidCount;
    } else if (enforce_min_two_per_cell) {
        if (num_cells * 2 > total_ints) return error.InvalidCount;
    }

    switch (format) {
        .binary => {
            if (total_ints * 4 > remaining_bytes) return error.TruncatedFile;
        },
        .ascii => {
            if (total_ints > remaining_bytes) return error.TruncatedFile;
        },
    }
}

fn defaultCellTypeForCount(k: usize) soa.CellType {
    return switch (k) {
        1 => .vertex,
        2 => .line,
        3 => .triangle,
        4 => .quad,
        8 => .hexahedron,
        else => .polygon,
    };
}

fn parseCount64(tok: []const u8) ParseError!u64 {
    return std.fmt.parseInt(u64, tok, 10) catch return error.InvalidCount;
}

fn parseFiniteF32(tok: []const u8) ParseError!f32 {
    const val = std.fmt.parseFloat(f32, tok) catch return error.InvalidNumber;
    if (!std.math.isFinite(val)) return error.InvalidNumber;
    return val;
}

fn readInt32TokenOrBin(reader: *Reader, format: Format) ParseError!i64 {
    switch (format) {
        .ascii => {
            const tok = reader.nextToken() orelse return error.TruncatedFile;
            return std.fmt.parseInt(i64, tok, 10) catch return error.InvalidNumber;
        },
        .binary => {
            const bytes = try reader.readBytes(4);
            return std.mem.readInt(i32, bytes[0..4], .big);
        },
    }
}

fn readIntegerAsI64(reader: *Reader, format: Format, dt: VtkDataType) ParseError!i64 {
    switch (format) {
        .ascii => {
            const tok = reader.nextToken() orelse return error.TruncatedFile;
            return std.fmt.parseInt(i64, tok, 10) catch return error.InvalidNumber;
        },
        .binary => {
            const bytes = try reader.readBytes(@intCast(dt.byteSize()));
            return switch (dt) {
                .char => @as(i8, @bitCast(bytes[0])),
                .unsigned_char => bytes[0],
                .short => std.mem.readInt(i16, bytes[0..2], .big),
                .unsigned_short => std.mem.readInt(u16, bytes[0..2], .big),
                .int => std.mem.readInt(i32, bytes[0..4], .big),
                .unsigned_int => std.mem.readInt(u32, bytes[0..4], .big),
                .long => std.mem.readInt(i64, bytes[0..8], .big),
                .unsigned_long => blk: {
                    const u = std.mem.readInt(u64, bytes[0..8], .big);
                    break :blk std.math.cast(i64, u) orelse return error.InvalidNumber;
                },
                .float, .double => return error.InvalidHeader,
            };
        },
    }
}

fn readScalarAsF32(reader: *Reader, format: Format, dt: VtkDataType) ParseError!f32 {
    switch (format) {
        .ascii => {
            const tok = reader.nextToken() orelse return error.TruncatedFile;
            return switch (dt) {
                .float => std.fmt.parseFloat(f32, tok) catch return error.InvalidNumber,
                .double => blk: {
                    const v64 = std.fmt.parseFloat(f64, tok) catch return error.InvalidNumber;
                    break :blk @floatCast(v64);
                },
                .char => @floatFromInt(std.fmt.parseInt(i8, tok, 10) catch return error.InvalidNumber),
                .unsigned_char => @floatFromInt(std.fmt.parseInt(u8, tok, 10) catch return error.InvalidNumber),
                .short => @floatFromInt(std.fmt.parseInt(i16, tok, 10) catch return error.InvalidNumber),
                .unsigned_short => @floatFromInt(std.fmt.parseInt(u16, tok, 10) catch return error.InvalidNumber),
                .int => @floatFromInt(std.fmt.parseInt(i32, tok, 10) catch return error.InvalidNumber),
                .unsigned_int => @floatFromInt(std.fmt.parseInt(u32, tok, 10) catch return error.InvalidNumber),
                .long => @floatFromInt(std.fmt.parseInt(i64, tok, 10) catch return error.InvalidNumber),
                .unsigned_long => @floatFromInt(std.fmt.parseInt(u64, tok, 10) catch return error.InvalidNumber),
            };
        },
        .binary => {
            const bytes = try reader.readBytes(@intCast(dt.byteSize()));
            return switch (dt) {
                .float => @bitCast(std.mem.readInt(u32, bytes[0..4], .big)),
                .double => blk: {
                    const v64: f64 = @bitCast(std.mem.readInt(u64, bytes[0..8], .big));
                    break :blk @floatCast(v64);
                },
                .char => @floatFromInt(@as(i8, @bitCast(bytes[0]))),
                .unsigned_char => @floatFromInt(bytes[0]),
                .short => @floatFromInt(std.mem.readInt(i16, bytes[0..2], .big)),
                .unsigned_short => @floatFromInt(std.mem.readInt(u16, bytes[0..2], .big)),
                .int => @floatFromInt(std.mem.readInt(i32, bytes[0..4], .big)),
                .unsigned_int => @floatFromInt(std.mem.readInt(u32, bytes[0..4], .big)),
                .long => @floatFromInt(std.mem.readInt(i64, bytes[0..8], .big)),
                .unsigned_long => @floatFromInt(std.mem.readInt(u64, bytes[0..8], .big)),
            };
        },
    }
}

/// Like `readScalarAsF32` but keeps `f64` precision (used for step times).
fn readScalarAsF64(reader: *Reader, format: Format, dt: VtkDataType) ParseError!f64 {
    switch (format) {
        .ascii => {
            const tok = reader.nextToken() orelse return error.TruncatedFile;
            return switch (dt) {
                .float, .double => std.fmt.parseFloat(f64, tok) catch return error.InvalidNumber,
                .char => @floatFromInt(std.fmt.parseInt(i8, tok, 10) catch return error.InvalidNumber),
                .unsigned_char => @floatFromInt(std.fmt.parseInt(u8, tok, 10) catch return error.InvalidNumber),
                .short => @floatFromInt(std.fmt.parseInt(i16, tok, 10) catch return error.InvalidNumber),
                .unsigned_short => @floatFromInt(std.fmt.parseInt(u16, tok, 10) catch return error.InvalidNumber),
                .int => @floatFromInt(std.fmt.parseInt(i32, tok, 10) catch return error.InvalidNumber),
                .unsigned_int => @floatFromInt(std.fmt.parseInt(u32, tok, 10) catch return error.InvalidNumber),
                .long => @floatFromInt(std.fmt.parseInt(i64, tok, 10) catch return error.InvalidNumber),
                .unsigned_long => @floatFromInt(std.fmt.parseInt(u64, tok, 10) catch return error.InvalidNumber),
            };
        },
        .binary => {
            const bytes = try reader.readBytes(@intCast(dt.byteSize()));
            return switch (dt) {
                .float => blk: {
                    const v32: f32 = @bitCast(std.mem.readInt(u32, bytes[0..4], .big));
                    break :blk v32;
                },
                .double => @bitCast(std.mem.readInt(u64, bytes[0..8], .big)),
                .char => @floatFromInt(@as(i8, @bitCast(bytes[0]))),
                .unsigned_char => @floatFromInt(bytes[0]),
                .short => @floatFromInt(std.mem.readInt(i16, bytes[0..2], .big)),
                .unsigned_short => @floatFromInt(std.mem.readInt(u16, bytes[0..2], .big)),
                .int => @floatFromInt(std.mem.readInt(i32, bytes[0..4], .big)),
                .unsigned_int => @floatFromInt(std.mem.readInt(u32, bytes[0..4], .big)),
                .long => @floatFromInt(std.mem.readInt(i64, bytes[0..8], .big)),
                .unsigned_long => @floatFromInt(std.mem.readInt(u64, bytes[0..8], .big)),
            };
        },
    }
}

// ---------------------------------------------------------------------------
// Test helpers & unit tests
// ---------------------------------------------------------------------------

fn appendBigInt32(list: *std.ArrayList(u8), gpa: std.mem.Allocator, val: i32) !void {
    var buf: [4]u8 = undefined;
    std.mem.writeInt(i32, &buf, val, .big);
    try list.appendSlice(gpa, &buf);
}

fn appendBigF32(list: *std.ArrayList(u8), gpa: std.mem.Allocator, val: f32) !void {
    var buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &buf, @bitCast(val), .big);
    try list.appendSlice(gpa, &buf);
}

fn appendBigF64(list: *std.ArrayList(u8), gpa: std.mem.Allocator, val: f64) !void {
    var buf: [8]u8 = undefined;
    std.mem.writeInt(u64, &buf, @bitCast(val), .big);
    try list.appendSlice(gpa, &buf);
}

test "ASCII POLYDATA with triangles, quads, and POINT_DATA scalars" {
    const gpa = std.testing.allocator;
    const vtk =
        \\# vtk DataFile Version 3.0
        \\PolyData Example
        \\ASCII
        \\DATASET POLYDATA
        \\POINTS 5 float
        \\0.0 0.0 0.0
        \\1.0 0.0 0.0
        \\1.0 1.0 0.0
        \\0.0 1.0 0.0
        \\0.5 0.5 1.0
        \\
        \\POLYGONS 2 9
        \\3 0 1 4
        \\4 0 1 2 3
        \\
        \\POINT_DATA 5
        \\SCALARS temperature float 1
        \\LOOKUP_TABLE default
        \\10.0 20.0 30.0 40.0 50.0
    ;

    var mesh = try parseVtkLegacy(gpa, vtk);
    defer mesh.deinit(gpa);

    try std.testing.expectEqual(@as(usize, 5), mesh.vertexCount());
    try std.testing.expectEqual(@as(usize, 2), mesh.cellCount());
    try std.testing.expectEqual(soa.CellType.triangle, mesh.cell_types.items[0]);
    try std.testing.expectEqual(soa.CellType.quad, mesh.cell_types.items[1]);
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 4 }, mesh.cellIndices(0));
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 2, 3 }, mesh.cellIndices(1));
    try std.testing.expect(mesh.has_scalar);
    try std.testing.expectEqualSlices(f32, &.{ 10.0, 20.0, 30.0, 40.0, 50.0 }, mesh.scalars());

    const tris = try mesh.extractRenderTriangles(gpa);
    defer gpa.free(tris);
    try std.testing.expectEqual(@as(usize, 9), tris.len);
}

test "ASCII UNSTRUCTURED_GRID with tetra, hexahedron, CELL_TYPES, and CELL_DATA before POINT_DATA" {
    const gpa = std.testing.allocator;
    const vtk =
        \\# vtk DataFile Version 4.2
        \\
        \\ascii
        \\
        \\DATASET UNSTRUCTURED_GRID
        \\POINTS 8 double
        \\0 0 0 1 0 0 1 1 0 0 1 0
        \\0 0 1 1 0 1 1 1 1 0 1 1
        \\CELLS 2 14
        \\4 0 1 2 4
        \\8 0 1 2 3 4 5 6 7
        \\CELL_TYPES 2
        \\10
        \\12
        \\CELL_DATA 2
        \\SCALARS cell_id int 1
        \\LOOKUP_TABLE default
        \\100 200
        \\POINT_DATA 8
        \\SCALARS pressure double 2
        \\LOOKUP_TABLE default
        \\1.5 9.0 2.5 9.0 3.5 9.0 4.5 9.0
        \\5.5 9.0 6.5 9.0 7.5 9.0 8.5 9.0
    ;

    var mesh = try parseVtkLegacy(gpa, vtk);
    defer mesh.deinit(gpa);

    try std.testing.expectEqual(@as(usize, 8), mesh.vertexCount());
    try std.testing.expectEqual(@as(usize, 2), mesh.cellCount());
    try std.testing.expectEqual(soa.CellType.tetra, mesh.cell_types.items[0]);
    try std.testing.expectEqual(soa.CellType.hexahedron, mesh.cell_types.items[1]);
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 2, 4 }, mesh.cellIndices(0));
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 2, 3, 4, 5, 6, 7 }, mesh.cellIndices(1));
    try std.testing.expect(mesh.has_scalar);
    try std.testing.expectEqualSlices(f32, &.{ 1.5, 2.5, 3.5, 4.5, 5.5, 6.5, 7.5, 8.5 }, mesh.scalars());
}

test "Big-endian BINARY POLYDATA with float points, POLYGONS, and SCALARS" {
    const gpa = std.testing.allocator;
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(gpa);

    try buf.appendSlice(gpa,
        \\# vtk DataFile Version 3.0
        \\Binary PolyData
        \\BINARY
        \\DATASET POLYDATA
        \\POINTS 4 float
        \\
    );
    const pts = [_][3]f32{
        .{ 0.0, 0.0, 0.0 },
        .{ 1.0, 0.0, 0.0 },
        .{ 1.0, 1.0, 0.0 },
        .{ 0.0, 1.0, 0.0 },
    };
    for (pts) |p| {
        try appendBigF32(&buf, gpa, p[0]);
        try appendBigF32(&buf, gpa, p[1]);
        try appendBigF32(&buf, gpa, p[2]);
    }
    try buf.appendSlice(gpa, "\nPOLYGONS 1 5\n");
    try appendBigInt32(&buf, gpa, 4);
    try appendBigInt32(&buf, gpa, 0);
    try appendBigInt32(&buf, gpa, 1);
    try appendBigInt32(&buf, gpa, 2);
    try appendBigInt32(&buf, gpa, 3);
    try buf.appendSlice(gpa, "\nPOINT_DATA 4\nSCALARS density float 1\nLOOKUP_TABLE default\n");
    for ([_]f32{ -1.25, 0.5, 2.75, 4.0 }) |s| {
        try appendBigF32(&buf, gpa, s);
    }

    var mesh = try parseVtkLegacy(gpa, buf.items);
    defer mesh.deinit(gpa);

    try std.testing.expectEqual(@as(usize, 4), mesh.vertexCount());
    try std.testing.expectEqual(@as(usize, 1), mesh.cellCount());
    try std.testing.expectEqual(soa.CellType.quad, mesh.cell_types.items[0]);
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 2, 3 }, mesh.cellIndices(0));
    try std.testing.expect(mesh.has_scalar);
    try std.testing.expectEqualSlices(f32, &.{ -1.25, 0.5, 2.75, 4.0 }, mesh.scalars());
}

test "Big-endian BINARY UNSTRUCTURED_GRID with double points, CELLS, CELL_TYPES, and SCALARS" {
    const gpa = std.testing.allocator;
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(gpa);

    try buf.appendSlice(gpa,
        \\# vtk DataFile Version 4.0
        \\Binary Unstructured
        \\binary
        \\DATASET UNSTRUCTURED_GRID
        \\POINTS 4 double
        \\
    );
    const pts = [_][3]f64{
        .{ 0.0, 0.0, 0.0 },
        .{ 2.0, 0.0, 0.0 },
        .{ 0.0, 2.0, 0.0 },
        .{ 0.0, 0.0, 2.0 },
    };
    for (pts) |p| {
        try appendBigF64(&buf, gpa, p[0]);
        try appendBigF64(&buf, gpa, p[1]);
        try appendBigF64(&buf, gpa, p[2]);
    }
    // No newline between binary POINTS and CELLS header to test direct transition too.
    try buf.appendSlice(gpa, "CELLS 1 5\n");
    try appendBigInt32(&buf, gpa, 4);
    try appendBigInt32(&buf, gpa, 0);
    try appendBigInt32(&buf, gpa, 1);
    try appendBigInt32(&buf, gpa, 2);
    try appendBigInt32(&buf, gpa, 3);
    try buf.appendSlice(gpa, "\nCELL_TYPES 1\n");
    try appendBigInt32(&buf, gpa, 10); // VTK_TETRA
    try buf.appendSlice(gpa, "\nPOINT_DATA 4\nSCALARS potential double 1\nLOOKUP_TABLE default\n");
    for ([_]f64{ 0.25, 0.5, 0.75, 1.0 }) |s| {
        try appendBigF64(&buf, gpa, s);
    }

    var mesh = try parseVtkLegacy(gpa, buf.items);
    defer mesh.deinit(gpa);

    try std.testing.expectEqual(@as(usize, 4), mesh.vertexCount());
    try std.testing.expectEqual(@as(usize, 1), mesh.cellCount());
    try std.testing.expectEqual(soa.CellType.tetra, mesh.cell_types.items[0]);
    try std.testing.expectEqualSlices(f32, &.{ 0.25, 0.5, 0.75, 1.0 }, mesh.scalars());
}

test "STRUCTURED_POINTS generates grid vertices and reads POINT_DATA scalars" {
    const gpa = std.testing.allocator;
    const vtk =
        \\# vtk DataFile Version 3.0
        \\Grid
        \\ASCII
        \\DATASET STRUCTURED_POINTS
        \\DIMENSIONS 2 2 2
        \\ORIGIN 1.0 2.0 3.0
        \\SPACING 0.5 1.0 2.0
        \\POINT_DATA 8
        \\SCALARS val float 1
        \\LOOKUP_TABLE default
        \\0 1 2 3 4 5 6 7
    ;

    var mesh = try parseVtkLegacy(gpa, vtk);
    defer mesh.deinit(gpa);

    try std.testing.expectEqual(@as(usize, 8), mesh.vertexCount());
    try std.testing.expectEqual(@as(f32, 1.0), mesh.xs()[0]);
    try std.testing.expectEqual(@as(f32, 2.0), mesh.ys()[0]);
    try std.testing.expectEqual(@as(f32, 3.0), mesh.zs()[0]);
    try std.testing.expectEqual(@as(f32, 1.5), mesh.xs()[7]);
    try std.testing.expectEqual(@as(f32, 3.0), mesh.ys()[7]);
    try std.testing.expectEqual(@as(f32, 5.0), mesh.zs()[7]);
    try std.testing.expect(mesh.has_scalar);
    try std.testing.expectEqual(@as(f32, 7.0), mesh.scalars()[7]);
}

test "POLYDATA VERTICES, LINES, and TRIANGLE_STRIPS cell mapping" {
    const gpa = std.testing.allocator;
    const vtk =
        \\# vtk DataFile Version 3.0
        \\Sections
        \\ASCII
        \\DATASET POLYDATA
        \\POINTS 5 int
        \\0 0 0 1 0 0 2 0 0 1 1 0 2 1 0
        \\VERTICES 2 5
        \\1 0
        \\2 1 2
        \\LINES 2 7
        \\2 0 1
        \\3 1 2 3
        \\TRIANGLE_STRIPS 1 5
        \\4 0 1 3 4
    ;

    var mesh = try parseVtkLegacy(gpa, vtk);
    defer mesh.deinit(gpa);

    try std.testing.expectEqual(@as(usize, 5), mesh.vertexCount());
    try std.testing.expectEqual(@as(usize, 5), mesh.cellCount());
    try std.testing.expectEqual(soa.CellType.vertex, mesh.cell_types.items[0]);
    try std.testing.expectEqual(soa.CellType.poly_vertex, mesh.cell_types.items[1]);
    try std.testing.expectEqual(soa.CellType.line, mesh.cell_types.items[2]);
    try std.testing.expectEqual(soa.CellType.poly_line, mesh.cell_types.items[3]);
    try std.testing.expectEqual(soa.CellType.triangle_strip, mesh.cell_types.items[4]);
}

test "VTK 5.x UNSTRUCTURED_GRID OFFSETS and CONNECTIVITY" {
    const gpa = std.testing.allocator;
    const vtk =
        \\# vtk DataFile Version 5.1
        \\V5 Grid
        \\ASCII
        \\DATASET UNSTRUCTURED_GRID
        \\POINTS 4 float
        \\0 0 0 1 0 0 1 1 0 0 1 0
        \\CELLS 3 7
        \\OFFSETS vtktypeint64
        \\0 3 7
        \\CONNECTIVITY vtktypeint64
        \\0 1 2 0 1 2 3
        \\CELL_TYPES 2
        \\5 9
    ;

    var mesh = try parseVtkLegacy(gpa, vtk);
    defer mesh.deinit(gpa);

    try std.testing.expectEqual(@as(usize, 2), mesh.cellCount());
    try std.testing.expectEqual(soa.CellType.triangle, mesh.cell_types.items[0]);
    try std.testing.expectEqual(soa.CellType.quad, mesh.cell_types.items[1]);
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 2 }, mesh.cellIndices(0));
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 2, 3 }, mesh.cellIndices(1));
}

test "Malformed, truncated, forged huge POINTS, and out-of-range cell index return errors with zero leaks" {
    const gpa = std.testing.allocator;

    const bad_cases = [_]struct {
        data: []const u8,
        expected: ParseError,
    }{
        .{
            .data = "NOT A VTK FILE\nTitle\nASCII\nDATASET POLYDATA\n",
            .expected = error.InvalidHeader,
        },
        .{
            .data = "# vtk DataFile Version 3.0\nTitle\nXML\nDATASET POLYDATA\n",
            .expected = error.UnsupportedFormat,
        },
        .{
            .data = "# vtk DataFile Version 3.0\nTitle\nASCII\nDATASET HYPER_GRID\n",
            .expected = error.UnsupportedDataset,
        },
        .{
            .data = "# vtk DataFile Version 3.0\nTitle\nASCII\nDATASET POLYDATA\nPOINTS 4000000000 float\n0 0 0\n",
            .expected = error.TruncatedFile,
        },
        .{
            .data = "# vtk DataFile Version 3.0\nTitle\nBINARY\nDATASET POLYDATA\nPOINTS 100 float\n\x00\x00\x00\x00",
            .expected = error.TruncatedFile,
        },
        .{
            .data = "# vtk DataFile Version 3.0\nTitle\nASCII\nDATASET POLYDATA\nPOINTS 2 float\n0 0 0\n1 NaN 0\n",
            .expected = error.InvalidNumber,
        },
        .{
            .data = "# vtk DataFile Version 3.0\nTitle\nASCII\nDATASET POLYDATA\nPOINTS 3 float\n0 0 0\n1 0 0\n0 1 0\nPOLYGONS 1 4\n3 0 1 99\n",
            .expected = error.InvalidCellIndex,
        },
        .{
            .data = "# vtk DataFile Version 3.0\nTitle\nASCII\nDATASET UNSTRUCTURED_GRID\nPOINTS 3 float\n0 0 0\n1 0 0\n0 1 0\nCELLS 1 4\n3 0 1 -1\n",
            .expected = error.InvalidCellIndex,
        },
        .{
            .data = "# vtk DataFile Version 3.0\nTitle\nASCII\nDATASET STRUCTURED_POINTS\nDIMENSIONS 10000 10000 10000\n",
            .expected = error.InvalidCount,
        },
    };

    for (bad_cases) |case| {
        try std.testing.expectError(case.expected, parseVtkLegacy(gpa, case.data));
    }
}

test "500-iteration PRNG byte-corruption test on valid ASCII and BINARY VTK files" {
    const gpa = std.testing.allocator;
    const valid_ascii =
        \\# vtk DataFile Version 3.0
        \\Test
        \\ASCII
        \\DATASET POLYDATA
        \\POINTS 3 float
        \\0 0 0 1 0 0 0 1 0
        \\POLYGONS 1 4
        \\3 0 1 2
        \\POINT_DATA 3
        \\SCALARS s float 1
        \\LOOKUP_TABLE default
        \\1.0 2.0 3.0
    ;

    var valid_bin: std.ArrayList(u8) = .empty;
    defer valid_bin.deinit(gpa);
    try valid_bin.appendSlice(gpa,
        \\# vtk DataFile Version 3.0
        \\Bin
        \\BINARY
        \\DATASET UNSTRUCTURED_GRID
        \\POINTS 3 float
        \\
    );
    for ([_]f32{ 0, 0, 0, 1, 0, 0, 0, 1, 0 }) |v| {
        try appendBigF32(&valid_bin, gpa, v);
    }
    try valid_bin.appendSlice(gpa, "\nCELLS 1 4\n");
    try appendBigInt32(&valid_bin, gpa, 3);
    try appendBigInt32(&valid_bin, gpa, 0);
    try appendBigInt32(&valid_bin, gpa, 1);
    try appendBigInt32(&valid_bin, gpa, 2);
    try valid_bin.appendSlice(gpa, "\nCELL_TYPES 1\n");
    try appendBigInt32(&valid_bin, gpa, 5);
    try valid_bin.appendSlice(gpa, "\nPOINT_DATA 3\nSCALARS s float 1\nLOOKUP_TABLE default\n");
    for ([_]f32{ 1.0, 2.0, 3.0 }) |v| {
        try appendBigF32(&valid_bin, gpa, v);
    }

    var prng = std.Random.DefaultPrng.init(0x5EED_C0FFEE_1234);
    const rand = prng.random();

    var mut_buf: std.ArrayList(u8) = .empty;
    defer mut_buf.deinit(gpa);

    for (0..500) |iter| {
        const src = if (iter % 2 == 0) valid_ascii else valid_bin.items;
        mut_buf.clearRetainingCapacity();
        try mut_buf.appendSlice(gpa, src);

        const action = rand.intRangeAtMost(u8, 0, 2);
        switch (action) {
            0 => {
                // Truncate at random offset.
                const cut = rand.intRangeAtMost(usize, 0, mut_buf.items.len);
                mut_buf.shrinkRetainingCapacity(cut);
            },
            1 => {
                // Flip 1..4 random bytes.
                const flips = rand.intRangeAtMost(usize, 1, 4);
                for (0..flips) |_| {
                    const idx = rand.uintLessThan(usize, mut_buf.items.len);
                    mut_buf.items[idx] ^= rand.intRangeAtMost(u8, 1, 255);
                }
            },
            else => {
                // Overwrite a short span with random bytes.
                const idx = rand.uintLessThan(usize, mut_buf.items.len);
                const span = @min(4, mut_buf.items.len - idx);
                rand.bytes(mut_buf.items[idx .. idx + span]);
            },
        }

        if (parseVtkLegacy(gpa, mut_buf.items)) |mesh_val| {
            var mesh = mesh_val;
            mesh.deinit(gpa);
        } else |_| {}
    }
}

fn fuzzVtkLegacy(_: void, smith: *std.testing.Smith) !void {
    var buf: [2048]u8 = undefined;
    const len = smith.slice(&buf);
    var mesh = parseVtkLegacy(std.testing.allocator, buf[0..len]) catch return;
    defer mesh.deinit(std.testing.allocator);
}

test "fuzz vtk legacy parser" {
    try std.testing.fuzz({}, fuzzVtkLegacy, .{});
}

// ---------------------------------------------------------------------------
// Structured datasets, named fields, step time, and header-guided fuzzing
// ---------------------------------------------------------------------------

fn expectField(mesh: *const soa.SoaMesh, domain: soa.ScalarDomain, name: []const u8, expected: []const f32) !void {
    const idx = mesh.scalar_fields.findIndex(domain, name) orelse return error.TestExpectedField;
    const field = mesh.scalar_fields.get(idx).?;
    try std.testing.expectEqual(domain, field.domain);
    try std.testing.expectEqualStrings(name, field.name);
    try std.testing.expectEqual(expected.len, field.values.len);
    for (expected, field.values) |e, v| {
        try std.testing.expectApproxEqAbs(e, v, 1e-6);
    }
}

const ascii_structured_grid_fixture =
    \\# vtk DataFile Version 3.0
    \\Structured Grid
    \\ASCII
    \\DATASET STRUCTURED_GRID
    \\DIMENSIONS 2 2 1
    \\POINTS 4 float
    \\0 0 0 1 0 0 0 1 0 1 1 0
    \\CELL_DATA 1
    \\SCALARS pressure float
    \\LOOKUP_TABLE default
    \\7.5
    \\POINT_DATA 4
    \\SCALARS temperature float 1
    \\LOOKUP_TABLE default
    \\1 2 3 4
    \\VECTORS velocity float
    \\3 4 0 0 0 0 1 0 0 0 2 0
    \\FIELD FieldData 2
    \\density 1 4 double
    \\0.25 0.5 0.75 1.0
    \\partial 1 2 float
    \\9 9
;

/// Appends a big-endian BINARY `RECTILINEAR_GRID` (2x2x2) with `POINT_DATA` scalars.
fn appendBinaryRectilinearFixture(buf: *std.ArrayList(u8), gpa: std.mem.Allocator) !void {
    try buf.appendSlice(gpa,
        \\# vtk DataFile Version 3.0
        \\Binary Rectilinear
        \\BINARY
        \\DATASET RECTILINEAR_GRID
        \\DIMENSIONS 2 2 2
        \\X_COORDINATES 2 double
        \\
    );
    try appendBigF64(buf, gpa, 0.0);
    try appendBigF64(buf, gpa, 1.0);
    try buf.appendSlice(gpa, "\nY_COORDINATES 2 float\n");
    try appendBigF32(buf, gpa, 0.0);
    try appendBigF32(buf, gpa, 2.0);
    try buf.appendSlice(gpa, "\nZ_COORDINATES 2 int\n");
    try appendBigInt32(buf, gpa, 0);
    try appendBigInt32(buf, gpa, 3);
    try buf.appendSlice(gpa, "\nPOINT_DATA 8\nSCALARS p float\nLOOKUP_TABLE default\n");
    for (0..8) |i| {
        try appendBigF32(buf, gpa, @floatFromInt(i));
    }
}

test "ASCII STRUCTURED_GRID builds implicit quad and registers SCALARS, VECTORS magnitude, and FIELD arrays" {
    const gpa = std.testing.allocator;
    var result = try parseVtkLegacyDetailed(gpa, ascii_structured_grid_fixture);
    defer result.deinit(gpa);
    const mesh = &result.mesh;

    try std.testing.expectEqual(Format.ascii, result.format);
    try std.testing.expectEqual(DatasetType.structured_grid, result.dataset);
    try std.testing.expect(result.time_value == null);
    try std.testing.expect(result.time_variable_name == null);

    try std.testing.expectEqual(@as(usize, 4), mesh.vertexCount());
    try std.testing.expectEqual(@as(usize, 1), mesh.cellCount());
    try std.testing.expectEqual(soa.CellType.quad, mesh.cell_types.items[0]);
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 3, 2 }, mesh.cellIndices(0));

    try std.testing.expectEqual(@as(usize, 4), mesh.scalar_fields.fieldCount());
    try expectField(mesh, .cell, "pressure", &.{7.5});
    try expectField(mesh, .point, "temperature", &.{ 1, 2, 3, 4 });
    try expectField(mesh, .point, "velocity_mag", &.{ 5, 0, 1, 2 });
    try expectField(mesh, .point, "density", &.{ 0.25, 0.5, 0.75, 1.0 });
    // `partial` has 2 tuples for 4 points, so it is skipped rather than registered.
    try std.testing.expect(mesh.scalar_fields.findIndex(.point, "partial") == null);

    // Existing Vertex.scalar path still carries the point SCALARS.
    try std.testing.expect(mesh.has_scalar);
    try std.testing.expectEqualSlices(f32, &.{ 1, 2, 3, 4 }, mesh.scalars());
}

test "ASCII RECTILINEAR_GRID expands coordinates and reads dataset-level TimeValue" {
    const gpa = std.testing.allocator;
    const vtk =
        \\# vtk DataFile Version 3.0
        \\Rectilinear
        \\ASCII
        \\DATASET RECTILINEAR_GRID
        \\FIELD FieldData 2
        \\cycle 1 1 int
        \\42
        \\TimeValue 1 1 double
        \\1.5
        \\DIMENSIONS 3 2 1
        \\X_COORDINATES 3 float
        \\0 1 3
        \\Y_COORDINATES 2 float
        \\0 2
        \\Z_COORDINATES 1 float
        \\5
        \\CELL_DATA 2
        \\SCALARS id int
        \\LOOKUP_TABLE default
        \\10 20
    ;

    var result = try parseVtkLegacyDetailed(gpa, vtk);
    defer result.deinit(gpa);
    const mesh = &result.mesh;

    try std.testing.expectEqual(DatasetType.rectilinear_grid, result.dataset);
    try std.testing.expectEqual(@as(?f64, 1.5), result.time_value);
    try std.testing.expectEqualStrings("TimeValue", result.time_variable_name.?);

    try std.testing.expectEqual(@as(usize, 6), mesh.vertexCount());
    try std.testing.expectEqualSlices(f32, &.{ 0, 1, 3, 0, 1, 3 }, mesh.xs());
    try std.testing.expectEqualSlices(f32, &.{ 0, 0, 0, 2, 2, 2 }, mesh.ys());
    try std.testing.expectEqualSlices(f32, &.{ 5, 5, 5, 5, 5, 5 }, mesh.zs());
    try std.testing.expectEqual(@as(usize, 2), mesh.cellCount());
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 4, 3 }, mesh.cellIndices(0));
    try std.testing.expectEqualSlices(u32, &.{ 1, 2, 5, 4 }, mesh.cellIndices(1));
    try expectField(mesh, .cell, "id", &.{ 10, 20 });
    try std.testing.expect(!mesh.has_scalar);
}

test "Big-endian BINARY RECTILINEAR_GRID with double, float, and int coordinates" {
    const gpa = std.testing.allocator;
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(gpa);
    try appendBinaryRectilinearFixture(&buf, gpa);

    var result = try parseVtkLegacyDetailed(gpa, buf.items);
    defer result.deinit(gpa);
    const mesh = &result.mesh;

    try std.testing.expectEqual(Format.binary, result.format);
    try std.testing.expectEqual(DatasetType.rectilinear_grid, result.dataset);
    try std.testing.expectEqual(@as(usize, 8), mesh.vertexCount());
    try std.testing.expectEqual(@as(f32, 1.0), mesh.xs()[7]);
    try std.testing.expectEqual(@as(f32, 2.0), mesh.ys()[7]);
    try std.testing.expectEqual(@as(f32, 3.0), mesh.zs()[7]);
    try std.testing.expectEqual(@as(usize, 1), mesh.cellCount());
    try std.testing.expectEqual(soa.CellType.hexahedron, mesh.cell_types.items[0]);
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 3, 2, 4, 5, 7, 6 }, mesh.cellIndices(0));
    try std.testing.expectEqualSlices(f32, &.{ 0, 1, 2, 3, 4, 5, 6, 7 }, mesh.scalars());
    try expectField(mesh, .point, "p", &.{ 0, 1, 2, 3, 4, 5, 6, 7 });
}

test "Big-endian BINARY STRUCTURED_GRID with TIME, POINT_DATA, and CELL_DATA VECTORS" {
    const gpa = std.testing.allocator;
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(gpa);

    try buf.appendSlice(gpa,
        \\# vtk DataFile Version 3.0
        \\Binary Structured Grid
        \\BINARY
        \\DATASET STRUCTURED_GRID
        \\FIELD FieldData 1
        \\TIME 1 1 double
        \\
    );
    try appendBigF64(&buf, gpa, 0.25);
    try buf.appendSlice(gpa, "\nDIMENSIONS 2 1 1\nPOINTS 2 float\n");
    for ([_]f32{ 0, 0, 0, 1, 0, 0 }) |v| {
        try appendBigF32(&buf, gpa, v);
    }
    try buf.appendSlice(gpa, "\nPOINT_DATA 2\nSCALARS s double 1\nLOOKUP_TABLE default\n");
    try appendBigF64(&buf, gpa, 0.5);
    try appendBigF64(&buf, gpa, 1.5);
    try buf.appendSlice(gpa, "\nCELL_DATA 1\nVECTORS v float\n");
    for ([_]f32{ 0, 3, 4 }) |v| {
        try appendBigF32(&buf, gpa, v);
    }

    var result = try parseVtkLegacyDetailed(gpa, buf.items);
    defer result.deinit(gpa);
    const mesh = &result.mesh;

    try std.testing.expectEqual(DatasetType.structured_grid, result.dataset);
    try std.testing.expectEqual(@as(?f64, 0.25), result.time_value);
    try std.testing.expectEqualStrings("TIME", result.time_variable_name.?);
    try std.testing.expectEqual(@as(usize, 2), mesh.vertexCount());
    try std.testing.expectEqual(@as(usize, 1), mesh.cellCount());
    try std.testing.expectEqual(soa.CellType.line, mesh.cell_types.items[0]);
    try std.testing.expectEqualSlices(u32, &.{ 0, 1 }, mesh.cellIndices(0));
    try std.testing.expectEqualSlices(f32, &.{ 0.5, 1.5 }, mesh.scalars());
    try expectField(mesh, .point, "s", &.{ 0.5, 1.5 });
    try expectField(mesh, .cell, "v_mag", &.{5});
}

test "Multiple named POINT_DATA and CELL_DATA scalars keep the last SCALARS in Vertex.scalar" {
    const gpa = std.testing.allocator;
    const vtk =
        \\# vtk DataFile Version 3.0
        \\Multi
        \\ASCII
        \\DATASET POLYDATA
        \\POINTS 3 float
        \\0 0 0 1 0 0 0 1 0
        \\POLYGONS 1 4
        \\3 0 1 2
        \\POINT_DATA 3
        \\SCALARS first float 1
        \\LOOKUP_TABLE default
        \\1 2 3
        \\SCALARS second float 1
        \\LOOKUP_TABLE default
        \\4 5 6
        \\SCALARS first float 1
        \\LOOKUP_TABLE default
        \\7 8 9
        \\CELL_DATA 1
        \\SCALARS first float 1
        \\LOOKUP_TABLE default
        \\-1
        \\FIELD FieldData 1
        \\area 1 1 float
        \\0.5
    ;

    var mesh = try parseVtkLegacy(gpa, vtk);
    defer mesh.deinit(gpa);

    // Same behavior as before named fields: every point SCALARS overwrites Vertex.scalar.
    try std.testing.expectEqualSlices(f32, &.{ 7, 8, 9 }, mesh.scalars());

    // The duplicate point `first` is skipped; the same name in the cell domain is kept.
    try std.testing.expectEqual(@as(usize, 4), mesh.scalar_fields.fieldCount());
    try expectField(&mesh, .point, "first", &.{ 1, 2, 3 });
    try expectField(&mesh, .point, "second", &.{ 4, 5, 6 });
    try expectField(&mesh, .cell, "first", &.{-1});
    try expectField(&mesh, .cell, "area", &.{0.5});
    const second = mesh.scalar_fields.get(mesh.scalar_fields.findIndex(.point, "second").?).?;
    try std.testing.expectEqual(@as(f32, 4), second.range.min);
    try std.testing.expectEqual(@as(f32, 6), second.range.max);
}

test "STRUCTURED_POINTS generates implicit cells and validates CELL_DATA count" {
    const gpa = std.testing.allocator;
    const vtk =
        \\# vtk DataFile Version 3.0
        \\Image
        \\ASCII
        \\DATASET STRUCTURED_POINTS
        \\DIMENSIONS 3 2 1
        \\ORIGIN 0 0 0
        \\SPACING 1 1 1
        \\CELL_DATA 2
        \\SCALARS c float
        \\LOOKUP_TABLE default
        \\1 2
        \\POINT_DATA 6
        \\SCALARS p float
        \\LOOKUP_TABLE default
        \\0 1 2 3 4 5
    ;

    var result = try parseVtkLegacyDetailed(gpa, vtk);
    defer result.deinit(gpa);
    const mesh = &result.mesh;

    try std.testing.expectEqual(DatasetType.structured_points, result.dataset);
    try std.testing.expectEqual(@as(usize, 6), mesh.vertexCount());
    try std.testing.expectEqual(@as(usize, 2), mesh.cellCount());
    try std.testing.expectEqual(soa.CellType.quad, mesh.cell_types.items[1]);
    try std.testing.expectEqualSlices(u32, &.{ 1, 2, 5, 4 }, mesh.cellIndices(1));
    try expectField(mesh, .cell, "c", &.{ 1, 2 });
    try expectField(mesh, .point, "p", &.{ 0, 1, 2, 3, 4, 5 });

    try std.testing.expectError(error.InvalidCount, parseVtkLegacy(gpa,
        \\# vtk DataFile Version 3.0
        \\Image
        \\ASCII
        \\DATASET STRUCTURED_POINTS
        \\DIMENSIONS 3 2 1
        \\CELL_DATA 3
        \\SCALARS c float
        \\LOOKUP_TABLE default
        \\1 2 3
    ));
}

test "BINARY non-finite CELL_DATA is skipped instead of failing the file" {
    const gpa = std.testing.allocator;
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(gpa);

    try buf.appendSlice(gpa,
        \\# vtk DataFile Version 3.0
        \\NaN cells
        \\BINARY
        \\DATASET POLYDATA
        \\POINTS 3 float
        \\
    );
    for ([_]f32{ 0, 0, 0, 1, 0, 0, 0, 1, 0 }) |v| {
        try appendBigF32(&buf, gpa, v);
    }
    try buf.appendSlice(gpa, "\nPOLYGONS 1 4\n");
    for ([_]i32{ 3, 0, 1, 2 }) |v| {
        try appendBigInt32(&buf, gpa, v);
    }
    try buf.appendSlice(gpa, "\nCELL_DATA 1\nSCALARS c float 1\nLOOKUP_TABLE default\n");
    try appendBigInt32(&buf, gpa, 0x7FC00000); // quiet NaN bit pattern

    var mesh = try parseVtkLegacy(gpa, buf.items);
    defer mesh.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 1), mesh.cellCount());
    try std.testing.expectEqual(@as(usize, 0), mesh.scalar_fields.fieldCount());
}

test "Malformed structured datasets return errors with zero leaks" {
    const gpa = std.testing.allocator;
    const hdr = "# vtk DataFile Version 3.0\nTitle\nASCII\n";

    const bad_cases = [_]struct {
        data: []const u8,
        expected: ParseError,
    }{
        // STRUCTURED_GRID POINTS without DIMENSIONS.
        .{ .data = hdr ++ "DATASET STRUCTURED_GRID\nPOINTS 1 float\n0 0 0\n", .expected = error.InvalidHeader },
        // STRUCTURED_GRID point count differs from DIMENSIONS.
        .{ .data = hdr ++ "DATASET STRUCTURED_GRID\nDIMENSIONS 2 2 1\nPOINTS 3 float\n0 0 0 1 0 0 0 1 0\n", .expected = error.InvalidCount },
        // STRUCTURED_GRID without POINTS.
        .{ .data = hdr ++ "DATASET STRUCTURED_GRID\nDIMENSIONS 2 1 1\n", .expected = error.InvalidHeader },
        // RECTILINEAR_GRID coordinate count differs from DIMENSIONS.
        .{ .data = hdr ++ "DATASET RECTILINEAR_GRID\nDIMENSIONS 2 1 1\nX_COORDINATES 3 float\n0 1 2\n", .expected = error.InvalidCount },
        // RECTILINEAR_GRID missing Z_COORDINATES.
        .{ .data = hdr ++ "DATASET RECTILINEAR_GRID\nX_COORDINATES 1 float\n0\nY_COORDINATES 1 float\n0\n", .expected = error.InvalidHeader },
        // RECTILINEAR_GRID repeated axis.
        .{ .data = hdr ++ "DATASET RECTILINEAR_GRID\nX_COORDINATES 1 float\n0\nX_COORDINATES 1 float\n0\n", .expected = error.InvalidHeader },
        // RECTILINEAR_GRID non-finite coordinate.
        .{ .data = hdr ++ "DATASET RECTILINEAR_GRID\nX_COORDINATES 2 float\n0 NaN\n", .expected = error.InvalidNumber },
        // RECTILINEAR_GRID forged huge coordinate count.
        .{ .data = hdr ++ "DATASET RECTILINEAR_GRID\nX_COORDINATES 4000000000 float\n0 1\n", .expected = error.InvalidCount },
        // DIMENSIONS is not valid for POLYDATA.
        .{ .data = hdr ++ "DATASET POLYDATA\nDIMENSIONS 2 2 2\n", .expected = error.InvalidHeader },
        // Coordinates are not valid for STRUCTURED_GRID.
        .{ .data = hdr ++ "DATASET STRUCTURED_GRID\nX_COORDINATES 1 float\n0\n", .expected = error.InvalidHeader },
        // POINTS is not valid for RECTILINEAR_GRID.
        .{ .data = hdr ++ "DATASET RECTILINEAR_GRID\nPOINTS 1 float\n0 0 0\n", .expected = error.InvalidHeader },
        // Truncated dataset-level FIELD array.
        .{ .data = hdr ++ "DATASET POLYDATA\nFIELD FieldData 1\nTimeValue 1 4 double\n1.0\n", .expected = error.TruncatedFile },
    };

    for (bad_cases) |case| {
        try std.testing.expectError(case.expected, parseVtkLegacy(gpa, case.data));
    }
}

test "RECTILINEAR_GRID Cartesian product is bounded before allocation" {
    const gpa = std.testing.allocator;
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(gpa);

    // 128^3 = 2_097_152 implicit points from only 384 coordinates.
    try buf.appendSlice(gpa, "# vtk DataFile Version 3.0\nBig\nASCII\nDATASET RECTILINEAR_GRID\n");
    for ([_][]const u8{ "X_COORDINATES", "Y_COORDINATES", "Z_COORDINATES" }) |kw| {
        try buf.appendSlice(gpa, kw);
        try buf.appendSlice(gpa, " 128 float\n");
        for (0..128) |_| try buf.appendSlice(gpa, "0 ");
        try buf.appendSlice(gpa, "\n");
    }

    // Without data the no-data limit applies.
    try std.testing.expectError(error.InvalidCount, parseVtkLegacy(gpa, buf.items));

    // POINT_DATA claiming every point must be backed by enough remaining bytes.
    try buf.appendSlice(gpa, "POINT_DATA 2097152\nSCALARS s float\n1 2 3\n");
    try std.testing.expectError(error.TruncatedFile, parseVtkLegacy(gpa, buf.items));
}

test "400-iteration PRNG byte-corruption test on STRUCTURED_GRID and RECTILINEAR_GRID files" {
    const gpa = std.testing.allocator;

    var valid_bin: std.ArrayList(u8) = .empty;
    defer valid_bin.deinit(gpa);
    try appendBinaryRectilinearFixture(&valid_bin, gpa);

    var prng = std.Random.DefaultPrng.init(0x57_C7_12ED_0013);
    const rand = prng.random();

    var mut_buf: std.ArrayList(u8) = .empty;
    defer mut_buf.deinit(gpa);

    for (0..400) |iter| {
        const src = if (iter % 2 == 0) ascii_structured_grid_fixture else valid_bin.items;
        mut_buf.clearRetainingCapacity();
        try mut_buf.appendSlice(gpa, src);

        switch (rand.intRangeAtMost(u8, 0, 2)) {
            0 => {
                const cut = rand.intRangeAtMost(usize, 0, mut_buf.items.len);
                mut_buf.shrinkRetainingCapacity(cut);
            },
            1 => {
                const flips = rand.intRangeAtMost(usize, 1, 4);
                for (0..flips) |_| {
                    const idx = rand.uintLessThan(usize, mut_buf.items.len);
                    mut_buf.items[idx] ^= rand.intRangeAtMost(u8, 1, 255);
                }
            },
            else => {
                const idx = rand.uintLessThan(usize, mut_buf.items.len);
                const span = @min(4, mut_buf.items.len - idx);
                rand.bytes(mut_buf.items[idx .. idx + span]);
            },
        }

        if (parseVtkLegacyDetailed(gpa, mut_buf.items)) |result_val| {
            var result = result_val;
            result.deinit(gpa);
        } else |_| {}
    }
}

/// Valid file headers for every encoding and dataset type, so fuzz inputs reach the
/// dataset bodies instead of failing on the first lines.
const fuzz_headers = [_][]const u8{
    "# vtk DataFile Version 3.0\nfuzz\nASCII\nDATASET POLYDATA\n",
    "# vtk DataFile Version 3.0\nfuzz\nASCII\nDATASET UNSTRUCTURED_GRID\n",
    "# vtk DataFile Version 3.0\nfuzz\nASCII\nDATASET STRUCTURED_POINTS\n",
    "# vtk DataFile Version 3.0\nfuzz\nASCII\nDATASET STRUCTURED_GRID\n",
    "# vtk DataFile Version 3.0\nfuzz\nASCII\nDATASET RECTILINEAR_GRID\n",
    "# vtk DataFile Version 3.0\nfuzz\nBINARY\nDATASET POLYDATA\n",
    "# vtk DataFile Version 3.0\nfuzz\nBINARY\nDATASET UNSTRUCTURED_GRID\n",
    "# vtk DataFile Version 3.0\nfuzz\nBINARY\nDATASET STRUCTURED_POINTS\n",
    "# vtk DataFile Version 3.0\nfuzz\nBINARY\nDATASET STRUCTURED_GRID\n",
    "# vtk DataFile Version 3.0\nfuzz\nBINARY\nDATASET RECTILINEAR_GRID\n",
};

fn fuzzVtkLegacyWithHeader(_: void, smith: *std.testing.Smith) !void {
    var buf: [2048]u8 = undefined;
    const len = smith.slice(&buf);
    if (len == 0) return;
    // The first byte selects the header; the rest is the dataset body.
    const header = fuzz_headers[buf[0] % fuzz_headers.len];
    const body = buf[1..len];
    var input: [2048 + 128]u8 = undefined;
    @memcpy(input[0..header.len], header);
    @memcpy(input[header.len..][0..body.len], body);
    var result = parseVtkLegacyDetailed(std.testing.allocator, input[0 .. header.len + body.len]) catch return;
    result.deinit(std.testing.allocator);
}

test "fuzz vtk legacy parser with valid headers for every dataset type" {
    try std.testing.fuzz({}, fuzzVtkLegacyWithHeader, .{});
}

test "013 FR-034: peekVtkLegacyTime reads a FIELD time before the mesh (ascii and binary) as the whole parse does, without parsing the mesh" {
    const gpa = std.testing.allocator;
    const hdr = "# vtk DataFile Version 3.0\nt\n";
    const ascii = hdr ++ "ASCII\nDATASET POLYDATA\nFIELD FieldData 2\nCYCLE 1 1 int\n7\nTIME 1 1 double\n0.25\nPOINTS 1 float\n0 0 0\n";
    const head = (try peekVtkLegacyTime(gpa, ascii)) orelse return error.TestNoHeadTime;
    var whole = try parseVtkLegacyDetailed(gpa, ascii);
    defer whole.deinit(gpa);
    try std.testing.expectEqual(whole.time_value.?, head.value);
    try std.testing.expectEqualStrings(whole.time_variable_name.?, head.name);

    var bin: std.ArrayList(u8) = .empty;
    defer bin.deinit(gpa);
    try bin.appendSlice(gpa, hdr ++ "BINARY\nDATASET POLYDATA\nFIELD FieldData 1\nTimeValue 1 1 double\n");
    try appendBigF64(&bin, gpa, 1.5);
    try bin.appendSlice(gpa, "\nPOINTS 1 float\n");
    for (0..3) |_| try appendBigF32(&bin, gpa, 0.0);
    try bin.appendSlice(gpa, "\n");
    const bhead = (try peekVtkLegacyTime(gpa, bin.items)) orelse return error.TestNoHeadTime;
    try std.testing.expectEqual(@as(f64, 1.5), bhead.value);
    try std.testing.expectEqualStrings("TimeValue", bhead.name);

    // A broken mesh after the head: the whole parse fails, the head reads the time.
    const broken = hdr ++ "ASCII\nDATASET POLYDATA\nFIELD FieldData 1\nTIME 1 1 double\n0.25\nPOINTS 2 float\n0 0 0\n";
    try std.testing.expect(std.meta.isError(parseVtkLegacyDetailed(gpa, broken)));
    try std.testing.expectEqual(@as(f64, 0.25), (try peekVtkLegacyTime(gpa, broken)).?.value);
}

test "013 FR-034: peekVtkLegacyTime is unknown (null) for a FIELD after the mesh, no FIELD, or a head cut before the value" {
    const gpa = std.testing.allocator;
    const hdr = "# vtk DataFile Version 3.0\nt\nASCII\nDATASET POLYDATA\n";
    const after = hdr ++ "POINTS 1 float\n0 0 0\nFIELD FieldData 1\nTIME 1 1 double\n0.25\n";
    var whole = try parseVtkLegacyDetailed(gpa, after);
    defer whole.deinit(gpa);
    try std.testing.expectEqual(@as(?f64, 0.25), whole.time_value);
    try std.testing.expect((try peekVtkLegacyTime(gpa, after)) == null);
    try std.testing.expect((try peekVtkLegacyTime(gpa, hdr ++ "POINTS 1 float\n0 0 0\n")) == null);
    const before = hdr ++ "FIELD FieldData 1\nTIME 1 1 double\n0.25\n";
    try std.testing.expect((try peekVtkLegacyTime(gpa, before[0 .. before.len - 6])) == null);
    // Cut in the middle of the number: not 0.2.
    try std.testing.expect((try peekVtkLegacyTime(gpa, before[0 .. before.len - 3])) == null);
}

// ---------------------------------------------------------------------------
// 015 FR-002: Reference element-by-element BINARY POLYDATA parser & tests
// ---------------------------------------------------------------------------

fn refParsePoints(
    gpa: std.mem.Allocator,
    reader: *Reader,
    format: Format,
    toks: *std.mem.TokenIterator(u8, .any),
    mesh: *soa.SoaMesh,
) ParseError!void {
    const n64 = try parseCount64(toks.next() orelse return error.InvalidHeader);
    const dt_str = toks.next() orelse return error.InvalidHeader;
    if (toks.next() != null) return error.InvalidHeader;
    const dt = VtkDataType.fromStr(dt_str) orelse return error.InvalidHeader;
    if (n64 > max_points) return error.TruncatedFile;
    const elem_size = dt.byteSize();
    switch (format) {
        .binary => if (n64 * 3 * elem_size > reader.remaining()) return error.TruncatedFile,
        .ascii => if (n64 * 5 > reader.remaining()) return error.TruncatedFile,
    }
    const n: usize = @intCast(n64);
    try mesh.reserveVertices(gpa, n);
    for (0..n) |_| {
        const x = try readScalarAsF32(reader, format, dt);
        const y = try readScalarAsF32(reader, format, dt);
        const z = try readScalarAsF32(reader, format, dt);
        if (!std.math.isFinite(x) or !std.math.isFinite(y) or !std.math.isFinite(z)) {
            return error.InvalidNumber;
        }
        try mesh.appendVertex(gpa, .{ .x = x, .y = y, .z = z });
    }
}

fn refParsePolySection(
    gpa: std.mem.Allocator,
    reader: *Reader,
    format: Format,
    toks: *std.mem.TokenIterator(u8, .any),
    kind: PolySectionKind,
    mesh: *soa.SoaMesh,
    scratch: *std.ArrayList(u32),
) ParseError!void {
    const num_cells64 = try parseCount64(toks.next() orelse return error.InvalidHeader);
    const total_ints64 = try parseCount64(toks.next() orelse return error.InvalidHeader);
    if (toks.next() != null) return error.InvalidHeader;
    try validateCellHeaderBounds(format, num_cells64, total_ints64, reader.remaining(), true);
    const num_cells: usize = @intCast(num_cells64);
    const total_ints: usize = @intCast(total_ints64);
    try mesh.reserveCells(
        gpa,
        mesh.cellCount() + num_cells,
        mesh.cell_connectivity.items.len + (total_ints - num_cells),
    );
    const v_count = mesh.vertexCount();
    var ints_read: usize = 0;
    for (0..num_cells) |_| {
        const k_i64 = try readInt32TokenOrBin(reader, format);
        if (k_i64 < 1) return error.InvalidCellIndex;
        const k: usize = @intCast(k_i64);
        if (k > total_ints - (ints_read + 1)) return error.TruncatedFile;
        scratch.clearRetainingCapacity();
        try scratch.ensureTotalCapacity(gpa, k);
        for (0..k) |_| {
            const idx_i64 = try readInt32TokenOrBin(reader, format);
            if (idx_i64 < 0 or @as(u64, @intCast(idx_i64)) >= v_count) {
                return error.InvalidCellIndex;
            }
            scratch.appendAssumeCapacity(@intCast(idx_i64));
        }
        ints_read += 1 + k;
        const ctype: soa.CellType = switch (kind) {
            .vertices => if (k == 1) .vertex else .poly_vertex,
            .lines => if (k == 2) .line else .poly_line,
            .polygons => if (k == 3) .triangle else if (k == 4) .quad else .polygon,
            .triangle_strips => .triangle_strip,
        };
        mesh.appendCell(gpa, ctype, scratch.items) catch |err| switch (err) {
            error.ConnectivityOverflow => return error.InvalidCount,
            error.OutOfMemory => return error.OutOfMemory,
        };
    }
    if (ints_read != total_ints) return error.InvalidCount;
}

fn refParseScalars(
    gpa: std.mem.Allocator,
    reader: *Reader,
    format: Format,
    toks: *std.mem.TokenIterator(u8, .any),
    domain: AttrDomain,
    count: usize,
    mesh: *soa.SoaMesh,
) ParseError!void {
    const name = toks.next() orelse return error.InvalidHeader;
    const dt_str = toks.next() orelse return error.InvalidHeader;
    const dt = VtkDataType.fromStr(dt_str) orelse return error.InvalidHeader;
    const num_comp: u64 = if (toks.next()) |comp_tok| try parseCount64(comp_tok) else 1;
    if (toks.next() != null) return error.InvalidHeader;
    if (num_comp == 0 or num_comp > 64) return error.InvalidCount;
    try consumeOptionalLookupTable(reader, format);
    const total_vals = @as(u64, count) * num_comp;
    switch (format) {
        .binary => if (total_vals * dt.byteSize() > reader.remaining()) return error.TruncatedFile,
        .ascii => if (total_vals > reader.remaining()) return error.TruncatedFile,
    }
    const values = try readValueBuffer(gpa, reader, format, dt, total_vals);
    defer gpa.free(values);
    const ncomp_usize: usize = @intCast(num_comp);
    if (domain == .point) {
        if (!allFinite(values)) return error.InvalidNumber;
        const scalars = mesh.scalarsMut();
        for (0..count) |i| scalars[i] = values[i * ncomp_usize];
        mesh.has_scalar = true;
    }
    if (ncomp_usize == 1) {
        try registerScalar(gpa, mesh, domain, name, values);
    } else {
        const first = try gpa.alloc(f32, count);
        defer gpa.free(first);
        for (first, 0..) |*v, i| v.* = values[i * ncomp_usize];
        try registerScalar(gpa, mesh, domain, name, first);
    }
}

/// Reference element-by-element parser for BINARY `POLYDATA` equivalence tests.
fn refParseBinaryPolydata(gpa: std.mem.Allocator, data: []const u8) ParseError!soa.SoaMesh {
    var reader = Reader{ .data = data };
    const line1 = reader.nextLine() orelse return error.InvalidHeader;
    if (!std.mem.startsWith(u8, line1, "# vtk DataFile Version")) return error.InvalidHeader;
    _ = reader.nextLine() orelse return error.InvalidHeader;
    const fmt_line = std.mem.trim(u8, reader.nextLine() orelse return error.InvalidHeader, " \t\r");
    if (!std.ascii.eqlIgnoreCase(fmt_line, "BINARY")) return error.UnsupportedFormat;
    const ds_line = reader.nextNonEmptyLine() orelse return error.InvalidHeader;
    var ds_toks = std.mem.tokenizeAny(u8, ds_line, " \t");
    if (!std.ascii.eqlIgnoreCase(ds_toks.next() orelse return error.InvalidHeader, "DATASET")) return error.InvalidHeader;
    if (!std.ascii.eqlIgnoreCase(ds_toks.next() orelse return error.UnsupportedDataset, "POLYDATA")) return error.UnsupportedDataset;

    var mesh: soa.SoaMesh = .empty;
    errdefer mesh.deinit(gpa);
    var scratch: std.ArrayList(u32) = .empty;
    defer scratch.deinit(gpa);
    var attr_domain: AttrDomain = .none;
    var attr_count: usize = 0;

    while (reader.nextNonEmptyLine()) |line| {
        var toks = std.mem.tokenizeAny(u8, line, " \t");
        const kw = toks.next() orelse continue;
        if (std.ascii.eqlIgnoreCase(kw, "POINTS")) {
            try refParsePoints(gpa, &reader, .binary, &toks, &mesh);
            attr_domain = .none;
        } else if (std.ascii.eqlIgnoreCase(kw, "VERTICES")) {
            try refParsePolySection(gpa, &reader, .binary, &toks, .vertices, &mesh, &scratch);
            attr_domain = .none;
        } else if (std.ascii.eqlIgnoreCase(kw, "LINES")) {
            try refParsePolySection(gpa, &reader, .binary, &toks, .lines, &mesh, &scratch);
            attr_domain = .none;
        } else if (std.ascii.eqlIgnoreCase(kw, "POLYGONS")) {
            try refParsePolySection(gpa, &reader, .binary, &toks, .polygons, &mesh, &scratch);
            attr_domain = .none;
        } else if (std.ascii.eqlIgnoreCase(kw, "TRIANGLE_STRIPS")) {
            try refParsePolySection(gpa, &reader, .binary, &toks, .triangle_strips, &mesh, &scratch);
            attr_domain = .none;
        } else if (std.ascii.eqlIgnoreCase(kw, "POINT_DATA")) {
            const count64 = try parseCount64(toks.next() orelse return error.InvalidHeader);
            if (toks.next() != null) return error.InvalidHeader;
            if (count64 != mesh.vertexCount()) return error.InvalidCount;
            attr_domain = .point;
            attr_count = @intCast(count64);
        } else if (std.ascii.eqlIgnoreCase(kw, "CELL_DATA")) {
            const count64 = try parseCount64(toks.next() orelse return error.InvalidHeader);
            if (toks.next() != null) return error.InvalidHeader;
            if (count64 != mesh.cellCount()) return error.InvalidCount;
            attr_domain = .cell;
            attr_count = @intCast(count64);
        } else if (std.ascii.eqlIgnoreCase(kw, "SCALARS")) {
            if (attr_domain == .none) return error.InvalidHeader;
            try refParseScalars(gpa, &reader, .binary, &toks, attr_domain, attr_count, &mesh);
        } else {
            return error.InvalidHeader;
        }
    }
    return mesh;
}

fn expectMeshesIdentical(a: *const soa.SoaMesh, b: *const soa.SoaMesh) !void {
    try std.testing.expectEqual(a.vertexCount(), b.vertexCount());
    try std.testing.expectEqual(a.cellCount(), b.cellCount());
    try std.testing.expectEqual(a.has_scalar, b.has_scalar);
    try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(a.xs()), std.mem.sliceAsBytes(b.xs()));
    try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(a.ys()), std.mem.sliceAsBytes(b.ys()));
    try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(a.zs()), std.mem.sliceAsBytes(b.zs()));
    try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(a.scalars()), std.mem.sliceAsBytes(b.scalars()));
    try std.testing.expectEqualSlices(soa.CellType, a.cell_types.items, b.cell_types.items);
    try std.testing.expectEqualSlices(u32, a.cell_offsets.items, b.cell_offsets.items);
    try std.testing.expectEqualSlices(u32, a.cell_connectivity.items, b.cell_connectivity.items);
    try std.testing.expectEqual(a.scalar_fields.fieldCount(), b.scalar_fields.fieldCount());
    for (0..a.scalar_fields.fieldCount()) |i| {
        const fa = a.scalar_fields.fields.items[i];
        const fb = b.scalar_fields.fields.items[i];
        try std.testing.expectEqual(fa.domain, fb.domain);
        try std.testing.expectEqualStrings(fa.name, fb.name);
        try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(fa.values), std.mem.sliceAsBytes(fb.values));
    }
}

const RefMixedMode = enum { all_tri, avg_four_mixed, general_mixed };

fn buildRandomBinaryPolydata(
    gpa: std.mem.Allocator,
    rng: std.Random,
    use_double_pts: bool,
    n_pts: usize,
    n_cells: usize,
    mixed_mode: RefMixedMode,
    scalar_spec: ?struct {
        domain: AttrDomain,
        name: []const u8,
        use_double: bool,
        num_comp: usize,
        inject_non_finite: bool,
    },
    extra_dup_or_long_scalar: bool,
) !std.ArrayList(u8) {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    const dt_pts = if (use_double_pts) "double" else "float";
    const hdr = try std.fmt.allocPrint(
        gpa,
        "# vtk DataFile Version 3.0\nrand\nBINARY\nDATASET POLYDATA\nPOINTS {d} {s}\n",
        .{ n_pts, dt_pts },
    );
    defer gpa.free(hdr);
    try out.appendSlice(gpa, hdr);
    for (0..n_pts * 3) |_| {
        const v: f32 = (rng.float(f32) - 0.5) * 100.0;
        if (use_double_pts) try appendBigF64(&out, gpa, v) else try appendBigF32(&out, gpa, v);
    }

    if (n_cells > 0) {
        var poly_ints: std.ArrayList(i32) = .empty;
        defer poly_ints.deinit(gpa);
        switch (mixed_mode) {
            .all_tri => {
                for (0..n_cells) |_| {
                    try poly_ints.append(gpa, 3);
                    for (0..3) |_| try poly_ints.append(gpa, @intCast(rng.uintLessThan(usize, n_pts)));
                }
            },
            .avg_four_mixed => {
                // Pairs of (quad: 1+4=5) + (2-vertex polygon: 1+2=3) => total_ints == n_cells * 4!
                var ci: usize = 0;
                while (ci + 1 < n_cells) : (ci += 2) {
                    try poly_ints.append(gpa, 4);
                    for (0..4) |_| try poly_ints.append(gpa, @intCast(rng.uintLessThan(usize, n_pts)));
                    try poly_ints.append(gpa, 2);
                    for (0..2) |_| try poly_ints.append(gpa, @intCast(rng.uintLessThan(usize, n_pts)));
                }
                if (ci < n_cells) {
                    try poly_ints.append(gpa, 3);
                    for (0..3) |_| try poly_ints.append(gpa, @intCast(rng.uintLessThan(usize, n_pts)));
                }
            },
            .general_mixed => {
                for (0..n_cells) |_| {
                    const k: usize = 3 + rng.uintLessThan(usize, 3); // 3, 4, or 5
                    try poly_ints.append(gpa, @intCast(k));
                    for (0..k) |_| try poly_ints.append(gpa, @intCast(rng.uintLessThan(usize, n_pts)));
                }
            },
        }
        const poly_hdr = try std.fmt.allocPrint(gpa, "\nPOLYGONS {d} {d}\n", .{ n_cells, poly_ints.items.len });
        defer gpa.free(poly_hdr);
        try out.appendSlice(gpa, poly_hdr);
        for (poly_ints.items) |v| try appendBigInt32(&out, gpa, v);
    }

    if (scalar_spec) |sp| {
        const count = if (sp.domain == .point) n_pts else n_cells;
        const dom_kw = if (sp.domain == .point) "POINT_DATA" else "CELL_DATA";
        const dt_sc = if (sp.use_double) "double" else "float";
        const sc_hdr = try std.fmt.allocPrint(
            gpa,
            "\n{s} {d}\nSCALARS {s} {s} {d}\nLOOKUP_TABLE default\n",
            .{ dom_kw, count, sp.name, dt_sc, sp.num_comp },
        );
        defer gpa.free(sc_hdr);
        try out.appendSlice(gpa, sc_hdr);
        const total = count * sp.num_comp;
        const bad_idx = if (sp.inject_non_finite and total > 0) rng.uintLessThan(usize, total) else total;
        for (0..total) |i| {
            const v: f32 = if (i == bad_idx) std.math.nan(f32) else rng.float(f32) * 10.0 - 5.0;
            if (sp.use_double) try appendBigF64(&out, gpa, v) else try appendBigF32(&out, gpa, v);
        }
        if (extra_dup_or_long_scalar) {
            // Duplicate name + >128-byte name must both be ignored without leaking.
            const dup_hdr = try std.fmt.allocPrint(gpa, "\nSCALARS {s} float 1\nLOOKUP_TABLE default\n", .{sp.name});
            defer gpa.free(dup_hdr);
            try out.appendSlice(gpa, dup_hdr);
            for (0..count) |i| try appendBigF32(&out, gpa, @floatFromInt(i));
            const long_name: [140]u8 = @splat('s');
            const long_hdr = try std.fmt.allocPrint(gpa, "\nSCALARS {s} float 1\nLOOKUP_TABLE default\n", .{&long_name});
            defer gpa.free(long_hdr);
            try out.appendSlice(gpa, long_hdr);
            for (0..count) |i| try appendBigF32(&out, gpa, @floatFromInt(i));
        }
    }
    return out;
}

test "015 FR-002: vtk_legacy BINARY POLYDATA matches reference element-by-element parser across randomized cases" {
    const gpa = std.testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x015_2026_1219);
    const rng = prng.random();

    const cases = [_]struct {
        double_pts: bool,
        n_pts: usize,
        n_cells: usize,
        mixed: RefMixedMode,
        dom: AttrDomain,
        double_sc: bool,
        ncomp: usize,
        dup_long: bool,
    }{
        .{ .double_pts = false, .n_pts = 64, .n_cells = 48, .mixed = .all_tri, .dom = .point, .double_sc = false, .ncomp = 1, .dup_long = true },
        .{ .double_pts = true, .n_pts = 48, .n_cells = 32, .mixed = .all_tri, .dom = .point, .double_sc = true, .ncomp = 1, .dup_long = false },
        .{ .double_pts = false, .n_pts = 32, .n_cells = 20, .mixed = .all_tri, .dom = .cell, .double_sc = false, .ncomp = 1, .dup_long = true },
        .{ .double_pts = true, .n_pts = 32, .n_cells = 16, .mixed = .all_tri, .dom = .point, .double_sc = true, .ncomp = 3, .dup_long = false },
        // Critical trap: total_ints == num_cells * 4 but cells are quads (5) + 2-vertex (3).
        .{ .double_pts = false, .n_pts = 40, .n_cells = 12, .mixed = .avg_four_mixed, .dom = .point, .double_sc = false, .ncomp = 1, .dup_long = false },
        .{ .double_pts = true, .n_pts = 40, .n_cells = 11, .mixed = .avg_four_mixed, .dom = .cell, .double_sc = true, .ncomp = 1, .dup_long = false },
        // General mixed polygons.
        .{ .double_pts = false, .n_pts = 50, .n_cells = 24, .mixed = .general_mixed, .dom = .point, .double_sc = false, .ncomp = 2, .dup_long = false },
        // Zero vertices / zero cells.
        .{ .double_pts = false, .n_pts = 0, .n_cells = 0, .mixed = .all_tri, .dom = .point, .double_sc = false, .ncomp = 1, .dup_long = false },
        .{ .double_pts = true, .n_pts = 10, .n_cells = 0, .mixed = .all_tri, .dom = .point, .double_sc = true, .ncomp = 1, .dup_long = false },
    };

    for (cases) |tc| {
        var buf = try buildRandomBinaryPolydata(
            gpa,
            rng,
            tc.double_pts,
            tc.n_pts,
            tc.n_cells,
            tc.mixed,
            .{ .domain = tc.dom, .name = "temp", .use_double = tc.double_sc, .num_comp = tc.ncomp, .inject_non_finite = false },
            tc.dup_long,
        );
        defer buf.deinit(gpa);

        var ref = try refParseBinaryPolydata(gpa, buf.items);
        defer ref.deinit(gpa);
        var got = try parseVtkLegacy(gpa, buf.items);
        defer got.deinit(gpa);
        try expectMeshesIdentical(&ref, &got);
    }

    // Also run 20 additional random all-tri & mixed combinations.
    for (0..20) |iter| {
        const use_double = (iter & 1) != 0;
        const n_pts = 5 + rng.uintLessThan(usize, 60);
        const n_cells = 1 + rng.uintLessThan(usize, 40);
        const mixed: RefMixedMode = switch (iter % 3) {
            0 => .all_tri,
            1 => .avg_four_mixed,
            else => .general_mixed,
        };
        var buf = try buildRandomBinaryPolydata(
            gpa,
            rng,
            use_double,
            n_pts,
            n_cells,
            mixed,
            .{ .domain = if (iter % 2 == 0) .point else .cell, .name = "p", .use_double = (iter % 4 >= 2), .num_comp = 1, .inject_non_finite = false },
            false,
        );
        defer buf.deinit(gpa);

        var ref = try refParseBinaryPolydata(gpa, buf.items);
        defer ref.deinit(gpa);
        var got = try parseVtkLegacy(gpa, buf.items);
        defer got.deinit(gpa);
        try expectMeshesIdentical(&ref, &got);
    }
}

test "015 FR-002/FR-003: vtk_legacy NaN, OOB index, truncation, and VTK 5.x semantics match reference" {
    const gpa = std.testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x015_E770);
    const rng = prng.random();

    // 1. POINTS containing NaN / +Inf / -Inf -> InvalidNumber in both.
    for ([_]f32{ std.math.nan(f32), std.math.inf(f32), -std.math.inf(f32) }) |bad| {
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(gpa);
        try buf.appendSlice(gpa, "# vtk DataFile Version 3.0\nbadpts\nBINARY\nDATASET POLYDATA\nPOINTS 4 float\n");
        for (0..12) |i| try appendBigF32(&buf, gpa, if (i == 7) bad else 1.0);
        try std.testing.expectError(error.InvalidNumber, refParseBinaryPolydata(gpa, buf.items));
        try std.testing.expectError(error.InvalidNumber, parseVtkLegacy(gpa, buf.items));
    }

    // 2. POINT_DATA SCALARS containing NaN -> InvalidNumber in both.
    {
        var buf = try buildRandomBinaryPolydata(
            gpa,
            rng,
            false,
            16,
            8,
            .all_tri,
            .{ .domain = .point, .name = "s", .use_double = false, .num_comp = 1, .inject_non_finite = true },
            false,
        );
        defer buf.deinit(gpa);
        try std.testing.expectError(error.InvalidNumber, refParseBinaryPolydata(gpa, buf.items));
        try std.testing.expectError(error.InvalidNumber, parseVtkLegacy(gpa, buf.items));
    }

    // 3. CELL_DATA BINARY SCALARS containing NaN -> BOTH succeed and skip registration.
    for ([_]bool{ false, true }) |use_double| {
        var buf = try buildRandomBinaryPolydata(
            gpa,
            rng,
            use_double,
            12,
            6,
            .all_tri,
            .{ .domain = .cell, .name = "cbad", .use_double = use_double, .num_comp = 1, .inject_non_finite = true },
            false,
        );
        defer buf.deinit(gpa);
        var ref = try refParseBinaryPolydata(gpa, buf.items);
        defer ref.deinit(gpa);
        var got = try parseVtkLegacy(gpa, buf.items);
        defer got.deinit(gpa);
        try std.testing.expectEqual(@as(usize, 0), ref.scalar_fields.fieldCount());
        try expectMeshesIdentical(&ref, &got);
    }

    // 4. Out-of-bounds cell index (negative and >= v_count) in all-triangle POLYGONS.
    for ([_]i32{ -1, 4 }) |bad_idx| {
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(gpa);
        try buf.appendSlice(gpa, "# vtk DataFile Version 3.0\noob\nBINARY\nDATASET POLYDATA\nPOINTS 4 float\n");
        for (0..12) |_| try appendBigF32(&buf, gpa, 0.0);
        try buf.appendSlice(gpa, "\nPOLYGONS 2 8\n");
        for ([_]i32{ 3, 0, 1, 2, 3, 0, 1, bad_idx }) |v| try appendBigInt32(&buf, gpa, v);
        try std.testing.expectError(error.InvalidCellIndex, refParseBinaryPolydata(gpa, buf.items));
        try std.testing.expectError(error.InvalidCellIndex, parseVtkLegacy(gpa, buf.items));
    }

    // 5. Truncated payloads inside POINTS, POLYGONS, and SCALARS.
    {
        var buf = try buildRandomBinaryPolydata(
            gpa,
            rng,
            false,
            10,
            6,
            .all_tri,
            .{ .domain = .point, .name = "t", .use_double = false, .num_comp = 1, .inject_non_finite = false },
            false,
        );
        defer buf.deinit(gpa);
        for ([_]usize{ 1, 7, 45, buf.items.len / 2, buf.items.len - 1 }) |cut| {
            const sub = buf.items[0..cut];
            const ref_err: ?ParseError = if (refParseBinaryPolydata(gpa, sub)) |m_val| blk: {
                var m = m_val;
                m.deinit(gpa);
                break :blk null;
            } else |e| e;
            const got_err: ?ParseError = if (parseVtkLegacy(gpa, sub)) |m_val| blk: {
                var m = m_val;
                m.deinit(gpa);
                break :blk null;
            } else |e| e;
            try std.testing.expectEqual(ref_err, got_err);
        }
    }

    // 6. VTK 5.x UNSTRUCTURED_GRID OFFSETS/CONNECTIVITY continues to parse via existing path.
    {
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(gpa);
        try buf.appendSlice(gpa, "# vtk DataFile Version 5.1\nv5\nBINARY\nDATASET UNSTRUCTURED_GRID\nPOINTS 4 float\n");
        for ([_]f32{ 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1 }) |v| try appendBigF32(&buf, gpa, v);
        try buf.appendSlice(gpa, "\nCELLS 2 3\nOFFSETS vtktypeint32\n");
        for ([_]i32{ 0, 3 }) |v| try appendBigInt32(&buf, gpa, v);
        try buf.appendSlice(gpa, "\nCONNECTIVITY vtktypeint32\n");
        for ([_]i32{ 0, 1, 2 }) |v| try appendBigInt32(&buf, gpa, v);
        try buf.appendSlice(gpa, "\nCELL_TYPES 1\n");
        try appendBigInt32(&buf, gpa, 5);
        var m = try parseVtkLegacy(gpa, buf.items);
        defer m.deinit(gpa);
        try std.testing.expectEqual(@as(usize, 4), m.vertexCount());
        try std.testing.expectEqual(@as(usize, 1), m.cellCount());
        try std.testing.expectEqualSlices(u32, &.{ 0, 1, 2 }, m.cellIndices(0));
    }
}

test "015 FR-005: parallel ParseOptions matches single-threaded output and joins safely on errors" {
    const gpa = std.testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x015_FA7A_11E1);
    const rng = prng.random();
    const par_opts: ParseOptions = .{ .max_threads = 4, .min_parallel_elements = 16 };

    // 1. All-triangle float and double datasets match single-threaded output identically.
    for ([_]bool{ false, true }) |use_double| {
        for ([_]AttrDomain{ .point, .cell }) |dom| {
            var buf = try buildRandomBinaryPolydata(
                gpa,
                rng,
                use_double,
                137,
                97,
                .all_tri,
                .{ .domain = dom, .name = "val", .use_double = use_double, .num_comp = 1, .inject_non_finite = false },
                false,
            );
            defer buf.deinit(gpa);

            var seq = try parseVtkLegacyWithOptions(gpa, buf.items, .{ .max_threads = 1 });
            defer seq.deinit(gpa);
            var par = try parseVtkLegacyWithOptions(gpa, buf.items, par_opts);
            defer par.deinit(gpa);
            try expectMeshesIdentical(&seq, &par);
        }
    }

    // 2. Average-4 mixed POLYGONS falls back cleanly under parallel mode.
    {
        var buf = try buildRandomBinaryPolydata(
            gpa,
            rng,
            false,
            120,
            64,
            .avg_four_mixed,
            .{ .domain = .point, .name = "m", .use_double = false, .num_comp = 1, .inject_non_finite = false },
            false,
        );
        defer buf.deinit(gpa);
        var seq = try parseVtkLegacyWithOptions(gpa, buf.items, .{ .max_threads = 1 });
        defer seq.deinit(gpa);
        var par = try parseVtkLegacyWithOptions(gpa, buf.items, par_opts);
        defer par.deinit(gpa);
        try expectMeshesIdentical(&seq, &par);
    }

    // 3. Error injection in late worker chunks returns exact errors with zero leaks.
    {
        // NaN in POINTS (chunk 3).
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(gpa);
        try buf.appendSlice(gpa, "# vtk DataFile Version 3.0\nparbad\nBINARY\nDATASET POLYDATA\nPOINTS 100 float\n");
        for (0..300) |i| try appendBigF32(&buf, gpa, if (i == 275) std.math.nan(f32) else 1.0);
        try std.testing.expectError(error.InvalidNumber, parseVtkLegacyWithOptions(gpa, buf.items, par_opts));
    }
    {
        // NaN in POINT_DATA SCALARS (chunk 2).
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(gpa);
        try buf.appendSlice(gpa, "# vtk DataFile Version 3.0\nparsc\nBINARY\nDATASET POLYDATA\nPOINTS 100 float\n");
        for (0..300) |_| try appendBigF32(&buf, gpa, 0.5);
        try buf.appendSlice(gpa, "\nPOINT_DATA 100\nSCALARS s float 1\nLOOKUP_TABLE default\n");
        for (0..100) |i| try appendBigF32(&buf, gpa, if (i == 63) std.math.inf(f32) else 2.0);
        try std.testing.expectError(error.InvalidNumber, parseVtkLegacyWithOptions(gpa, buf.items, par_opts));
    }
    {
        // Out-of-bounds index in POLYGONS (chunk 3).
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(gpa);
        try buf.appendSlice(gpa, "# vtk DataFile Version 3.0\nparoob\nBINARY\nDATASET POLYDATA\nPOINTS 100 float\n");
        for (0..300) |_| try appendBigF32(&buf, gpa, 0.0);
        try buf.appendSlice(gpa, "\nPOLYGONS 80 320\n");
        for (0..80) |ci| {
            try appendBigInt32(&buf, gpa, 3);
            try appendBigInt32(&buf, gpa, 0);
            try appendBigInt32(&buf, gpa, 1);
            try appendBigInt32(&buf, gpa, if (ci == 75) 100 else 2);
        }
        try std.testing.expectError(error.InvalidCellIndex, parseVtkLegacyWithOptions(gpa, buf.items, par_opts));
    }
}
