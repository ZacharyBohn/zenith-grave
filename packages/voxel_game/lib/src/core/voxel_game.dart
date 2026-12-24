import 'dart:math' as math;

import 'package:flutter/foundation.dart' show TargetPlatform, ValueListenable, ValueNotifier, defaultTargetPlatform;
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';
import 'package:sound_recipes/sound_recipes.dart';
import 'package:voxel_engine/content.dart';
import 'package:voxel_engine/net.dart' show NetHost;
import 'package:voxel_engine/core.dart';
import 'package:voxel_scene/voxel_scene.dart';
import 'package:voxel_engine/signals.dart';
import 'package:voxel_engine/worldgen.dart' show PlacedStructure;

import '../camera/first_person_view.dart';
import '../camera/view_camera.dart';
import '../entities/game_entity.dart';
import '../ui/load_progress.dart';
import 'game_event.dart';
import 'game_system.dart';
import '../entities/item_pickup.dart';
import '../entities/lit_explosive.dart';
import '../entities/projectile.dart';
import '../entities/target.dart';
import '../input/game_actions.dart';
import '../input/input_map.dart';
import '../input/voxel_action.dart';
import '../loop/fixed_step_loop.dart';
import '../loop/frame_stats.dart';
import '../loop/measured_scene.dart';
import '../mobs/mob.dart';
import '../mobs/mob_spec.dart';
import '../mobs/spawner.dart';
import '../net/remote_player.dart';
import '../net/sessions.dart';
import '../player/player_entity.dart';
import '../settings/game_settings.dart';
import '../spec/dimension_sky.dart';
import '../spec/explosive.dart';
import '../spec/graphics_spec.dart';
import '../spec/signal_spec.dart';
import '../spec/sound_spec.dart';
import '../spec/voxel_game_spec.dart';
import '../ui/damage_numbers.dart';
import '../ui/game_screen.dart';
import '../ui/notices.dart';
import '../spec/portal_spec.dart';
import '../world/block_rules.dart';
import '../world/game_world.dart';
import '../world/mars_body.dart';
import '../world/moon_body.dart';
import '../world/nearby_lights.dart';
import '../world/water_world_body.dart';
import '../world/portals.dart';
import '../world/rails.dart';
import '../world/star_system.dart';
import '../world/travel.dart';
import '../vehicles/boat.dart';
import '../vehicles/minecart.dart';
import '../vehicles/spaceship.dart';
import '../vehicles/vehicle.dart';
import '../vehicles/vehicle_spec.dart';
import '../ships/custom_ship.dart';
import '../ships/ship_registry.dart';
import '../weather/weather.dart';
import '../world/world_info.dart';
import '../world/world_save.dart';

/// A running game made from a [VoxelGameSpec]: the world, the player, the
/// creatures and items in it, the clock and the sky. [frame] advances it by
/// real time in fixed steps; everything a game hooks into is reachable from
/// here.
///
/// Headless ([VoxelGame.startHeadless]) it has no scene, no worker isolates and no
/// visuals, and steps as fast as it is asked: tests, bots and servers.
class VoxelGame {
  VoxelGame._(
    this.spec,
    this.blocks,
    this.items,
    this.world,
    GameSettings settings, {
    required this.headless,
    this.authority = true,
    this.worldInfo,
    Map<String, String>? options,
  }) : options = Map.unmodifiable(_optionsOf(worldInfo, options)),
       random = math.Random(spec.seed),
       systems = List.unmodifiable(spec.systems()),
       input = InputMap<VoxelAction>(spec.bindings),
       recipes = RecipeBook(spec.recipes),
       timeOfDay = spec.sky.startTime,
       weather = Weather(spec.sky.weather, spec.dimensionWorlds, seed: spec.seed),
       _settings = ValueNotifier(settings) {
    assert(settings.renderDistance == world.loadRadius, 'the world streams the settings\' render distance');
    final keys = <String>{};
    for (final s in systems.whereType<SavedSystem>()) {
      if (!keys.add(s.saveKey)) throw ArgumentError.value(s.saveKey, 'systems', 'two systems save under one key');
    }
    spec.checkActions();
    actions = GameActions(spec.actions, input);
    spec.checkDimensions(blocks, items);
    spec.checkMobs(items);
    spec.checkVehicles(items);
    spec.checkItemUses(items);
    spec.checkHitColors();
    spec.checkShots(items);
    spec.checkStructureLoot(items);
    spec.checkFishing(blocks, items);
    spec.checkMusic();
    spec.checkSteps();
    spec.checkUses(blocks);
    portals = Portals(world, spec.portals);
    _applyLive(settings);
    pathCosts = blocks.pathCosts(avoidLiquids: const {'lava'});
    player = PlayerEntity(
      spec.player,
      Inventory(stackSize: (id) => items[id].stack, maxDurability: (id) => items[id].durability),
      StatusEffects(spec.buildEffects()),
    );
    spawner = MobSpawner(this);
    blockRules = BlockRules(this);
    rails = Rails(blocks, spec.signals);
    final s = spec.signals;
    // A client knows the rules too, to flip a lever as an edit of its own.
    if (s != null) {
      _signals = _signalRules(s);
      explosives = {for (final e in s.explosives.entries) blocks.indexOf(e.key): e.value};
    }
    if (!authority) {
      // A client: the host runs the liquids, the circuits and the spawning.
      world.flow.enabled = false;
      spawner.enabled = false;
      return;
    }
    blockRules.attach();
    rails.attach(world);
    if (s != null) {
      world.addListener((cell, old, id) => signals!.touch(cell, old, id));
      _plates = {for (final p in s.plates) blocks.indexOf(p)};
    }
  }

  SignalRules _signalRules(SignalSpec s) {
    int id(String name) => blocks.indexOf(name);
    final reactions = <int, SignalReaction>{};
    for (final e in s.lamps.entries) {
      final r = SignalReactions.swap(id(e.key), id(e.value));
      reactions[id(e.key)] = r;
      reactions[id(e.value)] = r;
    }
    if (s.doors.isNotEmpty) {
      final pairs = {for (final e in s.doors.entries) id(e.key): id(e.value)};
      final door = SignalReactions.door(
        pairs,
        onSwing: (c) => playSound('door', at: Vector3(c.x + 0.5, c.y + 1.0, c.z + 0.5), volumeDb: -6),
      );
      for (final e in pairs.entries) {
        reactions[e.key] = door;
        reactions[e.value] = door;
      }
    }
    if (s.pistons.isNotEmpty) {
      final pairs = {for (final e in s.pistons.entries) id(e.key): id(e.value)};
      final pushes = _pistonFacings(s);
      final piston = SignalReactions.piston(
        pairs,
        facing: (piston) => pushes[piston]!,
        pushable: (b) => blocks[b].hardness >= 0 && !blocks[b].isLiquid && blocks[b].storage == null && !blocks[b].tall,
        givesWay: blocks.isReplaceable,
        onExtend: (c) => playSound(
          'place_${soundFamily(world.getBlock(c))}',
          at: Vector3(c.x + 0.5, c.y + 0.5, c.z + 0.5),
          volumeDb: -8,
          pitch: 0.7,
        ),
      );
      for (final e in pairs.entries) {
        reactions[e.key] = piston;
        reactions[e.value] = piston;
      }
    }
    if (s.poweredRails.isNotEmpty) {
      final pairs = {for (final e in s.poweredRails.entries) id(e.key): id(e.value)};
      final run = SignalReactions.poweredRun(pairs, reach: s.railReach);
      for (final e in pairs.entries) {
        reactions[e.key] = run;
        reactions[e.value] = run;
      }
    }
    final lit = SignalReactions.trigger(ignite);
    for (final name in s.explosives.keys) {
      reactions[id(name)] = lit;
    }
    return SignalRules(
      wireOff: id(s.wire.$1),
      wireOn: id(s.wire.$2),
      sources: {
        for (final l in s.levers.values) id(l),
        for (final b in s.buttons.values) id(b.$1),
        for (final x in s.sources) id(x),
      },
      pressSources: {for (final p in s.plates) id(p)},
      toggles: {
        for (final e in s.levers.entries) ...{id(e.key): id(e.value), id(e.value): id(e.key)},
      },
      buttons: {for (final e in s.buttons.entries) id(e.key): (pressed: id(e.value.$1), seconds: e.value.$2)},
      reactions: reactions,
    );
  }

  /// The way each of [s]'s pistons pushes, retracted and extended, by id: the
  /// compass side its retracted block is a variant of.
  Map<int, IVec3> _pistonFacings(SignalSpec s) {
    final sides = <String, IVec3>{};
    for (final b in blocks.types) {
      final f = b.facing;
      if (f == null || f.north == null) continue;
      sides[f.north!] = const IVec3(0, 0, -1);
      sides[f.east!] = const IVec3(1, 0, 0);
      sides[f.south!] = const IVec3(0, 0, 1);
      sides[f.west!] = const IVec3(-1, 0, 0);
    }
    final out = <int, IVec3>{};
    for (final e in s.pistons.entries) {
      final side = sides[e.key];
      if (side == null) throw ArgumentError('piston ${e.key} is no variant of a Facing.compass: it faces nowhere');
      out[blocks.indexOf(e.key)] = side;
      out[blocks.indexOf(e.value)] = side;
    }
    return out;
  }

  /// The circuits of the dimension streaming; null when the spec declares
  /// none, or on a client (the host runs them). Each dimension keeps its own.
  SignalNetwork? get signals {
    final rules = _signals;
    return rules == null || !authority
        ? null
        : _networks.putIfAbsent(world.dimension, () => SignalNetwork(world, rules));
  }

  /// The use action on [cell]: a lever flips, a button presses. False when
  /// the block is neither, or the spec declares no circuits. A client writes
  /// the flip as an edit of its own, which the host checks like any other and
  /// its circuits answer.
  bool useSignal(IVec3 cell) {
    final net = signals;
    if (net != null) return net.use(cell);
    final to = _signals?.usedInto(world.getBlock(cell));
    return to != null && world.setBlock(cell, to);
  }

  SignalRules? _signals;
  final Map<int, SignalNetwork> _networks = {};

  Set<int> _plates = const {};

