//! Export settings, output paths, codec choices, and the remembered export
//! folder (moved from `src/export/video_exporter.zig` in refactor step S4).

const std = @import("std");
const ffmpeg_locator = @import("export").ffmpeg_locator;
const builtin = @import("builtin");
const layer_manager = @import("mesh").layer_manager;
const plane_slice = @import("mesh").plane_slice;
const camera = @import("render").camera;
const paths = @import("platform").paths;
const png_writer = @import("export").png_writer;
const jpeg_writer = @import("export").jpeg_writer;
const svg_writer = @import("export").svg_writer;

pub const AnimationMode = enum {
    snapshot,
    timeseries,
    turntable,
    slice_sweep,
};

/// Output file format (data-model.md `ExportFormat`, 11 kinds).
pub const ExportFormat = enum {
    png,
    jpg,
    ppm,
    svg,
    apng,
    gif,
    animated_svg,
    png_sequence,
    mp4,
    webm,
    mkv,

    pub const Kind = enum {
        /// One image (`AnimationMode.snapshot` only).
        still,
        /// Built-in multi-frame output (no external tool).
        animation,
        /// `ffmpeg` container.
        video,
    };

    /// Parses the CLI (`animated-svg`, `png-seq`) and MCP (`animated_svg`,
    /// `png_sequence`) spellings, case-insensitively. `jpeg` is read as `jpg`.
    pub fn parse(text: []const u8) ?ExportFormat {
        const table = [_]struct { []const u8, ExportFormat }{
            .{ "png", .png },
            .{ "jpg", .jpg },
            .{ "jpeg", .jpg },
            .{ "ppm", .ppm },
            .{ "svg", .svg },
            .{ "apng", .apng },
            .{ "gif", .gif },
            .{ "animated-svg", .animated_svg },
            .{ "animated_svg", .animated_svg },
            .{ "png-seq", .png_sequence },
            .{ "png_sequence", .png_sequence },
            .{ "mp4", .mp4 },
            .{ "webm", .webm },
            .{ "mkv", .mkv },
        };
        for (table) |entry| {
            if (std.ascii.eqlIgnoreCase(text, entry[0])) return entry[1];
        }
        return null;
    }

    pub fn kind(self: ExportFormat) Kind {
        return switch (self) {
            .png, .jpg, .ppm, .svg => .still,
            .apng, .gif, .animated_svg, .png_sequence => .animation,
            .mp4, .webm, .mkv => .video,
        };
    }

    /// File extension appended by `buildOutputPathAlloc`. `png_sequence` is a
    /// directory and has none.
    pub fn extension(self: ExportFormat) []const u8 {
        return switch (self) {
            .png => ".png",
            .jpg => ".jpg",
            .ppm => ".ppm",
            .svg, .animated_svg => ".svg",
            .apng => ".apng",
            .gif => ".gif",
            .png_sequence => "",
            .mp4 => ".mp4",
            .webm => ".webm",
            .mkv => ".mkv",
        };
    }

    /// CLI `--format` spelling (`contracts/cli-and-mcp.md`).
    pub fn cliName(self: ExportFormat) []const u8 {
        return switch (self) {
            .animated_svg => "animated-svg",
            .png_sequence => "png-seq",
            else => @tagName(self),
        };
    }

    /// `ffmpeg -f` muxer name for video containers.
    pub fn ffmpegMuxer(self: ExportFormat) ?[]const u8 {
        return switch (self) {
            .mp4 => "mp4",
            .webm => "webm",
            .mkv => "matroska",
            else => null,
        };
    }
};

/// Format actually written (differs from the requested one after a PNG-sequence
/// fallback). Kept as an alias so existing `@tagName(res.actual_format)` output
/// (`png`, `ppm`, `mp4`, `png_sequence`) is unchanged.
pub const ActualFormat = ExportFormat;

/// `ffmpeg` video codec (data-model.md `VideoCodec`).
pub const VideoCodec = enum {
    h264,
    h265,
    vp9,
    av1,

    pub fn parse(text: []const u8) ?VideoCodec {
        if (std.ascii.eqlIgnoreCase(text, "h264")) return .h264;
        if (std.ascii.eqlIgnoreCase(text, "h265")) return .h265;
        if (std.ascii.eqlIgnoreCase(text, "vp9")) return .vp9;
        if (std.ascii.eqlIgnoreCase(text, "av1")) return .av1;
        return null;
    }

    /// Display name for the export modal and completion banner.
    pub fn label(self: VideoCodec) []const u8 {
        return switch (self) {
            .h264 => "H.264",
            .h265 => "H.265",
            .vp9 => "VP9",
            .av1 => "AV1",
        };
    }

    /// Largest CRF the encoder accepts: libx264 / libx265 stop at 51, while
    /// libvpx-vp9 / libsvtav1 / libaom-av1 accept the full `0..63`.
    pub fn maxCrf(self: VideoCodec) u8 {
        return switch (self) {
            .h264, .h265 => 51,
            .vp9, .av1 => 63,
        };
    }
};

/// Encoding speed / efficiency trade-off (data-model.md `EncoderPreset`).
pub const EncoderPreset = enum {
    fast,
    medium,
    slow,

    pub fn parse(text: []const u8) ?EncoderPreset {
        if (std.ascii.eqlIgnoreCase(text, "fast")) return .fast;
        if (std.ascii.eqlIgnoreCase(text, "medium")) return .medium;
        if (std.ascii.eqlIgnoreCase(text, "slow")) return .slow;
        return null;
    }
};

/// Concrete `ffmpeg` encoder used for a `VideoCodec`.
pub const VideoEncoder = enum {
    libx264,
    libx265,
    libvpx_vp9,
    libsvtav1,
    libaom_av1,

    pub fn ffmpegName(self: VideoEncoder) []const u8 {
        return switch (self) {
            .libx264 => "libx264",
            .libx265 => "libx265",
            .libvpx_vp9 => "libvpx-vp9",
            .libsvtav1 => "libsvtav1",
            .libaom_av1 => "libaom-av1",
        };
    }

    pub fn codec(self: VideoEncoder) VideoCodec {
        return switch (self) {
            .libx264 => .h264,
            .libx265 => .h265,
            .libvpx_vp9 => .vp9,
            .libsvtav1, .libaom_av1 => .av1,
        };
    }
};

pub const all_video_encoders = [_]VideoEncoder{ .libx264, .libx265, .libvpx_vp9, .libsvtav1, .libaom_av1 };

