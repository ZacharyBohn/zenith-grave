import 'dart:math' as math;
import 'dart:typed_data';

import 'package:voxel_engine/core.dart';

import '../spec/spec_generator.dart';

/// Builds downsampled proxy meshes for both chunk-level LoD (`LOD 1` 2× and
/// `LOD 2` 4×) and planet-level LoD (`LOD 3` single merged 6-face planet cube).
///
/// Proxy meshes skip the 3D cave carver and 48³ light BFS entirely, using
/// analytic directional face shading + baked biome colours, and add 1-voxel
/// skirts on chunk LoD borders to hide T-junction cracks against finer rings.
final class LodProxyBuilder {
  const LodProxyBuilder._();

  // Face outward normals (0=+Y, 1=-Y, 2=+X, 3=-X, 4=+Z, 5=-Z) and directional tint.
  static const List<int> _faceOffsets = [0, 1, 0, 0, -1, 0, 1, 0, 0, -1, 0, 0, 0, 0, 1, 0, 0, -1];
  static const List<double> _faceTint = [1.0, 0.55, 0.82, 0.82, 0.70, 0.70];

  // Unit cube quad vertices (CCW looking from outside, matching ChunkMesher).
  static const List<int> _faceVerts = [
    // +Y (0)
    0, 1, 0, 0, 1, 1, 1, 1, 1, 1, 1, 0,
    // -Y (1)
    0, 0, 1, 0, 0, 0, 1, 0, 0, 1, 0, 1,
    // +X (2)
    1, 0, 1, 1, 0, 0, 1, 1, 0, 1, 1, 1,
    // -X (3)
    0, 0, 0, 0, 0, 1, 0, 1, 1, 0, 1, 0,
    // +Z (4)
    0, 0, 1, 1, 0, 1, 1, 1, 1, 0, 1, 1,
    // -Z (5)
    1, 0, 0, 0, 0, 0, 0, 1, 0, 1, 1, 0,
  ];

