import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
// The engine's own gpu shim: Geometry.draw and StencilConfig are typed against
// it (matching TerrainMaterial).
// ignore: implementation_imports
import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

import 'box_mesh.dart';

/// A [MeshGeometry] for translucent cloud slabs that uses the hardware stencil
/// buffer to ensure every screen pixel is shaded by at most one cloud fragment
/// (preventing overlapping clouds from double-occluding), and supports
/// zero-allocation front-to-back box index sorting so nearer clouds always win
/// over farther (or fogged) clouds.
class _StencilOnceCloudGeometry extends MeshGeometry {
  _StencilOnceCloudGeometry._({
    required super.positions,
    required super.normals,
    required super.indices,
    required Float32List boxCenters,
    required Uint16List canonicalIndices,
  }) : _boxCenters = boxCenters,
       _boxCount = boxCenters.length ~/ 3,
       _canonicalIndices = canonicalIndices,
       _sortedIndices = Uint16List(canonicalIndices.length),
       _order = List<int>.generate(boxCenters.length ~/ 3, (i) => i),
       _dist2 = Float32List(boxCenters.length ~/ 3),
       super.fromArrays(retainCpuData: false);

  factory _StencilOnceCloudGeometry.fromBoxes(List<Aabb3> boxes) {
    final arrays = BoxMesh.arrays(boxes);
    final centers = Float32List(boxes.length * 3);
    for (var i = 0; i < boxes.length; i++) {
      final b = boxes[i];
      centers[i * 3] = (b.min.x + b.max.x) * 0.5;
      centers[i * 3 + 1] = (b.min.y + b.max.y) * 0.5;
      centers[i * 3 + 2] = (b.min.z + b.max.z) * 0.5;
    }
    return _StencilOnceCloudGeometry._(
      positions: arrays.positions,
      normals: arrays.normals,
      indices: arrays.indices,
      boxCenters: centers,
      canonicalIndices: arrays.indices,
    );
  }

  static const int _indicesPerBox = 36;
  static const int _ringSlots = 2;

  static final gpu.StencilConfig _drawOnce = gpu.StencilConfig(
    compareFunction: gpu.CompareFunction.notEqual,
    depthStencilPassOperation: gpu.StencilOperation.setToReferenceValue,
  );
  static final gpu.StencilConfig _noStencil = gpu.StencilConfig();

  final Float32List _boxCenters;
  final int _boxCount;
  final Uint16List _canonicalIndices;
  final Uint16List _sortedIndices;
  final List<int> _order;
  final Float32List _dist2;

  List<gpu.DeviceBuffer>? _indexBuffers;
  List<gpu.BufferView>? _indexViews;
  int _ringSlot = 0;

  /// Reorders box index slices front-to-back relative to [localCameraPos]
  /// (in unit-cube cloud coordinates) using a 2-slot GPU ring buffer so the
  /// nearest cloud always stamps the stencil buffer first.
  void sortFrontToBack(Vector3 localCameraPos) {
    if (_boxCount <= 1) return;
    final cx = localCameraPos.x;
    final cy = localCameraPos.y;
    final cz = localCameraPos.z;
    for (var i = 0; i < _boxCount; i++) {
      final dx = _boxCenters[i * 3] - cx;
      final dy = _boxCenters[i * 3 + 1] - cy;
      final dz = _boxCenters[i * 3 + 2] - cz;
      _dist2[i] = dx * dx + dy * dy + dz * dz;
    }
    // Insertion sort on <= 30 elements: allocation-free and fast on nearly
    // sorted orders from frame to frame.
    for (var i = 1; i < _boxCount; i++) {
      final key = _order[i];
      final keyDist = _dist2[key];
      var j = i - 1;
      while (j >= 0 && _dist2[_order[j]] > keyDist) {
        _order[j + 1] = _order[j];
        j--;
      }
      _order[j + 1] = key;
    }

    for (var i = 0; i < _boxCount; i++) {
      final srcBase = _order[i] * _indicesPerBox;
      final dstBase = i * _indicesPerBox;
      for (var k = 0; k < _indicesPerBox; k++) {
        _sortedIndices[dstBase + k] = _canonicalIndices[srcBase + k];
      }
    }

    final byteLength = _sortedIndices.lengthInBytes;
    if (_indexBuffers == null) {
      _indexBuffers = List<gpu.DeviceBuffer>.generate(
        _ringSlots,
        (_) => gpu.gpuContext.createDeviceBuffer(
          gpu.StorageMode.hostVisible,
          byteLength,
        ),
      );
      _indexViews = List<gpu.BufferView>.generate(
        _ringSlots,
        (s) => gpu.BufferView(
          _indexBuffers![s],
          offsetInBytes: 0,
          lengthInBytes: byteLength,
        ),
      );
    }
    final slot = _ringSlot;
    _ringSlot = (_ringSlot + 1) % _ringSlots;
    _indexBuffers![slot].overwrite(ByteData.sublistView(_sortedIndices));
    setIndices(_indexViews![slot], gpu.IndexType.int16);
  }

