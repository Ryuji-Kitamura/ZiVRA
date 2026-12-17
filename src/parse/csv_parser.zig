//! Streaming CSV/delimited point-cloud parser producing `SoaMesh` vertex arrays.

const std = @import("std");
const soa = @import("data").soa_mesh;
const simd = @import("simd_scan.zig");

pub const ParseError = error{
    InvalidFloat,
    InsufficientColumns,
    EmptyDataset,
    OutOfMemory,
};

/// Parses a delimited text point cloud into an `SoaMesh`.
/// Supports optional header rows, `#` comment lines, blank lines, CRLF endings,
/// and `,`, `;`, `\t`, or ASCII whitespace delimiters.
pub fn parseCsv(gpa: std.mem.Allocator, data: []const u8) ParseError!soa.SoaMesh {
    const est_lines = if (data.len == 0) 0 else simd.countByteSimd(data, '\n') +| 1;

    var mesh = soa.SoaMesh.empty;
    errdefer mesh.deinit(gpa);
    try mesh.reserveVertices(gpa, est_lines);

    var delim: ?u8 = null;
    var seen_first_content_line = false;

    var line_it = simd.LineIterator.init(data);
    while (line_it.next()) |raw_line| {
        const line = trimAsciiWhitespace(raw_line);
        if (line.len == 0 or line[0] == '#') continue;

        if (!seen_first_content_line) {
            seen_first_content_line = true;
            delim = detectDelimiter(line);
            const extracted = extractColumns(line, delim);
            if (extracted.count > 0) {
                if (std.fmt.parseFloat(f32, extracted.cols[0])) |_| {
                    // First column is numeric; treat this line as data.
                } else |_| {
                    // Non-numeric first column on the first content line is an optional header.
                    continue;
                }
            }
            try appendRow(&mesh, gpa, extracted.cols, extracted.count);
            continue;
        }

        const extracted = extractColumns(line, delim);
        try appendRow(&mesh, gpa, extracted.cols, extracted.count);
    }

    if (mesh.vertexCount() == 0) return error.EmptyDataset;
    return mesh;
}

fn trimAsciiWhitespace(slice: []const u8) []const u8 {
    return std.mem.trim(u8, slice, " \t\r");
}

fn detectDelimiter(line: []const u8) ?u8 {
    const candidates = [_]u8{ ',', ';', '\t' };
    for (candidates) |c| {
        if (simd.findByteSimd(line, 0, c) != null) return c;
    }
    return null;
}

const ExtractedColumns = struct {
    cols: [4][]const u8,
    count: usize,
};

fn extractColumns(line: []const u8, delim: ?u8) ExtractedColumns {
    var result: ExtractedColumns = .{
        .cols = .{ "", "", "", "" },
        .count = 0,
    };

    if (delim) |d| {
        var it = std.mem.splitScalar(u8, line, d);
        while (it.next()) |field| {
            if (result.count < 4) {
                result.cols[result.count] = trimAsciiWhitespace(field);
                result.count += 1;
            } else {
                break;
            }
        }
    } else {
        var it = std.mem.tokenizeAny(u8, line, " \t\r");
        while (it.next()) |field| {
            if (result.count < 4) {
                result.cols[result.count] = field;
                result.count += 1;
            } else {
                break;
            }
        }
    }

    return result;
}

fn parseFiniteFloat(token: []const u8) ParseError!f32 {
    if (token.len == 0) return error.InvalidFloat;
    const val = std.fmt.parseFloat(f32, token) catch return error.InvalidFloat;
    if (!std.math.isFinite(val)) return error.InvalidFloat;
    return val;
}

fn appendRow(
    mesh: *soa.SoaMesh,
    gpa: std.mem.Allocator,
    cols: [4][]const u8,
    col_count: usize,
) ParseError!void {
    if (col_count < 3) return error.InsufficientColumns;

    const x = try parseFiniteFloat(cols[0]);
    const y = try parseFiniteFloat(cols[1]);
    const z = try parseFiniteFloat(cols[2]);

    var scalar: f32 = 0.0;
    if (col_count >= 4 and cols[3].len > 0) {
        scalar = try parseFiniteFloat(cols[3]);
        mesh.has_scalar = true;
    }

    try mesh.appendVertex(gpa, .{
        .x = x,
        .y = y,
        .z = z,
        .scalar = scalar,
    });
}