  /// Builds a downsampled `LOD 1` ([step] = 2, 8³ cells) or `LOD 2` ([step] = 4,
  /// 4³ cells) proxy [MeshSurface] for cubic chunk ([chunkX], [cubeY], [chunkZ])
  /// in chunk-local `[0, 16]³` coordinates.
  ///
  /// Uses surface-only sampling (no 3D caves, no light BFS) and extends outer
  /// face skirts downward by 1 coarse voxel when [skirts] is true so adjacent
  /// LoD rings never show cracks.
  static MeshSurface buildChunkProxy({
    required SpecGenerator generator,
    required VoxelBlockTable table,
    required int chunkX,
    required int cubeY,
    required int chunkZ,
    int step = 2,
    bool skirts = true,
  }) {
    assert(step == 2 || step == 4, 'chunk proxy step must be 2 (LOD 1) or 4 (LOD 2)');
    final n = ChunkSize.sizeX ~/ step;
    final ox = chunkX * ChunkSize.sizeX;
    final oy = cubeY * ChunkSize.sizeY;
    final oz = chunkZ * ChunkSize.sizeZ;

    // Sample a (n + 2)³ grid (1 coarse cell halo on each side) for fast face culling.
    final pad = n + 2;
    final grid = Uint8List(pad * pad * pad);
    final planet = generator.spec.planet;

    // Fast-path: completely outside a planet's bounding box -> empty surface.
    if (planet != null) {
      final bound = planet.halfBlocks + (planet.reliefBlocks ?? 16) + step;
      if (ox > planet.cx + bound ||
          ox + ChunkSize.sizeX - 1 < planet.cx - bound ||
          oy > planet.cy + bound ||
          oy + ChunkSize.sizeY - 1 < planet.cy - bound ||
          oz > planet.cz + bound ||
          oz + ChunkSize.sizeZ - 1 < planet.cz - bound) {
        return _emptySurface;
      }
    }

    var anySolid = false;
    var anyAir = false;
    int idx(int x, int y, int z) => (y * pad + z) * pad + x;

    for (var gy = 0; gy < pad; gy++) {
      final wy = oy + (gy - 1) * step + (step >> 1);
      for (var gz = 0; gz < pad; gz++) {
        final wz = oz + (gz - 1) * step + (step >> 1);
        for (var gx = 0; gx < pad; gx++) {
          final wx = ox + (gx - 1) * step + (step >> 1);
          final id = _sampleSurfaceCell(generator, wx, wy, wz);
          grid[idx(gx, gy, gz)] = id;
          if (gx >= 1 && gx <= n && gy >= 1 && gy <= n && gz >= 1 && gz <= n) {
            if (id != 0) {
              anySolid = true;
            } else {
              anyAir = true;
            }
          }
        }
      }
    }
    if (!anySolid) return _emptySurface;
    if (!anyAir) {
      // Check if halo also has no air (buried solid interior -> 0 visible faces).
      var haloAir = false;
      for (var i = 0; i < grid.length; i++) {
        if (grid[i] == 0) {
          haloAir = true;
          break;
        }
      }
      if (!haloAir) return _emptySurface;
    }

    final pos = <double>[];
    final norm = <double>[];
    final col = <double>[];
    final light = <double>[];
    final indices = <int>[];
    final palette = table.palette;
    final s = step.toDouble();

    for (var gy = 1; gy <= n; gy++) {
      for (var gz = 1; gz <= n; gz++) {
        for (var gx = 1; gx <= n; gx++) {
          final id = grid[idx(gx, gy, gz)];
          if (id == 0) continue;
          final br = palette[id * 4];
          final bg = palette[id * 4 + 1];
          final bb = palette[id * 4 + 2];
          final ba = palette[id * 4 + 3];
          final lx = (gx - 1) * s;
          final ly = (gy - 1) * s;
          final lz = (gz - 1) * s;

          for (var f = 0; f < 6; f++) {
            final fx = _faceOffsets[f * 3];
            final fy = _faceOffsets[f * 3 + 1];
            final fz = _faceOffsets[f * 3 + 2];
            if (grid[idx(gx + fx, gy + fy, gz + fz)] != 0) continue;

            final tint = _faceTint[f];
            final r = br * tint, g = bg * tint, b = bb * tint;
            final first = pos.length ~/ 3;
            final k = f * 12;

            // Optional 1-coarse-voxel skirt on chunk outer boundary faces to
            // seal T-junction cracks against finer adjacent LoD rings.
            final isBorder = skirts &&
                ((gx == 1 || gx == n || gy == 1 || gy == n || gz == 1 || gz == n) && (f == 0 || f == 1));
            final skirtDrop = isBorder ? s * 0.25 : 0.0;

            for (var i = 0; i < 4; i++) {
              pos
                ..add(lx + _faceVerts[k + i * 3] * s)
                ..add(ly + _faceVerts[k + i * 3 + 1] * s - (f == 0 ? 0.0 : skirtDrop))
                ..add(lz + _faceVerts[k + i * 3 + 2] * s);
              norm
                ..add(fx.toDouble())
                ..add(fy.toDouble())
                ..add(fz.toDouble());
              col
                ..add(r)
                ..add(g)
                ..add(b)
                ..add(ba);
              light
                ..add(1.0) // analytic sunlit proxy
                ..add(0.0);
            }
            indices.addAll([first, first + 1, first + 2, first, first + 2, first + 3]);
          }
        }
      }
    }

    if (pos.isEmpty) return _emptySurface;
    return MeshSurface(
      Float32List.fromList(pos),
      Float32List.fromList(norm),
      Float32List.fromList(col),
      Float32List.fromList(light),
      Int32List.fromList(indices),
    );
  }

  /// Builds a single merged `LOD 3` 6-face planet proxy [MeshSurface] centred
  /// at `(0, 0, 0)` (planet-local space) by sampling all six faces on a
  /// `[gridPerFace] × [gridPerFace]` grid with baked surface relief and biome
  /// colours.
  ///
  /// At `gridPerFace = 24`, an entire 800-block planet renders as **1 draw call**
  /// (~3,456 quads / ~13.8k vertices), preserving the exact cubic silhouette
  /// and hills from orbit or across a solar system.
  static MeshSurface buildPlanetProxy({
    required SpecGenerator generator,
    required VoxelBlockTable table,
    int gridPerFace = 24,
  }) {
    final p = generator.spec.planet;
    if (p == null) return _emptySurface;
    assert(gridPerFace >= 4 && gridPerFace <= 64);

    final pos = <double>[];
    final norm = <double>[];
    final col = <double>[];
    final light = <double>[];
    final indices = <int>[];

    for (var f = 0; f < 6; f++) {
      _appendPlanetFace(
        generator: generator,
        table: table,
        face: f,
        gridPerFace: gridPerFace,
        applyStaticFaceTint: true,
        pos: pos,
        norm: norm,
        col: col,
        light: light,
        indices: indices,
      );
    }

    return MeshSurface(
      Float32List.fromList(pos),
      Float32List.fromList(norm),
      Float32List.fromList(col),
      Float32List.fromList(light),
      Int32List.fromList(indices),
    );
  }

