import '../../localization/detection_labels_es.dart';
import '../../models/detected_object.dart';
import '../mobility/mobility_perception.dart';
import '../mobility/object_tracker.dart';
import '../mobility/scene_layout.dart';
import '../mobility/walking_corridor.dart';
import 'hazard_scorer.dart';

/// Parámetros iniciales de los avisos. Igual que F4, **sin calibrar**: deben
/// ajustarse con sesiones reales (ver docs/F4_VALIDATION_PROTOCOL.md).
class HazardAlertConfig {
  const HazardAlertConfig({
    this.trackCooldown = const Duration(seconds: 8),
    this.minimumGap = const Duration(seconds: 3),
    this.stairsCooldown = const Duration(seconds: 20),
    this.obstacleCooldown = const Duration(seconds: 10),
    this.roadCooldown = const Duration(seconds: 30),
    this.stairsMinimumFraction = 0.2,
    this.obstacleMinimumFraction = 0.08,
    this.roadMinimumFraction = 0.35,
    this.environmentObservations = 2,
    this.veryCloseProximity = 0.8,
    this.blockedDuration = const Duration(milliseconds: 800),
    this.blockedCooldown = const Duration(seconds: 5),
    this.closeSurfaceMinimumFraction = 0.7,
    this.closeSurfaceMaximumFloor = 0.05,
    this.closeSurfaceCooldown = const Duration(seconds: 6),
    this.groundDropCooldown = const Duration(seconds: 12),
    this.wallAheadMinimumFraction = 0.5,
    this.wallAheadMaximumFloor = 0.35,
    this.wallAheadCooldown = const Duration(seconds: 10),
    this.personAheadProximity = 0.45,
  });

  /// Proximidad relativa desde la que una persona en el camino se avisa (P1)
  /// aunque no se acerque. Sin calibrar: a ajustar en la calle.
  final double personAheadProximity;

  /// El mismo objeto no se repite antes de este tiempo.
  final Duration trackCooldown;

  /// Silencio mínimo entre dos avisos cualesquiera, para no saturar.
  final Duration minimumGap;
  final Duration stairsCooldown;

  /// El mismo tipo de obstáculo del entorno (p. ej. poste) no se repite antes.
  final Duration obstacleCooldown;
  final Duration roadCooldown;

  /// Fracción mínima, en la banda cercana o media del corredor, de escaleras o
  /// escalón; de obstáculos fijos (poste, columna, árbol…); y de calzada.
  final double stairsMinimumFraction;
  final double obstacleMinimumFraction;
  final double roadMinimumFraction;

  /// Observaciones SegFormer distintas y seguidas antes de avisar del entorno.
  final int environmentObservations;

  /// Proximidad relativa a partir de la que se dice «muy cerca».
  final double veryCloseProximity;

  /// Tiempo seguido con la imagen negra y sin contraste antes de avisar.
  final Duration blockedDuration;
  final Duration blockedCooldown;

  /// Una pared o mueble que cubre esta fracción del tercio central, sin
  /// apenas suelo visible en él, está a menos de ~2 m (con el teléfono a la
  /// altura del pecho, el borde inferior de la imagen ve el suelo a ~2 m).
  final double closeSurfaceMinimumFraction;
  final double closeSurfaceMaximumFloor;
  final Duration closeSurfaceCooldown;

  /// Un hueco o desnivel no se repite antes de este tiempo (salvo si pasa a
  /// estar muy cerca).
  final Duration groundDropCooldown;

  /// Pared, puerta o reja que ya ocupa media vista central con todavía algo
  /// de suelo delante: está a pocos pasos. Se avisa (P1) antes del choque
  /// inminente: en la prueba el aviso llegaba cuando ya casi se tocaba.
  final double wallAheadMinimumFraction;
  final double wallAheadMaximumFloor;
  final Duration wallAheadCooldown;
}

/// Estructuras que YOLO no ve y que SegFormer no avisa como obstáculo: para
/// ellas hay un aviso de «a pocos pasos» antes del choque inminente.
const wallAheadClasses = {'wall', 'door', 'fence'};

