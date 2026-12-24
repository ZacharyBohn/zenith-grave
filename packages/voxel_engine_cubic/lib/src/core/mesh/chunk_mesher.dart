import 'dart:math' as math;
import 'dart:typed_data';

import 'package:meta/meta.dart';

import '../grid/chunk_size.dart';
import '../math/ivec3.dart';
import '../occlusion/chunk_visibility.dart';

/// The side of the tile grid [MeshSurface.tiles] indexes into: 64x64 tiles of
/// 32px in a 2048px atlas, packed by `tool/build_texture_atlas.py`.
const int atlasTilesPerSide = 64;

/// The tile every untextured vertex samples: the generator paints it pure
/// white and opaque, so the fragment's texture multiply is the identity and a
/// block without a mapping keeps its flat colour.
const int atlasNullTile = atlasTilesPerSide * atlasTilesPerSide - 1;

/// A face corner's local tile-repeat uv, packed into one 32-bit word: u in bits
/// 0..14, v in bits 16..30, in exact 1/1024-block fixed-point units (exact
/// powers of two in IEEE-754 float, supporting merged spans up to 31 blocks
/// with zero drift and zero 15-bit overflow for any atlas tile 0..4095).
///
/// [su] and [sv] are how many blocks a merged face spans along its u and v
/// axes. [vFlip] mirrors v within the span so side faces sample top-down atlas
/// rows upright (grass fringe at the top of the block).
/// `terrain.frag` wraps the local repeat coordinates into [tile]'s 32x32 cell.
int atlasUvWord(int tile, int cu, int cv, {int su = 1, int sv = 1, bool vFlip = false}) {
  final uFixed = (cu * su * 1024).clamp(0, 0x7FFF);
  final vCorner = vFlip ? 1 - cv : cv;
  final vFixed = (vCorner * sv * 1024).clamp(0, 0x7FFF);
  return uFixed | (vFixed << 16);
}

/// Center of a tile (0.5, 0.5) in 1/1024 fixed-point units: the default UV word
/// paired with [atlasNullTile] so untextured vertices sample the middle of the
/// solid-white null tile.
const int kAtlasNullTileWord = 0x02000200;

/// The null tile's pair — its uv word and then its index, two words a vertex
/// as [MeshSurface.tiles] carries them — repeated per vertex: what an
/// untextured surface's tiles stream holds. Sampling the white tile anywhere is
/// the identity multiply, so a block without a mapping keeps its flat colour.
Uint32List atlasNullTilePairs(int vertices) => Uint32List.fromList(
    List.generate(vertices * 2, (i) => i.isEven ? kAtlasNullTileWord : atlasNullTile));

/// One vertex-coloured, indexed triangle list, in chunk-local coordinates
/// (x and z 0..16, y 0..128). Every face is a quad of four vertices and six
/// indices. Triangles wind clockwise seen from the side the normal points to,
/// so a renderer whose front faces are counter-clockwise must mirror the
/// handedness at its camera or cull the other side.
class MeshSurface {
  /// A surface over the given arrays, which it keeps without copying.
  MeshSurface(this.positions, this.normals, this.colors, this.light, this.indices, {this.tiles, this.smoothLight});

  /// Three floats per vertex.
  final Float32List positions;

  /// Three floats per vertex, a unit axis for every face.
  final Float32List normals;

  /// Four floats per vertex: linear rgba of block colour × face tint × ambient
  /// occlusion. The light is not in it; see [light].
  final Float32List colors;

  /// Two floats per vertex, meant for a second texture coordinate set: sky / 15
  /// and block / 15 of the cell the face looks into, so a shader can scale the
  /// sky half by the time of day.
  final Float32List light;

  /// Six indices per face.
  final Int32List indices;

  /// Two words per vertex — `atlasUvWord(tile, cu, cv)`'s uv word and then the
  /// tile index terrain.frag wraps a merged run's stretched uv against — or
  /// null when nothing carries a texture and every vertex reads as
  /// [kAtlasNullTileWord]/[atlasNullTile] would have it: the white tile, so the
  /// block's flat colour shows unchanged. See [atlasNullTilePairs].
  final Uint32List? tiles;

  /// Optional four floats per vertex: smoothly interpolated `(sky, blockR, blockG, blockB)`
  /// in `0..1` across face corners with colored block-light propagation.
  final Float32List? smoothLight;

  /// Vertices in [positions].
  int get vertexCount => positions.length ~/ 3;

  /// Quads in [indices].
  int get faceCount => indices.length ~/ 6;

  /// No geometry at all.
  bool get isEmpty => positions.isEmpty;
}

/// Everything a mesh job produces for one chunk: four surfaces, one per way
/// they draw, and the chunk's light volumes.
class ChunkMeshResult {
  /// A result; [ChunkMesher.build] makes these.
  ChunkMeshResult(
    this.solid,
    this.liquid,
    this.cutout,
    this.glow, {
    required this.sky,
    required this.block,
    required this.visibility,
    this.aoVerts = 0,
    this.ms = 0.0,
  });

  /// Opaque, lit faces.
  final MeshSurface solid;

  /// Liquids and every block with alpha below 1: blended and double-sided.
  final MeshSurface liquid;

  /// Plants: double-sided quads, lit from their own cell.
  final MeshSurface cutout;

  /// Strong emitters (emission at or above [ChunkMesher.glowThreshold]), meant
  /// to be drawn unlit so a lamp still reads at night.
  final MeshSurface glow;

  /// The chunk's skylight volume, 0..15 per cell, indexed like the block volume.
  final Uint8List sky;

  /// The chunk's block light volume, 0..15 per cell, indexed like the block volume.
  final Uint8List block;

  /// Which faces of each section the chunk's open cells join.
  final ChunkVisibility visibility;

  /// Vertices of lit faces whose ambient occlusion is below 1.
  final int aoVerts;

  /// Milliseconds the job took: fill, connectivity, light, mesh and volume copy.
  final double ms;

  /// Faces over the four surfaces.
  int get faces => solid.faceCount + liquid.faceCount + cutout.faceCount + glow.faceCount;
}

class _F32 {
  Float32List _d = Float32List(4096 * 3);
  int length = 0;
  void add(double v) {
    if (length == _d.length) {
      final n = Float32List(_d.length * 2);
      n.setAll(0, _d);
      _d = n;
    }
    _d[length++] = v;
  }

  void add3(double a, double b, double c) {
    add(a);
    add(b);
    add(c);
  }

  /// A copy of what was added, which outlives the next [clear].
  Float32List take() => _d.sublist(0, length);

  /// What was added, in place: valid until the next [add] or [clear].
  Float32List view() => Float32List.sublistView(_d, 0, length);

  /// Empties the list and keeps its storage.
  void clear() => length = 0;
}

class _I32 {
  Int32List _d = Int32List(6144);
  int length = 0;
  void add(int v) {
    if (length == _d.length) {
      final n = Int32List(_d.length * 2);
      n.setAll(0, _d);
      _d = n;
    }
    _d[length++] = v;
  }

  /// A copy of what was added, which outlives the next [clear].
  Int32List take() => _d.sublist(0, length);

  /// What was added, in place: valid until the next [add] or [clear].
  Int32List view() => Int32List.sublistView(_d, 0, length);

  /// Empties the list and keeps its storage.
  void clear() => length = 0;
}

class _Surface {
  final _F32 v = _F32();
  final _F32 n = _F32();
  final _F32 c = _F32();
  final _F32 l = _F32();
  final _F32 sl = _F32();
  final _I32 i = _I32();
  final _I32 t = _I32();

  int get vertexCount => v.length ~/ 3;

  void vertex(
    double x,
    double y,
    double z,
    double nx,
    double ny,
    double nz,
    double r,
    double g,
    double b,
    double a,
    double sky,
    double block, {
    int tileWord = kAtlasNullTileWord,
    int tileIndex = atlasNullTile,
    double? smoothSky,
    double? blockR,
    double? blockG,
    double? blockB,
  }) {
    v.add3(x, y, z);
    n.add3(nx, ny, nz);
    c.add(r);
    c.add(g);
    c.add(b);
    c.add(a);
    l.add(sky);
    l.add(block);
    sl.add(smoothSky ?? sky);
    sl.add(blockR ?? block);
    sl.add(blockG ?? (block * 0.85));
    sl.add(blockB ?? (block * 0.62));
    // The tiles stream is a pair per vertex: the uv word and then the tile
    // index (MeshSurface.tiles). Untextured vertices keep both null defaults.
    t.add(tileWord);
    t.add(tileIndex);
  }

  /// Two triangles for the quad a-b-c-d, clockwise seen from the normal side.
  /// Unflipped the shared diagonal is 0-2, flipped it is 1-3, the choice for an
  /// anisotropic AO: `flip = ao0 + ao2 < ao1 + ao3`.
  void quadIndices(int f, bool flip) {
    if (!flip) {
      i.add(f);
      i.add(f + 1);
      i.add(f + 2);
      i.add(f);
      i.add(f + 2);
      i.add(f + 3);
    } else {
      i.add(f + 1);
      i.add(f + 2);
      i.add(f + 3);
      i.add(f + 1);
      i.add(f + 3);
      i.add(f);
    }
  }

  /// A surface of copies ([copy]) or of views of this one's arrays. The uv
  /// words are always a fresh list: they ride the wire as transferables, and
  /// copying them here keeps [toSurface] free of aliasing surprises.
  MeshSurface toSurface({required bool copy}) => MeshSurface(
    copy ? v.take() : v.view(),
    copy ? n.take() : n.view(),
    copy ? c.take() : c.view(),
    copy ? l.take() : l.view(),
    copy ? i.take() : i.view(),
    tiles: t.length == 0 ? null : Uint32List.fromList(t.take()),
    smoothLight: sl.length == 0 ? null : (copy ? sl.take() : sl.view()),
  );

  /// Empties the surface and keeps its storage, grown to the largest chunk it
  /// held, for the next [ChunkMesher.build].
  void clear() {
    v.clear();
    n.clear();
    c.clear();
    l.clear();
    sl.clear();
    i.clear();
    t.clear();
  }
}

/// Face-culling, greedy mesher with baked ambient occlusion, sky + block light,
/// liquids (lowered surface, own transparent surface), cross plants, torches,
/// and the sub-block solids (slab, fence, stairs) built from axis-aligned boxes
/// lit like cube faces. Works on a volume padded on every horizontal side,
/// filled from the eight neighbour chunks, so a border face and its AO corners
/// never guess.
///
/// The light is not baked into the vertex colour: the colour carries block tint
/// × face tint × AO, and [MeshSurface.light] carries (sky / 15, block / 15). The
/// two light volumes (chunk-sized) ride the result.
///
/// Cube and liquid faces are merged: coplanar neighbours of the same block,
/// light, lowered top and AO corners become one quad, across a direction only
/// where the AO does not change along it, so the interpolated colour is the
/// one the unit faces had. What made every face different, the per-voxel
/// colour variation, is not in the colour: a renderer computes it from the
/// cell with [voxelTint] (voxel_scene's terrain shader does). Only the
/// [ChunkMeshResult.glow] surface, meant for an unlit material, keeps it baked
/// and its faces unmerged.
///
/// The padding is the whole 3×3 ring (48×48×128 cells), so the light flood sees
/// every emitter within reach of this chunk and a torch beside a border lights
/// both sides alike.
///
/// Its work buffers are static, so one set exists per isolate: build on one
/// isolate at a time from one mesher, as a worker isolate does.
class ChunkMesher {
  /// A mesher over one block table's arrays, indexed by block id: [palette]
  /// holds four linear floats (rgba) per id, [shape] a [BlockShape] index,
  /// [opaque] 1 where the id occludes faces and light, [emission] 0..15.
  /// [blockTiles] holds three tile indices (top, side, bottom) per id in the
  /// atlas grid of [atlasTilesPerSide], or -1 where a block has no texture;
  /// null leaves every face on the white null tile, so the mesher's output is
  /// flat-coloured as before. [VoxelBlockTable.mesher] builds one from a table.
  ChunkMesher({
    required this.palette,
    required this.shape,
    required Uint8List opaque,
    required this.emission,
    this.lighting = true,
    this.smoothLighting = true,
    this.blockTiles,
    this.planetCenter,
  }) : _opaque = List<bool>.generate(opaque.length, (i) => opaque[i] != 0);

