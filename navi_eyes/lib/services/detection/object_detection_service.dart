import 'dart:async';
import 'dart:developer' as developer;
import 'dart:math' as math;
import 'dart:ui' show Rect;

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';

import '../../config/detection_config.dart';
import '../../models/color_observation.dart';
import '../../models/detected_object.dart';
import '../color/color_analyzer.dart';
import '../traffic_light/traffic_light_classifier.dart';
import 'detection_math.dart';
import 'litert_inference_bridge.dart';
import 'yolo_output_decoder.dart';

class ObjectDetectionService {
  ObjectDetectionService({
    this.confidenceThreshold = DetectionConfig.confidenceThreshold,
    this.leftBoundary = DetectionConfig.leftBoundary,
    this.rightBoundary = DetectionConfig.rightBoundary,
    this.minimumInferenceInterval = DetectionConfig.minimumInferenceInterval,
    this.onFatalError,
    YoloInferenceBridge? inferenceBridge,
    ColorAnalyzer colorAnalyzer = const ColorAnalyzer(),
    Future<TrafficLightClassifier> Function()? loadTrafficLightClassifier,
  }) : assert(confidenceThreshold >= 0 && confidenceThreshold <= 1),
       assert(leftBoundary >= 0 && leftBoundary < rightBoundary),
       assert(rightBoundary <= 1),
       _inferenceBridge = inferenceBridge ?? LiteRtInferenceBridge(),
       _colorAnalyzer = colorAnalyzer,
       _loadTrafficLightClassifier =
           loadTrafficLightClassifier ?? TrafficLightClassifier.load;

  final double confidenceThreshold;
  final double leftBoundary;
  final double rightBoundary;
  final Duration minimumInferenceInterval;
  final ValueChanged<String>? onFatalError;
  final YoloInferenceBridge _inferenceBridge;
  final ColorAnalyzer _colorAnalyzer;
  final Future<TrafficLightClassifier> Function() _loadTrafficLightClassifier;

  /// Red de semáforos; si no carga, los semáforos se detectan sin color.
  TrafficLightClassifier? _trafficLightClassifier;
  bool _modelReady = false;

  /// Cuenta las inferencias: el zoom de semáforos corre una de cada
  /// [DetectionConfig.trafficLightZoomEvery].
  int _inferenceTurn = 0;
  bool _isInitializing = false;
  bool _isRunning = false;
  bool _isDisposed = false;
  bool _disposeRequested = false;
  int? _lastInferenceStartedMicros;
  int _completedInferenceCount = 0;
  final Stopwatch _clock = Stopwatch()..start();
  int? _metricsStartedMicros;
  int _lastDiagnosticLogMicros = -1000000;
  int _lastBoxTraceMicros = -2000000;
  int _lastColorLogMicros = -2000000;
  bool _captureNextInputFrame = false;
  Float32List? _inputBuffer;
  Uint8List? _orientedRgbBuffer;
  String? _fatalError;

  bool get isReady => _modelReady && !_isDisposed;
  bool get isRunning => _isRunning;
  String? get fatalError => _fatalError;

  void requestDebugInputFrame() {
    if (kDebugMode) _captureNextInputFrame = true;
  }

  Future<void> initialize() async {
    if (isReady || _isInitializing || _isDisposed) return;
    _isInitializing = true;
    try {
      await _inferenceBridge.initializeModel();
      try {
        _trafficLightClassifier ??= await _loadTrafficLightClassifier();
      } catch (error, stackTrace) {
        developer.log(
          'No se pudo cargar la red de semáforos; se sigue sin color.',
          name: 'NAVI-EYES.TrafficLight',
          error: error,
          stackTrace: stackTrace,
        );
      }
      _modelReady = true;
      _inputBuffer = Float32List(
        DetectionConfig.inputSize * DetectionConfig.inputSize * 3,
      );
      _metricsStartedMicros = _clock.elapsedMicroseconds;
      if (_isDisposed) await _closeRuntime();
      if (kDebugMode) {
        debugPrint(
          'NAVI-EYES.YOLO26n: inputs=1 input=[1, 3, 640, 640] float32 '
          'outputs=1 output=[1, 84, 8400] float32 '
          'signature=serving_default(args_0 -> output_0)',
        );
      }
    } catch (_) {
      await _closeRuntime();
      rethrow;
    } finally {
      _isInitializing = false;
    }
  }

