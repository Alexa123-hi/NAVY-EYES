import '../../models/detected_object.dart';
import '../mobility/mobility_perception.dart';
import '../mobility/object_proximity.dart';
import '../mobility/object_tracker.dart';
import '../mobility/walking_corridor.dart';

/// Grupo de clase para el riesgo **como obstáculo o agente al caminar**.
///
/// No equivale a `DetectionClassCategory`: allí `knife` es `potentialHazard`,
/// pero para la marcha es un objeto pequeño de mano; y `chair` es `mobility`,
/// pero importa como obstáculo fijo.
enum HazardClassGroup {
  /// Vehículos motorizados: se mueven rápido y el daño potencial es alto.
  motorVehicle,

  /// Bicicleta, patineta, esquís: móviles y silenciosos.
  microMobility,
  person,

  /// Mobiliario y elementos fijos en los que se puede tropezar o chocar.
  largeObstacle,
  animal,

  /// Semáforo y señal de pare: suelen estar elevados; el poste no se detecta.
  signage,

  /// Bolsos y paraguas, normalmente llevados por una persona.
  carried,

  /// Objetos de mano o de mesa: rara vez obstruyen la marcha.
  smallObject,
}

/// Parámetros heurísticos iniciales. **No están calibrados**: deben validarse
/// con sesiones reales antes de usarse para alertas.
class HazardScorerConfig {
  const HazardScorerConfig({
    this.groupWeights = defaultHazardGroupWeights,
    this.classGroups = defaultHazardClassGroups,
    this.unmappedClassWeight = 0.3,
    this.proximityWeight = 0.5,
    this.corridorWeight = 0.4,
    this.trendWeight = 0.1,
    this.cautionThreshold = 0.35,
    this.dangerThreshold = 0.6,
  }) : assert(cautionThreshold < dangerThreshold);

  final Map<HazardClassGroup, double> groupWeights;
  final Map<String, HazardClassGroup> classGroups;

  /// Para etiquetas sin grupo: se marca como incertidumbre, no se oculta.
  final double unmappedClassWeight;

  /// Pesos de exposición; suman 1.
  final double proximityWeight;
  final double corridorWeight;
  final double trendWeight;

  final double cautionThreshold;
  final double dangerThreshold;

  double get _exposureWeightSum =>
      proximityWeight + corridorWeight + trendWeight;
}

const defaultHazardGroupWeights = <HazardClassGroup, double>{
  HazardClassGroup.motorVehicle: 0.9,
  HazardClassGroup.microMobility: 0.75,
  HazardClassGroup.person: 0.7,
  HazardClassGroup.largeObstacle: 0.65,
  HazardClassGroup.animal: 0.55,
  HazardClassGroup.signage: 0.3,
  HazardClassGroup.carried: 0.3,
  HazardClassGroup.smallObject: 0.15,
};

/// Lo que importa para moverse: vehículos, bicicletas, personas, animales,
/// semáforos y señales, y obstáculos grandes. Es lo único que Ethan dice por
/// su cuenta (avisos y narración) y lo único que se marca sobre la cámara,
/// para no saturar en el trayecto. Lo demás (objetos pequeños o que se
/// cargan: una taza, un portátil, una mochila) se sigue detectando y se dice
/// solo si la persona pregunta («¿qué hay en frente?», «¿hay una botella?»).
bool isMobilityRelevant(String label) {
  final group = defaultHazardClassGroups[label];
  return group != null &&
      group != HazardClassGroup.carried &&
      group != HazardClassGroup.smallObject &&
      !notInColombianStreets.contains(label);
}

/// Clases de YOLO que no aparecen en una calle colombiana: si el modelo
/// confunde algo con ellas, Ethan no lo dice solo (sí si se pregunta).
const notInColombianStreets = {
  'skis',
  'snowboard',
  'boat',
  'elephant',
  'bear',
  'zebra',
  'giraffe',
};

/// P3: muebles de interiores. Solo se narran si están en el camino y cerca;
/// si no, solo cuando la persona pregunta.
const indoorObjects = {
  'bed',
  'toilet',
  'refrigerator',
  'oven',
  'sink',
  'couch',
};

