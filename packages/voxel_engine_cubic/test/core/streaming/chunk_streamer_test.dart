import 'dart:async';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:voxel_engine/core.dart';

const int _stone = 1;
const int _glass = 2;

final _table = VoxelBlockTable(const [
  VoxelBlockDef(shape: BlockShape.cube, solid: false, opaque: false, r: 0, g: 0, b: 0, a: 0),
  VoxelBlockDef(shape: BlockShape.cube, solid: true, opaque: true, r: 0.5, g: 0.5, b: 0.5),
  VoxelBlockDef(shape: BlockShape.cube, solid: true, opaque: false, r: 0.8, g: 0.9, b: 1.0, a: 0.4),
]);

/// Jobs answered on the calling isolate: stone in a cube's bottom eight
/// layers, air above them.
class _Jobs implements ChunkJobs {
  final List<(int, int, int, int)> generated = [];
  final List<ChunkPos> meshed = [];

  /// The next generate job fails with this, once.
  Object? failNext;

  @override
  Future<Uint8List> generate(int cx, int cy, int cz, [int dimension = 0]) {
    final fail = failNext;
    if (fail != null) {
      failNext = null;
      return Future.error(fail);
    }
    generated.add((cx, cy, cz, dimension));
    return Future.value(Uint8List(ChunkSize.volume)..fillRange(0, ChunkSize.sizeX * ChunkSize.sizeZ * 8, _stone));
  }

  @override
  Future<ChunkMeshResult> mesh(int cx, int cy, int cz, List<Uint8List?> ring) {
    meshed.add((x: cx, y: cy, z: cz));
    return Future.value(_table.mesher().build(cx, cy, cz, ring));
  }
}

class _Sink implements ChunkMeshSink {
  final List<ChunkPos> applied = [];
  final List<ChunkPos> removed = [];

  @override
  void apply(ChunkPos pos, ChunkMeshResult result) => applied.add(pos);

  @override
  void remove(ChunkPos pos) => removed.add(pos);
}

/// Frames until nothing is pending, in flight or waiting for the sink.
Future<void> _settle(ChunkStreamer s) async {
  for (var frame = 0; frame < 500; frame++) {
    s.update();
    await Future<void>.delayed(Duration.zero);
    if (s.isIdle) return;
  }
  fail('the streamer never went idle');
}

