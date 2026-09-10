import 'dart:ui';
import 'dart:typed_data';

enum HorizontalPosition { left, center, right }

extension HorizontalPositionLabel on HorizontalPosition {
  String get label => name.toUpperCase();
}

class DetectedObject {
  const DetectedObject({
    required this.label,
    required this.confidence,
    required this.boundingBox,
    required this.centerX,
    required this.centerY,
    required this.horizontalPosition,
    required this.relativeArea,
    required this.timestamp,
  });

  final String label;
  final double confidence;

  /// Rect normalizado (0..1) sobre el frame orientado original, no el tensor.
  final Rect boundingBox;
  final double centerX;
  final double centerY;
  final HorizontalPosition horizontalPosition;
  final double relativeArea;
  final DateTime timestamp;
}

class DetectionResult {
  const DetectionResult({
    required this.objects,
    required this.metrics,
    required this.inferencesPerSecond,
    required this.frameWidth,
    required this.frameHeight,
    this.debugRgbFrame,
  });

  final List<DetectedObject> objects;
  final PipelineMetrics metrics;
  Duration get inferenceTime => metrics.tflite;
  final double inferencesPerSecond;
  final int frameWidth;
  final int frameHeight;
  final Uint8List? debugRgbFrame;
}

class PipelineMetrics {
  const PipelineMetrics({
    required this.framePreparation,
    required this.yuvToRgb,
    required this.rotation,
    required this.resize,
    required this.tensorPreparation,
    required this.tflite,
    required this.postprocess,
    required this.boundingBoxTransform,
    required this.total,
  });

  final Duration framePreparation;
  final Duration yuvToRgb;
  final Duration rotation;
  final Duration resize;
  final Duration tensorPreparation;
  final Duration tflite;
  final Duration postprocess;
  final Duration boundingBoxTransform;
  final Duration total;

  Duration get uiPreprocessing =>
      framePreparation + yuvToRgb + rotation + resize;

  Duration get backgroundProcessing => tflite + postprocess;
}
