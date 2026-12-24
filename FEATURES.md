# Zenith Grave — Feature List

## Status: Collection Phase

This file collects all desired features. Next step: refine into individual, verifiable deliverables with acceptance criteria.

---

## Core Gameplay (Alpha-era voxel baseline)

### World & Terrain
- [ ] Infinite procedural terrain generation (horizontal X/Z)
- [ ] **Cubic chunks**: unlimited world height/depth via 3D chunk grid (16×16×16 sections loaded dynamically, not fixed 256-block column). Only limitation is 32-bit integer coordinate range.
- [ ] Biomes: plains, forest, desert, mountains, ocean, snowy/icy terrain
- [ ] Cave generation (3D noise-based)
- [ ] Ore distribution by depth (coal, iron, gold, diamond deeper)
- [ ] Natural structures: dungeons, mineshafts, villages (stretch)
- [ ] Water physics: flow, source blocks, infinite water exploit allowed
- [ ] Lava physics: flow, sets fire to flammable blocks
- [ ] Day/night cycle with sun/moon positioning

### Blocks & Items
- [ ] Basic building blocks: stone, cobblestone, dirt, grass, sand, gravel, wood planks, logs, leaves, glass, bricks, wool (all colors)
- [ ] Functional blocks: crafting table, furnace, chest, door (wood/iron), trapdoor, ladder, fence, stairs (wood/cobblestone), slab variants
- [ ] Redstone system: ore, dust, torch, lever, button, pressure plate (wood/stone), repeater, piston, sticky piston, dispenser, note block, redstone lamp
- [ ] Tools: wooden/stone/iron/diamond/gold pickaxe, axe, shovel, sword, hoe
- [ ] Armor: leather/iron/diamond full sets (helmet, chestplate, leggings, boots)
- [ ] Items: stick, flint, string, feather, egg, paper, book, bowl, bucket (empty/water/lava/milk), snowball, compass, map, fishing rod, shears, flint and steel, bow + arrows
- [ ] Food: bread, cooked meat (raw/cooked pork/beef/chicken), apples, golden apple, mushrooms, sugar, wheat/seeds
- [ ] Special: bed (skip night, set spawn), jukebox + music discs, enchantment table (stretch), brewing stand (stretch)

### Mobs
- [ ] Passive: cow, sheep (wool colors), chicken, pig, horse (stretch), ocelot (stretch)
- [ ] Hostile: zombie, skeleton, creeper, spider, cave spider, silverfish, endermen (stretch), ghast (Nether stretch), zombie pigman (Nether stretch)
- [ ] Slime (3 sizes, splits when killed)
- [ ] Mob AI: pathfinding, spawning conditions (light level for hostiles), despawning distance
- [ ] Tameable: wolf (becomes dog, follows player, attacks mobs)

### Player Mechanics
- [ ] Health system (10 hearts = 20 HP), death drops inventory (configurable), respawn at bed/spawn point
- [ ] Hunger system (20 hunger points + saturation), food exhaustion, sprinting drains hunger faster
- [ ] Inventory: 36 slots (9 hotbar + 27 main) + armor slots + offhand
- [ ] Crafting: 2×2 grid in inventory, 3×3 at crafting table. All alpha-era recipes.
- [ ] Smelting: furnace with fuel (coal/wood/planks), smelts ore→ingot, food→cooked, sand→glass
- [ ] Experience orbs: dropped by mobs/smeltng/mining, accumulate toward levels (no enchanting yet)
- [ ] Sprinting (double-tap forward or hold Ctrl), sneaking (hold Shift, prevents falling off edges)
- [ ] Swimming in water, drowning damage if submerged too long
- [ ] Fall damage based on distance fallen
- [ ] Fire/lava damage, extinguish by entering water
- [ ] Block placement/removal with raycast targeting, reach ~4–5 blocks
- [ ] Break speed varies by tool type and material hardness

### Multiplayer (deferred but stack supports it)
- [ ] Client-server architecture via dashwire networking
- [ ] Host/join worlds (voxel_game has this built-in)
- [ ] Player synchronization: position, block changes, mob states
- [ ] Chat system
- [ ] Server-side inventory validation

---

