/// Cubic chunk geometry: 16 × 16 × 16 cubes with unlimited Y-axis.
///
/// This is a fork of voxel_engine's ChunkSize, modified for cubic chunks support
/// per ADR-003. Key changes:
/// - Chunk size is now 16³ (not 16×16×128)
/// - Added shiftY/maskY/sizeY for 3D indexing
/// - Volume reduced to 4096 bytes (was 32768)
/// - Index function updated for x-first within z within y ordering
abstract final class ChunkSize {
  /// Bits of a world x that address a cell inside its cube: `x >> shiftX`
  /// is the cube, `x & maskX` the cell in it.
  static const int shiftX = 4;

  /// Bits of a world y that address a cell inside its cube.
  static const int shiftY = 4;

  /// Bits of a world z that address a cell inside its cube, as [shiftX].
  static const int shiftZ = 4;

  /// Cells along x.
  static const int sizeX = 1 << shiftX; // 16

  /// Cells along y (cube height).
  static const int sizeY = 1 << shiftY; // 16

  /// Cells along z.
  static const int sizeZ = 1 << shiftZ; // 16

  /// A world x masked to its cell inside its cube.
  static const int maskX = sizeX - 1;

  /// A world y masked to its cell inside its cube.
  static const int maskY = sizeY - 1;

  /// A world z masked to its cell inside its cube.
  static const int maskZ = sizeZ - 1;

  /// Bytes in one cube volume (16³ = 4096).
  static const int volume = sizeX * sizeY * sizeZ;

  /// The byte of cube-local cell ([x], [y], [z]) in a cube volume.
  /// Indexing order: x-first within z within y (matches upstream convention).
  static int index(int x, int y, int z) => x + sizeX * (z + sizeZ * y);

  /// Floor-division of a world coordinate by 16 (cube coordinate).
  /// Works identically on native 64-bit Dart VM and JS (dart2js), where
  /// bitwise `>>` on negative integers produces an unsigned 32-bit result.
  static int chunkCoord(int w) => (w - (w & maskX)) ~/ sizeX;

  // ---------------------------------------------------------------------------
  // Legacy compatibility helpers (for gradual migration)
  // ---------------------------------------------------------------------------

  /// Old world height limit from voxel_engine (128 blocks).
  /// Kept for reference during migration; no longer enforced.
  static const int legacyWorldHeight = 128;

  /// Convert old-style column-local Y (0..127) to cube coordinates.
  /// Returns (cubeY, localY) where cubeY is which 16-block section and
  /// localY is position within that section.
  static ({int cubeY, int localY}) decomposeY(int oldLocalY) =>
      (cubeY: oldLocalY >> shiftY, localY: oldLocalY & maskY);

  /// Convert cube coordinates back to old-style column-local Y.
  static int composeY(int cubeY, int localY) => (cubeY << shiftY) | localY;
}