  Future<DetectionResult?> detect(
    CameraImage image, {
    required int rotationDegrees,
    void Function(String event)? onTraceEvent,
  }) async {
    // Optional research metadata must never change the perception outcome.
    void trace(String event) {
      try {
        onTraceEvent?.call(event);
      } catch (_) {
        /* observational only */
      }
    }

    if (_isDisposed || _isRunning || _fatalError != null) {
      trace(
        _isDisposed
            ? 'inactive'
            : _isRunning
            ? 'busy'
            : 'fatal_error',
      );
      return null;
    }
    final startedMicros = _clock.elapsedMicroseconds;
    final previousStart = _lastInferenceStartedMicros;
    if (previousStart != null &&
        startedMicros - previousStart <
            minimumInferenceInterval.inMicroseconds) {
      trace('throttled');
      return null;
    }
    if (!isReady) {
      try {
        await initialize();
      } catch (_) {
        trace('initialization_failed');
        rethrow;
      }
    }
    if (!isReady) {
      trace('unavailable');
      return null;
    }
    _isRunning = true;
    trace('started');
    _lastInferenceStartedMicros = startedMicros;
    var zoomStarted = false;
    final totalWatch = Stopwatch()..start();
    try {
      if (image.planes.isEmpty || image.width <= 0 || image.height <= 0) {
        throw StateError('CameraImage sin planos o dimensiones válidas.');
      }
      final preprocessing = _preprocess(
        image,
        rotationDegrees: rotationDegrees,
      );
      Uint8List? debugFrame;
      if (_captureNextInputFrame && kDebugMode) {
        _captureNextInputFrame = false;
        debugFrame = _nchwToRgb(preprocessing.input);
      }
      final inferenceResult = await _inferenceBridge.runInference(
        preprocessing.input,
      );
      final decodeWatch = Stopwatch()..start();
      final detections = YoloOutputDecoder.decode(
        inferenceResult.output,
        classCount: DetectionConfig.classCount,
        candidateCount: DetectionConfig.candidateCount,
        confidenceThreshold: DetectionConfig.confidenceThreshold,
        iouThreshold: DetectionConfig.iouThreshold,
        maximumDetections: DetectionConfig.maximumDetections,
        labels: yoloCocoLabels,
        inputWidth: DetectionConfig.inputSize.toDouble(),
        inputHeight: DetectionConfig.inputSize.toDouble(),
        classConfidenceThresholds: const {
          DetectionConfig.trafficLightClassIndex:
              DetectionConfig.trafficLightConfidenceThreshold,
        },
      );
      decodeWatch.stop();
      final boundingBoxWatch = Stopwatch()..start();
      final timestamp = DateTime.now();
      var geometryObjects = _toDetectedObjects(
        detections,
        preprocessing.geometry,
        timestamp,
      );
      boundingBoxWatch.stop();
      // Los semáforos lejanos que encontró el zoom en el cuadro anterior (ya
      // clasificados con su propia imagen).
      final zoomed = _takeZoomedLights(timestamp);
      if (zoomed.isNotEmpty) {
        geometryObjects = mergeTrafficLights(geometryObjects, zoomed);
      }
      final runZoom =
          _inferenceTurn++ % DetectionConfig.trafficLightZoomEvery == 0;
      final colorWatch = Stopwatch()..start();
      final objects = associateColorsWithDetections(
        objects: geometryObjects,
        orientedRgb: preprocessing.orientedRgb,
        imageWidth: preprocessing.geometry.frameWidth,
        imageHeight: preprocessing.geometry.frameHeight,
        analyzer: _colorAnalyzer,
        trafficLightClassifier: _trafficLightClassifier,
      );
      colorWatch.stop();
      _maybeLogColors(objects);
      totalWatch.stop();
      _completedInferenceCount++;
      final metricsStart = _metricsStartedMicros ?? startedMicros;
      final elapsed = Duration(
        microseconds: math.max(0, _clock.elapsedMicroseconds - metricsStart),
      );
      final ips = DetectionMath.inferenceRate(
        _completedInferenceCount,
        elapsed,
      );
      final metrics = PipelineMetrics(
        framePreparation: Duration.zero,
        yuvToRgb: preprocessing.yuv,
        rotation: Duration.zero,
        resize: preprocessing.resize,
        tensorPreparation: Duration(
          microseconds: inferenceResult.flutterToNativeMicros,
        ),
        flutterToNative: Duration(
          microseconds: inferenceResult.flutterToNativeMicros,
        ),
        nativeToFlutter: Duration(
          microseconds: inferenceResult.nativeToFlutterMicros,
        ),
        tflite: Duration(microseconds: inferenceResult.inferenceMicros),
        postprocess:
            decodeWatch.elapsed + boundingBoxWatch.elapsed + colorWatch.elapsed,
        boundingBoxTransform: boundingBoxWatch.elapsed,
        colorAnalysis: colorWatch.elapsed,
        total: totalWatch.elapsed,
      );
      if (kDebugMode && _shouldLogDiagnostics()) {
        debugPrint(
          'NAVI-EYES.YOLO26n: LiteRT=${metrics.tflite.inMilliseconds}ms '
          'pre=${metrics.uiPreprocessing.inMilliseconds}ms '
          'Flutter->Kotlin=${metrics.flutterToNative.inMilliseconds}ms '
          'Kotlin->Flutter=${metrics.nativeToFlutter.inMilliseconds}ms '
          'post=${metrics.postprocess.inMilliseconds}ms '
          'color=${metrics.colorAnalysis.inMilliseconds}ms '
          'total=${metrics.total.inMilliseconds}ms '
          '${ips.toStringAsFixed(2)} inf/s objects=${objects.length}',
        );
      }
      final orientedWidth = rotationDegrees % 180 == 0
          ? image.width
          : image.height;
      final orientedHeight = rotationDegrees % 180 == 0
          ? image.height
          : image.width;
      // El zoom de semáforos corre después de entregar este resultado: antes
      // las cajas esperaban sus dos pasadas extra de YOLO y se dibujaban
      // casi un segundo tarde (al mover el teléfono quedaban donde estaba el
      // objeto). Mientras corre, el servicio sigue ocupado.
      if (runZoom) {
        zoomStarted = true;
        unawaited(
          _zoomInBackground(
            preprocessing.orientedRgb,
            preprocessing.geometry.frameWidth,
            preprocessing.geometry.frameHeight,
            timestamp,
          ),
        );
      }
      return DetectionResult(
        objects: objects,
        metrics: metrics,
        inferencesPerSecond: ips,
        frameWidth: orientedWidth,
        frameHeight: orientedHeight,
        debugRgbFrame: debugFrame,
        orientedRgbFrame: preprocessing.orientedRgb,
      );
    } catch (error, stackTrace) {
      trace('error');
      final failure = recordYoloInferenceFailure(_fatalError, error);
      if (failure.isFirstFailure) {
        _fatalError = failure.message;
        developer.log(
          'No se pudo procesar el frame con YOLO26n. Se detienen nuevas inferencias.',
          name: 'NAVI-EYES.Detection',
          error: error,
          stackTrace: stackTrace,
        );
        onFatalError?.call(_fatalError!);
      }
      return null;
    } finally {
      // Con el zoom en marcha, lo libera el zoom al terminar.
      if (!zoomStarted) {
        _isRunning = false;
        if (_disposeRequested) await _closeRuntime();
      }
    }
  }

