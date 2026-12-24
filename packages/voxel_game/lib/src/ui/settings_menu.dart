import 'package:flutter/material.dart';

import '../core/voxel_game.dart';
import '../settings/game_settings.dart';
import 'game_screen.dart';
import 'settings_panel.dart';

/// The settings screen (`SettingsScreen`): the [SettingsPanel] of [game]'s
/// settings, each change put in force at once (`VoxelGame.applySettings`),
/// and Done back to the game menu. It opens on the first row. The world keeps running behind it, so a
/// change shows as it is made.
class SettingsMenu extends StatelessWidget {
  /// The settings of [game].
  const SettingsMenu(this.game, {super.key});

  /// The game.
  final VoxelGame game;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: const Color(0x88080B12),
      child: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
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
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text(
                        'Settings',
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
                      const SizedBox(height: 10),
                      // A phone held sideways is short: the rows scroll, the title and Done stay.
                      Flexible(
                        child: SingleChildScrollView(
                          child: ValueListenableBuilder<GameSettings>(
                            valueListenable: game.settings,
                            builder: (context, value, _) => SettingsPanel(
                              spec: game.spec,
                              value: value,
                              onChanged: game.applySettings,
                              autofocus: true,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      FilledButton(
                        style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(42),
                          backgroundColor: const Color(0xFF38A169),
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                        onPressed: () => game.openScreen(const PauseScreen()),
                        child: const Text('Done'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
