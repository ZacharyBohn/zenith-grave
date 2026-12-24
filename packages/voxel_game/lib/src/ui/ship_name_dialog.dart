import 'package:flutter/material.dart';

import '../core/voxel_game.dart';

/// Modal dialog opened when the player places a `ship_core` block so they can
/// name their custom spacecraft.
class ShipNameDialog extends StatefulWidget {
  const ShipNameDialog({
    super.key,
    required this.game,
    required this.shipUuid,
    required this.initialName,
  });

  final VoxelGame game;
  final String shipUuid;
  final String initialName;

  @override
  State<ShipNameDialog> createState() => _ShipNameDialogState();
}

class _ShipNameDialogState extends State<ShipNameDialog> {
  late final TextEditingController _controller = TextEditingController(text: widget.initialName);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _confirm() {
    final text = _controller.text.trim();
    if (text.isNotEmpty) {
      widget.game.renameShip(widget.shipUuid, text);
    }
    widget.game.closeScreen();
  }

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: const Color(0x99050912),
      child: Center(
        child: Material(
          color: const Color(0xEE0D1524),
          borderRadius: BorderRadius.circular(14),
          elevation: 16,
          child: Container(
            width: 360,
            padding: const EdgeInsets.all(22),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: const Color(0x6638D4F0), width: 1.5),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Row(
                  children: [
                    Icon(Icons.rocket_launch, color: Color(0xFF38D4F0), size: 20),
                    SizedBox(width: 8),
                    Text(
                      'NAME YOUR SPACESHIP',
                      style: TextStyle(
                        color: Color(0xFF90CDF4),
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.1,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                const Text(
                  'All connected ship blocks are registered to this Ship Core. Add an Engine Core, Ventral & Rear Thrusters, a Driver Seat, and an airtight hull + Space Door to launch.',
                  style: TextStyle(color: Color(0xB3E2E8F0), fontSize: 12, height: 1.35),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _controller,
                  autofocus: true,
                  maxLength: 28,
                  style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w600),
                  decoration: InputDecoration(
                    counterStyle: const TextStyle(color: Colors.white38, fontSize: 11),
                    filled: true,
                    fillColor: const Color(0xFF172236),
                    hintText: 'Enter ship name...',
                    hintStyle: const TextStyle(color: Colors.white38),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: const BorderSide(color: Color(0x5538D4F0)),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: const BorderSide(color: Color(0xFF38D4F0), width: 1.5),
                    ),
                  ),
                  onSubmitted: (_) => _confirm(),
                ),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: widget.game.closeScreen,
                      child: const Text('Keep Default', style: TextStyle(color: Colors.white60)),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF0284C7),
                        foregroundColor: Colors.white,
                      ),
                      onPressed: _confirm,
                      child: const Text('Confirm Name'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
