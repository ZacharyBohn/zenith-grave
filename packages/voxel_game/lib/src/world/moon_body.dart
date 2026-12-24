import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';
import 'package:voxel_engine/core.dart';
import 'package:voxel_engine/worldgen.dart';
import 'package:voxel_scene/voxel_scene.dart';

/// A cubic Moon orbiting a cubic planet: cratered lunar surface rendered at
/// orbital range via a sealed [PlanetProxyMesh] (`LOD 3`) and seamlessly
/// upgraded to full-resolution 1×1 textured voxel chunks (`LOD 0`) via its own
/// lazy [VoxelChunkView] + [ChunkStreamer] + [ChunkWorkerPool] as the player
/// approaches and lands, with `0.35g` lunar gravity and exact 6-face surface
/// collision.
class MoonBody {
  MoonBody._({
    required this.spec,
    required this.worldSpec,
    required this.blockIds,
    required this.table,
    required this.moonSeed,
    required this.generator,
    required this.center,
    this.proxy,
    this.root,
    VoxelChunkView? chunkView,
    ChunkStreamer? streamer,
  })  : _chunkView = chunkView,
        _streamer = streamer;

  /// Builds a Moon orbiting [planet] using [baseSpec]'s block vocabulary and
  /// [table]. When [headless] is true, no GPU mesh or worker pool is created.
  factory MoonBody.forPlanet({
    required PlanetSpec planet,
    required WorldGenSpec baseSpec,
    required Map<String, int> blockIds,
    required VoxelBlockTable table,
    required int seed,
    required bool headless,
    Vector3? initialCenter,
  }) {
    // Initial orbital position on the star system's stellar plane (updated each
    // tick by StarSystem so the Moon revolves smoothly around the planet).
    final startCenter = initialCenter?.clone() ??
        Vector3(
          planet.cx + 580.0,
          planet.cy + 30.0,
          planet.cz - 760.0,
        );
    // Keep Moon chunks in Moon-local (0, 0, 0) integer coordinates so translating
    // `MoonRoot.position = center` orbits the entire full-res voxel Moon smoothly
    // every frame with zero chunk remeshing or physics drift.
    final moonPlanet = PlanetSpec(
      sideChunks: 10, // 160x160x160 cubic Moon (half = 80 blocks)
      cx: 0,
      cy: 0,
      cz: 0,
      coreBlock: baseSpec.stone,
      reliefBlocks: 7,
      valleyDepth: 5,
      noiseScale: 0.75,
      octaves: 3,
      biomesEnabled: false,
    );
    // Pick lunar surface blocks guaranteed to exist in the game's block registry.
    final surfaceBlock = blockIds.containsKey('gravel')
        ? 'gravel'
        : (blockIds.containsKey('cobblestone') ? 'cobblestone' : baseSpec.stone);
    final underBlock = blockIds.containsKey('cobblestone') ? 'cobblestone' : baseSpec.stone;
    final moonWorldSpec = WorldGenSpec(
      stone: baseSpec.stone,
      water: baseSpec.water,
      caves: CaveSpec.none,
      terrain: const TerrainRecipe(algorithm: NoiseType.cellular, gain: 0.55),
      biomes: [Biome('lunar_regolith', top: surfaceBlock, under: underBlock)],
      planet: moonPlanet,
    );
    final moonSeed = seed ^ 0x4D4F4F4E;
    final gen = moonWorldSpec.compile(blockIds, moonSeed);
    PlanetProxyMesh? proxy;
    Node? root;
    VoxelChunkView? chunkView;
    ChunkStreamer? streamer;
    if (!headless) {
      root = Node(name: 'MoonRoot')..position = startCenter.clone();
      proxy = PlanetProxyMesh(
        generator: gen,
        table: table,
        fullResRadius: 128.0,
        gridPerFace: 32,
        alwaysShowProxy: false,
        fadeStart: 85.0,
        fadeMid: 125.0,
        fadeEnd: 180.0,
      );
      chunkView = VoxelChunkView(rootName: 'MoonChunks', settleClear: 2)
        ..setLodFade(0.0)
        ..root.visible = false;
      streamer = ChunkStreamer(table: table, sink: chunkView, loadRadius: 6)..unloadRadius = 8;
      root
        ..add(proxy.node)
        ..add(chunkView.root);
    }
    return MoonBody._(
      spec: moonPlanet,
      worldSpec: moonWorldSpec,
      blockIds: Map<String, int>.unmodifiable(blockIds),
      table: table,
      moonSeed: moonSeed,
      generator: gen,
      center: startCenter,
      proxy: proxy,
      root: root,
      chunkView: chunkView,
      streamer: streamer,
    );
  }

