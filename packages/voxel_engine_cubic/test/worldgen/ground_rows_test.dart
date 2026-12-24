import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:voxel_engine/core.dart';
import 'package:voxel_engine/worldgen.dart';

const List<String> _names = [
  'stone', 'deep', 'dirt', 'grass', 'snow', 'sand', 'water', 'mud', 'log', 'leaves', //
  'spruce', 'needles', 'cactus', 'melon', 'reeds', 'flower', 'bedrock', 'coal_ore', 'ice',
];
final Map<String, int> _ids = {for (var i = 0; i < _names.length; i++) _names[i]: i + 1};
int _id(String name) => _ids[name]!;

/// A flat world at height [height] over a sea at 10, no caves.
WorldGenSpec _flat(Biome biome, {int height = 20, List<Stratum> strata = const []}) => WorldGenSpec(
  terrain: TerrainRecipe.flat(height),
  seaLevel: 10,
  bedrock: 'bedrock',
  caves: CaveSpec.none,
  strata: strata,
  biomes: [biome],
);

/// A world's cubes under the old full-height column world: every cube of a
/// chunk column stacked into one buffer in `ChunkSize.index` order, so an
/// assertion written against rows below 128 reads exactly as it always did.
final Map<(SpecGenerator, int, int), Uint8List> _columns = {};

Uint8List _column(SpecGenerator g, int cx, int cz) =>
    _columns.putIfAbsent((g, cx, cz), () {
      final cubes = ChunkSize.legacyWorldHeight >> ChunkSize.shiftY;
      final out = Uint8List(ChunkSize.volume * cubes);
      for (var cy = 0; cy < cubes; cy++) {
        out.setRange(cy * ChunkSize.volume, (cy + 1) * ChunkSize.volume, g.generateIn(cx, cy, cz, 0));
      }
      return out;
    });

int _at(Uint8List c, int x, int y, int z) => c[ChunkSize.index(x, y, z)];

/// The block at world ([x], [y], [z]) of [g].
int _world(SpecGenerator g, int x, int y, int z) =>
    _at(_column(g, floorDiv(x, 16), floorDiv(z, 16)), x & 15, y, z & 15);

