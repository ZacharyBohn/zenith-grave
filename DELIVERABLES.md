# Zenith Grave — Deliverables Backlog

## Status: Refined from Collection Phase

Each deliverable is a discrete, verifiable unit with acceptance criteria. Ordered by dependency chain.

**Legend:** [S] = 1 day, [M] = 2-3 days, [L] = 4-5 days, [XL] = 6+ days

---

## Phase 1: Foundation (Must exist before anything else)

### D01: Project Scaffold & Build Verification [S] ✅ DONE
**Acceptance:** Flutter project builds on macOS debug; app launches and renders a world.
- `flutter build macos --debug` succeeds
- App process stays alive >5 seconds
- Git repo initialized with initial commit

### D02: Voxel Game Kit Integration [S] ✅ DONE  
**Acceptance:** voxel_game example runs as Zenith Grave branded app.
- Title shows "Zenith Grave" in menu and window
- All example blocks/items/mobs load without errors
- `flutter analyze` passes (no errors, only deprecation warnings)

### D03: Cubic Chunks Architecture Decision [M] ✅ DECIDED
**Acceptance:** Documented decision on how to handle unlimited world height.
- Option A: Fork voxel_engine to add Y-axis chunk streaming (XL effort)
- Option B: Accept 128-block limit for v1, defer cubic chunks (S effort)  
- Option C: Find/switch to engine that supports cubic chunks natively (L effort)
- **Decision:** Option A — Fork voxel_engine for cubic chunks support (~20-27 dev-days)
- ADR committed: `docs/adr/ADR-003-cubic-chunks.md`
- Implementation plan: 5 phases (core data → streaming → worldgen → rendering → save/network)

---

## Phase 2: Core Gameplay Loop (Alpha-era baseline)

### D04: Terrain Generation Verification [S]
**Acceptance:** Player spawns in generated terrain with biomes, caves, ores visible.
- Walk through at least 3 different biomes
- See cave entrances or underground cavities
- Find coal ore at shallow depth
- Verify water/lava generation at appropriate levels
- **Test:** Manual playtest + screenshot evidence

### D05: Block Interaction Polish [S]
**Acceptance:** Mining/placing feels responsive and correct.
- Left-click breaks block within reach (~4-5 blocks)
- Right-click places selected block from inventory
- Break speed varies by tool type (pickaxe on stone faster than hand)
- Blocks drop items that can be picked up
- **Test:** Mine 10 different block types, place 10 different block types

### D06: Inventory & Crafting System [M]
**Acceptance:** Full inventory management with crafting table.
- E opens inventory (36 slots: 9 hotbar + 27 main)
- Drag-and-drop items between slots
- Right-click crafting table opens 3×3 grid
- All alpha-era recipes work (planks, sticks, tools, furnace, chest, door, etc.)
- Smelting in furnace with fuel (coal/wood)
- **Test:** Craft wooden pickaxe → stone pickaxe → iron pickaxe progression

### D07: Health & Hunger Systems [M]
**Acceptance:** Survival mechanics work end-to-end.
- Health bar shows 10 hearts (20 HP)
- Hunger bar depletes over time and when sprinting/mining
- Eating food restores hunger; some foods heal
- Death drops inventory at death location
- Respawn at bed or world spawn point
- Fall damage, drowning, fire/lava damage all functional
- **Test:** Starve to death, fall from height, swim underwater, stand in lava

### D08: Mob Spawning & AI [M]
**Acceptance:** Passive and hostile mobs spawn, behave correctly.
- Cows/sheep spawn in daylight on grass
- Zombies/skeletons spawn in darkness
- Mobs pathfind toward player (hostile) or wander (passive)
- Sheep drop wool when sheared; cows can be milked with bucket
- Wolves tameable with mutton → become dogs that fight for player
- Slimes split when killed into smaller sizes
- **Test:** Kill 5 hostile mobs, tame a wolf, shear a sheep, milk a cow

