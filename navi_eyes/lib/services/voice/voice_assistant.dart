import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../config/gemini_config.dart';
import '../../config/voice_config.dart';
import '../navigation/voice_guidance.dart';
import 'listening_cue.dart';
import 'recognizer_beep.dart';
import 'speech_listener.dart';
import 'voice_brain.dart';
import 'voice_commands.dart';
import 'voice_output.dart';

/// Lo que está haciendo el asistente (se ve en el indicador de voz).
enum VoiceActivity { idle, listening, thinking, speaking }

/// Una pantalla que entiende órdenes de voz.
abstract interface class VoiceCommandHandler {
  /// Nombre que se dice al llegar a la pantalla («Navegación»).
  String get voiceScreenName;

  /// Qué se puede pedir aquí, para «ayuda».
  String get voiceScreenHelp;

  /// `true` si atendió la orden; si no, se ofrece a las pantallas de abajo y
  /// a las órdenes generales.
  Future<bool> handleVoiceCommand(VoiceCommand command);
}

/// Respuesta a una pregunta del asistente. `false` = no era una respuesta,
/// tratarla como orden normal.
typedef VoiceReplyHandler = Future<bool> Function(VoiceCommand reply);

/// Asistente de voz de toda la app: escucha órdenes, habla con una sola voz
/// y le dice a la persona dónde está y qué está pasando.
///
/// La voz sale por TalkBack si está activo; si no, por Google Cloud TTS y,
/// sin Internet o sin clave, por la voz del teléfono. Nunca suenan dos a la
/// vez: cada frase nueva corta la anterior.
///
/// Con [handsFree] escucha todo el tiempo, sin tocar nada: el reconocedor de
/// Android se cierra tras cada frase o silencio y aquí se vuelve a abrir. En
/// ese modo solo reacciona cuando lo llaman por su nombre, «Mark» (así no
/// toma como orden una conversación cerca ni lo que lee TalkBack).
///
/// Con [brain] (Gemini) entiende frases libres y conversa; sin él, o si falla,
/// entiende con las reglas de [parseVoiceCommand].
class VoiceAssistant extends ChangeNotifier with WidgetsBindingObserver {
  VoiceAssistant({
    VoiceOutput? cloud,
    VoiceOutput? system,
    VoiceOutput? screenReader,
    SpeechListener? listener,
    VoiceBrain? brain,
    ListeningCue? cue,
    RecognizerBeepGuard? beepGuard,
    bool Function()? screenReaderActive,
    DateTime Function()? now,
    bool handsFree = true,
  }) : _cloud =
           cloud ?? (VoiceConfig.cloudConfigured ? CloudTtsOutput() : null),
       _system = system ?? SystemTtsOutput(),
       _screenReader = screenReader ?? ScreenReaderOutput(),
       _listener = listener ?? SpeechToTextListener(),
       _brain = brain ?? (GeminiConfig.configured ? GeminiBrain() : null),
       _cue = cue ?? AssetListeningCue(),
       _beep = beepGuard ?? const PlatformRecognizerBeepGuard(),
       _screenReaderActive = screenReaderActive ?? isScreenReaderActive,
       _now = now ?? DateTime.now,
       _handsFree = handsFree {
    WidgetsBinding.instance.addObserver(this);
  }

  final VoiceOutput? _cloud;
  final VoiceOutput _system;
  final VoiceOutput _screenReader;
  final SpeechListener _listener;
  final VoiceBrain? _brain;
  final ListeningCue _cue;
  final RecognizerBeepGuard _beep;
  final bool Function() _screenReaderActive;
  final DateTime Function() _now;

  /// Nombre del asistente (y palabra para llamarlo).
  static const name = 'Mark';

  /// Si Cloud TTS falla se usa la voz del teléfono durante este tiempo.
  static const cloudRetryAfter = Duration(minutes: 2);

  /// Una pregunta sin responder caduca.
  static const replyTimeout = Duration(seconds: 45);

  /// Con TalkBack se espera a que termine de leer el botón antes de abrir el
  /// micrófono, para no reconocer su propia voz.
  static const screenReaderMicDelay = Duration(milliseconds: 700);

  /// Pausa antes de volver a abrir el micrófono; crece si el reconocedor
  /// falla seguido (sin red, ocupado) para no insistir sin parar.
  static const resumeDelay = Duration(milliseconds: 400);
  static const maxResumeDelay = Duration(seconds: 5);

