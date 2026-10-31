import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import '../fusion/fusion_record.dart';
import '../fusion/fusion_schema.dart';
import '../hazard/hazard_trace.dart';
import 'research_adjudication.dart';
import 'research_annotation.dart';
import 'research_events.dart';
import 'research_evidence.dart';
import 'research_note.dart';
import 'research_time.dart';

/// Identidad del APK, fijada al compilar con
/// `--dart-define=NAVI_BUILD_ID=<commit>`. Queda en cada captura para saber con
/// qué build se grabó (las huellas de procedencia no distinguen builds que no
/// tocan modelos ni extractor).
const researchBuildId = String.fromEnvironment(
  'NAVI_BUILD_ID',
  defaultValue: 'dev',
);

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

  /// La ventana medida de la captura, para hablar en tiempo relativo.
  SessionWindow get window =>
      SessionWindow(startedUs: startedUs, stoppedUs: stoppedUs);
}

/// Lo que cubriría un segmento escrito en tiempo relativo, antes de crearlo:
/// las filas exactas de `capture.jsonl` que entrarían.
class SegmentPreview {
  const SegmentPreview({
    required this.startUs,
    required this.endUs,
    required this.records,
    required this.window,
  });
  final int startUs, endUs;
  final List<ResearchRecordRef> records;
  final SessionWindow window;
  String get startText => formatSessionTime(window.toRelative(startUs));
  String get endText => formatSessionTime(window.toRelative(endUs));
  String get firstRecordTime =>
      formatSessionTime(window.toRelative(records.first.us));
  String get lastRecordTime =>
      formatSessionTime(window.toRelative(records.last.us));
}