/// Superficies grandes que, si llenan la vista, indican choque inminente.
const closeSurfaceClasses = {
  'wall',
  'door',
  'fence',
  'column',
  'desk',
  'table',
  'cabinet',
  'wardrobe',
  'chest of drawers',
  'shelf',
  'bookcase',
  'counter',
};

enum HazardAlertKind {
  /// Objeto de YOLO con nivel `danger` (persona, vehículo, silla…).
  object,

  /// Escaleras, escalón o escalera mecánica (SegFormer).
  stairs,

  /// Obstáculo fijo que YOLO no reconoce: poste, columna, árbol… (SegFormer).
  obstacle,

  /// Calzada en el camino: posible borde de andén (SegFormer).
  road,

  /// La cámara no ve nada: tapada, pegada a algo o sin luz.
  blocked,

  /// Pared o mueble que llena la vista: choque inminente.
  closeSurface,

  /// P1: vehículo, bicicleta u obstáculo grande en el camino, cerca pero
  /// todavía no un peligro inmediato.
  approaching,

  /// P1: señal de pare a la vista.
  stopSign,

  /// Hueco, bache o borde que baja en el piso (profundidad; experimental).
  groundDrop,

  /// Color del semáforo y qué hacer (red de semáforos; ver
  /// TrafficLightAnnouncer). No lo produce [HazardAlertManager].
  trafficLight,
}

/// Qué tan urgente es un aviso.
enum HazardAlertLevel {
  /// P0: riesgo inmediato (justo al frente y muy cerca, bache o borde de
  /// andén a los pies, cámara tapada). Interrumpe todo.
  critical,

  /// P1: hay que prepararse (vehículo cerca, obstáculo grande en el camino,
  /// señal de pare, bache o borde de andén más adelante). Espera a que
  /// termine lo que suena, pero no se descarta.
  high,
}

/// Frase lista para que Ethan la diga.
class HazardAlert {
  const HazardAlert({
    required this.kind,
    required this.message,
    this.trackId,
    this.level = HazardAlertLevel.critical,
  });

  final HazardAlertKind kind;
  final String message;
  final int? trackId;
  final HazardAlertLevel level;
}

/// Decide cuándo avisar, en voz, de un peligro cercano en el camino.
///
/// - Objetos **confirmados** con nivel `danger` de F4 (proximidad y corredor
///   válidos).
/// - Del entorno, con SegFormer en las bandas cercana y media del corredor y en
///   observaciones distintas seguidas: escaleras o escalón, obstáculos fijos
///   (poste, columna, árbol, caneca…) y calzada.
/// - Un aviso como máximo por llamada, por prioridad: objeto, escaleras,
///   obstáculo, calzada.
/// - Nunca dice que el camino está libre: el silencio no significa seguridad.
class HazardAlertManager {
  HazardAlertManager([this.config = const HazardAlertConfig()]);

  final HazardAlertConfig config;
  final Map<int, DateTime> _trackAlerts = {};

  /// Avisos P1 por objeto: aparte de los P0, para que un objeto que pasa de
  /// «cerca» a «peligro» se avise otra vez enseguida.
  final Map<int, DateTime> _trackHighAlerts = {};
  DateTime? _lastHighAlert;
  final Map<String, DateTime> _environmentAlerts = {};

  /// Si el último aviso de cada clave fue «muy cerca».
  final Map<String, bool> _alertedNear = {};
  final Map<String, int> _streaks = {};
  final Map<String, bool> _near = {};
  DateTime? _lastAlert;
  DateTime? _lastObservation;
  DateTime? _lastLayoutObservation;
  DateTime? _lastDepthObservation;
  DateTime? _blockedSince;
  DateTime? _lastBlockedAlert;

