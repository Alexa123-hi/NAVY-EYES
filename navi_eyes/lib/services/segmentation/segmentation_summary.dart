import 'dart:typed_data';

import '../../models/segmentation_observation.dart';
import 'segmentation_contract.dart';

List<SegmentationClassObservation> buildSegmentationClassObservations({
  required Int32List classIds,
  required Int32List totalCounts,
  required Int32List leftCounts,
  required Int32List frontCounts,
  required Int32List rightCounts,
  required int pixelCount,
}) {
  final expectedIds = segmentationKeepClasses.keys.toList(growable: false);
  if (pixelCount <= 0 ||
      classIds.length != expectedIds.length ||
      totalCounts.length != expectedIds.length ||
      leftCounts.length != expectedIds.length ||
      frontCounts.length != expectedIds.length ||
      rightCounts.length != expectedIds.length) {
    throw StateError('Resumen SegFormer con dimensiones inválidas.');
  }
  return List.generate(expectedIds.length, (index) {
    final classId = classIds[index];
    if (classId != expectedIds[index]) {
      throw StateError('Orden KEEP inesperado: $classIds.');
    }
    final total = totalCounts[index];
    final regionalTotal =
        leftCounts[index] + frontCounts[index] + rightCounts[index];
    if (total < 0 || total > pixelCount || regionalTotal != total) {
      throw StateError('Conteos SegFormer inconsistentes para $classId.');
    }
    double fraction(int value) => total == 0 ? 0 : value / total;
    return SegmentationClassObservation(
      classId: classId,
      name: segmentationKeepClasses[classId]!,
      coverage: total / pixelCount,
      left: fraction(leftCounts[index]),
      front: fraction(frontCounts[index]),
      right: fraction(rightCounts[index]),
    );
  }, growable: false);
}

/// Implementación de referencia para pruebas. Producción resume en Kotlin y no
/// transporta el tensor grande de logits a Dart.
List<SegmentationClassObservation> summarizeSegmentationLogits(
  Float32List logits, {
  required int width,
  required int height,
  required int classCount,
}) {
  if (width <= 0 ||
      height <= 0 ||
      classCount <= 0 ||
      logits.length != width * height * classCount) {
    throw StateError('Tensor de logits SegFormer inválido.');
  }
  final ids = segmentationKeepClasses.keys.toList(growable: false);
  final lookup = Int32List(classCount)..fillRange(0, classCount, -1);
  for (var index = 0; index < ids.length; index++) {
    if (ids[index] < classCount) lookup[ids[index]] = index;
  }
  final total = Int32List(ids.length);
  final left = Int32List(ids.length);
  final front = Int32List(ids.length);
  final right = Int32List(ids.length);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final base = (y * width + x) * classCount;
      var winner = 0;
      var winningLogit = logits[base];
      if (!winningLogit.isFinite) {
        throw StateError('Logits SegFormer no finitos.');
      }
      for (var classId = 1; classId < classCount; classId++) {
        final logit = logits[base + classId];
        if (!logit.isFinite) {
          throw StateError('Logits SegFormer no finitos.');
        }
        if (logit > winningLogit) {
          winningLogit = logit;
          winner = classId;
        }
      }
      final keepIndex = lookup[winner];
      if (keepIndex < 0) continue;
      total[keepIndex]++;
      if (x * 3 < width) {
        left[keepIndex]++;
      } else if (x * 3 < width * 2) {
        front[keepIndex]++;
      } else {
        right[keepIndex]++;
      }
    }
  }
  return buildSegmentationClassObservations(
    classIds: Int32List.fromList(ids),
    totalCounts: total,
    leftCounts: left,
    frontCounts: front,
    rightCounts: right,
    pixelCount: width * height,
  );
}
