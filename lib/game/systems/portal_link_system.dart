import 'dart:math' as math;

import 'package:voxel_game/voxel_game.dart';

/// A paired live portal opening in the XY plane (normal along Z).
final class PortalLinkEntry {
  const PortalLinkEntry({
    required this.center,
    required this.targetCenter,
    required this.width,
    required this.height,
  });

  final Vector3 center;
  final Vector3 targetCenter;
  final double width;
  final double height;
}

/// F6 linked portals (PROJECT.md "Portal linking"): two lit obsidian frames
/// in the SAME world pair with each other when no third frame lies nearer —
/// standing in one for its seconds takes you to the other's column, and back.
///
/// All portal blocks live in the world (`edits.bin` on save, restored via
/// `world.replaceEdits` on load). Initial spawn portals are placed once when a
/// new world is created and never re-spawned on load. Live [PortalWindow]s and
/// seamless crossings are always derived through one path directly from the
/// lit `portal` blocks currently in the world.
class PortalLinkSystem extends SavedSystem {
  /// How far a pair may be for `linkFor`: only blocks `getBlock` sees.
  static const int radius = 96;

  bool _installed = false;
  bool _spawnPortalsBuilt = false;
  bool _portalsDirty = true;
  int? _syncedDimension;
  GpuPacedScene? _registeredScene;
  List<PortalLinkEntry> _links = const [];
  double _prevPlayerZ = 0.0;
  bool _hasPrevPos = false;
  double _teleportCooldown = 0.0;

  /// The active paired portal openings in the current dimension.
  List<PortalLinkEntry> get activeLinks => _links;

  @override
  String get saveKey => 'portals';

  @override
  Object? save(VoxelGame game) => {'spawnPortalsBuilt': _spawnPortalsBuilt};

  @override
  void restore(VoxelGame game, Object? saved) {
    if (saved is Map<String, Object?>) {
      _spawnPortalsBuilt = saved['spawnPortalsBuilt'] as bool? ?? true;
    } else {
      _spawnPortalsBuilt = true;
    }
    _portalsDirty = true;
  }

  @override
  void tick(VoxelGame game, double dt) {
    if (!_installed) {
      _installed = true;
      game.portalLink = (cell) => linkFor(game, cell);
      final portalId = game.world.blocks.indexOf('portal');
      if (portalId >= 0) {
        game.world.addListener((cell, oldId, newId) {
          if (oldId == portalId || newId == portalId) _portalsDirty = true;
        });
      }
      // A saved world already holds whatever portals existed when it was saved;
      // never generate fresh spawn portals on top of a loaded save.
      if (game.loadedFromSave) _spawnPortalsBuilt = true;
    }
    if (!_spawnPortalsBuilt && game.world.dimension == 0) {
      _tryBuildSpawnPortals(game);
    }
    final sceneChanged = game.scene != null && !identical(_registeredScene, game.scene);
    final dimChanged = _syncedDimension != game.world.dimension;
    if (_portalsDirty || dimChanged || sceneChanged) {
      _syncPortalsFromWorld(game);
    }
    if (_teleportCooldown > 0.0) {
      _teleportCooldown = math.max(0.0, _teleportCooldown - dt);
    }
    if (_links.isNotEmpty) {
      _checkSeamlessCrossing(game);
    }
  }

