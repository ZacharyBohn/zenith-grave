import 'package:voxel_game/voxel_game.dart';

// A glowstone is a shrine: the first use on one blesses the player with two more hearts for good, a boost a
// death does not take away, given again when the world loads.
class BlessingSystem extends SavedSystem {
  bool blessed = false;

  void bless(VoxelGame game) {
    if (blessed) {
      game.notify('The glow has blessed you already');
      return;
    }
    blessed = true;
    _give(game);
    game.player.hp = game.player.maxHp;
    game.notify('Blessed by the glow: two more hearts');
  }

  // The other players of a hosted world see it too: it rides the player's pose.
  void _give(VoxelGame game) {
    game.player.boosts['blessing'] = const Boost(maxHp: 4.0);
    game.player.poseExtras['blessed'] = true;
  }

  @override
  String get saveKey => 'blessing';

  @override
  Object? save(VoxelGame game) => blessed;

  @override
  void restore(VoxelGame game, Object? saved) {
    blessed = saved! as bool;
    if (blessed) _give(game);
  }
}

void pray(VoxelGame game, IVec3 cell) => game.system<BlessingSystem>().bless(game);