  /// A game with a scene and worker isolates; await it before the first
  /// [frame]. The static resources of flutter_scene and the terrain shader
  /// must be loaded first (`VoxelGameWidget` does both).
  ///
  /// With [save] the world is the saved one: its seed, its edits, its clock
  /// and its player. With [settings] the player's own ([GameSettings.of] the
  /// spec when null). [info] is the slot's ([worldInfo]); [options] those of
  /// a game in no slot ([VoxelGame.options]). [progress], when given, hears
  /// which step of starting runs now ([LoadProgress]), for a loading screen.
  static Future<VoxelGame> start(
    VoxelGameSpec spec, {
    SavedWorld? save,
    GameSettings? settings,
    bool authority = true,
    WorldInfo? info,
    Map<String, String>? options,
    LoadProgress? progress,
  }) async {
    progress?.report('Building the blocks and terrain');
    final blocks = spec.buildBlocks();
    final chosen = settings ?? GameSettings.of(spec);
    final world = GameWorld(
      blocks,
      spec.dimensionWorlds,
      save?.seed ?? spec.seed,
      loadRadius: chosen.renderDistance,
      settleClear: GameWorld.settleClearFor(spec.player.reach),
      liquids: spec.liquids,
    );
    final game = VoxelGame._(
      spec,
      blocks,
      spec.buildItems(blocks),
      world,
      chosen,
      headless: false,
      authority: authority,
      worldInfo: info,
      options: options,
    );
    final g = game.graphics, shadows = g.shadows;
    game.scene = MeasuredScene(game.stats, paced: g.paced)
      ..antiAliasingMode = g.antiAliasing
      ..renderScale = g.renderScale;
    final shadowCfg = _shadowConfigFor(chosen.shadowQuality, shadows);
    game.sky = DayNightSky(
      game.scene!,
      shadows: shadowCfg.enabled,
      shadowCascades: shadowCfg.cascades,
      shadowResolution: shadowCfg.resolution,
      shadowDistance: shadowCfg.distance,
      sunStepDegrees: shadowCfg.sunStepDegrees,
      shadowFilter: shadowCfg.filter,
      skyIbl: chosen.pbrMaterials,
      bloom: chosen.bloom,
      autoExposure: chosen.autoExposure,
      godRays: chosen.godRays,
    );
    game.scene!.add(world.root!);
    game.starfield = Starfield(seed: spec.seed);
    game.scene!.add(game.starfield!.node);
    game.nearbyLights = NearbyBlockLights()..enabled = chosen.dynamicLights;
    game.scene!.add(game.nearbyLights!.node);
    world.setLightingParams(
      gammaBoost: chosen.brightness,
      pbrStrength: chosen.pbrMaterials ? 1.0 : 0.0,
    );
    if (spec.sky.weather != null) {
      game.scene!.add((game.weatherParticles = WeatherParticles()).node);
      game.scene!.add((game.weatherShell = PlanetWeatherShell(seed: spec.seed)).node);
    }
    game.planetProxy = PlanetProxyMesh(
      generator: world.generator,
      table: blocks.table,
      fullResRadius: (world.loadRadius * ChunkSize.sizeX).toDouble(),
      hasAtmosphere: true,
    );
    game.scene!.add(game.planetProxy!.node);
    game.chunkLod = ChunkLodLayer();
    game.scene!.add(game.chunkLod!.node);
    game.scene!.add(game.debris.node);
    game.scene!.add(game.pulses.node);
    game._begin(save);
    game.firstPerson = FirstPersonView(game);
    progress?.report('Spinning up the terrain workers');
    await world.start();
    return game;
  }

  /// A game with no renderer and no isolates: chunks are generated as they
  /// are needed, on this isolate. [loadRadius] chunks around the player: its
  /// [settings] are the given ones ([GameSettings.of] the spec when null) at
  /// that render distance. [info] is the slot's
  /// ([worldInfo]); [options] those of a game in no slot
  /// ([VoxelGame.options]).
  static Future<VoxelGame> startHeadless(
    VoxelGameSpec spec, {
    int loadRadius = 2,
    SavedWorld? save,
    GameSettings? settings,
    bool authority = true,
    WorldInfo? info,
    Map<String, String>? options,
  }) async {
    final blocks = spec.buildBlocks();
    final world = GameWorld.headless(
      blocks,
      spec.dimensionWorlds,
      save?.seed ?? spec.seed,
      loadRadius: loadRadius,
      liquids: spec.liquids,
    );
    final game = VoxelGame._(
      spec,
      blocks,
      spec.buildItems(blocks),
      world,
      (settings ?? GameSettings.of(spec)).copyWith(renderDistance: loadRadius),
      headless: true,
      authority: authority,
      worldInfo: info,
      options: options,
    );
    game._begin(save);
    await world.start();
    return game;
  }

  /// Whether this game was loaded from a [SavedWorld] rather than started fresh.
  bool get loadedFromSave => _loadedFromSave;
  bool _loadedFromSave = false;

  void _begin(SavedWorld? save) {
    _loadedFromSave = save != null;
    if (save != null) world.replaceEdits(save.editsFor(spec.dimensionIds));
    world.addListener((cell, oldId, newId) => shipRegistry.onBlockChanged(world, blocks, cell, oldId, newId));
    shipRegistry.onShipCorePlaced = (rec) {
      if (screen.value == null) {
        openScreen(ShipNameScreen(shipUuid: rec.uuid, initialName: rec.name));
      }
      notify('Ship core placed — name your ship!');
    };
    _rebuildMoon();
    player.attach(this);
    scene?.add(player.node);
    // The spawn: the game's in a new world, else the nearest dry column to the
    // origin along a spiral. A save puts the player back where it was.
    final g = world.generator;
    final declared = save == null ? spec.spawn?.call(options) : null;
    var spawn = (x: 0, z: 0);
    if (declared != null) {
      spawn = (x: declared.x, z: declared.z);
      player.yaw = declared.yaw;
    } else if (g.spec.planet case final p?) {
      // On a cubic planet, start near the -Z edge of the top face looking over
      // the drop-off so the planet's edge and adjacent face are immediately visible.
      final edgeOffset = math.max(0, p.halfBlocks - 6);
      spawn = (x: p.cx, z: p.cz - edgeOffset);
      player.yaw = 0.0;
    } else {
      for (var r = 0; r < 400; r += 8) {
        final a = r * 0.7;
        final x = (math.cos(a) * r).round(), z = (math.sin(a) * r).round();
        if (g.surfaceHeight(x, z) > spec.world.seaLevel + 1) {
          spawn = (x: x, z: z);
          break;
        }
      }
    }
    _spawnColumn = spawn;
    player.position = Vector3(spawn.x + 0.5, g.surfaceHeight(spawn.x, spawn.z).toDouble(), spawn.z + 0.5);
    if (save != null) WorldSaves.restore(this, save);
    // A load is no event: the dead player and the tamed creatures it brings back.
    _events.clear();
  }

  /// The id of the dimension the player is in (`VoxelGameSpec.dimensionIds`).
  String get dimension => spec.dimensionIds[world.dimension];

  /// The portals of the spec, in this world.
  late final Portals portals;

  /// Where the player stands between dimensions: in one, in a portal, or
  /// arriving in another.
  Travel get travelState => _travel;
  Travel _travel = const Staying();

  /// F6 linked portals: where a charged portal's crossing goes besides its
  /// spec's dimension — a column of this same world (its x and z; the player
  /// stands on that column's arrival). The game sets it from its own pairing
  /// logic (`PortalLinkSystem`); null follows `PortalSpec.to` as usual.
  IVec3? Function(IVec3 cell)? portalLink;

  /// Takes the player to [dimension]: to [at] exactly, or to the arrival of
  /// its present column there (`GameWorld.arrivalAt`), with a return portal
  /// when it went [through] a portal and none is near. The player gets off
  /// what it rides first. The items and the wild creatures of the dimension
  /// left are left behind for good; its vehicles and the creatures the save
  /// keeps (`Mob.kept`: the tamed, a mount ridden in among them, and the
  /// `MobSpec.persistent`) stay where they were left: parked
  /// ([parkedVehicles], [parkedMobs]) and put back when the player comes
  /// back, a creature with its `Mob.data`. A client's replicas of the host's
  /// are not its own to park: the host sends them again. A store's screen shuts.
  /// The player waits off the ground ([ready] false) until the world is
  /// loaded around it. Throws for the dimension the player is in, one the
  /// spec does not declare, and during another arrival.
  void travel(String dimension, {Vector3? at, PortalSpec? through}) {
    final d = spec.dimensionIds.indexOf(dimension);
    if (d < 0) throw ArgumentError.value(dimension, 'dimension', 'the spec declares no such dimension');
    if (d == world.dimension) throw ArgumentError.value(dimension, 'dimension', 'the player is there');
    if (_travel is Arriving) throw StateError('the player is arriving already');
    if (player.riding != null) player.dismount();
    final left = [for (final v in _ownVehicles) v.row];
    if (left.isNotEmpty) _parkedVehicles[this.dimension] = left;
    final kept = [for (final m in mobs.where((m) => m.kept)) m.row];
    if (kept.isNotEmpty) _parkedMobs[this.dimension] = kept;
    for (final m in mobs) {
      m.removed = true;
    }
    for (final e in entities) {
      if (e is! RemotePlayer) e.removed = true;
    }
    _prune();
    if (_screen.value is StorageScreen) closeScreen();
    final from = player.position;
    final x = (at?.x ?? from.x).floor(), z = (at?.z ?? from.z).floor();
    raise(Travelled(this.dimension, dimension, through: through));
    world.switchDimension(d);
    restoreVehicles(dimension, _parkedVehicles.remove(dimension) ?? const []);
    restoreMobs(dimension, _parkedMobs.remove(dimension) ?? const []);
    player.hold(at ?? Vector3(x + 0.5, world.generator.surfaceHeight(x, z).toDouble(), z + 0.5));
    _travel = Arriving(dimension, x, z, exactly: at?.clone(), portal: through);
    _everFilled = false;
  }

  /// The vehicles left in the dimensions the player is not in, by dimension
  /// id: each one's save row (`Vehicle.row`), put back in the world when the
  /// player comes back ([travel]).
  Map<String, List<Map<String, Object?>>> get parkedVehicles => Map.unmodifiable(_parkedVehicles);
  final Map<String, List<Map<String, Object?>>> _parkedVehicles = {};

  /// Every vehicle's save row by dimension id: the vehicles in the world, in
  /// the player's dimension, and the parked ones of the others; a client's
  /// replicas of the host's are not among them.
  Map<String, List<Map<String, Object?>>> get vehicleRows => {
    ..._parkedVehicles,
    dimension: [for (final v in _ownVehicles) v.row],
  };

  /// The kept creatures (`Mob.kept`) left in the dimensions the player is
  /// not in, by dimension id: each one's save row (`Mob.row`), put back in
  /// the world when the player comes back ([travel]).
  Map<String, List<Map<String, Object?>>> get parkedMobs => Map.unmodifiable(_parkedMobs);
  final Map<String, List<Map<String, Object?>>> _parkedMobs = {};

  /// Every kept creature's save row (`Mob.row`) by dimension id: those in
  /// the world, in the player's dimension, and the parked ones of the
  /// others.
  Map<String, List<Map<String, Object?>>> get mobRows => {
    ..._parkedMobs,
    dimension: [for (final m in mobs.where((m) => m.kept)) m.row],
  };

  /// Puts back [dimension]'s kept creatures from their save [rows]
  /// (`Mob.row`, read back by [mobFrom]): in the world when the player is
  /// there, else parked for when it comes. Throws for a dimension the spec
  /// does not declare, and for a mob it does not.
  void restoreMobs(String dimension, List<Map<String, Object?>> rows) {
    if (!spec.dimensionIds.contains(dimension)) {
      throw ArgumentError.value(dimension, 'dimension', 'the spec declares no such dimension');
    }
    if (dimension != this.dimension) {
      if (rows.isNotEmpty) _parkedMobs[dimension] = [..._parkedMobs[dimension] ?? const [], ...rows];
      return;
    }
    rows.forEach(mobFrom);
  }

  /// A creature made here from its [row] (`Mob.row`): what a load and a trip
  /// back are made from. A tamed one is the player's. Throws for a mob the
  /// spec does not declare.
  Mob mobFrom(Map<String, Object?> row) {
    Vector3 v(Object? o) {
      final l = [for (final e in o! as List<Object?>) (e! as num).toDouble()];
      return Vector3(l[0], l[1], l[2]);
    }

    final mob = spawnMob(row['id']! as String, v(row['pos']))
      ..facing = (row['yaw']! as num).toDouble()
      ..home = v(row['home']);
    final level = (row['level']! as num).toInt();
    if (level != 1) mob.growTo(level);
    mob.hp = (row['hp']! as num).toDouble();
    if (row['tamed']! as bool) mob.tame(player);
    mob.boss = row['boss']! as bool;
    if (row['shorn'] case final num left) mob.shornLeft = left.toDouble();
    mob.data.addAll(row['data']! as Map<String, Object?>);
    return mob;
  }

