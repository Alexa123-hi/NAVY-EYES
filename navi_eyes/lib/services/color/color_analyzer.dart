import 'dart:math' as math;
import 'dart:typed_data';

import '../../models/color_observation.dart';

/// Región normalizada sobre una imagen RGB ya orientada.
class NormalizedColorRegion {
  const NormalizedColorRegion({
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
  });

  const NormalizedColorRegion.full() : left = 0, top = 0, right = 1, bottom = 1;

  final double left;
  final double top;
  final double right;
  final double bottom;
}

class ColorAnalyzerConfig {
  const ColorAnalyzerConfig({
    this.innerMarginFraction = 0.18,
    this.minimumValidPixels = 25,
    this.minimumDominantRatio = 0.55,
    this.minimumDominanceMargin = 0.15,
    this.clearMajorityDominantRatio = 0.50,
    this.clearMajorityMargin = 0.25,
    this.clearMajorityConfidence = 0.45,
    this.achromaticSaturationThreshold = 0.16,
    this.blackValueThreshold = 0.16,
    this.whiteValueThreshold = 0.88,
  }) : assert(innerMarginFraction >= 0 && innerMarginFraction < 0.5),
       assert(minimumValidPixels > 0),
       assert(minimumDominantRatio >= 0 && minimumDominantRatio <= 1),
       assert(minimumDominanceMargin >= 0 && minimumDominanceMargin <= 1),
       assert(
         clearMajorityDominantRatio >= 0 && clearMajorityDominantRatio <= 1,
       ),
       assert(clearMajorityMargin >= 0 && clearMajorityMargin <= 1),
       assert(clearMajorityConfidence >= 0 && clearMajorityConfidence <= 1),
       assert(
         achromaticSaturationThreshold >= 0 &&
             achromaticSaturationThreshold <= 1,
       ),
       assert(blackValueThreshold >= 0 && blackValueThreshold <= 1),
       assert(whiteValueThreshold >= 0 && whiteValueThreshold <= 1),
       assert(blackValueThreshold < whiteValueThreshold);

  /// Fracción descartada independientemente en cada uno de los cuatro bordes.
  final double innerMarginFraction;
  final int minimumValidPixels;
  final double minimumDominantRatio;
  final double minimumDominanceMargin;
  final double clearMajorityDominantRatio;
  final double clearMajorityMargin;
  final double clearMajorityConfidence;
  final double achromaticSaturationThreshold;
  final double blackValueThreshold;
  final double whiteValueThreshold;
}

/// Clasificador determinista del color visual dominante de una región RGB.
///
/// El buffer debe estar orientado de la misma manera que [region] y contener
/// bytes RGB intercalados, sin canal alfa: R, G, B, R, G, B, ...
class ColorAnalyzer {
  const ColorAnalyzer({this.config = const ColorAnalyzerConfig()});

  final ColorAnalyzerConfig config;

