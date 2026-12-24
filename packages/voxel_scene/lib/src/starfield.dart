import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';

import 'box_mesh.dart';

/// A procedural dome of crisp stars surrounding the camera at far distance,
/// fading in smoothly at night and in outer space and dimming under overcast.
class Starfield {
  /// Builds [count] stars scattered uniformly over a sphere of [radius] metres.
  Starfield({int count = 420, double radius = 2600.0, int seed = 1337}) {
    final rng = math.Random(seed);
    final boxes = <Aabb3>[];
    final colors = <List<double>>[];
    for (var i = 0; i < count; i++) {
      // Uniform point on unit sphere via Marsaglia / cylindrical projection.
      final u = rng.nextDouble() * 2.0 - 1.0;
      final theta = rng.nextDouble() * math.pi * 2.0;
      final rHoriz = math.sqrt(math.max(0.0, 1.0 - u * u));
      final dx = rHoriz * math.cos(theta);
      final dy = u;
      final dz = rHoriz * math.sin(theta);

      // Vary apparent star size & spectral tint (blue-white, pure white, warm gold).
      final mag = rng.nextDouble();
      final halfSize = radius * (0.0018 + mag * mag * 0.0038);
      final cx = dx * radius;
      final cy = dy * radius;
      final cz = dz * radius;
      boxes.add(Aabb3.centerAndHalfExtents(Vector3(cx, cy, cz), Vector3.all(halfSize)));

      final temp = rng.nextDouble();
      final double sr, sg, sb;
      if (temp < 0.28) {
        sr = 0.78;
        sg = 0.88;
        sb = 1.00;
      } else if (temp < 0.78) {
        sr = 0.98;
        sg = 0.98;
        sb = 1.00;
      } else {
        sr = 1.00;
        sg = 0.86;
        sb = 0.68;
      }
      final lum = 0.55 + 0.45 * mag;
      colors.add([sr * lum, sg * lum, sb * lum, 1.0]);
    }

    final arr = BoxMesh.arrays(boxes);
    final col = Float32List((arr.positions.length ~/ 3) * 4);
    for (var b = 0; b < colors.length; b++) {
      final c = colors[b];
      // Each box has 24 vertices (6 faces × 4 corners).
      for (var v = 0; v < 24; v++) {
        final off = (b * 24 + v) * 4;
        col[off] = c[0];
        col[off + 1] = c[1];
        col[off + 2] = c[2];
        col[off + 3] = c[3];
      }
    }

    _material = UnlitMaterial()
      ..vertexColorWeight = 1.0
      ..alphaMode = AlphaMode.blend
      ..displayReferred = true
      ..baseColorFactor = Vector4(1.0, 1.0, 1.0, 0.0);

    final geom = MeshGeometry.fromArrays(
      positions: arr.positions,
      normals: arr.normals,
      colors: col,
      indices: arr.indices,
      retainCpuData: false,
    );
    final meshNode = Node(name: 'StarfieldDome', mesh: Mesh(geom, _material))
      ..shadowCastingMode = ShadowCastingMode.off
      ..renderOrder = -100;
    node.add(meshNode);
  }

  /// Root scene node kept centered on the camera every frame.
  final Node node = Node(name: 'Starfield');
  late final UnlitMaterial _material;

  /// Updates starfield position to [camera] and opacity from [skyLight],
  /// [spaceBlend], [overcast], and [visible].
  void update({
    required Vector3 camera,
    required double skyLight,
    required double spaceBlend,
    required double overcast,
    required bool visible,
  }) {
    if (!visible) {
      node.visible = false;
      return;
    }
    // Fade stars in as night falls (skyLight 0.62 -> 0.35) or in outer space.
    final nightVis = ((0.62 - skyLight) / 0.27).clamp(0.0, 1.0) * (1.0 - overcast * 0.85);
    final alpha = math.max(nightVis * 0.92, spaceBlend.clamp(0.0, 1.0));
    node.visible = alpha > 0.01;
    if (!node.visible) return;
    node.position = camera;
    _material.baseColorFactor = Vector4(1.0, 1.0, 1.0, alpha);
  }
}
