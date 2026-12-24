// Terrain Playground presets: all worlds are cubic planets. Each preset layers
// planet size / relief overrides over `world` — nothing is lost to a fork.
import 'package:flutter_test/flutter_test.dart';
import 'package:voxel_game/voxel_game.dart';

import '../../../lib/game/playground/presets.dart';
import '../../../lib/game/spec/world.dart' show world;

void main() {
  test('the default world and every preset is a cubic planet', () {
    expect(world.planet, isNotNull, reason: 'all worlds are cubic planets');
    expect(worldPreset(world, 'default'), same(world));
    expect(applyPreset(world, const {}), same(world));
    expect(applyPreset(world, {'worldgen': 'no-such-preset'}), same(world));
  });

  test('every preset keeps the shipped world\'s data and configures a cubic planet', () {
    for (final id in kWorldPresets.keys) {
      final p = worldPreset(world, id);
      expect(p.planet, isNotNull, reason: '$id must be a cubic planet');
      if (id == 'flat') {
        expect(p.planet!.sideChunks, 20);
        expect(p.planet!.reliefBlocks, 0);
        expect(p.planet!.mountainHeight, 0);
        expect(p.planet!.valleyDepth, 0);
        expect(p.planet!.coreBlock, 'stone');
        expect(p.biomes.length, world.biomes.length);
        for (final b in p.biomes) {
          expect(b.top, 'grass');
          expect(b.under, 'dirt');
          expect(b.underDepth, 1);
        }
        continue;
      }
      expect(p.biomes.length, world.biomes.length, reason: '$id lost biomes');
      expect(p.ores.map((o) => o.block).toList(), world.ores.map((o) => o.block).toList());
      expect(p.structures.length, world.structures.length);
      expect(p.blockNames, containsAll(world.blockNames), reason: '$id dropped content ids');
    }
  });

  test('each planet preset adjusts size or relief', () {
    final compact = worldPreset(world, 'compact');
    expect(compact.planet!.sideChunks, lessThan(world.planet!.sideChunks));

    final large = worldPreset(world, 'large');
    expect(large.planet!.sideChunks, greaterThan(world.planet!.sideChunks));

    final giant = worldPreset(world, 'giant');
    expect(giant.planet!.sideChunks, greaterThan(large.planet!.sideChunks));

    final craggy = worldPreset(world, 'craggy');
    expect(craggy.planet!.reliefBlocks, greaterThan(8));
  });
}
