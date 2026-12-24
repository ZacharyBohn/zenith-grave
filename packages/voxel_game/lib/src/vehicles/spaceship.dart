import 'dart:math' as math;

import 'package:flutter/services.dart' show PhysicalKeyboardKey;
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';
import 'package:voxel_engine/core.dart';
import 'package:voxel_scene/voxel_scene.dart';

import '../core/voxel_game.dart';
import '../input/voxel_action.dart';
import 'rideable.dart';
import 'vehicle.dart';
import 'vehicle_spec.dart';

/// Programmatic flight-control override for automated tests or remote control
/// servers. Null fields fall back to live player input.
typedef SpaceshipControlOverride = ({
  double? upward,
  double? downward,
  double? forward,
  double? strafe,
  double? pitchRate,
  double? yawRate,
  double? roll,
});

/// A heavy Newtonian spacecraft of a [SpaceshipSpec].
///
/// Physics are purely Newtonian (`a = F / m`, `dv = a * dt`):
/// - Affected by celestial gravity normally at all times (never disabled while
///   thrusting) according to [SpaceshipSpec.mass].
/// - Ventral lift thrusters (`Space`) apply upward force along the ship's local
///   `+Y` axis.
/// - Twin rear main thrusters (`W`) apply forward thrust force along the ship's
///   local forward (`-Z`) axis; front retro thrusters (`S`) apply reverse force;
///   lateral (`A`/`D`) and dorsal (`Shift`) RCS thrusters provide full 3-axis
///   translational control.
/// - Horizon / stellar-plane aligned attitude (no disorienting 6-DOF roll):
///   mouse look yaws cleanly around the active reference up vector (planet face
///   normal inside Earth's gravity well, Moon face normal inside the Moon's
///   gravity well, or [StarSystemSun.stellarUp] in deep space) and pitches the
///   nose cleanly without flipping upside down. Crossing between planet faces
///   or entering/exiting a gravity well smoothly slerps orientation over
///   [frameTweenSeconds] (`0.35s`, matching on-foot face transitions).
class Spaceship extends Vehicle {
  /// A spaceship of [spec] at [at], pointing [facing] along the local horizon.
  Spaceship(this.spec, super.at, {super.facing});

  /// Duration of the smoothstep orientation transition when crossing planet
  /// faces or aligning to/from the star system's stellar plane (matches
  /// `PlayerEntity.gravityTweenSeconds`).
  static const double frameTweenSeconds = 0.35;

  @override
  final SpaceshipSpec spec;

  /// Seconds of full thruster burn left in the tank ([SpaceshipSpec.secondsPerFuel] a unit).
  double fuel = 0.0;

  /// Horizon-aligned attitude quaternion mapping ship-local axes (`+X` right,
  /// `+Y` up, `-Z` forward) into world space.
  Quaternion orientation = Quaternion.identity();

  /// Ship-local angular velocity (rad/s) for keyboard/scripted pitch & yaw.
  final Vector3 angularVelocity = Vector3.zero();

  /// Active reference frame up normal (planet face, Moon face, or stellar plane).
  Vector3 _frameUp = Vector3(0.0, 1.0, 0.0);

  /// Horizon yaw and pitch (radians) in the active [_frameUp] frame.
  double _yaw = 0.0;
  double _pitch = 0.0;

  /// Smoothstep world-space alignment tween (`0..1` over [frameTweenSeconds])
  /// that eases orientation seamlessly whenever [_frameUp] changes.
  Quaternion _alignRotFrom = Quaternion.identity();
  Quaternion _alignRot = Quaternion.identity();
  double _alignTween = 1.0;

  /// Hysteresis flag so hovering at the gravity-well boundary never bounces.
  bool _inWellFrame = true;

  /// Current target reference up vector (`planet face`, `Moon face`, or
  /// [StarSystemSun.stellarUp] in deep space).
  Vector3 get frameUp => _frameUp.clone();

  /// Progress (`0..1`) of the smooth orientation alignment tween.
  double get alignmentProgress => _alignTween;

  /// Horizon-locked flight is always active (no 6-DOF roll mode).
  bool get rollLocked => true;

  /// True while inside a planet's or Moon's celestial gravity well.
  bool inGravityWell = true;

  /// Active gravity multiplier (`1.0` on home planet surface, `0.35` on Moon
  /// surface, `0.0` in deep space).
  double gravityFactor = 1.0;

  /// Name of the currently dominant gravitational body (`Planet`, `Moon`, or `Space`).
  String gravityBody = 'Planet';

  /// Altitude in blocks above the dominant body's nominal surface (or planet
  /// surface in deep space).
  double surfaceAltitude = 0.0;

  /// True while ventral upward lift thrusters (`Space`) are firing.
  bool firingUpward = false;

  /// True while dorsal downward RCS thrusters (`Shift`) are firing.
  bool firingDownward = false;

  /// True while twin rear main forward thrusters (`W`) are firing.
  bool firingForward = false;

  /// True while nose retro braking thrusters (`S`) are firing.
  bool firingRetro = false;

  /// True while starboard RCS thrusters (`A`, pushing left) are firing.
  bool firingStrafeLeft = false;

  /// True while port RCS thrusters (`D`, pushing right) are firing.
  bool firingStrafeRight = false;

