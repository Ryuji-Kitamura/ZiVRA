//! In-memory ZIP archive reader with ZIP64 support, bounded inflation,
//! CRC-32 verification, natural filename sorting, and dataset entry filtering.

const std = @import("std");
const flate = std.compress.flate;

pub const ZipLimits = struct {
    max_entry_bytes: u64 = 512 * 1024 * 1024,
    max_entries: u32 = 10_000,
    verify_crc32: bool = true,
};

pub const ZipEntryInfo = struct {
    name: []const u8,
    compression_method: u16,
    crc32: u32,
    compressed_size: u64,
    uncompressed_size: u64,
    local_header_offset: u64,
};

pub const ParseError = error{
    InvalidZip,
    TooManyEntries,
    UnsupportedZipFeature,
    OutOfMemory,
};

pub const ExtractError = error{
    InvalidZip,
    EncryptedEntry,
    EntryTooLarge,
    UnsupportedCompressionMethod,
    DecompressionFailed,
    SizeMismatch,
    CrcMismatch,
    OutOfMemory,
};

/// Parsed central directory view over an in-memory or memory-mapped ZIP buffer.
pub const ZipArchive = struct {
    bytes: []const u8,
    entries: []ZipEntryInfo,

    /// Parses the EOCD, optional ZIP64 EOCD, and Central Directory from `bytes`.
    pub fn parse(gpa: std.mem.Allocator, bytes: []const u8, limits: ZipLimits) ParseError!ZipArchive {
        if (bytes.len < 22) return error.InvalidZip;

        const eocd_offset = findEocdOffset(bytes) orelse return error.InvalidZip;
        const eocd = bytes[eocd_offset..][0..22];

        const disk_num = std.mem.readInt(u16, eocd[4..6], .little);
        const cd_disk = std.mem.readInt(u16, eocd[6..8], .little);
        const entries_on_disk_16 = std.mem.readInt(u16, eocd[8..10], .little);
        const total_entries_16 = std.mem.readInt(u16, eocd[10..12], .little);
        const cd_size_32 = std.mem.readInt(u32, eocd[12..16], .little);
        const cd_offset_32 = std.mem.readInt(u32, eocd[16..20], .little);

        var total_entries: u64 = total_entries_16;
        var cd_size: u64 = cd_size_32;
        var cd_offset: u64 = cd_offset_32;
        var cd_end_limit: usize = eocd_offset;

        // Check for optional ZIP64 EOCD Locator immediately preceding EOCD.
        var has_zip64_eocd = false;
        if (eocd_offset >= 20) {
            const loc = bytes[eocd_offset - 20 .. eocd_offset];
            if (std.mem.eql(u8, loc[0..4], "PK\x06\x07")) {
                has_zip64_eocd = true;
                const loc_disk = std.mem.readInt(u32, loc[4..8], .little);
                const z64_eocd_off = std.mem.readInt(u64, loc[8..16], .little);
                const total_disks = std.mem.readInt(u32, loc[16..20], .little);
                if (loc_disk != 0 or total_disks > 1) return error.UnsupportedZipFeature;

                const loc_offset: u64 = eocd_offset - 20;
                if (z64_eocd_off > loc_offset or loc_offset - z64_eocd_off < 56) {
                    return error.InvalidZip;
                }

                const zoff: usize = @intCast(z64_eocd_off);
                const z64 = bytes[zoff..];
                if (!std.mem.eql(u8, z64[0..4], "PK\x06\x06")) return error.InvalidZip;

                const rec_size = std.mem.readInt(u64, z64[4..12], .little);
                if (rec_size < 44 or rec_size > loc_offset - z64_eocd_off - 12) {
                    return error.InvalidZip;
                }

                const z_disk = std.mem.readInt(u32, z64[16..20], .little);
                const z_cd_disk = std.mem.readInt(u32, z64[20..24], .little);
                const z_entries_disk = std.mem.readInt(u64, z64[24..32], .little);
                total_entries = std.mem.readInt(u64, z64[32..40], .little);
                cd_size = std.mem.readInt(u64, z64[40..48], .little);
                cd_offset = std.mem.readInt(u64, z64[48..56], .little);

                if (z_disk != 0 or z_cd_disk != 0) return error.UnsupportedZipFeature;
                if (z_entries_disk != total_entries) return error.InvalidZip;

                cd_end_limit = zoff;
            }
        }

        if (!has_zip64_eocd) {
            if (disk_num != 0 or cd_disk != 0) return error.UnsupportedZipFeature;
            if (entries_on_disk_16 != total_entries_16) return error.InvalidZip;
            if (total_entries_16 == 0xFFFF or cd_size_32 == 0xFFFFFFFF or cd_offset_32 == 0xFFFFFFFF) {
                return error.InvalidZip;
            }
        }

        if (total_entries > limits.max_entries) return error.TooManyEntries;
        if (cd_offset > cd_end_limit or cd_size > cd_end_limit - cd_offset) {
            return error.InvalidZip;
        }

        const cd_start: usize = @intCast(cd_offset);
        const cd_len: usize = @intCast(cd_size);
        const cd_slice = bytes[cd_start .. cd_start + cd_len];

        var list: std.ArrayList(ZipEntryInfo) = .empty;
        errdefer {
            for (list.items) |item| gpa.free(item.name);
            list.deinit(gpa);
        }
        try list.ensureTotalCapacity(gpa, @intCast(total_entries));

        var pos: usize = 0;
        var idx: u64 = 0;
        while (idx < total_entries) : (idx += 1) {
            if (cd_slice.len - pos < 46) return error.InvalidZip;
            const hdr = cd_slice[pos..][0..46];
            if (!std.mem.eql(u8, hdr[0..4], "PK\x01\x02")) return error.InvalidZip;

            const flags = std.mem.readInt(u16, hdr[8..10], .little);
            const method = std.mem.readInt(u16, hdr[10..12], .little);
            const crc32 = std.mem.readInt(u32, hdr[16..20], .little);
            const comp_32 = std.mem.readInt(u32, hdr[20..24], .little);
            const uncomp_32 = std.mem.readInt(u32, hdr[24..28], .little);
            const name_len = std.mem.readInt(u16, hdr[28..30], .little);
            const extra_len = std.mem.readInt(u16, hdr[30..32], .little);
            const comment_len = std.mem.readInt(u16, hdr[32..34], .little);
            const disk_start_16 = std.mem.readInt(u16, hdr[34..36], .little);
            const local_off_32 = std.mem.readInt(u32, hdr[42..46], .little);

            const var_len = @as(usize, name_len) + @as(usize, extra_len) + @as(usize, comment_len);
            if (cd_slice.len - (pos + 46) < var_len) return error.InvalidZip;

            const name = cd_slice[pos + 46 .. pos + 46 + name_len];
            const extra = cd_slice[pos + 46 + name_len .. pos + 46 + name_len + extra_len];
            pos += 46 + var_len;

            var comp_size: u64 = comp_32;
            var uncomp_size: u64 = uncomp_32;
            var local_off: u64 = local_off_32;

            const needs_z64 = (uncomp_32 == 0xFFFFFFFF) or
                (comp_32 == 0xFFFFFFFF) or
                (local_off_32 == 0xFFFFFFFF) or
                (disk_start_16 == 0xFFFF);
            if (needs_z64) {
                const z64_fields = parseZip64ExtraField(
                    extra,
                    uncomp_32 == 0xFFFFFFFF,
                    comp_32 == 0xFFFFFFFF,
                    local_off_32 == 0xFFFFFFFF,
                    disk_start_16 == 0xFFFF,
                ) orelse continue;
                if (z64_fields.uncompressed_size) |v| uncomp_size = v;
                if (z64_fields.compressed_size) |v| comp_size = v;
                if (z64_fields.local_header_offset) |v| local_off = v;
            }

            // Skip encrypted entries and directory entries.
            if ((flags & 0x0001) != 0) continue;
            if (name.len == 0 or name[name.len - 1] == '/' or name[name.len - 1] == '\\') continue;

            // Skip entries with invalid local header or payload bounds.
            if (local_off >= cd_start) continue;
            if (cd_start - @as(usize, @intCast(local_off)) < 30) continue;
            if (comp_size > (cd_start - @as(usize, @intCast(local_off)) - 30)) continue;

            const owned_name = try gpa.dupe(u8, name);
            errdefer gpa.free(owned_name);

            list.appendAssumeCapacity(.{
                .name = owned_name,
                .compression_method = method,
                .crc32 = crc32,
                .compressed_size = comp_size,
                .uncompressed_size = uncomp_size,
                .local_header_offset = local_off,
            });
        }

        if (pos != cd_slice.len) return error.InvalidZip;

        return .{
            .bytes = bytes,
            .entries = try list.toOwnedSlice(gpa),
        };
    }

    /// Releases all entry name strings and the entry slice.
    pub fn deinit(self: *ZipArchive, gpa: std.mem.Allocator) void {
        for (self.entries) |entry| {
            gpa.free(entry.name);
        }
        gpa.free(self.entries);
        self.* = .{
            .bytes = &.{},
            .entries = &.{},
        };
    }

    /// Finds an entry by exact path within the archive.
    pub fn findEntry(self: *const ZipArchive, name: []const u8) ?ZipEntryInfo {
        for (self.entries) |entry| {
            if (std.mem.eql(u8, entry.name, name)) return entry;
        }
        return null;
    }

    /// The first `max_bytes` bytes of `entry` (all of it when shorter),
    /// inflating no more than that (`013` FR-034: the head of a step). The
    /// size and the CRC-32 are not checked, as the rest is not read.
    pub fn extractEntryHeadAlloc(
        self: *const ZipArchive,
        gpa: std.mem.Allocator,
        entry: ZipEntryInfo,
        max_bytes: usize,
    ) ExtractError![]u8 {
        if (entry.local_header_offset > self.bytes.len or self.bytes.len - entry.local_header_offset < 30) return error.InvalidZip;
        const off: usize = @intCast(entry.local_header_offset);
        const lfh = self.bytes[off..][0..30];
        if (!std.mem.eql(u8, lfh[0..4], "PK\x03\x04")) return error.InvalidZip;
        if ((std.mem.readInt(u16, lfh[6..8], .little) & 0x0001) != 0) return error.EncryptedEntry;
        const header_bytes: u64 = 30 + @as(u64, std.mem.readInt(u16, lfh[26..28], .little)) + @as(u64, std.mem.readInt(u16, lfh[28..30], .little));
        if (header_bytes > self.bytes.len - entry.local_header_offset) return error.InvalidZip;
        const data_start: usize = off + @as(usize, @intCast(header_bytes));
        if (entry.compressed_size > self.bytes.len - data_start) return error.InvalidZip;
        const payload = self.bytes[data_start .. data_start + @as(usize, @intCast(entry.compressed_size))];
        switch (entry.compression_method) {
            0 => return gpa.dupe(u8, payload[0..@min(payload.len, max_bytes)]),
            8 => {
                const window_buf = try gpa.alloc(u8, flate.max_window_len);
                defer gpa.free(window_buf);
                var in_reader: std.Io.Reader = .fixed(payload);
                var decomp: flate.Decompress = .init(&in_reader, .raw, window_buf);
                const out = try gpa.alloc(u8, max_bytes);
                errdefer gpa.free(out);
                var n: usize = 0;
                while (n < out.len) {
                    const got = decomp.reader.readSliceShort(out[n..]) catch return error.DecompressionFailed;
                    if (got == 0) break;
                    n += got;
                }
                return gpa.realloc(out, n);
            },
            else => return error.UnsupportedCompressionMethod,
        }
    }

    /// Validates the Local File Header, extracts/inflates `entry` under `limits`,
    /// and verifies uncompressed size and optional CRC-32.
    pub fn extractEntryAlloc(
        self: *const ZipArchive,
        gpa: std.mem.Allocator,
        entry: ZipEntryInfo,
        limits: ZipLimits,
    ) ExtractError![]u8 {
        if (entry.uncompressed_size > limits.max_entry_bytes) return error.EntryTooLarge;
        if (entry.uncompressed_size > std.math.maxInt(usize)) return error.EntryTooLarge;

        if (entry.local_header_offset > self.bytes.len) return error.InvalidZip;
        if (self.bytes.len - entry.local_header_offset < 30) return error.InvalidZip;

        const off: usize = @intCast(entry.local_header_offset);
        const lfh = self.bytes[off..][0..30];
        if (!std.mem.eql(u8, lfh[0..4], "PK\x03\x04")) return error.InvalidZip;

        const lfh_flags = std.mem.readInt(u16, lfh[6..8], .little);
        if ((lfh_flags & 0x0001) != 0) return error.EncryptedEntry;

        const lfh_name_len = std.mem.readInt(u16, lfh[26..28], .little);
        const lfh_extra_len = std.mem.readInt(u16, lfh[28..30], .little);
        const header_bytes: u64 = 30 + @as(u64, lfh_name_len) + @as(u64, lfh_extra_len);
        if (header_bytes > self.bytes.len - entry.local_header_offset) return error.InvalidZip;

        const data_start: usize = off + @as(usize, @intCast(header_bytes));
        if (entry.compressed_size > self.bytes.len - data_start) return error.InvalidZip;

        const payload = self.bytes[data_start .. data_start + @as(usize, @intCast(entry.compressed_size))];

        const out = switch (entry.compression_method) {
            0 => blk: {
                if (entry.compressed_size != entry.uncompressed_size) return error.InvalidZip;
                break :blk try gpa.dupe(u8, payload);
            },
            8 => blk: {
                const cap_u64 = @min(limits.max_entry_bytes, entry.uncompressed_size);
                const cap: usize = @intCast(cap_u64);

                const window_buf = try gpa.alloc(u8, flate.max_window_len);
                defer gpa.free(window_buf);

                var in_reader: std.Io.Reader = .fixed(payload);
                var decomp: flate.Decompress = .init(&in_reader, .raw, window_buf);

                var inflated: std.ArrayList(u8) = .empty;
                errdefer inflated.deinit(gpa);

                var chunk: [16384]u8 = undefined;
                while (inflated.items.len < cap) {
                    const want = @min(chunk.len, cap - inflated.items.len);
                    const n = decomp.reader.readSliceShort(chunk[0..want]) catch
                        return error.DecompressionFailed;
                    if (n == 0) break;
                    try inflated.appendSlice(gpa, chunk[0..n]);
                }

                // Probe one additional byte so inflated streams exceeding `cap`
                // (ZIP bombs or mismatched sizes) fail immediately without OOM.
                if (inflated.items.len == cap) {
                    var extra: [1]u8 = undefined;
                    const extra_n = decomp.reader.readSliceShort(&extra) catch
                        return error.DecompressionFailed;
                    if (extra_n != 0) return error.EntryTooLarge;
                }

                if (inflated.items.len != entry.uncompressed_size) return error.SizeMismatch;
                break :blk try inflated.toOwnedSlice(gpa);
            },
            else => return error.UnsupportedCompressionMethod,
        };
        errdefer gpa.free(out);

        if (limits.verify_crc32) {
            if (std.hash.Crc32.hash(out) != entry.crc32) return error.CrcMismatch;
        }
        return out;
    }
};