// ---------------------------------------------------------------------------
// Column catalog (time variable column selection)
// ---------------------------------------------------------------------------

/// Errors returned by the column catalog functions.
pub const ColumnError = ParseError || error{ColumnOutOfRange};

/// Maximum number of columns tracked by `scanColumns`. Further columns are ignored.
pub const max_catalog_columns: usize = 256;

/// Column names (case-insensitive) recognized as time variable candidates.
pub const time_column_names = [_][]const u8{ "time", "t", "step", "timestep", "timevalue", "time_value" };

/// One column of a delimited text file.
pub const CsvColumn = struct {
    /// Owned header name, or a synthesized `col<N>` (0-based) when the file has no header row
    /// or the header row is shorter than the data rows' column count.
    name: []const u8,
    /// True when every data row holds a finite number in this column.
    numeric: bool,
    /// Finite value of this column in the first data row, or `null` when absent or non-numeric.
    first_value: ?f64,
};

/// Column catalog built by `scanColumns`.
pub const CsvColumnCatalog = struct {
    /// Columns in file order. The count comes from the header row, or from the first data row
    /// when there is no header.
    columns: []CsvColumn,
    has_header: bool,
    /// Number of data rows (excluding the header, comments, and blank lines).
    row_count: usize,

    /// Frees every column name and the column slice.
    pub fn deinit(self: *CsvColumnCatalog, gpa: std.mem.Allocator) void {
        for (self.columns) |col| gpa.free(col.name);
        gpa.free(self.columns);
        self.* = .{ .columns = &.{}, .has_header = false, .row_count = 0 };
    }

    /// Returns the index of the column named `name` (case-insensitive), or `null`.
    pub fn findIndex(self: *const CsvColumnCatalog, name: []const u8) ?usize {
        for (self.columns, 0..) |col, i| {
            if (std.ascii.eqlIgnoreCase(col.name, name)) return i;
        }
        return null;
    }

    /// Returns the first numeric column whose name is in `time_column_names`, or `null`.
    pub fn suggestTimeColumn(self: *const CsvColumnCatalog) ?usize {
        for (self.columns, 0..) |col, i| {
            if (col.numeric and isTimeColumnName(col.name)) return i;
        }
        return null;
    }
};

/// Returns true when `name` is a conventional time column name (see `time_column_names`).
pub fn isTimeColumnName(name: []const u8) bool {
    for (time_column_names) |candidate| {
        if (std.ascii.eqlIgnoreCase(name, candidate)) return true;
    }
    return false;
}

