import 'dart:async';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/models/detected_object.dart';
import 'package:navi_eyes/models/traffic_light_observation.dart';
import 'package:navi_eyes/screens/camera_preview_screen.dart';
import 'package:navi_eyes/services/hazard/automatic_speech.dart';
import 'package:navi_eyes/services/hazard/hazard_alerts.dart';
import 'package:navi_eyes/services/hazard/hazard_scorer.dart';
import 'package:navi_eyes/services/hazard/scene_narrator.dart';
import 'package:navi_eyes/services/mobility/mobility_perception.dart';
import 'package:navi_eyes/services/traffic_light/traffic_light_announcer.dart';
import 'package:navi_eyes/services/voice/listening_cue.dart';
import 'package:navi_eyes/services/voice/recognizer_beep.dart';
import 'package:navi_eyes/services/voice/speech_listener.dart';
import 'package:navi_eyes/services/voice/voice_assistant.dart';
import 'package:navi_eyes/services/voice/voice_commands.dart';
import 'package:navi_eyes/services/voice/voice_output.dart';

import 'support/mobility_fixtures.dart';

/// E0: caracteriza el comportamiento actual de percepción y voz, para que
/// la extracción de la percepción (E1) no lo cambie.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('lo que dice la cámara sola (precedencia actual)', () {
    late _Alerts alerts;
    late _Narrator narrator;
    late _Lights lights;
    late AutomaticSpeech speech;
    final snapshot = MobilityPerception().update(
      objects: const [],
      frameWidth: frameWidth,
      frameHeight: frameHeight,
      generation: 1,
      timestamp: at(1000),
    );

    AutomaticSpeechDecision? evaluate({
      bool enabled = true,
      bool urgentSpeaking = false,
      bool voiceFree = true,
    }) => speech.evaluate(
      snapshot: snapshot,
      assessments: const [],
      enabled: enabled,
      urgentSpeaking: urgentSpeaking,
      voiceFree: voiceFree,
    );

    setUp(() {
      alerts = _Alerts();
      narrator = _Narrator();
      lights = _Lights();
      speech = AutomaticSpeech(
        trafficLights: lights,
        alerts: alerts,
        narrator: narrator,
      );
    });

    test('con los avisos silenciados no dice nada (ni evalúa)', () {
      alerts.next = const HazardAlert(
        kind: HazardAlertKind.object,
        message: 'Persona muy cerca.',
      );
      lights.next = _light(TrafficLightState.red);
      narrator.next = 'Hay una silla.';
      expect(evaluate(enabled: false), isNull);
      expect(alerts.evaluations, 0);
      expect(lights.takes, 0);
      expect(narrator.evaluations, 0);
    });

    test('un aviso de peligro gana a todo y cuenta como narración', () {
      alerts.next = const HazardAlert(
        kind: HazardAlertKind.object,
        message: 'Persona muy cerca, de frente.',
      );
      lights.next = _light(TrafficLightState.green);
      narrator.next = 'Hay una silla.';
      final decision = evaluate(urgentSpeaking: true, voiceFree: false)!;
      expect(decision.kind, AutomaticSpeechKind.alert);
      expect(decision.message, 'Persona muy cerca, de frente.');
      expect(decision.alert?.kind, HazardAlertKind.object);
      expect(decision.haptic, AlertHaptic.heavy);
      expect(narrator.marked, [at(1000)]);
      expect(lights.takes, 0, reason: 'el semáforo no se toma');
      expect(narrator.evaluations, 0);
    });

    test('vibración: fuerte para choque y para bache o calzada a los pies '
        '(P0), media para lo demás', () {
      const critical = HazardAlertLevel.critical, high = HazardAlertLevel.high;
      for (final (kind, level, haptic) in [
        (HazardAlertKind.object, critical, AlertHaptic.heavy),
        (HazardAlertKind.blocked, critical, AlertHaptic.heavy),
        (HazardAlertKind.closeSurface, critical, AlertHaptic.heavy),
        (HazardAlertKind.groundDrop, critical, AlertHaptic.heavy),
        (HazardAlertKind.road, critical, AlertHaptic.heavy),
        (HazardAlertKind.stairs, critical, AlertHaptic.medium),
        (HazardAlertKind.obstacle, critical, AlertHaptic.medium),
        (HazardAlertKind.groundDrop, high, AlertHaptic.medium),
        (HazardAlertKind.road, high, AlertHaptic.medium),
        (HazardAlertKind.approaching, high, AlertHaptic.medium),
      ]) {
        alerts.next = HazardAlert(kind: kind, message: 'aviso', level: level);
        expect(evaluate()!.haptic, haptic, reason: '$kind $level');
      }
    });

    test('sin peligro, el semáforo va antes que la narración', () {
      lights.next = _light(TrafficLightState.red);
      narrator.next = 'Hay una silla.';
      final red = evaluate()!;
      expect(red.kind, AutomaticSpeechKind.trafficLight);
      expect(red.message, 'Semáforo en rojo.');
      expect(red.alert?.kind, HazardAlertKind.trafficLight);
      expect(red.haptic, AlertHaptic.heavy, reason: 'rojo vibra fuerte');
      expect(narrator.marked, [at(1000)]);
      expect(narrator.evaluations, 0);

      lights.next = _light(TrafficLightState.green);
      expect(evaluate()!.haptic, AlertHaptic.medium);
    });

    test('el semáforo espera si Ethan está diciendo otro aviso', () {
      lights.next = _light(TrafficLightState.green);
      narrator.next = 'Hay una silla.';
      final decision = evaluate(urgentSpeaking: true)!;
      expect(lights.takes, 0);
      expect(decision.kind, AutomaticSpeechKind.narration);
    });

    test('el semáforo suena aunque la voz no esté libre', () {
      lights.next = _light(TrafficLightState.yellow);
      expect(
        evaluate(voiceFree: false)!.kind,
        AutomaticSpeechKind.trafficLight,
      );
    });

    test('la narración solo con la voz libre', () {
      narrator.next = 'Hay una silla a la izquierda.';
      expect(evaluate(voiceFree: false), isNull);
      expect(narrator.evaluations, 0);
      final decision = evaluate()!;
      expect(decision.kind, AutomaticSpeechKind.narration);
      expect(decision.message, 'Hay una silla a la izquierda.');
      expect(decision.alert, isNull);
      expect(decision.haptic, isNull);
    });

    test('sin nada que decir, no dice nada', () {
      expect(evaluate(), isNull);
    });

    test('reiniciar limpia avisos, narración y semáforo', () {
      speech.reset();
      expect(alerts.resets, 1);
      expect(narrator.resets, 1);
      expect(lights.resets, 1);
    });
  });

  group('cuándo la voz está libre para narrar', () {
    test('sin asistente: libre', () {
      expect(voiceFreeForNarration(null), isTrue);
    });

    test('Ethan en silencio: libre; hablando o conversando: no', () async {
      final slow = _SlowOutput();
      final voice = _voice(slow, handsFree: false);
      addTearDown(voice.dispose);
      expect(voiceFreeForNarration(voice), isTrue);
      unawaited(voice.say('Hola, soy Ethan.'));
      await _settle();
      expect(voice.activity, VoiceActivity.speaking);
      expect(voiceFreeForNarration(voice), isFalse);
      await slow.stop();
      await _settle();
      unawaited(voice.handleHeard('ayuda'));
      await _settle();
      await slow.stop();
      await _settle();
      expect(voice.inConversation, isTrue);
      expect(voiceFreeForNarration(voice), isFalse);
    });

    test('escuchando de fondo: libre; escuchando una orden: no', () async {
      final listener = _Listener();
      final voice = _voice(_Output(), listener: listener);
      addTearDown(voice.dispose);
      voice.register(_Screen());
      for (var i = 0; i < 50 && !voice.listeningInBackground; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(voice.listeningInBackground, isTrue);
      expect(voiceFreeForNarration(voice), isTrue);
      await voice.toggleListening();
      expect(voice.activity, VoiceActivity.listening);
      expect(voiceFreeForNarration(voice), isFalse);
    });
  });

  group('describeDetections', () {
    DetectedObject object(
      String label,
      double centerX, {
      double confidence = 0.8,
      TrafficLightObservation? light,
    }) {
      final box = Rect.fromCenter(
        center: Offset(centerX, 0.5),
        width: 0.1,
        height: 0.2,
      );
      final base = detected(label, box, confidence: confidence);
      return light == null ? base : base.copyWith(trafficLight: light);
    }

    test('frente, izquierda y derecha, en ese orden', () {
      expect(
        describeDetections([
          object('chair', 0.9),
          object('person', 0.1),
          object('car', 0.5),
        ]),
        'Frente: Automóvil. Izquierda: Persona. Derecha: Silla.',
      );
    });

    test('en cada zona, de mayor a menor confianza y sin repetir', () {
      expect(
        describeDetections([
          object('cup', 0.5, confidence: 0.4),
          object('person', 0.5, confidence: 0.9),
          object('person', 0.55, confidence: 0.7),
        ]),
        'Frente: Persona, Taza.',
      );
    });

    test('también nombra lo que no se anuncia solo', () {
      // Sillas, tazas o bancos no generan avisos, pero se describen.
      expect(
        describeDetections([object('bench', 0.2), object('cup', 0.8)]),
        'Izquierda: Banco. Derecha: Taza.',
      );
    });

    test('semáforos: vehicular, peatonal, sin luz y desconocido', () {
      TrafficLightObservation light(
        TrafficLightState state, {
        bool pedestrian = false,
      }) => TrafficLightObservation(
        state: state,
        probability: 0.9,
        probabilities: const [],
        pedestrian: pedestrian,
      );
      expect(
        describeDetections([
          object('traffic light', 0.5, light: light(TrafficLightState.green)),
        ]),
        'Frente: semáforo en verde.',
      );
      expect(
        describeDetections([
          object(
            'traffic light',
            0.5,
            light: light(TrafficLightState.red, pedestrian: true),
          ),
        ]),
        'Frente: semáforo peatonal en rojo.',
      );
      expect(
        describeDetections([
          object('traffic light', 0.5, light: light(TrafficLightState.off)),
        ]),
        'Frente: semáforo sin luz visible.',
      );
      // Desconocido: se nombra como objeto, sin inventar el color.
      expect(
        describeDetections([
          object('traffic light', 0.5, light: light(TrafficLightState.unknown)),
        ]),
        'Frente: Semáforo.',
      );
    });

    test('nunca afirma que el camino está libre', () {
      expect(
        describeDetections(const []),
        'No se detectan objetos en este momento.',
      );
      expect(
        describeDetections(null),
        'El reconocimiento todavía se está preparando.',
      );
    });
  });
}

