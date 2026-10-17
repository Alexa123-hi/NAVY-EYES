import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/services/segmentation/segmentation_contract.dart';
import 'package:navi_eyes/services/segmentation/segmentation_inference_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test.navieyes/segmentation');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('bridge envía Float32 y recibe solo resumen compacto tipado', () async {
    Float32List? receivedInput;
    final ids = Int32List.fromList(segmentationKeepClasses.keys.toList());
    final counts = Int32List(ids.length)..first = 10;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'initializeModel') return _contract;
          final arguments = call.arguments as Map<Object?, Object?>;
          receivedInput = arguments['input']! as Float32List;
          final now = DateTime.now().microsecondsSinceEpoch;
          return <String, Object>{
            'classIds': ids,
            'totalCounts': counts,
            'leftCounts': Int32List(ids.length)..first = 10,
            'frontCounts': Int32List(ids.length),
            'rightCounts': Int32List(ids.length),
            'pixelCount': 16384,
            'inferenceMicros': 311000,
            'argmaxSummaryMicros': 12000,
            'nativeReceivedEpochMicros': now,
            'nativeFinishedEpochMicros': now,
            'nativeQueueWaitMicros': 7,
            'inputTensorWriteMicros': 9,
            'outputTensorReadMicros': 11,
          };
        });
    final bridge = LiteRtSegmentationInferenceBridge(channel: channel);
    await bridge.initializeModel();
    final input = Float32List(segmentationInputElementCount);
    final result = await bridge.runInference(input);

    expect(receivedInput, isA<Float32List>());
    expect(receivedInput!.lengthInBytes, segmentationInputByteCount);
    expect(result.classIds, ids);
    expect(result.totalCounts.first, 10);
    expect(result.inferenceMicros, 311000);
    expect(result.argmaxSummaryMicros, 12000);
    expect(result.nativeQueueWaitMicros, 7);
    expect(result.inputTensorWriteMicros, 9);
    expect(result.outputTensorReadMicros, 11);
    expect(
      result.classIds.lengthInBytes +
          result.totalCounts.lengthInBytes +
          result.leftCounts.lengthInBytes +
          result.frontCounts.lengthInBytes +
          result.rightCounts.lengthInBytes,
      220,
    );
  });
}

const _contract = <String, Object>{
  'inputShape': <int>[1, 512, 512, 3],
  'inputType': 'FLOAT32',
  'outputShape': <int>[1, 128, 128, 150],
  'outputType': 'FLOAT32',
};
