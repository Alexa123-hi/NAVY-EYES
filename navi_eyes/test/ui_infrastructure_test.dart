import 'dart:async';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/models/detected_object.dart';
import 'package:navi_eyes/models/navigation_destination.dart' as nav;
import 'package:navi_eyes/models/traffic_light_observation.dart';
import 'package:navi_eyes/services/hazard/hazard_scorer.dart';
import 'package:navi_eyes/services/location/location_service.dart';
import 'package:navi_eyes/services/mobility/mobility_perception.dart';
import 'package:navi_eyes/services/navigation/navigation_coordinator.dart';
import 'package:navi_eyes/services/navigation/navigation_session.dart';
import 'package:navi_eyes/services/navigation/routing_service.dart';
import 'package:navi_eyes/services/navigation/voice_guidance.dart';
import 'package:navi_eyes/services/perception/scene_state.dart';
import 'package:navi_eyes/services/perception/visible_detections.dart';
import 'package:navi_eyes/services/voice/voice_commands.dart';

import 'support/mobility_fixtures.dart';

/// UI-1: infraestructura de la interfaz unificada (sin cambios visuales).
void main() {
  group('visibleDetections (solo lo que se dibuja)', () {
    SceneState scene(List<DetectedObject> objects) {
      final mobility = MobilityPerception().update(
        objects: objects,
        frameWidth: frameWidth,
        frameHeight: frameHeight,
        generation: 1,
        timestamp: at(0),
      );
      return SceneState(
        status: PerceptionStatus.running,
        generation: 1,
        updatedAt: at(0),
        detection: DetectionResult(
          objects: objects,
          metrics: _metrics,
          inferencesPerSecond: 2,
          frameWidth: frameWidth,
          frameHeight: frameHeight,
        ),
        mobility: mobility,
        assessments: const HazardScorer().assessSnapshot(mobility),
      );
    }

    test('con 3 o menos se dibujan todas', () {
      final objects = [
        detected('person', const Rect.fromLTRB(0.4, 0.4, 0.6, 0.9)),
        detected('chair', const Rect.fromLTRB(0.05, 0.6, 0.2, 0.9)),
      ];
      expect(visibleDetections(scene(objects)), objects);
    });

    test('como máximo 3: semáforo y las más cercanas; la escena no cambia', () {
      final cup = detected('cup', const Rect.fromLTRB(0.8, 0.5, 0.82, 0.52));
      final light =
          detected(
            'traffic light',
            const Rect.fromLTRB(0.45, 0.05, 0.47, 0.1),
          ).copyWith(
            trafficLight: const TrafficLightObservation(
              state: TrafficLightState.red,
              probability: 0.9,
              probabilities: [],
            ),
          );
      final bench = detected('bench', const Rect.fromLTRB(0.6, 0.6, 0.95, 0.9));
      final chair = detected('chair', const Rect.fromLTRB(0.05, 0.6, 0.3, 0.9));
      final book = detected('book', const Rect.fromLTRB(0.3, 0.5, 0.33, 0.55));
      final all = [cup, light, bench, chair, book];
      final state = scene(all);
      final visible = visibleDetections(state);
      expect(visible, hasLength(maxVisibleDetections));
      expect(identical(visible[0], light), isTrue, reason: 'semáforo primero');
      expect(visible.skip(1), [bench, chair], reason: 'luego las más grandes');
      // Solo visual: la escena conserva las cinco, en su orden.
      expect(state.objects, all);
      expect(visibleDetections(state), visible, reason: 'determinista');
    });

    test('las de riesgo van antes que el semáforo y lo grande', () {
      final scenery = [
        for (var i = 0; i < 4; i++)
          detected(
            'bench',
            Rect.fromLTRB(0.05 + i * 0.2, 0.1, 0.2 + i * 0.2, 0.3),
            confidence: 0.9,
          ),
      ];
      final person = detected(
        'person',
        const Rect.fromLTRB(0.4, 0.3, 0.6, 0.99),
        confidence: 0.5,
      );
      final state = scene([...scenery, person]);
      final levels = {
        for (final a in state.assessments)
          if (a.level != null) a.label: a.level,
      };
      final visible = visibleDetections(state);
      expect(visible, hasLength(3));
      if (levels['person'] == HazardLevel.danger ||
          levels['person'] == HazardLevel.caution) {
        expect(identical(visible.first, person), isTrue);
      }
    });

    test('límite configurable y nunca más objetos de los que hay', () {
      final objects = [
        for (var i = 0; i < 5; i++)
          detected('cup', Rect.fromLTRB(i * 0.15, 0.5, i * 0.15 + 0.1, 0.6)),
      ];
      expect(visibleDetections(scene(objects), limit: 1), hasLength(1));
      expect(visibleDetections(const SceneState.initial()), isEmpty);
    });
  });

  group('NavigationSession (la navegación compartida)', () {
    late _Location platform;
    late NavigationCoordinator coordinator;
    late _Speaker speaker;
    late NavigationSession session;
    late List<String> said;

    Future<void> say(String text) async => said.add(text);

    setUp(() {
      platform = _Location();
      coordinator = NavigationCoordinator(
        locationService: LocationService(platform: platform),
        routingService: FakeRoutingService(),
      );
      speaker = _Speaker();
      said = [];
      session = NavigationSession(coordinator: coordinator, speaker: speaker);
    });

    tearDown(() async {
      session.dispose();
      coordinator.dispose();
      await platform.dispose();
    });

    test('reutiliza el coordinador y un solo guiado', () {
      expect(identical(session.coordinator, coordinator), isTrue);
      expect(session.guidance.coordinator, same(coordinator));
      expect(session.isNavigating, isFalse);
      expect(session.arrived, isFalse);
    });

    test('las órdenes de la ruta responden como siempre', () async {
      expect(
        await session.handleRouteCommand(
          const VoiceCommand(VoiceIntent.stopNavigation, ''),
          say,
        ),
        isTrue,
      );
      expect(said.last, 'No hay una navegación activa.');
      await session.handleRouteCommand(
        const VoiceCommand(VoiceIntent.remaining, ''),
        say,
      );
      expect(said.last, 'Todavía no hay una ruta. Dime a dónde quieres ir.');
      expect(
        await session.handleRouteCommand(
          const VoiceCommand(VoiceIntent.repeat, ''),
          say,
        ),
        isFalse,
        reason: 'sin ruta activa, «repetir» no es de la ruta',
      );
      expect(
        await session.handleRouteCommand(
          const VoiceCommand(VoiceIntent.describe, ''),
          say,
        ),
        isFalse,
      );
    });

    test('silenciar y activar la voz avisa a la interfaz', () async {
      var notified = 0;
      session.addListener(() => notified++);
      await session.handleRouteCommand(
        const VoiceCommand(VoiceIntent.muteGuidance, ''),
        say,
      );
      expect(session.guidance.enabled, isFalse);
      expect(said.last, startsWith('Indicaciones silenciadas.'));
      await session.handleRouteCommand(
        const VoiceCommand(VoiceIntent.unmuteGuidance, ''),
        say,
      );
      expect(session.guidance.enabled, isTrue);
      expect(said.last, 'Indicaciones activadas.');
      expect(notified, 2);
    });

    test('ruta completa: inicia, habla una vez, detiene', () async {
      await coordinator.refreshLocation();
      coordinator.setDestination(
        nav.NavigationDestination(
          name: 'Biblioteca',
          latitude: 19.43,
          longitude: -99.13,
        ),
      );
      await coordinator.requestRoute();
      await coordinator.startNavigation();
      expect(session.isNavigating, isTrue);
      expect(
        speaker.spoken.where((s) => s.startsWith('Iniciando navegación')),
        hasLength(1),
      );
      expect(speaker.spoken.single, contains(cameraRouteStartNote));
      await session.handleRouteCommand(
        const VoiceCommand(VoiceIntent.stopNavigation, ''),
        say,
      );
      expect(said.last, 'Navegación detenida.');
      expect(session.isNavigating, isFalse);
    });

    test('no cierra un coordinador que no es suyo', () {
      final other = NavigationSession(
        coordinator: coordinator,
        speaker: _Speaker(),
      );
      other.dispose();
      // El coordinador inyectado sigue usable.
      expect(
        () => coordinator.setDestination(
          nav.NavigationDestination(name: 'X', latitude: 1, longitude: 1),
        ),
        returnsNormally,
      );
    });
  });
}

const _metrics = PipelineMetrics(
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
);

class _Speaker implements Speaker {
  final spoken = <String>[];

  @override
  Future<void> speak(String text) async => spoken.add(text);

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}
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
