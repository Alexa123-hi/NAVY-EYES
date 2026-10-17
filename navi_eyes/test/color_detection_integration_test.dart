import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/models/color_observation.dart';
import 'package:navi_eyes/models/detected_object.dart';
import 'package:navi_eyes/services/camera/camera_service.dart';
import 'package:navi_eyes/services/color/color_analyzer.dart';
import 'package:navi_eyes/services/detection/object_detection_service.dart';

void main() {
  test('una bounding box válida analiza exactamente su región RGB', () {
    final image = _solidImage(40, 40, _blue);
    _paintRect(image, 40, 10, 10, 30, 30, _red);
    final object = _object('bottle', const Rect.fromLTRB(.25, .25, .75, .75));

    final result = _associate([object], image, 40, 40).single;

    expect(result.colorObservation?.color, DetectedColor.red);
    expect(result.boundingBox, object.boundingBox);
  });

  test('dos objetos en regiones diferentes reciben colores independientes', () {
    final image = _solidImage(40, 40, _red);
    _paintRect(image, 40, 20, 0, 40, 40, _blue);
    final left = _object('bottle', const Rect.fromLTRB(0, 0, .5, 1));
    final right = _object('backpack', const Rect.fromLTRB(.5, 0, 1, 1));

    final result = _associate([left, right], image, 40, 40);

    expect(result[0].colorObservation?.color, DetectedColor.red);
    expect(result[1].colorObservation?.color, DetectedColor.blue);
  });

  test('una bounding box parcialmente externa se limita de forma segura', () {
    final image = _solidImage(40, 40, _red);
    _paintRect(image, 40, 20, 0, 40, 40, _blue);
    final object = _object('car', const Rect.fromLTRB(-.25, -.2, .5, 1.2));

    final result = _associate([object], image, 40, 40).single;

    expect(result.colorObservation?.color, DetectedColor.red);
    expect(result.boundingBox, object.boundingBox);
  });

  test('una bounding box degenerada no falla y queda sin color', () {
    final object = _object('person', const Rect.fromLTRB(.4, .4, .4, .8));

    final result = _associate(
      [object],
      _solidImage(40, 40, _red),
      40,
      40,
    ).single;

    expect(result, same(object));
    expect(result.colorObservation, isNull);
  });

  test('UNKNOWN conserva íntegramente la detección YOLO', () {
    final image = _solidImage(40, 40, _red);
    for (var pixel = 0; pixel < 1600; pixel += 2) {
      _setPixel(image, pixel, _blue);
    }
    final object = _object(
      'laptop',
      const Rect.fromLTRB(0, 0, 1, 1),
      confidence: .83,
    );
    const analyzer = ColorAnalyzer(
      config: ColorAnalyzerConfig(
        innerMarginFraction: 0,
        minimumValidPixels: 1,
      ),
    );

    final result = _associate(
      [object],
      image,
      40,
      40,
      analyzer: analyzer,
    ).single;

    expect(result.colorObservation?.color, DetectedColor.unknown);
    expect(result.label, object.label);
    expect(result.boundingBox, object.boundingBox);
    expect(result.confidence, object.confidence);
  });

  test('traffic light omite por completo el analizador general', () {
    final object = _object('traffic light', const Rect.fromLTRB(0, 0, 1, 1));

    final result = associateColorsWithDetections(
      objects: [object],
      orientedRgb: Uint8List(0),
      imageWidth: 40,
      imageHeight: 40,
    ).single;

    expect(result, same(object));
    expect(result.colorObservation, isNull);
  });

  test('orientación conserva izquierda/derecha y arriba/abajo', () {
    final image = _solidImage(40, 60, _red);
    _paintRect(image, 40, 20, 0, 40, 30, _blue);
    _paintRect(image, 40, 0, 30, 20, 60, _green);
    _paintRect(image, 40, 20, 30, 40, 60, _yellow);
    final objects = [
      _object('top-left', const Rect.fromLTRB(0, 0, .5, .5)),
      _object('top-right', const Rect.fromLTRB(.5, 0, 1, .5)),
      _object('bottom-left', const Rect.fromLTRB(0, .5, .5, 1)),
      _object('bottom-right', const Rect.fromLTRB(.5, .5, 1, 1)),
    ];

    final result = _associate(objects, image, 40, 60);

    expect(result.map((object) => object.colorObservation?.color), [
      DetectedColor.red,
      DetectedColor.blue,
      DetectedColor.green,
      DetectedColor.yellow,
    ]);
  });

  test('un resultado de color tardío no actualiza una generación cerrada', () {
    final colored = _associate(
      [_object('bottle', const Rect.fromLTRB(0, 0, 1, 1))],
      _solidImage(40, 40, _blue),
      40,
      40,
    ).single;
    DetectedObject? visibleObject;

    if (cameraResultBelongsToSession(
      frameGeneration: 7,
      currentGeneration: 8,
      active: false,
    )) {
      visibleObject = colored;
    }

    expect(colored.colorObservation?.color, DetectedColor.blue);
    expect(visibleObject, isNull);
  });

  test(
    'la asociación conserva orden, identidad semántica y bounding boxes',
    () {
      final image = _solidImage(60, 30, _red);
      _paintRect(image, 60, 20, 0, 40, 30, _green);
      _paintRect(image, 60, 40, 0, 60, 30, _blue);
      final objects = [
        _object('car', const Rect.fromLTRB(0, 0, 1 / 3, 1)),
        _object('bottle', const Rect.fromLTRB(1 / 3, 0, 2 / 3, 1)),
        _object('backpack', const Rect.fromLTRB(2 / 3, 0, 1, 1)),
      ];

      final result = _associate(objects, image, 60, 30);

      expect(result.map((object) => object.label), [
        'car',
        'bottle',
        'backpack',
      ]);
      expect(
        result.map((object) => object.boundingBox),
        objects.map((object) => object.boundingBox),
      );
      expect(result.map((object) => object.colorObservation?.color), [
        DetectedColor.red,
        DetectedColor.green,
        DetectedColor.blue,
      ]);
    },
  );

  test('agregar color no modifica confidence YOLO', () {
    final object = _object(
      'car',
      const Rect.fromLTRB(0, 0, 1, 1),
      confidence: .731,
    );

    final result = _associate(
      [object],
      _solidImage(40, 40, _yellow),
      40,
      40,
    ).single;

    expect(result.colorObservation?.color, DetectedColor.yellow);
    expect(result.confidence, .731);
  });
}

