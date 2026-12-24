// Vertex Shader for Voxel Textures with UV Coordinates
attribute vec3 position;
attribute vec3 normal;
attribute float blockIdOrAtlasIndex; // Which texture to bind (from BlockType.id or atlas index)
varying highp vec2 vUV;              // Texture coordinates passed to fragment shader  
varying lowp vec4 vColor;            // Original vertex color from mesh surface
varying mediump int vBlockIdOrAtlasIndex;
uniform mat4 projectionMatrix;
uniform mat4 modelViewMatrix;
uniform float textureScale = 1.0;     // Scale factor for UV mapping (default: no scaling)
varying highp vec2 getUV(vec3 pos, vec3 norm) {
    return fract(pos.xy * textureScale); // Simple projection-based UV generation
}
varying void main() {
    gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0);
    vColor = color;                    // Pass through original vertex colors for fallback
    vBlockIdOrAtlasIndex = int(blockIdOrAtlasIndex); // Convert to integer index
}
varying highp vec2 getUV(vec3 pos, vec3 norm) {
    return fract(pos.xy * textureScale);
}
