import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import '../fusion/fusion_record.dart';
import '../fusion/fusion_schema.dart';
import '../hazard/hazard_trace.dart';
import 'research_annotation.dart';

class ResearchSession {
  ResearchSession({
    required this.sessionId,
    required this.scenarioId,
    required this.leakageGroupId,
    required this.createdUtc,
  }) {
    for (final id in [sessionId, scenarioId, leakageGroupId]) {
      validateResearchId(id);
    }
    if (!createdUtc.isUtc) throw ArgumentError('UTC requerido.');
  }
  final String sessionId, scenarioId, leakageGroupId;
  final DateTime createdUtc;
  Map<String, Object?> toJson() => {
    'session_id': sessionId,
    'scenario_id': scenarioId,
    'leakage_group_id': leakageGroupId,
    'created_utc': createdUtc.toIso8601String(),
    'schema_id': fusionSchemaId,
    'schema_version': fusionSchemaVersion,
    'feature_manifest_hash': fusionManifestSha256,
    'capture_protocol_version': researchCaptureProtocolVersion,
  };
  factory ResearchSession.fromJson(Map<String, dynamic> j) {
    if (j['schema_id'] != fusionSchemaId ||
        j['schema_version'] != fusionSchemaVersion ||
        j['feature_manifest_hash'] != fusionManifestSha256 ||
        j['capture_protocol_version'] != researchCaptureProtocolVersion) {
      throw const FormatException('Sesión incompatible.');
    }
    return ResearchSession(
      sessionId: j['session_id'] as String,
      scenarioId: j['scenario_id'] as String,
      leakageGroupId: j['leakage_group_id'] as String,
      createdUtc: DateTime.parse(j['created_utc'] as String),
    );
  }
}

class ResearchRecordRef {
  const ResearchRecordRef(this.id, this.us);
  final String id;
  final int us;
}

class ResearchCaptureIndex {
  ResearchCaptureIndex(
    this.session,
    this.records,
    this.sha256,
    this.startedUs,
    this.stoppedUs,
  );
  final ResearchSession session;
  final List<ResearchRecordRef> records;
  final String sha256;
  final int startedUs, stoppedUs;
}

/// Only app-private storage. No export, network, overwrite or raw-file rewrite API.
class ResearchStore {
  ResearchStore(this.root);
  final Directory root;
  bool _sidecarBusy = false;
  Future<T> _sidecar<T>(Future<T> Function() action) async {
    if (_sidecarBusy) {
      throw StateError('Otra escritura de anotación/segmento está activa.');
    }
    _sidecarBusy = true;
    try {
      return await action();
    } finally {
      _sidecarBusy = false;
    }
  }

  static Future<ResearchStore> privateAndroid() async {
    final path = await const MethodChannel(
      'navi_eyes/research_storage',
    ).invokeMethod<String>('privateDirectory');
    if (path == null || path.isEmpty) {
      throw StateError('Almacenamiento privado no disponible.');
    }
    return ResearchStore(Directory(path));
  }

  Directory sessionDirectory(String id) {
    validateResearchId(id);
    return Directory('${root.path}/$id');
  }

  String capturePath(String id) => '${sessionDirectory(id).path}/capture.jsonl';

  /// Registro F4 independiente de `capture.jsonl` (ver `hazard_trace.dart`).
  String hazardTracePath(String id) =>
      '${sessionDirectory(id).path}/hazard_trace.jsonl';
  String hazardClosurePath(String id) =>
      '${sessionDirectory(id).path}/hazard_closure.json';

  /// Cierra el registro F4 con su propio SHA-256. No toca `closure.json`. Se
  /// escribe aunque el registro no llegara a abrirse, para dejar el error.
  Future<void> sealHazardTrace(
    ResearchSession session, {
    required int startedUs,
    required int stoppedUs,
    required int accepted,
    required int written,
    required int dropped,
    required int failed,
    required int rejected,
    required bool healthy,
    String? errorCode,
  }) async {
    if (errorCode != null) validateResearchId(errorCode);
    final trace = File(hazardTracePath(session.sessionId));
    final present = await trace.exists();
    final hash = present
        ? await Isolate.run(
            () async => (await sha256.bind(trace.openRead()).first).toString(),
          )
        : null;
    await _newJson(hazardClosurePath(session.sessionId), {
      'schema_id': hazardTraceSchemaId,
      'schema_version': hazardTraceSchemaVersion,
      'scorer_version': hazardScorerVersion,
      'scorer_config_sha256': hazardScorerConfigSha256(),
      'session_id': session.sessionId,
      'scenario_id': session.scenarioId,
      'started_monotonic_us': startedUs,
      'stopped_monotonic_us': stoppedUs,
      'accepted': accepted,
      'written': written,
      'dropped': dropped,
      'failed': failed,
      'rejected': rejected,
      'healthy': healthy && present,
      'error_code': errorCode,
      'trace_present': present,
      'trace_sha256': hash,
    });
  }