  /// Builds six individual per-face `LOD 3` planet proxy [MeshSurface]s in
  /// standard face order (`0:+Y, 1:-Y, 2:+X, 3:-X, 4:+Z, 5:-Z`) without baking
  /// fixed directional face darkening so a renderer can apply live orbital
  /// Sun-direction day/night shading per face in real time.
  static List<MeshSurface> buildPlanetFaceProxies({
    required SpecGenerator generator,
    required VoxelBlockTable table,
    int gridPerFace = 24,
  }) {
    final p = generator.spec.planet;
    if (p == null) return List<MeshSurface>.filled(6, _emptySurface);
    assert(gridPerFace >= 4 && gridPerFace <= 64);

    return List<MeshSurface>.generate(6, (f) {
      final pos = <double>[];
      final norm = <double>[];
      final col = <double>[];
      final light = <double>[];
      final indices = <int>[];
      _appendPlanetFace(
        generator: generator,
        table: table,
        face: f,
        gridPerFace: gridPerFace,
        applyStaticFaceTint: false,
        pos: pos,
        norm: norm,
        col: col,
        light: light,
        indices: indices,
      );
      if (pos.isEmpty) return _emptySurface;
      return MeshSurface(
        Float32List.fromList(pos),
        Float32List.fromList(norm),
        Float32List.fromList(col),
        Float32List.fromList(light),
        Int32List.fromList(indices),
      );
    });
  }

