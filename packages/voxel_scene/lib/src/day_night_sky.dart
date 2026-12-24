import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';

import 'haze.dart';
import 'mirrored_camera.dart';
import 'sky_look.dart';
import 'still_sky.dart';

/// A day and night over a voxel world: a gradient sky with a sun (a moon at
/// night) casting cascaded shadows, a constant ambient that follows the day,
/// ACES tone mapping, and a linear distance fog in the horizon colour that
/// dissolves the edge of the loaded chunks into the sky; cloud greys and
/// dims all of it and lightning flashes it white. A dimension's [StillSky]
/// and a [Haze] (a dimension's, a liquid's) take their place when given.
///
/// Call [update] once a frame with the time of day and the weather; it
/// returns how much of the baked sky light shows, for
/// `VoxelChunkView.setSkyIntensity`. The numbers are [SkyLook]'s.
class DayNightSky {
  /// A sky over [scene], replacing its skybox, sun, tone mapping and fog.
  ///
  /// The shadows are [shadowCascades] cascades of [shadowResolution]² texels
  /// splitting [shadowDistance] metres.
  DayNightSky(
    this.scene, {
    this.sunScale = 0.65,
    this.ambientScale = 0.62,
    bool shadows = true,
    int shadowCascades = 4,
    int shadowResolution = 2048,
    double shadowDistance = 110.0,
    double sunStepDegrees = 0.5,
    DirectionalShadowFilter shadowFilter = DirectionalShadowFilter.pcss,
    bool skyIbl = true,
    bool bloom = true,
    bool autoExposure = true,
    bool godRays = false,
    bool colorGrading = true,
  }) : _sunStep = sunStepDegrees * math.pi / 180.0,
       _sunStepCos = math.cos(sunStepDegrees * math.pi / 180.0),
       _skyIbl = skyIbl,
       _bloomEnabled = bloom,
       _autoExposureEnabled = autoExposure,
       _godRaysEnabled = godRays,
       _colorGradingEnabled = colorGrading {
    sky = GradientSkySource(sunSharpness: 600.0);
    scene.skybox = Skybox(sky);
    sun = SunLight(
      sky,
      castsShadow: shadows,
      shadowMaxDistance: shadowDistance,
      shadowMapResolution: shadowResolution,
      shadowCascadeCount: shadowCascades,
      shadowSoftness: 0.04,
      shadowDepthBias: 0.02,
      shadowNormalBias: 0.06,
      shadowFilter: shadowFilter,
      angularRadius: 0.012,
      shadowCasterFaces: MirroredCamera.shadowCasterFaces,
      shadowAmbientStrength: skyIbl ? 0.30 : 0.0,
    );
    scene
      ..sunLight = sun
      ..toneMapping = ToneMappingMode.aces
      ..exposure = 1.0;

    if (skyIbl) {
      _skyEnv = SkyEnvironment(
        sky,
        refresh: SkyEnvironmentRefresh.interval,
        interval: const Duration(milliseconds: 900),
        faceResolution: 64,
        equirectWidth: 256,
      );
      scene
        ..skyEnvironment = _skyEnv
        ..environmentIntensity = ambientScale;
    }

    _applyPostToggles();

    // The flat horizon colour, not the sky sample: keeps horizon fog seamless
    // across both SkyEnvironment IBL and constant-diffuse fallback.
    scene.fog
      ..enabled = true
      ..mode = FogMode.linear
      ..skyColorInfluence = 0.0
      ..maxOpacity = 1.0;
  }

  /// The scene lit.
  final Scene scene;

  /// The sky's colours and sun direction.
  late final GradientSkySource sky;

  /// The sun (and moon).
  late final SunLight sun;

  /// Time-sliced hemispherical sky-baked IBL environment.
  SkyEnvironment? _skyEnv;

  /// How strong the sun is against the baked block light.
  double sunScale;

  /// How strong the ambient is.
  double ambientScale;

  /// The sun turns in steps of this many radians, so the static shadow cache
  /// holds between steps (0 turns it smoothly and re-renders every frame).
  double _sunStep;
  double _sunStepCos;
  Vector3? _heldSunDir;
  StillSky? _sunStill;

