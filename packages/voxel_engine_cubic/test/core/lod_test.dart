import 'package:test/test.dart';
import 'package:voxel_engine/core.dart';
import 'package:voxel_engine/worldgen.dart';

const Map<String, int> _ids = {
  'stone': 1,
  'dirt': 2,
  'grass': 3,
  'water': 4,
};

final _table = VoxelBlockTable(const [
  VoxelBlockDef(shape: BlockShape.cube, solid: false, opaque: false, r: 0, g: 0, b: 0, a: 0),
  VoxelBlockDef(shape: BlockShape.cube, solid: true, opaque: true, r: 0.5, g: 0.5, b: 0.5),
  VoxelBlockDef(shape: BlockShape.cube, solid: true, opaque: true, r: 0.45, g: 0.30, b: 0.18),
  VoxelBlockDef(shape: BlockShape.cube, solid: true, opaque: true, r: 0.30, g: 0.65, b: 0.22),
  VoxelBlockDef(shape: BlockShape.cube, solid: false, opaque: false, r: 0.2, g: 0.4, b: 0.8, a: 0.7),
]);

void main() {
  group('Vec3d floating-origin precision', () {
    test('preserves exact sub-meter offsets at solar-system and galactic scales', () {
      const origin = Vec3d(1.5e11, -2.5e11, 4.0e11); // ~1 AU
      const body = Vec3d(1.5e11 + 12.25, -2.5e11 - 3.5, 4.0e11 + 0.75);
      final (dx, dy, dz) = body.relativeTo(origin);
      expect(dx, closeTo(12.25, 1e-6));
      expect(dy, closeTo(-3.5, 1e-6));
      expect(dz, closeTo(0.75, 1e-6));
    });
  });

  group('BodyLodController', () {
    const planet = CelestialBody(id: 'earth', position: Vec3d.zero, halfExtent: 64.0);

    test('progresses across all 6 tiers from surface to galaxy and back', () {
      final ctrl = BodyLodController(body: planet, fullResRadius: 96.0);
      expect(ctrl.tier, BodyLodTier.lod0Full);

      // Surface -> LOD 0
      ctrl.update(0.016, camera: const Vec3d(0, 66, 0));
      expect(ctrl.tier, BodyLodTier.lod0Full);

      // Beyond R*(1+hysteresis) -> LOD 1
      expect(ctrl.update(0.016, camera: const Vec3d(0, 64 + 120, 0)), isTrue);
      expect(ctrl.tier, BodyLodTier.lod1Mid);
      expect(ctrl.outgoingTier, BodyLodTier.lod0Full);
      expect(ctrl.isCrossfading, isTrue);

      // Crossfade completes after fadeSeconds.
      ctrl.update(0.25, camera: const Vec3d(0, 64 + 120, 0));
      expect(ctrl.isCrossfading, isFalse);
      expect(ctrl.outgoingTier, isNull);
      expect(ctrl.fade, 1.0);

      // Beyond 2R*(1+hysteresis) -> LOD 2
      ctrl.update(0.016, camera: const Vec3d(0, 64 + 240, 0));
      expect(ctrl.tier, BodyLodTier.lod2Far);

      // Beyond 4R*(1+hysteresis) (orbit) -> LOD 3 planet proxy
      ctrl.update(0.016, camera: const Vec3d(0, 64 + 500, 0));
      expect(ctrl.tier, BodyLodTier.lod3PlanetProxy);

      // Interplanetary distance (< 12 px angular diameter) -> LOD 4 system body
      ctrl.update(0.016, camera: const Vec3d(0, 20000, 0));
      expect(ctrl.tier, BodyLodTier.lod4SystemBody);

      // Interstellar / galaxy distance (< 3 px angular diameter) -> LOD 5 galaxy point
      ctrl.update(0.016, camera: const Vec3d(0, 100000, 0));
      expect(ctrl.tier, BodyLodTier.lod5GalaxyPoint);

      // Returning all the way to the surface promotes back to LOD 0.
      ctrl.update(0.016, camera: const Vec3d(0, 70, 0));
      expect(ctrl.tier, BodyLodTier.lod0Full);
    });

    test('hysteresis prevents thrashing when oscillating near a tier boundary', () {
      final ctrl = BodyLodController(body: planet, fullResRadius: 100.0, hysteresis: 0.15);
      // Demote threshold is 115, promote threshold is 85.
      expect(ctrl.update(0.016, camera: const Vec3d(0, 64 + 110, 0)), isFalse);
      expect(ctrl.tier, BodyLodTier.lod0Full);

      expect(ctrl.update(0.016, camera: const Vec3d(0, 64 + 120, 0)), isTrue);
      expect(ctrl.tier, BodyLodTier.lod1Mid);

      // Moving back to 95 (inside the 85..115 deadband) must stay in LOD 1.
      expect(ctrl.update(0.016, camera: const Vec3d(0, 64 + 95, 0)), isFalse);
      expect(ctrl.tier, BodyLodTier.lod1Mid);

      // Crossing below 85 promotes cleanly back to LOD 0.
      expect(ctrl.update(0.016, camera: const Vec3d(0, 64 + 80, 0)), isTrue);
      expect(ctrl.tier, BodyLodTier.lod0Full);
    });
  });

  group('LodProxyBuilder', () {
    final gen = const WorldGenSpec(
      caves: CaveSpec.none,
      biomes: [Biome('plains', top: 'grass', under: 'dirt')],
      planet: PlanetSpec(sideChunks: 8, reliefBlocks: 6), // half = 64
    ).compile(_ids, 7);

    test('buildChunkProxy builds LOD 1 (2x) and LOD 2 (4x) for surface cubes and skips space/core', () {
      // Surface cube on +Y face (y = 64..79 -> cubeY = 4).
      final lod1 = LodProxyBuilder.buildChunkProxy(
        generator: gen,
        table: _table,
        chunkX: 0,
        cubeY: 4,
        chunkZ: 0,
        step: 2,
      );
      final lod2 = LodProxyBuilder.buildChunkProxy(
        generator: gen,
        table: _table,
        chunkX: 0,
        cubeY: 4,
        chunkZ: 0,
        step: 4,
      );
      expect(lod1.isEmpty, isFalse);
      expect(lod2.isEmpty, isFalse);
      expect(lod2.vertexCount, lessThan(lod1.vertexCount), reason: '4x LOD 2 has fewer vertices than 2x LOD 1');

      // Deep space cube well outside the planet -> empty.
      final space = LodProxyBuilder.buildChunkProxy(
        generator: gen,
        table: _table,
        chunkX: 0,
        cubeY: 20,
        chunkZ: 0,
        step: 2,
      );
      expect(space.isEmpty, isTrue);

      // Deep buried interior cube -> empty (0 visible faces).
      final core = LodProxyBuilder.buildChunkProxy(
        generator: gen,
        table: _table,
        chunkX: 0,
        cubeY: 0,
        chunkZ: 0,
        step: 2,
      );
      expect(core.isEmpty, isTrue);
    });

    test('buildPlanetProxy generates a single merged 6-face relief cube', () {
      final proxy = LodProxyBuilder.buildPlanetProxy(generator: gen, table: _table, gridPerFace: 12);
      expect(proxy.isEmpty, isFalse);
      // 6 faces × 12×12 surface quads = at least 864 quads (3456 verts) plus relief skirts.
      expect(proxy.faceCount, greaterThanOrEqualTo(6 * 12 * 12));

      // Verify all six outward face normals are present.
      var hasPx = false, hasNx = false, hasPy = false, hasNy = false, hasPz = false, hasNz = false;
      for (var i = 0; i < proxy.vertexCount; i++) {
        final nx = proxy.normals[i * 3], ny = proxy.normals[i * 3 + 1], nz = proxy.normals[i * 3 + 2];
        if (nx > 0.5) hasPx = true;
        if (nx < -0.5) hasNx = true;
        if (ny > 0.5) hasPy = true;
        if (ny < -0.5) hasNy = true;
        if (nz > 0.5) hasPz = true;
        if (nz < -0.5) hasNz = true;
      }
      expect([hasPx, hasNx, hasPy, hasNy, hasPz, hasNz], everyElement(isTrue));
    });
  });
}
