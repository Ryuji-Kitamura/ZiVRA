//! In-memory `.tar` / `.tar.gz` / `.tgz` / single `.gz` reader (FR-001).
//!
//! Pure Zig: gzip streams are inflated with `std.compress.flate` under bomb guards,
//! and POSIX ustar, PAX (`typeflag 'x'` path records), and GNU LongLink
//! (`typeflag 'L'`) headers are parsed with checksum validation. Entries are
//! zero-copy slices of the (mapped or inflated) TAR buffer.

const std = @import("std");
const flate = std.compress.flate;

pub const block_len = 512;

pub const TarLimits = struct {
    /// Maximum size of one TAR entry or of a single inflated `.gz` file.
    max_entry_bytes: u64 = 512 * 1024 * 1024,
    /// Maximum inflated size of a whole `.tar.gz` / `.tgz` stream.
    max_total_uncompressed_bytes: u64 = 2 * 1024 * 1024 * 1024,
    /// Maximum number of regular file entries kept from one archive.
    max_entries: u32 = 10_000,
    /// Maximum length of a GNU LongLink ('L') or PAX ('x') path payload (FR-002).
    max_name_bytes: usize = 64 * 1024,
};

pub const TarEntryInfo = struct {
    /// Archive-relative path (PAX / LongLink resolved, leading `./` stripped).
    /// Owned by the enclosing `TarArchive`.
    name: []const u8,
    /// Payload start inside `TarArchive.backing_bytes`.
    data_offset: usize,
    /// Payload length; `data_offset + size <= backing_bytes.len`.
    size: u64,
};

pub const ParseError = error{
    InvalidTar,
    TooManyEntries,
    EntryTooLarge,
    OutOfMemory,
};

pub const GzipError = error{
    InvalidGzip,
    DecompressionFailed,
    EntryTooLarge,
    OutOfMemory,
};

pub const OpenError = ParseError || GzipError;

/// Parsed view over a contiguous TAR buffer.
pub const TarArchive = struct {
    /// TAR bytes the entries point into. Borrowed (e.g. a `MappedFile`) unless
    /// `owns_backing` is true.
    backing_bytes: []const u8,
    /// True when `deinit` must `gpa.free(backing_bytes)` (inflated `.tar.gz` / `.tgz`).
    owns_backing: bool,
    entries: []TarEntryInfo,

    /// Parses the TAR headers of `bytes` (borrowed; must outlive the archive).
    ///
    /// Only regular files are kept. Directories, links, AppleDouble files (`._*`),
    /// `__MACOSX/` entries, and `.DS_Store` are skipped. Parsing stops at the first
    /// all-zero block or at the end of `bytes`.
    pub fn parse(gpa: std.mem.Allocator, bytes: []const u8, limits: TarLimits) ParseError!TarArchive {
        var list: std.ArrayList(TarEntryInfo) = .empty;
        errdefer {
            for (list.items) |item| gpa.free(item.name);
            list.deinit(gpa);
        }

        // Name from the preceding PAX `path` record or GNU LongLink header.
        var pending_name: ?[]u8 = null;
        defer if (pending_name) |n| gpa.free(n);

        var pos: usize = 0;
        while (true) {
            const remaining = bytes.len - pos;
            if (remaining < block_len) {
                // Tolerate a missing end-of-archive marker and short zero padding.
                if (isAllZero(bytes[pos..])) break;
                return error.InvalidTar;
            }

            const header = bytes[pos..][0..block_len];
            if (isAllZero(header)) break;
            if (!checksumMatches(header)) return error.InvalidTar;

            const size = parseHeaderSize(header[124..136]) orelse return error.InvalidTar;
            const data_start = pos + block_len;
            if (size > bytes.len - data_start) return error.InvalidTar;
            const size_usize: usize = @intCast(size);
            const padded = std.mem.alignForward(usize, size_usize, block_len);
            const data = bytes[data_start .. data_start + size_usize];
            pos = data_start + @min(padded, bytes.len - data_start);

            const typeflag = header[156];
            switch (typeflag) {
                'L' => {
                    // GNU LongLink: the payload is the next entry's full name.
                    // Checked before `dupe` so a crafted size cannot force a huge allocation.
                    if (size > limits.max_name_bytes) return error.EntryTooLarge;
                    const name = std.mem.sliceTo(data, 0);
                    if (pending_name) |n| gpa.free(n);
                    pending_name = null;
                    pending_name = try gpa.dupe(u8, name);
                },
                'x' => {
                    // PAX extended header: only the `path` record is used.
                    if (size > limits.max_name_bytes) return error.EntryTooLarge;
                    const path = paxPathRecord(data) orelse return error.InvalidTar;
                    if (path.len > 0) {
                        if (pending_name) |n| gpa.free(n);
                        pending_name = null;
                        pending_name = try gpa.dupe(u8, path);
                    }
                },
                'g' => {},
                '0', 0, '7' => {
                    const full_name = if (pending_name) |n| blk: {
                        pending_name = null;
                        break :blk n;
                    } else try ustarNameAlloc(gpa, header);
                    defer gpa.free(full_name);

                    const name = stripDotSlash(full_name);
                    if (isSkippedEntryName(name)) continue;
                    if (size > limits.max_entry_bytes) return error.EntryTooLarge;
                    if (list.items.len >= limits.max_entries) return error.TooManyEntries;

                    const owned = try gpa.dupe(u8, name);
                    errdefer gpa.free(owned);
                    try list.append(gpa, .{
                        .name = owned,
                        .data_offset = data_start,
                        .size = size,
                    });
                },
                else => {
                    // Directories, links, devices, FIFOs: a pending name belongs to them.
                    if (pending_name) |n| gpa.free(n);
                    pending_name = null;
                },
            }
        }

        return .{
            .backing_bytes = bytes,
            .owns_backing = false,
            .entries = try list.toOwnedSlice(gpa),
        };
    }

    /// Same as `parse`, but takes ownership of `bytes` on success
    /// (`owns_backing = true`). On error the caller still owns `bytes`.
    pub fn parseOwned(gpa: std.mem.Allocator, bytes: []u8, limits: TarLimits) ParseError!TarArchive {
        var arc = try parse(gpa, bytes, limits);
        arc.owns_backing = true;
        return arc;
    }

    /// Opens `bytes` as a plain TAR (borrowed) or, when it starts with the gzip
    /// magic `1F 8B`, inflates it under `max_total_uncompressed_bytes` into an
    /// owned buffer first.
    pub fn openBytes(gpa: std.mem.Allocator, bytes: []const u8, limits: TarLimits) OpenError!TarArchive {
        if (!isGzip(bytes)) return parse(gpa, bytes, limits);

        const inflated = try gunzipAlloc(gpa, bytes, limits.max_total_uncompressed_bytes);
        errdefer gpa.free(inflated);
        return try parseOwned(gpa, inflated, limits);
    }

    /// Releases entry names, the entry slice, and the backing buffer if owned.
    pub fn deinit(self: *TarArchive, gpa: std.mem.Allocator) void {
        for (self.entries) |entry| {
            gpa.free(entry.name);
        }
        gpa.free(self.entries);
        if (self.owns_backing) gpa.free(self.backing_bytes);
        self.* = .{
            .backing_bytes = &.{},
            .owns_backing = false,
            .entries = &.{},
        };
    }

    /// Finds an entry by exact path within the archive.
    pub fn findEntry(self: *const TarArchive, name: []const u8) ?TarEntryInfo {
        for (self.entries) |entry| {
            if (std.mem.eql(u8, entry.name, name)) return entry;
        }
        return null;
    }

    /// Returns the payload of `entry` as a zero-copy slice of `backing_bytes`.
    pub fn entryBytes(self: *const TarArchive, entry: TarEntryInfo) []const u8 {
        return self.backing_bytes[entry.data_offset..][0..@intCast(entry.size)];
    }
};

