import 'dart:collection';
import 'dart:typed_data';

import '../grid/chunk_size.dart';
import '../grid/voxel_block_table.dart';
import '../math/ivec3.dart';
import '../mesh/chunk_mesher.dart';
import '../occlusion/chunk_visibility.dart';
import 'chunk_worker_pool.dart';

/// A cubic chunk position, in cubes (16×16×16).
///
/// Fork change per ADR-003: Added `y` coordinate for unlimited vertical world.
/// Old voxel_engine used ({int x, int z}) with fixed 128-block height columns.
typedef ChunkPos = ({int x, int y, int z});

/// Column position (X/Z only) for metadata that spans full Y range.
/// Used for heightmap, biome data, and structure tracking.
typedef ColumnKey = ({int columnX, int columnZ});

/// (sky, block) light of a cell, 0..15 each.
typedef CellLight = ({int sky, int block});

/// What a [ChunkJobs] fails a job with when it drops the job on purpose (a
/// disposed pool). The streamer ignores it; any other job error is a bug and
/// [ChunkStreamer.update] rethrows it.
class ChunkJobCancelled implements Exception {
  /// A cancellation, and why.
  const ChunkJobCancelled(this.message);

  /// Why the job was dropped.
  final String message;

  @override
  String toString() => 'ChunkJobCancelled: $message';
}

/// Where generation and meshing jobs run. [ChunkWorkerPool] is the isolate
/// implementation; a test can answer synchronously.
abstract interface class ChunkJobs {
  /// The block volume of cube ([cx], [cy], [cz]) in [dimension], [ChunkSize.volume] bytes.
  Future<Uint8List> generate(int cx, int cy, int cz, [int dimension = 0]);

  /// The mesh of cube ([cx], [cy], [cz]); [ring] is as [ChunkMesher.build] reads it.
  Future<ChunkMeshResult> mesh(int cx, int cy, int cz, List<Uint8List?> ring);
}

/// What the streamer hands finished meshes to: a renderer, or a test.
abstract interface class ChunkMeshSink {
  /// A chunk's mesh is ready (a first mesh or a remesh that replaces the last).
  void apply(ChunkPos pos, ChunkMeshResult result);

  /// A chunk that had a mesh left the window.
  void remove(ChunkPos pos);
}

/// Chunk streaming around a centre, without a renderer: the load window, the
/// generation and mesh jobs, edits and their remesh rule, per-dimension edit
/// deltas and the light volumes each mesh job returns. Finished meshes go to
/// [sink] within a per-frame budget.
class ChunkStreamer {
  /// A streamer for [table]'s blocks that hands meshes to [sink]. Nothing
  /// streams until [jobs] is set and [updateAround] names a centre.
  ChunkStreamer({required this.table, required this.sink, this.loadRadius = 8}) : unloadRadius = loadRadius + 6;

  /// Microseconds [update] may spend handing meshes to the sink per frame.
  static const int frameBudgetUsec = 12000;

  /// A cube's meshing ring, in [ChunkMesher.build]'s order: the cube itself,
  /// its eight horizontal neighbours, then the cubes below and above (11).
  /// Fork change per ADR-003: Added vertical neighbors (y: -1, y: +1) for face culling across cube boundaries.
  static const List<ChunkPos> ring = [
    (x: 0, y: 0, z: 0),
    (x: -1, y: 0, z: 0),
    (x: 1, y: 0, z: 0),
    (x: 0, y: 0, z: -1),
    (x: 0, y: 0, z: 1),
    (x: -1, y: 0, z: -1),
    (x: 1, y: 0, z: -1),
    (x: -1, y: 0, z: 1),
    (x: 1, y: 0, z: 1),
    // Vertical neighbors for cubic chunks (top/bottom face culling)
    (x: 0, y: -1, z: 0),
    (x: 0, y: 1, z: 0),
  ];

  /// The cube holding cell [b].
  static ChunkPos chunkOf(IVec3 b) => chunkOfXYZ(b.x, b.y, b.z);

  /// The cube holding world position ([x], [y], [z]).
  static ChunkPos chunkOfXYZ(int x, int y, int z) => (
        x: ChunkSize.chunkCoord(x),
        y: ChunkSize.chunkCoord(y),
        z: ChunkSize.chunkCoord(z),
      );

  /// Legacy helper: the column at world ([x], [z]), assuming Y=0 layer.
  /// Use chunkOfXYZ for full 3D positioning in cubic chunks mode.
  static ChunkPos chunkOfXZ(int x, int z) => (x: ChunkSize.chunkCoord(x), y: 0, z: ChunkSize.chunkCoord(z));

  /// Cube ([cx], [cy], [cz]) as one int key for fast map lookups.
  /// Packs three 21-bit values into a 64-bit int (max ~2M per axis).
  /// Fork change per ADR-003: Now includes Y coordinate.
  static int keyOf(int cx, int cy, int cz) =>
      ((cx & 0x1FFFF) * 0x400000000) + ((cy & 0x1FFFF) * 0x20000) + (cz & 0x1FFFF);

  /// Legacy helper: two-int key for backward compatibility during migration.
  static int keyOfXZ(int cx, int cz) => ((cx & 0x3FFFFFF) * 0x4000000) + (cz & 0x3FFFFFF);

  /// What each block id is: which edits change light and remesh the ring.
  final VoxelBlockTable table;

  /// Where finished meshes go.
  final ChunkMeshSink sink;

  /// Chunks meshed on each side of the centre: a (2r + 1)² window.
  int loadRadius;

