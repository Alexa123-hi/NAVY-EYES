import 'dart:typed_data';
import 'dart:ui';

import 'package:navi_eyes/models/depth_observation.dart';
import 'package:navi_eyes/models/detected_object.dart';
import 'package:navi_eyes/models/segmentation_observation.dart';
import 'package:navi_eyes/services/segmentation/segmentation_contract.dart';

/// Frame orientado vertical típico (ancho x alto).
const frameWidth = 480;
const frameHeight = 640;

final epoch = DateTime.utc(2026, 10, 21, 12);

DateTime at(int milliseconds) =>
    epoch.add(Duration(milliseconds: milliseconds));

DetectedObject detected(
  String label,
  Rect box, {
  double confidence = 0.8,
  DateTime? timestamp,
}) {
  final centerX = box.center.dx;
  return DetectedObject(
    label: label,
    confidence: confidence,
    boundingBox: box,
    centerX: centerX,
    centerY: box.center.dy,
    horizontalPosition: centerX < 1 / 3
        ? HorizontalPosition.left
        : centerX < 2 / 3
        ? HorizontalPosition.center
        : HorizontalPosition.right,
    relativeArea: box.width * box.height,
    timestamp: timestamp ?? epoch,
  );
}

/// Observación Depth sintética con un [DepthGrid] explícito.
DepthObservation depthObservation({
  required Float32List grid,
  required int gridWidth,
  required int gridHeight,
  double robustLow = 0,
  double robustHigh = 1,
  int generation = 1,
  DateTime? timestamp,
  int sourceWidth = frameWidth,
  int sourceHeight = frameHeight,
  bool withGrid = true,
}) => DepthObservation(
  timestamp: timestamp ?? epoch,
  generation: generation,
  width: 686,
  height: 518,
  minValue: robustLow,
  maxValue: robustHigh,
  meanValue: (robustLow + robustHigh) / 2,
  robustLow: robustLow,
  robustHigh: robustHigh,
  leftProximity: 0.5,
  frontProximity: 0.5,
  rightProximity: 0.5,
  preprocessTime: Duration.zero,
  inferenceTime: Duration.zero,
  summaryTime: Duration.zero,
  totalTime: Duration.zero,
  grid: withGrid
      ? DepthGrid(
          width: gridWidth,
          height: gridHeight,
          values: grid,
          sourceWidth: sourceWidth,
          sourceHeight: sourceHeight,
        )
      : null,
);

/// Rejilla de [width]x[height] con [base] y [value] dentro de [region]
/// (coordenadas normalizadas, por centro de celda).
Float32List gridWith({
  required int width,
  required int height,
  double base = 0.1,
  Rect? region,
  double value = 0.9,
}) {
  final grid = Float32List(width * height)..fillRange(0, width * height, base);
  if (region != null) {
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final center = Offset((x + 0.5) / width, (y + 0.5) / height);
        if (region.contains(center)) grid[y * width + x] = value;
      }
    }
  }
  return grid;
}

int keepIndex(String name) =>
    segmentationKeepClasses.values.toList().indexOf(name);

/// Mapa de etiquetas 128x128 relleno con [base] y [label] dentro de [region].
Uint8List labelsWith({
  required int base,
  Rect? region,
  int? label,
  int width = segmentationMapWidth,
  int height = segmentationMapHeight,
}) {
  final labels = Uint8List(width * height)..fillRange(0, width * height, base);
  if (region != null) {
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final center = Offset((x + 0.5) / width, (y + 0.5) / height);
        if (region.contains(center)) labels[y * width + x] = label!;
      }
    }
  }
  return labels;
}

SegmentationObservation segmentationObservation({
  Uint8List? labels,
  int generation = 1,
  DateTime? timestamp,
  int sourceWidth = frameWidth,
  int sourceHeight = frameHeight,
  bool available = true,
}) => SegmentationObservation(
  timestamp: timestamp ?? epoch,
  generation: generation,
  width: segmentationMapWidth,
  height: segmentationMapHeight,
  available: available,
  classes: const [],
  preprocessTime: Duration.zero,
  inferenceTime: Duration.zero,
  argmaxSummaryTime: Duration.zero,
  totalTime: Duration.zero,
  labelGrid: labels == null
      ? null
      : SegmentationLabelGrid(
          width: segmentationMapWidth,
          height: segmentationMapHeight,
          labels: labels,
          sourceWidth: sourceWidth,
          sourceHeight: sourceHeight,
        ),
);
