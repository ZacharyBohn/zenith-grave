// World generation: terrain, dimensions, portals, signals, sky, loot and sounds.

import 'package:voxel_game/voxel_game.dart';

  // 3. The world: biomes chosen by climate (the first that holds), what covers their ground, the trees they
  //    grow by weight and the plants, dark stone in the deep, ores, and structures built of the game's blocks.

const world = WorldGenSpec(
    bedrock: 'stone',
    planet: PlanetSpec(
      sideChunks: 8,
      coreBlock: 'gravity_core',
      reliefBlocks: 8,
      mountainHeight: 20,
      mountainFrequency: 0.45,
      mountainSharpness: 1.5,
      valleyDepth: 8,
      seaOffset: -2,
      biomesEnabled: true,
    ),
    biomes: [
      Biome(
        'peaks',
        top: 'stone',
        climate: Climate.highlands,
        covers: [Cover('gravel', perMille: 250)],
        trees: [TreeSpec.spruce(log: 'spruce_log', leaves: 'spruce_leaves', belowY: 96)],
        treeChance: 20,
        precipitation: Precipitation.snow,
      ),
      Biome(
        'tundra',
        top: 'grass',
        under: 'dirt',
        climate: Climate.cold,
        trees: [TreeSpec.spruce(log: 'spruce_log', leaves: 'spruce_leaves')],
        treeChance: 37,
        ice: 'ice',
        precipitation: Precipitation.snow,
      ),
      Biome(
        'desert',
        top: 'sand',
        climate: Climate.hotDry,
        plants: [Plant('cactus', perMille: 12, height: 2, maxHeight: 3)],
        precipitation: Precipitation.none,
      ),
      Biome(
        'swamp',
        top: 'grass',
        under: 'dirt',
        climate: Climate(minTemperature: 0.1, minHumidity: 0.42, maxHeight: 52),
        covers: [Cover('mud', perMille: 400, patch: 2)],
        pools: Pools(bed: 'mud'),
        trees: [TreeSpec(TreeShape.willow, log: 'log', leaves: 'leaves', minHeight: 9, maxHeight: 11)],
        treeChance: 27,
        // The low ground a swamp grows on is pressed flat, two blocks over the sea.
        flats: Flats(),
        plants: [Plant('reeds', perMille: 550, byWater: true), Plant('tall_grass', perMille: 280)],
      ),
      Biome(
        'jungle',
        top: 'grass',
        under: 'dirt',
        climate: Climate.hotWet,
        trees: [
          TreeSpec(TreeShape.jungle, log: 'log', leaves: 'leaves', minHeight: 16, maxHeight: 22, weight: 3),
          TreeSpec.oak(log: 'log', leaves: 'leaves'),
        ],
        treeChance: 47,
        plants: [Plant('melon', perMille: 12, spread: 2), Plant('tall_grass', perMille: 300)],
      ),
      Biome(
        'forest',
        top: 'grass',
        under: 'dirt',
        climate: Climate.wet,
        trees: [
          TreeSpec.oak(log: 'log', leaves: 'leaves', weight: 7),
          TreeSpec(TreeShape.bigOak, log: 'log', leaves: 'leaves', minHeight: 14, maxHeight: 18, weight: 3),
        ],
        treeChance: 90,
      ),
      Biome(
        'plains',
        top: 'grass',
        under: 'dirt',
        trees: [TreeSpec.oak(log: 'log', leaves: 'leaves')],
        treeChance: 12,
        plants: [Plant('tall_grass', perMille: 60)],
      ),
    ],
    ocean: Biome('ocean', top: 'sand', covers: [Cover('gravel', perMille: 200)]),
    beach: Biome('beach', top: 'sand'),
    // Where it is colder still, the shore is snow and the shallows freeze.
    shores: [
      Biome(
        'frozen_shore',
        top: 'gravel',
        under: 'sand',
        climate: Climate(maxTemperature: -0.4),
        ice: 'ice',
        precipitation: Precipitation.snow,
      ),
    ],
    strata: [Stratum('dark_stone', belowY: 22)],
    // F5 material ranks: coal everywhere, iron below 64, diamond below 30, and
    // adamantium only in the dark stone of the deep (y < 16) — the host filter.
    ores: [
      Ore('coal_ore', share: 0.11),
      Ore('iron_ore', share: 0.09, belowY: 64),
      Ore('diamond_ore', share: 0.05, belowY: 30),
      Ore('adamantium_ore', share: 0.04, belowY: 16, host: 'dark_stone'),
    ],
    structures: [
      StructureSpec('village', _village, chance: 0.4, biomes: ['plains', 'forest']),
      StructureSpec('mine', _mine, chance: 0.3, regionChunks: 5, biomes: ['plains', 'forest', 'peaks', 'tundra']),
      StructureSpec('dungeon', _dungeon, chance: 0.4),
      StructureSpec('tower', _tower, chance: 0.25, regionChunks: 4),
      StructureSpec('camp', _camp, chance: 0.2, regionChunks: 4),
      StructureSpec('ruins', _ruins, chance: 0.3, regionChunks: 3, biomes: ['plains', 'forest', 'jungle']),
      StructureSpec('well', _well, chance: 0.2, regionChunks: 3, biomes: ['plains', 'desert']),
      StructureSpec('temple', _temple, chance: 0.5, regionChunks: 4, biomes: ['desert']),
    ],
  );
  // Another dimension, a world of its own from the same seed: one great cave between a bedrock floor and roof,
  // a lava sea, soul sand where it is wet, glowstone hanging from the ceilings. No sky falls in it.