  /// Olvida el historial (pausa, cambio de sesión de cámara).
  void reset() {
    _trackAlerts.clear();
    _trackHighAlerts.clear();
    _objectsSeen.clear();
    _lastHighAlert = null;
    _environmentAlerts.clear();
    _alertedNear.clear();
    _streaks.clear();
    _near.clear();
    _lastAlert = null;
    _lastObservation = null;
    _lastLayoutObservation = null;
    _lastDepthObservation = null;
    _blockedSince = null;
    _lastBlockedAlert = null;
  }

  /// Cámara tapada: el aviso más urgente, sin esperar la pausa entre avisos.
  HazardAlert? _blockedAlert(MobilitySnapshot snapshot, DateTime now) {
    final exposure = snapshot.exposure;
    if (exposure == null || !exposure.isBlocked()) {
      _blockedSince = null;
      return null;
    }
    final since = _blockedSince ??= now;
    final last = _lastBlockedAlert;
    if (now.difference(since) < config.blockedDuration ||
        (last != null && now.difference(last) < config.blockedCooldown)) {
      return null;
    }
    _lastBlockedAlert = now;
    _lastAlert = now;
    return const HazardAlert(
      kind: HazardAlertKind.blocked,
      message:
          'Cuidado, la cámara no ve nada. Puede estar tapada o tienes algo '
          'pegado al frente. Detente y retrocede un paso.',
    );
  }

  /// Una vez por observación SegFormer nueva: ¿una pared o mueble llena el
  /// tercio central sin suelo visible?
  void _updateLayout(SceneLayout layout) {
    final observedAt = layout.observedAt;
    if (!layout.isValid || observedAt == null) {
      _streaks.removeWhere(
        (key, _) => key.startsWith('close:') || key.startsWith('wall:'),
      );
      _lastLayoutObservation = null;
      return;
    }
    if (observedAt == _lastLayoutObservation) return;
    _lastLayoutObservation = observedAt;
    const center = HorizontalPosition.center;
    final surface = layout.dominantOf(center, closeSurfaceClasses);
    final floor = walkingSurfaceClasses.fold<double>(
      0,
      (sum, name) => sum + layout.fraction(center, name),
    );
    final key =
        surface != null &&
            surface.fraction >= config.closeSurfaceMinimumFraction &&
            floor <= config.closeSurfaceMaximumFloor
        ? 'close:${surface.name}'
        : null;
    _streaks.removeWhere((k, _) => k.startsWith('close:') && k != key);
    if (key != null) {
      _streaks[key] = (_streaks[key] ?? 0) + 1;
      _near[key] = true;
    }
    // Más lejos: la pared ya ocupa media vista y queda poco suelo delante.
    final wall = layout.dominantOf(center, wallAheadClasses);
    final aheadKey =
        key == null &&
            wall != null &&
            wall.fraction >= config.wallAheadMinimumFraction &&
            floor <= config.wallAheadMaximumFloor
        ? 'wall:${wall.name}'
        : null;
    _streaks.removeWhere((k, _) => k.startsWith('wall:') && k != aheadKey);
    if (aheadKey != null) {
      _streaks[aheadKey] = (_streaks[aheadKey] ?? 0) + 1;
      _near[aheadKey] = false;
    }
  }

