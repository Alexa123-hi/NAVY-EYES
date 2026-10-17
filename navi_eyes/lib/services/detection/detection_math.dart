import 'dart:math' as math;
import 'dart:ui';

import '../../models/detected_object.dart';

class DetectionMath {
  const DetectionMath._();

  static double normalize(double value, double maximum) {
    if (maximum <= 0) return 0;
    return (value / maximum).clamp(0.0, 1.0);
  }

  static Rect normalizedBox({
    required double left,
    required double top,
    required double right,
    required double bottom,
  }) {
    final safeLeft = left.clamp(0.0, 1.0);
    final safeTop = top.clamp(0.0, 1.0);
    final safeRight = right.clamp(0.0, 1.0);
    final safeBottom = bottom.clamp(0.0, 1.0);
    return Rect.fromLTRB(
      safeLeft < safeRight ? safeLeft : safeRight,
      safeTop < safeBottom ? safeTop : safeBottom,
      safeLeft < safeRight ? safeRight : safeLeft,
      safeTop < safeBottom ? safeBottom : safeTop,
    );
  }

  static HorizontalPosition horizontalPosition(
    double normalizedCenterX, {
    required double leftBoundary,
    required double rightBoundary,
  }) {
    assert(leftBoundary >= 0 && leftBoundary < rightBoundary);
    assert(rightBoundary <= 1);
    if (normalizedCenterX < leftBoundary) return HorizontalPosition.left;
    if (normalizedCenterX < rightBoundary) return HorizontalPosition.center;
    return HorizontalPosition.right;
  }

  static double relativeArea(Rect normalizedBox) =>
      (normalizedBox.width * normalizedBox.height).clamp(0.0, 1.0);

  static double inferenceRate(int completed, Duration elapsed) {
    if (completed <= 0 || elapsed.inMicroseconds <= 0) return 0;
    return completed * Duration.microsecondsPerSecond / elapsed.inMicroseconds;
  }
}

class CenterCropTransform {
  const CenterCropTransform({
    required this.frameWidth,
    required this.frameHeight,
    required this.cropLeft,
    required this.cropTop,
    required this.cropSize,
  });

  factory CenterCropTransform.fromFrame(int width, int height) {
    final size = width < height ? width : height;
    return CenterCropTransform(
      frameWidth: width,
      frameHeight: height,
      cropLeft: (width - size) ~/ 2,
      cropTop: (height - size) ~/ 2,
      cropSize: size,
    );
  }

  final int frameWidth;
  final int frameHeight;
  final int cropLeft;
  final int cropTop;
  final int cropSize;

  Rect tensorBoxToFrame(Rect box) => DetectionMath.normalizedBox(
    top: (cropTop + box.top * cropSize) / frameHeight,
    left: (cropLeft + box.left * cropSize) / frameWidth,
    bottom: (cropTop + box.bottom * cropSize) / frameHeight,
    right: (cropLeft + box.right * cropSize) / frameWidth,
  );
}

class LetterboxTransform {
  const LetterboxTransform({
    required this.frameWidth,
    required this.frameHeight,
    required this.inputWidth,
    required this.inputHeight,
    required this.scale,
    required this.padLeft,
    required this.padTop,
    required this.resizedWidth,
    required this.resizedHeight,
  });

  factory LetterboxTransform.fromFrame({
    required int frameWidth,
    required int frameHeight,
    required int inputWidth,
    required int inputHeight,
  }) {
    final scale = math.min(inputWidth / frameWidth, inputHeight / frameHeight);
    final resizedWidth = (frameWidth * scale).round();
    final resizedHeight = (frameHeight * scale).round();
    return LetterboxTransform(
      frameWidth: frameWidth,
      frameHeight: frameHeight,
      inputWidth: inputWidth,
      inputHeight: inputHeight,
      scale: scale,
      padLeft: (inputWidth - resizedWidth) ~/ 2,
      padTop: (inputHeight - resizedHeight) ~/ 2,
      resizedWidth: resizedWidth,
      resizedHeight: resizedHeight,
    );
  }

  final int frameWidth;
  final int frameHeight;
  final int inputWidth;
  final int inputHeight;
  final double scale;
  final int padLeft;
  final int padTop;
  final int resizedWidth;
  final int resizedHeight;

  Rect tensorPixelBoxToFramePixels(Rect box) => Rect.fromLTRB(
    ((box.left - padLeft) / scale).clamp(0.0, frameWidth.toDouble()),
    ((box.top - padTop) / scale).clamp(0.0, frameHeight.toDouble()),
    ((box.right - padLeft) / scale).clamp(0.0, frameWidth.toDouble()),
    ((box.bottom - padTop) / scale).clamp(0.0, frameHeight.toDouble()),
  );

  Rect framePixelBoxToNormalized(Rect box) => DetectionMath.normalizedBox(
    left: box.left / frameWidth,
    top: box.top / frameHeight,
    right: box.right / frameWidth,
    bottom: box.bottom / frameHeight,
  );

  Rect tensorPixelBoxToFrame(Rect box) =>
      framePixelBoxToNormalized(tensorPixelBoxToFramePixels(box));
}
