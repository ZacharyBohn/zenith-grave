import 'dart:math' as math;
import 'dart:typed_data';

import 'package:voxel_engine/core.dart';
import 'package:voxel_scene/voxel_scene.dart';

import 'rig.dart';
import 'rig_clip.dart';
import 'rig_pose.dart';

/// How a body plan moves: the numbers a [RigAnimator] poses with. The
/// defaults are the kit's; a game tunes its own creatures' feel here.
class RigMotion {
  /// The kit's motion.
  const RigMotion({
    this.gaitRate,
    this.wingRate = 22.0,
    this.wingSweep = 0.9,
    this.wingFold = -0.15,
    this.wingFoldSpan = 0.55,
    this.swingSeconds = 0.35,
    this.landSquash = 0.35,
    this.landSeconds = 0.2,
    this.swingNod = 0.4,
    this.swingPeck = 0.6,
  });

  /// Walk cycles, radians per metre; null for the body plan's own.
  final double? gaitRate;

  /// The wingbeat, radians a second.
  final double wingRate;

  /// How far up and down the beat carries the tip, radians.
  final double wingSweep;

  /// The folded wing's angle, radians.
  final double wingFold;

  /// How far a folded wing's span draws in (voxels cannot fold).
  final double wingFoldSpan;

  /// How long an attack swing takes, seconds.
  final double swingSeconds;

  /// How flat a blob splats the tick it lands, and how long it takes back.
  final double landSquash, landSeconds;

  /// How far a quadruped's head dips on a swing, and a bird's pecks.
  final double swingNod, swingPeck;

  /// A wing's angle at [phase], positive up, blended out of the fold by
  /// [weight].
  double wingAngle(double phase, double weight) => lerpd(wingFold, math.sin(phase) * wingSweep, weight);

  /// The body plan's own walk cycles per metre.
  static double gaitRateOf(RigKind kind) => switch (kind) {
    RigKind.bird => 4.2,
    RigKind.spider => 3.0,
    RigKind.quadruped => 2.6,
    _ => 2.2,
  };
}

/// Poses a body plan's named parts every frame (`body`, `head`, `leg0`..,
/// `arm0`, `arm1`, `wing0`, `wing1`, `tail`), whatever built them: legs trot
/// on their diagonals, alternate or walk a spider's tetrapod, wings beat in the
/// air and fold on the ground, a tail sways, arms swing and chop, a blob
/// squashes and splats. The walk eases in and out and is cycled by distance.
class RigAnimator {
  /// An animator of [parts] as a [kind]; [armRest] holds a humanoid's arms
  /// (1.4 out in front, 0 at the sides), [legFan] a spider's resting splay.
  RigAnimator(
    this.kind,
    this.parts, {
    this.motion = const RigMotion(),
    this.armRest = 0.0,
    List<double>? legFan,
    this.walkClip,
    this.sprintClip,
    this.dodgeRollClip,
    this.jumpClip,
    this.slashClip,
  }) : legFan = legFan ?? [],
       _gaitRate = motion.gaitRate ?? RigMotion.gaitRateOf(kind);

  /// Optional data-driven animation clips (extracted from video or authored in Blender).
  final RigClip? walkClip;
  final RigClip? sprintClip;
  final RigClip? dodgeRollClip;
  final RigClip? jumpClip;
  final RigClip? slashClip;

  /// Normalized clip phase in `[0, 1)` when [walkClip] / [sprintClip] is active.
  double walkPhaseU = 0.0;

  /// Blend weight between walk (`0`) and sprint (`1`) locomotion clips.
  double sprintWeight = 0.0;

  /// Whole-body root transform offsets emitted by acrobatic clips (dodge roll).
  double rootRx = 0.0;
  double rootRy = 0.0;
  double rootRz = 0.0;
  double rootOffY = 0.0;
  double rootOffZ = 0.0;

  double _dodgeTime = -1.0;
  double _jumpTime = -1.0;
  double _slashTime = -1.0;

  /// Whether a dodge/barrel roll clip is currently playing.
  bool get isDodging => _dodgeTime >= 0.0;

  /// Starts a combat dodge/barrel roll clip from the beginning.
  void startDodgeRoll() {
    if (dodgeRollClip != null) _dodgeTime = 0.0;
  }

  /// Starts the jump animation clip.
  void startJump() {
    if (jumpClip != null) _jumpTime = 0.0;
  }

  /// The body plan.
  final RigKind kind;

  /// The parts posed.
  final Map<String, RigPart> parts;

