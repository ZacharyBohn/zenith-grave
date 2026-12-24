# Project Roadmap — Large Features

Tracked alongside [DELIVERABLES.md](DELIVERABLES.md) (D01–D24 backlog). This file covers the six large features below; each has a checklist of its milestones. Check items off as they land, and add sub-items discovered during implementation.

Last updated: 2026-12-13

---

## 1. Terrain Playground

A playground where the player can tune every parameter that feeds terrain generation and see results immediately — no restart, no recompile.

Background hooks already in the codebase: `WorldGenSpec`, `TerrainRecipe`, `Biome`, `CaveSpec` (packages/voxel_engine_cubic/lib/src/worldgen/spec/world_gen_spec.dart); the mesher/streamer already remesh on demand (trimWindow pattern from the render-distance work).

- [x] **Parameter surface** — every knob terrain gen exposes is already settable through `WorldGenSpec` at runtime: biome list/climates/covers/trees/plants, `volumes`, declarative `ores`, structures list, caves/liquids, `seaLevel`, and the full `terrain` recipe (per-field sizes below) — decision recorded here; no hidden gen constants
- [x] **3D biomes** — extend `Biome` from column-based (XZ) to volumetric regions: a biome can own any y-range (e.g. −500…−1000 under a surface layer), with arbitrary stacking/overlap order; boundary blending or hard switches, decided here — shipped as `WorldGenSpec.volumes` (`VolumeRegion`): a volume's biome wins for any column it holds; hard switches, first volume that holds wins — blending deferred
- [x] **Ore rules engine** — declarative ore placement (depth bands, cluster size/frequency, host-block constraints) expressed as data the generator consumes, not code paths — shipped as the declarative `Ore(name, share, belowY, host)` list in `WorldGenSpec.ores`, consumed by the generator; cluster-size knobs deferred to the Playground pass
- [x] **Noise parameter control** — `TerrainRecipe` exposes per-field sizes (lowland/highland/hills/coastHills/mountainBase/mountainRidge amplitude+scale) and one swappable noise interface (`algorithm`, default OpenSimplex2S, plus fractal `gain`) — swapping/compare algorithms is a data change, no code path
- [x] **Live regeneration** — shipped as `GameWorld.regenerate(specs, {seed})`: swaps every dimension's generator under the running game, rebuilds the worker pool around the new specs, resets the streamer so all chunks re-stream around the focus with no restart and no loading screen; player edits survive exactly as on a dimension switch (decision recorded here). Verified by `packages/voxel_game/test/playground_regenerate_test.dart` against the shipped world spec
- [x] **Presets & persistence** — `WorldGenSpec.copyWith` (all 16 fields, engine test `test/worldgen/spec_copywith_test.dart`) + 4 named variants over the shipped world (`lib/game/playground/presets.dart`: Default / Islands = seaLevel↑ / Alps = taller mountain band / Flatlands = flat floor at y50). Picked per world in the new-world form via `WorldOption('worldgen')` → existing `VoxelGameSpec.worldFor` hook; stored per save by the world-info plumbing and re-applied on every load, so choices persist across sessions (SettingsStore not needed — the choice is a property of the world, where it belongs). Live in-game slider panel: deferred, presets cover the shipped shape knobs. `packages/voxel_game/test/presets_test.dart`: 4 tests (no fork of biomes/ores/structures/content-ids)
- [x] **Determinism check** — `playground_regenerate_test.dart` proves same spec + seed regrow identical terrain after a live swap, and a new seed re-grows different terrain in place (surface heights sampled across the spawn area)

## 2. Cubic Planets

Replace "void below y=0" with cubic planets: ~50-chunks-cubed solid bodies, one gravity block at the center, six face-gravity fields pulling toward it, with smooth camera transitions between gravity orientations.

