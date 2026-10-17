import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/services/segmentation/segmentation_contract.dart';
import 'package:navi_eyes/services/segmentation/segmentation_inference_bridge.dart';
import 'package:navi_eyes/services/segmentation/segmentation_preprocessor.dart';
import 'package:navi_eyes/services/segmentation/segmentation_summary.dart';

void main() {
  test('contrato SegFormer conserva NHWC FLOAT32 exacto', () {
    validateSegmentationTensorContract(
      inputShape: const [1, 512, 512, 3],
      inputType: 'FLOAT32',
      outputShape: const [1, 128, 128, 150],
      outputType: 'FLOAT32',
    );
    expect(segmentationInputElementCount, 786432);
    expect(segmentationOutputElementCount, 2457600);
    expect(segmentationOutputByteCount, 9830400);
  });

  test('preprocesamiento conserva RGB, orientación y escala 0..1 NHWC', () {
    final source = Uint8List.fromList([
      255,
      0,
      0,
      0,
      255,
      0,
      0,
      0,
      255,
      255,
      255,
      255,
    ]);
    final input = SegmentationPreprocessor().prepare(
      orientedRgb: source,
      width: 2,
      height: 2,
    );
    expect(input, hasLength(segmentationInputElementCount));
    expect(input[0], closeTo(1, 1e-6));
    expect(input[1], closeTo(0, 1e-6));
    expect(input[2], closeTo(0, 1e-6));
    final topRight = (segmentationInputWidth - 1) * 3;
    expect(input[topRight], closeTo(0, 1e-6));
    expect(input[topRight + 1], closeTo(1, 1e-6));
    final bottomLeft =
        (segmentationInputHeight - 1) * segmentationInputWidth * 3;
    expect(input[bottomLeft + 2], closeTo(1, 1e-6));
  });

  test('argmax usa logits crudos sin softmax y calcula coverage/regiones', () {
    const width = 3;
    const height = 2;
    const classes = 150;
    final logits = Float32List(width * height * classes)
      ..fillRange(0, width * height * classes, -10);
    void winner(int pixel, int classId, double value) {
      logits[pixel * classes + classId] = value;
    }

    winner(0, 0, -1);
    winner(1, 3, 7);
    winner(2, 6, 3);
    winner(3, 0, 2);
    winner(4, 14, 4);
    winner(5, 149, 100);
    final summary = summarizeSegmentationLogits(
      logits,
      width: width,
      height: height,
      classCount: classes,
    );
    final wall = summary.singleWhere((value) => value.classId == 0);
    expect(wall.coverage, closeTo(2 / 6, 1e-9));
    expect(wall.left, 1);
    expect(wall.front, 0);
    final floor = summary.singleWhere((value) => value.classId == 3);
    expect(floor.front, 1);
    final road = summary.singleWhere((value) => value.classId == 6);
    expect(road.right, 1);
  });

  test('todas las clases KEEP conservan ID y nombre ADE20K', () {
    expect(segmentationKeepClasses, {
      0: 'wall',
      3: 'floor',
      6: 'road',
      11: 'sidewalk',
      14: 'door',
      32: 'fence',
      38: 'railing',
      53: 'stairs',
      59: 'stairway',
      95: 'bannister',
      96: 'escalator',
    });
    for (final classId in segmentationKeepClasses.keys) {
      final logits = Float32List(150)..fillRange(0, 150, -50);
      logits[classId] = 12;
      final result = summarizeSegmentationLogits(
        logits,
        width: 1,
        height: 1,
        classCount: 150,
      );
      expect(
        result.singleWhere((value) => value.classId == classId).coverage,
        1,
      );
    }
  });

  test('logits no finitos se rechazan', () {
    final logits = Float32List(150)..fillRange(0, 150, 0);
    logits[20] = double.nan;
    expect(
      () => summarizeSegmentationLogits(
        logits,
        width: 1,
        height: 1,
        classCount: 150,
      ),
      throwsStateError,
    );
  });

  test('resumen compacto no retiene ni expone logits', () {
    final summary = buildSegmentationClassObservations(
      classIds: Int32List.fromList(segmentationKeepClasses.keys.toList()),
      totalCounts: Int32List(segmentationKeepClasses.length),
      leftCounts: Int32List(segmentationKeepClasses.length),
      frontCounts: Int32List(segmentationKeepClasses.length),
      rightCounts: Int32List(segmentationKeepClasses.length),
      pixelCount: 128 * 128,
    );
    expect(summary, hasLength(11));
    expect(summary.every((value) => !value.present), isTrue);
  });
}
