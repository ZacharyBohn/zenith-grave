import 'dart:math' as math;

import 'package:vector_math/vector_math.dart';
import 'package:voxel_engine/core.dart' show Vec3d;

/// Analytic orbital parameters for a celestial body revolving on the star
/// system's XZ stellar plane (`y = 0`, normal `+Y`).
final class OrbitalBodySpec {
  const OrbitalBodySpec({
    required this.id,
    required this.name,
    required this.orbitRadius,
    required this.orbitPeriodSeconds,
    required this.halfExtent,
    this.initialPhase = 0.0,
    this.inclination = 0.0,
    this.axialTilt = 0.45,
    this.dayPeriodSeconds = 0.0,
    this.parentId,
  });

  /// Stable body identifier (`'sun'`, `'earth'`, `'moon'`, `'mars'`, ...).
  final String id;

  /// Human-readable display name.
  final String name;

  /// Circular orbital radius on the stellar plane (blocks). `0` for the central star.
  final double orbitRadius;

  /// Time for one full 2π revolution around [parentId] (or the Sun if null), in seconds.
  final double orbitPeriodSeconds;

  /// Half-extent of the cubic body in blocks.
  final double halfExtent;

  /// Starting orbital angle (radians) at `t = 0`.
  final double initialPhase;

  /// Subtle orbital inclination above/below the XZ stellar plane (radians).
  final double inclination;

  /// Planetary axial obliquity (radians) giving `+Y`/`-Y` polar faces a real
  /// seasonal/diurnal day-night cycle alongside the 4 equatorial faces.
  final double axialTilt;

  /// Optional independent day-cycle period (seconds). When `0`, day/night
  /// follows the orbital / game clock directly.
  final double dayPeriodSeconds;

  /// Parent body id (`null` = orbits the Sun at the system origin).
  final String? parentId;
}

/// Deterministic `float64` (`Vec3d`) star-system ephemeris placing the cubic
/// Sun at `(0, 0, 0)` on the canonical XZ stellar plane (`stellarUp = +Y`),
/// with planets orbiting the Sun on the stellar plane and moons orbiting their
/// parent planets.
///
/// Supports an **active-body floating origin** (anchored to Earth's integer
/// voxel grid `(anchorOrigin)`) so Earth's chunks, portals, saves, and physics
/// stay stationary in integer coordinates while the Sun, Moon, and outer
/// planets revolve smoothly around their exact relative orbits.
class StarSystem {
  /// Builds the default star system: central Sun, Earth orbiting on the stellar
  /// plane, Moon orbiting Earth, and Mars on an outer stellar-plane orbit.
  StarSystem({
    List<OrbitalBodySpec>? bodies,
    this.daySeconds = 1200.0,
    double initialTime = 0.0,
  }) : _time = initialTime {
    final list = bodies ?? defaultBodies;
    for (final b in list) {
      _bodies[b.id] = b;
    }
  }

  /// Canonical stellar plane normal (`+Y`).
  static final Vector3 stellarUp = Vector3(0.0, 1.0, 0.0);

  /// Default star system bodies lying on the XZ stellar plane.
  static const List<OrbitalBodySpec> defaultBodies = [
    OrbitalBodySpec(
      id: 'sun',
      name: 'Sun',
      orbitRadius: 0.0,
      orbitPeriodSeconds: 0.0,
      halfExtent: 190.0,
      axialTilt: 0.0,
    ),
    OrbitalBodySpec(
      id: 'earth',
      name: 'Planet',
      orbitRadius: 2000.0,
      orbitPeriodSeconds: 600.0,
      halfExtent: 64.0,
      // Starts at +45° so Sun starts at (-1414, 0, -1414) relative to Earth.
      initialPhase: math.pi * 0.25,
      axialTilt: 0.48,
    ),
    OrbitalBodySpec(
      id: 'moon',
      name: 'Moon',
      orbitRadius: 960.0,
      orbitPeriodSeconds: 420.0,
      halfExtent: 80.0,
      parentId: 'earth',
      // Starts ahead/right of Earth on the stellar plane with a gentle 3° tilt.
      initialPhase: -0.92,
      inclination: 0.055,
      axialTilt: 0.35,
    ),
    OrbitalBodySpec(
      id: 'water_world',
      name: 'Water World',
      orbitRadius: 1400.0,
      orbitPeriodSeconds: 480.0,
      halfExtent: 80.0,
      initialPhase: 0.08,
      axialTilt: 0.32,
    ),
    OrbitalBodySpec(
      id: 'mars',
      name: 'Mars',
      orbitRadius: 3100.0,
      orbitPeriodSeconds: 960.0,
      halfExtent: 80.0,
      initialPhase: 1.55,
      axialTilt: 0.44,
    ),
  ];

