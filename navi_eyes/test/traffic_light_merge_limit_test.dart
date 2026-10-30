import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/config/detection_config.dart';
import 'package:navi_eyes/models/detected_object.dart';
import 'package:navi_eyes/services/detection/object_detection_service.dart';
import 'package:navi_eyes/services/fusion/fusion_timeline.dart';

import 'fusion_infrastructure_test.dart' as fixtures;
import 'support/mobility_fixtures.dart';

/// Escena cargada: [count] objetos que no son semáforos, cada uno en su
/// columna, con confianza creciente (el 0 es el más débil).
List<DetectedObject> crowded(int count) => [
  for (var i = 0; i < count; i++)
    detected(
      i.isEven ? 'person' : 'chair',
      Rect.fromLTWH(i / 40, 0.5, 0.02, 0.2),
      confidence: 0.5 + i * 0.01,
    ),
];

/// Semáforos lejanos del zoom, arriba y sin solaparse con nada.
List<DetectedObject> zoomLights(int count, {double confidence = 0.6}) => [
  for (var i = 0; i < count; i++)
    detected(
      'traffic light',
      Rect.fromLTWH(i / 40, 0.02, 0.015, 0.04),
      confidence: confidence + i * 0.001,
    ),
];

FusionStatus yoloStatus(List<DetectedObject> objects) =>
    FusionStatus.values[fixtures.sourceStatus(
      fixtures.extract(fixtures.snapshot(yolo: fixtures.ok(objects))),
      0,
    )];

void main() {
  const limit = DetectionConfig.maximumDetections;

  test('el límite de la unión es el del decodificador y de la fusión', () {
    expect(limit, 25);
  });

  test('25 detecciones + 3 semáforos del zoom no pasan del límite', () {
    final full = crowded(limit);
    final merged = mergeTrafficLights(full, zoomLights(3));
    expect(merged, hasLength(limit));
    // Los tres semáforos siguen: el clasificador y el anuncio los necesitan.
    expect(merged.where((o) => o.label == 'traffic light'), hasLength(3));
    // Salen los tres objetos más débiles de la escena, no otros.
    expect(merged, isNot(contains(full[0])));
    expect(merged, isNot(contains(full[1])));
    expect(merged, isNot(contains(full[2])));
    for (final kept in full.skip(3)) {
      expect(merged, contains(kept));
    }
  });

  test('antes del arreglo, la unión sin límite dejaba el frame INVALID', () {
    // La misma escena unida sin recortar (lo que hacía el pipeline).
    final unbounded = [...crowded(limit), ...zoomLights(3)];
    expect(yoloStatus(unbounded), FusionStatus.invalid);
    // Con la unión del pipeline el frame es válido y sus features existen.
    final merged = mergeTrafficLights(crowded(limit), zoomLights(3));
    expect(yoloStatus(merged), FusionStatus.okData);
    final v = fixtures.extract(fixtures.snapshot(yolo: fixtures.ok(merged)));
    expect(v.masks[0], 1);
    expect(v.features[0], 1); // 12 personas: el conteo satura en 5.
    expect(v.features.length + v.masks.length + v.states.length, 308);
  });

  test('una escena cargada con muchos semáforos tampoco pasa del límite', () {
    final merged = mergeTrafficLights(crowded(20), zoomLights(12));
    expect(merged, hasLength(limit));
    expect(merged.where((o) => o.label == 'traffic light'), hasLength(12));
    expect(merged.where((o) => o.label != 'traffic light'), hasLength(13));
    expect(yoloStatus(merged), FusionStatus.okData);
  });

  test('si solo hay semáforos de más, salen los de menor confianza', () {
    final lights = zoomLights(limit + 5);
    final merged = mergeTrafficLights(const [], lights);
    expect(merged, hasLength(limit));
    for (final weakest in lights.take(5)) {
      expect(merged, isNot(contains(weakest)));
    }
  });

  test('bajo el límite no cambia nada: mismo contenido y mismo orden', () {
    final full = crowded(10);
    final lights = zoomLights(2);
    expect(mergeTrafficLights(full, lights), [...full, ...lights]);
  });

  test(
    'con la escena llena, un semáforo del zoom aún reemplaza al solapado',
    () {
      final full = [
        ...crowded(limit - 1),
        detected(
          'traffic light',
          const Rect.fromLTRB(0.40, 0.02, 0.42, 0.06),
          confidence: 0.45,
        ),
      ];
      final better = detected(
        'traffic light',
        const Rect.fromLTRB(0.401, 0.02, 0.421, 0.06),
        confidence: 0.9,
      );
      final merged = mergeTrafficLights(full, [better]);
      expect(merged, hasLength(limit));
      expect(merged.where((o) => o.label == 'traffic light'), [better]);
    },
  );
}
