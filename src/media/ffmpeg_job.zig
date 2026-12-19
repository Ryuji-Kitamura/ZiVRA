//! ffmpeg detection, command lines, and the ffmpeg choice (moved from `src/media/video_exporter.zig`
//! in refactor step G5).

const std = @import("std");
const ffmpeg_locator = @import("export").ffmpeg_locator;
const export_config = @import("export_config");

const EncoderPreset = export_config.EncoderPreset;
const ExportFormat = export_config.ExportFormat;
const FallbackReason = export_config.FallbackReason;
const VideoCodec = export_config.VideoCodec;
const VideoEncoder = export_config.VideoEncoder;
const all_video_encoders = export_config.all_video_encoders;
const codecAllowedIn = export_config.codecAllowedIn;
const default_crf = export_config.default_crf;
const encoderCandidates = export_config.encoderCandidates;

/// Encoders reported by `ffmpeg -encoders`.
pub const FfmpegProbe = struct {
    encoder_mask: u8 = 0,

    pub fn has(self: FfmpegProbe, enc: VideoEncoder) bool {
        return (self.encoder_mask & encoderBit(enc)) != 0;
    }

    /// First available encoder for `codec`, or `null`.
    pub fn pickEncoder(self: FfmpegProbe, codec: VideoCodec) ?VideoEncoder {
        for (encoderCandidates(codec)) |enc| {
            if (self.has(enc)) return enc;
        }
        return null;
    }
};

fn encoderBit(enc: VideoEncoder) u8 {
    return @as(u8, 1) << @as(u3, @intCast(@intFromEnum(enc)));
}

/// Parses `ffmpeg -hide_banner -encoders` output. Encoder lines look like
/// ` V....D libx264   libx264 H.264 / AVC ...`: a capability field starting
/// with `V` (its width differs between ffmpeg versions), then the encoder name.
pub fn parseEncoderList(text: []const u8) FfmpegProbe {
    var probe: FfmpegProbe = .{};
    var lines = std.mem.tokenizeAny(u8, text, "\r\n");
    while (lines.next()) |line| {
        var toks = std.mem.tokenizeAny(u8, line, " \t");
        const flags = toks.next() orelse continue;
        if (flags.len < 2 or flags[0] != 'V') continue;
        const name = toks.next() orelse continue;
        for (all_video_encoders) |enc| {
            if (std.mem.eql(u8, name, enc.ffmpegName())) probe.encoder_mask |= encoderBit(enc);
        }
    }
    return probe;
}

/// Runs `<ffmpeg_path> -hide_banner -encoders`. Returns `null` when ffmpeg
/// cannot be started or exits with an error (treated as "ffmpeg not found").
/// Blocks until ffmpeg exits.
pub fn probeFfmpeg(io: std.Io, gpa: std.mem.Allocator, ffmpeg_path: []const u8) ?FfmpegProbe {
    const run = std.process.run(gpa, io, .{
        .argv = &.{ ffmpeg_path, "-hide_banner", "-encoders" },
        .stdout_limit = .limited(1024 * 1024),
        .stderr_limit = .limited(64 * 1024),
    }) catch return null;
    defer gpa.free(run.stdout);
    defer gpa.free(run.stderr);

    if (!run.term.success()) return null;
    return parseEncoderList(run.stdout);
}

/// Inputs for `buildFfmpegArgv`. Slices are borrowed.
pub const FfmpegJob = struct {
    ffmpeg_path: []const u8 = "ffmpeg",
    width: u32,
    height: u32,
    fps: u32,
    container: ExportFormat,
    encoder: VideoEncoder,
    crf: u8 = default_crf,
    preset: EncoderPreset = .medium,
    output_path: []const u8,
};

/// Speed options per encoder:
/// - libx264 / libx265: `-preset fast|medium|slow`
/// - libvpx-vp9: `-deadline good -cpu-used 4|2|1`
/// - libsvtav1: `-preset 10|8|5`
/// - libaom-av1: `-cpu-used 6|4|2`
pub fn speedArgs(encoder: VideoEncoder, preset: EncoderPreset) []const []const u8 {
    return switch (encoder) {
        .libx264, .libx265 => switch (preset) {
            .fast => &.{ "-preset", "fast" },
            .medium => &.{ "-preset", "medium" },
            .slow => &.{ "-preset", "slow" },
        },
        .libvpx_vp9 => switch (preset) {
            .fast => &.{ "-deadline", "good", "-cpu-used", "4" },
            .medium => &.{ "-deadline", "good", "-cpu-used", "2" },
            .slow => &.{ "-deadline", "good", "-cpu-used", "1" },
        },
        .libsvtav1 => switch (preset) {
            .fast => &.{ "-preset", "10" },
            .medium => &.{ "-preset", "8" },
            .slow => &.{ "-preset", "5" },
        },
        .libaom_av1 => switch (preset) {
            .fast => &.{ "-cpu-used", "6" },
            .medium => &.{ "-cpu-used", "4" },
            .slow => &.{ "-cpu-used", "2" },
        },
    };
}