/// Encoders tried in order for `codec` (AV1 prefers the faster SVT-AV1).
pub fn encoderCandidates(codec: VideoCodec) []const VideoEncoder {
    return switch (codec) {
        .h264 => &.{.libx264},
        .h265 => &.{.libx265},
        .vp9 => &.{.libvpx_vp9},
        .av1 => &.{ .libsvtav1, .libaom_av1 },
    };
}

/// Default and quick-pick CRF values (high quality / standard / small).
pub const default_crf: u8 = 23;
pub const crf_quality_presets = [3]u8{ 18, 23, 28 };

/// What to do when a video cannot be encoded by `ffmpeg`.
pub const FfmpegFallback = enum {
    /// Write a PNG sequence instead and report it in `ExportResult.fallback_reason`
    /// (same as the pre-003 MP4 behavior).
    png_sequence,
    /// Return `error.FfmpegNotFound` / `FfmpegEncoderUnavailable` / `FfmpegFailed`.
    fail,

    /// Parses the CLI `--ffmpeg-fallback` (`fail`, `png-seq`) or the MCP
    /// `ffmpeg_fallback` (`fail`, `png_sequence`, `png-seq`) spelling,
    /// case-insensitively. Anything else is `null`.
    pub fn parse(text: []const u8, entry: MessageEntry) ?FfmpegFallback {
        if (std.ascii.eqlIgnoreCase(text, "fail")) return .fail;
        if (std.ascii.eqlIgnoreCase(text, "png-seq")) return .png_sequence;
        if (entry == .mcp and std.ascii.eqlIgnoreCase(text, "png_sequence")) return .png_sequence;
        return null;
    }
};

/// Why a video export was written as a PNG sequence.
pub const FallbackReason = enum {
    none,
    /// `ffmpeg` could not be started.
    ffmpeg_not_found,
    /// `ffmpeg` runs but has no encoder for the requested codec.
    encoder_unavailable,
    /// `ffmpeg` started but exited with an error or closed its input early.
    ffmpeg_failed,
};

/// HUD elements written into exported images (FR-008). `--no-colorbar`,
/// `--no-gizmo`, and `--no-info` clear one field each; `--no-hud` clears
/// `ExportConfig.show_hud`, which hides all three.
pub const ExportHudOptions = struct { colorbar: bool = true, gizmo: bool = true, info: bool = true };

/// Stage of an export attempt reported through `ProgressHook` (EXP-017).
pub const ExportStage = enum {
    /// Frames are still being rendered and handed to the writer.
    frames,
    /// The last frame was handed over; the writer is finishing the file.
    finishing,
};

/// One progress report (EXP-017, `data-model.md` 1.1). Within one attempt
/// `frames_done` never decreases, and `stage == .finishing` implies
/// `frames_done == frames_total`.
pub const ExportProgress = struct {
    /// Frames handed to the writer so far, `0..frames_total`.
    frames_done: u32,
    /// Frames in the whole export; `1` for a still image.
    frames_total: u32,
    stage: ExportStage,
};

/// Progress callback (`data-model.md` 1.2). `exportMedia` calls `func` from the
/// thread that called it; `func` must not return errors or call `exportMedia`.
pub const ProgressHook = struct {
    ctx: *anyopaque,
    func: *const fn (ctx: *anyopaque, progress: ExportProgress) void,
};

/// How often `exportMedia` calls `ProgressHook.func` while it waits for the
/// writer thread (`contracts/export-progress.md` 1.2).
pub const progress_poll_interval_ns: u64 = 8_000_000;

pub const ExportConfig = struct {
    width: u32 = 1280,
    height: u32 = 720,
    fps: u32 = 30,
    frame_count: u32 = 60,
    mode: AnimationMode = .snapshot,
    preset: camera.CameraPreset = .isometric,
    yaw_deg: ?f32 = null,
    pitch_deg: ?f32 = null,
    zoom: f32 = 1.0,
    slice_enabled: bool = false,
    slice_axis: plane_slice.Axis = .z,
    slice_pos: f32 = 0.5,
    step: u32 = 0,
    /// Master HUD switch; `false` hides every element regardless of `hud`.
    show_hud: bool = true,
    /// Per-element HUD switches, applied while `show_hud` is `true` (see `effectiveHud`).
    hud: ExportHudOptions = .{},
    /// Output format; `null` infers it from `output_path` (see `inferFormat`).
    format: ?ExportFormat = null,
    /// PNG / APNG / PNG-sequence compression.
    png_compression: png_writer.PngCompressionLevel = .default,
    /// JPG quality `1..100` (checked by `validateConfig` for JPG output).
    jpeg_quality: u8 = jpeg_writer.default_quality,
    svg_mode: svg_writer.SvgMode = .auto,
    /// Vector primitive limit before SVG switches to an embedded raster.
    /// `null` = 25,000 for one image, 100,000 in total for Animated SVG.
    svg_max_vector_primitives: ?u32 = null,
    /// `null` = AV1, or VP9 for WebM (`EXP-002`, 007).
    video_codec: ?VideoCodec = null,
    /// `0..63`; libx264 / libx265 accept only `0..51`.
    crf: u8 = default_crf,
    encoder_preset: EncoderPreset = .medium,
    /// APNG / GIF / Animated SVG loop count, `0` = forever.
    loop_count: u16 = 0,
    ffmpeg_fallback: FfmpegFallback = .png_sequence,
    /// Where to look for `ffmpeg`, in order (`ffmpeg_locator.resolve`, `EXP-014`).
    /// A single explicit candidate (`--ffmpeg` / `ZVR_FFMPEG`) is used alone;
    /// otherwise the first candidate with the needed encoder is used. May be
    /// empty on Windows (021 FR-003): video is then "ffmpeg not found".
    ffmpeg_candidates: []const ffmpeg_locator.Candidate = &ffmpeg_locator.default_candidates,
    /// `ffmpeg_locator.Resolved.path_missing`: `ffmpeg.exe` was looked for on
    /// `PATH` and not found; named in the failure text (021 FR-004).
    ffmpeg_path_missing: bool = false,
    /// Scalar field to color by, as a `name` / `point:name` / `cell:name` spec
    /// (`dataset_sequence.findScalarField`), resolved again for every step.
    /// Takes precedence over `active_scalar_idx`.
    active_scalar_spec: ?[]const u8 = null,
    /// Scalar field index into each step's `scalar_fields` (FR-012). `null` with no
    /// spec keeps the parser's default `Vertex.scalar`. A step without the field
    /// keeps its default coloring.
    active_scalar_idx: ?usize = null,
    /// Time axis id passed to `DatasetSequence.selectTimeAxis` before rendering
    /// (FR-013; HUD time labels). `null` keeps the sequence's active axis.
    time_axis_id: ?u32 = null,
    /// Multi-layer source (FR-011). `null` exports the single `seq` given to
    /// `exportMedia` into GPU slot 0. When set, `exportMedia` ignores its `seq`
    /// argument and renders every visible layer `i` into slot `i` at the clamped
    /// local step `localStep(i, global_step)` (`layer_sync.qnt`
    /// `atomicMultiLayerSyncInv`). `step`, the timeseries frame mapping, and the HUD
    /// step use `globalTotalSteps()`. `time_axis_id`, `active_scalar_spec`, and
    /// `active_scalar_idx` apply to layer 0; other layers use their own
    /// `Layer.active_scalar_idx`. The manager's `global_step` is restored and every
    /// upload record is dropped on return, so the caller must re-upload all slots.
    layers: ?*layer_manager.LayerManager = null,
    /// Optional out-param (`FR-015`): when the step of an extra layer (index
    /// `i >= 1` in `layers`) fails to load, `i` is stored here before the error is
    /// returned, so the caller can name the layer. `null` reports nothing.
    failed_layer_index: ?*?usize = null,
    /// Progress callback for the GUI (EXP-017). `null` (CLI, MCP, tests) keeps
    /// the synchronous path with no writer thread (FR-005).
    progress: ?ProgressHook = null,
    /// Write a PNG sequence straight into the folder `output_path` (`-o <dir>/`,
    /// FR-014). `false` uses `resolveSequenceDirAlloc` (`<name>_frames`).
    sequence_in_place: bool = false,
    /// Where a failed write is recorded (`data-model.md` 3.2). Owned by the
    /// caller; with a writer thread, read it only after `exportMedia` returned.
    failure: ?*WriteFailure = null,
};

