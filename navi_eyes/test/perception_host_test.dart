import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/app/app_voice_commands.dart';
import 'package:navi_eyes/models/depth_observation.dart';
import 'package:navi_eyes/models/detected_object.dart';
import 'package:navi_eyes/models/location_observation.dart';
import 'package:navi_eyes/models/navigation_destination.dart' as nav;
import 'package:navi_eyes/models/place_search_result.dart';
import 'package:navi_eyes/models/segmentation_observation.dart';
import 'package:navi_eyes/models/traffic_light_observation.dart';
import 'package:navi_eyes/screens/camera_preview_screen.dart';
import 'package:navi_eyes/screens/navigation_screen.dart';
import 'package:navi_eyes/services/camera/camera_service.dart';
import 'package:navi_eyes/services/depth/depth_analysis_service.dart';
import 'package:navi_eyes/services/detection/litert_inference_bridge.dart';
import 'package:navi_eyes/services/detection/object_detection_service.dart';
import 'package:navi_eyes/services/fusion/fusion_trace_collector.dart';
import 'package:navi_eyes/services/hazard/hazard_trace.dart';
import 'package:navi_eyes/services/location/location_service.dart';
import 'package:navi_eyes/services/navigation/navigation_coordinator.dart';
import 'package:navi_eyes/services/navigation/place_search_service.dart';
import 'package:navi_eyes/services/navigation/routing_service.dart';
import 'package:navi_eyes/services/ocr/text_reader.dart';
import 'package:navi_eyes/services/perception/perception_engine.dart';
import 'package:navi_eyes/services/perception/perception_host.dart';
import 'package:navi_eyes/services/perception/scene_state.dart';
import 'package:navi_eyes/services/segmentation/segmentation_analysis_service.dart';
import 'package:navi_eyes/services/voice/listening_cue.dart';
import 'package:navi_eyes/services/voice/recognizer_beep.dart';
import 'package:navi_eyes/services/voice/speech_listener.dart';
import 'package:navi_eyes/services/voice/voice_assistant.dart';
import 'package:navi_eyes/services/voice/voice_commands.dart';
import 'package:navi_eyes/services/voice/voice_output.dart';

import 'support/mobility_fixtures.dart';

