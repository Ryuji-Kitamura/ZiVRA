//! Unified multi-timestep dataset sequence reader supporting single files,
//! directory sequences, multi-path file lists, `.pvd` XML collections, `.zip` and
//! `.tar` / `.tar.gz` / `.tgz` archives, and single `.gz` datasets (zero temp files).

const std = @import("std");
const MappedFile = @import("io").mmap_file.MappedFile;
const zip_source = @import("io").zip_source;
const tar_source = @import("io").tar_source;
const platform_paths = @import("platform").paths;
const soa = @import("data").soa_mesh;
const csv_parser = @import("parse").csv_parser;
const vtk_legacy = @import("parse").vtk_legacy;
pub const ParseOptions = vtk_legacy.ParseOptions;
const vtu_xml = @import("parse").vtu_xml;
const pvd_parser = @import("parse").pvd_parser;

pub const SourceKind = enum {
    single_file,
    file_list,
    pvd_collection,
    zip_archive,
    /// In-memory `.tar` / `.tar.gz` / `.tgz` archive.
    tar_archive,
};

pub const MeshFormat = enum {
    vtk_legacy,
    /// Any VTK XML dataset (`.vtu`, `.vtp`, `.vti`, `.vts`, `.vtr`); see `TimestepEntry.xml_kind`.
    vtu_xml,
    csv,
};

pub const TimestepEntry = struct {
    index: u32,
    /// Step time on the active time axis (`DatasetSequence.selectTimeAxis`).
    time_value: f64,
    label: []const u8,
    format: MeshFormat,
    uncompressed_size: u64,
    /// VTK XML dataset kind from the file extension when `format == .vtu_xml`.
    xml_kind: ?vtu_xml.DatasetKind = null,
    /// `.pvd` `timestep` attribute (`.pvd` collections only).
    pvd_timestep: ?f64 = null,
    /// `FieldData` `TimeValue` / `TIME`, filled by `DatasetSequence.scanTimeSources`.
    field_time: ?f64 = null,
    /// `field_time` was read from a `Float32` array (VTK XML; `013` FR-025).
    field_time_float32: bool = false,
    /// `time_value` is a widened f32 (the active axis is a `Float32`
    /// `field_time`): show it as `@as(f32, @floatCast(time_value))`.
    time_float32: bool = false,
};

/// Data source of a time variable (`FR-013`).
pub const TimeVariableKind = enum {
    /// VTK `FieldData` `TimeValue` / `TIME` of every step.
    field_time_value,
    /// `.pvd` `DataSet` `timestep` attribute.
    pvd_timestep,
    /// Numeric CSV column (value of the first data row of each step).
    csv_column,
    /// Step order `0, 1, 2, ...` (always available).
    sequence_index,

    /// Returns the kind name used by CLI / MCP (`"field_time_value"`, ...).
    pub fn label(self: TimeVariableKind) []const u8 {
        return @tagName(self);
    }
};

/// One selectable time variable source.
pub const TimeSourceOption = struct {
    kind: TimeVariableKind,
    /// Owned display name: `"TimeValue"` / `"TIME"`, `"timestep"`, the CSV column name,
    /// or `"sequence_index"`.
    name: []const u8,
    /// Column index in the first step's CSV for `.csv_column`, otherwise `null`.
    csv_column: ?usize = null,
    /// Owned per-step time values; `len == stepCount()`.
    values: []f64,
};

/// Active time variable plus every selectable candidate (`data-model.md`).
pub const TimeAxisDescriptor = struct {
    kind: TimeVariableKind,
    name: []const u8,
    /// Always contains a `.sequence_index` entry. Indices are the `time_axis_id` values
    /// used by `PlaybackController.setTimeAxis`; index `0` is the default axis.
    available_sources: []const TimeSourceOption,
};

/// Start and end (minimum and maximum) of the active time axis.
pub const TimeRange = struct {
    start: f64,
    end: f64,
};

pub const TimeAxisError = error{TimeAxisOutOfRange};

pub const sequence_index_name = "sequence_index";
pub const pvd_timestep_name = "timestep";
/// Name reported for XML `FieldData` time arrays (the XML parser does not report the exact name).
pub const xml_field_time_name = "TimeValue";

/// How much of a compressed step `scanHeadTimeSources` inflates (`013` FR-034).
pub const head_scan_bytes = 64 * 1024;

const EntrySource = union(enum) {
    disk_path: []const u8,
    zip_entry: zip_source.ZipEntryInfo,
    tar_entry: tar_source.TarEntryInfo,
    /// Owned inflated bytes of a single `.gz` dataset (`.vtk.gz`, `.csv.gz`, ...).
    owned_bytes: []u8,
};

/// Bomb guards for `.tar` / `.tar.gz` / `.tgz` / `.gz` inputs.
const default_tar_limits: tar_source.TarLimits = .{};

pub const OpenError = error{
    NoSupportedDatasets,
    UnsupportedFormat,
    MissingDatasetEntry,
    TooManyTimesteps,
} || MappedFile.OpenError || std.Io.Dir.OpenError || std.Io.Dir.StatFileError || std.Io.Dir.Reader.Error ||
    zip_source.ParseError || zip_source.ExtractError || pvd_parser.ParseError ||
    tar_source.ParseError || tar_source.GzipError || error{OutOfMemory};

/// Reference-counted backing storage keeping mapped archives (`.zip`, `.tar`),
/// parsed archive indexes, and inflated single `.gz` buffers alive while a
/// worker parses outside `StudioLoader.mutex` (`015` FR-009).
pub const SequenceBacking = struct {
    ref_count: std.atomic.Value(u32),
    gpa: std.mem.Allocator,
    mapped_zip: ?MappedFile = null,
    zip_archive: ?zip_source.ZipArchive = null,
    mapped_tar: ?MappedFile = null,
    tar_archive: ?tar_source.TarArchive = null,
    owned_single_gz: ?[]u8 = null,

    fn create(gpa: std.mem.Allocator, init_val: struct {
        mapped_zip: ?MappedFile = null,
        zip_archive: ?zip_source.ZipArchive = null,
        mapped_tar: ?MappedFile = null,
        tar_archive: ?tar_source.TarArchive = null,
        owned_single_gz: ?[]u8 = null,
    }) !*SequenceBacking {
        const self = try gpa.create(SequenceBacking);
        self.* = .{
            .ref_count = .init(1),
            .gpa = gpa,
            .mapped_zip = init_val.mapped_zip,
            .zip_archive = init_val.zip_archive,
            .mapped_tar = init_val.mapped_tar,
            .tar_archive = init_val.tar_archive,
            .owned_single_gz = init_val.owned_single_gz,
        };
        return self;
    }

    pub fn retain(self: *SequenceBacking) *SequenceBacking {
        _ = self.ref_count.fetchAdd(1, .monotonic);
        return self;
    }

    pub fn release(self: *SequenceBacking) void {
        if (self.ref_count.fetchSub(1, .acq_rel) == 1) {
            const gpa = self.gpa;
            if (self.zip_archive) |*arc| arc.deinit(gpa);
            if (self.mapped_zip) |*mf| mf.close();
            if (self.tar_archive) |*arc| arc.deinit(gpa);
            if (self.mapped_tar) |*mf| mf.close();
            if (self.owned_single_gz) |b| gpa.free(b);
            gpa.destroy(self);
        }
    }
};

/// Self-contained handle acquired under `StudioLoader.mutex` and safely parsed
/// after unlocking, even if the originating `DatasetSequence` is reloaded or
/// removed concurrently (`015` FR-009).
pub const StepInputHandle = struct {
    format: MeshFormat,
    step_time: f64,
    time_float32: bool,
    step_count: u32,
    source: union(enum) {
        disk_path: []u8,
        zip_entry: struct { backing: *SequenceBacking, entry: zip_source.ZipEntryInfo },
        tar_entry: struct { backing: *SequenceBacking, entry: tar_source.TarEntryInfo },
        owned_gz: struct { backing: *SequenceBacking, data: []const u8 },
    },

    pub fn deinit(self: *StepInputHandle, gpa: std.mem.Allocator) void {
        switch (self.source) {
            .disk_path => |p| gpa.free(p),
            .zip_entry => |z| z.backing.release(),
            .tar_entry => |t| t.backing.release(),
            .owned_gz => |g| g.backing.release(),
        }
        self.* = undefined;
    }

    /// Reads/decompresses/parses the step completely outside any mutex.
    pub fn loadMesh(
        self: *const StepInputHandle,
        io: std.Io,
        gpa: std.mem.Allocator,
        parse_opts: vtk_legacy.ParseOptions,
    ) !soa.SoaMesh {
        var bytes: DatasetSequence.StepBytes = switch (self.source) {
            .disk_path => |disk_path| blk: {
                var mf = try MappedFile.open(io, disk_path);
                if (hasExtensionIgnoreCase(disk_path, ".gz")) {
                    defer mf.close();
                    const raw = try tar_source.gunzipAlloc(gpa, mf.data, default_tar_limits.max_entry_bytes);
                    break :blk .{ .data = raw, .owned = raw };
                }
                break :blk .{ .data = mf.data, .mapped = mf };
            },
            .zip_entry => |z| blk: {
                const arc = &(z.backing.zip_archive orelse return error.InvalidState);
                const raw = try arc.extractEntryAlloc(gpa, z.entry, .{});
                break :blk .{ .data = raw, .owned = raw };
            },
            .tar_entry => |t| blk: {
                const arc = &(t.backing.tar_archive orelse return error.InvalidState);
                break :blk .{ .data = arc.entryBytes(t.entry) };
            },
            .owned_gz => |g| .{ .data = g.data },
        };
        defer bytes.release(gpa);
        return try parseByFormatWithOptions(gpa, self.format, bytes.data, parse_opts);
    }
};

