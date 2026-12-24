import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import '../grid/voxel_block_table.dart';
import '../math/ivec3.dart';
import '../mesh/chunk_mesher.dart';
import '../occlusion/chunk_visibility.dart';
import 'chunk_streamer.dart';

/// Fills one cube volume ([ChunkSize.volume] bytes of block ids) for cube
/// ([cx], [cy], [cz]) of [dimension]. Runs on a worker isolate: it must be pure in
/// (seed, position) and touch nothing outside itself.
abstract interface class ChunkGenerator {
  /// The block volume of cube ([cx], [cy], [cz]) in [dimension].
  Uint8List generateIn(int cx, int cy, int cz, int dimension);
}

/// Builds a [ChunkGenerator] inside a worker isolate. It is sent to the
/// isolate, so it must capture only sendable values: make it in a static or
/// top-level function, never in an instance method whose `this` holds scene
/// objects.
typedef ChunkGeneratorFactory = ChunkGenerator Function();

/// Everything a worker isolate needs to build its own generator and mesher.
class ChunkWorkerConfig {
  /// A config sent to every worker; all of it must be sendable to an isolate.
  ChunkWorkerConfig({required this.generator, required this.table, this.lighting = true, this.planetCenter});

  /// Builds each worker's generator.
  final ChunkGeneratorFactory generator;

  /// The block table each worker's mesher reads.
  final VoxelBlockTable table;

  /// False skips the light flood in every mesher ([ChunkMesher.lighting]).
  final bool lighting;

  /// Centre of a cubic planet when meshing a planet world, else null.
  final IVec3? planetCenter;
}

class _Worker {
  _Worker(this.isolate, this.port);
  final Isolate isolate;
  final SendPort port;
  int pending = 0;
}

class _QueuedJob {
  _QueuedJob(this.id, this.cx, this.cy, this.cz, this.priorityScore, this.body);
  final int id;
  final int cx;
  final int cy;
  final int cz;
  int priorityScore;
  final List<Object?> body;
}

/// A fixed pool of isolates running chunk generation and meshing. Requests
/// are answered by futures; each goes to the least busy worker.
///
/// A job that throws on its worker fails its future with a [RemoteError]
/// carrying the worker's message and stack. A worker that dies fails every job
/// it held with a [StateError] and leaves the pool; the others keep working.
class ChunkWorkerPool implements ChunkJobs {
  /// [workers] defaults to [defaultWorkers].
  ChunkWorkerPool(this.config, {int? workers}) : workers = workers ?? defaultWorkers;

  /// [workersFor] this machine's cores.
  static int get defaultWorkers => workersFor(Platform.numberOfProcessors);

  /// Two thirds of [cores], at least one: 8 of an M2 Pro's 12, 5 of a
  /// Snapdragon 8 Gen 3's 8. Past that the fill time does not fall: the
  /// extra workers land on efficiency cores or share the others, slowing
  /// every job, and take the cores the UI and raster threads need.
  static int workersFor(int cores) => math.max(1, cores * 2 ~/ 3);

  /// What every worker is built from.
  final ChunkWorkerConfig config;

  /// Isolates [start] spawns.
  final int workers;
  final List<_Worker> _workers = [];
  final Map<int, _Worker> _byIndex = {};
  final ReceivePort _inbox = ReceivePort();
  final ReceivePort _exits = ReceivePort();
  final Map<int, Completer<Object?>> _waiting = {};
  final Map<int, _Worker> _owner = {};
  final List<_QueuedJob> _queue = [];
  static const int _maxPerWorker = 2;
  int _nextId = 1;
  bool _disposed = false;

  /// Spawns all workers in parallel. Throws a [RemoteError] when any worker
  /// fails while building its generator or mesher.
  Future<void> start() async {
    _inbox.listen(_onReply);
    _exits.listen(_onExit);
    final started = await Future.wait([
      for (var i = 0; i < workers; i++) _spawnWorker(i),
    ]);
    for (var i = 0; i < started.length; i++) {
      final worker = started[i];
      _byIndex[i] = worker;
      worker.isolate.addOnExitListener(_exits.sendPort, response: i);
      _workers.add(worker);
    }
  }

  Future<_Worker> _spawnWorker(int i) async {
    final ready = ReceivePort();
    final isolate = await Isolate.spawn(
      _workerMain,
      [ready.sendPort, _inbox.sendPort, config],
      paused: true,
      debugName: 'chunk-worker-$i',
    );
    // Listeners go on before the worker runs a line, so a start-up failure
    // reaches [ready] as [error, stack] instead of leaving it waiting forever.
    isolate.addErrorListener(ready.sendPort);
    isolate.addOnExitListener(ready.sendPort, response: 'exit');
    isolate.resume(isolate.pauseCapability!);
    final first = await ready.first;
    ready.close();
    if (first is! SendPort) {
      isolate.kill(priority: Isolate.immediate);
      if (first is List<Object?>) throw RemoteError(first[0] as String, first[1] as String);
      throw StateError('chunk-worker-$i exited while starting');
    }
    return _Worker(isolate, first);
  }

