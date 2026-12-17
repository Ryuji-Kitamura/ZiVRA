//! Module `io` (refactor step 7): Reading files and archives (mmap, ZIP, tar).

pub const mmap_file = @import("mmap_file.zig");
pub const tar_source = @import("tar_source.zig");
pub const zip_source = @import("zip_source.zig");

comptime {
    _ = mmap_file;
    _ = tar_source;
    _ = zip_source;
}
