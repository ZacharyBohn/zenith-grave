import 'package:flutter_test/flutter_test.dart';
import 'package:voxel_game/voxel_game.dart';

// Mirror of the _spec used by settings_test.
const _spec = VoxelGameSpec(
  blocks: [
    BlockType('stone', color: 0x808080, hardness: 1.5, tool: 'pickaxe'),
    BlockType('dirt', color: 0x74502F, hardness: 0.5, tool: 'shovel'),
    BlockType('grass', color: 0x4C9437, hardness: 0.6, tool: 'shovel', drop: 'dirt'),
    BlockType.liquid('water', color: 0x3366CC),
    BlockType.liquid('water_flow', color: 0x3366CC, kind: 'water', source: false),
  ],
  world: WorldGenSpec(
    terrain: TerrainRecipe.flat(20),
    seaLevel: 5,
    caves: CaveSpec.none,
    biomes: [Biome('plains', top: 'grass', under: 'dirt')],
  ),
);

void main() {
  test('shrink diagnostics', () async {
    final game = await VoxelGame.startHeadless(_spec);
    game.spawner.enabled = false;
    for (var i = 0; i < 2000 && !game.filled; i++) {
      game.frame(1 / 60);
      await Future<void>.delayed(Duration.zero);
    }
    expect(game.filled, isTrue);
    print('filled at R=${game.world.loadRadius} chunks=${game.world.loadedChunkCount}');

    game.applySettings(game.settings.value.copyWith(renderDistance: 4));
    for (var i = 0; i < 2000 && !game.filled; i++) {
      game.frame(1 / 60);
      await Future<void>.delayed(Duration.zero);
    }
    expect(game.filled, isTrue);
    print('filled at R=4 chunks=${game.world.loadedChunkCount}');

    game.applySettings(game.settings.value.copyWith(renderDistance: 2));
    for (var i = 0; i < 60; i++) {
      game.frame(1 / 60);
      await Future<void>.delayed(Duration.zero);
      if (i < 5 || !game.filled) {
        print('frame $i filled=${game.filled} idle=${game.world.isIdle} '
            'chunks=${game.world.loadedChunkCount}');
      }
    }
    expect(game.filled, isTrue);
    game.dispose();
  });
}