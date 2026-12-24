import 'package:voxel_game/voxel_game.dart';

import 'tally_system.dart';

// Tells the time of day when the clock action is pressed, as the world's clock option reads it, and the tally.
class ClockSystem extends GameSystem {
  @override
  void tick(VoxelGame game, double dt) {
    if (!game.gameplay || !game.actions.justPressed('clock')) return;
    final minutes = (game.timeOfDay * 24 * 60).floor();
    final h = minutes ~/ 60, m = (minutes % 60).toString().padLeft(2, '0');
    final time = game.worldInfo?.options['clock'] == '12h'
        ? '${(h + 11) % 12 + 1}:$m ${h < 12 ? 'am' : 'pm'}'
        : '$h:$m';
    final t = game.system<TallySystem>();
    game.notify('It is $time · ${t.broken} broken, ${t.placed} placed, ${t.felled} felled in this world');
  }
}