/// E2: una sola percepción para toda la app, compartida con leases.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('leases', () {
    late PerceptionHost host;

    setUp(() {
      host = PerceptionHost(
        engineFactory: _engine,
        releaseGrace: const Duration(milliseconds: 60),
        observeLifecycle: false,
      );
    });

    tearDown(() => host.dispose());

    test('un solo engine para todas las pantallas', () {
      expect(host.isActive, isFalse);
      final explore = host.acquire('explorar', preview: true);
      final navigation = host.acquire('navegación');
      expect(host.enginesCreated, 1);
      expect(identical(explore.engine, navigation.engine), isTrue);
      expect(host.leases.map((l) => l.owner), ['explorar', 'navegación']);
    });

    test('soltar el último lo cierra tras el margen, no antes', () async {
      final lease = host.acquire('explorar');
      final engine = lease.engine;
      lease.release();
      expect(host.isHeld, isFalse);
      expect(
        host.isActive,
        isTrue,
        reason: 'margen para la pantalla siguiente',
      );
      expect(engine.isClosed, isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(host.isActive, isFalse);
      expect(engine.isClosed, isTrue);
    });

    test('otra pantalla dentro del margen conserva el mismo engine', () async {
      final first = host.acquire('explorar');
      final engine = first.engine;
      first.release();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final second = host.acquire('navegación');
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(identical(second.engine, engine), isTrue);
      expect(engine.isClosed, isFalse);
      expect(host.enginesCreated, 1);
    });

    test('soltar dos veces no hace nada; un lease soltado no da engine', () {
      final lease = host.acquire('explorar');
      final other = host.acquire('navegación');
      lease
        ..release()
        ..release();
      expect(host.leases, [other]);
      expect(lease.released, isTrue);
      expect(() => lease.engine, throwsStateError);
    });

    test('keepAlive no abre la cámara si no estaba activa', () {
      expect(host.keepAlive('navegación'), isNull);
      expect(host.isActive, isFalse);
      host.acquire('explorar');
      final kept = host.keepAlive('navegación');
      expect(kept, isNotNull);
      expect(host.enginesCreated, 1);
    });

    test('solo la última pantalla con cámara la muestra y habla', () {
      final explore = host.acquire(
        'explorar',
        preview: true,
        speech: AutomaticSpeechMode.full,
      );
      final search = host.acquire('navegación');
      expect(explore.showsPreview, isTrue);
      expect(explore.speaksAutomatically, isTrue);
      expect(search.showsPreview, isFalse);
      expect(search.speaksAutomatically, isFalse);

      final route = host.acquire(
        'cámara de la navegación',
        preview: true,
        speech: AutomaticSpeechMode.full,
      );
      expect(route.showsPreview, isTrue);
      expect(route.speaksAutomatically, isTrue);
      expect(explore.showsPreview, isFalse, reason: 'nunca dos vistas previas');
      expect(explore.speaksAutomatically, isFalse, reason: 'nunca dos voces');

      route.release();
      expect(explore.showsPreview, isTrue);
      expect(explore.speaksAutomatically, isTrue);
    });

    test('cada escena llega a todas las pantallas que la usan', () {
      final a = host.acquire('explorar');
      final b = host.acquire('navegación');
      final seenA = <SceneState>[];
      final seenB = <SceneState>[];
      a.onScene = seenA.add;
      b.onScene = seenB.add;
      a.engine.acceptDetection(_result(const []), generation: 0);
      expect(seenA, hasLength(1));
      expect(seenB, hasLength(1));
      expect(identical(seenA.single, host.scene), isTrue);
    });

    test('pausar y reanudar la app suspende y reanuda la percepción', () {
      final lease = host.acquire('explorar');
      lease.engine.acceptDetection(_result(const []), generation: 0);
      host.didChangeAppLifecycleState(AppLifecycleState.inactive);
      expect(host.scene!.status, PerceptionStatus.running);
      host.didChangeAppLifecycleState(AppLifecycleState.paused);
      expect(host.scene!.status, PerceptionStatus.suspended);
      final suspendedGeneration = lease.engine.generation;
      host.didChangeAppLifecycleState(AppLifecycleState.resumed);
      expect(host.scene!.status, PerceptionStatus.starting);
      expect(lease.engine.generation, suspendedGeneration + 1);
      expect(host.enginesCreated, 1, reason: 'el mismo engine');
    });

    test('investigación: engine propio con sus trazas, cerrado al salir', () {
      final explore = host.acquire('explorar');
      final plain = explore.engine;
      final trace = FusionTraceCollector(sessionId: 'investigación');
      final sink = _HazardSink();
      final research = host.acquire(
        'investigación',
        preview: true,
        speech: AutomaticSpeechMode.full,
        fusionTrace: trace,
        hazardTrace: sink,
      );
      final traced = research.engine;
      expect(host.enginesCreated, 2);
      expect(plain.isClosed, isTrue);
      expect(identical(traced.fusionTrace, trace), isTrue);
      expect(identical(traced.hazardTrace, sink), isTrue);
      expect(trace.cameraActive, isTrue);

      research.release();
      // Sin margen: las trazas dejan de recibir frames al salir.
      expect(traced.isClosed, isTrue);
      expect(trace.cameraActive, isFalse);
      expect(explore.engine.fusionTrace, isNull);
      expect(host.enginesCreated, 3);
    });

    test('investigación sola: al salir se cierra en el acto', () {
      final trace = FusionTraceCollector(sessionId: 'investigación');
      final research = host.acquire('investigación', fusionTrace: trace);
      final engine = research.engine;
      research.release();
      expect(engine.isClosed, isTrue);
      expect(host.isActive, isFalse);
    });

    test('«lee el texto» toma el frame de la percepción activa', () async {
      final reader = TextReader();
      final withReader = PerceptionHost(
        engineFactory: _engine,
        releaseGrace: Duration.zero,
        textReader: reader,
        observeLifecycle: false,
      );
      addTearDown(withReader.dispose);
      expect(reader.hasCamera, isFalse);
      final lease = withReader.acquire('navegación');
      expect(reader.hasCamera, isTrue);
      // Sin cámara real no hay frame: responde con el error, sin colgarse.
      final spoken = <String>[];
      final result = await reader.readAloud((text) async => spoken.add(text));
      expect(result.status, TextReadStatus.failed);
      expect(spoken, [TextReader.errorMessage]);
      lease.release();
      expect(reader.hasCamera, isFalse);
    });
  });

  group('escenas obsoletas', () {
    final now = DateTime(2026, 10, 26, 12);
    SceneState scene({
      required DateTime updatedAt,
      List<DetectedObject>? objects,
    }) => SceneState(
      status: PerceptionStatus.running,
      generation: 0,
      updatedAt: updatedAt,
      detection: _result(objects ?? const []),
    );

    test('una escena reciente se describe', () {
      expect(
        describeScene(
          scene(
            updatedAt: now.subtract(const Duration(milliseconds: 500)),
            objects: [
              detected('chair', const Rect.fromLTRB(0.7, 0.5, 0.9, 0.9)),
            ],
          ),
          now,
        ),
        'Derecha: Silla.',
      );
    });

    test('al preguntar sí se dicen los objetos pequeños', () {
      final withLaptop = scene(
        updatedAt: now,
        objects: [
          detected('laptop', const Rect.fromLTRB(0.4, 0.5, 0.6, 0.7)),
          detected('cup', const Rect.fromLTRB(0.7, 0.5, 0.8, 0.6)),
        ],
      );
      expect(describeScene(withLaptop, now), contains('Computador portátil'));
      expect(describeScene(withLaptop, now), contains('Taza'));
      expect(
        findObjectMessage(withLaptop, now, parseVoiceCommand('¿hay una taza?')),
        'Sí, hay una taza a tu derecha.',
      );
    });

    test('una escena vieja nunca se describe como actual', () {
      final old = scene(
        updatedAt: now.subtract(const Duration(seconds: 3)),
        objects: [detected('person', const Rect.fromLTRB(0.4, 0.4, 0.6, 0.9))],
      );
      expect(describeScene(old, now), staleSceneMessage);
      expect(trafficLightQueryMessage(old, now), staleSceneMessage);
      final suspended = scene(
        updatedAt: now,
      ).withStatus(PerceptionStatus.suspended);
      expect(describeScene(suspended, now), staleSceneMessage);
    });

    test('sin resultados todavía: se está preparando', () {
      const empty = SceneState.initial();
      expect(describeScene(empty, now), contains('preparando'));
      expect(trafficLightQueryMessage(empty, now), startsWith('No veo'));
    });

    test('el semáforo reciente se dice con el mensaje de siempre', () {
      final light =
          detected(
            'traffic light',
            const Rect.fromLTRB(0.45, 0.05, 0.5, 0.15),
          ).copyWith(
            trafficLight: const TrafficLightObservation(
              state: TrafficLightState.red,
              probability: 0.9,
              probabilities: [],
            ),
          );
      final withLight = SceneState(
        status: PerceptionStatus.running,
        generation: 0,
        updatedAt: now,
        detection: _result([light]),
        trafficLight: light,
      );
      expect(
        trafficLightQueryMessage(withLight, now),
        trafficLightStatusMessageFor(light),
      );
    });

    test('«¿hay una persona en frente?» se entiende sin Gemini', () {
      VoiceCommand parse(String heard) => parseVoiceCommand(heard);
      for (final heard in [
        'dime si hay una persona en frente',
        '¿Hay alguien delante?',
        '¿ves alguna silla?',
        'hay carros a la derecha',
      ]) {
        expect(parse(heard).intent, VoiceIntent.findObject, reason: heard);
      }
      expect(parse('dime si hay una persona en frente').object, 'persona');
      // Sin una cosa que la cámara reconozca, sigue siendo describir.
      expect(parse('¿qué hay en frente?').intent, VoiceIntent.describe);
      expect(parse('¿qué hay en frente?').object, isNull);
    });

    test('responde si ve esa cosa y dónde, sin decir que no hay nada', () {
      String ask(String heard, List<DetectedObject> objects) =>
          findObjectMessage(
            scene(updatedAt: now, objects: objects),
            now,
            parseVoiceCommand(heard),
          );
      final front = detected('person', const Rect.fromLTRB(0.4, 0.3, 0.6, 0.9));
      final right = detected(
        'person',
        const Rect.fromLTRB(0.75, 0.3, 0.9, 0.9),
      );
      final chair = detected('chair', const Rect.fromLTRB(0.05, 0.5, 0.2, 0.9));

      expect(
        ask('dime si hay una persona en frente', [front, chair]),
        'Sí, hay una persona de frente.',
      );
      expect(
        ask('¿hay personas?', [front, right]),
        'Sí, veo 2 personas: de frente y a tu derecha.',
      );
      expect(
        ask('¿hay alguien en frente?', [right]),
        'De frente no, pero veo una persona a tu derecha.',
      );
      expect(
        ask('¿hay una persona?', [chair]),
        'No veo ninguna persona en la cámara ahora mismo.',
      );
      // Una escena vieja no se usa para responder.
      expect(
        findObjectMessage(
          scene(
            updatedAt: now.subtract(const Duration(seconds: 3)),
            objects: [front],
          ),
          now,
          parseVoiceCommand('¿hay una persona?'),
        ),
        staleSceneMessage,
      );
    });
  });

  testWidgets(
    'Explorar entorno → «llévame a…» → búsqueda → ruta: misma percepción',
    (tester) async {
      DateTime? clock;
      final reader = TextReader();
      final host = PerceptionHost(
        engineFactory: ({fusionTrace, hazardTrace}) => _engine(
          fusionTrace: fusionTrace,
          hazardTrace: hazardTrace,
          now: () => clock ?? DateTime.now(),
        ),
        textReader: reader,
      );
      final output = _Output();
      final voice = VoiceAssistant(
        cloud: output,
        system: output,
        screenReader: output,
        listener: _Listener(),
        cue: _Cue(),
        beepGuard: _Beep(),
        screenReaderActive: () => false,
        handsFree: false,
      );
      final platform = _Location();
      final coordinator = NavigationCoordinator(
        locationService: LocationService(platform: platform),
        routingService: FakeRoutingService(),
      );
      final navigatorKey = GlobalKey<NavigatorState>();
      voice.root = AppVoiceCommands(
        voice: voice,
        navigator: () => navigatorKey.currentState,
        currentLocation: () async =>
            LocationObservation.unavailable(timestamp: DateTime(2026)),
        textReader: reader,
        perception: host,
      );
      addTearDown(voice.dispose);
      addTearDown(coordinator.dispose);
      addTearDown(platform.dispose);

      Future<void> settle() async {
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigatorKey,
          builder: (context, child) => VoiceScope(
            voice: voice,
            child: TextReaderScope(
              reader: reader,
              child: PerceptionScope(host: host, child: child!),
            ),
          ),
          home: const Scaffold(body: Text('Inicio')),
        ),
      );

      // 1. Explorar entorno: abre la percepción, muestra la cámara y habla.
      unawaited(
        navigatorKey.currentState!.push(
          MaterialPageRoute<void>(builder: (_) => const CameraPreviewScreen()),
        ),
      );
      await settle();
      final engine = host.engine!;
      expect(host.enginesCreated, 1);
      final explore = tester.state<CameraPreviewScreenState>(
        find.byType(CameraPreviewScreen),
      );
      expect(explore.showsPreview, isTrue);
      expect(explore.speaksAutomatically, isTrue);

      // 2. «Llévame a…»: como lo hace Ethan, vuelve a Inicio y abre la
      //    navegación. La percepción no se cierra ni se recarga.
      navigatorKey.currentState!
        ..popUntil((route) => route.isFirst)
        ..push(
          MaterialPageRoute<void>(
            builder: (_) => NavigationScreen(
              coordinator: coordinator,
              searchService: _Search(),
              mapBuilder: (_) => const Text('Mapa de prueba'),
              autoLocate: false,
            ),
          ),
        );
      await settle();
      expect(
        find.byType(CameraPreviewScreen),
        findsNothing,
        reason: 'buscando: sin cámara visible',
      );
      expect(identical(host.engine, engine), isTrue);
      expect(engine.isClosed, isFalse);
      expect(host.enginesCreated, 1, reason: 'sin reiniciar cámara ni modelos');
      expect(host.leases.map((l) => l.owner), ['navegación']);
      expect(host.previewLease, isNull);
      // E3: buscando, la percepción solo puede decir avisos críticos.
      expect(host.speakerLease?.owner, 'navegación');
      expect(host.speakerLease?.speech, AutomaticSpeechMode.criticalOnly);

      // 3. Buscando, «¿qué hay frente a mí?» usa la percepción activa.
      engine.acceptDetection(
        _result([detected('chair', const Rect.fromLTRB(0.7, 0.5, 0.9, 0.9))]),
        generation: engine.generation,
      );
      unawaited(voice.handleHeard('¿qué hay frente a mí?'));
      await settle();
      expect(output.said.last, 'Derecha: Silla.');
      expect(find.byType(NavigationScreen), findsOneWidget);

      //    Una escena vieja no se describe como actual.
      clock = DateTime.now().subtract(const Duration(seconds: 5));
      engine.acceptDetection(
        _result([detected('person', const Rect.fromLTRB(0.4, 0.4, 0.6, 0.9))]),
        generation: engine.generation,
      );
      clock = null;
      unawaited(voice.handleHeard('¿qué hay frente a mí?'));
      await settle();
      expect(output.said.last, staleSceneMessage);
      unawaited(voice.handleHeard('¿cómo está el semáforo?'));
      await settle();
      expect(output.said.last, staleSceneMessage);

      //    «Lee el texto» también, sin salir de la navegación.
      expect(reader.hasCamera, isTrue);
      unawaited(voice.handleHeard('lee el texto'));
      await settle();
      expect(
        output.said.last,
        TextReader.errorMessage,
        reason: 'sin cámara real en el test no hay frame',
      );
      expect(find.byType(NavigationScreen), findsOneWidget);

      // 4. Ruta activa: la cámara incrustada reutiliza el mismo engine.
      coordinator.setDestination(
        nav.NavigationDestination(
          name: 'Biblioteca',
          latitude: 19.43,
          longitude: -99.13,
        ),
      );
      await coordinator.requestRoute();
      await coordinator.startNavigation();
      await settle();
      expect(find.byType(CameraPreviewScreen), findsOneWidget);
      final route = tester.state<CameraPreviewScreenState>(
        find.byType(CameraPreviewScreen),
      );
      expect(identical(route.perception, engine), isTrue);
      expect(host.enginesCreated, 1);
      expect(route.showsPreview, isTrue);
      expect(route.speaksAutomatically, isTrue);
      expect(host.leases.map((l) => l.owner), [
        'navegación',
        'cámara de la navegación',
      ]);

      // 5. Al detener la ruta, la percepción sigue mientras siga la pantalla.
      unawaited(coordinator.stopNavigation());
      await settle();
      expect(find.byType(CameraPreviewScreen), findsNothing);
      expect(identical(host.engine, engine), isTrue);

      await tester.pumpWidget(const SizedBox());
      await settle();
      host.dispose();
      expect(engine.isClosed, isTrue);
    },
  );

  testWidgets('dos cámaras en pantalla: solo la de arriba muestra la vista', (
    tester,
  ) async {
    final host = PerceptionHost(engineFactory: _engine);
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        builder: (context, child) => PerceptionScope(host: host, child: child!),
        home: const CameraPreviewScreen(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    final below = tester.state<CameraPreviewScreenState>(
      find.byType(CameraPreviewScreen),
    );
    expect(below.showsPreview, isTrue);
    unawaited(
      navigatorKey.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => const CameraPreviewScreen()),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    final states = tester
        .stateList<CameraPreviewScreenState>(
          find.byType(CameraPreviewScreen, skipOffstage: false),
        )
        .toList();
    expect(states, hasLength(2));
    expect(states.where((s) => s.showsPreview), hasLength(1));
    expect(states.where((s) => s.speaksAutomatically), hasLength(1));
    expect(below.showsPreview, isFalse);
    expect(host.enginesCreated, 1);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 300));
    host.dispose();
  });

  testWidgets('modo investigación: la pantalla usa su propio engine trazado', (
    tester,
  ) async {
    final host = PerceptionHost(engineFactory: _engine);
    final trace = FusionTraceCollector(sessionId: 'investigación');
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => PerceptionScope(host: host, child: child!),
        home: CameraPreviewScreen(fusionTrace: trace),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    final state = tester.state<CameraPreviewScreenState>(
      find.byType(CameraPreviewScreen),
    );
    expect(identical(state.perception.fusionTrace, trace), isTrue);
    expect(trace.cameraActive, isTrue);
    final engine = state.perception;
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 300));
    expect(engine.isClosed, isTrue, reason: 'sin margen tras investigación');
    expect(trace.cameraActive, isFalse);
    expect(host.isActive, isFalse);
    host.dispose();
  });
}

