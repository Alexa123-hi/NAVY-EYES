import 'dart:math' as math;
import 'dart:ui';

import '../../models/segmentation_observation.dart';
import '../segmentation/segmentation_contract.dart';

/// Trapecio en coordenadas normalizadas del frame orientado que aproxima el
/// corredor probable de marcha: ancho abajo (cerca de los pies) y estrecho
/// hacia el horizonte.
///
/// Supone el teléfono en vertical, apuntando al frente y aproximadamente
/// nivelado. No sigue la ruta GPS ni la orientación real de la marcha: es una
/// región fija de la imagen, no una trayectoria medida.
class WalkingCorridorConfig {
  const WalkingCorridorConfig({
    this.topY = 0.55,
    this.bottomLeftX = 0.15,
    this.bottomRightX = 0.85,
    this.topLeftX = 0.38,
    this.topRightX = 0.62,
    this.bandCount = 3,
    this.maxSegmentationAge = const Duration(seconds: 4),
  }) : assert(topY >= 0 && topY < 1),
       assert(bottomLeftX < bottomRightX),
       assert(topLeftX < topRightX),
       assert(bandCount >= 1);

  /// Borde superior del corredor; el inferior es siempre el borde de la imagen.
  final double topY;
  final double bottomLeftX;
  final double bottomRightX;
  final double topLeftX;
  final double topRightX;

  /// Bandas horizontales del corredor, de abajo (cerca) hacia arriba (lejos).
  final int bandCount;

  /// Edad máxima de la segmentación (~2 s de cadencia). Propuesta inicial.
  final Duration maxSegmentationAge;

  /// Vértices en sentido horario empezando abajo a la izquierda.
  List<Offset> get polygon => [
    Offset(bottomLeftX, 1),
    Offset(topLeftX, topY),
    Offset(topRightX, topY),
    Offset(bottomRightX, 1),
  ];

  double get area =>
      ((bottomRightX - bottomLeftX) + (topRightX - topLeftX)) / 2 * (1 - topY);

  /// Límites horizontales del corredor a la altura [y], o null fuera de él.
  ({double left, double right})? spanAt(double y) {
    if (y < topY || y > 1) return null;
    final t = (y - topY) / (1 - topY);
    return (
      left: topLeftX + (bottomLeftX - topLeftX) * t,
      right: topRightX + (bottomRightX - topRightX) * t,
    );
  }

  bool contains(Offset point) {
    final span = spanAt(point.dy);
    return span != null && point.dx >= span.left && point.dx <= span.right;
  }
}

/// Por qué no se pudo medir la intersección con el corredor.
enum CorridorOverlapIssue {
  /// Caja no finita o sin área.
  degenerateBox,
}

/// Intersección **geométrica** de una caja con el corredor. No dice nada de
/// si esa región es transitable ni de si el objeto es un peligro.
///
/// Si no es válida, las mediciones son null: una medición inexistente no debe
/// confundirse con «0 % dentro» ni con «fuera del camino».
class CorridorOverlap {
  const CorridorOverlap({
    required double this.boxFraction,
    required double this.corridorFraction,
    required bool this.contactInCorridor,
  }) : invalidReason = null;

  const CorridorOverlap.invalid(CorridorOverlapIssue this.invalidReason)
    : boxFraction = null,
      corridorFraction = null,
      contactInCorridor = null;

  /// Null si la medición es válida.
  final CorridorOverlapIssue? invalidReason;

  bool get valid => invalidReason == null;

  /// Área de la caja dentro del corredor / área de la caja.
  final double? boxFraction;

  /// Área de la caja dentro del corredor / área del corredor.
  final double? corridorFraction;

  /// El punto medio del borde inferior (apoyo aparente en el suelo) cae dentro.
  final bool? contactInCorridor;
}

enum CorridorSemanticsStatus {
  valid,
  unavailable,
  otherGeneration,
  stale,
  frameMismatch,
}

/// Composición segmentada de una banda horizontal del corredor.
///
/// Las fracciones describen lo que SegFormer etiquetó, no seguridad: «suelo»
/// no garantiza que no haya huecos, bordillos u objetos no reconocidos.
class CorridorBand {
  const CorridorBand({
    required this.index,
    required this.top,
    required this.bottom,
    required this.cellCount,
    required this.classFractions,
    required this.unlabeledFraction,
  });

  /// 0 = banda inferior (la más cercana a los pies).
  final int index;
  final double top;
  final double bottom;

