import 'dart:ui';
import 'dart:typed_data';

import 'color_observation.dart';
import 'traffic_light_observation.dart';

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
    this.colorObservation,
    this.trafficLight,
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
  final ColorObservation? colorObservation;

  /// Solo en semáforos: color según la red neuronal de semáforos.
  final TrafficLightObservation? trafficLight;

  DetectedObject copyWith({
    ColorObservation? colorObservation,
    TrafficLightObservation? trafficLight,
  }) => DetectedObject(
    label: label,
    confidence: confidence,
    boundingBox: boundingBox,
    centerX: centerX,
    centerY: centerY,
    horizontalPosition: horizontalPosition,
    relativeArea: relativeArea,
    timestamp: timestamp,
    colorObservation: colorObservation ?? this.colorObservation,
    trafficLight: trafficLight ?? this.trafficLight,
  );
}

class DetectionResult {
  const DetectionResult({
    required this.objects,
    required this.metrics,
    required this.inferencesPerSecond,
    required this.frameWidth,
    required this.frameHeight,
    this.debugRgbFrame,
    this.orientedRgbFrame,
  });

  final List<DetectedObject> objects;
  final PipelineMetrics metrics;
  Duration get inferenceTime => metrics.tflite;
  final double inferencesPerSecond;
  final int frameWidth;
  final int frameHeight;
  final Uint8List? debugRgbFrame;

  /// Buffer RGB orientado compartido con YOLO/ColorAnalyzer.
  /// Es prestado y puede reutilizarse en el siguiente frame.
  final Uint8List? orientedRgbFrame;
}

class PipelineMetrics {
  const PipelineMetrics({
    required this.framePreparation,
    required this.yuvToRgb,
    required this.rotation,
    required this.resize,
    required this.tensorPreparation,
    required this.flutterToNative,
    required this.nativeToFlutter,
    required this.tflite,
    required this.postprocess,
    required this.boundingBoxTransform,
    required this.colorAnalysis,
    required this.total,
  });

  final Duration framePreparation;
  final Duration yuvToRgb;
  final Duration rotation;
  final Duration resize;
  final Duration tensorPreparation;
  final Duration flutterToNative;
  final Duration nativeToFlutter;

  /// Tiempo de ejecución nativa. Se conserva el nombre por compatibilidad.
  final Duration tflite;
  final Duration postprocess;
  final Duration boundingBoxTransform;
  final Duration colorAnalysis;
  final Duration total;

  Duration get uiPreprocessing =>
      framePreparation + yuvToRgb + rotation + resize;

  Duration get backgroundProcessing => tflite + postprocess;
}
