import 'package:flutter/foundation.dart';

import 'segmentation_contract.dart';

/// Resize bilineal directo del RGB orientado y escala a [0,1], en NHWC.
///
/// El wrapper TFLite contiene internamente la normalización ImageNet.
class SegmentationPreprocessor {
  Float32List prepare({
    required Uint8List orientedRgb,
    required int width,
    required int height,
  }) {
    _validateOrientedRgb(orientedRgb, width: width, height: height);
    final output = Float32List(segmentationInputElementCount);
    for (var targetY = 0; targetY < segmentationInputHeight; targetY++) {
      final sourceY = ((targetY + 0.5) * height / segmentationInputHeight - 0.5)
          .clamp(0.0, height - 1.0);
      final y0 = sourceY.floor();
      final y1 = (y0 + 1).clamp(0, height - 1);
      final wy = (sourceY - sourceY.floor()).clamp(0.0, 1.0);
      for (var targetX = 0; targetX < segmentationInputWidth; targetX++) {
        final sourceX = ((targetX + 0.5) * width / segmentationInputWidth - 0.5)
            .clamp(0.0, width - 1.0);
        final x0 = sourceX.floor();
        final x1 = (x0 + 1).clamp(0, width - 1);
        final wx = (sourceX - sourceX.floor()).clamp(0.0, 1.0);
        final topLeft = (y0 * width + x0) * 3;
        final topRight = (y0 * width + x1) * 3;
        final bottomLeft = (y1 * width + x0) * 3;
        final bottomRight = (y1 * width + x1) * 3;
        final target = (targetY * segmentationInputWidth + targetX) * 3;
        for (var channel = 0; channel < 3; channel++) {
          final top =
              orientedRgb[topLeft + channel] * (1 - wx) +
              orientedRgb[topRight + channel] * wx;
          final bottom =
              orientedRgb[bottomLeft + channel] * (1 - wx) +
              orientedRgb[bottomRight + channel] * wx;
          output[target + channel] = (top * (1 - wy) + bottom * wy) / 255;
        }
      }
    }
    return output;
  }
}

@visibleForTesting
double scaleSegmentationChannel(int byteValue) => byteValue / 255;

void _validateOrientedRgb(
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