  /// True while roll attitude thrusters (`Q`/`E`) are firing.
  bool firingRoll = false;

  /// True if any primary or RCS thruster is firing this step.
  bool get thrusting =>
      firingUpward || firingDownward || firingForward || firingRetro || firingStrafeLeft || firingStrafeRight;

  /// Last computed net force vector in Newtons (world space, for inspection/tests).
  final Vector3 lastNetForce = Vector3.zero();

  /// Last computed thruster-only force vector in Newtons (world space).
  final Vector3 lastThrusterForce = Vector3.zero();

  /// Optional programmatic control override (used by control server or tests).
  SpaceshipControlOverride? controlOverride;

  // Sub-frame quaternion slerp endpoints so NodeBody's Euler draw never clobbers 6 DOF.
  final Quaternion _rotFrom = Quaternion.identity();
  final Quaternion _rotTo = Quaternion.identity();
  final Quaternion _drawnRot = Quaternion.identity();

  // Mouse-look sensitivity multiplier for a heavy spacecraft (direct 1:1 local
  // rotation without lag/overshoot, slightly weighted compared to on-foot aim).
  static const double _mouseLookScale = 0.72;
  static const double _maxMouseStepRad = 0.35;

  // Thruster exhaust visual nodes and dynamic lighting (null when headless).
  final List<Node> _ventralPlumes = [];
  final List<Node> _rearPlumes = [];
  final List<Node> _retroPlumes = [];
  final List<Node> _dorsalPlumes = [];
  Node? _portRcsPlume;
  Node? _stbdRcsPlume;
  Node? _headlightNode;
  Node? _landingLightNode;
  Node? _ventralLightNode;
  Node? _rearLightNode;
  PointLight? _ventralLight;
  PointLight? _rearLight;
  double _plumePhase = 0.0;

  /// Ship's world-space right vector (`+X` local), using forward Hamilton
  /// rotation matching `Matrix4.setFromTranslationRotation` (note: `vector_math`'s
  /// `Quaternion.rotated` applies the inverse/conjugate rotation).
  Vector3 get rightDir => _rotateVec(orientation, Vector3(1.0, 0.0, 0.0));

  /// Ship's world-space up vector (`+Y` local).
  Vector3 get upDir => _rotateVec(orientation, Vector3(0.0, 1.0, 0.0));

  /// Ship's world-space forward/nose vector (`-Z` local).
  Vector3 get forwardDir => _rotateVec(orientation, Vector3(0.0, 0.0, -1.0));

  /// Sub-frame interpolated orientation for rendering & camera.
  Quaternion get drawnOrientation => _drawnRot.clone();

  /// Sub-frame interpolated world-space right vector.
  Vector3 get drawnRight => _rotateVec(_drawnRot, Vector3(1.0, 0.0, 0.0));

  /// Sub-frame interpolated world-space up vector.
  Vector3 get drawnUp => _rotateVec(_drawnRot, Vector3(0.0, 1.0, 0.0));

  /// Sub-frame interpolated world-space forward vector.
  Vector3 get drawnForward => _rotateVec(_drawnRot, Vector3(0.0, 0.0, -1.0));

  /// Current speed magnitude in metres/second.
  double get speed => velocity.length;

  /// Applies mouse/stick look deltas (radians: `dx` right positive, `dy` down
  /// positive) directly at display rate as intuitive horizon-aligned yaw and
  /// pitch around the active reference frame ([frameUp]).
  void addLookInput(double dx, double dy) {
    var dYaw = -dx * _mouseLookScale;
    var dPitch = -dy * _mouseLookScale;
    final mag = math.sqrt(dYaw * dYaw + dPitch * dPitch);
    if (mag < 1e-7) return;
    if (mag > _maxMouseStepRad) {
      final s = _maxMouseStepRad / mag;
      dYaw *= s;
      dPitch *= s;
    }

    final prev = orientation.clone();
    _yaw += dYaw;
    _pitch = (_pitch + dPitch).clamp(-1.50, 1.50);
    orientation = (_alignRot * _logicalOrientation())..normalize();

    // Apply the exact same world-space delta to the sub-frame slerp endpoints
    // so the 3D ship hull and camera respond at full display rate with zero jitter.
    final deltaWorld = (orientation * prev.conjugated())..normalize();
    _rotFrom.setFrom((deltaWorld * _rotFrom)..normalize());
    _rotTo.setFrom((deltaWorld * _rotTo)..normalize());
    _drawnRot.setFrom((deltaWorld * _drawnRot)..normalize());
    _syncFacingFromOrientation();
    _writeTransform(drawnPosition, _drawnRot);
  }

  /// Directly orients the ship's nose (`-Z`) toward [worldTarget], keeping
  /// wings level with [hintUp] (or the active [frameUp]).
  void pointToward(Vector3 worldTarget, {Vector3? hintUp}) {
    final fwd = worldTarget - position;
    if (fwd.length2 < 1e-6) return;
    fwd.normalize();
    final refUp = (hintUp ?? _frameUp).normalized();
    _frameUp = refUp;
    _alignRotFrom = Quaternion.identity();
    _alignRot = Quaternion.identity();
    _alignTween = 1.0;

    final elev = math.asin(fwd.dot(refUp).clamp(-1.0, 1.0));
    _pitch = elev.clamp(-1.50, 1.50);
    final horiz = fwd - refUp * fwd.dot(refUp);
    if (horiz.length2 > 1e-4) {
      horiz.normalize();
      final t = _frameTangent(refUp);
      final b = refUp.cross(t);
      _yaw = math.atan2(horiz.dot(b), horiz.dot(t));
    }
    orientation = _logicalOrientation();
    angularVelocity.setZero();
    _syncFacingFromOrientation();
    _syncPose(snap: false);
  }

