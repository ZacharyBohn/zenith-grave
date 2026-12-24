import 'package:voxel_game/voxel_game.dart';

// Double-tap forward to toggle flying: two presses of W within a short window start or stop flight. Only works in Creative mode.
class DoubleTapFlySystem extends GameSystem {
  double _lastForwardPress = -1.0;
  static const double _windowSeconds = 0.3;

  @override
  void tick(VoxelGame game, double dt) {
    if (!game.gameplay || !game.player.spec.creative) return;
    
    final input = game.input;
    final forwardDown = input.down(VoxelAction.moveForward);
    final forwardPressed = input.justPressed(VoxelAction.moveForward);
    
    // Detect double-tap: two presses within the window.
    if (forwardPressed) {
      final now = game.time;
      if (_lastForwardPress >= 0 && now - _lastForwardPress < _windowSeconds) {
        // Toggle flying on/off when creative mode is active and player isn't dead or riding.
        try {
          game.player.flying = !game.player.flying;
          game.notify(game.player.flying ? 'Flying enabled' : 'Flying disabled');
        } catch (e) {
          // Silently fail if not in valid state (dead, riding, etc.)
        }
        _lastForwardPress = -1.0; // Reset after toggling to prevent rapid re-toggling
      } else {
        _lastForwardPress = now;
      }
    } else if (!forwardDown) {
      // Reset when forward is released.
      _lastForwardPress = -1.0;
    }
  }
}
