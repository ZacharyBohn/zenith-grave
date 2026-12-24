import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:voxel_game/voxel_game.dart';

import 'bless_system.dart';
import 'clock_system.dart';
import 'furnace_system.dart';
import 'game_control_server.dart';
import 'model_showcase_system.dart';
import 'portal_link_system.dart';
import 'ship_building_system.dart';
import 'stamina_system.dart';
import 'tally_system.dart';
import 'wave_system.dart';

/// The game's own systems, made afresh for every world.
List<GameSystem> buildGameSystems() => [
      ClockSystem(),
      TallySystem(),
      StaminaSystem(),
      BlessingSystem(),
      WaveSystem(),
      FurnaceSystem(), // the furnace slot layout smelts what `smelting` lists (F7)
      PortalLinkSystem(), // two lit frames in one world pair up (F6)
      ShipBuildingSystem(), // persists custom ship UUIDs and launched custom ships
      ModelShowcaseSystem(), // flat-world low-poly character showcase lineup
      if (!kIsWeb) GameControlServer(), // local HTTP control & screenshot API on :8765
    ];
