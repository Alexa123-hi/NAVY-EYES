import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/app/app_voice_commands.dart';
import 'package:navi_eyes/models/location_observation.dart';
import 'package:navi_eyes/services/navigation/routing_service.dart';
import 'package:navi_eyes/services/ocr/ocr_frame.dart';
import 'package:navi_eyes/services/ocr/text_reader.dart';
import 'package:navi_eyes/services/ocr/text_recognition_engine.dart';
import 'package:navi_eyes/services/voice/listening_cue.dart';
import 'package:navi_eyes/services/voice/recognizer_beep.dart';
import 'package:navi_eyes/services/voice/speech_listener.dart';
import 'package:navi_eyes/services/voice/voice_assistant.dart';
import 'package:navi_eyes/services/voice/voice_brain.dart';
import 'package:navi_eyes/services/voice/voice_commands.dart';
import 'package:navi_eyes/services/voice/voice_output.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('contexto de la conversación (Gemini)', () {
    late _Transport transport;
    late DateTime clock;
    late GeminiBrain brain;
    late _Output output;
    late VoiceAssistant voice;

    setUp(() {
      transport = _Transport();
      clock = DateTime(2026, 10, 26, 10);
      brain = GeminiBrain(
        apiKey: 'prueba',
        model: 'modelo-prueba',
        transport: transport,
        now: () => clock,
      );
      output = _Output();
      voice = _assistant(output: output, brain: brain);
    });

    tearDown(() => voice.dispose());

    test('una pregunta relacionada lleva la respuesta anterior', () async {
      transport.replies.add(
        'La inteligencia artificial hace que las máquinas aprendan.',
      );
      await voice.handleHeard('¿Qué es la inteligencia artificial?');
      expect(output.said.last, startsWith('La inteligencia artificial'));

      transport.replies.add('Es enseñarle a un computador con ejemplos.');
      await voice.handleHeard('Explícamelo más fácil');
      final prompt = transport.lastPrompt;
      expect(prompt, contains('Conversación reciente:'));
      expect(prompt, contains('Persona: ¿Qué es la inteligencia artificial?'));
      expect(
        prompt,
        contains(
          'Ethan: La inteligencia artificial hace que las máquinas aprendan.',
        ),
      );
      expect(prompt, contains('La persona dijo: «Explícamelo más fácil»'));
      expect(output.said.last, 'Es enseñarle a un computador con ejemplos.');
    });

    test('la narración, los avisos y el OCR no entran al contexto', () async {
      await voice.say('Hay una persona delante, a dos metros.');
      await voice.say('Entrada principal');
      transport.replies.add('Con gusto.');
      await voice.handleHeard('cuéntame algo bonito');
      expect(transport.lastPrompt, isNot(contains('persona delante')));
      expect(transport.lastPrompt, isNot(contains('Entrada principal')));
    });

    test('el contexto se olvida tras 10 minutos sin hablar', () async {
      transport.replies.add('Gabriel García Márquez.');
      await voice.handleHeard('¿Quién escribió Cien años de soledad?');
      expect(brain.recentHistory, hasLength(2));
      clock = clock.add(GeminiBrain.historyMaxAge + const Duration(seconds: 1));
      expect(brain.recentHistory, isEmpty);
      transport.replies.add('Hola.');
      await voice.handleHeard('hola de nuevo, ¿cómo vas?');
      expect(transport.lastPrompt, isNot(contains('Cien años')));
    });

    test('el contexto tiene un número de turnos y un largo acotados', () {
      for (var i = 0; i < 20; i++) {
        brain.rememberSpoken('respuesta $i ${'x' * 1000}');
      }
      final history = brain.recentHistory;
      expect(history, hasLength(GeminiBrain.historyTurns * 2));
      expect(history.first.text, startsWith('respuesta 8 '));
      expect(
        history.every(
          (turn) => turn.text.length <= GeminiBrain.historyEntryMaxChars,
        ),
        isTrue,
      );
    });
  });

  group('órdenes locales antes que Gemini', () {
    late _Output output;
    late _Brain brain;
    late VoiceAssistant voice;
    late _Screen screen;

    setUp(() {
      output = _Output();
      brain = _Brain();
      voice = _assistant(output: output, brain: brain);
      screen = _Screen(
        'Explorar entorno',
        handles: {VoiceIntent.describe, VoiceIntent.repeat},
      );
      voice.register(screen);
    });

    tearDown(() => voice.dispose());

    test('una pregunta general va a Gemini', () async {
      brain.next = const VoiceCommand(
        VoiceIntent.chat,
        '',
        reply: 'Gabriel García Márquez.',
      );
      await voice.handleHeard('¿Quién escribió Cien años de soledad?');
      expect(brain.contexts, hasLength(1));
      expect(output.said.last, 'Gabriel García Márquez.');
    });

    test(
      '«Lee el texto», «para», repetir y percepción no van a Gemini',
      () async {
        final reader = TextReader(engine: _Engine(['Salida']))
          ..attachCamera(() async => _frame());
        voice.root = AppVoiceCommands(
          voice: voice,
          navigator: () => null,
          currentLocation: () async =>
              LocationObservation.unavailable(timestamp: DateTime(2026)),
          textReader: reader,
        );
        await voice.handleHeard('Lee el texto');
        expect(output.said.last, 'Salida');
        await voice.handleHeard('para');
        await voice.handleHeard('Repite la indicación');
        await voice.handleHeard('¿Qué hay frente a mí?');
        await voice.handleHeard('Ethan, ¿qué hay frente a mí ahora?');
        expect(brain.contexts, isEmpty);
        expect(screen.received.map((c) => c.intent), [
          VoiceIntent.repeat,
          VoiceIntent.describe,
          VoiceIntent.describe,
        ]);
      },
    );

    test('se entienden aunque Ethan esté conversando', () async {
      brain.next = const VoiceCommand(
        VoiceIntent.chat,
        '',
        reply: '¿Quieres que te cuente otro dato?',
      );
      await voice.handleHeard('cuéntame un dato curioso');
      expect(brain.contexts, hasLength(1));
      // Ethan preguntó: normalmente la respuesta iría a Gemini, pero una orden
      // local clara no espera a la red.
      await voice.handleHeard('mejor qué hay frente a mí');
      expect(brain.contexts, hasLength(1));
      expect(screen.received.single.intent, VoiceIntent.describe);
    });
  });

  group('respuestas tardías', () {
    late _Output output;
    late _Brain brain;
    late VoiceAssistant voice;

    setUp(() {
      output = _Output();
      brain = _Brain();
      voice = _assistant(output: output, brain: brain);
    });

    tearDown(() => voice.dispose());

    test('la respuesta de Gemini a A no suena después de B', () async {
      final slowA = brain.hold();
      unawaited(voice.handleHeard('cuéntame la historia de Colombia'));
      await _settle();
      brain.next = const VoiceCommand(
        VoiceIntent.chat,
        '',
        reply: 'Son las diez.',
      );
      await voice.handleHeard('mejor dime una cosa, ¿qué hora es?');
      expect(output.said, ['Son las diez.']);
      slowA.complete(
        const VoiceCommand(VoiceIntent.chat, '', reply: 'Hace muchos años…'),
      );
      await _settle();
      await _settle();
      expect(output.said, ['Son las diez.']);
      expect(voice.activity, VoiceActivity.idle);
    });

    test('«para» deja sin efecto la respuesta pendiente', () async {
      final slow = brain.hold();
      unawaited(voice.handleHeard('explícame la teoría de la relatividad'));
      await _settle();
      await voice.handleHeard('para');
      slow.complete(
        const VoiceCommand(VoiceIntent.chat, '', reply: 'Einstein dijo…'),
      );
      await _settle();
      await _settle();
      expect(output.said, isEmpty);
    });

    test('el clima que llega tarde no se dice tras «para»', () async {
      final location = Completer<LocationObservation>();
      voice.root = AppVoiceCommands(
        voice: voice,
        navigator: () => null,
        currentLocation: () => location.future,
      );
      unawaited(voice.handleHeard('¿está lloviendo?'));
      await _settle();
      expect(output.said, ['Déjame revisar el clima.']);
      await voice.handleHeard('para');
      location.complete(
        LocationObservation.unavailable(timestamp: DateTime(2026)),
      );
      await _settle();
      await _settle();
      expect(output.said, ['Déjame revisar el clima.']);
    });

    test('el OCR que termina tarde no se lee tras otra orden', () async {
      final engine = _Engine(['Entrada principal'])..gate = Completer<void>();
      final reader = TextReader(engine: engine)
        ..attachCamera(() async => _frame());
      voice.root = AppVoiceCommands(
        voice: voice,
        navigator: () => null,
        currentLocation: () async =>
            LocationObservation.unavailable(timestamp: DateTime(2026)),
        textReader: reader,
      );
      unawaited(voice.handleHeard('Lee el texto'));
      await _settle();
      await voice.handleHeard('para');
      engine.gate!.complete();
      await _settle();
      await _settle();
      expect(output.said, isEmpty);
      expect(reader.busy, isFalse);
    });

    test(
      'si se vuelve a pedir el OCR, se lee una vez para la última',
      () async {
        final engine = _Engine(['Entrada principal'])..gate = Completer<void>();
        final reader = TextReader(engine: engine)
          ..attachCamera(() async => _frame());
        voice.root = AppVoiceCommands(
          voice: voice,
          navigator: () => null,
          currentLocation: () async =>
              LocationObservation.unavailable(timestamp: DateTime(2026)),
          textReader: reader,
        );
        unawaited(voice.handleHeard('Lee el texto'));
        await _settle();
        final second = voice.handleHeard('¿Qué dice ahí?');
        await _settle();
        engine.gate!.complete();
        await second;
        await _settle();
        expect(engine.calls, 1);
        expect(output.said, ['Entrada principal']);
      },
    );

    test('una frase sin turno (aviso, narración) siempre se dice', () async {
      final turn = voice.turn;
      await voice.handleHeard('para');
      await voice.say('Cuidado, poste adelante.');
      await voice.say('Respuesta vieja', turn: turn);
      expect(output.said, ['Cuidado, poste adelante.']);
    });
  });

  group('interrumpir a Ethan', () {
    test('«Ethan, ¿qué hay frente a mí?» corta y atiende sin Gemini', () async {
      final output = _SlowOutput();
      final listener = _Listener();
      final brain = _Brain();
      final voice = VoiceAssistant(
        cloud: output,
        system: output,
        screenReader: _Output(),
        listener: listener,
        brain: brain,
        cue: _Cue(),
        beepGuard: _Beep(),
        screenReaderActive: () => false,
      );
      addTearDown(voice.dispose);
      final screen = _Screen(
        'Explorar entorno',
        handles: {VoiceIntent.describe},
      );
      voice.register(screen);
      await _settle();

      unawaited(voice.say('La inteligencia artificial es una rama de…'));
      await _settle();
      expect(voice.activity, VoiceActivity.speaking);
      listener.partial('la inteligencia artificial itan que hay');
      expect(output.stops, greaterThan(0));
      listener.hear('la inteligencia artificial itan qué hay frente a mí');
      await _settle();
      await _settle();
      expect(screen.received.single.intent, VoiceIntent.describe);
      expect(brain.contexts, isEmpty);
    });
  });
}

