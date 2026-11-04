import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/services/communication/announcement.dart';
import 'package:navi_eyes/services/navigation/voice_guidance.dart';
import 'package:navi_eyes/services/voice/listening_cue.dart';
import 'package:navi_eyes/services/voice/recognizer_beep.dart';
import 'package:navi_eyes/services/voice/speech_listener.dart';
import 'package:navi_eyes/services/voice/voice_assistant.dart';
import 'package:navi_eyes/services/voice/voice_brain.dart';
import 'package:navi_eyes/services/voice/voice_commands.dart';
import 'package:navi_eyes/services/voice/voice_output.dart';
import 'package:navi_eyes/services/voice/wake_detector.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('al segundo sin cambios en lo que dice, termina de escuchar y responde '
      '(sin perder el texto aunque el final llegue vacío)', () async {
    final output = _Output();
    final listener = _Listener();
    final voice = VoiceAssistant(
      cloud: output,
      system: output,
      screenReader: _Output(),
      listener: listener,
      cue: _Cue(),
      beepGuard: _Beep(),
      screenReaderActive: () => false,
      handsFree: false,
      now: () => DateTime(2026, 10, 26, 21, 42),
    );
    addTearDown(voice.dispose);
    await voice.startListening();
    expect(listener.listening, isTrue);

    listener.partial('qué hora');
    await Future<void>.delayed(const Duration(milliseconds: 600));
    // Sigue hablando: la cuenta vuelve a empezar.
    listener.partial('qué hora es');
    await Future<void>.delayed(const Duration(milliseconds: 700));
    expect(listener.listening, isTrue, reason: 'aún no pasa 1 s sin cambios');
    expect(output.said, isEmpty);

    // Un segundo sin cambios: se cierra (el doble entrega un final vacío).
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(listener.listening, isFalse);
    expect(output.said, ['Son las 9 y 42 de la noche.']);
  });

  group('órdenes', () {
    VoiceIntent intent(String text) => parseVoiceCommand(text).intent;

    test('destinos en frases naturales', () {
      for (final (heard, place) in [
        ('Llévame a la Biblioteca Central', 'la Biblioteca Central'),
        ('quiero ir al parque de los fundadores', 'parque de los fundadores'),
        ('¿Cómo llego a la Calle 15 #24-10?', 'la Calle 15 #24-10'),
        ('Ethan, guíame hasta Unicentro, por favor', 'Unicentro'),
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

  test('solo cuentan las palabras seguras del detector', () {
    WakeWordTiming w(String word, double conf) =>
        (word: word, start: 0, end: 0, conf: conf);
    expect(sureDetectorText([w('ita', 0.97), w('para', 0.95)]), 'ethan para');
    expect(sureDetectorText([w('y', 0.99), w('tan', 0.93)]), 'ethan');
    expect(sureDetectorText([w('ita', 0.6), w('[unk]', 1)]), '');
  });

  group('voz del teléfono de hombre', () {
    Map<String, String> v(String name, {bool network = false, String? f}) => {
      'name': name,
      'locale': name.startsWith('es-es') ? 'es-ES' : 'es-US',
      'network_required': network ? '1' : '0',
      'features': f ?? '',
    };

    test('elige una voz masculina instalada, sin red primero', () {
      final picked = pickMalePhoneVoice([
        v('es-us-x-sfb-local'),
        v('es-us-x-esd-network', network: true),
        v('es-us-x-esd-local'),
      ]);
      expect(picked?['name'], 'es-us-x-esd-local');
    });

    test('descarta las no descargadas y sin voz de hombre no cambia', () {
      expect(
        pickMalePhoneVoice([
          v('es-us-x-esd-local', f: 'notInstalled'),
          v('es-es-x-eed-local'),
        ])?['name'],
        'es-es-x-eed-local',
      );
      expect(pickMalePhoneVoice([v('es-us-x-sfb-local')]), isNull);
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

    test('un fallo del reproductor no deja la voz del teléfono', () async {
      cloud.error = const TtsPlaybackException('MEDIA_ERROR');
      await voice.say('Semáforo en rojo');
      expect(system.said, ['Semáforo en rojo']);
      cloud.error = null;
      await voice.say('Persona delante');
      expect(cloud.said, ['Persona delante']);
    });

    test('el error de una frase interrumpida no cambia la voz', () async {
      final failing = Completer<void>();
      cloud.pending = failing;
      final first = voice.say('Hay una silla a la izquierda');
      await _settle();
      await _settle();
      cloud.pending = null;
      // Un aviso de peligro corta la respuesta que sonaba.
      final second = voice.say(
        'Semáforo en verde',
        priority: AnnouncementPriority.critical,
        kind: AnnouncementKind.hazard,
      );
      for (var i = 0; i < 5; i++) {
        await _settle();
      }
      failing.completeError(StateError('cortada'));
      await Future.wait([first, second]);
      expect(cloud.said, ['Semáforo en verde']);
      expect(system.said, isEmpty);
      await voice.say('Otra');
      expect(cloud.said.last, 'Otra');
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
        'gracias Ethan',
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
          reply: 'Hola, soy Ethan. Aquí estoy para ayudarte.',
        );
        await voice.handleHeard('hola itan como estas hoy');
        // Se escribe «Ethan» y la voz lo pronuncia «Itan».
        expect(output.said.last, 'Hola, soy Itan. Aquí estoy para ayudarte.');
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
        // Si Ethan pregunta conversando, escucha y la respuesta va a Gemini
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
        // Lo que dice Ethan queda como contexto para la siguiente frase.
        expect(
          brain.spoken,
          contains('Hola, soy Ethan. Aquí estoy para ayudarte.'),
        );
      },
    );
  });

  group('interrumpir a Ethan', () {
    test('distingue su nombre del eco de su propia voz', () {
      const greeting = 'Hola, soy Ethan. Te ayudo a llegar a tu destino.';
      // Eco: lo que oye es lo que Ethan está diciendo.
      expect(isCalledOverSpeech('hola soy itan', greeting), isFalse);
      expect(isCalledOverSpeech('hola soy itan te ayudo', greeting), isFalse);
      // La persona lo llama.
      expect(isCalledOverSpeech('hola soy itan itan', greeting), isTrue);
      expect(isCalledOverSpeech('soy itan para por favor', greeting), isTrue);
      expect(isCalledOverSpeech('itan', 'Gira a la izquierda.'), isTrue);
      expect(isCalledOverSpeech('gira a la', 'Gira a la izquierda.'), isFalse);
      // Mientras habla, «y tan», «Iván» o «ítem» pueden ser su propia voz.
      for (final echo in ['y tan', 'ivan', 'item', 'y tan para']) {
        expect(
          isCalledOverSpeech(
            echo,
            'Atención, persona a tu izquierda.',
            strict: true,
          ),
          isFalse,
          reason: echo,
        );
      }
      expect(
        isCalledOverSpeech('itan para', 'Gira a la izquierda.', strict: true),
        isTrue,
      );
      expect(textAfterWakeWord('hola soy Ethan, Ethan para'), 'para');
    });

    test('se calla al oír «Ethan» y atiende la orden', () async {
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
        voice.say('Hola, soy Ethan. Te cuento todo lo que puedo hacer.'),
      );
      await _settle();
      expect(voice.activity, VoiceActivity.speaking);
      expect(listener.listening, isTrue, reason: 'escucha mientras habla');

      // El eco de su voz no lo interrumpe.
      listener.partial('hola soy itan te cuento');
      expect(voice.activity, VoiceActivity.speaking);
      expect(output.stops, 0);

      // La persona lo llama: se calla al instante.
      listener.partial('hola soy itan te cuento itan abre la');
      expect(output.stops, greaterThan(0));
      expect(voice.activity, VoiceActivity.listening);
      listener.hear('hola soy itan te cuento itan abre la cámara');
      await _settle();
      await _settle();
      expect(screen.received.single.intent, VoiceIntent.openCamera);
    });

    test('«Ethan, para» solo lo calla', () async {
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
      listener.hear('itan para');
      await _settle();
      await _settle();
      expect(output.said, ['Gira a la izquierda en la calle 15.']);
      expect(voice.activity, isNot(VoiceActivity.speaking));
    });

    test(
      'con Google, un aviso del semáforo solo se corta con «Ethan, para»',
      () async {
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
        voice.register(_Screen('Explorar entorno'));
        await _settle();

        unawaited(
          voice.say(
            'Semáforo peatonal en rojo al frente.',
            priority: AnnouncementPriority.critical,
            kind: AnnouncementKind.trafficLight,
          ),
        );
        await _settle();
        // El eco se escribe como «y tan», o la persona dice solo el nombre.
        listener.partial('semáforo peatonal y tan');
        listener.partial('semáforo peatonal en rojo itan');
        expect(output.stops, 0);
        expect(voice.activity, VoiceActivity.speaking);
        listener.partial('semáforo peatonal en rojo itan para');
        expect(output.stops, greaterThan(0));
      },
    );

    test('«cállate» sin el nombre: solo si no es el eco de su voz', () {
      expect(isHushOverSpeech('callate', 'Hay una silla al frente.'), isTrue);
      expect(isHushOverSpeech('silencio por favor', 'Hay una mesa.'), isTrue);
      expect(isHushOverSpeech('hay una silla', 'Hay una silla.'), isFalse);
      expect(
        isHushOverSpeech('aquí hay silencio', 'Aquí hay silencio.'),
        isFalse,
      );
      // «para» aparece en lo que dice Ethan: sin el nombre no cuenta.
      expect(isHushOverSpeech('para', 'Gira a la derecha.'), isFalse);
    });

    test('«cállate» mientras habla lo calla y pausa la narración', () async {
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
      voice.register(_Screen('Explorar entorno'));
      await _settle();

      unawaited(voice.say('Hay una silla al frente, a dos pasos.'));
      await _settle();
      listener.partial('hay una silla al frente cállate');
      await _settle();
      await _settle();
      expect(output.stops, greaterThan(0));
      expect(voice.activity, isNot(VoiceActivity.speaking));
      expect(voice.speech.narrationQuiet, isTrue);

      // La narración de la cámara ya no suena; un peligro sí.
      unawaited(
        voice.say('Hay una mesa.', priority: AnnouncementPriority.information),
      );
      unawaited(
        voice.say('Cuidado, escalón.', priority: AnnouncementPriority.critical),
      );
      await _settle();
      expect(output.said, [
        'Hay una silla al frente, a dos pasos.',
        'Cuidado, escalón.',
      ]);
    });

    test('el micrófono sigue abierto de una frase a la siguiente', () async {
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
      final screen = _Screen('Explorar entorno', handles: {VoiceIntent.hush});
      voice.register(screen);
      await _settle();

      unawaited(voice.say('Cámara abierta.'));
      await _settle();
      expect(listener.listening, isTrue);
      final starts = listener.starts;
      unawaited(voice.say('Al frente, un computador portátil.'));
      await _settle();
      expect(listener.starts, starts, reason: 'no se reinicia en cada frase');
      expect(listener.listening, isTrue);

      // El eco de las dos frases no lo interrumpe; el nombre después, sí.
      listener.partial('cámara abierta al frente un computador');
      expect(voice.activity, VoiceActivity.speaking);
      listener.partial('cámara abierta al frente un computador itan para');
      expect(voice.activity, VoiceActivity.listening);
    });
  });

  group('detector de «Ethan» en el teléfono', () {
    late _SlowOutput output;
    late _Listener listener;
    late _Wake wake;
    late _Cue cue;
    late VoiceAssistant voice;
    late _Screen screen;

    Future<void> resume() =>
        Future<void>.delayed(const Duration(milliseconds: 450));

    setUp(() async {
      output = _SlowOutput();
      listener = _Listener();
      wake = _Wake();
      cue = _Cue();
      voice = VoiceAssistant(
        cloud: output,
        system: output,
        screenReader: _Output(),
        listener: listener,
        wakeDetector: wake,
        cue: cue,
        beepGuard: _Beep(),
        screenReaderActive: () => false,
      );
      screen = _Screen(
        'Explorar entorno',
        handles: {VoiceIntent.openCamera, VoiceIntent.describe},
      );
      voice.register(screen);
      await resume();
    });

    tearDown(() => voice.dispose());

    test('esperando el nombre escucha el detector, no Google', () {
      expect(wake.running, isTrue);
      expect(listener.starts, 0);
    });

    test('«Itan» solo: campanita y Google escucha la pregunta', () async {
      wake.hear('y tan');
      await _settle();
      expect(cue.plays, 1, reason: 'avisa al oír el nombre');
      wake.hear('y tan', isFinal: true, words: 'y 0.4 0.5, tan 0.5 0.8');
      // El libre lo escribió mal, pero no hay nada después del nombre.
      wake.hearFree('edad', 'edad 0.4 0.8');
      await _settle();
      await _settle();
      expect(wake.running, isFalse, reason: 'suelta el micrófono');
      expect(listener.listening, isTrue);
      expect(voice.activity, VoiceActivity.listening);
      listener.hear('qué hay delante');
      await _settle();
      await _settle();
      expect(screen.received.single.intent, VoiceIntent.describe);
    });

    test('«Itan, abre la cámara» de corrido se atiende sin esperar', () async {
      wake.hear('y tan');
      wake.hear(
        'y tan [unk] [unk]',
        isFinal: true,
        words: 'y 0.4 0.5, tan 0.5 0.8, [unk] 0.9 1.2, [unk] 1.2 1.6',
      );
      wake.hearFree(
        'y tal abre la cámara',
        'y 0.4 0.5, tal 0.5 0.8, abre 0.9 1.2, la 1.2 1.3, cámara 1.3 1.6',
      );
      await _settle();
      await _settle();
      expect(screen.received.single.intent, VoiceIntent.openCamera);
      expect(listener.starts, 0, reason: 'no hizo falta Google');
    });

    test('«ita» también es el nombre', () async {
      wake.hear('ita', isFinal: true, words: 'ita 0.2 0.5');
      wake.hearFree('ita', 'ita 0.2 0.5');
      await _settle();
      await _settle();
      expect(listener.listening, isTrue);
    });

    test('lo interrumpen mientras habla, sin confundir su eco', () async {
      unawaited(voice.say('Hola, soy Ethan. Te cuento lo que hay.'));
      await _settle();
      expect(voice.activity, VoiceActivity.speaking);
      expect(wake.running, isTrue, reason: 'escucha mientras habla');

      // Su propia voz («soy Itan») llega como el nombre: es eco.
      wake.hear('[unk] y tan [unk]');
      wake.hear(
        '[unk] y tan [unk]',
        isFinal: true,
        words: '[unk] 0.1 0.4, y 0.4 0.5, tan 0.5 0.8, [unk] 0.8 1.2',
      );
      await _settle();
      expect(voice.activity, VoiceActivity.speaking);
      expect(output.stops, 0);

      // Un parcial no basta: puede ser su voz.
      wake.hear('y tan para');
      expect(output.stops, 0);
      wake.hear(
        'y tan para',
        isFinal: true,
        words: 'y 3.0 3.1, tan 3.1 3.4, para 3.5 3.8',
      );
      await _settle();
      await _settle();
      expect(output.stops, greaterThan(0), reason: 'se calla');
      expect(voice.activity, isNot(VoiceActivity.speaking));
      expect(output.said, ['Hola, soy Itan. Te cuento lo que hay.']);
      expect(listener.starts, 0, reason: '«para» ya está atendido');
    });

    test('el eco de su voz con poca confianza no lo interrumpe', () async {
      unawaited(voice.say('Atención, persona a tu izquierda.'));
      await _settle();
      // Así llega su voz al reconocedor del nombre: «ita» o «para» dudosos.
      for (final (text, words) in [
        ('ita', 'ita 0.2 0.5 0.62'),
        ('para', 'para 0.6 0.9 0.55'),
        ('ita para', 'ita 1.0 1.3 0.7, para 1.3 1.6 0.8'),
        ('y tan', 'y 1.8 1.9 0.95, tan 1.9 2.2 0.5'),
        ('silencio', 'silencio 2.4 2.9 0.6'),
      ]) {
        wake.hear(text);
        wake.hear(text, isFinal: true, words: words);
        await _settle();
        await _settle();
      }
      expect(output.stops, 0);
      expect(voice.activity, VoiceActivity.speaking);
      expect(cue.plays, 0, reason: 'no le pide que hable');
    });

    test('un aviso de peligro no se corta por el nombre solo', () async {
      unawaited(
        voice.say(
          'Cuidado, carro acercándose al frente.',
          priority: AnnouncementPriority.critical,
          kind: AnnouncementKind.hazard,
        ),
      );
      await _settle();
      wake.hear('ita', isFinal: true, words: 'ita 0.2 0.5');
      await _settle();
      await _settle();
      expect(output.stops, 0);
      expect(voice.activity, VoiceActivity.speaking);
      // «Ethan, para» sí lo calla.
      wake.hear('ita para', isFinal: true, words: 'ita 1.0 1.3, para 1.4 1.7');
      await _settle();
      await _settle();
      expect(output.stops, greaterThan(0));
    });

    test('«cállate» sin el nombre mientras habla', () async {
      unawaited(voice.say('Hay una silla al frente.'));
      await _settle();
      wake.hear('cállate');
      await _settle();
      expect(output.stops, 0, reason: 'un parcial no basta');
      wake.hear('cállate', isFinal: true, words: 'callate 0.3 0.8');
      await _settle();
      await _settle();
      expect(output.stops, greaterThan(0));
      expect(voice.speech.narrationQuiet, isTrue);
    });

    test('sin Internet (Google se cierra enseguida), la pregunta la escucha '
        'el detector', () async {
      // «Itan» solo: se abre Google para la pregunta.
      wake.hear('y tan', isFinal: true, words: 'y 0.4 0.5, tan 0.5 0.8');
      wake.hearFree('edad', 'edad 0.4 0.8');
      await _settle();
      await _settle();
      expect(listener.listening, isTrue);
      // Google se cierra dos veces al instante sin oír nada (en la tablet sin
      // Internet: `error_language_unavailable`).
      listener.hear('');
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(listener.listening, isTrue, reason: 'lo reintenta una vez');
      listener.hear('');
      await _settle();
      await _settle();
      // Ahora escucha el detector del teléfono y su frase es la pregunta.
      expect(wake.running, isTrue);
      wake.hearFree('qué hora es', 'que 2.0 2.2, hora 2.2 2.5, es 2.5 2.7');
      await _settle();
      await _settle();
      expect(output.said.last, matches(RegExp(r'^(Son las|Es la) ')));
    });

    test('si el detector no arranca, escucha Google como antes', () async {
      voice.dispose();
      wake = _Wake()..ok = false;
      listener = _Listener();
      voice = VoiceAssistant(
        cloud: output,
        system: output,
        screenReader: _Output(),
        listener: listener,
        wakeDetector: wake,
        cue: cue,
        beepGuard: _Beep(),
        screenReaderActive: () => false,
      );
      voice.register(_Screen('Inicio'));
      await resume();
      await resume();
      expect(wake.starts, 1);
      expect(listener.listening, isTrue);
      expect(voice.listeningInBackground, isTrue);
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
      listener.hear('Ethan, abrir la cámara');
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
        listener.hear('Ethan, deja de escuchar');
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

    test('solo reacciona cuando lo llaman «Ethan»', () async {
      listener.hear('abrir la cámara');
      await resume();
      expect(screen.received, isEmpty);
      listener.hear('Ethan, abrir la cámara');
      await resume();
      listener.hear('abrir la cámara, Ethan');
      await resume();
      listener.hear('oye Eitan abrir la cámara');
      await resume();
      expect(screen.received, hasLength(3));
    });

    test('«Ethan» solo: suena el aviso y espera la orden callado', () async {
      listener.partial('Ethan');
      await _settle();
      expect(cue.plays, 1, reason: 'suena apenas oye su nombre');
      listener.hear('Ethan');
      await resume();
      expect(output.said, isEmpty);
      expect(cue.plays, 1, reason: 'no repite el aviso enseguida');
      expect(voice.activity, VoiceActivity.listening);
      expect(voice.listeningInBackground, isFalse);
      listener.hear('abrir la cámara');
      await resume();
      expect(screen.received.single.intent, VoiceIntent.openCamera);
    });

    test(
      'oyó «Itan» y el texto final lo cambia: la orden no se pierde',
      () async {
        listener.partial('Itan');
        await _settle();
        expect(cue.plays, 1);
        // El reconocedor corrige el nombre en el resultado final.
        listener.hear('y tal abrir la cámara');
        await resume();
        expect(screen.received, hasLength(1));
        expect(screen.received.single.raw, 'y tal abrir la cámara');

        // Solo el nombre, mal escrito al final: espera la orden.
        listener.partial('Itan');
        await _settle();
        listener.hear('y tal');
        await resume();
        expect(voice.activity, VoiceActivity.listening);
        expect(voice.listeningInBackground, isFalse);
      },
    );

    test('sin haber oído el nombre, lo de alrededor se ignora', () async {
      listener.hear('y tal abrir la cámara');
      await resume();
      expect(screen.received, isEmpty);
    });

    test('tras hablar con Ethan se sigue sin decir su nombre', () async {
      listener.hear('Ethan, abrir la cámara');
      await resume();
      expect(screen.received, hasLength(1));
      expect(voice.inConversation, isTrue);
      // Sin «Ethan»: sigue la conversación.
      listener.hear('y ahora abre la cámara');
      await resume();
      expect(screen.received, hasLength(2));
      // Algo que no es para Ethan, en plena conversación: se ignora callado.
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
        // Para hablar se quita el silencio; mientras habla escucha «Ethan» sin
        // silenciar su propia voz.
        expect(beep.log.sublist(1, 3), ['unmute', 'mute(sin música)']);
      },
    );

    test('sin «Ethan» no suena el aviso', () async {
      listener.hear('y entonces le dije que no');
      await resume();
      expect(cue.plays, 0);
    });

    test('si Ethan pregunta, espera la respuesta aunque tarde', () async {
      VoiceCommand? reply;
      await voice.ask('¿Quieres ir? Di sí o no.', (r) async {
        reply = r;
        return true;
      });
      expect(voice.activity, VoiceActivity.listening);
      // Silencio mientras la persona piensa: el reconocedor se cierra, pero
      // Ethan vuelve a escuchar sin otro aviso ni regaño.
      final plays = cue.plays;
      listener.hear('');
      await resume();
      expect(voice.activity, VoiceActivity.listening);
      expect(voice.listeningInBackground, isFalse);
      expect(voice.awaitingAnswer, isTrue);
      expect(cue.plays, plays);
      expect(output.said, ['¿Quieres ir? Di sí o no.']);
      // Responde sin decir «Ethan».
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

/// Detector de «Ethan» en el teléfono, controlado por el test.
class _Wake implements WakeDetector {
  bool ok = true;
  bool running = false;
  int starts = 0;
  WakeListener? _onHearing;

  /// El reconocedor del nombre. [words]: «palabra inicio fin» separadas
  /// por comas.
  void hear(String text, {bool isFinal = false, String words = ''}) =>
      _onHearing?.call((
        text: text,
        isFinal: isFinal,
        free: false,
        words: _timings(words),
      ));

  /// El reconocedor libre (frase terminada).
  void hearFree(String text, String words) => _onHearing?.call((
    text: text,
    isFinal: true,
    free: true,
    words: _timings(words),
  ));

  /// «palabra inicio fin [confianza]» (sin confianza, 1).
  static List<WakeWordTiming> _timings(String words) => [
    for (final word in words.split(','))
      if (word.trim().isNotEmpty)
        (
          word: word.trim().split(' ')[0],
          start: double.parse(word.trim().split(' ')[1]),
          end: double.parse(word.trim().split(' ')[2]),
          conf: word.trim().split(' ').length > 3
              ? double.parse(word.trim().split(' ')[3])
              : 1.0,
        ),
  ];

  @override
  Future<bool> prepare() async => ok;

  @override
  Future<bool> start(WakeListener onHearing) async {
    starts++;
    if (!ok) return false;
    _onHearing = onHearing;
    running = true;
    return true;
  }

  @override
  Future<void> stop() async {
    running = false;
    _onHearing = null;
  }
}

class _Output implements VoiceOutput {
  final said = <String>[];
  bool fail = false;
  Object? error;

  /// La próxima frase espera a esto (y falla si falla).
  Completer<void>? pending;

  @override
  Future<void> say(String text, {required VoiceLevelListener onLevel}) async {
    if (fail) throw StateError('sin red');
    if (error case final e?) throw e;
    if (pending case final p?) return p.future;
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
    bool continuous = false,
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
