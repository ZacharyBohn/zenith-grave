import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';
import 'package:voxel_engine/core.dart';

/// What tells two regions of a view apart: their side in chunks and their
/// position in regions of that side. A 2 × 2 and a 4 × 4 at one corner differ.
typedef ViewRegionKey = ({int chunks, ChunkPos at});

/// A region of `VoxelChunkView`: one chunk layer tall ([at].y) and `chunks` ×
/// [chunks] wide from [origin], drawn by [node], one child per surface or part
/// of one. Cubic chunks pack their height within a single 16 m band, so a
/// region never spans more than one cube layer vertically; the view holds many
/// regions of two sizes at once (the 2 × 2s it builds and the 4 × 4s they
/// settle into), one per layer.
final class ViewRegion {
  /// The region at [at], counted in regions of [chunks] chunks; its y is an
  /// exact chunk layer, not a region coordinate.
  ViewRegion(this.at, this.chunks, this.node) : assert(chunks >= 1, 'a region holds at least one chunk');

  /// The region's position, in regions of its own size on x and z; the y is
  /// the chunk layer it draws.
  final ChunkPos at;

  /// Chunks along each side.
  final int chunks;

  /// Its node under the view's root.
  final Node node;

  /// Its key in the view's map.
  ViewRegionKey get key => (chunks: chunks, at: at);

  /// Its first chunk, the corner its [node] sits at. The y is [at]'s layer.
  ChunkPos get origin => (x: at.x * chunks, y: at.y, z: at.z * chunks);

  /// Where [node] sits: [origin] in metres.
  Vector3 get position =>
      Vector3(origin.x * ChunkSize.sizeX.toDouble(), origin.y * ChunkSize.sizeY.toDouble(), origin.z * ChunkSize.sizeZ.toDouble());

  /// Its chunks' positions, row by row along z, all on its layer.
  Iterable<ChunkPos> get members sync* {
    final o = origin;
    for (var dx = 0; dx < chunks; dx++) {
      for (var dz = 0; dz < chunks; dz++) {
        yield (x: o.x + dx, y: o.y, z: o.z + dz);
      }
    }
  }

  /// Its box in its own frame, from the heights its vertices span. The height
  /// is within one chunk layer, so it stays as packed.
  Aabb3 bounds(double minY, double maxY) => Aabb3.minMax(
    Vector3(0, minY, 0),
    Vector3(chunks * ChunkSize.sizeX.toDouble(), maxY, chunks * ChunkSize.sizeZ.toDouble()),
  );
}