  static ChunkGeneratorFactory _moonGeneratorFactory(
    WorldGenSpec worldSpec,
    Map<String, int> blockIds,
    int seed,
  ) =>
      () => DimensionGenerator([worldSpec], blockIds, seed);

  /// The Moon's cubic planet specification.
  final PlanetSpec spec;

  /// World generation spec for the Moon's full-res 1×1 voxel chunks.
  final WorldGenSpec worldSpec;

  /// Block id map shared with the parent world.
  final Map<String, int> blockIds;

  /// Block visual/collision table shared with the parent world.
  final VoxelBlockTable table;

  /// Deterministic seed for the Moon's terrain.
  final int moonSeed;

  /// Pure-Dart cratered surface generator (shared between mesh & collision).
  final SpecGenerator generator;

  /// World-space center of the Moon.
  final Vector3 center;

  /// GPU orbital proxy mesh (null in headless tests).
  final PlanetProxyMesh? proxy;

  /// Combined scene root holding both the orbital proxy and full-res chunks.
  final Node? root;

  final VoxelChunkView? _chunkView;
  final ChunkStreamer? _streamer;
  ChunkWorkerPool? _pool;
  bool _poolStarting = false;
  bool _poolReady = false;
  bool _disposed = false;

  /// Lunar gravity multiplier relative to home planet gravity (~0.35g).
  static const double gravityScale = 0.35;

  /// Altitude above the Moon's surface where lunar gravity captures a ship.
  static const double gravityCaptureAltitude = 240.0;

  /// Distance from Moon surface at which full-res 1×1 chunk workers spin up
  /// so lunar craters are already meshed before the smooth crossfade begins.
  static const double fullResStreamDistance = 420.0;

  /// Root scene node, if not headless.
  Node? get node => root;

  /// Number of non-empty full-res 1×1 voxel chunk meshes currently loaded on
  /// the Moon (0 while far away or headless).
  int get fullResMeshCount => _streamer?.nonEmptyMeshCount ?? 0;

  /// True while full-resolution 1×1 voxel chunks are visible on the Moon.
  bool get showingFullRes => _chunkView?.root.visible ?? false;

  /// Approximate distance from [pos] to the Moon's nominal surface.
  double surfaceDistance(Vector3 pos) {
    final dx = (pos.x - center.x).abs();
    final dy = (pos.y - center.y).abs();
    final dz = (pos.z - center.z).abs();
    final cheb = math.max(dx, math.max(dy, dz));
    return math.max(0.0, cheb - spec.halfBlocks);
  }

  /// Lunar gravity strength `0..gravityScale` at [pos] (smoothly tapers to 0
  /// past [gravityCaptureAltitude]).
  double gravityStrengthAt(Vector3 pos) {
    final alt = surfaceDistance(pos);
    if (alt >= gravityCaptureAltitude) return 0.0;
    if (alt <= 90.0) return gravityScale;
    final t = ((alt - 90.0) / (gravityCaptureAltitude - 90.0)).clamp(0.0, 1.0);
    final smooth = 1.0 - t * t * (3.0 - 2.0 * t);
    return gravityScale * smooth;
  }

