//! Orbit camera controller and Vulkan RH projection math.

const std = @import("std");
const soa = @import("data").soa_mesh;

/// Standard camera viewing presets.
pub const CameraPreset = enum {
    isometric,
    front,
    top,
    side,
    /// Frames the bounds without rotating (MCP `preset: "fit"`, CLI
    /// `--preset fit`, `FR-016`). It has no orientation of its own:
    /// `fitToBounds` uses the default `OrbitCamera` orientation, and
    /// `applyPreset` keeps the current one.
    fit,
};

/// Orthonormal basis vectors describing the camera orientation in world space.
pub const BasisVectors = struct {
    right: [3]f32,
    up: [3]f32,
    forward: [3]f32,
};

/// Constrained spherical orbit camera around `target`.
pub const OrbitCamera = struct {
    target: [3]f32 = .{ 0.0, 0.0, 0.0 },
    distance: f32 = 3.0,
    yaw_rad: f32 = 0.65,
    pitch_rad: f32 = 0.45,
    fov_y_rad: f32 = std.math.degreesToRadians(45.0),
    min_dist: f32 = 0.05,
    max_dist: f32 = 10000.0,

    pub const min_pitch_rad: f32 = -1.50;
    pub const max_pitch_rad: f32 = 1.50;
    pub const min_fov_y_rad: f32 = 0.2;
    pub const max_fov_y_rad: f32 = 1.5;

    const orbit_rad_per_px: f32 = 0.005;

    /// Enforces all finite-value and range invariants on camera state.
    pub fn clampState(self: *OrbitCamera) void {
        for (&self.target) |*coord| {
            if (!std.math.isFinite(coord.*)) coord.* = 0.0;
        }

        if (!std.math.isFinite(self.min_dist) or self.min_dist <= 0.0) {
            self.min_dist = 0.05;
        }
        if (!std.math.isFinite(self.max_dist) or self.max_dist < self.min_dist) {
            self.max_dist = @max(self.min_dist * 100.0, 10000.0);
        }

        if (!std.math.isFinite(self.distance) or self.distance <= 0.0) {
            self.distance = std.math.clamp(@as(f32, 3.0), self.min_dist, self.max_dist);
        } else {
            self.distance = std.math.clamp(self.distance, self.min_dist, self.max_dist);
        }

        if (!std.math.isFinite(self.yaw_rad)) {
            self.yaw_rad = 0.0;
        } else {
            const two_pi: f32 = 2.0 * std.math.pi;
            var wrapped = @mod(self.yaw_rad + std.math.pi, two_pi);
            if (wrapped < 0.0) wrapped += two_pi;
            wrapped -= std.math.pi;
            self.yaw_rad = std.math.clamp(wrapped, -std.math.pi, std.math.pi);
        }

        if (!std.math.isFinite(self.pitch_rad)) {
            self.pitch_rad = 0.0;
        } else {
            self.pitch_rad = std.math.clamp(self.pitch_rad, min_pitch_rad, max_pitch_rad);
        }

        if (!std.math.isFinite(self.fov_y_rad)) {
            self.fov_y_rad = std.math.degreesToRadians(45.0);
        } else {
            self.fov_y_rad = std.math.clamp(self.fov_y_rad, min_fov_y_rad, max_fov_y_rad);
        }
    }

    /// Creates a camera framed around `bbox` at the requested `preset` orientation.
    pub fn fitToBounds(bbox: soa.BoundingBox, preset: CameraPreset) OrbitCamera {
        const diag = @max(bbox.diagonal(), 1e-4);
        const angles = presetAngles(preset);
        var cam: OrbitCamera = .{
            .target = bbox.center(),
            .distance = diag * 1.35,
            .yaw_rad = angles.yaw_rad,
            .pitch_rad = angles.pitch_rad,
            .fov_y_rad = std.math.degreesToRadians(45.0),
            .min_dist = @max(diag * 0.05, 1e-5),
            .max_dist = @max(diag * 50.0, 10.0),
        };
        cam.clampState();
        return cam;
    }

    /// Resets the camera to frame `bbox` using `preset`, preserving valid `fov_y_rad`.
    /// `.fit` keeps the current orientation (`fitBoundsKeepOrientation`).
    pub fn applyPreset(self: *OrbitCamera, bbox: soa.BoundingBox, preset: CameraPreset) void {
        if (preset == .fit) return self.fitBoundsKeepOrientation(bbox);
        const prev_fov = self.fov_y_rad;
        self.* = fitToBounds(bbox, preset);
        if (std.math.isFinite(prev_fov)) {
            self.fov_y_rad = prev_fov;
        }
        self.clampState();
    }

    /// Frames `bbox` like `fitToBounds` (`target`, `distance`, zoom limits) but
    /// keeps the current `yaw_rad`, `pitch_rad`, and `fov_y_rad` exactly
    /// (toolbar ［全体表示］, `FR-006`). An invalid `bbox` leaves the camera as is.
    pub fn fitBoundsKeepOrientation(self: *OrbitCamera, bbox: soa.BoundingBox) void {
        _ = self.frameKeepOrientation(bbox);
    }

    /// Body of `fitBoundsKeepOrientation`; returns false when `bbox` is
    /// unusable and the camera was left as is.
    fn frameKeepOrientation(self: *OrbitCamera, bbox: soa.BoundingBox) bool {
        if (!bbox.isValid()) return false;
        const center = bbox.center();
        const diag = @max(bbox.diagonal(), 1e-4);
        for (center) |coord| {
            if (!std.math.isFinite(coord)) return false;
        }
        if (!std.math.isFinite(diag)) return false;
        // `clampState` is not called: it re-wraps `yaw_rad`, which must stay bit-identical.
        self.target = center;
        self.distance = diag * 1.35;
        self.min_dist = @max(diag * 0.05, 1e-5);
        self.max_dist = @max(diag * 50.0, 10.0);
        return true;
    }

    /// `fitToBounds` with the distance multiplied by `fitScale(aspect, fov)` so
    /// a portrait `aspect` (width / height) keeps the bbox inside the view
    /// horizontally (`FR-032`, data-model.md 10). `min_dist` and `max_dist`
    /// match `fitToBounds`.
    pub fn fitToBoundsAspect(bbox: soa.BoundingBox, preset: CameraPreset, aspect: f32) OrbitCamera {
        var cam = fitToBounds(bbox, preset);
        cam.scaleFitDistance(aspect);
        return cam;
    }

    /// `applyPreset` with the distance multiplied by `fitScale(aspect, fov)` (`FR-032`).
    /// `.fit` is `fitBoundsKeepOrientationAspect`.
    pub fn applyPresetAspect(self: *OrbitCamera, bbox: soa.BoundingBox, preset: CameraPreset, aspect: f32) void {
        if (preset == .fit) return self.fitBoundsKeepOrientationAspect(bbox, aspect);
        self.applyPreset(bbox, preset);
        self.scaleFitDistance(aspect);
    }

    /// `fitBoundsKeepOrientation` with the distance multiplied by
    /// `fitScale(aspect, fov)` (`FR-032`).
    /// An invalid `bbox` leaves the camera as is, like `fitBoundsKeepOrientation`.
    pub fn fitBoundsKeepOrientationAspect(self: *OrbitCamera, bbox: soa.BoundingBox, aspect: f32) void {
        if (!self.frameKeepOrientation(bbox)) return;
        self.scaleFitDistance(aspect);
    }

    /// Multiplies a freshly fitted `distance` by `fitScale(aspect, fov_y_rad)`,
    /// kept within `[min_dist, max_dist]`. A factor of 1.0 changes nothing.
    fn scaleFitDistance(self: *OrbitCamera, aspect: f32) void {
        const k = fitScale(aspect, self.fov_y_rad);
        if (k == 1.0) return;
        self.distance = std.math.clamp(self.distance * k, self.min_dist, self.max_dist);
    }

    /// Orbits the camera around `target` from screen-space pointer deltas in pixels.
    pub fn orbitDrag(self: *OrbitCamera, dx_px: f32, dy_px: f32) void {
        self.clampState();
        if (std.math.isFinite(dx_px)) {
            self.yaw_rad -= dx_px * orbit_rad_per_px;
        }
        if (std.math.isFinite(dy_px)) {
            self.pitch_rad += dy_px * orbit_rad_per_px;
        }
        self.clampState();
    }

    /// Pans `target` parallel to the image plane scaled by `distance` and `viewport_h`.
    pub fn panDrag(self: *OrbitCamera, dx_px: f32, dy_px: f32, viewport_h: f32) void {
        self.clampState();
        const safe_h = if (std.math.isFinite(viewport_h) and viewport_h > 1.0) viewport_h else 1.0;
        const safe_dx = if (std.math.isFinite(dx_px)) dx_px else 0.0;
        const safe_dy = if (std.math.isFinite(dy_px)) dy_px else 0.0;
        if (safe_dx == 0.0 and safe_dy == 0.0) return;

        const world_h = 2.0 * self.distance * @tan(self.fov_y_rad * 0.5);
        const world_per_px = world_h / safe_h;
        const basis = self.basisVectors();

        const move_x = -safe_dx * world_per_px;
        const move_y = safe_dy * world_per_px;

        self.target[0] += basis.right[0] * move_x + basis.up[0] * move_y;
        self.target[1] += basis.right[1] * move_x + basis.up[1] * move_y;
        self.target[2] += basis.right[2] * move_x + basis.up[2] * move_y;
        self.clampState();
    }

    /// Smoothly zooms `distance` by `0.88 ^ wheel_steps` (positive steps zoom in).
    pub fn zoomWheel(self: *OrbitCamera, wheel_steps: f32) void {
        self.clampState();
        if (!std.math.isFinite(wheel_steps) or wheel_steps == 0.0) return;
        const clamped_steps = std.math.clamp(wheel_steps, -100.0, 100.0);
        const scale = std.math.pow(f32, 0.88, clamped_steps);
        if (std.math.isFinite(scale) and scale > 0.0) {
            self.distance *= scale;
        }
        self.clampState();
    }

    /// Returns the world-space camera eye position.
    pub fn eyePosition(self: OrbitCamera) [3]f32 {
        var cam = self;
        cam.clampState();

        const cos_p = @cos(cam.pitch_rad);
        const sin_p = @sin(cam.pitch_rad);
        const sin_y = @sin(cam.yaw_rad);
        const cos_y = @cos(cam.yaw_rad);

        return .{
            cam.target[0] + cam.distance * cos_p * sin_y,
            cam.target[1] + cam.distance * sin_p,
            cam.target[2] + cam.distance * cos_p * cos_y,
        };
    }

    /// Computes orthonormal camera basis vectors (`right`, `up`, `forward`) in world space.
    pub fn basisVectors(self: OrbitCamera) BasisVectors {
        var cam = self;
        cam.clampState();

        const eye = cam.eyePosition();
        const forward = normalize3(.{
            cam.target[0] - eye[0],
            cam.target[1] - eye[1],
            cam.target[2] - eye[2],
        });
        const world_up: [3]f32 = .{ 0.0, 1.0, 0.0 };
        const right = normalize3(cross3(forward, world_up));
        const up = normalize3(cross3(right, forward));
        return .{
            .right = right,
            .up = up,
            .forward = forward,
        };
    }

    /// Builds the column-major Vulkan RH view-projection matrix (`proj[5] = -f`, depth `[0, 1]`).
    pub fn viewProjMatrix(self: OrbitCamera, aspect: f32) [16]f32 {
        var cam = self;
        cam.clampState();

        const safe_aspect = if (std.math.isFinite(aspect) and aspect > 1e-4) aspect else 1.0;
        const eye = cam.eyePosition();
        const basis = cam.basisVectors();
        const r = basis.right;
        const u = basis.up;
        const f = basis.forward;

        const view: [16]f32 = .{
            r[0],          u[0],          -f[0],        0.0,
            r[1],          u[1],          -f[1],        0.0,
            r[2],          u[2],          -f[2],        0.0,
            -dot3(r, eye), -dot3(u, eye), dot3(f, eye), 1.0,
        };

        const near = @max(cam.distance * 0.005, 1e-6);
        const far = @max(cam.distance * 50.0, @max(cam.max_dist * 0.25, near + 1.0));
        const focal = 1.0 / @tan(cam.fov_y_rad * 0.5);
        const inv_nf = 1.0 / (near - far);

        const proj: [16]f32 = .{
            focal / safe_aspect, 0.0,    0.0,                   0.0,
            0.0,                 -focal, 0.0,                   0.0,
            0.0,                 0.0,    far * inv_nf,          -1.0,
            0.0,                 0.0,    (near * far) * inv_nf, 0.0,
        };

        return mulMat4(proj, view);
    }
};

