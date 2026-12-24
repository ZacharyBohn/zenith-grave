import 'dart:collection';
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';
import 'package:voxel_engine/core.dart';
import 'package:voxel_engine/worldgen.dart';

/// Manages chunk-level `LOD 1` (2× downsampled, ring `R+1..R+2`) and `LOD 2`
/// (4× downsampled, ring `R+3..R+4`) proxy meshes around the active full-res
/// `LOD 0` streaming window.
///
/// Builds at most [maxBuildsPerFrame] coarse chunks per frame so frame times
/// stay locked, hides any proxy the moment its full-res `LOD 0` chunk exists,
/// and dissolves proxies smoothly with `lodFade`.
class ChunkLodLayer {
  ChunkLodLayer({this.lod1Rings = 2, this.lod2Rings = 2, this.maxBuildsPerFrame = 8});

  /// Rings beyond `loadRadius` built at 2× downscale (`LOD 1`).
  final int lod1Rings;

  /// Rings beyond `LOD 1` built at 4× downscale (`LOD 2`).
  final int lod2Rings;

  /// Upper bound on coarse proxy builds per frame.
  final int maxBuildsPerFrame;

  /// Root node to add to the scene.
  final Node node = Node(name: 'ChunkLodLayer');

  final Map<ChunkPos, _LodEntry> _entries = {};
  final Queue<(ChunkPos, int)> _queue = Queue();
  final Set<ChunkPos> _queued = {};
  ChunkPos? _lastCenter;
  int _lastRadius = -1;

  /// Number of live proxy chunk meshes currently held.
  int get proxyCount => _entries.length;

  /// Clears all cached proxy meshes (call on dimension switch or live regenerate).
  void clear() {
    for (final e in _entries.values) {
      node.remove(e.node);
    }
    _entries.clear();
    _queue.clear();
    _queued.clear();
    _lastCenter = null;
    _lastRadius = -1;
  }

  /// Updates the `LOD 1` & `LOD 2` shell around [center] for full-res radius
  /// [loadRadius], skipping any chunk for which [hasFullRes] returns true.
  void update(
    double dt, {
    required ChunkPos center,
    required int loadRadius,
    required SpecGenerator generator,
    required VoxelBlockTable table,
    required bool Function(ChunkPos) hasFullRes,
    required double skyLight,
    required bool enabled,
  }) {
    node.visible = enabled;
    if (!enabled) return;

    final maxR = loadRadius + lod1Rings + lod2Rings;
    final lod1Max = loadRadius + lod1Rings;

    if (center != _lastCenter || loadRadius != _lastRadius) {
      _lastCenter = center;
      _lastRadius = loadRadius;
      _refreshRings(center, loadRadius, lod1Max, maxR, generator, hasFullRes);
    }

    // Hide/evict proxies that now have a full-res LOD 0 chunk, and fade in new ones.
    final lit = skyLight.clamp(0.25, 1.0);
    final toRemove = <ChunkPos>[];
    for (final entry in _entries.entries) {
      final pos = entry.key;
      final e = entry.value;
      final wantHidden = hasFullRes(pos);
      if (wantHidden) {
        e.fade = (e.fade - dt / 0.18).clamp(0.0, 1.0);
        if (e.fade <= 0.001) {
          toRemove.add(pos);
          continue;
        }
      } else if (e.fade < 1.0) {
        e.fade = (e.fade + dt / 0.18).clamp(0.0, 1.0);
      }
      e.material
        ..lodFade = e.fade
        ..baseColorFactor = Vector4(lit, lit, lit, 1.0);
    }
    for (final pos in toRemove) {
      final removed = _entries.remove(pos);
      if (removed != null) node.remove(removed.node);
    }

    // Build up to maxBuildsPerFrame queued proxy chunks (nearest first).
    var built = 0;
    while (built < maxBuildsPerFrame && _queue.isNotEmpty) {
      final (pos, step) = _queue.removeFirst();
      _queued.remove(pos);
      if (_entries.containsKey(pos) || hasFullRes(pos)) continue;

      final surface = LodProxyBuilder.buildChunkProxy(
        generator: generator,
        table: table,
        chunkX: pos.x,
        cubeY: pos.y,
        chunkZ: pos.z,
        step: step,
      );
      built++;
      if (surface.isEmpty) continue;

      final mat = UnlitMaterial()
        ..vertexColorWeight = 1.0
        ..lodFade = 0.0
        ..baseColorFactor = Vector4(lit, lit, lit, 1.0);
      // Flip triangle winding (swap i1 <-> i2) so chunk proxy faces point
      // outward under MirroredCamera instead of being back-face culled.
      final flipped = surface.vertexCount <= 0x10000
          ? Uint16List(surface.indices.length)
          : Uint32List(surface.indices.length);
      for (var i = 0; i + 2 < surface.indices.length; i += 3) {
        flipped[i] = surface.indices[i];
        flipped[i + 1] = surface.indices[i + 2];
        flipped[i + 2] = surface.indices[i + 1];
      }
      final linearColors = Float32List(surface.colors.length);
      for (var i = 0; i + 3 < surface.colors.length; i += 4) {
        final r = surface.colors[i];
        final g = surface.colors[i + 1];
        final b = surface.colors[i + 2];
        linearColors[i] = r * r;
        linearColors[i + 1] = g * g;
        linearColors[i + 2] = b * b;
        linearColors[i + 3] = surface.colors[i + 3];
      }
      final geom = MeshGeometry.fromArrays(
        positions: surface.positions,
        normals: surface.normals,
        colors: linearColors,
        indices: flipped,
        retainCpuData: false,
      );
      final n = Node(name: 'Lod${step}_${pos.x}_${pos.y}_${pos.z}', mesh: Mesh(geom, mat))
        ..shadowCastingMode = ShadowCastingMode.off
        ..position = Vector3(
          (pos.x * ChunkSize.sizeX).toDouble(),
          (pos.y * ChunkSize.sizeY).toDouble(),
          (pos.z * ChunkSize.sizeZ).toDouble(),
        );
      node.add(n);
      _entries[pos] = _LodEntry(n, mat, step);
    }
  }

