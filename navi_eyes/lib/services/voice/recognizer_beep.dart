import 'package:flutter/services.dart';

/// Silencia el pitido del reconocedor de Android mientras Ethan escucha por su
/// cuenta (sin esto, en escucha continua sonaba un «clic» cada pocos
/// segundos). Inyectable en tests.
abstract interface class RecognizerBeepGuard {
  /// [music] `false` mientras Ethan habla: su voz va por ese canal.
  Future<void> mute({required bool music});

  /// Antes de cualquier sonido de Ethan (su voz, la campanita).
  Future<void> unmute();
}

/// Implementación nativa (`RecognizerBeepMuter.kt`). Si el canal no existe
/// (tests, otra plataforma) no hace nada.
class PlatformRecognizerBeepGuard implements RecognizerBeepGuard {
  const PlatformRecognizerBeepGuard();

  static const _channel = MethodChannel('navi_eyes/recognizer_beep');

  /// Nunca se hace esperar a la voz ni al micrófono por esto.
  static const _timeout = Duration(milliseconds: 400);

  @override
  Future<void> mute({required bool music}) async {
    try {
      await _channel
          .invokeMethod<void>('mute', {'music': music})
          .timeout(_timeout);
    } on Object {
      /* Sin canal: suena el pitido, nada más. */
    }
  }

  @override
  Future<void> unmute() async {
    try {
      await _channel.invokeMethod<void>('unmute').timeout(_timeout);
    } on Object {
      /* Sin canal. */
    }
  }
}
