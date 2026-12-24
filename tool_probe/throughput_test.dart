import 'package:flutter_test/flutter_test.dart';
import 'package:voxel_game/voxel_game.dart';

import '../lib/game/spec/game_spec.dart' as app;

void main() {
  test('throughput probe', () async {
    for (final r in [2, 4]) {
      final sw = Stopwatch()..start();
      final game = await VoxelGame.startHeadless(app.game, loadRadius: r);
      final startMs = sw.elapsedMilliseconds;
      var frames = 0;
      while (!game.filled && frames < 20000) {
        game.frame(1 / 60);
        if (frames % 50 == 0) await Future<void>.delayed(Duration.zero);
        frames++;
      }
      final total = sw.elapsedMilliseconds;
      final side = 2 * r + 1;
      final cubes = game.world.meshCount;
      print('R=$r start=${startMs}ms fillTotal=${total}ms '
          'meshed=$cubes target=${side * side * side} '
          'usPerCube=${(total * 1000) / (cubes <= 0 ? 1 : cubes)}');
      game.dispose();
    }
  });
}