  /// Semáforos del zoom esperando al siguiente resultado.
  List<DetectedObject> _zoomedLights = const [];
  DateTime? _zoomedAt;

  /// Un zoom más viejo que esto ya no describe lo que se ve.
  static const zoomedLightsMaxAge = Duration(milliseconds: 1500);

  List<DetectedObject> _takeZoomedLights(DateTime now) {
    final at = _zoomedAt;
    final lights = _zoomedLights;
    _zoomedLights = const [];
    _zoomedAt = null;
    if (at == null || now.difference(at) > zoomedLightsMaxAge) return const [];
    return lights;
  }

  /// El zoom de semáforos de un cuadro, con su color clasificado sobre ese
  /// mismo cuadro; el resultado se suma al siguiente. Si falla, solo se
  /// pierden los semáforos lejanos de ese cuadro.
  Future<void> _zoomInBackground(
    Uint8List orientedRgb,
    int frameWidth,
    int frameHeight,
    DateTime timestamp,
  ) async {
    try {
      final lights = await _zoomedTrafficLights(
        orientedRgb,
        frameWidth,
        frameHeight,
        timestamp,
      );
      if (_isDisposed || _disposeRequested) return;
      _zoomedLights = associateColorsWithDetections(
        objects: lights,
        orientedRgb: orientedRgb,
        imageWidth: frameWidth,
        imageHeight: frameHeight,
        analyzer: _colorAnalyzer,
        trafficLightClassifier: _trafficLightClassifier,
      );
      _zoomedAt = timestamp;
    } on Object catch (error) {
      developer.log(
        'Zoom de semáforos falló en este cuadro.',
        name: 'NAVI-EYES.Detection',
        error: error,
      );
    } finally {
      _isRunning = false;
      if (_disposeRequested) await _closeRuntime();
    }
  }

