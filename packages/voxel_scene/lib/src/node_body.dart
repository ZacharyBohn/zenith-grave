import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';
import 'package:voxel_engine/core.dart';

/// voxel_core's [VoxelBody] with a scene node that carries its visuals. A
/// fixed step moves the body and sets the node's pose ([syncNode]); a frame
/// draws the node between the poses of the last two steps ([drawNode]), so the
/// body moves as evenly as the display runs, whatever the step's rate.
///
/// Whoever runs the steps calls [beginStep] before each and [drawNode] once a
/// frame. A body that is only ever synced stands at its last pose.
class NodeBody extends VoxelBody {
  /// The node the body's model hangs under; add it to the scene.
  final Node node = Node();

  /// Gone from the world; whoever owns the body drops it at the end of the
  /// frame.
  bool removed = false;

  final Vector3 _from = Vector3.zero(), _to = Vector3.zero(), _drawn = Vector3.zero();
  double _yawFrom = 0.0, _yawTo = 0.0, _pitchFrom = 0.0, _pitchTo = 0.0;
  final Quaternion _frameFrom = Quaternion.identity(), _frameTo = Quaternion.identity();
  bool _hasFrame = false;
  bool _synced = false;
  bool _drawnStill = false;

  /// Where the node stands this frame: the last pose it was drawn or synced at.
  Vector3 get drawnPosition => _drawn;

  /// Sets the node's pose at the end of this step and puts the node there: at
  /// [position], or [at], turned by [yaw] about the vertical and then by
  /// [pitch] (radians; a turn left out keeps its value), optionally inside a
  /// gravity/planet-face reference [frame] (defaults to world Y-up). A body's
  /// first sync, and one with [snap] (a respawn, a placement), is also the pose
  /// the frames draw from, so the node jumps there instead of gliding from
  /// where it was.
  void syncNode({Vector3? at, double? yaw, double? pitch, Quaternion? frame, bool snap = false}) {
    _to.setFrom(at ?? position);
    if (yaw != null) _yawTo = yaw;
    if (pitch != null) _pitchTo = pitch;
    if (frame != null) {
      _frameTo.setFrom(frame);
      _hasFrame = true;
    }
    if (snap || !_synced) {
      _from.setFrom(_to);
      _yawFrom = _yawTo;
      _pitchFrom = _pitchTo;
      _frameFrom.setFrom(_frameTo);
    }
    _synced = true;
    _write(_to, _yawTo, _pitchTo, _frameTo);
    _drawnStill = _still;
  }

  /// Translates [position], both interpolation endpoints ([_from], [_to]), and
  /// the live drawn pose ([_drawn]) by [delta] in lockstep so a seamless portal
  /// crossing keeps sub-frame walking interpolation smooth with zero stutter.
  void shiftPose(Vector3 delta) {
    position.add(delta);
    _from.add(delta);
    _to.add(delta);
    _drawn.add(delta);
    node.position = _drawn;
  }

  /// Starts a step: the pose the last one set becomes the one the frames
  /// draw from, until this step sets the next.
  void beginStep() {
    _from.setFrom(_to);
    _yawFrom = _yawTo;
    _pitchFrom = _pitchTo;
    _frameFrom.setFrom(_frameTo);
  }

  /// Draws the node [alpha] (0..1) of the way from the pose before the last
  /// step's to the last step's: once a frame, with the loop's `alpha`. A body
  /// whose two poses are the same is drawn once and then left alone.
  void drawNode(double alpha) {
    if (_drawnStill) return;
    final still = _still;
    final t = still ? 1.0 : alpha;
    _drawn
      ..setFrom(_to)
      ..sub(_from)
      ..scale(t)
      ..add(_from);
    if (_hasFrame && !_sameQuat(_frameFrom, _frameTo)) {
      _nlerpInto(_frameBlend, _frameFrom, _frameTo, t);
      _write(_drawn, lerpAngle(_yawFrom, _yawTo, t), lerpd(_pitchFrom, _pitchTo, t), _frameBlend);
    } else {
      _write(_drawn, lerpAngle(_yawFrom, _yawTo, t), lerpd(_pitchFrom, _pitchTo, t), _frameTo);
    }
    _drawnStill = still;
  }

  bool get _still =>
      _from == _to &&
      _yawFrom == _yawTo &&
      _pitchFrom == _pitchTo &&
      (!_hasFrame || _sameQuat(_frameFrom, _frameTo));

  static bool _sameQuat(Quaternion a, Quaternion b) =>
      (a.x - b.x).abs() < 1e-6 && (a.y - b.y).abs() < 1e-6 && (a.z - b.z).abs() < 1e-6 && (a.w - b.w).abs() < 1e-6;

  static void _nlerpInto(Quaternion out, Quaternion a, Quaternion b, double t) {
    final dot = a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w;
    final sign = dot < 0.0 ? -1.0 : 1.0;
    final w0 = 1.0 - t;
    final w1 = t * sign;
    out
      ..setValues(a.x * w0 + b.x * w1, a.y * w0 + b.y * w1, a.z * w0 + b.z * w1, a.w * w0 + b.w * w1)
      ..normalize();
  }

  // Once a frame for every body drawn between two poses: it allocates
  // nothing, the turn composed into a quaternion shared by every body.
  void _write(Vector3 at, double yaw, double pitch, Quaternion frame) {
    if (!identical(at, _drawn)) _drawn.setFrom(at);
    eulerYXZInto(_localTurn, pitch, yaw, 0.0);
    if (_hasFrame) {
      // Zero-allocation Hamilton product: _turn = frame * _localTurn.
      final ax = frame.x, ay = frame.y, az = frame.z, aw = frame.w;
      final bx = _localTurn.x, by = _localTurn.y, bz = _localTurn.z, bw = _localTurn.w;
      _turn.setValues(
        aw * bx + ax * bw + ay * bz - az * by,
        aw * by - ax * bz + ay * bw + az * bx,
        aw * bz + ax * by - ay * bx + az * bw,
        aw * bw - ax * bx - ay * by - az * bz,
      );
    } else {
      _turn.setFrom(_localTurn);
    }
    _at.setFrom(at);
    node.mutateLocalTransform(_compose);
  }

  // The pose [_write] composes, shared by every body: the node copies it into
  // its matrix before [_write] returns.
  static final Quaternion _localTurn = Quaternion.identity();
  static final Quaternion _frameBlend = Quaternion.identity();
  static final Quaternion _turn = Quaternion.identity();
  static final Vector3 _at = Vector3.zero();
  static void _compose(Matrix4 m) => m.setFromTranslationRotation(_at, _turn);
}
