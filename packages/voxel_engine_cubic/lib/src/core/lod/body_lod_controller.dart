import 'dart:math' as math;

/// Discrete Level-of-Detail tier for any celestial body or chunk ring, from
/// full-resolution interactive voxels down to interstellar galaxy points.
enum BodyLodTier {
  /// Full-resolution 1m (16³) interactive chunks: physics, edits, 3D lighting.
  lod0Full,

  /// 2× downsampled (2m) surface-only chunk ring with 1-voxel skirts.
  lod1Mid,

  /// 4× downsampled (4m) surface-only chunk ring with 1-voxel skirts.
  lod2Far,

  /// Single merged 6-face height-baked planet proxy mesh (~12 KB, 1 draw call).
  lod3PlanetProxy,

  /// Distant solar-system body: 12-triangle textured cube or lit sprite.
  lod4SystemBody,

  /// Interstellar / galaxy-scale instanced star point.
  lod5GalaxyPoint,
}

/// Double-precision (`float64`) astronomical position relative to a parent
/// reference frame (Galaxy -> StarSystem -> Planet -> Chunk).
///
/// Converting to camera-relative `(dx, dy, dz)` on CPU in 64-bit precision
/// before uploading `float32` transforms to the GPU prevents vertex jitter at
/// solar-system (AU) and galactic scales.
final class Vec3d {
  const Vec3d(this.x, this.y, this.z);

  static const Vec3d zero = Vec3d(0.0, 0.0, 0.0);

  final double x, y, z;

  Vec3d operator +(Vec3d other) => Vec3d(x + other.x, y + other.y, z + other.z);
  Vec3d operator -(Vec3d other) => Vec3d(x - other.x, y - other.y, z - other.z);
  Vec3d operator *(double s) => Vec3d(x * s, y * s, z * s);

  /// Euclidean length.
  double get length => math.sqrt(x * x + y * y + z * z);

  /// Chebyshev (cube-norm) distance from [other], matching cubic planet shells.
  double chebyshevTo(Vec3d other) =>
      math.max((x - other.x).abs(), math.max((y - other.y).abs(), (z - other.z).abs()));

  /// Camera-relative offset `(this - cameraOrigin)` ready for `float32` GPU upload.
  (double, double, double) relativeTo(Vec3d cameraOrigin) =>
      (x - cameraOrigin.x, y - cameraOrigin.y, z - cameraOrigin.z);

  @override
  bool operator ==(Object other) => other is Vec3d && x == other.x && y == other.y && z == other.z;

  @override
  int get hashCode => Object.hash(x, y, z);

  @override
  String toString() => 'Vec3d($x, $y, $z)';
}

/// Hierarchical descriptor of a celestial body (planet, moon, star, or station)
/// participating in multi-scale LoD.
final class CelestialBody {
  const CelestialBody({
    required this.id,
    required this.position,
    required this.halfExtent,
    this.parentId,
  });

  /// Stable unique identifier (e.g. `'earth'`, `'moon'`, `'sol'`).
  final String id;

  /// Position in `float64` world (or parent-frame) blocks.
  final Vec3d position;

  /// Half-extent of the body in blocks (e.g. `planet.halfBlocks`).
  final double halfExtent;

  /// Optional parent body id (`null` for root/system bodies).
  final String? parentId;

  /// Distance from [camera] to the nearest point on this body's cubic surface
  /// (0.0 when inside or touching the body).
  double surfaceDistanceTo(Vec3d camera) => math.max(0.0, position.chebyshevTo(camera) - halfExtent);
}

/// Drives imperceptible LoD tier selection and smooth `lodFade` crossfades
/// for a [CelestialBody], using screen-space error (SSE) thresholds and a
/// configurable hysteresis deadband (default 15%) so boundaries never thrash.
final class BodyLodController {
  BodyLodController({
    required this.body,
    this.fullResRadius = 96.0,
    this.hysteresis = 0.15,
    this.fadeSeconds = 0.18,
    BodyLodTier initialTier = BodyLodTier.lod0Full,
  })  : assert(fullResRadius > 0.0),
        assert(hysteresis >= 0.0 && hysteresis < 0.5),
        assert(fadeSeconds > 0.0),
        _tier = initialTier,
        _previousTier = null,
        _fade = 1.0;

  /// The body this controller tracks.
  final CelestialBody body;

  /// Outer distance of full-resolution `LOD 0` chunks from the surface (blocks).
  final double fullResRadius;

  /// Fractional deadband between promote and demote thresholds (0.15 = 15%).
  final double hysteresis;

  /// Duration of the dithered `lodFade` crossfade between two tiers, in seconds.
  final double fadeSeconds;

  BodyLodTier _tier;
  BodyLodTier? _previousTier;
  double _fade;

  /// The active target LoD tier.
  BodyLodTier get tier => _tier;