  @override
  Vector3 seat() => position + upDir * spec.seat;

  @override
  void attached(VoxelGame game) {
    super.attached(game);
    // Align initial orientation to the planet's face normal and spawn yaw.
    final planet = game.world.generator.spec.planet;
    if (planet != null) {
      gravityTowards(Vector3(planet.cx.toDouble(), planet.cy.toDouble(), planet.cz.toDouble()), hysteresis: 0.0);
    } else {
      restoreDownGravity();
    }
    _frameUp = upVec.clone();
    _yaw = facing;
    _pitch = 0.0;
    _alignRotFrom = Quaternion.identity();
    _alignRot = Quaternion.identity();
    _alignTween = 1.0;
    orientation = _logicalOrientation();
    _syncPose(snap: true);

    if (game.headless) return;
    _buildThrusterPlumes();
  }

  void _buildThrusterPlumes() {
    // Ventral VTOL upward-lift plumes (4 orange-gold HDR jets firing downward -Y).
    final vtolMat = UnlitMaterial()..baseColorFactor = Vector4(2.1, 1.15, 0.25, 1.0);
    final vtolGeom = BoxMesh.geometry([
      Aabb3.minMax(Vector3(-0.11, -0.95, -0.11), Vector3(0.11, -0.02, 0.11)),
    ]);
    for (final (i, offset) in [
      Vector3(-0.5, 0.12, -0.8),
      Vector3(0.5, 0.12, -0.8),
      Vector3(-0.9, 0.22, 0.6),
      Vector3(0.9, 0.22, 0.6),
    ].indexed) {
      final plume = Node(name: 'ShipVtolPlume$i', mesh: Mesh(vtolGeom, vtolMat))
        ..position = offset
        ..shadowCastingMode = ShadowCastingMode.off
        ..visible = false;
      node.add(plume);
      _ventralPlumes.add(plume);
    }

    // Twin rear main plasma plumes (sleek tapered cyan-blue HDR jets firing aft +Z to push forward -Z).
    final mainMat = UnlitMaterial()..baseColorFactor = Vector4(0.55, 1.75, 2.4, 1.0);
    final mainGeom = BoxMesh.geometry([
      Aabb3.minMax(Vector3(-0.10, -0.10, 0.02), Vector3(0.10, 0.10, 0.62)),
      Aabb3.minMax(Vector3(-0.06, -0.06, 0.62), Vector3(0.06, 0.06, 1.08)),
    ]);
    for (final (i, offset) in [
      Vector3(-0.35, 0.6, 1.52),
      Vector3(0.35, 0.6, 1.52),
    ].indexed) {
      final plume = Node(name: 'ShipMainPlume$i', mesh: Mesh(mainGeom, mainMat))
        ..position = offset
        ..shadowCastingMode = ShadowCastingMode.off
        ..visible = false;
      node.add(plume);
      _rearPlumes.add(plume);
    }

    // Front retro braking plumes (amber jets firing forward -Z to brake).
    final rcsMat = UnlitMaterial()
      ..baseColorFactor = Vector4(1.0, 0.82, 0.42, 1.0)
      ..displayReferred = true;
    final retroGeom = BoxMesh.geometry([
      Aabb3.minMax(Vector3(-0.08, -0.08, -0.8), Vector3(0.08, 0.08, -0.02)),
    ]);
    for (final (i, offset) in [
      Vector3(-0.42, 0.62, -1.55),
      Vector3(0.42, 0.62, -1.55),
    ].indexed) {
      final plume = Node(name: 'ShipRetroPlume$i', mesh: Mesh(retroGeom, rcsMat))
        ..position = offset
        ..shadowCastingMode = ShadowCastingMode.off
        ..visible = false;
      node.add(plume);
      _retroPlumes.add(plume);
    }

    // Dorsal downward-thrust RCS plumes (firing +Y to push ship down -Y).
    final dorsalGeom = BoxMesh.geometry([
      Aabb3.minMax(Vector3(-0.07, 0.02, -0.07), Vector3(0.07, 0.6, 0.07)),
    ]);
    for (final (i, offset) in [
      Vector3(-0.45, 0.95, 0.2),
      Vector3(0.45, 0.95, 0.2),
    ].indexed) {
      final plume = Node(name: 'ShipDorsalPlume$i', mesh: Mesh(dorsalGeom, rcsMat))
        ..position = offset
        ..shadowCastingMode = ShadowCastingMode.off
        ..visible = false;
      node.add(plume);
      _dorsalPlumes.add(plume);
    }

    // Lateral RCS plumes (port fires -X to push right +X; starboard fires +X to push left -X).
    final portGeom = BoxMesh.geometry([
      Aabb3.minMax(Vector3(-0.65, -0.06, -0.06), Vector3(-0.02, 0.06, 0.06)),
    ]);
    final stbdGeom = BoxMesh.geometry([
      Aabb3.minMax(Vector3(0.02, -0.06, -0.06), Vector3(0.65, 0.06, 0.06)),
    ]);
    _portRcsPlume = Node(name: 'ShipPortRcs', mesh: Mesh(portGeom, rcsMat))
      ..position = Vector3(-1.45, 0.5, 0.2)
      ..shadowCastingMode = ShadowCastingMode.off
      ..visible = false;
    _stbdRcsPlume = Node(name: 'ShipStbdRcs', mesh: Mesh(stbdGeom, rcsMat))
      ..position = Vector3(1.45, 0.5, 0.2)
      ..shadowCastingMode = ShadowCastingMode.off
      ..visible = false;
    node
      ..add(_portRcsPlume!)
      ..add(_stbdRcsPlume!);

    // Forward headlight & downward landing floodlight (SpotLightComponents) +
    // dynamic thruster PointLights for illuminating dark planet/lunar terrain.
    final headlight = SpotLight(
      color: Vector3(1.0, 0.96, 0.88),
      intensity: 58.0,
      range: 72.0,
      direction: Vector3(0.0, -0.08, -1.0)..normalize(),
      innerConeAngle: 0.24,
      outerConeAngle: 0.56,
    );
    _headlightNode = Node(name: 'ShipHeadlight')
      ..position = Vector3(0.0, 0.72, -1.65)
      ..visible = false
      ..addComponent(SpotLightComponent(headlight));

    final landingLight = SpotLight(
      color: Vector3(0.88, 0.94, 1.0),
      intensity: 34.0,
      range: 42.0,
      direction: Vector3(0.0, -1.0, 0.0),
      innerConeAngle: 0.32,
      outerConeAngle: 0.68,
    );
    _landingLightNode = Node(name: 'ShipLandingLight')
      ..position = Vector3(0.0, 0.12, 0.0)
      ..visible = false
      ..addComponent(SpotLightComponent(landingLight));

    _ventralLight = PointLight(color: Vector3(1.0, 0.58, 0.18), intensity: 24.0, range: 20.0);
    _ventralLightNode = Node(name: 'ShipVentralLight')
      ..position = Vector3(0.0, -0.35, 0.0)
      ..visible = false
      ..addComponent(PointLightComponent(_ventralLight!));

    _rearLight = PointLight(color: Vector3(0.32, 0.86, 1.0), intensity: 26.0, range: 22.0);
    _rearLightNode = Node(name: 'ShipRearLight')
      ..position = Vector3(0.0, 0.6, 1.85)
      ..visible = false
      ..addComponent(PointLightComponent(_rearLight!));

    node
      ..add(_headlightNode!)
      ..add(_landingLightNode!)
      ..add(_ventralLightNode!)
      ..add(_rearLightNode!);
  }