  /// Derives every live [PortalWindow] and seamless crossing directly from the
  /// lit `portal` blocks currently in `game.world` for the active dimension.
  ///
  /// When one portal of a previously linked pair is destroyed, also clears the
  /// linked partner portal's `portal` texture blocks so no orphaned portal
  /// remains lit.
  void _syncPortalsFromWorld(VoxelGame game) {
    _portalsDirty = false;
    final dimChanged = _syncedDimension != game.world.dimension;
    final prevLinks = dimChanged ? const <PortalLinkEntry>[] : _links;
    _syncedDimension = game.world.dimension;

    final portalId = game.world.blocks.indexOf('portal');
    var cells = portalId < 0 ? const <IVec3>[] : game.world.editedCellsOf(portalId);
    var groups = _groupPortalCells(cells.toSet());

    // Extract XY-plane (constant-Z) portal openings from connected portal blocks.
    List<({Vector3 center, double width, double height, List<IVec3> cells})> extractFrames(
      List<List<IVec3>> grouped,
    ) {
      final out = <({Vector3 center, double width, double height, List<IVec3> cells})>[];
      for (final group in grouped) {
        if (group.isEmpty) continue;
        var minX = group.first.x, maxX = group.first.x;
        var minY = group.first.y, maxY = group.first.y;
        var minZ = group.first.z, maxZ = group.first.z;
        for (final c in group) {
          if (c.x < minX) minX = c.x;
          if (c.x > maxX) maxX = c.x;
          if (c.y < minY) minY = c.y;
          if (c.y > maxY) maxY = c.y;
          if (c.z < minZ) minZ = c.z;
          if (c.z > maxZ) maxZ = c.z;
        }
        if (minZ != maxZ) continue; // PortalWindow currently renders XY-plane portals
        out.add((
          center: Vector3((minX + maxX + 1) * 0.5, (minY + maxY + 1) * 0.5, minZ + 0.5),
          width: (maxX - minX + 1).toDouble(),
          height: (maxY - minY + 1).toDouble(),
          cells: group,
        ));
      }
      return out;
    }

    var frames = extractFrames(groups);

    // If a previously linked portal was destroyed, also extinguish its linked
    // partner portal's texture blocks so both ends close together.
    if (portalId >= 0 && prevLinks.isNotEmpty) {
      var clearedPartner = false;
      for (final oldLink in prevLinks) {
        final stillExists = frames.any((f) => f.center.distanceToSquared(oldLink.center) < 2.25);
        if (stillExists) continue;
        for (final partner in frames) {
          if (partner.center.distanceToSquared(oldLink.targetCenter) < 2.25) {
            for (final c in partner.cells) {
              game.world.setBlock(c, 0);
            }
            clearedPartner = true;
          }
        }
      }
      if (clearedPartner) {
        _portalsDirty = false;
        cells = game.world.editedCellsOf(portalId);
        groups = _groupPortalCells(cells.toSet());
        frames = extractFrames(groups);
      }
    }

    // Pair each frame with its nearest other frame.
    final links = <PortalLinkEntry>[];
    for (var i = 0; i < frames.length; i++) {
      var bestDist2 = double.infinity;
      int? bestJ;
      for (var j = 0; j < frames.length; j++) {
        if (i == j) continue;
        final d2 = frames[i].center.distanceToSquared(frames[j].center);
        if (d2 < bestDist2) {
          bestDist2 = d2;
          bestJ = j;
        }
      }
      if (bestJ != null) {
        links.add(
          PortalLinkEntry(
            center: frames[i].center,
            targetCenter: frames[bestJ].center,
            width: frames[i].width,
            height: frames[i].height,
          ),
        );
      }
    }
    _links = links;

    final scene = game.scene;
    if (scene != null) {
      scene.clearPortalWindows();
      for (final link in _links) {
        scene.addPortalWindow(
          PortalWindow(
            center: link.center,
            targetCenter: link.targetCenter,
            width: link.width,
            height: link.height,
          ),
        );
      }
      _registeredScene = scene;
    }
  }

  /// Instantly teleports the player when they cross any linked portal's
  /// opening plane, preserving exact yaw, pitch, and velocity so the transition
  /// is imperceptible.
  void _checkSeamlessCrossing(VoxelGame game) {
    final p = game.player.position;
    final curZ = p.z;
    if (!_hasPrevPos) {
      _prevPlayerZ = curZ;
      _hasPrevPos = true;
      return;
    }
    final prevZ = _prevPlayerZ;
    _prevPlayerZ = curZ;
    if (_teleportCooldown > 0.0) return;

    for (final link in _links) {
      final c = link.center;
      final pz = c.z;
      final crossedPlane = (prevZ < pz && curZ >= pz) || (prevZ > pz && curZ <= pz);
      if (!crossedPlane) continue;
      final inX = (p.x - c.x).abs() <= link.width * 0.5 + 0.2;
      final inY = p.y >= c.y - link.height * 0.5 - 0.5 && p.y <= c.y + link.height * 0.5 + 0.1;
      if (inX && inY) {
        game.player.shiftPose(link.targetCenter - c);
        _prevPlayerZ = p.z;
        _teleportCooldown = 0.35;
        break;
      }
    }
  }

