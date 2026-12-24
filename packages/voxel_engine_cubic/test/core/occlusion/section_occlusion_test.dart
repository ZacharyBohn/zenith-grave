import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:voxel_engine/core.dart';

const _negX = ChunkVisibility.negX, _posX = ChunkVisibility.posX;
const _negY = ChunkVisibility.negY, _posY = ChunkVisibility.posY;
const _negZ = ChunkVisibility.negZ, _posZ = ChunkVisibility.posZ;

/// The window every test searches: 9 × 9 cubes around the origin. A cubic
/// chunk is one visibility section, so every search runs from section 0.
const ChunkPos _min = (x: -4, y: 0, z: -4), _max = (x: 4, y: 0, z: 4);
const ChunkPos _origin = (x: 0, y: 0, z: 0);

Set<ChunkPos> _window() => {
  for (var z = _min.z; z <= _max.z; z++)
    for (var x = _min.x; x <= _max.x; x++) (x: x, y: 0, z: z),
};

/// A visibility joining [pairs], nothing else.
ChunkVisibility _with(List<(int, int)> pairs) => ChunkVisibility(
  Uint16List(1)..[0] = pairs.fold(0, (m, p) => m | 1 << ChunkVisibility.pairBit(p.$1, p.$2)),
);

/// A cube whose every face is open: air from border to border.
final ChunkVisibility _openCube = _with([for (var a = 0; a < 6; a++) for (var b = a + 1; b < 6; b++) (a, b)]);

/// A sealed cube: no face joins any other.
final ChunkVisibility _solidCube = _with(const []);

/// Every chunk of the window is [base] unless [world] names it; a key mapped
/// to null is a chunk with no mesh yet.
SectionOcclusion _search(ChunkVisibility base, [Map<ChunkPos, ChunkVisibility?> world = const {}]) =>
    SectionOcclusion((pos) => world.containsKey(pos) ? world[pos] : base);

Set<ChunkPos> _from(SectionOcclusion search, ChunkPos camera, int section) {
  search.update(camera, section, min: _min, max: _max);
  return search.reached;
}

/// The camera's chunk and its four side neighbours: what a camera sees from a
/// cube that leads nowhere. Vertical faces leave the single-section window, so
/// only these five are ever reached from a sealed start.
const Set<ChunkPos> _cell = {(x: 0, y: 0, z: 0), (x: -1, y: 0, z: 0), (x: 1, y: 0, z: 0), (x: 0, y: 0, z: -1), (x: 0, y: 0, z: 1)};

