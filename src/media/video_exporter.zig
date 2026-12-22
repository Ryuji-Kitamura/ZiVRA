//! Headless and interactive media exporter for all 11 formats (FR-007..FR-009):
//! still PNG / JPG / PPM / SVG, built-in APNG / Animated GIF / Animated SVG /
//! PNG sequence, and `ffmpeg`-piped MP4 / WebM / MKV (H.264 / H.265 / VP9 / AV1,
//! CRF, fast / medium / slow). Animations cover timeseries, turntable, and
//! slice-sweep. When `ffmpeg` (or the codec's encoder) is missing, video
//! export falls back to a PNG sequence unless `ffmpeg_fallback = .fail`.

const std = @import("std");
const ffmpeg_locator = @import("export").ffmpeg_locator;
const builtin = @import("builtin");
const dataset_sequence = @import("mesh").dataset_sequence;
const layer_manager = @import("mesh").layer_manager;
const soa = @import("data").soa_mesh;
const plane_slice = @import("mesh").plane_slice;
const camera = @import("render").camera;
const vk_context = @import("render").vk_context;
const scene_guides = @import("render").scene_guides;
const playback_controller = @import("mesh").playback_controller;
const studio_overlay = @import("ui").studio_overlay;
const paths = @import("platform").paths;
const png_writer = @import("export").png_writer;
const jpeg_writer = @import("export").jpeg_writer;
const apng_writer = @import("export").apng_writer;
const gif_writer = @import("export").gif_writer;
const svg_writer = @import("export").svg_writer;
const export_config = @import("export_config");
const ffmpeg_job = @import("ffmpeg_job.zig");
const frame_render = @import("frame_render.zig");
const frame_sink = @import("frame_sink.zig");
const svg_frames = @import("svg_frames.zig");
const staged_output = @import("staged_output.zig");

pub const AnimationMode = export_config.AnimationMode;
pub const ExportFormat = export_config.ExportFormat;
pub const ActualFormat = export_config.ActualFormat;
pub const VideoCodec = export_config.VideoCodec;
pub const EncoderPreset = export_config.EncoderPreset;
pub const VideoEncoder = export_config.VideoEncoder;
const all_video_encoders = export_config.all_video_encoders;
pub const encoderCandidates = export_config.encoderCandidates;
pub const default_crf = export_config.default_crf;
pub const crf_quality_presets = export_config.crf_quality_presets;
pub const FfmpegFallback = export_config.FfmpegFallback;
pub const FallbackReason = export_config.FallbackReason;
pub const ExportHudOptions = export_config.ExportHudOptions;
pub const ExportStage = export_config.ExportStage;
pub const ExportProgress = export_config.ExportProgress;
pub const ProgressHook = export_config.ProgressHook;
pub const progress_poll_interval_ns = export_config.progress_poll_interval_ns;
pub const ExportConfig = export_config.ExportConfig;
pub const WriteFailure = export_config.WriteFailure;
pub const recordWriteFailure = export_config.recordWriteFailure;
pub const recordedWriteError = export_config.recordedWriteError;
pub const write_failure_buf_len = export_config.write_failure_buf_len;
pub const unknown_extension_buf_len = export_config.unknown_extension_buf_len;
pub const svg_over_limit_buf_len = export_config.svg_over_limit_buf_len;
pub const formatWriteFailure = export_config.formatWriteFailure;
pub const formatWriteFailureText = export_config.formatWriteFailureText;
pub const MessageEntry = export_config.MessageEntry;
pub const formatUnknownExtension = export_config.formatUnknownExtension;
pub const hasTimeline = export_config.hasTimeline;
pub const defaultMovingMode = export_config.defaultMovingMode;
pub const OutputPlan = export_config.OutputPlan;
pub const resolveOutputPlan = export_config.resolveOutputPlan;
pub const native_path_type = export_config.native_path_type;
pub const isExistingDir = export_config.isExistingDir;
const noteLayerLoadFailure = export_config.noteLayerLoadFailure;
pub const effectiveHud = export_config.effectiveHud;
const svgHudVisibility = export_config.svgHudVisibility;
const rasterHudVisible = export_config.rasterHudVisible;
pub const ExportResult = export_config.ExportResult;
pub const SvgOverLimit = export_config.SvgOverLimit;
pub const formatSvgOverLimit = export_config.formatSvgOverLimit;
pub const ExportError = export_config.ExportError;

const MeshCache = frame_render.MeshCache;
const slicePlaneFor = frame_render.slicePlaneFor;

pub const sequenceFramePath = export_config.sequenceFramePath;
pub const resolveFrameCount = export_config.resolveFrameCount;
pub const validateConfig = export_config.validateConfig;
pub const resolveFormat = export_config.resolveFormat;
pub const inferFormat = export_config.inferFormat;
pub const validateJpegQuality = export_config.validateJpegQuality;
pub const validateCrf = export_config.validateCrf;
pub const defaultCodecFor = export_config.defaultCodecFor;
pub const codecNeedsWarning = export_config.codecNeedsWarning;
pub const codecWarning = export_config.codecWarning;
pub const codecAllowedIn = export_config.codecAllowedIn;
pub const resolveVideoCodec = export_config.resolveVideoCodec;
pub const applyVideoFallback = export_config.applyVideoFallback;

pub const FfmpegProbe = ffmpeg_job.FfmpegProbe;
pub const parseEncoderList = ffmpeg_job.parseEncoderList;
pub const probeFfmpeg = ffmpeg_job.probeFfmpeg;
pub const FfmpegJob = ffmpeg_job.FfmpegJob;
pub const speedArgs = ffmpeg_job.speedArgs;
pub const buildFfmpegArgv = ffmpeg_job.buildFfmpegArgv;

pub const hasFormatExtension = export_config.hasFormatExtension;
pub const buildOutputPathAlloc = export_config.buildOutputPathAlloc;
pub const max_non_clobber_suffix = export_config.max_non_clobber_suffix;
pub const resolveNonClobberPathAlloc = export_config.resolveNonClobberPathAlloc;
pub const nonClobberPathAlloc = export_config.nonClobberPathAlloc;
const pathExists = export_config.pathExists;
pub const absolutePathAlloc = export_config.absolutePathAlloc;
pub const exportDirOf = export_config.exportDirOf;
pub const last_export_dir_file_name = export_config.last_export_dir_file_name;
pub const ConfigDirInputs = export_config.ConfigDirInputs;
pub const configInputsFromEnviron = export_config.configInputsFromEnviron;
pub const lastExportDirStatePathAlloc = export_config.lastExportDirStatePathAlloc;
pub const loadLastExportDir = export_config.loadLastExportDir;
pub const saveLastExportDir = export_config.saveLastExportDir;

pub const viridisColor = svg_frames.viridisColor;
pub const SvgMeshStyle = svg_frames.SvgMeshStyle;
const svg_light_ambient = svg_frames.svg_light_ambient;
const svg_light_camera = svg_frames.svg_light_camera;
const vec3Normalize = svg_frames.vec3Normalize;
const svgLightDirection = svg_frames.svgLightDirection;
const shadeFaceColor = svg_frames.shadeFaceColor;
pub const buildSvgPrimitivesAlloc = svg_frames.buildSvgPrimitivesAlloc;
const exportFitAspect = svg_frames.exportFitAspect;

/// The camera `exportMedia` starts from. `initial_cam` (MCP, GUI) is used as
/// given; without it the camera frames `fit_bbox` at `cfg.preset` with the
/// distance fitted to `aspect` (width / height), so a portrait view keeps the
/// bbox inside (FR-032). `.fit` does not rotate: it takes `cfg.yaw_deg` /
/// `cfg.pitch_deg` (else the default orientation) first and then frames, like
/// MCP `preset: "fit"` (FR-016). `--zoom` and the angles of `cfg` follow.
pub fn exportBaseCamera(
    cfg: ExportConfig,
    fit_bbox: soa.BoundingBox,
    aspect: f32,
    initial_cam: ?camera.OrbitCamera,
) camera.OrbitCamera {
    var base_cam = initial_cam orelse switch (cfg.preset) {
        .fit => blk: {
            var cam: camera.OrbitCamera = .{};
            if (cfg.yaw_deg) |y_deg| cam.yaw_rad = std.math.degreesToRadians(y_deg);
            if (cfg.pitch_deg) |p_deg| cam.pitch_rad = std.math.degreesToRadians(p_deg);
            cam.fitBoundsKeepOrientationAspect(fit_bbox, aspect);
            break :blk cam;
        },
        else => camera.OrbitCamera.fitToBoundsAspect(fit_bbox, cfg.preset, aspect),
    };
    if (cfg.yaw_deg) |y_deg| {
        base_cam.yaw_rad = std.math.degreesToRadians(y_deg);
    }
    if (cfg.pitch_deg) |p_deg| {
        base_cam.pitch_rad = std.math.degreesToRadians(p_deg);
    }
    if (cfg.zoom != 1.0) {
        base_cam.distance /= cfg.zoom;
    }
    base_cam.clampState();
    return base_cam;
}

/// 012 FR-028: fails unless the video file `path` can be made, so that ffmpeg
/// is never started for an output it cannot write. An existing file is opened
/// for writing and kept as it is; otherwise the file is made and removed
/// again. The failed open or create is recorded in `failure` for the EXP-020
/// sentence (`formatWriteFailure`). A disk that fills up later still ends as
/// `ffmpeg_failed`.
pub fn checkVideoOutputWritable(io: std.Io, path: []const u8, failure: ?*WriteFailure) !void {
    const cwd = std.Io.Dir.cwd();
    if (cwd.openFile(io, path, .{ .mode = .write_only, .allow_directory = false })) |file| {
        file.close(io);
        return;
    } else |err| switch (err) {
        error.FileNotFound => {},
        else => return recordedWriteError(failure, path, err),
    }
    const file = cwd.createFile(io, path, .{ .exclusive = true }) catch |err| return recordedWriteError(failure, path, err);
    file.close(io);
    cwd.deleteFile(io, path) catch {};
}

/// Renders a snapshot or animation from `seq` using `vk` and `overlay` and
/// writes it in the format chosen by `resolveFormat` (see `ExportFormat`).
/// Video formats are piped into `ffmpeg`; when that is not possible the
/// frames are written as a PNG sequence (`*_frames/`) unless
/// `cfg.ffmpeg_fallback == .fail`. `ExportResult.saved_full_path` holds the
/// absolute output path. Does not touch the remembered export folder.
/// Selects `cfg.time_axis_id` on `seq` (it stays selected afterwards) and colors
/// every frame by `cfg.active_scalar_spec` / `cfg.active_scalar_idx`. Point size,
/// representation, background, line width, and HUD theme come from `vk.display`.
/// With `cfg.layers` set, all visible layers are exported together (see
/// `ExportConfig.layers`; `seq` is not used then).
pub fn exportMedia(
    io: std.Io,
    gpa: std.mem.Allocator,
    seq: *dataset_sequence.DatasetSequence,
    vk: *vk_context.VkContext,
    overlay: *studio_overlay.StudioOverlay,
    output_path: []const u8,
    cfg: ExportConfig,
    initial_cam: ?camera.OrbitCamera,
) !ExportResult {
    const t0 = std.Io.Clock.Timestamp.now(io, .awake);

    const lm_opt = cfg.layers;
    if (lm_opt) |lm| {
        if (lm.layerCount() == 0) return error.EmptyDataset;
    }
    // Layer 0 is the base sequence (time axis, scalar spec) in multi-layer mode.
    const base_seq: *dataset_sequence.DatasetSequence = if (lm_opt) |lm| &lm.layers.items[0].seq else seq;
    const total_steps = if (lm_opt) |lm| lm.globalTotalSteps() else base_seq.stepCount();
    try validateConfig(cfg, output_path, total_steps);
    const requested = try resolveFormat(cfg, output_path);

    if (std.fs.path.dirname(output_path)) |parent| {
        if (parent.len > 0) {
            std.Io.Dir.cwd().createDirPath(io, parent) catch |err| return recordedWriteError(cfg.failure, parent, err);
        }
    }
    // 026: everything is written under a temporary name next to the output
    // and renamed to it only on success; a failure removes the temporary
    // output, so the output and what was there before are left as they were
    // (`specs/026-export-failure-fixes/data-model.md`).
    const seq_dir: ?[]u8 = if (requested == .png_sequence and !cfg.sequence_in_place) try resolveSequenceDirAlloc(gpa, output_path) else null;
    var seq_dir_owned = seq_dir != null;
    defer if (seq_dir_owned) gpa.free(seq_dir.?);
    const final_path = seq_dir orelse output_path;
    var stage = try staged_output.Staged.begin(io, gpa, final_path, if (requested == .png_sequence) .dir else .file, cfg.failure);
    defer stage.deinit();
    var stage_done = false;
    errdefer if (!stage_done) {
        stage.discard();
        stage.rewriteFailure(cfg.failure);
    };

    // 012 FR-028: a video file that cannot be made fails here with its EXP-020
    // sentence, before ffmpeg starts and before any frame is drawn; it is not
    // a reason to write a PNG sequence instead.
    if (requested.kind() == .video) try checkVideoOutputWritable(io, stage.path(), cfg.failure);

    try vk.ensureOffscreenExtent(cfg.width, cfg.height);

    // Before any step is loaded: `MeshCache` copies `TimestepEntry.time_value` on load.
    if (cfg.time_axis_id) |axis_id| {
        if (axis_id != base_seq.activeTimeAxis()) try base_seq.selectTimeAxis(axis_id);
    }

    var cache = MeshCache{
        .gpa = gpa,
        .scalar_spec = cfg.active_scalar_spec,
        .scalar_idx = if (lm_opt) |lm| (cfg.active_scalar_idx orelse lm.layers.items[0].active_scalar_idx) else cfg.active_scalar_idx,
    };
    defer cache.deinit();

    // One cache (and GPU slot) per extra layer `i >= 1`.
    const extra_count: usize = if (lm_opt) |lm| lm.layerCount() - 1 else 0;
    const extra_caches = try gpa.alloc(MeshCache, extra_count);
    defer gpa.free(extra_caches);
    for (extra_caches, 0..) |*c, k| {
        c.* = .{
            .gpa = gpa,
            .slot_index = k + 1,
            .scalar_idx = lm_opt.?.layers.items[k + 1].active_scalar_idx,
        };
    }
    defer {
        for (extra_caches) |*c| c.deinit();
    }

    if (lm_opt) |lm| {
        try vk.ensureSlotCount(lm.layerCount());
    }
    const saved_global_step: u32 = if (lm_opt) |lm| lm.global_step else 0;
    // The slots now hold export meshes (possibly sliced): restore the timeline and
    // make the owner upload every layer again.
    defer if (lm_opt) |lm| {
        lm.setGlobalStep(saved_global_step);
        lm.invalidateAllUploads();
    };

    const init_step: u32 = switch (cfg.mode) {
        .timeseries => 0,
        .snapshot, .turntable, .slice_sweep => @min(cfg.step, total_steps - 1),
    };
    var fit_bbox: soa.BoundingBox = .empty;
    if (lm_opt) |lm| {
        // Fit the camera to the union of the visible layers at the first frame.
        var any_visible = false;
        for (lm.layers.items, 0..) |*layer, i| {
            if (!layer.visible) continue;
            const local = lm.resolveLocalStep(i, init_step) orelse continue;
            const c = if (i == 0) &cache else &extra_caches[i - 1];
            c.ensureStepLoaded(io, &layer.seq, local) catch |err| {
                noteLayerLoadFailure(cfg, i);
                return err;
            };
            if (c.bbox.isValid()) {
                fit_bbox.include(c.bbox.min[0], c.bbox.min[1], c.bbox.min[2]);
                fit_bbox.include(c.bbox.max[0], c.bbox.max[1], c.bbox.max[2]);
                any_visible = true;
            }
        }
        if (!any_visible) {
            try cache.ensureStepLoaded(io, base_seq, lm.localStep(0, init_step));
            fit_bbox = cache.bbox;
        }
    } else {
        try cache.ensureStepLoaded(io, seq, init_step);
        fit_bbox = cache.bbox;
    }

    const base_cam = exportBaseCamera(cfg, fit_bbox, exportFitAspect(cfg, lm_opt), initial_cam);

    const total_frames: u32 = if (cfg.mode == .snapshot) 1 else cfg.frame_count;
    var reporter = ProgressReporter.init(cfg.progress, total_frames);
    const fr = FrameRenderer{
        .io = io,
        .gpa = gpa,
        .seq = base_seq,
        .vk = vk,
        .overlay = overlay,
        .cache = &cache,
        .base_cam = base_cam,
        .cfg = cfg,
        .total_frames = total_frames,
        .layers = lm_opt,
        .extra_caches = extra_caches,
        .progress = &reporter,
    };

    var out = WriteOutcome{ .format = requested, .path = undefined };
    if (seq_dir) |d| {
        out.path = d;
        seq_dir_owned = false;
    } else out.path = try gpa.dupe(u8, output_path);
    errdefer gpa.free(out.path);

    const write_path = stage.path();
    switch (requested) {
        .png, .jpg, .ppm => out.bytes = (try writeFrames(&fr, .{ .still = .{ .format = requested, .path = write_path } })).bytes,
        .svg => {
            const r = try writeSvgStill(&fr, write_path);
            out.bytes = r.bytes;
            out.svg_used_mode = r.used_mode;
            out.svg_over_limit = r.over_limit;
        },
        .animated_svg => {
            const r = try writeAnimatedSvg(&fr, write_path);
            out.bytes = r.bytes;
            out.svg_used_mode = r.used_mode;
            out.svg_over_limit = r.over_limit;
        },
        .apng => {
            // Before the writer thread starts and the file is opened (FR-011).
            try apng_writer.checkFrameCount(total_frames);
            out.bytes = (try writeFrames(&fr, .{ .apng = write_path })).bytes;
        },
        .gif => out.bytes = (try writeFrames(&fr, .{ .gif = write_path })).bytes,
        // `-o <dir>/` (FR-014) or `<name>_frames`: the frames go into the
        // temporary folder, which `commit` makes the output folder.
        .png_sequence => out.bytes = (try writeFrames(&fr, .{ .png_sequence = write_path })).bytes,
        .mp4, .webm, .mkv => {
            const codec = try resolveVideoCodec(requested, cfg.video_codec);
            const video = (try writeFrames(&fr, .{ .video = .{ .container = requested, .codec = codec, .path = write_path } })).video;
            switch (video) {
                .encoded => |enc| {
                    out.codec = codec;
                    out.encoder = enc.encoder;
                    out.ffmpeg = enc.ffmpeg;
                },
                .fallback => |fb| {
                    // Whatever ffmpeg wrote stays under the temporary name.
                    stage.discard();
                    if (fb.reason == .ffmpeg_failed) {
                        // ffmpeg wrote the file itself; only its exit is known here.
                        recordWriteFailure(cfg.failure, output_path, error.FfmpegFailed);
                    }
                    _ = try applyVideoFallback(cfg.ffmpeg_fallback, fb.reason);
                    // The retry reports only its own failures (`data-model.md` 3.2).
                    if (cfg.failure) |f| f.recorded = false;
                    out.fallback_reason = fb.reason;
                    out.ffmpeg = fb.ffmpeg;
                    stage_done = true;
                    try writeSequenceStaged(&fr, output_path, &out);
                },
            }
        },
    }
    if (!stage_done) {
        stage_done = true;
        try stage.commit(cfg.failure);
        if (requested.kind() == .video) out.bytes = fileSize(io, output_path);
    }

    // The export itself succeeded; fall back to the path as written.
    const saved_full_path = absolutePathAlloc(io, gpa, out.path) catch blk: {
        break :blk try gpa.dupe(u8, out.path);
    };
    return .{
        .output_path = out.path,
        .actual_format = out.format,
        .frames_written = total_frames,
        .elapsed_ms = elapsedMs(io, t0),
        .saved_full_path = saved_full_path,
        .bytes_written = out.bytes,
        .requested_format = requested,
        .codec = out.codec,
        .encoder = out.encoder,
        .fallback_reason = out.fallback_reason,
        .ffmpeg = if (out.ffmpeg) |f| .{ .path = try gpa.dupe(u8, f.path), .source = f.source } else null,
        .svg_used_mode = out.svg_used_mode,
        .svg_over_limit = out.svg_over_limit,
    };
}

const ProgressReporter = frame_render.ProgressReporter;
const FrameRenderer = frame_render.FrameRenderer;

const WriteOutcome = frame_sink.WriteOutcome;

fn elapsedMs(io: std.Io, t0: anytype) f64 {
    return @as(f64, @floatFromInt(t0.untilNow(io).raw.nanoseconds)) / 1_000_000.0;
}

const fileSize = frame_render.fileSize;

const SinkSettings = frame_sink.SinkSettings;
const stream_write_buf_len = frame_sink.stream_write_buf_len;
const FrameSink = frame_sink.FrameSink;
/// Writes all frames as a PNG sequence into `resolveSequenceDirAlloc(output_path)`
/// (through a temporary folder, as `exportMedia`) and makes that folder the
/// result path.
fn writeSequenceStaged(fr: *const FrameRenderer, output_path: []const u8, out: *WriteOutcome) !void {
    const gpa = fr.gpa;
    const failure = fr.cfg.failure;
    const seq_dir = try resolveSequenceDirAlloc(gpa, output_path);
    var seq_dir_owned = true;
    defer if (seq_dir_owned) gpa.free(seq_dir);
    var stage = try staged_output.Staged.begin(fr.io, gpa, seq_dir, .dir, failure);
    defer stage.deinit();
    const bytes = (writeFrames(fr, .{ .png_sequence = stage.path() }) catch |err| {
        stage.discard();
        stage.rewriteFailure(failure);
        return err;
    }).bytes;
    try stage.commit(failure);
    gpa.free(out.path);
    out.path = seq_dir;
    seq_dir_owned = false;
    out.format = .png_sequence;
    out.bytes = bytes;
}
const writeFrames = frame_sink.writeFrames;

const VideoOutcome = ffmpeg_job.VideoOutcome;
pub const chooseFfmpeg = ffmpeg_job.chooseFfmpeg;
const ProbeCtx = ffmpeg_job.ProbeCtx;
const probeWithCtx = ffmpeg_job.probeWithCtx;

const clipSegmentToRect = svg_frames.clipSegmentToRect;
const svgInfoHudAlloc = svg_frames.svgInfoHudAlloc;
const viridisColorStops = svg_frames.viridisColorStops;
const svgOptionsFor = svg_frames.svgOptionsFor;
const writeSvgStill = svg_frames.writeSvgStill;
const writeAnimatedSvg = svg_frames.writeAnimatedSvg;

const fileWriteError = frame_sink.fileWriteError;
const flushCloseAndSize = frame_sink.flushCloseAndSize;

pub const turntableYawOffset = frame_render.turntableYawOffset;
pub const sweepPosition = frame_render.sweepPosition;
const frameState = frame_render.frameState;
const syncLayerSlots = frame_render.syncLayerSlots;

pub const resolveSequenceDirAlloc = export_config.resolveSequenceDirAlloc;

test "ExportConfig validation rejects out-of-range dimensions, fps, frame_count, and empty dataset" {
    try std.testing.expectError(error.InvalidExportConfig, validateConfig(.{ .width = 32 }, "out.png", 1));
    try std.testing.expectError(error.InvalidExportConfig, validateConfig(.{ .width = 8000 }, "out.png", 1));
    try std.testing.expectError(error.InvalidExportConfig, validateConfig(.{ .height = 16 }, "out.png", 1));
    try std.testing.expectError(error.InvalidExportConfig, validateConfig(.{ .height = 5000 }, "out.png", 1));
    try std.testing.expectError(error.InvalidExportConfig, validateConfig(.{ .fps = 0 }, "out.png", 1));
    try std.testing.expectError(error.InvalidExportConfig, validateConfig(.{ .fps = 121 }, "out.png", 1));
    try std.testing.expectError(error.InvalidExportConfig, validateConfig(.{ .frame_count = 0 }, "out.png", 1));
    // No upper limit (010 FR-001).
    try validateConfig(.{ .frame_count = 10_001 }, "out.png", 1);
    try std.testing.expectError(error.InvalidExportConfig, validateConfig(.{ .slice_pos = -0.1 }, "out.png", 1));
    try std.testing.expectError(error.EmptyDataset, validateConfig(.{}, "out.png", 0));
    try std.testing.expectError(error.InvalidOutputPath, validateConfig(.{}, "", 1));
    try validateConfig(.{}, "out.png", 1);
}

test "021 FR-003: no ffmpeg candidate is a valid config; an empty path is not" {
    try validateConfig(.{ .ffmpeg_candidates = &.{} }, "out.png", 1);
    try std.testing.expectError(error.InvalidExportConfig, validateConfig(.{ .ffmpeg_candidates = &.{.{ .path = "", .source = .bundled }} }, "out.png", 1));
}

test "resolveSequenceDirAlloc strips extension and appends _frames" {
    const gpa = std.testing.allocator;

    const d1 = try resolveSequenceDirAlloc(gpa, "/tmp/demo/video.mp4");
    defer gpa.free(d1);
    try std.testing.expectEqualStrings("/tmp/demo/video_frames", d1);

    const d2 = try resolveSequenceDirAlloc(gpa, "/tmp/demo/out_dir/");
    defer gpa.free(d2);
    try std.testing.expectEqualStrings("/tmp/demo/out_dir_frames", d2);

    const d3 = try resolveSequenceDirAlloc(gpa, "/tmp/demo/my_frames");
    defer gpa.free(d3);
    try std.testing.expectEqualStrings("/tmp/demo/my_frames", d3);
}

test "ExportFormat parses CLI and MCP spellings and maps extensions" {
    try std.testing.expectEqual(ExportFormat.animated_svg, ExportFormat.parse("animated-svg").?);
    try std.testing.expectEqual(ExportFormat.animated_svg, ExportFormat.parse("animated_svg").?);
    try std.testing.expectEqual(ExportFormat.png_sequence, ExportFormat.parse("png-seq").?);
    try std.testing.expectEqual(ExportFormat.png_sequence, ExportFormat.parse("png_sequence").?);
    try std.testing.expectEqual(ExportFormat.jpg, ExportFormat.parse("JPEG").?);
    try std.testing.expect(ExportFormat.parse("avi") == null);

    const expected = [_]struct { ExportFormat, []const u8, ExportFormat.Kind }{
        .{ .png, ".png", .still },
        .{ .jpg, ".jpg", .still },
        .{ .ppm, ".ppm", .still },
        .{ .svg, ".svg", .still },
        .{ .apng, ".apng", .animation },
        .{ .gif, ".gif", .animation },
        .{ .animated_svg, ".svg", .animation },
        .{ .png_sequence, "", .animation },
        .{ .mp4, ".mp4", .video },
        .{ .webm, ".webm", .video },
        .{ .mkv, ".mkv", .video },
    };
    for (expected) |e| {
        try std.testing.expectEqualStrings(e[1], e[0].extension());
        try std.testing.expectEqual(e[2], e[0].kind());
        // The CLI spelling parses back to the same format.
        try std.testing.expectEqual(e[0], ExportFormat.parse(e[0].cliName()).?);
    }
    try std.testing.expectEqualStrings("matroska", ExportFormat.mkv.ffmpegMuxer().?);
    try std.testing.expect(ExportFormat.gif.ffmpegMuxer() == null);
}

test "inferFormat and resolveFormat follow the extension rules and reject mode mismatches" {
    try std.testing.expectEqual(ExportFormat.png, try inferFormat("out.png", false));
    try std.testing.expectEqual(ExportFormat.jpg, try inferFormat("out.JPEG", false));
    try std.testing.expectEqual(ExportFormat.ppm, try inferFormat("out.ppm", false));
    try std.testing.expectEqual(ExportFormat.svg, try inferFormat("out.svg", false));
    // FR-013: an unknown extension or none names no format.
    try std.testing.expectError(error.UnknownOutputExtension, inferFormat("out.dat", false));
    try std.testing.expectError(error.UnknownOutputExtension, inferFormat("out", false));
    try std.testing.expectError(error.FormatModeMismatch, inferFormat("out.gif", false));
    try std.testing.expectError(error.FormatModeMismatch, inferFormat("out.mp4", false));

    try std.testing.expectEqual(ExportFormat.animated_svg, try inferFormat("anim.svg", true));
    try std.testing.expectEqual(ExportFormat.apng, try inferFormat("anim.apng", true));
    try std.testing.expectEqual(ExportFormat.gif, try inferFormat("anim.gif", true));
    try std.testing.expectEqual(ExportFormat.mp4, try inferFormat("anim.mp4", true));
    try std.testing.expectEqual(ExportFormat.webm, try inferFormat("anim.webm", true));
    try std.testing.expectEqual(ExportFormat.mkv, try inferFormat("anim.MKV", true));
    // Still extensions and folders become a PNG sequence; unknown extensions fail (FR-013).
    try std.testing.expectEqual(ExportFormat.png_sequence, try inferFormat("anim.png", true));
    try std.testing.expectEqual(ExportFormat.png_sequence, try inferFormat("out_dir/", true));
    try std.testing.expectError(error.UnknownOutputExtension, inferFormat("anim.dat", true));
    try std.testing.expectError(error.UnknownOutputExtension, inferFormat("anim", true));

    try std.testing.expectEqual(ExportFormat.animated_svg, try resolveFormat(.{ .format = .svg, .mode = .turntable }, "x"));
    try std.testing.expectEqual(ExportFormat.gif, try resolveFormat(.{ .format = .gif, .mode = .timeseries }, "x.bin"));
    try std.testing.expectError(error.FormatModeMismatch, resolveFormat(.{ .format = .jpg, .mode = .turntable }, "x.jpg"));
    try std.testing.expectError(error.FormatModeMismatch, resolveFormat(.{ .format = .webm, .mode = .snapshot }, "x.webm"));
}

test "defaultMovingMode is turntable for 0 or 1 step and timeseries from 2 steps (data-model 4.2)" {
    try std.testing.expectEqual(AnimationMode.turntable, defaultMovingMode(0));
    try std.testing.expectEqual(AnimationMode.turntable, defaultMovingMode(1));
    try std.testing.expectEqual(AnimationMode.timeseries, defaultMovingMode(2));
    try std.testing.expectEqual(AnimationMode.timeseries, defaultMovingMode(10));
}

test "chooseFfmpeg follows EXP-014: explicit alone, else first with the encoder" {
    const Fake = struct {
        /// path -> encoders it reports; a missing path does not start.
        fn probe(_: void, path: []const u8) ?FfmpegProbe {
            if (std.mem.eql(u8, path, "/app/ffmpeg")) return parseEncoderList(" V....D libvpx-vp9  VP9\n V....D libsvtav1  AV1\n V....D libaom-av1  AV1\n");
            if (std.mem.eql(u8, path, "/usr/bin/ffmpeg")) return parseEncoderList(" V....D libx264  H.264\n V....D libsvtav1  AV1\n");
            if (std.mem.eql(u8, path, "/opt/vp9only/ffmpeg")) return parseEncoderList(" V....D libvpx-vp9  VP9\n");
            return null;
        }
    };
    const auto = [_]ffmpeg_locator.Candidate{
        .{ .path = "/app/ffmpeg", .source = .bundled },
        .{ .path = "/usr/bin/ffmpeg", .source = .path },
    };
    // AV1: the bundled build has it.
    const av1 = chooseFfmpeg(&auto, .av1, false, {}, Fake.probe);
    try std.testing.expectEqual(ffmpeg_locator.FfmpegSource.bundled, av1.encoded.ffmpeg.source);
    try std.testing.expectEqual(VideoEncoder.libsvtav1, av1.encoded.encoder);
    // H.264: not bundled, so PATH is used (C5 / US3).
    const h264 = chooseFfmpeg(&auto, .h264, false, {}, Fake.probe);
    try std.testing.expectEqualStrings("/usr/bin/ffmpeg", h264.encoded.ffmpeg.path);
    try std.testing.expectEqual(VideoEncoder.libx264, h264.encoded.encoder);
    // H.265: nobody has it -> encoder_unavailable, reporting the last that answered.
    const h265 = chooseFfmpeg(&auto, .h265, false, {}, Fake.probe);
    try std.testing.expectEqual(FallbackReason.encoder_unavailable, h265.fallback.reason);
    try std.testing.expectEqualStrings("/usr/bin/ffmpeg", h265.fallback.ffmpeg.?.path);
    // Bundled missing (not started): PATH is still tried.
    const no_bundle = [_]ffmpeg_locator.Candidate{
        .{ .path = "/nowhere/ffmpeg", .source = .bundled },
        .{ .path = "/usr/bin/ffmpeg", .source = .path },
    };
    try std.testing.expectEqual(ffmpeg_locator.FfmpegSource.path, chooseFfmpeg(&no_bundle, .av1, false, {}, Fake.probe).encoded.ffmpeg.source);
    // Explicit without the encoder: no other place is tried.
    const explicit = [_]ffmpeg_locator.Candidate{.{ .path = "/opt/vp9only/ffmpeg", .source = .option }};
    const ex = chooseFfmpeg(&explicit, .av1, false, {}, Fake.probe);
    try std.testing.expectEqual(FallbackReason.encoder_unavailable, ex.fallback.reason);
    try std.testing.expectEqual(ffmpeg_locator.FfmpegSource.option, ex.fallback.ffmpeg.?.source);
    // Explicit that does not start: ffmpeg_not_found, naming it.
    const gone = [_]ffmpeg_locator.Candidate{.{ .path = "/nowhere/ffmpeg", .source = .env }};
    const g = chooseFfmpeg(&gone, .vp9, false, {}, Fake.probe);
    try std.testing.expectEqual(FallbackReason.ffmpeg_not_found, g.fallback.reason);
    try std.testing.expectEqualStrings("/nowhere/ffmpeg", g.fallback.ffmpeg.?.path);
}

test "container and codec combinations, CRF and JPG quality ranges" {
    // 007 (EXP-002): AV1 for MP4 / MKV, VP9 for WebM; H.264 / H.265 warn.
    try std.testing.expectEqual(VideoCodec.av1, try resolveVideoCodec(.mp4, null));
    try std.testing.expectEqual(VideoCodec.vp9, try resolveVideoCodec(.webm, null));
    try std.testing.expectEqual(VideoCodec.av1, try resolveVideoCodec(.mkv, null));
    try std.testing.expect(codecNeedsWarning(.h264) and codecNeedsWarning(.h265));
    try std.testing.expect(!codecNeedsWarning(.vp9) and !codecNeedsWarning(.av1));
    try std.testing.expectError(error.UnsupportedCodecForContainer, resolveVideoCodec(.webm, .h264));
    try std.testing.expectError(error.UnsupportedCodecForContainer, resolveVideoCodec(.webm, .h265));
    try std.testing.expectEqual(VideoCodec.av1, try resolveVideoCodec(.webm, .av1));
    for ([_]VideoCodec{ .h264, .h265, .vp9, .av1 }) |c| {
        try std.testing.expectEqual(c, try resolveVideoCodec(.mkv, c));
        try std.testing.expectEqual(c, try resolveVideoCodec(.mp4, c));
    }
    try std.testing.expectError(error.UnsupportedCodecForContainer, resolveVideoCodec(.gif, .h264));

    try validateCrf(.h264, 0);
    try validateCrf(.h264, 51);
    try std.testing.expectError(error.InvalidCrf, validateCrf(.h264, 52));
    try std.testing.expectError(error.InvalidCrf, validateCrf(.h265, 63));
    try validateCrf(.vp9, 63);
    try validateCrf(.av1, 63);
    try std.testing.expectError(error.InvalidCrf, validateCrf(.av1, 64));

    try std.testing.expectError(error.InvalidJpegQuality, validateJpegQuality(0));
    try validateJpegQuality(1);
    try validateJpegQuality(100);
    try std.testing.expectError(error.InvalidJpegQuality, validateJpegQuality(101));

    // validateConfig checks the quality only for JPG output.
    try std.testing.expectError(error.InvalidJpegQuality, validateConfig(.{ .jpeg_quality = 0 }, "out.jpg", 1));
    try validateConfig(.{ .jpeg_quality = 0 }, "out.png", 1);
    try std.testing.expectError(error.UnsupportedCodecForContainer, validateConfig(.{ .mode = .turntable, .video_codec = .h264 }, "out.webm", 1));
    try std.testing.expectError(error.InvalidCrf, validateConfig(.{ .mode = .turntable, .video_codec = .h264, .crf = 60 }, "out.mp4", 1));
    try validateConfig(.{ .mode = .turntable, .crf = 60 }, "out.mp4", 1); // AV1 default accepts 0..63
    try validateConfig(.{ .mode = .turntable, .crf = 60, .video_codec = .vp9 }, "out.mkv", 1);
    try std.testing.expectError(error.InvalidExportConfig, validateConfig(.{ .svg_max_vector_primitives = 0 }, "out.svg", 1));
}

fn argvContainsSeq(argv: []const []const u8, seq: []const []const u8) bool {
    if (seq.len > argv.len) return false;
    var i: usize = 0;
    while (i + seq.len <= argv.len) : (i += 1) {
        var all = true;
        for (seq, 0..) |s, k| {
            if (!std.mem.eql(u8, argv[i + k], s)) {
                all = false;
                break;
            }
        }
        if (all) return true;
    }
    return false;
}

