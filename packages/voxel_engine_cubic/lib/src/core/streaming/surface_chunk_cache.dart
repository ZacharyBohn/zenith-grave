import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import '../grid/chunk_size.dart';
import 'chunk_streamer.dart';
import 'chunk_worker_pool.dart';

/// Classification metadata for a single 16×16×16 chunk stored in [SurfaceChunkCache].
enum ChunkMetaKind {
  /// Contains mixed blocks (e.g. terrain surface, trees, caves); full 4 KB volume on disk.
  mixed,

  /// 100% air (block id 0); no 4 KB volume needed on disk.
  allAir,

  /// 100% filled with a single block id (e.g. solid stone); only the 1-byte id is stored.
  uniform,
}

/// Compact metadata for one cached chunk.
class ChunkMetaEntry {
  const ChunkMetaEntry(this.kind, [this.uniformBlockId = 0]);

  final ChunkMetaKind kind;
  final int uniformBlockId;
}

/// In-memory + optional disk-backed cache for pregenerated surface chunks and
/// chunk metadata (allAir / uniform / mixed), keyed by `(dimension, cx, cy, cz)`.
///
/// Loading a 4 KB raw chunk volume (or instantiating an `allAir`/`uniform` chunk
/// from metadata) is orders of magnitude faster than running procedural terrain,
/// cave, and tree generation.
class SurfaceChunkCache {
  /// Creates a cache for world [seed]. When [directory] is non-null, chunk
  /// volumes and metadata are persisted under `<directory>/seed_<seed>/`.
  SurfaceChunkCache({
    required this.seed,
    this.directory,
    this.maxMemoryEntries = 8192,
  }) {
    if (directory != null) {
      _loadMetadataFromDisk();
    }
  }

  /// World seed this cache belongs to.
  final int seed;

  /// Optional root directory for disk persistence. Null = memory-only cache.
  final Directory? directory;

  /// Maximum number of full 4 KB volumes kept in RAM (LRU eviction).
  final int maxMemoryEntries;

  /// Metadata for every known chunk (keyed by `(dimension, cx, cy, cz)`).
  final Map<(int, int, int, int), ChunkMetaEntry> _meta = {};

  /// LRU in-memory cache of mixed chunk volumes.
  final LinkedHashMap<(int, int, int, int), Uint8List> _memory = LinkedHashMap();

  /// Total cache hits (memory + metadata + disk).
  int get hits => _hits;
  int _hits = 0;

  /// Total cache misses.
  int get misses => _misses;
  int _misses = 0;

  /// Total disk volume reads.
  int get diskHits => _diskHits;
  int _diskHits = 0;

  /// Total metadata-only hits (allAir or uniform, zero disk I/O).
  int get metaHits => _metaHits;
  int _metaHits = 0;

  /// Number of chunks tracked in metadata.
  int get metadataCount => _meta.length;

  /// Number of full volumes currently in RAM.
  int get memoryCount => _memory.length;

  bool _metaDirty = false;

  Directory? get _seedDir {
    final d = directory;
    if (d == null) return null;
    return Directory('${d.path}/seed_$seed');
  }

  File? get _metaFile {
    final sd = _seedDir;
    if (sd == null) return null;
    return File('${sd.path}/chunks.meta');
  }

  File? _chunkFile(int dimension, int cx, int cy, int cz) {
    final sd = _seedDir;
    if (sd == null) return null;
    return File('${sd.path}/d$dimension/c_${cx}_${cy}_$cz.chk');
  }

  /// Looks up chunk `(cx, cy, cz)` in [dimension]. Returns a fresh [Uint8List]
  /// of [ChunkSize.volume] bytes on hit, or `null` on miss.
  Uint8List? get(int cx, int cy, int cz, int dimension) {
    final key = (dimension, cx, cy, cz);

    // 1. Check in-memory LRU first.
    final mem = _memory.remove(key);
    if (mem != null) {
      _memory[key] = mem; // refresh LRU
      _hits += 1;
      return Uint8List.fromList(mem);
    }

    // 2. Check metadata for zero-I/O allAir or uniform reconstruction.
    final meta = _meta[key];
    if (meta != null) {
      if (meta.kind == ChunkMetaKind.allAir) {
        _hits += 1;
        _metaHits += 1;
        return Uint8List(ChunkSize.volume);
      }
      if (meta.kind == ChunkMetaKind.uniform) {
        _hits += 1;
        _metaHits += 1;
        return Uint8List(ChunkSize.volume)..fillRange(0, ChunkSize.volume, meta.uniformBlockId);
      }
    }

    // 3. Check disk for mixed chunk volume.
    final file = _chunkFile(dimension, cx, cy, cz);
    if (file != null && file.existsSync()) {
      try {
        final bytes = file.readAsBytesSync();
        if (bytes.length == ChunkSize.volume) {
          _putMemory(key, bytes);
          _meta.putIfAbsent(key, () => const ChunkMetaEntry(ChunkMetaKind.mixed));
          _hits += 1;
          _diskHits += 1;
          return Uint8List.fromList(bytes);
        }
      } on FileSystemException {
        // Ignore corrupt/racy read; fall through to miss.
      }
    }

    _misses += 1;
    return null;
  }

