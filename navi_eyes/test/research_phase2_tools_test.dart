import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/services/fusion/fusion_feature_extractor.dart';
import 'package:navi_eyes/services/fusion/fusion_record.dart';
import 'package:navi_eyes/services/fusion/fusion_timeline.dart';
import 'package:navi_eyes/services/research/research_annotation.dart';
import 'package:navi_eyes/services/research/research_controller.dart';
import 'package:navi_eyes/services/research/research_export.dart';
import 'package:navi_eyes/services/research/research_store.dart';
import 'package:navi_eyes/services/research/research_time.dart';
import 'package:navi_eyes/services/research/segment_proposal.dart';
import 'package:navi_eyes/services/traffic_light/traffic_light_field_recorder.dart';

import 'research_export_test.dart' as ex;
import 'research_phase1_test.dart' as p1;

// TEST DATA: capturas sintéticas para probar la herramienta, nunca resultados.

const _started = 1000000;

/// Filas a 1 Hz desde 1,2 s (como la captura real).
List<FusionRecord> _records(List<FusionVector> vectors) => [
  for (var i = 0; i < vectors.length; i++)
    FusionRecord(
      recordId: 'r_$i',
      scenarioId: 'test_fixture',
      sessionId: 'session',
      leakageGroupId: 'test_group',
      timestampUtc: p1.utc,
      decisionUs: _started + 200000 + i * 1000000,
      vector: vectors[i],
      modelVersions: ex.testModelVersions,
      collectionProtocolVersion: researchCaptureProtocolVersion,
      extractorSha256: ex.testExtractor,
    ),
];

SessionWindow _window(int records) =>
    SessionWindow(startedUs: _started, stoppedUs: _started + records * 1000000);

/// Los segmentos que dejan unos cortes aceptados tal cual.
List<PlannedSegment> _acceptAll(List<ProposedCut> cuts, SessionWindow w) =>
    planSegments(w, [
      for (final c in cuts)
        ReviewedCut(
          proposedUs: c.atUs,
          finalUs: c.atUs,
          decision: CutDecision.accepted,
        ),
    ]);