  /// «Mark», «oye Mark»… al empezar la frase, o «…, Mark» al final. El
  /// reconocedor en español lo escribe de varias formas («Marc», «Marx»).
  static final _wakeWord = RegExp(
    r'^\s*(?:(?:oye|hola|ok|okey|hey|ey|eh)[\s,]+)?'
    r'(?:mark|marc|marck|marx|marcos|mar k)\b[\s,.:;!¡¿?]*',
    caseSensitive: false,
  );
  static final _wakeWordAtEnd = RegExp(
    r'[\s,]+(?:mark|marc|marck|marx)[\s.!?]*$',
    caseSensitive: false,
  );

  /// Quita el nombre de la frase; `null` si no lo llamaron.
  static String? withoutWakeWord(String words) {
    if (_wakeWord.hasMatch(words)) return words.replaceFirst(_wakeWord, '');
    if (_wakeWordAtEnd.hasMatch(words)) {
      return words.replaceFirst(_wakeWordAtEnd, '');
    }
    return null;
  }

  VoiceActivity _activity = VoiceActivity.idle;
  VoiceActivity get activity => _activity;

  /// Intensidad de la voz o del micrófono (0–1) para el indicador.
  final level = ValueNotifier<double>(0);

  /// Lo que se está escuchando o se escuchó por última vez.
  String? get heard => _heard;
  String? _heard;

  /// Lo último que dijo el asistente (subtítulo y «repetir»).
  String? get lastSpoken => _lastSpoken;
  String? _lastSpoken;

  /// El indicador se muestra cuando ya hay una pantalla con voz (no en la
  /// bienvenida animada).
  bool get dockVisible => _handlers.isNotEmpty;

  /// Escucha continua (sin tocar la pantalla).
  bool get handsFree => _handsFree;
  bool _handsFree;

  /// Escuchando por su cuenta (no porque se tocó la barra).
  bool get listeningInBackground =>
      _activity == VoiceActivity.listening && _passive && !_wokeInSession;

  /// En la escucha continua ya se oyó «Mark» (sonó el aviso): la barra pasa a
  /// «Te escucho…» mientras termina la frase.
  bool _wokeInSession = false;

  DateTime? _cuedAt;

  /// Campanita «te escucho, habla». No se repite si acaba de sonar (p. ej.
  /// al oír «Mark» y enseguida abrir la escucha de la orden).
  Future<void> _cueListening() async {
    final now = _now();
    final last = _cuedAt;
    if (last != null && now.difference(last) < const Duration(seconds: 2)) {
      return;
    }
    _cuedAt = now;
    await _beep.unmute();
    await _cue.play();
  }

  /// En escucha continua hay que llamarlo por su nombre antes de la orden.
  bool get wakeWordRequired => _handsFree;

  /// Cómo hablarle a Mark, para el saludo y la ayuda.
  String get howToTalk => _handsFree
      ? 'Cuando me necesites, di $name y lo que quieres.'
      : 'Toca la parte de abajo de la pantalla para hablarme.';

  /// Órdenes generales (volver, abrir pantallas, ubicación). Lo define la app.
  VoiceCommandHandler? root;

  final _handlers = <_Registration>[];
  VoiceCommandHandler? get currentScreen =>
      _handlers.isEmpty ? null : _handlers.last.handler;

  int _speech = 0;
  VoiceOutput? _speaking;
  DateTime? _cloudFailedAt;
  String? _deferred;
  VoiceReplyHandler? _pendingReply;
  DateTime? _pendingSince;
  bool _screenChangeByVoice = false;

  /// Mark preguntó algo conversando: la respuesta va a Gemini.
  bool _chatFollowUp = false;

  /// Tras una pregunta de Mark (o tras llamarlo solo por su nombre) se espera
  /// la respuesta este tiempo con el micrófono abierto y el panel a la vista,
  /// aunque la persona se tome su tiempo para pensar.
  static const answerWindow = Duration(seconds: 30);
  DateTime? _answerUntil;
  Timer? _answerTimer;

  /// Mark está esperando una respuesta de la persona.
  bool get awaitingAnswer {
    final until = _answerUntil;
    return until != null && _now().isBefore(until);
  }

  void _expectAnswer() {
    _answerUntil = _now().add(answerWindow);
    _quickEnds = 0;
  }

  /// La escucha la abrió Mark tras una pregunta (no se regaña si no
  /// responden).
  bool _prompted = false;

  /// Tras hablar con Mark, durante este rato se le puede seguir hablando sin
  /// decir su nombre, como en una conversación normal.
  static const conversationWindow = Duration(seconds: 15);
  DateTime? _conversationUntil;

  /// Se está conversando con Mark (no hace falta decir su nombre).
  bool get inConversation {
    final until = _conversationUntil;
    return until != null && _now().isBefore(until);
  }

