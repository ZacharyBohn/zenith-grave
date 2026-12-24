import 'package:voxel_game/voxel_game.dart';

// A wave (H): the right arm up over the head for a second, seen in third person and by every other player, and a
// word to the other players of a hosted world: the host's goes to every client, a client's to the host.
class WaveSystem extends GameSystem {
  @override
  void tick(VoxelGame game, double dt) {
    if (!game.gameplay || !game.actions.justPressed('wave')) return;
    game.player.holdPose('wave', 1.0);
    switch (game.session) {
      case null:
        game.notify('Nobody here to wave to: host the world, or join one');
        return;
      case final HostSession host:
        host.broadcast('wave', {'by': GameSession.hostPeer});
      case final client:
        client.sendToHost('wave', const {});
    }
    game.notify('You wave');
  }
}

// A wave heard. On the host it is a client's, passed on to the other clients; on a client, the host says who
// waved. Their name is over their head already; a blessing rides their pose.
void onWaveHeard(VoxelGame game, int from, NetMessage message) {
  final session = game.session!;
  final int by;
  if (session is HostSession) {
    by = from;
    session.broadcast('wave', {'by': from}, except: from);
  } else {
    by = message['by']! as int;
  }
  final who = session.players[by]!;
  game.notify('${who.name}${who.extras['blessed'] == true ? ', blessed by the glow,' : ''} waves');
}
