import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const yoloInputShape = <int>[1, 3, 640, 640];
const yoloOutputShape = <int>[1, 84, 8400];
const yoloInputElementCount = 1 * 3 * 640 * 640;
const yoloOutputElementCount = 1 * 84 * 8400;
const yoloInputByteCount = yoloInputElementCount * Float32List.bytesPerElement;
const yoloOutputByteCount =
    yoloOutputElementCount * Float32List.bytesPerElement;

enum YoloTensorLayout { nchw, nhwc }

abstract interface class YoloInferenceBridge {
  Future<void> initializeModel();

  Future<YoloInferenceResult> runInference(Float32List input);

  Future<void> dispose();
}

class YoloInferenceResult {
  const YoloInferenceResult({
    required this.output,
    required this.inferenceMicros,
    required this.flutterToNativeMicros,
    required this.nativeToFlutterMicros,
  });

  final Float32List output;
  final int inferenceMicros;
  final int flutterToNativeMicros;
  final int nativeToFlutterMicros;
}

class LiteRtInferenceBridge implements YoloInferenceBridge {
  LiteRtInferenceBridge({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(_channelName);

  static const _channelName = 'com.navieyes.navi_eyes/litert_yolo';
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
      throw StateError('LiteRT no devolvió el contrato del modelo.');
    }
    validateYoloTensorContract(
      inputShape: _intList(contract['inputShape']),
      inputType: contract['inputType'],
      outputShape: _intList(contract['outputShape']),
      outputType: contract['outputType'],
    );
    _ready = true;
  }

  @override
  Future<YoloInferenceResult> runInference(Float32List input) async {
    validateYoloInputBuffer(input);
    if (!_ready) throw StateError('LiteRT no está inicializado.');
    if (_running) throw StateError('Ya existe una inferencia LiteRT activa.');
    _running = true;
    final sentEpochMicros = DateTime.now().microsecondsSinceEpoch;
    try {
      final response = await _channel.invokeMapMethod<String, Object?>(
        'runInference',
        <String, Object>{'input': input, 'sentEpochMicros': sentEpochMicros},
      );
      final receivedEpochMicros = DateTime.now().microsecondsSinceEpoch;
      if (response == null) {
        throw StateError('LiteRT no devolvió resultado.');
      }
      final output = decodeYoloOutput(response['output']);
      final nativeReceived = _intValue(
        response['nativeReceivedEpochMicros'],
        'nativeReceivedEpochMicros',
      );
      final nativeFinished = _intValue(
        response['nativeFinishedEpochMicros'],
        'nativeFinishedEpochMicros',
      );
      return YoloInferenceResult(
        output: output,
        inferenceMicros: _intValue(
          response['inferenceMicros'],
          'inferenceMicros',
        ),
        flutterToNativeMicros: (nativeReceived - sentEpochMicros)
            .clamp(0, 1 << 62)
            .toInt(),
        nativeToFlutterMicros: (receivedEpochMicros - nativeFinished)
            .clamp(0, 1 << 62)
            .toInt(),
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
void validateYoloInputBuffer(
  Float32List input, {
  YoloTensorLayout layout = YoloTensorLayout.nchw,
}) {
  if (layout != YoloTensorLayout.nchw) {
    throw StateError('YOLO26n requiere layout NCHW; se obtuvo $layout.');
  }
  if (input.length != yoloInputElementCount ||
      input.lengthInBytes != yoloInputByteCount) {
    throw StateError(
      'Buffer YOLO inválido: ${input.length} elementos/'
      '${input.lengthInBytes} bytes; esperado: $yoloInputElementCount/'
      '$yoloInputByteCount.',
    );
  }
  if (input.any((value) => !value.isFinite)) {
    throw StateError('Buffer YOLO contiene valores no finitos.');
  }
}

@visibleForTesting
void validateYoloTensorContract({
  required List<int> inputShape,
  required Object? inputType,
  required List<int> outputShape,
  required Object? outputType,
}) {
  if (!listEquals(inputShape, yoloInputShape) || inputType != 'FLOAT32') {
    throw StateError(
      'YOLO26n requiere entrada $yoloInputShape FLOAT32; '
      'se obtuvo $inputShape $inputType.',
    );
  }
  if (!listEquals(outputShape, yoloOutputShape) || outputType != 'FLOAT32') {
    throw StateError(
      'YOLO26n requiere salida $yoloOutputShape FLOAT32; '
      'se obtuvo $outputShape $outputType.',
    );
  }
}

@visibleForTesting
Float32List decodeYoloOutput(Object? value) {
  if (value is! Float32List) {
    throw StateError('LiteRT devolvió una salida que no es Float32List.');
  }
  if (value.length != yoloOutputElementCount ||
      value.lengthInBytes != yoloOutputByteCount ||
      value.any((element) => !element.isFinite)) {
    throw StateError(
      'Salida YOLO inválida: ${value.length} elementos/'
      '${value.lengthInBytes} bytes.',
    );
  }
  return value;
}

List<int> _intList(Object? value) {
  if (value is! List) throw StateError('Shape LiteRT inválido: $value');
  return value.map((item) => _intValue(item, 'shape')).toList(growable: false);
}

int _intValue(Object? value, String field) {
  if (value is! int) throw StateError('Campo LiteRT $field inválido: $value');
  return value;
}
