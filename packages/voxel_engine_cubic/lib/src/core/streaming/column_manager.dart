import 'dart:collection';
import 'dart:typed_data';

import '../grid/chunk_size.dart';
import 'chunk_streamer.dart';
import 'opacity_index.dart';

/// Column key type for ColumnManager: (columnX, columnZ) where each is chunk coordinate.
typedef ColKey = ({int columnX, int columnZ});

/// Manages column-level metadata for cubic chunks, separate from individual cube data.
///
/// A "column" is an XZ position that spans all Y levels. This class tracks:
/// - Heightmap (top opaque block per XZ cell)
/// - Biome assignment per column
/// - OpacityIndex for fast vertical queries
/// - Structure sites within the column
///
/// Fork addition per ADR-003 Phase 2: Enables efficient streaming by separating
/// column metadata from cube data, allowing quick surface/biome queries without
/// loading all cubes in a column.
final class ColumnManager {
  /// Creates a ColumnManager with optional callbacks for biome/structure lookups.
  ColumnManager({
    required this.biomeAt,
    this.structureNear,
  });

  /// Callback to get biome name at world XZ position.
  final String Function(int x, int z) biomeAt;

  /// Optional callback to find structures near an XZ position.
  final List<({String name, int x, int y, int z})> Function(int x, int z)? structureNear;

  /// Cached heightmaps per column: top opaque Y for each of 256 XZ cells.
  final Map<ColKey, Int16List> _heightmaps = {};

  /// Cached biome names per column (one biome per column for simplicity).
  final Map<ColKey, String> _biomes = {};

  /// OpacityIndex per column for fast vertical opacity queries.
  final Map<ColKey, OpacityIndex> _opacityIndices = {};

  /// LRU tracking for eviction: most recently used columns first.
  final LinkedHashSet<ColKey> _lruOrder = LinkedHashSet();

  /// Maximum columns to keep in memory before evicting oldest.
  int maxCachedColumns = 500;

  /// Get or create heightmap for a column.
  Int16List heightmapFor(ColKey key) {
    _touchLRU(key);
    return _heightmaps.putIfAbsent(key, () => Int16List(256)..fillRange(0, 256, -1));
  }

  /// Get biome for a column.
  String? biomeFor(ColKey key) {
    _touchLRU(key);
    return _biomes.putIfAbsent(key, () => biomeAt(key.columnX * ChunkSize.sizeX, key.columnZ * ChunkSize.sizeZ));
  }

  /// Get or create OpacityIndex for a column.
  OpacityIndex opacityIndexFor(ColKey key) {
    _touchLRU(key);
    return _opacityIndices.putIfAbsent(key, () => OpacityIndex());
  }

  /// Update heightmap when a cube is generated or modified.
  /// [cubeX, cubeY, cubeZ] are cube coordinates.
  /// [blocks] is the cube's block data (Uint8List of ChunkSize.volume).
  /// [isOpaque] determines if a block ID is opaque.
  void updateFromCube(int cubeX, int cubeY, int cubeZ, Uint8List blocks, bool Function(int) isOpaque) {
    final key = (columnX: cubeX, columnZ: cubeZ);
    final heightmap = heightmapFor(key);
    final opacityIndex = opacityIndexFor(key);

    // Update each XZ cell in this cube.
    for (int z = 0; z < ChunkSize.sizeZ; z++) {
      for (int x = 0; x < ChunkSize.sizeX; x++) {
        final localIdx = x + ChunkSize.sizeX * z;
        final worldX = cubeX * ChunkSize.sizeX + x;
        final worldZ = cubeZ * ChunkSize.sizeZ + z;

        // Find topmost opaque block in this column within the cube.
        int? topOpaqueY;
        for (int ly = ChunkSize.sizeY - 1; ly >= 0; ly--) {
          final idx = x + ChunkSize.sizeX * (z + ChunkSize.sizeZ * ly);
          if (isOpaque(blocks[idx])) {
            topOpaqueY = cubeY * ChunkSize.sizeY + ly;
            break;
        }
      }

        // Update heightmap: keep the highest value seen.
        final currentHeight = heightmap[localIdx];
        if (topOpaqueY != null && (currentHeight == -1 || topOpaqueY > currentHeight)) {
          heightmap[localIdx] = topOpaqueY;
        }

        // Update opacity index for this Y range.
        if (topOpaqueY != null) {
          opacityIndex.setBlockOpacity(topOpaqueY, true);
        }
      }
    }

    _enforceLRU();
  }

  /// Query the top opaque block at world XZ position.
  /// Returns -1 if no opaque blocks found or column not loaded.
  int topOpaqueAt(int worldX, int worldZ) {
    final key = (columnX: ChunkSize.chunkCoord(worldX), columnZ: ChunkSize.chunkCoord(worldZ));
    final heightmap = _heightmaps[key];
    if (heightmap == null) return -1;

    final localIdx = (worldX & ChunkSize.maskX) + ChunkSize.sizeX * (worldZ & ChunkSize.maskZ);
    return heightmap[localIdx];
  }

  /// Check if there is sky access at world XZ position (no opaque blocks above).
  bool hasSkyAccess(int worldX, int worldZ) {
    final key = (columnX: ChunkSize.chunkCoord(worldX), columnZ: ChunkSize.chunkCoord(worldZ));
    final opacityIndex = _opacityIndices[key];
    if (opacityIndex == null || opacityIndex.isEmpty) return true;

    // If maxY is very high, assume sky access (heuristic).
    // For precise checking, would need to scan from top down.
    return opacityIndex.maxY == null || opacityIndex.maxY! < 200;
  }

  /// Get structures near a column.
  List<({String name, int x, int y, int z})>? structuresNear(ColKey key) {
    _touchLRU(key);
    return structureNear?.call(key.columnX * ChunkSize.sizeX, key.columnZ * ChunkSize.sizeZ);
  }

  /// Remove all cached data for a column.
  void evictColumn(ColKey key) {
    _heightmaps.remove(key);
    _biomes.remove(key);
    _opacityIndices.remove(key);
    _lruOrder.remove(key);
  }

  /// Clear all cached data.
  void clear() {
    _heightmaps.clear();
    _biomes.clear();
    _opacityIndices.clear();
    _lruOrder.clear();
  }

  /// Mark a column as recently used.
  void _touchLRU(ColKey key) {
    _lruOrder.remove(key);
    _lruOrder.add(key);
  }

  /// Enforce LRU eviction if over capacity.
  void _enforceLRU() {
    while (_lruOrder.length > maxCachedColumns) {
      final oldest = _lruOrder.first;
      _lruOrder.remove(oldest);
      evictColumn(oldest);
    }
  }

  /// Number of currently cached columns.
  int get cachedColumnCount => _heightmaps.length;

  @override
  String toString() => 'ColumnManager(cached: $cachedColumnCount/$maxCachedColumns)';
}