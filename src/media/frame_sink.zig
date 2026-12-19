//! Frame writing and the writer thread (moved from `src/media/video_exporter.zig`
//! in refactor step G7).

const std = @import("std");
const builtin = @import("builtin");
const ffmpeg_locator = @import("export").ffmpeg_locator;
const vk_context = @import("render").vk_context;
const png_writer = @import("export").png_writer;
const jpeg_writer = @import("export").jpeg_writer;
const apng_writer = @import("export").apng_writer;
const gif_writer = @import("export").gif_writer;
const svg_writer = @import("export").svg_writer;
const export_config = @import("export_config");
const ffmpeg_job = @import("ffmpeg_job.zig");
const frame_render = @import("frame_render.zig");

const EncoderPreset = export_config.EncoderPreset;
const ExportConfig = export_config.ExportConfig;
const ExportFormat = export_config.ExportFormat;
const FallbackReason = export_config.FallbackReason;
const FrameRenderer = frame_render.FrameRenderer;
const ProbeCtx = ffmpeg_job.ProbeCtx;
const SvgOverLimit = export_config.SvgOverLimit;
const VideoCodec = export_config.VideoCodec;
const VideoEncoder = export_config.VideoEncoder;
const VideoOutcome = ffmpeg_job.VideoOutcome;
const WriteFailure = export_config.WriteFailure;
const buildFfmpegArgv = ffmpeg_job.buildFfmpegArgv;
const chooseFfmpeg = ffmpeg_job.chooseFfmpeg;
const fileSize = frame_render.fileSize;
const probeWithCtx = ffmpeg_job.probeWithCtx;
const progress_poll_interval_ns = export_config.progress_poll_interval_ns;
const recordedWriteError = export_config.recordedWriteError;
const resolveSequenceDirAlloc = export_config.resolveSequenceDirAlloc;
const sequenceFramePath = export_config.sequenceFramePath;

pub const WriteOutcome = struct {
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
    svg_over_limit: ?SvgOverLimit = null,
};

/// Settings the writing side needs, copied out of `ExportConfig` so a
/// `FrameSink` never holds the renderer, the overlay, the sequence, or the layers
/// (`contracts/export-progress.md` 1.2).
pub const SinkSettings = struct {
    io: std.Io,
    gpa: std.mem.Allocator,
    width: u32,
    height: u32,
    fps: u32,
    total_frames: u32,
    png_compression: png_writer.PngCompressionLevel,
    jpeg_quality: u8,
    loop_count: u16,
    crf: u8,
    encoder_preset: EncoderPreset,
    /// Borrowed from `ExportConfig.ffmpeg_candidates`.
    ffmpeg_candidates: []const ffmpeg_locator.Candidate,
    /// `ExportConfig.failure`: the sink records its failed writes there, also on
    /// the writer thread (the caller reads it only after `exportMedia` returned).
    failure: ?*WriteFailure,

    pub fn init(io: std.Io, gpa: std.mem.Allocator, cfg: ExportConfig, total_frames: u32) SinkSettings {
        return .{
            .io = io,
            .gpa = gpa,
            .width = cfg.width,
            .height = cfg.height,
            .fps = cfg.fps,
            .total_frames = total_frames,
            .png_compression = cfg.png_compression,
            .jpeg_quality = cfg.jpeg_quality,
            .loop_count = cfg.loop_count,
            .crf = cfg.crf,
            .encoder_preset = cfg.encoder_preset,
            .ffmpeg_candidates = cfg.ffmpeg_candidates,
            .failure = cfg.failure,
        };
    }
};

/// Bytes of the file buffer between a streaming APNG or Animated SVG writer
/// and its file (FR-006, FR-007). `GifState.write_buf` writes the same value directly.
pub const stream_write_buf_len: usize = 16 * 1024;

/// What a `FrameSink` writes and where.
const SinkTarget = union(enum) {
    /// PNG, JPG, or PPM of frame 0.
    still: struct { format: ExportFormat, path: []const u8 },
    apng: []const u8,
    gif: []const u8,
    /// Folder that receives `frame_NNNN.png`.
    png_sequence: []const u8,
    video: struct { container: ExportFormat, codec: VideoCodec, path: []const u8 },
};

