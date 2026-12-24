import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';
import 'package:voxel_engine/core.dart';
import 'package:voxel_engine/worldgen.dart';
import 'package:voxel_scene/voxel_scene.dart';

/// A rust-red outer cubic planet ("Mars") orbiting the star system's cubic Sun
/// on the stellar plane, with live per-face Sun-driven day/night shading.
class MarsBody {
  MarsBody._({
    required this.spec,
    required this.generator,
    required this.center,
    this.proxy,
    this.root,
  });

  /// Builds Mars using [baseSpec]'s block vocabulary and [table].
  factory MarsBody.forSystem({
    required WorldGenSpec baseSpec,
    required Map<String, int> blockIds,
    required VoxelBlockTable table,
    required int seed,
    required bool headless,
    required Vector3 initialCenter,
  }) {
    final marsPlanet = PlanetSpec(
      sideChunks: 10, // 160x160x160 cubic planet (half = 80 blocks)
      cx: 0,
      cy: 0,
      cz: 0,
      coreBlock: baseSpec.stone,
      reliefBlocks: 9,
      valleyDepth: 6,
      noiseScale: 0.65,
      octaves: 3,
      biomesEnabled: false,
      type: PlanetType.martian,
    );
    // Pick warm rusty-red / ochre blocks available in the game's registry.
    final surfaceBlock = blockIds.containsKey('hellstone')
        ? 'hellstone'
        : (blockIds.containsKey('sandstone')
            ? 'sandstone'
            : (blockIds.containsKey('sand') ? 'sand' : baseSpec.stone));
    final underBlock = blockIds.containsKey('dirt') ? 'dirt' : baseSpec.stone;
    final marsWorldSpec = WorldGenSpec(
      stone: baseSpec.stone,
      water: baseSpec.water,
      caves: CaveSpec.none,
      terrain: const TerrainRecipe(algorithm: NoiseType.cellular, gain: 0.50),
      biomes: [Biome('martian_regolith', top: surfaceBlock, under: underBlock)],
      planet: marsPlanet,
    );
    final marsSeed = seed ^ 0x4D415253;
    final gen = marsWorldSpec.compile(blockIds, marsSeed);
    PlanetProxyMesh? proxy;
    Node? root;
    if (!headless) {
      root = Node(name: 'MarsRoot')..position = initialCenter.clone();
      proxy = PlanetProxyMesh(
        generator: gen,
        table: table,
        fullResRadius: 128.0,
        gridPerFace: 24,
        alwaysShowProxy: true,
      );
      root.add(proxy.node);
    }
    return MarsBody._(
      spec: marsPlanet,
      generator: gen,
      center: initialCenter.clone(),
      proxy: proxy,
      root: root,
    );
  }

  /// Mars's cubic planet specification (in local coordinates).
  final PlanetSpec spec;

  /// Pure-Dart surface generator.
  final SpecGenerator generator;

  /// Current world-space orbital center relative to the active floating origin.
  final Vector3 center;

  /// GPU orbital proxy mesh (null in headless tests).
  final PlanetProxyMesh? proxy;

  /// Scene root node (null headless).
  final Node? root;

  /// Root scene node, if not headless.
  Node? get node => root;

  /// Updates Mars's orbital position in the active floating frame.
  Vector3 setCenter(Vector3 newCenter) {
    final delta = newCenter - center;
    center.setFrom(newCenter);
    root?.position = center;
    return delta;
  }

  /// Approximate Chebyshev surface distance from [pos] to Mars.
  double surfaceDistance(Vector3 pos) {
    final dx = (pos.x - center.x).abs();
    final dy = (pos.y - center.y).abs();
    final dz = (pos.z - center.z).abs();
    final cheb = math.max(dx, math.max(dy, dz));
    return math.max(0.0, cheb - spec.halfBlocks);
  }

  /// Updates Mars's orbital transform and Sun-driven per-face day/night shading.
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
