import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:voxel_engine/core.dart';

import '../core/chunk_writer.dart';
import '../core/world_math.dart';
import '../features/cave_carver.dart';
import '../features/ore_table.dart';
import '../features/scatter_grid.dart';
import '../features/structure_grid.dart';
import '../features/tree_canvas.dart';
import '../features/trees.dart';
import '../noise/fast_noise_lite.dart';
import 'structure_site.dart';
import 'world_gen_spec.dart';

/// A structure placed in the world: what [SpecGenerator.structuresNear]
/// answers.
typedef PlacedStructure = ({String name, int x, int y, int z});

/// A [WorldGenSpec] compiled for one seed against one game's block ids: the
/// [ChunkGenerator] the worker isolates run, and the queries a game asks of
/// its terrain (a spawn point, the biome under the player, the structures on
/// the map). Pure in (seed, position), so every isolate agrees.
class SpecGenerator implements ChunkGenerator {
  /// The generator of [spec] for [seed]; throws [ArgumentError] when [ids]
  /// lacks a block the spec names or the spec has no land biome.
  SpecGenerator(this.spec, Map<String, int> ids, this.seed) : _ids = ids {
    if (spec.biomes.isEmpty) throw ArgumentError.value(spec.biomes, 'biomes', 'a world needs at least one land biome');
    final cavern = spec.cavern;
    if (cavern != null) {
      if (spec.caves.enabled) throw ArgumentError.value(spec.caves, 'caves', 'a cavern is open already: CaveSpec.none');
      for (final b in spec.allBiomes) {
        if (b.flats != null) throw ArgumentError.value(b.name, 'biomes', 'a cavern presses no flats');
        if (b.trees.isNotEmpty) throw ArgumentError.value(b.name, 'biomes', 'a cavern grows no trees');
        if (b.pools != null) throw ArgumentError.value(b.name, 'biomes', 'a cavern holds no pools');
        if (b.plants.any((p) => p.spread != 0 || p.byWater)) {
          throw ArgumentError.value(b.name, 'biomes', 'a cavern\'s plants neither spread nor seek water');
        }
      }
      if (cavern.roof >= ChunkSize.legacyWorldHeight - 1) {
        throw ArgumentError.value(cavern.roof, 'cavern.roof', 'the roof must be under the top of the world');
      }
    }
    for (final name in spec.blockNames) {
      _id(name);
    }
    _stone = _id(spec.stone);
    _water = _id(spec.water);
    _bedrock = spec.bedrock == null ? _stone : _id(spec.bedrock!);
    _rock = Uint8List(ChunkSize.legacyWorldHeight);
    for (var y = 0; y < ChunkSize.legacyWorldHeight; y++) {
      _rock[y] = _stone;
      for (final s in spec.strata) {
        if (y < s.belowY) {
          _rock[y] = _id(s.block);
          break;
        }
      }
    }
    for (final b in [...spec.shores, ?spec.ocean, ?spec.beach]) {
      if (b.flats != null) throw ArgumentError.value(b.name, 'flats', 'only a land biome presses its ground flat');
    }
    _land = [for (final b in spec.biomes) _compileBiome(b)];
    final plaza = spec.plaza;
    if (plaza != null) {
      if (cavern != null) throw ArgumentError.value(plaza, 'plaza', 'a cavern has no ground to press flat');
      final i = spec.biomes.indexWhere((b) => b.name == plaza.biome);
      if (i < 0) throw ArgumentError.value(plaza.biome, 'plaza', 'not one of the land biomes');
      _plazaBiome = _land[i];
    }
    _flats = [
      for (final b in _land)
        if (b.spec.flats != null) b,
    ];
    _shores = [for (final b in spec.shores) _compileBiome(b)];
    _ocean = spec.ocean == null ? null : _compileBiome(spec.ocean!);
    _beach = spec.beach == null ? null : _compileBiome(spec.beach!);
    var upTo = 0;
    _ores = OreTable([
      for (final o in spec.ores)
        OreVein(_id(o.block), belowY: o.belowY, aboveY: o.aboveY, upTo: upTo += (o.share * 10000).round()),
    ]);
    _oreHosts = {
      for (final o in spec.ores)
        if (o.host != null) _id(o.block): _id(o.host!),
    };
    _lava = spec.caves.lava == null ? 0 : _id(spec.caves.lava!);
    _rockIds = {_stone, for (final s in spec.strata) _id(s.block), for (final o in spec.ores) _id(o.block)};
    _liquidIds = {_water, if (_lava != 0) _lava};
    _spreads = [..._land, ..._shores, ?_ocean, ?_beach].any((b) => b.plants.any((p) => p.spec.spread != 0));
    _soft = {
      for (final b in [..._land, ..._shores, ?_ocean, ?_beach])
        for (final t in b.trees) ...[t.blocks.leaves, if (t.blocks.vines != 0) t.blocks.vines],
    };
    _canvas = TreeCanvas(isSoft: _soft.contains, groundAt: surfaceHeight, floorY: spec.seaLevel, hash: hash);
    for (var i = 0; i < spec.structures.length; i++) {
      final s = spec.structures[i];
      final grid = StructureGrid(
        regionChunks: s.regionChunks,
        primeX: 7919 + i * 104,
        salt: 200 + i,
        primeZ: 104729 + i * 97,
      );
      assert(s.structure.radius < grid.span ~/ 2, 'structure ${s.name} reaches past its region');
      if (_byName.containsKey(s.name)) throw ArgumentError.value(s.name, 'structures', 'two structures share a name');
      _structures.add((spec: s, grid: grid));
      _byName[s.name] = s;
    }
    final t = spec.terrain;
    NoiseType? alg() => t.algorithm;
    double? gn() => t.gain;
    _continental = simplexNoise(seed, 0.0016 / t.scale, 3, algorithm: alg(), gain: gn());
    _hills = simplexNoise(seed ^ 0x1234567, 0.0055 / t.scale, 3, algorithm: alg(), gain: gn());
    _mountainMask = simplexNoise(seed ^ 0x2345678, 0.0028 / t.scale, 2, algorithm: alg(), gain: gn());
    _ridge = simplexNoise(seed ^ 0x3456789, 0.014 / t.scale, 3, fractal: FractalType.ridged, algorithm: alg(), gain: gn());
    _temperature = simplexNoise(seed ^ 0x456789A, 0.0020 / t.scale, 2, algorithm: alg(), gain: gn());
    _humidity = simplexNoise(seed ^ 0x56789AB, 0.0024 / t.scale, 2, algorithm: alg(), gain: gn());
    _river = simplexNoise(seed ^ 0x9ABCDEF, 0.0030 / t.scale, 2, algorithm: alg(), gain: gn());
    _caves = CaveCarver(
      cave: simplexNoise(seed ^ 0x6789ABC, 0.050, 2),
      cavern: simplexNoise(seed ^ 0x789ABCD, 0.020, 2),
      seaLevel: spec.seaLevel,
    );
    var hangUpTo = 0;
    _hangs = [
      for (final p in cavern?.hangs ?? const <Plant>[])
        (block: _id(p.block), upTo: hangUpTo += p.perMille, height: p.height),
    ];
    if (cavern != null) _slab = simplexNoise(seed ^ 0x0A1B2C3, 0.030 / cavern.scale, 2);
    final planet = spec.planet;
    if (planet != null) {
      // The planet's core and its multi-layer face terrain: rolling hills,
      // ridged mountain ranges, carved valleys/basins, and climate biomes.
      _planetCore = planet.coreBlock == null ? _stone : _id(planet.coreBlock!);
      _planetAmp = (planet.reliefBlocks ?? math.max(2, (spec.terrain.hills * 0.6).round())).clamp(0, 48);
      final sideBlocks = planet.sideChunks * 16.0;
      final nScale = planet.noiseScale.clamp(0.15, 8.0);
      final bScale = planet.biomeScale.clamp(0.15, 8.0);
      final octs = planet.octaves.clamp(1, 5);
      final mWidth = planet.mountainWidth.clamp(0.25, 4.0);
      _planetRelief = simplexNoise(seed ^ 0x5EEDC0DE, (8.0 / sideBlocks) / nScale, octs, algorithm: alg(), gain: gn());
      _planetMountainMask = simplexNoise(
        seed ^ 0x2A3B4C5D,
        (4.0 / sideBlocks) / (nScale * mWidth),
        2,
        algorithm: alg(),
        gain: gn(),
      );
      _planetMountainRidge = simplexNoise(
        seed ^ 0x718293A4,
        (11.0 / sideBlocks) / (nScale * mWidth),
        octs,
        fractal: FractalType.ridged,
        algorithm: alg(),
        gain: gn(),
      );
      _planetValley = simplexNoise(seed ^ 0x4E5F6071, (5.5 / sideBlocks) / nScale, 2, algorithm: alg(), gain: gn());
      _planetTemp = simplexNoise(seed ^ 0x13579BDF, (4.5 / sideBlocks) / bScale, 2, algorithm: alg(), gain: gn());
      _planetHumid = simplexNoise(seed ^ 0x2468ACE0, (5.0 / sideBlocks) / bScale, 2, algorithm: alg(), gain: gn());
      _planetMaxPeak = math.max(
        _planetAmp + planet.mountainHeight.clamp(0.0, 96.0).ceil(),
        planet.seaOffset ?? 0,
      );
      _planetMaxCarve = math.min(
        planet.valleyDepth.clamp(0.0, 48.0).ceil(),
        math.max(0, planet.halfBlocks - planet.coreRadius - 2),
      );
    }
  }

