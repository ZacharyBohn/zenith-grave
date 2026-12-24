import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';
import 'package:voxel_engine/core.dart';
import 'package:voxel_scene/voxel_scene.dart';

import '../core/voxel_game.dart';
import '../entities/game_entity.dart';
import '../entities/target.dart';
import '../input/voxel_action.dart';
import '../vehicles/rideable.dart';
import '../vehicles/spaceship.dart' show Spaceship, SpaceshipControlOverride;
import 'ship_atmosphere.dart';

/// A player-built, walkable, pressurized, multi-block custom spacecraft.
///
/// Launched from docked world blocks (built on `scaffold` blocks and claimed by
/// a `ship_core`), [CustomShip] carries its own local voxel grid ([blocks]),
/// renders every block (including translucent glass windows, toggleable space
/// doors, glowing cores, and active thruster plumes), flies under Newtonian
/// gravity with horizon/stellar-plane alignment, supports walking around inside
/// the moving cabin at any time, allows mid-flight block breaking/placing and
/// door toggling, and tracks instant airtight cabin pressurization via
/// [ShipAtmosphere].
class CustomShip extends GameEntity implements Rideable {
  CustomShip({
    required this.uuid,
    required this.name,
    required Vector3 origin,
    required Map<IVec3, int> blocks,
    Quaternion? orientation,
  })  : _blocks = Map<IVec3, int>.from(blocks),
        orientation = (orientation ?? Quaternion.identity()).normalized() {
    position.setFrom(origin);
  }

  static const double frameTweenSeconds = 0.35;
  static const double _maxSpeed = 200.0;
  static const double _mouseLookScale = 0.0028;
  static const double _maxMouseStepRad = 0.22;

  /// Unique ship identifier matching the docked build's ship UUID.
  final String uuid;

  /// Player-chosen ship name.
  @override
  String name;

  final Map<IVec3, int> _blocks;

  /// Unmodifiable view of the ship's local voxel grid (`ship_core` at `0,0,0`).
  Map<IVec3, int> get blocks => Map<IVec3, int>.unmodifiable(_blocks);

  /// Sealed interior cells currently holding breathable `101 kPa` atmosphere.
  Set<IVec3> pressurizedCells = const {};

  /// World orientation of the ship (`+Y` local up, `-Z` local forward).
  Quaternion orientation;

  /// Active reference frame up normal (planet face, Moon face, or stellar plane).
  Vector3 _frameUp = Vector3(0.0, 1.0, 0.0);
  double _yaw = 0.0;
  double _pitch = 0.0;
  Quaternion _alignRotFrom = Quaternion.identity();
  Quaternion _alignRot = Quaternion.identity();
  double _alignTween = 1.0;
  bool _inWellFrame = true;

  /// Sub-frame interpolated pose for smooth 120 FPS rendering.
  final Vector3 _posFrom = Vector3.zero();
  final Vector3 _posTo = Vector3.zero();
  final Quaternion _rotFrom = Quaternion.identity();
  final Quaternion _rotTo = Quaternion.identity();
  final Quaternion _drawnRot = Quaternion.identity();
  final Vector3 _drawnPos = Vector3.zero();

  /// Exact displacement & rotation applied during the most recent physics step,
  /// used to carry players standing/walking inside the cabin seamlessly.
  final Vector3 lastStepDelta = Vector3.zero();
  final Quaternion lastStepRotDelta = Quaternion.identity();

  /// Local AABB extents of [_blocks] (inclusive cell bounds).
  IVec3 minCell = IVec3.zero;
  IVec3 maxCell = IVec3.zero;

  /// Cached subsystem counts recomputed on every block edit.
  int engineCoreCount = 0;
  int ventralThrusterCount = 0;
  int rearThrusterCount = 0;
  IVec3? driverSeatCell;
  final List<IVec3> _ventralCells = [];
  final List<IVec3> _rearCells = [];

  /// Gravity & flight telemetry for HUD.
  bool inGravityWell = true;
  double gravityFactor = 1.0;
  String gravityBody = 'Planet';

  /// Active thruster states (for plumes & HUD pills).
  bool firingUpward = false;
  bool firingDownward = false;
  bool firingForward = false;
  bool firingRetro = false;
  bool firingStrafeLeft = false;
  bool firingStrafeRight = false;

  /// Optional programmatic control override for automated testing.
  SpaceshipControlOverride? controlOverride;

  /// True while the player is seated in this ship's `driver_seat`.
  bool _piloted = false;
  Target? _rider;
  VoxelGame? _game;
  Node? _meshGroup;
  final List<Node> _ventralPlumes = [];
  final List<Node> _rearPlumes = [];
  Node? _headlightNode;
  Node? _landingLightNode;
  Node? _ventralLightNode;
  Node? _rearLightNode;
  Node? _coreLightNode;

  /// Total ship mass (kg): scales with block count so larger ships feel heavier.
  double get mass => math.max(2500.0, _blocks.length * 160.0);

  /// True when at least one `engine_core` supplies infinite reactor power.
  bool get hasPower => engineCoreCount > 0;

  /// True when powered AND equipped with at least one `thruster_ventral`.
  bool get canLift => hasPower && ventralThrusterCount > 0;

  /// True when powered AND equipped with at least one `thruster_rear`.
  bool get canThrustForward => hasPower && rearThrusterCount > 0;

  /// True when the ship has a sealed pressurized cabin interior.
  bool get isPressurized => pressurizedCells.isNotEmpty;

  /// Upward lift force (Newtons) scaling with ventral thruster count & engine cores.
  double get upwardThrustForce =>
      canLift ? (ventralThrusterCount * 220000.0 * (1.0 + (engineCoreCount - 1) * 0.25)) : 0.0;

  /// Forward propulsion force (Newtons) scaling with rear thruster count & engine cores.
  double get forwardThrustForce =>
      canThrustForward ? (rearThrusterCount * 260000.0 * (1.0 + (engineCoreCount - 1) * 0.25)) : 0.0;

  /// Current speed magnitude in m/s.
  double get speed => velocity.length;

  /// Ship world-space axes.
  Vector3 get rightDir => _rotateVec(orientation, Vector3(1.0, 0.0, 0.0));
  Vector3 get upDir => _rotateVec(orientation, Vector3(0.0, 1.0, 0.0));
  Vector3 get forwardDir => _rotateVec(orientation, Vector3(0.0, 0.0, -1.0));
  Vector3 get drawnRight => _rotateVec(_drawnRot, Vector3(1.0, 0.0, 0.0));
  Vector3 get drawnUp => _rotateVec(_drawnRot, Vector3(0.0, 1.0, 0.0));
  Vector3 get drawnForward => _rotateVec(_drawnRot, Vector3(0.0, 0.0, -1.0));
  Vector3 get drawnPosition => _drawnPos.clone();

