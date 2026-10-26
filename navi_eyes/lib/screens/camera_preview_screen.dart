import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';

import '../models/detected_object.dart';
import '../models/traffic_light_observation.dart';
import '../config/detection_config.dart';
import '../localization/detection_labels_es.dart';
import '../services/analysis/analysis_coordinator.dart';
import '../services/camera/camera_service.dart';
import '../services/detection/object_detection_service.dart';
import '../services/detection/overlay_transform.dart';
import '../services/hazard/hazard_alerts.dart';
import '../services/hazard/hazard_scorer.dart';
import '../services/hazard/scene_narrator.dart';
import '../services/hazard/hazard_trace.dart';
import '../services/location/location_settings_service.dart';
import '../services/mobility/frame_exposure.dart';
import '../services/mobility/mobility_perception.dart';
import '../services/fusion/fusion_trace_collector.dart';
import '../services/depth/depth_analysis_service.dart';
import '../services/segmentation/segmentation_analysis_service.dart';
import '../services/traffic_light/traffic_light_announcer.dart';
import '../theme/app_theme.dart';
import '../services/voice/voice_assistant.dart';
import '../services/voice/voice_commands.dart';
import '../widgets/navi_components.dart';
import '../widgets/voice_screen.dart';

class CameraPreviewScreen extends StatefulWidget {
  const CameraPreviewScreen({
    super.key,
    this.fusionTrace,
    this.hazardTrace,
    this.embedded = false,
    this.narratorConfig = const SceneNarratorConfig(),
    this.onAlert,
    this.lookingForTrafficLight = false,
  });

  /// Se abrió para mirar un semáforo («Mark, ¿cómo está el semáforo?»): el
  /// mensaje de entrada explica cómo apuntar la cámara.
  final bool lookingForTrafficLight;

  /// Vista incrustada en otra pantalla (la navegación): sin barra superior,
  /// con un panel compacto, sin anunciarse ni registrarse como pantalla de
  /// voz. La pantalla que la contiene le pasa sus órdenes con
  /// [CameraPreviewScreenState.handleVoiceCommand].
  final bool embedded;

  /// Ritmo de la narración continua (más espaciada durante la navegación).
  final SceneNarratorConfig narratorConfig;

  /// Se llama al emitir un aviso de peligro; [spoken] termina cuando Mark
  /// acaba de decirlo (o lo interrumpe otra frase).
  final void Function(HazardAlert alert, Future<void> spoken)? onAlert;

  /// Optional memory-only research observer; never starts recording.
  final FusionTraceCollector? fusionTrace;

  /// Registro F4 opcional del modo investigación; solo escribe mientras la
  /// sesión graba. Null en Explorar entorno.
  final HazardTraceSink? hazardTrace;

  @override
  State<CameraPreviewScreen> createState() => CameraPreviewScreenState();
}