  @override
  void beginStep() {
    super.beginStep();
    _rotFrom.setFrom(_rotTo);
  }

  @override
  void drawNode(double alpha) {
    super.drawNode(alpha);
    final t = alpha.clamp(0.0, 1.0);
    _drawnRot.setFrom(_slerpQuat(_rotFrom, _rotTo, t));
    _writeTransform(drawnPosition, _drawnRot);
  }

  void _syncPose({bool snap = false}) {
    syncNode(yaw: facing, snap: snap);
    _rotTo.setFrom(orientation);
    if (snap) _rotFrom.setFrom(orientation);
    _drawnRot.setFrom(orientation);
    _writeTransform(position, _drawnRot);
  }

  void _writeTransform(Vector3 pos, Quaternion rot) {
    node.mutateLocalTransform((m) => m.setFromTranslationRotation(pos, rot));
  }

  @override
  void alone(VoxelGame game, double dt) {
    _stepPhysics(
      dt,
      upward: 0.0,
      downward: 0.0,
      forward: 0.0,
      strafe: 0.0,
      rollCmd: 0.0,
      keyPitchCmd: 0.0,
      keyYawCmd: 0.0,
      piloted: false,
    );
  }

  @override
  void carry(double dt, RideInput input) {
    final gameplay = game.gameplay;
    final inp = game.input;

    final ov = controlOverride;
    var upCmd = ov?.upward ?? (input.jump ? 1.0 : 0.0);
    var downCmd = ov?.downward ?? (gameplay && inp.down(VoxelAction.sprint) ? 1.0 : 0.0);
    var fwdCmd = ov?.forward ?? input.forward;
    var strafeCmd = ov?.strafe ?? input.turn;

    // Roll is disabled: ship stays horizon-aligned to planet/Moon faces and
    // smoothly aligns to the stellar plane in deep space.
    const double rollCmd = 0.0;

    double keyPitchCmd = ov?.pitchRate != null ? (ov!.pitchRate! / spec.pitchRate).clamp(-1.0, 1.0) : 0.0;
    double keyYawCmd = ov?.yawRate != null ? (ov!.yawRate! / spec.yawRate).clamp(-1.0, 1.0) : 0.0;
    if (ov?.pitchRate == null && gameplay && identical(rider, game.player)) {
      if (inp.keyDown(PhysicalKeyboardKey.arrowUp)) keyPitchCmd += 1.0;
      if (inp.keyDown(PhysicalKeyboardKey.arrowDown)) keyPitchCmd -= 1.0;
    }
    if (ov?.yawRate == null && gameplay && identical(rider, game.player)) {
      if (inp.keyDown(PhysicalKeyboardKey.arrowLeft)) keyYawCmd += 1.0;
      if (inp.keyDown(PhysicalKeyboardKey.arrowRight)) keyYawCmd -= 1.0;
    }

    upCmd = upCmd.clamp(0.0, 1.0);
    downCmd = downCmd.clamp(0.0, 1.0);
    fwdCmd = fwdCmd.clamp(-1.0, 1.0);
    strafeCmd = strafeCmd.clamp(-1.0, 1.0);

    final wantsThrusters = upCmd > 0.0 || downCmd > 0.0 || fwdCmd.abs() > 0.0 || strafeCmd.abs() > 0.0;
    if (wantsThrusters && fuel < 0.5) _refuel(game);

    _stepPhysics(
      dt,
      upward: upCmd,
      downward: downCmd,
      forward: fwdCmd,
      strafe: strafeCmd,
      rollCmd: rollCmd,
      keyPitchCmd: keyPitchCmd,
      keyYawCmd: keyYawCmd,
      piloted: true,
    );
  }

