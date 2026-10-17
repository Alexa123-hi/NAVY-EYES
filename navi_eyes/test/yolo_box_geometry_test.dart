import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/localization/detection_labels_es.dart';
import 'package:navi_eyes/models/detected_object.dart';
import 'package:navi_eyes/services/detection/detection_math.dart';
import 'package:navi_eyes/services/detection/object_detection_service.dart';
import 'package:navi_eyes/services/detection/overlay_transform.dart';
import 'package:navi_eyes/services/detection/yolo_output_decoder.dart';

void main() {
  late YoloRawDetection laptop;
  late LetterboxTransform portraitGeometry;

  setUp(() {
    laptop = _decodeOne(
      label: 'laptop',
      centerX: 0.5,
      centerY: 0.5,
      width: 0.25,
      height: 0.5,
    );
    portraitGeometry = LetterboxTransform.fromFrame(
      frameWidth: 480,
      frameHeight: 720,
      inputWidth: 640,
      inputHeight: 640,
    );
  });

  test('xywh normalizado produce xyxy correcto en tensor 640', () {
    expect(laptop.left, 240);
    expect(laptop.top, 160);
    expect(laptop.right, 400);
    expect(laptop.bottom, 480);
  });

  test('inverse letterbox conserva ancho y alto positivos', () {
    final frame = portraitGeometry.tensorPixelBoxToFramePixels(
      Rect.fromLTRB(laptop.left, laptop.top, laptop.right, laptop.bottom),
    );
    expect(frame.width, greaterThan(0));
    expect(frame.height, greaterThan(0));
  });

  test('normalización conserva doubles distintos de cero', () {
    final box = portraitGeometry.tensorPixelBoxToFrame(
      Rect.fromLTRB(laptop.left, laptop.top, laptop.right, laptop.bottom),
    );
    expect(box.left, closeTo(0.3140625, 0.002));
    expect(box.top, closeTo(0.25, 0.002));
    expect(box.right, closeTo(0.6890625, 0.002));
    expect(box.bottom, closeTo(0.75, 0.002));
    expect(isValidNormalizedBoundingBox(box), isTrue);
  });

  test('portrait sensor 90 usa el frame orientado 480x720', () {
    expect(portraitGeometry.frameWidth, 480);
    expect(portraitGeometry.frameHeight, 720);
    final object = _toObject(laptop, portraitGeometry);
    expect(object, isNotNull);
    expect(object!.boundingBox.width, greaterThan(0));
    expect(object.boundingBox.height, greaterThan(0));
  });

  test('DetectedObject conserva exactamente su boundingBox', () {
    const box = Rect.fromLTRB(0.1, 0.2, 0.7, 0.9);
    final object = DetectedObject(
      label: 'laptop',
      confidence: 0.9,
      boundingBox: box,
      centerX: box.center.dx,
      centerY: box.center.dy,
      horizontalPosition: HorizontalPosition.center,
      relativeArea: box.width * box.height,
      timestamp: DateTime(2026),
    );
    expect(object.boundingBox, same(box));
  });

  test('el mapeo a DetectedObject conserva la caja calculada', () {
    final expected = portraitGeometry.tensorPixelBoxToFrame(
      Rect.fromLTRB(laptop.left, laptop.top, laptop.right, laptop.bottom),
    );
    expect(_toObject(laptop, portraitGeometry)!.boundingBox, expected);
  });

  test('el filtro KEEP no modifica coordenadas de laptop', () {
    final filtered = _decodeOne(
      label: 'laptop',
      centerX: 0.5,
      centerY: 0.5,
      width: 0.25,
      height: 0.5,
      applyClassFilter: true,
    );
    expect(
      Rect.fromLTRB(
        filtered.left,
        filtered.top,
        filtered.right,
        filtered.bottom,
      ),
      Rect.fromLTRB(laptop.left, laptop.top, laptop.right, laptop.bottom),
    );
  });

  test('traducir la etiqueta no modifica boundingBox', () {
    final object = _toObject(laptop, portraitGeometry)!;
    final before = object.boundingBox;
    expect(spanishLabel(object.label), 'Computador portátil');
    expect(object.boundingBox, before);
  });

  test('laptop sintética termina con una caja válida', () {
    final box = _toObject(laptop, portraitGeometry)!.boundingBox;
    expect(box.right, greaterThan(box.left));
    expect(box.bottom, greaterThan(box.top));
  });

  test('la caja válida produce un screenBox no degenerado', () {
    final object = _toObject(laptop, portraitGeometry)!;
    final transform = DetectionOverlayTransform.cover(
      frameSize: const Size(480, 720),
      viewportSize: const Size(360, 640),
    );
    final screenBox = transform.screenBox(object.boundingBox);
    expect(screenBox.width, greaterThan(0));
    expect(screenBox.height, greaterThan(0));
  });

  test('múltiples detecciones conservan cajas diferentes', () {
    final left = _decodeOne(
      label: 'laptop',
      centerX: 0.25,
      centerY: 0.5,
      width: 0.2,
      height: 0.4,
    );
    final right = _decodeOne(
      label: 'laptop',
      centerX: 0.75,
      centerY: 0.5,
      width: 0.2,
      height: 0.4,
    );
    expect(
      _toObject(left, portraitGeometry)!.boundingBox,
      isNot(_toObject(right, portraitGeometry)!.boundingBox),
    );
  });

  test('una caja degenerada se rechaza antes del overlay', () {
    final zero = _decodeOne(
      label: 'laptop',
      centerX: 0,
      centerY: 0,
      width: 0,
      height: 0,
    );
    expect(_toObject(zero, portraitGeometry), isNull);
  });
}

YoloRawDetection _decodeOne({
  required String label,
  required double centerX,
  required double centerY,
  required double width,
  required double height,
  bool applyClassFilter = false,
}) {
  final classIndex = yoloCocoLabels.indexOf(label);
  if (classIndex < 0) throw ArgumentError.value(label, 'label');
  final output = Float32List(84)
    ..[0] = centerX
    ..[1] = centerY
    ..[2] = width
    ..[3] = height
    ..[4 + classIndex] = 0.9;
  return YoloOutputDecoder.decode(
    output,
    classCount: 80,
    candidateCount: 1,
    confidenceThreshold: 0.5,
    iouThreshold: 0.45,
    maximumDetections: 25,
    labels: yoloCocoLabels,
    applyClassFilter: applyClassFilter,
  ).single;
}

DetectedObject? _toObject(
  YoloRawDetection detection,
  LetterboxTransform geometry,
) => yoloDetectionToDetectedObject(
  detection,
  geometry: geometry,
  timestamp: DateTime(2026),
);