/// The write that failed (`data-model.md` 3.2): set by `recordWriteFailure`,
/// turned into a sentence by `formatWriteFailure`.
pub const WriteFailure = struct {
    path_buf: [std.fs.max_path_bytes]u8 = undefined,
    path_len: usize = 0,
    /// A write (folder, file, or ffmpeg output) failed and `path_buf` names it.
    recorded: bool = false,
    /// `@errorName` of the recorded error.
    err_name: []const u8 = "",

    pub fn path(self: *const WriteFailure) []const u8 {
        return self.path_buf[0..self.path_len];
    }
};

/// Records a failed write of `path` with `err` in `failure` (`null` records
/// nothing). A path longer than `path_buf` is cut.
pub fn recordWriteFailure(failure: ?*WriteFailure, path: []const u8, err: anyerror) void {
    const f = failure orelse return;
    const len = @min(path.len, f.path_buf.len);
    @memcpy(f.path_buf[0..len], path[0..len]);
    f.path_len = len;
    f.recorded = true;
    f.err_name = @errorName(err);
}

/// Records `err` for `path` (`recordWriteFailure`) and returns it, for
/// `catch |err| return recordedWriteError(...)` at each write.
pub fn recordedWriteError(failure: ?*WriteFailure, path: []const u8, err: anytype) @TypeOf(err) {
    recordWriteFailure(failure, path, err);
    return err;
}

/// Error names of each FR-009 cause (`research.md` 7). `PathAlreadyExists`
/// comes from `createDirPath` meeting a file of the same name.
const write_failure_causes = [_]struct { prefix: []const u8, names: []const []const u8 }{
    .{ .prefix = "保存先に書き込む権限がありません", .names = &.{ "AccessDenied", "PermissionDenied", "ReadOnlyFileSystem" } },
    .{ .prefix = "ディスクの空きが足りません", .names = &.{ "NoSpaceLeft", "DiskQuota" } },
    .{ .prefix = "保存先のフォルダがありません", .names = &.{ "FileNotFound", "NotDir", "NoDevice", "NetworkNotFound", "PathAlreadyExists" } },
};

/// Size of a `buf` that always holds the `formatWriteFailure` sentence: the
/// path is cut to `std.fs.max_path_bytes` and the rest is at most 74 bytes.
pub const write_failure_buf_len = std.fs.max_path_bytes + 256;
/// Size of the `buf` the callers give `formatUnknownExtension`.
pub const unknown_extension_buf_len = std.fs.max_path_bytes + 512;
/// Size of a `buf` that always holds the `formatSvgOverLimit` sentence.
pub const svg_over_limit_buf_len = 512;

/// The FR-009 sentence for `err` (`contracts/cli-and-mcp.md` 3.1), or `null`
/// when `failure` holds no record of `err`, the error has no sentence, or
/// `buf` is too small (`write_failure_buf_len` never is).
pub fn formatWriteFailure(buf: []u8, err: anyerror, failure: *const WriteFailure) ?[]const u8 {
    return formatWriteFailureMarks(buf, err, failure, .keep);
}

/// `formatWriteFailure` for CLI and MCP: the GUI's break and join marks
/// (U+200B, U+2060) are dropped from the fixed parts, and the path is kept as
/// it is (023 FR-015).
pub fn formatWriteFailureText(buf: []u8, err: anyerror, failure: *const WriteFailure) ?[]const u8 {
    return formatWriteFailureMarks(buf, err, failure, .drop);
}

fn formatWriteFailureMarks(buf: []u8, err: anyerror, failure: *const WriteFailure, marks: enum { keep, drop }) ?[]const u8 {
    if (!failure.recorded) return null;
    const name = @errorName(err);
    if (!std.mem.eql(u8, name, failure.err_name)) return null;
    for (write_failure_causes) |cause| {
        for (cause.names) |n| {
            if (!std.mem.eql(u8, n, name)) continue;
            var prefix_buf: [128]u8 = undefined;
            const prefix = switch (marks) {
                .keep => cause.prefix,
                .drop => withoutMarks(&prefix_buf, cause.prefix),
            };
            return std.fmt.bufPrint(buf, "{s}: {s}（{s}）", .{ prefix, failure.path(), name }) catch null;
        }
    }
    return null;
}

/// `s` without U+200B and U+2060, written to `buf` (truncated to `buf.len`).
/// The same as `ui.phrase_break.stripMarks`, which this module cannot import.
fn withoutMarks(buf: []u8, s: []const u8) []const u8 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        const zwsp = "\u{200B}";
        const wj = "\u{2060}";
        if (std.mem.startsWith(u8, s[i..], zwsp) or std.mem.startsWith(u8, s[i..], wj)) {
            i += 3;
            continue;
        }
        if (n == buf.len) break;
        buf[n] = s[i];
        n += 1;
        i += 1;
    }
    return buf[0..n];
}

