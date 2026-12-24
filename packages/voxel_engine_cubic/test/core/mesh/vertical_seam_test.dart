import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:voxel_engine/core.dart';

/// Air (0) and one opaque grey cube (1): the smallest table the mesher accepts.
ChunkMesher _mesher() => ChunkMesher(
      palette: Float32List.fromList([0, 0, 0, 0, 0.5, 0.5, 0.5, 1]),
      shape: Uint8List.fromList([BlockShape.cube.index, BlockShape.cube.index]),
      opaque: Uint8List.fromList([0, 1]),
      emission: Uint8List.fromList([0, 0]),
    );

/// The mesher ring order: cube, eight horizontal neighbours, below, above.
List<Uint8List?> _ring(Uint8List c, {Uint8List? below, Uint8List? above}) => [
      c, null, null, null, null, null, null, null, null, below, above,
    ];

/// A cube of one block id everywhere.
Uint8List _filled(int id) => Uint8List(ChunkSize.volume)..fillRange(0, ChunkSize.volume, id);

void main() {
  // One stone block on the cube's bottom layer: its downward face reads ring[9].
  final lowCube = Uint8List(ChunkSize.volume)..[ChunkSize.index(5, 0, 5)] = 1;
  // One stone block on the cube's top layer: its upward face reads ring[10].
  final highCube = Uint8List(ChunkSize.volume)..[ChunkSize.index(5, 15, 5)] = 1;

  test('without a vertical neighbour the legacy reading stands (ground below, sky above)', () {
    expect(_mesher().build(0, 1, 0, _ring(lowCube)).solid.faceCount, 5,
        reason: 'four sides plus the top; the bottom reads as solid ground');
    expect(_mesher().build(0, 1, 0, _ring(highCube)).solid.faceCount, 6,
        reason: 'every neighbour of a top-layer block is open: sky above, air below');
  });

  test('a real cube below decides the bottom seam by its data', () {
    expect(_mesher().build(0, 1, 0, _ring(lowCube, below: Uint8List(ChunkSize.volume))).solid.faceCount,
        6, reason: 'air underneath emits the bottom face');
    expect(_mesher().build(0, 1, 0, _ring(lowCube, below: _filled(1))).solid.faceCount, 5,
        reason: 'a real solid cube culls it');
  });

  test('a real cube above decides the top seam by its data', () {
    expect(_mesher().build(0, 1, 0, _ring(highCube, above: Uint8List(ChunkSize.volume))).solid.faceCount,
        6, reason: 'air overhead emits, as the sky reading does');
    expect(_mesher().build(0, 1, 0, _ring(highCube, above: _filled(1))).solid.faceCount, 5,
        reason: 'a real solid cube culls the top face');
  });

  test('the ring carries a cube and its ten neighbours', () {
    final c = Uint8List(ChunkSize.volume);
    expect(() => _mesher().build(0, 1, 0, [c]), throwsArgumentError);
    expect(() => _mesher().build(0, 1, 0, [..._ring(c), null]), throwsArgumentError);
    expect(() => _mesher().build(0, 1, 0, [null, ...ChunkMesher.noNeighbours]), throwsArgumentError);
    expect(ChunkMesher.noNeighbours, hasLength(10));
  });
}