  /// Moves the Moon to [newCenter] along its orbit and returns the world-space
  /// displacement (`newCenter - oldCenter`) so bodies inside the Moon's gravity
  /// well ride smoothly along with the orbiting lunar surface.
  Vector3 setCenter(Vector3 newCenter) {
    final delta = newCenter - center;
    center.setFrom(newCenter);
    root?.position = center;
    return delta;
  }

  /// Fractional orbital carry weight (`0..1`) at [pos]: `1.0` near/on the Moon's
  /// surface (`alt <= 120m`), tapering smoothly to `0.0` at [gravityCaptureAltitude].
  double orbitalCarryWeightAt(Vector3 pos) {
    final alt = surfaceDistance(pos);
    if (alt >= gravityCaptureAltitude) return 0.0;
    if (alt <= 120.0) return 1.0;
    final t = ((alt - 120.0) / (gravityCaptureAltitude - 120.0)).clamp(0.0, 1.0);
    return 1.0 - t * t * (3.0 - 2.0 * t);
  }

  /// Resolves solid collision of a body at [pos] with velocity [vel] against
  /// the Moon's 6-face cratered 1×1 voxel surface. Returns true if resting on
  /// the Moon's surface.
  bool resolveSurface(Vector3 pos, Vector3 vel) {
    final ax = pos.x - center.x;
    final ay = pos.y - center.y;
    final az = pos.z - center.z;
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
    final maxBound = spec.halfBlocks + spec.maxPeakBlocks + 3.0;
    if (m > maxBound) return false;

    final fx = ax.floor();
    final fy = ay.floor();
    final fz = az.floor();
    final int colX, colZ;
    if (dAxis == 0) {
      colX = fy;
      colZ = fz;
    } else if (dAxis == 1) {
      colX = fx;
      colZ = fz;
    } else {
      colX = fx;
      colZ = fy;
    }
    final sign = (dAxis == 0 ? ax : (dAxis == 1 ? ay : az)) >= 0 ? 1.0 : -1.0;
    // Match SpecGenerator._generatePlanet voxel extents exactly:
    // on +faces cell `center + surfaceR` extends to `center + surfaceR + 1.0`;
    // on -faces cell `center - surfaceR` extends to `center - surfaceR`.
    final surfaceCells = spec.halfBlocks + generator.planetReliefAt(colX, colZ);
    final outerRadius = sign > 0 ? surfaceCells + 1.0 : surfaceCells.toDouble();
    if (m > outerRadius + 0.05) return false;

    if (dAxis == 0) {
      pos.x = center.x + sign * outerRadius;
      if (vel.x * sign < 0) vel.x = 0.0;
    } else if (dAxis == 1) {
      pos.y = center.y + sign * outerRadius;
      if (vel.y * sign < 0) vel.y = 0.0;
    } else {
      pos.z = center.z + sign * outerRadius;
      if (vel.z * sign < 0) vel.z = 0.0;
    }
    return true;
  }

  void _ensureWorkers() {
    if (_poolReady || _poolStarting || _disposed || _streamer == null) return;
    _poolStarting = true;
    final pool = ChunkWorkerPool(
      ChunkWorkerConfig(
        generator: _moonGeneratorFactory(worldSpec, blockIds, moonSeed),
        table: table,
        planetCenter: IVec3(spec.cx, spec.cy, spec.cz),
      ),
      workers: 3,
    );
    pool.start().then((_) {
      if (_disposed) {
        pool.dispose();
        return;
      }
      _pool = pool;
      _streamer!.jobs = pool;
      _poolReady = true;
      _poolStarting = false;
    }).catchError((_) {
      _poolStarting = false;
    });
  }

  /// Centers the Moon's 3D chunk window on the Moon's core (`loadRadius = 6`
  /// covers `±96` blocks from center, enclosing 100% of the `±87`-block Moon
  /// on all 6 faces simultaneously with zero far-edge holes or orbit churn).
  ChunkPos _focusChunkFor(Vector3 camera) =>
      ChunkStreamer.chunkOfXYZ(spec.cx, spec.cy, spec.cz);

