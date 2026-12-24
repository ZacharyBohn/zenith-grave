import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';
import 'package:voxel_game/voxel_game.dart';

import '../../../lib/game/systems/portal_link_system.dart';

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

Future<VoxelGame> _start({SavedWorld? save}) async {
  final game = await VoxelGame.startHeadless(_spec, save: save);
  game.spawner.enabled = false;
  for (var i = 0; i < 600 && !game.ready; i++) {
    game.frame(1 / 60);
    await Future<void>.delayed(Duration.zero);
  }
  expect(game.ready, isTrue);
  // Let spawn portals build and sync.
  for (var i = 0; i < 60; i++) {
    game.frame(1 / 60);
    await Future<void>.delayed(Duration.zero);
  }
  return game;
}

void main() {
  test('portals are saved on save and loaded identically on reload with no duplicates', () async {
    final dir = Directory.systemTemp.createTempSync('portal_persist_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final saves = WorldSaves(dir);

    // 1. Fresh world builds spawn portals once and syncs 2 linked portals.
    final first = await _start();
    final portalId = first.world.blocks.indexOf('portal');
    final firstSystem = first.system<PortalLinkSystem>();
    expect(firstSystem.activeLinks, hasLength(2));
    final originalCenters = firstSystem.activeLinks.map((l) => l.center.clone()).toList()
      ..sort((a, b) => a.x.compareTo(b.x));
    final originalPortalCells = first.world.editedCellsOf(portalId).toSet();
    expect(originalPortalCells, hasLength(12)); // two 2x3 portal hollows

    // Move the player away from spawn before saving (the exact trigger of the old bug).
    first.player.position = first.player.position + Vector3(8, 0, -5);
    saves.save(first, 'slot1');
    first.dispose();

    // 2. Reload from save: exact same 2 portals, exact same centers, zero duplicates.
    final second = await _start(save: saves.read('slot1'));
    final secondSystem = second.system<PortalLinkSystem>();
    expect(secondSystem.activeLinks, hasLength(2));
    final reloadedCenters = secondSystem.activeLinks.map((l) => l.center.clone()).toList()
      ..sort((a, b) => a.x.compareTo(b.x));
    expect(reloadedCenters[0], originalCenters[0]);
    expect(reloadedCenters[1], originalCenters[1]);
    expect(second.world.editedCellsOf(portalId).toSet(), originalPortalCells);
    second.dispose();

    // 3. Reloading a legacy save whose game.json lacks the 'portals' key still
    //    restores the exact same live links from saved world blocks with zero duplicates.
    final legacySaved = saves.read('slot1');
    final legacyGameState = Map<String, Object?>.from(legacySaved.state['game']! as Map<String, Object?>)
      ..remove('portals');
    final legacyState = Map<String, Object?>.from(legacySaved.state)..['game'] = legacyGameState;
    final third = await _start(
      save: SavedWorld(legacySaved.seed, legacySaved.edits, legacyState, dimensions: legacySaved.dimensions),
    );
    final thirdSystem = third.system<PortalLinkSystem>();
    expect(thirdSystem.activeLinks, hasLength(2));
    final thirdCenters = thirdSystem.activeLinks.map((l) => l.center.clone()).toList()
      ..sort((a, b) => a.x.compareTo(b.x));
    expect(thirdCenters[0], originalCenters[0]);
    expect(thirdCenters[1], originalCenters[1]);
    expect(third.world.editedCellsOf(portalId).toSet(), originalPortalCells);
    third.dispose();
  });

  test('breaking a portal removes its active link automatically', () async {
    final game = await _start();
    final portalId = game.world.blocks.indexOf('portal');
    final system = game.system<PortalLinkSystem>();
    expect(system.activeLinks, hasLength(2));

    // Remove all portal blocks from one frame.
    final firstCenter = system.activeLinks.first.center;
    for (final c in game.world.editedCellsOf(portalId)) {
      if ((c.z + 0.5 - firstCenter.z).abs() < 0.5) {
        game.world.setBlock(c, 0);
      }
    }
    game.frame(1 / 60);
    expect(system.activeLinks, isEmpty);
    game.dispose();
  });

  test('destroying any obsidian touching a portal destroys the portal blocks and link', () async {
    final game = await _start();
    final portalId = game.world.blocks.indexOf('portal');
    final obsidianId = game.world.blocks.indexOf('obsidian');
    final system = game.system<PortalLinkSystem>();
    expect(system.activeLinks, hasLength(2));
    expect(game.world.editedCellsOf(portalId), hasLength(12));

    // Find a portal block from the first frame, and break the obsidian directly touching it.
    final firstCenter = system.activeLinks.first.center;
    final framePortalCells = game.world
        .editedCellsOf(portalId)
        .where((c) => (c.z + 0.5 - firstCenter.z).abs() < 0.5)
        .toList();
    expect(framePortalCells, hasLength(6));

    IVec3? touchingObsidian;
    for (final pc in framePortalCells) {
      for (final d in const [IVec3(1, 0, 0), IVec3(-1, 0, 0), IVec3(0, 1, 0), IVec3(0, -1, 0)]) {
        final cand = pc + d;
        if (game.world.getBlock(cand) == obsidianId) {
          touchingObsidian = cand;
          break;
        }
      }
      if (touchingObsidian != null) break;
    }
    expect(touchingObsidian, isNotNull);

    // Destroy that single touching obsidian block.
    game.world.setBlock(touchingObsidian!, 0);

    // All 6 portal blocks of frame A vanish immediately.
    for (final pc in framePortalCells) {
      expect(game.world.getBlock(pc), 0, reason: 'portal block $pc must be cleared when touching obsidian breaks');
    }

    // On the next tick, PortalLinkSystem clears BOTH the broken portal's active
    // link AND the linked partner portal's texture blocks!
    game.frame(1 / 60);
    expect(system.activeLinks, isEmpty);
    expect(
      game.world.editedCellsOf(portalId),
      isEmpty,
      reason: 'linked partner portal texture blocks must also be deleted when first portal is destroyed',
    );
    game.dispose();
  });
}
