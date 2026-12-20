//! Dataset labels, scalar fields, topology summaries, and bounds for the MCP tools and the CLI (moved from `src/mcp/tool_options.zig` in refactor step R5g).
const MappedFile = @import("io").mmap_file.MappedFile;
const dataset_sequence = @import("mesh").dataset_sequence;
const plane_slice = @import("mesh").plane_slice;
const soa = @import("data").soa_mesh;
const std = @import("std");
const vtk_legacy = @import("parse").vtk_legacy;
const vtu_xml = @import("parse").vtu_xml;

/// `dataset_format` name (data-model.md `MeshFormat`) of a Legacy VTK `DATASET` type.
pub fn legacyDatasetLabel(dataset: vtk_legacy.DatasetType) []const u8 {
    return switch (dataset) {
        .polydata => "vtk_polydata",
        .unstructured_grid => "vtk_unstructured_grid",
        .structured_points => "vtk_structured_points",
        .structured_grid => "vtk_structured_grid",
        .rectilinear_grid => "vtk_rectilinear_grid",
    };
}

/// `dataset_format` name of a VTK XML dataset kind.
pub fn xmlDatasetLabel(kind: vtu_xml.DatasetKind) []const u8 {
    return switch (kind) {
        .unstructured_grid => "vtu_xml",
        .poly_data => "vtp_xml",
        .image_data => "vti_xml",
        .structured_grid => "vts_xml",
        .rectilinear_grid => "vtr_xml",
    };
}

/// Reads the `DATASET <type>` line of a Legacy VTK header (first 16 lines).
/// Returns `"vtk_legacy"` when the type cannot be found.
pub fn sniffLegacyDatasetLabel(data: []const u8) []const u8 {
    const names = [_]struct { []const u8, vtk_legacy.DatasetType }{
        .{ "POLYDATA", .polydata },
        .{ "UNSTRUCTURED_GRID", .unstructured_grid },
        .{ "STRUCTURED_POINTS", .structured_points },
        .{ "STRUCTURED_GRID", .structured_grid },
        .{ "RECTILINEAR_GRID", .rectilinear_grid },
    };
    var line_it = std.mem.tokenizeAny(u8, data[0..@min(data.len, 4096)], "\r\n");
    var line_no: usize = 0;
    while (line_it.next()) |raw| : (line_no += 1) {
        if (line_no >= 16) break;
        const line = std.mem.trim(u8, raw, " \t");
        const keyword = "DATASET";
        if (line.len <= keyword.len or !std.ascii.eqlIgnoreCase(line[0..keyword.len], keyword)) continue;
        const name = std.mem.trim(u8, line[keyword.len..], " \t");
        for (names) |entry| {
            if (std.ascii.eqlIgnoreCase(name, entry[0])) return legacyDatasetLabel(entry[1]);
        }
        return "vtk_legacy";
    }
    return "vtk_legacy";
}

/// Returns the `dataset_format` of step `idx` (`"csv"`, `"vtu_xml"` ... `"vtr_xml"`,
/// `"vtk_polydata"` ...). Legacy files are identified from their header, which is read
/// (or extracted from the ZIP) once more; on failure `"vtk_legacy"` is returned.
pub fn stepDatasetFormat(
    io: std.Io,
    gpa: std.mem.Allocator,
    seq: *const dataset_sequence.DatasetSequence,
    idx: u32,
) []const u8 {
    const meta = seq.stepMeta(idx) catch return "unknown";
    switch (meta.format) {
        .csv => return "csv",
        .vtu_xml => return if (meta.xml_kind) |kind| xmlDatasetLabel(kind) else "vtu_xml",
        .vtk_legacy => {},
    }
    switch (seq.sources[idx]) {
        .disk_path => |disk_path| {
            var mf = MappedFile.open(io, disk_path) catch return "vtk_legacy";
            defer mf.close();
            return sniffLegacyDatasetLabel(mf.data);
        },
        .zip_entry => |ze| {
            const b = seq.backing orelse return "vtk_legacy";
            const arc = &(b.zip_archive orelse return "vtk_legacy");
            const raw = arc.extractEntryAlloc(gpa, ze, .{}) catch return "vtk_legacy";
            defer gpa.free(raw);
            return sniffLegacyDatasetLabel(raw);
        },
        .tar_entry => |te| {
            const b = seq.backing orelse return "vtk_legacy";
            const arc = &(b.tar_archive orelse return "vtk_legacy");
            return sniffLegacyDatasetLabel(arc.entryBytes(te));
        },
        .owned_bytes => |raw| return sniffLegacyDatasetLabel(raw),
    }
}

