# Zenith Grave — Implementation Plan

## 1. Goal

A playable, single-player voxel sandbox: infinite procedural terrain, block placement/destruction, day/night cycle, and survival-lite mechanics (health, hunger, crafting). Built as a learning project with room to grow into multiplayer later.

**Non-goals for v1:** redstone, enchanting, nether/end dimensions. Multiplayer is deferred but the stack supports it (dashwire networking built into flutter_scene).

---

## 2. Tech Stack: Dart + Flutter + flutter_scene

### Why this stack

- **flutter_scene** is a complete 3D game engine built by the author of Flutter GPU itself. It began inside the Flutter Engine as a C++ module for Impeller; when Flutter GPU was extracted, Scene came with it. Rendering, physics, audio, animation, scene editor (with MCP server), and asset pipeline — all in one.
- **Voxel-specific packages exist**: `voxel_engine` (pure Dart: core/worldgen/content/signals/net), `voxel_scene` (chunk views on flutter_scene with region merging, packed 16-byte vertices, frustum culling), `voxel_game` (complete kit: player, mobs, crafting, HUD, save, host/join). The `voxel_game` example is a full voxel-based sandbox in one file.
- **Real games shipped**: Dashsurfers (endless runner with skinned characters, physics, particles), Dashmap (live 3D world map with streaming terrain, OSM buildings, physical sky). 43 runnable feature examples.
- **Cross-platform from one codebase**: macOS, Windows, Linux, Android, iOS, and web (WebGL2 backend). Mobile support tested on real devices.

### Stack breakdown

| Layer | Choice | Why |
|-------|--------|-----|
| Language | Dart 3.x | Modern syntax; AOT compilation for native; JIT for hot reload during dev |
| Engine | **flutter_scene** (bdero / Flutter GPU author) | Complete 3D game engine: rendering, physics, audio, animation, scene editor with MCP server, asset pipeline |
| Rendering | Impeller backend (Metal/Vulkan/OpenGL ES via flutter_gpu) + WebGL2 web backend | PBR materials, IBL, directional/point/spot/area lights with shadows, probe-based GI, full post-processing stack (bloom, DOF, fog, god rays, SSR, color grading, SMAA/TAA), instancing, LODs, particles |
| Voxel rendering | **voxel_scene** package | Chunk views with region merging (2×2 chunks → one draw call), packed 16-byte vertices, frustum culling, time-budgeted mesh rebuilds |
| Game kit | **voxel_game** package | Player, mobs, crafting, HUD, save, host/join — out of the box |
| Physics | Rapier or box3d backends (`flutter_scene_rapier`, `flutter_scene_box3d`) | Prebuilt native binaries + wasm module for web. Rapier is production-proven. For voxel collision, custom AABB against block grid is simpler and faster. |
| Audio | SoLoud positional audio (via `sound_recipes` package) | Sounds synthesised from recipes, no audio files needed. FMOD available for AAA-quality if needed later. |
| Multiplayer | dashwire networking (built into flutter_scene) | First-class multiplayer support — rare for any Dart engine. voxel_game includes host/join. |
| World storage | `.fscene` scene documents + glTF import + KTX2 textures | Full asset pipeline with build-time compilation and hot reload. voxel_engine handles chunk serialization. |
| Noise generation | voxel_engine's built-in worldgen | Pure Dart; deterministic seeding. Extend with custom biomes later. |
| UI | Flutter widget tree overlaid on 3D | Interactive Flutter widgets on 3D surfaces; easiest UI story of any option. Inventory/crafting menus are just widgets. |

### Known pitfalls

- **Requires Flutter 3.47.1+** with Flutter GPU turned on in each runner. It's off by default and **fails silently** if not set:
  - macOS/iOS: `<key>FLTEnableFlutterGPU</key><true/>` in `Runner/Info.plist`
  - Android: `io.flutter.embedding.android.EnableFlutterGPU` meta-data in manifest
  - Windows: `project.set_enable_flutter_gpu(true);` in `runner/main.cpp`
  - Linux: `fl_dart_project_set_enable_flutter_gpu(project, TRUE);` in `runner/my_application.cc`
- **Compute pipelines not exposed on Impeller yet.** GPU particles/skinning/culling run on CPU or via a wgpu-native sidecar. Fine for voxel-style worlds where meshing happens async anyway.
- **Web caveat**: flutter_scene works on web via WebGL2, but `voxel_engine`'s isolate/TCP chunk streaming doesn't work in browsers. Web play would need a different chunk streaming strategy (e.g., HTTP range requests or WebSocket-based).
- **API is young**: flutter_scene pins specific versions; voxel_scene is 0.5.0-dev. Expect breaking changes. Pin versions and upgrade deliberately.

---

## 3. Architecture

### Core Data Structures

```
WorldResource
├── chunks: Map<ChunkKey, Chunk>           // sparse world grid (voxel_engine)
├── seed: int                               // deterministic generation
└── time: GameTime                          // day/night cycle

Chunk (16×16×16 blocks)
├── blocks: Uint8List                      // block IDs (0=air, 1=stone, ...)
├── metadata: Map<int, BlockMetadata>      // orientation, age, etc.
├── meshHandle: MeshHandle                 // GPU-ready geometry via voxel_scene
└── dirty: bool                            // needs re-mesh?

PlayerEntity (voxel_game)
├── position: Vector3
├── velocity: Vector3
├── health: double
├── inventory: Inventory                   // 36 slots + hotbar
└── selectedSlot: int

TimeResource { dayLength: double, current: double }
InputMap (Flutter keyboard/mouse/touch actions)
```

