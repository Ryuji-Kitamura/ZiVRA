//! Mesh loading and writing for the CLI (moved from `src/cli/commands.zig`
//! in refactor step G13).

const std = @import("std");
const mmap_file = @import("io").mmap_file;
const soa = @import("data").soa_mesh;
const dataset_sequence = @import("mesh").dataset_sequence;
const csv_parser = @import("parse").csv_parser;
const vtk_legacy = @import("parse").vtk_legacy;
const vtu_xml = @import("parse").vtu_xml;
const mcp_server = @import("mcp").server;

pub const Format = enum {
    csv,
    vtk_legacy,
    vtu_xml,

    pub fn label(self: Format) []const u8 {
        return switch (self) {
            .csv => "csv",
            .vtk_legacy => "vtk",
            .vtu_xml => "vtu",
        };
    }
};

pub const LoadedMesh = struct {
    mesh: soa.SoaMesh,
    format: Format,
    file_bytes: usize,
    parse_ns: i96,
    step_index: u32 = 0,
    total_steps: u32 = 1,
    step_time: f64 = 0.0,
    step_time_float32: bool = false,
    label: []const u8 = "",
    owned_label: ?[]u8 = null,
    /// `dataset_format` (data-model.md `MeshFormat`, e.g. `"vtk_polydata"`, `"vtp_xml"`,
    /// `"csv"`); static memory. Set by `loadMeshFromFile`; empty after a sequence load
    /// (see `mcp_server.stepDatasetFormat`, which may read the file header again).
    dataset_format: []const u8 = "",

    pub fn deinit(self: *LoadedMesh, gpa: std.mem.Allocator) void {
        if (self.owned_label) |lbl| gpa.free(lbl);
        self.mesh.deinit(gpa);
    }
};

pub fn formatFromMeshFormat(fmt: dataset_sequence.MeshFormat) Format {
    return switch (fmt) {
        .csv => .csv,
        .vtk_legacy => .vtk_legacy,
        .vtu_xml => .vtu_xml,
    };
}

/// Loads a specific timestep (`step`, default 0) from any file, directory, `.pvd`, or `.zip`.
pub fn loadMeshFromDatasetStep(io: std.Io, gpa: std.mem.Allocator, path: []const u8, step: u32) !LoadedMesh {
    const t0 = std.Io.Clock.Timestamp.now(io, .awake);

    var seq = try dataset_sequence.DatasetSequence.open(io, gpa, path);
    defer seq.deinit();

    var loaded = try loadMeshFromSequenceStep(io, gpa, &seq, step);
    loaded.parse_ns = t0.untilNow(io).raw.nanoseconds;
    return loaded;
}

/// Loads timestep `step` of an opened sequence. `step_time` follows the sequence's
/// active time axis; `parse_ns` covers only this step.
pub fn loadMeshFromSequenceStep(
    io: std.Io,
    gpa: std.mem.Allocator,
    seq: *const dataset_sequence.DatasetSequence,
    step: u32,
) !LoadedMesh {
    const t0 = std.Io.Clock.Timestamp.now(io, .awake);

    const total = seq.stepCount();
    if (total == 0) return error.InvalidArguments;
    if (step >= total) return error.InvalidArguments;

    const meta = try seq.stepMeta(step);
    var mesh = try seq.loadStepMesh(io, gpa, step);
    errdefer mesh.deinit(gpa);

    const owned_label = try gpa.dupe(u8, meta.label);
    errdefer gpa.free(owned_label);

    const elapsed_ns = t0.untilNow(io).raw.nanoseconds;
    return .{
        .mesh = mesh,
        .format = formatFromMeshFormat(meta.format),
        .file_bytes = @intCast(@min(meta.uncompressed_size, std.math.maxInt(usize))),
        .parse_ns = elapsed_ns,
        .step_index = step,
        .total_steps = total,
        .step_time = meta.time_value,
        .step_time_float32 = meta.time_float32,
        .label = owned_label,
        .owned_label = owned_label,
    };
}

pub const CliError = error{
    InvalidArguments,
    UnknownSubcommand,
    MissingInputFile,
    MissingArgumentValue,
    UnsupportedOutputFormat,
};

fn endsWithIgnoreCase(haystack: []const u8, suffix: []const u8) bool {
    if (haystack.len < suffix.len) return false;
    return std.ascii.eqlIgnoreCase(haystack[haystack.len - suffix.len ..], suffix);
}

