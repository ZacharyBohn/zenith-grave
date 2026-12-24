// Player, mobs, vehicles and fishing.

import 'package:voxel_game/voxel_game.dart';
import 'projectiles.dart';

  // 4. The player: what they start with, hunger that food fills, experience (a kill's, below), one blow in
  //    ten a critical one, and a pose its model holds (a wave, below).

const player = PlayerSpec(
    rig: Rig.humanoid(
      modelAsset: 'assets/models/player_explorer.glb',
      animationAssets: {
        'walk': 'assets/animations/player_walk.json',
        'sprint': 'assets/animations/player_sprint.json',
        'dodge_roll': 'assets/animations/player_dodge_roll.json',
        'jump': 'assets/animations/player_jump.json',
        'slash': 'assets/animations/player_slash.json',
      },
    ),
    startingItems: {
      'wooden_pickaxe': 1,
      'planks': 16,
      'torch': 8,
      'bow': 1,
      'arrow': 32,
      'shears': 1,
      'bed': 1,
      'apple': 4,
      'wool_cap': 1,
      'glider': 1,
      'compass': 1,
      'scaffold': 16,
      'steel_block': 64,
      'glass': 32,
      'space_door': 2,
      'ship_core': 1,
      'driver_seat': 1,
      'engine_core': 2,
      'thruster_ventral': 4,
      'thruster_rear': 2,
    },
    hunger: HungerSpec(),
    xp: XpSpec(),
    critChance: 0.1,
    poses: {
      'wave': RigPose(parts: {'arm1': (rx: 0.0, ry: 0.0, rz: 2.6)}),
    },
  );
  // 5. Creatures: a body, a brain (goals; the lower priority wins), loot, experience and when they spawn.