/// Writes `[{ "id": "point:temp", "name", "domain", "min", "max" }, ...]`.
pub fn writeScalarFieldsJson(jw: *std.json.Stringify, mesh: *const soa.SoaMesh) !void {
    var buf: [soa.ScalarFieldCatalog.max_name_len + 16]u8 = undefined;
    try jw.beginArray();
    for (mesh.scalar_fields.fields.items) |field| {
        try jw.beginObject();
        try jw.objectField("id");
        try jw.write(dataset_sequence.formatScalarId(&buf, field) catch field.name);
        try jw.objectField("name");
        try jw.write(field.name);
        try jw.objectField("domain");
        try jw.write(@tagName(field.domain));
        try jw.objectField("min");
        try jw.write(finiteF32(field.range.min));
        try jw.objectField("max");
        try jw.write(finiteF32(field.range.max));
        try jw.endObject();
    }
    try jw.endArray();
}

/// Writes `{ "active": name, "kind": kind, "available": [names] }`.
pub fn writeTimeVariableJson(jw: *std.json.Stringify, seq: *const dataset_sequence.DatasetSequence) !void {
    const axis = seq.timeAxis();
    try jw.beginObject();
    try jw.objectField("active");
    try jw.write(axis.name);
    try jw.objectField("kind");
    try jw.write(axis.kind.label());
    try jw.objectField("available");
    try jw.beginArray();
    if (axis.available_sources.len == 0) {
        try jw.write(dataset_sequence.sequence_index_name);
    } else {
        for (axis.available_sources) |src| try jw.write(src.name);
    }
    try jw.endArray();
    try jw.endObject();
}

/// Primitive counts as drawn by the renderer: triangles from `extractRenderTriangles`,
/// explicit `line` / `poly_line` segments, and vertices (drawn in `points` mode).
pub const TopologySummary = struct {
    triangles: usize,
    lines: usize,
    points: usize,
};

pub fn computeTopologySummary(gpa: std.mem.Allocator, mesh: *const soa.SoaMesh) !TopologySummary {
    const tris = try mesh.extractRenderTriangles(gpa);
    defer gpa.free(tris);
    const lines = try mesh.extractRenderLines(gpa, .explicit_lines_only);
    defer gpa.free(lines);
    return .{ .triangles = tris.len / 3, .lines = lines.len / 2, .points = mesh.vertexCount() };
}

pub fn writeTopologyJson(jw: *std.json.Stringify, topo: TopologySummary) !void {
    try jw.beginObject();
    try jw.objectField("triangles");
    try jw.write(topo.triangles);
    try jw.objectField("lines");
    try jw.write(topo.lines);
    try jw.objectField("points");
    try jw.write(topo.points);
    try jw.endObject();
}

/// What `RepresentationMode.auto` draws for this topology (same order as the renderer).
pub fn recommendedRepresentation(topo: TopologySummary) []const u8 {
    if (topo.triangles > 0) return "surface";
    if (topo.lines > 0) return "wireframe";
    return "points";
}

pub fn sliceWorldPosition(bbox: soa.BoundingBox, axis: plane_slice.Axis, normalized_pos: f32) f32 {
    if (!bbox.isValid()) return 0.0;
    const t = std.math.clamp(normalized_pos, 0.0, 1.0);
    const idx: usize = switch (axis) {
        .x => 0,
        .y => 1,
        .z => 2,
    };
    const lo = finiteF32(bbox.min[idx]);
    const hi = finiteF32(bbox.max[idx]);
    return lo + t * (hi - lo);
}