  /// Four atlas tile indices per block id — top, side, bottom, front; -1 for none.
  final Int32List? blockTiles;

  /// When non-null, cubes are part of a cubic planet centred here: each block's
  /// "top" face points outward along its dominant axis from [planetCenter], so
  /// grass tops, dirt bottoms and upright side textures follow all six faces.
  final IVec3? planetCenter;

  /// Face index (0=+Y, 1=-Y, 2=+X, 3=-X, 4=+Z, 5=-Z) that serves as "top" for
  /// world cell ([wx], [wy], [wz]) on a cubic planet centred at [planetCenter].
  int _planetTopFace(int wx, int wy, int wz) {
    final pc = planetCenter;
    if (pc == null) return 0;
    final ax = wx - pc.x, ay = wy - pc.y, az = wz - pc.z;
    var dAxis = 0;
    var m = ax.abs();
    if (ay.abs() > m) {
      dAxis = 1;
      m = ay.abs();
    }
    if (az.abs() > m) {
      dAxis = 2;
    }
    if (dAxis == 1) return ay >= 0 ? 0 : 1; // +Y : -Y
    if (dAxis == 0) return ax >= 0 ? 2 : 3; // +X : -X
    return az >= 0 ? 4 : 5; // +Z : -Z
  }

  /// The front face index for each of the six planet [topFace] orientations.
  static const List<int> _frontForTop = [4, 4, 4, 4, 0, 0];

  /// The tile index a face of block [id] samples: role [f]'s face reads the
  /// top (0), side (1), bottom (2), or front (3) slot of [blockTiles] relative
  /// to [topFace], falling back to the white null tile when nothing maps it.
  int _tileIndex(int id, int f, [int topFace = 0]) {
    final bt = blockTiles;
    if (bt == null || id * 4 + 3 >= bt.length) return atlasNullTile;
    final int role;
    if (f == topFace) {
      role = 0;
    } else if (f == (topFace ^ 1)) {
      role = 2;
    } else if (f == _frontForTop[topFace]) {
      role = 3;
    } else {
      role = 1;
    }
    final v = bt[id * 4 + role];
    return v >= 0 && v < atlasTilesPerSide * atlasTilesPerSide ? v : atlasNullTile;
  }

  /// How high a liquid's top is drawn in a cell with no liquid of its own
  /// above: a pool's surface sits this far over its top cell's floor.
  static const double liquidTop = 0.875;

  static const int _sizeX = ChunkSize.sizeX, _sizeZ = ChunkSize.sizeZ, _sizeY = ChunkSize.sizeY;

  /// The padded volume holds the whole 3x3 ring (16 cells a side), so
  /// a torch up to 15 cells past a border still reaches this chunk's faces and
  /// the light BFS is seam-free. The mesh loop and the AO reads are unchanged;
  /// only the fill and the two BFS grew, and their buffers are per isolate
  /// (static) rather than per mesher.
  static const int _pad = 16;
  static const int _px = _sizeX + 2 * _pad, _pz = _sizeZ + 2 * _pad;
  // Vertical padding too (ADR-003): the cubes below and above live in it.
  static const int _py = _sizeY + 2 * _pad;
  static const int _padVolume = _px * _pz * _py;
  static const int _chunkVolume = _sizeX * _sizeZ * _sizeY;
  static const int _air = 0;
  static const int _maxLight = 15;

  static const int _shapeCube = 0,
      _shapeCross = 1,
      _shapeLiquid = 2,
      _shapeTorch = 3,
      _shapeFlower = 4,
      _shapePanelZ = 5,
      _shapePanelX = 6,
      _shapeWallTorch = 7,
      _shapeSlab = 8,
      _shapeFence = 9,
      _shapeStairsN = 10,
      _shapeStairsE = 11,
      _shapeStairsS = 12,
      _shapeStairsW = 13,
      _shapeWire = 14,
      _shapeRailNs = 15,
      _shapeRailEw = 16,
      _shapeRailNe = 17,
      _shapeRailNw = 18,
      _shapeRailSe = 19,
      _shapeRailSw = 20,
      _shapeRailSlopeN = 21,
      _shapeRailSlopeE = 22,
      _shapeRailSlopeS = 23,
      _shapeRailSlopeW = 24,
      _shapeLadder = 25;

  /// The shape ints above in [BlockShape] order. They stay `const` ints, not
  /// `BlockShape.index` reads, because they sit in the hottest loop; a test pins
  /// this list to the enum.
  @visibleForTesting
  static const List<int> shapeIndices = [
    _shapeCube,
    _shapeCross,
    _shapeLiquid,
    _shapeTorch,
    _shapeFlower,
    _shapePanelZ,
    _shapePanelX,
    _shapeWallTorch,
    _shapeSlab,
    _shapeFence,
    _shapeStairsN,
    _shapeStairsE,
    _shapeStairsS,
    _shapeStairsW,
    _shapeWire,
    _shapeRailNs,
    _shapeRailEw,
    _shapeRailNe,
    _shapeRailNw,
    _shapeRailSe,
    _shapeRailSw,
    _shapeRailSlopeN,
    _shapeRailSlopeE,
    _shapeRailSlopeS,
    _shapeRailSlopeW,
    _shapeLadder,
  ];

  /// A cube whose emission is at or above this goes on [ChunkMeshResult.glow].
  static const int glowThreshold = 10;

  /// Four floats per block id (rgba, linear).
  final Float32List palette;

  /// The [BlockShape] index of every block id.
  final Uint8List shape;
  final List<bool> _opaque;

  /// The emitted light of every block id, 0..15.
  final Uint8List emission;

  /// False skips the light flood: skylight 15 everywhere, no block light. For
  /// measuring what the light costs.
  final bool lighting;

  /// True (default) enables 4-corner smooth voxel light interpolation and RGB
  /// colored block light propagation.
  final bool smoothLighting;

  /// One 48x48x128 set per isolate (a worker isolate reuses it for
  /// every job; Dart statics are per isolate).
  static Uint8List? _tBlocks, _tSky, _tGlow, _tGlowR, _tGlowG, _tGlowB;
  static Int32List? _tQueue;
  static Uint8List? _tSeen;
  static Uint16List? _tCells;
  Uint8List _blocks = Uint8List(0);
  Uint8List _sky = Uint8List(0);
  Uint8List _glow = Uint8List(0);
  Uint8List _glowR = Uint8List(0);
  Uint8List _glowG = Uint8List(0);
  Uint8List _glowB = Uint8List(0);
  Int32List _queue = Int32List(0);
  Uint8List _seen = Uint8List(0);
  Uint16List _cells = Uint16List(0);
  final List<int> _emitters = [];

  /// Tests only: seed the sky flood from every lit cell instead of only the
  /// cells with a darker side neighbour. Both give the same light; this is the
  /// slow reference the fast seeding is checked against.
  @visibleForTesting
  static bool fullSkySeed = false;

  void _bindBuffers() {
    _blocks = _tBlocks ??= Uint8List(_padVolume);
    _sky = _tSky ??= Uint8List(_padVolume);
    _glow = _tGlow ??= Uint8List(_padVolume);
    _glowR = _tGlowR ??= Uint8List(_padVolume);
    _glowG = _tGlowG ??= Uint8List(_padVolume);
    _glowB = _tGlowB ??= Uint8List(_padVolume);
    _queue = _tQueue ??= Int32List(_padVolume * 2);
    _seen = _tSeen ??= Uint8List(_sectionVolume);
    _cells = _tCells ??= Uint16List(_sectionVolume);
    _faces = _tFaces ??= [for (var f = 0; f < 6; f++) Int32List(_chunkVolume)];
  }

  int _aoVerts = 0;

  // The four surfaces [build] fills, kept from one build to the next so a
  // mesh job allocates only the exact copies its result holds.
  final _Surface _solidOut = _Surface(), _liquidOut = _Surface(), _cutoutOut = _Surface(), _glowOut = _Surface();

  // The light of the cell last read by [_lightUv]: sky / 15, block / 15,
  // colored block RGB / 15, and the integer levels.
  double _ls = 1.0, _lb = 0.0, _lbr = 0.0, _lbg = 0.0, _lbb = 0.0;
  int _lsi = _maxLight, _lbi = 0;

  /// The cube and liquid faces waiting to be merged, one chunk-sized volume
  /// per face direction indexed like [ChunkSize.index], each cell 0 or a face
  /// key ([_faceKey]). [_merge] empties them again. Per isolate, like the
  /// light buffers.
  static List<Int32List>? _tFaces;
  List<Int32List> _faces = const [];

  // A face key: block id in bits 0-7, sky level 8-11, block light 12-15, the
  // four corners' AO (0..3) 16-23, then three flags.
  static const int _keyLowered = 1 << 24, _keyLiquid = 1 << 25, _keyPresent = 1 << 26;

  // Per face direction: the axis the normal runs along and the two the face
  // spans, merged along u first (0 = x, 1 = y, 2 = z).
  static const List<int> _normalAxis = [1, 1, 0, 0, 2, 2];
  static const List<int> _uAxis = [0, 0, 2, 2, 0, 0];
  static const List<int> _vAxis = [2, 2, 1, 1, 1, 1];
  static const List<int> _axisSize = [_sizeX, _sizeY, _sizeZ];
  static const List<int> _axisStride = [1, _sizeX * _sizeZ, _sizeX];

  // Face vertex corners, 4 per face: +Y, -Y, +X, -X, +Z, -Z.
  static const List<int> _faceVerts = [
    0, 1, 0, 1, 1, 0, 1, 1, 1, 0, 1, 1, // +Y
    0, 0, 0, 0, 0, 1, 1, 0, 1, 1, 0, 0, // -Y
    1, 0, 0, 1, 0, 1, 1, 1, 1, 1, 1, 0, // +X
    0, 0, 0, 0, 1, 0, 0, 1, 1, 0, 0, 1, // -X
    0, 0, 1, 0, 1, 1, 1, 1, 1, 1, 0, 1, // +Z
    0, 0, 0, 1, 0, 0, 1, 1, 0, 0, 1, 0, // -Z
  ];
  static const List<int> _faceOffsets = [0, 1, 0, 0, -1, 0, 1, 0, 0, -1, 0, 0, 0, 0, 1, 0, 0, -1];
  static const List<double> _faceTint = [1.0, 0.55, 0.82, 0.82, 0.70, 0.70];

