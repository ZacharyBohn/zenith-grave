# Changelog

## 0.5.0-dev

**Breaking**

- **On `flutter_scene` 0.24.3, pinned exactly** (KL-027): a game that names
  `flutter_scene` itself moves with it. The terrain bundle is rebuilt against 0.24.3's
  shaders; a bundle from 0.4.0-dev reads the engine's uniforms wrong under 0.24.
- `MirroredCamera.primitive` and `primitiveNode` take `shadowCastingMode:` (a
  `ShadowCastingMode`, `on` by default) in place of `castsShadows:`, which flutter_scene
  deprecated.
- `GpuPacedScene.dispose` also disposes the scene (`Scene.dispose`, new in
  flutter_scene 0.24.2), so its render targets go with it; a render after it throws.

- **`TerrainGeometry` is an `UnskinnedGeometry`** on flutter_scene's public path for a
  packed vertex: `setVertexLayout`, `uploadVertexStreams` and `setDepthOnlyVertex`. The
  engine binds its own `FrameInfo` once per shader, where the terrain bound one a draw,
  and the file imports nothing under `flutter_scene/src/`.
- The terrain's three shaders are re-derived from 0.24.3's stock ones, each with its one
  change reapplied: the engine's 112-byte `FrameInfo` (depth bias toward the viewer,
  layer and slope offsets), unit normals, mediump by default, the debug-view hook (inert
  unless flutter_scene's `debug_views` is on).
- The terrain draws with 0.24's lean lighting tier whenever the engine's own materials
  would: `terrain.frag` is compiled eight times, full and lean, 2D and cube radiance,
  with and without shadows (`TerrainMaterial.entries`), and `TerrainMaterial` picks the
  one for the draw. The lean twin compiles out the irradiance field, rect area lights,
  environment cross-fade, parallax box and screen-space occlusion, which size the
  register allocation even unused: on mobile GPUs the full program spills (flutter_scene
  measured 1.5–1.8× faster frames on a Mali-G57). With shadows off (`ShadowSpec.off`)
  the twin without the shadow sampling draws, roughly half the program. The bundle grows
  from 0.33 to 0.82 MB compressed.
- The terrain's fragment shader no longer discards (KL-029). A `discard` anywhere in a
  shader can turn off early depth testing and hidden-surface removal on a tiled GPU
  (Apple's, Adreno, Mali), so every solid block paid for the masked branch whether it
  ran or not. A material in `AlphaMode.mask` renders opaque, as flutter_scene 0.24's own
  shader does: the engine cuts it out in the main pass's coverage pre-draw and its
  shadows through the masked depth shaders.
- **The view hides the terrain sight cannot reach (OC3).** `VoxelChunkView` keeps each
  chunk's `ChunkVisibility` and adds `cull(eye)`: it runs `voxel_engine`'s
  `SectionOcclusion` from the eye's section when the eye entered another section or a
  chunk came, changed or left, and puts each region whose chunks were all out of reach
  on no layer (`Node.layers` 0, the region node and its surfaces), the others on
  `kRenderLayerDefault`. A hidden region skips the colour and depth passes but still
  casts its shadow, and the static shadow cache never notices: `visible`,
  `shadowCastingMode` and `shadowStatic` are never touched. A region built after a cull
  takes its result; before the first cull every region draws. Above ground the sky's air
  reaches every column, so only a camera underground hides anything.
- **`VoxelChunkView` holds regions of two sizes (SR2).** A new argument,
  `settledRegionChunks` (4 by default, asserted a multiple of `regionChunks` and under the
  packed vertex's 256 m), names the size a quiet area will settle into. Each region now
  carries its size, so its box, the chunks `cull` checks for it and its key in the view's
  map come from the region, not the view: a 2 × 2 and a 4 × 4 at one corner never collide,
  and a 4 × 4 shows when any of its 16 chunks is reached. Nothing settles yet; the view
  draws exactly as before.
- **Quiet areas of the terrain draw as 4 × 4 regions (SR3).** `VoxelChunkView` settles a
  4 × 4 once its 16 chunks all have a mesh, none came, changed or left for `settleAfter`
  (new, 2 s by default), none of its 2 × 2s waits for `rebuild`, and none lies within
  `settleClear` chunks (new, 2 by default) of the `near` that `rebuild` is given. Settling
  is optional work done in steps after the 2 × 2s, each only when its cost, predicted
  from two rates the view measures (copy and upload, a vertex), fits what they left of
  the budget. Each rate is the samples' microseconds over their vertices, older samples
  fading, so a small upload's fixed cost does not price a large part at its own rate
  per vertex (a 128-vertex upload at 17 µs once priced a 65,536-vertex part at
  ~12.6 ms, which uploads in ~0.2 ms, and since a settle is never forced nothing
  measured it again). A settle runs never as a frame's forced first build, one 4 × 4 at a time, dropped when
  one of its chunks changes or the clear zone reaches it. A settled 4 × 4 draws each lit
  surface in parts of at most 65,536 vertices (`PackedSurface.maxPartVertices`), so a
  part uploads within the budget and keeps 16-bit indices. A change in a settled 4 × 4,
  or the clear zone reaching it, splits it: its four 2 × 2s are rebuilt while it stays
  drawn, and replace it in the `rebuild` that built the last, so no frame draws both or
  neither. `pendingRegions` counts a split's 2 × 2s and never a settle.
  `settledRegionChunks` equal to `regionChunks` settles nothing. The test-only
  `placeSettled` is gone; `settleStepLimit` (`@visibleForTesting`) stops a settle
  between two steps.
- `GpuPacedScene` turns flutter_scene's own GPU pacing off (`maxGpuFramesInFlight` 0,
  `gpuFramesInFlight`): `ScenePacer` paces, and every frame it renders is counted.
  `warmUp` takes and forwards `sliceBudget` and `allShadingTiers`.

- **`PulseEffects` (new, AL2): a flash of colour over the world.** `add(at, color,
  radius)` raises a see-through sphere of `0xRRGGBB` that grows from 1 m across to a
  radius of `radius` and fades from alpha 0.55 to nothing in 0.35 s, easing out as a
  cubic (`scaleAt`, `alphaAt`). A pool of `capacity` spheres (16 by default) shares one
  geometry, each with its own unlit, blended material and no shadow; a full pool drops
  the oldest, and a frame's `advance` allocates nothing. Without its `node` it keeps its
  state and draws nothing.

## 0.4.0-dev

**Breaking**

- None: every change here is new API.

- `GpuPacedScene` (new): a `ResizeSafeScene` that, when `paced` (the default), shows a
  frame only once the GPU has finished it, so no Flutter frame waits on the 3D render.
  On Metal such a wait lets later frames overwrite the glyph bytes the held one copies,
  and text over the scene turns to noise under load. The scene shows one frame late and
  renders only when its last frame is finished; `rendered` and `shown` count both.
  `renderFrame` is the render itself, for a subclass to measure; `warmUp` is never
  paced. `ScenePacer` (new) is the holding back, pure: a test hands it the GPU's
  submission ids.

- A dimension's own sky and a haze (VA-Ze). `StillSky` (new): zenith, horizon, ground and
  ambient colours (`0xRRGGBB`), its ambient's energy and its sky light, no sun;
  `SkyLook.still` (new) is how it looks, and `SkyLook.ground` (new) the colour below the
  horizon. `Haze` (new): an exponential fog from the eye of one colour and density, darkening
  with the sky light when it `followsSky` (water at night); `applyTo(fog, skyLight)`.
  `DayNightSky.update` takes `still:` and `haze:`; a still sky coming or going rebuilds the
  ambient at once, and the fog goes back to the linear distance band when the haze goes.

- `VoxelModelMesh.flash()` (new): the white a model turns for a moment when it is hit,
  unlit, one material for every model. `VoxelModelMesh.tinted(rgba)` (new): the shared
  material multiplied by a tint, see-through (the translucent pass, no shadow) when its
  alpha is under 1; one material a tint, so the models in it still batch. White and whole
  is `material()` itself. A ghost's see-through and a death's fade in voxel_game ride on it
  (VA14, `KL-015`).
- `DebrisParticles` (new): chips and embers, small spinning squares of a colour thrown out
  of a point that fall and are gone in 0.6 s, all in one of flutter_scene's
  `ParticleSystem`s, so every chip is one draw. `burst(at, color, count:, speed:)` throws
  them from anywhere; a full pool throws what fits.

- `DayNightSky.update` takes the weather (VA9): `overcast` (0..1) greys the sky, dims the
  sun, the ambient and the sky light it returns, and pulls the fog's end in; `flash` (0..1)
  lights all of it white for a lightning bolt. The numbers are `SkyLook.at` (new), pure, so
  they are checked with no GPU. A change of the weather rebuilds the ambient whatever the
  clock did.
- `WeatherParticles` (new): rain and snow on flutter_scene's `ParticleSystem`, falling
  through a box around a point; `update(around, rainShare:, snowShare:)` once a frame.

- `ItemMesh` (new): the mesh of an `ItemModel` (voxel_engine 0.4.0-dev), built the
  first time it is drawn, one per model (`ItemMesh.of`). Everything drawing the item hangs
  its own `node()` on the one geometry and the shared `VoxelModelMesh.material`, so
  flutter_scene instances them (VA5, the rule `KL-007` set for drops and shots).
- `ResizeSafeScene` (new): a `Scene` whose sun turns `cacheStaticShadows` off for the one
  frame rendered at a new size (region, pixel ratio, render scale or a view's viewport or
  scale, told by `RenderSizeWatch`, new). flutter_scene pairs each cached shadow tile with
  a depth texture from the view's transient pool, which a resize clears, and Impeller's
  Vulkan backend caches the tile's framebuffer keyed by the tile alone
  (flutter/flutter#192538): the next refresh of the tile began a render pass on the freed
  depth, a `SIGSEGV` in the Adreno driver's `vkCmdBeginRenderPass` within the first
  seconds of a game that turns to landscape (the kit's `KL-008`). With the cache off for
  that frame flutter_scene discards the tiles and builds new ones on the next. The
  example renders with it. To remove once Flutter keys that cache on every attachment
  (flutter/flutter#192539).

## 0.3.0-dev

- **Breaking: `VoxelChunkView` draws what changed in `rebuild`, once a frame, within a
  time budget.** `apply` and `remove` only keep or drop the chunk and mark its region;
  `rebuild(near, {budgetUsec})` builds the marked regions nearest the chunk `near` first,
  each once however many of its chunks changed, while the next one's cost, predicted from
  its vertices by the rates measured so far, fits in `rebuildBudgetUsec` (2 ms); the rest
  wait for the next call, and the first region of a call is always built. A region left
  with no chunk drops its node in the same call. A chunk's lit surfaces are packed the
  first time a rebuild reads them, still once. Before, every apply and removal rebuilt its
  region at once: the column of chunks a streamer hands over together, and the one that
  leaves the window, cost one long frame, and a region was rebuilt with each of its chunks
  in turn. `pendingRegions` counts the regions waiting. A game that drives the view
  itself must call `rebuild` every frame, or nothing is drawn.
- `RigPart.apply` and `NodeBody`'s drawn pose write their node's matrix in one
  `mutateLocalTransform`, from a pose shared by every part and body, and allocate nothing:
  before, each part every step built a quaternion and two vectors and went through the
  node's `rotation` and `scale` setters, each of which rebuilt the matrix as a new one.
- **Breaking: `SelectionOutline` is one mesh, drawn in one draw.** Its twelve sticks were
  twelve nodes (24 with their mirrors), a `CuboidGeometry` each, so twelve draws, and
  twelve draws are ~0.3 ms of a phone's colour pass; they are now one `BoxMesh` on the
  outline's `node`, built the first time a box of that size is shown and kept by size, and
  `show` moves the node and swaps the mesh only when the size changes. The layout is
  `stickBoxes(box)` (the twelve boxes, relative to the box's minimum corner), which
  replaces `stickTransforms` (a position and a scale for each of twelve cubes); `gap`,
  `thickness`, `depthBias` and the look are unchanged.
- `BoxMesh` (new): boxes (`Aabb3`) as flat arrays, `arrays`, or one `MeshGeometry`,
  `geometry`, six faces a box, wound as the chunk mesher winds, so the mesh is drawn
  through a `MirroredCamera` on a plain node: one draw for them all.

## 0.2.0-dev

- `NodeBody` keeps two poses of its node, the last step's and the one before it, each a
  position, a yaw and a pitch, and draws the node between them: `syncNode({at, yaw,
  pitch, snap})` sets the step's pose and puts the node there (as before, and now turned
  too), `beginStep()` makes it the pose the frames draw from, and `drawNode(alpha)` puts
  the node `alpha` of the way from the one to the other, the yaw the short way round;
  `drawnPosition` is where it stands. A body's first sync, and one with `snap`, jumps. A
  game that never calls `drawNode` sees the node where the last sync put it. The node's
  transform is written whole (translation and rotation, scale 1).
- `VoxelChunkView` packs a chunk's lit surfaces once, when its mesh arrives, and keeps
  them packed: a region's rebuild moves each chunk's words by an integer offset instead
  of packing every chunk's floats again, on the UI thread, at every mesh in the region.
  The bits are the same as before (`PackedSurface.of` packs one chunk, `merge` moves and
  joins them), and the view no longer keeps the lit surfaces' floats.
- The terrain's lit surfaces (solid, cutout, liquid) draw in a packed 16-byte vertex
  where the engine's is 72: a `Geometry` of the kit's with its own vertex shaders
  (`shaders/terrain.vert`, and `terrain_depth.vert` for the shadow cascades, the depth
  prepass and the selection mask), two streams of two 32-bit words. The position is in
  1/256 m from the region's corner, which the depth passes read alone (8 bytes a vertex
  where they read 12); the colour's square root, the normal and the two light levels
  are the second. The glow surface keeps the engine's vertex: its baked colour can pass
  1.0. The terrain looks as it did: against the 72-byte vertex, 0.04% of a frame's
  pixels differ by more than 2 of 255, fewer than between two runs of the same build.
  `VoxelChunkView` asserts `regionChunks` × the chunk size stays under 256 m, and
  `TerrainMaterial.loadLibrary` now requires the bundle's two vertex shaders; the
  bundle is rebuilt, and `tool/build_shaders.dart` compiles vertex shaders too.
- The terrain shader multiplies in each block's colour variation, computed from the
  fragment's cell with the same hash as voxel_engine's `ChunkMesher.voxelTint`, which the
  mesher no longer bakes into the vertex colour so it can merge faces. The terrain
  looks as it did: against the baked variation, 97.7% of a frame's pixels are identical
  and the rest lie on cells' edges, where multisampling now shades one cell's variation.
  Requires voxel_engine's greedy mesher; the shader bundle is rebuilt.
- `VoxelChunkView` draws chunks in regions of `regionChunks` × `regionChunks` (2 by
  default): one node per region, one geometry per surface in it, the chunks' offsets
  baked into its positions and its bounds taken while they are copied. flutter_scene
  batches only draws of the identical geometry, so every chunk surface was a draw of
  its own in every pass; at radius 6 the colour pass draws ~40 items where it drew ~95.
  A chunk's mesh or removal rebuilds its region from the surfaces the view now keeps.
  **Breaking:** `nodeCount` is gone; `chunkCount` and `regionCount` replace it, and a
  node is named `region_x_z` where it was `chunk_x_z`.

## 0.1.2-dev

- Formatted by `dart format` at the 120 columns the code is written at
  (`formatter: page_width: 120` in `analysis_options.yaml`); pana took 10 pub points
  for formatting.

## 0.1.1-dev

- Requires Flutter 3.47.1, the first with a runner setting that turns Flutter GPU on for
  Windows and Linux. The README says how on every platform, and why the web is not one.
- `DayNightSky` takes the shadows' `shadowCascades`, `shadowResolution` and
  `shadowDistance` (4, 2048 and 110 m, as they were fixed before).
- `DayNightSky`'s fog is classic voxel band: linear, `DayNightSky.fogBand` metres
  wide (a tenth of the edge, 4 to 64) and full on the edge. It used to start at
  45% of the distance and hazed a good part of the loaded world.

## 0.1.0-dev

First version.

- `VoxelChunkView`: `voxel_engine` chunk meshes as flutter_scene nodes.
- `TerrainMaterial` with its compiled shader bundle.
- `MirroredCamera` for the engine's winding, and shadows that match.
- `DayNightSky`, `SelectionOutline`, `VoxelModelMesh`, `RigPart`, `NodeBody`.
