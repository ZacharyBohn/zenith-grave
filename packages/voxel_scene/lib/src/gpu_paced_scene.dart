import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';
// flutter_scene's completion tracker and gpu shim.
// ignore: implementation_imports
import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;
// ignore: implementation_imports
import 'package:flutter_scene/src/render/frame_transients.dart' show rendererSubmissions;

import 'mirrored_camera.dart';
import 'resize_safe_scene.dart';
import 'scene_pacer.dart';
import 'terrain_material.dart';

/// [UnlitMaterial] backed by `shaders/portal.frag` (`PortalFragment`) that
/// projects each fragment's world position through [viewProjection] per pixel
/// to sample the portal [RenderTexture] with zero perspective warping even
/// when standing 0.05 m from the portal and looking straight down.
class _PortalMaterial extends UnlitMaterial {
  _PortalMaterial({required super.colorTexture}) {
    doubleSided = true;
    displayReferred = true;
    if (TerrainMaterial.loaded) {
      setFragmentShader(TerrainMaterial.shader('PortalFragment'));
      _hasCustomShader = true;
    }
  }

  bool _hasCustomShader = false;
  final Matrix4 viewProjection = Matrix4.identity();

  @override
  void bind(gpu.RenderPass pass, TransientWriter transientsBuffer, Lighting lighting) {
    super.bind(pass, transientsBuffer, lighting);
    if (!_hasCustomShader) return;
    pass.bindUniform(
      fragmentShader.getUniformSlot('PortalInfo'),
      transientsBuffer.emplace(ByteData.sublistView(viewProjection.storage)),
    );
  }
}

/// A [MirroredCamera] whose near clipping plane is replaced by an arbitrary
/// world-space [clipPlane] (`normal · x + constant >= 0` is kept), using
/// Lengyel's oblique frustum projection so geometry behind a destination portal
/// (including its own obsidian frame) is clipped cleanly by the GPU at any angle.
class _ObliqueMirroredCamera extends MirroredCamera {
  _ObliqueMirroredCamera({
    required super.position,
    required super.target,
    required Plane clipPlane,
    super.up,
    super.fovRadiansY,
    super.fovNear,
    super.fovFar,
  }) : _clipPlane = clipPlane;

  final Plane _clipPlane;

  @override
  CameraProjection get projection => _ObliqueProjection(
        base: super.projection,
        worldPlane: _clipPlane,
        viewMatrix: getViewMatrix(),
      );
}

class _ObliqueProjection extends CameraProjection {
  _ObliqueProjection({
    required this.base,
    required Plane worldPlane,
    required Matrix4 viewMatrix,
  }) : _viewSpacePlane = _planeToViewSpace(worldPlane, viewMatrix);

  final CameraProjection base;
  final Vector4 _viewSpacePlane;

  static Vector4 _planeToViewSpace(Plane plane, Matrix4 viewMatrix) {
    final inv = Matrix4.zero();
    if (inv.copyInverse(viewMatrix) == 0.0) {
      return Vector4(plane.normal.x, plane.normal.y, plane.normal.z, plane.constant);
    }
    inv.transpose();
    return inv.transform(Vector4(plane.normal.x, plane.normal.y, plane.normal.z, plane.constant));
  }

  static Matrix4 _applyOblique(Matrix4 proj, Vector4 clipPlane) {
    final inv = Matrix4.zero();
    if (inv.copyInverse(proj) == 0.0) return proj;
    // Choose the far NDC corner on the positive side of clipPlane (accounting
    // for MirroredProjection's negated row 0 via proj.entry(0, 0) sign).
    final sx = (clipPlane.x * proj.entry(0, 0)) >= 0.0 ? 1.0 : -1.0;
    final sy = (clipPlane.y * proj.entry(1, 1)) >= 0.0 ? 1.0 : -1.0;
    final corner = inv.transform(Vector4(sx, sy, 1.0, 1.0));
    final denom = clipPlane.dot(corner);
    if (denom.abs() < 1e-12) return proj;
    final row3 = Vector4(proj.entry(3, 0), proj.entry(3, 1), proj.entry(3, 2), proj.entry(3, 3));
    final scale = row3.dot(corner) / denom;
    final out = Matrix4.copy(proj);
    out.setEntry(2, 0, clipPlane.x * scale);
    out.setEntry(2, 1, clipPlane.y * scale);
    out.setEntry(2, 2, clipPlane.z * scale);
    out.setEntry(2, 3, clipPlane.w * scale);
    return out;
  }