  final Map<String, OrbitalBodySpec> _bodies = {};

  /// Length of one planetary day in seconds (synced with `SkySpec.daySeconds`).
  final double daySeconds;

  double _time;

  /// Current star-system orbital clock in seconds.
  double get orbitalTime => _time;

  /// All registered orbital body specs.
  Iterable<OrbitalBodySpec> get bodies => _bodies.values;

  /// Looks up a body spec by [id], or null.
  OrbitalBodySpec? body(String id) => _bodies[id];

  /// Advances orbital simulation time by [dt] seconds.
  void advance(double dt) {
    if (dt > 0.0 && dt.isFinite) {
      _time += dt;
    }
  }

  /// Sets orbital simulation time directly (e.g. when restoring a save or testing).
  void setTime(double seconds) {
    if (seconds.isFinite) _time = seconds;
  }

  /// Computes the `float64` position of [id] in star-system inertial space
  /// (Sun at `(0, 0, 0)`, orbital plane `y = 0`).
  Vec3d systemPosition(String id, {double? atTime}) {
    final spec = _bodies[id];
    if (spec == null) return Vec3d.zero;
    final t = atTime ?? _time;
    final parentPos = spec.parentId != null ? systemPosition(spec.parentId!, atTime: t) : Vec3d.zero;
    if (spec.orbitRadius <= 0.0 || spec.orbitPeriodSeconds <= 0.0) {
      return parentPos;
    }
    final omega = (2.0 * math.pi) / spec.orbitPeriodSeconds;
    final angle = spec.initialPhase + omega * t;
    final cosA = math.cos(angle);
    final sinA = math.sin(angle);
    final cosI = math.cos(spec.inclination);
    final sinI = math.sin(spec.inclination);
    return Vec3d(
      parentPos.x + spec.orbitRadius * cosA,
      parentPos.y + spec.orbitRadius * sinA * sinI,
      parentPos.z + spec.orbitRadius * sinA * cosI,
    );
  }

  /// Computes the instantaneous `float64` orbital velocity of [id] in
  /// star-system inertial space (blocks/second).
  Vec3d systemVelocity(String id, {double? atTime}) {
    final spec = _bodies[id];
    if (spec == null) return Vec3d.zero;
    final t = atTime ?? _time;
    final parentVel = spec.parentId != null ? systemVelocity(spec.parentId!, atTime: t) : Vec3d.zero;
    if (spec.orbitRadius <= 0.0 || spec.orbitPeriodSeconds <= 0.0) {
      return parentVel;
    }
    final omega = (2.0 * math.pi) / spec.orbitPeriodSeconds;
    final angle = spec.initialPhase + omega * t;
    final v = spec.orbitRadius * omega;
    final cosI = math.cos(spec.inclination);
    final sinI = math.sin(spec.inclination);
    return Vec3d(
      parentVel.x - v * math.sin(angle),
      parentVel.y + v * math.cos(angle) * sinI,
      parentVel.z + v * math.cos(angle) * cosI,
    );
  }

