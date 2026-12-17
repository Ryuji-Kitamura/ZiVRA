//! Module `mcp` (refactor step 7): The MCP stdio JSON-RPC server.

pub const server = @import("server.zig");
pub const tool_options = @import("tool_options.zig");
pub const dataset_summary = @import("dataset_summary.zig");

comptime {
    _ = server;
    _ = tool_options;
    _ = dataset_summary;
}