  /// A mesh further than this from the centre is removed; the gap above
  /// [loadRadius] keeps a walk along a border from reloading chunks.
  int unloadRadius;

  /// Optional memory budget in bytes for meshed chunks + voxel volumes.
  /// When non-null, meshed chunks beyond [unloadRadius] are kept loaded until
  /// [totalMemoryBytes] exceeds this budget, then evicted farthest-first down
  /// to 85% of the budget. Empty chunks use 0 bytes (shared buffer) and never
  /// evict visible chunks.
  int? maxMeshMemoryBytes;

  /// Shared zeroed buffer for 100% air cubes so empty sky/space chunks use
  /// 0 bytes of extra RAM. Copy-on-write in [setBlock].
  static final Uint8List _emptyAirVolume = Uint8List(ChunkSize.volume);

  final Map<ChunkPos, int> _chunkMeshBytes = {};
  int _meshMemoryBytes = 0;
  int _volumeMemoryBytes = 0;
  int _nonEmptyMeshCount = 0;

  /// Total estimated bytes used by all currently meshed chunks (geometry + light).
  int get meshMemoryBytes => _meshMemoryBytes;

  /// Total bytes used by non-empty voxel volumes in [_chunks].
  int get volumeMemoryBytes => _volumeMemoryBytes;

  /// Combined memory footprint of loaded voxel volumes and meshes.
  int get totalMemoryBytes => _meshMemoryBytes + _volumeMemoryBytes;

  /// Number of meshed chunks that have at least one visible face.
  int get nonEmptyMeshCount => _nonEmptyMeshCount;
  /// Jobs dispatched and not yet returned, at most (normal priority).
  /// Immediate chunks near the player (`d2 <= 6`) also get a reserved priority
  /// lane so they never wait behind far-away generations or meshes.
  int maxInflight = 48;

  /// Reserved extra in-flight slots exclusively for chunks within 2 cubes of
  /// [_center] so nearby chunks never starve behind far-away work.
  static const int _priorityReserve = 32;

  /// Where jobs run; nothing dispatches while it is null. Replacing it drops
  /// the results of jobs the old one still owes.
  ChunkJobs? jobs;

  /// Optional synchronous lookup for pregenerated or disk-cached chunk volumes
  /// (returns a [ChunkSize.volume]-byte [Uint8List] if cached, else null).
  Uint8List? Function(int cx, int cy, int cz, int dimension)? chunkCacheLookup;

  /// Optional callback invoked when a chunk volume finishes generating on a
  /// worker, e.g. to persist surface chunks or metadata to disk.
  void Function(int cx, int cy, int cz, int dimension, Uint8List blocks)? onChunkGenerated;

  /// Optional callback invoked right after a chunk mesh is handed to [sink].
  /// Used by the in-view mesh load logger.
  void Function(ChunkPos pos, ChunkMeshResult surface)? onMeshApplied;

  /// Optional visibility predicate used during memory-pressure eviction so
  /// chunks currently in the player's view are kept loaded ahead of out-of-view
  /// chunks.
  bool Function(ChunkPos pos)? isChunkInView;

  /// Generated chunk volumes: the window plus the ring generated around it.
  /// Read-only: the streamer keeps them in step with the int-keyed copy its
  /// queries read.
  late final Map<ChunkPos, Uint8List> chunks = UnmodifiableMapView(_chunks);

  final Map<ChunkPos, Uint8List> _chunks = {};
  final Map<int, Uint8List> _chunksByKey = {};

  /// Meshes handed to the sink, remeshes included.
  int get chunksBuilt => _chunksBuilt;

  /// Faces in every mesh handed to the sink, remeshes included.
  int get facesEmitted => _facesEmitted;

  /// The mesh jobs' own clocks ([ChunkMeshResult.ms]), summed.
  double get meshMsTotal => _meshMsTotal;

  /// Remeshes queued by edits.
  int get remeshesQueued => _remeshesQueued;

  int _chunksBuilt = 0;
  int _facesEmitted = 0;
  double _meshMsTotal = 0.0;
  int _remeshesQueued = 0;

  final Set<ChunkPos> _meshed = {};
  final List<ChunkPos> _pending = [];
  final Set<ChunkPos> _pendingSet = {};

  /// Cubes whose volume is 100% air, or 100% opaque non-emissive solid blocks:
  /// lets [_dispatchMesh] skip isolate IPC and 48³ light BFS for open sky/space
  /// and buried underground rock.
  final Set<ChunkPos> _emptyChunks = {};
  final Set<ChunkPos> _opaqueChunks = {};

  static final MeshSurface _emptySurface = MeshSurface(
    Float32List(0),
    Float32List(0),
    Float32List(0),
    Float32List(0),
    Int32List(0),
  );
  static final Uint8List _fullSkyLight = Uint8List(ChunkSize.volume)..fillRange(0, ChunkSize.volume, 15);
  static final Uint8List _zeroLight = Uint8List(ChunkSize.volume);
  static final ChunkMeshResult _emptyAirResult = ChunkMeshResult(
    _emptySurface,
    _emptySurface,
    _emptySurface,
    _emptySurface,
    sky: _fullSkyLight,
    block: _zeroLight,
    visibility: ChunkVisibility.open,
  );
  static final ChunkMeshResult _buriedOpaqueResult = ChunkMeshResult(
    _emptySurface,
    _emptySurface,
    _emptySurface,
    _emptySurface,
    sky: _zeroLight,
    block: _zeroLight,
    visibility: ChunkVisibility(Uint16List(ChunkVisibility.sections)),
  );
  static const List<ChunkPos> _directFaces = [
    (x: -1, y: 0, z: 0),
    (x: 1, y: 0, z: 0),
    (x: 0, y: -1, z: 0),
    (x: 0, y: 1, z: 0),
    (x: 0, y: 0, z: -1),
    (x: 0, y: 0, z: 1),
  ];
  /// Fork change per ADR-003: Center now includes Y coordinate for cubic chunks.
  ChunkPos _center = noCentre;

