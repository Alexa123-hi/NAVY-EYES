import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/services/fusion/fusion_feature_extractor.dart';
import 'package:navi_eyes/services/fusion/fusion_record.dart';
import 'package:navi_eyes/services/research/research_adjudication.dart';
import 'package:navi_eyes/services/research/research_annotation.dart';
import 'package:navi_eyes/services/research/research_annotation_guide.dart';
import 'package:navi_eyes/services/research/research_controller.dart';
import 'package:navi_eyes/services/research/research_evidence.dart';
import 'package:navi_eyes/services/research/research_note.dart';
import 'package:navi_eyes/services/research/research_provenance.dart';
import 'package:navi_eyes/services/research/research_store.dart';
import 'package:navi_eyes/services/research/research_time.dart';

import 'fusion_infrastructure_test.dart' as fx;

// Fixtures deterministas de prueba: no son datos de un piloto ni un dataset.
const sessionId = 'session';
const startedUs = 1000000, stoppedUs = 4000000;
final utc = DateTime.utc(2026, 10, 29);

/// Fila i a 1,2 s + i s (relativo: 0,2 / 1,2 / 2,2 s). [vectors] permite que
/// cada fila describa una escena distinta.
FusionRecord row(int i, FusionVector vector) => FusionRecord(
  recordId: 'record_$i',
  scenarioId: 'scenario',
  sessionId: sessionId,
  leakageGroupId: 'group',
  timestampUtc: utc,
  decisionUs: 1200000 + i * 1000000,
  vector: vector,
  modelVersions: researchModelVersions,
  collectionProtocolVersion: researchCaptureProtocolVersion,
  extractorSha256: researchExtractorSha256,
);

FusionVector empty() => fx.extract(fx.snapshot());
FusionVector personInFront() => fx.extract(
  fx.snapshot(
    yolo: fx.ok([
      fx.object('person', box: const Rect.fromLTWH(.4, .3, .2, .5)),
    ]),
    gps: fx.ok(fx.gpsValue()),
    navigation: fx.ok(fx.navValue()),
  ),
);

Future<ResearchSession> writeCapture(
  ResearchStore store,
  List<FusionVector> vectors,
) async {
  final session = ResearchSession(
    sessionId: sessionId,
    scenarioId: 'scenario',
    leakageGroupId: 'group',
    createdUtc: utc,
  );
  await store.createSession(session);
  final records = [for (var i = 0; i < vectors.length; i++) row(i, vectors[i])];
  await File(
    store.capturePath(sessionId),
  ).writeAsString(records.map((r) => r.toJsonLine()).join());
  await store.seal(
    session,
    startedUs: startedUs,
    stoppedUs: stoppedUs,
    written: records.length,
    dropped: 0,
    failed: 0,
    stopReason: 'operator_stop',
    healthy: true,
  );
  return session;
}

Map<String, double?> labels(double? v) => {
  for (final k in researchTargetNames) k: v,
};

ResearchAnnotation annotate(
  ResearchSegment s,
  String annotator,
  Map<String, double?> targets, {
  String? id,
  AnnotationStatus status = AnnotationStatus.finalised,
  String? reason,
  String? supersedes,
  int minute = 0,
  bool evidenceConsulted = false,
}) => ResearchAnnotation(
  annotationId: id ?? '${annotator}_$minute',
  segment: s,
  annotatorId: annotator,
  status: status,
  targets: targets,
  reasonCode: reason,
  supersedesId: supersedes,
  createdUtc: utc.add(Duration(minutes: minute)),
  evidenceConsulted: evidenceConsulted,
);

ResearchNote note(
  String id,
  int atUs,
  String text, {
  String? supersedes,
  bool retracted = false,
  int minute = 0,
}) => ResearchNote(
  noteId: id,
  sessionId: sessionId,
  authorId: 'observer',
  atUs: atUs,
  origin: ResearchNoteOrigin.live,
  text: text,
  retracted: retracted,
  supersedesId: supersedes,
  createdUtc: utc.add(Duration(minutes: minute)),
);

/// Claves que no pueden aparecer en ninguna estructura nueva (por token).
const forbiddenTokens = {
  'lat',
  'lng',
  'lon',
  'latitude',
  'longitude',
  'coordinates',
  'coordinate',
  'image',
  'photo',
  'video',
  'audio',
  'address',
  'query',
  'search',
  'polyline',
  'geometry',
};
const forbiddenKeys = {'destination', 'destination_name', 'route', 'place'};

