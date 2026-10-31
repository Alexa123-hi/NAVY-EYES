import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/services/fusion/fusion_feature_extractor.dart';
import 'package:navi_eyes/services/fusion/fusion_record.dart';
import 'package:navi_eyes/services/fusion/fusion_schema.dart';
import 'package:navi_eyes/services/research/research_adjudication.dart';
import 'package:navi_eyes/services/research/research_annotation.dart';
import 'package:navi_eyes/services/research/research_events.dart';
import 'package:navi_eyes/services/research/research_export.dart';
import 'package:navi_eyes/services/research/research_note.dart';
import 'package:navi_eyes/services/research/research_store.dart';

import 'research_phase1_test.dart' as p1;

// TEST DATA: fixtures sintéticas, nunca un dataset real ni un resultado.
const goldenDir = 'test/fixtures/research_export_golden';
const testModelVersions = {
  'yolo': 'test-only',
  'color': 'test-only',
  'depth': 'test-only',
  'segmentation': 'test-only',
  'navigation': 'test-only',
};
final testExtractor = 'e' * 64;
const startedUs = 1000000;

/// Sesión de prueba: [vectors] filas a 1,2 s + i s, cerrada y sellada.
Future<ResearchSession> writeSession(
  ResearchStore store,
  String sessionId,
  List<FusionVector> vectors, {
  String protocol = researchCaptureProtocolVersion,
  bool seal = true,
}) async {
  final session = ResearchSession(
    sessionId: sessionId,
    scenarioId: 'test_fixture',
    leakageGroupId: 'test_group',
    createdUtc: p1.utc,
  );
  await store.createSession(session);
  final records = [
    for (var i = 0; i < vectors.length; i++)
      FusionRecord(
        recordId: '${sessionId}_${i + 1}',
        scenarioId: 'test_fixture',
        sessionId: sessionId,
        leakageGroupId: 'test_group',
        timestampUtc: p1.utc.add(Duration(seconds: i)),
        decisionUs: 1200000 + i * 1000000,
        vector: vectors[i],
        modelVersions: testModelVersions,
        collectionProtocolVersion: protocol,
        extractorSha256: testExtractor,
      ),
  ];
  await File(
    store.capturePath(sessionId),
  ).writeAsString(records.map((r) => r.toJsonLine()).join());
  await store.writeCaptureConditions(
    sessionId,
    fieldRecorderActive: false,
    voiceListeningPaused: true,
  );
  if (seal) {
    await store.seal(
      session,
      startedUs: startedUs,
      stoppedUs: startedUs + vectors.length * 1000000 + 500000,
      written: records.length,
      dropped: 0,
      failed: 0,
      stopReason: 'operator_stop',
      healthy: true,
    );
  }
  return session;
}

Future<ResearchSegment> segment(
  ResearchStore store,
  String sessionId,
  String id,
  double fromS,
  double toS,
) => store.createSegment(
  sessionId: sessionId,
  segmentId: id,
  startUs: startedUs + (fromS * 1e6).round(),
  endUs: startedUs + (toS * 1e6).round(),
);