  /// How it moves.
  final RigMotion motion;

  /// Where a humanoid's arms hang at rest.
  final double armRest;

  /// A spider's resting splay, per leg.
  final List<double> legFan;

  final double _gaitRate;

  /// The walk cycle, radians.
  double phase = 0.0;

  /// How much of the walk is in.
  double moveWeight = 0.0;

  /// The wingbeat, radians, on its own clock.
  double wingPhase = 0.0;

  /// How much of the beat is in against the fold.
  double wingWeight = 0.0;

  /// How far a humanoid's arms are spread for a glide, 0 to 1.
  double glideWeight = 0.0;

  /// How far a gliding humanoid's arms reach out from its sides, radians.
  static const double glideSpread = 1.4;

  /// The attack swing, 1 down to 0.
  double swing = 0.0;

  /// A blob's height over its rest (it keeps its volume).
  double squash = 1.0;

  double _landSquash = 0.0;
  bool _wasOnFloor = true;

  /// How far the held pose is in, 0 to 1.
  double heldWeight = 0.0;

  // The pose blended in, kept while it fades out after it is let go.
  RigPose? _blended;

  // The parts the last frame's pose wrote over, and their angles before it
  // did: put back before the walk poses again, so a part the walk does not
  // drive comes back to where it was as the weight goes.
  final List<RigPart> _posed = [];
  Float64List _unposed = Float64List(0);

  /// How far the held pose leans the whole body now, radians: its lean by
  /// [heldWeight] (`RigInstance.place` adds it to the topple).
  double get lean => (_blended?.lean ?? 0.0) * heldWeight;

  /// Starts an attack swing / sword slash (a humanoid's arm, a bird's peck).
  void startSwing() {
    swing = 1.0;
    if (slashClip != null) _slashTime = 0.0;
  }

  /// How far forward a seated humanoid's legs reach, radians: a little short
  /// of level, the knees over the seat's edge.
  static const double seatedLegs = 1.45;

