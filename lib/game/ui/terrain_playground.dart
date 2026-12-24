import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:voxel_game/voxel_game.dart';

import '../playground/presets.dart';
import '../spec/world.dart' as base_world;
import 'terrain_preview_viewport.dart';

/// Live in-game **Realtime Terrain Studio** (`Esc` menu or `F2`):
/// sculpt mountains, valleys, sea level, noise zoom/algorithm/octaves, biome
/// sizes, climate bias, and per-biome frequencies with an instant 60 FPS
/// flat-shaded top-layer 3D preview before committing to the live cubic planet.
Widget terrainPlaygroundScreen(BuildContext context, VoxelGame game) =>
    _TerrainPlayground(game: game);

class _TerrainPlayground extends StatefulWidget {
  const _TerrainPlayground({required this.game});

  final VoxelGame game;

  @override
  State<_TerrainPlayground> createState() => _TerrainPlaygroundState();
}

class _TerrainPlaygroundState extends State<_TerrainPlayground> with SingleTickerProviderStateMixin {
  late WorldGenSpec _spec;
  late TextEditingController _seedController;
  late TabController _tabs;

  // Planet shape & mountains
  late int _planetSideChunks;
  late int _planetRelief;
  bool _isFlatWorld = false;
  late double _mountainHeight;
  late double _mountainFrequency;
  late double _mountainSharpness;
  late double _mountainWidth;
  late double _valleyDepth;
  late bool _hasWater;
  late int _seaOffset;

  // Noise controls
  late double _noiseScale;
  late double _gain;
  late int _octaves;
  NoiseType? _algorithm;

  // Biome controls
  late bool _biomesEnabled;
  late double _biomeScale;
  late double _temperatureOffset;
  late double _humidityOffset;
  late Map<String, double> _biomeWeights;

  // Preview state
  TerrainPreviewMode _previewMode = TerrainPreviewMode.surface3D;
  late TerrainPreviewSample _sample;
  late Map<String, int> _blockIds;

