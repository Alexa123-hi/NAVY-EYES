import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/config/detection_config.dart';
import 'package:navi_eyes/services/detection/object_detection_service.dart';
import 'package:navi_eyes/services/detection/litert_inference_bridge.dart';
import 'package:navi_eyes/services/detection/yolo_output_decoder.dart';

const _channels = 84, _candidates = 8400;

/// Lo mismo que hace `MainActivity.sparseCandidates` en Kotlin: los
/// candidatos con algún puntaje de clase ≥ 0,25, con sus 84 valores.
(Int32List, Float32List) _sparse(Float32List output) {
  final kept = <int>[
    for (var candidate = 0; candidate < _candidates; candidate++)
      if ([
        for (var c = 0; c < 80; c++) output[(4 + c) * _candidates + candidate],
      ].any((score) => score >= 0.25))
        candidate,
  ];
  final values = Float32List(kept.length * _channels);
  for (var j = 0; j < kept.length; j++) {
    for (var channel = 0; channel < _channels; channel++) {
      values[j * _channels + channel] = output[channel * _candidates + kept[j]];
    }
  }
  return (Int32List.fromList(kept), values);
}

/// Salida realista: casi todo ruido bajo y unos cuantos objetos, varios cerca
/// de los umbrales (0,4 semáforos; 0,5 el resto).
Float32List _output(int seed) {
  final random = math.Random(seed);
  final output = Float32List(_channels * _candidates);
  for (var candidate = 0; candidate < _candidates; candidate++) {
    output[candidate] = random.nextDouble();
    output[_candidates + candidate] = random.nextDouble();
    output[2 * _candidates + candidate] = 0.02 + random.nextDouble() * 0.3;
    output[3 * _candidates + candidate] = 0.02 + random.nextDouble() * 0.3;
    for (var c = 0; c < 80; c++) {
      output[(4 + c) * _candidates + candidate] = random.nextDouble() * 0.2;
    }
  }
  for (var i = 0; i < 120; i++) {
    final candidate = random.nextInt(_candidates);
    final classIndex = random.nextInt(80);
    output[(4 + classIndex) * _candidates + candidate] =
        0.3 + random.nextDouble() * 0.7;
  }
  return output;
}

List<String> _describe(List<YoloRawDetection> detections) => [
  for (final d in detections)
    '${d.classIndex} ${d.confidence.toStringAsFixed(6)} '
        '${d.left.toStringAsFixed(4)} ${d.top.toStringAsFixed(4)}',
];

List<YoloRawDetection> _decode(Float32List output) => YoloOutputDecoder.decode(
  output,
  classCount: DetectionConfig.classCount,
  candidateCount: DetectionConfig.candidateCount,
  confidenceThreshold: DetectionConfig.confidenceThreshold,
  iouThreshold: DetectionConfig.iouThreshold,
  maximumDetections: DetectionConfig.maximumDetections,
  labels: yoloCocoLabels,
  classConfidenceThresholds: const {
    DetectionConfig.trafficLightClassIndex:
        DetectionConfig.trafficLightConfidenceThreshold,
  },
);

void main() {
  test('solo los candidatos posibles: mismas detecciones que la salida '
      'completa', () {
    for (final seed in [1, 2, 3, 4, 5]) {
      final full = _output(seed);
      final (indices, values) = _sparse(full);
      expect(indices.length, lessThan(300), reason: 'se manda poco');
      final rebuilt = expandSparseYoloOutput(indices, values);
      expect(
        _describe(_decode(rebuilt)),
        _describe(_decode(full)),
        reason: 'seed $seed',
      );
      expect(_decode(full), isNotEmpty, reason: 'la prueba tiene objetos');
    }
  });

  test('el umbral de envío (0,25) es menor que todos los de YOLO', () {
    expect(DetectionConfig.trafficLightConfidenceThreshold, greaterThan(0.25));
    expect(DetectionConfig.confidenceThreshold, greaterThan(0.25));
  });

  test('rechaza candidatos mal formados', () {
    expect(
      () => expandSparseYoloOutput(Int32List.fromList([1]), Float32List(83)),
      throwsStateError,
    );
    expect(
      () => expandSparseYoloOutput(Int32List.fromList([9000]), Float32List(84)),
      throwsStateError,
    );
    expect(
      () => expandSparseYoloOutput(
        Int32List.fromList([0]),
        Float32List(84)..[5] = double.nan,
      ),
      throwsStateError,
    );
  });
}
