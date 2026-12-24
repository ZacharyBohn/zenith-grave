import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:voxel_engine/core.dart';

class _FakeJobs implements ChunkJobs {
  int generateCalls = 0;
  int meshCalls = 0;

  @override
  Future<Uint8List> generate(int cx, int cy, int cz, [int dimension = 0]) async {
    generateCalls += 1;
    final buf = Uint8List(ChunkSize.volume);
    if (cy == 0) {
      buf[0] = 1; // mixed surface chunk
    }
    return buf;
  }

  @override
  Future<ChunkMeshResult> mesh(int cx, int cy, int cz, List<Uint8List?> ring) async {
    meshCalls += 1;
    final empty = MeshSurface(Float32List(0), Float32List(0), Float32List(0), Float32List(0), Int32List(0));
    final nonEmpty = MeshSurface(
      Float32List.fromList([0, 0, 0, 1, 0, 0, 1, 1, 0, 0, 1, 0]),
      Float32List.fromList([0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1]),
      Float32List.fromList([0, 0, 1, 0, 1, 1, 0, 1]),
      Float32List.fromList([1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1]),
      Int32List.fromList([0, 1, 2, 0, 2, 3]),
    );
    return ChunkMeshResult(
      nonEmpty,
      empty,
      empty,
      empty,
      sky: Uint8List(ChunkSize.volume),
      block: Uint8List(ChunkSize.volume),
      visibility: ChunkVisibility.open,
      ms: 1.25,
    );
  }
}

class _NoOpSink implements ChunkMeshSink {
  final List<ChunkPos> applied = [];
  @override
  void apply(ChunkPos pos, ChunkMeshResult result) => applied.add(pos);
  @override
  void remove(ChunkPos pos) {}
}