  /// What is generated.
  final WorldGenSpec spec;

  /// The world seed.
  final int seed;

  final Map<String, int> _ids;
  late final int _stone, _water, _bedrock, _lava;
  late final Uint8List _rock;
  late final Set<int> _rockIds, _liquidIds;
  late final bool _spreads;
  late final List<_Biome> _land, _shores;

  /// The land biomes that press their ground flat, in order.
  late final List<_Biome> _flats;

  /// The biome the plaza wears (`WorldGenSpec.plaza`).
  late final _Biome _plazaBiome;
  late final _Biome? _ocean, _beach;
  late final OreTable _ores;
  late final Map<int, int> _oreHosts;
  late final List<_Volume> _volumes = [for (final v in spec.volumes) (spec: v, biome: _compileBiome(v.biome))];
  late final Set<int> _soft;
  late final TreeCanvas _canvas;
  late final CaveCarver _caves;
  late final FastNoiseLite _continental, _hills, _mountainMask, _ridge, _temperature, _humidity, _river;
  late final FastNoiseLite _slab;

  /// The planet's core block, relief amplitude, bounds, and noise fields: only
  /// read when [WorldGenSpec.planet] is set.
  late final int _planetCore, _planetAmp, _planetMaxPeak, _planetMaxCarve;
  late final FastNoiseLite _planetRelief, _planetMountainMask, _planetMountainRidge, _planetValley;
  late final FastNoiseLite _planetTemp, _planetHumid;
  late final List<({int block, int upTo, int height})> _hangs;
  final List<({StructureSpec spec, StructureGrid grid})> _structures = [];
  final Map<String, StructureSpec> _byName = {};

  /// Structure candidates already rolled, by structure and region: a site
  /// checks every earlier structure's around it, and every chunk asks again.
  /// Cleared when it grows past [_candidatesKept].
  final Map<(int, int, int), PlacedStructure?> _candidates = {};
  static const int _candidatesKept = 4096;

  /// Worker-local LRU cache of 2D column heights/biomes/pools per (chunkX, chunkZ):
  /// cubic chunks share the same 2D surface column across all vertical layers, so
  /// caching avoids recomputing 7 noise fields × 400 cells for every Y band.
  final LinkedHashMap<(int, int), _Columns> _columnCache = LinkedHashMap();
  static const int _columnCacheMax = 256;

  _Columns _columnsFor(int chunkX, int chunkZ) {
    final key = (chunkX, chunkZ);
    final hit = _columnCache.remove(key);
    if (hit != null) {
      _columnCache[key] = hit;
      return hit;
    }
    final created = _Columns(this, chunkX * ChunkSize.sizeX, chunkZ * ChunkSize.sizeZ);
    if (_columnCache.length >= _columnCacheMax) {
      _columnCache.remove(_columnCache.keys.first);
    }
    _columnCache[key] = created;
    return created;
  }

  static const ScatterGrid _treeGrid = ScatterGrid(patch: 7, inset: 2, salt: 91);

  /// The four neighbours of a column, in the order a plant spreads.
  static const List<(int, int)> _sides = [(1, 0), (0, 1), (-1, 0), (0, -1)];

  /// How far outside a chunk a tree may stand and still reach into it.
  static const int _treeReach = 6;

  int _id(String name) {
    final id = _ids[name];
    if (id == null) throw ArgumentError.value(name, 'block', 'not in the game\'s block ids');
    return id;
  }

  _Biome _compileBiome(Biome b) {
    final pools = b.pools;
    return _Biome(
      b,
      top: _id(b.top),
      under: _id(b.under),
      ice: b.ice == null ? 0 : _id(b.ice!),
      trees: [
        for (final t in b.trees)
          (
            spec: t,
            blocks: TreeBlocks(log: _id(t.log), leaves: _id(t.leaves), vines: t.vines == null ? 0 : _id(t.vines!)),
          ),
      ],
      plants: [for (final p in b.plants) (spec: p, block: _id(p.block))],
      covers: [for (final c in b.covers) (spec: c, block: _id(c.block))],
      pools: pools == null
          ? null
          : (spec: pools, bed: _id(pools.bed), noise: simplexNoise(seed ^ 0x89ABCDE, 0.09 / pools.scale, 1)),
    );
  }

