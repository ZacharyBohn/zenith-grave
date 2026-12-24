import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';
import 'package:voxel_engine/core.dart';
import 'package:voxel_engine/worldgen.dart';

import 'box_mesh.dart';

/// Planet-level (`LOD 3`) and Solar-System-level (`LOD 4`) proxy renderer for a
/// cubic planet or Moon, driven by a [BodyLodController].
///
/// Includes:
/// - An always-opaque deep solid core cube tucked safely below surface valleys
///   so unloaded or distant sides of the planet are never see-through.
/// - A sealed 6-face relief proxy (`LOD 3`, 1 draw call) tucked slightly inward
///   behind full-resolution chunks that fades in early during ascent and takes
///   over cleanly at orbital altitude before surface chunks unload.
/// - A 12-triangle distant cube (`LOD 4`) for interplanetary distances.
class PlanetProxyMesh {
  /// Builds the proxy meshes for [generator]'s planet (no-op if not a planet).
  PlanetProxyMesh({
    required SpecGenerator generator,
    required VoxelBlockTable table,
    double fullResRadius = 96.0,
    int gridPerFace = 64,
    bool alwaysShowProxy = false,
    bool hasAtmosphere = false,
    double? fadeStart,
    double? fadeMid,
    double? fadeEnd,
  })  : _gridPerFace = gridPerFace,
        _alwaysShowProxy = alwaysShowProxy,
        _hasAtmosphere = hasAtmosphere,
        _fadeStartOverride = fadeStart,
        _fadeMidOverride = fadeMid,
        _fadeEndOverride = fadeEnd {
    // Render in the opaque pass (displayReferred = false) so hardware Z-buffer
    // depth writes stay enabled — preventing back faces and outer skirts from
    // overdrawing front faces or letting clouds paint through the planet.
    _coreMat = UnlitMaterial()..vertexColorWeight = 0.0;
    _lod3Mats = List<UnlitMaterial>.generate(6, (_) => UnlitMaterial()..vertexColorWeight = 1.0);
    _lod4Mat = UnlitMaterial()..vertexColorWeight = 1.0;
    rebuild(generator, table, fullResRadius: fullResRadius);
  }

  final int _gridPerFace;
  final bool _alwaysShowProxy;
  final bool _hasAtmosphere;
  final double? _fadeStartOverride;
  final double? _fadeMidOverride;
  final double? _fadeEndOverride;
  late final UnlitMaterial _coreMat;
  late final List<UnlitMaterial> _lod3Mats;
  late final UnlitMaterial _lod4Mat;
  final List<Vector3> _lod4BaseColors = List<Vector3>.generate(6, (_) => Vector3(0.4, 0.4, 0.4));
  double _lastLod4Fade = -1.0;
  final Vector3 _lastLod4Color = Vector3.all(-1.0);
  BodyLodTier _effectiveTier = BodyLodTier.lod0Full;

  /// Active rendered LoD tier (`lod0Full`, `lod3PlanetProxy`, or `lod4SystemBody`).
  BodyLodTier get effectiveTier => _effectiveTier;

  /// Outward unit normals for the 6 planet faces (`0:+Y, 1:-Y, 2:+X, 3:-X, 4:+Z, 5:-Z`).
  static final List<Vector3> _faceNormals = [
    Vector3(0.0, 1.0, 0.0),
    Vector3(0.0, -1.0, 0.0),
    Vector3(1.0, 0.0, 0.0),
    Vector3(-1.0, 0.0, 0.0),
    Vector3(0.0, 0.0, 1.0),
    Vector3(0.0, 0.0, -1.0),
  ];

  /// Fallback static directional face shade used when no orbital Sun vector is supplied.
  static const List<double> _fallbackFaceShade = [1.0, 0.72, 0.88, 0.88, 0.80, 0.80];

