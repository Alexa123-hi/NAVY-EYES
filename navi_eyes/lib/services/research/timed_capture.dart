import 'dart:async';

import 'package:flutter/foundation.dart';

enum TimedCapturePhase { idle, countdown, running, finished }

/// Aviso a la persona (vibración y pitido los pone la pantalla).
enum TimedCaptureCue { tick, started, finished }

/// Captura con temporizador: cuenta regresiva, inicio, duración fija, detención
/// y sellado automáticos. No toca el muestreo de 1 Hz: solo llama a [start] y
/// a [stop] de la captura de siempre. Si la captura termina por otra causa
/// (detener a mano, la app pasa a segundo plano, un error), el temporizador se
/// retira sin hacer nada más.
class TimedCapture extends ChangeNotifier {
  TimedCapture({
    required this.start,
    required this.stop,
    required this.isRecording,
    required this.cue,
  });

  static const countdownSeconds = 3;
  static const defaultSeconds = 90;
  static const minimumSeconds = 10;
  static const maximumSeconds = 600;

  final Future<void> Function() start;
  final Future<void> Function() stop;
  final bool Function() isRecording;
  final void Function(TimedCaptureCue) cue;

  TimedCapturePhase phase = TimedCapturePhase.idle;

  /// Segundos que faltan de la cuenta regresiva o de la captura.
  int remaining = 0;
  Timer? _timer;

  void _set(TimedCapturePhase next, int seconds) {
    phase = next;
    remaining = seconds;
    notifyListeners();
  }

  /// Empieza la cuenta regresiva. Solo desde el reposo.
  void begin(int seconds) {
    if (phase != TimedCapturePhase.idle) return;
    if (seconds < minimumSeconds || seconds > maximumSeconds) {
      throw ArgumentError(
        'La duración va de $minimumSeconds a $maximumSeconds s.',
      );
    }
    _set(TimedCapturePhase.countdown, countdownSeconds);
    cue(TimedCaptureCue.tick);
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (remaining > 1) {
        _set(TimedCapturePhase.countdown, remaining - 1);
        cue(TimedCaptureCue.tick);
        return;
      }
      timer.cancel();
      unawaited(_run(seconds));
    });
  }

  Future<void> _run(int seconds) async {
    try {
      await start();
    } catch (_) {
      // La pantalla ya muestra por qué no se pudo iniciar.
    }
    if (!isRecording()) {
      _set(TimedCapturePhase.idle, 0);
      return;
    }
    _set(TimedCapturePhase.running, seconds);
    cue(TimedCaptureCue.started);
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!isRecording()) {
        timer.cancel();
        _set(TimedCapturePhase.idle, 0);
        return;
      }
      if (remaining > 1) {
        _set(TimedCapturePhase.running, remaining - 1);
        return;
      }
      timer.cancel();
      unawaited(_finish());
    });
  }

  Future<void> _finish() async {
    await stop();
    cue(TimedCaptureCue.finished);
    _set(TimedCapturePhase.finished, 0);
  }

  /// Cancela la cuenta regresiva (aún no se ha grabado nada).
  void cancelCountdown() {
    if (phase != TimedCapturePhase.countdown) return;
    _timer?.cancel();
    _set(TimedCapturePhase.idle, 0);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}