  /// The centre of an unknown window: [refresh] and startup park the streamer
  /// here so the next [updateAround] rebuilds it, and distance tests skip over
  /// it rather than judge every cube against a point in the sky.
  static const ChunkPos noCentre = (x: 999999, y: 999999, z: 999999);

  final Map<int, Uint8List> _lightSky = {};
  final Map<int, Uint8List> _lightBlock = {};
  final Map<ChunkPos, int> _aoVerts = {};

  /// The one dimension the streamer holds. A switch keeps the live edits under
  /// [_editsByDimension] for the dimension left, drops every chunk and
  /// regenerates; jobs started before it carry a stale [_genEpoch] and are dropped.
  int dimension = 0;
  final Map<int, Map<ChunkPos, Map<int, int>>> _editsByDimension = {};
  Map<ChunkPos, Map<int, int>> _edits = {};
  int _genEpoch = 0;

  final Set<ChunkPos> _genInflight = {};
  final Set<ChunkPos> _meshInflight = {};
  final Map<ChunkPos, ChunkMeshResult> _surfaceReady = {};

  /// Chunks edited while a mesh job for them was already in flight (or its
  /// result waiting): that job meshed the old blocks, so landing it must not
  /// clear the request.
  final Set<ChunkPos> _remeshAgain = {};

  /// The first job that failed since the last [update], other than a
  /// [ChunkJobCancelled]. [update] throws it.
  (Object, StackTrace)? _jobError;

  /// Generated chunk volumes held, the ring around the window included.
  int get loadedChunkCount => _chunks.length;

  /// Chunks waiting for a mesh, remeshes included.
  int get pendingCount => _pendingSet.length;

  /// Nothing pending, in flight or waiting for the sink.
  bool get isIdle => _pendingSet.isEmpty && _genInflight.isEmpty && _meshInflight.isEmpty && _surfaceReady.isEmpty;

  /// Chunks with a mesh handed to the sink.
  int get meshCount => _meshed.length;

  /// Whether cube [pos] currently has a full-res mesh handed to the sink.
  bool hasMeshAt(ChunkPos pos) => _meshed.contains(pos);

  // --- light ----------------------------------------------------------------------

  /// (sky, block) light of a cell as the last mesh job of its cube computed it.
  /// A cell whose cube has no mesh yet reads as open sky.
  /// Fork change per ADR-003: Uses 3D key for cubic chunks.
  CellLight lightAt(IVec3 b) {
    // Cubic chunks: Y is unbounded, so remove the old sizeY check.
    final key = keyOf(ChunkSize.chunkCoord(b.x), ChunkSize.chunkCoord(b.y), ChunkSize.chunkCoord(b.z));
    final sky = _lightSky[key];
    if (sky == null) return (sky: 15, block: 0);
    final i = ChunkSize.index(b.x & ChunkSize.maskX, b.y & ChunkSize.maskY, b.z & ChunkSize.maskZ);
    return (sky: sky[i], block: _lightBlock[key]![i]);
  }

  /// Vertices of the cube's last mesh whose AO is below 1.
  int aoVertsOf(ChunkPos pos) => _aoVerts[pos] ?? 0;

  /// Keep what a mesh job learnt about its cube's light.
  void storeLight(ChunkPos pos, ChunkMeshResult surface) {
    _meshMsTotal += surface.ms;
    final key = keyOf(pos.x, pos.y, pos.z);
    _lightSky[key] = surface.sky;
    _lightBlock[key] = surface.block;
    _aoVerts[pos] = surface.aoVerts;
  }

  // --- window ---------------------------------------------------------------------

  /// Centres the window on [centre]. Cheap when the centre has not changed.
  void updateAround(ChunkPos centre) {
    if (centre == _center) return;
    _center = centre;
    _refreshWindow();
    final j = jobs;
    if (j is ChunkWorkerPool) {
      j.reprioritize((cx, cy, cz) => _dist2ToCenter((x: cx, y: cy, z: cz)) * 2);
    }
  }

  /// Forget the centre, so the next [updateAround] rebuilds the window.
  void refresh() => _center = noCentre;

  /// Whether [pos] lies beyond the current load radius along any axis — the
  /// cube is outside the window [updateAround] would build at this centre.
  bool outsideWindow(ChunkPos pos) =>
      (pos.x - _center.x).abs() > loadRadius ||
      (pos.y - _center.y).abs() > loadRadius ||
      (pos.z - _center.z).abs() > loadRadius;

  /// A smaller [loadRadius] takes effect at once: everything past it goes now
  /// instead of waiting for the centre to walk out of the unload band — queued
  /// cubes included, or they would still generate and mesh one by one before
  /// isIdle-style callers ever saw the window shrink.
  void trimWindow() {
    // Nothing to judge distances against yet: every cube would read as past
    // the window and leave, empties included. The rebuild that follows an
    // [updateAround] trims what it finds.
    if (_center == noCentre) return;
    _pending.removeWhere((p) {
      if (!outsideWindow(p)) return false;
      _pendingSet.remove(p);
      return true;
    });
    for (final pos in _meshed.toList()) {
      if (outsideWindow(pos)) _unload(pos);
    }
    for (final pos in _chunks.keys.toList()) {
      if ((pos.x - _center.x).abs() > loadRadius + 1 || 
          (pos.y - _center.y).abs() > loadRadius + 1 || 
          (pos.z - _center.z).abs() > loadRadius + 1) _dropChunk(pos);
    }
  }

