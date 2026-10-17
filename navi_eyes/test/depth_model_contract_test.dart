import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Depth Anything V2 Small tiene el contrato LiteRT inspeccionado', () {
    final bytes = File(
      'assets/models/depth_anything_v2_small_wi8_afp32.tflite',
    ).readAsBytesSync();
    expect(bytes.length, 27733680);
    expect(String.fromCharCodes(bytes.sublist(4, 8)), 'TFL3');

    final reader = _FlatBufferReader(bytes);
    final model = reader.uint32(0);
    final subgraphs = reader.tableVector(model, 2);
    expect(subgraphs, hasLength(1));
    final subgraph = subgraphs.single;
    final tensors = reader.tableVector(subgraph, 0);
    final inputIndexes = reader.intVector(subgraph, 1);
    final outputIndexes = reader.intVector(subgraph, 2);
    expect(inputIndexes, hasLength(1));
    expect(outputIndexes, hasLength(1));

    final input = tensors[inputIndexes.single];
    final output = tensors[outputIndexes.single];
    expect(reader.intVector(input, 0), [1, 3, 518, 686]);
    expect(reader.tensorType(input), 0); // FLOAT32
    expect(reader.stringField(input, 3), 'serving_default_args_0');
    expect(reader.intVector(output, 0), [1, 518, 686]);
    expect(reader.tensorType(output), 0); // FLOAT32
    expect(reader.stringField(output, 3), 'serving_default_output_0_output');

    // TensorType.INT8 = 9: confirma que la variante contiene pesos INT8.
    expect(tensors.any((tensor) => reader.tensorType(tensor) == 9), isTrue);
    expect(reader.containsAscii('serving_default'), isTrue);
    expect(reader.containsAscii('args_0'), isTrue);
    expect(reader.containsAscii('output_0'), isTrue);
  });
}

class _FlatBufferReader {
  _FlatBufferReader(this.bytes) : data = ByteData.sublistView(bytes);

  final Uint8List bytes;
  final ByteData data;

  int uint8(int offset) => data.getUint8(offset);
  int uint16(int offset) => data.getUint16(offset, Endian.little);
  int uint32(int offset) => data.getUint32(offset, Endian.little);
  int int32(int offset) => data.getInt32(offset, Endian.little);

  int? field(int table, int index) {
    final vtable = table - int32(table);
    final entry = vtable + 4 + index * 2;
    if (entry + 2 > vtable + uint16(vtable)) return null;
    final relative = uint16(entry);
    return relative == 0 ? null : table + relative;
  }

  int indirect(int offset) => offset + uint32(offset);

  (int, int)? vector(int table, int index) {
    final location = field(table, index);
    if (location == null) return null;
    final vector = indirect(location);
    return (vector + 4, uint32(vector));
  }

  List<int> tableVector(int table, int index) {
    final value = vector(table, index);
    if (value == null) return const [];
    return List.generate(
      value.$2,
      (item) => indirect(value.$1 + item * 4),
      growable: false,
    );
  }

  List<int> intVector(int table, int index) {
    final value = vector(table, index);
    if (value == null) return const [];
    return List.generate(
      value.$2,
      (item) => int32(value.$1 + item * 4),
      growable: false,
    );
  }

  int tensorType(int tensor) {
    final typeField = field(tensor, 1);
    return typeField == null ? 0 : uint8(typeField);
  }

  String? stringField(int table, int index) {
    final location = field(table, index);
    if (location == null) return null;
    final string = indirect(location);
    final length = uint32(string);
    return String.fromCharCodes(bytes.sublist(string + 4, string + 4 + length));
  }

  bool containsAscii(String value) {
    final target = value.codeUnits;
    for (var start = 0; start <= bytes.length - target.length; start++) {
      var matches = true;
      for (var index = 0; index < target.length; index++) {
        if (bytes[start + index] != target[index]) {
          matches = false;
          break;
        }
      }
      if (matches) return true;
    }
    return false;
  }
}
