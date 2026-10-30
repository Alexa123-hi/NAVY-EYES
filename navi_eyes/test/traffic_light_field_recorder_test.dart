import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:navi_eyes/models/traffic_light_observation.dart';
import 'package:navi_eyes/screens/technical_info_screen.dart';
import 'package:navi_eyes/services/traffic_light/traffic_light_classifier.dart';
import 'package:navi_eyes/services/traffic_light/traffic_light_field_recorder.dart';

const _fixtures = 'test/fixtures/semaforo';

({Uint8List rgb, int width, int height}) _png(String name, {int scale = 1}) {
  var image = img.decodePng(File('$_fixtures/$name').readAsBytesSync())!;
  if (scale > 1) {
    image = img.copyResize(
      image,
      width: image.width * scale,
      height: image.height * scale,
      interpolation: img.Interpolation.nearest,
    );
  }
  final rgb = Uint8List(image.width * image.height * 3);
  var o = 0;
  for (final pixel in image) {
    rgb[o++] = pixel.r.toInt();
    rgb[o++] = pixel.g.toInt();
    rgb[o++] = pixel.b.toInt();
  }
  return (rgb: rgb, width: image.width, height: image.height);
}

/// Un recorte real pegado en un frame gris; devuelve el frame y la caja.
({Uint8List frame, int w, int h, Rect box}) _scene(String name, int scale) {
  final light = _png(name, scale: scale);
  final w = light.width + 160, h = light.height + 200;
  final frame = Uint8List(w * h * 3)..fillRange(0, w * h * 3, 90);
  const x0 = 70, y0 = 90;
  for (var y = 0; y < light.height; y++) {
    for (var x = 0; x < light.width; x++) {
      for (var c = 0; c < 3; c++) {
        frame[((y0 + y) * w + x0 + x) * 3 + c] =
            light.rgb[(y * light.width + x) * 3 + c];
      }
    }
  }
  final box = Rect.fromLTWH(
    (x0 + light.width * 0.1) / w,
    (y0 + light.height * 0.1) / h,
    light.width * 0.8 / w,
    light.height * 0.8 / h,
  );
  return (frame: frame, w: w, h: h, box: box);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final classifier = TrafficLightClassifier.fromJson(
    jsonDecode(File('assets/models/semaforo_colombia.json').readAsStringSync())
        as Map<String, dynamic>,
  );
  late Directory temp;
  late TrafficLightFieldRecorder recorder;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('navi-field-');
    recorder = TrafficLightFieldRecorder(root: () async => temp);
  });
  tearDown(() async {
    await recorder.stop();
    await temp.delete(recursive: true);
  });

  test('el recorte guardado es exactamente el que clasifica la red', () {
    // scale 4 hace la caja más alta que maximumCropHeight (submuestreo).
    for (final (name, scale) in [
      ('rojo_1.png', 1),
      ('verde_4.png', 2),
      ('peatonal_verde_10.png', 4),
    ]) {
      final s = _scene(name, scale);
      final crop = fieldCropFor(
        orientedRgb: s.frame,
        imageWidth: s.w,
        imageHeight: s.h,
        box: s.box,
      )!;
      final viaBox = classifier.classifyBox(
        orientedRgb: s.frame,
        imageWidth: s.w,
        imageHeight: s.h,
        box: s.box,
      );
      final viaCrop = classifier.classify(crop.rgb, crop.width, crop.height);
      expect(viaCrop.probabilities, viaBox.probabilities, reason: name);
      expect(crop.height, lessThanOrEqualTo(161), reason: name);
    }
  });

  test('apagado solo delega: mismo resultado y ningún archivo', () async {
    final wrapped = RecordingTrafficLightClassifier(classifier, recorder);
    final s = _scene('rojo_1.png', 1);
    final a = wrapped.classifyBox(
      orientedRgb: s.frame,
      imageWidth: s.w,
      imageHeight: s.h,
      box: s.box,
    );
    final b = classifier.classifyBox(
      orientedRgb: s.frame,
      imageWidth: s.w,
      imageHeight: s.h,
      box: s.box,
    );
    expect(a.state, b.state);
    expect(a.probabilities, b.probabilities);
    expect(recorder.enabled.value, isFalse);
    expect(temp.listSync(), isEmpty);
  });

  test('encendido guarda el PNG y una fila con la predicción', () async {
    final wrapped = RecordingTrafficLightClassifier(classifier, recorder);
    await recorder.start();
    final s = _scene('peatonal_rojo_8.png', 1);
    final result = wrapped.classifyBox(
      orientedRgb: s.frame,
      imageWidth: s.w,
      imageHeight: s.h,
      box: s.box,
    );
    await recorder.stop();
    final dir = recorder.directory!;
    expect(dir.path, startsWith(temp.path));
    final lines = File('${dir.path}/recortes.csv').readAsLinesSync();
    expect(lines.first, TrafficLightFieldRecorder.csvHeader);
    expect(lines, hasLength(2));
    final fields = lines[1].split(',');
    expect(fields[0], 'recorte_00001.png');
    expect(fields[3], fieldClassName(result));
    expect(double.parse(fields[5]), closeTo(result.probability, 1e-6));
    final png = img.decodePng(
      File('${dir.path}/recorte_00001.png').readAsBytesSync(),
    )!;
    final crop = fieldCropFor(
      orientedRgb: s.frame,
      imageWidth: s.w,
      imageHeight: s.h,
      box: s.box,
    )!;
    expect((png.width, png.height), (crop.width, crop.height));
    final first = png.getPixel(0, 0);
    expect([first.r, first.g, first.b], crop.rgb.sublist(0, 3));
    expect(recorder.saved.value, 1);
    // Solo PNG y CSV: nada del frame completo ni de ubicación.
    expect(
      dir.listSync().map((f) => f.path.split(Platform.pathSeparator).last),
      unorderedEquals(['recortes.csv', 'recorte_00001.png']),
    );
  });

  test('nombres de clase iguales a las carpetas del dataset', () {
    TrafficLightObservation o(TrafficLightState s, {bool ped = false}) =>
        TrafficLightObservation(
          state: s,
          pedestrian: ped,
          probability: .9,
          probabilities: const [],
        );
    expect(fieldClassName(o(TrafficLightState.red)), 'rojo');
    expect(
      fieldClassName(o(TrafficLightState.red, ped: true)),
      'peatonal_rojo',
    );
    expect(
      fieldClassName(o(TrafficLightState.green, ped: true)),
      'peatonal_verde',
    );
    expect(fieldClassName(o(TrafficLightState.off)), 'apagado');
    expect(fieldClassName(o(TrafficLightState.unknown)), 'desconocido');
  });

  test('encodeRgbPng da un PNG válido', () {
    final rgb = Uint8List.fromList([255, 0, 0, 0, 255, 0, 0, 0, 255, 9, 9, 9]);
    final png = img.decodePng(encodeRgbPng(rgb, 2, 2))!;
    expect(png.getPixel(1, 0).g, 255);
    expect(png.getPixel(0, 1).b, 255);
    expect(png.getPixel(1, 1).r, 9);
  });

  testWidgets('el interruptor del modo técnico empieza apagado', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: TrafficLightFieldSwitch(recorder: recorder)),
      ),
    );
    final tile = tester.widget<SwitchListTile>(find.byType(SwitchListTile));
    expect(tile.value, isFalse);
    expect(
      find.text('Guardar recortes de semáforo (prueba de campo)'),
      findsOneWidget,
    );
    await tester.tap(find.byType(SwitchListTile));
    for (var i = 0; i < 20 && !recorder.enabled.value; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    expect(recorder.enabled.value, isTrue);
    expect(find.textContaining('Guardando: 0 recortes'), findsOneWidget);
  });
}
