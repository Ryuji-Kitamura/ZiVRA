//! Pure-Zig parser for VTK XML dataset files: `UnstructuredGrid` (`.vtu`), `PolyData` (`.vtp`),
//! `ImageData` (`.vti`), `StructuredGrid` (`.vts`), and `RectilinearGrid` (`.vtr`).
//!
//! Supports `ascii`, `binary` (inline Base64), and `appended` (`<AppendedData encoding="base64">`
//! or `encoding="raw"`) formats, `LittleEndian` and `BigEndian` byte orders, `UInt32` and `UInt64`
//! binary headers, uncompressed blocks, `vtkZLibDataCompressor`, and `vtkLZ4DataCompressor`.
//! Every `PointData` / `CellData` array is registered in `SoaMesh.scalar_fields`
//! (multi-component arrays as `<name>_mag`), and `FieldData` `TimeValue` / `TIME` is returned
//! by `parseVtkXml`.

const std = @import("std");
const soa = @import("data").soa_mesh;
const flate = std.compress.flate;

pub const max_elements: usize = 64 * 1024 * 1024;
pub const max_decompressed_bytes: usize = 128 * 1024 * 1024;
const max_xml_depth: usize = 64;

pub const ParseError = error{
    InvalidXml,
    UnsupportedFileType,
    UnsupportedFormat,
    UnsupportedCompressor,
    UnsupportedDataType,
    InvalidBase64,
    DecompressionFailed,
    DecompressedTooLarge,
    InvalidDataLength,
    InvalidCellOffset,
    InvalidCellIndex,
    TruncatedData,
    OutOfMemory,
};

// ---------------------------------------------------------------------------
// Pure-Zig LZ4 Block Codec
// ---------------------------------------------------------------------------

const lz4_min_match: usize = 4;
const lz4_last_literals: usize = 5;
const lz4_mf_limit: usize = 12;
const lz4_max_distance: usize = 65535;
const lz4_hash_log = 12;
const lz4_hash_size: usize = 1 << lz4_hash_log;
const lz4_sentinel: u32 = std.math.maxInt(u32);

/// Decompresses a single raw LZ4 block from `src` into `dst`.
///
/// Strictly validates every literal length, input slice bound, match offset,
/// match length, and destination bound so malformed or fuzzed inputs never
/// underflow, read out of bounds, or write out of bounds.
pub fn decompressLz4Block(
    src: []const u8,
    dst: []u8,
) error{ DecompressionFailed, DecompressedTooLarge }!usize {
    if (src.len == 0) return error.DecompressionFailed;

    var in_pos: usize = 0;
    var out_pos: usize = 0;

    while (in_pos < src.len) {
        const token = src[in_pos];
        in_pos += 1;

        var lit_len: usize = token >> 4;
        if (lit_len == 15) {
            while (true) {
                if (in_pos >= src.len) return error.DecompressionFailed;
                const add = src[in_pos];
                in_pos += 1;
                lit_len = std.math.add(usize, lit_len, add) catch return error.DecompressionFailed;
                if (add != 255) break;
            }
        }

        if (lit_len > src.len - in_pos) return error.DecompressionFailed;
        if (lit_len > dst.len - out_pos) return error.DecompressedTooLarge;

        if (lit_len > 0) {
            @memcpy(dst[out_pos..][0..lit_len], src[in_pos..][0..lit_len]);
            in_pos += lit_len;
            out_pos += lit_len;
        }

        // Standard LZ4 block ends right after the final literal run.
        if (in_pos == src.len) break;

        if (src.len - in_pos < 2) return error.DecompressionFailed;
        const offset: usize = std.mem.readInt(u16, src[in_pos..][0..2], .little);
        in_pos += 2;

        if (offset == 0 or offset > out_pos) return error.DecompressionFailed;

        var match_len: usize = @as(usize, token & 0x0f) + lz4_min_match;
        if ((token & 0x0f) == 15) {
            while (true) {
                if (in_pos >= src.len) return error.DecompressionFailed;
                const add = src[in_pos];
                in_pos += 1;
                match_len = std.math.add(usize, match_len, add) catch return error.DecompressionFailed;
                if (add != 255) break;
            }
        }

        if (match_len > dst.len - out_pos) return error.DecompressedTooLarge;

        var match_src = out_pos - offset;
        if (offset >= match_len) {
            @memcpy(dst[out_pos..][0..match_len], dst[match_src..][0..match_len]);
            out_pos += match_len;
        } else {
            // Overlapping match copy (e.g. RLE when offset == 1).
            for (0..match_len) |_| {
                dst[out_pos] = dst[match_src];
                out_pos += 1;
                match_src += 1;
            }
        }
    }

    return out_pos;
}

/// Compresses `src` into a standard LZ4 block owned by `gpa`.
pub fn compressLz4Block(gpa: std.mem.Allocator, src: []const u8) error{OutOfMemory}![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);

    if (src.len == 0) {
        try out.append(gpa, 0x00);
        return try out.toOwnedSlice(gpa);
    }

    if (src.len < lz4_mf_limit) {
        try emitLz4Literals(&out, gpa, src);
        return try out.toOwnedSlice(gpa);
    }

    var hash_table: [lz4_hash_size]u32 = @splat(lz4_sentinel);
    const limit = src.len - lz4_mf_limit;
    const match_limit = src.len - lz4_last_literals;

    var anchor: usize = 0;
    var pos: usize = 0;

    // Seed initial position at 0 and start searching from 1.
    hash_table[lz4Hash4(src[0..4])] = 0;
    pos = 1;

    while (pos <= limit) {
        const h = lz4Hash4(src[pos..][0..4]);
        const ref_u32 = hash_table[h];
        if (pos <= std.math.maxInt(u32)) {
            hash_table[h] = @intCast(pos);
        }

        if (ref_u32 == lz4_sentinel) {
            pos += 1;
            continue;
        }

        const ref: usize = ref_u32;
        if (pos <= ref or pos - ref > lz4_max_distance) {
            pos += 1;
            continue;
        }
        if (!std.mem.eql(u8, src[ref..][0..4], src[pos..][0..4])) {
            pos += 1;
            continue;
        }

        var match_len: usize = lz4_min_match;
        while (pos + match_len < match_limit and src[ref + match_len] == src[pos + match_len]) {
            match_len += 1;
        }

        const lit_len = pos - anchor;
        const match_extra = match_len - lz4_min_match;
        const token_lit: u8 = @intCast(@min(lit_len, 15));
        const token_match: u8 = @intCast(@min(match_extra, 15));
        try out.append(gpa, (token_lit << 4) | token_match);

        if (lit_len >= 15) {
            try emitLz4ExtraLen(&out, gpa, lit_len - 15);
        }
        if (lit_len > 0) {
            try out.appendSlice(gpa, src[anchor..pos]);
        }

        var off_buf: [2]u8 = undefined;
        std.mem.writeInt(u16, &off_buf, @intCast(pos - ref), .little);
        try out.appendSlice(gpa, &off_buf);

        if (match_extra >= 15) {
            try emitLz4ExtraLen(&out, gpa, match_extra - 15);
        }

        pos += match_len;
        anchor = pos;

        if (pos <= limit and pos >= 2 and pos - 2 <= std.math.maxInt(u32)) {
            hash_table[lz4Hash4(src[pos - 2 ..][0..4])] = @intCast(pos - 2);
        }
    }

    // Final sequence contains only trailing literals.
    try emitLz4Literals(&out, gpa, src[anchor..]);
    return try out.toOwnedSlice(gpa);
}

fn lz4Hash4(bytes: *const [4]u8) usize {
    const val = std.mem.readInt(u32, bytes, .little);
    return @intCast((val *% 2654435761) >> (32 - lz4_hash_log));
}

fn emitLz4ExtraLen(out: *std.ArrayList(u8), gpa: std.mem.Allocator, extra: usize) error{OutOfMemory}!void {
    var rem = extra;
    while (rem >= 255) {
        try out.append(gpa, 255);
        rem -= 255;
    }
    try out.append(gpa, @intCast(rem));
}

fn emitLz4Literals(out: *std.ArrayList(u8), gpa: std.mem.Allocator, lits: []const u8) error{OutOfMemory}!void {
    const token_lit: u8 = @intCast(@min(lits.len, 15));
    try out.append(gpa, token_lit << 4);
    if (lits.len >= 15) {
        try emitLz4ExtraLen(out, gpa, lits.len - 15);
    }
    if (lits.len > 0) {
        try out.appendSlice(gpa, lits);
    }
}

// ---------------------------------------------------------------------------
// VTU Metadata & XML Scanner
// ---------------------------------------------------------------------------

const DataType = enum {
    float32,
    float64,
    int32,
    int64,
    uint32,
    uint64,
    uint8,
    int8,
    uint16,
    int16,

    fn fromStr(s: []const u8) ParseError!DataType {
        if (std.mem.eql(u8, s, "Float32")) return .float32;
        if (std.mem.eql(u8, s, "Float64")) return .float64;
        if (std.mem.eql(u8, s, "Int32")) return .int32;
        if (std.mem.eql(u8, s, "Int64")) return .int64;
        if (std.mem.eql(u8, s, "UInt32")) return .uint32;
        if (std.mem.eql(u8, s, "UInt64")) return .uint64;
        if (std.mem.eql(u8, s, "UInt8")) return .uint8;
        if (std.mem.eql(u8, s, "Int8")) return .int8;
        if (std.mem.eql(u8, s, "UInt16")) return .uint16;
        if (std.mem.eql(u8, s, "Int16")) return .int16;
        return error.UnsupportedDataType;
    }

    fn byteSize(self: DataType) usize {
        return switch (self) {
            .uint8, .int8 => 1,
            .uint16, .int16 => 2,
            .float32, .int32, .uint32 => 4,
            .float64, .int64, .uint64 => 8,
        };
    }
};

const ArrayFormat = enum {
    ascii,
    binary,
    appended,

    fn fromStr(s: []const u8) ParseError!ArrayFormat {
        if (std.mem.eql(u8, s, "ascii")) return .ascii;
        if (std.mem.eql(u8, s, "binary")) return .binary;
        if (std.mem.eql(u8, s, "appended")) return .appended;
        return error.UnsupportedFormat;
    }
};

const Compressor = enum {
    none,
    zlib,
    lz4,

    fn fromStr(s: []const u8) ParseError!Compressor {
        if (s.len == 0) return .none;
        if (std.mem.eql(u8, s, "vtkZLibDataCompressor")) return .zlib;
        if (std.mem.eql(u8, s, "vtkLZ4DataCompressor")) return .lz4;
        return error.UnsupportedCompressor;
    }
};

const HeaderType = enum {
    uint32,
    uint64,

    fn fromStr(s: []const u8) ParseError!HeaderType {
        if (std.mem.eql(u8, s, "UInt32")) return .uint32;
        if (std.mem.eql(u8, s, "UInt64")) return .uint64;
        return error.UnsupportedFormat;
    }

    fn byteSize(self: HeaderType) usize {
        return switch (self) {
            .uint32 => 4,
            .uint64 => 8,
        };
    }
};

/// VTK XML dataset type (`<VTKFile type="...">`).
pub const DatasetKind = enum {
    /// `.vtu` `UnstructuredGrid`.
    unstructured_grid,
    /// `.vtp` `PolyData` (`Verts` / `Lines` / `Strips` / `Polys`).
    poly_data,
    /// `.vti` `ImageData` (`WholeExtent` / `Origin` / `Spacing`).
    image_data,
    /// `.vts` `StructuredGrid` (`Extent` + explicit `Points`).
    structured_grid,
    /// `.vtr` `RectilinearGrid` (`Extent` + `Coordinates`).
    rectilinear_grid,

    /// Every kind, in declaration order.
    pub const all = [_]DatasetKind{
        .unstructured_grid,
        .poly_data,
        .image_data,
        .structured_grid,
        .rectilinear_grid,
    };

    /// Returns the XML element name (`VTKFile` `type` attribute value).
    pub fn xmlTypeName(self: DatasetKind) []const u8 {
        return switch (self) {
            .unstructured_grid => "UnstructuredGrid",
            .poly_data => "PolyData",
            .image_data => "ImageData",
            .structured_grid => "StructuredGrid",
            .rectilinear_grid => "RectilinearGrid",
        };
    }

    /// Returns the conventional file extension including the leading dot.
    pub fn extension(self: DatasetKind) []const u8 {
        return switch (self) {
            .unstructured_grid => ".vtu",
            .poly_data => ".vtp",
            .image_data => ".vti",
            .structured_grid => ".vts",
            .rectilinear_grid => ".vtr",
        };
    }

    /// Maps a `VTKFile` `type` attribute value to a kind, or `null` if unsupported.
    pub fn fromXmlTypeName(name: []const u8) ?DatasetKind {
        for (all) |kind| {
            if (std.mem.eql(u8, name, kind.xmlTypeName())) return kind;
        }
        return null;
    }

    /// Maps a file path's extension (`.vtu`, `.vtp`, `.vti`, `.vts`, `.vtr`; case-insensitive)
    /// to a kind, or `null` if it is not a supported VTK XML dataset extension.
    pub fn fromExtension(path: []const u8) ?DatasetKind {
        for (all) |kind| {
            const ext = kind.extension();
            if (path.len >= ext.len and std.ascii.eqlIgnoreCase(path[path.len - ext.len ..], ext)) {
                return kind;
            }
        }
        return null;
    }
};

/// Result of `parseVtkXml`.
pub const VtkXmlResult = struct {
    mesh: soa.SoaMesh,
    kind: DatasetKind,
    /// First tuple of the `FieldData` array named `TimeValue` or `TIME` (case-insensitive),
    /// or `null` when the file carries no such array.
    time_value: ?f64 = null,
    /// True when that array is a binary or appended `Float32` (`013` FR-025):
    /// `time_value` is the widened f32, so show it as the f32 it was (0.1, not
    /// 0.10000000149011612). Ascii arrays are read as f64 from the text.
    time_float32: bool = false,

    /// Releases the mesh.
    pub fn deinit(self: *VtkXmlResult, gpa: std.mem.Allocator) void {
        self.mesh.deinit(gpa);
    }
};

/// Maximum number of `PointData` (and, separately, `CellData`) arrays kept per file.
/// Further arrays are ignored.
pub const max_attribute_arrays: usize = 64;

const DataArrayDesc = struct {
    data_type: DataType,
    format: ArrayFormat,
    num_components: ?usize = null,
    offset: ?usize = null,
    inline_content: []const u8 = "",
    name: []const u8 = "",
};

const OpenTag = struct {
    name: []const u8,
    attrs_raw: []const u8,
    self_closing: bool,
};

const Attr = struct {
    name: []const u8,
    value: []const u8,
};

const AttrIter = struct {
    buf: []const u8,
    pos: usize = 0,

    fn next(self: *AttrIter) ParseError!?Attr {
        self.skipWs();
        if (self.pos >= self.buf.len) return null;

        const name_start = self.pos;
        while (self.pos < self.buf.len and !isXmlWs(self.buf[self.pos]) and self.buf[self.pos] != '=') {
            const c = self.buf[self.pos];
            if (c == '<' or c == '>' or c == '"' or c == '\'' or c == '/') return error.InvalidXml;
            self.pos += 1;
        }
        const name = self.buf[name_start..self.pos];
        if (name.len == 0) return error.InvalidXml;

        self.skipWs();
        if (self.pos >= self.buf.len or self.buf[self.pos] != '=') return error.InvalidXml;
        self.pos += 1;

        self.skipWs();
        if (self.pos >= self.buf.len) return error.InvalidXml;
        const quote = self.buf[self.pos];
        if (quote != '"' and quote != '\'') return error.InvalidXml;
        self.pos += 1;

        const val_start = self.pos;
        const close_idx = std.mem.indexOfScalarPos(u8, self.buf, self.pos, quote) orelse
            return error.InvalidXml;
        const value = self.buf[val_start..close_idx];
        self.pos = close_idx + 1;

        // Require whitespace or end after closing quote.
        if (self.pos < self.buf.len and !isXmlWs(self.buf[self.pos])) return error.InvalidXml;

        return .{ .name = name, .value = value };
    }

    fn skipWs(self: *AttrIter) void {
        while (self.pos < self.buf.len and isXmlWs(self.buf[self.pos])) {
            self.pos += 1;
        }
    }
};

const XmlScanner = struct {
    data: []const u8,
    pos: usize = 0,

    fn skipWs(self: *XmlScanner) void {
        while (self.pos < self.data.len and isXmlWs(self.data[self.pos])) {
            self.pos += 1;
        }
    }

    fn skipMisc(self: *XmlScanner) ParseError!void {
        while (true) {
            self.skipWs();
            if (self.pos >= self.data.len) return;
            if (std.mem.startsWith(u8, self.data[self.pos..], "<?")) {
                const end = std.mem.indexOfPos(u8, self.data, self.pos + 2, "?>") orelse
                    return error.InvalidXml;
                self.pos = end + 2;
            } else if (std.mem.startsWith(u8, self.data[self.pos..], "<!--")) {
                const end = std.mem.indexOfPos(u8, self.data, self.pos + 4, "-->") orelse
                    return error.InvalidXml;
                self.pos = end + 3;
            } else if (std.mem.startsWith(u8, self.data[self.pos..], "<!")) {
                const end = std.mem.indexOfScalarPos(u8, self.data, self.pos + 2, '>') orelse
                    return error.InvalidXml;
                self.pos = end + 1;
            } else {
                return;
            }
        }
    }

    fn skipToNextTag(self: *XmlScanner) ParseError!void {
        while (true) {
            const lt = std.mem.indexOfScalarPos(u8, self.data, self.pos, '<') orelse
                return error.InvalidXml;
            self.pos = lt;
            if (std.mem.startsWith(u8, self.data[self.pos..], "<!--")) {
                const end = std.mem.indexOfPos(u8, self.data, self.pos + 4, "-->") orelse
                    return error.InvalidXml;
                self.pos = end + 3;
            } else if (std.mem.startsWith(u8, self.data[self.pos..], "<?")) {
                const end = std.mem.indexOfPos(u8, self.data, self.pos + 2, "?>") orelse
                    return error.InvalidXml;
                self.pos = end + 2;
            } else {
                return;
            }
        }
    }
    fn nextCloseTagIfAny(self: *XmlScanner) ParseError!?[]const u8 {
        try self.skipMisc();
        if (self.pos >= self.data.len) return null;
        if (!std.mem.startsWith(u8, self.data[self.pos..], "</")) return null;
        return try self.parseCloseTag();
    }

    fn parseCloseTag(self: *XmlScanner) ParseError![]const u8 {
        if (!std.mem.startsWith(u8, self.data[self.pos..], "</")) return error.InvalidXml;
        self.pos += 2;
        const name_start = self.pos;
        while (self.pos < self.data.len and isNameChar(self.data[self.pos])) {
            self.pos += 1;
        }
        const name = self.data[name_start..self.pos];
        if (name.len == 0) return error.InvalidXml;
        self.skipWs();
        if (self.pos >= self.data.len or self.data[self.pos] != '>') return error.InvalidXml;
        self.pos += 1;
        return name;
    }

    fn parseOpenTag(self: *XmlScanner) ParseError!OpenTag {
        if (self.pos >= self.data.len or self.data[self.pos] != '<') return error.InvalidXml;
        self.pos += 1;
        if (self.pos < self.data.len and (self.data[self.pos] == '/' or self.data[self.pos] == '?' or self.data[self.pos] == '!')) {
            return error.InvalidXml;
        }

        const name_start = self.pos;
        while (self.pos < self.data.len and isNameChar(self.data[self.pos])) {
            self.pos += 1;
        }
        const name = self.data[name_start..self.pos];
        if (name.len == 0) return error.InvalidXml;

        const attrs_start = self.pos;
        while (self.pos < self.data.len) {
            const c = self.data[self.pos];
            if (c == '"' or c == '\'') {
                const close_q = std.mem.indexOfScalarPos(u8, self.data, self.pos + 1, c) orelse
                    return error.InvalidXml;
                self.pos = close_q + 1;
            } else if (c == '/' and self.pos + 1 < self.data.len and self.data[self.pos + 1] == '>') {
                const attrs_end = self.pos;
                self.pos += 2;
                return .{
                    .name = name,
                    .attrs_raw = self.data[attrs_start..attrs_end],
                    .self_closing = true,
                };
            } else if (c == '>') {
                const attrs_end = self.pos;
                self.pos += 1;
                return .{
                    .name = name,
                    .attrs_raw = self.data[attrs_start..attrs_end],
                    .self_closing = false,
                };
            } else if (c == '<') {
                return error.InvalidXml;
            } else {
                self.pos += 1;
            }
        }
        return error.InvalidXml;
    }

    fn readLeafContent(self: *XmlScanner, expected_tag: []const u8) ParseError![]const u8 {
        const content_start = self.pos;
        const lt_pos = std.mem.indexOfScalarPos(u8, self.data, self.pos, '<') orelse
            return error.InvalidXml;
        self.pos = lt_pos;
        const close_name = try self.parseCloseTag();
        if (!std.mem.eql(u8, close_name, expected_tag)) return error.InvalidXml;
        return self.data[content_start..lt_pos];
    }
};

fn isXmlWs(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\r' or c == '\n';
}

fn isNameChar(c: u8) bool {
    return !isXmlWs(c) and c != '>' and c != '/' and c != '<' and c != '=' and c != '"' and c != '\'';
}

const PolySection = struct {
    count: usize = 0,
    connectivity: ?DataArrayDesc = null,
    offsets: ?DataArrayDesc = null,
};