  Iterable<Vehicle> get _ownVehicles => vehicles.where((v) => !v.replica);

  /// Puts back [dimension]'s vehicles from their save [rows] (`Vehicle.row`,
  /// read back by `Vehicle.restoreRow`): in the world when the player is
  /// there, else parked for when it comes.
  /// Throws for a dimension the spec does not declare, and for an item no
  /// vehicle is.
  void restoreVehicles(String dimension, List<Map<String, Object?>> rows) {
    if (!spec.dimensionIds.contains(dimension)) {
      throw ArgumentError.value(dimension, 'dimension', 'the spec declares no such dimension');
    }
    if (dimension != this.dimension) {
      if (rows.isNotEmpty) _parkedVehicles[dimension] = [..._parkedVehicles[dimension] ?? const [], ...rows];
      return;
    }
    rows.forEach(vehicleFrom);
  }

  /// Stands the arriving player on the ground once the chunks around its
  /// column are loaded, building the return portal it may need.
  void _arrive(Arriving a) {
    final here = ChunkStreamer.chunkOfXZ(a.x, a.z);
    // A cubic column spans many cubes: wait for every cube the arrival can
    // touch — the standable band around this column's ground and the pocket
    // it carves above the sea — or arrival trusts cells that have not
    // generated yet. The whole column from bedrock would do, but the player
    // floats at the surface while arriving and the stream window follows:
    // layers far below can be out of reach until after this returns.
    final spec = world.generator.spec;
    final sh = world.generator.surfaceHeight(a.x, a.z);
    final pocket = math.max(sh, spec.seaLevel + 1).clamp(1, ChunkSize.legacyWorldHeight - 3);
    final loCell = math.min(sh - ChunkSize.sizeY, pocket - 1);
    final hiCell = math.max(sh + ChunkSize.sizeY - 1, pocket + 1);
    for (final o in ChunkStreamer.ring) {
      for (var cy = ChunkSize.chunkCoord(loCell); cy <= ChunkSize.chunkCoord(hiCell); cy++) {
        if (!world.isLoaded(IVec3((here.x + o.x) * ChunkSize.sizeX, cy * ChunkSize.sizeY, (here.z + o.z) * ChunkSize.sizeZ))) return;
      }
    }
    final at = a.exactly;
    if (at != null) {
      player.placeAt(at);
    } else {
      final feet = world.arrivalAt(a.x, a.z);
      player.placeAt(Vector3(feet.x + 0.5, feet.y.toDouble(), feet.z + 0.5));
      final portal = a.portal;
      if (portal != null && portals.nearest(portal, feet, portal.search) == null) {
        portals.build(portal, feet - const IVec3(0, 0, 2), world.generator.spec.stone);
      }
    }
    _travel = const Lingering();
  }

  /// One step of the portal underfoot: standing in one long enough takes
  /// the player to its other end.
  void _portalStep(double dt) {
    final feet = IVec3.floor(player.position + Vector3(0, 0.3, 0));
    final under = player.isDead ? null : portals.at(feet);
    final to = under?.otherEnd(dimension);
    switch (_travel) {
      case Arriving():
        return;
      case Lingering():
        if (under == null) _travel = const Staying();
      case Staying():
        if (under != null && to != null) _travel = Charging(under, 0.0);
      case Charging(:final portal, :final seconds):
        if (under != portal || to == null) {
          _travel = const Staying();
        } else if (seconds + dt < portal.seconds) {
          _travel = Charging(portal, seconds + dt);
        } else {
          // A linked pair in this same world takes the player column to
          // column; only when no link is set does it cross dimensions.
          final link = portalLink?.call(feet);
          if (link != null) {
            _travel = Arriving(dimension, link.x, link.z);
          } else {
            travel(to, through: portal);
          }
        }
    }
  }

  /// Hosts this game on [port] (0 picks a free one): other games join it with
  /// [joinGame]. Returns the session; its host's `port` is the one bound.
  Future<HostSession> host({int port = 7777}) async {
    final s = HostSession(this, await NetHost.bind(port: port));
    session = s;
    return s;
  }

  /// Joins the game hosted at [address]:[port]: its world (generated as the
  /// host's options make it, `VoxelGameSpec.worldWith`), its players, its
  /// mobs, seen with this player's [settings], played with the [options]
  /// picked in the join form (its player `VoxelGameSpec.playerWith` them).
  /// [headless] for a test or a bot.
  static Future<VoxelGame> joinGame(
    VoxelGameSpec spec,
    String address, {
    int port = 7777,
    GameSettings? settings,
    Map<String, String> options = const {},
    bool headless = false,
  }) async {
    final hello = await joinHost(address, port: port);
    final played = spec.copyWith(player: spec.playerWith(options), world: spec.worldWith(hello.options));
    final game = headless
        ? await startHeadless(played, save: hello.world, authority: false, options: options)
        : await start(played, save: hello.world, settings: settings, authority: false, options: options);
    game.player.restore(hello.spawn, hello.spawn);
    game.session = ClientSession(
      game,
      hello.connection,
      hello.peer,
      drops: hello.drops,
      vehicles: hello.vehicles,
      weather: hello.weather,
    );
    return game;
  }

  /// The network side of the game, or null for a game of one.
  GameSession? session;

  /// Whether this game decides (a lone game, or the host); a client follows.
  final bool authority;

  int _nextNetId = 1;

  /// What was declared.
  final VoxelGameSpec spec;

  /// The world's slot as it was when this game started: its name, its mode,
  /// its options (`WorldInfo.options`, chosen in the new-world form); null
  /// for a game in no slot (one made from code, a test's, a joined one).
  final WorldInfo? worldInfo;

  /// The game's own choices this game plays with, by option id
  /// (`WorldOption`): its [worldInfo]'s, or a joined game's from the join
  /// form; empty for none. Its player is `VoxelGameSpec.playerWith` them.
  final Map<String, String> options;

  static Map<String, String> _optionsOf(WorldInfo? info, Map<String, String>? options) {
    if (info != null && options != null) throw ArgumentError('a world\'s options are its info\'s');
    return info?.options ?? options ?? const {};
  }

  /// The game's own systems, made for this game by `VoxelGameSpec.systems`,
  /// in its order.
  final List<GameSystem> systems;

  /// The one system of type [T] among [systems]: what a screen or a HUD of
  /// the game's reads its state from. Throws when there is none or more than
  /// one.
  T system<T extends GameSystem>() => systems.whereType<T>().single;

  /// Raises [event]: every system hears it (`GameSystem.onEvent`) at the
  /// systems' next turn of a step, this step's when raised before it. The
  /// kit raises its own; a game's code raises one for what it does in the
  /// kit's place (a craft on a screen of its own).
  void raise(GameEvent event) => _events.add(event);
  final List<GameEvent> _events = [];

  /// The blocks, air first.
  final BlockRegistry<BlockType> blocks;

  /// The items: one per holdable block, plus the spec's.
  final ItemRegistry<ItemType> items;

  /// What item [id] looks like: the one model every item of its look shares,
  /// drawn in the hand, held by a body, lying on the ground and in a slot.
  ItemModel itemModel(String id) => _itemModels[id] ??= ItemModel.of(items[id], blocks, items);
  final Map<String, ItemModel> _itemModels = {};

  /// The world.
  final GameWorld world;

  /// Whether there is no scene and no visuals.
  final bool headless;

  /// The scene; null headless.
  GpuPacedScene? scene;

  /// The sky, sun and fog; null headless.
  DayNightSky? sky;

  /// Night & deep-space procedural starfield; null headless.
  Starfield? starfield;

  /// Pooled real-time point lights placed on the nearest emitting blocks; null headless.
  NearbyBlockLights? nearbyLights;

  /// The rain, storms and snow (`SkySpec.weather`): always clear when the
  /// spec declares none.
  final Weather weather;

  /// The rain and snow falling around the player; null headless or with no
  /// weather declared.
  WeatherParticles? weatherParticles;

  /// The giant cubic weather/cloud shell 1000 blocks above a cubic planet's
  /// surface; null headless or with no weather declared.
  PlanetWeatherShell? weatherShell;

  /// Planet-level (`LOD 3`) and Solar-System-level (`LOD 4`) proxy mesh for
  /// cubic planets; null headless.
  PlanetProxyMesh? planetProxy;

  /// Chunk-level `LOD 1` (2×) and `LOD 2` (4×) proxy rings around the full-res
  /// streaming window; null headless.
  ChunkLodLayer? chunkLod;

  /// Tracks block-to-ship UUIDs and docked custom ships built on scaffolds.
  final ShipRegistry shipRegistry = ShipRegistry();

  /// All launched custom block-built spacecraft currently in the world.
  Iterable<CustomShip> get customShips => entities.whereType<CustomShip>();

  /// True while the player's eye position is in outer-space / lunar vacuum.
  bool playerInVacuum = false;

  /// True while the player's eye position is inside a sealed pressurized cabin.
  bool playerInPressurizedCabin = false;

  /// Current ambient air pressure at the player (`101.3` kPa breathable, `0.0` kPa vacuum).
  double cabinPressureKpa = 101.3;

  /// True when the player is actively suffocating in vacuum / depressurized hull.
  bool playerSuffocating = false;

  /// The flying [CustomShip] whose cabin currently encloses the player, if any.
  CustomShip? playerCabinShip;

  /// Renames a docked or launched custom ship identified by [uuid].
  void renameShip(String uuid, String newName) {
    final trimmed = newName.trim();
    if (trimmed.isEmpty) return;
    shipRegistry.renameDocked(uuid, trimmed);
    for (final s in customShips) {
      if (s.uuid == uuid) {
        s.name = trimmed;
      }
    }
    notify('Named ship "$trimmed"');
  }

  /// Detaches docked ship [uuid] off its scaffolds into a live walkable
  /// [CustomShip] entity and returns it (or null if not found).
  CustomShip? launchDockedShip(String uuid) {
    final detached = shipRegistry.detachShip(world, uuid);
    if (detached == null) return null;
    final origin = Vector3(
      detached.origin.x.toDouble(),
      detached.origin.y.toDouble(),
      detached.origin.z.toDouble(),
    );
    final ship = CustomShip(
      uuid: detached.record.uuid,
      name: detached.record.name,
      origin: origin,
      blocks: detached.localBlocks,
    );
    add(ship);
    notify('Launched "${ship.name}" (${ship.blocks.length} blocks)');
    return ship;
  }