  /// Directional face shading relative to [topFace] so all six faces of a cubic
  /// planet receive full brightness on their outward "top" face (instead of the
  /// -Y hemisphere getting darkened to 0.55). Matches [_faceTint] when topFace=0.
  static double _faceTintFor(int f, int topFace) {
    if (topFace == 0) return _faceTint[f];
    if (f == topFace) return 1.0;
    if (f == (topFace ^ 1)) return 0.55;
    final axis = _normalAxis[f];
    final topAxis = _normalAxis[topFace];
    // Give the two perpendicular side-axis pairs distinct subtle shading (0.82 vs 0.70).
    return ((axis + 1) % 3 == topAxis) ? 0.82 : 0.70;
  }

  static const List<double> _aoFactor = [0.50, 0.68, 0.84, 1.0];

  static int _p(int x, int y, int z) => (x + _pad) + _px * ((z + _pad) + _pz * (y + _pad));

  static bool _outside(int x, int z) => x < -_pad || x >= _sizeX + _pad || z < -_pad || z >= _sizeZ + _pad;

  int _at(int x, int y, int z) {
    if (y < -_pad || y >= _sizeY + _pad) return _air;
    if (_outside(x, z)) return _air;
    return _blocks[_p(x, y, z)];
  }

  bool _opaqueAt(int x, int y, int z) {
    // Past the cube's own layers a real neighbour cube (ring[9]/ring[10])
    // decides; without one the legacy reading stands - solid ground below,
    // open sky above.
    if (y < 0 || y >= _sizeY) {
      final has = (y < 0 ? _hasNy : _hasPy) && !_outside(x, z);
      if (has) return _opaque[_blocks[_p(x, y, z)]];
      return y < 0;
    }
    if (_outside(x, z)) return false;
    return _opaque[_blocks[_p(x, y, z)]];
  }

  // True when this build's ring carried real cubes below/above; without one a
  // missing neighbour keeps its legacy reading (see [_opaqueAt], [_lightUv]).
  bool _hasNy = false, _hasPy = false;

  void _fill(
    Uint8List c,
    Uint8List? nx,
    Uint8List? px,
    Uint8List? nz,
    Uint8List? pz,
    Uint8List? nxnz,
    Uint8List? pxnz,
    Uint8List? nxpz,
    Uint8List? pxpz,
    Uint8List? ny,
    Uint8List? py,
  ) {
    _blocks.fillRange(0, _padVolume, 0);
    _hasNy = ny != null;
    _hasPy = py != null;
    _copyChunk(c, 0, 0, 0);
    _copyChunk(nx, -_sizeX, 0, 0);
    _copyChunk(px, _sizeX, 0, 0);
    _copyChunk(nz, 0, 0, -_sizeZ);
    _copyChunk(pz, 0, 0, _sizeZ);
    _copyChunk(nxnz, -_sizeX, 0, -_sizeZ);
    _copyChunk(pxnz, _sizeX, 0, -_sizeZ);
    _copyChunk(nxpz, -_sizeX, 0, _sizeZ);
    _copyChunk(pxpz, _sizeX, 0, _sizeZ);
    _copyChunk(ny, 0, -_sizeY, 0);
    _copyChunk(py, 0, _sizeY, 0);
  }

  /// One whole chunk volume into the padded buffer at the given cell
  /// offset (a missing neighbour stays air).
  void _copyChunk(Uint8List? vol, int ox, int oy, int oz) {
    if (vol == null || vol.length < _chunkVolume) return;
    for (var y = 0; y < _sizeY; y++) {
      for (var z = 0; z < _sizeZ; z++) {
        final dst = _p(ox, oy + y, oz + z);
        _blocks.setRange(dst, dst + _sizeX, vol, ChunkSize.index(0, y, z));
      }
    }
  }

  static const int _sectionHeight = ChunkVisibility.sectionHeight;
  static const int _sectionVolume = _sizeX * _sizeZ * _sectionHeight;

  /// Floods each section's open cells, the chunk's own and not the padding,
  /// one connected group at a time, and joins every pair of faces a group
  /// touches. A section cell is `x | z << 4 | y << 8`.
  ChunkVisibility _connectivity() {
    final masks = Uint16List(ChunkVisibility.sections);
    for (var s = 0; s < ChunkVisibility.sections; s++) {
      final y0 = s * _sectionHeight;
      _seen.fillRange(0, _sectionVolume, 0);
      var mask = 0;
      for (var start = 0; start < _sectionVolume; start++) {
        if (_seen[start] != 0) continue;
        if (_opaque[_blocks[_p(start & 15, y0 + (start >> 8), (start >> 4) & 15)]]) continue;
        _seen[start] = 1;
        _cells[0] = start;
        var head = 0, tail = 1, faces = 0;
        while (head < tail) {
          final i = _cells[head++];
          final x = i & 15, z = (i >> 4) & 15, y = i >> 8;
          if (x == 0) faces |= 1 << ChunkVisibility.negX;
          if (x == 15) faces |= 1 << ChunkVisibility.posX;
          if (y == 0) faces |= 1 << ChunkVisibility.negY;
          if (y == _sectionHeight - 1) faces |= 1 << ChunkVisibility.posY;
          if (z == 0) faces |= 1 << ChunkVisibility.negZ;
          if (z == 15) faces |= 1 << ChunkVisibility.posZ;
          if (x > 0) tail = _reach(i - 1, x - 1, y0 + y, z, tail);
          if (x < 15) tail = _reach(i + 1, x + 1, y0 + y, z, tail);
          if (y > 0) tail = _reach(i - 256, x, y0 + y - 1, z, tail);
          if (y < _sectionHeight - 1) tail = _reach(i + 256, x, y0 + y + 1, z, tail);
          if (z > 0) tail = _reach(i - 16, x, y0 + y, z - 1, tail);
          if (z < 15) tail = _reach(i + 16, x, y0 + y, z + 1, tail);
        }
        mask |= ChunkVisibility.pairsOf(faces);
        if (mask == ChunkVisibility.allPairs) break;
      }
      masks[s] = mask;
    }
    return ChunkVisibility(masks);
  }

  // Queues section cell [i], at chunk cell ([x], [y], [z]), when it is open
  // and not yet seen; the queue's new tail.
  int _reach(int i, int x, int y, int z, int tail) {
    if (_seen[i] != 0 || _opaque[_blocks[_p(x, y, z)]]) return tail;
    _seen[i] = 1;
    _cells[tail] = i;
    return tail + 1;
  }

  // Scratch arrays for per-corner smooth light (sky, block R/G/B in 0..1).
  final Float32List _cSky = Float32List(4);
  final Float32List _cR = Float32List(4);
  final Float32List _cG = Float32List(4);
  final Float32List _cB = Float32List(4);

  void _seedEmitter(int cell, int id, int e) {
    _glow[cell] = e;
    final hasPal = id * 4 + 2 < palette.length;
    final pr = hasPal ? palette[id * 4] : 1.0;
    final pg = hasPal ? palette[id * 4 + 1] : 0.82;
    final pb = hasPal ? palette[id * 4 + 2] : 0.55;
    final peak = math.max(pr, math.max(pg, pb));
    final double nr, ng, nb;
    if (peak > 1e-4) {
      // Preserve emitter hue vividly while keeping a subtle 0.16 floor on
      // secondary channels so saturated emitters still illuminate nearby blocks.
      nr = 0.16 + 0.84 * (pr / peak);
      ng = 0.16 + 0.84 * (pg / peak);
      nb = 0.16 + 0.84 * (pb / peak);
    } else {
      nr = 1.0;
      ng = 0.84;
      nb = 0.58;
    }
    _glowR[cell] = (e * nr).round().clamp(1, _maxLight);
    _glowG[cell] = (e * ng).round().clamp(1, _maxLight);
    _glowB[cell] = (e * nb).round().clamp(1, _maxLight);
    _emitters.add(cell);
  }

  void _spreadBlockLights() {
    if (_emitters.isEmpty) return;
    void run(Uint8List buf) {
      var tail = 0;
      for (final c in _emitters) {
        if (buf[c] > 1) _queue[tail++] = c;
      }
      if (tail > 0) _spread(buf, tail);
    }

    run(_glow);
    run(_glowR);
    run(_glowG);
    run(_glowB);
  }

  /// Skylight floods each column from the top (a liquid takes 2), then both
  /// lights spread sideways and down at -1 a step (-2 through a liquid); block
  /// light starts at every emitter's [emission] and colored RGB radiance.
  void _computeLight(int chunkX, int cubeY, int chunkZ) {
    _sky.fillRange(0, _padVolume, 0);
    _glow.fillRange(0, _padVolume, 0);
    _glowR.fillRange(0, _padVolume, 0);
    _glowG.fillRange(0, _padVolume, 0);
    _glowB.fillRange(0, _padVolume, 0);
    _emitters.clear();
    if (!lighting) {
      _sky.fillRange(0, _padVolume, _maxLight);
      return;
    }
    final pc = planetCenter;
    if (pc != null) {
      _computePlanetLight(chunkX, cubeY, chunkZ, pc);
      return;
    }
    var tail = 0;
    // Flutter-side shortcut (the result is identical): every layer above the
    // highest non-air cell of the padded volume - real cubes above included - is
    // open sky with open-sky neighbours, so it is filled with 15 at once and
    // neither the column pass nor the seeding scan visits it (the test's full
    // seeding still walks all 48 rows).
    const layer = _px * _pz;
    var topY = _py - 1;
    if (!fullSkySeed) {
      while (topY >= 0) {
        final start = topY * layer;
        var any = false;
        for (var i = start; i < start + layer; i++) {
          if (_blocks[i] != _air) {
            any = true;
            break;
          }
        }
        if (any) break;
        topY--;
      }
      if (topY < _py - 1) _sky.fillRange((topY + 1) * layer, _padVolume, _maxLight);
    }
    final surfY = topY - _pad; // the surface as a coordinate, for the loops below
    for (var z = -_pad; z < _sizeZ + _pad; z++) {
      for (var x = -_pad; x < _sizeX + _pad; x++) {
        var level = _maxLight;
        for (var y = surfY; y >= -_pad; y--) {
          final cell = _p(x, y, z);
          final id = _blocks[cell];
          if (id != _air) {
            final e = id < emission.length ? emission[id] : 0;
            if (e > 0) _seedEmitter(cell, id, e);
            if (_opaque[id]) {
              level = 0;
              continue;
            }
            if (shape[id] == _shapeLiquid) level = math.max(0, level - 2);
          }
          _sky[cell] = level;
          if (fullSkySeed && level > 1) _queue[tail++] = cell;
        }
      }
    }
    if (!fullSkySeed) {
      // Only a cell with a darker side neighbour can hand light
      // sideways (the column pass already settled the vertical): full sky beside
      // full sky is the common case over the 48x48 columns and would spread
      // nothing, so it stays out of the queue.
      const hi = _sizeX + _pad - 1, hiZ = _sizeZ + _pad - 1;
      for (var y = -_pad; y <= surfY; y++) {
        for (var z = -_pad; z <= hiZ; z++) {
          var cell = _p(-_pad, y, z);
          for (var x = -_pad; x <= hi; x++, cell++) {
            final level = _sky[cell];
            if (level <= 1) continue;
            final need = level - 1;
            if ((x > -_pad && _sky[cell - 1] < need) ||
                (x < hi && _sky[cell + 1] < need) ||
                (z > -_pad && _sky[cell - _px] < need) ||
                (z < hiZ && _sky[cell + _px] < need)) {
              _queue[tail++] = cell;
            }
          }
        }
      }
    }
    _spread(_sky, tail);
    _spreadBlockLights();
  }

