import 'package:flutter/foundation.dart';

/// What a loading screen reports it is doing while its game starts, so the
/// player sees progress instead of a stuck label. [VoxelGame.start] and
/// `VoxelGameWidget` announce each step as it begins; the screen shows the
/// latest one in small grey text under its stage label ([LoadingScreen]).
///
/// A step is free text — keep it short, present tense, no trailing ellipsis.
class LoadProgress {
  final ValueNotifier<String?> _step = ValueNotifier(null);

  /// The step being worked on now, or null when nothing has been announced
  /// (or [report] cleared it).
  String? get step => _step.value;

  /// Listens to the step: a screen rebuilds its detail line from this.
  ValueListenable<String?> get listenable => _step;

  /// Announces [text] as the step being worked on, or null when there is none.
  void report(String? text) {
    if (_step.value != text) _step.value = text;
  }

  void dispose() => _step.dispose();
}