  /// Poses the parts for one frame of [dt] at [age] seconds (the idle
  /// clock): moving at [speed], standing [onFloor] or [flying], rising at
  /// [verticalSpeed]; [lookYaw] turns the head (relative to the body), null
  /// for straight ahead. [seated], a humanoid sits, its legs out in front
  /// ([seatedLegs]); the other plans have no seat of their own and only
  /// stand still. [gliding], a humanoid spreads its arms ([glideSpread]).
  /// [held] blends its parts' angles in over all of that at its rate
  /// ([heldWeight]), and out at the same rate once it is null; a part it
  /// names that the rig lacks throws [ArgumentError]. Parts are applied by
  /// the caller.
  void pose(
    double dt, {
    required double age,
    required double speed,
    bool onFloor = true,
    bool flying = false,
    bool sprinting = false,
    double? lookYaw,
    double verticalSpeed = 0.0,
    bool seated = false,
    bool gliding = false,
    RigPose? held,
  }) {
    for (var i = 0; i < _posed.length; i++) {
      _posed[i]
        ..rx = _unposed[i * 3]
        ..ry = _unposed[i * 3 + 1]
        ..rz = _unposed[i * 3 + 2];
    }
    _posed.clear();
    moveWeight = lerpd(moveWeight, speed > 0.3 ? 1.0 : 0.0, math.min(1.0, dt * 8.0));
    phase += dt * speed * _gaitRate;
    final a = math.sin(phase) * 0.7 * moveWeight;
    final head = parts['head'];
    if (head != null) head.ry = lerpAngle(head.ry, (lookYaw ?? 0.0).clamp(-1.2, 1.2), math.min(1.0, dt * 5.0));
    // Wings beat in the air, fold on the ground; the tip twists over the top
    // so the beat reads as a stroke, not a hinge.
    final left = parts['wing0'], right = parts['wing1'];
    if (left != null && right != null) {
      wingWeight = lerpd(wingWeight, flying || !onFloor ? 1.0 : 0.0, math.min(1.0, dt * 8.0));
      if (wingWeight > 0.001) wingPhase = (wingPhase + dt * motion.wingRate) % (math.pi * 2);
      final angle = motion.wingAngle(wingPhase, wingWeight);
      final twist = math.cos(wingPhase) * 0.3 * wingWeight;
      final span = lerpd(motion.wingFoldSpan, 1.0, wingWeight);
      left
        ..rz = -angle
        ..rx = twist
        ..sx = span;
      right
        ..rz = angle
        ..rx = twist
        ..sx = span;
    }
    // Four legs trot on their diagonals, two alternate, eight walk the
    // alternating tetrapod: four reach while four push.
    for (var i = 0; i < 8; i++) {
      final p = parts['leg$i'];
      if (p == null) continue;
      if (kind == RigKind.spider) {
        final side = i % 2 == 0 ? 1.0 : -1.0;
        final group = ((i % 2) ^ ((i ~/ 2) % 2)) == 0 ? 1.0 : -1.0;
        p.rz = math.sin(phase) * 0.3 * group * moveWeight + math.sin(age * 1.7 + i) * 0.05;
        p.ry = legFan[i] + math.cos(phase) * 0.3 * group * side * moveWeight;
      } else {
        final stride = ((i % 2 == 0) == (i < 2)) ? a : -a;
        // A bird in the air tucks its legs back instead of pedalling.
        p.rx = kind == RigKind.bird ? lerpd(stride, 0.9, wingWeight) : stride;
      }
    }
    final tail = parts['tail'];
    if (tail != null) {
      tail.ry = math.sin(age * 1.6) * 0.18 + a * 0.35;
      tail.rx = -0.5 * wingWeight + math.cos(phase) * 0.12 * moveWeight;
    }
    swing = math.max(swing - dt / motion.swingSeconds, 0.0);
    switch (kind) {
      case RigKind.quadruped:
        // The body rises twice a cycle, the head nods a beat behind.
        final lift = math.sin(phase * 2.0) * 0.02 * moveWeight;
        parts['body']
          ?..offY = lift
          ..rx = -a * 0.06;
        head
          ?..offY = lift * 0.8
          ..rx = math.sin(phase * 2.0 + 0.7) * 0.10 * moveWeight - swing * motion.swingNod;
      case RigKind.humanoid:
        rootRx = 0.0;
        rootRy = 0.0;
        rootRz = 0.0;
        rootOffY = 0.0;
        rootOffZ = 0.0;
        glideWeight = lerpd(glideWeight, gliding ? 1.0 : 0.0, math.min(1.0, dt * 8.0));
        final chop = math.sin((1.0 - swing) * math.pi) * 1.3 * (swing > 0.0 ? 1.0 : 0.0);
        final clip = walkClip;
        if (clip != null) {
          // 1. Highest priority: GW2 combat barrel/dodge roll (full-body 360° roll).
          final roll = dodgeRollClip;
          if (_dodgeTime >= 0.0 && roll != null) {
            _dodgeTime += dt;
            if (_dodgeTime >= roll.duration) {
              _dodgeTime = -1.0;
            } else {
              final u = (_dodgeTime / roll.duration).clamp(0.0, 1.0);
              rootRx = roll.sample('root', 'rx', u);
              rootRy = roll.sample('root', 'ry', u);
              rootRz = roll.sample('root', 'rz', u);
              rootOffY = roll.sample('root', 'offY', u);
              rootOffZ = roll.sample('root', 'offZ', u);
              _applyFullClip(roll, u, 1.0, headLookYaw: 0.0);
              break;
            }
          }

          // 2. Locomotion base: smooth blend between walkClip and sprintClip.
          final targetSprint = (sprinting && speed > 0.3 && sprintClip != null) ? 1.0 : 0.0;
          sprintWeight = lerpd(sprintWeight, targetSprint, math.min(1.0, dt * 10.0));
          final strideDist = lerpd(2.6, 3.6, sprintWeight);
          final cyclesPerSec = (speed / strideDist).clamp(0.0, 2.8);
          walkPhaseU = (walkPhaseU + dt * cyclesPerSec) % 1.0;
          final w = moveWeight;
          final sc = sprintClip ?? clip;

          double sampleLoco(String part, String prop) {
            final aWalk = clip.sample(part, prop, walkPhaseU);
            if (sprintWeight <= 0.001) return aWalk;
            final aSprint = sc.sample(part, prop, walkPhaseU);
            return lerpd(aWalk, aSprint, sprintWeight);
          }

          final offY = sampleLoco('body', 'offY') * w;
          parts['body']
            ?..rx = sampleLoco('body', 'rx') * w
            ..ry = sampleLoco('body', 'ry') * w
            ..rz = 0.0
            ..offY = offY;
          head
            ?..rx = sampleLoco('head', 'rx') * w
            ..offY = 0.0;

          parts['leg0']
            ?..rx = sampleLoco('leg0', 'rx') * w
            ..offY = offY;
          parts['shin0']?.rx = sampleLoco('shin0', 'rx') * w;
          parts['foot0']?.rx = sampleLoco('foot0', 'rx') * w;

          parts['leg1']
            ?..rx = sampleLoco('leg1', 'rx') * w
            ..offY = offY;
          parts['shin1']?.rx = sampleLoco('shin1', 'rx') * w;
          parts['foot1']?.rx = sampleLoco('foot1', 'rx') * w;

          final armScale = 1.0 - glideWeight;
          parts['arm0']
            ?..rx = armRest + sampleLoco('arm0', 'rx') * w * armScale
            ..ry = 0.0
            ..rz = -glideSpread * glideWeight;
          parts['forearm0']?.rx = sampleLoco('forearm0', 'rx') * w * armScale;

          parts['arm1']
            ?..rx = armRest + sampleLoco('arm1', 'rx') * w * armScale
            ..ry = 0.0
            ..rz = glideSpread * glideWeight;
          parts['forearm1']?.rx = sampleLoco('forearm1', 'rx') * w * armScale;

          // 3. Airborne jump clip overlay (takeoff -> mid-air tuck -> landing).
          final jc = jumpClip;
          if (jc != null && !seated && !flying && !gliding) {
            if (!onFloor && _jumpTime < 0.0) _jumpTime = 0.0;
            if (_jumpTime >= 0.0) {
              if (!onFloor) {
                _jumpTime = math.min(_jumpTime + dt, jc.duration * 0.58);
              } else {
                if (_jumpTime < jc.duration * 0.68) _jumpTime = jc.duration * 0.68;
                _jumpTime += dt;
              }
              if (_jumpTime >= jc.duration) {
                _jumpTime = -1.0;
              } else {
                final u = (_jumpTime / jc.duration).clamp(0.0, 1.0);
                final jw = u > 0.85 ? (1.0 - u) / 0.15 : 1.0;
                _blendOverlayClip(jc, u, jw);
              }
            }
          } else {
            _jumpTime = -1.0;
          }

          // 4. Snappy GW2 sword slash overlay (upper body + torso twist + subtle lunge).
          final sl = slashClip;
          if (_slashTime >= 0.0 && sl != null && !gliding) {
            _slashTime += dt;
            if (_slashTime >= sl.duration) {
              _slashTime = -1.0;
            } else {
              final u = (_slashTime / sl.duration).clamp(0.0, 1.0);
              final sw = u < 0.12 ? u / 0.12 : (u > 0.82 ? (1.0 - u) / 0.18 : 1.0);
              _blendUpperBodyClip(sl, u, sw, blendLegs: w < 0.25 && onFloor);
            }
          } else if (chop > 0.0) {
            parts['arm1']?.rx = (parts['arm1']?.rx ?? 0.0) + chop;
            parts['forearm1']?.rx = (parts['forearm1']?.rx ?? 0.0) + chop * 0.35;
          }

          if (seated) {
            parts['body']
              ?..rx = 0.0
              ..ry = 0.0
              ..offY = 0.0;
            parts['leg0']
              ?..rx = seatedLegs
              ..offY = 0.0;
            parts['leg1']
              ?..rx = seatedLegs
              ..offY = 0.0;
            parts['shin0']?.rx = -1.40;
            parts['shin1']?.rx = -1.40;
            parts['foot0']?.rx = 0.0;
            parts['foot1']?.rx = 0.0;
          }
        } else {
          // Arms at the sides swing with the stride; arms held out only stir;
          // arms spread for a glide hold still.
          final reach = (armRest == 0.0 ? 0.8 : 0.3) * (1.0 - glideWeight);
          parts['arm0']
            ?..rx = armRest - a * reach + chop
            ..rz = -glideSpread * glideWeight;
          parts['arm1']
            ?..rx = armRest + a * reach
            ..rz = glideSpread * glideWeight;
          final bob = math.sin(phase).abs() * 0.02 * moveWeight;
          parts['body']
            ?..ry = -a * 0.12
            ..offY = bob;
          head?.offY = bob;
          if (seated) {
            parts['leg0']?.rx = seatedLegs;
            parts['leg1']?.rx = seatedLegs;
          }
        }
      case RigKind.blob:
        if (onFloor && !_wasOnFloor) _landSquash = motion.landSquash;
        _landSquash = math.max(_landSquash - dt / motion.landSeconds, 0.0);
        final rise = onFloor ? 0.0 : (verticalSpeed * 0.02).clamp(-0.12, 0.18);
        squash = 1.0 + math.sin(age * 6.0) * 0.05 + rise - _landSquash;
      case RigKind.bird:
        // The head thrown forward, the body catching up.
        head
          ?..offZ = -math.sin(phase * 2.0) * 0.035 * moveWeight
          ..rx = math.cos(phase * 2.0) * 0.12 * moveWeight + swing * motion.swingPeck;
        parts['body']?.rx = -0.15 * wingWeight + math.sin(phase * 2.0) * 0.05 * moveWeight;
      case RigKind.spider:
        break;
    }
    _wasOnFloor = onFloor;
    _hold(dt, held);
  }