  /// Celdas del mapa SegFormer cuyo centro cae en esta banda del corredor.
  final int cellCount;

  /// Fracción de celdas por clase del mapa (KEEP y obstáculos, nombre ADE20K).
  /// Vacío sin celdas.
  final Map<String, double> classFractions;

  /// Celdas cuyo argmax no es ninguna clase del mapa; null sin celdas.
  final double? unlabeledFraction;

  bool get hasCells => cellCount > 0;

  double? _sum(Set<String> names) => hasCells
      ? names.fold<double>(0, (sum, name) => sum + (classFractions[name] ?? 0))
      : null;

  /// floor + sidewalk + road. Superficie segmentada, no garantía de paso.
  double? get surfaceFraction => _sum(walkingSurfaceClasses);

  double? get roadFraction => _sum(const {'road'});

  /// stairs + stairway + escalator + step.
  double? get levelChangeFraction => _sum(levelChangeClasses);

  /// wall + fence + railing + bannister + door.
  double? get verticalStructureFraction => _sum(verticalStructureClasses);

  /// Postes, columnas, árboles, canecas… (ver [obstacleClasses]).
  double? get obstacleFraction => _sum(obstacleClasses);

  /// Clase de [names] con mayor fracción en la banda, o null si ninguna aparece.
  String? dominantOf(Set<String> names) {
    String? best;
    var bestFraction = 0.0;
    for (final name in names) {
      final fraction = classFractions[name] ?? 0;
      if (fraction > bestFraction) {
        best = name;
        bestFraction = fraction;
      }
    }
    return best;
  }
}

const walkingSurfaceClasses = {'floor', 'sidewalk', 'road'};
const levelChangeClasses = {'stairs', 'stairway', 'escalator', 'step'};

/// Obstáculos fijos que YOLO (COCO) no reconoce.
const obstacleClasses = {
  'pole',
  'column',
  'streetlight',
  'tree',
  'signboard',
  'ashcan',
  'box',
  'barrel',
  'plant',
  'desk',
  'table',
  'cabinet',
  'wardrobe',
  'chest of drawers',
  'shelf',
  'bookcase',
  'counter',
};
const verticalStructureClasses = {
  'wall',
  'fence',
  'railing',
  'bannister',
  'door',
};

class CorridorSemantics {
  const CorridorSemantics({
    required this.status,
    this.bands = const [],
    this.observedAt,
  });

  const CorridorSemantics.invalid(CorridorSemanticsStatus status)
    : this(status: status);

  final CorridorSemanticsStatus status;

  /// De abajo hacia arriba. Vacío salvo con [CorridorSemanticsStatus.valid].
  final List<CorridorBand> bands;

  /// Instante de la observación SegFormer usada. Permite distinguir una
  /// observación nueva de la misma repetida en varios frames YOLO.
  final DateTime? observedAt;

  bool get isValid => status == CorridorSemanticsStatus.valid;
}

class WalkingCorridor {
  const WalkingCorridor([this.config = const WalkingCorridorConfig()]);

  final WalkingCorridorConfig config;

  CorridorOverlap overlap(Rect box) {
    if (!box.left.isFinite ||
        !box.top.isFinite ||
        !box.right.isFinite ||
        !box.bottom.isFinite ||
        box.right <= box.left ||
        box.bottom <= box.top) {
      return const CorridorOverlap.invalid(CorridorOverlapIssue.degenerateBox);
    }
    final intersection = _polygonArea(_clipToRect(config.polygon, box));
    return CorridorOverlap(
      boxFraction: (intersection / (box.width * box.height)).clamp(0.0, 1.0),
      corridorFraction: (intersection / config.area).clamp(0.0, 1.0),
      contactInCorridor: config.contains(box.bottomCenter),
    );
  }

