// Stage 31: the terrain's lit surface, Godot's terrain.gdshader + terrain_light.gdshaderinc.
//
// This is flutter_scene 0.24.3's `flutter_scene_standard.frag` with one change in Surface():
// the mesher writes block tint x face tint x AO into the vertex colour and the two light
// levels into texture_coords_1 (x = sky / 15, y = block / 15), and the shader multiplies in
// the per-block colour variation (VoxelTint) the mesher leaves out; the sky half is scaled by
// `sky_intensity` (1.0 noon, 0.35 night, 0.0 underworld, set once per frame by the game),
// the brighter of the two wins, and the level goes through Godot's fourth-power curve.
// The albedo is multiplied by that light and an `emission_mix` share of the lit albedo is
// added as emission, so a torch-lit wall reads at night when the sun and the ambient are
// almost off. Everything else (the sun with its cascaded shadows, the constant-diffuse
// ambient, the sky-coloured fog) is the engine's own lighting, bound by
// PhysicallyBasedMaterial.bind: that is why the file keeps every declaration and texture
// read of the standard shader (a sampler the compiler strips but the material still binds
// by name would crash the draw).
//
// The bundle compiles this body eight times, as the engine compiles its own: the full and
// the lean lighting tier (FLUTTER_SCENE_LEAN_LIGHTING), by radiance layout
// (FLUTTER_SCENE_RADIANCE_CUBE), by shadows (FLUTTER_SCENE_SKIP_SHADOWS); TerrainMaterial
// picks one per draw. Like the stock shader it never discards: 0.24 cuts a MASK surface
// out in a coverage pre-draw (KL-029).
//
// Compiled by `dart tool/build_shaders.dart` into assets/shaders/terrain.shaderbundle.

// Fragment math defaults to mediump; positions, coordinates, depth, and the
// HDR accumulators opt back into highp (see PRECISION.md in this directory).
// The define lets an include that runs in highp restore the default.
#define FLUTTER_SCENE_DEFAULT_FLOAT_PRECISION mediump
precision mediump float;
precision highp int;

#include <material_varyings.glsl>
in vec3 v_block_light;
#include <normals.glsl>
#include <pbr.glsl>
#include <texture.glsl>
#include <material_engine_lighting.glsl>
#include <material_inputs.glsl>
#include <material_debug.glsl>
#include <material_lighting.glsl>
#include <lod_fade.glsl>

uniform sampler2D base_color_texture;
uniform sampler2D emissive_texture;
uniform sampler2D metallic_roughness_texture;
uniform sampler2D normal_texture;
uniform sampler2D occlusion_texture;

uniform TextureTransforms {
  highp vec4 base_color_transform;
  highp vec4 base_color_rotation;
  highp vec4 metallic_roughness_transform;
  highp vec4 metallic_roughness_rotation;
  highp vec4 normal_transform;
  highp vec4 normal_rotation;
  highp vec4 emissive_transform;
  highp vec4 emissive_rotation;
  highp vec4 occlusion_transform;
  highp vec4 occlusion_rotation;
}
texture_transforms;

// Terrain lighting parameters. std140: four floats = 16 bytes.
uniform TerrainInfo {
  float sky_intensity;
  float emission_mix;
  float gamma_boost;
  float pbr_strength;
}
terrain_info;

// voxel-style non-linear brightness curve per light channel.
float McBrightness(float l) {
  return l / (4.0 - 3.0 * l);
}

