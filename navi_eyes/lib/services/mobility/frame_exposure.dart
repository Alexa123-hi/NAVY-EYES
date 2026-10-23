import 'dart:math' as math;
import 'dart:typed_data';

/// Brillo medio y contraste (desviación típica de la luminancia, 0–255) del
/// frame. Sirve para saber si la cámara ve algo: muy oscuro y sin contraste
/// significa tapada, pegada a una superficie o sin luz.
class FrameExposure {
  const FrameExposure({required this.meanLuma, required this.lumaStdDev});

  final double meanLuma;
  final double lumaStdDev;

  /// Casi negro y uniforme.
  bool isBlocked({double maxMean = 28, double maxStdDev = 10}) =>
      meanLuma <= maxMean && lumaStdDev <= maxStdDev;
}

/// Muestra ~[samples] píxeles en rejilla del RGB orientado (3 bytes por
/// píxel). Null si el buffer no corresponde a las dimensiones.
FrameExposure? measureFrameExposure(
  Uint8List rgb, {
  required int width,
  required int height,
  int samples = 4096,
}) {
  if (width <= 0 || height <= 0 || rgb.length != width * height * 3) {
    return null;
  }
  final step = math.max(1, math.sqrt(width * height / samples).floor());
  var count = 0;
  var sum = 0.0;
  var sumSquares = 0.0;
  for (var y = step ~/ 2; y < height; y += step) {
    for (var x = step ~/ 2; x < width; x += step) {
      final i = (y * width + x) * 3;
      final luma = 0.299 * rgb[i] + 0.587 * rgb[i + 1] + 0.114 * rgb[i + 2];
      sum += luma;
      sumSquares += luma * luma;
      count++;
    }
  }
  if (count == 0) return null;
  final mean = sum / count;
  final variance = math.max(0.0, sumSquares / count - mean * mean);
  return FrameExposure(meanLuma: mean, lumaStdDev: math.sqrt(variance));
}