/// La sesión «golden»: cuatro filas y tres segmentos con acuerdo exacto,
/// acuerdo ≤ 0,25 y una discrepancia adjudicada por una tercera persona.
/// A no consultó la evidencia y B sí (`evidence_consulted`).
Future<void> writeGoldenSession(ResearchStore store) async {
  await writeSession(store, 'session', [
    p1.empty(),
    p1.personInFront(),
    p1.personInFront(),
    p1.empty(),
  ]);
  final exact = await segment(store, 'session', 'exact', 0, 1);
  final mean = await segment(store, 'session', 'mean', 1, 3);
  final judged = await segment(store, 'session', 'judged', 3, 4.5);
  final zeroObjects = p1.labels(.5)..['object_relevance'] = 0;
  for (final (s, a, b) in [
    (exact, zeroObjects, zeroObjects),
    (mean, p1.labels(.5), p1.labels(.75)),
    (judged, p1.labels(.25), p1.labels(.75)),
  ]) {
    await store.saveAnnotation(
      p1.annotate(s, 'ann_a', a, id: 'a_${s.segmentId}'),
    );
    // B abrió la evidencia antes de guardar (solo metadata de auditoría).
    await store.saveAnnotation(
      p1.annotate(
        s,
        'ann_b',
        b,
        id: 'b_${s.segmentId}',
        evidenceConsulted: true,
      ),
    );
  }
  final review = await store.review('session', 'judged');
  await store.saveAdjudication(
    ResearchAdjudication(
      adjudicationId: 'adj_judged',
      segment: judged,
      adjudicatorId: 'judge',
      status: AdjudicationStatus.resolved,
      reviewedAnnotationIds: review.agreement.finalIds,
      targets: p1.labels(.5),
      createdUtc: p1.utc.add(const Duration(minutes: 30)),
    ),
  );
  await store.saveNote(
    p1.note('note_1', 2300000, 'Persona aparece al frente y se aproxima.'),
  );
  // TEST DATA: un marcador de quien graba, dentro del segmento «mean».
  await File(store.eventsPath('session')).writeAsString(
    '${jsonEncode(ResearchEvent(atRelativeUs: 1500000, label: ResearchEventLabel.door, source: ResearchEventSource.button).toJson())}\n',
  );
}

Map<String, List<int>> readTree(Directory dir) => {
  for (final f in dir.listSync(recursive: true).whereType<File>())
    f.path
        .substring(dir.path.length + 1)
        .replaceAll(Platform.pathSeparator, '/'): f
        .readAsBytesSync(),
};