  /// The world's positional hash under [seed].
  int hash(int x, int y, int z) => worldHash(seed, x, y, z);

  /// The rolls of the structure at [site], the same its drawing took
  /// (`StructureSite.roll`): what a plan of it (`DungeonPlan.of`,
  /// `MinePlan.of`) is computed from.
  int Function(int salt) rollOf(PlacedStructure site) =>
      (salt) => worldHash(seed, site.x, salt, site.z);

  /// The first air cell above the ground of column ([x], [z]). In a cavern,
  /// the lowest floor above the sea: the first open cell over rock there, or
  /// just above the sea when the column has none.
  int surfaceHeight(int x, int z) {
    final planet = spec.planet;
    if (planet != null) return _planetTopAt(planet, x, z);
    if (spec.cavern != null) return _cavernFloor(_cavernColumn(x, z, List<bool>.filled(ChunkSize.legacyWorldHeight, false)));
    final plaza = spec.plaza;
    if (plaza == null) return _groundHeight(x, z);
    final d = plaza.distanceTo(x, z);
    if (d == 0) return plaza.height;
    if (d >= plaza.blend) return _groundHeight(x, z);
    final ease = smoothstep(0.0, plaza.blend.toDouble(), d.toDouble());
    return lerpd(plaza.height.toDouble(), _groundHeight(x, z).toDouble(), ease).round();
  }

  /// The surface height of open-sky column ([x], [z]) with no plaza.
  int _groundHeight(int x, int z) {
    final t = spec.terrain;
    final flat = t.flatHeight;
    if (flat != null) return flat;
    final xd = x.toDouble(), zd = z.toDouble();
    final land = smoothstep(-0.35, 0.15, _continental.getNoise2(xd, zd));
    var h = lerpd(t.lowland, t.highland, land);
    h += _hills.getNoise2(xd, zd) * (t.coastHills + (t.hills - t.coastHills) * land);
    final m = math.max(0.0, _mountainMask.getNoise2(xd, zd) - 0.25) / 0.75 * land;
    if (m > 0) h += m * (t.mountainBase + (_ridge.getNoise2(xd, zd) + 1.0) * 0.5 * t.mountainRidge);
    if (t.rivers) {
      final sea = spec.seaLevel;
      final rv = _river.getNoise2(xd, zd).abs();
      if (rv < 0.045 && h > sea - 3 && h < sea + 34) {
        final k = rv / 0.045;
        h = lerpd(sea - 3 + k * k * 2.0, h, k * k * k);
      }
    }
    if (_flats.isNotEmpty) h = _flatten(x, z, h);
    return _clampHeight(h);
  }

  static int _clampHeight(double h) => h.toInt().clamp(6, ChunkSize.legacyWorldHeight - 6);

  /// Ground [h] of column ([x], [z]) pressed by the first biome of [_flats]
  /// that would grow on it pressed, or [h] as it stands.
  double _flatten(int x, int z, double h) {
    final sea = spec.seaLevel;
    for (final b in _flats) {
      final f = b.spec.flats!;
      if (h < sea + 1 || h >= sea + f.reach) continue;
      final flat = sea + f.height + (h - sea - f.height) * f.keep;
      if (identical(_biomeFor(x, z, _clampHeight(flat)), b)) return flat;
    }
    return h;
  }

  _Biome _biomeFor(int x, int z, int h) {
    if (spec.plaza?.contains(x, z) ?? false) return _plazaBiome;
    for (final v in _volumes) {
      if (v.spec.contains(x, z, h)) return v.biome;
    }
    final sea = spec.seaLevel;
    if (h < sea - 2 && _ocean != null) return _ocean;
    final shore = h <= sea + 1;
    if (shore && _shores.isEmpty && _beach != null) return _beach;
    final xd = x.toDouble(), zd = z.toDouble();
    final t = _temperature.getNoise2(xd, zd) - math.max(0, h - 72) / 50.0;
    final hum = _humidity.getNoise2(xd, zd);
    if (shore) {
      for (final b in _shores) {
        if (b.spec.climate.contains(t, hum, h)) return b;
      }
      if (_beach != null) return _beach;
    }
    for (final b in _land) {
      if (b.spec.climate.contains(t, hum, h)) return b;
    }
    return _land.last;
  }

  /// The biome of column ([x], [z]).
  Biome biomeAt(int x, int z) {
    // Every planet face wears the world's fallback land biome (e.g. plains)
    // so multi-biome worlds with highlands/peaks first still wrap lush ground.
    if (spec.planet != null) return _land.last.spec;
    return _biomeFor(x, z, surfaceHeight(x, z)).spec;
  }

  /// Whether the rock at ([x], [y], [z]) is carved into a cave.
  bool isCave(int x, int y, int z) => spec.caves.enabled && _carved(x, y, z, surfaceHeight(x, z));

  /// The cave noise's say on ([x], [y], [z]) under surface [h], none near the
  /// plaza.
  bool _carved(int x, int y, int z, int h) {
    final plaza = spec.plaza;
    if (plaza != null && plaza.contains(x, z, plaza.clearing)) return false;
    return _caves.carved(x, y, z, h);
  }

  /// The structure of the spec named [name]; throws [ArgumentError] for none.
  StructureSpec structureNamed(String name) =>
      _byName[name] ?? (throw ArgumentError.value(name, 'name', 'no such structure'));

  /// The structures whose regions touch chunk ([chunkX], [chunkZ]).
  List<PlacedStructure> structuresNear(int chunkX, int chunkZ) => [
    for (var i = 0; i < _structures.length; i++)
      for (final (rx, rz) in _structures[i].grid.around(chunkX, chunkZ)) ?_site(i, rx, rz),
  ];

  /// Structure [i]'s site in region ([rx], [rz]), or null: none rolled there,
  /// or one within reach of an earlier structure's candidate.
  PlacedStructure? _site(int i, int rx, int rz) {
    final site = _candidate(i, rx, rz);
    if (site == null) return null;
    final reach = _structures[i].spec.structure.radius;
    for (var j = 0; j < i; j++) {
      final other = _structures[j];
      final d = reach + other.spec.structure.radius;
      final span = other.grid.span;
      for (var oz = floorDiv(site.z - d, span); oz <= floorDiv(site.z + d, span); oz++) {
        for (var ox = floorDiv(site.x - d, span); ox <= floorDiv(site.x + d, span); ox++) {
          final o = _candidate(j, ox, oz);
          if (o != null && (o.x - site.x).abs() <= d && (o.z - site.z).abs() <= d) return null;
        }
      }
    }
    return site;
  }

