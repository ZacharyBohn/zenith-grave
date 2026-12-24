# ADR-004 — Level-of-detail for distant terrain

## Status

Accepted (2026-12-13). Decides the approach flagged in PROJECT.md → LoD Optimization ("decide: impostor meshes vs. downscaled voxel chunks").

## Decision

**Downsampled proxy voxel meshes per distance ring.** Chunks beyond the
active load radius are replaced by cheap proxies built from the same
`SpecGenerator` that generated them, at coarser resolution:

- Ring `R+1 … R+2`: **2× downscale** (one proxy block per 2×2×2 cells).
- Ring `R+3 … R+4`: **4× downscale** (one proxy block per 4×4×4 cells).
- Beyond R+4: nothing rendered — fog/sky hides the boundary.

Each proxy cell keeps one representative block id plus a baked sky-light
intensity sampled from the generator's height field, so proxies are lit and
coloured like the real terrain without running the light engine on them.

Proxies are built on the existing worker pool under `frameBudgetUsec`, at
most one band per frame, lowest ring first. When a proxy chunk is replaced by
its real chunk (as streaming loads it), the swap is a mesh replace — no
crossfade; proxies carry a skirt at their border to hide cracks against
neighbouring LODs.

## Why not impostor billboards / screen-space quads

- Shape fidelity: the game's selling point is readable voxel silhouettes on
  every face of a cube planet and over generated hills. Camera-facing
  impostors pop and shear at glancing angles; downscaled voxels never do.
- Integration: proxies reuse `ChunkMesher` output paths (same atlas, same
  lighting constants), so no second render pipeline or shader variant exists.
- Memory: a 2× proxy of one chunk is 1/8 the cells and typically far fewer
  distinct blocks; measured against full-res meshes this is a large win with
  zero new asset formats.

## Rejected alternative: per-chunk full mip chain for all geometry

Uniformly meshing every visible chunk at reduced LOD regardless of distance
costs more mesh time near the player, where full detail already fits budget,
and complicates edit propagation (an edit must invalidate three resolutions).

## Settings

`GameSettings.lodEnabled` (default true) and `lodRings` (2× bands count,
default 4) in the settings store; the Terrain Playground's perf probe reads
them to report frame-time deltas with LOD on/off.