TrafficLightAnnouncement _light(TrafficLightState state) =>
    TrafficLightAnnouncement(
      state: state,
      pedestrian: false,
      message: 'Semáforo en ${state.spanishLabel}.',
      changed: true,
    );

Future<void> _settle() => Future<void>.delayed(Duration.zero);

VoiceAssistant _voice(
  VoiceOutput output, {
  SpeechListener? listener,
  bool handsFree = true,
}) => VoiceAssistant(
  cloud: output,
  system: _Output(),
  screenReader: _Output(),
  listener: listener ?? _Listener(),
  cue: _Cue(),
  beepGuard: _Beep(),
  screenReaderActive: () => false,
  handsFree: handsFree,
);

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
  int evaluations = 0;
  int resets = 0;
  final marked = <DateTime>[];

  @override
  String? evaluate({
    required MobilitySnapshot snapshot,
    required List<HazardAssessment> assessments,
    required DateTime now,
  }) {
    evaluations++;
    return next;
  }

  @override
  void markSpoken(DateTime now) => marked.add(now);

  @override
  void reset() => resets++;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Lights implements TrafficLightAnnouncer {
  TrafficLightAnnouncement? next;
  int takes = 0;

  /// Sin semáforo a la vista, salvo que la prueba lo ponga.
  @override
  DetectedObject? current;
  int resets = 0;

  @override
  TrafficLightAnnouncement? take(DateTime now, {bool onlyChange = false}) {
    takes++;
    return next;
  }

  @override
  void reset() => resets++;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Screen implements VoiceCommandHandler {
  @override
  String get voiceScreenName => 'Explorar entorno';

  @override
  String get voiceScreenHelp => '';

  @override
  Future<bool> handleVoiceCommand(VoiceCommand command) async =>
      command.intent == VoiceIntent.help;
}

class _Output implements VoiceOutput {
  @override
  Future<void> say(String text, {required VoiceLevelListener onLevel}) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}
}

class _SlowOutput implements VoiceOutput {
  Completer<void>? _current;

  @override
  Future<void> say(String text, {required VoiceLevelListener onLevel}) =>
      (_current = Completer<void>()).future;

  @override
  Future<void> stop() async {
    final current = _current;
    if (current != null && !current.isCompleted) current.complete();
  }

  @override
  Future<void> dispose() => stop();
}

class _Listener implements SpeechListener {
  void Function()? _onEnd;

  @override
  Future<bool> start({
    required void Function(String words) onWords,
    required VoiceLevelListener onLevel,
    required void Function() onEnd,
    bool continuous = false,
  }) async {
    _onEnd = onEnd;
    return true;
  }

  @override
  Future<void> stop() async {
    final onEnd = _onEnd;
    _onEnd = null;
    onEnd?.call();
  }

  @override
  Future<void> cancel() async => _onEnd = null;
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