void expectPrivate(Object? json) {
  void walk(Object? v) {
    if (v is Map) {
      for (final entry in v.entries) {
        final key = '${entry.key}'.toLowerCase();
        expect(forbiddenKeys, isNot(contains(key)), reason: key);
        for (final token in key.split('_')) {
          expect(forbiddenTokens, isNot(contains(token)), reason: key);
        }
        walk(entry.value);
      }
    } else if (v is List) {
      v.forEach(walk);
    }
  }

  walk(json);
}

void main() {
  group('tiempo relativo ↔ monotónico', () {
    test('lee mm:ss, m:ss, h:mm:ss y fracciones sin redondear', () {
      expect(parseSessionTime('00:35'), 35000000);
      expect(parseSessionTime('0:35'), 35000000);
      expect(parseSessionTime('02:10.5'), 130500000);
      expect(parseSessionTime('02:10,25'), 130250000);
      expect(parseSessionTime('1:02:03'), 3723000000);
      expect(parseSessionTime(' 00:00 '), 0);
    });

    for (final bad in [
      '',
      '35',
      '0:60',
      'abc',
      '-0:10',
      '00:35.1234',
      '1:60:00',
      '00:35s',
    ]) {
      test('rechaza «$bad» en vez de corregirlo', () {
        expect(() => parseSessionTime(bad), throwsFormatException);
      });
    }

    test('el formato trunca a décimas y la ida y vuelta es exacta', () {
      expect(formatSessionTime(0), '00:00.0');
      expect(formatSessionTime(12960000), '00:12.9');
      expect(formatSessionTime(130500000), '02:10.5');
      expect(formatSessionTime(3723000000), '1:02:03.0');
      for (final us in [0, 200000, 35000000, 130500000, 3599900000]) {
        expect(parseSessionTime(formatSessionTime(us)), us);
      }
    });

    test('la ventana convierte exactamente con el inicio de la captura', () {
      final w = SessionWindow(startedUs: startedUs, stoppedUs: stoppedUs);
      expect(w.toMonotonic(200000), 1200000);
      expect(w.toRelative(1200000), 200000);
      expect(w.durationUs, 3000000);
      expect(() => w.toRelative(startedUs - 1), throwsRangeError);
      expect(() => w.toMonotonic(-1), throwsRangeError);
    });
  });

  group('segmentos en tiempo relativo', () {
    late Directory temp;
    late ResearchStore store;
    setUp(() async {
      temp = await Directory.systemTemp.createTemp('navi-phase1-');
      store = ResearchStore(temp);
      await writeCapture(store, [empty(), personInFront(), empty()]);
    });
    tearDown(() => temp.delete(recursive: true));

    test('inicio incluido y fin excluido, con las filas exactas', () async {
      final c = await store.index(sessionId);
      final first = previewSegment(c, '00:00.2', '00:01.2');
      expect(first.records.map((r) => r.id), ['record_0']);
      expect((first.startUs, first.endUs), (1200000, 2200000));
      final all = previewSegment(c, '00:00', sessionEndKeyword);
      expect(all.records.map((r) => r.id), [
        'record_0',
        'record_1',
        'record_2',
      ]);
      expect(all.endUs, stoppedUs + 1);
      final s = await store.createSegment(
        sessionId: sessionId,
        segmentId: 'walk',
        startUs: all.startUs,
        endUs: all.endUs,
      );
      expect(
        (s.firstRecordId, s.lastRecordId, s.recordCount),
        ('record_0', 'record_2', 3),
      );
      expect(s.captureSha256, c.sha256);
    });

    test('inicio ≥ fin se rechaza', () async {
      final c = await store.index(sessionId);
      for (final (a, b) in [('00:02', '00:01'), ('00:01', '00:01')]) {
        expect(
          () => previewSegment(c, a, b),
          throwsA(
            isA<SegmentWindowException>().having(
              (e) => e.error,
              'error',
              SegmentWindowError.startNotBeforeEnd,
            ),
          ),
        );
      }
    });

    test(
      'un intervalo fuera de la sesión se rechaza (no se recorta)',
      () async {
        final c = await store.index(sessionId);
        for (final (a, b) in [
          ('00:01', '00:04'),
          ('00:05', sessionEndKeyword),
        ]) {
          expect(
            () => previewSegment(c, a, b),
            throwsA(
              isA<SegmentWindowException>().having(
                (e) => e.error,
                'error',
                SegmentWindowError.outsideSession,
              ),
            ),
          );
        }
        await expectLater(
          store.createSegment(
            sessionId: sessionId,
            segmentId: 'late',
            startUs: startedUs,
            endUs: stoppedUs + 2,
          ),
          throwsArgumentError,
        );
      },
    );

    test('un intervalo sin filas se rechaza', () async {
      final c = await store.index(sessionId);
      expect(
        () => previewSegment(c, '00:00', '00:00.1'),
        throwsA(
          isA<SegmentWindowException>().having(
            (e) => e.error,
            'error',
            SegmentWindowError.noRecords,
          ),
        ),
      );
    });

    test(
      'la evidencia corresponde exactamente a las filas del intervalo',
      () async {
        final only = await store.evidence(sessionId, 2200000, 3200000);
        expect(only.records.map((r) => r.recordId), ['record_1']);
        expect(only.records.single.time, '00:01.2');
        expect(
          only.records.single.objects.single.describe,
          'persona ×1 (frente)',
        );
        expect(only.records.single.navigationActive, isTrue);
        final all = await store.evidence(sessionId, startedUs, stoppedUs + 1);
        expect(all.records.map((r) => r.recordId), [
          'record_0',
          'record_1',
          'record_2',
        ]);
        final changes = [
          for (final c in all.changes) '${c.time} ${c.description}',
        ];
        expect(changes, contains('00:01.2 aparece persona (frente)'));
        expect(changes, contains('00:02.2 deja de verse persona (frente)'));
        expect(all.okFraction['YOLO'], closeTo(1 / 3, 1e-9));
        expect(evidenceDisclaimer, contains('no una etiqueta'));
      },
    );

    test('la evidencia no escribe archivos ni propone targets', () async {
      final before = temp.listSync(recursive: true).map((e) => e.path).toSet();
      final e = await store.evidence(sessionId, startedUs, stoppedUs + 1);
      final after = temp.listSync(recursive: true).map((e) => e.path).toSet();
      expect(after, before);
      final json = jsonEncode(e.toJson());
      for (final target in researchTargetNames) {
        expect(json, isNot(contains(target)));
      }
    });
  });

  group('notas del observador', () {
    late Directory temp;
    late ResearchStore store;
    setUp(() async {
      temp = await Directory.systemTemp.createTemp('navi-notes-');
      store = ResearchStore(temp);
      await writeCapture(store, [empty(), personInFront(), empty()]);
    });
    tearDown(() => temp.delete(recursive: true));

    test(
      'una nota entra en la evidencia de su intervalo y no en otro',
      () async {
        await store.saveNote(
          note('n1', 2300000, 'Persona aparece al frente y se aproxima.'),
        );
        final inside = await store.evidence(sessionId, 2200000, 3200000);
        expect(
          inside.notes.single.text,
          'Persona aparece al frente y se aproxima.',
        );
        final outside = await store.evidence(sessionId, 1200000, 2200000);
        expect(outside.notes, isEmpty);
        // La captura sigue intacta: la nota vive en su propio archivo.
        final c = await store.index(sessionId);
        expect(c.records, hasLength(3));
        expect(File('${temp.path}/session/notes/n1.json').existsSync(), isTrue);
      },
    );

    test('una nota fuera de la sesión cerrada se rechaza', () async {
      await expectLater(
        store.saveNote(note('n1', stoppedUs + 1, 'Tarde.')),
        throwsArgumentError,
      );
      await expectLater(
        store.saveNote(note('n2', startedUs - 1, 'Temprano.')),
        throwsArgumentError,
      );
    });

    test(
      'corregir y retirar crean revisiones; no se pierde la anterior',
      () async {
        await store.saveNote(note('n1', 2300000, 'Persona al frente.'));
        await store.saveNote(
          note(
            'n2',
            2400000,
            'Persona al frente, se aproxima.',
            supersedes: 'n1',
            minute: 1,
          ),
        );
        expect(currentNotes(await store.notes(sessionId)).single.noteId, 'n2');
        await expectLater(
          store.saveNote(
            note('n3', 2400000, 'Otra versión.', supersedes: 'n1', minute: 2),
          ),
          throwsArgumentError,
        );
        await store.saveNote(
          note('n4', 2400000, '', supersedes: 'n2', retracted: true, minute: 3),
        );
        expect(currentNotes(await store.notes(sessionId)), isEmpty);
        expect((await store.notes(sessionId)).map((n) => n.noteId), [
          'n1',
          'n2',
          'n4',
        ]);
      },
    );

    for (final (text, why) in [
      ('Persona en 4.60971,-74.08175', 'coordenadas'),
      ('Frente a Calle 45 # 12-30', 'dirección'),
      ('Llamar al 3001234567', 'teléfono'),
      ('Escribir a alguien@correo.com', 'correo'),
      ('Ver www.ejemplo.com', 'enlace'),
      ('Dos\nlíneas', 'saltos de línea'),
      ('', 'vacía'),
    ]) {
      test('una nota con $why se rechaza', () {
        expect(noteTextProblem(text), isNotNull);
        expect(() => note('n', 2300000, text), throwsArgumentError);
      });
    }

    test('una nota normal se acepta tal cual', () {
      expect(
        noteTextProblem('Persona aparece al frente y se aproxima.'),
        isNull,
      );
      expect(
        noteTextProblem('Bicicleta cruza por la izquierda, 2 personas.'),
        isNull,
      );
    });

    test('sin grabación no se marca ninguna nota en vivo', () {
      final controller = ResearchController(store);
      expect(controller.markNoteTime(), isNull);
      controller.dispose();
    });
  });

  group('null, cero y escala', () {
    final s = ResearchSegment(
      segmentId: 'segment',
      sessionId: sessionId,
      scenarioId: 'scenario',
      startUs: startedUs,
      endUs: stoppedUs + 1,
      firstRecordId: 'record_0',
      lastRecordId: 'record_2',
      recordCount: 3,
      captureSha256: 'a' * 64,
    );

    test('null sigue siendo «sin evaluar»: FINAL con un null se rechaza', () {
      final partial = labels(.5)..['navigation_urgency'] = null;
      expect(() => annotate(s, 'a', partial), throwsArgumentError);
      final pending = annotate(
        s,
        'a',
        partial,
        status: AnnotationStatus.pending,
        reason: 'uncertain_recall',
      );
      final back = ResearchAnnotation.fromJson(
        jsonDecode(jsonEncode(pending.toJson())) as Map<String, dynamic>,
      );
      expect(back.targets['navigation_urgency'], isNull);
      expect(back.eligibleForTraining, isFalse);
    });

    test('cero es una etiqueta humana válida y no se confunde con null', () {
      final zero = annotate(s, 'a', labels(0));
      expect(zero.eligibleForTraining, isTrue);
      final back = ResearchAnnotation.fromJson(
        jsonDecode(jsonEncode(zero.toJson())) as Map<String, dynamic>,
      );
      expect(back.targets.values, everyElement(0.0));
      expect(back.targets.values, everyElement(isNotNull));
    });

    test('solo {0, .25, .5, .75, 1} en anotaciones y adjudicaciones', () {
      expect(researchTargetValues, [0, .25, .5, .75, 1]);
      for (final bad in [.1, .3, .6, -.25, 1.25, double.nan]) {
        expect(() => annotate(s, 'a', labels(bad)), throwsArgumentError);
        expect(
          () => ResearchAdjudication(
            adjudicationId: 'adj',
            segment: s,
            adjudicatorId: 'c',
            status: AdjudicationStatus.resolved,
            reviewedAnnotationIds: const ['x', 'y'],
            targets: labels(bad),
            createdUtc: utc,
          ),
          throwsArgumentError,
        );
      }
    });

    test('la guía cubre los cinco niveles y los tres canales', () {
      expect([for (final l in guideLevels) l.value], researchTargetValues);
      expect([
        for (final c in guideChannels) ...c.targets,
      ], researchTargetNames);
      for (final c in guideChannels) {
        expect(c.examples, hasLength(5));
      }
      expect(guideZeroRule, contains('no evaluado'));
      expect(guideIndependence, contains('relevante'));
    });
  });

  group('dos anotadores y adjudicación', () {
    late Directory temp;
    late ResearchStore store;
    late ResearchSegment s;
    setUp(() async {
      temp = await Directory.systemTemp.createTemp('navi-agreement-');
      store = ResearchStore(temp);
      await writeCapture(store, [empty(), personInFront(), empty()]);
      s = await store.createSegment(
        sessionId: sessionId,
        segmentId: 'segment',
        startUs: startedUs,
        endUs: stoppedUs + 1,
      );
    });
    tearDown(() => temp.delete(recursive: true));

    test('dos anotadores anotan sin sobrescribirse', () async {
      final a = annotate(s, 'ann_a', labels(.5));
      await store.saveAnnotation(a);
      final aFile = File(
        '${temp.path}/session/annotations/${a.annotationId}.json',
      );
      final aBytes = aFile.readAsStringSync();
      await store.saveAnnotation(annotate(s, 'ann_b', labels(.75)));
      expect(aFile.readAsStringSync(), aBytes);
      final current = await store.currentAnnotations(sessionId);
      expect(current.map((x) => x.annotatorId).toSet(), {'ann_a', 'ann_b'});
      // B no puede revisar la cadena de A.
      await expectLater(
        store.saveAnnotation(
          annotate(
            s,
            'ann_b',
            labels(.5),
            id: 'b2',
            supersedes: a.annotationId,
            minute: 1,
          ),
        ),
        throwsArgumentError,
      );
    });

    test('diferencias ≤ 0,25 son acuerdo; nunca se promedian', () async {
      await store.saveAnnotation(annotate(s, 'ann_a', labels(.5)));
      await store.saveAnnotation(annotate(s, 'ann_b', labels(.75)));
      final review = await store.review(sessionId, 'segment');
      expect(review.status, SegmentReviewStatus.agreed);
      expect(review.agreement.discrepancies, isEmpty);
      expect(review.agreement.differences, hasLength(6));
      expect(review.adjudication, isNull);
    });

    test('una diferencia > 0,25 queda pendiente de adjudicación', () async {
      await store.saveAnnotation(annotate(s, 'ann_a', labels(.5)));
      await store.saveAnnotation(
        annotate(s, 'ann_b', labels(.5)..['object_urgency'] = 1),
      );
      final review = await store.review(sessionId, 'segment');
      expect(review.status, SegmentReviewStatus.needsAdjudication);
      expect(review.agreement.discrepancies.single.target, 'object_urgency');
      expect(review.agreement.discrepancies.single.difference, .5);
    });

    test('con un solo FINAL no hay comparación posible', () async {
      await store.saveAnnotation(annotate(s, 'ann_a', labels(.5)));
      await store.saveAnnotation(
        annotate(
          s,
          'ann_b',
          labels(null),
          status: AnnotationStatus.pending,
          reason: 'needs_review',
        ),
      );
      final review = await store.review(sessionId, 'segment');
      expect(review.status, SegmentReviewStatus.insufficientAnnotators);
      expect(review.agreement.notFinal.single.annotatorId, 'ann_b');
    });

    test(
      'la adjudicación cita las FINAL vigentes y caduca si cambian',
      () async {
        final a = annotate(s, 'ann_a', labels(0));
        final b = annotate(s, 'ann_b', labels(1));
        await store.saveAnnotation(a);
        await store.saveAnnotation(b);
        final pending = await store.review(sessionId, 'segment');
        ResearchAdjudication adjudication({
          required List<String> ids,
          String id = 'adj1',
          String? supersedes,
          int minute = 5,
        }) => ResearchAdjudication(
          adjudicationId: id,
          segment: s,
          adjudicatorId: 'adjudicator',
          status: AdjudicationStatus.resolved,
          reviewedAnnotationIds: ids,
          targets: labels(.5),
          supersedesId: supersedes,
          createdUtc: utc.add(Duration(minutes: minute)),
        );
        await expectLater(
          store.saveAdjudication(adjudication(ids: [a.annotationId, 'other'])),
          throwsArgumentError,
        );
        await store.saveAdjudication(
          adjudication(ids: pending.agreement.finalIds),
        );
        expect(
          (await store.review(sessionId, 'segment')).status,
          SegmentReviewStatus.adjudicated,
        );
        // B revisa su juicio: la adjudicación ya no cita las FINAL vigentes.
        await store.saveAnnotation(
          annotate(
            s,
            'ann_b',
            labels(1)..['object_relevance'] = .75,
            id: 'b2',
            supersedes: b.annotationId,
            minute: 10,
          ),
        );
        final stale = await store.review(sessionId, 'segment');
        expect(stale.status, SegmentReviewStatus.needsAdjudication);
        expect(stale.adjudicationCurrent, isFalse);
        // Una nueva adjudicación debe citar la anterior.
        await expectLater(
          store.saveAdjudication(
            adjudication(ids: stale.agreement.finalIds, id: 'adj2', minute: 11),
          ),
          throwsArgumentError,
        );
        await store.saveAdjudication(
          adjudication(
            ids: stale.agreement.finalIds,
            id: 'adj2',
            supersedes: 'adj1',
            minute: 11,
          ),
        );
        expect(
          (await store.review(sessionId, 'segment')).status,
          SegmentReviewStatus.adjudicated,
        );
        // La trazabilidad se conserva: todas las revisiones siguen en disco.
        expect(
          (await store.annotations(sessionId)).map((x) => x.annotationId),
          [a.annotationId, b.annotationId, 'b2'],
        );
        expect(
          (await store.adjudications(sessionId)).map((x) => x.supersedesId),
          [null, 'adj1'],
        );
      },
    );

    test('no se adjudica un segmento sin discrepancias', () async {
      final a = annotate(s, 'ann_a', labels(.5));
      final b = annotate(s, 'ann_b', labels(.5));
      await store.saveAnnotation(a);
      await store.saveAnnotation(b);
      await expectLater(
        store.saveAdjudication(
          ResearchAdjudication(
            adjudicationId: 'adj',
            segment: s,
            adjudicatorId: 'c',
            status: AdjudicationStatus.resolved,
            reviewedAnnotationIds: [a.annotationId, b.annotationId],
            targets: labels(.5),
            createdUtc: utc.add(const Duration(minutes: 5)),
          ),
        ),
        throwsArgumentError,
      );
    });

    test(
      'las filas de acuerdo quedan listas para alfa de Krippendorff',
      () async {
        await store.saveAnnotation(annotate(s, 'ann_a', labels(.25)));
        await store.saveAnnotation(annotate(s, 'ann_b', labels(.5)));
        final rows = reliabilityRows(await store.currentAnnotations(sessionId));
        expect(rows, hasLength(12));
        expect(rows.first.keys, [
          'session_id',
          'segment_id',
          'annotator_id',
          'annotation_id',
          'target',
          'value',
        ]);
      },
    );
  });

  group('privacidad de las estructuras nuevas', () {
    test(
      'notas, adjudicaciones, evidencia y filas sin datos privados',
      () async {
        final temp = await Directory.systemTemp.createTemp('navi-privacy-');
        try {
          final store = ResearchStore(temp);
          await writeCapture(store, [empty(), personInFront(), empty()]);
          final s = await store.createSegment(
            sessionId: sessionId,
            segmentId: 'segment',
            startUs: startedUs,
            endUs: stoppedUs + 1,
          );
          await store.saveNote(note('n1', 2300000, 'Persona al frente.'));
          final e = await store.evidence(sessionId, startedUs, stoppedUs + 1);
          expectPrivate(e.toJson());
          expectPrivate(note('n1', 2300000, 'Persona al frente.').toJson());
          expectPrivate(
            ResearchAdjudication(
              adjudicationId: 'adj',
              segment: s,
              adjudicatorId: 'c',
              status: AdjudicationStatus.excluded,
              reviewedAnnotationIds: const ['x', 'y'],
              targets: labels(null),
              reasonCode: 'needs_review',
              createdUtc: utc,
            ).toJson(),
          );
          expectPrivate(reliabilityRows([annotate(s, 'a', labels(.5))]));
          // Ningún archivo de la sesión guarda la posición (el fixture usa
          // latitud/longitud 0 en memoria) ni medios.
          for (final f in temp.listSync(recursive: true).whereType<File>()) {
            expect(f.path, anyOf(endsWith('.json'), endsWith('.jsonl')));
            for (final line in f.readAsLinesSync()) {
              expectPrivate(jsonDecode(line));
            }
          }
        } finally {
          await temp.delete(recursive: true);
        }
      },
    );

    test('las sesiones de un formato anterior no rompen la lista', () async {
      final temp = await Directory.systemTemp.createTemp('navi-legacy-');
      try {
        final store = ResearchStore(temp);
        await writeCapture(store, [empty()]);
        final legacy = Directory('${temp.path}/legacy')..createSync();
        File('${legacy.path}/session.json').writeAsStringSync(
          jsonEncode({
            'session_id': 'legacy',
            'scenario_id': 'scenario',
            'leakage_group_id': 'group',
            'created_utc': utc.toIso8601String(),
            'capture_protocol_version': 'navi_research_capture_v1',
          }),
        );
        final sessions = await store.sessions();
        expect(sessions.map((x) => x.sessionId), [sessionId]);
        expect(store.incompatibleSessions, ['legacy']);
        expect(legacy.existsSync(), isTrue);
      } finally {
        await temp.delete(recursive: true);
      }
    });
  });
}
