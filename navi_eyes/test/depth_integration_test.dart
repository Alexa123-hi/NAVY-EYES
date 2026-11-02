import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/services/depth/depth_analysis_service.dart';
import 'package:navi_eyes/services/depth/depth_inference_bridge.dart';
import 'package:navi_eyes/services/depth/depth_preprocessor.dart';
import 'package:navi_eyes/services/depth/depth_summary.dart';

void main() {
  group('contrato y preprocesamiento Depth', () {
    test('contrato es FLOAT32 NCHW 686x518', () {
      expect(depthInputShape, [1, 3, 518, 686]);
      expect(depthOutputShape, [1, 518, 686]);
      expect(depthInputElementCount, 1066044);
      expect(depthOutputElementCount, 355348);
      expect(depthInputByteCount, 4264176);
      expect(depthOutputByteCount, 1421392);
      validateDepthTensorContract(
        inputShape: depthInputShape,
        inputType: 'FLOAT32',
        outputShape: depthOutputShape,
        outputType: 'FLOAT32',
      );
    });

    test('normalización ImageNet y planos NCHW son correctos', () {
      final input = DepthPreprocessor().prepare(
        orientedRgb: Uint8List.fromList([255, 0, 128]),
        width: 1,
        height: 1,
      );
      final plane = depthInputWidth * depthInputHeight;
      expect(input, hasLength(depthInputElementCount));
      expect(input[0], closeTo(normalizedDepthChannel(255, 0), 1e-5));
      expect(input[plane], closeTo(normalizedDepthChannel(0, 1), 1e-5));
      expect(input[plane * 2], closeTo(normalizedDepthChannel(128, 2), 1e-5));
    });

    test('izquierda y derecha conservan la orientación del RGB compartido', () {
      final input = DepthPreprocessor().prepare(
        orientedRgb: Uint8List.fromList([
          255, 0, 0, // izquierda roja
          0, 0, 255, // derecha azul
        ]),
        width: 2,
        height: 1,
      );
      final plane = depthInputWidth * depthInputHeight;
      expect(input.first, greaterThan(input[plane * 2]));
      expect(
        input[depthInputWidth - 1],
        lessThan(input[plane * 2 + depthInputWidth - 1]),
      );
    });

    test('bicúbico optimizado conserva la formulación de referencia', () {
      final rgb = Uint8List.fromList(
        List<int>.generate(4 * 3 * 3, (i) => (i * 37) % 256),
      );
      final actual = DepthPreprocessor().prepare(
        orientedRgb: rgb,
        width: 4,
        height: 3,
      );
      final plane = depthInputWidth * depthInputHeight;
      for (final point in <(int, int)>[
        (0, 0),
        (depthInputWidth ~/ 2, depthInputHeight ~/ 2),
        (depthInputWidth - 1, depthInputHeight - 1),
        (137, 401),
      ]) {
        for (var channel = 0; channel < 3; channel++) {
          final index = channel * plane + point.$2 * depthInputWidth + point.$1;
          expect(
            actual[index],
            closeTo(
              _referenceNormalizedSample(
                rgb,
                sourceWidth: 4,
                sourceHeight: 3,
                targetX: point.$1,
                targetY: point.$2,
                channel: channel,
              ),
              2e-5,
            ),
          );
        }
      }
    });

    test('rechaza RGB con dimensiones incoherentes', () {
      expect(
        () => validateOrientedRgb(Uint8List(5), width: 2, height: 1),
        throwsStateError,
      );
    });
  });

  group('resumen espacial relativo', () {
    test('mapa uniforme produce tres regiones neutrales', () {
      final summary = summarizeRelativeDepth(
        Float32List.fromList(List.filled(18, 7)),
        width: 6,
        height: 3,
      );
      expect(summary.minimum, 7);
      expect(summary.maximum, 7);
      expect(summary.mean, 7);
      expect([summary.left, summary.front, summary.right], [0.5, 0.5, 0.5]);
    });

    test('región frontal con inverse-depth mayor resulta más próxima', () {
      final summary = _regionalSummary(left: 1, front: 9, right: 2);
      expect(summary.front, greaterThan(summary.left));
      expect(summary.front, greaterThan(summary.right));
    });

    test('región izquierda con inverse-depth mayor resulta más próxima', () {
      final summary = _regionalSummary(left: 9, front: 2, right: 1);
      expect(summary.left, greaterThan(summary.front));
      expect(summary.left, greaterThan(summary.right));
    });

    test('región derecha con inverse-depth mayor resulta más próxima', () {
      final summary = _regionalSummary(left: 1, front: 2, right: 9);
      expect(summary.right, greaterThan(summary.left));
      expect(summary.right, greaterThan(summary.front));
    });

    test('rechaza valores no finitos', () {
      expect(
        () => summarizeRelativeDepth(
          Float32List.fromList([1, double.nan, 2]),
          width: 3,
          height: 1,
        ),
        throwsStateError,
      );
    });

    test('acepta un mapa de solo lectura y no lo modifica', () {
      // En el teléfono la salida del canal nativo llega de solo lectura.
      final values = Float32List.fromList(
        List<double>.generate(12 * 9, (index) => ((index * 17) % 31) / 7),
      );
      final original = Float32List.fromList(values);
      final expected = _referenceSummary(values, width: 12, height: 9);
      final actual = summarizeRelativeDepth(
        values.asUnmodifiableView(),
        width: 12,
        height: 9,
      );
      expect(values, original);
      expect(actual.robustLow, closeTo(expected.robustLow, 1e-7));
      expect(actual.robustHigh, closeTo(expected.robustHigh, 1e-7));
      expect(actual.front, closeTo(expected.front, 1e-7));
    });

    test('quickselect conserva percentiles y medianas de referencia', () {
      final values = Float32List.fromList(
        List<double>.generate(12 * 9, (index) => ((index * 17) % 31) / 7),
      );
      final expected = _referenceSummary(values, width: 12, height: 9);
      final actual = summarizeRelativeDepth(
        Float32List.fromList(values),
        width: 12,
        height: 9,
      );
      expect(actual.minimum, expected.minimum);
      expect(actual.maximum, expected.maximum);
      expect(actual.mean, closeTo(expected.mean, 1e-12));
      expect(actual.robustLow, closeTo(expected.robustLow, 1e-7));
      expect(actual.robustHigh, closeTo(expected.robustHigh, 1e-7));
      expect(actual.left, closeTo(expected.left, 1e-7));
      expect(actual.front, closeTo(expected.front, 1e-7));
      expect(actual.right, closeTo(expected.right, 1e-7));
    });
  });

  test('servicio mantiene runtime persistente y libera una sola vez', () async {
    final bridge = _FakeDepthBridge();
    final service = DepthAnalysisService(bridge: bridge);
    await service.initialize();
    await service.initialize();
    final observation = await service.analyze(
      orientedRgb: Uint8List.fromList([128, 128, 128]),
      width: 1,
      height: 1,
      generation: 9,
      schedulerWaitTime: const Duration(milliseconds: 2),
      rgbCopyTime: const Duration(milliseconds: 3),
    );
    expect(bridge.initializeCount, 1);
    expect(bridge.runCount, 1);
    expect(bridge.lastInput, hasLength(depthInputElementCount));
    expect(observation.generation, 9);
    expect(observation.leftProximity, 0.5);
    expect(observation.schedulerWaitTime, const Duration(milliseconds: 2));
    expect(observation.rgbCopyTime, const Duration(milliseconds: 3));
    expect(observation.totalTime, greaterThan(const Duration(milliseconds: 5)));
    await service.suspend();
    await service.suspend();
    await service.dispose();
    await service.dispose();
    expect(bridge.disposeCount, 1);
  });
}

