import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';

import '../../config/google_maps_config.dart';
import '../../config/voice_config.dart';
import '../navigation/routing_service.dart';
import '../navigation/voice_guidance.dart';

/// Recibe la intensidad de la voz (0–1) mientras suena, para animar el
/// indicador.
typedef VoiceLevelListener = void Function(double level);

/// Una forma de decir algo en voz alta. [say] termina cuando acaba de sonar.
abstract interface class VoiceOutput {
  Future<void> say(String text, {required VoiceLevelListener onLevel});
  Future<void> stop();
  Future<void> dispose();
}

/// Una voz que puede preparar frases antes de decirlas (la de la nube tarda
/// en traer el audio la primera vez).
abstract interface class PreparedSpeech {
  /// [text] ya puede sonar sin esperar a la red.
  bool isReady(String text);

  /// Trae el audio de [texts] para que luego suenen al instante.
  Future<void> prepare(Iterable<String> texts);
}

/// Duración aproximada de una frase dicha a ritmo normal.
Duration estimatedSpeech(String text) =>
    Duration(milliseconds: 500 + text.length * 62);

/// Movimiento parecido al de una voz cuando no se conoce el audio real.
double syntheticVoiceLevel(Duration elapsed) {
  final t = elapsed.inMilliseconds / 1000;
  final syllables = 0.5 + 0.5 * math.sin(t * 11.0);
  final phrase = 0.5 + 0.5 * math.sin(t * 3.7 + 1);
  return 0.22 + 0.6 * syllables * phrase;
}

/// Emite niveles sintéticos hasta que se cancela.
Timer _syntheticLevels(VoiceLevelListener onLevel) {
  final watch = Stopwatch()..start();
  return Timer.periodic(
    const Duration(milliseconds: 50),
    (_) => onLevel(syntheticVoiceLevel(watch.elapsed)),
  );
}

// ---------------------------------------------------------------------------
// Google Cloud Text-to-Speech
// ---------------------------------------------------------------------------

/// Voz neuronal de Google Cloud.
///
/// El audio se pide en MP3 (unas diez veces más liviano que WAV, para que
/// llegue rápido con datos móviles) y las frases largas se parten en
/// oraciones: la primera empieza a sonar mientras se descarga la siguiente.
/// Guarda las últimas oraciones para no volver a pedirlas (las indicaciones
/// se repiten mucho).
///
/// Usa solo `GOOGLE_TTS_API_KEY`: la clave del mapa no tiene permitida la
/// API de Text-to-Speech. Si falla, la app habla con la voz del teléfono.
class CloudTtsOutput implements VoiceOutput, PreparedSpeech {
  CloudTtsOutput({
    String? apiKey,
    RoutingTransport? transport,
    AudioPlayer Function()? playerFactory,
  }) : _apiKey = apiKey ?? VoiceConfig.apiKey,
       _transport = transport ?? const HttpRoutingTransport(),
       _playerFactory = playerFactory ?? AudioPlayer.new;

  static final _endpoint = Uri.parse(
    'https://texttospeech.googleapis.com/v1/text:synthesize',
  );
  // Caben las frases de aviso precargadas y las indicaciones de la ruta.
  static const _cacheSize = 160;
  static const _requestTimeout = Duration(seconds: 12);

  final String _apiKey;
  final RoutingTransport _transport;
  final AudioPlayer Function() _playerFactory;
  final _cache = <String, Uint8List>{};
  AudioPlayer? _player;
  Completer<void>? _playing;
  int _generation = 0;

  bool get configured => _apiKey.isNotEmpty;

  /// Basta con la primera oración: las siguientes se traen mientras suena.
  @override
  bool isReady(String text) => _cache.containsKey(splitSentences(text).first);

  /// Una a una, para no saturar la red; sin red se deja de intentar.
  @override
  Future<void> prepare(Iterable<String> texts) async {
    for (final text in texts) {
      for (final part in splitSentences(text)) {
        if (_cache.containsKey(part)) continue;
        try {
          await synthesize(part);
        } on Object {
          return;
        }
      }
    }
  }