/// Returns true if `bytes` starts with the gzip magic `1F 8B`.
pub fn isGzip(bytes: []const u8) bool {
    return bytes.len >= 2 and bytes[0] == 0x1F and bytes[1] == 0x8B;
}

/// Returns true if `bytes` has the ustar magic (`"ustar"`) at offset 257.
pub fn looksLikeTar(bytes: []const u8) bool {
    return bytes.len >= block_len and std.mem.eql(u8, bytes[257..262], "ustar");
}

/// Inflates a gzip stream into an owned buffer of at most `max_bytes` bytes.
///
/// After reaching `max_bytes`, one more byte is probed so a stream that would
/// exceed the cap (gzip bomb) fails with `error.EntryTooLarge` without OOM.
pub fn gunzipAlloc(gpa: std.mem.Allocator, compressed: []const u8, max_bytes: u64) GzipError![]u8 {
    if (!isGzip(compressed)) return error.InvalidGzip;

    const cap: usize = @intCast(@min(max_bytes, @as(u64, std.math.maxInt(usize))));

    const window_buf = try gpa.alloc(u8, flate.max_window_len);
    defer gpa.free(window_buf);

    var in_reader: std.Io.Reader = .fixed(compressed);
    var decomp: flate.Decompress = .init(&in_reader, .gzip, window_buf);

    var inflated: std.ArrayList(u8) = .empty;
    errdefer inflated.deinit(gpa);
    // Pre-size from the trailer so an honest stream inflates without regrowth copies.
    try inflated.ensureTotalCapacityPrecise(gpa, gzipInitialCapacity(compressed, cap));

    var chunk: [16384]u8 = undefined;
    while (inflated.items.len < cap) {
        const want = @min(chunk.len, cap - inflated.items.len);
        const n = decomp.reader.readSliceShort(chunk[0..want]) catch
            return error.DecompressionFailed;
        if (n == 0) break;
        try inflated.appendSlice(gpa, chunk[0..n]);
    }

    // Probe one additional byte so streams exceeding `cap` fail immediately without OOM.
    if (inflated.items.len == cap) {
        var extra: [1]u8 = undefined;
        const extra_n = decomp.reader.readSliceShort(&extra) catch
            return error.DecompressionFailed;
        if (extra_n != 0) return error.EntryTooLarge;
    }

    return try inflated.toOwnedSlice(gpa);
}

