import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/services/detection/overlay_transform.dart';

void main() {
  test('una caja central permanece en el centro del preview', () {
    final transform = DetectionOverlayTransform.cover(
      frameSize: const Size(480, 720),
      viewportSize: const Size(360, 640),
    );
    final box = transform.screenBox(const Rect.fromLTRB(0.4, 0.4, 0.6, 0.6));

    expect(box.center.dx, closeTo(180, 0.001));
    expect(box.center.dy, closeTo(320, 0.001));
  });

  test('una caja izquierda permanece a la izquierda', () {
    final transform = DetectionOverlayTransform.cover(
      frameSize: const Size(480, 720),
      viewportSize: const Size(360, 640),
    );
    final box = transform.screenBox(const Rect.fromLTRB(0.1, 0.3, 0.3, 0.6));

    expect(box.center.dx, lessThan(180));
  });

  test('una caja derecha permanece a la derecha', () {
    final transform = DetectionOverlayTransform.cover(
      frameSize: const Size(480, 720),
      viewportSize: const Size(360, 640),
    );
    final box = transform.screenBox(const Rect.fromLTRB(0.7, 0.3, 0.9, 0.6));

    expect(box.center.dx, greaterThan(180));
  });

  test('las coordenadas quedan recortadas al viewport', () {
    final transform = DetectionOverlayTransform.cover(
      frameSize: const Size(640, 480),
      viewportSize: const Size(300, 600),
    );
    final box = transform.screenBox(const Rect.fromLTRB(-1, -1, 2, 2));

    expect(box, Offset.zero & const Size(300, 600));
  });

  test('BoxFit cover conserva aspecto y representa el recorte', () {
    final transform = DetectionOverlayTransform.cover(
      frameSize: const Size(640, 480),
      viewportSize: const Size(300, 600),
    );

    expect(transform.previewRect.height, closeTo(600, 0.001));
    expect(transform.previewRect.width, closeTo(800, 0.001));
    expect(transform.previewRect.left, closeTo(-250, 0.001));
    expect(transform.previewRect.top, 0);
  });

  test('portrait con frame 720x480 rotado usa coordenadas 480x720', () {
    final transform = DetectionOverlayTransform.cover(
      frameSize: const Size(480, 720),
      viewportSize: const Size(360, 640),
    );

    expect(transform.previewRect.height, closeTo(640, 0.001));
    expect(transform.previewRect.width, closeTo(426.6667, 0.001));
    expect(transform.previewRect.left, closeTo(-33.3333, 0.001));
    final fullFrame = transform.screenBox(const Rect.fromLTRB(0, 0, 1, 1));
    expect(fullFrame, Offset.zero & const Size(360, 640));
  });

  test('múltiples detecciones producen cajas independientes', () {
    final transform = DetectionOverlayTransform.cover(
      frameSize: const Size(480, 720),
      viewportSize: const Size(360, 640),
    );
    final left = transform.screenBox(const Rect.fromLTRB(0.1, 0.2, 0.3, 0.5));
    final right = transform.screenBox(const Rect.fromLTRB(0.7, 0.2, 0.9, 0.5));

    expect(left, isNot(right));
    expect(left.right, lessThan(right.left));
  });

  test('la etiqueta usa el borde de su caja y nunca sale del preview', () {
    final transform = DetectionOverlayTransform.cover(
      frameSize: const Size(480, 720),
      viewportSize: const Size(360, 640),
    );
    final nearTop = transform.screenBox(
      const Rect.fromLTRB(0.4, 0.01, 0.7, 0.3),
    );
    final origin = transform.labelOrigin(nearTop, const Size(140, 24));

    expect(origin.dx, greaterThanOrEqualTo(0));
    expect(origin.dy, nearTop.top);
    expect(origin.dx + 140, lessThanOrEqualTo(360));
    expect(origin.dy + 24, lessThanOrEqualTo(640));
  });
}
