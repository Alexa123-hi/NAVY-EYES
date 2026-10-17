import 'dart:io';
import 'dart:typed_data';

void main(List<String> arguments) {
  final bytes = File(arguments.single).readAsBytesSync();
  final reader = Reader(bytes);
  final model = reader.uint32(0);
  final subgraphs = reader.tableVector(model, 2);
  stdout.writeln('subgraphs=${subgraphs.length}');
  for (final subgraph in subgraphs) {
    final tensors = reader.tableVector(subgraph, 0);
    final inputs = reader.intVector(subgraph, 1);
    final outputs = reader.intVector(subgraph, 2);
    stdout.writeln('tensors=${tensors.length} inputs=$inputs outputs=$outputs');
    for (final index in {...inputs, ...outputs}) {
      final tensor = tensors[index];
      stdout.writeln(
        'tensor[$index] name=${reader.stringField(tensor, 3)} '
        'shape=${reader.intVector(tensor, 0)} type=${reader.tensorType(tensor)}',
      );
    }
    for (var index = 0; index < tensors.length; index++) {
      final tensor = tensors[index];
      final shape = reader.intVector(tensor, 0);
      if (shape.contains(151) || shape.contains(32)) {
        stdout.writeln(
          'classTensor[$index] name=${reader.stringField(tensor, 3)} '
          'shape=$shape type=${reader.tensorType(tensor)}',
        );
      }
    }
  }
}

class Reader {
  Reader(this.bytes) : data = ByteData.sublistView(bytes);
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
    final location = field(tensor, 1);
    return location == null ? 0 : uint8(location);
  }

  String? stringField(int table, int index) {
    final location = field(table, index);
    if (location == null) return null;
    final string = indirect(location);
    final length = uint32(string);
    return String.fromCharCodes(bytes.sublist(string + 4, string + 4 + length));
  }
}
