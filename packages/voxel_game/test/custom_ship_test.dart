import 'package:flutter_test/flutter_test.dart';
import 'package:voxel_game/voxel_game.dart';

VoxelGameSpec _shipTestSpec({bool creative = false}) => VoxelGameSpec(
  seed: 7,
  world: const WorldGenSpec(
    stone: 'stone',
    water: 'water',
    caves: CaveSpec.none,
    biomes: [Biome('plains', top: 'grass', under: 'dirt')],
    planet: PlanetSpec(sideChunks: 4, reliefBlocks: 2, valleyDepth: 1, biomesEnabled: false),
  ),
  player: PlayerSpec(creative: creative, hp: 20.0),
  blocks: [
    const BlockType('stone', color: 0x808080),
    const BlockType('dirt', color: 0x7A5434),
    const BlockType('grass', color: 0x5A9A42),
    const BlockType('water', color: 0x3366CC, shape: BlockShape.liquid),
    const BlockType('steel_block', color: 0x8C96A2, tags: {'airtight'}),
    const BlockType('glass', color: 0xB8DCE8, alpha: 0.4, opaque: false, tags: {'airtight'}),
    const BlockType(
      'scaffold',
      color: 0xA67C4E,
      shape: BlockShape.fence,
      opaque: false,
      tags: {'scaffold'},
    ),
    const BlockType(
      'space_door_z',
      color: 0x5A6E82,
      shape: BlockShape.panelZ,
      opaque: false,
      tall: true,
      usedInto: 'space_door_z_open',
      tags: {'airtight', 'spaceDoor'},
    ),
    const BlockType(
      'space_door_z_open',
      color: 0x475A6E,
      shape: BlockShape.panelZ,
      solid: false,
      opaque: false,
      tall: true,
      usedInto: 'space_door_z',
      tags: {'spaceDoor'},
    ),
    const BlockType('ship_core', color: 0x2DD4BF, light: 12, tags: {'airtight', 'shipCore'}),
    const BlockType('driver_seat', color: 0x334155, shape: BlockShape.slab, opaque: false, tags: {'driverSeat'}),
    const BlockType('engine_core', color: 0xF59E0B, light: 12, tags: {'airtight', 'engineCore'}),
    const BlockType('thruster_ventral', color: 0x64748B, light: 6, tags: {'airtight', 'thrusterVentral'}),
    const BlockType('thruster_rear', color: 0x475569, light: 6, tags: {'airtight', 'thrusterRear'}),
  ],
  items: const [
    ItemType('space_door', color: 0x5A6E82, block: 'space_door_z', stack: 16),
  ],
);

Future<void> _waitForSpawn(VoxelGame game) async {
  for (var i = 0; i < 60 && !game.player.placed; i++) {
    game.frame(1 / 60);
    await Future<void>.delayed(Duration.zero);
  }
  expect(game.player.placed, isTrue);
}