  bool _applying = false;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 3, vsync: this);
    _blockIds = widget.game.blocks.ids;
    _spec = widget.game.world.generators[0].spec;
    _seedController = TextEditingController(
      text: widget.game.world.generators[0].seed.toString(),
    );
    _syncFromSpec(_spec);
    _rebuildPreview();
  }

  @override
  void dispose() {
    _tabs.dispose();
    _seedController.dispose();
    super.dispose();
  }

  int _parsedSeed() {
    final text = _seedController.text.trim();
    return int.tryParse(text) ?? WorldSaves.seedOf(text);
  }

  void _syncFromSpec(WorldGenSpec spec) {
    _spec = spec;
    _isFlatWorld = spec.planet == null && spec.terrain.flatHeight != null;
    final p = spec.planet ?? const PlanetSpec(sideChunks: 8, coreBlock: 'gravity_core', biomesEnabled: true);
    _planetSideChunks = p.sideChunks.clamp(4, 50);
    if (_planetSideChunks.isOdd) _planetSideChunks += 1;
    _planetRelief = (p.reliefBlocks ?? 8).clamp(0, 48);
    _mountainHeight = p.mountainHeight.clamp(0.0, 96.0);
    _mountainFrequency = p.mountainFrequency.clamp(0.0, 1.0);
    _mountainSharpness = p.mountainSharpness.clamp(0.5, 3.0);
    _mountainWidth = p.mountainWidth.clamp(0.25, 4.0);
    _valleyDepth = p.valleyDepth.clamp(0.0, 48.0);
    _hasWater = p.seaOffset != null;
    _seaOffset = (p.seaOffset ?? -2).clamp(-24, 24);

    _noiseScale = p.noiseScale.clamp(0.25, 4.0);
    _octaves = p.octaves.clamp(1, 5);
    _biomesEnabled = p.biomesEnabled;
    _biomeScale = p.biomeScale.clamp(0.25, 4.0);
    _temperatureOffset = p.temperatureOffset.clamp(-1.0, 1.0);
    _humidityOffset = p.humidityOffset.clamp(-1.0, 1.0);
    _biomeWeights = {
      for (final b in spec.biomes) b.name: (p.biomeWeights[b.name] ?? 1.0).clamp(0.0, 3.0),
    };

    final t = spec.terrain;
    _gain = (t.gain ?? 0.5).clamp(0.1, 0.9);
    _algorithm = t.algorithm;
  }

  WorldGenSpec _buildSpec() {
    final t = _spec.terrain;
    final terrain = TerrainRecipe(
      lowland: t.flatHeight != null ? 24 : t.lowland,
      highland: t.flatHeight != null ? 54 : t.highland,
      hills: t.flatHeight != null ? 11 : t.hills,
      coastHills: t.flatHeight != null ? 4 : t.coastHills,
      mountainBase: t.flatHeight != null ? 18 : t.mountainBase,
      mountainRidge: t.flatHeight != null ? 48 : t.mountainRidge,
      rivers: t.rivers,
      scale: _noiseScale,
      algorithm: _algorithm,
      gain: _gain,
    );
    if (_isFlatWorld) {
      return _spec;
    }
    final planet = PlanetSpec(
      sideChunks: _planetSideChunks,
      coreBlock: 'gravity_core',
      reliefBlocks: _planetRelief,
      mountainHeight: _mountainHeight,
      mountainFrequency: _mountainFrequency,
      mountainSharpness: _mountainSharpness,
      mountainWidth: _mountainWidth,
      valleyDepth: _valleyDepth,
      seaOffset: _hasWater ? _seaOffset : null,
      noiseScale: _noiseScale,
      octaves: _octaves,
      biomeScale: _biomeScale,
      temperatureOffset: _temperatureOffset,
      humidityOffset: _humidityOffset,
      biomeWeights: Map<String, double>.unmodifiable(_biomeWeights),
      biomesEnabled: _biomesEnabled,
    );
    return _spec.copyWith(terrain: terrain, planet: planet);
  }

  void _rebuildPreview() {
    final spec = _buildSpec();
    final gen = spec.compile(_blockIds, _parsedSeed());
    _sample = TerrainPreviewSample.fromGenerator(gen, grid: 64);
  }

  void _updateLive(VoidCallback mutate) {
    setState(() {
      mutate();
      _rebuildPreview();
    });
  }

  void _loadPreset(String id) {
    final preset = worldPreset(base_world.world, id);
    _updateLive(() => _syncFromSpec(preset));
  }

  void _randomizeSeed() {
    final next = math.Random().nextInt(1 << 31);
    _updateLive(() => _seedController.text = next.toString());
  }

  void _giveSpaceship() {
    final inv = widget.game.player.inventory;
    inv.add('spaceship', 1);
    inv.add('rocket_fuel', 16);
    widget.game.notify('Added Spaceship + 16 Fuel to bag (right click ground to place)');
  }

  Future<void> _apply() async {
    if (_applying) return;
    setState(() => _applying = true);
    try {
      final game = widget.game;
      final newMain = _buildSpec();
      final dims = [
        newMain,
        for (var i = 1; i < game.world.generators.dimensions.length; i++)
          game.world.generators[i].spec,
      ];
      final parsedSeed = _parsedSeed();

      if (game.world.dimension == 0) {
        game.player.hold(game.player.position);
      }
      await game.world.regenerate(dims, seed: parsedSeed);

      if (game.world.dimension == 0) {
        final gen = game.world.generator;
        final planet = newMain.planet;
        final Vector3 spawn;
        if (planet != null) {
          final edgeOffset = math.max(0, planet.halfBlocks - 6);
          final px = planet.cx;
          final pz = planet.cz - edgeOffset;
          final sy = gen.surfaceHeight(px, pz).toDouble();
          spawn = Vector3(px + 0.5, sy + 1.0, pz + 0.5);
        } else {
          final sy = gen.surfaceHeight(0, 0).toDouble();
          spawn = Vector3(0.5, sy + 0.1, 0.5);
        }
        game.player.hold(spawn);
        game.player.yaw = 0.0;
        game.player.refreshGravityBasis(snap: true);
      }

      game.notify(
        newMain.planet != null
            ? 'Cubic planet (${newMain.planet!.sideChunks}ch) generated — seed $parsedSeed'
            : 'Flat world generated — seed $parsedSeed',
      );
      if (mounted) game.closeScreen();
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: const Color(0xBB070A12),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Container(
            decoration: BoxDecoration(
              color: const Color(0xF2111623),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: const Color(0x28FFFFFF)),
              boxShadow: const [
                BoxShadow(color: Color(0x88000000), blurRadius: 32, offset: Offset(0, 14)),
              ],
            ),
            child: Material(
              type: MaterialType.transparency,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Header bar
                    Row(
                      children: [
                        const Icon(Icons.public, size: 22, color: Color(0xFF48BB78)),
                        const SizedBox(width: 10),
                        const Text(
                          'Realtime Terrain Studio',
                          style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: Colors.white),
                        ),
                        const SizedBox(width: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: const Color(0x2648BB78),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: const Color(0x5548BB78)),
                          ),
                          child: const Text(
                            'Flat-Shaded Top-Layer Preview',
                            style: TextStyle(fontSize: 11, color: Color(0xFF9AE6B4), fontWeight: FontWeight.w600),
                          ),
                        ),
                        const Spacer(),
                        OutlinedButton.icon(
                          onPressed: _giveSpaceship,
                          icon: const Icon(Icons.rocket_launch, size: 15),
                          label: const Text('Give Spaceship + Fuel'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    const Divider(height: 1, color: Color(0x22FFFFFF)),
                    const SizedBox(height: 12),

                    // Main split workspace: live 3D viewport (left) + tabbed controls (right)
                    Expanded(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            flex: 6,
                            child: TerrainPreviewViewport(
                              sample: _sample,
                              mode: _previewMode,
                              onModeChanged: (m) => setState(() => _previewMode = m),
                            ),
                          ),
                          const SizedBox(width: 14),
                          SizedBox(
                            width: 370,
                            child: Container(
                              decoration: BoxDecoration(
                                color: const Color(0xAA0C101B),
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(color: const Color(0x22FFFFFF)),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  TabBar(
                                    controller: _tabs,
                                    indicatorColor: const Color(0xFF48BB78),
                                    labelColor: Colors.white,
                                    unselectedLabelColor: Colors.white60,
                                    labelStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                                    tabs: const [
                                      Tab(text: 'Terrain'),
                                      Tab(text: 'Noise'),
                                      Tab(text: 'Biomes'),
                                    ],
                                  ),
                                  const Divider(height: 1, color: Color(0x22FFFFFF)),
                                  Expanded(
                                    child: TabBarView(
                                      controller: _tabs,
                                      children: [
                                        _buildTerrainTab(),
                                        _buildNoiseTab(),
                                        _buildBiomesTab(),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),

                    const SizedBox(height: 12),
                    // Footer actions
                    Row(
                      children: [
                        Text(
                          _isFlatWorld
                              ? 'Flat World (Infinite) • Seed: ${_parsedSeed()}'
                              : 'Planet: $_planetSideChunks³ ch (${_planetSideChunks * 16}³ blk) • Seed: ${_parsedSeed()}',
                          style: const TextStyle(fontSize: 12, color: Colors.white60),
                        ),
                        const Spacer(),
                        OutlinedButton(
                          onPressed: _applying ? null : widget.game.closeScreen,
                          child: const Text('Cancel'),
                        ),
                        const SizedBox(width: 10),
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFF38A169),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                          onPressed: _applying ? null : _apply,
                          icon: const Icon(Icons.check, size: 17),
                          label: Text(_applying ? 'Regenerating World…' : 'Apply to World'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTerrainTab() {
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        const Text('Presets', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Colors.white70)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final entry in kWorldPresets.entries)
              ActionChip(
                visualDensity: VisualDensity.compact,
                label: Text(entry.value, style: const TextStyle(fontSize: 11)),
                onPressed: () => _loadPreset(entry.key),
              ),
          ],
        ),
        const Divider(height: 22, color: Color(0x22FFFFFF)),
        _slider(
          label: 'Planet Size',
          valueLabel: '$_planetSideChunks ch (${_planetSideChunks * 16}³)',
          value: _planetSideChunks.toDouble(),
          min: 4,
          max: 50,
          divisions: 23,
          onChanged: (v) {
            var even = (v / 2).round() * 2;
            even = even.clamp(4, 50);
            _updateLive(() => _planetSideChunks = even);
          },
        ),
        _slider(
          label: 'Base Hills Relief',
          valueLabel: '$_planetRelief blk',
          value: _planetRelief.toDouble(),
          min: 0,
          max: 48,
          divisions: 48,
          onChanged: (v) => _updateLive(() => _planetRelief = v.round()),
        ),
        const Divider(height: 18, color: Color(0x22FFFFFF)),
        const Text('Mountains', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Color(0xFF9AE6B4))),
        const SizedBox(height: 6),
        _slider(
          label: 'Mountain Height',
          valueLabel: '+${_mountainHeight.round()} blk',
          value: _mountainHeight,
          min: 0,
          max: 96,
          divisions: 96,
          onChanged: (v) => _updateLive(() => _mountainHeight = v),
        ),
        _slider(
          label: 'Mountain Coverage',
          valueLabel: '${(_mountainFrequency * 100).round()}%',
          value: _mountainFrequency,
          min: 0.0,
          max: 1.0,
          divisions: 40,
          onChanged: (v) => _updateLive(() => _mountainFrequency = v),
        ),
        _slider(
          label: 'Ridge Sharpness',
          valueLabel: _mountainSharpness.toStringAsFixed(2),
          value: _mountainSharpness,
          min: 0.5,
          max: 3.0,
          divisions: 25,
          onChanged: (v) => _updateLive(() => _mountainSharpness = v),
        ),
        _slider(
          label: 'Mountain Width',
          valueLabel: '${_mountainWidth.toStringAsFixed(2)}×',
          value: _mountainWidth,
          min: 0.25,
          max: 4.0,
          divisions: 30,
          onChanged: (v) => _updateLive(() => _mountainWidth = v),
        ),
        const Divider(height: 18, color: Color(0x22FFFFFF)),
        const Text('Depth & Water', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Color(0xFF90CDF4))),
        const SizedBox(height: 6),
        _slider(
          label: 'Valley / Basin Depth',
          valueLabel: '-${_valleyDepth.round()} blk',
          value: _valleyDepth,
          min: 0,
          max: 48,
          divisions: 48,
          onChanged: (v) => _updateLive(() => _valleyDepth = v),
        ),
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('Ocean Water', style: TextStyle(fontSize: 13)),
          value: _hasWater,
          onChanged: (v) => _updateLive(() => _hasWater = v),
        ),
        if (_hasWater)
          _slider(
            label: 'Sea Level Offset',
            valueLabel: _seaOffset >= 0 ? '+$_seaOffset blk' : '$_seaOffset blk',
            value: _seaOffset.toDouble(),
            min: -24,
            max: 24,
            divisions: 48,
            onChanged: (v) => _updateLive(() => _seaOffset = v.round()),
          ),
      ],
    );
  }

  Widget _buildNoiseTab() {
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        _slider(
          label: 'Terrain Noise Zoom',
          valueLabel: '${_noiseScale.toStringAsFixed(2)}×',
          subtitle: 'Lower = dense small features • Higher = giant sweeping ranges',
          value: _noiseScale,
          min: 0.25,
          max: 4.0,
          divisions: 75,
          onChanged: (v) => _updateLive(() => _noiseScale = v),
        ),
        _slider(
          label: 'Fractal Gain (Roughness)',
          valueLabel: _gain.toStringAsFixed(2),
          subtitle: 'Higher values add craggy high-frequency detail',
          value: _gain,
          min: 0.1,
          max: 0.9,
          divisions: 32,
          onChanged: (v) => _updateLive(() => _gain = v),
        ),
        _slider(
          label: 'Fractal Octaves (Detail)',
          valueLabel: '$_octaves layers',
          value: _octaves.toDouble(),
          min: 1,
          max: 5,
          divisions: 4,
          onChanged: (v) => _updateLive(() => _octaves = v.round()),
        ),
        const Divider(height: 20, color: Color(0x22FFFFFF)),
        Row(
          children: [
            const Expanded(child: Text('Noise Algorithm', style: TextStyle(fontSize: 13))),
            DropdownButton<NoiseType?>(
              value: _algorithm,
              isDense: true,
              items: const [
                DropdownMenuItem(value: null, child: Text('OpenSimplex2S')),
                DropdownMenuItem(value: NoiseType.openSimplex2, child: Text('OpenSimplex2')),
                DropdownMenuItem(value: NoiseType.perlin, child: Text('Perlin')),
                DropdownMenuItem(value: NoiseType.value, child: Text('Value (Plateaus)')),
                DropdownMenuItem(value: NoiseType.cellular, child: Text('Cellular (Craters)')),
              ],
              onChanged: (v) => _updateLive(() => _algorithm = v),
            ),
          ],
        ),
        const Divider(height: 24, color: Color(0x22FFFFFF)),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _seedController,
                onChanged: (_) => _updateLive(() {}),
                decoration: const InputDecoration(
                  labelText: 'World Seed',
                  isDense: true,
                ),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton(
              onPressed: _randomizeSeed,
              child: const Text('Random'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildBiomesTab() {
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('Multi-Biome Planet', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          value: _biomesEnabled,
          onChanged: (v) => _updateLive(() => _biomesEnabled = v),
        ),
        if (_biomesEnabled) ...[
          _slider(
            label: 'Biome Size (Zoom)',
            valueLabel: '${_biomeScale.toStringAsFixed(2)}×',
            subtitle: 'Larger = huge continental biomes • Smaller = patchwork',
            value: _biomeScale,
            min: 0.25,
            max: 4.0,
            divisions: 75,
            onChanged: (v) => _updateLive(() => _biomeScale = v),
          ),
          _slider(
            label: 'Temperature Bias',
            valueLabel: _temperatureOffset >= 0
                ? '+${_temperatureOffset.toStringAsFixed(2)} (Hot)'
                : '${_temperatureOffset.toStringAsFixed(2)} (Cold)',
            value: _temperatureOffset,
            min: -1.0,
            max: 1.0,
            divisions: 40,
            onChanged: (v) => _updateLive(() => _temperatureOffset = v),
          ),
          _slider(
            label: 'Moisture Bias',
            valueLabel: _humidityOffset >= 0
                ? '+${_humidityOffset.toStringAsFixed(2)} (Wet)'
                : '${_humidityOffset.toStringAsFixed(2)} (Dry)',
            value: _humidityOffset,
            min: -1.0,
            max: 1.0,
            divisions: 40,
            onChanged: (v) => _updateLive(() => _humidityOffset = v),
          ),
          const Divider(height: 18, color: Color(0x22FFFFFF)),
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Biome Frequencies',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Colors.white70),
                ),
              ),
              TextButton(
                onPressed: () => _updateLive(() {
                  for (final k in _biomeWeights.keys) {
                    _biomeWeights[k] = 1.0;
                  }
                }),
                child: const Text('Reset', style: TextStyle(fontSize: 11)),
              ),
            ],
          ),
          for (final b in _spec.biomes)
            _biomeWeightSlider(
              name: b.name,
              label: kBiomeLabels[b.name] ?? b.name,
              color: kBiomePreviewColors[b.name] ?? const Color(0xFF6BA84F),
              value: _biomeWeights[b.name] ?? 1.0,
              onChanged: (v) => _updateLive(() => _biomeWeights[b.name] = v),
            ),
        ],
      ],
    );
  }

  Widget _biomeWeightSlider({
    required String name,
    required String label,
    required Color color,
    required double value,
    required ValueChanged<double> onChanged,
  }) {
    final tag = value <= 0.01 ? 'OFF' : '${value.toStringAsFixed(1)}×';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                color: value <= 0.01 ? Colors.white24 : color,
                borderRadius: BorderRadius.circular(3),
                border: Border.all(color: Colors.white38, width: 0.7),
              ),
            ),
            const SizedBox(width: 7),
            Expanded(child: Text(label, style: const TextStyle(fontSize: 12))),
            Text(
              tag,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: value <= 0.01 ? Colors.redAccent : Colors.white70,
              ),
            ),
          ],
        ),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 2.5,
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
          ),
          child: Slider(
            value: value.clamp(0.0, 3.0),
            min: 0.0,
            max: 3.0,
            divisions: 30,
            activeColor: color,
            onChanged: onChanged,
          ),
        ),
      ],
    );
  }

  Widget _slider({
    required String label,
    required String valueLabel,
    String? subtitle,
    required double value,
    required double min,
    required double max,
    required int divisions,
    required ValueChanged<double> onChanged,
  }) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text(label, style: const TextStyle(fontSize: 12.5))),
              Text(valueLabel, style: const TextStyle(fontSize: 11.5, color: Colors.white70)),
            ],
          ),
          if (subtitle != null)
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Text(subtitle, style: const TextStyle(fontSize: 10.5, color: Colors.white38)),
            ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 2.5,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
            ),
            child: Slider(
              value: value.clamp(min, max),
              min: min,
              max: max,
              divisions: divisions,
              onChanged: onChanged,
            ),
          ),
        ],
      );
}