/// P1: lo que se avisa en cuanto está cerca y en el camino, aunque todavía no
/// sea un peligro inmediato: personas, vehículos, bicicletas y obstáculos
/// grandes de la calle o de la casa (no los de [indoorObjects]). Las
/// personas iban solo en la narración, que se descarta si Ethan está
/// hablando: en la prueba no avisaba de quien tenía al frente.
bool isHighPriorityObject(String label) {
  if (!isMobilityRelevant(label) || indoorObjects.contains(label)) {
    return false;
  }
  return switch (defaultHazardClassGroups[label]) {
    HazardClassGroup.person ||
    HazardClassGroup.motorVehicle ||
    HazardClassGroup.microMobility ||
    HazardClassGroup.largeObstacle => true,
    _ => false,
  };
}

/// Lo que se avisa en cuanto aparece en el camino (una vez por objeto):
/// personas, vehículos, bicicletas, obstáculos grandes ([isHighPriorityObject])
/// y animales. No los muebles de interiores ni lo pequeño.
bool announcesOnAppearance(String label) =>
    isHighPriorityObject(label) ||
    (isMobilityRelevant(label) &&
        defaultHazardClassGroups[label] == HazardClassGroup.animal);

/// Personas, animales y vehículos (también bicicletas y patinetas): a un lado
/// no se avisan ni se narran; solo si estorban el camino ([inWalkingPath]).
/// Un vehículo o una bicicleta que se acerca por un lado sí se avisa
/// ([sideObjectWorthAlert]). Se describen si la persona pregunta qué hay.
bool onlyWhenInPath(String label) => switch (defaultHazardClassGroups[label]) {
  HazardClassGroup.person ||
  HazardClassGroup.animal ||
  HazardClassGroup.motorVehicle ||
  HazardClassGroup.microMobility => true,
  _ => false,
};

/// Carros, motos, buses, camiones, bicicletas y patinetas.
bool isVehicle(String label) => switch (defaultHazardClassGroups[label]) {
  HazardClassGroup.motorVehicle || HazardClassGroup.microMobility => true,
  _ => false,
};

/// El objeto toca el corredor de marcha (o, si no se sabe, está al frente).
bool inWalkingPath(MobilityObject object) =>
    object.corridor.contactInCorridor ??
    object.object.horizontalPosition == HorizontalPosition.center;

/// La proximidad o el tamaño en pantalla dicen que se acerca.
bool isApproaching(MobilityObject object) =>
    object.track.proximityTrend.direction ==
        TrendDirection.approachingEstimate ||
    object.track.areaTrend.direction == TrendDirection.approachingEstimate;

/// ¿Se puede avisar este objeto por su posición? Personas, animales,
/// vehículos y obstáculos grandes de la calle (banca, hidrante…) solo si
/// estorban el camino, salvo un vehículo o bicicleta que se acerca por un
/// lado; lo demás, siempre. Un obstáculo grande no se mueve: a un lado nunca
/// estorbará, pero la narración sí lo nombra para orientarse.
bool sideObjectWorthAlert(MobilityObject object) {
  final label = object.object.label;
  final group = defaultHazardClassGroups[label];
  final pathOnly =
      onlyWhenInPath(label) || group == HazardClassGroup.largeObstacle;
  if (!pathOnly || inWalkingPath(object)) return true;
  return (group == HazardClassGroup.motorVehicle ||
          group == HazardClassGroup.microMobility) &&
      isApproaching(object);
}

