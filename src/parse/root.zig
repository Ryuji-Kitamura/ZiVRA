//! Module `parse` (refactor step 7): CSV, legacy VTK, VTK XML, and PVD parsers.

pub const csv_parser = @import("csv_parser.zig");
pub const pvd_parser = @import("pvd_parser.zig");
pub const simd_scan = @import("simd_scan.zig");
pub const vtk_legacy = @import("vtk_legacy.zig");
pub const vtu_xml = @import("vtu_xml.zig");

comptime {
    _ = csv_parser;
    _ = pvd_parser;
    _ = simd_scan;
    _ = vtk_legacy;
    _ = vtu_xml;
}