  void _refreshWindow() {
    // A remesh still queued for a cube that has a mesh (an edit not dispatched
    // yet) survives the window moving; clearing it would leave that cube with
    // its pre-edit mesh and light for good.
    final remeshes = [
      for (final p in _pending)
        if (_meshed.contains(p) && 
            (p.x - _center.x).abs() <= unloadRadius && 
            (p.y - _center.y).abs() <= unloadRadius &&
            (p.z - _center.z).abs() <= unloadRadius)
          p,
    ];
    _pending.clear();
    _pendingSet.clear();
    // Fork change per ADR-003: Iterate 3D window instead of just XZ plane.
    // Load cubes in a spherical region around center within loadRadius.
    for (var dy = -loadRadius; dy <= loadRadius; dy++) {
      for (var dz = -loadRadius; dz <= loadRadius; dz++) {
        for (var dx = -loadRadius; dx <= loadRadius; dx++) {
          final pos = (x: _center.x + dx, y: _center.y + dy, z: _center.z + dz);
          if (!_meshed.contains(pos)) {
            _pending.add(pos);
            _pendingSet.add(pos);
          }
        }
      }
    }
    // Sort by weighted 3D distance from center: weight vertical offset (dy)
    // heavier than horizontal (dx, dz) so visible surface chunks around the
    // player's Y band always generate and mesh before high sky or deep rock.
    int d2(ChunkPos p) => _dist2ToCenter(p);
    _pending.sort((a, b) => d2(a).compareTo(d2(b)));
    _pending.insertAll(0, remeshes);
    _pendingSet.addAll(remeshes);
    if (maxMeshMemoryBytes != null) {
      _evictIfOverMemoryBudget();
    } else {
      for (final pos in _meshed.toList()) {
        if ((pos.x - _center.x).abs() > unloadRadius || 
            (pos.y - _center.y).abs() > unloadRadius || 
            (pos.z - _center.z).abs() > unloadRadius) _unload(pos);
      }
      for (final pos in _chunks.keys.toList()) {
        if ((pos.x - _center.x).abs() > unloadRadius + 1 || 
            (pos.y - _center.y).abs() > unloadRadius + 1 || 
            (pos.z - _center.z).abs() > unloadRadius + 1) _dropChunk(pos);
      }
    }
  }

  /// Evicts farthest chunks beyond [unloadRadius] only when [totalMemoryBytes]
  /// exceeds [maxMeshMemoryBytes], down to 85% of the budget. Empty chunks use
  /// 0 bytes and never trigger eviction of visible chunks.
  void _evictIfOverMemoryBudget() {
    final limit = maxMeshMemoryBytes;
    if (limit == null || totalMemoryBytes <= limit || _center == noCentre) return;
    final target = (limit * 85) ~/ 100;

    // Collect non-empty meshed chunks outside unloadRadius. Evict out-of-view
    // chunks first (farthest-first), and only evict visible chunks if memory
    // pressure still exceeds the target after all out-of-view candidates are gone.
    final inViewFn = isChunkInView;
    final outOfView = <ChunkPos>[];
    final inView = <ChunkPos>[];
    for (final pos in _meshed) {
      if ((_chunkMeshBytes[pos] ?? 0) <= 0) continue;
      if ((pos.x - _center.x).abs() <= unloadRadius &&
          (pos.y - _center.y).abs() <= unloadRadius &&
          (pos.z - _center.z).abs() <= unloadRadius) {
        continue;
      }
      if (inViewFn != null && inViewFn(pos)) {
        inView.add(pos);
      } else {
        outOfView.add(pos);
      }
    }
    outOfView.sort((a, b) => _dist2ToCenter(b).compareTo(_dist2ToCenter(a)));
    inView.sort((a, b) => _dist2ToCenter(b).compareTo(_dist2ToCenter(a)));

    for (final pos in [...outOfView, ...inView]) {
      if (totalMemoryBytes <= target) break;
      _unload(pos);
      if ((pos.x - _center.x).abs() > unloadRadius + 1 ||
          (pos.y - _center.y).abs() > unloadRadius + 1 ||
          (pos.z - _center.z).abs() > unloadRadius + 1) {
        _dropChunk(pos);
      }
    }
  }

  static int _surfaceBytes(MeshSurface s) =>
      s.positions.lengthInBytes +
      s.normals.lengthInBytes +
      s.colors.lengthInBytes +
      s.light.lengthInBytes +
      s.indices.lengthInBytes +
      (s.tiles?.lengthInBytes ?? 0);

  static int _estimateMeshBytes(ChunkMeshResult surface) {
    if (identical(surface, _emptyAirResult) || identical(surface, _buriedOpaqueResult)) {
      return 0;
    }
    final geom = _surfaceBytes(surface.solid) +
        _surfaceBytes(surface.cutout) +
        _surfaceBytes(surface.liquid) +
        _surfaceBytes(surface.glow);
    final light = surface.sky.lengthInBytes + surface.block.lengthInBytes;
    return geom + light;
  }