test "023 FR-015: formatWriteFailureText keeps the marks of the path and drops those of the fixed parts" {
    var f: WriteFailure = .{};
    recordWriteFailure(&f, "/data/a\u{200B}b\u{2060}c", error.NoSpaceLeft);
    var buf: [write_failure_buf_len]u8 = undefined;
    try std.testing.expectEqualStrings("ディスクの空きが足りません: /data/a\u{200B}b\u{2060}c（NoSpaceLeft）", formatWriteFailureText(&buf, error.NoSpaceLeft, &f).?);
    try std.testing.expectEqual(@as(?[]const u8, null), formatWriteFailureText(&buf, error.AccessDenied, &f));
    var plain: [64]u8 = undefined;
    try std.testing.expectEqualStrings("切り替えの前", withoutMarks(&plain, "切り\u{2060}替えの\u{200B}前"));
}

/// Entry whose option name `formatUnknownExtension` uses (`--format` / `format`).
pub const MessageEntry = enum { cli, mcp };

/// The FR-013 sentence for an output path whose extension names no format
/// (`contracts/cli-and-mcp.md` 3.2).
/// A path without an extension also gets the folder hint. When the sentence
/// does not fit `buf`, the head of the path becomes `…` and its end (the file
/// name and extension) is kept, so the sentence keeps its form and fits. A
/// `buf` of `unknown_extension_buf_len` always gets a sentence; only a `buf`
/// too small for the fixed parts gives "".
pub fn formatUnknownExtension(buf: []u8, path: []const u8, entry: MessageEntry) []const u8 {
    const option = switch (entry) {
        .cli => "--format",
        .mcp => "format",
    };
    const hint = if (pathExtension(path, native_path_type).len == 0) "フォルダに書くときは、出力の末尾に / を付けてください。" else "";
    const head = "出力の拡張子から形式を決められません: ";
    const ellipsis = "…";
    const args = .{ option, hint };
    const tail_fmt = "（UnknownOutputExtension）。{s} で形式を指定してください。{s}";
    if (std.fmt.bufPrint(buf, head ++ "{s}" ++ tail_fmt, .{path} ++ args)) |full| return full else |_| {}
    const fixed_len = head.len + ellipsis.len + std.fmt.count(tail_fmt, args);
    if (buf.len <= fixed_len) return "";
    // Keep the end of the path, starting on a UTF-8 character boundary.
    var start = path.len - @min(path.len, buf.len - fixed_len);
    while (start < path.len and path[start] & 0xC0 == 0x80) start += 1;
    return std.fmt.bufPrint(buf, head ++ ellipsis ++ "{s}" ++ tail_fmt, .{path[start..]} ++ args) catch "";
}

/// Whether the shared timeline has steps to play: 2 or more (`data-model.md`
/// 1.4 and 4.2; the GUI "時系列" choice is disabled otherwise).
pub fn hasTimeline(total_steps: u32) bool {
    return total_steps >= 2;
}

/// Mode of a moving export when none was chosen: `timeseries` with 2 or more
/// steps, else `turntable` (`data-model.md` 4.2; GUI and CLI / MCP alike).
pub fn defaultMovingMode(total_steps: u32) AnimationMode {
    return if (hasTimeline(total_steps)) .timeseries else .turntable;
}

/// Format, mode, and PNG-sequence placement for a CLI / MCP export
/// (`data-model.md` 4.1).
pub const OutputPlan = struct {
    format: ExportFormat,
    mode: AnimationMode,
    sequence_in_place: bool,

    /// Puts the decided format, mode, and placement in `cfg`.
    pub fn applyTo(self: OutputPlan, cfg: *ExportConfig) void {
        cfg.format = self.format;
        cfg.mode = self.mode;
        cfg.sequence_in_place = self.sequence_in_place;
    }
};

/// Decides `OutputPlan` from `--format` / `--mode` (`null` when omitted) and
/// `output_path` (`contracts/cli-and-mcp.md` 1). `path_is_dir`: `output_path`
/// is an existing folder. `path_type`: `.windows` also ends a folder with `\`.
pub fn resolveOutputPlan(
    format: ?ExportFormat,
    mode: ?AnimationMode,
    output_path: []const u8,
    path_is_dir: bool,
    path_type: std.fs.path.PathType,
    total_steps: u32,
) ExportError!OutputPlan {
    if (output_path.len == 0) return error.InvalidOutputPath;
    const kind = classifyOutputPath(output_path, path_is_dir, path_type);
    const moving_default = defaultMovingMode(total_steps);
    if (format) |f| {
        // 1.3: the extension is not looked at; only `png-seq` writes into a folder.
        switch (f.kind()) {
            .still => {
                const m = mode orelse .snapshot;
                if (m == .snapshot) return .{ .format = f, .mode = .snapshot, .sequence_in_place = false };
                if (f == .svg) return .{ .format = .animated_svg, .mode = m, .sequence_in_place = false };
                return error.FormatModeMismatch;
            },
            .animation, .video => return .{
                .format = f,
                .mode = try movingModeFor(mode, moving_default),
                .sequence_in_place = f == .png_sequence and kind == .folder,
            },
        }
    }
    // 1.2: from the path.
    switch (kind) {
        .unknown => return error.UnknownOutputExtension,
        .folder => return .{ .format = .png_sequence, .mode = try movingModeFor(mode, moving_default), .sequence_in_place = true },
        .still => |f| {
            const m = mode orelse .snapshot;
            if (m == .snapshot) return .{ .format = f, .mode = .snapshot, .sequence_in_place = false };
            // As before 009: Animated SVG, or `<name>_frames` for raster extensions.
            return .{ .format = if (f == .svg) .animated_svg else .png_sequence, .mode = m, .sequence_in_place = false };
        },
        .moving => |f| return .{ .format = f, .mode = try movingModeFor(mode, moving_default), .sequence_in_place = false },
    }
}

/// Mode of a moving format: `mode`, or `moving_default` when omitted;
/// `snapshot` is `error.FormatModeMismatch` (`contracts/cli-and-mcp.md` 1.2, 1.3).
fn movingModeFor(mode: ?AnimationMode, moving_default: AnimationMode) ExportError!AnimationMode {
    const m = mode orelse moving_default;
    if (m == .snapshot) return error.FormatModeMismatch;
    return m;
}

/// Separator rule of the running OS, for paths given without a `path_type`
/// and for the CLI / MCP calls of `resolveOutputPlan`.
pub const native_path_type: std.fs.path.PathType = if (builtin.os.tag == .windows) .windows else .posix;

