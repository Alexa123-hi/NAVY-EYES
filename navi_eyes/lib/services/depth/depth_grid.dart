import 'dart:typed_data';

/// Factor de reducción del mapa Depth. 686x518 / 7 = 98x74 celdas (~29 KB):
/// suficiente para medianas por caja sin retener el mapa completo (~1,4 MB).
const depthGridFactor = 7;

/// Reduce un mapa inverse-depth por bloques de [factor]x[factor] (media).
///
/// Debe llamarse antes de [summarizeRelativeDepth], que reordena el buffer.
/// Un bloque con algún valor no finito produce NaN: la celda queda inválida en
/// vez de rellenarse con un valor ficticio. Los bloques del borde pueden ser
/// parciales cuando la dimensión no es múltiplo de [factor].
({Float32List values, int width, int height}) downsampleDepthMap(
  Float32List values, {
  required int width,
  required int height,
  int factor = depthGridFactor,
}) {
  if (width <= 0 ||
      height <= 0 ||
      factor <= 0 ||
      values.length != width * height) {
    throw StateError('Mapa Depth inválido para ${width}x$height.');
  }
  final gridWidth = (width + factor - 1) ~/ factor;
  final gridHeight = (height + factor - 1) ~/ factor;
  final sums = Float64List(gridWidth * gridHeight);
  final counts = Int32List(gridWidth * gridHeight);
  final invalid = Uint8List(gridWidth * gridHeight);
  for (var y = 0; y < height; y++) {
    final rowBase = (y ~/ factor) * gridWidth;
    for (var x = 0; x < width; x++) {
      final cell = rowBase + x ~/ factor;
      final value = values[y * width + x];
      if (!value.isFinite) {
        invalid[cell] = 1;
        continue;
      }
      sums[cell] += value;
      counts[cell]++;
    }
  }
  final grid = Float32List(gridWidth * gridHeight);
  for (var cell = 0; cell < grid.length; cell++) {
    grid[cell] = invalid[cell] == 1 || counts[cell] == 0
        ? double.nan
        : sums[cell] / counts[cell];
  }
  return (values: grid, width: gridWidth, height: gridHeight);
}
