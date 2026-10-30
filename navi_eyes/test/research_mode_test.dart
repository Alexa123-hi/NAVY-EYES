import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/services/fusion/fusion_record.dart';
import 'package:navi_eyes/services/fusion/fusion_timeline.dart';
import 'package:navi_eyes/services/research/research_annotation.dart';
import 'package:navi_eyes/services/research/research_controller.dart';
import 'package:navi_eyes/services/research/research_provenance.dart';
import 'package:navi_eyes/services/research/research_store.dart';
import 'package:navi_eyes/screens/research_screen.dart';
import 'package:navi_eyes/screens/research_annotation_screen.dart';
import 'fusion_infrastructure_test.dart' as fixtures;

Map<String, double?> labels([double? value]) => {
  for (final k in researchTargetNames) k: value,
};
ResearchSegment segment({
  int start = 100,
  int end = 200,
  String id = 'segment',
}) => ResearchSegment(
  segmentId: id,
  sessionId: 'session',
  scenarioId: 'scenario',
  startUs: start,
  endUs: end,
  firstRecordId: 'first',
  lastRecordId: 'last',
  recordCount: 1,
  captureSha256: 'a' * 64,
);
ResearchAnnotation annotation({
  Map<String, double?>? targets,
  AnnotationStatus status = AnnotationStatus.finalised,
  String? reason,
  String id = 'annotation',
  String annotator = 'anonymous',
  ResearchSegment? s,
  String? previous,
  DateTime? utc,
}) => ResearchAnnotation(
  annotationId: id,
  segment: s ?? segment(),
  annotatorId: annotator,
  status: status,
  targets: targets ?? labels(.5),
  reasonCode: reason,
  createdUtc: utc ?? DateTime.utc(2026, 10, 17),
  supersedesId: previous,
  evidenceConsulted: false,
);

Future<ResearchSession> writeCapture(
  ResearchStore store, {
  bool seal = true,
  int count = 3,
}) async {
  final session = ResearchSession(
    sessionId: 'session',
    scenarioId: 'scenario',
    leakageGroupId: 'group',
    createdUtc: DateTime.utc(2026, 10, 17),
  );
  await store.createSession(session);
  final records = [
    for (var i = 0; i < count; i++)
      FusionRecord(
        recordId: 'record_$i',
        scenarioId: 'scenario',
        sessionId: 'session',
        leakageGroupId: 'group',
        timestampUtc: DateTime.utc(2026, 10, 17),
        decisionUs: 1200000 + i * 1000000,
        frameId: null,
        vector: fixtures.record().vector,
        modelVersions: researchModelVersions,
        collectionProtocolVersion: researchCaptureProtocolVersion,
        extractorSha256: researchExtractorSha256,
      ),
  ];
  await File(
    store.capturePath('session'),
  ).writeAsString(records.map((r) => r.toJsonLine()).join());
  if (seal) {
    await store.seal(
      session,
      startedUs: 1000000,
      stoppedUs: 4000000,
      written: count,
      dropped: 0,
      failed: 0,
      stopReason: 'operator_stop',
      healthy: true,
    );
  }
  return session;
}