pub const DatasetSequence = struct {
    gpa: std.mem.Allocator,
    kind: SourceKind,
    /// True only when opened through `openDirectory` (a folder path); `kind` is then
    /// `.file_list` as for several paths. Only such sequences can be reloaded from disk.
    opened_from_directory: bool = false,
    entries: []TimestepEntry,
    sources: []EntrySource,
    /// Reference-counted archive / single-gz backing storage (`015` FR-009).
    backing: ?*SequenceBacking = null,
    /// Selectable time variable sources; index `0` is the default axis.
    time_sources: std.ArrayList(TimeSourceOption) = .empty,
    /// Number of `time_sources` built by `open` (kept across `scanTimeSources`).
    base_time_source_count: usize = 0,
    /// Index into `time_sources` reflected in `TimestepEntry.time_value`.
    active_time_axis: u32 = 0,
    /// `scanHeadTimeSources` has run (`013` FR-034).
    head_scanned: bool = false,
    /// `scanTimeSources` has run.
    whole_scanned: bool = false,
    /// A reload put this list in place of a scanned one, and the heads do not
    /// give the time axis in use: `scanTimeSources` has to run again (`027` FR-005).
    needs_time_scan: bool = false,

    /// Opens a single dataset file, a directory of sorted files, a `.pvd` collection,
    /// a `.zip` archive (mapped read-only with zero temporary files), a `.tar` /
    /// `.tar.gz` / `.tgz` archive (including an archive-internal `.pvd`), or a single
    /// `.gz` dataset such as `.vtk.gz` (inflated in memory). Gzip input is also
    /// detected by its magic bytes `1F 8B`.
    ///
    /// No dataset file is parsed here. The time axes available right after `open` are
    /// `pvd_timestep` (`.pvd` collections, as axis `0`) and `sequence_index`; call
    /// `scanTimeSources` to also detect `FieldData` `TimeValue` and CSV columns.
    pub fn open(io: std.Io, gpa: std.mem.Allocator, path: []const u8) OpenError!DatasetSequence {
        if (std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true })) |dir_handle| {
            var dir = dir_handle;
            defer dir.close(io);
            return finishOpen(try openDirectory(io, gpa, path, dir));
        } else |dir_err| {
            if (dir_err != error.NotDir) return dir_err;
        }

        var mf = try MappedFile.open(io, path);
        errdefer mf.close();

        const is_zip = hasExtensionIgnoreCase(path, ".zip") or
            (mf.data.len >= 4 and (std.mem.eql(u8, mf.data[0..4], "PK\x03\x04") or
            std.mem.eql(u8, mf.data[0..4], "PK\x05\x06")));
        if (is_zip) {
            return finishOpen(try openZip(gpa, path, &mf));
        }

        const is_tar_or_gz = platform_paths.isTarFileName(path) or
            hasExtensionIgnoreCase(path, ".gz") or
            tar_source.isGzip(mf.data) or
            (detectMeshFormat(path) == null and !hasExtensionIgnoreCase(path, ".pvd") and
                tar_source.looksLikeTar(mf.data));
        if (is_tar_or_gz) {
            return finishOpen(try openTarOrGzip(gpa, path, &mf));
        }

        if (hasExtensionIgnoreCase(path, ".pvd")) {
            var coll = try pvd_parser.parsePvd(gpa, mf.data);
            defer coll.deinit(gpa);
            mf.close();
            return finishOpen(try openPvdCollection(io, gpa, path, &coll));
        }

        const file_size: u64 = mf.data.len;
        mf.close();

        const fmt = detectMeshFormat(path) orelse return error.UnsupportedFormat;
        const label = try gpa.dupe(u8, std.fs.path.basename(path));
        errdefer gpa.free(label);
        const disk_path = try gpa.dupe(u8, path);
        errdefer gpa.free(disk_path);

        const entries = try gpa.alloc(TimestepEntry, 1);
        errdefer gpa.free(entries);
        const sources = try gpa.alloc(EntrySource, 1);
        errdefer gpa.free(sources);

        entries[0] = .{
            .index = 0,
            .time_value = 0.0,
            .label = label,
            .format = fmt,
            .uncompressed_size = file_size,
            .xml_kind = vtu_xml.DatasetKind.fromExtension(path),
        };
        sources[0] = .{ .disk_path = disk_path };

        var seq: DatasetSequence = .{
            .gpa = gpa,
            .kind = .single_file,
            .entries = entries,
            .sources = sources,
        };
        // Not `finishOpen`: the errdefers above already release entries and sources.
        try seq.initBaseTimeSources();
        return seq;
    }

    /// Opens several dataset files as one time series (`.file_list`), sorted in natural
    /// filename order (`step_2.vtk` < `step_10.vtk`).
    ///
    /// A single path is delegated to `open` (file, folder, `.zip`, `.tar.gz`, `.pvd`,
    /// `.vtk.gz`, ...). With several paths, only step files are kept: plain datasets and
    /// gzip-compressed datasets (`.vtk.gz`, ...; inflated when each step is loaded).
    /// Other paths (folders, archives, `.pvd`, unknown extensions) are skipped.
    pub fn openPaths(io: std.Io, gpa: std.mem.Allocator, paths: []const []const u8) OpenError!DatasetSequence {
        if (paths.len == 0) return error.NoSupportedDatasets;
        if (paths.len == 1) return open(io, gpa, paths[0]);
        return finishOpen(try openPathList(io, gpa, paths));
    }

    /// Releases all sequence metadata, paths, archive structures, owned buffers, and mapped memory.
    pub fn deinit(self: *DatasetSequence) void {
        self.truncateTimeSources(0);
        self.time_sources.deinit(self.gpa);
        for (self.entries) |entry| {
            self.gpa.free(entry.label);
        }
        for (self.sources) |src| {
            switch (src) {
                .disk_path => |p| self.gpa.free(p),
                .zip_entry, .tar_entry => {},
                .owned_bytes => |b| {
                    // Single `.gz` bytes are owned by `self.backing` when present.
                    if (self.backing == null) self.gpa.free(b);
                },
            }
        }
        self.gpa.free(self.entries);
        self.gpa.free(self.sources);
        if (self.backing) |b| b.release();
        self.* = .{
            .gpa = self.gpa,
            .kind = .single_file,
            .entries = &.{},
            .sources = &.{},
        };
    }

    /// Returns the number of timesteps in the sequence.
    pub fn stepCount(self: *const DatasetSequence) u32 {
        return @intCast(self.entries.len);
    }

    /// Returns metadata for timestep `idx`.
    pub fn stepMeta(self: *const DatasetSequence, idx: u32) error{IndexOutOfBounds}!TimestepEntry {
        if (idx >= self.entries.len) return error.IndexOutOfBounds;
        return self.entries[idx];
    }

    // -----------------------------------------------------------------------
    // Time axis (FR-013)
    //
    // `scanTimeSources` and `selectTimeAxis` mutate `entries` / `time_sources`; callers must
    // serialize them with readers on other threads (`stepMeta`, `timeAxis`, ...).
    // -----------------------------------------------------------------------

    /// Returns the number of selectable time axes (`DatasetShape.time_axis_count`); at least 1.
    pub fn timeAxisCount(self: *const DatasetSequence) u32 {
        return @intCast(@max(self.time_sources.items.len, 1));
    }

    /// Returns the active time axis id (index into `TimeAxisDescriptor.available_sources`).
    pub fn activeTimeAxis(self: *const DatasetSequence) u32 {
        return self.active_time_axis;
    }

    /// Returns the active time variable and every selectable source.
    /// The returned slices stay valid until the next `scanTimeSources` or `deinit`.
    pub fn timeAxis(self: *const DatasetSequence) TimeAxisDescriptor {
        const items = self.time_sources.items;
        if (items.len == 0) {
            return .{ .kind = .sequence_index, .name = sequence_index_name, .available_sources = &.{} };
        }
        const active = items[self.active_time_axis];
        return .{ .kind = active.kind, .name = active.name, .available_sources = items };
    }

    /// Makes time axis `id` active and rewrites every `TimestepEntry.time_value` from it.
    /// The step order is unchanged; only the reported time values change.
    pub fn selectTimeAxis(self: *DatasetSequence, id: u32) TimeAxisError!void {
        if (id >= self.time_sources.items.len) return error.TimeAxisOutOfRange;
        self.active_time_axis = id;
        self.syncEntryTimes();
    }

    /// Resolves a CLI / MCP time variable spec to an axis id, or `null` if none matches.
    ///
    /// Accepted forms, in order: a decimal axis id (`"1"`), a source name (case-insensitive,
    /// e.g. `"TimeValue"`, `"timestep"`, `"t"`, `"sequence_index"`), `"index"` for
    /// `sequence_index`, and `"csv_column:<name>"`.
    pub fn findTimeAxis(self: *const DatasetSequence, spec: []const u8) ?u32 {
        const items = self.time_sources.items;
        if (std.fmt.parseInt(u32, spec, 10)) |id| {
            if (id < items.len) return id;
        } else |_| {}

        for (items, 0..) |src, i| {
            if (std.ascii.eqlIgnoreCase(src.name, spec)) return @intCast(i);
        }

        if (std.ascii.eqlIgnoreCase(spec, "index")) {
            for (items, 0..) |src, i| {
                if (src.kind == .sequence_index) return @intCast(i);
            }
        }

        const csv_prefix = "csv_column:";
        if (spec.len > csv_prefix.len and std.ascii.eqlIgnoreCase(spec[0..csv_prefix.len], csv_prefix)) {
            const col_name = spec[csv_prefix.len..];
            for (items, 0..) |src, i| {
                if (src.kind == .csv_column and std.ascii.eqlIgnoreCase(src.name, col_name)) return @intCast(i);
            }
        }
        return null;
    }

    /// Returns the axis a viewer should offer first: `field_time_value` if present, else a CSV
    /// column with a conventional time name (`time`, `t`, `step`, ...), else the default axis `0`.
    /// Does not change the active axis.
    pub fn suggestedTimeAxis(self: *const DatasetSequence) u32 {
        const items = self.time_sources.items;
        for (items, 0..) |src, i| {
            if (src.kind == .field_time_value) return @intCast(i);
        }
        for (items, 0..) |src, i| {
            if (src.kind == .csv_column and csv_parser.isTimeColumnName(src.name)) return @intCast(i);
        }
        return 0;
    }

    /// Returns the minimum and maximum time on the active axis (`{ 0, 0 }` when empty).
    pub fn timeRange(self: *const DatasetSequence) TimeRange {
        if (self.entries.len == 0) return .{ .start = 0.0, .end = 0.0 };
        var lo = self.entries[0].time_value;
        var hi = lo;
        for (self.entries[1..]) |e| {
            lo = @min(lo, e.time_value);
            hi = @max(hi, e.time_value);
        }
        return .{ .start = lo, .end = hi };
    }

    /// Reads every step once to detect `FieldData` `TimeValue` / `TIME` (`field_time_value`)
    /// and numeric CSV columns (`csv_column`), appending them after the axes built by `open`.
    ///
    /// Cost: Legacy and XML VTK steps are fully parsed (the mesh is discarded); CSV steps are
    /// scanned without building a mesh. A source is added only when every step provides a value.
    /// Steps that fail to read or parse simply provide no value. Calling it again replaces the
    /// previously scanned sources. The active axis is kept when its id is still valid,
    /// otherwise it falls back to axis `0`.
    pub fn scanTimeSources(self: *DatasetSequence, io: std.Io) !void {
        const gpa = self.gpa;
        const n = self.entries.len;
        self.whole_scanned = true;
        self.needs_time_scan = false;

        // Keep the state valid even if this scan fails part-way (the active axis may be dropped).
        const prev_active = self.active_time_axis;
        self.truncateTimeSources(self.base_time_source_count);
        if (self.active_time_axis >= self.time_sources.items.len) {
            self.active_time_axis = 0;
            self.syncEntryTimes();
        }
        for (self.entries) |*e| {
            e.field_time = null;
            e.field_time_float32 = false;
        }

        var all_csv = n > 0;
        for (self.entries) |e| {
            if (e.format != .csv) all_csv = false;
        }

        const csv_catalogs = try gpa.alloc(?csv_parser.CsvColumnCatalog, if (all_csv) n else 0);
        @memset(csv_catalogs, null);
        defer {
            for (csv_catalogs) |*maybe_cat| {
                if (maybe_cat.*) |*cat| cat.deinit(gpa);
            }
            gpa.free(csv_catalogs);
        }

        var field_name: ?[]const u8 = null;
        var field_all = n > 0;

        for (self.entries, 0..) |*entry, i| {
            var bytes = self.openStepBytes(io, gpa, @intCast(i)) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {
                    field_all = false;
                    continue;
                },
            };
            defer bytes.release(gpa);

            switch (entry.format) {
                .vtk_legacy => {
                    if (vtk_legacy.parseVtkLegacyDetailed(gpa, bytes.data)) |parsed| {
                        var result = parsed;
                        entry.field_time = result.time_value;
                        if (field_name == null) field_name = result.time_variable_name;
                        result.deinit(gpa);
                    } else |err| switch (err) {
                        error.OutOfMemory => return error.OutOfMemory,
                        else => {},
                    }
                },
                .vtu_xml => {
                    const fast_time = (vtu_xml.peekVtkXmlTime(gpa, bytes.data) catch |err| switch (err) {
                        error.OutOfMemory => return error.OutOfMemory,
                        else => null,
                    }) orelse (vtu_xml.scanVtkXmlTime(gpa, bytes.data) catch |err| switch (err) {
                        error.OutOfMemory => return error.OutOfMemory,
                        else => null,
                    });
                    if (fast_time) |ht| {
                        entry.field_time = ht.value;
                        entry.field_time_float32 = ht.float32;
                        if (field_name == null) field_name = xml_field_time_name;
                    }
                },
                .csv => {
                    if (all_csv) {
                        if (csv_parser.scanColumns(gpa, bytes.data)) |cat| {
                            csv_catalogs[i] = cat;
                        } else |err| switch (err) {
                            error.OutOfMemory => return error.OutOfMemory,
                            else => {},
                        }
                    }
                },
            }
            if (entry.field_time == null) field_all = false;
        }

        if (field_all) {
            const vals = try gpa.alloc(f64, n);
            errdefer gpa.free(vals);
            for (self.entries, vals) |e, *v| v.* = e.field_time.?;
            try self.appendTimeSource(.field_time_value, field_name orelse xml_field_time_name, null, vals);
        }

        if (all_csv) {
            if (csv_catalogs[0]) |first| {
                for (first.columns, 0..) |col, col_idx| {
                    if (col.first_value == null) continue;
                    const vals = try gpa.alloc(f64, n);
                    var complete = true;
                    for (csv_catalogs, vals) |maybe_cat, *v| {
                        const cat = maybe_cat orelse {
                            complete = false;
                            break;
                        };
                        const found = cat.findIndex(col.name) orelse {
                            complete = false;
                            break;
                        };
                        v.* = cat.columns[found].first_value orelse {
                            complete = false;
                            break;
                        };
                    }
                    if (!complete) {
                        gpa.free(vals);
                        continue;
                    }
                    self.appendTimeSource(.csv_column, col.name, col_idx, vals) catch |err| {
                        gpa.free(vals);
                        return err;
                    };
                }
            }
        }

        self.active_time_axis = if (prev_active < self.time_sources.items.len) prev_active else 0;
        self.syncEntryTimes();
    }

    /// Adds the `field_time_value` axis read from the head of every step only
    /// (`vtu_xml.peekVtkXmlTime`, `vtk_legacy.peekVtkLegacyTime`; `013`
    /// FR-034): the meshes are not parsed, a `.gz` file or a ZIP entry is
    /// inflated up to `head_scan_bytes`. The axis is added only when every
    /// step has its time there; returns whether the sequence has the axis
    /// (also from an earlier scan). The axis goes when `scanTimeSources` runs,
    /// which reads it again from the whole files. Only the Studio calls it:
    /// the CLI and MCP keep `scanTimeSources`.
    pub fn scanHeadTimeSources(self: *DatasetSequence, io: std.Io) error{OutOfMemory}!bool {
        self.head_scanned = true;
        for (self.time_sources.items) |src| {
            if (src.kind == .field_time_value) return true;
        }
        const gpa = self.gpa;
        const n = self.entries.len;
        if (n == 0) return false;
        const vals = try gpa.alloc(f64, n);
        var owned = true;
        defer if (owned) gpa.free(vals);
        const float32s = try gpa.alloc(bool, n);
        defer gpa.free(float32s);
        var name: []const u8 = xml_field_time_name;

        for (self.entries, vals, float32s, 0..) |entry, *v, *f32_flag, i| {
            var bytes = self.openStepHeadBytes(io, gpa, @intCast(i)) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return false,
            };
            defer bytes.release(gpa);
            switch (entry.format) {
                .vtu_xml => {
                    const head = (vtu_xml.peekVtkXmlTime(gpa, bytes.data) catch |err| switch (err) {
                        error.OutOfMemory => return error.OutOfMemory,
                        else => null,
                    }) orelse return false;
                    v.* = head.value;
                    f32_flag.* = head.float32;
                },
                .vtk_legacy => {
                    const head = (vtk_legacy.peekVtkLegacyTime(gpa, bytes.data) catch |err| switch (err) {
                        error.OutOfMemory => return error.OutOfMemory,
                        else => null,
                    }) orelse return false;
                    v.* = head.value;
                    f32_flag.* = false;
                    if (i == 0) name = head.name;
                },
                .csv => return false,
            }
        }
        try self.appendTimeSource(.field_time_value, name, null, vals);
        owned = false;
        for (self.entries, vals, float32s) |*e, v, f| {
            e.field_time = v;
            e.field_time_float32 = f;
        }
        self.syncEntryTimes();
        return true;
    }

    /// Builds the axes known without reading any file: `pvd_timestep` first when every entry
    /// has one (matching the pre-existing `time_value`), then `sequence_index`.
    /// On error, every partially built source is released.
    fn initBaseTimeSources(self: *DatasetSequence) error{OutOfMemory}!void {
        errdefer {
            self.truncateTimeSources(0);
            self.time_sources.deinit(self.gpa);
            self.time_sources = .empty;
        }
        const gpa = self.gpa;
        const n = self.entries.len;

        var all_pvd = n > 0;
        for (self.entries) |e| {
            if (e.pvd_timestep == null) all_pvd = false;
        }
        if (all_pvd) {
            const vals = try gpa.alloc(f64, n);
            errdefer gpa.free(vals);
            for (self.entries, vals) |e, *v| v.* = e.pvd_timestep.?;
            try self.appendTimeSource(.pvd_timestep, pvd_timestep_name, null, vals);
        }

        const idx_vals = try gpa.alloc(f64, n);
        errdefer gpa.free(idx_vals);
        for (idx_vals, 0..) |*v, i| v.* = @floatFromInt(i);
        try self.appendTimeSource(.sequence_index, sequence_index_name, null, idx_vals);

        self.base_time_source_count = self.time_sources.items.len;
        self.active_time_axis = 0;
        self.syncEntryTimes();
    }

    /// Registers a source, taking ownership of `values` on success (it stays with the caller on error).
    fn appendTimeSource(
        self: *DatasetSequence,
        kind: TimeVariableKind,
        name: []const u8,
        csv_column: ?usize,
        values: []f64,
    ) error{OutOfMemory}!void {
        try self.time_sources.ensureUnusedCapacity(self.gpa, 1);
        const owned_name = try self.gpa.dupe(u8, name);
        self.time_sources.appendAssumeCapacity(.{
            .kind = kind,
            .name = owned_name,
            .csv_column = csv_column,
            .values = values,
        });
    }

    /// Frees sources beyond the first `keep`.
    fn truncateTimeSources(self: *DatasetSequence, keep: usize) void {
        if (keep >= self.time_sources.items.len) return;
        for (self.time_sources.items[keep..]) |src| {
            self.gpa.free(src.name);
            self.gpa.free(src.values);
        }
        // Same effect as shrinking with retained capacity; elements past `keep` were freed above.
        self.time_sources.items.len = keep;
    }

    fn syncEntryTimes(self: *DatasetSequence) void {
        if (self.active_time_axis >= self.time_sources.items.len) return;
        const active = self.time_sources.items[self.active_time_axis];
        for (self.entries, active.values) |*e, v| {
            e.time_value = v;
            e.time_float32 = active.kind == .field_time_value and e.field_time_float32;
        }
    }

    /// Raw bytes of one step: a ZIP entry extracted into memory, a TAR entry or single `.gz`
    /// buffer borrowed from the sequence, an inflated `.gz` file, or a read-only mapped file.
    const StepBytes = struct {
        data: []const u8,
        owned: ?[]u8 = null,
        mapped: ?MappedFile = null,

        fn release(self: *StepBytes, gpa: std.mem.Allocator) void {
            if (self.owned) |buf| gpa.free(buf);
            if (self.mapped) |*mf| mf.close();
            self.* = .{ .data = &.{} };
        }
    };

    fn openStepBytes(self: *const DatasetSequence, io: std.Io, gpa: std.mem.Allocator, idx: u32) !StepBytes {
        switch (self.sources[idx]) {
            .zip_entry => |ze| {
                const b = self.backing orelse return error.InvalidState;
                const arc = &(b.zip_archive orelse return error.InvalidState);
                const raw = try arc.extractEntryAlloc(gpa, ze, .{});
                return .{ .data = raw, .owned = raw };
            },
            .tar_entry => |te| {
                const b = self.backing orelse return error.InvalidState;
                const arc = &(b.tar_archive orelse return error.InvalidState);
                return .{ .data = arc.entryBytes(te) };
            },
            .owned_bytes => |bytes| return .{ .data = bytes },
            .disk_path => |disk_path| {
                var mf = try MappedFile.open(io, disk_path);
                if (hasExtensionIgnoreCase(disk_path, ".gz")) {
                    // `.vtk.gz` & co. from `openPaths` stay on disk and are inflated per step.
                    defer mf.close();
                    const raw = try tar_source.gunzipAlloc(gpa, mf.data, default_tar_limits.max_entry_bytes);
                    return .{ .data = raw, .owned = raw };
                }
                return .{ .data = mf.data, .mapped = mf };
            },
        }
    }

    /// The head of step `idx` for `scanHeadTimeSources`: the first
    /// `head_scan_bytes` of a ZIP entry or a `.gz` file, inflating no more;
    /// otherwise as `openStepBytes` (in place, nothing is read ahead).
    fn openStepHeadBytes(self: *const DatasetSequence, io: std.Io, gpa: std.mem.Allocator, idx: u32) !StepBytes {
        switch (self.sources[idx]) {
            .zip_entry => |ze| {
                const b = self.backing orelse return error.InvalidState;
                const arc = &(b.zip_archive orelse return error.InvalidState);
                const raw = try arc.extractEntryHeadAlloc(gpa, ze, head_scan_bytes);
                return .{ .data = raw, .owned = raw };
            },
            .disk_path => |disk_path| if (hasExtensionIgnoreCase(disk_path, ".gz")) {
                var mf = try MappedFile.open(io, disk_path);
                defer mf.close();
                const raw = try tar_source.gunzipHeadAlloc(gpa, mf.data, head_scan_bytes);
                return .{ .data = raw, .owned = raw };
            },
            else => {},
        }
        return self.openStepBytes(io, gpa, idx);
    }

    /// Acquires a lightweight handle for step `idx` suitable for unlocked parsing
    /// (`015` FR-009). Must be released with `StepInputHandle.deinit(gpa)`.
    pub fn acquireStepInput(self: *const DatasetSequence, gpa: std.mem.Allocator, idx: u32) !StepInputHandle {
        if (idx >= self.entries.len) return error.IndexOutOfBounds;
        const entry = self.entries[idx];
        return .{
            .format = entry.format,
            .step_time = entry.time_value,
            .time_float32 = entry.time_float32,
            .step_count = self.stepCount(),
            .source = switch (self.sources[idx]) {
                .disk_path => |p| .{ .disk_path = try gpa.dupe(u8, p) },
                .zip_entry => |ze| blk: {
                    const b = self.backing orelse return error.InvalidState;
                    break :blk .{ .zip_entry = .{ .backing = b.retain(), .entry = ze } };
                },
                .tar_entry => |te| blk: {
                    const b = self.backing orelse return error.InvalidState;
                    break :blk .{ .tar_entry = .{ .backing = b.retain(), .entry = te } };
                },
                .owned_bytes => |data| blk: {
                    const b = self.backing orelse return error.InvalidState;
                    break :blk .{ .owned_gz = .{ .backing = b.retain(), .data = data } };
                },
            },
        };
    }

    /// Loads and parses the mesh for timestep `idx` into `SoaMesh`.
    pub fn loadStepMesh(
        self: *const DatasetSequence,
        io: std.Io,
        gpa: std.mem.Allocator,
        idx: u32,
    ) !soa.SoaMesh {
        return self.loadStepMeshWithOptions(io, gpa, idx, .{});
    }

    /// Loads and parses the mesh for timestep `idx` with caller-supplied `ParseOptions`.
    pub fn loadStepMeshWithOptions(
        self: *const DatasetSequence,
        io: std.Io,
        gpa: std.mem.Allocator,
        idx: u32,
        parse_opts: vtk_legacy.ParseOptions,
    ) !soa.SoaMesh {
        if (idx >= self.entries.len) return error.IndexOutOfBounds;
        const entry = self.entries[idx];

        var bytes = try self.openStepBytes(io, gpa, idx);
        defer bytes.release(gpa);
        return try parseByFormatWithOptions(gpa, entry.format, bytes.data, parse_opts);
    }
};