/// Whether `path` names an existing folder (`path_is_dir` of `resolveOutputPlan`).
pub fn isExistingDir(io: std.Io, path: []const u8) bool {
    var dir = std.Io.Dir.cwd().openDir(io, path, .{}) catch return false;
    dir.close(io);
    return true;
}

/// Whether `c` separates path components under `path_type`. `.uefi` is not a
/// zvr target and uses the POSIX rule (`data-model.md` 4.1).
fn isPathSep(path_type: std.fs.path.PathType, c: u8) bool {
    return switch (path_type) {
        .windows => std.fs.path.PathType.isSep(.windows, u8, c),
        else => std.fs.path.PathType.isSep(.posix, u8, c),
    };
}

/// Extension of the last component of `path` under `path_type`, with the dot;
/// "" when it has none (a leading dot alone is none, as in `std.fs.path.extension`).
fn pathExtension(path: []const u8, path_type: std.fs.path.PathType) []const u8 {
    var start: usize = 0;
    for (path, 0..) |c, i| {
        if (isPathSep(path_type, c)) start = i + 1;
    }
    const base = path[start..];
    const dot = std.mem.lastIndexOfScalar(u8, base, '.') orelse return "";
    if (dot == 0) return "";
    return base[dot..];
}

/// What an output path names (`contracts/cli-and-mcp.md` 1.1).
const OutputPathKind = union(enum) {
    /// An existing folder or a path ending with a separator.
    folder,
    still: ExportFormat,
    moving: ExportFormat,
    unknown,
};

fn classifyOutputPath(path: []const u8, path_is_dir: bool, path_type: std.fs.path.PathType) OutputPathKind {
    if (path_is_dir or (path.len > 0 and isPathSep(path_type, path[path.len - 1]))) return .folder;
    const ext = pathExtension(path, path_type);
    const table = [_]struct { []const u8, OutputPathKind }{
        .{ ".png", .{ .still = .png } },
        .{ ".jpg", .{ .still = .jpg } },
        .{ ".jpeg", .{ .still = .jpg } },
        .{ ".ppm", .{ .still = .ppm } },
        .{ ".svg", .{ .still = .svg } },
        .{ ".apng", .{ .moving = .apng } },
        .{ ".gif", .{ .moving = .gif } },
        .{ ".mp4", .{ .moving = .mp4 } },
        .{ ".webm", .{ .moving = .webm } },
        .{ ".mkv", .{ .moving = .mkv } },
    };
    for (table) |entry| {
        if (std.ascii.eqlIgnoreCase(ext, entry[0])) return entry[1];
    }
    return .unknown;
}

/// Stores `index` in `cfg.failed_layer_index` when it is an extra layer (`FR-015`).
pub fn noteLayerLoadFailure(cfg: ExportConfig, index: usize) void {
    if (index == 0) return;
    if (cfg.failed_layer_index) |out| out.* = index;
}

/// HUD elements actually drawn: each `cfg.hud` field and `cfg.show_hud`.
pub fn effectiveHud(cfg: ExportConfig) ExportHudOptions {
    return .{
        .colorbar = cfg.show_hud and cfg.hud.colorbar,
        .gizmo = cfg.show_hud and cfg.hud.gizmo,
        .info = cfg.show_hud and cfg.hud.info,
    };
}

/// The SVG part of `hud` (SVG output has no orientation gizmo).
pub fn svgHudVisibility(hud: ExportHudOptions) svg_writer.HudVisibility {
    return .{ .colorbar = hud.colorbar, .info = hud.info };
}

/// Raster frames get the overlay HUD when any element is visible.
/// `StudioOverlay.buildExportHudVertices` then draws only the elements enabled
/// in the `ExportHudOptions` it receives (caption, orientation gizmo, scalar card).
pub fn rasterHudVisible(hud: ExportHudOptions) bool {
    return hud.colorbar or hud.gizmo or hud.info;
}

pub const ExportResult = struct {
    /// Path as written: `output_path` as given, or the `*_frames` directory
    /// for PNG sequences.
    output_path: []const u8,
    actual_format: ActualFormat,
    frames_written: u32,
    elapsed_ms: f64,
    /// Absolute form of `output_path`, for the GUI banner / toast, CLI, and MCP
    /// `saved_full_path`. Owned.
    saved_full_path: []const u8 = "",
    /// Size of the written file, or the sum of all frames for PNG sequences.
    bytes_written: u64 = 0,
    /// Format resolved from the config before any fallback.
    requested_format: ExportFormat = .png,
    /// Codec and encoder of an `ffmpeg` video (`null` otherwise).
    codec: ?VideoCodec = null,
    encoder: ?VideoEncoder = null,
    fallback_reason: FallbackReason = .none,
    /// The ffmpeg used for a video, or the one tried before a fallback
    /// (`EXP-015`). `null` for non-video output. `path` is owned.
    ffmpeg: ?ffmpeg_locator.Candidate = null,
    /// SVG kind actually written (`null` for non-SVG output).
    svg_used_mode: ?svg_writer.UsedMode = null,
    /// Set when `svg_mode == .vector` wrote more primitives than the limit (FR-011).
    svg_over_limit: ?SvgOverLimit = null,

    pub fn deinit(self: *ExportResult, gpa: std.mem.Allocator) void {
        if (self.ffmpeg) |f| gpa.free(f.path);
        self.ffmpeg = null;
        gpa.free(self.output_path);
        if (self.saved_full_path.len > 0) gpa.free(self.saved_full_path);
        self.saved_full_path = "";
    }
};

/// Vector primitives written against the limit they exceeded (`data-model.md` 3.3).
pub const SvgOverLimit = struct {
    /// Primitives written; the sum over all frames for Animated SVG.
    count: usize,
    /// Limit compared with.
    limit: u32,
};

/// The FR-011 warning for `info` (`contracts/cli-and-mcp.md` 4).
/// `svg_over_limit_buf_len` bytes always hold the sentence; a smaller `buf`
/// that cannot gives "".
pub fn formatSvgOverLimit(buf: []u8, info: SvgOverLimit) []const u8 {
    var count_buf: [32]u8 = undefined;
    var limit_buf: [32]u8 = undefined;
    return std.fmt.bufPrint(
        buf,
        "ベクターの要素数（{s}）が上限（{s}）を超えています。ファイルが大きくなり、開くのに時間がかかることがあります。小さくするには SVG のモードに auto か hybrid を選んでください。",
        .{ groupThousands(&count_buf, info.count), groupThousands(&limit_buf, info.limit) },
    ) catch "";
}