  Timer? _conversationTimer;

  void _keepConversation() {
    _conversationUntil = _now().add(conversationWindow);
    _conversationTimer?.cancel();
    if (!_handsFree) return;
    // Al cerrarse la conversación, la barra vuelve a decir «Di Mark».
    _conversationTimer = Timer(conversationWindow, () {
      if (!_disposed) notifyListeners();
    });
    notifyListeners();
  }

  bool _disposed = false;

  int _session = 0;
  bool _passive = false;
  DateTime _sessionStarted = DateTime.fromMillisecondsSinceEpoch(0);
  int _quickEnds = 0;
  Timer? _resumeTimer;
  bool _appActive = true;

  // -------------------------------------------------------------------------
  // Pantallas
  // -------------------------------------------------------------------------

  /// Registra una pantalla. Al llegar se dice [enterMessage] (si TalkBack está
  /// activo, solo cuando se llegó por voz: TalkBack ya lee la pantalla nueva).
  /// Devuelve la función para quitarla, que anuncia la pantalla de abajo.
  VoidCallback register(VoiceCommandHandler handler, {String? enterMessage}) {
    final registration = _Registration(handler);
    _handlers.add(registration);
    if (enterMessage != null && _shouldAnnounceScreen()) {
      unawaited(say(enterMessage));
    }
    _screenChangeByVoice = false;
    _notifySoon();
    return () {
      if (_disposed) return;
      final wasTop =
          _handlers.isNotEmpty && identical(_handlers.last, registration);
      _handlers.remove(registration);
      final below = currentScreen;
      if (wasTop && below != null && _shouldAnnounceScreen()) {
        unawaited(say('Volviste a ${below.voiceScreenName}.'));
      }
      _screenChangeByVoice = false;
      _notifySoon();
    };
  }

  /// Las pantallas se registran mientras se construyen o se desmontan, cuando
  /// no se puede reconstruir el árbol; se avisa justo después.
  void _notifySoon() => scheduleMicrotask(() {
    if (_disposed) return;
    notifyListeners();
    _scheduleResume();
  });

  /// La próxima pantalla se abrió por voz: se anuncia aunque haya TalkBack.
  void expectScreenChange() => _screenChangeByVoice = true;

  bool _shouldAnnounceScreen() =>
      _screenChangeByVoice || !_screenReaderActive();

  // -------------------------------------------------------------------------
  // Hablar
  // -------------------------------------------------------------------------

  /// Dice [text] y termina cuando acaba de sonar (o cuando otra frase lo
  /// interrumpe). Con [listenAfter] abre el micrófono al terminar, para
  /// responder sin buscar el botón.
  Future<void> say(String text, {bool listenAfter = false}) async {
    if (_disposed || text.trim().isEmpty) return;
    if (_activity == VoiceActivity.listening) {
      if (_passive && (_heard ?? '').trim().isEmpty) {
        // Escuchaba por su cuenta y nadie hablaba: se cierra el micrófono para
        // no oírse a sí mismo y se vuelve a abrir al terminar. Se espera a que
        // el reconocedor lo suelte: si no, en algunos teléfonos se pisan.
        await _cancelSession().timeout(
          const Duration(milliseconds: 600),
          onTimeout: () {},
        );
        if (_disposed) return;
      } else {
        // La persona está hablando: se dice al terminar de escucharla.
        _deferred = text;
        return;
      }
    }
    final id = ++_speech;
    await _speaking?.stop();
    await _stopBargeIn();
    if (id != _speech || _disposed) return;
    text = speakable(text);
    _lastSpoken = text;
    _brain?.rememberSpoken(text);
    _setActivity(VoiceActivity.speaking);
    final output = _output();
    _speaking = output;
    void onLevel(double value) {
      if (id == _speech && !_disposed && !_interrupted) level.value = value;
    }

    // Su voz debe oírse: se quita el silencio del pitido del reconocedor.
    await _beep.unmute();
    if (id != _speech || _disposed) return;
    // Mientras habla, sigue escuchando por si lo llaman («Mark, para»).
    if (_canBargeIn(output)) unawaited(_startBargeIn(id));

    try {
      await output.say(text, onLevel: onLevel);
      _engine = _engineName(output);
    } on Object catch (error) {
      if (identical(output, _cloud)) {
        _cloudFailedAt = _now();
        _engine = 'Voz del teléfono (Google Cloud falló: $error)';
        debugPrint('NAVI-EYES.Voice: Cloud TTS falló: $error');
        if (id == _speech && !_disposed) {
          _speaking = _system;
          try {
            await _system.say(text, onLevel: onLevel);
          } on Object {
            /* Sin voz: el texto sigue en pantalla. */
          }
        }
      }
    }
    if (id != _speech || _disposed) return;
    _speaking = null;
    level.value = 0;
    // El micrófono de «interrumpir» oyó la propia voz de Mark: se cierra y se
    // abre uno limpio (si no, ese eco llegaría como orden).
    await _stopBargeIn();
    if (id != _speech || _disposed) return;
    _setActivity(VoiceActivity.idle);
    if (listenAfter) {
      await _startSession(passive: false, prompted: true);
    } else {
      _scheduleResume();
    }
  }