/// Result of `FrameSink.finish`.
const SinkOutcome = union(enum) {
    /// Bytes written (all frames for a PNG sequence).
    bytes: u64,
    video: VideoOutcome,
};

/// Writing side of one raster export: `open`, then `writeFrame` for each frame
/// while `accepting`, then `finish`; `abort` instead of `finish` when a frame
/// fails to render; `deinit` after every successful `open`. SVG and Animated
/// SVG do not use it.
///
/// Holds only `SinkSettings` and its own files, encoders, and ffmpeg process.
/// Initialized in place: the GIF writer points into the sink itself, so a sink
/// must not be copied after `open`.
pub const FrameSink = struct {
    settings: SinkSettings,
    state: union(enum) {
        still: struct { format: ExportFormat, path: []const u8 },
        apng: ApngState,
        gif: GifState,
        png_sequence: struct { dir: []const u8, bytes: u64 = 0 },
        video: VideoState,
    },

    const GifState = struct {
        path: []const u8,
        file: std.Io.File,
        /// `file` is still open; `finish` closes it before measuring the size.
        file_open: bool = true,
        write_buf: [16 * 1024]u8 = undefined,
        file_writer: std.Io.File.Writer,
        enc: gif_writer.GifEncoder,
        enc_live: bool = false,
    };

    /// Same shape as `GifState`: every chunk goes through the 16KB buffer to the file.
    const ApngState = struct {
        path: []const u8,
        file: std.Io.File,
        /// `file` is still open; `finish` closes it before measuring the size.
        file_open: bool = true,
        write_buf: [stream_write_buf_len]u8 = undefined,
        file_writer: std.Io.File.Writer,
        enc: apng_writer.ApngEncoder,
        enc_live: bool = false,
    };

    const VideoState = struct {
        arena: std.heap.ArenaAllocator,
        encoder: VideoEncoder = undefined,
        ffmpeg: ffmpeg_locator.Candidate = undefined,
        child: ?std.process.Child = null,
        /// Set when ffmpeg cannot be used; no frame is rendered then.
        early: ?VideoOutcome = null,
        pipe_ok: bool = true,
    };

    /// Opens the output. Runs before the first frame is rendered: the ffmpeg
    /// probe and start, the APNG encoder, the GIF file, and the PNG-sequence
    /// folder. On error, closes what it opened.
    pub fn open(self: *FrameSink, settings: SinkSettings, target: SinkTarget) !void {
        self.settings = settings;
        const io = settings.io;
        const gpa = settings.gpa;
        switch (target) {
            .still => |t| self.state = .{ .still = .{ .format = t.format, .path = t.path } },
            .apng => |path| {
                const file = std.Io.Dir.cwd().createFile(io, path, .{ .truncate = true }) catch |err|
                    return recordedWriteError(settings.failure, path, err);
                self.state = .{ .apng = .{
                    .path = path,
                    .file = file,
                    .file_writer = undefined,
                    .enc = undefined,
                } };
                const a = &self.state.apng;
                errdefer a.file.close(io);
                a.file_writer = a.file.writer(io, &a.write_buf);
                a.enc = apng_writer.ApngEncoder.initToWriter(
                    gpa,
                    &a.file_writer.interface,
                    settings.width,
                    settings.height,
                    settings.total_frames,
                    apng_writer.ApngOptions.fromFps(settings.fps, settings.loop_count, settings.png_compression),
                ) catch |err| return apngWriteError(settings.failure, a, err);
                a.enc_live = true;
            },
            .gif => |path| {
                const file = std.Io.Dir.cwd().createFile(io, path, .{ .truncate = true }) catch |err|
                    return recordedWriteError(settings.failure, path, err);
                self.state = .{ .gif = .{
                    .path = path,
                    .file = file,
                    .file_writer = undefined,
                    .enc = undefined,
                } };
                const g = &self.state.gif;
                errdefer g.file.close(io);
                g.file_writer = g.file.writer(io, &g.write_buf);
                g.enc = gif_writer.GifEncoder.init(gpa, &g.file_writer.interface, settings.width, settings.height, .{
                    .loop_count = settings.loop_count,
                    .delay_cs = gif_writer.delayCsFromFps(settings.fps),
                }) catch |err| return recordedWriteError(settings.failure, path, gifWriteError(g, err));
                g.enc_live = true;
            },
            .png_sequence => |dir| {
                self.state = .{ .png_sequence = .{ .dir = dir } };
                std.Io.Dir.cwd().createDirPath(io, dir) catch |err| return recordedWriteError(settings.failure, dir, err);
            },
            .video => |t| {
                self.state = .{ .video = .{ .arena = std.heap.ArenaAllocator.init(gpa) } };
                errdefer self.state.video.arena.deinit();
                try self.openVideo(&self.state.video, t.container, t.codec, t.path);
            },
        }
    }

    fn openVideo(self: *FrameSink, v: *VideoState, container: ExportFormat, codec: VideoCodec, path: []const u8) !void {
        const s = self.settings;
        const chosen = switch (chooseFfmpeg(s.ffmpeg_candidates, codec, builtin.os.tag == .windows, ProbeCtx{ .io = s.io, .gpa = s.gpa }, probeWithCtx)) {
            .encoded => |e| e,
            .fallback => |fb| {
                v.early = .{ .fallback = fb };
                return;
            },
        };
        v.encoder = chosen.encoder;
        v.ffmpeg = chosen.ffmpeg;
        const argv = try buildFfmpegArgv(v.arena.allocator(), .{
            .ffmpeg_path = v.ffmpeg.path,
            .width = s.width,
            .height = s.height,
            .fps = s.fps,
            .container = container,
            .encoder = v.encoder,
            .crf = s.crf,
            .preset = s.encoder_preset,
            .output_path = path,
        });
        v.child = std.process.spawn(s.io, .{
            .argv = argv,
            .stdin = .pipe,
            .stdout = .ignore,
            .stderr = .ignore,
            // zvr.exe is a GUI-subsystem program on Windows; without this flag
            // the console-subsystem ffmpeg gets a new console window for the
            // length of the encode (012 FR-027). Ignored on other OSes.
            .create_no_window = true,
        }) catch {
            v.early = .{ .fallback = .{ .reason = .ffmpeg_not_found, .ffmpeg = v.ffmpeg } };
            return;
        };
    }

    /// Whether the next frame should be rendered and written. `false` once
    /// ffmpeg turned out unusable or closed its input; the remaining frames
    /// are not rendered and `finish` reports the fallback.
    fn accepting(self: *const FrameSink) bool {
        return switch (self.state) {
            .video => |v| v.early == null and v.pipe_ok,
            else => true,
        };
    }

    /// Writes frame `frame_idx` (`settings.width` x `settings.height` RGBA).
    /// Borrows `rgba` only for the call.
    pub fn writeFrame(self: *FrameSink, frame_idx: u32, rgba: []const u8) !void {
        const s = self.settings;
        switch (self.state) {
            .still => |*st| {
                const written = switch (st.format) {
                    .ppm => vk_context.VkContext.writePpm(s.io, st.path, rgba, s.width, s.height),
                    .jpg => jpeg_writer.writeJpegFile(s.io, s.gpa, st.path, rgba, s.width, s.height, s.jpeg_quality),
                    else => png_writer.writePngFileLevel(s.io, s.gpa, st.path, rgba, s.width, s.height, s.png_compression),
                };
                written catch |err| return recordedWriteError(s.failure, st.path, err);
            },
            .apng => |*a| a.enc.addFrame(rgba) catch |err| return apngWriteError(s.failure, a, err),
            .gif => |*g| g.enc.addFrame(rgba) catch |err| return recordedWriteError(s.failure, g.path, gifWriteError(g, err)),
            .png_sequence => |*ps| {
                var name_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
                const frame_path = try sequenceFramePath(&name_buf, ps.dir, s.total_frames, frame_idx);
                png_writer.writePngFileLevel(s.io, s.gpa, frame_path, rgba, s.width, s.height, s.png_compression) catch |err|
                    return recordedWriteError(s.failure, frame_path, err);
                ps.bytes += fileSize(s.io, frame_path);
            },
            .video => |*v| {
                if (v.child.?.stdin) |stdin_file| {
                    stdin_file.writeStreamingAll(s.io, rgba) catch {
                        v.pipe_ok = false;
                    };
                } else {
                    v.pipe_ok = false;
                }
            },
        }
    }

    /// Completes the file after the last accepted frame. A video whose ffmpeg
    /// failed reports `.fallback` instead of an error.
    pub fn finish(self: *FrameSink) !SinkOutcome {
        const s = self.settings;
        switch (self.state) {
            .still => |*st| return .{ .bytes = fileSize(s.io, st.path) },
            .apng => |*a| {
                a.enc.finish() catch |err| return apngWriteError(s.failure, a, err);
                a.enc.deinit();
                a.enc_live = false;
                return .{ .bytes = try flushCloseAndSize(s.io, s.failure, a.path, a.file, &a.file_writer, &a.file_open) };
            },
            .gif => |*g| {
                g.enc.finish() catch |err| return recordedWriteError(s.failure, g.path, gifWriteError(g, err));
                g.enc.deinit();
                g.enc_live = false;
                // `error.WriteFailed` stands for the file writer's own error, as in `gifWriteError`.
                g.file_writer.flush() catch
                    return recordedWriteError(s.failure, g.path, g.file_writer.err orelse error.WriteFailed);
                g.file.close(s.io);
                g.file_open = false;
                return .{ .bytes = fileSize(s.io, g.path) };
            },
            .png_sequence => |*ps| return .{ .bytes = ps.bytes },
            .video => |*v| return .{ .video = finishVideo(s.io, v) },
        }
    }

    fn finishVideo(io: std.Io, v: *VideoState) VideoOutcome {
        if (v.early) |outcome| return outcome;
        const child = &v.child.?;
        if (child.stdin) |stdin_file| {
            stdin_file.close(io);
            child.stdin = null;
        }
        const failed: VideoOutcome = .{ .fallback = .{ .reason = .ffmpeg_failed, .ffmpeg = v.ffmpeg } };
        if (!v.pipe_ok) {
            child.kill(io);
            v.child = null;
            return failed;
        }
        const term = child.wait(io);
        v.child = null;
        const t = term catch return failed;
        if (!t.success()) return failed;
        return .{ .encoded = .{ .encoder = v.encoder, .ffmpeg = v.ffmpeg } };
    }

    /// A frame failed to render: stops ffmpeg. Files already written stay as
    /// they are.
    fn abort(self: *FrameSink) void {
        switch (self.state) {
            .video => |*v| if (v.child) |*child| {
                child.kill(self.settings.io);
                v.child = null;
            },
            else => {},
        }
    }

    pub fn deinit(self: *FrameSink) void {
        switch (self.state) {
            .still, .png_sequence => {},
            .apng => |*a| {
                if (a.enc_live) a.enc.deinit();
                if (a.file_open) a.file.close(self.settings.io);
            },
            .gif => |*g| {
                if (g.enc_live) g.enc.deinit();
                if (g.file_open) g.file.close(self.settings.io);
            },
            .video => |*v| v.arena.deinit(),
        }
    }

    /// An APNG `error.WriteFailed` stands for the file writer's own error, which
    /// is recorded (FR-009). Other errors (`SequenceNumberOverflow`,
    /// `CompressionFailed`, `OutOfMemory`, ...) are not write failures and are
    /// returned unrecorded.
    fn apngWriteError(
        failure: ?*WriteFailure,
        a: *const ApngState,
        err: apng_writer.Error,
    ) (apng_writer.Error || std.Io.File.Writer.Error) {
        return fileWriteError(failure, a.path, &a.file_writer, err);
    }

    /// A GIF `error.WriteFailed` stands for the file writer's own error.
    fn gifWriteError(g: *const GifState, err: gif_writer.GifError) (gif_writer.GifError || std.Io.File.Writer.Error) {
        return switch (err) {
            error.WriteFailed => g.file_writer.err orelse error.WriteFailed,
            else => err,
        };
    }
};