  /// Structure [i]'s candidate in region ([rx], [rz]): rolled by the region's
  /// hash, on land, on one of its biomes; earlier structures not asked.
  PlacedStructure? _candidate(int i, int rx, int rz) {
    final key = (i, rx, rz);
    if (_candidates.containsKey(key)) return _candidates[key];
    if (_candidates.length >= _candidatesKept) _candidates.clear();
    return _candidates[key] = _roll(_structures[i].spec, _structures[i].grid, rx, rz);
  }

  PlacedStructure? _roll(StructureSpec s, StructureGrid grid, int rx, int rz) {
    final h = grid.hashOf(seed, rx, rz);
    if ((h >> 16) % 10000 >= (s.chance * 10000).round()) return null;
    final span = grid.span;
    final margin = s.structure.radius + 1;
    final sx = rx * span + margin + h % (span - 2 * margin);
    final sz = rz * span + margin + (h >> 8) % (span - 2 * margin);
    final plaza = spec.plaza;
    if (plaza != null && plaza.contains(sx, sz, plaza.structureClearing)) return null;
    final surface = surfaceHeight(sx, sz);
    if (surface <= spec.seaLevel + 1) return null;
    final allowed = s.biomes;
    if (allowed != null && !allowed.contains(_biomeFor(sx, sz, surface).spec.name)) return null;
    return (name: s.name, x: sx, y: surface - s.structure.depth, z: sz);
  }

  /// Whether ([x], [y], [z]) of a cavern is open: between floor and roof,
  /// where the noise is over the threshold, the slab kept solid near both.
  bool _cavernOpen(int x, int y, int z) {
    final c = spec.cavern!;
    if (y <= c.floor || y >= c.roof) return false;
    final n = _slab.getNoise3(x.toDouble(), y * 1.4, z.toDouble());
    var edge = 0.0;
    if (y < c.floor + 6) edge = (c.floor + 6 - y) / 6.0;
    if (y > c.roof - 8) edge = math.max(edge, (y - (c.roof - 8)) / 8.0);
    return n - edge * 0.6 > c.threshold;
  }

  /// Fills [open] with which cells of cavern column ([x], [z]) are open.
  List<bool> _cavernColumn(int x, int z, List<bool> open) {
    for (var y = 0; y < open.length; y++) {
      open[y] = _cavernOpen(x, y, z);
    }
    return open;
  }

  /// The lowest floor above the sea in a cavern column [open].
  int _cavernFloor(List<bool> open) {
    final c = spec.cavern!;
    for (var y = math.max(spec.seaLevel + 1, c.floor + 1); y < c.roof; y++) {
      if (open[y] && !open[y - 1]) return y;
    }
    return spec.seaLevel + 1;
  }

  /// [dimension] is a router's ([DimensionGenerator]): one spec is one
  /// dimension.
  @override
  Uint8List generateIn(int chunkX, int cubeY, int chunkZ, int dimension) {
    final blocks = Uint8List(ChunkSize.volume);
    // A planet world generates its solid body in every cube band, including
    // the ones under y=0 that an open-sky world leaves empty.
    if (spec.planet != null) {
      _generatePlanet(blocks, ChunkWriter(blocks, chunkX, chunkZ, cubeY: cubeY));
      return blocks;
    }
    // A legacy-height world has nothing below y=0: cubes under the bedrock row
    // are all air (the rock tables and height clamps assume rows 0..127).
    if (cubeY < 0) return blocks;
    final w = ChunkWriter(blocks, chunkX, chunkZ, cubeY: cubeY);
    
    // For cubic chunks, we only generate the 16x16x16 cube at (chunkX, cubeY, chunkZ).
    // The world generation logic needs to be adapted to work per-cube rather than per-column.
    // For now, use a simplified approach that generates terrain based on absolute Y position.
    
    if (spec.cavern != null) {
      // Everything above the cavern roof is open air.
      if (w.oy > spec.cavern!.roof) return blocks;
      _cavern(w);
    } else {
      final columns = _columnsFor(chunkX, chunkZ);
      final near = structuresNear(chunkX, chunkZ);
      // Fast-path: cubes well above the highest surface + tallest tree canopy
      // with no nearby structure are guaranteed 100% air.
      if (w.oy > columns.maxH + 28 && near.isEmpty) return blocks;
      _surface(w, columns);
      _decorate(w, columns, near);
    }
    
    for (var i = 0; i < _structures.length; i++) {
      final s = _structures[i];
      for (final (rx, rz) in s.grid.around(chunkX, chunkZ)) {
        final site = _site(i, rx, rz);
        if (site == null) continue;
        s.spec.structure.build(
          StructureSite(
            name: site.name,
            x: site.x,
            y: site.y,
            z: site.z,
            seed: seed,
            writer: w,
            block: _id,
            surfaceAt: surfaceHeight,
            isRock: _rockIds.contains,
            isLiquid: _liquidIds.contains,
          ),
        );
      }
    }
    return blocks;
  }

  /// The columns of a cavern: bedrock at y 0, the floor and the roof, rock
  /// and its ores between, the sea in the open cells up to its level, each
  /// floor its biome's top over its under, with its plants, and what hangs
  /// from the ceilings.
  void _cavern(ChunkWriter w) {
    final c = spec.cavern!;
    final sea = spec.seaLevel;
    final blocks = w.blocks;
    final oy = w.oy;
    // A cell of this cube's band is world row [oy, oy + sizeY): writes outside
    // it are dropped, so every cube draws only its own slice of the cavern.
    void put(int x, int wy, int z, int id) {
      if (id == 0 || wy < oy || wy >= oy + ChunkSize.sizeY) return;
      blocks[ChunkSize.index(x, wy - oy, z)] = id;
    }

    final open = List<bool>.filled(ChunkSize.legacyWorldHeight, false);
    for (var z = 0; z < ChunkSize.sizeZ; z++) {
      for (var x = 0; x < ChunkSize.sizeX; x++) {
        final wx = w.ox + x, wz = w.oz + z;
        _cavernColumn(wx, wz, open);
        final biome = _biomeFor(wx, wz, _cavernFloor(open));
        for (var y = 0; y <= c.roof; y++) {
          final int id;
          if (y == 0 || y == c.floor || y == c.roof) {
            id = _bedrock;
          } else if (open[y]) {
            id = y <= sea ? _water : 0;
          } else {
            id = _veinAt(y, wx, wz) ?? _rock[y];
          }
          put(x, y, z, id);
        }
        for (var y = math.max(sea, c.floor + 1); y < c.roof - 1; y++) {
          if (open[y] || !open[y + 1]) continue;
          // A floor: its biome's top over its under, and maybe a plant on it.
          put(x, y, z, _topAt(biome, wx, wz, y + 1));
          for (var k = 1; k <= biome.spec.underDepth && y - k > c.floor && !open[y - k]; k++) {
            put(x, y - k, z, biome.under);
          }
          final roll = hash(wx, y + 7, wz);
          var upTo = 0;
          for (final p in biome.plants) {
            upTo += p.spec.perMille;
            if (roll % 1000 >= upTo) continue;
            final tall = _tall(p.spec, roll);
            for (var i = 1; i <= tall && open[y + i] && y + i < c.roof; i++) {
              put(x, y + i, z, p.block);
            }
            break;
          }
        }
        for (var y = c.roof - 1; y > sea + 1; y--) {
          if (open[y] || !open[y - 1]) continue;
          // A ceiling: something may hang from it.
          final roll = hash(wx, y ^ 0x55, wz) % 1000;
          for (final h in _hangs) {
            if (roll >= h.upTo) continue;
            for (var i = 1; i <= h.height && open[y - i] && y - i > sea; i++) {
              put(x, y - i, z, h.block);
            }
            break;
          }
        }
      }
    }
  }

