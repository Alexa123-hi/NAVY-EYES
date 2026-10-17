import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/services/depth/depth_inference_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test.navieyes/depth');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('bridge conserva buffers Float32 tipados sin List<double>', () async {
    Float32List? receivedInput;
    final output = Float32List(depthOutputElementCount)
      ..first = -1.25
      ..last = 8.5;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'initializeModel') return _contract;
          final arguments = call.arguments as Map<Object?, Object?>;
          receivedInput = arguments['input']! as Float32List;
          expect(arguments['sentEpochMicros'], isA<int>());
          final now = DateTime.now().microsecondsSinceEpoch;
          return <String, Object>{
            'output': output,
            'inferenceMicros': 1679000,
            'nativeReceivedEpochMicros': now,
            'nativeFinishedEpochMicros': now,
            'nativeQueueWaitMicros': 21,
            'inputTensorWriteMicros': 32,
            'outputTensorReadMicros': 43,
            'nativeOutputValidationMicros': 54,
          };
        });
    final bridge = LiteRtDepthInferenceBridge(channel: channel);
    await bridge.initializeModel();
    final input = Float32List(depthInputElementCount)
      ..first = 0.25
      ..last = -0.75;
    final result = await bridge.runInference(input);

    expect(receivedInput, isA<Float32List>());
    expect(receivedInput!.lengthInBytes, depthInputByteCount);
    expect(receivedInput!.first, 0.25);
    expect(receivedInput!.last, -0.75);
    expect(result.output, isA<Float32List>());
    expect(result.output.lengthInBytes, depthOutputByteCount);
    expect(result.output.first, -1.25);
    expect(result.output.last, 8.5);
    expect(result.inferenceMicros, 1679000);
    expect(result.nativeQueueWaitMicros, 21);
    expect(result.inputTensorWriteMicros, 32);
    expect(result.outputTensorReadMicros, 43);
    expect(result.nativeOutputValidationMicros, 54);
    expect(result.bridgeRoundTripMicros, greaterThanOrEqualTo(0));
  });
}

const _contract = <String, Object>{
  'inputShape': <int>[1, 3, 518, 686],
  'inputType': 'FLOAT32',
  'outputShape': <int>[1, 518, 686],
  'outputType': 'FLOAT32',
};