  void _applyFullClip(RigClip clip, double u, double w, {double? headLookYaw}) {
    final offY = clip.sample('body', 'offY', u) * w;
    for (final name in const [
      'body',
      'head',
      'leg0',
      'shin0',
      'foot0',
      'leg1',
      'shin1',
      'foot1',
      'arm0',
      'forearm0',
      'arm1',
      'forearm1',
    ]) {
      final p = parts[name];
      if (p == null) continue;
      p
        ..rx = clip.sample(name, 'rx', u) * w
        ..ry = (name == 'head' && headLookYaw != null) ? headLookYaw : clip.sample(name, 'ry', u) * w
        ..rz = clip.sample(name, 'rz', u) * w;
      if (name == 'body' || name == 'leg0' || name == 'leg1') {
        p.offY = offY;
      }
    }
  }

  void _blendOverlayClip(RigClip clip, double u, double w) {
    final offY = clip.sample('body', 'offY', u);
    for (final name in const [
      'body',
      'head',
      'leg0',
      'shin0',
      'foot0',
      'leg1',
      'shin1',
      'foot1',
      'arm0',
      'forearm0',
      'arm1',
      'forearm1',
    ]) {
      final p = parts[name];
      if (p == null) continue;
      p
        ..rx = lerpd(p.rx, clip.sample(name, 'rx', u), w)
        ..rz = lerpd(p.rz, clip.sample(name, 'rz', u), w);
      if (name == 'body' || name == 'leg0' || name == 'leg1') {
        p.offY = lerpd(p.offY, offY, w);
      }
    }
  }