fn argvContains(argv: []const []const u8, item: []const u8) bool {
    return argvContainsSeq(argv, &.{item});
}

test "buildFfmpegArgv assembles encoder, CRF, and speed options per codec" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const h264 = try buildFfmpegArgv(arena, .{ .width = 1280, .height = 720, .fps = 30, .container = .mp4, .encoder = .libx264, .output_path = "/out/a.mp4" });
    try std.testing.expectEqualStrings("ffmpeg", h264[0]);
    try std.testing.expect(argvContainsSeq(h264, &.{ "-f", "rawvideo", "-pix_fmt", "rgba", "-s", "1280x720", "-r", "30", "-i", "-" }));
    try std.testing.expect(argvContainsSeq(h264, &.{ "-c:v", "libx264", "-crf", "23", "-preset", "medium" }));
    try std.testing.expect(argvContainsSeq(h264, &.{ "-pix_fmt", "yuv420p" }));
    try std.testing.expect(argvContainsSeq(h264, &.{ "-f", "mp4", "/out/a.mp4" }));
    try std.testing.expectEqualStrings("/out/a.mp4", h264[h264.len - 1]);
    try std.testing.expect(!argvContains(h264, "-vf"));
    try std.testing.expect(!argvContains(h264, "-b:v"));
    try std.testing.expect(!argvContains(h264, "hvc1"));

    const h265 = try buildFfmpegArgv(arena, .{ .width = 640, .height = 480, .fps = 24, .container = .mp4, .encoder = .libx265, .crf = 18, .preset = .slow, .output_path = "b.mp4" });
    try std.testing.expect(argvContainsSeq(h265, &.{ "-c:v", "libx265", "-crf", "18", "-preset", "slow" }));
    try std.testing.expect(argvContainsSeq(h265, &.{ "-tag:v", "hvc1" }));

    const vp9 = try buildFfmpegArgv(arena, .{ .width = 640, .height = 480, .fps = 24, .container = .webm, .encoder = .libvpx_vp9, .crf = 31, .output_path = "c.webm" });
    try std.testing.expect(argvContainsSeq(vp9, &.{ "-c:v", "libvpx-vp9", "-crf", "31", "-deadline", "good", "-cpu-used", "2" }));
    try std.testing.expect(argvContainsSeq(vp9, &.{ "-b:v", "0" }));
    try std.testing.expect(argvContainsSeq(vp9, &.{ "-f", "webm", "c.webm" }));
    try std.testing.expect(!argvContains(vp9, "-preset"));

    const svt = try buildFfmpegArgv(arena, .{ .width = 640, .height = 480, .fps = 24, .container = .mkv, .encoder = .libsvtav1, .crf = 35, .preset = .fast, .output_path = "d.mkv" });
    try std.testing.expect(argvContainsSeq(svt, &.{ "-c:v", "libsvtav1", "-crf", "35", "-preset", "10" }));
    try std.testing.expect(argvContainsSeq(svt, &.{ "-f", "matroska", "d.mkv" }));
    try std.testing.expect(!argvContains(svt, "-b:v"));

    const aom = try buildFfmpegArgv(arena, .{ .width = 640, .height = 480, .fps = 24, .container = .webm, .encoder = .libaom_av1, .preset = .fast, .output_path = "e.webm" });
    try std.testing.expect(argvContainsSeq(aom, &.{ "-c:v", "libaom-av1", "-crf", "23", "-cpu-used", "6" }));
    try std.testing.expect(argvContainsSeq(aom, &.{ "-b:v", "0" }));

    // Odd sizes are padded to even ones for yuv420p.
    const odd = try buildFfmpegArgv(arena, .{ .width = 97, .height = 72, .fps = 10, .container = .mp4, .encoder = .libx264, .output_path = "f.mp4" });
    try std.testing.expect(argvContainsSeq(odd, &.{ "-vf", "pad=ceil(iw/2)*2:ceil(ih/2)*2" }));

    // Custom executable path.
    const custom = try buildFfmpegArgv(arena, .{ .ffmpeg_path = "/opt/ffmpeg/bin/ffmpeg", .width = 64, .height = 64, .fps = 1, .container = .mkv, .encoder = .libx264, .output_path = "g.mkv" });
    try std.testing.expectEqualStrings("/opt/ffmpeg/bin/ffmpeg", custom[0]);

    try std.testing.expectError(error.UnsupportedCodecForContainer, buildFfmpegArgv(arena, .{ .width = 64, .height = 64, .fps = 1, .container = .webm, .encoder = .libx264, .output_path = "h.webm" }));
    try std.testing.expectError(error.UnsupportedCodecForContainer, buildFfmpegArgv(arena, .{ .width = 64, .height = 64, .fps = 1, .container = .gif, .encoder = .libx264, .output_path = "h.gif" }));
}

test "parseEncoderList finds video encoders and pickEncoder prefers SVT-AV1" {
    const sample =
        \\Encoders:
        \\ V..... = Video
        \\ A..... = Audio
        \\ ------
        \\ V....D libx264              libx264 H.264 / AVC / MPEG-4 AVC (codec h264)
        \\ V....D libvpx-vp9           libvpx VP9 (codec vp9)
        \\ V....D libaom-av1           libaom AV1 (codec av1)
        \\ A....D libopus              libopus Opus (codec opus)
        \\
    ;
    const probe = parseEncoderList(sample);
    try std.testing.expect(probe.has(.libx264));
    try std.testing.expect(probe.has(.libvpx_vp9));
    try std.testing.expect(probe.has(.libaom_av1));
    try std.testing.expect(!probe.has(.libx265));
    try std.testing.expect(!probe.has(.libsvtav1));
    try std.testing.expectEqual(VideoEncoder.libaom_av1, probe.pickEncoder(.av1).?);
    try std.testing.expect(probe.pickEncoder(.h265) == null);

    const with_svt = parseEncoderList(" V....D libsvtav1            SVT-AV1 (codec av1)\r\n V....D libaom-av1 x\r\n");
    try std.testing.expectEqual(VideoEncoder.libsvtav1, with_svt.pickEncoder(.av1).?);
    try std.testing.expectEqual(@as(u8, 0), parseEncoderList("").encoder_mask);
}

test "missing ffmpeg is detected and handled per ffmpeg_fallback" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    try std.testing.expect(probeFfmpeg(io, gpa, "zvr-no-such-ffmpeg-binary-for-test") == null);

    try std.testing.expectEqual(ExportFormat.png_sequence, try applyVideoFallback(.png_sequence, .ffmpeg_not_found));
    try std.testing.expectEqual(ExportFormat.png_sequence, try applyVideoFallback(.png_sequence, .ffmpeg_failed));
    try std.testing.expectError(error.FfmpegNotFound, applyVideoFallback(.fail, .ffmpeg_not_found));
    try std.testing.expectError(error.FfmpegEncoderUnavailable, applyVideoFallback(.fail, .encoder_unavailable));
    try std.testing.expectError(error.FfmpegFailed, applyVideoFallback(.fail, .ffmpeg_failed));
}

test "buildOutputPathAlloc joins folder and name and completes the extension" {
    const gpa = std.testing.allocator;

    const a = try buildOutputPathAlloc(gpa, "/home/u/out", "frame", .png);
    defer gpa.free(a);
    const a_expected = try std.fs.path.join(gpa, &.{ "/home/u/out", "frame.png" });
    defer gpa.free(a_expected);
    try std.testing.expectEqualStrings(a_expected, a);

    const b = try buildOutputPathAlloc(gpa, "", "photo.JPEG", .jpg);
    defer gpa.free(b);
    try std.testing.expectEqualStrings("photo.JPEG", b);

    const c = try buildOutputPathAlloc(gpa, "", "clip.mp4", .webm);
    defer gpa.free(c);
    try std.testing.expectEqualStrings("clip.mp4.webm", c);

    const d = try buildOutputPathAlloc(gpa, "", "frames_dir", .png_sequence);
    defer gpa.free(d);
    try std.testing.expectEqualStrings("frames_dir", d);

    const e = try buildOutputPathAlloc(gpa, "", "anim", .animated_svg);
    defer gpa.free(e);
    try std.testing.expectEqualStrings("anim.svg", e);

    try std.testing.expectError(error.InvalidOutputPath, buildOutputPathAlloc(gpa, "/tmp", "", .png));
    try std.testing.expectEqualStrings("/home/u/out", exportDirOf("/home/u/out/frame.png"));
}

test "nonClobberPathAlloc numbers _001.._999 before the extension" {
    const gpa = std.testing.allocator;
    const Taken = struct {
        names: []const []const u8,

        fn taken(self: @This(), path: []const u8) bool {
            for (self.names) |n| {
                if (std.mem.eql(u8, n, path)) return true;
            }
            return false;
        }
    };

    // Free: the desired path as is.
    const free = try nonClobberPathAlloc(gpa, "out/zvr_export.png", Taken{ .names = &.{} }, Taken.taken);
    defer gpa.free(free);
    try std.testing.expectEqualStrings("out/zvr_export.png", free);

    const one = try nonClobberPathAlloc(gpa, "out/zvr_export.png", Taken{ .names = &.{"out/zvr_export.png"} }, Taken.taken);
    defer gpa.free(one);
    try std.testing.expectEqualStrings("out/zvr_export_001.png", one);

    const two = try nonClobberPathAlloc(gpa, "out/zvr_export.png", Taken{
        .names = &.{ "out/zvr_export.png", "out/zvr_export_001.png" },
    }, Taken.taken);
    defer gpa.free(two);
    try std.testing.expectEqualStrings("out/zvr_export_002.png", two);

    // No extension (PNG sequence); a dot in a folder name is not an extension.
    const no_ext = try nonClobberPathAlloc(gpa, "run.v2/frames", Taken{ .names = &.{"run.v2/frames"} }, Taken.taken);
    defer gpa.free(no_ext);
    try std.testing.expectEqualStrings("run.v2/frames_001", no_ext);

    // Every name taken: an error, never an overwrite.
    const All = struct {
        fn taken(_: void, _: []const u8) bool {
            return true;
        }
    };
    try std.testing.expectError(error.PathAlreadyExists, nonClobberPathAlloc(gpa, "zvr_export.png", {}, All.taken));
}

test "resolveNonClobberPathAlloc skips existing files and PNG-sequence folders" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var dir_buf: [4096]u8 = undefined;
    const dir_len = try tmp.dir.realPath(io, &dir_buf);
    const root = dir_buf[0..dir_len];

    const desired = try std.fs.path.join(gpa, &.{ root, "zvr_export.png" });
    defer gpa.free(desired);
    const fresh = try resolveNonClobberPathAlloc(io, gpa, desired);
    defer gpa.free(fresh);
    try std.testing.expectEqualStrings(desired, fresh);

    try tmp.dir.writeFile(io, .{ .sub_path = "zvr_export.png", .data = "old" });
    const next = try resolveNonClobberPathAlloc(io, gpa, desired);
    defer gpa.free(next);
    const want_next = try std.fs.path.join(gpa, &.{ root, "zvr_export_001.png" });
    defer gpa.free(want_next);
    try std.testing.expectEqualStrings(want_next, next);

    // `anim.mp4` is free, but its PNG-sequence / fallback folder `anim_frames` exists.
    try tmp.dir.createDir(io, "anim_frames", .default_dir);
    const video = try std.fs.path.join(gpa, &.{ root, "anim.mp4" });
    defer gpa.free(video);
    const video_next = try resolveNonClobberPathAlloc(io, gpa, video);
    defer gpa.free(video_next);
    const want_video = try std.fs.path.join(gpa, &.{ root, "anim_001.mp4" });
    defer gpa.free(want_video);
    try std.testing.expectEqualStrings(want_video, video_next);
}

test "absolutePathAlloc keeps absolute paths and anchors relative ones at the cwd" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;

    var cwd_buf: [4096]u8 = undefined;
    const cwd_len = try std.Io.Dir.cwd().realPath(io, &cwd_buf);
    const cwd = cwd_buf[0..cwd_len];

    const rel = try absolutePathAlloc(io, gpa, "./out/snap.png");
    defer gpa.free(rel);
    const rel_expected = try std.fs.path.join(gpa, &.{ cwd, "out/snap.png" });
    defer gpa.free(rel_expected);
    try std.testing.expectEqualStrings(rel_expected, rel);
    try std.testing.expect(std.fs.path.isAbsolute(rel));

    const abs_in = try std.fs.path.join(gpa, &.{ cwd, "x.png" });
    defer gpa.free(abs_in);
    const abs = try absolutePathAlloc(io, gpa, abs_in);
    defer gpa.free(abs);
    try std.testing.expectEqualStrings(abs_in, abs);
}

test "lastExportDirStatePathAlloc picks the per-OS config folder" {
    const gpa = std.testing.allocator;

    const xdg = (try lastExportDirStatePathAlloc(gpa, .linux, .{ .xdg_config_home = "/xdg", .home = "/home/u" })).?;
    defer gpa.free(xdg);
    const xdg_expected = try std.fs.path.join(gpa, &.{ "/xdg", "ZiVRA", last_export_dir_file_name });
    defer gpa.free(xdg_expected);
    try std.testing.expectEqualStrings(xdg_expected, xdg);

    // A relative XDG_CONFIG_HOME is ignored (XDG Base Directory spec).
    const home = (try lastExportDirStatePathAlloc(gpa, .linux, .{ .xdg_config_home = "rel", .home = "/home/u" })).?;
    defer gpa.free(home);
    const home_expected = try std.fs.path.join(gpa, &.{ "/home/u", ".config", "ZiVRA", last_export_dir_file_name });
    defer gpa.free(home_expected);
    try std.testing.expectEqualStrings(home_expected, home);

    const mac = (try lastExportDirStatePathAlloc(gpa, .macos, .{ .home = "/Users/u" })).?;
    defer gpa.free(mac);
    const mac_expected = try std.fs.path.join(gpa, &.{ "/Users/u", "Library", "Application Support", "ZiVRA", last_export_dir_file_name });
    defer gpa.free(mac_expected);
    try std.testing.expectEqualStrings(mac_expected, mac);

    const win = (try lastExportDirStatePathAlloc(gpa, .windows, .{ .appdata = "C:\\Users\\u\\AppData\\Roaming" })).?;
    defer gpa.free(win);
    const win_expected = try std.fs.path.join(gpa, &.{ "C:\\Users\\u\\AppData\\Roaming", "ZiVRA", last_export_dir_file_name });
    defer gpa.free(win_expected);
    try std.testing.expectEqualStrings(win_expected, win);

    try std.testing.expect((try lastExportDirStatePathAlloc(gpa, .linux, .{})) == null);
}

test "saveLastExportDir and loadLastExportDir round-trip an existing folder" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var dir_buf: [4096]u8 = undefined;
    const dir_len = try tmp.dir.realPath(io, &dir_buf);
    const root = dir_buf[0..dir_len];

    const state_path = try std.fs.path.join(gpa, &.{ root, "config", "ZiVRA", last_export_dir_file_name });
    defer gpa.free(state_path);

    try std.testing.expect((try loadLastExportDir(io, gpa, state_path)) == null);

    try saveLastExportDir(io, state_path, root);
    const loaded = (try loadLastExportDir(io, gpa, state_path)).?;
    defer gpa.free(loaded);
    try std.testing.expectEqualStrings(root, loaded);

    // A folder that no longer exists is not offered.
    const gone = try std.fs.path.join(gpa, &.{ root, "deleted" });
    defer gpa.free(gone);
    try saveLastExportDir(io, state_path, gone);
    try std.testing.expect((try loadLastExportDir(io, gpa, state_path)) == null);

    try std.testing.expectError(error.InvalidOutputPath, saveLastExportDir(io, state_path, "relative/dir"));
}

test "viridisColor matches the shader endpoints" {
    const lo = viridisColor(0.0);
    try std.testing.expectEqual(@as(u8, 68), lo.r);
    try std.testing.expectEqual(@as(u8, 1), lo.g);
    try std.testing.expectEqual(@as(u8, 84), lo.b);
    const hi = viridisColor(1.0);
    try std.testing.expectEqual(@as(u8, 253), hi.r);
    try std.testing.expectEqual(@as(u8, 231), hi.g);
    try std.testing.expectEqual(@as(u8, 37), hi.b);
    const nan = viridisColor(std.math.nan(f32));
    try std.testing.expectEqual(lo.r, nan.r);
}

test "buildSvgPrimitivesAlloc projects triangles, lines, and points per representation" {
    const gpa = std.testing.allocator;
    var mesh: soa.SoaMesh = .{};
    defer mesh.deinit(gpa);
    // Triangle 0-1-2, separate line 3-4, vertex cell 5.
    const verts = [_]soa.Vertex{
        .{ .x = -0.5, .y = -0.5, .z = 0.5, .scalar = 0.0 },
        .{ .x = 0.5, .y = -0.5, .z = 0.5, .scalar = 1.0 },
        .{ .x = 0.0, .y = 0.5, .z = 0.5, .scalar = 2.0 },
        .{ .x = -0.8, .y = 0.8, .z = 0.5, .scalar = 0.0 },
        .{ .x = 0.8, .y = 0.8, .z = 0.5, .scalar = 2.0 },
        .{ .x = 0.0, .y = 0.0, .z = 0.5, .scalar = 1.0 },
    };
    for (verts) |v| try mesh.appendVertex(gpa, v);
    try mesh.appendCell(gpa, .triangle, &.{ 0, 1, 2 });
    try mesh.appendCell(gpa, .line, &.{ 3, 4 });
    try mesh.appendCell(gpa, .vertex, &.{5});

    // Identity view-projection: NDC = world coordinates.
    const identity = [16]f32{ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 };
    const range: soa.ScalarRange = .{ .min = 0.0, .max = 2.0 };

    const auto_prims = (try buildSvgPrimitivesAlloc(gpa, &mesh, identity, 100, 100, .{ .representation = .auto, .scalar_range = range }, null)).?;
    defer gpa.free(auto_prims);
    var polys: usize = 0;
    var lines: usize = 0;
    var circles: usize = 0;
    for (auto_prims) |p| switch (p) {
        .polygon => polys += 1,
        .line => lines += 1,
        .circle => circles += 1,
    };
    try std.testing.expectEqual(@as(usize, 1), polys);
    try std.testing.expectEqual(@as(usize, 1), lines);
    try std.testing.expectEqual(@as(usize, 1), circles);

    const wire = (try buildSvgPrimitivesAlloc(gpa, &mesh, identity, 100, 100, .{ .representation = .wireframe, .scalar_range = range }, null)).?;
    defer gpa.free(wire);
    try std.testing.expectEqual(@as(usize, 4), wire.len); // 3 triangle edges + 1 line
    for (wire) |p| try std.testing.expect(p == .line);

    const pts = (try buildSvgPrimitivesAlloc(gpa, &mesh, identity, 100, 100, .{ .representation = .points, .scalar_range = range }, null)).?;
    defer gpa.free(pts);
    try std.testing.expectEqual(@as(usize, 6), pts.len);
    // Pixel mapping: NDC (0, 0) is the canvas center.
    try std.testing.expectApproxEqAbs(@as(f32, 50.0), pts[5].circle.cx, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 50.0), pts[5].circle.cy, 1e-3);
    // Scalar 0 maps to the low Viridis end.
    try std.testing.expectEqual(viridisColor(0.0).r, pts[0].circle.fill.r);

    const flat = (try buildSvgPrimitivesAlloc(gpa, &mesh, identity, 100, 100, .{
        .representation = .points,
        .color_by_scalar = false,
        .default_color = svg_writer.Color.black,
    }, null)).?;
    defer gpa.free(flat);
    try std.testing.expectEqual(@as(u8, 0), flat[2].circle.fill.r);

    // Budget: auto has 3 candidates (1 triangle + 1 line + 1 vertex cell).
    const at_limit = (try buildSvgPrimitivesAlloc(gpa, &mesh, identity, 100, 100, .{ .scalar_range = range }, 3)).?;
    defer gpa.free(at_limit);
    try std.testing.expectEqual(@as(usize, 3), at_limit.len);
    try std.testing.expect((try buildSvgPrimitivesAlloc(gpa, &mesh, identity, 100, 100, .{ .scalar_range = range }, 2)) == null);
    // Points mode counts every vertex.
    try std.testing.expect((try buildSvgPrimitivesAlloc(gpa, &mesh, identity, 100, 100, .{ .representation = .points }, 5)) == null);
}

test "effectiveHud combines show_hud with each ExportHudOptions field" {
    for ([_]bool{ false, true }) |show_hud| {
        for ([_]bool{ false, true }) |colorbar| {
            for ([_]bool{ false, true }) |gizmo| {
                for ([_]bool{ false, true }) |info| {
                    const cfg: ExportConfig = .{ .show_hud = show_hud, .hud = .{ .colorbar = colorbar, .gizmo = gizmo, .info = info } };
                    const eff = effectiveHud(cfg);
                    try std.testing.expectEqual(show_hud and colorbar, eff.colorbar);
                    try std.testing.expectEqual(show_hud and gizmo, eff.gizmo);
                    try std.testing.expectEqual(show_hud and info, eff.info);
                    try std.testing.expectEqual(show_hud and (colorbar or gizmo or info), rasterHudVisible(eff));
                }
            }
        }
    }
    // Defaults keep every element.
    const def = effectiveHud(.{});
    try std.testing.expect(def.colorbar and def.gizmo and def.info);
}

test "all 8 ExportHudOptions combinations control the SVG colorbar and info text" {
    const gpa = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const stops = viridisColorStops();
    const range: soa.ScalarRange = .{ .min = 0.0, .max = 1.0 };
    const bg = [3]f32{ 0.1, 0.1, 0.1 };
    const tri = [_][2]f32{ .{ 10, 10 }, .{ 50, 10 }, .{ 30, 40 } };
    const prims = [_]svg_writer.Primitive{.{ .polygon = svg_writer.Polygon.init(&tri, 0.5, svg_writer.Color.white, null) }};

    for ([_]bool{ false, true }) |show_hud| {
        for ([_]bool{ false, true }) |colorbar| {
            for ([_]bool{ false, true }) |info| {
                var outputs: [2][]const u8 = undefined;
                var anim_outputs: [2][]const u8 = undefined;
                for ([_]bool{ false, true }, 0..) |gizmo, gi| {
                    const cfg: ExportConfig = .{
                        .width = 96,
                        .height = 64,
                        .show_hud = show_hud,
                        .hud = .{ .colorbar = colorbar, .gizmo = gizmo, .info = info },
                    };
                    const hud = try svgInfoHudAlloc(arena, cfg, bg, "dataset-label", 2, 5, 0.25, false, false);
                    const opts = svgOptionsFor(cfg, bg, &stops, range);

                    var still = try svg_writer.encodeSvgAlloc(gpa, .{ .primitives = &prims, .hud = hud }, opts);
                    defer still.deinit(gpa);
                    outputs[gi] = try arena.dupe(u8, still.bytes);

                    const frames = [_]svg_writer.SvgFrame{
                        .{ .primitives = &prims, .hud = hud },
                        .{ .primitives = &prims, .hud = hud },
                    };
                    var anim = try svg_writer.encodeAnimatedSvgAlloc(gpa, &frames, .{ .base = opts });
                    defer anim.deinit(gpa);
                    anim_outputs[gi] = try arena.dupe(u8, anim.bytes);

                    const want_cb = show_hud and colorbar;
                    const want_info = show_hud and info;
                    for ([_][]const u8{ still.bytes, anim.bytes }) |svg| {
                        try std.testing.expectEqual(want_cb, std.mem.indexOf(u8, svg, "<linearGradient ") != null);
                        try std.testing.expectEqual(want_cb, std.mem.indexOf(u8, svg, "class=\"zvr-colorbar\"") != null);
                        try std.testing.expectEqual(want_info, std.mem.indexOf(u8, svg, "dataset-label") != null);
                        try std.testing.expectEqual(want_info, std.mem.indexOf(u8, svg, "step 3/5") != null);
                        try std.testing.expect(std.mem.indexOf(u8, svg, "<polygon ") != null);
                    }
                }
                // The SVG has no gizmo: toggling it leaves the output unchanged.
                try std.testing.expectEqualSlices(u8, outputs[0], outputs[1]);
                try std.testing.expectEqualSlices(u8, anim_outputs[0], anim_outputs[1]);
            }
        }
    }
}

test "svgLightDirection follows the camera axes of a perspective view-projection" {
    const cam: camera.OrbitCamera = .{};
    const basis = cam.basisVectors();
    const light = svgLightDirection(cam.viewProjMatrix(1.5)).?;
    const l = svg_light_camera;
    var want: [3]f32 = undefined;
    for (0..3) |k| want[k] = l[0] * basis.right[k] + l[1] * basis.up[k] - l[2] * basis.forward[k];
    const want_n = vec3Normalize(want).?;
    for (0..3) |k| try std.testing.expectApproxEqAbs(want_n[k], light[k], 1e-3);

    // A matrix without axes gives no light (fills stay unshaded).
    try std.testing.expect(svgLightDirection(@splat(0.0)) == null);
}

test "buildSvgPrimitivesAlloc shades polygon fills by face orientation and keeps lines flat" {
    const gpa = std.testing.allocator;
    var mesh: soa.SoaMesh = .{};
    defer mesh.deinit(gpa);
    // Triangle 0-1-2 faces the camera, triangle 3-4-5 is tilted, line 6-7.
    const verts = [_]soa.Vertex{
        .{ .x = -0.5, .y = -0.5, .z = 0.5 },
        .{ .x = 0.5, .y = -0.5, .z = 0.5 },
        .{ .x = 0.0, .y = 0.5, .z = 0.5 },
        .{ .x = -0.5, .y = -0.5, .z = 0.2 },
        .{ .x = 0.5, .y = -0.5, .z = 0.2 },
        .{ .x = 0.0, .y = 0.5, .z = 0.8 },
        .{ .x = -0.8, .y = 0.8, .z = 0.5 },
        .{ .x = 0.8, .y = 0.8, .z = 0.5 },
    };
    for (verts) |v| try mesh.appendVertex(gpa, v);
    try mesh.appendCell(gpa, .triangle, &.{ 0, 1, 2 });
    try mesh.appendCell(gpa, .triangle, &.{ 3, 4, 5 });
    try mesh.appendCell(gpa, .line, &.{ 6, 7 });

    const identity = [16]f32{ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 };
    const base: svg_writer.Color = .{ .r = 200, .g = 200, .b = 200, .a = 180 };
    const style: SvgMeshStyle = .{ .representation = .surface, .color_by_scalar = false, .default_color = base };

    const prims = (try buildSvgPrimitivesAlloc(gpa, &mesh, identity, 100, 100, style, null)).?;
    defer gpa.free(prims);

    var fills: [2]f32 = undefined;
    var poly_count: usize = 0;
    var line_count: usize = 0;
    for (prims) |p| switch (p) {
        .polygon => |poly| {
            try std.testing.expect(poly.fill.r <= base.r);
            try std.testing.expectEqual(poly.fill.r, poly.fill.g);
            try std.testing.expectEqual(base.a, poly.fill.a);
            fills[poly_count] = @floatFromInt(poly.fill.r);
            poly_count += 1;
        },
        .line => |ln| {
            try std.testing.expectEqual(base, ln.color);
            line_count += 1;
        },
        .circle => return error.TestUnexpectedResult,
    };
    try std.testing.expectEqual(@as(usize, 2), poly_count);
    try std.testing.expectEqual(@as(usize, 1), line_count);

    const mean = (fills[0] + fills[1]) * 0.5;
    const variance = ((fills[0] - mean) * (fills[0] - mean) + (fills[1] - mean) * (fills[1] - mean)) * 0.5;
    try std.testing.expect(variance > 0.0);
    // Ambient keeps every face visible.
    for (fills) |f| try std.testing.expect(f >= @as(f32, @floatFromInt(base.r)) * svg_light_ambient - 1.0);

    // Shading off keeps the flat color.
    var flat_style = style;
    flat_style.face_shading = false;
    const flat = (try buildSvgPrimitivesAlloc(gpa, &mesh, identity, 100, 100, flat_style, null)).?;
    defer gpa.free(flat);
    for (flat) |p| switch (p) {
        .polygon => |poly| try std.testing.expectEqual(base, poly.fill),
        else => {},
    };

    // Degenerate and non-finite faces keep the base color.
    const light = svgLightDirection(identity).?;
    const collinear = [3][3]f32{ .{ 0, 0, 0 }, .{ 1, 1, 1 }, .{ 2, 2, 2 } };
    try std.testing.expectEqual(base, shadeFaceColor(base, collinear, light));
    const nan_face = [3][3]f32{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, std.math.nan(f32), 0 } };
    try std.testing.expectEqual(base, shadeFaceColor(base, nan_face, light));
}

test "MeshCache projects the requested scalar per step and keeps the default for a missing field" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const tmp_dir = "/tmp/zvr-video-exporter-scalar-test";
    std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};
    try std.Io.Dir.cwd().createDirPath(io, tmp_dir);

    const vtk_path = tmp_dir ++ "/tet.vtk";
    const vtk_content =
        \\# vtk DataFile Version 3.0
        \\tet
        \\ASCII
        \\DATASET UNSTRUCTURED_GRID
        \\POINTS 4 float
        \\0 0 0
        \\2 0 0
        \\0 2 0
        \\0 0 2
        \\CELLS 1 5
        \\4 0 1 2 3
        \\CELL_TYPES 1
        \\10
        \\CELL_DATA 1
        \\SCALARS pressure float 1
        \\LOOKUP_TABLE default
        \\7.5
        \\POINT_DATA 4
        \\SCALARS temp float 1
        \\LOOKUP_TABLE default
        \\1 2 3 4
        \\
    ;
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = vtk_path, .data = vtk_content });

    var seq = try dataset_sequence.DatasetSequence.open(io, gpa, vtk_path);
    defer seq.deinit();

    // Spec: every vertex of the single cell receives the cell value.
    {
        var cache = MeshCache{ .gpa = gpa, .scalar_spec = "cell:pressure" };
        defer cache.deinit();
        try cache.ensureStepLoaded(io, &seq, 0);
        try std.testing.expect(cache.active_field != null);
        try std.testing.expectApproxEqAbs(@as(f32, 7.5), cache.scalar_range.min, 1e-6);
        try std.testing.expectApproxEqAbs(@as(f32, 7.5), cache.scalar_range.max, 1e-6);
        for (cache.mesh.?.scalars()) |v| try std.testing.expectApproxEqAbs(@as(f32, 7.5), v, 1e-6);
    }
    // Unknown spec / out-of-range index: the parser's default `Vertex.scalar` (temp 1..4).
    {
        var cache = MeshCache{ .gpa = gpa, .scalar_spec = "cell:no_such_field" };
        defer cache.deinit();
        try cache.ensureStepLoaded(io, &seq, 0);
        try std.testing.expect(cache.active_field == null);
        try std.testing.expectApproxEqAbs(@as(f32, 1.0), cache.scalar_range.min, 1e-6);
        try std.testing.expectApproxEqAbs(@as(f32, 4.0), cache.scalar_range.max, 1e-6);
    }
    {
        var cache = MeshCache{ .gpa = gpa, .scalar_idx = 99 };
        defer cache.deinit();
        try cache.ensureStepLoaded(io, &seq, 0);
        try std.testing.expect(cache.active_field == null);
        try std.testing.expectApproxEqAbs(@as(f32, 4.0), cache.scalar_range.max, 1e-6);
    }
}

test "013 FR-025: the SVG HUD shows a Float32 VTU time as written (t = 0.1) on llvmpipe" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    const dir = "/tmp/zvr-video-exporter-013-fr025-svg-test";
    const cwd = std.Io.Dir.cwd();
    cwd.deleteTree(io, dir) catch {};
    defer cwd.deleteTree(io, dir) catch {};
    try cwd.createDirPath(io, dir ++ "/seq");
    for ([_]f64{ 0.1, 0.2 }, 0..) |t, k| {
        const xml = try dataset_sequence.test013TimeVtuAlloc(gpa, "Float32", t);
        defer gpa.free(xml);
        var name_buf: [96]u8 = undefined;
        try cwd.writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&name_buf, dir ++ "/seq/s_{d}.vtu", .{k + 1}), .data = xml });
    }
    var seq = try dataset_sequence.DatasetSequence.open(io, gpa, dir ++ "/seq");
    defer seq.deinit();
    try seq.scanTimeSources(io);
    const tv = seq.findTimeAxis("TimeValue") orelse return error.TestUnexpectedResult;

    var vk = try vk_context.VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = true,
        .prefer_software = true,
        .width = 128,
        .height = 96,
    });
    defer vk.deinit();
    const font_bytes: []const u8 = @embedFile("gen_interface_jp_ttf");
    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, font_bytes, 512);
    defer overlay.deinit();

    const path = dir ++ "/t.svg";
    var res = try exportMedia(io, gpa, &seq, &vk, &overlay, path, .{ .width = 64, .height = 64, .fps = 10, .format = .svg, .time_axis_id = tv }, null);
    defer res.deinit(gpa);
    try std.testing.expectEqual(@as(u32, 0), vk.validationErrorCount());
    const bytes = try cwd.readFileAlloc(io, path, gpa, .limited(4 * 1024 * 1024));
    defer gpa.free(bytes);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "step 1/2  t = 0.1<") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "0.10000000149011612") == null);
}

test "013 FR-025: the SVG HUD shows a NaN VTU time as written (t = nan, not t = 0) on llvmpipe" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    const dir = "/tmp/zvr-video-exporter-013-fr025-nan-svg-test";
    const cwd = std.Io.Dir.cwd();
    cwd.deleteTree(io, dir) catch {};
    defer cwd.deleteTree(io, dir) catch {};
    try cwd.createDirPath(io, dir ++ "/seq");
    for ([_]f64{ std.math.nan(f64), 0.2 }, 0..) |t, k| {
        const xml = try dataset_sequence.test013TimeVtuAlloc(gpa, "Float64", t);
        defer gpa.free(xml);
        var name_buf: [96]u8 = undefined;
        try cwd.writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&name_buf, dir ++ "/seq/s_{d}.vtu", .{k + 1}), .data = xml });
    }
    var seq = try dataset_sequence.DatasetSequence.open(io, gpa, dir ++ "/seq");
    defer seq.deinit();
    try seq.scanTimeSources(io);
    const tv = seq.findTimeAxis("TimeValue") orelse return error.TestUnexpectedResult;

    var vk = try vk_context.VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = true,
        .prefer_software = true,
        .width = 128,
        .height = 96,
    });
    defer vk.deinit();
    const font_bytes: []const u8 = @embedFile("gen_interface_jp_ttf");
    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, font_bytes, 512);
    defer overlay.deinit();

    const path = dir ++ "/t.svg";
    var res = try exportMedia(io, gpa, &seq, &vk, &overlay, path, .{ .width = 64, .height = 64, .fps = 10, .format = .svg, .time_axis_id = tv }, null);
    defer res.deinit(gpa);
    try std.testing.expectEqual(@as(u32, 0), vk.validationErrorCount());
    const bytes = try cwd.readFileAlloc(io, path, gpa, .limited(4 * 1024 * 1024));
    defer gpa.free(bytes);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "step 1/2  t = nan<") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "step 1/2  t = 0<") == null);
}

test "013 FR-025: a PNG export of two layers with NaN VTU times hands nan, not 0, to the rows of the comparison summary on llvmpipe" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    const ui_state = @import("ui").ui_state;
    const dir = "/tmp/zvr-video-exporter-013-fr025-nan-layers-test";
    const cwd = std.Io.Dir.cwd();
    cwd.deleteTree(io, dir) catch {};
    defer cwd.deleteTree(io, dir) catch {};
    try cwd.createDirPath(io, dir ++ "/seq");
    for ([_]f64{ std.math.nan(f64), 0.2 }, 0..) |t, k| {
        const xml = try dataset_sequence.test013TimeVtuAlloc(gpa, "Float64", t);
        defer gpa.free(xml);
        var name_buf: [96]u8 = undefined;
        try cwd.writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&name_buf, dir ++ "/seq/s_{d}.vtu", .{k + 1}), .data = xml });
    }
    var lm: layer_manager.LayerManager = .{};
    defer lm.deinit(gpa);
    for (0..2) |_| _ = try lm.addFromPaths(io, gpa, &.{dir ++ "/seq"}, null);
    for (lm.layers.items) |*layer| {
        try layer.seq.scanTimeSources(io);
        try layer.seq.selectTimeAxis(layer.seq.findTimeAxis("TimeValue") orelse return error.TestUnexpectedResult);
    }
    lm.comparison.show_compare_hud = true;

    var vk = try vk_context.VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = true,
        .prefer_software = true,
        .width = 128,
        .height = 96,
    });
    defer vk.deinit();
    const font_bytes: []const u8 = @embedFile("gen_interface_jp_ttf");
    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, font_bytes, 512);
    defer overlay.deinit();

    var res = try exportMedia(io, gpa, &lm.layers.items[0].seq, &vk, &overlay, dir ++ "/t.png", .{ .width = 96, .height = 64, .fps = 10, .format = .png, .layers = &lm }, null);
    defer res.deinit(gpa);
    try std.testing.expectEqual(@as(u32, 0), vk.validationErrorCount());
    // `renderLayeredFrame` builds the summary rows from these stats; with no
    // scalar a row reads 「頂点 1  t=nan」 (`emitExportCompareSummaryCard`).
    for (lm.layers.items) |*layer| {
        try std.testing.expect(!layer.stats.has_scalar);
        var buf: [40]u8 = undefined;
        try std.testing.expectEqualStrings("nan", ui_state.stepTimeText(&buf, layer.stats.step_time, layer.stats.step_time_float32));
    }
}

