import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:speech_to_text/speech_to_text.dart';

import 'voice_output.dart';
import 'wake_word.dart';

/// Reconocimiento de voz; inyectable en tests.
abstract interface class SpeechListener {
  /// Empieza a escuchar. `false` si no hay reconocedor o se negó el
  /// micrófono. [onEnd] se llama una sola vez, al terminar por silencio, por
  /// [stop] o por error.
  ///
  /// [continuous]: escucha de fondo esperando «Ethan» (escucha continua o
  /// mientras Ethan habla). No se corta a los pocos segundos de silencio y,
  /// entre las transcripciones alternativas, prefiere la que llama a Ethan.
  Future<bool> start({
    required void Function(String words) onWords,
    required VoiceLevelListener onLevel,
    required void Function() onEnd,
    bool continuous = false,
  });

  /// Deja de escuchar y entrega lo oído hasta ahora.
  Future<void> stop();

  Future<void> cancel();
}

/// Reconocedor de Android (Google) en español, mediante `speech_to_text`.
/// La primera vez pide el permiso de micrófono.
class SpeechToTextListener implements SpeechListener {
  final _speech = SpeechToText();
  bool? _available;
  String? _localeId;
  void Function()? _onEnd;

  /// Tras una pausa de este largo se considera que la persona terminó.
  static const pauseFor = Duration(seconds: 3);
  static const listenFor = Duration(seconds: 15);

  /// Escucha de fondo: sin `pauseFor`. El temporizador de `speech_to_text`
  /// cuenta la pausa desde que empieza a escuchar, así que con 3 s la
  /// sesión se cerraba cada 3 s de silencio y, mientras se volvía a abrir, el
  /// micrófono no oía (justo cuando la persona decía «Ethan»). Sin él, la
  /// sesión dura hasta que el reconocedor de Android decide que terminó (o
  /// hasta este máximo).
  static const continuousListenFor = Duration(seconds: 30);

  Future<bool> _initialize() async {
    final known = _available;
    if (known != null) return known;
    try {
      final ok = await _speech.initialize(
        // «notListening» llega antes del texto final; «done», después.
        onStatus: (status) {
          if (kDebugMode) debugPrint('NAVI-EYES.Stt: estado=$status');
          if (status == SpeechToText.doneStatus) {
            _released();
            _finish();
          }
        },
        onError: (error) {
          if (kDebugMode) {
            debugPrint(
              'NAVI-EYES.Stt: error=${error.errorMsg} '
              'permanente=${error.permanent}',
            );
          }
          _released();
          _finish();
        },
      );
      if (ok) _localeId = await _spanishLocale();
      // Solo se recuerda el éxito: si se negó el permiso, se vuelve a pedir.
      if (ok) _available = true;
      return ok;
    } on Object {
      return false;
    }
  }

  Future<String?> _spanishLocale() async {
    try {
      final ids = (await _speech.locales()).map((l) => l.localeId).toList();
      for (final preferred in ['es_CO', 'es_419', 'es_US', 'es_MX', 'es_ES']) {
        final match = ids.where(
          (id) =>
              id.replaceAll('-', '_').toLowerCase() == preferred.toLowerCase(),
        );
        if (match.isNotEmpty) return match.first;
      }
      final spanish = ids.where((id) => id.toLowerCase().startsWith('es'));
      return spanish.isNotEmpty ? spanish.first : 'es_CO';
    } on Object {
      return 'es_CO';
    }
  }

  void _finish() {
    final onEnd = _onEnd;
    _onEnd = null;
    onEnd?.call();
  }

  /// La sesión del reconocedor de Android que sigue abierta: se completa al
  /// soltarlo («done» o error). Con el texto final la frase ya terminó, pero
  /// Android todavía cierra la sesión; si se pide otra antes, se queda
  /// colgado sin escuchar (pasaba al llamar «Itan» solo) o falla con
  /// `error_client` y `error_language_unavailable`.
  Completer<void>? _open;
  DateTime? _releasedAt;
  int _generation = 0;

  /// Pausa mínima entre soltar el reconocedor y volver a abrirlo.
  static const restartGap = Duration(milliseconds: 250);
  static const releaseTimeout = Duration(milliseconds: 1200);

  void _released() {
    _releasedAt = DateTime.now();
    final open = _open;
    _open = null;
    if (open != null && !open.isCompleted) open.complete();
  }

  /// Espera a que Android suelte la sesión anterior (cancelándola si sigue).
  Future<void> _settle() async {
    final open = _open;
    if (open != null && !open.isCompleted) {
      try {
        await _speech.cancel();
      } on Object {
        /* Ya cerrándose. */
      }
      await open.future.timeout(releaseTimeout, onTimeout: _released);
    }
    final releasedAt = _releasedAt;
    if (releasedAt == null) return;
    final wait = restartGap - DateTime.now().difference(releasedAt);
    if (wait > Duration.zero) await Future<void>.delayed(wait);
  }

  @override
  Future<bool> start({
    required void Function(String words) onWords,
    required VoiceLevelListener onLevel,
    required void Function() onEnd,
    bool continuous = false,
  }) async {
    if (!await _initialize()) return false;
    final generation = ++_generation;
    _onEnd = null;
    await _settle();
    // Mientras se esperaba, se pidió parar o empezó otra escucha.
    if (generation != _generation) return true;
    _onEnd = onEnd;
    _open = Completer<void>();
    try {
      await _speech.listen(
        onResult: (result) {
          if (kDebugMode) {
            debugPrint(
              'NAVI-EYES.Stt: ${result.finalResult ? 'final' : 'parcial'} '
              '${continuous ? '(fondo)' : '(orden)'} '
              '${[for (final a in result.alternates) '"${a.recognizedWords}"'].join(' | ')}',
            );
          }
          onWords(
            continuous
                ? pickWakeTranscript([
                        for (final alternative in result.alternates)
                          alternative.recognizedWords,
                      ]) ??
                      result.recognizedWords
                : result.recognizedWords,
          );
          if (result.finalResult) _finish();
        },
        // Android entrega aprox. -2 a 10 dB.
        onSoundLevelChange: (db) => onLevel(((db + 2) / 12).clamp(0.0, 1.0)),
        listenOptions: SpeechListenOptions(
          localeId: _localeId,
          partialResults: true,
          cancelOnError: true,
          listenMode: ListenMode.confirmation,
          pauseFor: continuous ? null : pauseFor,
          listenFor: continuous ? continuousListenFor : listenFor,
        ),
      );
      return true;
    } on Object catch (error) {
      // El reconocedor sí existe pero esta vez no arrancó (p. ej. aún se
      // estaba cerrando): se termina la sesión y se reintenta después.
      if (kDebugMode) debugPrint('NAVI-EYES.Stt: no arrancó: $error');
      _released();
      scheduleMicrotask(_finish);
      return true;
    }
  }

  @override
  Future<void> stop() async {
    try {
      await _speech.stop();
    } on Object {
      _released();
      _finish();
    }
  }

  @override
  Future<void> cancel() async {
    _generation++;
    _onEnd = null;
    try {
      await _speech.cancel();
    } on Object {
      /* Ya detenido. */
    }
  }
}