  /// Hace una pregunta y abre el micrófono; la siguiente frase va a
  /// [onReply].
  Future<void> ask(String question, VoiceReplyHandler onReply) async {
    _pendingReply = onReply;
    _pendingSince = _now();
    _expectAnswer();
    await say(question, listenAfter: true);
  }

  bool get _hasPendingReply {
    final since = _pendingSince;
    return _pendingReply != null &&
        since != null &&
        _now().difference(since) <= replyTimeout;
  }

  /// Corta lo que se esté diciendo.
  Future<void> stopSpeaking() async {
    _speech++;
    final speaking = _speaking;
    _speaking = null;
    await speaking?.stop();
    if (_activity == VoiceActivity.speaking && !_disposed) {
      level.value = 0;
      _setActivity(VoiceActivity.idle);
      _scheduleResume();
    }
  }

  /// Cómo le fue a Gemini la última vez (para el modo técnico).
  String get brainStatus =>
      _brain?.status ?? 'Sin clave de Gemini: entiende con reglas';

  /// Qué voz sonó la última vez (para el modo técnico).
  String get engineDescription => _engine;
  String _engine = 'Todavía no ha hablado';

  String _engineName(VoiceOutput output) {
    if (identical(output, _screenReader)) return 'TalkBack';
    if (identical(output, _cloud)) {
      return 'Google Cloud · ${VoiceConfig.voiceName}';
    }
    return VoiceConfig.cloudConfigured
        ? 'Voz del teléfono (Google Cloud en pausa tras un fallo)'
        : 'Voz del teléfono (sin clave de Google Cloud)';
  }

  VoiceOutput _output() {
    if (_screenReaderActive()) return _screenReader;
    final cloud = _cloud;
    final failed = _cloudFailedAt;
    if (cloud != null &&
        (failed == null || _now().difference(failed) > cloudRetryAfter)) {
      return cloud;
    }
    return _system;
  }

  /// Voz para las indicaciones de [VoiceGuidance]: pasa por el asistente para
  /// que no se cruce con sus respuestas y se vea en el indicador.
  Speaker get guidanceSpeaker => _GuidanceSpeaker(this);

  // -------------------------------------------------------------------------
  // Escuchar
  // -------------------------------------------------------------------------

  /// Barra de voz: escucha; si ya escucha, termina; si está hablando, lo
  /// interrumpe para escuchar. Si escuchaba por su cuenta, pasa a escuchar
  /// «de frente» (responde aunque no entienda).
  Future<void> toggleListening() async {
    if (_activity == VoiceActivity.listening) {
      if (_passive) {
        _passive = false;
        unawaited(HapticFeedback.mediumImpact());
        unawaited(_cueListening());
        notifyListeners();
        return;
      }
      await _listener.stop();
    } else {
      await startListening();
    }
  }

  /// Escucha una orden ahora (botón o después de una pregunta).
  Future<void> startListening() => _startSession(passive: false);

  /// Activa o desactiva la escucha continua.
  void setHandsFree(bool value) {
    if (_disposed || value == _handsFree) return;
    _handsFree = value;
    if (!value && listeningInBackground) unawaited(_cancelSession());
    notifyListeners();
    _scheduleResume();
  }

