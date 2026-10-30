import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:navi_eyes/app/app.dart';
import 'package:navi_eyes/models/navigation_destination.dart' as nav;
import 'package:navi_eyes/models/place_search_result.dart';
import 'package:navi_eyes/screens/camera_preview_screen.dart';
import 'package:navi_eyes/screens/navigation_screen.dart';
import 'package:navi_eyes/services/hazard/hazard_alerts.dart';
import 'package:navi_eyes/services/location/location_service.dart';
import 'package:navi_eyes/services/navigation/google_maps_services.dart';
import 'package:navi_eyes/services/navigation/navigation_coordinator.dart';
import 'package:navi_eyes/services/navigation/place_search_service.dart';
import 'package:navi_eyes/services/navigation/routing_service.dart';
import 'package:navi_eyes/services/voice/listening_cue.dart';
import 'package:navi_eyes/services/voice/recognizer_beep.dart';
import 'package:navi_eyes/services/voice/speech_listener.dart';
import 'package:navi_eyes/services/voice/voice_assistant.dart';
import 'package:navi_eyes/services/voice/voice_commands.dart';
import 'package:navi_eyes/services/voice/voice_output.dart';

void main() {
  testWidgets('«llévame a…»: busca, confirma por voz y navega', (tester) async {
    final output = _Output();
    final listener = _Listener();
    final voice = VoiceAssistant(
      cloud: output,
      system: output,
      screenReader: output,
      listener: listener,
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
    addTearDown(voice.dispose);
    addTearDown(coordinator.dispose);
    addTearDown(platform.dispose);

    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => VoiceScope(voice: voice, child: child!),
        home: NavigationScreen(
          coordinator: coordinator,
          searchService: _Search(),
          mapBuilder: (_) => const Text('Mapa de prueba'),
          // Sin cámara real en tests; la vista con cámara se prueba aparte.
          cameraWhileNavigating: false,
          autoLocate: false,
          voiceCommand: parseVoiceCommand('Llévame a la biblioteca'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Al llegar por voz no se anuncia la pantalla: se responde a la orden.
    expect(output.said.first, 'Buscando la biblioteca.');
    expect(
      output.said.last,
      'Encontré Biblioteca Central, calle 10 número 5 20, Villavicencio. '
      '¿Quieres ir? Di sí, no, o siguiente.',
    );
    expect(voice.activity, VoiceActivity.listening);

    listener.hear('siguiente');
    await tester.pumpAndSettle();
    expect(
      output.said.last,
      'Opción 2: Biblioteca Norte. ¿Quieres ir? Di sí, no.',
    );

    listener.hear('sí');
    await tester.pumpAndSettle();
    expect(output.said, contains('Calculando la ruta a Biblioteca Norte.'));
    expect(coordinator.isNavigating, isTrue);
    expect(coordinator.destination?.name, 'Biblioteca Norte');
    expect(output.said.last, startsWith('Iniciando navegación hacia'));

    unawaited(voice.handleHeard('¿cuánto falta?'));
    await tester.pumpAndSettle();
    expect(output.said.last, startsWith('Faltan '));
    expect(output.said.last, endsWith('hasta Biblioteca Norte.'));

    unawaited(voice.handleHeard('silenciar'));
    await tester.pumpAndSettle();
    expect(find.text('Activar voz'), findsOneWidget);

    unawaited(voice.handleHeard('detener navegación'));
    await tester.pumpAndSettle();
    expect(coordinator.isNavigating, isFalse);
    expect(output.said.last, 'Navegación detenida.');
  });

  testWidgets('«no» cancela sin elegir destino', (tester) async {
    final output = _Output();
    final listener = _Listener();
    final voice = VoiceAssistant(
      cloud: output,
      system: output,
      screenReader: output,
      listener: listener,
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
    addTearDown(voice.dispose);
    addTearDown(coordinator.dispose);
    addTearDown(platform.dispose);

    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => VoiceScope(voice: voice, child: child!),
        home: NavigationScreen(
          coordinator: coordinator,
          searchService: _Search(),
          mapBuilder: (_) => const Text('Mapa de prueba'),
          autoLocate: false,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(output.said.single, startsWith('Navegación. Dime a dónde'));

    unawaited(voice.handleHeard('quiero ir a la biblioteca'));
    await tester.pumpAndSettle();
    listener.hear('no');
    await tester.pumpAndSettle();
    expect(output.said.last, startsWith('De acuerdo, no iremos allí.'));
    expect(coordinator.destination, isNull);
  });

  testWidgets('la barra de voz: saludo, micrófono y volver', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final output = _Output();
    final listener = _Listener();
    final voice = VoiceAssistant(
      cloud: output,
      system: output,
      screenReader: output,
      listener: listener,
      cue: _Cue(),
      beepGuard: _Beep(),
      screenReaderActive: () => false,
      handsFree: false,
    );
    addTearDown(voice.dispose);

    await tester.pumpWidget(NaviEyesApp(showSplash: false, voice: voice));
    await tester.pumpAndSettle();
    expect(output.said.first, startsWith('Hola, soy Itan.'));
    expect(find.bySemanticsLabel('Hablar con Ethan'), findsOneWidget);

    // En reposo y sin escucha continua solo queda el botón pequeño.
    expect(find.text('Toca para hablar con Ethan'), findsNothing);
    await tester.tap(find.byIcon(Icons.mic_rounded));
    await tester.pump();
    expect(voice.activity, VoiceActivity.listening);
    // Al tocarlo aparece el panel grande escuchando.
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('Te escucho…'), findsOneWidget);

    listener.hear('abrir la cámara');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(CameraPreviewScreen), findsOneWidget);
    expect(output.said.last, startsWith('Cámara abierta.'));

    unawaited(voice.handleHeard('volver'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(CameraPreviewScreen), findsNothing);
    expect(output.said.last, 'Volviste a Inicio.');

    // Drena los sondeos de Inicio y de la cámara (sin plugins en test).
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('«¿dónde estoy?» ubica en el mapa y dice la dirección', (
    tester,
  ) async {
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
    addTearDown(voice.dispose);
    addTearDown(coordinator.dispose);
    addTearDown(platform.dispose);

    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => VoiceScope(voice: voice, child: child!),
        home: NavigationScreen(
          coordinator: coordinator,
          searchService: _Search(),
          mapBuilder: (_) => const Text('Mapa de prueba'),
          voiceCommand: parseVoiceCommand('¿Dónde estoy?'),
          geocoder: GoogleReverseGeocoder(
            apiKey: 'clave',
            get: (uri, headers) async => const RoutingTransportResponse(
              200,
              '{"status":"OK","results":[{"formatted_address":'
              '"Cl. 15 #24-10, Villavicencio, Meta, Colombia"}]}',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(output.said.first, 'Un momento, busco tu ubicación.');
    expect(
      output.said.last,
      'Estás cerca de calle 15 número 24 10, Villavicencio, Meta. Precisión '
      'de unos 5 metros. Te muestro en el mapa. ¿A dónde quieres ir?',
    );
    expect(find.text('Mapa de prueba'), findsOneWidget);
  });

  testWidgets('el panel de Ethan se oculta y aparece al llamarlo', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final output = _Output();
    final listener = _Listener();
    final voice = VoiceAssistant(
      cloud: output,
      system: output,
      screenReader: _Output(),
      listener: listener,
      cue: _Cue(),
      beepGuard: _Beep(),
      screenReaderActive: () => false,
    );
    addTearDown(voice.dispose);

    await tester.pumpWidget(NaviEyesApp(showSplash: false, voice: voice));
    await tester.pump(const Duration(milliseconds: 600));
    // Saludó (el panel se vio) y, terminado, se esconde tras una pausa.
    expect(output.said.first, startsWith('Hola, soy Itan.'));
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('Di «Ethan» para hablarme'), findsNothing);
    expect(find.text('Te escucho…'), findsNothing);

    // Lo llaman: aparece escuchando.
    await tester.pump(const Duration(milliseconds: 500));
    listener.partial('Ethan');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('Te escucho…'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    // Tras el nombre, al segundo de silencio pasa a escuchar la pregunta y
    // abre la conversación (15 s): se deja que termine.
    await tester.pump(const Duration(seconds: 16));
  });

  testWidgets('Ethan se presenta solo la primera vez', (tester) async {
    SharedPreferences.setMockInitialValues({'voice.welcomed': true});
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
    addTearDown(voice.dispose);

    await tester.pumpWidget(NaviEyesApp(showSplash: false, voice: voice));
    await tester.pumpAndSettle();
    expect(output.said, isEmpty);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('navegando, la cámara acompaña la ruta y entiende sus órdenes', (
    tester,
  ) async {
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
    addTearDown(voice.dispose);
    addTearDown(coordinator.dispose);
    addTearDown(platform.dispose);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => VoiceScope(voice: voice, child: child!),
        home: NavigationScreen(
          coordinator: coordinator,
          searchService: _Search(),
          mapBuilder: (_) => const Text('Mapa de prueba'),
          autoLocate: false,
        ),
      ),
    );
    // Sin cámara real el indicador de carga gira sin fin: se avanza a mano.
    Future<void> settle() async {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    coordinator.setDestination(
      nav.NavigationDestination(
        name: 'Biblioteca',
        latitude: 19.43,
        longitude: -99.13,
      ),
    );
    await coordinator.requestRoute();
    await settle();
    expect(find.byType(CameraPreviewScreen), findsNothing);

    await coordinator.startNavigation();
    await settle();
    expect(coordinator.isNavigating, isTrue);
    // La cámara va incrustada y el mapa queda oculto para quien acompaña.
    expect(find.byType(CameraPreviewScreen), findsOneWidget);
    expect(
      tester
          .widget<CameraPreviewScreen>(find.byType(CameraPreviewScreen))
          .embedded,
      isTrue,
    );
    expect(find.text('Mapa de prueba'), findsNothing);
    // La primera indicación explica cómo llevar el teléfono.
    expect(
      output.said.any(
        (s) =>
            s.startsWith('Iniciando navegación') &&
            s.contains('altura del pecho'),
      ),
      isTrue,
    );

    // «Silencia los avisos» calla la cámara, no las indicaciones de la ruta.
    unawaited(voice.handleHeard('silencia los avisos'));
    await settle();
    expect(
      output.said.last,
      'Avisos silenciados. Para activarlos, di: activa los avisos.',
    );
    expect(find.text('Silenciar voz'), findsOneWidget);
    final camera = tester.state<CameraPreviewScreenState>(
      find.byType(CameraPreviewScreen),
    );
    expect(camera.alertsEnabled, isFalse);
    unawaited(voice.handleHeard('activa los avisos'));
    await settle();
    expect(camera.alertsEnabled, isTrue);

    // El mapa se puede mostrar para un acompañante.
    await tester.ensureVisible(find.text('Mostrar mapa (para acompañantes)'));
    await tester.tap(find.text('Mostrar mapa (para acompañantes)'));
    await settle();
    expect(find.text('Mapa de prueba'), findsOneWidget);

    unawaited(voice.handleHeard('detener navegación'));
    await settle();
    expect(coordinator.isNavigating, isFalse);
    expect(find.byType(CameraPreviewScreen), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await settle();
  });

  // E0 (caracterización): un aviso de obstáculo que corta una indicación
  // reciente la repite al terminar; con la voz de la ruta silenciada, no.
  testWidgets('tras un aviso de obstáculo se repite la indicación cortada', (
    tester,
  ) async {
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
    addTearDown(voice.dispose);
    addTearDown(coordinator.dispose);
    addTearDown(platform.dispose);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => VoiceScope(voice: voice, child: child!),
        home: NavigationScreen(
          coordinator: coordinator,
          searchService: _Search(),
          mapBuilder: (_) => const Text('Mapa de prueba'),
          autoLocate: false,
        ),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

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
    final camera = tester.widget<CameraPreviewScreen>(
      find.byType(CameraPreviewScreen),
    );
    expect(camera.onAlert, isNotNull);

    // El aviso suena encima de la indicación recién dicha.
    final saidBefore = output.said.length;
    final alertSpoken = Completer<void>();
    camera.onAlert!(
      const HazardAlert(
        kind: HazardAlertKind.object,
        message: 'Persona muy cerca, de frente.',
      ),
      alertSpoken.future,
    );
    await settle();
    expect(output.said.length, saidBefore, reason: 'espera a que termine');
    alertSpoken.complete();
    await settle();
    expect(output.said.length, saidBefore + 1);
    final repeated = output.said.last;
    expect(repeated, isNotEmpty);
    expect(repeated, isNot(contains('Persona muy cerca')));

    // Con las indicaciones silenciadas no se repite nada.
    unawaited(voice.handleHeard('silencia las indicaciones'));
    await settle();
    final saidMuted = output.said.length;
    final second = Completer<void>();
    camera.onAlert!(
      const HazardAlert(kind: HazardAlertKind.object, message: 'Poste.'),
      second.future,
    );
    second.complete();
    await settle();
    expect(output.said.length, saidMuted);

    unawaited(voice.handleHeard('detener navegación'));
    await settle();
    await tester.pumpWidget(const SizedBox());
    await settle();
  });
}

class _Search implements PlaceSearchService {
  @override
  Future<List<PlaceSearchResult>> search(
    String query, {
    PlaceSearchLocation? location,
  }) async => [
    PlaceSearchResult(
      displayName: 'Biblioteca Central',
      latitude: 19.4330,
      longitude: -99.1330,
      context: 'Cl. 10 #5-20, Villavicencio',
      provider: 'Prueba',
    ),
    PlaceSearchResult(
      displayName: 'Biblioteca Norte',
      latitude: 19.4340,
      longitude: -99.1340,
      provider: 'Prueba',
    ),
  ];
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
  void Function(String)? _onWords;
  void Function()? _onEnd;

  void partial(String words) => _onWords?.call(words);

  void hear(String words) {
    _onWords?.call(words);
    final onEnd = _onEnd;
    _onEnd = null;
    onEnd?.call();
  }

  @override
  Future<bool> start({
    required void Function(String words) onWords,
    required VoiceLevelListener onLevel,
    required void Function() onEnd,
    bool continuous = false,
  }) async {
    _onWords = onWords;
    _onEnd = onEnd;
    return true;
  }

  @override
  Future<void> stop() async => hear('');

  @override
  Future<void> cancel() async => _onEnd = null;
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

class _Cue implements ListeningCue {
  int plays = 0;

  @override
  Future<void> play() async => plays++;

  @override
  Future<void> dispose() async {}
}

class _Beep implements RecognizerBeepGuard {
  final log = <String>[];

  @override
  Future<void> mute({required bool music}) async =>
      log.add(music ? 'mute(music)' : 'mute(sin música)');

  @override
  Future<void> unmute() async => log.add('unmute');
}
