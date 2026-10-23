import 'dart:async';
import 'package:flutter/foundation.dart';

import '../../models/segmentation_observation.dart';
import 'segmentation_contract.dart';
import 'segmentation_inference_bridge.dart';
import 'segmentation_preprocessor.dart';
import 'segmentation_summary.dart';

abstract interface class SegmentationAnalyzer {
  Future<void> initialize();
  Future<SegmentationObservation> analyze({
    required Uint8List orientedRgb,
    required int width,
    required int height,
    required int generation,
    Duration rgbCopyTime = Duration.zero,
  });
  Future<void> suspend();
  Future<void> dispose();
}

class SegmentationAnalysisService implements SegmentationAnalyzer {
  SegmentationAnalysisService({SegmentationInferenceBridge? bridge})
    : _bridge = bridge ?? LiteRtSegmentationInferenceBridge();

  final SegmentationInferenceBridge _bridge;
  Future<void>? _initialization;
  Future<void>? _activeRun;
  bool _ready = false;
  bool _running = false;
  bool _closed = false;
  bool _runtimeReleased = true;

  @override
  Future<void> initialize() {
    if (_closed) return Future.error(StateError('SegFormer cerrado.'));
    if (_ready) return Future.value();
    return _initialization ??= _initializeOnce();
  }

  Future<void> _initializeOnce() async {
    _runtimeReleased = false;
    try {
      await _bridge.initializeModel();
      if (!_closed) _ready = true;
    } finally {
      _initialization = null;
    }
  }

  @override
  Future<SegmentationObservation> analyze({
    required Uint8List orientedRgb,
    required int width,
    required int height,
    required int generation,
    Duration rgbCopyTime = Duration.zero,
  }) async {
    if (_closed) throw StateError('SegFormer cerrado.');
    if (_running) throw StateError('Ya existe un análisis SegFormer activo.');
    _running = true;
    final operation = _analyze(
      orientedRgb: orientedRgb,
      width: width,
      height: height,
      generation: generation,
      rgbCopyTime: rgbCopyTime,
    );
    _activeRun = operation.then<void>((_) {}, onError: (_) {});
    try {
      return await operation;
    } finally {
      _running = false;
      _activeRun = null;
    }
  }

  Future<SegmentationObservation> _analyze({
    required Uint8List orientedRgb,
    required int width,
    required int height,
    required int generation,
    required Duration rgbCopyTime,
  }) async {
    await initialize();
    final totalWatch = Stopwatch()..start();
    final dispatchWatch = Stopwatch()..start();
    final preprocess = await compute(_prepareSegmentationInput, (
      rgb: orientedRgb,
      width: width,
      height: height,
    ));
    dispatchWatch.stop();
    final dispatchTime = Duration(
      microseconds:
          (dispatchWatch.elapsedMicroseconds - preprocess.computeMicros).clamp(
            0,
            1 << 62,
          ),
    );
    final inference = await _bridge.runInference(preprocess.input);
    final classes = buildSegmentationClassObservations(
      classIds: inference.classIds,
      totalCounts: inference.totalCounts,
      leftCounts: inference.leftCounts,
      frontCounts: inference.frontCounts,
      rightCounts: inference.rightCounts,
      pixelCount: inference.pixelCount,
    );
    totalWatch.stop();
    final observation = SegmentationObservation(
      timestamp: DateTime.now(),
      generation: generation,
      width: segmentationMapWidth,
      height: segmentationMapHeight,
      available: true,
      classes: classes,
      rgbCopyTime: rgbCopyTime,
      isolateDispatchTime: dispatchTime,
      preprocessTime: Duration(microseconds: preprocess.computeMicros),
      dartToKotlinTime: Duration(microseconds: inference.dartToKotlinMicros),
      nativeQueueWaitTime: Duration(
        microseconds: inference.nativeQueueWaitMicros,
      ),
      inputTensorWriteTime: Duration(
        microseconds: inference.inputTensorWriteMicros,
      ),
      inferenceTime: Duration(microseconds: inference.inferenceMicros),
      outputTensorReadTime: Duration(
        microseconds: inference.outputTensorReadMicros,
      ),
      kotlinToDartTime: Duration(microseconds: inference.kotlinToDartMicros),
      argmaxSummaryTime: Duration(microseconds: inference.argmaxSummaryMicros),
      bridgeRoundTripTime: Duration(
        microseconds: inference.bridgeRoundTripMicros,
      ),
      totalTime: rgbCopyTime + totalWatch.elapsed,
      labelGrid: switch (inference.labelMap) {
        final labels? => SegmentationLabelGrid(
          width: segmentationMapWidth,
          height: segmentationMapHeight,
          labels: labels,
          sourceWidth: width,
          sourceHeight: height,
        ),
        null => null,
      },
    );
    if (kDebugMode) {
      final mainClasses = observation.presentClasses.toList()
        ..sort((a, b) => b.coverage.compareTo(a.coverage));
      debugPrint(
        'NAVI-EYES.SegFormerPerf: generation=$generation '
        'rgbCopy=${_milliseconds(observation.rgbCopyTime)} '
        'isolateDispatch=${_milliseconds(observation.isolateDispatchTime)} '
        'preprocess=${_milliseconds(observation.preprocessTime)} '
        'dartToKotlin=${_milliseconds(observation.dartToKotlinTime)} '
        'nativeQueueWait=${_milliseconds(observation.nativeQueueWaitTime)} '
        'inputWrite=${_milliseconds(observation.inputTensorWriteTime)} '
        'liteRT=${_milliseconds(observation.inferenceTime)} '
        'outputRead=${_milliseconds(observation.outputTensorReadTime)} '
        'kotlinToDart=${_milliseconds(observation.kotlinToDartTime)} '
        'argmaxSummary=${_milliseconds(observation.argmaxSummaryTime)} '
        'total=${_milliseconds(observation.totalTime)} '
        'classes=${mainClasses.take(3).map((value) => '${value.name}:${(value.coverage * 100).toStringAsFixed(1)}%').join(',')}',
      );
    }
    return observation;
  }

  @override
  Future<void> suspend() async {
    _ready = false;
    final initializing = _initialization;
    if (initializing != null) await initializing.catchError((_) {});
    final active = _activeRun;
    if (active != null) await active;
    if (!_runtimeReleased) {
      await _bridge.dispose();
      _runtimeReleased = true;
    }
  }

  @override
  Future<void> dispose() async {
    if (_closed) return;
    _closed = true;
    await suspend();
  }
}

_SegmentationPreprocessResult _prepareSegmentationInput(
  ({Uint8List rgb, int width, int height}) frame,
) {
  final watch = Stopwatch()..start();
  final input = SegmentationPreprocessor().prepare(
    orientedRgb: frame.rgb,
    width: frame.width,
    height: frame.height,
  );
  watch.stop();
  return _SegmentationPreprocessResult(input, watch.elapsedMicroseconds);
}

class _SegmentationPreprocessResult {
  const _SegmentationPreprocessResult(this.input, this.computeMicros);
  final Float32List input;
  final int computeMicros;
}

String _milliseconds(Duration value) =>
    '${(value.inMicroseconds / 1000).toStringAsFixed(1)}ms';