/// Builds the `ffmpeg` command line that reads raw RGBA frames from stdin.
/// All memory comes from `arena`.
/// - Odd sizes are padded to even ones, because yuv420p needs even dimensions.
/// - libvpx-vp9 / libaom-av1 get `-b:v 0` so `-crf` means constant quality.
/// - H.265 in MP4 is tagged `hvc1` for Apple players.
pub fn buildFfmpegArgv(arena: std.mem.Allocator, job: FfmpegJob) error{ OutOfMemory, UnsupportedCodecForContainer }![]const []const u8 {
    const muxer = job.container.ffmpegMuxer() orelse return error.UnsupportedCodecForContainer;
    if (!codecAllowedIn(job.container, job.encoder.codec())) return error.UnsupportedCodecForContainer;

    var argv: std.ArrayList([]const u8) = .empty;
    try argv.appendSlice(arena, &.{
        job.ffmpeg_path,
        "-hide_banner",
        "-loglevel",
        "error",
        "-y",
        "-f",
        "rawvideo",
        "-pix_fmt",
        "rgba",
        "-s",
        try std.fmt.allocPrint(arena, "{d}x{d}", .{ job.width, job.height }),
        "-r",
        try std.fmt.allocPrint(arena, "{d}", .{job.fps}),
        "-i",
        "-",
    });
    if (job.width % 2 != 0 or job.height % 2 != 0) {
        try argv.appendSlice(arena, &.{ "-vf", "pad=ceil(iw/2)*2:ceil(ih/2)*2" });
    }
    try argv.appendSlice(arena, &.{
        "-c:v",
        job.encoder.ffmpegName(),
        "-crf",
        try std.fmt.allocPrint(arena, "{d}", .{job.crf}),
    });
    try argv.appendSlice(arena, speedArgs(job.encoder, job.preset));
    switch (job.encoder) {
        .libvpx_vp9, .libaom_av1 => try argv.appendSlice(arena, &.{ "-b:v", "0", "-row-mt", "1" }),
        else => {},
    }
    try argv.appendSlice(arena, &.{ "-pix_fmt", "yuv420p" });
    if (job.container == .mp4 and job.encoder.codec() == .h265) {
        try argv.appendSlice(arena, &.{ "-tag:v", "hvc1" });
    }
    try argv.appendSlice(arena, &.{ "-f", muxer, job.output_path });
    return argv.toOwnedSlice(arena);
}

// ---------------------------------------------------------------------------
// Destination folder, full path, and last-used folder (FR-007)
// ---------------------------------------------------------------------------

pub const VideoOutcome = union(enum) {
    encoded: struct { encoder: VideoEncoder, ffmpeg: ffmpeg_locator.Candidate },
    /// `ffmpeg`: the explicit candidate, else the last one that answered
    /// `-encoders` (or the last one tried when none did).
    fallback: struct { reason: FallbackReason, ffmpeg: ?ffmpeg_locator.Candidate },
};

/// Picks the ffmpeg and encoder for `codec` from `candidates` (`EXP-014`).
/// `probe_fn` runs `-encoders` (`probeFfmpeg` outside tests). `windows` is
/// `builtin.os.tag == .windows` outside tests (`mayStart`).
pub fn chooseFfmpeg(
    candidates: []const ffmpeg_locator.Candidate,
    codec: VideoCodec,
    windows: bool,
    ctx: anytype,
    comptime probe_fn: fn (@TypeOf(ctx), []const u8) ?FfmpegProbe,
) VideoOutcome {
    var visited: usize = 0;
    return chooseFfmpegCounted(candidates, codec, windows, ctx, probe_fn, &visited);
}

/// False for a candidate that must not be started: on Windows, a bundled or
/// `PATH` one whose path is not absolute, which the OS would look up in the
/// working directory first (021 FR-002). A name the user chose is started.
pub fn mayStart(c: ffmpeg_locator.Candidate, windows: bool) bool {
    if (!windows or c.source.isExplicit()) return true;
    return std.fs.path.isAbsoluteWindows(c.path);
}

