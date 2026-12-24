# ADR-003: Cubic Chunks Architecture Decision

## Status
**Accepted** — Fork voxel_engine to add Y-axis chunk streaming (unlimited world height)

### Implementation status (2026-12-13)
- Phases 1–3 are implemented in `packages/voxel_engine_cubic` (engine suite green, 288 tests):
  cubes are 16³ with unlimited Y (`ChunkSize.legacyWorldHeight = 128` retained only for
  legacy rock tables/height clamps), the mesher streams an 11-cube ring (horizontal
  neighbours plus above/below), and `generateIn(cx, cy, cz, dimension)` slices each cube's
  own 16-row band in world space.
- The fork is published under upstream's name: pubspec `name: voxel_engine`, version
  `0.5.1` (satisfies `voxel_game`/`voxel_scene`'s `^0.5.0-dev` requirement).
- Phase 4 is **complete**: the root `pubspec.yaml` resolves all three packages from
  `packages/`, and every mechanical break is fixed — `_LocalJobs` carries the Y coordinate
  through generation/meshing, `ChunkPos` records grew a `y` field, per-cube streaming keys
  are `(x, y, z)`, and arrival/streaming gates were rewritten for multi-cube columns
  (portal arrival now waits for the destination band — standable cells plus the carved
  pocket — instead of a single column chunk). Suites: engine 288/288, voxel_scene 82/82,
  voxel_game 498/498, root smoke test green; `flutter analyze` reports no errors.

## Context

The `voxel_engine` package (0.5.0-dev) uses a fixed 16×16×128 column format:
- `ChunkSize.sizeY = 128` is hardcoded in `/src/core/grid/chunk_size.dart`
- `ChunkPos = ({int x, int z})` — only X/Z coordinates, no Y
- Chunks are stored as `Map<ChunkPos, Uint8List>` where each volume is 16×16×128 bytes
- The streamer loads/unloads columns based on horizontal distance from player

This means the world has a hard height limit of 128 blocks. Players cannot build above Y=127 or dig below Y=0 (beyond bedrock at Y=0). This conflicts with our requirement for "cubic chunks" — unlimited world height/depth via 3D chunk grid, as seen in the voxel CubicChunks mod.

### What CubicChunks Mod Does (Java Edition)

From the OpenCubicChunks wiki and source analysis:

1. **Column/Cube separation**: The original `Chunk` class becomes a `Column` (container for cubes). Each cube is 16×16×16 with full (x, y, z) coordinates.

2. **Address encoding**: Uses `long` keys to store cube location: `TTTTTTTT YYYYYYYY YYYYYYYY YYYYYYYY` where T=opacity flag, Y=height. This allows ±2 billion block range via int32 coords.

3. **Dynamic vertical loading**: Only loads cubes near the player's current Y-level. Unloads distant ones using LRU eviction (`CubeGC`).

4. **OpacityIndex data structure**: Compressed run-length encoding of opaque/transparent blocks per column. Each segment stores start Y + opacity bit. Enables fast top-block queries without loading all cubes.

5. **Terrain generation**: Generates one cube at a time (16³) rather than full columns. Biome selection based on X/Z only, independent of Y.

6. **PlayerCubeMap**: Replaces vanilla `PlayerChunkMap`. Tracks which cubes/columns each player needs loaded/unloaded.

7. **Custom network packets**: Vanilla uses single byte for height; cubic chunks need custom `PacketCube`, `PacketColumn`, `PacketUnloadCube`, `PacketUnloadColumn`.

### Why Fork Instead of Accept 128-Block Limit?

User explicitly requested cubic chunks as a key differentiator. The 128-block limit would:
- Prevent large builds (skybases, underground megastructures)
- Limit cave exploration depth
- Feel artificially constrained compared to modern voxel expectations
- Require rewriting world gen/rendering later anyway when we add it

Forking now avoids technical debt. The voxel_engine codebase is clean Dart (~6 files reference sizeY), making modification tractable.

## Decision

**Fork `voxel_engine` into a local package (`packages/voxel_engine_cubic/`) and modify it to support 16×16×16 cubic chunks with dynamic Y-axis streaming.**

### Implementation Plan

#### Phase 1: Core Data Structure Changes [M]
1. **Change `ChunkPos`** from `({int x, int z})` to `({int x, int y, int z})`
2. **Update `ChunkSize`**: Remove fixed `sizeY=128`; make chunk volume 16×16×16 = 4096 bytes
3. **Add `ColumnKey`** type: `({int columnX, int columnZ})` for grouping cubes into columns (for heightmap/biome data that spans full Y range)
4. **Update storage maps**: `Map<ChunkPos, Uint8List>` stays, but now indexed by 3D position
5. **Add OpacityIndex** equivalent: Run-length encoded opacity per column for fast surface queries

#### Phase 2: Streaming & Loading [L]
1. **Modify `ChunkStreamer`**: 
   - Track player's current cube position (x, y, z)
   - Load cubes within 3D radius (not just XZ circle)
   - Prioritize cubes near player's Y-level
   - LRU eviction for cubes far in any axis
2. **Add `ColumnManager`**: Manages column-level data (heightmap, biomes, structures) separately from individual cubes
3. **Update meshing**: Mesh per-cube instead of per-column; adjacent face culling across cube boundaries

#### Phase 3: World Generation [M]
1. **Generator interface change**: `generateIn(cx, cy, cz)` instead of `generateIn(cx, cz)`
2. **Biome selection**: Still X/Z-based, but applied per-cube during generation
3. **Ore distribution**: Depth-aware (diamond rare below Y=-60, etc.) — works naturally with unlimited Y
4. **Structure placement**: Structures can span multiple cubes vertically

#### Phase 4: Rendering Integration [M]
1. **Update `voxel_scene`**: Handle per-cube meshes instead of per-column
2. **Region-based drawing**: Group nearby cubes into render regions (like current 2×2 column regions, but 3D)
3. **Frustum culling**: Extend to Y-axis (hide cubes above/below camera view)
4. **LOD**: Distant cubes use simplified meshes or impostors

#### Phase 5: Save/Load & Networking [L]
1. **Save format**: Store cubes independently by (x, y, z); columns store metadata only
2. **Network protocol**: Custom packets for cube load/unload/update (similar to CubicChunks mod's approach)
3. **Edit tracking**: Edits keyed by 3D cube position + local cell index

### Estimated Effort
- Phase 1: 3-4 days
- Phase 2: 5-7 days  
- Phase 3: 3-4 days
- Phase 4: 4-5 days
- Phase 5: 5-7 days
- **Total: ~20-27 dev-days** (XL deliverable)

### Risks & Mitigations

| Risk | Impact | Mitigation |
|------|--------|------------|
| Performance regression from more chunks | High | Aggressive LRU, LOD, region batching |
| Meshing complexity increases | Medium | Reuse existing mesher logic, adapt for 3D neighbors |
| Save file compatibility breaks | Low | New format from start; no migration needed |
| Upstream voxel_engine updates conflict | Medium | Pin to forked version; cherry-pick critical fixes |
| Memory usage grows with unlimited Y | Medium | Configurable max loaded cubes; warn user |

### Alternative Approaches Considered

1. **Accept 128-block limit (Option B)**: Rejected by user. Would require major rework later.
2. **Switch to different engine (Option C)**: No other Dart/Flutter voxel engine supports cubic chunks natively. flutter_scene + voxel_engine is the most mature option.
3. **Patch upstream voxel_engine**: Not feasible — package is maintained externally; our changes are too invasive for PR acceptance. Local fork gives us control.

## Consequences

### Positive
- Unlimited world height/depth (theoretical max: ±2 billion blocks)
- Enables skybases, deep underground bases, infinite cave systems
- Differentiator from vanilla voxel clones
- Cleaner architecture for future features (Nether at arbitrary Y, End islands floating high)

### Negative
- ~20-27 dev-days upfront investment before other content work
- Increased complexity in streaming/meshing/save systems
- Potential performance tuning needed for low-end devices
- Fork maintenance burden (must track upstream bug fixes)

### Neutral
- Save files incompatible with vanilla voxel_engine (acceptable — we're building our own game)
- Network protocol differs from voxel_game example (we'll implement our own anyway)

## References
- [OpenCubicChunks Wiki: How it internally works](https://github.com/OpenCubicChunks/CubicChunks/wiki/How-it-internally-works%3F)
- [voxel_engine source](https://pub.dev/packages/voxel_engine) — `/src/core/grid/chunk_size.dart`, `/src/core/streaming/chunk_streamer.dart`
- [CubicChunks GitHub](https://github.com/OpenCubicChunks/CubicChunks) — Java implementation reference