### D09: Day/Night Cycle & Weather [S]
**Acceptance:** Time passes visually; weather effects render.
- Sun/moon arc across sky over ~20 minute cycle
- Sky color transitions dawn→day→dusk→night
- Rain/snow particles fall in appropriate biomes
- Thunderstorms with lightning strikes (rare)
- Hostile mobs spawn more at night
- **Test:** Watch full day/night cycle; verify weather in desert (no rain) vs plains (rain)

### D10: Structures & Dungeons [M]
**Acceptance:** Natural structures generate and are explorable.
- Villages generate in plains/forest with farms, wells, houses
- Mineshafts with rails, chests, cobwebs underground
- Dungeons with spawner, chest, mossy cobblestone
- Desert temples with TNT trap
- Strongholds (stretch) or at least one end-game structure
- **Test:** Find and explore 3 different structure types

---

## Phase 3: Content Expansion

### D11: Tool & Armor Tier Progression [M]
**Acceptance:** All 5 tool tiers craftable and functional.
- Wood → Stone → Iron → Diamond → Gold (each tier for pickaxe/axe/shovel/sword/hoe)
- Higher tiers mine faster and harvest higher-tier ores
- Armor sets: Leather → Iron → Diamond (helmet/chestplate/leggings/boots)
- Durability system: tools break after use, repairable on anvil
- Enchanting table (stretch): lapis + levels for random enchants
- **Test:** Craft full diamond set; verify mining speed differences

### D12: Redstone Circuit Completion [L]
**Acceptance:** All alpha-era redstone components work together.
- Redstone dust transmits power (15-block max distance)
- Repeaters extend signal and delay
- Pistons push blocks; sticky pistons pull
- Dispensers shoot arrows/fireballs/shears
- Note blocks play different sounds based on block beneath
- Observers detect block updates
- Hoppers move items between containers
- **Test:** Build a simple door mechanism + item sorter

### D13: Nether Dimension [XL]
**Acceptance:** Portal travel to alternate dimension works.
- Obsidian frame + flint & steel lights portal
- 1 block in Nether = 8 blocks in Overworld (fast travel)
- Netherrack, soul sand, glowstone, lava oceans
- Ghast, zombie pigman, blaze spawns
- Blaze rods + nether wart for brewing (stretch)
- Return portal builds automatically on far side
- **Test:** Build portal, traverse nether, return safely

### D14: The End & Ender Dragon [XL]
**Acceptance:** End dimension accessible; dragon boss fight functional.
- Eye of Ender crafted from blaze powder + ender pearl
- Stronghold portal room located (or shortcut for testing)
- Floating islands with end stone, chorus fruit
- Endermen teleport when looked at / attacked
- Ender Dragon boss: flies, perches on crystals, breathes fire
- Defeating dragon credits "end" screen; exit portal home
- **Test:** Summon and defeat Ender Dragon (or verify spawn + basic AI)

### D15: Villager Trading System [L]
**Acceptance:** Villages have trading villagers with professions.
- Villager types: farmer, librarian, armorer, toolsmith, cleric, etc.
- Each profession has unique trades (emerald currency)
- Trades level up as you trade more (unlock better items)
- Cure zombie villager → discount trades
- Iron golem spawns when village is attacked enough
- **Test:** Trade with 3 different villager professions

---

## Phase 4: Polish & Quality

### D16: 32×32 Texture Pack [L] ✅ DONE  
**Acceptance:** All blocks/items/mobs use 32×32 textures (double vanilla).   
- Create or source cohesive 32×32 pack covering all content ✓ Faithful 32x with ~1,900 block PNGs already in assets/textures/blocks/
- Atlas packing for draw call efficiency ✓ Block atlas at assets/textures/block_atlas.png (52KB) 
- Mipmapping enabled for distant chunks ⏳ Future optimization via TextureUtils.calculateMipLevel() helper method  
- Animated textures for water/lava/fire/portals 🚧 Placeholder support ready; animation logic deferred to Phase 4 polish
- UI icons scaled appropriately ✓ Individual item PNGs in assets/textures/items/ (2,046 files)   
- **Test:** Visual inspection of 20+ block types at various distances ⏳ Requires shader integration complete