  /// The columns of an open-sky world: bedrock, rock (by stratum) and its
  /// ores, soil, the biome's top or cover, a pool's water over its bed, the
  /// sea, and the caves carved through.
  void _surface(ChunkWriter w, _Columns columns) {
    final blocks = w.blocks;
    final sea = spec.seaLevel;
    final oy = w.oy;
    for (var z = 0; z < ChunkSize.sizeZ; z++) {
      for (var x = 0; x < ChunkSize.sizeX; x++) {
        final wx = w.ox + x, wz = w.oz + z;
        final h = columns.height(wx, wz);
        final biome = columns.biome(wx, wz);
        final pool = biome.pools != null && columns.pool(wx, wz);
        final top = pool ? _water : _topAt(biome, wx, wz, h);
        final soil = h - 1 - biome.spec.underDepth;
        // World rows of this cube's band: comparisons stay in world space, so
        // every cube draws its own slice and the seams meet without a seam.
        for (var wy = oy; wy < oy + ChunkSize.sizeY && wy < ChunkSize.legacyWorldHeight; wy++) {
          var id = 0;
          if (wy == 0) {
            id = _bedrock;
          } else if (pool && wy == h - 2) {
            id = biome.pools!.bed;
          } else if (wy < soil) {
            id = _veinAt(wy, wx, wz) ?? _rock[wy];
          } else if (wy < h - 1) {
            id = biome.under;
          } else if (wy == h - 1) {
            id = top;
          } else if (wy <= sea) {
            id = wy == sea && biome.ice != 0 ? biome.ice : _water;
          }
          if (id != 0 &&
              id != _bedrock &&
              id != _water &&
              id != biome.ice &&
              wy > 1 &&
              spec.caves.enabled &&
              _carved(wx, wy, wz, h)) {
            id = wy <= spec.caves.lavaBelowY ? _lava : 0;
          }
          if (id != 0) blocks[ChunkSize.index(x, wy - oy, z)] = id;
        }
      }
    }
  }

  /// The ore veining cell ([x], [y], [z]) given its vein hash, honouring each
  /// ore's host-rock constraint: an ore whose `host` names a stratum block is
  /// dropped where that rock does not lie, leaving the plain stratum.
  int? _veinAt(int y, int wx, int wz) {
    final id = _ores.pick(y, hash(wx >> 1, y >> 1, wz >> 1), hash(wx, y, wz));
    if (id == null) return null;
    final host = _oreHosts[id];
    if (host != null && host != _rock[y]) return null;
    return id;
  }

  /// The planet's face elevation at tangent column ([colX], [colZ]): signed
  /// block offset relative to the nominal face (`halfBlocks`), ranging from
  /// `-_planetMaxCarve` (deep valleys/basins) up to `+_planetMaxPeak` (tall
  /// mountains). Returns 0 when this generator is not a planet.
  int planetReliefAt(int colX, int colZ) => spec.planet == null ? 0 : _planetReliefAt(colX, colZ);

  /// Samples the full surface column of a cubic planet face at tangent
  /// coordinates ([colX], [colZ]): signed [elevation], [biomeName], resolved
  /// [topBlockId], and whether the column is submerged under water ([isWater]).
  /// Used by both chunk generation and the realtime 3D Terrain Studio preview.
  ({int elevation, String biomeName, int topBlockId, bool isWater}) planetColumnAt(int colX, int colZ) {
    final p = spec.planet;
    if (p == null) {
      return (elevation: 0, biomeName: _land.last.spec.name, topBlockId: _land.last.top, isWater: false);
    }
    final elev = _planetReliefAt(colX, colZ);
    final isWater = p.seaOffset != null && elev < p.seaOffset!;
    final biome = _planetBiomeAt(colX, colZ, elev);
    final topBlockId = isWater
        ? (biome.ice != 0 ? biome.ice : _water)
        : _planetTopBlock(biome, colX, colZ, elev);
    return (
      elevation: elev,
      biomeName: isWater ? (_ocean?.spec.name ?? 'ocean') : biome.spec.name,
      topBlockId: topBlockId,
      isWater: isWater,
    );
  }

  /// The primary surface block id of a planet's faces (or 0 if not a planet).
  int get planetSurfaceBlockId => spec.planet == null ? 0 : _land.last.top;

  /// The subsurface block id of a planet's faces (or 0 if not a planet).
  int get planetSubsurfaceBlockId => spec.planet == null ? 0 : _land.last.under;

  /// Climate centroids `(temperature, humidity)` for weighted planet biome
  /// selection when [PlanetSpec.biomesEnabled] is true.
  static (double, double) _biomeCentroid(Biome b) {
    final c = b.climate;
    if (b.name == 'tundra') return (-0.75, 0.0);
    if (b.name == 'desert') return (0.68, -0.58);
    if (b.name == 'jungle') return (0.58, 0.65);
    if (b.name == 'swamp') return (0.20, 0.78);
    if (b.name == 'forest') return (-0.05, 0.52);
    if (b.name == 'plains') return (0.05, -0.15);
    final t = ((c.minTemperature ?? -0.5) + (c.maxTemperature ?? 0.5)) * 0.5;
    final h = ((c.minHumidity ?? -0.5) + (c.maxHumidity ?? 0.5)) * 0.5;
    return (t, h);
  }