test "013 FR-025: MeshCache keeps step_time_float32 of a Float32 VTU step on the TimeValue axis, for the export HUD" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    const dir = "/tmp/zvr-video-exporter-013-fr025-test";
    const cwd = std.Io.Dir.cwd();
    cwd.deleteTree(io, dir) catch {};
    defer cwd.deleteTree(io, dir) catch {};
    try cwd.createDirPath(io, dir);
    for ([_]f64{ 0.1, 0.2 }, 0..) |t, k| {
        const xml = try dataset_sequence.test013TimeVtuAlloc(gpa, "Float32", t);
        defer gpa.free(xml);
        var name_buf: [96]u8 = undefined;
        try cwd.writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&name_buf, dir ++ "/s_{d}.vtu", .{k + 1}), .data = xml });
    }
    var seq = try dataset_sequence.DatasetSequence.open(io, gpa, dir);
    defer seq.deinit();
    try seq.scanTimeSources(io);
    {
        var cache = MeshCache{ .gpa = gpa };
        defer cache.deinit();
        try cache.ensureStepLoaded(io, &seq, 0);
        try std.testing.expect(!cache.step_time_float32);
    }
    try seq.selectTimeAxis(seq.findTimeAxis("TimeValue") orelse return error.TestUnexpectedResult);
    var cache = MeshCache{ .gpa = gpa };
    defer cache.deinit();
    try cache.ensureStepLoaded(io, &seq, 0);
    try std.testing.expect(cache.step_time_float32);
    try std.testing.expectEqual(@as(f64, @as(f32, 0.1)), cache.step_time);
}

test "T107 MeshCache.bbox is the bounds of the loaded mesh after the scalar is applied" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const tmp_dir = "/tmp/zvr-video-exporter-t107-bbox-test";
    std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};
    try std.Io.Dir.cwd().createDirPath(io, tmp_dir);

    const vtk_path = tmp_dir ++ "/tet.vtk";
    const vtk_content =
        \\# vtk DataFile Version 3.0
        \\tet
        \\ASCII
        \\DATASET UNSTRUCTURED_GRID
        \\POINTS 4 float
        \\-1.5 0.25 3
        \\2 -0.75 0
        \\0 2 -4.5
        \\0.125 0 2
        \\CELLS 1 5
        \\4 0 1 2 3
        \\CELL_TYPES 1
        \\10
        \\CELL_DATA 1
        \\SCALARS pressure float 1
        \\LOOKUP_TABLE default
        \\7.5
        \\
    ;
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = vtk_path, .data = vtk_content });

    var seq = try dataset_sequence.DatasetSequence.open(io, gpa, vtk_path);
    defer seq.deinit();

    // The slice path hands `self.bbox` to `setSlotGuideBBox` (FR-014); it must be
    // the same range `computeBoundingBox` gives for the mesh kept in the cache.
    var cache = MeshCache{ .gpa = gpa, .scalar_spec = "cell:pressure" };
    defer cache.deinit();
    try cache.ensureStepLoaded(io, &seq, 0);
    try std.testing.expect(cache.active_field != null);
    const want = cache.mesh.?.computeBoundingBox();
    for (0..3) |k| {
        try std.testing.expectEqual(@as(u32, @bitCast(want.min[k])), @as(u32, @bitCast(cache.bbox.min[k])));
        try std.testing.expectEqual(@as(u32, @bitCast(want.max[k])), @as(u32, @bitCast(cache.bbox.max[k])));
    }
    try std.testing.expectEqual(@as(f32, -1.5), cache.bbox.min[0]);
    try std.testing.expectEqual(@as(f32, -4.5), cache.bbox.min[2]);
    try std.testing.expectEqual(@as(f32, 3.0), cache.bbox.max[2]);
}

test "exportMedia writes JPG, SVG, APNG, GIF, Animated SVG, and WebM-or-fallback on llvmpipe" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const tmp_dir = "/tmp/zvr-video-exporter-formats-test";
    std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};
    try std.Io.Dir.cwd().createDirPath(io, tmp_dir);

    const vtk_path = tmp_dir ++ "/tri.vtk";
    const vtk_content =
        \\# vtk DataFile Version 3.0
        \\Test triangle
        \\ASCII
        \\DATASET POLYDATA
        \\POINTS 3 float
        \\-1 -1 0
        \\1 -1 0
        \\0 1 0
        \\POLYGONS 1 4
        \\3 0 1 2
        \\POINT_DATA 3
        \\SCALARS val float 1
        \\LOOKUP_TABLE default
        \\0 1 2
        \\
    ;
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = vtk_path, .data = vtk_content });

    var seq = try dataset_sequence.DatasetSequence.open(io, gpa, vtk_path);
    defer seq.deinit();

    var vk = try vk_context.VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = true,
        .prefer_software = true,
        .width = 128,
        .height = 96,
    });
    defer vk.deinit();

    const font_bytes: []const u8 = @embedFile("gen_interface_jp_ttf");
    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, font_bytes, 512);
    defer overlay.deinit();

    const Case = struct {
        path: []const u8,
        cfg: ExportConfig,
        format: ExportFormat,
        magic: []const u8,
    };
    const anim: ExportConfig = .{ .width = 64, .height = 64, .fps = 10, .frame_count = 3, .mode = .turntable };
    var anim_hybrid = anim;
    anim_hybrid.svg_mode = .hybrid;
    const cases = [_]Case{
        .{ .path = tmp_dir ++ "/snap.jpg", .cfg = .{ .width = 64, .height = 64, .jpeg_quality = 75 }, .format = .jpg, .magic = &.{ 0xFF, 0xD8 } },
        .{ .path = tmp_dir ++ "/snap.svg", .cfg = .{ .width = 64, .height = 64 }, .format = .svg, .magic = "<" },
        .{ .path = tmp_dir ++ "/hyb.svg", .cfg = .{ .width = 64, .height = 64, .svg_mode = .hybrid, .show_hud = false }, .format = .svg, .magic = "<" },
        .{ .path = tmp_dir ++ "/turn.apng", .cfg = anim, .format = .apng, .magic = &png_writer.png_signature },
        .{ .path = tmp_dir ++ "/turn.gif", .cfg = anim, .format = .gif, .magic = "GIF89a" },
        .{ .path = tmp_dir ++ "/turn.svg", .cfg = anim, .format = .animated_svg, .magic = "<" },
        .{ .path = tmp_dir ++ "/turn_h.svg", .cfg = anim_hybrid, .format = .animated_svg, .magic = "<" },
    };
    for (cases) |c| {
        var res = try exportMedia(io, gpa, &seq, &vk, &overlay, c.path, c.cfg, null);
        defer res.deinit(gpa);
        try std.testing.expectEqual(c.format, res.actual_format);
        try std.testing.expectEqual(c.format, res.requested_format);
        try std.testing.expect(std.fs.path.isAbsolute(res.saved_full_path));
        try std.testing.expect(res.bytes_written > 0);

        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, c.path, gpa, .limited(16 * 1024 * 1024));
        defer gpa.free(bytes);
        try std.testing.expectEqual(@as(u64, bytes.len), res.bytes_written);
        try std.testing.expect(std.mem.startsWith(u8, bytes, c.magic));
    }

    // Animated SVG budget: 1 triangle per frame, limit 2 -> frames 0-1 vector, frame 2 raster.
    var budget_cfg = anim;
    budget_cfg.svg_max_vector_primitives = 2;
    var res_budget = try exportMedia(io, gpa, &seq, &vk, &overlay, tmp_dir ++ "/budget.svg", budget_cfg, null);
    defer res_budget.deinit(gpa);
    try std.testing.expectEqual(svg_writer.UsedMode.hybrid, res_budget.svg_used_mode.?);

    // Video: WebM when ffmpeg has a VP9 encoder, otherwise the PNG-sequence fallback.
    const webm_out = tmp_dir ++ "/turn.webm";
    var res_webm = try exportMedia(io, gpa, &seq, &vk, &overlay, webm_out, anim, null);
    defer res_webm.deinit(gpa);
    try std.testing.expectEqual(ExportFormat.webm, res_webm.requested_format);
    if (res_webm.actual_format == .webm) {
        try std.testing.expectEqual(VideoCodec.vp9, res_webm.codec.?);
        try std.testing.expectEqual(FallbackReason.none, res_webm.fallback_reason);
    } else {
        try std.testing.expectEqual(ExportFormat.png_sequence, res_webm.actual_format);
        try std.testing.expect(res_webm.fallback_reason != .none);
        try std.testing.expectEqualStrings(tmp_dir ++ "/turn_frames", res_webm.output_path);
    }
    try std.testing.expectEqual(@as(u32, 3), res_webm.frames_written);

    // With `.fail` and a missing executable, the error is explicit.
    var fail_cfg = anim;
    fail_cfg.ffmpeg_fallback = .fail;
    fail_cfg.ffmpeg_candidates = &.{.{ .path = "zvr-no-such-ffmpeg-binary-for-test", .source = .option }};
    try std.testing.expectError(error.FfmpegNotFound, exportMedia(io, gpa, &seq, &vk, &overlay, tmp_dir ++ "/never.mkv", fail_cfg, null));

    // A fallback names the ffmpeg it tried (`EXP-015`).
    var missing_cfg = anim;
    missing_cfg.ffmpeg_candidates = &.{.{ .path = "zvr-no-such-ffmpeg-binary-for-test", .source = .env }};
    var res_missing = try exportMedia(io, gpa, &seq, &vk, &overlay, tmp_dir ++ "/missing.mkv", missing_cfg, null);
    defer res_missing.deinit(gpa);
    try std.testing.expectEqual(FallbackReason.ffmpeg_not_found, res_missing.fallback_reason);
    try std.testing.expectEqualStrings("zvr-no-such-ffmpeg-binary-for-test", res_missing.ffmpeg.?.path);
    try std.testing.expectEqual(ffmpeg_locator.FfmpegSource.env, res_missing.ffmpeg.?.source);

    // 021 FR-003: with no ffmpeg candidate (Windows, nothing bundled or on
    // PATH), built-in formats still export; video is "ffmpeg not found" and a
    // PNG-sequence fallback names no ffmpeg (`contracts/messages.md` 2a).
    var none_cfg = anim;
    none_cfg.ffmpeg_candidates = &.{};
    var res_none_gif = try exportMedia(io, gpa, &seq, &vk, &overlay, tmp_dir ++ "/none.gif", none_cfg, null);
    defer res_none_gif.deinit(gpa);
    try std.testing.expectEqual(ExportFormat.gif, res_none_gif.actual_format);
    try std.testing.expectEqual(@as(?ffmpeg_locator.Candidate, null), res_none_gif.ffmpeg);
    var none_fail = none_cfg;
    none_fail.ffmpeg_fallback = .fail;
    try std.testing.expectError(error.FfmpegNotFound, exportMedia(io, gpa, &seq, &vk, &overlay, tmp_dir ++ "/none_fail.mp4", none_fail, null));
    var res_none_mp4 = try exportMedia(io, gpa, &seq, &vk, &overlay, tmp_dir ++ "/none.mp4", none_cfg, null);
    defer res_none_mp4.deinit(gpa);
    try std.testing.expectEqual(ExportFormat.png_sequence, res_none_mp4.actual_format);
    try std.testing.expectEqual(FallbackReason.ffmpeg_not_found, res_none_mp4.fallback_reason);
    try std.testing.expectEqual(@as(?ffmpeg_locator.Candidate, null), res_none_mp4.ffmpeg);
    try std.testing.expectEqual(@as(u32, 3), res_none_mp4.frames_written);

    try std.testing.expectEqual(@as(u32, 0), vk.validationErrorCount());
}

fn countSubstr(haystack: []const u8, needle: []const u8) usize {
    var count: usize = 0;
    var pos: usize = 0;
    while (std.mem.indexOfPos(u8, haystack, pos, needle)) |idx| {
        count += 1;
        pos = idx + needle.len;
    }
    return count;
}

test "exportMedia with cfg.layers draws every visible layer and syncs heterogeneous steps on llvmpipe" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const tmp_dir = "/tmp/zvr-video-exporter-layers-test";
    std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};
    try std.Io.Dir.cwd().createDirPath(io, tmp_dir ++ "/series");

    const tri_head =
        \\# vtk DataFile Version 3.0
        \\Layer triangle
        \\ASCII
        \\DATASET POLYDATA
        \\POINTS 3 float
        \\
    ;
    const tri_tail =
        \\POLYGONS 1 4
        \\3 0 1 2
        \\POINT_DATA 3
        \\SCALARS val float 1
        \\LOOKUP_TABLE default
        \\0 1 2
        \\
    ;
    // Static layer: one step.
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_dir ++ "/static.vtk", .data = tri_head ++ "-1 -1 0\n1 -1 0\n0 1 0\n" ++ tri_tail });
    // Series layer: three steps.
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_dir ++ "/series/step_1.vtk", .data = tri_head ++ "-1 -1 1\n1 -1 1\n0 1 1\n" ++ tri_tail });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_dir ++ "/series/step_2.vtk", .data = tri_head ++ "-1 -1 2\n1 -1 2\n0 1 2\n" ++ tri_tail });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_dir ++ "/series/step_3.vtk", .data = tri_head ++ "-1 -1 3\n1 -1 3\n0 1 3\n" ++ tri_tail });

    var lm: layer_manager.LayerManager = .{};
    defer lm.deinit(gpa);
    _ = try lm.addFromPaths(io, gpa, &.{tmp_dir ++ "/static.vtk"}, null);
    _ = try lm.addFromPaths(io, gpa, &.{tmp_dir ++ "/series"}, null);
    try std.testing.expectEqual(@as(u32, 3), lm.globalTotalSteps());
    lm.setGlobalStep(1);

    var vk = try vk_context.VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = true,
        .prefer_software = true,
        .width = 128,
        .height = 96,
    });
    defer vk.deinit();

    const font_bytes: []const u8 = @embedFile("gen_interface_jp_ttf");
    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, font_bytes, 512);
    defer overlay.deinit();

    // Vector SVG snapshot: one triangle per visible layer in one frame.
    const svg_out = tmp_dir ++ "/both.svg";
    var res_svg = try exportMedia(io, gpa, &lm.layers.items[0].seq, &vk, &overlay, svg_out, .{
        .width = 64,
        .height = 64,
        .svg_mode = .vector,
        .layers = &lm,
    }, null);
    defer res_svg.deinit(gpa);
    try std.testing.expectEqual(svg_writer.UsedMode.vector, res_svg.svg_used_mode.?);
    {
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, svg_out, gpa, .limited(16 * 1024 * 1024));
        defer gpa.free(bytes);
        try std.testing.expectEqual(@as(usize, 2), countSubstr(bytes, "<polygon "));
    }
    try std.testing.expectEqual(@as(usize, 2), vk.slotCount());
    // Timeline restored and every upload record dropped for the owner.
    try std.testing.expectEqual(@as(u32, 1), lm.global_step);
    try std.testing.expect(lm.layers.items[0].uploaded_step == null);
    try std.testing.expect(lm.layers.items[1].uploaded_step == null);

    // Hidden layers are neither projected nor drawn.
    try lm.setVisible(1, false);
    const hidden_out = tmp_dir ++ "/hidden.svg";
    var res_hidden = try exportMedia(io, gpa, &lm.layers.items[0].seq, &vk, &overlay, hidden_out, .{
        .width = 64,
        .height = 64,
        .svg_mode = .vector,
        .layers = &lm,
    }, null);
    defer res_hidden.deinit(gpa);
    {
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, hidden_out, gpa, .limited(16 * 1024 * 1024));
        defer gpa.free(bytes);
        try std.testing.expectEqual(@as(usize, 1), countSubstr(bytes, "<polygon "));
    }
    try lm.setVisible(1, true);

    // Timeseries over the global timeline (3 steps), the static layer clamped to step 0.
    const seq_out = tmp_dir ++ "/series_frames";
    var res_seq = try exportMedia(io, gpa, &lm.layers.items[0].seq, &vk, &overlay, seq_out, .{
        .width = 64,
        .height = 64,
        .mode = .timeseries,
        .frame_count = lm.globalTotalSteps(),
        .format = .png_sequence,
        .hud = .{ .colorbar = false, .gizmo = true, .info = false },
        .layers = &lm,
    }, null);
    defer res_seq.deinit(gpa);
    try std.testing.expectEqual(@as(u32, 3), res_seq.frames_written);
    try std.testing.expectEqual(ExportFormat.png_sequence, res_seq.actual_format);

    try std.testing.expectEqual(@as(u32, 0), vk.validationErrorCount());
}

test "slicePlaneFor maps the normalized position across the bounds" {
    const bbox: soa.BoundingBox = .{ .min = .{ 0.0, -2.0, 10.0 }, .max = .{ 4.0, 2.0, 10.0 } };
    const px = slicePlaneFor(bbox, .x, 0.25);
    try std.testing.expectApproxEqAbs(@as(f32, -1.0), px.d, 1e-6);
    const py = slicePlaneFor(bbox, .y, 1.0);
    try std.testing.expectApproxEqAbs(@as(f32, -2.0), py.d, 1e-6);
    // Flat on z: world position 0.
    const pz = slicePlaneFor(bbox, .z, 0.5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), pz.d, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), slicePlaneFor(.empty, .z, 0.5).d, 1e-6);
}

test "layered export HUD card shows the active layer's own counts, not the sum over layers (FR-008)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    // Layer 0: 4 points / 1 cell. Layer 1: 8 points / 2 cells.
    const small =
        \\# vtk DataFile Version 3.0
        \\tet
        \\ASCII
        \\DATASET UNSTRUCTURED_GRID
        \\POINTS 4 float
        \\0 0 0
        \\1 0 0
        \\0 1 0
        \\0 0 1
        \\CELLS 1 5
        \\4 0 1 2 3
        \\CELL_TYPES 1
        \\10
        \\
    ;
    const large =
        \\# vtk DataFile Version 3.0
        \\two tets
        \\ASCII
        \\DATASET UNSTRUCTURED_GRID
        \\POINTS 8 float
        \\0 0 0
        \\1 0 0
        \\0 1 0
        \\0 0 1
        \\3 0 0
        \\4 0 0
        \\3 1 0
        \\3 0 1
        \\CELLS 2 10
        \\4 0 1 2 3
        \\4 4 5 6 7
        \\CELL_TYPES 2
        \\10
        \\10
        \\
    ;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];

    var lm: layer_manager.LayerManager = .{};
    defer lm.deinit(gpa);
    for ([_][]const u8{ "small.vtk", "large.vtk" }, [_][]const u8{ small, large }) |name, data| {
        try tmp.dir.writeFile(io, .{ .sub_path = name, .data = data });
        const path = try std.fs.path.join(gpa, &.{ root, name });
        defer gpa.free(path);
        _ = try lm.addFromPaths(io, gpa, &.{path}, null);
    }
    try std.testing.expectEqual(@as(usize, 2), lm.visibleLayerCount());

    // Step 0 of each layer, loaded the way `exportMedia` fills its caches.
    var cache0 = MeshCache{ .gpa = gpa };
    defer cache0.deinit();
    var extra = [_]MeshCache{.{ .gpa = gpa, .slot_index = 1 }};
    defer extra[0].deinit();
    try cache0.ensureStepLoaded(io, &lm.layers.items[0].seq, 0);
    try extra[0].ensureStepLoaded(io, &lm.layers.items[1].seq, 0);

    // `layeredHudFields` reads only the layers and their caches.
    const fr = FrameRenderer{
        .io = io,
        .gpa = gpa,
        .seq = &lm.layers.items[0].seq,
        .vk = undefined,
        .overlay = undefined,
        .cache = &cache0,
        .base_cam = .{},
        .cfg = .{},
        .total_frames = 1,
        .layers = &lm,
        .extra_caches = &extra,
    };

    // Layer 0 active: 4 / 1, not 12 / 3.
    {
        const card = fr.layeredHudFields();
        try std.testing.expectEqualStrings(cache0.label, card.dataset_label);
        try std.testing.expectEqual(@as(usize, 4), card.vertex_count);
        try std.testing.expectEqual(@as(usize, 1), card.cell_count);
    }
    // Layer 1 active: its own 8 / 2.
    try lm.setActive(1);
    {
        const card = fr.layeredHudFields();
        try std.testing.expectEqualStrings(extra[0].label, card.dataset_label);
        try std.testing.expectEqual(@as(usize, 8), card.vertex_count);
        try std.testing.expectEqual(@as(usize, 2), card.cell_count);
    }
}

// ---------------------------------------------------------------------------
// Progress hook (EXP-017, `contracts/export-progress.md` 1.2)
// ---------------------------------------------------------------------------

/// Records every `ProgressHook` call and when it happened.
const ProgressRecorder = struct {
    io: std.Io,
    gpa: std.mem.Allocator,
    reports: std.ArrayList(ExportProgress) = .empty,
    /// `.awake` clock, one per report.
    times_ns: std.ArrayList(i96) = .empty,
    out_of_memory: bool = false,

    fn deinit(self: *ProgressRecorder) void {
        self.reports.deinit(self.gpa);
        self.times_ns.deinit(self.gpa);
    }

    fn hook(self: *ProgressRecorder) ProgressHook {
        return .{ .ctx = self, .func = record };
    }

    fn clear(self: *ProgressRecorder) void {
        self.reports.clearRetainingCapacity();
        self.times_ns.clearRetainingCapacity();
    }

    fn record(ctx: *anyopaque, progress: ExportProgress) void {
        const self: *ProgressRecorder = @ptrCast(@alignCast(ctx));
        const now = std.Io.Clock.Timestamp.now(self.io, .awake).raw.nanoseconds;
        self.reports.append(self.gpa, progress) catch {
            self.out_of_memory = true;
            return;
        };
        self.times_ns.append(self.gpa, now) catch {
            self.out_of_memory = true;
        };
    }
};

/// Checks the reports of one `exportMedia` call against
/// `contracts/export-progress.md` 1.2 and `data-model.md` 1.1, and returns the
/// number of attempts (a PNG-sequence retry starts a new one from `{0, total, frames}`).
///
/// - Each attempt starts with `{0, total, frames}`.
/// - Then `{k, total, frames}` for every handed frame `k`, in order, without gaps.
/// - The last hand-off may report `{total, total, frames}` before
///   `{total, total, finishing}`, or go to `finishing` directly.
/// - A repeat of the previous report (a call while waiting) is allowed anywhere.
/// - The last report is `{total, total, finishing}`.
fn expectProgressReports(reports: []const ExportProgress, total: u32) !u32 {
    return checkProgressReports(reports, total, true);
}

/// `expectProgressReports`; `explain` prints why the reports were rejected.
fn checkProgressReports(reports: []const ExportProgress, total: u32, explain: bool) !u32 {
    if (reports.len == 0) {
        if (explain) std.debug.print("progress hook was never called; expected {{0, {d}, frames}} first\n", .{total});
        return error.TestExpectedProgressReports;
    }
    const start: ExportProgress = .{ .frames_done = 0, .frames_total = total, .stage = .frames };
    const done: ExportProgress = .{ .frames_done = total, .frames_total = total, .stage = .finishing };
    var attempts: u32 = 0;
    var prev: ?ExportProgress = null;
    for (reports, 0..) |r, i| {
        const ok = blk: {
            if (r.frames_total != total) break :blk false;
            if (r.stage == .finishing and r.frames_done != r.frames_total) break :blk false;
            const p = prev orelse {
                if (!std.meta.eql(r, start)) break :blk false;
                attempts += 1;
                break :blk true;
            };
            if (std.meta.eql(r, p)) break :blk true;
            // Retry: back to the start after frames were handed or the file was finishing.
            if (std.meta.eql(r, start)) {
                attempts += 1;
                break :blk true;
            }
            if (p.stage != .frames) break :blk false;
            if (r.stage == .frames) break :blk r.frames_done == p.frames_done + 1;
            // `finishing` after the last hand-off, with or without `{total, total, frames}`.
            break :blk p.frames_done == total or p.frames_done + 1 == total;
        };
        if (!ok) {
            if (explain) {
                std.debug.print("progress report #{d} {{{d}, {d}, {t}}} does not follow ", .{ i, r.frames_done, r.frames_total, r.stage });
                if (prev) |p| {
                    std.debug.print("{{{d}, {d}, {t}}} (total {d})\n", .{ p.frames_done, p.frames_total, p.stage, total });
                } else {
                    std.debug.print("the start; expected {{0, {d}, frames}}\n", .{total});
                }
            }
            return error.TestUnexpectedProgressReport;
        }
        prev = r;
    }
    if (!std.meta.eql(prev.?, done)) {
        if (explain) std.debug.print("last progress report is {{{d}, {d}, {t}}}; expected {{{d}, {d}, finishing}}\n", .{ prev.?.frames_done, prev.?.frames_total, prev.?.stage, total, total });
        return error.TestUnexpectedProgressReport;
    }
    return attempts;
}

test "expectProgressReports accepts the contract order and rejects gaps, decreases, and early finishing" {
    const P = ExportProgress;
    const f = ExportStage.frames;
    const fin = ExportStage.finishing;
    // Last hand-off reported as frames, then finishing; repeats while waiting.
    try std.testing.expectEqual(@as(u32, 1), try expectProgressReports(&[_]P{
        .{ .frames_done = 0, .frames_total = 2, .stage = f },
        .{ .frames_done = 0, .frames_total = 2, .stage = f },
        .{ .frames_done = 1, .frames_total = 2, .stage = f },
        .{ .frames_done = 2, .frames_total = 2, .stage = f },
        .{ .frames_done = 2, .frames_total = 2, .stage = fin },
        .{ .frames_done = 2, .frames_total = 2, .stage = fin },
    }, 2));
    // Last hand-off reported as finishing directly; one retry.
    try std.testing.expectEqual(@as(u32, 2), try expectProgressReports(&[_]P{
        .{ .frames_done = 0, .frames_total = 2, .stage = f },
        .{ .frames_done = 1, .frames_total = 2, .stage = f },
        .{ .frames_done = 0, .frames_total = 2, .stage = f },
        .{ .frames_done = 1, .frames_total = 2, .stage = f },
        .{ .frames_done = 2, .frames_total = 2, .stage = fin },
    }, 2));
    const bad = [_][]const P{
        &.{},
        // Does not start at 0.
        &.{ .{ .frames_done = 1, .frames_total = 1, .stage = f }, .{ .frames_done = 1, .frames_total = 1, .stage = fin } },
        // Skips a count.
        &.{ .{ .frames_done = 0, .frames_total = 3, .stage = f }, .{ .frames_done = 2, .frames_total = 3, .stage = f }, .{ .frames_done = 3, .frames_total = 3, .stage = fin } },
        // Decreases without going back to 0.
        &.{ .{ .frames_done = 0, .frames_total = 3, .stage = f }, .{ .frames_done = 1, .frames_total = 3, .stage = f }, .{ .frames_done = 2, .frames_total = 3, .stage = f }, .{ .frames_done = 1, .frames_total = 3, .stage = f } },
        // Finishing before the last frame.
        &.{ .{ .frames_done = 0, .frames_total = 2, .stage = f }, .{ .frames_done = 1, .frames_total = 2, .stage = fin } },
        // Never finishes.
        &.{ .{ .frames_done = 0, .frames_total = 1, .stage = f }, .{ .frames_done = 1, .frames_total = 1, .stage = f } },
        // Wrong total.
        &.{ .{ .frames_done = 0, .frames_total = 2, .stage = f }, .{ .frames_done = 1, .frames_total = 2, .stage = f }, .{ .frames_done = 2, .frames_total = 2, .stage = fin } },
    };
    const totals = [_]u32{ 1, 1, 3, 3, 2, 1, 1 };
    for (bad, totals) |reports, total| {
        if (checkProgressReports(reports, total, false)) |_| {
            return error.TestExpectedRejection;
        } else |_| {}
    }
}

/// Writes an executable `/bin/sh` script that answers `-encoders` like an
/// ffmpeg with the SVT-AV1, VP9, and x264 encoders and runs `encode_body` for
/// an encode, with `$out` set to the output path (the last argument).
pub fn writeFakeFfmpeg(io: std.Io, path: []const u8, comptime encode_body: []const u8) !void {
    const script =
        \\#!/bin/sh
        \\case "$*" in
        \\  *-encoders*)
        \\    echo ' V....D libsvtav1 SVT-AV1'
        \\    echo ' V....D libvpx-vp9 VP9'
        \\    echo ' V....D libx264 H.264'
        \\    exit 0 ;;
        \\esac
        \\for a in "$@"; do out="$a"; done
        \\
    ++ encode_body ++ "\n";
    try std.Io.Dir.cwd().writeFile(io, .{
        .sub_path = path,
        .data = script,
        .flags = .{ .permissions = .executable_file },
    });
}

/// Writes a fake ffmpeg at `path` that appends its arguments to `mark_path`
/// each time it starts (`-encoders` included) and then runs a
/// `writeFakeFfmpeg` passthrough written to `<path>.real` (012 FR-028: a
/// video whose output cannot be made starts no ffmpeg).
pub fn writeMarkingFakeFfmpeg(io: std.Io, gpa: std.mem.Allocator, path: []const u8, mark_path: []const u8) !void {
    const real = try std.fmt.allocPrint(gpa, "{s}.real", .{path});
    defer gpa.free(real);
    try writeFakeFfmpeg(io, real, fake_ffmpeg_passthrough);
    const script = try std.fmt.allocPrint(gpa, "#!/bin/sh\necho \"$*\" >> '{s}'\nexec '{s}' \"$@\"\n", .{ mark_path, real });
    defer gpa.free(script);
    try std.Io.Dir.cwd().writeFile(io, .{
        .sub_path = path,
        .data = script,
        .flags = .{ .permissions = .executable_file },
    });
}

/// Copies stdin to the output file unchanged.
const fake_ffmpeg_passthrough = "cat > \"$out\"";
/// Waits 1 s before reading (SC-008-2), then copies stdin to the output file.
const fake_ffmpeg_slow = "sleep 1\ncat > \"$out\"";
/// Creates the output file, reads part of the input, and exits with code 1.
const fake_ffmpeg_fails = ": > \"$out\"\nhead -c 100000 > /dev/null\nexit 1";

pub const progress_cube_vtk =
    \\# vtk DataFile Version 3.0
    \\Test cube
    \\ASCII
    \\DATASET UNSTRUCTURED_GRID
    \\POINTS 8 float
    \\-1 -1 -1
    \\1 -1 -1
    \\1 1 -1
    \\-1 1 -1
    \\-1 -1 1
    \\1 -1 1
    \\1 1 1
    \\-1 1 1
    \\CELLS 1 9
    \\8 0 1 2 3 4 5 6 7
    \\CELL_TYPES 1
    \\12
    \\POINT_DATA 8
    \\SCALARS val float 1
    \\LOOKUP_TABLE default
    \\0 1 2 3 4 5 6 7
    \\
;

/// Sequence, renderer, and overlay for the progress-hook tests, initialized in place.
const ProgressTestEnv = struct {
    seq: dataset_sequence.DatasetSequence,
    vk: vk_context.VkContext,
    overlay: studio_overlay.StudioOverlay,

    fn init(self: *ProgressTestEnv, io: std.Io, gpa: std.mem.Allocator, data_paths: []const []const u8) !void {
        self.seq = try dataset_sequence.DatasetSequence.openPaths(io, gpa, data_paths);
        errdefer self.seq.deinit();
        self.vk = try vk_context.VkContext.init(gpa, .{
            .enable_validation = true,
            .require_validation = true,
            .prefer_software = true,
            .width = 128,
            .height = 96,
        });
        errdefer self.vk.deinit();
        const font_bytes: []const u8 = @embedFile("gen_interface_jp_ttf");
        self.overlay = try studio_overlay.StudioOverlay.init(io, gpa, font_bytes, 512);
    }

    fn deinit(self: *ProgressTestEnv) void {
        self.overlay.deinit();
        self.vk.deinit();
        self.seq.deinit();
    }
};

test "progress hook: start, every handed frame, and finishing for every format (EXP-017)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const tmp_dir = "/tmp/zvr-video-exporter-progress-test";
    std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};
    try std.Io.Dir.cwd().createDirPath(io, tmp_dir);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_dir ++ "/cube.vtk", .data = progress_cube_vtk });

    var env: ProgressTestEnv = undefined;
    try env.init(io, gpa, &.{tmp_dir ++ "/cube.vtk"});
    defer env.deinit();

    const has_sh = builtin.os.tag == .linux;
    const fake_ffmpeg = tmp_dir ++ "/ffmpeg-pass";
    if (has_sh) try writeFakeFfmpeg(io, fake_ffmpeg, fake_ffmpeg_passthrough);

    const Case = struct { path: []const u8, cfg: ExportConfig, total: u32, format: ExportFormat, needs_sh: bool = false };
    const still: ExportConfig = .{ .width = 64, .height = 64, .mode = .snapshot };
    const anim: ExportConfig = .{ .width = 64, .height = 64, .fps = 10, .frame_count = 4, .mode = .turntable };
    var video = anim;
    video.ffmpeg_candidates = &.{.{ .path = fake_ffmpeg, .source = .option }};
    const cases = [_]Case{
        .{ .path = tmp_dir ++ "/still.png", .cfg = still, .total = 1, .format = .png },
        .{ .path = tmp_dir ++ "/still.jpg", .cfg = still, .total = 1, .format = .jpg },
        .{ .path = tmp_dir ++ "/still.ppm", .cfg = still, .total = 1, .format = .ppm },
        .{ .path = tmp_dir ++ "/still.svg", .cfg = still, .total = 1, .format = .svg },
        .{ .path = tmp_dir ++ "/anim.apng", .cfg = anim, .total = 4, .format = .apng },
        .{ .path = tmp_dir ++ "/anim.gif", .cfg = anim, .total = 4, .format = .gif },
        .{ .path = tmp_dir ++ "/anim.svg", .cfg = anim, .total = 4, .format = .animated_svg },
        .{ .path = tmp_dir ++ "/frames", .cfg = blk: {
            var c = anim;
            c.format = .png_sequence;
            break :blk c;
        }, .total = 4, .format = .png_sequence },
        .{ .path = tmp_dir ++ "/anim.mp4", .cfg = video, .total = 4, .format = .mp4, .needs_sh = true },
    };

    var rec: ProgressRecorder = .{ .io = io, .gpa = gpa };
    defer rec.deinit();
    // Every format runs; the formats whose reports break the contract are listed at the end.
    var bad_formats: u32 = 0;
    for (cases) |case| {
        if (case.needs_sh and !has_sh) continue;
        rec.clear();
        var cfg = case.cfg;
        cfg.progress = rec.hook();
        var res = try exportMedia(io, gpa, &env.seq, &env.vk, &env.overlay, case.path, cfg, null);
        defer res.deinit(gpa);
        try std.testing.expectEqual(case.format, res.actual_format);
        try std.testing.expectEqual(case.total, res.frames_written);
        try std.testing.expect(!rec.out_of_memory);
        const attempts = expectProgressReports(rec.reports.items, case.total) catch {
            std.debug.print("  ^ format {t} ({s})\n", .{ case.format, case.path });
            bad_formats += 1;
            continue;
        };
        if (attempts != 1) {
            std.debug.print("format {t} ({s}): {d} attempts; expected 1\n", .{ case.format, case.path, attempts });
            bad_formats += 1;
        }
    }
    try std.testing.expectEqual(@as(u32, 0), env.vk.validationErrorCount());
    if (bad_formats > 0) {
        std.debug.print("{d} format(s) broke the progress contract\n", .{bad_formats});
        return error.TestUnexpectedProgressReport;
    }
}