/// Scans every column of a delimited text file without building a mesh.
///
/// Uses the same header, comment, blank-line, and delimiter rules as `parseCsv`, but is not
/// limited to 4 columns and does not fail on non-numeric cells: such columns are reported
/// with `numeric = false`. Rows may have fewer columns than the catalog; the missing cells
/// make that column non-numeric.
pub fn scanColumns(gpa: std.mem.Allocator, data: []const u8) ColumnError!CsvColumnCatalog {
    var cols_buf: [max_catalog_columns][]const u8 = undefined;

    var columns: std.ArrayList(CsvColumn) = .empty;
    errdefer {
        for (columns.items) |col| gpa.free(col.name);
        columns.deinit(gpa);
    }

    var delim: ?u8 = null;
    var seen_first_content_line = false;
    var has_header = false;
    var row_count: usize = 0;

    var line_it = simd.LineIterator.init(data);
    while (line_it.next()) |raw_line| {
        const line = trimAsciiWhitespace(raw_line);
        if (line.len == 0 or line[0] == '#') continue;

        if (!seen_first_content_line) {
            seen_first_content_line = true;
            delim = detectDelimiter(line);
            const count = splitAllColumns(line, delim, &cols_buf);
            var header_row = false;
            if (count > 0) {
                // Same rule as `parseCsv`: a non-numeric first column marks an optional header.
                if (std.fmt.parseFloat(f32, cols_buf[0])) |_| {} else |_| header_row = true;
            }
            try columns.ensureTotalCapacity(gpa, count);
            for (cols_buf[0..count], 0..) |field, i| {
                const name = if (header_row and field.len > 0)
                    try gpa.dupe(u8, field)
                else
                    try std.fmt.allocPrint(gpa, "col{d}", .{i});
                columns.appendAssumeCapacity(.{ .name = name, .numeric = true, .first_value = null });
            }
            if (header_row) {
                has_header = true;
                continue;
            }
        }

        const count = splitAllColumns(line, delim, &cols_buf);
        for (columns.items, 0..) |*col, i| {
            const value: ?f64 = if (i < count) parseFiniteF64(cols_buf[i]) else null;
            if (value == null) col.numeric = false;
            if (row_count == 0) col.first_value = value;
        }
        row_count += 1;
    }

    if (row_count == 0) return error.EmptyDataset;
    return .{
        .columns = try columns.toOwnedSlice(gpa),
        .has_header = has_header,
        .row_count = row_count,
    };
}

/// Returns the values of column `col_idx` for every data row, in file order.
/// Fails with `error.InvalidFloat` when any data row lacks a finite number in that column,
/// and with `error.ColumnOutOfRange` when `col_idx >= max_catalog_columns`.
pub fn columnValues(gpa: std.mem.Allocator, data: []const u8, col_idx: usize) ColumnError![]f64 {
    if (col_idx >= max_catalog_columns) return error.ColumnOutOfRange;
    var cols_buf: [max_catalog_columns][]const u8 = undefined;

    var values: std.ArrayList(f64) = .empty;
    errdefer values.deinit(gpa);

    var delim: ?u8 = null;
    var seen_first_content_line = false;

    var line_it = simd.LineIterator.init(data);
    while (line_it.next()) |raw_line| {
        const line = trimAsciiWhitespace(raw_line);
        if (line.len == 0 or line[0] == '#') continue;

        if (!seen_first_content_line) {
            seen_first_content_line = true;
            delim = detectDelimiter(line);
            const count = splitAllColumns(line, delim, &cols_buf);
            if (count > 0) {
                if (std.fmt.parseFloat(f32, cols_buf[0])) |_| {} else |_| continue;
            }
        }

        const count = splitAllColumns(line, delim, &cols_buf);
        if (col_idx >= count) return error.InsufficientColumns;
        const value = parseFiniteF64(cols_buf[col_idx]) orelse return error.InvalidFloat;
        try values.append(gpa, value);
    }

    if (values.items.len == 0) return error.EmptyDataset;
    return try values.toOwnedSlice(gpa);
}

/// Splits `line` like `extractColumns` but into up to `out.len` columns; returns the count.
fn splitAllColumns(line: []const u8, delim: ?u8, out: [][]const u8) usize {
    var count: usize = 0;
    if (delim) |d| {
        var it = std.mem.splitScalar(u8, line, d);
        while (it.next()) |field| {
            if (count >= out.len) break;
            out[count] = trimAsciiWhitespace(field);
            count += 1;
        }
    } else {
        var it = std.mem.tokenizeAny(u8, line, " \t\r");
        while (it.next()) |field| {
            if (count >= out.len) break;
            out[count] = field;
            count += 1;
        }
    }
    return count;
}

fn parseFiniteF64(token: []const u8) ?f64 {
    if (token.len == 0) return null;
    const val = std.fmt.parseFloat(f64, token) catch return null;
    if (!std.math.isFinite(val)) return null;
    return val;
}

// ---------------------------------------------------------------------------
// Unit tests & fuzz target
// ---------------------------------------------------------------------------

