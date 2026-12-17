#version 450

layout(location = 0) in float v_norm_scalar;
layout(location = 1) in float v_plane_dist;
layout(location = 2) in vec3 v_world_pos;
layout(location = 3) in vec3 v_world_normal;

// 128 bytes. Keep identical to shaders/mesh.vert.
layout(push_constant) uniform PushConstants {
    mat4 mvp;
    vec4 slice_plane;    // (a, b, c, d) for ax + by + cz + d
    vec4 scalar_params;  // (scalar_min, scalar_max, slice_mode, point_size_px)
    vec4 light_params;   // (eye_x, eye_y, eye_z, shading_mode)
    vec4 display_params; // (default_r, default_g, default_b, color_source)
} pc;

layout(location = 0) out vec4 out_color;

// shading_mode (light_params.w). 0 and 1 keep the meaning of the former
// is_point_cloud flag.
const int SHADING_LIT_SURFACE = 0;  // Two-sided lit triangles.
const int SHADING_LIT_SPHERE = 1;   // Lit sphere impostor points.
const int SHADING_UNLIT_LINE = 2;   // Flat lines, no lighting attenuation.
const int SHADING_UNLIT_POINT = 3;  // Flat particle discs.

// display_params.w packs color source and opacity while keeping PushConstants
// strictly at 128 bytes and 100% backward-compatible with legacy 0.0 / 1.0:
//   w <  0.0 : Viridis scalar colormap, alpha = clamp(-w, 0.05, 1.0)
//   w == 0.0 : Legacy Viridis scalar colormap, alpha = 1.0
//   w >  0.0 : Solid / Tint RGB (display_params.rgb), alpha = clamp(w, 0.05, 1.0)

// 5-stop piecewise Viridis scientific colormap for t in [0, 1].
vec3 viridis(float t) {
    const vec3 c0 = vec3(0.2670, 0.0049, 0.3294);
    const vec3 c1 = vec3(0.2297, 0.3224, 0.5457);
    const vec3 c2 = vec3(0.1276, 0.5669, 0.5506);
    const vec3 c3 = vec3(0.3692, 0.7889, 0.3829);
    const vec3 c4 = vec3(0.9932, 0.9062, 0.1439);

    float x = clamp(t, 0.0, 1.0) * 4.0;
    if (x < 1.0) return mix(c0, c1, x);
    if (x < 2.0) return mix(c1, c2, x - 1.0);
    if (x < 3.0) return mix(c2, c3, x - 2.0);
    return mix(c3, c4, x - 3.0);
}

void main() {
    if (pc.scalar_params.z > 0.5 && v_plane_dist < 0.0) {
        discard;
    }

    bool use_solid = pc.display_params.w > 0.0;
    float out_alpha = (pc.display_params.w == 0.0)
        ? 1.0
        : clamp(abs(pc.display_params.w), 0.05, 1.0);
    vec3 albedo = use_solid
        ? clamp(pc.display_params.rgb, 0.0, 1.0)
        : viridis(v_norm_scalar);
    vec3 color;

    int shading_mode = int(pc.light_params.w + 0.5);
    if (shading_mode == SHADING_UNLIT_LINE) {
        // Lines carry no usable normal; the base color is shown unattenuated.
        color = albedo;
    } else if (shading_mode == SHADING_UNLIT_POINT) {
        // Flat particle disc in the exact base color. Edges are cut by
        // discard because the mesh pipelines do not blend.
        vec2 xy = gl_PointCoord * 2.0 - 1.0;
        if (dot(xy, xy) > 1.0) {
            discard;
        }
        color = albedo;
    } else if (shading_mode == SHADING_LIT_SPHERE) {
        // Point cloud anti-aliased sphere impostor
        vec2 xy = gl_PointCoord * 2.0 - 1.0;
        float r2 = dot(xy, xy);
        if (r2 > 1.0) {
            discard;
        }
        float z = sqrt(max(1.0 - r2, 0.0));
        vec3 N = vec3(xy.x, -xy.y, z);
        vec3 L = normalize(vec3(0.45, 0.75, 0.50));
        vec3 V = vec3(0.0, 0.0, 1.0);
        vec3 H = normalize(L + V);

        float hemi = 0.5 + 0.5 * N.y;
        vec3 ambient = mix(vec3(0.20, 0.22, 0.26), vec3(0.38, 0.42, 0.48), hemi) * albedo;
        float diff = max(dot(N, L), 0.0);
        float spec = pow(max(dot(N, H), 0.0), 28.0) * 0.20;
        // Soft silhouette AA darkening near sphere rim
        float rim_aa = 1.0 - smoothstep(0.84, 1.0, r2) * 0.28;
        color = (ambient + albedo * diff * 0.78 + vec3(spec)) * rim_aa;
    } else {
        // SHADING_LIT_SURFACE and unknown modes: two-sided triangle lighting
        vec3 to_eye = pc.light_params.xyz - v_world_pos;
        float eye_len = length(to_eye);
        vec3 V = eye_len > 1e-6 ? (to_eye / eye_len) : vec3(0.0, 0.0, 1.0);

        float n_len = length(v_world_normal);
        vec3 raw_n = n_len > 1e-6 ? (v_world_normal / n_len) : vec3(0.0, 0.0, 1.0);
        vec3 N = faceforward(raw_n, -V, raw_n);

        float hemi = 0.5 + 0.5 * N.y;
        vec3 ambient = mix(vec3(0.18, 0.20, 0.24), vec3(0.38, 0.42, 0.48), hemi) * albedo;

        vec3 L_key = normalize(vec3(0.55, 0.80, 0.45));
        float ndotl_key = max(dot(N, L_key), 0.0);
        vec3 key_diff = vec3(0.76, 0.74, 0.70) * ndotl_key * albedo;

        vec3 L_fill = normalize(vec3(-0.65, 0.25, -0.55));
        float ndotl_fill = max(dot(N, L_fill), 0.0);
        vec3 fill_diff = vec3(0.20, 0.26, 0.34) * ndotl_fill * albedo;

        vec3 H = normalize(L_key + V);
        float spec = pow(max(dot(N, H), 0.0), 32.0) * 0.16;

        color = ambient + key_diff + fill_diff + vec3(spec);
    }

    if (pc.scalar_params.z > 0.5 && abs(v_plane_dist) < 0.03) {
        float highlight = 1.0 - smoothstep(0.0, 0.03, abs(v_plane_dist));
        color = mix(color, vec3(1.0, 0.96, 0.72), highlight * 0.75);
    }

    out_color = vec4(clamp(color, 0.0, 1.0), out_alpha);
}