/// Index into `VtuDocument.poly`. Declaration order is the VTK `PolyData` cell id order
/// (`Verts`, `Lines`, `Polys`, `Strips`), independent of the element order in the file.
const PolyKind = enum(u2) { verts, lines, polys, strips };

const Section = enum {
    none,
    points,
    cells,
    point_data,
    cell_data,
    field_data,
    coordinates,
    verts,
    lines,
    polys,
    strips,
};

const VtuDocument = struct {
    kind: DatasetKind = .unstructured_grid,
    endian: std.builtin.Endian = .little,
    header_type: HeaderType = .uint32,
    compressor: Compressor = .none,
    num_points: usize = 0,
    num_cells: usize = 0,
    has_piece: bool = false,
    points: ?DataArrayDesc = null,
    connectivity: ?DataArrayDesc = null,
    offsets: ?DataArrayDesc = null,
    types: ?DataArrayDesc = null,
    scalar: ?DataArrayDesc = null,
    point_data_scalars_name: ?[]const u8 = null,
    scalar_matched_preferred: bool = false,
    appended_data: ?[]const u8 = null,
    /// True when `appended_data` holds raw bytes (`encoding="raw"`) instead of Base64 text.
    appended_raw: bool = false,
    /// Maximum worker threads for parallel compressed block decompression (`016`).
    max_threads: u32 = 1,
    /// `WholeExtent` of `ImageData` / `StructuredGrid` / `RectilinearGrid`.
    whole_extent: ?[6]i64 = null,
    /// Point counts per axis of the first piece's `Extent` (structured kinds only).
    dims: [3]u32 = .{ 0, 0, 0 },
    /// Lower `Extent` index per axis of the first piece (structured kinds only).
    extent_lo: [3]i64 = .{ 0, 0, 0 },
    origin: [3]f64 = .{ 0, 0, 0 },
    spacing: [3]f64 = .{ 1, 1, 1 },
    poly: [4]PolySection = .{ .{}, .{}, .{}, .{} },
    coords: [3]?DataArrayDesc = .{ null, null, null },
    coords_len: usize = 0,
    point_arrays: [max_attribute_arrays]DataArrayDesc = undefined,
    point_arrays_len: usize = 0,
    cell_arrays: [max_attribute_arrays]DataArrayDesc = undefined,
    cell_arrays_len: usize = 0,
    time_value: ?DataArrayDesc = null,
};

fn parseVtkFileAttrs(attrs_raw: []const u8, doc: *VtuDocument, only_unstructured: bool) ParseError!void {
    var iter = AttrIter{ .buf = attrs_raw };
    var saw_type = false;

    while (try iter.next()) |attr| {
        if (std.mem.eql(u8, attr.name, "type")) {
            saw_type = true;
            const kind = DatasetKind.fromXmlTypeName(attr.value) orelse
                return error.UnsupportedFileType;
            if (only_unstructured and kind != .unstructured_grid) return error.UnsupportedFileType;
            doc.kind = kind;
        } else if (std.mem.eql(u8, attr.name, "byte_order")) {
            if (std.mem.eql(u8, attr.value, "LittleEndian")) {
                doc.endian = .little;
            } else if (std.mem.eql(u8, attr.value, "BigEndian")) {
                doc.endian = .big;
            } else {
                return error.UnsupportedFormat;
            }
        } else if (std.mem.eql(u8, attr.name, "header_type")) {
            doc.header_type = try HeaderType.fromStr(attr.value);
        } else if (std.mem.eql(u8, attr.name, "compressor")) {
            doc.compressor = try Compressor.fromStr(attr.value);
        }
    }

    if (!saw_type) return error.UnsupportedFileType;
}

fn parseCountAttr(value: []const u8) ParseError!usize {
    const v = std.fmt.parseInt(usize, value, 10) catch return error.InvalidXml;
    if (v > max_elements) return error.DecompressedTooLarge;
    return v;
}

fn parseExtent(value: []const u8) ParseError![6]i64 {
    var out: [6]i64 = undefined;
    var tok_it = std.mem.tokenizeAny(u8, value, " \t\r\n");
    for (&out) |*v| {
        const tok = tok_it.next() orelse return error.InvalidXml;
        v.* = std.fmt.parseInt(i64, tok, 10) catch return error.InvalidXml;
    }
    if (tok_it.next() != null) return error.InvalidXml;
    return out;
}

fn parseTriple(value: []const u8) ParseError![3]f64 {
    var out: [3]f64 = undefined;
    var tok_it = std.mem.tokenizeAny(u8, value, " \t\r\n");
    for (&out) |*v| {
        const tok = tok_it.next() orelse return error.InvalidXml;
        v.* = std.fmt.parseFloat(f64, tok) catch return error.InvalidXml;
    }
    if (tok_it.next() != null) return error.InvalidXml;
    return out;
}

/// Converts an `Extent` (`x0 x1 y0 y1 z0 z1`) into per-axis point counts, rejecting inverted
/// extents and totals above `max_elements` before anything is allocated.
fn extentDims(ext: [6]i64) ParseError![3]u32 {
    var dims: [3]u32 = undefined;
    var total: usize = 1;
    for (0..3) |axis| {
        const lo = ext[2 * axis];
        const hi = ext[2 * axis + 1];
        if (hi < lo) return error.InvalidXml;
        // i128 cannot overflow for any pair of i64 bounds.
        const n: i128 = @as(i128, hi) - @as(i128, lo) + 1;
        if (n > max_elements) return error.DecompressedTooLarge;
        dims[axis] = @intCast(n);
        total = std.math.mul(usize, total, dims[axis]) catch return error.DecompressedTooLarge;
        if (total > max_elements) return error.DecompressedTooLarge;
    }
    return dims;
}

fn parseGridAttrs(attrs_raw: []const u8, doc: *VtuDocument) ParseError!void {
    var iter = AttrIter{ .buf = attrs_raw };
    while (try iter.next()) |attr| {
        if (std.mem.eql(u8, attr.name, "WholeExtent")) {
            doc.whole_extent = try parseExtent(attr.value);
        } else if (std.mem.eql(u8, attr.name, "Origin")) {
            doc.origin = try parseTriple(attr.value);
        } else if (std.mem.eql(u8, attr.name, "Spacing")) {
            doc.spacing = try parseTriple(attr.value);
        }
    }
}

fn parsePieceAttrs(attrs_raw: []const u8, doc: *VtuDocument) ParseError!void {
    var iter = AttrIter{ .buf = attrs_raw };
    var saw_points = false;
    var saw_cells = false;
    var extent: ?[6]i64 = null;

    while (try iter.next()) |attr| {
        if (std.mem.eql(u8, attr.name, "NumberOfPoints")) {
            doc.num_points = try parseCountAttr(attr.value);
            saw_points = true;
        } else if (std.mem.eql(u8, attr.name, "NumberOfCells")) {
            doc.num_cells = try parseCountAttr(attr.value);
            saw_cells = true;
        } else if (std.mem.eql(u8, attr.name, "NumberOfVerts")) {
            doc.poly[@intFromEnum(PolyKind.verts)].count = try parseCountAttr(attr.value);
        } else if (std.mem.eql(u8, attr.name, "NumberOfLines")) {
            doc.poly[@intFromEnum(PolyKind.lines)].count = try parseCountAttr(attr.value);
        } else if (std.mem.eql(u8, attr.name, "NumberOfPolys")) {
            doc.poly[@intFromEnum(PolyKind.polys)].count = try parseCountAttr(attr.value);
        } else if (std.mem.eql(u8, attr.name, "NumberOfStrips")) {
            doc.poly[@intFromEnum(PolyKind.strips)].count = try parseCountAttr(attr.value);
        } else if (std.mem.eql(u8, attr.name, "Extent")) {
            extent = try parseExtent(attr.value);
        }
    }

    switch (doc.kind) {
        .unstructured_grid => {
            if (!saw_points or !saw_cells) return error.InvalidXml;
        },
        .poly_data => {
            if (!saw_points) return error.InvalidXml;
            var total: usize = 0;
            for (doc.poly) |sec| {
                total = std.math.add(usize, total, sec.count) catch return error.DecompressedTooLarge;
            }
            if (total > max_elements) return error.DecompressedTooLarge;
            doc.num_cells = total;
        },
        .image_data, .structured_grid, .rectilinear_grid => {
            const ext = extent orelse doc.whole_extent orelse return error.InvalidXml;
            doc.dims = try extentDims(ext);
            doc.extent_lo = .{ ext[0], ext[2], ext[4] };
            var points: usize = 1;
            var cells: usize = 1;
            for (doc.dims) |d| {
                points *= d;
                cells *= @max(d - 1, 1);
            }
            doc.num_points = points;
            doc.num_cells = cells;
        },
    }
    doc.has_piece = true;
}

fn parseDataArrayAttrs(attrs_raw: []const u8) ParseError!DataArrayDesc {
    var iter = AttrIter{ .buf = attrs_raw };
    var dtype: ?DataType = null;
    var fmt: ArrayFormat = .ascii;
    var saw_fmt = false;
    var num_components: ?usize = null;
    var offset: ?usize = null;
    var name: []const u8 = "";

    while (try iter.next()) |attr| {
        if (std.mem.eql(u8, attr.name, "type")) {
            dtype = try DataType.fromStr(attr.value);
        } else if (std.mem.eql(u8, attr.name, "format")) {
            fmt = try ArrayFormat.fromStr(attr.value);
            saw_fmt = true;
        } else if (std.mem.eql(u8, attr.name, "NumberOfComponents")) {
            const n = std.fmt.parseInt(usize, attr.value, 10) catch return error.InvalidXml;
            if (n == 0) return error.InvalidDataLength;
            num_components = n;
        } else if (std.mem.eql(u8, attr.name, "offset")) {
            offset = std.fmt.parseInt(usize, attr.value, 10) catch return error.InvalidXml;
        } else if (std.mem.eql(u8, attr.name, "Name")) {
            name = attr.value;
        }
    }

    if (dtype == null) return error.UnsupportedDataType;
    if (saw_fmt and fmt == .appended and offset == null) return error.InvalidXml;

    return .{
        .data_type = dtype.?,
        .format = fmt,
        .num_components = num_components,
        .offset = offset,
        .name = name,
    };
}

fn parsePointDataAttrs(attrs_raw: []const u8, doc: *VtuDocument) ParseError!void {
    var iter = AttrIter{ .buf = attrs_raw };
    while (try iter.next()) |attr| {
        if (std.mem.eql(u8, attr.name, "Scalars")) {
            doc.point_data_scalars_name = attr.value;
        }
    }
}

/// Parses `<AppendedData>` attributes and returns true for `encoding="raw"`.
/// A missing `encoding` attribute is treated as `base64`.
fn parseAppendedDataAttrs(attrs_raw: []const u8) ParseError!bool {
    var iter = AttrIter{ .buf = attrs_raw };
    var raw = false;
    while (try iter.next()) |attr| {
        if (std.mem.eql(u8, attr.name, "encoding")) {
            if (std.mem.eql(u8, attr.value, "base64")) {
                raw = false;
            } else if (std.mem.eql(u8, attr.value, "raw")) {
                raw = true;
            } else {
                return error.UnsupportedFormat;
            }
        }
    }
    return raw;
}

/// Returns the start index of the last occurrence of `needle` in `haystack[start..]`.
fn lastIndexOfFrom(haystack: []const u8, start: usize, needle: []const u8) ?usize {
    if (needle.len == 0 or haystack.len < needle.len) return null;
    if (haystack.len - needle.len < start) return null;
    var i = haystack.len - needle.len;
    while (true) : (i -= 1) {
        if (std.mem.eql(u8, haystack[i..][0..needle.len], needle)) return i;
        if (i == start) return null;
    }
}

/// Reads the body of `<AppendedData encoding="raw">`. Raw bytes may contain `<`, so the body
/// runs from the `_` marker to the last `</AppendedData` in the buffer.
fn readRawAppendedData(scanner: *XmlScanner, doc: *VtuDocument) ParseError!void {
    const data = scanner.data;
    const close_pos = lastIndexOfFrom(data, scanner.pos, "</AppendedData") orelse
        return error.InvalidXml;
    var idx = scanner.pos;
    while (idx < close_pos and isXmlWs(data[idx])) : (idx += 1) {}
    if (idx >= close_pos or data[idx] != '_') return error.InvalidXml;
    doc.appended_data = data[idx + 1 .. close_pos];
    doc.appended_raw = true;
    scanner.pos = close_pos;
    const close_name = try scanner.parseCloseTag();
    if (!std.mem.eql(u8, close_name, "AppendedData")) return error.InvalidXml;
}

/// Maps a child element of the first `<Piece>` to the section it opens for `kind`.
fn pieceSectionFor(kind: DatasetKind, name: []const u8) Section {
    if (std.mem.eql(u8, name, "PointData")) return .point_data;
    if (std.mem.eql(u8, name, "CellData")) return .cell_data;
    if (std.mem.eql(u8, name, "FieldData")) return .field_data;
    switch (kind) {
        .unstructured_grid => {
            if (std.mem.eql(u8, name, "Points")) return .points;
            if (std.mem.eql(u8, name, "Cells")) return .cells;
        },
        .poly_data => {
            if (std.mem.eql(u8, name, "Points")) return .points;
            if (std.mem.eql(u8, name, "Verts")) return .verts;
            if (std.mem.eql(u8, name, "Lines")) return .lines;
            if (std.mem.eql(u8, name, "Polys")) return .polys;
            if (std.mem.eql(u8, name, "Strips")) return .strips;
        },
        .structured_grid => {
            if (std.mem.eql(u8, name, "Points")) return .points;
        },
        .rectilinear_grid => {
            if (std.mem.eql(u8, name, "Coordinates")) return .coordinates;
        },
        .image_data => {},
    }
    return .none;
}

fn isTimeArrayName(name: []const u8) bool {
    return std.ascii.eqlIgnoreCase(name, "TimeValue") or std.ascii.eqlIgnoreCase(name, "TIME");
}

/// Stores a `<DataArray>` descriptor found inside `section`.
fn recordDataArray(doc: *VtuDocument, section: Section, desc: DataArrayDesc) ParseError!void {
    var d = desc;
    switch (section) {
        .points => {
            if (d.num_components) |nc| {
                if (nc != 3) return error.InvalidDataLength;
            } else {
                d.num_components = 3;
            }
            if (doc.points == null) doc.points = d;
        },
        .cells => {
            if (std.mem.eql(u8, d.name, "connectivity")) {
                if (doc.connectivity == null) doc.connectivity = d;
            } else if (std.mem.eql(u8, d.name, "offsets")) {
                if (doc.offsets == null) doc.offsets = d;
            } else if (std.mem.eql(u8, d.name, "types")) {
                if (doc.types == null) doc.types = d;
            }
        },
        .point_data => {
            const comps = d.num_components orelse 1;
            if (comps == 1) {
                const is_preferred = if (doc.point_data_scalars_name) |pref|
                    std.mem.eql(u8, d.name, pref)
                else
                    false;
                if (doc.scalar == null or (is_preferred and !doc.scalar_matched_preferred)) {
                    doc.scalar = d;
                    doc.scalar_matched_preferred = is_preferred;
                }
            }
            if (doc.point_arrays_len < max_attribute_arrays) {
                doc.point_arrays[doc.point_arrays_len] = d;
                doc.point_arrays_len += 1;
            }
        },
        .cell_data => {
            if (doc.cell_arrays_len < max_attribute_arrays) {
                doc.cell_arrays[doc.cell_arrays_len] = d;
                doc.cell_arrays_len += 1;
            }
        },
        .field_data => {
            if (doc.time_value == null and isTimeArrayName(d.name)) doc.time_value = d;
        },
        .coordinates => {
            if (doc.coords_len < 3) {
                doc.coords[doc.coords_len] = d;
                doc.coords_len += 1;
            }
        },
        .verts, .lines, .polys, .strips => {
            const pk: PolyKind = switch (section) {
                .verts => .verts,
                .lines => .lines,
                .polys => .polys,
                else => .strips,
            };
            const sec = &doc.poly[@intFromEnum(pk)];
            if (std.mem.eql(u8, d.name, "connectivity")) {
                if (sec.connectivity == null) sec.connectivity = d;
            } else if (std.mem.eql(u8, d.name, "offsets")) {
                if (sec.offsets == null) sec.offsets = d;
            }
        },
        .none => {},
    }
}

/// Scans the XML structure. With `only_unstructured`, any `VTKFile` `type` other than
/// `UnstructuredGrid` fails with `error.UnsupportedFileType` (the `parseVtuXml` contract).
fn scanVtuXml(data: []const u8, only_unstructured: bool) ParseError!VtuDocument {
    var scanner = XmlScanner{ .data = data };
    var doc = VtuDocument{};

    var stack: [max_xml_depth][]const u8 = undefined;
    var depth: usize = 0;

    try scanner.skipMisc();
    if (scanner.pos >= data.len or data[scanner.pos] != '<') return error.InvalidXml;

    const root = try scanner.parseOpenTag();
    if (!std.mem.eql(u8, root.name, "VTKFile")) return error.InvalidXml;
    try parseVtkFileAttrs(root.attrs_raw, &doc, only_unstructured);
    if (root.self_closing) return error.InvalidXml;

    stack[0] = root.name;
    depth = 1;

    const grid_name = doc.kind.xmlTypeName();
    const is_structured_kind = switch (doc.kind) {
        .image_data, .structured_grid, .rectilinear_grid => true,
        .unstructured_grid, .poly_data => false,
    };
    var in_grid = false;
    var in_first_piece = false;
    var in_grid_field_data = false;
    var piece_done = false;
    var skip_subtree_depth: ?usize = null;
    var section: Section = .none;

    while (depth > 0) {
        if (skip_subtree_depth != null) {
            try scanner.skipToNextTag();
        }
        if (try scanner.nextCloseTagIfAny()) |close_name| {
            if (!std.mem.eql(u8, close_name, stack[depth - 1])) return error.InvalidXml;
            depth -= 1;

            if (skip_subtree_depth) |sd| {
                if (depth < sd) skip_subtree_depth = null;
                continue;
            }

            if (depth == 1 and in_grid) {
                in_grid = false;
            } else if (depth == 2 and in_first_piece) {
                in_first_piece = false;
                piece_done = true;
                section = .none;
            } else if (depth == 2 and in_grid_field_data) {
                in_grid_field_data = false;
                section = .none;
            } else if (depth == 3 and in_first_piece) {
                section = .none;
            }
            continue;
        }

        if (scanner.pos >= data.len) return error.InvalidXml;
        const tag = try scanner.parseOpenTag();

        if (skip_subtree_depth != null) {
            if (!tag.self_closing) {
                if (depth >= max_xml_depth) return error.InvalidXml;
                stack[depth] = tag.name;
                depth += 1;
            }
            continue;
        }

        // Leaf tags with raw/text bodies handled directly.
        if (depth == 1 and std.mem.eql(u8, tag.name, "AppendedData")) {
            const raw_encoding = try parseAppendedDataAttrs(tag.attrs_raw);
            if (tag.self_closing) return error.InvalidXml;
            if (raw_encoding) {
                try readRawAppendedData(&scanner, &doc);
                continue;
            }
            const raw_content = try scanner.readLeafContent("AppendedData");
            var idx: usize = 0;
            while (idx < raw_content.len and isXmlWs(raw_content[idx])) : (idx += 1) {}
            if (idx >= raw_content.len or raw_content[idx] != '_') return error.InvalidXml;
            doc.appended_data = raw_content[idx + 1 ..];
            doc.appended_raw = false;
            continue;
        }

        const in_piece_array = in_first_piece and depth == 4 and section != .none;
        const in_field_array = in_grid_field_data and depth == 3;
        if ((in_piece_array or in_field_array) and std.mem.eql(u8, tag.name, "DataArray")) {
            // Attribute sections skip arrays of unsupported types (e.g. `String`) instead of failing.
            const lenient = section == .point_data or section == .cell_data or section == .field_data;
            const parsed: ?DataArrayDesc = parseDataArrayAttrs(tag.attrs_raw) catch |err| blk: {
                if (lenient and err == error.UnsupportedDataType) break :blk null;
                return err;
            };
            const content: []const u8 = if (tag.self_closing)
                ""
            else
                try scanner.readLeafContent("DataArray");
            var desc = parsed orelse continue;
            desc.inline_content = content;
            try recordDataArray(&doc, section, desc);
            continue;
        }

        // Structural elements.
        var entered_skip = false;
        if (depth == 1) {
            if (std.mem.eql(u8, tag.name, grid_name)) {
                if (is_structured_kind and !doc.has_piece) try parseGridAttrs(tag.attrs_raw, &doc);
                if (!tag.self_closing) in_grid = true;
            } else {
                entered_skip = true;
            }
        } else if (depth == 2 and in_grid) {
            if (std.mem.eql(u8, tag.name, "Piece") and !piece_done and !doc.has_piece) {
                try parsePieceAttrs(tag.attrs_raw, &doc);
                if (!tag.self_closing) {
                    in_first_piece = true;
                } else {
                    piece_done = true;
                }
            } else if (std.mem.eql(u8, tag.name, "FieldData") and !tag.self_closing and !in_grid_field_data) {
                in_grid_field_data = true;
                section = .field_data;
            } else {
                entered_skip = true;
            }
        } else if (depth == 3 and in_first_piece) {
            const next_section = pieceSectionFor(doc.kind, tag.name);
            if (next_section == .point_data) try parsePointDataAttrs(tag.attrs_raw, &doc);
            if (next_section == .none) {
                entered_skip = true;
            } else if (!tag.self_closing) {
                section = next_section;
            }
        } else {
            entered_skip = true;
        }

        if (!tag.self_closing) {
            if (depth >= max_xml_depth) return error.InvalidXml;
            stack[depth] = tag.name;
            depth += 1;
            if (entered_skip) skip_subtree_depth = depth;
        }
    }

    if (!doc.has_piece) return error.InvalidXml;
    return doc;
}