test "scanColumns lists header names, numeric flags, and first values" {
    const gpa = std.testing.allocator;

    // Header with a non-numeric column and a short row.
    {
        const csv =
            "# comment\r\n" ++
            "x,y,z,time,label,pressure\r\n" ++
            "1.0,2.0,3.0,0.5,a,10\r\n" ++
            "4.0,5.0,6.0,0.5,b\r\n";
        var cat = try scanColumns(gpa, csv);
        defer cat.deinit(gpa);

        try std.testing.expect(cat.has_header);
        try std.testing.expectEqual(@as(usize, 2), cat.row_count);
        try std.testing.expectEqual(@as(usize, 6), cat.columns.len);
        try std.testing.expectEqualStrings("time", cat.columns[3].name);
        try std.testing.expect(cat.columns[3].numeric);
        try std.testing.expectEqual(@as(?f64, 0.5), cat.columns[3].first_value);
        try std.testing.expect(!cat.columns[4].numeric);
        try std.testing.expectEqual(@as(?f64, null), cat.columns[4].first_value);
        // Missing cell in the second row makes the column non-numeric but keeps the first value.
        try std.testing.expect(!cat.columns[5].numeric);
        try std.testing.expectEqual(@as(?f64, 10.0), cat.columns[5].first_value);
        try std.testing.expectEqual(@as(?usize, 3), cat.findIndex("TIME"));
        try std.testing.expectEqual(@as(?usize, 3), cat.suggestTimeColumn());
    }

    // No header: synthesized names, whitespace delimiter.
    {
        const csv = "1 2 3 7\n4 5 6 8\n";
        var cat = try scanColumns(gpa, csv);
        defer cat.deinit(gpa);

        try std.testing.expect(!cat.has_header);
        try std.testing.expectEqual(@as(usize, 4), cat.columns.len);
        try std.testing.expectEqualStrings("col0", cat.columns[0].name);
        try std.testing.expectEqualStrings("col3", cat.columns[3].name);
        try std.testing.expectEqual(@as(?f64, 7.0), cat.columns[3].first_value);
        try std.testing.expectEqual(@as(?usize, null), cat.suggestTimeColumn());
    }

    try std.testing.expectError(error.EmptyDataset, scanColumns(gpa, ""));
    try std.testing.expectError(error.EmptyDataset, scanColumns(gpa, "x;y;z\n"));
}

test "columnValues returns one value per data row and rejects bad cells" {
    const gpa = std.testing.allocator;
    const csv =
        "x\ty\tz\tstep\n" ++
        "0\t0\t0\t1\n" ++
        "1\t1\t1\t2.5\n";
    const vals = try columnValues(gpa, csv, 3);
    defer gpa.free(vals);
    try std.testing.expectEqualSlices(f64, &.{ 1.0, 2.5 }, vals);

    try std.testing.expectError(error.InsufficientColumns, columnValues(gpa, csv, 4));
    try std.testing.expectError(error.ColumnOutOfRange, columnValues(gpa, csv, max_catalog_columns));
    try std.testing.expectError(error.InvalidFloat, columnValues(gpa, "1,2,3,a\n", 3));
    try std.testing.expectError(error.EmptyDataset, columnValues(gpa, "x,y,z\n", 0));
    try std.testing.expect(isTimeColumnName("TimeValue"));
    try std.testing.expect(!isTimeColumnName("pressure"));
}