  /// Root node to add to the scene.
  final Node node = Node(name: 'PlanetProxy');
  Node? _coreNode;
  Node? _lod3Node;
  Node? _lod4Node;
  Node? _atmoHaloNode;
  final List<UnlitMaterial> _atmoHaloMats = [];
  double _coreBaseR = 0.25, _coreBaseG = 0.25, _coreBaseB = 0.25;
  double _fadeStart = 96.0;
  double _fadeMid = 132.0;
  double _fadeEnd = 180.0;
  double _lastLod3Weight = 0.0;
  double _fullResFade = 1.0;
  bool _hasUpdated = false;

  /// The LoD tier controller for this planet (null when the spec has no planet).
  BodyLodController? controller;

  /// Smooth Bayer-dither opacity (`0.0..1.0`) for the full-resolution `LOD 0`
  /// voxel chunks layered over this proxy. Driven through a two-stage crossfade:
  /// `LOD 3` fades in to `1.0` silently behind `LOD 0` before `fullResFade`
  /// dissolves `LOD 0` smoothly from `1.0 -> 0.0` (and vice versa on descent).
  double get fullResFade => _fullResFade;

  /// True once `LOD 3` / `LOD 4` is 100% opaque AND `LOD 0` has finished
  /// dissolving to `0.0`, so full-res voxel chunk regions can be hidden and
  /// paused with literally zero visible pop.
  bool get isOpaqueProxy {
    final c = controller;
    if (c == null || _alwaysShowProxy) return false;
    return _fullResFade <= 0.001 && _lastLod3Weight >= 0.999;
  }

