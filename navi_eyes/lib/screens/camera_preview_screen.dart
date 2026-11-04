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
import '../services/camera/camera_service.dart';
import '../services/camera/torch.dart';
import '../services/detection/overlay_transform.dart';
import '../services/communication/automatic_announcements.dart';
import '../services/communication/speech_arbiter.dart';
import '../services/hazard/automatic_speech.dart';
import '../services/hazard/hazard_alerts.dart';
import '../services/hazard/hazard_scorer.dart';
import '../services/hazard/scene_narrator.dart';
import '../services/hazard/hazard_trace.dart';
import '../services/location/location_settings_service.dart';
import '../services/mobility/mobility_perception.dart';
import '../services/ocr/text_reader.dart';
import '../services/perception/perception_engine.dart';
import '../services/perception/perception_host.dart';
import '../services/perception/scene_state.dart';
import '../services/perception/visible_detections.dart';
import '../services/fusion/fusion_trace_collector.dart';
import '../services/traffic_light/traffic_light_announcer.dart';
import '../theme/app_theme.dart';
import '../services/voice/voice_assistant.dart';
import '../services/voice/object_words.dart';
import '../services/voice/voice_commands.dart';
import '../widgets/motion.dart';
import '../widgets/navi_components.dart';
import '../widgets/voice_orb.dart';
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
    this.readTextOnOpen = false,
    this.topOverlay,
    this.panelHeader,
    this.panelActions = const [],
    this.onVoiceCommand,
    this.extraHelp,
    this.announceEnter = true,
    this.withoutCameraNote,
  });

  /// Sin cámara, lo que sigue funcionando (p. ej. «solo las indicaciones de
  /// la ruta»); se muestra antes de [panelActions].
  final String? withoutCameraNote;

  /// Lo que va arriba, encima de la imagen de la cámara sin taparla
  /// (Explorar entorno: el peligro que se está avisando o la indicación de la
  /// ruta). Se mantiene aunque la cámara no esté disponible.
  final Widget? topOverlay;

  /// Lo primero del panel de abajo (Explorar entorno: el texto leído), para
  /// que no tape la cámara. También se muestra sin cámara.
  final Widget? panelHeader;

  /// Acciones extra del panel, después de «Describir entorno» (p. ej. las de
  /// la ruta activa). También se muestran sin cámara.
  final List<Widget> panelActions;

  /// Órdenes de voz que esta pantalla no atiende por sí misma (las de la
  /// ruta); `true` si se atendieron.
  final Future<bool> Function(VoiceCommand command)? onVoiceCommand;

  /// Ayuda adicional (p. ej. lo que se puede pedir durante la ruta).
  final String? extraHelp;

  /// Decir el mensaje de entrada (no si se abre directamente la búsqueda
  /// de destino, que tiene el suyo).
  final bool announceEnter;

  /// Se abrió con «Ethan, lee el texto» sin cámara abierta: explica cómo
  /// apuntar y, con la cámara lista, lee el texto que ve.
  final bool readTextOnOpen;

  /// Se abrió para mirar un semáforo («Ethan, ¿cómo está el semáforo?»): el
  /// mensaje de entrada explica cómo apuntar la cámara.
  final bool lookingForTrafficLight;

  /// Vista incrustada en otra pantalla (la navegación): sin barra superior,
  /// con un panel compacto, sin anunciarse ni registrarse como pantalla de
  /// voz. La pantalla que la contiene le pasa sus órdenes con
  /// [CameraPreviewScreenState.handleVoiceCommand].
  final bool embedded;

  /// Ritmo de la narración continua (más espaciada durante la navegación).
  final SceneNarratorConfig narratorConfig;

  /// Se llama al emitir un aviso de peligro; [spoken] termina cuando Ethan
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
      'semáforo, di: cómo está el semáforo. Para leer un letrero o una hoja, '
      'apunta hacia el texto y di: lee el texto. Los huecos no los detecto: usa '
      'siempre tu bastón. Para salir, di volver.'
      '${widget.extraHelp == null ? '' : ' ${widget.extraHelp}'}';

  @override
  String? get voiceEnterMessage => widget.embedded || !widget.announceEnter
      ? null
      : widget.readTextOnOpen
      ? 'Cámara abierta. Apunta el teléfono hacia el texto y quédate quieto '
            'un momento.'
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
      case VoiceIntent.findObject:
        final message = findObjectMessage(
          _lease.engine.scene,
          DateTime.now(),
          command,
        );
        setState(() => _lastDescription = message);
        unawaited(_speak(message));
      case VoiceIntent.trafficLight:
        final message = trafficLightQueryMessage(
          _lease.engine.scene,
          DateTime.now(),
        );
        setState(() => _lastAlertText = message);
        unawaited(_speak(message));
      case VoiceIntent.muteAlerts:
        _setAlertsEnabled(false);
      case VoiceIntent.unmuteAlerts:
        _setAlertsEnabled(true);
      default:
        return await widget.onVoiceCommand?.call(command) ?? false;
    }
    return true;
  }

  @override
  void didUpdateWidget(CameraPreviewScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Al empezar o terminar la ruta cambia el ritmo de la narración.
    _lease.narratorConfig = widget.narratorConfig;
  }

  /// Avisos de peligro (F5) y narración continua de la escena. Activos por
  /// defecto; «silencia los avisos» calla los dos. Lo que la cámara dice sola
  /// lo decide [AutomaticAnnouncements] (de toda la app) y suena por el
  /// árbitro de voz; esta pantalla solo dice si está activo y muestra el
  /// último aviso.
  bool get _alertsEnabled => _lease.alertsEnabled;
  String? _lastAlertText;

  void _setAlertsEnabled(bool value) {
    setState(() => _lease.alertsEnabled = value);
    _lease.requestAnnouncementReset();
    unawaited(
      _speak(
        value
            ? 'Avisos activados. Te iré diciendo lo que hay delante.'
            : 'Avisos silenciados. Para activarlos, di: activa los avisos.',
      ),
    );
  }

  Future<void> _toggleTorch() async {
    final on = !_host!.torchOn;
    final done = await _host!.setTorch(on);
    if (!mounted) return;
    unawaited(
      _speak(
        !on
            ? torchOffMessage
            : done
            ? torchOnMessage
            : torchFailedMessage,
      ),
    );
  }

  /// Habla por Ethan; sin asistente, por el lector de pantalla. Termina
  /// cuando acaba de decirlo.
  Future<void> _speak(String text) {
    final voice = voiceAssistant;
    if (voice != null) return voice.say(text);
    return _announceWithoutVoice(text);
  }

  Future<void> _announceWithoutVoice(String text) {
    if (!mounted) return Future.value();
    return SemanticsService.sendAnnouncement(
      View.of(context),
      text,
      TextDirection.ltr,
    );
  }

  /// La cámara emitió un aviso (peligro o semáforo) por esta pantalla.
  void _onAlert(HazardAlert alert, Future<void> spoken) {
    if (!mounted) return;
    setState(() => _lastAlertText = alert.message);
    widget.onAlert?.call(alert, spoken);
  }

  /// La percepción compartida de la app (cámara, YOLO, Depth, SegFormer,
  /// movilidad y riesgo). Esta pantalla la usa con un lease: al salir lo
  /// suelta y, si otra pantalla la toma enseguida, la cámara y los modelos
  /// siguen cargados. Sin [PerceptionScope] (pantalla montada sola) usa un
  /// host propio, con sus propios avisos, que se cierra con ella.
  late PerceptionLease _lease;
  PerceptionHost? _ownHost;
  AutomaticAnnouncements? _ownAnnouncements;
  PerceptionHost? _host;
  bool _perceptionAcquired = false;

  /// La percepción que usa esta pantalla, para quien la contiene (y los
  /// tests).
  PerceptionEngine get perception => _lease.engine;

  /// Esta pantalla muestra la cámara (si otra la tomó, deja de mostrarla:
  /// nunca hay dos vistas previas sobre el mismo controlador).
  bool get showsPreview => _lease.showsPreview;

  /// Esta pantalla dice los avisos y la narración (solo una a la vez).
  bool get speaksAutomatically => _lease.speaksAutomatically;

  /// Lo que se dibuja: el último resultado de YOLO y la movilidad.
  final ValueNotifier<DetectionResult?> _detectionResult = ValueNotifier(null);

  /// Cajas sobre la cámara: solo las más relevantes ([visibleDetections]);
  /// todas siguen en la escena. En el modo investigación se ven todas.
  final ValueNotifier<List<DetectedObject>> _visibleObjects = ValueNotifier(
    const [],
  );

  /// Lo que se marca sobre la cámara: solo lo que importa para moverse
  /// ([isMobilityRelevant]), lo mismo que Ethan dice por su cuenta. En el modo
  /// investigación se marca todo.
  List<DetectedObject> _visibleFor(SceneState scene) =>
      widget.fusionTrace != null || widget.hazardTrace != null
      ? scene.objects
      : [
          for (final object in visibleDetections(scene))
            if (isMobilityRelevant(object.label)) object,
        ];
  final ValueNotifier<MobilitySnapshot?> _mobilitySnapshot = ValueNotifier(
    null,
  );
  String? _lastDescription;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_perceptionAcquired) return;
    _perceptionAcquired = true;
    final reader = TextReaderScope.read(context);
    var host = PerceptionScope.maybeOf(context);
    if (host == null) {
      host = _ownHost = PerceptionHost(
        releaseGrace: Duration.zero,
        textReader: reader,
        observeLifecycle: false,
      );
      final voice = voiceAssistant;
      _ownAnnouncements = AutomaticAnnouncements(
        host: host,
        arbiter:
            voice?.speech ??
            SpeechArbiter(
              speak: (text, {required listenAfter, turn}) =>
                  _announceWithoutVoice(text),
            ),
        voiceFree: () => voiceFreeForNarration(voiceAssistant),
        observeLifecycle: false,
      );
    }
    _host = host;
    _lease =
        host.acquire(
            widget.fusionTrace != null || widget.hazardTrace != null
                ? 'investigación'
                : widget.embedded
                ? 'cámara de la navegación'
                : 'explorar entorno',
            preview: true,
            speech: AutomaticSpeechMode.full,
            narratorConfig: widget.narratorConfig,
            fusionTrace: widget.fusionTrace,
            hazardTrace: widget.hazardTrace,
          )
          ..onScene = _onScene
          ..onAlert = _onAlert;
    host.addListener(_onPerceptionChanged);
    // Los avisos más comunes se traen ya con la voz de Ethan: al llegar el
    // peligro suenan sin esperar a la red.
    voiceAssistant?.prepareSpeech(announcementPhrases());
    // Si otra pantalla ya la usaba, se dibuja su última escena mientras llega
    // la siguiente (solo si es reciente).
    final scene = _lease.engine.scene;
    if (scene.isFresh(DateTime.now())) {
      _visibleObjects.value = _visibleFor(scene);
      _detectionResult.value = scene.detection;
      _mobilitySnapshot.value = scene.mobility;
    }
    if (reader != null && widget.readTextOnOpen) {
      unawaited(_readTextWhenReady(reader));
    }
  }

  /// Abierta por «lee el texto»: espera la cámara, a que Ethan termine de decir
  /// cómo apuntar y un momento para que se ajusten el enfoque y la luz.
  Future<void> _readTextWhenReady(TextReader reader) async {
    final opened = DateTime.now();
    while (mounted) {
      final waited = DateTime.now().difference(opened);
      final speaking =
          voiceAssistant?.activity == VoiceActivity.speaking &&
          waited < const Duration(seconds: 8);
      if (_lease.engine.camera.isReady &&
          waited >= const Duration(milliseconds: 1500) &&
          !speaking) {
        await reader.readAloud(_speak);
        return;
      }
      if (waited > const Duration(seconds: 15)) {
        await _speak(TextReader.errorMessage);
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
  }

  /// Cada escena nueva: se dibuja (lo que se dice lo decide
  /// [AutomaticAnnouncements]).
  void _onScene(SceneState scene) {
    if (!mounted) return;
    final result = scene.detection!;
    _visibleObjects.value = _visibleFor(scene);
    _detectionResult.value = result;
    _mobilitySnapshot.value = scene.mobility;
    if (!_lease.speaksAutomatically) return;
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

  /// Cambió la cámara, Depth/SegFormer, hubo un error de YOLO o cambió qué
  /// pantalla muestra la cámara: se redibuja.
  void _onPerceptionChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // La cámara la suspende y reanuda el host y lo que se dice se reinicia en
    // AutomaticAnnouncements; aquí solo se limpia lo dibujado. `inactive` no
    // cuenta (diálogos del sistema).
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _ownHost?.didChangeAppLifecycleState(state);
      _ownAnnouncements?.didChangeAppLifecycleState(state);
      _mobilitySnapshot.value = null;
    } else if (state == AppLifecycleState.resumed) {
      _ownHost?.didChangeAppLifecycleState(state);
      _ownAnnouncements?.didChangeAppLifecycleState(state);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _host?.removeListener(_onPerceptionChanged);
    _lease.release();
    _ownAnnouncements?.dispose();
    _ownHost?.dispose();
    _detectionResult.dispose();
    _visibleObjects.dispose();
    _mobilitySnapshot.dispose();
    super.dispose();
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
    final camera = _lease.engine.camera;
    switch (camera.status) {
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
        final controller = camera.controller!;
        return Column(
          children: [
            ?widget.topOverlay,
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ColoredBox(
                    color: Colors.black,
                    child: _lease.showsPreview
                        ? _CameraViewport(
                            controller: controller,
                            resultListenable: _detectionResult,
                            visibleObjects: _visibleObjects,
                          )
                        : const SizedBox.expand(),
                  ),
                  const Positioned(left: 16, bottom: 16, child: _CameraBadge()),
                  // La linterna es opcional y solo se ofrece de noche (o si
                  // quedó encendida, para poder apagarla).
                  if (_host!.torchOn || torchAvailableAt(DateTime.now()))
                    Positioned(
                      right: 16,
                      top: 16,
                      child: _TorchButton(
                        on: _host!.torchOn,
                        onPressed: _toggleTorch,
                      ),
                    ),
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
                  maxHeight:
                      MediaQuery.sizeOf(context).height *
                      panelMaxHeightFraction,
                ),
                child: _EnvironmentPanel(
                  resultListenable: _detectionResult,
                  detectionError: _lease.engine.detectionError,
                  onDescribe: _describeEnvironment,
                  lastDescription: _lastDescription,
                  technicalDetails: _technicalDetails(),
                  extraActions: widget.panelActions,
                  header: widget.panelHeader,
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
        final error = _CameraErrorView(
          status: camera.status,
          technicalMessage: camera.errorMessage,
          onRetry: camera.initialize,
        );
        if (widget.topOverlay == null &&
            widget.panelHeader == null &&
            widget.panelActions.isEmpty) {
          return error;
        }
        return _WithoutCamera(
          overlay: widget.topOverlay,
          header: widget.panelHeader,
          note: widget.withoutCameraNote,
          actions: widget.panelActions,
          child: error,
        );
      case CameraServiceStatus.disposed:
        return const SizedBox.shrink();
    }
  }

  /// Resumen textual de las detecciones reales actuales. Se muestra y lo dice
  /// el asistente de voz (que usa TalkBack si está activo); sin asistente, se
  /// envía como anuncio de accesibilidad.
  void _describeEnvironment() {
    final description = describeScene(_lease.engine.scene, DateTime.now());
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
              hazardTechnicalSummary(
                PerceptionEngine.hazardScorer.assessSnapshot(snapshot),
              ),
          ].join('\n'),
        ),
      ),
    ],
    if (_lease.engine.detectionError case final error?) ...[
      const SizedBox(height: 8),
      Text('Error de detección: $error'),
    ],
    if (kDebugMode) ...[
      const SizedBox(height: 8),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: _lease.engine.detection.requestDebugInputFrame,
          icon: const Icon(Icons.bug_report),
          label: const Text('Ver tensor RGB'),
        ),
      ),
    ],
  ];

  String _metricsText(DetectionResult? result) {
    if (result == null) return 'Cargando modelo y esperando detecciones…';
    final depth = _lease.engine.analysis.latestDepth;
    final depthText = depth == null
        ? (_lease.engine.analysis.depthError ?? 'Depth: esperando muestra')
        : 'Depth total: ${depth.totalTime.inMilliseconds} ms · '
              'proximidad relativa '
              'L:${depth.leftProximity.toStringAsFixed(2)} '
              'F:${depth.frontProximity.toStringAsFixed(2)} '
              'R:${depth.rightProximity.toStringAsFixed(2)}';
    final segmentation = _lease.engine.analysis.latestSegmentation;
    final segmentationText = segmentation == null
        ? (_lease.engine.analysis.segmentationError ??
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

/// Lo que se dice cuando la escena ya no es reciente: nunca se describe una
/// escena vieja como si fuera lo que hay delante ahora.
const staleSceneMessage =
    'Todavía no tengo una imagen reciente de la cámara. Pregúntame de nuevo '
    'en un momento.';

/// «¿Qué hay frente a mí?» sobre la escena de la percepción: solo si es
/// reciente.
String describeScene(SceneState scene, DateTime now) {
  if (!scene.hasResult) return describeDetections(null);
  if (!scene.isFresh(now)) return staleSceneMessage;
  return describeDetections(scene.objects);
}

/// «¿Hay una persona en frente?» sobre la escena: sí y dónde, o que la
/// cámara no la ve. Nunca dice que no hay nada ni que el camino está libre:
/// la cámara puede no ver algo.
String findObjectMessage(SceneState scene, DateTime now, VoiceCommand command) {
  final word = command.object ?? '';
  final label = objectLabelFor(normalizeSpeech(word).trim());
  final names = label == null ? null : objectNames[label];
  if (label == null || names == null) {
    return 'No sé reconocer eso con la cámara. ${describeScene(scene, now)}';
  }
  if (!scene.hasResult) return describeDetections(null);
  if (!scene.isFresh(now)) return staleSceneMessage;
  final found = scene.objects.where((o) => o.label == label).toList();
  final asked = _askedZone(command.raw);
  if (found.isEmpty) {
    return 'No veo ${names.none} en la cámara ahora mismo.';
  }
  final zones = [
    for (final zone in [
      HorizontalPosition.center,
      HorizontalPosition.left,
      HorizontalPosition.right,
    ])
      if (found.any((o) => o.horizontalPosition == zone)) zone,
  ];
  final where = zones.map(_whereName).join(' y ');
  if (asked != null && !zones.contains(asked)) {
    return '${_capitalized(_whereName(asked))} no, pero veo '
        '${found.length == 1 ? names.one : '${found.length} ${names.many}'} '
        '$where.';
  }
  return found.length == 1
      ? 'Sí, hay ${names.one} $where.'
      : 'Sí, veo ${found.length} ${names.many}: $where.';
}

/// El lado por el que se preguntó («en frente», «a la derecha»), si lo hay.
HorizontalPosition? _askedZone(String raw) {
  final text = normalizeSpeech(raw);
  if (RegExp(r'\b(frente|enfrente|delante|adelante)\b').hasMatch(text)) {
    return HorizontalPosition.center;
  }
  if (RegExp(r'\bizquierda\b').hasMatch(text)) return HorizontalPosition.left;
  if (RegExp(r'\bderecha\b').hasMatch(text)) return HorizontalPosition.right;
  return null;
}

String _whereName(HorizontalPosition zone) => switch (zone) {
  HorizontalPosition.left => 'a tu izquierda',
  HorizontalPosition.center => 'de frente',
  HorizontalPosition.right => 'a tu derecha',
};

/// «¿Cómo está el semáforo?» sobre la escena: solo si es reciente.
String trafficLightQueryMessage(SceneState scene, DateTime now) {
  if (scene.hasResult && !scene.isFresh(now)) return staleSceneMessage;
  return trafficLightStatusMessage(
    scene.trafficLight,
    conflict: scene.trafficLightConflict,
    unlitSeen: scene.objects.any((o) => o.label == 'traffic light'),
  );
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

/// Panel de abajo con el alto del panel de Ethan reservado debajo, fuera del
/// desplazamiento: Ethan aparece encima mientras habla o escucha y antes
/// tapaba lo último (p. ej. «Mapa para acompañantes»).
///
/// El espacio solo se reserva mientras Ethan ocupa el borde
/// ([VoicePanel.occupies]); si no, quedaba una franja vacía. Se suelta
/// cuando el panel ya se escondió, para que no tape nada al irse.
class _AboveVoicePanel extends StatefulWidget {
  const _AboveVoicePanel({required this.child});

  final Widget child;

  /// El panel espera [VoicePanel.hideDelay] y tarda en bajar.
  static const release = Duration(milliseconds: 1500 + 360);

  @override
  State<_AboveVoicePanel> createState() => _AboveVoicePanelState();
}

class _AboveVoicePanelState extends State<_AboveVoicePanel> {
  bool _reserved = false;
  Timer? _release;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final voice = VoiceScope.maybeOf(context);
    if (voice != null && VoicePanel.occupies(voice)) {
      _release?.cancel();
      _release = null;
      _reserved = true;
    } else if (_reserved && _release == null) {
      _release = Timer(_AboveVoicePanel.release, () {
        _release = null;
        if (mounted) setState(() => _reserved = false);
      });
    }
  }

  @override
  void dispose() {
    _release?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Flexible(child: widget.child),
      AnimatedContainer(
        duration: Motion.enabled(context)
            ? const Duration(milliseconds: 300)
            : Duration.zero,
        curve: Curves.easeOut,
        height: _reserved ? VoicePanel.overlap : 0,
      ),
    ],
  );
}

/// Alto máximo del panel de abajo (fracción de la pantalla); el resto es la
/// cámara. Era 0,42: en la prueba la vista de la cámara quedaba corta. El
/// panel se desplaza si su contenido no cabe.
const panelMaxHeightFraction = 0.32;

/// Sin cámara (sin permiso, sin cámara o con error): el mensaje de siempre
/// y, si la hay, la ruta y sus acciones, que siguen funcionando.
class _WithoutCamera extends StatelessWidget {
  const _WithoutCamera({
    required this.overlay,
    required this.header,
    required this.note,
    required this.actions,
    required this.child,
  });

  final Widget? overlay;
  final Widget? header;
  final String? note;
  final List<Widget> actions;
  final Widget child;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (overlay case final banner?)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
          child: banner,
        ),
      Expanded(child: child),
      if (actions.isNotEmpty || header != null)
        ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight:
                MediaQuery.sizeOf(context).height * panelMaxHeightFraction,
          ),
          child: _AboveVoicePanel(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ?header,
                  if (note case final text?) ...[
                    StatusLine(
                      tone: StatusTone.warning,
                      text: text,
                      liveRegion: false,
                    ),
                    const SizedBox(height: 12),
                  ],
                  ...actions,
                ],
              ),
            ),
          ),
        ),
    ],
  );
}

