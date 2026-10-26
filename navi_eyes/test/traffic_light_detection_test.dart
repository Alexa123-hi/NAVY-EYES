import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/services/detection/detection_math.dart';
import 'package:navi_eyes/services/detection/object_detection_service.dart';
import 'package:navi_eyes/services/detection/yolo_output_decoder.dart';

import 'support/mobility_fixtures.dart';

/// Salida YOLO falsa con un solo candidato de la clase [classIndex].
Float32List _output(int classIndex, double score) {
  const candidates = 8400, channels = 84;
  final out = Float32List(channels * candidates);
  out[0] = 0.5;
  out[candidates] = 0.5;
  out[2 * candidates] = 0.05;
  out[3 * candidates] = 0.1;
  out[(4 + classIndex) * candidates] = score;
  return out;
}

List<YoloRawDetection> _decode(Float32List output) => YoloOutputDecoder.decode(
  output,
  classCount: 80,
  candidateCount: 8400,
  confidenceThreshold: 0.5,
  iouThreshold: 0.45,
  maximumDetections: 25,
  labels: yoloCocoLabels,
  classConfidenceThresholds: const {9: 0.4},
);

void main() {
  test('los semáforos se aceptan desde 0,4; lo demás sigue en 0,5', () {
    expect(_decode(_output(9, 0.45)), hasLength(1));
    expect(_decode(_output(9, 0.35)), isEmpty);
    expect(_decode(_output(0, 0.45)), isEmpty);
    expect(_decode(_output(0, 0.55)), hasLength(1));
  });

  test('el zoom suma semáforos nuevos y no duplica los que ya estaban', () {
    final full = [
      detected('traffic light', const Rect.fromLTRB(0.4, 0.1, 0.45, 0.2)),
      detected('person', const Rect.fromLTRB(0.1, 0.4, 0.3, 0.9)),
    ];
    final zoomed = [
      detected(
        'traffic light',
        const Rect.fromLTRB(0.401, 0.1, 0.451, 0.2),
        confidence: 0.9,
      ),
      detected('traffic light', const Rect.fromLTRB(0.8, 0.05, 0.82, 0.1)),
    ];
    final merged = mergeTrafficLights(full, zoomed);
    expect(merged.where((o) => o.label == 'traffic light'), hasLength(2));
    expect(merged.where((o) => o.label == 'person'), hasLength(1));
    expect(
      merged.firstWhere((o) => o.label == 'traffic light').confidence,
      0.9,
    );
  });

  test('el tensor del zoom copia la región pedida con letterbox', () {
    const frameW = 100, frameH = 80;
    final rgb = Uint8List(frameW * frameH * 3);
    // Píxel rojo en (60, 10): queda dentro de la región derecha-arriba.
    rgb[(10 * frameW + 60) * 3] = 255;
    final geometry = LetterboxTransform.fromFrame(
      frameWidth: 50,
      frameHeight: 40,
      inputWidth: 640,
      inputHeight: 640,
    );
    final input = Float32List(640 * 640 * 3);
    fillLetterboxedInput(
      input,
      rgb,
      frameWidth: frameW,
      regionLeft: 50,
      regionTop: 0,
      geometry: geometry,
    );
    // (60-50, 10) en la región → escala 12,8 → (128..140, 128..140) + relleno.
    final x = 10 * 640 ~/ 50 + 2 + geometry.padLeft;
    final y = 10 * 640 ~/ 50 + 2 + geometry.padTop;
    expect(input[y * 640 + x], 1.0);
    expect(input[0], closeTo(114 / 255, 1e-6));
  });
}