  /// Computes a C¹-continuous lighting normal across cubic planet face edges
  /// and corners so ambient & sky light transition gradually as the player
  /// approaches any face edge (pole <-> standard equatorial faces) instead of
  /// snapping at the edge line.
  static Vector3 smoothPlanetLightingUp(
    Vector3 pos, {
    required Vector3 center,
    required double halfBlocks,
  }) {
    final rx = pos.x - center.x;
    final ry = pos.y - center.y;
    final rz = pos.z - center.z;
    final ax = rx.abs();
    final ay = ry.abs();
    final az = rz.abs();
    final dom = math.max(ax, math.max(ay, az));
    if (dom < 1e-4) return Vector3(0.0, 1.0, 0.0);
    final band = math.max(18.0, halfBlocks * 0.38);
    double smooth(double v) {
      final t = ((v - (dom - band)) / band).clamp(0.0, 1.0);
      return t * t * (3.0 - 2.0 * t);
    }

    final wx = smooth(ax);
    final wy = smooth(ay);
    final wz = smooth(az);
    final n = Vector3(
      rx >= 0.0 ? wx : -wx,
      ry >= 0.0 ? wy : -wy,
      rz >= 0.0 ? wz : -wz,
    );
    if (n.length2 < 1e-8) return Vector3(0.0, 1.0, 0.0);
    return n..normalize();
  }

  double _suffocateAccum = 0.0;

  void _tickAtmosphere(double dt) {
    final planet = world.generator.spec.planet;
    if (planet == null || dimensionSky != null) {
      playerInVacuum = false;
      playerInPressurizedCabin = false;
      cabinPressureKpa = 101.3;
      playerSuffocating = false;
      playerCabinShip = null;
      _suffocateAccum = 0.0;
      return;
    }
    final eye = player.eyePosition;
    final cheb = math.max(
      (eye.x - planet.cx).abs(),
      math.max((eye.y - planet.cy).abs(), (eye.z - planet.cz).abs()),
    );
    final earthAlt = math.max(0.0, cheb - planet.halfBlocks);
    final onMoon = (moon?.surfaceDistance(eye) ?? double.infinity) < 350.0;
    final outsideVacuum = onMoon || earthAlt > 110.0;

    CustomShip? enclosing;
    var insidePressurized = player.riding is Spaceship;
    if (!insidePressurized && player.riding is CustomShip) {
      final cs = player.riding! as CustomShip;
      enclosing = cs;
      insidePressurized = cs.isWorldPointPressurized(cs.seat()) || cs.isWorldPointPressurized(eye);
    }
    if (!insidePressurized) {
      for (final s in customShips) {
        if (s.containsWorldPoint(eye, margin: 1.5)) {
          enclosing = s;
          if (s.isWorldPointPressurized(eye)) {
            insidePressurized = true;
            break;
          }
        }
      }
    }
    if (!insidePressurized && shipRegistry.dockedShips.isNotEmpty) {
      final eyeCell = IVec3(eye.x.floor(), eye.y.floor(), eye.z.floor());
      for (final rec in shipRegistry.dockedShips) {
        final dx = (eyeCell.x - rec.coreCell.x).abs();
        final dy = (eyeCell.y - rec.coreCell.y).abs();
        final dz = (eyeCell.z - rec.coreCell.z).abs();
        if (dx <= 24 && dy <= 24 && dz <= 24) {
          final cells = shipRegistry.pressurizedCellsForDocked(world, blocks, rec.uuid);
          if (cells.contains(eyeCell)) {
            insidePressurized = true;
            break;
          }
        }
      }
    }

    playerCabinShip = enclosing;
    playerInVacuum = outsideVacuum;
    playerInPressurizedCabin = insidePressurized;
    cabinPressureKpa = (!outsideVacuum || insidePressurized) ? 101.3 : 0.0;
    final wasSuffocating = playerSuffocating;
    // Creative mode is immune to vacuum suffocation and vacuum warnings.
    playerSuffocating = !player.spec.creative && outsideVacuum && !insidePressurized;

    if (playerSuffocating) {
      if (!wasSuffocating) {
        notify('VACUUM! Cabin depressurized — suffocating!');
        _suffocateAccum = 0.5; // instant first gasp tick
      }
      _suffocateAccum += dt;
      if (_suffocateAccum >= 0.5) {
        _suffocateAccum -= 0.5;
        player.suffocate(1.0); // 2.0 HP/s immediate suffocation damage
      }
    } else {
      _suffocateAccum = 0.0;
    }
  }

  /// Orbital ephemeris for the star system on the canonical XZ stellar plane;
  /// null in non-planet worlds.
  StarSystem? starSystem;

  /// The cubic Moon orbiting the home planet on the stellar plane (cratered
  /// lunar regolith, 0.35g lunar gravity, solid landing surface); null in
  /// non-planet worlds.
  MoonBody? moon;

  /// An outer rust-red cubic planet ("Mars") orbiting the star system's Sun on
  /// the stellar plane; null in non-planet worlds.
  MarsBody? mars;

  /// An inner sapphire ocean-covered cubic planet ([PlanetType.waterWorld])
  /// orbiting the star system's Sun on the stellar plane; null in non-planet worlds.
  WaterWorldBody? waterWorld;

  /// The glowing cubic Sun sitting at the center of the star system on the
  /// canonical stellar plane (`y = planet.cy`, normal [StarSystemSun.stellarUp]).
  StarSystemSun? sunBody;

  Object? _lastLodGenerator;

  void _rebuildMoon() {
    final oldNode = moon?.node;
    if (oldNode != null) scene?.remove(oldNode);
    moon?.dispose();
    final oldMars = mars?.node;
    if (oldMars != null) scene?.remove(oldMars);
    final oldWater = waterWorld?.node;
    if (oldWater != null) scene?.remove(oldWater);
    final oldSun = sunBody?.node;
    if (oldSun != null) scene?.remove(oldSun);
    final p = world.generator.spec.planet;
    if (p == null) {
      starSystem = null;
      moon = null;
      mars = null;
      waterWorld = null;
      sunBody = null;
      return;
    }
    final sys = StarSystem(daySeconds: spec.sky.dayLength);
    starSystem = sys;
    final earthCenter = Vector3(p.cx.toDouble(), p.cy.toDouble(), p.cz.toDouble());
    moon = MoonBody.forPlanet(
      planet: p,
      baseSpec: world.generator.spec,
      blockIds: blocks.ids,
      table: blocks.table,
      seed: world.generator.seed,
      headless: headless,
      initialCenter: sys.relativePosition('moon', anchorOrigin: earthCenter),
    );
    final newNode = moon?.node;
    if (newNode != null) scene?.add(newNode);
    mars = MarsBody.forSystem(
      baseSpec: world.generator.spec,
      blockIds: blocks.ids,
      table: blocks.table,
      seed: world.generator.seed,
      headless: headless,
      initialCenter: sys.relativePosition('mars', anchorOrigin: earthCenter),
    );
    final marsNode = mars?.node;
    if (marsNode != null) scene?.add(marsNode);
    waterWorld = WaterWorldBody.forSystem(
      baseSpec: world.generator.spec,
      blockIds: blocks.ids,
      table: blocks.table,
      seed: world.generator.seed,
      headless: headless,
      initialCenter: sys.relativePosition('water_world', anchorOrigin: earthCenter),
    );
    final waterNode = waterWorld?.node;
    if (waterNode != null) scene?.add(waterNode);
    if (!headless) {
      sunBody = StarSystemSun(
        center: sys.relativePosition('sun', anchorOrigin: earthCenter),
        halfExtent: 190.0,
      );
      scene?.add(sunBody!.node);
    } else {
      sunBody = null;
    }
  }

  /// The player's controls. A widget feeds it; code can [InputMap.hold].
  final InputMap<VoxelAction> input;

  /// The game's own actions (`VoxelGameSpec.actions`), fed by the same keys
  /// and pad as [input] and by their touch buttons; a `GameSystem` reads them
  /// in the step, while [gameplay].
  late final GameActions actions;

  /// Crafting.
  final RecipeBook recipes;

  /// How long blocks take to break.
  MiningRules get mining => spec.mining;

  /// The game's own random numbers, seeded by the world seed.
  final math.Random random;

  /// The path policy of every walking creature: lava is never entered.
  late final PathCosts pathCosts;

  /// A* searches this step may still run: [Mob.searchesPerStep] at its start.
  /// A mob whose plan is due when none is left plans on a later step.
  int searchesLeft = 0;

  /// The player.
  late final PlayerEntity player;

  /// Natural spawning.
  late final MobSpawner spawner;

  /// What blocks do on their own: fall, drop off what held them, grow. It
  /// listens to the world, and grows the crops, only where this game is the
  /// [authority].
  late final BlockRules blockRules;

  /// The rails among the blocks, what carries a minecart: they lay
  /// themselves, turning to meet one another, only where this game is the
  /// [authority].
  late final Rails rails;

  /// The living creatures.
  final List<Mob> mobs = [];

  /// Everything else that moves: items on the ground, projectiles, vehicles.
  final List<GameEntity> entities = [];

  /// The vehicles in the world (in [entities]).
  Iterable<Vehicle> get vehicles => entities.whereType<Vehicle>().where((v) => !v.removed);

  /// The vehicle [item] puts down (`VoxelGameSpec.vehicles`), or null for an
  /// item that is none.
  VehicleSpec? vehicleFor(String item) => _vehicleSpecs[item];
  late final Map<String, VehicleSpec> _vehicleSpecs = {for (final v in spec.vehicles) v.item: v};

  /// Puts a vehicle of [item]'s down at [at], pointing [facing] (radians, as
  /// `PlayerEntity.yaw`); a minecart on the rail at [at], heading for its end
  /// nearest [facing]. On a client where the host is, the host puts it down
  /// (`GameSession.handOffVehicle`), and this returns null: the host's
  /// vehicle comes back as a replica. Anywhere else it is put down here and
  /// returned. Throws for an item that is no vehicle.
  Vehicle? placeVehicle(String item, Vector3 at, {double facing = 0.0}) {
    final v = _vehicleSpec(item);
    if (session?.handOffVehicle(item, at, facing) ?? false) return null;
    return _makeVehicle(v, at, facing);
  }

  /// A vehicle made here from its [row] (`Vehicle.row`, read back by
  /// `Vehicle.restoreRow`): what a load, a trip back and a client's replica
  /// of the host's are made from. Throws for an item that is no vehicle.
  Vehicle vehicleFrom(Map<String, Object?> row) {
    final p = [for (final e in row['pos']! as List<Object?>) (e! as num).toDouble()];
    final v = _makeVehicle(
      _vehicleSpec(row['item']! as String),
      Vector3(p[0], p[1], p[2]),
      (row['yaw']! as num).toDouble(),
    );
    v.restoreRow(row);
    return v;
  }

  VehicleSpec _vehicleSpec(String item) =>
      vehicleFor(item) ?? (throw ArgumentError.value(item, 'item', 'no vehicle is put down with it'));

  Vehicle _makeVehicle(VehicleSpec v, Vector3 at, double facing) => add(switch (v) {
    BoatSpec() => Boat(v, at, facing: facing),
    CartSpec() => Minecart(v, at, facing: facing),
    SpaceshipSpec() => Spaceship(v, at, facing: facing),
  });

  /// The camera's rig.
  final ViewCamera view = ViewCamera();

  /// The hand and the mining crack; null headless.
  FirstPersonView? firstPerson;

  /// What plays the sounds: silent until the widget opens the audio device.
  SoundPlayer sounds = SilentSounds();

  final Map<int, String> _families = {};