// Evaluates smooth colored RGB voxel light from skylight + RGB block light,
// returning total linear light in [out_total] and block-light-only linear
// emission in [out_block_emit] so outdoor directional shadows stay crisp while
// caves, torches, lava, portals, and ship cores glow richly.
void TerrainLightRgb(float sky_raw, vec3 blk_raw, out vec3 out_total, out vec3 out_block_emit) {
  float s = terrain_info.sky_intensity;
  float sky_factor = s >= 0.35 ? mix(0.24, 1.0, (s - 0.35) / 0.65)
                               : s / 0.35 * 0.24;
  // Subtle cool moonlight tint when sky_intensity is low, neutral daylight at noon.
  float day_t = clamp((s - 0.35) / 0.45, 0.0, 1.0);
  vec3 sky_tint = mix(vec3(0.76, 0.84, 1.12), vec3(1.0, 1.0, 0.98), day_t);

  vec3 sky_b = vec3(McBrightness(clamp(sky_raw, 0.0, 1.0)) * sky_factor) * sky_tint;
  vec3 blk_c = clamp(blk_raw, 0.0, 1.0);
  vec3 blk_b = vec3(McBrightness(blk_c.r), McBrightness(blk_c.g), McBrightness(blk_c.b));

  float g = clamp(terrain_info.gamma_boost, 0.0, 1.0);
  vec3 v = min(sky_b + blk_b, vec3(1.0));
  vec3 inv = vec3(1.0) - v;
  v = mix(v, vec3(1.0) - inv * inv * inv * inv, g);
  v = v * 0.96 + vec3(0.03);
  out_total = pow(v, vec3(2.2));

  // Block-light-only curve (drives emission_mix so directional sun shadows outdoors
  // are never washed out while torch/lava/portal/ship light reads vividly at night).
  vec3 bi = vec3(1.0) - blk_b;
  vec3 bv = mix(blk_b, vec3(1.0) - bi * bi * bi * bi, g);
  out_block_emit = pow(bv, vec3(2.2));
}

// The block's colour variation, 0.93 .. 1.07: voxel_engine's ChunkMesher.voxelTint, the
// same hash of the world cell in 32-bit unsigned arithmetic. The mesher no longer bakes it,
// so faces of one block merge into one quad; the cell is the one a tenth of a block behind
// the face, along the normal the mesher gave it (v_normal, not flipped for a back face).
// The cell is found in highp, which v_position carries into the expression.
float VoxelTint() {
  ivec3 c = ivec3(floor(v_position - v_normal * 0.1));
  uint h = (uint(c.x) * 73856093u) ^ (uint(c.y) * 19349663u) ^ (uint(c.z) * 83492791u);
  h ^= h >> 13u;
  h *= 0x5bd1e995u;
  h ^= h >> 15u;
  return 0.93 + float(h % 1000u) / 1000.0 * 0.14;
}

