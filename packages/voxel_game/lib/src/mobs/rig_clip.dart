import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart' show rootBundle;

/// A keyframed articulated rig animation clip (for example extracted from a
/// side-profile reference video via `tool/blender/extract_pose_video.py`).
///
/// Each track maps a rig part name (`body`, `head`, `leg0`, `shin0`, `foot0`,
/// `arm0`, `forearm0`, etc.) to one or more scalar property curves (`rx`, `ry`,
/// `rz`, `offX`, `offY`, `offZ`) sampled uniformly across the clip duration and
/// evaluated with smooth Catmull-Rom interpolation.
class RigClip {
  /// Creates a clip directly from parsed tracks.
  const RigClip({
    required this.name,
    required this.duration,
    required this.loop,
    required this.tracks,
  });

  /// Parses a clip from JSON text emitted by `extract_pose_video.py`.
  factory RigClip.fromJson(Map<String, Object?> json) {
    final name = (json['name'] as String?) ?? 'clip';
    final duration = ((json['duration'] as num?) ?? 1.0).toDouble();
    final loop = (json['loop'] as bool?) ?? true;
    final rawTracks = (json['tracks'] as Map?)?.cast<String, Object?>() ?? const {};
    final tracks = <String, Map<String, List<double>>>{};
    for (final entry in rawTracks.entries) {
      final rawProps = (entry.value as Map?)?.cast<String, Object?>();
      if (rawProps == null) continue;
      final props = <String, List<double>>{};
      for (final prop in rawProps.entries) {
        final rawList = prop.value as List?;
        if (rawList == null || rawList.isEmpty) continue;
        props[prop.key] = [for (final v in rawList) (v as num).toDouble()];
      }
      if (props.isNotEmpty) tracks[entry.key] = props;
    }
    return RigClip(
      name: name,
      duration: duration > 0.01 ? duration : 1.0,
      loop: loop,
      tracks: tracks,
    );
  }

  /// Clip name (e.g. `'walk'`, `'jump'`, `'slash'`, `'death'`).
  final String name;

  /// Cycle or clip duration in seconds at 1x playback speed.
  final double duration;

  /// Whether normalized phase wraps periodically (`0 -> 1 -> 0`).
  final bool loop;

  /// `partName -> propertyName -> uniform samples`.
  final Map<String, Map<String, List<double>>> tracks;

  static final Map<String, RigClip> _cache = {};

  /// Loads and caches a JSON animation clip from a Flutter asset path.
  static Future<RigClip?> preload(String assetPath) async {
    final existing = _cache[assetPath];
    if (existing != null) return existing;
    try {
      final text = await rootBundle.loadString(assetPath);
      final map = (jsonDecode(text) as Map).cast<String, Object?>();
      final clip = RigClip.fromJson(map);
      _cache[assetPath] = clip;
      return clip;
    } catch (e) {
      debugPrint('RigClip.preload failed for $assetPath (keeping procedural fallback): $e');
      return null;
    }
  }

  /// Returns a previously preloaded clip, or null if not yet loaded.
  static RigClip? loaded(String assetPath) => _cache[assetPath];

  /// Registers a clip directly in the cache (useful for tests).
  static void registerForTest(String assetPath, RigClip clip) {
    _cache[assetPath] = clip;
  }

  /// Samples [part].[prop] at normalized phase [u] in `[0, 1]` using smooth
  /// Catmull-Rom spline interpolation; returns `0.0` if the track is absent.
  double sample(String part, String prop, double u) {
    final samples = tracks[part]?[prop];
    if (samples == null || samples.isEmpty) return 0.0;
    final n = samples.length;
    if (n == 1) return samples[0];

    final double f;
    final int i0, i1, i2, i3;
    final double t;
    if (loop) {
      final wrapped = u - u.floorToDouble();
      f = wrapped * n;
      final base = f.floor();
      t = f - base;
      i1 = base % n;
      i0 = (i1 - 1 + n) % n;
      i2 = (i1 + 1) % n;
      i3 = (i1 + 2) % n;
    } else {
      final clamped = u.clamp(0.0, 1.0);
      f = clamped * (n - 1);
      final base = math.min(f.floor(), n - 2);
      t = f - base;
      i1 = base;
      i0 = math.max(0, i1 - 1);
      i2 = math.min(n - 1, i1 + 1);
      i3 = math.min(n - 1, i1 + 2);
    }

    final p0 = samples[i0];
    final p1 = samples[i1];
    final p2 = samples[i2];
    final p3 = samples[i3];
    final t2 = t * t;
    final t3 = t2 * t;
    return 0.5 *
        ((2.0 * p1) +
            (-p0 + p2) * t +
            (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * t2 +
            (-p0 + 3.0 * p1 - 3.0 * p2 + p3) * t3);
  }
}