// ---------------------------------------------------------------------------
// Base64 Streaming Cursor & VTK Binary Block Decoder
// ---------------------------------------------------------------------------

const Base64Cursor = struct {
    src: []const u8,
    pos: usize = 0,
    pending: [3]u8 = undefined,
    pending_start: u8 = 0,
    pending_end: u8 = 0,
    /// When true, `src` holds raw bytes (`<AppendedData encoding="raw">`) instead of Base64 text.
    raw: bool = false,

    fn remainingUpperBound(self: *const Base64Cursor) usize {
        return @as(usize, self.pending_end - self.pending_start) + (self.src.len - self.pos);
    }

    fn readBytes(self: *Base64Cursor, out: []u8) ParseError!void {
        if (self.raw) {
            if (out.len > self.src.len - self.pos) return error.TruncatedData;
            @memcpy(out, self.src[self.pos..][0..out.len]);
            self.pos += out.len;
            return;
        }

        var written: usize = 0;

        if (self.pending_start < self.pending_end) {
            const avail: usize = self.pending_end - self.pending_start;
            const take = @min(avail, out.len);
            @memcpy(out[0..take], self.pending[self.pending_start..][0..take]);
            self.pending_start += @intCast(take);
            written += take;
            if (self.pending_start == self.pending_end) {
                self.pending_start = 0;
                self.pending_end = 0;
            }
        }

        while (written < out.len) {
            var quad: [4]u8 = undefined;
            var qlen: usize = 0;
            while (qlen < 4 and self.pos < self.src.len) {
                const c = self.src[self.pos];
                self.pos += 1;
                if (isXmlWs(c)) continue;
                quad[qlen] = c;
                qlen += 1;
            }

            if (qlen == 0) return error.TruncatedData;
            if (qlen < 4) return error.InvalidBase64;

            const dec_len = std.base64.standard.Decoder.calcSizeForSlice(&quad) catch
                return error.InvalidBase64;
            var tmp: [3]u8 = undefined;
            std.base64.standard.Decoder.decode(tmp[0..dec_len], &quad) catch
                return error.InvalidBase64;

            const take = @min(dec_len, out.len - written);
            @memcpy(out[written..][0..take], tmp[0..take]);
            written += take;

            if (take < dec_len) {
                if (dec_len < 3) return error.InvalidDataLength;
                const rem = dec_len - take;
                @memcpy(self.pending[0..rem], tmp[take..dec_len]);
                self.pending_start = 0;
                self.pending_end = @intCast(rem);
            } else if (dec_len < 3 and written < out.len) {
                return error.TruncatedData;
            }
        }
    }

    fn readHeaderWord(
        self: *Base64Cursor,
        header_type: HeaderType,
        endian: std.builtin.Endian,
    ) ParseError!u64 {
        switch (header_type) {
            .uint32 => {
                var buf: [4]u8 = undefined;
                try self.readBytes(&buf);
                return std.mem.readInt(u32, &buf, endian);
            },
            .uint64 => {
                var buf: [8]u8 = undefined;
                try self.readBytes(&buf);
                return std.mem.readInt(u64, &buf, endian);
            },
        }
    }

    fn expectEnd(self: *Base64Cursor) ParseError!void {
        if (self.pending_start < self.pending_end) return error.InvalidDataLength;
        while (self.pos < self.src.len) : (self.pos += 1) {
            const c = self.src[self.pos];
            if (isXmlWs(c)) continue;
            return if (isBase64Char(c)) error.InvalidDataLength else error.InvalidBase64;
        }
    }
};

fn isBase64Char(c: u8) bool {
    return (c >= 'A' and c <= 'Z') or
        (c >= 'a' and c <= 'z') or
        (c >= '0' and c <= '9') or
        c == '+' or c == '/' or c == '=';
}

/// Options controlling parallel block decompression in `parseVtkXmlWithOptions`.
pub const XmlParseOptions = struct {
    /// 0 = auto (`min(cpu_count, 8)`), 1 = single-threaded. Clamped to 64.
    max_threads: u32 = 0,

    pub fn effectiveThreads(self: XmlParseOptions) u32 {
        if (self.max_threads > 0) return @min(self.max_threads, 64);
        const cpus = std.Thread.getCpuCount() catch 1;
        return @intCast(@min(@max(cpus, 1), 8));
    }
};

const PayloadSlice = struct {
    bytes: []const u8,
    owned: ?[]u8 = null,

    fn release(self: PayloadSlice, gpa: std.mem.Allocator) void {
        if (self.owned) |b| gpa.free(b);
    }
};

const min_parallel_xml_blocks: usize = 4;
const min_parallel_xml_bytes: usize = 256 * 1024;

fn decodeBinaryPayloadSlice(
    gpa: std.mem.Allocator,
    desc: DataArrayDesc,
    doc: *const VtuDocument,
) ParseError!PayloadSlice {
    const b64_src: []const u8 = switch (desc.format) {
        .binary => desc.inline_content,
        .appended => blk: {
            const app = doc.appended_data orelse return error.InvalidXml;
            const off = desc.offset orelse return error.InvalidXml;
            if (off >= app.len) return error.TruncatedData;
            break :blk app[off..];
        },
        .ascii => unreachable,
    };

    // Zero-copy borrow for uncompressed `<AppendedData encoding="raw">`.
    if (desc.format == .appended and doc.appended_raw and doc.compressor == .none) {
        var cursor = Base64Cursor{ .src = b64_src, .raw = true };
        const payload_len_u64 = try cursor.readHeaderWord(doc.header_type, doc.endian);
        if (payload_len_u64 > max_decompressed_bytes) return error.DecompressedTooLarge;
        const payload_len: usize = std.math.cast(usize, payload_len_u64) orelse
            return error.DecompressedTooLarge;
        if (payload_len > cursor.src.len - cursor.pos) return error.TruncatedData;
        return .{
            .bytes = cursor.src[cursor.pos .. cursor.pos + payload_len],
            .owned = null,
        };
    }

    const owned = try decodeBinaryPayload(gpa, desc, doc);
    return .{ .bytes = owned, .owned = owned };
}

fn decodeBinaryPayload(
    gpa: std.mem.Allocator,
    desc: DataArrayDesc,
    doc: *const VtuDocument,
) ParseError![]u8 {
    const b64_src: []const u8 = switch (desc.format) {
        .binary => desc.inline_content,
        .appended => blk: {
            const app = doc.appended_data orelse return error.InvalidXml;
            const off = desc.offset orelse return error.InvalidXml;
            if (off >= app.len) return error.TruncatedData;
            break :blk app[off..];
        },
        .ascii => unreachable,
    };

    var cursor = Base64Cursor{
        .src = b64_src,
        .raw = desc.format == .appended and doc.appended_raw,
    };
    const result = switch (doc.compressor) {
        .none => try decodeUncompressedBlocks(gpa, &cursor, doc.header_type, doc.endian),
        .zlib, .lz4 => try decodeCompressedBlocks(gpa, &cursor, doc.compressor, doc.header_type, doc.endian, doc.max_threads),
    };
    errdefer gpa.free(result);

    if (desc.format == .binary) {
        try cursor.expectEnd();
    }
    return result;
}

fn decodeUncompressedBlocks(
    gpa: std.mem.Allocator,
    cursor: *Base64Cursor,
    header_type: HeaderType,
    endian: std.builtin.Endian,
) ParseError![]u8 {
    const payload_len_u64 = try cursor.readHeaderWord(header_type, endian);
    if (payload_len_u64 > max_decompressed_bytes) return error.DecompressedTooLarge;
    const payload_len: usize = std.math.cast(usize, payload_len_u64) orelse
        return error.DecompressedTooLarge;

    if (payload_len > cursor.remainingUpperBound()) return error.TruncatedData;
    if (payload_len == 0) return try gpa.alloc(u8, 0);

    const out = try gpa.alloc(u8, payload_len);
    errdefer gpa.free(out);
    try cursor.readBytes(out);
    return out;
}

const DecompRangeCtx = struct {
    compressor: Compressor,
    src_base: []const u8,
    src_offsets: []const usize,
    comp_sizes: []const usize,
    out: []u8,
    num_blocks: usize,
    block_size: usize,
    last_block_size: usize,
    start_block: usize,
    end_block: usize,
    window_buf: []u8,
    err: ?ParseError = null,

    fn run(self: *DecompRangeCtx) void {
        self.runInner() catch |e| {
            self.err = e;
        };
    }

    fn runInner(self: *DecompRangeCtx) ParseError!void {
        var i = self.start_block;
        while (i < self.end_block) : (i += 1) {
            const expected_block_len = if (i + 1 < self.num_blocks) self.block_size else self.last_block_size;
            const cs = self.comp_sizes[i];
            if (expected_block_len == 0) {
                if (cs != 0) return error.DecompressionFailed;
                continue;
            }
            if (cs == 0) return error.DecompressionFailed;

            const comp_slice = self.src_base[self.src_offsets[i]..][0..cs];
            const out_offset = i * self.block_size;
            const dst_slice = self.out[out_offset..][0..expected_block_len];

            switch (self.compressor) {
                .zlib => {
                    var in_reader: std.Io.Reader = .fixed(comp_slice);
                    var decomp: flate.Decompress = .init(&in_reader, .zlib, self.window_buf);
                    const n = decomp.reader.readSliceShort(dst_slice) catch
                        return error.DecompressionFailed;
                    if (n != dst_slice.len) return error.DecompressionFailed;
                    var extra: [1]u8 = undefined;
                    const extra_n = decomp.reader.readSliceShort(&extra) catch
                        return error.DecompressionFailed;
                    if (extra_n != 0) return error.DecompressedTooLarge;
                },
                .lz4 => {
                    const n = try decompressLz4Block(comp_slice, dst_slice);
                    if (n != dst_slice.len) return error.DecompressionFailed;
                },
                .none => unreachable,
            }
        }
    }
};

fn decodeCompressedBlocks(
    gpa: std.mem.Allocator,
    cursor: *Base64Cursor,
    compressor: Compressor,
    header_type: HeaderType,
    endian: std.builtin.Endian,
    max_threads: u32,
) ParseError![]u8 {
    const num_blocks_u64 = try cursor.readHeaderWord(header_type, endian);
    const block_size_u64 = try cursor.readHeaderWord(header_type, endian);
    const last_block_size_u64 = try cursor.readHeaderWord(header_type, endian);

    if (num_blocks_u64 == 0) {
        if (last_block_size_u64 != 0) return error.DecompressionFailed;
        return try gpa.alloc(u8, 0);
    }

    if (block_size_u64 == 0 or block_size_u64 > max_decompressed_bytes) {
        return if (block_size_u64 > max_decompressed_bytes) error.DecompressedTooLarge else error.DecompressionFailed;
    }
    if (last_block_size_u64 > block_size_u64) return error.DecompressionFailed;
    if (num_blocks_u64 > 1 and last_block_size_u64 == 0) return error.DecompressionFailed;

    const full_blocks_bytes = std.math.mul(u64, num_blocks_u64 - 1, block_size_u64) catch
        return error.DecompressedTooLarge;
    const total_u64 = std.math.add(u64, full_blocks_bytes, last_block_size_u64) catch
        return error.DecompressedTooLarge;
    if (total_u64 > max_decompressed_bytes) return error.DecompressedTooLarge;

    const total_len: usize = std.math.cast(usize, total_u64) orelse
        return error.DecompressedTooLarge;
    const num_blocks: usize = std.math.cast(usize, num_blocks_u64) orelse
        return error.DecompressedTooLarge;
    const block_size: usize = @intCast(block_size_u64);
    const last_block_size: usize = @intCast(last_block_size_u64);

    // Prevent large comp_sizes allocation on truncated/malicious inputs.
    const hdr_bytes = std.math.mul(usize, num_blocks, header_type.byteSize()) catch
        return error.TruncatedData;
    if (hdr_bytes > cursor.remainingUpperBound()) return error.TruncatedData;

    const comp_sizes = try gpa.alloc(usize, num_blocks);
    defer gpa.free(comp_sizes);

    var max_comp_size: usize = 0;
    var total_comp_bytes: usize = 0;
    for (0..num_blocks) |i| {
        const cs_u64 = try cursor.readHeaderWord(header_type, endian);
        const cs = std.math.cast(usize, cs_u64) orelse return error.TruncatedData;
        if (cs > cursor.remainingUpperBound()) return error.TruncatedData;
        comp_sizes[i] = cs;
        if (cs > max_comp_size) max_comp_size = cs;
        total_comp_bytes = std.math.add(usize, total_comp_bytes, cs) catch return error.TruncatedData;
    }

    if (total_len == 0) {
        if (comp_sizes[0] != 0) return error.DecompressionFailed;
        return try gpa.alloc(u8, 0);
    }

    const out = try gpa.alloc(u8, total_len);
    errdefer gpa.free(out);

    const can_parallel = max_threads > 1 and
        num_blocks >= min_parallel_xml_blocks and
        total_len >= min_parallel_xml_bytes;

    // Parallel path for `<AppendedData encoding="raw">`: zero-copy input slices.
    if (can_parallel and cursor.raw) {
        if (total_comp_bytes > cursor.src.len - cursor.pos) return error.TruncatedData;
        const src_offsets = try gpa.alloc(usize, num_blocks);
        defer gpa.free(src_offsets);
        var src_off: usize = cursor.pos;
        for (0..num_blocks) |i| {
            src_offsets[i] = src_off;
            src_off += comp_sizes[i];
        }
        cursor.pos = src_off;

        const worker_count = @min(@as(usize, max_threads), num_blocks);
        const ctxs = try gpa.alloc(DecompRangeCtx, worker_count);
        defer gpa.free(ctxs);
        const threads = try gpa.alloc(?std.Thread, worker_count - 1);
        defer gpa.free(threads);
        @memset(threads, null);

        var windows: [][]u8 = &.{};
        if (compressor == .zlib) {
            windows = try gpa.alloc([]u8, worker_count);
            for (windows) |*w| w.* = &.{};
        }
        defer if (compressor == .zlib) {
            for (windows) |w| {
                if (w.len > 0) gpa.free(w);
            }
            gpa.free(windows);
        };
        if (compressor == .zlib) {
            for (windows) |*w| {
                w.* = try gpa.alloc(u8, flate.max_window_len);
            }
        }

        const chunk = (num_blocks + worker_count - 1) / worker_count;
        for (0..worker_count) |wi| {
            const start = @min(wi * chunk, num_blocks);
            const end = @min(start + chunk, num_blocks);
            ctxs[wi] = .{
                .compressor = compressor,
                .src_base = cursor.src,
                .src_offsets = src_offsets,
                .comp_sizes = comp_sizes,
                .out = out,
                .num_blocks = num_blocks,
                .block_size = block_size,
                .last_block_size = last_block_size,
                .start_block = start,
                .end_block = end,
                .window_buf = if (compressor == .zlib) windows[wi] else &.{},
            };
        }

        for (0..worker_count - 1) |ti| {
            threads[ti] = std.Thread.spawn(.{}, DecompRangeCtx.run, .{&ctxs[ti + 1]}) catch null;
            if (threads[ti] == null) ctxs[ti + 1].run();
        }
        ctxs[0].run();
        for (threads) |maybe_t| {
            if (maybe_t) |t| t.join();
        }
        for (ctxs) |c| {
            if (c.err) |e| return e;
        }
        return out;
    }

    const comp_buf = try gpa.alloc(u8, max_comp_size);
    defer gpa.free(comp_buf);

    const window_buf: []u8 = if (compressor == .zlib)
        try gpa.alloc(u8, flate.max_window_len)
    else
        &.{};
    defer if (compressor == .zlib) gpa.free(window_buf);

    var out_offset: usize = 0;
    for (0..num_blocks) |i| {
        const expected_block_len = if (i + 1 < num_blocks) block_size else last_block_size;
        const cs = comp_sizes[i];
        if (expected_block_len == 0) {
            if (cs != 0) return error.DecompressionFailed;
            continue;
        }
        if (cs == 0) return error.DecompressionFailed;

        const comp_slice = comp_buf[0..cs];
        try cursor.readBytes(comp_slice);

        const dst_slice = out[out_offset .. out_offset + expected_block_len];
        switch (compressor) {
            .zlib => {
                var in_reader: std.Io.Reader = .fixed(comp_slice);
                var decomp: flate.Decompress = .init(&in_reader, .zlib, window_buf);
                const n = decomp.reader.readSliceShort(dst_slice) catch
                    return error.DecompressionFailed;
                if (n != dst_slice.len) return error.DecompressionFailed;
                var extra: [1]u8 = undefined;
                const extra_n = decomp.reader.readSliceShort(&extra) catch
                    return error.DecompressionFailed;
                if (extra_n != 0) return error.DecompressedTooLarge;
            },
            .lz4 => {
                const n = try decompressLz4Block(comp_slice, dst_slice);
                if (n != dst_slice.len) return error.DecompressionFailed;
            },
            .none => unreachable,
        }
        out_offset += expected_block_len;
    }

    return out;
}

// ---------------------------------------------------------------------------
// Typed Numeric Decoding into SoaMesh
// ---------------------------------------------------------------------------

fn readRawAsF32(bytes: []const u8, dtype: DataType, endian: std.builtin.Endian) f32 {
    return switch (dtype) {
        .float32 => @bitCast(std.mem.readInt(u32, bytes[0..4], endian)),
        .float64 => blk: {
            const val: f64 = @bitCast(std.mem.readInt(u64, bytes[0..8], endian));
            break :blk @floatCast(val);
        },
        .int32 => @floatFromInt(std.mem.readInt(i32, bytes[0..4], endian)),
        .int64 => @floatFromInt(std.mem.readInt(i64, bytes[0..8], endian)),
        .uint32 => @floatFromInt(std.mem.readInt(u32, bytes[0..4], endian)),
        .uint64 => @floatFromInt(std.mem.readInt(u64, bytes[0..8], endian)),
        .uint8 => @floatFromInt(bytes[0]),
        .int8 => @floatFromInt(@as(i8, @bitCast(bytes[0]))),
        .uint16 => @floatFromInt(std.mem.readInt(u16, bytes[0..2], endian)),
        .int16 => @floatFromInt(std.mem.readInt(i16, bytes[0..2], endian)),
    };
}

fn readRawAsF64(bytes: []const u8, dtype: DataType, endian: std.builtin.Endian) f64 {
    return switch (dtype) {
        .float32 => blk: {
            const val: f32 = @bitCast(std.mem.readInt(u32, bytes[0..4], endian));
            break :blk @floatCast(val);
        },
        .float64 => @bitCast(std.mem.readInt(u64, bytes[0..8], endian)),
        .int32 => @floatFromInt(std.mem.readInt(i32, bytes[0..4], endian)),
        .int64 => @floatFromInt(std.mem.readInt(i64, bytes[0..8], endian)),
        .uint32 => @floatFromInt(std.mem.readInt(u32, bytes[0..4], endian)),
        .uint64 => @floatFromInt(std.mem.readInt(u64, bytes[0..8], endian)),
        .uint8 => @floatFromInt(bytes[0]),
        .int8 => @floatFromInt(@as(i8, @bitCast(bytes[0]))),
        .uint16 => @floatFromInt(std.mem.readInt(u16, bytes[0..2], endian)),
        .int16 => @floatFromInt(std.mem.readInt(i16, bytes[0..2], endian)),
    };
}

fn readRawAsI64(bytes: []const u8, dtype: DataType, endian: std.builtin.Endian) ParseError!i64 {
    return switch (dtype) {
        .int8 => @as(i8, @bitCast(bytes[0])),
        .uint8 => bytes[0],
        .int16 => std.mem.readInt(i16, bytes[0..2], endian),
        .uint16 => std.mem.readInt(u16, bytes[0..2], endian),
        .int32 => std.mem.readInt(i32, bytes[0..4], endian),
        .uint32 => std.mem.readInt(u32, bytes[0..4], endian),
        .int64 => std.mem.readInt(i64, bytes[0..8], endian),
        .uint64 => std.math.cast(i64, std.mem.readInt(u64, bytes[0..8], endian)) orelse
            return error.InvalidDataLength,
        .float32, .float64 => error.UnsupportedDataType,
    };
}

fn parseAsciiAsF32(tok: []const u8, dtype: DataType) ParseError!f32 {
    return switch (dtype) {
        .float32 => std.fmt.parseFloat(f32, tok) catch return error.InvalidXml,
        .float64 => blk: {
            const val = std.fmt.parseFloat(f64, tok) catch return error.InvalidXml;
            break :blk @floatCast(val);
        },
        .int8 => @floatFromInt(std.fmt.parseInt(i8, tok, 10) catch return error.InvalidXml),
        .uint8 => @floatFromInt(std.fmt.parseInt(u8, tok, 10) catch return error.InvalidXml),
        .int32 => @floatFromInt(std.fmt.parseInt(i32, tok, 10) catch return error.InvalidXml),
        .uint32 => @floatFromInt(std.fmt.parseInt(u32, tok, 10) catch return error.InvalidXml),
        .int64 => @floatFromInt(std.fmt.parseInt(i64, tok, 10) catch return error.InvalidXml),
        .uint64 => @floatFromInt(std.fmt.parseInt(u64, tok, 10) catch return error.InvalidXml),
        .int16 => @floatFromInt(std.fmt.parseInt(i16, tok, 10) catch return error.InvalidXml),
        .uint16 => @floatFromInt(std.fmt.parseInt(u16, tok, 10) catch return error.InvalidXml),
    };
}