  void _refuel(VoxelGame game) {
    if (!identical(rider, game.player)) return;
    if (!game.player.spec.creative && !game.player.inventory.remove(spec.fuelItem, 1)) return;
    fuel += spec.secondsPerFuel;
  }

  void _stepPhysics(
    double dt, {
    required double upward,
    required double downward,
    required double forward,
    required double strafe,
    required double rollCmd,
    required double keyPitchCmd,
    required double keyYawCmd,
    required bool piloted,
  }) {
    final world = game.world;
    final planet = world.generator.spec.planet;
    final moon = game.moon;

    // 1. Evaluate gravitational environment (home planet, Moon, or deep space).
    var insidePlanetVoxelZone = planet == null;
    var spaceFactor = 0.0;
    var gravScale = 1.0;

    if (planet != null) {
      final pCenter = Vector3(planet.cx.toDouble(), planet.cy.toDouble(), planet.cz.toDouble());
      final pCheb = math.max(
        (position.x - pCenter.x).abs(),
        math.max((position.y - pCenter.y).abs(), (position.z - pCenter.z).abs()),
      );
      final pAlt = math.max(0.0, pCheb - planet.halfBlocks);
      insidePlanetVoxelZone = pCheb <= planet.halfBlocks + planet.maxPeakBlocks + 16.0;

      final weatherAlt = game.weatherShell?.altitude ?? PlanetWeatherShell.defaultAltitude;
      final planetGrav = planetGravityFactor(pAlt, weatherAltitude: weatherAlt);
      final moonGrav = moon?.gravityStrengthAt(position) ?? 0.0;

      if (moon != null && moonGrav > planetGrav && moonGrav > 0.001) {
        gravityTowards(moon.center, hysteresis: 1.5);
        gravScale = moonGrav;
        gravityBody = 'Moon';
        surfaceAltitude = moon.surfaceDistance(position);
        // Moon has no atmosphere (vacuum drag = 0).
        spaceFactor = 1.0;
      } else if (planetGrav > 0.001) {
        gravityTowards(pCenter, hysteresis: 1.5);
        gravScale = planetGrav;
        gravityBody = 'Planet';
        surfaceAltitude = pAlt;
        spaceFactor = ((pAlt - 80.0) / math.max(1.0, weatherAlt - 80.0)).clamp(0.0, 1.0);
      } else {
        // Deep space vacuum: zero gravity well, aligned to stellar plane (+Y up).
        restoreDownGravity();
        gravScale = 0.0;
        gravityBody = 'Space';
        surfaceAltitude = pAlt;
        spaceFactor = 1.0;
      }
    } else {
      restoreDownGravity();
      gravScale = 1.0;
      gravityBody = 'Planet';
      surfaceAltitude = math.max(0.0, position.y);
      spaceFactor = 0.0;
    }

    gravityFactor = gravScale;
    inGravityWell = gravScale > 0.01;

    // Smoothly align ship orientation to the active gravity face or stellar
    // plane (with hysteresis so boundary flight never oscillates).
    if (_inWellFrame) {
      if (gravScale <= 0.005) _inWellFrame = false;
    } else {
      if (gravScale >= 0.04) _inWellFrame = true;
    }
    final desiredFrameUp = _inWellFrame ? upVec : StarSystemSun.stellarUp;
    if (_alignTween >= 1.0 && _frameUp.dot(desiredFrameUp) < 0.999) {
      _transitionFrameUp(desiredFrameUp);
    }

    // Wait for voxel chunks only when actually inside the planet's solid terrain envelope.
    if (insidePlanetVoxelZone && !world.isLoaded(IVec3.floor(position))) return;

    // 2. Attitude & 6-DOF rotation update (quaternion integration with inertia).
    _updateAttitude(dt, rollCmd: rollCmd, keyPitchCmd: keyPitchCmd, keyYawCmd: keyYawCmd, piloted: piloted);

    // 3. Thruster activation & fuel consumption.
    final hasFuel = fuel > 0.0;
    final up = hasFuel ? upward : 0.0;
    final down = hasFuel ? downward : 0.0;
    final fwd = hasFuel ? forward : 0.0;
    final str = hasFuel ? strafe : 0.0;

    firingUpward = up > 0.01;
    firingDownward = down > 0.01;
    firingForward = fwd > 0.01;
    firingRetro = fwd < -0.01;
    firingStrafeLeft = str < -0.01;
    firingStrafeRight = str > 0.01;
    firingRoll = false;

    if (hasFuel && thrusting) {
      final burnRate = (up + fwd.clamp(0.0, 1.0) + (-fwd).clamp(0.0, 1.0) * 0.4 + down * 0.3 + str.abs() * 0.3)
          .clamp(0.15, 1.4);
      fuel = math.max(0.0, fuel - dt * burnRate);
    }

    // 4. Newtonian force accumulation (F = F_gravity + F_thrusters + F_drag).
    final netForce = Vector3.zero();
    final thrusterForce = Vector3.zero();

    // Normal gravity ALWAYS acts on the heavy spacecraft (never skipped while thrusting!).
    if (gravScale > 0.0) {
      netForce.addScaled(gravityDir, spec.mass * gravity * gravScale);
    }

    // Ship-local basis vectors from current 6-DOF orientation.
    final shipUp = upDir;
    final shipFwd = forwardDir;
    final shipRight = rightDir;

    // Ventral upward lift thrusters (+shipUp) & dorsal downward thrusters (-shipUp).
    if (up > 0.0) {
      thrusterForce.addScaled(shipUp, spec.upwardThrust * up);
    }
    if (down > 0.0) {
      thrusterForce.addScaled(shipUp, -spec.rcsThrust * down);
    }

    // Rear main thrusters (+shipFwd) & nose retro thrusters (-shipFwd).
    if (fwd > 0.0) {
      thrusterForce.addScaled(shipFwd, spec.forwardThrust * fwd);
    } else if (fwd < 0.0) {
      thrusterForce.addScaled(shipFwd, spec.retroThrust * fwd);
    }

    // Lateral RCS strafe thrusters (±shipRight).
    if (str != 0.0) {
      thrusterForce.addScaled(shipRight, spec.rcsThrust * str);
    }

    netForce.add(thrusterForce);

    // Aerodynamic drag only inside a planetary atmosphere (0 in vacuum space / Moon).
    final atmoDensity = (1.0 - spaceFactor).clamp(0.0, 1.0);
    if (atmoDensity > 0.0 && spec.atmosphereDrag > 0.0) {
      netForce.addScaled(velocity, -spec.mass * spec.atmosphereDrag * atmoDensity);
    }

    lastThrusterForce.setFrom(thrusterForce);
    lastNetForce.setFrom(netForce);

    // 5. Integrate acceleration into velocity: dv = (F / m) * dt.
    velocity.addScaled(netForce, dt / spec.mass);

    // Safety speed cap so collision sweeps stay accurate.
    final spd = velocity.length;
    if (spd > spec.maxSpeed) {
      velocity.scale(spec.maxSpeed / spd);
    }

    // 6. Move & resolve solid terrain collision (planet voxels or Moon relief).
    if (insidePlanetVoxelZone) {
      move(dt);
    } else {
      position.addScaled(velocity, dt);
      onFloor = moon != null && moon.resolveSurface(position, velocity);
    }

    // Heavy landing-skid friction against tangential sliding while grounded.
    if (onFloor && inGravityWell) {
      final n = upVec;
      final vNorm = velocity.dot(n);
      final vTan = velocity - n * vNorm;
      final friction = math.exp(-10.0 * dt);
      velocity
        ..setFrom(vTan * friction)
        ..addScaled(n, vNorm);
    }

    // Legacy open-sky ceiling break-up (ignored on cubic planets).
    if (planet == null && position.y > spec.ceiling) removed = true;

    _syncFacingFromOrientation();
    _updateThrusterPlumes(
      dt,
      spaceFactor: spaceFactor,
      dynamicLights: game.settings.value.dynamicLights,
      piloted: rider != null,
    );
    _syncPose(snap: false);
  }

