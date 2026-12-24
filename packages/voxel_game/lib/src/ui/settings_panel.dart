import 'package:flutter/material.dart';

import '../settings/game_settings.dart';
import '../spec/voxel_game_spec.dart';

/// The rows of the player's [GameSettings], for any column: a slider for each
/// value in its range, a switch for each flag. It holds no game: it shows
/// [value] and hands every change to [onChanged], so it serves a running game
/// (`SettingsMenu`) and a screen with none alike.
///
/// What [spec] declares, it offers: the volume only with `SoundSpec.enabled`,
/// the music's only when the game has music, the weather only when its sky
/// has some.
///
/// A pad and the keys work it through the focus (`FocusBridge`): up and down
/// go from row to row, left and right move a slider a step, and pressing a
/// switch flips it.
class SettingsPanel extends StatelessWidget {
  /// The settings [value] of a game of [spec], each change to [onChanged];
  /// with [autofocus], the first row takes the focus.
  const SettingsPanel({
    super.key,
    required this.spec,
    required this.value,
    required this.onChanged,
    this.autofocus = false,
  });

  /// The game they are for.
  final VoxelGameSpec spec;

  /// What is set now.
  final GameSettings value;

  /// Takes a change, with every other value as it was.
  final ValueChanged<GameSettings> onChanged;

  /// Whether the first row takes the focus when the panel is built.
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final sound = spec.sounds;
    String percent(double v) => '${(v * 100).round()} %';
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _slider(
          'Render distance',
          '${value.renderDistance} chunks',
          value.renderDistance.toDouble(),
          GameSettings.minRenderDistance.toDouble(),
          GameSettings.maxRenderDistance.toDouble(),
          GameSettings.maxRenderDistance - GameSettings.minRenderDistance,
          (v) => value.copyWith(renderDistance: v.round()),
          autofocus: autofocus,
        ),
        _slider(
          'Video Memory',
          value.videoMemoryMb >= 1024
              ? '${(value.videoMemoryMb / 1024.0).toStringAsFixed(value.videoMemoryMb % 1024 == 0 ? 0 : 1)} GB'
              : '${value.videoMemoryMb} MB',
          value.videoMemoryMb.toDouble(),
          GameSettings.minVideoMemoryMb.toDouble(),
          GameSettings.maxVideoMemoryMb.toDouble(),
          (GameSettings.maxVideoMemoryMb - GameSettings.minVideoMemoryMb) ~/ 256,
          (v) => value.copyWith(videoMemoryMb: (v / 256).round() * 256),
        ),
        _slider(
          'Look speed',
          '× ${value.lookSpeed.toStringAsFixed(2)}',
          value.lookSpeed,
          GameSettings.minLookSpeed,
          GameSettings.maxLookSpeed,
          ((GameSettings.maxLookSpeed - GameSettings.minLookSpeed) / 0.05).round(),
          (v) => value.copyWith(lookSpeed: (v * 100).round() / 100),
        ),
        _slider(
          'Field of view',
          '${value.fov.round()}°',
          value.fov,
          GameSettings.minFov,
          GameSettings.maxFov,
          (GameSettings.maxFov - GameSettings.minFov).round(),
          (v) => value.copyWith(fov: v.roundToDouble()),
        ),
        if (sound.enabled)
          _slider(
            'Volume',
            percent(value.volume),
            value.volume,
            0.0,
            1.0,
            20,
            (v) => value.copyWith(volume: _hundredths(v)),
          ),
        if (sound.enabled && sound.music != null)
          _slider(
            'Music',
            percent(value.musicVolume),
            value.musicVolume,
            0.0,
            1.0,
            20,
            (v) => value.copyWith(musicVolume: _hundredths(v)),
          ),
        _switch('View bobbing', value.viewBob, (on) => value.copyWith(viewBob: on)),
        _switch('Show FPS', value.showFps, (on) => value.copyWith(showFps: on)),
        if (spec.sky.weather != null) _switch('Weather', value.weather, (on) => value.copyWith(weather: on)),
        _switch('Always day', value.alwaysDay, (on) => value.copyWith(alwaysDay: on)),
        _switch('No enemies', value.noEnemies, (on) => value.copyWith(noEnemies: on)),
        _switch(
          'Infinite chunk visibility',
          value.infiniteVisibility,
          (on) => value.copyWith(infiniteVisibility: on),
        ),
        const Divider(height: 16, color: Color(0x22FFFFFF)),
        _slider(
          'Brightness',
          percent(value.brightness),
          value.brightness,
          0.0,
          1.0,
          20,
          (v) => value.copyWith(brightness: _hundredths(v)),
        ),
        _slider(
          'Shadow quality',
          const ['Off', 'Low', 'Medium', 'High (PCSS)'][value.shadowQuality],
          value.shadowQuality.toDouble(),
          0.0,
          GameSettings.maxShadowQuality.toDouble(),
          GameSettings.maxShadowQuality,
          (v) => value.copyWith(shadowQuality: v.round()),
        ),
        _switch('HDR bloom & lens flare', value.bloom, (on) => value.copyWith(bloom: on)),
        _switch('Eye adaptation', value.autoExposure, (on) => value.copyWith(autoExposure: on)),
        _switch('Volumetric god rays', value.godRays, (on) => value.copyWith(godRays: on)),
        _switch('PBR materials & sky IBL', value.pbrMaterials, (on) => value.copyWith(pbrMaterials: on)),
        _switch('Dynamic lights', value.dynamicLights, (on) => value.copyWith(dynamicLights: on)),
      ],
    );
  }

  static double _hundredths(double v) => (v * 100).round() / 100;

  Widget _slider(
    String label,
    String shown,
    double at,
    double min,
    double max,
    int divisions,
    GameSettings Function(double v) change, {
    bool autofocus = false,
  }) {
    void slide(double v) {
      final next = change(v);
      if (next != value) onChanged(next);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            children: [
              Expanded(child: Text(label)),
              Text(shown, style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()])),
            ],
          ),
        ),
        // The arrows reach a slider as keys it binds itself; a pad's left and
        // right reach it as the focus intent the bridge invokes, so it takes
        // that as its step, and up and down move on as anywhere else.
        Actions(
          actions: {
            DirectionalFocusIntent: CallbackAction<DirectionalFocusIntent>(
              onInvoke: (intent) {
                final step = (max - min) / divisions;
                switch (intent.direction) {
                  case TraversalDirection.left:
                    slide((at - step).clamp(min, max));
                  case TraversalDirection.right:
                    slide((at + step).clamp(min, max));
                  case TraversalDirection.up || TraversalDirection.down:
                    primaryFocus!.focusInDirection(intent.direction);
                }
                return null;
              },
            ),
          },
          child: Slider(value: at, min: min, max: max, divisions: divisions, autofocus: autofocus, onChanged: slide),
        ),
      ],
    );
  }

  Widget _switch(String label, bool on, GameSettings Function(bool on) change) => SwitchListTile(
    dense: true,
    contentPadding: const EdgeInsets.symmetric(horizontal: 8),
    title: Text(label),
    value: on,
    onChanged: (v) => onChanged(change(v)),
  );
}