  void _onReply(Object? message) {
    final list = message as List<Object?>;
    final id = list[0] as int;
    final c = _waiting.remove(id);
    _owner.remove(id)?.pending--;
    _pumpQueues();
    if (c == null) return;
    if (list.length == 4) {
      c.completeError(RemoteError(list[2] as String, list[3] as String));
    } else {
      c.complete(list[1]);
    }
  }

  void _onExit(Object? message) {
    final index = message as int;
    final w = _byIndex.remove(index)!;
    _workers.remove(w);
    final lost = [
      for (final e in _owner.entries)
        if (e.value == w) e.key,
    ];
    for (final id in lost) {
      _owner.remove(id);
      _waiting.remove(id)!.completeError(StateError('chunk-worker-$index exited with this job unfinished'));
    }
  }

  _Worker _pick() {
    if (_workers.isEmpty) throw StateError(_disposed ? 'worker pool disposed' : 'no chunk worker alive');
    _Worker best = _workers.first;
    for (final w in _workers) {
      if (w.pending < best.pending) best = w;
    }
    return best;
  }

  void _pumpQueues() {
    if (_disposed || _workers.isEmpty) return;
    while (_queue.isNotEmpty) {
      final w = _pick();
      if (w.pending >= _maxPerWorker) return;
      // Pick the queued job with the lowest priorityScore (closest to player).
      var bestIdx = 0;
      var bestScore = _queue[0].priorityScore;
      for (var i = 1; i < _queue.length; i++) {
        final s = _queue[i].priorityScore;
        if (s < bestScore) {
          bestScore = s;
          bestIdx = i;
        }
      }
      final job = _queue.removeAt(bestIdx);
      w.pending++;
      _owner[job.id] = w;
      w.port.send([job.id, ...job.body]);
    }
  }

  /// Re-scores all queued (not yet dispatched to a worker) jobs using [score],
  /// e.g. when the player moves to a new chunk center so closer chunks always
  /// run before stale far-away jobs.
  void reprioritize(int Function(int cx, int cy, int cz) score) {
    for (final job in _queue) {
      job.priorityScore = score(job.cx, job.cy, job.cz);
    }
  }

  Future<T> _request<T>(
    List<Object?> body, {
    required int cx,
    required int cy,
    required int cz,
    bool priority = false,
    int? priorityScore,
  }) {
    if (_workers.isEmpty) throw StateError(_disposed ? 'worker pool disposed' : 'no chunk worker alive');
    final id = _nextId++;
    final c = Completer<Object?>();
    _waiting[id] = c;
    final w = _pick();
    if (w.pending < _maxPerWorker) {
      w.pending++;
      _owner[id] = w;
      w.port.send([id, ...body]);
    } else {
      final score = priorityScore ?? (priority ? 0 : 1 << 20);
      _queue.add(_QueuedJob(id, cx, cy, cz, score, body));
    }
    return c.future.then((v) => v as T);
  }

  /// The job carries the dimension it was dispatched for, so a result that
  /// lands after a dimension switch still holds what it was asked for.
  @override
  Future<Uint8List> generate(int cx, int cy, int cz, [int dimension = 0]) =>
      generatePriority(cx, cy, cz, dimension: dimension);

  /// Like [generate], but orders queued work by [priorityScore] (lower runs
  /// first; defaults to 0 when [priority] is true, else low priority).
  Future<Uint8List> generatePriority(
    int cx,
    int cy,
    int cz, {
    int dimension = 0,
    bool priority = false,
    int? priorityScore,
  }) async {
    final t = await _request<TransferableTypedData>(
      ['gen', cx, cy, cz, dimension],
      cx: cx,
      cy: cy,
      cz: cz,
      priority: priority,
      priorityScore: priorityScore,
    );
    return t.materialize().asUint8List();
  }

  /// [ring] is the cube and its neighbours, in the order
  /// c, nx, px, nz, pz, nxnz, pxnz, nxpz, pxpz, ny, py; a missing neighbour is null.
  @override
  Future<ChunkMeshResult> mesh(int cx, int cy, int cz, List<Uint8List?> ring) =>
      meshPriority(cx, cy, cz, ring);