  Future<void> _startSession({
    required bool passive,
    bool prompted = false,
    bool quiet = false,
  }) async {
    if (_disposed || _activity == VoiceActivity.listening) return;
    _resumeTimer?.cancel();
    if (passive) {
      if (_activity != VoiceActivity.idle) return;
    } else {
      _speech++;
      final speaking = _speaking;
      _speaking = null;
      await speaking?.stop();
    }
    await _stopBargeIn();
    if (_disposed || _activity == VoiceActivity.listening) return;
    final session = ++_session;
    _passive = passive;
    _prompted = prompted;
    _wokeInSession = false;
    _heard = '';
    _sessionStarted = _now();
    _setActivity(VoiceActivity.listening);
    // [quiet]: se sigue esperando la misma respuesta (sin otro aviso).
    if (!passive && !quiet) {
      unawaited(HapticFeedback.mediumImpact());
      if (_screenReaderActive()) {
        await Future<void>.delayed(screenReaderMicDelay);
        if (_disposed || session != _session) return;
      }
      // «Te escucho, habla»: suena antes de abrir el micrófono.
      await _cueListening();
      if (_disposed || session != _session) return;
    }
    // Sin «clics»: el pitido del reconocedor no suena mientras escucha.
    await _beep.mute(music: true);
    if (_disposed || session != _session) return;
    final ok = await _listener.start(
      onWords: (words) {
        if (session != _session || _activity != VoiceActivity.listening) {
          return;
        }
        _heard = words;
        if (_passive && !_wokeInSession && withoutWakeWord(words) != null) {
          // Oyó «Mark»: avisa que lo está escuchando mientras termina.
          _wokeInSession = true;
          unawaited(HapticFeedback.lightImpact());
          unawaited(_cueListening());
        }
        notifyListeners();
      },
      onLevel: (value) {
        if (session == _session && _activity == VoiceActivity.listening) {
          level.value = value;
        }
      },
      onEnd: () => _onSessionEnd(session),
    );
    if (ok) {
      _micFailures = 0;
    } else if (session == _session && !_disposed) {
      _session++;
      _micFailures++;
      _setActivity(VoiceActivity.idle);
      if (passive && _micFailures < maxMicFailures) {
        // Un fallo suelto (p. ej. justo aparecía un diálogo de Android): se
        // reintenta con calma en vez de apagar la escucha.
        _quickEnds = _micFailures + 1;
        _scheduleResume();
        return;
      }
      // Lo tocaron para hablar, o falla una y otra vez (sin permiso o sin
      // reconocedor): se explica. Solo tras varios fallos se apaga la escucha.
      if (_micFailures >= maxMicFailures) {
        _handsFree = false;
        notifyListeners();
      }
      await say(
        'No puedo usar el micrófono. Revisa que NAVI-EYES tenga permiso de '
        'micrófono en los ajustes del teléfono.',
      );
    }
  }

  /// Fallos seguidos al abrir el micrófono antes de rendirse.
  static const maxMicFailures = 3;
  int _micFailures = 0;

  void _onSessionEnd(int session) {
    if (session != _session ||
        _disposed ||
        _activity != VoiceActivity.listening) {
      return;
    }
    level.value = 0;
    final words = (_heard ?? '').trim();
    final passive = _passive;
    final prompted = _prompted;
    _passive = false;
    _prompted = false;
    if (prompted && words.isEmpty) {
      final quick =
          _now().difference(_sessionStarted) < const Duration(seconds: 2);
      _quickEnds = quick ? _quickEnds + 1 : 0;
      _setActivity(VoiceActivity.idle);
      if (awaitingAnswer && _quickEnds < 4) {
        // Mark preguntó y la persona todavía no responde (está pensando): el
        // reconocedor de Android se cierra a los pocos segundos de silencio,
        // así que se vuelve a abrir, sin otro aviso, hasta que responda.
        _answerTimer?.cancel();
        _answerTimer = Timer(const Duration(milliseconds: 250), () {
          if (_activity == VoiceActivity.idle && awaitingAnswer) {
            unawaited(
              _startSession(passive: false, prompted: true, quiet: true),
            );
          }
        });
        return;
      }
      // Pasó el tiempo sin respuesta: no se insiste ni se regaña.
      _answerUntil = null;
      _scheduleResume();
      return;
    }
    if (passive && words.isEmpty) {
      // Silencio: se vuelve a escuchar. Si se cerró enseguida (sin red o
      // reconocedor ocupado), se espera un poco más cada vez.
      final quick =
          _now().difference(_sessionStarted) < const Duration(seconds: 2);
      _quickEnds = quick ? _quickEnds + 1 : 0;
      _setActivity(VoiceActivity.idle);
      _scheduleResume();
      return;
    }
    _quickEnds = 0;
    unawaited(handleHeard(words, passive: passive));
  }

  Future<void> _cancelSession() {
    _session++;
    _passive = false;
    level.value = 0;
    _setActivity(VoiceActivity.idle);
    return _listener.cancel().catchError((Object _) {});
  }

  // -------------------------------------------------------------------------
  // Interrumpir a Mark mientras habla
  // -------------------------------------------------------------------------

  /// Hay un micrófono abierto mientras Mark habla.
  bool _bargeIn = false;

  /// Lo llamaron mientras hablaba: se calló y está escuchando la orden.
  bool _interrupted = false;
  Timer? _bargeTimer;