/// Mismo mensaje que da el anunciador de semáforos.
String trafficLightStatusMessageFor(DetectedObject light) =>
    trafficLightQueryMessage(
      SceneState(
        status: PerceptionStatus.running,
        generation: 0,
        updatedAt: DateTime(2026, 10, 26, 12),
        detection: _result([light]),
        trafficLight: light,
      ),
      DateTime(2026, 10, 26, 12),
    );

PerceptionEngine _engine({
  FusionTraceCollector? fusionTrace,
  HazardTraceSink? hazardTrace,
  DateTime Function()? now,
}) => PerceptionEngine(
  fusionTrace: fusionTrace,
  hazardTrace: hazardTrace,
  camera: CameraService(sessionFactory: const _NoCamera()),
  detectionFactory: (onFatalError) => ObjectDetectionService(
    onFatalError: onFatalError,
    inferenceBridge: _Bridge(),
  ),
  depthAnalyzer: _Depth(),
  segmentationAnalyzer: _Segmentation(),
  now: now,
);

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
    tflite: Duration.zero,
    postprocess: Duration.zero,
    boundingBoxTransform: Duration.zero,
    colorAnalysis: Duration.zero,
    total: Duration.zero,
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
  @override
  void recordHazardAssessments(
    snapshot,
    assessments, {
    frame,
    depthTimestamp,
    segmentationTimestamp,
    yoloPipeline,
  }) {}
}

