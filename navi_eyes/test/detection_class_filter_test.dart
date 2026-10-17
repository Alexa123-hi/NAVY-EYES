import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/config/detection_class_filter.dart';
import 'package:navi_eyes/config/detection_config.dart';
import 'package:navi_eyes/localization/detection_labels_es.dart';
import 'package:navi_eyes/services/detection/object_detection_service.dart';

void main() {
  const previousKeep = {
    'person',
    'bicycle',
    'car',
    'motorcycle',
    'bus',
    'train',
    'truck',
    'traffic light',
    'fire hydrant',
    'stop sign',
    'parking meter',
    'bench',
    'dog',
    'suitcase',
    'skateboard',
    'chair',
    'couch',
    'potted plant',
    'dining table',
    'refrigerator',
  };
  const newEveryday = {
    'backpack',
    'umbrella',
    'handbag',
    'bottle',
    'cup',
    'fork',
    'knife',
    'spoon',
    'bowl',
    'book',
    'cell phone',
    'laptop',
    'keyboard',
    'mouse',
    'remote',
    'scissors',
    'clock',
    'vase',
    'toilet',
    'sink',
    'bed',
    'tv',
    'microwave',
    'oven',
    'cat',
  };
  const foods = {
    'banana',
    'apple',
    'sandwich',
    'orange',
    'broccoli',
    'carrot',
    'hot dog',
    'pizza',
    'donut',
    'cake',
  };

  test('conserva las clases KEEP anteriores y las nuevas clases útiles', () {
    for (final label in {...previousKeep, ...newEveryday, ...foods}) {
      expect(DetectionClassFilter.allows(label), isTrue, reason: label);
      expect(
        DetectionClassFilter.decisions[label],
        DetectionClassDecision.keep,
        reason: label,
      );
    }
  });

  test('marca cuchillo y tijeras como peligros potenciales sin alarmar', () {
    for (final label in const ['knife', 'scissors']) {
      final metadata = DetectionClassFilter.metadataFor(label)!;
      expect(metadata.decision, DetectionClassDecision.keep);
      expect(metadata.category, DetectionClassCategory.potentialHazard);
    }
  });

  test('mantiene clases IGNORE descartadas y PENDING visibles', () {
    for (final label in const [
      'airplane',
      'tie',
      'frisbee',
      'kite',
      'baseball glove',
      'tennis racket',
    ]) {
      expect(DetectionClassFilter.allows(label), isFalse, reason: label);
    }
    expect(DetectionClassFilter.allows('toaster'), isTrue);
    expect(
      DetectionClassFilter.decisions['toaster'],
      DetectionClassDecision.pending,
    );
  });

  test('metadata cubre una vez y en orden las 80 clases COCO originales', () {
    expect(yoloCocoLabels, hasLength(80));
    expect(yoloCocoLabels.toSet(), hasLength(80));
    expect(DetectionClassFilter.metadata, hasLength(80));
    expect(DetectionClassFilter.metadata.keys.toList(), yoloCocoLabels);
    expect(yoloCocoLabels[0], 'person');
    expect(yoloCocoLabels[39], 'bottle');
    expect(yoloCocoLabels[63], 'laptop');
    expect(yoloCocoLabels[67], 'cell phone');
    expect(yoloCocoLabels[79], 'toothbrush');
  });

  test('traducciones nuevas corresponden a las etiquetas COCO', () {
    const expected = {
      'backpack': 'Mochila',
      'bottle': 'Botella',
      'knife': 'Cuchillo',
      'book': 'Libro',
      'cell phone': 'Teléfono celular',
      'laptop': 'Computador portátil',
      'scissors': 'Tijeras',
      'banana': 'Banano',
      'hot dog': 'Perro caliente',
    };
    for (final entry in expected.entries) {
      expect(spanishLabel(entry.key), entry.value, reason: entry.key);
    }
  });

  test('umbrales y límites del detector permanecen intactos', () {
    expect(DetectionConfig.classCount, 80);
    expect(DetectionConfig.confidenceThreshold, 0.50);
    expect(DetectionConfig.iouThreshold, 0.45);
    expect(DetectionConfig.maximumDetections, 25);
  });
}