  /// Picks the biome for planet tangent column ([colX], [colZ]) at signed
  /// [elevation].
  _Biome _planetBiomeAt(int colX, int colZ, int elevation) {
    final p = spec.planet!;
    if (!p.biomesEnabled) return _land.last;
    final xd = colX.toDouble(), zd = colZ.toDouble();
    final sea = p.seaOffset;
    if (sea != null && elevation < sea) {
      return _ocean ?? _land.last;
    }
    final altCool = math.max(0, elevation) * 0.012;
    final temp = (_planetTemp.getNoise2(xd, zd) + p.temperatureOffset - altCool).clamp(-1.0, 1.0);
    final humid = (_planetHumid.getNoise2(xd, zd) + p.humidityOffset).clamp(-1.0, 1.0);
    if (sea != null && elevation <= sea + 1) {
      for (final s in _shores) {
        if (s.spec.climate.contains(temp, humid, elevation)) return s;
      }
      return _beach ?? _land.last;
    }
    // High-altitude peaks biome (rocky cliffs + snowy summits).
    final peaksIdx = _land.indexWhere((b) => b.spec.name == 'peaks');
    if (peaksIdx >= 0) {
      final wPeaks = p.biomeWeights['peaks'] ?? 1.0;
      if (wPeaks > 0.001) {
        final peakBase = math.max(10.0, _planetAmp * 0.85 + p.mountainHeight * 0.32);
        final peakThreshold = (peakBase / wPeaks).clamp(6.0, 90.0);
        if (elevation >= peakThreshold) return _land[peaksIdx];
      }
    }
    // Weighted Voronoi in (temperature, humidity) space over non-peak land biomes.
    _Biome? best;
    var bestScore = -1e9;
    for (final b in _land) {
      if (b.spec.name == 'peaks') continue;
      final w = p.biomeWeights[b.spec.name] ?? 1.0;
      if (w <= 0.001) continue;
      final (ct, ch) = _biomeCentroid(b.spec);
      final dt = temp - ct;
      final dh = humid - ch;
      final score = -(dt * dt + dh * dh) + (w - 1.0) * 0.48;
      if (score > bestScore) {
        bestScore = score;
        best = b;
      }
    }
    return best ?? _land.last;
  }

  /// Surface block for planet biome [b] at tangent column ([colX], [colZ]) and
  /// signed [elevation] (adds alpine snow caps on high peaks).
  int _planetTopBlock(_Biome b, int colX, int colZ, int elevation) {
    final p = spec.planet!;
    if (b.spec.name == 'peaks') {
      final snowLine = math.max(14, (_planetAmp + p.mountainHeight * 0.58).round());
      if (elevation >= snowLine) {
        for (final c in b.covers) {
          if (c.spec.minHeight != null) return c.block;
        }
      }
      return b.top;
    }
    return _topAt(b, colX, colZ, p.halfBlocks + elevation);
  }

  /// The planet's face elevation at column ([colX], [colZ]): signed offset
  /// relative to `halfBlocks`, from `-_planetMaxCarve` to `+_planetMaxPeak`.
  int _planetReliefAt(int colX, int colZ) {
    final p = spec.planet!;
    final xd = colX.toDouble(), zd = colZ.toDouble();
    final v = _planetRelief.getNoise2(xd, zd);
    var h = ((v + 1.0) * 0.5) * _planetAmp;
    if (p.mountainHeight > 0 && p.mountainFrequency > 0) {
      final mask = (_planetMountainMask.getNoise2(xd, zd) + 1.0) * 0.5;
      final threshold = (1.0 - p.mountainFrequency).clamp(0.0, 0.99);
      if (mask > threshold) {
        final m = smoothstep(threshold, math.min(1.0, threshold + 0.35), mask);
        final r = ((_planetMountainRidge.getNoise2(xd, zd) + 1.0) * 0.5).clamp(0.0, 1.0);
        final sharp = p.mountainSharpness.clamp(0.5, 3.0);
        h += m * math.pow(r, sharp) * p.mountainHeight;
      }
    }
    if (p.valleyDepth > 0) {
      final vn = (_planetValley.getNoise2(xd, zd) + 1.0) * 0.5;
      final carve = smoothstep(0.55, 0.12, vn);
      h -= carve * p.valleyDepth;
    }
    return h.round().clamp(-_planetMaxCarve, _planetMaxPeak);
  }

  /// The y of the first air cell above a planet's top (+Y) face at column
  /// ([x], [z]) — where a game spawns and where light enters, one over the
  /// ground as in an open-sky world. Columns past the body's edge answer 1:
  /// open space, nothing to stand on.
  int _planetTopAt(PlanetSpec p, int x, int z) {
    final bound = p.halfBlocks + _planetMaxPeak;
    if ((x - p.cx).abs() > bound || (z - p.cz).abs() > bound) return 1;
    final elev = _planetReliefAt(x - p.cx, z - p.cz);
    final top = p.seaOffset != null && elev < p.seaOffset! ? p.seaOffset! : elev;
    return p.cy + p.halfBlocks + top + 1;
  }