  /// Updates the Moon's full-res voxel streamer, orbital proxy LoD, and
  /// Sun-driven lunar day/night lighting for [camera].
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
    final localCamera = camera - center;
    final surfDist = surfaceDistance(camera);

    // Keep MoonChunks base skylight balanced so DayNightSky's directional
    // SunLight creates crisp sunlit vs night faces on LOD 0 without clashing
    // with per-face Sun-shaded LOD 3 during the 125..180m crossfade.
    double lunarLit;
    if (alwaysDay || sunDirection == null || sunDirection.length2 < 1e-6) {
      lunarLit = math.max(0.75, skyLight);
    } else {
      final sDir = sunDirection.normalized();
      final ax = localCamera.x, ay = localCamera.y, az = localCamera.z;
      final Vector3 faceUp;
      if (ax.abs() >= ay.abs() && ax.abs() >= az.abs()) {
        faceUp = Vector3(ax >= 0 ? 1.0 : -1.0, 0.0, 0.0);
      } else if (ay.abs() >= az.abs()) {
        faceUp = Vector3(0.0, ay >= 0 ? 1.0 : -1.0, 0.0);
      } else {
        faceUp = Vector3(0.0, 0.0, az >= 0 ? 1.0 : -1.0);
      }
      final elev = sDir.dot(faceUp);
      final day = (elev * 3.0 + 0.15).clamp(0.0, 1.0);
      // Close to surface (< 110m): full day/night contrast for walking/landing.
      // At orbital crossfade (> 125m): keep neutral skylight so sunlit adjacent
      // faces match LOD 3 cleanly during Bayer dither crossfade.
      final closeBlend = (1.0 - ((surfDist - 95.0) / 40.0).clamp(0.0, 1.0));
      final surfaceLit = 0.32 + 0.68 * day;
      lunarLit = surfaceLit * closeBlend + 0.78 * (1.0 - closeBlend);
    }

    var fullResReady = false;
    final streamer = _streamer;
    final view = _chunkView;
    if (streamer != null && view != null) {
      view.setSkyIntensity(lunarLit);
      if (surfDist <= fullResStreamDistance) {
        _ensureWorkers();
        if (_poolReady) {
          final focus = _focusChunkFor(localCamera);
          streamer.updateAround(focus);
          streamer.update();
          final buildNear = ChunkStreamer.chunkOfXYZ(
            localCamera.x.floor(),
            localCamera.y.floor(),
            localCamera.z.floor(),
          );
          view.rebuild(buildNear);
        }
      }
      // Pre-stream all 6 faces of the Moon before the crossfade band so once the
      // ship enters 180m, every visible face is meshed and Bayer-dithers in
      // cleanly over the 64×64 orbital proxy with zero missing far edges.
      fullResReady = surfDist <= 185.0 &&
          ((streamer.isIdle && streamer.nonEmptyMeshCount >= 24) ||
              (surfDist <= 65.0 && streamer.nonEmptyMeshCount >= 48));
    }

    proxy?.update(
      dt,
      camera: localCamera,
      skyLight: lunarLit,
      visible: visible,
      fullResReady: fullResReady,
      sunDirection: alwaysDay ? null : sunDirection,
    );

    if (streamer != null && view != null) {
      final moonFullFade = proxy?.fullResFade ?? 0.0;
      view
        ..setLodFade(moonFullFade)
        ..root.visible = moonFullFade > 0.001 && streamer.nonEmptyMeshCount > 0;
    }
  }

  /// Updates live terrain shader lighting parameters on the Moon's chunks.
  void setLightingParams({double? gammaBoost, double? pbrStrength}) =>
      _chunkView?.setLightingParams(gammaBoost: gammaBoost, pbrStrength: pbrStrength);

  /// Releases background worker isolates owned by the Moon.
  void dispose() {
    _disposed = true;
    _pool?.dispose();
    _pool = null;
    _streamer?.jobs = null;
    _poolReady = false;
  }
}
