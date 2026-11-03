import '../hazard/automatic_speech.dart';

/// Prioridad de lo que Ethan dice; de mayor a menor (el orden importa).
enum AnnouncementPriority {
  /// Peligro inmediato en el camino: choque, bloqueo, escalón, calzada,
  /// superficie cercana. Interrumpe cualquier cosa.
  critical,

  /// Indicaciones de la ruta y el semáforo (que conserva su lugar de siempre:
  /// después de los peligros y antes de todo lo demás).
  navigation,

  /// Lo que la persona pidió: respuestas de Ethan, Gemini, OCR, ayuda.
  response,

  /// Narración del entorno y avisos informativos. Nunca espera: si no puede
  /// sonar ahora, se descarta.
  information;

  /// Tiene prioridad para cortar una locución de [other] (misma prioridad:
  /// la última manda). Solo las advertencias cortan
  /// ([Announcement.isWarning]).
  bool canInterrupt(AnnouncementPriority other) => index <= other.index;
}

/// De dónde sale (para deduplicar, depurar y, después, para la política).
enum AnnouncementKind { hazard, trafficLight, guidance, response, narration }

/// Un candidato a decirse en voz alta. Lo produce quien sabe *qué* decir (los
/// avisos, la ruta, Ethan); [SpeechArbiter] decide *cuándo* y si se dice.
class Announcement {
  Announcement({
    required this.message,
    required this.priority,
    AnnouncementKind? kind,
    this.dedupKey,
    Duration? ttl,
    this.haptic,
    this.listenAfter = false,
    this.turn,
    this.waitsForResponse = false,
    required this.createdAt,
  }) : kind = kind ?? _defaultKind(priority),
       ttl = ttl ?? defaultTtl(priority);

  /// Si Ethan está respondiendo a la persona, espera a que termine en vez de
  /// cortarlo (avisos P1: un vehículo cerca, una señal de pare, un bache más
  /// adelante). Un peligro inmediato (P0) sí corta.
  final bool waitsForResponse;

  final String message;
  final AnnouncementPriority priority;
  final AnnouncementKind kind;

  /// Un peligro o el semáforo: lo único que corta a Ethan mientras habla.
  /// Lo demás (la ruta, una respuesta, la narración) espera a que termine.
  bool get isWarning =>
      priority == AnnouncementPriority.critical ||
      kind == AnnouncementKind.hazard ||
      kind == AnnouncementKind.trafficLight;

  /// Dos con la misma clave y el mismo texto son el mismo aviso: el segundo
  /// no se repite. Con la misma clave y otro texto, el nuevo reemplaza al que
  /// esperaba turno.
  final String? dedupKey;

  /// Tras este tiempo esperando turno ya no vale la pena decirlo.
  final Duration ttl;

  /// Vibración al empezar a decirlo.
  final AlertHaptic? haptic;

  /// Abrir el micrófono al terminar (una pregunta de Ethan).
  final bool listenAfter;

  /// Turno de la orden que lo pidió: si ya pasó, no se dice.
  final int? turn;

  final DateTime createdAt;

  bool isExpired(DateTime now) => now.difference(createdAt) > ttl;

  /// Cuánto puede esperar turno cada prioridad.
  static Duration defaultTtl(AnnouncementPriority priority) =>
      switch (priority) {
        AnnouncementPriority.critical => const Duration(seconds: 4),
        AnnouncementPriority.navigation => const Duration(seconds: 10),
        AnnouncementPriority.response => const Duration(seconds: 30),
        AnnouncementPriority.information => const Duration(seconds: 3),
      };

  static AnnouncementKind _defaultKind(AnnouncementPriority priority) =>
      switch (priority) {
        AnnouncementPriority.critical => AnnouncementKind.hazard,
        AnnouncementPriority.navigation => AnnouncementKind.guidance,
        AnnouncementPriority.response => AnnouncementKind.response,
        AnnouncementPriority.information => AnnouncementKind.narration,
      };
}

/// Qué pasó con un [Announcement].
enum AnnouncementOutcome {
  /// Sonó completo.
  spoken,

  /// Empezó a sonar y otro de igual o mayor prioridad lo cortó (o la persona
  /// lo calló).
  interrupted,

  /// No sonó: menos prioritario que lo que sonaba y no podía esperar, o se
  /// vació la cola (la persona dijo «Ethan, para» o volvió a hablar).
  dropped,

  /// Ya sonaba o esperaba el mismo aviso.
  duplicate,

  /// Esperó más de su [Announcement.ttl].
  expired,
}
