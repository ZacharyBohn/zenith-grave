import 'package:flutter/material.dart'; 
import 'package:zenith_grave/rendering/texture_atlas_manager.dart' as tm; 

void main() async {   
  WidgetsFlutterBinding.ensureInitialized();     
      
  final mgr = tm.TextureAtlasManager();    
  await mgr.initialize(); 
  
  print('Loaded tiles into atlas manager');
  
  // Test getting UV for grass block 
  final uv = mgr.getUVForBlock('grass_top');   
  if (uv != null) {    
    print('Grass top UV: (${uv.$1},${uv.$2})');     
  } else {      
    print('Warning: No tile found for "grass" or variations');  
  }
}