  /// Rebuilds the deep opaque core, baked `LOD 3` relief proxy, and `LOD 4`
  /// impostor cube (e.g. after live Terrain Playground regeneration).
  void rebuild(SpecGenerator generator, VoxelBlockTable table, {double fullResRadius = 96.0}) {
    if (_coreNode != null) {
      node.remove(_coreNode!);
      _coreNode = null;
    }
    if (_lod3Node != null) {
      node.remove(_lod3Node!);
      _lod3Node = null;
    }
    if (_lod4Node != null) {
      node.remove(_lod4Node!);
      _lod4Node = null;
    }
    if (_atmoHaloNode != null) {
      node.remove(_atmoHaloNode!);
      _atmoHaloNode = null;
      _atmoHaloMats.clear();
    }
    final p = generator.spec.planet;
    if (p == null) {
      controller = null;
      node.visible = false;
      return;
    }

    final half = p.halfBlocks.toDouble();
    final maxSafe = math.max(52.0, fullResRadius - half - 18.0);
    _fadeStart = _fadeStartOverride ?? (maxSafe * 0.58);
    _fadeMid = _fadeMidOverride ?? (maxSafe * 0.78);
    _fadeEnd = _fadeEndOverride ?? (maxSafe * 1.06);
    _hasUpdated = false;

    final body = CelestialBody(
      id: 'planet_${generator.seed}',
      position: Vec3d(p.cx.toDouble(), p.cy.toDouble(), p.cz.toDouble()),
      halfExtent: half,
    );
    controller = BodyLodController(
      body: body,
      fullResRadius: fullResRadius,
      fadeSeconds: 0.45,
      initialTier: _alwaysShowProxy ? BodyLodTier.lod3PlanetProxy : BodyLodTier.lod0Full,
    );

    final pal = table.palette;
    final subId = generator.planetSubsurfaceBlockId;
    if (subId > 0 && subId * 4 + 2 < pal.length) {
      final r = pal[subId * 4] * 0.72;
      final g = pal[subId * 4 + 1] * 0.72;
      final b = pal[subId * 4 + 2] * 0.72;
      _coreBaseR = r * r;
      _coreBaseG = g * g;
      _coreBaseB = b * b;
    }

    // Deep opaque interior blocker cube tucked well below valleys & surface
    // caves so unloaded back/side faces never let the player see through a planet.
    final coreHalf = math.max(1.0, half - p.valleyDepth - 5.0);
    final coreGeom = BoxMesh.geometry([
      Aabb3.centerAndHalfExtents(Vector3.zero(), Vector3.all(coreHalf)),
    ]);
    _coreNode = Node(name: 'PlanetDeepCore', mesh: Mesh(coreGeom, _coreMat))
      ..shadowCastingMode = ShadowCastingMode.off
      ..visible = true;
    node.add(_coreNode!);

    final faces = LodProxyBuilder.buildPlanetFaceProxies(
      generator: generator,
      table: table,
      gridPerFace: _gridPerFace,
    );
    final insetScale = (!_alwaysShowProxy && half > 4.0) ? (half - 1.0) / half : 1.0;
    final lod3Root = Node(name: 'PlanetLod3')
      ..scale = Vector3.all(insetScale)
      ..visible = false;
    var anyFace = false;
    for (var f = 0; f < 6; f++) {
      final surface = faces[f];
      if (surface.isEmpty) continue;
      anyFace = true;
      // Flip triangle winding (swap i1 <-> i2) so each planet/moon proxy face
      // winds outward under MirroredCamera.
      final flipped = surface.vertexCount <= 0x10000
          ? Uint16List(surface.indices.length)
          : Uint32List(surface.indices.length);
      for (var i = 0; i + 2 < surface.indices.length; i += 3) {
        flipped[i] = surface.indices[i];
        flipped[i + 1] = surface.indices[i + 2];
        flipped[i + 2] = surface.indices[i + 1];
      }
      final linearColors = Float32List(surface.colors.length);
      var sumR = 0.0, sumG = 0.0, sumB = 0.0;
      var countC = 0;
      for (var i = 0; i + 3 < surface.colors.length; i += 4) {
        var r = surface.colors[i];
        var g = surface.colors[i + 1];
        var b = surface.colors[i + 2];
        if (_hasAtmosphere) {
          // Gently desaturate & soften 26% toward cool atmospheric grey-blue so
          // planets with atmosphere look hazy and natural from orbit.
          const mix = 0.26;
          r = r * (1.0 - mix) + 0.50 * mix;
          g = g * (1.0 - mix) + 0.55 * mix;
          b = b * (1.0 - mix) + 0.62 * mix;
        }
        final lr = r * r;
        final lg = g * g;
        final lb = b * b;
        linearColors[i] = lr;
        linearColors[i + 1] = lg;
        linearColors[i + 2] = lb;
        linearColors[i + 3] = surface.colors[i + 3];
        sumR += lr;
        sumG += lg;
        sumB += lb;
        countC++;
      }
      if (countC > 0) {
        _lod4BaseColors[f] = Vector3(sumR / countC, sumG / countC, sumB / countC);
      }
      final geom = MeshGeometry.fromArrays(
        positions: surface.positions,
        normals: surface.normals,
        colors: linearColors,
        indices: flipped,
        retainCpuData: false,
      );
      final faceNode = Node(name: 'PlanetLod3Face$f', mesh: Mesh(geom, _lod3Mats[f]))
        ..shadowCastingMode = ShadowCastingMode.off;
      lod3Root.add(faceNode);
    }
    if (anyFace) {
      _lod3Node = lod3Root;
      node.add(lod3Root);
    }

    // LOD 4: ONE single 12-triangle cube (1 draw call, retainCpuData: false)
    // with per-face baked average surface/ocean vertex colors so distant
    // star-system bodies cost virtually zero triangles when standing on another planet.
    final h = half + (p.seaOffset ?? 0).clamp(0, 12);
    final boxA = BoxMesh.arrays([
      Aabb3.centerAndHalfExtents(Vector3.zero(), Vector3.all(h)),
    ]);
    // BoxMesh face index order: 0=-X, 1=+X, 2=-Y, 3=+Y, 4=-Z, 5=+Z.
    // PlanetProxyMesh face index order: 0=+Y, 1=-Y, 2=+X, 3=-X, 4=+Z, 5=-Z.
    const planetFaceForBoxFace = [3, 2, 1, 0, 5, 4];
    final lod4Colors = Float32List(24 * 4);
    for (var bf = 0; bf < 6; bf++) {
      final pf = planetFaceForBoxFace[bf];
      final base = _lod4BaseColors[pf];
      final shade = _fallbackFaceShade[pf];
      final cr = (base.x * shade).clamp(0.0, 1.0);
      final cg = (base.y * shade).clamp(0.0, 1.0);
      final cb = (base.z * shade).clamp(0.0, 1.0);
      for (var k = 0; k < 4; k++) {
        final off = (bf * 4 + k) * 4;
        lod4Colors[off] = cr;
        lod4Colors[off + 1] = cg;
        lod4Colors[off + 2] = cb;
        lod4Colors[off + 3] = 1.0;
      }
    }
    final lod4Geom = MeshGeometry.fromArrays(
      positions: boxA.positions,
      normals: boxA.normals,
      colors: lod4Colors,
      indices: boxA.indices,
      retainCpuData: false,
    );
    _lastLod4Fade = -1.0;
    _lastLod4Color.setValues(-1.0, -1.0, -1.0);
    _lod4Node = Node(name: 'PlanetLod4', mesh: Mesh(lod4Geom, _lod4Mat))
      ..shadowCastingMode = ShadowCastingMode.off
      ..visible = false;
    node.add(_lod4Node!);

    // Subtle 2-layer orbital atmospheric scattering limb halo around planets with an atmosphere.
    if (_hasAtmosphere) {
      final haloRoot = Node(name: 'PlanetAtmoHalo')..visible = false;
      const shells = <(double, double)>[
        (1.06, 0.16),
        (1.13, 0.08),
      ];
      for (var i = 0; i < shells.length; i++) {
        final (scale, _) = shells[i];
        final mat = UnlitMaterial()
          ..baseColorFactor = Vector4(0.36, 0.68, 1.0, 0.0)
          ..alphaMode = AlphaMode.blend
          ..displayReferred = true;
        _atmoHaloMats.add(mat);
        final haloGeom = BoxMesh.geometry([
          Aabb3.centerAndHalfExtents(Vector3.zero(), Vector3.all(half * scale)),
        ]);
        haloRoot.add(
          Node(name: 'PlanetAtmoShell$i', mesh: Mesh(haloGeom, mat))
            ..shadowCastingMode = ShadowCastingMode.off
            ..renderOrder = (2 + i).toDouble(),
        );
      }
      _atmoHaloNode = haloRoot;
      node.add(haloRoot);
    }

    node
      ..position = Vector3(p.cx.toDouble(), p.cy.toDouble(), p.cz.toDouble())
      ..visible = true;
  }

