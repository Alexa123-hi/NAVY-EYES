import 'dart:async';
import 'dart:developer' as developer;
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:ui' show Rect;

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:tflite_flutter/tflite_flutter.dart';

import '../../config/detection_config.dart';
import '../../models/detected_object.dart';
import 'detection_math.dart';

class ObjectDetectionService {
  ObjectDetectionService({
    this.confidenceThreshold = DetectionConfig.confidenceThreshold,
    this.leftBoundary = DetectionConfig.leftBoundary,
    this.rightBoundary = DetectionConfig.rightBoundary,
    this.minimumInferenceInterval = DetectionConfig.minimumInferenceInterval,
  }) : assert(confidenceThreshold >= 0 && confidenceThreshold <= 1),
       assert(leftBoundary >= 0 && leftBoundary < rightBoundary),
       assert(rightBoundary <= 1);

  final double confidenceThreshold;
  final double leftBoundary;
  final double rightBoundary;
  final Duration minimumInferenceInterval;

  Interpreter? _interpreter;
  _InferenceWorker? _inferenceWorker;
  bool _isInitializing = false;
  bool _isRunning = false;
  bool _isDisposed = false;
  bool _disposeRequested = false;
  int? _lastInferenceStartedMicros;
  int _completedInferenceCount = 0;
  final Stopwatch _monotonicClock = Stopwatch()..start();
  int? _metricsStartedMicros;
  int _lastDiagnosticLogMicros = -1000000;
  bool _captureNextInputFrame = false;
  Uint8List? _inputBuffer;

  bool get isReady => _interpreter != null && !_isDisposed;
  bool get isRunning => _isRunning;

  void requestDebugInputFrame() {
    if (kDebugMode) _captureNextInputFrame = true;
  }

  Future<void> initialize() async {
    if (isReady || _isInitializing || _isDisposed) return;
    _isInitializing = true;
    try {
      final options = InterpreterOptions()
        ..threads = DetectionConfig.interpreterThreads;
      _interpreter = await Interpreter.fromAsset(
        DetectionConfig.modelAsset,
        options: options,
      );
      final interpreter = _interpreter!;
      _inferenceWorker = await _InferenceWorker.create(
        address: interpreter.address,
      );
      final input = interpreter.getInputTensor(0);
      if (input.type != TensorType.uint8 ||
          input.shape.length != 4 ||
          input.shape[0] != 1 ||
          input.shape[1] != 320 ||
          input.shape[2] != 320 ||
          input.shape[3] != 3) {
        throw StateError(
          'EfficientDet-Lite0 requiere entrada [1, 320, 320, 3] uint8; '
          'se obtuvo ${input.shape} ${input.type}.',
        );
      }
      _inputBuffer = Uint8List(320 * 320 * 3);
      final outputTensors = interpreter.getOutputTensors();
      _metricsStartedMicros = _monotonicClock.elapsedMicroseconds;
      if (_isDisposed) {
        await _closeInterpreter();
        return;
      }
      if (kDebugMode) {
        final inputs = interpreter.getInputTensors();
        debugPrint('NAVI-EYES.Model: INPUT COUNT: ${inputs.length}');
        for (var index = 0; index < inputs.length; index++) {
          final tensor = inputs[index];
          debugPrint(
            'NAVI-EYES.Model: INPUT[$index] name=${tensor.name} shape=${tensor.shape} '
            'type=${tensor.type} scale=${tensor.params.scale} '
            'zeroPoint=${tensor.params.zeroPoint}',
          );
        }
        debugPrint('NAVI-EYES.Model: OUTPUT COUNT: ${outputTensors.length}');
        for (var index = 0; index < outputTensors.length; index++) {
          final tensor = outputTensors[index];
          debugPrint(
            'NAVI-EYES.Model: OUTPUT[$index] name=${tensor.name} shape=${tensor.shape} '
            'type=${tensor.type} scale=${tensor.params.scale} '
            'zeroPoint=${tensor.params.zeroPoint}',
          );
        }
      }
    } catch (_) {
      await _closeInterpreter();
      rethrow;
    } finally {
      _isInitializing = false;
    }
  }

