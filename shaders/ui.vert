#version 450

layout(location = 0) in vec2 in_pos_px;
layout(location = 1) in vec2 in_uv;
layout(location = 2) in vec4 in_color;
layout(location = 3) in vec4 in_params; // (half_w_px, half_h_px, radius_px, mode)

layout(push_constant) uniform UiPushConstants {
    vec2 screen_size;
    float hairline_px; // Border width for mode 5 (<= 0 selects 1.0 px).
    float _pad;
} pc;

layout(location = 0) out vec2 v_uv;
layout(location = 1) out vec4 v_color;
layout(location = 2) out vec4 v_params;
layout(location = 3) flat out float v_hairline_px;
layout(location = 4) flat out float v_shadow_blur_px;

const float UI_MODE_SHADOW = 6.0;
const float DEFAULT_HAIRLINE_PX = 1.0;
const float MAX_SHADOW_BLUR_PX = 256.0;

void main() {
    vec2 safe_screen = max(pc.screen_size, vec2(1.0));
    vec2 ndc = (in_pos_px / safe_screen) * 2.0 - 1.0;
    gl_Position = vec4(ndc.x, ndc.y, 0.0, 1.0);
    v_uv = in_uv;
    v_color = in_color;
    v_params = in_params;

    v_hairline_px = pc.hairline_px > 0.0 ? pc.hairline_px : DEFAULT_HAIRLINE_PX;

    // Mode 6 quads are the shadow shape grown by blur_px on every side, with
    // uv holding the pixel offset from the shape center, so every corner
    // carries |uv| = half_ext + blur_px and the blur is recovered here.
    float blur = 0.0;
    if (abs(in_params.w - UI_MODE_SHADOW) < 0.5) {
        vec2 margin = abs(in_uv) - max(in_params.xy, vec2(1.0));
        blur = clamp(max(margin.x, margin.y), 0.0, MAX_SHADOW_BLUR_PX);
    }
    v_shadow_blur_px = blur;
}