/// Distance factor k(a) for framing a bbox at view `aspect` (width / height)
/// with vertical field of view `fov_y_rad` (`FR-032`, data-model.md 10).
/// Returns 1.0 for aspect >= ~0.9626 at 45 degrees, more than 1.0 for
/// narrower views, and 1.0 for a non-finite or non-positive `aspect`.
///
/// The fits place the camera at `diagonal * 1.35`; the sphere around the bbox
/// (radius `diagonal / 2`) needs `r / sin(theta)` with the horizontal half
/// angle `theta = atan(aspect * tan(fov_y_rad / 2))`, so
/// k = max(1, (0.5 / 1.35) / sin(theta)) (plan Design 1.1).
/// A non-finite or non-positive `fov_y_rad` also gives 1.0.
pub fn fitScale(aspect: f32, fov_y_rad: f32) f32 {
    if (!std.math.isFinite(aspect) or aspect <= 0.0) return 1.0;
    if (!std.math.isFinite(fov_y_rad) or fov_y_rad <= 0.0 or fov_y_rad >= std.math.pi) return 1.0;
    const tan_h = @as(f64, aspect) * @tan(@as(f64, fov_y_rad) * 0.5);
    const sin_h = tan_h / @sqrt(1.0 + tan_h * tan_h);
    const k = (0.5 / 1.35) / sin_h;
    if (!(k > 1.0)) return 1.0;
    if (!std.math.isFinite(k) or k > std.math.floatMax(f32)) return std.math.floatMax(f32);
    return @floatCast(k);
}