  @override
  void draw(gpu.RenderPass pass, {int instanceCount = 1}) {
    pass.setStencilReference(1);
    pass.setStencilConfig(_drawOnce);
    super.draw(pass, instanceCount: instanceCount);
    pass.setStencilConfig(_noStencil);
    pass.setStencilReference(0);
  }
}

/// A giant hollow cubic weather layer surrounding a cubic planet at [altitude]
/// blocks (default 450) above the planet's surface on all six faces.
///
/// Volumetric blocky cloud slabs are distributed across every face of the huge
/// cube (`±X`, `±Y`, `±Z`), rendered via [_StencilOnceCloudGeometry] so
/// overlapping clouds (on the same face, across adjacent faces, or between fair
/// and storm decks) blend at most once per pixel without double-occluding.
/// Cloud brightness and tint follow time of day (`skyLight`), solar angle,
/// weather `overcast`, and lightning `flash`; the shell also defines the outer
/// boundary of precipitation via [isInside].
class PlanetWeatherShell {
  /// Creates a cubic weather/cloud shell around a planet, seeded
  /// deterministically by [seed].
  ///
  /// [altitude] defines the outer atmospheric / gravity-well boundary (for
  /// [contains] and [isInside]), while [cloudAltitude] places the visible 6-face
  /// cloud & storm deck cleanly in the planet's upper atmosphere so it looks
  /// natural both from the surface and from outer space / the Moon.
  PlanetWeatherShell({
    this.altitude = defaultAltitude,
    this.cloudAltitude = defaultCloudAltitude,
    this.seed = 2024,
  }) {
    final fairByFace = cloudBoxesByFace(seed: seed);
    final stormByFace = stormBoxesByFace(seed: seed);
    _materials = List<UnlitMaterial>.generate(6, (_) {
      return UnlitMaterial()
        ..vertexColorWeight = 0.0
        ..alphaMode = AlphaMode.blend
        ..baseColorFactor = Vector4(1.30, 1.33, 1.38, 0.84);
    });
    _stormMaterials = List<UnlitMaterial>.generate(6, (_) {
      return UnlitMaterial()
        ..vertexColorWeight = 0.0
        ..alphaMode = AlphaMode.blend
        ..baseColorFactor = Vector4(0.55, 0.60, 0.68, 0.0);
    });
    _fairNodes = <Node>[];
    _fairGeometries = <_StencilOnceCloudGeometry>[];
    _stormNodes = <Node>[];
    _stormGeometries = <_StencilOnceCloudGeometry>[];
    for (var f = 0; f < 6; f++) {
      final fairGeo = _StencilOnceCloudGeometry.fromBoxes(fairByFace[f]);
      _fairGeometries.add(fairGeo);
      final fairNode = Node(
        name: 'PlanetCloudsFace$f',
        mesh: Mesh(fairGeo, _materials[f]),
      )
        ..shadowCastingMode = ShadowCastingMode.off
        ..renderOrder = (-16 + f).toDouble();
      _fairNodes.add(fairNode);
      node.add(fairNode);

      final stormGeo = _StencilOnceCloudGeometry.fromBoxes(stormByFace[f]);
      _stormGeometries.add(stormGeo);
      final stormNode = Node(
        name: 'PlanetStormFace$f',
        mesh: Mesh(stormGeo, _stormMaterials[f]),
      )
        ..shadowCastingMode = ShadowCastingMode.off
        ..renderOrder = (-10 + f).toDouble()
        ..visible = false;
      _stormNodes.add(stormNode);
      node.add(stormNode);
    }
  }

