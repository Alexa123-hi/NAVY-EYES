import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/models/depth_observation.dart';
import 'package:navi_eyes/models/detected_object.dart';
import 'package:navi_eyes/models/segmentation_observation.dart';
import 'package:navi_eyes/models/traffic_light_observation.dart';
import 'package:navi_eyes/services/camera/camera_service.dart';
import 'package:navi_eyes/services/communication/announcement.dart';
import 'package:navi_eyes/services/communication/automatic_announcements.dart';
import 'package:navi_eyes/services/communication/speech_arbiter.dart';
import 'package:navi_eyes/services/depth/depth_analysis_service.dart';
import 'package:navi_eyes/services/detection/litert_inference_bridge.dart';
import 'package:navi_eyes/services/detection/object_detection_service.dart';
import 'package:navi_eyes/services/fusion/fusion_trace_collector.dart';
import 'package:navi_eyes/services/hazard/automatic_speech.dart';
import 'package:navi_eyes/services/hazard/hazard_alerts.dart';
import 'package:navi_eyes/services/hazard/hazard_scorer.dart';
import 'package:navi_eyes/services/hazard/hazard_trace.dart';
import 'package:navi_eyes/services/hazard/scene_narrator.dart';
import 'package:navi_eyes/services/mobility/mobility_perception.dart';
import 'package:navi_eyes/services/perception/perception_engine.dart';
import 'package:navi_eyes/services/perception/perception_host.dart';
import 'package:navi_eyes/services/segmentation/segmentation_analysis_service.dart';
import 'package:navi_eyes/services/traffic_light/traffic_light_announcer.dart';
import 'package:navi_eyes/services/voice/listening_cue.dart';
import 'package:navi_eyes/services/voice/recognizer_beep.dart';
import 'package:navi_eyes/services/voice/speech_listener.dart';
import 'package:navi_eyes/services/voice/voice_assistant.dart';
import 'package:navi_eyes/services/voice/voice_commands.dart';
import 'package:navi_eyes/services/voice/voice_output.dart';

import 'support/mobility_fixtures.dart';

