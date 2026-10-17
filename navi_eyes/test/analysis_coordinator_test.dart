import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/models/depth_observation.dart';
import 'package:navi_eyes/models/segmentation_observation.dart';
import 'package:navi_eyes/services/analysis/analysis_coordinator.dart';
import 'package:navi_eyes/services/depth/depth_analysis_service.dart';
import 'package:navi_eyes/services/segmentation/segmentation_analysis_service.dart';

void main() {
  test('scheduler respeta intervalo configurable y no crea cola', () async {
    var now = 1000000;
    final fake = _FakeDepthAnalyzer();
    final coordinator = AnalysisCoordinator(
      depthAnalyzer: fake,
      segmentationAnalyzer: _FakeSegmentationAnalyzer(),
      depthInterval: const Duration(milliseconds: 1800),
      nowMicros: () => now,
    );
    coordinator.startGeneration(1);
    await _flush();
    expect(_submit(coordinator, 1), DepthScheduleResult.accepted);
    await _flush();
    expect(_submit(coordinator, 1), DepthScheduleResult.throttled);
    now += 1799999;
    expect(_submit(coordinator, 1), DepthScheduleResult.throttled);
    now += 1;
    expect(_submit(coordinator, 1), DepthScheduleResult.accepted);
    await _flush();
    expect(fake.analyzeCount, 2);
    await coordinator.close();
  });

  test('una inferencia activa descarta solicitudes simultáneas', () async {
    final completer = Completer<DepthObservation>();
    final fake = _FakeDepthAnalyzer(completer: completer);
    final coordinator = AnalysisCoordinator(
      depthAnalyzer: fake,
      segmentationAnalyzer: _FakeSegmentationAnalyzer(),
      depthInterval: Duration.zero,
    );
    coordinator.startGeneration(3);
    await _flush();
    expect(_submit(coordinator, 3), DepthScheduleResult.accepted);
    await _flush();
    expect(coordinator.depthBusy, isTrue);
    expect(_submit(coordinator, 3), DepthScheduleResult.busy);
    expect(fake.analyzeCount, 1);
    completer.complete(_observation(3));
    await _flush();
    await coordinator.close();
  });

  test('resultado tardío no actualiza una generación cerrada', () async {
    final completer = Completer<DepthObservation>();
    final coordinator = AnalysisCoordinator(
      depthAnalyzer: _FakeDepthAnalyzer(completer: completer),
      segmentationAnalyzer: _FakeSegmentationAnalyzer(),
      depthInterval: Duration.zero,
    );
    coordinator.startGeneration(4);
    await _flush();
    expect(_submit(coordinator, 4), DepthScheduleResult.accepted);
    await _flush();
    coordinator.suspendGeneration(5);
    completer.complete(_observation(4));
    await _flush();
    expect(coordinator.latestDepth, isNull);
    await coordinator.close();
  });

  test('fallo Depth queda aislado y marca solo el componente', () async {
    final fake = _FakeDepthAnalyzer(analyzeError: StateError('fallo simulado'));
    final coordinator = AnalysisCoordinator(
      depthAnalyzer: fake,
      segmentationAnalyzer: _FakeSegmentationAnalyzer(),
      depthInterval: Duration.zero,
    );
    coordinator.startGeneration(6);
    await _flush();
    expect(_submit(coordinator, 6), DepthScheduleResult.accepted);
    await _flush();
    expect(coordinator.depthAvailable, isFalse);
    expect(coordinator.depthError, contains('fallo simulado'));
    expect(fake.disposeCount, 0);
    await coordinator.close();
  });

  test('suspend y dispose liberan lifecycle de forma idempotente', () async {
    final fake = _FakeDepthAnalyzer();
    final segmentation = _FakeSegmentationAnalyzer();
    final coordinator = AnalysisCoordinator(
      depthAnalyzer: fake,
      segmentationAnalyzer: segmentation,
    );
    coordinator.startGeneration(1);
    await _flush();
    coordinator.suspendGeneration(2);
    await _flush();
    expect(_submit(coordinator, 2), DepthScheduleResult.inactive);
    await coordinator.close();
    await coordinator.close();
    expect(fake.suspendCount, 1);
    expect(fake.disposeCount, 1);
    expect(segmentation.suspendCount, 1);
    expect(segmentation.disposeCount, 1);
  });

  test('scheduler adquiere copia del RGB aceptado', () async {
    final completer = Completer<DepthObservation>();
    final fake = _FakeDepthAnalyzer(completer: completer);
    final coordinator = AnalysisCoordinator(
      depthAnalyzer: fake,
      segmentationAnalyzer: _FakeSegmentationAnalyzer(),
      depthInterval: Duration.zero,
    );
    coordinator.startGeneration(7);
    await _flush();
    final rgb = Uint8List.fromList([255, 0, 0]);
    coordinator.tryScheduleDepth(
      orientedRgb: rgb,
      width: 1,
      height: 1,
      generation: 7,
    );
    rgb[0] = 0;
    await _flush();
    expect(fake.lastRgb, [255, 0, 0]);
    completer.complete(_observation(7));
    await _flush();
    await coordinator.close();
  });

  test(
    'SegFormer respeta stagger, intervalo y copia solo al aceptar',
    () async {
      var now = 1000000;
      final segmentation = _FakeSegmentationAnalyzer();
      final coordinator = AnalysisCoordinator(
        depthAnalyzer: _FakeDepthAnalyzer(),
        segmentationAnalyzer: segmentation,
        segmentationInterval: const Duration(milliseconds: 2000),
        segmentationStagger: const Duration(milliseconds: 700),
        nowMicros: () => now,
      );
      coordinator.startGeneration(8);
      await _flush();
      expect(_submit(coordinator, 8), DepthScheduleResult.accepted);
      await _flush();
      expect(
        _submitSegmentation(coordinator, 8),
        SegmentationScheduleResult.staggered,
      );
      now += 700000;
      final rgb = Uint8List.fromList([255, 1, 2]);
      expect(
        coordinator.tryScheduleSegmentation(
          orientedRgb: rgb,
          width: 1,
          height: 1,
          generation: 8,
        ),
        SegmentationScheduleResult.accepted,
      );
      rgb[0] = 0;
      await _flush();
      expect(segmentation.lastRgb, [255, 1, 2]);
      expect(
        _submitSegmentation(coordinator, 8),
        SegmentationScheduleResult.throttled,
      );
      now += 2000000;
      expect(
        _submitSegmentation(coordinator, 8),
        SegmentationScheduleResult.accepted,
      );
      await _flush();
      expect(segmentation.analyzeCount, 2);
      await coordinator.close();
    },
  );

  test('SegFormer descarta si está ocupado y no crea cola', () async {
    var now = 0;
    final completer = Completer<SegmentationObservation>();
    final segmentation = _FakeSegmentationAnalyzer(completer: completer);
    final coordinator = AnalysisCoordinator(
      depthAnalyzer: _FakeDepthAnalyzer(),
      segmentationAnalyzer: segmentation,
      segmentationInterval: Duration.zero,
      segmentationStagger: Duration.zero,
      nowMicros: () => now,
    );
    coordinator.startGeneration(9);
    await _flush();
    expect(
      _submitSegmentation(coordinator, 9),
      SegmentationScheduleResult.accepted,
    );
    await _flush();
    now++;
    expect(
      _submitSegmentation(coordinator, 9),
      SegmentationScheduleResult.busy,
    );
    expect(segmentation.analyzeCount, 1);
    completer.complete(_segmentationObservation(9));
    await _flush();
    await coordinator.close();
  });

  test('resultado SegFormer tardío se ignora y error queda aislado', () async {
    final completer = Completer<SegmentationObservation>();
    final segmentation = _FakeSegmentationAnalyzer(completer: completer);
    final depth = _FakeDepthAnalyzer();
    final coordinator = AnalysisCoordinator(
      depthAnalyzer: depth,
      segmentationAnalyzer: segmentation,
      segmentationInterval: Duration.zero,
      segmentationStagger: Duration.zero,
    );
    coordinator.startGeneration(10);
    await _flush();
    expect(
      _submitSegmentation(coordinator, 10),
      SegmentationScheduleResult.accepted,
    );
    await _flush();
    coordinator.suspendGeneration(11);
    completer.complete(_segmentationObservation(10));
    await _flush();
    expect(coordinator.latestSegmentation, isNull);
    expect(depth.analyzeCount, 0);
    await coordinator.close();

    final failing = AnalysisCoordinator(
      depthAnalyzer: depth,
      segmentationAnalyzer: _FakeSegmentationAnalyzer(
        analyzeError: StateError('segmentation failure'),
      ),
      segmentationInterval: Duration.zero,
      segmentationStagger: Duration.zero,
    );
    failing.startGeneration(12);
    await _flush();
    expect(
      _submitSegmentation(failing, 12),
      SegmentationScheduleResult.accepted,
    );
    await _flush();
    expect(failing.segmentationAvailable, isFalse);
    expect(failing.segmentationError, contains('segmentation failure'));
    expect(failing.depthAvailable, isTrue);
    await failing.close();
  });
}