void main() {
  late _Jobs jobs;
  late _Sink sink;
  late ChunkStreamer s;

  setUp(() {
    jobs = _Jobs();
    sink = _Sink();
    s = ChunkStreamer(table: _table, sink: sink, loadRadius: 1)..jobs = jobs;
  });

  test('a radius-1 window meshes a 3x3x3 block of cubes over a generated ring', () async {
    s.updateAround((x: 0, y: 0, z: 0));
    await _settle(s);
    expect(s.meshCount, 27);
    expect(sink.applied.toSet(), {
      for (var y = -1; y <= 1; y++)
        for (var z = -1; z <= 1; z++)
          for (var x = -1; x <= 1; x++) (x: x, y: y, z: z),
    });
    expect(s.loadedChunkCount, 93, reason: 'the window plus every cube its rings ask generation for');
    expect(s.chunksBuilt, 27);
    expect(s.facesEmitted, greaterThan(0));
  });

  test('a generation that completes a ring sends its mesh at once, and no other generation', () async {
    s.updateAround((x: 0, y: 0, z: 0));
    s.update();
    expect(jobs.meshed, isEmpty, reason: 'no ring was generated when update dispatched');
    final dispatched = jobs.generated.length;
    expect(dispatched, greaterThanOrEqualTo(s.maxInflight),
        reason: 'the window wants more generations than the in-flight cap holds at once');
    await Future<void>.delayed(Duration.zero);
    expect(jobs.meshed, contains((x: 0, y: 0, z: 0)));
    expect(jobs.generated, hasLength(dispatched), reason: 'a generation landing dispatches no generation');
    expect(sink.applied, isEmpty, reason: 'meshes reach the sink in update');
    expect(s.isIdle, isFalse, reason: 'jobs that answer at once still fill over several updates');
  });

  test('nothing dispatches without jobs', () async {
    s.jobs = null;
    s.updateAround((x: 0, y: 0, z: 0));
    s.update();
    await Future<void>.delayed(Duration.zero);
    expect(s.pendingCount, 27);
    expect(s.loadedChunkCount, 0);
  });

  test('an opaque edit remeshes the whole ring; a clear one inside a cube only its own', () async {
    s.updateAround((x: 0, y: 0, z: 0));
    await _settle(s);
    expect(s.setBlock(const IVec3(8, 8, 8), _stone), isTrue);
    expect(s.remeshesQueued, 11, reason: 'the cube itself plus its ten ring neighbours');
    expect(s.getBlockXYZ(8, 8, 8), _stone);
    await _settle(s);
    expect(sink.applied, hasLength(38), reason: '27 first meshes then the 11 remeshes');

    expect(s.setBlock(const IVec3(9, 8, 8), _glass), isTrue);
    expect(s.remeshesQueued, 12, reason: 'a clear edit remeshes only its own cube');
    expect(s.setBlock(const IVec3(9, 8, 8), _glass), isFalse, reason: 'same id');
    expect(s.setBlock(const IVec3(900, 50, 900), _glass), isFalse, reason: 'not generated');
  });

  test('a clear edit on a chunk border also remeshes the neighbour across it', () async {
    s.updateAround((x: 0, y: 0, z: 0));
    await _settle(s);
    s.setBlock(const IVec3(0, 8, 8), _glass);
    expect(s.remeshesQueued, 2, reason: 'its own cube and the one across the border');
  });

  test('moving the centre unloads meshes past the unload radius', () async {
    s.updateAround((x: 0, y: 0, z: 0));
    await _settle(s);
    s.updateAround((x: 10, y: 0, z: 0));
    expect(sink.removed.toSet(), {
      for (var y = -1; y <= 1; y++)
        for (var z = -1; z <= 1; z++)
          for (var x = -1; x <= 1; x++) (x: x, y: y, z: z),
    });
    await _settle(s);
    expect(s.meshCount, 27);
  });

  test('light reads open sky until a chunk is meshed, then the mesh job volume', () async {
    expect(s.lightAt(const IVec3(3, 20, 3)), (sky: 15, block: 0), reason: 'no cube has a mesh yet');
    s.updateAround((x: 0, y: 0, z: 0));
    await _settle(s);
    expect(s.lightAt(const IVec3(3, 20, 3)).sky, 0, reason: 'inside the stone of its cube');
    // Every window cube has a real cube above it once the ring is generated,
    // so its open air sits under an overhang: lit by spread from the sides at
    // less than full sky, never by the fill-an-open-column shortcut.
    expect(s.lightAt(const IVec3(3, 30, 3)).sky, inInclusiveRange(1, 14),
        reason: 'shadowed air under a generated cube above');
  });

  test('edits are kept per dimension and land when their chunk generates again', () async {
    s.updateAround((x: 0, y: 0, z: 0));
    await _settle(s);
    s.setBlock(const IVec3(5, 8, 5), _stone);
    s.storeEditElsewhere(1, const IVec3(2, 8, 2), _glass);
    expect(() => s.storeEditElsewhere(0, const IVec3(2, 8, 2), _glass), throwsArgumentError);

    s.switchDimension(1);
    expect(s.dimension, 1);
    expect(s.meshCount, 0);
    expect(s.editCount, 1);
    expect(s.editCountIn(0), 1);
    s.updateAround((x: 0, y: 0, z: 0));
    await _settle(s);
    expect(jobs.generated.last.$4, 1);
    expect(s.getBlockXYZ(2, 8, 2), _glass);

    s.switchDimension(0);
    s.updateAround((x: 0, y: 0, z: 0));
    await _settle(s);
    expect(s.getBlockXYZ(5, 8, 5), _stone);
    expect(s.getBlockXYZ(2, 8, 2), 0, reason: 'the other dimension has no such edit');
    expect(s.editsByDimension.keys, containsAll([0, 1]));
  });

  test('a failed job is rethrown by the next update, and the chunk is dispatched again', () async {
    jobs.failNext = StateError('generator bug');
    s.updateAround((x: 0, y: 0, z: 0));
    s.update();
    await Future<void>.delayed(Duration.zero);
    expect(s.update, throwsStateError);
    await _settle(s);
    expect(s.meshCount, 27);
  });

  test('a cancelled job is not an error', () async {
    jobs.failNext = const ChunkJobCancelled('pool disposed');
    s.updateAround((x: 0, y: 0, z: 0));
    s.update();
    await Future<void>.delayed(Duration.zero);
    await _settle(s);
    expect(s.meshCount, 27);
  });

  test('replaceEdits swaps every delta, the live one included', () async {
    s.replaceEdits({
      0: {
        (x: 0, y: 0, z: 0): {ChunkSize.index(1, 8, 1): _stone},
      },
    });
    expect(s.editCount, 1);
    s.updateAround((x: 0, y: 0, z: 0));
    await _settle(s);
    expect(s.getBlockXYZ(1, 8, 1), _stone);
  });

  test('a world cell maps to its chunk by floor division, negative coordinates included', () {
    expect(ChunkStreamer.chunkOfXZ(0, 15), (x: 0, y: 0, z: 0));
    expect(ChunkStreamer.chunkOfXZ(-1, 16), (x: -1, y: 0, z: 1));
    expect(ChunkStreamer.chunkOfXZ(-16, -17), (x: -1, y: 0, z: -2));
    final keys = {
      for (final c in [-2, -1, 0, 1, 2])
        for (final d in [-2, -1, 0, 1, 2]) ChunkStreamer.keyOf(c, 0, d),
    };
    expect(keys, hasLength(25));
  });

  test('block and light queries find a cell across a negative chunk border', () async {
    s.updateAround((x: 0, y: 0, z: 0));
    await _settle(s);
    expect(s.setBlock(const IVec3(-1, 8, -16), _glass), isTrue);
    expect(s.getBlockXYZ(-1, 8, -16), _glass);
    expect(s.getBlockXYZ(0, 8, -16), 0);
    expect(s.getBlockXYZ(-1, 8, -17), 0);
    expect(s.chunkAtXZ(-1, -16), same(s.chunks[(x: -1, y: 0, z: -1)]));
    expect(s.lightAt(const IVec3(-1, 4, -16)).sky, 0, reason: 'inside the stone');
  });

  test('the chunk map is read-only', () async {
    s.updateAround((x: 0, y: 0, z: 0));
    await _settle(s);
    expect(() => s.chunks.remove((x: 0, y: 0, z: 0)), throwsUnsupportedError);
  });

  test('a volume put by hand is queried like a generated one, its edits written over it', () {
    s.storeEdit(const IVec3(-3, 8, -20), _glass);
    final blocks = Uint8List(ChunkSize.volume)..fillRange(0, ChunkSize.sizeX * ChunkSize.sizeZ * 8, _stone);
    s.putChunk((x: -1, y: 0, z: -2), blocks);
    expect(s.chunks[(x: -1, y: 0, z: -2)], same(blocks));
    expect(s.chunkAtXZ(-3, -20), same(blocks));
    expect(s.getBlockXYZ(-3, 4, -20), _stone);
    expect(s.getBlockXYZ(-3, 8, -20), _glass, reason: 'the edit stored before the volume came');
    expect(s.setBlock(const IVec3(-3, 9, -20), _glass), isTrue);
    expect(sink.applied, isEmpty, reason: 'a volume put by hand is not meshed');
  });

  test('near chunks preempt a saturated in-flight backlog and apply nearest-first', () async {
    final held = <ChunkPos, Completer<Uint8List>>{};
    final heldJobs = _HeldJobs(held, _table);
    final big = ChunkStreamer(
      sink: sink,
      table: _table,
      loadRadius: 3,
    )
      ..jobs = heldJobs
      ..maxInflight = 8;
    // Saturate the normal in-flight cap at (0, 0, 0).
    big.updateAround((x: 0, y: 0, z: 0));
    big.update();
    expect(held.length, greaterThanOrEqualTo(8));
    expect(held.containsKey((x: 10, y: 0, z: 0)), isFalse);

    // Move player to (10, 0, 0) while old jobs are still in flight.
    // The priority reserve must dispatch (10, 0, 0) immediately without waiting
    // for old far-away jobs to drain.
    big.updateAround((x: 10, y: 0, z: 0));
    big.update();
    expect(
      held.containsKey((x: 10, y: 0, z: 0)),
      isTrue,
      reason: 'player center chunk must preempt saturated normal in-flight backlog',
    );
  });
}

class _HeldJobs implements ChunkJobs {
  _HeldJobs(this.held, this.table);
  final Map<ChunkPos, Completer<Uint8List>> held;
  final VoxelBlockTable table;

  @override
  Future<Uint8List> generate(int cx, int cy, int cz, [int dimension = 0]) {
    final c = Completer<Uint8List>();
    held[(x: cx, y: cy, z: cz)] = c;
    return c.future;
  }

  @override
  Future<ChunkMeshResult> mesh(int cx, int cy, int cz, List<Uint8List?> volumes) async {
    final empty = MeshSurface(Float32List(0), Float32List(0), Float32List(0), Float32List(0), Int32List(0));
    return ChunkMeshResult(
      empty,
      empty,
      empty,
      empty,
      sky: Uint8List(ChunkSize.volume),
      block: Uint8List(ChunkSize.volume),
      visibility: ChunkVisibility.open,
    );
  }
}
