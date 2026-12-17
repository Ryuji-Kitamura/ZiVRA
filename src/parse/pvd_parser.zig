//! Parser for ParaView Data (`.pvd`) XML collection files.

const std = @import("std");

pub const PvdItem = struct {
    timestep: f64,
    file: []const u8,
};

pub const PvdCollection = struct {
    items: []PvdItem,

    /// Releases every owned `file` path and the `items` slice.
    pub fn deinit(self: *PvdCollection, gpa: std.mem.Allocator) void {
        for (self.items) |item| {
            gpa.free(item.file);
        }
        gpa.free(self.items);
        self.* = .{ .items = &.{} };
    }
};

pub const ParseError = error{
    InvalidXml,
    UnsupportedFileType,
    MissingAttribute,
    InvalidTimestep,
    InvalidPath,
    OutOfMemory,
};

const max_xml_depth: usize = 64;
const max_pvd_items: usize = 100_000;

const XmlAttr = struct {
    name: []const u8,
    raw_value: []const u8,
};

const Cursor = struct {
    src: []const u8,
    pos: usize = 0,

    fn skipWs(self: *Cursor) void {
        while (self.pos < self.src.len) : (self.pos += 1) {
            switch (self.src[self.pos]) {
                ' ', '\t', '\r', '\n' => {},
                else => break,
            }
        }
    }

    fn startsWith(self: *const Cursor, prefix: []const u8) bool {
        return std.mem.startsWith(u8, self.src[self.pos..], prefix);
    }

    fn skipTrivia(self: *Cursor) ParseError!void {
        while (self.pos < self.src.len) {
            self.skipWs();
            if (self.startsWith("<!--")) {
                self.pos += 4;
                const end = std.mem.indexOfPos(u8, self.src, self.pos, "-->") orelse
                    return error.InvalidXml;
                self.pos = end + 3;
            } else if (self.startsWith("<?")) {
                self.pos += 2;
                const end = std.mem.indexOfPos(u8, self.src, self.pos, "?>") orelse
                    return error.InvalidXml;
                self.pos = end + 2;
            } else if (self.startsWith("<!")) {
                self.pos += 2;
                const end = std.mem.indexOfScalarPos(u8, self.src, self.pos, '>') orelse
                    return error.InvalidXml;
                self.pos = end + 1;
            } else {
                break;
            }
        }
    }

    fn readName(self: *Cursor) ParseError![]const u8 {
        const start = self.pos;
        while (self.pos < self.src.len) : (self.pos += 1) {
            const c = self.src[self.pos];
            if (std.ascii.isAlphanumeric(c) or c == '_' or c == '-' or c == ':' or c == '.') continue;
            break;
        }
        if (self.pos == start) return error.InvalidXml;
        return self.src[start..self.pos];
    }

    fn nextAttr(self: *Cursor) ParseError!?XmlAttr {
        self.skipWs();
        if (self.pos >= self.src.len) return error.InvalidXml;
        if (self.src[self.pos] == '>' or self.startsWith("/>")) return null;

        const name = try self.readName();
        self.skipWs();
        if (self.pos >= self.src.len or self.src[self.pos] != '=') return error.InvalidXml;
        self.pos += 1;
        self.skipWs();
        if (self.pos >= self.src.len) return error.InvalidXml;

        const quote = self.src[self.pos];
        if (quote != '"' and quote != '\'') return error.InvalidXml;
        self.pos += 1;

        const val_start = self.pos;
        const val_end = std.mem.indexOfScalarPos(u8, self.src, val_start, quote) orelse
            return error.InvalidXml;
        self.pos = val_end + 1;

        return .{
            .name = name,
            .raw_value = self.src[val_start..val_end],
        };
    }

    fn finishStartTag(self: *Cursor) ParseError!bool {
        self.skipWs();
        if (self.startsWith("/>")) {
            self.pos += 2;
            return true;
        }
        if (self.pos < self.src.len and self.src[self.pos] == '>') {
            self.pos += 1;
            return false;
        }
        return error.InvalidXml;
    }

    fn skipTextUntilTag(self: *Cursor) ParseError!void {
        while (self.pos < self.src.len) {
            const lt = std.mem.indexOfScalarPos(u8, self.src, self.pos, '<') orelse
                return error.InvalidXml;
            const text = std.mem.trim(u8, self.src[self.pos..lt], " \t\r\n");
            if (text.len > 0) return error.InvalidXml;
            self.pos = lt;
            if (self.startsWith("<!--") or self.startsWith("<?") or self.startsWith("<!")) {
                try self.skipTrivia();
            } else {
                return;
            }
        }
        return error.InvalidXml;
    }
};

