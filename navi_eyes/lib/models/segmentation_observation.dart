import 'dart:typed_data';

/// Mapa argmax de SegFormer reducido a las clases KEEP.
///
/// Cada byte es el índice de la clase en `segmentationKeepClasses` (en su
/// orden) o [unlabeled] si el argmax fue otra clase ADE20K. Cubre el RGB
/// orientado completo (resize directo, sin recorte): la celda (x, y) es el
/// rectángulo normalizado [x/width, (x+1)/width) × [y/height, (y+1)/height),
/// igual que las cajas YOLO. Origen arriba-izquierda, filas consecutivas.
class SegmentationLabelGrid {
  SegmentationLabelGrid({
    required this.width,
    required this.height,
    required this.labels,
    required this.sourceWidth,
    required this.sourceHeight,
  }) {
    if (width <= 0 ||
        height <= 0 ||
        labels.length != width * height ||
        sourceWidth <= 0 ||
        sourceHeight <= 0) {
      throw ArgumentError(
        'SegmentationLabelGrid inválido: ${labels.length} etiquetas para '
        '${width}x$height (fuente ${sourceWidth}x$sourceHeight).',
      );
    }
  }

  static const unlabeled = 0xFF;

  final int width;
  final int height;
  final Uint8List labels;

  /// Dimensiones del RGB orientado segmentado.
  final int sourceWidth;
  final int sourceHeight;

  int at(int x, int y) => labels[y * width + x];
}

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
    this.labelGrid,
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

  /// Mapa espacial para regiones arbitrarias (corredor de marcha). Null si el
  /// runtime no lo entregó.
  final SegmentationLabelGrid? labelGrid;

  Iterable<SegmentationClassObservation> get presentClasses =>
      classes.where((value) => value.present);
}