  /// Devuelve null cuando el frame se descarta por backpressure o throttling.
  Future<DetectionResult?> detect(
    CameraImage image, {
    required int rotationDegrees,
  }) async {
    if (_isDisposed || _isRunning) return null;
    final startedMicros = _monotonicClock.elapsedMicroseconds;
    final previousStart = _lastInferenceStartedMicros;
    if (previousStart != null &&
        startedMicros - previousStart <
            minimumInferenceInterval.inMicroseconds) {
      return null;
    }

    if (!isReady) await initialize();
    final interpreter = _interpreter;
    if (interpreter == null || _isDisposed) return null;

    _isRunning = true;
    _lastInferenceStartedMicros = startedMicros;
    final totalWatch = Stopwatch()..start();
    try {
      final inputTensor = interpreter.getInputTensor(0);
      final inputHeight = inputTensor.shape[1];
      final inputWidth = inputTensor.shape[2];
      final preparationWatch = Stopwatch()..start();
      if (image.planes.isEmpty || image.width <= 0 || image.height <= 0) {
        throw StateError('CameraImage sin planos o dimensiones válidas.');
      }
      preparationWatch.stop();
      final preprocessing = _preprocess(
        image,
        rotationDegrees: rotationDegrees,
        targetWidth: inputWidth,
        targetHeight: inputHeight,
      );
      Uint8List? debugRgbFrame;
      if (_captureNextInputFrame && kDebugMode) {
        _captureNextInputFrame = false;
        debugRgbFrame = Uint8List.fromList(preprocessing.input);
      }

      final tensorTransferWatch = Stopwatch()..start();
      final workerResult = await _inferenceWorker!.run([preprocessing.input]);
      tensorTransferWatch.stop();
      final shouldLog = kDebugMode && _shouldLogDiagnostics();
      if (shouldLog && DetectionConfig.enableRawDetectionLogging) {
        _logRawDetections(workerResult);
      }

      final orientedWidth = rotationDegrees % 180 == 0
          ? image.width
          : image.height;
      final orientedHeight = rotationDegrees % 180 == 0
          ? image.height
          : image.width;
      final postprocessWatch = Stopwatch()..start();
      final processed = _postprocessDecoded(
        detections: workerResult.detections,
        geometry: preprocessing.geometry,
        timestamp: DateTime.now(),
      );
      postprocessWatch.stop();
      totalWatch.stop();
      _completedInferenceCount++;
      final metricsStart = _metricsStartedMicros ?? startedMicros;
      final elapsed = Duration(
        microseconds: math.max(
          0,
          _monotonicClock.elapsedMicroseconds - metricsStart,
        ),
      );
      final ips = DetectionMath.inferenceRate(
        _completedInferenceCount,
        elapsed,
      );
      final metrics = PipelineMetrics(
        framePreparation: preparationWatch.elapsed,
        yuvToRgb: preprocessing.yuv,
        rotation: preprocessing.rotation,
        resize: preprocessing.resize,
        tensorPreparation:
            preprocessing.tensor +
            Duration(
              microseconds: math.max(
                0,
                tensorTransferWatch.elapsedMicroseconds -
                    workerResult.nativeMicros -
                    workerResult.decodeMicros,
              ),
            ),
        tflite: Duration(microseconds: workerResult.nativeMicros),
        postprocess:
            Duration(microseconds: workerResult.decodeMicros) +
            postprocessWatch.elapsed,
        boundingBoxTransform: processed.boundingBoxTransform,
        total: totalWatch.elapsed,
      );

      if (shouldLog) {
        final diagnosticMessage =
            'Frame ${metrics.framePreparation.inMilliseconds} ms | '
            'YUV ${metrics.yuvToRgb.inMilliseconds} ms | '
            'Rotation ${metrics.rotation.inMilliseconds} ms | '
            'Resize ${metrics.resize.inMilliseconds} ms | '
            'Tensor ${metrics.tensorPreparation.inMilliseconds} ms | '
            'TFLite ${metrics.tflite.inMilliseconds} ms | '
            'Postprocess ${metrics.postprocess.inMilliseconds} ms | '
            'Boxes ${metrics.boundingBoxTransform.inMilliseconds} ms | '
            'Total ${metrics.total.inMilliseconds} ms | '
            '${ips.toStringAsFixed(2)} inf/s | ${processed.objects.length} objetos';
        debugPrint('NAVI-EYES.Metrics: $diagnosticMessage');
        developer.log(diagnosticMessage, name: 'NAVI-EYES.Detection');
      }
      return DetectionResult(
        objects: processed.objects,
        metrics: metrics,
        inferencesPerSecond: ips,
        frameWidth: orientedWidth,
        frameHeight: orientedHeight,
        debugRgbFrame: debugRgbFrame,
      );
    } catch (error, stackTrace) {
      if (kDebugMode) {
        debugPrint('NAVI-EYES.Detection ERROR: $error\n$stackTrace');
      }
      developer.log(
        'No se pudo procesar el frame.',
        name: 'NAVI-EYES.Detection',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    } finally {
      _isRunning = false;
      if (_disposeRequested) await _closeInterpreter();
    }
  }

  bool _shouldLogDiagnostics() {
    final now = _monotonicClock.elapsedMicroseconds;
    if (now - _lastDiagnosticLogMicros <
        DetectionConfig.diagnosticLogInterval.inMicroseconds) {
      return false;
    }
    _lastDiagnosticLogMicros = now;
    return true;
  }

  void _logRawDetections(_WorkerInferenceResult result) {
    debugPrint(
      'NAVI-EYES.Raw: anchors=${result.anchorCount}, '
      'sobreThreshold=${result.rawAboveThreshold}, '
      'despuésNMS=${result.detections.length}, '
      'scores=${result.scoresAreLogits ? 'logits+sigmoid' : 'probabilidades'}, '
      'rangoRaw=[${result.minimumRawScore.toStringAsFixed(4)}, '
      '${result.maximumRawScore.toStringAsFixed(4)}]',
    );
    for (var index = 0; index < result.topRaw.length; index++) {
      final raw = result.topRaw[index];
      final classIndex = raw[0].round();
      debugPrint(
        'NAVI-EYES.Raw #$index classIndex=$classIndex '
        'categoryId=${classIndex + 1} label=${_labelForClassIndex(classIndex)} '
        'score=${raw[1].toStringAsFixed(4)} '
        'box=${raw.sublist(2).map((v) => v.toStringAsFixed(4)).toList()}',
      );
    }
  }

  @visibleForTesting
  List<DetectedObject> postprocess({
    required Map<int, Object> outputs,
    required List<List<int>> outputShapes,
    required DateTime timestamp,
  }) => _postprocessMeasured(
    outputs: outputs,
    outputShapes: outputShapes,
    timestamp: timestamp,
  ).objects;

  ({List<DetectedObject> objects, Duration boundingBoxTransform})
  _postprocessMeasured({
    required Map<int, Object> outputs,
    required List<List<int>> outputShapes,
    required DateTime timestamp,
  }) {
    if (outputs.isEmpty) {
      return (objects: const [], boundingBoxTransform: Duration.zero);
    }
    int? boxesIndex;
    int? countIndex;
    final vectorIndices = <int>[];
    for (var index = 0; index < outputShapes.length; index++) {
      final shape = outputShapes[index];
      if (shape.isNotEmpty && shape.last == 4 && shape.length >= 2) {
        boxesIndex = index;
      } else if (shape.fold<int>(1, (a, b) => a * b) == 1) {
        countIndex = index;
      } else {
        vectorIndices.add(index);
      }
    }
    if (boxesIndex == null || vectorIndices.length < 2) {
      return (objects: const [], boundingBoxTransform: Duration.zero);
    }

    // EfficientDet Task models expose boxes, classes, scores and count. Scores
    // are identified by their [0,1] range; class ids are normally integers.
    final first = _flattenNumbers(outputs[vectorIndices[0]]!);
    final second = _flattenNumbers(outputs[vectorIndices[1]]!);
    final firstLooksLikeScores = first.any(
      (value) =>
          value > 0 && value < 1 && (value - value.round()).abs() > 0.0001,
    );
    final scores = firstLooksLikeScores ? first : second;
    final classes = firstLooksLikeScores ? second : first;
    final boxes = _flattenNumbers(outputs[boxesIndex]!);
    final reportedCount = countIndex == null
        ? scores.length
        : _flattenNumbers(outputs[countIndex]!).firstOrNull?.round() ?? 0;
    final count = math.min(
      reportedCount,
      math.min(scores.length, math.min(classes.length, boxes.length ~/ 4)),
    );
    final detections = <DetectedObject>[];
    final boxWatch = Stopwatch();
    for (var index = 0; index < count; index++) {
      final confidence = scores[index];
      if (confidence < confidenceThreshold) continue;
      final offset = index * 4;
      boxWatch.start();
      final box = DetectionMath.normalizedBox(
        top: boxes[offset],
        left: boxes[offset + 1],
        bottom: boxes[offset + 2],
        right: boxes[offset + 3],
      );
      final centerX = box.center.dx;
      final centerY = box.center.dy;
      final classId = classes[index].round();
      final horizontalPosition = DetectionMath.horizontalPosition(
        centerX,
        leftBoundary: leftBoundary,
        rightBoundary: rightBoundary,
      );
      final relativeArea = DetectionMath.relativeArea(box);
      boxWatch.stop();
      detections.add(
        DetectedObject(
          label: _labelForClassIndex(classId),
          confidence: confidence.clamp(0.0, 1.0),
          boundingBox: box,
          centerX: centerX,
          centerY: centerY,
          horizontalPosition: horizontalPosition,
          relativeArea: relativeArea,
          timestamp: timestamp,
        ),
      );
    }
    return (objects: detections, boundingBoxTransform: boxWatch.elapsed);
  }

  ({List<DetectedObject> objects, Duration boundingBoxTransform})
  _postprocessDecoded({
    required List<List<double>> detections,
    required CenterCropTransform geometry,
    required DateTime timestamp,
  }) {
    final stopwatch = Stopwatch()..start();
    final objects = <DetectedObject>[];
    for (final detection in detections) {
      final classIndex = detection[0].round();
      final confidence = detection[1];
      if (confidence < confidenceThreshold) continue;
      final tensorTop = detection[2];
      final tensorLeft = detection[3];
      final tensorBottom = detection[4];
      final tensorRight = detection[5];
      final box = geometry.tensorBoxToFrame(
        Rect.fromLTRB(tensorLeft, tensorTop, tensorRight, tensorBottom),
      );
      final centerX = box.center.dx;
      objects.add(
        DetectedObject(
          label: _labelForClassIndex(classIndex),
          confidence: confidence.clamp(0.0, 1.0),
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
        ),
      );
    }
    stopwatch.stop();
    return (objects: objects, boundingBoxTransform: stopwatch.elapsed);
  }

  ({
    Uint8List input,
    Duration yuv,
    Duration rotation,
    Duration resize,
    Duration tensor,
    CenterCropTransform geometry,
  })
  _preprocess(
    CameraImage image, {
    required int rotationDegrees,
    required int targetWidth,
    required int targetHeight,
  }) {
    final bytes = _inputBuffer!;
    final normalizedRotation = rotationDegrees % 360;
    final orientedWidth = normalizedRotation % 180 == 0
        ? image.width
        : image.height;
    final orientedHeight = normalizedRotation % 180 == 0
        ? image.height
        : image.width;
    final geometry = CenterCropTransform.fromFrame(
      orientedWidth,
      orientedHeight,
    );
    final resizeWatch = Stopwatch()..start();
    final orientedXs = Int32List(targetWidth);
    final orientedYs = Int32List(targetHeight);
    for (var x = 0; x < targetWidth; x++) {
      orientedXs[x] = geometry.cropLeft + x * geometry.cropSize ~/ targetWidth;
    }
    for (var y = 0; y < targetHeight; y++) {
      orientedYs[y] = geometry.cropTop + y * geometry.cropSize ~/ targetHeight;
    }
    resizeWatch.stop();
    final yuvWatch = Stopwatch()..start();
    final yPlane = image.planes[0];
    final hasChroma = image.planes.length >= 3;
    final uPlane = hasChroma ? image.planes[1] : null;
    final vPlane = hasChroma ? image.planes[2] : null;
    final uPixelStride = uPlane?.bytesPerPixel ?? 1;
    final vPixelStride = vPlane?.bytesPerPixel ?? 1;
    var outputOffset = 0;
    for (var y = 0; y < targetHeight; y++) {
      final orientedY = orientedYs[y];
      for (var x = 0; x < targetWidth; x++) {
        final orientedX = orientedXs[x];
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
        if (!hasChroma) {
          bytes[outputOffset++] = yValue;
          bytes[outputOffset++] = yValue;
          bytes[outputOffset++] = yValue;
          continue;
        }
        final uIndex =
            (sourceY >> 1) * uPlane!.bytesPerRow +
            (sourceX >> 1) * uPixelStride;
        final vIndex =
            (sourceY >> 1) * vPlane!.bytesPerRow +
            (sourceX >> 1) * vPixelStride;
        final c = math.max(0, yValue - 16);
        final d = uPlane.bytes[uIndex.clamp(0, uPlane.bytes.length - 1)] - 128;
        final e = vPlane.bytes[vIndex.clamp(0, vPlane.bytes.length - 1)] - 128;
        bytes[outputOffset++] = ((298 * c + 409 * e + 128) >> 8).clamp(0, 255);
        bytes[outputOffset++] = ((298 * c - 100 * d - 208 * e + 128) >> 8)
            .clamp(0, 255);
        bytes[outputOffset++] = ((298 * c + 516 * d + 128) >> 8).clamp(0, 255);
      }
    }
    yuvWatch.stop();
    final tensorWatch = Stopwatch()..start();
    // Uint8List plano: tflite_flutter lo copia directamente sin crear una
    // jerarquía List [1][320][320][3] en cada frame.
    tensorWatch.stop();
    return (
      input: bytes,
      yuv: yuvWatch.elapsed,
      // No se rota un bitmap completo: la orientación se fusiona con el
      // muestreo YUV, por lo que no existe una etapa de rotación separada.
      rotation: Duration.zero,
      resize: resizeWatch.elapsed,
      tensor: tensorWatch.elapsed,
      geometry: geometry,
    );
  }

  List<double> _flattenNumbers(Object value) {
    final result = <double>[];
    void flatten(Object? item) {
      if (item is num) {
        result.add(item.toDouble());
      } else if (item is Iterable) {
        for (final child in item) {
          flatten(child);
        }
      }
    }

    flatten(value);
    return result;
  }

  void dispose() {
    _isDisposed = true;
    _disposeRequested = true;
    if (!_isRunning) unawaited(_closeInterpreter());
  }

  Future<void> _closeInterpreter() async {
    _inferenceWorker?.close();
    _inferenceWorker = null;
    _interpreter?.close();
    _interpreter = null;
    _inputBuffer = null;
  }
}

class _InferenceWorker {
  _InferenceWorker._(this._isolate, this._sendPort, this._receivePort);

