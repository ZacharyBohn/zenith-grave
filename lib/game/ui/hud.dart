import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:voxel_game/voxel_game.dart';

import '../systems/stamina_system.dart';

/// The kit's HUD with the stamina bar under the hearts plus live telemetry for
/// both custom block-built [CustomShip]s and legacy [Spaceship]s, along with
/// real-time cabin air pressure and vacuum suffocation alerts.
Widget hud(BuildContext context, VoxelGame game) => Stack(
  fit: StackFit.expand,
  children: [
    DefaultHud(
      game,
      bars: [HudBar('Stamina', color: Colors.lightBlueAccent, fill: (game) => game.system<StaminaSystem>().left)],
    ),
    IgnorePointer(child: _AtmosphereBanner(game: game)),
    IgnorePointer(child: _SpaceshipHud(game: game)),
  ],
);

typedef _AtmoSnapshot = ({
  bool inVacuum,
  bool pressurized,
  bool suffocating,
  double pressureKpa,
  String? cabinName,
});

class _AtmosphereBanner extends StatelessWidget {
  const _AtmosphereBanner({required this.game});

  final VoxelGame game;

  _AtmoSnapshot? _select() {
    if (game.player.isDead) return null;
    final cabin = game.playerCabinShip;
    final ridingCustom = game.player.riding is CustomShip ? game.player.riding! as CustomShip : null;
    final ship = ridingCustom ?? cabin;
    // Never show vacuum warnings in creative mode (only show cabin status if sealed).
    if (game.player.spec.creative && (!game.playerInPressurizedCabin || ship == null)) {
      return null;
    }
    if (!game.playerInVacuum && ship == null) return null;
    return (
      inVacuum: game.playerInVacuum,
      pressurized: game.playerInPressurizedCabin,
      suffocating: game.playerSuffocating,
      pressureKpa: game.cabinPressureKpa,
      cabinName: ship?.name,
    );
  }

