import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/app/app.dart';
import 'package:navi_eyes/app/app_voice_commands.dart';
import 'package:navi_eyes/app/theme_controller.dart';
import 'package:navi_eyes/models/location_observation.dart';
import 'package:navi_eyes/services/voice/listening_cue.dart';
import 'package:navi_eyes/services/voice/recognizer_beep.dart';
import 'package:navi_eyes/services/voice/speech_listener.dart';
import 'package:navi_eyes/services/voice/voice_assistant.dart';
import 'package:navi_eyes/services/voice/voice_commands.dart';
import 'package:navi_eyes/services/voice/voice_output.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// «Ethan, modo oscuro» / «modo claro» / «cambia el tema».
void main() {
  group('frases', () {
    VoiceIntent intent(String heard) => parseVoiceCommand(heard).intent;

    test('modo oscuro', () {
      for (final heard in [
        'modo oscuro',
        'pon el modo oscuro',
        'activa el tema oscuro',
        'ponme la pantalla oscura',
        'fondo negro',
        'tema de noche',
      ]) {
        expect(intent(heard), VoiceIntent.darkTheme, reason: heard);
      }
    });

    test('modo claro', () {
      for (final heard in [
        'modo claro',
        'pon el modo claro',
        'quiero la pantalla clara',
        'tema claro por favor',
        'colores claros',
      ]) {
        expect(intent(heard), VoiceIntent.lightTheme, reason: heard);
      }
    });

    test('cambiar el tema', () {
      for (final heard in ['cambia el tema', 'cambia los colores']) {
        expect(intent(heard), VoiceIntent.toggleTheme, reason: heard);
      }
    });

    test('«claro» suelto sigue siendo «sí»; lo demás no cambia', () {
      expect(intent('claro'), VoiceIntent.yes);
      expect(intent('sí, claro'), VoiceIntent.yes);
      expect(intent('claro que sí'), VoiceIntent.yes);
      expect(intent('qué hay frente a mí'), VoiceIntent.describe);
      expect(intent('abrir cámara'), VoiceIntent.openCamera);
    });
  });

  group('Ethan cambia el tema', () {
    late _Output output;
    late VoiceAssistant voice;
    late ThemeController theme;
    var platform = Brightness.light;
    late AppVoiceCommands commands;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      output = _Output();
      voice = _voice(output);
      theme = ThemeController();
      platform = Brightness.light;
      commands = AppVoiceCommands(
        voice: voice,
        navigator: () => null,
        currentLocation: () async =>
            LocationObservation.unavailable(timestamp: DateTime(2026)),
        theme: theme,
        platformBrightness: () => platform,
      );
    });

    tearDown(() {
      voice.dispose();
      theme.dispose();
    });

    Future<void> say(String heard) async {
      expect(
        await commands.handleVoiceCommand(parseVoiceCommand(heard)),
        isTrue,
      );
    }

    test('activa, confirma y no repite el cambio', () async {
      await say('modo oscuro');
      expect(theme.mode, ThemeMode.dark);
      expect(output.said.last, 'Modo oscuro activado.');

      await say('modo oscuro');
      expect(theme.mode, ThemeMode.dark);
      expect(output.said.last, 'Ya está en modo oscuro.');

      await say('cambia el tema');
      expect(theme.mode, ThemeMode.light);
      expect(output.said.last, 'Modo claro activado.');
    });

    test('siguiendo al sistema: dice lo que ya se ve y lo fija', () async {
      platform = Brightness.dark;
      await say('modo oscuro');
      expect(output.said.last, 'Ya está en modo oscuro.');
      expect(theme.mode, ThemeMode.dark);

      theme = ThemeController();
      commands = AppVoiceCommands(
        voice: voice,
        navigator: () => null,
        theme: theme,
        platformBrightness: () => platform,
      );
      await say('cambia el tema');
      expect(theme.mode, ThemeMode.light, reason: 'el sistema está oscuro');
      expect(output.said.last, 'Modo claro activado.');
    });

    test('se guarda y se recupera al abrir la app', () async {
      await say('modo oscuro');
      await Future<void>.delayed(Duration.zero);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(ThemeController.prefsKey), 'dark');

      final reopened = ThemeController();
      addTearDown(reopened.dispose);
      await reopened.load();
      expect(reopened.mode, ThemeMode.dark);
    });

    test('lo que se elige mientras carga no se pisa', () async {
      SharedPreferences.setMockInitialValues({
        ThemeController.prefsKey: 'dark',
      });
      final controller = ThemeController();
      addTearDown(controller.dispose);
      final loading = controller.load();
      controller.setBrightness(Brightness.light);
      await loading;
      expect(controller.mode, ThemeMode.light);
    });
  });

  testWidgets('en la app: «Ethan, modo oscuro» cambia los colores', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final output = _Output();
    final voice = _voice(output);
    addTearDown(voice.dispose);
    await tester.pumpWidget(NaviEyesApp(showSplash: false, voice: voice));
    await tester.pump();
    final home = find.text('NAVI-EYES');
    expect(
      Theme.of(tester.element(home)).brightness,
      Brightness.light,
      reason: 'el sistema del test es claro',
    );

    await voice.handleHeard('modo oscuro');
    await tester.pumpAndSettle();
    expect(Theme.of(tester.element(home)).brightness, Brightness.dark);
    expect(output.said, contains('Modo oscuro activado.'));

    await voice.handleHeard('modo claro');
    await tester.pumpAndSettle();
    expect(Theme.of(tester.element(home)).brightness, Brightness.light);

    // Drena el sondeo de estado de Inicio (sin plugins en test).
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
  });
}

VoiceAssistant _voice(_Output output) => VoiceAssistant(
  cloud: output,
  system: output,
  screenReader: output,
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
