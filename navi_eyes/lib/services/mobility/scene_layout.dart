import '../../localization/detection_labels_es.dart';
import '../../models/detected_object.dart';
import '../../models/segmentation_observation.dart';
import '../segmentation/segmentation_contract.dart';
import 'walking_corridor.dart';

/// Qué ocupa cada tercio de la imagen completa según SegFormer: paredes,
/// puertas, escritorios, armarios… Complementa a YOLO (que no conoce esos
/// muebles) para describir el entorno y orientarse.
///
/// A diferencia de [CorridorSemantics], no se limita al suelo del corredor.
class SceneLayout {
  const SceneLayout({
    required this.status,
    this.zones = const {},
    this.observedAt,
  });

  const SceneLayout.invalid(CorridorSemanticsStatus status)
    : this(status: status);

  /// Mismos motivos de rechazo que el corredor.
  final CorridorSemanticsStatus status;

  /// Fracción de celdas de cada zona por clase del mapa de etiquetas.
  final Map<HorizontalPosition, Map<String, double>> zones;

  /// Instante de la observación SegFormer usada.
  final DateTime? observedAt;

  bool get isValid => status == CorridorSemanticsStatus.valid;

  double fraction(HorizontalPosition zone, String name) =>
      zones[zone]?[name] ?? 0;

  /// Clase de [names] que más cubre [zone], con su fracción, o null.
  ({String name, double fraction})? dominantOf(
    HorizontalPosition zone,
    Set<String> names,
  ) {
    ({String name, double fraction})? best;
    for (final name in names) {
      final value = fraction(zone, name);
      if (value > 0 && (best == null || value > best.fraction)) {
        best = (name: name, fraction: value);
      }
    }
    return best;
  }
}

/// Divide la imagen en tercios verticales (los mismos que YOLO usa para
/// izquierda, frente y derecha) y cuenta las clases de cada uno.
SceneLayout computeSceneLayout({
  required SegmentationObservation? segmentation,
  required int frameWidth,
  required int frameHeight,
  required int generation,
  required DateTime now,
  Duration maxAge = const Duration(seconds: 4),
}) {
  final rejection = checkSegmentationEvidence(
    segmentation,
    frameWidth: frameWidth,
    frameHeight: frameHeight,
    generation: generation,
    now: now,
    maxAge: maxAge,
  );
  if (rejection != null) return SceneLayout.invalid(rejection);
  final grid = segmentation!.labelGrid!;
  final names = segmentationLabelNames;
  final counts = {
    for (final zone in HorizontalPosition.values)
      zone: List<int>.filled(names.length, 0),
  };
  final totals = {for (final zone in HorizontalPosition.values) zone: 0};
  for (var y = 0; y < grid.height; y++) {
    for (var x = 0; x < grid.width; x++) {
      final zone = x * 3 < grid.width
          ? HorizontalPosition.left
          : x * 3 < grid.width * 2
          ? HorizontalPosition.center
          : HorizontalPosition.right;
      totals[zone] = totals[zone]! + 1;
      final label = grid.at(x, y);
      if (label < names.length) counts[zone]![label]++;
    }
  }
  return SceneLayout(
    status: CorridorSemanticsStatus.valid,
    observedAt: segmentation.timestamp,
    zones: {
      for (final zone in HorizontalPosition.values)
        zone: {
          for (var i = 0; i < names.length; i++)
            if (counts[zone]![i] > 0)
              names[i]: counts[zone]![i] / totals[zone]!,
        },
    },
  );
}

/// Muebles con los que YOLO confunde a menudo un refrigerador.
const _refrigeratorLookalikes = {
  'wardrobe',
  'cabinet',
  'chest of drawers',
  'shelf',
  'bookcase',
};

/// Nombre hablado de un objeto YOLO, corregido con SegFormer cuando YOLO dice
/// «refrigerador» y en esa zona hay un armario, mueble o estante (COCO no tiene
/// esas clases y los confunde).
String spokenObjectName(
  DetectedObject object,
  SceneLayout layout, {
  double minimumFraction = 0.15,
}) {
  if (object.label == 'refrigerator' && layout.isValid) {
    final lookalike = layout.dominantOf(
      object.horizontalPosition,
      _refrigeratorLookalikes,
    );
    if (lookalike != null && lookalike.fraction >= minimumFraction) {
      return spanishSegmentationLabel(lookalike.name);
    }
  }
  return spanishLabel(object.label).toLowerCase();
}
