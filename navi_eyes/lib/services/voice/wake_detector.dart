import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Una palabra oída por el detector y cuándo (segundos desde que empezó a
/// escuchar; los dos reconocedores comparten el reloj). [conf] es qué tan
/// seguro está Vosk de ella (0–1).
typedef WakeWordTiming = ({String word, double start, double end, double conf});

/// Lo que oyó el detector.
///
/// - [free] `false`: el reconocedor del nombre, que solo distingue «Ethan»
///   (escrito «ethan», «y tan» o «ita») y las palabras para callarlo; lo
///   demás llega como `[unk]`.
/// - [free] `true`: el reconocedor libre, que escribe todo lo que se dijo
///   (solo frases terminadas). Sirve para saber qué se pidió tras el nombre.
typedef WakeHearing = ({
  String text,
  bool isFinal,
  bool free,
  List<WakeWordTiming> words,
});

typedef WakeListener = void Function(WakeHearing hearing);

/// Escucha dentro del teléfono, sin Internet, mientras se espera «Ethan»,
/// también mientras Ethan habla: usa el cancelador de eco del teléfono, así
/// su propia voz casi no se oye y se le puede interrumpir como a un altavoz
/// inteligente. Solo transcribe; si lo llamaron lo decide el asistente.
///
/// Comparte el micrófono con el reconocedor de Google: hay que pararlo
/// ([stop]) antes de abrir ese.
abstract interface class WakeDetector {
  /// Carga el modelo (la primera vez lo copia a la memoria de la app).
  Future<bool> prepare();

  /// Empieza a escuchar. `false` si no hay modelo o permiso de micrófono.
  Future<bool> start(WakeListener onHearing);

  /// Deja de escuchar y suelta el micrófono.
  Future<void> stop();
}

/// Vosk en Android (plugin `navi_wake_word`).
class PlatformWakeDetector implements WakeDetector {
  static const _methods = MethodChannel('navi_eyes/wake_word');
  static const _events = EventChannel('navi_eyes/wake_word/events');

  StreamSubscription<Object?>? _subscription;
  WakeListener? _onHearing;

  @override
  Future<bool> prepare() async {
    if (defaultTargetPlatform != TargetPlatform.android) return false;
    try {
      return await _methods.invokeMethod<bool>('prepare') ?? false;
    } on Object {
      return false;
    }
  }

  @override
  Future<bool> start(WakeListener onHearing) async {
    if (defaultTargetPlatform != TargetPlatform.android) return false;
    _onHearing = onHearing;
    _subscription ??= _events.receiveBroadcastStream().listen((event) {
      final hearing = _parse(event);
      if (hearing == null) return;
      if (kDebugMode) {
        final confs = [
          for (final w in hearing.words)
            '${w.word}=${w.conf.toStringAsFixed(2)}',
        ].join(' ');
        debugPrint(
          'NAVI-EYES.WakeDetector: ${hearing.free ? 'libre' : 'nombre'} '
          '${hearing.isFinal ? 'final' : 'parcial'} "${hearing.text}" $confs',
        );
      }
      _onHearing?.call(hearing);
    }, onError: (Object _) {});
    try {
      return await _methods.invokeMethod<bool>('start') ?? false;
    } on Object {
      return false;
    }
  }

  static WakeHearing? _parse(Object? event) {
    if (event is! Map) return null;
    final text = event['text'];
    if (text is! String) return null;
    final words = <WakeWordTiming>[
      for (final word in (event['words'] as List?) ?? const [])
        if (word is Map &&
            word['word'] is String &&
            word['start'] is num &&
            word['end'] is num)
          (
            word: word['word'] as String,
            start: (word['start'] as num).toDouble(),
            end: (word['end'] as num).toDouble(),
            conf: word['conf'] is num ? (word['conf'] as num).toDouble() : 1.0,
          ),
    ];
    return (
      text: text,
      isFinal: event['final'] == true,
      free: event['free'] == true,
      words: words,
    );
  }

  @override
  Future<void> stop() async {
    _onHearing = null;
    try {
      await _methods.invokeMethod<void>('stop');
    } on Object {
      /* Ya parado. */
    }
  }
}
