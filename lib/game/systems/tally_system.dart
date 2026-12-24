import 'package:voxel_game/voxel_game.dart';

// Counts the blocks the player breaks and places and the creatures they fell, kept in the world's save.
class TallySystem extends SavedSystem {
  int broken = 0, placed = 0, felled = 0;

  @override
  String get saveKey => 'tally';

  @override
  void onEvent(VoxelGame game, GameEvent event) {
    switch (event) {
      case BlockBroken():
        broken++;
      case BlockPlaced():
        placed++;
      case MobKilled(byPlayer: true):
        felled++;
      default:
    }
  }

  @override
  Object? save(VoxelGame game) => {'broken': broken, 'placed': placed, 'felled': felled};

  @override
  void restore(VoxelGame game, Object? saved) {
    final s = saved! as Map<String, Object?>;
    broken = s['broken']! as int;
    placed = s['placed']! as int;
    felled = s['felled']! as int;
  }
}
