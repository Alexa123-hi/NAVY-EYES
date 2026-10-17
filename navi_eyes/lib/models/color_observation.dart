enum DetectedColor {
  red,
  orange,
  yellow,
  green,
  blue,
  purple,
  pink,
  brown,
  black,
  white,
  gray,
  unknown,
}

extension DetectedColorLabel on DetectedColor {
  String get spanishLabel => switch (this) {
    DetectedColor.red => 'rojo',
    DetectedColor.orange => 'naranja',
    DetectedColor.yellow => 'amarillo',
    DetectedColor.green => 'verde',
    DetectedColor.blue => 'azul',
    DetectedColor.purple => 'morado',
    DetectedColor.pink => 'rosado',
    DetectedColor.brown => 'marrón',
    DetectedColor.black => 'negro',
    DetectedColor.white => 'blanco',
    DetectedColor.gray => 'gris',
    DetectedColor.unknown => 'desconocido',
  };
}

enum ColorUnknownReason {
  insufficientPixels,
  lowDominance,
  lowMargin,
  combinedEvidenceBelowThreshold,
  invalidRegion,
}

extension ColorUnknownReasonCode on ColorUnknownReason {
  String get code => switch (this) {
    ColorUnknownReason.insufficientPixels => 'INSUFFICIENT_PIXELS',
    ColorUnknownReason.lowDominance => 'LOW_DOMINANCE',
    ColorUnknownReason.lowMargin => 'LOW_MARGIN',
    ColorUnknownReason.combinedEvidenceBelowThreshold =>
      'COMBINED_EVIDENCE_BELOW_THRESHOLD',
    ColorUnknownReason.invalidRegion => 'INVALID_REGION',
  };
}

class ColorCategoryShare {
  const ColorCategoryShare({required this.color, required this.ratio});

  final DetectedColor color;
  final double ratio;
}

/// Resultado explicable del análisis cromático.
///
/// [confidence] mide consistencia heurística entre píxeles; no es una
/// probabilidad producida por una red neuronal.
class ColorObservation {
  const ColorObservation({
    required this.color,
    required this.winner,
    required this.secondColor,
    required this.confidence,
    required this.dominantRatio,
    required this.secondRatio,
    required this.dominanceMargin,
    required this.analyzedPixelRatio,
    required this.validPixelCount,
    required this.sampledPixelCount,
    required this.topCategories,
    this.unknownReason,
    this.representativeHue,
    this.representativeSaturation,
    this.representativeValue,
  });

  final DetectedColor color;
  final DetectedColor? winner;
  final DetectedColor? secondColor;
  final double confidence;
  final double dominantRatio;
  final double secondRatio;
  final double dominanceMargin;
  final double analyzedPixelRatio;
  final int validPixelCount;
  final int sampledPixelCount;
  final List<ColorCategoryShare> topCategories;
  final ColorUnknownReason? unknownReason;
  final double? representativeHue;
  final double? representativeSaturation;
  final double? representativeValue;

  String get spanishLabel => color.spanishLabel;
  int get ignoredPixelCount => sampledPixelCount - validPixelCount;
  double get ignoredPixelRatio =>
      sampledPixelCount == 0 ? 0 : ignoredPixelCount / sampledPixelCount;
}