  /// Con [trafficLightInView] (un semáforo encendido a la vista) los
  /// vehículos no se avisan en P1: en un cruce pasan carros todo el tiempo y
  /// el semáforo, que dice qué hacer, los menciona. El P0 (un vehículo que se
  /// viene encima en el camino) se avisa siempre.
  HazardAlert? evaluate({
    required MobilitySnapshot snapshot,
    required List<HazardAssessment> assessments,
    required DateTime now,
    bool trafficLightInView = false,
  }) {
    if (assessments.length != snapshot.objects.length) {
      throw ArgumentError('Evaluaciones no alineadas con el snapshot');
    }
    _updateEnvironment(snapshot.corridor);
    _updateLayout(snapshot.layout);
    _updateGroundDrop(snapshot);
    _trackAlerts.removeWhere(
      (_, at) => now.difference(at) > config.trackCooldown * 4,
    );
    _trackHighAlerts.removeWhere(
      (_, at) => now.difference(at) > config.trackCooldown * 4,
    );
    final blocked = _blockedAlert(snapshot, now);
    if (blocked != null) return blocked;
    // Con la cámara a oscuras lo demás no es fiable.
    if (_blockedSince != null) return null;
    final last = _lastAlert;
    if (last != null && now.difference(last) < config.minimumGap) return null;

    final close = _readyEnvironmentAlert(now, onlyClose: true);
    if (close != null) return close;

    MobilityObject? best;
    HazardAssessment? bestAssessment;
    for (var i = 0; i < assessments.length; i++) {
      final a = assessments[i];
      if (a.status != HazardStatus.evaluated ||
          a.level != HazardLevel.danger ||
          !isMobilityRelevant(snapshot.objects[i].object.label) ||
          !sideObjectWorthAlert(snapshot.objects[i])) {
        continue;
      }
      final previous = _trackAlerts[a.trackId];
      if (previous != null && now.difference(previous) < config.trackCooldown) {
        continue;
      }
      if (bestAssessment == null ||
          (a.score ?? 0) > (bestAssessment.score ?? 0)) {
        best = snapshot.objects[i];
        bestAssessment = a;
      }
    }
    if (best != null) {
      _trackAlerts[bestAssessment!.trackId] = now;
      // Ya avisado (P0): el aviso de «lo que aparece» no lo repite.
      _objectsSeen[bestAssessment.trackId] = now;
      _lastAlert = now;
      return HazardAlert(
        kind: HazardAlertKind.object,
        message: objectAlertMessage(best, config, snapshot.layout),
        trackId: bestAssessment.trackId,
      );
    }

    // P0 del entorno: escalón, bache, borde de andén, poste… a los pies.
    final nearby = _readyEnvironmentAlert(now, onlyNear: true);
    if (nearby != null) return nearby;

    // P1: con su propia pausa, para no encadenar avisos.
    final lastHigh = _lastHighAlert;
    if (lastHigh != null && now.difference(lastHigh) < config.minimumGap) {
      return null;
    }
    final high =
        _highObjectAlert(
          snapshot,
          assessments,
          now,
          quietVehicles: trafficLightInView,
        ) ??
        _newObjectsAlert(snapshot, now, quietVehicles: trafficLightInView) ??
        _readyEnvironmentAlert(now);
    if (high != null) _lastHighAlert = now;
    return high;
  }

  /// Objetos ya avisados (por su seguimiento) y cuándo se vieron por
  /// última vez.
  final Map<int, DateTime> _objectsSeen = {};

  /// Un objeto que deja de verse más que esto, si vuelve, se avisa otra vez.
  static const objectsForgetAfter = Duration(seconds: 10);