/// Parses a ParaView `.pvd` XML collection and returns items sorted stably by `timestep`.
pub fn parsePvd(gpa: std.mem.Allocator, xml: []const u8) ParseError!PvdCollection {
    var cursor: Cursor = .{ .src = xml };
    if (cursor.startsWith("\xEF\xBB\xBF")) {
        cursor.pos = 3;
    }

    try cursor.skipTrivia();
    if (cursor.pos >= cursor.src.len or cursor.src[cursor.pos] != '<') return error.InvalidXml;
    cursor.pos += 1;

    const root_name = try cursor.readName();
    if (!std.mem.eql(u8, root_name, "VTKFile")) return error.InvalidXml;

    var vtk_type: ?[]const u8 = null;
    while (try cursor.nextAttr()) |attr| {
        if (std.mem.eql(u8, attr.name, "type")) {
            vtk_type = attr.raw_value;
        }
    }
    const root_self_closing = try cursor.finishStartTag();
    const type_val = vtk_type orelse return error.InvalidXml;
    if (!std.mem.eql(u8, type_val, "Collection")) return error.UnsupportedFileType;
    if (root_self_closing) return error.InvalidXml;

    var items: std.ArrayList(PvdItem) = .empty;
    errdefer {
        for (items.items) |item| gpa.free(item.file);
        items.deinit(gpa);
    }

    var found_collection = false;
    var stack: [max_xml_depth][]const u8 = undefined;
    var depth: usize = 1;
    stack[0] = "VTKFile";

    while (depth > 0) {
        try cursor.skipTextUntilTag();
        if (cursor.pos >= cursor.src.len or cursor.src[cursor.pos] != '<') return error.InvalidXml;
        cursor.pos += 1;

        if (cursor.pos < cursor.src.len and cursor.src[cursor.pos] == '/') {
            cursor.pos += 1;
            const close_name = try cursor.readName();
            cursor.skipWs();
            if (cursor.pos >= cursor.src.len or cursor.src[cursor.pos] != '>') return error.InvalidXml;
            cursor.pos += 1;

            depth -= 1;
            if (!std.mem.eql(u8, stack[depth], close_name)) return error.InvalidXml;
            continue;
        }

        const tag_name = try cursor.readName();
        const in_collection = depth >= 2 and std.mem.eql(u8, stack[1], "Collection");

        var raw_timestep: ?[]const u8 = null;
        var raw_file: ?[]const u8 = null;
        while (try cursor.nextAttr()) |attr| {
            if (in_collection and std.mem.eql(u8, tag_name, "DataSet")) {
                if (std.mem.eql(u8, attr.name, "timestep")) {
                    raw_timestep = attr.raw_value;
                } else if (std.mem.eql(u8, attr.name, "file")) {
                    raw_file = attr.raw_value;
                }
            }
        }
        const self_closing = try cursor.finishStartTag();

        if (depth == 1 and std.mem.eql(u8, tag_name, "Collection")) {
            found_collection = true;
        } else if (in_collection and depth == 2 and std.mem.eql(u8, tag_name, "DataSet")) {
            if (items.items.len >= max_pvd_items) return error.InvalidXml;

            const ts_str = std.mem.trim(u8, raw_timestep orelse return error.MissingAttribute, " \t\r\n");
            if (ts_str.len == 0) return error.InvalidTimestep;
            const ts = std.fmt.parseFloat(f64, ts_str) catch return error.InvalidTimestep;
            if (!std.math.isFinite(ts)) return error.InvalidTimestep;

            const file_raw = raw_file orelse return error.MissingAttribute;
            const file_unescaped = try unescapeXmlAttrAlloc(gpa, file_raw);
            errdefer gpa.free(file_unescaped);

            if (!isSafePvdFilePath(file_unescaped)) return error.InvalidPath;

            try items.append(gpa, .{
                .timestep = ts,
                .file = file_unescaped,
            });
        }

        if (!self_closing) {
            if (depth >= max_xml_depth) return error.InvalidXml;
            stack[depth] = tag_name;
            depth += 1;
        }
    }

    if (!found_collection) return error.InvalidXml;

    // Preserve XML order for equal timesteps using Zig's stable block sort.
    std.mem.sort(PvdItem, items.items, {}, struct {
        fn lessThan(_: void, a: PvdItem, b: PvdItem) bool {
            return a.timestep < b.timestep;
        }
    }.lessThan);

    return .{
        .items = try items.toOwnedSlice(gpa),
    };
}