test "progress hook: calls stay under 0.5 s apart while ffmpeg waits 1 s before reading (SC-008-2)" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const tmp_dir = "/tmp/zvr-video-exporter-progress-slow-test";
    std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};
    try std.Io.Dir.cwd().createDirPath(io, tmp_dir);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_dir ++ "/cube.vtk", .data = progress_cube_vtk });
    const fake_ffmpeg = tmp_dir ++ "/ffmpeg-slow";
    try writeFakeFfmpeg(io, fake_ffmpeg, fake_ffmpeg_slow);

    var env: ProgressTestEnv = undefined;
    try env.init(io, gpa, &.{tmp_dir ++ "/cube.vtk"});
    defer env.deinit();

    var rec: ProgressRecorder = .{ .io = io, .gpa = gpa };
    defer rec.deinit();
    // 8 frames of 64x64 RGBA (128 KiB) overflow a 64 KiB pipe while ffmpeg sleeps.
    const total: u32 = 8;
    const cfg: ExportConfig = .{
        .width = 64,
        .height = 64,
        .fps = 10,
        .frame_count = total,
        .mode = .turntable,
        .ffmpeg_candidates = &.{.{ .path = fake_ffmpeg, .source = .option }},
        .progress = rec.hook(),
    };
    const t_start = std.Io.Clock.Timestamp.now(io, .awake).raw.nanoseconds;
    var res = try exportMedia(io, gpa, &env.seq, &env.vk, &env.overlay, tmp_dir ++ "/slow.mp4", cfg, null);
    defer res.deinit(gpa);
    const t_end = std.Io.Clock.Timestamp.now(io, .awake).raw.nanoseconds;

    try std.testing.expectEqual(ExportFormat.mp4, res.actual_format);
    try std.testing.expect(!rec.out_of_memory);
    _ = try expectProgressReports(rec.reports.items, total);
    // The slow ffmpeg was really waited for.
    try std.testing.expect(t_end - t_start >= std.time.ns_per_s);

    const max_gap_ns: i96 = 500 * std.time.ns_per_ms;
    var prev = t_start;
    for (rec.times_ns.items, 0..) |t, i| {
        if (t - prev > max_gap_ns) {
            std.debug.print("progress hook gap before report #{d}: {d} ms (limit 500 ms)\n", .{ i, @divTrunc(t - prev, std.time.ns_per_ms) });
            return error.TestProgressGapTooLong;
        }
        prev = t;
    }
    if (t_end - prev > max_gap_ns) {
        std.debug.print("exportMedia returned {d} ms after the last progress report (limit 500 ms)\n", .{@divTrunc(t_end - prev, std.time.ns_per_ms)});
        return error.TestProgressGapTooLong;
    }
}

/// Fields of an `ExportResult` that must not depend on `ExportConfig.progress`.
fn expectSameExportOutcome(want: ExportResult, got: ExportResult) !void {
    try std.testing.expectEqualStrings(want.output_path, got.output_path);
    try std.testing.expectEqual(want.actual_format, got.actual_format);
    try std.testing.expectEqual(want.requested_format, got.requested_format);
    try std.testing.expectEqual(want.frames_written, got.frames_written);
    try std.testing.expectEqual(want.bytes_written, got.bytes_written);
    try std.testing.expectEqual(want.codec, got.codec);
    try std.testing.expectEqual(want.encoder, got.encoder);
    try std.testing.expectEqual(want.fallback_reason, got.fallback_reason);
    try std.testing.expectEqual(want.ffmpeg == null, got.ffmpeg == null);
    if (want.ffmpeg) |f| {
        try std.testing.expectEqualStrings(f.path, got.ffmpeg.?.path);
        try std.testing.expectEqual(f.source, got.ffmpeg.?.source);
    }
}

test "progress hook: ffmpeg failing mid-way retries as a PNG sequence from 0 with the same result (EXP-017)" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const tmp_dir = "/tmp/zvr-video-exporter-progress-fail-test";
    std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};
    try std.Io.Dir.cwd().createDirPath(io, tmp_dir);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_dir ++ "/cube.vtk", .data = progress_cube_vtk });
    const fake_ffmpeg = tmp_dir ++ "/ffmpeg-fails";
    try writeFakeFfmpeg(io, fake_ffmpeg, fake_ffmpeg_fails);

    var env: ProgressTestEnv = undefined;
    try env.init(io, gpa, &.{tmp_dir ++ "/cube.vtk"});
    defer env.deinit();

    const total: u32 = 8;
    const out_path = tmp_dir ++ "/fail.mp4";
    const frames_dir = tmp_dir ++ "/fail_frames";
    var cfg: ExportConfig = .{
        .width = 64,
        .height = 64,
        .fps = 10,
        .frame_count = total,
        .mode = .turntable,
        .ffmpeg_candidates = &.{.{ .path = fake_ffmpeg, .source = .option }},
    };

    // Without a hook: the reference result.
    var want = try exportMedia(io, gpa, &env.seq, &env.vk, &env.overlay, out_path, cfg, null);
    defer want.deinit(gpa);
    try std.testing.expectEqual(ExportFormat.png_sequence, want.actual_format);
    try std.testing.expectEqual(FallbackReason.ffmpeg_failed, want.fallback_reason);
    try std.testing.expect(!pathExists(io, out_path));
    try std.testing.expect(pathExists(io, frames_dir ++ "/frame_0007.png"));
    try std.Io.Dir.cwd().deleteTree(io, frames_dir);

    var rec: ProgressRecorder = .{ .io = io, .gpa = gpa };
    defer rec.deinit();
    cfg.progress = rec.hook();
    var got = try exportMedia(io, gpa, &env.seq, &env.vk, &env.overlay, out_path, cfg, null);
    defer got.deinit(gpa);
    try expectSameExportOutcome(want, got);
    try std.testing.expect(!pathExists(io, out_path));
    try std.testing.expect(pathExists(io, frames_dir ++ "/frame_0007.png"));
    try std.testing.expect(!pathExists(io, frames_dir ++ "/frame_0008.png"));

    try std.testing.expect(!rec.out_of_memory);
    // The video attempt, then the PNG-sequence attempt counted again from 0.
    try std.testing.expectEqual(@as(u32, 2), try expectProgressReports(rec.reports.items, total));
    try std.testing.expectEqual(@as(u32, 0), env.vk.validationErrorCount());
}

/// Reports of an export whose frame 2 (of `total`) fails to render: they start
/// at `{0, total, frames}`, then count up by one, never past the 2 frames that
/// rendered, and never reach `finishing`. Prints why when they do not.
fn renderFailureReportsOk(reports: []const ExportProgress, total: u32) bool {
    if (reports.len == 0) {
        std.debug.print("progress hook was never called; expected {{0, {d}, frames}} first\n", .{total});
        return false;
    }
    var prev: ?ExportProgress = null;
    for (reports, 0..) |r, i| {
        const ok = r.frames_total == total and r.stage == .frames and r.frames_done <= 2 and
            if (prev) |p| (r.frames_done == p.frames_done or r.frames_done == p.frames_done + 1) else r.frames_done == 0;
        if (!ok) {
            std.debug.print("progress report #{d} {{{d}, {d}, {t}}} is not expected before the render failure at frame 2\n", .{ i, r.frames_done, r.frames_total, r.stage });
            return false;
        }
        prev = r;
    }
    return true;
}

/// `name size` lines for `path` (a file) or each file in it (a folder), sorted;
/// `-` when nothing is there. Sizes only with `with_size`.
fn describeLeftOutput(io: std.Io, gpa: std.mem.Allocator, path: []const u8, with_size: bool) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    if (std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true })) |dir_handle| {
        var dir = dir_handle;
        defer dir.close(io);
        var names: std.ArrayList([]u8) = .empty;
        defer {
            for (names.items) |n| gpa.free(n);
            names.deinit(gpa);
        }
        var it = dir.iterate();
        while (try it.next(io)) |entry| try names.append(gpa, try gpa.dupe(u8, entry.name));
        std.mem.sort([]u8, names.items, {}, struct {
            fn lt(_: void, a: []u8, b: []u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.lt);
        for (names.items) |n| {
            const full = try std.fs.path.join(gpa, &.{ path, n });
            defer gpa.free(full);
            try out.print(gpa, "{s} {d}\n", .{ n, if (with_size) fileSize(io, full) else 0 });
        }
    } else |_| {
        if (pathExists(io, path)) {
            try out.print(gpa, "{s} {d}\n", .{ std.fs.path.basename(path), if (with_size) fileSize(io, path) else 0 });
        } else {
            try out.appendSlice(gpa, "-\n");
        }
    }
    return out.toOwnedSlice(gpa);
}

test "progress hook: a render failure joins the writer and returns the same error and files without leaks (EXP-017)" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const tmp_dir = "/tmp/zvr-video-exporter-progress-render-fail-test";
    std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};
    try std.Io.Dir.cwd().createDirPath(io, tmp_dir);
    // Step 0 loads; step 1 is not a VTK file, so frames 2.. fail to render.
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_dir ++ "/step_0.vtk", .data = progress_cube_vtk });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_dir ++ "/step_1.vtk", .data = "not a vtk file\n" });
    const fake_ffmpeg = tmp_dir ++ "/ffmpeg-pass";
    try writeFakeFfmpeg(io, fake_ffmpeg, fake_ffmpeg_passthrough);

    var env: ProgressTestEnv = undefined;
    try env.init(io, gpa, &.{ tmp_dir ++ "/step_0.vtk", tmp_dir ++ "/step_1.vtk" });
    defer env.deinit();
    try std.testing.expectEqual(@as(u32, 2), env.seq.stepCount());

    const total: u32 = 4;
    const Case = struct { path: []const u8, format: ExportFormat };
    const cases = [_]Case{
        .{ .path = tmp_dir ++ "/broken.mp4", .format = .mp4 },
        .{ .path = tmp_dir ++ "/broken.png", .format = .apng },
        .{ .path = tmp_dir ++ "/broken.gif", .format = .gif },
        .{ .path = tmp_dir ++ "/broken_seq", .format = .png_sequence },
    };
    var rec: ProgressRecorder = .{ .io = io, .gpa = gpa };
    defer rec.deinit();
    var bad_formats: u32 = 0;
    for (cases) |case| {
        var cfg: ExportConfig = .{
            .width = 64,
            .height = 64,
            .fps = 10,
            .frame_count = total,
            .mode = .timeseries,
            .format = case.format,
            .ffmpeg_candidates = &.{.{ .path = fake_ffmpeg, .source = .option }},
        };
        // Without a hook: the reference error.
        const want_err = if (exportMedia(io, gpa, &env.seq, &env.vk, &env.overlay, case.path, cfg, null)) |r| {
            var res = r;
            res.deinit(gpa);
            std.debug.print("format {t}: export without a hook succeeded; the broken step was expected to fail\n", .{case.format});
            return error.TestExpectedRenderFailure;
        } else |err| err;
        // What the failed export left behind. The video keeps only its name:
        // how much a killed ffmpeg wrote is not fixed.
        const left_path = if (case.format == .png_sequence) try resolveSequenceDirAlloc(gpa, case.path) else try gpa.dupe(u8, case.path);
        defer gpa.free(left_path);
        const want_left = try describeLeftOutput(io, gpa, left_path, case.format != .mp4);
        defer gpa.free(want_left);
        std.Io.Dir.cwd().deleteTree(io, left_path) catch {};

        rec.clear();
        cfg.progress = rec.hook();
        if (exportMedia(io, gpa, &env.seq, &env.vk, &env.overlay, case.path, cfg, null)) |r| {
            var res = r;
            res.deinit(gpa);
            std.debug.print("format {t}: export with a hook succeeded; expected {t}\n", .{ case.format, want_err });
            return error.TestExpectedRenderFailure;
        } else |err| {
            try std.testing.expectEqual(want_err, err);
        }
        const got_left = try describeLeftOutput(io, gpa, left_path, case.format != .mp4);
        defer gpa.free(got_left);
        if (!std.mem.eql(u8, want_left, got_left)) {
            std.debug.print("format {t}: left behind\n{s}without a hook, but\n{s}with one\n", .{ case.format, want_left, got_left });
            return error.TestLeftOutputDiffers;
        }
        try std.testing.expect(!rec.out_of_memory);
        if (!renderFailureReportsOk(rec.reports.items, total)) {
            std.debug.print("  ^ format {t}\n", .{case.format});
            bad_formats += 1;
        }
    }
    try std.testing.expectEqual(@as(u32, 0), env.vk.validationErrorCount());
    if (bad_formats > 0) {
        std.debug.print("{d} format(s) broke the progress contract on a render failure\n", .{bad_formats});
        return error.TestUnexpectedProgressReport;
    }
}

test "progress hook: a writer failure returns the same error and files as without a hook (EXP-017)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const tmp_dir = "/tmp/zvr-video-exporter-progress-writer-fail-test";
    std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};
    try std.Io.Dir.cwd().createDirPath(io, tmp_dir);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_dir ++ "/cube.vtk", .data = progress_cube_vtk });

    var env: ProgressTestEnv = undefined;
    try env.init(io, gpa, &.{tmp_dir ++ "/cube.vtk"});
    defer env.deinit();

    const total: u32 = 4;
    const Case = struct {
        path: []const u8,
        format: ExportFormat,
        /// Made a folder before each export, so writing there fails.
        blocker: []const u8,
        /// What the export leaves behind (`describeLeftOutput`).
        left: []const u8,
    };
    const cases = [_]Case{
        // The 3rd frame cannot be written.
        .{ .path = tmp_dir ++ "/seq", .format = .png_sequence, .blocker = tmp_dir ++ "/seq_frames/frame_0002.png", .left = tmp_dir ++ "/seq_frames" },
        // The output cannot be opened.
        .{ .path = tmp_dir ++ "/anim.gif", .format = .gif, .blocker = tmp_dir ++ "/anim.gif", .left = tmp_dir ++ "/anim.gif" },
        .{ .path = tmp_dir ++ "/anim.apng", .format = .apng, .blocker = tmp_dir ++ "/anim.apng", .left = tmp_dir ++ "/anim.apng" },
    };
    var rec: ProgressRecorder = .{ .io = io, .gpa = gpa };
    defer rec.deinit();
    for (cases) |case| {
        var cfg: ExportConfig = .{
            .width = 64,
            .height = 64,
            .fps = 10,
            .frame_count = total,
            .mode = .turntable,
            .format = case.format,
        };
        var errs: [2]anyerror = undefined;
        var lefts: [2][]u8 = undefined;
        var lefts_done: usize = 0;
        defer for (lefts[0..lefts_done]) |l| gpa.free(l);
        for ([_]bool{ false, true }, 0..) |with_hook, i| {
            std.Io.Dir.cwd().deleteTree(io, case.left) catch {};
            try std.Io.Dir.cwd().createDirPath(io, case.blocker);
            rec.clear();
            cfg.progress = if (with_hook) rec.hook() else null;
            if (exportMedia(io, gpa, &env.seq, &env.vk, &env.overlay, case.path, cfg, null)) |r| {
                var res = r;
                res.deinit(gpa);
                std.debug.print("format {t} (hook: {}): the export succeeded; writing was expected to fail\n", .{ case.format, with_hook });
                return error.TestExpectedWriteFailure;
            } else |err| errs[i] = err;
            lefts[i] = try describeLeftOutput(io, gpa, case.left, true);
            lefts_done += 1;
        }
        try std.testing.expect(!rec.out_of_memory);
        try std.testing.expectEqual(errs[0], errs[1]);
        if (!std.mem.eql(u8, lefts[0], lefts[1])) {
            std.debug.print("format {t}: left behind\n{s}without a hook, but\n{s}with one\n", .{ case.format, lefts[0], lefts[1] });
            return error.TestLeftOutputDiffers;
        }
        // The hook was called and started at 0 / total.
        try std.testing.expect(rec.reports.items.len >= 1);
        try std.testing.expectEqual(ExportProgress{ .frames_done = 0, .frames_total = total, .stage = .frames }, rec.reports.items[0]);
    }
    try std.testing.expectEqual(@as(u32, 0), env.vk.validationErrorCount());
}

/// Progress hook that does what the GUI does to the shared renderer: builds the
/// progress card at UI scale 1.25 and uploads it with `uploadUiOverlay`.
const CardUploadHook = struct {
    vk: *vk_context.VkContext,
    overlay: *studio_overlay.StudioOverlay,
    calls: u32 = 0,
    uploads: u32 = 0,
    failed: ?anyerror = null,

    fn hook(self: *CardUploadHook) ProgressHook {
        return .{ .ctx = self, .func = upload };
    }

    fn upload(ctx: *anyopaque, progress: ExportProgress) void {
        const self: *CardUploadHook = @ptrCast(@alignCast(ctx));
        self.calls += 1;
        const state: studio_overlay.UiSnapshotState = .{
            .width = self.vk.width,
            .height = self.vk.height,
            .has_dataset = true,
            .dataset_label = "",
            .vertex_count = 0,
            .cell_count = 0,
            .scalar_min = 0.0,
            .scalar_max = 1.0,
            .step_index = 0,
            .total_steps = 1,
            .step_time = 0.0,
            .is_playing = false,
            .loop_enabled = false,
            .fps = 30.0,
            .slice_enabled = false,
            .slice_axis = .z,
            .slice_pos = 0.5,
            .cam_basis = (camera.OrbitCamera{}).basisVectors(),
            .display = self.vk.display,
            .ui_scale = 1.25,
        };
        const verts = self.overlay.buildExportProgressVertices(state, .{
            .frames_done = progress.frames_done,
            .frames_total = progress.frames_total,
            .stage = progress.stage,
            .spinner_tick = self.calls,
        }) catch |err| {
            self.failed = err;
            return;
        };
        self.vk.uploadUiOverlay(self.overlay.atlasPtr(), verts) catch |err| {
            self.failed = err;
            return;
        };
        if (verts.len > 0) self.uploads += 1;
    }
};

/// Reads `path`, or every `frame_NNNN.png` in it when it is a folder, into one buffer.
fn readExportBytesAlloc(io: std.Io, gpa: std.mem.Allocator, path: []const u8, frames: u32) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    if (std.Io.Dir.cwd().openDir(io, path, .{})) |dir_handle| {
        var dir = dir_handle;
        dir.close(io);
        var name_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        for (0..frames) |fi| {
            const frame_path = try sequenceFramePath(&name_buf, path, frames, @intCast(fi));
            const bytes = try std.Io.Dir.cwd().readFileAlloc(io, frame_path, gpa, .limited(16 * 1024 * 1024));
            defer gpa.free(bytes);
            try out.appendSlice(gpa, bytes);
        }
    } else |_| {
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(16 * 1024 * 1024));
        defer gpa.free(bytes);
        try out.appendSlice(gpa, bytes);
    }
    return out.toOwnedSlice(gpa);
}

test "progress hook: the card uploaded by the hook never reaches the exported bytes (EXP-017)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const tmp_dir = "/tmp/zvr-video-exporter-progress-bytes-test";
    std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};
    try std.Io.Dir.cwd().createDirPath(io, tmp_dir);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_dir ++ "/cube.vtk", .data = progress_cube_vtk });
    // Video: an ffmpeg that writes its raw input, so both runs compare exactly.
    const has_sh = builtin.os.tag == .linux;
    const fake_ffmpeg = tmp_dir ++ "/ffmpeg-pass";
    if (has_sh) try writeFakeFfmpeg(io, fake_ffmpeg, fake_ffmpeg_passthrough);

    var seq = try dataset_sequence.DatasetSequence.open(io, gpa, tmp_dir ++ "/cube.vtk");
    defer seq.deinit();
    var vk = try vk_context.VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = true,
        .prefer_software = true,
        .width = 128,
        .height = 96,
    });
    defer vk.deinit();
    const font_bytes: []const u8 = @embedFile("gen_interface_jp_ttf");

    const Case = struct { name: []const u8, format: ExportFormat, mode: AnimationMode, needs_sh: bool = false };
    const cases = [_]Case{
        .{ .name = "still.png", .format = .png, .mode = .snapshot },
        .{ .name = "still.jpg", .format = .jpg, .mode = .snapshot },
        .{ .name = "anim.apng", .format = .apng, .mode = .turntable },
        .{ .name = "anim.gif", .format = .gif, .mode = .turntable },
        .{ .name = "seq", .format = .png_sequence, .mode = .turntable },
        .{ .name = "anim.mp4", .format = .mp4, .mode = .turntable, .needs_sh = true },
    };
    const frames: u32 = 4;
    for (cases) |case| {
        if (case.needs_sh and !has_sh) continue;
        var cfg: ExportConfig = .{
            .width = 96,
            .height = 72,
            .fps = 10,
            .frame_count = frames,
            .mode = case.mode,
            .format = case.format,
            .show_hud = true,
            .ffmpeg_candidates = &.{.{ .path = fake_ffmpeg, .source = .option }},
        };
        var outputs: [2][]u8 = undefined;
        var produced: usize = 0;
        defer for (outputs[0..produced]) |o| gpa.free(o);
        for (0..2) |run| {
            // A fresh overlay per run: the hook is the only difference.
            var overlay = try studio_overlay.StudioOverlay.init(io, gpa, font_bytes, 512);
            defer overlay.deinit();
            var card: CardUploadHook = .{ .vk = &vk, .overlay = &overlay };
            cfg.progress = if (run == 1) card.hook() else null;
            const path = try std.fmt.allocPrint(gpa, "{s}/{d}_{s}", .{ tmp_dir, run, case.name });
            defer gpa.free(path);
            var res = try exportMedia(io, gpa, &seq, &vk, &overlay, path, cfg, null);
            defer res.deinit(gpa);
            try std.testing.expectEqual(case.format, res.actual_format);
            outputs[run] = try readExportBytesAlloc(io, gpa, res.output_path, res.frames_written);
            produced += 1;
            if (run == 1) {
                if (card.failed) |err| return err;
                if (card.uploads == 0) {
                    std.debug.print("format {t}: the hook never uploaded a card ({d} calls)\n", .{ case.format, card.calls });
                    return error.TestExpectedCardUploads;
                }
            }
        }
        if (!std.mem.eql(u8, outputs[0], outputs[1])) {
            std.debug.print("format {t}: the bytes differ with the progress hook\n", .{case.format});
            return error.TestExportBytesDiffer;
        }
    }
    try std.testing.expectEqual(@as(u32, 0), vk.validationErrorCount());
}

// ---------------------------------------------------------------------------
// SC-009-13: exports with an explicit `mode` keep their pre-009 results
// ---------------------------------------------------------------------------

/// Pixels of an 8-bit RGBA PNG as written by `png_writer` (filters 0..4).
const TestPngImage = struct { width: u32, height: u32, rgba: []u8 };

/// Decodes an 8-bit RGBA, non-interlaced PNG. Test-only.
fn testDecodePngAlloc(gpa: std.mem.Allocator, png: []const u8) !TestPngImage {
    if (png.len < 8 or !std.mem.eql(u8, png[0..8], &png_writer.png_signature)) return error.TestBadPng;
    var width: u32 = 0;
    var height: u32 = 0;
    var idat: std.ArrayList(u8) = .empty;
    defer idat.deinit(gpa);
    var pos: usize = 8;
    while (pos + 12 <= png.len) {
        const len = std.mem.readInt(u32, png[pos..][0..4], .big);
        const kind = png[pos + 4 .. pos + 8];
        const data_start = pos + 8;
        if (data_start + len + 4 > png.len) return error.TestBadPng;
        const data = png[data_start .. data_start + len];
        if (std.mem.eql(u8, kind, "IHDR")) {
            width = std.mem.readInt(u32, data[0..4], .big);
            height = std.mem.readInt(u32, data[4..8], .big);
            // Bit depth 8, color type 6 (RGBA), no interlace.
            if (data[8] != 8 or data[9] != 6 or data[12] != 0) return error.TestBadPng;
        } else if (std.mem.eql(u8, kind, "IDAT")) {
            try idat.appendSlice(gpa, data);
        } else if (std.mem.eql(u8, kind, "IEND")) {
            break;
        }
        pos = data_start + len + 4;
    }
    if (width == 0 or height == 0) return error.TestBadPng;

    const window_buf = try gpa.alloc(u8, std.compress.flate.max_window_len);
    defer gpa.free(window_buf);
    var in_reader: std.Io.Reader = .fixed(idat.items);
    var decompress: std.compress.flate.Decompress = .init(&in_reader, .zlib, window_buf);
    var inflated: std.Io.Writer.Allocating = .init(gpa);
    defer inflated.deinit();
    _ = try decompress.reader.streamRemaining(&inflated.writer);
    const scanlines = inflated.written();

    const row_bytes = @as(usize, width) * 4;
    if (scanlines.len != (row_bytes + 1) * height) return error.TestBadPng;
    const rgba = try gpa.alloc(u8, row_bytes * height);
    errdefer gpa.free(rgba);
    for (0..height) |y| {
        const filter = scanlines[y * (row_bytes + 1)];
        const src = scanlines[y * (row_bytes + 1) + 1 ..][0..row_bytes];
        const dst = rgba[y * row_bytes ..][0..row_bytes];
        for (0..row_bytes) |i| {
            const a: u8 = if (i >= 4) dst[i - 4] else 0;
            const b: u8 = if (y > 0) rgba[(y - 1) * row_bytes + i] else 0;
            const c: u8 = if (y > 0 and i >= 4) rgba[(y - 1) * row_bytes + i - 4] else 0;
            const predicted: u8 = switch (filter) {
                0 => 0,
                1 => a,
                2 => b,
                3 => @intCast((@as(u16, a) + b) / 2),
                4 => testPaeth(a, b, c),
                else => return error.TestBadPng,
            };
            dst[i] = src[i] +% predicted;
        }
    }
    return .{ .width = width, .height = height, .rgba = rgba };
}

fn testPaeth(a: u8, b: u8, c: u8) u8 {
    const p: i16 = @as(i16, a) + b - c;
    const pa = @abs(p - a);
    const pb = @abs(p - b);
    const pc = @abs(p - c);
    if (pa <= pb and pa <= pc) return a;
    if (pb <= pc) return b;
    return c;
}

/// GIF LZW decoder for the SC-009-13 hashes. Test-only.
fn testGifLzwDecode(gpa: std.mem.Allocator, data: []const u8, min_code_size: u8, out: *std.ArrayList(u8)) !void {
    const clear: u16 = @as(u16, 1) << @intCast(min_code_size);
    const eoi: u16 = clear + 1;
    const initial_width: u32 = @as(u32, min_code_size) + 1;
    var prefix: [4096]u16 = undefined;
    var suffix: [4096]u8 = undefined;
    var stack: [4097]u8 = undefined;
    var width: u32 = initial_width;
    var next: u16 = clear + 2;
    var prev: ?u16 = null;
    var bit_pos: usize = 0;
    while (true) {
        if (bit_pos + width > data.len * 8) return error.TestBadGif;
        var code: u16 = 0;
        for (0..width) |i| {
            const bp = bit_pos + i;
            code |= @as(u16, (data[bp / 8] >> @intCast(bp % 8)) & 1) << @intCast(i);
        }
        bit_pos += width;
        if (code == clear) {
            width = initial_width;
            next = clear + 2;
            prev = null;
            continue;
        }
        if (code == eoi) return;
        const p = prev orelse {
            if (code >= clear) return error.TestBadGif;
            try out.append(gpa, @intCast(code));
            prev = code;
            continue;
        };
        if (code > next) return error.TestBadGif;
        var cur: u16 = if (code == next) p else code;
        var depth: usize = 0;
        while (cur >= clear) {
            stack[depth] = suffix[cur];
            depth += 1;
            cur = prefix[cur];
        }
        stack[depth] = @intCast(cur);
        depth += 1;
        const first = stack[depth - 1];
        var i = depth;
        while (i > 0) {
            i -= 1;
            try out.append(gpa, stack[i]);
        }
        if (code == next) try out.append(gpa, first);
        if (next < 4096) {
            prefix[next] = p;
            suffix[next] = first;
            next += 1;
            if (next == (@as(u32, 1) << @intCast(width)) and width < 12) width += 1;
        }
        prev = code;
    }
}

/// Folds the screen size, the frame count, and every frame's RGB (through its
/// local color table) of a GIF from `gif_writer` into `hasher`. Test-only.
fn testHashGifPixels(gpa: std.mem.Allocator, gif: []const u8, hasher: *std.hash.Wyhash) !void {
    if (gif.len < 13 or !std.mem.eql(u8, gif[0..6], "GIF89a")) return error.TestBadGif;
    hasher.update(gif[6..10]);
    var frames: u32 = 0;
    var indices: std.ArrayList(u8) = .empty;
    defer indices.deinit(gpa);
    var lzw: std.ArrayList(u8) = .empty;
    defer lzw.deinit(gpa);
    var pos: usize = 13;
    while (pos < gif.len) {
        const tag = gif[pos];
        pos += 1;
        switch (tag) {
            0x21 => {
                pos += 1; // label
                try testSkipGifSubBlocks(gif, &pos, null, gpa);
            },
            0x2C => {
                if (pos + 9 > gif.len) return error.TestBadGif;
                const fw = std.mem.readInt(u16, gif[pos + 4 ..][0..2], .little);
                const fh = std.mem.readInt(u16, gif[pos + 6 ..][0..2], .little);
                const packed_byte = gif[pos + 8];
                pos += 9;
                if (packed_byte & 0x80 == 0) return error.TestBadGif;
                const table_len = @as(usize, 3) << @intCast((packed_byte & 0x07) + 1);
                if (pos + table_len + 1 > gif.len) return error.TestBadGif;
                const table = gif[pos .. pos + table_len];
                pos += table_len;
                const mcs = gif[pos];
                pos += 1;
                lzw.clearRetainingCapacity();
                try testSkipGifSubBlocks(gif, &pos, &lzw, gpa);
                indices.clearRetainingCapacity();
                try testGifLzwDecode(gpa, lzw.items, mcs, &indices);
                if (indices.items.len != @as(usize, fw) * fh) return error.TestBadGif;
                for (indices.items) |idx| {
                    if (@as(usize, idx) * 3 + 3 > table.len) return error.TestBadGif;
                    hasher.update(table[@as(usize, idx) * 3 ..][0..3]);
                }
                frames += 1;
            },
            0x3B => break,
            else => return error.TestBadGif,
        }
    }
    hasher.update(std.mem.asBytes(&frames));
}

fn testSkipGifSubBlocks(gif: []const u8, pos: *usize, collect: ?*std.ArrayList(u8), gpa: std.mem.Allocator) !void {
    while (true) {
        if (pos.* >= gif.len) return error.TestBadGif;
        const len = gif[pos.*];
        pos.* += 1;
        if (len == 0) return;
        if (pos.* + len > gif.len) return error.TestBadGif;
        if (collect) |list| try list.appendSlice(gpa, gif[pos.* .. pos.* + len]);
        pos.* += len;
    }
}

fn testHashPngFile(io: std.Io, gpa: std.mem.Allocator, path: []const u8, hasher: *std.hash.Wyhash) !void {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(64 * 1024 * 1024));
    defer gpa.free(bytes);
    const img = try testDecodePngAlloc(gpa, bytes);
    defer gpa.free(img.rgba);
    hasher.update(std.mem.asBytes(&img.width));
    hasher.update(std.mem.asBytes(&img.height));
    hasher.update(img.rgba);
}

/// SC-009-13 value of an export: decoded pixels for PNG, PNG sequences, and
/// GIF (with sizes and frame counts), the file bytes for SVG and Animated SVG.
fn testHashExportResult(io: std.Io, gpa: std.mem.Allocator, res: ExportResult) !u64 {
    var hasher = std.hash.Wyhash.init(0);
    switch (res.actual_format) {
        .png => try testHashPngFile(io, gpa, res.output_path, &hasher),
        .png_sequence => {
            hasher.update(std.mem.asBytes(&res.frames_written));
            var name_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
            for (0..res.frames_written) |fi| {
                const frame_path = try sequenceFramePath(&name_buf, res.output_path, res.frames_written, @intCast(fi));
                try testHashPngFile(io, gpa, frame_path, &hasher);
            }
        },
        .gif, .svg, .animated_svg => {
            const bytes = try std.Io.Dir.cwd().readFileAlloc(io, res.output_path, gpa, .limited(64 * 1024 * 1024));
            defer gpa.free(bytes);
            if (res.actual_format == .gif) try testHashGifPixels(gpa, bytes, &hasher) else hasher.update(bytes);
        },
        else => return error.TestUnexpectedFormat,
    }
    return hasher.final();
}

/// Writes step `k` of the SC-009-13 hexahedron series: the cube moves by
/// `0.25 * k` along z and its scalars shift by `3 * k`.
fn testWriteCubeStep(io: std.Io, gpa: std.mem.Allocator, path: []const u8, k: u32) !void {
    const corners = [8][3]f32{
        .{ -1, -1, -1 }, .{ 1, -1, -1 }, .{ 1, 1, -1 }, .{ -1, 1, -1 },
        .{ -1, -1, 1 },  .{ 1, -1, 1 },  .{ 1, 1, 1 },  .{ -1, 1, 1 },
    };
    var text: std.Io.Writer.Allocating = .init(gpa);
    defer text.deinit();
    const w = &text.writer;
    try w.writeAll("# vtk DataFile Version 3.0\nSC-009-13 cube\nASCII\nDATASET UNSTRUCTURED_GRID\nPOINTS 8 float\n");
    const dz = 0.25 * @as(f32, @floatFromInt(k));
    for (corners) |c| try w.print("{d} {d} {d}\n", .{ c[0], c[1], c[2] + dz });
    try w.writeAll("CELLS 1 9\n8 0 1 2 3 4 5 6 7\nCELL_TYPES 1\n12\nPOINT_DATA 8\nSCALARS val float 1\nLOOKUP_TABLE default\n");
    for (0..8) |i| try w.print("{d}\n", .{i + 3 * k});
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = text.written() });
}

/// Side of the SC-009-13 / SC-009-8 grid in cells: `2 * 120 * 120 = 28,800`
/// triangles, above the 25,000 SVG primitive limit of one image.
const test_grid_cells: u32 = 120;

/// Writes a flat `test_grid_cells` x `test_grid_cells` triangle grid colored by x.
fn testWriteTriangleGrid(io: std.Io, gpa: std.mem.Allocator, path: []const u8) !void {
    const n = test_grid_cells;
    var text: std.Io.Writer.Allocating = .init(gpa);
    defer text.deinit();
    const w = &text.writer;
    try w.print("# vtk DataFile Version 3.0\nSC-009 grid\nASCII\nDATASET POLYDATA\nPOINTS {d} float\n", .{(n + 1) * (n + 1)});
    for (0..n + 1) |j| {
        for (0..n + 1) |i| {
            const x = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n)) * 2.0 - 1.0;
            const y = @as(f32, @floatFromInt(j)) / @as(f32, @floatFromInt(n)) * 2.0 - 1.0;
            try w.print("{d} {d} 0\n", .{ x, y });
        }
    }
    const tris = 2 * n * n;
    try w.print("POLYGONS {d} {d}\n", .{ tris, tris * 4 });
    for (0..n) |j| {
        for (0..n) |i| {
            const v0 = j * (n + 1) + i;
            const v1 = v0 + 1;
            const v2 = v0 + n + 1;
            const v3 = v2 + 1;
            try w.print("3 {d} {d} {d}\n3 {d} {d} {d}\n", .{ v0, v1, v3, v0, v3, v2 });
        }
    }
    try w.print("POINT_DATA {d}\nSCALARS val float 1\nLOOKUP_TABLE default\n", .{(n + 1) * (n + 1)});
    for (0..n + 1) |_| {
        for (0..n + 1) |i| try w.print("{d}\n", .{i});
    }
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = text.written() });
}

/// Pre-009 values of the SC-009-13 exports (taken before any 009 change, T002).
/// Do not change them during 009. 013 (FR-025) writes the HUD time of the SVG
/// as the data's own (`t = 0`, was `t = 0.0000`), so the four SVG values were
/// taken again; only that text differs (the 009 values were 0x674acc7efeb86593,
/// 0xc6b775768f51ad2d, 0xfb763dd2f118ac34, and 0x558cb53d3fb2ca0a).
const sc009_13_snapshot_png: u64 = 0xb1e3d6026dedd40f;
const sc009_13_turntable_png_seq: u64 = 0xec21921001c6c00e;
const sc009_13_timeseries_png_seq: u64 = 0x3402b26dc470968a;
const sc009_13_slice_sweep_gif: u64 = 0xfd6737a263622596;
const sc009_13_svg_vector: u64 = 0x45347ea03eec3071;
const sc009_13_svg_auto_over_limit: u64 = 0x58f240c9a504bb35;
const sc009_13_svg_hybrid: u64 = 0x4412cd8d1f49854f;
const sc009_13_animated_svg: u64 = 0xa2ff5dc1795240f4;

