import '../../localization/detection_labels_es.dart';
import '../../models/detected_object.dart';
import '../mobility/mobility_perception.dart';
import '../mobility/object_tracker.dart';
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
}

enum HazardAlertKind {
  /// Objeto de YOLO con nivel `danger` (persona, vehículo, silla…).
  object,

  /// Escaleras, escalón o escalera mecánica (SegFormer).
  stairs,

  /// Obstáculo fijo que YOLO no reconoce: poste, columna, árbol… (SegFormer).
  obstacle,

  /// Calzada en el camino: posible borde de andén (SegFormer).
  road,
}

/// Frase lista para que Mark la diga.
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

  /// Olvida el historial (pausa, cambio de sesión de cámara).
  void reset() {
    _trackAlerts.clear();
    _environmentAlerts.clear();
    _alertedNear.clear();
    _streaks.clear();
    _near.clear();
    _lastAlert = null;
    _lastObservation = null;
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
    _trackAlerts.removeWhere(
      (_, at) => now.difference(at) > config.trackCooldown * 4,
    );
    final last = _lastAlert;
    if (last != null && now.difference(last) < config.minimumGap) return null;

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
        message: objectAlertMessage(best, config),
        trackId: bestAssessment.trackId,
      );
    }

    for (final key in _priority(_streaks.keys)) {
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

    _streaks.removeWhere((key, _) => !present.containsKey(key));
    _near.removeWhere((key, _) => !present.containsKey(key));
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
    final name =
        obstacleNamesEs[key.substring('obstacle:'.length)] ?? 'obstáculo';
    return HazardAlert(
      kind: HazardAlertKind.obstacle,
      message: 'Cuidado, $name al frente$closeness.',
    );
  }
}

/// Nombres hablados de las clases de obstáculo de SegFormer.
const obstacleNamesEs = <String, String>{
  'pole': 'poste',
  'column': 'columna',
  'streetlight': 'poste de luz',
  'tree': 'árbol',
  'signboard': 'letrero',
  'ashcan': 'caneca de basura',
  'box': 'caja',
  'barrel': 'barril',
  'plant': 'planta',
};

/// «Cuidado, persona al frente, muy cerca.» Sin metros: la proximidad es
/// relativa a la escena.
String objectAlertMessage(
  MobilityObject object, [
  HazardAlertConfig config = const HazardAlertConfig(),
]) {
  final name = spanishLabel(object.object.label).toLowerCase();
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