/// `chooseFfmpeg`, also counting in `visited` the candidates looked at (a
/// prefix of `candidates`; one not started by `mayStart` counts as one that
/// did not start).
fn chooseFfmpegCounted(
    candidates: []const ffmpeg_locator.Candidate,
    codec: VideoCodec,
    windows: bool,
    ctx: anytype,
    comptime probe_fn: fn (@TypeOf(ctx), []const u8) ?FfmpegProbe,
    visited: *usize,
) VideoOutcome {
    var any_answered = false;
    var report: ?ffmpeg_locator.Candidate = null;
    for (candidates) |c| {
        visited.* += 1;
        const started = if (mayStart(c, windows)) probe_fn(ctx, c.path) else null;
        const probe = started orelse {
            if (!any_answered) report = c;
            if (c.source.isExplicit()) break;
            continue;
        };
        any_answered = true;
        report = c;
        if (probe.pickEncoder(codec)) |enc| return .{ .encoded = .{ .encoder = enc, .ffmpeg = c } };
        // An explicit choice is used alone, even without the encoder.
        if (c.source.isExplicit()) break;
    }
    return .{ .fallback = .{
        .reason = if (any_answered) .encoder_unavailable else .ffmpeg_not_found,
        .ffmpeg = report,
    } };
}

pub const ProbeCtx = struct { io: std.Io, gpa: std.mem.Allocator };

pub fn probeWithCtx(ctx: ProbeCtx, path: []const u8) ?FfmpegProbe {
    return probeFfmpeg(ctx.io, ctx.gpa, path);
}

/// Result of `checkVideoFfmpeg`.
pub const VideoCheck = struct {
    /// `.none` when an ffmpeg with an encoder for the codec was found,
    /// otherwise `ffmpeg_not_found` or `encoder_unavailable`.
    reason: FallbackReason,
    /// Candidates whose `-encoders` was run, in order (a prefix of the input).
    tried: []const ffmpeg_locator.Candidate,
    /// The ffmpeg and encoder the export will use, when usable.
    chosen: ?struct { encoder: VideoEncoder, ffmpeg: ffmpeg_locator.Candidate } = null,

    pub fn usable(self: VideoCheck) bool {
        return self.reason == .none;
    }
};

/// Checks before rendering whether a video of `codec` can be encoded, with the
/// same choice as the export (`chooseFfmpeg`, `012` FR-001). Also reports
/// which candidates were tried (for the GUI's 「探した場所」).
pub fn checkVideoFfmpeg(
    candidates: []const ffmpeg_locator.Candidate,
    codec: VideoCodec,
    windows: bool,
    ctx: anytype,
    comptime probe_fn: fn (@TypeOf(ctx), []const u8) ?FfmpegProbe,
) VideoCheck {
    var visited: usize = 0;
    const outcome = chooseFfmpegCounted(candidates, codec, windows, ctx, probe_fn, &visited);
    // Candidates are looked at in order, so the tried ones are the first `visited`.
    const tried = candidates[0..@min(visited, candidates.len)];
    return switch (outcome) {
        .encoded => |e| .{ .reason = .none, .tried = tried, .chosen = .{ .encoder = e.encoder, .ffmpeg = e.ffmpeg } },
        .fallback => |fb| .{ .reason = fb.reason, .tried = tried },
    };
}

test "021 FR-002: on Windows a bare bundled / PATH name is never started; an explicit one is" {
    const Probe = struct {
        started: [4][]const u8 = undefined,
        n: usize = 0,
        fn probe(self: *@This(), path: []const u8) ?FfmpegProbe {
            self.started[self.n] = path;
            self.n += 1;
            return parseEncoderList(" V....D libsvtav1  AV1\n");
        }
    };
    const bare = [_]ffmpeg_locator.Candidate{
        .{ .path = "ffmpeg", .source = .bundled },
        .{ .path = "ffmpeg.exe", .source = .path },
    };
    // Windows: neither bare name is started -> not found.
    var w: Probe = .{};
    const win = checkVideoFfmpeg(&bare, .av1, true, &w, Probe.probe);
    try std.testing.expectEqual(@as(usize, 0), w.n);
    try std.testing.expectEqual(FallbackReason.ffmpeg_not_found, win.reason);
    // Off Windows: started as before (021 FR-005).
    var l: Probe = .{};
    const lin = checkVideoFfmpeg(&bare, .av1, false, &l, Probe.probe);
    try std.testing.expectEqual(@as(usize, 1), l.n);
    try std.testing.expect(lin.usable());
    // Windows: an absolute bundled path is started.
    var a: Probe = .{};
    const abs = [_]ffmpeg_locator.Candidate{.{ .path = "C:\\Program Files\\ZiVRA\\ffmpeg.exe", .source = .bundled }};
    try std.testing.expect(checkVideoFfmpeg(&abs, .av1, true, &a, Probe.probe).usable());
    try std.testing.expectEqual(@as(usize, 1), a.n);
    // Windows: a bare name the user chose (`--ffmpeg ffmpeg`, `ZVR_FFMPEG=ffmpeg`) is started.
    for ([_]ffmpeg_locator.FfmpegSource{ .option, .env }) |src| {
        var e: Probe = .{};
        const one = [_]ffmpeg_locator.Candidate{.{ .path = "ffmpeg", .source = src }};
        try std.testing.expect(chooseFfmpeg(&one, .av1, true, &e, Probe.probe) == .encoded);
        try std.testing.expectEqual(@as(usize, 1), e.n);
        try std.testing.expectEqualStrings("ffmpeg", e.started[0]);
    }
}