/// Builds a sealed 5x4x5 steel + glass + space_door cabin sitting on scaffolds
/// at [base] (`base.y` is the scaffold layer, `base.y + 1` is the floor layer).
({IVec3 coreCell, IVec3 seatCell, IVec3 doorLower, List<IVec3> scaffolds}) _buildDockedShip(
  VoxelGame game,
  IVec3 base, {
  bool withEngine = true,
  bool withVentral = true,
  bool withRear = true,
}) {
  final w = game.world;
  final b = w.blocks;
  final scaffoldId = b.indexOf('scaffold');
  final steelId = b.indexOf('steel_block');
  final glassId = b.indexOf('glass');
  final doorId = b.indexOf('space_door_z');
  final coreId = b.indexOf('ship_core');
  final seatId = b.indexOf('driver_seat');
  final engineId = b.indexOf('engine_core');
  final ventralId = b.indexOf('thruster_ventral');
  final rearId = b.indexOf('thruster_rear');

  // Clear build envelope so no planet terrain touches the ship hull.
  for (var x = -2; x <= 6; x++) {
    for (var y = 0; y <= 6; y++) {
      for (var z = -2; z <= 6; z++) {
        w.setBlock(IVec3(base.x + x, base.y + y, base.z + z), 0);
      }
    }
  }

  // Place 4 scaffold sticks at corners of y = base.y.
  final scaffolds = [
    IVec3(base.x, base.y, base.z),
    IVec3(base.x + 4, base.y, base.z),
    IVec3(base.x, base.y, base.z + 4),
    IVec3(base.x + 4, base.y, base.z + 4),
  ];
  for (final s in scaffolds) {
    w.setBlock(s, scaffoldId);
  }

  // Floor (y = base.y + 1): 5x5 steel (with ventral thrusters at corners).
  for (var x = 0; x <= 4; x++) {
    for (var z = 0; z <= 4; z++) {
      final isCorner = (x == 0 || x == 4) && (z == 0 || z == 4);
      final id = (withVentral && isCorner) ? ventralId : steelId;
      w.setBlock(IVec3(base.x + x, base.y + 1, base.z + z), id);
    }
  }

  // Walls (y = base.y + 2 and base.y + 3): perimeter of 5x5.
  final doorLower = IVec3(base.x + 2, base.y + 2, base.z + 4);
  for (var y = 2; y <= 3; y++) {
    for (var x = 0; x <= 4; x++) {
      for (var z = 0; z <= 4; z++) {
        final onEdge = x == 0 || x == 4 || z == 0 || z == 4;
        if (!onEdge) continue;
        final c = IVec3(base.x + x, base.y + y, base.z + z);
        if (x == 2 && z == 4) {
          // 2-high closed airtight space door on aft wall.
          w.setBlock(c, doorId);
        } else if (y == 3 && z == 0 && (x == 1 || x == 2 || x == 3)) {
          // Forward cockpit glass window.
          w.setBlock(c, glassId);
        } else if (y == 2 && z == 4 && (x == 1 || x == 3) && withRear) {
          // Rear thrusters flanking the space door.
          w.setBlock(c, rearId);
        } else {
          w.setBlock(c, steelId);
        }
      }
    }
  }

  // Roof (y = base.y + 4): 5x5 steel.
  for (var x = 0; x <= 4; x++) {
    for (var z = 0; z <= 4; z++) {
      w.setBlock(IVec3(base.x + x, base.y + 4, base.z + z), steelId);
    }
  }

  // Interior systems on floor level (y = base.y + 2):
  final seatCell = IVec3(base.x + 2, base.y + 2, base.z + 1);
  final coreCell = IVec3(base.x + 1, base.y + 2, base.z + 1);
  w.setBlock(seatCell, seatId);
  if (withEngine) {
    w.setBlock(IVec3(base.x + 3, base.y + 2, base.z + 1), engineId);
  }
  // Place ship_core last so it promotes the entire connected ship UUID!
  w.setBlock(coreCell, coreId);

  return (coreCell: coreCell, seatCell: seatCell, doorLower: doorLower, scaffolds: scaffolds);
}