fn parseAsciiAsF64(tok: []const u8, dtype: DataType) ParseError!f64 {
    return switch (dtype) {
        .float32, .float64 => std.fmt.parseFloat(f64, tok) catch return error.InvalidXml,
        .int8 => @floatFromInt(std.fmt.parseInt(i8, tok, 10) catch return error.InvalidXml),
        .uint8 => @floatFromInt(std.fmt.parseInt(u8, tok, 10) catch return error.InvalidXml),
        .int16 => @floatFromInt(std.fmt.parseInt(i16, tok, 10) catch return error.InvalidXml),
        .uint16 => @floatFromInt(std.fmt.parseInt(u16, tok, 10) catch return error.InvalidXml),
        .int32 => @floatFromInt(std.fmt.parseInt(i32, tok, 10) catch return error.InvalidXml),
        .uint32 => @floatFromInt(std.fmt.parseInt(u32, tok, 10) catch return error.InvalidXml),
        .int64 => @floatFromInt(std.fmt.parseInt(i64, tok, 10) catch return error.InvalidXml),
        .uint64 => @floatFromInt(std.fmt.parseInt(u64, tok, 10) catch return error.InvalidXml),
    };
}

fn parseAsciiAsI64(tok: []const u8, dtype: DataType) ParseError!i64 {
    return switch (dtype) {
        .int8 => std.fmt.parseInt(i8, tok, 10) catch return error.InvalidXml,
        .uint8 => std.fmt.parseInt(u8, tok, 10) catch return error.InvalidXml,
        .int16 => std.fmt.parseInt(i16, tok, 10) catch return error.InvalidXml,
        .uint16 => std.fmt.parseInt(u16, tok, 10) catch return error.InvalidXml,
        .int32 => std.fmt.parseInt(i32, tok, 10) catch return error.InvalidXml,
        .uint32 => std.fmt.parseInt(u32, tok, 10) catch return error.InvalidXml,
        .int64 => std.fmt.parseInt(i64, tok, 10) catch return error.InvalidXml,
        .uint64 => blk: {
            const v = std.fmt.parseInt(u64, tok, 10) catch return error.InvalidXml;
            break :blk std.math.cast(i64, v) orelse return error.InvalidDataLength;
        },
        .float32, .float64 => error.UnsupportedDataType,
    };
}

fn decodePoints(
    gpa: std.mem.Allocator,
    desc: DataArrayDesc,
    doc: *const VtuDocument,
    mesh: *soa.SoaMesh,
) ParseError!void {
    const elem_size = desc.data_type.byteSize();
    const expected_floats = std.math.mul(usize, doc.num_points, 3) catch
        return error.DecompressedTooLarge;
    const expected_bytes = std.math.mul(usize, expected_floats, elem_size) catch
        return error.DecompressedTooLarge;

    if (desc.format == .ascii) {
        var tok_it = std.mem.tokenizeAny(u8, desc.inline_content, " \t\r\n");
        try mesh.reserveVertices(gpa, @min(doc.num_points, desc.inline_content.len / 4 + 1));

        for (0..doc.num_points) |_| {
            const tx = tok_it.next() orelse return error.TruncatedData;
            const ty = tok_it.next() orelse return error.TruncatedData;
            const tz = tok_it.next() orelse return error.TruncatedData;
            try mesh.appendVertex(gpa, .{
                .x = try parseAsciiAsF32(tx, desc.data_type),
                .y = try parseAsciiAsF32(ty, desc.data_type),
                .z = try parseAsciiAsF32(tz, desc.data_type),
            });
        }
        if (tok_it.next() != null) return error.InvalidDataLength;
        return;
    }

    const payload = try decodeBinaryPayloadSlice(gpa, desc, doc);
    defer payload.release(gpa);
    const raw = payload.bytes;
    if (raw.len != expected_bytes) return error.InvalidDataLength;

    try mesh.reserveVertices(gpa, doc.num_points);
    const stride = 3 * elem_size;
    for (0..doc.num_points) |i| {
        const base = i * stride;
        try mesh.appendVertex(gpa, .{
            .x = readRawAsF32(raw[base .. base + elem_size], desc.data_type, doc.endian),
            .y = readRawAsF32(raw[base + elem_size .. base + 2 * elem_size], desc.data_type, doc.endian),
            .z = readRawAsF32(raw[base + 2 * elem_size .. base + 3 * elem_size], desc.data_type, doc.endian),
        });
    }
}

fn decodeOffsets(
    gpa: std.mem.Allocator,
    desc: DataArrayDesc,
    doc: *const VtuDocument,
    mesh: *soa.SoaMesh,
) ParseError!void {
    const elem_size = desc.data_type.byteSize();
    const expected_bytes = std.math.mul(usize, doc.num_cells, elem_size) catch
        return error.DecompressedTooLarge;

    var prev: u32 = 0;

    if (desc.format == .ascii) {
        var tok_it = std.mem.tokenizeAny(u8, desc.inline_content, " \t\r\n");
        try mesh.cell_offsets.ensureTotalCapacity(gpa, @min(doc.num_cells, desc.inline_content.len / 2 + 1));
        for (0..doc.num_cells) |_| {
            const tok = tok_it.next() orelse return error.InvalidDataLength;
            const raw_val = try parseAsciiAsI64(tok, desc.data_type);
            if (raw_val < 0) return error.InvalidCellOffset;
            const off = std.math.cast(u32, raw_val) orelse return error.InvalidCellOffset;
            if (off < prev) return error.InvalidCellOffset;
            prev = off;
            try mesh.cell_offsets.append(gpa, off);
        }
        if (tok_it.next() != null) return error.InvalidDataLength;
        return;
    }

    const payload = try decodeBinaryPayloadSlice(gpa, desc, doc);
    defer payload.release(gpa);
    const raw = payload.bytes;
    if (raw.len != expected_bytes) return error.InvalidDataLength;

    try mesh.cell_offsets.ensureTotalCapacity(gpa, doc.num_cells);
    for (0..doc.num_cells) |i| {
        const base = i * elem_size;
        const raw_val = readRawAsI64(raw[base .. base + elem_size], desc.data_type, doc.endian) catch
            |err| switch (err) {
                error.InvalidDataLength => return error.InvalidCellOffset,
                else => return err,
            };
        if (raw_val < 0) return error.InvalidCellOffset;
        const off = std.math.cast(u32, raw_val) orelse return error.InvalidCellOffset;
        if (off < prev) return error.InvalidCellOffset;
        prev = off;
        mesh.cell_offsets.appendAssumeCapacity(off);
    }
}

fn decodeTypes(
    gpa: std.mem.Allocator,
    desc: DataArrayDesc,
    doc: *const VtuDocument,
    mesh: *soa.SoaMesh,
) ParseError!void {
    const elem_size = desc.data_type.byteSize();
    const expected_bytes = std.math.mul(usize, doc.num_cells, elem_size) catch
        return error.DecompressedTooLarge;

    if (desc.format == .ascii) {
        var tok_it = std.mem.tokenizeAny(u8, desc.inline_content, " \t\r\n");
        try mesh.cell_types.ensureTotalCapacity(gpa, @min(doc.num_cells, desc.inline_content.len / 2 + 1));
        for (0..doc.num_cells) |_| {
            const tok = tok_it.next() orelse return error.InvalidDataLength;
            const raw_val = try parseAsciiAsI64(tok, desc.data_type);
            const vtk_id = std.math.cast(i32, raw_val) orelse 0;
            try mesh.cell_types.append(gpa, soa.CellType.fromVtkId(vtk_id));
        }
        if (tok_it.next() != null) return error.InvalidDataLength;
        return;
    }

    const payload = try decodeBinaryPayloadSlice(gpa, desc, doc);
    defer payload.release(gpa);
    const raw = payload.bytes;
    if (raw.len != expected_bytes) return error.InvalidDataLength;

    try mesh.cell_types.ensureTotalCapacity(gpa, doc.num_cells);
    for (0..doc.num_cells) |i| {
        const base = i * elem_size;
        const raw_val = try readRawAsI64(raw[base .. base + elem_size], desc.data_type, doc.endian);
        const vtk_id = std.math.cast(i32, raw_val) orelse 0;
        mesh.cell_types.appendAssumeCapacity(soa.CellType.fromVtkId(vtk_id));
    }
}

fn decodeConnectivity(
    gpa: std.mem.Allocator,
    desc: DataArrayDesc,
    doc: *const VtuDocument,
    mesh: *soa.SoaMesh,
) ParseError!void {
    const elem_size = desc.data_type.byteSize();

    if (desc.format == .ascii) {
        var tok_it = std.mem.tokenizeAny(u8, desc.inline_content, " \t\r\n");
        while (tok_it.next()) |tok| {
            const raw_val = try parseAsciiAsI64(tok, desc.data_type);
            if (raw_val < 0 or raw_val >= doc.num_points) return error.InvalidCellIndex;
            const idx = std.math.cast(u32, raw_val) orelse return error.InvalidCellIndex;
            try mesh.cell_connectivity.append(gpa, idx);
        }
        return;
    }

    const payload = try decodeBinaryPayloadSlice(gpa, desc, doc);
    defer payload.release(gpa);
    const raw = payload.bytes;
    if (raw.len % elem_size != 0) return error.InvalidDataLength;

    const count = raw.len / elem_size;
    try mesh.cell_connectivity.ensureTotalCapacity(gpa, count);
    for (0..count) |i| {
        const base = i * elem_size;
        const raw_val = readRawAsI64(raw[base .. base + elem_size], desc.data_type, doc.endian) catch
            |err| switch (err) {
                error.InvalidDataLength => return error.InvalidCellIndex,
                else => return err,
            };
        if (raw_val < 0 or raw_val >= doc.num_points) return error.InvalidCellIndex;
        const idx = std.math.cast(u32, raw_val) orelse return error.InvalidCellIndex;
        mesh.cell_connectivity.appendAssumeCapacity(idx);
    }
}

fn decodeScalar(
    gpa: std.mem.Allocator,
    desc: DataArrayDesc,
    doc: *const VtuDocument,
    mesh: *soa.SoaMesh,
) ParseError!void {
    const elem_size = desc.data_type.byteSize();
    const expected_bytes = std.math.mul(usize, doc.num_points, elem_size) catch
        return error.DecompressedTooLarge;

    if (desc.format == .ascii) {
        var tok_it = std.mem.tokenizeAny(u8, desc.inline_content, " \t\r\n");
        if (doc.num_points > 0) {
            const scalars = mesh.scalarsMut();
            for (0..doc.num_points) |i| {
                const tok = tok_it.next() orelse return error.InvalidDataLength;
                scalars[i] = try parseAsciiAsF32(tok, desc.data_type);
            }
        }
        if (tok_it.next() != null) return error.InvalidDataLength;
        mesh.has_scalar = true;
        return;
    }

    const payload = try decodeBinaryPayloadSlice(gpa, desc, doc);
    defer payload.release(gpa);
    const raw = payload.bytes;
    if (raw.len != expected_bytes) return error.InvalidDataLength;

    if (doc.num_points > 0) {
        const scalars = mesh.scalarsMut();
        for (0..doc.num_points) |i| {
            const base = i * elem_size;
            scalars[i] = readRawAsF32(raw[base .. base + elem_size], desc.data_type, doc.endian);
        }
    }
    mesh.has_scalar = true;
}

/// Maps an inferred `SoaMesh` builder error into `ParseError`.
fn mapMeshError(err: anyerror) ParseError {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.InvalidDataLength,
    };
}

/// Returns normally for catalog errors that only drop one array (invalid or duplicate name).
fn handleCatalogError(err: anyerror) ParseError!void {
    switch (err) {
        error.DuplicateScalarField, error.InvalidScalarName => {},
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidDataLength,
    }
}

/// Decodes a numeric array as `T` (`f32` or `f64`). When `expected_count` is set, the value
/// count must match exactly. The caller owns the returned slice.
fn decodeFloatArray(
    comptime T: type,
    gpa: std.mem.Allocator,
    desc: DataArrayDesc,
    doc: *const VtuDocument,
    expected_count: ?usize,
) ParseError![]T {
    if (desc.format == .ascii) {
        var list: std.ArrayList(T) = .empty;
        errdefer list.deinit(gpa);
        if (expected_count) |n| {
            try list.ensureTotalCapacity(gpa, @min(n, desc.inline_content.len / 2 + 1));
        }
        var tok_it = std.mem.tokenizeAny(u8, desc.inline_content, " \t\r\n");
        while (tok_it.next()) |tok| {
            if (expected_count) |n| {
                if (list.items.len >= n) return error.InvalidDataLength;
            }
            const v = try parseAsciiAsF64(tok, desc.data_type);
            try list.append(gpa, if (T == f64) v else @as(T, @floatCast(v)));
        }
        if (expected_count) |n| {
            if (list.items.len != n) return error.InvalidDataLength;
        }
        return try list.toOwnedSlice(gpa);
    }

    const elem_size = desc.data_type.byteSize();
    const payload = try decodeBinaryPayloadSlice(gpa, desc, doc);
    defer payload.release(gpa);
    const raw = payload.bytes;
    if (raw.len % elem_size != 0) return error.InvalidDataLength;
    const count = raw.len / elem_size;
    if (expected_count) |n| {
        if (count != n) return error.InvalidDataLength;
    }

    const out = try gpa.alloc(T, count);
    for (out, 0..) |*o, i| {
        const v = readRawAsF64(raw[i * elem_size ..][0..elem_size], desc.data_type, doc.endian);
        o.* = if (T == f64) v else @as(T, @floatCast(v));
    }
    return out;
}

/// Decodes an integer array (offsets / connectivity). When `expected_count` is set, the value
/// count must match exactly. The caller owns the returned slice.
fn decodeIntArray(
    gpa: std.mem.Allocator,
    desc: DataArrayDesc,
    doc: *const VtuDocument,
    expected_count: ?usize,
) ParseError![]i64 {
    if (desc.format == .ascii) {
        var list: std.ArrayList(i64) = .empty;
        errdefer list.deinit(gpa);
        if (expected_count) |n| {
            try list.ensureTotalCapacity(gpa, @min(n, desc.inline_content.len / 2 + 1));
        }
        var tok_it = std.mem.tokenizeAny(u8, desc.inline_content, " \t\r\n");
        while (tok_it.next()) |tok| {
            if (expected_count) |n| {
                if (list.items.len >= n) return error.InvalidDataLength;
            }
            try list.append(gpa, try parseAsciiAsI64(tok, desc.data_type));
        }
        if (expected_count) |n| {
            if (list.items.len != n) return error.InvalidDataLength;
        }
        return try list.toOwnedSlice(gpa);
    }

    const elem_size = desc.data_type.byteSize();
    const payload = try decodeBinaryPayloadSlice(gpa, desc, doc);
    defer payload.release(gpa);
    const raw = payload.bytes;
    if (raw.len % elem_size != 0) return error.InvalidDataLength;
    const count = raw.len / elem_size;
    if (expected_count) |n| {
        if (count != n) return error.InvalidDataLength;
    }

    const out = try gpa.alloc(i64, count);
    errdefer gpa.free(out);
    for (out, 0..) |*o, i| {
        o.* = try readRawAsI64(raw[i * elem_size ..][0..elem_size], desc.data_type, doc.endian);
    }
    return out;
}

fn decodePointsOrEmpty(gpa: std.mem.Allocator, doc: *const VtuDocument, mesh: *soa.SoaMesh) ParseError!void {
    if (doc.points) |pts| {
        try decodePoints(gpa, pts, doc, mesh);
    } else if (doc.num_points > 0) {
        return error.InvalidXml;
    }
}

fn buildUnstructuredGrid(gpa: std.mem.Allocator, doc: *const VtuDocument, mesh: *soa.SoaMesh) ParseError!void {
    try decodePointsOrEmpty(gpa, doc, mesh);

    if (doc.num_cells > 0) {
        const offsets_desc = doc.offsets orelse return error.InvalidXml;
        const types_desc = doc.types orelse return error.InvalidXml;
        const conn_desc = doc.connectivity orelse return error.InvalidXml;

        try decodeOffsets(gpa, offsets_desc, doc, mesh);
        try decodeTypes(gpa, types_desc, doc, mesh);
        try decodeConnectivity(gpa, conn_desc, doc, mesh);

        const last_offset: usize = mesh.cell_offsets.items[doc.num_cells - 1];
        if (last_offset > mesh.cell_connectivity.items.len) return error.InvalidCellOffset;
        if (mesh.cell_connectivity.items.len != last_offset) return error.InvalidDataLength;
    } else {
        if (doc.offsets) |offsets_desc| try decodeOffsets(gpa, offsets_desc, doc, mesh);
        if (doc.types) |types_desc| try decodeTypes(gpa, types_desc, doc, mesh);
        if (doc.connectivity) |conn_desc| {
            try decodeConnectivity(gpa, conn_desc, doc, mesh);
            if (mesh.cell_connectivity.items.len != 0) return error.InvalidDataLength;
        }
    }
}

/// Appends `PolyData` cells in VTK cell id order (`Verts`, `Lines`, `Polys`, `Strips`) so that
/// `CellData` tuples line up with `SoaMesh` cell indices. Cell types follow `vtk_legacy.zig`.
fn buildPolyData(gpa: std.mem.Allocator, doc: *const VtuDocument, mesh: *soa.SoaMesh) ParseError!void {
    try decodePointsOrEmpty(gpa, doc, mesh);

    var conn_u32: std.ArrayList(u32) = .empty;
    defer conn_u32.deinit(gpa);

    for ([_]PolyKind{ .verts, .lines, .polys, .strips }) |pk| {
        const sec = doc.poly[@intFromEnum(pk)];
        if (sec.count == 0) continue;
        const offsets_desc = sec.offsets orelse return error.InvalidXml;
        const conn_desc = sec.connectivity orelse return error.InvalidXml;

        const offsets = try decodeIntArray(gpa, offsets_desc, doc, sec.count);
        defer gpa.free(offsets);
        const conn = try decodeIntArray(gpa, conn_desc, doc, null);
        defer gpa.free(conn);

        conn_u32.clearRetainingCapacity();
        try conn_u32.ensureTotalCapacity(gpa, conn.len);
        for (conn) |raw_val| {
            if (raw_val < 0 or raw_val >= doc.num_points) return error.InvalidCellIndex;
            const idx = std.math.cast(u32, raw_val) orelse return error.InvalidCellIndex;
            conn_u32.appendAssumeCapacity(idx);
        }

        try mesh.reserveCells(
            gpa,
            mesh.cellCount() + sec.count,
            mesh.cell_connectivity.items.len + conn_u32.items.len,
        );

        var start: usize = 0;
        for (offsets) |off_raw| {
            if (off_raw < 0) return error.InvalidCellOffset;
            const end = std.math.cast(usize, off_raw) orelse return error.InvalidCellOffset;
            if (end < start or end > conn_u32.items.len) return error.InvalidCellOffset;
            const k = end - start;
            const ctype: soa.CellType = switch (pk) {
                .verts => if (k == 1) .vertex else .poly_vertex,
                .lines => if (k == 2) .line else .poly_line,
                .polys => if (k == 3) .triangle else if (k == 4) .quad else .polygon,
                .strips => .triangle_strip,
            };
            mesh.appendCell(gpa, ctype, conn_u32.items[start..end]) catch |err| switch (err) {
                error.ConnectivityOverflow => return error.InvalidDataLength,
                error.OutOfMemory => return error.OutOfMemory,
            };
            start = end;
        }
        if (start != conn_u32.items.len) return error.InvalidDataLength;
    }
}

/// `ImageData`: the first point sits at `Origin + Extent_lo * Spacing`. `Direction` is ignored.
fn buildImageData(gpa: std.mem.Allocator, doc: *const VtuDocument, mesh: *soa.SoaMesh) ParseError!void {
    var origin: [3]f32 = undefined;
    var spacing: [3]f32 = undefined;
    for (0..3) |axis| {
        const lo: f64 = @floatFromInt(doc.extent_lo[axis]);
        origin[axis] = @floatCast(doc.origin[axis] + lo * doc.spacing[axis]);
        spacing[axis] = @floatCast(doc.spacing[axis]);
    }
    mesh.buildUniformGrid(gpa, doc.dims, origin, spacing) catch |err| return mapMeshError(err);
}

fn buildStructuredGrid(gpa: std.mem.Allocator, doc: *const VtuDocument, mesh: *soa.SoaMesh) ParseError!void {
    const pts = doc.points orelse return error.InvalidXml;
    try decodePoints(gpa, pts, doc, mesh);
    mesh.appendStructuredCells(gpa, doc.dims) catch |err| return mapMeshError(err);
}

/// `RectilinearGrid`: the three `Coordinates` arrays are taken in document order as X, Y, Z.
fn buildRectilinearGrid(gpa: std.mem.Allocator, doc: *const VtuDocument, mesh: *soa.SoaMesh) ParseError!void {
    if (doc.coords_len < 3) return error.InvalidXml;
    var axes: [3][]f32 = undefined;
    var decoded: usize = 0;
    defer for (axes[0..decoded]) |values| gpa.free(values);
    for (0..3) |axis| {
        const desc = doc.coords[axis] orelse return error.InvalidXml;
        axes[axis] = try decodeFloatArray(f32, gpa, desc, doc, doc.dims[axis]);
        decoded += 1;
    }
    mesh.buildRectilinearGrid(gpa, axes[0], axes[1], axes[2]) catch |err| return mapMeshError(err);
}