const default_cam: OrbitCamera = .{};

fn presetAngles(preset: CameraPreset) struct { yaw_rad: f32, pitch_rad: f32 } {
    return switch (preset) {
        .isometric => .{ .yaw_rad = 0.65, .pitch_rad = 0.45 },
        .front => .{ .yaw_rad = 0.0, .pitch_rad = 0.0 },
        .top => .{ .yaw_rad = 0.0, .pitch_rad = 1.50 },
        .side => .{ .yaw_rad = std.math.pi * 0.5, .pitch_rad = 0.0 },
        // No orientation of its own: the `OrbitCamera` default.
        .fit => .{ .yaw_rad = default_cam.yaw_rad, .pitch_rad = default_cam.pitch_rad },
    };
}

fn dot3(a: [3]f32, b: [3]f32) f32 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

fn cross3(a: [3]f32, b: [3]f32) [3]f32 {
    return .{
        a[1] * b[2] - a[2] * b[1],
        a[2] * b[0] - a[0] * b[2],
        a[0] * b[1] - a[1] * b[0],
    };
}

fn normalize3(v: [3]f32) [3]f32 {
    const len = @sqrt(dot3(v, v));
    if (!std.math.isFinite(len) or len < 1e-8) return .{ 0.0, 0.0, 1.0 };
    const inv = 1.0 / len;
    return .{ v[0] * inv, v[1] * inv, v[2] * inv };
}

