import 'dart:async';

import 'package:flutter/foundation.dart';

import '../hazard/automatic_speech.dart';
import 'announcement.dart';

/// Dice un texto y termina cuando acaba de sonar (o cuando otro lo corta).
typedef ArbiterSpeak =
    Future<void> Function(String text, {required bool listenAfter, int? turn});

/// Vibra.
typedef ArbiterHaptics = Future<void> Function(AlertHaptic haptic);

/// El único canal de voz de NAVI-EYES: todo lo que se dice pasa por aquí.
///
/// Decide la comunicación, nunca la percepción: lo que no se dice sigue en la
/// escena para responder después.
///
/// - Una sola locución a la vez ([current]).
/// - Ethan termina lo que está diciendo: solo lo corta una advertencia
///   ([Announcement.isWarning]) de igual o mayor prioridad; un aviso crítico
///   corta cualquier cosa. Un aviso P1 no corta el semáforo. Que la persona lo llame o lo calle lo corta por
///   fuera ([silence]).
/// - Lo demás espera turno (navegación y respuestas, hasta su
///   [Announcement.ttl]) o se descarta (información: si no puede sonar ya,
///   ya no describe lo que pasa).
/// - Deduplica por [Announcement.dedupKey] y vibra al empezar.
/// - Al callarlo la persona («Ethan, para») o al volver a hablarle, se vacía
///   la cola: lo pendiente ya no corresponde.
///
/// Con TalkBack la voz es del lector de pantalla y Android no deja cortarla:
/// el árbitro decide igual el orden, pero un aviso nuevo puede sonar después
/// de que TalkBack termine la frase en curso.
class SpeechArbiter {
  SpeechArbiter({
    required ArbiterSpeak speak,
    ArbiterHaptics? haptics,
    DateTime Function()? now,
  }) : _speak = speak,
       _haptics = haptics,
       _now = now ?? DateTime.now;

  final ArbiterSpeak _speak;
  final ArbiterHaptics? _haptics;
  final DateTime Function() _now;

  _Entry? _current;
  final _pending = <_Entry>[];
  final _speaking = ValueNotifier<Announcement?>(null);

  /// Lo que suena ahora.
  Announcement? get current => _current?.announcement;

  /// Lo que suena ahora, para que la interfaz lo muestre (p. ej. el peligro
  /// que se está avisando). Solo para observar: no cambia lo que se dice.
  ValueListenable<Announcement?> get speaking => _speaking;

  /// Lo que espera turno, en el orden en que sonará.
  List<Announcement> get pending => [
    for (final entry in _ordered()) entry.announcement,
  ];

  /// Suena un aviso (peligro o semáforo): el semáforo no lo corta.
  bool get speakingUrgent {
    final kind = current?.kind;
    return kind == AnnouncementKind.hazard ||
        kind == AnnouncementKind.trafficLight;
  }

  /// Pide decir [announcement]; termina cuando sonó, lo cortaron o se
  /// descartó.
  Future<AnnouncementOutcome> submit(Announcement announcement) {
    final now = _now();
    if (announcement.isExpired(now)) {
      return Future.value(AnnouncementOutcome.expired);
    }
    final quietUntil = _narrationQuietUntil;
    if (announcement.kind == AnnouncementKind.narration &&
        quietUntil != null &&
        now.isBefore(quietUntil)) {
      return Future.value(AnnouncementOutcome.dropped);
    }
    final key = announcement.dedupKey;
    if (key != null) {
      final current = _current?.announcement;
      if (current != null &&
          current.dedupKey == key &&
          current.message == announcement.message) {
        return Future.value(AnnouncementOutcome.duplicate);
      }
      for (final entry in _pending.toList()) {
        if (entry.announcement.dedupKey != key) continue;
        if (entry.announcement.message == announcement.message) {
          return Future.value(AnnouncementOutcome.duplicate);
        }
        // El más nuevo reemplaza al que esperaba.
        _pending.remove(entry);
        entry.finish(AnnouncementOutcome.dropped);
      }
    }
    final entry = _Entry(announcement);
    final current = _current;
    // Un aviso P1 (no crítico) no corta el semáforo: espera a que termine.
    final waits =
        (announcement.waitsForResponse &&
            current?.announcement.priority == AnnouncementPriority.response) ||
        (current?.announcement.kind == AnnouncementKind.trafficLight &&
            announcement.kind == AnnouncementKind.hazard &&
            announcement.priority != AnnouncementPriority.critical);
    if (current == null ||
        (!waits &&
            announcement.isWarning &&
            announcement.priority.canInterrupt(
              current.announcement.priority,
            ))) {
      _start(entry);
    } else if (announcement.priority == AnnouncementPriority.information) {
      return Future.value(AnnouncementOutcome.dropped);
    } else {
      _pending.add(entry);
    }
    return entry.done.future;
  }

