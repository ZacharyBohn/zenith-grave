// Recipes: how things are crafted.
import 'package:voxel_game/voxel_game.dart';

/// One furnace conversion (PROJECT.md "Material ranks"): [input] in slot 0,
/// any coal fuel feeding it from slot 1, [out] landing in slot 2 after
/// [seconds]. The game's `FurnaceSystem` runs these; nothing else does.
class SmeltSpec {
  const SmeltSpec(this.input, this.out, {this.seconds = 8.0});

  /// The item smelted (the raw ore or ingot).
  final String input;

  /// What comes out of the fire.
  final String out;

  /// Seconds one unit takes with fuel burning.
  final double seconds;
}

const recipes = [
    Recipe('planks', 4, {'log': 1}),
    Recipe('torch', 4, {'coal': 1, 'planks': 1}),
    Recipe('wooden_pickaxe', 1, {'planks': 5}),
    Recipe('bowl', 4, {'planks': 3}),
    Recipe('stew', 1, {'bowl': 1, 'apple': 1, 'mutton': 1}),
    Recipe('wool_cap', 1, {'wool': 3}),
    Recipe('wool_tunic', 1, {'wool': 5}),
    Recipe('door', 1, {'planks': 6}),
    Recipe('stairs', 4, {'planks': 6}),
    Recipe('bucket', 1, {'planks': 3}),
    Recipe('wooden_hoe', 1, {'planks': 3}),
    Recipe('bread', 1, {'wheat': 3}),
    Recipe('chest', 1, {'planks': 8}),
    Recipe('obsidian', 1, {'cobblestone': 4}),
    Recipe('flint_and_steel', 1, {'coal': 1, 'cobblestone': 1}),
    Recipe('wire', 8, {'coal': 2}),
    Recipe('lever', 1, {'cobblestone': 1, 'planks': 1}),
    Recipe('lamp', 1, {'torch': 1, 'planks': 4}),
    Recipe('tnt', 1, {'sand': 4, 'coal': 1}),
    Recipe('plate', 1, {'cobblestone': 2}),
    Recipe('piston', 1, {'planks': 3, 'cobblestone': 4, 'wire': 1}),
    Recipe('powered_rail', 6, {'planks': 2, 'cobblestone': 4, 'wire': 1}),
    Recipe('boat', 1, {'planks': 5}),
    Recipe('rail', 16, {'cobblestone': 6, 'planks': 1}),
    Recipe('minecart', 1, {'cobblestone': 5}),
    Recipe('fishing_rod', 1, {'planks': 3, 'wool': 2}),
    Recipe('glider', 1, {'wool': 6, 'planks': 2}),
    Recipe('bow', 1, {'planks': 3, 'wool': 3}),
    Recipe('arrow', 4, {'planks': 1, 'cobblestone': 1}),
    Recipe('shears', 1, {'cobblestone': 2}),
    Recipe('bed', 1, {'wool': 3, 'planks': 3}),
    // ── F5 material ranks (PROJECT.md "Material ranks") ────────────────────
    // Better tools by rank: each metal out-mines the one below.
    Recipe('stone_pickaxe', 1, {'planks': 2, 'cobblestone': 3}),
    Recipe('stone_axe', 1, {'planks': 2, 'cobblestone': 3}),
    Recipe('stone_shovel', 1, {'planks': 2, 'cobblestone': 1}),
    Recipe('iron_pickaxe', 1, {'planks': 2, 'iron_ingot': 3}),
    Recipe('iron_axe', 1, {'planks': 2, 'iron_ingot': 3}),
    Recipe('iron_shovel', 1, {'planks': 2, 'iron_ingot': 1}),
    Recipe('steel_pickaxe', 1, {'planks': 2, 'steel_ingot': 3}),
    Recipe('steel_axe', 1, {'planks': 2, 'steel_ingot': 3}),
    Recipe('steel_shovel', 1, {'planks': 2, 'steel_ingot': 1}),
    Recipe('diamond_pickaxe', 1, {'planks': 2, 'diamond': 3}),
    Recipe('diamond_axe', 1, {'planks': 2, 'diamond': 3}),
    Recipe('diamond_shovel', 1, {'planks': 2, 'diamond': 1}),
    Recipe('adamantium_pickaxe', 1, {'planks': 2, 'adamantium': 3}),
    Recipe('adamantium_axe', 1, {'planks': 2, 'adamantium': 3}),
    Recipe('adamantium_shovel', 1, {'planks': 2, 'adamantium': 1}),
    // Armour by rank.
    Recipe('iron_helmet', 1, {'iron_ingot': 5}),
    Recipe('iron_tunic', 1, {'iron_ingot': 8}),
    Recipe('iron_leggings', 1, {'iron_ingot': 7}),
    Recipe('iron_boots', 1, {'iron_ingot': 4}),
    Recipe('diamond_helmet', 1, {'diamond': 5}),
    Recipe('diamond_tunic', 1, {'diamond': 8}),
    Recipe('diamond_leggings', 1, {'diamond': 7}),
    Recipe('diamond_boots', 1, {'diamond': 4}),
    Recipe('adamantium_helmet', 1, {'adamantium': 5}),
    Recipe('adamantium_tunic', 1, {'adamantium': 8}),
    Recipe('adamantium_leggings', 1, {'adamantium': 7}),
    Recipe('adamantium_boots', 1, {'adamantium': 4}),
    // Compact blocks and back.
    Recipe('iron_block', 1, {'iron_ingot': 9}),
    Recipe('iron_ingot', 9, {'iron_block': 1}),
    Recipe('diamond_block', 1, {'diamond': 9}),
    Recipe('diamond', 9, {'diamond_block': 1}),
    Recipe('steel_block', 1, {'steel_ingot': 9}),
    Recipe('steel_ingot', 9, {'steel_block': 1}),
    Recipe('adamantium_block', 1, {'adamantium': 9}),
    Recipe('adamantium', 9, {'adamantium_block': 1}),
    // A furnace and the things that ride in it.
    Recipe('furnace', 1, {'cobblestone': 8}),
    Recipe('gravity_core', 1, {'diamond': 4, 'obsidian': 4}),
    // ── F3 spaceflight & Custom Ship Building ───────────────────────────────
    Recipe('scaffold', 8, {'planks': 2}),
    Recipe('space_door', 1, {'steel_ingot': 4, 'glass': 1}),
    Recipe('ship_core', 1, {'steel_block': 1, 'diamond': 2}),
    Recipe('driver_seat', 1, {'steel_ingot': 3, 'wool': 1}),
    Recipe('engine_core', 1, {'steel_block': 1, 'coal': 4}),
    Recipe('thruster_ventral', 2, {'steel_ingot': 4, 'coal': 2}),
    Recipe('thruster_rear', 2, {'steel_ingot': 4, 'iron_ingot': 2}),
    Recipe('rocket_fuel', 4, {'coal': 3}),
    Recipe('spaceship', 1, {'iron_block': 4, 'diamond': 2}),
  ];

  /// Smelting: what a furnace turns into what — slot 0 holds the input, coal
  /// in slot 1 is the fuel that feeds it (one coal per unit), and [out] lands
  /// in slot 2. Steel is iron smelted further; each recipe takes [seconds].
  const smelting = <SmeltSpec>[
    SmeltSpec('raw_iron', 'iron_ingot'),
    SmeltSpec('iron_ore', 'iron_ingot'),
    SmeltSpec('iron_ingot', 'steel_ingot', seconds: 12),
    SmeltSpec('sand', 'glass'),
    SmeltSpec('cobblestone', 'stone'),
  ];
