//! Semantic design tokens for the 2D Studio UI (`FR-001`, `FR-002`, `FR-003`).
//!
//! Centralizes every UI color, spacing step, corner radius, and drop shadow
//! so that `studio_overlay.zig` carries no hard-coded palette values:
//! - `DesignTokens`: Dark / Light semantic palettes (Surface / Text / Accent /
//!   Status / Border) plus the 8px spacing grid and the corner radius scale.
//! - State Layer math: `Default / Hover / Pressed / Active / Disabled`
//!   resolved into concrete container / content / border colors.
//!
//! Colors are straight (non-premultiplied) RGBA in sRGB-encoded `[0, 1]`,
//! matching the `B8G8R8A8_UNORM` + `SRGB_NONLINEAR` swapchain and the
//! straight-alpha output of `shaders/ui.frag`.

const std = @import("std");

/// Straight-alpha sRGB-encoded RGBA color (same layout as `UiVertex.color`).
pub const Rgba = [4]f32;

/// UI-wide color theme.
pub const ThemeMode = enum {
    /// Neutral charcoal dark studio hierarchy (default).
    dark,
    /// High-contrast light studio theme for papers / slides / bright rooms.
    light,
};

/// Visual interaction state of a button, pill, slider, list row, or close icon.
pub const WidgetState = enum {
    default,
    hover,
    pressed,
    active,
    disabled,
};

/// Widget family that decides the base colors fed into the State Layer.
pub const WidgetRole = enum {
    /// Buttons, pills, slider tracks (`surface_control` container).
    control,
    /// Picker / list rows (transparent container, overlay on hover).
    row,
    /// Icon-only buttons such as the modal close `×` (transparent container).
    icon_button,
    /// Primary call-to-action (`accent_primary` container).
    accent,
};

/// 8px-grid spacing steps (`4 / 8 / 12 / 16 / 24 / 32` px).
pub const SpaceStep = enum {
    xs,
    sm,
    md,
    lg,
    xl,
    xxl,
};

/// SDF soft drop shadow parameters consumed by `shaders/ui.frag`.
pub const Shadow = struct {
    offset_y_px: f32,
    blur_px: f32,
    spread_px: f32,
};

/// Semantic token set for one theme. Field names follow
/// `specs/003-cross-platform/data-model.md` (`DesignTokens`) and
/// `research.md` section 1 (token hierarchy).
pub const DesignTokens = struct {
    // Surface hierarchy
    surface_canvas: Rgba,
    surface_card: Rgba,
    surface_modal: Rgba,
    surface_control: Rgba,
    surface_row_alt: Rgba,
    scrim: Rgba,

    // Border & shadow
    border_hairline: Rgba,
    border_strong: Rgba,
    shadow_color: Rgba,

    // Text & icon
    text_primary: Rgba,
    text_secondary: Rgba,
    text_disabled: Rgba,
    text_on_accent: Rgba,

    // Accent & status
    accent_primary: Rgba,
    accent_container: Rgba,
    status_success: Rgba,
    status_warning: Rgba,
    status_error: Rgba,

    // Domain-specific colors that also follow the theme
    control_thumb: Rgba,
    icon_folder: Rgba,
    axis_x: Rgba,
    axis_y: Rgba,
    axis_z: Rgba,

    // State Layer
    state_hover_alpha: f32 = 0.08,
    state_pressed_alpha: f32 = 0.14,
    disabled_opacity: f32 = 0.38,
    pressed_offset_px: f32 = 1.0,

    // Layout scale
    grid_unit_px: f32 = 8.0,
    radius_sm: f32 = 4.0,
    radius_md: f32 = 6.0,
    radius_lg: f32 = 8.0,
    /// Fully rounded ends; `ui.frag` clamps the radius to the half extent.
    radius_pill: f32 = 999.0,
    hairline_px: f32 = 1.0,
    shadow_card: Shadow = .{ .offset_y_px = 4.0, .blur_px = 8.0, .spread_px = 0.0 },
    shadow_modal: Shadow = .{ .offset_y_px = 8.0, .blur_px = 16.0, .spread_px = 0.0 },
    /// Blur of `shadow_card` (`specs/004-ux-and-layers/data-model.md` name).
    shadow_blur_card: f32 = 8.0,
    /// Blur of `shadow_modal` (`specs/004-ux-and-layers/data-model.md` name).
    shadow_blur_modal: f32 = 16.0,

    /// Returns the spacing in pixels for an 8px-grid step.
    pub fn space(self: *const DesignTokens, step: SpaceStep) f32 {
        const units: f32 = switch (step) {
            .xs => 0.5,
            .sm => 1.0,
            .md => 1.5,
            .lg => 2.0,
            .xl => 3.0,
            .xxl => 4.0,
        };
        return units * self.grid_unit_px;
    }
};

