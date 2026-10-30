import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart' hide NavigationDestination;
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/models/depth_observation.dart';
import 'package:navi_eyes/models/navigation_destination.dart';
import 'package:navi_eyes/models/segmentation_observation.dart';
import 'package:navi_eyes/screens/camera_preview_screen.dart';
import 'package:navi_eyes/screens/environment_screen.dart';
import 'package:navi_eyes/screens/navigation_screen.dart';
import 'package:navi_eyes/services/camera/camera_service.dart';
import 'package:navi_eyes/services/communication/announcement.dart';
import 'package:navi_eyes/services/depth/depth_analysis_service.dart';
import 'package:navi_eyes/services/detection/litert_inference_bridge.dart';
import 'package:navi_eyes/services/detection/object_detection_service.dart';
import 'package:navi_eyes/services/fusion/fusion_trace_collector.dart';
import 'package:navi_eyes/services/hazard/hazard_alerts.dart';
import 'package:navi_eyes/services/hazard/hazard_trace.dart';
import 'package:navi_eyes/services/location/location_service.dart';
import 'package:navi_eyes/services/navigation/navigation_coordinator.dart';
import 'package:navi_eyes/services/navigation/navigation_session.dart';
import 'package:navi_eyes/services/navigation/routing_service.dart';
import 'package:navi_eyes/services/ocr/ocr_frame.dart';
import 'package:navi_eyes/services/ocr/text_reader.dart';
import 'package:navi_eyes/services/ocr/text_recognition_engine.dart';
import 'package:navi_eyes/services/perception/perception_engine.dart';
import 'package:navi_eyes/services/perception/perception_host.dart';
import 'package:navi_eyes/services/segmentation/segmentation_analysis_service.dart';
import 'package:navi_eyes/services/voice/listening_cue.dart';
import 'package:navi_eyes/services/voice/recognizer_beep.dart';
import 'package:navi_eyes/services/voice/speech_listener.dart';
import 'package:navi_eyes/services/voice/voice_assistant.dart';
import 'package:navi_eyes/services/voice/voice_output.dart';
import 'package:navi_eyes/widgets/hazard_banner.dart';
import 'package:navi_eyes/widgets/ocr_result_card.dart';
import 'package:navi_eyes/widgets/route_banner.dart';