fn parseByFormat(gpa: std.mem.Allocator, fmt: MeshFormat, data: []const u8) !soa.SoaMesh {
    return parseByFormatWithOptions(gpa, fmt, data, .{});
}

fn parseByFormatWithOptions(
    gpa: std.mem.Allocator,
    fmt: MeshFormat,
    data: []const u8,
    parse_opts: vtk_legacy.ParseOptions,
) !soa.SoaMesh {
    return switch (fmt) {
        .vtk_legacy => try vtk_legacy.parseVtkLegacyWithOptions(gpa, data, parse_opts),
        .vtu_xml => blk: {
            // Every VTK XML kind (`.vtu`, `.vtp`, `.vti`, `.vts`, `.vtr`); the mesh is moved out.
            const result = try vtu_xml.parseVtkXmlWithOptions(gpa, data, .{ .max_threads = parse_opts.max_threads });
            break :blk result.mesh;
        },
        .csv => try csv_parser.parseCsv(gpa, data),
    };
}

/// Builds the base time axes of a freshly opened sequence, releasing it on failure.
fn finishOpen(opened: DatasetSequence) OpenError!DatasetSequence {
    var seq = opened;
    seq.initBaseTimeSources() catch |err| {
        seq.deinit();
        return err;
    };
    return seq;
}

fn openDirectory(
    io: std.Io,
    gpa: std.mem.Allocator,
    dir_path: []const u8,
    dir: std.Io.Dir,
) OpenError!DatasetSequence {
    const ScannedFile = struct {
        name: []const u8,
        format: MeshFormat,
        size: u64,
    };

    var scanned: std.ArrayList(ScannedFile) = .empty;
    defer {
        for (scanned.items) |item| gpa.free(item.name);
        scanned.deinit(gpa);
    }

    var dir_buf: [std.Io.Dir.Reader.min_buffer_len]u8 align(@alignOf(usize)) = undefined;
    var reader: std.Io.Dir.Reader = .init(dir, &dir_buf);

    while (try reader.next(io)) |ent| {
        if (ent.name.len == 0 or ent.name[0] == '.') continue;
        if (ent.kind != .file and ent.kind != .sym_link) continue;
        const fmt = detectMeshFormat(ent.name) orelse continue;

        const st = dir.statFile(io, ent.name, .{}) catch continue;
        if (st.kind != .file) continue;

        const name_copy = try gpa.dupe(u8, ent.name);
        errdefer gpa.free(name_copy);
        try scanned.append(gpa, .{
            .name = name_copy,
            .format = fmt,
            .size = st.size,
        });
    }

    if (scanned.items.len == 0) return error.NoSupportedDatasets;
    if (scanned.items.len > std.math.maxInt(u32)) return error.TooManyTimesteps;

    std.mem.sort(ScannedFile, scanned.items, {}, struct {
        fn lessThan(_: void, a: ScannedFile, b: ScannedFile) bool {
            return zip_source.naturalLessThan(a.name, b.name);
        }
    }.lessThan);

    const n = scanned.items.len;
    const entries = try gpa.alloc(TimestepEntry, n);
    errdefer gpa.free(entries);
    const sources = try gpa.alloc(EntrySource, n);
    errdefer gpa.free(sources);

    var built: usize = 0;
    errdefer {
        for (0..built) |i| {
            gpa.free(entries[i].label);
            gpa.free(sources[i].disk_path);
        }
    }

    for (scanned.items, 0..) |item, i| {
        const label = try gpa.dupe(u8, item.name);
        errdefer gpa.free(label);
        const disk_path = try std.fs.path.join(gpa, &.{ dir_path, item.name });
        errdefer gpa.free(disk_path);

        entries[i] = .{
            .index = @intCast(i),
            .time_value = @floatFromInt(i),
            .label = label,
            .format = item.format,
            .uncompressed_size = item.size,
            .xml_kind = vtu_xml.DatasetKind.fromExtension(item.name),
        };
        sources[i] = .{ .disk_path = disk_path };
        built += 1;
    }

    return .{
        .gpa = gpa,
        .kind = .file_list,
        .opened_from_directory = true,
        .entries = entries,
        .sources = sources,
    };
}

fn openPvdCollection(
    io: std.Io,
    gpa: std.mem.Allocator,
    pvd_path: []const u8,
    coll: *const pvd_parser.PvdCollection,
) OpenError!DatasetSequence {
    if (coll.items.len == 0) return error.NoSupportedDatasets;
    if (coll.items.len > std.math.maxInt(u32)) return error.TooManyTimesteps;

    const parent = std.fs.path.dirname(pvd_path) orelse "";
    const n = coll.items.len;

    const entries = try gpa.alloc(TimestepEntry, n);
    errdefer gpa.free(entries);
    const sources = try gpa.alloc(EntrySource, n);
    errdefer gpa.free(sources);

    var built: usize = 0;
    errdefer {
        for (0..built) |i| {
            gpa.free(entries[i].label);
            gpa.free(sources[i].disk_path);
        }
    }

    for (coll.items, 0..) |item, i| {
        const fmt = detectMeshFormat(item.file) orelse return error.UnsupportedFormat;

        const disk_path = if (parent.len > 0)
            try std.fs.path.join(gpa, &.{ parent, item.file })
        else
            try gpa.dupe(u8, item.file);
        errdefer gpa.free(disk_path);

        const st = try std.Io.Dir.cwd().statFile(io, disk_path, .{});
        if (st.kind != .file) return error.NotRegularFile;

        const label = try gpa.dupe(u8, item.file);
        errdefer gpa.free(label);

        entries[i] = .{
            .index = @intCast(i),
            .time_value = item.timestep,
            .label = label,
            .format = fmt,
            .uncompressed_size = st.size,
            .xml_kind = vtu_xml.DatasetKind.fromExtension(item.file),
            .pvd_timestep = item.timestep,
        };
        sources[i] = .{ .disk_path = disk_path };
        built += 1;
    }

    return .{
        .gpa = gpa,
        .kind = .pvd_collection,
        .entries = entries,
        .sources = sources,
    };
}

fn openZip(gpa: std.mem.Allocator, _: []const u8, mf: *MappedFile) OpenError!DatasetSequence {
    var arc = try zip_source.ZipArchive.parse(gpa, mf.data, .{});
    errdefer arc.deinit(gpa);

    var best_pvd: ?zip_source.ZipEntryInfo = null;
    for (arc.entries) |ze| {
        if (!zip_source.isSupportedDatasetEntry(ze.name)) continue;
        if (!hasExtensionIgnoreCase(ze.name, ".pvd")) continue;
        if (best_pvd) |cur| {
            const cur_in_root = std.mem.indexOfAny(u8, cur.name, "/\\") == null;
            const ze_in_root = std.mem.indexOfAny(u8, ze.name, "/\\") == null;
            if ((!cur_in_root and ze_in_root) or
                (cur_in_root == ze_in_root and zip_source.naturalLessThan(ze.name, cur.name)))
            {
                best_pvd = ze;
            }
        } else {
            best_pvd = ze;
        }
    }

    if (best_pvd) |pvd_entry| {
        const pvd_xml = try arc.extractEntryAlloc(gpa, pvd_entry, .{});
        defer gpa.free(pvd_xml);

        var coll = try pvd_parser.parsePvd(gpa, pvd_xml);
        defer coll.deinit(gpa);

        if (coll.items.len == 0) return error.NoSupportedDatasets;
        if (coll.items.len > std.math.maxInt(u32)) return error.TooManyTimesteps;

        const pvd_dir = zipEntryDir(pvd_entry.name);
        const n = coll.items.len;

        const entries = try gpa.alloc(TimestepEntry, n);
        errdefer gpa.free(entries);
        const sources = try gpa.alloc(EntrySource, n);
        errdefer gpa.free(sources);

        var built: usize = 0;
        errdefer {
            for (0..built) |i| gpa.free(entries[i].label);
        }

        for (coll.items, 0..) |item, i| {
            const target_name = try resolveZipRelativePathAlloc(gpa, pvd_dir, item.file);
            defer gpa.free(target_name);

            const ze = findZipEntryNormalized(&arc, target_name) orelse return error.MissingDatasetEntry;
            if (!zip_source.isSupportedDatasetEntry(ze.name)) return error.UnsupportedFormat;
            const fmt = detectMeshFormat(ze.name) orelse return error.UnsupportedFormat;

            const label = try gpa.dupe(u8, item.file);
            errdefer gpa.free(label);

            entries[i] = .{
                .index = @intCast(i),
                .time_value = item.timestep,
                .label = label,
                .format = fmt,
                .uncompressed_size = ze.uncompressed_size,
                .xml_kind = vtu_xml.DatasetKind.fromExtension(ze.name),
                .pvd_timestep = item.timestep,
            };
            sources[i] = .{ .zip_entry = ze };
            built += 1;
        }

        const mf_val = mf.*;
        const backing = try SequenceBacking.create(gpa, .{
            .mapped_zip = mf_val,
            .zip_archive = arc,
        });
        mf.* = .{ .data = &.{}, .mapped = null };
        return .{
            .gpa = gpa,
            .kind = .zip_archive,
            .entries = entries,
            .sources = sources,
            .backing = backing,
        };
    }

    var mesh_entries: std.ArrayList(zip_source.ZipEntryInfo) = .empty;
    defer mesh_entries.deinit(gpa);

    for (arc.entries) |ze| {
        if (!zip_source.isSupportedDatasetEntry(ze.name)) continue;
        if (detectMeshFormat(ze.name) == null) continue;
        try mesh_entries.append(gpa, ze);
    }

    if (mesh_entries.items.len == 0) return error.NoSupportedDatasets;
    if (mesh_entries.items.len > std.math.maxInt(u32)) return error.TooManyTimesteps;

    std.mem.sort(zip_source.ZipEntryInfo, mesh_entries.items, {}, struct {
        fn lessThan(_: void, a: zip_source.ZipEntryInfo, b: zip_source.ZipEntryInfo) bool {
            return zip_source.naturalLessThan(a.name, b.name);
        }
    }.lessThan);

    const n = mesh_entries.items.len;
    const entries = try gpa.alloc(TimestepEntry, n);
    errdefer gpa.free(entries);
    const sources = try gpa.alloc(EntrySource, n);
    errdefer gpa.free(sources);

    var built: usize = 0;
    errdefer {
        for (0..built) |i| gpa.free(entries[i].label);
    }

    for (mesh_entries.items, 0..) |ze, i| {
        const fmt = detectMeshFormat(ze.name) orelse unreachable;
        const label = try gpa.dupe(u8, ze.name);
        errdefer gpa.free(label);

        entries[i] = .{
            .index = @intCast(i),
            .time_value = @floatFromInt(i),
            .label = label,
            .format = fmt,
            .uncompressed_size = ze.uncompressed_size,
            .xml_kind = vtu_xml.DatasetKind.fromExtension(ze.name),
        };
        sources[i] = .{ .zip_entry = ze };
        built += 1;
    }

    const mf_val = mf.*;
    const backing = try SequenceBacking.create(gpa, .{
        .mapped_zip = mf_val,
        .zip_archive = arc,
    });
    mf.* = .{ .data = &.{}, .mapped = null };
    return .{
        .gpa = gpa,
        .kind = .zip_archive,
        .entries = entries,
        .sources = sources,
        .backing = backing,
    };
}