  static void _appendPlanetFace({
    required SpecGenerator generator,
    required VoxelBlockTable table,
    required int face,
    required int gridPerFace,
    required bool applyStaticFaceTint,
    required List<double> pos,
    required List<double> norm,
    required List<double> col,
    required List<double> light,
    required List<int> indices,
  }) {
    final p = generator.spec.planet!;
    final half = p.halfBlocks.toDouble();
    final cellSize = (half * 2.0) / gridPerFace;
    final topId = generator.planetSurfaceBlockId;
    final sideId = generator.planetSubsurfaceBlockId;
    final palette = table.palette;
    final tr = palette[topId * 4], tg = palette[topId * 4 + 1], tb = palette[topId * 4 + 2];
    final sr = palette[sideId * 4], sg = palette[sideId * 4 + 1], sb = palette[sideId * 4 + 2];

    void emitQuad(
      double x0, double y0, double z0,
      double x1, double y1, double z1,
      double x2, double y2, double z2,
      double x3, double y3, double z3,
      double nx, double ny, double nz,
      double r, double g, double b,
    ) {
      final first = pos.length ~/ 3;
      pos.addAll([x0, y0, z0, x1, y1, z1, x2, y2, z2, x3, y3, z3]);
      norm.addAll([nx, ny, nz, nx, ny, nz, nx, ny, nz, nx, ny, nz]);
      col.addAll([r, g, b, 1.0, r, g, b, 1.0, r, g, b, 1.0, r, g, b, 1.0]);
      light.addAll([1.0, 0.0, 1.0, 0.0, 1.0, 0.0, 1.0, 0.0]);
      indices.addAll([first, first + 1, first + 2, first, first + 2, first + 3]);
    }

    final f = face;
    final nx = _faceOffsets[f * 3].toDouble();
    final ny = _faceOffsets[f * 3 + 1].toDouble();
    final nz = _faceOffsets[f * 3 + 2].toDouble();
    final tint = applyStaticFaceTint ? _faceTint[f] : 1.0;
    // Local tangent axes (uAxis, vAxis) matching right-handed outward winding.
    final int uAxis, vAxis;
    final bool flipWinding;
    if (f == 0) {
      uAxis = 0; vAxis = 2; flipWinding = true;
    } else if (f == 1) {
      uAxis = 0; vAxis = 2; flipWinding = false;
    } else if (f == 2) {
      uAxis = 2; vAxis = 1; flipWinding = true;
    } else if (f == 3) {
      uAxis = 2; vAxis = 1; flipWinding = false;
    } else if (f == 4) {
      uAxis = 0; vAxis = 1; flipWinding = false;
    } else {
      uAxis = 0; vAxis = 1; flipWinding = true;
    }
    final nAxis = f ~/ 2 == 0 ? 1 : (f ~/ 2 == 1 ? 0 : 2);
    final sign = (f & 1) == 0 ? 1.0 : -1.0;

    // Sample relief + per-column biome/water colors for this face so the
    // LOD 3 proxy matches full-res chunks seamlessly during orbital crossfade.
    final heights = Float32List(gridPerFace * gridPerFace);
    final cellColors = Float32List(gridPerFace * gridPerFace * 3);
    final sea = p.seaOffset;
    var minH = half;
    for (var iv = 0; iv < gridPerFace; iv++) {
      for (var iu = 0; iu < gridPerFace; iu++) {
        final cu = (-half + (iu + 0.5) * cellSize).round();
        final cv = (-half + (iv + 0.5) * cellSize).round();
        final colData = generator.planetColumnAt(cu, cv);
        final elev = (colData.isWater && sea != null) ? sea.toDouble() : colData.elevation.toDouble();
        final idx = iv * gridPerFace + iu;
        final h = half + elev + 1.0;
        heights[idx] = h;
        if (h < minH) minH = h;
        final bid = colData.topBlockId;
        if (bid > 0 && bid * 4 + 2 < palette.length) {
          cellColors[idx * 3] = palette[bid * 4];
          cellColors[idx * 3 + 1] = palette[bid * 4 + 1];
          cellColors[idx * 3 + 2] = palette[bid * 4 + 2];
        } else {
          cellColors[idx * 3] = tr;
          cellColors[idx * 3 + 1] = tg;
          cellColors[idx * 3 + 2] = tb;
        }
      }
    }

    // Solid opaque inner core face sealing valleys & cube corners so it is
    // impossible to see stars/sky through any seam of the proxy cube.
    final coreR = math.max(1.0, minH - 1.5);
    final c0 = Float64List(3), c1 = Float64List(3), c2 = Float64List(3), c3 = Float64List(3);
    c0[nAxis] = sign * coreR; c0[uAxis] = -coreR; c0[vAxis] = -coreR;
    c1[nAxis] = sign * coreR; c1[uAxis] = coreR; c1[vAxis] = -coreR;
    c2[nAxis] = sign * coreR; c2[uAxis] = coreR; c2[vAxis] = coreR;
    c3[nAxis] = sign * coreR; c3[uAxis] = -coreR; c3[vAxis] = coreR;
    final cr = sr * tint * 0.85, cg = sg * tint * 0.85, cb = sb * tint * 0.85;
    if (flipWinding) {
      emitQuad(
        c0[0], c0[1], c0[2], c3[0], c3[1], c3[2],
        c2[0], c2[1], c2[2], c1[0], c1[1], c1[2],
        nx, ny, nz, cr, cg, cb,
      );
    } else {
      emitQuad(
        c0[0], c0[1], c0[2], c1[0], c1[1], c1[2],
        c2[0], c2[1], c2[2], c3[0], c3[1], c3[2],
        nx, ny, nz, cr, cg, cb,
      );
    }

    void emitDoubleSidedSkirt(
      double uA0, double vA0, double uB0, double vB0, double h0,
      double uA1, double vA1, double uB1, double vB1, double h1,
      double snx, double sny, double snz,
      double wr, double wg, double wb,
    ) {
      final s0 = Float64List(3), s1 = Float64List(3), s2 = Float64List(3), s3 = Float64List(3);
      s0[nAxis] = sign * h0; s0[uAxis] = uA0; s0[vAxis] = vA0;
      s1[nAxis] = sign * h1; s1[uAxis] = uA1; s1[vAxis] = vA1;
      s2[nAxis] = sign * h1; s2[uAxis] = uB1; s2[vAxis] = vB1;
      s3[nAxis] = sign * h0; s3[uAxis] = uB0; s3[vAxis] = vB0;
      emitQuad(
        s0[0], s0[1], s0[2], s1[0], s1[1], s1[2],
        s2[0], s2[1], s2[2], s3[0], s3[1], s3[2],
        snx, sny, snz, wr, wg, wb,
      );
      emitQuad(
        s0[0], s0[1], s0[2], s3[0], s3[1], s3[2],
        s2[0], s2[1], s2[2], s1[0], s1[1], s1[2],
        -snx, -sny, -snz, wr, wg, wb,
      );
    }

    final v0 = Float64List(3), v1 = Float64List(3), v2 = Float64List(3), v3 = Float64List(3);
    final snxU = uAxis == 0 ? 1.0 : 0.0, snyU = uAxis == 1 ? 1.0 : 0.0, snzU = uAxis == 2 ? 1.0 : 0.0;
    final snxV = vAxis == 0 ? 1.0 : 0.0, snyV = vAxis == 1 ? 1.0 : 0.0, snzV = vAxis == 2 ? 1.0 : 0.0;
    final sCore = coreR / half;
    for (var iv = 0; iv < gridPerFace; iv++) {
      final vMin = -half + iv * cellSize;
      final vMax = vMin + cellSize;
      for (var iu = 0; iu < gridPerFace; iu++) {
        final uMin = -half + iu * cellSize;
        final uMax = uMin + cellSize;
        final idx = iv * gridPerFace + iu;
        final h = heights[idx];
        // Radially scale (u, v) by h / half so all 6 faces miter cleanly
        // along the 12 cube diagonals (matching SpecGenerator._generatePlanet)
        // with zero corner notches or overhanging edge lips.
        final sc = h / half;
        final suMin = uMin * sc, suMax = uMax * sc;
        final svMin = vMin * sc, svMax = vMax * sc;
        final crBase = cellColors[idx * 3];
        final cgBase = cellColors[idx * 3 + 1];
        final cbBase = cellColors[idx * 3 + 2];
        // Subtle deterministic per-cell grain (±5.5%) so orbital LOD 3 has
        // natural voxel texture matching 1×1 terrain blocks during crossfade.
        final hHash = ((f * 73856093) ^ (iu * 19349663) ^ (iv * 83492791)) & 0xFF;
        final grain = 0.945 + (hHash / 255.0) * 0.11;
        final r = (crBase * tint * grain).clamp(0.0, 1.0);
        final g = (cgBase * tint * grain).clamp(0.0, 1.0);
        final b = (cbBase * tint * grain).clamp(0.0, 1.0);

        v0[nAxis] = sign * h; v0[uAxis] = suMin; v0[vAxis] = svMin;
        v1[nAxis] = sign * h; v1[uAxis] = suMax; v1[vAxis] = svMin;
        v2[nAxis] = sign * h; v2[uAxis] = suMax; v2[vAxis] = svMax;
        v3[nAxis] = sign * h; v3[uAxis] = suMin; v3[vAxis] = svMax;

        if (flipWinding) {
          emitQuad(
            v0[0], v0[1], v0[2],
            v3[0], v3[1], v3[2],
            v2[0], v2[1], v2[2],
            v1[0], v1[1], v1[2],
            nx, ny, nz, r, g, b,
          );
        } else {
          emitQuad(
            v0[0], v0[1], v0[2],
            v1[0], v1[1], v1[2],
            v2[0], v2[1], v2[2],
            v3[0], v3[1], v3[2],
            nx, ny, nz, r, g, b,
          );
        }

        // Emit watertight step skirts between adjacent cells (connecting each
        // cell's radially mitered edge directly to its neighbour's edge).
        if (iu + 1 < gridPerFace) {
          final nIdx = iv * gridPerFace + iu + 1;
          final nh = heights[nIdx];
          final dh = (h - nh).abs();
          if (dh > 0.01) {
            final nsc = nh / half;
            final useRock = dh > 1.5;
            final hiIdx = h >= nh ? idx : nIdx;
            final wr = (useRock ? sr : cellColors[hiIdx * 3]) * tint * 0.86;
            final wg = (useRock ? sg : cellColors[hiIdx * 3 + 1]) * tint * 0.86;
            final wb = (useRock ? sb : cellColors[hiIdx * 3 + 2]) * tint * 0.86;
            emitDoubleSidedSkirt(
              suMax, svMin, suMax, svMax, h,
              uMax * nsc, vMin * nsc, uMax * nsc, vMax * nsc, nh,
              snxU, snyU, snzU, wr, wg, wb,
            );
          }
        }
        if (iv + 1 < gridPerFace) {
          final nIdx = (iv + 1) * gridPerFace + iu;
          final nh = heights[nIdx];
          final dh = (h - nh).abs();
          if (dh > 0.01) {
            final nsc = nh / half;
            final useRock = dh > 1.5;
            final hiIdx = h >= nh ? idx : nIdx;
            final wr = (useRock ? sr : cellColors[hiIdx * 3]) * tint * 0.86;
            final wg = (useRock ? sg : cellColors[hiIdx * 3 + 1]) * tint * 0.86;
            final wb = (useRock ? sb : cellColors[hiIdx * 3 + 2]) * tint * 0.86;
            emitDoubleSidedSkirt(
              suMin, svMax, suMax, svMax, h,
              uMin * nsc, vMax * nsc, uMax * nsc, vMax * nsc, nh,
              snxV, snyV, snzV, wr, wg, wb,
            );
          }
        }

        // Seal all 4 outer mitered perimeter edges down to coreR along the
        // 45° cube diagonals so edges meet adjacent faces cleanly with zero gap.
        final edgeR = crBase * tint * 0.88, edgeG = cgBase * tint * 0.88, edgeB = cbBase * tint * 0.88;
        if (h > coreR + 0.01) {
          if (iu == 0) {
            emitDoubleSidedSkirt(
              uMin * sCore, vMin * sCore, uMin * sCore, vMax * sCore, coreR,
              suMin, svMin, suMin, svMax, h,
              -snxU, -snyU, -snzU, edgeR, edgeG, edgeB,
            );
          }
          if (iu == gridPerFace - 1) {
            emitDoubleSidedSkirt(
              uMax * sCore, vMin * sCore, uMax * sCore, vMax * sCore, coreR,
              suMax, svMin, suMax, svMax, h,
              snxU, snyU, snzU, edgeR, edgeG, edgeB,
            );
          }
          if (iv == 0) {
            emitDoubleSidedSkirt(
              uMin * sCore, vMin * sCore, uMax * sCore, vMin * sCore, coreR,
              suMin, svMin, suMax, svMin, h,
              -snxV, -snyV, -snzV, edgeR, edgeG, edgeB,
            );
          }
          if (iv == gridPerFace - 1) {
            emitDoubleSidedSkirt(
              uMin * sCore, vMax * sCore, uMax * sCore, vMax * sCore, coreR,
              suMin, svMax, suMax, svMax, h,
              snxV, snyV, snzV, edgeR, edgeG, edgeB,
            );
          }
        }
      }
    }
  }