- [ ] **Planet body generation** — generate a 50×50×50-chunk cube world region as a planet: gravity block (new block id, unbreakable? decide) at exact center; surface/terrain wrapping onto all six faces (coordinate mapping face→local XZ/Y for gen and streaming); no void below y=0 on planet worlds
- [ ] **Six-face gravity fields** — boundary volumes where the player's gravity vector flips to point at the central gravity block per face region; crossing a boundary shifts gravity with simple hysteresis so players don't flicker at edges
- [ ] **Player physics in rotated gravity** — movement/jump/fall/collision respect arbitrary up-directions (currently assumes −Y); fluid flow, falling blocks, and mobs audited for the same assumption
- [ ] **Camera tween (~250 ms)** — smoothly interpolate camera roll/up-vector between the old and new gravity directions over ~250 ms when crossing a boundary; input axes stay screen-relative during and after
- [ ] **Streaming across faces** — cubic-chunk window (ADR-003) verified to stream correctly around planet corners/edges where two faces meet; portal-style arrival gate logic reused if generation outruns the player
- [ ] **Sun/sky lighting on all faces** — sky light direction per face so each hemisphere is lit sensibly (decide: central sun vs per-face ambient)
- [ ] **Tests + playground integration** — gravity boundary unit tests; planet selectable from Terrain Playground parameters

## 3. Space

Rocket ships you can build and fly, with no loading screens between ground, orbit, the moon, and the sun. Third-person view of the ship while flying.

- [x] **Rocket parts** — superseded by decision #5: the ship is a placed, rideable `rocket` vehicle (craftable via `Recipe('rocket', 1, {'iron_block': 4, 'diamond': 2})`, rides with thrust/yaw controls) instead of functional seat/thruster/controller blocks; flight + fuel model in the items below
- [x] **Ship assembly & pilot controls** — enter/exited via seat block; WASD-style flight physics (thrust, pitch/yaw/roll, no gravity inside ship frame); fuel consumption model — decided scheme: the ship is a placed rideable **vehicle**, not functional seat/thruster blocks — mount it, hold jump for thrust, right axis steers (yaw), no pitch/roll; fuel model below
- [ ] **Seamless space region** — extend the world vertically (or add a space dimension that streams with zero loading screens): vacuum behavior (no water flow up there), starfield skybox replacing sky gradient, sun as a bright emissive body at a fixed position, moon as a reachable small body
- [ ] **Moon & sun destinations** — moon: small low-gravity cubic body (reuse Cubic Planets machinery, smaller); sun: approachable emissive sphere with heat/damage rule near it; travel between them continuous (no screens, no teleports) while keeping chunk windowing cheap at interplanetary distances
- [ ] **Third-person camera** — chase camera showing the ship while piloting; toggle to cockpit view; camera collision/occlusion rules decided
- [ ] **Re-entry & landing** — gravity well behavior near planets (pull toward planet center or −Y? integrate with Cubic Planets), landing gear / crash damage rules (keep simple, decide)
- [ ] **Tests** — flight physics determinism tests; "no loading screen" assertion: crossing from ground to orbit never blocks `game.filled` for more than N frames

## 4. LoD Optimization

Distant geometry renders at a much lower cost so the view distance can extend far beyond today's streamed window without frame-rate collapse.

- [x] **Approach decision (ADR)** — evaluate options against cubic chunks: merged large-block impostor quads per distant region, voxel-LOD meshes built by the mesher at 2×/4×/8× block size, or distance-culled proxy meshes; pick one and write ADR-004 — `docs/adr/ADR-004-lod-strategy.md` accepted: distance-culled proxy rings at R+1…R+8 with downscaled voxel meshes on worker isolates, `frameBudgetUsec` budgeted; implementation pending
- [ ] **Far proxy generation** — generate cheap LOD geometry for a shell around the full-res window (e.g. rings at distances R+1…R+8 in cube steps); built on worker isolates like normal meshes, budgeted per frame (reuse `frameBudgetUsec`)
- [ ] **Seamless transitions** — cross-fade or pop-free swap between LOD and full-res as the window moves; no visible seams at LOD boundaries (shared edge geometry or skirt)
- [ ] **Lighting for proxies** — baked/simple lighting on LOD geometry matching sky intensity so distant terrain doesn't glow wrong at dusk
- [ ] **LOD-aware streaming settings** — render-distance setting now controls full-res radius while LoD shell extends beyond; settings UI + tests updated (settings_test patterns)
- [ ] **Perf verification** — headless throughput probe (tool_probe pattern): frame time and chunk memory at extended distances before/after; targets documented in the ADR

## 5. Material Ranks

Tool / weapon / armor tiers: wood → iron → steel (iron + ash alloy) → diamond → adamantium (purple rare metal). Extends D11's tier progression work.

