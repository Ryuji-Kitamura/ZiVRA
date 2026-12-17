//! Environment variables and the home directory (moved from `src/ui/text_utf8.zig` in refactor step R5b).
const builtin = @import("builtin");
const std = @import("std");

pub fn resolveHomeDir(io: std.Io, gpa: std.mem.Allocator) ?[]u8 {
    return lookupEnvVar(io, gpa, if (builtin.os.tag == .windows) "USERPROFILE" else "HOME");
}

/// Reads one environment variable without `std.process.Init.environ_map`
/// (the overlay is created without it). Uses libc `environ` on POSIX when
/// linked, then `/proc/self/environ`. Returns `null` on Windows; hosts that
/// have the environ map should call `StudioOverlay.setShortcutEnviron`.
pub fn lookupEnvVar(io: std.Io, gpa: std.mem.Allocator, name: []const u8) ?[]u8 {
    if (builtin.link_libc and builtin.os.tag != .windows) {
        const envp = std.c.environ;
        var i: usize = 0;
        while (envp[i]) |entry_ptr| : (i += 1) {
            const entry = std.mem.span(entry_ptr);
            if (envEntryValue(entry, name)) |val| {
                if (val.len > 0) return gpa.dupe(u8, val) catch null;
            }
        }
    }

    const f = std.Io.Dir.openFileAbsolute(io, "/proc/self/environ", .{}) catch return null;
    defer f.close(io);
    var buf: [16384]u8 = undefined;
    var r = f.reader(io, &buf);
    const content = r.interface.allocRemaining(gpa, .limited(256 * 1024)) catch return null;
    defer gpa.free(content);

    var it = std.mem.splitScalar(u8, content, 0);
    while (it.next()) |entry| {
        if (envEntryValue(entry, name)) |val| {
            if (val.len > 0) return gpa.dupe(u8, val) catch null;
        }
    }
    return null;
}

/// Value of `NAME=value` when `entry` defines `name`.
fn envEntryValue(entry: []const u8, name: []const u8) ?[]const u8 {
    if (entry.len <= name.len or entry[name.len] != '=') return null;
    if (!std.mem.eql(u8, entry[0..name.len], name)) return null;
    return entry[name.len + 1 ..];
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------