  /// TalkBack no se puede cortar, así que con él no se escucha mientras habla.
  bool _canBargeIn(VoiceOutput output) =>
      _handsFree && _appActive && !identical(output, _screenReader);

  Future<void> _startBargeIn(int speech) async {
    if (_disposed || _bargeIn || speech != _speech) return;
    final session = ++_session;
    _bargeIn = true;
    _interrupted = false;
    _heard = '';
    final spoken = _lastSpoken ?? '';
    // Sin el pitido, pero sin silenciar la voz de Mark (va por la música).
    await _beep.mute(music: false);
    if (_disposed || session != _session) return;
    final ok = await _listener.start(
      onWords: (words) {
        if (session != _session || _disposed) return;
        _heard = words;
        if (_interrupted) {
          notifyListeners();
          return;
        }
        if (!isCalledOverSpeech(words, spoken)) return;
        // ¡Lo llamaron! Se calla al instante y escucha el resto de la frase.
        _interrupted = true;
        _speech++;
        final speaking = _speaking;
        _speaking = null;
        unawaited(speaking?.stop());
        level.value = 0;
        _passive = true;
        _wokeInSession = true;
        unawaited(_cueListening());
        _setActivity(VoiceActivity.listening);
      },
      onLevel: (value) {
        if (session == _session && _interrupted) level.value = value;
      },
      onEnd: () {
        if (session != _session || _disposed) return;
        _bargeIn = false;
        if (_interrupted) {
          _interrupted = false;
          _passive = false;
          level.value = 0;
          // Lo anterior al nombre es el eco de Mark; cuenta lo que sigue.
          final order = textAfterWakeWord(_heard ?? '');
          unawaited(handleHeard('$name $order', passive: true));
        } else if (_activity == VoiceActivity.speaking && speech == _speech) {
          // El reconocedor se cerró solo (una pausa al hablar): se reabre.
          _bargeTimer = Timer(
            const Duration(milliseconds: 300),
            () => unawaited(_startBargeIn(speech)),
          );
        }
      },
    );
    if (!ok && session == _session) _bargeIn = false;
  }

  Future<void> _stopBargeIn() async {
    _bargeTimer?.cancel();
    if (!_bargeIn || _interrupted) return;
    _bargeIn = false;
    _session++;
    await _listener
        .cancel()
        .catchError((Object _) {})
        .timeout(const Duration(milliseconds: 600), onTimeout: () {});
  }

  void _scheduleResume() {
    _resumeTimer?.cancel();
    if (!_handsFree && _activity == VoiceActivity.idle) {
      // Sin escucha continua no se deja nada silenciado.
      unawaited(_beep.unmute());
    }
    if (!_handsFree ||
        _disposed ||
        !_appActive ||
        !dockVisible ||
        _activity != VoiceActivity.idle) {
      return;
    }
    final factor = 1 << math.min(_quickEnds, 4);
    final delay = Duration(
      milliseconds: math.min(
        resumeDelay.inMilliseconds * factor,
        maxResumeDelay.inMilliseconds,
      ),
    );
    _resumeTimer = Timer(delay, () {
      if (_activity == VoiceActivity.idle) {
        unawaited(_startSession(passive: true));
      }
    });
  }

  /// Procesa una frase escuchada (público para los tests). [passive] = se
  /// oyó escuchando por su cuenta: cuenta si lo llamaron («Mark…») o si se
  /// está conversando con él; lo demás es una conversación cerca.
  Future<void> handleHeard(String words, {bool passive = false}) async {
    if (_disposed) return;
    final called = withoutWakeWord(words);
    final conversing = inConversation;
    if (passive && called == null && !conversing) {
      _ignore();
      return;
    }
    final text = called ?? words;
    _heard = words;
    _setActivity(VoiceActivity.thinking);
    if (text.trim().isEmpty) {
      if (called != null) {
        // Solo lo llamaron («Mark», «oye Mark»): suena la campanita y espera
        // en silencio a que la persona diga lo que necesita.
        _setActivity(VoiceActivity.idle);
        _expectAnswer();
        await _startSession(passive: false, prompted: true);
        _keepConversation();
      } else if (!passive) {
        await say(
          _handsFree
              ? 'No te escuché bien. ¿Me lo repites?'
              : 'No te escuché. Toca la parte de abajo e intenta de nuevo.',
        );
      }
    } else {
      // Ya respondió (o dijo otra cosa): se deja de esperar la respuesta.
      _answerUntil = null;
      _answerTimer?.cancel();
      final command = await _understand(text);
      if (passive && called == null && command.intent == VoiceIntent.unknown) {
        // En plena conversación, algo que no es para Mark (alguien al lado):
        // se ignora sin interrumpir.
        _ignore();
        return;
      }
      await _dispatch(command);
      _keepConversation();
    }
    if (_disposed) return;
    if (_activity == VoiceActivity.thinking) _setActivity(VoiceActivity.idle);
    final deferred = _deferred;
    _deferred = null;
    if (deferred != null && _activity == VoiceActivity.idle) {
      await say(deferred);
    } else {
      _scheduleResume();
    }
  }

