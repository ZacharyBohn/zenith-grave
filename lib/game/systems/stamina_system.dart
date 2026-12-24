import 'dart:math' as math;

import 'package:voxel_game/voxel_game.dart';

// Stamina: a run spends it in six seconds and rest fills it in four. Spent, the player cannot run (a sprint veto)
// until it is back to a fifth. Its bar is in the HUD (`main` above).
class StaminaSystem extends GameSystem {
  double left = 1.0;
  bool _spent = false;

  @override
  void tick(VoxelGame game, double dt) {
    final p = game.player;
    p.sprintVetoes.putIfAbsent(
      'stamina',
      () =>
          () => _spent,
    );
    p.dodgeVetoes.putIfAbsent(
      'stamina',
      () =>
          () => !p.spec.creative && left < 0.45,
    );
    if (p.justDodged && !p.spec.creative) {
      left = math.max(left - 0.50, 0.0);
    }
    left = p.sprinting ? math.max(left - dt / 6.0, 0.0) : math.min(left + dt / 4.0, 1.0);
    if (left <= 0.0) _spent = true;
    if (left >= 0.2) _spent = false;
  }
}