/// The first `max_bytes` inflated bytes of the gzip stream `compressed` (all
/// of it when shorter), inflating no more than that (`013` FR-034).
pub fn gunzipHeadAlloc(gpa: std.mem.Allocator, compressed: []const u8, max_bytes: usize) GzipError![]u8 {
    if (!isGzip(compressed)) return error.InvalidGzip;
    const window_buf = try gpa.alloc(u8, flate.max_window_len);
    defer gpa.free(window_buf);
    var in_reader: std.Io.Reader = .fixed(compressed);
    var decomp: flate.Decompress = .init(&in_reader, .gzip, window_buf);
    const out = try gpa.alloc(u8, max_bytes);
    errdefer gpa.free(out);
    var n: usize = 0;
    while (n < out.len) {
        const got = decomp.reader.readSliceShort(out[n..]) catch return error.DecompressionFailed;
        if (got == 0) break;
        n += got;
    }
    return gpa.realloc(out, n);
}

/// Smallest gzip member: 10-byte header, 2-byte empty deflate block, 8-byte trailer.
const gzip_min_member_len = 18;
/// Upper bound of the DEFLATE expansion ratio (258-byte matches in ~2 bits).
const deflate_max_ratio = 1032;

/// Initial output capacity for `gunzipAlloc`: the trailer `ISIZE` (RFC 1952,
/// uncompressed length mod 2^32, little-endian), never trusted beyond `cap` or
/// `compressed.len * deflate_max_ratio`. Returns 0 for inputs too short to hold a
/// trailer. Only a hint: a wrapped (> 4 GiB) or multi-member stream still grows
/// up to `cap`, and a lying `ISIZE` cannot reserve more than the caps.
fn gzipInitialCapacity(compressed: []const u8, cap: usize) usize {
    if (compressed.len < gzip_min_member_len) return 0;
    const isize_u32 = std.mem.readInt(u32, compressed[compressed.len - 4 ..][0..4], .little);
    const ratio_cap = @as(u64, compressed.len) *| deflate_max_ratio;
    const hint = @min(@as(u64, isize_u32), @as(u64, cap), ratio_cap);
    return @intCast(hint);
}

/// Returns true for directory names and macOS metadata (`._*`, `__MACOSX/`, `.DS_Store`).
pub fn isSkippedEntryName(name: []const u8) bool {
    if (name.len == 0) return true;
    if (name[name.len - 1] == '/' or name[name.len - 1] == '\\') return true;

    var seg_it = std.mem.tokenizeAny(u8, name, "/\\");
    while (seg_it.next()) |seg| {
        if (std.mem.eql(u8, seg, "__MACOSX")) return true;
    }

    const last_sep = std.mem.lastIndexOfAny(u8, name, "/\\");
    const base = if (last_sep) |idx| name[idx + 1 ..] else name;
    if (std.mem.startsWith(u8, base, "._")) return true;
    if (std.mem.eql(u8, base, ".DS_Store")) return true;
    return false;
}

fn isAllZero(bytes: []const u8) bool {
    for (bytes) |b| {
        if (b != 0) return false;
    }
    return true;
}

fn stripDotSlash(name: []const u8) []const u8 {
    var out = name;
    while (out.len >= 2 and out[0] == '.' and out[1] == '/') out = out[2..];
    return out;
}

/// Verifies the header checksum: the unsigned byte sum with bytes `148..156`
/// counted as spaces (`0x20`).
fn checksumMatches(header: *const [block_len]u8) bool {
    const stored = parseOctal(header[148..156]) orelse return false;
    var sum: u64 = 0;
    for (header, 0..) |b, i| {
        sum += if (i >= 148 and i < 156) 0x20 else b;
    }
    return sum == stored;
}

/// Parses a NUL / space terminated octal field. Returns `null` for invalid digits or overflow.
fn parseOctal(field: []const u8) ?u64 {
    var i: usize = 0;
    while (i < field.len and (field[i] == ' ' or field[i] == 0)) : (i += 1) {}

    var value: u64 = 0;
    var digits: usize = 0;
    while (i < field.len) : (i += 1) {
        const c = field[i];
        if (c == ' ' or c == 0) break;
        if (c < '0' or c > '7') return null;
        value = std.math.mul(u64, value, 8) catch return null;
        value = std.math.add(u64, value, c - '0') catch return null;
        digits += 1;
    }
    // Only trailing spaces / NULs may follow the digits.
    while (i < field.len) : (i += 1) {
        if (field[i] != ' ' and field[i] != 0) return null;
    }
    if (digits == 0) return null;
    return value;
}

/// Parses the 12-byte size field: octal, or GNU base-256 when the high bit is set.
fn parseHeaderSize(field: *const [12]u8) ?u64 {
    if ((field[0] & 0x80) == 0) return parseOctal(field);
    if ((field[0] & 0x40) != 0) return null; // Negative base-256 values are invalid sizes.

    var value: u64 = field[0] & 0x3F;
    for (field[1..]) |b| {
        value = std.math.mul(u64, value, 256) catch return null;
        value = std.math.add(u64, value, b) catch return null;
    }
    return value;
}