/// Detects dataset format from filename extension or leading content bytes.
pub fn detectFormat(path: []const u8, data: []const u8) Format {
    if (endsWithIgnoreCase(path, ".csv")) return .csv;
    if (endsWithIgnoreCase(path, ".vtk")) return .vtk_legacy;
    // `.vtu`, `.vtp`, `.vti`, `.vts`, `.vtr` all go through `vtu_xml.parseVtkXml`.
    if (vtu_xml.DatasetKind.fromExtension(path) != null) return .vtu_xml;

    const trimmed = std.mem.trimStart(u8, data, " \t\r\n");
    if (std.mem.startsWith(u8, trimmed, "# vtk DataFile")) return .vtk_legacy;
    if (std.mem.startsWith(u8, trimmed, "<?xml") or std.mem.startsWith(u8, trimmed, "<VTKFile")) return .vtu_xml;
    return .csv;
}

/// Opens `path` via zero-copy `mmap` and parses it into a `SoaMesh`.
pub fn loadMeshFromFile(io: std.Io, gpa: std.mem.Allocator, path: []const u8) !LoadedMesh {
    const t0 = std.Io.Clock.Timestamp.now(io, .awake);

    var mapped = try mmap_file.MappedFile.open(io, path);
    defer mapped.close();

    const fmt = detectFormat(path, mapped.data);
    var dataset_format: []const u8 = "csv";
    var step_time: f64 = 0.0;
    var mesh = switch (fmt) {
        .csv => try csv_parser.parseCsv(gpa, mapped.data),
        .vtk_legacy => blk: {
            // The mesh is moved out; the result holds nothing else to free.
            const result = try vtk_legacy.parseVtkLegacyDetailed(gpa, mapped.data);
            dataset_format = mcp_server.legacyDatasetLabel(result.dataset);
            step_time = result.time_value orelse 0.0;
            break :blk result.mesh;
        },
        .vtu_xml => blk: {
            // Every VTK XML kind (`.vtu`, `.vtp`, `.vti`, `.vts`, `.vtr`).
            const result = try vtu_xml.parseVtkXml(gpa, mapped.data);
            dataset_format = mcp_server.xmlDatasetLabel(result.kind);
            step_time = result.time_value orelse 0.0;
            break :blk result.mesh;
        },
    };
    errdefer mesh.deinit(gpa);

    const elapsed_ns = t0.untilNow(io).raw.nanoseconds;
    return .{
        .mesh = mesh,
        .format = fmt,
        .file_bytes = mapped.data.len,
        .parse_ns = elapsed_ns,
        .step_time = step_time,
        .dataset_format = dataset_format,
    };
}

/// Output file formats accepted by `slice -o` and `convert`.
const OutputFormat = enum { csv, vtk, vtu };

fn outputFormatFor(out_path: []const u8) ?OutputFormat {
    if (endsWithIgnoreCase(out_path, ".csv")) return .csv;
    if (endsWithIgnoreCase(out_path, ".vtk")) return .vtk;
    if (endsWithIgnoreCase(out_path, ".vtu")) return .vtu;
    return null;
}

/// Writes `mesh` to `.csv`, Legacy ASCII `.vtk` (`UNSTRUCTURED_GRID`), or ASCII VTK XML
/// `.vtu` (`UnstructuredGrid`). `POLYDATA`-origin meshes are written as unstructured cells.
pub fn writeMeshToPath(io: std.Io, mesh: *const soa.SoaMesh, out_path: []const u8) !void {
    const out_format = outputFormatFor(out_path) orelse return error.UnsupportedOutputFormat;

    const file = try std.Io.Dir.cwd().createFile(io, out_path, .{});
    defer file.close(io);

    var write_buf: [16 * 1024]u8 = undefined;
    var fw = file.writer(io, &write_buf);
    const w = &fw.interface;

    switch (out_format) {
        .csv => try writeCsv(w, mesh),
        .vtk => try writeVtkAscii(w, mesh),
        .vtu => try writeVtuAscii(w, mesh),
    }
    try w.flush();
}

fn writeCsv(w: *std.Io.Writer, mesh: *const soa.SoaMesh) !void {
    if (mesh.has_scalar) {
        try w.writeAll("x,y,z,scalar\n");
    } else {
        try w.writeAll("x,y,z\n");
    }
    const xs = mesh.xs();
    const ys = mesh.ys();
    const zs = mesh.zs();
    const scalars = mesh.scalars();
    for (0..mesh.vertexCount()) |i| {
        if (mesh.has_scalar) {
            try w.print("{d},{d},{d},{d}\n", .{ xs[i], ys[i], zs[i], scalars[i] });
        } else {
            try w.print("{d},{d},{d}\n", .{ xs[i], ys[i], zs[i] });
        }
    }
}