  /// Pasa por YOLO, ampliadas, las regiones de arriba del frame
  /// ([DetectionConfig.trafficLightZoomRegions]) y devuelve solo los
  /// semáforos, en coordenadas del frame completo. Los semáforos lejanos se ven
  /// pequeños: ampliados, YOLO encuentra muchos más.
  Future<List<DetectedObject>> _zoomedTrafficLights(
    Uint8List orientedRgb,
    int frameWidth,
    int frameHeight,
    DateTime timestamp,
  ) async {
    final input = _inputBuffer;
    if (input == null) return const [];
    final size = DetectionConfig.inputSize;
    final found = <DetectedObject>[];
    for (final region in DetectionConfig.trafficLightZoomRegions) {
      final x0 = (region[0] * frameWidth).round();
      final y0 = (region[1] * frameHeight).round();
      final w = (region[2] * frameWidth).round() - x0;
      final h = (region[3] * frameHeight).round() - y0;
      if (w < 8 || h < 8) continue;
      final geometry = LetterboxTransform.fromFrame(
        frameWidth: w,
        frameHeight: h,
        inputWidth: size,
        inputHeight: size,
      );
      fillLetterboxedInput(
        input,
        orientedRgb,
        frameWidth: frameWidth,
        regionLeft: x0,
        regionTop: y0,
        geometry: geometry,
      );
      final result = await _inferenceBridge.runInference(input);
      final detections = YoloOutputDecoder.decode(
        result.output,
        classCount: DetectionConfig.classCount,
        candidateCount: DetectionConfig.candidateCount,
        confidenceThreshold: DetectionConfig.trafficLightConfidenceThreshold,
        iouThreshold: DetectionConfig.iouThreshold,
        maximumDetections: DetectionConfig.maximumDetections,
        labels: yoloCocoLabels,
        inputWidth: size.toDouble(),
        inputHeight: size.toDouble(),
      );
      for (final detection in detections) {
        if (detection.classIndex != DetectionConfig.trafficLightClassIndex) {
          continue;
        }
        final pixels = geometry.tensorPixelBoxToFramePixels(
          Rect.fromLTRB(
            detection.left,
            detection.top,
            detection.right,
            detection.bottom,
          ),
        );
        final box = DetectionMath.normalizedBox(
          left: (x0 + pixels.left) / frameWidth,
          top: (y0 + pixels.top) / frameHeight,
          right: (x0 + pixels.right) / frameWidth,
          bottom: (y0 + pixels.bottom) / frameHeight,
        );
        if (!isValidNormalizedBoundingBox(box)) continue;
        found.add(
          DetectedObject(
            label: 'traffic light',
            confidence: detection.confidence.clamp(0.0, 1.0),
            boundingBox: box,
            centerX: box.center.dx,
            centerY: box.center.dy,
            horizontalPosition: DetectionMath.horizontalPosition(
              box.center.dx,
              leftBoundary: leftBoundary,
              rightBoundary: rightBoundary,
            ),
            relativeArea: DetectionMath.relativeArea(box),
            timestamp: timestamp,
          ),
        );
      }
    }
    return found;
  }

  bool _shouldLogDiagnostics() {
    final now = _clock.elapsedMicroseconds;
    if (now - _lastDiagnosticLogMicros <
        DetectionConfig.diagnosticLogInterval.inMicroseconds) {
      return false;
    }
    _lastDiagnosticLogMicros = now;
    return true;
  }

  List<DetectedObject> _toDetectedObjects(
    List<YoloRawDetection> detections,
    LetterboxTransform geometry,
    DateTime timestamp,
  ) {
    final objects = <DetectedObject>[];
    for (final detection in detections) {
      final object = yoloDetectionToDetectedObject(
        detection,
        geometry: geometry,
        timestamp: timestamp,
        leftBoundary: leftBoundary,
        rightBoundary: rightBoundary,
      );
      if (object == null) continue;
      objects.add(object);
      if (objects.length == 1) {
        _maybeLogBoxTrace(detection, geometry, object.boundingBox);
      }
    }
    return objects;
  }