  /// Once per frame: hand finished meshes to the sink within the frame budget,
  /// then dispatch more work. A mesh whose ring's last generation lands
  /// between two calls goes out when it lands, not here.
  ///
  /// Throws the error of a job that failed since the last call (a generator or
  /// mesher bug). The failed chunk is dispatched again on a later call.
  void update() {
    final failed = _jobError;
    if (failed != null) {
      _jobError = null;
      Error.throwWithStackTrace(failed.$1, failed.$2);
    }
    final sw = Stopwatch()..start();
    final applied = <ChunkPos>[];
    // Apply finished meshes nearest-to-center first so chunks right around the
    // player always land before far-away chunks.
    final readyKeys = _surfaceReady.keys.toList();
    if (readyKeys.length > 1 && _center != noCentre) {
      int d2(ChunkPos p) =>
          (p.x - _center.x) * (p.x - _center.x) +
          (p.y - _center.y) * (p.y - _center.y) +
          (p.z - _center.z) * (p.z - _center.z);
      readyKeys.sort((a, b) => d2(a).compareTo(d2(b)));
    }
    for (final pos in readyKeys) {
      final surface = _surfaceReady[pos]!;
      if (_chunks.containsKey(pos)) _apply(pos, surface);
      applied.add(pos);
      if (sw.elapsedMicroseconds >= frameBudgetUsec) break;
    }
    for (final pos in applied) {
      _surfaceReady.remove(pos);
      // Edited after that job started: stay pending for a fresh mesh.
      // O(1) removal from _pendingSet; _pending is lazily pruned.
      if (!_remeshAgain.remove(pos)) {
        _pendingSet.remove(pos);
      }
    }
    // Compact _pending lazily when dead entries outnumber live ones.
    if (_pending.length > _pendingSet.length * 2 + 64) {
      _pending.removeWhere((p) => !_pendingSet.contains(p));
    }
    _dispatch();
  }

  int _dist2ToCenter(ChunkPos p) =>
      _center == noCentre
          ? 0
          : (p.x - _center.x) * (p.x - _center.x) +
            4 * (p.y - _center.y) * (p.y - _center.y) +
            (p.z - _center.z) * (p.z - _center.z);

  /// Squared 3D distance threshold for the immediate 360° priority shell
  /// around the player (~3.5 chunks in every direction so spinning in a circle
  /// never reveals missing nearby chunk meshes).
  static const int _nearDist2 = 12;

  void _dispatch() {
    final j = jobs;
    if (j == null) return;
    // Count in-flight jobs near the CURRENT center so old far-away jobs from
    // where the player used to be can never block the player's neighborhood.
    var nearInflight = 0;
    for (final p in _genInflight) {
      if (_dist2ToCenter(p) <= _nearDist2 + 6) nearInflight += 1;
    }
    for (final p in _meshInflight) {
      if (_dist2ToCenter(p) <= _nearDist2) nearInflight += 1;
    }
    final nearCap = maxInflight + _priorityReserve;
    var fastApplied = 0;
    const maxFastPerFrame = 256;
    for (final pos in _pending) {
      if (!_pendingSet.contains(pos)) continue;
      if (fastApplied >= maxFastPerFrame) break;
      final inflight = _genInflight.length + _meshInflight.length;
      final d2 = _dist2ToCenter(pos);
      final isNear = d2 <= _nearDist2;
      if (isNear) {
        if (nearInflight >= nearCap) continue;
      } else if (inflight >= maxInflight) {
        continue;
      }
      if (_meshInflight.contains(pos) || _surfaceReady.containsKey(pos)) continue;
      var ringReady = true;
      // Fork change per ADR-003: Ring now includes Y offsets for cubic chunks.
      for (final o in ring) {
        final n = (x: pos.x + o.x, y: pos.y + o.y, z: pos.z + o.z);
        if (_chunks.containsKey(n)) continue;
        // Check pregenerated / disk cache before spawning a worker job.
        final cached = chunkCacheLookup?.call(n.x, n.y, n.z, dimension);
        if (cached != null) {
          final copy = Uint8List.fromList(cached);
          _applyEdits(n, copy);
          _putChunk(n, copy);
          continue;
        }
        ringReady = false;
        if (!_genInflight.contains(n)) {
          _genInflight.add(n);
          final nd2 = _dist2ToCenter(n);
          if (nd2 <= _nearDist2 + 6) nearInflight += 1;
          final epoch = _genEpoch;
          final genFuture = j is ChunkWorkerPool
              ? j.generatePriority(
                  n.x,
                  n.y,
                  n.z,
                  dimension: dimension,
                  priority: isNear,
                  priorityScore: nd2 * 2 + 1,
                )
              : j.generate(n.x, n.y, n.z, dimension);
          genFuture
              .then((blocks) {
                if (epoch != _genEpoch) return; // generated for the dimension we left
                _genInflight.remove(n);
                if (jobs != j) return;
                onChunkGenerated?.call(n.x, n.y, n.z, dimension, blocks);
                _applyEdits(n, blocks);
                _putChunk(n, blocks);
                _meshAround(n, j);
              })
              .catchError((Object e, StackTrace st) {
                if (epoch == _genEpoch) _genInflight.remove(n);
                _jobFailed(e, st);
              });
        }
      }
      if (ringReady) {
        final beforeMeshed = _meshed.length;
        _dispatchMesh(pos, j);
        if (_meshed.length > beforeMeshed) fastApplied += 1;
        if (isNear && _meshInflight.contains(pos)) nearInflight += 1;
      }
    }
  }