fn mulMat4(a: [16]f32, b: [16]f32) [16]f32 {
    var res: [16]f32 = undefined;
    for (0..4) |col| {
        for (0..4) |row| {
            var sum: f32 = 0.0;
            for (0..4) |k| {
                sum += a[k * 4 + row] * b[col * 4 + k];
            }
            res[col * 4 + row] = sum;
        }
    }
    return res;
}

// ---------------------------------------------------------------------------
// Unit tests
// ---------------------------------------------------------------------------

fn mulMat4Vec4(m: [16]f32, v: [4]f32) [4]f32 {
    return .{
        m[0] * v[0] + m[4] * v[1] + m[8] * v[2] + m[12] * v[3],
        m[1] * v[0] + m[5] * v[1] + m[9] * v[2] + m[13] * v[3],
        m[2] * v[0] + m[6] * v[1] + m[10] * v[2] + m[14] * v[3],
        m[3] * v[0] + m[7] * v[1] + m[11] * v[2] + m[15] * v[3],
    };
}

test "OrbitCamera.clampState enforces finite bounds and angle wrapping" {
    var cam: OrbitCamera = .{
        .target = .{ std.math.nan(f32), std.math.inf(f32), -std.math.inf(f32) },
        .distance = -5.0,
        .yaw_rad = 3.5 * std.math.pi,
        .pitch_rad = 10.0,
        .fov_y_rad = 9.0,
        .min_dist = -1.0,
        .max_dist = std.math.nan(f32),
    };
    cam.clampState();

    for (cam.target) |coord| {
        try std.testing.expectEqual(@as(f32, 0.0), coord);
    }
    try std.testing.expect(cam.min_dist > 0.0);
    try std.testing.expect(cam.max_dist >= cam.min_dist);
    try std.testing.expect(cam.distance >= cam.min_dist and cam.distance <= cam.max_dist);
    try std.testing.expect(cam.distance > 0.0);
    try std.testing.expect(cam.yaw_rad >= -std.math.pi and cam.yaw_rad <= std.math.pi);
    try std.testing.expectApproxEqAbs(-0.5 * std.math.pi, cam.yaw_rad, 1e-5);
    try std.testing.expectEqual(@as(f32, 1.50), cam.pitch_rad);
    try std.testing.expectEqual(@as(f32, 1.5), cam.fov_y_rad);

    // Negative yaw wrapping and lower clamps.
    cam.yaw_rad = -3.25 * std.math.pi;
    cam.pitch_rad = -5.0;
    cam.fov_y_rad = 0.01;
    cam.distance = 0.0001;
    cam.clampState();
    try std.testing.expectApproxEqAbs(0.75 * std.math.pi, cam.yaw_rad, 1e-5);
    try std.testing.expectEqual(@as(f32, -1.50), cam.pitch_rad);
    try std.testing.expectEqual(@as(f32, 0.2), cam.fov_y_rad);
    try std.testing.expectEqual(cam.min_dist, cam.distance);

    // NaN angles recover to finite defaults.
    cam.yaw_rad = std.math.nan(f32);
    cam.pitch_rad = std.math.nan(f32);
    cam.fov_y_rad = std.math.nan(f32);
    cam.clampState();
    try std.testing.expectEqual(@as(f32, 0.0), cam.yaw_rad);
    try std.testing.expectEqual(@as(f32, 0.0), cam.pitch_rad);
    try std.testing.expectApproxEqAbs(std.math.degreesToRadians(45.0), cam.fov_y_rad, 1e-6);
}