void main() {
  test('Scaffold & Ship UUID assignment, inheritance, and standalone ship_core naming', () async {
    final game = await VoxelGame.startHeadless(_shipTestSpec(), loadRadius: 2);
    addTearDown(game.dispose);
    await _waitForSpawn(game);

    final w = game.world;
    final b = w.blocks;
    final base = IVec3(4, 48, 4);

    // Clear test air volume.
    for (var x = -2; x <= 6; x++) {
      for (var y = -1; y <= 6; y++) {
        for (var z = -2; z <= 6; z++) {
          w.setBlock(IVec3(base.x + x, base.y + y, base.z + z), 0);
        }
      }
    }

    // 1. A planet block touching terrain never gets a ship UUID.
    final terrainBase = IVec3(base.x, base.y - 1, base.z);
    w.setBlock(terrainBase, b.indexOf('stone'));
    expect(game.shipRegistry.uuidAt(terrainBase), isNull);

    // 2. Scaffold always counts as a planet block (no ship UUID).
    final scaf = IVec3(base.x, base.y, base.z);
    w.setBlock(scaf, b.indexOf('scaffold'));
    expect(game.shipRegistry.uuidAt(scaf), isNull);

    // 3. Non-scaffold block touching only air + scaffold gets a new ship UUID!
    final hull1 = IVec3(base.x, base.y + 1, base.z);
    w.setBlock(hull1, b.indexOf('steel_block'));
    final uuid1 = game.shipRegistry.uuidAt(hull1);
    expect(uuid1, isNotNull);

    // 4. Adjacent block inherits the exact same ship UUID (even if not touching scaffold).
    final hull2 = IVec3(base.x + 1, base.y + 1, base.z);
    w.setBlock(hull2, b.indexOf('glass'));
    expect(game.shipRegistry.uuidAt(hull2), equals(uuid1));

    // 5. Ship Core placed on that ship promotes it and triggers ShipNameScreen.
    final core1 = IVec3(base.x + 1, base.y + 2, base.z);
    w.setBlock(core1, b.indexOf('ship_core'));
    expect(game.shipRegistry.uuidAt(core1), equals(uuid1));
    expect(game.shipRegistry.shipAt(core1), isNotNull);
    expect(game.screen.value, isA<ShipNameScreen>());
    final screen1 = game.screen.value! as ShipNameScreen;
    expect(screen1.shipUuid, equals(uuid1));

    game.renameShip(uuid1!, 'USS Discovery');
    game.closeScreen();
    expect(game.shipRegistry.shipByUuid(uuid1)!.name, equals('USS Discovery'));

    // 6. Standalone Ship Core (single block on its own scaffold) ALSO forms a named ship!
    final scaf2 = IVec3(base.x + 4, base.y, base.z);
    final soloCore = IVec3(base.x + 4, base.y + 1, base.z);
    w.setBlock(scaf2, b.indexOf('scaffold'));
    w.setBlock(soloCore, b.indexOf('ship_core'));
    final uuid2 = game.shipRegistry.uuidAt(soloCore);
    expect(uuid2, isNotNull);
    expect(uuid2, isNot(equals(uuid1)));
    expect(game.shipRegistry.shipByUuid(uuid2!), isNotNull);
    final soloCells = {
      for (final e in game.shipRegistry.cellShipUuids.entries)
        if (e.value == uuid2) e.key,
    };
    expect(soloCells, equals({soloCore}));
  });

  test('ShipAtmosphere seals airtight cabin and instantly depressurizes on breach or open door', () {
    final spec = _shipTestSpec();
    final reg = BlockRegistry([
      const BlockType('air', color: 0, solid: false, opaque: false),
      ...spec.blocks,
    ]);
    final steel = reg.indexOf('steel_block');
    final glass = reg.indexOf('glass');
    final doorClosed = reg.indexOf('space_door_z');
    final doorOpen = reg.indexOf('space_door_z_open');

    // Build a 3x4x3 enclosed box (interior is (1,1,1) and (1,2,1)).
    final blocks = <IVec3, int>{};
    for (var x = 0; x <= 2; x++) {
      for (var y = 0; y <= 3; y++) {
        for (var z = 0; z <= 2; z++) {
          final isInterior = x == 1 && z == 1 && (y == 1 || y == 2);
          if (isInterior) continue;
          if (x == 1 && z == 2 && (y == 1 || y == 2)) {
            blocks[IVec3(x, y, z)] = doorClosed;
          } else if (x == 1 && z == 0 && y == 2) {
            blocks[IVec3(x, y, z)] = glass;
          } else {
            blocks[IVec3(x, y, z)] = steel;
          }
        }
      }
    }

    // Sealed -> both interior cells pressurized.
    final sealed = ShipAtmosphere.computePressurizedCells(blocks, reg);
    expect(sealed, contains(const IVec3(1, 1, 1)));
    expect(sealed, contains(const IVec3(1, 2, 1)));

    // Open space door -> instant full depressurization!
    blocks[const IVec3(1, 1, 2)] = doorOpen;
    blocks[const IVec3(1, 2, 2)] = doorOpen;
    expect(ShipAtmosphere.computePressurizedCells(blocks, reg), isEmpty);

    // Close door -> pressurized again.
    blocks[const IVec3(1, 1, 2)] = doorClosed;
    blocks[const IVec3(1, 2, 2)] = doorClosed;
    expect(ShipAtmosphere.computePressurizedCells(blocks, reg), isNotEmpty);

    // Break a single glass window -> instant full depressurization!
    blocks.remove(const IVec3(1, 2, 0));
    expect(ShipAtmosphere.computePressurizedCells(blocks, reg), isEmpty);
  });

  test('Launching docked ship leaves scaffolds on planet and enforces Engine Core + Thruster gating', () async {
    final game = await VoxelGame.startHeadless(_shipTestSpec(), loadRadius: 2);
    addTearDown(game.dispose);
    await _waitForSpawn(game);

    // Build a ship WITHOUT an engine core first.
    final base = IVec3(2, 46, 2);
    final build = _buildDockedShip(game, base, withEngine: false, withVentral: true, withRear: true);
    final uuid = game.shipRegistry.uuidAt(build.coreCell)!;
    game.renameShip(uuid, 'No-Power MK1');
    if (game.screen.value != null) game.closeScreen();

    // Launch & board driver seat!
    final ship = game.launchDockedShip(uuid);
    expect(ship, isNotNull);
    expect(ship!.name, equals('No-Power MK1'));
    game.player.ride(ship);
    expect(game.player.riding, same(ship));

    // Scaffolds must remain untouched in the world while ship blocks were detached!
    for (final s in build.scaffolds) {
      expect(game.world.getBlock(s), equals(game.world.blocks.indexOf('scaffold')));
    }
    expect(game.world.getBlock(build.coreCell), equals(0));
    expect(game.world.getBlock(build.seatCell), equals(0));

    // Without an Engine Core, ship MUST NOT be able to thrust!
    expect(ship.hasPower, isFalse);
    expect(ship.canLift, isFalse);
    expect(ship.canThrustForward, isFalse);
    ship.controlOverride = (
      upward: 1.0,
      downward: null,
      forward: 1.0,
      strafe: null,
      pitchRate: null,
      yawRate: null,
      roll: null,
    );
    for (var i = 0; i < 15; i++) {
      game.frame(1 / 60);
    }
    expect(ship.firingUpward, isFalse);
    expect(ship.firingForward, isFalse);

    // Install an Engine Core inside the ship -> immediately gains infinite power & thrust!
    ship.setShipBlock(const IVec3(2, 0, 0), game.world.blocks.indexOf('engine_core'));
    expect(ship.hasPower, isTrue);
    expect(ship.canLift, isTrue);
    expect(ship.canThrustForward, isTrue);

    final startY = ship.position.y;
    for (var i = 0; i < 45; i++) {
      game.frame(1 / 60);
    }
    expect(ship.firingUpward, isTrue);
    expect(ship.firingForward, isTrue);
    expect(ship.position.y, greaterThan(startY + 0.5));
  });

  test('Walkable cabin in space vacuum: sealed keeps 101.3 kPa, breach/door instantly suffocates', () async {
    final game = await VoxelGame.startHeadless(_shipTestSpec(creative: false), loadRadius: 2);
    addTearDown(game.dispose);
    await _waitForSpawn(game);

    final base = IVec3(2, 46, 2);
    final build = _buildDockedShip(game, base);
    final uuid = game.shipRegistry.uuidAt(build.coreCell)!;
    game.renameShip(uuid, 'Pressurized Lab');
    if (game.screen.value != null) game.closeScreen();

    final ship = game.launchDockedShip(uuid)!;
    game.player.ride(ship);
    expect(ship.pressurizedCells, isNotEmpty);

    // Move ship cleanly into high space vacuum (well above planet atmosphere).
    final planet = game.world.generator.spec.planet!;
    ship.position.setValues(
      planet.cx.toDouble(),
      planet.cy + planet.halfBlocks + 220.0,
      planet.cz.toDouble(),
    );
    ship.velocity.setZero();

    // Stand up from the driver seat so player is walking inside the cabin in space!
    game.player.dismount();
    expect(game.player.riding, isNull);
    final startHp = game.player.hp;

    // Tick 1.5 seconds in space inside sealed cabin -> pressurized, zero suffocation damage!
    for (var i = 0; i < 90; i++) {
      game.frame(1 / 60);
    }
    expect(game.playerInVacuum, isTrue);
    expect(game.playerInPressurizedCabin, isTrue);
    expect(game.cabinPressureKpa, closeTo(101.3, 0.1));
    expect(game.playerSuffocating, isFalse);
    expect(game.player.hp, equals(startHp));

    // Open the space door in space -> instant 0 kPa depressurization & suffocation!
    final doorLocal = build.doorLower - build.coreCell;
    expect(ship.toggleDoorAt(doorLocal), isTrue);
    expect(ship.pressurizedCells, isEmpty);

    for (var i = 0; i < 90; i++) {
      game.frame(1 / 60);
    }
    expect(game.playerInVacuum, isTrue);
    expect(game.playerInPressurizedCabin, isFalse);
    expect(game.cabinPressureKpa, equals(0.0));
    expect(game.playerSuffocating, isTrue);
    expect(game.player.hp, lessThan(startHp - 1.5));

    // Shut the space door -> cabin immediately re-pressurizes and suffocation stops!
    expect(ship.toggleDoorAt(doorLocal), isTrue);
    expect(ship.pressurizedCells, isNotEmpty);
    final hpAfterClose = game.player.hp;
    for (var i = 0; i < 60; i++) {
      game.frame(1 / 60);
    }
    expect(game.playerInPressurizedCabin, isTrue);
    expect(game.cabinPressureKpa, closeTo(101.3, 0.1));
    expect(game.playerSuffocating, isFalse);
    expect(game.player.hp, equals(hpAfterClose));
  });

  test('Creative mode in space vacuum never suffocates or triggers vacuum warnings', () async {
    final game = await VoxelGame.startHeadless(_shipTestSpec(creative: true), loadRadius: 2);
    addTearDown(game.dispose);
    await _waitForSpawn(game);

    final planet = game.world.generator.spec.planet!;
    game.player.position.setValues(
      planet.cx.toDouble(),
      planet.cy + planet.halfBlocks + 220.0,
      planet.cz.toDouble(),
    );
    game.player.velocity.setZero();
    final startHp = game.player.hp;

    for (var i = 0; i < 90; i++) {
      game.frame(1 / 60);
    }

    expect(game.playerInVacuum, isTrue);
    expect(game.playerSuffocating, isFalse);
    expect(game.player.hp, equals(startHp));
  });

  test('ShipRegistry and CustomShip JSON persistence round-trips cleanly', () {
    final spec = _shipTestSpec();
    final reg = BlockRegistry([
      const BlockType('air', color: 0, solid: false, opaque: false),
      ...spec.blocks,
    ]);

    final shipReg = ShipRegistry();
    final blocks = <IVec3, int>{
      const IVec3(0, 0, 0): reg.indexOf('ship_core'),
      const IVec3(1, 0, 0): reg.indexOf('steel_block'),
      const IVec3(0, 0, 1): reg.indexOf('engine_core'),
    };
    final ship = CustomShip(
      uuid: 'ship-42',
      name: 'Voyager',
      origin: Vector3(10.0, 200.0, -5.0),
      blocks: blocks,
    );

    final shipJson = ship.toJson();
    final restored = CustomShip.fromJson(shipJson);
    expect(restored, isNotNull);
    expect(restored!.uuid, equals('ship-42'));
    expect(restored.name, equals('Voyager'));
    expect(restored.position.y, closeTo(200.0, 1e-6));
    expect(restored.blocks.length, equals(3));

    final regJson = shipReg.toJson();
    final regRestored = ShipRegistry()..fromJson(regJson);
    expect(regRestored.dockedShips, isEmpty);
  });
}
