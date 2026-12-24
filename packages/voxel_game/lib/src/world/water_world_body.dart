import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';
import 'package:voxel_engine/core.dart';
import 'package:voxel_engine/worldgen.dart';
import 'package:voxel_scene/voxel_scene.dart';

/// A sapphire ocean-covered cubic planet ([PlanetType.waterWorld]) orbiting
/// the star system's cubic Sun on the stellar plane, rendered via the unified
/// multi-tier LoD system (`LOD 4` distant system cube <-> `LOD 3` 6-face
/// relief proxy) with live per-face Sun-driven day/night shading so it is
/// visible from Earth, the Moon, Mars, and deep space.
class WaterWorldBody {
  WaterWorldBody._({
    required this.spec,
    required this.generator,
    required this.center,
    this.proxy,
    this.root,
  });

  /// Builds the Water World planet using [baseSpec]'s block vocabulary and [table].
  factory WaterWorldBody.forSystem({
    required WorldGenSpec baseSpec,
    required Map<String, int> blockIds,
    required VoxelBlockTable table,
    required int seed,
    required bool headless,
    required Vector3 initialCenter,
  }) {
    final waterPlanet = PlanetSpec(
      sideChunks: 10, // 160x160x160 cubic ocean planet (half = 80 blocks)
      cx: 0,
      cy: 0,
      cz: 0,
      coreBlock: baseSpec.stone,
      reliefBlocks: 6,
      mountainHeight: 14.0,
      mountainFrequency: 0.20,
      mountainSharpness: 1.4,
      valleyDepth: 18.0,
      seaOffset: 5,
      noiseScale: 0.85,
      octaves: 3,
      biomesEnabled: false,
      type: PlanetType.waterWorld,
    );
    // Warm tropical sand atolls & ocean-floor stone beneath the global sea.
    final islandTop = blockIds.containsKey('sand')
        ? 'sand'
        : (blockIds.containsKey('grass') ? 'grass' : baseSpec.stone);
    final islandUnder = blockIds.containsKey('sandstone')
        ? 'sandstone'
        : (blockIds.containsKey('dirt') ? 'dirt' : baseSpec.stone);
    final worldSpec = WorldGenSpec(
      stone: baseSpec.stone,
      water: baseSpec.water,
      caves: CaveSpec.none,
      terrain: const TerrainRecipe(algorithm: NoiseType.perlin, gain: 0.48),
      biomes: [Biome('ocean_atoll', top: islandTop, under: islandUnder)],
      planet: waterPlanet,
    );
    final worldSeed = seed ^ 0x57415452; // 'WATR'
    final gen = worldSpec.compile(blockIds, worldSeed);
    PlanetProxyMesh? proxy;
    Node? root;
    if (!headless) {
      root = Node(name: 'WaterWorldRoot')..position = initialCenter.clone();
      proxy = PlanetProxyMesh(
        generator: gen,
        table: table,
        fullResRadius: 128.0,
        gridPerFace: 24,
        alwaysShowProxy: true,
        hasAtmosphere: true,
      );
      root.add(proxy.node);
    }
    return WaterWorldBody._(
      spec: waterPlanet,
      generator: gen,
      center: initialCenter.clone(),
      proxy: proxy,
      root: root,
    );
  }

  /// The Water World's cubic planet specification (in local coordinates).
  final PlanetSpec spec;

  /// Pure-Dart surface generator.
  final SpecGenerator generator;

  /// Current world-space orbital center relative to the active floating origin.
  final Vector3 center;

  /// GPU orbital LoD proxy mesh (`LOD 3` + `LOD 4`, null in headless tests).
  final PlanetProxyMesh? proxy;

  /// Scene root node (null headless).
  final Node? root;

  /// Root scene node, if not headless.
  Node? get node => root;

  /// Active LoD tier of this celestial body (`LOD 3`, `LOD 4`, etc.).
  BodyLodTier? get lodTier => proxy?.controller?.tier;

  /// Updates the Water World's orbital position in the active floating frame.
  Vector3 setCenter(Vector3 newCenter) {
    final delta = newCenter - center;
    center.setFrom(newCenter);
    root?.position = center;
    return delta;
  }

  /// Approximate Chebyshev surface distance from [pos] to the Water World.
  double surfaceDistance(Vector3 pos) {
    final dx = (pos.x - center.x).abs();
    final dy = (pos.y - center.y).abs();
    final dz = (pos.z - center.z).abs();
    final cheb = math.max(dx, math.max(dy, dz));
    return math.max(0.0, cheb - spec.halfBlocks);
  }

  /// Gravity multiplier (`0.0` in space .. `0.85` near surface).
  double gravityStrengthAt(Vector3 pos) {
    final d = surfaceDistance(pos);
    if (d >= 260.0) return 0.0;
    if (d <= 60.0) return 0.85;
    final t = ((260.0 - d) / 200.0).clamp(0.0, 1.0);
    return 0.85 * t * t * (3.0 - 2.0 * t);
  }

  /// Updates the Water World's orbital transform, LoD tier, and Sun-driven shading.
  void update(
    double dt, {
    required Vector3 camera,
    required double skyLight,
    required bool visible,
    Vector3? sunDirection,
    bool alwaysDay = false,
  }) {
    final r = root;
    if (r == null) return;
    r.visible = visible;
    if (!visible) return;
    r.position = center;
    proxy?.update(
      dt,
      camera: camera - center,
      skyLight: math.max(0.75, skyLight),
      visible: visible,
      fullResReady: false,
      sunDirection: alwaysDay ? null : sunDirection,
    );
  }
}
