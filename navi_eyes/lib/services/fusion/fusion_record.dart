import 'dart:convert';

import 'fusion_feature_extractor.dart';
import 'fusion_schema.dart';
import 'fusion_timeline.dart';
import '../detection/object_detection_service.dart' show yoloCocoLabels;

/// Only derived numeric features and restricted provenance are serialized.
/// Labels deliberately remain null until a separate annotation workflow exists.
class FusionRecord {
  FusionRecord({
    required this.recordId,
    required this.scenarioId,
    required this.sessionId,
    required this.leakageGroupId,
    required this.timestampUtc,
    required this.decisionUs,
    required this.vector,
    required Map<String, String> modelVersions,
    required this.collectionProtocolVersion,
    required this.extractorSha256,
    this.frameId,
  }) : modelVersions = Map.unmodifiable(modelVersions) {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(extractorSha256)) {
      throw ArgumentError('Extractor SHA-256 fingerprint required');
    }
    for (final id in [
      recordId,
      scenarioId,
      sessionId,
      leakageGroupId,
      collectionProtocolVersion,
    ]) {
      if (!RegExp(r'^[a-zA-Z0-9_.:-]{1,128}$').hasMatch(id)) {
        throw ArgumentError('Non-empty pseudonymous identifier required');
      }
    }
    if (decisionUs < 0 ||
        !timestampUtc.isUtc ||
        vector.simulated ||
        (frameId != null &&
            !RegExp(
              '^${RegExp.escape(sessionId)}:[0-9]+:[0-9]+\$',
            ).hasMatch(frameId!))) {
      throw ArgumentError('Invalid timestamp/frame or simulated route');
    }
    if (modelVersions.length != 5 ||
        ![
          'yolo',
          'color',
          'depth',
          'segmentation',
          'navigation',
        ].every(modelVersions.containsKey) ||
        modelVersions.values.any(
          (v) => !RegExp(r'^[a-zA-Z0-9_.:-]{1,128}$').hasMatch(v),
        )) {
      throw ArgumentError(
        'Five component/config version fingerprints required',
      );
    }
    // Revalidate immutable metadata before allowing it onto disk.
    _validateMetadata(vector);
    final reference = vector.reference;
    if (reference != null &&
        (reference.keys.toSet().difference({
              'coco_id',
              'label',
              'detection_key',
            }).isNotEmpty ||
            reference.length != 3 ||
            reference['coco_id'] is! int ||
            reference['label'] is! String ||
            reference['detection_key'] is! String)) {
      throw ArgumentError('Invalid reference metadata');
    }
    if (reference != null) {
      final id = reference['coco_id'] as int;
      if (id < 0 ||
          id >= 80 ||
          yoloCocoLabels[id] != reference['label'] ||
          !RegExp(
            '^${RegExp.escape(sessionId)}:[0-9]+:[0-9]+:[0-9]+:[0-9.eE+,\\-]+\$',
          ).hasMatch(reference['detection_key'] as String)) {
        throw ArgumentError('Invalid reference class/key');
      }
    }
  }
  final String recordId;
  final String scenarioId;
  final String sessionId;
  final String leakageGroupId;
  final DateTime timestampUtc;
  final int decisionUs;
  final String? frameId;
  final FusionVector vector;
  final Map<String, String> modelVersions;
  final String collectionProtocolVersion;

  /// Huella SHA-256 del código que produjo las 308 entradas (extractor,
  /// esquema, estados y filtro de clases; ver research_provenance.dart). La
  /// versión es la etiqueta humana; esta huella es la identidad exacta.
  final String extractorSha256;

  Map<String, Object?> toJson() => {
    'schema_id': fusionSchemaId,
    'schema_version': fusionSchemaVersion,
    'feature_manifest_hash': fusionManifestSha256,
    'extractor_version': fusionExtractorVersion,
    'extractor_sha256': extractorSha256,
    'record_id': recordId,
    'scenario_id': scenarioId,
    'session_id': sessionId,
    'leakage_group_id': leakageGroupId,
    'timestamp_utc': timestampUtc.toIso8601String(),
    'decision_monotonic_us': decisionUs,
    'frame_id': frameId,
    'features': vector.features,
    'availability_masks': vector.masks,
    'component_status_masks': vector.states,
    'source_metadata': vector.metadata,
    'reference_object_metadata': vector.reference,
    'model_versions': modelVersions,
    'collection_protocol_version': collectionProtocolVersion,
    'target_schema_version': 'relevance_urgency_v1-draft',
    'target_relevance': null,
    'target_communication_urgency': null,
    'target_masks': [0, 0, 0, 0, 0, 0],
    'annotation_metadata': null,
  };
  String toJsonLine() => '${jsonEncode(toJson())}\n';

  factory FusionRecord.fromJsonLine(String line) {
    final j = Map<String, dynamic>.from(jsonDecode(line) as Map);
    if (j['schema_id'] != fusionSchemaId ||
        j['schema_version'] != fusionSchemaVersion ||
        j['feature_manifest_hash'] != fusionManifestSha256 ||
        j['extractor_version'] != fusionExtractorVersion) {
      throw const FormatException(
        'Incompatible fusion schema/manifest/extractor',
      );
    }
    if (j['target_schema_version'] != 'relevance_urgency_v1-draft' ||
        j['target_relevance'] != null ||
        j['target_communication_urgency'] != null ||
        j['annotation_metadata'] != null ||
        jsonEncode(j['target_masks']) != '[0,0,0,0,0,0]') {
      throw const FormatException(
        'Capture format does not accept generated/annotated targets',
      );
    }
    final vector = FusionVector(
      features: (j['features'] as List)
          .map((v) => (v as num).toDouble())
          .toList(),
      masks: List<int>.from(j['availability_masks'] as List),
      states: List<int>.from(j['component_status_masks'] as List),
      metadata: (j['source_metadata'] as List)
          .map((v) => Map<String, Object?>.from(v as Map))
          .toList(),
      reference: j['reference_object_metadata'] == null
          ? null
          : Map<String, Object?>.from(j['reference_object_metadata'] as Map),
    );
    final record = FusionRecord(
      recordId: j['record_id'] as String,
      scenarioId: j['scenario_id'] as String,
      sessionId: j['session_id'] as String,
      leakageGroupId: j['leakage_group_id'] as String,
      timestampUtc: DateTime.parse(j['timestamp_utc'] as String),
      decisionUs: j['decision_monotonic_us'] as int,
      frameId: j['frame_id'] as String?,
      vector: vector,
      modelVersions: Map<String, String>.from(j['model_versions'] as Map),
      collectionProtocolVersion: j['collection_protocol_version'] as String,
      extractorSha256: j['extractor_sha256'] as String,
    );
    final keys = record.toJson().keys.toSet();
    if (j.keys.toSet().difference(keys).isNotEmpty ||
        keys.difference(j.keys.toSet()).isNotEmpty) {
      throw const FormatException('Unknown/missing record fields');
    }
    return record;
  }
}