fn rgba8(r: u8, g: u8, b: u8, a: f32) Rgba {
    return .{
        @as(f32, @floatFromInt(r)) / 255.0,
        @as(f32, @floatFromInt(g)) / 255.0,
        @as(f32, @floatFromInt(b)) / 255.0,
        a,
    };
}

/// Neutral charcoal dark studio palette (default theme).
pub const dark = DesignTokens{
    .surface_canvas = rgba8(0x16, 0x17, 0x1A, 1.00),
    .surface_card = rgba8(0x1E, 0x20, 0x24, 0.94),
    .surface_modal = rgba8(0x24, 0x26, 0x2B, 0.98),
    .surface_control = rgba8(0x2C, 0x2F, 0x36, 0.96),
    .surface_row_alt = rgba8(0x22, 0x24, 0x2A, 0.82),
    .scrim = .{ 0.02, 0.03, 0.06, 0.58 },

    .border_hairline = rgba8(0xFF, 0xFF, 0xFF, 0.11),
    .border_strong = rgba8(0xFF, 0xFF, 0xFF, 0.24),
    .shadow_color = .{ 0.0, 0.0, 0.0, 0.32 },

    .text_primary = rgba8(0xF2, 0xF5, 0xFA, 1.00),
    .text_secondary = rgba8(0xA9, 0xB4, 0xC6, 1.00),
    .text_disabled = rgba8(0xF2, 0xF5, 0xFA, 0.38),
    .text_on_accent = rgba8(0xFF, 0xFF, 0xFF, 1.00),

    .accent_primary = rgba8(0x3B, 0x82, 0xF6, 1.00),
    .accent_container = rgba8(0x1E, 0x3A, 0x5F, 0.96),
    .status_success = rgba8(0x4A, 0xDE, 0x80, 1.00),
    .status_warning = rgba8(0xF5, 0xB5, 0x44, 1.00),
    .status_error = rgba8(0xF8, 0x71, 0x71, 1.00),

    .control_thumb = rgba8(0xF5, 0xF9, 0xFF, 1.00),
    .icon_folder = rgba8(0xF5, 0xC7, 0x5C, 1.00),
    .axis_x = .{ 0.94, 0.32, 0.34, 1.00 },
    .axis_y = .{ 0.30, 0.84, 0.46, 1.00 },
    .axis_z = .{ 0.32, 0.60, 0.98, 1.00 },
};

/// High-contrast light studio palette.
pub const light = DesignTokens{
    .surface_canvas = rgba8(0xF3, 0xF4, 0xF6, 1.00),
    .surface_card = rgba8(0xFF, 0xFF, 0xFF, 0.96),
    .surface_modal = rgba8(0xFF, 0xFF, 0xFF, 0.99),
    .surface_control = rgba8(0xE5, 0xE7, 0xEB, 1.00),
    .surface_row_alt = rgba8(0xF9, 0xFA, 0xFB, 0.90),
    .scrim = .{ 0.06, 0.08, 0.12, 0.40 },

    .border_hairline = rgba8(0x11, 0x18, 0x27, 0.13),
    .border_strong = rgba8(0x11, 0x18, 0x27, 0.30),
    .shadow_color = rgba8(0x0F, 0x17, 0x2A, 0.18),

    .text_primary = rgba8(0x11, 0x18, 0x27, 1.00),
    .text_secondary = rgba8(0x4B, 0x55, 0x63, 1.00),
    .text_disabled = rgba8(0x11, 0x18, 0x27, 0.38),
    .text_on_accent = rgba8(0xFF, 0xFF, 0xFF, 1.00),

    .accent_primary = rgba8(0x1D, 0x4E, 0xD8, 1.00),
    .accent_container = rgba8(0xDB, 0xEA, 0xFE, 1.00),
    .status_success = rgba8(0x15, 0x80, 0x3D, 1.00),
    .status_warning = rgba8(0xB4, 0x53, 0x09, 1.00),
    .status_error = rgba8(0xB9, 0x1C, 0x1C, 1.00),

    .control_thumb = rgba8(0xFF, 0xFF, 0xFF, 1.00),
    .icon_folder = rgba8(0xC2, 0x84, 0x0C, 1.00),
    .axis_x = .{ 0.80, 0.16, 0.18, 1.00 },
    .axis_y = .{ 0.10, 0.56, 0.24, 1.00 },
    .axis_z = .{ 0.14, 0.38, 0.84, 1.00 },
};

/// Returns the token set for `theme`.
pub fn forTheme(theme: ThemeMode) *const DesignTokens {
    return switch (theme) {
        .dark => &dark,
        .light => &light,
    };
}

// ---------------------------------------------------------------------------
// Color math (straight alpha)
// ---------------------------------------------------------------------------

