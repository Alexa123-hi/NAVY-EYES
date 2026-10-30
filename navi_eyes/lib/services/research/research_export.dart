import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../fusion/fusion_record.dart';
import '../fusion/fusion_schema.dart';
import 'research_adjudication.dart';
import 'research_annotation.dart';
import 'research_note.dart';
import 'research_store.dart';

/// Exportación de una sesión sellada de Research Mode: una copia DERIVADA,
/// seudonimizada y sin tiempos absolutos, con un manifest que fija el SHA-256
/// de cada archivo. Los archivos originales sellados no se tocan.
///
/// Solo contiene lo necesario para reconstruir el dataset (filas de 308
/// entradas, segmentos, anotaciones y adjudicaciones). Las notas del
/// observador solo se incluyen si se pide, en una capa de auditoría aparte.
/// El formato lo verifica `tool/navi_dataset` (y [verifyResearchExport]).
const researchExportFormat = 'navi_research_export_v1';
const researchExporterName = 'navi_eyes.research_exporter';
// 1.1.0: segment_origin, events.jsonl y app_build_id (sin cambiar el formato
// de los archivos existentes: solo campos y un archivo nuevos).
const researchExporterVersion = '1.1.0';
const researchExportManifestFile = 'export_manifest.json';
const researchExportManifestHashFile = 'export_manifest.sha256';

/// Qué se quita, se seudonimiza o se pasa a tiempo relativo (también va en
/// el manifest de cada exportación).
const researchExportPrivacy = <String, Object>{
  'removed': [
    'session.created_utc',
    'capture.timestamp_utc',
    'capture.frame_id',
    'capture.source_metadata[].timing (incl. provider_timestamp_utc)',
    'capture.source_metadata[].attempt_timing',
    'capture.reference_object_metadata.detection_key',
    'capture.schema/provenance per row (moved to the manifest)',
    'annotations.created_utc',
    'annotations.embedded segment bounds',
    'adjudications.created_utc',
    'adjudications.embedded segment bounds',
    'notes.created_utc',
    'events: only relative time, label and source (no audio, image or location)',
    'hazard_trace.jsonl and hazard_closure.json (not needed)',
  ],
  'pseudonymized': [
    'session_id -> session_pseudonym',
    'record_id -> rNNNNNN (capture order)',
    'segment_id -> segment pseudonym',
    'annotator_id / adjudicator_id / note author -> person pseudonym',
  ],
  'relative_time': [
    'decision_monotonic_us -> decision_relative_us',
    'segment start/end -> start_relative_us/end_relative_us_exclusive',
    'note at_monotonic_us -> at_relative_us',
    'closure started/stopped -> session_duration_us',
  ],
};

/// JSON canónico: claves ordenadas en todos los niveles y separadores
/// compactos (la misma regla del manifest de features).
String canonicalJson(Object? value) {
  Object? sorted(Object? v) => switch (v) {
    final Map map => {
      for (final key in map.keys.map((k) => '$k').toList()..sort())
        key: sorted(map[key]),
    },
    final List list => [for (final item in list) sorted(item)],
    _ => v,
  };
  return jsonEncode(sorted(value));
}

String sha256Hex(List<int> bytes) => sha256.convert(bytes).toString();

String _pseudonym(String prefix, String namespace, String value, int length) =>
    '$prefix${sha256Hex(utf8.encode('$namespace:$value')).substring(0, length)}';

/// Determinista: exportar dos veces la misma sesión da el mismo seudónimo,
/// así un duplicado se detecta al construir el dataset.
String sessionPseudonym(String sessionId) =>
    _pseudonym('S', 'navi_session_pseudonym_v1', sessionId, 16);

/// Mismo espacio para anotadores y adjudicadores: así se detecta, en el
/// dataset, que alguien adjudicó un segmento que también anotó.
String personPseudonym(String id) =>
    _pseudonym('P', 'navi_person_pseudonym_v1', id, 12);

String segmentPseudonym(String sessionId, String segmentId) =>
    _pseudonym('G', 'navi_segment_pseudonym_v1', '$sessionId:$segmentId', 12);

class ResearchExportResult {
  const ResearchExportResult(
    this.directory,
    this.manifest,
    this.manifestSha256,
  );
  final Directory directory;
  final Map<String, Object?> manifest;
  final String manifestSha256;
}

/// Resultado de exportar en lote, por `scenario_id`.
class ResearchBatchExport {
  final exported = <String>[];
  final alreadyExported = <String>[];

  /// Exportadas antes de terminar de anotar: la copia no tiene todo.
  final outdated = <String>[];
  final notSealed = <String>[];
  final failed = <String>[];
}

class ResearchExporter {
  ResearchExporter(this.store, this.exportsRoot);
  final ResearchStore store;

  /// Fuera de la raíz de sesiones (allí cada carpeta es una sesión).
  final Directory exportsRoot;