test "OrbitCamera.fitToBounds and applyPreset configure expected views" {
    var bbox = soa.BoundingBox.empty;
    bbox.include(-1.0, -2.0, -3.0);
    bbox.include(3.0, 2.0, 5.0);

    const center = bbox.center();
    const diag = bbox.diagonal();

    const iso = OrbitCamera.fitToBounds(bbox, .isometric);
    try std.testing.expectEqual(center, iso.target);
    try std.testing.expectApproxEqAbs(diag * 1.35, iso.distance, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.65), iso.yaw_rad, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.45), iso.pitch_rad, 1e-6);
    try std.testing.expectApproxEqAbs(@max(diag * 0.05, 1e-5), iso.min_dist, 1e-6);
    try std.testing.expectApproxEqAbs(@max(diag * 50.0, 10.0), iso.max_dist, 1e-5);

    var cam = iso;
    cam.applyPreset(bbox, .front);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), cam.yaw_rad, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), cam.pitch_rad, 1e-6);
    const front_eye = cam.eyePosition();
    try std.testing.expectApproxEqAbs(center[0], front_eye[0], 1e-5);
    try std.testing.expectApproxEqAbs(center[1], front_eye[1], 1e-5);
    try std.testing.expect(front_eye[2] > center[2]);

    cam.applyPreset(bbox, .top);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), cam.yaw_rad, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 1.50), cam.pitch_rad, 1e-6);
    const top_eye = cam.eyePosition();
    try std.testing.expect(top_eye[1] > center[1]);

    cam.applyPreset(bbox, .side);
    try std.testing.expectApproxEqAbs(@as(f32, std.math.pi * 0.5), cam.yaw_rad, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), cam.pitch_rad, 1e-6);
    const side_eye = cam.eyePosition();
    try std.testing.expect(side_eye[0] > center[0]);
    try std.testing.expectApproxEqAbs(center[1], side_eye[1], 1e-5);
    try std.testing.expectApproxEqAbs(center[2], side_eye[2], 1e-4);
}

test "OrbitCamera.fitBoundsKeepOrientation frames bbox without rotating" {
    var bbox = soa.BoundingBox.empty;
    bbox.include(-1.0, -2.0, -3.0);
    bbox.include(3.0, 2.0, 5.0);
    const diag = bbox.diagonal();

    var cam = OrbitCamera.fitToBounds(bbox, .isometric);
    cam.orbitDrag(-123.0, 57.0);
    cam.zoomWheel(4.0);
    cam.panDrag(40.0, -25.0, 720.0);
    const yaw = cam.yaw_rad;
    const pitch = cam.pitch_rad;
    const fov = cam.fov_y_rad;

    var moved = bbox;
    moved.include(10.0, 4.0, 5.0);
    cam.fitBoundsKeepOrientation(moved);
    // Angles are kept bit-identical (0.0 rad error, SC-001).
    try std.testing.expectEqual(yaw, cam.yaw_rad);
    try std.testing.expectEqual(pitch, cam.pitch_rad);
    try std.testing.expectEqual(fov, cam.fov_y_rad);
    // Same framing as `fitToBounds` for the new bounds.
    const ref = OrbitCamera.fitToBounds(moved, .isometric);
    try std.testing.expectEqual(ref.target, cam.target);
    try std.testing.expectEqual(ref.distance, cam.distance);
    try std.testing.expectEqual(ref.min_dist, cam.min_dist);
    try std.testing.expectEqual(ref.max_dist, cam.max_dist);
    try std.testing.expect(moved.diagonal() > diag);

    // ［等角］ still rotates to the preset.
    cam.applyPreset(moved, .isometric);
    try std.testing.expectApproxEqAbs(@as(f32, 0.65), cam.yaw_rad, 1e-6);

    // An empty bbox changes nothing.
    const before = cam;
    cam.fitBoundsKeepOrientation(soa.BoundingBox.empty);
    try std.testing.expectEqual(before, cam);
}