/// Registers every `PointData` / `CellData` array in `mesh.scalar_fields`. Single-component
/// arrays keep their name; multi-component arrays are registered as `<name>_mag`. Unnamed
/// arrays become `point_array_<i>` / `cell_array_<i>`; duplicate or over-long names are dropped.
fn addAttributeArrays(
    gpa: std.mem.Allocator,
    doc: *const VtuDocument,
    mesh: *soa.SoaMesh,
    domain: soa.ScalarDomain,
    arrays: []const DataArrayDesc,
) ParseError!void {
    const count = mesh.domainLength(domain);
    for (arrays, 0..) |desc, i| {
        const comps = desc.num_components orelse 1;
        const expected = std.math.mul(usize, count, comps) catch return error.DecompressedTooLarge;
        const values = try decodeFloatArray(f32, gpa, desc, doc, expected);

        var name_buf: [32]u8 = undefined;
        const name = if (desc.name.len != 0)
            desc.name
        else
            std.fmt.bufPrint(&name_buf, "{s}_array_{d}", .{ @tagName(domain), i }) catch "array";

        if (comps == 1) {
            if (mesh.addScalarFieldOwned(gpa, domain, name, values)) |_| {} else |err| {
                gpa.free(values);
                try handleCatalogError(err);
            }
        } else {
            defer gpa.free(values);
            if (mesh.addVectorMagnitudeField(gpa, domain, name, values, comps)) |_| {} else |err| {
                try handleCatalogError(err);
            }
        }
    }
}

fn buildFromDocument(gpa: std.mem.Allocator, doc: *const VtuDocument) ParseError!VtkXmlResult {
    var mesh = soa.SoaMesh.empty;
    errdefer mesh.deinit(gpa);

    switch (doc.kind) {
        .unstructured_grid => try buildUnstructuredGrid(gpa, doc, &mesh),
        .poly_data => try buildPolyData(gpa, doc, &mesh),
        .image_data => try buildImageData(gpa, doc, &mesh),
        .structured_grid => try buildStructuredGrid(gpa, doc, &mesh),
        .rectilinear_grid => try buildRectilinearGrid(gpa, doc, &mesh),
    }
    if (mesh.vertexCount() != doc.num_points) return error.InvalidDataLength;

    if (doc.scalar) |scalar_desc| {
        try decodeScalar(gpa, scalar_desc, doc, &mesh);
    }
    try addAttributeArrays(gpa, doc, &mesh, .point, doc.point_arrays[0..doc.point_arrays_len]);
    try addAttributeArrays(gpa, doc, &mesh, .cell, doc.cell_arrays[0..doc.cell_arrays_len]);

    var time_value: ?f64 = null;
    var time_float32 = false;
    if (doc.time_value) |time_desc| {
        const values = try decodeFloatArray(f64, gpa, time_desc, doc, null);
        defer gpa.free(values);
        if (values.len > 0) {
            time_value = values[0];
            // Ascii text is read as f64, so it shows as written.
            time_float32 = time_desc.data_type == .float32 and time_desc.format != .ascii;
        }
    }

    return .{ .mesh = mesh, .kind = doc.kind, .time_value = time_value, .time_float32 = time_float32 };
}

// ---------------------------------------------------------------------------
// Public Entry Point
// ---------------------------------------------------------------------------

/// Parses a VTK UnstructuredGrid XML (`.vtu`) buffer into a `soa.SoaMesh`.
/// Other `VTKFile` types fail with `error.UnsupportedFileType`; use `parseVtkXml` for them.
pub fn parseVtuXml(gpa: std.mem.Allocator, data: []const u8) ParseError!soa.SoaMesh {
    const doc = try scanVtuXml(data, true);
    const result = try buildFromDocument(gpa, &doc);
    return result.mesh;
}

/// Parses any supported VTK XML dataset (`.vtu`, `.vtp`, `.vti`, `.vts`, `.vtr`) into a mesh,
/// its dataset kind, and the `FieldData` `TimeValue` (if present).
/// The caller owns `result.mesh` (release with `result.deinit(gpa)`).
pub fn parseVtkXml(gpa: std.mem.Allocator, data: []const u8) ParseError!VtkXmlResult {
    return parseVtkXmlWithOptions(gpa, data, .{ .max_threads = 1 });
}

/// Parses any supported VTK XML dataset with explicit parallel block decompression options (`016`).
pub fn parseVtkXmlWithOptions(
    gpa: std.mem.Allocator,
    data: []const u8,
    opts: XmlParseOptions,
) ParseError!VtkXmlResult {
    var doc = try scanVtuXml(data, false);
    doc.max_threads = opts.effectiveThreads();
    return buildFromDocument(gpa, &doc);
}

/// Scans the full VTK XML tag structure (without decoding geometry, topology,
/// or field arrays) and decodes only the `FieldData` `TimeValue` / `TIME` array (`016`).
pub fn scanVtkXmlTime(gpa: std.mem.Allocator, data: []const u8) ParseError!?HeadTime {
    const doc = try scanVtuXml(data, false);
    const time_desc = doc.time_value orelse return null;
    const values = try decodeFloatArray(f64, gpa, time_desc, &doc, null);
    defer gpa.free(values);
    if (values.len == 0) return null;
    return .{
        .value = values[0],
        .float32 = time_desc.data_type == .float32 and time_desc.format != .ascii,
    };
}

/// The step time found in the head of a VTK XML file (`peekVtkXmlTime`).
pub const HeadTime = struct {
    value: f64,
    /// As `VtkXmlResult.time_float32`.
    float32: bool,
};

/// The dataset-level `FieldData` `TimeValue` / `TIME` read from the head of a
/// VTK XML file only, before the first `<Piece>` (`013` FR-034): the mesh is
/// not parsed. An `appended` array is read at its offset alone (the elements
/// between are only tags then). `null` when the head has no time, or ends
/// (`data` may be a cut prefix) before the time is known.
pub fn peekVtkXmlTime(gpa: std.mem.Allocator, data: []const u8) ParseError!?HeadTime {
    var scanner = XmlScanner{ .data = data };
    var doc = VtuDocument{};
    scanner.skipMisc() catch return null;
    if (!headTagAhead(&scanner)) return null;
    const root = try scanner.parseOpenTag();
    if (!std.mem.eql(u8, root.name, "VTKFile")) return error.InvalidXml;
    try parseVtkFileAttrs(root.attrs_raw, &doc, false);
    if (root.self_closing) return null;

    // The grid element.
    if (!headTagAhead(&scanner)) return null;
    if (try scanner.nextCloseTagIfAny() != null) return null;
    const grid = try scanner.parseOpenTag();
    if (!std.mem.eql(u8, grid.name, doc.kind.xmlTypeName()) or grid.self_closing) return null;

    // `<FieldData>` before the first `<Piece>`.
    var desc: ?DataArrayDesc = null;
    while (desc == null) {
        if (!headTagAhead(&scanner)) return null;
        if (try scanner.nextCloseTagIfAny() != null) return null;
        const tag = try scanner.parseOpenTag();
        if (!std.mem.eql(u8, tag.name, "FieldData")) return null;
        if (tag.self_closing) continue;
        while (true) {
            if (!headTagAhead(&scanner)) return null;
            if (try scanner.nextCloseTagIfAny()) |close_name| {
                if (!std.mem.eql(u8, close_name, "FieldData")) return error.InvalidXml;
                break;
            }
            const arr = try scanner.parseOpenTag();
            if (!std.mem.eql(u8, arr.name, "DataArray")) return null;
            const parsed: ?DataArrayDesc = parseDataArrayAttrs(arr.attrs_raw) catch |err| switch (err) {
                error.UnsupportedDataType => null,
                else => return err,
            };
            const content: []const u8 = if (arr.self_closing) "" else (scanner.readLeafContent("DataArray") catch return null);
            var d = parsed orelse continue;
            d.inline_content = content;
            if (desc == null and isTimeArrayName(d.name)) desc = d;
        }
    }
    const time_desc = desc.?;

    if (time_desc.format == .appended) {
        const at = std.mem.indexOfPos(u8, data, scanner.pos, "<AppendedData") orelse return null;
        scanner.pos = at;
        if (!headTagAhead(&scanner)) return null;
        const tag = try scanner.parseOpenTag();
        if (tag.self_closing) return error.InvalidXml;
        doc.appended_raw = try parseAppendedDataAttrs(tag.attrs_raw);
        var idx = scanner.pos;
        while (idx < data.len and isXmlWs(data[idx])) : (idx += 1) {}
        if (idx >= data.len) return null;
        if (data[idx] != '_') return error.InvalidXml;
        // To the end: only the bytes at the offset are read.
        doc.appended_data = data[idx + 1 ..];
    }
    const values = decodeFloatArray(f64, gpa, time_desc, &doc, null) catch |err| switch (err) {
        // A cut prefix.
        error.TruncatedData => return null,
        else => return err,
    };
    defer gpa.free(values);
    if (values.len == 0) return null;
    return .{
        .value = values[0],
        .float32 = time_desc.data_type == .float32 and time_desc.format != .ascii,
    };
}

/// The next tag of `scanner` ends inside `scanner.data` (a cut prefix may end
/// in the middle of one); skips the misc before it.
fn headTagAhead(scanner: *XmlScanner) bool {
    scanner.skipMisc() catch return false;
    if (scanner.pos >= scanner.data.len) return false;
    return std.mem.indexOfScalarPos(u8, scanner.data, scanner.pos, '>') != null;
}

// ---------------------------------------------------------------------------
// Unit Tests & Fuzz Targets
// ---------------------------------------------------------------------------

fn testWriteHeaderWord(
    out: *std.ArrayList(u8),
    gpa: std.mem.Allocator,
    header_type: HeaderType,
    endian: std.builtin.Endian,
    val: u64,
) !void {
    switch (header_type) {
        .uint32 => {
            var buf: [4]u8 = undefined;
            std.mem.writeInt(u32, &buf, @intCast(val), endian);
            try out.appendSlice(gpa, &buf);
        },
        .uint64 => {
            var buf: [8]u8 = undefined;
            std.mem.writeInt(u64, &buf, val, endian);
            try out.appendSlice(gpa, &buf);
        },
    }
}

fn testCompressZlib(gpa: std.mem.Allocator, src: []const u8) ![]u8 {
    const out_buf = try gpa.alloc(u8, src.len + 1024 + 64);
    defer gpa.free(out_buf);

    var out_w: std.Io.Writer = .fixed(out_buf);
    const comp_buf = try gpa.alloc(u8, flate.max_window_len);
    defer gpa.free(comp_buf);

    var comp = try flate.Compress.init(&out_w, comp_buf, .zlib, .default);
    try comp.writer.writeAll(src);
    try comp.finish();

    return try gpa.dupe(u8, out_w.buffered());
}

fn testEncodeVtkZlibBase64(
    gpa: std.mem.Allocator,
    payload: []const u8,
    block_size: usize,
    header_type: HeaderType,
    endian: std.builtin.Endian,
    two_part_b64: bool,
) ![]u8 {
    const num_blocks: usize = if (payload.len == 0) 0 else (payload.len + block_size - 1) / block_size;
    const last_block_size: usize = if (payload.len == 0) 0 else blk: {
        const rem = payload.len % block_size;
        break :blk if (rem == 0) block_size else rem;
    };

    var comp_blocks: std.ArrayList([]u8) = .empty;
    defer {
        for (comp_blocks.items) |b| gpa.free(b);
        comp_blocks.deinit(gpa);
    }

    var hdr_raw: std.ArrayList(u8) = .empty;
    defer hdr_raw.deinit(gpa);
    try testWriteHeaderWord(&hdr_raw, gpa, header_type, endian, num_blocks);
    try testWriteHeaderWord(&hdr_raw, gpa, header_type, endian, block_size);
    try testWriteHeaderWord(&hdr_raw, gpa, header_type, endian, last_block_size);

    var pos: usize = 0;
    for (0..num_blocks) |i| {
        const b_len = if (i + 1 < num_blocks) block_size else last_block_size;
        const c = try testCompressZlib(gpa, payload[pos .. pos + b_len]);
        try comp_blocks.append(gpa, c);
        try testWriteHeaderWord(&hdr_raw, gpa, header_type, endian, c.len);
        pos += b_len;
    }

    var b64_out: std.ArrayList(u8) = .empty;
    errdefer b64_out.deinit(gpa);

    if (two_part_b64) {
        const hdr_b64_len = std.base64.standard.Encoder.calcSize(hdr_raw.items.len);
        const hdr_b64 = try gpa.alloc(u8, hdr_b64_len);
        defer gpa.free(hdr_b64);
        _ = std.base64.standard.Encoder.encode(hdr_b64, hdr_raw.items);
        try b64_out.appendSlice(gpa, hdr_b64);

        var body_raw: std.ArrayList(u8) = .empty;
        defer body_raw.deinit(gpa);
        for (comp_blocks.items) |b| try body_raw.appendSlice(gpa, b);
        const body_b64_len = std.base64.standard.Encoder.calcSize(body_raw.items.len);
        const body_b64 = try gpa.alloc(u8, body_b64_len);
        defer gpa.free(body_b64);
        _ = std.base64.standard.Encoder.encode(body_b64, body_raw.items);
        try b64_out.appendSlice(gpa, body_b64);
    } else {
        var all_raw: std.ArrayList(u8) = .empty;
        defer all_raw.deinit(gpa);
        try all_raw.appendSlice(gpa, hdr_raw.items);
        for (comp_blocks.items) |b| try all_raw.appendSlice(gpa, b);
        const b64_len = std.base64.standard.Encoder.calcSize(all_raw.items.len);
        const all_b64 = try gpa.alloc(u8, b64_len);
        defer gpa.free(all_b64);
        _ = std.base64.standard.Encoder.encode(all_b64, all_raw.items);
        try b64_out.appendSlice(gpa, all_b64);
    }

    return try b64_out.toOwnedSlice(gpa);
}

fn testEncodeVtkLz4Base64(
    gpa: std.mem.Allocator,
    payload: []const u8,
    block_size: usize,
    header_type: HeaderType,
    endian: std.builtin.Endian,
) ![]u8 {
    const num_blocks: usize = if (payload.len == 0) 0 else (payload.len + block_size - 1) / block_size;
    const last_block_size: usize = if (payload.len == 0) 0 else blk: {
        const rem = payload.len % block_size;
        break :blk if (rem == 0) block_size else rem;
    };

    var comp_blocks: std.ArrayList([]u8) = .empty;
    defer {
        for (comp_blocks.items) |b| gpa.free(b);
        comp_blocks.deinit(gpa);
    }

    var all_raw: std.ArrayList(u8) = .empty;
    defer all_raw.deinit(gpa);
    try testWriteHeaderWord(&all_raw, gpa, header_type, endian, num_blocks);
    try testWriteHeaderWord(&all_raw, gpa, header_type, endian, block_size);
    try testWriteHeaderWord(&all_raw, gpa, header_type, endian, last_block_size);

    var pos: usize = 0;
    for (0..num_blocks) |i| {
        const b_len = if (i + 1 < num_blocks) block_size else last_block_size;
        const c = try compressLz4Block(gpa, payload[pos .. pos + b_len]);
        try comp_blocks.append(gpa, c);
        try testWriteHeaderWord(&all_raw, gpa, header_type, endian, c.len);
        pos += b_len;
    }

    for (comp_blocks.items) |b| try all_raw.appendSlice(gpa, b);
    const b64 = try gpa.alloc(u8, std.base64.standard.Encoder.calcSize(all_raw.items.len));
    _ = std.base64.standard.Encoder.encode(b64, all_raw.items);
    return b64;
}

test "parseVtuXml ascii UnstructuredGrid with points, cells, and PointData scalar" {
    const gpa = std.testing.allocator;
    const xml =
        \\<?xml version="1.0"?>
        \\<!-- sample vtu -->
        \\<VTKFile type="UnstructuredGrid" version="0.1" byte_order="LittleEndian">
        \\  <UnstructuredGrid>
        \\    <Piece NumberOfPoints="5" NumberOfCells="2">
        \\      <PointData Scalars="temperature">
        \\        <DataArray type="Float32" Name="velocity" NumberOfComponents="3" format="ascii">
        \\          0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
        \\        </DataArray>
        \\        <DataArray type="Float32" Name="temperature" format="ascii">
        \\          10.5 20.0 30.25 40.5 50.75
        \\        </DataArray>
        \\      </PointData>
        \\      <CellData>
        \\        <DataArray type="Int32" Name="cell_id" format="ascii">1 2</DataArray>
        \\      </CellData>
        \\      <Points>
        \\        <DataArray type="Float32" Name="Points" NumberOfComponents="3" format="ascii">
        \\          0 0 0  1 0 0  0 1 0  0 0 1  1 1 0
        \\        </DataArray>
        \\      </Points>
        \\      <Cells>
        \\        <DataArray type="Int32" Name="connectivity" format="ascii">
        \\          0 1 2 3   1 4 2
        \\        </DataArray>
        \\        <DataArray type="Int32" Name="offsets" format="ascii">
        \\          4 7
        \\        </DataArray>
        \\        <DataArray type="UInt8" Name="types" format="ascii">
        \\          10 5
        \\        </DataArray>
        \\      </Cells>
        \\    </Piece>
        \\  </UnstructuredGrid>
        \\</VTKFile>
    ;

    var mesh = try parseVtuXml(gpa, xml);
    defer mesh.deinit(gpa);

    try std.testing.expectEqual(@as(usize, 5), mesh.vertexCount());
    try std.testing.expectEqual(@as(usize, 2), mesh.cellCount());
    try std.testing.expect(mesh.has_scalar);

    try std.testing.expectEqualSlices(f32, &.{ 0, 1, 0, 0, 1 }, mesh.xs());
    try std.testing.expectEqualSlices(f32, &.{ 0, 0, 1, 0, 1 }, mesh.ys());
    try std.testing.expectEqualSlices(f32, &.{ 0, 0, 0, 1, 0 }, mesh.zs());
    try std.testing.expectEqualSlices(f32, &.{ 10.5, 20.0, 30.25, 40.5, 50.75 }, mesh.scalars());

    try std.testing.expectEqual(soa.CellType.tetra, mesh.cell_types.items[0]);
    try std.testing.expectEqual(soa.CellType.triangle, mesh.cell_types.items[1]);
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 2, 3 }, mesh.cellIndices(0));
    try std.testing.expectEqualSlices(u32, &.{ 1, 4, 2 }, mesh.cellIndices(1));
}

test "parseVtuXml binary with vtkZLibDataCompressor and BigEndian UInt64 headers" {
    const gpa = std.testing.allocator;

    const pts = [_]f64{ 0.0, 0.0, 0.0, 2.0, 0.0, 0.0, 0.0, 3.0, 0.0 };
    const conn = [_]i64{ 0, 1, 2 };
    const offs = [_]i32{3};
    const types = [_]u8{5};
    const scal = [_]f32{ -1.5, 0.0, 2.5 };

    var pts_bytes: [pts.len * 8]u8 = undefined;
    for (pts, 0..) |v, i| std.mem.writeInt(u64, pts_bytes[i * 8 ..][0..8], @bitCast(v), .big);

    var conn_bytes: [conn.len * 8]u8 = undefined;
    for (conn, 0..) |v, i| std.mem.writeInt(i64, conn_bytes[i * 8 ..][0..8], v, .big);

    var offs_bytes: [offs.len * 4]u8 = undefined;
    for (offs, 0..) |v, i| std.mem.writeInt(i32, offs_bytes[i * 4 ..][0..4], v, .big);

    var scal_bytes: [scal.len * 4]u8 = undefined;
    for (scal, 0..) |v, i| std.mem.writeInt(u32, scal_bytes[i * 4 ..][0..4], @bitCast(v), .big);

    // Mix single-part and 2-part concatenated Base64 blocks + multi-block chunking.
    const pts_b64 = try testEncodeVtkZlibBase64(gpa, &pts_bytes, 32, .uint64, .big, true);
    defer gpa.free(pts_b64);
    const conn_b64 = try testEncodeVtkZlibBase64(gpa, &conn_bytes, 16, .uint64, .big, false);
    defer gpa.free(conn_b64);
    const offs_b64 = try testEncodeVtkZlibBase64(gpa, &offs_bytes, 32, .uint64, .big, true);
    defer gpa.free(offs_b64);
    const types_b64 = try testEncodeVtkZlibBase64(gpa, &types, 32, .uint64, .big, false);
    defer gpa.free(types_b64);
    const scal_b64 = try testEncodeVtkZlibBase64(gpa, &scal_bytes, 8, .uint64, .big, true);
    defer gpa.free(scal_b64);

    const xml = try std.fmt.allocPrint(gpa,
        \\<VTKFile type="UnstructuredGrid" byte_order="BigEndian" header_type="UInt64" compressor="vtkZLibDataCompressor">
        \\  <UnstructuredGrid>
        \\    <Piece NumberOfPoints="3" NumberOfCells="1">
        \\      <PointData>
        \\        <DataArray type="Float32" Name="p" format="binary">{s}</DataArray>
        \\      </PointData>
        \\      <Points>
        \\        <DataArray type="Float64" NumberOfComponents="3" format="binary">{s}</DataArray>
        \\      </Points>
        \\      <Cells>
        \\        <DataArray type="Int64" Name="connectivity" format="binary">{s}</DataArray>
        \\        <DataArray type="Int32" Name="offsets" format="binary">{s}</DataArray>
        \\        <DataArray type="UInt8" Name="types" format="binary">{s}</DataArray>
        \\      </Cells>
        \\    </Piece>
        \\  </UnstructuredGrid>
        \\</VTKFile>
    , .{ scal_b64, pts_b64, conn_b64, offs_b64, types_b64 });
    defer gpa.free(xml);

    var mesh = try parseVtuXml(gpa, xml);
    defer mesh.deinit(gpa);

    try std.testing.expectEqual(@as(usize, 3), mesh.vertexCount());
    try std.testing.expectEqual(@as(usize, 1), mesh.cellCount());
    try std.testing.expect(mesh.has_scalar);
    try std.testing.expectEqualSlices(f32, &.{ 0.0, 2.0, 0.0 }, mesh.xs());
    try std.testing.expectEqualSlices(f32, &.{ 0.0, 0.0, 3.0 }, mesh.ys());
    try std.testing.expectEqualSlices(f32, &.{ -1.5, 0.0, 2.5 }, mesh.scalars());
    try std.testing.expectEqual(soa.CellType.triangle, mesh.cell_types.items[0]);
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 2 }, mesh.cellIndices(0));
}