fn findEocdOffset(bytes: []const u8) ?usize {
    const search_window = @min(bytes.len, 65557);
    const min_offset = bytes.len - search_window;
    var i: usize = bytes.len - 22;
    while (true) {
        if (std.mem.eql(u8, bytes[i..][0..4], "PK\x05\x06")) {
            const comment_len = std.mem.readInt(u16, bytes[i + 20 ..][0..2], .little);
            if (i + 22 + comment_len == bytes.len) {
                return i;
            }
        }
        if (i == min_offset) break;
        i -= 1;
    }
    return null;
}

const Zip64Extra = struct {
    uncompressed_size: ?u64 = null,
    compressed_size: ?u64 = null,
    local_header_offset: ?u64 = null,
};

fn parseZip64ExtraField(
    extra: []const u8,
    need_uncomp: bool,
    need_comp: bool,
    need_local_off: bool,
    need_disk_start: bool,
) ?Zip64Extra {
    var pos: usize = 0;
    while (extra.len - pos >= 4) {
        const tag = std.mem.readInt(u16, extra[pos..][0..2], .little);
        const size = std.mem.readInt(u16, extra[pos + 2 ..][0..2], .little);
        pos += 4;
        if (extra.len - pos < size) return null;
        const body = extra[pos .. pos + size];
        pos += size;

        if (tag != 0x0001) continue;

        var fpos: usize = 0;
        var res: Zip64Extra = .{};
        if (need_uncomp) {
            if (body.len - fpos < 8) return null;
            res.uncompressed_size = std.mem.readInt(u64, body[fpos..][0..8], .little);
            fpos += 8;
        }
        if (need_comp) {
            if (body.len - fpos < 8) return null;
            res.compressed_size = std.mem.readInt(u64, body[fpos..][0..8], .little);
            fpos += 8;
        }
        if (need_local_off) {
            if (body.len - fpos < 8) return null;
            res.local_header_offset = std.mem.readInt(u64, body[fpos..][0..8], .little);
            fpos += 8;
        }
        if (need_disk_start) {
            if (body.len - fpos < 4) return null;
            const disk_start = std.mem.readInt(u32, body[fpos..][0..4], .little);
            if (disk_start != 0) return null;
        }
        return res;
    }
    return null;
}