test "SC-009-13: exports with an explicit mode keep their pre-009 pixels and SVG bytes on llvmpipe" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const tmp_dir = "/tmp/zvr-video-exporter-sc009-13-test";
    std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};
    try std.Io.Dir.cwd().createDirPath(io, tmp_dir);

    const step_paths = [_][]const u8{ tmp_dir ++ "/cube_0.vtk", tmp_dir ++ "/cube_1.vtk", tmp_dir ++ "/cube_2.vtk" };
    for (step_paths, 0..) |p, k| try testWriteCubeStep(io, gpa, p, @intCast(k));
    const grid_path = tmp_dir ++ "/grid.vtk";
    try testWriteTriangleGrid(io, gpa, grid_path);

    var cube = try dataset_sequence.DatasetSequence.openPaths(io, gpa, &step_paths);
    defer cube.deinit();
    try std.testing.expectEqual(@as(u32, 3), cube.stepCount());
    var grid = try dataset_sequence.DatasetSequence.open(io, gpa, grid_path);
    defer grid.deinit();

    var vk = try vk_context.VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = true,
        .prefer_software = true,
        .width = 128,
        .height = 96,
    });
    defer vk.deinit();
    const font_bytes: []const u8 = @embedFile("gen_interface_jp_ttf");
    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, font_bytes, 512);
    defer overlay.deinit();

    const Case = struct {
        name: []const u8,
        seq: *dataset_sequence.DatasetSequence,
        path: []const u8,
        cfg: ExportConfig,
        format: ExportFormat,
        frames: u32,
        svg_used: ?svg_writer.UsedMode = null,
        want: u64,
    };
    const base: ExportConfig = .{ .width = 64, .height = 64, .fps = 10 };
    const cases = [_]Case{
        .{ .name = "snapshot_png", .seq = &cube, .path = tmp_dir ++ "/snap.png", .cfg = blk: {
            var c = base;
            c.mode = .snapshot;
            c.step = 1;
            break :blk c;
        }, .format = .png, .frames = 1, .want = sc009_13_snapshot_png },
        // A still extension with a moving mode stays a `<name>_frames` sequence (contracts 1.2).
        .{ .name = "turntable_png_seq", .seq = &cube, .path = tmp_dir ++ "/turn.png", .cfg = blk: {
            var c = base;
            c.mode = .turntable;
            c.frame_count = 3;
            break :blk c;
        }, .format = .png_sequence, .frames = 3, .want = sc009_13_turntable_png_seq },
        .{ .name = "timeseries_png_seq", .seq = &cube, .path = tmp_dir ++ "/series", .cfg = blk: {
            var c = base;
            c.mode = .timeseries;
            c.frame_count = 3;
            c.format = .png_sequence;
            break :blk c;
        }, .format = .png_sequence, .frames = 3, .want = sc009_13_timeseries_png_seq },
        .{ .name = "slice_sweep_gif", .seq = &cube, .path = tmp_dir ++ "/sweep.gif", .cfg = blk: {
            var c = base;
            c.mode = .slice_sweep;
            c.frame_count = 3;
            c.slice_axis = .z;
            break :blk c;
        }, .format = .gif, .frames = 3, .want = sc009_13_slice_sweep_gif },
        .{ .name = "svg_vector", .seq = &cube, .path = tmp_dir ++ "/vector.svg", .cfg = blk: {
            var c = base;
            c.svg_mode = .vector;
            break :blk c;
        }, .format = .svg, .frames = 1, .svg_used = .vector, .want = sc009_13_svg_vector },
        .{ .name = "svg_auto_over_limit", .seq = &grid, .path = tmp_dir ++ "/grid_auto.svg", .cfg = blk: {
            var c = base;
            c.svg_mode = .auto;
            break :blk c;
        }, .format = .svg, .frames = 1, .svg_used = .hybrid, .want = sc009_13_svg_auto_over_limit },
        .{ .name = "svg_hybrid", .seq = &cube, .path = tmp_dir ++ "/hybrid.svg", .cfg = blk: {
            var c = base;
            c.svg_mode = .hybrid;
            break :blk c;
        }, .format = .svg, .frames = 1, .svg_used = .hybrid, .want = sc009_13_svg_hybrid },
        .{ .name = "animated_svg", .seq = &cube, .path = tmp_dir ++ "/anim.svg", .cfg = blk: {
            var c = base;
            c.mode = .turntable;
            c.frame_count = 3;
            break :blk c;
        }, .format = .animated_svg, .frames = 3, .svg_used = .vector, .want = sc009_13_animated_svg },
    };

    var mismatches: u32 = 0;
    for (cases) |case| {
        var res = try exportMedia(io, gpa, case.seq, &vk, &overlay, case.path, case.cfg, null);
        defer res.deinit(gpa);
        try std.testing.expectEqual(case.format, res.actual_format);
        try std.testing.expectEqual(case.frames, res.frames_written);
        try std.testing.expectEqual(case.svg_used, res.svg_used_mode);
        const got = try testHashExportResult(io, gpa, res);
        if (got != case.want) {
            std.debug.print("SC-009-13 {s}: got 0x{x:0>16}, want 0x{x:0>16}\n", .{ case.name, got, case.want });
            mismatches += 1;
        }
    }
    try std.testing.expectEqual(@as(u32, 0), vk.validationErrorCount());
    try std.testing.expectEqual(@as(u32, 0), mismatches);
}

/// Pre-010 file bytes of the SC-010-5 exports, as `std.hash.Wyhash.hash(0, bytes)`
/// (taken before any 010 change, T001). Do not change them during 010. 013
/// (FR-025) took the three Animated SVG values again for the HUD time `t = 0`
/// (was `t = 0.0000`; the 010 values were 0x36fbbe0f9abe9436,
/// 0x79a2c956d15b3d24, and 0x230ec4a5978100eb).
const sc010_5_apng_default_loop0: u64 = 0x8689f849beb146ec;
const sc010_5_apng_default_loop2: u64 = 0x4991ca5c696862f1;
const sc010_5_apng_store_loop0: u64 = 0xf17c6166fbdffbb4;
const sc010_5_apng_store_loop2: u64 = 0x445212b46bf45d40;
const sc010_5_apng_one_frame: u64 = 0x8ade2ac0d2c2b6b1;
const sc010_5_animated_svg_hybrid: u64 = 0x1a0ed5c999d83e96;
const sc010_5_animated_svg_auto_switch: u64 = 0x256dcbdc7e25245a;
const sc010_5_animated_svg_vector_loop2: u64 = 0xd9e5d5dfdf3c777c;

test "SC-010-5: APNG and Animated SVG exports keep their pre-010 bytes on llvmpipe" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = std.Io.Dir.cwd();

    const tmp_dir = "/tmp/zvr-video-exporter-sc010-5-test";
    cwd.deleteTree(io, tmp_dir) catch {};
    defer cwd.deleteTree(io, tmp_dir) catch {};
    try cwd.createDirPath(io, tmp_dir);

    // The same cube series as SC-009-13, so `animated_svg_vector_009` matches its value.
    const step_paths = [_][]const u8{ tmp_dir ++ "/cube_0.vtk", tmp_dir ++ "/cube_1.vtk", tmp_dir ++ "/cube_2.vtk" };
    for (step_paths, 0..) |p, k| try testWriteCubeStep(io, gpa, p, @intCast(k));
    const grid_path = tmp_dir ++ "/grid.vtk";
    try testWriteTriangleGrid(io, gpa, grid_path);

    var cube = try dataset_sequence.DatasetSequence.openPaths(io, gpa, &step_paths);
    defer cube.deinit();
    var grid = try dataset_sequence.DatasetSequence.open(io, gpa, grid_path);
    defer grid.deinit();

    var vk = try vk_context.VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = true,
        .prefer_software = true,
        .width = 128,
        .height = 96,
    });
    defer vk.deinit();
    const font_bytes: []const u8 = @embedFile("gen_interface_jp_ttf");
    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, font_bytes, 512);
    defer overlay.deinit();

    const Case = struct {
        name: []const u8,
        seq: *dataset_sequence.DatasetSequence,
        cfg: ExportConfig,
        format: ExportFormat,
        frames: u32,
        svg_used: ?svg_writer.UsedMode = null,
        /// Also check that the file has both `<polygon>`s and exactly one `<image>`.
        vector_then_one_raster: bool = false,
        want: u64,
    };
    const base: ExportConfig = .{ .width = 64, .height = 64, .fps = 10, .mode = .turntable, .frame_count = 3 };
    const cases = [_]Case{
        .{ .name = "apng_default_loop0", .seq = &cube, .cfg = base, .format = .apng, .frames = 3, .want = sc010_5_apng_default_loop0 },
        .{ .name = "apng_default_loop2", .seq = &cube, .cfg = blk: {
            var c = base;
            c.loop_count = 2;
            break :blk c;
        }, .format = .apng, .frames = 3, .want = sc010_5_apng_default_loop2 },
        .{ .name = "apng_store_loop0", .seq = &cube, .cfg = blk: {
            var c = base;
            c.png_compression = .store;
            break :blk c;
        }, .format = .apng, .frames = 3, .want = sc010_5_apng_store_loop0 },
        .{ .name = "apng_store_loop2", .seq = &cube, .cfg = blk: {
            var c = base;
            c.png_compression = .store;
            c.loop_count = 2;
            break :blk c;
        }, .format = .apng, .frames = 3, .want = sc010_5_apng_store_loop2 },
        .{ .name = "apng_one_frame", .seq = &cube, .cfg = blk: {
            var c = base;
            c.frame_count = 1;
            break :blk c;
        }, .format = .apng, .frames = 1, .want = sc010_5_apng_one_frame },
        // Checks the byte hash against the 009 value of the same export.
        .{ .name = "animated_svg_vector_009", .seq = &cube, .cfg = base, .format = .animated_svg, .frames = 3, .svg_used = .vector, .want = sc009_13_animated_svg },
        .{ .name = "animated_svg_hybrid", .seq = &cube, .cfg = blk: {
            var c = base;
            c.svg_mode = .hybrid;
            break :blk c;
        }, .format = .animated_svg, .frames = 3, .svg_used = .hybrid, .want = sc010_5_animated_svg_hybrid },
        // 28,800 triangles per frame against 100,000 in total: frames 0-2 stay
        // vector, frame 3 becomes an `<image>`.
        .{ .name = "animated_svg_auto_switch", .seq = &grid, .cfg = blk: {
            var c = base;
            c.frame_count = 4;
            break :blk c;
        }, .format = .animated_svg, .frames = 4, .svg_used = .hybrid, .vector_then_one_raster = true, .want = sc010_5_animated_svg_auto_switch },
        .{ .name = "animated_svg_vector_loop2", .seq = &cube, .cfg = blk: {
            var c = base;
            c.svg_mode = .vector;
            c.loop_count = 2;
            break :blk c;
        }, .format = .animated_svg, .frames = 3, .svg_used = .vector, .want = sc010_5_animated_svg_vector_loop2 },
    };

    var mismatches: u32 = 0;
    for (cases) |case| {
        const ext = if (case.format == .apng) "apng" else "svg";
        const path = try std.fmt.allocPrint(gpa, "{s}/{s}.{s}", .{ tmp_dir, case.name, ext });
        defer gpa.free(path);
        var res = try exportMedia(io, gpa, case.seq, &vk, &overlay, path, case.cfg, null);
        defer res.deinit(gpa);
        errdefer std.debug.print("  ^ SC-010-5 {s}\n", .{case.name});
        try std.testing.expectEqual(case.format, res.actual_format);
        try std.testing.expectEqual(case.frames, res.frames_written);
        try std.testing.expectEqual(case.svg_used, res.svg_used_mode);

        const bytes = try cwd.readFileAlloc(io, path, gpa, .limited(64 * 1024 * 1024));
        defer gpa.free(bytes);
        try std.testing.expectEqual(@as(u64, bytes.len), res.bytes_written);
        if (case.vector_then_one_raster) {
            try std.testing.expect(countSubstr(bytes, "<polygon ") > 0);
            try std.testing.expectEqual(@as(usize, 1), countSubstr(bytes, "<image"));
        }
        const got = std.hash.Wyhash.hash(0, bytes);
        if (got != case.want) {
            std.debug.print("SC-010-5 {s}: got 0x{x:0>16}, want 0x{x:0>16}\n", .{ case.name, got, case.want });
            mismatches += 1;
        }
    }
    try std.testing.expectEqual(@as(u32, 0), vk.validationErrorCount());
    try std.testing.expectEqual(@as(u32, 0), mismatches);
}

// ---------------------------------------------------------------------------
// 011: export pixels kept through the UI redesign (SC-011-3, FR-012)
// ---------------------------------------------------------------------------

/// Pre-011 values of the SC-011-3 exports at 640x360 on llvmpipe, as
/// `testHashExportResult` (taken before any 011 change, T008). Every pane is
/// 1.78 wide (1 pane 640x360, 3 layers side by side in 2x2 panes of 320x180),
/// so FR-032 keeps these pixels. Do not change them during 011. 013 (FR-025)
/// took the three SVG values again for the HUD time `t = 0` (was `t = 0.0000`;
/// the 011 values were 0xcc6dcff2b75b5c1d, 0xdc5e64c9f70b045a, and
/// 0x81810a497a5fe381). It took the PNG and GIF values again for the caption
/// `t=0]` (was `t=0.00]`, its box ends further left) and the comparison
/// summary `t=0` (was `t=0.00`); the 011 values were 0x404c1d6600b1982e,
/// 0x1ede26a3bbc3379b, 0x3d2de7319183d7af, 0xfce757e9d64aa408,
/// 0x6c4ee16481badb0f, and 0x8bce9e7c13d7f7d1.
const sc011_3_one_png: u64 = 0x94df29f7f03096eb;
const sc011_3_one_svg: u64 = 0x23c2c4f26ff71c9d;
const sc011_3_one_gif: u64 = 0x1fcef833331268cd;
const sc011_3_overlay3_png: u64 = 0xd79ba590192f708a;
const sc011_3_overlay3_svg: u64 = 0x93f9078e1e254e03;
const sc011_3_overlay3_gif: u64 = 0xffd3477e9a5e04f8;
const sc011_3_side3_png: u64 = 0x94ad626f400090c0;
const sc011_3_side3_svg: u64 = 0x48af049554182684;
const sc011_3_side3_gif: u64 = 0x35f35b738798da3f;

/// Values of the 2-layer side-by-side exports at 640x360 (panes 320x360, 0.89
/// wide). FR-032 moves the fitted camera back by k(0.89) for these panes, so
/// T055 took them again after T053 (the T008 values were 0x6f8d872a27db1e50,
/// 0x1763156ad0e0264e, and 0x21d9c82e44fc398b). 013 (FR-025) took the SVG
/// value again for the HUD time `t = 0` (was `t = 0.0000`; T055's value was
/// 0x882f199fc22b9337), and the PNG and GIF values for the caption `t=0]` and
/// the comparison summary `t=0` (T055's values were 0xb8b70e0c287fd040 and
/// 0xae18e2b0e542ead1).
const sc011_3_sbs_png: u64 = 0xe07f6a84be6526c3;
const sc011_3_sbs_svg: u64 = 0x2bb6f820836bb452;
const sc011_3_sbs_gif: u64 = 0xdc21f3d192b229cb;

/// One SC-011-3 export: `layers == 0` exports the cube series alone, otherwise
/// the first `layers` layers of `testWriteSc011Layers` with `layout`.
const Sc011Case = struct {
    name: []const u8,
    layers: usize = 0,
    layout: layer_manager.ComparisonLayoutMode = .overlay,
    format: ExportFormat,
    want: u64,
};

/// Writes the SC-011-3 data into `tmp_dir`: the SC-009-13 cube series
/// (`cube_0..2.vtk`), a triangle to its right (`tri.vtk`), and a square above it
/// (`quad.vtk`).
fn testWriteSc011Layers(io: std.Io, gpa: std.mem.Allocator, comptime tmp_dir: []const u8) !void {
    for (0..3) |k| {
        const path = try std.fmt.allocPrint(gpa, "{s}/cube_{d}.vtk", .{ tmp_dir, k });
        defer gpa.free(path);
        try testWriteCubeStep(io, gpa, path, @intCast(k));
    }
    const head = "# vtk DataFile Version 3.0\nSC-011-3 layer\nASCII\nDATASET POLYDATA\n";
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_dir ++ "/tri.vtk", .data = head ++
        "POINTS 3 float\n2 -1 0\n4 -1 0\n3 1 0\nPOLYGONS 1 4\n3 0 1 2\n" ++
        "POINT_DATA 3\nSCALARS val float 1\nLOOKUP_TABLE default\n0 1 2\n" });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_dir ++ "/quad.vtk", .data = head ++
        "POINTS 4 float\n-1 2 0\n1 2 0\n1 4 0\n-1 4 0\nPOLYGONS 2 8\n3 0 1 2\n3 0 2 3\n" ++
        "POINT_DATA 4\nSCALARS val float 1\nLOOKUP_TABLE default\n0 1 2 3\n" });
}

/// Runs `cases` at 640x360 on llvmpipe, each with its own `VkContext`, overlay,
/// and `LayerManager` so that no case depends on the ones before it, and checks
/// the `testHashExportResult` values.
fn testRunSc011Cases(io: std.Io, gpa: std.mem.Allocator, comptime tmp_dir: []const u8, cases: []const Sc011Case) !void {
    const cwd = std.Io.Dir.cwd();
    cwd.deleteTree(io, tmp_dir) catch {};
    defer cwd.deleteTree(io, tmp_dir) catch {};
    try cwd.createDirPath(io, tmp_dir);
    try testWriteSc011Layers(io, gpa, tmp_dir);
    const cube_paths = [_][]const u8{ tmp_dir ++ "/cube_0.vtk", tmp_dir ++ "/cube_1.vtk", tmp_dir ++ "/cube_2.vtk" };
    const font_bytes: []const u8 = @embedFile("gen_interface_jp_ttf");

    var mismatches: u32 = 0;
    for (cases) |case| {
        errdefer std.debug.print("  ^ SC-011-3 {s}\n", .{case.name});
        var vk = try vk_context.VkContext.init(gpa, .{
            .enable_validation = true,
            .require_validation = true,
            .prefer_software = true,
            .width = 128,
            .height = 96,
        });
        defer vk.deinit();
        // The overlay keeps the font atlas it uploaded to one `VkContext`.
        var overlay = try studio_overlay.StudioOverlay.init(io, gpa, font_bytes, 512);
        defer overlay.deinit();
        var lm: layer_manager.LayerManager = .{};
        defer lm.deinit(gpa);
        _ = try lm.addFromPaths(io, gpa, &cube_paths, null);
        if (case.layers >= 2) _ = try lm.addFromPaths(io, gpa, &.{tmp_dir ++ "/tri.vtk"}, null);
        if (case.layers >= 3) _ = try lm.addFromPaths(io, gpa, &.{tmp_dir ++ "/quad.vtk"}, null);
        lm.comparison.layout = case.layout;

        var cfg: ExportConfig = .{ .width = 640, .height = 360, .fps = 10 };
        if (case.layers > 0) cfg.layers = &lm;
        const frames: u32 = if (case.format == .gif) 3 else 1;
        if (case.format == .gif) {
            cfg.mode = .turntable;
            cfg.frame_count = frames;
        }
        const ext = switch (case.format) {
            .png => "png",
            .svg => "svg",
            .gif => "gif",
            else => unreachable,
        };
        const path = try std.fmt.allocPrint(gpa, "{s}/{s}.{s}", .{ tmp_dir, case.name, ext });
        defer gpa.free(path);

        var res = try exportMedia(io, gpa, &lm.layers.items[0].seq, &vk, &overlay, path, cfg, null);
        defer res.deinit(gpa);
        try std.testing.expectEqual(case.format, res.actual_format);
        try std.testing.expectEqual(frames, res.frames_written);
        try std.testing.expectEqual(@as(u32, 0), vk.validationErrorCount());
        const got = try testHashExportResult(io, gpa, res);
        if (got != case.want) {
            std.debug.print("SC-011-3 {s}: got 0x{x:0>16}, want 0x{x:0>16}\n", .{ case.name, got, case.want });
            mismatches += 1;
        }
    }
    try std.testing.expectEqual(@as(u32, 0), mismatches);
}

test "SC-011-3: 1-layer and 3-layer PNG, SVG, and GIF exports keep their pre-011 bytes on llvmpipe" {
    try testRunSc011Cases(std.testing.io, std.testing.allocator, "/tmp/zvr-video-exporter-sc011-3-test", &.{
        .{ .name = "one_png", .format = .png, .want = sc011_3_one_png },
        .{ .name = "one_svg", .format = .svg, .want = sc011_3_one_svg },
        .{ .name = "one_gif", .format = .gif, .want = sc011_3_one_gif },
        .{ .name = "overlay3_png", .layers = 3, .format = .png, .want = sc011_3_overlay3_png },
        .{ .name = "overlay3_svg", .layers = 3, .format = .svg, .want = sc011_3_overlay3_svg },
        .{ .name = "overlay3_gif", .layers = 3, .format = .gif, .want = sc011_3_overlay3_gif },
        .{ .name = "side3_png", .layers = 3, .layout = .side_by_side, .format = .png, .want = sc011_3_side3_png },
        .{ .name = "side3_svg", .layers = 3, .layout = .side_by_side, .format = .svg, .want = sc011_3_side3_svg },
        .{ .name = "side3_gif", .layers = 3, .layout = .side_by_side, .format = .gif, .want = sc011_3_side3_gif },
    });
}

test "SC-011-3: 2-layer side-by-side PNG, SVG, and GIF exports match the T008 values (taken again in T055) on llvmpipe" {
    try testRunSc011Cases(std.testing.io, std.testing.allocator, "/tmp/zvr-video-exporter-sc011-3-sbs-test", &.{
        .{ .name = "sbs_png", .layers = 2, .layout = .side_by_side, .format = .png, .want = sc011_3_sbs_png },
        .{ .name = "sbs_svg", .layers = 2, .layout = .side_by_side, .format = .svg, .want = sc011_3_sbs_svg },
        .{ .name = "sbs_gif", .layers = 2, .layout = .side_by_side, .format = .gif, .want = sc011_3_sbs_gif },
    });
}

// ---------------------------------------------------------------------------
// 013: the representation of a single layer in PNG and SVG (research.md 1.2, T012)
// ---------------------------------------------------------------------------

/// SVG bytes of the cube drawn with `display.representation = .wireframe` (the
/// `zvr export --repr wireframe` path), as `std.hash.Wyhash.hash(0, bytes)`, taken
/// before the 013 change (T012), and taken again for the HUD time `t = 0` of
/// FR-025 (was `t = 0.0000` and 0x087e9533ead63319); only that text differs.
const fr020_repr_wireframe_svg: u64 = 0x1ea567856f617190;

/// Exports the cube of `cube_path` to `path` the way the GUI does with one layer
/// (`cfg.layers = null`): `display_repr` is the global default and `slot_repr`
/// the representation of slot 0. Each call has its own `VkContext`.
fn testExportCubeRepr(
    io: std.Io,
    gpa: std.mem.Allocator,
    cube_path: []const u8,
    path: []const u8,
    display_repr: vk_context.RepresentationMode,
    slot_repr: vk_context.RepresentationMode,
) !u64 {
    var seq = try dataset_sequence.DatasetSequence.open(io, gpa, cube_path);
    defer seq.deinit();
    var vk = try vk_context.VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = true,
        .prefer_software = true,
        .width = 128,
        .height = 96,
    });
    defer vk.deinit();
    const font_bytes: []const u8 = @embedFile("gen_interface_jp_ttf");
    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, font_bytes, 512);
    defer overlay.deinit();

    vk.display.representation = display_repr;
    try vk.ensureSlotCount(1);
    _ = try vk.setSlotRepresentation(0, slot_repr);

    var res = try exportMedia(io, gpa, &seq, &vk, &overlay, path, .{ .width = 64, .height = 64, .fps = 10 }, null);
    defer res.deinit(gpa);
    try std.testing.expectEqual(@as(u32, 1), res.frames_written);
    try std.testing.expectEqual(@as(u32, 0), vk.validationErrorCount());
    return testHashExportResult(io, gpa, res);
}

/// Exports two cube layers side by side (layer 0 red, layer 1 blue) to a
/// 640 x 360 PNG with `split`, and returns the largest x of a red pixel.
fn testExportSplitRedMaxX(io: std.Io, gpa: std.mem.Allocator, comptime tmp_dir: []const u8, name: []const u8, split: layer_manager.PaneSplit) !u32 {
    var vk = try vk_context.VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = true,
        .prefer_software = true,
        .width = 128,
        .height = 96,
    });
    defer vk.deinit();
    const font_bytes: []const u8 = @embedFile("gen_interface_jp_ttf");
    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, font_bytes, 512);
    defer overlay.deinit();
    var lm: layer_manager.LayerManager = .{};
    defer lm.deinit(gpa);
    _ = try lm.addFromPaths(io, gpa, &.{tmp_dir ++ "/cube_0.vtk"}, null);
    _ = try lm.addFromPaths(io, gpa, &.{tmp_dir ++ "/cube_1.vtk"}, null);
    for (lm.layers.items, [_][3]f32{ .{ 1.0, 0.0, 0.0 }, .{ 0.0, 0.0, 1.0 } }) |*layer, rgb| {
        layer.appearance.color_mode = .solid_tint;
        layer.appearance.tint_rgb = rgb;
    }
    lm.comparison.layout = .side_by_side;
    lm.comparison.pane_split = split;

    var cfg: ExportConfig = .{ .width = 640, .height = 360, .fps = 10, .show_hud = false };
    cfg.layers = &lm;
    const path = try std.fmt.allocPrint(gpa, "{s}/{s}.png", .{ tmp_dir, name });
    defer gpa.free(path);
    var res = try exportMedia(io, gpa, &lm.layers.items[0].seq, &vk, &overlay, path, cfg, null);
    defer res.deinit(gpa);
    try std.testing.expectEqual(@as(u32, 0), vk.validationErrorCount());

    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(16 * 1024 * 1024));
    defer gpa.free(bytes);
    const img = try testDecodePngAlloc(gpa, bytes);
    defer gpa.free(img.rgba);
    var max_x: u32 = 0;
    var reds: usize = 0;
    for (0..img.height) |y| for (0..img.width) |x| {
        const p = img.rgba[(y * img.width + x) * 4 ..][0..4];
        if (@as(i32, p[0]) > @as(i32, p[1]) + 40 and @as(i32, p[0]) > @as(i32, p[2]) + 40) {
            max_x = @max(max_x, @as(u32, @intCast(x)));
            reds += 1;
        }
    };
    try std.testing.expect(reds > 100);
    return max_x;
}

test "013 T047: the export draws the side-by-side panes at the column widths of lm.comparison (the GUI's), the equal split by default (FR-031)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = std.Io.Dir.cwd();
    const tmp_dir = "/tmp/zvr-video-exporter-013-split-test";
    cwd.deleteTree(io, tmp_dir) catch {};
    defer cwd.deleteTree(io, tmp_dir) catch {};
    try cwd.createDirPath(io, tmp_dir);
    try testWriteCubeStep(io, gpa, tmp_dir ++ "/cube_0.vtk", 0);
    try testWriteCubeStep(io, gpa, tmp_dir ++ "/cube_1.vtk", 0);

    // Equal: layer 0 (red) fills its half, past a quarter of the width.
    const equal = try testExportSplitRedMaxX(io, gpa, tmp_dir, "equal", .{});
    try std.testing.expect(equal > 160 and equal < 320);
    // 1 : 3: layer 0 stays in the left quarter.
    const narrow = try testExportSplitRedMaxX(io, gpa, tmp_dir, "narrow", .{ .visible_count = 2, .col_fracs = .{ 0.25, 0.75, 0.0 } });
    try std.testing.expect(narrow < 160);
}

test "013 T012: one layer set to wireframe is drawn as lines in both PNG and SVG, like --repr wireframe, on llvmpipe (research.md 1.2, FR-020)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = std.Io.Dir.cwd();

    const tmp_dir = "/tmp/zvr-video-exporter-013-repr-test";
    cwd.deleteTree(io, tmp_dir) catch {};
    defer cwd.deleteTree(io, tmp_dir) catch {};
    try cwd.createDirPath(io, tmp_dir);
    const cube_path = tmp_dir ++ "/cube_0.vtk";
    try testWriteCubeStep(io, gpa, cube_path, 0);

    for ([_][]const u8{ "png", "svg" }) |ext| {
        errdefer std.debug.print("  ^ 013 T012 {s}\n", .{ext});
        var buf: [3][64]u8 = undefined;
        const p_cli = try std.fmt.bufPrint(&buf[0], tmp_dir ++ "/cli.{s}", .{ext});
        const p_layer = try std.fmt.bufPrint(&buf[1], tmp_dir ++ "/layer.{s}", .{ext});
        const p_auto = try std.fmt.bufPrint(&buf[2], tmp_dir ++ "/auto.{s}", .{ext});
        // `--repr wireframe`: the global default.
        const cli = try testExportCubeRepr(io, gpa, cube_path, p_cli, .wireframe, .auto);
        // The GUI after 013: only the layer is wireframe.
        const layer = try testExportCubeRepr(io, gpa, cube_path, p_layer, .auto, .wireframe);
        const auto = try testExportCubeRepr(io, gpa, cube_path, p_auto, .auto, .auto);
        // The SVG drawn by the global default (the `zvr export --repr` path) keeps its bytes.
        if (std.mem.eql(u8, ext, "svg") and cli != fr020_repr_wireframe_svg) {
            std.debug.print("013 T012 cli svg: got 0x{x:0>16}, want 0x{x:0>16}\n", .{ cli, fr020_repr_wireframe_svg });
            return error.TestUnexpectedResult;
        }
        // Wireframe differs from auto (the cube is drawn as faces), so the check below means lines.
        try std.testing.expect(cli != auto);
        try std.testing.expectEqual(cli, layer);
    }
}

// ---------------------------------------------------------------------------
// 011: grid floor and bounding box in SVG and Animated SVG (FR-014, T045)
// ---------------------------------------------------------------------------

/// One SVG export of the SC-011-3 data for the guide tests: `layers` and
/// `layout` as in `Sc011Case`; `animated` writes a 3-frame turntable Animated SVG.
const GuideSvgCase = struct {
    name: []const u8,
    layers: usize = 0,
    layout: layer_manager.ComparisonLayoutMode = .overlay,
    animated: bool = false,
    width: u32 = 640,
    height: u32 = 360,
    svg_mode: svg_writer.SvgMode = .auto,
    limit: ?u32 = null,
};

/// `DisplayConfig.show_grid_floor` and `show_bounds_box` of one export.
const GuideFlags = struct { grid_floor: bool, bounds_box: bool };

const guides_off: GuideFlags = .{ .grid_floor = false, .bounds_box = false };
const guides_on: GuideFlags = .{ .grid_floor = true, .bounds_box = true };

/// What one guide-test export wrote.
const GuideSvgRun = struct {
    hash: u64,
    lines: usize,
    polygons: usize,
    used: ?svg_writer.UsedMode,
    over_limit: ?SvgOverLimit,
};

/// Writes the SC-011-3 data into a new `tmp_dir`.
fn testSetupGuideSvgDir(io: std.Io, gpa: std.mem.Allocator, comptime tmp_dir: []const u8) !void {
    const cwd = std.Io.Dir.cwd();
    cwd.deleteTree(io, tmp_dir) catch {};
    try cwd.createDirPath(io, tmp_dir);
    try testWriteSc011Layers(io, gpa, tmp_dir);
}

/// Exports `case` once per entry of `flags`, in order, with one `VkContext`,
/// overlay, and `LayerManager` on llvmpipe, and fills `out` (same length as
/// `flags`) with the `testHashExportResult` value and the element counts.
fn testRunGuideSvg(
    io: std.Io,
    gpa: std.mem.Allocator,
    comptime tmp_dir: []const u8,
    case: GuideSvgCase,
    flags: []const GuideFlags,
    out: []GuideSvgRun,
) !void {
    std.debug.assert(flags.len == out.len);
    const cube_paths = [_][]const u8{ tmp_dir ++ "/cube_0.vtk", tmp_dir ++ "/cube_1.vtk", tmp_dir ++ "/cube_2.vtk" };
    var vk = try vk_context.VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = true,
        .prefer_software = true,
        .width = 128,
        .height = 96,
    });
    defer vk.deinit();
    const font_bytes: []const u8 = @embedFile("gen_interface_jp_ttf");
    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, font_bytes, 512);
    defer overlay.deinit();
    var lm: layer_manager.LayerManager = .{};
    defer lm.deinit(gpa);
    _ = try lm.addFromPaths(io, gpa, &cube_paths, null);
    if (case.layers >= 2) _ = try lm.addFromPaths(io, gpa, &.{tmp_dir ++ "/tri.vtk"}, null);
    if (case.layers >= 3) _ = try lm.addFromPaths(io, gpa, &.{tmp_dir ++ "/quad.vtk"}, null);
    lm.comparison.layout = case.layout;

    var cfg: ExportConfig = .{ .width = case.width, .height = case.height, .fps = 10, .svg_mode = case.svg_mode };
    cfg.svg_max_vector_primitives = case.limit;
    if (case.layers > 0) cfg.layers = &lm;
    if (case.animated) {
        cfg.mode = .turntable;
        cfg.frame_count = 3;
    }

    for (flags, out, 0..) |f, *run, i| {
        errdefer std.debug.print("  ^ FR-014 {s} #{d}\n", .{ case.name, i });
        vk.display.show_grid_floor = f.grid_floor;
        vk.display.show_bounds_box = f.bounds_box;
        const path = try std.fmt.allocPrint(gpa, "{s}/{s}_{d}.svg", .{ tmp_dir, case.name, i });
        defer gpa.free(path);
        var res = try exportMedia(io, gpa, &lm.layers.items[0].seq, &vk, &overlay, path, cfg, null);
        defer res.deinit(gpa);
        try std.testing.expectEqual(if (case.animated) ExportFormat.animated_svg else ExportFormat.svg, res.actual_format);
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(64 * 1024 * 1024));
        defer gpa.free(bytes);
        run.* = .{
            .hash = try testHashExportResult(io, gpa, res),
            .lines = countSubstr(bytes, "<line "),
            .polygons = countSubstr(bytes, "<polygon "),
            .used = res.svg_used_mode,
            .over_limit = res.svg_over_limit,
        };
    }
    try std.testing.expectEqual(@as(u32, 0), vk.validationErrorCount());
}

/// Guide lines `buildSceneGuides` makes for the SC-011-3 range from
/// `(-1, -1, -1)` to `max` (the cube alone, or with the triangle and square).
fn testGuideLineCount(max: [3]f32, flags: GuideFlags) usize {
    const g = scene_guides.buildSceneGuides(.{ .min = .{ -1.0, -1.0, -1.0 }, .max = max }, .{
        .show_grid_floor = flags.grid_floor,
        .show_bounds_box = flags.bounds_box,
    });
    return g.len;
}

const sc011_cube_max: [3]f32 = .{ 1.0, 1.0, 1.0 };
/// Cube, triangle (x up to 4), and square (y up to 4).
const sc011_three_max: [3]f32 = .{ 4.0, 4.0, 1.0 };

test "FR-012: with both guides off, SVG and Animated SVG keep the T008 and 009 bytes after guides were on, on llvmpipe" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    const tmp_dir = "/tmp/zvr-video-exporter-fr014-off-test";
    try testSetupGuideSvgDir(io, gpa, tmp_dir);
    defer std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};

    const Want = struct { case: GuideSvgCase, want: u64 };
    const wants = [_]Want{
        .{ .case = .{ .name = "one_svg" }, .want = sc011_3_one_svg },
        .{ .case = .{ .name = "overlay3_svg", .layers = 3 }, .want = sc011_3_overlay3_svg },
        .{ .case = .{ .name = "side3_svg", .layers = 3, .layout = .side_by_side }, .want = sc011_3_side3_svg },
        // T008 has no Animated SVG; SC-009-13 and SC-010-5 keep this one (64x64, 3 turntable frames).
        .{ .case = .{ .name = "cube_anim", .animated = true, .width = 64, .height = 64 }, .want = sc009_13_animated_svg },
    };
    var mismatches: u32 = 0;
    for (wants) |w| {
        var runs: [2]GuideSvgRun = undefined;
        try testRunGuideSvg(io, gpa, tmp_dir, w.case, &.{ guides_on, guides_off }, &runs);
        if (runs[1].hash != w.want) {
            std.debug.print("FR-012 guides off {s}: got 0x{x:0>16}, want 0x{x:0>16}\n", .{ w.case.name, runs[1].hash, w.want });
            mismatches += 1;
        }
    }
    try std.testing.expectEqual(@as(u32, 0), mismatches);
}

test "FR-014: guides add their lines as <line> elements to SVG and Animated SVG, at most 94 per pane (T045, green in T048)" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    const tmp_dir = "/tmp/zvr-video-exporter-fr014-lines-test";
    try testSetupGuideSvgDir(io, gpa, tmp_dir);
    defer std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};

    const box_only: GuideFlags = .{ .grid_floor = false, .bounds_box = true };
    const grid_only: GuideFlags = .{ .grid_floor = true, .bounds_box = false };
    const Want = struct { case: GuideSvgCase, flags: GuideFlags, max: [3]f32, copies: usize };
    const wants = [_]Want{
        .{ .case = .{ .name = "one_box", .svg_mode = .vector }, .flags = box_only, .max = sc011_cube_max, .copies = 1 },
        .{ .case = .{ .name = "one_grid", .svg_mode = .vector }, .flags = grid_only, .max = sc011_cube_max, .copies = 1 },
        .{ .case = .{ .name = "one_both", .svg_mode = .vector }, .flags = guides_on, .max = sc011_cube_max, .copies = 1 },
        .{ .case = .{ .name = "overlay3", .layers = 3, .svg_mode = .vector }, .flags = guides_on, .max = sc011_three_max, .copies = 1 },
        // Every pane gets the lines of the same range (research.md 4).
        .{ .case = .{ .name = "side3", .layers = 3, .layout = .side_by_side, .svg_mode = .vector }, .flags = guides_on, .max = sc011_three_max, .copies = 3 },
        .{ .case = .{ .name = "cube_anim", .animated = true, .svg_mode = .vector }, .flags = guides_on, .max = sc011_cube_max, .copies = 3 },
    };
    try std.testing.expectEqual(@as(usize, 12), testGuideLineCount(sc011_cube_max, box_only));
    for (wants) |w| {
        errdefer std.debug.print("  ^ FR-014 {s}\n", .{w.case.name});
        const per_pane = testGuideLineCount(w.max, w.flags);
        try std.testing.expect(per_pane > 0);
        try std.testing.expect(per_pane <= scene_guides.max_lines);
        try std.testing.expectEqual(@as(usize, 94), scene_guides.max_lines);

        var runs: [2]GuideSvgRun = undefined;
        try testRunGuideSvg(io, gpa, tmp_dir, w.case, &.{ guides_off, w.flags }, &runs);
        // The meshes are drawn as surfaces: every `<line ` comes from the guides.
        try std.testing.expectEqual(@as(usize, 0), runs[0].lines);
        try std.testing.expectEqual(runs[0].polygons, runs[1].polygons);
        try std.testing.expectEqual(per_pane * w.copies, runs[1].lines);
    }
}