double _referenceNormalizedSample(
  Uint8List rgb, {
  required int sourceWidth,
  required int sourceHeight,
  required int targetX,
  required int targetY,
  required int channel,
}) {
  final x = (targetX + 0.5) * sourceWidth / depthInputWidth - 0.5;
  final y = (targetY + 0.5) * sourceHeight / depthInputHeight - 0.5;
  final baseX = x.floor();
  final baseY = y.floor();
  var sum = 0.0;
  var weightSum = 0.0;
  for (var offsetY = -1; offsetY <= 2; offsetY++) {
    final sampleY = (baseY + offsetY).clamp(0, sourceHeight - 1);
    final weightY = _referenceCubicWeight(y - (baseY + offsetY));
    for (var offsetX = -1; offsetX <= 2; offsetX++) {
      final sampleX = (baseX + offsetX).clamp(0, sourceWidth - 1);
      final weight = weightY * _referenceCubicWeight(x - (baseX + offsetX));
      sum += rgb[(sampleY * sourceWidth + sampleX) * 3 + channel] * weight;
      weightSum += weight;
    }
  }
  final byteValue = (sum / weightSum).clamp(0.0, 255.0);
  return (byteValue / 255 - depthImageNetMean[channel]) /
      depthImageNetStd[channel];
}

