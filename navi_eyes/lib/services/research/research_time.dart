/// Tiempo relativo de una sesión de investigación: lo que ve y escribe la
/// persona («00:35», «02:10.5»). Por dentro todo sigue en el reloj monotónico
/// de la sesión (µs), que es el que tienen las filas de `capture.jsonl`.
///
/// La conversión es exacta y sin redondeos: relativo = monotónico − inicio
/// medido de la captura (`started_monotonic_us` de `closure.json`).
library;

/// Palabra que el anotador escribe para «hasta el final de la sesión».
const sessionEndKeyword = 'fin';

final _timePattern = RegExp(
  r'^(?:(\d{1,2}):)?(\d{1,3}):([0-5]\d)(?:[.,](\d{1,3}))?$',
);

/// «mm:ss», «m:ss», «h:mm:ss» y, opcionalmente, hasta milésimas («02:10.5»).
/// Devuelve microsegundos desde el inicio de la sesión. Nada se completa ni se
/// redondea: un texto que no encaja es un error ([FormatException]).
int parseSessionTime(String text) {
  final match = _timePattern.firstMatch(text.trim());
  if (match == null) {
    throw FormatException(
      'Tiempo inválido: usa mm:ss (por ejemplo 00:35 o 02:10.5).',
      text,
    );
  }
  final hours = int.parse(match.group(1) ?? '0');
  final minutes = int.parse(match.group(2)!);
  if (match.group(1) != null && minutes > 59) {
    throw FormatException('Con horas, los minutos van de 00 a 59.', text);
  }
  final seconds = int.parse(match.group(3)!);
  final fraction = (match.group(4) ?? '').padRight(3, '0');
  final millis = int.parse(fraction);
  return ((hours * 60 + minutes) * 60 + seconds) * 1000000 + millis * 1000;
}

/// µs relativos → «mm:ss.d» (décimas truncadas, nunca redondeadas hacia
/// arriba: un registro a 12,96 s se ve 00:12.9, no 00:13.0).
String formatSessionTime(int relativeUs, {bool tenths = true}) {
  if (relativeUs < 0) throw ArgumentError.value(relativeUs, 'relativeUs');
  final totalTenths = relativeUs ~/ 100000;
  final totalSeconds = totalTenths ~/ 10;
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds ~/ 60) % 60;
  final seconds = totalSeconds % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  final base = hours > 0
      ? '$hours:${two(minutes)}:${two(seconds)}'
      : '${two(minutes)}:${two(seconds)}';
  return tenths ? '$base.${totalTenths % 10}' : base;
}

/// La ventana medida de una captura cerrada: de su inicio a su parada.
class SessionWindow {
  SessionWindow({required this.startedUs, required this.stoppedUs}) {
    if (startedUs < 0 || stoppedUs < startedUs) {
      throw ArgumentError('Ventana de sesión inválida.');
    }
  }

  final int startedUs;
  final int stoppedUs;

  /// Duración medida de la captura.
  int get durationUs => stoppedUs - startedUs;

  /// El extremo exclusivo máximo de un segmento: parada + 1 µs, para que una
  /// fila justo en la parada pueda quedar dentro.
  int get exclusiveEndUs => stoppedUs + 1;

  int toRelative(int monotonicUs) {
    if (monotonicUs < startedUs || monotonicUs > exclusiveEndUs) {
      throw RangeError('Instante fuera de la sesión.');
    }
    return monotonicUs - startedUs;
  }

  int toMonotonic(int relativeUs) {
    if (relativeUs < 0) throw RangeError('Tiempo negativo.');
    return startedUs + relativeUs;
  }

  /// Interpreta «inicio – fin» escritos por la persona como el intervalo
  /// semiabierto `[inicio, fin)` en el reloj de la sesión. «fin» (palabra)
  /// significa el final exacto de la captura. Los errores se informan con su
  /// motivo; nunca se recortan ni se corrigen.
  ({int startUs, int endUs}) resolve(String start, String end) {
    final startRel = parseSessionTime(start);
    final toEnd = end.trim().toLowerCase() == sessionEndKeyword;
    final endUs = toEnd ? exclusiveEndUs : toMonotonic(parseSessionTime(end));
    final startUs = toMonotonic(startRel);
    if (startUs > stoppedUs || endUs > exclusiveEndUs) {
      throw const SegmentWindowException(SegmentWindowError.outsideSession);
    }
    if (startUs >= endUs) {
      throw const SegmentWindowException(SegmentWindowError.startNotBeforeEnd);
    }
    return (startUs: startUs, endUs: endUs);
  }
}

enum SegmentWindowError { startNotBeforeEnd, outsideSession, noRecords }

class SegmentWindowException implements Exception {
  const SegmentWindowException(this.error);
  final SegmentWindowError error;

  String get message => switch (error) {
    SegmentWindowError.startNotBeforeEnd =>
      'El inicio debe ser anterior al fin.',
    SegmentWindowError.outsideSession =>
      'El intervalo se sale de la sesión. Usa «$sessionEndKeyword» para '
          'llegar al final exacto.',
    SegmentWindowError.noRecords => 'El intervalo no contiene registros.',
  };

  @override
  String toString() => message;
}