void main() {
  late Directory temp;
  late ResearchStore store;
  late Directory exports;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('navi-export-');
    store = ResearchStore(Directory('${temp.path}/fusion_research'));
    exports = Directory('${temp.path}/fusion_exports');
  });
  tearDown(() => temp.delete(recursive: true));

  test(
    'golden: la exportación es la fixture que usa tool/navi_dataset',
    () async {
      await writeGoldenSession(store);
      final result = await ResearchExporter(store, exports).export('session');
      final tree = readTree(result.directory);
      final golden = Directory(
        '$goldenDir/${result.directory.uri.pathSegments.where((s) => s.isNotEmpty).last}',
      );
      if (Platform.environment['NAVI_UPDATE_EXPORT_GOLDEN'] == '1') {
        if (golden.existsSync()) golden.deleteSync(recursive: true);
        for (final e in tree.entries) {
          File('${golden.path}/${e.key}')
            ..parent.createSync(recursive: true)
            ..writeAsBytesSync(e.value);
        }
      }
      expect(golden.existsSync(), isTrue, reason: 'Falta la fixture golden.');
      final expected = readTree(golden);
      expect(tree.keys.toSet(), expected.keys.toSet());
      for (final e in tree.entries) {
        expect(e.value, expected[e.key], reason: e.key);
      }
    },
  );

  test('solo exporta capture v2', () async {
    await writeSession(store, 'session', [p1.empty()]);
    final legacy = File(
      '${store.sessionDirectory('session').path}/session.json',
    );
    final j = jsonDecode(legacy.readAsStringSync()) as Map<String, dynamic>;
    j['capture_protocol_version'] = 'navi_research_capture_v1';
    legacy.writeAsStringSync(jsonEncode(j));
    await expectLater(
      ResearchExporter(store, exports).export('session'),
      throwsFormatException,
    );
    expect(exports.existsSync(), isFalse);
  });

  test('una sesión no sellada no se exporta', () async {
    await writeSession(store, 'session', [p1.empty()], seal: false);
    await expectLater(
      ResearchExporter(store, exports).export('session'),
      throwsA(anything),
    );
    expect(exports.existsSync(), isFalse);
  });

  test('una captura alterada (hash) no se exporta', () async {
    await writeSession(store, 'session', [p1.empty(), p1.empty()]);
    final capture = File(store.capturePath('session'));
    capture.writeAsStringSync(
      capture.readAsStringSync().replaceFirst(
        '"record_id":"session_1"',
        '"record_id":"session_1" ',
      ),
    );
    await expectLater(
      ResearchExporter(store, exports).export('session'),
      throwsA(anything),
    );
    expect(exports.existsSync(), isFalse);
  });

  test(
    'la exportación quita tiempos absolutos e identificadores crudos',
    () async {
      const rawSession = 'a1b2c3d4e5f6a7b8';
      await writeSession(store, rawSession, [p1.empty(), p1.empty()]);
      final s = await segment(store, rawSession, 'biblioteca_central', 0, 2.5);
      await store.saveAnnotation(
        p1.annotate(s, 'ana_maria', p1.labels(.5), id: 'x1'),
      );
      await store.saveNote(
        ResearchNote(
          noteId: 'note_1',
          sessionId: rawSession,
          authorId: 'ana_maria',
          atUs: 1500000,
          origin: ResearchNoteOrigin.live,
          text: 'Texto libre muy privado.',
          createdUtc: p1.utc,
        ),
      );
      final result = await ResearchExporter(store, exports).export(rawSession);
      final tree = readTree(result.directory);
      final manifestText = utf8.decode(
        tree.remove(researchExportManifestFile)!,
      );
      // El manifest solo NOMBRA los campos quitados (lista de privacidad).
      for (final raw in [rawSession, 'biblioteca', 'ana_maria', 'Texto']) {
        expect(manifestText, isNot(contains(raw)), reason: raw);
      }
      final everything = tree.values.map((b) => utf8.decode(b)).join('\n');
      for (final banned in [
        rawSession,
        'biblioteca_central',
        'ana_maria',
        'Texto libre muy privado',
        'timestamp_utc',
        'provider_timestamp_utc',
        'created_utc',
        'decision_monotonic_us',
        'start_monotonic_us',
        'detection_key',
        'frame_id',
        '2026-10-29',
      ]) {
        expect(everything, isNot(contains(banned)), reason: banned);
      }
      for (final f
          in result.directory.listSync(recursive: true).whereType<File>()) {
        if (!f.path.endsWith('.sha256')) {
          for (final line in f.readAsLinesSync()) {
            p1.expectPrivate(jsonDecode(line));
          }
        }
      }
      final records = File('${result.directory.path}/capture.jsonl')
          .readAsLinesSync()
          .map((l) => jsonDecode(l) as Map<String, dynamic>)
          .toList();
      expect(records.map((r) => r['decision_relative_us']), [200000, 1200000]);
      expect(records.map((r) => r['record_id']), ['r000001', 'r000002']);
      expect(result.manifest['privacy'], containsPair('notes_included', false));
    },
  );

  test('las notas solo salen si se piden, en la capa de auditoría', () async {
    await writeGoldenSession(store);
    final result = await ResearchExporter(
      store,
      exports,
    ).export('session', includeNotes: true);
    final tree = readTree(result.directory);
    expect(tree.keys, contains('audit/notes.jsonl'));
    final text = 'Persona aparece al frente';
    for (final e in tree.entries) {
      expect(
        utf8.decode(e.value).contains(text),
        e.key == 'audit/notes.jsonl',
        reason: e.key,
      );
    }
  });

  test('la exportación es reproducible byte a byte', () async {
    await writeGoldenSession(store);
    final a = await ResearchExporter(store, exports).export('session');
    final b = await ResearchExporter(
      store,
      Directory('${temp.path}/other_exports'),
    ).export('session');
    expect(a.manifestSha256, b.manifestSha256);
    final ta = readTree(a.directory), tb = readTree(b.directory);
    expect(ta.keys.toSet(), tb.keys.toSet());
    for (final k in ta.keys) {
      expect(ta[k], tb[k], reason: k);
    }
  });

  test('el manifest declara versiones, conteos y hashes', () async {
    await writeGoldenSession(store);
    final m = (await ResearchExporter(
      store,
      exports,
    ).export('session')).manifest;
    expect(m['export_format'], researchExportFormat);
    expect(m['capture_protocol_version'], researchCaptureProtocolVersion);
    expect(m['schema_id'], fusionSchemaId);
    expect(m['schema_version'], fusionSchemaVersion);
    expect(m['feature_manifest_hash'], fusionManifestSha256);
    expect(m['extractor_version'], fusionExtractorVersion);
    expect(m['extractor_sha256'], testExtractor);
    expect(m['model_versions'], testModelVersions);
    expect(m['counts'], {
      'records': 4,
      'segments': 3,
      'annotations': 6,
      'events': 1,
      'adjudications': 1,
      'notes_available': 1,
      'notes_exported': 0,
    });
    expect((m['files'] as Map).keys.toSet(), {
      'session.json',
      'closure.json',
      'capture.jsonl',
      'segments.jsonl',
      'annotations.jsonl',
      'adjudications.jsonl',
      'events.jsonl',
    });
  });

  test('la verificación falla ante cualquier modificación', () async {
    await writeGoldenSession(store);
    final dir = (await ResearchExporter(
      store,
      exports,
    ).export('session')).directory;
    await verifyResearchExport(dir);
    final capture = File('${dir.path}/capture.jsonl');
    final original = capture.readAsBytesSync();
    capture.writeAsBytesSync([...original, 10]);
    await expectLater(verifyResearchExport(dir), throwsFormatException);
    capture.writeAsBytesSync(original);
    File('${dir.path}/extra.json').writeAsStringSync('{}');
    await expectLater(verifyResearchExport(dir), throwsFormatException);
    File('${dir.path}/extra.json').deleteSync();
    final manifest = File('${dir.path}/$researchExportManifestFile');
    manifest.writeAsStringSync(
      manifest.readAsStringSync().replaceFirst('"records":4', '"records":5'),
    );
    await expectLater(verifyResearchExport(dir), throwsFormatException);
  });

  test('no sobrescribe una exportación existente', () async {
    await writeSession(store, 'session', [p1.empty()]);
    await ResearchExporter(store, exports).export('session');
    await expectLater(
      ResearchExporter(store, exports).export('session'),
      throwsStateError,
    );
  });

  test('adjudicar el propio segmento exige marcarlo como excepción', () async {
    await writeSession(store, 'session', [p1.empty(), p1.empty()]);
    final s = await segment(store, 'session', 'seg', 0, 2.5);
    await store.saveAnnotation(p1.annotate(s, 'ann_a', p1.labels(0)));
    await store.saveAnnotation(p1.annotate(s, 'ann_b', p1.labels(1)));
    final ids = (await store.review('session', 'seg')).agreement.finalIds;
    ResearchAdjudication adj(String who, AdjudicatorRole role) =>
        ResearchAdjudication(
          adjudicationId: 'adj_$who',
          segment: s,
          adjudicatorId: who,
          adjudicatorRole: role,
          status: AdjudicationStatus.resolved,
          reviewedAnnotationIds: ids,
          targets: p1.labels(.5),
          createdUtc: p1.utc.add(const Duration(minutes: 5)),
        );
    await expectLater(
      store.saveAdjudication(adj('ann_a', AdjudicatorRole.independent)),
      throwsArgumentError,
    );
    await expectLater(
      store.saveAdjudication(adj('judge', AdjudicatorRole.annotatorException)),
      throwsArgumentError,
    );
    await store.saveAdjudication(
      adj('ann_a', AdjudicatorRole.annotatorException),
    );
    final saved = (await store.adjudications('session')).single;
    expect(saved.adjudicatorRole, AdjudicatorRole.annotatorException);
    expect(saved.toJson()['adjudicator_role'], 'ANNOTATOR_EXCEPTION');
  });
}
