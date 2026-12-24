# Texture Integration Plan (D16)

## Status: Assets Ready, Rendering Integration Pending

### Completed ✅
- Downloaded Faithful 32x texture pack (1,923 textures at 32×32)
- Copied to `assets/textures/blocks/` and `assets/textures/items/`
- Added CREDITS.md for license attribution
- Updated pubspec.yaml to include texture assets

### Pending 🔲

#### 1. Create Texture Atlas
Combine individual 32×32 PNGs into a single atlas (e.g., 1024×1024 or 2048×2048) for efficient GPU sampling.

**Approach:**
- Use Flutter's `ui.Image` or external tool to pack textures
- Maintain mapping: block_id → UV coordinates in atlas
- Consider mipmapping for distant chunks

**Files needed:**
- `assets/textures/atlas.png` — Packed atlas
- `assets/textures/atlas_mapping.json` — Block ID to UV map

#### 2. Modify Terrain Material
Update `TerrainMaterial` to sample from texture atlas instead of using solid colors.

**Changes needed in voxel_scene fork or custom material:**
- Add texture sampler uniform to shader
- Pass UV coordinates per vertex based on block face
- Handle different faces (top/side/bottom) with different UVs

**Shader modification (`terrain.frag`):**
```glsl
// Sample texture atlas
vec2 uv = vTextureUV; // Per-vertex UV from geometry
vec4 texColor = texture(texAtlas, uv);
albedo *= texColor.rgb;
```

#### 3. Update Geometry Generation
Modify `VoxelChunkView` or mesh generation to include UV coordinates.

**Per-face UV mapping:**
- Each cube face needs 4 vertices with UVs pointing to correct atlas region
- Top/bottom faces may use different textures than sides (e.g., grass)
- Animated textures (water/lava) need frame selection logic

#### 4. Block ID to Texture Mapping
Create mapping from voxel_engine block IDs to texture filenames.

**Example mapping:**
```dart
const blockTextureMap = {
  'stone': 'stones.png',
  'dirt': 'dirt.png',
  'grass_block_top': 'grass_block_top.png',
  'grass_block_side': 'grass_block_side.png',
  // ... etc
};
```

This requires inspecting the voxel_game example's block definitions and matching them to Faithful texture names.

#### 5. Testing & Validation
- Verify textures render correctly at various distances
- Check mipmapping prevents aliasing/shimmering
- Test animated textures (if supported)
- Performance profiling (atlas size vs draw calls)

---

## Estimated Effort
- Atlas creation: 2-3 hours
- Material/shader modification: 4-6 hours  
- Geometry UV generation: 3-4 hours
- Block mapping: 2-3 hours
- Testing/debugging: 3-4 hours

**Total:** ~14-20 hours (M-L deliverable)

---

## Alternative Approach: Per-Block Textures Instead of Atlas

Instead of atlasing, load individual textures as separate `ui.Image` objects and bind them per-material. This avoids atlas packing complexity but increases draw calls.

**Pros:**
- Simpler implementation
- No UV coordinate calculation needed
- Easier to add/replace individual textures

**Cons:**
- More GPU state changes (more draw calls)
- Higher memory usage (many small textures vs one large atlas)
- Potential performance impact on low-end devices

**Recommendation:** Start with per-block approach for simplicity, optimize to atlas later if needed.

---

## Next Steps When Resuming D16

1. Inspect voxel_game example's block definitions (`lib/main.dart` around line 200-400)
2. Create texture loader utility that maps block names to asset paths
3. Fork voxel_scene or create custom TerrainMaterial with texture support
4. Modify mesher to output UV coordinates per face
5. Test with simple case (stone block) before full integration