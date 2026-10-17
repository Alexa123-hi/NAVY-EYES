import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('el archivo YOLO26n integrado tiene el contrato real esperado', () {
    final bytes = File('assets/models/yolo26n_w8a32.tflite').readAsBytesSync();
    final reader = _FlatBufferReader(bytes);
    expect(String.fromCharCodes(bytes.sublist(4, 8)), 'TFL3');

    final model = reader.uint32(0);
    final subgraph = reader.tableVector(model, 2).single;
    final tensors = reader.tableVector(subgraph, 0);
    final inputIndex = reader.intVector(subgraph, 1).single;
    final outputIndex = reader.intVector(subgraph, 2).single;
    final input = tensors[inputIndex];
    final output = tensors[outputIndex];

    expect(reader.intVector(input, 0), [1, 3, 640, 640]);
    expect(_tensorType(reader, input), 0); // FLOAT32
    expect(reader.intVector(output, 0), [1, 84, 8400]);
    expect(_tensorType(reader, output), 0); // FLOAT32
  });
}

int _tensorType(_FlatBufferReader reader, int tensor) {
  final typeField = reader.field(tensor, 1);
  return typeField == null ? 0 : reader.uint8(typeField);
}

class _FlatBufferReader {
  _FlatBufferReader(Uint8List bytes) : data = ByteData.sublistView(bytes);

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
}
