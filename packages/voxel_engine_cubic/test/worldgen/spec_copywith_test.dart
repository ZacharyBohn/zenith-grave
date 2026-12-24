// WorldGenSpec.copyWith: every field replaceable, everything else passed
// through unchanged — the Terrain Playground's preset model relies on it.
import 'package:test/test.dart';
import 'package:voxel_engine/worldgen.dart';

WorldGenSpec _base() => const WorldGenSpec(
      biomes: [Biome('plains', top: 'grass', under: 'dirt')],
      seaLevel: 46,
      stone: 'stone',
    );

void main() {
  test('copyWith with nothing replaces nothing', () {
    final base = _base();
    final copy = base.copyWith();
    expect(copy.biomes, same(base.biomes));
    expect(copy.seaLevel, base.seaLevel);
    expect(copy.stone, base.stone);
    expect(copy.blockNames, base.blockNames);
  });

  test('copyWith replaces exactly what it is given', () {
    final base = _base();
    const ores = [Ore('coal_ore', share: 0.1)];
    final copy = base.copyWith(seaLevel: 30, stone: 'bedrock', ores: ores);
    expect(copy.seaLevel, 30);
    expect(copy.stone, 'bedrock');
    expect(identical(copy.ores, ores), isTrue);
    // The rest rides along untouched — a preset never forks the shipped data.
    expect(copy.biomes, same(base.biomes));
    expect(copy.terrain, same(base.terrain));
  });

  test('withPlaza and copyWith compose', () {
    final spec = _base().copyWith(seaLevel: 50).withPlaza(null);
    expect(spec.seaLevel, 50);
    expect(spec.plaza, isNull);
  });
}