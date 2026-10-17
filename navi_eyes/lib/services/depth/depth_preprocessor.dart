import 'dart:math' as math;
import 'package:flutter/foundation.dart';

import 'depth_inference_bridge.dart';

const depthImageNetMean = <double>[0.485, 0.456, 0.406];
const depthImageNetStd = <double>[0.229, 0.224, 0.225];

class DepthPreprocessor {
  Float32List? _buffer;

  Float32List prepare({
    required Uint8List orientedRgb,
    required int width,
    required int height,
  }) {
    validateOrientedRgb(orientedRgb, width: width, height: height);
    final output = _buffer ??= Float32List(depthInputElementCount);
    final planeSize = depthInputWidth * depthInputHeight;
    final horizontal = _axisPlan(width, depthInputWidth);
    final vertical = _axisPlan(height, depthInputHeight);
    for (var y = 0; y < depthInputHeight; y++) {
      for (var x = 0; x < depthInputWidth; x++) {
        final target = y * depthInputWidth + x;
        final weightSum = horizontal.weightSums[x] * vertical.weightSums[y];
        for (var channel = 0; channel < 3; channel++) {
          var weightedValue = 0.0;
          for (var offsetY = 0; offsetY < 4; offsetY++) {
            final yPlanIndex = y * 4 + offsetY;
            final row = vertical.indices[yPlanIndex] * width;
            final weightY = vertical.weights[yPlanIndex];
            for (var offsetX = 0; offsetX < 4; offsetX++) {
              final xPlanIndex = x * 4 + offsetX;
              weightedValue +=
                  orientedRgb[(row + horizontal.indices[xPlanIndex]) * 3 +
                      channel] *
                  weightY *
                  horizontal.weights[xPlanIndex];
            }
          }
          final value = weightSum == 0
              ? 0.0
              : (weightedValue / weightSum).clamp(0.0, 255.0);
          output[channel * planeSize + target] =
              (value / 255 - depthImageNetMean[channel]) /
              depthImageNetStd[channel];
        }
      }
    }
    return output;
  }

  _BicubicAxisPlan _axisPlan(int sourceSize, int targetSize) {
    final indices = Int32List(targetSize * 4);
    final weights = Float64List(targetSize * 4);
    final weightSums = Float64List(targetSize);
    for (var target = 0; target < targetSize; target++) {
      final source = (target + 0.5) * sourceSize / targetSize - 0.5;
      final base = source.floor();
      var sum = 0.0;
      for (var offset = -1; offset <= 2; offset++) {
        final planIndex = target * 4 + offset + 1;
        indices[planIndex] = (base + offset).clamp(0, sourceSize - 1);
        final weight = _cubicWeight(source - (base + offset));
        weights[planIndex] = weight;
        sum += weight;
      }
      weightSums[target] = sum;
    }
    return _BicubicAxisPlan(indices, weights, weightSums);
  }

  double _cubicWeight(double distance) {
    final value = distance.abs();
    if (value <= 1) {
      return 1.5 * value * value * value - 2.5 * value * value + 1;
    }
    if (value < 2) {
      return -0.5 * value * value * value + 2.5 * value * value - 4 * value + 2;
    }
    return 0;
  }
}

class _BicubicAxisPlan {
  const _BicubicAxisPlan(this.indices, this.weights, this.weightSums);

  final Int32List indices;
  final Float64List weights;
  final Float64List weightSums;
}

@visibleForTesting
void validateOrientedRgb(
  Uint8List bytes, {
  required int width,
  required int height,
}) {
  if (width <= 0 || height <= 0 || bytes.length != width * height * 3) {
    throw StateError(
      'RGB orientado inválido: ${bytes.length} bytes para ${width}x$height.',
    );
  }
}

@visibleForTesting
double normalizedDepthChannel(int byteValue, int channel) {
  final safeChannel = math.max(0, math.min(2, channel));
  return (byteValue / 255 - depthImageNetMean[safeChannel]) /
      depthImageNetStd[safeChannel];
}
