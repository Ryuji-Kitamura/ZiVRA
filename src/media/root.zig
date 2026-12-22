//! Module `media` (refactor step 7): Running an export: rendering frames into the encoders and ffmpeg.

pub const ffmpeg_job = @import("ffmpeg_job.zig");
pub const video_exporter = @import("video_exporter.zig");
pub const svg_frames = @import("svg_frames.zig");
pub const frame_sink = @import("frame_sink.zig");
pub const frame_render = @import("frame_render.zig");
pub const staged_output = @import("staged_output.zig");

comptime {
    _ = ffmpeg_job;
    _ = video_exporter;
    _ = svg_frames;
    _ = frame_sink;
    _ = frame_render;
    _ = staged_output;
}
