import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../models/detected_object.dart';
import '../analysis/analysis_coordinator.dart';
import '../camera/camera_service.dart';
import '../depth/depth_analysis_service.dart';
import '../detection/object_detection_service.dart';
import '../fusion/fusion_timeline.dart';
import '../fusion/fusion_trace_collector.dart';
import '../hazard/hazard_scorer.dart';
import '../hazard/hazard_trace.dart';
import '../mobility/frame_exposure.dart';
import '../mobility/mobility_perception.dart';
import '../ocr/ocr_frame.dart';
import '../segmentation/segmentation_analysis_service.dart';
import '../traffic_light/traffic_light_announcer.dart';
import '../traffic_light/traffic_light_field_recorder.dart';
import 'scene_state.dart';

/// Recibe cada escena nueva en cuanto se calcula (en el mismo frame).
typedef SceneListener = void Function(SceneState scene);

/// La percepción del entorno, sin depender de ninguna pantalla:
///
/// cámara → YOLO (+ color y red de semáforos) → Depth y SegFormer (cada uno a
/// su ritmo, sin bloquear a YOLO) → movilidad (F1–F3) → riesgo (F4) →
/// [SceneState].
///
/// Solo percibe: nunca habla ni decide qué anunciar. Quien la usa recibe
/// cada escena con [onScene] y la última siempre está en [scene], con todas
/// las detecciones relevantes aunque no se anuncien.
///
/// Su ciclo de vida es explícito ([start], [suspend], [resume], [close]):
/// hoy lo maneja la pantalla de la cámara; después podrá manejarlo la app.
/// Los modelos, filtros, cadencias y trazas del modo investigación son los
/// mismos que tenía la pantalla.
class PerceptionEngine extends ChangeNotifier {
  PerceptionEngine({
    this.fusionTrace,
    this.hazardTrace,
    this.onScene,
    CameraService? camera,
    ObjectDetectionService Function(ValueChanged<String> onFatalError)?
    detectionFactory,
    DepthAnalyzer? depthAnalyzer,
    SegmentationAnalyzer? segmentationAnalyzer,
    TrafficLightTracker? trafficLights,
    DateTime Function()? now,
  }) : camera = camera ?? CameraService(),
       trafficLights = trafficLights ?? TrafficLightTracker(),
       _now = now ?? DateTime.now {
    detection = (detectionFactory ?? _defaultDetection)(_onDetectionError);
    final trace = fusionTrace;
    if (trace != null) {
      _tracedDepth = TracedDepthAnalyzer(
        depthAnalyzer ?? DepthAnalysisService(),
        trace,
      );
      _tracedSegmentation = TracedSegmentationAnalyzer(
        segmentationAnalyzer ?? SegmentationAnalysisService(),
        trace,
      );
    }
    analysis = AnalysisCoordinator(
      depthAnalyzer: _tracedDepth ?? depthAnalyzer,
      segmentationAnalyzer: _tracedSegmentation ?? segmentationAnalyzer,
    );
  }

  /// La red de semáforos va envuelta para la prueba de campo del modo técnico
  /// ([TrafficLightFieldRecorder]); apagada, solo delega.
  static ObjectDetectionService _defaultDetection(
    ValueChanged<String> onFatalError,
  ) => ObjectDetectionService(
    onFatalError: onFatalError,
    loadTrafficLightClassifier: RecordingTrafficLightClassifier.load,
  );

  /// Observador del modo investigación (solo memoria; nunca empieza a grabar).
  final FusionTraceCollector? fusionTrace;

  /// Registro F4 del modo investigación; escribe solo mientras se graba.
  final HazardTraceSink? hazardTrace;

  /// Cada escena nueva, en el mismo frame en que se calcula.
  SceneListener? onScene;

  final CameraService camera;
  late final ObjectDetectionService detection;
  late final AnalysisCoordinator analysis;

  /// Proximidad, corredor y seguimiento (F1–F3).
  final MobilityPerception mobility = MobilityPerception();

  /// Riesgo heurístico por objeto (F4).
  static const hazardScorer = HazardScorer();

  /// Sigue el color del semáforo frame a frame. Qué decir lo decide la
  /// comunicación ([TrafficLightAnnouncer.forTracker]); aquí solo se percibe.
  final TrafficLightTracker trafficLights;

  final DateTime Function() _now;
  TracedDepthAnalyzer? _tracedDepth;
  TracedSegmentationAnalyzer? _tracedSegmentation;