class CameraPreviewScreenState extends State<CameraPreviewScreen>
    with WidgetsBindingObserver, VoiceScreen<CameraPreviewScreen> {
  @override
  bool get registersVoiceScreen => !widget.embedded;

  @override
  String get voiceScreenName => 'Explorar entorno';

  @override
  String get voiceScreenHelp =>
      'Estás en explorar entorno, con la cámara. '
      '${_alertsEnabled ? 'Te voy diciendo lo que hay delante y te aviso de '
                'personas, vehículos, postes, escalones o la calzada en tu '
                'camino, y de si el semáforo está en rojo, amarillo o verde. '
                'Para callarme, di: silencia los avisos.' : 'Los avisos están silenciados; para activarlos, di: activa los avisos.'} '
      'Para un resumen completo, di: qué hay frente a mí. Para saber el '
      'semáforo, di: cómo está el semáforo. Los huecos no los detecto: usa '
      'siempre tu bastón. Para salir, di volver.';

  @override
  String? get voiceEnterMessage => widget.embedded
      ? null
      : widget.lookingForTrafficLight
      ? 'Cámara abierta. Apunta el teléfono hacia el frente, un poco hacia '
            'arriba, y quédate quieto un momento: en cuanto vea el semáforo '
            'te diré de qué color está.'
      : 'Cámara abierta. Lleva el teléfono a la altura del pecho, mirando al '
            'frente. Te iré diciendo lo que hay delante, te avisaré de '
            'obstáculos en tu camino y del color de los semáforos.';

  /// Para la ayuda de la pantalla que la contiene.
  bool get alertsEnabled => _alertsEnabled;

  @override
  Future<bool> handleVoiceCommand(VoiceCommand command) async {
    switch (command.intent) {
      case VoiceIntent.describe:
        _describeEnvironment();
      case VoiceIntent.trafficLight:
        final message = trafficLightStatusMessage(
          _trafficLights.current,
          conflict: _trafficLights.currentConflict,
        );
        setState(() => _lastAlertText = message);
        unawaited(_speak(message));
      case VoiceIntent.muteAlerts:
        _setAlertsEnabled(false);
      case VoiceIntent.unmuteAlerts:
        _setAlertsEnabled(true);
      default:
        return false;
    }
    return true;
  }

  /// Avisos de peligro (F5) y narración continua de la escena. Activos por
  /// defecto; «silencia los avisos» calla los dos.
  bool _alertsEnabled = true;
  String? _lastAlertText;
  final HazardAlertManager _alerts = HazardAlertManager();
  late final SceneNarrator _narrator = SceneNarrator(widget.narratorConfig);

  /// Color de los semáforos que ve YOLO, según la red de semáforos.
  final TrafficLightAnnouncer _trafficLights = TrafficLightAnnouncer();

  /// Mark está diciendo un aviso (peligro o semáforo): el semáforo espera a
  /// que termine en vez de cortarlo.
  bool _urgentSpeaking = false;
  int _urgentSpeechId = 0;

  void _setAlertsEnabled(bool value) {
    setState(() => _alertsEnabled = value);
    _alerts.reset();
    _narrator.reset();
    _trafficLights.reset();
    unawaited(
      _speak(
        value
            ? 'Avisos activados. Te iré diciendo lo que hay delante.'
            : 'Avisos silenciados. Para activarlos, di: activa los avisos.',
      ),
    );
  }

  /// La narración no interrumpe a Mark mientras habla, escucha o conversa con
  /// la persona (le puede seguir hablando sin decir su nombre); los avisos de
  /// peligro sí.
  bool get _voiceFreeForNarration {
    final voice = voiceAssistant;
    return voice == null ||
        (!voice.inConversation &&
            (voice.activity == VoiceActivity.idle ||
                voice.listeningInBackground));
  }

  void _runAutomaticSpeech(
    MobilitySnapshot snapshot,
    List<HazardAssessment> assessments,
  ) {
    if (!_alertsEnabled) return;
    final alert = _alerts.evaluate(
      snapshot: snapshot,
      assessments: assessments,
      now: snapshot.timestamp,
    );
    if (alert != null) {
      _narrator.markSpoken(snapshot.timestamp);
      _announceAlert(alert);
      return;
    }
    // El semáforo va después de los peligros y antes de la narración: la
    // interrumpe, pero no corta un aviso que Mark esté diciendo.
    if (!_urgentSpeaking) {
      final light = _trafficLights.take(snapshot.timestamp);
      if (light != null) {
        _narrator.markSpoken(snapshot.timestamp);
        _announceAlert(
          HazardAlert(
            kind: HazardAlertKind.trafficLight,
            message: light.message,
          ),
          heavy: light.state == TrafficLightState.red,
        );
        return;
      }
    }
    if (!_voiceFreeForNarration) return;
    final narration = _narrator.evaluate(
      snapshot: snapshot,
      assessments: assessments,
      now: snapshot.timestamp,
    );
    if (narration != null) unawaited(_speak(narration));
  }

  /// Habla por Mark; sin asistente, por el lector de pantalla. Termina
  /// cuando acaba de decirlo.
  Future<void> _speak(String text) {
    final voice = voiceAssistant;
    if (voice != null) return voice.say(text);
    if (!mounted) return Future.value();
    return SemanticsService.sendAnnouncement(
      View.of(context),
      text,
      TextDirection.ltr,
    );
  }

  void _announceAlert(HazardAlert alert, {bool heavy = false}) {
    unawaited(switch (alert.kind) {
      HazardAlertKind.object ||
      HazardAlertKind.blocked ||
      HazardAlertKind.closeSurface => HapticFeedback.heavyImpact(),
      _ when heavy => HapticFeedback.heavyImpact(),
      _ => HapticFeedback.mediumImpact(),
    });
    setState(() => _lastAlertText = alert.message);
    final spoken = _speak(alert.message);
    final id = ++_urgentSpeechId;
    _urgentSpeaking = true;
    spoken.whenComplete(() {
      if (id == _urgentSpeechId) _urgentSpeaking = false;
    });
    widget.onAlert?.call(alert, spoken);
    unawaited(spoken);
  }

  late final CameraService _cameraService;
  late final ObjectDetectionService _detectionService;
  late final AnalysisCoordinator _analysisCoordinator;
  final ValueNotifier<DetectionResult?> _detectionResult = ValueNotifier(null);

  /// Proximidad, corredor y seguimiento (F1–F3), base de los avisos.
  final MobilityPerception _mobility = MobilityPerception();
  final ValueNotifier<MobilitySnapshot?> _mobilitySnapshot = ValueNotifier(
    null,
  );

  /// Riesgo heurístico por objeto (F4); los avisos (F5) usan su nivel.
  static const _hazardScorer = HazardScorer();
  String? _detectionError;
  String? _lastDescription;
  int _viewGeneration = 0;
  bool _acceptDetectionResults = true;
  TracedDepthAnalyzer? _tracedDepth;
  TracedSegmentationAnalyzer? _tracedSegmentation;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _detectionService = ObjectDetectionService(onFatalError: _onDetectionError);
    final trace = widget.fusionTrace;
    if (trace != null) {
      trace.startCamera(_viewGeneration);
      _tracedDepth = TracedDepthAnalyzer(DepthAnalysisService(), trace);
      _tracedSegmentation = TracedSegmentationAnalyzer(
        SegmentationAnalysisService(),
        trace,
      );
    }
    _analysisCoordinator =
        AnalysisCoordinator(
            depthAnalyzer: _tracedDepth,
            segmentationAnalyzer: _tracedSegmentation,
          )
          ..addListener(_onAnalysisChanged)
          ..startGeneration(_viewGeneration);
    _cameraService = CameraService()..addListener(_onCameraChanged);
    _cameraService.initialize(onFrame: _onFrame);
  }

  Future<void> _onFrame(CameraImage image) async {
    final frameGeneration = _viewGeneration;
    if (!_acceptDetectionResults) return;
    final controller = _cameraService.controller;
    if (controller == null) return;
    final trace = widget.fusionTrace;
    final frame = trace?.acceptFrame();
    var startedUs = trace?.timeline.clock.nowUs ?? 0;
    final result = await _detectionService.detect(
      image,
      rotationDegrees: _cameraImageRotation(controller),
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
    final currentGeneration = cameraResultBelongsToSession(
      frameGeneration: frameGeneration,
      currentGeneration: _viewGeneration,
      active: _acceptDetectionResults,
    );
    if (result != null && mounted && currentGeneration) {
      if (frame != null) trace!.detectionResult(frame, startedUs, result);
      if (result.orientedRgbFrame case final rgb?) {
        _tracedDepth?.nextFrame = frame;
        _tracedSegmentation?.nextFrame = frame;
        final depthSchedule = _analysisCoordinator.tryScheduleDepth(
          orientedRgb: rgb,
          width: result.frameWidth,
          height: result.frameHeight,
          generation: frameGeneration,
        );
        final segmentationSchedule = _analysisCoordinator
            .tryScheduleSegmentation(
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
      _detectionResult.value = result;
      final depth = _analysisCoordinator.latestDepth;
      final segmentation = _analysisCoordinator.latestSegmentation;
      final mobility = _mobility.update(
        objects: result.objects,
        frameWidth: result.frameWidth,
        frameHeight: result.frameHeight,
        generation: frameGeneration,
        timestamp: DateTime.now(),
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
      _mobilitySnapshot.value = mobility;
      _trafficLights.observe(result.objects, mobility.timestamp);
      final assessments = _hazardScorer.assessSnapshot(mobility);
      widget.hazardTrace?.recordHazardAssessments(
        mobility,
        assessments,
        frame: frame,
        depthTimestamp: depth?.timestamp,
        segmentationTimestamp: segmentation?.timestamp,
        yoloPipeline: result.metrics.total,
      );
      _runAutomaticSpeech(mobility, assessments);
      if (result.debugRgbFrame case final bytes?) {
        final size = DetectionConfig.inputSize;
        final rgba = Uint8List(size * size * 4);
        for (var source = 0, target = 0; source < bytes.length; source += 3) {
          rgba[target++] = bytes[source];
          rgba[target++] = bytes[source + 1];
          rgba[target++] = bytes[source + 2];
          rgba[target++] = 255;
        }
        ui.decodeImageFromPixels(
          rgba,
          size,
          size,
          ui.PixelFormat.rgba8888,
          _showDebugInputFrame,
        );
      }
    } else if (result != null && !currentGeneration && kDebugMode) {
      debugPrint(
        'NAVI-EYES.CameraLifecycle: generation=$_viewGeneration '
        'late inference ignored',
      );
    }
  }

  void _showDebugInputFrame(ui.Image image) {
    if (!mounted) {
      image.dispose();
      return;
    }
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          'DEBUG · Tensor RGB ${DetectionConfig.inputSize}×'
          '${DetectionConfig.inputSize}',
        ),
        content: AspectRatio(
          aspectRatio: 1,
          child: RawImage(image: image, fit: BoxFit.contain),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cerrar'),
          ),
        ],
      ),
    ).whenComplete(image.dispose);
  }

  int _cameraImageRotation(CameraController controller) {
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

  void _onCameraChanged() {
    if (mounted) setState(() {});
  }

  void _onAnalysisChanged() {
    if (mounted) setState(() {});
  }

  void _onDetectionError(String message) {
    if (mounted) setState(() => _detectionError = message);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // `inactive` no suspende la cámara: Android lo emite también mientras se
    // muestra un diálogo encima de la app (p. ej. el permiso de cámara la
    // primera vez), y suspender ahí interrumpía la inicialización en curso.
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _acceptDetectionResults = false;
      widget.fusionTrace?.suspendCamera();
      _viewGeneration++;
      _mobility.reset();
      _alerts.reset();
      _narrator.reset();
      _trafficLights.reset();
      _mobilitySnapshot.value = null;
      _analysisCoordinator.suspendGeneration(_viewGeneration);
      unawaited(_cameraService.suspend());
    } else if (state == AppLifecycleState.resumed) {
      _acceptDetectionResults = true;
      _viewGeneration++;
      _mobility.reset();
      _alerts.reset();
      _narrator.reset();
      _trafficLights.reset();
      widget.fusionTrace?.startCamera(_viewGeneration);
      _analysisCoordinator.startGeneration(_viewGeneration);
      unawaited(_cameraService.resume());
    }
  }

  @override
  void dispose() {
    _acceptDetectionResults = false;
    widget.fusionTrace?.suspendCamera();
    _viewGeneration++;
    WidgetsBinding.instance.removeObserver(this);
    _cameraService.removeListener(_onCameraChanged);
    _analysisCoordinator.removeListener(_onAnalysisChanged);
    _detectionResult.dispose();
    _mobilitySnapshot.dispose();
    unawaited(_shutdown());
    super.dispose();
  }

  Future<void> _shutdown() async {
    // Primero deja de entregar CameraImage; el intérprete se cierra después de
    // que una inferencia activa haya terminado.
    await _cameraService.close();
    _cameraService.dispose();
    _detectionService.dispose();
    await _analysisCoordinator.close();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.embedded) {
      return Semantics(
        label: 'Cámara activa con avisos de obstáculos.',
        explicitChildNodes: true,
        child: _buildContent(),
      );
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Explorar entorno')),
      body: SafeArea(
        top: false,
        child: Semantics(
          label:
              'Explorar entorno. Cámara trasera con reconocimiento de objetos.',
          explicitChildNodes: true,
          child: _buildContent(),
        ),
      ),
    );
  }

  Widget _buildContent() {
    switch (_cameraService.status) {
      case CameraServiceStatus.idle:
      case CameraServiceStatus.initializing:
      case CameraServiceStatus.stopping:
        return Center(
          child: Semantics(
            liveRegion: true,
            label: 'Iniciando cámara trasera.',
            excludeSemantics: true,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const CircularProgressIndicator(),
                const SizedBox(height: 16),
                Text(
                  'Iniciando cámara…',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ],
            ),
          ),
        );
      case CameraServiceStatus.ready:
        final controller = _cameraService.controller!;
        return Column(
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ColoredBox(
                    color: Colors.black,
                    child: _CameraViewport(
                      controller: controller,
                      resultListenable: _detectionResult,
                    ),
                  ),
                  const Positioned(left: 16, bottom: 16, child: _CameraBadge()),
                ],
              ),
            ),
            if (widget.embedded)
              _CompactAlertPanel(
                alertsEnabled: _alertsEnabled,
                onToggleAlerts: () => _setAlertsEnabled(!_alertsEnabled),
                lastAlert: _lastAlertText,
              )
            else
              ConstrainedBox(
                constraints: BoxConstraints(
                  // La cámara conserva la prioridad visual.
                  maxHeight: MediaQuery.sizeOf(context).height * 0.42,
                ),
                child: _EnvironmentPanel(
                  resultListenable: _detectionResult,
                  detectionError: _detectionError,
                  onDescribe: _describeEnvironment,
                  lastDescription: _lastDescription,
                  technicalDetails: _technicalDetails(),
                  alertsEnabled: _alertsEnabled,
                  onToggleAlerts: () => _setAlertsEnabled(!_alertsEnabled),
                  lastAlert: _lastAlertText,
                ),
              ),
          ],
        );
      case CameraServiceStatus.permissionDenied:
      case CameraServiceStatus.unavailable:
      case CameraServiceStatus.error:
        return _CameraErrorView(
          status: _cameraService.status,
          technicalMessage: _cameraService.errorMessage,
          onRetry: _cameraService.initialize,
        );
      case CameraServiceStatus.disposed:
        return const SizedBox.shrink();
    }
  }

  /// Resumen textual de las detecciones reales actuales. Se muestra y lo dice
  /// el asistente de voz (que usa TalkBack si está activo); sin asistente, se
  /// envía como anuncio de accesibilidad.
  void _describeEnvironment() {
    final description = describeDetections(_detectionResult.value?.objects);
    setState(() => _lastDescription = description);
    final voice = voiceAssistant;
    if (voice != null) {
      unawaited(voice.say(description));
      return;
    }
    SemanticsService.sendAnnouncement(
      View.of(context),
      description,
      TextDirection.ltr,
    );
  }

  List<Widget> _technicalDetails() => [
    if (DetectionConfig.showDevelopmentOverlay)
      ValueListenableBuilder<DetectionResult?>(
        valueListenable: _detectionResult,
        builder: (context, result, child) => Text(_metricsText(result)),
      ),
    if (DetectionConfig.showDevelopmentOverlay) ...[
      const SizedBox(height: 8),
      ValueListenableBuilder<MobilitySnapshot?>(
        valueListenable: _mobilitySnapshot,
        builder: (context, snapshot, child) => Text(
          [
            mobilityTechnicalSummary(snapshot),
            if (snapshot != null)
              hazardTechnicalSummary(_hazardScorer.assessSnapshot(snapshot)),
          ].join('\n'),
        ),
      ),
    ],
    if (_detectionError case final error?) ...[
      const SizedBox(height: 8),
      Text('Error de detección: $error'),
    ],
    if (kDebugMode) ...[
      const SizedBox(height: 8),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: _detectionService.requestDebugInputFrame,
          icon: const Icon(Icons.bug_report),
          label: const Text('Ver tensor RGB'),
        ),
      ),
    ],
  ];

  String _metricsText(DetectionResult? result) {
    if (result == null) return 'Cargando modelo y esperando detecciones…';
    final depth = _analysisCoordinator.latestDepth;
    final depthText = depth == null
        ? (_analysisCoordinator.depthError ?? 'Depth: esperando muestra')
        : 'Depth total: ${depth.totalTime.inMilliseconds} ms · '
              'proximidad relativa '
              'L:${depth.leftProximity.toStringAsFixed(2)} '
              'F:${depth.frontProximity.toStringAsFixed(2)} '
              'R:${depth.rightProximity.toStringAsFixed(2)}';
    final segmentation = _analysisCoordinator.latestSegmentation;
    final segmentationText = segmentation == null
        ? (_analysisCoordinator.segmentationError ??
              'SegFormer: esperando muestra')
        : () {
            final classes = segmentation.presentClasses.toList()
              ..sort((a, b) => b.coverage.compareTo(a.coverage));
            final summary = classes
                .take(3)
                .map(
                  (value) => '${value.name} ${(value.coverage * 100).round()}%',
                )
                .join(' · ');
            return 'SegFormer: ${segmentation.totalTime.inMilliseconds} ms'
                '${summary.isEmpty ? '' : ' · $summary'}';
          }();
    return 'LiteRT: ${result.metrics.tflite.inMilliseconds} ms · '
        'Color: ${result.metrics.colorAnalysis.inMilliseconds} ms · '
        'Pipeline: ${result.metrics.total.inMilliseconds} ms\n'
        'Rate: ${result.inferencesPerSecond.clamp(0, double.infinity).toStringAsFixed(1)} inf/s · '
        'Objetos: ${result.objects.length}\n$depthText\n$segmentationText';
  }
}

