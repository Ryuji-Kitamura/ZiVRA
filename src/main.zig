const std = @import("std");
const p3 = @import("p3");

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);

    var stdout_buf: [8192]u8 = undefined;
    var stdout_fw: std.Io.File.Writer = .init(.stdout(), io, &stdout_buf);
    const stdout = &stdout_fw.interface;

    var stderr_buf: [4096]u8 = undefined;
    var stderr_fw: std.Io.File.Writer = .init(.stderr(), io, &stderr_buf);
    const stderr = &stderr_fw.interface;

    // `P3_FFMPEG` / `PATH` for locating ffmpeg (`EXP-014`).
    p3.commands.setProcessEnviron(init.environ_map);
    const code = try p3.commands.run(io, gpa, args, stdout, stderr);
    return code;
}

test "main version smoke test" {
    try std.testing.expectEqualStrings("0.1.0", p3.versionString());
}