  void _maybeLogBoxTrace(
    YoloRawDetection detection,
    LetterboxTransform geometry,
    Rect normalized,
  ) {
    if (!kDebugMode ||
        _clock.elapsedMicroseconds - _lastBoxTraceMicros < 2000000) {
      return;
    }
    _lastBoxTraceMicros = _clock.elapsedMicroseconds;
    final decoded640 = Rect.fromLTRB(
      detection.left,
      detection.top,
      detection.right,
      detection.bottom,
    );
    final framePixels = geometry.tensorPixelBoxToFramePixels(decoded640);
    debugPrint(
      'NAVI-EYES.BoxTrace: '
      'class=${yoloCocoLabelForClassIndex(detection.classIndex)} '
      'rawYOLO=(${detection.rawCenterX},${detection.rawCenterY},'
      '${detection.rawWidth},${detection.rawHeight}) '
      'decoded640=(${decoded640.left},${decoded640.top},'
      '${decoded640.right},${decoded640.bottom}) '
      'afterLetterbox=(${framePixels.left},${framePixels.top},'
      '${framePixels.right},${framePixels.bottom}) '
      'afterOrientation=(${framePixels.left},${framePixels.top},'
      '${framePixels.right},${framePixels.bottom}) '
      'normalized=(${normalized.left},${normalized.top},'
      '${normalized.right},${normalized.bottom})',
    );
  }

  void _maybeLogColors(List<DetectedObject> objects) {
    if (!kDebugMode ||
        _clock.elapsedMicroseconds - _lastColorLogMicros < 2000000) {
      return;
    }
    final colored = objects
        .where((object) => object.colorObservation != null)
        .take(3)
        .toList(growable: false);
    if (colored.isEmpty) return;
    _lastColorLogMicros = _clock.elapsedMicroseconds;
    for (final object in colored) {
      final observation = object.colorObservation!;
      final top3 = observation.topCategories
          .map(
            (entry) =>
                '${entry.color.spanishLabel}:${entry.ratio.toStringAsFixed(3)}',
          )
          .join(', ');
      debugPrint(
        'NAVI-EYES.Color: class=${object.label} '
        'winner=${observation.winner?.spanishLabel ?? 'none'} '
        'confidence=${observation.confidence.toStringAsFixed(3)} '
        'dominantRatio=${observation.dominantRatio.toStringAsFixed(3)} '
        'second=${observation.secondColor?.spanishLabel ?? 'none'} '
        'secondRatio=${observation.secondRatio.toStringAsFixed(3)} '
        'margin=${observation.dominanceMargin.toStringAsFixed(3)} '
        'validPixels=${observation.validPixelCount} '
        'sampledPixels=${observation.sampledPixelCount} '
        'ignoredPercent=${(observation.ignoredPixelRatio * 100).toStringAsFixed(1)} '
        'top3=[$top3] '
        'result=${observation.unknownReason == null ? observation.spanishLabel : 'UNKNOWN'} '
        'reason=${observation.unknownReason?.code ?? 'NONE'} '
        'bbox=${object.boundingBox}',
      );
    }
  }