const mobs = [
    MobSpec(
      'sheep',
      hp: 8,
      speed: 2.0,
      halfWidth: 0.45,
      height: 1.2,
      rig: Rig.quadruped(body: 0xEEEEEE, head: 0xD8C8B0),
      brain: [FleeWhenHurt(), LookAtPlayer(), Wander()],
      loot: LootTable([LootEntry('wool', 1, 2, 1.0), LootEntry('mutton', 1, 2, 1.0)]),
      xp: 5,
      // Shears take one to three wool off it; it grows back in two minutes.
      fleece: Fleece('wool'),
      spawn: SpawnRule.daylight(),
    ),
    // A cow fills a bucket with milk.
    MobSpec(
      'cow',
      hp: 10,
      speed: 2.0,
      halfWidth: 0.45,
      height: 1.4,
      rig: Rig.quadruped(body: 0x5A3A26, head: 0xE8E0D8),
      brain: [FleeWhenHurt(), LookAtPlayer(), Wander()],
      xp: 5,
      yields: {'bucket': 'milk_bucket'},
      spawn: SpawnRule.daylight(weight: 6, biomes: ['plains', 'forest']),
    ),
    // A wolf keeps to itself until hurt; mutton tames it (half the time) into a companion that heels and fights.
    MobSpec(
      'wolf',
      hp: 14,
      speed: 4.2,
      halfWidth: 0.4,
      height: 0.95,
      rig: Rig.quadruped(body: 0x8C8C94, head: 0x5A5A60),
      brain: [MeleeAttack(damage: 3), Hunt(whenProvoked: true), Wander()],
      loot: LootTable([LootEntry('mutton', 0, 1, 0.5)]),
      xp: 6,
      tameWith: ['mutton'],
      tameChance: 0.5,
      tamedBrain: [MeleeAttack(damage: 4), PetFight(), Heel()],
      spawn: SpawnRule.daylight(weight: 4, biomes: ['forest', 'tundra'], group: (1, 3), maxAlive: 4),
    ),
    // A horse: an apple tames it, and then a use rides it (sneak gets off).
    MobSpec(
      'horse',
      hp: 20,
      speed: 6.5,
      halfWidth: 0.5,
      height: 1.6,
      rig: Rig.quadruped(body: 0x7A4A26, head: 0x26180E),
      brain: [FleeWhenHurt(), Wander()],
      xp: 5,
      tameWith: ['apple'],
      tameChance: 0.6,
      tamedBrain: [MountWait()],
      mount: MountSpec(seat: 1.0),
      spawn: SpawnRule.daylight(weight: 5, biomes: ['plains'], group: (1, 2), maxAlive: 4),
    ),
    MobSpec(
      'zombie',
      hp: 20,
      speed: 2.6,
      rig: Rig.humanoid(skin: 0x5E9A5A, shirt: 0x3A6A9A, armsForward: true, redEyes: true),
      brain: [MeleeAttack(damage: 3), Hunt(range: 18), Wander()],
      xp: 15,
      // Grows with the player (tougher in caves), and burns under the noon sky.
      levels: MobLevels(),
      burnsInDaylight: true,
      spawn: SpawnRule.dark(),
    ),
    // A spider of the caves: its bite poisons.
    MobSpec(
      'cave_spider',
      hp: 10,
      speed: 4.0,
      halfWidth: 0.55,
      height: 0.7,
      rig: Rig.spider(),
      brain: [MeleeAttack(damage: 2), Hunt(range: 14), Wander()],
      loot: LootTable([LootEntry('wire', 0, 1, 0.5)]),
      xp: 10,
      levels: MobLevels(),
      onHit: HitEffect('poison', seconds: 6.0),
      spawn: SpawnRule.cave(),
    ),
    // A slime of the night, thickest in the swamp: it dies into two small ones.
    MobSpec(
      'slime',
      hp: 12,
      speed: 2.4,
      halfWidth: 0.5,
      height: 1.0,
      rig: Rig.blob(),
      gait: Gait.hop,
      brain: [MeleeAttack(damage: 2), Hunt(range: 14), Wander()],
      xp: 8,
      splitsInto: MobSplit('small_slime'),
      spawn: SpawnRule.dark(weight: 4, biomeWeights: {'swamp': 4.0}),
    ),
    MobSpec(
      'small_slime',
      hp: 4,
      speed: 2.8,
      halfWidth: 0.25,
      height: 0.5,
      rig: Rig.blob(),
      gait: Gait.hop,
      brain: [MeleeAttack(damage: 1), Hunt(range: 10), Wander()],
      xp: 2,
    ),
    // A wisp of the night: a ghost, drawn see-through, that drifts through walls and keeps its distance to throw
    // fire, which lights its way and sets the player burning.
    MobSpec(
      'wisp',
      hp: 10,
      speed: 3.0,
      height: 1.5,
      rig: Rig.humanoid(skin: 0xDCEAF4, shirt: 0xB4CCE4, pants: 0x94ACCC, redEyes: true),
      gait: Gait.fly,
      ghost: true,
      brain: [
        RangedAttack(projectile: wispFire, range: 14),
        Hunt(range: 18),
        Wander(),
      ],
      xp: 12,
      spawn: SpawnRule.dark(weight: 2, maxAlive: 2),
    ),
    // A boss: rare, at night, one at a time; while it is about, its health is a bar at the top.
    MobSpec(
      'brute',
      hp: 80,
      speed: 2.2,
      halfWidth: 0.5,
      height: 2.4,
      rig: Rig.humanoid(skin: 0x4A6A3A, shirt: 0x5A2A2A, armsForward: true, redEyes: true),
      brain: [MeleeAttack(damage: 6), Hunt(range: 24), Wander()],
      loot: LootTable([LootEntry('coal', 2, 5, 1.0)]),
      xp: 60,
      spawn: SpawnRule.dark(weight: 1, maxAlive: 1),
      knockbackResistance: 0.6,
      boss: true,
    ),
  ];
  // Vehicles, one an item: the boat floats, rows forward and steers with the move keys; the minecart rides the
  // rails, rolls down slopes and is sped on by a powered rail.

const vehicles = [
    BoatSpec(item: 'boat'),
    CartSpec(item: 'minecart'),
    // Heavy 6-DOF spacecraft: ventral lift thrusters, twin rear main thrusters,
    // RCS maneuvering, and toggleable gravity-well roll lock.
    SpaceshipSpec(item: 'spaceship'),
  ];
  // Fishing: the rod casts at water; three to eight seconds later something bites, and a use within a second and a
  // half lands one catch — mostly a fish, now and then two, some junk, and once in twenty a lighter.

const fishing = FishingSpec(
    rod: 'fishing_rod',
    catches: LootTable.oneOf([
      LootEntry('raw_fish', 1, 1, 0.70),
      LootEntry('raw_fish', 2, 2, 0.10),
      LootEntry('bowl', 1, 1, 0.15),
      LootEntry('flint_and_steel', 1, 1, 0.05),
    ]),
  );