  /// Fast surface-only block classification at world cell ([wx], [wy], [wz]):
  /// skips 3D caves, ores, and trees so LoD proxy generation is ~10–60× faster.
  static int _sampleSurfaceCell(SpecGenerator g, int wx, int wy, int wz) {
    final p = g.spec.planet;
    if (p != null) {
      final ax = wx - p.cx, ay = wy - p.cy, az = wz - p.cz;
      var dAxis = 0;
      var m = ax.abs();
      if (ay.abs() > m) {
        dAxis = 1;
        m = ay.abs();
      }
      if (az.abs() > m) {
        dAxis = 2;
        m = az.abs();
      }
      final colX = dAxis == 0 ? ay : ax;
      final colZ = dAxis == 2 ? ay : az;
      final col = g.planetColumnAt(colX, colZ);
      final sea = p.seaOffset;
      final elev = (col.isWater && sea != null) ? sea : col.elevation;
      final surfaceR = p.halfBlocks + elev;
      if (m > surfaceR) return 0;
      return m >= surfaceR - 1 ? col.topBlockId : g.planetSubsurfaceBlockId;
    }
    if (wy < 0) return 0;
    final h = g.surfaceHeight(wx, wz);
    if (wy >= h) return 0;
    return wy >= h - 2 ? g.planetSurfaceBlockId : g.planetSubsurfaceBlockId;
  }

  static final MeshSurface _emptySurface = MeshSurface(
    Float32List(0),
    Float32List(0),
    Float32List(0),
    Float32List(0),
    Int32List(0),
  );
}