const dimensions = {
    'underworld': WorldGenSpec(
      cavern: CavernSpec(hangs: [Plant('glowstone', perMille: 40, height: 2)]),
      stone: 'hellstone',
      water: 'lava',
      seaLevel: 28,
      bedrock: 'bedrock',
      caves: CaveSpec.none,
      biomes: [
        Biome('soul_valley', top: 'soul_sand', climate: Climate.wet, precipitation: Precipitation.none),
        Biome('wastes', top: 'hellstone', precipitation: Precipitation.none),
      ],
      ores: [
        Ore('coal_ore', share: 0.05),
        Ore('iron_ore', share: 0.07, belowY: 24),
        Ore('diamond_ore', share: 0.03, belowY: 12),
      ],
    ),
  };
  // The way there: an obsidian frame around a hollow 2 wide and 3 tall, lit with flint and steel; two seconds
  // in it and the player crosses, a frame built on the far side for the way back.

const portals = [PortalSpec(frame: 'obsidian', portal: 'portal', lighter: 'flint_and_steel', to: 'underworld')];
  // Circuits: a lever powers a wire, and what the wire touches answers — a lamp lights, a piston pushes the block
  // in front of it, a run of powered rails lights up, TNT is lit (and lights the TNT its blast reaches).

const signals = SignalSpec(
    wire: ('wire', 'wire_lit'),
    levers: {'lever': 'lever_on'},
    plates: {'plate'},
    lamps: {'lamp': 'lamp_lit'},
    explosives: {'tnt': Explosive()},
    pistons: {
      'piston': 'piston_out',
      'piston_e': 'piston_e_out',
      'piston_s': 'piston_s_out',
      'piston_w': 'piston_w_out',
    },
    poweredRails: {'powered_rail': 'powered_rail_on', 'powered_rail_ns': 'powered_rail_ns_on'},
  );
  // The weather: rain and storms rolled every few minutes (snow where a biome's precipitation is snow). The
  // underworld has a sky of its own: no sun, a dark red, and a haze closing in.

const sky = SkySpec(
    weather: WeatherSpec(),
    dimensions: {
      'underworld': DimensionSky(
        StillSky(zenith: 0x0F0303, horizon: 0x470D08, ground: 0x1F0505, ambient: 0xFF8C6B),
        haze: Haze(0x4C0F0A, 0.014),
      ),
    },
  );
  // What a structure's chests hold, in place of an empty chest's nothing; a dungeon's may hold a weapon with a
  // bonus to its damage.

