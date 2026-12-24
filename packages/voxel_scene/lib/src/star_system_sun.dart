import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';

import 'box_mesh.dart';

/// A massive glowing cubic Sun sitting at the center of the star system on the
/// canonical stellar (ecliptic) plane (`y = center.y`, normal [stellarUp]).
///
/// Renders an opaque 3D shaded photosphere cube wrapped by a translucent warm
/// solar corona cube so its cubic silhouette reads crisply from Earth, orbit,
/// deep space, and the Moon.
class StarSystemSun {
  /// Builds a cubic Sun at [center] (on the stellar plane) with half-width
  /// [halfExtent] blocks.
  StarSystemSun({
    required this.center,
    this.halfExtent = 190.0,
  }) {
    // Display-referred unlit photosphere so the Sun radiates bright solar
    // golden-white without ACES tone-mapping dulling it into tan.
    final coreMat = UnlitMaterial()
      ..vertexColorWeight = 1.0
      ..displayReferred = true;
    final coreGeom = _shadedCubeGeometry(halfExtent);
    final coreNode = Node(name: 'SunPhotosphere', mesh: Mesh(coreGeom, coreMat))
      ..shadowCastingMode = ShadowCastingMode.off;

    node
      ..position = center.clone()
      ..add(coreNode);

    // Smooth 7-layer concentric glowing solar halo doubling the Sun's visible
    // radius (1.0x -> 2.0x halfExtent). High-luminance golden-white colors ensure
    // the halo shines cleanly over both deep space and bright daytime blue sky.
    const haloLayers = <(double, double, double, double, double)>[
      // (scale, r, g, b, alpha)
      (1.08, 1.00, 0.98, 0.82, 0.38),
      (1.18, 1.00, 0.96, 0.72, 0.28),
      (1.31, 1.00, 0.94, 0.62, 0.21),
      (1.46, 1.00, 0.91, 0.54, 0.15),
      (1.63, 1.00, 0.88, 0.46, 0.105),
      (1.81, 1.00, 0.85, 0.40, 0.068),
      (2.00, 1.00, 0.82, 0.35, 0.038),
    ];
    for (var i = 0; i < haloLayers.length; i++) {
      final (scale, r, g, b, a) = haloLayers[i];
      final mat = UnlitMaterial()
        ..baseColorFactor = Vector4(r, g, b, a)
        ..alphaMode = AlphaMode.blend
        ..displayReferred = true;
      final geom = BoxMesh.geometry([
        Aabb3.centerAndHalfExtents(Vector3.zero(), Vector3.all(halfExtent * scale)),
      ]);
      final haloNode = Node(name: 'SunHalo$i', mesh: Mesh(geom, mat))
        ..shadowCastingMode = ShadowCastingMode.off
        ..renderOrder = (1 + i).toDouble();
      node.add(haloNode);
    }
  }

  /// Canonical up normal of the star system's ecliptic / stellar plane.
  /// Exiting any celestial gravity well smoothly aligns the player and
  /// spacecraft to this plane.
  static final Vector3 stellarUp = Vector3(0.0, 1.0, 0.0);

  /// World-space center of the star system's Sun (lies on the stellar plane).
  final Vector3 center;

  /// Half-width of the Sun's glowing photosphere cube in blocks.
  final double halfExtent;

  /// Root scene node positioned at [center].
  final Node node = Node(name: 'StarSystemSun');

  /// Updates visibility and optionally moves the Sun to [position] (relative
  /// to the active planet's floating origin as bodies orbit on the stellar plane).
  void update({required bool visible, Vector3? position}) {
    node.visible = visible;
    if (position != null) {
      center.setFrom(position);
      node.position = center;
    }
  }

  /// Builds a CW-wound (under MirroredCamera) 6-face photosphere cube directly
  /// from [BoxMesh.arrays] so all 6 faces always wind outward, tinted with warm
  /// golden-white per-face shading so the 3D cubic silhouette reads crisply.
  static MeshGeometry _shadedCubeGeometry(double h) {
    final a = BoxMesh.arrays([
      Aabb3.centerAndHalfExtents(Vector3.zero(), Vector3.all(h)),
    ]);
    // BoxMesh face order: axis 0 (-X, +X), axis 1 (-Y, +Y), axis 2 (-Z, +Z).
    const faceColors = <List<double>>[
      [1.00, 0.92, 0.66, 1.0], // -X
      [1.00, 0.95, 0.74, 1.0], // +X
      [0.98, 0.84, 0.50, 1.0], // -Y
      [1.00, 0.99, 0.88, 1.0], // +Y (brightest solar crown)
      [1.00, 0.89, 0.60, 1.0], // -Z
      [1.00, 0.91, 0.64, 1.0], // +Z
    ];
    final col = Float32List(6 * 4 * 4);
    for (var f = 0; f < 6; f++) {
      final c = faceColors[f];
      for (var i = 0; i < 4; i++) {
        final off = (f * 4 + i) * 4;
        col[off] = c[0];
        col[off + 1] = c[1];
        col[off + 2] = c[2];
        col[off + 3] = c[3];
      }
    }
    return MeshGeometry.fromArrays(
      positions: a.positions,
      normals: a.normals,
      colors: col,
      indices: a.indices,
      retainCpuData: false,
    );
  }
}
