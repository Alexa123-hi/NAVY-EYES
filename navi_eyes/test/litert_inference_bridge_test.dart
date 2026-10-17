import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/services/detection/litert_inference_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test.navieyes/litert');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('serializa Float32 en orden y deserializa 705600 valores', () async {
    Float32List? nativeInput;
    final output = Float32List(yoloOutputElementCount)
      ..[0] = 11.5
      ..[1] = -4.25
      ..[yoloOutputElementCount - 1] = 9.75;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'initializeModel') return _contract;
          final arguments = call.arguments as Map<Object?, Object?>;
          nativeInput = arguments['input']! as Float32List;
          final now = DateTime.now().microsecondsSinceEpoch;
          return <String, Object>{
            'output': output,
            'inferenceMicros': 1234,
            'nativeReceivedEpochMicros': now,
            'nativeFinishedEpochMicros': now,
          };
        });
    final bridge = LiteRtInferenceBridge(channel: channel);
    await bridge.initializeModel();
    final input = Float32List(yoloInputElementCount)
      ..[0] = 0.25
      ..[1] = 0.5
      ..[yoloInputElementCount - 1] = 1.0;
    final result = await bridge.runInference(input);

    expect(nativeInput, isA<Float32List>());
    expect(nativeInput!.lengthInBytes, yoloInputByteCount);
    expect(nativeInput!.sublist(0, 2), <double>[0.25, 0.5]);
    expect(nativeInput!.last, 1.0);
    expect(result.output, isNot(same(output)));
    expect(result.output.length, output.length);
    expect(result.output.sublist(0, 2), <double>[11.5, -4.25]);
    expect(result.output.last, 9.75);
    expect(result.inferenceMicros, 1234);
  });

  test('propaga un error nativo de inferencia', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'initializeModel') return _contract;
          throw PlatformException(code: 'INFERENCE_FAILED', message: 'invoke');
        });
    final bridge = LiteRtInferenceBridge(channel: channel);
    await bridge.initializeModel();

    await expectLater(
      bridge.runInference(Float32List(yoloInputElementCount)),
      throwsA(
        isA<PlatformException>().having(
          (error) => error.code,
          'code',
          'INFERENCE_FAILED',
        ),
      ),
    );
  });

  test(
    'rechaza una segunda inferencia mientras la primera está activa',
    () async {
      final nativeResult = Completer<Map<String, Object>>();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'initializeModel') return _contract;
            return nativeResult.future;
          });
      final bridge = LiteRtInferenceBridge(channel: channel);
      await bridge.initializeModel();
      final input = Float32List(yoloInputElementCount);
      final first = bridge.runInference(input);

      await expectLater(bridge.runInference(input), throwsStateError);
      final now = DateTime.now().microsecondsSinceEpoch;
      nativeResult.complete(<String, Object>{
        'output': Float32List(yoloOutputElementCount),
        'inferenceMicros': 1,
        'nativeReceivedEpochMicros': now,
        'nativeFinishedEpochMicros': now,
      });
      await first;
    },
  );
}

const _contract = <String, Object>{
  'inputShape': <int>[1, 3, 640, 640],
  'inputType': 'FLOAT32',
  'outputShape': <int>[1, 84, 8400],
  'outputType': 'FLOAT32',
};