void main() {
  test('an open world reaches every chunk', () {
    expect(_from(_search(ChunkVisibility.open), _origin, 0), _window());
  });

  test('a sealed cave reaches only its own chunk and the walls around it', () {
    final search = _search(_solidCube, {
      _origin: _with(const []),
    });
    expect(_from(search, _origin, 0), _cell);
  });

  test('an open corridor beyond the first ring carries sight down its row', () {
    // Every chunk of the z = 0 row joins -x to +x; a solid world elsewhere.
    final world = <ChunkPos, ChunkVisibility>{
      for (var x = _min.x; x <= _max.x; x++) (x: x, y: 0, z: 0): _with([(_negX, _posX)]),
    };
    final reached = _from(_search(_solidCube, world), _origin, 0);
    expect(reached, containsAll(<ChunkPos>[for (var x = _min.x; x <= _max.x; x++) (x: x, y: 0, z: 0)]));
    // The first ring reaches the sides of the camera too, but sight does not
    // leave the row.
    expect(reached, containsAll(<ChunkPos>[(x: 0, y: 0, z: 1), (x: 0, y: 0, z: -1)]));
    expect(reached, isNot(contains((x: 4, y: 0, z: 1))));
    expect(reached, isNot(contains((x: 2, y: 0, z: -1))));
  });

  test('a chunk with no mesh is crossed as open', () {
    final tunnel = _with([(_negX, _posX)]);
    final world = <ChunkPos, ChunkVisibility?>{
      for (var x = _min.x; x <= _max.x; x++) (x: x, y: 0, z: 0): tunnel,
      (x: 2, y: 0, z: 0): null,
    };
    final reached = _from(_search(_with(const []), world), _origin, 0);
    expect(
      reached,
      containsAll(<ChunkPos>[(x: 4, y: 0, z: 0), (x: -4, y: 0, z: 0), (x: 2, y: 0, z: 1), (x: 2, y: 0, z: -1)]),
    );
    expect(reached, isNot(contains((x: 4, y: 0, z: 1))));
    final closed = _from(_search(_with(const []), {...world, (x: 2, y: 0, z: 0): _with(const [])}), _origin, 0);
    expect(closed, isNot(contains((x: 3, y: 0, z: 0))));
  });

  test('the camera reaches out of a cube of solid stone (a third-person camera inside a hill)', () {
    final reached = _from(_search(_with(const [])), _origin, 0);
    expect(reached, _cell);
  });

  test('a U tunnel does not see past its bend', () {
    // From the camera's chunk east to x 3, north to z 2, then back west: the
    // last leg runs against the first one's direction.
    final world = <ChunkPos, ChunkVisibility>{
      (x: 1, y: 0, z: 0): _with([(_negX, _posX)]),
      (x: 2, y: 0, z: 0): _with([(_negX, _posX)]),
      (x: 3, y: 0, z: 0): _with([(_negX, _posZ)]),
      (x: 3, y: 0, z: 1): _with([(_negZ, _posZ)]),
      (x: 3, y: 0, z: 2): _with([(_negZ, _negX)]),
      (x: 2, y: 0, z: 2): _with([(_posX, _negX)]),
      (x: 1, y: 0, z: 2): _with([(_posX, _negX)]),
    };
    final reached = _from(_search(_with(const []), world), _origin, 0);
    expect(reached, {..._cell, (x: 2, y: 0, z: 0), (x: 3, y: 0, z: 0), (x: 3, y: 0, z: 1), (x: 3, y: 0, z: 2)});
  });

  test('the search never leaves the window', () {
    final reached = _from(_search(ChunkVisibility.open), (x: 4, y: 0, z: -4), 0);
    expect(reached, _window());
  });

  test('the same inputs twice do not rerun; a new camera or window does', () {
    final search = _search(ChunkVisibility.open);
    expect(search.update(_origin, 0, min: _min, max: _max), isTrue);
    expect(search.update(_origin, 0, min: _min, max: _max), isFalse);
    expect(search.update((x: 1, y: 0, z: 0), 0, min: _min, max: _max), isTrue);
    expect(
      search.update((x: 1, y: 0, z: 0), 0, min: _min, max: (x: 5, y: 0, z: 4)),
      isTrue, // A wider window reruns the search.
    );
    expect(search.update((x: 1, y: 0, z: 0), 0, min: _min, max: (x: 5, y: 0, z: 4)), isFalse);
  });

  test('markChanged reruns, but only for a chunk in the window', () {
    final world = <ChunkPos, ChunkVisibility?>{
      (x: 1, y: 0, z: 0): _with(const []), // The eastern neighbour is sealed.
    };
    final search = _search(_solidCube, world);
    expect(_from(search, _origin, 0), _cell);
    search.markChanged((x: 9, y: 0, z: 9));
    expect(search.update(_origin, 0, min: _min, max: _max), isFalse); // Outside the window.
    world[(x: 1, y: 0, z: 0)] = _with([(_negX, _posX)]);
    search.markChanged((x: 1, y: 0, z: 0));
    expect(search.update(_origin, 0, min: _min, max: _max), isTrue);
    expect(search.reached, contains((x: 2, y: 0, z: 0))); // Sight now runs past the sealed chunk.
  });

  test('sectionAt places every height into the cube’s single section', () {
    // A cubic chunk is one section tall: clamping to [0, sections - 1] folds
    // every world height into it.
    expect(SectionOcclusion.sectionAt(0), 0);
    expect(SectionOcclusion.sectionAt(15.9), 0);
    expect(SectionOcclusion.sectionAt(16), 0);
    expect(SectionOcclusion.sectionAt(127.5), 0);
    expect(SectionOcclusion.sectionAt(300), 0);
    expect(SectionOcclusion.sectionAt(-20), 0);
  });

  test('a camera outside the window or a section past the world is refused', () {
    final search = _search(ChunkVisibility.open);
    expect(() => search.update((x: 5, y: 0, z: 0), 0, min: _min, max: _max), throwsArgumentError);
    expect(() => search.update(_origin, 1, min: _min, max: _max), throwsRangeError);
  });
}