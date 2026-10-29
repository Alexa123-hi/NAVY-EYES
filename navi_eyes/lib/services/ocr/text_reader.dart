import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'ocr_frame.dart';
import 'recognized_text_cleanup.dart';
import 'text_recognition_engine.dart';

/// Entrega un frame de la cámara abierta; `null` si no hay uno a tiempo.
typedef OcrFrameSource = Future<OcrFrame?> Function();

/// Dice un texto y termina cuando acaba de sonar.
typedef TextSpeaker = Future<void> Function(String text);

enum TextReadStatus {
  /// Se reconoció texto y se leyó.
  read,

  /// El motor funcionó pero no encontró nada legible.
  noText,

  /// Falló algo técnico: sin cámara, sin frame o error del motor.
  failed,

  /// Petición repetida justo después de una lectura: se ignoró.
  repeated,
}

class TextReadResult {
  const TextReadResult._(this.status, {this.text, this.error});

  const TextReadResult.read(String text)
    : this._(TextReadStatus.read, text: text);
  const TextReadResult.noText() : this._(TextReadStatus.noText);
  const TextReadResult.failed(String error)
    : this._(TextReadStatus.failed, error: error);
  const TextReadResult.repeated() : this._(TextReadStatus.repeated);

  final TextReadStatus status;

  /// Lo que se leyó (solo con [TextReadStatus.read]).
  final String? text;

  /// Causa técnica (solo con [TextReadStatus.failed]); no se dice en voz.
  final String? error;
}

/// «Lee el texto»: OCR bajo demanda del frame que tiene la cámara abierta.
///
/// No corre en cada frame: solo cuando se pide. La cámara (Explorar entorno o
/// la de la navegación) se engancha con [attachCamera] y entrega el próximo
/// frame del stream que ya usa YOLO; no se abre otra cámara. Nada se guarda:
/// ni la imagen ni el texto salen de la memoria y no van al modo
/// investigación. Solo se recuerda la última lectura, para mostrarla mientras
/// se escucha ([lastResult]); quien la muestra la borra ([clearResult]).
class TextReader {
  TextReader({TextRecognitionEngine? engine, DateTime Function()? now})
    : _engine = engine ?? const MlKitTextRecognitionEngine(),
      _now = now ?? DateTime.now;

  final TextRecognitionEngine _engine;
  final DateTime Function() _now;

  static const noTextMessage = 'No encontré texto legible.';
  static const errorMessage = 'No pude leer el texto en este momento.';

  /// Tras terminar una lectura, las peticiones que lleguen durante este
  /// tiempo se ignoran: son ecos (dos callbacks de la misma orden), no una
  /// orden nueva. Una petición real tarda más en llegar, porque la persona
  /// escucha la lectura y después dice «Ethan, lee el texto» (más de un
  /// segundo y medio solo en decirlo), así que nunca se bloquea.
  static const repeatGuard = Duration(milliseconds: 1500);

  /// Tiempo máximo del motor; si se pasa, se responde con el error.
  static const recognitionTimeout = Duration(seconds: 10);

  final _cameras = <_CameraAttachment>[];
  Future<TextReadResult>? _active;
  DateTime? _finishedAt;

  /// Hay una cámara abierta que puede dar un frame.
  bool get hasCamera => _cameras.isNotEmpty;

  /// Hay una lectura en curso.
  bool get busy => _active != null;

  final _reading = ValueNotifier(false);
  final _lastResult = ValueNotifier<TextReadResult?>(null);

  /// Se está leyendo (reconociendo o diciendo el resultado).
  ValueListenable<bool> get reading => _reading;

  /// La última lectura, para verla en pantalla. Solo una, en memoria, sin
  /// historial: la siguiente la reemplaza y [clearResult] la borra.
  ValueListenable<TextReadResult?> get lastResult => _lastResult;

  /// Olvida la última lectura (al cerrarla o al salir de la pantalla).
  void clearResult() => _lastResult.value = null;

  /// Engancha la cámara abierta; devuelve la función para soltarla. Si hay
  /// varias, se usa la última.
  VoidCallback attachCamera(OcrFrameSource source) {
    final attachment = _CameraAttachment(source);
    _cameras.add(attachment);
    return () => _cameras.remove(attachment);
  }

  /// Reconoce el texto y lo dice con [speak]; sin texto o con error, dice el
  /// mensaje correspondiente. Una sola lectura a la vez: si ya hay una, se
  /// devuelve esa misma (no se repite el OCR ni la lectura).
  Future<TextReadResult> readAloud(TextSpeaker speak) {
    // Si alguien vuelve a pedirlo mientras se lee, el resultado se dice con
    // la voz de la petición más reciente (la anterior puede estar obsoleta).
    _speaker = speak;
    final active = _active;
    if (active != null) return active;
    final finished = _finishedAt;
    if (finished != null && _now().difference(finished) < repeatGuard) {
      return Future.value(const TextReadResult.repeated());
    }
    _reading.value = true;
    final run = _readAndSpeak().whenComplete(() {
      _active = null;
      _finishedAt = _now();
      _reading.value = false;
    });
    _active = run;
    return run;
  }

  TextSpeaker? _speaker;

  Future<TextReadResult> _readAndSpeak() async {
    final result = await recognize();
    // Se muestra mientras se dice.
    _lastResult.value = result;
    final speak = _speaker!;
    final message = switch (result.status) {
      TextReadStatus.read => result.text!,
      TextReadStatus.noText => noTextMessage,
      _ => errorMessage,
    };
    try {
      await speak(message);
    } on Object catch (error) {
      debugPrint('NAVI-EYES.Ocr: no se pudo decir el resultado: $error');
    }
    return result;
  }

  /// Solo reconoce (sin hablar). Nunca lanza: los fallos vuelven como
  /// [TextReadStatus.failed]. No registra el texto reconocido.
  Future<TextReadResult> recognize() async {
    if (_cameras.isEmpty) return const TextReadResult.failed('sin cámara');
    try {
      final frame = await _cameras.last.source();
      if (frame == null) {
        return const TextReadResult.failed('la cámara no entregó un frame');
      }
      final blocks = await _engine.recognize(frame).timeout(recognitionTimeout);
      final text = cleanRecognizedText(blocks);
      return text.isEmpty
          ? const TextReadResult.noText()
          : TextReadResult.read(text);
    } on Object catch (error) {
      debugPrint('NAVI-EYES.Ocr: falló el reconocimiento: $error');
      return TextReadResult.failed('$error');
    }
  }
}

class _CameraAttachment {
  _CameraAttachment(this.source);
  final OcrFrameSource source;
}

/// Da acceso al [TextReader] de la app desde las pantallas con cámara.
class TextReaderScope extends InheritedWidget {
  const TextReaderScope({
    super.key,
    required this.reader,
    required super.child,
  });

  final TextReader reader;

  static TextReader? read(BuildContext context) =>
      context.getInheritedWidgetOfExactType<TextReaderScope>()?.reader;

  @override
  bool updateShouldNotify(TextReaderScope oldWidget) =>
      !identical(reader, oldWidget.reader);
}
