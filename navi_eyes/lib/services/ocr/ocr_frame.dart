import 'dart:typed_data';

import 'package:camera/camera.dart';

/// Un frame de la cámara listo para el OCR, solo en memoria.
///
/// Va en NV21 con la luminancia (plano Y) del frame y el color neutro: el
/// texto se reconoce por contraste de brillo, así que el color no hace falta,
/// y así no se cambia el formato YUV de la cámara que usan YOLO, Depth y
/// SegFormer.
class OcrFrame {
  const OcrFrame({
    required this.nv21,
    required this.width,
    required this.height,
    required this.rotationDegrees,
  });

  final Uint8List nv21;
  final int width;
  final int height;

  /// Giro para ver el frame derecho (0, 90, 180 o 270).
  final int rotationDegrees;
}

/// Copia la luminancia sin el relleno de cada fila ([bytesPerRow]) y llena
/// el croma con 128 (gris). `null` si los datos no alcanzan para el tamaño.
OcrFrame? ocrFrameFromLuminance({
  required Uint8List luminance,
  required int bytesPerRow,
  required int width,
  required int height,
  required int rotationDegrees,
}) {
  if (width <= 0 ||
      height <= 0 ||
      bytesPerRow < width ||
      luminance.length < bytesPerRow * (height - 1) + width) {
    return null;
  }
  final lumaSize = width * height;
  final chromaSize = ((width + 1) ~/ 2) * ((height + 1) ~/ 2) * 2;
  final nv21 = Uint8List(lumaSize + chromaSize);
  for (var row = 0; row < height; row++) {
    nv21.setRange(row * width, (row + 1) * width, luminance, row * bytesPerRow);
  }
  nv21.fillRange(lumaSize, nv21.length, 128);
  return OcrFrame(
    nv21: nv21,
    width: width,
    height: height,
    rotationDegrees: rotationDegrees,
  );
}

/// El frame del stream es prestado: hay que copiarlo antes de soltarlo.
OcrFrame? ocrFrameFromCameraImage(
  CameraImage image, {
  required int rotationDegrees,
}) {
  if (image.planes.isEmpty) return null;
  final luma = image.planes.first;
  return ocrFrameFromLuminance(
    luminance: luma.bytes,
    bytesPerRow: luma.bytesPerRow,
    width: image.width,
    height: image.height,
    rotationDegrees: rotationDegrees,
  );
}
