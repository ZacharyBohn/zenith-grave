// PROJECT.md "Terrain Playground": live regeneration without a restart — the
// engine streams from whatever generator the world holds, so swapping that set
// out under a running game and resetting the streamer re-grows everything.
import 'package:flutter_test/flutter_test.dart';
import 'package:voxel_game/voxel_game.dart';

import '../../../lib/game/spec/game_spec.dart' as app; // the shipped spec, three levels up

/// Runs frames until the world has streamed back in (or gives up).
Future<void> streamIn(VoxelGame game) async {
  for (var i = 0; i < 3000 && !game.filled; i++) {
    game.frame(1 / 60);
    await Future<void>.delayed(Duration.zero);
  }
}

List<int> sample(VoxelGame game) => [
  for (var x = -45; x <= 45; x += 15)
    for (var z = -45; z <= 45; z += 15) game.world.generator.surfaceHeight(x, z),
];

void main() {
  test('regenerate swaps the world out live, no restart', () async {
    final game = await VoxelGame.startHeadless(app.game);
    await streamIn(game);
    expect(game.filled, isTrue, reason: 'the shipped world boots headlessly');

    // The player's edits and spawn survive; only the terrain below changes.
    final before = sample(game);
    final specs = [for (final g in game.world.generators.dimensions) g.spec];
    expect(specs.length, greaterThan(1), reason: 'the shipped spec has more than one dimension');

    // Same specs, same seed: the very same world grows again — determinism.
    await game.world.regenerate(specs);
    await streamIn(game);
    expect(sample(game), equals(before), reason: 'same spec + same seed = same terrain');
    expect(game.world.generators[0].seed, app.game.seed);

    // New knobs under the old world: a different world grows in place.
    await game.world.regenerate(specs, seed: 99);
    await streamIn(game);
    expect(game.world.generators[0].seed, 99);
    expect(sample(game), isNot(equals(before)), reason: 'a new seed re-grows different terrain');

    game.dispose();
  });
}