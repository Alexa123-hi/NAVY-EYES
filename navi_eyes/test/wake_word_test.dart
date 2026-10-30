import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/services/voice/clock_answers.dart';
import 'package:navi_eyes/services/voice/listening_cue.dart';
import 'package:navi_eyes/services/voice/recognizer_beep.dart';
import 'package:navi_eyes/services/voice/speech_listener.dart';
import 'package:navi_eyes/services/voice/voice_assistant.dart';
import 'package:navi_eyes/services/voice/voice_brain.dart';
import 'package:navi_eyes/services/voice/voice_commands.dart';
import 'package:navi_eyes/services/voice/voice_output.dart';
import 'package:navi_eyes/services/voice/wake_word.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('detectar «Ethan»', () {
    test('al empezar, con signos o tras una muletilla corta', () {
      for (final (heard, order) in [
        (
          'Ethan, ¿qué es la inteligencia artificial?',
          'qué es la inteligencia artificial?',
        ),
        ('ethan que hora es', 'que hora es'),
        ('Itan, lee el texto', 'lee el texto'),
        ('Itán, ¿dónde estoy?', 'dónde estoy?'),
        ('Eitan abre la cámara', 'abre la cámara'),
        ('oye Ethan para', 'para'),
        ('a Ethan qué hora es', 'qué hora es'),
        ('eh, Ethan, ¿dónde estoy?', 'dónde estoy?'),
        ('bueno Ethan cuéntame un chiste', 'cuéntame un chiste'),
        ('y a Ethan lee esto', 'lee esto'),
        ('Etan qué hora es', 'qué hora es'),
        ('Ithan, para', 'para'),
        ('itan', ''),
        ('¿Qué hora es, Ethan?', '¿Qué hora es'),
      ]) {
        expect(stripWakeWord(heard), order, reason: heard);
        expect(VoiceAssistant.withoutWakeWord(heard), order, reason: heard);
      }
    });

    test('como suele escribir «Itan» el reconocedor', () {
      for (final (heard, order) in [
        ('y tan qué hora es', 'qué hora es'),
        ('Y tan, lee el texto', 'lee el texto'),
        ('y tan', ''),
        ('Iván abre la cámara', 'abre la cámara'),
        ('Idán dónde estoy', 'dónde estoy'),
        ('Ítem, ¿qué hay frente a mí?', 'qué hay frente a mí?'),
        ('Hitan llévame a la biblioteca', 'llévame a la biblioteca'),
        ('Eithan modo oscuro', 'modo oscuro'),
      ]) {
        expect(stripWakeWord(heard), order, reason: heard);
      }
    });

    test('sin falsos positivos en frases comunes', () {
      for (final heard in [
        'le dije a Ethan que viniera',
        'dile a Ethan que llegué',
        'y tanto que me gusta',
        'y tan bonito que estaba',
        'y tan rápido que corría',
        'Iván ya llegó',
        'Iván está en la casa',
        'el ítem tres del examen',
        'el etanol es un combustible',
        'vamos a Itagüí mañana',
        'el titán de la mitología',
        'Tatiana ya llegó',
        'qué hora es',
        '',
      ]) {
        expect(stripWakeWord(heard), isNull, reason: heard);
      }
    });

    test('prefiere la transcripción alternativa que llama a Ethan', () {
      expect(
        pickWakeTranscript(['y tal qué hora es', 'itan qué hora es']),
        'itan qué hora es',
      );
      expect(
        pickWakeTranscript(['y tan bonito', 'ethan lee el texto']),
        'ethan lee el texto',
      );
      expect(pickWakeTranscript(['y tal', 'el tal']), isNull);
      expect(pickWakeTranscript([]), isNull);
    });
  });

  group('escucha de fondo', () {
    late _Output output;
    late _Listener listener;
    late _Brain brain;
    late VoiceAssistant voice;
    late _Screen screen;

    setUp(() async {
      output = _Output();
      listener = _Listener();
      brain = _Brain();
      voice = VoiceAssistant(
        cloud: output,
        system: _Output(),
        screenReader: _Output(),
        listener: listener,
        brain: brain,
        cue: _Cue(),
        beepGuard: _Beep(),
        screenReaderActive: () => false,
      );
      screen = _Screen('Inicio', handles: {VoiceIntent.describe});
      voice.register(screen);
      await _until(() => listener.listening);
    });

    tearDown(() => voice.dispose());

    test('la escucha de fondo no se corta a los 3 s de silencio', () {
      expect(voice.listeningInBackground, isTrue);
      expect(listener.continuous.last, isTrue);
    });

    test('al tocar la barra escucha una orden normal', () async {
      listener.hear('');
      await _until(() => voice.activity != VoiceActivity.listening);
      await voice.startListening();
      expect(listener.continuous.last, isFalse);
    });

    test('mientras Ethan habla escucha de fondo por si lo llaman', () async {
      final slow = _SlowOutput();
      final own = _Listener();
      final speaking = VoiceAssistant(
        cloud: slow,
        system: _Output(),
        screenReader: _Output(),
        listener: own,
        cue: _Cue(),
        beepGuard: _Beep(),
        screenReaderActive: () => false,
      );
      addTearDown(speaking.dispose);
      unawaited(speaking.say('La inteligencia artificial es una rama de…'));
      await _until(() => own.listening);
      expect(own.continuous.last, isTrue);
      own.hear('la inteligencia artificial itan para');
      await _until(() => slow.stops > 0);
      expect(slow.stops, greaterThan(0));
    });

    test('«Ethan, pregunta» en una sola frase va a Gemini', () async {
      brain.next = const VoiceCommand(
        VoiceIntent.chat,
        '',
        reply: 'Es la capacidad de las máquinas de aprender.',
      );
      listener.partial('itan');
      listener.hear('Ethan, ¿qué es la inteligencia artificial?');
      await _until(() => output.said.isNotEmpty);
      expect(brain.heard, ['qué es la inteligencia artificial?']);
      expect(
        output.said.single,
        'Es la capacidad de las máquinas de aprender.',
      );
    });

    test('con muletilla antes del nombre también responde', () async {
      listener.hear('eh Ethan qué hay frente a mí');
      await _until(() => screen.received.isNotEmpty);
      expect(screen.received.single.intent, VoiceIntent.describe);
      expect(brain.heard, isEmpty);
    });

    test('una conversación cerca (sin «Ethan») se ignora', () async {
      listener.hear('le dije a Ethan que viniera mañana');
      await _settle();
      await _settle();
      expect(brain.heard, isEmpty);
      expect(output.said, isEmpty);
    });

    test('el ruido de fondo no retrasa lo que Ethan tiene que decir', () async {
      listener.partial('gente hablando al lado');
      await voice.say('Cuidado, poste a un metro.');
      expect(output.said, ['Cuidado, poste a un metro.']);
    });

    test('si lo están llamando, espera a que terminen de hablar', () async {
      listener.partial('itan cuéntame');
      unawaited(voice.say('Aviso de prueba.'));
      await _settle();
      expect(output.said, isEmpty);
      brain.next = const VoiceCommand(
        VoiceIntent.chat,
        '',
        reply: 'Un chiste.',
      );
      listener.hear('itan cuéntame un chiste');
      await _until(() => output.said.length == 2);
      expect(output.said, ['Un chiste.', 'Aviso de prueba.']);
    });

    test('sesiones cortas con ruido se reabren sin esperar más', () async {
      for (var i = 0; i < 4; i++) {
        final starts = listener.starts;
        listener.level(0.5);
        listener.hear('');
        await _until(
          () => listener.starts > starts,
          timeout: const Duration(milliseconds: 700),
        );
        expect(listener.starts, starts + 1, reason: 'reapertura $i');
      }
    });

    test('sin audio (reconocedor caído) espera cada vez más', () async {
      for (var i = 0; i < 3; i++) {
        final starts = listener.starts;
        listener.hear('');
        await _until(() => listener.starts > starts);
      }
      // Tras tres cierres rápidos sin audio la espera ya es de varios
      // segundos: no se reabre enseguida.
      final starts = listener.starts;
      listener.hear('');
      await Future<void>.delayed(const Duration(milliseconds: 700));
      expect(listener.starts, starts);
    });
  });

  group('la hora y la fecha, en el teléfono', () {
    test('se entienden sin Gemini, también tras «Itan»', () {
      for (final heard in [
        '¿Qué hora es?',
        'itan qué hora es',
        'mejor dime una cosa, ¿qué hora es?',
        'dime la hora',
        '¿qué horas son?',
      ]) {
        expect(
          parseVoiceCommand(heard).intent,
          VoiceIntent.time,
          reason: heard,
        );
      }
      for (final heard in [
        '¿Qué día es hoy?',
        'qué fecha es',
        'dime la fecha',
      ]) {
        expect(
          parseVoiceCommand(heard).intent,
          VoiceIntent.date,
          reason: heard,
        );
      }
      // Preguntar a qué hora abre algo no es pedir la hora.
      expect(
        parseVoiceCommand('¿a qué hora abre la biblioteca?').intent,
        isNot(VoiceIntent.time),
      );
    });

    test(
      'responde al instante con el reloj, sin preguntarle a Gemini',
      () async {
        final brain = _Brain();
        final output = _Output();
        final voice = VoiceAssistant(
          cloud: output,
          system: output,
          screenReader: _Output(),
          listener: _Listener(),
          brain: brain,
          cue: _Cue(),
          beepGuard: _Beep(),
          screenReaderActive: () => false,
          handsFree: false,
          now: () => DateTime(2026, 10, 26, 15, 15),
        );
        addTearDown(voice.dispose);
        await voice.handleHeard('¿Qué hora es?');
        await voice.handleHeard('¿Qué día es hoy?');
        expect(brain.heard, isEmpty, reason: 'no espera a Gemini');
        expect(output.said, [
          'Son las 3 y cuarto de la tarde.',
          'Hoy es lunes 26 de octubre de 2026.',
        ]);
      },
    );

    test('cómo se dice la hora', () {
      expect(
        spokenTime(DateTime(2026, 1, 1, 1, 0)),
        'Es la una en punto de la madrugada.',
      );
      expect(
        spokenTime(DateTime(2026, 1, 1, 9, 30)),
        'Son las 9 y media de la mañana.',
      );
      expect(
        spokenTime(DateTime(2026, 1, 1, 12, 5)),
        'Son las 12 y 5 del mediodía.',
      );
      expect(
        spokenTime(DateTime(2026, 1, 1, 21, 42)),
        'Son las 9 y 42 de la noche.',
      );
      expect(
        spokenTime(DateTime(2026, 1, 1, 0, 10)),
        'Son las 12 y 10 de la madrugada.',
      );
    });
  });

  group('preguntas generales y órdenes locales', () {
    test('las preguntas generales no las atrapan las reglas', () async {
      final brain = _Brain();
      final voice = VoiceAssistant(
        cloud: _Output(),
        system: _Output(),
        screenReader: _Output(),
        listener: _Listener(),
        brain: brain,
        cue: _Cue(),
        beepGuard: _Beep(),
        screenReaderActive: () => false,
        handsFree: false,
      );
      addTearDown(voice.dispose);
      const questions = [
        '¿Qué es la inteligencia artificial?',
        '¿Quién escribió Cien años de soledad?',
        'Explícamelo más fácil',
        'Cuéntame un chiste',
        '¿Cuánto es dos más dos?',
        'Hola, ¿cómo estás?',
        '¿Quién inventó el semáforo?',
        '¿Qué tan lejos está la luna?',
      ];
      for (final question in questions) {
        await voice.handleHeard(question);
      }
      expect(brain.heard, questions);
    });
  });
}