/// Builds `prefix/name` (POSIX ustar) or `name` (v7 / GNU) from a header.
fn ustarNameAlloc(gpa: std.mem.Allocator, header: *const [block_len]u8) error{OutOfMemory}![]u8 {
    const name = std.mem.sliceTo(header[0..100], 0);
    // GNU (`"ustar  \x00"`) uses the prefix area for other fields.
    const is_posix = std.mem.eql(u8, header[257..263], "ustar\x00");
    const prefix = if (is_posix) std.mem.sliceTo(header[345..500], 0) else "";
    if (prefix.len == 0) return try gpa.dupe(u8, name);

    const out = try gpa.alloc(u8, prefix.len + 1 + name.len);
    @memcpy(out[0..prefix.len], prefix);
    out[prefix.len] = '/';
    @memcpy(out[prefix.len + 1 ..], name);
    return out;
}

/// Returns the value of the last `path` record (`"<len> path=<value>\n"`) of a PAX
/// header, `""` when there is none, or `null` when the records are malformed.
fn paxPathRecord(data: []const u8) ?[]const u8 {
    var path: []const u8 = "";
    var pos: usize = 0;
    while (pos < data.len) {
        // Trailing NUL padding ends the record list.
        if (data[pos] == 0) break;

        const space_rel = std.mem.indexOfScalar(u8, data[pos..], ' ') orelse return null;
        const rec_len = std.fmt.parseInt(usize, data[pos .. pos + space_rel], 10) catch return null;
        if (rec_len <= space_rel + 1 or rec_len > data.len - pos) return null;

        const record = data[pos .. pos + rec_len];
        if (record[record.len - 1] != '\n') return null;
        const kv = record[space_rel + 1 .. record.len - 1];
        const eq = std.mem.indexOfScalar(u8, kv, '=') orelse return null;
        if (std.mem.eql(u8, kv[0..eq], "path")) path = kv[eq + 1 ..];
        pos += rec_len;
    }
    return path;
}

// ---------------------------------------------------------------------------
// Unit tests & fuzz targets
// ---------------------------------------------------------------------------

const TestTarEntry = struct {
    name: []const u8,
    data: []const u8 = "",
    typeflag: u8 = '0',
    prefix: []const u8 = "",
};

fn testWriteOctal(field: []u8, value: u64) void {
    // `field.len - 1` octal digits followed by a NUL terminator.
    @memset(field, '0');
    field[field.len - 1] = 0;
    var v = value;
    var i: usize = field.len - 1;
    while (i > 0) {
        i -= 1;
        field[i] = '0' + @as(u8, @intCast(v & 7));
        v >>= 3;
    }
}

fn testFixChecksum(header: *[block_len]u8) void {
    @memset(header[148..156], ' ');
    var sum: u64 = 0;
    for (header) |b| sum += b;
    testWriteOctal(header[148..155], sum);
    header[155] = ' ';
}

fn testHeader(entry: TestTarEntry) [block_len]u8 {
    var header: [block_len]u8 = @splat(0);
    @memcpy(header[0..entry.name.len], entry.name);
    testWriteOctal(header[100..108], 0o644);
    testWriteOctal(header[108..116], 0);
    testWriteOctal(header[116..124], 0);
    testWriteOctal(header[124..136], entry.data.len);
    testWriteOctal(header[136..148], 0);
    header[156] = entry.typeflag;
    @memcpy(header[257..263], "ustar\x00");
    @memcpy(header[263..265], "00");
    @memcpy(header[345..][0..entry.prefix.len], entry.prefix);
    testFixChecksum(&header);
    return header;
}

fn testBuildTarAlloc(gpa: std.mem.Allocator, entries: []const TestTarEntry) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);

    for (entries) |entry| {
        const header = testHeader(entry);
        try out.appendSlice(gpa, &header);
        try out.appendSlice(gpa, entry.data);
        const pad = std.mem.alignForward(usize, entry.data.len, block_len) - entry.data.len;
        try out.appendNTimes(gpa, 0, pad);
    }
    // End-of-archive marker: two zero blocks.
    try out.appendNTimes(gpa, 0, 2 * block_len);
    return try out.toOwnedSlice(gpa);
}

/// Wraps `data` in a gzip member made of stored (uncompressed) deflate blocks,
/// so the fixture does not depend on the compressor API.
fn testGzipStoredAlloc(gpa: std.mem.Allocator, data: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);

    try out.appendSlice(gpa, &.{ 0x1F, 0x8B, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFF });

    var pos: usize = 0;
    while (true) {
        const n = @min(data.len - pos, 0xFFFF);
        const final = pos + n == data.len;
        var hdr: [5]u8 = undefined;
        hdr[0] = if (final) 0x01 else 0x00;
        std.mem.writeInt(u16, hdr[1..3], @intCast(n), .little);
        std.mem.writeInt(u16, hdr[3..5], ~@as(u16, @intCast(n)), .little);
        try out.appendSlice(gpa, &hdr);
        try out.appendSlice(gpa, data[pos .. pos + n]);
        pos += n;
        if (final) break;
    }

    var trailer: [8]u8 = undefined;
    std.mem.writeInt(u32, trailer[0..4], std.hash.Crc32.hash(data), .little);
    std.mem.writeInt(u32, trailer[4..8], @truncate(data.len), .little);
    try out.appendSlice(gpa, &trailer);
    return try out.toOwnedSlice(gpa);
}