  /// The material family block [id] sounds like (see `SoundSpec`).
  String soundFamily(int id) => _families.putIfAbsent(id, () {
    final t = blocks[id];
    for (final tag in t.tags) {
      if (tag.startsWith('sound:')) return tag.substring(6);
    }
    if (t.isLiquid) return SoundFamily.liquid;
    if (t.tool == 'axe') return SoundFamily.wood;
    if (t.tool == 'shovel') return SoundFamily.earth;
    if (t.shape == BlockShape.cross || t.shape == BlockShape.flower || (!t.solid && t.tool == null)) {
      return SoundFamily.plant;
    }
    if (t.solid && t.alpha < 1.0) return SoundFamily.glass;
    if (!t.opaque && t.solid && t.tool == null) return SoundFamily.plant;
    return SoundFamily.stone;
  });

  final Map<int, String> _steps = {};

  /// The sound block [id] makes when walked on: `step_<kind>` for a block
  /// tagged `step:<kind>`, else `step_<family>` ([soundFamily]).
  String stepSound(int id) =>
      _steps.putIfAbsent(id, () => 'step_${SoundSpec.stepKindOf(blocks[id]) ?? soundFamily(id)}');

  /// Plays [name] as heard from [at] by the player: quieter with distance,
  /// nothing past 32 m; at the player when [at] is null. All of it under the
  /// player's [GameSettings.volume], and nothing at 0.
  void playSound(String name, {Vector3? at, double volumeDb = 0.0, double pitch = 1.0}) {
    final volume = settings.value.volume;
    if (!spec.sounds.enabled || volume == 0.0) return;
    var db = volumeDb + 20.0 * math.log(volume) / math.ln10;
    if (at != null) {
      final d = at.distanceTo(player.eyePosition);
      if (d > 32.0) return;
      if (d > 3.0) db -= 20.0 * math.log(d / 3.0) / math.ln10;
    }
    sounds.play(name, volumeDb: db, pitch: pitch);
  }

  final FixedStepLoop _loop = FixedStepLoop();
  ({int x, int z}) _spawnColumn = (x: 0, z: 0);

  /// Seconds of game time.
  double time = 0.0;

  /// 0 midnight, 0.25 sunrise, 0.5 noon, 0.75 sunset.
  double timeOfDay;

  /// Whether the player reads the controls (false while a menu is open).
  bool gameplay = true;

  /// Play without the mouse captured: a demo, a bot or a scripted run driving
  /// [input] from code. The widget otherwise pauses the controls until a click
  /// captures the pointer.
  bool playWithoutCapture = false;

  /// The screen open over the world, or null while the player plays: one
  /// [GameScreen] at a time, changed only by [openScreen], [closeScreen],
  /// [respawn] and the player's death. The widget shows it; the world keeps
  /// stepping behind it.
  ValueListenable<GameScreen?> get screen => _screen;
  final ValueNotifier<GameScreen?> _screen = ValueNotifier(null);

  /// Opens [next] over the world, in place of the screen open. Throws for a
  /// [DeathScreen] (the player's death opens it), over one (only [respawn]
  /// leaves it), for a [BagScreen] at a block no recipe names, a
  /// [StorageScreen] on a client away from the host ([storesHere]) or at a
  /// block that stores nothing, and a [DeclaredScreen] the spec does not
  /// declare.
  void openScreen(GameScreen next) {
    if (_screen.value is DeathScreen) throw StateError('the dead leave the death screen only by a respawn');
    switch (next) {
      case DeathScreen():
        throw ArgumentError.value(next, 'next', 'only the player\'s death opens the death screen');
      case BagScreen(:final station) when station.isNotEmpty && !stations.contains(station):
        throw ArgumentError.value(station, 'station', 'no recipe is crafted there');
      case StorageScreen() when !storesHere:
        throw StateError('a client opens no store where the host is not: the host keeps them');
      case StorageScreen(:final cell) when blocks[world.getBlock(cell)].storage == null:
        throw ArgumentError.value(cell, 'cell', 'no store there: ${world.blockNameAt(cell)}');
      case DeclaredScreen(:final id) when !spec.screens.containsKey(id):
        throw ArgumentError.value(id, 'id', 'the spec declares no such screen');
      case BagScreen() || StorageScreen() || PauseScreen() || SettingsScreen() || DeclaredScreen() || ShipNameScreen():
        _screen.value = next;
        raise(ScreenOpened(next));
    }
  }

  /// Closes the screen open. Throws when none is, and over the [DeathScreen],
  /// which only [respawn] leaves.
  void closeScreen() {
    final open = _screen.value;
    if (open == null) throw StateError('no screen is open');
    if (open is DeathScreen) throw StateError('the dead leave the death screen only by a respawn');
    _screen.value = null;
  }

  /// Whether the dead player may stand up again: dead for at least
  /// `PlayerSpec.respawnDelay`.
  bool get canRespawn => player.isDead && player.deadSeconds >= spec.player.respawnDelay;

  /// Stands the dead player up at its spawn, and closes the [DeathScreen].
  /// Throws before [canRespawn].
  void respawn() {
    if (!canRespawn) throw StateError('the player cannot stand up yet');
    player.respawn();
    _screen.value = null;
    // The spawn is in the main world.
    if (world.dimension != 0) travel(VoxelGameSpec.mainDimension, at: player.spawnPoint);
  }

  /// The store open beside the bag ([StorageScreen]), or null. On a client
  /// it is the host's store as the client sees it (`GameSession.storeAt`).
  Inventory? get openStorage => switch (_screen.value) {
    StorageScreen(:final cell) => session?.storeAt(cell) ?? blockRules.storeAt(cell),
    _ => null,
  };

  /// Whether the player opens the stores where it is: on the authority, and
  /// on a client in the host's dimension (the host keeps the stores and
  /// steps no dimension but its own).
  bool get storesHere => authority || session!.hostHere;

  /// The music's track where the player stands, by name
  /// (`MusicSpec.tracks`), picked once a second; null for silence, with no
  /// music or sound, and before the player first stands in the world.
  /// `VoxelGameWidget` plays it, and a track's title is told on a change.
  ValueListenable<String?> get musicTrack => _musicTrack;
  final ValueNotifier<String?> _musicTrack = ValueNotifier(null);
  double _musicIn = 0.0;

  void _pickMusic(double dt) {
    final music = spec.sounds.music;
    if (music == null || !spec.sounds.enabled) return;
    _musicIn -= dt;
    if (_musicIn > 0.0) return;
    _musicIn = 1.0;
    final p = player.position;
    final cell = IVec3.floor(p);
    final track = music.trackAt(
      dimension: dimension,
      biome: world.generator.biomeAt(cell.x, cell.z).name,
      underground: p.y < world.groundHeight(cell.x, cell.z) - 6 && world.lightAt(cell).sky < 4,
      night: daylight <= 0.3,
    );
    if (track == _musicTrack.value) return;
    _musicTrack.value = track;
    final title = track == null ? null : music.tracks[track]!.title;
    if (title != null) notify('\u266A $title');
  }

  /// What the HUD tells the player for a few seconds: [notify]'s feed and
  /// the pickups. [frame] ages it.
  final Notices notices = Notices();

  /// Tells the player [text] for a few seconds, in the HUD's feed. Throws
  /// for empty text.
  void notify(String text) => notices.add(text);

  /// The chips off broken blocks and the embers off burning creatures, all in
  /// one particle system ([chip] throws a block's). Its node steps it every
  /// frame; headless, nothing does.
  final DebrisParticles debris = DebrisParticles();

  /// How much of its sky light the world shows this frame (the sky's, 1 at
  /// noon), for what is coloured by hand rather than lit: the [chip]s and entities.
  double _skyLight = 1.0;

  /// Current frame's sky-light multiplier (`0.0..1.0`) for entity voxel-light shading.
  double get skyLightLevel => _skyLight;

  /// Throws [count] chips of block [id]'s colour out of [cell], [speed] times
  /// as fast as a break's: as bright as the brightest light on the cell's
  /// faces (a solid block's own cell is dark), since the chips are not lit by
  /// the world.
  void chip(IVec3 cell, int id, {int count = 12, double speed = 1.0}) {
    final t = blocks[id];
    var k = 0.15;
    for (final c in [cell, cell + IVec3.up, cell + IVec3.down, for (final s in IVec3.sides) cell + s]) {
      final light = world.lightAt(c);
      k = math.max(k, math.max(light.sky / 15.0 * _skyLight, light.block / 15.0));
    }
    final at = Vector3(cell.x + 0.5, cell.y + 0.5, cell.z + 0.5);
    debris.burst(at, Vector3(t.r * k, t.g * k, t.b * k), count: count, speed: speed);
  }

  /// The flashes of colour over the world, a see-through sphere each that
  /// grows and fades ([pulse] raises one). [frame] ages them; headless, they
  /// keep their state and nothing draws.
  final PulseEffects pulses = PulseEffects();

  /// Raises a pulse of [color] (`0xRRGGBB`) at [at], growing to [radius]
  /// metres and gone in [PulseEffects.seconds]: where a blow lands or a spell
  /// goes off. Local only: a hosted session does not send it, so a game
  /// raises it on each side from what that side sees (the hit it comes with
  /// already reaches every side). Throws for a radius not above 0 or a
  /// colour outside `0..0xFFFFFF`.
  void pulse(Vector3 at, int color, double radius) => pulses.add(at, color, radius);

  /// The damage dealt to creatures, a number over each for a second: a
  /// creature's hit adds one where it is the [authority], and a replica's
  /// lost health where it is not. [frame] ages it.
  final DamageNumbers damageNumbers = DamageNumbers();

  /// What the player has set: the render distance, the turn, the field of
  /// view, the volumes, the bob, the frame rate, the weather. [applySettings]
  /// changes it.
  ValueListenable<GameSettings> get settings => _settings;
  final ValueNotifier<GameSettings> _settings;

  /// Puts [next] in force at once: the world streams to its render distance
  /// (cut back now when it is nearer), the view turns at its speed and bobs
  /// or not, the next frame's camera takes its field of view, the next sound
  /// its volume, the HUD shows the frame rate or not, the sky clears or is
  /// let turn. The music follows it
  /// where it plays (`VoxelGameWidget`), listening to [settings].
  void applySettings(GameSettings next) {
    if (next.renderDistance != world.loadRadius) world.loadRadius = next.renderDistance;
    world.maxMeshMemoryBytes = next.videoMemoryMb * 1024 * 1024;
    _applyLive(next);
    _settings.value = next;
  }

  static ({
    bool enabled,
    int cascades,
    int resolution,
    double distance,
    double sunStepDegrees,
    DirectionalShadowFilter filter,
  }) _shadowConfigFor(int quality, ShadowSpec base) {
    if (!base.enabled || quality <= 0) {
      return (
        enabled: false,
        cascades: base.cascades,
        resolution: base.resolution,
        distance: base.distance,
        sunStepDegrees: base.sunStepDegrees,
        filter: DirectionalShadowFilter.rotatedPoisson,
      );
    }
    return switch (quality) {
      1 => (
        enabled: true,
        cascades: math.min(2, base.cascades),
        resolution: math.min(1024, base.resolution),
        distance: math.min(56.0, base.distance),
        sunStepDegrees: math.max(1.5, base.sunStepDegrees),
        filter: DirectionalShadowFilter.rotatedPoisson,
      ),
      2 => (
        enabled: true,
        cascades: math.min(3, base.cascades),
        resolution: math.min(1536, base.resolution),
        distance: math.min(88.0, base.distance),
        sunStepDegrees: math.max(0.75, base.sunStepDegrees),
        filter: DirectionalShadowFilter.bilinearPcf,
      ),
      _ => (
        enabled: true,
        cascades: base.cascades,
        resolution: base.resolution,
        distance: base.distance,
        sunStepDegrees: base.sunStepDegrees,
        filter: DirectionalShadowFilter.pcss,
      ),
    };
  }