  /// Lee y verifica el registro F4. Null en sesiones sin registro (anteriores
  /// a F4). Falla si está sin sellar, alterado o es inconsistente.
  Future<List<HazardTraceRecord>?> readHazardTrace(String id) async {
    final s = await readSession(id);
    final trace = File(hazardTracePath(id));
    final closureFile = File(hazardClosurePath(id));
    if (!await closureFile.exists()) {
      if (await trace.exists()) {
        throw StateError('Registro F4 sin sellar; requiere revisión.');
      }
      return null;
    }
    final closure = await _json(closureFile.path);
    if (closure['schema_id'] != hazardTraceSchemaId ||
        closure['schema_version'] != hazardTraceSchemaVersion ||
        closure['session_id'] != id ||
        closure['scenario_id'] != s.scenarioId) {
      throw const FormatException('Cierre F4 incompatible.');
    }
    if (closure['trace_present'] != true) return const [];
    final hash = (await sha256.bind(trace.openRead()).first).toString();
    if (hash != closure['trace_sha256']) {
      throw const FormatException('SHA-256 del registro F4 discordante.');
    }
    final started = closure['started_monotonic_us'] as int;
    final stopped = closure['stopped_monotonic_us'] as int;
    final records = <HazardTraceRecord>[];
    final ids = <String>{};
    await for (final line
        in trace
            .openRead()
            .transform(utf8.decoder)
            .transform(const LineSplitter())) {
      final record = HazardTraceRecord.fromJsonLine(line);
      if (record.sessionId != id ||
          record.scenarioId != s.scenarioId ||
          !ids.add(record.recordId) ||
          record.decisionUs < started ||
          record.decisionUs > stopped) {
        throw const FormatException('Registro F4 inconsistente.');
      }
      records.add(record);
    }
    if (records.length != closure['written']) {
      throw const FormatException('Conteo del registro F4 inconsistente.');
    }
    return List.unmodifiable(records);
  }

  Future<void> createSession(ResearchSession s) async {
    final dir = sessionDirectory(s.sessionId);
    if (await dir.exists()) throw StateError('La sesión ya existe.');
    await dir.create(recursive: true);
    await _newJson('${dir.path}/session.json', s.toJson());
  }

  Future<ResearchSession> readSession(String id) async {
    final s = ResearchSession.fromJson(
      await _json('${sessionDirectory(id).path}/session.json'),
    );
    if (s.sessionId != id) {
      throw const FormatException('Identidad de sesión discordante.');
    }
    return s;
  }

  Future<List<ResearchSession>> sessions() async {
    if (!await root.exists()) return [];
    final result = <ResearchSession>[];
    await for (final entity in root.list(followLinks: false)) {
      if (entity is Directory) {
        final id = entity.uri.pathSegments.where((s) => s.isNotEmpty).last;
        result.add(await readSession(id));
      }
    }
    result.sort((a, b) => b.createdUtc.compareTo(a.createdUtc));
    return result;
  }

  Future<void> seal(
    ResearchSession session, {
    required int startedUs,
    required int stoppedUs,
    required int written,
    required int dropped,
    required int failed,
    required String stopReason,
    required bool healthy,
  }) async {
    validateResearchId(stopReason);
    final captureHash = await Isolate.run(
      () async =>
          (await sha256
                  .bind(File(capturePath(session.sessionId)).openRead())
                  .first)
              .toString(),
    );
    await _newJson('${sessionDirectory(session.sessionId).path}/closure.json', {
      'session_id': session.sessionId,
      'scenario_id': session.scenarioId,
      'started_monotonic_us': startedUs,
      'stopped_monotonic_us': stoppedUs,
      'written': written,
      'dropped': dropped,
      'failed': failed,
      'healthy': healthy,
      'stop_reason': stopReason,
      'capture_sha256': captureHash,
    });
  }

  Future<ResearchCaptureIndex> index(String id) => Isolate.run(() async {
    final s = await readSession(id);
    final closure = await _json('${sessionDirectory(id).path}/closure.json');
    if (closure['healthy'] != true ||
        closure['session_id'] != id ||
        closure['scenario_id'] != s.scenarioId) {
      throw StateError(
        'Sesión no cerrada correctamente; requiere revisión antes de anotar.',
      );
    }
    final started = closure['started_monotonic_us'] as int;
    final stopped = closure['stopped_monotonic_us'] as int;
    final refs = <ResearchRecordRef>[];
    final ids = <String>{};
    var previous = -1;
    await for (final line in File(
      capturePath(id),
    ).openRead().transform(utf8.decoder).transform(const LineSplitter())) {
      final record = FusionRecord.fromJsonLine(line);
      if (record.sessionId != id ||
          record.scenarioId != s.scenarioId ||
          record.leakageGroupId != s.leakageGroupId ||
          !ids.add(record.recordId) ||
          record.decisionUs <= previous ||
          record.decisionUs < started ||
          record.decisionUs > stopped) {
        throw const FormatException('Captura inconsistente.');
      }
      previous = record.decisionUs;
      refs.add(ResearchRecordRef(record.recordId, record.decisionUs));
    }
    if (refs.length != closure['written']) {
      throw const FormatException('Conteo de registros inconsistente.');
    }
    final hash = (await sha256.bind(File(capturePath(id)).openRead()).first)
        .toString();
    if (hash != closure['capture_sha256']) {
      throw const FormatException('SHA-256 de captura discordante.');
    }
    return ResearchCaptureIndex(
      s,
      List.unmodifiable(refs),
      hash,
      started,
      stopped,
    );
  });
  Future<List<ResearchSegment>> segments(String id) async {
    final dir = Directory('${sessionDirectory(id).path}/segments');
    if (!await dir.exists()) return [];
    final result = <ResearchSegment>[];
    await for (final f in dir.list(followLinks: false)) {
      if (f is File && f.path.endsWith('.json')) {
        result.add(ResearchSegment.fromJson(await _json(f.path)));
      }
    }
    result.sort((a, b) => a.startUs.compareTo(b.startUs));
    return result;
  }