/// Natural filename comparison: ASCII case-insensitive text with embedded digit runs
/// compared by numeric magnitude (leading zeros stripped, tie-broken by digit count / lex).
pub fn naturalLessThan(a: []const u8, b: []const u8) bool {
    var ia: usize = 0;
    var ib: usize = 0;

    while (ia < a.len and ib < b.len) {
        const ca = a[ia];
        const cb = b[ib];
        if (std.ascii.isDigit(ca) and std.ascii.isDigit(cb)) {
            var end_a = ia;
            while (end_a < a.len and std.ascii.isDigit(a[end_a])) : (end_a += 1) {}
            var end_b = ib;
            while (end_b < b.len and std.ascii.isDigit(b[end_b])) : (end_b += 1) {}

            const run_a = a[ia..end_a];
            const run_b = b[ib..end_b];

            const sig_a = std.mem.trimStart(u8, run_a, "0");
            const sig_b = std.mem.trimStart(u8, run_b, "0");

            if (sig_a.len != sig_b.len) return sig_a.len < sig_b.len;
            const ord = std.mem.order(u8, sig_a, sig_b);
            if (ord != .eq) return ord == .lt;

            if (run_a.len != run_b.len) return run_a.len < run_b.len;

            ia = end_a;
            ib = end_b;
        } else {
            const la = std.ascii.toLower(ca);
            const lb = std.ascii.toLower(cb);
            if (la != lb) return la < lb;
            ia += 1;
            ib += 1;
        }
    }

    if (ia != a.len or ib != b.len) return ia == a.len;
    return std.mem.order(u8, a, b) == .lt;
}

