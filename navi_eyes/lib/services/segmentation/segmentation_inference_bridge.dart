import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'segmentation_contract.dart';

abstract interface class SegmentationInferenceBridge {
  Future<void> initializeModel();
  Future<SegmentationInferenceResult> runInference(Float32List input);
  Future<void> dispose();
}

class SegmentationInferenceResult {
  const SegmentationInferenceResult({
    required this.classIds,
    required this.totalCounts,
    required this.leftCounts,
    required this.frontCounts,
    required this.rightCounts,
    required this.pixelCount,
    required this.inferenceMicros,
    required this.argmaxSummaryMicros,
    this.dartToKotlinMicros = 0,
    this.nativeQueueWaitMicros = 0,
    this.inputTensorWriteMicros = 0,
    this.outputTensorReadMicros = 0,
    this.kotlinToDartMicros = 0,
    this.bridgeRoundTripMicros = 0,
    this.labelMap,
  });

  final Int32List classIds;
  final Int32List totalCounts;
  final Int32List leftCounts;
  final Int32List frontCounts;
  final Int32List rightCounts;
  final int pixelCount;
  final int inferenceMicros;
  final int argmaxSummaryMicros;
  final int dartToKotlinMicros;
  final int nativeQueueWaitMicros;
  final int inputTensorWriteMicros;
  final int outputTensorReadMicros;
  final int kotlinToDartMicros;
  final int bridgeRoundTripMicros;

  /// Índice KEEP por píxel del mapa 128x128 (255 = otra clase). Null si el
  /// runtime nativo no lo envía.
  final Uint8List? labelMap;
}