  /// Like [mesh], but orders queued work by [priorityScore] (lower runs
  /// first; defaults to 0 when [priority] is true, else low priority).
  Future<ChunkMeshResult> meshPriority(
    int cx,
    int cy,
    int cz,
    List<Uint8List?> ring, {
    bool priority = false,
    int? priorityScore,
  }) async {
    // _onReply already unwrapped the worker's [id, result]: what arrives here
    // is the packed list itself — four surfaces of six transferables each (the
    // last carries uv words, empty where nothing has a texture), then sky,
    // block, visibility masks, ambient-occlusion vertex count and ms.
    final reply = await _request<List<Object?>>(
      ['mesh', cx, cy, cz, ring],
      cx: cx,
      cy: cy,
      cz: cz,
      priority: priority,
      priorityScore: priorityScore,
    );
    ByteBuffer bytes(int at) => (reply[at] as TransferableTypedData).materialize();
    MeshSurface surface(int at) {
      final tiles = bytes(at + 5).asUint32List();
      final smooth = bytes(at + 6).asFloat32List();
      return MeshSurface(
        bytes(at).asFloat32List(),
        bytes(at + 1).asFloat32List(),
        bytes(at + 2).asFloat32List(),
        bytes(at + 3).asFloat32List(),
        bytes(at + 4).asInt32List(),
        tiles: tiles.isEmpty ? null : tiles,
        smoothLight: smooth.isEmpty ? null : smooth,
      );
    }

    return ChunkMeshResult(
      surface(0),
      surface(7),
      surface(14),
      surface(21),
      sky: bytes(28).asUint8List(),
      block: bytes(29).asUint8List(),
      visibility: ChunkVisibility(reply[30] as Uint16List),
      aoVerts: reply[31] as int,
      ms: reply[32] as double,
    );
  }

  /// Jobs sent and not yet answered.
  int get inflight => _waiting.length;

  /// Kills the workers. Jobs still waiting fail with [ChunkJobCancelled].
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _exits.close();
    for (final w in _workers) {
      w.isolate.kill(priority: Isolate.immediate);
    }
    _workers.clear();
    _inbox.close();
    for (final c in _waiting.values) {
      if (!c.isCompleted) c.completeError(const ChunkJobCancelled('worker pool disposed'));
    }
    _queue.clear();
    _waiting.clear();
    _owner.clear();
  }
}

void _workerMain(List<Object?> args) {
  final ready = args[0] as SendPort;
  final out = args[1] as SendPort;
  final config = args[2] as ChunkWorkerConfig;
  final generator = config.generator();
  final mesher = config.table.mesher(lighting: config.lighting, planetCenter: config.planetCenter);
  final port = ReceivePort();
  ready.send(port.sendPort);
  port.listen((message) {
    final list = message as List<Object?>;
    final id = list[0] as int;
    try {
      out.send([id, _run(generator, mesher, list)]);
    } catch (e, st) {
      out.send([id, null, e.toString(), st.toString()]);
    }
  });
}

Object? _run(ChunkGenerator generator, ChunkMesher mesher, List<Object?> list) {
  final kind = list[1] as String;
  if (kind == 'gen') {
    final blocks = generator.generateIn(list[2] as int, list[3] as int, list[4] as int, list[5] as int);
    return TransferableTypedData.fromList([blocks]);
  }
  if (kind != 'mesh') throw ArgumentError.value(kind, 'kind', 'unknown chunk job');
  final ring = (list[5] as List<Object?>).cast<Uint8List?>();
  List<Object?> pack(MeshSurface s) => [
    TransferableTypedData.fromList([s.positions]),
    TransferableTypedData.fromList([s.normals]),
    TransferableTypedData.fromList([s.colors]),
    TransferableTypedData.fromList([s.light]),
    TransferableTypedData.fromList([s.indices]),
    // An empty list, not null: the reply layout stays seven per surface and an
    // untextured chunk ships no more than a five-word transfer would.
    TransferableTypedData.fromList([s.tiles ?? Uint32List(0)]),
    TransferableTypedData.fromList([s.smoothLight ?? Float32List(0)]),
  ];
  // The transferables copy the mesher's arrays: the result needs no copy of its own.
  return mesher.buildWith(
    list[2] as int,
    list[3] as int,
    list[4] as int,
    ring,
    (r) => [
      ...pack(r.solid),
      ...pack(r.liquid),
      ...pack(r.cutout),
      ...pack(r.glow),
      TransferableTypedData.fromList([r.sky]),
      TransferableTypedData.fromList([r.block]),
      Uint16List.fromList(r.visibility.masks),
      r.aoVerts,
      r.ms,
    ],
  );
}