  Future<ResearchSegment> createSegment({
    required String sessionId,
    required String segmentId,
    required int startUs,
    required int endUs,
  }) => _sidecar(
    () => _createSegment(
      sessionId: sessionId,
      segmentId: segmentId,
      startUs: startUs,
      endUs: endUs,
    ),
  );
  Future<ResearchSegment> _createSegment({
    required String sessionId,
    required String segmentId,
    required int startUs,
    required int endUs,
  }) async {
    final capture = await index(sessionId);
    if (startUs < capture.startedUs ||
        endUs > capture.stoppedUs + 1 ||
        startUs >= endUs) {
      throw ArgumentError('Intervalo fuera de la captura.');
    }
    final selected = capture.records
        .where((r) => startUs <= r.us && r.us < endUs)
        .toList();
    if (selected.isEmpty) {
      throw ArgumentError('El segmento no contiene registros.');
    }
    final s = ResearchSegment(
      segmentId: segmentId,
      sessionId: sessionId,
      scenarioId: capture.session.scenarioId,
      startUs: startUs,
      endUs: endUs,
      firstRecordId: selected.first.id,
      lastRecordId: selected.last.id,
      recordCount: selected.length,
      captureSha256: capture.sha256,
    );
    if ((await segments(
      sessionId,
    )).any((other) => other.segmentId == segmentId || other.overlaps(s))) {
      throw ArgumentError('Segmento duplicado o solapado.');
    }
    await _newJson(
      '${sessionDirectory(sessionId).path}/segments/$segmentId.json',
      s.toJson(),
    );
    return s;
  }

  Future<List<ResearchAnnotation>> annotations(String id) async {
    final dir = Directory('${sessionDirectory(id).path}/annotations');
    if (!await dir.exists()) return [];
    final result = <ResearchAnnotation>[];
    await for (final f in dir.list(followLinks: false)) {
      if (f is File && f.path.endsWith('.json')) {
        result.add(ResearchAnnotation.fromJson(await _json(f.path)));
      }
    }
    result.sort((a, b) => a.createdUtc.compareTo(b.createdUtc));
    return result;
  }

  Future<void> saveAnnotation(ResearchAnnotation a) =>
      _sidecar(() => _saveAnnotation(a));

  /// Historical FINAL revisions are not current labels after a newer revision.
  /// This returns current human judgements, not an adjudicated training dataset.
  Future<List<ResearchAnnotation>> currentAnnotations(String id) async {
    final latest = <String, ResearchAnnotation>{};
    for (final a in await annotations(id)) {
      latest['${a.segment.segmentId}:${a.annotatorId}'] = a;
    }
    return List.unmodifiable(latest.values);
  }

  Future<void> _saveAnnotation(ResearchAnnotation a) async {
    final capture = await index(a.segment.sessionId);
    final stored = await _json(
      '${sessionDirectory(a.segment.sessionId).path}/segments/${a.segment.segmentId}.json',
    );
    if (jsonEncode(stored) != jsonEncode(a.segment.toJson()) ||
        a.segment.captureSha256 != capture.sha256) {
      throw StateError('La captura o el segmento ha cambiado.');
    }
    final previous = (await annotations(a.segment.sessionId))
        .where(
          (v) =>
              v.segment.segmentId == a.segment.segmentId &&
              v.annotatorId == a.annotatorId,
        )
        .toList();
    if (previous.isEmpty
        ? a.supersedesId != null
        : a.supersedesId != previous.last.annotationId) {
      throw ArgumentError(
        'La revisión debe referenciar la última anotación del mismo anotador.',
      );
    }
    if (previous.isNotEmpty &&
        !a.createdUtc.isAfter(previous.last.createdUtc)) {
      throw ArgumentError('La revisión debe ser posterior.');
    }
    await _newJson(
      '${sessionDirectory(a.segment.sessionId).path}/annotations/${a.annotationId}.json',
      a.toJson(),
    );
  }
}

Future<Map<String, dynamic>> _json(String path) async =>
    Map<String, dynamic>.from(
      jsonDecode(await File(path).readAsString()) as Map,
    );
Future<void> _newJson(String path, Map<String, Object?> data) async {
  await File(path).parent.create(recursive: true);
  await File(path).create(exclusive: true);
  await File(path).writeAsString('${jsonEncode(data)}\n', flush: true);
}
