import 'dart:typed_data';

/// Simplified opacity index per column using a Y-range bitmap.
///
/// Tracks which Y ranges are opaque vs transparent for fast vertical queries.
/// Much simpler than the CubicChunks mod's segment-based OpacityIndex, but
/// sufficient for our needs (heightmap queries, sky access checks).
///
/// Fork addition per ADR-003 Phase 2.
final class OpacityIndex {
  /// Creates an empty index covering Y range [minY, maxY].
  OpacityIndex({this.minY = 0, this.maxY = 255});

  /// Minimum Y coordinate tracked.
  final int minY;

  /// Maximum Y coordinate tracked (inclusive).
  final int maxY;

  /// Bitmap of opaque blocks: bit i set means Y = minY + i is opaque.
  Uint32List? _opaqueBitmap;

  /// Number of Y values tracked.
  int get _range => maxY - minY + 1;

  /// Initialize bitmap on first access.
  void _ensureInit() {
    _opaqueBitmap ??= Uint32List((_range + 31) ~/ 32);
  }

  /// Check if block at world Y is opaque.
  bool isOpaqueAt(int y) {
    _ensureInit();
    if (y < minY || y > maxY) return false;
    final idx = y - minY;
    final wordIdx = idx ~/ 32;
    final bitIdx = idx % 32;
    return (_opaqueBitmap![wordIdx] >> bitIdx) & 1 == 1;
  }

  /// Set opacity at world Y. [opaque] = true for solid blocks, false for air/liquids.
  void setBlockOpacity(int y, bool opaque) {
    _ensureInit();
    if (y < minY || y > maxY) return;
    final idx = y - minY;
    final wordIdx = idx ~/ 32;
    final bitIdx = idx % 32;
    
    if (opaque) {
      _opaqueBitmap![wordIdx] = _opaqueBitmap![wordIdx] | (1 << bitIdx);
    } else {
      _opaqueBitmap![wordIdx] = _opaqueBitmap![wordIdx] & ~(1 << bitIdx);
    }
  }

  /// Find the highest opaque Y in this column, or -1 if none.
  int topOpaqueY() {
    _ensureInit();
    for (int y = maxY; y >= minY; y--) {
      if (isOpaqueAt(y)) return y;
    }
    return -1;
  }

  /// Check if there's any opaque block in this column.
  bool get hasOpaqueBlocks {
    _ensureInit();
    for (final word in _opaqueBitmap!) {
      if (word != 0) return true;
    }
    return false;
  }

  /// Whether the index has no opaque blocks.
  bool get isEmpty => !hasOpaqueBlocks;

  /// Clear all opacity data.
  void clear() {
    _opaqueBitmap?.fillRange(0, _opaqueBitmap!.length, 0);
  }

  /// Build an OpacityIndex from a cube's block data.
  static OpacityIndex fromCube(Uint8List blocks, bool Function(int blockId) isOpaque, int cubeBaseY) {
    final index = OpacityIndex(minY: cubeBaseY, maxY: cubeBaseY + 15);
    
    for (int z = 0; z < 16; z++) {
      for (int x = 0; x < 16; x++) {
        for (int ly = 0; ly < 16; ly++) {
          final y = cubeBaseY + ly;
          final idx = x + 16 * (z + 16 * ly);
          if (isOpaque(blocks[idx])) {
            index.setBlockOpacity(y, true);
          }
        }
      }
    }
    
    return index;
  }

  @override
  String toString() => 'OpacityIndex(Y: $minY..$maxY, hasOpaque: $hasOpaqueBlocks)';
}