import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:voxel_game/voxel_game.dart';

import '../playground/presets.dart';
import '../spec/world.dart' as base_world;

/// Local HTTP control & inspection API served by the running game client on
/// `http://127.0.0.1:8765` so automated reviewers / agents can inspect state,
/// aim/move the player, spawn & fly a spaceship to the Moon, and capture screenshots.
class GameControlServer extends GameSystem {
  static const int defaultPort = int.fromEnvironment('GAME_CONTROL_PORT', defaultValue: 8765);

  HttpServer? _server;
  bool _starting = false;
  VoxelGame? _game;
  double _controlRemaining = 0.0;
  SpaceshipControlOverride? _activeControl;
  Vector3? _autoAimTarget;

  @override
  void tick(VoxelGame game, double dt) {
    _game = game;
    if (!game.headless && _server == null && !_starting) {
      _starting = true;
      _startServer();
    }
    final r = game.player.riding;
    if (r is Spaceship) {
      if (_controlRemaining > 0.0) {
        _controlRemaining = math.max(0.0, _controlRemaining - dt);
        if (r.fuel < 10.0) r.fuel = 240.0;
        if (_autoAimTarget case final target?) {
          r.pointToward(target);
        }
        r.controlOverride = _activeControl;
        if (_controlRemaining == 0.0) {
          r.controlOverride = null;
          _activeControl = null;
          _autoAimTarget = null;
        }
      } else if (r.controlOverride != null) {
        r.controlOverride = null;
      }
    } else if (r is CustomShip) {
      if (_controlRemaining > 0.0) {
        _controlRemaining = math.max(0.0, _controlRemaining - dt);
        r.controlOverride = _activeControl;
        if (_controlRemaining == 0.0) {
          r.controlOverride = null;
          _activeControl = null;
          _autoAimTarget = null;
        }
      } else if (r.controlOverride != null) {
        r.controlOverride = null;
      }
    }
  }

