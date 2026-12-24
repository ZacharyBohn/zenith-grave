import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:voxel_game/voxel_game.dart';

VoxelGameSpec _controlTestSpec({bool creative = false}) => VoxelGameSpec(
  seed: 1,
  world: const WorldGenSpec(
    stone: 'stone',
    water: 'water',
    caves: CaveSpec.none,
    terrain: TerrainRecipe.flat(4),
    seaLevel: -64,
    biomes: [Biome('plains', top: 'grass', under: 'dirt')],
  ),
  player: PlayerSpec(creative: creative, hp: 20.0),
  blocks: const [
    BlockType('stone', color: 0x808080),
    BlockType('dirt', color: 0x7A5434),
    BlockType('grass', color: 0x5A9A42),
    BlockType('water', color: 0x3366CC, shape: BlockShape.liquid),
  ],
);

Future<void> _waitForSpawn(VoxelGame game) async {
  for (var i = 0; i < 60 && !game.player.placed; i++) {
    game.frame(1 / 60);
    await Future<void>.delayed(Duration.zero);
  }
  expect(game.player.placed, isTrue);
}

void main() {
  test('All 5 Explorer animation JSON clips parse and interpolate smoothly', () {
    for (final name in const [
      'player_walk.json',
      'player_sprint.json',
      'player_dodge_roll.json',
      'player_jump.json',
      'player_slash.json',
    ]) {
      final file = File('../../assets/animations/$name');
      expect(file.existsSync(), isTrue, reason: 'Missing $name');
      final json = (jsonDecode(file.readAsStringSync()) as Map).cast<String, Object?>();
      final clip = RigClip.fromJson(json);
      expect(clip.duration, greaterThan(0.1));
      expect(clip.tracks, isNotEmpty);
      for (var i = 0; i <= 10; i++) {
        final u = i / 10.0;
        expect(clip.sample('leg1', 'rx', u).isFinite, isTrue);
        expect(clip.sample('shin1', 'rx', u).isFinite, isTrue);
        expect(clip.sample('arm1', 'rx', u).isFinite, isTrue);
      }
      if (name == 'player_dodge_roll.json') {
        // Full 360-degree forward roll on root.rx
        expect(clip.sample('root', 'rx', 0.0), closeTo(0.0, 0.05));
        expect(clip.sample('root', 'rx', 0.5), lessThan(-3.0));
        expect(clip.sample('root', 'rx', 1.0), closeTo(-6.2832, 0.05));
      }
    }
  });

  test('F toggles sprint (never fly); double-tap Space flies in creative only; double-tap WASD barrel rolls', () async {
    final game = await VoxelGame.startHeadless(_controlTestSpec(creative: true), loadRadius: 2);
    addTearDown(game.dispose);
    await _waitForSpawn(game);

    // 1. Pressing F (sprintToggle) toggles sprintToggled ON without enabling flight.
    expect(game.player.sprintToggled, isFalse);
    expect(game.player.flying, isFalse);
    game.input.tap(VoxelAction.sprintToggle);
    game.frame(1 / 60);
    expect(game.player.sprintToggled, isTrue);
    expect(game.player.flying, isFalse);

    // Pressing F again toggles sprintToggled OFF.
    game.input.tap(VoxelAction.sprintToggle);
    game.frame(1 / 60);
    expect(game.player.sprintToggled, isFalse);

    // 2. Double-tapping A (moveLeft) triggers a combat barrel/dodge roll with i-frames!
    game.input.tap(VoxelAction.moveLeft);
    game.frame(1 / 60);
    game.input.tap(VoxelAction.moveLeft);
    game.frame(1 / 60);
    expect(game.player.isDodging, isTrue);
    expect(game.player.justDodged, isTrue);
    expect(game.player.graceLeft, greaterThan(0.45));

    // Wait out the roll.
    for (var i = 0; i < 40; i++) {
      game.frame(1 / 60);
    }
    expect(game.player.isDodging, isFalse);

    // 3. Double-tapping Space (jump) in creative mode enables flight!
    game.input.tap(VoxelAction.jump);
    game.frame(1 / 60);
    game.input.tap(VoxelAction.jump);
    game.frame(1 / 60);
    expect(game.player.flying, isTrue);
  });

  test('3rd-person player node flips cleanly onto every cubic planet face', () async {
    final planetSpec = VoxelGameSpec(
      seed: 7,
      world: const WorldGenSpec(
        stone: 'stone',
        water: 'water',
        caves: CaveSpec.none,
        biomes: [Biome('plains', top: 'grass', under: 'dirt')],
        planet: PlanetSpec(sideChunks: 4, reliefBlocks: 2, valleyDepth: 1, biomesEnabled: false),
      ),
      player: const PlayerSpec(creative: true, hp: 20.0),
      blocks: const [
        BlockType('stone', color: 0x808080),
        BlockType('dirt', color: 0x7A5434),
        BlockType('grass', color: 0x5A9A42),
        BlockType('water', color: 0x3366CC, shape: BlockShape.liquid),
      ],
    );
    final game = await VoxelGame.startHeadless(planetSpec, loadRadius: 2);
    addTearDown(game.dispose);
    await _waitForSpawn(game);

    final planet = game.world.generator.spec.planet!;
    // Move onto +X face and let the smooth face transition finish.
    game.player.flying = true;
    game.player.position.setValues(
      planet.cx + planet.halfBlocks + 8.0,
      planet.cy.toDouble(),
      planet.cz.toDouble(),
    );
    for (var i = 0; i < 40; i++) {
      game.frame(1 / 60);
    }
    expect(game.player.upVec.x, closeTo(1.0, 1e-3));
    final nodeUpX = game.player.node.localTransform.rotated3(Vector3(0, 1, 0));
    expect(nodeUpX.x, closeTo(1.0, 1e-2));
    expect(nodeUpX.y, closeTo(0.0, 1e-2));
    expect(nodeUpX.z, closeTo(0.0, 1e-2));

    // Move onto -Y (bottom) face and let transition finish.
    game.player.position.setValues(
      planet.cx.toDouble(),
      planet.cy - planet.halfBlocks - 8.0,
      planet.cz.toDouble(),
    );
    game.player.refreshGravityBasis(snap: true);
    game.frame(1 / 60);
    expect(game.player.upVec.y, closeTo(-1.0, 1e-3));
    final nodeUpNegY = game.player.node.localTransform.rotated3(Vector3(0, 1, 0));
    expect(nodeUpNegY.x, closeTo(0.0, 1e-2));
    expect(nodeUpNegY.y, closeTo(-1.0, 1e-2));
    expect(nodeUpNegY.z, closeTo(0.0, 1e-2));

    // Move onto +Z face and let smooth transition finish.
    game.player.position.setValues(
      planet.cx.toDouble(),
      planet.cy.toDouble(),
      planet.cz + planet.halfBlocks + 8.0,
    );
    for (var i = 0; i < 40; i++) {
      game.frame(1 / 60);
    }
    expect(game.player.upVec.z, closeTo(1.0, 1e-3));
    final nodeUpZ = game.player.node.localTransform.rotated3(Vector3(0, 1, 0));
    expect(nodeUpZ.x, closeTo(0.0, 1e-2));
    expect(nodeUpZ.y, closeTo(0.0, 1e-2));
    expect(nodeUpZ.z, closeTo(1.0, 1e-2));
  });
}