/// E3: un solo canal de voz con prioridades.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('árbitro de voz', () {
    late DateTime clock;
    late _Speaker speaker;
    late List<AlertHaptic> haptics;
    late SpeechArbiter arbiter;

    Announcement announce(
      String message,
      AnnouncementPriority priority, {
      AnnouncementKind? kind,
      String? key,
      AlertHaptic? haptic,
      Duration? ttl,
      int? turn,
    }) => Announcement(
      message: message,
      priority: priority,
      kind: kind,
      dedupKey: key,
      haptic: haptic,
      ttl: ttl,
      turn: turn,
      createdAt: clock,
    );

    setUp(() {
      clock = DateTime(2026, 10, 26, 12);
      speaker = _Speaker();
      haptics = [];
      arbiter = SpeechArbiter(
        speak: speaker.speak,
        haptics: (haptic) async => haptics.add(haptic),
        now: () => clock,
      );
    });

    test(
      'un aviso P1 espera a que Ethan termine de responder; P0 no',
      () async {
        final answer = arbiter.submit(
          announce('Son las tres de la tarde.', AnnouncementPriority.response),
        );
        final stopSign = arbiter.submit(
          Announcement(
            message: 'Señal de pare al frente.',
            priority: AnnouncementPriority.navigation,
            kind: AnnouncementKind.hazard,
            waitsForResponse: true,
            createdAt: clock,
          ),
        );
        expect(arbiter.current?.message, 'Son las tres de la tarde.');
        speaker.finishCurrent();
        expect(await answer, AnnouncementOutcome.spoken);
        expect(arbiter.current?.message, 'Señal de pare al frente.');
        speaker.finishCurrent();
        expect(await stopSign, AnnouncementOutcome.spoken);

        // Un peligro inmediato sí corta la respuesta.
        final another = arbiter.submit(
          announce('Te cuento un chiste.', AnnouncementPriority.response),
        );
        arbiter.submit(
          announce('Moto muy cerca, de frente.', AnnouncementPriority.critical),
        );
        expect(await another, AnnouncementOutcome.interrupted);
      },
    );

    test('un crítico interrumpe la narración', () async {
      final info = arbiter.submit(
        announce('Hay una silla.', AnnouncementPriority.information),
      );
      final critical = arbiter.submit(
        announce(
          'Persona muy cerca, de frente.',
          AnnouncementPriority.critical,
          haptic: AlertHaptic.heavy,
        ),
      );
      expect(await info, AnnouncementOutcome.interrupted);
      expect(arbiter.current?.message, 'Persona muy cerca, de frente.');
      speaker.finishCurrent();
      expect(await critical, AnnouncementOutcome.spoken);
      expect(speaker.log, ['Hay una silla.', 'Persona muy cerca, de frente.']);
    });

    test(
      'un crítico interrumpe una indicación y la que llega después espera',
      () async {
        final guidance = arbiter.submit(
          announce(
            'En 20 metros, gira a la derecha.',
            AnnouncementPriority.navigation,
          ),
        );
        final critical = arbiter.submit(
          announce('Poste muy cerca.', AnnouncementPriority.critical),
        );
        expect(await guidance, AnnouncementOutcome.interrupted);
        // La indicación que se repite mientras suena el aviso espera su turno.
        final repeated = arbiter.submit(
          announce(
            'En 20 metros, gira a la derecha.',
            AnnouncementPriority.navigation,
          ),
        );
        expect(
          arbiter.pending.single.message,
          'En 20 metros, gira a la derecha.',
        );
        speaker.finishCurrent();
        expect(await critical, AnnouncementOutcome.spoken);
        expect(arbiter.current?.message, 'En 20 metros, gira a la derecha.');
        speaker.finishCurrent();
        expect(await repeated, AnnouncementOutcome.spoken);
        expect(speaker.log, [
          'En 20 metros, gira a la derecha.',
          'Poste muy cerca.',
          'En 20 metros, gira a la derecha.',
        ]);
      },
    );

    test('un crítico interrumpe una respuesta de Ethan u OCR', () async {
      final ocr = arbiter.submit(
        announce(
          'Universidad Cooperativa de Colombia',
          AnnouncementPriority.response,
        ),
      );
      final critical = arbiter.submit(
        announce('Escalón adelante.', AnnouncementPriority.critical),
      );
      expect(await ocr, AnnouncementOutcome.interrupted);
      speaker.finishCurrent();
      expect(await critical, AnnouncementOutcome.spoken);
    });

    test(
      'la indicación de la ruta espera a que termine la narración',
      () async {
        final info = arbiter.submit(
          announce('Hay una mesa.', AnnouncementPriority.information),
        );
        final guidance = arbiter.submit(
          announce('Gira a la izquierda.', AnnouncementPriority.navigation),
        );
        expect(arbiter.current?.message, 'Hay una mesa.');
        speaker.finishCurrent();
        expect(await info, AnnouncementOutcome.spoken);
        expect(arbiter.current?.message, 'Gira a la izquierda.');
        // Mientras suena la indicación, la narración no espera: se descarta.
        expect(
          await arbiter.submit(
            announce('Hay una puerta.', AnnouncementPriority.information),
          ),
          AnnouncementOutcome.dropped,
        );
        speaker.finishCurrent();
        expect(await guidance, AnnouncementOutcome.spoken);
        expect(speaker.log, ['Hay una mesa.', 'Gira a la izquierda.']);
      },
    );

    test('una respuesta espera a que termine la narración', () async {
      final info = arbiter.submit(
        announce('Hay una mesa.', AnnouncementPriority.information),
      );
      final response = arbiter.submit(
        announce('Son las diez.', AnnouncementPriority.response),
      );
      speaker.finishCurrent();
      expect(await info, AnnouncementOutcome.spoken);
      expect(arbiter.current?.message, 'Son las diez.');
      expect(
        await arbiter.submit(
          announce('Hay una puerta.', AnnouncementPriority.information),
        ),
        AnnouncementOutcome.dropped,
      );
      speaker.finishCurrent();
      expect(await response, AnnouncementOutcome.spoken);
    });

    test(
      'una respuesta espera a que termine la indicación de la ruta',
      () async {
        final guidance = arbiter.submit(
          announce('Gira a la izquierda.', AnnouncementPriority.navigation),
        );
        final response = arbiter.submit(
          announce('Son las diez.', AnnouncementPriority.response),
        );
        expect(arbiter.current?.message, 'Gira a la izquierda.');
        speaker.finishCurrent();
        expect(await guidance, AnnouncementOutcome.spoken);
        expect(arbiter.current?.message, 'Son las diez.');
        speaker.finishCurrent();
        expect(await response, AnnouncementOutcome.spoken);
      },
    );

    test('Ethan termina de hablar: otra respuesta espera su turno', () async {
      final first = arbiter.submit(
        announce('Primera respuesta.', AnnouncementPriority.response),
      );
      final second = arbiter.submit(
        announce('Segunda respuesta.', AnnouncementPriority.response),
      );
      expect(arbiter.current?.message, 'Primera respuesta.');
      speaker.finishCurrent();
      expect(await first, AnnouncementOutcome.spoken);
      speaker.finishCurrent();
      expect(await second, AnnouncementOutcome.spoken);
    });

    test('un aviso P1 no corta el semáforo; un peligro P0 sí', () async {
      final light = arbiter.submit(
        announce(
          'Semáforo peatonal en rojo al frente.',
          AnnouncementPriority.navigation,
          kind: AnnouncementKind.trafficLight,
        ),
      );
      final p1 = arbiter.submit(
        announce(
          'Atención, poste al frente.',
          AnnouncementPriority.navigation,
          kind: AnnouncementKind.hazard,
        ),
      );
      expect(arbiter.current?.message, 'Semáforo peatonal en rojo al frente.');
      speaker.finishCurrent();
      expect(await light, AnnouncementOutcome.spoken);
      speaker.finishCurrent();
      expect(await p1, AnnouncementOutcome.spoken);

      final again = arbiter.submit(
        announce(
          'Semáforo peatonal en verde al frente.',
          AnnouncementPriority.navigation,
          kind: AnnouncementKind.trafficLight,
        ),
      );
      arbiter.submit(
        announce(
          'Cuidado, automóvil muy cerca.',
          AnnouncementPriority.critical,
        ),
      );
      expect(await again, AnnouncementOutcome.interrupted);
    });

    test('las advertencias sí cortan: el semáforo y otro peligro', () async {
      final answer = arbiter.submit(
        announce('Te cuento un chiste.', AnnouncementPriority.response),
      );
      final light = arbiter.submit(
        announce(
          'Semáforo en rojo.',
          AnnouncementPriority.navigation,
          kind: AnnouncementKind.trafficLight,
        ),
      );
      expect(await answer, AnnouncementOutcome.interrupted);
      final hazard = arbiter.submit(
        announce('Persona muy cerca.', AnnouncementPriority.critical),
      );
      expect(await light, AnnouncementOutcome.interrupted);
      arbiter.submit(
        announce('Moto muy cerca, de frente.', AnnouncementPriority.critical),
      );
      expect(await hazard, AnnouncementOutcome.interrupted);
    });

    test('deduplica el mismo aviso y reemplaza el que esperaba', () async {
      final critical = arbiter.submit(
        announce(
          'Persona muy cerca.',
          AnnouncementPriority.critical,
          key: 'peligro',
        ),
      );
      expect(
        await arbiter.submit(
          announce(
            'Persona muy cerca.',
            AnnouncementPriority.critical,
            key: 'peligro',
          ),
        ),
        AnnouncementOutcome.duplicate,
      );
      final older = arbiter.submit(
        announce(
          'Gira a la izquierda.',
          AnnouncementPriority.navigation,
          key: 'indicación',
        ),
      );
      final newer = arbiter.submit(
        announce(
          'Gira a la derecha.',
          AnnouncementPriority.navigation,
          key: 'indicación',
        ),
      );
      expect(await older, AnnouncementOutcome.dropped);
      expect(arbiter.pending.map((a) => a.message), ['Gira a la derecha.']);
      speaker.finishCurrent();
      await critical;
      speaker.finishCurrent();
      expect(await newer, AnnouncementOutcome.spoken);
      expect(speaker.log, ['Persona muy cerca.', 'Gira a la derecha.']);
    });

    test('lo que esperó demasiado caduca y no suena', () async {
      final critical = arbiter.submit(
        announce('Persona muy cerca.', AnnouncementPriority.critical),
      );
      final guidance = arbiter.submit(
        announce(
          'Gira a la izquierda.',
          AnnouncementPriority.navigation,
          ttl: const Duration(seconds: 2),
        ),
      );
      clock = clock.add(const Duration(seconds: 3));
      speaker.finishCurrent();
      await critical;
      expect(await guidance, AnnouncementOutcome.expired);
      expect(speaker.log, ['Persona muy cerca.']);
      expect(
        await arbiter.submit(
          Announcement(
            message: 'Vieja.',
            priority: AnnouncementPriority.response,
            createdAt: clock.subtract(const Duration(minutes: 1)),
          ),
        ),
        AnnouncementOutcome.expired,
      );
    });

    test('vibra al empezar a decir un aviso, no si se descarta', () async {
      final guidance = arbiter.submit(
        announce('Gira.', AnnouncementPriority.navigation),
      );
      arbiter.submit(
        announce(
          'Persona muy cerca.',
          AnnouncementPriority.critical,
          haptic: AlertHaptic.heavy,
        ),
      );
      await guidance;
      expect(haptics, [AlertHaptic.heavy]);
      await arbiter.submit(
        announce(
          'Hay una silla.',
          AnnouncementPriority.information,
          haptic: AlertHaptic.medium,
        ),
      );
      expect(haptics, [AlertHaptic.heavy], reason: 'la narración se descartó');
    });

    test('una sola locución a la vez', () async {
      final futures = [
        for (final (message, priority) in [
          ('Hay una mesa.', AnnouncementPriority.information),
          ('Gira a la izquierda.', AnnouncementPriority.navigation),
          ('Son las diez.', AnnouncementPriority.response),
          ('Persona muy cerca.', AnnouncementPriority.critical),
          ('Semáforo en rojo.', AnnouncementPriority.navigation),
        ])
          arbiter.submit(announce(message, priority)),
      ];
      while (arbiter.current != null) {
        expect(speaker.unfinished, 1, reason: 'nunca dos voces a la vez');
        speaker.finishCurrent();
        await Future<void>.delayed(Duration.zero);
      }
      await Future.wait(futures);
      // Solo el peligro corta; lo demás espera por prioridad.
      expect(speaker.log, [
        'Hay una mesa.',
        'Persona muy cerca.',
        'Gira a la izquierda.',
        'Semáforo en rojo.',
        'Son las diez.',
      ]);
    });

    test('callar a Ethan descarta lo que esperaba', () async {
      final guidance = arbiter.submit(
        announce('Gira a la izquierda.', AnnouncementPriority.navigation),
      );
      final response = arbiter.submit(
        announce('Son las diez.', AnnouncementPriority.response),
      );
      arbiter.silence();
      speaker.finishCurrent();
      expect(await guidance, AnnouncementOutcome.interrupted);
      expect(await response, AnnouncementOutcome.dropped);
      expect(speaker.log, ['Gira a la izquierda.']);
    });
  });

  group('con Ethan (VoiceAssistant)', () {
    test(
      'barge-in: «Ethan, para» corta y descarta la respuesta en espera',
      () async {
        final output = _SlowOutput();
        final listener = _Listener();
        final voice = _voice(output, listener: listener);
        addTearDown(voice.dispose);
        voice.register(_NoScreen());
        await _settle();
        unawaited(
          voice.guidanceSpeaker.speak('En 30 metros, gira a la izquierda.'),
        );
        await _settle();
        final waiting = voice.say('Son las diez.');
        await _settle();
        expect(voice.speech.pending.single.message, 'Son las diez.');
        listener.hear('itan para');
        await _settle();
        await _settle();
        await waiting;
        expect(output.said, ['En 30 metros, gira a la izquierda.']);
        expect(voice.speech.pending, isEmpty);
      },
    );

    test('una respuesta de un turno viejo no suena aunque esperara', () async {
      final output = _SlowOutput();
      final voice = _voice(output, handsFree: false);
      addTearDown(voice.dispose);
      unawaited(voice.guidanceSpeaker.speak('Gira a la izquierda.'));
      await _settle();
      final turn = voice.turn;
      final stale = voice.say('Respuesta vieja de Gemini.', turn: turn);
      await _settle();
      // Llega otra orden: el turno cambia mientras la respuesta esperaba.
      unawaited(voice.handleHeard('ayuda'));
      await _settle();
      output.finish();
      await _settle();
      await _settle();
      output.finish();
      await _settle();
      await stale;
      expect(output.said, isNot(contains('Respuesta vieja de Gemini.')));
    });

    test(
      'un aviso crítico corta la indicación y la ruta la repite después',
      () async {
        final output = _SlowOutput();
        final voice = _voice(output, handsFree: false);
        addTearDown(voice.dispose);
        unawaited(
          voice.guidanceSpeaker.speak('En 20 metros, gira a la derecha.'),
        );
        await _settle();
        final alert = voice.say(
          'Persona muy cerca, de frente.',
          priority: AnnouncementPriority.critical,
          kind: AnnouncementKind.hazard,
        );
        await _settle();
        expect(output.stops, greaterThan(0), reason: 'la indicación se cortó');
        expect(output.said.last, 'Persona muy cerca, de frente.');
        // Lo que hace la navegación al terminar el aviso (onAlert → repeat).
        unawaited(
          alert.then(
            (_) =>
                voice.guidanceSpeaker.speak('En 20 metros, gira a la derecha.'),
          ),
        );
        output.finish();
        await _settle();
        await _settle();
        expect(output.said, [
          'En 20 metros, gira a la derecha.',
          'Persona muy cerca, de frente.',
          'En 20 metros, gira a la derecha.',
        ]);
        output.finish();
      },
    );

    test(
      'con TalkBack: mismo orden, el aviso va al lector de pantalla',
      () async {
        final reader = _SlowOutput();
        final voice = VoiceAssistant(
          cloud: _SlowOutput(),
          system: _SlowOutput(),
          screenReader: reader,
          listener: _Listener(),
          cue: _Cue(),
          beepGuard: _Beep(),
          screenReaderActive: () => true,
          handsFree: false,
        );
        addTearDown(voice.dispose);
        unawaited(
          voice.say(
            'Hay una silla.',
            priority: AnnouncementPriority.information,
          ),
        );
        await _settle();
        unawaited(
          voice.say(
            'Escalón adelante.',
            priority: AnnouncementPriority.critical,
          ),
        );
        await _settle();
        expect(reader.said, ['Hay una silla.', 'Escalón adelante.']);
        expect(voice.speech.current?.message, 'Escalón adelante.');
        reader.finish();
      },
    );
  });

  group('lo que dice la cámara sola (para toda la app)', () {
    late PerceptionHost host;
    late SpeechArbiter arbiter;
    late _Speaker speaker;
    late _Alerts alerts;
    late _Narrator narrator;
    late _Lights lights;
    late AutomaticAnnouncements announcements;
    var voiceFree = true;

    void scene([List<DetectedObject> objects = const []]) {
      final engine = host.engine!;
      engine.acceptDetection(_result(objects), generation: engine.generation);
    }

    setUp(() {
      host = PerceptionHost(
        engineFactory: _engine,
        releaseGrace: const Duration(seconds: 5),
        observeLifecycle: false,
      );
      speaker = _Speaker();
      arbiter = SpeechArbiter(speak: speaker.speak);
      alerts = _Alerts();
      narrator = _Narrator();
      lights = _Lights();
      voiceFree = true;
      announcements = AutomaticAnnouncements(
        host: host,
        arbiter: arbiter,
        voiceFree: () => voiceFree,
        speech: AutomaticSpeech(
          trafficLights: lights,
          alerts: alerts,
          narrator: narrator,
        ),
        observeLifecycle: false,
      );
    });

    tearDown(() {
      announcements.dispose();
      host.dispose();
    });

    test('Explorar → navegación no reinicia los cooldowns', () {
      final explore = host.acquire(
        'explorar',
        speech: AutomaticSpeechMode.full,
      );
      scene();
      final searching = host.keepAlive(
        'navegación',
        speech: AutomaticSpeechMode.criticalOnly,
      )!;
      explore.release();
      scene();
      final route = host.acquire(
        'cámara de la navegación',
        speech: AutomaticSpeechMode.full,
        narratorConfig: const SceneNarratorConfig(
          minimumInterval: Duration(seconds: 6),
          repeatAfter: Duration(seconds: 30),
        ),
      );
      scene();
      expect(alerts.evaluations, 3, reason: 'el mismo gestor de avisos');
      expect(alerts.resets, 0, reason: 'sus cooldowns siguen');
      expect(identical(announcements.speech.alerts, alerts), isTrue);
      // Silenciar y activar los avisos sí empieza de cero (como antes).
      route.requestAnnouncementReset();
      scene();
      expect(alerts.resets, 1);
      searching.release();
      route.release();
    });

    test('buscando el destino solo salen los avisos críticos', () async {
      host.acquire('navegación', speech: AutomaticSpeechMode.criticalOnly);
      lights.next = _light(TrafficLightState.green);
      narrator.next = 'Hay una silla a la izquierda.';
      scene();
      expect(speaker.log, isEmpty, reason: 'ni semáforo ni narración');
      expect(lights.takes, 0);
      alerts.next = const HazardAlert(
        kind: HazardAlertKind.object,
        message: 'Persona muy cerca, de frente.',
      );
      scene();
      expect(speaker.log, ['Persona muy cerca, de frente.']);
      expect(arbiter.current?.priority, AnnouncementPriority.critical);
    });

    test(
      'el semáforo va después del peligro y antes de la narración',
      () async {
        final lease = host.acquire(
          'explorar',
          speech: AutomaticSpeechMode.full,
        );
        final spokenAlerts = <HazardAlert>[];
        lease.onAlert = (alert, spoken) => spokenAlerts.add(alert);
        lights.next = _light(TrafficLightState.red);
        narrator.next = 'Hay una silla.';
        scene();
        expect(speaker.log, ['Semáforo en rojo.']);
        expect(arbiter.current?.kind, AnnouncementKind.trafficLight);
        expect(arbiter.current?.priority, AnnouncementPriority.navigation);
        expect(arbiter.current?.haptic, AlertHaptic.heavy);
        expect(spokenAlerts.single.kind, HazardAlertKind.trafficLight);
        // Mientras suena un aviso, el semáforo no se toma (no lo corta).
        speaker.finishCurrent();
        await _settle();
        alerts.next = const HazardAlert(
          kind: HazardAlertKind.blocked,
          message: 'Algo tapa el camino.',
        );
        scene();
        alerts.next = null;
        final takes = lights.takes;
        scene();
        expect(lights.takes, takes, reason: 'espera al aviso en curso');
        expect(speaker.log.last, 'Algo tapa el camino.');
      },
    );

    test('la narración solo con la voz libre y como información', () {
      host.acquire('explorar', speech: AutomaticSpeechMode.full);
      narrator.next = 'Hay una silla a la izquierda.';
      voiceFree = false;
      scene();
      expect(speaker.log, isEmpty);
      voiceFree = true;
      scene();
      expect(speaker.log, ['Hay una silla a la izquierda.']);
      expect(arbiter.current?.priority, AnnouncementPriority.information);
    });

    test('sin pantalla que hable, la cámara no dice nada', () {
      host.acquire('navegación');
      alerts.next = const HazardAlert(
        kind: HazardAlertKind.object,
        message: 'Persona muy cerca.',
      );
      scene();
      expect(speaker.log, isEmpty);
    });

    test('lo que no se anuncia sigue en la escena para preguntar', () {
      host.acquire('explorar', speech: AutomaticSpeechMode.full);
      scene([
        detected('chair', const Rect.fromLTRB(0.05, 0.6, 0.2, 0.9)),
        detected('cup', const Rect.fromLTRB(0.8, 0.5, 0.85, 0.55)),
      ]);
      expect(speaker.log, isEmpty, reason: 'nada se anunció');
      expect(host.scene!.objects.map((o) => o.label), ['chair', 'cup']);
    });

    test('la percepción nunca habla por su cuenta', () {
      host.acquire('explorar', speech: AutomaticSpeechMode.full);
      announcements.dispose();
      alerts.next = const HazardAlert(
        kind: HazardAlertKind.object,
        message: 'Persona muy cerca.',
      );
      scene();
      expect(speaker.log, isEmpty);
      // Para el tearDown.
      announcements = AutomaticAnnouncements(
        host: host,
        arbiter: arbiter,
        voiceFree: () => true,
        observeLifecycle: false,
      );
    });
  });
}

