import '../../models/depth_observation.dart';
import '../../models/detected_object.dart';
import '../../models/segmentation_observation.dart';
import 'object_proximity.dart';
import 'object_tracker.dart';
import 'walking_corridor.dart';

/// Una detección del frame actual con toda la información de movilidad.
class MobilityObject {
  const MobilityObject({
    required this.track,
    required this.proximity,
    required this.corridor,
  });

  final TrackedObject track;
  final ObjectProximity proximity;
  final CorridorOverlap corridor;

  DetectedObject get object => track.object;
}

/// Resultado de un frame YOLO. Es información para un futuro cálculo de
/// riesgo: no contiene puntuaciones, prioridades ni alertas.
class MobilitySnapshot {
  const MobilitySnapshot({
    required this.generation,
    required this.timestamp,
    required this.objects,
    required this.corridor,
  });

  final int generation;
  final DateTime timestamp;

  /// En el mismo orden que `DetectionResult.objects`.
  final List<MobilityObject> objects;

  /// Composición segmentada del corredor (común a todo el frame).
  final CorridorSemantics corridor;
}

/// Combina proximidad por objeto (F1), corredor (F2) y seguimiento (F3) sobre
/// las salidas ya calculadas. No ejecuta inferencias: reutiliza la última
/// observación Depth/SegFormer de `AnalysisCoordinator`, que llega con su
/// propia cadencia (~1,8–2 s) y por tanto puede ser de un frame anterior al
/// de las cajas. La edad máxima configurada acota ese desfase.
class MobilityPerception {
  MobilityPerception({
    this.proximityEstimator = const ObjectProximityEstimator(),
    this.corridor = const WalkingCorridor(),
    ObjectTracker? tracker,
  }) : tracker = tracker ?? ObjectTracker();

  final ObjectProximityEstimator proximityEstimator;
  final WalkingCorridor corridor;
  final ObjectTracker tracker;

  MobilitySnapshot update({
    required List<DetectedObject> objects,
    required int frameWidth,
    required int frameHeight,
    required int generation,
    required DateTime timestamp,
    DepthObservation? depth,
    SegmentationObservation? segmentation,
  }) {
    final proximities = proximityEstimator.estimateAll(
      [for (final object in objects) object.boundingBox],
      depth: depth,
      frameWidth: frameWidth,
      frameHeight: frameHeight,
      generation: generation,
      now: timestamp,
    );
    final tracks = tracker.update(
      objects,
      timestamp: timestamp,
      generation: generation,
      proximities: proximities,
    );
    return MobilitySnapshot(
      generation: generation,
      timestamp: timestamp,
      objects: [
        for (var i = 0; i < objects.length; i++)
          MobilityObject(
            track: tracks[i],
            proximity: proximities[i],
            corridor: corridor.overlap(objects[i].boundingBox),
          ),
      ],
      corridor: corridor.semantics(
        segmentation: segmentation,
        frameWidth: frameWidth,
        frameHeight: frameHeight,
        generation: generation,
        now: timestamp,
      ),
    );
  }

  /// Sesión de cámara nueva, suspensión o pérdida de cámara.
  void reset() => tracker.reset();
}

/// Texto compacto para el modo técnico. Solo describe datos; no anuncia nada.
String mobilityTechnicalSummary(MobilitySnapshot? snapshot) {
  if (snapshot == null) return 'Movilidad: esperando detecciones';
  final confirmed = snapshot.objects.where((o) => o.track.confirmed).length;
  final lines = <String>[
    'Movilidad: ${snapshot.objects.length} objetos · $confirmed confirmados',
  ];
  for (final item in snapshot.objects.take(4)) {
    final proximity = item.proximity.isValid
        ? 'prox ${item.proximity.proximity!.toStringAsFixed(2)}'
        : 'prox ${item.proximity.status.name}';
    final corridor = switch (item.corridor) {
      CorridorOverlap(:final boxFraction?, :final contactInCorridor?) =>
        'corr ${(boxFraction * 100).round()}%${contactInCorridor ? ' apoyo' : ''}',
      final overlap => 'corr ${overlap.invalidReason?.name ?? 'inválido'}',
    };
    lines.add(
      '#${item.track.trackId} ${item.object.label}'
      '${item.track.confirmed ? '' : ' (sin confirmar)'} · $proximity · '
      '$corridor · área ${_trend(item.track.areaTrend)} · '
      'prox ${_trend(item.track.proximityTrend)}',
    );
  }
  final semantics = snapshot.corridor;
  if (!semantics.isValid) {
    lines.add('Corredor: ${semantics.status.name}');
  } else {
    final near = semantics.bands.first;
    String percent(double? value) =>
        value == null ? '—' : '${(value * 100).round()}%';
    lines.add(
      'Corredor cercano: superficie ${percent(near.surfaceFraction)} '
      '(calle ${percent(near.roadFraction)}) · '
      'escaleras ${percent(near.levelChangeFraction)} · '
      'estructuras ${percent(near.verticalStructureFraction)}',
    );
    for (final band in semantics.bands.take(2)) {
      final obstacle = band.dominantOf(obstacleClasses);
      lines.add(
        'Obstáculos banda ${band.index == 0 ? 'cercana' : 'media'}: '
        '${percent(band.obstacleFraction)}'
        '${obstacle == null ? '' : ' ($obstacle)'} · '
        'escalón/escaleras ${percent(band.levelChangeFraction)}',
      );
    }
  }
  return lines.join('\n');
}

String _trend(TrendEstimate trend) => switch (trend.direction) {
  TrendDirection.approachingEstimate => 'acerca~',
  TrendDirection.recedingEstimate => 'aleja~',
  TrendDirection.noReliableTrend => '—',
};