/// Porter-Duff "over": composites `top` onto `bottom` (both straight alpha).
pub fn compositeOver(top: Rgba, bottom: Rgba) Rgba {
    const ta = std.math.clamp(top[3], 0.0, 1.0);
    const ba = std.math.clamp(bottom[3], 0.0, 1.0);
    const out_a = ta + ba * (1.0 - ta);
    if (out_a <= 0.0) return .{ 0.0, 0.0, 0.0, 0.0 };
    var out: Rgba = undefined;
    for (0..3) |i| {
        out[i] = (top[i] * ta + bottom[i] * ba * (1.0 - ta)) / out_a;
    }
    out[3] = out_a;
    return out;
}

/// Overlays a State Layer of color `tint` (alpha ignored) at `alpha` onto `base`.
pub fn overlay(base: Rgba, tint: Rgba, alpha: f32) Rgba {
    if (alpha <= 0.0) return base;
    return compositeOver(.{ tint[0], tint[1], tint[2], alpha }, base);
}

/// Multiplies the alpha channel of `c` by `factor`.
pub fn withOpacity(c: Rgba, factor: f32) Rgba {
    return .{ c[0], c[1], c[2], c[3] * std.math.clamp(factor, 0.0, 1.0) };
}

fn srgbToLinear(v: f32) f32 {
    if (v <= 0.04045) return v / 12.92;
    return std.math.pow(f32, (v + 0.055) / 1.055, 2.4);
}

/// WCAG 2.x relative luminance of an sRGB-encoded color (alpha ignored).
pub fn relativeLuminance(c: Rgba) f32 {
    return 0.2126 * srgbToLinear(c[0]) + 0.7152 * srgbToLinear(c[1]) + 0.0722 * srgbToLinear(c[2]);
}

/// WCAG 2.x contrast ratio between two opaque colors (`1.0 ..= 21.0`).
pub fn contrastRatio(a: Rgba, b: Rgba) f32 {
    const la = relativeLuminance(a);
    const lb = relativeLuminance(b);
    const hi = @max(la, lb);
    const lo = @min(la, lb);
    return (hi + 0.05) / (lo + 0.05);
}

// ---------------------------------------------------------------------------
// State Layer
// ---------------------------------------------------------------------------

/// Independent interaction flags. Unlike `WidgetState`, flags can combine
/// (e.g. an active toggle that is also hovered).
pub const StateFlags = struct {
    hovered: bool = false,
    pressed: bool = false,
    active: bool = false,
    disabled: bool = false,

    pub fn fromState(state: WidgetState) StateFlags {
        return switch (state) {
            .default => .{},
            .hover => .{ .hovered = true },
            .pressed => .{ .hovered = true, .pressed = true },
            .active => .{ .active = true },
            .disabled => .{ .disabled = true },
        };
    }

    /// Single representative state (priority: disabled > pressed > hover > active).
    pub fn dominantState(self: StateFlags) WidgetState {
        if (self.disabled) return .disabled;
        if (self.pressed) return .pressed;
        if (self.hovered) return .hover;
        if (self.active) return .active;
        return .default;
    }
};

/// Base colors of a widget before the State Layer is applied.
pub const WidgetColors = struct {
    container: Rgba,
    content: Rgba,
    border: Rgba,
};

/// Fully resolved colors for drawing a widget in a given state.
pub const StateStyle = struct {
    container: Rgba,
    content: Rgba,
    border: Rgba,
    /// Downward offset in px for the "pushed in" Pressed feedback.
    offset_y_px: f32,
    /// State Layer alpha that was overlaid onto the container (0 when none).
    state_layer_alpha: f32,
};

/// Default (resting) colors for a widget role.
pub fn baseColors(t: *const DesignTokens, role: WidgetRole) WidgetColors {
    return switch (role) {
        .control => .{
            .container = t.surface_control,
            .content = t.text_primary,
            .border = t.border_hairline,
        },
        .row => .{
            .container = withOpacity(t.surface_control, 0.0),
            .content = t.text_primary,
            .border = withOpacity(t.border_hairline, 0.0),
        },
        .icon_button => .{
            .container = withOpacity(t.surface_control, 0.0),
            .content = t.text_secondary,
            .border = withOpacity(t.border_hairline, 0.0),
        },
        .accent => .{
            .container = t.accent_primary,
            .content = t.text_on_accent,
            .border = t.accent_primary,
        },
    };
}

/// Colors for the Active (toggled on / selected) state:
/// accent container with a primary-accent border.
pub fn activeColors(t: *const DesignTokens) WidgetColors {
    return .{
        .container = t.accent_container,
        .content = t.text_primary,
        .border = t.accent_primary,
    };
}

