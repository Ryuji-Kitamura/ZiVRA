#version 450

layout(location = 0) in vec2 v_uv;
layout(location = 1) in vec4 v_color;
layout(location = 2) in vec4 v_params; // (half_w_px, half_h_px, radius_px, mode)
layout(location = 3) flat in float v_hairline_px;
layout(location = 4) flat in float v_shadow_blur_px;

layout(set = 0, binding = 0) uniform sampler2D u_glyph_atlas;

layout(location = 0) out vec4 out_color;

// UI primitive modes (`params.w`). Output is straight alpha, blended with
// SRC_ALPHA / ONE_MINUS_SRC_ALPHA.
//
// No mode applies a State Layer. `design_tokens.resolveStyle` already
// composites the State Layer into `StateStyle.container`, so that color is
// drawn as-is (mode 0). Unknown modes fall back to the mode 3 solid path.
const int UI_MODE_SDF_RECT = 0;   // uv in [-1, 1] across the rect.
const int UI_MODE_GLYPH = 1;      // uv = glyph atlas texcoord.
const int UI_MODE_COLORBAR = 2;   // uv in [0, 1] across the rect.
const int UI_MODE_SOLID = 3;      // Flat color, no AA.
const int UI_MODE_AA_STROKE = 4;  // uv.y = 0 left edge, 1 right edge.
const int UI_MODE_HAIRLINE = 5;   // uv in [-1, 1]; inner border ring.
const int UI_MODE_SHADOW = 6;     // uv = px offset from the shape center.

const float MIN_ALPHA = 0.001;
const float MIN_UV_GRADIENT = 1e-6;
const float SQRT2 = 1.41421356;
// Gaussian tail beyond 2 sigma: 0.5 - 0.5 * erf(sqrt(2)).
const float SHADOW_TAIL = 0.02275;

float roundedBoxSdf(vec2 p, vec2 half_ext, float radius) {
    float r = clamp(radius, 0.0, min(half_ext.x, half_ext.y));
    vec2 q = abs(p) - (half_ext - vec2(r));
    return length(max(q, vec2(0.0))) + min(max(q.x, q.y), 0.0) - r;
}

// Edge coverage shared by the filled rect (mode 0) and the hairline ring
// (mode 5), so a ring drawn over a fill on the same rect leaves no fringe.
float edgeCoverage(float d) {
    return 1.0 - smoothstep(-0.75, 0.75, d);
}

// Abramowitz-Stegun 7.1.26 approximation of erf (max error 1.5e-7).
float erfApprox(float x) {
    float ax = abs(x);
    float t = 1.0 / (1.0 + 0.3275911 * ax);
    float poly = t * (0.254829592 + t * (-0.284496736 + t * (1.421413741
        + t * (-1.453152027 + t * 1.061405429))));
    float y = 1.0 - poly * exp(-ax * ax);
    return x < 0.0 ? -y : y;
}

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
    // Derivatives are taken before any branch or discard so that every
    // invocation of the 2x2 quad computes them in uniform control flow.
    float stroke_grad = length(vec2(dFdx(v_uv.y), dFdy(v_uv.y)));

    int mode = int(v_params.w + 0.5);
    if (mode == UI_MODE_SDF_RECT) {
        // Rounded rectangle SDF card/pill/button
        vec2 half_ext = max(v_params.xy, vec2(1.0));
        vec2 local_p = v_uv * half_ext;
        float d = roundedBoxSdf(local_p, half_ext, v_params.z);
        float aa = edgeCoverage(d);
        if (aa <= MIN_ALPHA) discard;
        out_color = vec4(v_color.rgb, v_color.a * aa);
    } else if (mode == UI_MODE_GLYPH) {
        // Dynamic glyph atlas sample (R8_UNORM)
        // Coverage is shaped (gamma 0.72) to thicken thin CJK / ASCII stems.
        float alpha = pow(clamp(texture(u_glyph_atlas, v_uv).r, 0.0, 1.0), 0.72);
        if (alpha <= MIN_ALPHA) discard;
        out_color = vec4(v_color.rgb, v_color.a * alpha);
    } else if (mode == UI_MODE_COLORBAR) {
        // Viridis vertical colorbar gradient with rounded corners
        vec2 half_ext = max(v_params.xy, vec2(1.0));
        vec2 local_p = (v_uv * 2.0 - 1.0) * half_ext;
        float d = roundedBoxSdf(local_p, half_ext, v_params.z);
        float aa = edgeCoverage(d);
        if (aa <= MIN_ALPHA) discard;
        vec3 col = viridis(1.0 - clamp(v_uv.y, 0.0, 1.0));
        out_color = vec4(col, v_color.a * aa);
    } else if (mode == UI_MODE_AA_STROKE) {
        // Anti-aliased vector stroke. The stroke edges lie at uv.y = 0 and 1;
        // params.x is how far (px) the CPU pushed each edge outward beyond
        // the nominal stroke edge (0 = geometry edge is the nominal edge).
        // Fill triangles with constant uv have no gradient and stay solid.
        float coverage = 1.0;
        if (stroke_grad > MIN_UV_GRADIENT) {
            float inflate_px = max(v_params.x, 0.0);
            float d_left = v_uv.y / stroke_grad - inflate_px;
            float d_right = (1.0 - v_uv.y) / stroke_grad - inflate_px;
            coverage = clamp(d_left + 0.5, 0.0, 1.0) + clamp(d_right + 0.5, 0.0, 1.0) - 1.0;
            coverage = clamp(coverage, 0.0, 1.0);
        }
        if (coverage <= MIN_ALPHA) discard;
        out_color = vec4(v_color.rgb, v_color.a * coverage);
    } else if (mode == UI_MODE_HAIRLINE) {
        // Border ring of hairline width just inside the rounded rect edge.
        vec2 half_ext = max(v_params.xy, vec2(1.0));
        vec2 local_p = v_uv * half_ext;
        float d = roundedBoxSdf(local_p, half_ext, v_params.z);
        float ring = edgeCoverage(d) * (1.0 - edgeCoverage(d + v_hairline_px));
        if (ring <= MIN_ALPHA) discard;
        out_color = vec4(v_color.rgb, v_color.a * ring);
    } else if (mode == UI_MODE_SHADOW) {
        // Soft drop shadow: Gaussian falloff (sigma = blur / 2) of the
        // rounded rect distance, rescaled so it reaches 0 at d = blur (the
        // quad edge) instead of stepping there. Blur <= 0.5 px falls back to
        // a crisp edge.
        vec2 half_ext = max(v_params.xy, vec2(1.0));
        float d = roundedBoxSdf(v_uv, half_ext, v_params.z);
        float coverage;
        if (v_shadow_blur_px > 0.5) {
            float sigma = v_shadow_blur_px * 0.5;
            float raw = 0.5 - 0.5 * erfApprox(d / (sigma * SQRT2));
            coverage = max(raw - SHADOW_TAIL, 0.0) / (1.0 - SHADOW_TAIL);
        } else {
            coverage = edgeCoverage(d);
        }
        float alpha = v_color.a * coverage;
        if (alpha <= MIN_ALPHA) discard;
        out_color = vec4(v_color.rgb, alpha);
    } else {
        // UI_MODE_SOLID and unknown modes: smooth solid primitive
        out_color = v_color;
    }
}
