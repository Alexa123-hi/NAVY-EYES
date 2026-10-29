import 'dart:async';
import 'dart:ui';

import 'package:flutter/semantics.dart';
import 'package:flutter_tts/flutter_tts.dart';

import '../../models/navigation_observation.dart';
import '../../models/navigation_route.dart';
import 'navigation_coordinator.dart';
import 'navigation_math.dart';

/// Salida de voz; inyectable en tests.
abstract interface class Speaker {
  Future<void> speak(String text);
  Future<void> stop();
  Future<void> dispose();
}

/// Voz del sistema (Text-to-Speech de Android) en español.
class TtsSpeaker implements Speaker {
  final _tts = FlutterTts();

  /// Se configura una vez, con el primer mensaje.
  late final Future<void> _ready = _configure();

  Future<void> _configure() async {
    try {
      // Se fuerza español aunque la voz no esté descargada: el motor de
      // Google la usa en línea o la descarga. Sin esto, un teléfono sin la voz
      // instalada leería las indicaciones con acento inglés.
      const languages = ['es-CO', 'es-US', 'es-MX', 'es-ES'];
      var chosen = languages.last;
      for (final language in languages) {
        if (await _tts.isLanguageAvailable(language) == true) {
          chosen = language;
          break;
        }
      }
      // Solo el idioma: el motor usa su voz instalada para ese idioma. Forzar
      // una voz concreta de la lista podía elegir una no descargada o de otro
      // país, que en algunos teléfonos lee raro (incluso letra por letra).
      await _tts.setLanguage(chosen);
      await _tts.setSpeechRate(0.5);
      await _tts.setPitch(1.0);
      await _tts.setVolume(1.0);
      // [speak] termina cuando acaba la frase (lo usa el indicador de voz).
      await _tts.awaitSpeakCompletion(true);
    } on Object {
      /* Sin motor de voz: las indicaciones siguen en pantalla y TalkBack. */
    }
  }

  @override
  Future<void> speak(String text) async {
    await _ready;
    try {
      await _tts.speak(text);
    } on Object {
      /* Ver _configure. */
    }
  }

  @override
  Future<void> stop() async {
    try {
      await _tts.stop();
    } on Object {
      /* Ver _configure. */
    }
  }

  @override
  Future<void> dispose() => stop();
}

/// Envía las indicaciones a TalkBack como anuncio de accesibilidad: se leen
/// con la voz y velocidad que el usuario configuró en el lector de pantalla.
class ScreenReaderSpeaker implements Speaker {
  @override
  Future<void> speak(String text) async {
    final view = PlatformDispatcher.instance.implicitView;
    if (view == null) return;
    await SemanticsService.sendAnnouncement(view, text, TextDirection.ltr);
  }

  /// Un anuncio ya enviado no se puede cortar; TalkBack lo termina.
  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}
}

/// Una sola voz para las indicaciones: con TalkBack activo habla a través de
/// él ([ScreenReaderSpeaker]); sin TalkBack usa el TTS ([TtsSpeaker]). Así
/// nunca suenan dos voces a la vez. Se consulta en cada mensaje, por lo que
/// activar o desactivar TalkBack durante la navegación también funciona.
class AdaptiveSpeaker implements Speaker {
  AdaptiveSpeaker({
    Speaker? tts,
    Speaker? screenReader,
    bool Function()? screenReaderActive,
  }) : _tts = tts ?? TtsSpeaker(),
       _screenReader = screenReader ?? ScreenReaderSpeaker(),
       _screenReaderActive = screenReaderActive ?? isScreenReaderActive;

  final Speaker _tts;
  final Speaker _screenReader;
  final bool Function() _screenReaderActive;

  @override
  Future<void> speak(String text) async {
    if (_screenReaderActive()) {
      // Si el TTS estaba hablando cuando se activó TalkBack, se calla.
      await _tts.stop();
      await _screenReader.speak(text);
    } else {
      await _tts.speak(text);
    }
  }

  @override
  Future<void> stop() => _tts.stop();

  @override
  Future<void> dispose() async {
    await _tts.dispose();
    await _screenReader.dispose();
  }
}

/// `true` si TalkBack (u otro lector de pantalla) está activo.
bool isScreenReaderActive() =>
    PlatformDispatcher.instance.accessibilityFeatures.accessibleNavigation;