  void _updateAttitude(
    double dt, {
    required double rollCmd,
    required double keyPitchCmd,
    required double keyYawCmd,
    required bool piloted,
  }) {
    // Advance smoothstep orientation alignment tween (planet face <-> planet
    // face, gravity well <-> stellar plane) over frameTweenSeconds (0.35s).
    if (_alignTween < 1.0) {
      _alignTween = math.min(1.0, _alignTween + dt / frameTweenSeconds);
      final s = _alignTween * _alignTween * (3.0 - 2.0 * _alignTween);
      _alignRot = _slerpQuat(_alignRotFrom, Quaternion.identity(), s);
    } else {
      _alignRot = Quaternion.identity();
    }

    // Target angular rates from optional arrow keys / programmatic overrides;
    // mouse look is applied immediately in addLookInput.
    final targetPitch = piloted ? keyPitchCmd * spec.pitchRate : 0.0;
    final targetYaw = piloted ? keyYawCmd * spec.yawRate : 0.0;

    final maxDeltaW = spec.angularAccel * 2.4 * dt;
    final damp = math.exp(-spec.angularDamping * dt);

    double stepAxis(double current, double target, bool hasInput) {
      if (hasInput) {
        final diff = target - current;
        return current + diff.clamp(-maxDeltaW, maxDeltaW);
      }
      return current * damp;
    }

    angularVelocity.x = stepAxis(angularVelocity.x, targetPitch, piloted && keyPitchCmd.abs() > 0.01);
    angularVelocity.y = stepAxis(angularVelocity.y, targetYaw, piloted && keyYawCmd.abs() > 0.01);
    angularVelocity.z = 0.0;

    _pitch = (_pitch + angularVelocity.x * dt).clamp(-1.50, 1.50);
    _yaw += angularVelocity.y * dt;

    // If parked unattended on solid ground in a gravity well, gently level pitch.
    if (!piloted && onFloor && inGravityWell) {
      _pitch *= math.exp(-5.0 * dt);
    }

    orientation = (_alignRot * _logicalOrientation())..normalize();
  }

