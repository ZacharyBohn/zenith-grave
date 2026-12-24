// Heavy 6-DOF spaceship: normal gravity, upward lift thrusters, rear main
// thrusters applying Newtonian delta forces, toggleable gravity-well roll lock,
// and full end-to-end flight & landing on the Moon.
import 'dart:math' as math;

import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey, PhysicalKeyboardKey;
import 'package:flutter/widgets.dart' show FocusNode;
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';
import 'package:voxel_game/voxel_game.dart';
import 'package:voxel_scene/voxel_scene.dart' show PlanetWeatherShell;

const _ship = SpaceshipSpec(item: 'spaceship', fuelItem: 'fuel', secondsPerFuel: 10.0, ceiling: 8192);

/// Level grass at y 20, no caves or trees; a spaceship and its fuel in the bag.
VoxelGameSpec _flatSpec() => VoxelGameSpec(
  blocks: const [
    BlockType('stone', color: 0x808080, hardness: 1.5),
    BlockType('dirt', color: 0x74502F, hardness: 0.5),
    BlockType('grass', color: 0x4C9437, hardness: 0.6, drop: 'dirt'),
    BlockType.liquid('water', color: 0x3366CC),
  ],
  world: const WorldGenSpec(
    terrain: TerrainRecipe.flat(20),
    seaLevel: 5,
    caves: CaveSpec.none,
    biomes: [Biome('plains', top: 'grass', under: 'dirt')],
  ),
  items: const [ItemType('spaceship', color: 0xDCE2E8, stack: 1), ItemType('fuel', color: 0xD8763A)],
  vehicles: const [_ship],
  player: const PlayerSpec(creative: false, startingItems: {'spaceship': 1, 'fuel': 9}),
  sky: SkySpec.alwaysDay,
);

VoxelGameSpec _planetSpec({bool creative = true}) => VoxelGameSpec(
  blocks: const [
    BlockType('stone', color: 0x808080),
    BlockType('dirt', color: 0x8B6440),
    BlockType('grass', color: 0x5B9E44),
    BlockType('gravel', color: 0x999999),
    BlockType.liquid('water', color: 0x3366CC),
  ],
  world: const WorldGenSpec(
    caves: CaveSpec.none,
    biomes: [Biome('plains', top: 'grass', under: 'dirt')],
    planet: PlanetSpec(sideChunks: 4, reliefBlocks: 0), // half = 32
  ),
  items: const [ItemType('spaceship', color: 0xDCE2E8, stack: 1), ItemType('fuel', color: 0xD8763A)],
  vehicles: const [SpaceshipSpec(item: 'spaceship', fuelItem: 'fuel', ceiling: 200)],
  player: PlayerSpec(creative: creative, startingItems: const {'spaceship': 1, 'fuel': 16}),
  sky: SkySpec.alwaysDay,
);

Future<VoxelGame> _start(VoxelGameSpec spec) async {
  final game = await VoxelGame.startHeadless(spec, loadRadius: 2);
  game.spawner.enabled = false;
  for (var i = 0; i < 600 && !game.ready; i++) {
    game.frame(1 / 60);
    await Future<void>.delayed(Duration.zero);
  }
  expect(game.ready, isTrue);
  return game;
}

