// A small voxel sandbox: `flutter run -d macos`. The declaration lives in
// lib/game/spec/; the systems in lib/game/systems/; the HUD bits in lib/game/ui/.
import 'package:flutter/widgets.dart';
import 'package:voxel_game/voxel_game.dart';

import 'game/spec/game_spec.dart';
import 'game/ui/hud.dart';

// The title lists the worlds; all worlds are cubic planets. One made Creative
// flies (F, or the ✈ button on a phone). The kit's HUD carries a bar of the
// game's own: the stamina a run spends.
void main() => runVoxelGame(
      game,
      title: 'Zenith Grave',
      menu: const String.fromEnvironment('VOXEL_AUTO_PLAY') == '1'
          ? null
          : TitleSpec(
              name: 'Zenith Grave',
              background: (_) => Image.asset('assets/title_bg.jpg', fit: BoxFit.cover),
              worldOptions: const [
                WorldOption(
                  'worldgen',
                  label: 'World type',
                  choices: {
                    'default': 'Standard Planet',
                    'flat_world': 'Flat World',
                    'flat': 'Flat Planet (20×20)',
                  },
                ),
                WorldOption('clock', label: 'Clock', choices: {'24h': '24-hour clock', '12h': '12-hour clock'}),
              ],
            ),
      hud: hud,
    );
