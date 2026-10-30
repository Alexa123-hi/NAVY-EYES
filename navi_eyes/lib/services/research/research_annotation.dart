// v2: cada anotación registra `evidence_consulted`, si quien anota abrió la
// evidencia estructurada antes de guardar. Es metadata de auditoría: no es
// target, no entra en las 308 entradas ni en el consenso. Las anotaciones v1
// se siguen leyendo, con evidenceConsulted = null (no se registró).
const annotationProtocolVersion = 'navi_fusion_human_5level_v2';
const legacyAnnotationProtocolVersion = 'navi_fusion_human_5level_v1';
// v2: cada fila lleva extractor_sha256 y la sesión admite notas humanas.
const researchCaptureProtocolVersion = 'navi_research_capture_v2';
const researchTargetNames = <String>[
  'object_relevance',
  'object_urgency',
  'environment_relevance',
  'environment_urgency',
  'navigation_relevance',
  'navigation_urgency',
];
const researchTargetValues = <double>[0, .25, .5, .75, 1];
const researchTargetLabels = <String>[
  'ninguna',
  'baja',
  'media',
  'alta',
  'crítica',
];

void validateResearchId(String value) {
  if (!RegExp(r'^[a-zA-Z0-9_-]{1,96}$').hasMatch(value)) {
    throw ArgumentError(
      'Identificador anónimo inválido: usa letras, números, _ o - (1–96).',
    );
  }
}

enum AnnotationStatus { pending, excluded, finalised }

/// Cómo nació un segmento: propuesto por la app y aceptado tal cual, propuesto
/// y movido o fusionado por la persona, o escrito a mano. Solo metadata: no es
/// target ni entrada del modelo. Los segmentos anteriores no lo tienen (null).
enum SegmentOrigin { proposedAccepted, proposedEdited, manual }

const segmentOriginNames = ['proposed_accepted', 'proposed_edited', 'manual'];

const annotationStatusNames = ['PENDING', 'EXCLUDED', 'FINAL'];

class ResearchSegment {
  ResearchSegment({
    required this.segmentId,
    required this.sessionId,
    required this.scenarioId,
    required this.startUs,
    required this.endUs,
    required this.firstRecordId,
    required this.lastRecordId,
    required this.recordCount,
    required this.captureSha256,
    this.origin,
  }) {
    for (final id in [segmentId, sessionId, scenarioId]) {
      validateResearchId(id);
    }
    if (startUs < 0 ||
        endUs <= startUs ||
        recordCount < 1 ||
        firstRecordId.isEmpty ||
        lastRecordId.isEmpty ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(captureSha256)) {
      throw ArgumentError('Segmento temporal inválido.');
    }
  }
  final String segmentId,
      sessionId,
      scenarioId,
      firstRecordId,
      lastRecordId,
      captureSha256;
  final int startUs, endUs, recordCount;
  final SegmentOrigin? origin;
  bool contains(int decisionUs) => startUs <= decisionUs && decisionUs < endUs;
  bool overlaps(ResearchSegment other) =>
      sessionId == other.sessionId &&
      startUs < other.endUs &&
      other.startUs < endUs;
  Map<String, Object?> toJson() => {
    'segment_id': segmentId,
    'session_id': sessionId,
    'scenario_id': scenarioId,
    'start_monotonic_us': startUs,
    'end_monotonic_us_exclusive': endUs,
    'first_record_id': firstRecordId,
    'last_record_id': lastRecordId,
    'record_count': recordCount,
    'capture_sha256': captureSha256,
    if (origin case final o?) 'segment_origin': segmentOriginNames[o.index],
  };
  factory ResearchSegment.fromJson(Map<String, dynamic> j) => ResearchSegment(
    segmentId: j['segment_id'] as String,
    sessionId: j['session_id'] as String,
    scenarioId: j['scenario_id'] as String,
    startUs: j['start_monotonic_us'] as int,
    endUs: j['end_monotonic_us_exclusive'] as int,
    firstRecordId: j['first_record_id'] as String,
    lastRecordId: j['last_record_id'] as String,
    recordCount: j['record_count'] as int,
    captureSha256: j['capture_sha256'] as String,
    origin: switch (j['segment_origin']) {
      null => null,
      final String name when segmentOriginNames.contains(name) =>
        SegmentOrigin.values[segmentOriginNames.indexOf(name)],
      _ => throw const FormatException('segment_origin desconocido.'),
    },
  );
}