  ({
    Float32List input,
    Duration yuv,
    Duration resize,
    LetterboxTransform geometry,
    Uint8List orientedRgb,
  })
  _preprocess(CameraImage image, {required int rotationDegrees}) {
    final input = _inputBuffer!;
    final size = DetectionConfig.inputSize;
    final normalizedRotation = rotationDegrees % 360;
    final orientedWidth = normalizedRotation % 180 == 0
        ? image.width
        : image.height;
    final orientedHeight = normalizedRotation % 180 == 0
        ? image.height
        : image.width;
    final geometry = LetterboxTransform.fromFrame(
      frameWidth: orientedWidth,
      frameHeight: orientedHeight,
      inputWidth: size,
      inputHeight: size,
    );
    final orientedRgbLength = orientedWidth * orientedHeight * 3;
    var orientedRgb = _orientedRgbBuffer;
    if (orientedRgb == null || orientedRgb.length != orientedRgbLength) {
      orientedRgb = Uint8List(orientedRgbLength);
      _orientedRgbBuffer = orientedRgb;
    }
    final yuvWatch = Stopwatch()..start();
    final yPlane = image.planes[0];
    final hasChroma = image.planes.length >= 3;
    final uPlane = hasChroma ? image.planes[1] : null;
    final vPlane = hasChroma ? image.planes[2] : null;
    final uPixelStride = uPlane?.bytesPerPixel ?? 1;
    final vPixelStride = vPlane?.bytesPerPixel ?? 1;
    for (var orientedY = 0; orientedY < orientedHeight; orientedY++) {
      for (var orientedX = 0; orientedX < orientedWidth; orientedX++) {
        late final int sourceX;
        late final int sourceY;
        switch (normalizedRotation) {
          case 90:
            sourceX = orientedY;
            sourceY = image.height - 1 - orientedX;
          case 180:
            sourceX = image.width - 1 - orientedX;
            sourceY = image.height - 1 - orientedY;
          case 270:
            sourceX = image.width - 1 - orientedY;
            sourceY = orientedX;
          default:
            sourceX = orientedX;
            sourceY = orientedY;
        }
        final yValue = yPlane.bytes[sourceY * yPlane.bytesPerRow + sourceX];
        var red = yValue;
        var green = yValue;
        var blue = yValue;
        if (hasChroma) {
          final uIndex =
              (sourceY >> 1) * uPlane!.bytesPerRow +
              (sourceX >> 1) * uPixelStride;
          final vIndex =
              (sourceY >> 1) * vPlane!.bytesPerRow +
              (sourceX >> 1) * vPixelStride;
          final c = math.max(0, yValue - 16);
          final d =
              uPlane.bytes[uIndex.clamp(0, uPlane.bytes.length - 1)] - 128;
          final e =
              vPlane.bytes[vIndex.clamp(0, vPlane.bytes.length - 1)] - 128;
          red = ((298 * c + 409 * e + 128) >> 8).clamp(0, 255);
          green = ((298 * c - 100 * d - 208 * e + 128) >> 8).clamp(0, 255);
          blue = ((298 * c + 516 * d + 128) >> 8).clamp(0, 255);
        }
        final rgbIndex = (orientedY * orientedWidth + orientedX) * 3;
        orientedRgb[rgbIndex] = red;
        orientedRgb[rgbIndex + 1] = green;
        orientedRgb[rgbIndex + 2] = blue;
      }
    }
    yuvWatch.stop();

    final resizeWatch = Stopwatch()..start();
    input.fillRange(0, input.length, 114 / 255);
    final planeSize = size * size;
    for (var targetY = 0; targetY < geometry.resizedHeight; targetY++) {
      final orientedY = targetY * orientedHeight ~/ geometry.resizedHeight;
      final outputY = targetY + geometry.padTop;
      for (var targetX = 0; targetX < geometry.resizedWidth; targetX++) {
        final orientedX = targetX * orientedWidth ~/ geometry.resizedWidth;
        final rgbIndex = (orientedY * orientedWidth + orientedX) * 3;
        final tensorIndex = outputY * size + targetX + geometry.padLeft;
        input[tensorIndex] = orientedRgb[rgbIndex] / 255;
        input[planeSize + tensorIndex] = orientedRgb[rgbIndex + 1] / 255;
        input[2 * planeSize + tensorIndex] = orientedRgb[rgbIndex + 2] / 255;
      }
    }
    resizeWatch.stop();
    return (
      input: input,
      yuv: yuvWatch.elapsed,
      resize: resizeWatch.elapsed,
      geometry: geometry,
      orientedRgb: orientedRgb,
    );
  }

  Uint8List _nchwToRgb(Float32List input) {
    final planeSize = DetectionConfig.inputSize * DetectionConfig.inputSize;
    final rgb = Uint8List(planeSize * 3);
    for (var pixel = 0; pixel < planeSize; pixel++) {
      rgb[pixel * 3] = (input[pixel] * 255).round().clamp(0, 255);
      rgb[pixel * 3 + 1] = (input[planeSize + pixel] * 255).round().clamp(
        0,
        255,
      );
      rgb[pixel * 3 + 2] = (input[2 * planeSize + pixel] * 255).round().clamp(
        0,
        255,
      );
    }
    return rgb;
  }

  void dispose() {
    _isDisposed = true;
    _disposeRequested = true;
    if (!_isRunning) unawaited(_closeRuntime());
  }

  Future<void> _closeRuntime() async {
    _modelReady = false;
    _inputBuffer = null;
    _orientedRgbBuffer = null;
    await _inferenceBridge.dispose();
  }
}