/// Returns true if `name` is a safe, non-hidden dataset entry with a supported extension.
pub fn isSupportedDatasetEntry(name: []const u8) bool {
    if (name.len == 0) return false;
    if (std.mem.indexOfScalar(u8, name, 0) != null) return false;
    if (std.mem.startsWith(u8, name, "__MACOSX/")) return false;
    if (name[0] == '/' or name[0] == '\\') return false;

    var seg_it = std.mem.tokenizeAny(u8, name, "/\\");
    while (seg_it.next()) |seg| {
        if (std.mem.eql(u8, seg, "..")) return false;
    }

    const last_sep = std.mem.lastIndexOfAny(u8, name, "/\\");
    const base = if (last_sep) |idx| name[idx + 1 ..] else name;
    if (base.len == 0) return false;
    if (base[0] == '.') return false;

    return hasExtensionIgnoreCase(base, ".vtk") or
        hasExtensionIgnoreCase(base, ".vtu") or
        hasExtensionIgnoreCase(base, ".vtp") or
        hasExtensionIgnoreCase(base, ".vti") or
        hasExtensionIgnoreCase(base, ".vts") or
        hasExtensionIgnoreCase(base, ".vtr") or
        hasExtensionIgnoreCase(base, ".csv") or
        hasExtensionIgnoreCase(base, ".pvd");
}

