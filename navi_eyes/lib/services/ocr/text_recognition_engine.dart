import 'dart:ui' show Size;

import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';

import 'ocr_frame.dart';

/// Reconoce el texto de un frame. Devuelve los bloques, cada uno con sus
/// líneas, en el orden que da el motor.
abstract interface class TextRecognitionEngine {
  Future<List<List<String>>> recognize(OcrFrame frame);
}

/// Google ML Kit con el modelo latino (español incluido) dentro de la APK:
/// reconoce sin Internet y la imagen no sale del teléfono. El reconocedor se
/// abre para cada lectura y se cierra al terminar, así no queda nada cargado
/// entre lecturas.
class MlKitTextRecognitionEngine implements TextRecognitionEngine {
  const MlKitTextRecognitionEngine();

  @override
  Future<List<List<String>>> recognize(OcrFrame frame) async {
    final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
    try {
      final result = await recognizer.processImage(
        InputImage.fromBytes(
          bytes: frame.nv21,
          metadata: InputImageMetadata(
            size: Size(frame.width.toDouble(), frame.height.toDouble()),
            rotation:
                InputImageRotationValue.fromRawValue(frame.rotationDegrees) ??
                InputImageRotation.rotation0deg,
            format: InputImageFormat.nv21,
            bytesPerRow: frame.width,
          ),
        ),
      );
      return [
        for (final block in result.blocks)
          [for (final line in block.lines) line.text],
      ];
    } finally {
      await recognizer.close();
    }
  }
}