  /// Dispatches the meshes whose ring the generation of [landed] completed:
  /// only the cubes around it, sorted closest-to-center first so the player's
  /// immediate neighborhood always meshes before farther chunks.
  /// Fork change per ADR-003: Uses 3D ring with Y offsets.
  void _meshAround(ChunkPos landed, ChunkJobs j) {
    final candidates = <ChunkPos>[];
    for (final o in ring) {
      final pos = (x: landed.x - o.x, y: landed.y - o.y, z: landed.z - o.z);
      if (_meshInflight.contains(pos) || _surfaceReady.containsKey(pos) || !_pendingSet.contains(pos)) continue;
      // Check that all ring neighbors are loaded for this position.
      final ringReady = ring.every((r) =>
          _chunks.containsKey((x: pos.x + r.x, y: pos.y + r.y, z: pos.z + r.z)));
      if (ringReady) candidates.add(pos);
    }
    if (candidates.length > 1 && _center != noCentre) {
      candidates.sort((a, b) => _dist2ToCenter(a).compareTo(_dist2ToCenter(b)));
    }
    for (final pos in candidates) {
      final isNear = _dist2ToCenter(pos) <= _nearDist2;
      if (!isNear && _genInflight.length + _meshInflight.length >= maxInflight) continue;
      _dispatchMesh(pos, j);
    }
  }

  void _dispatchMesh(ChunkPos pos, ChunkJobs j) {
    // Fast-path 1: completely air cube surrounded by completely air ring
    // (open sky or planet space) has 0 faces, full sky light (15), 0 block
    // light, and open visibility — skip worker IPC and 48³ light BFS entirely.
    if (_emptyChunks.contains(pos) &&
        ring.every((o) => _emptyChunks.contains((x: pos.x + o.x, y: pos.y + o.y, z: pos.z + o.z)))) {
      _apply(pos, _emptyAirResult);
      if (!_remeshAgain.remove(pos)) _pendingSet.remove(pos);
      return;
    }
    // Fast-path 2: completely opaque non-emissive cube surrounded on all 6
    // faces by completely opaque cubes has 0 visible faces and 0 light.
    if (_opaqueChunks.contains(pos) &&
        _directFaces.every((o) => _opaqueChunks.contains((x: pos.x + o.x, y: pos.y + o.y, z: pos.z + o.z)))) {
      _apply(pos, _buriedOpaqueResult);
      if (!_remeshAgain.remove(pos)) _pendingSet.remove(pos);
      return;
    }
    _meshInflight.add(pos);
    // Pass null for all-empty horizontal/upper neighbors so isolate IPC skips
    // copying 4 KB zero buffers (keep ring[9] below so _hasNy stays accurate).
    final vols = [
      for (var i = 0; i < ring.length; i++)
        () {
          final o = ring[i];
          final n = (x: pos.x + o.x, y: pos.y + o.y, z: pos.z + o.z);
          if (i != 0 && i != 9 && _emptyChunks.contains(n)) return null;
          return _chunks[n];
        }(),
    ];
    final epoch = _genEpoch;
    final d2 = _dist2ToCenter(pos);
    final isNear = d2 <= _nearDist2;
    // Pass all three coordinates to the mesher for cubic chunks support.
    final meshFuture = j is ChunkWorkerPool
        ? j.meshPriority(pos.x, pos.y, pos.z, vols, priority: isNear, priorityScore: d2 * 2)
        : j.mesh(pos.x, pos.y, pos.z, vols);
    meshFuture
        .then((surface) {
          if (epoch != _genEpoch) return;
          _meshInflight.remove(pos);
          if (jobs != j) return;
          _surfaceReady[pos] = surface;
        })
        .catchError((Object e, StackTrace st) {
          if (epoch == _genEpoch) _meshInflight.remove(pos);
          _jobFailed(e, st);
        });
  }

  void _jobFailed(Object e, StackTrace st) {
    if (e is ChunkJobCancelled) return;
    _jobError ??= (e, st);
  }

  void _apply(ChunkPos pos, ChunkMeshResult surface) {
    _chunksBuilt += 1;
    _facesEmitted += surface.faces;
    final oldBytes = _chunkMeshBytes[pos] ?? 0;
    final newBytes = _estimateMeshBytes(surface);
    _meshMemoryBytes += newBytes - oldBytes;
    if (oldBytes == 0 && newBytes > 0) _nonEmptyMeshCount += 1;
    if (oldBytes > 0 && newBytes == 0) _nonEmptyMeshCount -= 1;
    _chunkMeshBytes[pos] = newBytes;
    storeLight(pos, surface);
    sink.apply(pos, surface);
    _meshed.add(pos);
    onMeshApplied?.call(pos, surface);
    if (maxMeshMemoryBytes != null && totalMemoryBytes > maxMeshMemoryBytes!) {
      _evictIfOverMemoryBudget();
    }
  }

  void _unload(ChunkPos pos) {
    if (_meshed.remove(pos)) {
      final oldBytes = _chunkMeshBytes.remove(pos) ?? 0;
      _meshMemoryBytes -= oldBytes;
      if (oldBytes > 0) _nonEmptyMeshCount -= 1;
      sink.remove(pos);
    }
    final key = keyOf(pos.x, pos.y, pos.z);
    _lightSky.remove(key);
    _lightBlock.remove(key);
    _aoVerts.remove(pos);
  }

