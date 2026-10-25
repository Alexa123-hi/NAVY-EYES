import '../../models/detected_object.dart';
import '../../models/traffic_light_observation.dart';

class TrafficLightAnnouncerConfig {
  const TrafficLightAnnouncerConfig({
    this.stableObservations = 2,
    this.repeatAfter = const Duration(seconds: 20),
    this.forgetAfter = const Duration(seconds: 6),
  });

  /// Inferencias seguidas con el mismo color antes de decirlo (~0,9 s con
  /// YOLO cada 450 ms): un solo cuadro mal clasificado no se anuncia.
  final int stableObservations;

  /// Si el semáforo sigue igual, se recuerda cada este tiempo.
  final Duration repeatAfter;

  /// Sin ver un semáforo encendido este tiempo, se olvida el último anuncio:
  /// el próximo que aparezca se dice aunque tenga el mismo color.
  final Duration forgetAfter;
}

/// Lo que Mark dirá del semáforo.
class TrafficLightAnnouncement {
  const TrafficLightAnnouncement({
    required this.state,
    required this.message,
    required this.changed,
  });

  final TrafficLightState state;
  final String message;

  /// El semáforo cambió de color desde el último anuncio.
  final bool changed;
}

/// Decide cuándo anunciar el semáforo que tiene la persona delante.
///
/// - Se elige el semáforo encendido más relevante: el del frente y, entre
///   varios, el más grande (el más cercano).
/// - Solo se anuncia un color estable ([TrafficLightAnnouncerConfig.stableObservations]).
/// - Se vuelve a anunciar si cambia de color o, si sigue igual, cada
///   [TrafficLightAnnouncerConfig.repeatAfter].
/// - Nunca dice que es seguro cruzar: con verde pide cruzar con precaución.
class TrafficLightAnnouncer {
  TrafficLightAnnouncer([this.config = const TrafficLightAnnouncerConfig()]);

  final TrafficLightAnnouncerConfig config;

  TrafficLightState? _candidate;
  HorizontalPosition? _candidatePosition;
  int _streak = 0;
  TrafficLightState? _announced;
  DateTime? _announcedAt;
  DateTime? _lastLitSeen;
  DetectedObject? _current;

  /// El semáforo encendido que se está siguiendo (estable o no), para
  /// responder «¿cómo está el semáforo?».
  DetectedObject? get current => _current;

  void reset() {
    _candidate = null;
    _candidatePosition = null;
    _streak = 0;
    _announced = null;
    _announcedAt = null;
    _lastLitSeen = null;
    _current = null;
  }

  /// Se llama con cada resultado de YOLO.
  void observe(List<DetectedObject> objects, DateTime now) {
    final main = mainTrafficLight(objects);
    final state = main?.trafficLight?.state;
    if (main == null || state == null || !state.isLit) {
      _current = null;
      _candidate = null;
      _streak = 0;
      final lastSeen = _lastLitSeen;
      if (lastSeen != null && now.difference(lastSeen) > config.forgetAfter) {
        _announced = null;
        _announcedAt = null;
        _lastLitSeen = null;
      }
      return;
    }
    _current = main;
    _lastLitSeen = now;
    _streak = state == _candidate ? _streak + 1 : 1;
    _candidate = state;
    _candidatePosition = main.horizontalPosition;
  }

  /// El anuncio pendiente, si toca; al devolverlo se da por dicho.
  TrafficLightAnnouncement? take(DateTime now) {
    final state = _candidate;
    if (state == null || _streak < config.stableObservations) return null;
    final announcedAt = _announcedAt;
    final changed = _announced != null && _announced != state;
    final due =
        _announced != state ||
        announcedAt == null ||
        now.difference(announcedAt) >= config.repeatAfter;
    if (!due) return null;
    _announced = state;
    _announcedAt = now;
    return TrafficLightAnnouncement(
      state: state,
      message: trafficLightMessage(
        state,
        _candidatePosition ?? HorizontalPosition.center,
        changed: changed,
      ),
      changed: changed,
    );
  }
}

/// El semáforo encendido que importa: los del frente primero y, entre ellos,
/// el más grande (el más cercano). Null si no hay ninguno encendido.
DetectedObject? mainTrafficLight(List<DetectedObject> objects) {
  DetectedObject? best;
  double bestScore = -1;
  for (final object in objects) {
    final state = object.trafficLight?.state;
    if (object.label != 'traffic light' || state == null || !state.isLit) {
      continue;
    }
    final score =
        object.relativeArea *
        (object.horizontalPosition == HorizontalPosition.center ? 2 : 1);
    if (score > bestScore) {
      best = object;
      bestScore = score;
    }
  }
  return best;
}

/// Frase con el color del semáforo y qué hacer.
String trafficLightMessage(
  TrafficLightState state,
  HorizontalPosition position, {
  bool changed = false,
}) {
  final where = switch (position) {
    HorizontalPosition.left => ' a tu izquierda',
    HorizontalPosition.center => ' al frente',
    HorizontalPosition.right => ' a tu derecha',
  };
  final opening = changed
      ? 'El semáforo$where cambió a ${state.spanishLabel}.'
      : 'Semáforo en ${state.spanishLabel}$where.';
  return switch (state) {
    TrafficLightState.red => '$opening Detente y espera, no cruces todavía.',
    TrafficLightState.yellow =>
      '$opening No empieces a cruzar; espera al siguiente verde.',
    TrafficLightState.green =>
      '$opening Si vas a cruzar, hazlo con precaución: escucha el tráfico, '
          'atento a los carros que giran, y usa tu bastón.',
    _ => opening,
  };
}

/// Respuesta a «¿cómo está el semáforo?» con lo que se ve ahora.
String trafficLightStatusMessage(DetectedObject? light) {
  final state = light?.trafficLight?.state;
  if (light == null || state == null || !state.isLit) {
    return 'No veo un semáforo encendido ahora. Apunta el teléfono hacia el '
        'frente, un poco hacia arriba, y quédate quieto un momento.';
  }
  return trafficLightMessage(state, light.horizontalPosition);
}