/// Applies State Layer rules to arbitrary base colors:
/// - Disabled: everything at `disabled_opacity`, hover / press ignored.
/// - Active: `activeColors` replaces the base.
/// - Hover: `+state_hover_alpha` overlay of the content color, strong border.
/// - Pressed: `+state_pressed_alpha` overlay and `pressed_offset_px` push-in.
pub fn resolveStyle(t: *const DesignTokens, base: WidgetColors, flags: StateFlags) StateStyle {
    const colors = if (flags.active) activeColors(t) else base;

    if (flags.disabled) {
        return .{
            .container = withOpacity(colors.container, t.disabled_opacity),
            .content = withOpacity(colors.content, t.disabled_opacity),
            .border = withOpacity(colors.border, t.disabled_opacity),
            .offset_y_px = 0.0,
            .state_layer_alpha = 0.0,
        };
    }

    const layer_alpha: f32 = if (flags.pressed)
        t.state_pressed_alpha
    else if (flags.hovered)
        t.state_hover_alpha
    else
        0.0;

    const interacting = flags.pressed or flags.hovered;
    const border = if (!interacting)
        colors.border
    else if (flags.active)
        t.accent_primary
    else
        t.border_strong;

    return .{
        .container = overlay(colors.container, colors.content, layer_alpha),
        .content = colors.content,
        .border = border,
        .offset_y_px = if (flags.pressed) t.pressed_offset_px else 0.0,
        .state_layer_alpha = layer_alpha,
    };
}

/// Convenience: resolves `role` in a single `WidgetState`.
pub fn widgetStyle(t: *const DesignTokens, role: WidgetRole, state: WidgetState) StateStyle {
    return resolveStyle(t, baseColors(t, role), StateFlags.fromState(state));
}

/// Convenience: resolves `role` with combinable flags (e.g. active + hovered).
pub fn widgetStyleFlags(t: *const DesignTokens, role: WidgetRole, flags: StateFlags) StateStyle {
    return resolveStyle(t, baseColors(t, role), flags);
}

/// Gray fill of the selected choice of a segmented control and of the opacity
/// button equal to the current value (`013` FR-022, contracts 9): the control
/// surface with a little of the text color over it, in both themes.
pub fn segmentSelectedFill(t: *const DesignTokens) Rgba {
    return overlay(t.surface_control, t.text_primary, segment_selected_alpha);
}

pub const segment_selected_alpha: f32 = 0.12;

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

const all_themes = [_]ThemeMode{ .dark, .light };
const all_states = [_]WidgetState{ .default, .hover, .pressed, .active, .disabled };
const all_roles = [_]WidgetRole{ .control, .row, .icon_button, .accent };

fn expectColorInRange(c: Rgba) !void {
    for (c) |ch| {
        try std.testing.expect(std.math.isFinite(ch));
        try std.testing.expect(ch >= 0.0 and ch <= 1.0);
    }
}

fn colorDistance(a: Rgba, b: Rgba) f32 {
    var sum: f32 = 0.0;
    for (0..4) |i| {
        const d = a[i] - b[i];
        sum += d * d;
    }
    return @sqrt(sum);
}

fn styleDistance(a: StateStyle, b: StateStyle) f32 {
    return colorDistance(a.container, b.container) +
        colorDistance(a.content, b.content) +
        colorDistance(a.border, b.border) +
        @abs(a.offset_y_px - b.offset_y_px);
}

test "DesignTokens satisfy data-model constraints in both themes" {
    for (all_themes) |theme| {
        const t = forTheme(theme);
        const colors = [_]Rgba{
            t.surface_canvas,  t.surface_card,     t.surface_modal,   t.surface_control,
            t.surface_row_alt, t.scrim,            t.border_hairline, t.border_strong,
            t.shadow_color,    t.text_primary,     t.text_secondary,  t.text_disabled,
            t.text_on_accent,  t.accent_primary,   t.accent_container, t.status_success,
            t.status_warning,  t.status_error,     t.control_thumb,   t.icon_folder,
            t.axis_x,          t.axis_y,           t.axis_z,
        };
        for (colors) |c| try expectColorInRange(c);

        try std.testing.expect(t.shadow_color[3] <= 0.45);
        try std.testing.expect(t.state_hover_alpha >= 0.06 and t.state_hover_alpha <= 0.12);
        try std.testing.expect(t.state_pressed_alpha >= 0.12 and t.state_pressed_alpha <= 0.20);
        try std.testing.expect(t.state_pressed_alpha > t.state_hover_alpha);
        try std.testing.expectApproxEqAbs(@as(f32, 0.38), t.disabled_opacity, 1e-6);
        try std.testing.expectApproxEqAbs(@as(f32, 8.0), t.grid_unit_px, 1e-6);
        try std.testing.expectApproxEqAbs(@as(f32, 4.0), t.radius_sm, 1e-6);
        try std.testing.expectApproxEqAbs(@as(f32, 6.0), t.radius_md, 1e-6);
        try std.testing.expectApproxEqAbs(@as(f32, 8.0), t.radius_lg, 1e-6);
        try std.testing.expect(t.radius_pill >= 999.0);
        try std.testing.expectApproxEqAbs(@as(f32, 1.0), t.hairline_px, 1e-6);
        try std.testing.expectApproxEqAbs(@as(f32, 8.0), t.shadow_blur_card, 1e-6);
        try std.testing.expectApproxEqAbs(@as(f32, 16.0), t.shadow_blur_modal, 1e-6);
        try std.testing.expectApproxEqAbs(t.shadow_blur_card, t.shadow_card.blur_px, 1e-6);
        try std.testing.expectApproxEqAbs(t.shadow_blur_modal, t.shadow_modal.blur_px, 1e-6);
        try std.testing.expectApproxEqAbs(@as(f32, 1.0), t.surface_canvas[3], 1e-6);
    }
}

