import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../config/gemini_config.dart';
import '../../config/voice_config.dart';
import '../communication/announcement.dart';
import '../communication/speech_arbiter.dart';
import '../hazard/automatic_speech.dart';
import '../navigation/voice_guidance.dart';
import 'listening_cue.dart';
import 'recognizer_beep.dart';
import 'speech_listener.dart';
import 'clock_answers.dart';
import 'voice_brain.dart';
import 'voice_commands.dart';
import 'voice_output.dart';
import 'wake_detector.dart';
import 'wake_word.dart';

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
/// ese modo solo reacciona cuando lo llaman por su nombre, «Ethan» (así no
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
    WakeDetector? wakeDetector,
  }) : _wakeDetector =
           wakeDetector ?? (listener == null ? PlatformWakeDetector() : null),
       _cloud =
           cloud ??
           (VoiceConfig.cloudConfigured
               ? CloudTtsOutput(store: FileSpeechAudioStore())
               : null),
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
    // La primera vez copia el modelo del detector: mejor antes de necesitarlo.
    unawaited(_wakeDetector?.prepare());
  }

  /// Detector de «Ethan» dentro del teléfono (con cancelador de eco). Sin él
  /// (o si no arranca), la escucha de fondo usa el reconocedor de Google. Con
  /// un [SpeechListener] inyectado (tests) no hay detector salvo que se pase.
  final WakeDetector? _wakeDetector;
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
  static const name = 'Ethan';

  /// Si Cloud TTS falla se usa la voz del teléfono durante este tiempo (corto:
  /// la voz de Ethan vuelve en cuanto regresa la red).
  static const cloudRetryAfter = Duration(seconds: 30);

  /// Una pregunta sin responder caduca.
  static const replyTimeout = Duration(seconds: 45);

  /// Con TalkBack se espera a que termine de leer el botón antes de abrir el
  /// micrófono, para no reconocer su propia voz.
  static const screenReaderMicDelay = Duration(milliseconds: 700);

  /// Pausa antes de volver a abrir el micrófono; crece si el reconocedor
  /// falla seguido (sin red, ocupado) para no insistir sin parar.
  static const resumeDelay = Duration(milliseconds: 400);

  /// Tras «cállate», la cámara no narra durante este rato (los peligros y el
  /// semáforo se siguen avisando).
  static const hushNarrationFor = Duration(minutes: 2);
  static const maxResumeDelay = Duration(seconds: 5);

  /// Quita el nombre de la frase («Ethan…», «oye Ethan…», «eh, Ethan…» o
  /// «…, Ethan»); `null` si no lo llamaron. Ver [stripWakeWord].
  static String? withoutWakeWord(String words) => stripWakeWord(words);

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

  /// Lo último que dijo, escrito como se lee («Ethan», no «Itan»): el
  /// subtítulo de la pantalla.
  String? get lastShown => _lastShown ?? _lastSpoken;
  String? _lastShown;

  /// El indicador se muestra cuando ya hay una pantalla con voz (no en la
  /// bienvenida animada).
  bool get dockVisible => _handlers.isNotEmpty;

  /// Escucha continua (sin tocar la pantalla).
  bool get handsFree => _handsFree;
  bool _handsFree;

  /// Escuchando por su cuenta (no porque se tocó la barra).
  bool get listeningInBackground =>
      _activity == VoiceActivity.listening && _passive && !_wokeInSession;

  /// En la escucha continua ya se oyó «Ethan» (sonó el aviso): la barra pasa a
  /// «Te escucho…» mientras termina la frase.
  bool _wokeInSession = false;

  DateTime? _cuedAt;

  /// Campanita «te escucho, habla». No se repite si acaba de sonar (p. ej.
  /// al oír «Ethan» y enseguida abrir la escucha de la orden).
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

  /// Cómo hablarle a Ethan, para el saludo y la ayuda.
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

  /// Ethan preguntó algo conversando: la respuesta va a Gemini.
  bool _chatFollowUp = false;

  /// Tras una pregunta de Ethan (o tras llamarlo solo por su nombre) se espera
  /// la respuesta este tiempo con el micrófono abierto y el panel a la vista,
  /// aunque la persona se tome su tiempo para pensar.
  static const answerWindow = Duration(seconds: 30);
  DateTime? _answerUntil;
  Timer? _answerTimer;

  /// Ethan está esperando una respuesta de la persona.
  bool get awaitingAnswer {
    final until = _answerUntil;
    return until != null && _now().isBefore(until);
  }

  void _expectAnswer() {
    _answerUntil = _now().add(answerWindow);
    _quickEnds = 0;
  }

  /// La escucha la abrió Ethan tras una pregunta (no se regaña si no
  /// responden).
  bool _prompted = false;

  /// Tras hablar con Ethan, durante este rato se le puede seguir hablando sin
  /// decir su nombre, como en una conversación normal.
  static const conversationWindow = Duration(seconds: 15);
  DateTime? _conversationUntil;

  /// Se está conversando con Ethan (no hace falta decir su nombre).
  bool get inConversation {
    final until = _conversationUntil;
    return until != null && _now().isBefore(until);
  }

  Timer? _conversationTimer;

  void _keepConversation() {
    _conversationUntil = _now().add(conversationWindow);
    _conversationTimer?.cancel();
    if (!_handsFree) return;
    // Al cerrarse la conversación, la barra vuelve a decir «Di Ethan».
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

  /// Turno de la orden que se está atendiendo: cada frase nueva de la persona
  /// abre uno y deja obsoletos los anteriores.
  int get turn => _turn;
  int _turn = 0;

  /// El único canal de voz: todo lo que se dice pasa por aquí ([say]) y él
  /// decide cuándo suena según su prioridad.
  late final SpeechArbiter speech = SpeechArbiter(
    speak: _speakNow,
    haptics: _vibrate,
    now: _now,
  );

  static Future<void> _vibrate(AlertHaptic haptic) => switch (haptic) {
    AlertHaptic.heavy => HapticFeedback.heavyImpact(),
    AlertHaptic.medium => HapticFeedback.mediumImpact(),
  };

  /// Dice [text] y termina cuando acaba de sonar (o cuando otra frase lo
  /// interrumpe o se descarta). Con [listenAfter] abre el micrófono al
  /// terminar, para responder sin buscar el botón. Con [turn], solo si ese
  /// turno sigue vigente: la respuesta tardía a una orden anterior ya no se
  /// dice.
  ///
  /// Por defecto es una respuesta a la persona
  /// ([AnnouncementPriority.response]); las indicaciones de la ruta y los
  /// avisos de la cámara llegan con su propia prioridad ([speech]).
  Future<void> say(
    String text, {
    bool listenAfter = false,
    int? turn,
    AnnouncementPriority priority = AnnouncementPriority.response,
    AnnouncementKind? kind,
    String? dedupKey,
  }) async {
    if (_disposed || text.trim().isEmpty) return;
    if (turn != null && turn != _turn) return;
    await speech.submit(
      Announcement(
        message: text,
        priority: priority,
        kind: kind,
        dedupKey: dedupKey,
        listenAfter: listenAfter,
        turn: turn,
        createdAt: _now(),
      ),
    );
  }

  /// Hace sonar [text] ya (lo llama [speech] cuando le toca turno).
  Future<void> _speakNow(
    String text, {
    required bool listenAfter,
    int? turn,
  }) async {
    if (_disposed || text.trim().isEmpty) return;
    if (turn != null && turn != _turn) return;
    if (_wakePending) {
      // Lo acaban de llamar y la persona sigue hablando: se dice después.
      _deferred = text;
      return;
    }
    if (_activity == VoiceActivity.listening) {
      if (_passive && (!_wokeInSession || (_heard ?? '').trim().isEmpty)) {
        // Escuchaba por su cuenta y nadie le hablaba a Ethan (silencio o ruido
        // de fondo sin su nombre): se cierra el micrófono para no oírse a sí
        // mismo y se vuelve a abrir al terminar. La escucha de fondo ya no se
        // corta cada pocos segundos, así que una conversación cerca no debe
        // retrasar un aviso. Se espera a que el reconocedor lo suelte: si no,
        // en algunos teléfonos se pisan.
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
    // El micrófono de «interrumpir» sigue abierto de una frase a la otra:
    // cerrarlo y abrirlo en cada frase hacía fallar al reconocedor de Android
    // y cortaba lo que la persona estaba diciendo («cállate»).
    if (id != _speech || _disposed) return;
    _lastShown = text;
    text = speakable(text);
    _lastSpoken = text;
    final spokeUntil = _spokeUntil;
    final recentlySpoke =
        spokeUntil != null &&
        _now().difference(spokeUntil) < const Duration(seconds: 2);
    _bargeSpoken = _bargeIn || recentlySpoke ? '$_bargeSpoken $text' : text;
    _setActivity(VoiceActivity.speaking);
    // Un aviso cuyo audio no se trajo antes (p. ej. «2 personas y una silla»)
    // espera un momento a la voz de Ethan: una frase corta llega en menos de
    // un segundo. Solo si no llega a tiempo suena la del teléfono.
    await _awaitUrgentAudio(text);
    if (id != _speech || _disposed) return;
    final output = _output(text);
    _speaking = output;
    void onLevel(double value) {
      if (id == _speech && !_disposed && !_interrupted) level.value = value;
    }

    // Su voz debe oírse: se quita el silencio del pitido del reconocedor.
    await _beep.unmute();
    if (id != _speech || _disposed) return;
    // Mientras habla, sigue escuchando por si lo llaman («Ethan, para»): con
    // el detector del teléfono (con cancelador de eco) o, si no está, con el
    // reconocedor de Google.
    if (_canBargeIn(output)) {
      unawaited(_wakeUsable ? _startWake() : _startBargeIn(id));
    }

    try {
      await output.say(text, onLevel: onLevel);
      _engine = _engineName(output);
      _logEngine(output);
    } on Object catch (error) {
      // Si otra frase ya la reemplazó (un aviso de obstáculo o el semáforo),
      // el error es de la frase cortada: no se cambia de voz por eso.
      if (identical(output, _cloud) && id == _speech && !_disposed) {
        // Solo un fallo de Google (red, clave, cuota) pone la voz del teléfono
        // un rato; si falló el reproductor, la siguiente frase vuelve a Ethan.
        if (error is! TtsPlaybackException) _cloudFailedAt = _now();
        _engine = 'Voz del teléfono (Google Cloud falló: $error)';
        debugPrint('NAVI-EYES.Voice: Cloud TTS falló: $error');
        debugPrint(
          'NAVI-EYES.Voice: motor=FlutterTTS (respaldo: falló GoogleCloudTTS)',
        );
        _speaking = _system;
        try {
          await _system.say(text, onLevel: onLevel);
        } on Object {
          /* Sin voz: el texto sigue en pantalla. */
        }
      }
    }
    if (id != _speech || _disposed) return;
    _speaking = null;
    _spokeUntil = _now();
    level.value = 0;
    // El micrófono de «interrumpir» oyó la propia voz de Ethan: se cierra y se
    // abre uno limpio (si no, ese eco llegaría como orden). Si enseguida viene
    // otra frase, sigue abierto: lo cierra la escucha de fondo al empezar.
    if (!_handsFree || !_appActive || !dockVisible || listenAfter) {
      await _stopBargeIn();
      await _stopWake();
    }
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

  /// Corta lo que se esté diciendo (y lo que esperaba turno).
  Future<void> stopSpeaking() async {
    speech.silence();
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

  /// Diagnóstico para la prueba en el teléfono (`adb logcat` o `flutter
  /// logs`): qué motor habló. Nunca registra claves ni lo que se dijo.
  void _logEngine(VoiceOutput output) {
    final engine = identical(output, _screenReader)
        ? 'TalkBack'
        : identical(output, _cloud)
        ? 'GoogleCloudTTS voz=${VoiceConfig.voiceName} '
              'idioma=${VoiceConfig.languageCode} '
              'velocidad=${VoiceConfig.speakingRate} clave=GOOGLE_TTS_API_KEY'
        : _cloud == null
        ? 'FlutterTTS (sin GOOGLE_TTS_API_KEY)'
        : 'FlutterTTS (Google Cloud en pausa tras un fallo)';
    debugPrint('NAVI-EYES.Voice: motor=$engine');
  }

  String _engineName(VoiceOutput output) {
    if (identical(output, _screenReader)) return 'TalkBack';
    if (identical(output, _cloud)) {
      return 'Google Cloud · ${VoiceConfig.voiceName}';
    }
    return VoiceConfig.cloudConfigured
        ? 'Voz del teléfono (Google Cloud en pausa tras un fallo)'
        : 'Voz del teléfono (sin clave de Google Cloud)';
  }

  /// Cuánto espera un aviso a que llegue el audio de Ethan.
  static const urgentAudioWait = Duration(milliseconds: 1200);

  Future<void> _awaitUrgentAudio(String text) async {
    final cloud = _cloud;
    final failed = _cloudFailedAt;
    if (cloud is! PreparedSpeech ||
        _screenReaderActive() ||
        !speech.speakingUrgent ||
        (failed != null && _now().difference(failed) <= cloudRetryAfter)) {
      return;
    }
    final prepared = cloud as PreparedSpeech;
    if (prepared.isReady(text)) return;
    await prepared.prepare([text]).timeout(urgentAudioWait, onTimeout: () {});
  }

  VoiceOutput _output(String text) {
    if (_screenReaderActive()) return _screenReader;
    final cloud = _cloud;
    final failed = _cloudFailedAt;
    if (cloud != null &&
        (failed == null || _now().difference(failed) > cloudRetryAfter)) {
      // Un aviso de peligro no espera a la red: si su audio no está listo,
      // suena con la voz del teléfono (de hombre, ver [pickMalePhoneVoice]) y
      // se prepara para la próxima vez. El semáforo y los avisos comunes ya
      // se traen al arrancar ([prepareSpeech]) y quedan guardados.
      if (cloud is PreparedSpeech &&
          speech.speakingUrgent &&
          !(cloud as PreparedSpeech).isReady(text)) {
        unawaited((cloud as PreparedSpeech).prepare([text]));
        return _system;
      }
      return cloud;
    }
    return _system;
  }

  /// Trae de antemano el audio de [texts] con la voz de Ethan (los avisos de
  /// peligro más comunes), para que suenen al instante.
  void prepareSpeech(Iterable<String> texts) {
    final cloud = _cloud;
    if (cloud is! PreparedSpeech) return;
    unawaited(
      _prepareWithRetry(
        cloud as PreparedSpeech,
        texts.map(speakable).toList(),
        0,
      ),
    );
  }

  /// Sin red (o con un error suelto de Google) la precarga se detiene; lo que
  /// faltó se vuelve a intentar un poco después, unas pocas veces.
  Future<void> _prepareWithRetry(
    PreparedSpeech cloud,
    List<String> texts,
    int attempt,
  ) async {
    await cloud.prepare(texts);
    if (_disposed || attempt >= 3) return;
    final missing = [
      for (final text in texts)
        if (!cloud.isReady(text)) text,
    ];
    if (missing.isEmpty) return;
    _prepareRetry?.cancel();
    _prepareRetry = Timer(
      Duration(seconds: 20 * (attempt + 1)),
      () => unawaited(_prepareWithRetry(cloud, missing, attempt + 1)),
    );
  }

  Timer? _prepareRetry;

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
    if (!value) unawaited(_stopWake());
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
    // Esperando «Ethan» (fuera de una conversación): escucha el detector del
    // teléfono. Lo demás usa el reconocedor de Google, que no puede compartir
    // el micrófono con él. Sin Google (sin Internet), siempre el detector.
    if (passive &&
        _wakeUsable &&
        (_googleOffline || (!inConversation && !awaitingAnswer))) {
      if (_activity == VoiceActivity.idle) await _startWake();
      return;
    }
    await _stopWake();
    if (_disposed || _activity == VoiceActivity.listening) return;
    if (passive) {
      if (_activity != VoiceActivity.idle) return;
    } else {
      // La persona va a hablar (tocó la barra): lo que esperaba turno ya no
      // corresponde. Tras una pregunta de Ethan, la cola sigue igual.
      if (!prompted) speech.silence();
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
    _sessionSound = false;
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
        // Google a veces cierra con un texto final vacío después de haber
        // escrito la frase: se conserva lo que ya había escrito.
        if (words.trim().isEmpty && (_heard ?? '').trim().isNotEmpty) return;
        _heard = words;
        if (_passive && !_wokeInSession && withoutWakeWord(words) != null) {
          // Oyó «Ethan»: avisa que lo está escuchando mientras termina.
          _wokeInSession = true;
          unawaited(HapticFeedback.lightImpact());
          unawaited(_cueListening());
        }
        // Una orden (o lo que sigue a «Ethan»): si el texto deja de cambiar,
        // la persona terminó.
        if (!_passive || _wokeInSession) _armEndpoint(session, words);
        notifyListeners();
      },
      onLevel: (value) {
        if (session == _session && _activity == VoiceActivity.listening) {
          level.value = value;
          if (value > _soundLevel) _sessionSound = true;
        }
      },
      onEnd: () => _onSessionEnd(session),
      // De fondo, esperando «Ethan»: sin cortarse a los 3 s de silencio.
      continuous: passive,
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

  /// Nivel del micrófono a partir del cual llegó audio a la sesión.
  static const _soundLevel = 0.05;

  /// La sesión recibió audio: si se cerró rápido fue por ruido sin palabras
  /// (el reconocedor funciona), no porque falle; se reabre sin esperar más.
  bool _sessionSound = false;
  int _micFailures = 0;

  void _onSessionEnd(int session) {
    if (session != _session ||
        _disposed ||
        _activity != VoiceActivity.listening) {
      return;
    }
    _disarmEndpoint();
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
      if (quick && !_sessionSound && _quickEnds >= 2 && _wakeUsable) {
        // Se cerró dos veces enseguida sin recibir audio: el reconocedor de
        // Google no está disponible (en la tablet sin Internet daba
        // `error_language_unavailable` a los 0,1 s). La pregunta la escucha
        // el detector del teléfono.
        _googleOfflineUntil = _now().add(googleOfflineFor);
        if (kDebugMode) {
          debugPrint(
            'NAVI-EYES.Wake: Google no disponible; escucha el detector',
          );
        }
        _answerTimer?.cancel();
        _answerUntil = null;
        _askWithDetector();
        return;
      }
      if (awaitingAnswer && _quickEnds < 4) {
        // Ethan preguntó y la persona todavía no responde (está pensando): el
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
      // Silencio: se vuelve a escuchar. Si se cerró enseguida sin recibir
      // audio (sin red o reconocedor ocupado), se espera un poco más cada vez;
      // si oyó ruido, se reabre enseguida para no perderse un «Ethan».
      final quick =
          _now().difference(_sessionStarted) < const Duration(seconds: 2) &&
          !_sessionSound;
      _quickEnds = quick ? _quickEnds + 1 : 0;
      _setActivity(VoiceActivity.idle);
      _scheduleResume();
      return;
    }
    _quickEnds = 0;
    // Si en esta frase ya se oyó el nombre (sonó la campanita), cuenta como
    // dirigida a Ethan aunque el texto final del reconocedor lo cambie.
    unawaited(handleHeard(words, passive: passive, woke: _wokeInSession));
  }

  /// Si el texto que se está escuchando no cambia en este tiempo, la persona
  /// terminó de hablar. El reconocedor de Android tardaba de 1,6 a 4 s en dar
  /// el texto final tras la última palabra (medido en el S24 FE); así Ethan
  /// empieza a responder al segundo.
  static const endpointSilence = Duration(seconds: 1);
  Timer? _endpointTimer;
  String _endpointWords = '';

  void _armEndpoint(int session, String words) {
    final text = words.trim();
    // El mismo texto repetido no reinicia la cuenta.
    if (text.isEmpty || text == _endpointWords) return;
    _endpointWords = text;
    _endpointTimer?.cancel();
    _endpointTimer = Timer(endpointSilence, () {
      if (session != _session ||
          _disposed ||
          _activity != VoiceActivity.listening) {
        return;
      }
      // Pide el texto final ya (llega con lo escuchado hasta ahora).
      unawaited(_listener.stop());
    });
  }

  void _disarmEndpoint() {
    _endpointTimer?.cancel();
    _endpointTimer = null;
    _endpointWords = '';
  }

  Future<void> _cancelSession() {
    _disarmEndpoint();
    _session++;
    _passive = false;
    level.value = 0;
    _setActivity(VoiceActivity.idle);
    return _listener.cancel().catchError((Object _) {});
  }

  // -------------------------------------------------------------------------
  // Detector de «Ethan» en el teléfono
  // -------------------------------------------------------------------------

  /// El detector está escuchando.
  bool _wakeOn = false;

  /// Se pidió que escuche (se apaga al pedir parar, aunque aún esté
  /// arrancando).
  bool _wakeWanted = false;

  /// El detector no arrancó (sin modelo o sin permiso): hasta entonces se usa
  /// el reconocedor de Google, como antes.
  DateTime? _wakeRetryAt;
  static const wakeRetryAfter = Duration(seconds: 30);

  /// Ya se atendió el llamado de esta frase: se ignora el resto de la frase.
  bool _wakeHandled = false;

  /// Lo oyó llamar en una frase que aún no termina: se espera al final para
  /// saber si dijo algo más («Ethan, abre la cámara») o solo el nombre.
  bool _wakePending = false;

  /// Terminó la frase del nombre ([_wakeEnd]: cuándo terminó el nombre, en el
  /// reloj del detector; [_wakeRest]: lo que oyó después el reconocedor del
  /// nombre, p. ej. «para»).
  bool _wakeEnded = false;
  double? _wakeEnd;
  String _wakeRest = '';
  Timer? _wakeTimer;

  /// Últimas frases del reconocedor libre, para saber qué se pidió tras el
  /// nombre.
  final _freeHeard = <WakeHearing>[];

  /// Tras oír el nombre, cuánto se espera a que termine la frase.
  static const wakeFinalTimeout = Duration(seconds: 4);

  /// Tras terminar la frase del nombre, cuánto se espera al reconocedor
  /// libre.
  static const wakeFreeTimeout = Duration(milliseconds: 1200);

  bool get _wakeUsable {
    if (_wakeDetector == null || !_handsFree || !_appActive) return false;
    final retryAt = _wakeRetryAt;
    return retryAt == null || !_now().isBefore(retryAt);
  }

  Future<void> _startWake() async {
    final detector = _wakeDetector;
    if (detector == null || _disposed || _wakeWanted) return;
    _wakeWanted = true;
    _wakeHandled = false;
    _wakePending = false;
    _freeHeard.clear();
    final ok = await detector.start(_onWakeHearing);
    if (!_wakeWanted || _disposed) return;
    if (!ok) {
      _wakeWanted = false;
      _wakeRetryAt = _now().add(wakeRetryAfter);
      if (kDebugMode) {
        debugPrint('NAVI-EYES.Wake: el detector no arrancó; uso Google');
      }
      if (_activity == VoiceActivity.idle) _scheduleResume();
      return;
    }
    _wakeOn = true;
  }

  Future<void> _stopWake() async {
    final detector = _wakeDetector;
    _wakeTimer?.cancel();
    _wakePending = false;
    if (detector == null || !_wakeWanted) return;
    _wakeWanted = false;
    _wakeOn = false;
    await detector.stop();
  }

  void _onWakeHearing(WakeHearing hearing) {
    if (_disposed || !_wakeOn) return;
    if (hearing.free) {
      if (!hearing.isFinal) return;
      if (!_wakePending && _detectorQuestionOpen) {
        final question = hearing.text.trim();
        if (question.isNotEmpty) {
          _detectorQuestionUntil = null;
          if (kDebugMode) {
            debugPrint('NAVI-EYES.Wake: pregunta por el detector="$question"');
          }
          unawaited(handleHeard('$name $question', passive: true));
          return;
        }
      }
      _freeHeard.add(hearing);
      if (_freeHeard.length > 4) _freeHeard.removeAt(0);
      if (_wakePending) _tryAnswerWake();
      return;
    }
    final text = detectorText(hearing.text);
    if (_wakeHandled) {
      // El resto de una frase ya atendida.
      if (hearing.isFinal) _wakeHandled = false;
      return;
    }
    if (_wakePending) {
      if (hearing.isFinal) _noteWakeEnd(hearing);
      return;
    }
    final speaking = _activity == VoiceActivity.speaking;
    if (speaking) {
      // Mientras Ethan habla el micrófono oye su propia voz, y el
      // reconocedor del nombre (que solo sabe unas pocas palabras) la
      // convierte en «ita», «y tan» o «para». Solo cuenta una frase
      // terminada con esas palabras dichas con mucha seguridad, que no sean
      // el eco de lo que él está diciendo.
      if (!hearing.isFinal) return;
      final sure = sureDetectorText(hearing.words);
      if (kDebugMode) {
        debugPrint('NAVI-EYES.Wake: sobre su voz="$text" seguro="$sure"');
      }
      if (isHushOverSpeech(sure, _bargeSpoken)) {
        // «Cállate» sin el nombre mientras habla.
        unawaited(handleHeard('$name cállate', passive: true));
        return;
      }
      if (!isCalledOverSpeech(sure, _bargeSpoken, strict: true)) return;
      // Un aviso de peligro o del semáforo es corto y no se corta por el
      // nombre solo: únicamente con «Ethan, para» o «Ethan, cállate».
      if (speech.speakingUrgent && !_asksToHush(sure)) return;
    } else if (_activity != VoiceActivity.idle ||
        wakePositions(_tokens(text)).isEmpty) {
      return;
    }
    if (kDebugMode) debugPrint('NAVI-EYES.Wake: detector="$text" LLAMADO');
    // Se calla al instante y avisa que escucha; lo que esperaba turno ya no
    // corresponde.
    if (speaking) {
      speech.silence();
      _speech++;
      final speakingOutput = _speaking;
      _speaking = null;
      unawaited(speakingOutput?.stop());
      level.value = 0;
      _setActivity(VoiceActivity.idle);
    }
    unawaited(HapticFeedback.lightImpact());
    unawaited(_cueListening());
    _wakePending = true;
    _wakeEnded = false;
    _wakeEnd = null;
    _wakeRest = '';
    _wakeTimer?.cancel();
    _wakeTimer = Timer(wakeFinalTimeout, () => _answerWake(''));
    if (hearing.isFinal) _noteWakeEnd(hearing);
  }

  /// Terminó la frase en que lo llamaron: dónde terminó el nombre y qué oyó
  /// después el reconocedor del nombre.
  void _noteWakeEnd(WakeHearing hearing) {
    final words = [
      for (final word in hearing.words)
        if (word.word != '[unk]') word,
    ];
    final tokens = [
      for (final word in words) normalizeSpeech(detectorText(word.word)).trim(),
    ];
    final positions = wakePositions(tokens);
    if (positions.isEmpty) {
      _wakeEnd = null;
      _wakeRest = textAfterLastWake(detectorText(hearing.text));
    } else {
      _wakeEnd = words[positions.last].end;
      _wakeRest = words.skip(positions.last + 1).map((w) => w.word).join(' ');
    }
    _wakeEnded = true;
    _wakeTimer?.cancel();
    _wakeTimer = Timer(wakeFreeTimeout, () => _answerWake(''));
    _tryAnswerWake();
  }

  /// Si ya se sabe qué pidió tras el nombre, se atiende.
  void _tryAnswerWake() {
    if (!_wakePending || !_wakeEnded) return;
    // «Ethan, para»: lo entendió el propio reconocedor del nombre.
    final rest = _wakeRest.trim();
    if (rest.isNotEmpty &&
        parseVoiceCommand(rest).intent != VoiceIntent.unknown) {
      _answerWake(rest);
      return;
    }
    final end = _wakeEnd;
    if (end == null) {
      _answerWake('');
      return;
    }
    // La frase del reconocedor libre que incluye el nombre: lo que viene
    // después es lo que pidió.
    for (final free in _freeHeard.reversed) {
      if (free.words.isEmpty || free.words.last.end < end - 0.15) continue;
      _answerWake(
        free.words
            .where((w) => w.start >= end - 0.05)
            .map((w) => w.word)
            .join(' '),
      );
      return;
    }
  }

  /// Atiende el llamado: con lo que pidió de corrido, o, si solo dijo el
  /// nombre, abre el reconocedor de Google para la pregunta.
  void _answerWake(String request) {
    if (!_wakePending || _disposed) return;
    _wakePending = false;
    _wakeTimer?.cancel();
    request = request.trim();
    if (kDebugMode) debugPrint('NAVI-EYES.Wake: detector pidió="$request"');
    final words = _tokens(request);
    // Una orden conocida, o una frase que entenderá Gemini. Una sola palabra
    // desconocida suele ser ruido: mejor que Google escuche la pregunta.
    final understood =
        words.isNotEmpty &&
        (parseVoiceCommand(request).intent != VoiceIntent.unknown ||
            words.length >= 2);
    if (!understood && _googleOffline) {
      // Sin Google: la campanita ya sonó y el detector sigue escuchando la
      // pregunta.
      unawaited(() async {
        if (_activity == VoiceActivity.speaking) await stopSpeaking();
        _askWithDetector();
      }());
      return;
    }
    unawaited(() async {
      await _stopWake();
      if (_disposed) return;
      if (_activity == VoiceActivity.speaking) await stopSpeaking();
      await handleHeard(understood ? '$name $request' : name, passive: true);
    }());
  }

  /// El reconocedor de Google no está disponible (sin Internet ni español
  /// descargado sin conexión) hasta este momento.
  DateTime? _googleOfflineUntil;
  static const googleOfflineFor = Duration(minutes: 2);

  bool get _googleOffline {
    final until = _googleOfflineUntil;
    return until != null && _now().isBefore(until);
  }

  /// Mientras dure, la próxima frase que escriba el detector es la pregunta.
  DateTime? _detectorQuestionUntil;
  static const detectorQuestionWindow = Duration(seconds: 10);

  bool get _detectorQuestionOpen {
    final until = _detectorQuestionUntil;
    return until != null && _now().isBefore(until);
  }

  /// La pregunta la escucha el detector del teléfono (sin Internet).
  void _askWithDetector() {
    if (_disposed) return;
    _detectorQuestionUntil = _now().add(detectorQuestionWindow);
    if (_activity != VoiceActivity.idle) _setActivity(VoiceActivity.idle);
    unawaited(_startWake());
  }

  // -------------------------------------------------------------------------
  // Interrumpir a Ethan mientras habla
  // -------------------------------------------------------------------------

  /// Hay un micrófono abierto mientras Ethan habla.
  bool _bargeIn = false;

  /// Lo llamaron mientras hablaba: se calló y está escuchando la orden.
  bool _interrupted = false;
  Timer? _bargeTimer;

  /// TalkBack no se puede cortar, así que con él no se escucha mientras habla.
  bool _canBargeIn(VoiceOutput output) =>
      _handsFree && _appActive && !identical(output, _screenReader);

  /// Lo que Ethan dijo desde que se abrió el micrófono de «interrumpir»: el
  /// eco que ese micrófono puede oír.
  String _bargeSpoken = '';

  /// Cuándo terminó de hablar por última vez: una frase que llega enseguida
  /// suma su eco al de la anterior.
  DateTime? _spokeUntil;
  DateTime _bargeStartedAt = DateTime.fromMillisecondsSinceEpoch(0);
  int _bargeQuickEnds = 0;

  Future<void> _startBargeIn(int speech) async {
    if (_disposed || _bargeIn || speech != _speech) return;
    final session = ++_session;
    _bargeIn = true;
    _bargeStartedAt = _now();
    _interrupted = false;
    _heard = '';
    _bargeSpoken = _lastSpoken ?? '';
    // Sin el pitido, pero sin silenciar la voz de Ethan (va por la música).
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
        if (_activity == VoiceActivity.speaking &&
            isHushOverSpeech(words, _bargeSpoken)) {
          // «Cállate» o «silencio» sin el nombre: mientras habla, se entiende
          // que es para Ethan. Se calla al instante.
          _session++;
          _bargeIn = false;
          unawaited(_listener.cancel().catchError((Object _) {}));
          unawaited(handleHeard('$name cállate', passive: true));
          return;
        }
        // Solo el nombre bien escrito («Itan»): «y tan», «Iván» o «ítem» salen
        // también del eco de su voz.
        if (!isCalledOverSpeech(words, _bargeSpoken, strict: true)) return;
        // Un aviso de peligro o del semáforo solo se corta con «Ethan, para».
        if (this.speech.speakingUrgent && !_asksToHush(words)) return;
        // ¡Lo llamaron! Se calla al instante y escucha el resto de la frase;
        // lo que esperaba turno se descarta.
        _interrupted = true;
        this.speech.silence();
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
      continuous: true,
      onEnd: () {
        if (session != _session || _disposed) return;
        _bargeIn = false;
        if (_interrupted) {
          _interrupted = false;
          _passive = false;
          level.value = 0;
          // Lo anterior al nombre es el eco de Ethan; cuenta lo que sigue.
          final order = textAfterWakeWord(_heard ?? '');
          unawaited(handleHeard('$name $order', passive: true));
        } else if (_activity == VoiceActivity.speaking) {
          // El reconocedor se cerró solo (una pausa al hablar): se reabre. Si
          // se cierra enseguida (Android responde `error_client` cuando se
          // le pide escuchar una y otra vez), se espera más cada vez: en
          // bucle no escuchaba nada.
          final quick =
              _now().difference(_bargeStartedAt) < const Duration(seconds: 1);
          _bargeQuickEnds = quick ? math.min(_bargeQuickEnds + 1, 3) : 0;
          _bargeTimer = Timer(
            Duration(milliseconds: 300 * (1 << _bargeQuickEnds)),
            () => unawaited(_startBargeIn(_speech)),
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
  /// oyó escuchando por su cuenta: cuenta si lo llamaron («Ethan…») o si se
  /// está conversando con él; lo demás es una conversación cerca.
  ///
  /// [woke]: el nombre ya se oyó en un resultado parcial de esta frase. Si el
  /// texto final ya no lo trae (el reconocedor corrigió «Itan» por otra
  /// cosa), la frase cuenta igual como llamado: si es corta, es solo el
  /// nombre mal escrito; si no, lo que pidió.
  Future<void> handleHeard(
    String words, {
    bool passive = false,
    bool woke = false,
  }) async {
    if (_disposed) return;
    final called =
        withoutWakeWord(words) ??
        (woke
            ? (words.trim().split(RegExp(r'\s+')).length <= 2 ? '' : words)
            : null);
    final conversing = inConversation;
    // Solo en el APK de depuración (logcat): qué escribió el reconocedor y
    // si contó como llamado, para afinar las variantes del nombre.
    if (kDebugMode && passive) {
      debugPrint(
        'NAVI-EYES.Wake: oído="$words" '
        '${called != null
            ? 'LLAMADO'
            : conversing
            ? 'conversación'
            : 'ignorado'}',
      );
    }
    if (passive && called == null && !conversing) {
      _ignore();
      return;
    }
    final text = called ?? words;
    final turn = ++_turn;
    _heard = words;
    _setActivity(VoiceActivity.thinking);
    if (text.trim().isEmpty) {
      if (called != null) {
        // Solo lo llamaron («Ethan», «oye Ethan»): suena la campanita y espera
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
      // Mientras Gemini pensaba llegó otra orden (o «Ethan, para»): esta
      // respuesta llegó tarde y ya no manda.
      if (turn != _turn || _disposed) return;
      if (passive && called == null && command.intent == VoiceIntent.unknown) {
        // En plena conversación, algo que no es para Ethan (alguien al lado):
        // se ignora sin interrumpir.
        _ignore();
        return;
      }
      await _dispatch(command);
      // Se cerró la app mientras respondía.
      if (_disposed) return;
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
    // Las órdenes propias claras se entienden siempre en el teléfono, aunque
    // se esté conversando: no esperan a Gemini (ni a la red).
    if (brain == null ||
        _isLocal(byRules) ||
        (!followUp && _isObvious(byRules))) {
      return byRules;
    }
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
    // ya terminé»), Ethan responde amable y sigue atento.
    if (understood?.intent == VoiceIntent.stopHandsFree &&
        byRules.intent != VoiceIntent.stopHandsFree) {
      return VoiceCommand(
        VoiceIntent.chat,
        text,
        reply:
            understood?.reply ??
            '¡Con mucho gusto! Aquí estaré cuando me necesites: solo di Ethan.',
      );
    }
    return understood ?? byRules;
  }

  /// Frases cortas que las reglas entienden sin dudas.
  bool _isObvious(VoiceCommand command) =>
      command.intent != VoiceIntent.unknown &&
      command.intent != VoiceIntent.navigateTo &&
      _wordCount(command) <= 3;

  /// Órdenes locales que no dependen de Gemini: leer el texto (cualquier
  /// largo), callarse, y «¿qué hay frente a mí?» o detener la ruta en frases
  /// cortas. Las demás frases largas siguen yendo a Gemini, que entiende
  /// mejor el lenguaje libre (p. ej. «¿qué tan lejos está la luna?» no es la
  /// distancia de la ruta).
  bool _isLocal(VoiceCommand command) => switch (command.intent) {
    VoiceIntent.readText ||
    VoiceIntent.hush ||
    VoiceIntent.findObject ||
    VoiceIntent.time ||
    VoiceIntent.date ||
    VoiceIntent.torchOn ||
    VoiceIntent.torchOff => true,
    VoiceIntent.describe ||
    VoiceIntent.stopNavigation => _wordCount(command) <= 6,
    _ => false,
  };

  static int _wordCount(VoiceCommand command) => normalizeSpeech(
    command.raw,
  ).trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;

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
      case VoiceIntent.time:
        await say(spokenTime(_now()));
        return;
      case VoiceIntent.date:
        await say(spokenDate(_now()));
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
        // Ya se calló al oír su nombre; no hace falta decir nada. La cámara
        // deja de narrar un rato (los peligros se siguen avisando).
        speech.quietNarration(hushNarrationFor);
        await stopSpeaking();
        return;
      case VoiceIntent.describe:
        // Pidió que le cuente lo que hay: se vuelve a narrar.
        speech.resumeNarration();
      case VoiceIntent.chat:
        final reply = command.reply ?? '¿En qué te ayudo?';
        // Solo la conversación queda como contexto para Gemini: no la
        // narración de la cámara, los avisos, las indicaciones ni el OCR.
        _brain?.rememberSpoken(reply);
        // Si Ethan terminó preguntando, se escucha la respuesta sin tener que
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
        final reply = command.reply;
        if (reply != null) _brain?.rememberSpoken(reply);
        await say(
          reply ?? 'Perdona, no te entendí bien. ¿Me lo dices de otra forma?',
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
        unawaited(_stopWake());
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
    _prepareRetry?.cancel();
    _conversationTimer?.cancel();
    _answerTimer?.cancel();
    _endpointTimer?.cancel();
    unawaited(_stopWake());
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

List<String> _tokens(String text) =>
    normalizeSpeech(text).split(' ').where((t) => t.isNotEmpty).toList();

/// Mientras Ethan habla, el micrófono también oye su voz. ¿Lo llamaron de
/// verdad o es el eco de lo que dice («Hola, soy Ethan»)? Cuenta como llamado
/// si [heard] tiene el nombre y: Ethan no lo dice en [spoken], o se oyó más
/// veces de las que lo dice, o tras el nombre viene algo que Ethan no dijo.
bool isCalledOverSpeech(String heard, String spoken, {bool strict = false}) {
  final heardTokens = _tokens(heard);
  // [strict]: mientras habla, solo el nombre claro; las formas dudosas
  // («y tan», «Iván», «ítem») salen también del eco de su voz.
  final heardWakes = strict
      ? [
          for (var i = 0; i < heardTokens.length; i++)
            if (isWakeToken(heardTokens[i])) i,
        ]
      : wakePositions(heardTokens);
  if (heardWakes.isEmpty) return false;
  final spokenTokens = _tokens(spoken);
  final spokenWakes = wakePositions(spokenTokens).length;
  if (spokenWakes == 0) return true;
  if (heardWakes.length > spokenWakes) return true;
  final said = spokenTokens.toSet();
  return heardTokens.skip(heardWakes.last + 1).any((t) => !said.contains(t));
}

/// Palabras con las que se manda callar sin decir el nombre. Solo las que
/// Ethan casi nunca dice («para» o «ya» sí aparecen en sus frases).
const _hushWords = {
  'callate', 'callese', 'calla', 'callar', 'silencio', 'basta', 'detente', //
  'shh', 'chito',
};

/// Mientras Ethan habla, ¿lo mandaron callar sin decir su nombre? Cuenta si
/// [heard] trae una de [_hushWords] que Ethan no dijo en [spoken] (no es eco).
bool isHushOverSpeech(String heard, String spoken) {
  final said = _tokens(spoken).toSet();
  return _tokens(heard).any((t) => _hushWords.contains(t) && !said.contains(t));
}

/// Confianza mínima de Vosk para creer una palabra del detector mientras
/// Ethan habla. Su eco llega como «ita» o «para» con poca confianza.
const wakeConfidence = 0.9;

/// Las palabras del detector dichas con seguridad ([wakeConfidence]), con
/// el nombre como «ethan» («ita», o «y tan» si las dos son seguras).
String sureDetectorText(List<WakeWordTiming> words) {
  final sure = [
    for (final w in words)
      if (w.word != '[unk]' && w.conf >= wakeConfidence)
        normalizeSpeech(w.word).trim(),
  ];
  final out = <String>[];
  for (var i = 0; i < sure.length; i++) {
    final token = sure[i];
    if (i + 1 < sure.length &&
        const {'y', 'e', 'i'}.contains(token) &&
        sure[i + 1] == 'tan') {
      out.add('ethan');
      i++;
    } else {
      out.add(token == 'ita' ? 'ethan' : token);
    }
  }
  return out.join(' ');
}

/// Tras el nombre pidió que se calle («Ethan, para», «Ethan, cállate»).
bool _asksToHush(String heard) {
  final rest = textAfterLastWake(heard).trim();
  return rest.isNotEmpty && parseVoiceCommand(rest).intent == VoiceIntent.hush;
}

/// El texto del reconocedor del nombre del detector, como el de Google: sin
/// `[unk]` (lo que no es el nombre) y con «ita» (como escribe «Itan») como
/// el nombre.
String detectorText(String text) => text
    .split(RegExp(r'\s+'))
    .where((w) => w.isNotEmpty && w != '[unk]')
    .map((w) => w.toLowerCase() == 'ita' ? 'ethan' : w)
    .join(' ');

/// Lo que se dijo después del último «Ethan» (lo anterior es el eco).
String textAfterWakeWord(String heard) => textAfterLastWake(heard);

class _Registration {
  _Registration(this.handler);
  final VoiceCommandHandler handler;
}

class _GuidanceSpeaker implements Speaker {
  _GuidanceSpeaker(this._voice);
  final VoiceAssistant _voice;

  /// Las indicaciones de la ruta van con su prioridad: cortan la narración y
  /// las respuestas, esperan a un aviso de peligro.
  @override
  Future<void> speak(String text) => _voice.say(
    text,
    priority: AnnouncementPriority.navigation,
    kind: AnnouncementKind.guidance,
    dedupKey: 'indicación',
  );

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