  /// The cubic planet body: terrain wrapped over all six faces of a solid
  /// cube, space — air — everywhere outside it. Every cell stands on the face
  /// its dominant axis names; that face's tangent coordinates pick its relief,
  /// mountain height, valley depth, water level, and biome, and depth picks
  /// soil, then ore-veined strata by radius, then the core.
  void _generatePlanet(Uint8List blocks, ChunkWriter w) {
    final p = spec.planet!;
    final half = p.halfBlocks;
    final bound = half + _planetMaxPeak;
    final coreR = p.coreRadius;
    final deepRockR = half - _planetMaxCarve - 6;
    final seaR = p.seaOffset == null ? -1 : half + p.seaOffset!;
    final ox = w.ox, oy = w.oy, oz = w.oz;
    // Fast-path: cube completely outside the planet's bounding cube is 100% space.
    if (ox > p.cx + bound ||
        ox + ChunkSize.sizeX - 1 < p.cx - bound ||
        oy > p.cy + bound ||
        oy + ChunkSize.sizeY - 1 < p.cy - bound ||
        oz > p.cz + bound ||
        oz + ChunkSize.sizeZ - 1 < p.cz - bound) {
      return;
    }
    // Fast-path: cube completely inside the solid core needs no per-cell loop.
    final maxAx = math.max((ox - p.cx).abs(), (ox + ChunkSize.sizeX - 1 - p.cx).abs());
    final maxAy = math.max((oy - p.cy).abs(), (oy + ChunkSize.sizeY - 1 - p.cy).abs());
    final maxAz = math.max((oz - p.cz).abs(), (oz + ChunkSize.sizeZ - 1 - p.cz).abs());
    if (maxAx <= coreR && maxAy <= coreR && maxAz <= coreR) {
      blocks.fillRange(0, blocks.length, _planetCore);
      return;
    }
    for (var lz = 0; lz < ChunkSize.sizeZ; lz++) {
      for (var ly = 0; ly < ChunkSize.sizeY; ly++) {
        for (var lx = 0; lx < ChunkSize.sizeX; lx++) {
          final wx = ox + lx, wy = oy + ly, wz = oz + lz;
          final ax = wx - p.cx, ay = wy - p.cy, az = wz - p.cz;
          // The face this cell stands on: its dominant axis. Its magnitude is
          // the Chebyshev distance to the centre, so one test bounds the cube.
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
          if (m > bound) continue; // Space outside the body.
          if (m <= coreR) {
            blocks[ChunkSize.index(lx, ly, lz)] = _planetCore;
            continue;
          }
          if (m <= deepRockR) {
            // Deep underground rock: guaranteed below every possible valley/soil.
            final py = (m * (ChunkSize.legacyWorldHeight - 1)) ~/ bound;
            blocks[ChunkSize.index(lx, ly, lz)] = _veinAt(py, wx, wz) ?? _rock[py];
            continue;
          }
          // This face's column: tangent coordinates, fixed per axis so every
          // cube that shares a face agrees on it.
          final int colX, colZ;
          if (dAxis == 0) {
            colX = ay;
            colZ = az;
          } else if (dAxis == 1) {
            colX = ax;
            colZ = az;
          } else {
            colX = ax;
            colZ = ay;
          }
          final elev = _planetReliefAt(colX, colZ);
          final surfaceR = half + elev;
          if (m > surfaceR) {
            if (seaR >= 0 && m <= seaR) {
              final biome = _planetBiomeAt(colX, colZ, elev);
              blocks[ChunkSize.index(lx, ly, lz)] = (m == seaR && biome.ice != 0) ? biome.ice : _water;
            }
            continue;
          }
          final under = surfaceR - m;
          final biome = _planetBiomeAt(colX, colZ, elev);
          final int id;
          if (under == 0) {
            id = _planetTopBlock(biome, colX, colZ, elev);
          } else if (under <= biome.spec.underDepth) {
            id = biome.under;
          } else {
            final py = (m * (ChunkSize.legacyWorldHeight - 1)) ~/ bound;
            id = _veinAt(py, wx, wz) ?? _rock[py];
          }
          blocks[ChunkSize.index(lx, ly, lz)] = id;
        }
      }
    }
  }

  /// The surface block of [b]'s column ([wx], [wz]) with surface height [h]:
  /// the first cover whose window holds [h] and whose roll hits, or its top.
  int _topAt(_Biome b, int wx, int wz, int h) {
    for (var i = 0; i < b.covers.length; i++) {
      final c = b.covers[i].spec;
      if ((c.minHeight != null && h < c.minHeight!) || (c.maxHeight != null && h > c.maxHeight!)) continue;
      if (c.perMille < 1000 && hash(floorDiv(wx, c.patch), 0x3C0 + i, floorDiv(wz, c.patch)) % 1000 >= c.perMille) {
        continue;
      }
      return b.covers[i].block;
    }
    return b.top;
  }

  /// Whether column ([wx], [wz]) of [columns] is a pool: its biome has pools,
  /// it stands above the sea where the pool noise runs high, no neighbour
  /// stands lower and no cave opens under the bed or beside the water.
  bool _isPool(_Columns columns, int wx, int wz) {
    final pools = columns.biome(wx, wz).pools;
    if (pools == null) return false;
    final h = columns.height(wx, wz);
    if (h <= spec.seaLevel) return false;
    if (pools.noise.getNoise2(wx.toDouble(), wz.toDouble()) <= pools.spec.threshold) return false;
    final caves = spec.caves.enabled;
    if (caves && _carved(wx, h - 2, wz, h)) return false;
    for (final (dx, dz) in _sides) {
      final nh = columns.height(wx + dx, wz + dz);
      if (nh < h) return false;
      if (caves && _carved(wx + dx, h - 1, wz + dz, nh)) return false;
    }
    return true;
  }

  /// Whether a neighbour of column ([wx], [wz]), ground [h], is water at the
  /// surface no more than a block under its ground: the sea, a river, a pool.
  bool _byWater(_Columns columns, int wx, int wz, int h) {
    final sea = spec.seaLevel;
    for (final (dx, dz) in _sides) {
      final nx = wx + dx, nz = wz + dz;
      final nh = columns.height(nx, nz);
      final water = nh <= sea ? sea : (columns.pool(nx, nz) ? nh - 1 : -1);
      if (water >= h - 2) return true;
    }
    return false;
  }

  /// Whether the ground block of column ([wx], [wz]), surface [h], is carved
  /// away to air: what `_surface` does to it, asked of the position alone.
  bool _groundGone(int wx, int h, int wz) {
    final y = h - 1;
    if (y <= 1 || !spec.caves.enabled || !_carved(wx, y, wz, h)) return false;
    return y > spec.caves.lavaBelowY || _lava == 0;
  }

  void _decorate(ChunkWriter w, _Columns columns, List<PlacedStructure> near) {
    final sea = spec.seaLevel;
    final plaza = spec.plaza;
    for (var z = -_treeReach; z < ChunkSize.sizeZ + _treeReach; z++) {
      for (var x = -_treeReach; x < ChunkSize.sizeX + _treeReach; x++) {
        final inside = x >= 0 && x < ChunkSize.sizeX && z >= 0 && z < ChunkSize.sizeZ;
        // A plant that spreads may reach in from the ring just outside.
        final plants = inside || (_spreads && x >= -1 && x <= ChunkSize.sizeX && z >= -1 && z <= ChunkSize.sizeZ);
        final wx = w.ox + x, wz = w.oz + z;
        if (plaza != null && plaza.contains(wx, wz, plaza.clearing)) continue; // nothing grows near the plaza
        final patch = _treeGrid.spotOf(seed, wx, wz);
        final tree = patch.x == wx && patch.z == wz;
        if (!plants && !tree) continue;
        final h = columns.height(wx, wz);
        if (h <= sea) continue; // nothing grows under the sea
        final biome = columns.biome(wx, wz);
        final pool = biome.pools != null && columns.pool(wx, wz);
        if (tree &&
            biome.trees.isNotEmpty &&
            patch.hash % 100 < biome.spec.treeChance &&
            !pool &&
            !(spec.caves.enabled && _carved(wx, h - 1, wz, h)) &&
            !_nearStructure(near, wx, wz)) {
          final t = _pickTree(biome, patch.hash >> 20);
          final below = t.spec.belowY;
          if (below == null || h < below) {
            final tall = t.spec.minHeight + (patch.hash >> 12) % (t.spec.maxHeight - t.spec.minHeight + 1);
            _canvas.begin(wx, h, wz);
            _drawTree(t.spec.shape, wx, h, wz, tall, patch.hash, t.blocks);
            _canvas.print(w);
          }
        }
        if (!plants || pool) continue; // nothing grows in a pool
        if (inside ? w.get(wx, h - 1, wz) == 0 : _groundGone(wx, h, wz)) continue;
        _plant(w, columns, x, h, z, wx, wz, biome);
      }
    }
  }

