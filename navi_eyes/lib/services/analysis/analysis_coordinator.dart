import 'dart:async';
import 'package:flutter/foundation.dart';

import '../../models/depth_observation.dart';
import '../../models/segmentation_observation.dart';
import '../depth/depth_analysis_service.dart';
import '../segmentation/segmentation_analysis_service.dart';

const defaultDepthInterval = Duration(milliseconds: 1800);
const defaultSegmentationInterval = Duration(milliseconds: 2000);
const defaultSegmentationStagger = Duration(milliseconds: 700);

enum DepthScheduleResult { accepted, inactive, unavailable, busy, throttled }

enum SegmentationScheduleResult {
  accepted,
  inactive,
  unavailable,
  busy,
  throttled,
  staggered,
}

class AnalysisCoordinator extends ChangeNotifier {
  AnalysisCoordinator({
    DepthAnalyzer? depthAnalyzer,
    SegmentationAnalyzer? segmentationAnalyzer,
    this.depthInterval = defaultDepthInterval,
    this.segmentationInterval = defaultSegmentationInterval,
    this.segmentationStagger = defaultSegmentationStagger,
    int Function()? nowMicros,
  }) : _depthAnalyzer = depthAnalyzer ?? DepthAnalysisService(),
       _segmentationAnalyzer =
           segmentationAnalyzer ?? SegmentationAnalysisService(),
       _nowMicros = nowMicros ?? _createMonotonicClock();

  final DepthAnalyzer _depthAnalyzer;
  final SegmentationAnalyzer _segmentationAnalyzer;
  final Duration depthInterval;
  final Duration segmentationInterval;
  final Duration segmentationStagger;
  final int Function() _nowMicros;
  Future<void> _lifecycle = Future.value();
  int? _lastDepthAcceptedMicros;
  int? _lastSegmentationAcceptedMicros;
  int? _generationStartedMicros;
  int _generation = 0;
  bool _active = false;
  bool _available = false;
  bool _busy = false;
  bool _segmentationAvailable = false;
  bool _segmentationBusy = false;
  bool _closed = false;
  DepthObservation? _latestDepth;
  String? _depthError;
  SegmentationObservation? _latestSegmentation;
  String? _segmentationError;

  DepthObservation? get latestDepth => _latestDepth;
  String? get depthError => _depthError;
  bool get depthAvailable => _available;
  bool get depthBusy => _busy;
  SegmentationObservation? get latestSegmentation => _latestSegmentation;
  String? get segmentationError => _segmentationError;
  bool get segmentationAvailable => _segmentationAvailable;
  bool get segmentationBusy => _segmentationBusy;

  void startGeneration(int generation) {
    if (_closed) return;
    _generation = generation;
    _active = true;
    _available = false;
    _lastDepthAcceptedMicros = null;
    _lastSegmentationAcceptedMicros = null;
    _generationStartedMicros = _nowMicros();
    _depthError = null;
    _segmentationError = null;
    _latestSegmentation = null;
    _lifecycle = _lifecycle.then((_) => _initialize(generation));
  }

  Future<void> _initialize(int generation) async {
    try {
      await _depthAnalyzer.initialize();
      if (_active && !_closed && generation == _generation) {
        _available = true;
        notifyListeners();
      }
    } catch (error) {
      if (_active && !_closed && generation == _generation) {
        _available = false;
        _depthError = 'Depth no disponible: $error';
        notifyListeners();
      }
    }
    try {
      await _segmentationAnalyzer.initialize();
      if (_active && !_closed && generation == _generation) {
        _segmentationAvailable = true;
        notifyListeners();
      }
    } catch (error) {
      if (_active && !_closed && generation == _generation) {
        _segmentationAvailable = false;
        _segmentationError = 'SegFormer no disponible: $error';
        notifyListeners();
      }
    }
  }

  DepthScheduleResult tryScheduleDepth({
    required Uint8List orientedRgb,
    required int width,
    required int height,
    required int generation,
  }) {
    if (!_active || _closed || generation != _generation) {
      return DepthScheduleResult.inactive;
    }
    if (!_available) return DepthScheduleResult.unavailable;
    if (_busy) return DepthScheduleResult.busy;
    final now = _nowMicros();
    if (_lastDepthAcceptedMicros case final previous?
        when now - previous < depthInterval.inMicroseconds) {
      return DepthScheduleResult.throttled;
    }
    _lastDepthAcceptedMicros = now;
    _busy = true;

    // ObjectDetectionService reutiliza este buffer en el siguiente frame.
    // Solo copiamos cuando una ejecución Depth fue realmente aceptada.
    final copyWatch = Stopwatch()..start();
    final ownedRgb = Uint8List.fromList(orientedRgb);
    copyWatch.stop();
    unawaited(
      _runDepth(
        orientedRgb: ownedRgb,
        width: width,
        height: height,
        generation: generation,
        acceptedMicros: now,
        rgbCopyTime: copyWatch.elapsed,
      ),
    );
    return DepthScheduleResult.accepted;
  }

