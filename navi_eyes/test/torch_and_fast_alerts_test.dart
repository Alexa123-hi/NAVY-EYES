import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/app/app_voice_commands.dart';
import 'package:navi_eyes/services/camera/torch.dart';
import 'package:navi_eyes/services/communication/announcement.dart';
import 'package:navi_eyes/services/voice/listening_cue.dart';
import 'package:navi_eyes/services/voice/recognizer_beep.dart';
import 'package:navi_eyes/services/voice/speech_listener.dart';
import 'package:navi_eyes/services/voice/voice_assistant.dart';
import 'package:navi_eyes/services/voice/voice_commands.dart';
import 'package:navi_eyes/services/voice/voice_output.dart';

/// «Ethan, enciende la linterna» y avisos de peligro sin esperar a la red.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('linterna', () {
    VoiceIntent intent(String heard) => parseVoiceCommand(heard).intent;

    test('frases para encender y apagar', () {
      for (final heard in [
        'enciende la linterna',
        'prende el flash',
        'Ethan, activa la linterna por favor',
        'pon la luz del celular',
      ]) {
        expect(intent(heard), VoiceIntent.torchOn, reason: heard);
      }
      for (final heard in [
        'apaga la linterna',
        'quita el flash',
        'apaga la luz de la cámara',
      ]) {
        expect(intent(heard), VoiceIntent.torchOff, reason: heard);
      }
      // Lo de antes sigue igual.
      expect(intent('silencia los avisos'), VoiceIntent.muteAlerts);
      expect(intent('apaga la cámara'), VoiceIntent.muteAlerts);
      expect(intent('activa la ubicación'), VoiceIntent.enableLocation);
    });

    test('solo de 6 de la tarde a 6 de la mañana', () {
      expect(torchAvailableAt(DateTime(2026, 11, 2, 17, 59)), isFalse);
      expect(torchAvailableAt(DateTime(2026, 11, 2, 18)), isTrue);
      expect(torchAvailableAt(DateTime(2026, 11, 2, 23, 30)), isTrue);
      expect(torchAvailableAt(DateTime(2026, 11, 3, 5, 59)), isTrue);
      expect(torchAvailableAt(DateTime(2026, 11, 3, 6)), isFalse);
    });

    test('sin cámara abierta, Ethan explica cómo pedirla', () async {
      final output = _Output();
      final voice = _voice(cloud: output, system: output);
      addTearDown(voice.dispose);
      final commands = AppVoiceCommands(
        voice: voice,
        navigator: () => null,
        now: () => DateTime(2026, 11, 2, 19),
      );
      await commands.handleVoiceCommand(
        parseVoiceCommand('enciende la linterna'),
      );
      expect(output.said.last, torchNeedsCameraMessage);
    });
  });

  group('avisos rápidos', () {
    test(
      'un peligro sin audio listo espera un momento la voz de Ethan',
      () async {
        final cloud = _PreparedOutput();
        final system = _Output();
        final voice = _voice(cloud: cloud, system: system);
        addTearDown(voice.dispose);
        const alert = 'Cuidado, persona al frente, cerca.';

        await voice.say(
          alert,
          priority: AnnouncementPriority.critical,
          kind: AnnouncementKind.hazard,
        );
        expect(cloud.said, [alert], reason: 'llegó a tiempo: voz de Ethan');
        expect(system.said, isEmpty);
      },
    );

    test('si la red tarda, el peligro no espera: voz del teléfono', () async {
      final cloud = _PreparedOutput()..slow = Completer<void>();
      final system = _Output();
      final voice = _voice(cloud: cloud, system: system);
      addTearDown(voice.dispose);
      const alert = 'Cuidado, persona al frente, cerca.';

      final watch = Stopwatch()..start();
      await voice.say(
        alert,
        priority: AnnouncementPriority.critical,
        kind: AnnouncementKind.hazard,
      );
      expect(system.said, [alert]);
      expect(cloud.said, isEmpty);
      expect(
        watch.elapsed,
        lessThan(
          VoiceAssistant.urgentAudioWait + const Duration(milliseconds: 500),
        ),
      );

      // Cuando llega, la próxima vez ya suena con Ethan.
      cloud.slow!.complete();
      await Future<void>.delayed(Duration.zero);
      await voice.say(
        alert,
        priority: AnnouncementPriority.critical,
        kind: AnnouncementKind.hazard,
        dedupKey: 'otra',
      );
      expect(cloud.said, [alert], reason: 'ya estaba listo: voz de Ethan');
    });

    test('una respuesta normal espera la voz de Ethan', () async {
      final cloud = _PreparedOutput();
      final system = _Output();
      final voice = _voice(cloud: cloud, system: system);
      addTearDown(voice.dispose);
      await voice.say('Son las siete de la noche.');
      expect(cloud.said, ['Son las siete de la noche.']);
      expect(system.said, isEmpty);
    });

    test('precargar pasa las frases tal como se dirán', () {
      final cloud = _PreparedOutput();
      final voice = _voice(cloud: cloud, system: _Output());
      addTearDown(voice.dispose);
      voice.prepareSpeech(['Hola, soy Ethan.']);
      expect(cloud.prepared, ['Hola, soy Itan.']);
    });
  });
}

VoiceAssistant _voice({
  required VoiceOutput cloud,
  required VoiceOutput system,
}) => VoiceAssistant(
  cloud: cloud,
  system: system,
  screenReader: system,
  listener: _Listener(),
  cue: _Cue(),
  beepGuard: _Beep(),
  screenReaderActive: () => false,
  handsFree: false,
);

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

/// Voz de la nube de mentira: solo lo preparado está listo.
class _PreparedOutput extends _Output implements PreparedSpeech {
  final prepared = <String>[];

  /// Red lenta: el audio llega cuando se completa.
  Completer<void>? slow;

  @override
  bool isReady(String text) => prepared.contains(text);

  @override
  Future<void> prepare(Iterable<String> texts) async {
    final list = texts.toList();
    if (slow case final wait?) await wait.future;
    prepared.addAll(list);
  }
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
