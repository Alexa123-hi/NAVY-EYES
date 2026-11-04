import '../../models/detected_object.dart';
import '../../models/traffic_light_observation.dart';

class TrafficLightAnnouncerConfig {
  const TrafficLightAnnouncerConfig({
    this.stableObservations = 2,
    this.repeatAfter = const Duration(seconds: 20),
    this.forgetAfter = const Duration(seconds: 6),
    this.missingTolerance = const Duration(milliseconds: 1500),
  });

  /// Observaciones con el mismo estado antes de decirlo (~0,9 s con YOLO cada
  /// 450 ms): un solo cuadro mal clasificado no se anuncia.
  final int stableObservations;

  /// Si el semáforo sigue igual, se recuerda cada este tiempo.
  final Duration repeatAfter;

  /// Sin ver un semáforo encendido este tiempo, se olvida el último anuncio:
  /// el próximo que aparezca se dice aunque tenga el mismo color.
  final Duration forgetAfter;

  /// Cuadros sueltos sin semáforo (el zoom corre en ciclos alternos, o YOLO lo
  /// pierde un momento) no reinician la racha si duran menos que esto.
  final Duration missingTolerance;
}

/// Lo que Ethan dirá del semáforo.
class TrafficLightAnnouncement {
  const TrafficLightAnnouncement({
    required this.state,
    required this.pedestrian,
    required this.message,
    required this.changed,
    this.conflict = false,
  });

  final TrafficLightState state;
  final bool pedestrian;
  final String message;

  /// El semáforo cambió de color desde el último anuncio.
  final bool changed;

  /// Se ven luces rojas y verdes a la vez en la misma zona: se pide esperar.
  final bool conflict;
}

typedef _Key = ({TrafficLightState state, bool pedestrian, bool conflict});

/// Percepción del semáforo: cuál se tiene delante, de qué color y si su
/// estado es estable. No decide qué decir (eso es [TrafficLightAnnouncer]);
/// lo lleva la percepción frame a frame y queda en la escena para responder
/// «¿cómo está el semáforo?».
///
/// - Se elige el semáforo encendido más relevante: si hay un peatonal
///   encendido, ese (es el de quien camina) y el de carros no se menciona; si
///   no, el de carros. Entre varios, el del frente y el más grande.
/// - Si en la misma zona hay luces rojas y verdes del mismo tipo encendidas a
///   la vez, cuenta como conflicto (se pedirá esperar por precaución).
class TrafficLightTracker {
  TrafficLightTracker([this.config = const TrafficLightAnnouncerConfig()]);

  final TrafficLightAnnouncerConfig config;

  _Key? _candidate;
  HorizontalPosition? _candidatePosition;
  int _streak = 0;
  DateTime? _lastLitSeen;
  DetectedObject? _current;
  bool _currentConflict = false;

  /// Sube cada vez que se deja de ver un semáforo encendido más de
  /// [TrafficLightAnnouncerConfig.forgetAfter]: quien anuncia olvida lo dicho.
  int _forgotten = 0;

  /// El semáforo encendido que se está siguiendo (estable o no), para
  /// responder «¿cómo está el semáforo?».
  DetectedObject? get current => _current;

  /// Si el semáforo que se sigue tiene al lado luces del color contrario.
  bool get currentConflict => _currentConflict;

  void reset() {
    _candidate = null;
    _candidatePosition = null;
    _streak = 0;
    _lastLitSeen = null;
    _current = null;
    _currentConflict = false;
    _forgotten++;
  }

  /// Se llama con cada resultado de YOLO.
  void observe(List<DetectedObject> objects, DateTime now) {
    final main = mainTrafficLight(objects);
    final light = main?.trafficLight;
    if (main == null || light == null || !light.state.isLit) {
      final lastSeen = _lastLitSeen;
      if (lastSeen == null ||
          now.difference(lastSeen) > config.missingTolerance) {
        _current = null;
        _currentConflict = false;
        _candidate = null;
        _streak = 0;
      }
      if (lastSeen != null && now.difference(lastSeen) > config.forgetAfter) {
        _forgotten++;
        _lastLitSeen = null;
      }
      return;
    }
    final conflict = hasConflictingLights(objects, main);
    final _Key key = (
      state: conflict ? TrafficLightState.red : light.state,
      pedestrian: light.pedestrian,
      conflict: conflict,
    );
    _current = main;
    _currentConflict = conflict;
    _lastLitSeen = now;
    _streak = key == _candidate ? _streak + 1 : 1;
    _candidate = key;
    _candidatePosition = main.horizontalPosition;
  }
}

/// Decide cuándo anunciar el semáforo que sigue un [TrafficLightTracker]
/// (comunicación, no percepción).
///
/// - Solo se anuncia un estado estable ([TrafficLightAnnouncerConfig.stableObservations]).
/// - Se vuelve a anunciar si cambia de color o de tipo o, si sigue igual, cada
///   [TrafficLightAnnouncerConfig.repeatAfter].
/// - Nunca dice que es seguro cruzar: con verde pide cruzar con precaución.
///
/// Sin tracker propio ([TrafficLightAnnouncer.new]) lleva uno dentro y se usa
/// como antes ([observe] + [take]).
class TrafficLightAnnouncer {
  TrafficLightAnnouncer([
    TrafficLightAnnouncerConfig config = const TrafficLightAnnouncerConfig(),
  ]) : tracker = TrafficLightTracker(config);