Future<void> _settle() => Future<void>.delayed(Duration.zero);

/// Espera (en tiempo real, con timers de verdad) hasta que se cumpla.
Future<void> _until(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 6),
}) async {
  final watch = Stopwatch()..start();
  while (!condition() && watch.elapsed < timeout) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

class _Listener implements SpeechListener {
  int starts = 0;
  final continuous = <bool>[];
  void Function(String)? _onWords;
  VoiceLevelListener? _onLevel;
  void Function()? _onEnd;

  bool get listening => _onEnd != null;

  void partial(String words) => _onWords?.call(words);

  void level(double value) => _onLevel?.call(value);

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
    starts++;
    this.continuous.add(continuous);
    _onWords = onWords;
    _onLevel = onLevel;
    _onEnd = onEnd;
    return true;
  }

  @override
  Future<void> stop() async => hear('');

  @override
  Future<void> cancel() async => _onEnd = null;
}

class _Brain implements VoiceBrain {
  VoiceCommand? next;
  final heard = <String>[];

  @override
  Future<VoiceCommand?> understand(String heard, VoiceContext context) async {
    this.heard.add(heard);
    return next ??
        const VoiceCommand(VoiceIntent.chat, '', reply: 'Respuesta.');
  }

  @override
  void rememberSpoken(String text) {}

  @override
  String get status => 'prueba';
}

class _Screen implements VoiceCommandHandler {
  _Screen(this.voiceScreenName, {this.handles = const {}});

  @override
  final String voiceScreenName;
  final Set<VoiceIntent> handles;
  final received = <VoiceCommand>[];

  @override
  String get voiceScreenHelp => '';

  @override
  Future<bool> handleVoiceCommand(VoiceCommand command) async {
    if (!handles.contains(command.intent)) return false;
    received.add(command);
    return true;
  }
}

class _Output implements VoiceOutput {
  final said = <String>[];

  @override
  Future<void> say(String text, {required VoiceLevelListener onLevel}) async {
    said.add(text);
  }

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}
}

class _SlowOutput implements VoiceOutput {
  int stops = 0;
  Completer<void>? _current;

  @override
  Future<void> say(String text, {required VoiceLevelListener onLevel}) =>
      (_current = Completer<void>()).future;

  @override
  Future<void> stop() async {
    stops++;
    final current = _current;
    if (current != null && !current.isCompleted) current.complete();
  }

  @override
  Future<void> dispose() => stop();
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