SegmentationScheduleResult _submitSegmentation(
  AnalysisCoordinator coordinator,
  int generation,
) => coordinator.tryScheduleSegmentation(
  orientedRgb: Uint8List.fromList([1, 2, 3]),
  width: 1,
  height: 1,
  generation: generation,
);

DepthScheduleResult _submit(AnalysisCoordinator coordinator, int generation) {
  return coordinator.tryScheduleDepth(
    orientedRgb: Uint8List.fromList([1, 2, 3]),
    width: 1,
    height: 1,
    generation: generation,
  );
}

Future<void> _flush() => Future<void>.delayed(Duration.zero);

DepthObservation _observation(int generation) => DepthObservation(
  timestamp: DateTime(2026),
  generation: generation,
  width: 686,
  height: 518,
  minValue: 1,
  maxValue: 2,
  meanValue: 1.5,
  robustLow: 1,
  robustHigh: 2,
  leftProximity: 0.2,
  frontProximity: 0.8,
  rightProximity: 0.3,
  preprocessTime: Duration.zero,
  inferenceTime: Duration.zero,
  summaryTime: Duration.zero,
  totalTime: Duration.zero,
);

class _FakeDepthAnalyzer implements DepthAnalyzer {
  _FakeDepthAnalyzer({this.completer, this.analyzeError});