/// Walks `bytes` like `TarArchive.parse` and recomputes every header checksum, so
/// mutated archives get past `checksumMatches` and reach the typeflag handlers.
fn testRepairHeaderChecksums(bytes: []u8) void {
    var pos: usize = 0;
    while (bytes.len - pos >= block_len) {
        const header = bytes[pos..][0..block_len];
        // An all-zero block ends the archive; repairing it would destroy the marker.
        if (isAllZero(header)) return;
        testFixChecksum(header);
        const size = parseHeaderSize(header[124..136]) orelse return;
        const data_start = pos + block_len;
        if (size > bytes.len - data_start) return;
        const size_usize: usize = @intCast(size);
        const padded = std.mem.alignForward(usize, size_usize, block_len);
        pos = data_start + @min(padded, bytes.len - data_start);
    }
}

/// Touches every entry of a parsed fuzz archive and checks the limit invariants.
fn testConsumeArchive(result: OpenError!TarArchive, limits: TarLimits) !void {
    var arc = result catch return;
    defer arc.deinit(std.testing.allocator);
    try std.testing.expect(arc.entries.len <= limits.max_entries);
    for (arc.entries) |entry| {
        try std.testing.expect(entry.size <= limits.max_entry_bytes);
        // ustar names are at most `prefix(155) + '/' + name(100)` bytes.
        try std.testing.expect(entry.name.len <= @max(limits.max_name_bytes, 256));
        try std.testing.expectEqual(entry.size, arc.entryBytes(entry).len);
    }
}

const fuzz_long_name = "deep/a_very_long_directory_name_that_exceeds_the_classic_one_hundred_byte_name_field/" ++
    "and_one_more_level/step_0003.vtk";
const fuzz_pax_path = std.fmt.comptimePrint("{d} path=pax/step_0004.vtu\n", .{"path=pax/step_0004.vtu\n".len + 3});
const fuzz_pax_mtime = "12 mtime=17\n";

/// Multi-entry seed for the TAR fuzzer: ustar prefix, GNU LongLink, PAX path,
/// PAX global header, LongLink followed by PAX, directory, symlink, AppleDouble.
const fuzz_seed_entries = [_]TestTarEntry{
    .{ .name = "sim/", .typeflag = '5' },
    .{ .name = "step_0001.vtk", .data = "one", .prefix = "sim" },
    .{ .name = "././@LongLink", .data = fuzz_long_name ++ "\x00", .typeflag = 'L' },
    .{ .name = "truncated_name.vtk", .data = "two" },
    .{ .name = "PaxHeaders/x", .data = fuzz_pax_path, .typeflag = 'x' },
    .{ .name = "short.vtu", .data = "three" },
    .{ .name = "PaxHeaders/g", .data = fuzz_pax_mtime, .typeflag = 'g' },
    .{ .name = "././@LongLink", .data = fuzz_long_name ++ "\x00", .typeflag = 'L' },
    .{ .name = "PaxHeaders/y", .data = fuzz_pax_mtime ++ fuzz_pax_path, .typeflag = 'x' },
    .{ .name = "both.vtk", .data = "four" },
    .{ .name = "sim/link.vtk", .typeflag = '2' },
    .{ .name = "sim/._step_0001.vtk", .data = "junk" },
};

test "TarArchive parses ustar, prefix, LongLink, PAX and skips metadata" {
    const gpa = std.testing.allocator;

    const long_name = "deep/a_very_long_directory_name_that_exceeds_the_classic_one_hundred_byte_name_field/" ++
        "and_one_more_level/step_0003.vtk";
    const pax_record = std.fmt.comptimePrint("{d} path=pax/step_0004.vtu\n", .{"path=pax/step_0004.vtu\n".len + 3});

    const tar_bytes = try testBuildTarAlloc(gpa, &.{
        .{ .name = "sim/", .typeflag = '5' },
        .{ .name = "./sim/step_0001.vtk", .data = "one" },
        .{ .name = "step_0002.csv", .data = "x,y,z\n", .prefix = "sim" },
        .{ .name = "././@LongLink", .data = long_name ++ "\x00", .typeflag = 'L' },
        .{ .name = "truncated_name.vtk", .data = "three" },
        .{ .name = "PaxHeaders/x", .data = pax_record, .typeflag = 'x' },
        .{ .name = "short.vtu", .data = "four" },
        .{ .name = "__MACOSX/sim/._step_0001.vtk", .data = "junk" },
        .{ .name = "sim/._step_0001.vtk", .data = "junk" },
        .{ .name = "sim/.DS_Store", .data = "junk" },
        .{ .name = "sim/link.vtk", .typeflag = '2' },
    });
    defer gpa.free(tar_bytes);

    try std.testing.expect(looksLikeTar(tar_bytes));

    var arc = try TarArchive.parse(gpa, tar_bytes, .{});
    defer arc.deinit(gpa);

    try std.testing.expect(!arc.owns_backing);
    try std.testing.expectEqual(@as(usize, 4), arc.entries.len);
    try std.testing.expectEqualStrings("sim/step_0001.vtk", arc.entries[0].name);
    try std.testing.expectEqualStrings("one", arc.entryBytes(arc.entries[0]));
    try std.testing.expectEqualStrings("sim/step_0002.csv", arc.entries[1].name);
    try std.testing.expectEqualStrings("x,y,z\n", arc.entryBytes(arc.entries[1]));
    try std.testing.expectEqualStrings(long_name, arc.entries[2].name);
    try std.testing.expectEqualStrings("three", arc.entryBytes(arc.entries[2]));
    try std.testing.expectEqualStrings("pax/step_0004.vtu", arc.entries[3].name);
    try std.testing.expectEqual(@as(u64, 4), arc.entries[3].size);

    const found = arc.findEntry("pax/step_0004.vtu") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("four", arc.entryBytes(found));
    try std.testing.expect(arc.findEntry("short.vtu") == null);
}