  /// Anuncia lo que percibe [tracker] (el de la percepción).
  TrafficLightAnnouncer.forTracker(this.tracker);

  final TrafficLightTracker tracker;

  TrafficLightAnnouncerConfig get config => tracker.config;

  _Key? _announced;
  DateTime? _announcedAt;
  int _forgottenSeen = 0;

  DetectedObject? get current => tracker.current;
  bool get currentConflict => tracker.currentConflict;

  /// Olvida lo anunciado y lo percibido (como antes de separarlos).
  void reset() {
    tracker.reset();
    _forget();
  }

  void _forget() {
    _announced = null;
    _announcedAt = null;
    _forgottenSeen = tracker._forgotten;
  }

  /// Se llama con cada resultado de YOLO (si el tracker no lo alimenta ya la
  /// percepción).
  void observe(List<DetectedObject> objects, DateTime now) =>
      tracker.observe(objects, now);

  /// El anuncio pendiente, si toca; al devolverlo se da por dicho. Con
  /// [onlyChange] (mientras suena el anuncio anterior), solo si el semáforo
  /// es otro: otro color, otro tipo o un conflicto (no el recordatorio).
  TrafficLightAnnouncement? take(DateTime now, {bool onlyChange = false}) {
    if (_forgottenSeen != tracker._forgotten) _forget();
    final key = tracker._candidate;
    if (key == null || tracker._streak < config.stableObservations) {
      return null;
    }
    final announcedAt = _announcedAt;
    final previous = _announced;
    // «Cambió» solo si es el mismo tipo de semáforo con otro color.
    final changed =
        previous != null &&
        !key.conflict &&
        !previous.conflict &&
        previous.pedestrian == key.pedestrian &&
        previous.state != key.state;
    if (onlyChange && previous == key) return null;
    final due =
        previous != key ||
        announcedAt == null ||
        now.difference(announcedAt) >= config.repeatAfter;
    if (!due) return null;
    _announced = key;
    _announcedAt = now;
    final position = tracker._candidatePosition ?? HorizontalPosition.center;
    return TrafficLightAnnouncement(
      state: key.state,
      pedestrian: key.pedestrian,
      conflict: key.conflict,
      message: key.conflict
          ? conflictingLightsMessage(position, pedestrian: key.pedestrian)
          : trafficLightMessage(
              key.state,
              position,
              changed: changed,
              pedestrian: key.pedestrian,
            ),
      changed: changed,
    );
  }
}

/// El semáforo encendido que importa. Si hay un peatonal encendido, es ese
/// (el de quien camina) y no se mira el de carros; si no, el de carros. Entre
/// varios del mismo tipo, el del frente y luego el más grande (el más
/// cercano). Null si no hay ninguno encendido.
DetectedObject? mainTrafficLight(List<DetectedObject> objects) {
  DetectedObject? best(bool pedestrian) {
    DetectedObject? chosen;
    double bestScore = -1;
    for (final object in objects) {
      final light = object.trafficLight;
      if (object.label != 'traffic light' ||
          light == null ||
          !light.state.isLit ||
          light.pedestrian != pedestrian) {
        continue;
      }
      final score =
          object.relativeArea *
          (object.horizontalPosition == HorizontalPosition.center ? 2 : 1);
      if (score > bestScore) {
        chosen = object;
        bestScore = score;
      }
    }
    return chosen;
  }

  return best(true) ?? best(false);
}

/// En la zona del semáforo principal se ven a la vez luces rojas y verdes
/// encendidas del mismo tipo (dos peatonales, o dos de carros si no hay
/// peatonal). La red puede equivocarse con una de ellas: ante la duda, se
/// pide esperar. Con un peatonal encendido, los de carros no cuentan.
bool hasConflictingLights(List<DetectedObject> objects, DetectedObject main) {
  final pedestrian = main.trafficLight?.pedestrian ?? false;
  var red = false, green = false;
  for (final object in objects) {
    final light = object.trafficLight;
    if (object.label != 'traffic light' ||
        light == null ||
        light.pedestrian != pedestrian ||
        object.horizontalPosition != main.horizontalPosition) {
      continue;
    }
    if (light.state == TrafficLightState.red) red = true;
    if (light.state == TrafficLightState.green) green = true;
  }
  return red && green;
}

String _where(HorizontalPosition position) => switch (position) {
  HorizontalPosition.left => ' a tu izquierda',
  HorizontalPosition.center => ' al frente',
  HorizontalPosition.right => ' a tu derecha',
};