/// Renders every frame and writes it through a sink opened on `target`, all on
/// this thread (`ExportConfig.progress == null`, FR-005; also the fallback when
/// no writer thread can be started, reporting after each frame).
fn writeFramesSync(fr: *const FrameRenderer, target: SinkTarget) !SinkOutcome {
    var sink: FrameSink = undefined;
    try sink.open(SinkSettings.init(fr.io, fr.gpa, fr.cfg, fr.total_frames), target);
    defer sink.deinit();
    fr.reportStart();
    for (0..fr.total_frames) |fi| {
        if (!sink.accepting()) break;
        const frame_idx: u32 = @intCast(fi);
        const rgba = fr.render(frame_idx) catch |err| {
            sink.abort();
            return err;
        };
        defer fr.gpa.free(rgba);
        try sink.writeFrame(frame_idx, rgba);
        fr.reportHanded(frame_idx + 1);
    }
    return sink.finish();
}

/// Writes all frames into `resolveSequenceDirAlloc(output_path)` and makes
/// that directory the result path.
pub fn writeSequenceInto(fr: *const FrameRenderer, output_path: []const u8, out: *WriteOutcome) !void {
    const seq_dir = try resolveSequenceDirAlloc(fr.gpa, output_path);
    fr.gpa.free(out.path);
    out.path = seq_dir;
    out.format = .png_sequence;
    out.bytes = (try writeFrames(fr, .{ .png_sequence = seq_dir })).bytes;
}