  int _generation = 0;
  bool _accepting = true;
  bool _started = false;
  bool _closed = false;
  Completer<OcrFrame?>? _ocrFrameRequest;

  /// Sesión de cámara actual (cambia al suspender y reanudar).
  int get generation => _generation;

  /// La última escena (la inicial hasta el primer resultado).
  SceneState get scene => _scene;
  SceneState _scene = const SceneState.initial();

  /// Error irrecuperable de YOLO, para mostrarlo.
  String? get detectionError => _detectionError;
  String? _detectionError;

  bool get isClosed => _closed;

  /// Abre la cámara y empieza a percibir.
  void start() {
    if (_started || _closed) return;
    _started = true;
    fusionTrace?.startCamera(_generation);
    analysis
      ..addListener(notifyListeners)
      ..startGeneration(_generation);
    camera
      ..addListener(notifyListeners)
      ..initialize(onFrame: _onFrame);
  }

  /// La app pasó a segundo plano: se deja de aceptar resultados y se
  /// suspende la cámara. La escena se conserva, marcada como suspendida.
  void suspend() {
    if (_closed) return;
    _accepting = false;
    _cancelOcrFrameRequest();
    fusionTrace?.suspendCamera();
    _generation++;
    mobility.reset();
    trafficLights.reset();
    _scene = _scene.withStatus(
      PerceptionStatus.suspended,
      generation: _generation,
    );
    analysis.suspendGeneration(_generation);
    unawaited(camera.suspend());
  }

  /// La app volvió: nueva sesión de cámara.
  void resume() {
    if (_closed) return;
    _accepting = true;
    _generation++;
    mobility.reset();
    trafficLights.reset();
    _scene = _scene.withStatus(
      PerceptionStatus.starting,
      generation: _generation,
    );
    fusionTrace?.startCamera(_generation);
    analysis.startGeneration(_generation);
    unawaited(camera.resume());
  }