void main() {
  group('SurfaceChunkCache', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('voxel_cache_test_');
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test('stores allAir and uniform chunks in metadata only and mixed chunks on disk', () {
      final cache = SurfaceChunkCache(seed: 42, directory: tempDir);

      final air = Uint8List(ChunkSize.volume);
      final stone = Uint8List(ChunkSize.volume)..fillRange(0, ChunkSize.volume, 7);
      final surface = Uint8List(ChunkSize.volume);
      surface[0] = 2;
      surface[100] = 3;

      cache.put(0, 5, 0, 0, air);
      cache.put(0, -2, 0, 0, stone);
      cache.put(1, 0, 1, 0, surface);
      cache.flushMetadata();

      // Reload from disk in a fresh cache instance.
      final reloaded = SurfaceChunkCache(seed: 42, directory: tempDir);
      expect(reloaded.metadataCount, 3);

      final gotAir = reloaded.get(0, 5, 0, 0);
      expect(gotAir, isNotNull);
      expect(gotAir!.every((b) => b == 0), isTrue);
      expect(reloaded.metaHits, 1);

      final gotStone = reloaded.get(0, -2, 0, 0);
      expect(gotStone, isNotNull);
      expect(gotStone!.every((b) => b == 7), isTrue);
      expect(reloaded.metaHits, 2);

      final gotSurface = reloaded.get(1, 0, 1, 0);
      expect(gotSurface, isNotNull);
      expect(gotSurface![0], 2);
      expect(gotSurface[100], 3);
      expect(reloaded.diskHits, 1);
    });
  });

  group('SurfaceChunkPregenerator', () {
    test('pregenerates surface chunks around player into cache', () async {
      final cache = SurfaceChunkCache(seed: 99);
      final jobs = _FakeJobs();
      final pregen = SurfaceChunkPregenerator(
        cache: cache,
        surfaceHeightAt: (wx, wz) => 8, // surface cy = 0
        extraRadius: 1,
        maxInflight: 16,
      );

      pregen.step(
        center: (x: 0, y: 0, z: 0),
        dimension: 0,
        loadRadius: 0,
        jobs: jobs,
        streamerIdle: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(jobs.generateCalls, greaterThan(0));
      expect(cache.contains(0, 0, 0, 0), isTrue);
    });
  });

  group('ChunkMeshLoadLogger', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('voxel_logger_test_');
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test('logs non-empty meshes in view and ignores behind-camera or empty meshes', () async {
      final logFile = File('${tempDir.path}/session.jsonl');
      final logger = ChunkMeshLoadLogger(logFile: logFile, halfFovDeg: 50.0);
      // Camera at origin looking down +Z.
      logger.updateCamera(eyeX: 0, eyeY: 8, eyeZ: 0, fwdX: 0, fwdY: 0, fwdZ: 1);

      final jobs = _FakeJobs();
      final nonEmpty = await jobs.mesh(0, 0, 2, const []);
      final emptySurf = MeshSurface(Float32List(0), Float32List(0), Float32List(0), Float32List(0), Int32List(0));
      final emptyMesh = ChunkMeshResult(
        emptySurf,
        emptySurf,
        emptySurf,
        emptySurf,
        sky: Uint8List(ChunkSize.volume),
        block: Uint8List(ChunkSize.volume),
        visibility: ChunkVisibility.open,
      );

      // In front of camera (+Z): should be logged.
      logger.recordMeshLoaded((x: 0, y: 0, z: 2), nonEmpty);
      // Behind camera (-Z): should NOT be logged.
      logger.recordMeshLoaded((x: 0, y: 0, z: -3), nonEmpty);
      // In front but empty (0 faces): should NOT be logged.
      logger.recordMeshLoaded((x: 0, y: 0, z: 1), emptyMesh);

      await logger.close();

      expect(logger.events.length, 1);
      expect(logger.events.first.chunk, (x: 0, y: 0, z: 2));
      expect(logger.summary()['in_view_mesh_loads'], 1);

      final lines = logFile.readAsLinesSync();
      expect(lines.length, 1);
      final parsed = jsonDecode(lines.first) as Map<String, Object?>;
      expect(parsed['chunk'], [0, 0, 2]);
      expect(parsed['faces'], 1);
    });
  });

  group('ChunkStreamer cache integration', () {
    test('loads cached chunks synchronously without invoking jobs.generate', () {
      final table = VoxelBlockTable(const [
        VoxelBlockDef(shape: BlockShape.cube, solid: false, opaque: false, r: 0, g: 0, b: 0, a: 0),
        VoxelBlockDef(shape: BlockShape.cube, solid: true, opaque: true, r: 0.5, g: 0.5, b: 0.5),
      ]);
      final sink = _NoOpSink();
      final cache = SurfaceChunkCache(seed: 7);
      final jobs = _FakeJobs();

      // Pre-populate the 11-chunk ring around (0, 0, 0) in cache.
      for (final o in ChunkStreamer.ring) {
        final vol = Uint8List(ChunkSize.volume);
        vol[0] = 1;
        cache.put(o.x, o.y, o.z, 0, vol);
      }

      final streamer = ChunkStreamer(table: table, sink: sink, loadRadius: 0)
        ..jobs = jobs
        ..chunkCacheLookup = cache.get;

      streamer.updateAround((x: 0, y: 0, z: 0));
      streamer.update();

      // All 11 ring chunks came from cache, so 0 generate calls were needed!
      expect(jobs.generateCalls, 0);
      expect(jobs.meshCalls, 1);
    });

    test('empty chunks use 0 bytes and meshed chunks stay loaded until memory pressure', () async {
      final table = VoxelBlockTable(const [
        VoxelBlockDef(shape: BlockShape.cube, solid: false, opaque: false, r: 0, g: 0, b: 0, a: 0),
        VoxelBlockDef(shape: BlockShape.cube, solid: true, opaque: true, r: 0.5, g: 0.5, b: 0.5),
      ]);
      final sink = _NoOpSink();
      final jobs = _FakeJobs();

      // Generous 10 MB memory budget: moving past unloadRadius should NOT unload.
      final streamer = ChunkStreamer(table: table, sink: sink, loadRadius: 0)
        ..jobs = jobs
        ..maxMeshMemoryBytes = 10 * 1024 * 1024;

      // Put an empty air chunk: should use 0 bytes of volume memory.
      streamer.putChunk((x: 99, y: 99, z: 99), Uint8List(ChunkSize.volume));
      expect(streamer.volumeMemoryBytes, 0);

      // Load and mesh chunk (0, 0, 0).
      streamer.updateAround((x: 0, y: 0, z: 0));
      for (var i = 0; i < 4; i++) {
        streamer.update();
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(streamer.hasMeshAt((x: 0, y: 0, z: 0)), isTrue);
      expect(streamer.meshMemoryBytes, greaterThan(0));

      // Move far away (past unloadRadius): with low memory pressure, (0, 0, 0) stays loaded!
      streamer.updateAround((x: 50, y: 0, z: 0));
      expect(streamer.hasMeshAt((x: 0, y: 0, z: 0)), isTrue);

      // Now tighten budget below current usage: (0, 0, 0) is evicted.
      streamer.maxMeshMemoryBytes = 1024;
      streamer.updateAround((x: 51, y: 0, z: 0));
      expect(streamer.hasMeshAt((x: 0, y: 0, z: 0)), isFalse);
    });
  });
}
