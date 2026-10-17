import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/config/detection_class_filter.dart';
import 'package:navi_eyes/services/detection/litert_inference_bridge.dart';
import 'package:navi_eyes/services/detection/object_detection_service.dart';
import 'package:navi_eyes/services/detection/yolo_output_decoder.dart';

void main() {
  test('valida el contrato NCHW real esperado por YOLO26n', () {
    expect(
      () => validateYoloTensorContract(
        inputShape: const [1, 3, 640, 640],
        inputType: 'FLOAT32',
        outputShape: const [1, 84, 8400],
        outputType: 'FLOAT32',
      ),
      returnsNormally,
    );
    expect(
      () => validateYoloTensorContract(
        inputShape: const [1, 640, 640, 3],
        inputType: 'FLOAT32',
        outputShape: const [1, 84, 8400],
        outputType: 'FLOAT32',
      ),
      throwsStateError,
    );
    expect(
      () => validateYoloTensorContract(
        inputShape: const [1, 3, 640, 640],
        inputType: 'FLOAT32',
        outputShape: const [1, 8400, 84],
        outputType: 'FLOAT32',
      ),
      throwsStateError,
    );
    expect(
      () => validateYoloTensorContract(
        inputShape: const [1, 3, 640, 640],
        inputType: 'UINT8',
        outputShape: const [1, 84, 8400],
        outputType: 'FLOAT32',
      ),
      throwsStateError,
    );
  });

  test('rechaza buffer YOLO vacío o con tamaño incorrecto', () {
    expect(() => validateYoloInputBuffer(Float32List(0)), throwsStateError);
    expect(
      () => validateYoloInputBuffer(Float32List(yoloInputElementCount - 1)),
      throwsStateError,
    );
  });

  test('acepta exactamente 1x3x640x640 float32 NCHW', () {
    final input = Float32List(yoloInputElementCount);
    expect(input.length, 1228800);
    expect(input.lengthInBytes, 4915200);
    expect(() => validateYoloInputBuffer(input), returnsNormally);
  });

  test('rechaza layout NHWC aunque tenga el mismo número de elementos', () {
    expect(
      () => validateYoloInputBuffer(
        Float32List(yoloInputElementCount),
        layout: YoloTensorLayout.nhwc,
      ),
      throwsStateError,
    );
  });

  test('rechaza valores no finitos en el input', () {
    final input = Float32List(yoloInputElementCount)..[123] = double.nan;
    expect(() => validateYoloInputBuffer(input), throwsStateError);
  });

  test('valida tamaño y tipo del output nativo sin transponerlo', () {
    final output = Float32List(yoloOutputElementCount)
      ..[0] = 1.25
      ..[yoloOutputElementCount - 1] = -2.5;
    final decoded = decodeYoloOutput(output);
    expect(decoded, same(output));
    expect(decoded.length, 705600);
    expect(decoded.lengthInBytes, 2822400);
    expect(decoded.first, 1.25);
    expect(decoded.last, -2.5);
    expect(
      () => decodeYoloOutput(Float32List(yoloOutputElementCount - 1)),
      throwsStateError,
    );
  });

  test('un fallo de inferencia se registra una sola vez', () {
    final first = recordYoloInferenceFailure(null, StateError('invoke'));
    final repeated = recordYoloInferenceFailure(
      first.message,
      StateError('invoke otra vez'),
    );
    expect(first.isFirstFailure, isTrue);
    expect(repeated.isFirstFailure, isFalse);
    expect(repeated.message, first.message);
  });

  test('filtra por confianza y conserva la clase con mayor score', () {
    final output = _output(classCount: 3, candidateCount: 2);
    _setCandidate(output, 3, 2, 0, 100, 120, 40, 60, [0.2, 0.9, 0.1]);
    _setCandidate(output, 3, 2, 1, 200, 220, 30, 30, [0.49, 0.1, 0.2]);
    final detections = YoloOutputDecoder.decode(
      output,
      classCount: 3,
      candidateCount: 2,
      confidenceThreshold: 0.5,
      iouThreshold: 0.45,
      maximumDetections: 25,
      labels: const ['person', 'bicycle', 'car'],
      inputWidth: 1,
      inputHeight: 1,
      applyClassFilter: false,
    );
    expect(detections, hasLength(1));
    expect(detections.single.classIndex, 1);
    expect(detections.single.left, 80);
    expect(detections.single.bottom, 150);
  });

  test('devuelve lista vacía sin detecciones sobre el umbral', () {
    final detections = YoloOutputDecoder.decode(
      _output(classCount: 2, candidateCount: 3),
      classCount: 2,
      candidateCount: 3,
      confidenceThreshold: 0.5,
      iouThreshold: 0.45,
      maximumDetections: 25,
      labels: const ['person', 'car'],
      inputWidth: 1,
      inputHeight: 1,
      applyClassFilter: false,
    );
    expect(detections, isEmpty);
  });

  test('NMS elimina cajas solapadas de la misma clase', () {
    final output = _output(classCount: 2, candidateCount: 3);
    _setCandidate(output, 2, 3, 0, 100, 100, 80, 80, [0.9, 0.1]);
    _setCandidate(output, 2, 3, 1, 102, 102, 80, 80, [0.8, 0.1]);
    _setCandidate(output, 2, 3, 2, 300, 300, 40, 40, [0.7, 0.1]);
    final detections = YoloOutputDecoder.decode(
      output,
      classCount: 2,
      candidateCount: 3,
      confidenceThreshold: 0.5,
      iouThreshold: 0.45,
      maximumDetections: 25,
      labels: const ['person', 'car'],
      inputWidth: 1,
      inputHeight: 1,
      applyClassFilter: false,
    );
    expect(detections, hasLength(2));
    expect(detections[0].confidence, closeTo(0.9, 0.000001));
    expect(detections[1].confidence, closeTo(0.7, 0.000001));
  });

  test('filtro NAVI-EYES descarta ignoradas y conserva pendientes', () {
    expect(DetectionClassFilter.allows('airplane'), isFalse);
    expect(DetectionClassFilter.allows('person'), isTrue);
    expect(DetectionClassFilter.allows('bottle'), isTrue);
    expect(DetectionClassFilter.decisions, hasLength(80));
  });

  test('mapea las 80 clases y conserva fallback desconocido', () {
    expect(yoloCocoLabels, hasLength(80));
    expect(yoloCocoLabelForClassIndex(0), 'person');
    expect(yoloCocoLabelForClassIndex(2), 'car');
    expect(yoloCocoLabelForClassIndex(67), 'cell phone');
    expect(yoloCocoLabelForClassIndex(99), 'COCO 99');
  });
}

Float32List _output({required int classCount, required int candidateCount}) =>
    Float32List((classCount + 4) * candidateCount);

void _setCandidate(
  Float32List output,
  int classCount,
  int candidateCount,
  int candidate,
  double centerX,
  double centerY,
  double width,
  double height,
  List<double> scores,
) {
  assert(scores.length == classCount);
  output[candidate] = centerX;
  output[candidateCount + candidate] = centerY;
  output[2 * candidateCount + candidate] = width;
  output[3 * candidateCount + candidate] = height;
  for (var classIndex = 0; classIndex < classCount; classIndex++) {
    output[(4 + classIndex) * candidateCount + candidate] = scores[classIndex];
  }
}