/// Todas las frases que puede decir el semáforo, para traer su audio con la
/// voz de Ethan antes de necesitarlas (si no, la primera vez sonarían con la
/// voz del teléfono). Primero las de al frente, que son las más comunes.
List<String> trafficLightPhrases() {
  const positions = [
    HorizontalPosition.center,
    HorizontalPosition.left,
    HorizontalPosition.right,
  ];
  const states = [
    TrafficLightState.red,
    TrafficLightState.green,
    TrafficLightState.yellow,
  ];
  return [
    for (final position in positions) ...[
      for (final pedestrian in const [true, false])
        for (final changed in const [false, true])
          for (final state in states)
            trafficLightMessage(
              state,
              position,
              changed: changed,
              pedestrian: pedestrian,
            ),
      for (final pedestrian in const [true, false])
        conflictingLightsMessage(position, pedestrian: pedestrian),
    ],
  ];
}

/// Frase cuando hay luces rojas y verdes a la vez.
String conflictingLightsMessage(
  HorizontalPosition position, {
  bool pedestrian = false,
}) =>
    'Veo ${pedestrian ? 'semáforos peatonales' : 'semáforos'} en rojo y en '
    'verde${_where(position)}. Por precaución, espera y escucha el tráfico '
    'antes de cruzar.';

/// Al empezar el aviso de un semáforo de carros: no hay peatonal encendido.
const noPedestrianLight = 'No veo semáforo peatonal.';

/// Frase con el color del semáforo y qué hacer.
///
/// - Peatonal: es el de quien camina; se dice tal cual (verde: su turno, con
///   precaución; rojo: esperar).
/// - De carros, al frente: controla los carros que van en la misma dirección
///   que la persona. En verde, la calle que va a cruzar debería estar
///   detenida (se cruza con el tráfico paralelo, atento a los que giran); en
///   rojo, esa calle puede tener verde y los carros le pasan por delante.
/// - De carros, a un lado: no se sabe a qué calle corresponde, así que solo
///   se dice el color, sin indicar si cruzar.
String trafficLightMessage(
  TrafficLightState state,
  HorizontalPosition position, {
  bool changed = false,
  bool pedestrian = false,
}) {
  final where = _where(position);
  if (pedestrian) {
    final opening = changed
        ? 'El semáforo peatonal$where cambió a ${state.spanishLabel}.'
        : 'Semáforo peatonal en ${state.spanishLabel}$where.';
    return switch (state) {
      TrafficLightState.red =>
        '$opening Espera, todavía no es tu turno de cruzar.',
      TrafficLightState.green =>
        '$opening Es tu turno de cruzar: hazlo con precaución, escucha el '
            'tráfico, atento a los carros que giran, y usa tu bastón.',
      _ => opening,
    };
  }
  final opening = changed
      ? 'El semáforo de carros$where cambió a ${state.spanishLabel}.'
      : '$noPedestrianLight Semáforo de carros en '
            '${state.spanishLabel}$where.';
  if (position != HorizontalPosition.center) {
    return '$opening No sé a qué calle corresponde: guíate por el sonido del '
        'tráfico antes de cruzar.';
  }
  return switch (state) {
    TrafficLightState.red =>
      '$opening Los carros de la calle que vas a cruzar pueden estar '
          'pasando. Espera, no cruces todavía.',
    TrafficLightState.yellow =>
      '$opening Va a cambiar: no empieces a cruzar, espera.',
    TrafficLightState.green =>
      '$opening Los carros que van en tu misma dirección avanzan. Si vas a '
          'cruzar, hazlo con mucha precaución: escucha el tráfico, atento a '
          'los carros que giran, y usa tu bastón.',
    _ => opening,
  };
}

/// La frase del semáforo cuando también se ven vehículos: con verde se
/// recuerda que siguen ahí (nunca se da a entender que la vía está libre).
String trafficLightWithVehicles(TrafficLightAnnouncement light) =>
    light.state == TrafficLightState.green && !light.conflict
    ? '${light.message} Ojo: aún veo vehículos cerca.'
    : '${light.message} Veo vehículos en la vía.';

/// Hay un semáforo a la vista pero sin luz (apagado, de lado o de espaldas).
const unlitTrafficLightMessage =
    'Veo un semáforo, pero no veo su luz. Guíate por el sonido del tráfico o '
    'pide ayuda antes de cruzar.';

/// Respuesta a «¿cómo está el semáforo?» con lo que se ve ahora. [unlitSeen]:
/// hay algún semáforo a la vista, aunque sin luz.
String trafficLightStatusMessage(
  DetectedObject? light, {
  bool conflict = false,
  bool unlitSeen = false,
}) {
  final observation = light?.trafficLight;
  if (light == null || observation == null || !observation.state.isLit) {
    if (unlitSeen) return unlitTrafficLightMessage;
    return 'No veo un semáforo encendido ahora. Apunta el teléfono hacia el '
        'frente, un poco hacia arriba, y quédate quieto un momento.';
  }
  if (conflict) {
    return conflictingLightsMessage(
      light.horizontalPosition,
      pedestrian: observation.pedestrian,
    );
  }
  return trafficLightMessage(
    observation.state,
    light.horizontalPosition,
    pedestrian: observation.pedestrian,
  );
}
