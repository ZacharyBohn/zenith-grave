import 'dart:math' as math;

import 'package:voxel_engine/content.dart';
import 'package:voxel_engine/core.dart';

import '../world/game_world.dart';
import 'ship_atmosphere.dart';

/// Metadata for a custom ship currently docked as world blocks (built on
/// scaffolds) before launching into flight.
final class DockedShipRecord {
  DockedShipRecord({
    required this.uuid,
    required this.name,
    required this.coreCell,
  });

  /// Unique identifier shared by every block belonging to this ship.
  final String uuid;

  /// Player-chosen ship name (set when placing the `ship_core`).
  String name;

  /// World cell containing this ship's `ship_core`.
  IVec3 coreCell;
}

/// Tracks block-to-ship UUID ownership on planets/moons so custom ships built
/// on `scaffold` blocks cleanly separate from planet terrain and convert into
/// named launchable [CustomShip] entities via a `ship_core`.
///
/// Ownership rules:
/// - `scaffold` blocks always belong to the planet/moon (never receive a UUID).
/// - Placing a non-scaffold block adjacent to an existing ship-UUID block
///   inherits that ship's UUID (merging two ship UUIDs if bridging them).
/// - Placing a non-scaffold block touching **only air + 1 or more scaffolds**
///   assigns a fresh ship UUID to that block.
/// - Placing a `ship_core` always ensures a ship UUID (even if it is the only
///   block) and registers a [DockedShipRecord] for all blocks sharing that UUID.
class ShipRegistry {
  static const List<IVec3> _dirs = [
    IVec3(1, 0, 0),
    IVec3(-1, 0, 0),
    IVec3(0, 1, 0),
    IVec3(0, -1, 0),
    IVec3(0, 0, 1),
    IVec3(0, 0, -1),
  ];

  final Map<IVec3, String> _cellToUuid = {};
  final Map<String, DockedShipRecord> _docked = {};
  final math.Random _rng = math.Random();
  int _seq = 0;

  /// True while [detachShip] is clearing world cells so the listener ignores
  /// those intentional removals.
  bool _suppressListener = false;

  /// Fired when a player places a `ship_core` so the UI can prompt for a ship name.
  void Function(DockedShipRecord record)? onShipCorePlaced;

  /// Unmodifiable view of every world cell currently tagged with a ship UUID.
  Map<IVec3, String> get cellShipUuids => Map<IVec3, String>.unmodifiable(_cellToUuid);

  /// All docked named ships that have a `ship_core`.
  Iterable<DockedShipRecord> get dockedShips => _docked.values;

  /// The ship UUID assigned to world [cell], or null if planet/moon terrain.
  String? uuidAt(IVec3 cell) => _cellToUuid[cell];

  /// The registered docked ship for [uuid], or null if un-cored.
  DockedShipRecord? shipByUuid(String uuid) => _docked[uuid];

  /// The registered docked ship occupying [cell], or null.
  DockedShipRecord? shipAt(IVec3 cell) {
    final u = _cellToUuid[cell];
    return u == null ? null : _docked[u];
  }

  /// Generates a unique ship UUID.
  String nextUuid() {
    _seq++;
    final r1 = _rng.nextInt(0x10000).toRadixString(16).padLeft(4, '0');
    final r2 = _rng.nextInt(0x10000).toRadixString(16).padLeft(4, '0');
    return 'ship-$_seq-$r1$r2';
  }

  /// Renames docked ship [uuid] to [newName].
  void renameDocked(String uuid, String newName) {
    final rec = _docked[uuid];
    final trimmed = newName.trim();
    if (rec != null && trimmed.isNotEmpty) {
      rec.name = trimmed;
    }
  }

  /// Handles any world block change at [cell] (`oldId -> newId`).
  void onBlockChanged(GameWorld world, BlockRegistry blocks, IVec3 cell, int oldId, int newId) {
    if (_suppressListener) return;

    if (newId == 0) {
      final prevUuid = _cellToUuid.remove(cell);
      if (prevUuid != null) {
        final rec = _docked[prevUuid];
        if (rec != null && rec.coreCell == cell) {
          _docked.remove(prevUuid);
        }
      }
      return;
    }

    final bt = blocks[newId];
    // Scaffolds ALWAYS belong to the planet / moon — never a ship.
    if (bt.tags.contains('scaffold')) {
      _cellToUuid.remove(cell);
      return;
    }

    // If this cell already had a ship UUID (e.g. toggling a space door open/closed),
    // preserve its existing ship UUID cleanly.
    final existing = _cellToUuid[cell];
    if (existing != null) {
      if (bt.tags.contains('shipCore') && !_docked.containsKey(existing)) {
        final rec = DockedShipRecord(uuid: existing, name: 'Starship ${_docked.length + 1}', coreCell: cell);
        _docked[existing] = rec;
        onShipCorePlaced?.call(rec);
      }
      return;
    }

    // Inspect all 6 face-adjacent neighbors.
    final neighborUuids = <String>{};
    var touchingScaffold = false;
    var touchingPlanetBlock = false;

    for (final d in _dirs) {
      final n = IVec3(cell.x + d.x, cell.y + d.y, cell.z + d.z);
      final nid = world.getBlock(n);
      if (nid == 0) continue;
      final nb = blocks[nid];
      if (nb.tags.contains('scaffold')) {
        touchingScaffold = true;
      } else if (_cellToUuid[n] case final nu?) {
        neighborUuids.add(nu);
      } else {
        touchingPlanetBlock = true;
      }
    }

    String? assigned;
    if (neighborUuids.isNotEmpty) {
      // Prefer a UUID that already has a registered ship core if bridging two groups.
      assigned = neighborUuids.firstWhere(
        (u) => _docked.containsKey(u),
        orElse: () => neighborUuids.first,
      );
      if (neighborUuids.length > 1) {
        for (final other in neighborUuids) {
          if (other == assigned) continue;
          _mergeUuid(from: other, into: assigned);
        }
      }
    } else if (touchingScaffold && !touchingPlanetBlock) {
      // Touching ONLY air + 1 or more scaffolds -> new ship UUID!
      assigned = nextUuid();
    } else if (bt.tags.contains('shipCore')) {
      // Ship core always creates a ship even if placed alone!
      assigned = nextUuid();
    }

    if (assigned == null) return;
    _cellToUuid[cell] = assigned;

    if (bt.tags.contains('shipCore')) {
      final rec = _docked[assigned];
      if (rec != null) {
        rec.coreCell = cell;
      } else {
        final created = DockedShipRecord(
          uuid: assigned,
          name: 'Starship ${_docked.length + 1}',
          coreCell: cell,
        );
        _docked[assigned] = created;
        onShipCorePlaced?.call(created);
      }
    }
  }