double _referenceCubicWeight(double distance) {
  final value = distance.abs();
  if (value <= 1) return 1.5 * value * value * value - 2.5 * value * value + 1;
  if (value < 2) {
    return -0.5 * value * value * value + 2.5 * value * value - 4 * value + 2;
  }
  return 0;
}

DepthSummaryValues _referenceSummary(
  Float32List values, {
  required int width,
  required int height,
}) {
  final global = values.map((value) => value.toDouble()).toList()..sort();
  final left = <double>[];
  final front = <double>[];
  final right = <double>[];
  final leftEnd = width ~/ 3;
  final frontEnd = width * 2 ~/ 3;
  for (var index = 0; index < values.length; index++) {
    final x = index % width;
    (x < leftEnd
            ? left
            : x < frontEnd
            ? front
            : right)
        .add(values[index]);
  }
  left.sort();
  front.sort();
  right.sort();
  final low = _referencePercentile(global, 0.05);
  final high = _referencePercentile(global, 0.95);
  final range = high - low;
  double normalized(List<double> region) =>
      ((_referencePercentile(region, 0.5) - low) / range).clamp(0, 1);
  return DepthSummaryValues(
    minimum: global.first,
    maximum: global.last,
    mean: values.fold<double>(0, (sum, value) => sum + value) / values.length,
    robustLow: low,
    robustHigh: high,
    left: normalized(left),
    front: normalized(front),
    right: normalized(right),
  );
}

double _referencePercentile(List<double> sorted, double fraction) {
  final position = fraction * (sorted.length - 1);
  final lower = position.floor();
  final upper = position.ceil();
  if (lower == upper) return sorted[lower];
  final weight = position - lower;
  return sorted[lower] * (1 - weight) + sorted[upper] * weight;
}

DepthSummaryValues _regionalSummary({
  required double left,
  required double front,
  required double right,
}) {
  return summarizeRelativeDepth(
    Float32List.fromList([
      left,
      left,
      front,
      front,
      right,
      right,
      left,
      left,
      front,
      front,
      right,
      right,
    ]),
    width: 6,
    height: 2,
  );
}

class _FakeDepthBridge implements DepthInferenceBridge {
  int initializeCount = 0;
  int runCount = 0;
  int disposeCount = 0;
  Float32List? lastInput;

  @override
  Future<void> initializeModel() async {
    initializeCount++;
  }

  @override
  Future<DepthInferenceResult> runInference(Float32List input) async {
    runCount++;
    lastInput = input;
    return DepthInferenceResult(
      output: Float32List.fromList(
        List<double>.filled(depthOutputElementCount, 3),
      ),
      inferenceMicros: 1234,
    );
  }

  @override
  Future<void> dispose() async {
    disposeCount++;
  }
}