test "T036: CameraPreset.fit frames the bounds without rotating (FR-016)" {
    var bbox = soa.BoundingBox.empty;
    bbox.include(-1.0, -2.0, -3.0);
    bbox.include(3.0, 2.0, 5.0);

    // `fitToBounds(.fit)` has no orientation of its own: the default one
    // (`clampState` re-wraps the yaw, so not to the bit).
    const default_view: OrbitCamera = .{};
    const fitted = OrbitCamera.fitToBounds(bbox, .fit);
    try std.testing.expectApproxEqAbs(default_view.yaw_rad, fitted.yaw_rad, 1e-6);
    try std.testing.expectApproxEqAbs(default_view.pitch_rad, fitted.pitch_rad, 1e-6);
    try std.testing.expect(camBitsEqual(OrbitCamera.fitToBounds(bbox, .isometric), fitted));

    // `applyPreset(.fit)` is `fitBoundsKeepOrientation`, bit for bit.
    var start: OrbitCamera = .{};
    start.yaw_rad = -2.1;
    start.pitch_rad = 0.7;
    start.fov_y_rad = 1.2;
    start.distance = 42.0;
    var want = start;
    var got = start;
    want.fitBoundsKeepOrientation(bbox);
    got.applyPreset(bbox, .fit);
    try std.testing.expect(camBitsEqual(want, got));
    try std.testing.expectEqual(start.yaw_rad, got.yaw_rad);
    try std.testing.expectEqual(start.pitch_rad, got.pitch_rad);

    // With an aspect: `fitBoundsKeepOrientationAspect`, portrait included.
    for ([_]f32{ 16.0 / 9.0, 9.0 / 16.0 }) |a| {
        want = start;
        got = start;
        want.fitBoundsKeepOrientationAspect(bbox, a);
        got.applyPresetAspect(bbox, .fit, a);
        try std.testing.expect(camBitsEqual(want, got));
    }

    // An invalid bbox leaves the camera as is, also with an aspect.
    got = start;
    got.applyPreset(soa.BoundingBox.empty, .fit);
    try std.testing.expect(camBitsEqual(start, got));
    got.applyPresetAspect(soa.BoundingBox.empty, .fit, 9.0 / 16.0);
    try std.testing.expect(camBitsEqual(start, got));
}

test "OrbitCamera orbitDrag, panDrag, zoomWheel preserve invariants" {
    var bbox = soa.BoundingBox.empty;
    bbox.include(-1.0, -1.0, -1.0);
    bbox.include(1.0, 1.0, 1.0);

    var cam = OrbitCamera.fitToBounds(bbox, .front);
    const start_dist = cam.distance;

    // Orbit wrap & pitch clamp.
    cam.orbitDrag(2000.0, 2000.0);
    try std.testing.expect(cam.yaw_rad >= -std.math.pi and cam.yaw_rad <= std.math.pi);
    try std.testing.expectEqual(@as(f32, 1.50), cam.pitch_rad);

    // Pan shifts target orthogonally in camera plane.
    cam.applyPreset(bbox, .front);
    const old_target = cam.target;
    cam.panDrag(100.0, -50.0, 600.0);
    try std.testing.expect(cam.target[0] < old_target[0]);
    try std.testing.expect(cam.target[1] < old_target[1]);
    try std.testing.expectApproxEqAbs(old_target[2], cam.target[2], 1e-6);

    // Zoom in decreases distance by 0.88^steps; zoom out increases; clamped to [min_dist, max_dist].
    cam.zoomWheel(2.0);
    try std.testing.expectApproxEqAbs(start_dist * 0.88 * 0.88, cam.distance, 1e-4);
    cam.zoomWheel(-2.0);
    try std.testing.expectApproxEqAbs(start_dist, cam.distance, 1e-4);

    cam.zoomWheel(1000.0);
    try std.testing.expectEqual(cam.min_dist, cam.distance);
    cam.zoomWheel(-1000.0);
    try std.testing.expectEqual(cam.max_dist, cam.distance);

    // Non-finite inputs are ignored safely.
    const saved = cam;
    cam.orbitDrag(std.math.nan(f32), std.math.inf(f32));
    cam.panDrag(std.math.nan(f32), 0.0, 0.0);
    cam.zoomWheel(std.math.nan(f32));
    try std.testing.expectEqual(saved.target, cam.target);
    try std.testing.expectEqual(saved.distance, cam.distance);
    try std.testing.expectEqual(saved.yaw_rad, cam.yaw_rad);
    try std.testing.expectEqual(saved.pitch_rad, cam.pitch_rad);
}