  /// La carpeta de exportaciones junto al almacenamiento privado de sesiones
  /// (Android: `noBackupFilesDir/fusion_exports`).
  static Directory besideStore(ResearchStore store) =>
      Directory('${store.root.parent.path}/fusion_exports');

  /// Exporta una sesión v2 cerrada y verificada. Falla (sin escribir nada
  /// definitivo) si la sesión es de otro protocolo, no está sellada, su hash
  /// no coincide, no tiene filas, mezcla procedencias o algún archivo de
  /// anotación no corresponde a la captura. No sobrescribe exportaciones.
  Future<ResearchExportResult> export(
    String sessionId, {
    bool includeNotes = false,
  }) async {
    final (capture, records) = await store.verifiedCapture(sessionId);
    if (records.isEmpty) {
      throw StateError('La captura no tiene registros: nada que exportar.');
    }
    final first = records.first;
    for (final r in records) {
      if (r.extractorSha256 != first.extractorSha256 ||
          r.collectionProtocolVersion != researchCaptureProtocolVersion ||
          canonicalJson(r.modelVersions) !=
              canonicalJson(first.modelVersions)) {
        throw StateError('La sesión mezcla versiones de extractor o modelos.');
      }
    }
    final window = capture.window;
    final closure = Map<String, Object?>.from(
      jsonDecode(
            await File(
              '${store.sessionDirectory(sessionId).path}/closure.json',
            ).readAsString(),
          )
          as Map,
    );
    final conditions = await store.captureConditions(sessionId);
    final events = await store.events(sessionId);
    final pseudo = sessionPseudonym(sessionId);
    final recordIds = <String, String>{
      for (var i = 0; i < records.length; i++)
        records[i].recordId: 'r${(i + 1).toString().padLeft(6, '0')}',
    };

    final segments = await store.segments(sessionId);
    final segmentJson = <String, String>{};
    final segmentLines = <String>[];
    for (final s in segments) {
      final selected = records
          .where((r) => s.startUs <= r.decisionUs && r.decisionUs < s.endUs)
          .toList();
      if (s.sessionId != sessionId ||
          s.captureSha256 != capture.sha256 ||
          s.startUs < window.startedUs ||
          s.endUs > window.exclusiveEndUs ||
          selected.length != s.recordCount ||
          selected.isEmpty ||
          selected.first.recordId != s.firstRecordId ||
          selected.last.recordId != s.lastRecordId) {
        throw StateError(
          'El segmento ${s.segmentId} no coincide con la captura.',
        );
      }
      segmentJson[s.segmentId] = jsonEncode(s.toJson());
      segmentLines.add(
        canonicalJson({
          'segment_id': segmentPseudonym(sessionId, s.segmentId),
          'start_relative_us': window.toRelative(s.startUs),
          'end_relative_us_exclusive': s.endUs - window.startedUs,
          'first_record_id': recordIds[s.firstRecordId],
          'last_record_id': recordIds[s.lastRecordId],
          'record_count': s.recordCount,
          // Metadata: propuesto/aceptado, propuesto/editado o manual (null en
          // segmentos anteriores a la Fase 2).
          'segment_origin': s.origin == null
              ? null
              : segmentOriginNames[s.origin!.index],
        }),
      );
    }

    void checkSegment(ResearchSegment s, String what) {
      if (segmentJson[s.segmentId] != jsonEncode(s.toJson()) ||
          s.captureSha256 != capture.sha256) {
        throw StateError('$what no corresponde a un segmento de esta captura.');
      }
    }

    final annotations = [...await store.annotations(sessionId)]
      ..sort(
        (a, b) => a.createdUtc != b.createdUtc
            ? a.createdUtc.compareTo(b.createdUtc)
            : a.annotationId.compareTo(b.annotationId),
      );
    final annotationLines = [
      for (final a in annotations)
        () {
          checkSegment(a.segment, 'La anotación ${a.annotationId}');
          return canonicalJson({
            'annotation_id': a.annotationId,
            'segment_id': segmentPseudonym(sessionId, a.segment.segmentId),
            'annotator': personPseudonym(a.annotatorId),
            // Auditoría; null = anotación v1, que no lo registraba.
            'evidence_consulted': a.evidenceConsulted,
            'protocol_version': a.protocolVersion,
            'status': annotationStatusNames[a.status.index],
            'reason_code': a.reasonCode,
            'supersedes_annotation_id': a.supersedesId,
            'targets': a.targets,
          });
        }(),
    ];
    // Orden estable (fecha y luego id): no depende de cómo liste el disco.
    final adjudications = [...await store.adjudications(sessionId)]
      ..sort(
        (a, b) => a.createdUtc != b.createdUtc
            ? a.createdUtc.compareTo(b.createdUtc)
            : a.adjudicationId.compareTo(b.adjudicationId),
      );
    final adjudicationLines = [
      for (final a in adjudications)
        () {
          checkSegment(a.segment, 'La adjudicación ${a.adjudicationId}');
          return canonicalJson({
            'adjudication_id': a.adjudicationId,
            'segment_id': segmentPseudonym(sessionId, a.segment.segmentId),
            'adjudicator': personPseudonym(a.adjudicatorId),
            'adjudicator_role': adjudicatorRoleNames[a.adjudicatorRole.index],
            'protocol_version': a.protocolVersion,
            'status': adjudicationStatusNames[a.status.index],
            'reason_code': a.reasonCode,
            'reviewed_annotation_ids': a.reviewedAnnotationIds,
            'supersedes_adjudication_id': a.supersedesId,
            'targets': a.targets,
          });
        }(),
    ];
    final notes = [
      for (final n in currentNotes(await store.notes(sessionId)))
        if (n.atUs >= window.startedUs && n.atUs <= window.stoppedUs) n,
    ];

    final files = <String, String>{
      'session.json': canonicalJson({
        'session_pseudonym': pseudo,
        'scenario_id': capture.session.scenarioId,
        'device_group_label': capture.session.leakageGroupId,
        'capture_protocol_version': researchCaptureProtocolVersion,
        'schema_id': fusionSchemaId,
        'schema_version': fusionSchemaVersion,
        'feature_manifest_hash': fusionManifestSha256,
      }),
      'closure.json': canonicalJson({
        'session_duration_us': window.durationUs,
        'written': closure['written'],
        'dropped': closure['dropped'],
        'failed': closure['failed'],
        'stop_reason': closure['stop_reason'],
        'healthy': closure['healthy'],
        'source_capture_sha256': capture.sha256,
        // De capture_conditions.json: false desde la Fase 2; null antes.
        'traffic_light_field_recorder_active_at_start':
            conditions?['traffic_light_field_recorder_active_at_start'],
        'app_build_id': conditions?['app_build_id'],
      }),
      'capture.jsonl': [
        for (final r in records)
          canonicalJson(
            _exportRecord(r, recordIds[r.recordId]!, window.startedUs),
          ),
      ].join('\n'),
      'segments.jsonl': segmentLines.join('\n'),
      'annotations.jsonl': annotationLines.join('\n'),
      'adjudications.jsonl': adjudicationLines.join('\n'),
      'events.jsonl': [
        for (final e in events)
          canonicalJson({
            'at_relative_us': e.atRelativeUs,
            'label': e.label.wire,
            'source': e.source.wire,
          }),
      ].join('\n'),
      if (includeNotes)
        'audit/notes.jsonl': [
          for (final n in notes)
            canonicalJson({
              'note_id': n.noteId,
              'at_relative_us': window.toRelative(n.atUs),
              'origin': n.origin.name,
              'author': personPseudonym(n.authorId),
              'text': n.text,
            }),
        ].join('\n'),
    };
    // Cada archivo termina en salto de línea si tiene contenido.
    final bytes = {
      for (final e in files.entries)
        e.key: utf8.encode(e.value.isEmpty ? '' : '${e.value}\n'),
    };
    final manifest = <String, Object?>{
      'export_format': researchExportFormat,
      'exporter': {
        'name': researchExporterName,
        'version': researchExporterVersion,
      },
      'session_pseudonym': pseudo,
      'scenario_id': capture.session.scenarioId,
      'capture_protocol_version': researchCaptureProtocolVersion,
      'schema_id': fusionSchemaId,
      'schema_version': fusionSchemaVersion,
      'feature_manifest_hash': fusionManifestSha256,
      'extractor_version': fusionExtractorVersion,
      'extractor_sha256': first.extractorSha256,
      'model_versions': first.modelVersions,
      'annotation_protocol_version': annotationProtocolVersion,
      'adjudication_protocol_version': adjudicationProtocolVersion,
      'note_protocol_version': includeNotes
          ? researchNoteProtocolVersion
          : null,
      'source_capture_sha256': capture.sha256,
      'session_duration_us': window.durationUs,
      'counts': {
        'records': records.length,
        'segments': segments.length,
        'annotations': annotations.length,
        'events': events.length,
        'adjudications': adjudications.length,
        'notes_available': notes.length,
        'notes_exported': includeNotes ? notes.length : 0,
      },
      'privacy': {...researchExportPrivacy, 'notes_included': includeNotes},
      'files': {for (final e in bytes.entries) e.key: sha256Hex(e.value)},
    };
    final manifestBytes = utf8.encode('${canonicalJson(manifest)}\n');
    final manifestHash = sha256Hex(manifestBytes);

    await exportsRoot.create(recursive: true);
    final target = Directory('${exportsRoot.path}/$pseudo');
    if (await target.exists()) {
      throw StateError('Esta sesión ya está exportada ($pseudo).');
    }
    final partial = Directory('${exportsRoot.path}/$pseudo.partial');
    if (await partial.exists()) await partial.delete(recursive: true);
    await partial.create();
    for (final e in bytes.entries) {
      final file = File('${partial.path}/${e.key}');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(e.value, flush: true);
    }
    await File(
      '${partial.path}/$researchExportManifestFile',
    ).writeAsBytes(manifestBytes, flush: true);
    await File(
      '${partial.path}/$researchExportManifestHashFile',
    ).writeAsString('$manifestHash\n', flush: true);
    final done = await partial.rename(target.path);
    await verifyResearchExport(done);
    return ResearchExportResult(done, manifest, manifestHash);
  }