  ColorObservation analyze({
    required Uint8List rgbBytes,
    required int imageWidth,
    required int imageHeight,
    required NormalizedColorRegion region,
  }) {
    if (imageWidth <= 0 || imageHeight <= 0) {
      throw ArgumentError('Las dimensiones RGB deben ser positivas.');
    }
    final expectedBytes = imageWidth * imageHeight * 3;
    if (rgbBytes.length != expectedBytes) {
      throw ArgumentError.value(
        rgbBytes.length,
        'rgbBytes.length',
        'Se esperaban exactamente $expectedBytes bytes RGB.',
      );
    }

    final left = _pixelFloor(region.left, imageWidth);
    final top = _pixelFloor(region.top, imageHeight);
    final right = _pixelCeil(region.right, imageWidth);
    final bottom = _pixelCeil(region.bottom, imageHeight);
    if (right <= left || bottom <= top) {
      return _unknown(reason: ColorUnknownReason.invalidRegion);
    }

    final boxWidth = right - left;
    final boxHeight = bottom - top;
    final marginX = (boxWidth * config.innerMarginFraction).floor();
    final marginY = (boxHeight * config.innerMarginFraction).floor();
    final innerLeft = left + marginX;
    final innerTop = top + marginY;
    final innerRight = right - marginX;
    final innerBottom = bottom - marginY;
    if (innerRight <= innerLeft || innerBottom <= innerTop) {
      return _unknown(reason: ColorUnknownReason.invalidRegion);
    }

    final accumulators = <DetectedColor, _ColorAccumulator>{
      for (final color in DetectedColor.values)
        if (color != DetectedColor.unknown) color: _ColorAccumulator(),
    };
    var validPixelCount = 0;
    var sampledPixelCount = 0;
    for (var y = innerTop; y < innerBottom; y++) {
      for (var x = innerLeft; x < innerRight; x++) {
        sampledPixelCount++;
        final offset = (y * imageWidth + x) * 3;
        final hsv = _rgbToHsv(
          rgbBytes[offset],
          rgbBytes[offset + 1],
          rgbBytes[offset + 2],
        );
        final color = _classify(hsv);
        if (color == DetectedColor.unknown) continue;
        accumulators[color]!.add(hsv);
        validPixelCount++;
      }
    }

    final boundingBoxPixels = boxWidth * boxHeight;
    final analyzedPixelRatio = boundingBoxPixels == 0
        ? 0.0
        : validPixelCount / boundingBoxPixels;
    final ranked =
        accumulators.entries.where((entry) => entry.value.count > 0).toList()
          ..sort((a, b) => b.value.count.compareTo(a.value.count));
    if (ranked.isEmpty) {
      return _unknown(
        reason: ColorUnknownReason.insufficientPixels,
        analyzedPixelRatio: analyzedPixelRatio,
        validPixelCount: validPixelCount,
        sampledPixelCount: sampledPixelCount,
      );
    }
    final winner = ranked.first;
    final runnerUpCount = ranked.length > 1 ? ranked[1].value.count : 0;
    final dominantRatio = winner.value.count / validPixelCount;
    final runnerUpRatio = runnerUpCount / validPixelCount;
    final dominanceMargin = dominantRatio - runnerUpRatio;
    final evidence = math.min(1.0, validPixelCount / config.minimumValidPixels);
    final confidence =
        ((0.75 * dominantRatio + 0.25 * dominanceMargin) * evidence).clamp(
          0.0,
          1.0,
        );
    final topCategories = ranked
        .take(3)
        .map(
          (entry) => ColorCategoryShare(
            color: entry.key,
            ratio: entry.value.count / validPixelCount,
          ),
        )
        .toList(growable: false);
    final representative = winner.value.representative;
    if (validPixelCount < config.minimumValidPixels) {
      return ColorObservation(
        color: DetectedColor.unknown,
        winner: winner.key,
        secondColor: ranked.length > 1 ? ranked[1].key : null,
        confidence: 0,
        dominantRatio: dominantRatio,
        secondRatio: runnerUpRatio,
        dominanceMargin: dominanceMargin,
        analyzedPixelRatio: analyzedPixelRatio,
        validPixelCount: validPixelCount,
        sampledPixelCount: sampledPixelCount,
        topCategories: topCategories,
        unknownReason: ColorUnknownReason.insufficientPixels,
        representativeHue: representative.hue,
        representativeSaturation: representative.saturation,
        representativeValue: representative.value,
      );
    }
    final passesOriginalRule =
        dominantRatio >= config.minimumDominantRatio &&
        dominanceMargin >= config.minimumDominanceMargin;
    final passesClearMajorityRule =
        dominantRatio >= config.clearMajorityDominantRatio &&
        dominanceMargin >= config.clearMajorityMargin &&
        confidence >= config.clearMajorityConfidence;
    final isUnambiguous = passesOriginalRule || passesClearMajorityRule;
    final unknownReason = isUnambiguous
        ? null
        : _unknownReason(
            dominantRatio: dominantRatio,
            dominanceMargin: dominanceMargin,
          );

    return ColorObservation(
      color: isUnambiguous ? winner.key : DetectedColor.unknown,
      winner: winner.key,
      secondColor: ranked.length > 1 ? ranked[1].key : null,
      confidence: confidence,
      dominantRatio: dominantRatio,
      secondRatio: runnerUpRatio,
      dominanceMargin: dominanceMargin,
      analyzedPixelRatio: analyzedPixelRatio,
      validPixelCount: validPixelCount,
      sampledPixelCount: sampledPixelCount,
      topCategories: topCategories,
      unknownReason: unknownReason,
      representativeHue: representative.hue,
      representativeSaturation: representative.saturation,
      representativeValue: representative.value,
    );
  }