/// Todas las etiquetas COCO que el filtro no descarta (KEEP y PENDING).
const defaultHazardClassGroups = <String, HazardClassGroup>{
  'car': HazardClassGroup.motorVehicle,
  'motorcycle': HazardClassGroup.motorVehicle,
  'bus': HazardClassGroup.motorVehicle,
  'truck': HazardClassGroup.motorVehicle,
  'train': HazardClassGroup.motorVehicle,
  'bicycle': HazardClassGroup.microMobility,
  'skateboard': HazardClassGroup.microMobility,
  'skis': HazardClassGroup.microMobility,
  'snowboard': HazardClassGroup.microMobility,
  'person': HazardClassGroup.person,
  'bench': HazardClassGroup.largeObstacle,
  'chair': HazardClassGroup.largeObstacle,
  'couch': HazardClassGroup.largeObstacle,
  'potted plant': HazardClassGroup.largeObstacle,
  'dining table': HazardClassGroup.largeObstacle,
  'fire hydrant': HazardClassGroup.largeObstacle,
  'parking meter': HazardClassGroup.largeObstacle,
  'bed': HazardClassGroup.largeObstacle,
  'toilet': HazardClassGroup.largeObstacle,
  'refrigerator': HazardClassGroup.largeObstacle,
  'oven': HazardClassGroup.largeObstacle,
  'sink': HazardClassGroup.largeObstacle,
  'suitcase': HazardClassGroup.largeObstacle,
  'boat': HazardClassGroup.largeObstacle,
  'dog': HazardClassGroup.animal,
  'cat': HazardClassGroup.animal,
  'horse': HazardClassGroup.animal,
  'sheep': HazardClassGroup.animal,
  'cow': HazardClassGroup.animal,
  'elephant': HazardClassGroup.animal,
  'bear': HazardClassGroup.animal,
  'zebra': HazardClassGroup.animal,
  'giraffe': HazardClassGroup.animal,
  'traffic light': HazardClassGroup.signage,
  'stop sign': HazardClassGroup.signage,
  'backpack': HazardClassGroup.carried,
  'umbrella': HazardClassGroup.carried,
  'handbag': HazardClassGroup.carried,
  'bird': HazardClassGroup.smallObject,
  'bottle': HazardClassGroup.smallObject,
  'wine glass': HazardClassGroup.smallObject,
  'cup': HazardClassGroup.smallObject,
  'fork': HazardClassGroup.smallObject,
  'knife': HazardClassGroup.smallObject,
  'spoon': HazardClassGroup.smallObject,
  'bowl': HazardClassGroup.smallObject,
  'banana': HazardClassGroup.smallObject,
  'apple': HazardClassGroup.smallObject,
  'sandwich': HazardClassGroup.smallObject,
  'orange': HazardClassGroup.smallObject,
  'broccoli': HazardClassGroup.smallObject,
  'carrot': HazardClassGroup.smallObject,
  'hot dog': HazardClassGroup.smallObject,
  'pizza': HazardClassGroup.smallObject,
  'donut': HazardClassGroup.smallObject,
  'cake': HazardClassGroup.smallObject,
  'tv': HazardClassGroup.smallObject,
  'laptop': HazardClassGroup.smallObject,
  'mouse': HazardClassGroup.smallObject,
  'remote': HazardClassGroup.smallObject,
  'keyboard': HazardClassGroup.smallObject,
  'cell phone': HazardClassGroup.smallObject,
  'microwave': HazardClassGroup.smallObject,
  'toaster': HazardClassGroup.smallObject,
  'book': HazardClassGroup.smallObject,
  'clock': HazardClassGroup.smallObject,
  'vase': HazardClassGroup.smallObject,
  'scissors': HazardClassGroup.smallObject,
  'teddy bear': HazardClassGroup.smallObject,
  'hair drier': HazardClassGroup.smallObject,
  'toothbrush': HazardClassGroup.smallObject,
  'sports ball': HazardClassGroup.smallObject,
  'baseball bat': HazardClassGroup.smallObject,
  'surfboard': HazardClassGroup.smallObject,
};

enum HazardLevel { informational, caution, danger }

enum HazardStatus {
  /// Track confirmado con caja válida: tiene nivel y puntuación.
  evaluated,

  /// El tracker aún no lo confirmó: no se evalúa (posible falso positivo).
  unconfirmed,

  /// Caja degenerada: ni proximidad ni corredor medibles.
  invalidObject,
}

enum HazardFactor { proximity, corridor, trend }

enum HazardUncertainty {
  /// Proximidad no válida (ver `proximityStatus`).
  proximityUnavailable,

  /// Corredor no medible (ver `corridorIssue`).
  corridorUnavailable,

  /// Sin muestras suficientes para una tendencia.
  trendUnavailable,

  /// Área y proximidad indican direcciones opuestas.
  trendConflict,

  /// La clase no está en la tabla; se usó `unmappedClassWeight`.
  unmappedClass,

  /// Ningún factor espacial válido: solo hay cota de peor caso.
  noSpatialEvidence,

  /// La puntuación alcanzaría `danger`, pero falta proximidad o corredor.
  insufficientEvidenceForDanger,
}

/// Aporte de un factor de exposición. [value] null = dato no disponible.
class HazardFactorContribution {
  const HazardFactorContribution({
    required this.factor,
    required this.weight,
    required this.value,
  });

  final HazardFactor factor;
  final double weight;

  /// Valor normalizado 0..1, o null si faltó.
  final double? value;

  bool get used => value != null;
}

