import 'dart:collection';

import 'package:voxel_engine/content.dart';
import 'package:voxel_engine/core.dart';

/// Computes exact 3D airtight interior pressurization for block-built custom
/// spaceships using an exterior vacuum flood-fill.
///
/// Any non-airtight cell inside the ship's bounding box that cannot be reached
/// from outside vacuum (through air, open space doors, or broken hull blocks)
/// is sealed and pressurized (`101 kPa`). Breaking any hull block or opening a
/// space door immediately exposes the interior to exterior vacuum, dropping
/// pressure to `0 kPa` (instant depressurization).
abstract final class ShipAtmosphere {
  static const List<IVec3> _dirs = [
    IVec3(1, 0, 0),
    IVec3(-1, 0, 0),
    IVec3(0, 1, 0),
    IVec3(0, -1, 0),
    IVec3(0, 0, 1),
    IVec3(0, 0, -1),
  ];

  /// Whether block [id] forms an airtight pressure seal.
  ///
  /// Steel blocks, glass, closed space doors, ship cores, engine cores,
  /// thrusters, and full opaque solid cubes are airtight. Air, open space
  /// doors, scaffolds, and non-cube interior fixtures (e.g. driver seat) let
  /// air pass through freely.
  static bool isAirtight(BlockRegistry blocks, int id) {
    if (id <= 0 || id >= blocks.count) return false;
    final b = blocks[id];
    if (b.tags.contains('scaffold')) return false;
    if (b.tags.contains('airtight')) return true;
    // Closed space doors are tagged airtight; open space doors are not.
    if (b.tags.contains('spaceDoor')) return false;
    return b.shape == BlockShape.cube && b.solid && b.opaque;
  }

  /// Returns the set of ship-local interior cells that are completely sealed
  /// from exterior vacuum. Returns an empty set if there is any breach (broken
  /// hull block, missing corner wall, or open space door).
  static Set<IVec3> computePressurizedCells(Map<IVec3, int> shipBlocks, BlockRegistry blocks) {
    if (shipBlocks.isEmpty) return const {};

    var minX = 1 << 30, minY = 1 << 30, minZ = 1 << 30;
    var maxX = -(1 << 30), maxY = -(1 << 30), maxZ = -(1 << 30);
    for (final c in shipBlocks.keys) {
      if (c.x < minX) minX = c.x;
      if (c.y < minY) minY = c.y;
      if (c.z < minZ) minZ = c.z;
      if (c.x > maxX) maxX = c.x;
      if (c.y > maxY) maxY = c.y;
      if (c.z > maxZ) maxZ = c.z;
    }

    // Pad by 1 vacuum cell on all 6 sides so the exterior BFS wraps all around
    // the hull cleanly. Cap grid size defensively for pathological giant builds.
    final bx0 = minX - 1, by0 = minY - 1, bz0 = minZ - 1;
    final bx1 = maxX + 1, by1 = maxY + 1, bz1 = maxZ + 1;
    final sx = bx1 - bx0 + 1;
    final sy = by1 - by0 + 1;
    final sz = bz1 - bz0 + 1;
    final total = sx * sy * sz;
    if (total > 262144) return const {};

    int idx(int x, int y, int z) => ((y - by0) * sz + (z - bz0)) * sx + (x - bx0);

    // Mark airtight hull cells as solid barriers (1).
    final state = List<int>.filled(total, 0); // 0 = unvisited air, 1 = airtight, 2 = exterior vacuum
    for (final entry in shipBlocks.entries) {
      if (isAirtight(blocks, entry.value)) {
        final c = entry.key;
        state[idx(c.x, c.y, c.z)] = 1;
      }
    }

    // BFS from outer vacuum corner (bx0, by0, bz0).
    final start = idx(bx0, by0, bz0);
    state[start] = 2;
    final queue = Queue<int>()..add(start);
    while (queue.isNotEmpty) {
      final cur = queue.removeFirst();
      final lx = cur % sx;
      final rest = cur ~/ sx;
      final lz = rest % sz;
      final ly = rest ~/ sz;
      final x = bx0 + lx, y = by0 + ly, z = bz0 + lz;
      for (final d in _dirs) {
        final nx = x + d.x, ny = y + d.y, nz = z + d.z;
        if (nx < bx0 || nx > bx1 || ny < by0 || ny > by1 || nz < bz0 || nz > bz1) continue;
        final ni = idx(nx, ny, nz);
        if (state[ni] != 0) continue;
        state[ni] = 2;
        queue.add(ni);
      }
    }

    // Every interior non-airtight cell still marked 0 is completely sealed!
    final pressurized = <IVec3>{};
    for (var y = minY; y <= maxY; y++) {
      for (var z = minZ; z <= maxZ; z++) {
        for (var x = minX; x <= maxX; x++) {
          if (state[idx(x, y, z)] == 0) {
            pressurized.add(IVec3(x, y, z));
          }
        }
      }
    }
    return pressurized;
  }
}