  /// P1: cada persona, vehículo, bicicleta, animal u obstáculo grande (silla,
  /// mesa, banca…) que aparece en el camino se avisa una vez, aunque la
  /// profundidad todavía no diga a qué distancia está (llega cada ~2 s y en
  /// la prueba se perdían avisos por eso). Sin distancia no se dice «cerca»:
  /// solo que está ahí. Si se acerca mucho, avisa el P0 de siempre.
  HazardAlert? _newObjectsAlert(
    MobilitySnapshot snapshot,
    DateTime now, {
    bool quietVehicles = false,
  }) {
    _objectsSeen.removeWhere(
      (_, seen) => now.difference(seen) > objectsForgetAfter,
    );
    final fresh = <MobilityObject>[];
    for (final object in snapshot.objects) {
      if (!announcesOnAppearance(object.object.label) ||
          !object.track.confirmed ||
          (quietVehicles && isVehicle(object.object.label))) {
        continue;
      }
      final id = object.track.trackId;
      if (_objectsSeen.containsKey(id)) {
        _objectsSeen[id] = now;
        continue;
      }
      // En el camino (o al frente si no se sabe del corredor). Si aparece a
      // un lado, se avisa cuando entre al camino.
      final inPath =
          object.corridor.contactInCorridor ??
          object.object.horizontalPosition == HorizontalPosition.center;
      if (inPath) fresh.add(object);
    }
    if (fresh.isEmpty) return null;
    for (final object in fresh) {
      _objectsSeen[object.track.trackId] = now;
    }
    final zones = [
      for (final zone in const [
        HorizontalPosition.center,
        HorizontalPosition.left,
        HorizontalPosition.right,
      ])
        if (fresh.any((o) => o.object.horizontalPosition == zone)) zone,
    ];
    // «persona», «2 personas», «silla y automóvil»: por tipo, en el orden en
    // que aparecen.
    final counts = <String, int>{};
    for (final object in fresh) {
      counts.update(object.object.label, (n) => n + 1, ifAbsent: () => 1);
    }
    final names = [
      for (final MapEntry(key: label, value: n) in counts.entries)
        n == 1 ? _singular(label) : '$n ${_plural(label)}',
    ];
    final what = names.length == 1
        ? names.single
        : '${names.sublist(0, names.length - 1).join(', ')} y ${names.last}';
    return HazardAlert(
      kind: HazardAlertKind.approaching,
      message: 'Atención, $what ${zones.map(_whereOf).join(' y ')}.',
      trackId: fresh.first.track.trackId,
      level: HazardAlertLevel.high,
    );
  }

  /// Una persona en el camino se avisa (P1) si está a pocos pasos o se
  /// acerca; lejos no, o en una acera concurrida Ethan no pararía de hablar.
  bool _personAhead(MobilityObject object) {
    final proximity = object.proximity.proximity ?? 0;
    return proximity >= config.personAheadProximity || isApproaching(object);
  }

  /// P1 de objetos: un vehículo o bicicleta, o un obstáculo grande de la
  /// calle, cerca y en el camino (nivel «precaución»); o una señal de pare.
  HazardAlert? _highObjectAlert(
    MobilitySnapshot snapshot,
    List<HazardAssessment> assessments,
    DateTime now, {
    bool quietVehicles = false,
  }) {
    MobilityObject? best;
    HazardAssessment? bestAssessment;
    for (var i = 0; i < assessments.length; i++) {
      final a = assessments[i];
      final object = snapshot.objects[i];
      final label = object.object.label;
      if (a.status != HazardStatus.evaluated) continue;
      if (quietVehicles && isVehicle(label)) continue;
      final stopSign = label == 'stop sign';
      if (!stopSign &&
          (a.level != HazardLevel.caution ||
              !isHighPriorityObject(label) ||
              // Sin profundidad no se sabe si está cerca: nunca se avisa.
              !object.proximity.isValid ||
              !sideObjectWorthAlert(object) ||
              (label == 'person' && !_personAhead(object)))) {
        continue;
      }
      final previous = _trackHighAlerts[a.trackId] ?? _trackAlerts[a.trackId];
      if (previous != null && now.difference(previous) < config.trackCooldown) {
        continue;
      }
      if (bestAssessment == null ||
          (a.score ?? 0) > (bestAssessment.score ?? 0)) {
        best = object;
        bestAssessment = a;
      }
    }
    if (best == null) return null;
    _trackHighAlerts[bestAssessment!.trackId] = now;
    // Ya avisado: el aviso de «lo que aparece» no lo repite.
    _objectsSeen[bestAssessment.trackId] = now;
    final stopSign = best.object.label == 'stop sign';
    return HazardAlert(
      kind: stopSign ? HazardAlertKind.stopSign : HazardAlertKind.approaching,
      message: stopSign
          ? 'Señal de pare ${_whereOf(best.object.horizontalPosition)}.'
          : approachingAlertMessage(best, snapshot.layout),
      trackId: bestAssessment.trackId,
      level: HazardAlertLevel.high,
    );
  }

