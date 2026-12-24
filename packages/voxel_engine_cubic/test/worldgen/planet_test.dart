// Cubic planets (PROJECT.md "Feature 2"): a [WorldGenSpec] carrying a
// [PlanetSpec] generates one solid body with the world's terrain wrapped over
// all six faces and space — air — everywhere outside it. These tests pin the
// geometry the game's gravity frame, spawn and arrival logic rely on:
// surfaceHeight answers the first air cell above each face like any other
// world, every face wears the land biome's surface, and the core sits at the
// centre.
import 'package:test/test.dart';
import 'package:voxel_engine/core.dart';
import 'package:voxel_engine/worldgen.dart';

const Map<String, int> _ids = {
  'stone': 1, 'dirt': 2, 'grass': 3, 'sand': 4, 'water': 5, 'log': 6, 'leaves': 7, //
  'coal_ore': 8, 'bedrock': 9, 'flower': 10, 'cobblestone': 11, 'lava': 12, 'ice': 13, 'snow': 14,
};

const WorldGenSpec _planetWorld = WorldGenSpec(
  bedrock: 'bedrock',
  caves: CaveSpec.none,
  biomes: [Biome('plains', top: 'grass', under: 'dirt')],
  planet: PlanetSpec(sideChunks: 4, reliefBlocks: 0), // flat faces at half = 32
);

/// Reads one world cell out of whatever cube band holds it. Chunks are 16³, so
/// a plain shift/index lands on the right band; negative cubes are ordinary
/// bands in a cubic world and scans may cross y=0 freely.
int _cell(SpecGenerator g, int x, int y, int z) =>
    g.generateIn(x >> 4, y >> 4, z >> 4, 0)[ChunkSize.index(x & 15, y & 15, z & 15)];