  /// Whether chunk `(cx, cy, cz)` in [dimension] is already cached (in memory,
  /// metadata, or on disk).
  bool contains(int cx, int cy, int cz, int dimension) {
    final key = (dimension, cx, cy, cz);
    if (_memory.containsKey(key) || _meta.containsKey(key)) return true;
    final file = _chunkFile(dimension, cx, cy, cz);
    return file != null && file.existsSync();
  }

  /// Stores a freshly generated chunk volume in memory, metadata, and (if
  /// configured) on disk.
  void put(int cx, int cy, int cz, int dimension, Uint8List blocks) {
    if (blocks.length != ChunkSize.volume) return;
    final key = (dimension, cx, cy, cz);
    if (_meta.containsKey(key) && _memory.containsKey(key)) return;

    final first = blocks[0];
    var uniform = true;
    for (var i = 1; i < blocks.length; i++) {
      if (blocks[i] != first) {
        uniform = false;
        break;
      }
    }

    if (uniform) {
      final entry = first == 0
          ? const ChunkMetaEntry(ChunkMetaKind.allAir)
          : ChunkMetaEntry(ChunkMetaKind.uniform, first);
      if (_meta[key] == null) {
        _meta[key] = entry;
        _metaDirty = true;
      }
      return;
    }

    // Mixed chunk (surface/caves/structures): keep in RAM LRU and write to disk.
    final copy = Uint8List.fromList(blocks);
    _putMemory(key, copy);
    if (_meta[key] == null) {
      _meta[key] = const ChunkMetaEntry(ChunkMetaKind.mixed);
      _metaDirty = true;
    }
    final file = _chunkFile(dimension, cx, cy, cz);
    if (file != null && !file.existsSync()) {
      try {
        file.parent.createSync(recursive: true);
        file.writeAsBytesSync(copy, flush: false);
      } on FileSystemException {
        // Non-fatal: cache is best-effort.
      }
    }
  }

  void _putMemory((int, int, int, int) key, Uint8List blocks) {
    _memory.remove(key);
    _memory[key] = blocks;
    while (_memory.length > maxMemoryEntries) {
      _memory.remove(_memory.keys.first);
    }
  }

  /// Flushes the compact metadata index (`chunks.meta`) to disk if modified.
  /// Format: 4-byte magic (`VXCM`), 4-byte count, then per entry:
  /// int32 dim, int32 cx, int32 cy, int32 cz, uint8 kind, uint8 uniformBlockId (18 bytes).
  void flushMetadata() {
    if (!_metaDirty) return;
    final file = _metaFile;
    if (file == null) return;
    try {
      file.parent.createSync(recursive: true);
      final count = _meta.length;
      final buf = ByteData(8 + count * 18);
      buf.setUint32(0, 0x5658434D, Endian.little); // 'VXCM'
      buf.setUint32(4, count, Endian.little);
      var offset = 8;
      for (final e in _meta.entries) {
        final (dim, cx, cy, cz) = e.key;
        buf.setInt32(offset, dim, Endian.little);
        buf.setInt32(offset + 4, cx, Endian.little);
        buf.setInt32(offset + 8, cy, Endian.little);
        buf.setInt32(offset + 12, cz, Endian.little);
        buf.setUint8(offset + 16, e.value.kind.index);
        buf.setUint8(offset + 17, e.value.uniformBlockId);
        offset += 18;
      }
      file.writeAsBytesSync(buf.buffer.asUint8List(), flush: false);
      _metaDirty = false;
    } on FileSystemException {
      // Non-fatal.
    }
  }

  void _loadMetadataFromDisk() {
    final file = _metaFile;
    if (file == null || !file.existsSync()) return;
    try {
      final bytes = file.readAsBytesSync();
      if (bytes.length < 8) return;
      final data = ByteData.sublistView(bytes);
      if (data.getUint32(0, Endian.little) != 0x5658434D) return;
      final count = data.getUint32(4, Endian.little);
      if (bytes.length < 8 + count * 18) return;
      var offset = 8;
      for (var i = 0; i < count; i++) {
        final dim = data.getInt32(offset, Endian.little);
        final cx = data.getInt32(offset + 4, Endian.little);
        final cy = data.getInt32(offset + 8, Endian.little);
        final cz = data.getInt32(offset + 12, Endian.little);
        final kindIdx = data.getUint8(offset + 16);
        final blockId = data.getUint8(offset + 17);
        if (kindIdx < ChunkMetaKind.values.length) {
          _meta[(dim, cx, cy, cz)] = ChunkMetaEntry(ChunkMetaKind.values[kindIdx], blockId);
        }
        offset += 18;
      }
    } on FileSystemException {
      // Ignore unreadable metadata.
    }
  }
}