/// Indicaciones habladas durante la navegación.
///
/// Observa el [NavigationCoordinator] sin modificarlo. Avanza por los pasos
/// con la misma regla que el coordinador (paso cumplido a 12 m de su final) y
/// anuncia la maniobra siguiente antes de llegar a ella:
/// - al iniciar: destino, distancia total y primera indicación;
/// - a ~[preparationMeters]: «En 50 metros, gira a la izquierda…»;
/// - a ~[imminentMeters]: «Gira a la izquierda…»;
/// - cerca del final: «Tu destino está a 30 metros» y «Has llegado…»;
/// - desviación y ruta recalculada.
class VoiceGuidance {
  VoiceGuidance({
    required this.coordinator,
    Speaker? speaker,
    DateTime Function()? now,
    this.startNote,
  }) : _speaker = speaker ?? AdaptiveSpeaker(),
       _now = now ?? DateTime.now {
    coordinator.addListener(_onChanged);
  }

  final NavigationCoordinator coordinator;

  /// Frase que se añade al anunciar el inicio (p. ej. cómo llevar el teléfono
  /// para que la cámara vea el camino).
  final String? startNote;
  final Speaker _speaker;
  final DateTime Function() _now;

  static const preparationMeters = 60.0;
  static const imminentMeters = 18.0;
  static const stepReachedMeters = 12.0;
  static const arrivalNoticeMeters = 35.0;
  static const arrivedMeters = 12.0;
  static const deviationRepeat = Duration(seconds: 30);

  bool _enabled = true;
  bool get enabled => _enabled;

  /// Silenciar corta también lo que se esté diciendo.
  void setEnabled(bool value) {
    _enabled = value;
    if (!value) unawaited(_speaker.stop());
  }

  bool _wasNavigating = false;
  NavigationRoute? _route;
  int _stepIndex = 0;
  bool _preparedForStep = false;
  bool _imminentForStep = false;
  bool _arrivalNoticed = false;
  bool _arrived = false;

  /// Ya dijo «Has llegado a tu destino» en la ruta actual.
  bool get arrived => _arrived;
  DateTime? _lastDeviation;
  bool _disposed = false;

  /// Último texto hablado (útil para la interfaz y los tests).
  String? lastSpoken;

  /// Cuándo se dijo [lastSpoken]: permite repetirlo si un aviso de obstáculo
  /// lo interrumpió.
  DateTime? lastSpokenAt;

  void _onChanged() {
    if (_disposed) return;
    // El coordinador notifica el primer estado «navegando» justo antes de
    // abrir el stream GPS; la observación ya lo refleja.
    final navigating =
        coordinator.isNavigating ||
        coordinator.observation.state == NavigationServiceState.navigating;
    if (!navigating) {
      if (_wasNavigating) _reset();
      _wasNavigating = false;
      return;
    }
    final route = coordinator.route;
    final location = coordinator.location;
    if (route == null || location == null || !location.available) return;
    final point = GeoPoint(location.latitude!, location.longitude!);

    if (!_wasNavigating) {
      _wasNavigating = true;
      _startRoute(route, point, recalculated: false);
      return;
    }
    if (!identical(route, _route)) {
      _startRoute(route, point, recalculated: true);
      return;
    }
    if (coordinator.observation.message == 'Posible desviación de la ruta.') {
      final last = _lastDeviation;
      if (last == null || _now().difference(last) >= deviationRepeat) {
        _lastDeviation = _now();
        _say('Te desviaste de la ruta. Recalculando.');
      }
      return;
    }
    _progress(route, point);
  }

  void _startRoute(
    NavigationRoute route,
    GeoPoint point, {
    required bool recalculated,
  }) {
    _route = route;
    _stepIndex = 0;
    _preparedForStep = false;
    _imminentForStep = false;
    _arrivalNoticed = false;
    _arrived = false;
    _advanceSteps(route, point);
    final step = route.steps[_stepIndex];
    final first = spokenInstruction(step.instruction);
    if (recalculated) {
      _say('Ruta recalculada. $first');
    } else {
      _say(
        'Iniciando navegación hacia ${route.destination.name}. '
        '${spokenDistance(route.distanceMeters)} en total. $first'
        '${startNote == null ? '' : ' $startNote'}',
      );
    }
  }