test "DesignTokens 8px spacing scale is 4/8/12/16/24/32" {
    const expected = [_]f32{ 4.0, 8.0, 12.0, 16.0, 24.0, 32.0 };
    const steps = [_]SpaceStep{ .xs, .sm, .md, .lg, .xl, .xxl };
    for (all_themes) |theme| {
        const t = forTheme(theme);
        for (steps, expected) |step, px| {
            try std.testing.expectApproxEqAbs(px, t.space(step), 1e-6);
        }
    }
}

test "DesignTokens canvas is neutral charcoal #16171A / light #F3F4F6" {
    const d = forTheme(.dark).surface_canvas;
    try std.testing.expectApproxEqAbs(@as(f32, 0x16) / 255.0, d[0], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0x17) / 255.0, d[1], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0x1A) / 255.0, d[2], 1e-6);
    const l = forTheme(.light).surface_canvas;
    try std.testing.expectApproxEqAbs(@as(f32, 0xF3) / 255.0, l[0], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0xF4) / 255.0, l[1], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0xF6) / 255.0, l[2], 1e-6);
}

test "DesignTokens text contrast meets 7:1 primary and 4.5:1 secondary" {
    for (all_themes) |theme| {
        const t = forTheme(theme);
        const surfaces = [_]Rgba{ t.surface_card, t.surface_modal, t.surface_control };
        for (surfaces) |s| {
            // Translucent surfaces are measured as composited onto the canvas.
            const bg = compositeOver(s, t.surface_canvas);
            try std.testing.expect(contrastRatio(t.text_primary, bg) >= 7.0);
            try std.testing.expect(contrastRatio(t.text_secondary, bg) >= 4.5);
        }
        // Dark: white on studio blue #3B82F6 is 3.68:1 (data-model.md fixes
        // both values), so it is held to the 3:1 large-text / UI floor.
        const on_accent_min: f32 = if (theme == .dark) 3.0 else 4.5;
        try std.testing.expect(contrastRatio(t.text_on_accent, t.accent_primary) >= on_accent_min);
        try std.testing.expect(contrastRatio(t.text_primary, compositeOver(t.accent_container, t.surface_canvas)) >= 7.0);
        // Primary labels stay >= 7:1 on a hovered / pressed control.
        const pressed = widgetStyle(t, .control, .pressed);
        const pressed_bg = compositeOver(pressed.container, t.surface_canvas);
        try std.testing.expect(contrastRatio(pressed.content, pressed_bg) >= 7.0);
    }
}

test "contrastRatio spans 1:1 to 21:1" {
    const black = Rgba{ 0.0, 0.0, 0.0, 1.0 };
    const white = Rgba{ 1.0, 1.0, 1.0, 1.0 };
    try std.testing.expectApproxEqAbs(@as(f32, 21.0), contrastRatio(black, white), 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 21.0), contrastRatio(white, black), 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), contrastRatio(white, white), 1e-6);
}

test "compositeOver and overlay use straight-alpha Porter-Duff over" {
    const base = Rgba{ 0.2, 0.4, 0.6, 1.0 };
    const same = overlay(base, .{ 1.0, 1.0, 1.0, 1.0 }, 0.0);
    try std.testing.expectEqual(base, same);

    const lit = overlay(base, .{ 1.0, 1.0, 1.0, 0.3 }, 0.5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.6), lit[0], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.7), lit[1], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.8), lit[2], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), lit[3], 1e-6);

    // On a fully transparent base the layer shows its own tint at `alpha`.
    const on_clear = overlay(.{ 0.0, 0.0, 0.0, 0.0 }, .{ 0.9, 0.8, 0.7, 1.0 }, 0.08);
    try std.testing.expectApproxEqAbs(@as(f32, 0.9), on_clear[0], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.08), on_clear[3], 1e-6);

    const nothing = compositeOver(.{ 1.0, 0.0, 0.0, 0.0 }, .{ 0.0, 1.0, 0.0, 0.0 });
    try std.testing.expectEqual(Rgba{ 0.0, 0.0, 0.0, 0.0 }, nothing);
}