  void _applyLive(GameSettings s) {
    input.lookScale = s.lookSpeed;
    view.bob = s.viewBob;
    weather.enabled = s.weather;
    world.infiniteVisibility = s.infiniteVisibility;
    final pbr = s.pbrMaterials ? 1.0 : 0.0;
    world.setLightingParams(gammaBoost: s.brightness, pbrStrength: pbr);
    moon?.setLightingParams(gammaBoost: s.brightness, pbrStrength: pbr);
    nearbyLights?.enabled = s.dynamicLights;
    final sk = sky;
    if (sk != null) {
      final sc = _shadowConfigFor(s.shadowQuality, graphics.shadows);
      sk
        ..configureShadows(
          enabled: sc.enabled,
          cascades: sc.cascades,
          resolution: sc.resolution,
          distance: sc.distance,
          sunStepDegrees: sc.sunStepDegrees,
          filter: sc.filter,
        )
        ..configureEffects(
          skyIbl: s.pbrMaterials,
          bloom: s.bloom,
          autoExposure: s.autoExposure,
          godRays: s.godRays,
        );
    }
  }

  /// The frames drawn so far: moves once at the end of every [frame]. A HUD
  /// listens to it to check what it shows (`HudSelector`).
  ValueListenable<int> get frames => _frames;
  final ValueNotifier<int> _frames = ValueNotifier(0);

  /// Every station some recipe names.
  late final Set<String> stations = {
    for (final r in spec.recipes)
      if (r.station.isNotEmpty) r.station,
  };

  /// Whether the player stands in a loaded world yet.
  bool get ready => player.placed;

  bool _everFilled = false;

  /// Whether the player stands in the world and either the full window is idle
  /// or the immediate 360° neighborhood around the player is already meshed
  /// (so high render distances like 16 open in ~1 second instead of waiting for
  /// 35,000+ distant cubes). Latches true once initial load completes so flying
  /// into deep space never un-fills the world or flashes orbital LoD proxies.
  bool get filled {
    if (_everFilled) return true;
    if (ready && (world.isIdle || world.isNearMeshed(player.position, radius: 3))) {
      _everFilled = true;
      return true;
    }
    return false;
  }

  /// Whether the sun is below the horizon on the player's current face.
  /// A bed sleeps only then.
  bool get isNight {
    if (settings.value.alwaysDay) return false;
    final planet = world.generator.spec.planet;
    if (planet != null) {
      return SkyLook.worldSunDirection(timeOfDay).dot(player.upVec) <= 0.0;
    }
    return timeOfDay < 0.25 || timeOfDay > 0.75;
  }

  /// The clock a night slept through ends at ([timeOfDay]): just after
  /// sunrise.
  static const double morning = 0.26;

  /// Seconds every player must have slept for the night to pass.
  static const double sleepSeconds = 2.0;

  double _asleepFor = 0.0;

  /// The night passes once every player (the remote ones too) has slept
  /// [sleepSeconds] in a bed; the host's clock is every side's.
  void _passNight(double dt) {
    final all = isNight && player.sleeping && remotePlayers.every((r) => r.sleeping);
    _asleepFor = all ? _asleepFor + dt : 0.0;
    if (_asleepFor < sleepSeconds) return;
    _asleepFor = 0.0;
    timeOfDay = morning;
  }

  /// 0 at night, 1 at noon on the player's current face: how much the sky's
  /// light counts (for daylight burns and natural spawns).
  double get daylight {
    if (settings.value.alwaysDay) return 1.0;
    final planet = world.generator.spec.planet;
    final elevation = planet != null
        ? SkyLook.worldSunDirection(timeOfDay).dot(player.upVec)
        : math.sin((timeOfDay - 0.25) * math.pi * 2);
    return (elevation * 3.0 + 0.15).clamp(0.0, 1.0);
  }

  /// Advances by [dt] seconds of real time: the look, whole fixed steps, the
  /// chunk streaming, the sky and its weather; then draws every body between its last two
  /// steps, [alpha] of the way.
  ///
  /// The look is drained here, once a frame and before the steps, not by a
  /// step: the view turns at the display's rate and the steps aim with the
  /// newest yaw. It is a motion the pointer and pad only add to, with this one
  /// reader; the buttons are the step's alone (see [step]).
  ///
  /// A frame that runs no step does **not** drain the one-shot presses: a tap
  /// or a click set between two frames waits for the step that reads it. The
  /// drain used to live here, and above 60 fps — where a frame that has just
  /// spent the bank runs no step — it threw away roughly half of every
  /// player's presses before anything could see them.
  void frame(double dt) {
    _frameWatch
      ..reset()
      ..start();
    if (gameplay) player.look(input.takeLook(dt));
    final steps = _loop.advance(dt, step);
    final camEye = player.eyePosition;
    final camFwd = player.cameraForward;
    world.meshLoadLogger
      ..enabled = gameplay
      ..updateCamera(
        eyeX: camEye.x,
        eyeY: camEye.y,
        eyeZ: camEye.z,
        fwdX: camFwd.x,
        fwdY: camFwd.y,
        fwdZ: camFwd.z,
      );
    // Seamless space LoD: once the 1-draw-call orbital planet proxy is 100%
    // opaque, hide full-res voxel chunk regions & pause empty-space streaming.
    final inOrbitalProxy = filled && (planetProxy?.isOpaqueProxy ?? false);
    world.root?.visible = !inOrbitalProxy;
    chunkLod?.node.visible = !inOrbitalProxy;
    if (!inOrbitalProxy) {
      world.update(player.position);
    }
    _draw(_loop.alpha);
    _camera = view.camera(this);
    if (!inOrbitalProxy) {
      if (cullEye case final eye?) {
        // Legacy 2D column cave occlusion reads chunk y=0, which is solid rock
        // at a cubic planet's core and would falsely hide side/bottom planet faces.
        // Only run it on open-sky worlds when no live portal windows are active.
        if (world.generator.spec.planet == null && (scene?.portalWindows.isEmpty ?? true)) {
          world.cull(eye);
        }
      }
    }
    firstPerson?.update(dt);
    final s = sky;
    if (s != null) {
      final w = weather;
      final planet = world.generator.spec.planet;
      // Smoothly blend atmosphere & fog into deep space as altitude rises
      // toward the weather line (reaching full deep space at the weather shell).
      var spaceBlend = 0.0;
      if (planet != null && dimensionSky == null) {
        final eyePos = player.eyePosition;
        final cheb = math.max(
          (eyePos.x - planet.cx).abs(),
          math.max((eyePos.y - planet.cy).abs(), (eyePos.z - planet.cz).abs()),
        );
        final alt = math.max(0.0, cheb - planet.halfBlocks);
        final weatherAlt = weatherShell?.altitude ?? PlanetWeatherShell.defaultAltitude;
        final t = ((alt - 80.0) / math.max(1.0, weatherAlt - 80.0)).clamp(0.0, 1.0);
        spaceBlend = t * t * (3.0 - 2.0 * t);
      }
      final alwaysDay = settings.value.alwaysDay;
      final sys = starSystem;
      final eyePos = player.eyePosition;
      final onMoon = (moon?.gravityStrengthAt(eyePos) ?? 0.0) > 0.01;
      final earthSunDir = sys?.sunDirectionFor('earth', dayPhaseOverride: timeOfDay);
      final moonSunDir = sys?.sunDirectionFor('moon', dayPhaseOverride: timeOfDay);
      final marsSunDir = sys?.sunDirectionFor('mars');
      final waterWorldSunDir = sys?.sunDirectionFor('water_world');
      final onWaterWorld = (waterWorld?.gravityStrengthAt(eyePos) ?? 0.0) > 0.01;
      final activeSunDir = onMoon
          ? moonSunDir
          : (onWaterWorld ? waterWorldSunDir : earthSunDir);

      // Smoothly blend the lighting surface normal across planet face edges
      // (pole <-> equatorial faces) so ambient & sky light transition gradually
      // as the player approaches any edge instead of snapping when crossing.
      Vector3? lightingUp;
      if (planet != null) {
        final Vector3 bodyCenter;
        final double bodyHalf;
        if (onMoon && moon != null) {
          bodyCenter = moon!.center;
          bodyHalf = moon!.spec.halfBlocks.toDouble();
        } else if (onWaterWorld && waterWorld != null) {
          bodyCenter = waterWorld!.center;
          bodyHalf = waterWorld!.spec.halfBlocks.toDouble();
        } else {
          bodyCenter = Vector3(planet.cx.toDouble(), planet.cy.toDouble(), planet.cz.toDouble());
          bodyHalf = planet.halfBlocks.toDouble();
        }
        final smoothUp = smoothPlanetLightingUp(eyePos, center: bodyCenter, halfBlocks: bodyHalf);
        lightingUp = spaceBlend > 0.0
            ? (smoothUp * (1.0 - spaceBlend) + player.visualUp * spaceBlend).normalized()
            : smoothUp;
      }

      _skyLight = s.update(
        timeOfDay,
        fogDistance: viewDistance,
        overcast: w.overcast * (1.0 - spaceBlend),
        flash: w.flash * (1.0 - spaceBlend),
        spaceBlend: spaceBlend,
        up: lightingUp,
        alwaysDay: alwaysDay,
        showSkySunDisc: sunBody == null,
        sunDirectionOverride: alwaysDay ? null : activeSunDir,
        still: dimensionSky?.sky,
        haze: haze,
      );
      world.setSkyIntensity(_skyLight);
      var inWeatherLayer = true;
      if (planet != null) {
        final center = Vector3(planet.cx.toDouble(), planet.cy.toDouble(), planet.cz.toDouble());
        final surfaceHalf = planet.halfBlocks.toDouble();
        weatherShell?.update(
          dt,
          center: center,
          surfaceHalf: surfaceHalf,
          skyLight: math.max(_skyLight, spaceBlend * 0.85),
          overcast: w.overcast,
          flash: w.flash,
          visible: dimensionSky == null,
          sunDirection: alwaysDay ? null : earthSunDir,
          cameraPosition: _camera?.position ?? eyePos,
        );
        inWeatherLayer = !onMoon &&
            (weatherShell?.isInside(player.eyePosition, center: center, surfaceHalf: surfaceHalf) ?? true) &&
            spaceBlend < 0.5;
      } else {
        weatherShell?.node.visible = false;
      }
      weatherParticles?.update(
        player.eyePosition,
        rainShare: inWeatherLayer ? w.rainShare : 0.0,
        snowShare: inWeatherLayer ? w.snowShare : 0.0,
        up: planet != null ? player.upVec : null,
      );
      // Multi-scale LoD: rebuild proxies & Moon automatically after live
      // regeneration or dimension switches, then update planet proxy (LOD 3/4),
      // Moon proxy, Mars proxy, and chunk proxy rings (LOD 1/2).
      if (!identical(_lastLodGenerator, world.generator)) {
        _lastLodGenerator = world.generator;
        _everFilled = false;
        planetProxy?.rebuild(
          world.generator,
          world.blocks.table,
          fullResRadius: (world.loadRadius * ChunkSize.sizeX).toDouble(),
        );
        chunkLod?.clear();
        _rebuildMoon();
      }
      final eye = _camera?.position ?? player.drawnEye;
      final earthNearReady = planet != null && filled;
      final earthCenter = planet == null
          ? null
          : Vector3(planet.cx.toDouble(), planet.cy.toDouble(), planet.cz.toDouble());
      planetProxy?.update(
        dt,
        camera: eye,
        skyLight: math.max(_skyLight, spaceBlend * 0.85),
        visible: dimensionSky == null && planet != null,
        fullResReady: earthNearReady,
        sunDirection: alwaysDay ? null : earthSunDir,
      );
      // Smoothly Bayer-dither Earth's full-res LOD 0 terrain into the solid
      // orbital LOD 3 proxy over the altitude crossfade band before hiding.
      world.setLodFade((dimensionSky == null && planet != null) ? (planetProxy?.fullResFade ?? 1.0) : 1.0);
      moon?.update(
        dt,
        camera: eye,
        skyLight: _skyLight,
        visible: dimensionSky == null && planet != null,
        sunDirection: moonSunDir,
        alwaysDay: alwaysDay,
      );
      mars?.update(
        dt,
        camera: eye,
        skyLight: _skyLight,
        visible: dimensionSky == null && planet != null,
        sunDirection: marsSunDir,
        alwaysDay: alwaysDay,
      );
      waterWorld?.update(
        dt,
        camera: eye,
        skyLight: _skyLight,
        visible: dimensionSky == null && planet != null,
        sunDirection: waterWorldSunDir,
        alwaysDay: alwaysDay,
      );
      sunBody?.update(
        visible: dimensionSky == null && planet != null,
        position: (sys != null && earthCenter != null)
            ? sys.relativePosition('sun', anchorOrigin: earthCenter)
            : null,
      );
      starfield?.update(
        camera: eye,
        skyLight: _skyLight,
        spaceBlend: spaceBlend,
        overcast: w.overcast,
        visible: dimensionSky == null,
      );
      nearbyLights?.update(dt, world, player.position);
      chunkLod?.update(
        dt,
        center: ChunkStreamer.chunkOfXYZ(eye.x.floor(), eye.y.floor(), eye.z.floor()),
        loadRadius: world.loadRadius,
        generator: world.generator,
        table: world.blocks.table,
        hasFullRes: world.hasMeshAt,
        skyLight: _skyLight,
        enabled: dimensionSky == null && planet == null && !inOrbitalProxy,
      );
    }
    notices.advance(dt);
    damageNumbers.advance(dt);
    pulses.advance(dt);
    _frameWatch.stop();
    stats.addFrame(seconds: dt, simMs: _frameWatch.elapsedMicroseconds / 1000.0, steps: steps);
    _frames.value++;
  }