  @override
  Future<void> say(String text, {required VoiceLevelListener onLevel}) async {
    final generation = ++_generation;
    final parts = splitSentences(text);
    // Si falla la primera oración se lanza el error (la app usa la voz del
    // teléfono); si falla una posterior, se termina ahí.
    var next = synthesize(parts.first);
    for (var i = 0; i < parts.length; i++) {
      final audio = await next;
      if (generation != _generation) return;
      if (i + 1 < parts.length) {
        next = synthesize(parts[i + 1]);
        // Evita un error sin capturar si se detiene antes de usarlo.
        unawaited(next.then((_) {}, onError: (Object _) {}));
      }
      await _play(audio, parts[i], onLevel);
      if (generation != _generation) return;
    }
  }

  Future<void> _play(
    Uint8List audio,
    String text,
    VoiceLevelListener onLevel,
  ) async {
    final player = await _ensurePlayer();
    final done = _playing = Completer<void>();
    final completion = player.onPlayerComplete.listen((_) {
      if (!done.isCompleted) done.complete();
    });
    final levels = _syntheticLevels(onLevel);
    try {
      await player.play(BytesSource(audio, mimeType: 'audio/mpeg'));
      await done.future.timeout(
        estimatedSpeech(text) * 2 + const Duration(seconds: 3),
        onTimeout: () {},
      );
    } finally {
      levels.cancel();
      await completion.cancel();
      onLevel(0);
      if (identical(_playing, done)) _playing = null;
    }
  }

  Future<AudioPlayer> _ensurePlayer() async {
    final existing = _player;
    if (existing != null) return existing;
    final player = _player = _playerFactory();
    // Uso «guía de navegación» (Android la trata como indicación hablada) y
    // sin pedir el foco de audio: el micrófono que escucha «Ethan» mientras
    // habla toma el foco, y con él el reproductor se pausaba.
    await player.setAudioContext(
      AudioContext(
        android: const AudioContextAndroid(
          contentType: AndroidContentType.speech,
          usageType: AndroidUsageType.assistanceNavigationGuidance,
          audioFocus: AndroidAudioFocus.none,
        ),
      ),
    );
    return player;
  }

  /// Audio MP3 de [text] (público para los tests).
  @visibleForTesting
  Future<Uint8List> synthesize(String text) async {
    final cached = _cache.remove(text);
    if (cached != null) return _cache[text] = cached;
    if (_apiKey.isEmpty) throw const HttpException('Cloud TTS sin clave');
    final response = await _request(text, _apiKey);
    if (response.statusCode != 200) {
      // Sin la clave ni el texto; solo el código y el motivo de Google.
      throw HttpException(
        'Cloud TTS respondió ${response.statusCode} '
                '${_errorReason(response.body)}'
            .trim(),
      );
    }
    final root = jsonDecode(response.body) as Map<String, dynamic>;
    final audio = base64Decode(root['audioContent'] as String);
    _cache[text] = audio;
    if (_cache.length > _cacheSize) _cache.remove(_cache.keys.first);
    return audio;
  }

  /// «PERMISSION_DENIED SERVICE_DISABLED», sin el mensaje (puede traer el
  /// número del proyecto).
  static String _errorReason(String body) {
    try {
      final error = (jsonDecode(body) as Map)['error'] as Map?;
      final reasons = [
        for (final detail in (error?['details'] as List?) ?? const [])
          if (detail is Map && detail['reason'] != null) '${detail['reason']}',
      ];
      return [
        if (error?['status'] != null) '${error!['status']}',
        ...reasons,
      ].join(' ');
    } on Object {
      return '';
    }
  }