/// Color general de cada objeto; los semáforos no pasan por el analizador
/// general sino por la red de semáforos ([trafficLightClassifier]), que dice si
/// está en rojo, amarillo, verde o sin luz.
@visibleForTesting
List<DetectedObject> associateColorsWithDetections({
  required List<DetectedObject> objects,
  required Uint8List orientedRgb,
  required int imageWidth,
  required int imageHeight,
  ColorAnalyzer analyzer = const ColorAnalyzer(),
  TrafficLightClassifier? trafficLightClassifier,
}) {
  return objects
      .map((object) {
        final box = object.boundingBox;
        final hasUsableGeometry =
            box.left.isFinite &&
            box.top.isFinite &&
            box.right.isFinite &&
            box.bottom.isFinite &&
            box.right > box.left &&
            box.bottom > box.top &&
            box.right > 0 &&
            box.bottom > 0 &&
            box.left < 1 &&
            box.top < 1;
        if (object.label == 'traffic light') {
          // Ya clasificado con su propia imagen (el zoom del cuadro anterior).
          if (object.trafficLight != null) return object;
          if (trafficLightClassifier == null || !hasUsableGeometry) {
            return object;
          }
          return object.copyWith(
            trafficLight: trafficLightClassifier.classifyBox(
              orientedRgb: orientedRgb,
              imageWidth: imageWidth,
              imageHeight: imageHeight,
              box: box,
            ),
          );
        }
        if (!hasUsableGeometry) return object;
        final observation = analyzer.analyze(
          rgbBytes: orientedRgb,
          imageWidth: imageWidth,
          imageHeight: imageHeight,
          region: NormalizedColorRegion(
            left: box.left,
            top: box.top,
            right: box.right,
            bottom: box.bottom,
          ),
        );
        return object.copyWith(colorObservation: observation);
      })
      .toList(growable: false);
}

/// Copia al tensor de YOLO (NCHW, 0..1, relleno gris 114) una región del frame
/// RGB orientado, con letterbox, igual que el preprocesamiento del frame
/// completo.
@visibleForTesting
void fillLetterboxedInput(
  Float32List input,
  Uint8List orientedRgb, {
  required int frameWidth,
  required int regionLeft,
  required int regionTop,
  required LetterboxTransform geometry,
}) {
  final size = geometry.inputWidth;
  final planeSize = size * size;
  input.fillRange(0, input.length, 114 / 255);
  for (var targetY = 0; targetY < geometry.resizedHeight; targetY++) {
    final sourceY =
        regionTop + targetY * geometry.frameHeight ~/ geometry.resizedHeight;
    final outputY = targetY + geometry.padTop;
    for (var targetX = 0; targetX < geometry.resizedWidth; targetX++) {
      final sourceX =
          regionLeft + targetX * geometry.frameWidth ~/ geometry.resizedWidth;
      final rgbIndex = (sourceY * frameWidth + sourceX) * 3;
      final tensorIndex = outputY * size + targetX + geometry.padLeft;
      input[tensorIndex] = orientedRgb[rgbIndex] / 255;
      input[planeSize + tensorIndex] = orientedRgb[rgbIndex + 1] / 255;
      input[2 * planeSize + tensorIndex] = orientedRgb[rgbIndex + 2] / 255;
    }
  }
}

/// Suma a los objetos del frame completo los semáforos encontrados con zoom.
/// Si un semáforo ya estaba (se solapan), se queda el de mayor confianza.
///
/// El resultado nunca pasa de [maximumDetections] (el mismo límite del
/// decodificador y del contrato de fusión): antes, 25 detecciones más los
/// semáforos del zoom dejaban el frame entero INVALID para la fusión. Si
/// sobra, salen primero los objetos que no son semáforos, de menor confianza
/// (los más débiles de una escena muy cargada); los semáforos solo salen si
/// ellos mismos pasan del límite.
@visibleForTesting
List<DetectedObject> mergeTrafficLights(
  List<DetectedObject> objects,
  List<DetectedObject> zoomed, {
  int maximumDetections = DetectionConfig.maximumDetections,
}) {
  final merged = [...objects];
  for (final light in zoomed) {
    final overlapping = merged.indexWhere(
      (o) =>
          o.label == 'traffic light' &&
          _boxIou(o.boundingBox, light.boundingBox) >
              DetectionConfig.iouThreshold,
    );
    if (overlapping < 0) {
      merged.add(light);
    } else if (light.confidence > merged[overlapping].confidence) {
      merged[overlapping] = light;
    }
  }
  if (merged.length <= maximumDetections) return merged;
  // Orden de salida: primero los que no son semáforos, luego menor
  // confianza; a igual confianza, el que llegó después. El resto conserva su
  // orden original.
  final order = List<int>.generate(merged.length, (i) => i)
    ..sort((a, b) {
      final lightA = merged[a].label == 'traffic light' ? 1 : 0;
      final lightB = merged[b].label == 'traffic light' ? 1 : 0;
      if (lightA != lightB) return lightA - lightB;
      final byConfidence = merged[a].confidence.compareTo(merged[b].confidence);
      return byConfidence != 0 ? byConfidence : b - a;
    });
  final dropped = order.take(merged.length - maximumDetections).toSet();
  return [
    for (var i = 0; i < merged.length; i++)
      if (!dropped.contains(i)) merged[i],
  ];
}

