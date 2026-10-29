import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/models/depth_observation.dart';
import 'package:navi_eyes/models/detected_object.dart';
import 'package:navi_eyes/models/segmentation_observation.dart';
import 'package:navi_eyes/services/camera/camera_service.dart';
import 'package:navi_eyes/services/depth/depth_analysis_service.dart';
import 'package:navi_eyes/services/detection/litert_inference_bridge.dart';
import 'package:navi_eyes/services/detection/object_detection_service.dart';
import 'package:navi_eyes/services/fusion/fusion_timeline.dart';
import 'package:navi_eyes/services/fusion/fusion_trace_collector.dart';
import 'package:navi_eyes/services/hazard/hazard_scorer.dart';
import 'package:navi_eyes/services/hazard/hazard_trace.dart';
import 'package:navi_eyes/services/mobility/mobility_perception.dart';
import 'package:navi_eyes/services/perception/perception_engine.dart';
import 'package:navi_eyes/services/perception/scene_state.dart';
import 'package:navi_eyes/services/segmentation/segmentation_analysis_service.dart';

import 'support/mobility_fixtures.dart';

/// E1: la percepción vive fuera de la pantalla y deja en [SceneState] todo lo
/// que detecta, se anuncie o no.
void main() {
  late DateTime clock;
  late List<SceneState> scenes;
  late _HazardSink hazardSink;
  late PerceptionEngine engine;

  PerceptionEngine build({FusionTraceCollector? trace}) => PerceptionEngine(
    fusionTrace: trace,
    hazardTrace: hazardSink,
    onScene: scenes.add,
    camera: CameraService(sessionFactory: const _NoCamera()),
    detectionFactory: (onFatalError) => ObjectDetectionService(
      onFatalError: onFatalError,
      inferenceBridge: _Bridge(),
    ),
    depthAnalyzer: _Depth(),
    segmentationAnalyzer: _Segmentation(),
    now: () => clock,
  );

  setUp(() {
    clock = at(0);
    scenes = [];
    hazardSink = _HazardSink();
    engine = build()..start();
  });

  tearDown(() => engine.close());

  test('al empezar no hay escena vigente', () {
    final scene = engine.scene;
    expect(scene.status, PerceptionStatus.starting);
    expect(scene.hasResult, isFalse);
    expect(scene.objects, isEmpty);
    expect(scene.age(clock), isNull);
    expect(scene.isFresh(clock), isFalse);
  });

  test('guarda todas las detecciones, también las que no se anuncian', () {
    final objects = [
      detected('person', const Rect.fromLTRB(0.4, 0.4, 0.6, 0.9)),
      detected('chair', const Rect.fromLTRB(0.05, 0.6, 0.2, 0.9)),
      detected('cup', const Rect.fromLTRB(0.8, 0.5, 0.85, 0.55)),
      detected('bench', const Rect.fromLTRB(0.7, 0.6, 0.95, 0.8)),
      detected('traffic light', const Rect.fromLTRB(0.45, 0.05, 0.5, 0.15)),
    ];
    clock = at(1500);
    expect(engine.acceptDetection(_result(objects), generation: 0), isTrue);

    final scene = engine.scene;
    expect(scene.status, PerceptionStatus.running);
    expect(scene.generation, 0);
    expect(scene.objects.map((o) => o.label), [
      'person',
      'chair',
      'cup',
      'bench',
      'traffic light',
    ]);
    expect(scene.mobility, isNotNull);
    expect(scene.mobility!.objects, hasLength(objects.length));
    expect(scene.assessments, hasLength(objects.length));
    expect(scene.updatedAt, at(1500));
    expect(scenes.single, same(scene), reason: 'una escena por resultado');
  });

  test('marca cuándo se obtuvo cada cosa para saber si sigue vigente', () {
    clock = at(1000);
    engine.acceptDetection(_result(const []), generation: 0);
    final scene = engine.scene;
    expect(scene.age(at(1800)), const Duration(milliseconds: 800));
    expect(scene.isFresh(at(1800)), isTrue);
    expect(scene.isFresh(at(1000).add(SceneState.defaultMaxAge)), isTrue);
    expect(
      scene.isFresh(at(1001).add(SceneState.defaultMaxAge)),
      isFalse,
      reason: 'pasados 2 s ya no describe lo que hay delante',
    );
    expect(
      scene.isFresh(at(1800), maxAge: const Duration(milliseconds: 500)),
      isFalse,
    );
    // Sin Depth ni SegFormer todavía: sus timestamps quedan vacíos.
    expect(scene.depthAt, isNull);
    expect(scene.segmentationAt, isNull);
  });

  test('al suspender, la escena se conserva pero deja de estar vigente', () {
    clock = at(1000);
    engine.acceptDetection(
      _result([detected('chair', const Rect.fromLTRB(0.1, 0.5, 0.3, 0.9))]),
      generation: 0,
    );
    engine.suspend();
    final suspended = engine.scene;
    expect(suspended.status, PerceptionStatus.suspended);
    expect(suspended.generation, 1);
    expect(suspended.objects.single.label, 'chair');
    expect(suspended.isFresh(at(1100)), isFalse);

    // Un resultado tardío de la sesión anterior no cambia nada.
    expect(engine.acceptDetection(_result(const []), generation: 0), isFalse);
    expect(scenes, hasLength(1));

    engine.resume();
    expect(engine.generation, 2);
    expect(engine.scene.status, PerceptionStatus.starting);
    expect(engine.acceptDetection(_result(const []), generation: 1), isFalse);
    clock = at(5000);
    expect(engine.acceptDetection(_result(const []), generation: 2), isTrue);
    expect(engine.scene.status, PerceptionStatus.running);
    expect(engine.scene.generation, 2);
    expect(engine.scene.objects, isEmpty);
  });

  test('cerrada no acepta resultados ni da frames al OCR', () async {
    await engine.close();
    expect(engine.isClosed, isTrue);
    expect(engine.scene.status, PerceptionStatus.closed);
    expect(engine.acceptDetection(_result(const []), generation: 1), isFalse);
    expect(await engine.captureOcrFrame(), isNull);
  });

  test(
    'sin cámara lista el OCR no recibe frame (y no se queda esperando)',
    () async {
      expect(engine.camera.isReady, isFalse);
      expect(await engine.captureOcrFrame(), isNull);
    },
  );

  test('el registro F4 del modo investigación recibe cada frame', () {
    clock = at(2000);
    engine.acceptDetection(
      _result([detected('person', const Rect.fromLTRB(0.4, 0.4, 0.6, 0.9))]),
      generation: 0,
    );
    expect(hazardSink.records, hasLength(1));
    final record = hazardSink.records.single;
    expect(record.snapshot, same(engine.scene.mobility));
    expect(record.assessments, same(engine.scene.assessments));
    expect(record.yoloPipeline, const Duration(milliseconds: 40));
  });

  test(
    'las sesiones de cámara del trazado de investigación coinciden',
    () async {
      await engine.close();
      final trace = FusionTraceCollector(sessionId: 'prueba');
      engine = build(trace: trace)..start();
      expect(trace.cameraActive, isTrue);
      expect(trace.generation, engine.generation);
      engine.suspend();
      expect(trace.cameraActive, isFalse);
      engine.resume();
      expect(trace.cameraActive, isTrue);
      expect(trace.generation, engine.generation);
      await engine.close();
      expect(trace.cameraActive, isFalse);
    },
  );

  test('el semáforo que sigue la percepción queda en la escena', () {
    engine.acceptDetection(_result(const []), generation: 0);
    expect(engine.scene.trafficLight, same(engine.trafficLights.current));
    expect(
      engine.scene.trafficLightConflict,
      engine.trafficLights.currentConflict,
    );
  });
}

