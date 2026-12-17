//! Pure functions of the file picker (moved from `src/ui/studio_overlay.zig`
//! in refactor step G10).

const std = @import("std");
const design_tokens = @import("base").design_tokens;
const zip_source = @import("io").zip_source;
const paths = @import("platform").paths;
const shell_layout = @import("base").shell_layout;

const Rect = shell_layout.Rect;

/// Picker list order (`FR-006`). Directories always come first.
pub const FilePickerSortOrder = enum {
    /// Newest modification time first; equal times fall back to natural name order.
    modified_desc,
    /// Natural name order (`step_2` before `step_10`).
    name_asc,
};

/// Kind of a picker row, drawn as a badge left of the name (`data-model.md` §3).
/// `pickerBadgeLabel` gives the text (`DIR`, `VTK`, `VTU`, `TAR.GZ`, `ZIP`, `CSV`, ...).
pub const PickerKindBadge = enum { dir, vtk, xml_vtk, archive, csv };

/// One picker row (a folder or an openable file of `current_dir`).
pub const PickerEntry = struct {
    name: []u8,
    is_dir: bool,
    /// Modification time in ns since the epoch, `0` when unknown.
    mtime_ns: i128 = 0,
    /// File size in bytes (`0` for folders and when unknown).
    size_bytes: u64 = 0,
    kind_badge: PickerKindBadge = .vtk,
};

const picker_scroll_thumb_min: f32 = 24.0;
/// Picker order: directories first, then `order` (`modified_desc`: newer
/// first, equal times by natural name; `name_asc`: natural name).
pub fn pickerEntryLessThan(order: FilePickerSortOrder, a: PickerEntry, b: PickerEntry) bool {
    if (a.is_dir != b.is_dir) return a.is_dir;
    switch (order) {
        .modified_desc => {
            if (a.mtime_ns != b.mtime_ns) return a.mtime_ns > b.mtime_ns;
        },
        .name_asc => {},
    }
    return zip_source.naturalLessThan(a.name, b.name);
}

/// Picker row for `name` (owned, moved into the entry) from its `statFile`
/// result (`null` when the stat failed): modification time for every entry,
/// size for files only (`FR-001`).
pub fn buildPickerEntryFromStat(name: []u8, is_dir: bool, st: ?std.Io.File.Stat) PickerEntry {
    var entry: PickerEntry = .{
        .name = name,
        .is_dir = is_dir,
        .kind_badge = pickerKindBadge(name, is_dir),
    };
    if (st) |s| {
        entry.mtime_ns = @as(i128, s.mtime.nanoseconds);
        if (!is_dir) entry.size_bytes = @intCast(s.size);
    }
    return entry;
}

pub fn sortPickerEntries(entries: []PickerEntry, order: FilePickerSortOrder) void {
    std.mem.sort(PickerEntry, entries, order, pickerEntryLessThan);
}

/// Search filter: `query` is an ASCII case-insensitive substring of `name`
/// (an empty query matches everything).
pub fn pickerNameMatches(name: []const u8, query: []const u8) bool {
    if (query.len == 0) return true;
    if (query.len > name.len) return false;
    var i: usize = 0;
    while (i + query.len <= name.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(name[i..][0..query.len], query)) return true;
    }
    return false;
}

/// Badge kind of a picker row from its name (`.gz` datasets use the inner extension).
pub fn pickerKindBadge(name: []const u8, is_dir: bool) PickerKindBadge {
    if (is_dir) return .dir;
    if (paths.isArchiveFileName(name)) return .archive;
    const inner = paths.stripGzExtension(name);
    if (paths.hasExtensionIgnoreCase(inner, ".vtk")) return .vtk;
    if (paths.hasExtensionIgnoreCase(inner, ".csv")) return .csv;
    for (picker_xml_exts) |ext| {
        if (paths.hasExtensionIgnoreCase(inner, ext[0])) return .xml_vtk;
    }
    // Any other `.gz` (inspected by magic bytes when opened).
    return .archive;
}

/// XML VTK extensions and their badge text.
const picker_xml_exts = [_][2][]const u8{
    .{ ".vtu", "VTU" }, .{ ".vtp", "VTP" }, .{ ".vti", "VTI" },
    .{ ".vts", "VTS" }, .{ ".vtr", "VTR" }, .{ ".pvd", "PVD" },
};

/// Badge text: `DIR`, `VTK`, `VTU` (and the other XML VTK kinds), `CSV`,
/// `TAR.GZ`, `TGZ`, `TAR`, `ZIP`, or `GZ`.
pub fn pickerBadgeLabel(name: []const u8, badge: PickerKindBadge) []const u8 {
    return switch (badge) {
        .dir => "DIR",
        .vtk => "VTK",
        .csv => "CSV",
        .xml_vtk => blk: {
            const inner = paths.stripGzExtension(name);
            for (picker_xml_exts) |ext| {
                if (paths.hasExtensionIgnoreCase(inner, ext[0])) break :blk ext[1];
            }
            break :blk "XML";
        },
        .archive => if (paths.hasExtensionIgnoreCase(name, ".zip"))
            "ZIP"
        else if (paths.hasExtensionIgnoreCase(name, ".tar.gz"))
            "TAR.GZ"
        else if (paths.hasExtensionIgnoreCase(name, ".tgz"))
            "TGZ"
        else if (paths.hasExtensionIgnoreCase(name, ".tar"))
            "TAR"
        else
            "GZ",
    };
}

pub fn pickerBadgeColor(t: *const design_tokens.DesignTokens, badge: PickerKindBadge) [4]f32 {
    return switch (badge) {
        .dir => t.icon_folder,
        .vtk, .xml_vtk => t.accent_primary,
        .archive => t.status_warning,
        .csv => t.status_success,
    };
}