fn openPathList(
    io: std.Io,
    gpa: std.mem.Allocator,
    file_paths: []const []const u8,
) OpenError!DatasetSequence {
    const ScannedPath = struct {
        /// Borrowed from `file_paths`.
        path: []const u8,
        name: []const u8,
        format: MeshFormat,
        size: u64,
    };

    var scanned: std.ArrayList(ScannedPath) = .empty;
    defer scanned.deinit(gpa);

    for (file_paths) |p| {
        const name = std.fs.path.basename(p);
        if (name.len == 0) continue;
        const fmt = detectStepFormat(name) orelse continue;

        const st = try std.Io.Dir.cwd().statFile(io, p, .{});
        if (st.kind != .file) return error.NotRegularFile;

        try scanned.append(gpa, .{
            .path = p,
            .name = name,
            .format = fmt,
            .size = st.size,
        });
    }

    if (scanned.items.len == 0) return error.NoSupportedDatasets;
    if (scanned.items.len > std.math.maxInt(u32)) return error.TooManyTimesteps;

    std.mem.sort(ScannedPath, scanned.items, {}, struct {
        fn lessThan(_: void, a: ScannedPath, b: ScannedPath) bool {
            if (zip_source.naturalLessThan(a.name, b.name)) return true;
            if (zip_source.naturalLessThan(b.name, a.name)) return false;
            return zip_source.naturalLessThan(a.path, b.path);
        }
    }.lessThan);

    const n = scanned.items.len;
    const entries = try gpa.alloc(TimestepEntry, n);
    errdefer gpa.free(entries);
    const sources = try gpa.alloc(EntrySource, n);
    errdefer gpa.free(sources);

    var built: usize = 0;
    errdefer {
        for (0..built) |i| {
            gpa.free(entries[i].label);
            gpa.free(sources[i].disk_path);
        }
    }

    for (scanned.items, 0..) |item, i| {
        const label = try gpa.dupe(u8, item.name);
        errdefer gpa.free(label);
        const disk_path = try gpa.dupe(u8, item.path);
        errdefer gpa.free(disk_path);

        entries[i] = .{
            .index = @intCast(i),
            .time_value = @floatFromInt(i),
            .label = label,
            .format = item.format,
            // On-disk size; compressed size for `.gz` steps.
            .uncompressed_size = item.size,
            .xml_kind = vtu_xml.DatasetKind.fromExtension(platform_paths.stripGzExtension(item.name)),
        };
        sources[i] = .{ .disk_path = disk_path };
        built += 1;
    }

    return .{
        .gpa = gpa,
        .kind = .file_list,
        .entries = entries,
        .sources = sources,
    };
}

/// Opens a `.tar` (kept mapped), `.tar.gz` / `.tgz` (inflated), or single `.gz` dataset.
/// On success a plain `.tar` mapping is moved out of `mf`; otherwise `mf` is closed
/// once inflated. On error `mf` stays with the caller.
fn openTarOrGzip(gpa: std.mem.Allocator, path: []const u8, mf: *MappedFile) OpenError!DatasetSequence {
    const base = std.fs.path.basename(path);
    const tar_named = platform_paths.isTarFileName(base);

    if (!tar_source.isGzip(mf.data)) {
        if (!tar_named and !tar_source.looksLikeTar(mf.data)) return error.InvalidGzip;

        var arc = try tar_source.TarArchive.parse(gpa, mf.data, default_tar_limits);
        errdefer arc.deinit(gpa);
        var seq = try buildTarSequence(gpa, &arc);
        errdefer seq.deinit();
        const backing = try SequenceBacking.create(gpa, .{
            .mapped_tar = mf.*,
            .tar_archive = arc,
        });
        seq.backing = backing;
        mf.* = .{ .data = &.{}, .mapped = null };
        return seq;
    }

    // Whole archives get the total cap; a single `.gz` dataset gets the per-entry cap.
    const cap = if (tar_named)
        default_tar_limits.max_total_uncompressed_bytes
    else
        default_tar_limits.max_entry_bytes;
    const raw = try tar_source.gunzipAlloc(gpa, mf.data, cap);
    var raw_owned = true;
    errdefer if (raw_owned) gpa.free(raw);
    mf.close();

    if (tar_named or tar_source.looksLikeTar(raw)) {
        var arc = try tar_source.TarArchive.parseOwned(gpa, raw, default_tar_limits);
        raw_owned = false;
        errdefer arc.deinit(gpa);
        var seq = try buildTarSequence(gpa, &arc);
        errdefer seq.deinit();
        const backing = try SequenceBacking.create(gpa, .{
            .tar_archive = arc,
        });
        seq.backing = backing;
        return seq;
    }

    // Single `.gz` dataset: the format comes from the name without `.gz`.
    const inner = platform_paths.stripGzExtension(base);
    const fmt = detectMeshFormat(inner) orelse return error.UnsupportedFormat;

    const label = try gpa.dupe(u8, base);
    errdefer gpa.free(label);
    const entries = try gpa.alloc(TimestepEntry, 1);
    errdefer gpa.free(entries);
    const sources = try gpa.alloc(EntrySource, 1);
    errdefer gpa.free(sources);
    const backing = try SequenceBacking.create(gpa, .{
        .owned_single_gz = raw,
    });
    raw_owned = false;

    entries[0] = .{
        .index = 0,
        .time_value = 0.0,
        .label = label,
        .format = fmt,
        .uncompressed_size = raw.len,
        .xml_kind = vtu_xml.DatasetKind.fromExtension(inner),
    };
    sources[0] = .{ .owned_bytes = raw };

    return .{
        .gpa = gpa,
        .kind = .single_file,
        .entries = entries,
        .sources = sources,
        .backing = backing,
    };
}

/// Builds `.tar_archive` steps from `arc` (an archive-internal `.pvd` wins, otherwise
/// every dataset entry in natural order). The caller stores `arc` in the result.
fn buildTarSequence(gpa: std.mem.Allocator, arc: *const tar_source.TarArchive) OpenError!DatasetSequence {
    var best_pvd: ?tar_source.TarEntryInfo = null;
    for (arc.entries) |te| {
        if (!zip_source.isSupportedDatasetEntry(te.name)) continue;
        if (!hasExtensionIgnoreCase(te.name, ".pvd")) continue;
        if (best_pvd) |cur| {
            const cur_in_root = std.mem.indexOfAny(u8, cur.name, "/\\") == null;
            const te_in_root = std.mem.indexOfAny(u8, te.name, "/\\") == null;
            if ((!cur_in_root and te_in_root) or
                (cur_in_root == te_in_root and zip_source.naturalLessThan(te.name, cur.name)))
            {
                best_pvd = te;
            }
        } else {
            best_pvd = te;
        }
    }

    if (best_pvd) |pvd_entry| {
        var coll = try pvd_parser.parsePvd(gpa, arc.entryBytes(pvd_entry));
        defer coll.deinit(gpa);

        if (coll.items.len == 0) return error.NoSupportedDatasets;
        if (coll.items.len > std.math.maxInt(u32)) return error.TooManyTimesteps;

        const pvd_dir = zipEntryDir(pvd_entry.name);
        const n = coll.items.len;

        // Sorted name index: O((M + N) log N) instead of a linear scan per reference.
        var name_index = try TarNameIndex.init(gpa, arc.entries);
        defer name_index.deinit(gpa);

        const entries = try gpa.alloc(TimestepEntry, n);
        errdefer gpa.free(entries);
        const sources = try gpa.alloc(EntrySource, n);
        errdefer gpa.free(sources);

        var built: usize = 0;
        errdefer {
            for (0..built) |i| gpa.free(entries[i].label);
        }

        for (coll.items, 0..) |item, i| {
            const target_name = try resolveZipRelativePathAlloc(gpa, pvd_dir, item.file);
            defer gpa.free(target_name);

            const te = name_index.find(target_name) orelse return error.MissingDatasetEntry;
            if (!zip_source.isSupportedDatasetEntry(te.name)) return error.UnsupportedFormat;
            const fmt = detectMeshFormat(te.name) orelse return error.UnsupportedFormat;

            const label = try gpa.dupe(u8, item.file);
            errdefer gpa.free(label);

            entries[i] = .{
                .index = @intCast(i),
                .time_value = item.timestep,
                .label = label,
                .format = fmt,
                .uncompressed_size = te.size,
                .xml_kind = vtu_xml.DatasetKind.fromExtension(te.name),
                .pvd_timestep = item.timestep,
            };
            sources[i] = .{ .tar_entry = te };
            built += 1;
        }

        return .{
            .gpa = gpa,
            .kind = .tar_archive,
            .entries = entries,
            .sources = sources,
        };
    }

    var mesh_entries: std.ArrayList(tar_source.TarEntryInfo) = .empty;
    defer mesh_entries.deinit(gpa);

    for (arc.entries) |te| {
        if (!zip_source.isSupportedDatasetEntry(te.name)) continue;
        if (detectMeshFormat(te.name) == null) continue;
        try mesh_entries.append(gpa, te);
    }

    if (mesh_entries.items.len == 0) return error.NoSupportedDatasets;
    if (mesh_entries.items.len > std.math.maxInt(u32)) return error.TooManyTimesteps;

    std.mem.sort(tar_source.TarEntryInfo, mesh_entries.items, {}, struct {
        fn lessThan(_: void, a: tar_source.TarEntryInfo, b: tar_source.TarEntryInfo) bool {
            return zip_source.naturalLessThan(a.name, b.name);
        }
    }.lessThan);

    const n = mesh_entries.items.len;
    const entries = try gpa.alloc(TimestepEntry, n);
    errdefer gpa.free(entries);
    const sources = try gpa.alloc(EntrySource, n);
    errdefer gpa.free(sources);

    var built: usize = 0;
    errdefer {
        for (0..built) |i| gpa.free(entries[i].label);
    }

    for (mesh_entries.items, 0..) |te, i| {
        const fmt = detectMeshFormat(te.name) orelse unreachable;
        const label = try gpa.dupe(u8, te.name);
        errdefer gpa.free(label);

        entries[i] = .{
            .index = @intCast(i),
            .time_value = @floatFromInt(i),
            .label = label,
            .format = fmt,
            .uncompressed_size = te.size,
            .xml_kind = vtu_xml.DatasetKind.fromExtension(te.name),
        };
        sources[i] = .{ .tar_entry = te };
        built += 1;
    }

    return .{
        .gpa = gpa,
        .kind = .tar_archive,
        .entries = entries,
        .sources = sources,
    };
}

/// Sorted lookup over TAR entry names for archive-internal `.pvd` references.
///
/// Resolves like a linear scan would: the first entry (archive order) whose name
/// equals the target byte for byte wins; otherwise the first entry that matches with
/// `\` and `/` treated as equal. Case-sensitive. Two index arrays sorted by
/// (name, entry index) keep each lookup at O(log N) even with duplicate names.
const TarNameIndex = struct {
    entries: []const tar_source.TarEntryInfo,
    /// Entry indices ordered by (exact name, entry index).
    by_exact: []usize,
    /// Entry indices ordered by (separator-normalized name, entry index).
    by_normalized: []usize,

    fn init(gpa: std.mem.Allocator, entries: []const tar_source.TarEntryInfo) error{OutOfMemory}!TarNameIndex {
        const by_exact = try gpa.alloc(usize, entries.len);
        errdefer gpa.free(by_exact);
        const by_normalized = try gpa.alloc(usize, entries.len);
        errdefer gpa.free(by_normalized);

        for (by_exact, by_normalized, 0..) |*e, *nm, i| {
            e.* = i;
            nm.* = i;
        }
        std.mem.sort(usize, by_exact, entries, lessThanExact);
        std.mem.sort(usize, by_normalized, entries, lessThanNormalized);

        return .{
            .entries = entries,
            .by_exact = by_exact,
            .by_normalized = by_normalized,
        };
    }

    fn deinit(self: *TarNameIndex, gpa: std.mem.Allocator) void {
        gpa.free(self.by_exact);
        gpa.free(self.by_normalized);
        self.* = undefined;
    }

    fn find(self: *const TarNameIndex, target: []const u8) ?tar_source.TarEntryInfo {
        const e = self.lowerBound(self.by_exact, target, orderExact);
        if (e < self.by_exact.len) {
            const te = self.entries[self.by_exact[e]];
            if (std.mem.eql(u8, te.name, target)) return te;
        }
        const nm = self.lowerBound(self.by_normalized, target, orderNormalized);
        if (nm < self.by_normalized.len) {
            const te = self.entries[self.by_normalized[nm]];
            if (orderNormalized(te.name, target) == .eq) return te;
        }
        return null;
    }

    /// First position in `sorted` whose name is not less than `target`; ties are
    /// ordered by entry index, so this is the earliest matching entry.
    fn lowerBound(
        self: *const TarNameIndex,
        sorted: []const usize,
        target: []const u8,
        comptime orderFn: fn ([]const u8, []const u8) std.math.Order,
    ) usize {
        var lo: usize = 0;
        var hi: usize = sorted.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (orderFn(self.entries[sorted[mid]].name, target) == .lt) {
                lo = mid + 1;
            } else {
                hi = mid;
            }
        }
        return lo;
    }

    fn lessThanExact(entries: []const tar_source.TarEntryInfo, a: usize, b: usize) bool {
        return switch (orderExact(entries[a].name, entries[b].name)) {
            .lt => true,
            .gt => false,
            .eq => a < b,
        };
    }

    fn lessThanNormalized(entries: []const tar_source.TarEntryInfo, a: usize, b: usize) bool {
        return switch (orderNormalized(entries[a].name, entries[b].name)) {
            .lt => true,
            .gt => false,
            .eq => a < b,
        };
    }

    fn orderExact(a: []const u8, b: []const u8) std.math.Order {
        return std.mem.order(u8, a, b);
    }

    /// Byte order with `\` compared as `/`; `.eq` exactly when the names have the
    /// same length and match after that mapping.
    fn orderNormalized(a: []const u8, b: []const u8) std.math.Order {
        const common = @min(a.len, b.len);
        for (a[0..common], b[0..common]) |ca, cb| {
            const na: u8 = if (ca == '\\') '/' else ca;
            const nb: u8 = if (cb == '\\') '/' else cb;
            if (na != nb) return std.math.order(na, nb);
        }
        return std.math.order(a.len, b.len);
    }
};

fn zipEntryDir(name: []const u8) []const u8 {
    const idx = std.mem.lastIndexOfAny(u8, name, "/\\") orelse return "";
    return name[0..idx];
}

fn resolveZipRelativePathAlloc(
    gpa: std.mem.Allocator,
    base_dir: []const u8,
    rel: []const u8,
) error{OutOfMemory}![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);

    if (base_dir.len > 0) {
        var base_it = std.mem.tokenizeAny(u8, base_dir, "/\\");
        while (base_it.next()) |seg| {
            if (std.mem.eql(u8, seg, ".")) continue;
            if (out.items.len > 0) try out.append(gpa, '/');
            try out.appendSlice(gpa, seg);
        }
    }

    var rel_it = std.mem.tokenizeAny(u8, rel, "/\\");
    while (rel_it.next()) |seg| {
        if (std.mem.eql(u8, seg, ".")) continue;
        if (out.items.len > 0) try out.append(gpa, '/');
        try out.appendSlice(gpa, seg);
    }

    return try out.toOwnedSlice(gpa);
}

fn findZipEntryNormalized(arc: *const zip_source.ZipArchive, target: []const u8) ?zip_source.ZipEntryInfo {
    if (arc.findEntry(target)) |exact| return exact;
    for (arc.entries) |ze| {
        if (ze.name.len != target.len) continue;
        var matches = true;
        for (ze.name, target) |a, b| {
            const na = if (a == '\\') '/' else a;
            const nb = if (b == '\\') '/' else b;
            if (na != nb) {
                matches = false;
                break;
            }
        }
        if (matches) return ze;
    }
    return null;
}

fn detectMeshFormat(name: []const u8) ?MeshFormat {
    if (hasExtensionIgnoreCase(name, ".vtk")) return .vtk_legacy;
    if (vtu_xml.DatasetKind.fromExtension(name) != null) return .vtu_xml;
    if (hasExtensionIgnoreCase(name, ".csv")) return .csv;
    return null;
}

