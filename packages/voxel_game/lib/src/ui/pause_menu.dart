import 'package:flutter/material.dart';

import '../core/voxel_game.dart';
import 'game_screen.dart';

/// The game menu (`PauseScreen`): resume, the settings (`SettingsScreen`), a
/// button for each of the game's own screens it lists (`ScreenSpec.listedIn`), and
/// quit when there is somewhere to quit to. It opens on Resume. The world keeps running behind it; a press of pause
/// resumes too.
class PauseMenu extends StatelessWidget {
  /// The menu of [game]; [onQuit] is its Quit, shown only when given.
  const PauseMenu(this.game, {super.key, this.onQuit});

  /// The game.
  final VoxelGame game;

  /// Called by Quit; no Quit when null.
  final VoidCallback? onQuit;

  @override
  Widget build(BuildContext context) {
    final quit = onQuit;
    final secondaryStyle = OutlinedButton.styleFrom(
      minimumSize: const Size.fromHeight(42),
      foregroundColor: Colors.white,
      backgroundColor: const Color(0x18FFFFFF),
      side: const BorderSide(color: Color(0x28FFFFFF)),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
    );
    return ColoredBox(
      color: const Color(0x88080B12),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 280, maxWidth: 320),
          child: Container(
            decoration: BoxDecoration(
              color: const Color(0xE8141926),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0x2AFFFFFF)),
              boxShadow: const [
                BoxShadow(color: Color(0x77000000), blurRadius: 28, offset: Offset(0, 12)),
              ],
            ),
            child: Material(
              type: MaterialType.transparency,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(22, 22, 22, 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'Game menu',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.4,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 12),
                    const Divider(height: 1, color: Color(0x22FFFFFF)),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      autofocus: true,
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(44),
                        backgroundColor: const Color(0xFF38A169),
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                      ),
                      onPressed: game.closeScreen,
                      icon: const Icon(Icons.play_arrow_rounded, size: 19),
                      label: const Text('Resume'),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      style: secondaryStyle,
                      onPressed: () => game.openScreen(const SettingsScreen()),
                      icon: const Icon(Icons.tune_rounded, size: 17),
                      label: const Text('Settings'),
                    ),
                    for (final e in game.spec.screens.entries)
                      if (e.value.listedIn(game)) ...[
                        const SizedBox(height: 8),
                        OutlinedButton(
                          style: secondaryStyle,
                          onPressed: () => game.openScreen(DeclaredScreen(e.key)),
                          child: Text(e.value.menu!),
                        ),
                      ],
                    if (quit != null) ...[
                      const SizedBox(height: 12),
                      const Divider(height: 1, color: Color(0x1EFFFFFF)),
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        style: secondaryStyle.copyWith(
                          foregroundColor: const WidgetStatePropertyAll(Color(0xFFFCA5A5)),
                          side: const WidgetStatePropertyAll(BorderSide(color: Color(0x44EF4444))),
                        ),
                        onPressed: quit,
                        icon: const Icon(Icons.exit_to_app_rounded, size: 17),
                        label: const Text('Quit'),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
