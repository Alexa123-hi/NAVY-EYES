import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/app/app_voice_commands.dart';
import 'package:navi_eyes/models/location_observation.dart';
import 'package:navi_eyes/services/ocr/ocr_frame.dart';
import 'package:navi_eyes/services/ocr/recognized_text_cleanup.dart';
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

  group('intención «lee el texto»', () {
    VoiceIntent intent(String text) => parseVoiceCommand(text).intent;

    test('la frase oficial y las variantes pedidas activan el OCR', () {
      for (final heard in [
        'Lee el texto',
        'Léeme el texto',
        'Lee esto',
        '¿Qué dice ahí?',
      ]) {
        expect(intent(heard), VoiceIntent.readText, reason: heard);
      }
    });

    test('variantes obvias de la misma orden', () {
      for (final heard in [
        '¿Me puedes leer el letrero?',
        '¿Qué dice ese cartel?',
        'por favor lee el texto',
        'lee el texto otra vez',
        'Ethan lee el texto',
        '¿Me lees esto?',
      ]) {
        expect(intent(heard), VoiceIntent.readText, reason: heard);
      }
    });

    test('mayúsculas, tildes, signos y espacios no importan', () {
      for (final heard in [
        'LEE EL TEXTO',
        'lee el texto.',
        'Lee  el   texto',
        '  lee el texto  ',
        'LÉEME EL TEXTO',
        'leeme el texto',
        'que dice ahi',
        '¿QUÉ DICE AHÍ?',
        '¡Lee esto!',
      ]) {
        expect(intent(heard), VoiceIntent.readText, reason: heard);
      }
    });

    test('frases no relacionadas no activan el OCR', () {
      for (final heard in [
        'Llévame a la biblioteca',
        '¿Qué hay frente a mí?',
        '¿Qué dices?',
        '¿Qué dice el clima?',
        'Quiero leer un libro',
        'Ayer leí el texto completo',
        'Lee el libro de cuentos',
        'el texto está bien',
        'repite',
        'blablá',
      ]) {
        expect(intent(heard), isNot(VoiceIntent.readText), reason: heard);
      }
    });

    test('las órdenes existentes siguen igual', () {
      expect(intent('¿qué hay frente a mí?'), VoiceIntent.describe);
      expect(intent('repite'), VoiceIntent.repeat);
      expect(intent('¿cómo está el semáforo?'), VoiceIntent.trafficLight);
      expect(intent('Llévame a la biblioteca'), VoiceIntent.navigateTo);
      expect(intent('abrir la cámara'), VoiceIntent.openCamera);
    });
  });

  group('limpieza del texto', () {
    test('lee lo reconocido sin cambiarlo', () {
      expect(
        cleanRecognizedText([
          ['Universidad Cooperativa de Colombia'],
        ]),
        'Universidad Cooperativa de Colombia',
      );
      // Ni tildes, ni mayúsculas, ni números, ni nombres se corrigen.
      expect(
        cleanRecognizedText([
          ['Oficina 3-12 · Dirección ÑANDÚ'],
        ]),
        'Oficina 3-12 · Dirección ÑANDÚ',
      );
    });

    test('vacío o sin letras ni números → nada que leer', () {
      expect(cleanRecognizedText([]), '');
      expect(
        cleanRecognizedText([
          [''],
          ['   ', '\t'],
          [],
        ]),
        '',
      );
      expect(
        cleanRecognizedText([
          ['—', '|', '...'],
        ]),
        '',
      );
    });

    test('junta espacios repetidos y quita los de los bordes', () {
      expect(
        cleanRecognizedText([
          ['  Entrada    principal  '],
        ]),
        'Entrada principal',
      );
    });

    test('líneas de un bloque seguidas; bloques separados por pausa', () {
      expect(
        cleanRecognizedText([
          ['Entrada', 'principal'],
          ['Horario: 7 a 18'],
        ]),
        'Entrada principal\nHorario: 7 a 18',
      );
    });

    test('quita duplicados seguidos y conserva los no seguidos', () {
      expect(
        cleanRecognizedText([
          ['Salida', 'SALIDA'],
          ['Salida'],
          ['Piso 2'],
          ['Salida'],
        ]),
        'Salida\nPiso 2\nSalida',
      );
    });

    test('quita líneas sueltas sin letras dentro de un bloque', () {
      expect(
        cleanRecognizedText([
          ['Aula 204', '----', 'Bloque B'],
        ]),
        'Aula 204 Bloque B',
      );
    });
  });

  group('frame para el OCR', () {
    test('copia la luminancia sin el relleno y deja el color neutro', () {
      // 4×2 píxeles con 2 bytes de relleno por fila.
      final luminance = Uint8List.fromList([
        1, 2, 3, 4, 0, 0, //
        5, 6, 7, 8, 0, 0,
      ]);
      final frame = ocrFrameFromLuminance(
        luminance: luminance,
        bytesPerRow: 6,
        width: 4,
        height: 2,
        rotationDegrees: 90,
      )!;
      expect(frame.width, 4);
      expect(frame.height, 2);
      expect(frame.rotationDegrees, 90);
      expect(frame.nv21.length, 4 * 2 * 3 ~/ 2);
      expect(frame.nv21.sublist(0, 8), [1, 2, 3, 4, 5, 6, 7, 8]);
      expect(frame.nv21.sublist(8), everyElement(128));
    });

    test('la copia no depende del buffer prestado de la cámara', () {
      final luminance = Uint8List.fromList([10, 20, 30, 40]);
      final frame = ocrFrameFromLuminance(
        luminance: luminance,
        bytesPerRow: 2,
        width: 2,
        height: 2,
        rotationDegrees: 0,
      )!;
      luminance.fillRange(0, 4, 0);
      expect(frame.nv21.sublist(0, 4), [10, 20, 30, 40]);
    });

    test('datos insuficientes o tamaño inválido → sin frame', () {
      expect(
        ocrFrameFromLuminance(
          luminance: Uint8List(3),
          bytesPerRow: 2,
          width: 2,
          height: 2,
          rotationDegrees: 0,
        ),
        isNull,
      );
      expect(
        ocrFrameFromLuminance(
          luminance: Uint8List(4),
          bytesPerRow: 2,
          width: 0,
          height: 2,
          rotationDegrees: 0,
        ),
        isNull,
      );
    });
  });

  group('lector de texto', () {
    late _Engine engine;
    late DateTime clock;
    late TextReader reader;
    late List<String> spoken;
    late int frames;

    Future<void> speak(String text) async => spoken.add(text);

    setUp(() {
      engine = _Engine();
      clock = DateTime(2026, 10, 25, 12);
      reader = TextReader(engine: engine, now: () => clock);
      spoken = [];
      frames = 0;
      reader.attachCamera(() async {
        frames++;
        return _frame();
      });
    });

    test('texto válido: se dice una vez, tal cual', () async {
      engine.blocks = [
        ['Entrada principal'],
      ];
      final result = await reader.readAloud(speak);
      expect(result.status, TextReadStatus.read);
      expect(result.text, 'Entrada principal');
      expect(spoken, ['Entrada principal']);
      expect(engine.calls, 1);
      expect(reader.busy, isFalse);
    });

    test('varios bloques se leen en el orden del motor', () async {
      engine.blocks = [
        ['Universidad Cooperativa', 'de Colombia'],
        ['Sede Villavicencio'],
      ];
      await reader.readAloud(speak);
      expect(spoken, [
        'Universidad Cooperativa de Colombia\nSede Villavicencio',
      ]);
    });

    test('sin texto: «No encontré texto legible.»', () async {
      engine.blocks = [];
      final result = await reader.readAloud(speak);
      expect(result.status, TextReadStatus.noText);
      expect(spoken, ['No encontré texto legible.']);
    });

    test('solo ruido del motor cuenta como sin texto', () async {
      engine.blocks = [
        ['  ', '—'],
      ];
      final result = await reader.readAloud(speak);
      expect(result.status, TextReadStatus.noText);
      expect(spoken, [TextReader.noTextMessage]);
    });

    test('error del motor: respuesta breve, sin lanzar', () async {
      engine.error = StateError('ML Kit no disponible');
      final result = await reader.readAloud(speak);
      expect(result.status, TextReadStatus.failed);
      expect(result.error, contains('ML Kit no disponible'));
      expect(spoken, ['No pude leer el texto en este momento.']);
      expect(reader.busy, isFalse);
    });

    test('error técnico y sin texto se distinguen', () async {
      engine.blocks = [];
      final empty = await reader.recognize();
      engine.error = StateError('falla');
      final failed = await reader.recognize();
      expect(empty.status, TextReadStatus.noText);
      expect(failed.status, TextReadStatus.failed);
    });

    test('la cámara no entrega frame: error accesible', () async {
      final noFrame = TextReader(engine: engine, now: () => clock)
        ..attachCamera(() async => null);
      final result = await noFrame.readAloud(speak);
      expect(result.status, TextReadStatus.failed);
      expect(engine.calls, 0);
      expect(spoken, [TextReader.errorMessage]);
    });

    test('sin cámara enganchada: error, sin llamar al motor', () async {
      final detached = TextReader(engine: engine, now: () => clock);
      expect(detached.hasCamera, isFalse);
      final result = await detached.readAloud(speak);
      expect(result.status, TextReadStatus.failed);
      expect(engine.calls, 0);
    });

    test('soltar la cámara la quita', () {
      final other = TextReader(engine: engine);
      final detach = other.attachCamera(() async => _frame());
      expect(other.hasCamera, isTrue);
      detach();
      expect(other.hasCamera, isFalse);
    });

    test('si falla el habla, no se rompe la lectura', () async {
      engine.blocks = [
        ['Hola'],
      ];
      final result = await reader.readAloud(
        (_) async => throw StateError('sin voz'),
      );
      expect(result.status, TextReadStatus.read);
      expect(reader.busy, isFalse);
    });

    test('dos peticiones a la vez: un solo OCR y una sola lectura', () async {
      engine
        ..blocks = [
          ['Entrada principal'],
        ]
        ..gate = Completer<void>();
      final first = reader.readAloud(speak);
      final second = reader.readAloud(speak);
      expect(reader.busy, isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(engine.running, 1);
      engine.gate!.complete();
      final results = await Future.wait([first, second]);
      expect(engine.calls, 1);
      expect(engine.maxRunning, 1);
      expect(frames, 1);
      expect(spoken, ['Entrada principal']);
      expect(results.map((r) => r.status), [
        TextReadStatus.read,
        TextReadStatus.read,
      ]);
    });

    test('un eco justo después de leer se ignora', () async {
      engine.blocks = [
        ['Entrada principal'],
      ];
      await reader.readAloud(speak);
      clock = clock.add(const Duration(milliseconds: 300));
      final echo = await reader.readAloud(speak);
      expect(echo.status, TextReadStatus.repeated);
      expect(engine.calls, 1);
      expect(spoken, ['Entrada principal']);
    });

    test('una petición posterior vuelve a leer', () async {
      engine.blocks = [
        ['Entrada principal'],
      ];
      await reader.readAloud(speak);
      clock = clock.add(TextReader.repeatGuard);
      engine.blocks = [
        ['Salida'],
      ];
      final again = await reader.readAloud(speak);
      expect(again.status, TextReadStatus.read);
      expect(engine.calls, 2);
      expect(spoken, ['Entrada principal', 'Salida']);
    });

    test('el cooldown es corto', () {
      expect(TextReader.repeatGuard, lessThanOrEqualTo(Duration(seconds: 2)));
    });
  });

  group('con Ethan', () {
    late _Output cloud;
    late _Listener listener;
    late _Brain brain;
    late _Engine engine;
    late TextReader reader;
    late VoiceAssistant voice;

    VoiceAssistant assistant({bool handsFree = false}) {
      final assistant = VoiceAssistant(
        cloud: cloud,
        system: _Output(),
        screenReader: _Output(),
        listener: listener,
        brain: brain,
        cue: _Cue(),
        beepGuard: _Beep(),
        screenReaderActive: () => false,
        handsFree: handsFree,
      );
      assistant.root = AppVoiceCommands(
        voice: assistant,
        navigator: () => null,
        currentLocation: () async =>
            LocationObservation.unavailable(timestamp: DateTime(2026)),
        textReader: reader,
      );
      return assistant;
    }

    setUp(() {
      cloud = _Output();
      listener = _Listener();
      brain = _Brain();
      engine = _Engine()
        ..blocks = [
          ['Entrada principal'],
        ];
      reader = TextReader(engine: engine)..attachCamera(() async => _frame());
      voice = assistant();
    });

    tearDown(() => voice.dispose());

    test('«Lee el texto» lee lo que ve la cámara', () async {
      await voice.handleHeard('Lee el texto');
      expect(cloud.said, ['Entrada principal']);
      expect(engine.calls, 1);
      expect(voice.activity, VoiceActivity.idle);
    });

    test('se entiende en el teléfono, sin preguntarle a Gemini', () async {
      await voice.handleHeard('Ethan, por favor, ¿me puedes leer el letrero?');
      expect(brain.contexts, isEmpty);
      expect(cloud.said, ['Entrada principal']);
    });

    test('sin texto y con error responde breve y sigue atento', () async {
      engine.blocks = [];
      await voice.handleHeard('Lee esto');
      expect(cloud.said.last, 'No encontré texto legible.');
      engine.error = StateError('falla');
      // Pasado el cooldown, otra petición vuelve a intentarlo.
      await Future<void>.delayed(TextReader.repeatGuard);
      await voice.handleHeard('¿Qué dice ahí?');
      expect(cloud.said.last, 'No pude leer el texto en este momento.');
      expect(voice.activity, VoiceActivity.idle);
    });

    test('después del OCR, Ethan atiende las órdenes normales', () async {
      await voice.handleHeard('Lee el texto');
      await voice.handleHeard('¿en qué pantalla estoy?');
      // La voz pronuncia «NAVI-EYES» como «Navi».
      expect(cloud.said, ['Entrada principal', 'Estás en Navi.']);
      expect(voice.activity, VoiceActivity.idle);
    });

    test('con escucha continua vuelve a escuchar al terminar', () async {
      voice.dispose();
      voice = assistant(handsFree: true);
      voice.register(_Screen('Explorar entorno'));
      await Future<void>.delayed(Duration.zero);
      await voice.handleHeard('Ethan, lee el texto', passive: true);
      expect(cloud.said, ['Entrada principal']);
      final startsBefore = listener.starts;
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(listener.starts, greaterThan(startsBefore));
      expect(voice.activity, VoiceActivity.listening);
    });
  });
}

