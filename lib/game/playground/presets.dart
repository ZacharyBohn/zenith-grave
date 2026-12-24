// Terrain Playground presets: all worlds are cubic planets. Each preset layers
// planet size / mountain / valley / biome overrides over `world` with
// WorldGenSpec.copyWith instead of forking its biomes and ore tables.

import 'package:voxel_game/voxel_game.dart';

/// World presets for the Realtime Terrain Studio & new-world screen.
const Map<String, String> kWorldPresets = {
  'default': 'Balanced (8ch)',
  'flat_world': 'Flat World',
  'flat': 'Flat Planet (20ch)',
  'alpine': 'Alpine Peaks (12ch)',
  'archipelago': 'Archipelago (10ch)',
  'water_world': 'Water World (10ch)',
  'canyons': 'Canyons (12ch)',
  'frozen': 'Frozen (10ch)',
  'giant': 'Giant (32ch)',
  'compact': 'Compact (6ch)',
};

/// The world [base] shaped by preset [id]; an unknown id returns [base].
WorldGenSpec worldPreset(WorldGenSpec base, String id) {
  switch (id) {
    case 'flat_world':
      return base.copyWith(
        clearPlanet: true,
        terrain: const TerrainRecipe.flat(4),
        seaLevel: -64,
        biomes: const [
          Biome('plains', top: 'grass', under: 'dirt', underDepth: 3),
        ],
        ores: const [],
        strata: const [],
        structures: const [],
        caves: CaveSpec.none,
      );
    case 'flat':
      return base.copyWith(
        biomes: [
          for (final b in base.biomes) Biome(b.name, top: 'grass', under: 'dirt', underDepth: 1),
        ],
        ores: const [],
        strata: const [],
        caves: CaveSpec.none,
        planet: const PlanetSpec(
          sideChunks: 20,
          coreBlock: 'stone',
          reliefBlocks: 0,
          mountainHeight: 0,
          mountainFrequency: 0,
          valleyDepth: 0,
          seaOffset: null,
          biomesEnabled: false,
        ),
      );
    case 'compact':
      return base.copyWith(
        planet: const PlanetSpec(
          sideChunks: 6,
          coreBlock: 'gravity_core',
          reliefBlocks: 6,
          mountainHeight: 14,
          valleyDepth: 4,
          biomesEnabled: true,
        ),
      );
    case 'alpine':
      return base.copyWith(
        terrain: const TerrainRecipe(gain: 0.62),
        planet: const PlanetSpec(
          sideChunks: 12,
          coreBlock: 'gravity_core',
          reliefBlocks: 12,
          mountainHeight: 68,
          mountainFrequency: 0.72,
          mountainSharpness: 1.9,
          valleyDepth: 18,
          seaOffset: -6,
          noiseScale: 1.35,
          octaves: 4,
          biomeScale: 1.2,
          temperatureOffset: -0.2,
          biomeWeights: {'peaks': 1.8, 'tundra': 1.3, 'forest': 1.2, 'desert': 0.2},
          biomesEnabled: true,
        ),
      );
    case 'archipelago':
      return base.copyWith(
        planet: const PlanetSpec(
          sideChunks: 10,
          coreBlock: 'gravity_core',
          reliefBlocks: 10,
          mountainHeight: 26,
          mountainFrequency: 0.38,
          mountainSharpness: 1.3,
          valleyDepth: 22,
          seaOffset: 4,
          noiseScale: 0.9,
          octaves: 3,
          biomeScale: 1.1,
          temperatureOffset: 0.35,
          humidityOffset: 0.25,
          biomeWeights: {'jungle': 1.8, 'desert': 0.8, 'tundra': 0.0},
          biomesEnabled: true,
        ),
      );
    case 'water_world':
      return base.copyWith(
        terrain: const TerrainRecipe(algorithm: NoiseType.perlin, gain: 0.48),
        planet: const PlanetSpec(
          sideChunks: 10,
          coreBlock: 'gravity_core',
          reliefBlocks: 6,
          mountainHeight: 14,
          mountainFrequency: 0.20,
          mountainSharpness: 1.4,
          valleyDepth: 18,
          seaOffset: 5,
          noiseScale: 0.85,
          octaves: 3,
          biomeScale: 1.0,
          temperatureOffset: 0.35,
          humidityOffset: 0.65,
          biomeWeights: {'jungle': 1.5, 'desert': 1.2, 'tundra': 0.0, 'peaks': 0.2},
          biomesEnabled: true,
          type: PlanetType.waterWorld,
        ),
      );
    case 'canyons':
      return base.copyWith(
        terrain: const TerrainRecipe(algorithm: NoiseType.value, gain: 0.55),
        planet: const PlanetSpec(
          sideChunks: 12,
          coreBlock: 'gravity_core',
          reliefBlocks: 14,
          mountainHeight: 38,
          mountainFrequency: 0.55,
          mountainSharpness: 1.1,
          valleyDepth: 34,
          seaOffset: -14,
          noiseScale: 1.4,
          octaves: 3,
          biomeScale: 1.4,
          temperatureOffset: 0.5,
          humidityOffset: -0.5,
          biomeWeights: {'desert': 2.2, 'plains': 1.0, 'tundra': 0.0, 'swamp': 0.0},
          biomesEnabled: true,
        ),
      );
    case 'frozen':
      return base.copyWith(
        planet: const PlanetSpec(
          sideChunks: 10,
          coreBlock: 'gravity_core',
          reliefBlocks: 10,
          mountainHeight: 44,
          mountainFrequency: 0.60,
          mountainSharpness: 1.7,
          valleyDepth: 14,
          seaOffset: -2,
          noiseScale: 1.15,
          octaves: 4,
          biomeScale: 1.3,
          temperatureOffset: -0.85,
          biomeWeights: {'tundra': 2.4, 'peaks': 1.8, 'desert': 0.0, 'jungle': 0.0},
          biomesEnabled: true,
        ),
      );
    case 'giant':
      return base.copyWith(
        planet: const PlanetSpec(
          sideChunks: 32,
          coreBlock: 'gravity_core',
          reliefBlocks: 16,
          mountainHeight: 56,
          mountainFrequency: 0.50,
          mountainSharpness: 1.6,
          valleyDepth: 20,
          seaOffset: -2,
          noiseScale: 1.6,
          octaves: 4,
          biomeScale: 1.8,
          biomesEnabled: true,
        ),
      );
    default:
      return base.planet != null
          ? base
          : base.copyWith(
              planet: const PlanetSpec(
                sideChunks: 8,
                coreBlock: 'gravity_core',
                reliefBlocks: 8,
                mountainHeight: 20,
                valleyDepth: 8,
                seaOffset: -2,
                biomesEnabled: true,
              ),
            );
  }
}

/// The [VoxelGameSpec.worldFor] hook: applies the world preset to [base].
WorldGenSpec applyPreset(WorldGenSpec base, Map<String, String> options) {
  const envPreset = String.fromEnvironment('VOXEL_WORLDGEN');
  final chosen = options['worldgen'] ?? (envPreset.isNotEmpty ? envPreset : 'default');
  return worldPreset(base, chosen);
}