/// `n` in decimal with a `,` every 3 digits (`123,456`).
fn groupThousands(buf: *[32]u8, n: u64) []const u8 {
    var digits_buf: [20]u8 = undefined;
    const digits = std.fmt.bufPrint(&digits_buf, "{d}", .{n}) catch unreachable;
    var len: usize = 0;
    for (digits, 0..) |d, i| {
        if (i > 0 and (digits.len - i) % 3 == 0) {
            buf[len] = ',';
            len += 1;
        }
        buf[len] = d;
        len += 1;
    }
    return buf[0..len];
}

pub const ExportError = error{
    InvalidExportConfig,
    EmptyDataset,
    InvalidOutputPath,
    /// `jpeg_quality` outside `1..100`.
    InvalidJpegQuality,
    /// `crf` above the codec's maximum (`VideoCodec.maxCrf`).
    InvalidCrf,
    /// e.g. WebM with H.264 / H.265, or a codec on a non-video format.
    UnsupportedCodecForContainer,
    /// A still format with an animation mode, or an animated format with `snapshot`.
    FormatModeMismatch,
    /// No `--format` / `format` and the output path has no known extension (FR-013).
    UnknownOutputExtension,
    FfmpegNotFound,
    FfmpegEncoderUnavailable,
    FfmpegFailed,
};

/// Path of frame `frame_idx` of a PNG sequence of `total_frames` frames:
/// `<dir>/frame_<number>.png`. The only place that builds these names (FR-012).
/// `error.NameTooLong` when the path does not fit in `buf`.
pub fn sequenceFramePath(buf: []u8, dir: []const u8, total_frames: u32, frame_idx: u32) error{NameTooLong}![]const u8 {
    // max(4, decimal digits of `total_frames`), so names sort in frame order (FR-010).
    const width: usize = @max(4, @as(usize, std.math.log10_int(@max(total_frames, 1))) + 1);
    // `NoSpaceLeft` would read as a full disk (EXP-020), so it is not passed on.
    return std.fmt.bufPrint(buf, "{[dir]s}/frame_{[idx]d:0>[width]}.png", .{
        .dir = dir,
        .idx = frame_idx,
        .width = width,
    }) catch error.NameTooLong;
}

/// Frame count of an export: `explicit` when given, otherwise one frame per
/// step for `timeseries` and the `ExportConfig.frame_count` default for other
/// modes (FR-002..FR-004).
pub fn resolveFrameCount(explicit: ?u32, mode: AnimationMode, total_steps: u32) u32 {
    if (explicit) |n| return n;
    return switch (mode) {
        .timeseries => @max(1, total_steps),
        .snapshot, .turntable, .slice_sweep => (ExportConfig{}).frame_count,
    };
}

/// Validates export dimensions, FPS, frame count, and dataset bounds.
pub fn validateConfig(cfg: ExportConfig, output_path: []const u8, step_count: u32) ExportError!void {
    if (output_path.len == 0) return error.InvalidOutputPath;
    if (step_count == 0) return error.EmptyDataset;
    if (cfg.width < 64 or cfg.width > 7680) return error.InvalidExportConfig;
    if (cfg.height < 64 or cfg.height > 4320) return error.InvalidExportConfig;
    if (cfg.fps < 1 or cfg.fps > 120) return error.InvalidExportConfig;
    if (cfg.frame_count < 1) return error.InvalidExportConfig;
    if (!std.math.isFinite(cfg.slice_pos) or cfg.slice_pos < 0.0 or cfg.slice_pos > 1.0) {
        return error.InvalidExportConfig;
    }
    if (!std.math.isFinite(cfg.zoom) or cfg.zoom <= 0.0) {
        return error.InvalidExportConfig;
    }
    for (cfg.ffmpeg_candidates) |c| if (c.path.len == 0) return error.InvalidExportConfig;
    if (cfg.svg_max_vector_primitives) |limit| {
        if (limit == 0) return error.InvalidExportConfig;
    }

    const fmt = try resolveFormat(cfg, output_path);
    switch (fmt) {
        .jpg => try validateJpegQuality(cfg.jpeg_quality),
        .mp4, .webm, .mkv => {
            const codec = try resolveVideoCodec(fmt, cfg.video_codec);
            try validateCrf(codec, cfg.crf);
        },
        else => {},
    }
}

/// Resolves the output format from `cfg.format`, or from the extension of
/// `output_path` when it is `null`.
/// - An explicit `svg` with an animation mode becomes `animated_svg`.
/// - Other still formats with an animation mode, and animated / video formats
///   with `snapshot`, are `error.FormatModeMismatch`.
pub fn resolveFormat(cfg: ExportConfig, output_path: []const u8) ExportError!ExportFormat {
    const animated = cfg.mode != .snapshot;
    if (cfg.format) |f| {
        return switch (f.kind()) {
            .still => if (!animated) f else if (f == .svg) .animated_svg else error.FormatModeMismatch,
            .animation, .video => if (animated) f else error.FormatModeMismatch,
        };
    }
    return inferFormat(output_path, animated);
}

/// Infers the format from the extension with the rules of `resolveOutputPlan`
/// (`contracts/cli-and-mcp.md` 1.2) and a moving or `snapshot` mode: a path
/// ending with a separator is a PNG sequence, still extensions with an
/// animation stay a PNG sequence (`.svg`: Animated SVG), and an unknown
/// extension or none is `error.UnknownOutputExtension` (FR-013).
pub fn inferFormat(output_path: []const u8, animated: bool) ExportError!ExportFormat {
    const plan = try resolveOutputPlan(null, if (animated) .turntable else .snapshot, output_path, false, native_path_type, 1);
    return plan.format;
}

pub fn validateJpegQuality(quality: u8) ExportError!void {
    if (quality < 1 or quality > 100) return error.InvalidJpegQuality;
}

pub fn validateCrf(codec: VideoCodec, crf: u8) ExportError!void {
    if (crf > codec.maxCrf()) return error.InvalidCrf;
}

/// Codec used when none is requested: VP9 for WebM, AV1 for MP4 / MKV
/// (`EXP-002`, 007: the bundled ffmpeg has no H.264 / H.265).
/// Meant for video containers only: other formats also get AV1, and the
/// callers (`resolveVideoCodec`, `ExportSettings.setFormat`) check for a video
/// first.
pub fn defaultCodecFor(container: ExportFormat) VideoCodec {
    return if (container == .webm) .vp9 else .av1;
}