  @override
  Matrix4 getProjectionMatrix(double aspectRatio, {Vector2? jitter}) =>
      _applyOblique(base.getProjectionMatrix(aspectRatio, jitter: jitter), _viewSpacePlane);

  @override
  Matrix4 getProjectionMatrixForViewport(ui.Size viewportSize, {Vector2? jitter}) =>
      _applyOblique(base.getProjectionMatrixForViewport(viewportSize, jitter: jitter), _viewSpacePlane);
}

/// A see-through portal opening rendered in real time via a screen-aspect
/// [RenderTexture] mapped with exact per-frame screen-space UVs onto a
/// subdivided 3D mesh inside the portal frame.
class PortalWindow {
  /// A portal opening of size [width] × [height] centered at [center],
  /// showing a live perspective-matched view from [targetCenter].
  PortalWindow({
    required this.center,
    required this.targetCenter,
    this.width = 2.0,
    this.height = 3.0,
    int initialWidth = 640,
    int initialHeight = 360,
  }) : renderTexture = RenderTexture(
         width: initialWidth,
         height: initialHeight,
         update: RenderTextureUpdate.everyFrame,
       );

  /// World-space center of this portal opening.
  final Vector3 center;

  /// World-space center of the linked destination portal opening.
  final Vector3 targetCenter;

  /// Width of the portal opening in world blocks.
  final double width;

  /// Height of the portal opening in world blocks.
  final double height;

  /// Live offscreen render target capturing the destination view at screen aspect.
  final RenderTexture renderTexture;

  /// Scene node showing [renderTexture] to the main camera.
  Node? viewNode;

  /// Screen-space projected portal material whose `viewProjection` is updated each frame.
  _PortalMaterial? _material;

  /// Solid-black scene node shown when this portal is seen through another portal.
  Node? blackNode;

  /// Unique render layer bit for this portal's [blackNode] so the camera
  /// looking *out* of this portal never clips into its own black quad.
  int blackLayer = 0;

  bool _hasRendered = false;
  final Vector3 _lastCamPos = Vector3.zero();
  final Vector3 _lastCamDir = Vector3.zero();
  final Matrix4 _lastViewProj = Matrix4.identity();
  int _lastRenderUs = 0;
  int _skipCounter = 0;
}