  HazardAlert? _readyEnvironmentAlert(
    DateTime now, {
    bool onlyClose = false,
    bool onlyNear = false,
  }) {
    for (final key in _priority(_streaks.keys)) {
      if (onlyClose != key.startsWith('close:')) continue;
      if (_streaks[key]! < config.environmentObservations) continue;
      final near = _near[key] ?? false;
      if (onlyNear && !near) continue;
      final previous = _environmentAlerts[key];
      // Pasar de la banda media a la cercana es más urgente: se avisa otra
      // vez sin esperar el enfriamiento (a 1,2 m/s, 10 s son ~12 m).
      final escalated = near && _alertedNear[key] == false;
      if (previous != null &&
          now.difference(previous) < _cooldownOf(key) &&
          !escalated) {
        continue;
      }
      _environmentAlerts[key] = now;
      _alertedNear[key] = near;
      // Lo de más adelante (P1) no retrasa un P0.
      if (near || key.startsWith('close:')) _lastAlert = now;
      return _environmentAlert(key, near: near);
    }
    return null;
  }

  /// Una vez por observación SegFormer nueva: qué hay en el corredor cercano.
  void _updateEnvironment(CorridorSemantics corridor) {
    final observedAt = corridor.observedAt;
    // El hueco o desnivel viene de la profundidad, no de SegFormer: su racha
    // no se toca aquí.
    if (!corridor.isValid || observedAt == null || corridor.bands.isEmpty) {
      _streaks.removeWhere((key, _) => key != 'drop');
      _near.removeWhere((key, _) => key != 'drop');
      _lastObservation = null;
      return;
    }
    if (observedAt == _lastObservation) return;
    _lastObservation = observedAt;

    final present = <String, bool>{};
    void check(
      String key,
      double? Function(CorridorBand) fraction,
      double min,
    ) {
      for (final band in corridor.bands.take(2)) {
        if ((fraction(band) ?? 0) >= min) {
          present.putIfAbsent(key, () => band.index == 0);
          return;
        }
      }
    }

    check('stairs', (b) => b.levelChangeFraction, config.stairsMinimumFraction);
    check('road', (b) => b.roadFraction, config.roadMinimumFraction);
    for (final band in corridor.bands.take(2)) {
      if ((band.obstacleFraction ?? 0) >= config.obstacleMinimumFraction) {
        final name = band.dominantOf(obstacleClasses)!;
        present.putIfAbsent('obstacle:$name', () => band.index == 0);
        break;
      }
    }

    bool stale(String key) =>
        !key.startsWith('close:') &&
        !key.startsWith('wall:') &&
        key != 'drop' &&
        !present.containsKey(key);
    _streaks.removeWhere((key, _) => stale(key));
    _near.removeWhere((key, _) => stale(key));
    for (final entry in present.entries) {
      _streaks[entry.key] = (_streaks[entry.key] ?? 0) + 1;
      _near[entry.key] = entry.value;
    }
  }

  /// Una vez por observación de profundidad nueva: ¿el piso se hunde
  /// adelante? Con escaleras ya avisadas por SegFormer no se repite.
  void _updateGroundDrop(MobilitySnapshot snapshot) {
    final drop = snapshot.groundDrop;
    final observedAt = drop?.observedAt;
    if (drop == null || observedAt == null) {
      // Sin hundimiento en esta observación: se reinicia la racha (si es la
      // misma observación de antes, no hay nada nuevo que contar).
      if (snapshot.groundDrop == null) {
        _streaks.remove('drop');
        _near.remove('drop');
      }
      return;
    }
    if (observedAt == _lastDepthObservation) return;
    _lastDepthObservation = observedAt;
    if (_streaks.containsKey('stairs')) return;
    _streaks['drop'] = (_streaks['drop'] ?? 0) + 1;
    _near['drop'] = drop.near;
  }

  Iterable<String> _priority(Iterable<String> keys) {
    int rank(String key) => key == 'stairs' || key == 'drop'
        ? 0
        : key.startsWith('obstacle:')
        ? 1
        : 2;
    return keys.toList()..sort((a, b) => rank(a).compareTo(rank(b)));
  }

