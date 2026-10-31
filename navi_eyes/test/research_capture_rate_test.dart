import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/services/communication/announcement.dart';
import 'package:navi_eyes/services/fusion/fusion_timeline.dart';
import 'package:navi_eyes/services/research/research_controller.dart';
import 'package:navi_eyes/services/research/research_store.dart';
import 'package:navi_eyes/services/research/research_voice_pause.dart';
import 'package:navi_eyes/services/traffic_light/traffic_light_field_recorder.dart';
import 'package:navi_eyes/services/voice/listening_cue.dart';
import 'package:navi_eyes/services/voice/recognizer_beep.dart';
import 'package:navi_eyes/services/voice/speech_listener.dart';
import 'package:navi_eyes/services/voice/voice_assistant.dart';
import 'package:navi_eyes/services/voice/voice_output.dart';

// TEST DATA: capturas sintéticas, nunca resultados.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late ResearchStore store;
  var us = 1000000;

  ResearchController controller({ResearchVoicePause? voicePause}) =>
      ResearchController(
        store,
        automaticSampling: false,
        voicePause: voicePause,
        fieldRecorder: TrafficLightFieldRecorder(
          root: () async => Directory('${temp.path}/field'),
        ),
        clockFactory: () => FusionClock(
          monotonicUs: () => us,
          utcNow: () => DateTime.utc(2026, 10, 30),
        ),
      );

  Future<ResearchController> recording({ResearchVoicePause? voicePause}) async {
    final c = controller(voicePause: voicePause);
    await c.createSession(scenarioId: 'scenario', leakageGroupId: 'group');
    await c.start();
    return c;
  }

  Map<String, dynamic> conditions(ResearchController c) =>
      jsonDecode(
            File(
              '${store.sessionDirectory(c.session!.sessionId).path}/capture_conditions.json',
            ).readAsStringSync(),
          )
          as Map<String, dynamic>;

  setUp(() async {
    us = 1000000;
    temp = await Directory.systemTemp.createTemp('navi-rate-');
    store = ResearchStore(Directory('${temp.path}/fusion_research'));
  });
  tearDown(() async {
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  group('frecuencia de muestreo', () {
    test('un tick unos ms antes del segundo se captura', () async {
      final c = await recording();
      expect(c.sample(), isTrue);
      us += 997000;
      expect(c.sample(), isTrue);
      await c.close();
      c.dispose();
    });

    test('dos ticks muy seguidos no duplican la muestra', () async {
      final c = await recording();
      expect(c.sample(), isTrue);
      us += 50000;
      expect(c.sample(), isFalse);
      us += 849999;
      expect(c.sample(), isFalse); // 899.999 µs: aún dentro del mismo segundo.
      us += 1;
      expect(c.sample(), isTrue); // Justo en el mínimo.
      us += 1000;
      expect(c.sample(), isFalse);
      us += 1000000;
      await c.close();
      expect(c.written, 2);
      c.dispose();
    });

    test('90 s con temporizador impreciso dan ~90 filas', () async {
      final c = await recording();
      final base = us;
      // Medido en el S24 FE: unos ms antes o hasta ~90 ms tarde.
      final jitter = Random(8);
      for (var n = 1; n <= 90; n++) {
        us = base + n * 1000000 + jitter.nextInt(95000) - 5000;
        c.sample();
        // A 1 Hz real la escritura termina antes del siguiente tick.
        while (c.pending > 0) {
          await Future<void>.delayed(const Duration(milliseconds: 1));
        }
      }
      us = base + 90 * 1000000 + 100000;
      await c.close();
      expect(c.written, 90);
      expect(c.dropped, 0);
      final records = (await store.index(c.session!.sessionId)).records;
      expect(records, hasLength(90));
      for (var i = 1; i < records.length; i++) {
        expect(
          records[i].us - records[i - 1].us,
          greaterThanOrEqualTo(ResearchController.minimumSampleGapUs),
        );
      }
      c.dispose();
    });
  });

  group('la escucha de Ethan durante la captura', () {
    late _Pause pause;
    setUp(() => pause = _Pause());

    test('se pausa al iniciar y vuelve al terminar', () async {
      final c = controller(voicePause: pause);
      await c.createSession(scenarioId: 'scenario', leakageGroupId: 'group');
      expect(pause.log, isEmpty); // Crear la sesión no la toca.
      await c.start();
      expect(pause.log, ['pause']);
      us += 1000000;
      await c.stop();
      expect(pause.log, ['pause', 'resume']);
      expect(conditions(c)['voice_listening_paused'], isTrue);
      await c.close();
      c.dispose();
    });

    test('sin asistente queda registrado que no se pausó', () async {
      final c = await recording();
      expect(conditions(c)['voice_listening_paused'], isFalse);
      await c.close();
      c.dispose();
    });

    test('vuelve aunque la captura no llegue a iniciar', () async {
      final c = controller(voicePause: pause);
      await c.createSession(scenarioId: 'scenario', leakageGroupId: 'group');
      // El almacén nunca sobrescribe: un archivo previo hace fallar el inicio.
      await File(
        '${store.sessionDirectory(c.session!.sessionId).path}/capture_conditions.json',
      ).writeAsString('{}');
      await expectLater(c.start(), throwsA(anything));
      expect(c.state, ResearchCaptureState.error);
      expect(pause.log, ['pause', 'resume']);
      c.dispose();
    });

    test('vuelve aunque se cierre la pantalla grabando', () async {
      final c = await recording(voicePause: pause);
      us += 1000000;
      await c.close();
      expect(pause.log.last, 'resume');
      c.dispose();
    });

    group('con el asistente real', () {
      late _Listener listener;
      late _Output output;
      late VoiceAssistant voice;

      Future<void> waitForResume() =>
          Future<void>.delayed(const Duration(milliseconds: 500));

      setUp(() async {
        listener = _Listener();
        output = _Output();
        voice = VoiceAssistant(
          cloud: output,
          system: output,
          screenReader: output,
          listener: listener,
          cue: _Cue(),
          beepGuard: _Beep(),
          screenReaderActive: () => false,
        );
        voice.register(_Screen());
        await waitForResume();
      });
      tearDown(() => voice.dispose());

      test('cierra el micrófono y lo abre de nuevo al terminar', () async {
        expect(voice.listeningInBackground, isTrue);
        final p = AssistantVoicePause(voice);
        expect(p.pause(), isTrue);
        await waitForResume();
        expect(voice.listeningInBackground, isFalse);
        expect(listener.listening, isFalse);
        p.resume();
        await waitForResume();
        expect(voice.handsFree, isTrue);
        expect(voice.listeningInBackground, isTrue);
      });

      test('los avisos de peligro siguen sonando en la pausa', () async {
        final p = AssistantVoicePause(voice)..pause();
        await waitForResume();
        await voice.say(
          'Peligro al frente.',
          priority: AnnouncementPriority.critical,
        );
        expect(output.said, contains('Peligro al frente.'));
        // Hablar no reabre el micrófono mientras dure la pausa.
        await waitForResume();
        expect(listener.listening, isFalse);
        p.resume();
      });

      test('si la persona ya la tenía apagada, sigue apagada', () async {
        voice.setHandsFree(false);
        final p = AssistantVoicePause(voice);
        expect(p.pause(), isTrue);
        p.resume();
        expect(voice.handsFree, isFalse);
      });

      test('resume dos veces no cambia nada', () async {
        final p = AssistantVoicePause(voice)..pause();
        p.resume();
        voice.setHandsFree(false); // La persona la apaga después.
        p.resume();
        expect(voice.handsFree, isFalse);
      });
    });
  });
}

class _Pause implements ResearchVoicePause {
  final log = <String>[];

  @override
  bool pause() {
    log.add('pause');
    return true;
  }

  @override
  void resume() {
    if (log.isNotEmpty && log.last == 'pause') log.add('resume');
  }
}

class _Screen implements VoiceCommandHandler {
  @override
  String get voiceScreenName => 'Modo investigación';

  @override
  String get voiceScreenHelp => '';

  @override
  Future<bool> handleVoiceCommand(_) async => false;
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
  void Function()? _onEnd;
  bool get listening => _onEnd != null;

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