  Future<RoutingTransportResponse> _request(String text, String apiKey) =>
      _transport
          .postJson(
            _endpoint,
            headers: {
              ...GoogleMapsConfig.headers(apiKey),
              HttpHeaders.contentTypeHeader: 'application/json',
            },
            body: {
              'input': {'text': text},
              'voice': {
                'languageCode': VoiceConfig.languageCode,
                'name': VoiceConfig.voiceName,
              },
              'audioConfig': {
                'audioEncoding': 'MP3',
                'speakingRate': VoiceConfig.speakingRate,
              },
            },
          )
          .timeout(_requestTimeout);

  @override
  Future<void> stop() async {
    _generation++;
    final playing = _playing;
    if (playing != null && !playing.isCompleted) playing.complete();
    try {
      await _player?.stop();
    } on Object {
      /* Ya detenido. */
    }
  }

  @override
  Future<void> dispose() async {
    await stop();
    await _player?.dispose();
    _player = null;
  }
}

/// Parte un texto en oraciones para empezar a hablar antes. Junta las
/// cortas con la siguiente: las voces HD pronuncian peor las frases muy
/// cortas y así tampoco hay pausas de más.
List<String> splitSentences(String text) {
  final raw = text
      .split(RegExp(r'(?<=[.!?])\s+'))
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toList();
  final parts = <String>[];
  for (final sentence in raw) {
    if (parts.isNotEmpty && parts.last.length < 60) {
      parts[parts.length - 1] = '${parts.last} $sentence';
    } else {
      parts.add(sentence);
    }
  }
  return parts.isEmpty ? [text] : parts;
}

// ---------------------------------------------------------------------------
// Voz del teléfono y TalkBack
// ---------------------------------------------------------------------------

/// Voz del sistema (TTS de Android). Sirve sin Internet.
class SystemTtsOutput implements VoiceOutput {
  SystemTtsOutput({Speaker? speaker}) : _speaker = speaker ?? TtsSpeaker();

  final Speaker _speaker;
  Completer<void>? _current;
  Timer? _limit;

  @override
  Future<void> say(String text, {required VoiceLevelListener onLevel}) async {
    final done = _current = Completer<void>();
    void finish() {
      if (!done.isCompleted) done.complete();
    }

    // Si el motor no avisa el final (o se cuelga), se da por terminado.
    _limit = Timer(
      estimatedSpeech(text) * 1.5 + const Duration(seconds: 2),
      finish,
    );
    final levels = _syntheticLevels(onLevel);
    unawaited(
      _speaker.speak(text).catchError((Object _) {}).whenComplete(finish),
    );
    try {
      await done.future;
    } finally {
      levels.cancel();
      onLevel(0);
    }
  }

  /// Termina al instante; el motor se detiene por detrás.
  @override
  Future<void> stop() async {
    _limit?.cancel();
    final current = _current;
    if (current != null && !current.isCompleted) current.complete();
    unawaited(_speaker.stop().catchError((Object _) {}));
  }

  @override
  Future<void> dispose() async {
    await stop();
    unawaited(_speaker.dispose().catchError((Object _) {}));
  }
}

/// Lo dice TalkBack con su propia voz. Android no avisa cuándo termina un
/// anuncio, así que se estima su duración.
class ScreenReaderOutput implements VoiceOutput {
  Completer<void>? _current;
  Timer? _timer;

  @override
  Future<void> say(String text, {required VoiceLevelListener onLevel}) async {
    final view = PlatformDispatcher.instance.implicitView;
    if (view == null) return;
    await SemanticsService.sendAnnouncement(view, text, TextDirection.ltr);
    final done = _current = Completer<void>();
    final levels = _syntheticLevels(onLevel);
    _timer = Timer(estimatedSpeech(text), () {
      if (!done.isCompleted) done.complete();
    });
    try {
      await done.future;
    } finally {
      levels.cancel();
      onLevel(0);
    }
  }

  @override
  Future<void> stop() async {
    _timer?.cancel();
    final current = _current;
    if (current != null && !current.isCompleted) current.complete();
  }

  @override
  Future<void> dispose() => stop();
}