  /// Radial six-face skylight for cubic planets and moons centred at [pc]:
  /// casts skylight inward from whichever outward face(s) (`±X`, `±Y`, `±Z`)
  /// this chunk sits on so the bottom (`-Y`) and side faces receive full
  /// natural skylight instead of falling into permanent shadow under the core.
  void _computePlanetLight(int chunkX, int cubeY, int chunkZ, IVec3 pc) {
    const hiX = _sizeX + _pad - 1;
    const hiY = _sizeY + _pad - 1;
    const hiZ = _sizeZ + _pad - 1;

    // 1. Collect all block light emitters in the padded volume.
    for (var cell = 0; cell < _padVolume; cell++) {
      final id = _blocks[cell];
      if (id == _air) continue;
      final e = id < emission.length ? emission[id] : 0;
      if (e > 0) _seedEmitter(cell, id, e);
    }

    // 2. Determine outward sky direction(s) for this chunk (including corner/edge
    //    bands within 24 blocks of the dominant axis so cube edges blend cleanly).
    final dx = chunkX * _sizeX + (_sizeX >> 1) - pc.x;
    final dy = cubeY * _sizeY + (_sizeY >> 1) - pc.y;
    final dz = chunkZ * _sizeZ + (_sizeZ >> 1) - pc.z;
    final m = math.max(dx.abs(), math.max(dy.abs(), dz.abs()));
    final margin = math.max(0, m - 24);

    void castRay(int x0, int y0, int z0, int stepX, int stepY, int stepZ, int count) {
      var x = x0, y = y0, z = z0;
      var level = _maxLight;
      for (var i = 0; i < count; i++, x += stepX, y += stepY, z += stepZ) {
        final cell = _p(x, y, z);
        final id = _blocks[cell];
        if (id != _air) {
          if (_opaque[id]) {
            level = 0;
            continue;
          }
          if (shape[id] == _shapeLiquid) level = math.max(0, level - 2);
        }
        if (level > _sky[cell]) _sky[cell] = level;
      }
    }

    var castAny = false;
    if (dy >= margin) {
      castAny = true;
      for (var z = -_pad; z <= hiZ; z++) {
        for (var x = -_pad; x <= hiX; x++) {
          castRay(x, hiY, z, 0, -1, 0, _py);
        }
      }
    }
    if (-dy >= margin && dy < 0) {
      castAny = true;
      for (var z = -_pad; z <= hiZ; z++) {
        for (var x = -_pad; x <= hiX; x++) {
          castRay(x, -_pad, z, 0, 1, 0, _py);
        }
      }
    }
    if (dx >= margin && dx > 0) {
      castAny = true;
      for (var y = -_pad; y <= hiY; y++) {
        for (var z = -_pad; z <= hiZ; z++) {
          castRay(hiX, y, z, -1, 0, 0, _px);
        }
      }
    }
    if (-dx >= margin && dx < 0) {
      castAny = true;
      for (var y = -_pad; y <= hiY; y++) {
        for (var z = -_pad; z <= hiZ; z++) {
          castRay(-_pad, y, z, 1, 0, 0, _px);
        }
      }
    }
    if (dz >= margin && dz > 0) {
      castAny = true;
      for (var y = -_pad; y <= hiY; y++) {
        for (var x = -_pad; x <= hiX; x++) {
          castRay(x, y, hiZ, 0, 0, -1, _pz);
        }
      }
    }
    if (-dz >= margin && dz < 0) {
      castAny = true;
      for (var y = -_pad; y <= hiY; y++) {
        for (var x = -_pad; x <= hiX; x++) {
          castRay(x, y, -_pad, 0, 0, 1, _pz);
        }
      }
    }
    if (!castAny) {
      // Fallback at exact planet center: standard top-down ray.
      for (var z = -_pad; z <= hiZ; z++) {
        for (var x = -_pad; x <= hiX; x++) {
          castRay(x, hiY, z, 0, -1, 0, _py);
        }
      }
    }

    // 3. Seed 6-neighbor skylight BFS for any lit cell beside a darker neighbour.
    var tail = 0;
    const strideY = _px * _pz;
    for (var y = -_pad; y <= hiY; y++) {
      for (var z = -_pad; z <= hiZ; z++) {
        var cell = _p(-_pad, y, z);
        for (var x = -_pad; x <= hiX; x++, cell++) {
          final level = _sky[cell];
          if (level <= 1) continue;
          final need = level - 1;
          if ((x > -_pad && _sky[cell - 1] < need) ||
              (x < hiX && _sky[cell + 1] < need) ||
              (z > -_pad && _sky[cell - _px] < need) ||
              (z < hiZ && _sky[cell + _px] < need) ||
              (y > -_pad && _sky[cell - strideY] < need) ||
              (y < hiY && _sky[cell + strideY] < need)) {
            if (tail < _queue.length) _queue[tail++] = cell;
          }
        }
      }
    }
    _spread(_sky, tail);
    _spreadBlockLights();
  }

  void _spread(Uint8List light, int tail) {
    for (var head = 0; head < tail; head++) {
      final cell = _queue[head];
      final level = light[cell];
      if (level <= 1) continue;
      final row = cell ~/ (_px * _pz);
      final y = row - _pad;
      final rest = cell - row * _px * _pz;
      final z = rest ~/ _px - _pad;
      final x = rest % _px - _pad;
      for (var f = 0; f < 6; f++) {
        final nx = x + _faceOffsets[f * 3], ny = y + _faceOffsets[f * 3 + 1], nz = z + _faceOffsets[f * 3 + 2];
        if (ny < -_pad || ny >= _sizeY + _pad || _outside(nx, nz)) continue;
        final n = _p(nx, ny, nz);
        final nid = _blocks[n];
        if (_opaque[nid]) continue;
        final drop = shape[nid] == _shapeLiquid ? 2 : 1;
        if (light[n] >= level - drop) continue;
        light[n] = level - drop;
        if (tail < _queue.length) _queue[tail++] = n;
      }
    }
  }

  /// The light of the cell a face points into, as the shader reads it, into
  /// [_ls] (sky), [_lb] (block), [_lbr]/[_lbg]/[_lbb] (colored block RGB) in 0..1,
  /// and as integer levels 0..15 into [_lsi] and [_lbi]. Above the volume is open sky.
  void _lightUv(int x, int y, int z) {
    // Past the cube's own layers a real neighbour cube (ring[9]/ring[10])
    // carries its light across the seam; without one the legacy reading
    // stands - open sky above, dark below.
    int ri = 0, gi = 0, bi = 0;
    if (y >= _sizeY || y < 0) {
      final has = (y < 0 ? _hasNy : _hasPy) && !_outside(x, z) && y >= -_pad && y < _sizeY + _pad;
      if (!has) {
        _lsi = (y >= _sizeY || planetCenter != null) ? _maxLight : 0;
        _lbi = 0;
      } else {
        final c = _p(x, y, z);
        _lsi = _sky[c];
        _lbi = _glow[c];
        ri = _glowR[c];
        gi = _glowG[c];
        bi = _glowB[c];
      }
    } else if (_outside(x, z)) {
      _lsi = _maxLight;
      _lbi = 0;
    } else {
      final c = _p(x, y, z);
      _lsi = _sky[c];
      _lbi = _glow[c];
      ri = _glowR[c];
      gi = _glowG[c];
      bi = _glowB[c];
    }
    _ls = _lsi / _maxLight;
    _lb = _lbi / _maxLight;
    _lbr = ri / _maxLight;
    _lbg = gi / _maxLight;
    _lbb = bi / _maxLight;
  }

  /// Reads raw `(sky, r, g, b)` levels `0..15` at padded cell ([x], [y], [z]).
  (int, int, int, int) _sampleCellLight(int x, int y, int z) {
    if (y >= _sizeY || y < 0) {
      final has = (y < 0 ? _hasNy : _hasPy) && !_outside(x, z) && y >= -_pad && y < _sizeY + _pad;
      if (!has) return ((y >= _sizeY || planetCenter != null) ? _maxLight : 0, 0, 0, 0);
      final c = _p(x, y, z);
      return (_sky[c], _glowR[c], _glowG[c], _glowB[c]);
    }
    if (_outside(x, z)) return (_maxLight, 0, 0, 0);
    final c = _p(x, y, z);
    return (_sky[c], _glowR[c], _glowG[c], _glowB[c]);
  }

  /// Averages `(sky, r, g, b)` across the up-to-4 unoccluded cells meeting face
  /// corner [cornerIndex] at face-front cell ([ax], [ay], [az]), storing the
  /// normalized 0..1 result into `_cSky`/`_cR`/`_cG`/`_cB[cornerIndex]`.
  void _sampleSmoothCorner(
    int cornerIndex,
    int ax,
    int ay,
    int az,
    int s1x,
    int s1y,
    int s1z,
    int s2x,
    int s2y,
    int s2z,
    int crx,
    int cry,
    int crz,
    int s1Opaque,
    int s2Opaque,
    int crOpaque,
  ) {
    var (ss, sr, sg, sb) = _sampleCellLight(ax, ay, az);
    var count = 1;
    if (s1Opaque == 0) {
      final (s, r, g, b) = _sampleCellLight(s1x, s1y, s1z);
      ss += s;
      sr += r;
      sg += g;
      sb += b;
      count++;
    }
    if (s2Opaque == 0) {
      final (s, r, g, b) = _sampleCellLight(s2x, s2y, s2z);
      ss += s;
      sr += r;
      sg += g;
      sb += b;
      count++;
    }
    if (crOpaque == 0 && (s1Opaque == 0 || s2Opaque == 0)) {
      final (s, r, g, b) = _sampleCellLight(crx, cry, crz);
      ss += s;
      sr += r;
      sg += g;
      sb += b;
      count++;
    }
    final inv = 1.0 / (count * _maxLight);
    _cSky[cornerIndex] = ss * inv;
    _cR[cornerIndex] = sr * inv;
    _cG[cornerIndex] = sg * inv;
    _cB[cornerIndex] = sb * inv;
  }

  static int _u32(int v) => v & 0xFFFFFFFF;

  /// The colour variation of the block at world cell ([x], [y], [z]), a factor
  /// in 0.93..1.07: a hash of the cell in 32-bit unsigned arithmetic, so a
  /// shader reproduces it exactly (voxel_scene's `terrain.frag` ports it).
  /// The mesher bakes it into [ChunkMeshResult.glow] only.
  static double voxelTint(int x, int y, int z) {
    var h = _u32(x * 73856093) ^ _u32(y * 19349663) ^ _u32(z * 83492791);
    h ^= h >> 13;
    h = _u32(h * 0x5bd1e995);
    h ^= h >> 15;
    return 0.93 + (h % 1000) / 1000.0 * 0.14;
  }