Future<void> _run(VoxelGame game, double seconds) async {
  final steps = (seconds * 60).round();
  for (var i = 0; i < steps; i++) {
    game.frame(1 / 60);
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  test('heavy gravity pulls normally; upward thrusters lift off and releasing lets it fall home', () async {
    final game = await _start(_flatSpec());
    final p = game.player;
    final ground = p.position.y;
    final ship = game.placeVehicle('spaceship', p.position + Vector3(0, 0.1, 2))! as Spaceship;
    expect(ship.fuel, 0.0);

    p.ride(ship);
    await _run(game, 0.5);
    final startY = ship.position.y;

    // Fire ventral upward thrusters (Space). Net acceleration = (upwardThrust/mass - gravity) = 36 - 26 = 10 m/s^2.
    game.input.hold(VoxelAction.jump, true);
    await _run(game, 1.0);
    final after1s = ship.position.y - startY;
    // Heavy ship climbs smoothly (~4.5m in 1s with drag, definitely not an instant jump).
    expect(after1s, greaterThan(2.5), reason: 'upward thrusters overcome gravity and lift heavy ship');
    expect(after1s, lessThan(8.0), reason: 'heavy mass + normal gravity keep ascent weighty');
    expect(p.inventory.countOf('fuel'), 8, reason: 'one fuel cell loaded into tank');

    // Cut upward thrusters: full gravity pulls it back down to the pad.
    game.input.hold(VoxelAction.jump, false);
    var peak = ship.position.y;
    for (var i = 0; i < 60 * 10 && !(ship.onFloor && ship.position.y < startY + 0.5); i++) {
      game.frame(1 / 60);
      await Future<void>.delayed(Duration.zero);
      if (ship.position.y > peak) peak = ship.position.y;
    }
    expect(peak, greaterThan(startY + after1s), reason: 'momentum carries it up to an apex before falling');
    expect(ship.onFloor, isTrue);
    expect((ship.position.y - ground).abs(), lessThan(0.5), reason: 'normal gravity brings it home');

    // Dry ship with no fuel in bag stays grounded even when Space is held.
    p.inventory.remove('fuel', p.inventory.countOf('fuel'));
    final dry = game.placeVehicle('spaceship', p.position + Vector3(0, 0.1, -3))! as Spaceship;
    p.dismount();
    p.ride(dry);
    await _run(game, 0.4);
    final stillY = dry.position.y;
    game.input.hold(VoxelAction.jump, true);
    await _run(game, 1.0);
    game.input.hold(VoxelAction.jump, false);
    expect(dry.position.y - stillY, lessThan(0.2), reason: 'dry thrusters cannot lift off');
    p.dismount();
  });

  test('rear thrusters apply Newtonian delta forces while gravity still acts normally', () async {
    final game = await _start(_flatSpec());
    final p = game.player;
    final ship = game.placeVehicle('spaceship', p.position + Vector3(0, 0.1, 2))! as Spaceship;
    p.ride(ship);

    // Lift high into the air with upward thrusters first.
    game.input.hold(VoxelAction.jump, true);
    await _run(game, 2.5);
    game.input.hold(VoxelAction.jump, false);

    // Zero velocity at altitude to observe pure horizontal rear-thruster + gravity dynamics.
    ship.velocity.setZero();
    final yBefore = ship.position.y;
    final zBefore = ship.position.z;

    // Fire ONLY rear main thrusters (W) while level: must accelerate forward (-Z) AND fall under gravity!
    game.input.hold(VoxelAction.moveForward, true);
    await _run(game, 0.5);
    game.input.hold(VoxelAction.moveForward, false);

    expect(ship.position.z, lessThan(zBefore - 2.0), reason: 'rear thrusters accelerate ship forward (-Z)');
    expect(ship.velocity.z, lessThan(-15.0), reason: 'forward delta-v accumulated from rear thruster force');
    expect(ship.velocity.y, lessThan(-8.0), reason: 'normal gravity STILL pulls downward while thrusting forward');
    expect(ship.position.y, lessThan(yBefore - 1.5), reason: 'ship follows a ballistic arc, not magic hovering');

    // Releasing W does NOT stop the ship: momentum continues carrying it forward!
    final zAtRelease = ship.position.z;
    await _run(game, 0.25);
    expect(ship.position.z, lessThan(zAtRelease - 2.0), reason: 'Newtonian momentum continues after releasing thrust');
    p.dismount();
  });

  test('fuel refills from the bag across multiple tanks', () async {
    final game = await _start(_flatSpec());
    final p = game.player;
    final ship = game.placeVehicle('spaceship', p.position + Vector3(0, 0.1, 2))! as Spaceship;
    p.ride(ship);
    await _run(game, 0.3);
    final beforeBurn = p.inventory.countOf('fuel');

    game.input.hold(VoxelAction.jump, true);
    await _run(game, 2 * _ship.secondsPerFuel + 0.5);
    game.input.hold(VoxelAction.jump, false);

    expect(p.inventory.countOf('fuel'), beforeBurn - 3, reason: 'three fuel cells burned and refilled');
    expect(ship.fuel, greaterThan(_ship.secondsPerFuel - 1.5));
    p.dismount();
  });

  test('row persistence keeps fuel and orientation quaternion', () async {
    final game = await _start(_flatSpec());
    final ship = game.placeVehicle('spaceship', game.player.position + Vector3(0, 0.1, 2))! as Spaceship;
    ship.fuel = 14.5;
    ship.orientation = Quaternion.axisAngle(Vector3(0, 0, -1), 0.9)..normalize();

    final saved = ship.row;
    final revived = Spaceship(_ship, Vector3.zero())..restoreRow(saved);
    expect(revived.fuel, closeTo(14.5, 1e-9));
    expect(revived.orientation.x, closeTo(ship.orientation.x, 1e-6));
    expect(revived.orientation.y, closeTo(ship.orientation.y, 1e-6));
    expect(revived.orientation.z, closeTo(ship.orientation.z, 1e-6));
    expect(revived.orientation.w, closeTo(ship.orientation.w, 1e-6));
  });

  test('boarding auto-switches to 3rd person and X or Ctrl exits back to 1st person', () async {
    final game = await _start(_flatSpec());
    final p = game.player;
    expect(p.cameraMode, CameraMode.firstPerson);
    final ship = game.placeVehicle('spaceship', p.position + Vector3(0, 0.1, 2))! as Spaceship;
    p.ride(ship);
    expect(p.cameraMode, CameraMode.thirdPerson);

    // Exit via X key.
    final focus = FocusNode();
    game.input.onKey(
      focus,
      const KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.keyX,
        logicalKey: LogicalKeyboardKey.keyX,
        timeStamp: Duration.zero,
      ),
    );
    game.frame(1 / 60);
    expect(p.riding, isNull, reason: 'pressing X exits the spacecraft');
    expect(p.cameraMode, CameraMode.firstPerson);

    // Re-board and exit via remapped macOS Control key (Caps Lock -> Control).
    p.ride(ship);
    expect(p.riding, same(ship));
    game.input.onKey(
      focus,
      const KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.capsLock,
        logicalKey: LogicalKeyboardKey.controlLeft,
        timeStamp: Duration(milliseconds: 20),
      ),
    );
    game.frame(1 / 60);
    expect(p.riding, isNull, reason: 'remapped Control key also exits the spacecraft');
    focus.dispose();
  });

  test('exiting a gravity well smoothly aligns ship and player to the stellar plane over 0.35s', () async {
    final game = await _start(_planetSpec());
    final p = game.player;

    // 1. Player can look straight down (within < 0.3° of -90°) and straight up.
    p.look(const Offset(0.0, 5.0));
    expect(p.pitch, lessThan(-1.565), reason: 'player can look straight down');
    p.look(const Offset(0.0, -10.0));
    expect(p.pitch, greaterThan(1.565), reason: 'player can look straight up');

    // 2. Place spaceship on the +X side face of the planet (frameUp = +X).
    final ship = game.placeVehicle('spaceship', Vector3(45.0, 0.0, 0.0))! as Spaceship;
    ship.fuel = 200.0;
    p.ride(ship);
    await _run(game, 0.1);
    expect(ship.inGravityWell, isTrue);
    expect(ship.frameUp.x, closeTo(1.0, 1e-3), reason: 'ship aligns to +X planet face inside gravity well');

    // 6-DOF roll is disabled: wings stay level to frameUp even if roll input is supplied.
    ship.controlOverride = (upward: 0.0, downward: 0.0, forward: 0.0, strafe: 0.0, pitchRate: 0.0, yawRate: 0.0, roll: 1.0);
    await _run(game, 0.3);
    expect(ship.rightDir.dot(ship.frameUp).abs(), lessThan(1e-3), reason: 'no 6-DOF roll');
    ship.controlOverride = null;

    // 3. Exit the planet's gravity well into deep space: ship smoothly aligns
    //    from +X to the stellar plane (+Y) over Spaceship.frameTweenSeconds (0.35s)
    //    with zero single-frame snap!
    final upBeforeExit = ship.upDir.clone();
    final fwdBeforeExit = ship.forwardDir.clone();
    ship.position.setValues(600.0, 0.0, 0.0);
    ship.velocity.setZero();

    // First frame in deep space: transition starts smoothly (zero sudden jump!).
    game.frame(1 / 60);
    expect(ship.inGravityWell, isFalse);
    expect(ship.frameUp.y, closeTo(1.0, 1e-3), reason: 'target frameUp is stellar plane (+Y)');
    expect(ship.alignmentProgress, lessThan(0.2));
    expect(ship.upDir.dot(upBeforeExit), greaterThan(0.95), reason: 'no 1-frame snap when exiting gravity well');
    expect(ship.forwardDir.dot(fwdBeforeExit), greaterThan(0.95), reason: 'nose stays continuous across transition');

    // Midway through 0.35s transition: smoothly rotating partway between +X and +Y!
    await _run(game, 0.16);
    expect(ship.upDir.x, greaterThan(0.2));
    expect(ship.upDir.y, greaterThan(0.2));

    // After 0.35s total: completely aligned to the stellar plane (+Y)!
    await _run(game, 0.25);
    expect(ship.alignmentProgress, closeTo(1.0, 1e-6));
    expect(ship.upDir.y, greaterThan(0.99), reason: 'ship aligns smoothly to stellar plane (+Y)');
    expect(ship.rightDir.y.abs(), lessThan(1e-3), reason: 'wings level with stellar plane');

    // Verify pure Newtonian zero-drag coasting in deep space: burn forward then release.
    ship.velocity.setZero();
    ship.controlOverride = (upward: 0.0, downward: 0.0, forward: 1.0, strafe: 0.0, pitchRate: 0.0, yawRate: 0.0, roll: 0.0);
    await _run(game, 0.5);
    final cruiseSpeed = ship.speed;
    expect(cruiseSpeed, greaterThan(18.0));
    ship.controlOverride = null;
    await _run(game, 1.5);
    expect(ship.speed, closeTo(cruiseSpeed, 0.05), reason: 'vacuum space preserves momentum with zero artificial drag');

    // Verify retro braking (S) decelerates via opposing delta force.
    ship.controlOverride = (upward: 0.0, downward: 0.0, forward: -1.0, strafe: 0.0, pitchRate: 0.0, yawRate: 0.0, roll: 0.0);
    await _run(game, 0.5);
    expect(ship.speed, lessThan(cruiseSpeed - 7.0), reason: 'retro thrusters apply opposing delta force');
    ship.controlOverride = null;
    p.dismount();

    // 4. Player on foot exiting a side-face gravity well also aligns smoothly to stellar plane (+Y).
    p.position.setValues(45.0, 0.0, 0.0);
    p.refreshGravityBasis(snap: true);
    expect(p.upVec.x, closeTo(1.0, 1e-3));
    p.position.setValues(600.0, 0.0, 0.0);
    p.refreshGravityBasis();
    expect(p.upVec.y, closeTo(1.0, 1e-3), reason: 'on-foot player aligns to stellar plane outside gravity wells');
    expect(p.visualUp.x, greaterThan(0.95), reason: 'on-foot camera starts smoothly at previous face up');
    await _run(game, 0.4);
    expect(p.visualUp.y, greaterThan(0.99), reason: 'on-foot camera completes smooth 0.35s stellar alignment');
  });

  test('full flight from cubic planet to the Moon, landing, and dismounting on the lunar surface', () async {
    final game = await _start(_planetSpec(creative: false));
    expect(game.moon, isNotNull);
    final moon = game.moon!;
    final p = game.player;

    final ship = game.placeVehicle('spaceship', p.position + Vector3(0, 0.2, 0))! as Spaceship;
    p.ride(ship);

    // 1. Liftoff from home planet using ventral upward thrusters (Space).
    ship.controlOverride = (upward: 1.0, downward: 0.0, forward: 0.0, strafe: 0.0, pitchRate: 0.0, yawRate: 0.0, roll: 0.0);
    await _run(game, 2.0);
    expect(ship.onFloor, isFalse, reason: 'ship lifted off the launchpad');
    expect(ship.position.y, greaterThan(45.0));

    // 2. Aim nose toward the orbiting Moon's top landing zone and burn rear main thrusters (+ upward assist).
    var reachedDeepSpace = false;
    var enteredMoonWell = false;

    for (var tick = 0; tick < 60 * 35; tick++) {
      final moonTarget = moon.center + Vector3(0, moon.spec.halfBlocks + 25.0, 0);
      final toTarget = moonTarget - ship.position;
      final distToTarget = toTarget.length;
      final moonSurfDist = moon.surfaceDistance(ship.position);

      if (!ship.inGravityWell && ship.gravityBody == 'Space') reachedDeepSpace = true;
      if (ship.gravityBody == 'Moon' && ship.inGravityWell) enteredMoonWell = true;

      if (moonSurfDist > 30.0 && distToTarget > 35.0) {
        // Interplanetary transfer + braking phase:
        // Point nose toward Moon target, burn rear thrusters while far, retro brake as we close in.
        ship.pointToward(moonTarget);
        final towardVel = ship.velocity.dot(toTarget / math.max(1.0, distToTarget));
        final desiredApproachSpeed = math.min(95.0, math.max(12.0, distToTarget * 0.45));
        final fwd = towardVel < desiredApproachSpeed - 4.0
            ? 1.0
            : (towardVel > desiredApproachSpeed + 4.0 ? -1.0 : 0.0);
        // Cancel lateral drift relative to target vector using ship-local RCS.
        final lateralVel = ship.velocity - (toTarget / math.max(1.0, distToTarget)) * towardVel;
        final latRight = lateralVel.dot(ship.rightDir);
        final latUp = lateralVel.dot(ship.upDir);
        final strafe = (-latRight * 0.25).clamp(-1.0, 1.0);
        final upAssist = ship.gravityBody == 'Planet'
            ? 0.5
            : (-latUp * 0.25).clamp(0.0, 1.0);
        final downAssist = ship.gravityBody == 'Planet' ? 0.0 : (latUp * 0.25).clamp(0.0, 1.0);
        ship.controlOverride = (
          upward: upAssist,
          downward: downAssist,
          forward: fwd,
          strafe: strafe,
          pitchRate: 0.0,
          yawRate: 0.0,
          roll: 0.0,
        );
      } else {
        // Lunar descent & soft landing phase:
        // Level out relative to Moon horizon, kill horizontal drift, descend gently with VTOL lift thrusters.
        final horizTarget = ship.position + Vector3(0, 0, -10);
        ship.pointToward(horizTarget, hintUp: ship.upVec);
        final vSpeed = ship.verticalSpeed;
        final upCmd = vSpeed < -3.0 ? 0.55 : (vSpeed < -1.0 ? 0.2 : 0.0);
        final fwdDrift = ship.velocity.dot(ship.forwardDir);
        final rightDrift = ship.velocity.dot(ship.rightDir);
        ship.controlOverride = (
          upward: upCmd,
          downward: 0.0,
          forward: (-fwdDrift * 0.3).clamp(-1.0, 1.0),
          strafe: (-rightDrift * 0.3).clamp(-1.0, 1.0),
          pitchRate: 0.0,
          yawRate: 0.0,
          roll: 0.0,
        );
        if (ship.onFloor && ship.gravityBody == 'Moon') break;
      }

      game.frame(1 / 60);
      await Future<void>.delayed(Duration.zero);
    }

    ship.controlOverride = null;
    expect(reachedDeepSpace, isTrue, reason: 'ship crossed through deep zero-G space');
    expect(enteredMoonWell, isTrue, reason: 'ship entered the Moon gravity well');
    expect(ship.removed, isFalse, reason: 'planet spacecraft must not self-destruct at legacy ceiling');
    expect(ship.gravityBody, 'Moon');
    expect(ship.onFloor, isTrue, reason: 'ship landed cleanly on the cratered Moon surface');
    expect(moon.surfaceDistance(ship.position), lessThan(12.0));

    // 3. Dismount on the Moon and verify player stands cleanly on the lunar surface!
    p.dismount();
    await _run(game, 0.5);
    expect(p.riding, isNull);
    expect(p.onFloor, isTrue, reason: 'player stands solidly on the Moon after dismounting');
    expect(moon.surfaceDistance(p.position), lessThan(12.0));
  });

  test('horizon-aligned mouse look, hull matrix, and camera basis stay strictly aligned', () async {
    final game = await _start(_planetSpec());
    final p = game.player;
    final ship = game.placeVehicle('spaceship', Vector3(0.0, 600.0, 300.0))! as Spaceship;
    ship.fuel = 200.0;
    p.ride(ship);
    await _run(game, 0.5); // settled on stellar plane (+Y)
    expect(ship.inGravityWell, isFalse);

    for (final target in [
      Vector3(0.0, 600.0, 100.0),
      Vector3(200.0, 600.0, 300.0),
      Vector3(-150.0, 640.0, 450.0),
    ]) {
      ship.pointToward(target);

      // 1. Ship basis vectors match Matrix4.setFromTranslationRotation (3D hull transform).
      final m = Matrix4.zero()..setFromTranslationRotation(Vector3.zero(), ship.orientation);
      expect((ship.forwardDir - m.transformed3(Vector3(0, 0, -1))).length, lessThan(1e-5));
      expect((ship.upDir - m.transformed3(Vector3(0, 1, 0))).length, lessThan(1e-5));
      expect((ship.rightDir - m.transformed3(Vector3(1, 0, 0))).length, lessThan(1e-5));

      // 2. Cursor UP (dy < 0) pitches nose cleanly toward upDir with zero sideways drift.
      final up0 = ship.upDir.clone();
      final right0 = ship.rightDir.clone();
      ship.addLookInput(0.0, -0.2);
      expect(ship.forwardDir.dot(up0), greaterThan(0.1));
      expect(ship.forwardDir.dot(right0).abs(), lessThan(1e-5));
      expect(ship.rightDir.dot(ship.frameUp).abs(), lessThan(1e-5));

      // 3. Cursor RIGHT (dx > 0) yaws cleanly toward rightDir with zero roll.
      ship.pointToward(target);
      final right1 = ship.rightDir.clone();
      ship.addLookInput(0.2, 0.0);
      expect(ship.forwardDir.dot(right1), greaterThan(0.1));
      expect(ship.rightDir.dot(ship.frameUp).abs(), lessThan(1e-5));

      // 4. Camera basis matches drawn ship basis identically.
      expect((p.cameraForward - ship.drawnForward).length, lessThan(1e-6));
      expect((p.cameraUp - ship.drawnUp).length, lessThan(1e-6));
      expect((p.cameraRight - ship.drawnRight).length, lessThan(1e-6));
    }
    p.dismount();
  });

  test('planet gravity tapers smoothly to zero at the weather shell', () {
    expect(Spaceship.planetGravityFactor(0.0), 1.0);
    expect(Spaceship.planetGravityFactor(80.0), 1.0);
    expect(Spaceship.planetGravityFactor(265.0), closeTo(0.5, 0.05));
    expect(Spaceship.planetGravityFactor(PlanetWeatherShell.defaultAltitude), 0.0);
    expect(Spaceship.planetGravityFactor(PlanetWeatherShell.defaultAltitude + 50.0), 0.0);
  });
}