test "TarArchive rejects bad checksum, truncation, and enforces limits" {
    const gpa = std.testing.allocator;

    const tar_bytes = try testBuildTarAlloc(gpa, &.{
        .{ .name = "a.vtk", .data = "aaaa" },
        .{ .name = "b.vtk", .data = "bbbbbbbb" },
    });
    defer gpa.free(tar_bytes);

    // Corrupted header byte -> checksum mismatch.
    {
        const bad = try gpa.dupe(u8, tar_bytes);
        defer gpa.free(bad);
        bad[0] ^= 0x01;
        try std.testing.expectError(error.InvalidTar, TarArchive.parse(gpa, bad, .{}));
    }

    // Payload cut off before the declared size.
    try std.testing.expectError(error.InvalidTar, TarArchive.parse(gpa, tar_bytes[0 .. block_len + 2], .{}));

    // Non-tar bytes.
    var junk: [block_len]u8 = @splat('A');
    try std.testing.expectError(error.InvalidTar, TarArchive.parse(gpa, &junk, .{}));

    try std.testing.expectError(error.TooManyEntries, TarArchive.parse(gpa, tar_bytes, .{ .max_entries = 1 }));
    try std.testing.expectError(error.EntryTooLarge, TarArchive.parse(gpa, tar_bytes, .{ .max_entry_bytes = 4 }));

    // Missing end-of-archive marker is tolerated.
    var arc = try TarArchive.parse(gpa, tar_bytes[0 .. 4 * block_len], .{});
    defer arc.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 2), arc.entries.len);
}

test "TarArchive.openBytes inflates .tar.gz into an owned buffer" {
    const gpa = std.testing.allocator;

    const tar_bytes = try testBuildTarAlloc(gpa, &.{
        .{ .name = "run/step_1.vtk", .data = "first" },
        .{ .name = "run/step_2.vtk", .data = "second" },
    });
    defer gpa.free(tar_bytes);

    const gz_bytes = try testGzipStoredAlloc(gpa, tar_bytes);
    defer gpa.free(gz_bytes);
    try std.testing.expect(isGzip(gz_bytes));

    var arc = try TarArchive.openBytes(gpa, gz_bytes, .{});
    defer arc.deinit(gpa);
    try std.testing.expect(arc.owns_backing);
    try std.testing.expectEqual(@as(usize, 2), arc.entries.len);
    try std.testing.expectEqualStrings("second", arc.entryBytes(arc.entries[1]));

    // Plain TAR stays borrowed.
    var plain = try TarArchive.openBytes(gpa, tar_bytes, .{});
    defer plain.deinit(gpa);
    try std.testing.expect(!plain.owns_backing);
    try std.testing.expect(plain.backing_bytes.ptr == tar_bytes.ptr);

    // Gzip bomb guard on the whole stream.
    try std.testing.expectError(
        error.EntryTooLarge,
        TarArchive.openBytes(gpa, gz_bytes, .{ .max_total_uncompressed_bytes = block_len }),
    );
}

test "gunzipAlloc roundtrip, bomb probe, and invalid input" {
    const gpa = std.testing.allocator;

    var payload: [70_000]u8 = undefined;
    for (&payload, 0..) |*b, i| b.* = @truncate(i * 7);

    const gz = try testGzipStoredAlloc(gpa, &payload);
    defer gpa.free(gz);

    const out = try gunzipAlloc(gpa, gz, payload.len);
    defer gpa.free(out);
    try std.testing.expectEqualSlices(u8, &payload, out);

    try std.testing.expectError(error.EntryTooLarge, gunzipAlloc(gpa, gz, payload.len - 1));
    try std.testing.expectError(error.InvalidGzip, gunzipAlloc(gpa, "plain text", 1024));

    const truncated = gz[0 .. gz.len / 2];
    try std.testing.expectError(error.DecompressionFailed, gunzipAlloc(gpa, truncated, payload.len));
}