  void _advanceSteps(NavigationRoute route, GeoPoint point) {
    while (_stepIndex < route.steps.length - 1 &&
        geographicDistanceMeters(point, route.steps[_stepIndex].end) <=
            stepReachedMeters) {
      _stepIndex++;
      _preparedForStep = false;
      _imminentForStep = false;
    }
  }

  void _progress(NavigationRoute route, GeoPoint point) {
    _advanceSteps(route, point);
    final isLast = _stepIndex == route.steps.length - 1;
    final step = route.steps[_stepIndex];
    final toStepEnd = geographicDistanceMeters(point, step.end);

    if (isLast) {
      final destination = GeoPoint(
        route.destination.latitude,
        route.destination.longitude,
      );
      final toDestination = geographicDistanceMeters(point, destination);
      if (!_arrived && toDestination <= arrivedMeters) {
        _arrived = true;
        _say('Has llegado a tu destino, ${route.destination.name}.');
      } else if (!_arrivalNoticed &&
          !_arrived &&
          toDestination <= arrivalNoticeMeters) {
        _arrivalNoticed = true;
        _say('Tu destino está a ${spokenDistance(toDestination)}.');
      }
      return;
    }

    final next = spokenInstruction(route.steps[_stepIndex + 1].instruction);
    if (!_imminentForStep && toStepEnd <= imminentMeters) {
      _imminentForStep = true;
      _preparedForStep = true;
      _say(next);
    } else if (!_preparedForStep &&
        toStepEnd <= preparationMeters &&
        step.distanceMeters > preparationMeters) {
      _preparedForStep = true;
      _say('En ${spokenDistance(toStepEnd)}, ${_lowerFirst(next)}');
    }
  }

  void _say(String text) {
    lastSpoken = text;
    lastSpokenAt = _now();
    if (_enabled) unawaited(_speaker.speak(text));
  }

  /// Repite la indicación actual (botón «Repetir indicación»).
  void repeat() {
    final text = currentInstruction();
    if (text != null) _say(text);
  }

  /// La indicación del tramo actual y la maniobra que sigue, con la distancia
  /// desde donde está la persona. `null` sin ruta. Ethan la dice cuando se la
  /// piden por voz («repíteme la instrucción»), aunque las indicaciones estén
  /// silenciadas.
  String? currentInstruction() {
    final route = _route ?? coordinator.route;
    if (route == null || route.steps.isEmpty) return null;
    final index = _stepIndex.clamp(0, route.steps.length - 1);
    final step = route.steps[index];
    final location = coordinator.location;
    final distance = location != null && location.available
        ? geographicDistanceMeters(
            GeoPoint(location.latitude!, location.longitude!),
            step.end,
          )
        : step.distanceMeters;
    final now = spokenInstruction(step.instruction);
    if (index == route.steps.length - 1) {
      return '$now. Tu destino está a ${spokenDistance(distance)}.';
    }
    final next = spokenInstruction(route.steps[index + 1].instruction);
    return '$now. En ${spokenDistance(distance)}, ${_lowerFirst(next)}';
  }

  void _reset() {
    _route = null;
    _stepIndex = 0;
    _lastDeviation = null;
    unawaited(_speaker.stop());
  }

  void dispose() {
    _disposed = true;
    coordinator.removeListener(_onChanged);
    unawaited(_speaker.dispose());
  }
}

String _lowerFirst(String text) =>
    text.isEmpty ? text : text[0].toLowerCase() + text.substring(1);

/// Distancia redondeada como se diría en voz alta.
String spokenDistance(double meters) {
  if (meters >= 1000) {
    final km = (meters / 100).round() / 10;
    final text = km == km.roundToDouble()
        ? km.toStringAsFixed(0)
        : km.toStringAsFixed(1).replaceAll('.', ',');
    return '$text ${km == 1 ? 'kilómetro' : 'kilómetros'}';
  }
  final rounded = meters < 100
      ? ((meters / 10).round() * 10).clamp(10, 100)
      : (meters / 50).round() * 50;
  return '$rounded metros';
}