  static int _ao(int side1, int side2, int corner) {
    if (side1 == 1 && side2 == 1) return 0;
    return 3 - (side1 + side2 + corner);
  }

  /// Whether faces of direction [f] keyed [key] may merge along [axis]: the AO
  /// of two corners that differ only along it must be equal, and a lowered
  /// liquid top never stacks up the y axis.
  static bool _mergesAlong(int f, int key, int axis, int other) {
    if (axis == 1 && (key & _keyLowered) != 0) return false;
    final k = f * 12;
    for (var i = 0; i < 4; i++) {
      for (var j = i + 1; j < 4; j++) {
        if (_faceVerts[k + i * 3 + axis] == _faceVerts[k + j * 3 + axis]) continue;
        if (_faceVerts[k + i * 3 + other] != _faceVerts[k + j * 3 + other]) continue;
        if (((key >> (16 + 2 * i)) & 3) != ((key >> (16 + 2 * j)) & 3)) return false;
      }
    }
    return true;
  }

  // Smooth-split faces deferred per direction `f = 0..5` so all cube faces emit
  // in canonical `+Y, -Y, +X, -X, +Z, -Z` order alongside merged quads.
  final List<List<_SmoothFace>> _smoothFaces = List.generate(6, (_) => <_SmoothFace>[]);

  void _emitSmoothFace(_SmoothFace sf, _Surface solid, _Surface liquid) {
    final target = sf.toLiquid ? liquid : solid;
    final f = sf.f;
    final id = sf.id;
    final topFace = sf.topFace;
    final tint = _faceTintFor(f, topFace);
    final tile = _tileIndex(id, f, topFace);
    final textured = tile != atlasNullTile;
    final wr = textured ? 1.0 : palette[id * 4],
        wg = textured ? 1.0 : palette[id * 4 + 1],
        wb = textured ? 1.0 : palette[id * 4 + 2],
        ba = palette[id * 4 + 3];
    final k = f * 12;
    final oxf = _faceOffsets[f * 3].toDouble(),
        oyf = _faceOffsets[f * 3 + 1].toDouble(),
        ozf = _faceOffsets[f * 3 + 2].toDouble();
    final u = _uAxis[f], v = _vAxis[f];
    final isSide = f != topFace && f != (topFace ^ 1);
    final upAxis = _normalAxis[topFace];
    final upPositive = (topFace & 1) == 0;
    final swapUv = isSide && u == upAxis;
    final vFlip = isSide && upPositive;
    final sy = sf.lowered ? liquidTop : 1.0;
    final first = target.vertexCount;
    for (var i = 0; i < 4; i++) {
      final t = tint * _aoFactor[sf.ao(i)];
      final cu = swapUv ? _faceVerts[k + i * 3 + v] : _faceVerts[k + i * 3 + u];
      final cv = swapUv ? _faceVerts[k + i * 3 + u] : _faceVerts[k + i * 3 + v];
      target.vertex(
        sf.x + _faceVerts[k + i * 3].toDouble(),
        sf.y + _faceVerts[k + i * 3 + 1] * sy,
        sf.z + _faceVerts[k + i * 3 + 2].toDouble(),
        oxf,
        oyf,
        ozf,
        wr * t,
        wg * t,
        wb * t,
        ba,
        sf.ls,
        sf.lb,
        tileWord: atlasUvWord(tile, cu, cv, vFlip: vFlip),
        tileIndex: tile,
        smoothSky: sf.sSky[i],
        blockR: sf.sR[i],
        blockG: sf.sG[i],
        blockB: sf.sB[i],
      );
    }
    final aoSum02 = sf.ao(0) + sf.ao(2);
    final aoSum13 = sf.ao(1) + sf.ao(3);
    final bool flip;
    if (aoSum02 != aoSum13) {
      flip = aoSum02 < aoSum13;
    } else {
      final l02 = sf.sSky[0] + sf.sSky[2] + sf.sR[0] + sf.sR[2] + sf.sG[0] + sf.sG[2] + sf.sB[0] + sf.sB[2];
      final l13 = sf.sSky[1] + sf.sSky[3] + sf.sR[1] + sf.sR[3] + sf.sG[1] + sf.sG[3] + sf.sB[1] + sf.sB[3];
      flip = l02 < l13;
    }
    target.quadIndices(first, flip);
  }

  /// Merges the faces waiting in [_faces] into quads on [solid] and [liquid],
  /// greedily in each slice: as wide as the row allows along u, then as tall as
  /// whole rows allow along v. Leaves [_faces] empty.
  void _merge(_Surface solid, _Surface liquid) {
    final cell = Int32List(3), extent = Int32List(3);
    for (var f = 0; f < 6; f++) {
      final faces = _faces[f];
      final n = _normalAxis[f], u = _uAxis[f], v = _vAxis[f];
      final nu = _axisSize[u], nv = _axisSize[v];
      final su = _axisStride[u], sv = _axisStride[v], sn = _axisStride[n];
      for (var w = 0; w < _axisSize[n]; w++) {
        for (var b = 0; b < nv; b++) {
          for (var a = 0; a < nu; a++) {
            final at = w * sn + b * sv + a * su;
            final key = faces[at];
            if (key == 0) continue;
            var width = 1;
            if (_mergesAlong(f, key, u, v)) {
              while (a + width < nu && faces[at + width * su] == key) {
                width++;
              }
            }
            var height = 1;
            if (_mergesAlong(f, key, v, u)) {
              grow:
              while (b + height < nv) {
                final row = at + height * sv;
                for (var i = 0; i < width; i++) {
                  if (faces[row + i * su] != key) break grow;
                }
                height++;
              }
            }
            for (var j = 0; j < height; j++) {
              for (var i = 0; i < width; i++) {
                faces[at + j * sv + i * su] = 0;
              }
            }
            cell[n] = w;
            cell[u] = a;
            cell[v] = b;
            extent[n] = 1;
            extent[u] = width;
            extent[v] = height;
            _mergedQuad((key & _keyLiquid) != 0 ? liquid : solid, f, key, cell, extent);
          }
        }
      }
      final deferred = _smoothFaces[f];
      for (var i = 0; i < deferred.length; i++) {
        _emitSmoothFace(deferred[i], solid, liquid);
      }
      deferred.clear();
    }
  }

  /// The quad of direction [f] keyed [key] over [extent] cells from [cell]
  /// (x, y, z), coloured and lit as each of its unit faces was.
  void _mergedQuad(_Surface s, int f, int key, Int32List cell, Int32List extent) {
    final id = key & 0xFF;
    final topFace = (key >> 27) & 7;
    final ls = ((key >> 8) & 15) / _maxLight, lb = ((key >> 12) & 15) / _maxLight;
    final top = (key & _keyLowered) != 0 ? liquidTop : 1.0;
    final tint = _faceTintFor(f, topFace);
    // A face whose tile maps samples the atlas for its colour, so multiplying
    // the block's flat tint over it would double the colour: mapped faces go
    // white and let AO and the face shading do all the darkening. An unmapped
    // one keeps its palette colour; alpha carries through either way.
    final tile = _tileIndex(id, f, topFace);
    final textured = tile != atlasNullTile;
    final r = textured ? 1.0 : palette[id * 4],
        g = textured ? 1.0 : palette[id * 4 + 1],
        b = textured ? 1.0 : palette[id * 4 + 2],
        a = palette[id * 4 + 3];
    final nx = _faceOffsets[f * 3].toDouble(),
        ny = _faceOffsets[f * 3 + 1].toDouble(),
        nz = _faceOffsets[f * 3 + 2].toDouble();
    // A lowered top sits `top` above its cell's floor; nothing merges it up y.
    final sx = extent[0].toDouble(), sy = extent[1] - 1 + top, sz = extent[2].toDouble();
    final k = f * 12;
    final u = _uAxis[f], v = _vAxis[f];
    // Orient side-face textures upright relative to this block's planet topFace
    // so grass fringes and bark grain align with whichever cube face is "up".
    final isSide = f != topFace && f != (topFace ^ 1);
    final upAxis = _normalAxis[topFace];
    final upPositive = (topFace & 1) == 0;
    final swapUv = isSide && u == upAxis;
    final vFlip = isSide && upPositive;
    final first = s.vertexCount;
    for (var i = 0; i < 4; i++) {
      final t = tint * _aoFactor[(key >> (16 + 2 * i)) & 3];
      final cu = swapUv ? _faceVerts[k + i * 3 + v] : _faceVerts[k + i * 3 + u];
      final cv = swapUv ? _faceVerts[k + i * 3 + u] : _faceVerts[k + i * 3 + v];
      s.vertex(
        cell[0] + _faceVerts[k + i * 3] * sx,
        cell[1] + _faceVerts[k + i * 3 + 1] * sy,
        cell[2] + _faceVerts[k + i * 3 + 2] * sz,
        nx,
        ny,
        nz,
        r * t,
        g * t,
        b * t,
        a,
        ls,
        lb,
        tileWord: atlasUvWord(
          tile,
          cu,
          cv,
          su: swapUv ? extent[v] : extent[u],
          sv: swapUv ? extent[u] : extent[v],
          vFlip: vFlip,
        ),
        tileIndex: tile,
      );
    }
    final ao0 = (key >> 16) & 3, ao1 = (key >> 18) & 3, ao2 = (key >> 20) & 3, ao3 = (key >> 22) & 3;
    s.quadIndices(first, ao0 + ao2 < ao1 + ao3);
  }

  /// A ladder on cell ([x], [y], [z]): two rails and four rungs lying on the
  /// wall it hangs from — the first opaque horizontal neighbour, -z when it
  /// hangs on nothing. `u` runs along that wall, `v` is the depth out of it,
  /// so one set of boxes serves all four facings.
  ///
  /// The shapes drawn by closures live in methods of their own, out of
  /// [build]'s cell loop: a closure there captures the loop's variables, and
  /// Dart then allocates their context on every cell, whatever its shape.
  void _ladder(_Surface solid, int x, int y, int z, double br, double bg, double bb) {
    final ox = x.toDouble(), oy = y.toDouble(), oz = z.toDouble();
    _lightUv(x, y, z);
    final ls = _ls, lb = _lb;
    final int wall;
    if (_opaqueAt(x - 1, y, z)) {
      wall = 0;
    } else if (_opaqueAt(x + 1, y, z)) {
      wall = 1;
    } else if (_opaqueAt(x, y, z + 1)) {
      wall = 3;
    } else {
      wall = 2;
    }
    void bar(double u0, double v0, double y0, double u1, double v1, double y1, double r, double g, double b) {
      final double ax0, az0, ax1, az1;
      if (wall == 0) {
        ax0 = v0;
        ax1 = v1;
        az0 = u0;
        az1 = u1;
      } else if (wall == 1) {
        ax0 = 1.0 - v1;
        ax1 = 1.0 - v0;
        az0 = u0;
        az1 = u1;
      } else if (wall == 2) {
        ax0 = u0;
        ax1 = u1;
        az0 = v0;
        az1 = v1;
      } else {
        ax0 = u0;
        ax1 = u1;
        az0 = 1.0 - v1;
        az1 = 1.0 - v0;
      }
      _box(solid, ox + ax0, oy + y0, oz + az0, ox + ax1, oy + y1, oz + az1, r, g, b, r, g, b, ls, lb, ls, lb);
    }

    const s0 = 0.1875, s1 = 0.3125, s2 = 0.6875, s3 = 0.8125, rungInset = 0.005;
    bar(s0, 0.0, 0.0, s1, 0.09, 1.0, br, bg, bb);
    bar(s2, 0.0, 0.0, s3, 0.09, 1.0, br, bg, bb);
    // The rungs stand a little proud of the rails, so a ladder reads as a
    // ladder from the side too. They stop 0.005 short of the rails' outer
    // faces: flush ends would share a plane and flicker.
    final rr = br * 0.78, rg = bg * 0.78, rb = bb * 0.78;
    for (var i = 0; i < 4; i++) {
      final ry = 0.125 + i * 0.25;
      bar(s0 + rungInset, 0.02, ry, s3 - rungInset, 0.12, ry + 0.09, rr, rg, rb);
    }
  }