  /// Default outer altitude of the planet's atmosphere / gravity well, in blocks.
  /// Kept well below the Moon's orbit (+820) so the Moon sits in dry vacuum space.
  static const double defaultAltitude = 450.0;

  /// Default altitude of the visible 6-face cloud & storm layer above the
  /// planet's nominal surface, in blocks. Sits cleanly above the tallest
  /// mountain peaks (~20-28 blocks) on all six faces while wrapping tightly
  /// around the planet when viewed from space.
  static const double defaultCloudAltitude = 44.0;

  /// Outer atmospheric boundary altitude, in blocks.
  final double altitude;

  /// Altitude of the visible cloud and storm-cloud deck above the surface, in blocks.
  final double cloudAltitude;

  /// Seed for deterministic cloud placement across all six faces.
  final int seed;

  /// Root node to add to the scene.
  final Node node = Node(name: 'PlanetWeatherShell');

  late final List<Node> _fairNodes;
  late final List<_StencilOnceCloudGeometry> _fairGeometries;
  late final List<Node> _stormNodes;
  late final List<_StencilOnceCloudGeometry> _stormGeometries;
  late final List<UnlitMaterial> _materials;
  late final List<UnlitMaterial> _stormMaterials;

  static final List<Vector3> _faceNormals = [
    Vector3(1.0, 0.0, 0.0),
    Vector3(-1.0, 0.0, 0.0),
    Vector3(0.0, 1.0, 0.0),
    Vector3(0.0, -1.0, 0.0),
    Vector3(0.0, 0.0, 1.0),
    Vector3(0.0, 0.0, -1.0),
  ];

  final Vector3 _lastCenter = Vector3(double.nan, double.nan, double.nan);
  final Vector3 _lastFairSortLocalCam = Vector3(double.nan, double.nan, double.nan);
  final Vector3 _lastStormSortLocalCam = Vector3(double.nan, double.nan, double.nan);
  final List<int> _faceOrder = <int>[0, 1, 2, 3, 4, 5];
  final List<int> _lastFaceRank = List<int>.filled(6, -1);
  double _lastRadius = -1.0;

  /// Returns face indices (`0..5`, corresponding to `+X, -X, +Y, -Y, +Z, -Z`)
  /// sorted nearest-to-farthest relative to [localCameraPos] (camera offset
  /// from planet center in unit-cube space).
  static List<int> faceOrderFrontToBack(Vector3 localCameraPos) {
    final order = <int>[0, 1, 2, 3, 4, 5];
    _sortFaceOrderInto(order, localCameraPos);
    return order;
  }

  static void _sortFaceOrderInto(List<int> order, Vector3 localCameraPos) {
    final cx = localCameraPos.x;
    final cy = localCameraPos.y;
    final cz = localCameraPos.z;
    double score(int f) {
      final n = _faceNormals[f];
      return n.x * cx + n.y * cy + n.z * cz;
    }

    for (var i = 1; i < 6; i++) {
      final key = order[i];
      final keyScore = score(key);
      var j = i - 1;
      while (j >= 0 && score(order[j]) < keyScore) {
        order[j + 1] = order[j];
        j--;
      }
      order[j + 1] = key;
    }
  }

