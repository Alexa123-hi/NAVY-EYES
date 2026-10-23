import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/services/voice/listening_cue.dart';
import 'package:navi_eyes/services/voice/recognizer_beep.dart';
import 'package:navi_eyes/services/voice/speech_listener.dart';
import 'package:navi_eyes/services/voice/voice_assistant.dart';
import 'package:navi_eyes/services/voice/voice_brain.dart';
import 'package:navi_eyes/services/voice/voice_commands.dart';
import 'package:navi_eyes/services/voice/voice_output.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('órdenes', () {
    VoiceIntent intent(String text) => parseVoiceCommand(text).intent;

    test('destinos en frases naturales', () {
      for (final (heard, place) in [
        ('Llévame a la Biblioteca Central', 'la Biblioteca Central'),
        ('quiero ir al parque de los fundadores', 'parque de los fundadores'),
        ('¿Cómo llego a la Calle 15 #24-10?', 'la Calle 15 #24-10'),
        ('Mark, guíame hasta Unicentro, por favor', 'Unicentro'),
        ('busca el Hospital Departamental', 'el Hospital Departamental'),
        ('necesito ir a la droguería', 'la droguería'),
      ]) {
        final command = parseVoiceCommand(heard);
        expect(command.intent, VoiceIntent.navigateTo, reason: heard);
        expect(command.place, place, reason: heard);
      }
    });

    test('moverse por la app y saber dónde se está', () {
      expect(intent('¿Dónde estoy?'), VoiceIntent.whereAmI);
      expect(intent('en qué pantalla estoy'), VoiceIntent.whichScreen);
      expect(intent('volver'), VoiceIntent.back);
      expect(intent('ir al inicio'), VoiceIntent.home);
      expect(intent('ayuda'), VoiceIntent.help);
      expect(intent('qué puedo decir'), VoiceIntent.help);
      expect(intent('abrir la cámara'), VoiceIntent.openCamera);
      expect(intent('¿qué hay frente a mí?'), VoiceIntent.describe);
      expect(intent('abre la navegación'), VoiceIntent.openNavigation);
    });

    test('control de la ruta', () {
      expect(intent('¿cuánto falta?'), VoiceIntent.remaining);
      expect(intent('repite'), VoiceIntent.repeat);
      expect(intent('no te escuché'), VoiceIntent.repeat);
      expect(intent('Repíteme de nuevo la instrucción'), VoiceIntent.repeat);
      expect(intent('repítemela otra vez'), VoiceIntent.repeat);
      expect(intent('¿por dónde sigo?'), VoiceIntent.repeat);
      expect(intent('llévame de nuevo a la casa'), VoiceIntent.navigateTo);
      expect(intent('detener navegación'), VoiceIntent.stopNavigation);
      expect(intent('cancelar la ruta'), VoiceIntent.stopNavigation);
      expect(intent('iniciar navegación'), VoiceIntent.startNavigation);
      expect(intent('silencia las indicaciones'), VoiceIntent.muteGuidance);
      expect(intent('activa la voz'), VoiceIntent.unmuteGuidance);
      expect(intent('deja de escuchar'), VoiceIntent.stopHandsFree);
      expect(intent('apaga el micrófono'), VoiceIntent.stopHandsFree);
      expect(intent('escucha siempre'), VoiceIntent.startHandsFree);
      expect(intent('para'), VoiceIntent.hush);
      expect(intent('espera'), VoiceIntent.hush);
      expect(intent('cállate ya'), VoiceIntent.hush);
      expect(intent('activa el micrófono'), VoiceIntent.startHandsFree);
    });

    test('respuestas a una pregunta', () {
      expect(intent('Sí'), VoiceIntent.yes);
      expect(intent('sí, vamos'), VoiceIntent.yes);
      expect(intent('no, gracias'), VoiceIntent.no);
      expect(intent('siguiente'), VoiceIntent.next);
      expect(intent('cancelar'), VoiceIntent.cancel);
      expect(parseVoiceCommand('la segunda').index, 2);
      expect(parseVoiceCommand('opción 3').index, 3);
      expect(intent('blablá'), VoiceIntent.unknown);
      expect(intent(''), VoiceIntent.unknown);
    });
  });

  group('voz de Google', () {
    test('parte en oraciones y junta las cortas', () {
      expect(
        splitSentences(
          'Hola, soy Navi. Estás en el inicio. Te escucho todo el tiempo: '
          'háblame cuando quieras. Por ejemplo: llévame a la biblioteca.',
        ),
        [
          'Hola, soy Navi. Estás en el inicio. Te escucho todo el tiempo: '
              'háblame cuando quieras.',
          'Por ejemplo: llévame a la biblioteca.',
        ],
      );
      expect(splitSentences('Navegación detenida.'), ['Navegación detenida.']);
    });
  });

  group('asistente', () {
    late _Output cloud;
    late _Output system;
    late _Output reader;
    late _Listener listener;
    late bool talkBack;
    late VoiceAssistant voice;

    setUp(() {
      cloud = _Output();
      system = _Output();
      reader = _Output();
      listener = _Listener();
      talkBack = false;
      voice = VoiceAssistant(
        cloud: cloud,
        system: system,
        screenReader: reader,
        listener: listener,
        cue: _Cue(),
        beepGuard: _Beep(),
        screenReaderActive: () => talkBack,
        handsFree: false,
      );
    });

    tearDown(() => voice.dispose());

    test('habla con Cloud TTS y, si falla, con la voz del teléfono', () async {
      await voice.say('Hola');
      expect(cloud.said, ['Hola']);
      cloud.fail = true;
      await voice.say('Sin Internet');
      expect(system.said, ['Sin Internet']);
      // Mientras Cloud está caído no se vuelve a intentar.
      await voice.say('Otra');
      expect(cloud.said, ['Hola']);
      expect(voice.activity, VoiceActivity.idle);
    });

    test('con TalkBack habla solo TalkBack', () async {
      talkBack = true;
      await voice.say('Gira a la izquierda');
      expect(reader.said, ['Gira a la izquierda']);
      expect(cloud.said, isEmpty);
      expect(system.said, isEmpty);
    });

    test('anuncia la pantalla al llegar y al volver', () async {
      final home = _Screen('Inicio');
      voice.register(home, enterMessage: 'Hola, estás en el inicio.');
      await _settle();
      expect(cloud.said.last, 'Hola, estás en el inicio.');
      final unregister = voice.register(_Screen('Navegación'));
      expect(voice.currentScreen?.voiceScreenName, 'Navegación');
      unregister();
      await _settle();
      expect(cloud.said.last, 'Volviste a Inicio.');
    });

    test('ayuda y pantalla actual', () async {
      voice.register(_Screen('Navegación', help: 'Di llévame a.'));
      await voice.handleHeard('ayuda');
      expect(cloud.said.last, startsWith('Di llévame a. En cualquier momento'));
      await voice.handleHeard('¿en qué pantalla estoy?');
      expect(cloud.said.last, startsWith('Estás en Navegación.'));
    });

    test(
      'la pantalla de arriba atiende primero; luego las generales',
      () async {
        final root = _Screen('App', handles: {VoiceIntent.back});
        final screen = _Screen('Cámara', handles: {VoiceIntent.describe});
        voice
          ..root = root
          ..register(screen);
        await voice.handleHeard('qué hay frente a mí');
        await voice.handleHeard('volver');
        expect(screen.received.single.intent, VoiceIntent.describe);
        expect(root.received.single.intent, VoiceIntent.back);
        await voice.handleHeard('blablá');
        expect(cloud.said.last, startsWith('Perdona, no te entendí bien.'));
      },
    );

    test('pregunta, abre el micrófono y recibe la respuesta', () async {
      VoiceCommand? reply;
      await voice.ask('¿Quieres ir? Di sí o no.', (r) async {
        reply = r;
        return true;
      });
      expect(cloud.said.last, '¿Quieres ir? Di sí o no.');
      expect(voice.activity, VoiceActivity.listening);
      listener.hear('sí');
      await _settle();
      expect(reply?.intent, VoiceIntent.yes);
      expect(voice.activity, VoiceActivity.idle);
    });

    test('no habla encima del micrófono: lo dice al terminar', () async {
      await voice.startListening();
      unawaited(voice.say('En 60 metros, gira a la derecha'));
      await _settle();
      expect(cloud.said, isEmpty);
      listener.hear('blablá');
      await _settle();
      expect(cloud.said.last, 'En 60 metros, gira a la derecha');
    });

    test('sin permiso de micrófono lo explica', () async {
      listener.available = false;
      await voice.startListening();
      expect(cloud.said.single, startsWith('No puedo usar el micrófono.'));
      expect(voice.activity, VoiceActivity.idle);
    });

    test('silencio: pide intentarlo de nuevo', () async {
      await voice.startListening();
      listener.hear('');
      await _settle();
      expect(cloud.said.single, startsWith('No te escuché.'));
    });
  });

  group('Gemini', () {
    test('lee la respuesta JSON de Gemini', () {
      String body(String json) => jsonEncode({
        'candidates': [
          {
            'content': {
              'parts': [
                {'text': json},
              ],
            },
          },
        ],
      });
      final go = parseBrainResponse(
        'necesito llegar a la biblioteca, ¿me ayudas?',
        body('{"intent":"navigateTo","place":"biblioteca central"}'),
      );
      expect(go?.intent, VoiceIntent.navigateTo);
      expect(go?.place, 'biblioteca central');
      final chat = parseBrainResponse(
        'gracias Mark',
        body('{"intent":"chat","reply":"Con gusto, aquí estoy."}'),
      );
      expect(chat?.reply, 'Con gusto, aquí estoy.');
      // Sin lugar no se navega: se abre la pantalla para preguntarlo.
      expect(
        parseBrainResponse('llévame', body('{"intent":"navigateTo"}'))?.intent,
        VoiceIntent.openNavigation,
      );
      expect(parseBrainResponse('x', body('{"intent":"otra"}')), isNull);
    });

    test(
      'entiende frases libres y conversa; sin Gemini usa las reglas',
      () async {
        final output = _Output();
        final brain = _Brain();
        final voice = VoiceAssistant(
          cloud: output,
          system: output,
          screenReader: output,
          listener: _Listener(),
          cue: _Cue(),
          beepGuard: _Beep(),
          brain: brain,
          screenReaderActive: () => false,
          handsFree: false,
        );
        addTearDown(voice.dispose);
        final screen = _Screen('Inicio', handles: {VoiceIntent.openCamera});
        voice.register(screen);

        brain.next = const VoiceCommand(
          VoiceIntent.chat,
          '',
          reply: 'Hola, soy Mark. Aquí estoy para ayudarte.',
        );
        await voice.handleHeard('hola mark como estas hoy');
        expect(output.said.last, 'Hola, soy Mark. Aquí estoy para ayudarte.');
        expect(brain.contexts.single.screen, 'Inicio');

        // Una orden obvia y corta no espera a Gemini.
        await voice.handleHeard('abrir la cámara');
        expect(brain.contexts, hasLength(1));
        expect(screen.received.single.intent, VoiceIntent.openCamera);

        // Si Gemini no responde, entienden las reglas.
        brain.next = null;
        await voice.handleHeard(
          'por favor quiero que abras la cámara del teléfono',
        );
        expect(screen.received, hasLength(2));
        // Si Mark pregunta conversando, escucha y la respuesta va a Gemini
        // aunque sea un «sí» que las reglas entenderían solas.
        brain.next = const VoiceCommand(
          VoiceIntent.chat,
          '',
          reply: '¿Quieres que te cuente otro chiste?',
        );
        await voice.handleHeard('cuéntame un chiste');
        expect(voice.activity, VoiceActivity.listening);
        brain.next = const VoiceCommand(VoiceIntent.chat, '', reply: 'Ahí va.');
        await voice.handleHeard('sí');
        expect(brain.contexts.last.screen, 'Inicio');
        expect(output.said.last, 'Ahí va.');
        // Lo que dice Mark queda como contexto para la siguiente frase.
        expect(
          brain.spoken,
          contains('Hola, soy Mark. Aquí estoy para ayudarte.'),
        );
      },
    );
  });

  group('interrumpir a Mark', () {
    test('distingue su nombre del eco de su propia voz', () {
      const greeting = 'Hola, soy Mark. Te ayudo a llegar a tu destino.';
      // Eco: lo que oye es lo que Mark está diciendo.
      expect(isCalledOverSpeech('hola soy mark', greeting), isFalse);
      expect(isCalledOverSpeech('hola soy mark te ayudo', greeting), isFalse);
      // La persona lo llama.
      expect(isCalledOverSpeech('hola soy mark mark', greeting), isTrue);
      expect(isCalledOverSpeech('soy mark para por favor', greeting), isTrue);
      expect(isCalledOverSpeech('mark', 'Gira a la izquierda.'), isTrue);
      expect(isCalledOverSpeech('gira a la', 'Gira a la izquierda.'), isFalse);
      expect(textAfterWakeWord('hola soy Mark, Mark para'), 'para');
    });

    test('se calla al oír «Mark» y atiende la orden', () async {
      final output = _SlowOutput();
      final listener = _Listener();
      final voice = VoiceAssistant(
        cloud: output,
        system: output,
        screenReader: _Output(),
        listener: listener,
        cue: _Cue(),
        beepGuard: _Beep(),
        screenReaderActive: () => false,
      );
      addTearDown(voice.dispose);
      final screen = _Screen('Inicio', handles: {VoiceIntent.openCamera});
      voice.register(screen);
      await _settle();

      unawaited(
        voice.say('Hola, soy Mark. Te cuento todo lo que puedo hacer.'),
      );
      await _settle();
      expect(voice.activity, VoiceActivity.speaking);
      expect(listener.listening, isTrue, reason: 'escucha mientras habla');

      // El eco de su voz no lo interrumpe.
      listener.partial('hola soy mark te cuento');
      expect(voice.activity, VoiceActivity.speaking);
      expect(output.stops, 0);

      // La persona lo llama: se calla al instante.
      listener.partial('hola soy mark te cuento mark abre la');
      expect(output.stops, greaterThan(0));
      expect(voice.activity, VoiceActivity.listening);
      listener.hear('hola soy mark te cuento mark abre la cámara');
      await _settle();
      await _settle();
      expect(screen.received.single.intent, VoiceIntent.openCamera);
    });

    test('«Mark, para» solo lo calla', () async {
      final output = _SlowOutput();
      final listener = _Listener();
      final voice = VoiceAssistant(
        cloud: output,
        system: output,
        screenReader: _Output(),
        listener: listener,
        cue: _Cue(),
        beepGuard: _Beep(),
        screenReaderActive: () => false,
      );
      addTearDown(voice.dispose);
      voice.register(_Screen('Inicio'));
      await _settle();

      unawaited(voice.say('Gira a la izquierda en la calle 15.'));
      await _settle();
      listener.hear('mark para');
      await _settle();
      await _settle();
      expect(output.said, ['Gira a la izquierda en la calle 15.']);
      expect(voice.activity, isNot(VoiceActivity.speaking));
    });
  });

  group('escucha continua', () {
    late _Output output;
    late _Listener listener;
    late bool talkBack;
    late VoiceAssistant voice;
    late _Screen screen;
    late _Cue cue;

    // Un poco más que [VoiceAssistant.resumeDelay].
    Future<void> resume() =>
        Future<void>.delayed(const Duration(milliseconds: 450));

    setUp(() async {
      output = _Output();
      listener = _Listener();
      talkBack = false;
      cue = _Cue();
      voice = VoiceAssistant(
        cloud: output,
        system: output,
        screenReader: output,
        listener: listener,
        cue: cue,
        beepGuard: _Beep(),
        screenReaderActive: () => talkBack,
      );
      screen = _Screen('Inicio', handles: {VoiceIntent.openCamera});
      voice.register(screen);
      await resume();
    });

    tearDown(() => voice.dispose());

    test('escucha sola, sin tocar nada', () {
      expect(listener.starts, 1);
      expect(voice.listeningInBackground, isTrue);
    });

    test('ignora conversaciones y vuelve a escuchar', () async {
      listener.hear('y entonces le dije que no');
      await resume();
      expect(output.said, isEmpty);
      expect(listener.starts, 2);
      // Un silencio que se cierra enseguida espera el doble antes de reabrir.
      listener.hear('');
      await resume();
      expect(listener.starts, 2);
      await resume();
      expect(output.said, isEmpty);
      expect(listener.starts, 3);
    });

    test('atiende las órdenes y sigue escuchando', () async {
      listener.hear('Mark, abrir la cámara');
      await resume();
      expect(screen.received.single.intent, VoiceIntent.openCamera);
      expect(listener.starts, 2);
    });

    test('cierra el micrófono para hablar y lo reabre al terminar', () async {
      expect(listener.listening, isTrue);
      await voice.say('En 50 metros, gira a la izquierda');
      expect(output.said.single, 'En 50 metros, gira a la izquierda');
      expect(listener.listening, isFalse);
      await resume();
      expect(listener.listening, isTrue);
    });

    test(
      '«deja de escuchar» lo apaga y «escucha siempre» lo enciende',
      () async {
        listener.hear('Mark, deja de escuchar');
        await resume();
        expect(voice.handsFree, isFalse);
        expect(output.said.last, startsWith('Listo, dejo de escuchar.'));
        final starts = listener.starts;
        await resume();
        expect(listener.starts, starts);
        // Tocar la barra sigue funcionando.
        await voice.toggleListening();
        listener.hear('escucha siempre');
        await resume();
        expect(voice.handsFree, isTrue);
        await resume();
        expect(voice.listeningInBackground, isTrue);
      },
    );

    test('solo reacciona cuando lo llaman «Mark»', () async {
      listener.hear('abrir la cámara');
      await resume();
      expect(screen.received, isEmpty);
      listener.hear('Mark, abrir la cámara');
      await resume();
      listener.hear('abrir la cámara, Mark');
      await resume();
      listener.hear('oye Marc abrir la cámara');
      await resume();
      expect(screen.received, hasLength(3));
    });

    test('«Mark» solo: suena el aviso y espera la orden callado', () async {
      listener.partial('Mark');
      await _settle();
      expect(cue.plays, 1, reason: 'suena apenas oye su nombre');
      listener.hear('Mark');
      await resume();
      expect(output.said, isEmpty);
      expect(cue.plays, 1, reason: 'no repite el aviso enseguida');
      expect(voice.activity, VoiceActivity.listening);
      expect(voice.listeningInBackground, isFalse);
      listener.hear('abrir la cámara');
      await resume();
      expect(screen.received.single.intent, VoiceIntent.openCamera);
    });

    test('tras hablar con Mark se sigue sin decir su nombre', () async {
      listener.hear('Mark, abrir la cámara');
      await resume();
      expect(screen.received, hasLength(1));
      expect(voice.inConversation, isTrue);
      // Sin «Mark»: sigue la conversación.
      listener.hear('y ahora abre la cámara');
      await resume();
      expect(screen.received, hasLength(2));
      // Algo que no es para Mark, en plena conversación: se ignora callado.
      listener.hear('y entonces la vecina le dijo que no');
      await resume();
      expect(output.said, isEmpty);
    });

    test(
      'sin «clics»: silencia el pitido al escuchar y lo quita para hablar',
      () async {
        final beep = _Beep();
        final voice = VoiceAssistant(
          cloud: output,
          system: output,
          screenReader: _Output(),
          listener: _Listener(),
          cue: cue,
          beepGuard: beep,
          screenReaderActive: () => false,
        );
        addTearDown(voice.dispose);
        voice.register(_Screen('Inicio'));
        await resume();
        // Escuchando por su cuenta: todo silenciado, también la música.
        expect(beep.log, ['mute(music)']);
        await voice.say('Gira a la izquierda.');
        // Para hablar se quita el silencio; mientras habla escucha «Mark» sin
        // silenciar su propia voz.
        expect(beep.log.sublist(1, 3), ['unmute', 'mute(sin música)']);
      },
    );

    test('sin «Mark» no suena el aviso', () async {
      listener.hear('y entonces le dije que no');
      await resume();
      expect(cue.plays, 0);
    });

    test('si Mark pregunta, espera la respuesta aunque tarde', () async {
      VoiceCommand? reply;
      await voice.ask('¿Quieres ir? Di sí o no.', (r) async {
        reply = r;
        return true;
      });
      expect(voice.activity, VoiceActivity.listening);
      // Silencio mientras la persona piensa: el reconocedor se cierra, pero
      // Mark vuelve a escuchar sin otro aviso ni regaño.
      final plays = cue.plays;
      listener.hear('');
      await resume();
      expect(voice.activity, VoiceActivity.listening);
      expect(voice.listeningInBackground, isFalse);
      expect(voice.awaitingAnswer, isTrue);
      expect(cue.plays, plays);
      expect(output.said, ['¿Quieres ir? Di sí o no.']);
      // Responde sin decir «Mark».
      listener.hear('sí');
      await resume();
      expect(reply?.intent, VoiceIntent.yes);
      expect(voice.awaitingAnswer, isFalse);
    });

    test('un fallo suelto del micrófono no apaga la escucha', () async {
      voice.setHandsFree(false);
      listener.available = false;
      voice.setHandsFree(true);
      await resume();
      // Primer fallo: reintenta en silencio.
      expect(voice.handsFree, isTrue);
      expect(output.said, isEmpty);
      listener.available = true;
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(voice.listeningInBackground, isTrue);
    });

    test(
      'si el micrófono falla una y otra vez, avisa y deja de insistir',
      () async {
        voice.setHandsFree(false);
        listener.available = false;
        voice.setHandsFree(true);
        await Future<void>.delayed(const Duration(seconds: 6));
        expect(voice.handsFree, isFalse);
        expect(output.said.last, startsWith('No puedo usar el micrófono.'));
      },
    );
  });
}