  void _refreshRings(
    ChunkPos center,
    int loadRadius,
    int lod1Max,
    int maxR,
    SpecGenerator generator,
    bool Function(ChunkPos) hasFullRes,
  ) {
    // Evict proxies past maxR + 1 (1-chunk hysteresis band).
    final unloadR = maxR + 1;
    final stale = <ChunkPos>[];
    for (final pos in _entries.keys) {
      if ((pos.x - center.x).abs() > unloadR ||
          (pos.y - center.y).abs() > unloadR ||
          (pos.z - center.z).abs() > unloadR) {
        stale.add(pos);
      }
    }
    for (final pos in stale) {
      final e = _entries.remove(pos);
      if (e != null) node.remove(e.node);
    }

    // Queue outer shell rings (R+1 .. maxR) sorted nearest-first, pruning any
    // cube completely outside a planet's bounding shell so we never scan empty space.
    final planet = generator.spec.planet;
    final pBound = planet == null ? null : (planet.halfBlocks + planet.maxPeakBlocks) ~/ ChunkSize.sizeX + 2;
    final pCx = planet == null ? 0 : planet.cx ~/ ChunkSize.sizeX;
    final pCy = planet == null ? 0 : planet.cy ~/ ChunkSize.sizeY;
    final pCz = planet == null ? 0 : planet.cz ~/ ChunkSize.sizeZ;

    _queue.clear();
    _queued.clear();
    final candidates = <(ChunkPos, int, int)>[];
    for (var dy = -maxR; dy <= maxR; dy++) {
      final py = center.y + dy;
      if (pBound != null && (py - pCy).abs() > pBound) continue;
      for (var dz = -maxR; dz <= maxR; dz++) {
        final pz = center.z + dz;
        if (pBound != null && (pz - pCz).abs() > pBound) continue;
        for (var dx = -maxR; dx <= maxR; dx++) {
          final px = center.x + dx;
          if (pBound != null && (px - pCx).abs() > pBound) continue;
          final cheb = dx.abs() > dy.abs()
              ? (dx.abs() > dz.abs() ? dx.abs() : dz.abs())
              : (dy.abs() > dz.abs() ? dy.abs() : dz.abs());
          if (cheb <= loadRadius || cheb > maxR) continue;
          final pos = (x: px, y: py, z: pz);
          if (_entries.containsKey(pos) || hasFullRes(pos)) continue;
          final step = cheb <= lod1Max ? 2 : 4;
          candidates.add((pos, step, dx * dx + dy * dy + dz * dz));
        }
      }
    }
    candidates.sort((a, b) => a.$3.compareTo(b.$3));
    for (final c in candidates) {
      _queue.add((c.$1, c.$2));
      _queued.add(c.$1);
    }
  }
}

class _LodEntry {
  _LodEntry(this.node, this.material, this.step);

  final Node node;
  final UnlitMaterial material;
  final int step;
  double fade = 0.0;
}