test "State Layer renders five visually distinct states for every role and theme" {
    for (all_themes) |theme| {
        const t = forTheme(theme);
        for (all_roles) |role| {
            var styles: [all_states.len]StateStyle = undefined;
            for (all_states, 0..) |state, i| {
                styles[i] = widgetStyle(t, role, state);
                try expectColorInRange(styles[i].container);
                try expectColorInRange(styles[i].content);
                try expectColorInRange(styles[i].border);
            }
            for (0..styles.len) |i| {
                for (i + 1..styles.len) |j| {
                    try std.testing.expect(styleDistance(styles[i], styles[j]) > 0.01);
                }
            }
        }
    }
}

test "State Layer rules: hover, pressed, active, disabled" {
    const t = forTheme(.dark);
    const def = widgetStyle(t, .control, .default);
    const hov = widgetStyle(t, .control, .hover);
    const prs = widgetStyle(t, .control, .pressed);
    const act = widgetStyle(t, .control, .active);
    const dis = widgetStyle(t, .control, .disabled);

    try std.testing.expectEqual(t.surface_control, def.container);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), def.offset_y_px, 1e-6);
    try std.testing.expectApproxEqAbs(t.state_hover_alpha, hov.state_layer_alpha, 1e-6);
    try std.testing.expectEqual(t.border_strong, hov.border);
    try std.testing.expectApproxEqAbs(t.state_pressed_alpha, prs.state_layer_alpha, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), prs.offset_y_px, 1e-6);
    // Pressed overlays more than hover, so it moves farther from default.
    try std.testing.expect(colorDistance(prs.container, def.container) > colorDistance(hov.container, def.container));
    // Dark theme: overlay of light content brightens the container.
    try std.testing.expect(hov.container[0] > def.container[0]);

    try std.testing.expectEqual(t.accent_container, act.container);
    try std.testing.expectEqual(t.accent_primary, act.border);

    try std.testing.expectApproxEqAbs(t.surface_control[3] * 0.38, dis.container[3], 1e-6);
    try std.testing.expectApproxEqAbs(t.text_primary[3] * 0.38, dis.content[3], 1e-6);

    // Light theme: overlay of dark content darkens the container.
    const lt = forTheme(.light);
    const l_def = widgetStyle(lt, .control, .default);
    const l_hov = widgetStyle(lt, .control, .hover);
    try std.testing.expect(l_hov.container[0] < l_def.container[0]);
}

test "State Layer flags: disabled ignores hover/press, active combines with hover" {
    const t = forTheme(.light);
    const dis_hover = widgetStyleFlags(t, .control, .{ .disabled = true, .hovered = true, .pressed = true });
    const dis = widgetStyle(t, .control, .disabled);
    try std.testing.expectEqual(dis.container, dis_hover.container);
    try std.testing.expectEqual(dis.border, dis_hover.border);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), dis_hover.offset_y_px, 1e-6);

    const act = widgetStyle(t, .control, .active);
    const act_hover = widgetStyleFlags(t, .control, .{ .active = true, .hovered = true });
    try std.testing.expect(colorDistance(act.container, act_hover.container) > 0.001);
    try std.testing.expectEqual(t.accent_primary, act_hover.border);

    try std.testing.expectEqual(WidgetState.disabled, (StateFlags{ .disabled = true, .hovered = true }).dominantState());
    try std.testing.expectEqual(WidgetState.pressed, (StateFlags{ .pressed = true, .active = true }).dominantState());
    try std.testing.expectEqual(WidgetState.hover, (StateFlags{ .hovered = true, .active = true }).dominantState());
    try std.testing.expectEqual(WidgetState.active, (StateFlags{ .active = true }).dominantState());
    try std.testing.expectEqual(WidgetState.default, (StateFlags{}).dominantState());
    for (all_states) |state| {
        try std.testing.expectEqual(state, StateFlags.fromState(state).dominantState());
    }
}

test "pin (refactor step 6): withOpacity scales and clamps the alpha factor" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    const c: Rgba = .{ 0.25, 0.5, 0.75, 0.8 };
    try std.testing.expectEqual(Rgba{ 0.25, 0.5, 0.75, 0.4 }, withOpacity(c, 0.5));
    try std.testing.expectEqual(Rgba{ 0.25, 0.5, 0.75, 0.8 }, withOpacity(c, 1.0));
    try std.testing.expectEqual(Rgba{ 0.25, 0.5, 0.75, 0.0 }, withOpacity(c, 0.0));
    // Factors outside 0..1 are clamped.
    try std.testing.expectEqual(Rgba{ 0.25, 0.5, 0.75, 0.8 }, withOpacity(c, 2.0));
    try std.testing.expectEqual(Rgba{ 0.25, 0.5, 0.75, 0.0 }, withOpacity(c, -1.0));
}

