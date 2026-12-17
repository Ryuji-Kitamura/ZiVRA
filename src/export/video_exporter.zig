//! Headless and interactive media exporter for all 11 formats (FR-007..FR-009):
//! still PNG / JPG / PPM / SVG, built-in APNG / Animated GIF / Animated SVG /
//! PNG sequence, and `ffmpeg`-piped MP4 / WebM / MKV (H.264 / H.265 / VP9 / AV1,
//! CRF, fast / medium / slow). Animations cover timeseries, turntable, and
//! slice-sweep. When `ffmpeg` (or the codec's encoder) is missing, video
//! export falls back to a PNG sequence unless `ffmpeg_fallback = .fail`.

const std = @import("std");
const ffmpeg_locator = @import("ffmpeg_locator.zig");
const builtin = @import("builtin");
const dataset_sequence = @import("../data/dataset_sequence.zig");
const layer_manager = @import("../data/layer_manager.zig");
const soa = @import("../data/soa_mesh.zig");
const plane_slice = @import("../mesh/plane_slice.zig");
const camera = @import("../render/camera.zig");
const vk_context = @import("../render/vk_context.zig");
const playback_controller = @import("../sync/playback_controller.zig");
const studio_overlay = @import("../ui/studio_overlay.zig");
const paths = @import("../platform/paths.zig");
const png_writer = @import("png_writer.zig");
const jpeg_writer = @import("jpeg_writer.zig");
const apng_writer = @import("apng_writer.zig");
const gif_writer = @import("gif_writer.zig");
const svg_writer = @import("svg_writer.zig");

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

const all_video_encoders = [_]VideoEncoder{ .libx264, .libx265, .libvpx_vp9, .libsvtav1, .libaom_av1 };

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
    /// A single explicit candidate (`--ffmpeg` / `P3_FFMPEG`) is used alone;
    /// otherwise the first candidate with the needed encoder is used.
    ffmpeg_candidates: []const ffmpeg_locator.Candidate = &ffmpeg_locator.default_candidates,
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
    /// `multiLayerStepSyncInv`). `step`, the timeseries frame mapping, and the HUD
    /// step use `globalTotalSteps()`. `time_axis_id`, `active_scalar_spec`, and
    /// `active_scalar_idx` apply to layer 0; other layers use their own
    /// `Layer.active_scalar_idx`. The manager's `global_step` is restored and every
    /// upload record is dropped on return, so the caller must re-upload all slots.
    layers: ?*layer_manager.LayerManager = null,
    /// Optional out-param (`FR-015`): when the step of an extra layer (index
    /// `i >= 1` in `layers`) fails to load, `i` is stored here before the error is
    /// returned, so the caller can name the layer. `null` reports nothing.
    failed_layer_index: ?*?usize = null,
};

/// Stores `index` in `cfg.failed_layer_index` when it is an extra layer (`FR-015`).
fn noteLayerLoadFailure(cfg: ExportConfig, index: usize) void {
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
fn svgHudVisibility(hud: ExportHudOptions) svg_writer.HudVisibility {
    return .{ .colorbar = hud.colorbar, .info = hud.info };
}

/// Raster frames get the overlay HUD when any element is visible.
/// `StudioOverlay.buildExportHudVertices` then draws only the elements enabled
/// in the `ExportHudOptions` it receives (caption, orientation gizmo, scalar card).
fn rasterHudVisible(hud: ExportHudOptions) bool {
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

    pub fn deinit(self: *ExportResult, gpa: std.mem.Allocator) void {
        if (self.ffmpeg) |f| gpa.free(f.path);
        self.ffmpeg = null;
        gpa.free(self.output_path);
        if (self.saved_full_path.len > 0) gpa.free(self.saved_full_path);
        self.saved_full_path = "";
    }
};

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
    FfmpegNotFound,
    FfmpegEncoderUnavailable,
    FfmpegFailed,
};

const MeshCache = struct {
    gpa: std.mem.Allocator,
    /// GPU slot this cache uploads into: `0` goes through `uploadSoaMesh` (the
    /// single-mesh path), other indices through `uploadSoaMeshToSlot`.
    slot_index: usize = 0,
    step_idx: ?u32 = null,
    mesh: ?soa.SoaMesh = null,
    bbox: soa.BoundingBox = .empty,
    scalar_range: soa.ScalarRange = .{ .min = 0.0, .max = 1.0 },
    step_time: f64 = 0.0,
    label: []const u8 = "",
    raw_verts: usize = 0,
    raw_cells: usize = 0,
    uploaded_step: ?u32 = null,
    uploaded_slice_enabled: bool = false,
    /// Slice plane of the uploaded mesh (`{0, 0, 1, 0}` when not sliced).
    active_slice_plane: [4]f32 = .{ 0.0, 0.0, 1.0, 0.0 },
    /// Sliced mesh last uploaded (kept so SVG output can project the same geometry).
    sliced: ?plane_slice.SliceResult = null,
    /// Requested scalar (`ExportConfig.active_scalar_spec` / `active_scalar_idx`).
    scalar_spec: ?[]const u8 = null,
    scalar_idx: ?usize = null,
    /// Field projected into the loaded step's `Vertex.scalar`; `null` = parser default.
    active_field: ?usize = null,

    fn deinit(self: *MeshCache) void {
        self.clearSliced();
        if (self.mesh) |*m| {
            m.deinit(self.gpa);
            self.mesh = null;
        }
        self.step_idx = null;
    }

    fn clearSliced(self: *MeshCache) void {
        if (self.sliced) |*s| {
            s.deinit(self.gpa);
            self.sliced = null;
        }
    }

    /// Mesh currently on the GPU (sliced or full). Valid after `ensureUploaded`.
    fn displayMesh(self: *const MeshCache) *const soa.SoaMesh {
        if (self.uploaded_slice_enabled) {
            if (self.sliced) |*s| return &s.mesh;
        }
        return &self.mesh.?;
    }

    fn ensureStepLoaded(
        self: *MeshCache,
        io: std.Io,
        seq: *const dataset_sequence.DatasetSequence,
        step_idx: u32,
    ) !void {
        if (self.step_idx == step_idx and self.mesh != null) return;
        if (self.mesh) |*old| {
            old.deinit(self.gpa);
            self.mesh = null;
            self.step_idx = null;
        }
        var loaded = try seq.loadStepMesh(io, self.gpa, step_idx);
        errdefer loaded.deinit(self.gpa);
        const meta = try seq.stepMeta(step_idx);
        self.bbox = loaded.computeBoundingBox();
        self.scalar_range = loaded.computeScalarRange();
        self.active_field = null;
        const want_field: ?usize = if (self.scalar_spec) |spec|
            dataset_sequence.findScalarField(&loaded, spec)
        else
            self.scalar_idx;
        if (want_field) |field_idx| {
            if (dataset_sequence.applyActiveScalar(self.gpa, &loaded, field_idx)) |maybe_range| {
                if (maybe_range) |range| self.scalar_range = range;
                self.active_field = field_idx;
            } else |err| {
                if (err == error.OutOfMemory) return error.OutOfMemory;
                // Missing or malformed field in this step: keep the default `Vertex.scalar`.
            }
        }
        self.step_time = meta.time_value;
        self.label = meta.label;
        self.raw_verts = loaded.vertexCount();
        self.raw_cells = loaded.cellCount();
        self.mesh = loaded;
        self.step_idx = step_idx;
        self.uploaded_step = null;
    }

    fn ensureUploaded(
        self: *MeshCache,
        io: std.Io,
        seq: *const dataset_sequence.DatasetSequence,
        vk: *vk_context.VkContext,
        step_idx: u32,
        slice_enabled: bool,
        slice_axis: plane_slice.Axis,
        slice_pos: f32,
    ) !void {
        try self.ensureStepLoaded(io, seq, step_idx);
        const plane: ?plane_slice.Plane = if (slice_enabled) slicePlaneFor(self.bbox, slice_axis, slice_pos) else null;
        try self.ensureUploadedWithPlane(vk, step_idx, plane);
    }

    /// Uploads the loaded step (`ensureStepLoaded` first), sliced by `plane` when
    /// set, unless the same step and plane are already on the GPU.
    fn ensureUploadedWithPlane(
        self: *MeshCache,
        vk: *vk_context.VkContext,
        step_idx: u32,
        plane: ?plane_slice.Plane,
    ) !void {
        const slice_enabled = plane != null;
        const coeffs: [4]f32 = if (plane) |p| .{ p.a, p.b, p.c, p.d } else .{ 0.0, 0.0, 1.0, 0.0 };

        const need_upload = self.uploaded_step == null or
            self.uploaded_step.? != step_idx or
            self.uploaded_slice_enabled != slice_enabled or
            (slice_enabled and !std.mem.eql(f32, &self.active_slice_plane, &coeffs));

        if (!need_upload) return;

        const src = &self.mesh.?;
        self.active_slice_plane = coeffs;
        if (plane) |p| {
            var sliced = try plane_slice.sliceMesh(self.gpa, src, p, .{ .active_scalar = self.active_field });
            errdefer sliced.deinit(self.gpa);
            try self.uploadMesh(vk, &sliced.mesh);
            self.clearSliced();
            self.sliced = sliced;
        } else {
            try self.uploadMesh(vk, src);
            self.clearSliced();
        }

        self.uploaded_step = step_idx;
        self.uploaded_slice_enabled = slice_enabled;
    }

    fn uploadMesh(self: *const MeshCache, vk: *vk_context.VkContext, mesh: *const soa.SoaMesh) !void {
        if (self.slot_index == 0) {
            try vk.uploadSoaMesh(self.gpa, mesh);
        } else {
            try vk.uploadSoaMeshToSlot(self.gpa, self.slot_index, mesh);
        }
    }
};