/// Expande abreviaturas de direcciones colombianas para que la voz las lea
/// bien («Cra. 24b» → «carrera 24 B»).
String spokenInstruction(String instruction) {
  var text = instruction.trim();
  const words = <String, String>{
    r'Cra\.?': 'carrera',
    r'Crr\.?': 'carrera',
    r'Kra\.?': 'carrera',
    r'Kr\.?': 'carrera',
    r'Cr\.?': 'carrera',
    r'Cl\.?': 'calle',
    r'Cll\.?': 'calle',
    r'Clle\.?': 'calle',
    r'Ak\.?': 'avenida carrera',
    r'Ac\.?': 'avenida calle',
    r'Av\.?': 'avenida',
    r'Dg\.?': 'diagonal',
    r'Diag\.?': 'diagonal',
    r'Tv\.?': 'transversal',
    r'Trv\.?': 'transversal',
    r'Tr\.?': 'transversal',
    r'Transv\.?': 'transversal',
    r'Mz\.?': 'manzana',
  };
  words.forEach((pattern, replacement) {
    text = text.replaceAllMapped(
      RegExp('\\b$pattern(?=\\s|\\d)', caseSensitive: false),
      (_) => replacement,
    );
  });
  // «N° 12», «No. 12»: solo delante de un número (si no, «No» es la palabra).
  text = text.replaceAll(
    RegExp(r'\bN(?:[°º]|o\.)\s*(?=\d)', caseSensitive: false),
    'número ',
  );
  // «24b» → «24 B» para que no se lea como una palabra.
  text = text.replaceAllMapped(
    RegExp(r'\b(\d+)([a-zA-Z])\b'),
    (m) => '${m[1]} ${m[2]!.toUpperCase()}',
  );
  return speakable(text);
}

/// Arreglos de pronunciación para todo lo que se dice en voz alta:
/// - «NAVI-EYES» con guion se leía a medias en inglés: se dice «Navi»;
/// - «24-10» se leía «24 menos 10»: en Colombia se dice «24 10»;
/// - «#» es «número» y los saltos de línea de Google son pausas.
String speakable(String text) => text
    .replaceAll(RegExp(r'NAVI[- ]?EYES', caseSensitive: false), 'Navi')
    // El asistente se llama «Ethan» y se pronuncia «Itan».
    .replaceAll(RegExp(r'\bEthan\b'), 'Itan')
    .replaceAll(RegExp(r'\s*\n+\s*'), '. ')
    .replaceAllMapped(RegExp(r'(\d)\s*-\s*(\d)'), (m) => '${m[1]} ${m[2]}')
    .replaceAll('#', ' número ')
    // Unidades pegadas a un número («1,2 km», «150 m», «5 min»): si no, la
    // voz las deletrea («ka eme»).
    .replaceAllMapped(
      RegExp(r'(\d+(?:[.,]\d+)?)\s*km\b', caseSensitive: false),
      (m) => '${m[1]} ${m[1] == '1' ? 'kilómetro' : 'kilómetros'}',
    )
    // «Km 5 vía al Llano»: el mojón de una carretera.
    .replaceAll(RegExp(r'\bkm\.?\s*(?=\d)', caseSensitive: false), 'kilómetro ')
    .replaceAllMapped(
      RegExp(r'(\d+(?:[.,]\d+)?)\s*m\b'),
      (m) => '${m[1]} ${m[1] == '1' ? 'metro' : 'metros'}',
    )
    .replaceAllMapped(
      RegExp(r'(\d+)\s*min\b', caseSensitive: false),
      (m) => '${m[1]} ${m[1] == '1' ? 'minuto' : 'minutos'}',
    )
    .replaceAll(RegExp(r'\baprox\.', caseSensitive: false), 'aproximadamente')
    .replaceAll(RegExp(r'\.\s*\.'), '.')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// «Cl. 15 #24-10, Villavicencio» → «calle 15 número 24 10, Villavicencio».
String spokenAddress(String address) =>
    address.split(',').map(spokenInstruction).join(', ');

/// Precisión del GPS dicha en voz alta.
String spokenAccuracy(double meters) =>
    meters < 10 ? '${meters.round()} metros' : spokenDistance(meters);

/// «5 minutos», «1 minuto», «1 hora y 10 minutos».
String spokenDuration(Duration duration) {
  final minutes = (duration.inSeconds / 60).round().clamp(1, 1 << 30);
  if (minutes < 60) return minutes == 1 ? '1 minuto' : '$minutes minutos';
  final hours = minutes ~/ 60;
  final rest = minutes % 60;
  final h = hours == 1 ? '1 hora' : '$hours horas';
  if (rest == 0) return h;
  return '$h y ${rest == 1 ? '1 minuto' : '$rest minutos'}';
}