pub fn computeCentroid(mesh: *const soa.SoaMesh) [3]f32 {
    const xs = mesh.xs();
    const ys = mesh.ys();
    const zs = mesh.zs();
    if (xs.len == 0) return .{ 0.0, 0.0, 0.0 };

    var sx: f64 = 0.0;
    var sy: f64 = 0.0;
    var sz: f64 = 0.0;
    var count: usize = 0;

    for (xs, ys, zs) |x, y, z| {
        if (std.math.isFinite(x) and std.math.isFinite(y) and std.math.isFinite(z)) {
            sx += x;
            sy += y;
            sz += z;
            count += 1;
        }
    }
    if (count == 0) return .{ 0.0, 0.0, 0.0 };
    const inv = 1.0 / @as(f64, @floatFromInt(count));
    return .{
        finiteF32(@floatCast(sx * inv)),
        finiteF32(@floatCast(sy * inv)),
        finiteF32(@floatCast(sz * inv)),
    };
}

pub fn finiteF32(v: f32) f32 {
    return if (std.math.isFinite(v)) v else 0.0;
}

pub fn finiteF64(v: f64) f64 {
    return if (std.math.isFinite(v)) v else 0.0;
}

/// Writes a timestamp as unrounded text (`Float32`-sourced values use `f32` precision);
/// non-finite values print as `nan`, `inf`, or `-inf` (`018` FR-003).
pub fn writeTimeText(w: *std.Io.Writer, v: f64, is_f32: bool) !void {
    if (std.math.isNan(v)) return w.writeAll("nan");
    if (std.math.isInf(v)) return w.writeAll(if (v < 0) "-inf" else "inf");
    if (is_f32) {
        const v32: f32 = @floatCast(v);
        return w.print("{d}", .{v32});
    }
    return w.print("{d}", .{v});
}

/// Writes a timestamp as JSON (`018` FR-003): finite values as unrounded JSON numbers
/// (`Float32`-sourced values use `f32` precision); non-finite values as `"nan"`, `"inf"`, `"-inf"`.
pub fn writeJsonTimeRaw(w: *std.Io.Writer, v: f64, is_f32: bool) !void {
    if (std.math.isNan(v)) return w.writeAll("\"nan\"");
    if (std.math.isInf(v)) return w.writeAll(if (v < 0) "\"-inf\"" else "\"inf\"");
    if (is_f32) {
        const v32: f32 = @floatCast(v);
        return w.print("{d}", .{v32});
    }
    return w.print("{d}", .{v});
}

/// Writes a timestamp into a `std.json.Stringify` stream (`018` FR-003).
pub fn writeJsonTime(jw: *std.json.Stringify, v: f64, is_f32: bool) !void {
    if (std.math.isNan(v)) return jw.write("nan");
    if (std.math.isInf(v)) return jw.write(if (v < 0) "-inf" else "inf");
    if (is_f32) {
        const v32: f32 = @floatCast(v);
        var buf: [32]u8 = undefined;
        const txt = std.fmt.bufPrint(&buf, "{d}", .{v32}) catch return jw.write(v);
        try jw.beginWriteRaw();
        try jw.writer.writeAll(txt);
        jw.endWriteRaw();
        return;
    }
    return jw.write(v);
}

pub fn sanitizeBoundingBox(bbox: soa.BoundingBox) soa.BoundingBox {
    if (!bbox.isValid()) {
        return .{ .min = .{ 0.0, 0.0, 0.0 }, .max = .{ 0.0, 0.0, 0.0 } };
    }
    return .{
        .min = .{ finiteF32(bbox.min[0]), finiteF32(bbox.min[1]), finiteF32(bbox.min[2]) },
        .max = .{ finiteF32(bbox.max[0]), finiteF32(bbox.max[1]), finiteF32(bbox.max[2]) },
    };
}

// ---------------------------------------------------------------------------
// Unit & Fuzz Tests
// ---------------------------------------------------------------------------
