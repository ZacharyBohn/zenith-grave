import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';
import 'package:voxel_game/voxel_game.dart';

/// Places a small lineup of low-poly character showcase models near spawn
/// whenever the active world is a Flat World (`planet == null &&
/// terrain.flatHeight != null`), so models can be inspected live from front,
/// 3/4, and back angles alongside the player's own third-person rig.
class ModelShowcaseSystem extends GameSystem {
  final List<_ShowcaseEntry> _entries = [];
  Object? _lastGenerator;

  @override
  void tick(VoxelGame game, double dt) {
    final scene = game.scene;
    if (game.headless || scene == null) return;

    final gen = game.world.generator;
    final spec = gen.spec;
    final isFlatWorld = spec.planet == null && spec.terrain.flatHeight != null;

    if (!isFlatWorld || game.world.dimension != 0) {
      if (_entries.isNotEmpty) _clear(scene);
      _lastGenerator = gen;
      return;
    }

    if (!identical(_lastGenerator, gen) || _entries.isEmpty) {
      _clear(scene);
      _lastGenerator = gen;
      _spawnShowcase(game, scene, gen.surfaceHeight(0, -6).toDouble());
    }

    for (final entry in _entries) {
      entry.age += dt;
      if (entry.slashPeriod > 0.0) {
        entry.actionTimer += dt;
        if (entry.actionTimer >= entry.slashPeriod) {
          entry.actionTimer = 0.0;
          entry.rig.swing();
        }
      }
      if (entry.dodgePeriod > 0.0) {
        entry.actionTimer += dt;
        if (entry.actionTimer >= entry.dodgePeriod) {
          entry.actionTimer = 0.0;
          entry.rig.dodgeRoll();
        }
      }
      entry.rig.animate(
        dt,
        speed: entry.walkSpeed,
        targetYaw: entry.yaw,
        onFloor: true,
        sprinting: entry.sprinting,
        lookYaw: entry.lookSweep ? math.sin(entry.age * 1.1) * 0.35 : 0.0,
      );
      entry.rig.place(Vector3.zero());
    }
  }

  void _spawnShowcase(VoxelGame game, GpuPacedScene scene, double groundY) {
    final playerRig = game.spec.player.rig;
    final pickaxeModel = game.itemModel('wooden_pickaxe');

    final specs = <({
      double x,
      double z,
      double yaw,
      double walkSpeed,
      bool sprinting,
      bool holdPick,
      bool lookSweep,
      double slashPeriod,
      double dodgePeriod,
    })>[
      // 1. Far left: Google Flow extracted walk cycle (3/4 view).
      (x: -3.2, z: -5.8, yaw: math.pi * 0.78, walkSpeed: 3.4, sprinting: false, holdPick: false, lookSweep: false, slashPeriod: 0.0, dodgePeriod: 0.0),
      // 2. Center-left: fast leaning-forward sprint cycle.
      (x: -1.1, z: -6.0, yaw: math.pi * 0.65, walkSpeed: 6.2, sprinting: true, holdPick: false, lookSweep: false, slashPeriod: 0.0, dodgePeriod: 0.0),
      // 3. Center-right: GW2 melee sword/pickaxe slash every 1.4s.
      (x: 1.1, z: -6.0, yaw: math.pi * 0.85, walkSpeed: 0.0, sprinting: false, holdPick: true, lookSweep: false, slashPeriod: 1.4, dodgePeriod: 0.0),
      // 4. Far right: GW2 combat barrel/dodge roll every 1.9s (side profile).
      (x: 3.2, z: -5.8, yaw: math.pi * 0.50, walkSpeed: 0.0, sprinting: false, holdPick: false, lookSweep: false, slashPeriod: 0.0, dodgePeriod: 1.9),
    ];

    for (final s in specs) {
      final rig = playerRig.build(game.spec.player.halfWidth, game.spec.player.height);
      if (s.holdPick && rig.canHold) {
        rig.hold(pickaxeModel);
      }
      final holder = Node(name: 'ShowcasePlayer')
        ..position = Vector3(s.x, groundY, s.z)
        ..rotation = Quaternion.axisAngle(Vector3(0.0, 1.0, 0.0), s.yaw);
      holder.add(rig.root);
      rig.place(Vector3.zero());
      scene.add(holder);
      _entries.add(
        _ShowcaseEntry(
          holder: holder,
          rig: rig,
          yaw: s.yaw,
          walkSpeed: s.walkSpeed,
          sprinting: s.sprinting,
          lookSweep: s.lookSweep,
          slashPeriod: s.slashPeriod,
          dodgePeriod: s.dodgePeriod,
        ),
      );
    }
  }

  void _clear(GpuPacedScene scene) {
    for (final e in _entries) {
      scene.remove(e.holder);
    }
    _entries.clear();
  }
}

class _ShowcaseEntry {
  _ShowcaseEntry({
    required this.holder,
    required this.rig,
    required this.yaw,
    required this.walkSpeed,
    required this.sprinting,
    required this.lookSweep,
    required this.slashPeriod,
    required this.dodgePeriod,
  });

  final Node holder;
  final RigInstance rig;
  final double yaw;
  final double walkSpeed;
  final bool sprinting;
  final bool lookSweep;
  final double slashPeriod;
  final double dodgePeriod;
  double age = 0.0;
  double actionTimer = 0.0;
}