  final Isolate _isolate;
  final SendPort _sendPort;
  final ReceivePort _receivePort;
  int _requestId = 0;

  static Future<_InferenceWorker> create({required int address}) async {
    final receivePort = ReceivePort();
    final isolate = await Isolate.spawn(_inferenceMain, (
      receivePort.sendPort,
      address,
    ), debugName: 'NAVI-EYES.EfficientDet');
    final sendPort = await receivePort.first as SendPort;
    return _InferenceWorker._(isolate, sendPort, receivePort);
  }

  Future<_WorkerInferenceResult> run(List<Object> inputs) async {
    final response = ReceivePort();
    final id = ++_requestId;
    _sendPort.send((id, inputs, response.sendPort));
    final result =
        await response.first.timeout(const Duration(seconds: 15))
            as List<Object?>;
    response.close();
    if (result[0] != id) throw StateError('Respuesta de inferencia inválida.');
    if (result[7] case final String error) throw StateError(error);
    return _WorkerInferenceResult(
      nativeMicros: result[1]! as int,
      decodeMicros: result[2]! as int,
      anchorCount: result[3]! as int,
      rawAboveThreshold: result[4]! as int,
      detections: (result[5]! as List).cast<List<double>>(),
      topRaw: (result[6]! as List).cast<List<double>>(),
      scoresAreLogits: result[8]! as bool,
      minimumRawScore: result[9]! as double,
      maximumRawScore: result[10]! as double,
    );
  }

