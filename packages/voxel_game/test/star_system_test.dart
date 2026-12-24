import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:voxel_game/voxel_game.dart';
import 'package:voxel_scene/voxel_scene.dart';

VoxelGameSpec _planetSpec() => VoxelGameSpec(
  seed: 42,
  world: const WorldGenSpec(
    stone: 'stone',
    water: 'water',
    caves: CaveSpec.none,
    biomes: [Biome('plains', top: 'grass', under: 'dirt')],
    planet: PlanetSpec(sideChunks: 4, reliefBlocks: 4, valleyDepth: 2, biomesEnabled: false),
  ),
  blocks: [
    const BlockType('stone', color: 0x808080),
    const BlockType('dirt', color: 0x7A5434),
    const BlockType('grass', color: 0x5A9A42),
    const BlockType('gravel', color: 0x8E8B86),
    const BlockType('cobblestone', color: 0x747474),
    const BlockType('sand', color: 0xD8C688),
    const BlockType('hellstone', color: 0x9C4234),
    const BlockType('water', color: 0x3366CC, shape: BlockShape.liquid),
  ],
  items: [
    const ItemType('spaceship', color: 0xDCE2E8, stack: 1),
    const ItemType('rocket_fuel', color: 0xFF9933),
  ],
  vehicles: const [SpaceshipSpec(item: 'spaceship')],
  sky: const SkySpec(dayLength: 600.0),
);

