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
/// `probe_fn` runs `-encoders` (`probeFfmpeg` outside tests).
pub fn chooseFfmpeg(
    candidates: []const ffmpeg_locator.Candidate,
    codec: VideoCodec,
    ctx: anytype,
    comptime probe_fn: fn (@TypeOf(ctx), []const u8) ?FfmpegProbe,
) VideoOutcome {
    var any_answered = false;
    var report: ?ffmpeg_locator.Candidate = null;
    for (candidates) |c| {
        const probe = probe_fn(ctx, c.path) orelse {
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
