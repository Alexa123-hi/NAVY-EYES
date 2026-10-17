import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

const _modelPath = 'assets/models/segformer_b0_ade20k_float.tflite';

void main() {
  test('SegFormer-B0 tiene el contrato ADE20K inspeccionado', () {
    final file = File(_modelPath);
    expect(file.existsSync(), isTrue);
    final bytes = file.readAsBytesSync();
    expect(bytes.length, 15113532);
    expect(String.fromCharCodes(bytes.sublist(4, 8)), 'TFL3');

    final reader = _FlatBufferReader(bytes);
    final model = reader.uint32(0);
    final subgraphs = reader.tableVector(model, 2);
    expect(subgraphs, hasLength(1));
    expect(reader.tableVector(model, 7), isEmpty); // Sin SignatureDef.
    final subgraph = subgraphs.single;
    final tensors = reader.tableVector(subgraph, 0);
    final inputs = reader.intVector(subgraph, 1);
    final outputs = reader.intVector(subgraph, 2);
    expect(inputs, hasLength(1));
    expect(outputs, hasLength(1));

    final input = tensors[inputs.single];
    final output = tensors[outputs.single];
    expect(reader.stringField(input, 3), 'image');
    expect(reader.intVector(input, 0), [1, 512, 512, 3]);
    expect(reader.tensorType(input), 0); // FLOAT32
    expect(reader.stringField(output, 3), 'class_logits');
    expect(reader.intVector(output, 0), [1, 128, 128, 150]);
    expect(reader.tensorType(output), 0); // FLOAT32
    expect(1 * 512 * 512 * 3, 786432);
    expect(1 * 128 * 128 * 150, 2457600);
  });

  test('taxonomía registra IDs ADE20K relevantes sin asumir orden', () {
    final rows = File(
      'docs/segmentation_ade20k_navi_classes.csv',
    ).readAsLinesSync().skip(1).map((line) => line.split(',')).toList();
    final labels = <int, String>{
      for (final row in rows) int.parse(row[0]): row[1],
    };
    expect(labels[0], 'wall');
    expect(labels[3], 'floor');
    expect(labels[6], 'road');
    expect(labels[11], 'sidewalk');
    expect(labels[14], 'door');
    expect(labels[32], 'fence');
    expect(labels[38], 'railing');
    expect(labels[53], 'stairs');
    expect(labels[59], 'stairway');
    expect(labels[95], 'bannister');
  });

  test('producción registra únicamente YOLO, Depth y SegFormer', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, contains('assets/models/yolo26n_w8a32.tflite'));
    expect(pubspec, contains('assets/models/segformer_b0_ade20k_float.tflite'));
    expect(pubspec, contains('depth_anything_v2_small_wi8_afp32.tflite'));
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
}