class LiteRtSegmentationInferenceBridge implements SegmentationInferenceBridge {
  LiteRtSegmentationInferenceBridge({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(_channelName);

  static const _channelName = 'com.navieyes.navi_eyes/litert_segmentation';
  final MethodChannel _channel;
  bool _ready = false;
  bool _running = false;

  @override
  Future<void> initializeModel() async {
    if (_ready) return;
    final contract = await _channel.invokeMapMethod<String, Object?>(
      'initializeModel',
    );
    if (contract == null) {
      throw StateError('LiteRT SegFormer no devolvió contrato.');
    }
    validateSegmentationTensorContract(
      inputShape: _asIntList(contract['inputShape']),
      inputType: contract['inputType'],
      outputShape: _asIntList(contract['outputShape']),
      outputType: contract['outputType'],
    );
    _ready = true;
  }

  @override
  Future<SegmentationInferenceResult> runInference(Float32List input) async {
    validateSegmentationInput(input);
    if (!_ready) {
      throw StateError('LiteRT SegFormer no está inicializado.');
    }
    if (_running) {
      throw StateError('Ya existe una inferencia SegFormer activa.');
    }
    _running = true;
    final roundTripWatch = Stopwatch()..start();
    final sentEpochMicros = DateTime.now().microsecondsSinceEpoch;
    try {
      final response = await _channel.invokeMapMethod<String, Object?>(
        'runInference',
        <String, Object>{'input': input},
      );
      final receivedEpochMicros = DateTime.now().microsecondsSinceEpoch;
      roundTripWatch.stop();
      if (response == null) {
        throw StateError('LiteRT SegFormer no devolvió resultado.');
      }
      final classIds = _asInt32List(response['classIds'], 'classIds');
      final totalCounts = _asInt32List(response['totalCounts'], 'totalCounts');
      final leftCounts = _asInt32List(response['leftCounts'], 'leftCounts');
      final frontCounts = _asInt32List(response['frontCounts'], 'frontCounts');
      final rightCounts = _asInt32List(response['rightCounts'], 'rightCounts');
      final expectedLength = segmentationKeepClasses.length;
      for (final values in [
        classIds,
        totalCounts,
        leftCounts,
        frontCounts,
        rightCounts,
      ]) {
        if (values.length != expectedLength) {
          throw StateError('Resumen SegFormer nativo incompleto.');
        }
      }
      return SegmentationInferenceResult(
        classIds: classIds,
        totalCounts: totalCounts,
        leftCounts: leftCounts,
        frontCounts: frontCounts,
        rightCounts: rightCounts,
        pixelCount: _asInt(response['pixelCount'], 'pixelCount'),
        inferenceMicros: _asInt(response['inferenceMicros'], 'inferenceMicros'),
        argmaxSummaryMicros: _asInt(
          response['argmaxSummaryMicros'],
          'argmaxSummaryMicros',
        ),
        dartToKotlinMicros:
            (_asInt(
                      response['nativeReceivedEpochMicros'],
                      'nativeReceivedEpochMicros',
                    ) -
                    sentEpochMicros)
                .clamp(0, 1 << 62),
        nativeQueueWaitMicros: _asInt(
          response['nativeQueueWaitMicros'],
          'nativeQueueWaitMicros',
        ),
        inputTensorWriteMicros: _asInt(
          response['inputTensorWriteMicros'],
          'inputTensorWriteMicros',
        ),
        outputTensorReadMicros: _asInt(
          response['outputTensorReadMicros'],
          'outputTensorReadMicros',
        ),
        kotlinToDartMicros:
            (receivedEpochMicros -
                    _asInt(
                      response['nativeFinishedEpochMicros'],
                      'nativeFinishedEpochMicros',
                    ))
                .clamp(0, 1 << 62),
        bridgeRoundTripMicros: roundTripWatch.elapsedMicroseconds,
        labelMap: parseSegmentationLabelMap(response['labelMap']),
      );
    } finally {
      _running = false;
    }
  }

  @override
  Future<void> dispose() async {
    _ready = false;
    await _channel.invokeMethod<void>('dispose');
  }
}

@visibleForTesting
void validateSegmentationTensorContract({
  required List<int> inputShape,
  required Object? inputType,
  required List<int> outputShape,
  required Object? outputType,
}) {
  if (!listEquals(inputShape, segmentationInputShape) ||
      inputType != 'FLOAT32') {
    throw StateError('Input SegFormer inesperado: $inputShape $inputType.');
  }
  if (!listEquals(outputShape, segmentationOutputShape) ||
      outputType != 'FLOAT32') {
    throw StateError('Output SegFormer inesperado: $outputShape $outputType.');
  }
}

@visibleForTesting
void validateSegmentationInput(Float32List input) {
  if (input.length != segmentationInputElementCount) {
    throw StateError(
      'Input SegFormer con ${input.length}; esperado $segmentationInputElementCount.',
    );
  }
  if (input.any((value) => !value.isFinite)) {
    throw StateError('Input SegFormer contiene valores no finitos.');
  }
}

/// Valida el mapa de etiquetas nativo. Ausente → null; mal formado → error,
/// para no tratar un contrato roto como «sin segmentación».
@visibleForTesting
Uint8List? parseSegmentationLabelMap(Object? value) {
  if (value == null) return null;
  if (value is! Uint8List) {
    throw StateError('Campo SegFormer labelMap inválido: ${value.runtimeType}');
  }
  if (value.length != segmentationMapWidth * segmentationMapHeight) {
    throw StateError(
      'labelMap SegFormer con ${value.length}; esperado '
      '${segmentationMapWidth * segmentationMapHeight}.',
    );
  }
  final labelCount = segmentationLabelNames.length;
  for (final label in value) {
    if (label >= labelCount && label != 0xFF) {
      throw StateError('labelMap SegFormer con índice inválido: $label.');
    }
  }
  return value;
}

List<int> _asIntList(Object? value) {
  if (value is! List) throw StateError('Shape SegFormer inválido: $value');
  return value.map((item) => _asInt(item, 'shape')).toList(growable: false);
}

Int32List _asInt32List(Object? value, String name) {
  if (value is Int32List) return value;
  if (value is List) {
    return Int32List.fromList(
      value.map((item) => _asInt(item, name)).toList(growable: false),
    );
  }
  throw StateError('Campo SegFormer $name inválido: $value');
}

int _asInt(Object? value, String name) {
  if (value is! int) {
    throw StateError('Campo SegFormer $name inválido: $value');
  }
  return value;
}