fn hasExtensionIgnoreCase(name: []const u8, ext: []const u8) bool {
    if (name.len < ext.len) return false;
    return std.ascii.eqlIgnoreCase(name[name.len - ext.len ..], ext);
}

// ---------------------------------------------------------------------------
// Unit tests & fuzz target
// ---------------------------------------------------------------------------

const TestEntrySpec = struct {
    name: []const u8,
    data: []const u8,
    method: u16, // 0 = STORE, 8 = DEFLATE
    override_uncomp_size: ?u32 = null,
    override_crc: ?u32 = null,
};

fn testDeflateRawAlloc(gpa: std.mem.Allocator, src: []const u8) ![]u8 {
    const out_cap = @max(src.len * 2 + 128, 256);
    const out_buf = try gpa.alloc(u8, out_cap);
    defer gpa.free(out_buf);

    var out_w: std.Io.Writer = .fixed(out_buf);
    const comp_buf = try gpa.alloc(u8, flate.max_window_len);
    defer gpa.free(comp_buf);

    var comp = try flate.Compress.init(&out_w, comp_buf, .raw, .default);
    try comp.writer.writeAll(src);
    try comp.finish();

    return try gpa.dupe(u8, out_w.buffered());
}

fn testBuildZipAlloc(gpa: std.mem.Allocator, specs: []const TestEntrySpec) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);

    const CdMeta = struct {
        name: []const u8,
        method: u16,
        crc: u32,
        comp_size: u32,
        uncomp_size: u32,
        local_off: u32,
    };

    var cd_list: std.ArrayList(CdMeta) = .empty;
    defer cd_list.deinit(gpa);

    for (specs) |spec| {
        const compressed = switch (spec.method) {
            0 => try gpa.dupe(u8, spec.data),
            8 => try testDeflateRawAlloc(gpa, spec.data),
            else => unreachable,
        };
        defer gpa.free(compressed);

        const crc = spec.override_crc orelse std.hash.Crc32.hash(spec.data);
        const uncomp_size: u32 = spec.override_uncomp_size orelse @intCast(spec.data.len);
        const comp_size: u32 = @intCast(compressed.len);
        const local_off: u32 = @intCast(out.items.len);

        var lfh: [30]u8 = @splat(0);
        @memcpy(lfh[0..4], "PK\x03\x04");
        std.mem.writeInt(u16, lfh[4..6], 20, .little);
        std.mem.writeInt(u16, lfh[8..10], spec.method, .little);
        std.mem.writeInt(u32, lfh[14..18], crc, .little);
        std.mem.writeInt(u32, lfh[18..22], comp_size, .little);
        std.mem.writeInt(u32, lfh[22..26], uncomp_size, .little);
        std.mem.writeInt(u16, lfh[26..28], @intCast(spec.name.len), .little);

        try out.appendSlice(gpa, &lfh);
        try out.appendSlice(gpa, spec.name);
        try out.appendSlice(gpa, compressed);

        try cd_list.append(gpa, .{
            .name = spec.name,
            .method = spec.method,
            .crc = crc,
            .comp_size = comp_size,
            .uncomp_size = uncomp_size,
            .local_off = local_off,
        });
    }

    const cd_offset: u32 = @intCast(out.items.len);
    for (cd_list.items) |meta| {
        var cdh: [46]u8 = @splat(0);
        @memcpy(cdh[0..4], "PK\x01\x02");
        std.mem.writeInt(u16, cdh[4..6], 20, .little);
        std.mem.writeInt(u16, cdh[6..8], 20, .little);
        std.mem.writeInt(u16, cdh[10..12], meta.method, .little);
        std.mem.writeInt(u32, cdh[16..20], meta.crc, .little);
        std.mem.writeInt(u32, cdh[20..24], meta.comp_size, .little);
        std.mem.writeInt(u32, cdh[24..28], meta.uncomp_size, .little);
        std.mem.writeInt(u16, cdh[28..30], @intCast(meta.name.len), .little);
        std.mem.writeInt(u32, cdh[42..46], meta.local_off, .little);

        try out.appendSlice(gpa, &cdh);
        try out.appendSlice(gpa, meta.name);
    }

    const cd_size: u32 = @intCast(out.items.len - cd_offset);
    var eocd: [22]u8 = @splat(0);
    @memcpy(eocd[0..4], "PK\x05\x06");
    std.mem.writeInt(u16, eocd[8..10], @intCast(cd_list.items.len), .little);
    std.mem.writeInt(u16, eocd[10..12], @intCast(cd_list.items.len), .little);
    std.mem.writeInt(u32, eocd[12..16], cd_size, .little);
    std.mem.writeInt(u32, eocd[16..20], cd_offset, .little);
    try out.appendSlice(gpa, &eocd);

    return try out.toOwnedSlice(gpa);
}