  void close() {
    _receivePort.close();
    _isolate.kill(priority: Isolate.immediate);
  }
}

void _inferenceMain((SendPort, int) bootstrap) {
  final commands = ReceivePort();
  bootstrap.$1.send(commands.sendPort);
  final interpreter = Interpreter.fromAddress(bootstrap.$2, allocated: true);
  final anchors = _generateEfficientDetLite0Anchors();
  commands.listen((message) {
    final command = message as (int, List<Object>, SendPort);
    try {
      final input = command.$2.single as Uint8List;
      final tensor = interpreter.getInputTensor(0);
      if (input.lengthInBytes != tensor.numBytes()) {
        throw StateError(
          'Tensor input: ${input.lengthInBytes} bytes; esperado: ${tensor.numBytes()}.',
        );
      }
      tensor.data = input;
      final stopwatch = Stopwatch()..start();
      interpreter.invoke();
      stopwatch.stop();
      final decodeWatch = Stopwatch()..start();
      final decoded = _decodeEfficientDetOutputs(
        interpreter.getOutputTensors(),
        anchors,
      );
      decodeWatch.stop();
      command.$3.send(<Object?>[
        command.$1,
        stopwatch.elapsedMicroseconds,
        decodeWatch.elapsedMicroseconds,
        anchors.length ~/ 4,
        decoded.rawAboveThreshold,
        decoded.detections,
        decoded.topRaw,
        null,
        decoded.scoresAreLogits,
        decoded.minimumRawScore,
        decoded.maximumRawScore,
      ]);
    } catch (error, stackTrace) {
      command.$3.send(<Object?>[
        command.$1,
        0,
        0,
        0,
        0,
        <List<double>>[],
        <List<double>>[],
        '$error\n$stackTrace',
        false,
        0.0,
        0.0,
      ]);
    }
  });
}

class _WorkerInferenceResult {
  const _WorkerInferenceResult({
    required this.nativeMicros,
    required this.decodeMicros,
    required this.anchorCount,
    required this.rawAboveThreshold,
    required this.detections,
    required this.topRaw,
    required this.scoresAreLogits,
    required this.minimumRawScore,
    required this.maximumRawScore,
  });