  SegmentationScheduleResult tryScheduleSegmentation({
    required Uint8List orientedRgb,
    required int width,
    required int height,
    required int generation,
  }) {
    if (!_active || _closed || generation != _generation) {
      return SegmentationScheduleResult.inactive;
    }
    if (!_segmentationAvailable) return SegmentationScheduleResult.unavailable;
    if (_segmentationBusy) return SegmentationScheduleResult.busy;
    final now = _nowMicros();
    if (_lastSegmentationAcceptedMicros case final previous?
        when now - previous < segmentationInterval.inMicroseconds) {
      return SegmentationScheduleResult.throttled;
    }
    final staggerReference =
        _lastDepthAcceptedMicros ?? _generationStartedMicros;
    if (staggerReference != null &&
        now - staggerReference < segmentationStagger.inMicroseconds) {
      return SegmentationScheduleResult.staggered;
    }
    _lastSegmentationAcceptedMicros = now;
    _segmentationBusy = true;
    final copyWatch = Stopwatch()..start();
    final ownedRgb = Uint8List.fromList(orientedRgb);
    copyWatch.stop();
    unawaited(
      _runSegmentation(
        orientedRgb: ownedRgb,
        width: width,
        height: height,
        generation: generation,
        rgbCopyTime: copyWatch.elapsed,
      ),
    );
    return SegmentationScheduleResult.accepted;
  }

  Future<void> _runSegmentation({
    required Uint8List orientedRgb,
    required int width,
    required int height,
    required int generation,
    required Duration rgbCopyTime,
  }) async {
    try {
      final observation = await _segmentationAnalyzer.analyze(
        orientedRgb: orientedRgb,
        width: width,
        height: height,
        generation: generation,
        rgbCopyTime: rgbCopyTime,
      );
      if (_active && !_closed && generation == _generation) {
        _latestSegmentation = observation;
        notifyListeners();
      } else if (kDebugMode) {
        debugPrint(
          'NAVI-EYES.SegFormer: late result ignored generation=$generation',
        );
      }
    } catch (error) {
      if (_active && !_closed && generation == _generation) {
        _segmentationAvailable = false;
        _segmentationError = 'SegFormer no disponible: $error';
        notifyListeners();
      }
    } finally {
      _segmentationBusy = false;
    }
  }

  Future<void> _runDepth({
    required Uint8List orientedRgb,
    required int width,
    required int height,
    required int generation,
    required int acceptedMicros,
    required Duration rgbCopyTime,
  }) async {
    final elapsedSinceAccepted = _nowMicros() - acceptedMicros;
    final schedulerWaitMicros =
        (elapsedSinceAccepted - rgbCopyTime.inMicroseconds).clamp(0, 1 << 62);
    try {
      final observation = await _depthAnalyzer.analyze(
        orientedRgb: orientedRgb,
        width: width,
        height: height,
        generation: generation,
        schedulerWaitTime: Duration(microseconds: schedulerWaitMicros),
        rgbCopyTime: rgbCopyTime,
      );
      if (_active && !_closed && generation == _generation) {
        _latestDepth = observation;
        notifyListeners();
      } else if (kDebugMode) {
        debugPrint(
          'NAVI-EYES.Depth: late result ignored generation=$generation',
        );
      }
    } catch (error) {
      if (_active && !_closed && generation == _generation) {
        _available = false;
        _depthError = 'Depth no disponible: $error';
        notifyListeners();
      }
    } finally {
      _busy = false;
    }
  }

  void suspendGeneration(int generation) {
    _generation = generation;
    _active = false;
    _available = false;
    _segmentationAvailable = false;
    _latestSegmentation = null;
    _lifecycle = _lifecycle.then((_) => _suspendAnalyzers());
  }

  Future<void> _suspendAnalyzers() async {
    try {
      await _depthAnalyzer.suspend();
    } catch (error) {
      if (kDebugMode) debugPrint('NAVI-EYES.Depth: suspend failed: $error');
    }
    try {
      await _segmentationAnalyzer.suspend();
    } catch (error) {
      if (kDebugMode) {
        debugPrint('NAVI-EYES.SegFormer: suspend failed: $error');
      }
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _active = false;
    _available = false;
    _segmentationAvailable = false;
    await _lifecycle;
    try {
      await _depthAnalyzer.dispose();
    } finally {
      await _segmentationAnalyzer.dispose();
    }
    super.dispose();
  }
}

int Function() _createMonotonicClock() {
  final watch = Stopwatch()..start();
  return () => watch.elapsedMicroseconds;
}