  void _blendUpperBodyClip(RigClip clip, double u, double w, {required bool blendLegs}) {
    final targetParts = blendLegs
        ? const ['body', 'head', 'arm0', 'forearm0', 'arm1', 'forearm1', 'leg0', 'shin0', 'foot0', 'leg1', 'shin1', 'foot1']
        : const ['body', 'head', 'arm0', 'forearm0', 'arm1', 'forearm1'];
    final offY = clip.sample('body', 'offY', u);
    for (final name in targetParts) {
      final p = parts[name];
      if (p == null) continue;
      p
        ..rx = lerpd(p.rx, clip.sample(name, 'rx', u), w)
        ..ry = name == 'head' ? p.ry + clip.sample(name, 'ry', u) * w : lerpd(p.ry, clip.sample(name, 'ry', u), w)
        ..rz = lerpd(p.rz, clip.sample(name, 'rz', u), w);
      if (blendLegs && (name == 'body' || name == 'leg0' || name == 'leg1')) {
        p.offY = lerpd(p.offY, offY, w);
      }
    }
  }

  // Blends [held] (or the pose fading out) over what the frame posed.
  void _hold(double dt, RigPose? held) {
    final pose = held ?? _blended;
    if (pose == null) return;
    heldWeight = lerpd(heldWeight, held == null ? 0.0 : 1.0, math.min(1.0, dt * pose.rate));
    if (held == null && heldWeight < 1e-3) {
      heldWeight = 0.0;
      _blended = null;
      return;
    }
    _blended = pose;
    if (_unposed.length < pose.parts.length * 3) _unposed = Float64List(pose.parts.length * 3);
    for (final MapEntry(key: name, value: to) in pose.parts.entries) {
      final p = parts[name];
      if (p == null) throw ArgumentError.value(name, 'held', 'a pose of a part this ${kind.name} rig lacks');
      final i = _posed.length * 3;
      _unposed
        ..[i] = p.rx
        ..[i + 1] = p.ry
        ..[i + 2] = p.rz;
      _posed.add(p);
      p
        ..rx = lerpd(p.rx, to.rx, heldWeight)
        ..ry = lerpd(p.ry, to.ry, heldWeight)
        ..rz = lerpd(p.rz, to.rz, heldWeight);
    }
  }
}
