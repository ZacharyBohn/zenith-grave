import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:voxel_game/voxel_game.dart';

/// Display mode for [TerrainPreviewViewport].
enum TerrainPreviewMode { surface3D, planet3D, map2D }

/// Flat single-color palette for each biome in the realtime preview.
/// Extreme optimization: 1 flat color per biome + directional hillshading,
/// top-layer only — zero textures, zero underground voxels, zero light BFS.
const Map<String, Color> kBiomePreviewColors = {
  'peaks': Color(0xFF7D8590),
  'tundra': Color(0xFF4F7A54),
  'desert': Color(0xFFE6C87A),
  'swamp': Color(0xFF5A7247),
  'jungle': Color(0xFF2D8A4E),
  'forest': Color(0xFF3E7D44),
  'plains': Color(0xFF6BA84F),
  'beach': Color(0xFFDFCE92),
  'frozen_shore': Color(0xFF8C929A),
  'ocean': Color(0xFF2563A8),
};

/// Human-friendly display labels for biome sliders & legend.
const Map<String, String> kBiomeLabels = {
  'peaks': 'Alpine Peaks',
  'tundra': 'Tundra',
  'desert': 'Desert',
  'swamp': 'Swamp',
  'jungle': 'Jungle',
  'forest': 'Forest',
  'plains': 'Plains',
};

/// Pre-sampled height & biome field of one cubic planet face, computed directly
/// from [SpecGenerator.planetColumnAt] so the realtime preview is 100% WYSIWYG.
class TerrainPreviewSample {
  TerrainPreviewSample._({
    required this.grid,
    required this.elevations,
    required this.colors,
    required this.isWater,
    required this.minElev,
    required this.maxElev,
    required this.seaOffset,
    required this.halfBlocks,
    required this.waterCount,
    required this.biomeCounts,
    required this.sampleMs,
  });

  /// Samples a [grid]×[grid] top-layer heightfield from [generator].
  factory TerrainPreviewSample.fromGenerator(SpecGenerator generator, {int grid = 64}) {
    final sw = Stopwatch()..start();
    final p = generator.spec.planet ?? const PlanetSpec(sideChunks: 8);
    final half = p.halfBlocks;
    final sea = p.seaOffset;
    final total = grid * grid;
    final elevations = Int16List(total);
    final colors = Uint32List(total);
    final isWater = Uint8List(total);
    final biomeCounts = <String, int>{};

    var minE = 1 << 20;
    var maxE = -(1 << 20);
    var waterCount = 0;

    final span = half * 2.0;

    for (var gz = 0; gz < grid; gz++) {
      final colZ = (-half + (gz / (grid - 1)) * span).round();
      final row = gz * grid;
      for (var gx = 0; gx < grid; gx++) {
        final colX = (-half + (gx / (grid - 1)) * span).round();
        final col = generator.planetColumnAt(colX, colZ);
        final idx = row + gx;
        final elev = col.elevation;
        elevations[idx] = elev;
        if (elev < minE) minE = elev;
        if (elev > maxE) maxE = elev;

        if (col.isWater) {
          isWater[idx] = 1;
          waterCount += 1;
          // Slightly deeper blue for deeper ocean basins.
          final depth = (sea! - elev).clamp(1, 24);
          final t = (depth / 24.0).clamp(0.0, 1.0);
          final r = (0x2D * (1 - t) + 0x10 * t).round();
          final g = (0x78 * (1 - t) + 0x35 * t).round();
          final b = (0xC4 * (1 - t) + 0x74 * t).round();
          colors[idx] = (0xFF << 24) | (r << 16) | (g << 8) | b;
          biomeCounts['ocean'] = (biomeCounts['ocean'] ?? 0) + 1;
        } else {
          final bName = col.biomeName;
          final c = kBiomePreviewColors[bName] ?? const Color(0xFF6BA84F);
          colors[idx] = c.toARGB32();
          biomeCounts[bName] = (biomeCounts[bName] ?? 0) + 1;
        }
      }
    }
    sw.stop();
    return TerrainPreviewSample._(
      grid: grid,
      elevations: elevations,
      colors: colors,
      isWater: isWater,
      minElev: minE,
      maxElev: maxE,
      seaOffset: sea,
      halfBlocks: half,
      waterCount: waterCount,
      biomeCounts: biomeCounts,
      sampleMs: sw.elapsedMicroseconds / 1000.0,
    );
  }

