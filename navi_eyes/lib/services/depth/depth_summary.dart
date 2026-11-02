import 'package:flutter/foundation.dart';

import '../../models/depth_observation.dart';
import 'depth_grid.dart';

class DepthSummaryValues {
  const DepthSummaryValues({
    required this.minimum,
    required this.maximum,
    required this.mean,
    required this.robustLow,
    required this.robustHigh,
    required this.left,
    required this.front,
    required this.right,
  });

  final double minimum;
  final double maximum;
  final double mean;
  final double robustLow;
  final double robustHigh;
  final double left;
  final double front;
  final double right;
}

/// Resume inverse-depth en tercios verticales del frame.
///
/// Usa la mediana por región y percentiles globales 5/95 para evitar que un
/// único píxel extremo domine la escala relativa. No modifica [values]: en el
/// teléfono la salida del canal nativo llega de solo lectura.
DepthSummaryValues summarizeRelativeDepth(
  Float32List values, {
  required int width,
  required int height,
}) {
  if (width <= 0 || height <= 0 || values.length != width * height) {
    throw StateError('Mapa Depth inválido para ${width}x$height.');
  }
  final leftEnd = width ~/ 3;
  final frontEnd = width * 2 ~/ 3;
  final leftValues = Float32List(leftEnd * height);
  final frontValues = Float32List((frontEnd - leftEnd) * height);
  final rightValues = Float32List((width - frontEnd) * height);
  final allValues = Float32List(values.length);
  var leftIndex = 0;
  var frontIndex = 0;
  var rightIndex = 0;
  var minimum = double.infinity;
  var maximum = double.negativeInfinity;
  var sum = 0.0;
  for (var index = 0; index < values.length; index++) {
    final value = values[index].toDouble();
    if (!value.isFinite) {
      throw StateError('Mapa Depth contiene valores no finitos.');
    }
    if (value < minimum) minimum = value;
    if (value > maximum) maximum = value;
    sum += value;
    allValues[index] = value;
    final x = index % width;
    if (x < leftEnd) {
      leftValues[leftIndex++] = value;
    } else if (x < frontEnd) {
      frontValues[frontIndex++] = value;
    } else {
      rightValues[rightIndex++] = value;
    }
  }

  // Quickselect reordena copias propias y evita cuatro ordenamientos
  // O(n log n) y List<double> boxed.
  final robustLow = _percentileInPlace(allValues, 0.05);
  final robustHigh = _percentileInPlace(allValues, 0.95);
  final range = robustHigh - robustLow;
  double normalize(double value) {
    if (range.abs() <= 1e-12) return 0.5;
    return ((value - robustLow) / range).clamp(0.0, 1.0);
  }

  return DepthSummaryValues(
    minimum: minimum,
    maximum: maximum,
    mean: sum / values.length,
    robustLow: robustLow,
    robustHigh: robustHigh,
    left: normalize(_percentileInPlace(leftValues, 0.5)),
    front: normalize(_percentileInPlace(frontValues, 0.5)),
    right: normalize(_percentileInPlace(rightValues, 0.5)),
  );
}

double _percentileInPlace(Float32List values, double fraction) {
  if (values.isEmpty) throw StateError('No hay valores Depth para resumir.');
  final position = fraction.clamp(0.0, 1.0) * (values.length - 1);
  final lower = position.floor();
  final upper = position.ceil();
  final lowerValue = _select(values, lower);
  if (lower == upper) return lowerValue;
  final upperValue = _select(values, upper);
  final weight = position - lower;
  return lowerValue * (1 - weight) + upperValue * weight;
}

double _select(Float32List values, int target) {
  var left = 0;
  var right = values.length - 1;
  while (true) {
    if (left == right) return values[left];
    final pivot = values[(left + right) >> 1];
    var low = left;
    var high = right;
    while (low <= high) {
      while (values[low] < pivot) {
        low++;
      }
      while (values[high] > pivot) {
        high--;
      }
      if (low <= high) {
        final temporary = values[low];
        values[low] = values[high];
        values[high] = temporary;
        low++;
        high--;
      }
    }
    if (target <= high) {
      right = high;
    } else if (target >= low) {
      left = low;
    } else {
      return values[target];
    }
  }
}

@visibleForTesting
DepthObservation observationFromDepthMap({
  required Float32List values,
  required int width,
  required int height,
  required int generation,
  DateTime? timestamp,
  Duration preprocessTime = Duration.zero,
  Duration inferenceTime = Duration.zero,
  Duration totalTime = Duration.zero,
  int? sourceWidth,
  int? sourceHeight,
}) {
  final watch = Stopwatch()..start();
  // Con dimensiones de fuente se adjunta el mapa reducido, como en producción.
  final reduced = sourceWidth == null || sourceHeight == null
      ? null
      : downsampleDepthMap(values, width: width, height: height);
  final summary = summarizeRelativeDepth(values, width: width, height: height);
  watch.stop();
  return DepthObservation(
    timestamp: timestamp ?? DateTime.now(),
    generation: generation,
    width: width,
    height: height,
    minValue: summary.minimum,
    maxValue: summary.maximum,
    meanValue: summary.mean,
    robustLow: summary.robustLow,
    robustHigh: summary.robustHigh,
    leftProximity: summary.left,
    frontProximity: summary.front,
    rightProximity: summary.right,
    preprocessTime: preprocessTime,
    inferenceTime: inferenceTime,
    summaryTime: watch.elapsed,
    totalTime: totalTime,
    grid: reduced == null
        ? null
        : DepthGrid(
            width: reduced.width,
            height: reduced.height,
            values: reduced.values,
            sourceWidth: sourceWidth!,
            sourceHeight: sourceHeight!,
          ),
  );
}