/// Texto con las detecciones agrupadas por zona (izquierda, frente, derecha).
/// No afirma ausencia de obstáculos: solo informa lo que el modelo detectó.
String describeDetections(List<DetectedObject>? objects) {
  if (objects == null) return 'El reconocimiento todavía se está preparando.';
  if (objects.isEmpty) return 'No se detectan objetos en este momento.';
  final parts = <String>[];
  for (final zone in [
    HorizontalPosition.center,
    HorizontalPosition.left,
    HorizontalPosition.right,
  ]) {
    final labels = _zoneObjects(objects, zone).map(_objectLabel).toSet();
    if (labels.isEmpty) continue;
    parts.add('${_zoneName(zone)}: ${labels.join(', ')}');
  }
  return '${parts.join('. ')}.';
}

List<DetectedObject> _zoneObjects(
  List<DetectedObject> objects,
  HorizontalPosition zone,
) =>
    objects.where((o) => o.horizontalPosition == zone).toList()
      ..sort((a, b) => b.confidence.compareTo(a.confidence));

String _objectLabel(DetectedObject object) {
  final light = object.trafficLight;
  if (light != null && light.state != TrafficLightState.unknown) {
    return light.spanishDescription;
  }
  final color = object.colorObservation;
  final name = spanishLabel(object.label);
  return color == null || color.spanishLabel == 'desconocido'
      ? name
      : '$name ${color.spanishLabel}';
}

