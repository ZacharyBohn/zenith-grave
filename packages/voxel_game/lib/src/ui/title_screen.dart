import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:gamepads/gamepads.dart';
import 'package:sound_recipes/sound_recipes.dart';

import '../audio/game_music.dart';
import '../settings/game_settings.dart';
import '../settings/settings_store.dart';
import '../spec/music_spec.dart';
import '../spec/title_spec.dart';
import '../spec/voxel_game_spec.dart';
import '../world/world_save.dart';
import 'credits_roll.dart';
import 'focus_bridge.dart';
import 'screen_focus.dart';
import 'settings_panel.dart';
import 'title_choice.dart';
import 'world_list.dart';

enum _Panel { menu, worlds, multiplayer, settings, credits }

/// The title [menu] declares, with no game running: Play (the [WorldList]),
/// Multiplayer (host a world of the list, or join an address), Settings (the
/// [SettingsPanel], read from and written to [settings] directly), Credits,
/// and Quit when [onQuit] is given. What the player picks goes to [onChoice];
/// [status] says why the last pick came back (a host that did not answer).
/// Under it plays the track [menu] names (`TitleSpec.music`), on an audio
/// device of its own that closes with the screen, before a world opens its
/// own.
///
/// A pad and the keys work it through Flutter's focus, as they work a game's
/// screens: each panel sits in a [ScreenFocus], so it opens with a focus and
/// draws it; the dpad and the left stick move it, A presses, B backs out a
/// level (a panel for the menu, the new-world form for the list), and a
/// dialog or a dropdown's menu over the title is worked the same way. The
/// keys need no bridge here, since nothing above the title takes them: the
/// app's own shortcuts (`WidgetsApp.defaultShortcuts`) make the arrows,
/// Enter, Space and Esc the same intents, and leave a text field its caret
/// and its Space. The pad is [pad]'s, read through a [FocusBridge].
class TitleScreen extends StatefulWidget {
  /// The title of a game of [spec].
  const TitleScreen({
    super.key,
    required this.spec,
    required this.menu,
    required this.saves,
    required this.settings,
    required this.onChoice,
    this.onQuit,
    this.status,
    this.pad,
  });

  /// The game.
  final VoxelGameSpec spec;

  /// The title, declared.
  final TitleSpec menu;

  /// The worlds.
  final WorldSaves saves;

  /// The player's settings, the file the game reads them from.
  final SettingsStore settings;

  /// Takes the world to play, host or join.
  final ValueChanged<TitleChoice> onChoice;

  /// Quit; no Quit when null.
  final VoidCallback? onQuit;

  /// A line under the menu, or none.
  final String? status;

  /// The pads that work the title, listened to while it is up: every pad
  /// the device hears (`Gamepads.normalizedEvents`) when null, and a test's
  /// own events when it hands them.
  final Stream<NormalizedGamepadEvent>? pad;

  @override
  State<TitleScreen> createState() => _TitleScreenState();
}

class _TitleScreenState extends State<TitleScreen> {
  _Panel _panel = _Panel.menu;
  late GameSettings _settings = widget.settings.read(GameSettings.of(widget.spec));
  Timer? _settingsWrite;
  final TextEditingController _address = TextEditingController();
  String? _host;
  // What the join form picked of the options it offers (`WorldOption.join`).
  late final Map<String, String> _joinOptions = {
    for (final o in widget.menu.worldOptions)
      if (o.join) o.id: o.first,
  };
  // Asked once, when Multiplayer first opens.
  late final Future<List<NetworkInterface>> _interfaces = NetworkInterface.list(type: InternetAddressType.IPv4);

  SoundBank? _bank;
  GameMusic? _music;

  // Scoped to the navigator, so a dialog or a dropdown's menu over the title
  // is worked by the pad too.
  FocusBridge? _bridge;
  late final StreamSubscription<NormalizedGamepadEvent> _pad;

  static final RegExp _addressPattern = RegExp(r'^[A-Za-z0-9.\-]+(:\d{1,5})?$');

  @override
  void initState() {
    super.initState();
    _pad = (widget.pad ?? Gamepads.normalizedEvents).listen((event) => _bridge!.onPad(event));
    final track = widget.menu.music;
    if (track == null) return;
    final music = widget.spec.sounds.music;
    if (music == null || !music.tracks.containsKey(track)) {
      throw ArgumentError.value(track, 'TitleSpec.music', 'no such track');
    }
    if (widget.spec.sounds.enabled) unawaited(_play(music, track));
  }