## Cubic Chunks Specifics

### Technical Requirements
- [ ] Chunk format: 16×16×16 cubic sections arranged in 3D grid (x, y, z coordinates)
- [ ] Dynamic vertical loading: only load Y-sections near player; unload distant ones
- [ ] No fixed world height limit (theoretical max: ±2 billion blocks via int32 coords)
- [ ] Configurable default spawn Y-level (e.g., surface at Y=64, but can build up to Y=1000+ or down to Y=-500+)
- [ ] Seamless transition between loaded/unloaded vertical sections (no visible seams/holes)
- [ ] Save/load preserves all Y-sections independently

### World Generation Adaptations
- [ ] Terrain heightmap still generates surface, but caves extend arbitrarily deep
- [ ] Ore veins generate at realistic depths (diamond rare below Y=-60, etc.)
- [ ] Structures (dungeons, mineshafts) can span multiple Y-sections
- [ ] Biome selection based on X/Z + temperature/humidity, independent of Y

### Performance Considerations
- [ ] Vertical chunk streaming prioritizes sections near player's Y-level
- [ ] Memory budget: limit total loaded chunks (e.g., 500–1000 across all axes)
- [ ] LRU eviction for chunks far from player in any axis
- [ ] Mesh rebuild only affects changed section + adjacent faces

---

## Texture Pack Requirements

### Resolution Standard
- [ ] **32×32 pixels per face** (default texture pack) — double vanilla's 16×16 for sharper visuals
- [ ] All blocks use 32×32 textures consistently
- [ ] Items/UI icons also scaled to 32×32 or higher where appropriate

### Texture Sources
- [ ] Option A: Custom-created 32×32 pack (pixel art style, cohesive aesthetic)
- [ ] Option B: Upscale existing open-source 16×16 pack with nearest-neighbor + manual touch-up
- [ ] Option C: Commission/create a faithful "voxel but HD" pack (think Faithful 32x but original)

### Texture Coverage (must include all of these at 32×32)
- [ ] Terrain: grass top/side, dirt, stone, cobblestone, sand, gravel, clay, snow, ice, water (animated), lava (animated), netherrack, soul sand, glowstone, obsidian, end stone
- [ ] Wood: oak log/planks/leaves, birch, spruce, jungle (each with top/side variants)
- [ ] Building: bricks, stone bricks, mossy cobblestone, bookshelf, wool (16 colors), glass, tinted glass
- [ ] Functional: crafting table (4 sides + top + front), furnace (front/lit/front), chest, door (wood/iron, upper/lower), trapdoor, ladder, fence, stairs, slab, pressure plate, button, lever, redstone components (dust/torch/repeater/piston/dispenser/note block/lamp)
- [ ] Ores: coal, iron, gold, diamond, redstone, lapis lazuli, emerald (each with stone background variant)
- [ ] Items/tools: all tool tiers × types (pickaxe/axe/shovel/sword/hoe), armor pieces, bow, arrow, fishing rod, shears, flint and steel, bucket variants, compass, map, clock, bed, boat, minecart, signs, paintings
- [ ] Food: all edible items with distinct icons
- [ ] Mobs: cow, sheep (undyed + dyed), chicken, pig, zombie, skeleton, creeper, spider, slime, wolf, ocelot — each needs front/side textures minimum
- [ ] UI: inventory slots, hotbar, crafting grid, health/hunger bars, experience bar, crosshair

### Texture Technical Specs
- [ ] PNG format with alpha channel support
- [ ] Atlas packing: combine multiple 32×32 textures into larger atlas (e.g., 512×512 or 1024×1024) to reduce draw calls
- [ ] Mipmapping enabled for distant chunks (prevents aliasing/shimmering)
- [ ] Anisotropic filtering optional for ground textures viewed at angle
- [ ] Normal maps optional (stretch: add depth to stone/brick without extra geometry)

---

## Quality-of-Life & Polish

### Visual
- [ ] Smooth lighting (not just blocky light levels) — flood-fill propagation with falloff
- [ ] Ambient occlusion at block corners (subtle darkening where blocks meet)
- [ ] Shadow casting from sun/moon/torches
- [ ] Particle effects: block break particles, footstep dust, rain/splash, portal particles, explosion smoke
- [ ] Weather: rain, snow, thunderstorms with lightning strikes
- [ ] Cloud rendering (volumetric or flat plane at fixed Y)
- [ ] Underwater fog/tint effect
- [ ] Lava glow illumination

