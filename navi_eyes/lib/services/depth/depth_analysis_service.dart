import 'dart:async';
import 'package:flutter/foundation.dart';

import '../../models/depth_observation.dart';
import 'depth_grid.dart';
import 'depth_inference_bridge.dart';
import 'depth_preprocessor.dart';
import 'depth_summary.dart';

abstract interface class DepthAnalyzer {
  Future<void> initialize();

  Future<DepthObservation> analyze({
    required Uint8List orientedRgb,
    required int width,
    required int height,
    required int generation,
    Duration schedulerWaitTime = Duration.zero,
    Duration rgbCopyTime = Duration.zero,
  });

  Future<void> suspend();
  Future<void> dispose();
}

class DepthAnalysisService implements DepthAnalyzer {
  DepthAnalysisService({DepthInferenceBridge? bridge})
    : _bridge = bridge ?? LiteRtDepthInferenceBridge();

  final DepthInferenceBridge _bridge;
  Future<void>? _initialization;
  Future<void>? _activeRun;
  bool _ready = false;
  bool _running = false;
  bool _closed = false;
  bool _runtimeReleased = true;

  @override
  Future<void> initialize() {
    if (_closed) {
      return Future.error(StateError('DepthAnalysisService cerrado.'));
    }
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
  Future<DepthObservation> analyze({
    required Uint8List orientedRgb,
    required int width,
    required int height,
    required int generation,
    Duration schedulerWaitTime = Duration.zero,
    Duration rgbCopyTime = Duration.zero,
  }) async {
    if (_closed) throw StateError('DepthAnalysisService cerrado.');
    if (_running) throw StateError('Ya existe un análisis Depth activo.');
    _running = true;
    final operation = _analyze(
      orientedRgb: orientedRgb,
      width: width,
      height: height,
      generation: generation,
      schedulerWaitTime: schedulerWaitTime,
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

  Future<DepthObservation> _analyze({
    required Uint8List orientedRgb,
    required int width,
    required int height,
    required int generation,
    required Duration schedulerWaitTime,
    required Duration rgbCopyTime,
  }) async {
    await initialize();
    final totalWatch = Stopwatch()..start();
    final preprocessDispatchWatch = Stopwatch()..start();
    final preprocess = await compute(_prepareDepthInput, (
      rgb: orientedRgb,
      width: width,
      height: height,
    ));
    preprocessDispatchWatch.stop();
    final isolateDispatchTime = Duration(
      microseconds:
          (preprocessDispatchWatch.elapsedMicroseconds -
                  preprocess.computeMicros)
              .clamp(0, 1 << 62),
    );
    final inference = await _bridge.runInference(preprocess.input);
    final summaryDispatchWatch = Stopwatch()..start();
    final summaryWork = await compute(_summarizeDepthOutput, (
      values: inference.output,
      width: depthInputWidth,
      height: depthInputHeight,
    ));
    summaryDispatchWatch.stop();
    final summaryDispatchTime = Duration(
      microseconds:
          (summaryDispatchWatch.elapsedMicroseconds - summaryWork.computeMicros)
              .clamp(0, 1 << 62),
    );
    totalWatch.stop();
    final summary = summaryWork.summary;
    final totalTime = schedulerWaitTime + rgbCopyTime + totalWatch.elapsed;
    final observation = DepthObservation(
      timestamp: DateTime.now(),
      generation: generation,
      width: depthInputWidth,
      height: depthInputHeight,
      minValue: summary.minimum,
      maxValue: summary.maximum,
      meanValue: summary.mean,
      robustLow: summary.robustLow,
      robustHigh: summary.robustHigh,
      leftProximity: summary.left,
      frontProximity: summary.front,
      rightProximity: summary.right,
      preprocessTime: Duration(microseconds: preprocess.computeMicros),
      inferenceTime: Duration(microseconds: inference.inferenceMicros),
      summaryTime: Duration(microseconds: summaryWork.computeMicros),
      totalTime: totalTime,
      schedulerWaitTime: schedulerWaitTime,
      rgbCopyTime: rgbCopyTime,
      isolateDispatchTime: isolateDispatchTime,
      dartToKotlinTime: Duration(microseconds: inference.dartToKotlinMicros),
      nativeQueueWaitTime: Duration(
        microseconds: inference.nativeQueueWaitMicros,
      ),
      inputTensorWriteTime: Duration(
        microseconds: inference.inputTensorWriteMicros,
      ),
      kotlinToDartTime: Duration(microseconds: inference.kotlinToDartMicros),
      outputTensorReadTime: Duration(
        microseconds: inference.outputTensorReadMicros,
      ),
      summaryDispatchTime: summaryDispatchTime,
      bridgeRoundTripTime: Duration(
        microseconds: inference.bridgeRoundTripMicros,
      ),
      dartInputValidationTime: Duration(
        microseconds: inference.dartInputValidationMicros,
      ),
      nativeOutputValidationTime: Duration(
        microseconds: inference.nativeOutputValidationMicros,
      ),
      dartOutputValidationTime: Duration(
        microseconds: inference.dartOutputValidationMicros,
      ),
      grid: DepthGrid(
        width: summaryWork.gridWidth,
        height: summaryWork.gridHeight,
        values: summaryWork.grid,
        sourceWidth: width,
        sourceHeight: height,
      ),
    );
    if (kDebugMode) {
      debugPrint(
        'NAVI-EYES.DepthPerf: generation=$generation '
        'schedulerWait=${_milliseconds(observation.schedulerWaitTime)} '
        'rgbCopy=${_milliseconds(observation.rgbCopyTime)} '
        'isolateDispatch=${_milliseconds(observation.isolateDispatchTime)} '
        'preprocess=${_milliseconds(observation.preprocessTime)} '
        'dartInputCheck=${_milliseconds(observation.dartInputValidationTime)} '
        'dartToKotlin=${_milliseconds(observation.dartToKotlinTime)} '
        'nativeQueueWait=${_milliseconds(observation.nativeQueueWaitTime)} '
        'inputWrite=${_milliseconds(observation.inputTensorWriteTime)} '
        'liteRT=${_milliseconds(observation.inferenceTime)} '
        'outputRead=${_milliseconds(observation.outputTensorReadTime)} '
        'nativeOutputCheck=${_milliseconds(observation.nativeOutputValidationTime)} '
        'kotlinToDart=${_milliseconds(observation.kotlinToDartTime)} '
        'dartOutputCheck=${_milliseconds(observation.dartOutputValidationTime)} '
        'summaryDispatch=${_milliseconds(observation.summaryDispatchTime)} '
        'summary=${_milliseconds(observation.summaryTime)} '
        'total=${_milliseconds(observation.totalTime)} '
        'L=${observation.leftProximity.toStringAsFixed(3)} '
        'F=${observation.frontProximity.toStringAsFixed(3)} '
        'R=${observation.rightProximity.toStringAsFixed(3)}',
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

_DepthPreprocessWorkResult _prepareDepthInput(
  ({Uint8List rgb, int width, int height}) frame,
) {
  final watch = Stopwatch()..start();
  final input = DepthPreprocessor().prepare(
    orientedRgb: frame.rgb,
    width: frame.width,
    height: frame.height,
  );
  watch.stop();
  return _DepthPreprocessWorkResult(input, watch.elapsedMicroseconds);
}

_DepthSummaryWorkResult _summarizeDepthOutput(
  ({Float32List values, int width, int height}) output,
) {
  final watch = Stopwatch()..start();
  // Primero el mapa reducido: el resumen reordena el buffer con quickselect.
  final grid = downsampleDepthMap(
    output.values,
    width: output.width,
    height: output.height,
  );
  final summary = summarizeRelativeDepth(
    output.values,
    width: output.width,
    height: output.height,
  );
  watch.stop();
  return _DepthSummaryWorkResult(
    summary,
    watch.elapsedMicroseconds,
    grid.values,
    grid.width,
    grid.height,
  );
}

class _DepthPreprocessWorkResult {
  const _DepthPreprocessWorkResult(this.input, this.computeMicros);

  final Float32List input;
  final int computeMicros;
}

class _DepthSummaryWorkResult {
  const _DepthSummaryWorkResult(
    this.summary,
    this.computeMicros,
    this.grid,
    this.gridWidth,
    this.gridHeight,
  );

  final DepthSummaryValues summary;
  final int computeMicros;
  final Float32List grid;
  final int gridWidth;
  final int gridHeight;
}

String _milliseconds(Duration value) =>
    '${(value.inMicroseconds / 1000).toStringAsFixed(1)}ms';