test "OrbitCamera basisVectors and viewProjMatrix match Vulkan RH Y-down [0, 1] NDC" {
    var bbox = soa.BoundingBox.empty;
    bbox.include(-1.0, -1.0, -1.0);
    bbox.include(1.0, 1.0, 1.0);

    const cam = OrbitCamera.fitToBounds(bbox, .front);
    const basis = cam.basisVectors();

    // Orthonormal basis check.
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), dot3(basis.right, basis.right), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), dot3(basis.up, basis.up), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), dot3(basis.forward, basis.forward), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), dot3(basis.right, basis.up), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), dot3(basis.right, basis.forward), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), dot3(basis.up, basis.forward), 1e-5);

    const vp = cam.viewProjMatrix(16.0 / 9.0);
    for (vp) |elem| {
        try std.testing.expect(std.math.isFinite(elem));
    }

    // Target projects to clip center (ndc_x = 0, ndc_y = 0, 0 < ndc_z < 1).
    const clip_target = mulMat4Vec4(vp, .{ cam.target[0], cam.target[1], cam.target[2], 1.0 });
    try std.testing.expect(clip_target[3] > 0.0);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), clip_target[0] / clip_target[3], 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), clip_target[1] / clip_target[3], 1e-5);
    const ndc_z = clip_target[2] / clip_target[3];
    try std.testing.expect(ndc_z > 0.0 and ndc_z < 1.0);

    // Point above target (+up) maps to negative NDC Y (Vulkan Y-down).
    const clip_above = mulMat4Vec4(vp, .{
        cam.target[0] + basis.up[0] * 0.5,
        cam.target[1] + basis.up[1] * 0.5,
        cam.target[2] + basis.up[2] * 0.5,
        1.0,
    });
    try std.testing.expect(clip_above[1] / clip_above[3] < 0.0);

    // Degenerate aspect still produces finite matrix.
    const vp_bad_aspect = cam.viewProjMatrix(0.0);
    for (vp_bad_aspect) |elem| {
        try std.testing.expect(std.math.isFinite(elem));
    }
}

const fov_45: f32 = std.math.degreesToRadians(45.0);

fn camBitsEqual(a: OrbitCamera, b: OrbitCamera) bool {
    return std.mem.eql(u8, std.mem.asBytes(&a), std.mem.asBytes(&b));
}

test "T033 fitScale table, monotonic for portrait, 1.0 for wide and invalid aspects" {
    // plan Design 1.1: 0.89 -> 1.07, 0.80 -> 1.18, 0.56 -> 1.64.
    try std.testing.expectApproxEqAbs(@as(f32, 1.07), fitScale(0.89, fov_45), 0.005);
    try std.testing.expectApproxEqAbs(@as(f32, 1.18), fitScale(0.80, fov_45), 0.005);
    try std.testing.expectApproxEqAbs(@as(f32, 1.64), fitScale(0.56, fov_45), 0.005);

    // Exactly 1.0 at and above the threshold (exact boundary 0.962610 at 45 degrees).
    for ([_]f32{ 0.9627, 0.97, 1.0, 1.25, 16.0 / 9.0, 4.0, 1.0e6 }) |a| {
        try std.testing.expectEqual(@as(f32, 1.0), fitScale(a, fov_45));
    }

    // Narrower views need strictly more distance.
    var prev = fitScale(0.96, fov_45);
    try std.testing.expect(prev > 1.0);
    var a: f32 = 0.95;
    while (a > 0.05) : (a -= 0.05) {
        const k = fitScale(a, fov_45);
        try std.testing.expect(std.math.isFinite(k));
        try std.testing.expect(k > prev);
        prev = k;
    }

    // Broken aspects do not crash and keep the current distance.
    const nan = std.math.nan(f32);
    const inf = std.math.inf(f32);
    for ([_]f32{ nan, inf, -inf, 0.0, -0.0, -1.0 }) |bad| {
        try std.testing.expectEqual(@as(f32, 1.0), fitScale(bad, fov_45));
    }
}

test "T033 aspect-aware fits are bit-identical to the current fits for aspect >= 0.9626" {
    var b0 = soa.BoundingBox.empty;
    b0.include(-1.0, -2.0, -3.0);
    b0.include(3.0, 2.0, 5.0);
    const boxes = [_]soa.BoundingBox{
        b0,
        .{ .min = .{ 0.0, 0.0, 0.0 }, .max = .{ 4.0, 1.0, 0.0 } },
        .{ .min = .{ 100.0, -0.25, 7.0 }, .max = .{ 100.5, 0.25, 7.5 } },
        .{ .min = .{ 0.0, 0.0, 0.0 }, .max = .{ 0.0, 0.0, 0.0 } },
    };
    const presets = [_]CameraPreset{ .isometric, .front, .top, .side };
    const aspects = [_]f32{ 0.9627, 1.0, 16.0 / 9.0, 4.0, std.math.nan(f32), 0.0 };

    var start: OrbitCamera = .{};
    start.yaw_rad = -2.1;
    start.pitch_rad = 0.7;
    start.distance = 42.0;

    for (boxes) |bbox| {
        for (aspects) |a| {
            for (presets) |p| {
                try std.testing.expect(camBitsEqual(
                    OrbitCamera.fitToBounds(bbox, p),
                    OrbitCamera.fitToBoundsAspect(bbox, p, a),
                ));
                for ([_]f32{ fov_45, 1.2 }) |fov| {
                    var want = start;
                    want.fov_y_rad = fov;
                    var got = want;
                    want.applyPreset(bbox, p);
                    got.applyPresetAspect(bbox, p, a);
                    try std.testing.expect(camBitsEqual(want, got));
                }
            }
            for ([_]f32{ fov_45, 1.2 }) |fov| {
                var want = start;
                want.fov_y_rad = fov;
                var got = want;
                want.fitBoundsKeepOrientation(bbox);
                got.fitBoundsKeepOrientationAspect(bbox, a);
                try std.testing.expect(camBitsEqual(want, got));
            }
        }
    }
}