  /// The half-extent of a weather boundary cube [altitude] blocks above a planet
  /// with half-size [surfaceHalf].
  static double radiusFor(double surfaceHalf, {double altitude = defaultAltitude}) => surfaceHalf + altitude;

  /// Whether world position [pos] lies inside (below) a cubic weather layer
  /// [altitude] blocks outside a planet centred at [center] with half-size
  /// [surfaceHalf].
  static bool contains(
    Vector3 pos, {
    required Vector3 center,
    required double surfaceHalf,
    double altitude = defaultAltitude,
  }) {
    final r = radiusFor(surfaceHalf, altitude: altitude);
    return (pos.x - center.x).abs() <= r &&
        (pos.y - center.y).abs() <= r &&
        (pos.z - center.z).abs() <= r;
  }

  /// The half-extent of this weather boundary cube from the planet's centre.
  double shellRadius(double surfaceHalf) => radiusFor(surfaceHalf, altitude: altitude);

  /// The half-extent of the visible 6-face cloud deck from the planet's centre.
  double cloudDeckRadius(double surfaceHalf) => surfaceHalf + cloudAltitude;

  /// Whether world position [pos] lies inside (below) this cubic weather layer.
  /// Above the weather shell (in outer space), rain and snow stop falling.
  bool isInside(Vector3 pos, {required Vector3 center, required double surfaceHalf}) =>
      contains(pos, center: center, surfaceHalf: surfaceHalf, altitude: altitude);

  /// Generates fair-weather blocky cloud slabs grouped per face
  /// (`+X, -X, +Y, -Y, +Z, -Z`) in unit-cube space (`[-1, 1]³`).
  static List<List<Aabb3>> cloudBoxesByFace({int seed = 2024, int cloudsPerFace = 18}) {
    final rng = math.Random(seed ^ 0xC100D5);
    final perFace = List<List<Aabb3>>.generate(6, (_) => <Aabb3>[]);
    const halfThick = 0.018;

    var faceIdx = 0;
    for (var axis = 0; axis < 3; axis++) {
      final uAxis = (axis + 1) % 3;
      final vAxis = (axis + 2) % 3;
      for (final sign in const [1.0, -1.0]) {
        final boxes = perFace[faceIdx++];
        for (var i = 0; i < cloudsPerFace; i++) {
          final cu = (rng.nextDouble() * 2.0 - 1.0) * 0.78;
          final cv = (rng.nextDouble() * 2.0 - 1.0) * 0.78;
          final hu = 0.07 + rng.nextDouble() * 0.11;
          final hv = 0.06 + rng.nextDouble() * 0.10;
          final layerOffset = (i % 3 - 1) * 0.020;

          final c = Vector3.zero();
          final h = Vector3.zero();
          c[axis] = sign * (1.0 + layerOffset);
          c[uAxis] = cu;
          c[vAxis] = cv;
          h[axis] = halfThick;
          h[uAxis] = hu;
          h[vAxis] = hv;
          boxes.add(Aabb3.centerAndHalfExtents(c, h));

          if (i.isEven) {
            final c2 = c.clone();
            final h2 = Vector3.zero();
            c2[axis] = sign * (1.0 + layerOffset + 0.018);
            c2[uAxis] = cu + (rng.nextDouble() - 0.5) * hu * 0.7;
            c2[vAxis] = cv + (rng.nextDouble() - 0.5) * hv * 0.7;
            h2[axis] = halfThick * 0.75;
            h2[uAxis] = hu * 0.62;
            h2[vAxis] = hv * 0.62;
            boxes.add(Aabb3.centerAndHalfExtents(c2, h2));
          }
        }
      }
    }
    return perFace;
  }