test "TarArchive rejects oversized LongLink and PAX names before allocating" {
    const gpa = std.testing.allocator;
    const limits: TarLimits = .{ .max_name_bytes = 16 };

    // At the limit (15 name bytes + NUL): accepted.
    {
        const tar_bytes = try testBuildTarAlloc(gpa, &.{
            .{ .name = "././@LongLink", .data = "0123456789abcde\x00", .typeflag = 'L' },
            .{ .name = "short.vtk", .data = "a" },
        });
        defer gpa.free(tar_bytes);
        var arc = try TarArchive.parse(gpa, tar_bytes, limits);
        defer arc.deinit(gpa);
        try std.testing.expectEqual(@as(usize, 1), arc.entries.len);
        try std.testing.expectEqualStrings("0123456789abcde", arc.entries[0].name);
    }

    // One byte over: rejected before any allocation (the first allocation would fail).
    {
        const tar_bytes = try testBuildTarAlloc(gpa, &.{
            .{ .name = "././@LongLink", .data = "0123456789abcdef\x00", .typeflag = 'L' },
            .{ .name = "short.vtk", .data = "a" },
        });
        defer gpa.free(tar_bytes);
        var failing = std.testing.FailingAllocator.init(gpa, .{ .fail_index = 0 });
        try std.testing.expectError(error.EntryTooLarge, TarArchive.parse(failing.allocator(), tar_bytes, limits));
    }

    // PAX header larger than the limit (26-byte `path` record).
    {
        const tar_bytes = try testBuildTarAlloc(gpa, &.{
            .{ .name = "PaxHeaders/x", .data = fuzz_pax_path, .typeflag = 'x' },
            .{ .name = "short.vtu", .data = "a" },
        });
        defer gpa.free(tar_bytes);
        var failing = std.testing.FailingAllocator.init(gpa, .{ .fail_index = 0 });
        try std.testing.expectError(error.EntryTooLarge, TarArchive.parse(failing.allocator(), tar_bytes, limits));
    }

    // Default limit: a 64 KiB + 1 LongLink payload is rejected.
    {
        const huge = try gpa.alloc(u8, 64 * 1024 + 1);
        defer gpa.free(huge);
        @memset(huge, 'a');
        const tar_bytes = try testBuildTarAlloc(gpa, &.{
            .{ .name = "././@LongLink", .data = huge, .typeflag = 'L' },
            .{ .name = "short.vtk", .data = "a" },
        });
        defer gpa.free(tar_bytes);
        try std.testing.expectError(error.EntryTooLarge, TarArchive.parse(gpa, tar_bytes, .{}));
    }
}

test "gzipInitialCapacity trusts ISIZE only up to the caps" {
    const gpa = std.testing.allocator;

    var payload: [1000]u8 = undefined;
    for (&payload, 0..) |*b, i| b.* = @truncate(i * 13);
    const gz = try testGzipStoredAlloc(gpa, &payload);
    defer gpa.free(gz);

    const no_cap = std.math.maxInt(usize);
    try std.testing.expectEqual(@as(usize, payload.len), gzipInitialCapacity(gz, no_cap));
    try std.testing.expectEqual(@as(usize, 100), gzipInitialCapacity(gz, 100));

    // A lying ISIZE is capped by the DEFLATE expansion bound.
    const lied = try gpa.dupe(u8, gz);
    defer gpa.free(lied);
    std.mem.writeInt(u32, lied[lied.len - 4 ..][0..4], std.math.maxInt(u32), .little);
    try std.testing.expectEqual(lied.len * deflate_max_ratio, gzipInitialCapacity(lied, no_cap));
    try std.testing.expectEqual(@as(usize, 4096), gzipInitialCapacity(lied, 4096));

    // Too short to hold a trailer: no hint.
    try std.testing.expectEqual(@as(usize, 0), gzipInitialCapacity(gz[0 .. gzip_min_member_len - 1], no_cap));
    try std.testing.expectEqual(@as(usize, 0), gzipInitialCapacity(&.{ 0x1F, 0x8B }, no_cap));

    // The honest stream still roundtrips; a lying one must not panic or leak
    // (whether the decoder rejects the ISIZE mismatch is up to `flate`).
    const out = try gunzipAlloc(gpa, gz, 1 << 20);
    defer gpa.free(out);
    try std.testing.expectEqualSlices(u8, &payload, out);
    if (gunzipAlloc(gpa, lied, 1 << 20)) |lied_out| {
        defer gpa.free(lied_out);
        try std.testing.expectEqualSlices(u8, &payload, lied_out);
    } else |err| {
        try std.testing.expect(err == error.DecompressionFailed);
    }
}

test "testRepairHeaderChecksums repairs every header of the multi-entry fuzz seed" {
    const gpa = std.testing.allocator;

    const tar_bytes = try testBuildTarAlloc(gpa, &fuzz_seed_entries);
    defer gpa.free(tar_bytes);

    // Change the uid of every header ("0000000" -> "1000000") so every checksum is stale.
    var pos: usize = 0;
    for (fuzz_seed_entries) |entry| {
        tar_bytes[pos + 108] = '1';
        pos += block_len + std.mem.alignForward(usize, entry.data.len, block_len);
    }
    try std.testing.expectError(error.InvalidTar, TarArchive.parse(gpa, tar_bytes, .{}));

    testRepairHeaderChecksums(tar_bytes);
    var arc = try TarArchive.parse(gpa, tar_bytes, .{});
    defer arc.deinit(gpa);

    // The last PAX `path` overrides the preceding LongLink of `both.vtk`.
    try std.testing.expectEqual(@as(usize, 4), arc.entries.len);
    try std.testing.expectEqualStrings("sim/step_0001.vtk", arc.entries[0].name);
    try std.testing.expectEqualStrings(fuzz_long_name, arc.entries[1].name);
    try std.testing.expectEqualStrings("pax/step_0004.vtu", arc.entries[2].name);
    try std.testing.expectEqualStrings("three", arc.entryBytes(arc.entries[2]));
    try std.testing.expectEqualStrings("pax/step_0004.vtu", arc.entries[3].name);
    try std.testing.expectEqualStrings("four", arc.entryBytes(arc.entries[3]));
}