Future<void> _settle() => Future<void>.delayed(Duration.zero);

TrafficLightAnnouncement _light(TrafficLightState state) =>
    TrafficLightAnnouncement(
      state: state,
      pedestrian: false,
      message: 'Semáforo en ${state.spanishLabel}.',
      changed: true,
    );

VoiceAssistant _voice(
  VoiceOutput output, {
  SpeechListener? listener,
  bool handsFree = true,
}) => VoiceAssistant(
  cloud: output,
  system: _SlowOutput(),
  screenReader: _SlowOutput(),
  listener: listener ?? _Listener(),
  cue: _Cue(),
  beepGuard: _Beep(),
  screenReaderActive: () => false,
  handsFree: handsFree,
);

/// Voz de mentira: suena hasta [finishCurrent]; una nueva corta la anterior
/// (como el asistente).
class _Speaker {
  final log = <String>[];
  final _open = <Completer<void>>[];

  int get unfinished => _open.where((c) => !c.isCompleted).length;

  Future<void> speak(String text, {required bool listenAfter, int? turn}) {
    log.add(text);
    for (final previous in _open) {
      if (!previous.isCompleted) previous.complete();
    }
    final completer = Completer<void>();
    _open.add(completer);
    return completer.future;
  }

  void finishCurrent() {
    for (final completer in _open) {
      if (!completer.isCompleted) completer.complete();
    }
  }
}