/// Encender o apagar la linterna de la cámara.
class _TorchButton extends StatelessWidget {
  const _TorchButton({required this.on, required this.onPressed});

  final bool on;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final navi = NaviColors.of(context);
    return Material(
      color: navi.cameraScrim,
      shape: const CircleBorder(),
      child: IconButton(
        iconSize: 28,
        tooltip: on ? 'Apagar linterna' : 'Encender linterna',
        onPressed: onPressed,
        icon: Icon(
          on ? Icons.flashlight_on_rounded : Icons.flashlight_off_rounded,
          color: on ? navi.detectionBox : navi.onCameraScrim,
        ),
      ),
    );
  }
}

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
    this.extraActions = const [],
    this.header,
  });

  /// Acciones de la pantalla que contiene la cámara (la ruta activa).
  final List<Widget> extraActions;

  /// Lo primero del panel (el texto leído).
  final Widget? header;

  final ValueListenable<DetectionResult?> resultListenable;
  final String? detectionError;
  final VoidCallback onDescribe;
  final String? lastDescription;
  final List<Widget> technicalDetails;
  final bool alertsEnabled;
  final VoidCallback onToggleAlerts;

  /// Último aviso dicho por Ethan. Sin liveRegion: ya se habló y el lector de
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
      child: _AboveVoicePanel(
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
              ?header,
              Semantics(
                header: true,
                child: Text(
                  'Resumen del entorno',
                  style: textTheme.titleMedium,
                ),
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
              if (extraActions.isNotEmpty) ...[
                const SizedBox(height: 12),
                ...extraActions,
                const SizedBox(height: 12),
              ],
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
    required this.visibleObjects,
  });

  final CameraController controller;
  final ValueListenable<DetectionResult?> resultListenable;

  /// Se actualiza junto con [resultListenable] (antes que él).
  final ValueListenable<List<DetectedObject>> visibleObjects;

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
                        objects:
                            DetectionConfig.showDevelopmentOverlay &&
                                result != null
                            ? widget.visibleObjects.value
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