  /// A rail of shape [sh] on cell ([x], [y], [z]): two thin bars over wooden
  /// ties. A straight runs the bars the whole cell; a curve draws the half of
  /// each axis it joins; a slope stacks four steps rising toward its high side
  /// (the cart interpolates the real line, the steps only read as a ramp).
  void _rail(_Surface solid, int x, int y, int z, int id, int sh, List<int> aos, double br, double bg, double bb) {
    const cullSame = true;
    const tr = 0.42, tg = 0.30, tb = 0.17;
    const b0 = 0.1875, b1 = 0.3125, b2 = 0.6875, b3 = 0.8125, ty = 0.0625, by = 0.125;
    void barsZ(double z0, double z1, double yo) {
      _subBox(solid, x, y, z, id, cullSame, aos, b0, yo + ty, z0, b1, yo + by, z1, br, bg, bb);
      _subBox(solid, x, y, z, id, cullSame, aos, b2, yo + ty, z0, b3, yo + by, z1, br, bg, bb);
    }

    void barsX(double x0, double x1, double yo) {
      _subBox(solid, x, y, z, id, cullSame, aos, x0, yo + ty, b0, x1, yo + by, b1, br, bg, bb);
      _subBox(solid, x, y, z, id, cullSame, aos, x0, yo + ty, b2, x1, yo + by, b3, br, bg, bb);
    }

    void tieZ(double zc, double yo) =>
        _subBox(solid, x, y, z, id, cullSame, aos, 0.0625, yo, zc - 0.09375, 0.9375, yo + ty, zc + 0.09375, tr, tg, tb);
    void tieX(double xc, double yo) =>
        _subBox(solid, x, y, z, id, cullSame, aos, xc - 0.09375, yo, 0.0625, xc + 0.09375, yo + ty, 0.9375, tr, tg, tb);
    if (sh == _shapeRailNs) {
      tieZ(0.22, 0);
      tieZ(0.78, 0);
      barsZ(0, 1, 0);
    } else if (sh == _shapeRailEw) {
      tieX(0.22, 0);
      tieX(0.78, 0);
      barsX(0, 1, 0);
    } else if (sh == _shapeRailNe) {
      tieZ(0.22, 0);
      tieX(0.78, 0);
      barsZ(0, 0.5, 0);
      barsX(0.5, 1, 0);
    } else if (sh == _shapeRailNw) {
      tieZ(0.22, 0);
      tieX(0.22, 0);
      barsZ(0, 0.5, 0);
      barsX(0, 0.5, 0);
    } else if (sh == _shapeRailSe) {
      tieZ(0.78, 0);
      tieX(0.78, 0);
      barsZ(0.5, 1, 0);
      barsX(0.5, 1, 0);
    } else if (sh == _shapeRailSw) {
      tieZ(0.78, 0);
      tieX(0.22, 0);
      barsZ(0.5, 1, 0);
      barsX(0, 0.5, 0);
    } else {
      // Four steps of a quarter block; step i spans the quarter nearest the
      // low side + i and sits i/4 higher.
      for (var i = 0; i < 4; i++) {
        final lo = i * 0.25, hi = lo + 0.25, yo = i * 0.25;
        if (sh == _shapeRailSlopeE) {
          tieX(lo + 0.125, yo);
          barsX(lo, hi, yo);
        } else if (sh == _shapeRailSlopeW) {
          tieX(1.0 - lo - 0.125, yo);
          barsX(1.0 - hi, 1.0 - lo, yo);
        } else if (sh == _shapeRailSlopeS) {
          tieZ(lo + 0.125, yo);
          barsZ(lo, hi, yo);
        } else {
          tieZ(1.0 - lo - 0.125, yo);
          barsZ(1.0 - hi, 1.0 - lo, yo);
        }
      }
    }
  }

  /// A fence on cell ([x], [y], [z]): a centre post, then two rails toward
  /// every horizontal neighbour that is a fence or an opaque block. [_at] reads
  /// the padded volume, so a neighbour across the chunk border connects too.
  void _fence(_Surface solid, int x, int y, int z, int id, List<int> aos, double br, double bg, double bb) {
    const cullSame = true;
    const p0 = 0.375, p1 = 0.625, r0 = 0.4375, r1 = 0.5625;
    _subBox(solid, x, y, z, id, cullSame, aos, p0, 0, p0, p1, 1, p1, br, bg, bb);
    bool joins(int dx, int dz) {
      final n = _at(x + dx, y, z + dz);
      return n != _air && (_opaque[n] || shape[n] == _shapeFence);
    }

    void rails(double lx, double lz, double hx, double hz) {
      _subBox(solid, x, y, z, id, cullSame, aos, lx, 0.375, lz, hx, 0.5, hz, br, bg, bb);
      _subBox(solid, x, y, z, id, cullSame, aos, lx, 0.75, lz, hx, 0.875, hz, br, bg, bb);
    }

    if (joins(1, 0)) rails(p1, r0, 1.0, r1);
    if (joins(-1, 0)) rails(0.0, r0, p0, r1);
    if (joins(0, 1)) rails(r0, p1, r1, 1.0);
    if (joins(0, -1)) rails(r0, 0.0, r1, p0);
  }

  /// A flat-shaded axis-aligned box from `lo` to `hi` (chunk-local), one
  /// colour and one light for the top and one of each for the sides.
  void _box(
    _Surface s,
    double lx,
    double ly,
    double lz,
    double hx,
    double hy,
    double hz,
    double tr,
    double tg,
    double tb,
    double sr,
    double sg,
    double sb,
    double topSky,
    double topBlock,
    double sideSky,
    double sideBlock, {
    bool tint = true,
  }) {
    for (var f = 0; f < 6; f++) {
      final k = f * 12;
      final t = tint ? _faceTint[f] : 1.0;
      final r = (f == 0 ? tr : sr) * t, g = (f == 0 ? tg : sg) * t, b = (f == 0 ? tb : sb) * t;
      final ls = f == 0 ? topSky : sideSky, lb = f == 0 ? topBlock : sideBlock;
      final nx = _faceOffsets[f * 3].toDouble(),
          ny = _faceOffsets[f * 3 + 1].toDouble(),
          nz = _faceOffsets[f * 3 + 2].toDouble();
      final first = s.vertexCount;
      for (var i = 0; i < 4; i++) {
        final vx = _faceVerts[k + i * 3] == 0 ? lx : hx;
        final vy = _faceVerts[k + i * 3 + 1] == 0 ? ly : hy;
        final vz = _faceVerts[k + i * 3 + 2] == 0 ? lz : hz;
        s.vertex(vx, vy, vz, nx, ny, nz, r, g, b, 1.0, ls, lb);
      }
      s.quadIndices(first, false);
    }
  }

  /// One box of a sub-block shape, in block-local [0,1] space. A face flush
  /// with the block boundary is culled and lit exactly like a cube face
  /// (neighbour cell, AO corners); an inner face is lit from the cell itself
  /// with no AO.
  void _subBox(
    _Surface s,
    int x,
    int y,
    int z,
    int id,
    bool cullSame,
    List<int> aos,
    double lox,
    double loy,
    double loz,
    double hix,
    double hiy,
    double hiz,
    double br,
    double bg,
    double bb, {
    int skipMask = 0,
  }) {
    for (var f = 0; f < 6; f++) {
      if ((skipMask & (1 << f)) != 0) continue;
      final oxf = _faceOffsets[f * 3], oyf = _faceOffsets[f * 3 + 1], ozf = _faceOffsets[f * 3 + 2];
      final positive = oxf + oyf + ozf > 0;
      final double edge;
      if (oxf != 0) {
        edge = positive ? hix : lox;
      } else if (oyf != 0) {
        edge = positive ? hiy : loy;
      } else {
        edge = positive ? hiz : loz;
      }
      final flush = edge == (positive ? 1.0 : 0.0);
      var ax = x, ay = y, az = z;
      if (flush) {
        ax += oxf;
        ay += oyf;
        az += ozf;
        // Without a real cube below the world simply ends and nothing is drawn
        // underneath it; with one, its data culls like any neighbour.
        if (ay < 0 && !_hasNy) continue;
        final n = _at(ax, ay, az);
        if (n != _air) {
          if (_opaque[n]) continue;
          if (cullSame && n == id) continue;
        }
      }
      final tint = _faceTint[f];
      _lightUv(ax, ay, az);
      final ls = _ls, lb = _lb, lbr = _lbr, lbg = _lbg, lbb = _lbb;
      final k = f * 12;
      var flip = false;
      if (flush) {
        for (var i = 0; i < 4; i++) {
          final sx = _faceVerts[k + i * 3] == 0 ? -1 : 1;
          final sy = _faceVerts[k + i * 3 + 1] == 0 ? -1 : 1;
          final sz = _faceVerts[k + i * 3 + 2] == 0 ? -1 : 1;
          int s1, s2, cr;
          int s1x, s1y, s1z, s2x, s2y, s2z, crx, cry, crz;
          if (oyf != 0) {
            s1x = ax + sx; s1y = ay; s1z = az;
            s2x = ax; s2y = ay; s2z = az + sz;
            crx = ax + sx; cry = ay; crz = az + sz;
          } else if (oxf != 0) {
            s1x = ax; s1y = ay + sy; s1z = az;
            s2x = ax; s2y = ay; s2z = az + sz;
            crx = ax; cry = ay + sy; crz = az + sz;
          } else {
            s1x = ax + sx; s1y = ay; s1z = az;
            s2x = ax; s2y = ay + sy; s2z = az;
            crx = ax + sx; cry = ay + sy; crz = az;
          }
          s1 = _opaqueAt(s1x, s1y, s1z) ? 1 : 0;
          s2 = _opaqueAt(s2x, s2y, s2z) ? 1 : 0;
          cr = _opaqueAt(crx, cry, crz) ? 1 : 0;
          aos[i] = _ao(s1, s2, cr);
          if (aos[i] < 3) _aoVerts++;
          if (smoothLighting) {
            _sampleSmoothCorner(i, ax, ay, az, s1x, s1y, s1z, s2x, s2y, s2z, crx, cry, crz, s1, s2, cr);
          } else {
            _cSky[i] = ls; _cR[i] = lbr; _cG[i] = lbg; _cB[i] = lbb;
          }
        }
        flip = aos[0] + aos[2] < aos[1] + aos[3];
      } else {
        aos[0] = aos[1] = aos[2] = aos[3] = 3;
        for (var i = 0; i < 4; i++) {
          _cSky[i] = ls; _cR[i] = lbr; _cG[i] = lbg; _cB[i] = lbb;
        }
      }
      final first = s.vertexCount;
      for (var i = 0; i < 4; i++) {
        final t = tint * _aoFactor[aos[i]];
        final vx = x + (_faceVerts[k + i * 3] == 0 ? lox : hix);
        final vy = y + (_faceVerts[k + i * 3 + 1] == 0 ? loy : hiy);
        final vz = z + (_faceVerts[k + i * 3 + 2] == 0 ? loz : hiz);
        s.vertex(
          vx,
          vy,
          vz,
          oxf.toDouble(),
          oyf.toDouble(),
          ozf.toDouble(),
          br * t,
          bg * t,
          bb * t,
          1.0,
          ls,
          lb,
          smoothSky: _cSky[i],
          blockR: _cR[i],
          blockG: _cG[i],
          blockB: _cB[i],
        );
      }
      s.quadIndices(first, flip);
    }
  }

