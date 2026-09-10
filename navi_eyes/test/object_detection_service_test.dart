import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/models/detected_object.dart';
import 'package:navi_eyes/services/detection/object_detection_service.dart';

void main() {
  final service = ObjectDetectionService(confidenceThreshold: 0.5);
  final timestamp = DateTime.utc(2026);

  tearDownAll(service.dispose);

  test('descarta detecciones bajo el umbral de confianza', () {
    final detections = service.postprocess(
      outputs: {
        0: [
          [
            [0.1, 0.1, 0.4, 0.4],
            [0.2, 0.7, 0.5, 0.9],
          ],
        ],
        1: [
          [0.0, 2.0],
        ],
        2: [
          [0.49, 0.9],
        ],
        3: [2.0],
      },
      outputShapes: const [
        [1, 2, 4],
        [1, 2],
        [1, 2],
        [1],
      ],
      timestamp: timestamp,
    );

    expect(detections, hasLength(1));
    expect(detections.single.label, 'car');
    expect(detections.single.horizontalPosition, HorizontalPosition.right);
  });

  test('devuelve lista vacía cuando no hay detecciones', () {
    final detections = service.postprocess(
      outputs: {
        0: [<List<double>>[]],
        1: [<double>[]],
        2: [<double>[]],
        3: [0.0],
      },
      outputShapes: const [
        [1, 0, 4],
        [1, 0],
        [1, 0],
        [1],
      ],
      timestamp: timestamp,
    );
    expect(detections, isEmpty);
  });

  test('reconoce el contrato RAW real del modelo', () {
    final roles = efficientDetRawOutputRoles(const [
      [1, 19206, 90],
      [1, 19206, 4],
    ]);
    expect(roles.classesIndex, 0);
    expect(roles.boxesIndex, 1);
    expect(efficientDetLite0AnchorCount, 19206);
  });

  test('usa los IDs COCO dispersos definidos por el tensor de 90 clases', () {
    expect(cocoLabelForClassIndex(0), 'person');
    expect(cocoLabelForClassIndex(43), 'bottle');
    expect(cocoLabelForClassIndex(61), 'chair');
    expect(cocoLabelForClassIndex(72), 'laptop');
    expect(cocoLabelForClassIndex(76), 'cell phone');
    expect(cocoLabelForClassIndex(11), 'COCO 12');
  });
}