  void _putChunk(ChunkPos pos, Uint8List blocks) {
    final prev = _chunks[pos];
    if (prev != null && !identical(prev, _emptyAirVolume)) {
      _volumeMemoryBytes -= prev.lengthInBytes;
    }
    _classifyChunk(pos, blocks);
    // Share a single immutable 4 KB zero buffer for 100% air chunks so empty
    // chunks use 0 bytes of extra RAM and never cause memory pressure.
    final stored = _emptyChunks.contains(pos) ? _emptyAirVolume : blocks;
    if (!identical(stored, _emptyAirVolume)) {
      _volumeMemoryBytes += stored.lengthInBytes;
    }
    _chunks[pos] = stored;
    _chunksByKey[keyOf(pos.x, pos.y, pos.z)] = stored;
  }

  void _dropChunk(ChunkPos pos) {
    final prev = _chunks.remove(pos);
    if (prev != null && !identical(prev, _emptyAirVolume)) {
      _volumeMemoryBytes -= prev.lengthInBytes;
    }
    _chunksByKey.remove(keyOf(pos.x, pos.y, pos.z));
    _emptyChunks.remove(pos);
    _opaqueChunks.remove(pos);
  }

  void _classifyChunk(ChunkPos pos, Uint8List blocks) {
    final opaque = table.opaque;
    final emission = table.emission;
    var allAir = true;
    var allOpaque = true;
    for (var i = 0; i < blocks.length; i++) {
      final id = blocks[i];
      if (id != VoxelBlockTable.air) {
        allAir = false;
        if (opaque[id] == 0 || emission[id] > 0) {
          allOpaque = false;
          break;
        }
      } else {
        allOpaque = false;
        if (!allAir) break;
      }
    }
    if (allAir) {
      _emptyChunks.add(pos);
      _opaqueChunks.remove(pos);
    } else if (allOpaque) {
      _opaqueChunks.add(pos);
      _emptyChunks.remove(pos);
    } else {
      _emptyChunks.remove(pos);
      _opaqueChunks.remove(pos);
    }
  }

  void _applyEdits(ChunkPos pos, Uint8List blocks) {
    final edits = _edits[pos];
    if (edits == null) return;
    for (final e in edits.entries) {
      blocks[e.key] = e.value;
    }
  }

  // --- blocks ---------------------------------------------------------------------

  /// The block id at a world cell; air in a cube that is not generated.
  /// Fork change per ADR-003: Removed Y bounds check for cubic chunks (unlimited height).
  int getBlockXYZ(int x, int y, int z) {
    final blocks = _chunksByKey[keyOf(ChunkSize.chunkCoord(x), ChunkSize.chunkCoord(y), ChunkSize.chunkCoord(z))];
    if (blocks == null) return VoxelBlockTable.air;
    return blocks[ChunkSize.index(x & ChunkSize.maskX, y & ChunkSize.maskY, z & ChunkSize.maskZ)];
  }

  /// The generated volume of the cube holding world position ([x], [y], [z]), or
  /// null when it is not generated.
  Uint8List? chunkAtXYZ(int x, int y, int z) => 
      _chunksByKey[keyOf(ChunkSize.chunkCoord(x), ChunkSize.chunkCoord(y), ChunkSize.chunkCoord(z))];

  /// Legacy helper: get volume at column (x, z), assuming Y=0 layer.
  Uint8List? chunkAtXZ(int x, int z) => chunkAtXYZ(x, 0, z);

  /// Writes [id] at [b], records the edit and queues the remeshes it needs.
  /// False when nothing changed: an ungenerated cube, or the same id already there.
  /// Fork change per ADR-003: Removed Y bounds checks; uses local Y within cube.
  bool setBlock(IVec3 b, int id) {
    final pos = chunkOf(b);
    var blocks = _chunks[pos];
    if (blocks == null) return false;
    final lx = b.x - pos.x * ChunkSize.sizeX;
    final ly = b.y - pos.y * ChunkSize.sizeY; // Local Y within cube
    final lz = b.z - pos.z * ChunkSize.sizeZ;
    final i = ChunkSize.index(lx, ly, lz);
    final old = blocks[i];
    if (old == id) return false;
    // Copy-on-write if this chunk was sharing the immutable _emptyAirVolume.
    if (identical(blocks, _emptyAirVolume)) {
      blocks = Uint8List(ChunkSize.volume);
      _chunks[pos] = blocks;
      _chunksByKey[keyOf(pos.x, pos.y, pos.z)] = blocks;
      _volumeMemoryBytes += blocks.lengthInBytes;
    }
    blocks[i] = id;
    _classifyChunk(pos, blocks);
    (_edits[pos] ??= {})[i] = id;
    _queueRemesh(pos);
    // A block that stops or makes light changes the light of the cubes around
    // it, so the whole ring remeshes; anything else only touches a
    // neighbour when it sits on the border.
    if (table.isOpaque(old) || table.isOpaque(id) || table.emissionOf(old) > 0 || table.emissionOf(id) > 0) {
      for (final o in ring) {
        if (o.x != 0 || o.y != 0 || o.z != 0) _queueRemesh((x: pos.x + o.x, y: pos.y + o.y, z: pos.z + o.z));
      }
    } else {
      final dx = lx == 0 ? -1 : (lx == ChunkSize.sizeX - 1 ? 1 : 0);
      final dy = ly == 0 ? -1 : (ly == ChunkSize.sizeY - 1 ? 1 : 0);
      final dz = lz == 0 ? -1 : (lz == ChunkSize.sizeZ - 1 ? 1 : 0);
      if (dx != 0) _queueRemesh((x: pos.x + dx, y: pos.y, z: pos.z));
      if (dy != 0) _queueRemesh((x: pos.x, y: pos.y + dy, z: pos.z));
      if (dz != 0) _queueRemesh((x: pos.x, y: pos.y, z: pos.z + dz));
      if (dx != 0 && dy != 0) _queueRemesh((x: pos.x + dx, y: pos.y + dy, z: pos.z));
      if (dx != 0 && dz != 0) _queueRemesh((x: pos.x + dx, y: pos.y, z: pos.z + dz));
      if (dy != 0 && dz != 0) _queueRemesh((x: pos.x, y: pos.y + dy, z: pos.z + dz));
      if (dx != 0 && dy != 0 && dz != 0) _queueRemesh((x: pos.x + dx, y: pos.y + dy, z: pos.z + dz));
    }
    return true;
  }