test "FR-014: guide lines count toward the 009 vector limits of SVG and Animated SVG (T045, green in T048)" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    const tmp_dir = "/tmp/zvr-video-exporter-fr014-limit-test";
    try testSetupGuideSvgDir(io, gpa, tmp_dir);
    defer std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};

    // The limit is `svg_max_vector_primitives orelse` 25,000 (one image) or
    // 100,000 (Animated SVG in total); setting it to the mesh's own count puts
    // the mesh exactly at the limit, so only the guides can go over it.
    for ([_]bool{ false, true }) |animated| {
        const name = if (animated) "anim" else "still";
        errdefer std.debug.print("  ^ FR-014 limit {s}\n", .{name});
        const guide_lines = testGuideLineCount(sc011_cube_max, guides_on) * @as(usize, if (animated) 3 else 1);

        var plain: [1]GuideSvgRun = undefined;
        try testRunGuideSvg(io, gpa, tmp_dir, .{ .name = name, .animated = animated, .svg_mode = .vector }, &.{guides_off}, &plain);
        const mesh_count: u32 = @intCast(plain[0].polygons);
        try std.testing.expect(mesh_count > 0);

        var vector: [2]GuideSvgRun = undefined;
        try testRunGuideSvg(io, gpa, tmp_dir, .{ .name = name, .animated = animated, .svg_mode = .vector, .limit = mesh_count }, &.{ guides_off, guides_on }, &vector);
        try std.testing.expect(vector[0].over_limit == null);
        const info = vector[1].over_limit orelse return error.TestExpectedSvgOverLimit;
        try std.testing.expectEqual(mesh_count, info.limit);
        try std.testing.expectEqual(@as(usize, mesh_count) + guide_lines, info.count);

        var auto: [2]GuideSvgRun = undefined;
        try testRunGuideSvg(io, gpa, tmp_dir, .{ .name = name, .animated = animated, .limit = mesh_count }, &.{ guides_off, guides_on }, &auto);
        try std.testing.expectEqual(svg_writer.UsedMode.vector, auto[0].used.?);
        try std.testing.expectEqual(svg_writer.UsedMode.hybrid, auto[1].used.?);
    }
}

test "FR-014 (T048 fix): clipSegmentToRect cuts a segment to the pane and drops one wholly outside" {
    const eps = 1e-4;
    const inside = clipSegmentToRect(.{ 1, 2, 3, 4 }, 10, 10).?;
    for (inside, [4]f32{ 1, 2, 3, 4 }) |got, want| try std.testing.expectApproxEqAbs(want, got, eps);
    // Crosses the right edge (x = 10) at y = 5.
    const right = clipSegmentToRect(.{ 5, 0, 15, 10 }, 10, 10).?;
    for (right, [4]f32{ 5, 0, 10, 5 }) |got, want| try std.testing.expectApproxEqAbs(want, got, eps);
    // Crosses the top and bottom edges.
    const tall = clipSegmentToRect(.{ 4, -10, 4, 30 }, 10, 20).?;
    for (tall, [4]f32{ 4, 0, 4, 20 }) |got, want| try std.testing.expectApproxEqAbs(want, got, eps);
    try std.testing.expect(clipSegmentToRect(.{ 11, 0, 20, 5 }, 10, 10) == null);
    try std.testing.expect(clipSegmentToRect(.{ -5, 3, -1, 8 }, 10, 10) == null);
    // Passes by the corner without entering.
    try std.testing.expect(clipSegmentToRect(.{ 8, -5, 15, 2 }, 10, 10) == null);
}

/// Reads `x1`, `y1`, `x2`, `y2` of one `<line ` element.
fn testParseSvgLine(line: []const u8) ![4]f32 {
    var v: [4]f32 = undefined;
    const keys = [_][]const u8{ " x1=\"", " y1=\"", " x2=\"", " y2=\"" };
    for (keys, &v) |k, *out| {
        const start = (std.mem.indexOf(u8, line, k) orelse return error.TestMissingAttribute) + k.len;
        const end = std.mem.indexOfScalarPos(u8, line, start, '"') orelse return error.TestMissingAttribute;
        out.* = try std.fmt.parseFloat(f32, line[start..end]);
    }
    return v;
}

test "FR-014 (T048 fix): side-by-side guide lines stay inside their pane in SVG on llvmpipe" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    const tmp_dir = "/tmp/zvr-video-exporter-fr014-pane-test";
    try testSetupGuideSvgDir(io, gpa, tmp_dir);
    defer std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};

    const cube_paths = [_][]const u8{ tmp_dir ++ "/cube_0.vtk", tmp_dir ++ "/cube_1.vtk", tmp_dir ++ "/cube_2.vtk" };
    var vk = try vk_context.VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = true,
        .prefer_software = true,
        .width = 128,
        .height = 96,
    });
    defer vk.deinit();
    const font_bytes: []const u8 = @embedFile("gen_interface_jp_ttf");
    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, font_bytes, 512);
    defer overlay.deinit();
    var lm: layer_manager.LayerManager = .{};
    defer lm.deinit(gpa);
    _ = try lm.addFromPaths(io, gpa, &cube_paths, null);
    _ = try lm.addFromPaths(io, gpa, &.{tmp_dir ++ "/tri.vtk"}, null);
    _ = try lm.addFromPaths(io, gpa, &.{tmp_dir ++ "/quad.vtk"}, null);
    lm.comparison.layout = .side_by_side;
    vk.display.show_grid_floor = true;
    vk.display.show_bounds_box = true;

    const path = tmp_dir ++ "/side3.svg";
    var res = try exportMedia(io, gpa, &lm.layers.items[0].seq, &vk, &overlay, path, .{
        .width = 640,
        .height = 360,
        .fps = 10,
        .svg_mode = .vector,
        .layers = &lm,
    }, null);
    defer res.deinit(gpa);
    try std.testing.expectEqual(svg_writer.UsedMode.vector, res.svg_used_mode.?);
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(64 * 1024 * 1024));
    defer gpa.free(bytes);

    // The panes as `prepareLayeredSvgFrame` lays them out (2x2, 3 used).
    const grid = layer_manager.computeComparisonPanes(640.0, 360.0, 3);
    try std.testing.expectEqual(@as(usize, 3), grid.count);
    const slack = 0.01; // the writer prints 2 decimals
    var lines: usize = 0;
    var it = std.mem.splitScalar(u8, bytes, '\n');
    while (it.next()) |text| {
        if (std.mem.indexOf(u8, text, "<line ") == null) continue;
        lines += 1;
        const v = try testParseSvgLine(text);
        var in_a_pane = false;
        for (grid.slice()) |pane| {
            const r = pane.rect;
            const w: f32 = @round(r.w);
            const h: f32 = @round(r.h);
            var both = true;
            for ([_][2]f32{ .{ v[0], v[1] }, .{ v[2], v[3] } }) |pt| {
                if (pt[0] < r.x - slack or pt[0] > r.x + w + slack or pt[1] < r.y - slack or pt[1] > r.y + h + slack) both = false;
            }
            if (both) in_a_pane = true;
        }
        if (!in_a_pane) {
            std.debug.print("FR-014 side3: line outside every pane: {s}\n", .{text});
            return error.TestGuideLineOutsidePane;
        }
    }
    try std.testing.expect(lines > 0);
    try std.testing.expect(lines <= 3 * testGuideLineCount(sc011_three_max, guides_on));
    try std.testing.expectEqual(@as(u32, 0), vk.validationErrorCount());
}

test "FR-014 (T048 fix): slice sweep SVG draws the bounding box of the range before the cut on llvmpipe" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    const tmp_dir = "/tmp/zvr-video-exporter-fr014-slice-test";
    try testSetupGuideSvgDir(io, gpa, tmp_dir);
    defer std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};

    const cube_paths = [_][]const u8{ tmp_dir ++ "/cube_0.vtk", tmp_dir ++ "/cube_1.vtk", tmp_dir ++ "/cube_2.vtk" };
    var vk = try vk_context.VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = true,
        .prefer_software = true,
        .width = 128,
        .height = 96,
    });
    defer vk.deinit();
    const font_bytes: []const u8 = @embedFile("gen_interface_jp_ttf");
    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, font_bytes, 512);
    defer overlay.deinit();
    var lm: layer_manager.LayerManager = .{};
    defer lm.deinit(gpa);
    _ = try lm.addFromPaths(io, gpa, &cube_paths, null);
    vk.display.show_bounds_box = true;

    const frames: u32 = 3;
    const path = tmp_dir ++ "/slice.svg";
    var res = try exportMedia(io, gpa, &lm.layers.items[0].seq, &vk, &overlay, path, .{
        .width = 640,
        .height = 360,
        .fps = 10,
        .svg_mode = .vector,
        .mode = .slice_sweep,
        .frame_count = frames,
    }, null);
    defer res.deinit(gpa);
    try std.testing.expectEqual(ExportFormat.animated_svg, res.actual_format);
    try std.testing.expectEqual(frames, res.frames_written);

    // The cube of step 0 before the cut, not the flat cross-section.
    const box = vk.unionVisibleGuideBBox() orelse return error.TestExpectedGuideRange;
    try std.testing.expectEqualSlices(f32, &.{ -1.0, -1.0, -1.0 }, &box.min);
    try std.testing.expectEqualSlices(f32, &.{ 1.0, 1.0, 1.0 }, &box.max);

    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(64 * 1024 * 1024));
    defer gpa.free(bytes);
    var lines: usize = 0;
    var it = std.mem.splitScalar(u8, bytes, '\n');
    while (it.next()) |text| {
        if (std.mem.indexOf(u8, text, "<line ") == null) continue;
        lines += 1;
        const v = try testParseSvgLine(text);
        const len = @sqrt((v[2] - v[0]) * (v[2] - v[0]) + (v[3] - v[1]) * (v[3] - v[1]));
        if (len < 1.0) {
            std.debug.print("FR-014 slice: box edge of length {d}: {s}\n", .{ len, text });
            return error.TestFlatBoundingBox;
        }
    }
    try std.testing.expectEqual(@as(usize, 12) * frames, lines);
    try std.testing.expectEqual(@as(u32, 0), vk.validationErrorCount());
}

// ---------------------------------------------------------------------------
// 011: [Fit] on portrait exports keeps the bbox inside (FR-032, SC-011-12, T051)
// ---------------------------------------------------------------------------

/// The wide plate of SC-011-12 (`tmp/q8/wide.vtk`): x 0..4, y 0..1, z 0.
const sc011_12_plate_bbox: soa.BoundingBox = .{ .min = .{ 0.0, 0.0, 0.0 }, .max = .{ 4.0, 1.0, 0.0 } };

/// Writes the wide plate as two triangles without scalars.
fn testWriteWidePlate(io: std.Io, path: []const u8) !void {
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = "# vtk DataFile Version 3.0\nSC-011-12 wide plate\nASCII\nDATASET POLYDATA\n" ++
        "POINTS 4 float\n0 0 0\n4 0 0\n4 1 0\n0 1 0\nPOLYGONS 2 8\n3 0 1 2\n3 0 2 3\n" });
}

/// Exports the plate (`layers` copies; 2 are side by side) as a front-view PNG
/// without HUD on llvmpipe and returns its pixels (free `rgba` with `gpa`).
fn testExportPlatePng(
    io: std.Io,
    gpa: std.mem.Allocator,
    comptime tmp_dir: []const u8,
    name: []const u8,
    width: u32,
    height: u32,
    layers: usize,
    initial_cam: ?camera.OrbitCamera,
) !TestPngImage {
    const plate_path = tmp_dir ++ "/wide.vtk";
    var vk = try vk_context.VkContext.init(gpa, .{
        .enable_validation = true,
        .require_validation = true,
        .prefer_software = true,
        .width = 128,
        .height = 96,
    });
    defer vk.deinit();
    const font_bytes: []const u8 = @embedFile("gen_interface_jp_ttf");
    var overlay = try studio_overlay.StudioOverlay.init(io, gpa, font_bytes, 512);
    defer overlay.deinit();
    var lm: layer_manager.LayerManager = .{};
    defer lm.deinit(gpa);
    for (0..layers) |_| _ = try lm.addFromPaths(io, gpa, &.{plate_path}, null);
    if (layers >= 2) lm.comparison.layout = .side_by_side;

    var cfg: ExportConfig = .{ .width = width, .height = height, .fps = 10, .preset = .front, .show_hud = false };
    if (layers >= 2) cfg.layers = &lm;
    const path = try std.fmt.allocPrint(gpa, "{s}/{s}.png", .{ tmp_dir, name });
    defer gpa.free(path);
    var res = try exportMedia(io, gpa, &lm.layers.items[0].seq, &vk, &overlay, path, cfg, initial_cam);
    defer res.deinit(gpa);
    try std.testing.expectEqual(ExportFormat.png, res.actual_format);
    try std.testing.expectEqual(@as(u32, 0), vk.validationErrorCount());
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(64 * 1024 * 1024));
    defer gpa.free(bytes);
    const img = try testDecodePngAlloc(gpa, bytes);
    try std.testing.expectEqual(width, img.width);
    try std.testing.expectEqual(height, img.height);
    return img;
}

/// Pixels of column `x` that differ from the background (the top-left pixel)
/// by more than 24 in some channel: where the plate reaches that column.
fn testPlatePixelsInColumn(img: TestPngImage, x: u32) usize {
    const bg = img.rgba[0..3];
    var count: usize = 0;
    for (0..img.height) |y| {
        const px = img.rgba[(y * img.width + x) * 4 ..][0..3];
        for (px, bg) |a, b| {
            if (@abs(@as(i16, a) - @as(i16, b)) > 24) {
                count += 1;
                break;
            }
        }
    }
    return count;
}

test "SC-011-12: portrait and side-by-side front exports keep the wide plate off the edge columns (T051, green in T053)" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    const tmp_dir = "/tmp/zvr-video-exporter-sc011-12-test";
    const cwd = std.Io.Dir.cwd();
    cwd.deleteTree(io, tmp_dir) catch {};
    defer cwd.deleteTree(io, tmp_dir) catch {};
    try cwd.createDirPath(io, tmp_dir);
    try testWriteWidePlate(io, tmp_dir ++ "/wide.vtk");

    const Case = struct { name: []const u8, width: u32, height: u32, layers: usize, columns: []const u32 };
    const cases = [_]Case{
        // 0.5625 wide.
        .{ .name = "tall", .width = 720, .height = 1280, .layers = 1, .columns = &.{ 0, 719 } },
        // Two panes of 640x800 (0.8 wide): the image edges and both sides of the
        // pane border (column 640 holds the 1 px line between the panes).
        .{ .name = "sbs", .width = 1280, .height = 800, .layers = 2, .columns = &.{ 0, 639, 641, 1279 } },
    };
    var cut: u32 = 0;
    for (cases) |case| {
        const img = try testExportPlatePng(io, gpa, tmp_dir, case.name, case.width, case.height, case.layers, null);
        defer gpa.free(img.rgba);
        // The plate is drawn at all (its middle row crosses the image center column).
        try std.testing.expect(testPlatePixelsInColumn(img, case.width / 4) > 0);
        for (case.columns) |x| {
            const n = testPlatePixelsInColumn(img, x);
            if (n != 0) {
                std.debug.print("SC-011-12 {s}: {d} plate pixels in column {d}\n", .{ case.name, n, x });
                cut += 1;
            }
        }
    }
    try std.testing.expectEqual(@as(u32, 0), cut);
}

test "SC-011-12: a landscape 1280x720 front export keeps the fitToBounds distance; the unscaled portrait view cuts the plate" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    const tmp_dir = "/tmp/zvr-video-exporter-sc011-12-keep-test";
    const cwd = std.Io.Dir.cwd();
    cwd.deleteTree(io, tmp_dir) catch {};
    defer cwd.deleteTree(io, tmp_dir) catch {};
    try cwd.createDirPath(io, tmp_dir);
    try testWriteWidePlate(io, tmp_dir ++ "/wide.vtk");

    // 1.78 wide: the fitted camera is `fitToBounds` as it was (FR-012).
    const unscaled = camera.OrbitCamera.fitToBounds(sc011_12_plate_bbox, .front);
    const fitted = try testExportPlatePng(io, gpa, tmp_dir, "wide_fit", 1280, 720, 1, null);
    defer gpa.free(fitted.rgba);
    const given = try testExportPlatePng(io, gpa, tmp_dir, "wide_given", 1280, 720, 1, unscaled);
    defer gpa.free(given.rgba);
    try std.testing.expectEqualSlices(u8, given.rgba, fitted.rgba);
    try std.testing.expectEqual(@as(usize, 0), testPlatePixelsInColumn(fitted, 0));
    try std.testing.expectEqual(@as(usize, 0), testPlatePixelsInColumn(fitted, 1279));

    // The check above can see a cut: without k(a), 720x1280 cuts both ends.
    const tall = try testExportPlatePng(io, gpa, tmp_dir, "tall_given", 720, 1280, 1, unscaled);
    defer gpa.free(tall.rgba);
    try std.testing.expect(testPlatePixelsInColumn(tall, 0) > 0);
    try std.testing.expect(testPlatePixelsInColumn(tall, 719) > 0);
}

// ---------------------------------------------------------------------------
// US3: write failures name the cause and the path (FR-009, FR-010)
// ---------------------------------------------------------------------------

test "FR-009: formatWriteFailure gives one sentence per write error and null without a matching record" {
    const Row = struct { err: anyerror, prefix: []const u8 };
    const permission = "保存先に書き込む権限がありません: ";
    const space = "ディスクの空きが足りません: ";
    const folder = "保存先のフォルダがありません: ";
    const rows = [_]Row{
        .{ .err = error.AccessDenied, .prefix = permission },
        .{ .err = error.PermissionDenied, .prefix = permission },
        .{ .err = error.ReadOnlyFileSystem, .prefix = permission },
        .{ .err = error.NoSpaceLeft, .prefix = space },
        .{ .err = error.DiskQuota, .prefix = space },
        .{ .err = error.FileNotFound, .prefix = folder },
        .{ .err = error.NotDir, .prefix = folder },
        .{ .err = error.NoDevice, .prefix = folder },
        .{ .err = error.NetworkNotFound, .prefix = folder },
        .{ .err = error.PathAlreadyExists, .prefix = folder },
    };
    // The path is shown as given: relative, with spaces and Japanese.
    const path = "出力 dir/x.png";
    var buf: [write_failure_buf_len]u8 = undefined;
    var want_buf: [512]u8 = undefined;
    for (rows) |row| {
        var wf: WriteFailure = .{};
        recordWriteFailure(&wf, path, row.err);
        try std.testing.expect(wf.recorded);
        try std.testing.expectEqualStrings(path, wf.path());
        try std.testing.expectEqualStrings(@errorName(row.err), wf.err_name);
        const want = try std.fmt.bufPrint(&want_buf, "{s}{s}（{s}）", .{ row.prefix, path, @errorName(row.err) });
        const got = formatWriteFailure(&buf, row.err, &wf) orelse {
            std.debug.print("FR-009 {s}: no sentence\n", .{@errorName(row.err)});
            return error.TestExpectedSentence;
        };
        try std.testing.expectEqualStrings(want, got);
    }

    // Nothing recorded.
    const fresh: WriteFailure = .{};
    try std.testing.expect(formatWriteFailure(&buf, error.AccessDenied, &fresh) == null);
    // Recorded for another error (a later failure of a different cause).
    var other: WriteFailure = .{};
    recordWriteFailure(&other, path, error.AccessDenied);
    try std.testing.expect(formatWriteFailure(&buf, error.NoSpaceLeft, &other) == null);
    // An error name outside the table.
    var unknown: WriteFailure = .{};
    recordWriteFailure(&unknown, path, error.OutOfMemory);
    try std.testing.expect(formatWriteFailure(&buf, error.OutOfMemory, &unknown) == null);
    // No record to write into.
    recordWriteFailure(null, path, error.AccessDenied);
    // A path longer than the buffer is cut.
    var long_wf: WriteFailure = .{};
    const long_path: [std.fs.max_path_bytes + 10]u8 = @splat('a');
    recordWriteFailure(&long_wf, &long_path, error.AccessDenied);
    try std.testing.expect(long_wf.recorded);
    try std.testing.expectEqual(long_wf.path_buf.len, long_wf.path_len);
}

/// Formats the sentence of `err` from `wf`, or fails the test naming `what`.
fn expectWriteFailureSentence(wf: *const WriteFailure, err: anyerror, comptime prefix: []const u8, path: []const u8, what: []const u8) !void {
    var buf: [write_failure_buf_len]u8 = undefined;
    var want_buf: [write_failure_buf_len]u8 = undefined;
    const want = try std.fmt.bufPrint(&want_buf, "{s}{s}（{s}）", .{ prefix, path, @errorName(err) });
    const got = formatWriteFailure(&buf, err, wf) orelse {
        std.debug.print("{s}: no sentence for {s} (recorded={}, path=\"{s}\", err_name=\"{s}\")\n", .{ what, @errorName(err), wf.recorded, wf.path(), wf.err_name });
        return error.TestExpectedSentence;
    };
    std.testing.expectEqualStrings(want, got) catch |e| {
        std.debug.print("  ^ {s}\n", .{what});
        return e;
    };
}

test "FR-010: exportMedia creates missing parent folders and records the write that failed on llvmpipe" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = std.Io.Dir.cwd();

    const tmp_dir = "/tmp/zvr-video-exporter-fr010-test";
    cwd.deleteTree(io, tmp_dir) catch {};
    defer cwd.deleteTree(io, tmp_dir) catch {};
    try cwd.createDirPath(io, tmp_dir);

    const step_paths = [_][]const u8{ tmp_dir ++ "/cube_0.vtk", tmp_dir ++ "/cube_1.vtk", tmp_dir ++ "/cube_2.vtk" };
    for (step_paths, 0..) |p, k| try testWriteCubeStep(io, gpa, p, @intCast(k));
    var env: ProgressTestEnv = undefined;
    try env.init(io, gpa, &step_paths);
    defer env.deinit();

    const folder = "保存先のフォルダがありません: ";
    const still: ExportConfig = .{ .width = 64, .height = 64 };
    const anim: ExportConfig = .{ .width = 64, .height = 64, .fps = 10, .frame_count = 3, .mode = .turntable };
    const Case = struct { name: []const u8, cfg: ExportConfig };
    const cases = [_]Case{
        .{ .name = "x.png", .cfg = still },
        .{ .name = "x.jpg", .cfg = still },
        .{ .name = "x.svg", .cfg = still },
        .{ .name = "x.apng", .cfg = anim },
        .{ .name = "x.gif", .cfg = anim },
        .{ .name = "x_anim.svg", .cfg = anim },
        .{ .name = "seq", .cfg = blk: {
            var c = anim;
            c.format = .png_sequence;
            break :blk c;
        } },
    };

    // A missing parent that can be created is created, with nothing recorded.
    for (cases) |case| {
        var wf: WriteFailure = .{};
        var cfg = case.cfg;
        cfg.failure = &wf;
        const path = try std.fmt.allocPrint(gpa, "{s}/new/{s}/deep/{s}", .{ tmp_dir, case.name, case.name });
        defer gpa.free(path);
        var res = try exportMedia(io, gpa, &env.seq, &env.vk, &env.overlay, path, cfg, null);
        defer res.deinit(gpa);
        try std.testing.expect(pathExists(io, res.output_path));
        try std.testing.expect(!wf.recorded);
    }

    // A parent that cannot be created (a file on the way; also fails as root):
    // the folder given to `createDirPath` is recorded.
    try cwd.writeFile(io, .{ .sub_path = tmp_dir ++ "/blocker", .data = "not a folder" });
    for (cases) |case| {
        var wf: WriteFailure = .{};
        var cfg = case.cfg;
        cfg.failure = &wf;
        const path = try std.fmt.allocPrint(gpa, "{s}/blocker/sub/{s}", .{ tmp_dir, case.name });
        defer gpa.free(path);
        if (exportMedia(io, gpa, &env.seq, &env.vk, &env.overlay, path, cfg, null)) |res_ok| {
            var res = res_ok;
            res.deinit(gpa);
            return error.TestExpectedError;
        } else |err| {
            try expectWriteFailureSentence(&wf, err, folder, tmp_dir ++ "/blocker/sub", case.name);
        }
    }

    // A data load failure (FileNotFound) is not a write failure.
    {
        try cwd.writeFile(io, .{ .sub_path = tmp_dir ++ "/gone.vtk", .data = "" });
        var gone = try dataset_sequence.DatasetSequence.openPaths(io, gpa, &.{ step_paths[0], tmp_dir ++ "/gone.vtk" });
        defer gone.deinit();
        try cwd.deleteFile(io, tmp_dir ++ "/gone.vtk");
        var wf: WriteFailure = .{};
        var cfg = anim;
        cfg.mode = .timeseries;
        cfg.frame_count = 2;
        cfg.failure = &wf;
        if (exportMedia(io, gpa, &gone, &env.vk, &env.overlay, tmp_dir ++ "/load.gif", cfg, null)) |res_ok| {
            var res = res_ok;
            res.deinit(gpa);
            return error.TestExpectedError;
        } else |_| {}
        try std.testing.expect(!wf.recorded);
    }

    if (builtin.os.tag == .linux) {
        // A video whose ffmpeg fails is retried as `<name>_frames`; when that
        // folder cannot be created, the folder is reported (spec Edge Cases).
        const fake_fails = tmp_dir ++ "/ffmpeg-fails";
        try writeFakeFfmpeg(io, fake_fails, fake_ffmpeg_fails);
        try cwd.createDirPath(io, tmp_dir ++ "/vid");
        try cwd.writeFile(io, .{ .sub_path = tmp_dir ++ "/vid/clip_frames", .data = "not a folder" });
        var video = anim;
        video.ffmpeg_candidates = &.{.{ .path = fake_fails, .source = .option }};
        {
            var wf: WriteFailure = .{};
            var cfg = video;
            cfg.failure = &wf;
            if (exportMedia(io, gpa, &env.seq, &env.vk, &env.overlay, tmp_dir ++ "/vid/clip.mp4", cfg, null)) |res_ok| {
                var res = res_ok;
                res.deinit(gpa);
                return error.TestExpectedError;
            } else |err| {
                try expectWriteFailureSentence(&wf, err, folder, tmp_dir ++ "/vid/clip_frames", "ffmpeg_failed retry");
            }
        }
        // `.fail`: the ffmpeg output path is recorded, and `FfmpegFailed` has no sentence.
        {
            var wf: WriteFailure = .{};
            var cfg = video;
            cfg.ffmpeg_fallback = .fail;
            cfg.failure = &wf;
            try std.testing.expectError(error.FfmpegFailed, exportMedia(io, gpa, &env.seq, &env.vk, &env.overlay, tmp_dir ++ "/vid/fail.mp4", cfg, null));
            try std.testing.expect(wf.recorded);
            try std.testing.expectEqualStrings(tmp_dir ++ "/vid/fail.mp4", wf.path());
            var buf: [write_failure_buf_len]u8 = undefined;
            try std.testing.expect(formatWriteFailure(&buf, error.FfmpegFailed, &wf) == null);
        }

        // Permission: only as a regular user (`chmod` does not stop root).
        if (std.os.linux.geteuid() != 0) {
            _ = try cwd.createDirPathStatus(io, tmp_dir ++ "/ro", .fromMode(0o555));
            const permission = "保存先に書き込む権限がありません: ";
            for ([_]bool{ false, true }) |with_hook| {
                for ([_][]const u8{ "x.png", "x.gif", "x.svg" }) |name| {
                    var wf: WriteFailure = .{};
                    var rec: ProgressRecorder = .{ .io = io, .gpa = gpa };
                    defer rec.deinit();
                    var cfg = if (std.mem.eql(u8, name, "x.gif")) anim else still;
                    cfg.failure = &wf;
                    // With a hook the GIF file is opened on the writer thread.
                    if (with_hook) cfg.progress = rec.hook();
                    const path = try std.fmt.allocPrint(gpa, "{s}/ro/{s}", .{ tmp_dir, name });
                    defer gpa.free(path);
                    if (exportMedia(io, gpa, &env.seq, &env.vk, &env.overlay, path, cfg, null)) |res_ok| {
                        var res = res_ok;
                        res.deinit(gpa);
                        return error.TestExpectedError;
                    } else |err| {
                        try expectWriteFailureSentence(&wf, err, permission, path, name);
                    }
                }
            }
        } else {
            std.debug.print("FR-009 permission: 未確認（root では chmod が効かない）\n", .{});
        }

        // No space left: `/dev/full` takes the open and fails every write.
        if (pathExists(io, "/dev/full")) {
            const space = "ディスクの空きが足りません: ";
            for ([_]ExportFormat{ .png, .svg }) |format| {
                var wf: WriteFailure = .{};
                var cfg = still;
                cfg.format = format;
                cfg.failure = &wf;
                if (exportMedia(io, gpa, &env.seq, &env.vk, &env.overlay, "/dev/full", cfg, null)) |res_ok| {
                    var res = res_ok;
                    res.deinit(gpa);
                    return error.TestExpectedError;
                } else |err| {
                    try expectWriteFailureSentence(&wf, err, space, "/dev/full", @tagName(format));
                }
            }
        } else {
            std.debug.print("FR-009 no space: 未確認（/dev/full が無い）\n", .{});
        }

        // The record of the failed video is cleared before the PNG-sequence
        // retry: a retry that fails to load data reports no write failure.
        // Large frames fill the pipe, so ffmpeg (which deletes step 2 and exits
        // without reading) breaks it on frame 0 and step 2 is first needed by the retry.
        const fake_rm = tmp_dir ++ "/ffmpeg-rm";
        try writeFakeFfmpeg(io, fake_rm, "rm -f " ++ tmp_dir ++ "/cube_2.vtk\nexit 1");
        {
            var wf: WriteFailure = .{};
            var cfg: ExportConfig = .{ .width = 256, .height = 256, .fps = 10, .frame_count = 3, .mode = .timeseries };
            cfg.ffmpeg_candidates = &.{.{ .path = fake_rm, .source = .option }};
            cfg.failure = &wf;
            if (exportMedia(io, gpa, &env.seq, &env.vk, &env.overlay, tmp_dir ++ "/vid/retry.mp4", cfg, null)) |res_ok| {
                var res = res_ok;
                res.deinit(gpa);
                return error.TestExpectedError;
            } else |err| {
                try std.testing.expectEqual(error.FileNotFound, err);
            }
            // 026: the failed retry leaves no folder, under either name.
            try std.testing.expect(!pathExists(io, tmp_dir ++ "/vid/retry_frames"));
            try std.testing.expect(!pathExists(io, tmp_dir ++ "/vid/.retry_frames.zvr-tmp"));
            try std.testing.expect(!wf.recorded);
        }
    }
    try std.testing.expectEqual(@as(u32, 0), env.vk.validationErrorCount());
}

// ---------------------------------------------------------------------------
// US4: vector SVG over the primitive limit is written as asked and warned (FR-011)
// ---------------------------------------------------------------------------

test "FR-011: formatSvgOverLimit groups digits by 3 with commas" {
    var buf: [svg_over_limit_buf_len]u8 = undefined;
    const tail = "ファイルが大きくなり、開くのに時間がかかることがあります。小さくするには SVG のモードに auto か hybrid を選んでください。";
    try std.testing.expectEqualStrings(
        "ベクターの要素数（28,800）が上限（25,000）を超えています。" ++ tail,
        formatSvgOverLimit(&buf, .{ .count = 28_800, .limit = 25_000 }),
    );
    try std.testing.expectEqualStrings(
        "ベクターの要素数（1,234,567）が上限（100,000）を超えています。" ++ tail,
        formatSvgOverLimit(&buf, .{ .count = 1_234_567, .limit = 100_000 }),
    );
    try std.testing.expectEqualStrings(
        "ベクターの要素数（999）が上限（5）を超えています。" ++ tail,
        formatSvgOverLimit(&buf, .{ .count = 999, .limit = 5 }),
    );
    try std.testing.expectEqualStrings(
        "ベクターの要素数（1,000）が上限（1）を超えています。" ++ tail,
        formatSvgOverLimit(&buf, .{ .count = 1_000, .limit = 1 }),
    );
}

test "FR-011: vector SVG over the limit keeps the vector bytes and reports the count on llvmpipe" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = std.Io.Dir.cwd();

    const tmp_dir = "/tmp/zvr-video-exporter-fr011-test";
    cwd.deleteTree(io, tmp_dir) catch {};
    defer cwd.deleteTree(io, tmp_dir) catch {};
    try cwd.createDirPath(io, tmp_dir);
    const cube_path = tmp_dir ++ "/cube_0.vtk";
    try testWriteCubeStep(io, gpa, cube_path, 0);
    const grid_path = tmp_dir ++ "/grid.vtk";
    try testWriteTriangleGrid(io, gpa, grid_path);

    var env: ProgressTestEnv = undefined;
    try env.init(io, gpa, &.{grid_path});
    defer env.deinit();
    var cube = try dataset_sequence.DatasetSequence.open(io, gpa, cube_path);
    defer cube.deinit();

    const Case = struct {
        name: []const u8,
        seq: *dataset_sequence.DatasetSequence,
        cfg: ExportConfig,
        used: svg_writer.UsedMode,
        /// `null`: no warning. Else the expected limit (the count is checked to exceed it).
        over_limit: ?u32,
    };
    const still: ExportConfig = .{ .width = 64, .height = 64 };
    const anim: ExportConfig = .{ .width = 64, .height = 64, .fps = 10, .frame_count = 3, .mode = .turntable };
    const cases = [_]Case{
        // One image: 28,800 triangles against 25,000.
        .{ .name = "grid_vector.svg", .seq = &env.seq, .cfg = blk: {
            var c = still;
            c.svg_mode = .vector;
            break :blk c;
        }, .used = .vector, .over_limit = svg_writer.default_max_vector_primitives },
        .{ .name = "grid_auto.svg", .seq = &env.seq, .cfg = still, .used = .hybrid, .over_limit = null },
        .{ .name = "grid_hybrid.svg", .seq = &env.seq, .cfg = blk: {
            var c = still;
            c.svg_mode = .hybrid;
            break :blk c;
        }, .used = .hybrid, .over_limit = null },
        .{ .name = "cube_vector.svg", .seq = &cube, .cfg = blk: {
            var c = still;
            c.svg_mode = .vector;
            break :blk c;
        }, .used = .vector, .over_limit = null },
        // `--svg-max-primitives` replaces the limit.
        .{ .name = "cube_vector_max1.svg", .seq = &cube, .cfg = blk: {
            var c = still;
            c.svg_mode = .vector;
            c.svg_max_vector_primitives = 1;
            break :blk c;
        }, .used = .vector, .over_limit = 1 },
        .{ .name = "grid_vector_max30000.svg", .seq = &env.seq, .cfg = blk: {
            var c = still;
            c.svg_mode = .vector;
            c.svg_max_vector_primitives = 30_000;
            break :blk c;
        }, .used = .vector, .over_limit = null },
        // Animated SVG: the total over all frames against 100,000 (3 x 28,800 is within it).
        .{ .name = "grid_anim3.svg", .seq = &env.seq, .cfg = blk: {
            var c = anim;
            c.svg_mode = .vector;
            break :blk c;
        }, .used = .vector, .over_limit = null },
        .{ .name = "grid_anim4.svg", .seq = &env.seq, .cfg = blk: {
            var c = anim;
            c.svg_mode = .vector;
            c.frame_count = 4;
            break :blk c;
        }, .used = .vector, .over_limit = svg_writer.default_max_animated_primitives },
        .{ .name = "cube_anim_max1.svg", .seq = &cube, .cfg = blk: {
            var c = anim;
            c.svg_mode = .vector;
            c.svg_max_vector_primitives = 1;
            break :blk c;
        }, .used = .vector, .over_limit = 1 },
        .{ .name = "cube_anim_auto_max1.svg", .seq = &cube, .cfg = blk: {
            var c = anim;
            c.svg_max_vector_primitives = 1;
            break :blk c;
        }, .used = .hybrid, .over_limit = null },
    };
    for (cases) |case| {
        const path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ tmp_dir, case.name });
        defer gpa.free(path);
        var res = try exportMedia(io, gpa, case.seq, &env.vk, &env.overlay, path, case.cfg, null);
        defer res.deinit(gpa);
        errdefer std.debug.print("  ^ {s}: svg_over_limit = {any}\n", .{ case.name, res.svg_over_limit });
        try std.testing.expectEqual(case.used, res.svg_used_mode.?);
        if (case.over_limit) |limit| {
            const info = res.svg_over_limit orelse return error.TestExpectedSvgOverLimit;
            try std.testing.expectEqual(limit, info.limit);
            try std.testing.expect(info.count > limit);
            const bytes = try cwd.readFileAlloc(io, path, gpa, .limited(64 * 1024 * 1024));
            defer gpa.free(bytes);
            // Written as asked: vector only, one `<polygon` per counted primitive.
            try std.testing.expectEqual(@as(usize, 0), countSubstr(bytes, "<image"));
            try std.testing.expectEqual(info.count, countSubstr(bytes, "<polygon "));
        } else {
            try std.testing.expect(res.svg_over_limit == null);
        }
    }
    try std.testing.expectEqual(@as(u32, 0), env.vk.validationErrorCount());
}

