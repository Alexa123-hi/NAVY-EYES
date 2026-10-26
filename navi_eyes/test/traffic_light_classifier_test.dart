import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:navi_eyes/models/traffic_light_observation.dart';
import 'package:navi_eyes/services/detection/object_detection_service.dart';
import 'package:navi_eyes/services/traffic_light/traffic_light_classifier.dart';

import 'support/mobility_fixtures.dart';

/// 12 recortes de dataset_semaforos_colombia/prueba (2 por clase) con las
/// características (del recorte y de su espejo) y salidas que da el cuaderno
/// de Python.
const _fixtures = 'test/fixtures/semaforo';

({Uint8List rgb, int width, int height}) _png(String name) {
  final image = img.decodePng(File('$_fixtures/$name').readAsBytesSync())!;
  final rgb = Uint8List(image.width * image.height * 3);
  var o = 0;
  for (final pixel in image) {
    rgb[o++] = pixel.r.toInt();
    rgb[o++] = pixel.g.toInt();
    rgb[o++] = pixel.b.toInt();
  }
  return (rgb: rgb, width: image.width, height: image.height);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final classifier = TrafficLightClassifier.fromJson(
    jsonDecode(File('assets/models/semaforo_colombia.json').readAsStringSync())
        as Map<String, dynamic>,
  );
  final cases =
      (jsonDecode(File('$_fixtures/esperado.json').readAsStringSync()) as List)
          .cast<Map<String, dynamic>>();

  group('igual que el cuaderno de Python', () {
    for (final c in cases) {
      test(c['archivo'], () {
        final image = _png(c['archivo'] as String);
        final features = classifier.features(
          image.rgb,
          image.width,
          image.height,
        );
        final expectedFeatures = (c['caracteristicas'] as List).cast<num>();
        expect(features, hasLength(expectedFeatures.length));
        for (var i = 0; i < features.length; i++) {
          expect(
            features[i],
            closeTo(expectedFeatures[i], 1e-3),
            reason: 'característica $i',
          );
        }
        final mirrored = classifier.features(
          TrafficLightClassifier.mirror(image.rgb, image.width, image.height),
          image.width,
          image.height,
        );
        final expectedMirrored = (c['caracteristicas_espejo'] as List)
            .cast<num>();
        for (var i = 0; i < mirrored.length; i++) {
          expect(
            mirrored[i],
            closeTo(expectedMirrored[i], 1e-3),
            reason: 'característica $i del espejo',
          );
        }
        final output = classifier.predictAveraged(features, mirrored);
        final expectedOutput = (c['probabilidades'] as List).cast<num>();
        for (var i = 0; i < output.length; i++) {
          expect(output[i], closeTo(expectedOutput[i], 1e-3));
        }
      });
    }
  });

  test('el asset declarado en pubspec carga con 6 clases', () async {
    final loaded = await TrafficLightClassifier.load();
    final red = cases.firstWhere((c) => c['clase'] == 'rojo');
    final image = _png(red['archivo'] as String);
    expect(
      loaded.classify(image.rgb, image.width, image.height).probabilities,
      hasLength(6),
    );
  });

  test('classifyBox recorta la caja del frame y clasifica el semáforo', () {
    // El recorte de un semáforo en rojo pegado en el centro de un frame gris:
    // la caja de YOLO es el recorte sin el margen.
    final red = cases.firstWhere(
      (c) => c['clase'] == 'rojo' && (c['probabilidades'] as List)[0] > 0.9,
    );
    final light = _png(red['archivo'] as String);
    const frameW = 200, frameH = 300;
    final frame = Uint8List(frameW * frameH * 3)
      ..fillRange(0, frameW * frameH * 3, 90);
    const x0 = 80, y0 = 60;
    for (var y = 0; y < light.height; y++) {
      for (var x = 0; x < light.width; x++) {
        for (var c = 0; c < 3; c++) {
          frame[((y0 + y) * frameW + x0 + x) * 3 + c] =
              light.rgb[(y * light.width + x) * 3 + c];
        }
      }
    }
    final innerW = light.width / 1.3, innerH = light.height / 1.3;
    final box = Rect.fromLTWH(
      (x0 + light.width * 0.15 / 1.3) / frameW,
      (y0 + light.height * 0.15 / 1.3) / frameH,
      innerW / frameW,
      innerH / frameH,
    );
    final result = classifier.classifyBox(
      orientedRgb: frame,
      imageWidth: frameW,
      imageHeight: frameH,
      box: box,
    );
    expect(result.state, TrafficLightState.red);
  });

  test('una caja degenerada da desconocido sin fallar', () {
    final result = classifier.classifyBox(
      orientedRgb: Uint8List(10 * 10 * 3),
      imageWidth: 10,
      imageHeight: 10,
      box: const Rect.fromLTRB(0.5, 0.5, 0.5, 0.5),
    );
    expect(result.state, TrafficLightState.unknown);
  });

  test('associateColorsWithDetections pone el estado solo en semáforos', () {
    final frame = Uint8List(40 * 40 * 3);
    final objects = associateColorsWithDetections(
      objects: [
        detected('traffic light', const Rect.fromLTRB(0.4, 0.1, 0.6, 0.6)),
        detected('person', const Rect.fromLTRB(0.1, 0.3, 0.3, 0.9)),
      ],
      orientedRgb: frame,
      imageWidth: 40,
      imageHeight: 40,
      trafficLightClassifier: classifier,
    );
    expect(objects[0].trafficLight, isNotNull);
    expect(objects[0].colorObservation, isNull);
    expect(objects[1].trafficLight, isNull);
    expect(objects[1].colorObservation, isNotNull);
  });
}
