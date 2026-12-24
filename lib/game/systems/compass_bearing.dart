import 'package:voxel_game/voxel_game.dart';
import 'dart:math' as math;

// The yaw is 0 facing −z, which this world calls north, and grows turning left (towards −x, the west).
void compassBearing(VoxelGame game, ItemType compass) {
  final p = game.player;
  const points = ['north', 'west', 'south', 'east'];
  final quarter = ((p.yaw / (math.pi / 2)).round() % 4 + 4) % 4;
  final at = IVec3.floor(p.position);
  game.notify('Facing ${points[quarter]} at ${at.x}, ${at.y}, ${at.z}');
  // A pale blue flash two metres ahead, where the player looks: a pulse is a see-through sphere, so it shows from outside.
  game.pulse(p.eyePosition + p.forward * 2.0, 0x80BFFF, 0.75);
}