  /// Gemini entiende la frase con el contexto de la pantalla; si no está o
  /// falla, las reglas. Una orden obvia («volver») no espera a Gemini: las
  /// reglas la entienden igual y responde al instante.
  Future<VoiceCommand> _understand(String text, {bool askBrain = false}) async {
    final byRules = parseVoiceCommand(text);
    final brain = _brain;
    final followUp = _chatFollowUp || askBrain;
    _chatFollowUp = false;
    if (brain == null || (!followUp && _isObvious(byRules))) return byRules;
    final screen = currentScreen;
    final understood = await brain.understand(
      text,
      VoiceContext(
        screen: screen?.voiceScreenName ?? 'Inicio',
        screenHelp: screen?.voiceScreenHelp ?? '',
        pendingQuestion: _hasPendingReply ? _lastSpoken : null,
      ),
    );
    // «Deja de escuchar» apaga la escucha continua: solo si la persona lo
    // pidió con esas palabras. Si Gemini lo dedujo de una despedida («gracias,
    // ya terminé»), Mark responde amable y sigue atento.
    if (understood?.intent == VoiceIntent.stopHandsFree &&
        byRules.intent != VoiceIntent.stopHandsFree) {
      return VoiceCommand(
        VoiceIntent.chat,
        text,
        reply:
            understood?.reply ??
            '¡Con mucho gusto! Aquí estaré cuando me necesites: solo di Mark.',
      );
    }
    return understood ?? byRules;
  }

  /// Frases cortas que las reglas entienden sin dudas.
  bool _isObvious(VoiceCommand command) =>
      command.intent != VoiceIntent.unknown &&
      command.intent != VoiceIntent.navigateTo &&
      normalizeSpeech(command.raw).trim().split(RegExp(r'\s+')).length <= 3;

  void _ignore() {
    _setActivity(VoiceActivity.idle);
    final deferred = _deferred;
    _deferred = null;
    if (deferred != null) {
      unawaited(say(deferred));
    } else {
      _scheduleResume();
    }
  }

  Future<void> _dispatch(VoiceCommand command) async {
    final reply = _pendingReply;
    final pending = _hasPendingReply;
    _pendingReply = null;
    if (reply != null && pending && await reply(command)) return;
    final screen = currentScreen;
    switch (command.intent) {
      case VoiceIntent.help:
        await say(
          [
            ?screen?.voiceScreenHelp,
            'En cualquier momento puedes decir: dónde estoy, en qué pantalla '
                'estoy, repetir, volver, inicio o ayuda.',
            _handsFree
                ? 'Te escucho siempre; si quieres que pare, di: deja de '
                      'escuchar.'
                : 'Para que te escuche siempre, di: escucha siempre.',
          ].join(' '),
        );
        return;
      case VoiceIntent.whichScreen:
        await say(
          screen == null
              ? 'Estás en NAVI-EYES.'
              : 'Estás en ${screen.voiceScreenName}. Di ayuda para escuchar '
                    'lo que puedes hacer aquí.',
        );
        return;
      case VoiceIntent.hush:
        // Ya se calló al oír su nombre; no hace falta decir nada.
        await stopSpeaking();
        return;
      case VoiceIntent.chat:
        final reply = command.reply ?? '¿En qué te ayudo?';
        // Si Mark terminó preguntando, se escucha la respuesta sin tener que
        // volver a decir su nombre, y la entiende Gemini (que tiene el hilo).
        _chatFollowUp = reply.trim().endsWith('?');
        if (_chatFollowUp) _expectAnswer();
        await say(reply, listenAfter: _chatFollowUp);
        return;
      case VoiceIntent.stopHandsFree:
        setHandsFree(false);
        await say(
          'Listo, dejo de escuchar. Para hablarme, toca la parte de abajo de '
          'la pantalla. Si quieres que vuelva a escuchar siempre, dime: '
          'escucha siempre.',
        );
        return;
      case VoiceIntent.startHandsFree:
        setHandsFree(true);
        await say('Listo, te escucho todo el tiempo. $howToTalk');
        return;
      default:
    }
    for (final registration in _handlers.reversed.toList()) {
      if (_disposed) return;
      if (await registration.handler.handleVoiceCommand(command)) return;
    }
    if (await root?.handleVoiceCommand(command) ?? false) return;
    switch (command.intent) {
      case VoiceIntent.repeat:
        await say(_lastSpoken ?? 'Todavía no he dicho nada.');
      case VoiceIntent.yes ||
          VoiceIntent.no ||
          VoiceIntent.next ||
          VoiceIntent.choose ||
          VoiceIntent.cancel:
        await say('Cuéntame qué necesitas y te ayudo.');
      default:
        await say(
          command.reply ??
              'Perdona, no te entendí bien. ¿Me lo dices de otra forma?',
        );
    }
  }

