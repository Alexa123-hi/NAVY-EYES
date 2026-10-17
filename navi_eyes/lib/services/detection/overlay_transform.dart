import 'dart:math' as math;
import 'dart:ui';

class DetectionOverlayTransform {
  const DetectionOverlayTransform._({
    required this.frameSize,
    required this.viewportSize,
    required this.previewRect,
  });

  factory DetectionOverlayTransform.cover({
    required Size frameSize,
    required Size viewportSize,
  }) {
    if (frameSize.isEmpty || viewportSize.isEmpty) {
      return DetectionOverlayTransform._(
        frameSize: frameSize,
        viewportSize: viewportSize,
        previewRect: Rect.zero,
      );
    }
    final scale = math.max(
      viewportSize.width / frameSize.width,
      viewportSize.height / frameSize.height,
    );
    final renderedSize = Size(
      frameSize.width * scale,
      frameSize.height * scale,
    );
    final previewRect = Rect.fromLTWH(
      (viewportSize.width - renderedSize.width) / 2,
      (viewportSize.height - renderedSize.height) / 2,
      renderedSize.width,
      renderedSize.height,
    );
    return DetectionOverlayTransform._(
      frameSize: frameSize,
      viewportSize: viewportSize,
      previewRect: previewRect,
    );
  }

  final Size frameSize;
  final Size viewportSize;

  /// Rectángulo de la imagen después de BoxFit.cover. Puede extenderse fuera
  /// del viewport porque esas franjas son precisamente el recorte visible.
  final Rect previewRect;

  Rect screenBox(Rect normalizedBox) {
    if (previewRect.isEmpty) return Rect.zero;
    final normalized = Rect.fromLTRB(
      normalizedBox.left.clamp(0.0, 1.0),
      normalizedBox.top.clamp(0.0, 1.0),
      normalizedBox.right.clamp(0.0, 1.0),
      normalizedBox.bottom.clamp(0.0, 1.0),
    );
    final left = previewRect.left + normalized.left * previewRect.width;
    final top = previewRect.top + normalized.top * previewRect.height;
    final right = previewRect.left + normalized.right * previewRect.width;
    final bottom = previewRect.top + normalized.bottom * previewRect.height;
    final mapped = Rect.fromLTRB(
      math.min(left, right),
      math.min(top, bottom),
      math.max(left, right),
      math.max(top, bottom),
    );
    return mapped.intersect(Offset.zero & viewportSize);
  }

  Offset labelOrigin(Rect screenBox, Size labelSize) {
    final maximumX = math.max(0.0, viewportSize.width - labelSize.width);
    final maximumY = math.max(0.0, viewportSize.height - labelSize.height);
    final preferredY = screenBox.top >= labelSize.height
        ? screenBox.top - labelSize.height
        : screenBox.top;
    return Offset(
      screenBox.left.clamp(0.0, maximumX),
      preferredY.clamp(0.0, maximumY),
    );
  }
}