void main() {
  group('propuesta de segmentos', () {
    test('corta donde aparece un objeto y respeta 8–25 s', () {
      final vectors = [
        for (var i = 0; i < 40; i++) i < 15 ? p1.empty() : p1.personInFront(),
      ];
      final records = _records(vectors);
      final w = _window(40);
      final cuts = proposeCuts(records, w);
      final change = cuts.where(
        (c) => !c.reasons.contains(CutReason.longSplit),
      );
      expect(change.map((c) => c.atUs), contains(records[15].decisionUs));
      expect(
        change.firstWhere((c) => c.atUs == records[15].decisionUs).reasons,
        contains(CutReason.objects),
      );
      for (final s in _acceptAll(cuts, w)) {
        final d = s.endUs - s.startUs;
        expect(d, greaterThanOrEqualTo(proposalMinimumUs));
        expect(d, lessThanOrEqualTo(proposalMaximumUs));
        expect(s.origin, SegmentOrigin.proposedAccepted);
      }
    });

    test('sin cambios, un tramo largo se parte en partes iguales', () {
      final w = _window(60);
      final cuts = proposeCuts(
        _records([for (var i = 0; i < 60; i++) p1.empty()]),
        w,
      );
      expect(cuts, hasLength(2)); // 60 s → 3 partes de ~20 s
      expect(
        cuts.every((c) => c.reasons.single == CutReason.longSplit),
        isTrue,
      );
      final segments = _acceptAll(cuts, w);
      final lengths = [for (final s in segments) s.endUs - s.startUs];
      expect(
        lengths.reduce((a, b) => a > b ? a : b) -
            lengths.reduce((a, b) => a < b ? a : b),
        lessThanOrEqualTo(1),
      );
    });

    test('cambios cada segundo no producen cortes a menos de 8 s', () {
      final w = _window(50);
      final cuts = proposeCuts(
        _records([
          for (var i = 0; i < 50; i++)
            i.isEven ? p1.empty() : p1.personInFront(),
        ]),
        w,
      );
      final bounds = [
        w.startedUs,
        ...cuts.map((c) => c.atUs),
        w.exclusiveEndUs,
      ];
      for (var i = 1; i < bounds.length; i++) {
        expect(
          bounds[i] - bounds[i - 1],
          greaterThanOrEqualTo(proposalMinimumUs),
        );
        expect(bounds[i] - bounds[i - 1], lessThanOrEqualTo(proposalMaximumUs));
      }
    });

    test('sesión corta: ningún corte', () {
      expect(
        proposeCuts(
          _records([for (var i = 0; i < 10; i++) p1.empty()]),
          _window(10),
        ),
        isEmpty,
      );
    });

    test('origen: aceptado, movido y descartado', () {
      final w = _window(60);
      const a = 20000000, b = 40000000;
      ReviewedCut cut(int at, CutDecision d, {int? to}) => ReviewedCut(
        proposedUs: _started + at,
        finalUs: _started + (to ?? at),
        decision: d,
      );
      final kept = planSegments(w, [
        cut(a, CutDecision.accepted),
        cut(b, CutDecision.accepted),
      ]);
      expect(
        kept.map((s) => s.origin),
        everyElement(SegmentOrigin.proposedAccepted),
      );
      final moved = planSegments(w, [
        cut(a, CutDecision.accepted, to: a + 2000000),
        cut(b, CutDecision.accepted),
      ]);
      expect(moved.map((s) => s.origin), [
        SegmentOrigin.proposedEdited,
        SegmentOrigin.proposedEdited,
        SegmentOrigin.proposedAccepted,
      ]);
      final merged = planSegments(w, [
        cut(a, CutDecision.discarded),
        cut(b, CutDecision.accepted),
      ]);
      expect(merged.map((s) => s.origin), [
        SegmentOrigin.proposedEdited,
        SegmentOrigin.proposedAccepted,
      ]);
      expect(merged.first.endUs, _started + b);
      expect(
        () => planSegments(w, [cut(a, CutDecision.pending)]),
        throwsArgumentError,
      );
      expect(
        () => planSegments(w, [
          cut(b, CutDecision.accepted),
          cut(a, CutDecision.accepted),
        ]),
        throwsArgumentError,
      );
    });
  });

  group('segment_origin en el almacenamiento y la exportación', () {
    late Directory temp;
    late ResearchStore store;
    setUp(() async {
      temp = await Directory.systemTemp.createTemp('navi-phase2-');
      store = ResearchStore(Directory('${temp.path}/fusion_research'));
    });
    tearDown(() => temp.delete(recursive: true));

    test(
      'se guarda, viaja en la anotación y se exporta como metadata',
      () async {
        await ex.writeSession(store, 'session', [
          p1.empty(),
          p1.empty(),
          p1.empty(),
        ]);
        final s = await store.createSegment(
          sessionId: 'session',
          segmentId: 'seg_001',
          startUs: ex.startedUs,
          endUs: ex.startedUs + 2000000,
          origin: SegmentOrigin.proposedEdited,
        );
        await ex.segment(store, 'session', 'manual', 2, 3.5);
        final read = await store.segments('session');
        expect(read.map((x) => x.origin), [
          SegmentOrigin.proposedEdited,
          SegmentOrigin.manual,
        ]);
        await store.saveAnnotation(p1.annotate(s, 'ann_a', p1.labels(.5)));
        expect(
          (await store.annotations('session')).single.segment.origin,
          SegmentOrigin.proposedEdited,
        );
        final result = await ResearchExporter(
          store,
          Directory('${temp.path}/exports'),
        ).export('session');
        final lines = File(
          '${result.directory.path}/segments.jsonl',
        ).readAsLinesSync();
        expect(lines.map((l) => (jsonDecode(l) as Map)['segment_origin']), [
          'proposed_edited',
          'manual',
        ]);
        expect(
          File('${result.directory.path}/capture.jsonl').readAsStringSync(),
          isNot(contains('segment_origin')),
        );
      },
    );

    test('un segmento anterior sin segment_origin se sigue leyendo', () {
      final j = p1.annotate(rmSegment(), 'a', p1.labels(.5)).segment.toJson()
        ..remove('segment_origin');
      expect(ResearchSegment.fromJson(j).origin, isNull);
      expect(
        () => ResearchSegment.fromJson({...j, 'segment_origin': 'auto'}),
        throwsFormatException,
      );
    });
  });

  group('grabador de recortes y Modo Investigación son excluyentes', () {
    late Directory temp;
    late ResearchStore store;
    late TrafficLightFieldRecorder field;
    var us = 1000000;
    ResearchController controller() => ResearchController(
      store,
      automaticSampling: false,
      fieldRecorder: field,
      clockFactory: () => FusionClock(
        monotonicUs: () => us,
        utcNow: () => DateTime.utc(2026, 10, 30),
      ),
    );
    setUp(() async {
      temp = await Directory.systemTemp.createTemp('navi-exclusive-');
      store = ResearchStore(Directory('${temp.path}/fusion_research'));
      field = TrafficLightFieldRecorder(
        root: () async => Directory('${temp.path}/field'),
      );
    });
    tearDown(() async {
      await field.stop();
      await temp.delete(recursive: true);
    });

    test(
      'con el grabador encendido no se crea ni se inicia una captura',
      () async {
        final c = controller();
        await field.start();
        await expectLater(
          c.createSession(scenarioId: 'scenario', leakageGroupId: 'group'),
          throwsA(isA<ExclusiveModeError>()),
        );
        expect(c.session, isNull);
        await field.stop();
        await c.createSession(scenarioId: 'scenario', leakageGroupId: 'group');
        expect(c.state, ResearchCaptureState.ready);
        c.dispose();
      },
    );

    test('con una sesión abierta el grabador no enciende', () async {
      final c = controller();
      await c.createSession(scenarioId: 'scenario', leakageGroupId: 'group');
      expect(field.researchCaptureActive.value, isTrue);
      await expectLater(field.start(), throwsA(isA<ExclusiveModeError>()));
      expect(field.enabled.value, isFalse);
      await c.start();
      us += 1000000;
      await c.stop();
      // Detenida pero aún en pantalla: sigue bloqueado hasta salir.
      expect(field.researchCaptureActive.value, isTrue);
      await c.close();
      c.dispose();
      expect(field.researchCaptureActive.value, isFalse);
      await field.start();
      expect(field.enabled.value, isTrue);
    });

    test('la captura registra que el grabador estaba apagado', () async {
      final c = controller();
      await c.createSession(scenarioId: 'scenario', leakageGroupId: 'group');
      await c.start();
      expect(c.sample(), isTrue);
      us += 1000000;
      await c.stop();
      final closure =
          jsonDecode(
                File(
                  '${store.sessionDirectory(c.session!.sessionId).path}/capture_conditions.json',
                ).readAsStringSync(),
              )
              as Map<String, dynamic>;
      expect(closure['traffic_light_field_recorder_active_at_start'], isFalse);
      await c.close();
      c.dispose();
    });
  });
}

ResearchSegment rmSegment() => ResearchSegment(
  segmentId: 'segment',
  sessionId: 'session',
  scenarioId: 'scenario',
  startUs: 100,
  endUs: 200,
  firstRecordId: 'first',
  lastRecordId: 'last',
  recordCount: 1,
  captureSha256: 'a' * 64,
  origin: SegmentOrigin.manual,
);