  bool _skyIbl;
  bool _bloomEnabled;
  bool _autoExposureEnabled;
  bool _godRaysEnabled;
  bool _colorGradingEnabled;

  /// Reconfigures cascaded shadow settings live (from Settings).
  void configureShadows({
    required bool enabled,
    int? cascades,
    int? resolution,
    double? distance,
    double? sunStepDegrees,
    DirectionalShadowFilter? filter,
  }) {
    sun.castsShadow = enabled;
    if (cascades != null) sun.shadowCascadeCount = cascades.clamp(1, 4);
    if (resolution != null) sun.shadowMapResolution = resolution;
    if (distance != null) sun.shadowMaxDistance = distance;
    if (filter != null) sun.shadowFilter = filter;
    if (sunStepDegrees != null) {
      _sunStep = sunStepDegrees * math.pi / 180.0;
      _sunStepCos = math.cos(_sunStep);
    }
    scene.godRays.enabled = _godRaysEnabled && sun.castsShadow;
  }

  /// Reconfigures HDR post-processing, god rays, and sky-baked IBL live.
  void configureEffects({
    bool? skyIbl,
    bool? bloom,
    bool? autoExposure,
    bool? godRays,
    bool? colorGrading,
  }) {
    if (skyIbl != null && skyIbl != _skyIbl) {
      _skyIbl = skyIbl;
      if (skyIbl) {
        _skyEnv ??= SkyEnvironment(
          sky,
          refresh: SkyEnvironmentRefresh.interval,
          interval: const Duration(milliseconds: 900),
          faceResolution: 64,
          equirectWidth: 256,
        );
        scene
          ..skyEnvironment = _skyEnv
          ..environmentIntensity = ambientScale;
        sun.shadowAmbientStrength = 0.30;
        _skyEnv!.invalidate();
      } else {
        scene.skyEnvironment = null;
        scene.environmentIntensity = 1.0;
        sun.shadowAmbientStrength = 0.0;
        _ambient = Vector3.all(-1);
      }
    }
    if (bloom != null) _bloomEnabled = bloom;
    if (autoExposure != null) _autoExposureEnabled = autoExposure;
    if (godRays != null) _godRaysEnabled = godRays;
    if (colorGrading != null) _colorGradingEnabled = colorGrading;
    _applyPostToggles();
  }

  void _applyPostToggles() {
    scene.postProcess.bloom
      ..enabled = _bloomEnabled
      ..threshold = 1.05
      ..intensity = 0.22
      ..scatter = 0.68
      ..fireflySuppression = true
      ..highlight = 24.0;
    scene.postProcess.bloom.lensFlare
      ..enabled = _bloomEnabled
      ..intensity = 0.28
      ..ghostCount = 4
      ..ghostSpacing = 0.28
      ..haloRadius = 0.32
      ..haloIntensity = 0.35
      ..chromaticAberration = 0.004;

    scene.autoExposure
      ..enabled = _autoExposureEnabled
      ..strength = 0.32
      ..compensation = 0.05
      ..minEv = -0.8
      ..maxEv = 1.15
      ..speedUp = 2.6
      ..speedDown = 0.9;

    scene.postProcess.colorGrading.enabled = _colorGradingEnabled;

    scene.godRays
      ..enabled = _godRaysEnabled && sun.castsShadow
      ..intensity = 0.42
      ..density = 0.48
      ..anisotropy = 0.76
      ..stepCount = 20
      ..maxDistance = 120.0
      ..jitter = 1.0;
  }

  Vector3 _ambient = Vector3.all(-1);
  Vector3 _ambientUp = Vector3.zero();
  final Stopwatch _ambientClock = Stopwatch()..start();
  int _lastAmbientMs = -1000;
  double _sinceAmbient = 1.0;
  double _lastTime = -1.0;
  double _ambientWeather = 0.0;
  StillSky? _ambientStill;

  /// How wide the fog band before [edge] metres is: a tenth of it, from 4 to
  /// 64 metres, as classic voxel is.
  static double fogBand(double edge) => (edge / 10.0).clamp(4.0, 64.0);