test "parseVtuXml appended with vtkLZ4DataCompressor and two-part uncompressed binary" {
    const gpa = std.testing.allocator;

    const pts = [_]f32{ 0, 0, 0, 1, 0, 0, 1, 1, 0, 0, 1, 0 };
    const conn = [_]u32{ 0, 1, 2, 3 };
    const offs = [_]u32{4};
    const types = [_]u8{9}; // quad
    const scal = [_]f32{ 1, 2, 3, 4 };

    var pts_bytes: [pts.len * 4]u8 = undefined;
    for (pts, 0..) |v, i| std.mem.writeInt(u32, pts_bytes[i * 4 ..][0..4], @bitCast(v), .little);
    var conn_bytes: [conn.len * 4]u8 = undefined;
    for (conn, 0..) |v, i| std.mem.writeInt(u32, conn_bytes[i * 4 ..][0..4], v, .little);
    var offs_bytes: [offs.len * 4]u8 = undefined;
    for (offs, 0..) |v, i| std.mem.writeInt(u32, offs_bytes[i * 4 ..][0..4], v, .little);
    var scal_bytes: [scal.len * 4]u8 = undefined;
    for (scal, 0..) |v, i| std.mem.writeInt(u32, scal_bytes[i * 4 ..][0..4], @bitCast(v), .little);

    const pts_b64 = try testEncodeVtkLz4Base64(gpa, &pts_bytes, 24, .uint32, .little);
    defer gpa.free(pts_b64);
    const conn_b64 = try testEncodeVtkLz4Base64(gpa, &conn_bytes, 64, .uint32, .little);
    defer gpa.free(conn_b64);
    const offs_b64 = try testEncodeVtkLz4Base64(gpa, &offs_bytes, 64, .uint32, .little);
    defer gpa.free(offs_b64);
    const types_b64 = try testEncodeVtkLz4Base64(gpa, &types, 64, .uint32, .little);
    defer gpa.free(types_b64);
    const scal_b64 = try testEncodeVtkLz4Base64(gpa, &scal_bytes, 64, .uint32, .little);
    defer gpa.free(scal_b64);

    const off_pts: usize = 0;
    const off_conn: usize = off_pts + pts_b64.len;
    const off_offs: usize = off_conn + conn_b64.len;
    const off_types: usize = off_offs + offs_b64.len;
    const off_scal: usize = off_types + types_b64.len;

    const xml = try std.fmt.allocPrint(gpa,
        \\<VTKFile type="UnstructuredGrid" byte_order="LittleEndian" header_type="UInt32" compressor="vtkLZ4DataCompressor">
        \\  <UnstructuredGrid>
        \\    <Piece NumberOfPoints="4" NumberOfCells="1">
        \\      <PointData>
        \\        <DataArray type="Float32" Name="val" format="appended" offset="{d}"/>
        \\      </PointData>
        \\      <Points>
        \\        <DataArray type="Float32" NumberOfComponents="3" format="appended" offset="{d}"/>
        \\      </Points>
        \\      <Cells>
        \\        <DataArray type="UInt32" Name="connectivity" format="appended" offset="{d}"/>
        \\        <DataArray type="UInt32" Name="offsets" format="appended" offset="{d}"/>
        \\        <DataArray type="UInt8" Name="types" format="appended" offset="{d}"/>
        \\      </Cells>
        \\    </Piece>
        \\  </UnstructuredGrid>
        \\  <AppendedData encoding="base64">
        \\    _{s}{s}{s}{s}{s}
        \\  </AppendedData>
        \\</VTKFile>
    , .{ off_scal, off_pts, off_conn, off_offs, off_types, pts_b64, conn_b64, offs_b64, types_b64, scal_b64 });
    defer gpa.free(xml);

    var mesh = try parseVtuXml(gpa, xml);
    defer mesh.deinit(gpa);

    try std.testing.expectEqual(@as(usize, 4), mesh.vertexCount());
    try std.testing.expectEqual(@as(usize, 1), mesh.cellCount());
    try std.testing.expect(mesh.has_scalar);
    try std.testing.expectEqual(soa.CellType.quad, mesh.cell_types.items[0]);
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 2, 3 }, mesh.cellIndices(0));
    try std.testing.expectEqualSlices(f32, &.{ 1, 2, 3, 4 }, mesh.scalars());

    // Also test 2-part uncompressed Base64 (header Base64 concatenated with payload Base64).
    var hdr: [4]u8 = undefined;
    std.mem.writeInt(u32, &hdr, 3, .little); // 3 bytes for 3 uint8 scalars
    var hdr_b64: [8]u8 = undefined;
    _ = std.base64.standard.Encoder.encode(&hdr_b64, &hdr);
    const pay = [_]u8{ 7, 8, 9 };
    var pay_b64: [4]u8 = undefined;
    _ = std.base64.standard.Encoder.encode(&pay_b64, &pay);

    const xml2 = try std.fmt.allocPrint(gpa,
        \\<VTKFile type="UnstructuredGrid">
        \\  <UnstructuredGrid>
        \\    <Piece NumberOfPoints="3" NumberOfCells="0">
        \\      <PointData>
        \\        <DataArray type="UInt8" format="binary">{s}{s}</DataArray>
        \\      </PointData>
        \\      <Points>
        \\        <DataArray type="Int8" NumberOfComponents="3" format="ascii">0 0 0 1 0 0 0 1 0</DataArray>
        \\      </Points>
        \\      <Cells/>
        \\    </Piece>
        \\  </UnstructuredGrid>
        \\</VTKFile>
    , .{ hdr_b64, pay_b64 });
    defer gpa.free(xml2);

    var mesh2 = try parseVtuXml(gpa, xml2);
    defer mesh2.deinit(gpa);
    try std.testing.expectEqualSlices(f32, &.{ 7, 8, 9 }, mesh2.scalars());
}

test "LZ4 block codec round-trip and edge cases" {
    const gpa = std.testing.allocator;

    // Empty input.
    {
        const comp = try compressLz4Block(gpa, "");
        defer gpa.free(comp);
        var out: [0]u8 = undefined;
        try std.testing.expectEqual(@as(usize, 0), try decompressLz4Block(comp, &out));
    }

    // Short (< 12 bytes), RLE-like repeating, and longer repetitive text.
    const samples = [_][]const u8{
        "A",
        "hello world",
        "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
        "ABCDABCDABCDABCDABCDABCDABCDABCDABCDABCDABCDABCDABCDABCD12345",
    };

    for (samples) |sample| {
        const comp = try compressLz4Block(gpa, sample);
        defer gpa.free(comp);

        const out = try gpa.alloc(u8, sample.len);
        defer gpa.free(out);
        const n = try decompressLz4Block(comp, out);
        try std.testing.expectEqual(sample.len, n);
        try std.testing.expectEqualSlices(u8, sample, out);
    }

    // Malformed LZ4 inputs must fail cleanly.
    var dst: [32]u8 = undefined;
    try std.testing.expectError(error.DecompressionFailed, decompressLz4Block(&.{}, &dst));
    // Zero offset match.
    try std.testing.expectError(error.DecompressionFailed, decompressLz4Block(&.{ 0x10, 'A', 0x00, 0x00 }, &dst));
    // Offset > out_pos.
    try std.testing.expectError(error.DecompressionFailed, decompressLz4Block(&.{ 0x10, 'A', 0x02, 0x00 }, &dst));
    // Truncated extended literal length.
    try std.testing.expectError(error.DecompressionFailed, decompressLz4Block(&.{0xf0}, &dst));
    // Literal exceeds src.
    try std.testing.expectError(error.DecompressionFailed, decompressLz4Block(&.{ 0x50, 'A', 'B' }, &dst));
    // Output buffer too small.
    var tiny: [2]u8 = undefined;
    try std.testing.expectError(error.DecompressedTooLarge, decompressLz4Block(&.{ 0x30, 'A', 'B', 'C' }, &tiny));
}

test "parseVtuXml rejects malformed, truncated, zip-bomb, and invalid-topology inputs cleanly" {
    const gpa = std.testing.allocator;

    // Unsupported file type.
    try std.testing.expectError(error.UnsupportedFileType, parseVtuXml(gpa,
        \\<VTKFile type="PolyData"><PolyData/></VTKFile>
    ));

    // Unsupported compressor.
    try std.testing.expectError(error.UnsupportedCompressor, parseVtuXml(gpa,
        \\<VTKFile type="UnstructuredGrid" compressor="vtkLZMADataCompressor"><UnstructuredGrid><Piece NumberOfPoints="0" NumberOfCells="0"/></UnstructuredGrid></VTKFile>
    ));

    // Zip-bomb: huge compressed header claiming > 128 MiB decompressed output.
    {
        var hdr: [16]u8 = undefined;
        std.mem.writeInt(u32, hdr[0..4], 10000, .little); // num_blocks
        std.mem.writeInt(u32, hdr[4..8], 65536, .little); // block_size -> ~655 MB
        std.mem.writeInt(u32, hdr[8..12], 65536, .little); // last_block_size
        std.mem.writeInt(u32, hdr[12..16], 4, .little);
        var hdr_b64: [24]u8 = undefined;
        _ = std.base64.standard.Encoder.encode(&hdr_b64, &hdr);

        const bomb = try std.fmt.allocPrint(gpa,
            \\<VTKFile type="UnstructuredGrid" compressor="vtkZLibDataCompressor">
            \\  <UnstructuredGrid>
            \\    <Piece NumberOfPoints="1" NumberOfCells="0">
            \\      <Points><DataArray type="Float32" NumberOfComponents="3" format="binary">{s}</DataArray></Points>
            \\      <Cells/>
            \\    </Piece>
            \\  </UnstructuredGrid>
            \\</VTKFile>
        , .{hdr_b64});
        defer gpa.free(bomb);
        try std.testing.expectError(error.DecompressedTooLarge, parseVtuXml(gpa, bomb));
    }

    // Non-monotonic cell offset.
    try std.testing.expectError(error.InvalidCellOffset, parseVtuXml(gpa,
        \\<VTKFile type="UnstructuredGrid">
        \\  <UnstructuredGrid>
        \\    <Piece NumberOfPoints="4" NumberOfCells="2">
        \\      <Points><DataArray type="Float32" NumberOfComponents="3" format="ascii">0 0 0 1 0 0 0 1 0 0 0 1</DataArray></Points>
        \\      <Cells>
        \\        <DataArray type="Int32" Name="connectivity" format="ascii">0 1 2 3</DataArray>
        \\        <DataArray type="Int32" Name="offsets" format="ascii">3 2</DataArray>
        \\        <DataArray type="UInt8" Name="types" format="ascii">5 5</DataArray>
        \\      </Cells>
        \\    </Piece>
        \\  </UnstructuredGrid>
        \\</VTKFile>
    ));

    // Offset exceeding connectivity length.
    try std.testing.expectError(error.InvalidCellOffset, parseVtuXml(gpa,
        \\<VTKFile type="UnstructuredGrid">
        \\  <UnstructuredGrid>
        \\    <Piece NumberOfPoints="4" NumberOfCells="1">
        \\      <Points><DataArray type="Float32" NumberOfComponents="3" format="ascii">0 0 0 1 0 0 0 1 0 0 0 1</DataArray></Points>
        \\      <Cells>
        \\        <DataArray type="Int32" Name="connectivity" format="ascii">0 1 2</DataArray>
        \\        <DataArray type="Int32" Name="offsets" format="ascii">4</DataArray>
        \\        <DataArray type="UInt8" Name="types" format="ascii">10</DataArray>
        \\      </Cells>
        \\    </Piece>
        \\  </UnstructuredGrid>
        \\</VTKFile>
    ));

    // Out-of-bounds cell connectivity index.
    try std.testing.expectError(error.InvalidCellIndex, parseVtuXml(gpa,
        \\<VTKFile type="UnstructuredGrid">
        \\  <UnstructuredGrid>
        \\    <Piece NumberOfPoints="3" NumberOfCells="1">
        \\      <Points><DataArray type="Float32" NumberOfComponents="3" format="ascii">0 0 0 1 0 0 0 1 0</DataArray></Points>
        \\      <Cells>
        \\        <DataArray type="Int32" Name="connectivity" format="ascii">0 1 99</DataArray>
        \\        <DataArray type="Int32" Name="offsets" format="ascii">3</DataArray>
        \\        <DataArray type="UInt8" Name="types" format="ascii">5</DataArray>
        \\      </Cells>
        \\    </Piece>
        \\  </UnstructuredGrid>
        \\</VTKFile>
    ));

    // Truncated XML.
    try std.testing.expectError(error.InvalidXml, parseVtuXml(gpa, "<VTKFile type=\"UnstructuredGrid\"><UnstructuredGrid>"));

    // Invalid mid-stream Base64 padding.
    try std.testing.expectError(error.TruncatedData, parseVtuXml(gpa,
        \\<VTKFile type="UnstructuredGrid">
        \\  <UnstructuredGrid>
        \\    <Piece NumberOfPoints="1" NumberOfCells="0">
        \\      <Points><DataArray type="Float32" NumberOfComponents="3" format="binary">AA==AAAA</DataArray></Points>
        \\      <Cells/>
        \\    </Piece>
        \\  </UnstructuredGrid>
        \\</VTKFile>
    ));
}

fn fuzzVtuXml(_: void, smith: *std.testing.Smith) !void {
    var buf: [4096]u8 = undefined;
    const len = smith.slice(&buf);
    var mesh = parseVtuXml(std.testing.allocator, buf[0..len]) catch return;
    mesh.deinit(std.testing.allocator);
}

fn fuzzLz4(_: void, smith: *std.testing.Smith) !void {
    var buf: [2048]u8 = undefined;
    const len = smith.slice(&buf);
    var dst: [4096]u8 = undefined;
    _ = decompressLz4Block(buf[0..len], &dst) catch {};
}

test "fuzz vtu xml parser" {
    try std.testing.fuzz({}, fuzzVtuXml, .{});
}

test "fuzz lz4 block" {
    try std.testing.fuzz({}, fuzzLz4, .{});
}

fn testEncodeUncompressedBase64(gpa: std.mem.Allocator, payload: []const u8) ![]u8 {
    var all_raw: std.ArrayList(u8) = .empty;
    defer all_raw.deinit(gpa);
    try testWriteHeaderWord(&all_raw, gpa, .uint32, .little, payload.len);
    try all_raw.appendSlice(gpa, payload);
    const b64 = try gpa.alloc(u8, std.base64.standard.Encoder.calcSize(all_raw.items.len));
    _ = std.base64.standard.Encoder.encode(b64, all_raw.items);
    return b64;
}

/// Single-block `vtkZLibDataCompressor` stream with `UInt32` little-endian headers, as raw bytes.
fn testEncodeVtkZlibRaw(gpa: std.mem.Allocator, payload: []const u8) ![]u8 {
    const comp = try testCompressZlib(gpa, payload);
    defer gpa.free(comp);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try testWriteHeaderWord(&out, gpa, .uint32, .little, 1);
    try testWriteHeaderWord(&out, gpa, .uint32, .little, payload.len);
    try testWriteHeaderWord(&out, gpa, .uint32, .little, payload.len);
    try testWriteHeaderWord(&out, gpa, .uint32, .little, comp.len);
    try out.appendSlice(gpa, comp);
    return try out.toOwnedSlice(gpa);
}

fn testF32Bytes(comptime n: usize, values: [n]f32) [n * 4]u8 {
    var out: [n * 4]u8 = undefined;
    for (values, 0..) |v, i| std.mem.writeInt(u32, out[i * 4 ..][0..4], @bitCast(v), .little);
    return out;
}

/// Every prefix of a valid document must fail cleanly or parse without leaking.
fn testAllPrefixesClean(gpa: std.mem.Allocator, xml: []const u8) !void {
    for (0..xml.len) |n| {
        if (parseVtkXml(gpa, xml[0..n])) |parsed| {
            var r = parsed;
            r.deinit(gpa);
        } else |_| {}
    }
}

fn testFieldValues(mesh: *const soa.SoaMesh, domain: soa.ScalarDomain, name: []const u8) ![]const f32 {
    const idx = mesh.scalar_fields.findIndex(domain, name) orelse return error.TestUnexpectedResult;
    return mesh.scalar_fields.get(idx).?.values;
}

const test_vtp_ascii =
    \\<?xml version="1.0"?>
    \\<VTKFile type="PolyData" version="1.0" byte_order="LittleEndian">
    \\  <PolyData>
    \\    <FieldData>
    \\      <DataArray type="String" Name="label" NumberOfTuples="1" format="ascii">104 105 0</DataArray>
    \\      <DataArray type="Float64" Name="TimeValue" NumberOfTuples="1" format="ascii">2.5</DataArray>
    \\    </FieldData>
    \\    <Piece NumberOfPoints="4" NumberOfVerts="1" NumberOfLines="1" NumberOfStrips="0" NumberOfPolys="1">
    \\      <PointData Scalars="temperature">
    \\        <DataArray type="Float32" Name="velocity" NumberOfComponents="3" format="ascii">3 4 0  0 0 0  1 0 0  0 2 0</DataArray>
    \\        <DataArray type="Float32" Name="temperature" format="ascii">1 2 3 4</DataArray>
    \\      </PointData>
    \\      <CellData>
    \\        <DataArray type="Int32" Name="cell_id" format="ascii">10 20 30</DataArray>
    \\      </CellData>
    \\      <Points>
    \\        <DataArray type="Float32" NumberOfComponents="3" format="ascii">0 0 0 1 0 0 1 1 0 0 1 0</DataArray>
    \\      </Points>
    \\      <Polys>
    \\        <DataArray type="Int32" Name="connectivity" format="ascii">0 1 2 3</DataArray>
    \\        <DataArray type="Int32" Name="offsets" format="ascii">4</DataArray>
    \\      </Polys>
    \\      <Verts>
    \\        <DataArray type="Int64" Name="connectivity" format="ascii">3</DataArray>
    \\        <DataArray type="Int64" Name="offsets" format="ascii">1</DataArray>
    \\      </Verts>
    \\      <Lines>
    \\        <DataArray type="Int32" Name="connectivity" format="ascii">0 2</DataArray>
    \\        <DataArray type="Int32" Name="offsets" format="ascii">2</DataArray>
    \\      </Lines>
    \\      <Strips/>
    \\    </Piece>
    \\  </PolyData>
    \\</VTKFile>
;

test "parseVtkXml ascii PolyData orders cells Verts-Lines-Polys and reads TimeValue and CellData" {
    const gpa = std.testing.allocator;

    var result = try parseVtkXml(gpa, test_vtp_ascii);
    defer result.deinit(gpa);
    const mesh = &result.mesh;

    try std.testing.expectEqual(DatasetKind.poly_data, result.kind);
    try std.testing.expectEqual(@as(?f64, 2.5), result.time_value);
    try std.testing.expectEqual(@as(usize, 4), mesh.vertexCount());
    try std.testing.expectEqual(@as(usize, 3), mesh.cellCount());

    // File order is Polys, Verts, Lines; VTK cell ids are Verts, Lines, Polys.
    try std.testing.expectEqual(soa.CellType.vertex, mesh.cell_types.items[0]);
    try std.testing.expectEqual(soa.CellType.line, mesh.cell_types.items[1]);
    try std.testing.expectEqual(soa.CellType.quad, mesh.cell_types.items[2]);
    try std.testing.expectEqualSlices(u32, &.{3}, mesh.cellIndices(0));
    try std.testing.expectEqualSlices(u32, &.{ 0, 2 }, mesh.cellIndices(1));
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 2, 3 }, mesh.cellIndices(2));

    // Legacy active-scalar path still follows `Scalars="temperature"`.
    try std.testing.expect(mesh.has_scalar);
    try std.testing.expectEqualSlices(f32, &.{ 1, 2, 3, 4 }, mesh.scalars());

    try std.testing.expectEqual(@as(usize, 3), mesh.scalar_fields.fieldCount());
    try std.testing.expectEqualSlices(f32, &.{ 5, 0, 1, 2 }, try testFieldValues(mesh, .point, "velocity_mag"));
    try std.testing.expectEqualSlices(f32, &.{ 1, 2, 3, 4 }, try testFieldValues(mesh, .point, "temperature"));
    try std.testing.expectEqualSlices(f32, &.{ 10, 20, 30 }, try testFieldValues(mesh, .cell, "cell_id"));

    try testAllPrefixesClean(gpa, test_vtp_ascii);
}