/// Background pregenerator for surface chunks around the player.
///
/// Dispatches low-priority generation jobs for surface chunks (and their
/// immediate vertical neighbors) in an expanding ring beyond the active
/// streaming window, storing results in [cache] so when the player moves
/// toward them they load instantly without waiting for procedural generation.
class SurfaceChunkPregenerator {
  SurfaceChunkPregenerator({
    required this.cache,
    required this.surfaceHeightAt,
    this.extraRadius = 4,
    this.maxInflight = 8,
  });

  /// Cache where pregenerated surface chunks are stored.
  final SurfaceChunkCache cache;

  /// Returns the terrain surface block Y at world `(wx, wz)`.
  final int Function(int wx, int wz) surfaceHeightAt;

  /// How many chunks beyond `loadRadius` to pregenerate horizontally.
  final int extraRadius;

  /// Maximum concurrent background pregeneration jobs.
  final int maxInflight;

  final Set<ChunkPos> _inflight = {};
  final Queue<ChunkPos> _queue = Queue();
  final Set<ChunkPos> _queued = {};
  ChunkPos? _lastCenter;
  int _lastDimension = -1;
  int _completedSinceFlush = 0;

  /// Number of surface chunks currently waiting in the pregen queue.
  int get queuedCount => _queue.length;

  /// Number of surface chunks currently pregenerating in flight.
  int get inflightCount => _inflight.length;

  /// Updates the pregeneration ring around [center] for [dimension] and
  /// dispatches low-priority background jobs when [jobs] is available.
  ///
  /// Pass [streamerIdle] = true when the active window has no urgent work, or
  /// false to throttle pregeneration so it never delays active meshing.
  void step({
    required ChunkPos center,
    required int dimension,
    required int loadRadius,
    required ChunkJobs? jobs,
    bool streamerIdle = false,
  }) {
    if (jobs == null) return;
    if (_lastCenter != center || _lastDimension != dimension) {
      _lastCenter = center;
      _lastDimension = dimension;
      _rebuildQueue(center, dimension, loadRadius);
    }

    final cap = streamerIdle ? maxInflight : (maxInflight ~/ 4).clamp(1, maxInflight);
    while (_inflight.length < cap && _queue.isNotEmpty) {
      final pos = _queue.removeFirst();
      _queued.remove(pos);
      if (cache.contains(pos.x, pos.y, pos.z, dimension)) continue;
      if (_inflight.contains(pos)) continue;
      _inflight.add(pos);
      final dim = dimension;
      // Low priorityScore (100000 + d2) so active player chunks always preempt.
      final dx = pos.x - center.x;
      final dy = pos.y - center.y;
      final dz = pos.z - center.z;
      final score = 100000 + dx * dx + dy * dy + dz * dz;
      final fut = jobs is ChunkWorkerPool
          ? jobs.generatePriority(pos.x, pos.y, pos.z, dimension: dim, priority: false, priorityScore: score)
          : jobs.generate(pos.x, pos.y, pos.z, dim);
      fut.then((blocks) {
        _inflight.remove(pos);
        cache.put(pos.x, pos.y, pos.z, dim, blocks);
        _completedSinceFlush += 1;
        if (_completedSinceFlush >= 32) {
          _completedSinceFlush = 0;
          cache.flushMetadata();
        }
      }).catchError((Object _) {
        _inflight.remove(pos);
      });
    }
  }

  void _rebuildQueue(ChunkPos center, int dimension, int loadRadius) {
    _queue.clear();
    _queued.clear();
    final r = loadRadius + extraRadius;
    final candidates = <ChunkPos>[];
    for (var dz = -r; dz <= r; dz++) {
      for (var dx = -r; dx <= r; dx++) {
        final cx = center.x + dx;
        final cz = center.z + dz;
        final wx = cx * ChunkSize.sizeX + (ChunkSize.sizeX >> 1);
        final wz = cz * ChunkSize.sizeZ + (ChunkSize.sizeZ >> 1);
        final surfY = surfaceHeightAt(wx, wz);
        final surfCy = ChunkSize.chunkCoord(surfY);
        // Pregenerate the surface chunk and its immediate vertical neighbors.
        for (var dy = -1; dy <= 1; dy++) {
          final pos = (x: cx, y: surfCy + dy, z: cz);
          if (!cache.contains(pos.x, pos.y, pos.z, dimension) && !_inflight.contains(pos)) {
            candidates.add(pos);
          }
        }
      }
    }
    candidates.sort((a, b) {
      final da = (a.x - center.x) * (a.x - center.x) + (a.z - center.z) * (a.z - center.z);
      final db = (b.x - center.x) * (b.x - center.x) + (b.z - center.z) * (b.z - center.z);
      return da.compareTo(db);
    });
    for (final c in candidates) {
      if (_queued.add(c)) _queue.add(c);
    }
  }

  /// Clears pending pregen work (e.g. on world reset or regenerate).
  void reset() {
    _queue.clear();
    _queued.clear();
    _lastCenter = null;
  }
}