### Key Systems

1. **Chunk generation** — voxel_engine's worldgen spawns chunks around player using noise; runs on worker isolates to avoid frame drops.
2. **Meshing** — voxel_scene's `VoxelChunkView` rebuilds dirty regions once per frame, nearest first, within a time budget. Greedy meshing with region merging (2×2 chunks settle into 4×4 after 2s of quiet). Packed 16-byte vertices.
3. **Physics** — Custom AABB collision against block grid for player movement (gravity, jumping, step-up). Rapier available for ragdolls/projectiles later if needed.
4. **Interaction** — Raycast from camera to find targeted block; place/break on click. voxel_game includes this.
5. **Lighting** — Day/night sky via `DayNightSky` in voxel_scene. Sun caches static shadows. Flood-fill light propagation for caves/torches (custom, on top of voxel_engine).
6. **Inventory/crafting** — voxel_game's kit includes crafting recipes and inventory management. Extend with custom recipes.
7. **Time/mobs** — voxel_game handles mob spawning (sheep, cows, zombies by night). Time system drives sun angle and sky color.

### Data Flow

```
Input → Player movement → Camera position update
                          ↓
              Chunk loader/generator (worker isolates)
                          ↓
                  Mesh builder (voxel_scene VoxelChunkView)
                          ↓
                Render pipeline (flutter_scene / Impeller)
                          ↑
          Raycast for block interaction ← Mouse/touch click
                          ↓
            World mutation → mark chunk dirty → re-mesh next frame
```

---

## 4. First Deliverable: "Walk in a Generated World"

**Scope:** A single biome (plains), infinite horizontal generation, player can walk/run/jump, blocks render with textures. Use the `voxel_game` example as starting point and customize from there.

### Milestone Breakdown (1–2 weeks part-time)

| Week | Tasks |
|------|-------|
| 1 | Set up Flutter project with flutter_scene + voxel_game. Enable Flutter GPU on all target platforms. Run the voxel_game example. Customize: single biome, adjust worldgen params, verify chunk streaming works. Add FPS counter and seed input field. |
| 2 | Chunk unloading/loading based on distance (voxel_engine handles this). Polish: texture atlas verification, camera controls tuning, save/load world to disk. Test on macOS + Android. Write acceptance tests. |

### Acceptance Criteria for v0.1

- [ ] Player spawns at (0, y, 0) in a generated plains biome
- [ ] Terrain extends infinitely in X/Z; chunks load/unload as player moves
- [ ] Walking, sprinting (shift), jumping (space) work with collision
- [ ] Blocks have distinct textures (grass top, dirt sides, stone below)
- [ ] Runs at 60+ FPS on a mid-range device (M1 Mac / Snapdragon 7 series)
- [ ] World saves and reloads correctly via voxel_game's save system

### Stretch Goals (post-v0.1)

- Block placement/destruction with left/right click (voxel_game has this — verify it works)
- Simple crafting (wooden pickaxe → stone → iron progression)
- Day/night cycle with directional lighting (DayNightSky in voxel_scene)
- Mob spawning (passive animals only — voxel_game has sheep/cows/zombies)
- Web export (requires solving chunk streaming without isolates/TCP)

---

## 5. Risks & Mitigations

| Risk | Impact | Mitigation |
|------|--------|------------|
| Flutter GPU opt-in fails silently → blank screen | High | Add startup check that verifies flutter_gpu initialized; log clearly if not. Document the plist/manifest/cpp changes prominently. |
| Chunk meshing causes frame stutter on mobile | Medium | voxel_scene already time-budgets rebuilds. Profile with flutter_scene's built-in profiler. Reduce render distance on mobile. |
| API churn (flutter_scene + voxel_scene are young) | Medium | Pin exact versions in pubspec.yaml. Subscribe to flutter_scene changelog. Upgrade one package at a time with testing. |
| Memory blowup from infinite chunks | Medium | voxel_engine streams chunks on isolates. Implement LRU cache if needed; limit to ~500 chunks in memory. |
| Web export blocked by isolate/TCP limitations | Low (deferred) | Not in v1 scope. When needed, replace TCP streaming with WebSocket or HTTP range requests for chunk data. |

---

## 6. Next Steps

1. Install Flutter 3.47.1+ SDK: `flutter upgrade` or download from flutter.dev
2. Create project: `flutter create zenith_grave && cd zenith_grave`
3. Enable Flutter GPU on macOS: add `<key>FLTEnableFlutterGPU</key><true/>` to `macos/Runner/Info.plist`
4. Add dependencies to `pubspec.yaml`:
   ```yaml
   dependencies:
     flutter_scene: ^0.23.0
     voxel_game: ^0.5.0-dev
     voxel_engine: ^0.5.0-dev
     voxel_scene: ^0.5.0-dev
     sound_recipes: ^0.1.0
   ```
5. Copy the voxel_game example's `main.dart` as starting point
6. Run: `flutter run -d macos` (or `-d android` / `-d chrome` for web)
7. Iterate from there — commit often, test early

**Target first playable build:** End of Week 1 (generated terrain you can walk in, using voxel_game example as base).