/// `detectMeshFormat`, also accepting gzip-compressed datasets (`.vtk.gz`, `.csv.gz`, ...).
fn detectStepFormat(name: []const u8) ?MeshFormat {
    if (detectMeshFormat(name)) |fmt| return fmt;
    if (!platform_paths.isGzDatasetFileName(name)) return null;
    return detectMeshFormat(platform_paths.stripGzExtension(name));
}

fn hasExtensionIgnoreCase(name: []const u8, ext: []const u8) bool {
    if (name.len < ext.len) return false;
    return std.ascii.eqlIgnoreCase(name[name.len - ext.len ..], ext);
}

// ---------------------------------------------------------------------------
// Active scalar selection and projection (FR-012)
// ---------------------------------------------------------------------------

/// Errors returned by `applyActiveScalar`.
pub const ActiveScalarError = error{
    ScalarFieldOutOfRange,
    ScalarLengthMismatch,
    OutOfMemory,
};

/// Parsed form of a CLI / MCP scalar spec (`name`, `point:name`, or `cell:name`).
pub const ScalarRef = struct {
    /// `null` when the spec has no `point:` / `cell:` prefix.
    domain: ?soa.ScalarDomain,
    name: []const u8,
};

/// Splits a `name` / `point:name` / `cell:name` spec. The returned name borrows `spec`.
pub fn parseScalarRef(spec: []const u8) ScalarRef {
    if (std.mem.startsWith(u8, spec, "point:")) return .{ .domain = .point, .name = spec["point:".len..] };
    if (std.mem.startsWith(u8, spec, "cell:")) return .{ .domain = .cell, .name = spec["cell:".len..] };
    return .{ .domain = null, .name = spec };
}

/// Resolves a scalar spec to an index into `mesh.scalar_fields` (`active_scalar_idx`).
/// A bare name prefers the `point` field over the `cell` field of the same name.
pub fn findScalarField(mesh: *const soa.SoaMesh, spec: []const u8) ?usize {
    const ref = parseScalarRef(spec);
    if (ref.domain) |domain| return mesh.scalar_fields.findIndex(domain, ref.name);
    return mesh.scalar_fields.findIndex(.point, ref.name) orelse
        mesh.scalar_fields.findIndex(.cell, ref.name);
}

/// Formats the MCP field id `"<domain>:<name>"` (e.g. `"cell:pressure"`) into `buf`.
pub fn formatScalarId(buf: []u8, field: soa.ScalarField) ![]u8 {
    return std.fmt.bufPrint(buf, "{s}:{s}", .{ @tagName(field.domain), field.name });
}

/// Projects scalar field `field_idx` of `mesh.scalar_fields` into `Vertex.scalar` and sets
/// `has_scalar`, returning the field's cached range for the color bar.
///
/// - `null`: the mesh is left untouched (the parser's default `Vertex.scalar`) and `null` is returned.
/// - `point` field: values are copied one-to-one.
/// - `cell` field: each vertex receives the mean of the finite values of the cells that
///   reference it (vertex-average buffer, `research.md`). Vertices referenced by no cell
///   receive `range.min`. The vertex values therefore span a sub-range of the returned range.
///
/// `Vertex.scalar` is overwritten; re-parse the step to restore the parser's default values.
pub fn applyActiveScalar(
    gpa: std.mem.Allocator,
    mesh: *soa.SoaMesh,
    field_idx: ?usize,
) ActiveScalarError!?soa.ScalarRange {
    const idx = field_idx orelse return null;
    const field = mesh.scalar_fields.get(idx) orelse return error.ScalarFieldOutOfRange;
    if (field.values.len != mesh.domainLength(field.domain)) return error.ScalarLengthMismatch;

    const out = mesh.scalarsMut();
    switch (field.domain) {
        .point => @memcpy(out, field.values),
        .cell => {
            const v_count = mesh.vertexCount();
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
        },
    }
    mesh.has_scalar = true;
    return field.range;
}

// ---------------------------------------------------------------------------
// Unit tests
// ---------------------------------------------------------------------------

const TestZipEntrySpec = struct {
    name: []const u8,
    data: []const u8,
    method: u16, // 0 = STORE, 8 = DEFLATE
};

fn testDeflateRawAlloc(gpa: std.mem.Allocator, src: []const u8) ![]u8 {
    const out_cap = @max(src.len * 2 + 128, 256);
    const out_buf = try gpa.alloc(u8, out_cap);
    defer gpa.free(out_buf);

    var out_w: std.Io.Writer = .fixed(out_buf);
    const comp_buf = try gpa.alloc(u8, std.compress.flate.max_window_len);
    defer gpa.free(comp_buf);

    var comp = try std.compress.flate.Compress.init(&out_w, comp_buf, .raw, .default);
    try comp.writer.writeAll(src);
    try comp.finish();

    return try gpa.dupe(u8, out_w.buffered());
}

fn testBuildZipAlloc(gpa: std.mem.Allocator, specs: []const TestZipEntrySpec) ![]u8 {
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

        const crc = std.hash.Crc32.hash(spec.data);
        const uncomp_size: u32 = @intCast(spec.data.len);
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

fn testTarWriteOctal(field: []u8, value: u64) void {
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

const TestTarEntrySpec = struct {
    name: []const u8,
    data: []const u8,
};

fn testBuildTarAlloc(gpa: std.mem.Allocator, specs: []const TestTarEntrySpec) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);

    for (specs) |spec| {
        var header: [512]u8 = @splat(0);
        @memcpy(header[0..spec.name.len], spec.name);
        testTarWriteOctal(header[100..108], 0o644);
        testTarWriteOctal(header[108..116], 0);
        testTarWriteOctal(header[116..124], 0);
        testTarWriteOctal(header[124..136], spec.data.len);
        testTarWriteOctal(header[136..148], 0);
        header[156] = '0';
        @memcpy(header[257..263], "ustar\x00");
        @memcpy(header[263..265], "00");

        @memset(header[148..156], ' ');
        var sum: u64 = 0;
        for (header) |b| sum += b;
        testTarWriteOctal(header[148..155], sum);

        try out.appendSlice(gpa, &header);
        try out.appendSlice(gpa, spec.data);
        const pad = std.mem.alignForward(usize, spec.data.len, 512) - spec.data.len;
        try out.appendNTimes(gpa, 0, pad);
    }
    try out.appendNTimes(gpa, 0, 2 * 512);
    return try out.toOwnedSlice(gpa);
}

/// Gzip member of stored deflate blocks (no compressor API needed).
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

fn tmpSubPath(
    io: std.Io,
    tmp: std.testing.TmpDir,
    sub_path: []const u8,
    buf: []u8,
) ![]const u8 {
    const dir_len = try tmp.dir.realPath(io, buf);
    if (sub_path.len == 0) return buf[0..dir_len];
    const rest = try std.fmt.bufPrint(buf[dir_len..], "{s}{s}", .{
        std.fs.path.sep_str,
        sub_path,
    });
    return buf[0 .. dir_len + rest.len];
}

fn countDirEntries(io: std.Io, dir: std.Io.Dir) !usize {
    var count: usize = 0;
    var buf: [std.Io.Dir.Reader.min_buffer_len]u8 align(@alignOf(usize)) = undefined;
    var reader: std.Io.Dir.Reader = .init(dir, &buf);
    while (try reader.next(io)) |_| {
        count += 1;
    }
    return count;
}

const sample_vtk_step1 =
    \\# vtk DataFile Version 3.0
    \\Step 1
    \\ASCII
    \\DATASET POLYDATA
    \\POINTS 2 float
    \\1.0 2.0 3.0
    \\4.0 5.0 6.0
    \\
;

const sample_csv_step2 =
    \\x,y,z,scalar
    \\7.0,8.0,9.0,1.5
    \\
;

const sample_vtk_step10 =
    \\# vtk DataFile Version 3.0
    \\Step 10
    \\ASCII
    \\DATASET POLYDATA
    \\POINTS 3 float
    \\10.0 11.0 12.0
    \\13.0 14.0 15.0
    \\16.0 17.0 18.0
    \\
;

test "DatasetSequence opens multi-step ZIP (STORE + DEFLATE) with zero temp files" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    const zip_bytes = try testBuildZipAlloc(gpa, &.{
        .{ .name = "__MACOSX/._step_1.vtk", .data = "junk", .method = 0 },
        .{ .name = "step_10.vtk", .data = sample_vtk_step10, .method = 8 },
        .{ .name = "step_2.csv", .data = sample_csv_step2, .method = 0 },
        .{ .name = "step_1.vtk", .data = sample_vtk_step1, .method = 8 },
        .{ .name = ".hidden.csv", .data = "1,2,3\n", .method = 0 },
    });
    defer gpa.free(zip_bytes);

    try tmp.dir.writeFile(io, .{ .sub_path = "sim.zip", .data = zip_bytes });
    const count_before = try countDirEntries(io, tmp.dir);
    try std.testing.expectEqual(@as(usize, 1), count_before);

    var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const zip_path = try tmpSubPath(io, tmp, "sim.zip", &path_buf);

    var seq = try DatasetSequence.open(io, gpa, zip_path);
    defer seq.deinit();

    try std.testing.expectEqual(SourceKind.zip_archive, seq.kind);
    try std.testing.expectEqual(@as(u32, 3), seq.stepCount());

    const m0 = try seq.stepMeta(0);
    const m1 = try seq.stepMeta(1);
    const m2 = try seq.stepMeta(2);
    try std.testing.expectEqualStrings("step_1.vtk", m0.label);
    try std.testing.expectEqual(MeshFormat.vtk_legacy, m0.format);
    try std.testing.expectEqualStrings("step_2.csv", m1.label);
    try std.testing.expectEqual(MeshFormat.csv, m1.format);
    try std.testing.expectEqualStrings("step_10.vtk", m2.label);
    try std.testing.expectEqual(MeshFormat.vtk_legacy, m2.format);

    var mesh0 = try seq.loadStepMesh(io, gpa, 0);
    defer mesh0.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 2), mesh0.vertexCount());
    try std.testing.expectEqualSlices(f32, &.{ 1.0, 4.0 }, mesh0.xs());

    var mesh1 = try seq.loadStepMesh(io, gpa, 1);
    defer mesh1.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 1), mesh1.vertexCount());
    try std.testing.expect(mesh1.has_scalar);
    try std.testing.expectEqualSlices(f32, &.{1.5}, mesh1.scalars());

    var mesh2 = try seq.loadStepMesh(io, gpa, 2);
    defer mesh2.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 3), mesh2.vertexCount());
    try std.testing.expectEqualSlices(f32, &.{ 10.0, 13.0, 16.0 }, mesh2.xs());

    // Zero temporary files may be written to tmp.dir during open or loadStepMesh.
    try std.testing.expectEqual(@as(usize, 1), try countDirEntries(io, tmp.dir));
}

test "DatasetSequence opens ZIP containing .pvd collection" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    const pvd_xml =
        \\<VTKFile type="Collection">
        \\  <Collection>
        \\    <DataSet timestep="2.5" file="./steps/step_10.vtk"/>
        \\    <DataSet timestep="0.5" file="steps/step_1.vtk"/>
        \\  </Collection>
        \\</VTKFile>
    ;

    const zip_bytes = try testBuildZipAlloc(gpa, &.{
        .{ .name = "sim/steps/step_10.vtk", .data = sample_vtk_step10, .method = 8 },
        .{ .name = "sim/steps/step_1.vtk", .data = sample_vtk_step1, .method = 0 },
        .{ .name = "sim/run.pvd", .data = pvd_xml, .method = 8 },
    });
    defer gpa.free(zip_bytes);

    try tmp.dir.writeFile(io, .{ .sub_path = "pvd_sim.zip", .data = zip_bytes });
    var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const zip_path = try tmpSubPath(io, tmp, "pvd_sim.zip", &path_buf);

    var seq = try DatasetSequence.open(io, gpa, zip_path);
    defer seq.deinit();

    try std.testing.expectEqual(SourceKind.zip_archive, seq.kind);
    try std.testing.expectEqual(@as(u32, 2), seq.stepCount());
    try std.testing.expectEqual(@as(f64, 0.5), (try seq.stepMeta(0)).time_value);
    try std.testing.expectEqual(@as(f64, 2.5), (try seq.stepMeta(1)).time_value);

    var mesh0 = try seq.loadStepMesh(io, gpa, 0);
    defer mesh0.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 2), mesh0.vertexCount());

    var mesh1 = try seq.loadStepMesh(io, gpa, 1);
    defer mesh1.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 3), mesh1.vertexCount());
}

test "DatasetSequence opens .pvd collection, directory sequence, and single file" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    try tmp.dir.createDir(io, "seq", .default_dir);
    try tmp.dir.writeFile(io, .{ .sub_path = "seq/step_10.vtk", .data = sample_vtk_step10 });
    try tmp.dir.writeFile(io, .{ .sub_path = "seq/step_2.csv", .data = sample_csv_step2 });
    try tmp.dir.writeFile(io, .{ .sub_path = "seq/step_1.vtk", .data = sample_vtk_step1 });
    try tmp.dir.writeFile(io, .{ .sub_path = "seq/.ignored.csv", .data = "0,0,0\n" });
    try tmp.dir.writeFile(io, .{
        .sub_path = "collection.pvd",
        .data =
        \\<VTKFile type="Collection">
        \\  <Collection>
        \\    <DataSet timestep="10.0" file="seq/step_10.vtk"/>
        \\    <DataSet timestep="1.5" file="seq/step_2.csv"/>
        \\  </Collection>
        \\</VTKFile>
        ,
    });

    // 1. Directory sequence (.file_list) sorted naturally.
    {
        var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const dir_path = try tmpSubPath(io, tmp, "seq", &dir_buf);

        var seq = try DatasetSequence.open(io, gpa, dir_path);
        defer seq.deinit();

        try std.testing.expectEqual(SourceKind.file_list, seq.kind);
        try std.testing.expectEqual(@as(u32, 3), seq.stepCount());
        try std.testing.expectEqualStrings("step_1.vtk", (try seq.stepMeta(0)).label);
        try std.testing.expectEqualStrings("step_2.csv", (try seq.stepMeta(1)).label);
        try std.testing.expectEqualStrings("step_10.vtk", (try seq.stepMeta(2)).label);

        var m2 = try seq.loadStepMesh(io, gpa, 2);
        defer m2.deinit(gpa);
        try std.testing.expectEqual(@as(usize, 3), m2.vertexCount());
    }

    // 2. .pvd collection (.pvd_collection).
    {
        var pvd_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const pvd_path = try tmpSubPath(io, tmp, "collection.pvd", &pvd_buf);

        var seq = try DatasetSequence.open(io, gpa, pvd_path);
        defer seq.deinit();

        try std.testing.expectEqual(SourceKind.pvd_collection, seq.kind);
        try std.testing.expectEqual(@as(u32, 2), seq.stepCount());
        try std.testing.expectEqual(@as(f64, 1.5), (try seq.stepMeta(0)).time_value);
        try std.testing.expectEqual(@as(f64, 10.0), (try seq.stepMeta(1)).time_value);

        var m0 = try seq.loadStepMesh(io, gpa, 0);
        defer m0.deinit(gpa);
        try std.testing.expectEqual(@as(usize, 1), m0.vertexCount());
    }

    // 3. Single file (.single_file).
    {
        var single_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const single_path = try tmpSubPath(io, tmp, "seq/step_2.csv", &single_buf);

        var seq = try DatasetSequence.open(io, gpa, single_path);
        defer seq.deinit();

        try std.testing.expectEqual(SourceKind.single_file, seq.kind);
        try std.testing.expectEqual(@as(u32, 1), seq.stepCount());
        try std.testing.expectEqualStrings("step_2.csv", (try seq.stepMeta(0)).label);

        var m0 = try seq.loadStepMesh(io, gpa, 0);
        defer m0.deinit(gpa);
        try std.testing.expectEqual(@as(usize, 1), m0.vertexCount());
    }

    // 4. Empty directory returns NoSupportedDatasets.
    {
        try tmp.dir.createDir(io, "empty_dir", .default_dir);
        var empty_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const empty_path = try tmpSubPath(io, tmp, "empty_dir", &empty_buf);
        try std.testing.expectError(error.NoSupportedDatasets, DatasetSequence.open(io, gpa, empty_path));
    }
}

