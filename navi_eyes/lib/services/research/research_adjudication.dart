import 'research_annotation.dart';

/// Comparación entre anotadores independientes y adjudicación humana.
///
/// Nada aquí produce una etiqueta: comparar solo dice si los juicios FINAL
/// coinciden; si discrepan, el segmento queda pendiente hasta que una persona
/// adjudica. Nunca se promedia ni se elige automáticamente un valor.
// v2: cada adjudicación declara si la hizo una tercera persona o, por
// excepción, uno de los anotadores del segmento.
const adjudicationProtocolVersion = 'navi_fusion_adjudication_v2';

/// Discrepancia que exige adjudicación: |A − B| > 0,25 en cualquier target
/// (más de un nivel de la escala).
const discrepancyThreshold = 0.25;

enum SegmentReviewStatus {
  /// Menos de dos anotaciones FINAL vigentes de anotadores distintos.
  insufficientAnnotators,

  /// Dos o más FINAL y ninguna diferencia > 0,25.
  agreed,

  /// Alguna diferencia > 0,25 sin una adjudicación vigente.
  needsAdjudication,

  /// Hay una adjudicación humana sobre exactamente las FINAL vigentes.
  adjudicated,
}

const segmentReviewStatusNames = [
  'INSUFFICIENT_ANNOTATORS',
  'AGREED',
  'NEEDS_ADJUDICATION',
  'ADJUDICATED',
];

/// Diferencia de un target entre dos anotadores.
class TargetDifference {
  const TargetDifference({
    required this.target,
    required this.annotatorA,
    required this.annotatorB,
    required this.valueA,
    required this.valueB,
  });
  final String target, annotatorA, annotatorB;
  final double valueA, valueB;
  double get difference => (valueA - valueB).abs();

  /// Con margen para no depender del redondeo binario de .25/.75.
  bool get discrepant => difference > discrepancyThreshold + 1e-9;
}

class SegmentAgreement {
  SegmentAgreement({
    required this.segmentId,
    required this.finals,
    required this.notFinal,
    required this.differences,
  });
  final String segmentId;

  /// La FINAL vigente de cada anotador, ordenadas por anotador.
  final List<ResearchAnnotation> finals;

  /// Anotadores con su revisión vigente en PENDING o EXCLUDED. Se listan
  /// para trazabilidad, pero no se comparan ni bloquean el estado de las
  /// FINAL (igual que el consenso `navi_consensus_v2` del dataset).
  final List<ResearchAnnotation> notFinal;
  final List<TargetDifference> differences;

  List<TargetDifference> get discrepancies =>
      differences.where((d) => d.discrepant).toList();

  /// Ids de las FINAL comparadas, ordenados: lo que cita una adjudicación.
  List<String> get finalIds => [for (final a in finals) a.annotationId]..sort();

  SegmentReviewStatus get baseStatus => finals.length < 2
      ? SegmentReviewStatus.insufficientAnnotators
      : discrepancies.isEmpty
      ? SegmentReviewStatus.agreed
      : SegmentReviewStatus.needsAdjudication;
}

/// Compara las revisiones vigentes de un segmento (ver
/// `ResearchStore.currentAnnotations`): solo FINAL contra FINAL, todos los
/// pares de anotadores, los seis targets.
SegmentAgreement compareAnnotations(
  String segmentId,
  List<ResearchAnnotation> current,
) {
  final mine = current.where((a) => a.segment.segmentId == segmentId).toList();
  final byAnnotator = <String, ResearchAnnotation>{};
  for (final a in mine) {
    if (byAnnotator.containsKey(a.annotatorId)) {
      throw StateError('Más de una revisión vigente por anotador.');
    }
    byAnnotator[a.annotatorId] = a;
  }
  final finals =
      byAnnotator.values
          .where((a) => a.status == AnnotationStatus.finalised)
          .toList()
        ..sort((a, b) => a.annotatorId.compareTo(b.annotatorId));
  final notFinal =
      byAnnotator.values
          .where((a) => a.status != AnnotationStatus.finalised)
          .toList()
        ..sort((a, b) => a.annotatorId.compareTo(b.annotatorId));
  final differences = <TargetDifference>[
    for (var i = 0; i < finals.length; i++)
      for (var j = i + 1; j < finals.length; j++)
        for (final target in researchTargetNames)
          TargetDifference(
            target: target,
            annotatorA: finals[i].annotatorId,
            annotatorB: finals[j].annotatorId,
            valueA: finals[i].targets[target]!,
            valueB: finals[j].targets[target]!,
          ),
  ];
  return SegmentAgreement(
    segmentId: segmentId,
    finals: List.unmodifiable(finals),
    notFinal: List.unmodifiable(notFinal),
    differences: List.unmodifiable(differences),
  );
}

enum AdjudicationStatus { resolved, excluded }

const adjudicationStatusNames = ['RESOLVED', 'EXCLUDED'];

/// Quién adjudica. Lo normal es una tercera persona; si excepcionalmente
/// adjudica uno de los anotadores del segmento, queda registrado como
/// excepción y nunca se confunde con el procedimiento normal.
enum AdjudicatorRole { independent, annotatorException }

const adjudicatorRoleNames = ['INDEPENDENT', 'ANNOTATOR_EXCEPTION'];

