import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const depthInputShape = <int>[1, 3, 518, 686];
const depthOutputShape = <int>[1, 518, 686];
const depthInputWidth = 686;
const depthInputHeight = 518;
const depthInputElementCount = 1 * 3 * depthInputHeight * depthInputWidth;
const depthOutputElementCount = 1 * depthInputHeight * depthInputWidth;
const depthInputByteCount =
    depthInputElementCount * Float32List.bytesPerElement;
const depthOutputByteCount =
    depthOutputElementCount * Float32List.bytesPerElement;

abstract interface class DepthInferenceBridge {
  Future<void> initializeModel();
  Future<DepthInferenceResult> runInference(Float32List input);
  Future<void> dispose();
}

class DepthInferenceResult {
  const DepthInferenceResult({
    required this.output,
    required this.inferenceMicros,
    this.dartToKotlinMicros = 0,
    this.nativeQueueWaitMicros = 0,
    this.inputTensorWriteMicros = 0,
    this.outputTensorReadMicros = 0,
    this.kotlinToDartMicros = 0,
    this.bridgeRoundTripMicros = 0,
    this.dartInputValidationMicros = 0,
    this.nativeOutputValidationMicros = 0,
    this.dartOutputValidationMicros = 0,
  });

  final Float32List output;
  final int inferenceMicros;
  final int dartToKotlinMicros;
  final int nativeQueueWaitMicros;
  final int inputTensorWriteMicros;
  final int outputTensorReadMicros;
  final int kotlinToDartMicros;
  final int bridgeRoundTripMicros;
  final int dartInputValidationMicros;
  final int nativeOutputValidationMicros;
  final int dartOutputValidationMicros;
}

class LiteRtDepthInferenceBridge implements DepthInferenceBridge {
  LiteRtDepthInferenceBridge({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(_channelName);

  static const _channelName = 'com.navieyes.navi_eyes/litert_depth';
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
      throw StateError('LiteRT Depth no devolvió el contrato del modelo.');
    }
    validateDepthTensorContract(
      inputShape: _asIntList(contract['inputShape']),
      inputType: contract['inputType'],
      outputShape: _asIntList(contract['outputShape']),
      outputType: contract['outputType'],
    );
    _ready = true;
  }

  @override
  Future<DepthInferenceResult> runInference(Float32List input) async {
    final inputValidationWatch = Stopwatch()..start();
    validateDepthInput(input);
    inputValidationWatch.stop();
    if (!_ready) throw StateError('LiteRT Depth no está inicializado.');
    if (_running) throw StateError('Ya existe una inferencia Depth activa.');
    _running = true;
    final roundTripWatch = Stopwatch()..start();
    final sentEpochMicros = DateTime.now().microsecondsSinceEpoch;
    try {
      final response = await _channel.invokeMapMethod<String, Object?>(
        'runInference',
        <String, Object>{'input': input, 'sentEpochMicros': sentEpochMicros},
      );
      final receivedEpochMicros = DateTime.now().microsecondsSinceEpoch;
      roundTripWatch.stop();
      if (response == null) {
        throw StateError('LiteRT Depth no devolvió resultado.');
      }
      final outputValidationWatch = Stopwatch()..start();
      final output = decodeDepthOutput(response['output']);
      outputValidationWatch.stop();
      return DepthInferenceResult(
        output: output,
        inferenceMicros: _asInt(response['inferenceMicros'], 'inferenceMicros'),
        dartToKotlinMicros:
            (_asInt(
                      response['nativeReceivedEpochMicros'],
                      'nativeReceivedEpochMicros',
                    ) -
                    sentEpochMicros)
                .clamp(0, 1 << 62)
                .toInt(),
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
                .clamp(0, 1 << 62)
                .toInt(),
        bridgeRoundTripMicros: roundTripWatch.elapsedMicroseconds,
        dartInputValidationMicros: inputValidationWatch.elapsedMicroseconds,
        nativeOutputValidationMicros: _asInt(
          response['nativeOutputValidationMicros'],
          'nativeOutputValidationMicros',
        ),
        dartOutputValidationMicros: outputValidationWatch.elapsedMicroseconds,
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
void validateDepthTensorContract({
  required List<int> inputShape,
  required Object? inputType,
  required List<int> outputShape,
  required Object? outputType,
}) {
  if (!listEquals(inputShape, depthInputShape) || inputType != 'FLOAT32') {
    throw StateError(
      'Depth requiere entrada $depthInputShape FLOAT32; '
      'se obtuvo $inputShape $inputType.',
    );
  }
  if (!listEquals(outputShape, depthOutputShape) || outputType != 'FLOAT32') {
    throw StateError(
      'Depth requiere salida $depthOutputShape FLOAT32; '
      'se obtuvo $outputShape $outputType.',
    );
  }
}

@visibleForTesting
void validateDepthInput(Float32List input) {
  if (input.length != depthInputElementCount) {
    throw StateError(
      'Input Depth con ${input.length} elementos; '
      'esperados: $depthInputElementCount.',
    );
  }
  if (input.any((value) => !value.isFinite)) {
    throw StateError('Input Depth contiene valores no finitos.');
  }
}

@visibleForTesting
Float32List decodeDepthOutput(Object? value) {
  if (value is! Float32List || value.length != depthOutputElementCount) {
    throw StateError('Salida Depth inválida.');
  }
  if (value.any((element) => !element.isFinite)) {
    throw StateError('Salida Depth contiene valores no finitos.');
  }
  return value;
}

List<int> _asIntList(Object? value) {
  if (value is! List) throw StateError('Shape Depth inválido: $value');
  return value.map((item) => _asInt(item, 'shape')).toList(growable: false);
}

int _asInt(Object? value, String name) {
  if (value is! int) throw StateError('Campo Depth $name inválido: $value');
  return value;
}