void main() {
  test('strata take the rock below their heights, the first that holds winning', () {
    final g = _flat(
      const Biome('plains', top: 'grass', under: 'dirt'),
      strata: const [Stratum('bedrock', belowY: 3), Stratum('deep', belowY: 10)],
    ).compile(_ids, 1);
    final c = _column(g, 0, 0);
    expect(_at(c, 4, 2, 4), _id('bedrock'));
    expect(_at(c, 4, 9, 4), _id('deep'));
    expect(_at(c, 4, 10, 4), _id('stone'));
  });

  test('ores vein a stratum as they vein stone', () {
    final g = WorldGenSpec(
      terrain: const TerrainRecipe.flat(60),
      caves: CaveSpec.none,
      strata: const [Stratum('deep', belowY: 30)],
      ores: const [Ore('coal_ore', share: 0.3)],
      biomes: const [Biome('plains', top: 'grass')],
    ).compile(_ids, 1);
    final c = _column(g, 0, 0);
    var deep = 0, coalDeep = 0;
    for (var i = 0; i < 256; i++) {
      for (var y = 1; y < 30; y++) {
        final id = _at(c, i % 16, y, i ~/ 16);
        if (id == _id('deep')) deep++;
        if (id == _id('coal_ore')) coalDeep++;
      }
    }
    expect(deep, greaterThan(0));
    expect(coalDeep, greaterThan(0));
  });

  test('a cover takes the top in its window of height', () {
    const snowy = Biome('peaks', top: 'grass', covers: [Cover('snow', minHeight: 20)]);
    const low = Biome('peaks', top: 'grass', covers: [Cover('snow', maxHeight: 19)]);
    expect(_at(_column(_flat(snowy).compile(_ids, 1), 0, 0), 3, 19, 3), _id('snow'));
    expect(_at(_column(_flat(low).compile(_ids, 1), 0, 0), 3, 19, 3), _id('grass'));
  });

  test('a cover rolls by patch: its share of the patches, each patch whole', () {
    const mud = Biome('swamp', top: 'grass', covers: [Cover('mud', perMille: 400, patch: 4)]);
    final g = _flat(mud).compile(_ids, 3);
    var covered = 0, patches = 0;
    for (var cz = 0; cz < 4; cz++) {
      for (var cx = 0; cx < 4; cx++) {
        final c = _column(g, cx, cz);
        for (var pz = 0; pz < 16; pz += 4) {
          for (var px = 0; px < 16; px += 4) {
            final first = _at(c, px, 19, pz);
            for (var i = 0; i < 16; i++) {
              expect(_at(c, px + i % 4, 19, pz + i ~/ 4), first, reason: 'a patch is one roll');
            }
            patches++;
            if (first == _id('mud')) covered++;
          }
        }
      }
    }
    expect(covered / patches, inInclusiveRange(0.25, 0.55));
  });

  group('pools', () {
    const swamp = Biome(
      'swamp',
      top: 'grass',
      under: 'dirt',
      pools: Pools(bed: 'mud', threshold: 0.1),
    );

    test('lie one deep, water over the bed, wherever the noise runs high on level ground', () {
      final g = _flat(swamp).compile(_ids, 5);
      var pools = 0;
      for (var cx = 0; cx < 3; cx++) {
        final c = _column(g, cx, 0);
        for (var i = 0; i < 256; i++) {
          final x = i % 16, z = i ~/ 16;
          if (_at(c, x, 19, z) != _id('water')) continue;
          pools++;
          expect(_at(c, x, 18, z), _id('mud'));
          expect(_at(c, x, 20, z), 0);
        }
      }
      expect(pools, greaterThan(20));
    });

    test('never stand beside lower ground or over a cave, so the water stays put', () {
      const spec = WorldGenSpec(
        biomes: [
          Biome(
            'swamp',
            top: 'grass',
            under: 'dirt',
            pools: Pools(bed: 'mud', threshold: 0.1),
          ),
        ],
        ores: [Ore('coal_ore', share: 0.1)],
      );
      final g = spec.compile(_ids, 11);
      var pools = 0;
      for (var cx = -3; cx <= 3; cx++) {
        for (var cz = -3; cz <= 3; cz++) {
          final c = _column(g, cx, cz);
          for (var i = 0; i < 256; i++) {
            final x = i % 16, z = i ~/ 16, wx = cx * 16 + x, wz = cz * 16 + z;
            final h = g.surfaceHeight(wx, wz);
            if (h <= spec.seaLevel || _at(c, x, h - 1, z) != _id('water')) continue;
            pools++;
            expect(_at(c, x, h - 2, z), _id('mud'));
            for (final (dx, dz) in const [(1, 0), (-1, 0), (0, 1), (0, -1)]) {
              expect(g.surfaceHeight(wx + dx, wz + dz), greaterThanOrEqualTo(h));
              final nx = x + dx, nz = z + dz;
              if (nx < 0 || nx > 15 || nz < 0 || nz > 15) continue;
              expect(_at(c, nx, h - 1, nz), isNot(0), reason: 'a wall of ground or water beside a pool');
            }
          }
        }
      }
      expect(pools, greaterThan(0));
    });
  });

  test('trees are picked by weight', () {
    const wood = Biome(
      'wood',
      top: 'grass',
      treeChance: 100,
      trees: [
        TreeSpec.oak(log: 'log', leaves: 'leaves', weight: 3),
        TreeSpec.spruce(log: 'spruce', leaves: 'needles'),
      ],
    );
    final g = _flat(wood).compile(_ids, 9);
    var oaks = 0, spruces = 0;
    for (var cx = 0; cx < 6; cx++) {
      for (var cz = 0; cz < 6; cz++) {
        final c = _column(g, cx, cz);
        for (var i = 0; i < 256; i++) {
          final foot = _at(c, i % 16, 20, i ~/ 16);
          if (foot == _id('log')) oaks++;
          if (foot == _id('spruce')) spruces++;
        }
      }
    }
    expect(oaks + spruces, greaterThan(60));
    expect(oaks / (oaks + spruces), inInclusiveRange(0.62, 0.88));
  });

  test('a tree grows only on ground below its height', () {
    const high = Biome(
      'wood',
      top: 'grass',
      treeChance: 100,
      trees: [TreeSpec.oak(log: 'log', leaves: 'leaves', belowY: 20)],
    );
    final c = _column(_flat(high).compile(_ids, 9), 0, 0);
    expect(c.where((b) => b == _id('log')), isEmpty);
  });

  test('a plant stands its height to its most', () {
    const desert = Biome('desert', top: 'sand', plants: [Plant('cactus', perMille: 1000, height: 2, maxHeight: 3)]);
    final c = _column(_flat(desert).compile(_ids, 4), 0, 0);
    final heights = <int>{};
    for (var i = 0; i < 256; i++) {
      var tall = 0;
      while (_at(c, i % 16, 20 + tall, i ~/ 16) == _id('cactus')) {
        tall++;
      }
      heights.add(tall);
    }
    expect(heights, {2, 3});
  });

  test('a spreading plant grows on its neighbours too, across chunk borders', () {
    const jungle = Biome('jungle', top: 'grass', plants: [Plant('melon', perMille: 40, spread: 2)]);
    final g = _flat(jungle).compile(_ids, 6);
    final chunks = [for (var cx = 0; cx < 8; cx++) _column(g, cx, 0)];
    var paired = 0, acrossBorder = 0;
    for (var cx = 0; cx < chunks.length; cx++) {
      final c = chunks[cx];
      for (var i = 0; i < 256; i++) {
        final x = i % 16, z = i ~/ 16;
        if (_at(c, x, 20, z) != _id('melon')) continue;
        if (x < 15 && _at(c, x + 1, 20, z) == _id('melon')) paired++;
        if (z < 15 && _at(c, x, 20, z + 1) == _id('melon')) paired++;
        if (x == 15 && cx + 1 < chunks.length && _at(chunks[cx + 1], 0, 20, z) == _id('melon')) acrossBorder++;
      }
    }
    expect(paired, greaterThan(10));
    expect(acrossBorder, greaterThan(0), reason: 'a patch at a border is drawn by both chunks');
    // A melon on its own column's roll or a neighbour's, the same either side of a border.
    final g2 = _flat(jungle).compile(_ids, 6);
    expect(g2.generateIn(3, 0, 0, 0), _column(g2, 3, 0).sublist(0, ChunkSize.volume));
  });

  test('a plant that seeks water grows beside it, and away from it the next plant takes the roll', () {
    const marsh = Biome(
      'marsh',
      top: 'grass',
      under: 'dirt',
      pools: Pools(bed: 'mud', threshold: 0.1),
      plants: [Plant('reeds', perMille: 1000, byWater: true), Plant('flower', perMille: 1000)],
    );
    final g = _flat(marsh).compile(_ids, 5);
    bool water(int x, int z) => _world(g, x, 19, z) == _id('water');
    var reeds = 0, flowers = 0;
    for (var x = 1; x < 47; x++) {
      for (var z = 1; z < 15; z++) {
        final plant = _world(g, x, 20, z);
        if (water(x, z)) {
          expect(plant, 0, reason: 'nothing grows in a pool');
          continue;
        }
        final beside = water(x + 1, z) || water(x - 1, z) || water(x, z + 1) || water(x, z - 1);
        expect(plant, beside ? _id('reeds') : _id('flower'));
        beside ? reeds++ : flowers++;
      }
    }
    expect(reeds, greaterThan(0));
    expect(flowers, greaterThan(0));
  });

  test('a cavern refuses pools and plants that spread or seek water', () {
    WorldGenSpec cavern(Biome b) =>
        WorldGenSpec(cavern: const CavernSpec(), caves: CaveSpec.none, bedrock: 'bedrock', biomes: [b]);
    expect(
      () => cavern(
        const Biome(
          'b',
          top: 'sand',
          pools: Pools(bed: 'mud'),
        ),
      ).compile(_ids, 1),
      throwsArgumentError,
    );
    expect(
      () => cavern(const Biome('b', top: 'sand', plants: [Plant('melon', perMille: 1, spread: 1)])).compile(_ids, 1),
      throwsArgumentError,
    );
    expect(
      () =>
          cavern(const Biome('b', top: 'sand', plants: [Plant('reeds', perMille: 1, byWater: true)])).compile(_ids, 1),
      throwsArgumentError,
    );
  });

  test("a cavern's floors take their covers and its rock its strata", () {
    final g = const WorldGenSpec(
      cavern: CavernSpec(),
      caves: CaveSpec.none,
      seaLevel: 28,
      bedrock: 'bedrock',
      strata: [Stratum('deep', belowY: 40)],
      biomes: [
        Biome('b', top: 'sand', under: 'dirt', covers: [Cover('snow', minHeight: 60)]),
      ],
    ).compile(_ids, 3);
    final c = _column(g, 0, 0);
    var snowHigh = 0, sandHigh = 0, deep = 0, stoneDeep = 0;
    for (var i = 0; i < 256; i++) {
      for (var y = 8; y < 100; y++) {
        final id = _at(c, i % 16, y, i ~/ 16);
        if (id == _id('snow')) {
          expect(y, greaterThanOrEqualTo(59));
          snowHigh++;
        }
        if (id == _id('sand') && y >= 59) sandHigh++;
        if (y < 40 && id == _id('deep')) deep++;
        if (y < 40 && id == _id('stone')) stoneDeep++;
      }
    }
    expect(snowHigh, greaterThan(0));
    expect(sandHigh, 0);
    expect(deep, greaterThan(0));
    expect(stoneDeep, 0);
  });

  group('flats and shores', () {
    const desert = Biome('desert', top: 'sand', climate: Climate(minTemperature: 0.3, maxHumidity: 0.05));
    const plains = Biome('plains', top: 'grass', under: 'dirt');
    const beach = Biome('beach', top: 'sand');
    const ocean = Biome('ocean', top: 'dirt');
    const wet = Climate(minHumidity: 0.2);
    WorldGenSpec world(List<Biome> biomes, {List<Biome> shores = const []}) =>
        WorldGenSpec(caves: CaveSpec.none, biomes: biomes, ocean: ocean, beach: beach, shores: shores);
    // Every seventh column of a square 840 blocks a side.
    final columns = [
      for (var z = -420; z <= 420; z += 7)
        for (var x = -420; x <= 420; x += 7) (x, z),
    ];

    test('a biome with flats presses the low ground it would grow on, and nothing else', () {
      const swamp = Biome('swamp', top: 'mud', climate: wet, flats: Flats());
      final flat = world([desert, swamp, plains]).compile(_ids, 3);
      final raw = world([desert, const Biome('swamp', top: 'mud', climate: wet), plains]).compile(_ids, 3);
      var pressed = 0, deserts = 0;
      for (final (x, z) in columns) {
        final h = raw.surfaceHeight(x, z), f = flat.surfaceHeight(x, z);
        final biome = flat.biomeAt(x, z).name;
        if (biome == 'desert') deserts++;
        if (f != h) {
          pressed++;
          expect(biome, 'swamp', reason: 'only a swamp is pressed: ($x, $z)');
          expect(h, inInclusiveRange(47, 54), reason: 'from one over the sea to under nine');
          expect(f, inInclusiveRange(47, 50), reason: 'toward two over the sea, keeping 0.3 of the rest');
        } else if (biome == 'swamp' && h >= 49) {
          expect(h, greaterThan(54), reason: 'low swamp ground is pressed: ($x, $z) at $h');
        }
      }
      expect(pressed, greaterThan(50));
      expect(deserts, greaterThan(0));
    });

    test('a shore of its own takes the beach where its climate holds, and freezes its sea', () {
      const frozen = Biome(
        'frozen_shore',
        top: 'snow',
        under: 'sand',
        climate: Climate(maxTemperature: -0.2),
        ice: 'ice',
      );
      final g = world([plains], shores: [frozen]).compile(_ids, 5);
      final names = <String>{};
      var iced = 0;
      for (final (x, z) in columns) {
        final h = g.surfaceHeight(x, z);
        final biome = g.biomeAt(x, z).name;
        if (h > 47 || h < 44) {
          expect(biome, isNot('frozen_shore'), reason: 'a shore only on the shore: ($x, $z) at $h');
          continue;
        }
        names.add(biome);
        if (biome == 'frozen_shore' && h <= 46 && iced < 20) {
          iced++;
          expect(_world(g, x, 46, z), _id('ice'), reason: "the sea's surface");
          expect(_world(g, x, 45, z), h <= 45 ? _id('water') : _id('snow'));
        }
      }
      expect(names, {'frozen_shore', 'beach'});
      expect(iced, greaterThan(0));
    });

    test('only a land biome presses its ground; a cavern presses none', () {
      const pressed = Biome('low', top: 'mud', flats: Flats());
      expect(() => world([plains], shores: [pressed]).compile(_ids, 1), throwsArgumentError);
      expect(
        () => WorldGenSpec(biomes: const [plains], ocean: pressed).compile(_ids, 1),
        throwsA(isA<ArgumentError>().having((e) => e.name, 'name', 'flats')),
      );
      expect(
        () => const WorldGenSpec(biomes: [pressed], caves: CaveSpec.none, cavern: CavernSpec()).compile(_ids, 1),
        throwsArgumentError,
      );
    });
  });
}