  /// Composición por bandas del corredor según el mapa SegFormer.
  CorridorSemantics semantics({
    required SegmentationObservation? segmentation,
    required int frameWidth,
    required int frameHeight,
    required int generation,
    required DateTime now,
  }) {
    final rejection = checkSegmentationEvidence(
      segmentation,
      frameWidth: frameWidth,
      frameHeight: frameHeight,
      generation: generation,
      now: now,
      maxAge: config.maxSegmentationAge,
    );
    if (rejection != null) return CorridorSemantics.invalid(rejection);
    final grid = segmentation!.labelGrid!;
    final names = segmentationLabelNames;
    final bandHeight = (1 - config.topY) / config.bandCount;
    final counts = List.generate(
      config.bandCount,
      (_) => List<int>.filled(names.length + 1, 0),
    );
    for (var y = 0; y < grid.height; y++) {
      final cy = (y + 0.5) / grid.height;
      final span = config.spanAt(cy);
      if (span == null) continue;
      final band = math.min(
        config.bandCount - 1,
        ((1 - cy) / bandHeight).floor(),
      );
      for (var x = 0; x < grid.width; x++) {
        final cx = (x + 0.5) / grid.width;
        if (cx < span.left || cx > span.right) continue;
        final label = grid.at(x, y);
        counts[band][label < names.length ? label : names.length]++;
      }
    }
    return CorridorSemantics(
      status: CorridorSemanticsStatus.valid,
      observedAt: segmentation.timestamp,
      bands: [
        for (var band = 0; band < config.bandCount; band++)
          _band(band, counts[band], names, bandHeight),
      ],
    );
  }

  CorridorBand _band(
    int index,
    List<int> counts,
    List<String> names,
    double bandHeight,
  ) {
    final total = counts.fold<int>(0, (sum, value) => sum + value);
    return CorridorBand(
      index: index,
      top: 1 - (index + 1) * bandHeight,
      bottom: 1 - index * bandHeight,
      cellCount: total,
      classFractions: total == 0
          ? const {}
          : {
              for (var i = 0; i < names.length; i++)
                names[i]: counts[i] / total,
            },
      unlabeledFraction: total == 0 ? null : counts[names.length] / total,
    );
  }
}

/// Motivo para no usar una observación SegFormer en este frame, o null si es
/// utilizable (con mapa de etiquetas, de esta sesión, reciente y del mismo
/// frame orientado).
CorridorSemanticsStatus? checkSegmentationEvidence(
  SegmentationObservation? segmentation, {
  required int frameWidth,
  required int frameHeight,
  required int generation,
  required DateTime now,
  required Duration maxAge,
}) {
  final grid = segmentation?.labelGrid;
  if (segmentation == null || !segmentation.available || grid == null) {
    return CorridorSemanticsStatus.unavailable;
  }
  if (segmentation.generation != generation) {
    return CorridorSemanticsStatus.otherGeneration;
  }
  final age = now.difference(segmentation.timestamp);
  if (age.isNegative || age > maxAge) return CorridorSemanticsStatus.stale;
  if (grid.sourceWidth != frameWidth || grid.sourceHeight != frameHeight) {
    return CorridorSemanticsStatus.frameMismatch;
  }
  return null;
}

/// Sutherland–Hodgman: recorta un polígono convexo contra un rectángulo.
List<Offset> _clipToRect(List<Offset> polygon, Rect rect) {
  var output = polygon;
  final edges = <(bool Function(Offset), Offset Function(Offset, Offset))>[
    ((p) => p.dx >= rect.left, (a, b) => _atX(a, b, rect.left)),
    ((p) => p.dx <= rect.right, (a, b) => _atX(a, b, rect.right)),
    ((p) => p.dy >= rect.top, (a, b) => _atY(a, b, rect.top)),
    ((p) => p.dy <= rect.bottom, (a, b) => _atY(a, b, rect.bottom)),
  ];
  for (final (inside, intersect) in edges) {
    if (output.isEmpty) break;
    final input = output;
    output = [];
    for (var i = 0; i < input.length; i++) {
      final current = input[i];
      final previous = input[(i + input.length - 1) % input.length];
      if (inside(current)) {
        if (!inside(previous)) output.add(intersect(previous, current));
        output.add(current);
      } else if (inside(previous)) {
        output.add(intersect(previous, current));
      }
    }
  }
  return output;
}

Offset _atX(Offset a, Offset b, double x) =>
    Offset(x, a.dy + (b.dy - a.dy) * (x - a.dx) / (b.dx - a.dx));

Offset _atY(Offset a, Offset b, double y) =>
    Offset(a.dx + (b.dx - a.dx) * (y - a.dy) / (b.dy - a.dy), y);

double _polygonArea(List<Offset> points) {
  if (points.length < 3) return 0;
  var twice = 0.0;
  for (var i = 0; i < points.length; i++) {
    final a = points[i];
    final b = points[(i + 1) % points.length];
    twice += a.dx * b.dy - b.dx * a.dy;
  }
  return twice.abs() / 2;
}