double _boxIou(Rect a, Rect b) {
  final intersection = a.intersect(b);
  if (intersection.width <= 0 || intersection.height <= 0) return 0;
  final i = intersection.width * intersection.height;
  return i / (a.width * a.height + b.width * b.height - i);
}

@visibleForTesting
DetectedObject? yoloDetectionToDetectedObject(
  YoloRawDetection detection, {
  required LetterboxTransform geometry,
  required DateTime timestamp,
  double leftBoundary = DetectionConfig.leftBoundary,
  double rightBoundary = DetectionConfig.rightBoundary,
}) {
  final decoded640 = Rect.fromLTRB(
    detection.left,
    detection.top,
    detection.right,
    detection.bottom,
  );
  final box = geometry.tensorPixelBoxToFrame(decoded640);
  if (!isValidNormalizedBoundingBox(box)) {
    assert(() {
      debugPrint(
        'NAVI-EYES.BoxTrace: invalid normalized box rejected: $box '
        'decoded640=$decoded640',
      );
      return true;
    }());
    return null;
  }
  final centerX = box.center.dx;
  return DetectedObject(
    label: yoloCocoLabelForClassIndex(detection.classIndex),
    confidence: detection.confidence.clamp(0.0, 1.0),
    boundingBox: box,
    centerX: centerX,
    centerY: box.center.dy,
    horizontalPosition: DetectionMath.horizontalPosition(
      centerX,
      leftBoundary: leftBoundary,
      rightBoundary: rightBoundary,
    ),
    relativeArea: DetectionMath.relativeArea(box),
    timestamp: timestamp,
  );
}

@visibleForTesting
bool isValidNormalizedBoundingBox(Rect box) =>
    box.left.isFinite &&
    box.top.isFinite &&
    box.right.isFinite &&
    box.bottom.isFinite &&
    box.left >= 0 &&
    box.top >= 0 &&
    box.right <= 1 &&
    box.bottom <= 1 &&
    box.right > box.left &&
    box.bottom > box.top;

@visibleForTesting
({String message, bool isFirstFailure}) recordYoloInferenceFailure(
  String? currentError,
  Object error,
) => currentError == null
    ? (message: 'Falló la inferencia YOLO26n: $error', isFirstFailure: true)
    : (message: currentError, isFirstFailure: false);

@visibleForTesting
String yoloCocoLabelForClassIndex(int classIndex) =>
    classIndex >= 0 && classIndex < yoloCocoLabels.length
    ? yoloCocoLabels[classIndex]
    : 'COCO $classIndex';

const yoloCocoLabels = <String>[
  'person',
  'bicycle',
  'car',
  'motorcycle',
  'airplane',
  'bus',
  'train',
  'truck',
  'boat',
  'traffic light',
  'fire hydrant',
  'stop sign',
  'parking meter',
  'bench',
  'bird',
  'cat',
  'dog',
  'horse',
  'sheep',
  'cow',
  'elephant',
  'bear',
  'zebra',
  'giraffe',
  'backpack',
  'umbrella',
  'handbag',
  'tie',
  'suitcase',
  'frisbee',
  'skis',
  'snowboard',
  'sports ball',
  'kite',
  'baseball bat',
  'baseball glove',
  'skateboard',
  'surfboard',
  'tennis racket',
  'bottle',
  'wine glass',
  'cup',
  'fork',
  'knife',
  'spoon',
  'bowl',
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
  'chair',
  'couch',
  'potted plant',
  'bed',
  'dining table',
  'toilet',
  'tv',
  'laptop',
  'mouse',
  'remote',
  'keyboard',
  'cell phone',
  'microwave',
  'oven',
  'toaster',
  'sink',
  'refrigerator',
  'book',
  'clock',
  'vase',
  'scissors',
  'teddy bear',
  'hair drier',
  'toothbrush',
];