  final int nativeMicros;
  final int decodeMicros;
  final int anchorCount;
  final int rawAboveThreshold;
  final List<List<double>> detections;
  final List<List<double>> topRaw;
  final bool scoresAreLogits;
  final double minimumRawScore;
  final double maximumRawScore;
}

Float32List _generateEfficientDetLite0Anchors() {
  const imageSize = 320.0;
  const anchorScale = 4.0;
  const ratios = <double>[1.0, 2.0, 0.5];
  final values = Float32List(19206 * 4);
  var offset = 0;
  for (var level = 3; level <= 7; level++) {
    final stride = 1 << level;
    final featureSize = (imageSize / stride).ceil();
    for (var y = 0; y < featureSize; y++) {
      for (var x = 0; x < featureSize; x++) {
        for (var scaleIndex = 0; scaleIndex < 3; scaleIndex++) {
          final scale = math.pow(2, scaleIndex / 3).toDouble();
          for (final ratio in ratios) {
            final ratioRoot = math.sqrt(ratio);
            final base = anchorScale * stride * scale;
            values[offset++] = (y + 0.5) * stride;
            values[offset++] = (x + 0.5) * stride;
            values[offset++] = base / ratioRoot;
            values[offset++] = base * ratioRoot;
          }
        }
      }
    }
  }
  if (offset != values.length) {
    throw StateError('Cantidad de anchors inválida: ${offset ~/ 4}.');
  }
  return values;
}

({
  int rawAboveThreshold,
  List<List<double>> detections,
  List<List<double>> topRaw,
  bool scoresAreLogits,
  double minimumRawScore,
  double maximumRawScore,
})
_decodeEfficientDetOutputs(List<Tensor> tensors, Float32List anchors) {
  final roles = efficientDetRawOutputRoles(
    tensors.map((tensor) => tensor.shape).toList(growable: false),
  );
  final classTensor = tensors[roles.classesIndex];
  final boxTensor = tensors[roles.boxesIndex];
  final classBytes = classTensor.data;
  final boxBytes = boxTensor.data;
  final classes = Float32List.view(
    classBytes.buffer,
    classBytes.offsetInBytes,
    classBytes.lengthInBytes ~/ Float32List.bytesPerElement,
  );
  final boxes = Float32List.view(
    boxBytes.buffer,
    boxBytes.offsetInBytes,
    boxBytes.lengthInBytes ~/ Float32List.bytesPerElement,
  );
  final anchorCount = anchors.length ~/ 4;
  final candidates = <List<double>>[];
  final topRaw = <List<double>>[];
  var minimumRawScore = double.infinity;
  var maximumRawScore = double.negativeInfinity;
  for (final value in classes) {
    if (value < minimumRawScore) minimumRawScore = value;
    if (value > maximumRawScore) maximumRawScore = value;
  }
  // Some EfficientDet exports expose logits while others include the sigmoid
  // activation. Applying sigmoid twice turns a background value of zero into
  // 0.5 and incorrectly promotes practically every anchor.
  final scoresAreLogits = minimumRawScore < 0 || maximumRawScore > 1;
  var rawAboveThreshold = 0;
  for (var anchorIndex = 0; anchorIndex < anchorCount; anchorIndex++) {
    final classOffset = anchorIndex * 90;
    var bestClass = 0;
    var bestLogit = classes[classOffset];
    for (var classIndex = 1; classIndex < 90; classIndex++) {
      final logit = classes[classOffset + classIndex];
      if (logit > bestLogit) {
        bestLogit = logit;
        bestClass = classIndex;
      }
    }
    final score = scoresAreLogits ? 1 / (1 + math.exp(-bestLogit)) : bestLogit;
    if (score >= DetectionConfig.confidenceThreshold) rawAboveThreshold++;
    final couldEnterTop =
        topRaw.length < DetectionConfig.rawDetectionsToLog ||
        score > topRaw.last[1];
    if (score < DetectionConfig.confidenceThreshold && !couldEnterTop) continue;
    final decoded = _decodeBox(anchorIndex, bestClass, score, boxes, anchors);
    if (score >= DetectionConfig.confidenceThreshold) candidates.add(decoded);
    if (couldEnterTop) {
      topRaw.add(decoded);
      topRaw.sort((a, b) => b[1].compareTo(a[1]));
      if (topRaw.length > DetectionConfig.rawDetectionsToLog) {
        topRaw.removeLast();
      }
    }
  }
  candidates.sort((a, b) => b[1].compareTo(a[1]));
  final selected = <List<double>>[];
  for (final candidate in candidates.take(1000)) {
    var suppressed = false;
    for (final accepted in selected) {
      if (candidate[0] == accepted[0] &&
          _intersectionOverUnion(candidate, accepted) > 0.5) {
        suppressed = true;
        break;
      }
    }
    if (!suppressed) selected.add(candidate);
    if (selected.length == 25) break;
  }
  return (
    rawAboveThreshold: rawAboveThreshold,
    detections: selected,
    topRaw: topRaw,
    scoresAreLogits: scoresAreLogits,
    minimumRawScore: minimumRawScore,
    maximumRawScore: maximumRawScore,
  );
}

@visibleForTesting
({int classesIndex, int boxesIndex}) efficientDetRawOutputRoles(
  List<List<int>> shapes,
) {
  final classesIndex = shapes.indexWhere(
    (shape) => shape.length == 3 && shape[1] == 19206 && shape[2] == 90,
  );
  final boxesIndex = shapes.indexWhere(
    (shape) => shape.length == 3 && shape[1] == 19206 && shape[2] == 4,
  );
  if (classesIndex < 0 || boxesIndex < 0) {
    throw StateError('Contrato RAW de EfficientDet no reconocido: $shapes');
  }
  return (classesIndex: classesIndex, boxesIndex: boxesIndex);
}

@visibleForTesting
int get efficientDetLite0AnchorCount =>
    _generateEfficientDetLite0Anchors().length ~/ 4;

List<double> _decodeBox(
  int anchorIndex,
  int classIndex,
  double score,
  Float32List boxes,
  Float32List anchors,
) {
  const imageSize = 320.0;
  final boxOffset = anchorIndex * 4;
  final anchorOffset = anchorIndex * 4;
  final centerY =
      (boxes[boxOffset] / 10.0) * anchors[anchorOffset + 2] +
      anchors[anchorOffset];
  final centerX =
      (boxes[boxOffset + 1] / 10.0) * anchors[anchorOffset + 3] +
      anchors[anchorOffset + 1];
  final height =
      math.exp((boxes[boxOffset + 2] / 5.0).clamp(-10.0, 10.0)) *
      anchors[anchorOffset + 2];
  final width =
      math.exp((boxes[boxOffset + 3] / 5.0).clamp(-10.0, 10.0)) *
      anchors[anchorOffset + 3];
  return <double>[
    classIndex.toDouble(),
    score,
    ((centerY - height / 2) / imageSize).clamp(0.0, 1.0),
    ((centerX - width / 2) / imageSize).clamp(0.0, 1.0),
    ((centerY + height / 2) / imageSize).clamp(0.0, 1.0),
    ((centerX + width / 2) / imageSize).clamp(0.0, 1.0),
  ];
}

double _intersectionOverUnion(List<double> a, List<double> b) {
  final top = math.max(a[2], b[2]);
  final left = math.max(a[3], b[3]);
  final bottom = math.min(a[4], b[4]);
  final right = math.min(a[5], b[5]);
  final intersection =
      math.max(0.0, bottom - top) * math.max(0.0, right - left);
  final areaA = math.max(0.0, a[4] - a[2]) * math.max(0.0, a[5] - a[3]);
  final areaB = math.max(0.0, b[4] - b[2]) * math.max(0.0, b[5] - b[3]);
  final union = areaA + areaB - intersection;
  return union <= 0 ? 0 : intersection / union;
}

extension _FirstOrNull<T> on List<T> {
  T? get firstOrNull => isEmpty ? null : first;
}

String _labelForClassIndex(int classIndex) {
  final categoryId = classIndex + 1;
  return cocoCategoryLabels[categoryId] ?? 'COCO $categoryId';
}

@visibleForTesting
String cocoLabelForClassIndex(int classIndex) =>
    _labelForClassIndex(classIndex);

const cocoCategoryLabels = <int, String>{
  1: 'person',
  2: 'bicycle',
  3: 'car',
  4: 'motorcycle',
  5: 'airplane',
  6: 'bus',
  7: 'train',
  8: 'truck',
  9: 'boat',
  10: 'traffic light',
  11: 'fire hydrant',
  13: 'stop sign',
  14: 'parking meter',
  15: 'bench',
  16: 'bird',
  17: 'cat',
  18: 'dog',
  19: 'horse',
  20: 'sheep',
  21: 'cow',
  22: 'elephant',
  23: 'bear',
  24: 'zebra',
  25: 'giraffe',
  27: 'backpack',
  28: 'umbrella',
  31: 'handbag',
  32: 'tie',
  33: 'suitcase',
  34: 'frisbee',
  35: 'skis',
  36: 'snowboard',
  37: 'sports ball',
  38: 'kite',
  39: 'baseball bat',
  40: 'baseball glove',
  41: 'skateboard',
  42: 'surfboard',
  43: 'tennis racket',
  44: 'bottle',
  46: 'wine glass',
  47: 'cup',
  48: 'fork',
  49: 'knife',
  50: 'spoon',
  51: 'bowl',
  52: 'banana',
  53: 'apple',
  54: 'sandwich',
  55: 'orange',
  56: 'broccoli',
  57: 'carrot',
  58: 'hot dog',
  59: 'pizza',
  60: 'donut',
  61: 'cake',
  62: 'chair',
  63: 'couch',
  64: 'potted plant',
  65: 'bed',
  67: 'dining table',
  70: 'toilet',
  72: 'tv',
  73: 'laptop',
  74: 'mouse',
  75: 'remote',
  76: 'keyboard',
  77: 'cell phone',
  78: 'microwave',
  79: 'oven',
  80: 'toaster',
  81: 'sink',
  82: 'refrigerator',
  84: 'book',
  85: 'clock',
  86: 'vase',
  87: 'scissors',
  88: 'teddy bear',
  89: 'hair drier',
  90: 'toothbrush',
};

const cocoLabels = <String>[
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