  @override
  Widget build(BuildContext context) {
    return HudSelector<_AtmoSnapshot?>(
      frames: game.frames,
      select: _select,
      builder: (context, a) {
        if (a == null) return const SizedBox.shrink();
        final danger = a.suffocating;
        final bg = danger ? const Color(0xCC7F1D1D) : const Color(0xB80A1926);
        final border = danger ? const Color(0xFFEF4444) : const Color(0x6634D399);
        final textColor = danger ? const Color(0xFFFECACA) : const Color(0xFF6EE7B7);
        final label = danger
            ? 'VACUUM ${a.pressureKpa.toStringAsFixed(0)} kPa · SUFFOCATING! SEAL HULL / CLOSE SPACE DOOR'
            : (a.pressurized
                ? '${a.cabinName != null ? "${a.cabinName!.toUpperCase()} · " : ""}CABIN PRESSURIZED ${a.pressureKpa.toStringAsFixed(1)} kPa'
                : '${a.cabinName != null ? "${a.cabinName!.toUpperCase()} · " : ""}ATMOSPHERE ${a.pressureKpa.toStringAsFixed(1)} kPa');
        return Align(
          alignment: Alignment.topCenter,
          child: Padding(
            padding: const EdgeInsets.only(top: 14),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: border, width: 1.4),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    danger ? Icons.warning_amber_rounded : Icons.air,
                    size: 16,
                    color: textColor,
                  ),
                  const SizedBox(width: 7),
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.6,
                      color: textColor,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

typedef _ShipSnapshot = ({
  String title,
  bool isCustom,
  double speed,
  double vSpeed,
  double altitude,
  double gravG,
  String gravBody,
  bool inGravityWell,
  String powerText,
  String secondaryLabel,
  String secondaryText,
  double? moonDist,
  bool lift,
  bool main,
  bool retro,
  bool rcs,
  bool hasPower,
  bool canLift,
  bool canMain,
});

class _SpaceshipHud extends StatelessWidget {
  const _SpaceshipHud({required this.game});

  final VoxelGame game;

  _ShipSnapshot? _select() {
    final riding = game.player.riding;
    final moon = game.moon;
    if (riding is CustomShip) {
      final moonDist = moon == null ? null : (riding.position - moon.center).length - moon.spec.halfBlocks;
      final planet = game.world.generator.spec.planet;
      var alt = riding.position.y;
      if (planet != null) {
        final dx = (riding.position.x - planet.cx).abs();
        final dy = (riding.position.y - planet.cy).abs();
        final dz = (riding.position.z - planet.cz).abs();
        alt = math.max(0.0, math.max(dx, math.max(dy, dz)) - planet.halfBlocks);
      }
      final vSpd = riding.velocity.dot(riding.upDir);
      return (
        title: riding.name.toUpperCase(),
        isCustom: true,
        speed: (riding.speed * 10).round() / 10.0,
        vSpeed: (vSpd * 10).round() / 10.0,
        altitude: alt.roundToDouble(),
        gravG: (riding.gravityFactor * 100).round() / 100.0,
        gravBody: riding.gravityBody,
        inGravityWell: riding.inGravityWell,
        powerText: riding.hasPower ? '∞ (${riding.engineCoreCount} core)' : 'NO ENGINE CORE',
        secondaryLabel: 'THR',
        secondaryText: 'V:${riding.ventralThrusterCount}  R:${riding.rearThrusterCount}',
        moonDist: moonDist == null ? null : math.max(0.0, moonDist).roundToDouble(),
        lift: riding.firingUpward,
        main: riding.firingForward,
        retro: riding.firingRetro,
        rcs: riding.firingDownward || riding.firingStrafeLeft || riding.firingStrafeRight,
        hasPower: riding.hasPower,
        canLift: riding.canLift,
        canMain: riding.canThrustForward,
      );
    }
    if (riding is! Spaceship) return null;
    final moonDist = moon == null ? null : (riding.position - moon.center).length - moon.spec.halfBlocks;
    return (
      title: 'SPACESHIP',
      isCustom: false,
      speed: (riding.speed * 10).round() / 10.0,
      vSpeed: (riding.verticalSpeed * 10).round() / 10.0,
      altitude: riding.surfaceAltitude.roundToDouble(),
      gravG: (riding.gravityFactor * 100).round() / 100.0,
      gravBody: riding.gravityBody,
      inGravityWell: riding.inGravityWell,
      powerText: '${((riding.fuel * 10).round() / 10.0).toStringAsFixed(1)} s',
      secondaryLabel: 'RESERVE',
      secondaryText: '${game.player.inventory.countOf(riding.spec.fuelItem)} cells',
      moonDist: moonDist == null ? null : math.max(0.0, moonDist).roundToDouble(),
      lift: riding.firingUpward,
      main: riding.firingForward,
      retro: riding.firingRetro,
      rcs: riding.firingDownward || riding.firingStrafeLeft || riding.firingStrafeRight,
      hasPower: true,
      canLift: true,
      canMain: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    return HudSelector<_ShipSnapshot?>(
      frames: game.frames,
      select: _select,
      builder: (context, s) {
        if (s == null) return const SizedBox.shrink();
        final gravColor = s.inGravityWell ? const Color(0xFF90CDF4) : const Color(0xFFB794F4);
        final vsSign = s.vSpeed >= 0 ? '+' : '';
        return Stack(
          fit: StackFit.expand,
          children: [
            RepaintBoundary(child: CustomPaint(painter: _MoonReticlePainter(game))),
            Positioned(
              left: 14,
              top: 46,
              child: Container(
                width: 266,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: const Color(0xB80A0F1A),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0x4463B3ED)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.rocket_launch, size: 14, color: Color(0xFF63B3ED)),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            s.title,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 1.0,
                              color: Color(0xFF90CDF4),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          s.inGravityWell
                              ? '${s.gravBody.toUpperCase()} ${s.gravG.toStringAsFixed(2)}g'
                              : 'STELLAR PLANE 0.00g',
                          style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: gravColor),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    _row('VEL', '${s.speed.toStringAsFixed(1)} m/s', 'V/S', '$vsSign${s.vSpeed.toStringAsFixed(1)} m/s'),
                    const SizedBox(height: 3),
                    _row(
                      'ALT',
                      '${s.altitude.round()} m',
                      'MOON',
                      s.moonDist == null ? '—' : '${s.moonDist!.round()} m',
                    ),
                    const SizedBox(height: 3),
                    _row(s.isCustom ? 'PWR' : 'FUEL', s.powerText, s.secondaryLabel, s.secondaryText),
                    const SizedBox(height: 7),
                    Wrap(
                      spacing: 5,
                      runSpacing: 4,
                      children: [
                        _pill('LIFT', s.lift, s.canLift ? const Color(0xFFF6AD55) : const Color(0xFFEF4444)),
                        _pill('MAIN', s.main, s.canMain ? const Color(0xFF38BDF8) : const Color(0xFFEF4444)),
                        _pill('RETRO', s.retro, const Color(0xFFFBD38D)),
                        _pill('RCS', s.rcs, const Color(0xFF9AE6B4)),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 156,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: const Color(0x88080C14),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    s.isCustom
                        ? 'Space Lift · W Main · S Retro · A/D Strafe · Shift Down · Mouse Aim · V Cam · X / Ctrl Stand Up'
                        : 'Space Lift · W Main · S Retro · A/D Strafe · Shift Down · Mouse Aim · V Cam · X / Ctrl Exit',
                    style: const TextStyle(fontSize: 11, color: Color(0xDDE2E8F0)),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  static Widget _row(String k1, String v1, String k2, String v2) => Row(
    children: [
      Expanded(
        child: Text.rich(
          TextSpan(
            children: [
              TextSpan(text: '$k1 ', style: const TextStyle(fontSize: 10.5, color: Colors.white54)),
              TextSpan(
                text: v1,
                style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: Colors.white),
              ),
            ],
          ),
        ),
      ),
      Expanded(
        child: Text.rich(
          TextSpan(
            children: [
              TextSpan(text: '$k2 ', style: const TextStyle(fontSize: 10.5, color: Colors.white54)),
              TextSpan(
                text: v2,
                style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: Colors.white),
              ),
            ],
          ),
          textAlign: TextAlign.right,
        ),
      ),
    ],
  );

  static Widget _pill(String label, bool active, Color color) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: active ? color.withValues(alpha: 0.28) : const Color(0x22FFFFFF),
      borderRadius: BorderRadius.circular(4),
      border: Border.all(color: active ? color : const Color(0x28FFFFFF)),
    ),
    child: Text(
      label,
      style: TextStyle(
        fontSize: 9.5,
        fontWeight: FontWeight.w800,
        color: active ? color : Colors.white38,
      ),
    ),
  );
}

class _MoonReticlePainter extends CustomPainter {
  _MoonReticlePainter(this.game) : super(repaint: game.frames);

  final VoxelGame game;

  @override
  void paint(Canvas canvas, Size size) {
    final moon = game.moon;
    final riding = game.player.riding;
    final Vector3 shipPos;
    if (riding is Spaceship) {
      shipPos = riding.position;
    } else if (riding is CustomShip) {
      shipPos = riding.position;
    } else {
      return;
    }
    if (moon == null) return;
    final cam = game.camera();
    final pt = cam.worldToScreen(moon.center, size);
    if (pt == null) return;
    final dist = math.max(0.0, (shipPos - moon.center).length - moon.spec.halfBlocks).round();
    final paint = Paint()
      ..color = const Color(0xCC63B3ED)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6;
    const r = 11.0;
    final path = Path()
      ..moveTo(pt.dx, pt.dy - r)
      ..lineTo(pt.dx + r, pt.dy)
      ..lineTo(pt.dx, pt.dy + r)
      ..lineTo(pt.dx - r, pt.dy)
      ..close();
    canvas.drawPath(path, paint);

    final tp = TextPainter(
      text: TextSpan(
        text: 'MOON ${dist}m',
        style: const TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          color: Color(0xEE90CDF4),
          shadows: [Shadow(offset: Offset(1, 1), blurRadius: 2)],
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(pt.dx - tp.width / 2, pt.dy + r + 3));
    tp.dispose();
  }

  @override
  bool shouldRepaint(_MoonReticlePainter old) => !identical(old.game, game);
}
