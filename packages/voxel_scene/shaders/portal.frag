// Screen-space projected portal fragment shader.
// Projects each fragment's exact world-space position (v_position) through the
// main camera's view-projection matrix per pixel so portal views have zero
// perspective warping or close-up steep-angle distortion.
//
// Compiled by `dart tool/build_shaders.dart` into assets/shaders/terrain.shaderbundle.

#define FLUTTER_SCENE_DEFAULT_FLOAT_PRECISION mediump
precision mediump float;
precision highp int;

uniform FragInfo {
  vec4 color;
  float vertex_color_weight;
  float fade;
  float display_referred;
}
frag_info;

#include <lod_fade.glsl>

uniform sampler2D base_color_texture;

uniform TextureTransform {
  highp vec4 uv_transform;
  highp vec4 uv_rotation;
}
texture_transform;

uniform PortalInfo {
  highp mat4 view_projection;
}
portal_info;

#include <material_varyings.glsl>
#include <material_inputs.glsl>
#include <material_debug.glsl>
#include <fog.glsl>

void main() {
  // Keep UnlitMaterial's standard uniform blocks live so super.bind() slots
  // are never stripped by the shader optimizer (1e-7 is < 1/10M of an 8-bit step).
  highp vec2 keep_uv = MaterialTextureUv(texture_transform.uv_transform,
                                         texture_transform.uv_rotation);
  highp vec4 clip = portal_info.view_projection * vec4(v_position, 1.0);
  highp vec2 ndc = clip.xy / max(clip.w, 1e-5);
  highp vec2 uv = vec2(ndc.x * 0.5 + 0.5, 0.5 - ndc.y * 0.5) + keep_uv * 1e-7;
  vec4 base = texture(base_color_texture, clamp(uv, vec2(0.0), vec2(1.0)));
  vec4 vertex_color = mix(vec4(1.0), v_color, frag_info.vertex_color_weight);
  vec3 rgb = base.rgb * vertex_color.rgb * frag_info.color.rgb;
  float alpha = base.a * vertex_color.a * frag_info.color.a;
  // Portal RenderTexture is already tone-mapped and display-referred.
  vec4 shaded = vec4(rgb, 1.0) * alpha;
  shaded.rgb += fog.color.rgb * 1e-7 + vec3((frag_info.fade + frag_info.display_referred) * 1e-7);
  frag_color = shaded;
}
