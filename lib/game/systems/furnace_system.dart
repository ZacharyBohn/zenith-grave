import 'package:voxel_game/voxel_game.dart';

import '../spec/recipes.dart' show smelting;

/// The `smelting` spec's furnaces (PROJECT.md "Material ranks"): a placed
/// furnace with its input in slot 0 and coal in slot 1 burns for the recipe's
/// [SmeltSpec.seconds] and lands one unit of [SmeltSpec.out] in slot 2. It is
/// a lone game only — each client smelts what it sees from blocks it edits,
/// because the furnace state lives in nothing but this system's map plus the
/// block store both sides share. The work runs while anyone is within 48m;
/// further away a furnace cools and keeps its progress until you come back.
class FurnaceSystem extends GameSystem {
  /// Cells of furnaces placed since the game started, tracked by events so no
  /// scan has to walk the world every tick.
  final Set<String> _placed = <String>{};

  /// How far a player must be for a fire to burn (squared).
  static const double reachSq = 48 * 48;

  @override
  void onEvent(VoxelGame game, GameEvent e) {
    if (e is BlockPlaced && e.block == 'furnace') _placed.add(_key(e.cell));
    if (e is BlockBroken && e.block == 'furnace') _placed.remove(_key(e.cell));
  }

  @override
  void tick(VoxelGame game, double dt) {
    if (game.player == null) return;
    // Furnaces from a loaded save have no place event: seed them from the
    // block stores the world already holds.
    if (!_seeded) {
      _seeded = true;
      final fid = game.blocks.indexOf('furnace');
      for (final c in game.blockRules.storesIn(game.world.dimension).keys) {
        if (game.world.getBlock(c) == fid) _placed.add(_key(c));
      }
    }
    if (_placed.isEmpty) return;
    final eye = game.player!.position;
    for (final key in _placed.toList()) {
      final cell = IVec3(
        int.parse(key.substring(0, key.indexOf(','))),
        int.parse(key.substring(key.indexOf(',') + 1, key.lastIndexOf(','))),
        int.parse(key.substring(key.lastIndexOf(',') + 1)),
      );
      if (game.world.getBlock(cell) != game.blocks.indexOf('furnace')) continue;
      final dx = cell.x.toDouble() - eye.x, dy = cell.y.toDouble() - eye.y, dz = cell.z.toDouble() - eye.z;
      if (dx * dx + dy * dy + dz * dz > reachSq) continue;
      _burn(game, cell, dt);
    }
  }

  void _burn(VoxelGame game, IVec3 cell, double dt) {
    final store = game.blockRules.storeAt(cell);
    final input = store.slots[0];
    final smelt = smelting.where((s) => s.input == input?.id).toList();
    if (smelt.isEmpty || store.countOf('coal') < 1) return; // no work: cool down
    final spec = smelt.first;

    final key = _key(cell);
    final t = (_progress[key] ?? 0.0) + dt;
    if (t < spec.seconds) {
      _progress[key] = t;
      return;
    }
    // One unit done: feed the fire another and land the result.
    store.remove(spec.input, 1);
    store.remove('coal', 1);
    final out = store.slots[2];
    if (out == null) {
      store.setSlot(2, ItemStack(spec.out, 1));
    } else if (out.id == spec.out && out.count < 64) {
      out.count++;
    } else {
      // The output slot is taken: the fire dies on this one, keeping it.
      _progress[key] = 0;
      game.notify('The furnace is full — clear its output.');
      return;
    }
    _progress.remove(key);
    // Secondary output slot: smelting an ore leaves its ash behind for the
    // player (PROJECT.md "Material Ranks": steel's future feedstock).
    final extra = _byproducts[spec.input];
    if (extra != null) {
      for (final (id, n) in extra) {
        if (store.add(id, n) > 0) game.notify('The furnace has no room for its byproduct.');
      }
    }
  }

  /// Seconds of work already done at each furnace, by cell key.
  final Map<String, double> _progress = <String, double>{};

  bool _seeded = false;

  static String _key(IVec3 c) => '${c.x},${c.y},${c.z}';
}

/// What one unit of each smelt leaves behind beyond [SmeltSpec.out]: the
/// furnace's secondary output slot, delivered to its store as stacks.
const Map<String, List<(String, int)>> _byproducts = <String, List<(String, int)>>{
  'iron_ore': <(String, int)>[('ash', 1)],
};