/// True for the codecs that are not in the bundled ffmpeg (`EXP-016`).
pub fn codecNeedsWarning(codec: VideoCodec) bool {
    return codec == .h264 or codec == .h265;
}

/// The H.264 / H.265 warning (`EXP-016`) when `format` is a video and `codec`
/// needs it, else `null`. Shared by the GUI, the CLI and MCP.
pub fn codecWarning(format: ExportFormat, codec: ?VideoCodec) ?[]const u8 {
    const c = codec orelse return null;
    if (format.kind() != .video or !codecNeedsWarning(c)) return null;
    return ffmpeg_locator.h26x_warning;
}

/// WebM carries only VP9 / AV1; MP4 and MKV accept all four codecs.
pub fn codecAllowedIn(container: ExportFormat, codec: VideoCodec) bool {
    return switch (container) {
        .webm => codec == .vp9 or codec == .av1,
        .mp4, .mkv => true,
        else => false,
    };
}

pub fn resolveVideoCodec(container: ExportFormat, requested: ?VideoCodec) ExportError!VideoCodec {
    if (container.kind() != .video) return error.UnsupportedCodecForContainer;
    const codec = requested orelse defaultCodecFor(container);
    if (!codecAllowedIn(container, codec)) return error.UnsupportedCodecForContainer;
    return codec;
}

/// Turns a failed video export into the PNG-sequence fallback or an error,
/// per `policy`.
pub fn applyVideoFallback(policy: FfmpegFallback, reason: FallbackReason) ExportError!ExportFormat {
    if (policy == .png_sequence) return .png_sequence;
    return switch (reason) {
        .none => error.FfmpegFailed,
        .ffmpeg_not_found => error.FfmpegNotFound,
        .encoder_unavailable => error.FfmpegEncoderUnavailable,
        .ffmpeg_failed => error.FfmpegFailed,
    };
}

// ---------------------------------------------------------------------------
// ffmpeg detection and command line
// ---------------------------------------------------------------------------

/// True when `path` already ends with `format`'s extension (case-insensitive;
/// `.jpeg` counts for JPG). Always true for `png_sequence`.
pub fn hasFormatExtension(path: []const u8, format: ExportFormat) bool {
    if (format == .png_sequence) return true;
    const ext = std.fs.path.extension(path);
    if (format == .jpg and std.ascii.eqlIgnoreCase(ext, ".jpeg")) return true;
    return std.ascii.eqlIgnoreCase(ext, format.extension());
}

/// Joins the destination folder and file name, appending `format`'s extension
/// when the name lacks it. `dir` may be empty (relative to the cwd).
pub fn buildOutputPathAlloc(
    gpa: std.mem.Allocator,
    dir: []const u8,
    file_name: []const u8,
    format: ExportFormat,
) ![]u8 {
    if (file_name.len == 0) return error.InvalidOutputPath;
    const name = if (hasFormatExtension(file_name, format))
        try gpa.dupe(u8, file_name)
    else
        try std.fmt.allocPrint(gpa, "{s}{s}", .{ file_name, format.extension() });
    if (dir.len == 0) return name;
    defer gpa.free(name);
    return std.fs.path.join(gpa, &.{ dir, name });
}

/// Highest `_NNN` suffix `resolveNonClobberPathAlloc` tries.
pub const max_non_clobber_suffix: u32 = 999;

/// Output path for a GUI export that never overwrites silently (FR-009):
/// `desired_path` itself when it is free, otherwise the first free
/// `<stem>_001<ext>` .. `<stem>_999<ext>` (e.g. `zvr_export.png` ->
/// `zvr_export_001.png`). A name is taken when the path or its PNG-sequence
/// folder (`resolveSequenceDirAlloc`, also the video fallback) exists.
/// `error.PathAlreadyExists` when all 999 are taken. The CLI and MCP do not
/// call this: an explicit `-o` keeps overwriting.
pub fn resolveNonClobberPathAlloc(io: std.Io, gpa: std.mem.Allocator, desired_path: []const u8) ![]u8 {
    const Ctx = struct {
        io: std.Io,
        gpa: std.mem.Allocator,

        fn taken(self: @This(), path: []const u8) bool {
            if (pathExists(self.io, path)) return true;
            const seq_dir = resolveSequenceDirAlloc(self.gpa, path) catch return false;
            defer self.gpa.free(seq_dir);
            return pathExists(self.io, seq_dir);
        }
    };
    return nonClobberPathAlloc(gpa, desired_path, Ctx{ .io = io, .gpa = gpa }, Ctx.taken);
}

/// Pure core of `resolveNonClobberPathAlloc`; `taken(context, path)` says
/// whether `path` is already used.
pub fn nonClobberPathAlloc(
    gpa: std.mem.Allocator,
    desired_path: []const u8,
    context: anytype,
    comptime taken: fn (@TypeOf(context), []const u8) bool,
) ![]u8 {
    if (!taken(context, desired_path)) return gpa.dupe(u8, desired_path);
    const ext = std.fs.path.extension(desired_path);
    const stem = desired_path[0 .. desired_path.len - ext.len];
    var n: u32 = 1;
    while (n <= max_non_clobber_suffix) : (n += 1) {
        const candidate = try std.fmt.allocPrint(gpa, "{s}_{d:0>3}{s}", .{ stem, n, ext });
        if (!taken(context, candidate)) return candidate;
        gpa.free(candidate);
    }
    return error.PathAlreadyExists;
}

/// A file or folder exists at `path` (relative to the cwd, or absolute). Any
/// stat error other than "not found" counts as existing, so it is not overwritten.
/// `NotDir` (a file on the way) is not found either: nothing can exist under a file.
/// `AccessDenied` (a folder on the way cannot be searched) is not found either:
/// nothing there can be opened for writing, so nothing is overwritten, and the
/// export fails at the write with the FR-009 sentence.
pub fn pathExists(io: std.Io, path: []const u8) bool {
    _ = std.Io.Dir.cwd().statFile(io, path, .{}) catch |err| return switch (err) {
        error.FileNotFound, error.NotDir, error.AccessDenied => false,
        else => true,
    };
    return true;
}

/// Returns `path` as an absolute path (relative paths are joined to the
/// current directory; a leading `./` is dropped). Does not touch the file.
pub fn absolutePathAlloc(io: std.Io, gpa: std.mem.Allocator, path: []const u8) ![]u8 {
    if (std.fs.path.isAbsolute(path)) return gpa.dupe(u8, path);
    var cwd_buf: [4096]u8 = undefined;
    const cwd_len = try std.Io.Dir.cwd().realPath(io, &cwd_buf);
    var rel = path;
    while (rel.len >= 2 and rel[0] == '.' and (rel[1] == '/' or rel[1] == '\\')) rel = rel[2..];
    if (rel.len == 0) return gpa.dupe(u8, cwd_buf[0..cwd_len]);
    return std.fs.path.join(gpa, &.{ cwd_buf[0..cwd_len], rel });
}