void _validateMetadata(FusionVector vector) {
  final sources = vector.metadata;
  const fields = {
    'source',
    'status',
    'reason_code',
    'scheduler_skip_reason',
    'timing',
    'attempt_timing',
    'age_us',
    'saturated_groups',
  };
  const timingFields = {
    'session_id',
    'generation',
    'source_frame_id',
    'received_monotonic_us',
    'capture_monotonic_us',
    'evidence_monotonic_us',
    'analysis_started_us',
    'analysis_completed_us',
    'available_at_us',
    'provider_timestamp_utc',
    'time_basis',
  };
  for (var c = 0; c < sources.length; c++) {
    final source = sources[c];
    final requiredFields = fields.difference({'saturated_groups'});
    if (source.keys.any((key) => !fields.contains(key)) ||
        !requiredFields.every(source.containsKey) ||
        source['source'] != FusionSource.values[c].name ||
        source['status'] !=
            fusionStatusNames[vector.states
                .sublist(c * 7, c * 7 + 7)
                .indexOf(1)]) {
      throw ArgumentError('Unapproved provenance field');
    }
    for (final key in ['reason_code', 'scheduler_skip_reason']) {
      final value = source[key];
      if (value != null &&
          (value is! String ||
              !RegExp(r'^[a-zA-Z0-9_.:-]{1,128}$').hasMatch(value))) {
        throw ArgumentError('Invalid provenance reason');
      }
    }
    final age = source['age_us'];
    if (age != null && (age is! int || age < 0)) {
      throw ArgumentError('Invalid age');
    }
    final saturated = source['saturated_groups'];
    if (saturated != null &&
        (saturated is! List ||
            saturated.length > 9 ||
            saturated.any((v) => v is! int || v < 0 || v > 8))) {
      throw ArgumentError('Invalid saturation flags');
    }
    for (final key in ['timing', 'attempt_timing']) {
      final timing = source[key];
      if (timing != null &&
          (timing is! Map ||
              timing.keys.any((key) => !timingFields.contains(key)))) {
        throw ArgumentError('Unapproved timing field');
      }
      if (timing is Map) {
        if (timing.length != timingFields.length) {
          throw ArgumentError('Missing timing fields');
        }
        for (final key in [
          'generation',
          'analysis_started_us',
          'analysis_completed_us',
          'available_at_us',
        ]) {
          if (timing[key] is! int || (timing[key] as int) < 0) {
            throw ArgumentError('Invalid timing');
          }
        }
        for (final key in [
          'received_monotonic_us',
          'capture_monotonic_us',
          'evidence_monotonic_us',
        ]) {
          if (timing[key] != null &&
              (timing[key] is! int || (timing[key] as int) < 0)) {
            throw ArgumentError('Invalid optional timing');
          }
        }
        for (final key in ['session_id', 'time_basis']) {
          if (timing[key] is! String ||
              !RegExp(
                r'^[a-zA-Z0-9_.:-]{1,128}$',
              ).hasMatch(timing[key] as String)) {
            throw ArgumentError('Invalid timing identifier');
          }
        }
        if (timing['source_frame_id'] != null &&
            (timing['source_frame_id'] is! String ||
                !RegExp(
                  r'^[a-zA-Z0-9_.:-]{1,180}$',
                ).hasMatch(timing['source_frame_id'] as String))) {
          throw ArgumentError('Invalid source frame');
        }
        if (timing['provider_timestamp_utc'] != null &&
            (timing['provider_timestamp_utc'] is! String ||
                DateTime.tryParse(
                      timing['provider_timestamp_utc'] as String,
                    )?.isUtc !=
                    true)) {
          throw ArgumentError('Invalid provider timestamp');
        }
      }
    }
  }
}