/// Errors any writing path can return (`writeFramesSync`).
const WriteFramesError = @typeInfo(@typeInfo(@TypeOf(writeFramesSync)).@"fn".return_type.?).error_union.error_set;

/// Hand-off between the thread that renders and the writer thread
/// (`data-model.md` 1.3): a queue of length 1 under `mutex`.
const WriterQueue = struct {
    settings: SinkSettings,
    target: SinkTarget,
    mutex: std.Io.Mutex = .init,
    cond: std.Io.Condition = .init,
    /// A rendered RGBA frame. Owned by the queue until the writer takes it;
    /// whatever is left when the writer has exited is freed by the main thread.
    slot: ?[]u8 = null,
    /// Every frame was handed over.
    no_more: bool = false,
    /// A frame failed to render: the writer stops ffmpeg and exits without
    /// writing the queued frame (`export_progress.qnt` `helperStop`).
    stop: bool = false,
    /// Set by the writer as its last step (also when it stops taking frames
    /// early); the main thread stops handing frames and joins after it.
    exited: bool = false,
    /// The writer's result; `null` when it was stopped.
    outcome: ?(WriteFramesError!SinkOutcome) = null,
};

/// Writer thread: opens the sink, writes the queued frames in order, and
/// finishes the file. Touches only the queue and its own `FrameSink`.
fn writerMain(q: *WriterQueue) void {
    const io = q.settings.io;
    const result = writerRun(q);
    q.mutex.lockUncancelable(io);
    q.outcome = result;
    q.exited = true;
    q.cond.broadcast(io);
    q.mutex.unlock(io);
}