  /// One coloured quad from four explicit corners, [ls]/[lb] its light. The
  /// plant shapes are not axis-aligned cube faces, so their tile comes in as a
  /// resolved index ([tile], the atlas grid's) and stretches over the whole
  /// quad; the default reads the white null tile and leaves it flat-coloured.
  void _quad(
    _Surface s,
    List<double> a,
    List<double> b,
    List<double> c,
    List<double> d,
    double nx,
    double ny,
    double nz,
    double r1,
    double g1,
    double b1,
    double r2,
    double g2,
    double b2,
    double ls,
    double lb, {
    int tile = atlasNullTile,
  }) {
    final first = s.vertexCount;
    // Plant quads are vertical and single-block: the corner order puts v = 1 at
    // the top, so the same side-face flip as cube faces stands them upright.
    void put(List<double> q, double r, double g, double b, int cu, int cv) =>
        s.vertex(q[0], q[1], q[2], nx, ny, nz, r, g, b, 1, ls, lb,
            tileWord: atlasUvWord(tile, cu, cv, vFlip: true),
            tileIndex: tile,
            smoothSky: ls,
            blockR: _lbr,
            blockG: _lbg,
            blockB: _lbb);
    put(a, r1, g1, b1, 0, 0);
    put(b, r2, g2, b2, 0, 1);
    put(c, r2, g2, b2, 1, 1);
    put(d, r1, g1, b1, 1, 0);
    s.quadIndices(first, false);
  }

  /// The ten neighbours of a cube meshed alone: `[chunk, ...noNeighbours]`.
  /// Every cell past its border reads as air.
  static const List<Uint8List?> noNeighbours = [
    null, null, null, null, null, null, null, null, // horizontal
    null, null, // below, above
  ];

  /// Meshes cube ([chunkX], [cubeY], [chunkZ]). [ring] is the cube volume and its 
  /// neighbours in [ChunkStreamer.ring] order (c, nx, px, nz, pz, nxnz, pxnz, 
  /// nxpz, pxpz, ny, py); a missing neighbour is null and reads as air.
  ChunkMeshResult build(int chunkX, int cubeY, int chunkZ, List<Uint8List?> ring) => 
      _build(chunkX, cubeY, chunkZ, ring, copy: true);

  /// Meshes cube ([chunkX], [cubeY], [chunkZ]) as [build] does and hands the result to
  /// [use], whose value it returns. That result's arrays are the mesher's own,
  /// valid only inside [use]: read or copy them there. A worker that sends the
  /// mesh away copies it anyway, and so allocates no copy of its own.
  T buildWith<T>(int chunkX, int cubeY, int chunkZ, List<Uint8List?> ring, T Function(ChunkMeshResult result) use) =>
      use(_build(chunkX, cubeY, chunkZ, ring, copy: false));

  // The chunk's light volumes handed out by [buildWith].
  final Uint8List _skyView = Uint8List(_chunkVolume), _blockView = Uint8List(_chunkVolume);