/// UI-2/UI-3: Explorar entorno es la experiencia principal; el destino se
/// elige en una hoja encima y la ruta se integra sobre la cámara (no es otra
/// pantalla).
void main() {
  late _SlowOutput output;
  late VoiceAssistant voice;
  late _Location platform;
  late NavigationCoordinator coordinator;
  late NavigationSession session;
  late PerceptionHost host;
  late TextReader reader;
  late _OcrEngine ocr;
  late DateTime clock;

  setUp(() {
    output = _SlowOutput();
    voice = VoiceAssistant(
      cloud: output,
      system: output,
      screenReader: _SlowOutput(),
      listener: _Listener(),
      cue: _Cue(),
      beepGuard: _Beep(),
      screenReaderActive: () => false,
      handsFree: false,
    );
    platform = _Location();
    coordinator = NavigationCoordinator(
      locationService: LocationService(platform: platform),
      routingService: FakeRoutingService(),
    );
    session = NavigationSession(
      coordinator: coordinator,
      speaker: voice.guidanceSpeaker,
    );
    ocr = _OcrEngine();
    clock = DateTime(2026);
    reader = TextReader(engine: ocr, now: () => clock);
    host = PerceptionHost(engineFactory: _engine, textReader: reader);
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pumpEnvironment(
    WidgetTester tester, {
    Widget home = const EnvironmentScreen(),
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => VoiceScope(
          voice: voice,
          child: TextReaderScope(
            reader: reader,
            child: PerceptionScope(
              host: host,
              child: NavigationSessionScope(session: session, child: child!),
            ),
          ),
        ),
        home: home,
      ),
    );
    await settle(tester);
    // Termina el mensaje de entrada para que no tape lo demás.
    output.finish();
    await settle(tester);
  }

  Future<void> startRoute(WidgetTester tester) async {
    coordinator.setDestination(
      NavigationDestination(
        name: 'Biblioteca Central',
        latitude: 19.43,
        longitude: -99.13,
      ),
    );
    await coordinator.requestRoute();
    await coordinator.startNavigation();
    await settle(tester);
  }

  Future<void> cleanUp(WidgetTester tester) async {
    output.finishAll();
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
    host.dispose();
    session.dispose();
    coordinator.dispose();
    voice.dispose();
    await platform.dispose();
  }

  testWidgets('sin ruta: solo la percepción', (tester) async {
    await pumpEnvironment(tester);
    expect(find.byType(CameraPreviewScreen), findsOneWidget);
    expect(find.text('Explorar entorno'), findsOneWidget);
    expect(find.byType(RouteBanner), findsNothing);
    expect(find.text('Detener navegación'), findsNothing);
    expect(find.byType(NavigationScreen), findsNothing);
    expect(host.leases.single.owner, 'explorar entorno');
    await cleanUp(tester);
  });

  testWidgets('con ruta: la indicación aparece sobre la misma cámara', (
    tester,
  ) async {
    await pumpEnvironment(tester);
    final camera = tester.state<CameraPreviewScreenState>(
      find.byType(CameraPreviewScreen),
    );
    final engine = host.engine;
    await startRoute(tester);
    output.finishAll();
    await settle(tester);

    // Misma pantalla, misma cámara y mismo engine: nada se reabrió.
    expect(
      identical(
        tester.state<CameraPreviewScreenState>(
          find.byType(CameraPreviewScreen),
        ),
        camera,
      ),
      isTrue,
    );
    expect(identical(host.engine, engine), isTrue);
    expect(host.enginesCreated, 1);
    expect(host.leases, hasLength(1));
    expect(find.byType(NavigationScreen), findsNothing);

    // La ruta, integrada: indicación arriba y acciones en el panel.
    final banner = tester.widget<RouteBanner>(find.byType(RouteBanner));
    expect(banner.compact, isTrue);
    expect(find.text('HACIA BIBLIOTECA CENTRAL'), findsOneWidget);
    expect(find.text('Detener navegación'), findsOneWidget);
    expect(find.text('Repetir indicación'), findsOneWidget);
    expect(find.text('Mapa para acompañantes'), findsOneWidget);
    // Sin cámara en el test: la ruta sigue a la vista.
    expect(
      find.text('Sin cámara: solo las indicaciones de la ruta.'),
      findsOneWidget,
    );
    // Narración al ritmo de caminata, como la cámara de la navegación.
    expect(host.leases.single.narratorConfig, same(walkingNarration));
    await cleanUp(tester);
  });

  testWidgets('el peligro que dice Ethan tapa la ruta mientras suena', (
    tester,
  ) async {
    await pumpEnvironment(tester);
    await startRoute(tester);
    output.finishAll();
    await settle(tester);
    expect(find.byType(RouteBanner), findsOneWidget);

    unawaited(
      voice.say(
        'Persona muy cerca, de frente.',
        priority: AnnouncementPriority.critical,
        kind: AnnouncementKind.hazard,
      ),
    );
    await settle(tester);
    expect(find.byType(HazardBanner), findsOneWidget);
    expect(find.text('Persona muy cerca, de frente.'), findsOneWidget);
    expect(find.byType(RouteBanner), findsNothing);
    expect(
      find.bySemanticsLabel('Peligro: Persona muy cerca, de frente.'),
      findsOneWidget,
    );

    output.finishAll();
    await settle(tester);
    expect(find.byType(HazardBanner), findsNothing);
    expect(find.byType(RouteBanner), findsOneWidget);
    await cleanUp(tester);
  });

  testWidgets('una respuesta de Ethan no se muestra como peligro', (
    tester,
  ) async {
    await pumpEnvironment(tester);
    unawaited(voice.say('Son las diez.'));
    await settle(tester);
    expect(find.byType(HazardBanner), findsNothing);
    await cleanUp(tester);
  });

  testWidgets('la indicación cortada por un aviso se repite (misma regla)', (
    tester,
  ) async {
    await pumpEnvironment(tester);
    await startRoute(tester);
    output.finishAll();
    await settle(tester);
    final camera = tester.widget<CameraPreviewScreen>(
      find.byType(CameraPreviewScreen),
    );
    expect(camera.onAlert, isNotNull);
    final before = output.said.length;
    final spoken = Completer<void>();
    camera.onAlert!(
      const HazardAlert(kind: HazardAlertKind.object, message: 'Poste.'),
      spoken.future,
    );
    spoken.complete();
    await settle(tester);
    expect(output.said.length, before + 1);
    // La voz normaliza la puntuación («..» → «.») antes de decirla.
    expect(
      output.said.last,
      session.guidance.currentInstruction()!.replaceAll('..', '.'),
    );
    await cleanUp(tester);
  });

  testWidgets('órdenes de la ruta desde Explorar entorno', (tester) async {
    await pumpEnvironment(tester);
    await startRoute(tester);
    output.finishAll();
    await settle(tester);

    unawaited(voice.handleHeard('¿cuánto falta?'));
    await settle(tester);
    expect(output.said.last, startsWith('Faltan '));
    output.finishAll();
    await settle(tester);

    await tester.ensureVisible(find.text('Silenciar voz'));
    await tester.tap(find.text('Silenciar voz'));
    await settle(tester);
    expect(session.guidance.enabled, isFalse);
    expect(find.text('Activar voz'), findsOneWidget);

    unawaited(voice.handleHeard('detener navegación'));
    await settle(tester);
    expect(output.said.last, 'Navegación detenida.');
    output.finishAll();
    await settle(tester);
    expect(session.isNavigating, isFalse);
    // La ruta desaparece; la percepción sigue.
    expect(find.byType(RouteBanner), findsNothing);
    expect(find.text('Detener navegación'), findsNothing);
    expect(find.byType(CameraPreviewScreen), findsOneWidget);
    expect(host.isActive, isTrue);
    await cleanUp(tester);
  });

  testWidgets('salir de Explorar entorno termina la ruta', (tester) async {
    await pumpEnvironment(tester);
    await startRoute(tester);
    expect(session.isNavigating, isTrue);
    output.finishAll();
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
    expect(session.isNavigating, isFalse);
    host.dispose();
    session.dispose();
    coordinator.dispose();
    voice.dispose();
    await platform.dispose();
  });

  testWidgets('Navegar a un destino: la hoja sobre la misma percepción', (
    tester,
  ) async {
    await pumpEnvironment(
      tester,
      home: const EnvironmentScreen(openDestination: true),
    );
    // La hoja de destino, encima de Explorar entorno.
    expect(find.byType(NavigationScreen), findsOneWidget);
    expect(find.text('Navegar a un destino'), findsWidgets);
    expect(find.text('¿A dónde quieres ir?'), findsOneWidget);
    expect(
      tester
          .state<EnvironmentScreenState>(
            find.byType(EnvironmentScreen, skipOffstage: false),
          )
          .destinationSheetOpen,
      isTrue,
    );
    // Una sola percepción: la cámara sigue debajo y, mientras se busca, la
    // voz automática solo puede decir avisos críticos.
    expect(find.byType(CameraPreviewScreen, skipOffstage: false), findsOne);
    expect(host.enginesCreated, 1);
    expect(host.leases.map((l) => l.owner), ['explorar entorno', 'navegación']);
    expect(host.speakerLease?.owner, 'navegación');
    expect(host.speakerLease?.speech, AutomaticSpeechMode.criticalOnly);
    // No se anuncian dos pantallas a la vez: solo la hoja.
    expect(output.said.where((text) => text.startsWith('Explorar')), isEmpty);
    final engine = host.engine;

    // Al empezar la ruta, la hoja se cierra y la ruta sigue sobre la cámara.
    await startRoute(tester);
    output.finishAll();
    await settle(tester);
    expect(find.byType(NavigationScreen), findsNothing);
    expect(session.isNavigating, isTrue);
    expect(find.byType(RouteBanner), findsOneWidget);
    expect(find.text('Detener navegación'), findsOneWidget);
    expect(identical(host.engine, engine), isTrue);
    expect(host.enginesCreated, 1);
    expect(host.leases.map((l) => l.owner), ['explorar entorno']);
    expect(host.speakerLease?.speech, AutomaticSpeechMode.full);
    // La hoja nunca abrió otra cámara.
    expect(find.byType(CameraPreviewScreen, skipOffstage: false), findsOne);
    await cleanUp(tester);
  });

  testWidgets('cerrar la hoja sin elegir destino vuelve a Explorar entorno', (
    tester,
  ) async {
    await pumpEnvironment(
      tester,
      home: const EnvironmentScreen(openDestination: true),
    );
    await tester.tap(find.byTooltip('Close'));
    await settle(tester);
    expect(find.byType(NavigationScreen), findsNothing);
    expect(find.byType(CameraPreviewScreen), findsOneWidget);
    expect(host.leases.map((l) => l.owner), ['explorar entorno']);
    expect(host.speakerLease?.speech, AutomaticSpeechMode.full);
    // Sin ruta, el panel ofrece volver a la hoja.
    await tester.ensureVisible(find.text('Navegar a un destino'));
    await tester.tap(find.text('Navegar a un destino'));
    await settle(tester);
    expect(find.byType(NavigationScreen), findsOneWidget);
    await cleanUp(tester);
  });

  testWidgets('«abrir navegación» desde Explorar entorno abre la hoja', (
    tester,
  ) async {
    await pumpEnvironment(tester);
    unawaited(voice.handleHeard('abrir navegación'));
    await settle(tester);
    expect(find.byType(NavigationScreen), findsOneWidget);
    expect(find.byType(EnvironmentScreen, skipOffstage: false), findsOne);
    await cleanUp(tester);
  });

  testWidgets('al terminar la ruta: «Navegación finalizada» unos segundos', (
    tester,
  ) async {
    await pumpEnvironment(tester);
    await startRoute(tester);
    output.finishAll();
    await settle(tester);
    await tester.ensureVisible(find.text('Detener navegación'));
    await tester.tap(find.text('Detener navegación'));
    await settle(tester);
    expect(session.isNavigating, isFalse);
    expect(
      find.text('Navegación finalizada. La cámara sigue activa.'),
      findsOneWidget,
    );
    await tester.pump(EnvironmentScreen.endedNoticeFor);
    await settle(tester);
    expect(
      find.text('Navegación finalizada. La cámara sigue activa.'),
      findsNothing,
    );
    expect(host.isActive, isTrue);
    await cleanUp(tester);
  });

  testWidgets('«lee el texto»: la tarjeta acompaña a la voz y es efímera', (
    tester,
  ) async {
    await pumpEnvironment(tester);
    final detach = reader.attachCamera(
      () async =>
          OcrFrame(nv21: Uint8List(6), width: 2, height: 2, rotationDegrees: 0),
    );
    ocr.blocks = [
      ['SALIDA DE EMERGENCIA'],
    ];
    unawaited(reader.readAloud(voice.say));
    await settle(tester);
    // Lo dice Ethan (la voz es lo principal) y a la vez se ve.
    expect(output.said.last, 'SALIDA DE EMERGENCIA');
    expect(find.byType(OcrResultOverlay), findsOneWidget);
    expect(find.text('SALIDA DE EMERGENCIA'), findsOneWidget);
    expect(
      find.bySemanticsLabel('Texto leído: SALIDA DE EMERGENCIA'),
      findsOneWidget,
    );
    output.finishAll();
    await settle(tester);

    // «Leer otra vez» repite la lectura con la imagen de ahora.
    clock = clock.add(TextReader.repeatGuard * 2);
    ocr.blocks = [
      ['PISO 2'],
    ];
    await tester.tap(find.text('Leer otra vez'));
    await settle(tester);
    expect(output.said.last, 'PISO 2');
    expect(find.text('PISO 2'), findsOneWidget);
    expect(
      find.text('SALIDA DE EMERGENCIA'),
      findsNothing,
      reason: 'sin historial',
    );
    output.finishAll();
    await settle(tester);

    // Se borra sola.
    await tester.pump(OcrResultOverlay.visibleFor);
    await settle(tester);
    expect(find.text('PISO 2'), findsNothing);
    expect(reader.lastResult.value, isNull);

    // Cerrarla también la borra.
    clock = clock.add(TextReader.repeatGuard * 2);
    unawaited(reader.readAloud(voice.say));
    await settle(tester);
    output.finishAll();
    await settle(tester);
    expect(find.text('PISO 2'), findsOneWidget);
    await tester.tap(find.byTooltip('Cerrar texto leído'));
    await settle(tester);
    expect(find.text('PISO 2'), findsNothing);
    expect(reader.lastResult.value, isNull);

    // Y salir de la pantalla también.
    clock = clock.add(TextReader.repeatGuard * 2);
    unawaited(reader.readAloud(voice.say));
    await settle(tester);
    output.finishAll();
    await settle(tester);
    expect(reader.lastResult.value, isNotNull);
    detach();
    await cleanUp(tester);
    expect(reader.lastResult.value, isNull);
  });

  testWidgets('la franja de la ruta no corta un destino largo', (tester) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    coordinator.setDestination(
      NavigationDestination(
        name: 'Universidad Cooperativa de Colombia',
        latitude: 4.14,
        longitude: -73.63,
      ),
    );
    await coordinator.requestRoute();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(8),
            child: RouteBanner(
              coordinator: coordinator,
              guidanceEnabled: true,
              compact: true,
              onStop: () {},
            ),
          ),
        ),
      ),
    );
    expect(
      find.text('HACIA UNIVERSIDAD COOPERATIVA DE COLOMBIA'),
      findsOneWidget,
    );
    // Ningún texto de la franja se cortó con «…».
    for (final paragraph in tester.renderObjectList<RenderParagraph>(
      find.descendant(
        of: find.byType(RouteBanner),
        matching: find.byType(RichText),
      ),
    )) {
      expect(
        paragraph.didExceedMaxLines,
        isFalse,
        reason: paragraph.text.toPlainText(),
      );
    }
    await cleanUp(tester);
  });

  testWidgets('llegada: la indicación cambia a «Has llegado»', (tester) async {
    coordinator.setDestination(
      NavigationDestination(
        name: 'Biblioteca Central',
        latitude: 19.43,
        longitude: -99.13,
      ),
    );
    await coordinator.requestRoute();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RouteBanner(
            coordinator: coordinator,
            guidanceEnabled: true,
            compact: true,
            arrived: true,
          ),
        ),
      ),
    );
    expect(find.text('Has llegado a Biblioteca Central'), findsOneWidget);
    expect(find.text('LLEGADA'), findsOneWidget);
    expect(
      find.bySemanticsLabel(
        'Has llegado a Biblioteca Central. Cuando quieras, detén la '
        'navegación.',
      ),
      findsOneWidget,
    );
    await cleanUp(tester);
  });
}