test "parseVtkXml ImageData with Extent offset, LZ4 binary PointData, and ascii CellData" {
    const gpa = std.testing.allocator;

    const density = testF32Bytes(6, .{ 0, 1, 2, 3, 4, 5 });
    const density_b64 = try testEncodeVtkLz4Base64(gpa, &density, 16, .uint32, .little);
    defer gpa.free(density_b64);

    const xml = try std.fmt.allocPrint(gpa,
        \\<VTKFile type="ImageData" byte_order="LittleEndian" header_type="UInt32" compressor="vtkLZ4DataCompressor">
        \\  <ImageData WholeExtent="1 3 0 1 0 0" Origin="1 2 3" Spacing="0.5 1 1" Direction="1 0 0 0 1 0 0 0 1">
        \\    <Piece Extent="1 3 0 1 0 0">
        \\      <PointData Scalars="density">
        \\        <DataArray type="Float32" Name="density" format="binary">{s}</DataArray>
        \\      </PointData>
        \\      <CellData>
        \\        <DataArray type="Float64" Name="area" format="ascii">0.5 0.25</DataArray>
        \\      </CellData>
        \\    </Piece>
        \\  </ImageData>
        \\</VTKFile>
    , .{density_b64});
    defer gpa.free(xml);

    var result = try parseVtkXml(gpa, xml);
    defer result.deinit(gpa);
    const mesh = &result.mesh;

    try std.testing.expectEqual(DatasetKind.image_data, result.kind);
    try std.testing.expectEqual(@as(?f64, null), result.time_value);
    try std.testing.expectEqual(@as(usize, 6), mesh.vertexCount());
    try std.testing.expectEqual(@as(usize, 2), mesh.cellCount());
    try std.testing.expectEqualSlices(f32, &.{ 1.5, 2, 2.5, 1.5, 2, 2.5 }, mesh.xs());
    try std.testing.expectEqualSlices(f32, &.{ 2, 2, 2, 3, 3, 3 }, mesh.ys());
    try std.testing.expectEqualSlices(f32, &.{ 3, 3, 3, 3, 3, 3 }, mesh.zs());
    try std.testing.expectEqual(soa.CellType.quad, mesh.cell_types.items[0]);
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 4, 3 }, mesh.cellIndices(0));

    try std.testing.expectEqualSlices(f32, &.{ 0, 1, 2, 3, 4, 5 }, mesh.scalars());
    try std.testing.expectEqualSlices(f32, &.{ 0, 1, 2, 3, 4, 5 }, try testFieldValues(mesh, .point, "density"));
    try std.testing.expectEqualSlices(f32, &.{ 0.5, 0.25 }, try testFieldValues(mesh, .cell, "area"));
}

test "013 FR-025: a Float32 TimeValue is kept as Float32, so 0.1 shows as 0.1; a Float64 one is as before" {
    const gpa = std.testing.allocator;
    for ([_]bool{ true, false }) |is_f32| {
        errdefer std.debug.print("  ^ Float32 {}\n", .{is_f32});
        var time_bytes: [8]u8 = undefined;
        const time_len: usize = if (is_f32) 4 else 8;
        if (is_f32) {
            std.mem.writeInt(u32, time_bytes[0..4], @bitCast(@as(f32, 0.1)), .little);
        } else {
            std.mem.writeInt(u64, &time_bytes, @bitCast(@as(f64, 0.1)), .little);
        }
        const time_b64 = try testEncodeUncompressedBase64(gpa, time_bytes[0..time_len]);
        defer gpa.free(time_b64);
        const xml = try std.fmt.allocPrint(gpa,
            \\<VTKFile type="UnstructuredGrid" byte_order="LittleEndian">
            \\  <UnstructuredGrid>
            \\    <FieldData>
            \\      <DataArray type="{s}" Name="TimeValue" NumberOfTuples="1" format="binary">{s}</DataArray>
            \\    </FieldData>
            \\    <Piece NumberOfPoints="1" NumberOfCells="1">
            \\      <Points><DataArray type="Float32" NumberOfComponents="3" format="ascii">0 0 0</DataArray></Points>
            \\      <Cells>
            \\        <DataArray type="Int32" Name="connectivity" format="ascii">0</DataArray>
            \\        <DataArray type="Int32" Name="offsets" format="ascii">1</DataArray>
            \\        <DataArray type="UInt8" Name="types" format="ascii">1</DataArray>
            \\      </Cells>
            \\    </Piece>
            \\  </UnstructuredGrid>
            \\</VTKFile>
        , .{ if (is_f32) "Float32" else "Float64", time_b64 });
        defer gpa.free(xml);

        var result = try parseVtkXml(gpa, xml);
        defer result.deinit(gpa);
        try std.testing.expectEqual(is_f32, result.time_float32);
        var buf: [32]u8 = undefined;
        const shown = if (result.time_float32)
            try std.fmt.bufPrint(&buf, "{d}", .{@as(f32, @floatCast(result.time_value.?))})
        else
            try std.fmt.bufPrint(&buf, "{d}", .{result.time_value.?});
        try std.testing.expectEqualStrings("0.1", shown);
        if (is_f32) {
            // The widened value is the f32 exactly (not 0.1 as f64).
            try std.testing.expectEqual(@as(f64, @as(f32, 0.1)), result.time_value.?);
        } else {
            try std.testing.expectEqual(@as(f64, 0.1), result.time_value.?);
        }
    }
    // Ascii Float32 is read from the text as f64, so it shows as written.
    var ascii = try parseVtkXml(gpa,
        \\<VTKFile type="UnstructuredGrid">
        \\  <UnstructuredGrid>
        \\    <FieldData>
        \\      <DataArray type="Float32" Name="TIME" NumberOfTuples="1" format="ascii">0.1</DataArray>
        \\    </FieldData>
        \\    <Piece NumberOfPoints="1" NumberOfCells="1">
        \\      <Points><DataArray type="Float32" NumberOfComponents="3" format="ascii">0 0 0</DataArray></Points>
        \\      <Cells>
        \\        <DataArray type="Int32" Name="connectivity" format="ascii">0</DataArray>
        \\        <DataArray type="Int32" Name="offsets" format="ascii">1</DataArray>
        \\        <DataArray type="UInt8" Name="types" format="ascii">1</DataArray>
        \\      </Cells>
        \\    </Piece>
        \\  </UnstructuredGrid>
        \\</VTKFile>
    );
    defer ascii.deinit(gpa);
    try std.testing.expect(!ascii.time_float32);
    try std.testing.expectEqual(@as(f64, 0.1), ascii.time_value.?);
}

test "parseVtkXml StructuredGrid with Base64 binary Points, CellData, and piece-level TIME" {
    const gpa = std.testing.allocator;

    const pts = testF32Bytes(24, .{
        0, 0, 0, 1, 0, 0, 0, 1, 0, 1, 1, 0,
        0, 0, 1, 1, 0, 1, 0, 1, 1, 1, 1, 1,
    });
    const pts_b64 = try testEncodeUncompressedBase64(gpa, &pts);
    defer gpa.free(pts_b64);
    const vol = testF32Bytes(1, .{7});
    const vol_b64 = try testEncodeUncompressedBase64(gpa, &vol);
    defer gpa.free(vol_b64);
    var time_bytes: [8]u8 = undefined;
    std.mem.writeInt(u64, &time_bytes, @bitCast(@as(f64, 0.125)), .little);
    const time_b64 = try testEncodeUncompressedBase64(gpa, &time_bytes);
    defer gpa.free(time_b64);

    const xml = try std.fmt.allocPrint(gpa,
        \\<VTKFile type="StructuredGrid" byte_order="LittleEndian">
        \\  <StructuredGrid WholeExtent="0 1 0 1 0 1">
        \\    <Piece Extent="0 1 0 1 0 1">
        \\      <FieldData>
        \\        <DataArray type="Float64" Name="TIME" NumberOfTuples="1" format="binary">{s}</DataArray>
        \\      </FieldData>
        \\      <CellData>
        \\        <DataArray type="Float32" Name="vol" format="binary">{s}</DataArray>
        \\      </CellData>
        \\      <Points>
        \\        <DataArray type="Float32" NumberOfComponents="3" format="binary">{s}</DataArray>
        \\      </Points>
        \\    </Piece>
        \\  </StructuredGrid>
        \\</VTKFile>
    , .{ time_b64, vol_b64, pts_b64 });
    defer gpa.free(xml);

    var result = try parseVtkXml(gpa, xml);
    defer result.deinit(gpa);
    const mesh = &result.mesh;

    try std.testing.expectEqual(DatasetKind.structured_grid, result.kind);
    try std.testing.expectEqual(@as(?f64, 0.125), result.time_value);
    try std.testing.expectEqual(@as(usize, 8), mesh.vertexCount());
    try std.testing.expectEqual(@as(usize, 1), mesh.cellCount());
    try std.testing.expectEqual(soa.CellType.hexahedron, mesh.cell_types.items[0]);
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 3, 2, 4, 5, 7, 6 }, mesh.cellIndices(0));
    try std.testing.expectEqualSlices(f32, &.{ 0, 0, 0, 0, 1, 1, 1, 1 }, mesh.zs());
    try std.testing.expect(!mesh.has_scalar);
    try std.testing.expectEqualSlices(f32, &.{7}, try testFieldValues(mesh, .cell, "vol"));

    // Point count must match the Extent.
    const short_pts_b64 = try testEncodeUncompressedBase64(gpa, pts[0..12]);
    defer gpa.free(short_pts_b64);
    const bad = try std.fmt.allocPrint(gpa,
        \\<VTKFile type="StructuredGrid"><StructuredGrid WholeExtent="0 1 0 1 0 1"><Piece Extent="0 1 0 1 0 1">
        \\<Points><DataArray type="Float32" NumberOfComponents="3" format="binary">{s}</DataArray></Points>
        \\</Piece></StructuredGrid></VTKFile>
    , .{short_pts_b64});
    defer gpa.free(bad);
    try std.testing.expectError(error.InvalidDataLength, parseVtkXml(gpa, bad));
}

test "parseVtkXml RectilinearGrid with raw appended zlib-compressed Coordinates and PointData" {
    const gpa = std.testing.allocator;

    const x = testF32Bytes(3, .{ 0, 1, 3 });
    const y = testF32Bytes(2, .{ 0, 2 });
    const z = testF32Bytes(1, .{5});
    const phi = testF32Bytes(6, .{ 1, 2, 3, 4, 5, 6 });

    const x_raw = try testEncodeVtkZlibRaw(gpa, &x);
    defer gpa.free(x_raw);
    const y_raw = try testEncodeVtkZlibRaw(gpa, &y);
    defer gpa.free(y_raw);
    const z_raw = try testEncodeVtkZlibRaw(gpa, &z);
    defer gpa.free(z_raw);
    const phi_raw = try testEncodeVtkZlibRaw(gpa, &phi);
    defer gpa.free(phi_raw);

    const off_x: usize = 0;
    const off_y = off_x + x_raw.len;
    const off_z = off_y + y_raw.len;
    const off_phi = off_z + z_raw.len;

    const xml = try std.fmt.allocPrint(gpa,
        \\<VTKFile type="RectilinearGrid" byte_order="LittleEndian" header_type="UInt32" compressor="vtkZLibDataCompressor">
        \\  <RectilinearGrid WholeExtent="0 2 0 1 0 0">
        \\    <Piece Extent="0 2 0 1 0 0">
        \\      <PointData>
        \\        <DataArray type="Float32" Name="phi" format="appended" offset="{d}"/>
        \\      </PointData>
        \\      <Coordinates>
        \\        <DataArray type="Float32" Name="x_coordinates" format="appended" offset="{d}"/>
        \\        <DataArray type="Float32" Name="y_coordinates" format="appended" offset="{d}"/>
        \\        <DataArray type="Float32" Name="z_coordinates" format="appended" offset="{d}"/>
        \\      </Coordinates>
        \\    </Piece>
        \\  </RectilinearGrid>
        \\  <AppendedData encoding="raw">
        \\   _{s}{s}{s}{s}
        \\  </AppendedData>
        \\</VTKFile>
    , .{ off_phi, off_x, off_y, off_z, x_raw, y_raw, z_raw, phi_raw });
    defer gpa.free(xml);

    var result = try parseVtkXml(gpa, xml);
    defer result.deinit(gpa);
    const mesh = &result.mesh;

    try std.testing.expectEqual(DatasetKind.rectilinear_grid, result.kind);
    try std.testing.expectEqual(@as(usize, 6), mesh.vertexCount());
    try std.testing.expectEqual(@as(usize, 2), mesh.cellCount());
    try std.testing.expectEqualSlices(f32, &.{ 0, 1, 3, 0, 1, 3 }, mesh.xs());
    try std.testing.expectEqualSlices(f32, &.{ 0, 0, 0, 2, 2, 2 }, mesh.ys());
    try std.testing.expectEqualSlices(f32, &.{ 5, 5, 5, 5, 5, 5 }, mesh.zs());
    try std.testing.expectEqualSlices(f32, &.{ 1, 2, 3, 4, 5, 6 }, mesh.scalars());
    try std.testing.expectEqualSlices(f32, &.{ 1, 2, 3, 4, 5, 6 }, try testFieldValues(mesh, .point, "phi"));

    try testAllPrefixesClean(gpa, xml);
}

test "parseVtkXml UnstructuredGrid registers PointData/CellData fields and keeps parseVtuXml strict" {
    const gpa = std.testing.allocator;
    const xml =
        \\<VTKFile type="UnstructuredGrid">
        \\  <UnstructuredGrid>
        \\    <FieldData>
        \\      <DataArray type="Float32" Name="timevalue" NumberOfTuples="2" format="ascii">4 9</DataArray>
        \\    </FieldData>
        \\    <Piece NumberOfPoints="3" NumberOfCells="1">
        \\      <PointData>
        \\        <DataArray type="Int16" format="ascii">-1 0 1</DataArray>
        \\        <DataArray type="String" Name="tag" format="ascii">97 0</DataArray>
        \\      </PointData>
        \\      <CellData>
        \\        <DataArray type="UInt16" Name="mat" format="ascii">3</DataArray>
        \\        <DataArray type="UInt16" Name="mat" format="ascii">4</DataArray>
        \\      </CellData>
        \\      <Points><DataArray type="Float32" NumberOfComponents="3" format="ascii">0 0 0 1 0 0 0 1 0</DataArray></Points>
        \\      <Cells>
        \\        <DataArray type="Int32" Name="connectivity" format="ascii">0 1 2</DataArray>
        \\        <DataArray type="Int32" Name="offsets" format="ascii">3</DataArray>
        \\        <DataArray type="UInt8" Name="types" format="ascii">5</DataArray>
        \\      </Cells>
        \\    </Piece>
        \\  </UnstructuredGrid>
        \\</VTKFile>
    ;

    var result = try parseVtkXml(gpa, xml);
    defer result.deinit(gpa);
    try std.testing.expectEqual(DatasetKind.unstructured_grid, result.kind);
    try std.testing.expectEqual(@as(?f64, 4), result.time_value);
    try std.testing.expectEqualSlices(f32, &.{ -1, 0, 1 }, result.mesh.scalars());
    // Unnamed array gets a generated name; the String array is skipped; the duplicate is dropped.
    try std.testing.expectEqual(@as(usize, 2), result.mesh.scalar_fields.fieldCount());
    try std.testing.expectEqualSlices(f32, &.{ -1, 0, 1 }, try testFieldValues(&result.mesh, .point, "point_array_0"));
    try std.testing.expectEqualSlices(f32, &.{3}, try testFieldValues(&result.mesh, .cell, "mat"));

    var mesh = try parseVtuXml(gpa, xml);
    defer mesh.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 2), mesh.scalar_fields.fieldCount());

    try std.testing.expectError(error.UnsupportedFileType, parseVtuXml(gpa, test_vtp_ascii));
}

test "parseVtkXml rejects malformed PolyData, structured extents, and raw appended data cleanly" {
    const gpa = std.testing.allocator;

    try std.testing.expectError(error.UnsupportedFileType, parseVtkXml(gpa,
        \\<VTKFile type="HyperTreeGrid"><HyperTreeGrid/></VTKFile>
    ));

    // Connectivity index out of range.
    try std.testing.expectError(error.InvalidCellIndex, parseVtkXml(gpa,
        \\<VTKFile type="PolyData"><PolyData><Piece NumberOfPoints="2" NumberOfLines="1">
        \\<Points><DataArray type="Float32" NumberOfComponents="3" format="ascii">0 0 0 1 0 0</DataArray></Points>
        \\<Lines><DataArray type="Int32" Name="connectivity" format="ascii">0 5</DataArray>
        \\<DataArray type="Int32" Name="offsets" format="ascii">2</DataArray></Lines>
        \\</Piece></PolyData></VTKFile>
    ));

    // Last offset does not consume all connectivity.
    try std.testing.expectError(error.InvalidDataLength, parseVtkXml(gpa,
        \\<VTKFile type="PolyData"><PolyData><Piece NumberOfPoints="3" NumberOfPolys="1">
        \\<Points><DataArray type="Float32" NumberOfComponents="3" format="ascii">0 0 0 1 0 0 0 1 0</DataArray></Points>
        \\<Polys><DataArray type="Int32" Name="connectivity" format="ascii">0 1 2 0</DataArray>
        \\<DataArray type="Int32" Name="offsets" format="ascii">3</DataArray></Polys>
        \\</Piece></PolyData></VTKFile>
    ));

    // Declared cells without topology arrays.
    try std.testing.expectError(error.InvalidXml, parseVtkXml(gpa,
        \\<VTKFile type="PolyData"><PolyData><Piece NumberOfPoints="0" NumberOfVerts="1"/></PolyData></VTKFile>
    ));

    // CellData length must match the cell count.
    try std.testing.expectError(error.InvalidDataLength, parseVtkXml(gpa,
        \\<VTKFile type="ImageData"><ImageData WholeExtent="0 1 0 1 0 0"><Piece Extent="0 1 0 1 0 0">
        \\<CellData><DataArray type="Float32" Name="c" format="ascii">1 2</DataArray></CellData>
        \\</Piece></ImageData></VTKFile>
    ));

    // Inverted, malformed, and oversized extents.
    try std.testing.expectError(error.InvalidXml, parseVtkXml(gpa,
        \\<VTKFile type="ImageData"><ImageData WholeExtent="0 -1 0 0 0 0"><Piece Extent="0 -1 0 0 0 0"/></ImageData></VTKFile>
    ));
    try std.testing.expectError(error.InvalidXml, parseVtkXml(gpa,
        \\<VTKFile type="ImageData"><ImageData WholeExtent="0 1 0"><Piece/></ImageData></VTKFile>
    ));
    try std.testing.expectError(error.DecompressedTooLarge, parseVtkXml(gpa,
        \\<VTKFile type="ImageData"><ImageData><Piece Extent="-9223372036854775808 9223372036854775807 0 0 0 0"/></ImageData></VTKFile>
    ));
    try std.testing.expectError(error.DecompressedTooLarge, parseVtkXml(gpa,
        \\<VTKFile type="ImageData"><ImageData><Piece Extent="0 9999 0 9999 0 9999"/></ImageData></VTKFile>
    ));

    // RectilinearGrid needs three Coordinates arrays whose lengths match the Extent.
    try std.testing.expectError(error.InvalidXml, parseVtkXml(gpa,
        \\<VTKFile type="RectilinearGrid"><RectilinearGrid><Piece Extent="0 1 0 0 0 0">
        \\<Coordinates><DataArray type="Float32" format="ascii">0 1</DataArray></Coordinates>
        \\</Piece></RectilinearGrid></VTKFile>
    ));
    try std.testing.expectError(error.InvalidDataLength, parseVtkXml(gpa,
        \\<VTKFile type="RectilinearGrid"><RectilinearGrid><Piece Extent="0 1 0 0 0 0">
        \\<Coordinates><DataArray type="Float32" format="ascii">0 1 2</DataArray>
        \\<DataArray type="Float32" format="ascii">0</DataArray>
        \\<DataArray type="Float32" format="ascii">0</DataArray></Coordinates>
        \\</Piece></RectilinearGrid></VTKFile>
    ));

    // StructuredGrid without Points.
    try std.testing.expectError(error.InvalidXml, parseVtkXml(gpa,
        \\<VTKFile type="StructuredGrid"><StructuredGrid><Piece Extent="0 0 0 0 0 0"/></StructuredGrid></VTKFile>
    ));

    // Raw appended data: missing `_`, unknown encoding, and offset past the end.
    try std.testing.expectError(error.InvalidXml, parseVtkXml(gpa,
        \\<VTKFile type="PolyData"><PolyData><Piece NumberOfPoints="0"/></PolyData>
        \\<AppendedData encoding="raw">xyz</AppendedData></VTKFile>
    ));
    try std.testing.expectError(error.UnsupportedFormat, parseVtkXml(gpa,
        \\<VTKFile type="PolyData"><PolyData><Piece NumberOfPoints="0"/></PolyData>
        \\<AppendedData encoding="hex">_</AppendedData></VTKFile>
    ));
    try std.testing.expectError(error.TruncatedData, parseVtkXml(gpa,
        \\<VTKFile type="PolyData"><PolyData><Piece NumberOfPoints="1">
        \\<Points><DataArray type="Float32" NumberOfComponents="3" format="appended" offset="0"/></Points>
        \\</Piece></PolyData>
        \\<AppendedData encoding="raw">_<</AppendedData></VTKFile>
    ));
}

