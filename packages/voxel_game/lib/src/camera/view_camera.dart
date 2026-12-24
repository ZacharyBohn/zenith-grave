import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';
import 'package:voxel_scene/voxel_scene.dart';

import '../core/voxel_game.dart';
import '../player/player_spec.dart';
import '../ships/custom_ship.dart';
import '../vehicles/spaceship.dart';
import 'shoulder_orbit.dart';
import 'view_bob.dart';

/// The player's camera: the eye in first person, a [ShoulderOrbit] in third
/// person that is pulled in by walls, a cinematic 6-DOF chase view when
/// piloting a [Spaceship], a [ViewBob] on foot and a blow's shake
/// (`PlayerEntity.shake`); as wide as the player's `GameSettings.fov`.
class ViewCamera {
  /// The third-person seat.
  final ShoulderOrbit orbit = ShoulderOrbit();

  /// The walk's sway of the eye.
  final ViewBob viewBob = ViewBob();

  /// Whether the view bobs: the player's `GameSettings.viewBob`.
  bool bob = true;

  double? _lastTime;
  double _shipZoom = 0.0;
  final math.Random _jolt = math.Random(7);

  /// This frame's camera for [game]'s player: its eye where the player is
  /// drawn this frame, between two steps; its turn the player's own, which the
  /// look moves every frame. The bob and the pull-out move by the time drawn
  /// ([VoxelGame.drawnTime]), every frame.
  Camera camera(VoxelGame game) {
    final p = game.player;
    final now = game.drawnTime, last = _lastTime;
    final dt = last == null ? 0.0 : math.max(0.0, now - last);
    _lastTime = now;
    final ship = p.riding is Spaceship ? p.riding! as Spaceship : null;
    final customShip = p.riding is CustomShip ? p.riding! as CustomShip : null;
    final anyShip = ship != null || customShip != null;
    final fwd = p.cameraForward;
    // The right and up of the look, rigidly rotated by PlayerEntity's smooth
    // quaternion tween during cubic-planet face transitions (or the spacecraft's
    // attitude quaternion while piloting).
    final right = p.cameraRight;
    final up = p.cameraUp;
    // How fast the player crosses the ground plane of their gravity frame.
    var horiz2 = 0.0;
    for (var a = 0; a < 3; a++) {
      if (a != p.upAxis) horiz2 += p.velocity[a] * p.velocity[a];
    }
    final speed = math.sqrt(horiz2);
    viewBob.update(
      dt,
      walking: p.onFloor && speed > 0.6 && p.riding == null,
      speed: speed,
      walkSpeed: p.spec.walkSpeed,
      right: right,
      up: up,
      enabled: bob,
    );
    var sway = viewBob.offset;
    // Smoothly ease the spacecraft chase pullback in/out (0..1).
    final targetZoom = anyShip ? 1.0 : 0.0;
    _shipZoom += (targetZoom - _shipZoom) * math.min(1.0, dt * 6.0);
    // A blow shakes the eye (never the aim) by its damage, and dies out.
    // Thruster burn adds a subtle tactile engine rumble.
    final thrustShake = ship != null
        ? (ship.firingForward || ship.firingUpward ? 0.04 : (ship.thrusting ? 0.018 : 0.0))
        : (customShip != null && (customShip.firingForward || customShip.firingUpward) ? 0.035 : 0.0);
    final k = p.shake + thrustShake;
    if (k > 0.0) sway += right * ((_jolt.nextDouble() * 2 - 1) * k) + up * ((_jolt.nextDouble() * 2 - 1) * k);
    final Vector3 eye;
    if (p.cameraMode == CameraMode.firstPerson) {
      if (ship != null) {
        // Cockpit canopy view looking straight along the spacecraft's nose.
        eye = ship.drawnPosition + up * 1.18 + fwd * 0.55 + sway;
      } else if (customShip != null) {
        // Seated in the custom ship's driver_seat looking out its windows.
        eye = customShip.seat() + up * 1.25 + sway;
      } else {
        eye = p.drawnEye + sway;
      }
    } else {
      final pivot = ship != null
          ? ship.drawnPosition + up * 1.05
          : (customShip != null
              ? customShip.drawnCenter
              : p.drawnPosition + p.visualUp * (1.5 + 0.6 * _shipZoom));
      final back = -fwd;
      final world = game.world;
      // The bedrock row stops the orbit's probe only in an open-sky world: a
      // planet has space below every face.
      final planetSpace = game.world.generator.spec.planet != null;
      bool clearCell(int x, int y, int z) {
        if (y < 0 && !planetSpace) return false;
        final b = world.getBlockXYZ(x, y, z);
        return !(world.table.isOpaque(b) || world.table.isSolid(b));
      }

      if (anyShip) {
        final shipSpan = customShip == null
            ? 7.8
            : math.max(10.5, customShip.boundingRadius * 3.0);
        final desiredLift = customShip == null ? 2.05 : math.max(3.0, customShip.boundingRadius * 0.9);
        final offsetDir = (back * shipSpan + up * desiredLift);
        final dist = offsetDir.length;
        final rayDir = offsetDir / dist;
        var clearDist = dist;
        // Pull camera closer if terrain blocks the view near the planet surface.
        final planet = game.world.generator.spec.planet;
        final nearPlanet = planet == null ||
            math.max(
                  (pivot.x - planet.cx).abs(),
                  math.max((pivot.y - planet.cy).abs(), (pivot.z - planet.cz).abs()),
                ) <=
                planet.halfBlocks + planet.maxPeakBlocks + 24.0;
        if (nearPlanet) {
          for (var d = 1.6; d <= dist; d += 0.4) {
            final probe = pivot + rayDir * d;
            if (!clearCell(probe.x.floor(), probe.y.floor(), probe.z.floor())) {
              clearDist = math.max(2.2, d - 0.5);
              break;
            }
          }
        }
        eye = pivot + rayDir * clearDist + sway;
      } else {
        orbit.settle(dt, pivot: pivot, right: right, up: up, back: back, jitter: sway, cellIsClear: clearCell);
        final baseOffset = orbit.offset(right, up, back, orbit.current);
        final shipPull = back * (4.8 * _shipZoom) + up * (0.9 * _shipZoom);
        eye = pivot + baseOffset + shipPull + sway;
      }
    }
    game.stats.addView(eye, fwd);
    final planet = game.world.generator.spec.planet;
    final shellReach = planet == null
        ? 0.0
        : (planet.halfBlocks + (game.weatherShell?.altitude ?? PlanetWeatherShell.defaultAltitude)) * 2.2;
    // Extend far plane in planet/space worlds so EVERY celestial body in the
    // star system (Sun, Earth, Moon, Mars, Water World) is visible from every
    // other body across the full diameter of the star system.
    final moon = game.moon;
    final mars = game.mars;
    final waterWorld = game.waterWorld;
    final sun = game.sunBody;
    var spaceReach = 0.0;
    if (planet != null) {
      spaceReach = 10000.0;
      spaceReach = math.max(
        spaceReach,
        (eye - Vector3(planet.cx.toDouble(), planet.cy.toDouble(), planet.cz.toDouble())).length +
            planet.halfBlocks * 4.0,
      );
      if (moon != null) {
        spaceReach = math.max(spaceReach, (eye - moon.center).length + moon.spec.halfBlocks * 4.0);
      }
      if (mars != null) {
        spaceReach = math.max(spaceReach, (eye - mars.center).length + mars.spec.halfBlocks * 4.0);
      }
      if (waterWorld != null) {
        spaceReach = math.max(spaceReach, (eye - waterWorld.center).length + waterWorld.spec.halfBlocks * 4.0);
      }
      if (sun != null) {
        spaceReach = math.max(spaceReach, (eye - sun.center).length + sun.halfExtent * 6.0);
      }
    }
    return MirroredCamera(
      position: eye,
      target: eye + fwd + up * viewBob.pitch,
      up: up + right * viewBob.roll,
      fovRadiansY: game.settings.value.fov * math.pi / 180.0,
      fovNear: _shipZoom > 0.5 ? 0.15 : 0.05,
      fovFar: math.max(game.viewDistance + 16.0, math.max(shellReach, spaceReach)),
    );
  }
}