  final Stopwatch _frameWatch = Stopwatch();

  /// How far this frame is from the last step toward the next, 0..1: the
  /// bodies are drawn this far between their last two steps' poses.
  double get alpha => _loop.alpha;

  /// The game [time] a frame shows: a step behind the last one, [alpha] of the
  /// way to it. Between two frames it moves by the frame's `dt`, so what
  /// animates by it (the view bob, the camera's pull-out) moves every frame.
  double get drawnTime => time - _loop.step * (1.0 - _loop.alpha);

  void _draw(double alpha) {
    player.drawNode(alpha);
    for (final m in mobs) {
      m.drawNode(alpha);
    }
    for (final e in entities) {
      e.drawNode(alpha);
    }
    player.drawOutline();
  }

  void _beginStep() {
    player.beginStep();
    for (final m in mobs) {
      m.beginStep();
    }
    for (final e in entities) {
      e.beginStep();
    }
  }

  /// How the world is drawn: the spec's, or the preset of this platform.
  late final GraphicsSpec graphics =
      spec.graphics ??
      (defaultTargetPlatform == TargetPlatform.iOS || defaultTargetPlatform == TargetPlatform.android
          ? GraphicsSpec.phone
          : GraphicsSpec.desktop);

  /// Metres to the edge of the loaded chunks: where the fog is full and the
  /// camera's far plane ends, so nothing past it is drawn.
  double get viewDistance => world.loadRadius * 16.0;

  /// Draws the world at [graphics]' scale on a screen of [devicePixelRatio].
  void fitPixelRatio(double devicePixelRatio) => scene?.renderScale = graphics.sceneScale(devicePixelRatio);

  /// What the frames cost: an FPS readout, and every sample while a benchmark
  /// records.
  final FrameStats stats = FrameStats();

  /// One fixed step of [dt]: the clock and the weather, the player, the
  /// creatures, the items, the liquids, spawning, then the game's [systems]:
  /// each hears the events raised since their last turn, in order, then
  /// each ticks. Every body's pose before it is kept first, for the frames to
  /// draw from.
  void step(double dt) {
    _beginStep();
    // One arbiter for the buttons every screen shares: the step that drains
    // the one-shots is the only thing that reads them, so one press cannot
    // close a screen here and open another there.
    switch (_screen.value) {
      case null:
        if (gameplay && player.riding is! Spaceship && input.justPressed(VoxelAction.inventory)) {
          openScreen(const BagScreen());
        } else if (gameplay && input.justPressed(VoxelAction.pause)) {
          openScreen(const PauseScreen());
        } else if (gameplay) {
          for (final e in spec.screens.entries) {
            if (e.value.action case final a? when actions.justPressed(a)) {
              openScreen(DeclaredScreen(e.key));
              break;
            }
          }
        }
      case BagScreen() || StorageScreen():
        if (input.justPressed(VoxelAction.inventory) || input.justPressed(VoxelAction.pause)) closeScreen();
      case DeclaredScreen(:final id):
        final action = spec.screens[id]!.action;
        if (input.justPressed(VoxelAction.pause) || (action != null && actions.justPressed(action))) closeScreen();
      case ShipNameScreen():
        if (input.justPressed(VoxelAction.pause)) closeScreen();
      case PauseScreen():
        if (input.justPressed(VoxelAction.pause)) closeScreen();
      case SettingsScreen():
        if (input.justPressed(VoxelAction.pause)) openScreen(const PauseScreen());
      case DeathScreen():
        // Jump stands up: the respawn of a keyboard and a pad.
        if (canRespawn && input.justPressed(VoxelAction.jump)) respawn();
    }
    final trip = _travel;
    if (trip is Arriving) {
      // An arrival keeps the world going; only the player waits.
      _arrive(trip);
    } else if (!player.placed) {
      // The first stand: the world waits for the player.
      player.tryPlace(_spawnColumn.x, _spawnColumn.z);
      _endTick();
      return;
    }
    searchesLeft = Mob.searchesPerStep;
    time += dt;
    if (settings.value.alwaysDay) {
      timeOfDay = 0.5;
    } else if (spec.sky.cycle) {
      timeOfDay = (timeOfDay + dt / spec.sky.dayLength) % 1.0;
    }
    // Advance star-system orbits on the XZ stellar plane and carry bodies
    // inside the Moon's gravity well smoothly with the orbiting lunar surface.
    final sys = starSystem;
    final p = world.generator.spec.planet;
    if (sys != null && p != null) {
      sys.advance(dt);
      final earthCenter = Vector3(p.cx.toDouble(), p.cy.toDouble(), p.cz.toDouble());
      final m = moon;
      if (m != null) {
        final moonDelta = m.setCenter(sys.relativePosition('moon', anchorOrigin: earthCenter));
        if (moonDelta.length2 > 1e-12) {
          if (player.placed && player.riding == null) {
            final cw = m.orbitalCarryWeightAt(player.position);
            if (cw > 0.0) player.position.addScaled(moonDelta, cw);
          }
          for (final e in entities) {
            final cw = m.orbitalCarryWeightAt(e.position);
            if (cw > 0.0) e.position.addScaled(moonDelta, cw);
          }
          for (final mob in mobs) {
            final cw = m.orbitalCarryWeightAt(mob.position);
            if (cw > 0.0) mob.position.addScaled(moonDelta, cw);
          }
        }
      }
      mars?.setCenter(sys.relativePosition('mars', anchorOrigin: earthCenter));
      waterWorld?.setCenter(sys.relativePosition('water_world', anchorOrigin: earthCenter));
    }
    if (authority) _passNight(dt);
    weather.tick(this, dt);
    if (player.placed) {
      player.tick(this, dt, gameplay: gameplay);
      _portalStep(dt);
      _pickMusic(dt);
    }
    for (final m in List.of(mobs)) {
      m.tick(this, dt);
    }
    for (final e in List.of(entities)) {
      e.tick(this, dt);
    }
    if (player.placed && !player.isDead) {
      _tickAtmosphere(dt);
    }
    world.tickFlow(dt);
    if (authority) blockRules.tick(dt);
    final net = signals;
    if (net != null) {
      if (_plates.isNotEmpty) {
        final pressed = <IVec3>{};
        for (final b in [if (!player.isDead) player, ...mobs.where((m) => !m.isDead)]) {
          final feet = IVec3.floor(b.position + Vector3(0, 0.05, 0));
          if (_plates.contains(world.getBlock(feet))) pressed.add(feet);
        }
        net.setPressed(pressed);
      }
      net.tick(dt);
    }
    if (settings.value.noEnemies) {
      for (final m in mobs) {
        if (m.spec.isHostile) m.removed = true;
      }
    }
    spawner.tick(this, dt);
    final events = List.of(_events);
    _events.clear();
    for (final e in events) {
      for (final s in systems) {
        s.onEvent(this, e);
      }
    }
    for (final s in systems) {
      s.tick(this, dt);
    }
    // Last, so every edit of this step, whoever made it, leaves in this step.
    session?.tick(this, dt);
    _prune();
    _endTick();
  }

  void _endTick() {
    input.endTick();
    actions.endTick();
  }

  void _prune() {
    for (final m in mobs.where((m) => m.removed).toList()) {
      mobs.remove(m);
      scene?.remove(m.node);
    }
    for (final e in entities.where((e) => e.removed).toList()) {
      entities.remove(e);
      scene?.remove(e.node);
    }
  }

  /// Whether the renderer's pipelines are compiled: `VoxelGameWidget` sets it
  /// once its warm-up has drawn every render item. Until then [frame] hides no
  /// terrain, so the warm-up sees every pipeline the terrain draws with.
  bool warmedUp = false;

  /// The eye [frame] hides the terrain from that sight cannot reach: the
  /// [camera]'s, which in third person is not the player's; null before
  /// [warmedUp].
  Vector3? get cullEye => warmedUp ? camera().position : null;

  /// The camera this frame draws with: built once a [frame], after the
  /// bodies are placed, so the scene and whatever a HUD projects from the
  /// world (`Camera.worldToScreen`) see the same view. Before the first frame,
  /// the view as it stands.
  Camera camera() => _camera ??= view.camera(this);
  Camera? _camera;

  /// The liquid block the [camera] is in, or null: what the default HUD
  /// washes the screen with (`LiquidSpec.tint`). A pool's top cell holds the
  /// eye only under its drawn surface (`ChunkMesher.liquidTop`).
  BlockType? get eyeLiquid {
    final eye = camera().position;
    final cell = IVec3.floor(eye);
    final id = world.getBlock(cell);
    final t = blocks[id];
    if (!t.isLiquid) return null;
    final top = world.getBlock(cell + const IVec3(0, 1, 0)) != id;
    return top && eye.y - cell.y > ChunkMesher.liquidTop ? null : t;
  }

