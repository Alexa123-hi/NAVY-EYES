import 'dart:typed_data';

/// Mapa reducido de inverse-depth relativa de Depth Anything V2.
///
/// Cubre el RGB orientado completo que entró al modelo (resize directo, sin
/// recorte ni letterbox): la celda (x, y) corresponde al rectángulo normalizado
/// [x/width, (x+1)/width) × [y/height, (y+1)/height) del mismo frame sobre el
/// que YOLO normaliza sus cajas. Origen arriba-izquierda, filas consecutivas.
/// Un valor mayor es relativamente más cercano; no son metros. Las celdas
/// cuyo bloque contenía valores no finitos quedan en NaN (inválidas).
class DepthGrid {
  DepthGrid({
    required this.width,
    required this.height,
    required this.values,
    required this.sourceWidth,
    required this.sourceHeight,
  }) {
    if (width <= 0 ||
        height <= 0 ||
        values.length != width * height ||
        sourceWidth <= 0 ||
        sourceHeight <= 0) {
      throw ArgumentError(
        'DepthGrid inválido: ${values.length} valores para ${width}x$height '
        '(fuente ${sourceWidth}x$sourceHeight).',
      );
    }
  }

  final int width;
  final int height;
  final Float32List values;

  /// Dimensiones del RGB orientado analizado; deben coincidir con el frame de
  /// las detecciones para que las cajas normalizadas sean comparables.
  final int sourceWidth;
  final int sourceHeight;

  double at(int x, int y) => values[y * width + x];
}

class DepthObservation {
  const DepthObservation({
    required this.timestamp,
    required this.generation,
    required this.width,
    required this.height,
    required this.minValue,
    required this.maxValue,
    required this.meanValue,
    required this.robustLow,
    required this.robustHigh,
    required this.leftProximity,
    required this.frontProximity,
    required this.rightProximity,
    required this.preprocessTime,
    required this.inferenceTime,
    required this.summaryTime,
    required this.totalTime,
    this.schedulerWaitTime = Duration.zero,
    this.rgbCopyTime = Duration.zero,
    this.isolateDispatchTime = Duration.zero,
    this.dartToKotlinTime = Duration.zero,
    this.nativeQueueWaitTime = Duration.zero,
    this.inputTensorWriteTime = Duration.zero,
    this.kotlinToDartTime = Duration.zero,
    this.outputTensorReadTime = Duration.zero,
    this.summaryDispatchTime = Duration.zero,
    this.bridgeRoundTripTime = Duration.zero,
    this.dartInputValidationTime = Duration.zero,
    this.nativeOutputValidationTime = Duration.zero,
    this.dartOutputValidationTime = Duration.zero,
    this.grid,
  });

  final DateTime timestamp;
  final int generation;
  final int width;
  final int height;
  final double minValue;
  final double maxValue;
  final double meanValue;

  /// Percentiles robustos usados como extremos relativos del frame.
  final double robustLow;
  final double robustHigh;

  /// Proximidad relativa 0..1. Un valor mayor es relativamente más cercano.
  final double leftProximity;
  final double frontProximity;
  final double rightProximity;

  final Duration preprocessTime;
  final Duration inferenceTime;
  final Duration summaryTime;
  final Duration totalTime;
  final Duration schedulerWaitTime;
  final Duration rgbCopyTime;

  /// Sobrecoste del dispatch/retorno del isolate, sin el cálculo bicúbico.
  final Duration isolateDispatchTime;
  final Duration dartToKotlinTime;
  final Duration nativeQueueWaitTime;
  final Duration inputTensorWriteTime;
  final Duration kotlinToDartTime;
  final Duration outputTensorReadTime;

  /// Sobrecoste del dispatch/retorno del isolate, sin calcular el resumen.
  final Duration summaryDispatchTime;
  final Duration bridgeRoundTripTime;
  final Duration dartInputValidationTime;
  final Duration nativeOutputValidationTime;
  final Duration dartOutputValidationTime;

  /// Mapa reducido para consultas espaciales (proximidad por objeto). Null si
  /// la observación no lo trae (p. ej. dobles de prueba antiguos).
  final DepthGrid? grid;
}
