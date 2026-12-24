import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gamepads/gamepads.dart';
import 'package:vector_math/vector_math.dart' show Vector2, Vector3;
import 'package:voxel_game/voxel_game.dart';

const _blocks = [
  BlockType('stone', color: 0x808080, hardness: 1.5, tool: 'pickaxe'),
  BlockType('dirt', color: 0x8A5E3B, hardness: 0.5, tool: 'shovel'),
  BlockType('grass', color: 0x4C9437, hardness: 0.6, tool: 'shovel'),
  BlockType.liquid('water', color: 0x3366CC),
];

const _journal = ActionSpec(
  'journal',
  keys: [PhysicalKeyboardKey.keyJ],
  gamepad: [GamepadButton.back],
  touch: Icons.book,
);
const _dash = ActionSpec('dash', keys: [PhysicalKeyboardKey.keyR], touch: Icons.bolt);

Widget _journalScreen(BuildContext context, VoxelGame game) => const SizedBox.shrink();

VoxelGameSpec _spec({
  PlayerSpec player = const PlayerSpec(),
  List<ActionSpec> actions = const [_journal, _dash],
  InputBindings<VoxelAction> bindings = VoxelAction.defaultBindings,
  Map<String, ScreenSpec> screens = const {'journal': ScreenSpec(_journalScreen, action: 'journal')},
  List<GameSystem> Function() systems = VoxelGameSpec.noSystems,
}) => VoxelGameSpec(
  blocks: _blocks,
  world: WorldGenSpec(
    terrain: const TerrainRecipe.flat(20),
    seaLevel: 5,
    caves: CaveSpec.none,
    biomes: [Biome('plains', top: 'grass', under: 'dirt')],
  ),
  items: const [ItemType('glider', color: 0xD04A30, stack: 1, glider: Glider(speed: 10.0, fall: 1.5))],
  sky: SkySpec.alwaysDay,
  player: player,
  actions: actions,
  bindings: bindings,
  screens: screens,
  systems: systems,
);

Future<VoxelGame> _start(VoxelGameSpec spec) async {
  final game = await VoxelGame.startHeadless(spec);
  game.spawner.enabled = false;
  for (var i = 0; i < 600 && !game.ready; i++) {
    game.frame(1 / 60);
    await Future<void>.delayed(Duration.zero);
  }
  expect(game.ready, isTrue, reason: 'the spawn chunk loads and the player stands on it');
  return game;
}

/// One fixed step, letting the chunk jobs land after it.
Future<void> _step(VoxelGame game) async {
  game.step(1 / 60);
  await Future<void>.delayed(Duration.zero);
}

/// [seconds] of frames, which also stream the world in around the player.
Future<void> _run(VoxelGame game, double seconds) async {
  for (var t = 0.0; t < seconds; t += 1 / 60) {
    game.frame(1 / 60);
    await Future<void>.delayed(Duration.zero);
  }
}

void _key(VoxelGame game, PhysicalKeyboardKey key, {bool down = true}) => game.input.onKey(
  FocusNode(),
  down
      ? KeyDownEvent(physicalKey: key, logicalKey: LogicalKeyboardKey.keyA, timeStamp: Duration.zero)
      : KeyUpEvent(physicalKey: key, logicalKey: LogicalKeyboardKey.keyA, timeStamp: Duration.zero),
);

NormalizedGamepadEvent _pad(GamepadButton button, double value) => NormalizedGamepadEvent(
  gamepadId: 'pad',
  timestamp: 0,
  button: button,
  value: value,
  rawEvent: GamepadEvent(gamepadId: 'pad', timestamp: 0, type: KeyType.button, key: 'k', value: value),
);

/// A system that writes down what the game's actions read in each step.
class _Reader extends GameSystem {
  final List<(bool, bool)> dash = [];

  @override
  void tick(VoxelGame game, double dt) => dash.add((game.actions.justPressed('dash'), game.actions.down('dash')));
}

