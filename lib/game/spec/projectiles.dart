import 'package:voxel_game/voxel_game.dart';

// The kit's fireball, burning the player through the game's own effect as well as any creature it hits.
const wispFire = ProjectileSpec(
  kind: 'fire',
  speed: 16.0,
  gravity: 0.0,
  damage: 3.0,
  radius: 0.25,
  thickness: 0.4,
  length: 0.4,
  color: 0xFF5A0D,
  glow: true,
  light: 4.0,
  trail: 1.6,
  burns: 4.0,
  onHit: HitEffect('burning', seconds: 4.0),
);
