import 'package:flutter/material.dart';

import '../core/voxel_game.dart';
import 'hud_selector.dart';
import 'load_progress.dart';
import 'loading_stage.dart';

/// Builds what shows while a `VoxelGameWidget` loads: called when the [stage]
/// changes, never with [LoadingStage.playing]. [game] is null while
/// [LoadingStage.starting]; after it, a piece that shows its progress watches
/// it through a [HudSelector] on [VoxelGame.frames]. [progress] carries the
/// step being worked on during starting ([LoadProgress]).
typedef LoadingBuilder = Widget Function(BuildContext context, LoadingStage stage, VoxelGame? game, LoadProgress progress);

/// The kit's loading screen: what the widget waits for and, while the window
/// fills, how many of its chunks have a mesh. Pass your own [LoadingBuilder]
/// to replace it.
class LoadingScreen extends StatelessWidget {
  /// The screen of [stage], for [game] (null while it starts), showing the
  /// step [progress] announces.
  const LoadingScreen(this.stage, this.game, this.progress, {super.key})
    : assert(stage != LoadingStage.playing, 'the game is shown, not loading'),
      assert((game == null) == (stage == LoadingStage.starting), 'a game exists once it has started');

  /// A [LoadingBuilder] of this screen.
  static Widget builder(BuildContext context, LoadingStage stage, VoxelGame? game, LoadProgress progress) =>
      LoadingScreen(stage, game, progress);

  /// The stage shown.
  final LoadingStage stage;

  /// The game being loaded; null while it starts.
  final VoxelGame? game;

  /// The step being worked on while the game starts.
  final LoadProgress progress;

  static String _label(LoadingStage stage) => switch (stage) {
    LoadingStage.starting => 'Starting...',
    LoadingStage.filling => 'Generating the world...',
    LoadingStage.warming => 'Preparing the renderer...',
    LoadingStage.playing => throw ArgumentError.value(stage, 'stage', 'the game is shown, not loading'),
  };

  // The small grey line under the label: what step runs now, with its own X/Y
  // when there is a number to count.
  static const _detailStyle = TextStyle(fontSize: 12, color: Color(0xFF8A94A6), height: 1.4);

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: const Color(0xFF0E1420),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_label(stage)),
            const SizedBox(height: 6),
            _detail(),
            const SizedBox(height: 12),
            SizedBox(
              width: 240,
              child: stage == LoadingStage.filling
                  ? HudSelector(
                      frames: game!.frames,
                      select: () => _filled(game!),
                      builder: (context, value) => LinearProgressIndicator(value: value),
                    )
                  : const LinearProgressIndicator(),
            ),
          ],
        ),
      ),
    );
  }

  // The grey detail line of the stage: while starting, the step announced;
  // while filling, how many cubes of the window have a mesh (the same X/Y the
  // bar counts); while warming, nothing countable — the label says it all.
  Widget _detail() {
    if (stage == LoadingStage.filling) {
      return HudSelector(
        frames: game!.frames,
        select: () => _meshed(game!),
        builder: (context, value) => Text(value, style: _detailStyle),
      );
    }
    if (stage != LoadingStage.starting) return const SizedBox.shrink();
    return ValueListenableBuilder<String?>(
      valueListenable: progress.listenable,
      builder: (context, step, _) => Text(step ?? 'Preparing the engine...', style: _detailStyle),
    );
  }

  /// The share of the window's cubes with a mesh, 0..1. Cubic chunks (ADR-003)
  /// stream a full 3D window around the player, so its total is side cubed —
  /// not the old column count, which saturated the bar at a fifth of it.
  static double _filled(VoxelGame game) {
    final side = 2 * game.world.loadRadius + 1;
    return (game.world.meshCount / (side * side * side)).clamp(0.0, 1.0);
  }

  /// 'Meshed X / Y cubes': how much of the window has a mesh, X over the same
  /// total [_filled] divides by.
  static String _meshed(VoxelGame game) {
    final side = 2 * game.world.loadRadius + 1;
    return 'Meshed ${game.world.meshCount} / ${side * side * side} cubes';
  }
}