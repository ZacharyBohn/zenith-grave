import 'package:voxel_game/voxel_game.dart';

/// Persists custom ship UUID ownership, docked named ships, and launched
/// [CustomShip] entities across world save and reload.
class ShipBuildingSystem extends SavedSystem {
  @override
  String get saveKey => 'custom_ships';

  @override
  Object? save(VoxelGame game) => {
    'registry': game.shipRegistry.toJson(),
    'launched': [
      for (final ship in game.customShips) ship.toJson(),
    ],
  };

  @override
  void restore(VoxelGame game, Object? saved) {
    if (saved is! Map) return;
    game.shipRegistry.fromJson(saved['registry']);
    final launched = saved['launched'];
    if (launched is List) {
      for (final raw in launched) {
        final ship = CustomShip.fromJson(raw);
        if (ship != null) game.add(ship);
      }
    }
  }
}
