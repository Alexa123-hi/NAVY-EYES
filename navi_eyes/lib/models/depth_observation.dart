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
}
