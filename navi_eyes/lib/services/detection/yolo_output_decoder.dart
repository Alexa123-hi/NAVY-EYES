import 'dart:math' as math;
import 'dart:typed_data';

import '../../config/detection_class_filter.dart';

class YoloRawDetection {
  const YoloRawDetection({
    required this.classIndex,
    required this.confidence,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
    required this.rawCenterX,
    required this.rawCenterY,
    required this.rawWidth,
    required this.rawHeight,
  });

  final int classIndex;
  final double confidence;
  final double left;
  final double top;
  final double right;
  final double bottom;
  final double rawCenterX;
  final double rawCenterY;
  final double rawWidth;
  final double rawHeight;

  List<double> toTransferList() => [
    classIndex.toDouble(),
    confidence,
    top,
    left,
    bottom,
    right,
  ];
}

class YoloOutputDecoder {
  const YoloOutputDecoder._();

  static List<YoloRawDetection> decode(
    Float32List output, {
    required int classCount,
    required int candidateCount,
    required double confidenceThreshold,
    required double iouThreshold,
    required int maximumDetections,
    required List<String> labels,
    double inputWidth = 640,
    double inputHeight = 640,
    bool applyClassFilter = true,

    /// Umbral propio de algunas clases (índice COCO → umbral); las demás usan
    /// [confidenceThreshold].
    Map<int, double> classConfidenceThresholds = const {},
  }) {
    final channelCount = classCount + 4;
    if (output.length != channelCount * candidateCount) {
      throw StateError(
        'Salida YOLO inválida: ${output.length}; esperado '
        '${channelCount * candidateCount}.',
      );
    }
    if (labels.length != classCount) {
      throw StateError(
        'YOLO requiere $classCount etiquetas; hay ${labels.length}.',
      );
    }

    final candidates = <YoloRawDetection>[];
    for (var candidate = 0; candidate < candidateCount; candidate++) {
      var bestClass = 0;
      var bestScore = output[4 * candidateCount + candidate];
      for (var classIndex = 1; classIndex < classCount; classIndex++) {
        final score = output[(4 + classIndex) * candidateCount + candidate];
        if (score > bestScore) {
          bestScore = score;
          bestClass = classIndex;
        }
      }
      if (bestScore <
          (classConfidenceThresholds[bestClass] ?? confidenceThreshold)) {
        continue;
      }
      if (applyClassFilter && !DetectionClassFilter.allows(labels[bestClass])) {
        continue;
      }

      final rawCenterX = output[candidate];
      final rawCenterY = output[candidateCount + candidate];
      final rawWidth = math.max(0.0, output[2 * candidateCount + candidate]);
      final rawHeight = math.max(0.0, output[3 * candidateCount + candidate]);
      // La exportación LiteRT w8a32 entrega xywh normalizado a 0..1.
      final centerX = rawCenterX * inputWidth;
      final centerY = rawCenterY * inputHeight;
      final width = rawWidth * inputWidth;
      final height = rawHeight * inputHeight;
      candidates.add(
        YoloRawDetection(
          classIndex: bestClass,
          confidence: bestScore.clamp(0.0, 1.0),
          left: centerX - width / 2,
          top: centerY - height / 2,
          right: centerX + width / 2,
          bottom: centerY + height / 2,
          rawCenterX: rawCenterX,
          rawCenterY: rawCenterY,
          rawWidth: rawWidth,
          rawHeight: rawHeight,
        ),
      );
    }

    candidates.sort((a, b) => b.confidence.compareTo(a.confidence));
    final selected = <YoloRawDetection>[];
    for (final candidate in candidates) {
      final overlapsSameClass = selected.any(
        (accepted) =>
            accepted.classIndex == candidate.classIndex &&
            intersectionOverUnion(accepted, candidate) > iouThreshold,
      );
      if (!overlapsSameClass) selected.add(candidate);
      if (selected.length == maximumDetections) break;
    }
    return selected;
  }

  static double intersectionOverUnion(YoloRawDetection a, YoloRawDetection b) {
    final intersectionWidth = math.max(
      0.0,
      math.min(a.right, b.right) - math.max(a.left, b.left),
    );
    final intersectionHeight = math.max(
      0.0,
      math.min(a.bottom, b.bottom) - math.max(a.top, b.top),
    );
    final intersection = intersectionWidth * intersectionHeight;
    final areaA =
        math.max(0.0, a.right - a.left) * math.max(0.0, a.bottom - a.top);
    final areaB =
        math.max(0.0, b.right - b.left) * math.max(0.0, b.bottom - b.top);
    final union = areaA + areaB - intersection;
    return union <= 0 ? 0 : intersection / union;
  }
}