Future<void> _settle() => Future<void>.delayed(Duration.zero);

class _Output implements VoiceOutput {
  final said = <String>[];
  bool fail = false;

  @override
  Future<void> say(String text, {required VoiceLevelListener onLevel}) async {
    if (fail) throw StateError('sin red');
    said.add(text);
    onLevel(0.5);
  }

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}
}

/// Habla hasta que la detienen (para probar interrupciones).
class _SlowOutput implements VoiceOutput {
  final said = <String>[];
  int stops = 0;
  Completer<void>? _current;

  @override
  Future<void> say(String text, {required VoiceLevelListener onLevel}) {
    said.add(text);
    return (_current = Completer<void>()).future;
  }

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
  bool available = true;
  int starts = 0;
  bool get listening => _onEnd != null;
  void Function(String)? _onWords;
  void Function()? _onEnd;

  /// Resultado parcial: la persona sigue hablando.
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
  }) async {
    if (!available) return false;
    starts++;
    _onWords = onWords;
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
  final contexts = <VoiceContext>[];
  final spoken = <String>[];

  @override
  Future<VoiceCommand?> understand(String heard, VoiceContext context) async {
    contexts.add(context);
    return next;
  }

  @override
  void rememberSpoken(String text) => spoken.add(text);

  @override
  String get status => 'prueba';
}

class _Screen implements VoiceCommandHandler {
  _Screen(this.voiceScreenName, {this.help = '', this.handles = const {}});

  @override
  final String voiceScreenName;
  final String help;
  final Set<VoiceIntent> handles;
  final received = <VoiceCommand>[];

  @override
  String get voiceScreenHelp => help;

  @override
  Future<bool> handleVoiceCommand(VoiceCommand command) async {
    if (!handles.contains(command.intent)) return false;
    received.add(command);
    return true;
  }
}

class _Cue implements ListeningCue {
  int plays = 0;

  @override
  Future<void> play() async => plays++;

  @override
  Future<void> dispose() async {}
}

class _Beep implements RecognizerBeepGuard {
  final log = <String>[];

  @override
  Future<void> mute({required bool music}) async =>
      log.add(music ? 'mute(music)' : 'mute(sin música)');

  @override
  Future<void> unmute() async => log.add('unmute');
}
