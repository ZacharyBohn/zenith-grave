import 'package:test/test.dart';
import 'package:voxel_engine/core.dart';

void main() {
  group('OpacityIndex', () {
    test('empty index reports isEmpty', () {
      final index = OpacityIndex(minY: 0, maxY: 255);
      expect(index.isEmpty, isTrue);
      expect(index.hasOpaqueBlocks, isFalse);
    });

    test('single opaque block sets correct opacity', () {
      final index = OpacityIndex(minY: 0, maxY: 255);
      index.setBlockOpacity(10, true);
      expect(index.isEmpty, isFalse);
      expect(index.isOpaqueAt(10), isTrue);
      expect(index.isOpaqueAt(9), isFalse);
      expect(index.isOpaqueAt(11), isFalse);
    });

    test('multiple opaque blocks tracked correctly', () {
      final index = OpacityIndex(minY: 0, maxY: 255);
      index.setBlockOpacity(5, true);
      index.setBlockOpacity(15, true);
      index.setBlockOpacity(10, true);
      
      expect(index.isOpaqueAt(5), isTrue);
      expect(index.isOpaqueAt(10), isTrue);
      expect(index.isOpaqueAt(15), isTrue);
      expect(index.isOpaqueAt(7), isFalse); // Gap between 5 and 10
    });

    test('topOpaqueY finds highest opaque block', () {
      final index = OpacityIndex(minY: 0, maxY: 255);
      index.setBlockOpacity(5, true);
      index.setBlockOpacity(15, true);
      index.setBlockOpacity(10, true);
      
      expect(index.topOpaqueY(), 15);
    });

    test('clear resets index', () {
      final index = OpacityIndex(minY: 0, maxY: 255);
      index.setBlockOpacity(5, true);
      index.clear();
      expect(index.isEmpty, isTrue);
      expect(index.isOpaqueAt(5), isFalse);
    });
  });

  group('ColumnManager', () {
    test('heightmapFor creates new heightmap', () {
      final manager = ColumnManager(biomeAt: (_, __) => 'plains');
      final key = (columnX: 0, columnZ: 0);
      final hm = manager.heightmapFor(key);
      expect(hm.length, 256);
      expect(hm[0], -1); // Initially no opaque blocks
    });

    test('biomeFor caches biome lookup', () {
      int callCount = 0;
      final manager = ColumnManager(biomeAt: (x, z) {
        callCount++;
        return 'forest';
      });
      
      final key = (columnX: 1, columnZ: 2);
      expect(manager.biomeFor(key), 'forest');
      expect(manager.biomeFor(key), 'forest'); // Cached
      expect(callCount, 1); // Only called once
    });

    test('topOpaqueAt returns -1 for unloaded column', () {
      final manager = ColumnManager(biomeAt: (_, __) => 'plains');
      expect(manager.topOpaqueAt(100, 200), -1);
    });

    test('evictColumn removes cached data', () {
      final manager = ColumnManager(biomeAt: (_, __) => 'plains');
      final key = (columnX: 0, columnZ: 0);
      
      manager.heightmapFor(key);
      expect(manager.cachedColumnCount, 1);
      
      manager.evictColumn(key);
      expect(manager.cachedColumnCount, 0);
    });

    test('clear removes all cached data', () {
      final manager = ColumnManager(biomeAt: (_, __) => 'plains');
      
      manager.heightmapFor((columnX: 0, columnZ: 0));
      manager.heightmapFor((columnX: 1, columnZ: 1));
      expect(manager.cachedColumnCount, 2);
      
      manager.clear();
      expect(manager.cachedColumnCount, 0);
    });
  });
}