test "parseCsv valid 3-column and 4-column inputs with headers, comments, CRLF, and delimiters" {
    const gpa = std.testing.allocator;

    // 1. 3-column comma-delimited with comments, blank lines, header, CRLF, trailing empty 4th col.
    {
        const csv =
            "# point cloud header comment\r\n" ++
            "\r\n" ++
            "  x , y , z \r\n" ++
            "  # another comment\r\n" ++
            "1.0, 2.5, -3.0\r\n" ++
            "\r\n" ++
            "4.0,5.0,6.0,\r\n" ++
            " -1.25 , 0.0 , 7.5 ";
        var mesh = try parseCsv(gpa, csv);
        defer mesh.deinit(gpa);

        try std.testing.expectEqual(@as(usize, 3), mesh.vertexCount());
        try std.testing.expect(!mesh.has_scalar);
        try std.testing.expectEqualSlices(f32, &.{ 1.0, 4.0, -1.25 }, mesh.xs());
        try std.testing.expectEqualSlices(f32, &.{ 2.5, 5.0, 0.0 }, mesh.ys());
        try std.testing.expectEqualSlices(f32, &.{ -3.0, 6.0, 7.5 }, mesh.zs());
        try std.testing.expectEqualSlices(f32, &.{ 0.0, 0.0, 0.0 }, mesh.scalars());
    }

    // 2. 4-column semicolon-delimited without header.
    {
        const csv =
            "0.5;1.5;2.5;10.0\n" ++
            "3.5;4.5;5.5;-2.5\n";
        var mesh = try parseCsv(gpa, csv);
        defer mesh.deinit(gpa);

        try std.testing.expectEqual(@as(usize, 2), mesh.vertexCount());
        try std.testing.expect(mesh.has_scalar);
        try std.testing.expectEqualSlices(f32, &.{ 0.5, 3.5 }, mesh.xs());
        try std.testing.expectEqualSlices(f32, &.{ 1.5, 4.5 }, mesh.ys());
        try std.testing.expectEqualSlices(f32, &.{ 2.5, 5.5 }, mesh.zs());
        try std.testing.expectEqualSlices(f32, &.{ 10.0, -2.5 }, mesh.scalars());
    }

    // 3. Tab-delimited with header and extra ignored column.
    {
        const csv =
            "px\tpy\tpz\tintensity\textra\n" ++
            "10\t20\t30\t0.75\tignored\n" ++
            "40\t50\t60\t\tignored\n";
        var mesh = try parseCsv(gpa, csv);
        defer mesh.deinit(gpa);

        try std.testing.expectEqual(@as(usize, 2), mesh.vertexCount());
        try std.testing.expect(mesh.has_scalar);
        try std.testing.expectEqualSlices(f32, &.{ 10.0, 40.0 }, mesh.xs());
        try std.testing.expectEqualSlices(f32, &.{ 20.0, 50.0 }, mesh.ys());
        try std.testing.expectEqualSlices(f32, &.{ 30.0, 60.0 }, mesh.zs());
        try std.testing.expectEqualSlices(f32, &.{ 0.75, 0.0 }, mesh.scalars());
    }

    // 4. ASCII whitespace-delimited (spaces & mixed indentation).
    {
        const csv =
            "   x   y   z   val\r\n" ++
            "  1.0   2.0   3.0   4.0 \r\n" ++
            "  -5.0  6.0   7.0\r\n";
        var mesh = try parseCsv(gpa, csv);
        defer mesh.deinit(gpa);

        try std.testing.expectEqual(@as(usize, 2), mesh.vertexCount());
        try std.testing.expect(mesh.has_scalar);
        try std.testing.expectEqualSlices(f32, &.{ 1.0, -5.0 }, mesh.xs());
        try std.testing.expectEqualSlices(f32, &.{ 2.0, 6.0 }, mesh.ys());
        try std.testing.expectEqualSlices(f32, &.{ 3.0, 7.0 }, mesh.zs());
        try std.testing.expectEqualSlices(f32, &.{ 4.0, 0.0 }, mesh.scalars());
    }
}