test "ZipArchive STORE and DEFLATE roundtrip, CRC rejection, and bomb cap" {
    const gpa = std.testing.allocator;

    const payload_store = "x,y,z\n1,2,3\n";
    const unit = "0.0 0.0 0.0\n";
    var payload_deflate_buf: [unit.len * 64]u8 = undefined;
    for (0..64) |k| @memcpy(payload_deflate_buf[k * unit.len ..][0..unit.len], unit);
    const payload_deflate: []const u8 = &payload_deflate_buf;

    // 1. Valid STORE + DEFLATE archive.
    {
        const zip_bytes = try testBuildZipAlloc(gpa, &.{
            .{ .name = "step_1.csv", .data = payload_store, .method = 0 },
            .{ .name = "step_2.vtk", .data = payload_deflate, .method = 8 },
        });
        defer gpa.free(zip_bytes);

        var arc = try ZipArchive.parse(gpa, zip_bytes, .{});
        defer arc.deinit(gpa);

        try std.testing.expectEqual(@as(usize, 2), arc.entries.len);

        const out0 = try arc.extractEntryAlloc(gpa, arc.entries[0], .{});
        defer gpa.free(out0);
        try std.testing.expectEqualStrings(payload_store, out0);

        const out1 = try arc.extractEntryAlloc(gpa, arc.entries[1], .{});
        defer gpa.free(out1);
        try std.testing.expectEqualStrings(payload_deflate, out1);
    }

    // 2. CRC mismatch rejection (and bypass when verify_crc32 = false).
    {
        const zip_bytes = try testBuildZipAlloc(gpa, &.{
            .{ .name = "bad_crc.csv", .data = payload_store, .method = 8, .override_crc = 0xDEADBEEF },
        });
        defer gpa.free(zip_bytes);

        var arc = try ZipArchive.parse(gpa, zip_bytes, .{});
        defer arc.deinit(gpa);

        try std.testing.expectError(error.CrcMismatch, arc.extractEntryAlloc(gpa, arc.entries[0], .{ .verify_crc32 = true }));

        const ok = try arc.extractEntryAlloc(gpa, arc.entries[0], .{ .verify_crc32 = false });
        defer gpa.free(ok);
        try std.testing.expectEqualStrings(payload_store, ok);
    }

    // 3. ZIP bomb rejection via max_entry_bytes (both header check and streaming deflate cap).
    {
        const zip_bytes = try testBuildZipAlloc(gpa, &.{
            .{ .name = "big.vtk", .data = payload_deflate, .method = 8 },
            .{ .name = "lying_bomb.vtk", .data = payload_deflate, .method = 8, .override_uncomp_size = 16 },
        });
        defer gpa.free(zip_bytes);

        var arc = try ZipArchive.parse(gpa, zip_bytes, .{});
        defer arc.deinit(gpa);

        try std.testing.expectError(
            error.EntryTooLarge,
            arc.extractEntryAlloc(gpa, arc.entries[0], .{ .max_entry_bytes = 64 }),
        );
        try std.testing.expectError(
            error.EntryTooLarge,
            arc.extractEntryAlloc(gpa, arc.entries[1], .{ .max_entry_bytes = 4096 }),
        );
    }
}

