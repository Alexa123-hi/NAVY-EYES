import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/screens/research_annotation_screen.dart';
import 'package:navi_eyes/services/research/research_annotation.dart';
import 'package:navi_eyes/services/research/research_store.dart';
import 'package:navi_eyes/services/research/segment_proposal.dart';

import 'research_export_test.dart' as ex;
import 'research_phase1_test.dart' as p1;

// TEST DATA: sesiones sintéticas para probar la pantalla.

void main() {
  late Directory temp;
  late ResearchStore store;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 100; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      if (find.byType(LinearProgressIndicator).evaluate().isEmpty) break;
    }
    await tester.pumpAndSettle();
  }

  Future<void> tapVisible(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  /// Espera (en tiempo real) a que aparezca [f]: hay lecturas sin barra.
  Future<void> waitFor(WidgetTester tester, Finder f) async {
    for (var i = 0; i < 100 && f.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
  }

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 6000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: ResearchAnnotationScreen(store: store, sessionId: 'session'),
      ),
    );
    await settle(tester);
    await tester.tap(find.byType(CheckboxListTile).first);
    await tester.pumpAndSettle();
  }

  setUp(() async {
    temp = (await Directory.systemTemp.createTemp('navi-phase2-ui-'));
    store = ResearchStore(Directory('${temp.path}/fusion_research'));
  });
  tearDown(() async {
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  testWidgets('proponer, decidir cada corte y crear los segmentos', (
    tester,
  ) async {
    await tester.runAsync(
      () => ex.writeSession(store, 'session', [
        for (var i = 0; i < 40; i++) i < 15 ? p1.empty() : p1.personInFront(),
      ]),
    );
    await open(tester);
    expect(find.text('Crear segmentos propuestos'), findsNothing);
    await tester.ensureVisible(find.text('Proponer segmentos'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Proponer segmentos'));
    await settle(tester);
    final decisions = find.byType(DropdownButtonFormField<CutDecision>);
    final n = decisions.evaluate().length;
    expect(n, greaterThan(0));
    // Ningún selector de target se prellenó.
    for (final w in tester.widgetList<DropdownButtonFormField<double>>(
      find.byType(DropdownButtonFormField<double>),
    )) {
      expect(w.initialValue, isNull);
    }
    final create = find.widgetWithText(
      FilledButton,
      'Crear segmentos propuestos',
    );
    expect(tester.widget<FilledButton>(create).onPressed, isNull);
    for (var i = 0; i < n; i++) {
      await tapVisible(tester, find.byKey(ValueKey('cut-decision-$i')));
      await tester.tap(find.text('Aceptar').last);
      await tester.pumpAndSettle();
    }
    expect(tester.widget<FilledButton>(create).onPressed, isNotNull);
    await tester.ensureVisible(create);
    await tester.pumpAndSettle();
    await tester.tap(create);
    await settle(tester);
    final segments = await tester.runAsync(() => store.segments('session'));
    expect(segments, hasLength(n + 1));
    expect(
      segments!.map((s) => s.origin),
      everyElement(SegmentOrigin.proposedAccepted),
    );
    expect(await tester.runAsync(() => store.annotations('session')), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'la comparación con otros anotadores se oculta hasta la FINAL propia',
    (tester) async {
      late ResearchSegment seg;
      await tester.runAsync(() async {
        await ex.writeSession(store, 'session', [p1.empty(), p1.empty()]);
        seg = await ex.segment(store, 'session', 'seg', 0, 2.5);
        await store.saveAnnotation(p1.annotate(seg, 'ann_b', p1.labels(.75)));
        await store.saveAnnotation(p1.annotate(seg, 'ann_c', p1.labels(0)));
      });
      await open(tester);
      await tapVisible(
        tester,
        find.byType(DropdownButtonFormField<String>).first,
      );
      await tester.tap(find.textContaining('seg · ').last);
      await settle(tester);
      await waitFor(tester, find.text('Comparación entre anotadores'));
      await waitFor(
        tester,
        find.textContaining('Comparación entre anotadores: '),
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Identificador anónimo del anotador'),
        'ann_a',
      );
      await tester.pumpAndSettle();
      // Sin FINAL propia: ni valores ni nombres de los otros anotadores.
      expect(find.textContaining('ann_b 0.75'), findsNothing);
      expect(find.textContaining('FINAL vigentes'), findsNothing);
      expect(find.text('Soy adjudicador: ver la comparación'), findsOneWidget);

      // Con una FINAL propia (de antes), la comparación aparece.
      await tester.runAsync(
        () => store.saveAnnotation(p1.annotate(seg, 'ann_a', p1.labels(.5))),
      );
      await tester.pumpWidget(const SizedBox());
      await open(tester);
      await tapVisible(
        tester,
        find.byType(DropdownButtonFormField<String>).first,
      );
      await tester.tap(find.textContaining('seg · ').last);
      await settle(tester);
      await waitFor(tester, find.text('Comparación entre anotadores'));
      await waitFor(
        tester,
        find.textContaining('Comparación entre anotadores: '),
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Identificador anónimo del anotador'),
        'ann_a',
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('ann_b 0.75'), findsWidgets);

      // Un adjudicador que la abre sin FINAL propia ya no puede anotar aquí.
      await tester.enterText(
        find.widgetWithText(TextField, 'Identificador anónimo del anotador'),
        'judge',
      );
      await tester.pumpAndSettle();
      await tapVisible(
        tester,
        find.text('Soy adjudicador: ver la comparación'),
      );
      expect(find.textContaining('ann_b 0.75'), findsWidgets);
      await tapVisible(tester, find.text('Guardar anotación humana'));
      expect(find.textContaining('Ya viste la comparación'), findsOneWidget);
      final saved = await tester.runAsync(() => store.annotations('session'));
      expect(saved!.where((a) => a.annotatorId == 'judge'), isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