test "isSkippedEntryName filters directories and AppleDouble metadata" {
    try std.testing.expect(isSkippedEntryName(""));
    try std.testing.expect(isSkippedEntryName("dir/"));
    try std.testing.expect(isSkippedEntryName("__MACOSX/a.vtk"));
    try std.testing.expect(isSkippedEntryName("sim/__MACOSX/a.vtk"));
    try std.testing.expect(isSkippedEntryName("sim/._a.vtk"));
    try std.testing.expect(isSkippedEntryName(".DS_Store"));
    try std.testing.expect(!isSkippedEntryName("sim/a.vtk"));
    try std.testing.expect(!isSkippedEntryName("._/a.vtk"));
}

test "fuzz tar archive reader" {
    try std.testing.fuzz({}, struct {
        fn fuzzFn(_: void, smith: *std.testing.Smith) !void {
            const gpa = std.testing.allocator;
            var buf: [4096]u8 = undefined;
            const len = smith.slice(&buf);
            const data = buf[0..len];

            const limits: TarLimits = .{
                .max_entry_bytes = 64 * 1024,
                .max_total_uncompressed_bytes = 256 * 1024,
                .max_entries = 64,
                .max_name_bytes = 1024,
            };

            // Multi-entry PAX + LongLink seed mutated by the input, with every header
            // checksum repaired so mutations reach the deep multi-block headers.
            // data[0]: bit 0 = also via gzip, bit 1 = truncate to data[1]/256,
            // bit 2 = lying gzip ISIZE. data[2..]: 3-byte ops (u16 LE offset, value).
            {
                const seed = try testBuildTarAlloc(gpa, &fuzz_seed_entries);
                defer gpa.free(seed);

                const control: u8 = if (len > 0) data[0] else 0;
                const script = if (len > 2) data[2..] else data[0..0];
                var op: usize = 0;
                while (op + 3 <= script.len) : (op += 3) {
                    const off = std.mem.readInt(u16, script[op..][0..2], .little) % seed.len;
                    seed[off] = script[op + 2];
                }

                var seed_len = seed.len;
                if ((control & 0x02) != 0 and len > 1) seed_len = seed.len * data[1] / 256;
                const mutated = seed[0..seed_len];
                testRepairHeaderChecksums(mutated);
                try testConsumeArchive(TarArchive.parse(gpa, mutated, limits), limits);

                if ((control & 0x01) != 0) {
                    const gz = try testGzipStoredAlloc(gpa, mutated);
                    defer gpa.free(gz);
                    if ((control & 0x04) != 0) {
                        std.mem.writeInt(u32, gz[gz.len - 4 ..][0..4], std.math.maxInt(u32), .little);
                    }
                    try testConsumeArchive(TarArchive.openBytes(gpa, gz, limits), limits);
                }
            }

            // Raw bytes (mostly rejected by the checksum) and the gzip path.
            try testConsumeArchive(TarArchive.openBytes(gpa, data, limits), limits);

            // Same bytes with every header checksum along the parse walk repaired.
            testRepairHeaderChecksums(data);
            try testConsumeArchive(TarArchive.parse(gpa, data, limits), limits);
        }
    }.fuzzFn, .{});
}

test "fuzz gzip decoder" {
    try std.testing.fuzz({}, struct {
        fn fuzzFn(_: void, smith: *std.testing.Smith) !void {
            var raw: [2046]u8 = undefined;
            const len = smith.slice(&raw);

            // Force the gzip magic so every input reaches the inflater.
            var buf: [2048]u8 = undefined;
            buf[0] = 0x1F;
            buf[1] = 0x8B;
            @memcpy(buf[2..][0..len], raw[0..len]);

            const out = gunzipAlloc(std.testing.allocator, buf[0 .. len + 2], 16 * 1024) catch return;
            std.testing.allocator.free(out);
        }
    }.fuzzFn, .{});
}

test "013 FR-034: gunzipHeadAlloc gives the first bytes of a gzip stream" {
    const gpa = std.testing.allocator;
    const data = "# vtk DataFile Version 3.0\nhead\nASCII\nDATASET POLYDATA\n";
    const gz = try testGzipStoredAlloc(gpa, data);
    defer gpa.free(gz);
    const head = try gunzipHeadAlloc(gpa, gz, 10);
    defer gpa.free(head);
    try std.testing.expectEqualStrings(data[0..10], head);
    const whole = try gunzipHeadAlloc(gpa, gz, 1000);
    defer gpa.free(whole);
    try std.testing.expectEqualStrings(data, whole);
}