  Duration _cooldownOf(String key) => key == 'stairs'
      ? config.stairsCooldown
      : key == 'drop'
      ? config.groundDropCooldown
      : key == 'road'
      ? config.roadCooldown
      : key.startsWith('close:')
      ? config.closeSurfaceCooldown
      : key.startsWith('wall:')
      ? config.wallAheadCooldown
      : config.obstacleCooldown;

  HazardAlert _environmentAlert(String key, {required bool near}) {
    final level = near || key.startsWith('close:')
        ? HazardAlertLevel.critical
        : HazardAlertLevel.high;
    final closeness = near ? ', muy cerca' : '';
    if (key == 'stairs') {
      return HazardAlert(
        kind: HazardAlertKind.stairs,
        message: 'Atención, posible escalón o escalera al frente$closeness.',
        level: level,
      );
    }
    if (key == 'drop') {
      return HazardAlert(
        kind: HazardAlertKind.groundDrop,
        message: near
            ? 'Cuidado, el piso parece hundirse o bajar justo al frente: '
                  'posible bache o borde de andén. Tantea con el bastón.'
            : 'Atención, más adelante posible bache, hueco o borde de andén. '
                  'Tantea con el bastón.',
        level: level,
      );
    }
    if (key == 'road') {
      return HazardAlert(
        kind: HazardAlertKind.road,
        message: near
            ? 'Cuidado, calzada justo al frente: puede haber un borde de '
                  'andén. Detente y tantea con el bastón.'
            : 'Atención, más adelante se acaba el andén y empieza la calzada.',
        level: level,
      );
    }
    if (key.startsWith('wall:')) {
      final name = spanishSegmentationLabel(key.substring('wall:'.length));
      return HazardAlert(
        kind: HazardAlertKind.closeSurface,
        message: 'Atención, $name al frente, a pocos pasos.',
        level: HazardAlertLevel.high,
      );
    }
    if (key.startsWith('close:')) {
      final name = spanishSegmentationLabel(key.substring('close:'.length));
      return HazardAlert(
        kind: HazardAlertKind.closeSurface,
        message: 'Cuidado, $name muy cerca al frente. Detente.',
      );
    }
    final name = spanishSegmentationLabel(key.substring('obstacle:'.length));
    return HazardAlert(
      kind: HazardAlertKind.obstacle,
      message: 'Cuidado, $name al frente$closeness.',
      level: level,
    );
  }
}

String _whereOf(HorizontalPosition position) => switch (position) {
  HorizontalPosition.left => 'a tu izquierda',
  HorizontalPosition.center => 'al frente',
  HorizontalPosition.right => 'a tu derecha',
};

/// P1: «Atención, moto al frente.» / «Atención, carro acercándose a tu
/// derecha.» Más suave que [objectAlertMessage] (P0).
String approachingAlertMessage(
  MobilityObject object, [
  SceneLayout layout = const SceneLayout.invalid(
    CorridorSemanticsStatus.unavailable,
  ),
]) {
  final name = spokenObjectName(object.object, layout);
  final where = _whereOf(object.object.horizontalPosition);
  return isApproaching(object)
      ? 'Atención, $name acercándose $where.'
      : 'Atención, $name $where.';
}

/// «Cuidado, persona al frente, muy cerca.» Sin metros: la proximidad es
/// relativa a la escena.
String objectAlertMessage(
  MobilityObject object, [
  HazardAlertConfig config = const HazardAlertConfig(),
  SceneLayout layout = const SceneLayout.invalid(
    CorridorSemanticsStatus.unavailable,
  ),
]) {
  final name = spokenObjectName(object.object, layout);
  final where = switch (object.object.horizontalPosition) {
    HorizontalPosition.left => 'a tu izquierda',
    HorizontalPosition.center => 'al frente',
    HorizontalPosition.right => 'a tu derecha',
  };
  final approaching =
      object.track.proximityTrend.direction ==
          TrendDirection.approachingEstimate ||
      object.track.areaTrend.direction == TrendDirection.approachingEstimate;
  final proximity = object.proximity.proximity;
  final distance = proximity != null && proximity >= config.veryCloseProximity
      ? 'muy cerca'
      : 'cerca';
  return approaching
      ? 'Cuidado, $name acercándose $where.'
      : 'Cuidado, $name $where, $distance.';
}