fn isSafePvdFilePath(path: []const u8) bool {
    if (path.len == 0) return false;
    if (std.mem.indexOfScalar(u8, path, 0) != null) return false;

    var seg_it = std.mem.tokenizeAny(u8, path, "/\\");
    var has_seg = false;
    while (seg_it.next()) |seg| {
        has_seg = true;
        if (std.mem.eql(u8, seg, "..")) return false;
    }
    return has_seg;
}

fn unescapeXmlAttrAlloc(gpa: std.mem.Allocator, raw: []const u8) ParseError![]u8 {
    if (std.mem.indexOfScalar(u8, raw, '&') == null) {
        return try gpa.dupe(u8, raw);
    }

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.ensureTotalCapacity(gpa, raw.len);

    var i: usize = 0;
    while (i < raw.len) {
        if (raw[i] != '&') {
            try out.append(gpa, raw[i]);
            i += 1;
            continue;
        }
        const semi = std.mem.indexOfScalarPos(u8, raw, i + 1, ';') orelse return error.InvalidXml;
        const ent = raw[i + 1 .. semi];
        if (std.mem.eql(u8, ent, "amp")) {
            try out.append(gpa, '&');
        } else if (std.mem.eql(u8, ent, "lt")) {
            try out.append(gpa, '<');
        } else if (std.mem.eql(u8, ent, "gt")) {
            try out.append(gpa, '>');
        } else if (std.mem.eql(u8, ent, "quot")) {
            try out.append(gpa, '"');
        } else if (std.mem.eql(u8, ent, "apos")) {
            try out.append(gpa, '\'');
        } else if (ent.len >= 2 and ent[0] == '#') {
            const code: u21 = if (ent[1] == 'x' or ent[1] == 'X') blk: {
                if (ent.len < 3) return error.InvalidXml;
                break :blk std.fmt.parseInt(u21, ent[2..], 16) catch return error.InvalidXml;
            } else std.fmt.parseInt(u21, ent[1..], 10) catch return error.InvalidXml;
            if (code == 0 or !std.unicode.utf8ValidCodepoint(code)) return error.InvalidPath;
            var enc: [4]u8 = undefined;
            const n = std.unicode.utf8Encode(code, &enc) catch return error.InvalidXml;
            try out.appendSlice(gpa, enc[0..n]);
        } else {
            return error.InvalidXml;
        }
        i = semi + 1;
    }

    return try out.toOwnedSlice(gpa);
}

// ---------------------------------------------------------------------------
// Unit tests & fuzz target
// ---------------------------------------------------------------------------

