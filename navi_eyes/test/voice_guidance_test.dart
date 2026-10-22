import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/models/navigation_destination.dart';
import 'package:navi_eyes/models/navigation_route.dart';
import 'package:navi_eyes/services/location/location_service.dart';
import 'package:navi_eyes/services/navigation/navigation_coordinator.dart';
import 'package:navi_eyes/services/navigation/routing_service.dart';
import 'package:navi_eyes/services/navigation/voice_guidance.dart';

// Ruta en «L»: ~111 m al oeste (A→B) y ~111 m al sur (B→C). 0.001° ≈ 111 m.
const a = GeoPoint(4.1400, -73.6200);
const b = GeoPoint(4.1400, -73.6210);
const c = GeoPoint(4.1390, -73.6210);

void main() {
  test('dicta inicio, giro anticipado, giro inminente y llegada', () async {
    final platform = _Location();
    final speaker = _Speaker();
    final coordinator = NavigationCoordinator(
      locationService: LocationService(platform: platform),
      routingService: _Routing(),
    );
    final voice = VoiceGuidance(coordinator: coordinator, speaker: speaker);
    addTearDown(voice.dispose);
    addTearDown(coordinator.dispose);
    addTearDown(platform.close);

    coordinator.setDestination(
      NavigationDestination(
        name: 'Universidad',
        latitude: c.latitude,
        longitude: c.longitude,
      ),
    );
    await coordinator.requestRoute();
    await coordinator.startNavigation();
    expect(
      speaker.said.single,
      'Iniciando navegación hacia Universidad. 200 metros en total. '
      'Dirígete al oeste por carrera 24 B',
    );

    Future<void> walk(double lat, double lon) async {
      platform.positions.add(platform.raw(lat, lon));
      await Future<void>.delayed(Duration.zero);
    }

    await walk(4.1400, -73.6203); // ~78 m del giro: aún nada.
    expect(speaker.said, hasLength(1));
    await walk(4.1400, -73.6205); // ~55 m: aviso anticipado.
    expect(speaker.said.last, 'En 60 metros, gira a la izquierda en calle 15');
    await walk(4.1400, -73.62086); // ~15 m: giro inminente.
    expect(speaker.said.last, 'Gira a la izquierda en calle 15');
    await walk(4.13995, -73.6210); // Pasó el giro: sin repetir.
    await walk(4.1396, -73.6210); // ~67 m del destino.
    expect(speaker.said, hasLength(3));
    await walk(4.1393, -73.6210); // ~33 m.
    expect(speaker.said.last, 'Tu destino está a 30 metros.');
    await walk(4.13905, -73.6210); // ~6 m.
    expect(speaker.said.last, 'Has llegado a tu destino, Universidad.');
    await walk(4.13902, -73.6210);
    expect(speaker.said, hasLength(5));
  });

  test('silenciar corta la voz y no dicta nuevas indicaciones', () async {
    final platform = _Location();
    final speaker = _Speaker();
    final coordinator = NavigationCoordinator(
      locationService: LocationService(platform: platform),
      routingService: _Routing(),
    );
    final voice = VoiceGuidance(coordinator: coordinator, speaker: speaker);
    addTearDown(voice.dispose);
    addTearDown(coordinator.dispose);
    addTearDown(platform.close);
    coordinator.setDestination(
      NavigationDestination(
        name: 'Universidad',
        latitude: c.latitude,
        longitude: c.longitude,
      ),
    );
    await coordinator.requestRoute();

    voice.setEnabled(false);
    expect(speaker.stops, 1);
    await coordinator.startNavigation();
    expect(speaker.said, isEmpty);
    expect(voice.lastSpoken, startsWith('Iniciando navegación'));

    voice.setEnabled(true);
    voice.repeat();
    expect(speaker.said.single, startsWith('Dirígete al oeste'));
  });

  group('una sola voz con TalkBack', () {
    test('sin TalkBack habla el TTS', () async {
      final tts = _Speaker();
      final reader = _Speaker();
      final speaker = AdaptiveSpeaker(
        tts: tts,
        screenReader: reader,
        screenReaderActive: () => false,
      );
      await speaker.speak('Gira a la izquierda');
      expect(tts.said, ['Gira a la izquierda']);
      expect(reader.said, isEmpty);
    });

    test('con TalkBack habla solo TalkBack y calla el TTS', () async {
      var talkBack = false;
      final tts = _Speaker();
      final reader = _Speaker();
      final speaker = AdaptiveSpeaker(
        tts: tts,
        screenReader: reader,
        screenReaderActive: () => talkBack,
      );
      await speaker.speak('Iniciando navegación');
      talkBack = true; // Se activa a mitad de la ruta.
      await speaker.speak('Gira a la izquierda');
      expect(tts.said, ['Iniciando navegación']);
      expect(tts.stops, 1);
      expect(reader.said, ['Gira a la izquierda']);
    });
  });

  group('texto hablado', () {
    test('expande abreviaturas de direcciones', () {
      expect(
        spokenInstruction('Dirígete al sur por Cra. 24b hacia Cl. 24b'),
        'Dirígete al sur por carrera 24 B hacia calle 24 B',
      );
      expect(
        spokenInstruction('Gira a la derecha en Av. 40 #26C-10'),
        'Gira a la derecha en avenida 40 número 26 C-10',
      );
      expect(
        spokenInstruction('Continúa por Dg. 23'),
        'Continúa por diagonal 23',
      );
    });

    test('pronuncia bien direcciones, el nombre y saltos de línea', () {
      expect(
        spokenAddress('Cll 15 #24-10, Villavicencio, Meta'),
        'calle 15 número 24 10, Villavicencio, Meta',
      );
      expect(
        spokenInstruction(
          'Gira a la derecha en Kra. 33A\nEl destino está a la izquierda',
        ),
        'Gira a la derecha en carrera 33 A. El destino está a la izquierda',
      );
      expect(
        speakable('NAVI-EYES no tiene permiso.'),
        'Navi no tiene permiso.',
      );
      expect(speakable('Mz 4 casa 12-3'), 'Mz 4 casa 12 3');
      expect(
        speakable('Continúa 1,2 km y luego 150 m. Faltan 5 min.'),
        'Continúa 1,2 kilómetros y luego 150 metros. Faltan 5 minutos.',
      );
      expect(speakable('Km 5 vía al Llano'), 'kilómetro 5 vía al Llano');
      expect(speakable('No hay ruta.'), 'No hay ruta.');
      expect(spokenInstruction('Mz 4 casa 12'), 'manzana 4 casa 12');
    });

    test('redondea distancias como se dirían', () {
      expect(spokenDistance(7), '10 metros');
      expect(spokenDistance(56), '60 metros');
      expect(spokenDistance(237), '250 metros');
      expect(spokenDistance(1000), '1 kilómetro');
      expect(spokenDistance(1234), '1,2 kilómetros');
    });
  });
}

