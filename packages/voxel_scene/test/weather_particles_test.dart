import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';
import 'package:voxel_scene/voxel_scene.dart';

void main() {
  test('rain falls fast through the box and keeps it full', () {
    final rain = WeatherParticles.rainSystem(900);
    for (var i = 0; i < 4 * 60; i++) {
      rain.step(1 / 60);
    }
    final s = rain.storage;
    expect(s.aliveCount, greaterThan(800), reason: 'the rate replaces the drops as they land');
    expect(s.aliveCount, lessThanOrEqualTo(900));
    for (var i = 0; i < s.aliveCount; i++) {
      expect(s.velY[i], lessThan(-12.0), reason: 'a drop falls at about 16 m/s');
      expect(s.posX[i].abs(), lessThan(WeatherParticles.reach + 8.0), reason: 'a breeze slants it a little');
      expect(s.posZ[i].abs(), lessThanOrEqualTo(WeatherParticles.reach + 1e-3));
      expect(s.posY[i], greaterThan(-2.6 * WeatherParticles.height), reason: 'it dies after falling twice the height');
    }
  });

  test('snow drifts down slowly', () {
    final snow = WeatherParticles.snowSystem(500);
    for (var i = 0; i < 4 * 60; i++) {
      snow.step(1 / 60);
    }
    final s = snow.storage;
    expect(s.aliveCount, greaterThan(0));
    for (var i = 0; i < s.aliveCount; i++) {
      expect(s.velY[i], inInclusiveRange(-2.5, -1.5));
    }
  });

  test('no particles is refused', () {
    expect(() => WeatherParticles.rainSystem(0), throwsArgumentError);
  });

  test('PlanetWeatherShell places clouds on all six faces around the planet', () {
    expect(PlanetWeatherShell.defaultAltitude, 450.0);
    final boxes = PlanetWeatherShell.cloudBoxes(seed: 2024);
    expect(boxes, isNotEmpty);

    // Every one of the six faces (+X, -X, +Y, -Y, +Z, -Z) must have clouds.
    final facesHit = <String>{};
    for (final b in boxes) {
      final c = b.center;
      final ax = c.x.abs(), ay = c.y.abs(), az = c.z.abs();
      if (ax >= ay && ax >= az) {
        facesHit.add(c.x > 0 ? '+X' : '-X');
      } else if (ay >= ax && ay >= az) {
        facesHit.add(c.y > 0 ? '+Y' : '-Y');
      } else {
        facesHit.add(c.z > 0 ? '+Z' : '-Z');
      }
    }
    expect(facesHit, {'+X', '-X', '+Y', '-Y', '+Z', '-Z'});
  });

  test('PlanetWeatherShell.contains bounds weather to defaultAltitude above the planet surface', () {
    final center = Vector3.zero();
    const surfaceHalf = 64.0;
    expect(PlanetWeatherShell.radiusFor(surfaceHalf), 514.0);

    // On the surface and 250 blocks up on any face: inside the weather layer.
    expect(PlanetWeatherShell.contains(Vector3(0, 65, 0), center: center, surfaceHalf: surfaceHalf), isTrue);
    expect(PlanetWeatherShell.contains(Vector3(0, 0, -314), center: center, surfaceHalf: surfaceHalf), isTrue);
    expect(PlanetWeatherShell.contains(Vector3(513, 0, 0), center: center, surfaceHalf: surfaceHalf), isTrue);

    // Past 450 blocks above the surface (in space): outside the weather layer.
    expect(PlanetWeatherShell.contains(Vector3(0, 515, 0), center: center, surfaceHalf: surfaceHalf), isFalse);
    expect(PlanetWeatherShell.contains(Vector3(0, 0, -515), center: center, surfaceHalf: surfaceHalf), isFalse);
    expect(PlanetWeatherShell.contains(Vector3(-600, 0, 0), center: center, surfaceHalf: surfaceHalf), isFalse);
  });

  test('PlanetWeatherShell.faceOrderFrontToBack ranks nearest faces first for stencil-once draws', () {
    // Camera high above +Y, biased toward +X and -Z: nearest order is +Y (2), +X (0), -Z (5), +Z (4), -X (1), -Y (3).
    final order = PlanetWeatherShell.faceOrderFrontToBack(Vector3(0.6, 2.0, -0.2));
    expect(order, [2, 0, 5, 4, 1, 3]);
  });
}