test "parsePvd parses out-of-order timesteps stably and handles XML trivia" {
    const gpa = std.testing.allocator;
    const xml =
        \\<?xml version="1.0"?>
        \\<!-- simulation output -->
        \\<VTKFile type="Collection" version="0.1" byte_order="LittleEndian">
        \\  <Collection>
        \\    <DataSet timestep="2.5" group="" part="0" file="steps/step_2.vtu"/>
        \\    <DataSet timestep="0.0" group="" part="0" file="steps/step_0a.vtu"/>
        \\    <DataSet timestep="0.0" group="" part="1" file="steps/step_0b.vtu"/>
        \\    <DataSet timestep="1.25" group="" part="0" file='steps/step_1&amp;x.vtk'></DataSet>
        \\  </Collection>
        \\</VTKFile>
    ;

    var coll = try parsePvd(gpa, xml);
    defer coll.deinit(gpa);

    try std.testing.expectEqual(@as(usize, 4), coll.items.len);
    try std.testing.expectEqual(@as(f64, 0.0), coll.items[0].timestep);
    try std.testing.expectEqualStrings("steps/step_0a.vtu", coll.items[0].file);
    try std.testing.expectEqual(@as(f64, 0.0), coll.items[1].timestep);
    try std.testing.expectEqualStrings("steps/step_0b.vtu", coll.items[1].file);
    try std.testing.expectEqual(@as(f64, 1.25), coll.items[2].timestep);
    try std.testing.expectEqualStrings("steps/step_1&x.vtk", coll.items[2].file);
    try std.testing.expectEqual(@as(f64, 2.5), coll.items[3].timestep);
    try std.testing.expectEqualStrings("steps/step_2.vtu", coll.items[3].file);
}

test "parsePvd rejects non-finite timesteps, traversal paths, NUL, empty, and wrong type" {
    const gpa = std.testing.allocator;

    try std.testing.expectError(error.UnsupportedFileType, parsePvd(gpa,
        \\<VTKFile type="UnstructuredGrid"><Collection/></VTKFile>
    ));
    try std.testing.expectError(error.InvalidTimestep, parsePvd(gpa,
        \\<VTKFile type="Collection"><Collection><DataSet timestep="nan" file="a.vtu"/></Collection></VTKFile>
    ));
    try std.testing.expectError(error.InvalidTimestep, parsePvd(gpa,
        \\<VTKFile type="Collection"><Collection><DataSet timestep="inf" file="a.vtu"/></Collection></VTKFile>
    ));
    try std.testing.expectError(error.InvalidPath, parsePvd(gpa,
        \\<VTKFile type="Collection"><Collection><DataSet timestep="0" file="../secret.vtu"/></Collection></VTKFile>
    ));
    try std.testing.expectError(error.InvalidPath, parsePvd(gpa,
        \\<VTKFile type="Collection"><Collection><DataSet timestep="0" file="a/../../b.vtu"/></Collection></VTKFile>
    ));
    try std.testing.expectError(error.InvalidPath, parsePvd(gpa,
        \\<VTKFile type="Collection"><Collection><DataSet timestep="0" file=""/></Collection></VTKFile>
    ));
    try std.testing.expectError(error.InvalidPath, parsePvd(gpa,
        "<VTKFile type=\"Collection\"><Collection><DataSet timestep=\"0\" file=\"a\x00b.vtu\"/></Collection></VTKFile>"));
}

test "fuzz pvd xml parser" {
    try std.testing.fuzz({}, struct {
        fn fuzzFn(_: void, smith: *std.testing.Smith) !void {
            var buf: [2048]u8 = undefined;
            const len = smith.slice(&buf);
            var coll = parsePvd(std.testing.allocator, buf[0..len]) catch return;
            coll.deinit(std.testing.allocator);
        }
    }.fuzzFn, .{});
}