class _Speaker implements Speaker {
  final said = <String>[];
  int stops = 0;
  @override
  Future<void> speak(String text) async => said.add(text);
  @override
  Future<void> stop() async => stops++;
  @override
  Future<void> dispose() async {}
}

class _Routing implements RoutingService {
  @override
  bool get isConfigured => true;

  @override
  Future<NavigationRoute> walkingRoute({
    required GeoPoint origin,
    required NavigationDestination destination,
  }) async => NavigationRoute(
    destination: destination,
    distanceMeters: 222,
    duration: const Duration(minutes: 3),
    geometry: const [a, b, c],
    steps: const [
      NavigationStep(
        instruction: 'Dirígete al oeste por Cra. 24b',
        maneuver: 'DEPART',
        distanceMeters: 111,
        duration: Duration(seconds: 90),
        start: a,
        end: b,
      ),
      NavigationStep(
        instruction: 'Gira a la izquierda en Cl. 15',
        maneuver: 'TURN_LEFT',
        distanceMeters: 111,
        duration: Duration(seconds: 90),
        start: b,
        end: c,
      ),
    ],
  );
}

class _Location implements LocationPlatform {
  final positions = StreamController<RawLocation>.broadcast();
  RawLocation raw(double lat, double lon) => RawLocation(
    latitude: lat,
    longitude: lon,
    accuracyMeters: 5,
    speedMetersPerSecond: 1.2,
    headingDegrees: 270,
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
  Future<RawLocation> currentPosition() async => raw(a.latitude, a.longitude);
  @override
  Stream<RawLocation> positionStream() => positions.stream;
  Future<void> close() => positions.close();
}