  final int grid;
  final Int16List elevations;
  final Uint32List colors;
  final Uint8List isWater;
  final int minElev;
  final int maxElev;
  final int? seaOffset;
  final int halfBlocks;
  final int waterCount;
  final Map<String, int> biomeCounts;
  final double sampleMs;

  double get waterFraction => waterCount / (grid * grid);
}

/// Interactive, GPU-accelerated (`Canvas.drawVertices`), 60 FPS flat-shaded 3D
/// terrain preview widget for the Realtime Terrain Studio.
class TerrainPreviewViewport extends StatefulWidget {
  const TerrainPreviewViewport({
    super.key,
    required this.sample,
    this.mode = TerrainPreviewMode.surface3D,
    this.onModeChanged,
  });

  final TerrainPreviewSample sample;
  final TerrainPreviewMode mode;
  final ValueChanged<TerrainPreviewMode>? onModeChanged;

  @override
  State<TerrainPreviewViewport> createState() => _TerrainPreviewViewportState();
}

class _TerrainPreviewViewportState extends State<TerrainPreviewViewport> {
  double _yaw = 0.65;
  double _pitch = 0.58;
  double _zoom = 1.0;

  @override
  Widget build(BuildContext context) {
    final s = widget.sample;
    final totalCells = s.grid * s.grid;
    final sortedBiomes = s.biomeCounts.entries.toList()..sort((a, b) => b.value.compareTo(a.value));

    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: Container(
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF0A101D), Color(0xFF131D30)],
          ),
          border: Border.all(color: const Color(0x2AFFFFFF)),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Stack(
          children: [
            // Interactive drag-to-orbit / scroll-to-zoom viewport.
            Positioned.fill(
              child: Listener(
                onPointerSignal: (event) {
                  if (event is PointerScrollEvent) {
                    setState(() {
                      _zoom = (_zoom * (event.scrollDelta.dy > 0 ? 0.92 : 1.08)).clamp(0.5, 2.5);
                    });
                  }
                },
                child: GestureDetector(
                  onPanUpdate: (d) {
                    setState(() {
                      _yaw += d.delta.dx * 0.01;
                      _pitch = (_pitch + d.delta.dy * 0.008).clamp(0.18, 1.38);
                    });
                  },
                  child: CustomPaint(
                    painter: _TerrainPreviewPainter(
                      sample: s,
                      mode: widget.mode,
                      yaw: _yaw,
                      pitch: _pitch,
                      zoom: _zoom,
                    ),
                  ),
                ),
              ),
            ),

            // Top-left: view mode switcher.
            Positioned(
              top: 12,
              left: 12,
              child: Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: const Color(0xCC0D1320),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0x28FFFFFF)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _modeButton(TerrainPreviewMode.surface3D, '3D Relief', Icons.terrain),
                    _modeButton(TerrainPreviewMode.planet3D, '3D Cube', Icons.view_in_ar),
                    _modeButton(TerrainPreviewMode.map2D, '2D Map', Icons.map_outlined),
                  ],
                ),
              ),
            ),

            // Top-right: live performance + orbit hint pill.
            Positioned(
              top: 12,
              right: 12,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: const Color(0xCC0D1320),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0x28FFFFFF)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.bolt, size: 14, color: Color(0xFF48BB78)),
                    const SizedBox(width: 4),
                    Text(
                      'LIVE ${s.sampleMs.toStringAsFixed(1)} ms',
                      style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Color(0xFF9AE6B4)),
                    ),
                    const SizedBox(width: 8),
                    const Text(
                      'Drag to orbit • Scroll to zoom',
                      style: TextStyle(fontSize: 11, color: Colors.white60),
                    ),
                  ],
                ),
              ),
            ),

            // Bottom telemetry + live biome distribution bar.
            Positioned(
              left: 12,
              right: 12,
              bottom: 12,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: const Color(0xCC0D1320),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0x28FFFFFF)),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Text(
                          'Elevation: ${s.minElev >= 0 ? '+${s.minElev}' : '${s.minElev}'} to +${s.maxElev} blk',
                          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: Colors.white),
                        ),
                        const SizedBox(width: 12),
                        Text(
                          'Span: ${s.maxElev - s.minElev} blk',
                          style: const TextStyle(fontSize: 11, color: Colors.white70),
                        ),
                        const SizedBox(width: 12),
                        Text(
                          s.seaOffset == null
                              ? 'Dry Planet'
                              : 'Water: ${(s.waterFraction * 100).round()}% (sea ${s.seaOffset! >= 0 ? '+${s.seaOffset}' : '${s.seaOffset}'})',
                          style: const TextStyle(fontSize: 11, color: Color(0xFF90CDF4)),
                        ),
                        const Spacer(),
                        if (widget.mode != TerrainPreviewMode.map2D)
                          InkWell(
                            onTap: () => setState(() {
                              _yaw = 0.65;
                              _pitch = 0.58;
                              _zoom = 1.0;
                            }),
                            child: const Text(
                              'Reset Cam',
                              style: TextStyle(fontSize: 11, color: Colors.white60),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: SizedBox(
                        height: 8,
                        child: Row(
                          children: [
                            for (final e in sortedBiomes)
                              if (e.value > 0)
                                Expanded(
                                  flex: math.max(1, (e.value * 1000) ~/ totalCells),
                                  child: Tooltip(
                                    message:
                                        '${kBiomeLabels[e.key] ?? e.key}: ${(e.value * 100 / totalCells).toStringAsFixed(1)}%',
                                    child: ColoredBox(
                                      color: kBiomePreviewColors[e.key] ?? const Color(0xFF6BA84F),
                                    ),
                                  ),
                                ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _modeButton(TerrainPreviewMode m, String label, IconData icon) {
    final active = widget.mode == m;
    return GestureDetector(
      onTap: () => widget.onModeChanged?.call(m),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: active ? const Color(0xFF38A169) : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: active ? Colors.white : Colors.white70),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                color: active ? Colors.white : Colors.white70,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TerrainPreviewPainter extends CustomPainter {
  _TerrainPreviewPainter({
    required this.sample,
    required this.mode,
    required this.yaw,
    required this.pitch,
    required this.zoom,
  });

  final TerrainPreviewSample sample;
  final TerrainPreviewMode mode;
  final double yaw;
  final double pitch;
  final double zoom;

  @override
  void paint(Canvas canvas, Size size) {
    switch (mode) {
      case TerrainPreviewMode.surface3D:
        _paintSurface3D(canvas, size);
      case TerrainPreviewMode.planet3D:
        _paintPlanet3D(canvas, size);
      case TerrainPreviewMode.map2D:
        _paintMap2D(canvas, size);
    }
  }

  static int _shadeColor(int argb, double light) {
    final l = light.clamp(0.28, 1.18);
    final r = (((argb >> 16) & 0xFF) * l).round().clamp(0, 255);
    final g = (((argb >> 8) & 0xFF) * l).round().clamp(0, 255);
    final b = ((argb & 0xFF) * l).round().clamp(0, 255);
    return (0xFF << 24) | (r << 16) | (g << 8) | b;
  }

  /// GPU-accelerated flat-shaded 3D surface mesh via `Canvas.drawVertices`.
  void _paintSurface3D(Canvas canvas, Size size) {
    final g = sample.grid;
    final cells = g - 1;
    final halfW = size.width * 0.5;
    final halfH = size.height * 0.54;
    final scale = math.min(size.width, size.height) * 0.58 * zoom;

    final cosY = math.cos(yaw), sinY = math.sin(yaw);
    final cosP = math.cos(pitch), sinP = math.sin(pitch);

    // Height exaggeration normalized nicely to the grid span so both subtle
    // hills and massive 96-block mountain ranges read clearly.
    final hScale = 1.0 / math.max(48.0, sample.halfBlocks * 1.15);
    final baseY = (sample.minElev - 10) * hScale;

    // Pre-project all g×g grid vertices once.
    final sx = Float32List(g * g);
    final sy = Float32List(g * g);
    final elev = sample.elevations;
    final water = sample.isWater;
    final sea = sample.seaOffset ?? -9999;

    for (var gz = 0; gz < g; gz++) {
      final nz = (gz / cells) - 0.5;
      final row = gz * g;
      for (var gx = 0; gx < g; gx++) {
        final nx = (gx / cells) - 0.5;
        final idx = row + gx;
        final hBlocks = water[idx] != 0 ? sea : elev[idx];
        final ny = hBlocks * hScale;

        final rx = nx * cosY - nz * sinY;
        final rz = nx * sinY + nz * cosY;
        final py = ny * cosP - rz * sinP;
        final pz = ny * sinP + rz * cosP;
        final persp = 1.75 / (2.35 - pz * 0.65);

        sx[idx] = halfW + rx * scale * persp;
        sy[idx] = halfH - py * scale * persp;
      }
    }

    // Back-to-front iteration order based on camera yaw (zero sorting!).
    final xFwd = sinY < 0;
    final zFwd = cosY < 0;

    final quadCount = cells * cells;
    // 2 triangles = 6 vertices per cell (flat-shaded per cell).
    final positions = Float32List(quadCount * 12);
    final colors = Int32List(quadCount * 6);
    var pCursor = 0;
    var cCursor = 0;

    // Directional sun vector (normalized).
    const lx = -0.55, ly = 0.75, lz = -0.37;

    for (var zi = 0; zi < cells; zi++) {
      final gz = zFwd ? zi : (cells - 1 - zi);
      for (var xi = 0; xi < cells; xi++) {
        final gx = xFwd ? xi : (cells - 1 - xi);
        final i00 = gz * g + gx;
        final i10 = i00 + 1;
        final i01 = i00 + g;
        final i11 = i01 + 1;

        final isW = water[i00] != 0;
        double light;
        if (isW) {
          light = 0.96;
        } else {
          final hL = elev[i00];
          final hR = elev[i10];
          final hD = elev[i01];
          // Surface normal from height gradient.
          final dx = (hL - hR) * 0.32;
          final dz = (hL - hD) * 0.32;
          final invLen = 1.0 / math.sqrt(dx * dx + 1.0 + dz * dz);
          final dot = (dx * lx + ly + dz * lz) * invLen;
          light = 0.38 + math.max(0.0, dot) * 0.78;
        }

        final col = _shadeColor(sample.colors[i00], light);

        // Triangle 1: (00, 10, 11)
        positions[pCursor++] = sx[i00];
        positions[pCursor++] = sy[i00];
        positions[pCursor++] = sx[i10];
        positions[pCursor++] = sy[i10];
        positions[pCursor++] = sx[i11];
        positions[pCursor++] = sy[i11];
        // Triangle 2: (00, 11, 01)
        positions[pCursor++] = sx[i00];
        positions[pCursor++] = sy[i00];
        positions[pCursor++] = sx[i11];
        positions[pCursor++] = sy[i11];
        positions[pCursor++] = sx[i01];
        positions[pCursor++] = sy[i01];

        colors[cCursor++] = col;
        colors[cCursor++] = col;
        colors[cCursor++] = col;
        colors[cCursor++] = col;
        colors[cCursor++] = col;
        colors[cCursor++] = col;
      }
    }

    // Draw cutaway rock skirts on the two front-facing edges so depth/valleys pop!
    _paintSkirt(canvas, sx, sy, g, cells, halfW, halfH, scale, cosY, sinY, cosP, sinP, baseY, xEdge: !xFwd, zEdge: !zFwd);

    final vertices = ui.Vertices.raw(
      ui.VertexMode.triangles,
      positions,
      colors: colors,
    );
    canvas.drawVertices(vertices, ui.BlendMode.srcOver, Paint());
  }

  void _paintSkirt(
    Canvas canvas,
    Float32List sx,
    Float32List sy,
    int g,
    int cells,
    double halfW,
    double halfH,
    double scale,
    double cosY,
    double sinY,
    double cosP,
    double sinP,
    double baseY, {
    required bool xEdge,
    required bool zEdge,
  }) {
    Offset projBase(double nx, double nz) {
      final rx = nx * cosY - nz * sinY;
      final rz = nx * sinY + nz * cosY;
      final py = baseY * cosP - rz * sinP;
      final pz = baseY * sinP + rz * cosP;
      final persp = 1.75 / (2.35 - pz * 0.65);
      return Offset(halfW + rx * scale * persp, halfH - py * scale * persp);
    }

    // Front Z edge skirt.
    final gz = zEdge ? cells : 0;
    final nz = (gz / cells) - 0.5;
    final pathZ = Path();
    for (var gx = 0; gx < g; gx++) {
      final idx = gz * g + gx;
      if (gx == 0) {
        pathZ.moveTo(sx[idx], sy[idx]);
      } else {
        pathZ.lineTo(sx[idx], sy[idx]);
      }
    }
    final bEndZ = projBase(0.5, nz);
    final bStartZ = projBase(-0.5, nz);
    pathZ
      ..lineTo(bEndZ.dx, bEndZ.dy)
      ..lineTo(bStartZ.dx, bStartZ.dy)
      ..close();
    canvas.drawPath(pathZ, Paint()..color = const Color(0xFF2B313D));

    // Front X edge skirt.
    final gx = xEdge ? cells : 0;
    final nx = (gx / cells) - 0.5;
    final pathX = Path();
    for (var z = 0; z < g; z++) {
      final idx = z * g + gx;
      if (z == 0) {
        pathX.moveTo(sx[idx], sy[idx]);
      } else {
        pathX.lineTo(sx[idx], sy[idx]);
      }
    }
    final bEndX = projBase(nx, 0.5);
    final bStartX = projBase(nx, -0.5);
    pathX
      ..lineTo(bEndX.dx, bEndX.dy)
      ..lineTo(bStartX.dx, bStartX.dy)
      ..close();
    canvas.drawPath(pathX, Paint()..color = const Color(0xFF202530));
  }

  /// Rotatable 3D cubic planet showing all visible faces displaced by relief.
  void _paintPlanet3D(Canvas canvas, Size size) {
    final g = sample.grid;
    final step = math.max(1, g ~/ 28); // ~28×28 per face × 3 faces = ~4.7k tris (blazing fast!)
    final halfW = size.width * 0.5;
    final halfH = size.height * 0.52;
    final scale = math.min(size.width, size.height) * 0.34 * zoom;

    final cosY = math.cos(yaw), sinY = math.sin(yaw);
    final cosP = math.cos(pitch), sinP = math.sin(pitch);

    // Camera view direction in planet space (pointing toward viewer).
    final camX = sinY * cosP;
    final camY = sinP;
    final camZ = cosY * cosP;

    final hScale = 0.5 / math.max(40.0, sample.halfBlocks.toDouble());
    final sea = sample.seaOffset ?? -9999;

    // 6 cube faces: (normal, tangentU, tangentV, faceShade).
    const faces = [
      ((0.0, 1.0, 0.0), (1.0, 0.0, 0.0), (0.0, 0.0, 1.0), 1.05),
      ((0.0, -1.0, 0.0), (1.0, 0.0, 0.0), (0.0, 0.0, -1.0), 0.52),
      ((1.0, 0.0, 0.0), (0.0, 1.0, 0.0), (0.0, 0.0, 1.0), 0.86),
      ((-1.0, 0.0, 0.0), (0.0, 1.0, 0.0), (0.0, 0.0, -1.0), 0.64),
      ((0.0, 0.0, 1.0), (1.0, 0.0, 0.0), (0.0, 1.0, 0.0), 0.92),
      ((0.0, 0.0, -1.0), (-1.0, 0.0, 0.0), (0.0, 1.0, 0.0), 0.72),
    ];

    final positionsList = <double>[];
    final colorsList = <int>[];

    Offset proj(double x, double y, double z) {
      final rx = x * cosY - z * sinY;
      final rz = x * sinY + z * cosY;
      final py = y * cosP - rz * sinP;
      final pz = y * sinP + rz * cosP;
      final persp = 2.6 / (3.4 - pz * 0.65);
      return Offset(halfW + rx * scale * persp, halfH - py * scale * persp);
    }

    for (final (n, uAxis, vAxis, faceLight) in faces) {
      // Back-face cull the 3 faces pointing away from camera.
      final dot = n.$1 * camX + n.$2 * camY + n.$3 * camZ;
      if (dot <= -0.08) continue;

      final pts = <Offset>[];
      final cols = <int>[];
      final side = (g - 1) ~/ step + 1;

      for (var vi = 0; vi < side; vi++) {
        final gz = math.min(g - 1, vi * step);
        final v = (gz / (g - 1)) * 2.0 - 1.0;
        for (var uiIdx = 0; uiIdx < side; uiIdx++) {
          final gx = math.min(g - 1, uiIdx * step);
          final u = (gx / (g - 1)) * 2.0 - 1.0;
          final idx = gz * g + gx;
          final hBlk = sample.isWater[idx] != 0 ? sea : sample.elevations[idx];
          final r = 1.0 + hBlk * hScale;
          final px = n.$1 * r + uAxis.$1 * u + vAxis.$1 * v;
          final py = n.$2 * r + uAxis.$2 * u + vAxis.$2 * v;
          final pz = n.$3 * r + uAxis.$3 * u + vAxis.$3 * v;
          pts.add(proj(px, py, pz));
          cols.add(_shadeColor(sample.colors[idx], faceLight));
        }
      }

      for (var vi = 0; vi < side - 1; vi++) {
        for (var uiIdx = 0; uiIdx < side - 1; uiIdx++) {
          final i00 = vi * side + uiIdx;
          final i10 = i00 + 1;
          final i01 = i00 + side;
          final i11 = i01 + 1;
          final c = cols[i00];
          final p00 = pts[i00], p10 = pts[i10], p01 = pts[i01], p11 = pts[i11];
          positionsList
            ..add(p00.dx)
            ..add(p00.dy)
            ..add(p10.dx)
            ..add(p10.dy)
            ..add(p11.dx)
            ..add(p11.dy)
            ..add(p00.dx)
            ..add(p00.dy)
            ..add(p11.dx)
            ..add(p11.dy)
            ..add(p01.dx)
            ..add(p01.dy);
          for (var k = 0; k < 6; k++) {
            colorsList.add(c);
          }
        }
      }
    }

    if (positionsList.isEmpty) return;
    final vertices = ui.Vertices.raw(
      ui.VertexMode.triangles,
      Float32List.fromList(positionsList),
      colors: Int32List.fromList(colorsList),
    );
    canvas.drawVertices(vertices, ui.BlendMode.srcOver, Paint());
  }

  /// Crisp 2D top-down hillshaded biome + contour map via `Canvas.drawVertices`.
  void _paintMap2D(Canvas canvas, Size size) {
    final g = sample.grid;
    final cells = g - 1;
    final pad = 56.0;
    final side = math.max(64.0, math.min(size.width - 32, size.height - pad * 2));
    final ox = (size.width - side) * 0.5;
    final oy = (size.height - side) * 0.5 - 4;
    final step = side / cells;

    final positions = Float32List(cells * cells * 12);
    final colors = Int32List(cells * cells * 6);
    var pCursor = 0;
    var cCursor = 0;
    final elev = sample.elevations;
    final water = sample.isWater;

    for (var gz = 0; gz < cells; gz++) {
      final y0 = oy + gz * step;
      final y1 = y0 + step;
      for (var gx = 0; gx < cells; gx++) {
        final x0 = ox + gx * step;
        final x1 = x0 + step;
        final i00 = gz * g + gx;
        final h = elev[i00];
        double light;
        if (water[i00] != 0) {
          light = 0.96;
        } else {
          final slope = (h - elev[i00 + 1]) + (h - elev[i00 + g]);
          // Subtle elevation contour lines every 8 blocks.
          final contour = (h % 8 == 0) ? -0.07 : 0.0;
          light = (0.88 + slope * 0.07 + contour).clamp(0.45, 1.18);
        }
        final col = _shadeColor(sample.colors[i00], light);

        positions[pCursor++] = x0;
        positions[pCursor++] = y0;
        positions[pCursor++] = x1;
        positions[pCursor++] = y0;
        positions[pCursor++] = x1;
        positions[pCursor++] = y1;
        positions[pCursor++] = x0;
        positions[pCursor++] = y0;
        positions[pCursor++] = x1;
        positions[pCursor++] = y1;
        positions[pCursor++] = x0;
        positions[pCursor++] = y1;

        for (var k = 0; k < 6; k++) {
          colors[cCursor++] = col;
        }
      }
    }

    final vertices = ui.Vertices.raw(ui.VertexMode.triangles, positions, colors: colors);
    canvas.drawVertices(vertices, ui.BlendMode.srcOver, Paint());
    canvas.drawRect(
      Rect.fromLTWH(ox, oy, side, side),
      Paint()
        ..style = PaintingStyle.stroke
        ..color = const Color(0x44FFFFFF)
        ..strokeWidth = 1.5,
    );
  }

  @override
  bool shouldRepaint(_TerrainPreviewPainter old) =>
      old.sample != sample || old.mode != mode || old.yaw != yaw || old.pitch != pitch || old.zoom != zoom;
}