test "parseCsv malformed inputs return clean errors with zero leaks" {
    const gpa = std.testing.allocator;

    // Empty and comment/whitespace-only inputs.
    try std.testing.expectError(error.EmptyDataset, parseCsv(gpa, ""));
    try std.testing.expectError(error.EmptyDataset, parseCsv(gpa, "   \r\n# comment\n  \t \n"));

    // Header-only input.
    try std.testing.expectError(error.EmptyDataset, parseCsv(gpa, "x,y,z\n"));
    try std.testing.expectError(error.EmptyDataset, parseCsv(gpa, "# c\nx;y;z;s\r\n\r\n"));

    // Insufficient columns (< 3).
    try std.testing.expectError(error.InsufficientColumns, parseCsv(gpa, "1.0,2.0\n"));
    try std.testing.expectError(error.InsufficientColumns, parseCsv(gpa, "x,y,z\n1.0,2.0\n"));
    try std.testing.expectError(error.InsufficientColumns, parseCsv(gpa, "1.0 2.0\n"));

    // NaN / Inf in coordinates or scalar.
    try std.testing.expectError(error.InvalidFloat, parseCsv(gpa, "NaN,1.0,2.0\n"));
    try std.testing.expectError(error.InvalidFloat, parseCsv(gpa, "1.0,Inf,2.0\n"));
    try std.testing.expectError(error.InvalidFloat, parseCsv(gpa, "1.0,2.0,-inf\n"));
    try std.testing.expectError(error.InvalidFloat, parseCsv(gpa, "1.0,2.0,3.0,nan\n"));
    try std.testing.expectError(error.InvalidFloat, parseCsv(gpa, "1.0,2.0,3.0,1e100\n"));

    // Non-numeric row after header (and after valid row so partial allocation is freed).
    try std.testing.expectError(
        error.InvalidFloat,
        parseCsv(gpa, "x,y,z\n1.0,2.0,3.0\nabc,5.0,6.0\n"),
    );
    try std.testing.expectError(
        error.InvalidFloat,
        parseCsv(gpa, "x,y,z,s\n1.0,2.0,3.0,4.0\n5.0,6.0,7.0,bad\n"),
    );
    try std.testing.expectError(
        error.InvalidFloat,
        parseCsv(gpa, "1.0,,3.0\n"),
    );
}

test "parseCsv 500-iteration deterministic byte-corruption test has zero panics and zero leaks" {
    const gpa = std.testing.allocator;
    const sample =
        "# sample mesh\r\n" ++
        "x,y,z,scalar\r\n" ++
        "0.0,1.0,2.0,3.0\r\n" ++
        "-4.5,5.25,6.75,0.5\r\n" ++
        "10.0,-20.0,30.0,-1.0\r\n";

    var prng = std.Random.DefaultPrng.init(0xC5A7_BEEF_1234_5678);
    const rand = prng.random();

    var buf: [sample.len]u8 = undefined;
    for (0..500) |_| {
        @memcpy(&buf, sample);
        const mutations = rand.intRangeAtMost(usize, 1, 8);
        for (0..mutations) |_| {
            const idx = rand.uintLessThan(usize, buf.len);
            buf[idx] = rand.int(u8);
        }
        const slice_len = rand.intRangeAtMost(usize, 0, buf.len);
        if (parseCsv(gpa, buf[0..slice_len])) |mesh_val| {
            var mesh = mesh_val;
            defer mesh.deinit(gpa);
            try std.testing.expect(mesh.vertexCount() > 0);
        } else |_| {}
    }
}

fn fuzzCsv(_: void, smith: *std.testing.Smith) !void {
    var buf: [512]u8 = undefined;
    const len = smith.slice(&buf);

    if (parseCsv(std.testing.allocator, buf[0..len])) |mesh_val| {
        var mesh = mesh_val;
        defer mesh.deinit(std.testing.allocator);
        try std.testing.expect(mesh.vertexCount() > 0);
    } else |_| {}
}

test "fuzz csv parser" {
    try std.testing.fuzz({}, fuzzCsv, .{});
}

fn fuzzCsvColumns(_: void, smith: *std.testing.Smith) !void {
    var buf: [512]u8 = undefined;
    const len = smith.slice(&buf);

    if (scanColumns(std.testing.allocator, buf[0..len])) |cat_val| {
        var cat = cat_val;
        defer cat.deinit(std.testing.allocator);
        try std.testing.expect(cat.row_count > 0);
        if (cat.columns.len > 0) {
            if (columnValues(std.testing.allocator, buf[0..len], 0)) |vals| {
                defer std.testing.allocator.free(vals);
                try std.testing.expectEqual(cat.row_count, vals.len);
            } else |_| {}
        }
    } else |_| {}
}

test "fuzz csv column catalog" {
    try std.testing.fuzz({}, fuzzCsvColumns, .{});
}