/// A [ResizeSafeScene] that, when [paced], puts a frame on screen only once
/// the GPU has finished drawing it (a [ScenePacer]).
///
/// Why: on Metal, a Flutter frame that samples the scene's texture is held
/// until the scene's command buffers finish, while the raster thread goes on
/// building the next frames; Impeller recycles the buffer that uploads new
/// glyphs every 4 frames with no GPU fence there, so a held frame copies glyph
/// bytes a later frame has rewritten, and the text over the scene turns to
/// noise until its atlas is rebuilt. It shows under load: a far view on a GPU
/// another process is using. Paced, the menus stay readable, and the price is
/// the frame: the scene shows one frame late and is rendered only on the
/// vsyncs that find the last one finished (about every other one at 120 Hz),
/// while the world behind it ticks on. The real fix belongs upstream
/// (Impeller's host buffer, or flutter_scene's `SceneView`).
///
/// A subclass measures a frame in [renderFrame], which is the render itself
/// whether paced or not. [warmUp] is never paced: its frame is offscreen and
/// thrown away, not the first one shown.
///
/// flutter_scene's own pacing ([maxGpuFramesInFlight], on by default since
/// 0.24) is off: it would re-present the last image on a frame this class
/// renders and counts, and the frame the kit measured is [ScenePacer]'s.
base class GpuPacedScene extends ResizeSafeScene {
  /// A scene, held back on a busy GPU when [paced].
  GpuPacedScene({this.paced = true}) {
    maxGpuFramesInFlight = gpuFramesInFlight;
    debugCheckCoplanarOverlaps = false;
  }

  /// The [maxGpuFramesInFlight] this scene sets: 0, flutter_scene's own
  /// pacing off. A constant, so a test without a GPU (which a [Scene] needs to
  /// be built) can read it.
  @visibleForTesting
  static const int gpuFramesInFlight = 0;

  /// Whether each frame waits for the GPU before it is shown.
  final bool paced;

  final ScenePacer _pacer = ScenePacer();
  bool _warming = false;
  int _rendered = 0, _shown = 0;

  /// Scene frames rendered, the warm-up's left out; paced, fewer than [shown].
  int get rendered => _rendered;

  /// Frames that drew a scene frame: paced, a finished one, maybe again.
  int get shown => _shown;

  @override
  void renderViews(List<RenderView> views, ui.Canvas canvas, {ui.Rect? region, double? pixelRatio}) {
    if (_warming) {
      renderFrame(views, canvas, region: region, pixelRatio: pixelRatio);
      return;
    }
    if (!paced) {
      renderFrame(views, canvas, region: region, pixelRatio: pixelRatio);
      _rendered++;
      _shown++;
      return;
    }
    // Recorded, not drawn, the picture has no clip of its own: the region is
    // the one this canvas would have given.
    final area = region ?? canvas.getLocalClipBounds();
    _pacer.paint(
      canvas,
      completed: rendererSubmissions.completedThrough,
      render: (recording) {
        renderFrame(views, recording, region: area, pixelRatio: pixelRatio);
        _rendered++;
        return rendererSubmissions.latestSubmission;
      },
    );
    if (_pacer.showing != null) _shown++;
  }

  /// Render layer for live portal quads (visible to main camera, hidden from portal cameras).
  static const int _portalViewLayer = 1 << 8;

  /// Base render layer bit for per-portal recursive-black quads (1 << 9, 1 << 10, ...).
  static const int _portalBlackLayerBase = 9;

  /// Combined mask of all per-portal black layers.
  int get _allPortalBlackLayers {
    var mask = 0;
    for (final w in portalWindows) {
      mask |= w.blackLayer;
    }
    return mask;
  }

  /// Linked see-through portals rendered in real time via [RenderTexture].
  final List<PortalWindow> portalWindows = [];

  /// Telemetry from the most recent rendered frame: how many offscreen portal
  /// views were rendered and at what texture dimensions.
  int lastPortalViewCount = 0;
  int lastPortalRtWidth = 0;
  int lastPortalRtHeight = 0;

  /// Registers [window] with this scene, attaching its static 4-vertex
  /// screen-space projected [RenderTexture] quad and recursive-black quad to [root].
  void addPortalWindow(PortalWindow window) {
    final blackLayer = 1 << (_portalBlackLayerBase + (portalWindows.length % 12));
    // Tuck the quad 2 cm inside the surrounding obsidian frame so hardware depth
    // testing clips the seam cleanly with zero 1-pixel T-junction hairline gap.
    final hw = window.width * 0.5 + 0.02;
    final hh = window.height * 0.5 + 0.02;
    final geom = MeshGeometry.fromArrays(
      positions: Float32List.fromList([
        -hw, -hh, 0.0,
        hw, -hh, 0.0,
        hw, hh, 0.0,
        -hw, hh, 0.0,
      ]),
      normals: Float32List.fromList([
        0.0, 0.0, 1.0,
        0.0, 0.0, 1.0,
        0.0, 0.0, 1.0,
        0.0, 0.0, 1.0,
      ]),
      texCoords: Float32List.fromList([
        0.0, 1.0,
        1.0, 1.0,
        1.0, 0.0,
        0.0, 0.0,
      ]),
      indices: Uint16List.fromList([0, 1, 2, 0, 2, 3]),
    );
    final viewMat = _PortalMaterial(colorTexture: window.renderTexture);
    final viewNode = Node(name: 'PortalView', mesh: Mesh(geom, viewMat))
      ..shadowCastingMode = ShadowCastingMode.off
      ..position = window.center
      ..renderOrder = 10
      ..layers = _portalViewLayer;

    final blackMat = UnlitMaterial()
      ..baseColorFactor = Vector4(0, 0, 0, 1)
      ..doubleSided = true;
    final blackNode = MirroredCamera.primitiveNode(
      Mesh(CuboidGeometry(Vector3(window.width, window.height, 0.04)), blackMat),
      shadowCastingMode: ShadowCastingMode.off,
    )
      ..position = window.center
      ..layers = blackLayer;
    for (final child in blackNode.children) {
      child.layers = blackLayer;
    }

    root.add(viewNode);
    root.add(blackNode);
    window
      ..viewNode = viewNode
      .._material = viewMat
      ..blackNode = blackNode
      ..blackLayer = blackLayer;
    portalWindows.add(window);
  }

  /// Removes all registered [PortalWindow]s from [root].
  void clearPortalWindows() {
    for (final w in portalWindows) {
      if (w.viewNode != null) root.remove(w.viewNode!);
      if (w.blackNode != null) root.remove(w.blackNode!);
      w.renderTexture.dispose();
    }
    portalWindows.clear();
  }

  /// Renders one frame of [views] onto [canvas]: the place to measure it.
  @protected
  void renderFrame(List<RenderView> views, ui.Canvas canvas, {ui.Rect? region, double? pixelRatio}) {
    if (portalWindows.isEmpty || views.isEmpty) {
      lastPortalViewCount = 0;
      lastPortalRtWidth = 0;
      lastPortalRtHeight = 0;
      super.renderViews(views, canvas, region: region, pixelRatio: pixelRatio);
      return;
    }
    final mainCam = views.first.camera;
    if (mainCam is! MirroredCamera) {
      super.renderViews(views, canvas, region: region, pixelRatio: pixelRatio);
      return;
    }

    final camPos = mainCam.position;
    final camTarget = mainCam.target;
    final area = region ?? canvas.getLocalClipBounds();
    final vpSize = area.size;
    if (vpSize.width <= 0 || vpSize.height <= 0) {
      super.renderViews(views, canvas, region: region, pixelRatio: pixelRatio);
      return;
    }

    // Build offscreen RenderViews only for portals actually visible inside the
    // main camera frustum, with portal-aperture culling planes, bounded far
    // plane, adaptive quantized texture resolution, no redundant offscreen AA,
    // and stationary/distance-tiered refresh cadence to keep FPS smooth.
    final dpr = pixelRatio ?? 1.0;
    final nativeW = math.max(128, (vpSize.width * dpr).round());
    final mainViewProj = mainCam.getViewTransform(vpSize);
    final camDir = (camTarget - camPos);
    if (camDir.length2 > 1e-12) camDir.normalize();
    final nowUs = DateTime.now().microsecondsSinceEpoch;

    final allBlack = _allPortalBlackLayers;
    final allViews = <RenderView>[];
    var maxRtW = 0;
    var maxRtH = 0;

    for (final w in portalWindows) {
      final dist2 = (w.center - camPos).length2;
      if (dist2 > 48.0 * 48.0) continue;
      if (!_isPortalInFrustum(w, mainViewProj)) continue;

      final dist = math.sqrt(dist2);
      // Quantized resolution tiers prevent per-frame texture reallocations
      // while cutting offscreen fragment fill 4×–25× vs full Retina 1920px.
      final tierCap = dist < 10.0 ? 896 : (dist < 22.0 ? 576 : 384);
      final rtW = math.min(nativeW, tierCap);
      final rtH = math.max(96, (rtW * vpSize.height / vpSize.width).round());
      final needsResize = w.renderTexture.width != rtW || w.renderTexture.height != rtH;

      // Determine whether this portal needs a fresh offscreen render this frame.
      final camMoved = !w._hasRendered ||
          (camPos - w._lastCamPos).length2 > 4e-6 ||
          camDir.dot(w._lastCamDir) < 0.999999;
      var shouldRender = !w._hasRendered || needsResize;
      if (!shouldRender) {
        if (camMoved) {
          final stride = dist < 10.0 ? 1 : (dist < 22.0 ? 2 : 3);
          w._skipCounter++;
          if (w._skipCounter >= stride) {
            w._skipCounter = 0;
            shouldRender = true;
          }
        } else if (nowUs - w._lastRenderUs >= 100000) {
          // Stationary camera: refresh at ~10 Hz for animated mobs & daylight.
          shouldRender = true;
        }
      }

      if (!shouldRender) {
        // Keep exact screen-space viewProjection that matches the cached texture.
        w._material?.viewProjection.setFrom(w._lastViewProj);
        continue;
      }

      if (needsResize) {
        w.renderTexture.resize(rtW, rtH);
      }
      if (rtW > maxRtW) maxRtW = rtW;
      if (rtH > maxRtH) maxRtH = rtH;

      // Pass exact main camera view-projection matrix to PortalFragment so
      // every pixel computes exact screen-space UVs in the GPU fragment shader.
      w._material?.viewProjection.setFrom(mainViewProj);
      w._lastViewProj.setFrom(mainViewProj);
      w._lastCamPos.setFrom(camPos);
      w._lastCamDir.setFrom(camDir);
      w._lastRenderUs = nowUs;
      w._hasRendered = true;

      final delta = w.targetCenter - w.center;
      // Pull zClip 2 cm behind the destination center plane so the destination's
      // inner obsidian faces extend slightly past the seam, preventing a 1-pixel
      // oblique-clip slit of sky/terrain from peeking through along the frame.
      final exitSign = camPos.z <= w.center.z ? 1.0 : -1.0;
      final zClip = w.targetCenter.z - exitSign * 0.02;
      final clipPlane = Plane.normalconstant(Vector3(0.0, 0.0, exitSign), -exitSign * zClip);

      var destBlackLayer = 0;
      for (final other in portalWindows) {
        if ((other.center - w.targetCenter).length2 < 0.25) {
          destBlackLayer |= other.blackLayer;
        }
      }
      final portalCamPos = camPos + delta;
      final portalCam = _ObliqueMirroredCamera(
        position: portalCamPos,
        target: camTarget + delta,
        clipPlane: clipPlane,
        up: mainCam.up,
        fovRadiansY: mainCam.fovRadiansY,
        fovNear: mainCam.fovNear,
        fovFar: math.min(mainCam.fovFar, 192.0),
      );
      final aperturePlanes = _portalAperturePlanes(
        eye: portalCamPos,
        destCenter: w.targetCenter,
        width: w.width,
        height: w.height,
        exitClipPlane: clipPlane,
      );
      allViews.add(
        RenderView(
          camera: portalCam,
          target: w.renderTexture,
          layerMask: ((kRenderLayerAll & ~_portalViewLayer) | allBlack) & ~destBlackLayer,
          order: -1,
          antiAliasingMode: AntiAliasingMode.none,
          cullingPlanes: aperturePlanes,
        ),
      );
    }

    lastPortalViewCount = allViews.length;
    lastPortalRtWidth = maxRtW;
    lastPortalRtHeight = maxRtH;

    // Main screen views see everything EXCEPT the recursive-black quads.
    for (final v in views) {
      allViews.add(
        RenderView(
          camera: v.camera,
          target: v.target,
          viewport: v.viewport,
          layerMask: v.layerMask & ~allBlack,
          order: v.order,
          antiAliasingMode: v.antiAliasingMode,
          renderScale: v.renderScale,
          filterQuality: v.filterQuality,
          cullingPlanes: v.cullingPlanes,
        ),
      );
    }

    super.renderViews(allViews, canvas, region: region, pixelRatio: pixelRatio);
  }

  /// Conservative frustum visibility test for an XY-plane [PortalWindow].
  static bool _isPortalInFrustum(PortalWindow w, Matrix4 viewProj) {
    final hw = w.width * 0.5 + 0.12;
    final hh = w.height * 0.5 + 0.12;
    final cx = w.center.x;
    final cy = w.center.y;
    final cz = w.center.z;

    var anyInFront = false;
    var anyBehind = false;
    var minX = double.infinity;
    var maxX = double.negativeInfinity;
    var minY = double.infinity;
    var maxY = double.negativeInfinity;

    for (var i = 0; i < 4; i++) {
      final sx = (i & 1) == 0 ? -hw : hw;
      final sy = (i & 2) == 0 ? -hh : hh;
      final clip = viewProj.transform(Vector4(cx + sx, cy + sy, cz, 1.0));
      if (clip.w <= 0.001) {
        anyBehind = true;
      } else {
        anyInFront = true;
        final nx = clip.x / clip.w;
        final ny = clip.y / clip.w;
        if (nx < minX) minX = nx;
        if (nx > maxX) maxX = nx;
        if (ny < minY) minY = ny;
        if (ny > maxY) maxY = ny;
      }
    }
    if (!anyInFront) return false;
    // If the portal straddles the near plane (player stepping through it), keep it active.
    if (anyBehind) return true;
    return maxX >= -1.05 && minX <= 1.05 && maxY >= -1.05 && minY <= 1.05;
  }

  /// Builds world-space culling planes enclosing the frustum cone from [eye]
  /// through the padded destination portal opening plus [exitClipPlane].
  static List<Plane> _portalAperturePlanes({
    required Vector3 eye,
    required Vector3 destCenter,
    required double width,
    required double height,
    required Plane exitClipPlane,
  }) {
    final planes = <Plane>[exitClipPlane];
    if ((eye.z - destCenter.z).abs() <= 0.65) {
      return planes;
    }
    final hw = width * 0.5 + 0.45;
    final hh = height * 0.5 + 0.45;
    final bl = Vector3(destCenter.x - hw, destCenter.y - hh, destCenter.z);
    final br = Vector3(destCenter.x + hw, destCenter.y - hh, destCenter.z);
    final tr = Vector3(destCenter.x + hw, destCenter.y + hh, destCenter.z);
    final tl = Vector3(destCenter.x - hw, destCenter.y + hh, destCenter.z);
    final toCenter = destCenter - eye;

    void addSide(Vector3 a, Vector3 b) {
      final n = (a - eye).cross(b - eye);
      final len2 = n.length2;
      if (len2 < 1e-10) return;
      n.scale(1.0 / math.sqrt(len2));
      if (n.dot(toCenter) < 0.0) n.negate();
      planes.add(Plane.normalconstant(n, -n.dot(eye)));
    }

    addSide(bl, br);
    addSide(br, tr);
    addSide(tr, tl);
    addSide(tl, bl);
    return planes;
  }

  /// The flag is up for the whole warm-up, its waits included: flutter_scene
  /// waits for its shaders and for the raster thread before it renders, and
  /// with [sliceBudget] between its frames. So no frame of this scene may be
  /// shown while it warms up, which is how the kit's loading stage and a
  /// `SceneView`'s own warm-up both call it.
  @override
  Future<void> warmUp(
    List<RenderView> views, {
    bool includeOffscreen = false,
    Duration? sliceBudget,
    bool allShadingTiers = false,
  }) async {
    _warming = true;
    try {
      await super.warmUp(
        views,
        includeOffscreen: includeOffscreen,
        sliceBudget: sliceBudget,
        allShadingTiers: allShadingTiers,
      );
    } finally {
      _warming = false;
    }
  }

  /// Lets go of the pictures held back, then of the scene's render targets
  /// ([Scene.dispose]). The scene is not drawn after this: a render throws.
  @override
  void dispose() {
    _pacer.dispose();
    super.dispose();
  }
}