  int _pixelFloor(double normalized, int extent) {
    if (!normalized.isFinite) return 0;
    return (normalized.clamp(0.0, 1.0) * extent).floor().clamp(0, extent);
  }

  int _pixelCeil(double normalized, int extent) {
    if (!normalized.isFinite) return 0;
    return (normalized.clamp(0.0, 1.0) * extent).ceil().clamp(0, extent);
  }

  DetectedColor _classify(_Hsv hsv) {
    if (hsv.value <= config.blackValueThreshold) {
      return DetectedColor.black;
    }
    if (hsv.saturation <= config.achromaticSaturationThreshold) {
      return hsv.value >= config.whiteValueThreshold
          ? DetectedColor.white
          : DetectedColor.gray;
    }
    if (hsv.hue >= 15 &&
        hsv.hue < 45 &&
        hsv.value < 0.60 &&
        hsv.saturation >= 0.25) {
      return DetectedColor.brown;
    }
    if (hsv.hue < 15 || hsv.hue >= 345) return DetectedColor.red;
    if (hsv.hue < 45) return DetectedColor.orange;
    if (hsv.hue < 70) return DetectedColor.yellow;
    if (hsv.hue < 170) return DetectedColor.green;
    if (hsv.hue < 260) return DetectedColor.blue;
    if (hsv.hue < 300) return DetectedColor.purple;
    return DetectedColor.pink;
  }

  ColorObservation _unknown({
    required ColorUnknownReason reason,
    double analyzedPixelRatio = 0,
    int validPixelCount = 0,
    int sampledPixelCount = 0,
  }) => ColorObservation(
    color: DetectedColor.unknown,
    winner: null,
    secondColor: null,
    confidence: 0,
    dominantRatio: 0,
    secondRatio: 0,
    dominanceMargin: 0,
    analyzedPixelRatio: analyzedPixelRatio,
    validPixelCount: validPixelCount,
    sampledPixelCount: sampledPixelCount,
    topCategories: const [],
    unknownReason: reason,
  );

  ColorUnknownReason _unknownReason({
    required double dominantRatio,
    required double dominanceMargin,
  }) {
    if (dominanceMargin < config.minimumDominanceMargin) {
      return ColorUnknownReason.lowMargin;
    }
    if (dominantRatio < config.clearMajorityDominantRatio) {
      return ColorUnknownReason.lowDominance;
    }
    return ColorUnknownReason.combinedEvidenceBelowThreshold;
  }
}

_Hsv _rgbToHsv(int red, int green, int blue) {
  final r = red / 255;
  final g = green / 255;
  final b = blue / 255;
  final maximum = math.max(r, math.max(g, b));
  final minimum = math.min(r, math.min(g, b));
  final delta = maximum - minimum;
  var hue = 0.0;
  if (delta != 0) {
    if (maximum == r) {
      hue = 60 * (((g - b) / delta) % 6);
    } else if (maximum == g) {
      hue = 60 * ((b - r) / delta + 2);
    } else {
      hue = 60 * ((r - g) / delta + 4);
    }
  }
  if (hue < 0) hue += 360;
  final saturation = maximum == 0 ? 0.0 : delta / maximum;
  return _Hsv(hue: hue, saturation: saturation, value: maximum);
}

class _ColorAccumulator {
  var count = 0;
  var _sumHueSin = 0.0;
  var _sumHueCos = 0.0;
  var _sumSaturation = 0.0;
  var _sumValue = 0.0;

  void add(_Hsv hsv) {
    count++;
    final radians = hsv.hue * math.pi / 180;
    _sumHueSin += math.sin(radians);
    _sumHueCos += math.cos(radians);
    _sumSaturation += hsv.saturation;
    _sumValue += hsv.value;
  }

  _Hsv get representative {
    if (count == 0) return const _Hsv(hue: 0, saturation: 0, value: 0);
    var hue = math.atan2(_sumHueSin, _sumHueCos) * 180 / math.pi;
    if (hue < 0) hue += 360;
    return _Hsv(
      hue: hue,
      saturation: _sumSaturation / count,
      value: _sumValue / count,
    );
  }
}

class _Hsv {
  const _Hsv({
    required this.hue,
    required this.saturation,
    required this.value,
  });

  final double hue;
  final double saturation;
  final double value;
}