const structureLoot = {
    'temple': StructureLoot(
      LootTable([
        LootEntry('bread', 1, 3, 0.8),
        LootEntry('arrow', 4, 12, 0.7),
        LootEntry('tnt', 1, 2, 0.5),
        LootEntry('coal', 2, 6, 0.6),
      ]),
      bonus: LootBonus(['bow', 'wooden_pickaxe']),
    ),
    'dungeon': StructureLoot(
      LootTable([LootEntry('arrow', 6, 14, 0.8), LootEntry('bread', 1, 2, 0.6), LootEntry('glider', 1, 1, 0.15)]),
      bonus: LootBonus(['bow']),
    ),
  };
  // Music written as notes, synthesised at first play (no files): the meadow's by day and by night, wherever no
  // other plays (the jungle and the plains share it); its own in the desert, the snow and the swamp; the deep's
  // underground and the underworld's all through it. A recording put in the assets as `asset:` plays instead.

const sounds = SoundSpec(
    music: MusicSpec(
      tracks: {
        'meadow': MusicTrack(score: StockMusic.pastoral, title: 'Meadow'),
        'dunes': MusicTrack(score: StockMusic.arid, title: 'Dunes'),
        'frost': MusicTrack(score: StockMusic.frozen, title: 'Frost'),
        'marsh': MusicTrack(score: StockMusic.murky, title: 'Marsh'),
        'deep': MusicTrack(score: StockMusic.cavern, title: 'Deep'),
        'underworld': MusicTrack(score: StockMusic.infernal, title: 'Underworld'),
      },
      day: 'meadow',
      cave: 'deep',
      biomes: {'desert': 'dunes', 'tundra': 'frost', 'peaks': 'frost', 'swamp': 'marsh'},
      dimensions: {'underworld': 'underworld'},
    ),
  );

// The stock structures, each built of the game's blocks by name; a block left out is left out of the structure.
const _village = Village(
  floor: 'cobblestone',
  walls: 'planks',
  corners: 'log',
  roof: 'planks',
  path: 'gravel',
  wellRim: 'stone_bricks',
  water: 'water',
  roofRim: 'slab',
  window: 'glass',
  chest: 'chest',
  torch: 'torch',
  light: 'glowstone',
  farm: VillageFarm(soil: 'dirt', tilled: 'farmland', crop: 'wheat_2', fence: 'fence', torch: 'torch'),
);
const _mine = Mine(
  frame: 'cobblestone',
  posts: 'fence',
  roof: 'planks',
  ladder: 'ladder',
  beams: 'log',
  walls: 'cobblestone',
  rail: 'rail',
  light: 'torch',
  chest: 'chest',
  veins: {'coal_ore': 15},
);
const _dungeon = Dungeon(
  walls: 'stone_bricks',
  mossy: 'mossy_bricks',
  ladder: 'ladder',
  light: 'glowstone',
  chest: 'chest',
);
const _tower = Tower(walls: 'stone_bricks', mossy: 'mossy_bricks', floor: 'planks', ladder: 'ladder', chest: 'chest');
const _camp = Camp(cloth: 'planks', poles: 'log', chest: 'chest', light: 'torch');
const _ruins = Ruins(
  floor: 'cobblestone',
  ground: 'grass',
  walls: 'stone_bricks',
  mossy: 'mossy_bricks',
  plants: ['tall_grass'],
  chest: 'chest',
);
const _well = Well(rim: 'cobblestone', water: 'water', posts: 'fence', roof: 'planks');
// A desert temple: two chests in a chamber under a step pyramid, and a plate in its floor over TNT.
const _temple = Temple(stone: 'sandstone', chest: 'chest', light: 'glowstone', plate: 'plate', trap: 'tnt');