/// Evaluación de un objeto. No es una probabilidad de colisión.
class HazardAssessment {
  const HazardAssessment({
    required this.trackId,
    required this.label,
    required this.status,
    required this.classGroup,
    required this.classWeight,
    required this.factors,
    required this.uncertainties,
    required this.proximityStatus,
    required this.corridorIssue,
    this.level,
    this.score,
    this.scoreLow,
    this.scoreHigh,
  });

  final int trackId;
  final String label;
  final HazardStatus status;

  /// Null si la etiqueta no está en la tabla.
  final HazardClassGroup? classGroup;
  final double classWeight;
  final List<HazardFactorContribution> factors;
  final Set<HazardUncertainty> uncertainties;
  final ProximityStatus proximityStatus;
  final CorridorOverlapIssue? corridorIssue;

  /// Solo con [HazardStatus.evaluated].
  final HazardLevel? level;

  /// Estimación con los factores disponibles (pesos renormalizados). Null si
  /// no hay ningún factor espacial o el objeto no se evaluó.
  final double? score;

  /// Cotas si los factores faltantes valieran 0 (mejor caso) o 1 (peor caso).
  final double? scoreLow;
  final double? scoreHigh;

  /// Fracción del peso de exposición sin dato (0 = completo, 1 = nada).
  double get missingWeight {
    final total = factors.fold<double>(0, (sum, f) => sum + f.weight);
    if (total <= 0) return 1;
    final missing = factors
        .where((f) => !f.used)
        .fold<double>(0, (sum, f) => sum + f.weight);
    return missing / total;
  }
}

/// Riesgo heurístico, determinista y explicable por objeto.
///
/// Fórmula (todo en [0,1]):
///
///   exposición = Σ wᵢ·fᵢ / Σ wᵢ   sobre los factores **disponibles**
///   score      = peso_clase × exposición
///   scoreLow   = peso_clase × Σ_disp wᵢ·fᵢ / W
///   scoreHigh  = peso_clase × (Σ_disp wᵢ·fᵢ + Σ_falt wᵢ) / W
///
/// Factores: proximidad relativa válida; corredor = 0,5·boxFraction +
/// 0,5·apoyo; tendencia = 1 acercamiento, 0 alejamiento, 0,5 cambio medido
/// por debajo del umbral. Un dato faltante no vale 0: se excluye de la
/// estimación y amplía las cotas.
///
/// Nivel:
/// - danger: score ≥ dangerThreshold **y** proximidad y corredor válidos;
/// - caution: score ≥ cautionThreshold, o scoreHigh ≥ dangerThreshold (no se
///   puede descartar el peligro con los datos disponibles);
/// - informational: en otro caso.
class HazardScorer {
  const HazardScorer([this.config = const HazardScorerConfig()]);

  final HazardScorerConfig config;

  List<HazardAssessment> assessSnapshot(MobilitySnapshot snapshot) => [
    for (final object in snapshot.objects) assess(object),
  ];