  /// Cierra la cámara y libera los modelos. Primero deja de entregar
  /// CameraImage; los intérpretes se cierran cuando termina una inferencia
  /// activa.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _accepting = false;
    _cancelOcrFrameRequest();
    fusionTrace?.suspendCamera();
    _generation++;
    _scene = _scene.withStatus(PerceptionStatus.closed);
    camera.removeListener(notifyListeners);
    analysis.removeListener(notifyListeners);
    await camera.close();
    camera.dispose();
    detection.dispose();
    await analysis.close();
  }

  @override
  void dispose() {
    unawaited(close());
    super.dispose();
  }

  // -------------------------------------------------------------------------
  // OCR bajo demanda
  // -------------------------------------------------------------------------

  /// El próximo frame del stream que ya recibe YOLO (no se abre otra
  /// cámara). `null` si la cámara no está lista o el frame no llega a tiempo.
  Future<OcrFrame?> captureOcrFrame() async {
    if (_closed || !_accepting || !camera.isReady) return null;
    final request = _ocrFrameRequest ??= Completer<OcrFrame?>();
    try {
      return await request.future.timeout(const Duration(seconds: 2));
    } on TimeoutException {
      if (identical(_ocrFrameRequest, request)) _ocrFrameRequest = null;
      return null;
    }
  }

  void _cancelOcrFrameRequest() {
    final request = _ocrFrameRequest;
    _ocrFrameRequest = null;
    if (request != null && !request.isCompleted) request.complete(null);
  }

  // -------------------------------------------------------------------------
  // Canalización por frame
  // -------------------------------------------------------------------------

  Future<void> _onFrame(CameraImage image) async {
    final frameGeneration = _generation;
    if (!_accepting) return;
    final controller = camera.controller;
    if (controller == null) return;
    final ocrRequest = _ocrFrameRequest;
    if (ocrRequest != null) {
      _ocrFrameRequest = null;
      // El buffer es prestado: se copia ahora, antes de la detección.
      ocrRequest.complete(
        ocrFrameFromCameraImage(
          image,
          rotationDegrees: cameraImageRotation(controller),
        ),
      );
    }
    final trace = fusionTrace;
    final frame = trace?.acceptFrame();
    var startedUs = trace?.timeline.clock.nowUs ?? 0;
    final result = await detection.detect(
      image,
      rotationDegrees: cameraImageRotation(controller),
      onTraceEvent: trace == null
          ? null
          : (event) {
              if (frameGeneration != trace.generation) return;
              if (event == 'started') {
                startedUs = trace.timeline.clock.nowUs;
              } else if (event == 'error' || event == 'fatal_error') {
                trace.detectionError(frame!, startedUs);
              } else if (event == 'unavailable' ||
                  event == 'initialization_failed' ||
                  event == 'inactive') {
                trace.detectionUnavailable(event);
              } else {
                trace.detectionSkipped(event);
              }
            },
    );
    if (result == null) return;
    if (!_accept(result, frameGeneration, frame: frame, startedUs: startedUs) &&
        kDebugMode) {
      debugPrint(
        'NAVI-EYES.CameraLifecycle: generation=$_generation '
        'late inference ignored',
      );
    }
  }

  /// Procesa un resultado de YOLO de la sesión [generation] (público para
  /// los tests: la cámara real no existe en ellos). `false` si llegó tarde,
  /// de una sesión anterior, y se ignoró.
  @visibleForTesting
  bool acceptDetection(DetectionResult result, {required int generation}) =>
      _accept(result, generation);

  bool _accept(
    DetectionResult result,
    int frameGeneration, {
    FusionFrame? frame,
    int startedUs = 0,
  }) {
    final current = cameraResultBelongsToSession(
      frameGeneration: frameGeneration,
      currentGeneration: _generation,
      active: _accepting && !_closed,
    );
    if (!current) return false;
    final trace = fusionTrace;
    if (frame != null) trace!.detectionResult(frame, startedUs, result);
    if (result.orientedRgbFrame case final rgb?) {
      _tracedDepth?.nextFrame = frame;
      _tracedSegmentation?.nextFrame = frame;
      final depthSchedule = analysis.tryScheduleDepth(
        orientedRgb: rgb,
        width: result.frameWidth,
        height: result.frameHeight,
        generation: frameGeneration,
      );
      final segmentationSchedule = analysis.tryScheduleSegmentation(
        orientedRgb: rgb,
        width: result.frameWidth,
        height: result.frameHeight,
        generation: frameGeneration,
      );
      if (trace != null) {
        if (depthSchedule != DepthScheduleResult.accepted) {
          trace.depth = trace.depth.skipped(depthSchedule.name);
        }
        if (segmentationSchedule != SegmentationScheduleResult.accepted) {
          trace.segmentation = trace.segmentation.skipped(
            segmentationSchedule.name,
          );
        }
      }
    }
    final depth = analysis.latestDepth;
    final segmentation = analysis.latestSegmentation;
    final snapshot = mobility.update(
      objects: result.objects,
      frameWidth: result.frameWidth,
      frameHeight: result.frameHeight,
      generation: frameGeneration,
      timestamp: _now(),
      depth: depth,
      segmentation: segmentation,
      // El buffer es prestado: se mide ahora, antes del siguiente frame.
      exposure: switch (result.orientedRgbFrame) {
        final rgb? => measureFrameExposure(
          rgb,
          width: result.frameWidth,
          height: result.frameHeight,
        ),
        null => null,
      },
    );
    trafficLights.observe(result.objects, snapshot.timestamp);
    final assessments = hazardScorer.assessSnapshot(snapshot);
    hazardTrace?.recordHazardAssessments(
      snapshot,
      assessments,
      frame: frame,
      depthTimestamp: depth?.timestamp,
      segmentationTimestamp: segmentation?.timestamp,
      yoloPipeline: result.metrics.total,
    );
    _scene = SceneState(
      status: PerceptionStatus.running,
      generation: frameGeneration,
      updatedAt: snapshot.timestamp,
      detection: result,
      mobility: snapshot,
      assessments: assessments,
      depth: depth,
      segmentation: segmentation,
      trafficLight: trafficLights.current,
      trafficLightConflict: trafficLights.currentConflict,
    );
    onScene?.call(_scene);
    return true;
  }

  void _onDetectionError(String message) {
    _detectionError = message;
    if (!_closed) notifyListeners();
  }
}

/// Grados que hay que girar el frame para verlo derecho, según la
/// orientación del teléfono y del sensor.
int cameraImageRotation(CameraController controller) {
  const orientationDegrees = <DeviceOrientation, int>{
    DeviceOrientation.portraitUp: 0,
    DeviceOrientation.landscapeLeft: 90,
    DeviceOrientation.portraitDown: 180,
    DeviceOrientation.landscapeRight: 270,
  };
  final deviceDegrees =
      orientationDegrees[controller.value.deviceOrientation] ?? 0;
  final sensorDegrees = controller.description.sensorOrientation;
  if (controller.description.lensDirection == CameraLensDirection.front) {
    return (sensorDegrees + deviceDegrees) % 360;
  }
  return (sensorDegrees - deviceDegrees + 360) % 360;
}
