import 'dart:typed_data';
import 'dart:ui';

import '../../models/depth_observation.dart';

/// Por qué una proximidad es o no utilizable. Solo [valid] trae valor.
enum ProximityStatus {
  valid,

  /// No hay observación Depth o no trae mapa reducido.
  unavailable,

  /// La observación pertenece a otra sesión de cámara.
  otherGeneration,

  /// La observación supera la edad máxima configurada.
  stale,

  /// El mapa se calculó sobre un frame de otras dimensiones u orientación.
  frameMismatch,

  /// Caja no finita, fuera de [0,1] o sin área.
  degenerateBox,

  /// Percentiles robustos iguales (mapa uniforme): no hay escala relativa.
  degenerateDepth,

  /// Pocas celdas válidas dentro de la región muestreada.
  insufficientCells,
}

class ObjectProximityConfig {
  const ObjectProximityConfig({
    this.lowerFraction = 0.5,
    this.minValidCells = 2,
    this.minValidFraction = 0.5,
    this.maxDepthAge = const Duration(seconds: 4),
  }) : assert(lowerFraction > 0 && lowerFraction <= 1),
       assert(minValidCells >= 1),
       assert(minValidFraction > 0 && minValidFraction <= 1);

  /// Fracción inferior de la caja que se muestrea. La base del objeto suele
  /// estar apoyada en el suelo y es menos sensible al fondo que asoma por
  /// encima de personas, postes o ramas. 1.0 usa la caja completa.
  final double lowerFraction;

  /// Celdas válidas mínimas (en el mapa reducido) para aceptar la mediana.
  final int minValidCells;

  /// Proporción mínima de celdas válidas respecto a las muestreadas.
  final double minValidFraction;

  /// Edad máxima de la observación Depth respecto al frame de detección.
  /// Depth corre cada ~1,8 s: es una propuesta inicial, no un umbral validado.
  final Duration maxDepthAge;
}

/// Proximidad relativa de un objeto dentro del frame Depth.
///
/// [proximity] ∈ [0,1]: 0 = tan lejos como el percentil 5 de inverse-depth del
/// frame, 1 = tan cerca como el percentil 95. Es una posición relativa dentro
/// de la escena de ese frame, **no una distancia en metros**: la profundidad
/// monocular de Depth Anything V2 no tiene escala métrica sin calibración, y la
/// escala puede cambiar entre frames.
class ObjectProximity {
  const ObjectProximity._({
    required this.status,
    this.proximity,
    this.medianInverseDepth,
    this.validCells = 0,
    this.sampledCells = 0,
    this.depthTimestamp,
  });

  const ObjectProximity.invalid(ProximityStatus status)
    : this._(status: status);

  final ProximityStatus status;
  final double? proximity;

  /// Mediana cruda en unidades del modelo (relativas, sin escala métrica).
  final double? medianInverseDepth;
  final int validCells;
  final int sampledCells;

  /// Instante de la observación Depth usada (identifica la muestra).
  final DateTime? depthTimestamp;

  bool get isValid => status == ProximityStatus.valid;
}

/// Estima la proximidad relativa de cada caja YOLO sobre [DepthGrid].
///
/// Las cajas YOLO y el mapa Depth comparten el frame orientado (ambos sin
/// recorte), así que una coordenada normalizada es el mismo punto en los dos.
/// Esa correspondencia solo se acepta si las dimensiones coinciden.
class ObjectProximityEstimator {
  const ObjectProximityEstimator([this.config = const ObjectProximityConfig()]);

  final ObjectProximityConfig config;

  /// Comprueba una vez la observación y devuelve la proximidad de cada caja.
  List<ObjectProximity> estimateAll(
    List<Rect> boxes, {
    required DepthObservation? depth,
    required int frameWidth,
    required int frameHeight,
    required int generation,
    required DateTime now,
  }) {
    final rejection = _checkObservation(
      depth,
      frameWidth: frameWidth,
      frameHeight: frameHeight,
      generation: generation,
      now: now,
    );
    if (rejection != null) {
      return List.filled(boxes.length, ObjectProximity.invalid(rejection));
    }
    return [for (final box in boxes) _estimate(box, depth!)];
  }