  /// The structure of the dimension streaming whose reach (its
  /// `Structure.radius` about its site, sideways) holds [cell], the nearest
  /// when several do; null for none.
  PlacedStructure? structureAt(IVec3 cell) {
    final g = world.generator;
    final chunk = ChunkStreamer.chunkOf(cell);
    PlacedStructure? best;
    var nearest = 1 << 30;
    for (final s in g.structuresNear(chunk.x, chunk.z)) {
      final d = math.max((s.x - cell.x).abs(), (s.z - cell.z).abs());
      if (d <= g.structureNamed(s.name).structure.radius && d < nearest) {
        best = s;
        nearest = d;
      }
    }
    return best;
  }

  /// The sky of its own of the dimension streaming (`SkySpec.dimensions`),
  /// or null for the day's.
  DimensionSky? get dimensionSky => spec.sky.dimensions[spec.dimensionIds[world.dimension]];

  /// The fog a frame draws in place of the distance fog: the haze of the
  /// liquid the camera is in ([eyeLiquid], `LiquidSpec.haze`), else the
  /// dimension's ([dimensionSky]); null for neither.
  Haze? get haze {
    final eye = eyeLiquid;
    return (eye == null ? null : liquid(eye.liquid!).haze) ?? dimensionSky?.haze;
  }

  /// How liquid [kind] flows and looks: the spec's, or its default.
  LiquidSpec liquid(String kind) => spec.liquids[kind] ?? LiquidSpec.defaultFor(kind);

  /// The nearest living boss (`Mob.boss`) to the player, or null.
  Mob? get boss {
    Mob? best;
    var bestD = double.infinity;
    for (final m in mobs) {
      if (!m.boss || m.isDead) continue;
      final d = m.position.distanceToSquared(player.position);
      if (d < bestD) {
        best = m;
        bestD = d;
      }
    }
    return best;
  }

  /// The other players of a networked game.
  Iterable<RemotePlayer> get remotePlayers => session?.players.values ?? const <RemotePlayer>[];

  /// The other players in the player's dimension.
  Iterable<RemotePlayer> get playersHere => remotePlayers.where((r) => r.dimension == world.dimension);

  /// Every living thing a projectile can hit: the players and the creatures
  /// of the dimension.
  Iterable<Target> get allTargets sync* {
    yield player;
    yield* playersHere;
    yield* mobs;
  }

  /// What a hunter looks for: the players, and the creatures named in [prey].
  Iterable<Target> targetsOf(List<String> prey) sync* {
    if (!player.isDead) yield player;
    for (final r in playersHere) {
      if (!r.isDead) yield r;
    }
    if (prey.isEmpty) return;
    for (final m in mobs) {
      if (prey.contains(m.spec.id)) yield m;
    }
  }

  /// Whether a body (the player's, a living creature's) stands in [cell]:
  /// where no solid block may go.
  bool bodyIn(IVec3 cell) {
    bool overlaps(VoxelBody b) =>
        b.position.x + b.halfWidth > cell.x &&
        b.position.x - b.halfWidth < cell.x + 1 &&
        b.position.z + b.halfWidth > cell.z &&
        b.position.z - b.halfWidth < cell.z + 1 &&
        b.position.y + b.height > cell.y &&
        b.position.y < cell.y + 1;
    return overlaps(player) || mobs.any((m) => !m.isDead && overlaps(m));
  }

  /// Adds [entity] to the world.
  T add<T extends GameEntity>(T entity) {
    if (entity is Mob) {
      if (entity.netId == 0) entity.netId = _nextNetId++;
      mobs.add(entity);
    } else {
      entities.add(entity);
    }
    entity.attached(this);
    scene?.add(entity.node);
    entity.syncNode();
    return entity;
  }

  /// A creature of the spec's mob [id] at [at].
  Mob spawnMob(String id, Vector3 at) {
    final spec = this.spec.mobs.firstWhere(
      (m) => m.id == id,
      orElse: () => throw ArgumentError.value(id, 'id', 'no such mob'),
    );
    return add(Mob(spec, at));
  }

  /// [count] of a new [item] dropped at [at], as [dropStack].
  ItemPickup? dropItem(String item, int count, Vector3 at, {Vector3? throwVelocity}) =>
      dropStack(ItemStack(item, count), at, throwVelocity: throwVelocity);

  /// [stack], as it left a slot (wear and bonus kept), dropped at [at]:
  /// thrown with [throwVelocity], or tossed up at random. On a client where
  /// the host is, the host makes it (a break, a throw, a bag's overflow, a
  /// catch's rest: one path), and this returns null; the host's drop comes
  /// back as a replica. Anywhere else the drop is made here and returned.
  ItemPickup? dropStack(ItemStack stack, Vector3 at, {Vector3? throwVelocity}) {
    if (!items.has(stack.id)) throw ArgumentError.value(stack.id, 'stack', 'no such item');
    if (stack.count <= 0) throw ArgumentError.value(stack.count, 'stack', 'an empty stack');
    final velocity = throwVelocity ?? Vector3(random.nextDouble() * 2 - 1, 3.0, random.nextDouble() * 2 - 1);
    if (session?.handOffDrop(stack, at, velocity) ?? false) return null;
    return add(ItemPickup(stack.copy(), at, throwVelocity: velocity));
  }

  /// Shoots [projectile] from [from] toward [at], by [owner], its damage
  /// multiplied by [power]: aimed over [at] by what it falls on the way
  /// there, unless [overDrop] is false (a player's shot, which flies where
  /// they look and falls). In a networked game every side sees it: the
  /// host's go to its clients; a client shoots for its own player only, and
  /// where the host is, the host lands the shot, this side's being a
  /// `Projectile.replica` (`GameSession.fired`).
  Projectile shoot(
    ProjectileSpec projectile, {
    required Vector3 from,
    required Vector3 at,
    Target? owner,
    double power = 1.0,
    bool overDrop = true,
  }) {
    playSound('shoot', at: from, volumeDb: -4.0);
    final to = at - from;
    final d = to.length;
    final dir = d > 0 ? to / d : Vector3(0, 0, -1);
    // Aim over the target by the drop over the flight.
    if (overDrop && projectile.gravity > 0.0) {
      final t = d / projectile.speed;
      dir.y += 0.5 * projectile.gravity * t * t / math.max(d, 0.001);
      dir.normalize();
    }
    final shot = Projectile(projectile, from, dir * projectile.speed, owner, power: power);
    session?.fired(shot);
    return add(shot);
  }

  /// Breaks the block at [cell]: air in its place, and its drop on the ground
  /// when [dropFor] (the tool held, or null for the hand) earns one: the
  /// block itself when the tool cuts it (`MiningRules.cuts`), else its
  /// `loot` rolled, or else its `drop`. Broken [byPlayer], it bursts into
  /// a dozen [chip]s (a blast's blocks do not: a crater would be thousands).
  void breakBlock(IVec3 cell, {ItemType? dropFor, bool drop = true, bool byPlayer = false}) {
    final id = world.getBlock(cell);
    if (id == BlockRegistry.air || blocks[id].isLiquid) return;
    final type = blocks[id];
    if (!world.setBlock(cell, BlockRegistry.air)) return;
    final centre = Vector3(cell.x + 0.5, cell.y + 0.3, cell.z + 0.5);
    playSound('break_${soundFamily(id)}', at: centre, volumeDb: -4.0);
    if (byPlayer) chip(cell, id);
    if (drop && spec.mining.drops(type, dropFor)) {
      final loot = type.loot;
      if (spec.mining.cut(type, dropFor)) {
        dropItem(type.id, 1, centre);
      } else if (loot != null) {
        for (final s in loot.roll(random)) {
          dropItem(s.id, s.count, centre);
        }
      } else {
        final item = blocks.dropOf(id);
        if (item.isNotEmpty) dropItem(item, 1, centre);
      }
    }
    if (byPlayer) raise(BlockBroken(type.id, cell));
  }

  /// The explosives of `SignalSpec.explosives`, by block id.
  Map<int, Explosive> explosives = const {};

  /// Lights the explosive at [cell] (`SignalSpec.explosives`): the block goes
  /// and a [LitExplosive] burns in its place for [fuse] seconds (its
  /// `Explosive.fuse` by default), shown to the clients. The authority's
  /// alone: a client sees the host's. Throws where no explosive stands.
  LitExplosive ignite(IVec3 cell, {double? fuse}) {
    if (!authority) throw StateError('a client lights nothing: the host runs the circuits');
    final id = world.getBlock(cell);
    final explosive = explosives[id];
    if (explosive == null) throw ArgumentError.value(cell, 'cell', 'no explosive here: ${blocks[id].id}');
    world.setBlock(cell, BlockRegistry.air);
    final at = Vector3(cell.x + 0.5, cell.y.toDouble(), cell.z + 0.5);
    playSound('dig', at: at, volumeDb: -6.0, pitch: 1.5);
    final lit = add(LitExplosive(blocks[id], explosive, at, fuse: fuse ?? explosive.fuse));
    session?.lit(lit);
    return lit;
  }

  /// A blast at [centre]: up to [damage] to every target within [radius]
  /// (falling to 0 at the edge) and, with [breaksBlocks], the breakable
  /// blocks inside it gone, but for an explosive, which is lit ([ignite]) on
  /// a short fuse of its own. The host's clients hear it where it is.
  void explode(Vector3 centre, {double radius = 3.0, double damage = 12.0, bool breaksBlocks = true, Target? source}) {
    playSound('explode', at: centre);
    session?.exploded(centre);
    for (final t in allTargets.toList()) {
      if (t.isDead) continue;
      final d = t.centre().distanceTo(centre);
      if (d > radius * 1.5) continue;
      final k = (1.0 - d / (radius * 1.5)).clamp(0.0, 1.0);
      t.takeDamage(Damage(damage * k, source: 'explosion', from: centre, knockback: 10.0 * k, attacker: source));
    }
    if (!breaksBlocks) return;
    final r = radius.ceil();
    final c = IVec3.floor(centre);
    for (var y = -r; y <= r; y++) {
      for (var z = -r; z <= r; z++) {
        for (var x = -r; x <= r; x++) {
          if (x * x + y * y + z * z > radius * radius) continue;
          final cell = c + IVec3(x, y, z);
          final id = world.getBlock(cell);
          if (id == BlockRegistry.air || blocks[id].hardness < 0 || blocks[id].isLiquid) continue;
          final explosive = explosives[id];
          if (explosive != null) {
            ignite(cell, fuse: explosive.chainFuse * (1.0 + 2.0 * random.nextDouble()));
            continue;
          }
          breakBlock(cell, drop: random.nextDouble() < 0.3);
        }
      }
    }
  }

  /// Called by a mob as it dies.
  void mobDied(Mob mob) => raise(MobKilled(mob, byPlayer: identical(mob.lastHurtBy, player)));

  /// Called by the player as it dies, of [cause] when a blow killed it: the
  /// [DeathScreen] replaces whatever was open.
  void playerDied(Damage? cause) {
    _screen.value = const DeathScreen();
    raise(PlayerDied(cause));
  }

  /// Stops the worker isolates, the input devices and the network.
  void dispose() {
    session?.close();
    moon?.dispose();
    scene?.dispose();
    world.dispose();
    input.dispose();
    _frames.dispose();
    _screen.dispose();
    _settings.dispose();
    _musicTrack.dispose();
  }

  /// The spec of mob [id].
  MobSpec mobSpec(String id) => spec.mobs.firstWhere((m) => m.id == id);
}
