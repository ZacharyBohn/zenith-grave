import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';
import 'package:voxel_engine/content.dart';

/// The light a body's item in hand gives (`ItemType.light`): a point light
/// in the item's colour at the body's chest, reaching [metresPerLevel] a
/// level of the item's light, with subtle organic flame flicker, and hidden
/// while the hand holds none or dynamic lights are disabled.
class HeldLight {
  /// A light hung on a body's [node], out.
  HeldLight(Node node) {
    _node
      ..position = Vector3(0, 1.4, 0)
      ..visible = false
      ..addComponent(PointLightComponent(_light));
    node.add(_node);
  }

  final Node _node = Node();
  final PointLight _light = PointLight(intensity: intensity);
  double _baseR = 1.0, _baseG = 0.85, _baseB = 0.55;
  double _baseRange = 0.0;
  double _phase = 0.0;
  int _level = 0;

  /// Whether dynamic held-item lighting is active (driven by `GameSettings.dynamicLights`).
  bool enabled = true;

  /// How bright it is: the radiance a metre away.
  static const double intensity = 10.0;

  /// Metres of reach a level of light: a torch's 14 lights 9 m around.
  static const double metresPerLevel = 0.65;

  /// Lights it for [item] in hand, or puts it out for an empty hand or an
  /// item that gives no light.
  void show(ItemType? item) {
    final level = item?.light ?? 0;
    _level = level;
    _node.visible = enabled && level > 0;
    if (level == 0) return;
    _baseRange = level * metresPerLevel;
    _baseR = item!.r;
    _baseG = item.g;
    _baseB = item.b;
    _light
      ..range = _baseRange
      ..color = Vector3(_baseR, _baseG, _baseB);
  }

  /// Advances organic multi-harmonic torch flicker while lit.
  void tick(double dt) {
    final active = enabled && _level > 0;
    _node.visible = active;
    if (!active) return;
    _phase += dt;
    // Layered low-amplitude waves mimic a natural torch flame without strobing.
    final wave =
        math.sin(_phase * 7.3) * 0.055 +
        math.sin(_phase * 17.1 + 1.4) * 0.035 +
        math.cos(_phase * 29.7 + 0.7) * 0.020;
    final scale = (1.0 + wave).clamp(0.86, 1.14);
    _light
      ..intensity = intensity * scale
      ..range = _baseRange * (0.97 + 0.03 * scale)
      ..color = Vector3(
        _baseR,
        (_baseG * (0.96 + 0.04 * scale)).clamp(0.0, 1.0),
        (_baseB * (0.92 + 0.08 * scale)).clamp(0.0, 1.0),
      );
  }
}