test "checkVideoFfmpeg reports usable or the reason with the tried candidates (012 T006, FR-001)" {
    const Fake = struct {
        fn probe(_: void, path: []const u8) ?FfmpegProbe {
            if (std.mem.eql(u8, path, "/app/ffmpeg")) return parseEncoderList(" V....D libvpx-vp9  VP9\n");
            if (std.mem.eql(u8, path, "/usr/bin/ffmpeg")) return parseEncoderList(" V....D libx264  H.264\n V....D libsvtav1  AV1\n");
            return null;
        }
    };
    const auto = [_]ffmpeg_locator.Candidate{
        .{ .path = "/app/ffmpeg", .source = .bundled },
        .{ .path = "/usr/bin/ffmpeg", .source = .path },
    };
    // VP9: the first candidate has it; only that one was tried.
    const vp9 = checkVideoFfmpeg(&auto, .vp9, false, {}, Fake.probe);
    try std.testing.expect(vp9.usable());
    try std.testing.expectEqual(@as(usize, 1), vp9.tried.len);
    try std.testing.expectEqualStrings("/app/ffmpeg", vp9.chosen.?.ffmpeg.path);
    try std.testing.expectEqual(VideoEncoder.libvpx_vp9, vp9.chosen.?.encoder);
    // AV1: the second one.
    const av1 = checkVideoFfmpeg(&auto, .av1, false, {}, Fake.probe);
    try std.testing.expect(av1.usable());
    try std.testing.expectEqual(@as(usize, 2), av1.tried.len);
    try std.testing.expectEqual(ffmpeg_locator.FfmpegSource.path, av1.chosen.?.ffmpeg.source);
    // H.265: nobody has it.
    const h265 = checkVideoFfmpeg(&auto, .h265, false, {}, Fake.probe);
    try std.testing.expect(!h265.usable());
    try std.testing.expectEqual(FallbackReason.encoder_unavailable, h265.reason);
    try std.testing.expectEqual(@as(usize, 2), h265.tried.len);
    try std.testing.expect(h265.chosen == null);
    // Nothing starts: ffmpeg_not_found, both tried.
    const gone = [_]ffmpeg_locator.Candidate{
        .{ .path = "/nowhere/a", .source = .bundled },
        .{ .path = "/nowhere/b", .source = .path },
    };
    const g = checkVideoFfmpeg(&gone, .av1, false, {}, Fake.probe);
    try std.testing.expectEqual(FallbackReason.ffmpeg_not_found, g.reason);
    try std.testing.expectEqual(@as(usize, 2), g.tried.len);
    // An explicit choice that does not start: only it is tried.
    const explicit = [_]ffmpeg_locator.Candidate{
        .{ .path = "/nowhere/x", .source = .env },
        .{ .path = "/usr/bin/ffmpeg", .source = .path },
    };
    const ex = checkVideoFfmpeg(&explicit, .av1, false, {}, Fake.probe);
    try std.testing.expectEqual(FallbackReason.ffmpeg_not_found, ex.reason);
    try std.testing.expectEqual(@as(usize, 1), ex.tried.len);
    try std.testing.expectEqualStrings("/nowhere/x", ex.tried[0].path);
    // No candidates: not found, nothing tried.
    const none = checkVideoFfmpeg(&.{}, .av1, false, {}, Fake.probe);
    try std.testing.expectEqual(FallbackReason.ffmpeg_not_found, none.reason);
    try std.testing.expectEqual(@as(usize, 0), none.tried.len);
}
