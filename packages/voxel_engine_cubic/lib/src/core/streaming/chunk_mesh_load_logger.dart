import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import '../grid/chunk_size.dart';
import '../mesh/chunk_mesher.dart';
import 'chunk_streamer.dart';

/// A single recorded event of a chunk's mesh loading while inside the player's
/// field of view.
class InViewMeshLoadEvent {
  const InViewMeshLoadEvent({
    required this.timestampMs,
    required this.chunk,
    required this.distanceBlocks,
    required this.angleDeg,
    required this.faces,
    required this.meshMs,
    required this.eyeX,
    required this.eyeY,
    required this.eyeZ,
    required this.fwdX,
    required this.fwdY,
    required this.fwdZ,
  });

  final int timestampMs;
  final ChunkPos chunk;
  final double distanceBlocks;
  final double angleDeg;
  final int faces;
  final double meshMs;
  final double eyeX, eyeY, eyeZ;
  final double fwdX, fwdY, fwdZ;

  Map<String, Object?> toJson() => {
        't_ms': timestampMs,
        'chunk': [chunk.x, chunk.y, chunk.z],
        'dist_blocks': double.parse(distanceBlocks.toStringAsFixed(2)),
        'dist_chunks': double.parse((distanceBlocks / ChunkSize.sizeX).toStringAsFixed(2)),
        'angle_deg': double.parse(angleDeg.toStringAsFixed(1)),
        'faces': faces,
        'mesh_ms': double.parse(meshMs.toStringAsFixed(3)),
        'eye': [
          double.parse(eyeX.toStringAsFixed(2)),
          double.parse(eyeY.toStringAsFixed(2)),
          double.parse(eyeZ.toStringAsFixed(2)),
        ],
        'fwd': [
          double.parse(fwdX.toStringAsFixed(3)),
          double.parse(fwdY.toStringAsFixed(3)),
          double.parse(fwdZ.toStringAsFixed(3)),
        ],
      };
}

/// Logs whenever a non-empty chunk mesh finishes loading while inside the
/// player's camera view cone, writing structured JSONL records to [logFile]
/// (if provided) for post-session optimization analysis.
class ChunkMeshLoadLogger {
  ChunkMeshLoadLogger({
    this.logFile,
    this.halfFovDeg = 55.0,
    this.enabled = true,
  }) : _clock = Stopwatch()..start();

  /// Optional JSONL file to append events to.
  final File? logFile;

  /// Half of the diagonal/horizontal field-of-view angle in degrees used to
  /// test whether a chunk's bounding sphere intersects the player's view.
  final double halfFovDeg;

  /// Whether logging is active (e.g. disabled during initial loading screen).
  bool enabled;

  final Stopwatch _clock;
  final List<InViewMeshLoadEvent> _events = [];
  IOSink? _sink;

  // Bounding sphere radius of a 16×16×16 chunk: sqrt(8^2 + 8^2 + 8^2) ≈ 13.856.
  static final double _chunkRadius = math.sqrt(
    (ChunkSize.sizeX * 0.5) * (ChunkSize.sizeX * 0.5) +
        (ChunkSize.sizeY * 0.5) * (ChunkSize.sizeY * 0.5) +
        (ChunkSize.sizeZ * 0.5) * (ChunkSize.sizeZ * 0.5),
  );

  // Latest camera state updated each frame.
  double _eyeX = 0, _eyeY = 0, _eyeZ = 0;
  double _fwdX = 0, _fwdY = 0, _fwdZ = -1;
  bool _hasCamera = false;

  /// All in-view mesh load events recorded during this session.
  List<InViewMeshLoadEvent> get events => List.unmodifiable(_events);

  /// Updates the current player camera eye position and normalized forward
  /// look direction. Call once per frame.
  void updateCamera({
    required double eyeX,
    required double eyeY,
    required double eyeZ,
    required double fwdX,
    required double fwdY,
    required double fwdZ,
  }) {
    final len = math.sqrt(fwdX * fwdX + fwdY * fwdY + fwdZ * fwdZ);
    if (len < 1e-6) return;
    _eyeX = eyeX;
    _eyeY = eyeY;
    _eyeZ = eyeZ;
    _fwdX = fwdX / len;
    _fwdY = fwdY / len;
    _fwdZ = fwdZ / len;
    _hasCamera = true;
  }