  /// Generates fair-weather blocky cloud slabs across all six faces (`±X, ±Y, ±Z`).
  static List<Aabb3> cloudBoxes({int seed = 2024, int cloudsPerFace = 18}) =>
      [for (final f in cloudBoxesByFace(seed: seed, cloudsPerFace: cloudsPerFace)) ...f];

  /// Generates dense overlapping storm-cloud banks grouped per face
  /// (`+X, -X, +Y, -Y, +Z, -Z`) in unit-cube space (`[-1, 1]³`).
  static List<List<Aabb3>> stormBoxesByFace({int seed = 2024}) {
    final rng = math.Random(seed ^ 0x5708AA);
    final perFace = List<List<Aabb3>>.generate(6, (_) => <Aabb3>[]);
    const grid = 4;
    const cell = 1.88 / grid;
    const halfThick = 0.026;

    var faceIdx = 0;
    for (var axis = 0; axis < 3; axis++) {
      final uAxis = (axis + 1) % 3;
      final vAxis = (axis + 2) % 3;
      for (final sign in const [1.0, -1.0]) {
        final boxes = perFace[faceIdx++];
        for (var iu = 0; iu < grid; iu++) {
          for (var iv = 0; iv < grid; iv++) {
            final cu = -0.94 + (iu + 0.5) * cell + (rng.nextDouble() - 0.5) * 0.06;
            final cv = -0.94 + (iv + 0.5) * cell + (rng.nextDouble() - 0.5) * 0.06;
            final hu = cell * (0.54 + rng.nextDouble() * 0.10);
            final hv = cell * (0.54 + rng.nextDouble() * 0.10);
            final layerOffset = 0.032 + ((iu * 3 + iv) % 4) * 0.016;

            final c = Vector3.zero();
            final h = Vector3.zero();
            c[axis] = sign * (1.0 + layerOffset);
            c[uAxis] = cu;
            c[vAxis] = cv;
            h[axis] = halfThick;
            h[uAxis] = hu;
            h[vAxis] = hv;
            boxes.add(Aabb3.centerAndHalfExtents(c, h));
          }
        }
      }
    }
    return perFace;
  }

  /// Generates dense overlapping storm-cloud banks across all six faces.
  static List<Aabb3> stormBoxes({int seed = 2024}) =>
      [for (final f in stormBoxesByFace(seed: seed)) ...f];

