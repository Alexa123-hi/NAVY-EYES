import '../../models/depth_observation.dart';
import '../../models/detected_object.dart';
import '../../models/segmentation_observation.dart';
import '../hazard/hazard_scorer.dart';
import '../mobility/mobility_perception.dart';

/// En qué está la percepción.
enum PerceptionStatus {
  /// Abriendo la cámara o esperando el primer resultado de esta sesión.
  starting,

  /// Llegan resultados.
  running,

  /// La app pasó a segundo plano: la cámara está suspendida y la escena
  /// conserva el último resultado, ya obsoleto.
  suspended,

  /// Cerrada: no volverá a producir resultados.
  closed,
}

/// Lo que la percepción sabe del entorno en un momento: todas las
/// detecciones relevantes (se anuncien o no), la profundidad y la
/// segmentación con las que se calcularon, la movilidad y el riesgo, y
/// cuándo se obtuvo cada cosa para saber si sigue vigente.
///
/// Es inmutable: cada resultado produce una escena nueva. No guarda imágenes:
/// los buffers RGB de [detection] son prestados por la cámara y no deben
/// leerse fuera del frame que los produjo.
class SceneState {
  const SceneState({
    required this.status,
    required this.generation,
    this.updatedAt,
    this.detection,
    this.mobility,
    this.assessments = const [],
    this.depth,
    this.segmentation,
    this.trafficLight,
    this.trafficLightConflict = false,
  });

  /// Sin resultados todavía.
  const SceneState.initial()
    : this(status: PerceptionStatus.starting, generation: 0);

  /// Tras este tiempo sin un resultado nuevo, la escena ya no describe lo que
  /// hay delante. Las preguntas al entorno podrán comprobarlo con [isFresh].
  static const defaultMaxAge = Duration(seconds: 2);

  final PerceptionStatus status;

  /// Sesión de cámara a la que pertenece (cambia al suspender y reanudar).
  final int generation;

  /// Cuándo se calculó esta escena (el instante de [mobility]).
  final DateTime? updatedAt;

  /// Último resultado de YOLO, con **todas** las detecciones de clases
  /// relevantes: también las que nunca se anuncian solas (sillas, tazas…),
  /// que siguen disponibles para «¿qué hay frente a mí?».
  final DetectionResult? detection;

  /// Proximidad, corredor y seguimiento (F1–F3) de [detection].
  final MobilitySnapshot? mobility;

  /// Riesgo heurístico por objeto (F4).
  final List<HazardAssessment> assessments;

  /// Última profundidad y segmentación usadas (cada una con su timestamp:
  /// van a otro ritmo que YOLO).
  final DepthObservation? depth;
  final SegmentationObservation? segmentation;

  /// El semáforo que se está siguiendo y si hay dos con colores distintos.
  final DetectedObject? trafficLight;
  final bool trafficLightConflict;

  List<DetectedObject> get objects => detection?.objects ?? const [];

  bool get hasResult => detection != null;

  DateTime? get depthAt => depth?.timestamp;
  DateTime? get segmentationAt => segmentation?.timestamp;

  /// Tiempo desde que se calculó; `null` sin resultados.
  Duration? age(DateTime now) {
    final at = updatedAt;
    return at == null ? null : now.difference(at);
  }

  /// La percepción está activa y el último resultado es reciente.
  bool isFresh(DateTime now, {Duration maxAge = defaultMaxAge}) {
    final elapsed = age(now);
    return status == PerceptionStatus.running &&
        elapsed != null &&
        elapsed <= maxAge;
  }

  /// La misma escena con otro estado (al suspender, reanudar o cerrar): los
  /// datos se conservan, pero dejan de estar vigentes.
  SceneState withStatus(PerceptionStatus status, {int? generation}) =>
      SceneState(
        status: status,
        generation: generation ?? this.generation,
        updatedAt: updatedAt,
        detection: detection,
        mobility: mobility,
        assessments: assessments,
        depth: depth,
        segmentation: segmentation,
        trafficLight: trafficLight,
        trafficLightConflict: trafficLightConflict,
      );
}