  /// Tests whether chunk [pos]'s 16×16×16 bounding sphere intersects the
  /// player's current view cone. Returns `(inView, distanceBlocks, angleDeg)`.
  (bool, double, double) testInView(ChunkPos pos) {
    final cx = pos.x * ChunkSize.sizeX + ChunkSize.sizeX * 0.5;
    final cy = pos.y * ChunkSize.sizeY + ChunkSize.sizeY * 0.5;
    final cz = pos.z * ChunkSize.sizeZ + ChunkSize.sizeZ * 0.5;
    final dx = cx - _eyeX;
    final dy = cy - _eyeY;
    final dz = cz - _eyeZ;
    final dist = math.sqrt(dx * dx + dy * dy + dz * dz);
    if (dist <= _chunkRadius) {
      // Camera is inside or touching the chunk's bounding sphere.
      return (true, dist, 0.0);
    }
    final dot = ((dx * _fwdX + dy * _fwdY + dz * _fwdZ) / dist).clamp(-1.0, 1.0);
    final angleRad = math.acos(dot);
    final angleDeg = angleRad * (180.0 / math.pi);
    // Account for the angular radius of the chunk's bounding sphere.
    final angularRadiusDeg = math.asin((_chunkRadius / dist).clamp(0.0, 1.0)) * (180.0 / math.pi);
    final inView = angleDeg <= halfFovDeg + angularRadiusDeg;
    return (inView, dist, angleDeg);
  }

  /// Called when chunk [pos] finishes loading its [surface] mesh.
  /// Records an [InViewMeshLoadEvent] if [enabled], camera state is known,
  /// [surface.faces] > 0, and the chunk is in the player's view.
  void recordMeshLoaded(ChunkPos pos, ChunkMeshResult surface) {
    if (!enabled || !_hasCamera || surface.faces == 0) return;
    final (inView, dist, angleDeg) = testInView(pos);
    if (!inView) return;

    final event = InViewMeshLoadEvent(
      timestampMs: _clock.elapsedMilliseconds,
      chunk: pos,
      distanceBlocks: dist,
      angleDeg: angleDeg,
      faces: surface.faces,
      meshMs: surface.ms,
      eyeX: _eyeX,
      eyeY: _eyeY,
      eyeZ: _eyeZ,
      fwdX: _fwdX,
      fwdY: _fwdY,
      fwdZ: _fwdZ,
    );
    _events.add(event);

    final file = logFile;
    if (file != null) {
      try {
        final sink = _sink ??= _openSink(file);
        sink?.writeln(jsonEncode(event.toJson()));
      } on FileSystemException {
        // Non-fatal.
      }
    }
  }

  IOSink? _openSink(File file) {
    file.parent.createSync(recursive: true);
    return file.openWrite(mode: FileMode.append);
  }

  /// Returns a concise post-session summary map for investigation.
  Map<String, Object?> summary() {
    if (_events.isEmpty) {
      return {'in_view_mesh_loads': 0};
    }
    var minDist = double.infinity;
    var sumDist = 0.0;
    var maxMeshMs = 0.0;
    var sumMeshMs = 0.0;
    for (final e in _events) {
      if (e.distanceBlocks < minDist) minDist = e.distanceBlocks;
      sumDist += e.distanceBlocks;
      if (e.meshMs > maxMeshMs) maxMeshMs = e.meshMs;
      sumMeshMs += e.meshMs;
    }
    return {
      'in_view_mesh_loads': _events.length,
      'min_dist_blocks': double.parse(minDist.toStringAsFixed(2)),
      'avg_dist_blocks': double.parse((sumDist / _events.length).toStringAsFixed(2)),
      'max_mesh_ms': double.parse(maxMeshMs.toStringAsFixed(3)),
      'avg_mesh_ms': double.parse((sumMeshMs / _events.length).toStringAsFixed(3)),
    };
  }

  /// Flushes and closes the log file sink.
  Future<void> close() async {
    final s = _sink;
    _sink = null;
    if (s != null) {
      await s.flush();
      await s.close();
    }
  }
}
