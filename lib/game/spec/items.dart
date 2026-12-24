// Items, projectiles, mining rules and status effects.
import 'package:voxel_game/voxel_game.dart';

  // 2. Items that are not blocks — tools, food (eaten with use), armour (worn with use), a door
  //    (placing its block), buckets, a hoe, seeds (placing wheat) — and how to craft things.

const items = [
    ItemType('coal', color: 0x202020),
    ItemType('wooden_pickaxe', color: 0xB08850, tool: 'pickaxe', tier: 1, stack: 1, durability: 60, damage: 2),
    ItemType('wool', color: 0xEEEEEE),
    ItemType('apple', color: 0xD03A2A, food: Food(hunger: 4)),
    ItemType('mutton', color: 0xC8705A, food: Food(hunger: 6)),
    ItemType('bowl', color: 0x9A7040),
    ItemType(
      'stew',
      color: 0xA0683A,
      stack: 1,
      food: Food(hunger: 6, heal: 4, effect: 'regeneration', seconds: 8, leaves: 'bowl'),
    ),
    ItemType('wool_cap', color: 0xE8E8E8, stack: 1, armor: Armor('head', 1), shape: ItemShape.cap),
    ItemType('wool_tunic', color: 0xE8E8E8, stack: 1, armor: Armor('chest', 3)),
    ItemType('door', color: 0x9A7040, block: 'door_z', stack: 16),
    // A bucket scoops a water source with use, and pours it back.
    ItemType('bucket', color: 0x8A6A40, stack: 16, bucket: Bucket.empty({'water': 'water_bucket'})),
    ItemType('water_bucket', color: 0x3366CC, stack: 1, bucket: Bucket.full('water', empties: 'bucket')),
    ItemType('wooden_hoe', color: 0xB08850, tool: 'hoe', tier: 1, stack: 1, durability: 60),
    ItemType('seeds', color: 0x7FA040, block: 'wheat_0'),
    ItemType('wheat', color: 0xD8BE50),
    ItemType('bread', color: 0xB8864A, food: Food(hunger: 5)),
    ItemType('flint_and_steel', color: 0x5A5A60, stack: 1, durability: 64),
    // A boat: put on water with use, ridden by a use on it, left with sneak, broken by a swing.
    ItemType('boat', color: 0x8C6133, stack: 1),
    // A minecart: put on a rail with use, ridden by a use on it and pushed with the move keys along its way.
    ItemType('minecart', color: 0x8C8C94, stack: 1),
    // A fishing rod: cast at water with use, and use again when something bites (the `fishing` below).
    ItemType('fishing_rod', color: 0x9E7340, stack: 1),
    ItemType('raw_fish', color: 0x99B3BF, food: Food(hunger: 2)),
    // Carried in the bag, it glides: hold G (or the button on a phone) in the air.
    ItemType('glider', color: 0xD04A30, stack: 1, glider: Glider()),
    // A bow shoots an arrow (the `shots` below) with attack, one of them spent from the bag.
    ItemType(
      'bow',
      color: 0x8A6034,
      stack: 1,
      durability: 200,
      launcher: Launcher(shot: 'arrow', ammo: 'arrow'),
    ),
    ItemType('arrow', color: 0xC8B090),
    // Shears: a use on a sheep shears it of its wool, which grows back; they cut leaves at once.
    ItemType('shears', color: 0xC8C8D0, tool: 'shears', stack: 1, durability: 120),
    // A bucket used on a cow is milk, which cures poison and burning and leaves the bucket.
    ItemType('milk_bucket', color: 0xF4F4F0, stack: 1, food: Food(heal: 2, cures: true, leaves: 'bucket')),
    // A compass: use with it in hand says where the player stands and which way they face, with a pulse (the `itemUses` below).
    ItemType('compass', color: 0xB0B8C0, stack: 1),
    // ── F5 materials (PROJECT.md "Material ranks") ─────────────────────────
    // Ore drops and ingots. Smelting turns raw_iron into iron_ingot and two
    // coals into steel; every metal below its rank in the world needs a better
    // pickaxe than wood.
    ItemType('raw_iron', color: 0xC8A890),
    ItemType('iron_ingot', color: 0xE8E0D8),
    ItemType('steel_ingot', color: 0xB8C0C8),
    ItemType('diamond', color: 0x5AE8E8),
    ItemType('adamantium', color: 0x9A8AE8),
    ItemType('ash', color: 0x555555, stack: 64), // furnace byproduct of ore smelting (PROJECT.md Material Ranks)
    // Tool ranks: tier gates the world's ores (engine `Ores` + block tiers);
    // speed is relative mining rate, durability uses.
    ItemType('stone_pickaxe', color: 0x8A8478, tool: 'pickaxe', tier: 2, stack: 1, durability: 132, damage: 3),
    ItemType('iron_pickaxe', color: 0xE8E0D8, tool: 'pickaxe', tier: 3, stack: 1, durability: 251, damage: 4),
    ItemType('steel_pickaxe', color: 0xB8C0C8, tool: 'pickaxe', tier: 4, stack: 1, durability: 373, damage: 5),
    ItemType('diamond_pickaxe', color: 0x5AE8E8, tool: 'pickaxe', tier: 5, stack: 1, durability: 1562, damage: 6),
    ItemType('adamantium_pickaxe', color: 0x9A8AE8, tool: 'pickaxe', tier: 6, stack: 1, durability: 2031, damage: 7),
    ItemType('stone_axe', color: 0x8A8478, tool: 'axe', tier: 2, stack: 1, durability: 132, damage: 4),
    ItemType('iron_axe', color: 0xE8E0D8, tool: 'axe', tier: 3, stack: 1, durability: 251, damage: 5),
    ItemType('steel_axe', color: 0xB8C0C8, tool: 'axe', tier: 4, stack: 1, durability: 373, damage: 6),
    ItemType('diamond_axe', color: 0x5AE8E8, tool: 'axe', tier: 5, stack: 1, durability: 1562, damage: 7),
    ItemType('adamantium_axe', color: 0x9A8AE8, tool: 'axe', tier: 6, stack: 1, durability: 2031, damage: 8),
    ItemType('stone_shovel', color: 0x8A8478, tool: 'shovel', tier: 2, stack: 1, durability: 132, damage: 2),
    ItemType('iron_shovel', color: 0xE8E0D8, tool: 'shovel', tier: 3, stack: 1, durability: 251, damage: 3),
    ItemType('steel_shovel', color: 0xB8C0C8, tool: 'shovel', tier: 4, stack: 1, durability: 373, damage: 4),
    ItemType('diamond_shovel', color: 0x5AE8E8, tool: 'shovel', tier: 5, stack: 1, durability: 1562, damage: 5),
    ItemType('adamantium_shovel', color: 0x9A8AE8, tool: 'shovel', tier: 6, stack: 1, durability: 2031, damage: 6),
    // Armour by rank — the engine's Armor slots; points reduce incoming damage.
    ItemType('iron_helmet', color: 0xE8E0D8, stack: 1, armor: Armor('head', 2)),
    ItemType('iron_tunic', color: 0xE8E0D8, stack: 1, armor: Armor('chest', 5)),
    ItemType('iron_leggings', color: 0xE8E0D8, stack: 1, armor: Armor('legs', 4)),
    ItemType('iron_boots', color: 0xE8E0D8, stack: 1, armor: Armor('feet', 2)),
    ItemType('diamond_helmet', color: 0x5AE8E8, stack: 1, armor: Armor('head', 3)),
    ItemType('diamond_tunic', color: 0x5AE8E8, stack: 1, armor: Armor('chest', 7)),
    ItemType('diamond_leggings', color: 0x5AE8E8, stack: 1, armor: Armor('legs', 5)),
    ItemType('diamond_boots', color: 0x5AE8E8, stack: 1, armor: Armor('feet', 3)),
    ItemType('adamantium_helmet', color: 0x9A8AE8, stack: 1, armor: Armor('head', 4)),
    ItemType('adamantium_tunic', color: 0x9A8AE8, stack: 1, armor: Armor('chest', 8)),
    ItemType('adamantium_leggings', color: 0x9A8AE8, stack: 1, armor: Armor('legs', 6)),
    ItemType('adamantium_boots', color: 0x9A8AE8, stack: 1, armor: Armor('feet', 4)),
    // ── F3 spaceflight & F6 portals ─────────────────────────────────────────
    // Airtight 2-high space airlock door item.
    ItemType('space_door', color: 0x5A6E82, block: 'space_door_z', stack: 16),
    // Legacy prefab spaceship item (kept for compatibility with saved worlds/recipes).
    ItemType('spaceship', color: 0xDCE2E8, stack: 1),
    // F6 linked portals need no item of their own: light a second obsidian
    // frame with flint and steel within reach and the pair links (F6).
  ];
  // What the bow looses: fast, falling, six points of damage.

const shots = {'arrow': ProjectileSpec(speed: 36, gravity: 14, damage: 6, life: 5)};
const mining = MiningRules(
    // Tier speeds cover the whole rank ladder — hands (tier 0) through wood to
    // adamantium (tier 6); the engine default stops at tier 4, and diamond or
    // better would index off the end of it. (PROJECT.md "Material ranks".)
    tierSpeed: [1.0, 2.0, 4.0, 6.0, 9.0, 12.0, 16.0],
    cuts: {
      'shears': {'leaves'},
    },
  );
  // Status effects: what a food starts, what the player carries.

const effects = [
    EffectType('regeneration', 'Regeneration', 0.9, 0.35, 0.55, period: 2.0, heal: 1.0),
    EffectType('poison', 'Poison', 0.3, 0.6, 0.2, period: 1.5, damage: 1.0, bad: true),
    // What the wisp's fire does to the player (a creature it hits burns by the kit's own rule).
    EffectType('burning', 'Burning', 1.0, 0.45, 0.1, period: 1.0, damage: 1.0, bad: true),
  ];
