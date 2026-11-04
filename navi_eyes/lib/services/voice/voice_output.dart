import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:audioplayers/audioplayers.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:path_provider/path_provider.dart';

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
  /// Con [store] el audio también se guarda en el teléfono: las frases de
  /// aviso y del semáforo suenan con la voz de Ethan desde el primer momento,
  /// aunque no haya red, sin descargarlas en cada arranque.
  CloudTtsOutput({
    String? apiKey,
    RoutingTransport? transport,
    AudioPlayer Function()? playerFactory,
    SpeechAudioStore? store,
  }) : _apiKey = apiKey ?? VoiceConfig.apiKey,
       _transport = transport ?? const HttpRoutingTransport(),
       _playerFactory = playerFactory ?? AudioPlayer.new,
       _store = store {
    _diskReady = _loadStored();
  }

  static final _endpoint = Uri.parse(
    'https://texttospeech.googleapis.com/v1/text:synthesize',
  );
  // Caben las frases de aviso precargadas y las indicaciones de la ruta.
  static const _cacheSize = 160;
  static const _requestTimeout = Duration(seconds: 12);

  final String _apiKey;
  final RoutingTransport _transport;
  final AudioPlayer Function() _playerFactory;
  final SpeechAudioStore? _store;
  final _cache = <String, Uint8List>{};

  /// Frases cuyo audio ya está guardado en el teléfono (por su clave).
  final _stored = <String>{};
  late final Future<void> _diskReady;
  AudioPlayer? _player;
  Completer<void>? _playing;
  int _generation = 0;

  bool get configured => _apiKey.isNotEmpty;

  Future<void> _loadStored() async {
    final store = _store;
    if (store == null) return;
    try {
      _stored.addAll(await store.keys());
    } on Object {
      /* Sin almacenamiento: solo la memoria. */
    }
  }

  /// La clave cambia con la voz o la velocidad: otra voz no reusa el audio.
  static String _keyOf(String text) => sha1
      .convert(
        utf8.encode(
          '${VoiceConfig.voiceName}|${VoiceConfig.speakingRate}|$text',
        ),
      )
      .toString();

  bool _hasAudio(String part) =>
      _cache.containsKey(part) || _stored.contains(_keyOf(part));

  /// Basta con la primera oración: las siguientes se traen mientras suena.
  @override
  bool isReady(String text) => _hasAudio(splitSentences(text).first);

  /// Una a una, para no saturar la red; sin red se deja de intentar.
  @override
  Future<void> prepare(Iterable<String> texts) async {
    await _diskReady;
    for (final text in texts) {
      for (final part in splitSentences(text)) {
        if (_hasAudio(part)) continue;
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
      final Uint8List audio;
      try {
        audio = await next;
      } on Object {
        // Otra frase la interrumpió (un aviso, el semáforo): su error ya no
        // importa y no debe hacer creer que Google Cloud está caído.
        if (generation != _generation) return;
        rethrow;
      }
      if (generation != _generation) return;
      if (i + 1 < parts.length) {
        next = synthesize(parts[i + 1]);
        // Evita un error sin capturar si se detiene antes de usarlo.
        unawaited(next.then((_) {}, onError: (Object _) {}));
      }
      await _play(audio, parts[i], onLevel, generation);
      if (generation != _generation) return;
    }
  }

  Future<void> _play(
    Uint8List audio,
    String text,
    VoiceLevelListener onLevel,
    int generation,
  ) async {
    final player = await _ensurePlayer();
    final done = _playing = Completer<void>();
    final completion = player.onPlayerComplete.listen((_) {
      if (!done.isCompleted) done.complete();
    });
    final levels = _syntheticLevels(onLevel);
    try {
      try {
        await player.play(BytesSource(audio, mimeType: 'audio/mpeg'));
      } on Object catch (error) {
        // Cortar el reproductor mientras prepara el audio hace fallar a
        // `play`; si fue por una frase nueva, no es un error.
        if (generation != _generation) return;
        throw TtsPlaybackException(error);
      }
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
    final key = _keyOf(text);
    final store = _store;
    if (store != null && _stored.contains(key)) {
      try {
        final saved = await store.read(key);
        if (saved != null) return _remember(text, saved);
      } on Object {
        /* Archivo dañado o borrado: se vuelve a pedir. */
      }
      _stored.remove(key);
    }
    if (_apiKey.isEmpty) throw const HttpException('Cloud TTS sin clave');
    // Si ya se está pidiendo (la precarga y un aviso a la vez), se espera
    // esa misma respuesta en vez de pedirla dos veces.
    final pending = _downloading[text];
    if (pending != null) return pending;
    final download = _download(text, key);
    _downloading[text] = download;
    try {
      return await download;
    } finally {
      _downloading.remove(text);
    }
  }

  final _downloading = <String, Future<Uint8List>>{};

  Future<Uint8List> _download(String text, String key) async {
    final store = _store;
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
    if (store != null) {
      _stored.add(key);
      unawaited(
        store.write(key, audio).catchError((Object _) {
          _stored.remove(key);
        }),
      );
    }
    return _remember(text, audio);
  }

  Uint8List _remember(String text, Uint8List audio) {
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

/// El audio de Google Cloud llegó, pero el reproductor no pudo sonarlo. No
/// significa que el servicio esté caído.
class TtsPlaybackException implements Exception {
  const TtsPlaybackException(this.cause);
  final Object cause;

  @override
  String toString() => 'No se pudo reproducir el audio: $cause';
}

/// Dónde se guarda el audio de Ethan entre un arranque y otro.
abstract interface class SpeechAudioStore {
  Future<Set<String>> keys();
  Future<Uint8List?> read(String key);
  Future<void> write(String key, Uint8List audio);
}

/// Guarda cada frase como un MP3 en la carpeta privada de la app.
class FileSpeechAudioStore implements SpeechAudioStore {
  FileSpeechAudioStore({Future<Directory> Function()? directory})
    : _directory = directory ?? getApplicationSupportDirectory;

  /// Unos 10 KB por frase: ~10 MB como máximo.
  static const maxFiles = 1000;

  final Future<Directory> Function() _directory;
  late final Future<Directory> _folder = () async {
    final dir = Directory('${(await _directory()).path}/ethan_voice');
    await dir.create(recursive: true);
    return dir;
  }();

  File _file(Directory dir, String key) => File('${dir.path}/$key.mp3');

  @override
  Future<Set<String>> keys() async {
    final dir = await _folder;
    final files = [
      for (final entity in dir.listSync())
        if (entity is File && entity.path.endsWith('.mp3')) entity,
    ];
    if (files.length > maxFiles) {
      // Se borran las más viejas.
      files.sort(
        (a, b) => a.lastModifiedSync().compareTo(b.lastModifiedSync()),
      );
      for (final file in files.take(files.length - maxFiles)) {
        file.deleteSync();
      }
      files.removeRange(0, files.length - maxFiles);
    }
    return {
      for (final file in files)
        file.uri.pathSegments.last.replaceFirst('.mp3', ''),
    };
  }

  @override
  Future<Uint8List?> read(String key) async {
    final file = _file(await _folder, key);
    return file.existsSync() ? file.readAsBytes() : null;
  }

  @override
  Future<void> write(String key, Uint8List audio) async {
    final file = _file(await _folder, key);
    // Primero a un temporal: un cierre a medias no deja un MP3 roto.
    final temp = File('${file.path}.tmp');
    await temp.writeAsBytes(audio, flush: true);
    await temp.rename(file.path);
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
