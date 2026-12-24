// Smoke test for the game's content definition: the spec in lib/game/spec/ must
// describe a playable world — blocks, and biomes that only reference blocks the
// game actually ships.

import 'package:flutter_test/flutter_test.dart';
import 'package:zenith_grave/game/playground/presets.dart';
import 'package:zenith_grave/game/spec/game_spec.dart' as app;
import 'package:voxel_game/voxel_game.dart';

void main() {
  test('the game spec defines a playable world', () {
    expect(app.game.blocks, isNotEmpty);
    expect(app.game.world.biomes, isNotEmpty);
    final shipped = app.game.blocks.map((b) => b.id).toSet();
    for (final biome in app.game.world.biomes) {
      expect(shipped.contains(biome.top), isTrue, reason: '${biome.name} tops with an unknown block');
    }
  });

  test('recipes only reference things the world contains', () {
    final known = {...app.game.blocks.map((b) => b.id), ...app.game.items.map((i) => i.id)};
    for (final recipe in app.game.recipes) {
      expect(known.contains(recipe.result), isTrue, reason: 'recipe outputs ${recipe.result}');
      for (final ingredient in recipe.ingredients.keys) {
        expect(known.contains(ingredient), isTrue, reason: 'recipe needs $ingredient');
      }
    }
  });

  test('terrain playground, cubic planet preset, and spaceship are wired in', () {
    expect(app.game.screens.containsKey('playground'), isTrue);
    expect(app.game.actions.any((a) => a.id == 'playground'), isTrue);
    expect(app.game.player.startingItems['scaffold'], greaterThanOrEqualTo(1));
    expect(app.game.player.startingItems['steel_block'], greaterThanOrEqualTo(1));
    expect(app.game.player.startingItems['glass'], greaterThanOrEqualTo(1));
    expect(app.game.player.startingItems['space_door'], greaterThanOrEqualTo(1));
    expect(app.game.player.startingItems['ship_core'], greaterThanOrEqualTo(1));
    expect(app.game.player.startingItems['driver_seat'], greaterThanOrEqualTo(1));
    expect(app.game.player.startingItems['engine_core'], greaterThanOrEqualTo(1));
    expect(app.game.player.startingItems['thruster_ventral'], greaterThanOrEqualTo(1));
    expect(app.game.player.startingItems['thruster_rear'], greaterThanOrEqualTo(1));

    final planetSpec = worldPreset(app.game.world, 'planet');
    expect(planetSpec.planet, isNotNull);
    expect(planetSpec.planet!.coreBlock, 'gravity_core');
    expect(planetSpec.copyWith(clearPlanet: true).planet, isNull);

    // Chest and furnace have distinct top/side/front tiles; snow stays in low tile range.
    final chestTiles = app.game.blockTiles!['chest']!;
    expect(chestTiles.length, 4);
    expect(chestTiles[0], isNot(chestTiles[3]), reason: 'chest top should not be chest front');
    expect(chestTiles[1], isNot(chestTiles[3]), reason: 'chest side should not be chest front');
    expect(app.game.blockTiles!['snow']!.first, lessThan(256));
  });

  test('flat 20x20 world starts cleanly with all spec validations', () async {
    final flatSpec = app.game.copyWith(world: worldPreset(app.game.world, 'flat'));
    final g = await VoxelGame.startHeadless(flatSpec, loadRadius: 2);
    expect(g.world.generator.spec.planet!.sideChunks, 20);
    g.dispose();
  });
}