import 'dart:typed_data';

import 'package:voxel_engine/core.dart';

/// One cube's block array, written in world coordinates. Everything outside
/// the cube is silently skipped, which is the point: a feature (a tree, a
/// village) is drawn whole by every cube it touches, and each keeps its own
/// part, so the pieces meet at the borders without any cube seeing another.
class ChunkWriter {
  /// A writer over [blocks], the volume of cube ([chunkX], [cubeY], [chunkZ]).
  ChunkWriter(this.blocks, this.chunkX, this.chunkZ, {this.cubeY = 0}) 
      : ox = chunkX * ChunkSize.sizeX, 
        oz = chunkZ * ChunkSize.sizeZ,
        oy = cubeY * ChunkSize.sizeY;

  /// Row 0 is the bedrock floor: [put] never writes below this.
  static const int minY = 1;

  /// The cube's blocks, `ChunkSize.index` order.
  final Uint8List blocks;

  /// The cube's coordinates.
  final int chunkX, cubeY, chunkZ;

  /// World x, y and z of the cube's first corner.
  final int ox, oy, oz;

  /// Writes [id] at world ([wx], [wy], [wz]) when that cell is in this cube.
  void put(int wx, int wy, int wz, int id) {
    final x = wx - ox, y = wy - oy, z = wz - oz;
    if (x < 0 || x >= ChunkSize.sizeX || y < 0 || y >= ChunkSize.sizeY || z < 0 || z >= ChunkSize.sizeZ) return;
    if (wy < minY) return; // Row 0 of the world is the bedrock floor.
    blocks[ChunkSize.index(x, y, z)] = id;
  }

  /// The block at world ([wx], [wy], [wz]), or null outside this cube.
  int? get(int wx, int wy, int wz) {
    final x = wx - ox, y = wy - oy, z = wz - oz;
    if (x < 0 || x >= ChunkSize.sizeX || y < 0 || y >= ChunkSize.sizeY || z < 0 || z >= ChunkSize.sizeZ) {
      return null;
    }
    if (wy < minY) return null; // Below the bedrock floor there is nothing to read.
    return blocks[ChunkSize.index(x, y, z)];
  }

  /// Writes [id] at cube-local ([x], [y], [z]) where the cell is air, where
  /// [id] is air, or where [over] says the block there gives way (a trunk
  /// through a canopy). Outside the cube, nothing.
  void place(int x, int y, int z, int id, {bool Function(int current)? over}) {
    if (x < 0 || x >= ChunkSize.sizeX || y < 0 || y >= ChunkSize.sizeY || z < 0 || z >= ChunkSize.sizeZ) return;
    final i = ChunkSize.index(x, y, z);
    final cur = blocks[i];
    if (cur == 0 || id == 0) {
      blocks[i] = id;
    } else if (over != null && over(cur)) {
      blocks[i] = id;
    }
  }

  /// Sits a structure's floor on a slope: fills column ([wx], [wz]) with
  /// [fill] from its [ground] (the first air cell) up to below [floorY], and
  /// clears it to air from above [floorY] up to [clearTo].
  void levelColumn(int wx, int wz, int ground, int floorY, int clearTo, int fill) {
    for (var y = ground - 1; y < floorY; y++) {
      put(wx, y, wz, fill);
    }
    for (var y = floorY + 1; y <= clearTo; y++) {
      put(wx, y, wz, 0);
    }
  }
}
