//! Read-only memory-mapped file abstraction with safe 0-byte and lifecycle handling.
//!
//! OS-specific mapping is delegated to `platform/mmap.zig` (FR-014).

const std = @import("std");
const platform_mmap = @import("platform").mmap;

/// A read-only memory-mapped view of a regular file on disk.
///
/// The underlying file handle is closed immediately after mapping; the mapping
/// remains valid until `close()` is called on every supported OS.
pub const MappedFile = struct {
    data: []const u8,
    mapped: ?[]align(std.heap.page_size_min) const u8,

    pub const OpenError = error{
        NotRegularFile,
        FileTooBig,
    } || std.Io.File.OpenError || std.Io.File.StatError || platform_mmap.MapError;

    /// Opens `path` relative to the current working directory and maps its
    /// contents read-only into the process address space.
    ///
    /// Empty (0-byte) regular files succeed with `data.len == 0` and
    /// `mapped == null` without calling `mmap` (which would fail with EINVAL).
    pub fn open(io: std.Io, path: []const u8) OpenError!MappedFile {
        const file = try std.Io.Dir.cwd().openFile(io, path, .{});
        defer file.close(io);

        const st = try file.stat(io);
        if (st.kind != .file) return error.NotRegularFile;
        if (st.size == 0) {
            return .{
                .data = &.{},
                .mapped = null,
            };
        }
        if (st.size > std.math.maxInt(usize)) return error.FileTooBig;

        const len: usize = @intCast(st.size);
        const mem = try platform_mmap.mapReadOnly(file, len);
        return .{
            .data = mem,
            .mapped = mem,
        };
    }

    /// Unmaps the memory region if present and resets fields to an empty state.
    /// Safe to call multiple times (idempotent).
    pub fn close(self: *MappedFile) void {
        if (self.mapped) |mem| {
            platform_mmap.unmap(mem);
        }
        self.data = &.{};
        self.mapped = null;
    }
};

test {
    // Pull the platform layer's tests into `zig build test`.
    _ = platform_mmap;
}

fn tmpFilePath(
    io: std.Io,
    tmp: std.testing.TmpDir,
    sub_path: []const u8,
    buf: []u8,
) ![]const u8 {
    const dir_len = try tmp.dir.realPath(io, buf);
    const full = try std.fmt.bufPrint(buf[dir_len..], "{s}{s}", .{
        std.fs.path.sep_str,
        sub_path,
    });
    return buf[0 .. dir_len + full.len];
}

test "MappedFile opens and reads non-empty file" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const payload = "hello vulkan 1.4 memory-mapped world!\nline two\x00binary";
    try tmp.dir.writeFile(io, .{ .sub_path = "sample.bin", .data = payload });

    var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try tmpFilePath(io, tmp, "sample.bin", &path_buf);

    var mf = try MappedFile.open(io, path);
    defer mf.close();

    try std.testing.expect(mf.mapped != null);
    try std.testing.expectEqualStrings(payload, mf.data);
}

test "MappedFile handles 0-byte empty file without calling mmap" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(io, .{ .sub_path = "empty.bin", .data = "" });

    var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try tmpFilePath(io, tmp, "empty.bin", &path_buf);

    var mf = try MappedFile.open(io, path);
    defer mf.close();

    try std.testing.expectEqual(@as(usize, 0), mf.data.len);
    try std.testing.expectEqual(@as(?[]align(std.heap.page_size_min) const u8, null), mf.mapped);
}

test "MappedFile returns FileNotFound for missing file" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try tmpFilePath(io, tmp, "does_not_exist.bin", &path_buf);

    try std.testing.expectError(error.FileNotFound, MappedFile.open(io, path));
}

test "MappedFile rejects directory path with NotRegularFile" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDir(io, "subdir", .default_dir);

    var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try tmpFilePath(io, tmp, "subdir", &path_buf);

    try std.testing.expectError(error.NotRegularFile, MappedFile.open(io, path));
}

test "MappedFile close is idempotent" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(io, .{ .sub_path = "double_close.bin", .data = "abc123" });

    var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try tmpFilePath(io, tmp, "double_close.bin", &path_buf);

    var mf = try MappedFile.open(io, path);
    mf.close();
    try std.testing.expectEqual(@as(usize, 0), mf.data.len);
    try std.testing.expectEqual(@as(?[]align(std.heap.page_size_min) const u8, null), mf.mapped);

    // Second close must be a safe no-op.
    mf.close();
    try std.testing.expectEqual(@as(usize, 0), mf.data.len);
    try std.testing.expectEqual(@as(?[]align(std.heap.page_size_min) const u8, null), mf.mapped);
}