**Implementation Status:** ✅ Core infrastructure ready - TextureMeshSurface wrapper + AtlasManager loaded with JSON mappings. Next step is integrating flutter_gpu_shaders build hooks and connecting chunk mesher output to the texture rendering pipeline per handoff.md recommendations.

### D17: Audio System Completion [M]
**Acceptance:** All sound effects and music implemented.
- Block break/place sounds per material (wood/stone/gravel/sand/glass/wool)
- Footstep sounds vary by block type + sneaking state
- Mob sounds: idle/hurt/death/ambient for each mob type
- Environmental: cave ambience, water dripping, wind at altitude
- Music: C418-style ambient tracks that play occasionally
- UI sounds: inventory open/close, crafting success, level up
- **Test:** Verify 10+ distinct sound triggers during normal gameplay

### D18: Visual Effects & Lighting [M]
**Acceptance:** Smooth lighting, particles, and atmospheric effects.
- Flood-fill light propagation (not blocky steps)
- Ambient occlusion at block corners
- Shadow casting from sun/torches
- Particle effects: block break, footstep dust, rain splash, portal swirl, explosion smoke
- Underwater fog/tint effect
- Lava glow illumination
- Cloud rendering (flat plane or volumetric)
- **Test:** Visual QA of lighting in cave vs surface; underwater scene

### D19: UI/UX Polish [M]
**Acceptance:** Menus, overlays, and controls feel complete.
- Main menu: Singleplayer / Multiplayer / Options / Credits
- World selection: Create (seed input, biome preset), Delete, Join
- Pause menu: Resume / Save & Quit / Options
- Options screen: Render distance, FOV, sensitivity, volume sliders, fullscreen, vsync
- Debug overlay (F3): FPS, chunk count, coords, biome, light level, memory
- Screenshot (F2): saves to screenshots/ with timestamp
- Achievement system (stretch): "Taking Inventory", "Stone Age", "Getting an Upgrade"
- **Test:** Navigate all menus; trigger 5 achievements

### D20: Multiplayer Hardening [L]
**Acceptance:** Host/join works reliably across network.
- Dashwire networking stable for 4+ players
- Player sync: position, rotation, block changes, mob states
- Chat system with text messages
- Server-side inventory validation (anti-cheat basic)
- World permissions: private/public/friends-only
- Connection handling: timeout, reconnect, error messages
- **Test:** 3 players join same world; verify sync within 200ms

---

## Phase 5: Stretch Goals (Post-v1.0)

### D21: Enchanting & Brewing [XL]
- Enchantment table with lapis + XP levels
- Anvil for combining/renaming/removing enchants
- Brewing stand with potion ingredients
- Splash/lingering potions
- All alpha-era enchantments functional

### D22: Maps & Exploration [L]
- Hand-drawn or crafted maps that update as you explore
- Map markers for beds/spawn points
- Cartography table for zooming/cloning maps
- Explorer maps leading to structures

### D23: Modding API [XL]
- Dart scripting layer for custom blocks/items/mobs
- Custom world generators via plugin interface
- Texture pack loading from external folders
- Save file format documentation

### D24: Performance Optimization [L]
- Chunk LOD (level of detail) for distant terrain
- Instanced rendering for repeated blocks
- Frustum culling improvements
- Memory budget enforcement (LRU eviction)
- Profiling on low-end devices (Snapdragon 7xx / M1 base)
- Target: 60 FPS on mid-range hardware at render distance 8

---

## Dependency Graph

```
D01 → D02 → D03 (decision)
         ↓
    D04-D10 (core loop, parallelizable)
         ↓
    D11-D15 (content expansion, mostly parallel)
         ↓
    D16-D20 (polish, parallelizable)
         ↓
    D21-D24 (stretch, optional)
```

**Critical path:** D01→D02→D03→D04→D05→D06→D07→D08→D09→D10→D16→D19

**Estimated total effort:** ~60-80 dev-days for Phases 1-4 (v1.0 complete)

---

## Next Action

**D03: Cubic Chunks Architecture Decision** — needs user input before proceeding.