  /// Geometric center of the ship's block AABB in world space (for camera framing).
  Vector3 get drawnCenter {
    final cx = (minCell.x + maxCell.x + 1.0) * 0.5;
    final cy = (minCell.y + maxCell.y + 1.0) * 0.5;
    final cz = (minCell.z + maxCell.z + 1.0) * 0.5;
    return _drawnPos + _rotateVec(_drawnRot, Vector3(cx, cy, cz));
  }

  /// Half-diagonal radius of the ship's local block AABB.
  double get boundingRadius {
    final dx = (maxCell.x - minCell.x + 1.0) * 0.5;
    final dy = (maxCell.y - minCell.y + 1.0) * 0.5;
    final dz = (maxCell.z - minCell.z + 1.0) * 0.5;
    return math.sqrt(dx * dx + dy * dy + dz * dz);
  }

  /// Converts a world-space point into ship-local coordinates.
  Vector3 worldToLocal(Vector3 worldPos) =>
      _rotateVec(orientation.conjugated(), worldPos - position);

  /// Converts a ship-local point into world-space coordinates.
  Vector3 localToWorld(Vector3 localPos) => position + _rotateVec(orientation, localPos);

  /// Converts a world-space direction vector into ship-local coordinates.
  Vector3 worldDirToLocal(Vector3 worldDir) => _rotateVec(orientation.conjugated(), worldDir);

  /// Converts a ship-local direction vector into world-space coordinates.
  Vector3 localDirToWorld(Vector3 localDir) => _rotateVec(orientation, localDir);

  /// Whether [worldPos] lies within [margin] blocks of this ship's local AABB.
  bool containsWorldPoint(Vector3 worldPos, {double margin = 2.5}) {
    if (_blocks.isEmpty) return false;
    final lp = worldToLocal(worldPos);
    return lp.x >= minCell.x - margin &&
        lp.x <= maxCell.x + 1.0 + margin &&
        lp.y >= minCell.y - margin &&
        lp.y <= maxCell.y + 1.0 + margin &&
        lp.z >= minCell.z - margin &&
        lp.z <= maxCell.z + 1.0 + margin;
  }

  /// Whether [worldPos] lies inside a sealed, pressurized cabin cell of this ship.
  bool isWorldPointPressurized(Vector3 worldPos) {
    if (pressurizedCells.isEmpty) return false;
    final lp = worldToLocal(worldPos);
    final cell = IVec3(lp.x.floor(), lp.y.floor(), lp.z.floor());
    if (pressurizedCells.contains(cell)) return true;
    // Also check chest level slightly below eye height so seated pilots in
    // compact 2-block-tall cockpits don't graze the roof slab.
    final chest = IVec3(lp.x.floor(), (lp.y - 0.55).floor(), lp.z.floor());
    return pressurizedCells.contains(chest);
  }

  @override
  Vector3 seat() {
    final s = driverSeatCell ?? IVec3.zero;
    // Sit neatly atop the driver seat slab (y + 0.32) in ship-local space so
    // the pilot's head stays well below a 2-block-high cabin ceiling.
    return localToWorld(Vector3(s.x + 0.5, s.y + 0.32, s.z + 0.5));
  }

  /// Safe standing position inside the cabin when standing up from the driver seat.
  Vector3 dismountSpot() {
    final s = driverSeatCell ?? IVec3.zero;
    final blocks = _game?.world.blocks;
    // Prefer an open pressurized cell adjacent to the driver seat; fall back to
    // standing directly over the driver seat slab.
    const offsets = [
      IVec3(0, 0, 1),
      IVec3(0, 0, -1),
      IVec3(1, 0, 0),
      IVec3(-1, 0, 0),
      IVec3(0, 1, 0),
    ];
    for (final o in offsets) {
      final c = IVec3(s.x + o.x, s.y + o.y, s.z + o.z);
      final above = IVec3(c.x, c.y + 1, c.z);
      final id0 = _blocks[c] ?? 0;
      final id1 = _blocks[above] ?? 0;
      final free0 = id0 == 0 || (blocks != null && !blocks[id0].solid);
      final free1 = id1 == 0 || (blocks != null && !blocks[id1].solid);
      if (free0 && free1) {
        return localToWorld(Vector3(c.x + 0.5, c.y + 0.05, c.z + 0.5));
      }
    }
    return localToWorld(Vector3(s.x + 0.5, s.y + 0.6, s.z + 0.5));
  }

  @override
  Target? get rider => _rider;

  @override
  set rider(Target? value) {
    final prev = _rider;
    _rider = value;
    if (prev == null && value != null && _game != null) {
      onMounted(_game!);
    } else if (prev != null && value == null && _game != null) {
      onDismounted(_game!);
    }
  }

  @override
  double get halfWidth => math.max(1.5, ((maxCell.x - minCell.x + 1) * 0.5));

  @override
  double get facing => math.atan2(-forwardDir.x, -forwardDir.z);

  @override
  bool get gone => removed;

  @override
  bool takes(Target who) => _rider == null && !removed && driverSeatCell != null;

  RideInput? _pendingRideInput;

  @override
  void carry(double dt, RideInput input) {
    _pendingRideInput = input;
  }

  bool get mounted => _piloted;

  void onMounted(VoxelGame game) {
    _piloted = true;
    _syncEulerFromOrientation();
  }

  void onDismounted(VoxelGame game) {
    _piloted = false;
    firingUpward = false;
    firingDownward = false;
    firingForward = false;
    firingRetro = false;
    firingStrafeLeft = false;
    firingStrafeRight = false;
    _updatePlumeVisibility();
  }