  ObjectProximity estimate(
    Rect box, {
    required DepthObservation? depth,
    required int frameWidth,
    required int frameHeight,
    required int generation,
    required DateTime now,
  }) => estimateAll(
    [box],
    depth: depth,
    frameWidth: frameWidth,
    frameHeight: frameHeight,
    generation: generation,
    now: now,
  ).single;

  ProximityStatus? _checkObservation(
    DepthObservation? depth, {
    required int frameWidth,
    required int frameHeight,
    required int generation,
    required DateTime now,
  }) {
    final grid = depth?.grid;
    if (depth == null || grid == null) return ProximityStatus.unavailable;
    if (depth.generation != generation) return ProximityStatus.otherGeneration;
    final age = now.difference(depth.timestamp);
    if (age.isNegative || age > config.maxDepthAge) {
      return ProximityStatus.stale;
    }
    if (grid.sourceWidth != frameWidth || grid.sourceHeight != frameHeight) {
      return ProximityStatus.frameMismatch;
    }
    final range = depth.robustHigh - depth.robustLow;
    if (!range.isFinite || range <= 1e-12) {
      return ProximityStatus.degenerateDepth;
    }
    return null;
  }

  ObjectProximity _estimate(Rect box, DepthObservation depth) {
    if (!_isUsableBox(box)) {
      return const ObjectProximity.invalid(ProximityStatus.degenerateBox);
    }
    final grid = depth.grid!;
    final top = box.bottom - box.height * config.lowerFraction;
    final cells = _cellRange(box.left, box.right, grid.width);
    final rows = _cellRange(top, box.bottom, grid.height);
    final sampled = cells.count * rows.count;
    final samples = Float32List(sampled);
    var valid = 0;
    for (var y = rows.first; y < rows.first + rows.count; y++) {
      for (var x = cells.first; x < cells.first + cells.count; x++) {
        final value = grid.at(x, y);
        if (value.isFinite) samples[valid++] = value;
      }
    }
    if (valid < config.minValidCells ||
        valid < sampled * config.minValidFraction) {
      return ObjectProximity._(
        status: ProximityStatus.insufficientCells,
        validCells: valid,
        sampledCells: sampled,
        depthTimestamp: depth.timestamp,
      );
    }
    final median = _median(Float32List.sublistView(samples, 0, valid));
    final proximity =
        ((median - depth.robustLow) / (depth.robustHigh - depth.robustLow))
            .clamp(0.0, 1.0);
    return ObjectProximity._(
      status: ProximityStatus.valid,
      proximity: proximity,
      medianInverseDepth: median,
      validCells: valid,
      sampledCells: sampled,
      depthTimestamp: depth.timestamp,
    );
  }
}

bool _isUsableBox(Rect box) =>
    box.left.isFinite &&
    box.top.isFinite &&
    box.right.isFinite &&
    box.bottom.isFinite &&
    box.left >= 0 &&
    box.top >= 0 &&
    box.right <= 1 &&
    box.bottom <= 1 &&
    box.right > box.left &&
    box.bottom > box.top;

/// Celdas cuyo centro (i + 0,5) / size cae dentro de [start, end].
({int first, int count}) _cellRange(double start, double end, int size) {
  final first = (start * size - 0.5).ceil().clamp(0, size);
  final last = (end * size - 0.5).floor().clamp(-1, size - 1);
  return (first: first, count: last < first ? 0 : last - first + 1);
}

double _median(Float32List values) {
  final sorted = Float32List.fromList(values)..sort();
  final middle = sorted.length ~/ 2;
  return sorted.length.isOdd
      ? sorted[middle]
      : (sorted[middle - 1] + sorted[middle]) / 2;
}