  HazardAssessment assess(MobilityObject object) {
    final track = object.track;
    final label = track.object.label;
    final group = config.classGroups[label];
    final classWeight = group == null
        ? config.unmappedClassWeight
        : config.groupWeights[group] ?? config.unmappedClassWeight;
    final uncertainties = <HazardUncertainty>{
      if (group == null) HazardUncertainty.unmappedClass,
    };

    final proximity = object.proximity.isValid
        ? object.proximity.proximity
        : null;
    if (proximity == null) {
      uncertainties.add(HazardUncertainty.proximityUnavailable);
    }

    final overlap = object.corridor;
    final corridor = switch (overlap) {
      CorridorOverlap(:final boxFraction?, :final contactInCorridor?) =>
        0.5 * boxFraction + 0.5 * (contactInCorridor ? 1 : 0),
      _ => null,
    };
    if (corridor == null) {
      uncertainties.add(HazardUncertainty.corridorUnavailable);
    }

    final trend = _trendValue(track, uncertainties);
    final factors = [
      HazardFactorContribution(
        factor: HazardFactor.proximity,
        weight: config.proximityWeight,
        value: proximity,
      ),
      HazardFactorContribution(
        factor: HazardFactor.corridor,
        weight: config.corridorWeight,
        value: corridor,
      ),
      HazardFactorContribution(
        factor: HazardFactor.trend,
        weight: config.trendWeight,
        value: trend,
      ),
    ];

    HazardAssessment result(
      HazardStatus status, {
      HazardLevel? level,
      double? score,
      double? low,
      double? high,
    }) => HazardAssessment(
      trackId: track.trackId,
      label: label,
      status: status,
      classGroup: group,
      classWeight: classWeight,
      factors: List.unmodifiable(factors),
      uncertainties: Set.unmodifiable(uncertainties),
      proximityStatus: object.proximity.status,
      corridorIssue: overlap.invalidReason,
      level: level,
      score: score,
      scoreLow: low,
      scoreHigh: high,
    );

    if (object.proximity.status == ProximityStatus.degenerateBox &&
        overlap.invalidReason == CorridorOverlapIssue.degenerateBox) {
      return result(HazardStatus.invalidObject);
    }
    if (!track.confirmed) return result(HazardStatus.unconfirmed);

    final total = config._exposureWeightSum;
    var availableWeight = 0.0;
    var weightedSum = 0.0;
    for (final factor in factors) {
      if (factor.value case final value?) {
        availableWeight += factor.weight;
        weightedSum += factor.weight * value;
      }
    }
    final low = (classWeight * weightedSum / total).clamp(0.0, 1.0);
    final high = (classWeight * (weightedSum + total - availableWeight) / total)
        .clamp(0.0, 1.0);
    final score = availableWeight <= 0
        ? null
        : (classWeight * weightedSum / availableWeight).clamp(0.0, 1.0);
    if (score == null) uncertainties.add(HazardUncertainty.noSpatialEvidence);

    final dangerEvidence = proximity != null && corridor != null;
    final HazardLevel level;
    if (score != null && score >= config.dangerThreshold && dangerEvidence) {
      level = HazardLevel.danger;
    } else if ((score != null && score >= config.cautionThreshold) ||
        high >= config.dangerThreshold) {
      level = HazardLevel.caution;
      if (!dangerEvidence &&
          ((score ?? 0) >= config.dangerThreshold ||
              high >= config.dangerThreshold)) {
        uncertainties.add(HazardUncertainty.insufficientEvidenceForDanger);
      }
    } else {
      level = HazardLevel.informational;
    }
    return result(
      HazardStatus.evaluated,
      level: level,
      score: score,
      low: low,
      high: high,
    );
  }

  /// Prefiere la tendencia de proximidad; si no hay, la de área. Las dos se
  /// estiman entre cámara y objeto, no son movimiento propio del objeto.
  double? _trendValue(
    TrackedObject track,
    Set<HazardUncertainty> uncertainties,
  ) {
    double? valueOf(TrendEstimate trend) => switch (trend) {
      TrendEstimate(direction: TrendDirection.approachingEstimate) => 1,
      TrendEstimate(direction: TrendDirection.recedingEstimate) => 0,
      TrendEstimate(reason: TrendReason.belowThreshold) => 0.5,
      _ => null,
    };
    final proximity = valueOf(track.proximityTrend);
    final area = valueOf(track.areaTrend);
    if (proximity != null && area != null && (proximity - area).abs() == 1) {
      uncertainties.add(HazardUncertainty.trendConflict);
      return null;
    }
    final value = proximity ?? area;
    if (value == null) uncertainties.add(HazardUncertainty.trendUnavailable);
    return value;
  }
}

/// Texto compacto para el modo técnico. Solo describe; no anuncia nada.
String hazardTechnicalSummary(List<HazardAssessment> assessments) {
  if (assessments.isEmpty) return 'Riesgo (F4): sin objetos';
  final lines = <String>['Riesgo (F4, heurístico, sin alertas):'];
  for (final a in assessments.take(4)) {
    final head = '#${a.trackId} ${a.label}';
    switch (a.status) {
      case HazardStatus.unconfirmed:
        lines.add('$head · sin confirmar');
      case HazardStatus.invalidObject:
        lines.add('$head · caja inválida');
      case HazardStatus.evaluated:
        final score = a.score == null ? '—' : a.score!.toStringAsFixed(2);
        final missing = [
          for (final f in a.factors)
            if (!f.used) f.factor.name,
        ];
        lines.add(
          '$head · ${a.level!.name} $score '
          '[${a.scoreLow!.toStringAsFixed(2)}–${a.scoreHigh!.toStringAsFixed(2)}]'
          '${missing.isEmpty ? '' : ' · falta ${missing.join(', ')}'}',
        );
    }
  }
  return lines.join('\n');
}