  /// Canonical horizontal forward axis (`yaw = 0`) for any reference up normal.
  static Vector3 _frameTangent(Vector3 u) {
    if (u.x.abs() > 0.5) return Vector3(0.0, 0.0, -1.0);
    if (u.z.abs() > 0.5) return Vector3(-1.0, 0.0, 0.0);
    return u.y >= 0.0 ? Vector3(0.0, 0.0, -1.0) : Vector3(0.0, 0.0, 1.0);
  }

  /// Computes the horizon-locked quaternion for `(_yaw, _pitch)` in [_frameUp].
  Quaternion _logicalOrientation() {
    final u = _frameUp;
    final t = _frameTangent(u);
    final flatFwd = (t * math.cos(_yaw) + u.cross(t) * math.sin(_yaw))..normalize();
    final r = flatFwd.cross(u)..normalize();
    final fwd = (flatFwd * math.cos(_pitch) + u * math.sin(_pitch))..normalize();
    final up = r.cross(fwd)..normalize();
    return _quatFromBasis(r, up, -fwd);
  }

  /// Smoothly transitions [_frameUp] to [newUp] over [frameTweenSeconds] (0.35s)
  /// preserving the exact current world orientation at `t = 0` with zero snap.
  void _transitionFrameUp(Vector3 newUp, {bool snap = false}) {
    final targetUp = newUp.normalized();
    if (_frameUp.dot(targetUp) > 0.999) return;
    final oldWorldRot = orientation.clone();
    final oldFwd = forwardDir.clone();

    _frameUp = targetUp;
    final elev = math.asin(oldFwd.dot(targetUp).clamp(-1.0, 1.0));
    _pitch = elev.clamp(-1.50, 1.50);
    var horiz = oldFwd - targetUp * oldFwd.dot(targetUp);
    if (horiz.length2 < 1e-4) {
      final fallback = _rotateVec(oldWorldRot, Vector3(0.0, -1.0, 0.0));
      horiz = fallback - targetUp * fallback.dot(targetUp);
    }
    if (horiz.length2 > 1e-4) {
      horiz.normalize();
      final t = _frameTangent(targetUp);
      final b = targetUp.cross(t);
      _yaw = math.atan2(horiz.dot(b), horiz.dot(t));
    }

    final newLogical = _logicalOrientation();
    if (snap) {
      _alignRotFrom = Quaternion.identity();
      _alignRot = Quaternion.identity();
      _alignTween = 1.0;
      orientation = newLogical;
    } else {
      _alignRotFrom = (oldWorldRot * newLogical.conjugated())..normalize();
      _alignRot = _alignRotFrom.clone();
      _alignTween = 0.0;
      orientation = (_alignRot * newLogical)..normalize();
    }
  }

  /// Exact forward Hamilton rotation `q * v * q^*`, matching
  /// `Matrix4.setFromTranslationRotation` and `Quaternion.asRotationMatrix()`.
  /// (Dart's `vector_math` `Quaternion.rotated` computes the conjugate inverse.)
  static Vector3 _rotateVec(Quaternion q, Vector3 v) {
    final ux = q.x, uy = q.y, uz = q.z, w = q.w;
    final tx = 2.0 * (uy * v.z - uz * v.y);
    final ty = 2.0 * (uz * v.x - ux * v.z);
    final tz = 2.0 * (ux * v.y - uy * v.x);
    return Vector3(
      v.x + w * tx + (uy * tz - uz * ty),
      v.y + w * ty + (uz * tx - ux * tz),
      v.z + w * tz + (ux * ty - uy * tx),
    );
  }

  void _syncFacingFromOrientation() {
    final fwd = forwardDir;
    final horiz = fwd.x * fwd.x + fwd.z * fwd.z;
    if (horiz > 1e-6) {
      facing = math.atan2(-fwd.x, -fwd.z);
    }
  }