DetectionResult _result(List<DetectedObject> objects) => DetectionResult(
  objects: objects,
  metrics: const PipelineMetrics(
    framePreparation: Duration.zero,
    yuvToRgb: Duration.zero,
    rotation: Duration.zero,
    resize: Duration.zero,
    tensorPreparation: Duration.zero,
    flutterToNative: Duration.zero,
    nativeToFlutter: Duration.zero,
    tflite: Duration(milliseconds: 25),
    postprocess: Duration.zero,
    boundingBoxTransform: Duration.zero,
    colorAnalysis: Duration.zero,
    total: Duration(milliseconds: 40),
  ),
  inferencesPerSecond: 2,
  frameWidth: frameWidth,
  frameHeight: frameHeight,
);

class _NoCamera implements CameraSessionFactory {
  const _NoCamera();

  @override
  Future<CameraSession?> createBackCameraSession() async => null;
}

class _Bridge implements YoloInferenceBridge {
  @override
  Future<void> initializeModel() async {}

  @override
  Future<YoloInferenceResult> runInference(Float32List input) =>
      throw UnimplementedError();

  @override
  Future<void> dispose() async {}
}

class _Depth implements DepthAnalyzer {
  @override
  Future<void> initialize() async {}

  @override
  Future<DepthObservation> analyze({
    required Uint8List orientedRgb,
    required int width,
    required int height,
    required int generation,
    Duration schedulerWaitTime = Duration.zero,
    Duration rgbCopyTime = Duration.zero,
  }) => throw UnimplementedError();

  @override
  Future<void> suspend() async {}

  @override
  Future<void> dispose() async {}
}

class _Segmentation implements SegmentationAnalyzer {
  @override
  Future<void> initialize() async {}

  @override
  Future<SegmentationObservation> analyze({
    required Uint8List orientedRgb,
    required int width,
    required int height,
    required int generation,
    Duration rgbCopyTime = Duration.zero,
  }) => throw UnimplementedError();

  @override
  Future<void> suspend() async {}

  @override
  Future<void> dispose() async {}
}

class _HazardSink implements HazardTraceSink {
  final records =
      <
        ({
          MobilitySnapshot snapshot,
          List<HazardAssessment> assessments,
          Duration? yoloPipeline,
        })
      >[];

  @override
  void recordHazardAssessments(
    MobilitySnapshot snapshot,
    List<HazardAssessment> assessments, {
    FusionFrame? frame,
    DateTime? depthTimestamp,
    DateTime? segmentationTimestamp,
    Duration? yoloPipeline,
  }) => records.add((
    snapshot: snapshot,
    assessments: assessments,
    yoloPipeline: yoloPipeline,
  ));
}