test "DatasetSequence opens .tar and .tar.gz archives with zero temp files" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    const tar_bytes = try testBuildTarAlloc(gpa, &.{
        .{ .name = "__MACOSX/._step_1.vtk", .data = "junk" },
        .{ .name = "./run/step_10.vtk", .data = sample_vtk_step10 },
        .{ .name = "run/step_2.csv", .data = sample_csv_step2 },
        .{ .name = "run/._step_2.csv", .data = "junk" },
        .{ .name = "run/step_1.vtk", .data = sample_vtk_step1 },
        .{ .name = "run/readme.txt", .data = "notes" },
    });
    defer gpa.free(tar_bytes);
    const tgz_bytes = try testGzipStoredAlloc(gpa, tar_bytes);
    defer gpa.free(tgz_bytes);

    try tmp.dir.writeFile(io, .{ .sub_path = "sim.tar", .data = tar_bytes });
    try tmp.dir.writeFile(io, .{ .sub_path = "sim.tar.gz", .data = tgz_bytes });
    // Unknown extension: detected by the gzip magic and the inflated ustar magic.
    try tmp.dir.writeFile(io, .{ .sub_path = "sim.bin", .data = tgz_bytes });

    for ([_][]const u8{ "sim.tar", "sim.tar.gz", "sim.bin" }) |name| {
        var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const path = try tmpSubPath(io, tmp, name, &path_buf);

        var seq = try DatasetSequence.open(io, gpa, path);
        defer seq.deinit();

        try std.testing.expectEqual(SourceKind.tar_archive, seq.kind);
        try std.testing.expectEqual(@as(u32, 3), seq.stepCount());
        try std.testing.expectEqualStrings("run/step_1.vtk", (try seq.stepMeta(0)).label);
        try std.testing.expectEqualStrings("run/step_2.csv", (try seq.stepMeta(1)).label);
        try std.testing.expectEqualStrings("run/step_10.vtk", (try seq.stepMeta(2)).label);
        try std.testing.expectEqual(@as(u64, sample_vtk_step10.len), (try seq.stepMeta(2)).uncompressed_size);

        var mesh0 = try seq.loadStepMesh(io, gpa, 0);
        defer mesh0.deinit(gpa);
        try std.testing.expectEqualSlices(f32, &.{ 1.0, 4.0 }, mesh0.xs());

        var mesh2 = try seq.loadStepMesh(io, gpa, 2);
        defer mesh2.deinit(gpa);
        try std.testing.expectEqual(@as(usize, 3), mesh2.vertexCount());
    }

    try std.testing.expectEqual(@as(usize, 3), try countDirEntries(io, tmp.dir));
}

test "DatasetSequence opens .tgz containing .pvd collection" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    const pvd_xml =
        \\<VTKFile type="Collection">
        \\  <Collection>
        \\    <DataSet timestep="2.5" file="./steps/step_10.vtk"/>
        \\    <DataSet timestep="0.5" file="steps/step_1.vtk"/>
        \\  </Collection>
        \\</VTKFile>
    ;

    const tar_bytes = try testBuildTarAlloc(gpa, &.{
        .{ .name = "./sim/steps/step_10.vtk", .data = sample_vtk_step10 },
        .{ .name = "sim/steps/step_1.vtk", .data = sample_vtk_step1 },
        .{ .name = "./sim/run.pvd", .data = pvd_xml },
    });
    defer gpa.free(tar_bytes);
    const tgz_bytes = try testGzipStoredAlloc(gpa, tar_bytes);
    defer gpa.free(tgz_bytes);

    try tmp.dir.writeFile(io, .{ .sub_path = "pvd_sim.tgz", .data = tgz_bytes });
    var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try tmpSubPath(io, tmp, "pvd_sim.tgz", &path_buf);

    var seq = try DatasetSequence.open(io, gpa, path);
    defer seq.deinit();

    try std.testing.expectEqual(SourceKind.tar_archive, seq.kind);
    try std.testing.expectEqual(@as(u32, 2), seq.stepCount());
    try std.testing.expectEqual(@as(f64, 0.5), (try seq.stepMeta(0)).time_value);
    try std.testing.expectEqual(@as(f64, 2.5), (try seq.stepMeta(1)).time_value);
    try std.testing.expectEqual(TimeVariableKind.pvd_timestep, seq.timeAxis().kind);

    var mesh1 = try seq.loadStepMesh(io, gpa, 1);
    defer mesh1.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 3), mesh1.vertexCount());
}

test "DatasetSequence opens a single .vtk.gz in memory" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    const gz_bytes = try testGzipStoredAlloc(gpa, sample_vtk_step1);
    defer gpa.free(gz_bytes);
    try tmp.dir.writeFile(io, .{ .sub_path = "flow.vtk.gz", .data = gz_bytes });
    // Not gzip despite the name.
    try tmp.dir.writeFile(io, .{ .sub_path = "fake.vtu.gz", .data = "<VTKFile/>" });

    var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try tmpSubPath(io, tmp, "flow.vtk.gz", &path_buf);

    var seq = try DatasetSequence.open(io, gpa, path);
    defer seq.deinit();

    try std.testing.expectEqual(SourceKind.single_file, seq.kind);
    try std.testing.expectEqual(@as(u32, 1), seq.stepCount());
    const meta = try seq.stepMeta(0);
    try std.testing.expectEqualStrings("flow.vtk.gz", meta.label);
    try std.testing.expectEqual(MeshFormat.vtk_legacy, meta.format);
    try std.testing.expectEqual(@as(u64, sample_vtk_step1.len), meta.uncompressed_size);

    var mesh = try seq.loadStepMesh(io, gpa, 0);
    defer mesh.deinit(gpa);
    try std.testing.expectEqualSlices(f32, &.{ 1.0, 4.0 }, mesh.xs());

    var fake_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const fake_path = try tmpSubPath(io, tmp, "fake.vtu.gz", &fake_buf);
    try std.testing.expectError(error.InvalidGzip, DatasetSequence.open(io, gpa, fake_path));
}

test "DatasetSequence.openPaths natural-sorts multiple files into one time series" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    const gz_csv = try testGzipStoredAlloc(gpa, sample_csv_step2);
    defer gpa.free(gz_csv);

    try tmp.dir.writeFile(io, .{ .sub_path = "step_10.vtk", .data = sample_vtk_step10 });
    try tmp.dir.writeFile(io, .{ .sub_path = "step_2.csv.gz", .data = gz_csv });
    try tmp.dir.writeFile(io, .{ .sub_path = "step_1.vtk", .data = sample_vtk_step1 });
    try tmp.dir.writeFile(io, .{ .sub_path = "notes.txt", .data = "ignored" });

    var buf_a: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var buf_b: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var buf_c: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var buf_d: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const input = [_][]const u8{
        try tmpSubPath(io, tmp, "step_10.vtk", &buf_a),
        try tmpSubPath(io, tmp, "step_2.csv.gz", &buf_b),
        try tmpSubPath(io, tmp, "notes.txt", &buf_c),
        try tmpSubPath(io, tmp, "step_1.vtk", &buf_d),
    };

    var seq = try DatasetSequence.openPaths(io, gpa, &input);
    defer seq.deinit();

    try std.testing.expectEqual(SourceKind.file_list, seq.kind);
    try std.testing.expectEqual(@as(u32, 3), seq.stepCount());
    try std.testing.expectEqualStrings("step_1.vtk", (try seq.stepMeta(0)).label);
    try std.testing.expectEqualStrings("step_2.csv.gz", (try seq.stepMeta(1)).label);
    try std.testing.expectEqual(MeshFormat.csv, (try seq.stepMeta(1)).format);
    try std.testing.expectEqualStrings("step_10.vtk", (try seq.stepMeta(2)).label);
    try std.testing.expectEqual(@as(f64, 2.0), (try seq.stepMeta(2)).time_value);

    var mesh1 = try seq.loadStepMesh(io, gpa, 1);
    defer mesh1.deinit(gpa);
    try std.testing.expectEqualSlices(f32, &.{1.5}, mesh1.scalars());

    // One path delegates to `open`; no supported path fails.
    var single = try DatasetSequence.openPaths(io, gpa, input[3..4]);
    defer single.deinit();
    try std.testing.expectEqual(SourceKind.single_file, single.kind);

    try std.testing.expectError(error.NoSupportedDatasets, DatasetSequence.openPaths(io, gpa, &.{}));
    const only_notes = [_][]const u8{ input[2], input[2] };
    try std.testing.expectError(error.NoSupportedDatasets, DatasetSequence.openPaths(io, gpa, &only_notes));
}

/// Linear `.pvd` reference resolution used before `TarNameIndex`; kept as the
/// reference behavior. Returns the entry index.
fn testFindTarEntryLinear(entries: []const tar_source.TarEntryInfo, target: []const u8) ?usize {
    for (entries, 0..) |te, i| {
        if (std.mem.eql(u8, te.name, target)) return i;
    }
    for (entries, 0..) |te, i| {
        if (te.name.len != target.len) continue;
        var matches = true;
        for (te.name, target) |a, b| {
            const na = if (a == '\\') '/' else a;
            const nb = if (b == '\\') '/' else b;
            if (na != nb) {
                matches = false;
                break;
            }
        }
        if (matches) return i;
    }
    return null;
}

test "TarNameIndex resolves .pvd references like the linear scan" {
    const gpa = std.testing.allocator;

    const names = [_][]const u8{
        "run\\step_1.vtu", // backslash variant before the exact name
        "run/step_1.vtu",
        "run/step_2.vtu",
        "run/step_2.vtu", // duplicate: the first one wins
        "run\\step_3.vtu",
        "run\\step_3.vtu",
        "Run/Step_4.vtu", // case differs: no match
        "run/step_10.vtu",
        "run/step_1.vtu.bak",
    };
    var entries: [names.len]tar_source.TarEntryInfo = undefined;
    for (&entries, names, 0..) |*te, name, i| {
        te.* = .{ .name = name, .data_offset = i, .size = 0 };
    }

    var index = try TarNameIndex.init(gpa, &entries);
    defer index.deinit(gpa);

    const Case = struct { target: []const u8, expected: ?usize };
    const cases = [_]Case{
        .{ .target = "run/step_1.vtu", .expected = 1 },
        .{ .target = "run\\step_1.vtu", .expected = 0 },
        .{ .target = "run/step_2.vtu", .expected = 2 },
        .{ .target = "run\\step_2.vtu", .expected = 2 },
        .{ .target = "run/step_3.vtu", .expected = 4 },
        .{ .target = "run/step_4.vtu", .expected = null },
        .{ .target = "Run/Step_4.vtu", .expected = 6 },
        .{ .target = "run/step_10.vtu", .expected = 7 },
        .{ .target = "run/step_1.vt", .expected = null },
        .{ .target = "run/step_99.vtu", .expected = null },
        .{ .target = "", .expected = null },
        .{ .target = "zzz", .expected = null },
    };
    for (cases) |c| {
        const linear = testFindTarEntryLinear(&entries, c.target);
        try std.testing.expectEqual(c.expected, linear);
        const found: ?usize = if (index.find(c.target)) |te| te.data_offset else null;
        try std.testing.expectEqual(linear, found);
    }

    // Empty archive.
    var empty = try TarNameIndex.init(gpa, &.{});
    defer empty.deinit(gpa);
    try std.testing.expect(empty.find("run/step_1.vtu") == null);
}

test "TarNameIndex resolves 10,000 shuffled entries by binary search" {
    const gpa = std.testing.allocator;
    const count = 10_000;
    const name_len = "seq/step_00000.vtu".len;

    const name_buf = try gpa.alloc(u8, count * name_len);
    defer gpa.free(name_buf);
    const entries = try gpa.alloc(tar_source.TarEntryInfo, count);
    defer gpa.free(entries);

    // Step `i` lives at position `(i * 7919) % count` (7919 is coprime with 10,000);
    // every third entry uses a backslash separator.
    for (0..count) |i| {
        const pos = (i * 7919) % count;
        const sep: u8 = if (i % 3 == 0) '\\' else '/';
        const name = try std.fmt.bufPrint(name_buf[pos * name_len ..][0..name_len], "seq{c}step_{d:0>5}.vtu", .{ sep, i });
        entries[pos] = .{ .name = name, .data_offset = pos, .size = 0 };
    }

    var index = try TarNameIndex.init(gpa, entries);
    defer index.deinit(gpa);

    var target_buf: [name_len]u8 = undefined;
    for (0..count) |i| {
        const target = try std.fmt.bufPrint(&target_buf, "seq/step_{d:0>5}.vtu", .{i});
        const te = index.find(target) orelse return error.TestUnexpectedResult;
        try std.testing.expectEqual((i * 7919) % count, te.data_offset);
        // Spot-check against the linear reference (a full cross-check is O(N^2)).
        if (i % 997 == 0) try std.testing.expectEqual(testFindTarEntryLinear(entries, target), te.data_offset);
    }
    try std.testing.expect(index.find("seq/step_10000.vtu") == null);
}

test "detectMeshFormat maps every VTK XML extension to .vtu_xml with its dataset kind" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    try std.testing.expectEqual(@as(?MeshFormat, .vtu_xml), detectMeshFormat("a.vtu"));
    try std.testing.expectEqual(@as(?MeshFormat, .vtu_xml), detectMeshFormat("a.VTP"));
    try std.testing.expectEqual(@as(?MeshFormat, .vtu_xml), detectMeshFormat("dir/a.vti"));
    try std.testing.expectEqual(@as(?MeshFormat, .vtu_xml), detectMeshFormat("a.vts"));
    try std.testing.expectEqual(@as(?MeshFormat, .vtu_xml), detectMeshFormat("a.vtr"));
    try std.testing.expectEqual(@as(?MeshFormat, null), detectMeshFormat("a.pvd"));
    try std.testing.expectEqual(@as(?MeshFormat, null), detectMeshFormat("a.txt"));

    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    // `open` does not parse, so the content does not matter here.
    try tmp.dir.writeFile(io, .{ .sub_path = "grid.vti", .data = "<VTKFile/>" });

    var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try tmpSubPath(io, tmp, "grid.vti", &path_buf);
    var seq = try DatasetSequence.open(io, gpa, path);
    defer seq.deinit();

    const meta = try seq.stepMeta(0);
    try std.testing.expectEqual(MeshFormat.vtu_xml, meta.format);
    try std.testing.expectEqual(@as(?vtu_xml.DatasetKind, .image_data), meta.xml_kind);
    try std.testing.expectEqual(@as(?f64, null), meta.pvd_timestep);

    // Single file: only `sequence_index`.
    try std.testing.expectEqual(@as(u32, 1), seq.timeAxisCount());
    const axis = seq.timeAxis();
    try std.testing.expectEqual(TimeVariableKind.sequence_index, axis.kind);
    try std.testing.expectEqualStrings(sequence_index_name, axis.name);
}