test "ZipArchive parses ZIP64 EOCD, Locator, and 0x0001 extra field" {
    const gpa = std.testing.allocator;
    const payload = "x,y,z\n1,2,3\n";
    const name = "step_1.csv";
    const crc = std.hash.Crc32.hash(payload);

    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(gpa);

    // Local File Header at offset 0.
    var lfh: [30]u8 = @splat(0);
    @memcpy(lfh[0..4], "PK\x03\x04");
    std.mem.writeInt(u16, lfh[4..6], 45, .little);
    std.mem.writeInt(u32, lfh[14..18], crc, .little);
    std.mem.writeInt(u32, lfh[18..22], @intCast(payload.len), .little);
    std.mem.writeInt(u32, lfh[22..26], @intCast(payload.len), .little);
    std.mem.writeInt(u16, lfh[26..28], @intCast(name.len), .little);
    try buf.appendSlice(gpa, &lfh);
    try buf.appendSlice(gpa, name);
    try buf.appendSlice(gpa, payload);

    // Central Directory Header with 0xFFFFFFFF sentinels and 0x0001 extra field.
    const cd_offset = buf.items.len;
    var extra: [28]u8 = undefined;
    std.mem.writeInt(u16, extra[0..2], 0x0001, .little);
    std.mem.writeInt(u16, extra[2..4], 24, .little);
    std.mem.writeInt(u64, extra[4..12], payload.len, .little);
    std.mem.writeInt(u64, extra[12..20], payload.len, .little);
    std.mem.writeInt(u64, extra[20..28], 0, .little);

    var cdh: [46]u8 = @splat(0);
    @memcpy(cdh[0..4], "PK\x01\x02");
    std.mem.writeInt(u16, cdh[4..6], 45, .little);
    std.mem.writeInt(u16, cdh[6..8], 45, .little);
    std.mem.writeInt(u32, cdh[16..20], crc, .little);
    std.mem.writeInt(u32, cdh[20..24], 0xFFFFFFFF, .little);
    std.mem.writeInt(u32, cdh[24..28], 0xFFFFFFFF, .little);
    std.mem.writeInt(u16, cdh[28..30], @intCast(name.len), .little);
    std.mem.writeInt(u16, cdh[30..32], @intCast(extra.len), .little);
    std.mem.writeInt(u32, cdh[42..46], 0xFFFFFFFF, .little);
    try buf.appendSlice(gpa, &cdh);
    try buf.appendSlice(gpa, name);
    try buf.appendSlice(gpa, &extra);
    const cd_size = buf.items.len - cd_offset;

    // ZIP64 EOCD (56 bytes).
    const z64_eocd_offset = buf.items.len;
    var z64_eocd: [56]u8 = @splat(0);
    @memcpy(z64_eocd[0..4], "PK\x06\x06");
    std.mem.writeInt(u64, z64_eocd[4..12], 44, .little);
    std.mem.writeInt(u16, z64_eocd[12..14], 45, .little);
    std.mem.writeInt(u16, z64_eocd[14..16], 45, .little);
    std.mem.writeInt(u64, z64_eocd[24..32], 1, .little);
    std.mem.writeInt(u64, z64_eocd[32..40], 1, .little);
    std.mem.writeInt(u64, z64_eocd[40..48], @intCast(cd_size), .little);
    std.mem.writeInt(u64, z64_eocd[48..56], @intCast(cd_offset), .little);
    try buf.appendSlice(gpa, &z64_eocd);

    // ZIP64 EOCD Locator (20 bytes).
    var z64_loc: [20]u8 = @splat(0);
    @memcpy(z64_loc[0..4], "PK\x06\x07");
    std.mem.writeInt(u64, z64_loc[8..16], @intCast(z64_eocd_offset), .little);
    std.mem.writeInt(u32, z64_loc[16..20], 1, .little);
    try buf.appendSlice(gpa, &z64_loc);

    // Standard EOCD with 0xFFFF / 0xFFFFFFFF sentinels.
    var eocd: [22]u8 = @splat(0);
    @memcpy(eocd[0..4], "PK\x05\x06");
    std.mem.writeInt(u16, eocd[8..10], 0xFFFF, .little);
    std.mem.writeInt(u16, eocd[10..12], 0xFFFF, .little);
    std.mem.writeInt(u32, eocd[12..16], 0xFFFFFFFF, .little);
    std.mem.writeInt(u32, eocd[16..20], 0xFFFFFFFF, .little);
    try buf.appendSlice(gpa, &eocd);

    var arc = try ZipArchive.parse(gpa, buf.items, .{});
    defer arc.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 1), arc.entries.len);
    try std.testing.expectEqual(@as(u64, payload.len), arc.entries[0].uncompressed_size);

    const out = try arc.extractEntryAlloc(gpa, arc.entries[0], .{});
    defer gpa.free(out);
    try std.testing.expectEqualStrings(payload, out);
}