  // The audio device alone: the title plays no sound but its music.
  Future<void> _play(MusicSpec music, String track) async {
    final bank = SoundBank(recipes: const {});
    await bank.init();
    if (!mounted) return bank.dispose();
    _bank = bank;
    _music = GameMusic(music, _settings)..play(track);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bridge ??= FocusBridge(Navigator.of(context).focusNode);
  }

  @override
  void dispose() {
    _pad.cancel();
    _bridge!.dispose();
    _flushSettings();
    _address.dispose();
    _music?.close();
    _bank?.dispose();
    super.dispose();
  }

  // A slider writes once it comes to rest, as in the game.
  void _changeSettings(GameSettings value) {
    setState(() => _settings = value);
    _music?.follow(value);
    _settingsWrite?.cancel();
    _settingsWrite = Timer(const Duration(milliseconds: 500), () => widget.settings.write(value));
  }

  void _flushSettings() {
    if (_settingsWrite?.isActive ?? false) widget.settings.write(_settings);
    _settingsWrite?.cancel();
  }

  void _open(_Panel panel) {
    if (_panel == _Panel.settings) _flushSettings();
    setState(() => _panel = panel);
  }

  // A panel's own back (B, Esc) is its Back; the menu has none.
  void _back() {
    if (_panel != _Panel.menu) _open(_Panel.menu);
  }

