import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/screens/research_annotation_screen.dart';
import 'package:navi_eyes/screens/research_screen.dart';
import 'package:navi_eyes/services/fusion/fusion_record.dart';
import 'package:navi_eyes/services/fusion/fusion_timeline.dart';
import 'package:navi_eyes/services/research/research_annotation.dart';
import 'package:navi_eyes/services/research/research_controller.dart';
import 'package:navi_eyes/services/research/research_events.dart';
import 'package:navi_eyes/services/research/research_export.dart';
import 'package:navi_eyes/services/research/research_scenarios.dart';
import 'package:navi_eyes/services/research/research_store.dart';
import 'package:navi_eyes/services/research/research_time.dart';
import 'package:navi_eyes/services/research/segment_proposal.dart';
import 'package:navi_eyes/services/research/timed_capture.dart';
import 'package:navi_eyes/services/traffic_light/traffic_light_field_recorder.dart';

import 'research_export_test.dart' as ex;
import 'research_phase1_test.dart' as p1;

// TEST DATA: capturas sintéticas, nunca resultados.

void main() {
  late Directory temp;
  late ResearchStore store;
  late Directory exports;
  var us = 1000000;

  ResearchController controller() => ResearchController(
    store,
    automaticSampling: false,
    fieldRecorder: TrafficLightFieldRecorder(
      root: () async => Directory('${temp.path}/field'),
    ),
    clockFactory: () => FusionClock(
      monotonicUs: () => us,
      utcNow: () => DateTime.utc(2026, 10, 30),
    ),
  );

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('navi-2b-');
    store = ResearchStore(Directory('${temp.path}/fusion_research'));
    exports = Directory('${temp.path}/fusion_exports');
  });
  tearDown(() async {
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  group('escenarios predefinidos', () {
    test('tabla del piloto: 8 escenarios y la prueba de frecuencia', () {
      expect(researchScenarios, hasLength(9));
      expect(
        {for (final s in researchScenarios) s.prefix: s.group},
        {
          'corredor': 'group_001',
          'puerta': 'group_002',
          'escaleras': 'group_003',
          'anden_obstaculos': 'group_004',
          'anden_navegacion': 'group_005',
          'cruce': 'group_006',
          'parqueadero': 'group_007',
          'abierto': 'group_008',
          'prueba_frecuencia': noDatasetGroup,
        },
      );
    });

    test('numeración consecutiva sin chocar con otros prefijos', () {
      expect(nextScenarioId('corredor', []), 'corredor_01');
      expect(
        nextScenarioId('corredor', [
          'corredor_01',
          'corredor_07',
          'pilot_corridor_01',
          'corredor_x',
        ]),
        'corredor_08',
      );
      expect(nextScenarioId('anden', ['anden_obstaculos_03']), 'anden_01');
    });

    testWidgets('el botón llena escenario y grupo, y se pueden editar', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1080, 3000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(MaterialApp(home: ResearchScreen(store: store)));
      for (var i = 0; i < 50; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        if (find.text('Corredor').evaluate().isNotEmpty) break;
      }
      await tester.tap(find.text('Cruce'));
      await tester.pump();
      TextField field(String label) =>
          tester.widget<TextField>(find.widgetWithText(TextField, label));
      expect(
        field('scenario_id obligatorio (anónimo)').controller!.text,
        'cruce_01',
      );
      expect(
        field('Grupo de escenarios correlacionados (anónimo)').controller!.text,
        'group_006',
      );
      expect(field('scenario_id obligatorio (anónimo)').enabled, isNot(false));
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    });
  });

  group('temporizador', () {
    late List<String> log;
    late bool recording;
    TimedCapture timed() => TimedCapture(
      start: () async {
        log.add('start');
        recording = true;
      },
      stop: () async {
        log.add('stop');
        recording = false;
      },
      isRecording: () => recording,
      cue: (c) => log.add(c.name),
    );
    setUp(() {
      log = [];
      recording = false;
    });

    testWidgets('cuenta regresiva de 3 s, duración, parada y avisos', (
      tester,
    ) async {
      final t = timed();
      t.begin(10);
      expect((t.phase, t.remaining), (TimedCapturePhase.countdown, 3));
      await tester.pump(const Duration(seconds: 2));
      expect(log.where((e) => e == 'start'), isEmpty);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(t.phase, TimedCapturePhase.running);
      expect(t.remaining, 10);
      expect(
        log,
        containsAllInOrder(['tick', 'tick', 'tick', 'start', 'started']),
      );
      await tester.pump(const Duration(seconds: 9));
      expect(t.remaining, 1);
      expect(log, isNot(contains('stop')));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(t.phase, TimedCapturePhase.finished);
      expect(log.sublist(log.length - 2), ['stop', 'finished']);
      t.dispose();
    });

    testWidgets('cancelar la cuenta regresiva no graba nada', (tester) async {
      final t = timed();
      t.begin(10);
      await tester.pump(const Duration(seconds: 1));
      t.cancelCountdown();
      await tester.pump(const Duration(seconds: 5));
      expect(t.phase, TimedCapturePhase.idle);
      expect(log, isNot(contains('start')));
      t.dispose();
    });

    testWidgets('si la captura se detiene por otra causa, se retira', (
      tester,
    ) async {
      final t = timed();
      t.begin(30);
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      expect(t.phase, TimedCapturePhase.running);
      recording = false; // p. ej., la app pasó a segundo plano
      await tester.pump(const Duration(seconds: 1));
      expect(t.phase, TimedCapturePhase.idle);
      expect(log, isNot(contains('stop')));
      await tester.pump(const Duration(seconds: 40));
      expect(log, isNot(contains('stop')));
      t.dispose();
    });

    test('duración fuera de rango', () {
      final t = timed();
      expect(() => t.begin(5), throwsArgumentError);
      expect(() => t.begin(601), throwsArgumentError);
      expect(t.phase, TimedCapturePhase.idle);
    });
  });

  group('marcadores', () {
    test('se guardan con tiempo relativo, solo mientras se graba', () async {
      final c = controller();
      await c.createSession(scenarioId: 'scenario', leakageGroupId: 'group');
      expect(c.markEvent(ResearchEventLabel.door), isFalse);
      await c.start();
      us += 1500000;
      expect(c.markEvent(ResearchEventLabel.door), isTrue);
      us += 250000;
      c.markEvent(
        ResearchEventLabel.generic,
        source: ResearchEventSource.volumeKey,
      );
      us += 1000;
      await c.stop();
      final id = c.session!.sessionId;
      final events = await store.events(id);
      expect(events.map((e) => (e.atRelativeUs, e.label.wire, e.source.wire)), [
        (1500000, 'puerta', 'button'),
        (1750000, 'marca', 'volume_key'),
      ]);
      expect(c.markEvent(ResearchEventLabel.door), isFalse);
      final line = File(store.eventsPath(id)).readAsLinesSync().first;
      expect((jsonDecode(line) as Map).keys.toSet(), {
        'at_relative_us',
        'label',
        'protocol_version',
        'source',
      });
      await c.close();
      c.dispose();
    });

    test('no entran en las 308 entradas ni cambian el muestreo', () async {
      Future<List<String>> capture(bool mark) async {
        final c = controller();
        await c.createSession(scenarioId: 'scenario', leakageGroupId: 'group');
        await c.start();
        for (var i = 0; i < 5; i++) {
          expect(c.sample(), isTrue);
          if (mark) {
            for (var k = 0; k < 200; k++) {
              c.markEvent(ResearchEventLabel.person);
            }
          }
          us += 1000000;
        }
        await c.stop();
        expect(c.written, 5);
        final id = c.session!.sessionId;
        final rows = File(store.capturePath(id)).readAsLinesSync();
        await c.close();
        c.dispose();
        return [
          for (final l in rows)
            () {
              final r = FusionRecord.fromJsonLine(l).vector;
              expect(r.features.length + r.masks.length + r.states.length, 308);
              expect(l, isNot(contains('persona')));
              return jsonEncode([r.features, r.masks, r.states]);
            }(),
        ];
      }

      expect(await capture(true), await capture(false));
    });

    test('un fallo al escribir marcadores no detiene la captura', () async {
      final c = controller();
      await c.createSession(scenarioId: 'scenario', leakageGroupId: 'group');
      final id = c.session!.sessionId;
      await Directory(store.eventsPath(id)).create(); // bloquea el archivo
      await c.start();
      c.markEvent(ResearchEventLabel.door);
      expect(c.sample(), isTrue);
      us += 1000000;
      await c.stop();
      expect(c.state, ResearchCaptureState.stopped);
      expect(c.eventsFailed, 1);
      await c.close();
      c.dispose();
    });

    test('tecla de bajar volumen: marca solo durante la captura', () async {
      const down = KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.audioVolumeDown,
        logicalKey: LogicalKeyboardKey.audioVolumeDown,
        timeStamp: Duration.zero,
      );
      const repeat = KeyRepeatEvent(
        physicalKey: PhysicalKeyboardKey.audioVolumeDown,
        logicalKey: LogicalKeyboardKey.audioVolumeDown,
        timeStamp: Duration.zero,
      );
      const up = KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.audioVolumeUp,
        logicalKey: LogicalKeyboardKey.audioVolumeUp,
        timeStamp: Duration.zero,
      );
      final c = controller();
      await c.createSession(scenarioId: 'scenario', leakageGroupId: 'group');
      expect(handleResearchVolumeKey(down, c), isFalse);
      await c.start();
      expect(handleResearchVolumeKey(down, c), isTrue);
      expect(handleResearchVolumeKey(repeat, c), isTrue);
      expect(handleResearchVolumeKey(up, c), isFalse);
      expect(c.eventsMarked, 1);
      await c.stop();
      await c.close();
      c.dispose();
    });

    testWidgets('los botones marcan y quedan inactivos sin captura', (
      tester,
    ) async {
      final c = _SpyController(store);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ResearchMarkerPanel(controller: c),
            ),
          ),
        ),
      );
      Finder button(String text) =>
          find.widgetWithText(FilledButton, text, skipOffstage: false);
      expect(find.byType(FilledButton), findsNWidgets(7));
      expect(tester.widget<FilledButton>(button('Puerta')).onPressed, isNull);
      c.state = ResearchCaptureState.recording;
      c.notifyListeners();
      await tester.pump();
      await tester.tap(button('Borde de andén'));
      await tester.pump();
      expect(c.marked, [ResearchEventLabel.curb]);
      c.state = ResearchCaptureState.stopped;
      c.dispose();
    });

    test('la propuesta los usa como cortes respetando 8–25 s', () {
      final vectors = [for (var i = 0; i < 60; i++) p1.empty()];
      final records = [
        for (var i = 0; i < vectors.length; i++)
          FusionRecord(
            recordId: 'r_$i',
            scenarioId: 'test_fixture',
            sessionId: 'session',
            leakageGroupId: 'test_group',
            timestampUtc: p1.utc,
            decisionUs: 1200000 + i * 1000000,
            vector: vectors[i],
            modelVersions: ex.testModelVersions,
            collectionProtocolVersion: researchCaptureProtocolVersion,
            extractorSha256: ex.testExtractor,
          ),
      ];
      final w = SessionWindow(startedUs: 1000000, stoppedUs: 61000000);
      final at = [
        1000000 + 15000000, // válido
        1000000 + 18000000, // a 3 s del anterior: se ignora
        1000000 + 3000000, // muy cerca del inicio: se ignora
      ];
      final cuts = proposeCuts(records, w, markerUs: at);
      final markers = cuts.where((c) => c.reasons.contains(CutReason.marker));
      expect(markers.map((c) => c.atUs), [at[0]]);
      final bounds = [
        w.startedUs,
        ...cuts.map((c) => c.atUs),
        w.exclusiveEndUs,
      ];
      for (var i = 1; i < bounds.length; i++) {
        final d = bounds[i] - bounds[i - 1];
        expect(d, inInclusiveRange(proposalMinimumUs, proposalMaximumUs));
      }
    });

    testWidgets('la anotación los muestra por segmento sin sugerir valores', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1080, 6000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.runAsync(() async {
        await ex.writeSession(store, 'session', [
          for (var i = 0; i < 12; i++) p1.empty(),
        ]);
        await ex.segment(store, 'session', 'seg_a', 0, 6);
        await ex.segment(store, 'session', 'seg_b', 6, 12);
        await File(store.eventsPath('session')).writeAsString(
          '${jsonEncode(ResearchEvent(atRelativeUs: 2000000, label: ResearchEventLabel.door, source: ResearchEventSource.button).toJson())}\n'
          '${jsonEncode(ResearchEvent(atRelativeUs: 8000000, label: ResearchEventLabel.curb, source: ResearchEventSource.button).toJson())}\n',
        );
      });
      await tester.pumpWidget(
        MaterialApp(
          home: ResearchAnnotationScreen(store: store, sessionId: 'session'),
        ),
      );
      for (var i = 0; i < 100; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
        if (find.byType(LinearProgressIndicator).evaluate().isEmpty &&
            find.textContaining('Sesión:').evaluate().isNotEmpty) {
          break;
        }
      }
      await tester.pumpAndSettle();
      await tester.tap(find.byType(CheckboxListTile).first);
      await tester.pumpAndSettle();
      final dropdown = find.byType(DropdownButtonFormField<String>).first;
      await tester.ensureVisible(dropdown);
      await tester.pumpAndSettle();
      await tester.tap(dropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('seg_a · ').last);
      await tester.pumpAndSettle();
      expect(find.text('Marcadores: 00:02.0 puerta'), findsOneWidget);
      expect(find.textContaining('borde anden'), findsNothing);
      for (final w in tester.widgetList<DropdownButtonFormField<double>>(
        find.byType(DropdownButtonFormField<double>),
      )) {
        expect(w.initialValue, isNull);
      }
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('exportación', () {
    test(
      'los marcadores se exportan como archivo aparte, no en capture',
      () async {
        await ex.writeGoldenSession(store);
        final r = await ResearchExporter(store, exports).export('session');
        final dir = r.directory.path;
        final lines = File('$dir/events.jsonl').readAsLinesSync();
        expect(lines, hasLength(1));
        expect(jsonDecode(lines.single), {
          'at_relative_us': 1500000,
          'label': 'puerta',
          'source': 'button',
        });
        expect(
          File('$dir/capture.jsonl').readAsStringSync(),
          isNot(contains('puerta')),
        );
        expect((r.manifest['counts'] as Map)['events'], 1);
        expect(
          (r.manifest['files'] as Map).containsKey('events.jsonl'),
          isTrue,
        );
      },
    );

    test('exportar en lote: solo las selladas y sin sobrescribir', () async {
      await ex.writeSession(store, 'sealed_a', [p1.empty()]);
      await ex.writeSession(store, 'sealed_b', [p1.empty()]);
      await ex.writeSession(store, 'open', [p1.empty()], seal: false);
      final exporter = ResearchExporter(store, exports);
      await exporter.export('sealed_a');
      final first = await exporter.exportAllSealed();
      expect(first.exported, hasLength(1));
      expect(first.alreadyExported, hasLength(1));
      expect(first.notSealed, hasLength(1));
      expect(first.failed, isEmpty);
      expect(describeBatchExport(first), contains('Exportadas: 1'));
      final again = await exporter.exportAllSealed();
      expect(again.exported, isEmpty);
      expect(again.alreadyExported, hasLength(2));
    });

    test('avisa si se anotó después de exportar, sin tocar la copia', () async {
      await ex.writeSession(store, 'session', [p1.empty(), p1.empty()]);
      final exporter = ResearchExporter(store, exports);
      final done = await exporter.export('session');
      final before = File(
        '${done.directory.path}/segments.jsonl',
      ).readAsBytesSync();
      final s = await ex.segment(store, 'session', 'late', 0, 2.5);
      await store.saveAnnotation(p1.annotate(s, 'ann_a', p1.labels(.5)));
      final r = await exporter.exportAllSealed();
      expect(r.outdated, hasLength(1));
      expect(r.exported, isEmpty);
      expect(describeBatchExport(r), contains('antes de terminar de anotar'));
      expect(
        File('${done.directory.path}/segments.jsonl').readAsBytesSync(),
        before,
      );
    });
  });

  test('la captura registra la identidad del build', () async {
    await store.createSession(
      ResearchSession(
        sessionId: 'session',
        scenarioId: 'scenario',
        leakageGroupId: 'group',
        createdUtc: p1.utc,
      ),
    );
    await store.writeCaptureConditions(
      'session',
      fieldRecorderActive: false,
      voiceListeningPaused: true,
      buildId: 'abc123',
    );
    final c = await store.captureConditions('session');
    expect(c!['app_build_id'], 'abc123');
    expect(researchBuildId, 'dev'); // sin --dart-define=NAVI_BUILD_ID
  });

  test('SegmentOrigin sigue siendo manual por defecto', () async {
    await ex.writeSession(store, 'session', [p1.empty()]);
    final s = await ex.segment(store, 'session', 'seg', 0, 1.5);
    expect(s.origin, SegmentOrigin.manual);
  });
}

/// Sin disco: la escritura real la cubre la prueba del controlador (dentro de
/// `testWidgets` el tiempo es simulado y un archivo nunca terminaría).
class _SpyController extends ResearchController {
  _SpyController(super.store)
    : super(
        automaticSampling: false,
        fieldRecorder: TrafficLightFieldRecorder(
          root: () async => Directory.systemTemp,
        ),
      );
  final marked = <ResearchEventLabel>[];

  @override
  bool markEvent(
    ResearchEventLabel label, {
    ResearchEventSource source = ResearchEventSource.button,
  }) {
    marked.add(label);
    return true;
  }
}
