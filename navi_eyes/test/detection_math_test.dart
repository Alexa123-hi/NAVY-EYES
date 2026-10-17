import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/models/detected_object.dart';
import 'package:navi_eyes/services/detection/detection_math.dart';

void main() {
  group('posición horizontal', () {
    test('clasifica LEFT', () {
      expect(
        DetectionMath.horizontalPosition(
          0.2,
          leftBoundary: 1 / 3,
          rightBoundary: 2 / 3,
        ),
        HorizontalPosition.left,
      );
    });

    test('clasifica CENTER e incluye el límite izquierdo', () {
      expect(
        DetectionMath.horizontalPosition(
          1 / 3,
          leftBoundary: 1 / 3,
          rightBoundary: 2 / 3,
        ),
        HorizontalPosition.center,
      );
    });

    test('clasifica RIGHT e incluye el límite derecho', () {
      expect(
        DetectionMath.horizontalPosition(
          2 / 3,
          leftBoundary: 1 / 3,
          rightBoundary: 2 / 3,
        ),
        HorizontalPosition.right,
      );
    });
  });

  test('normaliza y limita valores al rango 0..1', () {
    expect(DetectionMath.normalize(50, 200), 0.25);
    expect(DetectionMath.normalize(250, 200), 1);
    expect(DetectionMath.normalize(-10, 200), 0);
    expect(DetectionMath.normalize(10, 0), 0);
  });

  test('normaliza una caja y calcula el área relativa', () {
    final box = DetectionMath.normalizedBox(
      left: -0.1,
      top: 0.2,
      right: 0.5,
      bottom: 1.2,
    );
    expect(box.left, 0);
    expect(box.bottom, 1);
    expect(DetectionMath.relativeArea(box), closeTo(0.4, 0.0001));
  });

  group('tasa monotónica de inferencia', () {
    test('calcula inferencias completadas por segundo', () {
      expect(
        DetectionMath.inferenceRate(1, const Duration(milliseconds: 4174)),
        closeTo(0.2396, 0.0001),
      );
    });

    test('nunca produce una tasa negativa', () {
      expect(DetectionMath.inferenceRate(-1, const Duration(seconds: 1)), 0);
      expect(DetectionMath.inferenceRate(1, Duration.zero), 0);
      expect(
        DetectionMath.inferenceRate(1, const Duration(microseconds: -1)),
        0,
      );
    });
  });

  test('center crop 480x720 conserva proporción y se puede invertir', () {
    final transform = CenterCropTransform.fromFrame(480, 720);
    expect(transform.cropLeft, 0);
    expect(transform.cropTop, 120);
    expect(transform.cropSize, 480);

    final frameBox = transform.tensorBoxToFrame(
      const Rect.fromLTRB(0, 0, 1, 1),
    );
    expect(frameBox.left, 0);
    expect(frameBox.right, 1);
    expect(frameBox.top, closeTo(1 / 6, 0.0001));
    expect(frameBox.bottom, closeTo(5 / 6, 0.0001));
  });

  test('letterbox 480x720 revierte cajas al frame orientado', () {
    final transform = LetterboxTransform.fromFrame(
      frameWidth: 480,
      frameHeight: 720,
      inputWidth: 640,
      inputHeight: 640,
    );
    expect(transform.resizedWidth, 427);
    expect(transform.resizedHeight, 640);
    expect(transform.padLeft, 106);
    expect(transform.padTop, 0);

    final frameBox = transform.tensorPixelBoxToFrame(
      Rect.fromLTRB(
        transform.padLeft.toDouble(),
        0,
        (transform.padLeft + transform.resizedWidth).toDouble(),
        640,
      ),
    );
    expect(frameBox.left, 0);
    expect(frameBox.top, 0);
    expect(frameBox.right, closeTo(1, 0.002));
    expect(frameBox.bottom, 1);
  });
}
