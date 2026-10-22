import 'dart:async';

import 'package:speech_to_text/speech_to_text.dart';

import 'voice_output.dart';

/// Reconocimiento de voz; inyectable en tests.
abstract interface class SpeechListener {
  /// Empieza a escuchar. `false` si no hay reconocedor o se negó el
  /// micrófono. [onEnd] se llama una sola vez, al terminar por silencio, por
  /// [stop] o por error.
  Future<bool> start({
    required void Function(String words) onWords,
    required VoiceLevelListener onLevel,
    required void Function() onEnd,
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

  Future<bool> _initialize() async {
    final known = _available;
    if (known != null) return known;
    try {
      final ok = await _speech.initialize(
        // «notListening» llega antes del texto final; «done», después.
        onStatus: (status) {
          if (status == SpeechToText.doneStatus) _finish();
        },
        onError: (_) => _finish(),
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

  @override
  Future<bool> start({
    required void Function(String words) onWords,
    required VoiceLevelListener onLevel,
    required void Function() onEnd,
  }) async {
    if (!await _initialize()) return false;
    _onEnd = onEnd;
    try {
      await _speech.listen(
        onResult: (result) {
          onWords(result.recognizedWords);
          if (result.finalResult) _finish();
        },
        // Android entrega aprox. -2 a 10 dB.
        onSoundLevelChange: (db) => onLevel(((db + 2) / 12).clamp(0.0, 1.0)),
        listenOptions: SpeechListenOptions(
          localeId: _localeId,
          partialResults: true,
          cancelOnError: true,
          listenMode: ListenMode.confirmation,
          pauseFor: pauseFor,
          listenFor: listenFor,
        ),
      );
      return true;
    } on Object {
      // El reconocedor sí existe pero esta vez no arrancó (p. ej. aún se
      // estaba cerrando): se termina la sesión y se reintenta después.
      scheduleMicrotask(_finish);
      return true;
    }
  }

  @override
  Future<void> stop() async {
    try {
      await _speech.stop();
    } on Object {
      _finish();
    }
  }

  @override
  Future<void> cancel() async {
    _onEnd = null;
    try {
      await _speech.cancel();
    } on Object {
      /* Ya detenido. */
    }
  }
}
