import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';
import 'package:voxel_engine/core.dart';

import 'game_world.dart';

/// A zero-allocation pool of real-time [PointLight]s placed on the nearest
/// emitting blocks (torches, lava, glowstone, lamps, portals, ship/gravity
/// cores) around the player so static emitters also cast live PBR specular
/// highlights and warm subtle flicker onto entities, ships, and metallic blocks.
class NearbyBlockLights {
  /// Creates a pool of [capacity] real-time point lights.
  NearbyBlockLights({this.capacity = 4}) {
    for (var i = 0; i < capacity; i++) {
      final light = PointLight(intensity: 0.0, range: 9.0);
      final n = Node(name: 'NearbyLight$i')
        ..visible = false
        ..addComponent(PointLightComponent(light));
      node.add(n);
      _slots.add(_LightSlot(n, light));
    }
  }

  /// Root node to add to the scene.
  final Node node = Node(name: 'NearbyBlockLights');

  /// Maximum simultaneous real-time point lights for placed emitters.
  final int capacity;

  /// Master toggle driven by `GameSettings.dynamicLights`.
  bool enabled = true;

  final List<_LightSlot> _slots = [];
  double _scanCooldown = 0.0;
  double _phase = 0.0;
  int _activeCount = 0;

  /// Scans nearby emitting blocks periodically and animates subtle flicker.
  void update(double dt, GameWorld world, Vector3 playerPos) {
    if (!enabled) {
      if (_activeCount > 0) {
        for (final s in _slots) {
          s.node.visible = false;
        }
        _activeCount = 0;
      }
      return;
    }

    _phase += dt;
    _scanCooldown -= dt;
    if (_scanCooldown <= 0.0) {
      _scanCooldown = 0.35;
      _rescan(world, playerPos);
    }

    for (var i = 0; i < _activeCount; i++) {
      final s = _slots[i];
      if (!s.flickers) continue;
      final w =
          math.sin(_phase * 6.7 + s.seed) * 0.06 +
          math.sin(_phase * 15.3 + s.seed * 2.1) * 0.04;
      s.light.intensity = s.baseIntensity * (1.0 + w);
    }
  }

  void _rescan(GameWorld world, Vector3 playerPos) {
    final cx = playerPos.x.floor();
    final cy = playerPos.y.floor();
    final cz = playerPos.z.floor();
    final table = world.blocks.table;
    final emission = table.emission;
    final palette = table.palette;
    const radius = 9;
    const yRadius = 6;

    // Collect nearest strong emitters (skipping emitters too close to each other
    // so a lava pool doesn't consume all 4 slots on adjacent cells).
    final found = <({int d2, double x, double y, double z, int id, int e})>[];
    for (var dy = -yRadius; dy <= yRadius; dy++) {
      final y = cy + dy;
      for (var dz = -radius; dz <= radius; dz++) {
        final z = cz + dz;
        for (var dx = -radius; dx <= radius; dx++) {
          final x = cx + dx;
          final id = world.getBlockXYZ(x, y, z);
          if (id == 0 || id >= emission.length) continue;
          final e = emission[id];
          if (e < 10) continue;
          final d2 = dx * dx + dy * dy + dz * dz;
          found.add((d2: d2, x: x + 0.5, y: y + 0.55, z: z + 0.5, id: id, e: e));
        }
      }
    }
    found.sort((a, b) => a.d2.compareTo(b.d2));

    var count = 0;
    for (final c in found) {
      if (count >= capacity) break;
      // Enforce >= 3.5m spacing between pooled real-time lights so lights spread out.
      var tooClose = false;
      for (var j = 0; j < count; j++) {
        final p = _slots[j].node.position;
        final dx = p.x - c.x, dy = p.y - c.y, dz = p.z - c.z;
        if (dx * dx + dy * dy + dz * dz < 12.25) {
          tooClose = true;
          break;
        }
      }
      if (tooClose) continue;

      final s = _slots[count++];
      final off = c.id * 4;
      final r = off + 2 < palette.length ? palette[off] : 1.0;
      final g = off + 2 < palette.length ? palette[off + 1] : 0.82;
      final b = off + 2 < palette.length ? palette[off + 2] : 0.5;
      final peak = math.max(r, math.max(g, b));
      final nr = peak > 1e-4 ? r / peak : 1.0;
      final ng = peak > 1e-4 ? g / peak : 0.82;
      final nb = peak > 1e-4 ? b / peak : 0.5;
      final baseInt = (c.e / 15.0) * 9.5;
      final range = c.e * 0.68;

      s.node
        ..position = Vector3(c.x, c.y, c.z)
        ..visible = true;
      s.baseIntensity = baseInt;
      // Warm orange/gold emitters (torches, lava, engine cores) flicker gently;
      // cool sci-fi/portal emitters stay steady.
      s.flickers = nr > nb * 1.15;
      s.seed = (c.x * 13.0 + c.y * 7.0 + c.z * 23.0) % 6.28318;
      s.light
        ..color = Vector3(nr, ng, nb)
        ..intensity = baseInt
        ..range = range;
    }

    for (var i = count; i < _slots.length; i++) {
      _slots[i].node.visible = false;
    }
    _activeCount = count;
  }
}

class _LightSlot {
  _LightSlot(this.node, this.light);

  final Node node;
  final PointLight light;
  double baseIntensity = 0.0;
  double seed = 0.0;
  bool flickers = false;
}