  final Completer<DepthObservation>? completer;
  final Object? analyzeError;
  int analyzeCount = 0;
  int suspendCount = 0;
  int disposeCount = 0;
  Uint8List? lastRgb;

  @override
  Future<void> initialize() async {}

  @override
  Future<DepthObservation> analyze({
    required Uint8List orientedRgb,
    required int width,
    required int height,
    required int generation,
    Duration schedulerWaitTime = Duration.zero,
    Duration rgbCopyTime = Duration.zero,
  }) async {
    analyzeCount++;
    lastRgb = Uint8List.fromList(orientedRgb);
    if (analyzeError != null) throw analyzeError!;
    return completer == null ? _observation(generation) : completer!.future;
  }

  @override
  Future<void> suspend() async {
    suspendCount++;
  }

  @override
  Future<void> dispose() async {
    disposeCount++;
  }
}

SegmentationObservation _segmentationObservation(int generation) =>
    SegmentationObservation(
      timestamp: DateTime(2026),
      generation: generation,
      width: 128,
      height: 128,
      available: true,
      classes: const [],
      preprocessTime: Duration.zero,
      inferenceTime: Duration.zero,
      argmaxSummaryTime: Duration.zero,
      totalTime: Duration.zero,
    );

class _FakeSegmentationAnalyzer implements SegmentationAnalyzer {
  _FakeSegmentationAnalyzer({this.completer, this.analyzeError});

  final Completer<SegmentationObservation>? completer;
  final Object? analyzeError;
  int analyzeCount = 0;
  int suspendCount = 0;
  int disposeCount = 0;
  Uint8List? lastRgb;

  @override
  Future<void> initialize() async {}

  @override
  Future<SegmentationObservation> analyze({
    required Uint8List orientedRgb,
    required int width,
    required int height,
    required int generation,
    Duration rgbCopyTime = Duration.zero,
  }) async {
    analyzeCount++;
    lastRgb = Uint8List.fromList(orientedRgb);
    if (analyzeError != null) throw analyzeError!;
    return completer == null
        ? _segmentationObservation(generation)
        : completer!.future;
  }

  @override
  Future<void> suspend() async {
    suspendCount++;
  }

  @override
  Future<void> dispose() async {
    disposeCount++;
  }
}