class ResearchAnnotation {
  ResearchAnnotation({
    required this.annotationId,
    required this.segment,
    required this.annotatorId,
    required this.status,
    required Map<String, double?> targets,
    required this.createdUtc,
    required this.evidenceConsulted,
    this.reasonCode,
    this.supersedesId,
    this.protocolVersion = annotationProtocolVersion,
  }) : targets = Map.unmodifiable(targets) {
    validateResearchId(annotationId);
    validateResearchId(annotatorId);
    if (supersedesId != null) validateResearchId(supersedesId!);
    if ((protocolVersion == annotationProtocolVersion) !=
        (evidenceConsulted != null)) {
      throw ArgumentError(
        'evidence_consulted: obligatorio en v2, inexistente en v1.',
      );
    }
    if ((protocolVersion != annotationProtocolVersion &&
            protocolVersion != legacyAnnotationProtocolVersion) ||
        !createdUtc.isUtc ||
        targets.length != 6 ||
        !researchTargetNames.every(targets.containsKey) ||
        targets.values.any(
          (v) =>
              v != null && (!v.isFinite || !researchTargetValues.contains(v)),
        )) {
      throw ArgumentError(
        'Targets/protocolo inválidos: solo 0, .25, .50, .75, 1.',
      );
    }
    if (status == AnnotationStatus.finalised) {
      if (targets.values.any((v) => v == null) || reasonCode != null) {
        throw ArgumentError(
          'FINAL requiere seis selecciones humanas y ningún motivo de exclusión.',
        );
      }
    } else {
      if (reasonCode == null) {
        throw ArgumentError('PENDING/EXCLUDED requiere motivo.');
      }
      validateResearchId(reasonCode!);
    }
  }
  final String annotationId, annotatorId, protocolVersion;
  final ResearchSegment segment;
  final AnnotationStatus status;
  final Map<String, double?> targets;
  final DateTime createdUtc;
  final String? reasonCode, supersedesId;

  /// Si quien anota abrió la evidencia antes de guardar esta revisión
  /// (null solo en anotaciones v1, que no lo registraban).
  final bool? evidenceConsulted;
  bool get eligibleForTraining => status == AnnotationStatus.finalised;
  Map<String, Object?> toJson() => {
    'annotation_id': annotationId,
    ...segment.toJson(),
    'annotator_id': annotatorId,
    'protocol_version': protocolVersion,
    'status': annotationStatusNames[status.index],
    'reason_code': reasonCode,
    'created_utc': createdUtc.toIso8601String(),
    'supersedes_annotation_id': supersedesId,
    'targets': targets,
    if (protocolVersion == annotationProtocolVersion)
      'evidence_consulted': evidenceConsulted,
  };
  factory ResearchAnnotation.fromJson(Map<String, dynamic> j) {
    final status = annotationStatusNames.indexOf(j['status'] as String);
    if (status < 0) throw const FormatException('Estado desconocido.');
    final raw = Map<String, dynamic>.from(j['targets'] as Map);
    final result = ResearchAnnotation(
      annotationId: j['annotation_id'] as String,
      segment: ResearchSegment.fromJson(j),
      annotatorId: j['annotator_id'] as String,
      protocolVersion: j['protocol_version'] as String,
      status: AnnotationStatus.values[status],
      targets: raw.map(
        (k, v) => MapEntry(k, v == null ? null : (v as num).toDouble()),
      ),
      createdUtc: DateTime.parse(j['created_utc'] as String),
      reasonCode: j['reason_code'] as String?,
      supersedesId: j['supersedes_annotation_id'] as String?,
      evidenceConsulted: j['evidence_consulted'] as bool?,
    );
    if (j.length != result.toJson().length ||
        !result.toJson().keys.every(j.containsKey)) {
      throw const FormatException(
        'Campos desconocidos/faltantes de anotación.',
      );
    }
    return result;
  }
}
