class SegmentationClassObservation {
  const SegmentationClassObservation({
    required this.classId,
    required this.name,
    required this.coverage,
    required this.left,
    required this.front,
    required this.right,
  });

  final int classId;
  final String name;
  final double coverage;

  /// Distribución espacial de los píxeles de esta clase. Suma 1 si está presente.
  final double left;
  final double front;
  final double right;

  bool get present => coverage > 0;
}

class SegmentationObservation {
  const SegmentationObservation({
    required this.timestamp,
    required this.generation,
    required this.width,
    required this.height,
    required this.available,
    required this.classes,
    required this.preprocessTime,
    required this.inferenceTime,
    required this.argmaxSummaryTime,
    required this.totalTime,
    this.rgbCopyTime = Duration.zero,
    this.isolateDispatchTime = Duration.zero,
    this.dartToKotlinTime = Duration.zero,
    this.nativeQueueWaitTime = Duration.zero,
    this.inputTensorWriteTime = Duration.zero,
    this.outputTensorReadTime = Duration.zero,
    this.kotlinToDartTime = Duration.zero,
    this.bridgeRoundTripTime = Duration.zero,
  });

  final DateTime timestamp;
  final int generation;
  final int width;
  final int height;
  final bool available;
  final List<SegmentationClassObservation> classes;
  final Duration rgbCopyTime;
  final Duration isolateDispatchTime;
  final Duration preprocessTime;
  final Duration dartToKotlinTime;
  final Duration nativeQueueWaitTime;
  final Duration inputTensorWriteTime;
  final Duration inferenceTime;
  final Duration outputTensorReadTime;
  final Duration kotlinToDartTime;
  final Duration argmaxSummaryTime;
  final Duration bridgeRoundTripTime;
  final Duration totalTime;

  Iterable<SegmentationClassObservation> get presentClasses =>
      classes.where((value) => value.present);
}
