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
  });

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
}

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

  /// Color del semáforo y qué hacer (red de semáforos; ver
  /// TrafficLightAnnouncer). No lo produce [HazardAlertManager].
  trafficLight,
}

/// Frase lista para que Ethan la diga.
class HazardAlert {
  const HazardAlert({required this.kind, required this.message, this.trackId});

  final HazardAlertKind kind;
  final String message;
  final int? trackId;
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
  final Map<String, DateTime> _environmentAlerts = {};

  /// Si el último aviso de cada clave fue «muy cerca».
  final Map<String, bool> _alertedNear = {};
  final Map<String, int> _streaks = {};
  final Map<String, bool> _near = {};
  DateTime? _lastAlert;
  DateTime? _lastObservation;
  DateTime? _lastLayoutObservation;
  DateTime? _blockedSince;
  DateTime? _lastBlockedAlert;

  /// Olvida el historial (pausa, cambio de sesión de cámara).
  void reset() {
    _trackAlerts.clear();
    _environmentAlerts.clear();
    _alertedNear.clear();
    _streaks.clear();
    _near.clear();
    _lastAlert = null;
    _lastObservation = null;
    _lastLayoutObservation = null;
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
      _streaks.removeWhere((key, _) => key.startsWith('close:'));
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
  }

  HazardAlert? evaluate({
    required MobilitySnapshot snapshot,
    required List<HazardAssessment> assessments,
    required DateTime now,
  }) {
    if (assessments.length != snapshot.objects.length) {
      throw ArgumentError('Evaluaciones no alineadas con el snapshot');
    }
    _updateEnvironment(snapshot.corridor);
    _updateLayout(snapshot.layout);
    _trackAlerts.removeWhere(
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
      if (a.status != HazardStatus.evaluated || a.level != HazardLevel.danger) {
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
      _lastAlert = now;
      return HazardAlert(
        kind: HazardAlertKind.object,
        message: objectAlertMessage(best, config, snapshot.layout),
        trackId: bestAssessment.trackId,
      );
    }

    return _readyEnvironmentAlert(now);
  }

  HazardAlert? _readyEnvironmentAlert(DateTime now, {bool onlyClose = false}) {
    for (final key in _priority(_streaks.keys)) {
      if (onlyClose != key.startsWith('close:')) continue;
      if (_streaks[key]! < config.environmentObservations) continue;
      final near = _near[key] ?? false;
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
      _lastAlert = now;
      return _environmentAlert(key, near: near);
    }
    return null;
  }

  /// Una vez por observación SegFormer nueva: qué hay en el corredor cercano.
  void _updateEnvironment(CorridorSemantics corridor) {
    final observedAt = corridor.observedAt;
    if (!corridor.isValid || observedAt == null || corridor.bands.isEmpty) {
      _streaks.clear();
      _near.clear();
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

    _streaks.removeWhere(
      (key, _) => !key.startsWith('close:') && !present.containsKey(key),
    );
    _near.removeWhere(
      (key, _) => !key.startsWith('close:') && !present.containsKey(key),
    );
    for (final entry in present.entries) {
      _streaks[entry.key] = (_streaks[entry.key] ?? 0) + 1;
      _near[entry.key] = entry.value;
    }
  }

  Iterable<String> _priority(Iterable<String> keys) {
    int rank(String key) => key == 'stairs'
        ? 0
        : key.startsWith('obstacle:')
        ? 1
        : 2;
    return keys.toList()..sort((a, b) => rank(a).compareTo(rank(b)));
  }

  Duration _cooldownOf(String key) => key == 'stairs'
      ? config.stairsCooldown
      : key == 'road'
      ? config.roadCooldown
      : key.startsWith('close:')
      ? config.closeSurfaceCooldown
      : config.obstacleCooldown;

  HazardAlert _environmentAlert(String key, {required bool near}) {
    final closeness = near ? ', muy cerca' : '';
    if (key == 'stairs') {
      return HazardAlert(
        kind: HazardAlertKind.stairs,
        message: 'Atención, posible escalón o escalera al frente$closeness.',
      );
    }
    if (key == 'road') {
      return const HazardAlert(
        kind: HazardAlertKind.road,
        message: 'Atención, calzada al frente. Puede haber un borde de andén.',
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
    );
  }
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