  Future<void> _startServer() async {
    try {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, defaultPort, shared: true);
      _server = server;
      // ignore: avoid_print
      print('[GameControlServer] Listening on http://127.0.0.1:$defaultPort');
      server.listen(_handleRequest);
    } on SocketException catch (e) {
      // ignore: avoid_print
      print('[GameControlServer] Could not bind port $defaultPort: $e');
    }
  }

  Future<void> _handleRequest(HttpRequest req) async {
    try {
      final game = _game;
      if (game == null) {
        _json(req, 503, {'error': 'game not ready'});
        return;
      }
      final path = req.uri.path;
      if (req.method == 'GET' && path == '/state') {
        _json(req, 200, _buildState(game));
        return;
      }
      Map<String, Object?> body = const {};
      if (req.method == 'POST') {
        final raw = await utf8.decoder.bind(req).join();
        if (raw.trim().isNotEmpty) {
          body = (jsonDecode(raw) as Map).cast<String, Object?>();
        }
      }
      switch (path) {
        case '/resume':
          game.closeScreen();
          _json(req, 200, {'ok': true, 'screen': game.screen.value?.runtimeType.toString()});
        case '/respawn':
          if (game.player.isDead) {
            game.respawn();
          }
          _json(req, 200, {'ok': true, 'isDead': game.player.isDead});
        case '/look':
          _handleLook(game, body);
          _json(req, 200, {'ok': true, 'yaw': game.player.yaw, 'pitch': game.player.pitch});
        case '/mouse_look':
          final dx = (body['dx'] as num?)?.toDouble() ?? 0.0;
          final dy = (body['dy'] as num?)?.toDouble() ?? 0.0;
          game.player.look(Offset(dx, dy));
          _json(req, 200, {'ok': true});
        case '/teleport':
          if (game.player.riding != null) game.player.dismount();
          final x = (body['x'] as num?)?.toDouble() ?? game.player.position.x;
          final y = (body['y'] as num?)?.toDouble() ?? game.player.position.y;
          final z = (body['z'] as num?)?.toDouble() ?? game.player.position.z;
          game.player.position.setValues(x, y, z);
          game.player.velocity.setZero();
          _json(req, 200, {'ok': true, 'position': [x, y, z]});
        case '/spawn_spaceship':
        case '/spawn_rocket':
          final shipSpec = game.spec.vehicles.whereType<SpaceshipSpec>().firstOrNull;
          if (shipSpec == null) {
            _json(req, 400, {'error': 'no SpaceshipSpec in game'});
            return;
          }
          if (game.player.riding != null) game.player.dismount();
          final ship = Spaceship(shipSpec, game.player.position.clone() + game.player.upVec * 0.5)
            ..fuel = 240.0;
          game.add(ship);
          game.player.ride(ship);
          _json(req, 200, {'ok': true, 'riding': 'spaceship', 'fuel': ship.fuel});
        case '/dismount':
          if (game.player.riding != null) game.player.dismount();
          _json(req, 200, {'ok': true, 'riding': null});
        case '/flight_control':
        case '/thrust':
          final secs = (body['seconds'] as num?)?.toDouble() ?? 3.0;
          _controlRemaining = secs.clamp(0.0, 60.0);
          final target = body['target'];
          if (target is List && target.length == 3) {
            _autoAimTarget = Vector3(
              (target[0] as num).toDouble(),
              (target[1] as num).toDouble(),
              (target[2] as num).toDouble(),
            );
          } else {
            _autoAimTarget = null;
          }
          // Legacy `/thrust` defaults to upward lift if no explicit thruster keys are given.
          final hasExplicit = body.containsKey('upward') ||
              body.containsKey('downward') ||
              body.containsKey('forward') ||
              body.containsKey('strafe') ||
              body.containsKey('roll') ||
              body.containsKey('pitchRate') ||
              body.containsKey('yawRate');
          _activeControl = (
            upward: hasExplicit ? (body['upward'] as num?)?.toDouble() : 1.0,
            downward: (body['downward'] as num?)?.toDouble(),
            forward: (body['forward'] as num?)?.toDouble(),
            strafe: (body['strafe'] as num?)?.toDouble(),
            pitchRate: (body['pitchRate'] as num?)?.toDouble(),
            yawRate: (body['yawRate'] as num?)?.toDouble(),
            roll: (body['roll'] as num?)?.toDouble(),
          );
          _json(req, 200, {'ok': true, 'seconds': _controlRemaining});
        case '/set_time':
          if (body['timeOfDay'] is num) {
            game.timeOfDay = (body['timeOfDay']! as num).toDouble() % 1.0;
          }
          if (body['orbitalTime'] is num) {
            game.starSystem?.setTime((body['orbitalTime']! as num).toDouble());
          }
          if (body['alwaysDay'] is bool) {
            game.applySettings(game.settings.value.copyWith(alwaysDay: body['alwaysDay']! as bool));
          }
          _json(req, 200, {
            'ok': true,
            'timeOfDay': game.timeOfDay,
            'orbitalTime': game.starSystem?.orbitalTime ?? 0.0,
            'alwaysDay': game.settings.value.alwaysDay,
          });
        case '/demo_custom_ship':
          final name = (body['name'] as String?) ?? 'USS Discovery';
          final launch = (body['launch'] as bool?) ?? true;
          final spaceAlt = (body['spaceAlt'] as num?)?.toDouble();
          final openDialog = (body['openDialog'] as bool?) ?? false;
          final res = _buildDemoCustomShip(
            game,
            name: name,
            launch: launch,
            spaceAlt: spaceAlt,
            openDialog: openDialog,
          );
          _json(req, 200, res);
        case '/toggle_ship_door':
          final ship = game.customShips.isNotEmpty ? game.customShips.last : null;
          if (ship == null) {
            _json(req, 404, {'error': 'no custom ship'});
            return;
          }
          var toggled = false;
          for (final entry in ship.blocks.entries) {
            if (game.blocks[entry.value].tags.contains('spaceDoor')) {
              toggled = ship.toggleDoorAt(entry.key);
              break;
            }
          }
          _json(req, 200, {
            'ok': toggled,
            'pressurized': ship.isPressurized,
            'pressurizedCells': ship.pressurizedCells.length,
          });
        case '/screenshot':
          final outPath = await _captureScreenshot();
          if (outPath == null) {
            _json(req, 500, {'error': 'screenshot capture failed'});
          } else {
            _json(req, 200, {'ok': true, 'path': outPath});
          }
        case '/preset':
          final id = (body['id'] as String?) ?? 'flat_world';
          final newMain = worldPreset(base_world.world, id);
          final dims = [
            newMain,
            for (var i = 1; i < game.world.generators.dimensions.length; i++)
              game.world.generators[i].spec,
          ];
          game.player.hold(game.player.position);
          await game.world.regenerate(dims, seed: game.spec.seed);
          final gen = game.world.generator;
          final sy = gen.surfaceHeight(0, 0).toDouble();
          final spawnPos = Vector3(0.5, sy + 0.1, 0.5);
          game.player.spawnPoint = spawnPos.clone();
          if (game.player.isDead) {
            game.respawn();
          }
          game.player.motor.resetFall();
          game.player.hold(spawnPos);
          game.player.yaw = 0.0;
          game.player.pitch = -0.1;
          game.player.refreshGravityBasis(snap: true);
          _json(req, 200, {
            'ok': true,
            'preset': id,
            'planet': newMain.planet != null,
            'position': [game.player.position.x, game.player.position.y, game.player.position.z],
          });
        case '/camera_mode':
          final mode = (body['mode'] as String?) ?? 'third';
          game.player.cameraMode = mode == 'first' ? CameraMode.firstPerson : CameraMode.thirdPerson;
          _json(req, 200, {'ok': true, 'mode': game.player.cameraMode.name});
        case '/dodge_roll':
          final dir = (body['dir'] as String?) ?? 'right';
          final action = switch (dir) {
            'forward' => VoxelAction.moveForward,
            'back' => VoxelAction.moveBack,
            'left' => VoxelAction.moveLeft,
            _ => VoxelAction.moveRight,
          };
          // Double-tap action through the real input path so the full player dodge roll runs!
          game.input.tap(action);
          game.frame(1 / 60);
          game.input.tap(action);
          game.frame(1 / 60);
          _json(req, 200, {
            'ok': true,
            'isDodging': game.player.isDodging,
            'graceLeft': game.player.graceLeft,
          });
        default:
          _json(req, 404, {'error': 'unknown endpoint: $path'});
      }
    } catch (e) {
      _json(req, 500, {'error': e.toString()});
    }
  }

  Map<String, Object?> _buildState(VoxelGame game) {
    final p = game.player;
    final planet = game.world.generator.spec.planet;
    final moon = game.moon;
    final portals = game.scene?.portalWindows ?? const <PortalWindow>[];
    final ship = p.riding is Spaceship ? p.riding! as Spaceship : null;
    return {
      'player': {
        'position': [p.position.x, p.position.y, p.position.z],
        'velocity': [p.velocity.x, p.velocity.y, p.velocity.z],
        'yaw': p.yaw,
        'pitch': p.pitch,
        'upVec': [p.upVec.x, p.upVec.y, p.upVec.z],
        'onFloor': p.onFloor,
        'riding': p.riding?.runtimeType.toString(),
      },
      'spaceship': ship == null
          ? null
          : {
              'position': [ship.position.x, ship.position.y, ship.position.z],
              'velocity': [ship.velocity.x, ship.velocity.y, ship.velocity.z],
              'speed': ship.speed,
              'verticalSpeed': ship.verticalSpeed,
              'forwardDir': [ship.forwardDir.x, ship.forwardDir.y, ship.forwardDir.z],
              'upDir': [ship.upDir.x, ship.upDir.y, ship.upDir.z],
              'rightDir': [ship.rightDir.x, ship.rightDir.y, ship.rightDir.z],
              'fuel': ship.fuel,
              'onFloor': ship.onFloor,
              'inGravityWell': ship.inGravityWell,
              'gravityBody': ship.gravityBody,
              'gravityFactor': ship.gravityFactor,
              'surfaceAltitude': ship.surfaceAltitude,
              'firingUpward': ship.firingUpward,
              'firingForward': ship.firingForward,
              'firingRetro': ship.firingRetro,
            },
      'planet': planet == null
          ? null
          : {
              'center': [planet.cx, planet.cy, planet.cz],
              'halfBlocks': planet.halfBlocks,
              'opaqueProxy': game.planetProxy?.isOpaqueProxy ?? false,
              'fullResFade': game.planetProxy?.fullResFade ?? 1.0,
            },
      'moon': moon == null
          ? null
          : {
              'center': [moon.center.x, moon.center.y, moon.center.z],
              'distance': (p.position - moon.center).length,
              'surfaceDistance': moon.surfaceDistance(p.position),
              'fullResMeshCount': moon.fullResMeshCount,
              'showingFullRes': moon.showingFullRes,
              'fullResFade': moon.proxy?.fullResFade ?? 0.0,
            },
      'starSystem': game.starSystem == null
          ? null
          : {
              'orbitalTime': game.starSystem!.orbitalTime,
              'timeOfDay': game.timeOfDay,
              'sun': game.sunBody == null
                  ? null
                  : [game.sunBody!.center.x, game.sunBody!.center.y, game.sunBody!.center.z],
              'mars': game.mars == null
                  ? null
                  : [game.mars!.center.x, game.mars!.center.y, game.mars!.center.z],
              'marsLod': game.mars?.proxy?.effectiveTier.name,
              'waterWorld': game.waterWorld == null
                  ? null
                  : [game.waterWorld!.center.x, game.waterWorld!.center.y, game.waterWorld!.center.z],
              'waterWorldLod': game.waterWorld?.proxy?.effectiveTier.name,
              'moonLod': game.moon?.proxy?.effectiveTier.name,
              'earthLod': game.planetProxy?.effectiveTier.name,
            },
      'atmosphere': {
        'inVacuum': game.playerInVacuum,
        'inPressurizedCabin': game.playerInPressurizedCabin,
        'pressureKpa': game.cabinPressureKpa,
        'suffocating': game.playerSuffocating,
        'cabinName': game.playerCabinShip?.name,
        'playerHp': p.hp,
      },
      'customShips': [
        for (final cs in game.customShips)
          {
            'uuid': cs.uuid,
            'name': cs.name,
            'blocks': cs.blocks.length,
            'position': [cs.position.x, cs.position.y, cs.position.z],
            'pressurized': cs.isPressurized,
            'pressurizedCells': cs.pressurizedCells.length,
            'hasPower': cs.hasPower,
            'canLift': cs.canLift,
            'canThrustForward': cs.canThrustForward,
          },
      ],
      'perf': {
        'fps': game.stats.fps,
        'tps': game.stats.ticksPerSecond,
        'portalViewCount': game.scene?.lastPortalViewCount ?? 0,
        'portalRtWidth': game.scene?.lastPortalRtWidth ?? 0,
        'portalRtHeight': game.scene?.lastPortalRtHeight ?? 0,
      },
      'portals': [
        for (final w in portals)
          {
            'center': [w.center.x, w.center.y, w.center.z],
            'targetCenter': [w.targetCenter.x, w.targetCenter.y, w.targetCenter.z],
          },
      ],
      'world': {
        'dimension': game.world.dimension,
        'loadRadius': game.world.loadRadius,
        'meshCount': game.world.meshCount,
        'loadedChunkCount': game.world.loadedChunkCount,
        'isIdle': game.world.isIdle,
        'ready': game.ready,
        'filled': game.filled,
      },
    };
  }

  void _handleLook(VoxelGame game, Map<String, Object?> body) {
    final target = body['target'];
    final riding = game.player.riding;
    if (target is List && target.length == 3) {
      final tx = (target[0] as num).toDouble();
      final ty = (target[1] as num).toDouble();
      final tz = (target[2] as num).toDouble();
      if (riding is Spaceship) {
        riding.pointToward(Vector3(tx, ty, tz));
        return;
      }
      final eye = game.player.eyePosition;
      final dx = tx - eye.x;
      final dy = ty - eye.y;
      final dz = tz - eye.z;
      final horiz = math.sqrt(dx * dx + dz * dz);
      game.player.yaw = math.atan2(-dx, -dz);
      game.player.pitch = math.atan2(dy, math.max(1e-4, horiz)).clamp(-1.5, 1.5);
      return;
    }
    if (body['yaw'] is num) game.player.yaw = (body['yaw']! as num).toDouble();
    if (body['pitch'] is num) game.player.pitch = (body['pitch']! as num).toDouble().clamp(-1.5, 1.5);
  }

  Future<String?> _captureScreenshot() async {
    // Force a fresh Flutter + SceneView composite frame even if the macOS
    // window is currently occluded or unfocused.
    WidgetsBinding.instance.scheduleForcedFrame();
    await WidgetsBinding.instance.endOfFrame;
    final views = WidgetsBinding.instance.renderViews;
    if (views.isEmpty) return null;
    final layer = views.first.debugLayer;
    if (layer is! OffsetLayer) return null;
    final bounds = views.first.paintBounds;
    final image = await layer.toImage(bounds, pixelRatio: 1.0);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    if (bytes == null) return null;
    final dir = Directory('${Directory.systemTemp.path}/game_screenshots');
    dir.createSync(recursive: true);
    final file = File('${dir.path}/shot_${DateTime.now().millisecondsSinceEpoch}.png');
    file.writeAsBytesSync(bytes.buffer.asUint8List());
    return file.path;
  }

  Map<String, Object?> _buildDemoCustomShip(
    VoxelGame game, {
    required String name,
    required bool launch,
    double? spaceAlt,
    required bool openDialog,
  }) {
    final w = game.world;
    final b = w.blocks;
    final p = game.player;
    final base = IVec3(p.position.x.floor() - 2, p.position.y.floor() + 2, p.position.z.floor() - 7);

    final scaffoldId = b.indexOf('scaffold');
    final steelId = b.indexOf('steel_block');
    final glassId = b.indexOf('glass');
    final doorId = b.indexOf('space_door_z');
    final coreId = b.indexOf('ship_core');
    final seatId = b.indexOf('driver_seat');
    final engineId = b.indexOf('engine_core');
    final ventralId = b.indexOf('thruster_ventral');
    final rearId = b.indexOf('thruster_rear');

    for (var x = -1; x <= 5; x++) {
      for (var y = 0; y <= 6; y++) {
        for (var z = -1; z <= 5; z++) {
          w.setBlock(IVec3(base.x + x, base.y + y, base.z + z), 0);
        }
      }
    }

    for (final s in [
      IVec3(base.x, base.y, base.z),
      IVec3(base.x + 4, base.y, base.z),
      IVec3(base.x, base.y, base.z + 4),
      IVec3(base.x + 4, base.y, base.z + 4),
    ]) {
      w.setBlock(s, scaffoldId);
    }

    for (var x = 0; x <= 4; x++) {
      for (var z = 0; z <= 4; z++) {
        final corner = (x == 0 || x == 4) && (z == 0 || z == 4);
        w.setBlock(IVec3(base.x + x, base.y + 1, base.z + z), corner ? ventralId : steelId);
      }
    }

    for (var y = 2; y <= 3; y++) {
      for (var x = 0; x <= 4; x++) {
        for (var z = 0; z <= 4; z++) {
          if (x != 0 && x != 4 && z != 0 && z != 4) continue;
          final c = IVec3(base.x + x, base.y + y, base.z + z);
          if (x == 2 && z == 4) {
            w.setBlock(c, doorId);
          } else if (y == 3 && z == 0 && (x == 1 || x == 2 || x == 3)) {
            w.setBlock(c, glassId);
          } else if (y == 3 && (x == 0 || x == 4) && (z == 1 || z == 2 || z == 3)) {
            w.setBlock(c, glassId);
          } else if (y == 2 && z == 4 && (x == 1 || x == 3)) {
            w.setBlock(c, rearId);
          } else {
            w.setBlock(c, steelId);
          }
        }
      }
    }

    for (var x = 0; x <= 4; x++) {
      for (var z = 0; z <= 4; z++) {
        w.setBlock(IVec3(base.x + x, base.y + 4, base.z + z), steelId);
      }
    }

    w.setBlock(IVec3(base.x + 2, base.y + 2, base.z + 1), seatId);
    w.setBlock(IVec3(base.x + 3, base.y + 2, base.z + 1), engineId);
    final coreCell = IVec3(base.x + 1, base.y + 2, base.z + 1);
    w.setBlock(coreCell, coreId);

    final uuid = game.shipRegistry.uuidAt(coreCell)!;
    if (!openDialog) {
      game.renameShip(uuid, name);
      if (game.screen.value != null) game.closeScreen();
    }

    if (!launch) {
      return {'ok': true, 'uuid': uuid, 'docked': true, 'screen': game.screen.value?.runtimeType.toString()};
    }

    final ship = game.launchDockedShip(uuid);
    if (ship == null) return {'ok': false, 'error': 'launch failed'};
    if (spaceAlt != null) {
      final planet = game.world.generator.spec.planet;
      if (planet != null) {
        ship.position.setValues(
          planet.cx.toDouble(),
          planet.cy + planet.halfBlocks + spaceAlt,
          planet.cz.toDouble(),
        );
        ship.velocity.setZero();
      }
    }
    if (p.riding != null) p.dismount();
    p.ride(ship);
    p.cameraMode = CameraMode.thirdPerson;
    return {
      'ok': true,
      'uuid': ship.uuid,
      'name': ship.name,
      'blocks': ship.blocks.length,
      'pressurized': ship.isPressurized,
      'pressurizedCells': ship.pressurizedCells.length,
    };
  }

  static void _json(HttpRequest req, int status, Map<String, Object?> data) {
    req.response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(data))
      ..close();
  }
}