test "pvd collection offers timestep (default) and sequence_index time axes" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "a.vtk", .data = sample_vtk_step1 });
    try tmp.dir.writeFile(io, .{ .sub_path = "b.vtk", .data = sample_vtk_step10 });
    try tmp.dir.writeFile(io, .{
        .sub_path = "run.pvd",
        .data =
        \\<VTKFile type="Collection">
        \\  <Collection>
        \\    <DataSet timestep="0.5" file="a.vtk"/>
        \\    <DataSet timestep="2.0" file="b.vtk"/>
        \\  </Collection>
        \\</VTKFile>
        ,
    });

    var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try tmpSubPath(io, tmp, "run.pvd", &path_buf);
    var seq = try DatasetSequence.open(io, gpa, path);
    defer seq.deinit();

    try std.testing.expectEqual(@as(u32, 2), seq.timeAxisCount());
    const axis = seq.timeAxis();
    try std.testing.expectEqual(TimeVariableKind.pvd_timestep, axis.kind);
    try std.testing.expectEqualStrings("timestep", axis.name);
    try std.testing.expectEqual(TimeVariableKind.sequence_index, axis.available_sources[1].kind);
    try std.testing.expectEqual(@as(?f64, 2.0), (try seq.stepMeta(1)).pvd_timestep);

    try std.testing.expectEqual(@as(?u32, 0), seq.findTimeAxis("timestep"));
    try std.testing.expectEqual(@as(?u32, 1), seq.findTimeAxis("index"));
    try std.testing.expectEqual(@as(?u32, 1), seq.findTimeAxis("Sequence_Index"));
    try std.testing.expectEqual(@as(?u32, 1), seq.findTimeAxis("1"));
    try std.testing.expectEqual(@as(?u32, null), seq.findTimeAxis("2"));
    try std.testing.expectEqual(@as(?u32, null), seq.findTimeAxis("TimeValue"));

    const r0 = seq.timeRange();
    try std.testing.expectEqual(@as(f64, 0.5), r0.start);
    try std.testing.expectEqual(@as(f64, 2.0), r0.end);

    try seq.selectTimeAxis(1);
    try std.testing.expectEqual(@as(u32, 1), seq.activeTimeAxis());
    try std.testing.expectEqual(@as(f64, 1.0), (try seq.stepMeta(1)).time_value);
    try std.testing.expectError(error.TimeAxisOutOfRange, seq.selectTimeAxis(2));

    // No FieldData and not CSV: scanning adds nothing and keeps the active axis.
    try seq.scanTimeSources(io);
    try std.testing.expectEqual(@as(u32, 2), seq.timeAxisCount());
    try std.testing.expectEqual(@as(u32, 1), seq.activeTimeAxis());
    try std.testing.expectEqual(@as(u32, 0), seq.suggestedTimeAxis());
}

test "scanTimeSources detects Legacy FieldData TimeValue and is repeatable" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    const hdr = "# vtk DataFile Version 3.0\nT\nASCII\nDATASET POLYDATA\n";
    const pts = "POINTS 1 float\n0 0 0\n";

    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "seq", .default_dir);
    try tmp.dir.writeFile(io, .{
        .sub_path = "seq/s_1.vtk",
        .data = hdr ++ "FIELD FieldData 1\nTimeValue 1 1 double\n0.25\n" ++ pts,
    });
    try tmp.dir.writeFile(io, .{
        .sub_path = "seq/s_2.vtk",
        .data = hdr ++ "FIELD FieldData 1\nTimeValue 1 1 double\n0.75\n" ++ pts,
    });

    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir_path = try tmpSubPath(io, tmp, "seq", &dir_buf);
    var seq = try DatasetSequence.open(io, gpa, dir_path);
    defer seq.deinit();

    try std.testing.expectEqual(@as(u32, 1), seq.timeAxisCount());
    try seq.scanTimeSources(io);
    try std.testing.expectEqual(@as(u32, 2), seq.timeAxisCount());

    const field_id = seq.findTimeAxis("TimeValue") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u32, 1), field_id);
    try std.testing.expectEqual(field_id, seq.suggestedTimeAxis());
    try std.testing.expectEqual(@as(?f64, 0.75), (try seq.stepMeta(1)).field_time);
    // Default axis is unchanged until selected.
    try std.testing.expectEqual(@as(f64, 1.0), (try seq.stepMeta(1)).time_value);

    try seq.selectTimeAxis(field_id);
    try std.testing.expectEqual(TimeVariableKind.field_time_value, seq.timeAxis().kind);
    try std.testing.expectEqual(@as(f64, 0.25), (try seq.stepMeta(0)).time_value);
    try std.testing.expectEqual(@as(f64, 0.75), (try seq.stepMeta(1)).time_value);

    // Rescanning replaces the scanned sources without duplicates and keeps the selection.
    try seq.scanTimeSources(io);
    try std.testing.expectEqual(@as(u32, 2), seq.timeAxisCount());
    try std.testing.expectEqual(field_id, seq.activeTimeAxis());
    try std.testing.expectEqual(@as(f64, 0.75), (try seq.stepMeta(1)).time_value);
}

/// A one-point `.vtu` whose `TimeValue` is `t` in a Base64 binary array of
/// `type_name` (`Float32` or `Float64`). Tests of other modules use it too.
pub fn test013TimeVtuAlloc(gpa: std.mem.Allocator, type_name: []const u8, t: f64) ![]u8 {
    return test013FieldVtuAlloc(gpa, type_name, "TimeValue", t);
}

/// `test013TimeVtuAlloc` with the field array named `field_name`; a name other
/// than `TimeValue` / `TIME` gives a step with no time (013 FR-032).
pub fn test013FieldVtuAlloc(gpa: std.mem.Allocator, type_name: []const u8, field_name: []const u8, t: f64) ![]u8 {
    var raw: [12]u8 = undefined;
    const is_f32 = std.mem.eql(u8, type_name, "Float32");
    const len: u32 = if (is_f32) 4 else 8;
    std.mem.writeInt(u32, raw[0..4], len, .little);
    if (is_f32) {
        std.mem.writeInt(u32, raw[4..8], @bitCast(@as(f32, @floatCast(t))), .little);
    } else {
        std.mem.writeInt(u64, raw[4..12], @bitCast(t), .little);
    }
    var b64: [16]u8 = undefined;
    const enc = std.base64.standard.Encoder.encode(&b64, raw[0 .. 4 + len]);
    return std.fmt.allocPrint(gpa,
        \\<VTKFile type="UnstructuredGrid" byte_order="LittleEndian">
        \\  <UnstructuredGrid>
        \\    <FieldData>
        \\      <DataArray type="{s}" Name="{s}" NumberOfTuples="1" format="binary">{s}</DataArray>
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
    , .{ type_name, field_name, enc });
}

/// `test013FieldVtuAlloc` with `<FieldData>` after the piece, where the head
/// scan does not look (013 FR-034); a whole parse still finds the time.
pub fn test034LateFieldVtuAlloc(gpa: std.mem.Allocator, field_name: []const u8, t: f64) ![]u8 {
    const early = try test013FieldVtuAlloc(gpa, "Float64", field_name, t);
    defer gpa.free(early);
    const f0 = std.mem.indexOf(u8, early, "    <FieldData>").?;
    const f1 = std.mem.indexOf(u8, early, "    <Piece").?;
    const p1 = std.mem.indexOf(u8, early, "  </UnstructuredGrid>").?;
    return std.mem.concat(gpa, u8, &.{ early[0..f0], early[f1..p1], early[f0..f1], early[p1..] });
}

test "013 FR-025: steps of Float32 VTU times carry time_float32 on the TimeValue axis, so 0.1 shows as 0.1; Float64 ones are as before" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    for ([_][]const u8{ "Float32", "Float64" }) |type_name| {
        errdefer std.debug.print("  ^ {s}\n", .{type_name});
        const is_f32 = std.mem.eql(u8, type_name, "Float32");
        try tmp.dir.createDir(io, type_name, .default_dir);
        for ([_]f64{ 0.1, 0.2 }, 0..) |t, k| {
            const xml = try test013TimeVtuAlloc(gpa, type_name, t);
            defer gpa.free(xml);
            var name_buf: [64]u8 = undefined;
            const sub = try std.fmt.bufPrint(&name_buf, "{s}/s_{d}.vtu", .{ type_name, k + 1 });
            try tmp.dir.writeFile(io, .{ .sub_path = sub, .data = xml });
        }
        var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const dir_path = try tmpSubPath(io, tmp, type_name, &dir_buf);
        var seq = try DatasetSequence.open(io, gpa, dir_path);
        defer seq.deinit();
        try seq.scanTimeSources(io);
        const field_id = seq.findTimeAxis("TimeValue") orelse return error.TestUnexpectedResult;

        // The step order axis is not a Float32 time.
        try std.testing.expect(!(try seq.stepMeta(0)).time_float32);
        try std.testing.expectEqual(is_f32, (try seq.stepMeta(0)).field_time_float32);

        try seq.selectTimeAxis(field_id);
        for ([_][]const u8{ "0.1", "0.2" }, 0..) |want, k| {
            const e = try seq.stepMeta(@intCast(k));
            try std.testing.expectEqual(is_f32, e.time_float32);
            var buf: [32]u8 = undefined;
            const shown = if (e.time_float32)
                try std.fmt.bufPrint(&buf, "{d}", .{@as(f32, @floatCast(e.time_value))})
            else
                try std.fmt.bufPrint(&buf, "{d}", .{e.time_value});
            try std.testing.expectEqualStrings(want, shown);
        }
        // Back to the step order: the flag goes with the axis.
        try seq.selectTimeAxis(0);
        try std.testing.expect(!(try seq.stepMeta(1)).time_float32);
    }
}

test "scanTimeSources offers CSV columns present in every step" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "csv", .default_dir);
    try tmp.dir.writeFile(io, .{ .sub_path = "csv/p_1.csv", .data = "x,y,z,t,only_first\n0,0,0,0.0,1\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "csv/p_2.csv", .data = "x,y,z,T\n1,1,1,0.5\n" });

    var dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir_path = try tmpSubPath(io, tmp, "csv", &dir_buf);
    var seq = try DatasetSequence.open(io, gpa, dir_path);
    defer seq.deinit();

    try seq.scanTimeSources(io);
    // sequence_index + x, y, z, t (`only_first` is missing from the second step).
    try std.testing.expectEqual(@as(u32, 5), seq.timeAxisCount());
    try std.testing.expectEqual(@as(?u32, null), seq.findTimeAxis("only_first"));

    const t_id = seq.suggestedTimeAxis();
    const t_src = seq.timeAxis().available_sources[t_id];
    try std.testing.expectEqual(TimeVariableKind.csv_column, t_src.kind);
    try std.testing.expectEqualStrings("t", t_src.name);
    try std.testing.expectEqual(@as(?usize, 3), t_src.csv_column);
    try std.testing.expectEqual(@as(?u32, t_id), seq.findTimeAxis("csv_column:T"));

    try seq.selectTimeAxis(t_id);
    try std.testing.expectEqual(@as(f64, 0.0), (try seq.stepMeta(0)).time_value);
    try std.testing.expectEqual(@as(f64, 0.5), (try seq.stepMeta(1)).time_value);
    const range = seq.timeRange();
    try std.testing.expectEqual(@as(f64, 0.0), range.start);
    try std.testing.expectEqual(@as(f64, 0.5), range.end);
}

test "applyActiveScalar copies point fields and averages cell fields onto vertices" {
    const gpa = std.testing.allocator;

    // Two quads sharing the edge (1, 4); vertex 6 is referenced by no cell.
    //   3 - 4 - 5
    //   |   |   |
    //   0 - 1 - 2      6
    var mesh = soa.SoaMesh.empty;
    defer mesh.deinit(gpa);
    for (0..6) |i| {
        try mesh.appendVertex(gpa, .{
            .x = @floatFromInt(i % 3),
            .y = @floatFromInt(i / 3),
            .z = 0.0,
            .scalar = 99.0,
        });
    }
    try mesh.appendVertex(gpa, .{ .x = 5.0, .y = 0.0, .z = 0.0, .scalar = 99.0 });
    try mesh.appendCell(gpa, .quad, &.{ 0, 1, 4, 3 });
    try mesh.appendCell(gpa, .quad, &.{ 1, 2, 5, 4 });

    const point_idx = try mesh.addScalarField(gpa, .point, "temp", &.{ 0, 1, 2, 3, 4, 5, 6 });
    const cell_idx = try mesh.addScalarField(gpa, .cell, "pressure", &.{ 1.0, 3.0 });
    _ = try mesh.addScalarField(gpa, .cell, "temp", &.{ 7.0, 8.0 });

    try std.testing.expectEqual(@as(?usize, point_idx), findScalarField(&mesh, "temp"));
    try std.testing.expectEqual(@as(?usize, point_idx), findScalarField(&mesh, "point:temp"));
    try std.testing.expectEqual(@as(?usize, 2), findScalarField(&mesh, "cell:temp"));
    try std.testing.expectEqual(@as(?usize, cell_idx), findScalarField(&mesh, "pressure"));
    try std.testing.expectEqual(@as(?usize, null), findScalarField(&mesh, "point:pressure"));

    var id_buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("cell:pressure", try formatScalarId(&id_buf, mesh.scalar_fields.get(cell_idx).?));

    // null: untouched.
    try std.testing.expectEqual(@as(?soa.ScalarRange, null), try applyActiveScalar(gpa, &mesh, null));
    try std.testing.expect(!mesh.has_scalar);
    try std.testing.expectEqual(@as(f32, 99.0), mesh.scalars()[0]);

    const cell_range = (try applyActiveScalar(gpa, &mesh, cell_idx)).?;
    try std.testing.expect(mesh.has_scalar);
    try std.testing.expectEqual(@as(f32, 1.0), cell_range.min);
    try std.testing.expectEqual(@as(f32, 3.0), cell_range.max);
    try std.testing.expectEqualSlices(f32, &.{ 1.0, 2.0, 3.0, 1.0, 2.0, 3.0, 1.0 }, mesh.scalars());

    const point_range = (try applyActiveScalar(gpa, &mesh, point_idx)).?;
    try std.testing.expectEqual(@as(f32, 6.0), point_range.max);
    try std.testing.expectEqualSlices(f32, &.{ 0, 1, 2, 3, 4, 5, 6 }, mesh.scalars());

    try std.testing.expectError(error.ScalarFieldOutOfRange, applyActiveScalar(gpa, &mesh, 3));
}

test "pin (refactor step 6): TimeVariableKind.label and parseScalarRef" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    try std.testing.expectEqualStrings("field_time_value", TimeVariableKind.field_time_value.label());
    try std.testing.expectEqualStrings("pvd_timestep", TimeVariableKind.pvd_timestep.label());
    try std.testing.expectEqualStrings("csv_column", TimeVariableKind.csv_column.label());
    try std.testing.expectEqualStrings("sequence_index", TimeVariableKind.sequence_index.label());

    const point_ref = parseScalarRef("point:temp");
    try std.testing.expectEqual(@as(?soa.ScalarDomain, .point), point_ref.domain);
    try std.testing.expectEqualStrings("temp", point_ref.name);

    const cell_ref = parseScalarRef("cell:pressure");
    try std.testing.expectEqual(@as(?soa.ScalarDomain, .cell), cell_ref.domain);
    try std.testing.expectEqualStrings("pressure", cell_ref.name);

    const bare = parseScalarRef("temp");
    try std.testing.expectEqual(@as(?soa.ScalarDomain, null), bare.domain);
    try std.testing.expectEqualStrings("temp", bare.name);

    // Empty name after a prefix is kept as an empty name.
    const empty_cell = parseScalarRef("cell:");
    try std.testing.expectEqual(@as(?soa.ScalarDomain, .cell), empty_cell.domain);
    try std.testing.expectEqualStrings("", empty_cell.name);

    // Prefixes are case-sensitive; only the first prefix is stripped.
    const upper = parseScalarRef("Point:temp");
    try std.testing.expectEqual(@as(?soa.ScalarDomain, null), upper.domain);
    try std.testing.expectEqualStrings("Point:temp", upper.name);
    const nested = parseScalarRef("point:cell:x");
    try std.testing.expectEqual(@as(?soa.ScalarDomain, .point), nested.domain);
    try std.testing.expectEqualStrings("cell:x", nested.name);

    try std.testing.expectEqualStrings("", parseScalarRef("").name);
    try std.testing.expectEqual(@as(?soa.ScalarDomain, null), parseScalarRef("").domain);
}