  /// Applies mouse look deltas to steer the ship smoothly around [_frameUp].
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
    _pitch = (_pitch + dPitch).clamp(-1.45, 1.45);
    orientation = (_alignRot * _logicalOrientation())..normalize();
    final deltaWorld = (orientation * prev.conjugated())..normalize();
    _rotFrom.setFrom((deltaWorld * _rotFrom)..normalize());
    _rotTo.setFrom((deltaWorld * _rotTo)..normalize());
    _drawnRot.setFrom((deltaWorld * _drawnRot)..normalize());
    _writeTransform(_drawnPos, _drawnRot);
  }

  @override
  void attached(VoxelGame game) {
    super.attached(game);
    _game = game;
    _recomputeSubsystems();
    _syncReferenceFrame(game, snap: true);
    _posFrom.setFrom(position);
    _posTo.setFrom(position);
    _drawnPos.setFrom(position);
    _rotFrom.setFrom(orientation);
    _rotTo.setFrom(orientation);
    _drawnRot.setFrom(orientation);
    _writeTransform(position, orientation);
    if (!game.headless) {
      _rebuildMesh();
    }
  }

  @override
  void beginStep() {
    _posFrom.setFrom(position);
    _rotFrom.setFrom(orientation);
  }

  @override
  void drawNode(double alpha) {
    _drawnPos
      ..setFrom(_posFrom)
      ..scale(1.0 - alpha)
      ..addScaled(_posTo, alpha);
    _drawnRot.setFrom(_slerp(_rotFrom, _rotTo, alpha));
    _writeTransform(_drawnPos, _drawnRot);
  }

  /// Edits a block at ship-local [cell] (`0` to break) and immediately
  /// recalculates subsystems, airtight pressurization, and visual mesh.
  ///
  /// Returns `true` if the block changed. Also handles `tall: true` space doors
  /// so both halves break or toggle together cleanly.
  bool setShipBlock(IVec3 cell, int blockId) {
    final game = _game;
    final reg = game?.world.blocks;
    final oldId = _blocks[cell] ?? 0;
    if (oldId == blockId) return false;

    final wasPressurized = pressurizedCells.isNotEmpty;

    if (blockId == 0) {
      _blocks.remove(cell);
      // If breaking one half of a tall space door, also clear the partner half.
      if (reg != null && oldId > 0 && reg[oldId].tall) {
        final above = IVec3(cell.x, cell.y + 1, cell.z);
        final below = IVec3(cell.x, cell.y - 1, cell.z);
        if (_blocks[above] == oldId) _blocks.remove(above);
        if (_blocks[below] == oldId) _blocks.remove(below);
      }
    } else {
      _blocks[cell] = blockId;
      if (reg != null && reg[blockId].tall) {
        final above = IVec3(cell.x, cell.y + 1, cell.z);
        if ((_blocks[above] ?? 0) == 0) _blocks[above] = blockId;
      }
    }

    _recomputeSubsystems();
    if (game != null && !game.headless) {
      _rebuildMesh();
    }

    if (wasPressurized && pressurizedCells.isEmpty && game != null) {
      game.notify('HULL BREACH! Cabin depressurized!');
    } else if (!wasPressurized && pressurizedCells.isNotEmpty && game != null) {
      game.notify('Cabin sealed — pressure restored (101 kPa)');
    }
    return true;
  }

  /// Toggles a `space_door` at ship-local [cell] (both upper & lower halves)
  /// between sealed closed and open, immediately updating cabin pressurization.
  bool toggleDoorAt(IVec3 cell) {
    final game = _game;
    final reg = game?.world.blocks;
    if (reg == null) return false;
    final id = _blocks[cell] ?? 0;
    if (id <= 0) return false;
    final bt = reg[id];
    final nextName = bt.usedInto;
    if (nextName == null) return false;
    final nextId = reg.indexOf(nextName);
    if (nextId < 0) return false;

    final wasPressurized = pressurizedCells.isNotEmpty;
    _blocks[cell] = nextId;
    if (bt.tall) {
      final above = IVec3(cell.x, cell.y + 1, cell.z);
      final below = IVec3(cell.x, cell.y - 1, cell.z);
      if (_blocks[above] == id) _blocks[above] = nextId;
      if (_blocks[below] == id) _blocks[below] = nextId;
    }
    _recomputeSubsystems();
    if (!game!.headless) _rebuildMesh();

    if (wasPressurized && pressurizedCells.isEmpty) {
      game.notify('Airlock opened — cabin depressurized!');
    } else if (!wasPressurized && pressurizedCells.isNotEmpty) {
      game.notify('Airlock sealed — cabin pressurized (101 kPa)');
    }
    return true;
  }

  /// Recomputes AABB bounds, engine/thruster/seat counts, and airtight cabin
  /// pressurization flood-fill.
  void _recomputeSubsystems() {
    engineCoreCount = 0;
    ventralThrusterCount = 0;
    rearThrusterCount = 0;
    driverSeatCell = null;
    _ventralCells.clear();
    _rearCells.clear();

    if (_blocks.isEmpty) {
      minCell = IVec3.zero;
      maxCell = IVec3.zero;
      pressurizedCells = const {};
      return;
    }

    var minX = 1 << 30, minY = 1 << 30, minZ = 1 << 30;
    var maxX = -(1 << 30), maxY = -(1 << 30), maxZ = -(1 << 30);
    final reg = _game?.world.blocks;

    for (final entry in _blocks.entries) {
      final c = entry.key;
      final id = entry.value;
      if (c.x < minX) minX = c.x;
      if (c.y < minY) minY = c.y;
      if (c.z < minZ) minZ = c.z;
      if (c.x > maxX) maxX = c.x;
      if (c.y > maxY) maxY = c.y;
      if (c.z > maxZ) maxZ = c.z;
      if (reg == null || id <= 0 || id >= reg.count) continue;
      final tags = reg[id].tags;
      if (tags.contains('engineCore')) engineCoreCount++;
      if (tags.contains('thrusterVentral')) {
        ventralThrusterCount++;
        _ventralCells.add(c);
      }
      if (tags.contains('thrusterRear')) {
        rearThrusterCount++;
        _rearCells.add(c);
      }
      if (tags.contains('driverSeat')) {
        driverSeatCell ??= c;
      }
    }
    minCell = IVec3(minX, minY, minZ);
    maxCell = IVec3(maxX, maxY, maxZ);

    if (reg != null) {
      pressurizedCells = ShipAtmosphere.computePressurizedCells(_blocks, reg);
    }
  }

  /// Exact DDA raycast against this ship's local blocks from world-space
  /// [rayOrigin] along unit [rayDir] up to [maxDist] blocks.
  ({IVec3 cell, IVec3 adjacent, int blockId, double dist})? raycastBlocks(
    Vector3 rayOrigin,
    Vector3 rayDir,
    double maxDist,
  ) {
    if (_blocks.isEmpty) return null;
    final o = worldToLocal(rayOrigin);
    final d = worldDirToLocal(rayDir);
    if (d.length2 < 1e-8) return null;
    d.normalize();

    var x = o.x.floor(), y = o.y.floor(), z = o.z.floor();
    final stepX = d.x >= 0 ? 1 : -1;
    final stepY = d.y >= 0 ? 1 : -1;
    final stepZ = d.z >= 0 ? 1 : -1;
    final tDeltaX = d.x.abs() < 1e-8 ? double.infinity : (1.0 / d.x.abs());
    final tDeltaY = d.y.abs() < 1e-8 ? double.infinity : (1.0 / d.y.abs());
    final tDeltaZ = d.z.abs() < 1e-8 ? double.infinity : (1.0 / d.z.abs());
    var tMaxX = d.x.abs() < 1e-8
        ? double.infinity
        : ((stepX > 0 ? (x + 1.0 - o.x) : (o.x - x)) * tDeltaX);
    var tMaxY = d.y.abs() < 1e-8
        ? double.infinity
        : ((stepY > 0 ? (y + 1.0 - o.y) : (o.y - y)) * tDeltaY);
    var tMaxZ = d.z.abs() < 1e-8
        ? double.infinity
        : ((stepZ > 0 ? (z + 1.0 - o.z) : (o.z - z)) * tDeltaZ);

    var prev = IVec3(x, y, z);
    var t = 0.0;
    for (var i = 0; i < 64 && t <= maxDist; i++) {
      final cur = IVec3(x, y, z);
      final id = _blocks[cur];
      if (id != null && id > 0) {
        return (cell: cur, adjacent: prev, blockId: id, dist: t);
      }
      prev = cur;
      if (tMaxX < tMaxY) {
        if (tMaxX < tMaxZ) {
          t = tMaxX;
          tMaxX += tDeltaX;
          x += stepX;
        } else {
          t = tMaxZ;
          tMaxZ += tDeltaZ;
          z += stepZ;
        }
      } else {
        if (tMaxY < tMaxZ) {
          t = tMaxY;
          tMaxY += tDeltaY;
          y += stepY;
        } else {
          t = tMaxZ;
          tMaxZ += tDeltaZ;
          z += stepZ;
        }
      }
    }
    return null;
  }

  /// Resolves a player's AABB collision inside/against this ship's solid blocks
  /// in ship-local coordinates so walking inside a flying ship feels solid.
  ({bool onFloor, Vector3 pos, Vector3 vel}) resolvePlayerCollision(
    Vector3 worldPos,
    Vector3 worldVel,
    double halfWidth,
    double height,
  ) {
    final reg = _game?.world.blocks;
    if (reg == null || _blocks.isEmpty) {
      return (onFloor: false, pos: worldPos, vel: worldVel);
    }

    final lp = worldToLocal(worldPos);
    final lv = worldDirToLocal(worldVel);
    var grounded = false;

    bool isSolidCell(int x, int y, int z) {
      final id = _blocks[IVec3(x, y, z)];
      if (id == null || id <= 0 || id >= reg.count) return false;
      return reg[id].solid;
    }

    double cellTop(int x, int y, int z) {
      final id = _blocks[IVec3(x, y, z)];
      if (id == null || id <= 0 || id >= reg.count) return y.toDouble();
      return reg[id].shape == BlockShape.slab ? y + 0.5 : y + 1.0;
    }

    // 1. Vertical resolution (floor & ceiling inside ship cabin).
    final x0 = (lp.x - halfWidth + 0.02).floor();
    final x1 = (lp.x + halfWidth - 0.02).floor();
    final z0 = (lp.z - halfWidth + 0.02).floor();
    final z1 = (lp.z + halfWidth - 0.02).floor();

    // Check floor cells overlapping player's feet.
    final footY = lp.y.floor();
    var bestFloor = double.negativeInfinity;
    for (var bx = x0; bx <= x1; bx++) {
      for (var bz = z0; bz <= z1; bz++) {
        for (var by = footY - 1; by <= footY; by++) {
          if (!isSolidCell(bx, by, bz)) continue;
          final top = cellTop(bx, by, bz);
          if (lp.y >= top - 0.85 && lp.y <= top + 0.12 && lv.y <= 0.2) {
            if (top > bestFloor) bestFloor = top;
          }
        }
      }
    }
    if (bestFloor.isFinite) {
      lp.y = bestFloor;
      if (lv.y < 0.0) lv.y = 0.0;
      grounded = true;
    }

    // Check ceiling cells overlapping player's head.
    final headY = (lp.y + height).floor();
    for (var bx = x0; bx <= x1; bx++) {
      for (var bz = z0; bz <= z1; bz++) {
        if (isSolidCell(bx, headY, bz)) {
          final ceilBottom = headY.toDouble();
          if (lp.y + height > ceilBottom && lp.y < ceilBottom) {
            lp.y = ceilBottom - height;
            if (lv.y > 0.0) lv.y = 0.0;
          }
        }
      }
    }

    // 2. Horizontal wall resolution (X and Z walls / closed space doors).
    final bodyY0 = (lp.y + 0.15).floor();
    final bodyY1 = (lp.y + height - 0.1).floor();
    for (var by = bodyY0; by <= bodyY1; by++) {
      // X push-out
      final cz0 = (lp.z - halfWidth + 0.08).floor();
      final cz1 = (lp.z + halfWidth - 0.08).floor();
      for (var bz = cz0; bz <= cz1; bz++) {
        final leftCell = (lp.x - halfWidth).floor();
        if (isSolidCell(leftCell, by, bz) && lp.x - halfWidth < leftCell + 1.0) {
          final pen = (leftCell + 1.0) - (lp.x - halfWidth);
          if (pen > 0.0 && pen < 0.45) {
            lp.x += pen;
            if (lv.x < 0.0) lv.x = 0.0;
          }
        }
        final rightCell = (lp.x + halfWidth).floor();
        if (isSolidCell(rightCell, by, bz) && lp.x + halfWidth > rightCell.toDouble()) {
          final pen = (lp.x + halfWidth) - rightCell.toDouble();
          if (pen > 0.0 && pen < 0.45) {
            lp.x -= pen;
            if (lv.x > 0.0) lv.x = 0.0;
          }
        }
      }
      // Z push-out
      final cx0 = (lp.x - halfWidth + 0.08).floor();
      final cx1 = (lp.x + halfWidth - 0.08).floor();
      for (var bx = cx0; bx <= cx1; bx++) {
        final backCell = (lp.z - halfWidth).floor();
        if (isSolidCell(bx, by, backCell) && lp.z - halfWidth < backCell + 1.0) {
          final pen = (backCell + 1.0) - (lp.z - halfWidth);
          if (pen > 0.0 && pen < 0.45) {
            lp.z += pen;
            if (lv.z < 0.0) lv.z = 0.0;
          }
        }
        final frontCell = (lp.z + halfWidth).floor();
        if (isSolidCell(bx, by, frontCell) && lp.z + halfWidth > frontCell.toDouble()) {
          final pen = (lp.z + halfWidth) - frontCell.toDouble();
          if (pen > 0.0 && pen < 0.45) {
            lp.z -= pen;
            if (lv.z > 0.0) lv.z = 0.0;
          }
        }
      }
    }

    return (
      onFloor: grounded,
      pos: localToWorld(lp),
      vel: localDirToWorld(lv),
    );
  }

  @override
  void tick(VoxelGame game, double dt) {
    final prevPos = position.clone();
    final prevRot = orientation.clone();

    final ov = controlOverride;
    final active = _piloted && game.gameplay;

    // 1. Gravity & smooth horizon / stellar-plane alignment.
    final planet = game.world.generator.spec.planet;
    final moon = game.moon;
    final gravAccel = Vector3.zero();
    var atmoFactor = 0.0;
    gravityFactor = 0.0;
    gravityBody = 'Space';

    if (planet != null) {
      final pCenter = Vector3(planet.cx.toDouble(), planet.cy.toDouble(), planet.cz.toDouble());
      final dx = (position.x - pCenter.x).abs();
      final dy = (position.y - pCenter.y).abs();
      final dz = (position.z - pCenter.z).abs();
      final cheb = math.max(dx, math.max(dy, dz));
      final alt = math.max(0.0, cheb - planet.halfBlocks);
      final weatherAlt = game.weatherShell?.altitude ?? PlanetWeatherShell.defaultAltitude;
      final pg = Spaceship.planetGravityFactor(alt, weatherAltitude: weatherAlt);
      if (pg > 0.001) {
        final dir = _faceDownToward(position, pCenter);
        gravAccel.addScaled(dir, gravity * pg);
        gravityFactor = pg;
        atmoFactor = pg;
        gravityBody = 'Planet';
      }
    } else {
      gravAccel.setValues(0.0, -gravity, 0.0);
      gravityFactor = 1.0;
      atmoFactor = 1.0;
      gravityBody = 'Planet';
    }

    if (moon != null) {
      final mg = moon.gravityStrengthAt(position);
      if (mg > 0.001) {
        final dir = _faceDownToward(position, moon.center);
        gravAccel.addScaled(dir, gravity * mg);
        if (mg >= gravityFactor) {
          gravityFactor = mg;
          gravityBody = 'Moon';
        }
      }
    }
    inGravityWell = gravityFactor > 0.02;

    // Smooth 0.35s alignment to planet face / Moon face / stellar plane.
    _syncReferenceFrame(game, snap: false);
    if (_alignTween < 1.0) {
      _alignTween = math.min(1.0, _alignTween + dt / frameTweenSeconds);
      final s = _alignTween * _alignTween * (3.0 - 2.0 * _alignTween);
      _alignRot.setFrom(_slerp(_alignRotFrom, Quaternion.identity(), s));
      orientation = (_alignRot * _logicalOrientation())..normalize();
    }

    // 2. Pilot thruster controls (strictly gated by Engine Core + Ventral/Rear Thrusters!).
    var upCmd = 0.0;
    var downCmd = 0.0;
    var fwdCmd = 0.0;
    var strafeCmd = 0.0;
    final rideIn = _pendingRideInput;
    _pendingRideInput = null;
    if (ov != null) {
      upCmd = (ov.upward ?? 0.0).clamp(0.0, 1.0);
      downCmd = (ov.downward ?? 0.0).clamp(0.0, 1.0);
      fwdCmd = (ov.forward ?? 0.0).clamp(-1.0, 1.0);
      strafeCmd = (ov.strafe ?? 0.0).clamp(-1.0, 1.0);
    } else if (active) {
      if ((rideIn?.jump ?? false) || game.input.down(VoxelAction.jump)) upCmd = 1.0;
      if (game.input.down(VoxelAction.sprint)) downCmd = 1.0;
      if (rideIn != null) {
        fwdCmd = rideIn.forward.clamp(-1.0, 1.0);
        strafeCmd = rideIn.turn.clamp(-1.0, 1.0);
      } else {
        if (game.input.down(VoxelAction.moveForward)) fwdCmd += 1.0;
        if (game.input.down(VoxelAction.moveBack)) fwdCmd -= 1.0;
        if (game.input.down(VoxelAction.moveRight)) strafeCmd += 1.0;
        if (game.input.down(VoxelAction.moveLeft)) strafeCmd -= 1.0;
      }
    }

    final wantLift = upCmd > 0.01;
    final wantDown = downCmd > 0.01;
    final wantFwd = fwdCmd > 0.01;
    final wantRetro = fwdCmd < -0.01;
    final wantStrafe = strafeCmd.abs() > 0.01;

    firingUpward = wantLift && canLift;
    firingDownward = wantDown && canLift;
    firingForward = wantFwd && canThrustForward;
    firingRetro = wantRetro && canThrustForward;
    firingStrafeRight = strafeCmd > 0.01 && canThrustForward;
    firingStrafeLeft = strafeCmd < -0.01 && canThrustForward;

    // Show clear pilot feedback if missing Engine Core or Thrusters!
    if (active && (wantLift || wantFwd) && !hasPower && _missingWarnCooldown <= 0.0) {
      game.notify('Cannot thrust: ship needs an Engine Core!');
      _missingWarnCooldown = 2.5;
    } else if (active && wantLift && !canLift && _missingWarnCooldown <= 0.0) {
      game.notify('Cannot lift off: add Ventral Thruster blocks!');
      _missingWarnCooldown = 2.5;
    } else if (active && (wantFwd || wantRetro || wantStrafe) && !canThrustForward && _missingWarnCooldown <= 0.0) {
      game.notify('Cannot thrust forward: add Rear Thruster blocks!');
      _missingWarnCooldown = 2.5;
    }
    if (_missingWarnCooldown > 0.0) _missingWarnCooldown = math.max(0.0, _missingWarnCooldown - dt);

    final netForce = Vector3.zero();
    if (firingUpward) netForce.addScaled(upDir, upwardThrustForce * upCmd);
    if (firingDownward) netForce.addScaled(upDir, -upwardThrustForce * 0.55 * downCmd);
    if (firingForward) netForce.addScaled(forwardDir, forwardThrustForce * fwdCmd);
    if (firingRetro) netForce.addScaled(forwardDir, forwardThrustForce * 0.65 * fwdCmd);
    if (firingStrafeRight || firingStrafeLeft) {
      netForce.addScaled(rightDir, forwardThrustForce * 0.55 * strafeCmd);
    }

    // Integrate Newtonian acceleration: a = g + F/m.
    velocity.addScaled(gravAccel, dt);
    velocity.addScaled(netForce, dt / mass);

    // Gentle atmospheric drag inside planet atmosphere (0 in vacuum).
    if (atmoFactor > 0.0) {
      final damp = math.exp(-0.08 * atmoFactor * dt);
      velocity.scale(damp);
    }

    final spd = velocity.length;
    if (spd > _maxSpeed) velocity.scale(_maxSpeed / spd);

    position.addScaled(velocity, dt);

    // 3. Resolve hull collision against Earth terrain and the orbiting Moon.
    onFloor = false;
    if (moon != null && moon.surfaceDistance(position) < 40.0) {
      // Test the lowest ship hull corner against the Moon's surface.
      final downLocal = worldDirToLocal(_faceDownToward(position, moon.center));
      final probeLocal = Vector3(
        downLocal.x >= 0 ? maxCell.x + 1.0 : minCell.x.toDouble(),
        downLocal.y >= 0 ? maxCell.y + 1.0 : minCell.y.toDouble(),
        downLocal.z >= 0 ? maxCell.z + 1.0 : minCell.z.toDouble(),
      );
      final probeWorld = localToWorld(probeLocal);
      final probeCopy = probeWorld.clone();
      if (moon.resolveSurface(probeCopy, velocity)) {
        position.add(probeCopy - probeWorld);
        onFloor = true;
        if (!firingUpward && !firingForward && !firingRetro) {
          velocity.scale(math.exp(-5.0 * dt));
        }
      }
    }

    if (!onFloor && (planet == null || gravityBody == 'Planet')) {
      final down = planet != null
          ? _faceDownToward(position, Vector3(planet.cx.toDouble(), planet.cy.toDouble(), planet.cz.toDouble()))
          : Vector3(0.0, -1.0, 0.0);
      final downLocal = worldDirToLocal(down);
      final minYProbe = downLocal.y < -0.5 ? minCell.y.toDouble() : minCell.y.toDouble();
      // Sample 4 bottom hull corners against solid world terrain.
      final corners = [
        Vector3(minCell.x.toDouble(), minYProbe, minCell.z.toDouble()),
        Vector3(maxCell.x + 1.0, minYProbe, minCell.z.toDouble()),
        Vector3(minCell.x.toDouble(), minYProbe, maxCell.z + 1.0),
        Vector3(maxCell.x + 1.0, minYProbe, maxCell.z + 1.0),
      ];
      for (final c in corners) {
        final w = localToWorld(c);
        final cell = IVec3(w.x.floor(), w.y.floor(), w.z.floor());
        final id = game.world.getBlock(cell);
        if (id > 0 && game.world.blocks[id].solid) {
          // Push ship slightly back out along -down so hull rests cleanly on terrain.
          position.addScaled(-down, 0.12);
          final vDown = velocity.dot(down);
          if (vDown > 0.0) velocity.addScaled(down, -vDown);
          onFloor = true;
          if (!firingUpward && !firingForward && !firingRetro) {
            velocity.scale(math.exp(-6.0 * dt));
          }
          break;
        }
      }
    }

    lastStepDelta.setFrom(position - prevPos);
    lastStepRotDelta.setFrom((orientation * prevRot.conjugated())..normalize());

    // Synchronously carry any player standing inside this ship's cabin so
    // feet & camera stay 100% locked to the moving deck with zero 1-frame lag!
    final p = game.player;
    if (p.placed && !p.isDead && p.riding == null) {
      final relPrev = _rotateVec(prevRot.conjugated(), p.position - prevPos);
      final insidePrev = relPrev.x >= minCell.x - 0.6 &&
          relPrev.x <= maxCell.x + 1.6 &&
          relPrev.y >= minCell.y - 0.6 &&
          relPrev.y <= maxCell.y + 1.6 &&
          relPrev.z >= minCell.z - 0.6 &&
          relPrev.z <= maxCell.z + 1.6;
      if (insidePrev) {
        if (lastStepDelta.length2 > 1e-12) {
          p.position.add(lastStepDelta);
        }
        final res = resolvePlayerCollision(p.position, p.velocity, p.halfWidth, p.height);
        p.position.setFrom(res.pos);
        p.velocity.setFrom(res.vel);
        if (res.onFloor) {
          p.onFloor = true;
          p.motor.resetFall();
        }
      }
    }

    _posTo.setFrom(position);
    _rotTo.setFrom(orientation);
    _updatePlumeVisibility();
  }

  double _missingWarnCooldown = 0.0;

  void _syncReferenceFrame(VoxelGame game, {required bool snap}) {
    final enterWell = _inWellFrame ? gravityFactor > 0.015 : gravityFactor > 0.05;
    _inWellFrame = enterWell;
    final Vector3 targetUp;
    if (!enterWell) {
      targetUp = StarSystemSun.stellarUp.clone();
    } else if (gravityBody == 'Moon' && game.moon != null) {
      targetUp = -_faceDownToward(position, game.moon!.center);
    } else if (game.world.generator.spec.planet case final p?) {
      targetUp = -_faceDownToward(position, Vector3(p.cx.toDouble(), p.cy.toDouble(), p.cz.toDouble()));
    } else {
      targetUp = Vector3(0.0, 1.0, 0.0);
    }
    if (targetUp.dot(_frameUp) > 0.999) return;
    if (snap) {
      _frameUp = targetUp.normalized();
      _alignRotFrom = Quaternion.identity();
      _alignRot = Quaternion.identity();
      _alignTween = 1.0;
      orientation = _logicalOrientation();
      return;
    }
    final oldOrientation = orientation.clone();
    final oldFwd = forwardDir;
    _frameUp = targetUp.normalized();
    final elev = math.asin(oldFwd.dot(_frameUp).clamp(-1.0, 1.0));
    _pitch = elev.clamp(-1.45, 1.45);
    final horiz = oldFwd - _frameUp * oldFwd.dot(_frameUp);
    if (horiz.length2 > 1e-4) {
      horiz.normalize();
      final t = _frameTangent(_frameUp);
      final b = _frameUp.cross(t);
      _yaw = math.atan2(horiz.dot(b), horiz.dot(t));
    }
    final newTarget = _logicalOrientation();
    _alignRotFrom = (oldOrientation * newTarget.conjugated())..normalize();
    _alignRot = _alignRotFrom.clone();
    _alignTween = 0.0;
  }

  void _syncEulerFromOrientation() {
    final fwd = forwardDir;
    _pitch = math.asin(fwd.dot(_frameUp).clamp(-1.0, 1.0)).clamp(-1.45, 1.45);
    final horiz = fwd - _frameUp * fwd.dot(_frameUp);
    if (horiz.length2 > 1e-4) {
      horiz.normalize();
      final t = _frameTangent(_frameUp);
      final b = _frameUp.cross(t);
      _yaw = math.atan2(horiz.dot(b), horiz.dot(t));
    }
  }

  Quaternion _logicalOrientation() {
    final t = _frameTangent(_frameUp);
    final b = _frameUp.cross(t);
    final horizFwd = (t * math.cos(_yaw) + b * math.sin(_yaw))..normalize();
    final right = horizFwd.cross(_frameUp)..normalize();
    final cosP = math.cos(_pitch);
    final sinP = math.sin(_pitch);
    final fwd = (horizFwd * cosP + _frameUp * sinP)..normalize();
    final up = right.cross(fwd)..normalize();
    final m = Matrix3(
      right.x, right.y, right.z,
      up.x, up.y, up.z,
      -fwd.x, -fwd.y, -fwd.z,
    );
    return Quaternion.fromRotation(m)..normalize();
  }

  void _rebuildMesh() {
    if (_meshGroup != null) {
      node.remove(_meshGroup!);
      _meshGroup = null;
    }
    _ventralPlumes.clear();
    _rearPlumes.clear();

    final reg = _game?.world.blocks;
    if (reg == null || _blocks.isEmpty) return;

    final group = Node(name: 'CustomShipMesh');

    // Separate opaque solid blocks, glowing cores, and translucent glass into
    // clean batched meshes (3 draw calls total for the entire custom ship!).
    final opaqueBoxes = <(Aabb3, double, double, double)>[];
    final glowBoxes = <(Aabb3, double, double, double)>[];
    final glassBoxes = <(Aabb3, double, double, double)>[];

    for (final entry in _blocks.entries) {
      final c = entry.key;
      final id = entry.value;
      if (id <= 0 || id >= reg.count) continue;
      final bt = reg[id];
      final Aabb3 box;
      switch (bt.shape) {
        case BlockShape.slab:
          box = Aabb3.minMax(
            Vector3(c.x.toDouble(), c.y.toDouble(), c.z.toDouble()),
            Vector3(c.x + 1.0, c.y + 0.5, c.z + 1.0),
          );
        case BlockShape.panelZ:
          box = Aabb3.minMax(
            Vector3(c.x.toDouble(), c.y.toDouble(), c.z + 0.40),
            Vector3(c.x + 1.0, c.y + 1.0, c.z + 0.60),
          );
        case BlockShape.panelX:
          box = Aabb3.minMax(
            Vector3(c.x + 0.40, c.y.toDouble(), c.z.toDouble()),
            Vector3(c.x + 0.60, c.y + 1.0, c.z + 1.0),
          );
        case BlockShape.fence:
          box = Aabb3.minMax(
            Vector3(c.x + 0.375, c.y.toDouble(), c.z + 0.375),
            Vector3(c.x + 0.625, c.y + 1.0, c.z + 0.625),
          );
        default:
          box = Aabb3.minMax(
            Vector3(c.x.toDouble(), c.y.toDouble(), c.z.toDouble()),
            Vector3(c.x + 1.0, c.y + 1.0, c.z + 1.0),
          );
      }

      if (bt.alpha < 0.99) {
        glassBoxes.add((box, bt.r, bt.g, bt.b));
      } else if (bt.light >= 10) {
        glowBoxes.add((box, bt.r, bt.g, bt.b));
      } else {
        opaqueBoxes.add((box, bt.r, bt.g, bt.b));
      }
    }

    if (opaqueBoxes.isNotEmpty) {
      final mat = PhysicallyBasedMaterial()
        ..vertexColorWeight = 1.0
        ..roughnessFactor = 0.78
        ..metallicFactor = 0.20
        ..specular = 0.25;
      group.add(Node(name: 'ShipHullOpaque', mesh: Mesh(_coloredBoxesGeometry(opaqueBoxes, alpha: 1.0), mat)));
    }

    if (glowBoxes.isNotEmpty) {
      // HDR > 1.0 so Ship Core / Engine Core / Glowstone softly bloom in HDR.
      final mat = UnlitMaterial()
        ..vertexColorWeight = 1.0
        ..baseColorFactor = Vector4(1.65, 1.65, 1.65, 1.0);
      group.add(
        Node(name: 'ShipCoresGlow', mesh: Mesh(_coloredBoxesGeometry(glowBoxes, alpha: 1.0), mat))
          ..shadowCastingMode = ShadowCastingMode.off,
      );
    }

    if (glassBoxes.isNotEmpty) {
      final mat = UnlitMaterial()
        ..vertexColorWeight = 1.0
        ..alphaMode = AlphaMode.blend
        ..doubleSided = true;
      group.add(
        Node(name: 'ShipGlass', mesh: Mesh(_coloredBoxesGeometry(glassBoxes, alpha: 0.36), mat))
          ..shadowCastingMode = ShadowCastingMode.off,
      );
    }

    // Glowing HDR plasma thruster plumes under every ventral thruster & behind every rear thruster.
    if (_ventralCells.isNotEmpty) {
      final vMat = UnlitMaterial()..baseColorFactor = Vector4(2.1, 1.15, 0.25, 1.0);
      final vBoxes = <Aabb3>[
        for (final c in _ventralCells)
          Aabb3.minMax(
            Vector3(c.x + 0.28, c.y - 1.15, c.z + 0.28),
            Vector3(c.x + 0.72, c.y - 0.02, c.z + 0.72),
          ),
      ];
      final vNode = Node(name: 'ShipVentralPlumes', mesh: Mesh(BoxMesh.geometry(vBoxes), vMat))
        ..shadowCastingMode = ShadowCastingMode.off
        ..visible = firingUpward;
      _ventralPlumes.add(vNode);
      group.add(vNode);
    }

    if (_rearCells.isNotEmpty) {
      final rMat = UnlitMaterial()..baseColorFactor = Vector4(0.55, 1.75, 2.4, 1.0);
      final rBoxes = <Aabb3>[
        for (final c in _rearCells)
          Aabb3.minMax(
            Vector3(c.x + 0.25, c.y + 0.25, c.z + 1.02),
            Vector3(c.x + 0.75, c.y + 0.75, c.z + 2.35),
          ),
      ];
      final rNode = Node(name: 'ShipRearPlumes', mesh: Mesh(BoxMesh.geometry(rBoxes), rMat))
        ..shadowCastingMode = ShadowCastingMode.off
        ..visible = firingForward;
      _rearPlumes.add(rNode);
      group.add(rNode);
    }

    // Dynamic ship lighting: forward headlight SpotLight, downward landing beam,
    // cabin core glow, and active thruster PointLights.
    final cx = (minCell.x + maxCell.x + 1.0) * 0.5;
    final cy = (minCell.y + maxCell.y + 1.0) * 0.5;
    final cz = (minCell.z + maxCell.z + 1.0) * 0.5;
    _headlightNode = Node(name: 'CustomShipHeadlight')
      ..position = Vector3(cx, cy + 0.3, minCell.z.toDouble() - 0.3)
      ..visible = false
      ..addComponent(
        SpotLightComponent(
          SpotLight(
            color: Vector3(1.0, 0.96, 0.88),
            intensity: 62.0,
            range: 76.0,
            direction: Vector3(0.0, -0.06, -1.0)..normalize(),
            innerConeAngle: 0.25,
            outerConeAngle: 0.58,
          ),
        ),
      );
    group.add(_headlightNode!);

    _landingLightNode = Node(name: 'CustomShipLandingLight')
      ..position = Vector3(cx, minCell.y.toDouble() - 0.2, cz)
      ..visible = false
      ..addComponent(
        SpotLightComponent(
          SpotLight(
            color: Vector3(0.88, 0.95, 1.0),
            intensity: 36.0,
            range: 46.0,
            direction: Vector3(0.0, -1.0, 0.0),
            innerConeAngle: 0.34,
            outerConeAngle: 0.70,
          ),
        ),
      );
    group.add(_landingLightNode!);

    _coreLightNode = Node(name: 'CustomShipCoreLight')
      ..position = Vector3(cx, cy, cz)
      ..visible = glowBoxes.isNotEmpty
      ..addComponent(
        PointLightComponent(
          PointLight(color: Vector3(0.32, 0.88, 1.0), intensity: 9.0, range: 12.0),
        ),
      );
    group.add(_coreLightNode!);

    if (_ventralCells.isNotEmpty) {
      var vx = 0.0, vy = 0.0, vz = 0.0;
      for (final c in _ventralCells) {
        vx += c.x + 0.5;
        vy += c.y - 0.5;
        vz += c.z + 0.5;
      }
      final inv = 1.0 / _ventralCells.length;
      _ventralLightNode = Node(name: 'CustomShipVentralLight')
        ..position = Vector3(vx * inv, vy * inv, vz * inv)
        ..visible = false
        ..addComponent(
          PointLightComponent(
            PointLight(color: Vector3(1.0, 0.58, 0.16), intensity: 26.0, range: 22.0),
          ),
        );
      group.add(_ventralLightNode!);
    } else {
      _ventralLightNode = null;
    }

    if (_rearCells.isNotEmpty) {
      var rx = 0.0, ry = 0.0, rz = 0.0;
      for (final c in _rearCells) {
        rx += c.x + 0.5;
        ry += c.y + 0.5;
        rz += c.z + 1.5;
      }
      final inv = 1.0 / _rearCells.length;
      _rearLightNode = Node(name: 'CustomShipRearLight')
        ..position = Vector3(rx * inv, ry * inv, rz * inv)
        ..visible = false
        ..addComponent(
          PointLightComponent(
            PointLight(color: Vector3(0.32, 0.86, 1.0), intensity: 28.0, range: 24.0),
          ),
        );
      group.add(_rearLightNode!);
    } else {
      _rearLightNode = null;
    }

    _meshGroup = group;
    node.add(group);
  }

  void _updatePlumeVisibility() {
    for (final p in _ventralPlumes) {
      p.visible = firingUpward;
    }
    for (final p in _rearPlumes) {
      p.visible = firingForward;
    }
    final dyn = _game?.settings.value.dynamicLights ?? true;
    _headlightNode?.visible = dyn && _piloted;
    _landingLightNode?.visible = dyn && _piloted && inGravityWell;
    _coreLightNode?.visible = dyn && (_piloted || engineCoreCount > 0);
    _ventralLightNode?.visible = dyn && firingUpward;
    _rearLightNode?.visible = dyn && firingForward;
  }

  static MeshGeometry _coloredBoxesGeometry(
    List<(Aabb3, double, double, double)> items, {
    required double alpha,
  }) {
    final boxes = [for (final item in items) item.$1];
    final a = BoxMesh.arrays(boxes);
    // BoxMesh face order: -X, +X, -Y, +Y, -Z, +Z.
    const faceShade = [0.82, 0.88, 0.68, 1.00, 0.76, 0.84];
    final colors = Float32List(items.length * 24 * 4);
    var v = 0;
    for (final (_, br, bg, bb) in items) {
      for (var f = 0; f < 6; f++) {
        final s = faceShade[f];
        final r = (br * s).clamp(0.0, 1.0);
        final g = (bg * s).clamp(0.0, 1.0);
        final b = (bb * s).clamp(0.0, 1.0);
        for (var k = 0; k < 4; k++) {
          final off = v * 4;
          colors[off] = r;
          colors[off + 1] = g;
          colors[off + 2] = b;
          colors[off + 3] = alpha;
          v++;
        }
      }
    }
    return MeshGeometry.fromArrays(
      positions: a.positions,
      normals: a.normals,
      colors: colors,
      indices: a.indices,
      retainCpuData: false,
    );
  }

  void _writeTransform(Vector3 pos, Quaternion rot) {
    final m = Matrix4.identity()..setFromTranslationRotation(pos, rot);
    node.localTransform = m;
  }

  static Vector3 _faceDownToward(Vector3 pos, Vector3 center) {
    final ox = pos.x - center.x;
    final oy = pos.y - center.y;
    final oz = pos.z - center.z;
    if (ox.abs() >= oy.abs() && ox.abs() >= oz.abs()) {
      return Vector3(ox >= 0 ? -1.0 : 1.0, 0.0, 0.0);
    }
    if (oy.abs() >= oz.abs()) {
      return Vector3(0.0, oy >= 0 ? -1.0 : 1.0, 0.0);
    }
    return Vector3(0.0, 0.0, oz >= 0 ? -1.0 : 1.0);
  }

  static Vector3 _frameTangent(Vector3 up) {
    final ref = up.z.abs() < 0.9 ? Vector3(0.0, 0.0, -1.0) : Vector3(1.0, 0.0, 0.0);
    final proj = ref - up * ref.dot(up);
    return proj.normalized();
  }

  static Vector3 _rotateVec(Quaternion q, Vector3 v) {
    final qx = q.x, qy = q.y, qz = q.z, qw = q.w;
    final tx = 2.0 * (qy * v.z - qz * v.y);
    final ty = 2.0 * (qz * v.x - qx * v.z);
    final tz = 2.0 * (qx * v.y - qy * v.x);
    return Vector3(
      v.x + qw * tx + (qy * tz - qz * ty),
      v.y + qw * ty + (qz * tx - qx * tz),
      v.z + qw * tz + (qx * ty - qy * tx),
    );
  }

  static Quaternion _slerp(Quaternion a, Quaternion b, double t) {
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

  /// Serializes this flying custom ship for save files.
  Map<String, Object?> toJson() => {
    'uuid': uuid,
    'name': name,
    'pos': [position.x, position.y, position.z],
    'vel': [velocity.x, velocity.y, velocity.z],
    'rot': [orientation.x, orientation.y, orientation.z, orientation.w],
    'blocks': [
      for (final e in _blocks.entries) [e.key.x, e.key.y, e.key.z, e.value],
    ],
  };

  /// Reconstructs a saved [CustomShip] from JSON.
  static CustomShip? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final pos = raw['pos'];
    final blocksRaw = raw['blocks'];
    if (pos is! List || pos.length != 3 || blocksRaw is! List) return null;
    final map = <IVec3, int>{};
    for (final item in blocksRaw) {
      if (item is List && item.length == 4) {
        map[IVec3((item[0] as num).toInt(), (item[1] as num).toInt(), (item[2] as num).toInt())] =
            (item[3] as num).toInt();
      }
    }
    if (map.isEmpty) return null;
    Quaternion? rot;
    final rotRaw = raw['rot'];
    if (rotRaw is List && rotRaw.length == 4) {
      rot = Quaternion(
        (rotRaw[0] as num).toDouble(),
        (rotRaw[1] as num).toDouble(),
        (rotRaw[2] as num).toDouble(),
        (rotRaw[3] as num).toDouble(),
      );
    }
    final ship = CustomShip(
      uuid: raw['uuid']?.toString() ?? 'ship-restored',
      name: raw['name']?.toString() ?? 'Starship',
      origin: Vector3(
        (pos[0] as num).toDouble(),
        (pos[1] as num).toDouble(),
        (pos[2] as num).toDouble(),
      ),
      blocks: map,
      orientation: rot,
    );
    final velRaw = raw['vel'];
    if (velRaw is List && velRaw.length == 3) {
      ship.velocity.setValues(
        (velRaw[0] as num).toDouble(),
        (velRaw[1] as num).toDouble(),
        (velRaw[2] as num).toDouble(),
      );
    }
    return ship;
  }
}
