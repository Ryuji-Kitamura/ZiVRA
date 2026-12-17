//! UI scale (`UI-025`): the ratio of physical to logical pixels of the window,
//! kept in `1.0..4.0`, and the sizes derived from it. OS independent.
//!
//! - `clampUiScale`: puts a raw window value into range (callers clamp once,
//!   the overlay does not clamp again).
//! - `fromDpi`: Windows DPI (`96` = 1.0) to a scale.
//! - `hairlinePx`: hairline width in physical pixels (`FR-008`).
//! - `textPx`: physical text size used to rasterize glyphs.
//! - `atlasDim`: glyph atlas side for a scale (`data-model.md` 2.6).

const std = @import("std");

pub const min_ui_scale: f32 = 1.0;
pub const max_ui_scale: f32 = 4.0;

/// NaN, `<= 0` and values below 1.0 become 1.0; values above 4.0 become 4.0.
pub fn clampUiScale(raw: f32) f32 {
    if (std.math.isNan(raw) or raw < min_ui_scale) return min_ui_scale;
    return @min(raw, max_ui_scale);
}

/// `dpi / 96` passed through `clampUiScale`.
pub fn fromDpi(dpi: u32) f32 {
    return clampUiScale(@as(f32, @floatFromInt(dpi)) / 96.0);
}

/// Hairline width in physical pixels: `@max(1.0, @round(scale))`.
pub fn hairlinePx(scale: f32) f32 {
    return @max(1.0, @round(scale));
}

/// Physical text size: `@round(px * scale)`.
pub fn textPx(px: u16, scale: f32) u16 {
    return @intFromFloat(@round(@as(f32, @floatFromInt(px)) * scale));
}

/// Glyph atlas side: 1024 up to scale 2.0, 2048 above.
pub fn atlasDim(scale: f32) u32 {
    return if (scale <= 2.0) 1024 else 2048;
}

test "clampUiScale keeps the scale in 1.0..4.0" {
    const cases = [_][2]f32{
        .{ std.math.nan(f32), 1.0 },
        .{ 0.0, 1.0 },
        .{ -1.0, 1.0 },
        .{ 0.5, 1.0 },
        .{ 1.0, 1.0 },
        .{ 1.25, 1.25 },
        .{ 4.0, 4.0 },
        .{ 5.0, 4.0 },
    };
    for (cases) |c| try std.testing.expectEqual(c[1], clampUiScale(c[0]));
}

test "fromDpi divides by 96" {
    const cases = [_]struct { dpi: u32, want: f32 }{
        .{ .dpi = 96, .want = 1.0 },
        .{ .dpi = 120, .want = 1.25 },
        .{ .dpi = 144, .want = 1.5 },
        .{ .dpi = 192, .want = 2.0 },
        .{ .dpi = 480, .want = 4.0 },
    };
    for (cases) |c| try std.testing.expectEqual(c.want, fromDpi(c.dpi));
}

test "hairlinePx rounds to whole physical pixels, at least 1" {
    const cases = [_][2]f32{ .{ 1.0, 1.0 }, .{ 1.25, 1.0 }, .{ 1.5, 2.0 }, .{ 2.0, 2.0 } };
    for (cases) |c| try std.testing.expectEqual(c[1], hairlinePx(c[0]));
}

test "textPx rounds the scaled size" {
    try std.testing.expectEqual(@as(u16, 13), textPx(10, 1.25));
    try std.testing.expectEqual(@as(u16, 20), textPx(10, 2.0));
}

test "atlasDim switches to 2048 above scale 2.0" {
    try std.testing.expectEqual(@as(u32, 1024), atlasDim(2.0));
    try std.testing.expectEqual(@as(u32, 2048), atlasDim(2.01));
}