  /// Updates the weather cube's position, scale, gentle drift, fair-weather
  /// clouds, and storm-cloud deck coverage for the current frame.
  ///
  /// When [sunDirection] is provided, each face's clouds shade dynamically by
  /// solar angle so day-side clouds shine white while night-side clouds darken
  /// into midnight blue (still flashing bright on lightning).
  void update(
    double dt, {
    required Vector3 center,
    required double surfaceHalf,
    required double skyLight,
    required double overcast,
    required double flash,
    required bool visible,
    Vector3? sunDirection,
    Vector3? cameraPosition,
  }) {
    node.visible = visible;
    if (!visible) return;
    final r = cloudDeckRadius(surfaceHalf);
    // Keep the cloud cube axis-aligned (locked squarely to all 6 faces of the
    // cubic planet). Rotating a cube around Y cuts its equatorial faces inward
    // by cos(45°) and slices diagonally right through surface mountains.
    if ((_lastCenter - center).length2 > 1e-6 || (r - _lastRadius).abs() > 1e-4) {
      _lastCenter.setFrom(center);
      _lastRadius = r;
      node
        ..position = center
        ..scale = Vector3.all(r)
        ..rotation = Quaternion.identity();
    }

    final ov = overcast.clamp(0.0, 1.0);
    final fl = flash.clamp(0.0, 1.0);
    final sDir = sunDirection != null && sunDirection.length2 > 1e-6
        ? sunDirection.normalized()
        : null;
    final stormT = ((ov - 0.05) / 0.60).clamp(0.0, 1.0);
    final stormAlpha = stormT * stormT * (3.0 - 2.0 * stormT) * 0.90;
    final showStorm = stormAlpha > 0.01;

    // Sort faces and per-face cloud boxes front-to-back relative to the camera
    // so the stencil-once pass always keeps the nearest cloud at every pixel
    // (avoiding double occlusion and preventing farther fogged clouds from
    // punching holes in nearer bright clouds).
    if (cameraPosition != null && r > 1e-4) {
      final invR = 1.0 / r;
      final localCam = Vector3(
        (cameraPosition.x - center.x) * invR,
        (cameraPosition.y - center.y) * invR,
        (cameraPosition.z - center.z) * invR,
      );
      _sortFaceOrderInto(_faceOrder, localCam);
      for (var rank = 0; rank < 6; rank++) {
        final f = _faceOrder[rank];
        if (_lastFaceRank[f] != rank) {
          _lastFaceRank[f] = rank;
          _fairNodes[f].renderOrder = (-16 + rank).toDouble();
          _stormNodes[f].renderOrder = (-10 + rank).toDouble();
        }
      }
      final sortThreshold = 4.0 * invR;
      final sortThreshold2 = sortThreshold * sortThreshold;
      final fairMoved =
          _lastFairSortLocalCam.x.isNaN || (_lastFairSortLocalCam - localCam).length2 > sortThreshold2;
      if (fairMoved) {
        _lastFairSortLocalCam.setFrom(localCam);
        for (var f = 0; f < 6; f++) {
          _fairGeometries[f].sortFrontToBack(localCam);
        }
      }
      if (showStorm) {
        final stormMoved =
            _lastStormSortLocalCam.x.isNaN || (_lastStormSortLocalCam - localCam).length2 > sortThreshold2;
        if (stormMoved) {
          _lastStormSortLocalCam.setFrom(localCam);
          for (var f = 0; f < 6; f++) {
            _stormGeometries[f].sortFrontToBack(localCam);
          }
        }
      }
    }

    for (var f = 0; f < 6; f++) {
      final double faceDay;
      double dusk = 0.0;
      if (sDir != null) {
        final n0 = _faceNormals[f];
        final ndl = n0.x * sDir.x + n0.y * sDir.y + n0.z * sDir.z;
        faceDay = (0.18 + 0.82 * ((ndl + 0.25) / 1.25).clamp(0.0, 1.0));
        dusk = (1.0 - ndl.abs() * 3.5).clamp(0.0, 1.0);
      } else {
        faceDay = skyLight.clamp(0.22, 1.0);
      }

      // Mild HDR lift (1.35×) keeps sunlit clouds crisp white under ACES tone
      // mapping without paying for a display-referred depth-store pass.
      const hdrLift = 1.35;
      final stormDim = 1.0 - ov * 0.50;
      final lit = (faceDay * stormDim + fl * 0.85).clamp(0.0, 1.2) * hdrLift;
      final cool = (1.0 - faceDay) * 0.16 + ov * 0.08;
      _materials[f].baseColorFactor = Vector4(
        (lit * (1.0 - cool + dusk * 0.14)).clamp(0.0, 2.0),
        (lit * (1.0 - cool * 0.5 - dusk * 0.02)).clamp(0.0, 2.0),
        (lit * (1.0 + cool * 0.35 - dusk * 0.16)).clamp(0.0, 2.0),
        (0.84 + ov * 0.14).clamp(0.0, 1.0),
      );

      _stormNodes[f].visible = showStorm;
      if (showStorm) {
        final sBase = faceDay * (0.56 - ov * 0.20);
        final sLit = (sBase + fl * 0.90).clamp(0.0, 1.2) * hdrLift;
        _stormMaterials[f].baseColorFactor = Vector4(
          (sLit * (0.88 + dusk * 0.12)).clamp(0.0, 2.0),
          (sLit * 0.92).clamp(0.0, 2.0),
          (sLit * (1.02 - dusk * 0.14)).clamp(0.0, 2.0),
          stormAlpha,
        );
      }
    }
  }
}