  /// The outgoing tier while a crossfade is in progress, or `null` when settled.
  BodyLodTier? get outgoingTier => _fade < 1.0 ? _previousTier : null;

  /// Fade progress of [tier] from `0.0` (just entered) to `1.0` (fully opaque).
  /// While transitioning, [outgoingTier] fades out at `1.0 - fade`.
  double get fade => _fade;

  /// Whether two tiers are currently crossfading.
  bool get isCrossfading => _fade < 1.0;

  /// Projects a feature of world size [worldSize] at distance [distance] onto
  /// screen pixels for a viewport of [viewportHeight] pixels and vertical FOV
  /// [fovRadiansY].
  static double projectedPixels({
    required double worldSize,
    required double distance,
    required double viewportHeight,
    required double fovRadiansY,
  }) {
    if (distance <= 1e-4) return double.infinity;
    final focal = viewportHeight / (2.0 * math.tan(fovRadiansY * 0.5));
    return (worldSize * focal) / distance;
  }

  /// Advances tier selection and crossfade state for [camera] over [dt] seconds.
  ///
  /// Returns `true` if the active [tier] changed on this update.
  bool update(
    double dt, {
    required Vec3d camera,
    double viewportHeight = 1080.0,
    double fovRadiansY = 1.2217304764, // 70 deg
  }) {
    if (_fade < 1.0) {
      _fade = math.min(1.0, _fade + dt / fadeSeconds);
      if (_fade >= 1.0) _previousTier = null;
    }

    final d = body.surfaceDistanceTo(camera);
    final bodyDiameter = body.halfExtent * 2.0;
    final bodyPx = projectedPixels(
      worldSize: bodyDiameter,
      distance: math.max(1.0, d + body.halfExtent),
      viewportHeight: viewportHeight,
      fovRadiansY: fovRadiansY,
    );

    final desired = _selectTier(d, bodyPx);
    if (desired == _tier) return false;

    _previousTier = _tier;
    _tier = desired;
    _fade = 0.0;
    return true;
  }

  BodyLodTier _selectTier(double surfaceDist, double bodyPx) {
    final demote = 1.0 + hysteresis;
    final promote = 1.0 - hysteresis;

    // Distance boundaries for chunk tiers (0..R, R..2R, 2R..4R) and angular
    // size boundaries for planetary/system/galaxy tiers.
    final d01 = fullResRadius;
    final d12 = fullResRadius * 2.0;
    final d23 = fullResRadius * 4.0;

    return switch (_tier) {
      BodyLodTier.lod0Full => surfaceDist > d01 * demote ? _coarserThan(surfaceDist, bodyPx, d12, d23) : _tier,
      BodyLodTier.lod1Mid => surfaceDist < d01 * promote
          ? BodyLodTier.lod0Full
          : (surfaceDist > d12 * demote ? _coarserThan(surfaceDist, bodyPx, d12, d23) : _tier),
      BodyLodTier.lod2Far => surfaceDist < d12 * promote
          ? _finerThan(surfaceDist, d01, d12)
          : (surfaceDist > d23 * demote ? _orbitalTier(bodyPx) : _tier),
      BodyLodTier.lod3PlanetProxy => surfaceDist < d23 * promote
          ? _finerThan(surfaceDist, d01, d12)
          : (bodyPx < 12.0 * promote ? _orbitalTier(bodyPx) : _tier),
      BodyLodTier.lod4SystemBody => bodyPx > 12.0 * demote
          ? (surfaceDist < d23 * promote ? _finerThan(surfaceDist, d01, d12) : BodyLodTier.lod3PlanetProxy)
          : (bodyPx < 3.0 * promote ? BodyLodTier.lod5GalaxyPoint : _tier),
      BodyLodTier.lod5GalaxyPoint => bodyPx > 3.0 * demote
          ? (surfaceDist < d23 * promote ? _finerThan(surfaceDist, d01, d12) : _orbitalTier(bodyPx))
          : _tier,
    };
  }

  BodyLodTier _finerThan(double d, double d01, double d12) {
    if (d <= d01) return BodyLodTier.lod0Full;
    if (d <= d12) return BodyLodTier.lod1Mid;
    return BodyLodTier.lod2Far;
  }

  BodyLodTier _coarserThan(double d, double bodyPx, double d12, double d23) {
    if (d <= d12) return BodyLodTier.lod1Mid;
    if (d <= d23) return BodyLodTier.lod2Far;
    return _orbitalTier(bodyPx);
  }

  BodyLodTier _orbitalTier(double bodyPx) {
    if (bodyPx < 3.0) return BodyLodTier.lod5GalaxyPoint;
    if (bodyPx < 12.0) return BodyLodTier.lod4SystemBody;
    return BodyLodTier.lod3PlanetProxy;
  }
}