  /// Writes [id] at [b] now when its cube is loaded ([setBlock]); otherwise
  /// records the edit, and it lands when the cube generates. For an edit
  /// that must not be lost (one from another player).
  void storeEdit(IVec3 b, int id) {
    final pos = chunkOf(b);
    if (_chunks.containsKey(pos)) {
      setBlock(b, id);
      return;
    }
    final lx = b.x - pos.x * ChunkSize.sizeX;
    final ly = b.y - pos.y * ChunkSize.sizeY;
    final lz = b.z - pos.z * ChunkSize.sizeZ;
    (_edits[pos] ??= {})[ChunkSize.index(lx, ly, lz)] = id;
  }

  /// Stores a volume generated elsewhere at [pos], as a generation job landing
  /// would: the edits recorded for it are written over it. Nothing is meshed.
  /// For a world built without jobs (a test's floor); [chunks] is read-only.
  void putChunk(ChunkPos pos, Uint8List blocks) {
    assert(blocks.length == ChunkSize.volume, 'a chunk volume is ${ChunkSize.volume} bytes, got ${blocks.length}');
    _applyEdits(pos, blocks);
    _putChunk(pos, blocks);
  }

  void _queueRemesh(ChunkPos pos) {
    if (!_chunks.containsKey(pos)) return;
    final inFlightOrReady = _meshInflight.contains(pos) || _surfaceReady.containsKey(pos);
    if (inFlightOrReady) {
      _remeshAgain.add(pos);
    } else if (!_meshed.contains(pos)) {
      return;
    }
    if (_pendingSet.add(pos)) {
      _pending.insert(0, pos);
      _remeshesQueued += 1;
    }
  }

  /// Drops every chunk, mesh and light volume of the live dimension; its edits stay.
  void reset() {
    for (final pos in _meshed) {
      sink.remove(pos);
    }
    _meshed.clear();
    _chunkMeshBytes.clear();
    _meshMemoryBytes = 0;
    _volumeMemoryBytes = 0;
    _nonEmptyMeshCount = 0;
    _lightSky.clear();
    _lightBlock.clear();
    _aoVerts.clear();
    _remeshAgain.clear();
    _chunks.clear();
    _chunksByKey.clear();
    _emptyChunks.clear();
    _opaqueChunks.clear();
    _pending.clear();
    _pendingSet.clear();
    _surfaceReady.clear();
    _center = noCentre;
  }

  // --- dimensions and edits -------------------------------------------------------

  /// Leave every chunk of the current dimension behind (its edits kept under its
  /// own key) and start streaming [d]. Jobs in flight keep the old epoch and are
  /// dropped when they land.
  void switchDimension(int d) {
    if (d == dimension) return;
    _editsByDimension[dimension] = _edits;
    _edits = _editsByDimension[d] ?? {};
    _editsByDimension[d] = _edits;
    dimension = d;
    _genEpoch += 1;
    _genInflight.clear();
    _meshInflight.clear();
    reset();
  }

  /// Edited cells of dimension [d].
  int editCountIn(int d) {
    final edits = d == dimension ? _edits : (_editsByDimension[d] ?? const {});
    return edits.values.fold(0, (a, e) => a + e.length);
  }

  /// Edited cells of the live dimension.
  int get editCount => _edits.values.fold(0, (a, e) => a + e.length);

  /// An edit for a dimension that is not the live one: it waits in that
  /// dimension's delta and lands when its chunk generates there.
  void storeEditElsewhere(int d, IVec3 b, int id) {
    if (d == dimension) throw ArgumentError.value(d, 'd', 'the live dimension edits through setBlock');
    final edits = _editsByDimension[d] ??= {};
    final pos = chunkOf(b);
    (edits[pos] ??= {})[ChunkSize.index(
      b.x - pos.x * ChunkSize.sizeX,
      b.y - pos.y * ChunkSize.sizeY, // Cube-local Y: a cubic column spans many layers.
      b.z - pos.z * ChunkSize.sizeZ,
    )] = id;
  }

  /// Every dimension's edit delta, the live one included: dimension -> chunk ->
  /// (cell index -> id). Live maps, for a save codec to read.
  Map<int, Map<ChunkPos, Map<int, int>>> get editsByDimension {
    _editsByDimension[dimension] = _edits;
    return _editsByDimension;
  }

  /// Replaces every dimension's edit delta, as a save codec read it.
  void replaceEdits(Map<int, Map<ChunkPos, Map<int, int>>> all) {
    _editsByDimension
      ..clear()
      ..addAll(all);
    _edits = _editsByDimension[dimension] ?? {};
    _editsByDimension[dimension] = _edits;
  }
}
