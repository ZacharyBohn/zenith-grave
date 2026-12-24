// Robust cubic-planet face-transition tests:
// 1. Jumping off +Y onto -Z transitions gravity smoothly over ~250 ms, lands
//    solidly, preserves walking direction, and keeps camera + first-person arm
//    basis orthonormal in the bottom-right of view (never flipped top-left).
// 2. Jumping off +Y onto +X works identically with no edge oscillation.
// 3. ChunkMesher orients block top/side/bottom tiles outward on all 6 faces.
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';
import 'package:voxel_engine/core.dart';
import 'package:voxel_game/voxel_game.dart';

VoxelGameSpec _planetSpec() => const VoxelGameSpec(
  blocks: [
    BlockType('stone', color: 0x808080, hardness: 1.5),
    BlockType('dirt', color: 0x74502F, hardness: 0.5),
    BlockType('grass', color: 0x4C9437, hardness: 0.6, drop: 'dirt'),
    BlockType.liquid('water', color: 0x3366CC),
  ],
  world: WorldGenSpec(
    caves: CaveSpec.none,
    biomes: [Biome('plains', top: 'grass', under: 'dirt')],
    planet: PlanetSpec(sideChunks: 4, reliefBlocks: 0), // 64x64x64 cube, faces at ±32
  ),
  player: PlayerSpec(creative: false),
  sky: SkySpec.alwaysDay,
);

Future<VoxelGame> _start() async {
  final game = await VoxelGame.startHeadless(_planetSpec(), loadRadius: 4);
  game.spawner.enabled = false;
  for (var i = 0; i < 600 && !game.ready; i++) {
    game.frame(1 / 60);
    await Future<void>.delayed(Duration.zero);
  }
  expect(game.ready, isTrue);
  return game;
}

/// Verifies the camera and first-person arm basis are orthonormal and that the
/// arm anchor sits in the front-bottom-right quadrant of the player's view.
void _expectValidCameraAndArmBasis(PlayerEntity p) {
  final fwd = p.cameraForward;
  final right = p.cameraRight;
  final up = p.cameraUp;

  expect(fwd.length, closeTo(1.0, 1e-3));
  expect(right.length, closeTo(1.0, 1e-3));
  expect(up.length, closeTo(1.0, 1e-3));
  expect(fwd.dot(right).abs(), lessThan(1e-3), reason: 'cameraForward ⟂ cameraRight');
  expect(fwd.dot(up).abs(), lessThan(1e-3), reason: 'cameraForward ⟂ cameraUp');
  expect(right.dot(up).abs(), lessThan(1e-3), reason: 'cameraRight ⟂ cameraUp');
  expect(right.cross(up).dot(-fwd), greaterThan(0.99), reason: 'right-handed camera basis');
  // Hand anchor matches FirstPersonView.update: +right, -up, +forward from eye.
  final armRel = right * 0.44 + up * -0.38 + fwd * FirstPersonView.reach;
  expect(armRel.dot(fwd), greaterThan(0.5), reason: 'arm is in front of eye');
  expect(armRel.dot(right), greaterThan(0.3), reason: 'arm is on the right side of view');
  expect(armRel.dot(up), lessThan(-0.3), reason: 'arm is in the lower half of view');
}