  void _mergeUuid({required String from, required String into}) {
    if (from == into) return;
    for (final entry in _cellToUuid.entries.toList()) {
      if (entry.value == from) {
        _cellToUuid[entry.key] = into;
      }
    }
    final oldRec = _docked.remove(from);
    if (oldRec != null && !_docked.containsKey(into)) {
      _docked[into] = DockedShipRecord(uuid: into, name: oldRec.name, coreCell: oldRec.coreCell);
    }
  }

  /// Returns all live non-air world blocks currently belonging to [uuid].
  Map<IVec3, int> blocksForShip(GameWorld world, String uuid) {
    final result = <IVec3, int>{};
    for (final entry in _cellToUuid.entries) {
      if (entry.value != uuid) continue;
      final id = world.getBlock(entry.key);
      if (id > 0) result[entry.key] = id;
    }
    return result;
  }

  /// Computes pressurized interior cells (world coordinates) for docked ship [uuid].
  Set<IVec3> pressurizedCellsForDocked(GameWorld world, BlockRegistry blocks, String uuid) {
    final map = blocksForShip(world, uuid);
    if (map.isEmpty) return const {};
    return ShipAtmosphere.computePressurizedCells(map, blocks);
  }

  /// Detaches docked ship [uuid] from the planet world: extracts all its blocks
  /// (relative to [origin] = `coreCell`), clears them to air in [world] (leaving
  /// all `scaffold` blocks untouched), and removes them from the docked registry.
  ({DockedShipRecord record, IVec3 origin, Map<IVec3, int> localBlocks})? detachShip(
    GameWorld world,
    String uuid,
  ) {
    final rec = _docked[uuid];
    if (rec == null) return null;
    final worldBlocks = blocksForShip(world, uuid);
    if (worldBlocks.isEmpty) return null;

    final origin = rec.coreCell;
    final localBlocks = <IVec3, int>{};
    for (final entry in worldBlocks.entries) {
      final c = entry.key;
      localBlocks[IVec3(c.x - origin.x, c.y - origin.y, c.z - origin.z)] = entry.value;
    }

    _suppressListener = true;
    try {
      for (final c in worldBlocks.keys) {
        world.setBlock(c, 0);
        _cellToUuid.remove(c);
      }
      _docked.remove(uuid);
    } finally {
      _suppressListener = false;
    }
    return (record: rec, origin: origin, localBlocks: localBlocks);
  }

  /// Clears all in-memory docked ship tracking (e.g. dimension change).
  void clear() {
    _cellToUuid.clear();
    _docked.clear();
  }

  /// Serializes docked ship UUIDs and records for world saves.
  Map<String, Object?> toJson() => {
    'seq': _seq,
    'cells': [
      for (final e in _cellToUuid.entries) [e.key.x, e.key.y, e.key.z, e.value],
    ],
    'docked': [
      for (final r in _docked.values)
        {
          'uuid': r.uuid,
          'name': r.name,
          'core': [r.coreCell.x, r.coreCell.y, r.coreCell.z],
        },
    ],
  };

  /// Restores docked ship UUIDs and records from a world save.
  void fromJson(Object? raw) {
    clear();
    if (raw is! Map) return;
    _seq = (raw['seq'] as num?)?.toInt() ?? 0;
    final cells = raw['cells'];
    if (cells is List) {
      for (final item in cells) {
        if (item is List && item.length == 4) {
          final c = IVec3((item[0] as num).toInt(), (item[1] as num).toInt(), (item[2] as num).toInt());
          _cellToUuid[c] = item[3].toString();
        }
      }
    }
    final docked = raw['docked'];
    if (docked is List) {
      for (final item in docked) {
        if (item is Map) {
          final core = item['core'];
          if (core is List && core.length == 3) {
            final uuid = item['uuid']?.toString() ?? nextUuid();
            final name = item['name']?.toString() ?? 'Starship';
            _docked[uuid] = DockedShipRecord(
              uuid: uuid,
              name: name,
              coreCell: IVec3((core[0] as num).toInt(), (core[1] as num).toInt(), (core[2] as num).toInt()),
            );
          }
        }
      }
    }
  }
}
