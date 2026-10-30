import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/screens/research_annotation_screen.dart';
import 'package:navi_eyes/services/fusion/fusion_schema.dart';
import 'package:navi_eyes/services/research/research_adjudication.dart';
import 'package:navi_eyes/services/research/research_annotation.dart';
import 'package:navi_eyes/services/research/research_export.dart';
import 'package:navi_eyes/services/research/research_store.dart';

import 'research_export_test.dart' as ex;
import 'research_mode_test.dart' as rm;
import 'research_phase1_test.dart' as p1;

// TEST DATA: anotaciones sintéticas; nunca un dataset real ni un resultado.

ResearchAnnotation pending(ResearchSegment s, String who, {String? id}) =>
    p1.annotate(
      s,
      who,
      p1.labels(null),
      id: id,
      status: AnnotationStatus.pending,
      reason: 'needs_review',
    );

ResearchAnnotation excluded(ResearchSegment s, String who, {String? id}) =>
    p1.annotate(
      s,
      who,
      p1.labels(null),
      id: id,
      status: AnnotationStatus.excluded,
      reason: 'protocol_violation',
    );

void main() {
  group('comparación: tercer anotador y varios FINAL', () {
    final s = rm.segment();
    SegmentAgreement compare(List<ResearchAnnotation> current) =>
        compareAnnotations(s.segmentId, current);

    test('un tercero PENDING o EXCLUDED no invalida el acuerdo de A y B', () {
      final a = compare([
        p1.annotate(s, 'ann_a', p1.labels(.5)),
        p1.annotate(s, 'ann_b', p1.labels(.75)),
        pending(s, 'ann_c'),
        excluded(s, 'ann_d'),
      ]);
      expect(a.baseStatus, SegmentReviewStatus.agreed);
      expect(a.finals.map((f) => f.annotatorId), ['ann_a', 'ann_b']);
      // Trazabilidad: siguen visibles, pero no se comparan.
      expect(a.notFinal.map((f) => f.annotatorId), ['ann_c', 'ann_d']);
      expect(a.finalIds, ['ann_a_0', 'ann_b_0']);
    });

    test('tres FINAL: el límite 0,25 está incluido', () {
      final a = compare([
        p1.annotate(s, 'ann_a', p1.labels(.5)),
        p1.annotate(s, 'ann_b', p1.labels(.75)),
        p1.annotate(s, 'ann_c', p1.labels(.5)),
      ]);
      expect(a.baseStatus, SegmentReviewStatus.agreed);
      expect(a.differences, hasLength(3 * 6));
    });

    test('max − min > 0,25 entre tres FINAL exige adjudicación', () {
      final a = compare([
        p1.annotate(s, 'ann_a', p1.labels(.25)),
        p1.annotate(s, 'ann_b', p1.labels(.5)),
        p1.annotate(s, 'ann_c', p1.labels(.75)),
      ]);
      expect(a.baseStatus, SegmentReviewStatus.needsAdjudication);
      expect(
        a.discrepancies.map((d) => '${d.annotatorA}-${d.annotatorB}').toSet(),
        {'ann_a-ann_c'},
      );
    });

    test('evidence_consulted no cambia la comparación', () {
      final plain = compare([
        p1.annotate(s, 'ann_a', p1.labels(.5)),
        p1.annotate(s, 'ann_b', p1.labels(.75)),
      ]);
      final flagged = compare([
        p1.annotate(s, 'ann_a', p1.labels(.5), evidenceConsulted: true),
        p1.annotate(s, 'ann_b', p1.labels(.75)),
      ]);
      expect(flagged.baseStatus, plain.baseStatus);
      expect(
        flagged.differences.map((d) => d.difference),
        plain.differences.map((d) => d.difference),
      );
    });
  });

  group('evidence_consulted en la anotación v2', () {
    final s = rm.segment();

    test('v2 lo exige; v1 no lo tenía', () {
      expect(annotationProtocolVersion, 'navi_fusion_human_5level_v2');
      expect(
        () => ResearchAnnotation(
          annotationId: 'x',
          segment: s,
          annotatorId: 'ann_a',
          status: AnnotationStatus.finalised,
          targets: p1.labels(.5),
          createdUtc: p1.utc,
          evidenceConsulted: null,
        ),
        throwsArgumentError,
      );
      expect(
        () => ResearchAnnotation(
          annotationId: 'x',
          segment: s,
          annotatorId: 'ann_a',
          status: AnnotationStatus.finalised,
          targets: p1.labels(.5),
          createdUtc: p1.utc,
          evidenceConsulted: false,
          protocolVersion: legacyAnnotationProtocolVersion,
        ),
        throwsArgumentError,
      );
    });

    test('JSON: v2 conserva true/false; v1 se lee con null', () {
      for (final flag in [true, false]) {
        final a = p1.annotate(
          s,
          'ann_a',
          p1.labels(0),
          evidenceConsulted: flag,
        );
        final j = jsonDecode(jsonEncode(a.toJson())) as Map<String, dynamic>;
        expect(j['evidence_consulted'], flag);
        expect(ResearchAnnotation.fromJson(j).evidenceConsulted, flag);
        // Los targets no cambian por el campo (0 sigue siendo 0).
        expect(ResearchAnnotation.fromJson(j).targets, p1.labels(0));
      }
      final legacy =
          jsonDecode(
                  jsonEncode(p1.annotate(s, 'ann_a', p1.labels(.5)).toJson()),
                )
                as Map<String, dynamic>
            ..remove('evidence_consulted')
            ..['protocol_version'] = legacyAnnotationProtocolVersion;
      final read = ResearchAnnotation.fromJson(legacy);
      expect(read.evidenceConsulted, isNull);
      expect(read.toJson().containsKey('evidence_consulted'), isFalse);
      expect(
        () => ResearchAnnotation.fromJson({
          ...legacy,
          'evidence_consulted': false,
        }),
        throwsA(anything),
      );
    });

    test(
      'solo metadata: no entra en el vector de 308 ni en la captura',
      () async {
        final temp = await Directory.systemTemp.createTemp('navi-evidence-');
        addTearDown(() => temp.delete(recursive: true));
        final store = ResearchStore(Directory('${temp.path}/fusion_research'));
        await ex.writeSession(store, 'session', [
          p1.personInFront(),
          p1.empty(),
        ]);
        final seg = await ex.segment(store, 'session', 'seg', 0, 2.5);
        await store.saveAnnotation(
          p1.annotate(seg, 'ann_a', p1.labels(.5), evidenceConsulted: true),
        );
        await store.saveAnnotation(p1.annotate(seg, 'ann_b', p1.labels(.5)));
        // Una anotación nueva con el protocolo antiguo no se guarda.
        final legacy = ResearchAnnotation(
          annotationId: 'old',
          segment: seg,
          annotatorId: 'ann_c',
          status: AnnotationStatus.finalised,
          targets: p1.labels(.5),
          createdUtc: p1.utc,
          evidenceConsulted: null,
          protocolVersion: legacyAnnotationProtocolVersion,
        );
        await expectLater(store.saveAnnotation(legacy), throwsArgumentError);

        final result = await ResearchExporter(
          store,
          Directory('${temp.path}/fusion_exports'),
        ).export('session');
        final dir = result.directory.path;
        final rows = File('$dir/capture.jsonl')
            .readAsLinesSync()
            .map((l) => jsonDecode(l) as Map<String, dynamic>)
            .toList();
        for (final r in rows) {
          expect(r['features'], hasLength(fusionFeatureCount));
          expect(r['availability_masks'], hasLength(fusionFeatureCount));
          expect(r['component_status_masks'], hasLength(42));
          expect(
            (r['features'] as List).length +
                (r['availability_masks'] as List).length +
                (r['component_status_masks'] as List).length,
            308,
          );
          expect(jsonEncode(r), isNot(contains('evidence')));
        }
        final annotations = File('$dir/annotations.jsonl')
            .readAsLinesSync()
            .map((l) => jsonDecode(l) as Map<String, dynamic>)
            .toList();
        expect(
          {
            for (final a in annotations)
              a['annotation_id']: a['evidence_consulted'],
          },
          {'ann_a_0': true, 'ann_b_0': false},
        );
        expect(
          result.manifest['annotation_protocol_version'],
          annotationProtocolVersion,
        );
      },
    );
  });

  group('independencia del adjudicador', () {
    late Directory temp;
    late ResearchStore store;
    late ResearchSegment seg;
    setUp(() async {
      temp = await Directory.systemTemp.createTemp('navi-adjudicator-');
      store = ResearchStore(Directory('${temp.path}/fusion_research'));
      await ex.writeSession(store, 'session', [p1.empty(), p1.empty()]);
      seg = await ex.segment(store, 'session', 'seg', 0, 2.5);
      await store.saveAnnotation(p1.annotate(seg, 'ann_a', p1.labels(0)));
      await store.saveAnnotation(p1.annotate(seg, 'ann_b', p1.labels(1)));
      await store.saveAnnotation(pending(seg, 'ann_c'));
      await store.saveAnnotation(excluded(seg, 'ann_d'));
      // ann_e tuvo una FINAL y su revisión vigente es EXCLUDED.
      await store.saveAnnotation(p1.annotate(seg, 'ann_e', p1.labels(.5)));
      await store.saveAnnotation(
        p1.annotate(
          seg,
          'ann_e',
          p1.labels(null),
          id: 'ann_e_1',
          status: AnnotationStatus.excluded,
          reason: 'protocol_violation',
          supersedes: 'ann_e_0',
          minute: 1,
        ),
      );
    });
    tearDown(() => temp.delete(recursive: true));

    Future<void> adjudicate(String who, AdjudicatorRole role) async {
      final review = await store.review('session', 'seg');
      expect(
        review.agreement.baseStatus,
        SegmentReviewStatus.needsAdjudication,
      );
      await store.saveAdjudication(
        ResearchAdjudication(
          adjudicationId: 'adj_$who',
          segment: seg,
          adjudicatorId: who,
          adjudicatorRole: role,
          status: AdjudicationStatus.resolved,
          reviewedAnnotationIds: review.agreement.finalIds,
          targets: p1.labels(.5),
          createdUtc: p1.utc.add(const Duration(minutes: 5)),
        ),
      );
    }

    for (final who in ['ann_a', 'ann_c', 'ann_d', 'ann_e']) {
      test('$who anotó el segmento: solo como ANNOTATOR_EXCEPTION', () async {
        await expectLater(
          adjudicate(who, AdjudicatorRole.independent),
          throwsArgumentError,
        );
        await adjudicate(who, AdjudicatorRole.annotatorException);
        final saved = (await store.adjudications('session')).single;
        expect(saved.adjudicatorId, who);
        expect(saved.toJson()['adjudicator_role'], 'ANNOTATOR_EXCEPTION');
        // Las anotaciones no se tocan.
        expect(await store.annotations('session'), hasLength(6));
      });
    }

    test('quien nunca anotó el segmento es independiente', () async {
      await expectLater(
        adjudicate('judge', AdjudicatorRole.annotatorException),
        throwsArgumentError,
      );
      await adjudicate('judge', AdjudicatorRole.independent);
      expect(
        (await store.adjudications('session')).single.adjudicatorRole,
        AdjudicatorRole.independent,
      );
    });
  });

  testWidgets(
    'la evidencia empieza cerrada y evidence_consulted registra si se abrió',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 4000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final temp = await tester.runAsync(
        () => Directory.systemTemp.createTemp('navi-evidence-ui-'),
      );
      final store = ResearchStore(Directory('${temp!.path}/fusion_research'));
      await tester.runAsync(() => rm.writeCapture(store));
      await tester.runAsync(
        () => store.createSegment(
          sessionId: 'session',
          segmentId: 'segment',
          startUs: 1200000,
          endUs: 3200001,
        ),
      );
      Future<void> settle() async {
        for (var i = 0; i < 100; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await tester.pump();
          if (find.byType(LinearProgressIndicator).evaluate().isEmpty) break;
        }
        await tester.pumpAndSettle();
      }

      Future<void> tapVisible(Finder f) async {
        await tester.ensureVisible(f);
        await tester.pumpAndSettle();
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      Future<void> saveFinal() async {
        for (final name in researchTargetNames) {
          await tapVisible(
            find.widgetWithText(DropdownButtonFormField<double>, name),
          );
          await tester.tap(find.text('0.50 — media').last);
          await tester.pumpAndSettle();
        }
        await tapVisible(
          find.byType(DropdownButtonFormField<AnnotationStatus>),
        );
        await tester.tap(find.text('FINAL').last);
        await tester.pumpAndSettle();
        final save = find.text('Guardar anotación humana');
        await tester.ensureVisible(save);
        await tester.pumpAndSettle();
        // Guardar muestra una barra animada: se espera con tiempo real.
        await tester.tap(save);
        await settle();
      }

      await tester.pumpWidget(
        MaterialApp(
          home: ResearchAnnotationScreen(store: store, sessionId: 'session'),
        ),
      );
      await settle();
      await tester.tap(find.byType(CheckboxListTile).first);
      await tester.pumpAndSettle();
      await tapVisible(find.byType(DropdownButtonFormField<String>).first);
      await tester.tap(
        find.text('segment · 00:00.2–00:02.2 · 3 registros').last,
      );
      await settle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Identificador anónimo del anotador'),
        'ann_a',
      );
      await tester.pumpAndSettle();

      // Primera impresión: la evidencia está cerrada y no se ha consultado.
      expect(find.textContaining('Fuentes con datos'), findsNothing);
      expect(find.textContaining('Evidencia consultada: no'), findsOneWidget);
      await saveFinal();
      var saved = await tester.runAsync(() => store.annotations('session'));
      expect(saved!.single.status, AnnotationStatus.finalised);
      expect(saved.single.evidenceConsulted, isFalse);
      expect(saved.single.targets, p1.labels(.5));

      // Abrir la evidencia antes de confirmar: la revisión registra true y
      // las seis etiquetas siguen siendo las que eligió la persona.
      await tapVisible(find.textContaining('Evidencia 00:00.2'));
      expect(find.textContaining('Fuentes con datos'), findsOneWidget);
      expect(find.textContaining('Evidencia consultada: sí'), findsOneWidget);
      await saveFinal();
      saved = await tester.runAsync(() => store.annotations('session'));
      expect(saved, hasLength(2));
      expect(saved!.last.evidenceConsulted, isTrue);
      expect(saved.last.supersedesId, saved.first.annotationId);
      expect(saved.last.targets, p1.labels(.5));

      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await tester.runAsync(() => temp.delete(recursive: true));
    },
  );
}