/// La decisión de una persona sobre un segmento con discrepancias. Cita las
/// FINAL exactas que revisó: si después cambia alguna, la adjudicación deja
/// de estar vigente y el segmento vuelve a quedar pendiente.
class ResearchAdjudication {
  ResearchAdjudication({
    required this.adjudicationId,
    required this.segment,
    required this.adjudicatorId,
    required this.status,
    required List<String> reviewedAnnotationIds,
    required Map<String, double?> targets,
    required this.createdUtc,
    this.adjudicatorRole = AdjudicatorRole.independent,
    this.reasonCode,
    this.supersedesId,
    this.protocolVersion = adjudicationProtocolVersion,
  }) : reviewedAnnotationIds = List.unmodifiable(
         [...reviewedAnnotationIds]..sort(),
       ),
       targets = Map.unmodifiable(targets) {
    validateResearchId(adjudicationId);
    validateResearchId(adjudicatorId);
    if (supersedesId != null) validateResearchId(supersedesId!);
    for (final id in this.reviewedAnnotationIds) {
      validateResearchId(id);
    }
    if (protocolVersion != adjudicationProtocolVersion ||
        !createdUtc.isUtc ||
        this.reviewedAnnotationIds.length < 2 ||
        this.reviewedAnnotationIds.toSet().length !=
            this.reviewedAnnotationIds.length ||
        targets.length != 6 ||
        !researchTargetNames.every(targets.containsKey) ||
        targets.values.any(
          (v) =>
              v != null && (!v.isFinite || !researchTargetValues.contains(v)),
        )) {
      throw ArgumentError(
        'Adjudicación inválida: protocolo, FINAL citadas o escala.',
      );
    }
    if (status == AdjudicationStatus.resolved) {
      if (targets.values.any((v) => v == null) || reasonCode != null) {
        throw ArgumentError(
          'RESOLVED exige seis selecciones humanas y ningún motivo.',
        );
      }
    } else {
      if (reasonCode == null) throw ArgumentError('EXCLUDED requiere motivo.');
      validateResearchId(reasonCode!);
    }
  }

  final String adjudicationId, adjudicatorId, protocolVersion;
  final ResearchSegment segment;
  final AdjudicationStatus status;
  final AdjudicatorRole adjudicatorRole;
  final List<String> reviewedAnnotationIds;
  final Map<String, double?> targets;
  final DateTime createdUtc;
  final String? reasonCode, supersedesId;

  Map<String, Object?> toJson() => {
    'adjudication_id': adjudicationId,
    ...segment.toJson(),
    'adjudicator_id': adjudicatorId,
    'adjudicator_role': adjudicatorRoleNames[adjudicatorRole.index],
    'protocol_version': protocolVersion,
    'status': adjudicationStatusNames[status.index],
    'reason_code': reasonCode,
    'reviewed_annotation_ids': reviewedAnnotationIds,
    'created_utc': createdUtc.toIso8601String(),
    'supersedes_adjudication_id': supersedesId,
    'targets': targets,
  };

  factory ResearchAdjudication.fromJson(Map<String, dynamic> j) {
    final status = adjudicationStatusNames.indexOf(j['status'] as String);
    if (status < 0) throw const FormatException('Estado desconocido.');
    final role = adjudicatorRoleNames.indexOf(j['adjudicator_role'] as String);
    if (role < 0) {
      throw const FormatException('Rol de adjudicador desconocido.');
    }
    final raw = Map<String, dynamic>.from(j['targets'] as Map);
    final result = ResearchAdjudication(
      adjudicationId: j['adjudication_id'] as String,
      segment: ResearchSegment.fromJson(j),
      adjudicatorId: j['adjudicator_id'] as String,
      protocolVersion: j['protocol_version'] as String,
      status: AdjudicationStatus.values[status],
      adjudicatorRole: AdjudicatorRole.values[role],
      reviewedAnnotationIds: List<String>.from(
        j['reviewed_annotation_ids'] as List,
      ),
      targets: raw.map(
        (k, v) => MapEntry(k, v == null ? null : (v as num).toDouble()),
      ),
      createdUtc: DateTime.parse(j['created_utc'] as String),
      reasonCode: j['reason_code'] as String?,
      supersedesId: j['supersedes_adjudication_id'] as String?,
    );
    final keys = result.toJson().keys.toSet();
    if (j.keys.toSet().difference(keys).isNotEmpty ||
        keys.difference(j.keys.toSet()).isNotEmpty) {
      throw const FormatException(
        'Campos desconocidos/faltantes de adjudicación.',
      );
    }
    return result;
  }
}

/// Estado de revisión de un segmento: la comparación más la última
/// adjudicación, que solo cuenta si cita exactamente las FINAL vigentes.
class SegmentReview {
  SegmentReview({required this.agreement, this.adjudication});
  final SegmentAgreement agreement;

  /// La última adjudicación del segmento (vigente o no).
  final ResearchAdjudication? adjudication;

  bool get adjudicationCurrent {
    final a = adjudication;
    if (a == null) return false;
    final ids = agreement.finalIds;
    return a.reviewedAnnotationIds.length == ids.length &&
        [
          for (var i = 0; i < ids.length; i++)
            a.reviewedAnnotationIds[i] == ids[i],
        ].every((same) => same);
  }

  SegmentReviewStatus get status {
    final base = agreement.baseStatus;
    if (base == SegmentReviewStatus.needsAdjudication && adjudicationCurrent) {
      return SegmentReviewStatus.adjudicated;
    }
    return base;
  }
}

/// Filas largas (segmento, anotador, target, valor) de las FINAL vigentes:
/// el formato que necesitará el cálculo de acuerdo (p. ej. alfa de
/// Krippendorff ordinal por target) en la fase de análisis.
List<Map<String, Object>> reliabilityRows(List<ResearchAnnotation> current) => [
  for (final a in current)
    if (a.status == AnnotationStatus.finalised)
      for (final target in researchTargetNames)
        {
          'session_id': a.segment.sessionId,
          'segment_id': a.segment.segmentId,
          'annotator_id': a.annotatorId,
          'annotation_id': a.annotationId,
          'target': target,
          'value': a.targets[target]!,
        },
];