fn writerRun(q: *WriterQueue) ?(WriteFramesError!SinkOutcome) {
    const io = q.settings.io;
    var sink: FrameSink = undefined;
    sink.open(q.settings, q.target) catch |err| return err;
    defer sink.deinit();
    var frame_idx: u32 = 0;
    while (true) {
        // ffmpeg unusable or its input closed: finish now, like `writeFramesSync`.
        if (!sink.accepting()) return sink.finish();
        q.mutex.lockUncancelable(io);
        while (q.slot == null and !q.no_more and !q.stop) q.cond.waitUncancelable(io, &q.mutex);
        if (q.stop) {
            q.mutex.unlock(io);
            sink.abort();
            return null;
        }
        const taken = q.slot;
        q.slot = null;
        q.cond.broadcast(io);
        q.mutex.unlock(io);

        const rgba = taken orelse return sink.finish();
        defer q.settings.gpa.free(rgba);
        sink.writeFrame(frame_idx, rgba) catch |err| return err;
        frame_idx += 1;
    }
}

fn slotFreeOrExited(q: *const WriterQueue) bool {
    return q.slot == null or q.exited;
}

fn writerExited(q: *const WriterQueue) bool {
    return q.exited;
}

/// Waits until `ready(q)` holds, repeating the last progress report after
/// every `progress_poll_interval_ns` of waiting (`contracts/export-progress.md`
/// 1.2). The hook runs with `q.mutex` released.
fn waitForWriter(fr: *const FrameRenderer, q: *WriterQueue, comptime ready: fn (*const WriterQueue) bool) void {
    const io = fr.io;
    const interval: std.Io.Timeout = .{ .duration = .{
        .raw = .fromNanoseconds(progress_poll_interval_ns),
        .clock = .awake,
    } };
    q.mutex.lockUncancelable(io);
    while (!ready(q)) {
        q.cond.waitTimeout(io, &q.mutex, interval) catch {
            // Timed out (or canceled): report again, then keep waiting.
            q.mutex.unlock(io);
            fr.reportAgain();
            q.mutex.lockUncancelable(io);
        };
    }
    q.mutex.unlock(io);
}