class _Search implements PlaceSearchService {
  @override
  Future<List<PlaceSearchResult>> search(
    String query, {
    PlaceSearchLocation? location,
  }) async => const [];
}

class _Location implements LocationPlatform {
  final _positions = StreamController<RawLocation>.broadcast();

  RawLocation get _here => RawLocation(
    latitude: 19.4326,
    longitude: -99.1332,
    accuracyMeters: 5,
    speedMetersPerSecond: 0,
    headingDegrees: 0,
    headingAccuracyDegrees: 5,
    timestamp: DateTime.now(),
  );

  @override
  Future<bool> isServiceEnabled() async => true;

  @override
  Future<AppLocationPermission> checkPermission() async =>
      AppLocationPermission.whileInUse;

  @override
  Future<AppLocationPermission> requestPermission() async =>
      AppLocationPermission.whileInUse;

  @override
  Future<RawLocation> currentPosition() async => _here;

  @override
  Stream<RawLocation> positionStream() => _positions.stream;

  Future<void> dispose() => _positions.close();
}

class _Output implements VoiceOutput {
  final said = <String>[];

  @override
  Future<void> say(String text, {required VoiceLevelListener onLevel}) async =>
      said.add(text);

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}
}

class _Listener implements SpeechListener {
  @override
  Future<bool> start({
    required void Function(String words) onWords,
    required VoiceLevelListener onLevel,
    required void Function() onEnd,
    bool continuous = false,
  }) async => true;

  @override
  Future<void> stop() async {}

  @override
  Future<void> cancel() async {}
}

class _Cue implements ListeningCue {
  @override
  Future<void> play() async {}

  @override
  Future<void> dispose() async {}
}

class _Beep implements RecognizerBeepGuard {
  @override
  Future<void> mute({required bool music}) async {}

  @override
  Future<void> unmute() async {}
}
