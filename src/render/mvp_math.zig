//! Camera and MVP math (moved from `src/render/vk_context.zig`
//! in refactor step G4).

const std = @import("std");
const soa = @import("data").soa_mesh;

/// Orbit camera parameters relative to the mesh bounding box center.
pub const CameraParams = struct {
    yaw_rad: f32 = 0.6,
    pitch_rad: f32 = 0.4,
    zoom: f32 = 1.0,
};

/// `vp * M` with `M` sending (0, 0, 0) to `a` and (1, 0, 0) to `b`: the MVP
/// that draws a guide line from the two vertices of `guide_line_buf`.
pub fn guideLineMvp(vp: [16]f32, a: [3]f32, b: [3]f32) [16]f32 {
    var out = translateMvp(vp, a);
    const d = [3]f32{ b[0] - a[0], b[1] - a[1], b[2] - a[2] };
    for (0..4) |r| out[r] = vp[r] * d[0] + vp[4 + r] * d[1] + vp[8 + r] * d[2];
    return out;
}

/// Post-multiplies column-major `vp` by `translate(offset)` (`vp * T(offset)`).
pub fn translateMvp(vp: [16]f32, offset: [3]f32) [16]f32 {
    var out = vp;
    for (0..4) |r| {
        out[12 + r] = vp[r] * offset[0] + vp[4 + r] * offset[1] + vp[8 + r] * offset[2] + vp[12 + r];
    }
    return out;
}

// ---------------------------------------------------------------------------
// Camera / MVP math (Vulkan column-major, Y-flipped, [0, 1] depth)
// ---------------------------------------------------------------------------

/// Distance of the default orbit view (no `orbit_camera`, `zvr view
/// --headless`) of a bounding sphere of `radius` drawn at `width` x `height`
/// (a side-by-side pane's size for a pane), `FR-032` and plan Design 1.1:
/// max(the 010 distance, radius / sin(horizontal half angle)) / zoom. From
/// aspect 0.852 up, `max` returns the 010 distance as it is (same bits).
fn orbitDistance(radius: f32, zoom_in: f32, width: u32, height: u32) f32 {
    const half_fov_y = std.math.degreesToRadians(45.0) * 0.5;
    const zoom = @max(zoom_in, 0.05);
    const base_dist = (radius / @sin(half_fov_y)) * 1.15;
    const aspect: f32 = @as(f32, @floatFromInt(@max(width, 1))) / @as(f32, @floatFromInt(@max(height, 1)));
    const half_fov_x = std.math.atan(aspect * @tan(half_fov_y));
    return @max(base_dist, radius / @sin(half_fov_x)) / zoom;
}

/// Eye of the default orbit view of `bbox` drawn at `width` x `height` (a
/// side-by-side pane's size for a pane).
pub fn buildOrbitEye(bbox: soa.BoundingBox, cam: CameraParams, width: u32, height: u32) [3]f32 {
    const center = bbox.center();
    const ext = bbox.extent();
    const diag = @sqrt(ext[0] * ext[0] + ext[1] * ext[1] + ext[2] * ext[2]);
    const radius = @max(diag * 0.5, 0.5);
    const dist = orbitDistance(radius, cam.zoom, width, height);

    const pitch = std.math.clamp(cam.pitch_rad, -1.5, 1.5);
    const yaw = cam.yaw_rad;

    return .{
        center[0] + dist * @cos(pitch) * @sin(yaw),
        center[1] + dist * @sin(pitch),
        center[2] + dist * @cos(pitch) * @cos(yaw),
    };
}

pub fn buildOrbitMvp(bbox: soa.BoundingBox, cam: CameraParams, width: u32, height: u32) [16]f32 {
    const center = bbox.center();
    const ext = bbox.extent();
    const diag = @sqrt(ext[0] * ext[0] + ext[1] * ext[1] + ext[2] * ext[2]);
    const radius = @max(diag * 0.5, 0.5);

    const fov_y = std.math.degreesToRadians(45.0);
    const dist = orbitDistance(radius, cam.zoom, width, height);

    const eye = buildOrbitEye(bbox, cam, width, height);

    const view = lookAt(eye, center, .{ 0.0, 1.0, 0.0 });
    const aspect: f32 = @as(f32, @floatFromInt(width)) / @as(f32, @floatFromInt(@max(height, 1)));
    const near = @max(dist * 0.01, radius * 0.001);
    const far = dist + radius * 4.0 + 10.0;
    const proj = perspectiveVulkan(fov_y, aspect, near, far);
    return mulMat4(proj, view);
}

pub fn lookAt(eye: [3]f32, target: [3]f32, up: [3]f32) [16]f32 {
    const f = normalize3(.{ target[0] - eye[0], target[1] - eye[1], target[2] - eye[2] });
    const r = normalize3(cross3(f, up));
    const u = cross3(r, f);

    return .{
        r[0],          u[0],          -f[0],        0.0,
        r[1],          u[1],          -f[1],        0.0,
        r[2],          u[2],          -f[2],        0.0,
        -dot3(r, eye), -dot3(u, eye), dot3(f, eye), 1.0,
    };
}

pub fn perspectiveVulkan(fov_y_rad: f32, aspect: f32, near: f32, far: f32) [16]f32 {
    const focal = 1.0 / @tan(fov_y_rad * 0.5);
    const inv_nf = 1.0 / (near - far);
    return .{
        focal / aspect, 0.0,    0.0,                   0.0,
        0.0,            -focal, 0.0,                   0.0,
        0.0,            0.0,    far * inv_nf,          -1.0,
        0.0,            0.0,    (near * far) * inv_nf, 0.0,
    };
}

pub fn mulMat4(a: [16]f32, b: [16]f32) [16]f32 {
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
    if (len < 1e-8) return .{ 0.0, 0.0, 1.0 };
    const inv = 1.0 / len;
    return .{ v[0] * inv, v[1] * inv, v[2] * inv };
}

// ---------------------------------------------------------------------------
// Unit tests
// ---------------------------------------------------------------------------
