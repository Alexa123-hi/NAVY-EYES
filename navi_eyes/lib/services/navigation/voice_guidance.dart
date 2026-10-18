import 'dart:async';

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
      await _tts.setLanguage(chosen);
      // Prefiere una voz española local si existe (sin red).
      final voices = await _tts.getVoices;
      if (voices is List) {
        final spanish = voices
            .whereType<Map<Object?, Object?>>()
            .where((v) => '${v['locale']}'.toLowerCase().startsWith('es'))
            .toList();
        if (spanish.isNotEmpty) {
          final voice = spanish.firstWhere(
            (v) => '${v['locale']}'.toLowerCase() == chosen.toLowerCase(),
            orElse: () => spanish.first,
          );
          await _tts.setVoice({
            'name': '${voice['name']}',
            'locale': '${voice['locale']}',
          });
        }
      }
      await _tts.setSpeechRate(0.5);
      await _tts.setPitch(1.0);
      await _tts.setVolume(1.0);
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
  }) : _speaker = speaker ?? TtsSpeaker(),
       _now = now ?? DateTime.now {
    coordinator.addListener(_onChanged);
  }

  final NavigationCoordinator coordinator;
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
  DateTime? _lastDeviation;
  bool _disposed = false;

  /// Último texto hablado (útil para la interfaz y los tests).
  String? lastSpoken;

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
        '${spokenDistance(route.distanceMeters)} en total. $first',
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
    if (_enabled) unawaited(_speaker.speak(text));
  }

  /// Repite la indicación actual (botón «Repetir indicación»).
  void repeat() {
    final route = _route ?? coordinator.route;
    if (route == null) return;
    final location = coordinator.location;
    final step = route.steps[_stepIndex.clamp(0, route.steps.length - 1)];
    final distance = location != null && location.available
        ? geographicDistanceMeters(
            GeoPoint(location.latitude!, location.longitude!),
            step.end,
          )
        : step.distanceMeters;
    _say(
      '${spokenInstruction(step.instruction)}. '
      'Siguiente punto a ${spokenDistance(distance)}.',
    );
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
    r'Kr\.?': 'carrera',
    r'Cl\.?': 'calle',
    r'Clle\.?': 'calle',
    r'Ak\.?': 'avenida carrera',
    r'Ac\.?': 'avenida calle',
    r'Av\.?': 'avenida',
    r'Dg\.?': 'diagonal',
    r'Tv\.?': 'transversal',
    r'Trv\.?': 'transversal',
  };
  words.forEach((pattern, replacement) {
    text = text.replaceAllMapped(
      RegExp('\\b$pattern(?=\\s|\\d)', caseSensitive: false),
      (_) => replacement,
    );
  });
  // «24b» → «24 B» para que no se lea como una palabra.
  text = text.replaceAllMapped(
    RegExp(r'\b(\d+)([a-zA-Z])\b'),
    (m) => '${m[1]} ${m[2]!.toUpperCase()}',
  );
  text = text.replaceAll('#', 'número ');
  return text.replaceAll(RegExp(r'\s+'), ' ').trim();
}