void main() {
  test('jumping off +Y onto -Z tweens orientation smoothly, lands solidly, and keeps arm aligned', () async {
    final game = await _start();
    final p = game.player;

    expect(p.upAxis, 1);
    expect(p.upVec.y, closeTo(1.0, 1e-6));
    expect(p.visualUp.y, closeTo(1.0, 1e-6));
    _expectValidCameraAndArmBasis(p);

    game.input.hold(VoxelAction.moveForward, true);
    var sawJump = false;
    var sawTransition = false;
    var sawIntermediateUp = false;
    var landedOnMinusZ = false;
    var framesSinceLanding = 0;
    var axisSwitches = 0;
    var lastAxis = p.upAxis;
    double? yAtLanding;

    for (var i = 0; i < 420; i++) {
      if (!sawJump && p.upAxis == 1 && p.onFloor && p.position.z <= -30.5) {
        game.input.hold(VoxelAction.jump, true);
        sawJump = true;
      } else {
        game.input.hold(VoxelAction.jump, false);
      }

      game.frame(1 / 60);
      if (p.upAxis != lastAxis) {
        axisSwitches++;
        lastAxis = p.upAxis;
      }
      _expectValidCameraAndArmBasis(p);

      if (p.upAxis == 2 && p.upVec.z < -0.5) {
        if (p.isGravityTransitioning) {
          sawTransition = true;
          if (p.visualUp.y > 0.1 && p.visualUp.z < -0.1) {
            sawIntermediateUp = true;
            expect(p.visualUp.length, closeTo(1.0, 1e-3));
          }
        }
        if (p.onFloor && !landedOnMinusZ) {
          landedOnMinusZ = true;
          yAtLanding = p.position.y;
        }
        if (landedOnMinusZ) framesSinceLanding++;
      }
      if (landedOnMinusZ && !p.isGravityTransitioning && framesSinceLanding >= 45) break;
    }

    game.input.hold(VoxelAction.moveForward, false);
    game.input.hold(VoxelAction.jump, false);

    expect(sawJump, isTrue);
    expect(axisSwitches, 1, reason: 'hysteresis prevents flickering across the edge');
    expect(p.upAxis, 2);
    expect(p.upVec.distanceTo(Vector3(0, 0, -1)), lessThan(1e-5));
    expect(sawTransition, isTrue);
    expect(sawIntermediateUp, isTrue);
    expect(p.isGravityTransitioning, isFalse);
    expect(p.visualUp.distanceTo(Vector3(0, 0, -1)), lessThan(1e-3));
    expect(landedOnMinusZ, isTrue);
    expect(p.position.z, closeTo(-32.0, 1.0));
    expect(p.position.y, lessThan(yAtLanding!));
    _expectValidCameraAndArmBasis(p);

    game.dispose();
  });

  test('jumping off +Y onto +X transitions cleanly, lands on +X, and keeps arm aligned', () async {
    final game = await _start();
    final p = game.player;

    // Position near the +X edge of the +Y face, facing +X (yaw = -pi/2).
    p.position.setValues(28.5, 33.01, 0.5);
    p.yaw = -math.pi / 2;
    p.pitch = 0.0;
    p.velocity.setZero();
    p.refreshGravityBasis(snap: true);
    for (var i = 0; i < 120 && !game.world.isLoaded(const IVec3(32, 30, 0)); i++) {
      game.frame(1 / 60);
    }

    game.input.hold(VoxelAction.moveForward, true);
    var sawJump = false;
    var landedOnPlusX = false;
    var framesSinceLanding = 0;
    var axisSwitches = 0;
    var lastAxis = p.upAxis;
    double? yAtLanding;

    for (var i = 0; i < 420; i++) {
      if (!sawJump && p.upAxis == 1 && p.onFloor && p.position.x >= 30.5) {
        game.input.hold(VoxelAction.jump, true);
        sawJump = true;
      } else {
        game.input.hold(VoxelAction.jump, false);
      }

      game.frame(1 / 60);
      if (p.upAxis != lastAxis) {
        axisSwitches++;
        lastAxis = p.upAxis;
      }
      _expectValidCameraAndArmBasis(p);

      if (p.upAxis == 0 && p.upVec.x > 0.5) {
        if (p.onFloor && !landedOnPlusX) {
          landedOnPlusX = true;
          yAtLanding = p.position.y;
        }
        if (landedOnPlusX) framesSinceLanding++;
      }
      if (landedOnPlusX && !p.isGravityTransitioning && framesSinceLanding >= 45) break;
    }

    game.input.hold(VoxelAction.moveForward, false);
    game.input.hold(VoxelAction.jump, false);

    expect(sawJump, isTrue);
    expect(axisSwitches, 1, reason: 'clean single transition onto +X face');
    expect(p.upAxis, 0);
    expect(p.upVec.distanceTo(Vector3(1, 0, 0)), lessThan(1e-5));
    expect(p.visualUp.distanceTo(Vector3(1, 0, 0)), lessThan(1e-3));
    expect(landedOnPlusX, isTrue);
    expect(p.position.x, closeTo(33.0, 1.0));
    expect(p.position.y, lessThan(yAtLanding!));

    game.dispose();
  });

  test('jumping over an edge while looking down never flips camera upside down', () async {
    final game = await _start();
    final p = game.player;

    // Looking downward at ~35° (pitch = -0.6) while jumping off +Y onto -Z:
    // previously, snapping forward ahead of visualUp caused cameraRight to flip
    // to -X and turned the view upside down mid-tween.
    p.pitch = -0.6;
    game.input.hold(VoxelAction.moveForward, true);
    var sawJump = false;
    var sawTransition = false;
    var prevUp = p.cameraUp.clone();
    var prevFwd = p.cameraForward.clone();

    for (var i = 0; i < 420; i++) {
      if (!sawJump && p.upAxis == 1 && p.onFloor && p.position.z <= -30.5) {
        game.input.hold(VoxelAction.jump, true);
        sawJump = true;
      } else {
        game.input.hold(VoxelAction.jump, false);
      }

      game.frame(1 / 60);
      _expectValidCameraAndArmBasis(p);

      // Moving from +Y to -Z rotates around the X axis, so cameraRight must
      // stay pinned to +X throughout the entire jump and tween — never flipped!
      expect(p.cameraRight.x, greaterThan(0.95), reason: 'cameraRight must never flip upside down at frame $i');
      // Frame-to-frame camera rotation must be continuous (no sudden flip).
      expect(prevUp.dot(p.cameraUp), greaterThan(0.85), reason: 'cameraUp must rotate smoothly at frame $i');
      expect(prevFwd.dot(p.cameraForward), greaterThan(0.85), reason: 'cameraForward must rotate smoothly at frame $i');
      prevUp = p.cameraUp.clone();
      prevFwd = p.cameraForward.clone();

      if (p.isGravityTransitioning) sawTransition = true;
      if (p.upAxis == 2 && p.onFloor && !p.isGravityTransitioning) break;
    }

    game.input.hold(VoxelAction.moveForward, false);
    game.input.hold(VoxelAction.jump, false);

    expect(sawJump, isTrue);
    expect(sawTransition, isTrue);
    expect(p.upAxis, 2);
    expect(p.onFloor, isTrue);
    game.dispose();
  });

  test('falling from high altitude past an edge locks onto the face below with zero oscillation', () async {
    final spec = _planetSpec().copyWith(player: const PlayerSpec(creative: true));
    final game = await VoxelGame.startHeadless(spec, loadRadius: 4);
    game.spawner.enabled = false;
    for (var i = 0; i < 600 && !game.ready; i++) {
      game.frame(1 / 60);
      await Future<void>.delayed(Duration.zero);
    }
    expect(game.ready, isTrue);
    final p = game.player;

    // Position the player high above the +Y / +X diagonal edge (halfBlocks = 32):
    // starts slightly on the +Y side (y = 52 > x = 50) and falls past the edge line.
    p.position = Vector3(50.0, 52.0, 0.0);
    p.velocity = Vector3.zero();
    p.onFloor = false;
    p.refreshGravityBasis(snap: true);
    expect(p.upAxis, 1, reason: 'starts on +Y face');

    var axisSwitches = 0;
    var lastAxis = p.upAxis;
    var sawLock = false;
    for (var i = 0; i < 360; i++) {
      game.frame(1 / 60);
      await Future<void>.delayed(Duration.zero);
      if (p.upAxis != lastAxis) {
        axisSwitches++;
        lastAxis = p.upAxis;
      }
      if (p.isFallFaceLocked) sawLock = true;
      if (p.onFloor && sawLock) break;
    }

    expect(sawLock, isTrue, reason: 'falling past edge engages face lock on first crossing');
    expect(axisSwitches, 1, reason: 'orientation must switch once and never ping-pong across the edge');
    expect(p.upAxis, 0, reason: 'locked onto the +X face below after first crossing');
    expect(p.upVec.x, greaterThan(0.99));
    expect(p.onFloor, isTrue, reason: 'pulled directly toward the planet and landed cleanly on +X (pos=${p.position})');
    expect(p.isFallFaceLocked, isFalse, reason: 'lock clears once landed on the surface');
    game.dispose();
  });

  test('ChunkMesher orients block top/side/bottom tiles outward on all six cubic planet faces', () {
    const topTile = 10, sideTile = 20, bottomTile = 30;
    final table = VoxelBlockTable(const [
      VoxelBlockDef(shape: BlockShape.cube, solid: false, opaque: false, r: 0, g: 0, b: 0, a: 0),
      VoxelBlockDef(
        shape: BlockShape.cube,
        solid: true,
        opaque: true,
        r: 0.3,
        g: 0.7,
        b: 0.2,
        tiles: [topTile, sideTile, bottomTile],
      ),
    ]);
    final mesher = table.mesher(lighting: false, planetCenter: IVec3.zero);

    // One isolated grass block in a chunk on each of the 6 planet faces.
    final cases = <(String, int, int, int, Vector3)>[
      ('+Y', 0, 2, 0, Vector3(0, 1, 0)),
      ('-Y', 0, -3, 0, Vector3(0, -1, 0)),
      ('+X', 2, 0, 0, Vector3(1, 0, 0)),
      ('-X', -3, 0, 0, Vector3(-1, 0, 0)),
      ('+Z', 0, 0, 2, Vector3(0, 0, 1)),
      ('-Z', 0, 0, -3, Vector3(0, 0, -1)),
    ];

    for (final (label, cx, cy, cz, outward) in cases) {
      final vol = Uint8List(ChunkSize.volume);
      vol[ChunkSize.index(8, 8, 8)] = 1; // single block in middle of cube
      final emptyRing = List<Uint8List?>.filled(11, null)..[0] = vol;
      final res = mesher.build(cx, cy, cz, emptyRing);
      final s = res.solid;
      final tiles = s.tiles!;
      var topCount = 0, bottomCount = 0, sideCount = 0;
      for (var v = 0; v < s.vertexCount; v++) {
        final n = Vector3(s.normals[v * 3], s.normals[v * 3 + 1], s.normals[v * 3 + 2]);
        final tile = tiles[v * 2 + 1];
        final dot = n.dot(outward);
        if (dot > 0.5) {
          expect(tile, topTile, reason: 'face $label outward normal must sample top tile');
          topCount++;
        } else if (dot < -0.5) {
          expect(tile, bottomTile, reason: 'face $label inward normal must sample bottom tile');
          bottomCount++;
        } else {
          expect(tile, sideTile, reason: 'face $label side normal must sample side tile');
          sideCount++;
        }
      }
      expect(topCount, 4, reason: '$label has 1 outward quad (4 verts)');
      expect(bottomCount, 4, reason: '$label has 1 inward quad (4 verts)');
      expect(sideCount, 16, reason: '$label has 4 side quads (16 verts)');
    }
  });
}