### Audio
- [ ] Block break/place sounds (distinct per material: wood, stone, gravel, sand, glass, wool)
- [ ] Footstep sounds (varies by block type + whether sneaking)
- [ ] Mob sounds: idle, hurt, death, ambient (cave echoes, hostile growls)
- [ ] Environmental: cave ambience, water dripping, wind at high altitude
- [ ] Music: calm ambient tracks that play occasionally (C418-style or original compositions)
- [ ] UI sounds: inventory open/close, crafting success, level up, achievement/unlock chime

### UI/UX
- [ ] Main menu: singleplayer, multiplayer, options, credits
- [ ] World selection screen: create new (seed input, biome preset, cubic chunks toggle), delete, join
- [ ] Pause menu: resume, save & quit, options, achievements (stretch)
- [ ] Options: render distance, FOV, mouse sensitivity, volume sliders (master/music/sound/ambient), fullscreen toggle, vsync
- [ ] Debug overlay (F3): FPS, chunk count, player coords, biome name, light level, memory usage
- [ ] Screenshot functionality (F2): save to screenshots/ folder with timestamp filename
- [ ] Achievement system (stretch): "Taking Inventory", "Stone Age", "Getting an Upgrade", etc.

### Controls
- [ ] Keyboard + mouse: WASD movement, space jump, shift sneak, Ctrl sprint, E inventory, Q drop, F fullscreen, F1 hide UI, F2 screenshot, F3 debug, Esc pause
- [ ] Mouse look with pointer lock; configurable sensitivity
- [ ] Touch controls (mobile): virtual joystick, jump/sneak buttons, tap-to-mine/build, swipe-look
- [ ] Gamepad support (stretch): left stick move, right stick look, A jump, X build/mine, B sneak, Y inventory

---

## Stretch Goals (post-v1.0)

### Dimensions
- [ ] Nether: red rock dimension, fast travel via portals (1 block Nether = 8 blocks Overworld), unique mobs (ghast, zombie pigman), blaze rods, nether wart
- [ ] End: floating islands, Ender Dragon boss fight, endermen, elytra (stretch), shulker boxes (stretch)

### Advanced Mechanics
- [ ] Enchanting: enchantment table with lapis + levels, random enchants, anvil for combining/renaming
- [ ] Brewing: potion stand, ingredients, splash potions, lingering potions
- [ ] Villages/trading: villager professions, trade GUI, emerald currency
- [ ] Redstone contraptions: clocks, doors, farms, calculators (physics sandbox emergent behavior)
- [ ] Maps: hand-drawn or crafted maps that update as you explore

### Multiplayer Enhancements
- [ ] Dedicated server software (separate from client)
- [ ] World permissions: private/public/friends-only
- [ ] Player claims/protection (prevent griefing)
- [ ] Voice chat proximity (stretch, requires WebRTC integration)

### Modding/API
- [ ] Lua or Dart scripting layer for custom blocks/items/mobs
- [ ] Custom world generators via plugin API
- [ ] Texture pack loading from external folders (user-installable packs)
- [ ] Save file format documentation for third-party tools

---

## Out of Scope (explicitly excluded)

- Realistic graphics shaders (ray tracing, path tracing) — keep voxel aesthetic
- Physics simulation beyond voxel norms (no soft-body, no fluid dynamics sim)
- Procedural voice generation / AI NPCs
- Blockchain/NFT integration 😄
- VR support (unless explicitly requested later)

---

## Next Steps

1. **Review this list** — add/remove/modify anything missing or unwanted
2. **Refine into deliverables** — break each feature into verifiable units with acceptance criteria
3. **Prioritize** — group by dependency chain (what must exist before what)
4. **Estimate effort** — rough sizing for each deliverable (S/M/L/XL)
5. **Create sprint plan** — ordered sequence of deliverables to implement

Target: turn this into a tracked backlog with ~20–40 discrete deliverables, each completable in 1–3 days.