  ChunkMeshResult _build(int chunkX, int cubeY, int chunkZ, List<Uint8List?> ring, {required bool copy}) {
    if (ring.length != 11) throw ArgumentError.value(ring.length, 'ring', 'a cube and its ten neighbours');
    final c = ring[0];
    if (c == null) throw ArgumentError.notNull('ring[0]');
    final watch = Stopwatch()..start();
    _bindBuffers();
    _aoVerts = 0;
    _fill(
        c,
        ring[1],
        ring[2],
        ring[3],
        ring[4],
        ring[5],
        ring[6],
        ring[7],
        ring[8],
        ring[9],
        ring[10],
      );
    final visibility = _connectivity();
    _computeLight(chunkX, cubeY, chunkZ);

    final solid = _solidOut..clear();
    final liquid = _liquidOut..clear();
    final cutout = _cutoutOut..clear();
    final glow = _glowOut..clear(); // strong emitters, drawn unlit
    for (final list in _smoothFaces) {
      list.clear();
    }
    final aos = List<int>.filled(4, 0);

    for (var y = 0; y < _sizeY; y++) {
      for (var z = 0; z < _sizeZ; z++) {
        for (var x = 0; x < _sizeX; x++) {
          final id = _blocks[_p(x, y, z)];
          if (id == _air) continue;
          final sh = shape[id];
          final br = palette[id * 4], bg = palette[id * 4 + 1], bb = palette[id * 4 + 2];
          final ba = palette[id * 4 + 3];
          final ox = x.toDouble(), oy = y.toDouble(), oz = z.toDouble();

          if (sh == _shapeCross || sh == _shapeFlower) {
            // A plant is lit from its own cell, no AO.
            _lightUv(x, y, z);
            final ls = _ls, lb = _lb;
            // A mapped plant tile colours the cross itself; see _mergedQuad.
            final plantTextured = _tileIndex(id, 2) != atlasNullTile;
            final cr = plantTextured ? 1.0 : br,
                cg = plantTextured ? 1.0 : bg,
                cb = plantTextured ? 1.0 : bb;
            final dr = cr * 0.7, dg = cg * 0.7, db = cb * 0.7;
            final jx = ((x * 7 + z * 13 + y) % 5) * 0.06 - 0.12, jz = ((x * 3 + z * 11) % 5) * 0.06 - 0.12;
            if (sh == _shapeCross) {
              const w = 0.28;
              final hgt = 0.55 + ((x + z) % 3) * 0.1;
              final c0x = ox + 0.5 + jx, c0z = oz + 0.5 + jz;
              for (var k = 0; k < 2; k++) {
                final dx = w, dz = k == 0 ? w : -w;
                final a = [c0x - dx, oy, c0z - dz], b = [c0x + dx, oy, c0z + dz];
                final nX = 0.7, nZ = k == 0 ? -0.7 : 0.7;
                _quad(
                  cutout,
                  a,
                  [a[0], a[1] + hgt, a[2]],
                  [b[0], b[1] + hgt, b[2]],
                  b,
                  nX,
                  0,
                  nZ,
                  dr,
                  dg,
                  db,
                  cr,
                  cg,
                  cb,
                  ls,
                  lb,
                  tile: _tileIndex(id, 2),
                );
                _quad(
                  cutout,
                  b,
                  [b[0], b[1] + hgt, b[2]],
                  [a[0], a[1] + hgt, a[2]],
                  a,
                  -nX,
                  0,
                  -nZ,
                  dr,
                  dg,
                  db,
                  cr,
                  cg,
                  cb,
                  ls,
                  lb,
                  tile: _tileIndex(id, 2),
                );
              }
            } else {
              // A stem and a small coloured head.
              const sr = 0.30, sg = 0.55, sb = 0.22;
              final c0x = ox + 0.5 + jx, c0z = oz + 0.5 + jz;
              const d = 0.05;
              _quad(
                cutout,
                [c0x - d, oy, c0z - d],
                [c0x - d, oy + 0.45, c0z - d],
                [c0x + d, oy + 0.45, c0z + d],
                [c0x + d, oy, c0z + d],
                0.7,
                0,
                -0.7,
                sr,
                sg,
                sb,
                sr,
                sg,
                sb,
                ls,
                lb,
                tile: _tileIndex(id, 2),
              );
              _quad(
                cutout,
                [c0x + d, oy, c0z + d],
                [c0x + d, oy + 0.45, c0z + d],
                [c0x - d, oy + 0.45, c0z - d],
                [c0x - d, oy, c0z - d],
                -0.7,
                0,
                0.7,
                sr,
                sg,
                sb,
                sr,
                sg,
                sb,
                ls,
                lb,
                tile: _tileIndex(id, 2),
              );
              _box(
                cutout,
                c0x - 0.14,
                oy + 0.40,
                c0z - 0.14,
                c0x + 0.14,
                oy + 0.62,
                c0z + 0.14,
                cr,
                cg,
                cb,
                cr,
                cg,
                cb,
                ls,
                lb,
                ls,
                lb,
              );
            }
            continue;
          }

          if (sh == _shapeTorch) {
            // Flame on top, stick sides: the flame is full bright (block 15,
            // whatever the cell says), the stick takes the cell's light.
            _lightUv(x, y, z);
            _box(
              solid,
              ox + 0.4,
              oy,
              oz + 0.4,
              ox + 0.6,
              oy + 0.62,
              oz + 0.6,
              br,
              bg,
              bb,
              0.45,
              0.32,
              0.18,
              0.0,
              1.0,
              _ls,
              _lb,
              tint: false,
            );
            continue;
          }

          if (sh == _shapeLadder) {
            _ladder(solid, x, y, z, br, bg, bb);
            continue;
          }

          if (sh == _shapePanelZ || sh == _shapePanelX || sh == _shapeWallTorch) {
            _lightUv(x, y, z);
            final ls = _ls, lb = _lb;
            if (sh == _shapeWallTorch) {
              // Leans on the first opaque horizontal neighbour; full bright by design.
              double lx, ly, lz, hx, hy, hz;
              if (_opaqueAt(x - 1, y, z)) {
                lx = 0.0;
                ly = 0.3;
                lz = 0.4;
                hx = 0.2;
                hy = 0.85;
                hz = 0.6;
              } else if (_opaqueAt(x + 1, y, z)) {
                lx = 0.8;
                ly = 0.3;
                lz = 0.4;
                hx = 1.0;
                hy = 0.85;
                hz = 0.6;
              } else if (_opaqueAt(x, y, z - 1)) {
                lx = 0.4;
                ly = 0.3;
                lz = 0.0;
                hx = 0.6;
                hy = 0.85;
                hz = 0.2;
              } else {
                lx = 0.4;
                ly = 0.3;
                lz = 0.8;
                hx = 0.6;
                hy = 0.85;
                hz = 1.0;
              }
              _box(
                solid,
                ox + lx,
                oy + ly,
                oz + lz,
                ox + hx,
                oy + hy,
                oz + hz,
                br,
                bg,
                bb,
                0.45,
                0.32,
                0.18,
                0.0,
                1.0,
                0.0,
                1.0,
              );
            } else {
              const t = 0.1875;
              if (sh == _shapePanelZ) {
                _box(solid, ox, oy, oz, ox + 1, oy + 1, oz + t, br, bg, bb, br, bg, bb, ls, lb, ls, lb);
              } else {
                _box(solid, ox, oy, oz, ox + t, oy + 1, oz + 1, br, bg, bb, br, bg, bb, ls, lb, ls, lb);
              }
              const kr = 0.85, kg = 0.75, kb = 0.35;
              if (sh == _shapePanelZ) {
                _box(
                  solid,
                  ox + 0.78,
                  oy + 0.45,
                  oz - 0.04,
                  ox + 0.9,
                  oy + 0.57,
                  oz + t + 0.04,
                  kr,
                  kg,
                  kb,
                  kr,
                  kg,
                  kb,
                  ls,
                  lb,
                  ls,
                  lb,
                );
              } else {
                _box(
                  solid,
                  ox - 0.04,
                  oy + 0.45,
                  oz + 0.78,
                  ox + t + 0.04,
                  oy + 0.57,
                  oz + 0.9,
                  kr,
                  kg,
                  kb,
                  kr,
                  kg,
                  kb,
                  ls,
                  lb,
                  ls,
                  lb,
                );
              }
            }
            continue;
          }

          final isRail = sh >= _shapeRailNs && sh <= _shapeRailSlopeW;
          if ((sh >= _shapeSlab && sh <= _shapeStairsW) || sh == _shapeWire || isRail) {
            // Stairs never cull against their own kind: a step's face may sit
            // against a neighbour's empty half.
            final cullSame = sh == _shapeSlab || sh == _shapeFence || isRail;
            if (isRail) {
              _rail(solid, x, y, z, id, sh, aos, br, bg, bb);
            } else if (sh == _shapeSlab) {
              _subBox(solid, x, y, z, id, cullSame, aos, 0, 0, 0, 1, 0.5, 1, br, bg, bb);
            } else if (sh == _shapeWire) {
              // A wire, an eighth of a block lying on the floor.
              _subBox(solid, x, y, z, id, cullSame, aos, 0, 0, 0, 1, 0.125, 1, br, bg, bb);
            } else if (sh == _shapeFence) {
              _fence(solid, x, y, z, id, aos, br, bg, bb);
            } else {
              // Bottom slab plus a top-half back step; the step's bottom face
              // is inside the block.
              _subBox(solid, x, y, z, id, cullSame, aos, 0, 0, 0, 1, 0.5, 1, br, bg, bb);
              double slx, sly, slz, shx, shy, shz;
              if (sh == _shapeStairsN) {
                slx = 0;
                sly = 0.5;
                slz = 0;
                shx = 1;
                shy = 1;
                shz = 0.5;
              } else if (sh == _shapeStairsS) {
                slx = 0;
                sly = 0.5;
                slz = 0.5;
                shx = 1;
                shy = 1;
                shz = 1;
              } else if (sh == _shapeStairsE) {
                slx = 0.5;
                sly = 0.5;
                slz = 0;
                shx = 1;
                shy = 1;
                shz = 1;
              } else {
                slx = 0;
                sly = 0.5;
                slz = 0;
                shx = 0.5;
                shy = 1;
                shz = 1;
              }
              _subBox(solid, x, y, z, id, cullSame, aos, slx, sly, slz, shx, shy, shz, br, bg, bb, skipMask: 1 << 1);
            }
            continue;
          }

          final isLiquid = sh == _shapeLiquid;
          final lowered = isLiquid && _at(x, y + 1, z) != id;
          final toLiquid = isLiquid || ba < 0.99;
          final glows = !toLiquid && id < emission.length && emission[id] >= glowThreshold;
          // A glowing face is drawn unlit, so it keeps the colour variation
          // baked and stays whole; every other face waits in [_faces].
          final wx = x + chunkX * _sizeX;
          final wy = y + cubeY * _sizeY;
          final wz = z + chunkZ * _sizeZ;
          final topFace = _planetTopFace(wx, wy, wz);
          final vary = glows ? voxelTint(wx, wy, wz) : 1.0;
          final keyed =
              id | (lowered ? _keyLowered : 0) | (toLiquid ? _keyLiquid : 0) | _keyPresent | (topFace << 27);
          final at = ChunkSize.index(x, y, z);

          for (var f = 0; f < 6; f++) {
            final oxf = _faceOffsets[f * 3], oyf = _faceOffsets[f * 3 + 1], ozf = _faceOffsets[f * 3 + 2];
            final ax = x + oxf, ay = y + oyf, az = z + ozf;
            final n = _at(ax, ay, az);
            // See the sub-shape loop: only cull the underside when no real
            // cube below says otherwise.
            if (ay < 0 && !_hasNy) continue;
            if (n != _air) {
              if (_opaque[n]) continue;
              if (n == id) continue; // water-water, glass-glass
              if (isLiquid && shape[n] == _shapeLiquid) continue;
            }
            _lightUv(ax, ay, az);
            final k = f * 12;
            var uniformSmooth = true;
            if (!isLiquid) {
              for (var i = 0; i < 4; i++) {
                final sx = _faceVerts[k + i * 3] == 0 ? -1 : 1;
                final sy = _faceVerts[k + i * 3 + 1] == 0 ? -1 : 1;
                final sz = _faceVerts[k + i * 3 + 2] == 0 ? -1 : 1;
                int s1x, s1y, s1z, s2x, s2y, s2z, crx, cry, crz;
                if (oyf != 0) {
                  s1x = ax + sx; s1y = ay; s1z = az;
                  s2x = ax; s2y = ay; s2z = az + sz;
                  crx = ax + sx; cry = ay; crz = az + sz;
                } else if (oxf != 0) {
                  s1x = ax; s1y = ay + sy; s1z = az;
                  s2x = ax; s2y = ay; s2z = az + sz;
                  crx = ax; cry = ay + sy; crz = az + sz;
                } else {
                  s1x = ax + sx; s1y = ay; s1z = az;
                  s2x = ax; s2y = ay + sy; s2z = az;
                  crx = ax + sx; cry = ay + sy; crz = az;
                }
                final s1 = _opaqueAt(s1x, s1y, s1z) ? 1 : 0;
                final s2 = _opaqueAt(s2x, s2y, s2z) ? 1 : 0;
                final cr = _opaqueAt(crx, cry, crz) ? 1 : 0;
                aos[i] = _ao(s1, s2, cr);
                if (aos[i] < 3) _aoVerts++;
                if (smoothLighting) {
                  _sampleSmoothCorner(i, ax, ay, az, s1x, s1y, s1z, s2x, s2y, s2z, crx, cry, crz, s1, s2, cr);
                  if (_cR[i] > 0.0 || _cG[i] > 0.0 || _cB[i] > 0.0 || (_cSky[i] - _ls).abs() > 1e-4) {
                    uniformSmooth = false;
                  }
                } else {
                  _cSky[i] = _ls; _cR[i] = _lbr; _cG[i] = _lbg; _cB[i] = _lbb;
                  if (_lbi > 0) uniformSmooth = false;
                }
              }
            } else {
              aos[0] = aos[1] = aos[2] = aos[3] = 3;
              for (var i = 0; i < 4; i++) {
                _cSky[i] = _ls; _cR[i] = _lbr; _cG[i] = _lbg; _cB[i] = _lbb;
              }
              if (_lbi > 0) uniformSmooth = false;
            }
            if (!glows) {
              if (uniformSmooth) {
                _faces[f][at] =
                    keyed | _lsi << 8 | _lbi << 12 | aos[0] << 16 | aos[1] << 18 | aos[2] << 20 | aos[3] << 22;
                continue;
              }
              // Face has colored block light or a smooth skylight gradient across
              // corners: defer to _merge so it emits in canonical face order.
              _smoothFaces[f].add(
                _SmoothFace(
                  f: f,
                  x: x,
                  y: y,
                  z: z,
                  id: id,
                  topFace: topFace,
                  lowered: lowered,
                  toLiquid: toLiquid,
                  aoBits: aos[0] | (aos[1] << 2) | (aos[2] << 4) | (aos[3] << 6),
                  ls: _ls,
                  lb: _lb,
                  sSky: Float32List.fromList(_cSky),
                  sR: Float32List.fromList(_cR),
                  sG: Float32List.fromList(_cG),
                  sB: Float32List.fromList(_cB),
                ),
              );
              continue;
            }
            final tint = _faceTintFor(f, topFace);
            // A mapped tile carries the colour here too: see _mergedQuad.
            final glowTile = _tileIndex(id, f, topFace);
            final textured = glowTile != atlasNullTile;
            final wr = textured ? 1.0 : br, wg = textured ? 1.0 : bg, wb = textured ? 1.0 : bb;
            final first = glow.vertexCount;
            final u = _uAxis[f], v = _vAxis[f];
            for (var i = 0; i < 4; i++) {
              final t = tint * _aoFactor[aos[i]] * vary;
              glow.vertex(
                ox + _faceVerts[k + i * 3],
                oy + _faceVerts[k + i * 3 + 1],
                oz + _faceVerts[k + i * 3 + 2],
                oxf.toDouble(),
                oyf.toDouble(),
                ozf.toDouble(),
                wr * t,
                wg * t,
                wb * t,
                ba,
                _ls,
                _lb,
                // Single-block faces only — the glow pass never merges — but
                // side faces need the same upright flip; see atlasUvWord.
                tileWord: atlasUvWord(
                  glowTile,
                  _faceVerts[k + i * 3 + u],
                  _faceVerts[k + i * 3 + v],
                  vFlip: v == 1,
                ),
                tileIndex: glowTile,
              );
            }
            glow.quadIndices(first, aos[0] + aos[2] < aos[1] + aos[3]);
          }
        }
      }
    }
    _merge(solid, liquid);
    // The chunk's own light volumes (no padding), returned with the meshes.
    final skyOut = copy ? Uint8List(_chunkVolume) : _skyView;
    final blockOut = copy ? Uint8List(_chunkVolume) : _blockView;
    for (var y = 0; y < _sizeY; y++) {
      for (var z = 0; z < _sizeZ; z++) {
        final dst = ChunkSize.index(0, y, z), src = _p(0, y, z);
        skyOut.setRange(dst, dst + _sizeX, _sky, src);
        blockOut.setRange(dst, dst + _sizeX, _glow, src);
      }
    }
    watch.stop();
    return ChunkMeshResult(
      solid.toSurface(copy: copy),
      liquid.toSurface(copy: copy),
      cutout.toSurface(copy: copy),
      glow.toSurface(copy: copy),
      sky: skyOut,
      block: blockOut,
      visibility: visibility,
      aoVerts: _aoVerts,
      ms: watch.elapsedMicroseconds / 1000.0,
    );
  }
}

class _SmoothFace {
  _SmoothFace({
    required this.f,
    required this.x,
    required this.y,
    required this.z,
    required this.id,
    required this.topFace,
    required this.lowered,
    required this.toLiquid,
    required this.aoBits,
    required this.ls,
    required this.lb,
    required this.sSky,
    required this.sR,
    required this.sG,
    required this.sB,
  });

  final int f, x, y, z, id, topFace, aoBits;
  final bool lowered, toLiquid;
  final double ls, lb;
  final Float32List sSky, sR, sG, sB;

  int ao(int i) => (aoBits >> (i * 2)) & 3;
}