test "DatasetKind maps extensions and XML type names" {
    try std.testing.expectEqual(@as(?DatasetKind, .unstructured_grid), DatasetKind.fromExtension("a/b/step_01.vtu"));
    try std.testing.expectEqual(@as(?DatasetKind, .poly_data), DatasetKind.fromExtension("SURF.VTP"));
    try std.testing.expectEqual(@as(?DatasetKind, .image_data), DatasetKind.fromExtension("img.vti"));
    try std.testing.expectEqual(@as(?DatasetKind, .structured_grid), DatasetKind.fromExtension("g.vts"));
    try std.testing.expectEqual(@as(?DatasetKind, .rectilinear_grid), DatasetKind.fromExtension("r.Vtr"));
    try std.testing.expectEqual(@as(?DatasetKind, null), DatasetKind.fromExtension("x.vtk"));
    try std.testing.expectEqual(@as(?DatasetKind, null), DatasetKind.fromExtension("vt"));
    for (DatasetKind.all) |kind| {
        try std.testing.expectEqual(@as(?DatasetKind, kind), DatasetKind.fromXmlTypeName(kind.xmlTypeName()));
    }
    try std.testing.expectEqual(@as(?DatasetKind, null), DatasetKind.fromXmlTypeName("Collection"));
}

/// Fuzz prefixes push random bytes past the `VTKFile` root into each dataset kind's `Piece`.
const fuzz_vtk_xml_prefixes = [_][]const u8{
    "",
    "<VTKFile type=\"UnstructuredGrid\"><UnstructuredGrid><Piece ",
    "<VTKFile type=\"PolyData\"><PolyData><Piece ",
    "<VTKFile type=\"ImageData\"><ImageData WholeExtent=\"0 1 0 1 0 0\"><Piece ",
    "<VTKFile type=\"StructuredGrid\"><StructuredGrid><Piece ",
    "<VTKFile type=\"RectilinearGrid\"><RectilinearGrid><Piece ",
    "<VTKFile type=\"PolyData\" compressor=\"vtkZLibDataCompressor\"><PolyData><Piece ",
    "<VTKFile type=\"ImageData\" compressor=\"vtkLZ4DataCompressor\"><ImageData><Piece ",
};

fn fuzzVtkXml(_: void, smith: *std.testing.Smith) !void {
    var input: [4096]u8 = undefined;
    const len = smith.slice(&input);
    if (len == 0) return;
    const prefix = fuzz_vtk_xml_prefixes[input[0] % fuzz_vtk_xml_prefixes.len];
    const body = input[1..len];

    var buf: [4096 + 128]u8 = undefined;
    @memcpy(buf[0..prefix.len], prefix);
    @memcpy(buf[prefix.len..][0..body.len], body);

    const gpa = std.testing.allocator;
    var result = parseVtkXml(gpa, buf[0 .. prefix.len + body.len]) catch return;
    result.deinit(gpa);
}

test "fuzz vtk xml parser across all dataset kinds" {
    try std.testing.fuzz({}, fuzzVtkXml, .{});
}

/// A one-point `.vtu` for the head tests (013 FR-034): the field array is
/// `field` (a whole `<FieldData>` block) placed before the piece, or after it
/// with `after_piece`; `appended` is the body of `<AppendedData>` or empty.
/// The piece's points are `points` (ascii).
fn test034VtuAlloc(gpa: std.mem.Allocator, field: []const u8, after_piece: bool, points: []const u8, appended: []const u8) ![]u8 {
    const piece = try std.fmt.allocPrint(gpa,
        \\    <Piece NumberOfPoints="1" NumberOfCells="1">
        \\      <Points><DataArray type="Float32" NumberOfComponents="3" format="ascii">{s}</DataArray></Points>
        \\      <Cells>
        \\        <DataArray type="Int32" Name="connectivity" format="ascii">0</DataArray>
        \\        <DataArray type="Int32" Name="offsets" format="ascii">1</DataArray>
        \\        <DataArray type="UInt8" Name="types" format="ascii">1</DataArray>
        \\      </Cells>
        \\    </Piece>
        \\
    , .{points});
    defer gpa.free(piece);
    return std.fmt.allocPrint(gpa,
        \\<?xml version="1.0"?>
        \\<VTKFile type="UnstructuredGrid" byte_order="LittleEndian" header_type="UInt32">
        \\  <UnstructuredGrid>
        \\{s}{s}{s}  </UnstructuredGrid>
        \\{s}</VTKFile>
        \\
    , .{
        if (after_piece) piece else field,
        if (after_piece) field else piece,
        "",
        appended,
    });
}

/// `<FieldData>` holding `TimeValue` as `t` in `type_name`, written `format`
/// (`ascii`, `binary`; `appended` puts it at offset 0 of the appended block,
/// which `appendedAlloc` writes).
fn test034FieldAlloc(gpa: std.mem.Allocator, type_name: []const u8, format: []const u8, t: f64) ![]u8 {
    const is_f32 = std.mem.eql(u8, type_name, "Float32");
    var raw: [12]u8 = undefined;
    const len: u32 = if (is_f32) 4 else 8;
    std.mem.writeInt(u32, raw[0..4], len, .little);
    if (is_f32) {
        std.mem.writeInt(u32, raw[4..8], @bitCast(@as(f32, @floatCast(t))), .little);
    } else {
        std.mem.writeInt(u64, raw[4..12], @bitCast(t), .little);
    }
    var b64: [16]u8 = undefined;
    var ascii_buf: [64]u8 = undefined;
    const body: []const u8 = if (std.mem.eql(u8, format, "ascii"))
        try std.fmt.bufPrint(&ascii_buf, "{d}", .{t})
    else if (std.mem.eql(u8, format, "binary"))
        std.base64.standard.Encoder.encode(&b64, raw[0 .. 4 + len])
    else
        "";
    const offset_attr: []const u8 = if (std.mem.eql(u8, format, "appended")) " offset=\"0\"" else "";
    return std.fmt.allocPrint(gpa,
        \\    <FieldData>
        \\      <DataArray type="Int32" Name="CYCLE" NumberOfTuples="1" format="ascii">7</DataArray>
        \\      <DataArray type="{s}" Name="TimeValue" NumberOfTuples="1" format="{s}"{s}>{s}</DataArray>
        \\    </FieldData>
        \\
    , .{ type_name, format, offset_attr, body });
}

/// `<AppendedData>` whose offset 0 holds `t` in `type_name`, `encoding` raw or base64.
fn test034AppendedAlloc(gpa: std.mem.Allocator, type_name: []const u8, raw_encoding: bool, t: f64) ![]u8 {
    const is_f32 = std.mem.eql(u8, type_name, "Float32");
    var raw: [12]u8 = undefined;
    const len: u32 = if (is_f32) 4 else 8;
    std.mem.writeInt(u32, raw[0..4], len, .little);
    if (is_f32) {
        std.mem.writeInt(u32, raw[4..8], @bitCast(@as(f32, @floatCast(t))), .little);
    } else {
        std.mem.writeInt(u64, raw[4..12], @bitCast(t), .little);
    }
    var b64: [16]u8 = undefined;
    const body = if (raw_encoding) raw[0 .. 4 + len] else std.base64.standard.Encoder.encode(&b64, raw[0 .. 4 + len]);
    return std.fmt.allocPrint(gpa, "  <AppendedData encoding=\"{s}\">\n   _{s}\n  </AppendedData>\n", .{ if (raw_encoding) "raw" else "base64", body });
}

test "013 FR-034: peekVtkXmlTime reads TimeValue from the head (ascii, binary, appended raw and base64; Float32 and Float64) as the whole parse does" {
    const gpa = std.testing.allocator;
    const Case = struct { format: []const u8, raw: bool = false };
    for ([_]Case{ .{ .format = "ascii" }, .{ .format = "binary" }, .{ .format = "appended", .raw = true }, .{ .format = "appended", .raw = false } }) |case| {
        for ([_][]const u8{ "Float32", "Float64" }) |type_name| {
            errdefer std.debug.print("FR-034 VTU {s} raw={} {s}\n", .{ case.format, case.raw, type_name });
            const field = try test034FieldAlloc(gpa, type_name, case.format, 0.1);
            defer gpa.free(field);
            const appended = if (std.mem.eql(u8, case.format, "appended")) try test034AppendedAlloc(gpa, type_name, case.raw, 0.1) else try gpa.dupe(u8, "");
            defer gpa.free(appended);
            const xml = try test034VtuAlloc(gpa, field, false, "0 0 0", appended);
            defer gpa.free(xml);
            const head = (try peekVtkXmlTime(gpa, xml)) orelse return error.TestNoHeadTime;
            var whole = try parseVtkXml(gpa, xml);
            defer whole.deinit(gpa);
            try std.testing.expectEqual(whole.time_value.?, head.value);
            try std.testing.expectEqual(whole.time_float32, head.float32);
        }
    }
}

test "013 FR-034: peekVtkXmlTime does not parse the mesh: a broken piece after the head still gives the time, the whole parse fails" {
    const gpa = std.testing.allocator;
    const field = try test034FieldAlloc(gpa, "Float64", "binary", 2.5);
    defer gpa.free(field);
    const xml = try test034VtuAlloc(gpa, field, false, "0 0", "");
    defer gpa.free(xml);
    try std.testing.expect(std.meta.isError(parseVtkXml(gpa, xml)));
    try std.testing.expectEqual(@as(f64, 2.5), (try peekVtkXmlTime(gpa, xml)).?.value);
}

test "013 FR-034: peekVtkXmlTime is unknown (null) for a time after the piece, no time, or a head cut before the time" {
    const gpa = std.testing.allocator;
    const field = try test034FieldAlloc(gpa, "Float64", "binary", 2.5);
    defer gpa.free(field);
    const after = try test034VtuAlloc(gpa, field, true, "0 0 0", "");
    defer gpa.free(after);
    // The whole parse finds it, the head does not.
    var whole = try parseVtkXml(gpa, after);
    defer whole.deinit(gpa);
    try std.testing.expectEqual(@as(?f64, 2.5), whole.time_value);
    try std.testing.expectEqual(@as(?HeadTime, null), try peekVtkXmlTime(gpa, after));

    const none = try test034VtuAlloc(gpa, "", false, "0 0 0", "");
    defer gpa.free(none);
    try std.testing.expectEqual(@as(?HeadTime, null), try peekVtkXmlTime(gpa, none));

    const before = try test034VtuAlloc(gpa, field, false, "0 0 0", "");
    defer gpa.free(before);
    const cut = std.mem.indexOf(u8, before, "TimeValue").?;
    try std.testing.expectEqual(@as(?HeadTime, null), try peekVtkXmlTime(gpa, before[0..cut]));

    // Appended with the block cut off (the head of an inflated ZIP entry).
    const field_app = try test034FieldAlloc(gpa, "Float64", "appended", 2.5);
    defer gpa.free(field_app);
    const app = try test034AppendedAlloc(gpa, "Float64", true, 2.5);
    defer gpa.free(app);
    const with_app = try test034VtuAlloc(gpa, field_app, false, "0 0 0", app);
    defer gpa.free(with_app);
    try std.testing.expectEqual(@as(f64, 2.5), (try peekVtkXmlTime(gpa, with_app)).?.value);
    const app_at = std.mem.indexOf(u8, with_app, "<AppendedData").?;
    try std.testing.expectEqual(@as(?HeadTime, null), try peekVtkXmlTime(gpa, with_app[0..app_at]));
}

test "016: scanVtkXmlTime reads FieldData after </Piece> without decoding mesh arrays" {
    const gpa = std.testing.allocator;
    const field = try test034FieldAlloc(gpa, "Float64", "binary", 4.75);
    defer gpa.free(field);
    const after = try test034VtuAlloc(gpa, field, true, "0 0 0", "");
    defer gpa.free(after);

    try std.testing.expectEqual(@as(?HeadTime, null), try peekVtkXmlTime(gpa, after));
    const scanned = (try scanVtkXmlTime(gpa, after)).?;
    try std.testing.expectEqual(@as(f64, 4.75), scanned.value);
    try std.testing.expect(!scanned.float32);
}

test "016: parseVtkXmlWithOptions parallel LZ4 appended raw matches single-threaded output" {
    const gpa = std.testing.allocator;
    // 32,768 points * 12 bytes = 393,216 bytes (> 256 KiB, 12 blocks of 32 KiB -> parallel path).
    const num_points: usize = 32768;
    const pts_bytes = try gpa.alloc(u8, num_points * 12);
    defer gpa.free(pts_bytes);
    for (0..num_points) |i| {
        const x: f32 = @floatFromInt(i % 256);
        const y: f32 = @floatFromInt(i / 256);
        const z: f32 = @sin(x * 0.1) * @cos(y * 0.1);
        std.mem.writeInt(u32, pts_bytes[i * 12 ..][0..4], @bitCast(x), .little);
        std.mem.writeInt(u32, pts_bytes[i * 12 + 4 ..][0..4], @bitCast(y), .little);
        std.mem.writeInt(u32, pts_bytes[i * 12 + 8 ..][0..4], @bitCast(z), .little);
    }

    const block_size: usize = 32768;
    const num_blocks = pts_bytes.len / block_size;
    var app: std.ArrayList(u8) = .empty;
    defer app.deinit(gpa);

    var hdr_word: [4]u8 = undefined;
    std.mem.writeInt(u32, &hdr_word, @intCast(num_blocks), .little);
    try app.appendSlice(gpa, &hdr_word);
    std.mem.writeInt(u32, &hdr_word, @intCast(block_size), .little);
    try app.appendSlice(gpa, &hdr_word);
    std.mem.writeInt(u32, &hdr_word, @intCast(block_size), .little);
    try app.appendSlice(gpa, &hdr_word);

    var blocks = try gpa.alloc([]u8, num_blocks);
    defer {
        for (blocks) |b| gpa.free(b);
        gpa.free(blocks);
    }
    for (0..num_blocks) |bi| {
        blocks[bi] = try compressLz4Block(gpa, pts_bytes[bi * block_size ..][0..block_size]);
        std.mem.writeInt(u32, &hdr_word, @intCast(blocks[bi].len), .little);
        try app.appendSlice(gpa, &hdr_word);
    }
    for (blocks) |b| try app.appendSlice(gpa, b);

    const xml = try std.fmt.allocPrint(
        gpa,
        "<?xml version=\"1.0\"?><VTKFile type=\"UnstructuredGrid\" version=\"0.1\" byte_order=\"LittleEndian\" header_type=\"UInt32\" compressor=\"vtkLZ4DataCompressor\"><UnstructuredGrid><Piece NumberOfPoints=\"{d}\" NumberOfCells=\"0\"><Points><DataArray type=\"Float32\" NumberOfComponents=\"3\" format=\"appended\" offset=\"0\"/></Points><Cells><DataArray type=\"Int32\" Name=\"connectivity\" format=\"ascii\"/><DataArray type=\"Int32\" Name=\"offsets\" format=\"ascii\"/><DataArray type=\"UInt8\" Name=\"types\" format=\"ascii\"/></Cells></Piece></UnstructuredGrid><AppendedData encoding=\"raw\">_{s}</AppendedData></VTKFile>",
        .{ num_points, app.items },
    );
    defer gpa.free(xml);

    var r1 = try parseVtkXmlWithOptions(gpa, xml, .{ .max_threads = 1 });
    defer r1.deinit(gpa);
    var r8 = try parseVtkXmlWithOptions(gpa, xml, .{ .max_threads = 8 });
    defer r8.deinit(gpa);

    try std.testing.expectEqual(r1.mesh.vertexCount(), r8.mesh.vertexCount());
    try std.testing.expectEqualSlices(f32, r1.mesh.xs(), r8.mesh.xs());
    try std.testing.expectEqualSlices(f32, r1.mesh.ys(), r8.mesh.ys());
    try std.testing.expectEqualSlices(f32, r1.mesh.zs(), r8.mesh.zs());
}

test "016: parseVtkXmlWithOptions parallel zlib appended raw matches single-threaded output and handles errors" {
    const gpa = std.testing.allocator;
    const num_points: usize = 32768;
    const pts_bytes = try gpa.alloc(u8, num_points * 12);
    defer gpa.free(pts_bytes);
    for (0..num_points) |i| {
        const x: f32 = @floatFromInt(i % 256);
        const y: f32 = @floatFromInt(i / 256);
        const z: f32 = @sin(x * 0.05) * @cos(y * 0.05);
        std.mem.writeInt(u32, pts_bytes[i * 12 ..][0..4], @bitCast(x), .little);
        std.mem.writeInt(u32, pts_bytes[i * 12 + 4 ..][0..4], @bitCast(y), .little);
        std.mem.writeInt(u32, pts_bytes[i * 12 + 8 ..][0..4], @bitCast(z), .little);
    }

    const block_size: usize = 32768;
    const num_blocks = pts_bytes.len / block_size;
    var app: std.ArrayList(u8) = .empty;
    defer app.deinit(gpa);

    var hdr_word: [4]u8 = undefined;
    std.mem.writeInt(u32, &hdr_word, @intCast(num_blocks), .little);
    try app.appendSlice(gpa, &hdr_word);
    std.mem.writeInt(u32, &hdr_word, @intCast(block_size), .little);
    try app.appendSlice(gpa, &hdr_word);
    std.mem.writeInt(u32, &hdr_word, @intCast(block_size), .little);
    try app.appendSlice(gpa, &hdr_word);

    var blocks = try gpa.alloc([]u8, num_blocks);
    defer {
        for (blocks) |b| gpa.free(b);
        gpa.free(blocks);
    }
    for (0..num_blocks) |bi| {
        blocks[bi] = try testCompressZlib(gpa, pts_bytes[bi * block_size ..][0..block_size]);
        std.mem.writeInt(u32, &hdr_word, @intCast(blocks[bi].len), .little);
        try app.appendSlice(gpa, &hdr_word);
    }
    const payload_start = app.items.len;
    for (blocks) |b| try app.appendSlice(gpa, b);

    const xml = try std.fmt.allocPrint(
        gpa,
        "<?xml version=\"1.0\"?><VTKFile type=\"UnstructuredGrid\" version=\"0.1\" byte_order=\"LittleEndian\" header_type=\"UInt32\" compressor=\"vtkZLibDataCompressor\"><UnstructuredGrid><Piece NumberOfPoints=\"{d}\" NumberOfCells=\"0\"><Points><DataArray type=\"Float32\" NumberOfComponents=\"3\" format=\"appended\" offset=\"0\"/></Points><Cells><DataArray type=\"Int32\" Name=\"connectivity\" format=\"ascii\"/><DataArray type=\"Int32\" Name=\"offsets\" format=\"ascii\"/><DataArray type=\"UInt8\" Name=\"types\" format=\"ascii\"/></Cells></Piece></UnstructuredGrid><AppendedData encoding=\"raw\">_{s}</AppendedData></VTKFile>",
        .{ num_points, app.items },
    );
    defer gpa.free(xml);

    var r1 = try parseVtkXmlWithOptions(gpa, xml, .{ .max_threads = 1 });
    defer r1.deinit(gpa);
    var r8 = try parseVtkXmlWithOptions(gpa, xml, .{ .max_threads = 8 });
    defer r8.deinit(gpa);

    try std.testing.expectEqual(r1.mesh.vertexCount(), r8.mesh.vertexCount());
    try std.testing.expectEqualSlices(f32, r1.mesh.xs(), r8.mesh.xs());
    try std.testing.expectEqualSlices(f32, r1.mesh.ys(), r8.mesh.ys());
    try std.testing.expectEqualSlices(f32, r1.mesh.zs(), r8.mesh.zs());

    // Corrupt a middle compressed block and verify parallel decode fails cleanly without leaking.
    const corrupted = try gpa.dupe(u8, xml);
    defer gpa.free(corrupted);
    const underscore = std.mem.indexOf(u8, corrupted, "<AppendedData encoding=\"raw\">_").? + "<AppendedData encoding=\"raw\">_".len;
    const mid_off = underscore + payload_start + blocks[0].len + 2;
    corrupted[mid_off] ^= 0xFF;
    corrupted[mid_off + 1] ^= 0xFF;
    try std.testing.expectError(error.DecompressionFailed, parseVtkXmlWithOptions(gpa, corrupted, .{ .max_threads = 8 }));

    // Truncated appended stream fails cleanly without leaking.
    const trunc = try std.fmt.allocPrint(
        gpa,
        "<?xml version=\"1.0\"?><VTKFile type=\"UnstructuredGrid\" version=\"0.1\" byte_order=\"LittleEndian\" header_type=\"UInt32\" compressor=\"vtkZLibDataCompressor\"><UnstructuredGrid><Piece NumberOfPoints=\"{d}\" NumberOfCells=\"0\"><Points><DataArray type=\"Float32\" NumberOfComponents=\"3\" format=\"appended\" offset=\"0\"/></Points><Cells><DataArray type=\"Int32\" Name=\"connectivity\" format=\"ascii\"/><DataArray type=\"Int32\" Name=\"offsets\" format=\"ascii\"/><DataArray type=\"UInt8\" Name=\"types\" format=\"ascii\"/></Cells></Piece></UnstructuredGrid><AppendedData encoding=\"raw\">_{s}</AppendedData></VTKFile>",
        .{ num_points, app.items[0 .. app.items.len - 16] },
    );
    defer gpa.free(trunc);
    try std.testing.expectError(error.TruncatedData, parseVtkXmlWithOptions(gpa, trunc, .{ .max_threads = 8 }));
}