/// «00:35» – «00:47» → `[inicio, fin)` monotónico con sus filas. Rechaza
/// (con su motivo) inicio ≥ fin, intervalos fuera de la sesión y vacíos.
SegmentPreview previewSegment(
  ResearchCaptureIndex capture,
  String start,
  String end,
) {
  final window = capture.window;
  final range = window.resolve(start, end);
  final selected = capture.records
      .where((r) => range.startUs <= r.us && r.us < range.endUs)
      .toList();
  if (selected.isEmpty) {
    throw const SegmentWindowException(SegmentWindowError.noRecords);
  }
  return SegmentPreview(
    startUs: range.startUs,
    endUs: range.endUs,
    records: List.unmodifiable(selected),
    window: window,
  );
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

  /// Sesiones de un formato anterior (otro protocolo de captura o esquema)
  /// que la última llamada a [sessions] encontró y no lista. No se borran.
  List<String> incompatibleSessions = const [];

  Future<List<ResearchSession>> sessions() async {
    if (!await root.exists()) return [];
    final result = <ResearchSession>[];
    final incompatible = <String>[];
    await for (final entity in root.list(followLinks: false)) {
      if (entity is Directory) {
        final id = entity.uri.pathSegments.where((s) => s.isNotEmpty).last;
        try {
          result.add(await readSession(id));
        } on FormatException {
          incompatible.add(id);
        }
      }
    }
    incompatibleSessions = List.unmodifiable(incompatible..sort());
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

  String _conditionsPath(String id) =>
      '${sessionDirectory(id).path}/capture_conditions.json';

  /// Condiciones al iniciar la captura, en su propio archivo (no cambia el
  /// contrato de `closure.json`): por ahora, que el grabador de recortes de
  /// semáforo estaba apagado. Se escribe una sola vez.
  Future<void> writeCaptureConditions(
    String id, {
    required bool fieldRecorderActive,
    required bool voiceListeningPaused,
    String buildId = researchBuildId,
  }) => _newJson(_conditionsPath(id), {
    'session_id': id,
    'traffic_light_field_recorder_active_at_start': fieldRecorderActive,
    'voice_listening_paused': voiceListeningPaused,
    'app_build_id': buildId,
  });

  String eventsPath(String id) => '${sessionDirectory(id).path}/events.jsonl';

  /// Los marcadores de la captura, en orden. Vacío si no se marcó ninguno.
  Future<List<ResearchEvent>> events(String id) async {
    final file = File(eventsPath(id));
    if (!await file.exists()) return const [];
    return [
      for (final line in await file.readAsLines())
        if (line.isNotEmpty)
          ResearchEvent.fromJson(
            Map<String, dynamic>.from(jsonDecode(line) as Map),
          ),
    ];
  }

  /// La sesión tiene `closure.json`: su captura terminó.
  Future<bool> isSealed(String id) =>
      File('${sessionDirectory(id).path}/closure.json').exists();

  /// Lo que registró [writeCaptureConditions]; null en capturas anteriores.
  Future<Map<String, dynamic>?> captureConditions(String id) async {
    final file = File(_conditionsPath(id));
    if (!await file.exists()) return null;
    final j = await _json(file.path);
    if (j['session_id'] != id) {
      throw const FormatException('Condiciones de otra sesión.');
    }
    return j;
  }

  Future<ResearchCaptureIndex> index(String id) =>
      Isolate.run(() async => (await _verified(id)).$1);

  /// Evidencia de apoyo de `[startUs, endUs)` leída de la captura verificada
  /// (mismo hash y conteos que [index]) y de las notas vigentes. No escribe
  /// nada.
  Future<SegmentEvidence> evidence(String id, int startUs, int endUs) =>
      Isolate.run(() async {
        final (capture, records) = await _verified(id, keepRecords: true);
        return buildSegmentEvidence(
          records: records,
          window: capture.window,
          startUs: startUs,
          endUs: endUs,
          notes: await notes(id),
        );
      });

  /// La captura cerrada completa, verificada igual que [index] (sesión v2,
  /// cierre sano, SHA-256, conteo, orden y ventana).
  Future<(ResearchCaptureIndex, List<FusionRecord>)> verifiedCapture(
    String id,
  ) => Isolate.run(() => _verified(id, keepRecords: true));

  Future<(ResearchCaptureIndex, List<FusionRecord>)> _verified(
    String id, {
    bool keepRecords = false,
  }) async {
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
    final kept = <FusionRecord>[];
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
      if (keepRecords) kept.add(record);
    }
    if (refs.length != closure['written']) {
      throw const FormatException('Conteo de registros inconsistente.');
    }
    final hash = (await sha256.bind(File(capturePath(id)).openRead()).first)
        .toString();
    if (hash != closure['capture_sha256']) {
      throw const FormatException('SHA-256 de captura discordante.');
    }
    return (
      ResearchCaptureIndex(s, List.unmodifiable(refs), hash, started, stopped),
      List<FusionRecord>.unmodifiable(kept),
    );
  }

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
    SegmentOrigin origin = SegmentOrigin.manual,
  }) => _sidecar(
    () => _createSegment(
      sessionId: sessionId,
      segmentId: segmentId,
      startUs: startUs,
      endUs: endUs,
      origin: origin,
    ),
  );
  Future<ResearchSegment> _createSegment({
    required String sessionId,
    required String segmentId,
    required int startUs,
    required int endUs,
    required SegmentOrigin origin,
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
      origin: origin,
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

  Directory _notesDirectory(String id) =>
      Directory('${sessionDirectory(id).path}/notes');

  /// Todas las revisiones de notas de la sesión, en orden de creación.
  Future<List<ResearchNote>> notes(String id) async {
    final dir = _notesDirectory(id);
    if (!await dir.exists()) return [];
    final result = <ResearchNote>[];
    await for (final f in dir.list(followLinks: false)) {
      if (f is File && f.path.endsWith('.json')) {
        final note = ResearchNote.fromJson(await _json(f.path));
        if (note.sessionId != id) {
          throw const FormatException('Nota de otra sesión.');
        }
        result.add(note);
      }
    }
    result.sort((a, b) => a.createdUtc.compareTo(b.createdUtc));
    return result;
  }

  /// Guarda una nota o una revisión de nota (corrección o retiro) en su
  /// propio archivo; nunca reescribe la anterior. Con la captura ya cerrada,
  /// el instante debe caer dentro de ella.
  Future<void> saveNote(ResearchNote note) => _sidecar(() async {
    await readSession(note.sessionId);
    final closure = File(
      '${sessionDirectory(note.sessionId).path}/closure.json',
    );
    if (await closure.exists()) {
      final c = await _json(closure.path);
      if (note.atUs < (c['started_monotonic_us'] as int) ||
          note.atUs > (c['stopped_monotonic_us'] as int)) {
        throw ArgumentError('La nota cae fuera de la sesión.');
      }
    }
    final all = await notes(note.sessionId);
    if (note.supersedesId case final previous?) {
      final target = all.where((n) => n.noteId == previous).firstOrNull;
      if (target == null ||
          target.retracted ||
          all.any((n) => n.supersedesId == previous) ||
          !note.createdUtc.isAfter(target.createdUtc)) {
        throw ArgumentError(
          'La revisión debe citar la última versión vigente de la nota.',
        );
      }
    }
    await _newJson(
      '${_notesDirectory(note.sessionId).path}/${note.noteId}.json',
      note.toJson(),
    );
  });

  Future<List<ResearchAdjudication>> adjudications(String id) async {
    final dir = Directory('${sessionDirectory(id).path}/adjudications');
    if (!await dir.exists()) return [];
    final result = <ResearchAdjudication>[];
    await for (final f in dir.list(followLinks: false)) {
      if (f is File && f.path.endsWith('.json')) {
        result.add(ResearchAdjudication.fromJson(await _json(f.path)));
      }
    }
    result.sort((a, b) => a.createdUtc.compareTo(b.createdUtc));
    return result;
  }

  /// Comparación de los anotadores de un segmento y su última adjudicación.
  Future<SegmentReview> review(String id, String segmentId) async {
    final agreement = compareAnnotations(
      segmentId,
      await currentAnnotations(id),
    );
    final mine = (await adjudications(
      id,
    )).where((a) => a.segment.segmentId == segmentId).toList();
    return SegmentReview(
      agreement: agreement,
      adjudication: mine.isEmpty ? null : mine.last,
    );
  }

  /// Guarda la decisión humana sobre un segmento con discrepancias: debe
  /// citar exactamente las FINAL vigentes y la adjudicación anterior, si la
  /// hay. No toca las anotaciones.
  Future<void> saveAdjudication(ResearchAdjudication a) => _sidecar(() async {
    final capture = await index(a.segment.sessionId);
    final stored = await _json(
      '${sessionDirectory(a.segment.sessionId).path}/segments/${a.segment.segmentId}.json',
    );
    if (jsonEncode(stored) != jsonEncode(a.segment.toJson()) ||
        a.segment.captureSha256 != capture.sha256) {
      throw StateError('La captura o el segmento ha cambiado.');
    }
    final current = await review(a.segment.sessionId, a.segment.segmentId);
    if (current.agreement.baseStatus != SegmentReviewStatus.needsAdjudication) {
      throw ArgumentError('El segmento no tiene discrepancias que adjudicar.');
    }
    // Quien tenga o haya tenido cualquier revisión en el segmento (FINAL,
    // PENDING o EXCLUDED, vigente o histórica) no es independiente.
    final annotators = {
      for (final r in await annotations(a.segment.sessionId))
        if (r.segment.segmentId == a.segment.segmentId) r.annotatorId,
    };
    final isAnnotator = annotators.contains(a.adjudicatorId);
    if (isAnnotator !=
        (a.adjudicatorRole == AdjudicatorRole.annotatorException)) {
      throw ArgumentError(
        isAnnotator
            ? 'Quien adjudica anotó este segmento: márcalo como excepción.'
            : 'La excepción solo aplica si quien adjudica anotó el segmento.',
      );
    }
    final ids = current.agreement.finalIds;
    if (a.reviewedAnnotationIds.length != ids.length ||
        [
          for (var i = 0; i < ids.length; i++)
            a.reviewedAnnotationIds[i] != ids[i],
        ].any((differs) => differs)) {
      throw ArgumentError('La adjudicación debe citar las FINAL vigentes.');
    }
    final previous = current.adjudication;
    if (previous == null
        ? a.supersedesId != null
        : a.supersedesId != previous.adjudicationId ||
              !a.createdUtc.isAfter(previous.createdUtc)) {
      throw ArgumentError('La revisión debe citar la adjudicación anterior.');
    }
    await _newJson(
      '${sessionDirectory(a.segment.sessionId).path}/adjudications/${a.adjudicationId}.json',
      a.toJson(),
    );
  });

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
    if (a.protocolVersion != annotationProtocolVersion) {
      throw ArgumentError(
        'Las anotaciones nuevas usan $annotationProtocolVersion.',
      );
    }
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