  /// The plant of column ([wx], [wz]), chunk-local ([x], [z]), on ground
  /// [h]: one roll, its biome's plants tried in order, a plant that seeks
  /// water skipped away from it, and a spreading one grown on the
  /// neighbours level with it too.
  void _plant(ChunkWriter w, _Columns columns, int x, int h, int z, int wx, int wz, _Biome biome) {
    final roll = hash(wx, 7, wz);
    var upTo = 0;
    for (final p in biome.plants) {
      final s = p.spec;
      if (s.byWater && !_byWater(columns, wx, wz, h)) continue;
      upTo += s.perMille;
      if (roll % 1000 >= upTo) continue;
      final tall = _tall(s, roll);
      _stand(w, x, h, z, p.block, tall);
      for (var k = 0; k < s.spread; k++) {
        if ((roll >> (14 + k)) & 1 != 0) continue;
        final (dx, dz) = _sides[k];
        final nx = wx + dx, nz = wz + dz;
        if (columns.height(nx, nz) != h || columns.pool(nx, nz) || _groundGone(nx, h, nz)) continue;
        _stand(w, x + dx, h, z + dz, p.block, tall);
      }
      break;
    }
  }

  /// How tall plant [s] stands for [roll].
  static int _tall(Plant s, int roll) =>
      s.maxHeight == s.height ? s.height : s.height + (roll >> 10) % (s.maxHeight - s.height + 1);

  /// A plant [tall] blocks high standing on world ground height [h] at
  /// chunk-local ([x], [z]), over air or a canopy.
  void _stand(ChunkWriter w, int x, int h, int z, int block, int tall) {
    for (var i = 0; i < tall; i++) {
      w.place(x, h + i - w.oy, z, block, over: _soft.contains);
    }
  }

  /// The tree of [b] that [roll] picks, by weight.
  static ({TreeSpec spec, TreeBlocks blocks}) _pickTree(_Biome b, int roll) {
    var r = roll % b.treeWeight;
    for (final t in b.trees) {
      r -= t.spec.weight;
      if (r < 0) return t;
    }
    throw StateError('a roll under the total weight picks a tree');
  }

  bool _nearStructure(List<PlacedStructure> near, int wx, int wz) {
    for (final s in near) {
      final clearing = _byName[s.name]!.structure.clearing;
      if (clearing == 0) continue; // dug under the trees, never through them
      final r = clearing + _treeReach;
      final dx = s.x - wx, dz = s.z - wz;
      if (dx * dx + dz * dz <= r * r) return true;
    }
    return false;
  }

  void _drawTree(TreeShape shape, int x, int y, int z, int tall, int hsh, TreeBlocks b) {
    switch (shape) {
      case TreeShape.oak:
        Trees.oak(_canvas, x, y, z, tall, hsh, b);
      case TreeShape.bigOak:
        Trees.bigOak(_canvas, x, y, z, tall, hsh, b);
      case TreeShape.spruce:
        Trees.spruce(_canvas, x, y, z, tall, b);
      case TreeShape.willow:
        Trees.willow(_canvas, x, y, z, tall, hsh, b);
      case TreeShape.jungle:
        Trees.jungle(_canvas, x, y, z, tall, hsh, b);
      case TreeShape.palm:
        Trees.palm(_canvas, x, y, z, tall, hsh, b);
    }
  }
}

/// A compiled [VolumeRegion]: its box and the biome it wears.
typedef _Volume = ({VolumeRegion spec, _Biome biome});

class _Biome {
  _Biome(
    this.spec, {
    required this.top,
    required this.under,
    required this.ice,
    required this.trees,
    required this.plants,
    required this.covers,
    required this.pools,
  }) : treeWeight = trees.fold(0, (sum, t) => sum + t.spec.weight);

  final Biome spec;
  final int top, under, ice;
  final List<({TreeSpec spec, TreeBlocks blocks})> trees;
  final int treeWeight;
  final List<({Plant spec, int block})> plants;
  final List<({Cover spec, int block})> covers;
  final ({Pools spec, int bed, FastNoiseLite noise})? pools;
}

/// The heights and biomes of one chunk's columns and a ring around them,
/// each worked out once (the surface, the plants and the pools all ask), and
/// which of them are pools, asked lazily. A column past the ring is worked
/// out every time it is asked.
class _Columns {
  _Columns(this._g, this.ox, this.oz) {
    var top = -0x3FFFFFFF;
    for (var z = 0; z < _sideZ; z++) {
      for (var x = 0; x < _sideX; x++) {
        final wx = ox - _ring + x, wz = oz - _ring + z;
        final h = _g.surfaceHeight(wx, wz);
        if (h > top) top = h;
        _heights[z * _sideX + x] = h;
        _biomes.add(_g._biomeFor(wx, wz, h));
      }
    }
    maxH = top;
  }

  /// Highest surface height anywhere in this column and its 2-cell ring.
  late final int maxH;

  static const int _ring = 2;
  static const int _sideX = ChunkSize.sizeX + 2 * _ring, _sideZ = ChunkSize.sizeZ + 2 * _ring;

  final SpecGenerator _g;

  /// World x and z of the chunk's first column.
  final int ox, oz;

  final Int32List _heights = Int32List(_sideX * _sideZ);
  final List<_Biome> _biomes = [];

  /// 0 not asked yet, 1 dry, 2 a pool.
  final Uint8List _pools = Uint8List(_sideX * _sideZ);

  int _index(int wx, int wz) {
    final x = wx - ox + _ring, z = wz - oz + _ring;
    if (x < 0 || x >= _sideX || z < 0 || z >= _sideZ) return -1;
    return z * _sideX + x;
  }

  /// The surface height of column ([wx], [wz]).
  int height(int wx, int wz) {
    final i = _index(wx, wz);
    return i < 0 ? _g.surfaceHeight(wx, wz) : _heights[i];
  }

  /// The biome of column ([wx], [wz]).
  _Biome biome(int wx, int wz) {
    final i = _index(wx, wz);
    return i < 0 ? _g._biomeFor(wx, wz, _g.surfaceHeight(wx, wz)) : _biomes[i];
  }

  /// Whether column ([wx], [wz]) is a pool.
  bool pool(int wx, int wz) {
    final i = _index(wx, wz);
    if (i < 0) return _g._isPool(this, wx, wz);
    if (_pools[i] == 0) _pools[i] = _g._isPool(this, wx, wz) ? 2 : 1;
    return _pools[i] == 2;
  }
}