  @override
  Widget build(BuildContext context) {
    // Material under it all: the menu's text is not a stray Text's.
    return Material(
      type: MaterialType.transparency,
      child: Actions(
        actions: {DismissIntent: CallbackAction<DismissIntent>(onInvoke: (_) => _back())},
        child: Stack(
          fit: StackFit.expand,
          children: [
            widget.menu.background?.call(context) ?? const _Dusk(),
            SafeArea(
              child: Center(
                // Keyed by the panel, so each opens on a focus of its own.
                child: KeyedSubtree(
                  key: ValueKey(_panel),
                  child: ScreenFocus(child: _panelWidget()),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _panelWidget() => switch (_panel) {
    _Panel.menu => _menu(),
    _Panel.worlds => _framed(
      'Worlds',
      WorldList(
        saves: widget.saves,
        modes: widget.menu.modes,
        options: widget.menu.worldOptions,
        onPlay: (slot) => widget.onChoice(PlayWorld(slot)),
        onBack: () => _open(_Panel.menu),
      ),
      width: 560,
    ),
    _Panel.multiplayer => _framed('Multiplayer', _multiplayer()),
    _Panel.settings => _framed(
      'Settings',
      Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(
            child: SingleChildScrollView(
              child: SettingsPanel(spec: widget.spec, value: _settings, onChanged: _changeSettings, autofocus: true),
            ),
          ),
          const SizedBox(height: 8),
          FilledButton(onPressed: () => _open(_Panel.menu), child: const Text('Done')),
        ],
      ),
    ),
    _Panel.credits => _framed(null, CreditsRoll(lines: widget.menu.credits, onBack: () => _open(_Panel.menu))),
  };

  Widget _menu() {
    const shadow = [Shadow(color: Colors.black54, offset: Offset(0, 3), blurRadius: 10)];
    final menu = widget.menu, quit = widget.onQuit;
    Widget button(
      String label,
      VoidCallback onPressed, {
      IconData? icon,
      bool primary = false,
      bool autofocus = false,
    }) {
      final style = primary
          ? FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(46),
              backgroundColor: const Color(0xFF38A169),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, letterSpacing: 0.3),
            )
          : FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(44),
              backgroundColor: const Color(0x26FFFFFF),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
                side: const BorderSide(color: Color(0x28FFFFFF)),
              ),
              textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500, letterSpacing: 0.2),
            );
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: icon != null
            ? FilledButton.icon(
                autofocus: autofocus,
                style: style,
                onPressed: onPressed,
                icon: Icon(icon, size: 18),
                label: Text(label),
              )
            : FilledButton(
                autofocus: autofocus,
                style: style,
                onPressed: onPressed,
                child: Text(label),
              ),
      );
    }

    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: Container(
          decoration: BoxDecoration(
            color: const Color(0xCC121722),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: const Color(0x2AFFFFFF)),
            boxShadow: const [
              BoxShadow(color: Color(0x66000000), blurRadius: 32, offset: Offset(0, 14)),
            ],
          ),
          padding: const EdgeInsets.fromLTRB(26, 28, 26, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  menu.name,
                  maxLines: 1,
                  softWrap: false,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 34,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.6,
                    color: Colors.white,
                    shadows: shadow,
                  ),
                ),
              ),
              if (menu.tagline case final t?) ...[
                const SizedBox(height: 6),
                Text(
                  t,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 14, color: Color(0xB8E2E8F0)),
                ),
              ],
              const SizedBox(height: 18),
              Container(
                height: 2,
                margin: const EdgeInsets.symmetric(horizontal: 48),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    colors: [Colors.transparent, Color(0x9938A169), Colors.transparent],
                  ),
                ),
              ),
              const SizedBox(height: 20),
              button('Play', () => _open(_Panel.worlds), icon: Icons.play_arrow_rounded, primary: true, autofocus: true),
              if (menu.credits.isNotEmpty) button('Credits', () => _open(_Panel.credits), icon: Icons.info_outline_rounded),
              if (quit != null) button('Quit', quit, icon: Icons.power_settings_new_rounded),
              if (widget.status case final s?) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: const Color(0x28F59E0B),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: const Color(0x55F59E0B)),
                  ),
                  child: Text(
                    s,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Color(0xFFFCD34D), fontSize: 13),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _multiplayer() {
    final worlds = widget.saves.worlds();
    final host = worlds.any((w) => w.slot == _host) ? _host : worlds.firstOrNull?.slot;
    final address = _address.text.trim();
    final port = widget.menu.port;
    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Host a world on port $port', style: const TextStyle(fontWeight: FontWeight.bold)),
          if (worlds.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text('No worlds yet: make one under Play.'),
            )
          else
            DropdownButton<String>(
              value: host,
              isExpanded: true,
              items: [for (final w in worlds) DropdownMenuItem(value: w.slot, child: Text(w.name))],
              onChanged: (slot) => setState(() => _host = slot),
            ),
          _Addresses(_interfaces),
          const SizedBox(height: 8),
          FilledButton(
            autofocus: true,
            onPressed: host == null ? null : () => widget.onChoice(PlayWorld(host, hostPort: port)),
            child: const Text('Host'),
          ),
          const SizedBox(height: 20),
          const Text('Join a world', style: TextStyle(fontWeight: FontWeight.bold)),
          TextField(
            controller: _address,
            decoration: InputDecoration(labelText: 'Address', hintText: '192.168.0.10 or 192.168.0.10:$port'),
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _join(),
          ),
          for (final o in widget.menu.worldOptions)
            if (o.join)
              DropdownButtonFormField<String>(
                initialValue: _joinOptions[o.id],
                decoration: InputDecoration(labelText: o.label),
                items: [for (final c in o.choices.entries) DropdownMenuItem(value: c.key, child: Text(c.value))],
                onChanged: (v) => setState(() => _joinOptions[o.id] = v!),
              ),
          const SizedBox(height: 8),
          FilledButton(onPressed: _addressPattern.hasMatch(address) ? _join : null, child: const Text('Join')),
          const SizedBox(height: 8),
          OutlinedButton(onPressed: () => _open(_Panel.menu), child: const Text('Back')),
        ],
      ),
    );
  }

  void _join() {
    final address = _address.text.trim();
    if (!_addressPattern.hasMatch(address)) return;
    widget.onChoice(
      JoinHost(address.contains(':') ? address : '$address:${widget.menu.port}', options: Map.of(_joinOptions)),
    );
  }

  Widget _framed(String? title, Widget child, {double width = 460}) => Padding(
    padding: const EdgeInsets.all(16),
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: width),
      child: Container(
        decoration: BoxDecoration(
          color: const Color(0xE8141926),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: const Color(0x28FFFFFF)),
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
                if (title != null) ...[
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 21,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.4,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Divider(height: 1, color: Color(0x22FFFFFF)),
                  const SizedBox(height: 14),
                ],
                Flexible(child: child),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

/// Where others reach this machine: its IPv4 addresses on the local network.
class _Addresses extends StatelessWidget {
  const _Addresses(this.interfaces);

  final Future<List<NetworkInterface>> interfaces;

  @override
  Widget build(BuildContext context) => FutureBuilder<List<NetworkInterface>>(
    future: interfaces,
    builder: (context, snap) {
      final found = [for (final i in snap.data ?? const <NetworkInterface>[]) ...i.addresses.map((a) => a.address)];
      if (found.isEmpty) return const SizedBox.shrink();
      return Text('Others join at ${found.join(' or ')}', style: const TextStyle(fontSize: 13, color: Colors.white70));
    },
  );
}

/// The menu's default ground: a twilight sky with subtle atmospheric depth.
class _Dusk extends StatelessWidget {
  const _Dusk();

  @override
  Widget build(BuildContext context) => const DecoratedBox(
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xFF090F24), Color(0xFF162749), Color(0xFF28486B), Color(0xFFB56E4A)],
        stops: [0.0, 0.38, 0.72, 1.0],
      ),
    ),
  );
}