  /// Builds two linked obsidian portals near the player's spawn point once when
  /// a brand-new world finishes loading chunks around spawn.
  void _tryBuildSpawnPortals(VoxelGame game) {
    final world = game.world;
    final obsidianId = world.blocks.indexOf('obsidian');
    final portalId = world.blocks.indexOf('portal');
    if (obsidianId < 0 || portalId < 0) return;

    final px = game.player.position.x.floor();
    final py = game.player.position.y.floor();
    final pz = game.player.position.z.floor();

    var ax = px - 2;
    var az = pz + 6;
    var bx = px + 14;
    var bz = pz - 8;

    // Keep both 4-wide portals (plus their 3-block front/back clearance) safely
    // inside the planet's top face so neither portal ever hangs off an edge.
    final planet = world.generator.spec.planet;
    if (planet != null) {
      final half = planet.halfBlocks;
      const edgeMargin = 6;
      final minX = planet.cx - half + edgeMargin;
      final maxX = planet.cx + half - edgeMargin - 4;
      final minZ = planet.cz - half + edgeMargin;
      final maxZ = planet.cz + half - edgeMargin;
      if (minX <= maxX && minZ <= maxZ) {
        ax = ax.clamp(minX, maxX);
        az = az.clamp(minZ, maxZ);
        bx = bx.clamp(minX, maxX);
        bz = bz.clamp(minZ, maxZ);
        // If clamping pushed Portal B too close to Portal A, shift B inward.
        if ((bx - ax).abs() < 8 && (bz - az).abs() < 8) {
          bx = (ax + 12 <= maxX) ? ax + 12 : (ax - 12).clamp(minX, maxX);
          bz = (az + 12 <= maxZ) ? az + 12 : (az - 12).clamp(minZ, maxZ);
        }
      }
    }

    // Wait until chunks around both portal columns are loaded before scanning
    // actual terrain height (works on both cubic planets and flat worlds).
    if (!_isPortalAreaLoaded(world, ax, py, az) || !_isPortalAreaLoaded(world, bx, py, bz)) {
      return;
    }

    final ay = _findGroundY(world, ax + 1, py, az);
    final by = _findGroundY(world, bx + 1, py, bz);
    if (!_isPortalAreaLoaded(world, ax, ay, az) || !_isPortalAreaLoaded(world, bx, by, bz)) {
      return;
    }

    _buildPortalFrame(world, ax, ay, az, obsidianId, portalId);
    _buildPortalFrame(world, bx, by, bz, obsidianId, portalId);
    _spawnPortalsBuilt = true;
    _portalsDirty = true;
  }

  static int _findGroundY(GameWorld world, int x, int startY, int z) {
    for (var y = startY + 12; y >= startY - 16; y--) {
      if (world.isSolid(IVec3(x, y, z))) return y;
    }
    return startY - 1;
  }

  static bool _isPortalAreaLoaded(GameWorld world, int ox, int oy, int oz) {
    for (var dx = 0; dx < 4; dx++) {
      for (var dy = -2; dy < 5; dy++) {
        for (var dz = -1; dz <= 1; dz++) {
          if (!world.isLoaded(IVec3(ox + dx, oy + dy, oz + dz))) return false;
        }
      }
    }
    return true;
  }