  /// La persona calló a Ethan o volvió a hablarle: lo que suena cuenta como
  /// interrumpido y lo pendiente se descarta. (La voz la corta quien calla.)
  void silence() {
    _current?.interrupted = true;
    clearPending();
  }

  /// La persona pidió silencio («cállate»): durante [duration] no se narra lo
  /// que ve la cámara. Los peligros, el semáforo, la ruta y las respuestas
  /// siguen sonando.
  void quietNarration(Duration duration) {
    _narrationQuietUntil = _now().add(duration);
  }

  /// Vuelve a narrar (la persona pidió que describa o le volvió a hablar de
  /// lo que ve).
  void resumeNarration() => _narrationQuietUntil = null;

  /// La narración está en pausa por un «cállate».
  bool get narrationQuiet {
    final until = _narrationQuietUntil;
    return until != null && _now().isBefore(until);
  }

  DateTime? _narrationQuietUntil;

  /// Descarta todo lo que espera turno.
  void clearPending() {
    for (final entry in _pending) {
      entry.finish(AnnouncementOutcome.dropped);
    }
    _pending.clear();
  }

  void _start(_Entry entry) {
    final previous = _current;
    if (previous != null) previous.interrupted = true;
    _current = entry;
    _speaking.value = entry.announcement;
    final haptic = entry.announcement.haptic;
    if (haptic != null) unawaited(_haptics?.call(haptic));
    final announcement = entry.announcement;
    unawaited(
      _speak(
        announcement.message,
        listenAfter: announcement.listenAfter,
        turn: announcement.turn,
      ).catchError((Object _) {}).whenComplete(() {
        entry.finish(
          entry.interrupted
              ? AnnouncementOutcome.interrupted
              : AnnouncementOutcome.spoken,
        );
        if (identical(_current, entry)) {
          _current = null;
          _speaking.value = null;
          _next();
        }
      }),
    );
  }

  void _next() {
    while (_current == null) {
      final ordered = _ordered();
      if (ordered.isEmpty) return;
      final entry = ordered.first;
      _pending.remove(entry);
      if (entry.announcement.isExpired(_now())) {
        entry.finish(AnnouncementOutcome.expired);
        continue;
      }
      _start(entry);
    }
  }

  /// Por prioridad y, dentro de ella, por orden de llegada.
  List<_Entry> _ordered() => _pending.toList()
    ..sort((a, b) {
      final byPriority = a.announcement.priority.index.compareTo(
        b.announcement.priority.index,
      );
      return byPriority != 0 ? byPriority : a.order.compareTo(b.order);
    });
}

class _Entry {
  _Entry(this.announcement) : order = _counter++;

  static int _counter = 0;

  final Announcement announcement;
  final int order;
  final done = Completer<AnnouncementOutcome>();

  /// Otro empezó a sonar encima mientras este sonaba.
  bool interrupted = false;

  void finish(AnnouncementOutcome outcome) {
    if (!done.isCompleted) done.complete(outcome);
  }
}