// ---------------------------------------------------------------------------
// US5: format, mode, and folder of CLI / MCP exports (FR-012..FR-014)
// ---------------------------------------------------------------------------

test "SC-009-9: resolveOutputPlan follows contracts/cli-and-mcp.md 1 for every path kind" {
    const Want = union(enum) {
        plan: OutputPlan,
        err: ExportError,
    };
    const Row = struct {
        format: ?ExportFormat = null,
        mode: ?AnimationMode = null,
        path: []const u8,
        is_dir: bool = false,
        path_type: std.fs.path.PathType = .posix,
        steps: u32,
        want: Want,
    };
    const P = struct {
        fn plan(f: ExportFormat, m: AnimationMode, in_place: bool) Want {
            return .{ .plan = .{ .format = f, .mode = m, .sequence_in_place = in_place } };
        }
        fn err(e: ExportError) Want {
            return .{ .err = e };
        }
    };
    const plan = P.plan;
    const fail = P.err;
    const rows = [_]Row{
        // --- No --format (1.2). An existing folder.
        .{ .path = "data/out", .is_dir = true, .steps = 1, .want = plan(.png_sequence, .turntable, true) },
        .{ .path = "data/out", .is_dir = true, .steps = 2, .want = plan(.png_sequence, .timeseries, true) },
        .{ .path = "data/out", .is_dir = true, .mode = .snapshot, .steps = 2, .want = fail(error.FormatModeMismatch) },
        .{ .path = "data/out", .is_dir = true, .mode = .turntable, .steps = 10, .want = plan(.png_sequence, .turntable, true) },
        .{ .path = "data/out", .is_dir = true, .mode = .slice_sweep, .steps = 1, .want = plan(.png_sequence, .slice_sweep, true) },
        .{ .path = "data/out", .is_dir = true, .mode = .timeseries, .steps = 10, .want = plan(.png_sequence, .timeseries, true) },
        // A folder wins over its extension-like name.
        .{ .path = "shots.png", .is_dir = true, .steps = 10, .want = plan(.png_sequence, .timeseries, true) },
        // A path that ends with a separator (the folder may not exist yet).
        .{ .path = "out/", .steps = 10, .want = plan(.png_sequence, .timeseries, true) },
        .{ .path = "out/", .steps = 1, .want = plan(.png_sequence, .turntable, true) },
        .{ .path = "out/", .mode = .snapshot, .steps = 1, .want = fail(error.FormatModeMismatch) },
        .{ .path = "out/", .mode = .slice_sweep, .steps = 10, .want = plan(.png_sequence, .slice_sweep, true) },
        .{ .path = "out/", .path_type = .windows, .steps = 10, .want = plan(.png_sequence, .timeseries, true) },
        .{ .path = "out\\", .path_type = .windows, .steps = 10, .want = plan(.png_sequence, .timeseries, true) },
        .{ .path = "out\\", .path_type = .windows, .mode = .snapshot, .steps = 10, .want = fail(error.FormatModeMismatch) },
        // On POSIX `\` is a file name character: no extension.
        .{ .path = "out\\", .steps = 10, .want = fail(error.UnknownOutputExtension) },
        .{ .path = "out\\", .mode = .turntable, .steps = 10, .want = fail(error.UnknownOutputExtension) },
        // Still extensions.
        .{ .path = "x.png", .steps = 10, .want = plan(.png, .snapshot, false) },
        .{ .path = "x.png", .mode = .snapshot, .steps = 10, .want = plan(.png, .snapshot, false) },
        .{ .path = "x.png", .mode = .turntable, .steps = 1, .want = plan(.png_sequence, .turntable, false) },
        .{ .path = "x.png", .mode = .timeseries, .steps = 10, .want = plan(.png_sequence, .timeseries, false) },
        .{ .path = "x.jpg", .steps = 1, .want = plan(.jpg, .snapshot, false) },
        .{ .path = "x.JPEG", .steps = 10, .want = plan(.jpg, .snapshot, false) },
        .{ .path = "x.jpeg", .mode = .slice_sweep, .steps = 10, .want = plan(.png_sequence, .slice_sweep, false) },
        .{ .path = "x.ppm", .steps = 10, .want = plan(.ppm, .snapshot, false) },
        .{ .path = "x.ppm", .mode = .turntable, .steps = 10, .want = plan(.png_sequence, .turntable, false) },
        .{ .path = "x.svg", .steps = 10, .want = plan(.svg, .snapshot, false) },
        .{ .path = "x.SVG", .mode = .snapshot, .steps = 1, .want = plan(.svg, .snapshot, false) },
        .{ .path = "x.svg", .mode = .turntable, .steps = 10, .want = plan(.animated_svg, .turntable, false) },
        .{ .path = "x.svg", .mode = .timeseries, .steps = 10, .want = plan(.animated_svg, .timeseries, false) },
        // Moving extensions.
        .{ .path = "x.apng", .steps = 1, .want = plan(.apng, .turntable, false) },
        .{ .path = "x.apng", .steps = 2, .want = plan(.apng, .timeseries, false) },
        .{ .path = "x.apng", .mode = .snapshot, .steps = 2, .want = fail(error.FormatModeMismatch) },
        .{ .path = "x.apng", .mode = .slice_sweep, .steps = 2, .want = plan(.apng, .slice_sweep, false) },
        .{ .path = "x.gif", .steps = 10, .want = plan(.gif, .timeseries, false) },
        .{ .path = "x.gif", .steps = 1, .want = plan(.gif, .turntable, false) },
        .{ .path = "x.gif", .mode = .snapshot, .steps = 1, .want = fail(error.FormatModeMismatch) },
        .{ .path = "x.MP4", .steps = 10, .want = plan(.mp4, .timeseries, false) },
        .{ .path = "x.mp4", .steps = 1, .want = plan(.mp4, .turntable, false) },
        .{ .path = "x.mp4", .mode = .turntable, .steps = 10, .want = plan(.mp4, .turntable, false) },
        .{ .path = "x.mp4", .mode = .snapshot, .steps = 10, .want = fail(error.FormatModeMismatch) },
        .{ .path = "x.webm", .steps = 10, .want = plan(.webm, .timeseries, false) },
        .{ .path = "x.webm", .mode = .timeseries, .steps = 1, .want = plan(.webm, .timeseries, false) },
        .{ .path = "x.mkv", .steps = 1, .want = plan(.mkv, .turntable, false) },
        .{ .path = "x.mkv", .mode = .snapshot, .steps = 1, .want = fail(error.FormatModeMismatch) },
        .{ .path = "dir.d/x.gif", .steps = 10, .want = plan(.gif, .timeseries, false) },
        // Unknown extensions and none (FR-013), whatever the mode.
        .{ .path = "x.xyz", .steps = 10, .want = fail(error.UnknownOutputExtension) },
        .{ .path = "x.xyz", .mode = .snapshot, .steps = 10, .want = fail(error.UnknownOutputExtension) },
        .{ .path = "x.xyz", .mode = .turntable, .steps = 1, .want = fail(error.UnknownOutputExtension) },
        .{ .path = "out", .steps = 10, .want = fail(error.UnknownOutputExtension) },
        .{ .path = "out", .mode = .snapshot, .steps = 1, .want = fail(error.UnknownOutputExtension) },
        .{ .path = "out", .mode = .timeseries, .steps = 10, .want = fail(error.UnknownOutputExtension) },
        .{ .path = "a.b/out", .steps = 10, .want = fail(error.UnknownOutputExtension) },
        .{ .path = "a.b\\out", .path_type = .windows, .steps = 10, .want = fail(error.UnknownOutputExtension) },
        .{ .path = "x.xyz", .path_type = .windows, .steps = 10, .want = fail(error.UnknownOutputExtension) },
        .{ .path = "", .steps = 10, .want = fail(error.InvalidOutputPath) },
        .{ .path = "", .mode = .turntable, .steps = 10, .want = fail(error.InvalidOutputPath) },

        // --- With --format (1.3): the extension is not looked at.
        .{ .format = .png, .path = "x.xyz", .steps = 10, .want = plan(.png, .snapshot, false) },
        .{ .format = .png, .path = "out", .mode = .snapshot, .steps = 10, .want = plan(.png, .snapshot, false) },
        .{ .format = .png, .path = "x.png", .mode = .turntable, .steps = 10, .want = fail(error.FormatModeMismatch) },
        .{ .format = .jpg, .path = "x.gif", .steps = 1, .want = plan(.jpg, .snapshot, false) },
        .{ .format = .ppm, .path = "x.ppm", .mode = .timeseries, .steps = 10, .want = fail(error.FormatModeMismatch) },
        .{ .format = .svg, .path = "x", .steps = 10, .want = plan(.svg, .snapshot, false) },
        .{ .format = .svg, .path = "x", .mode = .turntable, .steps = 10, .want = plan(.animated_svg, .turntable, false) },
        .{ .format = .gif, .path = "x.xyz", .steps = 10, .want = plan(.gif, .timeseries, false) },
        .{ .format = .gif, .path = "x.xyz", .steps = 1, .want = plan(.gif, .turntable, false) },
        .{ .format = .gif, .path = "x.gif", .mode = .snapshot, .steps = 10, .want = fail(error.FormatModeMismatch) },
        .{ .format = .gif, .path = "x.png", .mode = .slice_sweep, .steps = 10, .want = plan(.gif, .slice_sweep, false) },
        // Only `png-seq` writes into a folder.
        .{ .format = .gif, .path = "out/", .steps = 10, .want = plan(.gif, .timeseries, false) },
        .{ .format = .apng, .path = "out", .steps = 2, .want = plan(.apng, .timeseries, false) },
        .{ .format = .animated_svg, .path = "x.svg", .steps = 1, .want = plan(.animated_svg, .turntable, false) },
        .{ .format = .animated_svg, .path = "x.svg", .mode = .snapshot, .steps = 1, .want = fail(error.FormatModeMismatch) },
        .{ .format = .mp4, .path = "out", .steps = 10, .want = plan(.mp4, .timeseries, false) },
        .{ .format = .webm, .path = "x.webm", .mode = .snapshot, .steps = 10, .want = fail(error.FormatModeMismatch) },
        .{ .format = .mkv, .path = "x.mp4", .mode = .turntable, .steps = 10, .want = plan(.mkv, .turntable, false) },
        .{ .format = .png_sequence, .path = "out/", .steps = 10, .want = plan(.png_sequence, .timeseries, true) },
        .{ .format = .png_sequence, .path = "data/out", .is_dir = true, .mode = .turntable, .steps = 10, .want = plan(.png_sequence, .turntable, true) },
        .{ .format = .png_sequence, .path = "out\\", .path_type = .windows, .steps = 1, .want = plan(.png_sequence, .turntable, true) },
        .{ .format = .png_sequence, .path = "out\\", .steps = 1, .want = plan(.png_sequence, .turntable, false) },
        .{ .format = .png_sequence, .path = "out", .steps = 1, .want = plan(.png_sequence, .turntable, false) },
        .{ .format = .png_sequence, .path = "x.png", .steps = 10, .want = plan(.png_sequence, .timeseries, false) },
        .{ .format = .png_sequence, .path = "out/", .mode = .snapshot, .steps = 10, .want = fail(error.FormatModeMismatch) },
        .{ .format = .png, .path = "", .steps = 10, .want = fail(error.InvalidOutputPath) },
    };

    var bad: u32 = 0;
    for (rows, 0..) |row, i| {
        const got = resolveOutputPlan(row.format, row.mode, row.path, row.is_dir, row.path_type, row.steps);
        const ok = switch (row.want) {
            .plan => |want| if (got) |p| std.meta.eql(p, want) else |_| false,
            .err => |want| if (got) |_| false else |e| e == want,
        };
        if (!ok) {
            std.debug.print("row {d}: format={?t} mode={?t} path=\"{s}\" dir={} {t} steps={d}: want {any}, got {any}\n", .{
                i, row.format, row.mode, row.path, row.is_dir, row.path_type, row.steps, row.want, got,
            });
            bad += 1;
        }
    }
    try std.testing.expectEqual(@as(u32, 0), bad);
}

test "SC-009-11: formatUnknownExtension names the option of each entry and the folder hint" {
    var buf: [unknown_extension_buf_len]u8 = undefined;
    try std.testing.expectEqualStrings(
        "出力の拡張子から形式を決められません: out.xyz（UnknownOutputExtension）。--format で形式を指定してください。",
        formatUnknownExtension(&buf, "out.xyz", .cli),
    );
    try std.testing.expectEqualStrings(
        "出力の拡張子から形式を決められません: out.xyz（UnknownOutputExtension）。format で形式を指定してください。",
        formatUnknownExtension(&buf, "out.xyz", .mcp),
    );
    // No extension: add how to name a folder.
    try std.testing.expectEqualStrings(
        "出力の拡張子から形式を決められません: data/out（UnknownOutputExtension）。--format で形式を指定してください。フォルダに書くときは、出力の末尾に / を付けてください。",
        formatUnknownExtension(&buf, "data/out", .cli),
    );
    try std.testing.expectEqualStrings(
        "出力の拡張子から形式を決められません: a.b/out（UnknownOutputExtension）。format で形式を指定してください。フォルダに書くときは、出力の末尾に / を付けてください。",
        formatUnknownExtension(&buf, "a.b/out", .mcp),
    );
}

test "SC-009-10: exportMedia writes a PNG sequence into the folder with sequence_in_place on llvmpipe" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = std.Io.Dir.cwd();

    const tmp_dir = "/tmp/zvr-video-exporter-sc009-10-test";
    cwd.deleteTree(io, tmp_dir) catch {};
    defer cwd.deleteTree(io, tmp_dir) catch {};
    try cwd.createDirPath(io, tmp_dir ++ "/existing");
    const cube_path = tmp_dir ++ "/cube_0.vtk";
    try testWriteCubeStep(io, gpa, cube_path, 0);
    var env: ProgressTestEnv = undefined;
    try env.init(io, gpa, &.{cube_path});
    defer env.deinit();

    const anim: ExportConfig = .{ .width = 64, .height = 64, .fps = 10, .frame_count = 3, .mode = .turntable };
    // `-o <dir>/` (created) and `-o <existing dir>`: the frames go straight into the folder.
    for ([_][]const u8{ tmp_dir ++ "/made/", tmp_dir ++ "/existing" }) |path| {
        var cfg = anim;
        cfg.format = .png_sequence;
        cfg.sequence_in_place = true;
        var res = try exportMedia(io, gpa, &env.seq, &env.vk, &env.overlay, path, cfg, null);
        defer res.deinit(gpa);
        try std.testing.expectEqual(ExportFormat.png_sequence, res.actual_format);
        try std.testing.expectEqualStrings(path, res.output_path);
        var name_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        for (0..3) |fi| {
            const frame = try sequenceFramePath(&name_buf, path, anim.frame_count, @intCast(fi));
            try std.testing.expect(pathExists(io, frame));
        }
    }
    try std.testing.expect(!pathExists(io, tmp_dir ++ "/made_frames"));
    try std.testing.expect(!pathExists(io, tmp_dir ++ "/existing_frames"));

    // Without it the name stays `<name>_frames` (also `-o out_dir/` as before 009).
    {
        var cfg = anim;
        cfg.format = .png_sequence;
        var res = try exportMedia(io, gpa, &env.seq, &env.vk, &env.overlay, tmp_dir ++ "/plain", cfg, null);
        defer res.deinit(gpa);
        try std.testing.expectEqualStrings(tmp_dir ++ "/plain_frames", res.output_path);
    }
    // A video that falls back to a PNG sequence keeps `<name>_frames`.
    {
        var cfg = anim;
        cfg.sequence_in_place = true;
        cfg.ffmpeg_candidates = &.{.{ .path = "zvr-no-such-ffmpeg-binary-for-test", .source = .option }};
        var res = try exportMedia(io, gpa, &env.seq, &env.vk, &env.overlay, tmp_dir ++ "/clip.mp4", cfg, null);
        defer res.deinit(gpa);
        try std.testing.expectEqual(FallbackReason.ffmpeg_not_found, res.fallback_reason);
        try std.testing.expectEqualStrings(tmp_dir ++ "/clip_frames", res.output_path);
        try std.testing.expect(pathExists(io, tmp_dir ++ "/clip_frames/frame_0000.png"));
    }
    try std.testing.expectEqual(@as(u32, 0), env.vk.validationErrorCount());
}

test "SC-009-6: resolveNonClobberPathAlloc keeps a path whose way passes through a file" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = std.Io.Dir.cwd();
    const tmp_dir = "/tmp/zvr-video-exporter-nonclobber-notdir-test";
    cwd.deleteTree(io, tmp_dir) catch {};
    defer cwd.deleteTree(io, tmp_dir) catch {};
    try cwd.createDirPath(io, tmp_dir);
    try cwd.writeFile(io, .{ .sub_path = tmp_dir ++ "/afile", .data = "not a folder" });
    // Nothing can exist under a file (`NotDir`), so the path is free and the
    // export reaches the folder failure (FR-009) instead of `PathAlreadyExists`.
    const want = tmp_dir ++ "/afile/sub/zvr_export.png";
    const got = try resolveNonClobberPathAlloc(io, gpa, want);
    defer gpa.free(got);
    try std.testing.expectEqualStrings(want, got);
}

test "write_failure_buf_len and svg_over_limit_buf_len hold the longest sentences" {
    // The longest cause and error name with a path of `max_path_bytes`.
    var wf: WriteFailure = .{};
    const long_path: [std.fs.max_path_bytes]u8 = @splat('a');
    recordWriteFailure(&wf, &long_path, error.ReadOnlyFileSystem);
    var wf_buf: [write_failure_buf_len]u8 = undefined;
    const sentence = formatWriteFailure(&wf_buf, error.ReadOnlyFileSystem, &wf) orelse return error.TestExpectedSentence;
    try std.testing.expect(std.mem.endsWith(u8, sentence, "（ReadOnlyFileSystem）"));

    var svg_buf: [svg_over_limit_buf_len]u8 = undefined;
    const warning = formatSvgOverLimit(&svg_buf, .{ .count = std.math.maxInt(usize), .limit = std.math.maxInt(u32) });
    try std.testing.expect(std.mem.startsWith(u8, warning, "ベクターの要素数（"));
    try std.testing.expect(std.mem.endsWith(u8, warning, "選んでください。"));
}

test "SC-009-11: formatUnknownExtension cuts the head of a path too long for the buffer and keeps the file name" {
    var buf: [unknown_extension_buf_len]u8 = undefined;
    const head = "前";
    const Case = struct { tail: []const u8, entry: MessageEntry, ending: []const u8 };
    const cases = [_]Case{
        .{ .tail = "/clip.xyz", .entry = .cli, .ending = "clip.xyz（UnknownOutputExtension）。--format で形式を指定してください。" },
        .{ .tail = "/clip.xyz", .entry = .mcp, .ending = "clip.xyz（UnknownOutputExtension）。format で形式を指定してください。" },
        .{ .tail = "/out", .entry = .cli, .ending = "/out（UnknownOutputExtension）。--format で形式を指定してください。フォルダに書くときは、出力の末尾に / を付けてください。" },
    };
    for (cases) |case| {
        // Longer than the whole buffer, from a multi-byte character so the cut
        // must land on a character boundary.
        var path_buf: [unknown_extension_buf_len + 64]u8 = undefined;
        var len: usize = 0;
        while (len + head.len + case.tail.len <= path_buf.len) : (len += head.len) @memcpy(path_buf[len..][0..head.len], head);
        @memcpy(path_buf[len..][0..case.tail.len], case.tail);
        const path = path_buf[0 .. len + case.tail.len];
        try std.testing.expect(path.len > buf.len);

        const got = formatUnknownExtension(&buf, path, case.entry);
        try std.testing.expect(got.len > 0);
        try std.testing.expect(got.len <= buf.len);
        try std.testing.expect(std.unicode.utf8ValidateSlice(got));
        try std.testing.expect(std.mem.startsWith(u8, got, "出力の拡張子から形式を決められません: …" ++ head));
        try std.testing.expect(std.mem.endsWith(u8, got, case.ending));
    }
}

/// Sets the permission bits of the folder `path` (test-only).
fn testSetDirMode(io: std.Io, path: []const u8, mode: std.posix.mode_t) !void {
    var dir = try std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true });
    defer dir.close(io);
    try dir.setPermissions(io, .fromMode(mode));
}

test "SC-009-6: resolveNonClobberPathAlloc keeps a path in a folder that cannot be searched, and nothing is overwritten" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    if (std.os.linux.geteuid() == 0) {
        std.debug.print("SC-009-6 no search permission: 未確認（root では chmod が効かない）\n", .{});
        return;
    }
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = std.Io.Dir.cwd();
    const tmp_dir = "/tmp/zvr-video-exporter-nonclobber-noexec-test";
    cwd.deleteTree(io, tmp_dir) catch {};
    defer cwd.deleteTree(io, tmp_dir) catch {};
    const locked = tmp_dir ++ "/locked";
    try cwd.createDirPath(io, locked);
    const taken = locked ++ "/zvr_export.png";
    try cwd.writeFile(io, .{ .sub_path = taken, .data = "keep me" });
    try testSetDirMode(io, locked, 0o600);
    defer testSetDirMode(io, locked, 0o755) catch {};

    // Read and write, but no search (x): whether the file exists cannot be
    // told, so the export goes on and fails at the write (FR-009) instead of
    // `PathAlreadyExists`.
    const got = try resolveNonClobberPathAlloc(io, gpa, taken);
    defer gpa.free(got);
    try std.testing.expectEqualStrings(taken, got);
    // Nothing under the folder can be opened for writing, so the existing file
    // is never overwritten.
    try std.testing.expectError(error.AccessDenied, cwd.writeFile(io, .{ .sub_path = got, .data = "overwritten" }));
    try testSetDirMode(io, locked, 0o755);
    const kept = try cwd.readFileAlloc(io, taken, gpa, .limited(64));
    defer gpa.free(kept);
    try std.testing.expectEqualStrings("keep me", kept);
    // A searchable folder still numbers past the existing file.
    const next = try resolveNonClobberPathAlloc(io, gpa, taken);
    defer gpa.free(next);
    try std.testing.expectEqualStrings(locked ++ "/zvr_export_001.png", next);
}

// ---------------------------------------------------------------------------
// 010 US3: PNG-sequence names sort in frame order past 9,999 frames (FR-010, FR-012)
// ---------------------------------------------------------------------------

test "SC-010-7: sequenceFramePath pads to max(4, digits of total_frames)" {
    const Row = struct { total: u32, idx: u32, want: []const u8 };
    const rows = [_]Row{
        .{ .total = 1, .idx = 0, .want = "d/frame_0000.png" },
        .{ .total = 9_999, .idx = 0, .want = "d/frame_0000.png" },
        .{ .total = 9_999, .idx = 9_998, .want = "d/frame_9998.png" },
        .{ .total = 10_000, .idx = 0, .want = "d/frame_00000.png" },
        .{ .total = 10_000, .idx = 9_999, .want = "d/frame_09999.png" },
        .{ .total = 99_999, .idx = 0, .want = "d/frame_00000.png" },
        .{ .total = 99_999, .idx = 99_998, .want = "d/frame_99998.png" },
        .{ .total = 100_000, .idx = 0, .want = "d/frame_000000.png" },
        .{ .total = 100_000, .idx = 99_999, .want = "d/frame_099999.png" },
        .{ .total = 999_999, .idx = 0, .want = "d/frame_000000.png" },
        .{ .total = 999_999, .idx = 999_998, .want = "d/frame_999998.png" },
        .{ .total = std.math.maxInt(u32), .idx = 0, .want = "d/frame_0000000000.png" },
        .{ .total = std.math.maxInt(u32), .idx = std.math.maxInt(u32) - 1, .want = "d/frame_4294967294.png" },
    };
    var buf: [64]u8 = undefined;
    for (rows) |row| {
        errdefer std.debug.print("  ^ total = {d}, idx = {d}\n", .{ row.total, row.idx });
        try std.testing.expectEqualStrings(row.want, try sequenceFramePath(&buf, "d", row.total, row.idx));
    }
}

test "SC-010-7: sequenceFramePath names sort in frame order" {
    // First, last, and both sides of every digit boundary of each export.
    const totals = [_]u32{ 9_999, 10_000, 20_000, 100_000 };
    const probes = [_]u32{ 0, 9, 99, 999, 9_999, 99_999 };
    var a_buf: [64]u8 = undefined;
    var b_buf: [64]u8 = undefined;
    for (totals) |total| {
        var pairs: [probes.len + 2][2]u32 = undefined;
        var n: usize = 0;
        for (probes) |p| {
            if (p + 1 >= total) continue;
            pairs[n] = .{ p, p + 1 };
            n += 1;
        }
        pairs[n] = .{ total - 2, total - 1 };
        pairs[n + 1] = .{ 0, total - 1 };
        n += 2;
        for (pairs[0..n]) |pair| {
            const a = try sequenceFramePath(&a_buf, "d", total, pair[0]);
            const b = try sequenceFramePath(&b_buf, "d", total, pair[1]);
            errdefer std.debug.print("  ^ total = {d}: {s} vs {s}\n", .{ total, a, b });
            try std.testing.expect(a.len == b.len);
            try std.testing.expect(std.mem.lessThan(u8, a, b));
        }
    }
}

test "SC-010-7: sequenceFramePath returns NameTooLong when buf is too small" {
    const name = "dir/frame_00000.png";
    var buf: [name.len]u8 = undefined;
    try std.testing.expectEqualStrings(name, try sequenceFramePath(&buf, "dir", 10_000, 0));
    try std.testing.expectError(error.NameTooLong, sequenceFramePath(buf[0 .. name.len - 1], "dir", 10_000, 0));
    try std.testing.expectError(error.NameTooLong, sequenceFramePath(buf[0..0], "dir", 1, 0));
}

test "SC-010-7: FrameSink names PNG-sequence frames by the total frame count" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = std.Io.Dir.cwd();
    const tmp_dir = "/tmp/zvr-video-exporter-sc010-7-sink-test";
    cwd.deleteTree(io, tmp_dir) catch {};
    defer cwd.deleteTree(io, tmp_dir) catch {};

    const Case = struct { total: u32, dir: []const u8, names: [3][]const u8, absent: []const u8 };
    const cases = [_]Case{
        .{ .total = 10_000, .dir = tmp_dir ++ "/t10000", .names = .{
            "frame_00000.png", "frame_00001.png", "frame_00002.png",
        }, .absent = "frame_0000.png" },
        .{ .total = 9_999, .dir = tmp_dir ++ "/t9999", .names = .{
            "frame_0000.png", "frame_0001.png", "frame_0002.png",
        }, .absent = "frame_00000.png" },
    };
    const rgba: [2 * 2 * 4]u8 = @splat(255);
    for (cases) |case| {
        errdefer std.debug.print("  ^ total = {d}\n", .{case.total});
        // Writes only 3 frames: the names depend on `total_frames`, not on what was written.
        var sink: FrameSink = undefined;
        try sink.open(SinkSettings.init(io, gpa, .{ .width = 2, .height = 2 }, case.total), .{ .png_sequence = case.dir });
        defer sink.deinit();
        for (0..3) |i| try sink.writeFrame(@intCast(i), &rgba);
        _ = try sink.finish();

        for (case.names) |name| {
            const path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ case.dir, name });
            defer gpa.free(path);
            errdefer std.debug.print("  ^ missing {s}\n", .{path});
            _ = try cwd.statFile(io, path, .{});
        }
        const absent = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ case.dir, case.absent });
        defer gpa.free(absent);
        try std.testing.expectError(error.FileNotFound, cwd.statFile(io, absent, .{}));
    }
}

// ---------------------------------------------------------------------------
// 010 US1: no upper limit on the frame count (FR-001..FR-004)
// ---------------------------------------------------------------------------

test "SC-010-1: validateConfig accepts any frame count from 1 and rejects 0" {
    for ([_]u32{ 1, 10_000, 10_001, 20_000, std.math.maxInt(u32) }) |n| {
        for ([_][]const u8{ "out.png", "out.gif", "out.svg", "out_dir/", "out.mp4" }) |path| {
            errdefer std.debug.print("  ^ frame_count = {d}, path = {s}\n", .{ n, path });
            try validateConfig(.{ .frame_count = n, .mode = .turntable }, path, 1);
        }
    }
    try std.testing.expectError(error.InvalidExportConfig, validateConfig(.{ .frame_count = 0 }, "out.png", 1));
    try std.testing.expectError(error.InvalidExportConfig, validateConfig(.{ .frame_count = 0, .mode = .turntable }, "out.gif", 1));
}

test "SC-010-1: resolveFrameCount follows contracts/cli-and-mcp.md 2" {
    const Row = struct { explicit: ?u32, mode: AnimationMode, steps: u32, want: u32 };
    const rows = [_]Row{
        // Given: that value, for every mode (0 is rejected later by validateConfig / MCP).
        .{ .explicit = 5_000, .mode = .timeseries, .steps = 20_000, .want = 5_000 },
        .{ .explicit = 20_000, .mode = .timeseries, .steps = 30, .want = 20_000 },
        .{ .explicit = 0, .mode = .timeseries, .steps = 30, .want = 0 },
        .{ .explicit = 0, .mode = .turntable, .steps = 1, .want = 0 },
        .{ .explicit = std.math.maxInt(u32), .mode = .slice_sweep, .steps = 1, .want = std.math.maxInt(u32) },
        .{ .explicit = 7, .mode = .snapshot, .steps = 3, .want = 7 },
        // Omitted, timeseries: one frame per step, at least 1, not capped.
        .{ .explicit = null, .mode = .timeseries, .steps = 20_000, .want = 20_000 },
        .{ .explicit = null, .mode = .timeseries, .steps = 30, .want = 30 },
        .{ .explicit = null, .mode = .timeseries, .steps = 0, .want = 1 },
        .{ .explicit = null, .mode = .timeseries, .steps = std.math.maxInt(u32), .want = std.math.maxInt(u32) },
        // Omitted, other modes: the `ExportConfig.frame_count` default.
        .{ .explicit = null, .mode = .turntable, .steps = 20_000, .want = 60 },
        .{ .explicit = null, .mode = .slice_sweep, .steps = 20_000, .want = 60 },
        .{ .explicit = null, .mode = .snapshot, .steps = 20_000, .want = 60 },
    };
    for (rows) |row| {
        errdefer std.debug.print("  ^ explicit = {?d}, mode = {t}, steps = {d}\n", .{ row.explicit, row.mode, row.steps });
        try std.testing.expectEqual(row.want, resolveFrameCount(row.explicit, row.mode, row.steps));
    }
    try std.testing.expectEqual((ExportConfig{}).frame_count, resolveFrameCount(null, .turntable, 1));
}

// ---------------------------------------------------------------------------
// 010 US2: APNG is written to the file frame by frame (FR-006, FR-008, FR-009, FR-011)
// ---------------------------------------------------------------------------

/// Runs `exportMedia` with `cfg` and expects it to fail with the EXP-020
/// sentence `<prefix><path>（<error name>）` (010 SC-010-6).
fn expectExportWriteFailure(
    io: std.Io,
    gpa: std.mem.Allocator,
    seq: *dataset_sequence.DatasetSequence,
    env: *ProgressTestEnv,
    output_path: []const u8,
    cfg_in: ExportConfig,
    comptime prefix: []const u8,
    path: []const u8,
    what: []const u8,
) !void {
    var wf: WriteFailure = .{};
    var cfg = cfg_in;
    cfg.failure = &wf;
    if (exportMedia(io, gpa, seq, &env.vk, &env.overlay, output_path, cfg, null)) |res_ok| {
        var res = res_ok;
        res.deinit(gpa);
        return error.TestExpectedError;
    } else |err| {
        try expectWriteFailureSentence(&wf, err, prefix, path, what);
    }
}

/// Opens `[step 0, a step whose file is gone]`: frame 1 of a 2-frame
/// timeseries fails to load with `FileNotFound`, after frame 0 was written.
/// Step 0 is the cube, or the `test_grid_cells` triangle grid with `grid`.
fn testOpenSeqMissingStep1(io: std.Io, gpa: std.mem.Allocator, dir: []const u8, grid: bool) !dataset_sequence.DatasetSequence {
    var p0_buf: [256]u8 = undefined;
    var p1_buf: [256]u8 = undefined;
    const p0 = try std.fmt.bufPrint(&p0_buf, "{s}/step_0.vtk", .{dir});
    const p1 = try std.fmt.bufPrint(&p1_buf, "{s}/step_1.vtk", .{dir});
    if (grid) try testWriteTriangleGrid(io, gpa, p0) else try testWriteCubeStep(io, gpa, p0, 0);
    try testWriteCubeStep(io, gpa, p1, 1);
    var seq = try dataset_sequence.DatasetSequence.openPaths(io, gpa, &.{ p0, p1 });
    errdefer seq.deinit();
    try std.Io.Dir.cwd().deleteFile(io, p1);
    return seq;
}

test "SC-010-6: APNG checks the frame count, opens the file first, and (026) keeps the file of the same name on llvmpipe" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = std.Io.Dir.cwd();

    const tmp_dir = "/tmp/zvr-video-exporter-sc010-6-apng-test";
    cwd.deleteTree(io, tmp_dir) catch {};
    defer cwd.deleteTree(io, tmp_dir) catch {};
    try cwd.createDirPath(io, tmp_dir);

    const step_paths = [_][]const u8{ tmp_dir ++ "/cube_0.vtk", tmp_dir ++ "/cube_1.vtk", tmp_dir ++ "/cube_2.vtk" };
    for (step_paths, 0..) |p, k| try testWriteCubeStep(io, gpa, p, @intCast(k));
    var env: ProgressTestEnv = undefined;
    try env.init(io, gpa, &step_paths);
    defer env.deinit();

    const anim: ExportConfig = .{ .width = 64, .height = 64, .fps = 10, .frame_count = 3, .mode = .turntable };
    // 128x128 stored frames are about 64KB each, so the 16KB buffer is first
    // written out while frame 0 is added (before frame 1 is loaded).
    const big: ExportConfig = .{
        .width = 128,
        .height = 128,
        .fps = 10,
        .frame_count = 2,
        .mode = .timeseries,
        .png_compression = .store,
    };

    // FR-008: the same bytes as before 010 also when the file is written on the
    // writer thread (with a hook).
    {
        var rec: ProgressRecorder = .{ .io = io, .gpa = gpa };
        defer rec.deinit();
        var cfg = anim;
        cfg.progress = rec.hook();
        const path = tmp_dir ++ "/hook.apng";
        var res = try exportMedia(io, gpa, &env.seq, &env.vk, &env.overlay, path, cfg, null);
        defer res.deinit(gpa);
        try std.testing.expectEqual(ExportFormat.apng, res.actual_format);
        const bytes = try cwd.readFileAlloc(io, path, gpa, .limited(64 * 1024 * 1024));
        defer gpa.free(bytes);
        try std.testing.expectEqual(sc010_5_apng_default_loop0, std.hash.Wyhash.hash(0, bytes));
        _ = try expectProgressReports(rec.reports.items, 3);
    }

    // FR-011: above `1 << 30` frames fails before anything is rendered or opened;
    // the file of the same name is kept and nothing is recorded.
    for ([_]bool{ false, true }) |with_hook| {
        errdefer std.debug.print("  ^ InvalidFrameCount, with_hook = {}\n", .{with_hook});
        const path = tmp_dir ++ "/huge.apng";
        try cwd.writeFile(io, .{ .sub_path = path, .data = "keep me" });
        var wf: WriteFailure = .{};
        var rec: ProgressRecorder = .{ .io = io, .gpa = gpa };
        defer rec.deinit();
        var cfg = anim;
        cfg.frame_count = (1 << 30) + 1;
        cfg.failure = &wf;
        if (with_hook) cfg.progress = rec.hook();
        try std.testing.expectError(error.InvalidFrameCount, exportMedia(io, gpa, &env.seq, &env.vk, &env.overlay, path, cfg, null));
        try std.testing.expect(!wf.recorded);
        try std.testing.expectEqual(@as(usize, 0), rec.reports.items.len);
        const kept = try cwd.readFileAlloc(io, path, gpa, .limited(64));
        defer gpa.free(kept);
        try std.testing.expectEqualStrings("keep me", kept);
    }

    // FR-009: the three EXP-020 sentences name the APNG path.
    // A folder that cannot be created (a file on the way).
    {
        try cwd.writeFile(io, .{ .sub_path = tmp_dir ++ "/blocker", .data = "not a folder" });
        try expectExportWriteFailure(io, gpa, &env.seq, &env, tmp_dir ++ "/blocker/sub/x.apng", anim, "保存先のフォルダがありません: ", tmp_dir ++ "/blocker/sub", "apng blocker");
    }
    // No permission: found when the file is opened, before frame 1 is loaded
    // (without a hook the file is opened before frame 0 is rendered).
    if (std.os.linux.geteuid() != 0) {
        _ = try cwd.createDirPathStatus(io, tmp_dir ++ "/ro", .fromMode(0o555));
        const permission = "保存先に書き込む権限がありません: ";
        const path = tmp_dir ++ "/ro/x.apng";
        {
            try cwd.createDirPath(io, tmp_dir ++ "/ro_seq");
            var seq = try testOpenSeqMissingStep1(io, gpa, tmp_dir ++ "/ro_seq", false);
            defer seq.deinit();
            try expectExportWriteFailure(io, gpa, &seq, &env, path, big, permission, path, "apng permission, at open");
        }
        // With a hook the file is opened on the writer thread: the same sentence.
        {
            var rec: ProgressRecorder = .{ .io = io, .gpa = gpa };
            defer rec.deinit();
            var cfg = anim;
            cfg.progress = rec.hook();
            try expectExportWriteFailure(io, gpa, &env.seq, &env, path, cfg, permission, path, "apng permission, hook");
        }
    } else {
        std.debug.print("SC-010-6 APNG permission: 未確認（root では chmod が効かない）\n", .{});
    }
    // No space left: found while writing, before frame 1 is loaded.
    if (pathExists(io, "/dev/full")) {
        try cwd.createDirPath(io, tmp_dir ++ "/full_seq");
        var seq = try testOpenSeqMissingStep1(io, gpa, tmp_dir ++ "/full_seq", false);
        defer seq.deinit();
        var cfg = big;
        cfg.format = .apng;
        try expectExportWriteFailure(io, gpa, &seq, &env, "/dev/full", cfg, "ディスクの空きが足りません: ", "/dev/full", "apng /dev/full, mid-way");
    } else {
        std.debug.print("SC-010-6 APNG no space: 未確認（/dev/full が無い）\n", .{});
    }

    // A failure that is not a write (a step that cannot be loaded): 026 removes
    // the partly written file (under the temporary name) and keeps the file of
    // the same name, as for GIF.
    for ([_][]const u8{ "partial.apng", "partial.gif" }) |name| {
        errdefer std.debug.print("  ^ load failure: {s}\n", .{name});
        const seq_dir = try std.fmt.allocPrint(gpa, "{s}/{s}_seq", .{ tmp_dir, name });
        defer gpa.free(seq_dir);
        try cwd.createDirPath(io, seq_dir);
        var seq = try testOpenSeqMissingStep1(io, gpa, seq_dir, false);
        defer seq.deinit();
        const path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ tmp_dir, name });
        defer gpa.free(path);
        try cwd.writeFile(io, .{ .sub_path = path, .data = "keep me" });
        var wf: WriteFailure = .{};
        var cfg = big;
        cfg.failure = &wf;
        try std.testing.expectError(error.FileNotFound, exportMedia(io, gpa, &seq, &env.vk, &env.overlay, path, cfg, null));
        try std.testing.expect(!wf.recorded);
        const left = try cwd.readFileAlloc(io, path, gpa, .limited(64 * 1024 * 1024));
        defer gpa.free(left);
        try std.testing.expectEqualStrings("keep me", left);
        try expectNoTemporaryOutput(io, tmp_dir);
    }
    try std.testing.expectEqual(@as(u32, 0), env.vk.validationErrorCount());
}