  /// Places a 4-wide × 5-tall obsidian frame (2×3 lit portal hollow) standing
  /// in the XY plane at bottom-left corner ([ox], [oy], [oz]), fills a solid
  /// foundation underneath on slopes, and clears a 3-block sightline front/back.
  static void _buildPortalFrame(GameWorld world, int ox, int oy, int oz, int obsidianId, int portalId) {
    for (var dx = 0; dx < 4; dx++) {
      // Fill foundation below dy = 0 down to solid ground so the frame never floats.
      for (var fy = oy - 1; fy >= oy - 4; fy--) {
        if (world.isSolid(IVec3(ox + dx, fy, oz))) break;
        world.setBlock(IVec3(ox + dx, fy, oz), obsidianId);
      }
      for (var dy = 0; dy < 5; dy++) {
        final isFrame = dx == 0 || dx == 3 || dy == 0 || dy == 4;
        world.setBlock(IVec3(ox + dx, oy + dy, oz), isFrame ? obsidianId : portalId);
        if (dy > 0) {
          // Clear 3 blocks in front and behind so both sides of each portal
          // have a clean, open sightline and walkway.
          for (var dz = -3; dz <= 3; dz++) {
            if (dz == 0) continue;
            world.setBlock(IVec3(ox + dx, oy + dy, oz + dz), 0);
          }
        }
      }
    }
  }

  /// Flood-fills [cells] over 26-adjacency into connected portal frames.
  static List<List<IVec3>> _groupPortalCells(Set<IVec3> cells) {
    final visited = <IVec3>{};
    final groups = <List<IVec3>>[];
    for (final start in cells) {
      if (!visited.add(start)) continue;
      final group = <IVec3>[];
      final queue = <IVec3>[start];
      while (queue.isNotEmpty) {
        final c = queue.removeLast();
        group.add(c);
        for (var dx = -1; dx <= 1; dx++) {
          for (var dy = -1; dy <= 1; dy++) {
            for (var dz = -1; dz <= 1; dz++) {
              if (dx == 0 && dy == 0 && dz == 0) continue;
              final n = c + IVec3(dx, dy, dz);
              if (cells.contains(n) && visited.add(n)) {
                queue.add(n);
              }
            }
          }
        }
      }
      groups.add(group);
    }
    return groups;
  }

  /// The centroid column of the frame nearest [cell]'s own, or null when no
  /// other lit frame is near. Only x and z matter: arrival stands the player
  /// on that column's ground (`GameWorld.arrivalAt`).
  static IVec3? linkFor(VoxelGame game, IVec3 cell) {
    final portalId = game.world.blocks.indexOf('portal');
    if (portalId < 0) return null;
    // Collect the lit blocks near the crossing.
    final found = <IVec3>{};
    for (var dx = -radius; dx <= radius; dx++) {
      for (var dy = -math.min(radius, 24); dy <= math.min(radius, 24); dy++) {
        if (dx * dx + dy * dy > radius * radius) continue;
        for (var dz = -radius; dz <= radius; dz++) {
          final c = cell + IVec3(dx, dy, dz);
          if (game.world.getBlock(c) == portalId) found.add(c);
        }
      }
    }
    if (found.isEmpty) return null;
    final groups = _groupPortalCells(found);
    // The frame stood in is the one whose block is [cell] itself (distance 0);
    // every other frame competes by its nearest block, and the closest wins.
    var bestDist = double.infinity;
    IVec3? best;
    for (final group in groups) {
      var dist = double.infinity;
      var sx = 0, sy = 0, sz = 0;
      for (final c in group) {
        final d = _dist2(c, cell);
        if (d < dist) dist = d;
        sx += c.x;
        sy += c.y;
        sz += c.z;
      }
      if (group.isEmpty || dist == 0.0) continue; // the frame stood in
      if (dist < bestDist) {
        bestDist = dist;
        best = IVec3(sx ~/ group.length, sy ~/ group.length, sz ~/ group.length);
      }
    }
    return best;
  }

  static double _dist2(IVec3 a, IVec3 b) {
    final dx = (a.x - b.x).toDouble(), dy = (a.y - b.y).toDouble(), dz = (a.z - b.z).toDouble();
    return math.sqrt(dx * dx + dy * dy + dz * dz);
  }
}