/// Human-readable file size (`B` / `KB` / `MB` / `GB`, 1024-based).
pub fn formatPickerSize(buf: []u8, bytes: u64) []const u8 {
    const kib: f64 = 1024.0;
    const v: f64 = @floatFromInt(bytes);
    if (bytes < 1024) return std.fmt.bufPrint(buf, "{d} B", .{bytes}) catch "";
    if (v < kib * kib) return std.fmt.bufPrint(buf, "{d:.1} KB", .{v / kib}) catch "";
    if (v < kib * kib * kib) return std.fmt.bufPrint(buf, "{d:.1} MB", .{v / (kib * kib)}) catch "";
    return std.fmt.bufPrint(buf, "{d:.1} GB", .{v / (kib * kib * kib)}) catch "";
}

// --- File picker: path logic (POSIX `/` and Windows `\`) --------------------

fn isPickerSep(ch: u8) bool {
    return ch == '/' or ch == '\\';
}

/// Length of the root prefix that `pickerParentPath` never goes above:
/// `C:\` / `C:/` (3), `C:` (2), `\\server\share` (UNC), `/` (1), relative (0).
fn pickerRootLen(path: []const u8) usize {
    if (path.len >= 2 and std.ascii.isAlphabetic(path[0]) and path[1] == ':') {
        return if (path.len >= 3 and isPickerSep(path[2])) 3 else 2;
    }
    if (path.len >= 2 and isPickerSep(path[0]) and isPickerSep(path[1])) {
        var i: usize = 2;
        while (i < path.len and !isPickerSep(path[i])) i += 1; // server
        if (i < path.len) i += 1;
        while (i < path.len and !isPickerSep(path[i])) i += 1; // share
        return i;
    }
    if (path.len >= 1 and isPickerSep(path[0])) return 1;
    return 0;
}

/// Parent folder of `path` for ［↑ 上のフォルダ］, accepting `/` and `\`.
/// `C:\Users` -> `C:\`, `C:\` -> `C:\`, `/home` -> `/`, `/` -> `/`,
/// `data` -> `.`. The result is a prefix slice of `path`, or `"."`.
pub fn pickerParentPath(path: []const u8) []const u8 {
    if (path.len == 0) return ".";
    const root = pickerRootLen(path);
    var end = path.len;
    while (end > root and isPickerSep(path[end - 1])) end -= 1;
    if (end <= root) return if (root == 0) "." else path[0..root];

    // Start of the last component.
    var start = end;
    while (start > root and !isPickerSep(path[start - 1])) start -= 1;
    if (start <= root) return if (root == 0) "." else path[0..root];

    // Drop the separator(s) before the last component, keeping the root.
    var cut = start - 1;
    while (cut > root and isPickerSep(path[cut - 1])) cut -= 1;
    return path[0..@max(cut, root)];
}

/// `base` + separator + `name`. The separator is `\` for Windows-looking
/// bases (`C:...`, or `\` without any `/`), otherwise `/`. An empty or `"."`
/// base returns `name`. Caller owns the result.
pub fn pickerJoinPathAlloc(gpa: std.mem.Allocator, base: []const u8, name: []const u8) error{OutOfMemory}![]u8 {
    if (base.len == 0 or std.mem.eql(u8, base, ".")) return gpa.dupe(u8, name);
    if (isPickerSep(base[base.len - 1])) return std.fmt.allocPrint(gpa, "{s}{s}", .{ base, name });
    const has_slash = std.mem.indexOfScalar(u8, base, '/') != null;
    const has_backslash = std.mem.indexOfScalar(u8, base, '\\') != null;
    const is_drive = base.len >= 2 and std.ascii.isAlphabetic(base[0]) and base[1] == ':';
    const sep_ch: u8 = if (!has_slash and (has_backslash or is_drive)) '\\' else '/';
    return std.fmt.allocPrint(gpa, "{s}{c}{s}", .{ base, sep_ch, name });
}

pub fn pickerDirExists(io: std.Io, path: []const u8) bool {
    if (std.fs.path.isAbsolute(path)) return paths.dirExists(io, path);
    var dir = std.Io.Dir.cwd().openDir(io, path, .{}) catch return false;
    dir.close(io);
    return true;
}

// --- File picker: scrollbar -------------------------------------------------

/// Scrollbar thumb for `total` rows of which `visible` fit, first row `offset`.
pub fn pickerScrollThumbRect(track: Rect, total: usize, visible: usize, offset: usize) Rect {
    if (total <= visible or total == 0) return track;
    const ratio = @as(f32, @floatFromInt(visible)) / @as(f32, @floatFromInt(total));
    const thumb_h = @min(track.h, @max(picker_scroll_thumb_min, track.h * ratio));
    const max_scroll = total - visible;
    const frac = @as(f32, @floatFromInt(@min(offset, max_scroll))) / @as(f32, @floatFromInt(max_scroll));
    return .{ .x = track.x, .y = track.y + (track.h - thumb_h) * frac, .w = track.w, .h = thumb_h };
}

/// First row for a thumb whose top edge is at `thumb_top` (inverse of
/// `pickerScrollThumbRect`, clamped to `0..total-visible`).
pub fn pickerOffsetFromThumbY(track: Rect, total: usize, visible: usize, thumb_top: f32) usize {
    if (total <= visible) return 0;
    const thumb = pickerScrollThumbRect(track, total, visible, 0);
    const travel = track.h - thumb.h;
    if (!(travel > 0.0) or !std.math.isFinite(thumb_top)) return 0;
    const frac = std.math.clamp((thumb_top - track.y) / travel, 0.0, 1.0);
    const max_scroll = total - visible;
    return @intFromFloat(@round(frac * @as(f32, @floatFromInt(max_scroll))));
}

pub const picker_label_px: u16 = 12;