void Surface(inout MaterialInputs material) {
  vec4 vertex_color = mix(vec4(1), v_color, frag_info.vertex_color_weight);
  bool transformed_uvs = texture_transforms.base_color_rotation.w > 0.5;
  // uv1.x carries the exact atlas tile index (0..4095, constant across a quad);
  // uv1.y carries the smoothly interpolated skylight (0..1); v_block_light carries
  // the smoothly interpolated RGB block light (0..1).
  highp float tile_f = floor(GetUV1().x + 0.5);
  float sky_raw = GetUV1().y;
  highp vec2 base_color_uv;
  if (transformed_uvs) {
    base_color_uv = MaterialTextureUv(
        texture_transforms.base_color_transform,
        texture_transforms.base_color_rotation);
  } else {
    // GetUV0() holds exact local block-repeat coordinates [0..su, 0..sv] with
    // zero per-block drift across greedy-merged quads. Wrapping via fract()
    // and clamping epsilon-inside [0, 1) keeps all 32x32 texels strictly equal
    // width and aligned to every block face while preventing neighbor-tile bleed.
    highp vec2 tile_base = vec2(mod(tile_f, 64.0), floor(tile_f / 64.0));
    highp vec2 local_uv = clamp(fract(GetUV0()), vec2(0.0001), vec2(0.9999));
    base_color_uv = (tile_base + local_uv) * (1.0 / 64.0);
  }
  vec4 base_color_srgb = texture(base_color_texture, base_color_uv);
  vec3 light_rgb;
  vec3 block_emit_rgb;
  TerrainLightRgb(sky_raw, v_block_light, light_rgb, block_emit_rgb);
  vec3 base_albedo = SRGBToLinear(base_color_srgb.rgb) * vertex_color.rgb *
                     frag_info.color.rgb * VoxelTint();
  vec3 albedo = base_albedo * light_rgb;
  float alpha = base_color_srgb.a * vertex_color.a * frag_info.color.a;
  // MASK alpha mode renders fully opaque, as the stock shader does: the engine
  // cuts the surface out in the main pass's coverage pre-draw, so this shader
  // never discards (a discard turns off early depth testing and hidden-surface
  // removal for every draw on tiled GPUs, the solid blocks' included).
  if (frag_info.alpha_mode == 1.0) {
    alpha = 1.0;
  }
  material.base_color = vec4(albedo, alpha);

  vec3 normal = GetWorldNormal();
  if (frag_info.has_normal_map > 0.5) {
    highp vec2 normal_uv = transformed_uvs
        ? MaterialTextureUv(
              texture_transforms.normal_transform,
              texture_transforms.normal_rotation)
        : base_color_uv;
    normal = PerturbNormal(normal_texture, normal, v_viewvector,
                           normal_uv, frag_info.normal_scale);
  }
  material.normal = normal;

  // Sample packed Specular/Roughness/Metallic atlas (R=specular, G=roughness,
  // B=metallic) using wrapped base_color_uv so PBR maps tile per block across
  // greedy-merged quads. Matte blocks (dirt, grass, stone, wood, etc.) have
  // R=0, B=0, G=1 so they receive zero sky/sun specular sheen.
  highp vec2 metallic_roughness_uv = transformed_uvs
      ? MaterialTextureUv(
            texture_transforms.metallic_roughness_transform,
            texture_transforms.metallic_roughness_rotation)
      : base_color_uv;
  vec4 metallic_roughness =
      texture(metallic_roughness_texture, metallic_roughness_uv);
  float pbr_w = clamp(terrain_info.pbr_strength, 0.0, 1.0);
  float sampled_spec = metallic_roughness.r;
  float sampled_metal = clamp(metallic_roughness.b * frag_info.metallic_factor, 0.0, 1.0);
  float sampled_rough = clamp(metallic_roughness.g * frag_info.roughness_factor, kMinRoughness, 1.0);
  material.specular = mix(0.0, sampled_spec, pbr_w);
  material.metallic = mix(0.0, sampled_metal, pbr_w);
  material.roughness = mix(1.0, sampled_rough, pbr_w);

  highp vec2 occlusion_uv = transformed_uvs
      ? MaterialTextureUv(
            texture_transforms.occlusion_transform,
            texture_transforms.occlusion_rotation)
      : base_color_uv;
  float occlusion = texture(occlusion_texture, occlusion_uv).r;
  material.occlusion = 1.0 - (1.0 - occlusion) * frag_info.occlusion_strength;

  highp vec2 emissive_uv = transformed_uvs
      ? MaterialTextureUv(
            texture_transforms.emissive_transform,
            texture_transforms.emissive_rotation)
      : base_color_uv;
  // Per-texel HDR emissive (triggers Bloom on lava, glowstone, lamps, portals, cores)
  // plus block-light-only emission_mix (keeps torchlit caves vivid while preserving
  // crisp outdoor directional shadows).
  vec3 tex_emissive = SRGBToLinear(texture(emissive_texture, emissive_uv).rgb) *
                      frag_info.emissive_factor.rgb *
                      frag_info.emissive_factor.a * 2.2;
  material.emissive = tex_emissive + base_albedo * block_emit_rgb * terrain_info.emission_mix;

  PrepareMaterial(material);
}

void main() {
  MaterialInputs material = InitMaterialInputs();
  Surface(material);
  // The surface debug view when one is active, the lit result otherwise, or
  // both selected per pixel for a split. The lighting runs under a uniform
  // branch. EvaluateLighting has one call site on purpose. Every call is
  // inlined, and a second copy of the lighting pushes the shadowed variant past
  // what Apple's M3 and newer GPU compilers can build under fast math.
  vec4 lit = vec4(0.0);
  if (DebugViewNeedsShaded()) {
    lit = EvaluateLighting(material);
  }
  frag_color = DebugViewOutput(material, lit);
  frag_color *= LodFadeOpacity(frag_info.fade);
}