  /// Computes [id]'s world position in the floating local frame where
  /// [anchorId] (default `'earth'`) stays stationary at [anchorOrigin].
  Vector3 relativePosition(
    String id, {
    String anchorId = 'earth',
    Vector3? anchorOrigin,
    double? atTime,
  }) {
    final p = systemPosition(id, atTime: atTime);
    final a = systemPosition(anchorId, atTime: atTime);
    final (dx, dy, dz) = p.relativeTo(a);
    if (anchorOrigin == null) return Vector3(dx, dy, dz);
    return Vector3(anchorOrigin.x + dx, anchorOrigin.y + dy, anchorOrigin.z + dz);
  }

  /// Computes [id]'s relative orbital velocity in the floating frame anchored
  /// at [anchorId] (blocks/second).
  Vector3 relativeVelocity(
    String id, {
    String anchorId = 'earth',
    double? atTime,
  }) {
    final v = systemVelocity(id, atTime: atTime);
    final a = systemVelocity(anchorId, atTime: atTime);
    final (dx, dy, dz) = v.relativeTo(a);
    return Vector3(dx, dy, dz);
  }

  /// True unit vector pointing from [bodyId] toward the Sun, combined with
  /// [bodyId]'s axial obliquity so both equatorial (`±X`, `±Z`) and polar
  /// (`±Y`) faces experience a real day/night cycle synchronized with [timeOfDay]
  /// (`0.0` midnight .. `0.5` noon on `+Y`, matching the game clock).
  ///
  /// When [dayPhaseOverride] is null, the diurnal spin is derived directly from
  /// the body's orbital position around the Sun.
  Vector3 sunDirectionFor(
    String bodyId, {
    double? dayPhaseOverride,
    double? atTime,
  }) {
    final spec = _bodies[bodyId];
    final t = atTime ?? _time;
    final sunPos = systemPosition('sun', atTime: t);
    final bodyPos = systemPosition(bodyId, atTime: t);
    final (dx, dy, dz) = sunPos.relativeTo(bodyPos);
    final toSun = Vector3(dx, dy, dz);
    if (toSun.length2 < 1e-6) {
      return Vector3(0.0, 1.0, 0.0);
    }
    toSun.normalize();

    final tilt = spec?.axialTilt ?? 0.0;
    if (tilt <= 1e-4) return toSun;

    // Combine true orbital sun azimuth on the stellar plane with axial
    // obliquity driven by the body's day/year phase so +Y and -Y faces also
    // sweep smoothly between sunlit summer day and starry winter night.
    final phase = dayPhaseOverride ??
        (spec != null && spec.orbitPeriodSeconds > 0.0
            ? (0.5 + (t / spec.orbitPeriodSeconds)) % 1.0
            : 0.5);
    final elevSin = math.sin((phase - 0.25) * 2.0 * math.pi) * math.sin(tilt);
    final horizScale = math.sqrt(math.max(0.0, 1.0 - elevSin * elevSin));
    final horiz = Vector3(toSun.x, 0.0, toSun.z);
    if (horiz.length2 > 1e-6) {
      horiz.normalize();
    } else {
      horiz.setValues(1.0, 0.0, 0.0);
    }
    return Vector3(horiz.x * horizScale, elevSin, horiz.z * horizScale)..normalize();
  }

  /// Scalar daylight factor (`0.0` deep night .. `1.0` full noon) at a surface
  /// with outward normal [surfaceNormal] on [bodyId].
  double daylightAt(
    String bodyId,
    Vector3 surfaceNormal, {
    double? dayPhaseOverride,
    double? atTime,
  }) {
    final sunDir = sunDirectionFor(bodyId, dayPhaseOverride: dayPhaseOverride, atTime: atTime);
    final n = surfaceNormal.length2 > 1e-6 ? surfaceNormal.normalized() : Vector3(0.0, 1.0, 0.0);
    final elev = sunDir.dot(n);
    return (elev * 3.0 + 0.15).clamp(0.0, 1.0);
  }
}