PerceptionEngine _engine({
  FusionTraceCollector? fusionTrace,
  HazardTraceSink? hazardTrace,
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

/// Voz que suena hasta que el test la termina.
class _SlowOutput implements VoiceOutput {
  final said = <String>[];
  final _open = <Completer<void>>[];

  void finish() {
    for (final completer in _open) {
      if (!completer.isCompleted) {
        completer.complete();
        return;
      }
    }
  }

  void finishAll() {
    for (final completer in _open) {
      if (!completer.isCompleted) completer.complete();
    }
  }

  @override
  Future<void> say(String text, {required VoiceLevelListener onLevel}) {
    said.add(text);
    final completer = Completer<void>();
    _open.add(completer);
    return completer.future;
  }

  @override
  Future<void> stop() async => finishAll();

  @override
  Future<void> dispose() => stop();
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

class _Location implements LocationPlatform {
  final _positions = StreamController<RawLocation>.broadcast();

  @override
  Future<bool> isServiceEnabled() async => true;

  @override
  Future<AppLocationPermission> checkPermission() async =>
      AppLocationPermission.whileInUse;

  @override
  Future<AppLocationPermission> requestPermission() async =>
      AppLocationPermission.whileInUse;

  @override
  Future<RawLocation> currentPosition() async => RawLocation(
    latitude: 19.4326,
    longitude: -99.1332,
    accuracyMeters: 5,
    speedMetersPerSecond: 0,
    headingDegrees: 0,
    headingAccuracyDegrees: 5,
    timestamp: DateTime.now(),
  );

  @override
  Stream<RawLocation> positionStream() => _positions.stream;

  Future<void> dispose() => _positions.close();
}

class _OcrEngine implements TextRecognitionEngine {
  List<List<String>> blocks = [];

  @override
  Future<List<List<String>>> recognize(OcrFrame frame) async => blocks;
}