  /// Exporta las sesiones selladas que aún no tienen exportación. Nunca
  /// sobrescribe: si una ya exportada tiene más trabajo (se anotó después),
  /// solo la informa en [ResearchBatchExport.outdated].
  Future<ResearchBatchExport> exportAllSealed() async {
    final result = ResearchBatchExport();
    for (final session in await store.sessions()) {
      final id = session.sessionId;
      final done = File(
        '${exportsRoot.path}/${sessionPseudonym(id)}/$researchExportManifestFile',
      );
      if (!await store.isSealed(id)) {
        result.notSealed.add(session.scenarioId);
      } else if (await done.exists()) {
        final outdated = await _outdated(id, done);
        (outdated ? result.outdated : result.alreadyExported).add(
          session.scenarioId,
        );
      } else {
        try {
          await export(id);
          result.exported.add(session.scenarioId);
        } catch (_) {
          result.failed.add(session.scenarioId);
        }
      }
    }
    return result;
  }

  Future<bool> _outdated(String id, File manifest) async {
    final declared =
        (jsonDecode(await manifest.readAsString()) as Map)['counts'] as Map;
    return declared['segments'] != (await store.segments(id)).length ||
        declared['annotations'] != (await store.annotations(id)).length ||
        declared['adjudications'] != (await store.adjudications(id)).length;
  }