void main() {
  test('StarSystem revolves planets and Moon on the XZ stellar plane around the Sun', () {
    final sys = StarSystem();

    // Sun stays at star-system origin on the stellar plane.
    final sun0 = sys.systemPosition('sun');
    expect(sun0.x, 0.0);
    expect(sun0.y, 0.0);
    expect(sun0.z, 0.0);

    // Earth and Mars orbit strictly on the y = 0 stellar plane at their configured radii.
    final e0 = sys.systemPosition('earth');
    final m0 = sys.systemPosition('mars');
    expect(e0.y, closeTo(0.0, 1e-9));
    expect(m0.y, closeTo(0.0, 1e-9));
    expect(math.sqrt(e0.x * e0.x + e0.z * e0.z), closeTo(2000.0, 1e-6));
    expect(math.sqrt(m0.x * m0.x + m0.z * m0.z), closeTo(3100.0, 1e-6));

    // Advance by a quarter of Earth's orbital period -> Earth revolves 90° on XZ plane.
    sys.advance(150.0);
    final eQuarter = sys.systemPosition('earth');
    expect(eQuarter.y, closeTo(0.0, 1e-9));
    expect(math.sqrt(eQuarter.x * eQuarter.x + eQuarter.z * eQuarter.z), closeTo(2000.0, 1e-6));
    final dot = (e0.x * eQuarter.x + e0.z * eQuarter.z) / (2000.0 * 2000.0);
    expect(dot, closeTo(0.0, 1e-6), reason: 'Earth rotated 90° around the Sun on the stellar plane');

    // Moon revolves around Earth maintaining its orbital radius (~960 blocks).
    final moonRel = sys.relativePosition('moon', anchorId: 'earth');
    expect(moonRel.length, closeTo(960.0, 1e-3));
  });

  test('Sun-driven day/night cycle lights sunward faces and darkens opposite faces on all bodies', () {
    final sys = StarSystem();

    for (final bodyId in const ['earth', 'moon', 'mars']) {
      final sunDir = sys.sunDirectionFor(bodyId);
      final daySide = sys.daylightAt(bodyId, sunDir);
      final nightSide = sys.daylightAt(bodyId, -sunDir);
      expect(daySide, greaterThan(0.95), reason: '$bodyId sunward side should be full daylight');
      expect(nightSide, lessThan(0.05), reason: '$bodyId anti-sunward side should be full night');
    }

    // Half a day later on Earth, +Y flips from bright noon to dark midnight.
    final noonTop = sys.daylightAt('earth', Vector3(0, 1, 0), dayPhaseOverride: 0.5);
    final nightTop = sys.daylightAt('earth', Vector3(0, 1, 0), dayPhaseOverride: 0.0);
    expect(noonTop, greaterThan(0.95));
    expect(nightTop, lessThan(0.05));
  });

  test('VoxelGame orbits the Moon and Mars smoothly and carries landed bodies with the Moon', () async {
    final game = await VoxelGame.startHeadless(_planetSpec(), loadRadius: 2);
    addTearDown(game.dispose);

    expect(game.starSystem, isNotNull);
    expect(game.moon, isNotNull);
    expect(game.mars, isNotNull);

    // Pump frames until spawn chunks load and the player is placed.
    for (var i = 0; i < 60 && !game.player.placed; i++) {
      game.frame(1 / 60);
      await Future<void>.delayed(Duration.zero);
    }
    expect(game.player.placed, isTrue);

    final moon = game.moon!;
    final mars = game.mars!;
    final moonStart = moon.center.clone();
    final marsStart = mars.center.clone();

    // Place a spaceship right on top of the Moon's surface and advance 5 seconds.
    final shipSpec = game.spec.vehicles.whereType<SpaceshipSpec>().first;
    final ship = Spaceship(shipSpec, moon.center + Vector3(0, moon.spec.halfBlocks + 8.0, 0));
    game.add(ship);

    for (var i = 0; i < 60 * 5; i++) {
      game.step(1 / 60);
    }

    // Both Moon and Mars visibly advanced along their orbits on the stellar plane.
    expect((moon.center - moonStart).length, greaterThan(50.0));
    expect((mars.center - marsStart).length, greaterThan(20.0));

    // The spaceship stayed cleanly carried on the orbiting lunar surface.
    expect(moon.surfaceDistance(ship.position), lessThan(12.0));
  });

  test('ambient light and lighting normal transition gradually across pole <-> standard planet face edges', () {
    final center = Vector3.zero();
    const half = 64.0;
    final sunDir = Vector3(1.0, 0.25, 0.0)..normalize();

    // Pure +Y north pole interior -> exact (0, 1, 0).
    final poleCenter = VoxelGame.smoothPlanetLightingUp(Vector3(0, 64, 0), center: center, halfBlocks: half);
    expect(poleCenter.distanceTo(Vector3(0, 1, 0)), lessThan(1e-5));

    // Approaching the +X edge from +Y gradually tilts the lighting normal toward +X.
    final midApproach = VoxelGame.smoothPlanetLightingUp(Vector3(52, 64, 0), center: center, halfBlocks: half);
    expect(midApproach.x, greaterThan(0.2));
    expect(midApproach.y, greaterThan(0.6));

    // Across the +Y / +X edge seam, both lighting normal and SkyLook ambient are C¹ continuous.
    final justPoleSide = VoxelGame.smoothPlanetLightingUp(Vector3(63.9, 64.0, 0), center: center, halfBlocks: half);
    final justFaceSide = VoxelGame.smoothPlanetLightingUp(Vector3(64.0, 63.9, 0), center: center, halfBlocks: half);
    expect(justPoleSide.distanceTo(justFaceSide), lessThan(0.01));

    final ambPole = SkyLook.at(0.5, up: justPoleSide, sunDirectionOverride: sunDir).ambient;
    final ambFace = SkyLook.at(0.5, up: justFaceSide, sunDirectionOverride: sunDir).ambient;
    expect(ambPole.distanceTo(ambFace), lessThan(0.02), reason: 'no sudden ambient jump at face edge');

    // Pure +X face interior -> exact (1, 0, 0).
    final faceCenter = VoxelGame.smoothPlanetLightingUp(Vector3(64, 0, 0), center: center, halfBlocks: half);
    expect(faceCenter.distanceTo(Vector3(1, 0, 0)), lessThan(1e-5));
  });

  test('Water World planet orbits the Sun and all celestial bodies are within camera far-plane LoD range from each other', () async {
    final game = await VoxelGame.startHeadless(_planetSpec(), loadRadius: 2);
    addTearDown(game.dispose);

    for (var i = 0; i < 60 && !game.player.placed; i++) {
      game.frame(1 / 60);
      await Future<void>.delayed(Duration.zero);
    }
    expect(game.player.placed, isTrue);

    final sys = game.starSystem!;
    final water = game.waterWorld;
    expect(water, isNotNull);
    expect(water!.spec.type, PlanetType.waterWorld);
    expect(water.spec.seaOffset, isNotNull);

    // Confirm Water World is predominantly ocean (>70% water columns across surface).
    var waterCols = 0;
    var totalCols = 0;
    final half = water.spec.halfBlocks;
    for (var u = -half; u <= half; u += 8) {
      for (var v = -half; v <= half; v += 8) {
        totalCols++;
        if (water.generator.planetColumnAt(u, v).isWater) waterCols++;
      }
    }
    expect(waterCols / totalCols, greaterThan(0.70), reason: 'Water World should be predominantly ocean');

    // Verify Water World orbits on the XZ stellar plane.
    final wPos0 = sys.systemPosition('water_world');
    expect(wPos0.y, closeTo(0.0, 1e-9));
    expect(math.sqrt(wPos0.x * wPos0.x + wPos0.z * wPos0.z), closeTo(1400.0, 1e-6));

    // Verify from EVERY celestial body, camera.fovFar covers EVERY OTHER body in the star system.
    final p = game.world.generator.spec.planet!;
    final earthPos = Vector3(p.cx.toDouble(), p.cy.toDouble(), p.cz.toDouble());
    final allCenters = <String, Vector3>{
      'earth': earthPos,
      'moon': game.moon!.center,
      'mars': game.mars!.center,
      'water_world': water.center,
      'sun': sys.relativePosition('sun', anchorOrigin: earthPos),
    };
    for (final vantage in allCenters.entries) {
      game.player.position = vantage.value + Vector3(0.0, 90.0, 0.0);
      game.frame(1 / 60);
      final cam = game.camera() as MirroredCamera;
      for (final target in allCenters.entries) {
        if (target.key == vantage.key) continue;
        final dist = (target.value - cam.position).length;
        expect(
          cam.fovFar,
          greaterThan(dist + 250.0),
          reason: '${target.key} must be within fovFar from ${vantage.key}',
        );
      }
    }
  });
}