test "pin (refactor step 6): relativeLuminance on primaries, grays, and both sRGB branches" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), relativeLuminance(.{ 0.0, 0.0, 0.0, 1.0 }), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), relativeLuminance(.{ 1.0, 1.0, 1.0, 1.0 }), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.2126), relativeLuminance(.{ 1.0, 0.0, 0.0, 1.0 }), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.7152), relativeLuminance(.{ 0.0, 1.0, 0.0, 1.0 }), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0722), relativeLuminance(.{ 0.0, 0.0, 1.0, 1.0 }), 1e-5);
    // Gamma branch (v > 0.04045).
    try std.testing.expectApproxEqAbs(@as(f32, 0.2140411), relativeLuminance(.{ 0.5, 0.5, 0.5, 1.0 }), 1e-5);
    // Linear branch (v <= 0.04045).
    try std.testing.expectApproxEqAbs(@as(f32, 0.0030960), relativeLuminance(.{ 0.04, 0.04, 0.04, 1.0 }), 1e-6);
    // Alpha is ignored.
    try std.testing.expectApproxEqAbs(@as(f32, 0.2140411), relativeLuminance(.{ 0.5, 0.5, 0.5, 0.0 }), 1e-5);
    // The dark accent #3B82F6.
    try std.testing.expectApproxEqAbs(@as(f32, 0.2354889), relativeLuminance(dark.accent_primary), 1e-5);
}

test "pin (refactor step 6): baseColors and activeColors for every role in the dark theme" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    const pinExpectRgba = struct {
        fn f(want: Rgba, got: Rgba) !void {
            for (0..4) |i| try std.testing.expectApproxEqAbs(want[i], got[i], 1e-5);
        }
    }.f;
    const t = &dark;
    const surface_control: Rgba = .{ @as(f32, 0x2C) / 255.0, @as(f32, 0x2F) / 255.0, @as(f32, 0x36) / 255.0, 0.96 };
    const text_primary: Rgba = .{ @as(f32, 0xF2) / 255.0, @as(f32, 0xF5) / 255.0, @as(f32, 0xFA) / 255.0, 1.0 };
    const text_secondary: Rgba = .{ @as(f32, 0xA9) / 255.0, @as(f32, 0xB4) / 255.0, @as(f32, 0xC6) / 255.0, 1.0 };
    const hairline: Rgba = .{ 1.0, 1.0, 1.0, 0.11 };
    const accent: Rgba = .{ @as(f32, 0x3B) / 255.0, @as(f32, 0x82) / 255.0, @as(f32, 0xF6) / 255.0, 1.0 };
    const on_accent: Rgba = .{ 1.0, 1.0, 1.0, 1.0 };
    const accent_container: Rgba = .{ @as(f32, 0x1E) / 255.0, @as(f32, 0x3A) / 255.0, @as(f32, 0x5F) / 255.0, 0.96 };

    const control = baseColors(t, .control);
    try pinExpectRgba(surface_control, control.container);
    try pinExpectRgba(text_primary, control.content);
    try pinExpectRgba(hairline, control.border);

    const row = baseColors(t, .row);
    try pinExpectRgba(.{ surface_control[0], surface_control[1], surface_control[2], 0.0 }, row.container);
    try pinExpectRgba(text_primary, row.content);
    try pinExpectRgba(.{ 1.0, 1.0, 1.0, 0.0 }, row.border);

    const icon = baseColors(t, .icon_button);
    try pinExpectRgba(.{ surface_control[0], surface_control[1], surface_control[2], 0.0 }, icon.container);
    try pinExpectRgba(text_secondary, icon.content);
    try pinExpectRgba(.{ 1.0, 1.0, 1.0, 0.0 }, icon.border);

    const acc = baseColors(t, .accent);
    try pinExpectRgba(accent, acc.container);
    try pinExpectRgba(on_accent, acc.content);
    try pinExpectRgba(accent, acc.border);

    const active = activeColors(t);
    try pinExpectRgba(accent_container, active.container);
    try pinExpectRgba(text_primary, active.content);
    try pinExpectRgba(accent, active.border);

    // Light theme spot checks.
    const light_active = activeColors(&light);
    try pinExpectRgba(.{ @as(f32, 0xDB) / 255.0, @as(f32, 0xEA) / 255.0, @as(f32, 0xFE) / 255.0, 1.0 }, light_active.container);
    try pinExpectRgba(.{ @as(f32, 0x1D) / 255.0, @as(f32, 0x4E) / 255.0, @as(f32, 0xD8) / 255.0, 1.0 }, light_active.border);
    try pinExpectRgba(.{ @as(f32, 0x4B) / 255.0, @as(f32, 0x55) / 255.0, @as(f32, 0x63) / 255.0, 1.0 }, baseColors(&light, .icon_button).content);
}

