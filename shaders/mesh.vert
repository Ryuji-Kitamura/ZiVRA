#version 450

layout(location = 0) in float in_x;
layout(location = 1) in float in_y;
layout(location = 2) in float in_z;
layout(location = 3) in float in_scalar;
layout(location = 4) in vec3 in_normal;

// 128 bytes. Keep identical to shaders/mesh.frag.
layout(push_constant) uniform PushConstants {
    mat4 mvp;
    vec4 slice_plane;    // (a, b, c, d) for ax + by + cz + d
    vec4 scalar_params;  // (scalar_min, scalar_max, slice_mode, point_size_px)
    vec4 light_params;   // (eye_x, eye_y, eye_z, shading_mode)
    vec4 display_params; // (default_r, default_g, default_b, color_source)
} pc;

layout(location = 0) out float v_norm_scalar;
layout(location = 1) out float v_plane_dist;
layout(location = 2) out vec3 v_world_pos;
layout(location = 3) out vec3 v_world_normal;

void main() {
    vec3 pos = vec3(in_x, in_y, in_z);
    gl_Position = pc.mvp * vec4(pos, 1.0);
    // Only rasterized for POINT_LIST pipelines (DisplayConfig.point_size_px).
    gl_PointSize = max(pc.scalar_params.w, 1.0);

    float denom = max(pc.scalar_params.y - pc.scalar_params.x, 1e-6);
    float norm_s = clamp((in_scalar - pc.scalar_params.x) / denom, 0.0, 1.0);
    float plane_dist = dot(pc.slice_plane.xyz, pos) + pc.slice_plane.w;

    v_norm_scalar = norm_s;
    v_plane_dist = plane_dist;
    v_world_pos = pos;
    v_world_normal = in_normal;
}
