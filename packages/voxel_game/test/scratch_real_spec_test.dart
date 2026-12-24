import 'package:flutter_test/flutter_test.dart';
import 'package:voxel_game/voxel_game.dart';

import '../../../lib/game/spec/game_spec.dart' as app; // the app's own spec, three levels up

void main() {
  test('the real spec starts headlessly', () async {
    final sw = Stopwatch()..start();
    final game = await VoxelGame.startHeadless(app.game);
    print('started in ${sw.elapsedMilliseconds}ms R=${game.world.loadRadius}');
    for (var i = 0; i < 3000 && !game.filled; i++) {
      game.frame(1 / 60);
      await Future<void>.delayed(Duration.zero);
    }
    print('filled=${game.filled} after ${sw.elapsedMilliseconds}ms '
        'meshes=${game.world.meshCount} chunks=${game.world.loadedChunkCount}');
    expect(game.ready, isTrue);
    game.dispose();
  });
}