test "pin (refactor step 6): resolveStyle for default, hover, pressed, active, disabled, and combinations" {
    // Pins the current behavior (refactor step 6): expected values are the current outputs, not the spec.
    const pinExpectRgba = struct {
        fn f(want: Rgba, got: Rgba) !void {
            for (0..4) |i| try std.testing.expectApproxEqAbs(want[i], got[i], 1e-5);
        }
    }.f;
    const t = &dark;
    const base = baseColors(t, .control);
    const border_strong: Rgba = .{ 1.0, 1.0, 1.0, 0.24 };
    const accent: Rgba = .{ @as(f32, 0x3B) / 255.0, @as(f32, 0x82) / 255.0, @as(f32, 0xF6) / 255.0, 1.0 };

    const def = resolveStyle(t, base, .{});
    try pinExpectRgba(base.container, def.container);
    try pinExpectRgba(base.content, def.content);
    try pinExpectRgba(base.border, def.border);
    try std.testing.expectEqual(@as(f32, 0.0), def.offset_y_px);
    try std.testing.expectEqual(@as(f32, 0.0), def.state_layer_alpha);

    const hover = resolveStyle(t, base, .{ .hovered = true });
    try pinExpectRgba(.{ 0.2370399, 0.2488046, 0.2756042, 0.9632 }, hover.container);
    try pinExpectRgba(base.content, hover.content);
    try pinExpectRgba(border_strong, hover.border);
    try std.testing.expectEqual(@as(f32, 0.0), hover.offset_y_px);
    try std.testing.expectEqual(@as(f32, 0.08), hover.state_layer_alpha);

    const pressed = resolveStyle(t, base, .{ .hovered = true, .pressed = true });
    try pinExpectRgba(.{ 0.2851276, 0.2968923, 0.3232061, 0.9656 }, pressed.container);
    try pinExpectRgba(border_strong, pressed.border);
    try std.testing.expectEqual(@as(f32, 1.0), pressed.offset_y_px);
    try std.testing.expectEqual(@as(f32, 0.14), pressed.state_layer_alpha);

    // Active replaces the base colors; the resting border is the accent.
    const active = resolveStyle(t, base, .{ .active = true });
    try pinExpectRgba(t.accent_container, active.container);
    try pinExpectRgba(accent, active.border);
    try std.testing.expectEqual(@as(f32, 0.0), active.state_layer_alpha);

    // Active + hover: overlay onto the accent container, accent border kept.
    const active_hover = resolveStyle(t, base, .{ .active = true, .hovered = true });
    try pinExpectRgba(.{ 0.1866979, 0.2883591, 0.4230343, 0.9632 }, active_hover.container);
    try pinExpectRgba(accent, active_hover.border);
    try std.testing.expectEqual(@as(f32, 0.08), active_hover.state_layer_alpha);

    // Disabled: every alpha times 0.38, no offset, no state layer.
    const disabled = resolveStyle(t, base, .{ .disabled = true });
    try pinExpectRgba(.{ base.container[0], base.container[1], base.container[2], 0.96 * 0.38 }, disabled.container);
    try pinExpectRgba(.{ base.content[0], base.content[1], base.content[2], 0.38 }, disabled.content);
    try pinExpectRgba(.{ 1.0, 1.0, 1.0, 0.11 * 0.38 }, disabled.border);
    try std.testing.expectEqual(@as(f32, 0.0), disabled.offset_y_px);
    try std.testing.expectEqual(@as(f32, 0.0), disabled.state_layer_alpha);

    // Disabled ignores hover / press.
    const disabled_pressed = resolveStyle(t, base, .{ .disabled = true, .hovered = true, .pressed = true });
    try pinExpectRgba(disabled.container, disabled_pressed.container);
    try std.testing.expectEqual(@as(f32, 0.0), disabled_pressed.offset_y_px);
    try std.testing.expectEqual(@as(f32, 0.0), disabled_pressed.state_layer_alpha);

    // Disabled + active: the active colors at 0.38.
    const disabled_active = resolveStyle(t, base, .{ .disabled = true, .active = true });
    try pinExpectRgba(.{ t.accent_container[0], t.accent_container[1], t.accent_container[2], 0.96 * 0.38 }, disabled_active.container);
    try pinExpectRgba(.{ accent[0], accent[1], accent[2], 0.38 }, disabled_active.border);
}