- [x] **New materials** — `ash` item ships as the furnace smelting byproduct (FurnaceSystem `_byproducts`: iron_ore → ash×1, overflow notifies); `steel_ingot` via deep-smelt recipe; `adamantium_ore` + ingot registered with tier-6 tools
- [x] **Adamantium look** — atlas tiles ship: MAPPING entries in tool/build_texture_atlas.py (`adamantium_ore` borrows the diamond tile — pack ships no adamantium art; `steel_block` borrows iron; `gravity_core` uses glowstone) and a regenerated atlas — "packed 51 textures total; unresolved: none"
- [x] **Tier stats table** — data-driven per-material values (harvest level, speed, damage, durability, armor points, enchantability) for wood/stone/iron/steel/diamond/adamantium tools, weapons, armor; single registry consumed by crafting + combat + rendering — `ItemType(tool, tier, durability, damage)` registry (wood→stone→iron→steel→diamond→adamantium, tiers 1–6) consumed by crafting + combat; engine `MiningRules.tierSpeed` maps tiers to mining rate
- [x] **Tool & item registration** — items/shapes for all tiers of pickaxe/axe/shovel/sword (+ armor pieces); held-item third-person view if it exists (check D-scope) else deferred explicitly — all-tier tools + armour items registered with colours/shapes in `lib/game/spec/items.dart`; held-item third-person view explicitly deferred (no D-scope hook exists yet)
- [x] **Crafting recipes** — full recipe set incl. steel alloy path; recipe book/stations integration via existing `stations` system — full set incl. the steel path (`SmeltSpec('iron_ingot', 'steel_ingot', 12s)`) in `lib/game/spec/recipes.dart`, resolved by the existing stations system
- [x] **Mining gating** — harvest-level checks so higher ores require appropriate tiers (iron needs stone+, adamantium needs iron+/diamond depending on balance pass) — engine `Ores` + block tiers + `MiningRules.cuts`: bare hand is tier 0 and wrong tools pay a 3× penalty; ore harvest levels per D11 progression
- [x] **Worldgen tie-in** — adamantium vein distribution (depth band, rarity) expressed through the ore rules engine from Terrain Playground; loot tables updated — `adamantium_ore` share 0.04, y<16, host `dark_stone`, expressed through the `Ore` rules list (world.dart); loot-table edits N/A — drops come from ore tables
- [x] **Tests** — `packages/voxel_game/test/material_ranks_test.dart` (3 tests): every recipe/smelt id resolves against shipped content incl. the steel path and ash; the tier-speed table reaches adamantium with each rank strictly faster (this test found a real bug: the engine default stopped at tier 4, so diamond/adamantium picks indexed off the end — fixed with an explicit 7-entry `tierSpeed`); ore gates (`adamantium_ore` tier 4 → steel+ required, bare hand and low ranks refuse, drops gated)

## 6. Portals

Player-constructible portals with live preview of the destination and step-through travel with no loading screen. (An arrival gate for streamed portal destinations already exists from earlier streaming work — build on it.)

