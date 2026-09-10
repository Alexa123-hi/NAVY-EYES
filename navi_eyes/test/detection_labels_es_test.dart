import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/localization/detection_labels_es.dart';
import 'package:navi_eyes/models/detected_object.dart';
import 'package:navi_eyes/services/detection/object_detection_service.dart';

void main() {
  group('etiquetas COCO en español', () {
    test('traduce categorías representativas', () {
      expect(spanishLabel('person'), 'Persona');
      expect(spanishLabel('laptop'), 'Computador portátil');
      expect(spanishLabel('cell phone'), 'Teléfono celular');
      expect(spanishLabel('traffic light'), 'Semáforo');
    });

    test('conserva como fallback una etiqueta desconocida', () {
      expect(spanishLabel('unknown_object'), 'unknown_object');
    });

    test('incluye las 80 categorías utilizadas por el detector', () {
      expect(cocoCategoryLabels, hasLength(80));
      expect(cocoLabelsEs, hasLength(80));
      expect(
        cocoCategoryLabels.values.where((label) => !cocoLabelsEs.containsKey(label)),
        isEmpty,
      );
    });
  });

  test('representa las posiciones horizontales en español', () {
    expect(spanishHorizontalPosition(HorizontalPosition.left), 'IZQUIERDA');
    expect(spanishHorizontalPosition(HorizontalPosition.center), 'FRENTE');
    expect(spanishHorizontalPosition(HorizontalPosition.right), 'DERECHA');
  });
}