/// Folder to remember after an export: the parent of `saved_full_path`
/// (for PNG sequences, the folder that contains the `*_frames` directory).
pub fn exportDirOf(saved_full_path: []const u8) []const u8 {
    return std.fs.path.dirname(saved_full_path) orelse saved_full_path;
}

/// File holding the last export folder, under the per-user config folder.
pub const last_export_dir_file_name = "last_export_dir";

/// Environment values used to locate the per-user config folder. Borrowed.
pub const ConfigDirInputs = struct {
    xdg_config_home: ?[]const u8 = null,
    /// `HOME` (POSIX) or `USERPROFILE` (Windows).
    home: ?[]const u8 = null,
    appdata: ?[]const u8 = null,
};

pub fn configInputsFromEnviron(env: *const std.process.Environ.Map) ConfigDirInputs {
    const home_key = if (builtin.os.tag == .windows) "USERPROFILE" else "HOME";
    return .{
        .xdg_config_home = nonEmpty(env.get("XDG_CONFIG_HOME")),
        .home = nonEmpty(env.get(home_key)),
        .appdata = nonEmpty(env.get("APPDATA")),
    };
}

fn nonEmpty(s: ?[]const u8) ?[]const u8 {
    const v = s orelse return null;
    return if (v.len == 0) null else v;
}

/// Path of the last-export-folder file for `os`, or `null` when no base
/// folder is known:
/// - Linux / BSD: `$XDG_CONFIG_HOME/ZiVRA/last_export_dir`, else `~/.config/ZiVRA/last_export_dir`
/// - Windows: `%APPDATA%\ZiVRA\last_export_dir`, else `%USERPROFILE%\AppData\Roaming\ZiVRA\last_export_dir`
/// - macOS: `~/Library/Application Support/ZiVRA/last_export_dir`
pub fn lastExportDirStatePathAlloc(
    gpa: std.mem.Allocator,
    os: @TypeOf(builtin.os.tag),
    inputs: ConfigDirInputs,
) error{OutOfMemory}!?[]u8 {
    const file = last_export_dir_file_name;
    switch (os) {
        .windows => {
            if (inputs.appdata) |base| return try std.fs.path.join(gpa, &.{ base, "ZiVRA", file });
            if (inputs.home) |home| return try std.fs.path.join(gpa, &.{ home, "AppData", "Roaming", "ZiVRA", file });
            return null;
        },
        .macos => {
            if (inputs.home) |home| return try std.fs.path.join(gpa, &.{ home, "Library", "Application Support", "ZiVRA", file });
            return null;
        },
        else => {
            if (inputs.xdg_config_home) |base| {
                if (std.fs.path.isAbsolute(base)) return try std.fs.path.join(gpa, &.{ base, "ZiVRA", file });
            }
            if (inputs.home) |home| return try std.fs.path.join(gpa, &.{ home, ".config", "ZiVRA", file });
            return null;
        },
    }
}

/// Reads the remembered folder. Returns `null` when the file is missing,
/// empty, or names a folder that no longer exists.
pub fn loadLastExportDir(io: std.Io, gpa: std.mem.Allocator, state_path: []const u8) error{OutOfMemory}!?[]u8 {
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, state_path, gpa, .limited(64 * 1024)) catch return null;
    defer gpa.free(bytes);
    const dir = std.mem.trim(u8, bytes, " \t\r\n");
    if (dir.len == 0 or !paths.dirExists(io, dir)) return null;
    return try gpa.dupe(u8, dir);
}

/// Stores `dir` (absolute) as the last export folder, creating the config
/// folder if needed. Called by the GUI after a successful export; the CLI and
/// MCP do not call it.
pub fn saveLastExportDir(io: std.Io, state_path: []const u8, dir: []const u8) !void {
    if (!std.fs.path.isAbsolute(dir)) return error.InvalidOutputPath;
    if (std.fs.path.dirname(state_path)) |parent| {
        if (parent.len > 0) try std.Io.Dir.cwd().createDirPath(io, parent);
    }
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = state_path, .data = dir });
}

// ---------------------------------------------------------------------------
// SVG geometry (CPU projection of the uploaded mesh)
// ---------------------------------------------------------------------------

/// Computes the fallback PNG-sequence directory name `<output_dir_or_stem>_frames`.
pub fn resolveSequenceDirAlloc(gpa: std.mem.Allocator, output_path: []const u8) ![]u8 {
    const trimmed = std.mem.trimEnd(u8, output_path, "/");
    if (trimmed.len == 0) return error.InvalidOutputPath;
    const ext = std.fs.path.extension(trimmed);
    const base = if (ext.len > 0) trimmed[0 .. trimmed.len - ext.len] else trimmed;
    if (std.mem.endsWith(u8, base, "_frames")) {
        return try gpa.dupe(u8, base);
    }
    return try std.fmt.allocPrint(gpa, "{s}_frames", .{base});
}

// ---------------------------------------------------------------------------
// Unit tests
// ---------------------------------------------------------------------------

test "FfmpegFallback.parse reads the CLI and MCP spellings" {
    const Case = struct { text: []const u8, cli: ?FfmpegFallback, mcp: ?FfmpegFallback };
    const cases = [_]Case{
        .{ .text = "fail", .cli = .fail, .mcp = .fail },
        .{ .text = "png-seq", .cli = .png_sequence, .mcp = .png_sequence },
        .{ .text = "png_sequence", .cli = null, .mcp = .png_sequence },
        .{ .text = "FAIL", .cli = .fail, .mcp = .fail },
        .{ .text = "Png-Seq", .cli = .png_sequence, .mcp = .png_sequence },
        .{ .text = "PNG_SEQUENCE", .cli = null, .mcp = .png_sequence },
        .{ .text = "", .cli = null, .mcp = null },
        .{ .text = "png", .cli = null, .mcp = null },
        .{ .text = "png_seq", .cli = null, .mcp = null },
        .{ .text = "fallback", .cli = null, .mcp = null },
        .{ .text = " fail", .cli = null, .mcp = null },
    };
    for (cases) |c| {
        try std.testing.expectEqual(c.cli, FfmpegFallback.parse(c.text, .cli));
        try std.testing.expectEqual(c.mcp, FfmpegFallback.parse(c.text, .mcp));
    }
}