/// Opens `sub_paths` (relative to `tmp`, at most 4) with `openPaths` and checks
/// `opened_from_directory` and `kind`.
fn expectOpenedFromDirectory(
    io: std.Io,
    tmp: std.testing.TmpDir,
    sub_paths: []const []const u8,
    want_from_dir: bool,
    want_kind: SourceKind,
) !void {
    const gpa = std.testing.allocator;
    var bufs: [4][std.Io.Dir.max_path_bytes]u8 = undefined;
    var paths: [4][]const u8 = undefined;
    for (sub_paths, 0..) |sub, i| paths[i] = try tmpSubPath(io, tmp, sub, &bufs[i]);

    var seq = try DatasetSequence.openPaths(io, gpa, paths[0..sub_paths.len]);
    defer seq.deinit();
    try std.testing.expectEqual(want_from_dir, seq.opened_from_directory);
    try std.testing.expectEqual(want_kind, seq.kind);
}

test "DatasetSequence.opened_from_directory is true for a folder" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    try tmp.dir.createDir(io, "seq", .default_dir);
    try tmp.dir.writeFile(io, .{ .sub_path = "seq/step_1.vtk", .data = sample_vtk_step1 });
    try tmp.dir.writeFile(io, .{ .sub_path = "seq/step_2.csv", .data = sample_csv_step2 });

    // `kind` stays `.file_list`, the same as for several paths.
    try expectOpenedFromDirectory(io, tmp, &.{"seq"}, true, .file_list);

    // `open` takes the same path as `openPaths` with one folder.
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var seq = try DatasetSequence.open(io, gpa, try tmpSubPath(io, tmp, "seq", &buf));
    defer seq.deinit();
    try std.testing.expect(seq.opened_from_directory);
}

test "DatasetSequence.opened_from_directory is false for one file, several files, and a single .gz" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    const gz_bytes = try testGzipStoredAlloc(gpa, sample_vtk_step1);
    defer gpa.free(gz_bytes);
    try tmp.dir.writeFile(io, .{ .sub_path = "step_1.vtk", .data = sample_vtk_step1 });
    try tmp.dir.writeFile(io, .{ .sub_path = "step_2.csv", .data = sample_csv_step2 });
    try tmp.dir.writeFile(io, .{ .sub_path = "flow.vtk.gz", .data = gz_bytes });

    try expectOpenedFromDirectory(io, tmp, &.{"step_1.vtk"}, false, .single_file);
    try expectOpenedFromDirectory(io, tmp, &.{ "step_1.vtk", "step_2.csv" }, false, .file_list);
    try expectOpenedFromDirectory(io, tmp, &.{"flow.vtk.gz"}, false, .single_file);
}

/// A `.pvd` collection of `step_1.vtk` alone, next to it.
const test_pvd_step1 =
    \\<VTKFile type="Collection">
    \\  <Collection>
    \\    <DataSet timestep="0.5" file="step_1.vtk"/>
    \\  </Collection>
    \\</VTKFile>
;

test "DatasetSequence.opened_from_directory is false for zip, tar, tar.gz, and an archive-internal .pvd" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    const zip_bytes = try testBuildZipAlloc(gpa, &.{
        .{ .name = "step_1.vtk", .data = sample_vtk_step1, .method = 0 },
        .{ .name = "step_2.csv", .data = sample_csv_step2, .method = 8 },
    });
    defer gpa.free(zip_bytes);
    const pvd_zip_bytes = try testBuildZipAlloc(gpa, &.{
        .{ .name = "step_1.vtk", .data = sample_vtk_step1, .method = 0 },
        .{ .name = "run.pvd", .data = test_pvd_step1, .method = 0 },
    });
    defer gpa.free(pvd_zip_bytes);
    const tar_bytes = try testBuildTarAlloc(gpa, &.{
        .{ .name = "run/step_1.vtk", .data = sample_vtk_step1 },
        .{ .name = "run/step_2.csv", .data = sample_csv_step2 },
    });
    defer gpa.free(tar_bytes);
    const tgz_bytes = try testGzipStoredAlloc(gpa, tar_bytes);
    defer gpa.free(tgz_bytes);

    try tmp.dir.writeFile(io, .{ .sub_path = "sim.zip", .data = zip_bytes });
    try tmp.dir.writeFile(io, .{ .sub_path = "pvd_sim.zip", .data = pvd_zip_bytes });
    try tmp.dir.writeFile(io, .{ .sub_path = "sim.tar", .data = tar_bytes });
    try tmp.dir.writeFile(io, .{ .sub_path = "sim.tgz", .data = tgz_bytes });

    try expectOpenedFromDirectory(io, tmp, &.{"sim.zip"}, false, .zip_archive);
    try expectOpenedFromDirectory(io, tmp, &.{"pvd_sim.zip"}, false, .zip_archive);
    try expectOpenedFromDirectory(io, tmp, &.{"sim.tar"}, false, .tar_archive);
    try expectOpenedFromDirectory(io, tmp, &.{"sim.tgz"}, false, .tar_archive);
}

test "DatasetSequence.opened_from_directory is false for a .pvd collection on disk" {
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    try tmp.dir.writeFile(io, .{ .sub_path = "step_1.vtk", .data = sample_vtk_step1 });
    try tmp.dir.writeFile(io, .{ .sub_path = "run.pvd", .data = test_pvd_step1 });

    try expectOpenedFromDirectory(io, tmp, &.{"run.pvd"}, false, .pvd_collection);
}

/// A ZIP of `names` / `datas` stored without compression (013 FR-034 tests).
fn test034StoredZipAlloc(gpa: std.mem.Allocator, names: []const []const u8, datas: []const []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var central: std.ArrayList(u8) = .empty;
    defer central.deinit(gpa);
    for (names, datas) |name, data| {
        const offset: u32 = @intCast(out.items.len);
        const crc = std.hash.Crc32.hash(data);
        var lfh: [30]u8 = @splat(0);
        std.mem.writeInt(u32, lfh[0..4], 0x04034b50, .little);
        std.mem.writeInt(u16, lfh[4..6], 20, .little);
        std.mem.writeInt(u32, lfh[14..18], crc, .little);
        std.mem.writeInt(u32, lfh[18..22], @intCast(data.len), .little);
        std.mem.writeInt(u32, lfh[22..26], @intCast(data.len), .little);
        std.mem.writeInt(u16, lfh[26..28], @intCast(name.len), .little);
        try out.appendSlice(gpa, &lfh);
        try out.appendSlice(gpa, name);
        try out.appendSlice(gpa, data);
        var cdh: [46]u8 = @splat(0);
        std.mem.writeInt(u32, cdh[0..4], 0x02014b50, .little);
        std.mem.writeInt(u16, cdh[4..6], 20, .little);
        std.mem.writeInt(u16, cdh[6..8], 20, .little);
        std.mem.writeInt(u32, cdh[16..20], crc, .little);
        std.mem.writeInt(u32, cdh[20..24], @intCast(data.len), .little);
        std.mem.writeInt(u32, cdh[24..28], @intCast(data.len), .little);
        std.mem.writeInt(u16, cdh[28..30], @intCast(name.len), .little);
        std.mem.writeInt(u32, cdh[42..46], offset, .little);
        try central.appendSlice(gpa, &cdh);
        try central.appendSlice(gpa, name);
    }
    const cd_offset: u32 = @intCast(out.items.len);
    try out.appendSlice(gpa, central.items);
    var eocd: [22]u8 = @splat(0);
    std.mem.writeInt(u32, eocd[0..4], 0x06054b50, .little);
    std.mem.writeInt(u16, eocd[8..10], @intCast(names.len), .little);
    std.mem.writeInt(u16, eocd[10..12], @intCast(names.len), .little);
    std.mem.writeInt(u32, eocd[12..16], @intCast(central.items.len), .little);
    std.mem.writeInt(u32, eocd[16..20], cd_offset, .little);
    try out.appendSlice(gpa, &eocd);
    return out.toOwnedSlice(gpa);
}

test "013 FR-034: scanHeadTimeSources finds TimeValue / TIME in the heads of a folder of VTU, a folder of legacy VTK, a ZIP and a PVD; open alone does not" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "vtu", .default_dir);
    try tmp.dir.createDir(io, "vtk", .default_dir);
    try tmp.dir.createDir(io, "pvd", .default_dir);
    var vtus: [2][]u8 = undefined;
    for ([_]f64{ 0.1, 0.2 }, &vtus, 0..) |t, *x, k| {
        x.* = try test013TimeVtuAlloc(gpa, "Float32", t);
        var name_buf: [64]u8 = undefined;
        try tmp.dir.writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&name_buf, "vtu/s_{d}.vtu", .{k + 1}), .data = x.* });
        try tmp.dir.writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&name_buf, "pvd/s_{d}.vtu", .{k + 1}), .data = x.* });
        var vtk_buf: [256]u8 = undefined;
        try tmp.dir.writeFile(io, .{
            .sub_path = try std.fmt.bufPrint(&name_buf, "vtk/s_{d}.vtk", .{k + 1}),
            .data = try std.fmt.bufPrint(&vtk_buf, "# vtk DataFile Version 3.0\nt\nASCII\nDATASET POLYDATA\nFIELD FieldData 1\nTIME 1 1 double\n{d}\nPOINTS 1 float\n0 0 0\n", .{t}),
        });
    }
    defer for (vtus) |x| gpa.free(x);
    try tmp.dir.writeFile(io, .{ .sub_path = "pvd/c.pvd", .data =
        \\<VTKFile type="Collection"><Collection>
        \\<DataSet timestep="10" file="s_1.vtu"/>
        \\<DataSet timestep="20" file="s_2.vtu"/>
        \\</Collection></VTKFile>
    });
    const zip = try test034StoredZipAlloc(gpa, &.{ "s_1.vtu", "s_2.vtu" }, &.{ vtus[0], vtus[1] });
    defer gpa.free(zip);
    try tmp.dir.writeFile(io, .{ .sub_path = "d.zip", .data = zip });

    const Case = struct { sub: []const u8, name: []const u8, float32: bool };
    for ([_]Case{
        .{ .sub = "vtu", .name = "TimeValue", .float32 = true },
        .{ .sub = "vtk", .name = "TIME", .float32 = false },
        .{ .sub = "d.zip", .name = "TimeValue", .float32 = true },
        .{ .sub = "pvd/c.pvd", .name = "TimeValue", .float32 = true },
    }) |case| {
        errdefer std.debug.print("FR-034 {s}\n", .{case.sub});
        var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        var seq = try DatasetSequence.open(io, gpa, try tmpSubPath(io, tmp, case.sub, &path_buf));
        defer seq.deinit();
        try std.testing.expectEqual(@as(?u32, null), seq.findTimeAxis(case.name));
        try std.testing.expect(try seq.scanHeadTimeSources(io));
        const id = seq.findTimeAxis(case.name) orelse return error.TestNoHeadAxis;
        try seq.selectTimeAxis(id);
        const want: f64 = if (case.float32) @as(f32, 0.1) else 0.1;
        try std.testing.expectEqual(want, seq.entries[0].time_value);
        try std.testing.expectEqual(case.float32, seq.entries[0].time_float32);
        // A whole scan afterwards: the same values, the axis once.
        const head_vals = try gpa.dupe(f64, seq.time_sources.items[id].values);
        defer gpa.free(head_vals);
        try seq.scanTimeSources(io);
        var count: usize = 0;
        for (seq.timeAxis().available_sources) |src| {
            if (src.kind == .field_time_value) count += 1;
        }
        try std.testing.expectEqual(@as(usize, 1), count);
        const scanned = seq.time_sources.items[seq.findTimeAxis(case.name).?].values;
        try std.testing.expectEqualSlices(f64, scanned, head_vals);
    }
}

test "013 FR-034: scanHeadTimeSources adds nothing when a step has no time in its head (after the piece, or none)" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "m", .default_dir);
    const with = try test013TimeVtuAlloc(gpa, "Float64", 1.0);
    defer gpa.free(with);
    const without = try test013FieldVtuAlloc(gpa, "Float64", "Other", 2.0);
    defer gpa.free(without);
    try tmp.dir.writeFile(io, .{ .sub_path = "m/s_1.vtu", .data = with });
    try tmp.dir.writeFile(io, .{ .sub_path = "m/s_2.vtu", .data = without });
    var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var seq = try DatasetSequence.open(io, gpa, try tmpSubPath(io, tmp, "m", &path_buf));
    defer seq.deinit();
    const before = seq.timeAxisCount();
    try std.testing.expect(!try seq.scanHeadTimeSources(io));
    try std.testing.expectEqual(before, seq.timeAxisCount());
}

test "015 FR-009: StepInputHandle stays valid after DatasetSequence.deinit across disk, zip, tar, and single gz" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;

    // 1. disk_path
    try tmp.dir.writeFile(io, .{ .sub_path = "disk.vtk", .data = sample_vtk_step1 });
    {
        var seq = try DatasetSequence.open(io, gpa, try tmpSubPath(io, tmp, "disk.vtk", &path_buf));
        var h = try seq.acquireStepInput(gpa, 0);
        defer h.deinit(gpa);
        seq.deinit();
        var m = try h.loadMesh(io, gpa, .{});
        defer m.deinit(gpa);
        try std.testing.expectEqual(@as(usize, 2), m.vertexCount());
    }

    // 2. zip_entry
    {
        const zip_bytes = try testBuildZipAlloc(gpa, &.{
            .{ .name = "s1.vtk", .data = sample_vtk_step1, .method = 8 },
        });
        defer gpa.free(zip_bytes);
        try tmp.dir.writeFile(io, .{ .sub_path = "arc.zip", .data = zip_bytes });
        var seq = try DatasetSequence.open(io, gpa, try tmpSubPath(io, tmp, "arc.zip", &path_buf));
        var h = try seq.acquireStepInput(gpa, 0);
        defer h.deinit(gpa);
        seq.deinit();
        var m = try h.loadMesh(io, gpa, .{});
        defer m.deinit(gpa);
        try std.testing.expectEqual(@as(usize, 2), m.vertexCount());
    }

    // 3. tar_entry
    {
        const tar_bytes = try testBuildTarAlloc(gpa, &.{
            .{ .name = "s1.vtk", .data = sample_vtk_step1 },
        });
        defer gpa.free(tar_bytes);
        try tmp.dir.writeFile(io, .{ .sub_path = "arc.tar", .data = tar_bytes });
        var seq = try DatasetSequence.open(io, gpa, try tmpSubPath(io, tmp, "arc.tar", &path_buf));
        var h = try seq.acquireStepInput(gpa, 0);
        defer h.deinit(gpa);
        seq.deinit();
        var m = try h.loadMesh(io, gpa, .{});
        defer m.deinit(gpa);
        try std.testing.expectEqual(@as(usize, 2), m.vertexCount());
    }

    // 4. owned_gz (single .vtk.gz)
    {
        const gz_bytes = try testGzipStoredAlloc(gpa, sample_vtk_step1);
        defer gpa.free(gz_bytes);
        try tmp.dir.writeFile(io, .{ .sub_path = "one.vtk.gz", .data = gz_bytes });
        var seq = try DatasetSequence.open(io, gpa, try tmpSubPath(io, tmp, "one.vtk.gz", &path_buf));
        var h = try seq.acquireStepInput(gpa, 0);
        defer h.deinit(gpa);
        seq.deinit();
        var m = try h.loadMesh(io, gpa, .{});
        defer m.deinit(gpa);
        try std.testing.expectEqual(@as(usize, 2), m.vertexCount());
    }
}
