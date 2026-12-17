//! Module `sync` (refactor step 7): The Quint-verified job queue.

pub const job_queue = @import("job_queue.zig");

comptime {
    _ = job_queue;
}