/// Axis-aligned slice plane at normalized `pos` (`0..1`) across `bbox`;
/// world position `0` when `bbox` is invalid or flat on `axis`.
fn slicePlaneFor(bbox: soa.BoundingBox, axis: plane_slice.Axis, pos: f32) plane_slice.Plane {
    const ax_idx: usize = switch (axis) {
        .x => 0,
        .y => 1,
        .z => 2,
    };
    const min_v = bbox.min[ax_idx];
    const max_v = bbox.max[ax_idx];
    const world_pos = if (bbox.isValid() and max_v > min_v)
        min_v + (max_v - min_v) * pos
    else
        0.0;
    return plane_slice.Plane.fromAxisPos(axis, world_pos);
}

/// Validates export dimensions, FPS, frame count, and dataset bounds.
pub fn validateConfig(cfg: ExportConfig, output_path: []const u8, step_count: u32) ExportError!void {
    if (output_path.len == 0) return error.InvalidOutputPath;
    if (step_count == 0) return error.EmptyDataset;
    if (cfg.width < 64 or cfg.width > 7680) return error.InvalidExportConfig;
    if (cfg.height < 64 or cfg.height > 4320) return error.InvalidExportConfig;
    if (cfg.fps < 1 or cfg.fps > 120) return error.InvalidExportConfig;
    if (cfg.frame_count < 1 or cfg.frame_count > 10_000) return error.InvalidExportConfig;
    if (!std.math.isFinite(cfg.slice_pos) or cfg.slice_pos < 0.0 or cfg.slice_pos > 1.0) {
        return error.InvalidExportConfig;
    }
    if (!std.math.isFinite(cfg.zoom) or cfg.zoom <= 0.0) {
        return error.InvalidExportConfig;
    }
    if (cfg.ffmpeg_candidates.len == 0) return error.InvalidExportConfig;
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

/// Infers the format from the extension (`contracts/cli-and-mcp.md` rule 2).
/// Compatible with pre-003 behavior: snapshots with an unknown extension are
/// PNG, and animations to `.png`, `.jpg`, `.ppm`, an unknown extension, or a
/// directory name are PNG sequences.
pub fn inferFormat(output_path: []const u8, animated: bool) ExportError!ExportFormat {
    const trimmed = std.mem.trimEnd(u8, output_path, "/\\");
    if (trimmed.len == 0) return error.InvalidOutputPath;
    const ext = std.fs.path.extension(trimmed);
    const is = struct {
        fn f(e: []const u8, want: []const u8) bool {
            return std.ascii.eqlIgnoreCase(e, want);
        }
    }.f;

    if (animated) {
        if (is(ext, ".svg")) return .animated_svg;
        if (is(ext, ".apng")) return .apng;
        if (is(ext, ".gif")) return .gif;
        if (is(ext, ".mp4")) return .mp4;
        if (is(ext, ".webm")) return .webm;
        if (is(ext, ".mkv")) return .mkv;
        return .png_sequence;
    }
    if (is(ext, ".jpg") or is(ext, ".jpeg")) return .jpg;
    if (is(ext, ".ppm")) return .ppm;
    if (is(ext, ".svg")) return .svg;
    if (is(ext, ".apng") or is(ext, ".gif") or is(ext, ".mp4") or is(ext, ".webm") or is(ext, ".mkv")) {
        return error.FormatModeMismatch;
    }
    return .png;
}

pub fn validateJpegQuality(quality: u8) ExportError!void {
    if (quality < 1 or quality > 100) return error.InvalidJpegQuality;
}

pub fn validateCrf(codec: VideoCodec, crf: u8) ExportError!void {
    if (crf > codec.maxCrf()) return error.InvalidCrf;
}

/// Codec used when none is requested: VP9 for WebM, AV1 for MP4 / MKV
/// (`EXP-002`, 007: the bundled ffmpeg has no H.264 / H.265).
pub fn defaultCodecFor(container: ExportFormat) VideoCodec {
    return if (container == .webm) .vp9 else .av1;
}

/// True for the codecs that are not in the bundled ffmpeg (`EXP-016`).
pub fn codecNeedsWarning(codec: VideoCodec) bool {
    return codec == .h264 or codec == .h265;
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
/// `<stem>_001<ext>` .. `<stem>_999<ext>` (e.g. `p3_export.png` ->
/// `p3_export_001.png`). A name is taken when the path or its PNG-sequence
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
fn pathExists(io: std.Io, path: []const u8) bool {
    _ = std.Io.Dir.cwd().statFile(io, path, .{}) catch |err| return err != error.FileNotFound;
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
/// - Linux / BSD: `$XDG_CONFIG_HOME/p3/last_export_dir`, else `~/.config/p3/last_export_dir`
/// - Windows: `%APPDATA%\p3\last_export_dir`, else `%USERPROFILE%\AppData\Roaming\p3\last_export_dir`
/// - macOS: `~/Library/Application Support/p3/last_export_dir`
pub fn lastExportDirStatePathAlloc(
    gpa: std.mem.Allocator,
    os: @TypeOf(builtin.os.tag),
    inputs: ConfigDirInputs,
) error{OutOfMemory}!?[]u8 {
    const file = last_export_dir_file_name;
    switch (os) {
        .windows => {
            if (inputs.appdata) |base| return try std.fs.path.join(gpa, &.{ base, "p3", file });
            if (inputs.home) |home| return try std.fs.path.join(gpa, &.{ home, "AppData", "Roaming", "p3", file });
            return null;
        },
        .macos => {
            if (inputs.home) |home| return try std.fs.path.join(gpa, &.{ home, "Library", "Application Support", "p3", file });
            return null;
        },
        else => {
            if (inputs.xdg_config_home) |base| {
                if (std.fs.path.isAbsolute(base)) return try std.fs.path.join(gpa, &.{ base, "p3", file });
            }
            if (inputs.home) |home| return try std.fs.path.join(gpa, &.{ home, ".config", "p3", file });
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

/// Same 5-stop piecewise Viridis as `shaders/mesh.frag`.
const viridis_stops = [5][3]f32{
    .{ 0.2670, 0.0049, 0.3294 },
    .{ 0.2297, 0.3224, 0.5457 },
    .{ 0.1276, 0.5669, 0.5506 },
    .{ 0.3692, 0.7889, 0.3829 },
    .{ 0.9932, 0.9062, 0.1439 },
};

pub fn viridisColor(t: f32) svg_writer.Color {
    const safe_t = if (std.math.isFinite(t)) t else 0.0;
    const x = std.math.clamp(safe_t, 0.0, 1.0) * 4.0;
    const i: usize = @min(@as(usize, @intFromFloat(@floor(x))), 3);
    const f = x - @as(f32, @floatFromInt(i));
    var rgb: [3]u8 = undefined;
    for (0..3) |k| {
        const c = viridis_stops[i][k] + (viridis_stops[i + 1][k] - viridis_stops[i][k]) * f;
        rgb[k] = unitToByte(c);
    }
    return .{ .r = rgb[0], .g = rgb[1], .b = rgb[2] };
}

fn unitToByte(c: f32) u8 {
    return @intFromFloat(@round(std.math.clamp(c, 0.0, 1.0) * 255.0));
}

fn colorFromRgb(rgb: [3]f32) svg_writer.Color {
    return .{ .r = unitToByte(rgb[0]), .g = unitToByte(rgb[1]), .b = unitToByte(rgb[2]) };
}

/// How `buildSvgPrimitivesAlloc` draws the mesh.
pub const SvgMeshStyle = struct {
    representation: playback_controller.RepresentationMode = .auto,
    scalar_range: soa.ScalarRange = .{ .min = 0.0, .max = 1.0 },
    /// Viridis by `Vertex.scalar`; otherwise `default_color`.
    color_by_scalar: bool = true,
    default_color: svg_writer.Color = svg_writer.Color.white,
    line_width: f32 = 1.5,
    point_radius: f32 = 2.5,
    /// Shades triangle fills by their face normal (`shadeFaceColor`); lines and points stay flat.
    face_shading: bool = true,

    fn colorFor(self: SvgMeshStyle, scalar: f32) svg_writer.Color {
        if (!self.color_by_scalar) return self.default_color;
        const span = self.scalar_range.max - self.scalar_range.min;
        const t = if (span > 0.0) (scalar - self.scalar_range.min) / span else 0.0;
        return viridisColor(t);
    }
};

/// Two-sided face lighting for SVG `<polygon>` fills (research.md, FR-009):
/// `clamp(ambient + diffuse * |n . l|, 0, 1)`.
const svg_light_ambient: f32 = 0.32;
const svg_light_diffuse: f32 = 0.68;
/// Light direction in camera space: right, up, toward the viewer.
const svg_light_camera = [3]f32{ 0.35, 0.45, 0.82 };

fn vec3Dot(a: [3]f32, b: [3]f32) f32 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

fn vec3Sub(a: [3]f32, b: [3]f32) [3]f32 {
    return .{ a[0] - b[0], a[1] - b[1], a[2] - b[2] };
}

fn vec3Cross(a: [3]f32, b: [3]f32) [3]f32 {
    return .{
        a[1] * b[2] - a[2] * b[1],
        a[2] * b[0] - a[0] * b[2],
        a[0] * b[1] - a[1] * b[0],
    };
}

/// `null` for zero-length or non-finite vectors.
fn vec3Normalize(v: [3]f32) ?[3]f32 {
    const len = @sqrt(vec3Dot(v, v));
    if (!std.math.isFinite(len) or !(len > 0.0)) return null;
    const n = [3]f32{ v[0] / len, v[1] / len, v[2] / len };
    if (!std.math.isFinite(n[0]) or !std.math.isFinite(n[1]) or !std.math.isFinite(n[2])) return null;
    return n;
}

/// World-space direction of `svg_light_camera` for the column-major
/// view-projection `mvp` (`OrbitCamera.viewProjMatrix` layout). The camera
/// axes come from the matrix rows: row 0 is screen right, row 1 is screen down
/// (Vulkan clip Y), and the view direction is row 3 (`w`) for a perspective
/// projection or row 2 (depth) for an orthographic one.
/// `null` when the matrix has no usable axes.
fn svgLightDirection(mvp: [16]f32) ?[3]f32 {
    const m = mvp;
    const right = vec3Normalize(.{ m[0], m[4], m[8] }) orelse return null;
    const down = vec3Normalize(.{ m[1], m[5], m[9] }) orelse return null;
    const forward = vec3Normalize(.{ m[3], m[7], m[11] }) orelse
        vec3Normalize(.{ m[2], m[6], m[10] }) orelse return null;
    const l = svg_light_camera;
    var dir: [3]f32 = undefined;
    for (0..3) |k| {
        dir[k] = l[0] * right[k] - l[1] * down[k] - l[2] * forward[k];
    }
    return vec3Normalize(dir);
}

fn scaleChannel(c: u8, k: f32) u8 {
    return unitToByte(@as(f32, @floatFromInt(c)) / 255.0 * k);
}

/// `base` lit by `light` (world space) on the triangle `pts`; both faces are
/// lit alike. Degenerate or non-finite triangles, and `light == null`, keep `base`.
fn shadeFaceColor(base: svg_writer.Color, pts: [3][3]f32, light: ?[3]f32) svg_writer.Color {
    const l = light orelse return base;
    const n = vec3Normalize(vec3Cross(vec3Sub(pts[1], pts[0]), vec3Sub(pts[2], pts[0]))) orelse return base;
    const ndl = @abs(vec3Dot(n, l));
    if (!std.math.isFinite(ndl)) return base;
    const k = std.math.clamp(svg_light_ambient + svg_light_diffuse * ndl, 0.0, 1.0);
    return .{ .r = scaleChannel(base.r, k), .g = scaleChannel(base.g, k), .b = scaleChannel(base.b, k), .a = base.a };
}

/// Projects `mesh` with the column-major `mvp` into SVG primitives. Triangle
/// fills are shaded by their face normal against a camera-fixed light
/// (`shadeFaceColor`, unless `style.face_shading` is `false`); lines and
/// points keep flat colors:
/// - `auto`: triangles, explicit lines, and `vertex` / `poly_vertex` cells;
///   a mesh with none of these is drawn as points
/// - `surface`: triangles and explicit lines
/// - `wireframe`: every unique cell edge
/// - `points`: every vertex
/// Returns `null` without projecting anything when the candidate count
/// exceeds `budget` (`null` = no limit), so huge meshes never allocate a
/// vector frame that would be replaced by a raster anyway. Caller owns the
/// returned slice.
pub fn buildSvgPrimitivesAlloc(
    gpa: std.mem.Allocator,
    mesh: *const soa.SoaMesh,
    mvp: [16]f32,
    width: u32,
    height: u32,
    style: SvgMeshStyle,
    budget: ?usize,
) !?[]svg_writer.Primitive {
    const xs = mesh.xs();
    const ys = mesh.ys();
    const zs = mesh.zs();
    const sc = mesh.scalars();
    const repr = style.representation;

    const tris: []const u32 = if (repr == .auto or repr == .surface)
        try mesh.extractRenderTriangles(gpa)
    else
        &.{};
    defer gpa.free(tris);

    const line_mode: soa.LineExtractMode = if (repr == .wireframe) .all_edges else .explicit_lines_only;
    const lines: []const u32 = if (repr != .points)
        try mesh.extractRenderLines(gpa, line_mode)
    else
        &.{};
    defer gpa.free(lines);

    var vertex_cell_points: usize = 0;
    if (repr == .auto) {
        for (mesh.cell_types.items, 0..) |ct, ci| {
            if (ct == .vertex or ct == .poly_vertex) vertex_cell_points += mesh.cellIndices(ci).len;
        }
    }
    const has_geometry = tris.len >= 3 or lines.len >= 2 or vertex_cell_points > 0;
    const all_points = repr == .points or (repr == .auto and !has_geometry);
    const candidates = tris.len / 3 + lines.len / 2 + (if (all_points) xs.len else vertex_cell_points);
    if (budget) |limit| {
        if (candidates > limit) return null;
    }

    var out: std.ArrayList(svg_writer.Primitive) = .empty;
    errdefer out.deinit(gpa);
    try out.ensureTotalCapacity(gpa, candidates);

    const light: ?[3]f32 = if (style.face_shading) svgLightDirection(mvp) else null;
    var t: usize = 0;
    while (t + 2 < tris.len) : (t += 3) {
        var pts: [3][3]f32 = undefined;
        var s_sum: f32 = 0.0;
        for (0..3) |k| {
            const id = tris[t + k];
            pts[k] = .{ xs[id], ys[id], zs[id] };
            s_sum += sc[id];
        }
        const fill = shadeFaceColor(style.colorFor(s_sum / 3.0), pts, light);
        if (svg_writer.projectPolygon(mvp, &pts, width, height, fill, null)) |p| {
            try out.append(gpa, p);
        }
    }

    var l: usize = 0;
    while (l + 1 < lines.len) : (l += 2) {
        const a = lines[l];
        const b = lines[l + 1];
        const color = style.colorFor((sc[a] + sc[b]) * 0.5);
        if (svg_writer.projectLine(mvp, .{ xs[a], ys[a], zs[a] }, .{ xs[b], ys[b], zs[b] }, width, height, color, style.line_width)) |p| {
            try out.append(gpa, p);
        }
    }

    if (all_points) {
        for (0..xs.len) |id| {
            try appendPointPrimitive(gpa, &out, mvp, .{ xs[id], ys[id], zs[id] }, sc[id], width, height, style);
        }
    } else if (vertex_cell_points > 0) {
        for (mesh.cell_types.items, 0..) |ct, ci| {
            if (ct != .vertex and ct != .poly_vertex) continue;
            for (mesh.cellIndices(ci)) |id| {
                if (id >= xs.len) continue;
                try appendPointPrimitive(gpa, &out, mvp, .{ xs[id], ys[id], zs[id] }, sc[id], width, height, style);
            }
        }
    }

    return try out.toOwnedSlice(gpa);
}

fn appendPointPrimitive(
    gpa: std.mem.Allocator,
    out: *std.ArrayList(svg_writer.Primitive),
    mvp: [16]f32,
    p: [3]f32,
    scalar: f32,
    width: u32,
    height: u32,
    style: SvgMeshStyle,
) !void {
    if (svg_writer.projectCircle(mvp, p, style.point_radius, width, height, style.colorFor(scalar))) |prim| {
        try out.append(gpa, prim);
    }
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
            try std.Io.Dir.cwd().createDirPath(io, parent);
        }
    }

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
            const c = if (i == 0) &cache else &extra_caches[i - 1];
            c.ensureStepLoaded(io, &layer.seq, lm.localStep(i, init_step)) catch |err| {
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

    var base_cam = initial_cam orelse camera.OrbitCamera.fitToBounds(fit_bbox, cfg.preset);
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

    const total_frames: u32 = if (cfg.mode == .snapshot) 1 else cfg.frame_count;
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
    };

    var out = WriteOutcome{ .format = requested, .path = try gpa.dupe(u8, output_path) };
    errdefer gpa.free(out.path);

    switch (requested) {
        .png, .jpg, .ppm => out.bytes = try writeStill(&fr, requested, output_path),
        .svg => {
            const r = try writeSvgStill(&fr, output_path);
            out.bytes = r.bytes;
            out.svg_used_mode = r.used_mode;
        },
        .animated_svg => {
            const r = try writeAnimatedSvg(&fr, output_path);
            out.bytes = r.bytes;
            out.svg_used_mode = r.used_mode;
        },
        .apng => out.bytes = try writeApng(&fr, output_path),
        .gif => out.bytes = try writeGif(&fr, output_path),
        .png_sequence => try writeSequenceInto(&fr, output_path, &out),
        .mp4, .webm, .mkv => {
            const codec = try resolveVideoCodec(requested, cfg.video_codec);
            switch (try writeVideo(&fr, requested, codec, output_path)) {
                .encoded => |enc| {
                    out.codec = codec;
                    out.encoder = enc.encoder;
                    out.ffmpeg = enc.ffmpeg;
                    out.bytes = fileSize(io, output_path);
                },
                .fallback => |fb| {
                    if (fb.reason == .ffmpeg_failed) std.Io.Dir.cwd().deleteFile(io, output_path) catch {};
                    _ = try applyVideoFallback(cfg.ffmpeg_fallback, fb.reason);
                    out.fallback_reason = fb.reason;
                    out.ffmpeg = fb.ffmpeg;
                    try writeSequenceInto(&fr, output_path, &out);
                },
            }
        },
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
    };
}

/// Per-export state shared by the format writers.
const FrameRenderer = struct {
    io: std.Io,
    gpa: std.mem.Allocator,
    seq: *const dataset_sequence.DatasetSequence,
    vk: *vk_context.VkContext,
    overlay: *studio_overlay.StudioOverlay,
    cache: *MeshCache,
    base_cam: camera.OrbitCamera,
    cfg: ExportConfig,
    total_frames: u32,
    /// Multi-layer source (`ExportConfig.layers`); `null` = single `seq` / `cache`.
    layers: ?*layer_manager.LayerManager = null,
    /// Caches of layers `1..`, one per extra GPU slot (`cache` is layer 0).
    extra_caches: []MeshCache = &.{},

    fn render(self: *const FrameRenderer, frame_idx: u32) ![]u8 {
        if (self.layers != null) return renderLayeredFrame(self, self.cfg, frame_idx);
        return renderFrameForIndex(self.io, self.gpa, self.seq, self.vk, self.overlay, self.cache, self.base_cam, self.cfg, frame_idx, self.total_frames);
    }

    /// Raster for SVG hybrid output: the vector colorbar and text replace the HUD.
    fn renderWithoutHud(self: *const FrameRenderer, frame_idx: u32) ![]u8 {
        var cfg = self.cfg;
        cfg.show_hud = false;
        if (self.layers != null) return renderLayeredFrame(self, cfg, frame_idx);
        return renderFrameForIndex(self.io, self.gpa, self.seq, self.vk, self.overlay, self.cache, self.base_cam, cfg, frame_idx, self.total_frames);
    }

    /// Cache of layer `index` (multi-layer mode).
    fn layerCache(self: *const FrameRenderer, index: usize) *MeshCache {
        return if (index == 0) self.cache else &self.extra_caches[index - 1];
    }

    /// Cache whose label, time, and scalar range the HUD shows in multi-layer mode:
    /// the active layer when it is visible and loaded, else the first such layer.
    fn hudCache(self: *const FrameRenderer) ?*MeshCache {
        const lm = self.layers.?;
        const active = lm.active_layer_index;
        if (active < lm.layerCount() and lm.layers.items[active].visible and self.layerCache(active).mesh != null) {
            return self.layerCache(active);
        }
        for (lm.layers.items, 0..) |*layer, i| {
            if (layer.visible and self.layerCache(i).mesh != null) return self.layerCache(i);
        }
        return null;
    }

    /// Right-HUD card fields in multi-layer mode: label, counts, and time of
    /// `hudCache` (the active layer), never a sum over the layers (`FR-008`).
    fn layeredHudFields(self: *const FrameRenderer) LayeredHudFields {
        const hc = self.hudCache() orelse return .{};
        return .{
            .dataset_label = hc.label,
            .vertex_count = hc.raw_verts,
            .cell_count = hc.raw_cells,
            .step_time = hc.step_time,
        };
    }
};

/// See `FrameRenderer.layeredHudFields`.
const LayeredHudFields = struct {
    dataset_label: []const u8 = "",
    vertex_count: usize = 0,
    cell_count: usize = 0,
    step_time: f64 = 0.0,
};

const WriteOutcome = struct {
    format: ExportFormat,
    /// Owned.
    path: []u8,
    bytes: u64 = 0,
    codec: ?VideoCodec = null,
    encoder: ?VideoEncoder = null,
    fallback_reason: FallbackReason = .none,
    /// Borrowed from `ExportConfig.ffmpeg_candidates`.
    ffmpeg: ?ffmpeg_locator.Candidate = null,
    svg_used_mode: ?svg_writer.UsedMode = null,
};

fn elapsedMs(io: std.Io, t0: anytype) f64 {
    return @as(f64, @floatFromInt(t0.untilNow(io).raw.nanoseconds)) / 1_000_000.0;
}

/// Size of the file at `path`, or 0 if it cannot be read.
fn fileSize(io: std.Io, path: []const u8) u64 {
    const file = std.Io.Dir.cwd().openFile(io, path, .{}) catch return 0;
    defer file.close(io);
    const st = file.stat(io) catch return 0;
    return st.size;
}

fn writeBytesFile(io: std.Io, path: []const u8, bytes: []const u8) !void {
    var file = try std.Io.Dir.cwd().createFile(io, path, .{ .truncate = true });
    defer file.close(io);
    try file.writeStreamingAll(io, bytes);
}

fn writeStill(fr: *const FrameRenderer, format: ExportFormat, path: []const u8) !u64 {
    const cfg = fr.cfg;
    const rgba = try fr.render(0);
    defer fr.gpa.free(rgba);
    switch (format) {
        .ppm => try vk_context.VkContext.writePpm(fr.io, path, rgba, cfg.width, cfg.height),
        .jpg => try jpeg_writer.writeJpegFile(fr.io, fr.gpa, path, rgba, cfg.width, cfg.height, cfg.jpeg_quality),
        else => try png_writer.writePngFileLevel(fr.io, fr.gpa, path, rgba, cfg.width, cfg.height, cfg.png_compression),
    }
    return fileSize(fr.io, path);
}

fn writeApng(fr: *const FrameRenderer, path: []const u8) !u64 {
    const cfg = fr.cfg;
    var enc = try apng_writer.ApngEncoder.init(
        fr.gpa,
        cfg.width,
        cfg.height,
        fr.total_frames,
        apng_writer.ApngOptions.fromFps(cfg.fps, cfg.loop_count, cfg.png_compression),
    );
    defer enc.deinit();
    for (0..fr.total_frames) |fi| {
        const rgba = try fr.render(@intCast(fi));
        defer fr.gpa.free(rgba);
        try enc.addFrame(rgba);
    }
    try enc.finishToFile(fr.io, path);
    return fileSize(fr.io, path);
}

fn writeGif(fr: *const FrameRenderer, path: []const u8) !u64 {
    {
        var file = try std.Io.Dir.cwd().createFile(fr.io, path, .{ .truncate = true });
        defer file.close(fr.io);

        var write_buf: [16 * 1024]u8 = undefined;
        var file_writer = file.writer(fr.io, &write_buf);

        encodeGifFrames(fr, &file_writer.interface) catch |err| switch (err) {
            error.WriteFailed => return file_writer.err orelse error.WriteFailed,
            else => |e| return e,
        };
        try file_writer.flush();
    }
    return fileSize(fr.io, path);
}

fn encodeGifFrames(fr: *const FrameRenderer, out: *std.Io.Writer) !void {
    const cfg = fr.cfg;
    var enc = try gif_writer.GifEncoder.init(fr.gpa, out, cfg.width, cfg.height, .{
        .loop_count = cfg.loop_count,
        .delay_cs = gif_writer.delayCsFromFps(cfg.fps),
    });
    defer enc.deinit();
    for (0..fr.total_frames) |fi| {
        const rgba = try fr.render(@intCast(fi));
        defer fr.gpa.free(rgba);
        try enc.addFrame(rgba);
    }
    try enc.finish();
}

/// Writes all frames into `resolveSequenceDirAlloc(output_path)` and makes
/// that directory the result path.
fn writeSequenceInto(fr: *const FrameRenderer, output_path: []const u8, out: *WriteOutcome) !void {
    const seq_dir = try resolveSequenceDirAlloc(fr.gpa, output_path);
    fr.gpa.free(out.path);
    out.path = seq_dir;
    out.format = .png_sequence;
    out.bytes = try writePngSequence(fr, seq_dir);
}

fn writePngSequence(fr: *const FrameRenderer, seq_dir: []const u8) !u64 {
    const cfg = fr.cfg;
    try std.Io.Dir.cwd().createDirPath(fr.io, seq_dir);

    var total: u64 = 0;
    for (0..fr.total_frames) |fi| {
        const frame_idx: u32 = @intCast(fi);
        const rgba = try fr.render(frame_idx);
        defer fr.gpa.free(rgba);

        const frame_path = try std.fmt.allocPrint(fr.gpa, "{s}/frame_{d:0>4}.png", .{ seq_dir, frame_idx });
        defer fr.gpa.free(frame_path);
        try png_writer.writePngFileLevel(fr.io, fr.gpa, frame_path, rgba, cfg.width, cfg.height, cfg.png_compression);
        total += fileSize(fr.io, frame_path);
    }
    return total;
}

const VideoOutcome = union(enum) {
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

const ProbeCtx = struct { io: std.Io, gpa: std.mem.Allocator };

fn probeWithCtx(ctx: ProbeCtx, path: []const u8) ?FfmpegProbe {
    return probeFfmpeg(ctx.io, ctx.gpa, path);
}

/// Pipes all frames into `ffmpeg`. Rendering errors are returned; any ffmpeg
/// problem becomes `.fallback` so the caller can apply `ffmpeg_fallback`.
fn writeVideo(fr: *const FrameRenderer, container: ExportFormat, codec: VideoCodec, path: []const u8) !VideoOutcome {
    const cfg = fr.cfg;
    const io = fr.io;
    const gpa = fr.gpa;

    const chosen = switch (chooseFfmpeg(cfg.ffmpeg_candidates, codec, ProbeCtx{ .io = io, .gpa = gpa }, probeWithCtx)) {
        .encoded => |e| e,
        .fallback => |fb| return .{ .fallback = fb },
    };
    const encoder = chosen.encoder;
    const ffmpeg = chosen.ffmpeg;

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const argv = try buildFfmpegArgv(arena_state.allocator(), .{
        .ffmpeg_path = ffmpeg.path,
        .width = cfg.width,
        .height = cfg.height,
        .fps = cfg.fps,
        .container = container,
        .encoder = encoder,
        .crf = cfg.crf,
        .preset = cfg.encoder_preset,
        .output_path = path,
    });

    var child = std.process.spawn(io, .{
        .argv = argv,
        .stdin = .pipe,
        .stdout = .ignore,
        .stderr = .ignore,
    }) catch return .{ .fallback = .{ .reason = .ffmpeg_not_found, .ffmpeg = ffmpeg } };

    var pipe_ok = true;
    for (0..fr.total_frames) |fi| {
        const rgba = fr.render(@intCast(fi)) catch |err| {
            child.kill(io);
            return err;
        };
        defer gpa.free(rgba);

        if (child.stdin) |stdin_file| {
            stdin_file.writeStreamingAll(io, rgba) catch {
                pipe_ok = false;
                break;
            };
        } else {
            pipe_ok = false;
            break;
        }
    }

    if (child.stdin) |stdin_file| {
        stdin_file.close(io);
        child.stdin = null;
    }

    const failed: VideoOutcome = .{ .fallback = .{ .reason = .ffmpeg_failed, .ffmpeg = ffmpeg } };
    if (!pipe_ok) {
        child.kill(io);
        return failed;
    }

    const term = child.wait(io) catch return failed;
    if (!term.success()) return failed;
    return .{ .encoded = .{ .encoder = encoder, .ffmpeg = ffmpeg } };
}

const SvgPrep = struct {
    primitives: []const svg_writer.Primitive,
    /// The frame had more candidates than the budget and was not projected.
    over_budget: bool = false,
    hud: []const svg_writer.HudText,
    scalar_range: soa.ScalarRange,
};

/// Which primitives `prepareSvgFrame` builds.
const PrimitivePlan = union(enum) {
    /// Forced hybrid output: no vector geometry.
    skip,
    /// Explicit `vector` mode: no guard.
    unlimited,
    /// `auto` mode: give up (raster) above this many candidates.
    budget: usize,
};

const SvgOutcome = struct {
    bytes: u64,
    used_mode: svg_writer.UsedMode,
};

/// Uploads frame `frame_idx` and projects the uploaded mesh per `plan`.
/// Memory comes from `arena`.
fn prepareSvgFrame(fr: *const FrameRenderer, arena: std.mem.Allocator, frame_idx: u32, plan: PrimitivePlan) !SvgPrep {
    if (fr.layers != null) return prepareLayeredSvgFrame(fr, arena, frame_idx, plan);
    const cfg = fr.cfg;
    const total_steps = fr.seq.stepCount();
    const st = frameState(cfg, total_steps, fr.base_cam, frame_idx, fr.total_frames);
    try fr.cache.ensureUploaded(fr.io, fr.seq, fr.vk, st.step_idx, st.slice_enabled, cfg.slice_axis, st.slice_pos);

    const mesh = fr.cache.displayMesh();
    const range = mesh.computeScalarRange();
    const display = fr.vk.display;

    var primitives: []const svg_writer.Primitive = &.{};
    var over_budget = false;
    const budget: ?usize = switch (plan) {
        .skip => null,
        .unlimited => null,
        .budget => |n| n,
    };
    if (plan != .skip) {
        const aspect = @as(f32, @floatFromInt(cfg.width)) / @as(f32, @floatFromInt(@max(cfg.height, 1)));
        const built = try buildSvgPrimitivesAlloc(arena, mesh, st.cam.viewProjMatrix(aspect), cfg.width, cfg.height, .{
            .representation = display.representation,
            .scalar_range = range,
            .color_by_scalar = mesh.has_scalar or range.max > range.min,
            .default_color = colorFromRgb(display.defaultGeometryColor()),
            .line_width = display.line_width_px,
            // Same size as the raster export (`DisplayConfig.point_size_px` is a diameter).
            .point_radius = display.point_size_px * 0.5,
        }, budget);
        if (built) |prims| primitives = prims else over_budget = true;
    }

    return .{
        .primitives = primitives,
        .over_budget = over_budget,
        .hud = try svgInfoHudAlloc(arena, cfg, display.bg_color_rgb, fr.cache.label, st.step_idx, total_steps, fr.cache.step_time),
        .scalar_range = range,
    };
}

/// Dataset name and step / time text of one SVG frame; empty when
/// `effectiveHud(cfg).info` is `false`. Memory comes from `arena`.
fn svgInfoHudAlloc(
    arena: std.mem.Allocator,
    cfg: ExportConfig,
    bg: [3]f32,
    label: []const u8,
    step_idx: u32,
    total_steps: u32,
    step_time: f64,
) ![]const svg_writer.HudText {
    var hud: std.ArrayList(svg_writer.HudText) = .empty;
    if (effectiveHud(cfg).info) {
        const text_color = hudTextColor(bg);
        try hud.append(arena, .{ .x = 16.0, .y = 28.0, .text = label, .size = 16.0, .color = text_color, .bold = true });
        const status = try std.fmt.allocPrint(arena, "step {d}/{d}  t = {d:.4}", .{ step_idx + 1, total_steps, step_time });
        try hud.append(arena, .{ .x = 16.0, .y = 50.0, .text = status, .size = 13.0, .color = text_color });
    }
    return try hud.toOwnedSlice(arena);
}

fn hudTextColor(bg: [3]f32) svg_writer.Color {
    const luma = 0.2126 * bg[0] + 0.7152 * bg[1] + 0.0722 * bg[2];
    return if (luma > 0.5) .{ .r = 20, .g = 24, .b = 32 } else .{ .r = 235, .g = 238, .b = 243 };
}

fn viridisColorStops() [5]svg_writer.ColorStop {
    var stops: [5]svg_writer.ColorStop = undefined;
    for (0..5) |i| {
        const t = @as(f32, @floatFromInt(i)) / 4.0;
        stops[i] = .{ .offset = t, .color = viridisColor(t) };
    }
    return stops;
}

/// `stops` must outlive the returned options.
fn svgBaseOptions(fr: *const FrameRenderer, stops: []const svg_writer.ColorStop, range: soa.ScalarRange) svg_writer.SvgOptions {
    return svgOptionsFor(fr.cfg, fr.vk.display.bg_color_rgb, stops, range);
}

/// SVG options for `cfg` on background `bg`; the colorbar follows
/// `effectiveHud(cfg).colorbar`. `stops` must outlive the returned options.
fn svgOptionsFor(cfg: ExportConfig, bg: [3]f32, stops: []const svg_writer.ColorStop, range: soa.ScalarRange) svg_writer.SvgOptions {
    const hud = effectiveHud(cfg);
    const w: f32 = @floatFromInt(cfg.width);
    const h: f32 = @floatFromInt(cfg.height);
    return .{
        .width = cfg.width,
        .height = cfg.height,
        .mode = cfg.svg_mode,
        .max_vector_primitives = cfg.svg_max_vector_primitives orelse svg_writer.default_max_vector_primitives,
        .background = colorFromRgb(bg),
        .colorbar = if (hud.colorbar) .{
            .x = w - 72.0,
            .y = h * 0.2,
            .width = 14.0,
            .height = h * 0.6,
            .stops = stops,
            .min_value = range.min,
            .max_value = range.max,
            .text_color = hudTextColor(bg),
        } else null,
        .hud_visibility = svgHudVisibility(hud),
    };
}

fn writeSvgStill(fr: *const FrameRenderer, path: []const u8) !SvgOutcome {
    const cfg = fr.cfg;
    var arena_state = std.heap.ArenaAllocator.init(fr.gpa);
    defer arena_state.deinit();

    const limit = cfg.svg_max_vector_primitives orelse svg_writer.default_max_vector_primitives;
    const plan: PrimitivePlan = switch (cfg.svg_mode) {
        .hybrid => .skip,
        .vector => .unlimited,
        .auto => .{ .budget = limit },
    };
    const prep = try prepareSvgFrame(fr, arena_state.allocator(), 0, plan);
    const used: svg_writer.UsedMode = if (prep.over_budget)
        .hybrid
    else
        svg_writer.resolveMode(cfg.svg_mode, prep.primitives.len, limit);

    const raster: ?[]u8 = if (used == .hybrid) try fr.renderWithoutHud(0) else null;
    defer if (raster) |r| fr.gpa.free(r);

    const stops = viridisColorStops();
    const empty: []const svg_writer.Primitive = &.{};
    var opts = svgBaseOptions(fr, &stops, prep.scalar_range);
    // Make the writer agree with the decision made here (it re-resolves the mode).
    opts.mode = if (used == .hybrid) .hybrid else cfg.svg_mode;
    var res = try svg_writer.encodeSvgAlloc(fr.gpa, .{
        .primitives = if (used == .vector) prep.primitives else empty,
        .raster_rgba = raster,
        .hud = prep.hud,
    }, opts);
    defer res.deinit(fr.gpa);

    try writeBytesFile(fr.io, path, res.bytes);
    return .{ .bytes = res.bytes.len, .used_mode = res.used_mode };
}

/// Streams frames into `AnimatedSvgWriter`. In `auto` mode, once a frame
/// would exceed the remaining total primitive budget, that frame and all
/// later ones are rendered and embedded as rasters (the writer is switched
/// to `.hybrid`, so frames over budget are never projected).
/// The colorbar range is taken from frame 0.
fn writeAnimatedSvg(fr: *const FrameRenderer, path: []const u8) !SvgOutcome {
    const cfg = fr.cfg;
    const limit = cfg.svg_max_vector_primitives orelse svg_writer.default_max_animated_primitives;
    const initial_mode: svg_writer.UsedMode = if (cfg.svg_mode == .hybrid) .hybrid else .vector;
    const stops = viridisColorStops();

    var first_arena = std.heap.ArenaAllocator.init(fr.gpa);
    defer first_arena.deinit();
    const first_plan: PrimitivePlan = switch (cfg.svg_mode) {
        .hybrid => .skip,
        .vector => .unlimited,
        .auto => .{ .budget = limit },
    };
    const first = try prepareSvgFrame(fr, first_arena.allocator(), 0, first_plan);

    var writer = try svg_writer.AnimatedSvgWriter.init(fr.gpa, .{
        .base = svgBaseOptions(fr, &stops, first.scalar_range),
        .fps = cfg.fps,
        .loop_count = cfg.loop_count,
        .max_total_primitives = limit,
    }, fr.total_frames, initial_mode);
    defer writer.deinit();

    try addAnimatedSvgFrame(fr, &writer, first, 0);
    var fi: u32 = 1;
    while (fi < fr.total_frames) : (fi += 1) {
        var arena_state = std.heap.ArenaAllocator.init(fr.gpa);
        defer arena_state.deinit();
        const plan: PrimitivePlan = if (writer.used_mode == .hybrid)
            .skip
        else if (cfg.svg_mode == .vector)
            .unlimited
        else
            .{ .budget = limit -| writer.vector_total };
        const prep = try prepareSvgFrame(fr, arena_state.allocator(), fi, plan);
        try addAnimatedSvgFrame(fr, &writer, prep, fi);
    }

    var res = try writer.finishAlloc();
    defer res.deinit(fr.gpa);
    try writeBytesFile(fr.io, path, res.bytes);
    return .{ .bytes = res.bytes.len, .used_mode = res.used_mode };
}

fn addAnimatedSvgFrame(
    fr: *const FrameRenderer,
    writer: *svg_writer.AnimatedSvgWriter,
    prep: SvgPrep,
    frame_idx: u32,
) !void {
    // An unprojected frame carries no primitives, so the writer's own guard
    // would not see the overflow; switch it to raster frames explicitly.
    if (prep.over_budget) writer.used_mode = .hybrid;
    const need_raster = writer.used_mode == .hybrid;
    const raster: ?[]u8 = if (need_raster) try fr.renderWithoutHud(frame_idx) else null;
    defer if (raster) |r| fr.gpa.free(r);
    try writer.addFrame(.{
        .primitives = prep.primitives,
        .raster_rgba = raster,
        .hud = prep.hud,
    });
}

/// Step, camera, and slice of frame `frame_idx` (shared by raster and SVG output).
const FrameState = struct {
    step_idx: u32,
    cam: camera.OrbitCamera,
    slice_enabled: bool,
    slice_pos: f32,
};

fn frameState(
    cfg: ExportConfig,
    total_steps: u32,
    base_cam: camera.OrbitCamera,
    frame_idx: u32,
    total_frames: u32,
) FrameState {
    const step_idx: u32 = switch (cfg.mode) {
        .timeseries => @intCast((@as(u64, frame_idx) * @as(u64, total_steps)) / @as(u64, total_frames)),
        .snapshot, .turntable, .slice_sweep => @min(cfg.step, total_steps - 1),
    };

    var cam = base_cam;
    if (cfg.mode == .turntable) {
        const frac = @as(f32, @floatFromInt(frame_idx)) / @as(f32, @floatFromInt(total_frames));
        cam.yaw_rad += 2.0 * std.math.pi * frac;
        cam.clampState();
    }

    const slice_enabled = switch (cfg.mode) {
        .slice_sweep => true,
        else => cfg.slice_enabled,
    };
    const slice_pos: f32 = switch (cfg.mode) {
        .slice_sweep => if (total_frames > 1)
            @as(f32, @floatFromInt(frame_idx)) / @as(f32, @floatFromInt(total_frames - 1))
        else
            cfg.slice_pos,
        else => cfg.slice_pos,
    };

    return .{ .step_idx = step_idx, .cam = cam, .slice_enabled = slice_enabled, .slice_pos = slice_pos };
}

fn renderFrameForIndex(
    io: std.Io,
    gpa: std.mem.Allocator,
    seq: *const dataset_sequence.DatasetSequence,
    vk: *vk_context.VkContext,
    overlay: *studio_overlay.StudioOverlay,
    cache: *MeshCache,
    base_cam: camera.OrbitCamera,
    cfg: ExportConfig,
    frame_idx: u32,
    total_frames: u32,
) ![]u8 {
    const total_steps = seq.stepCount();
    const st = frameState(cfg, total_steps, base_cam, frame_idx, total_frames);
    const step_idx = st.step_idx;
    const cam = st.cam;
    const slice_enabled = st.slice_enabled;
    const slice_pos = st.slice_pos;

    try cache.ensureUploaded(io, seq, vk, step_idx, slice_enabled, cfg.slice_axis, slice_pos);

    const hud = effectiveHud(cfg);
    if (rasterHudVisible(hud)) {
        const ui_state = studio_overlay.UiSnapshotState{
            .width = cfg.width,
            .height = cfg.height,
            .has_dataset = true,
            .dataset_label = cache.label,
            .vertex_count = cache.raw_verts,
            .cell_count = cache.raw_cells,
            .scalar_min = cache.scalar_range.min,
            .scalar_max = cache.scalar_range.max,
            .step_index = step_idx,
            .total_steps = total_steps,
            .step_time = cache.step_time,
            .is_playing = cfg.mode != .snapshot,
            .loop_enabled = false,
            .fps = @floatFromInt(cfg.fps),
            .slice_enabled = slice_enabled,
            .slice_axis = cfg.slice_axis,
            .slice_pos = slice_pos,
            .cam_basis = cam.basisVectors(),
            .toast_text = null,
            .display = vk.display,
            .wide_lines_supported = vk.supportsWideLines(),
        };
        const verts = try overlay.buildExportHudVertices(ui_state, hud);
        try vk.uploadUiOverlay(overlay.atlasPtr(), verts);
    } else {
        try vk.uploadUiOverlay(null, &.{});
    }

    return try vk.renderOffscreenFrame(gpa, .{
        .slice_plane = cache.active_slice_plane,
        .slice_enabled = slice_enabled,
        .point_size = vk.display.point_size_px,
        .orbit_camera = cam,
    });
}

/// Brings every GPU slot in line with the layers for frame state `st`
/// (`layer_sync.qnt` `multiLayerStepSyncInv`): each visible layer `i` holds its
/// local step `localStep(i, st.step_idx)` in slot `i` with the layer's
/// representation; hidden layers get a hidden slot and no upload. All layers are
/// sliced by one shared plane across the union of the visible layers' bounds.
/// Returns that plane for `RenderParams.slice_plane`.
fn syncLayerSlots(fr: *const FrameRenderer, cfg: ExportConfig, st: FrameState) ![4]f32 {
    const lm = fr.layers.?;
    const vk = fr.vk;
    lm.setGlobalStep(st.step_idx);
    try vk.ensureSlotCount(lm.layerCount());
    while (vk.slotCount() > lm.layerCount()) {
        try vk.removeSlot(vk.slotCount() - 1);
    }

    for (lm.layers.items, 0..) |*layer, i| {
        if (!layer.visible) continue;
        const c = fr.layerCache(i);
        const local = lm.localStep(i, st.step_idx);
        c.ensureStepLoaded(fr.io, &layer.seq, local) catch |err| {
            noteLayerLoadFailure(cfg, i);
            return err;
        };
        layer.raw_bbox = c.bbox;
        if (c.mesh) |*m| {
            layer.stats = layer_manager.computeMeshStats(m, local, layer.seq.stepCount(), c.step_time);
        }
    }

    var sync_plan = try layer_manager.planSlotSync(fr.gpa, lm, vk.slotCount(), false);
    defer sync_plan.deinit(fr.gpa);

    const world_plane: ?plane_slice.Plane = if (st.slice_enabled)
        slicePlaneFor(sync_plan.slice_ref_bbox, cfg.slice_axis, st.slice_pos)
    else
        null;
    const world_coeffs: [4]f32 = if (world_plane) |p| .{ p.a, p.b, p.c, p.d } else .{ 0.0, 0.0, 1.0, 0.0 };

    for (lm.layers.items, 0..) |*layer, i| {
        const action = sync_plan.actions[i];
        const reupload = try vk.setSlotRepresentation(i, layer.representation);
        try vk.setSlotVisible(i, action.visible);
        try vk.setSlotAppearance(i, action.appearance);
        try vk.setSlotEffectiveScalarRange(i, action.effective_scalar_range);
        if (!action.visible) continue;

        const c = fr.layerCache(i);
        if (reupload) c.uploaded_step = null;
        const local_plane: ?plane_slice.Plane = if (world_plane != null) blk: {
            const lp = layer_manager.localSlicePlane(world_coeffs, action.appearance.offset);
            break :blk .{ .a = lp[0], .b = lp[1], .c = lp[2], .d = lp[3] };
        } else null;
        try c.ensureUploadedWithPlane(vk, action.target_step, local_plane);
        try lm.markUploaded(i, action.target_step);
    }

    return world_coeffs;
}

/// Multi-layer counterpart of `renderFrameForIndex`: draws every visible layer of
/// `fr.layers` at frame `frame_idx` into one offscreen image (including Side-by-Side,
/// unified color scale, translucent solid tints, 3D offsets, and Comparison HUD).
fn renderLayeredFrame(fr: *const FrameRenderer, cfg: ExportConfig, frame_idx: u32) ![]u8 {
    const lm = fr.layers.?;
    const vk = fr.vk;
    const total_steps = lm.globalTotalSteps();
    const st = frameState(cfg, total_steps, fr.base_cam, frame_idx, fr.total_frames);
    const slice_plane = try syncLayerSlots(fr, cfg, st);

    const hud = effectiveHud(cfg);
    const need_ui = rasterHudVisible(hud) or (lm.comparison.layout == .side_by_side and lm.visibleLayerCount() >= 2);
    if (need_ui) {
        var row_views: [32]studio_overlay.LayerRowView = undefined;
        var row_len: usize = 0;
        for (lm.layers.items, 0..) |*layer, i| {
            if (row_len < row_views.len) {
                row_views[row_len] = .{
                    .id = layer.id,
                    .name = layer.name,
                    .visible = layer.visible,
                    .representation = layer.representation,
                    .step_count = layer.seq.stepCount(),
                    .active = i == lm.active_layer_index,
                    .opacity = layer.appearance.opacity,
                    .color_mode = layer.appearance.color_mode,
                    .tint_rgb = layer.appearance.tint_rgb,
                    .offset = layer.appearance.offset,
                    .stats = layer.stats,
                };
                row_len += 1;
            }
        }
        const card = fr.layeredHudFields();
        const range = lm.effectiveLayerScalarRange(lm.active_layer_index);
        const ui_state = studio_overlay.UiSnapshotState{
            .width = cfg.width,
            .height = cfg.height,
            .has_dataset = true,
            .dataset_label = card.dataset_label,
            // Counts of the same layer as the label, not a sum (`FR-008`).
            .vertex_count = card.vertex_count,
            .cell_count = card.cell_count,
            .scalar_min = range.min,
            .scalar_max = range.max,
            .step_index = st.step_idx,
            .total_steps = total_steps,
            .step_time = card.step_time,
            .is_playing = cfg.mode != .snapshot,
            .loop_enabled = false,
            .fps = @floatFromInt(cfg.fps),
            .slice_enabled = st.slice_enabled,
            .slice_axis = cfg.slice_axis,
            .slice_pos = st.slice_pos,
            .cam_basis = st.cam.basisVectors(),
            .toast_text = null,
            .display = vk.display,
            .wide_lines_supported = vk.supportsWideLines(),
            .layer_count = lm.layerCount(),
            .layers = row_views[0..row_len],
            .comparison = lm.comparison,
        };
        const verts = try fr.overlay.buildExportHudVertices(ui_state, hud);
        try vk.uploadUiOverlay(fr.overlay.atlasPtr(), verts);
    } else {
        try vk.uploadUiOverlay(null, &.{});
    }

    return try vk.renderOffscreenFrame(fr.gpa, .{
        .slice_plane = slice_plane,
        .slice_enabled = st.slice_enabled,
        .point_size = vk.display.point_size_px,
        .orbit_camera = st.cam,
        .layout = lm.comparison.layout,
    });
}

fn applySvgPrimitivePaneAndOpacity(prims: []svg_writer.Primitive, dx: f32, dy: f32, alpha: u8) void {
    for (prims) |*prim| {
        switch (prim.*) {
            .line => |*l| {
                l.x0 += dx;
                l.y0 += dy;
                l.x1 += dx;
                l.y1 += dy;
                l.color.a = alpha;
            },
            .polygon => |*p| {
                for (p.points[0..p.count]) |*pt| {
                    pt[0] += dx;
                    pt[1] += dy;
                }
                p.fill.a = alpha;
                if (p.stroke) |*s| s.a = alpha;
            },
            .circle => |*c| {
                c.cx += dx;
                c.cy += dy;
                c.fill.a = alpha;
            },
        }
    }
}

/// Multi-layer counterpart of `prepareSvgFrame`: projects every visible layer
/// honoring unified/per-layer color scale, solid tint, opacity, 3D offset, and
/// Side-by-Side split panes.
fn prepareLayeredSvgFrame(fr: *const FrameRenderer, arena: std.mem.Allocator, frame_idx: u32, plan: PrimitivePlan) !SvgPrep {
    const cfg = fr.cfg;
    const lm = fr.layers.?;
    const total_steps = lm.globalTotalSteps();
    const st = frameState(cfg, total_steps, fr.base_cam, frame_idx, fr.total_frames);
    _ = try syncLayerSlots(fr, cfg, st);
    const display = fr.vk.display;

    const hc = fr.hudCache();
    const range = lm.effectiveLayerScalarRange(lm.active_layer_index);

    var primitives: []const svg_writer.Primitive = &.{};
    var over_budget = false;
    if (plan != .skip) {
        var remaining: ?usize = switch (plan) {
            .skip, .unlimited => null,
            .budget => |n| n,
        };
        const vis_total = lm.visibleLayerCount();
        const split_mode = lm.comparison.layout == .side_by_side and vis_total >= 2;
        const pane_grid = if (split_mode)
            layer_manager.computeComparisonPanes(@floatFromInt(cfg.width), @floatFromInt(cfg.height), vis_total)
        else
            layer_manager.ComparisonPaneGrid{};

        var all: std.ArrayList(svg_writer.Primitive) = .empty;
        var vis_ord: usize = 0;
        for (lm.layers.items, 0..) |*layer, i| {
            if (!layer.visible) continue;
            defer vis_ord += 1;
            if (split_mode and vis_ord >= pane_grid.count) break;

            const c = fr.layerCache(i);
            if (c.mesh == null) continue;
            const mesh = c.displayMesh();
            const app = layer.appearance;
            const eff_range = lm.effectiveLayerScalarRange(i);
            const local_range = mesh.computeScalarRange();

            const proj_w: u32 = if (split_mode)
                @max(1, @as(u32, @intFromFloat(@round(pane_grid.panes[vis_ord].rect.w))))
            else
                cfg.width;
            const proj_h: u32 = if (split_mode)
                @max(1, @as(u32, @intFromFloat(@round(pane_grid.panes[vis_ord].rect.h))))
            else
                cfg.height;
            const dx: f32 = if (split_mode) pane_grid.panes[vis_ord].rect.x else 0.0;
            const dy: f32 = if (split_mode) pane_grid.panes[vis_ord].rect.y else 0.0;

            const aspect = @as(f32, @floatFromInt(proj_w)) / @as(f32, @floatFromInt(@max(proj_h, 1)));
            const mvp = vk_context.translateMvp(st.cam.viewProjMatrix(aspect), app.sanitizedOffset());
            const base_rgb = if (app.color_mode == .solid_tint) app.tint_rgb else display.defaultGeometryColor();
            const color_by_scalar = (app.color_mode == .scalar_colormap) and (mesh.has_scalar or local_range.max > local_range.min);

            const built = try buildSvgPrimitivesAlloc(arena, mesh, mvp, proj_w, proj_h, .{
                .representation = fr.vk.slotRepresentation(i),
                .scalar_range = eff_range,
                .color_by_scalar = color_by_scalar,
                .default_color = colorFromRgb(base_rgb),
                .line_width = display.line_width_px,
                .point_radius = display.point_size_px * 0.5,
            }, remaining);
            const prims = built orelse {
                over_budget = true;
                break;
            };
            const alpha_u8: u8 = @intFromFloat(@round(layer_manager.clampOpacity(app.opacity) * 255.0));
            if (dx != 0.0 or dy != 0.0 or alpha_u8 != 255) {
                applySvgPrimitivePaneAndOpacity(prims, dx, dy, alpha_u8);
            }
            try all.appendSlice(arena, prims);
            if (remaining) |r| remaining = r -| prims.len;
        }
        if (!over_budget) primitives = all.items;
    }

    return .{
        .primitives = primitives,
        .over_budget = over_budget,
        .hud = try svgInfoHudAlloc(
            arena,
            cfg,
            display.bg_color_rgb,
            if (hc) |c| c.label else "",
            st.step_idx,
            total_steps,
            if (hc) |c| c.step_time else 0.0,
        ),
        .scalar_range = range,
    };
}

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

test "ExportConfig validation rejects out-of-range dimensions, fps, frame_count, and empty dataset" {
    try std.testing.expectError(error.InvalidExportConfig, validateConfig(.{ .width = 32 }, "out.png", 1));
    try std.testing.expectError(error.InvalidExportConfig, validateConfig(.{ .width = 8000 }, "out.png", 1));
    try std.testing.expectError(error.InvalidExportConfig, validateConfig(.{ .height = 16 }, "out.png", 1));
    try std.testing.expectError(error.InvalidExportConfig, validateConfig(.{ .height = 5000 }, "out.png", 1));
    try std.testing.expectError(error.InvalidExportConfig, validateConfig(.{ .fps = 0 }, "out.png", 1));
    try std.testing.expectError(error.InvalidExportConfig, validateConfig(.{ .fps = 121 }, "out.png", 1));
    try std.testing.expectError(error.InvalidExportConfig, validateConfig(.{ .frame_count = 0 }, "out.png", 1));
    try std.testing.expectError(error.InvalidExportConfig, validateConfig(.{ .frame_count = 10_001 }, "out.png", 1));
    try std.testing.expectError(error.InvalidExportConfig, validateConfig(.{ .slice_pos = -0.1 }, "out.png", 1));
    try std.testing.expectError(error.EmptyDataset, validateConfig(.{}, "out.png", 0));
    try std.testing.expectError(error.InvalidOutputPath, validateConfig(.{}, "", 1));
    try validateConfig(.{}, "out.png", 1);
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
    try std.testing.expectEqual(ExportFormat.png, try inferFormat("out.dat", false));
    try std.testing.expectError(error.FormatModeMismatch, inferFormat("out.gif", false));
    try std.testing.expectError(error.FormatModeMismatch, inferFormat("out.mp4", false));

    try std.testing.expectEqual(ExportFormat.animated_svg, try inferFormat("anim.svg", true));
    try std.testing.expectEqual(ExportFormat.apng, try inferFormat("anim.apng", true));
    try std.testing.expectEqual(ExportFormat.gif, try inferFormat("anim.gif", true));
    try std.testing.expectEqual(ExportFormat.mp4, try inferFormat("anim.mp4", true));
    try std.testing.expectEqual(ExportFormat.webm, try inferFormat("anim.webm", true));
    try std.testing.expectEqual(ExportFormat.mkv, try inferFormat("anim.MKV", true));
    // Pre-003 behavior: other animations become a PNG sequence.
    try std.testing.expectEqual(ExportFormat.png_sequence, try inferFormat("anim.png", true));
    try std.testing.expectEqual(ExportFormat.png_sequence, try inferFormat("out_dir/", true));

    try std.testing.expectEqual(ExportFormat.animated_svg, try resolveFormat(.{ .format = .svg, .mode = .turntable }, "x"));
    try std.testing.expectEqual(ExportFormat.gif, try resolveFormat(.{ .format = .gif, .mode = .timeseries }, "x.bin"));
    try std.testing.expectError(error.FormatModeMismatch, resolveFormat(.{ .format = .jpg, .mode = .turntable }, "x.jpg"));
    try std.testing.expectError(error.FormatModeMismatch, resolveFormat(.{ .format = .webm, .mode = .snapshot }, "x.webm"));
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
    const av1 = chooseFfmpeg(&auto, .av1, {}, Fake.probe);
    try std.testing.expectEqual(ffmpeg_locator.FfmpegSource.bundled, av1.encoded.ffmpeg.source);
    try std.testing.expectEqual(VideoEncoder.libsvtav1, av1.encoded.encoder);
    // H.264: not bundled, so PATH is used (C5 / US3).
    const h264 = chooseFfmpeg(&auto, .h264, {}, Fake.probe);
    try std.testing.expectEqualStrings("/usr/bin/ffmpeg", h264.encoded.ffmpeg.path);
    try std.testing.expectEqual(VideoEncoder.libx264, h264.encoded.encoder);
    // H.265: nobody has it -> encoder_unavailable, reporting the last that answered.
    const h265 = chooseFfmpeg(&auto, .h265, {}, Fake.probe);
    try std.testing.expectEqual(FallbackReason.encoder_unavailable, h265.fallback.reason);
    try std.testing.expectEqualStrings("/usr/bin/ffmpeg", h265.fallback.ffmpeg.?.path);
    // Bundled missing (not started): PATH is still tried.
    const no_bundle = [_]ffmpeg_locator.Candidate{
        .{ .path = "/nowhere/ffmpeg", .source = .bundled },
        .{ .path = "/usr/bin/ffmpeg", .source = .path },
    };
    try std.testing.expectEqual(ffmpeg_locator.FfmpegSource.path, chooseFfmpeg(&no_bundle, .av1, {}, Fake.probe).encoded.ffmpeg.source);
    // Explicit without the encoder: no other place is tried.
    const explicit = [_]ffmpeg_locator.Candidate{.{ .path = "/opt/vp9only/ffmpeg", .source = .option }};
    const ex = chooseFfmpeg(&explicit, .av1, {}, Fake.probe);
    try std.testing.expectEqual(FallbackReason.encoder_unavailable, ex.fallback.reason);
    try std.testing.expectEqual(ffmpeg_locator.FfmpegSource.option, ex.fallback.ffmpeg.?.source);
    // Explicit that does not start: ffmpeg_not_found, naming it.
    const gone = [_]ffmpeg_locator.Candidate{.{ .path = "/nowhere/ffmpeg", .source = .env }};
    const g = chooseFfmpeg(&gone, .vp9, {}, Fake.probe);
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
    try std.testing.expect(probeFfmpeg(io, gpa, "p3-no-such-ffmpeg-binary-for-test") == null);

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
    const free = try nonClobberPathAlloc(gpa, "out/p3_export.png", Taken{ .names = &.{} }, Taken.taken);
    defer gpa.free(free);
    try std.testing.expectEqualStrings("out/p3_export.png", free);

    const one = try nonClobberPathAlloc(gpa, "out/p3_export.png", Taken{ .names = &.{"out/p3_export.png"} }, Taken.taken);
    defer gpa.free(one);
    try std.testing.expectEqualStrings("out/p3_export_001.png", one);

    const two = try nonClobberPathAlloc(gpa, "out/p3_export.png", Taken{
        .names = &.{ "out/p3_export.png", "out/p3_export_001.png" },
    }, Taken.taken);
    defer gpa.free(two);
    try std.testing.expectEqualStrings("out/p3_export_002.png", two);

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
    try std.testing.expectError(error.PathAlreadyExists, nonClobberPathAlloc(gpa, "p3_export.png", {}, All.taken));
}

test "resolveNonClobberPathAlloc skips existing files and PNG-sequence folders" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var dir_buf: [4096]u8 = undefined;
    const dir_len = try tmp.dir.realPath(io, &dir_buf);
    const root = dir_buf[0..dir_len];

    const desired = try std.fs.path.join(gpa, &.{ root, "p3_export.png" });
    defer gpa.free(desired);
    const fresh = try resolveNonClobberPathAlloc(io, gpa, desired);
    defer gpa.free(fresh);
    try std.testing.expectEqualStrings(desired, fresh);

    try tmp.dir.writeFile(io, .{ .sub_path = "p3_export.png", .data = "old" });
    const next = try resolveNonClobberPathAlloc(io, gpa, desired);
    defer gpa.free(next);
    const want_next = try std.fs.path.join(gpa, &.{ root, "p3_export_001.png" });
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
    const xdg_expected = try std.fs.path.join(gpa, &.{ "/xdg", "p3", last_export_dir_file_name });
    defer gpa.free(xdg_expected);
    try std.testing.expectEqualStrings(xdg_expected, xdg);

    // A relative XDG_CONFIG_HOME is ignored (XDG Base Directory spec).
    const home = (try lastExportDirStatePathAlloc(gpa, .linux, .{ .xdg_config_home = "rel", .home = "/home/u" })).?;
    defer gpa.free(home);
    const home_expected = try std.fs.path.join(gpa, &.{ "/home/u", ".config", "p3", last_export_dir_file_name });
    defer gpa.free(home_expected);
    try std.testing.expectEqualStrings(home_expected, home);

    const mac = (try lastExportDirStatePathAlloc(gpa, .macos, .{ .home = "/Users/u" })).?;
    defer gpa.free(mac);
    const mac_expected = try std.fs.path.join(gpa, &.{ "/Users/u", "Library", "Application Support", "p3", last_export_dir_file_name });
    defer gpa.free(mac_expected);
    try std.testing.expectEqualStrings(mac_expected, mac);

    const win = (try lastExportDirStatePathAlloc(gpa, .windows, .{ .appdata = "C:\\Users\\u\\AppData\\Roaming" })).?;
    defer gpa.free(win);
    const win_expected = try std.fs.path.join(gpa, &.{ "C:\\Users\\u\\AppData\\Roaming", "p3", last_export_dir_file_name });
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

    const state_path = try std.fs.path.join(gpa, &.{ root, "config", "p3", last_export_dir_file_name });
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
                    const hud = try svgInfoHudAlloc(arena, cfg, bg, "dataset-label", 2, 5, 0.25);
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
                        try std.testing.expectEqual(want_cb, std.mem.indexOf(u8, svg, "class=\"p3-colorbar\"") != null);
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

    const tmp_dir = "/tmp/p3-video-exporter-scalar-test";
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

test "exportMedia renders headless PNG snapshot, PPM snapshot, and PNG-sequence turntable on llvmpipe" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const tmp_dir = "/tmp/p3-video-exporter-test";
    std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};
    try std.Io.Dir.cwd().createDirPath(io, tmp_dir);

    const vtk_path = tmp_dir ++ "/cube.vtk";
    const vtk_content =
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

    // 1. PNG snapshot
    const png_out = tmp_dir ++ "/snap.png";
    var res_png = try exportMedia(io, gpa, &seq, &vk, &overlay, png_out, .{
        .width = 96,
        .height = 72,
        .mode = .snapshot,
        .show_hud = false,
    }, null);
    defer res_png.deinit(gpa);
    try std.testing.expectEqual(ActualFormat.png, res_png.actual_format);
    try std.testing.expectEqual(@as(u32, 1), res_png.frames_written);

    const png_bytes = try std.Io.Dir.cwd().readFileAlloc(io, png_out, gpa, .limited(1024 * 1024));
    defer gpa.free(png_bytes);
    try std.testing.expect(png_bytes.len > 16);
    try std.testing.expectEqualSlices(u8, &.{ 0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n' }, png_bytes[0..8]);

    // 2. PPM snapshot
    const ppm_out = tmp_dir ++ "/snap.ppm";
    var res_ppm = try exportMedia(io, gpa, &seq, &vk, &overlay, ppm_out, .{
        .width = 96,
        .height = 72,
        .mode = .snapshot,
        .show_hud = true,
    }, null);
    defer res_ppm.deinit(gpa);
    try std.testing.expectEqual(ActualFormat.ppm, res_ppm.actual_format);

    // 3. Slice sweep PNG sequence
    const seq_out = tmp_dir ++ "/sweep_out";
    var res_seq = try exportMedia(io, gpa, &seq, &vk, &overlay, seq_out, .{
        .width = 96,
        .height = 72,
        .fps = 10,
        .frame_count = 3,
        .mode = .slice_sweep,
        .show_hud = true,
    }, null);
    defer res_seq.deinit(gpa);
    try std.testing.expectEqual(ActualFormat.png_sequence, res_seq.actual_format);
    try std.testing.expectEqual(@as(u32, 3), res_seq.frames_written);

    const f0 = try std.Io.Dir.cwd().readFileAlloc(io, tmp_dir ++ "/sweep_out_frames/frame_0000.png", gpa, .limited(1024 * 1024));
    defer gpa.free(f0);
    try std.testing.expectEqualSlices(u8, &.{ 0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n' }, f0[0..8]);
    try std.testing.expectEqual(@as(u32, 0), vk.validationErrorCount());
}

test "exportMedia writes JPG, SVG, APNG, GIF, Animated SVG, and WebM-or-fallback on llvmpipe" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const tmp_dir = "/tmp/p3-video-exporter-formats-test";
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
    fail_cfg.ffmpeg_candidates = &.{.{ .path = "p3-no-such-ffmpeg-binary-for-test", .source = .option }};
    try std.testing.expectError(error.FfmpegNotFound, exportMedia(io, gpa, &seq, &vk, &overlay, tmp_dir ++ "/never.mkv", fail_cfg, null));

    // A fallback names the ffmpeg it tried (`EXP-015`).
    var missing_cfg = anim;
    missing_cfg.ffmpeg_candidates = &.{.{ .path = "p3-no-such-ffmpeg-binary-for-test", .source = .env }};
    var res_missing = try exportMedia(io, gpa, &seq, &vk, &overlay, tmp_dir ++ "/missing.mkv", missing_cfg, null);
    defer res_missing.deinit(gpa);
    try std.testing.expectEqual(FallbackReason.ffmpeg_not_found, res_missing.fallback_reason);
    try std.testing.expectEqualStrings("p3-no-such-ffmpeg-binary-for-test", res_missing.ffmpeg.?.path);
    try std.testing.expectEqual(ffmpeg_locator.FfmpegSource.env, res_missing.ffmpeg.?.source);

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

    const tmp_dir = "/tmp/p3-video-exporter-layers-test";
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
