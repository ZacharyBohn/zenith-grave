// PROJECT.md "Material Ranks" spec integrity, data-level: every rung of the
// ladder resolves against the shipped content and gates mining correctly —
// recipe/smelt chains connect, the tier-speed table reaches adamantium, and
// ores demand the rank their `tier` asks for.
import 'package:flutter_test/flutter_test.dart';
import 'package:voxel_game/voxel_game.dart';

import '../../../lib/game/spec/blocks.dart' as app; // blocks + ores
import '../../../lib/game/spec/items.dart' as appi; // items + mining rules
import '../../../lib/game/spec/recipes.dart' as appr; // crafting + smelting

BlockType _block(String id) => app.blocks.firstWhere((b) => b.id == id);
ItemType _item(String id) => appi.items.firstWhere((i) => i.id == id);

void main() {
  test('every recipe and smelt resolves against the shipped content', () {
    final ids = <String>{for (final b in app.blocks) b.id, for (final i in appi.items) i.id};
    for (final r in appr.recipes) {
      expect(ids, contains(r.result), reason: "'${r.result}' crafts into the void");
      for (final ing in r.ingredients.keys) {
        expect(ids, contains(ing), reason: "'$ing' feeds '${r.result}' but is not content");
      }
    }
    final smelt = <String, appr.SmeltSpec>{for (final s in appr.smelting) s.input: s};
    for (final s in appr.smelting) {
      expect(ids, contains(s.input));
      expect(ids, contains(s.out), reason: '${s.input} smelts into unknown ${s.out}');
    }
    // The steel path and the ash byproduct of the ranks.
    expect(smelt['iron_ore']!.out, 'iron_ingot');
    expect(smelt['iron_ingot']!.out, 'steel_ingot', reason: 'steel is a deep smelt of iron');
    expect(smelt['iron_ingot']!.seconds, 12.0);
    expect(ids, contains('ash'), reason: 'the furnace byproduct ships as an item');
    // Adamantium's way in: the ore drops its ingot directly (blocks.dart).
    expect(_block('adamantium_ore').drop, 'adamantium');
  });

  test('the tier table reaches adamantium and every rank mines faster', () {
    final stone = _block('stone'); // tool: pickaxe, tier 1 — everyone can cut it
    var prev = double.infinity;
    for (final id in ['wooden_pickaxe', 'stone_pickaxe', 'iron_pickaxe', 'steel_pickaxe', 'diamond_pickaxe', 'adamantium_pickaxe']) {
      final t = appi.mining.mineTime(stone, _item(id));
      expect(t, greaterThan(0), reason: '$id mines stone');
      expect(t, lessThanOrEqualTo(prev), reason: '$id is not faster than its predecessor');
      prev = t;
    }
    // The engine default stops at tier 4; the shipped table must cover tier 6.
    expect(appi.mining.tierSpeed.length, greaterThanOrEqualTo(7));
  });

  test('ores gate on rank: adamantium needs a steel pick or better', () {
    final ore = _block('adamantium_ore'); // tool: pickaxe, tier 4
    for (final id in ['wooden_pickaxe', 'stone_pickaxe', 'iron_pickaxe']) {
      expect(appi.mining.mineTime(ore, _item(id)), lessThan(0), reason: '$id is below the gate');
      expect(appi.mining.drops(ore, _item(id)), isFalse);
    }
    var prev = double.infinity;
    for (final id in ['steel_pickaxe', 'diamond_pickaxe', 'adamantium_pickaxe']) {
      final t = appi.mining.mineTime(ore, _item(id));
      expect(t, greaterThan(0), reason: '$id clears the gate');
      expect(appi.mining.drops(ore, _item(id)), isTrue);
      expect(t, lessThanOrEqualTo(prev));
      prev = t;
    }
    // The bare hand cannot take it at all.
    expect(appi.mining.mineTime(ore, null), lessThan(0));
  });
}