void main() {
  group('a game\'s own actions', () {
    test('a key, a pad button and code press them; a system reads them in the step', () async {
      final reader = _Reader();
      final game = await _start(_spec(systems: () => [reader]));
      _key(game, PhysicalKeyboardKey.keyR);
      await _step(game);
      await _step(game);
      _key(game, PhysicalKeyboardKey.keyR, down: false);
      await _step(game);
      expect(reader.dash, [(true, true), (false, true), (false, false)], reason: 'pressed once, held until let go');
      expect(game.input.justPressed(VoxelAction.attack), isFalse, reason: 'R is no key of the kit\'s');
      game.input.onPad(_pad(GamepadButton.back, 1.0));
      expect(game.actions.justPressed('journal'), isTrue);
      expect(game.actions.down('journal'), isTrue);
      game.input.onPad(_pad(GamepadButton.back, 0.0));
      game.actions.tap('dash');
      expect(game.actions.justPressed('dash'), isTrue);
      expect(game.actions.down('dash'), isFalse, reason: 'a tap presses and holds nothing');
      game.actions.hold('dash', true);
      game.actions.releaseHeld();
      expect(game.actions.down('dash'), isFalse);
      expect(() => game.actions.down('map'), throwsArgumentError, reason: 'no action of that id is declared');
      game.dispose();
    });

    test('an action opens its screen and closes it again; pause closes it too', () async {
      final game = await _start(_spec());
      _key(game, PhysicalKeyboardKey.keyJ);
      await _step(game);
      expect(game.screen.value, const DeclaredScreen('journal'));
      _key(game, PhysicalKeyboardKey.keyJ, down: false);
      await _step(game);
      expect(game.screen.value, const DeclaredScreen('journal'), reason: 'letting go is no second press');
      _key(game, PhysicalKeyboardKey.keyJ);
      await _step(game);
      expect(game.screen.value, isNull);
      game.actions.tap('journal');
      await _step(game);
      game.input.tap(VoxelAction.pause);
      await _step(game);
      expect(game.screen.value, isNull);
      game.gameplay = false;
      game.actions.tap('journal');
      await _step(game);
      expect(game.screen.value, isNull, reason: 'out of gameplay no action opens a screen');
      game.dispose();
    });

    test('a key the kit already binds is refused until the game moves the kit\'s action off it', () async {
      const view = ActionSpec('map', keys: [PhysicalKeyboardKey.f5]);
      expect(() => _spec(actions: [view]).checkActions(), throwsArgumentError, reason: 'F5 turns the view');
      final freed = VoxelAction.defaultBindings.rebind(
        keys: {
          VoxelAction.toggleView: [PhysicalKeyboardKey.keyV],
        },
      );
      final game = await _start(_spec(actions: [view], bindings: freed, screens: const {}));
      _key(game, PhysicalKeyboardKey.f5);
      expect(game.actions.justPressed('map'), isTrue);
      expect(game.input.justPressed(VoxelAction.toggleView), isFalse);
      _key(game, PhysicalKeyboardKey.keyV);
      expect(game.input.justPressed(VoxelAction.toggleView), isTrue);
      game.dispose();
    });

    test('the spec refuses two actions of one id, one key or button twice, and a screen on no action', () {
      expect(() => _spec(actions: [_dash, _dash]).checkActions(), throwsArgumentError);
      const r = ActionSpec('ability', keys: [PhysicalKeyboardKey.keyR]);
      expect(() => _spec(actions: [_dash, r]).checkActions(), throwsArgumentError);
      const pad = ActionSpec('jumpy', gamepad: [GamepadButton.a]);
      expect(() => _spec(actions: [pad]).checkActions(), throwsArgumentError, reason: 'A jumps');
      expect(
        () => _spec(actions: [_dash]).checkActions(),
        throwsArgumentError,
        reason: 'the journal screen opens on an action not declared',
      );
      expect(
        () => _spec(
          screens: const {
            'journal': ScreenSpec(_journalScreen, action: 'journal'),
            'book': ScreenSpec(_journalScreen, action: 'journal'),
          },
        ).checkActions(),
        throwsArgumentError,
      );
      _spec().checkActions();
    });

    test('rebind replaces what it names and keeps the rest', () {
      final b = VoxelAction.defaultBindings.rebind(
        keys: {
          VoxelAction.fly: [PhysicalKeyboardKey.f5],
          VoxelAction.drop: [],
        },
        gamepad: {VoxelAction.glide: null, VoxelAction.fly: GamepadButton.x},
      );
      expect(b.keys[VoxelAction.fly], [PhysicalKeyboardKey.f5]);
      expect(b.keys.containsKey(VoxelAction.drop), isFalse, reason: 'an empty list unbinds the keys');
      expect(b.keys[VoxelAction.jump], [PhysicalKeyboardKey.space]);
      expect(b.gamepad.containsKey(VoxelAction.glide), isFalse, reason: 'null unbinds the button');
      expect(b.gamepad[VoxelAction.fly], GamepadButton.x);
      expect(b.mouse, VoxelAction.defaultBindings.mouse);
    });
  });

  group('the hotbar', () {
    test('each bumper steps the slot in hand, around the bar both ways; no key does', () async {
      final game = await _start(_spec());
      final p = game.player;
      final last = p.inventory.hotbarSize - 1;
      expect(VoxelAction.defaultBindings.keys.containsKey(VoxelAction.hotbarNext), isFalse, reason: 'the wheel does');
      expect(VoxelAction.defaultBindings.keys.containsKey(VoxelAction.hotbarPrevious), isFalse);
      p.selectedSlot = last;
      game.input.onPad(_pad(GamepadButton.rightBumper, 1.0));
      await _step(game);
      expect(p.selectedSlot, 0, reason: 'the last slot steps on to the first');
      await _step(game);
      expect(p.selectedSlot, 0, reason: 'holding it is one step, not one a step');
      game.input.onPad(_pad(GamepadButton.rightBumper, 0.0));
      game.input.onPad(_pad(GamepadButton.leftBumper, 1.0));
      await _step(game);
      expect(p.selectedSlot, last, reason: 'the first slot steps back to the last');
      game.input.onPad(_pad(GamepadButton.leftBumper, 0.0));
      game.input.onPad(_pad(GamepadButton.leftBumper, 1.0));
      await _step(game);
      expect(p.selectedSlot, last - 1);
      game.input.onPad(_pad(GamepadButton.leftBumper, 0.0));
      game.input.tap(VoxelAction.hotbarNext);
      await _step(game);
      expect(p.selectedSlot, last, reason: 'code presses it too');
      game.dispose();
    });

    test('a game may bind only hotbarNext, and take both bumpers for actions of its own', () async {
      const ability = ActionSpec('ability', gamepad: [GamepadButton.leftBumper]);
      const ability2 = ActionSpec('ability2', gamepad: [GamepadButton.rightBumper]);
      final actions = [_journal, _dash, ability, ability2];
      expect(() => _spec(actions: actions).checkActions(), throwsArgumentError, reason: 'the bumpers step the bar');
      final moved = VoxelAction.defaultBindings.rebind(
        gamepad: {VoxelAction.hotbarNext: GamepadButton.dpadLeft, VoxelAction.hotbarPrevious: null},
      );
      _spec(actions: actions, bindings: moved).checkActions();
      final game = await _start(_spec(actions: actions, bindings: moved));
      final p = game.player..selectedSlot = 0;
      game.input.onPad(_pad(GamepadButton.leftBumper, 1.0));
      expect(game.actions.justPressed('ability'), isTrue);
      await _step(game);
      expect(p.selectedSlot, 0, reason: 'the bumper is the game\'s now');
      game.input.onPad(_pad(GamepadButton.leftBumper, 0.0));
      game.input.onPad(_pad(GamepadButton.dpadLeft, 1.0));
      await _step(game);
      expect(p.selectedSlot, 1);
      game.dispose();
    });
  });

  group('fly', () {
    test('a creative player takes off and lands with a press: no gravity, jump rises, sneak sinks', () async {
      final game = await _start(_spec(player: const PlayerSpec(creative: true)));
      final p = game.player;
      game.input.tap(VoxelAction.fly);
      await _step(game);
      expect(p.flying, isTrue);
      game.input.hold(VoxelAction.jump, true);
      await _run(game, 0.5);
      game.input.hold(VoxelAction.jump, false);
      final up = p.position.y;
      await _run(game, 1.0);
      expect(p.position.y, closeTo(up, 1e-6), reason: 'a flyer hangs where it stopped');
      expect(up, greaterThan(24.0), reason: 'half a second of rising off the ground at 21');
      game.input.hold(VoxelAction.sneak, true);
      await _run(game, 0.25);
      game.input.hold(VoxelAction.sneak, false);
      expect(p.position.y, lessThan(up - 1.0));
      game.input.hold(VoxelAction.moveForward, true);
      await _run(game, 1.0);
      game.input.hold(VoxelAction.moveForward, false);
      final flat = Vector2(p.velocity.x, p.velocity.z).length;
      expect(flat, closeTo(p.spec.flySpeed, 0.5), reason: 'it drifts up to flySpeed');
      game.input.tap(VoxelAction.fly);
      await _step(game);
      expect(p.flying, isFalse);
      await _run(game, 3.0);
      expect(p.onFloor, isTrue, reason: 'landed, it falls');
      game.dispose();
    });

    test('a survival player does not fly, by key or by code', () async {
      final game = await _start(_spec());
      final p = game.player;
      game.input.tap(VoxelAction.fly);
      await _step(game);
      expect(p.flying, isFalse);
      // Double-tapping jump (Space) must also never fly in survival mode.
      game.input.tap(VoxelAction.jump);
      await _run(game, 0.08);
      game.input.tap(VoxelAction.jump);
      await _step(game);
      expect(p.flying, isFalse);
      expect(() => p.flying = true, throwsStateError);
      game.dispose();
    });

    test('double-tapping space (jump) toggles flight on and off in creative mode', () async {
      final game = await _start(_spec(player: const PlayerSpec(creative: true)));
      final p = game.player;
      expect(p.flying, isFalse);

      // Single tap jumps normally without starting flight.
      game.input.tap(VoxelAction.jump);
      await _run(game, 0.45);
      expect(p.flying, isFalse, reason: 'single jump tap must not start flight');

      // Wait to land, then double-tap jump within the 0.32s window -> starts flying!
      await _run(game, 0.5);
      game.input.tap(VoxelAction.jump);
      await _run(game, 0.10);
      game.input.tap(VoxelAction.jump);
      await _step(game);
      expect(p.flying, isTrue, reason: 'double-tapping space in creative mode starts flying');

      // Holding space while flying rises without accidentally turning flight off.
      final startY = p.position.y;
      game.input.hold(VoxelAction.jump, true);
      await _run(game, 0.4);
      game.input.hold(VoxelAction.jump, false);
      expect(p.flying, isTrue);
      expect(p.position.y, greaterThan(startY + 1.0));

      // Double-tapping space again while flying lands (turns flight off).
      await _run(game, 0.4);
      game.input.tap(VoxelAction.jump);
      await _run(game, 0.10);
      game.input.tap(VoxelAction.jump);
      await _step(game);
      expect(p.flying, isFalse, reason: 'double-tapping space while flying exits flight');
      game.dispose();
    });

    test('double-tap forward sprints on foot; while flying Shift sinks and double-tap forward flies 2.5x faster', () async {
      final game = await _start(_spec(player: const PlayerSpec(creative: true)));
      final p = game.player;

      // Double-tap forward on foot -> starts sprinting!
      game.input.hold(VoxelAction.moveForward, true);
      await _run(game, 0.05);
      game.input.hold(VoxelAction.moveForward, false);
      await _run(game, 0.05);
      game.input.hold(VoxelAction.moveForward, true);
      await _run(game, 0.15);
      expect(p.sprinting, isTrue, reason: 'double-tapping forward starts sprinting on foot');
      game.input.hold(VoxelAction.moveForward, false);
      await _step(game);
      expect(p.sprinting, isFalse, reason: 'releasing forward stops double-tap sprint');

      // Enter creative flight, rise, and verify Shift (VoxelAction.sprint) flies down.
      game.input.tap(VoxelAction.fly);
      await _step(game);
      expect(p.flying, isTrue);
      game.input.hold(VoxelAction.jump, true);
      await _run(game, 0.4);
      game.input.hold(VoxelAction.jump, false);
      final highY = p.position.y;
      game.input.hold(VoxelAction.sprint, true);
      await _run(game, 0.25);
      game.input.hold(VoxelAction.sprint, false);
      expect(p.position.y, lessThan(highY - 1.0), reason: 'holding Shift while flying sinks downward');

      // Double-tap forward while flying -> flies 2.5x faster than base flySpeed!
      game.input.hold(VoxelAction.moveForward, true);
      await _run(game, 0.05);
      game.input.hold(VoxelAction.moveForward, false);
      await _run(game, 0.05);
      game.input.hold(VoxelAction.moveForward, true);
      await _run(game, 1.0);
      final boostedSpeed = Vector2(p.velocity.x, p.velocity.z).length;
      expect(
        boostedSpeed,
        closeTo(p.spec.flySpeed * 2.5, 1.5),
        reason: 'double-tapping forward while flying boosts speed to 2.5x flySpeed',
      );
      game.input.hold(VoxelAction.moveForward, false);
      game.dispose();
    });
  });

  group('glide', () {
    Future<VoxelGame> aloft({required bool glider}) async {
      final game = await _start(_spec());
      final p = game.player;
      if (glider) p.inventory.add('glider', 1);
      p.position = Vector3(p.position.x, 30, p.position.z);
      p.motor.resetFall();
      return game;
    }

    test('held in the air with a glider in the bag, the fall slows and the body sails ahead', () async {
      final game = await aloft(glider: true);
      final p = game.player;
      expect(p.glider!.fall, 1.5);
      game.input.hold(VoxelAction.glide, true);
      await _run(game, 0.5);
      expect(p.gliding, isTrue);
      for (var i = 0; i < 120; i++) {
        await _run(game, 1 / 60);
        expect(p.velocity.y, greaterThanOrEqualTo(-1.5 - 1e-5), reason: 'the glider\'s own sink');
      }
      final flat = Vector2(p.velocity.x, p.velocity.z).length;
      expect(flat, closeTo(10.0, 0.5), reason: 'toward the look at the glider\'s speed, with no move held');
      for (var i = 0; i < 60 * 10 && !p.onFloor; i++) {
        await _run(game, 1 / 60);
      }
      game.input.hold(VoxelAction.glide, false);
      expect(p.onFloor, isTrue);
      expect(p.hp, p.spec.hp, reason: 'a glide down never lands hurt');
      game.dispose();
    });

    test('without a glider glide does nothing', () async {
      final game = await aloft(glider: false);
      final p = game.player;
      expect(p.glider, isNull);
      game.input.hold(VoxelAction.glide, true);
      await _run(game, 0.4);
      expect(p.gliding, isFalse);
      expect(p.velocity.y, lessThan(-5.0));
      game.dispose();
    });
  });

  group('touch', () {
    Future<VoxelGame> surface(WidgetTester tester, VoxelGameSpec spec) async {
      final game = (await tester.runAsync(() => VoxelGame.startHeadless(spec)))!;
      game.spawner.enabled = false;
      game.input
        ..wantCapture = true
        ..lastDevice = InputDevice.touch;
      await tester.pumpWidget(
        MaterialApp(
          home: GameSurface(
            game: game,
            world: const ColoredBox(color: Colors.black),
            hud: (context, game) => const SizedBox.shrink(),
            touchControls: TouchControlsSpec.standard,
          ),
        ),
      );
      return game;
    }

    testWidgets('a game\'s action with an icon gets a button that holds it', (tester) async {
      final game = await surface(tester, _spec());
      final finger = await tester.startGesture(tester.getCenter(find.byIcon(Icons.bolt)));
      await tester.pump();
      expect(game.actions.justPressed('dash'), isTrue);
      expect(game.actions.down('dash'), isTrue);
      expect(game.input.justPressed(VoxelAction.use), isFalse, reason: 'the button claims its finger');
      await finger.up();
      expect(game.actions.down('dash'), isFalse);
      expect(find.byIcon(Icons.book), findsOneWidget);
      game.dispose();
    });

    testWidgets('a screen opening lets go of what a button held', (tester) async {
      final game = await surface(tester, _spec());
      await tester.startGesture(tester.getCenter(find.byIcon(Icons.bolt)));
      await tester.pump();
      game.openScreen(const PauseScreen());
      await tester.pump();
      expect(game.actions.down('dash'), isFalse);
      game.dispose();
    });

    testWidgets('fly is a button in creative only, glide while the bag holds a glider', (tester) async {
      final survival = await surface(tester, _spec());
      expect(find.byIcon(Icons.flight_takeoff), findsNothing);
      expect(find.byIcon(Icons.paragliding), findsNothing);
      survival.player.inventory.add('glider', 1);
      survival.frame(1 / 60);
      await tester.pump();
      final finger = await tester.startGesture(tester.getCenter(find.byIcon(Icons.paragliding)));
      await tester.pump();
      expect(survival.input.down(VoxelAction.glide), isTrue);
      await finger.up();
      expect(survival.input.down(VoxelAction.glide), isFalse);
      survival.dispose();
      final creative = await surface(tester, _spec(player: const PlayerSpec(creative: true)));
      await tester.tap(find.byIcon(Icons.flight_takeoff));
      expect(creative.input.justPressed(VoxelAction.fly), isTrue);
      creative.dispose();
    });
  });
}