fn writeVtkAscii(w: *std.Io.Writer, mesh: *const soa.SoaMesh) !void {
    try w.writeAll("# vtk DataFile Version 4.2\n");
    try w.writeAll("zvr exported mesh\n");
    try w.writeAll("ASCII\n");
    try w.writeAll("DATASET UNSTRUCTURED_GRID\n");

    const npts = mesh.vertexCount();
    try w.print("POINTS {d} float\n", .{npts});
    const xs = mesh.xs();
    const ys = mesh.ys();
    const zs = mesh.zs();
    for (0..npts) |i| {
        try w.print("{d} {d} {d}\n", .{ xs[i], ys[i], zs[i] });
    }

    const ncells = mesh.cellCount();
    if (ncells > 0) {
        const total_ints = ncells + mesh.cell_connectivity.items.len;
        try w.print("CELLS {d} {d}\n", .{ ncells, total_ints });
        for (0..ncells) |ci| {
            const idx_slice = mesh.cellIndices(ci);
            try w.print("{d}", .{idx_slice.len});
            for (idx_slice) |vid| {
                try w.print(" {d}", .{vid});
            }
            try w.writeByte('\n');
        }
        try w.print("CELL_TYPES {d}\n", .{ncells});
        for (mesh.cell_types.items) |ct| {
            const raw_id: u8 = if (ct == .unknown) 1 else @intFromEnum(ct);
            try w.print("{d}\n", .{raw_id});
        }
    }

    if (mesh.has_scalar and npts > 0) {
        try w.print("POINT_DATA {d}\n", .{npts});
        try w.writeAll("SCALARS scalar float 1\n");
        try w.writeAll("LOOKUP_TABLE default\n");
        for (mesh.scalars()) |s| {
            try w.print("{d}\n", .{s});
        }
    }
}

/// Raw VTK cell type id written for `ct`; `unknown` falls back to `VTK_VERTEX` (1).
pub fn vtkCellTypeId(ct: soa.CellType) u8 {
    return if (ct == .unknown) 1 else @intFromEnum(ct);
}

/// Writes the same data as `writeVtkAscii` (points, cells, cell types, and the active
/// point scalar as `scalar`) as a VTK XML `UnstructuredGrid` with `format="ascii"` arrays.
pub fn writeVtuAscii(w: *std.Io.Writer, mesh: *const soa.SoaMesh) !void {
    const npts = mesh.vertexCount();
    const ncells = mesh.cellCount();
    const write_scalar = mesh.has_scalar and npts > 0;

    try w.writeAll("<?xml version=\"1.0\"?>\n");
    try w.writeAll("<VTKFile type=\"UnstructuredGrid\" version=\"1.0\" byte_order=\"LittleEndian\" header_type=\"UInt64\">\n");
    try w.writeAll("  <UnstructuredGrid>\n");
    try w.print("    <Piece NumberOfPoints=\"{d}\" NumberOfCells=\"{d}\">\n", .{ npts, ncells });

    if (write_scalar) {
        try w.writeAll("      <PointData Scalars=\"scalar\">\n");
        try w.writeAll("        <DataArray type=\"Float32\" Name=\"scalar\" NumberOfComponents=\"1\" format=\"ascii\">\n");
        for (mesh.scalars()) |v| try w.print("{d}\n", .{v});
        try w.writeAll("        </DataArray>\n");
        try w.writeAll("      </PointData>\n");
    }

    try w.writeAll("      <Points>\n");
    try w.writeAll("        <DataArray type=\"Float32\" Name=\"Points\" NumberOfComponents=\"3\" format=\"ascii\">\n");
    const xs = mesh.xs();
    const ys = mesh.ys();
    const zs = mesh.zs();
    for (0..npts) |i| try w.print("{d} {d} {d}\n", .{ xs[i], ys[i], zs[i] });
    try w.writeAll("        </DataArray>\n");
    try w.writeAll("      </Points>\n");

    try w.writeAll("      <Cells>\n");
    try w.writeAll("        <DataArray type=\"Int64\" Name=\"connectivity\" format=\"ascii\">\n");
    for (0..ncells) |ci| {
        for (mesh.cellIndices(ci), 0..) |vid, k| {
            if (k != 0) try w.writeByte(' ');
            try w.print("{d}", .{vid});
        }
        try w.writeByte('\n');
    }
    try w.writeAll("        </DataArray>\n");
    try w.writeAll("        <DataArray type=\"Int64\" Name=\"offsets\" format=\"ascii\">\n");
    for (mesh.cell_offsets.items) |off| try w.print("{d}\n", .{off});
    try w.writeAll("        </DataArray>\n");
    try w.writeAll("        <DataArray type=\"UInt8\" Name=\"types\" format=\"ascii\">\n");
    for (mesh.cell_types.items) |ct| try w.print("{d}\n", .{vtkCellTypeId(ct)});
    try w.writeAll("        </DataArray>\n");
    try w.writeAll("      </Cells>\n");

    try w.writeAll("    </Piece>\n");
    try w.writeAll("  </UnstructuredGrid>\n");
    try w.writeAll("</VTKFile>\n");
}