test "T033 aspect-aware fits keep zoom limits and leave the camera alone for an invalid bbox" {
    const plate: soa.BoundingBox = .{ .min = .{ 0.0, 0.0, 0.0 }, .max = .{ 4.0, 1.0, 0.0 } };
    for ([_]f32{ 0.2, 0.5, 0.8 }) |a| {
        const base = OrbitCamera.fitToBounds(plate, .front);
        const cam = OrbitCamera.fitToBoundsAspect(plate, .front, a);
        try std.testing.expectEqual(base.min_dist, cam.min_dist);
        try std.testing.expectEqual(base.max_dist, cam.max_dist);
        try std.testing.expectEqual(base.target, cam.target);
        try std.testing.expectEqual(base.yaw_rad, cam.yaw_rad);
        try std.testing.expectEqual(base.pitch_rad, cam.pitch_rad);
        try std.testing.expectEqual(base.fov_y_rad, cam.fov_y_rad);
        try std.testing.expect(cam.distance > base.distance);
        try std.testing.expect(cam.distance <= cam.max_dist);

        var kept: OrbitCamera = .{};
        kept.fitBoundsKeepOrientationAspect(plate, a);
        try std.testing.expectEqual(base.min_dist, kept.min_dist);
        try std.testing.expectEqual(base.max_dist, kept.max_dist);
        try std.testing.expect(kept.distance > base.distance);

        var untouched: OrbitCamera = .{};
        untouched.yaw_rad = 1.234;
        const before = untouched;
        untouched.fitBoundsKeepOrientationAspect(soa.BoundingBox.empty, a);
        try std.testing.expect(camBitsEqual(before, untouched));
    }
}

/// True when the sphere around `bbox` (radius = diagonal / 2) is inside the
/// horizontal and vertical field of view of `cam` at `aspect`.
fn sphereFitsView(cam: OrbitCamera, bbox: soa.BoundingBox, aspect: f32) bool {
    const r = bbox.diagonal() * 0.5;
    const half_v = cam.fov_y_rad * 0.5;
    const half_h = std.math.atan(aspect * @tan(half_v));
    const s = r / cam.distance;
    const eps = 1e-5;
    return s <= @sin(half_h) * (1.0 + eps) and s <= @sin(half_v) * (1.0 + eps);
}

/// True when every corner of `bbox` projects inside NDC x and y `[-1, 1]`.
fn cornersInView(cam: OrbitCamera, bbox: soa.BoundingBox, aspect: f32) bool {
    const vp = cam.viewProjMatrix(aspect);
    for (0..8) |i| {
        const p: [3]f32 = .{
            if (i & 1 != 0) bbox.max[0] else bbox.min[0],
            if (i & 2 != 0) bbox.max[1] else bbox.min[1],
            if (i & 4 != 0) bbox.max[2] else bbox.min[2],
        };
        const clip = mulMat4Vec4(vp, .{ p[0], p[1], p[2], 1.0 });
        if (!(clip[3] > 0.0)) return false;
        if (@abs(clip[0] / clip[3]) > 1.0 or @abs(clip[1] / clip[3]) > 1.0) return false;
    }
    return true;
}

test "T033 wide plate stays inside portrait views from the front (SC-011-12)" {
    const plate: soa.BoundingBox = .{ .min = .{ 0.0, 0.0, 0.0 }, .max = .{ 4.0, 1.0, 0.0 } };
    for ([_]f32{ 0.5, 0.56, 0.6, 0.7, 0.8, 0.89, 0.9, 0.95, 0.96 }) |a| {
        const fitted = OrbitCamera.fitToBoundsAspect(plate, .front, a);
        try std.testing.expect(sphereFitsView(fitted, plate, a));
        try std.testing.expect(cornersInView(fitted, plate, a));

        var preset: OrbitCamera = .{};
        preset.applyPresetAspect(plate, .front, a);
        try std.testing.expect(sphereFitsView(preset, plate, a));
        try std.testing.expect(cornersInView(preset, plate, a));

        var kept = OrbitCamera.fitToBounds(plate, .front);
        kept.distance = 0.5;
        kept.fitBoundsKeepOrientationAspect(plate, a);
        try std.testing.expect(sphereFitsView(kept, plate, a));
        try std.testing.expect(cornersInView(kept, plate, a));
    }
}