  static Map<String, Object?> _exportRecord(
    FusionRecord r,
    String recordId,
    int startedUs,
  ) {
    final v = r.vector;
    return {
      'record_id': recordId,
      'decision_relative_us': r.decisionUs - startedUs,
      'features': v.features,
      'availability_masks': v.masks,
      'component_status_masks': v.states,
      'source_status': [
        for (final m in v.metadata)
          {
            'source': m['source'],
            'status': m['status'],
            'reason_code': m['reason_code'],
            'scheduler_skip_reason': m['scheduler_skip_reason'],
            'age_us': m['age_us'],
            if (m.containsKey('saturated_groups'))
              'saturated_groups': m['saturated_groups'],
          },
      ],
      'reference_object': v.reference == null
          ? null
          : {
              'coco_id': v.reference!['coco_id'],
              'label': v.reference!['label'],
            },
    };
  }
}

/// Verifica una exportación: el hash del manifest, el hash de cada archivo y
/// que no haya archivos que el manifest no declare. Lanza
/// [FormatException] con el motivo.
Future<Map<String, Object?>> verifyResearchExport(Directory dir) async {
  final manifestFile = File('${dir.path}/$researchExportManifestFile');
  final hashFile = File('${dir.path}/$researchExportManifestHashFile');
  if (!await manifestFile.exists() || !await hashFile.exists()) {
    throw const FormatException('Falta el manifest de exportación.');
  }
  final manifestBytes = await manifestFile.readAsBytes();
  if ((await hashFile.readAsString()).trim() != sha256Hex(manifestBytes)) {
    throw const FormatException('El manifest de exportación fue modificado.');
  }
  final manifest = Map<String, Object?>.from(
    jsonDecode(utf8.decode(manifestBytes)) as Map,
  );
  if (manifest['export_format'] != researchExportFormat) {
    throw const FormatException('Formato de exportación desconocido.');
  }
  final declared = Map<String, Object?>.from(manifest['files'] as Map);
  final present = <String>{};
  await for (final f in dir.list(recursive: true, followLinks: false)) {
    if (f is File) {
      present.add(
        f.path
            .substring(dir.path.length + 1)
            .replaceAll(Platform.pathSeparator, '/'),
      );
    }
  }
  present.removeAll({
    researchExportManifestFile,
    researchExportManifestHashFile,
  });
  if (present.difference(declared.keys.toSet()).isNotEmpty) {
    throw const FormatException('Hay archivos no declarados en el manifest.');
  }
  for (final e in declared.entries) {
    final file = File('${dir.path}/${e.key}');
    if (!await file.exists() ||
        sha256Hex(await file.readAsBytes()) != e.value) {
      throw FormatException('SHA-256 discordante: ${e.key}.');
    }
  }
  return manifest;
}