/// The GUI path (`ExportConfig.progress` set): this thread renders and hands
/// each frame to a writer thread, and keeps calling the hook while it waits
/// (`contracts/export-progress.md` 1.2). The writer thread never sees `vk`,
/// `overlay`, `seq`, or `cfg.layers`. Falls back to `writeFramesSync` when no
/// thread can be started.
fn writeFramesThreaded(fr: *const FrameRenderer, target: SinkTarget) WriteFramesError!SinkOutcome {
    const io = fr.io;
    var q: WriterQueue = .{
        .settings = SinkSettings.init(io, fr.gpa, fr.cfg, fr.total_frames),
        .target = target,
    };
    const thread = std.Thread.spawn(.{}, writerMain, .{&q}) catch |err| {
        std.log.warn("export: no writer thread ({s}); writing frames on this thread", .{@errorName(err)});
        return writeFramesSync(fr, target);
    };

    fr.reportStart();
    var render_err: ?WriteFramesError = null;
    var handed: u32 = 0;
    hand_over: while (handed < fr.total_frames) {
        // Queue of length 1: wait until the writer took the previous frame, so
        // at most two frames are alive and nothing is queued when a render fails.
        waitForWriter(fr, &q, slotFreeOrExited);
        q.mutex.lockUncancelable(io);
        const exited = q.exited;
        q.mutex.unlock(io);
        if (exited) break :hand_over;
        const rgba = fr.render(handed) catch |err| {
            render_err = err;
            break;
        };
        q.mutex.lockUncancelable(io);
        q.slot = rgba;
        q.cond.broadcast(io);
        q.mutex.unlock(io);
        handed += 1;
        fr.reportHanded(handed);
    }

    q.mutex.lockUncancelable(io);
    if (render_err != null) q.stop = true else q.no_more = true;
    q.cond.broadcast(io);
    q.mutex.unlock(io);
    // Finishing or aborting: keep reporting until the writer says it is done.
    waitForWriter(fr, &q, writerExited);
    thread.join();
    if (q.slot) |left| fr.gpa.free(left);

    // A write error of an earlier frame wins, as in the synchronous order.
    if (q.outcome) |o| {
        _ = o catch |err| return err;
    }
    if (render_err) |err| return err;
    return q.outcome.?;
}

/// Writes all frames through a sink on `target`: on a writer thread when
/// `ExportConfig.progress` is set, else synchronously (FR-005).
pub fn writeFrames(fr: *const FrameRenderer, target: SinkTarget) WriteFramesError!SinkOutcome {
    if (fr.cfg.progress != null) return writeFramesThreaded(fr, target);
    return writeFramesSync(fr, target);
}

/// For an encoder writing through `file_writer` (APNG, Animated SVG):
/// `error.WriteFailed` stands for the file writer's own error, which is
/// recorded (FR-009). Other errors are returned unrecorded.
pub fn fileWriteError(
    failure: ?*WriteFailure,
    path: []const u8,
    file_writer: *const std.Io.File.Writer,
    err: anytype,
) (@TypeOf(err) || std.Io.File.Writer.Error) {
    const E = @TypeOf(err) || std.Io.File.Writer.Error;
    return switch (err) {
        error.WriteFailed => recordedWriteError(failure, path, @as(E, file_writer.err orelse error.WriteFailed)),
        else => err,
    };
}

/// Writes out the buffer of a streamed file, closes it, and reads its size.
/// A failed write is recorded as the file writer's own error (FR-009); then the
/// file stays open for the caller's cleanup.
pub fn flushCloseAndSize(
    io: std.Io,
    failure: ?*WriteFailure,
    path: []const u8,
    file: std.Io.File,
    file_writer: *std.Io.File.Writer,
    file_open: *bool,
) !u64 {
    file_writer.flush() catch
        return recordedWriteError(failure, path, file_writer.err orelse error.WriteFailed);
    file.close(io);
    file_open.* = false;
    return fileSize(io, path);
}
