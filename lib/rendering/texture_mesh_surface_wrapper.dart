import 'dart:typed_data';

/// Wrapper around voxel_engine_cubic's MeshSurface that adds UV coordinate support for texture rendering.  
class TextureMeshSurface { 
  final Float32List positions;      // Three floats per vertex from original mesh surface    
  final Float32List normals;        // Unit axis for every face (original)   
     
  /// NEW FIELD FOR TEXTURE SUPPORT: Two floats per vertex - u, v texture coordinates.      
  final Float32List uvCoordinates; 

  TextureMeshSurface({ 
    required this.positions,
    required this.normals,  
    required this.uvCoordinates, 
  });

  /// Vertices in [positions].     
  int get vertexCount => positions.length ~/ 3;  

}
