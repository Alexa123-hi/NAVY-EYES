import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/app/app_voice_commands.dart';
import 'package:navi_eyes/models/location_observation.dart';
import 'package:navi_eyes/services/location/location_service_activator.dart';
import 'package:navi_eyes/services/location/location_settings_service.dart';
import 'package:navi_eyes/services/voice/listening_cue.dart';
import 'package:navi_eyes/services/voice/recognizer_beep.dart';
import 'package:navi_eyes/services/voice/speech_listener.dart';
import 'package:navi_eyes/services/voice/voice_assistant.dart';
import 'package:navi_eyes/services/voice/voice_commands.dart';
import 'package:navi_eyes/services/voice/voice_output.dart';

/// «Ethan, activa la ubicación»: el aviso oficial de Android, con voz.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('frases para activar la ubicación', () {
    VoiceIntent intent(String heard) => parseVoiceCommand(heard).intent;
    for (final heard in [
      'activa la ubicación',
      'Itan, activa mi ubicación',
      'enciende el GPS',
      'prende la localización',
      'activa el gps por favor',
    ]) {
      expect(intent(heard), VoiceIntent.enableLocation, reason: heard);
    }
    // «¿Dónde estoy?» y «mi ubicación» siguen siendo preguntar dónde está.
    expect(intent('¿dónde estoy?'), VoiceIntent.whereAmI);
    expect(intent('dime mi ubicación'), VoiceIntent.whereAmI);
  });

  group('Ethan activa la ubicación', () {
    late _Output output;
    late VoiceAssistant voice;
    late _Activator activator;
    late _Settings settings;
    var enabled = false;

    AppVoiceCommands commands() => AppVoiceCommands(
      voice: voice,
      navigator: () => null,
      currentLocation: () async =>
          LocationObservation.unavailable(timestamp: DateTime(2026)),
      locationActivator: activator,
      locationServiceEnabled: () async => enabled,
      locationSettings: settings,
    );

    Future<void> say(String heard) =>
        commands().handleVoiceCommand(parseVoiceCommand(heard));

    setUp(() {
      output = _Output();
      voice = VoiceAssistant(
        cloud: output,
        system: output,
        screenReader: output,
        listener: _Listener(),
        cue: _Cue(),
        beepGuard: _Beep(),
        screenReaderActive: () => false,
        handsFree: false,
      );
      activator = _Activator();
      settings = _Settings();
      enabled = false;
    });

    tearDown(() => voice.dispose());

    test('apagada: avisa, abre el aviso y confirma', () async {
      activator.outcome = LocationServiceActivation.enabled;
      await say('activa la ubicación');
      expect(activator.requests, 1);
      expect(output.said, [
        'La ubicación está apagada. Te abro el aviso para activarla: toca '
            'Aceptar.',
        'Ubicación activada.',
      ]);
    });

    test('ya encendida: no abre nada', () async {
      enabled = true;
      await say('enciende el gps');
      expect(activator.requests, 0);
      expect(output.said, ['La ubicación ya está activada.']);
    });

    test('si no la acepta, explica cómo volver a pedirlo', () async {
      activator.outcome = LocationServiceActivation.notEnabled;
      await say('activa la ubicación');
      expect(output.said.last, contains('dime: activa la ubicación'));
    });

    test('permiso bloqueado: abre los ajustes de la app', () async {
      activator.outcome = LocationServiceActivation.permissionDeniedForever;
      await say('activa la ubicación');
      expect(settings.appSettingsOpened, 1);
      expect(output.said.last, contains('está bloqueado'));
    });

    test('pedir una ruta con la ubicación apagada primero la activa', () async {
      activator.outcome = LocationServiceActivation.notEnabled;
      await say('llévame a la biblioteca');
      expect(activator.requests, 1);
      expect(output.said.first, startsWith('La ubicación está apagada.'));
    });
  });
}

class _Activator implements LocationServiceActivator {
  LocationServiceActivation outcome = LocationServiceActivation.enabled;
  int requests = 0;

  @override
  Future<LocationServiceActivation> requestActivation() async {
    requests++;
    return outcome;
  }
}

class _Settings implements LocationSettingsService {
  int appSettingsOpened = 0;

  @override
  Future<bool> openAppSettings() async {
    appSettingsOpened++;
    return true;
  }

  @override
  Future<bool> openLocationSettings() async => true;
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
