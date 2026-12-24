# Cubic Chunks Migration Guide

## Status: Phase 1 In Progress (Core Data Structures)

This document tracks all changes needed to migrate from voxel_engine's fixed 128-block column format to cubic chunks (16×16×16 with unlimited Y).

**Reference:** ADR-003, OpenCubicChunks mod architecture

---

## Completed Changes

### ✅ ChunkSize (`lib/src/core/grid/chunk_size.dart`)
- Changed from 16×16×128 to 16×16×16 cubes
- Added `shiftY`, `maskY`, `sizeY` for 3D indexing
- Volume reduced from 32768 to 4096 bytes
- Added legacy compatibility helpers (`decomposeY`, `composeY`)

### ✅ ChunkPos Type (`lib/src/core/streaming/chunk_streamer.dart`)
- Changed from `({int x, int z})` to `({int x, int y, int z})`
- Added `ColumnKey = ({int columnX, int columnZ})` for metadata spanning full Y range

---

## Pending Changes (Phase 1 Continuation)

### 🔲 chunk_streamer.dart — Ring Offsets & Helper Functions

**Line 69-77:** Update ring offsets to include Y=0:
```dart
// OLD:
(x: 0, z: 0), (x: -1, z: 0), ... // 8 horizontal neighbors only

// NEW: Add vertical neighbors for meshing
static const ring = <ChunkPos>[
  (x: 0, y: 0, z: 0),
  (x: -1, y: 0, z: 0), (x: 1, y: 0, z: 0),
  (x: 0, y: 0, z: -1), (x: 0, y: 0, z: 1),
  (x: -1, y: 0, z: -1), (x: 1, y: 0, z: -1),
  (x: -1, y: 0, z: 1), (x: 1, y: 0, z: 1),
  // Vertical neighbors for face culling across cube boundaries
  (x: 0, y: -1, z: 0), (x: 0, y: 1, z: 0),
];
```

**Line 84:** Update `chunkOfXZ` to return 3D position:
```dart
// OLD:
static ChunkPos chunkOfXZ(int x, int z) => (x: x >> ChunkSize.shiftX, z: z >> ChunkSize.shiftZ);

// NEW:
static ChunkPos chunkOfXYZ(int x, int y, int z) => (
  x: x >> ChunkSize.shiftX,
  y: y >> ChunkSize.shiftY,
  z: z >> ChunkSize.shiftZ,
);

/// Legacy helper for horizontal-only lookups (assumes Y=0 layer).
static ChunkPos chunkOfXZ(int x, int z) => (x: x >> ChunkSize.shiftX, y: 0, z: z >> ChunkSize.shiftZ);
```

**Line 138, 212, 476:** Update center sentinel values:
```dart
// OLD:
ChunkPos _center = (x: 999999, z: 999999);

// NEW:
ChunkPos _center = (x: 999999, y: 999999, z: 999999);
```

**Lines 237, 287, 320, 322, 328, 419, 424-426:** All ChunkPos constructions need Y coordinate added. Most should use `y: 0` initially, then be updated as streaming logic evolves.

### 🔲 Storage Maps

All `Map<ChunkPos, Uint8List>` instances now key by 3D position. This affects:
- `_chunks` (line ~109)
- `_edits` (line ~142)
- `_meshed` set (line ~129)
- `_pending` list (line ~130)

**Key encoding:** Need a `keyOf(x, y, z)` function that combines three ints into one for map keys. Consider using bit packing or record-based equality (Dart records support structural equality).

### 🔲 Meshing Integration

The mesher currently assumes 16×16×128 columns. For cubic chunks:
- Each cube meshes independently (4096 bytes vs 32768)
- Face culling must check adjacent cubes in all 6 directions (not just 4 horizontal + top/bottom of column)
- Light propagation needs to cross cube boundaries vertically

**Files affected:**
- `lib/src/core/mesh/chunk_mesher.dart` (14 references to sizeY)
- `lib/src/core/occlusion/chunk_visibility.dart`

### 🔲 World Generation

Generator interface changes from `generateIn(cx, cz)` to `generateIn(cx, cy, cz)`:

**Files affected:**
- `lib/src/worldgen/spec/spec_generator.dart` (8 references to sizeY)
- `lib/src/worldgen/core/chunk_writer.dart` (3 references)
- All custom generators in user code

Biome selection remains X/Z-based, but applied per-cube during generation. Ore distribution becomes naturally depth-aware.

### 🔲 Streaming Logic

Current streamer loads/unloads based on horizontal distance only. New logic:

1. Track player's current cube position (x, y, z)
2. Load cubes within 3D radius (spherical or cubic)
3. Prioritize cubes near player's Y-level
4. LRU eviction for cubes far in any axis
5. ColumnManager for metadata (heightmap, biomes) separate from individual cubes

**New classes needed:**
- `ColumnManager`: Manages column-level data
- `OpacityIndex`: Run-length encoded opacity per column (from CubicChunks mod)
- Updated `ChunkStreamer` with 3D streaming

### 🔲 Rendering Integration (voxel_scene)

Per-cube meshes instead of per-column:
- Region-based drawing grouped in 3D (not just 2×2 horizontal)
- Frustum culling extended to Y-axis
- LOD for distant cubes

**Note:** voxel_scene is a separate package; may need its own fork or updates.

### 🔲 Save/Load & Networking

Save format stores cubes independently by (x, y, z); columns store metadata only.

Network protocol needs custom packets:
- `PacketCube` (load/unload/update single cube)
- `PacketColumn` (metadata sync)
- Similar to CubicChunks mod's approach

**Files affected:**
- `lib/src/core/persistence/edit_delta_codec.dart`
- Network layer in `lib/src/net/`

---

## Testing Strategy

1. **Unit tests:** Update existing tests for new ChunkPos signature
2. **Integration test:** Generate world, verify cubes load/unload correctly at different Y levels
3. **Performance test:** Measure memory usage with unlimited Y vs old 128-block limit
4. **Visual QA:** Verify rendering works at extreme heights (Y=1000+, Y=-500)

---

## Estimated Remaining Effort

- Phase 1 completion (core data structures): 2-3 days
- Phase 2 (streaming & loading): 5-7 days
- Phase 3 (world generation): 3-4 days
- Phase 4 (rendering integration): 4-5 days
- Phase 5 (save/network): 5-7 days

**Total remaining:** ~19-26 dev-days (matches ADR-003 estimate)

---

## Risks During Migration

| Risk | Mitigation |
|------|------------|
| Compilation breaks from type changes | Incremental commits; keep legacy helpers |
| Performance regression | Profile early; aggressive LRU; LOD |
| Meshing complexity | Reuse existing mesher logic; adapt for 3D neighbors |
| Upstream conflicts | Pin to fork; cherry-pick critical fixes only |

---

## Next Steps

1. Complete chunk_streamer.dart updates (ring offsets, helper functions)
2. Update all ChunkPos constructions across codebase
3. Implement OpacityIndex data structure
4. Create ColumnManager class
5. Update mesher for per-cube processing
6. Test basic cube generation/loading
7. Commit Phase 1 completion