/// Los avisos que se pueden saber de antemano, tal como los dicen
/// [objectAlertMessage], [approachingAlertMessage] y los avisos del entorno,
/// para traer su audio con la voz de Ethan antes de necesitarlo (si no, la
/// primera vez sonarían con la voz del teléfono). Van primero los más
/// comunes: al llegar a la pantalla se traen en este orden.
List<String> commonAlertPhrases() {
  const ahead = ['person', 'dog', 'cat'];
  const vehicles = ['car', 'motorcycle', 'bicycle', 'bus', 'truck'];
  const obstacles = [
    'bench',
    'chair',
    'potted plant',
    'fire hydrant',
    'suitcase',
    'couch',
    'dining table',
  ];
  const center = HorizontalPosition.center;
  const sides = [HorizontalPosition.left, HorizontalPosition.right];
  List<String> objectPhrases(String label, HorizontalPosition position) {
    final name = _singular(label);
    final where = _whereOf(position);
    return [
      'Cuidado, $name $where, cerca.',
      'Cuidado, $name $where, muy cerca.',
      'Cuidado, $name acercándose $where.',
      'Atención, $name $where.',
      'Atención, $name acercándose $where.',
    ];
  }

  return [
    // Lo que se dice sin red ni objeto (cámara tapada, escalones, calzada).
    'Cuidado, la cámara no ve nada. Puede estar tapada o tienes algo '
        'pegado al frente. Detente y retrocede un paso.',
    'Atención, posible escalón o escalera al frente.',
    'Atención, posible escalón o escalera al frente, muy cerca.',
    'Cuidado, el piso parece hundirse o bajar justo al frente: '
        'posible bache o borde de andén. Tantea con el bastón.',
    'Atención, más adelante posible bache, hueco o borde de andén. '
        'Tantea con el bastón.',
    'Cuidado, calzada justo al frente: puede haber un borde de '
        'andén. Detente y tantea con el bastón.',
    'Atención, más adelante se acaba el andén y empieza la calzada.',
    for (final label in [...ahead, ...vehicles]) ...objectPhrases(label, center),
    for (final position in HorizontalPosition.values)
      'Señal de pare ${_whereOf(position)}.',
    for (final label in obstacleClasses) ...[
      'Cuidado, ${spanishSegmentationLabel(label)} al frente.',
      'Cuidado, ${spanishSegmentationLabel(label)} al frente, muy cerca.',
    ],
    for (final label in closeSurfaceClasses)
      'Cuidado, ${spanishSegmentationLabel(label)} muy cerca al frente. '
          'Detente.',
    for (final label in wallAheadClasses)
      'Atención, ${spanishSegmentationLabel(label)} al frente, a pocos pasos.',
    for (final position in sides)
      for (final label in [...vehicles, ...ahead])
        ...objectPhrases(label, position),
    for (final position in [center, ...sides])
      for (final label in obstacles) ...objectPhrases(label, position),
  ];
}

/// Nombre en minúscula de un objeto («persona», «automóvil»).
String _singular(String label) => spanishLabel(label).toLowerCase();

/// Plural de la primera palabra: «sillas», «automóviles», «mesas de comedor».
String _plural(String label) {
  final words = _singular(label).split(' ');
  final word = words.first;
  words[0] = word.endsWith('ión')
      ? '${word.substring(0, word.length - 3)}iones'
      : word.endsWith('ús')
      ? '${word.substring(0, word.length - 2)}uses'
      : RegExp(r'[aeiouáéó]$').hasMatch(word)
      ? '${word}s'
      : '${word}es';
  return words.join(' ');
}
