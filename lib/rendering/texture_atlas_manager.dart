import 'dart:convert';
import 'package:flutter/services.dart' show rootBundle;

/// Loads and manages texture UV mappings for block rendering.
class TextureAtlasManager {
  static final Map<String, TileInfo> _tileMap = {};

  /// Initialize the atlas manager by loading JSON mapping files.
  Future<void> initialize() async {
    await _loadTextureMapping('assets/textures/block_uv_combined.json');
    await _loadTextureMapping('assets/textures/texture_uv_map.json');
    print('Loaded ${_tileMap.length} tile definitions into atlas manager');
  }

  /// Get UV coordinates for a specific block texture name.
  (double, double)? getUVForBlock(String blockName) {
    final info = _findTileInfo(blockName);
    if (info == null) return null;
    
    // Return center of tile as representative point
    final centerX = (info.uMin + info.uMax) / 2.0;
    final centerY = (info.vMin + info.vMax) / 2.0;
    
    return (centerX, centerY);
  }

  /// Get full UV bounds for a block texture name returns [uMin,vMin,uMax,vMax].
  List<double>? getTileBounds(String blockName) {
    final info = _findTileInfo(blockName);
    if (info == null) return null;
        
    return <double>[info.uMin, info.vMin, info.uMax, info.vMax];
  }

  /// Find tile information by trying various naming conventions.
  TileInfo? _findTileInfo(String blockName) {
    // Try exact match first
    if (_tileMap.containsKey(blockName)) return _tileMap[blockName];
      
    // Normalize for fuzzy matching  
    final normalized = normalizeBlockName(blockName);
    for (final entry in _tileMap.entries) {
      if (normalizeBlockName(entry.key) == normalized) return entry.value;
    }

    print('Warning: No tile found for block "$blockName"');
    return null;
  }

  /// Load a JSON mapping file and populate the internal map.
  Future<void> _loadTextureMapping(String assetPath) async {
    try {
      final jsonString = await rootBundle.loadString(assetPath);
      final Map<String, dynamic> jsonMap = json.decode(jsonString);
        
      for (final entry in jsonMap.entries) {
        if (_tileMap.containsKey(entry.key)) continue; // Don't overwrite   
            
        _tileMap[entry.key] = TileInfo(
          uMin: (entry.value['u_min'] as num).toDouble(),      
          vMin: (entry.value['v_min'] as num).toDouble(),    
          uMax: (entry.value['u_max'] as num).toDouble(),   
          vMax: (entry.value['v_max'] as num).toDouble(),
        );
      }
    } catch (e) {
      print('Failed to load $assetPath: $e');
    }
  }

  /// Normalize block names for fuzzy matching.
  String normalizeBlockName(String name) => 
      name.toLowerCase().replaceAll('_', '_').replaceAll(RegExp(r'[^a-z0-9_]'), '');
}

/// Information about a single texture tile in the atlas.
class TileInfo {
  final double uMin, vMin, uMax, vMax;
  
  const TileInfo({required this.uMin, required this.vMin, 
                  required this.uMax, required this.vMax});

  /// Get center point of this tile    
  (double,double) get center => ((uMin+uMax)/2.0,(vMin+vMax)/2.0);
}