  static double _smoothstep(double edge0, double edge1, double x) {
    final t = ((x - edge0) / math.max(1.0, edge1 - edge0)).clamp(0.0, 1.0);
    return t * t * (3.0 - 2.0 * t);
  }

  /// Advances LoD tier selection and two-stage Bayer-dithered crossfading for
  /// [camera].
  ///
  /// When [fullResReady] is false (e.g. approaching a body whose full-res chunks
  /// have not finished streaming yet), `LOD 3` stays 100% opaque and
  /// [fullResFade] stays at `0.0` so there is never a gap or pop.
  void update(
    double dt, {
    required Vector3 camera,
    required double skyLight,
    required bool visible,
    bool fullResReady = true,
    Vector3? sunDirection,
    Vector3? worldCenter,
    double viewportHeight = 1080.0,
    double fovRadiansY = 1.2217304764,
  }) {
    final c = controller;
    if (!visible || c == null) {
      node.visible = false;
      return;
    }
    node.visible = true;
    if (worldCenter != null) {
      node.position = worldCenter;
    }
    final bPos = worldCenter != null
        ? Vec3d(worldCenter.x, worldCenter.y, worldCenter.z)
        : c.body.position;
    final camForLod = worldCenter != null
        ? Vec3d(
            c.body.position.x + (camera.x - worldCenter.x),
            c.body.position.y + (camera.y - worldCenter.y),
            c.body.position.z + (camera.z - worldCenter.z),
          )
        : Vec3d(camera.x, camera.y, camera.z);
    c.update(
      dt,
      camera: camForLod,
      viewportHeight: viewportHeight,
      fovRadiansY: fovRadiansY,
    );

    final tier = c.tier;
    final out = c.outgoingTier;
    final fade = c.fade;
    final lit = skyLight.clamp(0.25, 1.0);

    // Keep deep solid core lit while LOD 0 is visible; once LOD 3 is 100%
    // opaque (and already carries its own sealed inner core), hide the extra
    // core box so only a single draw call renders the planet in space.
    if (_coreNode case final core?) {
      core.visible = _lastLod3Weight < 0.999;
      if (core.visible) {
        _coreMat.baseColorFactor = Vector4(_coreBaseR * lit, _coreBaseG * lit, _coreBaseB * lit, 1.0);
      }
    }

    final dx = (camera.x - bPos.x).abs();
    final dy = (camera.y - bPos.y).abs();
    final dz = (camera.z - bPos.z).abs();
    final cheb = dx > dy ? (dx > dz ? dx : dz) : (dy > dz ? dy : dz);
    final surfaceAlt = math.max(0.0, cheb - c.body.halfExtent);

    // Two-stage imperceptible crossfade between full-res LOD 0 and LOD 3:
    //  Stage 1 (_fadeStart.._fadeMid): LOD 3 fades 0 -> 1 behind opaque LOD 0.
    //  Stage 2 (_fadeMid.._fadeEnd):   LOD 0 fades 1 -> 0 over opaque LOD 3.
    final double targetLod3;
    final double targetFullRes;
    if (_alwaysShowProxy || !fullResReady) {
      targetLod3 = 1.0;
      targetFullRes = 0.0;
    } else {
      targetLod3 = _smoothstep(_fadeStart, _fadeMid, surfaceAlt);
      targetFullRes = 1.0 - _smoothstep(_fadeMid, _fadeEnd, surfaceAlt);
    }

    if (!_hasUpdated || dt <= 0.0) {
      _lastLod3Weight = targetLod3;
      _fullResFade = targetFullRes;
      _hasUpdated = true;
    } else {
      // Rate-limited smoothing so even sudden fullResReady transitions or fast
      // flight dissolve smoothly over ~0.45s without any single-frame pop.
      final maxStep = dt * 2.4;
      // Enforce overlap invariant: never dissolve LOD 0 until LOD 3 is 100%
      // solid behind it, and never dissolve LOD 3 until LOD 0 is 100% solid.
      final allowedLod3 = _fullResFade < 0.995 ? 1.0 : targetLod3;
      final allowedFull = _lastLod3Weight < 0.995 ? 1.0 : targetFullRes;
      _lastLod3Weight += (allowedLod3 - _lastLod3Weight).clamp(-maxStep, maxStep);
      _fullResFade += (allowedFull - _fullResFade).clamp(-maxStep, maxStep);
    }

    // At interplanetary distances (> half * 6.5, e.g. > 520m from Moon/Mars/
    // Water World), smoothly switch from detailed LOD 3 relief down to the
    // single 12-triangle LOD 4 cube so distant celestial bodies cost only a
    // handful of triangles while standing on another planet.
    final lod4Start = math.max(_fadeEnd + 160.0, c.body.halfExtent * 6.5);
    final lod4End = lod4Start + c.body.halfExtent * 1.5;
    var lod4Weight = _smoothstep(lod4Start, lod4End, surfaceAlt);
    if (tier == BodyLodTier.lod4SystemBody || tier == BodyLodTier.lod5GalaxyPoint) {
      lod4Weight = math.max(lod4Weight, fade);
    }
    final lod3RenderWeight = math.min(_lastLod3Weight, 1.0 - lod4Weight);
    if (lod4Weight >= 0.99) {
      _effectiveTier = BodyLodTier.lod4SystemBody;
    } else if (lod3RenderWeight > 0.01) {
      _effectiveTier = BodyLodTier.lod3PlanetProxy;
    } else {
      _effectiveTier = BodyLodTier.lod0Full;
    }

    // Smooth orbital atmospheric damping: as the viewer pulls away into space,
    // calm surface brightness and fade in the cool grey-blue atmosphere veil.
    final atmoBlend = _hasAtmosphere ? _smoothstep(_fadeMid, _fadeEnd + 160.0, surfaceAlt) : 0.0;
    final atmoR = 1.0 - atmoBlend * 0.28;
    final atmoG = 1.0 - atmoBlend * 0.25;
    final atmoB = 1.0 - atmoBlend * 0.19;
    final sDir = sunDirection != null && sunDirection.length2 > 1e-6 ? sunDirection.normalized() : null;

    ({double r, double g, double b}) faceShadeMul(int f) {
      if (sDir != null) {
        final ndl = _faceNormals[f].dot(sDir);
        final dayTerm = ((ndl + 0.22) / 1.22).clamp(0.0, 1.0);
        final dusk = (1.0 - (ndl.abs() * 3.2)).clamp(0.0, 1.0);
        final night = 1.0 - dayTerm;
        final shade = 0.17 + 0.83 * math.pow(dayTerm, 1.10);
        final warmR = 1.0 + dusk * 0.16 - night * 0.20;
        final warmG = 1.0 - dusk * 0.04 - night * 0.10;
        final warmB = 1.0 - dusk * 0.18 + night * 0.16;
        return (r: shade * warmR * atmoR, g: shade * warmG * atmoG, b: shade * warmB * atmoB);
      }
      final shade = lit * _fallbackFaceShade[f];
      return (r: shade * atmoR, g: shade * atmoG, b: shade * atmoB);
    }

    if (_lod3Node case final n3?) {
      n3.visible = lod3RenderWeight > 0.001;
      if (n3.visible) {
        for (var f = 0; f < 6; f++) {
          final m = faceShadeMul(f);
          _lod3Mats[f]
            ..lodFade = lod3RenderWeight
            ..baseColorFactor = Vector4(m.r, m.g, m.b, 1.0);
        }
      }
    }

    if (_lod4Node case final n4?) {
      n4.visible = lod4Weight > 0.001;
      if (n4.visible) {
        // Compute sunlit hemisphere illumination facing the camera (1 single material!).
        double shade = lit;
        if (sDir != null) {
          final toCam = Vector3(camera.x - bPos.x, camera.y - bPos.y, camera.z - bPos.z);
          if (toCam.length2 > 1e-6) {
            toCam.normalize();
            final phase = ((toCam.dot(sDir) + 0.45) / 1.45).clamp(0.0, 1.0);
            shade = 0.30 + 0.70 * phase;
          }
        }
        final cr = shade * atmoR;
        final cg = shade * atmoG;
        final cb = shade * atmoB;
        if ((lod4Weight - _lastLod4Fade).abs() > 0.005 ||
            (cr - _lastLod4Color.x).abs() > 0.01 ||
            (cg - _lastLod4Color.y).abs() > 0.01 ||
            (cb - _lastLod4Color.z).abs() > 0.01) {
          _lastLod4Fade = lod4Weight;
          _lastLod4Color.setValues(cr, cg, cb);
          _lod4Mat
            ..lodFade = lod4Weight
            ..baseColorFactor = Vector4(cr, cg, cb, 1.0);
        }
      }
    }

    if (_atmoHaloNode case final halo?) {
      final haloVis = atmoBlend * (1.0 - lod4Weight * 0.7);
      halo.visible = haloVis > 0.02;
      if (halo.visible) {
        final dayGlow = 0.42 + 0.58 * lit;
        const baseAlphas = [0.16, 0.08];
        for (var i = 0; i < _atmoHaloMats.length; i++) {
          _atmoHaloMats[i].baseColorFactor = Vector4(
            0.34 * dayGlow,
            0.66 * dayGlow,
            1.00 * dayGlow,
            baseAlphas[i] * haloVis,
          );
        }
      }
    }
  }
}