  void _setActivity(VoiceActivity value) {
    if (_disposed) return;
    _activity = value;
    notifyListeners();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        _appActive = true;
        _scheduleResume();
      case AppLifecycleState.paused ||
          AppLifecycleState.hidden ||
          AppLifecycleState.detached:
        // Android no deja usar el micrófono en segundo plano.
        _appActive = false;
        _resumeTimer?.cancel();
        _answerTimer?.cancel();
        _answerUntil = null;
        unawaited(_beep.unmute());
        unawaited(_stopBargeIn());
        if (_activity == VoiceActivity.listening) unawaited(_cancelSession());
      case AppLifecycleState.inactive:
      // Diálogos del sistema (como el de permisos): no se toca nada.
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _speech++;
    _session++;
    _resumeTimer?.cancel();
    _bargeTimer?.cancel();
    _conversationTimer?.cancel();
    _answerTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_listener.cancel());
    unawaited(_cloud?.dispose());
    unawaited(_system.dispose());
    unawaited(_screenReader.dispose());
    unawaited(_cue.dispose());
    // Los volúmenes silenciados los restaura Android al pausar o cerrar la app
    // (MainActivity), así que aquí no hace falta.
    level.dispose();
    super.dispose();
  }
}

/// Formas en que el reconocedor escribe «Mark».
const _wakeTokens = {'mark', 'marc', 'marck', 'marx', 'marcos'};

List<String> _tokens(String text) =>
    normalizeSpeech(text).split(' ').where((t) => t.isNotEmpty).toList();

/// Mientras Mark habla, el micrófono también oye su voz. ¿Lo llamaron de
/// verdad o es el eco de lo que dice («Hola, soy Mark»)? Cuenta como llamado
/// si [heard] tiene el nombre y: Mark no lo dice en [spoken], o se oyó más
/// veces de las que lo dice, o tras el nombre viene algo que Mark no dijo.
bool isCalledOverSpeech(String heard, String spoken) {
  final heardTokens = _tokens(heard);
  final last = heardTokens.lastIndexWhere(_wakeTokens.contains);
  if (last < 0) return false;
  final spokenTokens = _tokens(spoken);
  final spokenWakes = spokenTokens.where(_wakeTokens.contains).length;
  if (spokenWakes == 0) return true;
  final heardWakes = heardTokens.where(_wakeTokens.contains).length;
  if (heardWakes > spokenWakes) return true;
  final said = spokenTokens.toSet();
  return heardTokens.skip(last + 1).any((t) => !said.contains(t));
}

/// Lo que se dijo después del último «Mark» (lo anterior es el eco).
String textAfterWakeWord(String heard) {
  final words = heard.trim().split(RegExp(r'\s+'));
  final last = words.lastIndexWhere(
    (w) => _wakeTokens.contains(normalizeSpeech(w).trim()),
  );
  return last < 0 ? heard : words.skip(last + 1).join(' ');
}

class _Registration {
  _Registration(this.handler);
  final VoiceCommandHandler handler;
}

class _GuidanceSpeaker implements Speaker {
  _GuidanceSpeaker(this._voice);
  final VoiceAssistant _voice;

  @override
  Future<void> speak(String text) => _voice.say(text);

  @override
  Future<void> stop() => _voice.stopSpeaking();

  /// El asistente es de toda la app; la pantalla no lo cierra.
  @override
  Future<void> dispose() async {}
}

/// Da acceso al [VoiceAssistant] desde cualquier pantalla.
class VoiceScope extends InheritedNotifier<VoiceAssistant> {
  const VoiceScope({
    super.key,
    required VoiceAssistant voice,
    required super.child,
  }) : super(notifier: voice);

  /// Se reconstruye cuando cambia el estado del asistente.
  static VoiceAssistant? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<VoiceScope>()?.notifier;

  /// Sin suscribirse (para `initState` y callbacks).
  static VoiceAssistant? read(BuildContext context) =>
      context.getInheritedWidgetOfExactType<VoiceScope>()?.notifier;
}
