import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';
import 'package:voxel_game/voxel_game.dart';

import '../../../lib/game/systems/portal_link_system.dart';

/// PROJECT.md "Portal linking": two lit frames in the SAME world pair up and
/// stand-through travel crosses between them without leaving the dimension;
/// with only one frame lit, the spec's own cross-dimension trip runs instead.
const _portal = PortalSpec(frame: 'obsidian', portal: 'portal', lighter: 'flint', to: 'nether');

final _spec = VoxelGameSpec(
  blocks: [
    BlockType('stone', color: 0x808080, hardness: 1.5, tool: 'pickaxe'),
    BlockType('dirt', color: 0x74502F, hardness: 0.5, tool: 'shovel'),
    BlockType('grass', color: 0x4C9437, hardness: 0.6, tool: 'shovel', drop: 'stone'),
    BlockType('water', color: 0x3050C0, solid: false, alpha: 0.5, hardness: -1, drop: ''),
    BlockType('obsidian', color: 0x1A1028, hardness: 10, tool: 'pickaxe'),
    BlockType('portal', color: 0x8A2BE2, solid: false, alpha: 0.6, light: 11, hardness: -1, drop: ''),
    BlockType('netherrack', color: 0x6E2A2A, hardness: 0.4, tool: 'pickaxe'),
    BlockType('bedrock', color: 0x303030, hardness: -1),
  ],
  items: [ItemType('flint', color: 0x404040, stack: 1, durability: 10)],
  world: WorldGenSpec(
    terrain: TerrainRecipe.flat(20),
    seaLevel: 5,
    caves: CaveSpec.none,
    biomes: [Biome('plains', top: 'grass')],
  ),
  dimensions: {
    'nether': WorldGenSpec(
      terrain: TerrainRecipe.flat(40),
      seaLevel: 5,
      stone: 'netherrack',
      caves: CaveSpec.none,
      biomes: [Biome('wastes', top: 'netherrack')],
    ),
  },
  portals: [_portal],
  systems: () => [PortalLinkSystem()],
  seed: 7,
  sky: SkySpec.alwaysDay,
);

Future<void> _run(VoxelGame game, double seconds) async {
  for (var t = 0.0; t < seconds; t += 1 / 60) {
    game.frame(1 / 60);
    await Future<void>.delayed(Duration.zero);
  }
}

Future<VoxelGame> _start() async {
  final game = await VoxelGame.startHeadless(_spec);
  game.spawner.enabled = false;
  for (var i = 0; i < 600 && !game.ready; i++) {
    game.frame(1 / 60);
    await Future<void>.delayed(Duration.zero);
  }
  expect(game.ready, isTrue);
  return game;
}

/// An obsidian frame on the ground at [corner], hollow two wide and three tall.
void _frameAt(VoxelGame game, IVec3 corner) {
  for (var dx = -1; dx <= 2; dx++) {
    for (var dy = -1; dy <= 3; dy++) {
      final inside = dx >= 0 && dx <= 1 && dy >= 0 && dy <= 2;
      game.world.setBlockNamed(corner + IVec3(dx, dy, 0), inside ? 'air' : 'obsidian');
    }
  }
}

void main() {
  group('same-world portal links', () {
    test('two lit frames cross without changing dimension', () async {
      final game = await _start();
      final feet = IVec3.floor(game.player.position);
      final a = feet + const IVec3(0, 0, -4);
      final b = feet + const IVec3(24, 0, -4);
      _frameAt(game, a);
      _frameAt(game, b);
      expect(game.portals.lightWith('flint', a), isTrue);
      expect(game.portals.lightWith('flint', b), isTrue);
      await _run(game, 0.1); // lets the link system install its hook

      game.player.position = Vector3(a.x + 0.5, a.y.toDouble(), a.z + 0.5);
      await _run(game, 2.6);
      expect(game.travelState, isNot(isA<Charging>()));
      expect(game.dimension, 'world', reason: 'a link stays in this dimension');
      final arrived = IVec3.floor(game.player.position);
      expect((arrived.x - b.x).abs() <= 2 && (arrived.z - b.z).abs() <= 2, isTrue,
          reason: 'the player stands at the other frame\'s column ($arrived vs $b)');
    });

    test('one lit frame alone still goes to the nether', () async {
      final game = await _start();
      final feet = IVec3.floor(game.player.position);
      final a = feet + const IVec3(0, 0, -4);
      _frameAt(game, a);
      expect(game.portals.lightWith('flint', a), isTrue);
      await _run(game, 0.1);

      game.player.position = Vector3(a.x + 0.5, a.y.toDouble(), a.z + 0.5);
      await _run(game, 2.6);
      expect(game.travelState, isNot(isA<Charging>()));
      expect(game.dimension, 'nether', reason: 'no partner frame: the spec trip runs');
    });
  });
}