VoiceAssistant _assistant({
  required VoiceOutput output,
  VoiceBrain? brain,
  bool handsFree = false,
}) => VoiceAssistant(
  cloud: output,
  system: _Output(),
  screenReader: _Output(),
  listener: _Listener(),
  brain: brain,
  cue: _Cue(),
  beepGuard: _Beep(),
  screenReaderActive: () => false,
  handsFree: handsFree,
);

Future<void> _settle() => Future<void>.delayed(Duration.zero);

OcrFrame _frame() => ocrFrameFromLuminance(
  luminance: Uint8List(16),
  bytesPerRow: 4,
  width: 4,
  height: 4,
  rotationDegrees: 0,
)!;

/// Gemini de mentira: contesta con [replies] en orden y guarda lo enviado.
class _Transport implements RoutingTransport {
  final replies = <String>[];
  final prompts = <String>[];

  String get lastPrompt => prompts.last;

  @override
  Future<RoutingTransportResponse> postJson(
    Uri uri, {
    required Map<String, String> headers,
    required Map<String, Object?> body,
  }) async {
    final contents = body['contents']! as List<Object?>;
    final parts = (contents.single! as Map)['parts'] as List<Object?>;
    prompts.add((parts.single! as Map)['text'] as String);
    final reply = replies.isEmpty ? 'Listo.' : replies.removeAt(0);
    return RoutingTransportResponse(
      200,
      jsonEncode({
        'candidates': [
          {
            'content': {
              'parts': [
                {
                  'text': jsonEncode({'intent': 'chat', 'reply': reply}),
                },
              ],
            },
          },
        ],
      }),
    );
  }
}

class _Brain implements VoiceBrain {
  VoiceCommand? next;
  final contexts = <VoiceContext>[];
  Completer<VoiceCommand?>? _held;

  /// La próxima consulta queda esperando hasta completar el Completer.
  Completer<VoiceCommand?> hold() => _held = Completer<VoiceCommand?>();

  @override
  Future<VoiceCommand?> understand(String heard, VoiceContext context) {
    contexts.add(context);
    final held = _held;
    _held = null;
    return held?.future ?? Future.value(next);
  }

  @override
  void rememberSpoken(String text) {}

  @override
  String get status => 'prueba';
}

class _Engine implements TextRecognitionEngine {
  _Engine(this.lines);
  final List<String> lines;
  Completer<void>? gate;
  int calls = 0;

  @override
  Future<List<List<String>>> recognize(OcrFrame frame) async {
    calls++;
    await gate?.future;
    return [lines];
  }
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

/// Habla hasta que la detienen (para probar interrupciones).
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