String _zoneName(HorizontalPosition zone) => switch (zone) {
  HorizontalPosition.left => 'Izquierda',
  HorizontalPosition.center => 'Frente',
  HorizontalPosition.right => 'Derecha',
};

String _capitalized(String text) =>
    text.isEmpty ? text : text[0].toUpperCase() + text.substring(1);

class _CameraBadge extends StatelessWidget {
  const _CameraBadge();

  @override
  Widget build(BuildContext context) {
    final navi = NaviColors.of(context);
    return Semantics(
      label: 'Cámara activa',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: navi.cameraScrim,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.videocam_rounded, size: 16, color: navi.detectionBox),
            const SizedBox(width: 6),
            Text(
              'CÁMARA ACTIVA',
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: navi.onCameraScrim,
                fontWeight: FontWeight.w700,
                letterSpacing: 1,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Panel de la cámara incrustada: último aviso y activar/silenciar.
class _CompactAlertPanel extends StatelessWidget {
  const _CompactAlertPanel({
    required this.alertsEnabled,
    required this.onToggleAlerts,
    required this.lastAlert,
  });

  final bool alertsEnabled;
  final VoidCallback onToggleAlerts;
  final String? lastAlert;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return ColoredBox(
      color: scheme.surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
        child: Row(
          children: [
            Expanded(
              child: Text(
                lastAlert != null && alertsEnabled
                    ? 'Último aviso: $lastAlert'
                    : alertsEnabled
                    ? 'Avisos de obstáculos activos.'
                    : 'Avisos de obstáculos silenciados.',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: textTheme.bodyMedium,
              ),
            ),
            IconButton(
              tooltip: alertsEnabled
                  ? 'Silenciar avisos de obstáculos'
                  : 'Activar avisos de obstáculos',
              onPressed: onToggleAlerts,
              icon: Icon(
                alertsEnabled
                    ? Icons.notifications_active_outlined
                    : Icons.notifications_off_outlined,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EnvironmentPanel extends StatelessWidget {
  const _EnvironmentPanel({
    required this.resultListenable,
    required this.detectionError,
    required this.onDescribe,
    required this.lastDescription,
    required this.technicalDetails,
    required this.alertsEnabled,
    required this.onToggleAlerts,
    required this.lastAlert,
  });

  final ValueListenable<DetectionResult?> resultListenable;
  final String? detectionError;
  final VoidCallback onDescribe;
  final String? lastDescription;
  final List<Widget> technicalDetails;
  final bool alertsEnabled;
  final VoidCallback onToggleAlerts;

  /// Último aviso dicho por Mark. Sin liveRegion: ya se habló y el lector de
  /// pantalla lo repetiría.
  final String? lastAlert;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: ExcludeSemantics(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: scheme.outlineVariant,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Semantics(
              header: true,
              child: Text('Resumen del entorno', style: textTheme.titleMedium),
            ),
            const SizedBox(height: 8),
            if (detectionError != null) ...[
              const StateMessageCard(
                tone: StatusTone.warning,
                title: 'Reconocimiento no disponible',
                message:
                    'No se pudo analizar la imagen en este momento. La cámara '
                    'sigue activa; vuelve a abrir Explorar entorno para '
                    'intentarlo de nuevo.',
              ),
              const SizedBox(height: 12),
            ],
            ValueListenableBuilder<DetectionResult?>(
              valueListenable: resultListenable,
              builder: (context, result, _) => result == null
                  ? const StatusLine(
                      tone: StatusTone.loading,
                      text: 'Preparando reconocimiento…',
                    )
                  : _ZoneCards(objects: result.objects),
            ),
            const SizedBox(height: 12),
            if (lastAlert case final alert? when alertsEnabled) ...[
              StateMessageCard(
                tone: StatusTone.warning,
                title: 'Último aviso',
                message: alert,
              ),
              const SizedBox(height: 12),
            ],
            PrimaryActionButton(
              label: 'Describir entorno',
              icon: Icons.visibility_outlined,
              onPressed: onDescribe,
            ),
            const SizedBox(height: 8),
            if (lastDescription case final description?)
              Semantics(
                liveRegion: true,
                child: Text(
                  description,
                  textAlign: TextAlign.center,
                  style: textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              )
            else
              Text(
                'El resumen se lee en voz alta. También puedes decir: qué hay frente a mí.',
                textAlign: TextAlign.center,
                style: textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            const SizedBox(height: 4),
            SecondaryActionButton(
              label: alertsEnabled
                  ? 'Avisos y descripción automática activados. Tocar para '
                        'silenciar'
                  : 'Avisos y descripción automática silenciados. Tocar para '
                        'activar',
              icon: alertsEnabled
                  ? Icons.notifications_active_outlined
                  : Icons.notifications_off_outlined,
              onPressed: onToggleAlerts,
            ),
            const SizedBox(height: 8),
            TechnicalSection(children: technicalDetails),
          ],
        ),
      ),
    );
  }
}

class _ZoneCards extends StatelessWidget {
  const _ZoneCards({required this.objects});

  final List<DetectedObject> objects;

  @override
  Widget build(BuildContext context) {
    final cards = [
      for (final zone in HorizontalPosition.values)
        _ZoneCard(zone: zone, objects: _zoneObjects(objects, zone)),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        final scaled = MediaQuery.textScalerOf(context).scale(16) > 20;
        if (constraints.maxWidth < 360 || scaled) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < cards.length; i++) ...[
                if (i > 0) const SizedBox(height: 8),
                cards[i],
              ],
            ],
          );
        }
        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < cards.length; i++) ...[
                if (i > 0) const SizedBox(width: 8),
                Expanded(child: cards[i]),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _ZoneCard extends StatelessWidget {
  const _ZoneCard({required this.zone, required this.objects});

  final HorizontalPosition zone;
  final List<DetectedObject> objects;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final empty = objects.isEmpty;
    final title = empty
        ? 'Sin detecciones'
        : _capitalized(_objectLabel(objects.first));
    final extra = objects.length - 1;
    final subtitle = empty
        ? null
        : extra > 0
        ? 'y $extra más'
        : null;
    return Semantics(
      container: true,
      label:
          '${_zoneName(zone)}: '
          '${empty ? 'sin detecciones' : objects.map(_objectLabel).toSet().join(', ')}',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: empty ? scheme.surfaceContainerLow : scheme.secondaryContainer,
          borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
          border: Border.all(
            color: empty ? scheme.outlineVariant : scheme.primary,
            width: empty ? 1 : 1.5,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SectionOverline(_zoneName(zone)),
            const SizedBox(height: 4),
            Text(
              title,
              style: textTheme.titleSmall?.copyWith(
                color: empty ? scheme.onSurfaceVariant : scheme.onSurface,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (subtitle != null)
              Text(
                subtitle,
                style: textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _CameraViewport extends StatefulWidget {
  const _CameraViewport({
    required this.controller,
    required this.resultListenable,
  });

  final CameraController controller;
  final ValueListenable<DetectionResult?> resultListenable;

  @override
  State<_CameraViewport> createState() => _CameraViewportState();
}

class _CameraViewportState extends State<_CameraViewport> {
  DateTime? _lastOverlayLog;

  @override
  Widget build(BuildContext context) {
    final landscape =
        widget.controller.value.deviceOrientation ==
            DeviceOrientation.landscapeLeft ||
        widget.controller.value.deviceOrientation ==
            DeviceOrientation.landscapeRight;
    final previewSize = widget.controller.value.previewSize!;
    final fallbackFrameSize = landscape
        ? previewSize
        : Size(previewSize.height, previewSize.width);
    return ExcludeSemantics(
      child: ClipRect(
        child: ValueListenableBuilder<DetectionResult?>(
          valueListenable: widget.resultListenable,
          builder: (context, result, child) => LayoutBuilder(
            builder: (context, constraints) {
              final viewportSize = constraints.biggest;
              final frameSize = result == null
                  ? fallbackFrameSize
                  : Size(
                      result.frameWidth.toDouble(),
                      result.frameHeight.toDouble(),
                    );
              final transform = DetectionOverlayTransform.cover(
                frameSize: frameSize,
                viewportSize: viewportSize,
              );
              _logOverlay(result, transform);
              return Stack(
                clipBehavior: Clip.hardEdge,
                children: [
                  Positioned.fromRect(
                    rect: transform.previewRect,
                    child: CameraPreview(widget.controller),
                  ),
                  Positioned.fill(
                    child: CustomPaint(
                      painter: _DetectionOverlayPainter(
                        objects: DetectionConfig.showDevelopmentOverlay
                            ? result?.objects ?? const []
                            : const [],
                        transform: transform,
                        boxColor: NaviColors.of(context).detectionBox,
                        labelTextColor: NaviColors.of(
                          context,
                        ).detectionLabelText,
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  void _logOverlay(
    DetectionResult? result,
    DetectionOverlayTransform transform,
  ) {
    if (!kDebugMode || result == null || result.objects.isEmpty) return;
    final now = DateTime.now();
    if (_lastOverlayLog != null &&
        now.difference(_lastOverlayLog!) < const Duration(seconds: 2)) {
      return;
    }
    _lastOverlayLog = now;
    final object = result.objects.first;
    debugPrint(
      'NAVI-EYES.Overlay: previewRect=${transform.previewRect} '
      'frame=${result.frameWidth}x${result.frameHeight} '
      'object=${object.label} normalizedBox=${object.boundingBox} '
      'screenBox=${transform.screenBox(object.boundingBox)}',
    );
  }
}

class _DetectionOverlayPainter extends CustomPainter {
  const _DetectionOverlayPainter({
    required this.objects,
    required this.transform,
    required this.boxColor,
    required this.labelTextColor,
  });

  final List<DetectedObject> objects;
  final DetectionOverlayTransform transform;
  final Color boxColor;
  final Color labelTextColor;

  @override
  void paint(Canvas canvas, Size size) {
    // Solo cambia el estilo visual; la geometría sigue viniendo de
    // DetectionOverlayTransform sin modificaciones.
    final boxPaint = Paint()
      ..color = boxColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.5;
    final shadowPaint = Paint()
      ..color = const Color(0x99000000)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6;
    final labelPaint = Paint()..color = boxColor;
    for (final object in objects) {
      final box = transform.screenBox(object.boundingBox);
      if (box.isEmpty) continue;
      final rounded = RRect.fromRectAndRadius(box, const Radius.circular(10));
      canvas.drawRRect(rounded, shadowPaint);
      canvas.drawRRect(rounded, boxPaint);
      final color = object.colorObservation;
      final light = object.trafficLight;
      final colorText = light != null
          ? ' · ${light.pedestrian ? 'peatonal ' : ''}'
                '${light.state.spanishLabel} '
                '${(light.probability * 100).round()}%'
          : color == null
          ? ''
          : color.spanishLabel == 'desconocido'
          ? ' · color desconocido'
          : ' · ${color.spanishLabel} color '
                '${(color.confidence * 100).round()}%';
      final label =
          '${spanishLabel(object.label)} '
          '${(object.confidence * 100).round()}% '
          '${spanishHorizontalPosition(object.horizontalPosition)}'
          '$colorText';
      final textPainter = TextPainter(
        text: TextSpan(
          text: label,
          style: TextStyle(
            color: labelTextColor,
            fontSize: 13,
            fontWeight: FontWeight.w700,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '…',
      )..layout(maxWidth: math.max(0, size.width - 16));
      final labelSize = Size(textPainter.width + 16, textPainter.height + 8);
      final labelOrigin = transform.labelOrigin(box, labelSize);
      final labelRect = labelOrigin & labelSize;
      canvas.drawRRect(
        RRect.fromRectAndRadius(labelRect, const Radius.circular(8)),
        labelPaint,
      );
      textPainter.paint(canvas, labelOrigin + const Offset(8, 4));
    }
  }

  @override
  bool shouldRepaint(covariant _DetectionOverlayPainter oldDelegate) =>
      oldDelegate.objects != objects ||
      oldDelegate.transform != transform ||
      oldDelegate.boxColor != boxColor ||
      oldDelegate.labelTextColor != labelTextColor;
}

class _CameraErrorView extends StatelessWidget {
  const _CameraErrorView({
    required this.status,
    required this.technicalMessage,
    required this.onRetry,
  });

  final CameraServiceStatus status;
  final String? technicalMessage;
  final Future<void> Function({CameraFrameHandler? onFrame}) onRetry;

  @override
  Widget build(BuildContext context) {
    final permission = status == CameraServiceStatus.permissionDenied;
    final (title, message, icon) = switch (status) {
      CameraServiceStatus.permissionDenied => (
        'Permiso de cámara necesario',
        'NAVI-EYES necesita la cámara para identificar lo que está frente a '
            'ti. Al intentarlo de nuevo, permite el acceso a la cámara.',
        Icons.no_photography_outlined,
      ),
      CameraServiceStatus.unavailable => (
        'Cámara no disponible',
        'No se encontró una cámara trasera disponible en este dispositivo.',
        Icons.videocam_off_outlined,
      ),
      _ => (
        'No se pudo iniciar la cámara',
        'Intenta de nuevo. Si el problema continúa, cierra NAVI-EYES y vuelve '
            'a abrirla.',
        Icons.videocam_off_outlined,
      ),
    };
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              StateMessageCard(
                tone: permission ? StatusTone.warning : StatusTone.error,
                icon: icon,
                title: title,
                message: message,
                actions: [
                  PrimaryActionButton(
                    label: 'Reintentar cámara',
                    icon: Icons.refresh_rounded,
                    onPressed: () => onRetry(),
                  ),
                  if (permission)
                    SecondaryActionButton(
                      label: 'Abrir ajustes de la aplicación',
                      onPressed: () async {
                        try {
                          await const GeolocatorLocationSettingsService()
                              .openAppSettings();
                        } on Object {
                          /* Sin detalles de plataforma para el usuario. */
                        }
                      },
                    ),
                ],
              ),
              if (technicalMessage case final details?) ...[
                const SizedBox(height: 12),
                TechnicalSection(children: [Text(details)]),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