void main() {
  for (final value in researchTargetValues) {
    test('FINAL admits official scale ${value.toStringAsFixed(2)}', () {
      final a = annotation(targets: labels(value));
      expect(a.eligibleForTraining, isTrue);
      expect(ResearchAnnotation.fromJson(a.toJson()).toJson(), a.toJson());
    });
  }
  for (final value in [
    double.nan,
    double.infinity,
    double.negativeInfinity,
    -.25,
    .1,
    .33,
    1.25,
  ]) {
    test('reject invalid target $value', () {
      final v = labels(.5)..['object_relevance'] = value;
      expect(() => annotation(targets: v), throwsArgumentError);
    });
  }
  for (final name in researchTargetNames) {
    test('FINAL requires manual non-null $name', () {
      final partial = labels(.5)..[name] = null;
      expect(() => annotation(targets: partial), throwsArgumentError);
      expect(partial[name], isNull);
    });
  }
  test('zero relevance neither completes nor constrains urgency', () {
    final partial = labels()..['object_relevance'] = 0;
    final p = annotation(
      targets: partial,
      status: AnnotationStatus.pending,
      reason: 'insufficient_evidence',
    );
    expect(p.targets['object_relevance'], 0);
    expect(p.targets['object_urgency'], isNull);
    final complete = labels(.5)
      ..['object_relevance'] = 0
      ..['object_urgency'] = 1;
    expect(annotation(targets: complete).targets['object_urgency'], 1);
  });
  for (final status in [AnnotationStatus.pending, AnnotationStatus.excluded]) {
    test(
      '$status preserves null and requires reason; not a labelled training sample',
      () {
        expect(
          () => annotation(status: status, targets: labels()),
          throwsArgumentError,
        );
        final a = annotation(
          status: status,
          targets: labels(),
          reason: 'uncertain_recall',
        );
        expect(a.targets.values, everyElement(isNull));
        expect(a.eligibleForTraining, isFalse);
        expect(
          ResearchAnnotation.fromJson(a.toJson()).targets.values,
          everyElement(isNull),
        );
        expect(a.toJson()['reason_code'], 'uncertain_recall');
      },
    );
  }
  test('reject missing/extra keys, wrong protocol and unknown state', () {
    expect(
      () => annotation(targets: labels(.5)..remove('navigation_urgency')),
      throwsArgumentError,
    );
    expect(
      () => annotation(targets: labels(.5)..['traffic_light'] = .5),
      throwsArgumentError,
    );
    final j = annotation().toJson()..['protocol_version'] = 'unknown';
    expect(() => ResearchAnnotation.fromJson(j), throwsArgumentError);
    final k = annotation().toJson()..['status'] = 'GUESS';
    expect(() => ResearchAnnotation.fromJson(k), throwsFormatException);
  });
  test(
    'anonymous identifiers reject path traversal, empty values and prose',
    () {
      for (final value in [
        '',
        '../session',
        'a/b',
        'a\\b',
        'real name',
        'GPS:4.1',
      ]) {
        expect(() => validateResearchId(value), throwsArgumentError);
      }
      expect(() => annotation(annotator: ''), throwsArgumentError);
    },
  );
  test('segment half-open bounds and overlap semantics', () {
    final a = segment();
    expect(a.contains(100), isTrue);
    expect(a.contains(199), isTrue);
    expect(a.contains(200), isFalse);
    expect(a.overlaps(segment(start: 200, end: 300)), isFalse);
    expect(a.overlaps(segment(start: 199, end: 300)), isTrue);
    expect(() => segment(start: 200, end: 200), throwsArgumentError);
    expect(() => segment(start: -1), throwsArgumentError);
  });
  test('annotation deserializer rejects unexpected private fields', () {
    final j = annotation().toJson()..['latitude'] = 1;
    expect(() => ResearchAnnotation.fromJson(j), throwsFormatException);
  });

  group('private capture and immutable sidecars', () {
    late Directory temp;
    late ResearchStore store;
    setUp(() async {
      temp = await Directory.systemTemp.createTemp('navi-research-unit-');
      store = ResearchStore(temp);
    });
    tearDown(() async {
      await temp.delete(recursive: true);
    });
    test(
      'session and index retain scenario, leakage group and record IDs',
      () async {
        await writeCapture(store);
        final c = await store.index('session');
        expect(c.records.map((r) => r.id), [
          'record_0',
          'record_1',
          'record_2',
        ]);
        expect(c.session.leakageGroupId, 'group');
        expect((await store.sessions()).single.scenarioId, 'scenario');
        expect(() => store.createSession(c.session), throwsStateError);
      },
    );
    test(
      'timestamps associate exact records; adjacent segments not overlapping',
      () async {
        await writeCapture(store);
        final first = await store.createSegment(
          sessionId: 'session',
          segmentId: 'first',
          startUs: 1200000,
          endUs: 2200000,
        );
        final second = await store.createSegment(
          sessionId: 'session',
          segmentId: 'second',
          startUs: 2200000,
          endUs: 3200001,
        );
        expect(first.recordCount, 1);
        expect(first.firstRecordId, 'record_0');
        expect(second.recordCount, 2);
        expect(second.lastRecordId, 'record_2');
        await expectLater(
          store.createSegment(
            sessionId: 'session',
            segmentId: 'overlap',
            startUs: 1300000,
            endUs: 3300000,
          ),
          throwsArgumentError,
        );
        await expectLater(
          store.createSegment(
            sessionId: 'session',
            segmentId: 'empty',
            startUs: 3300000,
            endUs: 3400000,
          ),
          throwsArgumentError,
        );
        await expectLater(
          store.createSegment(
            sessionId: 'session',
            segmentId: 'outside',
            startUs: 0,
            endUs: 1000000,
          ),
          throwsArgumentError,
        );
      },
    );
    test(
      'annotation revisions preserve original bytes and earlier annotations',
      () async {
        await writeCapture(store);
        final raw = await File(store.capturePath('session')).readAsBytes();
        final s = await store.createSegment(
          sessionId: 'session',
          segmentId: 'segment',
          startUs: 1200000,
          endUs: 3200001,
        );
        final pending = annotation(
          s: s,
          status: AnnotationStatus.pending,
          targets: labels(),
          reason: 'needs_review',
          id: 'pending',
        );
        await store.saveAnnotation(pending);
        final finalised = annotation(
          s: s,
          id: 'final',
          previous: 'pending',
          utc: pending.createdUtc.add(const Duration(seconds: 1)),
        );
        await store.saveAnnotation(finalised);
        final saved = await store.annotations('session');
        expect(saved.length, 2);
        expect(saved.first.status, AnnotationStatus.pending);
        expect(saved.last.supersedesId, 'pending');
        expect(await File(store.capturePath('session')).readAsBytes(), raw);
        for (final line in await File(
          store.capturePath('session'),
        ).readAsLines()) {
          final j = jsonDecode(line) as Map;
          expect(j['target_relevance'], isNull);
          expect(j['target_communication_urgency'], isNull);
          expect(j['target_masks'], everyElement(0));
          expect(j.keys, isNot(contains('latitude')));
          expect(j.keys, isNot(contains('geometry')));
        }
        await expectLater(
          store.saveAnnotation(annotation(s: s, id: 'bad_revision')),
          throwsArgumentError,
        );
        await store.saveAnnotation(
          annotation(s: s, id: 'independent', annotator: 'other'),
        );
        expect((await store.annotations('session')).length, 3);
        await store.saveAnnotation(
          annotation(
            s: s,
            id: 'pending_again',
            previous: 'final',
            status: AnnotationStatus.pending,
            targets: labels(),
            reason: 'needs_review',
            utc: finalised.createdUtc.add(const Duration(seconds: 1)),
          ),
        );
        final current = await store.currentAnnotations('session');
        expect(
          current
              .firstWhere((a) => a.annotatorId == 'anonymous')
              .eligibleForTraining,
          isFalse,
        );
        expect((await store.annotations('session')).length, 4);
      },
    );
    test(
      'changed raw capture, missing closure and changed segment rejected',
      () async {
        await writeCapture(store, seal: false);
        await expectLater(
          store.index('session'),
          throwsA(isA<FileSystemException>()),
        );
        final s = await store.readSession('session');
        await store.seal(
          s,
          startedUs: 1000000,
          stoppedUs: 4000000,
          written: 3,
          dropped: 0,
          failed: 0,
          stopReason: 'operator_stop',
          healthy: true,
        );
        final segment = await store.createSegment(
          sessionId: 'session',
          segmentId: 'segment',
          startUs: 1200000,
          endUs: 3200001,
        );
        final path = store.capturePath('session');
        final raw = await File(path).readAsString();
        await File(
          path,
        ).writeAsString(raw.replaceFirst('record_0', 'record_X'));
        await expectLater(
          store.saveAnnotation(annotation(s: segment)),
          throwsFormatException,
        );
      },
    );
    test('incomplete/error capture is never eligible for annotation', () async {
      final s = await writeCapture(store, seal: false);
      await store.seal(
        s,
        startedUs: 1000000,
        stoppedUs: 4000000,
        written: 3,
        dropped: 0,
        failed: 1,
        stopReason: 'write_failed',
        healthy: false,
      );
      await expectLater(
        store.createSegment(
          sessionId: 'session',
          segmentId: 'segment',
          startUs: 1200000,
          endUs: 2200000,
        ),
        throwsStateError,
      );
    });
    test(
      'session identity tampering and raw rows with wrong group rejected',
      () async {
        await writeCapture(store);
        final file = File(
          '${store.sessionDirectory('session').path}/session.json',
        );
        final j = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        j['scenario_id'] = 'other';
        await file.writeAsString(jsonEncode(j));
        await expectLater(store.index('session'), throwsStateError);
      },
    );
    test(
      'controller defaults off, sampling explicit and limited to 1 Hz',
      () async {
        var us = 1000000;
        final c = ResearchController(
          store,
          automaticSampling: false,
          clockFactory: () => FusionClock(
            monotonicUs: () => us,
            utcNow: () => DateTime.utc(2026, 10, 17),
          ),
        );
        expect(c.state, ResearchCaptureState.idle);
        expect(c.sample(), isFalse);
        await c.createSession(scenarioId: 'scenario', leakageGroupId: 'group');
        expect(c.state, ResearchCaptureState.ready);
        expect(
          await File(store.capturePath(c.session!.sessionId)).exists(),
          isFalse,
        );
        await c.start();
        expect(c.state, ResearchCaptureState.recording);
        expect(c.sample(), isTrue);
        expect(c.sample(), isFalse);
        us += 1000000;
        expect(c.sample(), isTrue);
        us += 100;
        await c.stop();
        expect(c.state, ResearchCaptureState.stopped);
        expect(c.written, 2);
        expect(c.sample(), isFalse);
        final index = await store.index(c.session!.sessionId);
        expect(index.records.length, 2);
        await expectLater(c.start(), throwsStateError);
        await c.close();
        c.dispose();
      },
    );
    test(
      'stop during async start drains, closes and never auto-resumes',
      () async {
        var us = 1000000;
        final c = ResearchController(
          store,
          automaticSampling: false,
          clockFactory: () => FusionClock(
            monotonicUs: () => us,
            utcNow: () => DateTime.utc(2026, 10, 17),
          ),
        );
        await c.createSession(scenarioId: 'scenario', leakageGroupId: 'group');
        final start = c.start();
        await expectLater(c.start(), throwsStateError);
        final stop = c.stop(reason: 'app_backgrounded');
        await start;
        us++;
        await stop;
        expect(c.state, ResearchCaptureState.stopped);
        expect(c.sample(), isFalse);
        await c.close();
        c.dispose();
      },
    );
    test('invalid scenario cannot start or create a capture', () async {
      final c = ResearchController(store, automaticSampling: false);
      await expectLater(c.start(), throwsStateError);
      await expectLater(
        c.createSession(scenarioId: '', leakageGroupId: 'group'),
        throwsArgumentError,
      );
      expect(await temp.list().isEmpty, isTrue);
      await c.close();
      c.dispose();
    });
    testWidgets(
      'research page starts without recorder/camera and requires IDs and consent',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(home: ResearchScreen(store: store)),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pumpAndSettle();
        expect(find.text('Modo Investigación'), findsOneWidget);
        final create = tester.widget<FilledButton>(
          find.widgetWithText(FilledButton, 'Crear sesión de investigación'),
        );
        expect(create.onPressed, isNull);
        expect(await tester.runAsync(() => temp.list().isEmpty), isTrue);
        expect(find.text('Iniciar captura'), findsNothing);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      },
    );
    testWidgets(
      'annotation editor has six unevaluated controls and no autofill',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 3200);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.runAsync(() => writeCapture(store));
        await tester.runAsync(
          () => store.createSegment(
            sessionId: 'session',
            segmentId: 'segment',
            startUs: 1200000,
            endUs: 3200001,
          ),
        );
        await tester.pumpWidget(
          MaterialApp(
            home: ResearchAnnotationScreen(store: store, sessionId: 'session'),
          ),
        );
        // Isolate/file reads require real async time, not a fake timer advance.
        for (var i = 0; i < 20; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await tester.pump();
          if (find.byType(LinearProgressIndicator).evaluate().isEmpty) break;
        }
        await tester.pumpAndSettle();
        await tester.tap(find.byType(CheckboxListTile));
        await tester.pumpAndSettle();
        final segmentFinder = find
            .byType(DropdownButtonFormField<String>)
            .first;
        await tester.ensureVisible(segmentFinder);
        await tester.tap(segmentFinder);
        await tester.pumpAndSettle();
        await tester.tap(
          find.text('segment · 00:00.2–00:02.2 · 3 registros').last,
        );
        await tester.pumpAndSettle();
        expect(find.byType(DropdownButtonFormField<double>), findsNWidgets(6));
        for (final widget in tester.widgetList<DropdownButtonFormField<double>>(
          find.byType(DropdownButtonFormField<double>),
        )) {
          expect(widget.initialValue, isNull);
        }
        expect(
          await tester.runAsync(() => store.annotations('session')),
          isEmpty,
        );
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      },
    );
  });
  test(
    'provenance fingerprints match current models/config without altering them',
    () async {
      // Same rule as tool/update_research_provenance.py: .tflite bytes are
      // hashed exactly; text files only get CRLF -> LF so Windows checkouts
      // hash the same bytes Git stores.
      List<int> fingerprintBytes(String path) {
        final bytes = File(path).readAsBytesSync();
        if (path.endsWith('.tflite')) return bytes;
        final normalized = <int>[];
        for (var i = 0; i < bytes.length; i++) {
          if (bytes[i] == 13 && i + 1 < bytes.length && bytes[i + 1] == 10) {
            continue;
          }
          normalized.add(bytes[i]);
        }
        return normalized;
      }

      for (final entry in researchFingerprintSources.entries) {
        Stream<List<int>> input() async* {
          for (final path in entry.value) {
            yield utf8.encode(path);
            yield [0];
            yield fingerprintBytes(path);
          }
        }

        expect(
          (await sha256.bind(input()).first).toString(),
          researchModelVersions[entry.key],
        );
      }
    },
  );
}