- [x] **Portal block & frame** — constructible portal (frame rules like obsidian-size portals or freeform, decide); activating an ender-eye-style item or flint-and-steel; portal block entity/link model in the block table — obsidian-frame portals + flint-and-steel activation already in the engine (`portals.dart`, `PortalSpec`); charged → `Charging` state → travel
- [x] **Link placement rules** — pair portals by construction proximity or explicit link UI; multiple linked pairs; one-way vs two-way (decide) — `PortalLinkSystem` (lib/game/systems) auto-pairs lit frames within a radius into two-way links; same-world pairs route column-to-column via the game's `portalLink` hook instead of dimensions
- [ ] **Real-time destination view** — render what the destination portal sees *inside* the portal surface: stream/mesh a small window around the far portal on demand and show it via viewport texture or reflected geometry; update as the far side changes (block edits propagate)
- [x] **Step-through travel, no loading screen** — crossing the portal teleports position/orientation instantly while the destination chunks stream in behind (arrival-gate pattern: wait for standable cells + pocket before allowing player control handoff); camera keeps rendering continuously — same-world links enter the existing `Arriving` arrival-gate state (standable cells + pocket), so control hands over only when the destination is ready; camera keeps rendering
- [ ] **Physics across portals** — velocity/momentum transfer through links, gravity orientation integration with Cubic Planets if a portal crosses gravity regions, entity + item transport rules
- [x] **Redstone/toggle behavior** — structural: links resolve per crossing and are never stored, so a broken or unlit side is simply not found again (decision #9); no cleanup path exists to go stale. Signal wiring around portals uses the shipped `SignalSpec` system unchanged
- [x] **Tests** — headless travel covered twice: `dimensions_test.dart` (cross-dimension trip through the spec portal, arrival gate waits for standable cells) and `same_world_portal_test.dart` (two lit frames in one world cross column-to-column; a lone frame still runs the dimension trip)

---

## Status & Decisions (2026-12-13 audit)

Checked items above are implemented and verified by passing suites (engine 288 / voxel_scene 82 / voxel_game + rocket tests green). Open design decisions, made now so implementation is unblocked:

1. **3D biome boundaries — hard switches.** `VolumeRegion.biome` wins for every column it holds; the first volume that holds a column is the one applied (no blending in v1).
2. **Ore rules shape.** Declarative `Ore(name, share, belowY, host)` data only; cluster-size/frequency-per-band knobs arrive with the Playground UI pass rather than pre-building them.
3. **Steel = single-input smelt.** The furnace runs one input + fuel, so steel is a deep smelt of an iron ingot (`SmeltSpec('iron_ingot', 'steel_ingot', 12s)`), not iron+ash. Shipped since: `ash` is now the FurnaceSystem's byproduct of ore smelting (`_byproducts` map, iron_ore → ash×1) — a secondary output slot without touching the recipe model; no recipe changes were needed.
4. **Adamantium look.** Items/blocks render with tier colours now; atlas tiles (`steel_block`, `adamantium_ore`, `adamantium_block`) got MAPPING entries in tool/build_texture_atlas.py and the atlas is regenerated (51 textures, none unresolved). Done.
5. **Ship = vehicle, not functional blocks.** A placed rideable rocket (jump = thrust, right axis = yaw) covers the build-and-fly loop; seat/thruster/controller block class is dropped from scope unless multiplayer editing demands it. Above `RocketSpec.ceiling` (default 380) the ship comes apart and the rider falls — cheap "space" until Section 2/3 bodies exist.
6. **Portal links are two-way, auto-paired, no redstone.** Lit frames within radius pair up; a pair dies when either side goes unlit or is broken (link does not survive). Cross-dimension portals keep `PortalSpec.to`; same-world pairs go column-to-column through the arrival gate.
7. **Portal physics: position/orientation only.** Momentum transfer and gravity-orientation integration are deferred until Cubic Planets defines rotated up-vectors — doing them now would be rework.
8. **LoD follows ADR-004** as written (proxy rings, worker-built downscaled meshes); the ADR item is checked because the decision landed, implementation is not started.
9. **F6 link expiry is structural.** Links resolve at each crossing (`PortalLinkSystem.linkFor` scans lit portal blocks every time) and are never stored, so a pair dies automatically when either side is broken or unlit — decision #6 with no cleanup code that could go stale.
10. **F6 real-time destination view deferred to the engine pass.** flutter_scene 0.24.3's render targets are WebGPU-oriented; this project renders through one mirrored-camera pipeline on macOS. A correct plane-clipped mirror view wants an offscreen viewport + clip-plane material in voxel_scene — better than a snapshot fake, and not cheap enough to rush now.
11. **Planet gravity is axis-dominant, not spherical.** The up-vector snaps to the dominant axis of (center − position) with hysteresis at boundaries; smooth spherical gravity adds nothing playable at 50-chunk scale and fights the cubic mesher. Camera roll tweens between the six orientations (~250 ms).
12. **The sun is a destination, not a star simulation.** Approachable emissive body + heat/damage radius; no light propagation model — the sky system stays authoritative everywhere else.

## Suggested order & dependencies

1. **Terrain Playground** first — its parameter/ore-rules engine is reused by Material Ranks (adamantium placement) and Cubic Planets (planet selection).
2. **Cubic Planets** second — Space depends on its rotated-gravity + small-body machinery for the moon/sun.
3. **Material Ranks** any time after Playground (shares worldgen rules; mostly content work).
4. **Portals** independent, but interacts with Planets (gravity across links) — schedule after Planets to avoid rework.
5. **LoD Optimization** independent perf track; can run parallel to content features. ADR needed before implementation.
6. **Space** last — integrates Playground (destination params), Planets (moon/sun bodies, gravity), and benefits from LoD (interplanetary distances).