// ---------------------------------------------------------------------------
// 010 US2: Animated SVG is written to the file frame by frame (FR-007..FR-009)
// ---------------------------------------------------------------------------

test "SC-010-6: Animated SVG opens the file first and (026) keeps the file of the same name on llvmpipe" {
    // The bytes of the vector, hybrid, `auto` switch, and loop-2 exports are
    // checked against the pre-010 values by the SC-010-5 export test.
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = std.Io.Dir.cwd();

    const tmp_dir = "/tmp/zvr-video-exporter-sc010-6-svg-test";
    cwd.deleteTree(io, tmp_dir) catch {};
    defer cwd.deleteTree(io, tmp_dir) catch {};
    try cwd.createDirPath(io, tmp_dir);

    const cube_path = tmp_dir ++ "/cube_0.vtk";
    try testWriteCubeStep(io, gpa, cube_path, 0);
    var env: ProgressTestEnv = undefined;
    try env.init(io, gpa, &.{cube_path});
    defer env.deinit();

    const anim: ExportConfig = .{ .width = 64, .height = 64, .fps = 10, .frame_count = 3, .mode = .turntable };
    // Frame 0 of the grid is 28,800 `<polygon>`s, far past the 16KB buffer, so
    // the file is first written while frame 0 is added (before frame 1 is loaded).
    const two: ExportConfig = .{
        .width = 64,
        .height = 64,
        .fps = 10,
        .frame_count = 2,
        .mode = .timeseries,
        .format = .animated_svg,
        .svg_mode = .vector,
    };

    // FR-009: the three EXP-020 sentences name the Animated SVG path.
    // A folder that cannot be created (a file on the way).
    {
        try cwd.writeFile(io, .{ .sub_path = tmp_dir ++ "/blocker", .data = "not a folder" });
        try expectExportWriteFailure(io, gpa, &env.seq, &env, tmp_dir ++ "/blocker/sub/x.svg", anim, "保存先のフォルダがありません: ", tmp_dir ++ "/blocker/sub", "animated svg blocker");
    }
    // No permission: found when the file is opened, before frame 0 is prepared
    // (so before frame 1 fails to load).
    if (std.os.linux.geteuid() != 0) {
        _ = try cwd.createDirPathStatus(io, tmp_dir ++ "/ro", .fromMode(0o555));
        try cwd.createDirPath(io, tmp_dir ++ "/ro_seq");
        var seq = try testOpenSeqMissingStep1(io, gpa, tmp_dir ++ "/ro_seq", false);
        defer seq.deinit();
        const path = tmp_dir ++ "/ro/x.svg";
        try expectExportWriteFailure(io, gpa, &seq, &env, path, two, "保存先に書き込む権限がありません: ", path, "animated svg permission, at open");
    } else {
        std.debug.print("SC-010-6 Animated SVG permission: 未確認（root では chmod が効かない）\n", .{});
    }
    // No space left: found while writing, before frame 1 is loaded.
    if (pathExists(io, "/dev/full")) {
        try cwd.createDirPath(io, tmp_dir ++ "/full_seq");
        var seq = try testOpenSeqMissingStep1(io, gpa, tmp_dir ++ "/full_seq", true);
        defer seq.deinit();
        try expectExportWriteFailure(io, gpa, &seq, &env, "/dev/full", two, "ディスクの空きが足りません: ", "/dev/full", "animated svg /dev/full, mid-way");
    } else {
        std.debug.print("SC-010-6 Animated SVG no space: 未確認（/dev/full が無い）\n", .{});
    }

    // A failure that is not a write (a step that cannot be loaded): 026 removes
    // the partly written file and keeps the file of the same name.
    {
        try cwd.createDirPath(io, tmp_dir ++ "/partial_seq");
        var seq = try testOpenSeqMissingStep1(io, gpa, tmp_dir ++ "/partial_seq", true);
        defer seq.deinit();
        const path = tmp_dir ++ "/partial.svg";
        try cwd.writeFile(io, .{ .sub_path = path, .data = "keep me" });
        var wf: WriteFailure = .{};
        var cfg = two;
        cfg.failure = &wf;
        try std.testing.expectError(error.FileNotFound, exportMedia(io, gpa, &seq, &env.vk, &env.overlay, path, cfg, null));
        try std.testing.expect(!wf.recorded);
        const left = try cwd.readFileAlloc(io, path, gpa, .limited(64 * 1024 * 1024));
        defer gpa.free(left);
        try std.testing.expectEqualStrings("keep me", left);
        try expectNoTemporaryOutput(io, tmp_dir);
    }
    try std.testing.expectEqual(@as(u32, 0), env.vk.validationErrorCount());
}

// ---------------------------------------------------------------------------
// 010 FR-013: turntable angle and slice-sweep position from the frame number in f64
// ---------------------------------------------------------------------------

/// Frame counts of SC-010-10. Up to 10,000 every frame is checked; above,
/// `sc010_10Frames` picks the frames.
const sc010_10_counts = [_]u32{ 2, 3, 60, 10_000, 1 << 24, (1 << 24) + 2, 6_588_398, std.math.maxInt(u32) };

/// Frames of `n` checked by SC-010-10: every frame up to 10,000; above, 1,000
/// frames at the start, around the middle, and at the end, and 1,000 random
/// frames (fixed seed). Each is checked together with the next frame.
fn sc010_10Frames(gpa: std.mem.Allocator, n: u32) ![]u32 {
    var list: std.ArrayList(u32) = .empty;
    errdefer list.deinit(gpa);
    if (n <= 10_000) {
        for (0..n) |i| try list.append(gpa, @intCast(i));
        return list.toOwnedSlice(gpa);
    }
    const span: u32 = 1_000;
    for ([_]u32{ 0, n / 2 - span / 2, n - span }) |start| {
        for (0..span) |k| try list.append(gpa, start + @as(u32, @intCast(k)));
    }
    var prng = std.Random.DefaultPrng.init(0x5c010_10);
    const rand = prng.random();
    for (0..span) |_| try list.append(gpa, rand.uintLessThan(u32, n));
    return list.toOwnedSlice(gpa);
}

/// `angle` folded into `[-π, π)` in f64.
fn testWrapAngle(angle: f64) f64 {
    const two_pi = 2.0 * std.math.pi;
    return @mod(angle + std.math.pi, two_pi) - std.math.pi;
}

/// Difference `a - b` of two angles, folded into `[-π, π)`.
fn testAngleDiff(a: f64, b: f64) f64 {
    return testWrapAngle(a - b);
}

test "SC-010-10: turntable yaw is the f64 angle of the frame, within 1e-6 rad, and never goes back" {
    const gpa = std.testing.allocator;
    const cfg: ExportConfig = .{ .mode = .turntable };
    // Start angles: the isometric preset (0.65) and others on both sides of 0 and near ±π.
    for ([_]f32{ 0.65, 0.0, -3.0, 2.5 }) |start| {
        var base: camera.OrbitCamera = .{ .yaw_rad = start };
        base.clampState();
        for (sc010_10_counts) |n| {
            const frames = try sc010_10Frames(gpa, n);
            defer gpa.free(frames);
            var wraps: u32 = 0;
            for (frames) |i| {
                errdefer std.debug.print("  ^ start = {d}, N = {d}, i = {d}\n", .{ start, n, i });
                const yaw = frameState(cfg, 1, base, i, n).cam.yaw_rad;
                const exact = testWrapAngle(@as(f64, base.yaw_rad) + 2.0 * std.math.pi * (@as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n))));
                try std.testing.expect(@abs(testAngleDiff(yaw, exact)) < 1e-6);
                if (i + 1 >= n) continue;
                const next = frameState(cfg, 1, base, i + 1, n).cam.yaw_rad;
                // Never back: the step, taken forward across the fold from π to
                // -π, is the 2π / N of one frame (a step back would be near 2π).
                var step = @as(f64, next) - @as(f64, yaw);
                if (step < 0) {
                    step += 2.0 * std.math.pi;
                    wraps += 1;
                }
                try std.testing.expect(@abs(step - 2.0 * std.math.pi / @as(f64, @floatFromInt(n))) < 2e-6);
            }
            if (n <= 10_000) try std.testing.expect(wraps <= 1);
        }
    }
}

/// Whether `got` is within half a ULP of `exact`: no farther than half the gap
/// to its f32 neighbour on the side of `exact`.
fn testWithinHalfUlp(got: f32, exact: f64) bool {
    const d = @as(f64, got) - exact;
    if (d == 0) return true;
    const toward: f32 = if (d > 0) -std.math.inf(f32) else std.math.inf(f32);
    const gap = @abs(@as(f64, std.math.nextAfter(f32, got, toward)) - @as(f64, got));
    return @abs(d) <= gap / 2.0;
}

test "SC-010-10: slice-sweep position is i / (N - 1) within half a ULP and never goes back" {
    const gpa = std.testing.allocator;
    const cfg: ExportConfig = .{ .mode = .slice_sweep };
    const base: camera.OrbitCamera = .{};
    for (sc010_10_counts) |n| {
        const frames = try sc010_10Frames(gpa, n);
        defer gpa.free(frames);
        for (frames) |i| {
            errdefer std.debug.print("  ^ N = {d}, i = {d}\n", .{ n, i });
            const pos = frameState(cfg, 1, base, i, n).slice_pos;
            const exact = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n - 1));
            try std.testing.expect(testWithinHalfUlp(pos, exact));
            if (i + 1 >= n) continue;
            try std.testing.expect(frameState(cfg, 1, base, i + 1, n).slice_pos >= pos);
        }
    }
}

test "SC-010-10: turntableYawOffset and sweepPosition are the f64 values of the frame number" {
    for (sc010_10_counts) |n| {
        const nf: f64 = @floatFromInt(n);
        for ([_]u32{ 0, 1, n / 2, n - 2, n - 1 }) |i| {
            const fi: f64 = @floatFromInt(i);
            try std.testing.expectEqual(2.0 * std.math.pi * (fi / nf), turntableYawOffset(i, n));
            try std.testing.expectEqual(fi / (nf - 1.0), sweepPosition(i, n));
        }
        try std.testing.expectEqual(@as(f64, 0), turntableYawOffset(0, n));
        try std.testing.expectEqual(@as(f64, 1), sweepPosition(n - 1, n));
    }
}

test "SC-010-11: slice-sweep positions up to 10,000 frames are the pre-010 f32 values" {
    const cfg: ExportConfig = .{ .mode = .slice_sweep };
    const base: camera.OrbitCamera = .{};
    // Every pair N = 2..10,000, i = 0..N-1 (about 50 million).
    var n: u32 = 2;
    while (n <= 10_000) : (n += 1) {
        var i: u32 = 0;
        while (i < n) : (i += 1) {
            // The pre-010 expression of `frameState`.
            const before = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n - 1));
            const got = frameState(cfg, 1, base, i, n).slice_pos;
            if (got != before) {
                std.debug.print("SC-010-11: N = {d}, i = {d}: {d} != {d}\n", .{ n, i, got, before });
                return error.TestExpectedEqual;
            }
        }
    }
}

test "pin (refactor step 6): VideoCodec.parse, VideoCodec.label, VideoCodec.maxCrf, EncoderPreset.parse" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    try std.testing.expectEqual(@as(?VideoCodec, .h264), VideoCodec.parse("h264"));
    try std.testing.expectEqual(@as(?VideoCodec, .h265), VideoCodec.parse("H265"));
    try std.testing.expectEqual(@as(?VideoCodec, .vp9), VideoCodec.parse("Vp9"));
    try std.testing.expectEqual(@as(?VideoCodec, .av1), VideoCodec.parse("av1"));
    try std.testing.expectEqual(@as(?VideoCodec, null), VideoCodec.parse("hevc"));
    try std.testing.expectEqual(@as(?VideoCodec, null), VideoCodec.parse(""));
    try std.testing.expectEqual(@as(?VideoCodec, null), VideoCodec.parse("h.264"));

    try std.testing.expectEqualStrings("H.264", VideoCodec.label(.h264));
    try std.testing.expectEqualStrings("H.265", VideoCodec.label(.h265));
    try std.testing.expectEqualStrings("VP9", VideoCodec.label(.vp9));
    try std.testing.expectEqualStrings("AV1", VideoCodec.label(.av1));

    try std.testing.expectEqual(@as(u8, 51), VideoCodec.maxCrf(.h264));
    try std.testing.expectEqual(@as(u8, 51), VideoCodec.maxCrf(.h265));
    try std.testing.expectEqual(@as(u8, 63), VideoCodec.maxCrf(.vp9));
    try std.testing.expectEqual(@as(u8, 63), VideoCodec.maxCrf(.av1));

    try std.testing.expectEqual(@as(?EncoderPreset, .fast), EncoderPreset.parse("fast"));
    try std.testing.expectEqual(@as(?EncoderPreset, .medium), EncoderPreset.parse("MEDIUM"));
    try std.testing.expectEqual(@as(?EncoderPreset, .slow), EncoderPreset.parse("Slow"));
    try std.testing.expectEqual(@as(?EncoderPreset, null), EncoderPreset.parse("veryslow"));
    try std.testing.expectEqual(@as(?EncoderPreset, null), EncoderPreset.parse(""));
}

test "pin (refactor step 6): ffmpegName, encoderCandidates, default_crf" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    try std.testing.expectEqualStrings("libx264", VideoEncoder.ffmpegName(.libx264));
    try std.testing.expectEqualStrings("libx265", VideoEncoder.ffmpegName(.libx265));
    try std.testing.expectEqualStrings("libvpx-vp9", VideoEncoder.ffmpegName(.libvpx_vp9));
    try std.testing.expectEqualStrings("libsvtav1", VideoEncoder.ffmpegName(.libsvtav1));
    try std.testing.expectEqualStrings("libaom-av1", VideoEncoder.ffmpegName(.libaom_av1));

    try std.testing.expectEqualSlices(VideoEncoder, &.{.libx264}, encoderCandidates(.h264));
    try std.testing.expectEqualSlices(VideoEncoder, &.{.libx265}, encoderCandidates(.h265));
    try std.testing.expectEqualSlices(VideoEncoder, &.{.libvpx_vp9}, encoderCandidates(.vp9));
    try std.testing.expectEqualSlices(VideoEncoder, &.{ .libsvtav1, .libaom_av1 }, encoderCandidates(.av1));

    try std.testing.expectEqual(@as(u8, 23), default_crf);
}

test "pin (refactor step 6): recordedWriteError records and returns the error" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    var failure: WriteFailure = .{};
    const err = recordedWriteError(&failure, "/out/dir/a.png", error.AccessDenied);
    try std.testing.expectEqual(error.AccessDenied, err);
    try std.testing.expect(failure.recorded);
    try std.testing.expectEqualStrings("/out/dir/a.png", failure.path());
    try std.testing.expectEqualStrings("AccessDenied", failure.err_name);

    // A second write failure overwrites the record.
    const err2 = recordedWriteError(&failure, "/b.mp4", error.NoSpaceLeft);
    try std.testing.expectEqual(error.NoSpaceLeft, err2);
    try std.testing.expectEqualStrings("/b.mp4", failure.path());
    try std.testing.expectEqualStrings("NoSpaceLeft", failure.err_name);

    // `null` records nothing but still returns the error.
    const err3 = recordedWriteError(null, "/c.gif", error.FileNotFound);
    try std.testing.expectEqual(error.FileNotFound, err3);
}

test "pin (refactor step 6): hasTimeline and OutputPlan.applyTo" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    try std.testing.expect(!hasTimeline(0));
    try std.testing.expect(!hasTimeline(1));
    try std.testing.expect(hasTimeline(2));
    try std.testing.expect(hasTimeline(100));

    var cfg: ExportConfig = .{ .width = 320, .height = 240 };
    const plan = OutputPlan{ .format = .png_sequence, .mode = .timeseries, .sequence_in_place = true };
    plan.applyTo(&cfg);
    try std.testing.expectEqual(@as(?ExportFormat, .png_sequence), cfg.format);
    try std.testing.expectEqual(AnimationMode.timeseries, cfg.mode);
    try std.testing.expect(cfg.sequence_in_place);
    // Other fields are left as they were.
    try std.testing.expectEqual(@as(u32, 320), cfg.width);
    try std.testing.expectEqual(@as(u32, 240), cfg.height);

    const still_plan = OutputPlan{ .format = .jpg, .mode = .snapshot, .sequence_in_place = false };
    still_plan.applyTo(&cfg);
    try std.testing.expectEqual(@as(?ExportFormat, .jpg), cfg.format);
    try std.testing.expectEqual(AnimationMode.snapshot, cfg.mode);
    try std.testing.expect(!cfg.sequence_in_place);
}

test "pin (refactor step 6): native_path_type and isExistingDir" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    if (builtin.os.tag == .windows) {
        try std.testing.expectEqual(std.fs.path.PathType.windows, native_path_type);
    } else {
        try std.testing.expectEqual(std.fs.path.PathType.posix, native_path_type);
    }

    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var dir_buf: [4096]u8 = undefined;
    const dir_len = try tmp.dir.realPath(io, &dir_buf);
    const root = dir_buf[0..dir_len];

    try tmp.dir.createDir(io, "sub", .default_dir);
    try tmp.dir.writeFile(io, .{ .sub_path = "file.png", .data = "x" });

    const sub = try std.fs.path.join(gpa, &.{ root, "sub" });
    defer gpa.free(sub);
    const file = try std.fs.path.join(gpa, &.{ root, "file.png" });
    defer gpa.free(file);
    const missing = try std.fs.path.join(gpa, &.{ root, "missing" });
    defer gpa.free(missing);

    try std.testing.expect(isExistingDir(io, root));
    try std.testing.expect(isExistingDir(io, sub));
    try std.testing.expect(!isExistingDir(io, file));
    try std.testing.expect(!isExistingDir(io, missing));
}

test "pin (refactor step 6): defaultCodecFor, codecWarning, codecAllowedIn" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    const default_cases = [_]struct { ExportFormat, VideoCodec }{
        .{ .png, .av1 },          .{ .jpg, .av1 },          .{ .ppm, .av1 },
        .{ .svg, .av1 },          .{ .apng, .av1 },         .{ .gif, .av1 },
        .{ .animated_svg, .av1 }, .{ .png_sequence, .av1 }, .{ .mp4, .av1 },
        .{ .webm, .vp9 },         .{ .mkv, .av1 },
    };
    try std.testing.expectEqual(@as(usize, 11), default_cases.len);
    for (default_cases) |c| try std.testing.expectEqual(c[1], defaultCodecFor(c[0]));

    const warning = "H.264・H.265 は同梱の ffmpeg に含まれていません。指定した ffmpeg か、PATH にある ffmpeg を使います。";
    try std.testing.expectEqualStrings(warning, codecWarning(.mp4, .h264).?);
    try std.testing.expectEqualStrings(warning, codecWarning(.mkv, .h265).?);
    try std.testing.expectEqualStrings(warning, codecWarning(.webm, .h264).?);
    try std.testing.expectEqual(@as(?[]const u8, null), codecWarning(.mp4, .av1));
    try std.testing.expectEqual(@as(?[]const u8, null), codecWarning(.webm, .vp9));
    try std.testing.expectEqual(@as(?[]const u8, null), codecWarning(.mp4, null));
    try std.testing.expectEqual(@as(?[]const u8, null), codecWarning(.png, .h264));
    try std.testing.expectEqual(@as(?[]const u8, null), codecWarning(.gif, .h265));

    const allowed_cases = [_]struct { ExportFormat, VideoCodec, bool }{
        .{ .webm, .h264, false }, .{ .webm, .h265, false }, .{ .webm, .vp9, true }, .{ .webm, .av1, true },
        .{ .mp4, .h264, true },   .{ .mp4, .h265, true },   .{ .mp4, .vp9, true },  .{ .mp4, .av1, true },
        .{ .mkv, .h264, true },   .{ .mkv, .h265, true },   .{ .mkv, .vp9, true },  .{ .mkv, .av1, true },
        .{ .png, .av1, false },   .{ .gif, .vp9, false },   .{ .png_sequence, .h264, false },
    };
    for (allowed_cases) |c| try std.testing.expectEqual(c[2], codecAllowedIn(c[0], c[1]));
}

test "pin (refactor step 6): speedArgs for every encoder and preset" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    const cases = [_]struct { VideoEncoder, EncoderPreset, []const []const u8 }{
        .{ .libx264, .fast, &.{ "-preset", "fast" } },
        .{ .libx264, .medium, &.{ "-preset", "medium" } },
        .{ .libx264, .slow, &.{ "-preset", "slow" } },
        .{ .libx265, .fast, &.{ "-preset", "fast" } },
        .{ .libx265, .medium, &.{ "-preset", "medium" } },
        .{ .libx265, .slow, &.{ "-preset", "slow" } },
        .{ .libvpx_vp9, .fast, &.{ "-deadline", "good", "-cpu-used", "4" } },
        .{ .libvpx_vp9, .medium, &.{ "-deadline", "good", "-cpu-used", "2" } },
        .{ .libvpx_vp9, .slow, &.{ "-deadline", "good", "-cpu-used", "1" } },
        .{ .libsvtav1, .fast, &.{ "-preset", "10" } },
        .{ .libsvtav1, .medium, &.{ "-preset", "8" } },
        .{ .libsvtav1, .slow, &.{ "-preset", "5" } },
        .{ .libaom_av1, .fast, &.{ "-cpu-used", "6" } },
        .{ .libaom_av1, .medium, &.{ "-cpu-used", "4" } },
        .{ .libaom_av1, .slow, &.{ "-cpu-used", "2" } },
    };
    for (cases) |c| {
        const got = speedArgs(c[0], c[1]);
        try std.testing.expectEqual(c[2].len, got.len);
        for (c[2], got) |want, g| try std.testing.expectEqualStrings(want, g);
    }
}

test "pin (refactor step 6): hasFormatExtension" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    try std.testing.expect(hasFormatExtension("a.png", .png));
    try std.testing.expect(hasFormatExtension("dir/A.PNG", .png));
    try std.testing.expect(!hasFormatExtension("a.jpg", .png));
    try std.testing.expect(!hasFormatExtension("a", .png));
    try std.testing.expect(hasFormatExtension("a.jpg", .jpg));
    try std.testing.expect(hasFormatExtension("a.JPEG", .jpg));
    try std.testing.expect(!hasFormatExtension("a.jpeg", .png));
    try std.testing.expect(hasFormatExtension("a.svg", .animated_svg));
    try std.testing.expect(hasFormatExtension("a.svg", .svg));
    try std.testing.expect(hasFormatExtension("a.apng", .apng));
    try std.testing.expect(!hasFormatExtension("a.png", .apng));
    try std.testing.expect(hasFormatExtension("a.mkv", .mkv));
    try std.testing.expect(!hasFormatExtension("a.mp4.tmp", .mp4));
    // `png_sequence` is always true, even with another extension or none.
    try std.testing.expect(hasFormatExtension("frames", .png_sequence));
    try std.testing.expect(hasFormatExtension("a.mp4", .png_sequence));
    // A leading dot alone is not an extension (`std.fs.path.extension`).
    try std.testing.expect(!hasFormatExtension(".png", .png));
}

test "pin (refactor step 6): configInputsFromEnviron reads a built Environ.Map" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    const gpa = std.testing.allocator;
    const home_key = if (builtin.os.tag == .windows) "USERPROFILE" else "HOME";

    var env = std.process.Environ.Map.init(gpa);
    defer env.deinit();
    try env.put("XDG_CONFIG_HOME", "/cfg");
    try env.put(home_key, "/home/taro");
    try env.put("APPDATA", "C:\\Users\\taro\\AppData\\Roaming");
    const all = configInputsFromEnviron(&env);
    try std.testing.expectEqualStrings("/cfg", all.xdg_config_home.?);
    try std.testing.expectEqualStrings("/home/taro", all.home.?);
    try std.testing.expectEqualStrings("C:\\Users\\taro\\AppData\\Roaming", all.appdata.?);

    // Empty values count as unset.
    var empty = std.process.Environ.Map.init(gpa);
    defer empty.deinit();
    try empty.put("XDG_CONFIG_HOME", "");
    try empty.put(home_key, "");
    try empty.put("APPDATA", "");
    const none = configInputsFromEnviron(&empty);
    try std.testing.expectEqual(@as(?[]const u8, null), none.xdg_config_home);
    try std.testing.expectEqual(@as(?[]const u8, null), none.home);
    try std.testing.expectEqual(@as(?[]const u8, null), none.appdata);

    // Missing keys are unset too.
    var missing = std.process.Environ.Map.init(gpa);
    defer missing.deinit();
    const unset = configInputsFromEnviron(&missing);
    try std.testing.expectEqual(@as(?[]const u8, null), unset.xdg_config_home);
    try std.testing.expectEqual(@as(?[]const u8, null), unset.home);
    try std.testing.expectEqual(@as(?[]const u8, null), unset.appdata);
}

// ---------------------------------------------------------------------------
// 026: a failed export leaves no partial output (`specs/026-export-failure-fixes`)
// ---------------------------------------------------------------------------

/// Fails when `dir` holds anything whose name ends in `.zvr-tmp` (SC-001).
fn expectNoTemporaryOutput(io: std.Io, dir: []const u8) !void {
    var d = try std.Io.Dir.cwd().openDir(io, dir, .{ .iterate = true });
    defer d.close(io);
    var it = d.iterate();
    while (try it.next(io)) |entry| {
        if (std.mem.endsWith(u8, entry.name, staged_output.temp_suffix)) {
            std.debug.print("left behind: {s}/{s}\n", .{ dir, entry.name });
            return error.TestTemporaryOutputLeft;
        }
    }
}

fn expectFileText(io: std.Io, gpa: std.mem.Allocator, path: []const u8, want: []const u8) !void {
    const got = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(64 * 1024 * 1024));
    defer gpa.free(got);
    if (!std.mem.eql(u8, want, got)) {
        std.debug.print("{s}: want {d} bytes {s}, got {d} bytes\n", .{ path, want.len, want[0..@min(want.len, 32)], got.len });
        return error.TestUnexpectedFileText;
    }
}

test "026 US1: a render failure part way leaves the output and what was there before as they were" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = std.Io.Dir.cwd();

    const tmp_dir = "/tmp/zvr-video-exporter-026-render-fail-test";
    cwd.deleteTree(io, tmp_dir) catch {};
    defer cwd.deleteTree(io, tmp_dir) catch {};
    try cwd.createDirPath(io, tmp_dir);
    // Step 0 loads; step 1 is not a VTK file, so frames 2.. fail to render.
    try cwd.writeFile(io, .{ .sub_path = tmp_dir ++ "/step_0.vtk", .data = progress_cube_vtk });
    try cwd.writeFile(io, .{ .sub_path = tmp_dir ++ "/step_1.vtk", .data = "not a vtk file\n" });
    const fake_ffmpeg = tmp_dir ++ "/ffmpeg-pass";
    try writeFakeFfmpeg(io, fake_ffmpeg, fake_ffmpeg_passthrough);

    var env: ProgressTestEnv = undefined;
    try env.init(io, gpa, &.{ tmp_dir ++ "/step_0.vtk", tmp_dir ++ "/step_1.vtk" });
    defer env.deinit();

    const out_dir = tmp_dir ++ "/out";
    try cwd.createDirPath(io, out_dir);
    const Case = struct { path: []const u8, format: ExportFormat };
    const cases = [_]Case{
        .{ .path = out_dir ++ "/broken.mp4", .format = .mp4 },
        .{ .path = out_dir ++ "/broken.apng", .format = .apng },
        .{ .path = out_dir ++ "/broken.gif", .format = .gif },
        .{ .path = out_dir ++ "/broken.svg", .format = .animated_svg },
        .{ .path = out_dir ++ "/broken", .format = .png_sequence },
    };
    for (cases) |case| {
        for ([_]bool{ false, true }) |with_hook| {
            errdefer std.debug.print("  ^ format {t}, with_hook = {}\n", .{ case.format, with_hook });
            // What was there before: a file, or `<name>_frames` with an image.
            const seq_dir = try resolveSequenceDirAlloc(gpa, case.path);
            defer gpa.free(seq_dir);
            const old_frame = try std.fs.path.join(gpa, &.{ seq_dir, "frame_0000.png" });
            defer gpa.free(old_frame);
            if (case.format == .png_sequence) {
                try cwd.createDirPath(io, seq_dir);
                try cwd.writeFile(io, .{ .sub_path = old_frame, .data = "old frame" });
            } else try cwd.writeFile(io, .{ .sub_path = case.path, .data = "old file" });

            var rec: ProgressRecorder = .{ .io = io, .gpa = gpa };
            defer rec.deinit();
            var wf: WriteFailure = .{};
            var cfg: ExportConfig = .{
                .width = 64,
                .height = 64,
                .fps = 10,
                .frame_count = 4,
                .mode = .timeseries,
                .format = case.format,
                .ffmpeg_candidates = &.{.{ .path = fake_ffmpeg, .source = .option }},
                .failure = &wf,
            };
            if (with_hook) cfg.progress = rec.hook();
            if (exportMedia(io, gpa, &env.seq, &env.vk, &env.overlay, case.path, cfg, null)) |r| {
                var res = r;
                res.deinit(gpa);
                return error.TestExpectedRenderFailure;
            } else |_| {}
            try std.testing.expect(!wf.recorded);
            if (case.format == .png_sequence) {
                try expectFileText(io, gpa, old_frame, "old frame");
                var d = try cwd.openDir(io, seq_dir, .{ .iterate = true });
                defer d.close(io);
                var it = d.iterate();
                var n: u32 = 0;
                while (try it.next(io)) |_| n += 1;
                try std.testing.expectEqual(@as(u32, 1), n);
            } else try expectFileText(io, gpa, case.path, "old file");
            try expectNoTemporaryOutput(io, out_dir);
        }
    }

    // A still image of the broken step fails before anything is written.
    {
        const path = out_dir ++ "/still.png";
        try cwd.writeFile(io, .{ .sub_path = path, .data = "old still" });
        const cfg: ExportConfig = .{ .width = 64, .height = 64, .mode = .snapshot, .step = 1, .format = .png };
        exportMediaErr(io, gpa, &env, path, cfg) catch |err| try std.testing.expect(err != error.TestExpectedError);
        try expectFileText(io, gpa, path, "old still");
        try expectNoTemporaryOutput(io, out_dir);
    }

    // `-o <dir>/` into a folder that exists: its contents stay as they were.
    {
        const dir = out_dir ++ "/inplace";
        try cwd.createDirPath(io, dir);
        try cwd.writeFile(io, .{ .sub_path = dir ++ "/frame_0000.png", .data = "old frame" });
        try cwd.writeFile(io, .{ .sub_path = dir ++ "/notes.txt", .data = "notes" });
        const cfg: ExportConfig = .{
            .width = 64,
            .height = 64,
            .fps = 10,
            .frame_count = 4,
            .mode = .timeseries,
            .format = .png_sequence,
            .sequence_in_place = true,
        };
        exportMediaErr(io, gpa, &env, dir ++ "/", cfg) catch |err| try std.testing.expect(err != error.TestExpectedError);
        try expectFileText(io, gpa, dir ++ "/frame_0000.png", "old frame");
        try expectFileText(io, gpa, dir ++ "/notes.txt", "notes");
        try std.testing.expect(!pathExists(io, dir ++ "/frame_0001.png"));
        try expectNoTemporaryOutput(io, out_dir);
    }

    // Success: the output replaces the file of the same name, a temporary
    // output left by an earlier killed run is gone, and a folder that exists
    // gets the new images next to what else it holds.
    {
        const path = out_dir ++ "/ok.gif";
        try cwd.writeFile(io, .{ .sub_path = path, .data = "old file" });
        try cwd.writeFile(io, .{ .sub_path = out_dir ++ "/.ok.gif.zvr-tmp", .data = "left by a killed run" });
        const cfg: ExportConfig = .{ .width = 64, .height = 64, .fps = 10, .frame_count = 2, .mode = .turntable, .format = .gif };
        var res = try exportMedia(io, gpa, &env.seq, &env.vk, &env.overlay, path, cfg, null);
        defer res.deinit(gpa);
        try std.testing.expectEqualStrings(path, res.output_path);
        const bytes = try cwd.readFileAlloc(io, path, gpa, .limited(64 * 1024 * 1024));
        defer gpa.free(bytes);
        try std.testing.expect(std.mem.startsWith(u8, bytes, "GIF89a"));
        try std.testing.expectEqual(@as(u64, bytes.len), res.bytes_written);
    }
    {
        const dir = out_dir ++ "/inplace";
        const cfg: ExportConfig = .{
            .width = 64,
            .height = 64,
            .fps = 10,
            .frame_count = 2,
            .mode = .turntable,
            .format = .png_sequence,
            .sequence_in_place = true,
        };
        var res = try exportMedia(io, gpa, &env.seq, &env.vk, &env.overlay, dir ++ "/", cfg, null);
        defer res.deinit(gpa);
        const f0 = try cwd.readFileAlloc(io, dir ++ "/frame_0000.png", gpa, .limited(64 * 1024 * 1024));
        defer gpa.free(f0);
        try std.testing.expect(std.mem.startsWith(u8, f0, &png_writer.png_signature));
        try std.testing.expect(pathExists(io, dir ++ "/frame_0001.png"));
        try expectFileText(io, gpa, dir ++ "/notes.txt", "notes");
    }
    try expectNoTemporaryOutput(io, out_dir);
    try std.testing.expectEqual(@as(u32, 0), env.vk.validationErrorCount());
}

/// Runs an export that must fail; a success is `error.TestExpectedError`.
fn exportMediaErr(io: std.Io, gpa: std.mem.Allocator, env: *ProgressTestEnv, path: []const u8, cfg: ExportConfig) !void {
    var res = try exportMedia(io, gpa, &env.seq, &env.vk, &env.overlay, path, cfg, null);
    res.deinit(gpa);
    return error.TestExpectedError;
}
