import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';
import 'package:voxel_game/voxel_game.dart';

import '../lib/game/spec/game_spec.dart' as app;

void main() {
  test('worker-pool streaming throughput at R=16', () async {
    final spec = app.game;
    final blocks = spec.buildBlocks();
    final world = GameWorld(
      blocks,
      spec.dimensionWorlds,
      spec.seed,
      loadRadius: 16,
      liquids: spec.liquids,
    );
    await world.start(); // worker isolates, as on the desktop
    final focus = Vector3(8.0, 48.0, 8.0);
    final sw = Stopwatch()..start();
    var ticks = 0;
    while (sw.elapsedMilliseconds < 20000) {
      try {
        world.update(focus); // the view wants a GPU; streaming counts anyway
      } catch (_) {}
      await Future<void>.delayed(const Duration(milliseconds: 16));
      if (++ticks % 120 == 0) {
        print('t=${(sw.elapsedMilliseconds / 1000).toStringAsFixed(1)}s '
            'loaded=${world.loadedChunkCount}');
      }
    }
    const window = 33 * 33 * 33;
    final rate = world.loadedChunkCount / (sw.elapsedMilliseconds / 1000);
    print('RESULT loaded=${world.loadedChunkCount} in ${sw.elapsedMilliseconds}ms '
        'rate=${rate.toStringAsFixed(1)}/s window=$window');
    world.dispose();
  });
}