OcrFrame _frame() => ocrFrameFromLuminance(
  luminance: Uint8List(16),
  bytesPerRow: 4,
  width: 4,
  height: 4,
  rotationDegrees: 0,
)!;

class _Engine implements TextRecognitionEngine {
  List<List<String>> blocks = [];
  Object? error;
  Completer<void>? gate;
  int calls = 0;
  int running = 0;
  int maxRunning = 0;

  @override
  Future<List<List<String>>> recognize(OcrFrame frame) async {
    calls++;
    running++;
    if (running > maxRunning) maxRunning = running;
    try {
      await gate?.future;
      final failure = error;
      if (failure != null) throw failure;
      return blocks;
    } finally {
      running--;
    }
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

class _Listener implements SpeechListener {
  int starts = 0;

  @override
  Future<bool> start({
    required void Function(String words) onWords,
    required VoiceLevelListener onLevel,
    required void Function() onEnd,
    bool continuous = false,
  }) async {
    starts++;
    return true;
  }

  @override
  Future<void> stop() async {}

  @override
  Future<void> cancel() async {}
}

class _Brain implements VoiceBrain {
  final contexts = <VoiceContext>[];

  @override
  Future<VoiceCommand?> understand(String heard, VoiceContext context) async {
    contexts.add(context);
    return null;
  }

  @override
  void rememberSpoken(String text) {}

  @override
  String get status => 'prueba';
}

class _Screen implements VoiceCommandHandler {
  _Screen(this.voiceScreenName);

  @override
  final String voiceScreenName;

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
