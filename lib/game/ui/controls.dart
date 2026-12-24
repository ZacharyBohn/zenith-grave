import 'package:flutter/material.dart';
import 'package:voxel_game/voxel_game.dart';

Widget controlsScreen(BuildContext context, VoxelGame game) => ColoredBox(
  color: const Color(0x88080B12),
  child: Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 520),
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
            padding: const EdgeInsets.all(22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Controls',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: Colors.white),
                ),
                const SizedBox(height: 12),
                const Divider(height: 1, color: Color(0x22FFFFFF)),
                const SizedBox(height: 14),
                const Text(
                  'WASD walk (double-tap W sprint) · Space jump · Shift run / fly down · Ctrl sneak\n'
                  'Left click mine and hit · Right click place, use, eat, wear\n'
                  'E bag · Q drop · V view · Esc menu\n'
                  'F2 Terrain Playground (live terrain tuning, presets, Cubic Planets & Spaceship grant)\n'
                  'Spaceship Building: place Scaffolds, build a sealed Steel + Glass + Space Door hull on them, add Ship Core (names the ship), Engine Core (infinite power), Ventral & Rear Thrusters, and a Driver Seat · Right click Driver Seat to launch · Space Lift · W/S Main/Retro · A/D Strafe · Shift Down · Mouse Aim · V Cam · X/Ctrl Stand Up inside cabin\n'
                  'G glide, with a glider in the bag · Double-tap Space or F toggle flight (Creative: Space up, Shift down, double-tap W 2.5x speed)\n'
                  'T the time · F1 these controls · Right click a glowstone to pray\n'
                  'H wave (an arm up in third person; a word to the other players, in a hosted world)\n'
                  'A phone: a stick at the left, the world is the button',
                  style: TextStyle(height: 1.5, color: Color(0xDDE2E8F0)),
                ),
                const SizedBox(height: 16),
                FilledButton(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(42),
                    backgroundColor: const Color(0xFF38A169),
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  onPressed: game.closeScreen,
                  child: const Text('Back to the game'),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  ),
);