class _SlowOutput implements VoiceOutput {
  final said = <String>[];
  int stops = 0;
  Completer<void>? _current;

  void finish() {
    final current = _current;
    if (current != null && !current.isCompleted) current.complete();
  }

  @override
  Future<void> say(String text, {required VoiceLevelListener onLevel}) {
    said.add(text);
    return (_current = Completer<void>()).future;
  }

  @override
  Future<void> stop() async {
    stops++;
    finish();
  }

  @override
  Future<void> dispose() => stop();
}

class _Listener implements SpeechListener {
  void Function(String)? _onWords;
  void Function()? _onEnd;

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

/// Pantalla mínima para que la escucha continua se active.
class _NoScreen implements VoiceCommandHandler {
  @override
  String get voiceScreenName => 'Navegación';

  @override
  String get voiceScreenHelp => '';

  @override
  Future<bool> handleVoiceCommand(VoiceCommand command) async => false;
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

class _Alerts implements HazardAlertManager {
  HazardAlert? next;
  int evaluations = 0;
  int resets = 0;

  @override
  HazardAlert? evaluate({
    required MobilitySnapshot snapshot,
    required List<HazardAssessment> assessments,
    required DateTime now,
    bool trafficLightInView = false,
  }) {
    evaluations++;
    return next;
  }

  @override
  void reset() => resets++;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Narrator implements SceneNarrator {
  String? next;

  @override
  SceneNarratorConfig get config => const SceneNarratorConfig();

  @override
  String? evaluate({
    required MobilitySnapshot snapshot,
    required List<HazardAssessment> assessments,
    required DateTime now,
  }) => next;

  @override
  void markSpoken(DateTime now) {}

  @override
  void reset() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Lights implements TrafficLightAnnouncer {
  TrafficLightAnnouncement? next;
  int takes = 0;

  /// Sin semáforo a la vista, salvo que la prueba lo ponga.
  @override
  DetectedObject? current;

  @override
  TrafficLightAnnouncement? take(DateTime now, {bool onlyChange = false}) {
    takes++;
    final light = next;
    next = null;
    return light;
  }

  @override
  void reset() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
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
