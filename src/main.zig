const std = @import("std");
const zvr = @import("zvr");
const builtin = @import("builtin");

pub fn main(init: std.process.Init) !u8 {
    // Windows: no DLL from the working directory (021 FR-007), before any is loaded by name.
    zvr.platform_dll_search.excludeWorkingDirectory();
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

    // `ZVR_FFMPEG` / `PATH` for locating ffmpeg (`EXP-014`).
    zvr.commands.setProcessEnviron(init.environ_map);
    // 026: notes of exports whose process is gone name temporary outputs left
    // by a kill; remove them, then let this process's exports leave notes.
    const inputs = zvr.export_config.configInputsFromEnviron(init.environ_map);
    if (zvr.staged_output.journalDirAlloc(arena, builtin.os.tag, inputs) catch null) |journal_dir| {
        zvr.staged_output.cleanupJournal(io, gpa, journal_dir);
        zvr.staged_output.setJournalDir(journal_dir);
    }
    const code = try zvr.commands.run(io, gpa, args, stdout, stderr);
    return code;
}

test "main version smoke test" {
    try std.testing.expectEqualStrings("0.1.0", zvr.versionString());
}