List<DetectedObject> _associate(
  List<DetectedObject> objects,
  Uint8List image,
  int width,
  int height, {
  ColorAnalyzer analyzer = const ColorAnalyzer(),
}) => associateColorsWithDetections(
  objects: objects,
  orientedRgb: image,
  imageWidth: width,
  imageHeight: height,
  analyzer: analyzer,
);

DetectedObject _object(String label, Rect box, {double confidence = .9}) =>
    DetectedObject(
      label: label,
      confidence: confidence,
      boundingBox: box,
      centerX: box.center.dx,
      centerY: box.center.dy,
      horizontalPosition: HorizontalPosition.center,
      relativeArea: box.width * box.height,
      timestamp: DateTime.utc(2026),
    );

Uint8List _solidImage(int width, int height, List<int> rgb) {
  final result = Uint8List(width * height * 3);
  for (var pixel = 0; pixel < width * height; pixel++) {
    _setPixel(result, pixel, rgb);
  }
  return result;
}

void _paintRect(
  Uint8List image,
  int imageWidth,
  int left,
  int top,
  int right,
  int bottom,
  List<int> rgb,
) {
  for (var y = top; y < bottom; y++) {
    for (var x = left; x < right; x++) {
      _setPixel(image, y * imageWidth + x, rgb);
    }
  }
}

void _setPixel(Uint8List image, int pixel, List<int> rgb) {
  image[pixel * 3] = rgb[0];
  image[pixel * 3 + 1] = rgb[1];
  image[pixel * 3 + 2] = rgb[2];
}

const _red = [255, 0, 0];
const _green = [0, 255, 0];
const _blue = [0, 0, 255];
const _yellow = [255, 255, 0];