  /// Lights the scene for [timeOfDay] (0 midnight, 0.25 sunrise, 0.5 noon)
  /// with the fog full at [fogDistance] metres, under [overcast] cloud and a
  /// lightning [flash] (both 0..1, see [SkyLook.at]); returns the sky light's
  /// share (1 at a clear noon, 0.35 at night, less under cloud).
  ///
  /// The fog is classic voxel: a linear band [fogBand] metres wide that ends on
  /// [fogDistance], so it hides only where the world stops and everything
  /// nearer stays clear, whatever the render distance. Cloud pulls the end in
  /// ([SkyLook.fogReach]).
  ///
  /// A [still] sky (a dimension's own) replaces the day's: no sun, its own
  /// colours and ambient whatever the hour and the weather. A [haze] replaces
  /// the distance fog (a dimension's, or a liquid's around the eye).
  double update(
    double timeOfDay, {
    double fogDistance = 128.0,
    double overcast = 0.0,
    double flash = 0.0,
    double spaceBlend = 0.0,
    Vector3? up,
    bool alwaysDay = false,
    bool showSkySunDisc = true,
    Vector3? sunDirectionOverride,
    StillSky? still,
    Haze? haze,
  }) {
    final dt = _lastTime < 0 ? 1.0 : (timeOfDay - _lastTime).abs();
    _lastTime = timeOfDay;
    _sinceAmbient += dt;
    final sb = still == null ? spaceBlend.clamp(0.0, 1.0) : 0.0;
    final look = still == null
        ? SkyLook.at(
            timeOfDay,
            sunStep: _sunStep,
            overcast: overcast,
            flash: flash,
            up: up,
            spaceBlend: sb,
            alwaysDay: alwaysDay,
            sunDirectionOverride: sunDirectionOverride,
          )
        : SkyLook.still(still);
    final spaceZenith = Vector3(0.005, 0.008, 0.022);
    final spaceHorizon = Vector3(0.012, 0.018, 0.042);
    final spaceGround = Vector3(0.004, 0.006, 0.016);
    Vector3 lerp3(Vector3 a, Vector3 b, double t) => a * (1.0 - t) + b * t;
    final zenith = sb > 0.0 ? lerp3(look.zenith, spaceZenith, sb) : look.zenith;
    final horizon = sb > 0.0 ? lerp3(look.horizon, spaceHorizon, sb) : look.horizon;
    final ground = sb > 0.0 ? lerp3(look.ground, spaceGround, sb) : look.ground;
    // Quantize the shadow-casting directional light to [_sunStep] radians even
    // when driven by a continuous orbital [sunDirectionOverride] or smooth
    // cross-edge [up] vector. Otherwise flutter_scene's DirectionalShadowCache
    // treats every frame as stale, re-rendering a 2048² cascade at 120 Hz and
    // starving outer cascades until all 4 burst at once (5° lag).
    final rawDir = look.sunDirection;
    final Vector3 steppedSunDir;
    if (_sunStep > 0.0 && rawDir.length2 > 1e-6) {
      final normDir = rawDir.normalized();
      final held = _heldSunDir;
      if (held == null ||
          !identical(still, _sunStill) ||
          held.dot(normDir) < _sunStepCos) {
        _heldSunDir = normDir.clone();
        _sunStill = still;
      }
      steppedSunDir = _heldSunDir!;
    } else {
      _heldSunDir = rawDir.clone();
      _sunStill = still;
      steppedSunDir = rawDir;
    }
    sky
      ..zenithColor = zenith
      ..horizonColor = horizon
      ..groundColor = ground
      ..sunDirection = steppedSunDir
      ..sunColor = showSkySunDisc ? look.sunDiscColor : Vector3.zero();
    sun
      ..color = look.sunColor
      ..intensity = look.sunIntensity * sunScale;
    final radiance = look.ambient * ambientScale;
    // Rebuilding the environment is not free: only when it moved enough, and
    // by the day no more than once in a thousandth of one. The weather moves
    // it on a clock of its own (a bolt is over in a sixth of a second), so a
    // change of the weather's share rebuilds it whatever the day did.
    // A sky of its own coming or going is a change of the same kind.
    final weather = overcast + flash;
    final upMoved = up != null && (up - _ambientUp).length > 0.025;
    final nowMs = _ambientClock.elapsedMilliseconds;
    final cooledDown = nowMs - _lastAmbientMs >= 100;
    if ((radiance - _ambient).length > 0.015 &&
        (weather != _ambientWeather ||
            !identical(still, _ambientStill) ||
            (cooledDown && (_sinceAmbient > 0.001 || upMoved)))) {
      _ambient = radiance;
      if (up != null) _ambientUp = up.clone();
      _lastAmbientMs = nowMs;
      _sinceAmbient = 0.0;
      _ambientWeather = weather;
      _ambientStill = still;
      if (_skyIbl && still == null) {
        scene
          ..skyEnvironment = _skyEnv
          ..environmentIntensity = (ambientScale * (0.65 + 0.35 * (1.0 - sb))).clamp(0.25, 1.0);
        _skyEnv?.invalidate();
      } else {
        scene
          ..skyEnvironment = null
          ..environmentIntensity = 1.0
          ..environment = EnvironmentMap.constantDiffuse(radiance);
      }
    }

    // Dynamic Color Grading per dimension, underwater haze, twilight, and space.
    if (_colorGradingEnabled) {
      final cg = scene.postProcess.colorGrading;
      if (still != null) {
        cg
          ..temperature = 0.24
          ..tint = 0.06
          ..saturation = 1.12
          ..contrast = 1.08
          ..brightness = 1.0;
      } else if (haze != null && haze.followsSky) {
        cg
          ..temperature = -0.22
          ..tint = -0.06
          ..saturation = 1.06
          ..contrast = 1.05
          ..brightness = 0.96;
      } else {
        final dayT = ((look.skyLight - 0.35) / 0.65).clamp(0.0, 1.0);
        final duskT = (1.0 - (dayT - 0.5).abs() * 2.0).clamp(0.0, 1.0) * (1.0 - overcast) * (1.0 - sb);
        cg
          ..temperature = (duskT * 0.14 - (1.0 - dayT) * 0.08 * (1.0 - sb))
          ..tint = 0.0
          ..saturation = 1.04 + duskT * 0.06 - overcast * 0.14
          ..contrast = 1.03 + sb * 0.06
          ..brightness = 1.0;
      }
    }

    final godRaysActive = _godRaysEnabled && sun.castsShadow && still == null && sb < 0.65 && look.sunIntensity > 0.2;
    scene.godRays.enabled = godRaysActive;
    if (godRaysActive) {
      scene.godRays
        ..color = look.sunColor
        ..intensity = (0.38 * (1.0 - sb) * (1.0 - overcast * 0.7)).clamp(0.0, 0.5);
    }
    if (_bloomEnabled) {
      scene.postProcess.bloom.lensFlare.intensity = 0.24 + sb * 0.32;
    }
    if (haze != null) {
      scene.fog
        ..cutoffDistance = 0.0
        ..maxOpacity = 1.0;
      haze.applyTo(scene.fog, look.skyLight);
    } else if (up != null) {
      // Cubic planet world: keep gentle atmospheric perspective near the planet
      // while cutting fog off before orbital/lunar range so both the planet
      // from orbit and the Moon from Earth stay crisp and solid.
      final edge = (fogDistance + sb * 4000.0) * look.fogReach;
      scene.fog
        ..mode = FogMode.linear
        ..color = horizon
        ..maxOpacity = ((1.0 - sb) * 0.35).clamp(0.0, 1.0)
        ..cutoffDistance = 520.0
        ..start = edge - fogBand(edge)
        ..end = edge;
    } else {
      final edge = (fogDistance + sb * 4000.0) * look.fogReach;
      scene.fog
        ..mode = FogMode.linear
        ..color = horizon
        ..maxOpacity = (1.0 - sb).clamp(0.0, 1.0)
        ..cutoffDistance = 0.0
        ..start = edge - fogBand(edge)
        ..end = edge;
    }
    return look.skyLight;
  }
}
