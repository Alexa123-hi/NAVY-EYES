import 'dart:async';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/services/detection/litert_inference_bridge.dart';
import 'package:navi_eyes/services/detection/object_detection_service.dart';
import 'package:navi_eyes/services/traffic_light/traffic_light_classifier.dart';

const _candidates = 8400;

/// Una salida de YOLO con un solo objeto (clase [classIndex]) en el centro
/// del cuadro de 640×640.
Float32List _output({required int classIndex, double score = 0.9}) {
  final output = Float32List(84 * _candidates);
  const candidate = 100;
  output[candidate] = 0.5; // cx
  output[_candidates + candidate] = 0.5; // cy
  output[2 * _candidates + candidate] = 0.1; // w
  output[3 * _candidates + candidate] = 0.2; // h
  output[(4 + classIndex) * _candidates + candidate] = score;
  return output;
}

/// Un cuadro YUV 4:2:0 gris de la cámara.
CameraImage _frame() {
  const w = 64, h = 48;
  Map<String, Object> plane(int width, int height) => {
    'bytes': Uint8List(width * height)..fillRange(0, width * height, 128),
    'bytesPerRow': width,
    'bytesPerPixel': 1,
    'width': width,
    'height': height,
  };
  // El constructor nuevo pide tipos del paquete interno del plugin de cámara;
  // para un cuadro de prueba basta el de mapa.
  // ignore: deprecated_member_use
  return CameraImage.fromPlatformData({
    'format': 35,
    'width': w,
    'height': h,
    'planes': [plane(w, h), plane(w ~/ 2, h ~/ 2), plane(w ~/ 2, h ~/ 2)],
  });
}

/// Puente falso: la primera inferencia de cada cuadro es la principal (una
/// persona); las del zoom quedan en espera hasta [releaseZoom] y devuelven
/// un semáforo.
class _Bridge implements YoloInferenceBridge {
  int calls = 0;
  bool zoomPhase = false;
  final _zoomGate = Completer<void>();

  void releaseZoom() => _zoomGate.complete();

  @override
  Future<void> initializeModel() async {}

  @override
  Future<YoloInferenceResult> runInference(Float32List input) async {
    calls++;
    if (zoomPhase) {
      await _zoomGate.future;
      return _result(_output(classIndex: 9)); // semáforo
    }
    return _result(_output(classIndex: 0)); // persona
  }

  static YoloInferenceResult _result(Float32List output) => YoloInferenceResult(
    output: output,
    inferenceMicros: 0,
    flutterToNativeMicros: 0,
    nativeToFlutterMicros: 0,
  );

  @override
  Future<void> dispose() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('las cajas no esperan al zoom de semáforos; el zoom llega en el '
      'siguiente resultado', () async {
    final bridge = _Bridge();
    final service = ObjectDetectionService(
      inferenceBridge: bridge,
      minimumInferenceInterval: Duration.zero,
      loadTrafficLightClassifier: TrafficLightClassifier.load,
    );
    addTearDown(service.dispose);

    // Cuadro 1 (le toca zoom): el resultado sale sin esperar al zoom.
    final first = await service.detect(_frame(), rotationDegrees: 0);
    expect(first, isNotNull);
    expect(first!.objects.map((o) => o.label), ['person']);
    bridge.zoomPhase = true;
    await Future<void>.delayed(Duration.zero);
    expect(bridge.calls, greaterThan(1), reason: 'el zoom ya empezó');

    // Mientras corre el zoom el servicio sigue ocupado.
    expect(await service.detect(_frame(), rotationDegrees: 0), isNull);

    // Termina el zoom: su semáforo se suma al siguiente resultado.
    bridge.releaseZoom();
    for (var i = 0; i < 10; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    bridge.zoomPhase = false;
    final second = await service.detect(_frame(), rotationDegrees: 0);
    expect(second, isNotNull);
    expect(
      second!.objects.map((o) => o.label),
      containsAll(['person', 'traffic light']),
    );
    final light = second.objects.firstWhere((o) => o.label == 'traffic light');
    expect(light.trafficLight, isNotNull, reason: 'ya viene clasificado');
  });
}
