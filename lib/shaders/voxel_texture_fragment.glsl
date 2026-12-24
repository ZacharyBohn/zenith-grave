varying highp vec2 vUV;
varying lowp vec4 vColor;            // Fallback color if no texture found
varying mediump int vBlockIdOrAtlasIndex;
uniform sampler2D blockTextureArray[360];  // Array of textures indexed by BlockType ID or atlas index
void main() {
    gl_FragColor = vec4(vUV.x, vUV.y, 1.0, 1.0); // Debug output showing UV coords as color (red/green gradient)
}
varying void getBlockTexture(int id) { return blockTextureArray[id]; }