  void _updateThrusterPlumes(
    double dt, {
    required double spaceFactor,
    bool dynamicLights = true,
    bool piloted = false,
  }) {
    if (_ventralPlumes.isEmpty && _rearPlumes.isEmpty) return;
    _plumePhase += dt * 42.0;
    final pulseA = 1.0 + math.sin(_plumePhase) * 0.22;
    final pulseB = 1.0 + math.cos(_plumePhase * 1.37) * 0.16;

    for (final p in _ventralPlumes) {
      p.visible = firingUpward;
      if (firingUpward) {
        p.scale = Vector3(pulseB, 0.9 + pulseA * 0.35, pulseB);
      }
    }
    for (final p in _rearPlumes) {
      p.visible = firingForward;
      if (firingForward) {
        p.scale = Vector3(pulseB, pulseB, 0.88 + spaceFactor * 0.35 + pulseA * 0.18);
      }
    }
    for (final p in _retroPlumes) {
      p.visible = firingRetro;
      if (firingRetro) {
        p.scale = Vector3(pulseB, pulseB, pulseA);
      }
    }
    for (final p in _dorsalPlumes) {
      p.visible = firingDownward;
      if (firingDownward) {
        p.scale = Vector3(pulseB, pulseA, pulseB);
      }
    }
    if (_portRcsPlume case final p?) {
      p.visible = firingStrafeRight;
      if (firingStrafeRight) p.scale = Vector3(pulseA, pulseB, pulseB);
    }
    if (_stbdRcsPlume case final p?) {
      p.visible = firingStrafeLeft;
      if (firingStrafeLeft) p.scale = Vector3(pulseA, pulseB, pulseB);
    }

    _headlightNode?.visible = dynamicLights && piloted;
    _landingLightNode?.visible = dynamicLights && piloted && inGravityWell && surfaceAltitude < 65.0;
    if (_ventralLightNode case final vl?) {
      vl.visible = dynamicLights && firingUpward;
      if (vl.visible) _ventralLight!.intensity = 22.0 * pulseA;
    }
    if (_rearLightNode case final rl?) {
      rl.visible = dynamicLights && firingForward;
      if (rl.visible) _rearLight!.intensity = 24.0 * pulseA;
    }
  }

  static Quaternion _quatFromBasis(Vector3 right, Vector3 up, Vector3 back) {
    final m = Matrix3.columns(right, up, back);
    return Quaternion.fromRotation(m)..normalize();
  }

  static Quaternion _slerpQuat(Quaternion a, Quaternion b, double t) {
    var bx = b.x, by = b.y, bz = b.z, bw = b.w;
    var dot = a.x * bx + a.y * by + a.z * bz + a.w * bw;
    if (dot < 0.0) {
      dot = -dot;
      bx = -bx;
      by = -by;
      bz = -bz;
      bw = -bw;
    }
    if (dot > 0.9995) {
      return Quaternion(
        a.x + (bx - a.x) * t,
        a.y + (by - a.y) * t,
        a.z + (bz - a.z) * t,
        a.w + (bw - a.w) * t,
      )..normalize();
    }
    final theta = math.acos(dot.clamp(-1.0, 1.0));
    final sinT = math.sin(theta);
    final w0 = math.sin((1.0 - t) * theta) / sinT;
    final w1 = math.sin(t * theta) / sinT;
    return Quaternion(
      a.x * w0 + bx * w1,
      a.y * w0 + by * w1,
      a.z * w0 + bz * w1,
      a.w * w0 + bw * w1,
    )..normalize();
  }

  /// Planet gravity tapers smoothly from 1.0 near the surface (`<= 80` blocks)
  /// to 0.0 at the weather line ([weatherAltitude]).
  static double planetGravityFactor(
    double surfaceAltitude, {
    double weatherAltitude = PlanetWeatherShell.defaultAltitude,
  }) {
    if (surfaceAltitude <= 80.0) return 1.0;
    if (surfaceAltitude >= weatherAltitude) return 0.0;
    final t = ((surfaceAltitude - 80.0) / math.max(1.0, weatherAltitude - 80.0)).clamp(0.0, 1.0);
    return 1.0 - t * t * (3.0 - 2.0 * t);
  }

  @override
  Map<String, Object?> get row => {
    ...super.row,
    'fuel': fuel,
    'quat': [orientation.x, orientation.y, orientation.z, orientation.w],
    'frameUp': [_frameUp.x, _frameUp.y, _frameUp.z],
    'yaw': _yaw,
    'pitch': _pitch,
  };

  @override
  void restoreRow(Map<String, Object?> row) {
    final f = row['fuel'];
    if (f is num) fuel = f.toDouble();
    final fu = row['frameUp'];
    if (fu is List && fu.length == 3) {
      _frameUp = Vector3(
        (fu[0]! as num).toDouble(),
        (fu[1]! as num).toDouble(),
        (fu[2]! as num).toDouble(),
      )..normalize();
    }
    final ry = row['yaw'];
    if (ry is num) _yaw = ry.toDouble();
    final rp = row['pitch'];
    if (rp is num) _pitch = rp.toDouble().clamp(-1.50, 1.50);
    final q = row['quat'];
    if (q is List && q.length == 4) {
      orientation = Quaternion(
        (q[0]! as num).toDouble(),
        (q[1]! as num).toDouble(),
        (q[2]! as num).toDouble(),
        (q[3]! as num).toDouble(),
      )..normalize();
      _alignRotFrom = Quaternion.identity();
      _alignRot = Quaternion.identity();
      _alignTween = 1.0;
      _rotFrom.setFrom(orientation);
      _rotTo.setFrom(orientation);
      _drawnRot.setFrom(orientation);
      _writeTransform(position, _drawnRot);
    }
  }
}