void main() {
  final g = _planetWorld.compile(_ids, 7);

  test('the body is a solid cube: core at the centre, no void anywhere inside', () {
    expect(_cell(g, 0, 0, 0), _ids['stone'], reason: 'the planet\u{2019}s core');
    // Cells scattered through the bounding cube (half = 32) are all body.
    for (final p in [(8, 8, 8), (-8, 31, -8), (31, -31, 0), (0, -32, 0), (32, 0, 32)]) {
      expect(_cell(g, p.$1, p.$2, p.$3) == 0 ? 'air at $p' : null, isNull);
    }
  });

  test('space outside the body is air, in every direction', () {
    for (final p in [(40, 0, 0), (-41, 5, -9), (0, 63, 7), (33, 33, 33), (100, -100, 100)]) {
      expect(_cell(g, p.$1, p.$2, p.$3), 0, reason: '$p must be space');
    }
    // A whole far cube band holds nothing at all.
    final far = g.generateIn(4, 1, 4, 0); // x 64..79, y 16..31: outside the body
    expect(far.any((b) => b != 0), isFalse);
  });

  test('surfaceHeight answers the first air cell above each face\u{2019}s ground', () {
    // Top (+Y) face at column (8, 8): flat relief puts its ground at y = 32,
    // so surfaceHeight is 33 — one over the ground, as in an open-sky world.
    var topSolid = -99;
    for (var y = 63; y >= -63; y--) {
      if (_cell(g, 8, y, 8) != 0) {
        topSolid = y;
        break;
      }
    }
    expect(topSolid, 32);
    expect(_cell(g, 8, topSolid, 8), _ids['grass'], reason: 'the land biome dresses the face');
    expect(_cell(g, 8, topSolid + 1, 8), 0);
    expect(g.surfaceHeight(8, 8), topSolid + 1);

    // Space columns answer the open-space sentinel, so a spawn search skips them.
    expect(g.surfaceHeight(500, 500), 1);
  });

  test('all six faces wear their surface and back onto space', () {
    for (var axis = 0; axis < 3; axis++) {
      for (final sign in [1, -1]) {
        // Walk inward from far out along the face's axis at an off-centre
        // tangent column: first solid is the grass surface, and everything
        // inside it up to deep body is solid — no stray holes on a flat planet.
        var found = false;
        for (var d = 63; d >= 20; d--) {
          final x = axis == 0 ? sign * d : 8;
          final y = axis == 1 ? sign * d : -8;
          final z = axis == 2 ? sign * d : 8;
          final solid = _cell(g, x, y, z);
          if (!found) {
            if (solid == 0) continue; // still space on the way in
            expect(solid, _ids['grass'], reason: 'face $axis$sign wears the land biome');
            found = true;
          } else {
            expect(solid != 0 ? null : 'hole inside face $axis$sign at depth $d', isNull);
          }
        }
        expect(found, isTrue, reason: 'face $axis$sign exists');
      }
    }
  });

  test('digging down from a face passes soil into rock and reaches the core', () {
    // Column (8, y, 8): grass on top, body beneath it — and walking in to the
    // centre lands in the core.
    expect(_cell(g, 8, 32, 8), _ids['grass']);
    final under = _cell(g, 8, 30, 8);
    expect(under, isNot(0));
    expect(under, isNot(_ids['grass']));
    expect(_cell(g, 1, 0, 1), _ids['stone'], reason: 'the core reaches the middle');
  });

  test('relief stands the ground proud of the face plane', () {
    final rough = const WorldGenSpec(
      bedrock: 'bedrock',
      caves: CaveSpec.none,
      biomes: [Biome('plains', top: 'grass', under: 'dirt')],
      planet: PlanetSpec(sideChunks: 4, reliefBlocks: 8), // amp = 8
    ).compile(_ids, 11);
    int? minH;
    int? maxH;
    for (var x = -20; x <= 20; x += 7) {
      final h = rough.surfaceHeight(x, 3);
      expect(h, inInclusiveRange(33, 41), reason: 'ground within half+relief at ($x,3)');
      minH = minH == null || h < minH ? h : minH;
      maxH = maxH == null || h > maxH ? h : maxH;
    }
    expect(maxH, greaterThan(minH!), reason: 'relief actually varies');
  });

  test('a planet world generates the same cells twice', () {
    final again = _planetWorld.compile(_ids, 7);
    for (final b in [(0, 0, 0), (2, 30, -5)]) {
      expect(again.generateIn(b.$1 >> 4, b.$2 >> 4, b.$3 >> 4, 0),
          orderedEquals(g.generateIn(b.$1 >> 4, b.$2 >> 4, b.$3 >> 4, 0)));
    }
  });

  test('a production-sized preset body: bedrock core, surface by scan', () {
    // The app's planet preset asks for a big body with a bedrock core; the
    // engine must build it at production size too. Relief is whatever hash
    // picks, so ground height is asserted against what was generated.
    final big = const WorldGenSpec(
      biomes: [Biome('plains', top: 'grass')],
      caves: CaveSpec.none,
      planet: PlanetSpec(sideChunks: 50, coreBlock: 'bedrock'), // half = 400
    ).compile(_ids, 3);
    expect(_cell(big, 0, 0, 0), _ids['bedrock'], reason: 'the core is bedrock');

    final sh = big.surfaceHeight(8, 8);
    var topSolid = -999;
    for (var y = 430; y >= 350; y--) {
      if (_cell(big, 8, y, 8) != 0) {
        topSolid = y;
        break;
      }
    }
    expect(topSolid, sh - 1, reason: 'surfaceHeight is one over the ground');
    expect(_cell(big, 8, topSolid, 8), _ids['grass']);
  });

  test('large mountains, deep valleys, and sea level shape planet terrain and fill water', () {
    final sculpted = const WorldGenSpec(
      caves: CaveSpec.none,
      ocean: Biome('ocean', top: 'sand'),
      beach: Biome('beach', top: 'sand'),
      biomes: [
        Biome('peaks', top: 'stone', covers: [Cover('snow', minHeight: 100)]),
        Biome('tundra', top: 'snow', under: 'dirt', climate: Climate.cold, ice: 'ice'),
        Biome('desert', top: 'sand', climate: Climate.hotDry),
        Biome('plains', top: 'grass', under: 'dirt'),
      ],
      planet: PlanetSpec(
        sideChunks: 8,
        reliefBlocks: 6,
        mountainHeight: 60,
        mountainFrequency: 0.75,
        mountainSharpness: 1.4,
        valleyDepth: 24,
        seaOffset: 2,
        biomesEnabled: true,
      ),
    ).compile(_ids, 42);

    var minE = 999;
    var maxE = -999;
    var waterCols = 0;
    (int, int)? sampleWater;
    for (var z = -60; z <= 60; z += 4) {
      for (var x = -60; x <= 60; x += 4) {
        final col = sculpted.planetColumnAt(x, z);
        if (col.elevation < minE) minE = col.elevation;
        if (col.elevation > maxE) maxE = col.elevation;
        if (col.isWater) {
          waterCols += 1;
          sampleWater ??= (x, z);
        }
      }
    }
    expect(maxE, greaterThan(20), reason: 'mountains rise well above base 6-block relief');
    expect(minE, lessThan(0), reason: 'valleys carve below the nominal face');
    expect(waterCols, greaterThan(0), reason: 'seaOffset floods carved basins');

    // Verify real 3D chunk generation actually places water in a flooded column.
    final (wx, wz) = sampleWater!;
    final seaY = sculpted.spec.planet!.halfBlocks + sculpted.spec.planet!.seaOffset!;
    final topWater = _cell(sculpted, wx, seaY, wz);
    expect(topWater, anyOf(_ids['water'], _ids['ice']), reason: 'sea cell is water or ice');
  });

  test('biomeWeights can disable a biome completely or make it dominate', () {
    WorldGenSpec withWeights(Map<String, double> weights) => WorldGenSpec(
          caves: CaveSpec.none,
          biomes: const [
            Biome('tundra', top: 'snow', under: 'dirt', climate: Climate.cold),
            Biome('desert', top: 'sand', climate: Climate.hotDry),
            Biome('forest', top: 'grass', under: 'dirt', climate: Climate.wet),
            Biome('plains', top: 'grass', under: 'dirt'),
          ],
          planet: PlanetSpec(
            sideChunks: 8,
            reliefBlocks: 6,
            biomeScale: 0.8,
            biomeWeights: weights,
            biomesEnabled: true,
          ),
        );

    int countDesert(SpecGenerator gen) {
      var n = 0;
      for (var z = -60; z <= 60; z += 4) {
        for (var x = -60; x <= 60; x += 4) {
          if (gen.planetColumnAt(x, z).biomeName == 'desert') n += 1;
        }
      }
      return n;
    }

    final noDesert = withWeights({'desert': 0.0}).compile(_ids, 99);
    final normalDesert = withWeights({'desert': 1.0}).compile(_ids, 99);
    final hugeDesert = withWeights({'desert': 2.8}).compile(_ids, 99);

    expect(countDesert(noDesert), 0, reason: 'weight 0.0 disables the biome completely');
    expect(countDesert(hugeDesert), greaterThan(countDesert(normalDesert)),
        reason: 'higher biome weight expands its surface share');
  });
}