test "naturalLessThan and isSupportedDatasetEntry" {
    var names = [_][]const u8{
        "step_10.vtk",
        "step_2.vtk",
        "step_02.vtk",
        "Step_1.vtk",
        "step_100.vtk",
    };
    std.mem.sort([]const u8, &names, {}, struct {
        fn lt(_: void, a: []const u8, b: []const u8) bool {
            return naturalLessThan(a, b);
        }
    }.lt);

    try std.testing.expectEqualSlices([]const u8, &.{
        "Step_1.vtk",
        "step_2.vtk",
        "step_02.vtk",
        "step_10.vtk",
        "step_100.vtk",
    }, &names);

    try std.testing.expect(isSupportedDatasetEntry("sim/step_01.vtu"));
    try std.testing.expect(isSupportedDatasetEntry("DATA.VTK"));
    try std.testing.expect(isSupportedDatasetEntry("points.csv"));
    try std.testing.expect(isSupportedDatasetEntry("run.pvd"));

    try std.testing.expect(!isSupportedDatasetEntry("__MACOSX/step_01.vtu"));
    try std.testing.expect(!isSupportedDatasetEntry("dir/._step_01.vtu"));
    try std.testing.expect(!isSupportedDatasetEntry(".hidden.vtk"));
    try std.testing.expect(!isSupportedDatasetEntry("../evil.vtk"));
    try std.testing.expect(!isSupportedDatasetEntry("a/../../evil.vtk"));
    try std.testing.expect(!isSupportedDatasetEntry("bad\x00name.vtk"));
    try std.testing.expect(!isSupportedDatasetEntry("readme.txt"));
    try std.testing.expect(!isSupportedDatasetEntry("dir/"));
}

test "isSupportedDatasetEntry accepts XML VTK PolyData, ImageData, StructuredGrid, and RectilinearGrid" {
    try std.testing.expect(isSupportedDatasetEntry("surf/step_01.vtp"));
    try std.testing.expect(isSupportedDatasetEntry("IMAGE.VTI"));
    try std.testing.expect(isSupportedDatasetEntry("grid_0002.vts"));
    try std.testing.expect(isSupportedDatasetEntry("rect.Vtr"));
    try std.testing.expect(!isSupportedDatasetEntry("__MACOSX/surf.vtp"));
    try std.testing.expect(!isSupportedDatasetEntry(".hidden.vti"));
    try std.testing.expect(!isSupportedDatasetEntry("../evil.vts"));
    try std.testing.expect(!isSupportedDatasetEntry("archive.vtm"));
}

test "fuzz zip archive reader" {
    try std.testing.fuzz({}, struct {
        fn fuzzFn(_: void, smith: *std.testing.Smith) !void {
            var buf: [2048]u8 = undefined;
            const len = smith.slice(&buf);
            const data = buf[0..len];

            const limits: ZipLimits = .{
                .max_entry_bytes = 512 * 1024,
                .max_entries = 64,
                .verify_crc32 = true,
            };

            var arc = ZipArchive.parse(std.testing.allocator, data, limits) catch return;
            defer arc.deinit(std.testing.allocator);

            for (arc.entries) |entry| {
                const extracted = arc.extractEntryAlloc(std.testing.allocator, entry, limits) catch continue;
                std.testing.allocator.free(extracted);
            }
        }
    }.fuzzFn, .{});
}

test "013 FR-034: extractEntryHeadAlloc gives the first bytes of a STORE and a DEFLATE entry, or the whole entry when shorter" {
    const gpa = std.testing.allocator;
    const unit = "0.0 0.0 0.0\n";
    var big: [unit.len * 4096]u8 = undefined;
    for (0..4096) |k| @memcpy(big[k * unit.len ..][0..unit.len], unit);
    const zip_bytes = try testBuildZipAlloc(gpa, &.{
        .{ .name = "a.vtk", .data = &big, .method = 0 },
        .{ .name = "b.vtk", .data = &big, .method = 8 },
    });
    defer gpa.free(zip_bytes);
    var arc = try ZipArchive.parse(gpa, zip_bytes, .{});
    defer arc.deinit(gpa);
    for (arc.entries) |entry| {
        const head = try arc.extractEntryHeadAlloc(gpa, entry, 100);
        defer gpa.free(head);
        try std.testing.expectEqualSlices(u8, big[0..100], head);
        // Shorter than the limit: the whole entry.
        const whole = try arc.extractEntryHeadAlloc(gpa, entry, big.len + 10);
        defer gpa.free(whole);
        try std.testing.expectEqualSlices(u8, &big, whole);
    }
}
