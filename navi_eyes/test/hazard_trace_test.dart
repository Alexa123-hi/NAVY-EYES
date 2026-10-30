import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/services/fusion/fusion_record.dart';
import 'package:navi_eyes/services/fusion/fusion_timeline.dart';
import 'package:navi_eyes/services/hazard/hazard_scorer.dart';
import 'package:navi_eyes/services/hazard/hazard_trace.dart';
import 'package:navi_eyes/services/mobility/mobility_perception.dart';
import 'package:navi_eyes/services/mobility/object_proximity.dart';
import 'package:navi_eyes/services/mobility/object_tracker.dart';
import 'package:navi_eyes/services/mobility/walking_corridor.dart';
import 'package:navi_eyes/services/research/research_annotation.dart';
import 'package:navi_eyes/services/research/research_controller.dart';
import 'package:navi_eyes/services/research/research_provenance.dart';
import 'package:navi_eyes/services/research/research_store.dart';

import 'fusion_infrastructure_test.dart' as fusion_fixtures;
import 'support/mobility_fixtures.dart';

const _box = Rect.fromLTRB(0.4, 0.5, 0.6, 0.9);
const _noTrend = TrendEstimate.none(TrendReason.insufficientSamples, 0);

HazardTraceRecord _record({
  HazardStatus status = HazardStatus.evaluated,
  HazardLevel? level = HazardLevel.caution,
  double? score = 0.45,
  double? low = 0.4,
  double? high = 0.5,
  Map<String, double?> factors = const {
    'proximity': 0.9,
    'corridor': null,
    'trend': 0.5,
  },
  List<String> uncertainties = const ['corridorUnavailable'],
  String? frameId = 'session:0:12',
  int? epoch = 1,
}) => HazardTraceRecord(
  recordId: 'session_h1',
  sessionId: 'session',
  scenarioId: 'scenario',
  decisionUs: 1500000,
  timestampUtc: DateTime.utc(2026, 10, 21, 12),
  cameraGeneration: 0,
  cameraEpoch: epoch,
  frameId: frameId,
  trigger: HazardTraceTrigger.firstEvaluation,
  trackId: 4,
  trackHits: 3,
  label: 'person',
  status: status,
  level: level,
  score: score,
  scoreLow: low,
  scoreHigh: high,
  factors: factors,
  uncertainties: uncertainties,
  proximityStatus: ProximityStatus.valid,
  corridorIssue: CorridorOverlapIssue.degenerateBox,
  areaTrend: (
    direction: TrendDirection.noReliableTrend,
    reason: TrendReason.belowThreshold,
  ),
  proximityTrend: (
    direction: TrendDirection.noReliableTrend,
    reason: TrendReason.insufficientSamples,
  ),
  depthAgeMs: 820,
  segmentationAgeMs: null,
  yoloPipelineMs: 95,
  box: const [0.4, 0.5, 0.6, 0.9],
);

ObjectProximity _proximity(double value) =>
    const ObjectProximityEstimator().estimate(
      _box,
      depth: depthObservation(
        grid: gridWith(width: 20, height: 20, base: value),
        gridWidth: 20,
        gridHeight: 20,
      ),
      frameWidth: frameWidth,
      frameHeight: frameHeight,
      generation: 1,
      now: epoch,
    );

HazardAssessment _assess({
  int trackId = 4,
  bool confirmed = true,
  double proximity = 0.9,
  bool inPath = true,
}) => const HazardScorer().assess(
  MobilityObject(
    track: TrackedObject(
      trackId: trackId,
      object: detected('car', _box),
      confirmed: confirmed,
      hits: confirmed ? 3 : 1,
      firstSeen: epoch,
      areaTrend: _noTrend,
      proximityTrend: _noTrend,
    ),
    proximity: _proximity(proximity),
    corridor: CorridorOverlap(
      boxFraction: inPath ? 1 : 0,
      corridorFraction: 0.1,
      contactInCorridor: inPath,
    ),
  ),
);

/// Snapshot real (3 frames: tracks confirmados) y sus evaluaciones.
(MobilitySnapshot, List<HazardAssessment>) _realSnapshot() {
  final perception = MobilityPerception();
  late MobilitySnapshot snapshot;
  for (var i = 0; i < 3; i++) {
    snapshot = perception.update(
      objects: [
        detected('car', const Rect.fromLTRB(0.4, 0.6, 0.6, 0.98)),
        detected('cup', const Rect.fromLTRB(0.05, 0.1, 0.15, 0.2)),
      ],
      frameWidth: frameWidth,
      frameHeight: frameHeight,
      generation: 0,
      timestamp: at(i * 400),
    );
  }
  return (snapshot, const HazardScorer().assessSnapshot(snapshot));
}

const _legacyClosureKeys = {
  'session_id',
  'scenario_id',
  'started_monotonic_us',
  'stopped_monotonic_us',
  'written',
  'dropped',
  'failed',
  'healthy',
  'stop_reason',
  'capture_sha256',
};

Future<Map<String, dynamic>> _readJson(String path) async =>
    Map<String, dynamic>.from(
      jsonDecode(await File(path).readAsString()) as Map,
    );

void main() {
  group('serialización', () {
    test('ida y vuelta conserva todos los campos', () {
      final record = _record();
      final parsed = HazardTraceRecord.fromJsonLine(record.toJsonLine());
      expect(parsed.toJson(), record.toJson());
      expect(record.toJsonLine().endsWith('\n'), isTrue);
    });

    test('rechaza campos desconocidos, ausentes o versiones incompatibles', () {
      Map<String, dynamic> json() =>
          Map<String, dynamic>.from(_record().toJson());
      String line(Map<String, dynamic> j) => jsonEncode(j);
      final cases = <String, Map<String, dynamic>>{
        'campo extra': json()..['latitude'] = 4.6,
        'campo ausente': json()..remove('box'),
        'otra versión': json()..['schema_version'] = '2.0.0',
        'otro esquema': json()..['schema_id'] = 'navi_eyes_fusion',
        'factor extra': json()
          ..['factors'] = {
            'proximity': 0.1,
            'corridor': 0.1,
            'trend': 0.1,
            'image': 1,
          },
        'tendencia extra': json()
          ..['area_trend'] = {
            'direction': 'approachingEstimate',
            'reason': 'estimated',
            'slope': 1,
          },
        'enum desconocido': json()..['level'] = 'catastrophic',
        'etiqueta fuera de COCO': json()..['label'] = 'Juan',
      };
      for (final entry in cases.entries) {
        expect(
          () => HazardTraceRecord.fromJsonLine(line(entry.value)),
          throwsFormatException,
          reason: entry.key,
        );
      }
      expect(
        () => HazardTraceRecord.fromJsonLine('no es json'),
        throwsFormatException,
      );
    });

    test('lista cerrada de campos permitidos', () {
      expect(_record().toJson().keys.toSet(), hazardTraceFields);
      expect(hazardTraceFields, {
        'schema_id',
        'schema_version',
        'scorer_version',
        'scorer_config_sha256',
        'record_id',
        'session_id',
        'scenario_id',
        'decision_monotonic_us',
        'timestamp_utc',
        'camera_generation',
        'camera_epoch',
        'frame_id',
        'trigger',
        'track_id',
        'track_hits',
        'label',
        'status',
        'level',
        'score',
        'score_low',
        'score_high',
        'factors',
        'uncertainties',
        'proximity_status',
        'corridor_issue',
        'area_trend',
        'proximity_trend',
        'depth_age_ms',
        'segmentation_age_ms',
        'yolo_pipeline_ms',
        'box',
      });
    });

    test('ausentes se guardan como null, nunca como 0', () {
      final json =
          jsonDecode(
                _record(
                  score: null,
                  low: 0,
                  high: 0.9,
                  factors: const {
                    'proximity': null,
                    'corridor': null,
                    'trend': null,
                  },
                ).toJsonLine(),
              )
              as Map<String, dynamic>;
      expect(json['score'], isNull);
      expect(json['factors'], {
        'proximity': null,
        'corridor': null,
        'trend': null,
      });
      expect(json['segmentation_age_ms'], isNull);
      expect(json.containsKey('segmentation_age_ms'), isTrue);
      final parsed = HazardTraceRecord.fromJsonLine(jsonEncode(json));
      expect(parsed.factors.values, everyElement(isNull));
    });

    test('constructor rechaza combinaciones incoherentes', () {
      expect(
        () => _record(status: HazardStatus.unconfirmed),
        throwsArgumentError,
      );
      expect(() => _record(score: 1.5), throwsArgumentError);
      expect(
        () => _record(uncertainties: const ['trendUnavailable', 'b']),
        throwsArgumentError,
      );
      expect(() => _record(frameId: 'otra:0:1'), throwsArgumentError);
      expect(() => _record(frameId: null), throwsArgumentError);
      final unconfirmed = _record(
        status: HazardStatus.unconfirmed,
        level: null,
        score: null,
        low: null,
        high: null,
      );
      expect(unconfirmed.toJson()['level'], isNull);
    });
  });

  group('muestreo', () {
    test('primera evaluación, supresión de duplicados y latido de 1 s', () {
      final sampler = HazardTraceSampler();
      final a = _assess();
      expect(sampler.select([a], nowUs: 0, cameraEpoch: 1), [
        HazardTraceTrigger.firstEvaluation,
      ]);
      expect(sampler.select([a], nowUs: 400000, cameraEpoch: 1), [null]);
      expect(sampler.select([a], nowUs: 999999, cameraEpoch: 1), [null]);
      expect(sampler.select([a], nowUs: 1000000, cameraEpoch: 1), [
        HazardTraceTrigger.heartbeat,
      ]);
      expect(sampler.select([a], nowUs: 1500000, cameraEpoch: 1), [null]);
    });

    test('cambio de nivel o incertidumbres se registra al momento', () {
      final sampler = HazardTraceSampler();
      sampler.select([_assess()], nowUs: 0, cameraEpoch: 1);
      final out = _assess(inPath: false);
      expect(out.level, isNot(_assess().level));
      expect(sampler.select([out], nowUs: 100000, cameraEpoch: 1), [
        HazardTraceTrigger.change,
      ]);
      // El latido cuenta desde la última fila escrita.
      expect(sampler.select([out], nowUs: 900000, cameraEpoch: 1), [null]);
      expect(sampler.select([out], nowUs: 1100000, cameraEpoch: 1), [
        HazardTraceTrigger.heartbeat,
      ]);
    });

    test('no confirmados: solo la primera fila, hasta que se confirman', () {
      final sampler = HazardTraceSampler();
      final pending = _assess(confirmed: false);
      expect(sampler.select([pending], nowUs: 0, cameraEpoch: 1), [
        HazardTraceTrigger.firstEvaluation,
      ]);
      expect(sampler.select([pending], nowUs: 3000000, cameraEpoch: 1), [null]);
      expect(sampler.select([_assess()], nowUs: 3100000, cameraEpoch: 1), [
        HazardTraceTrigger.change,
      ]);
    });

    test('mismo trackId en otra cámara es otro track; olvida inactivos', () {
      final sampler = HazardTraceSampler();
      sampler.select([_assess()], nowUs: 0, cameraEpoch: 1);
      expect(sampler.select([_assess()], nowUs: 100, cameraEpoch: 2), [
        HazardTraceTrigger.firstEvaluation,
      ]);
      expect(sampler.trackedCount, 2);
      sampler.select(const [], nowUs: 20000000);
      expect(sampler.trackedCount, 0);
    });
  });

  group('huella de configuración', () {
    test('estable y sensible a cualquier parámetro', () {
      final base = hazardScorerConfigSha256();
      expect(base, matches(RegExp(r'^[a-f0-9]{64}$')));
      expect(hazardScorerConfigSha256(const HazardScorerConfig()), base);
      expect(
        hazardScorerConfigSha256(
          const HazardScorerConfig(dangerThreshold: 0.61),
        ),
        isNot(base),
      );
      expect(
        hazardScorerConfigSha256(
          HazardScorerConfig(
            classGroups: {
              ...defaultHazardClassGroups,
              'cup': HazardClassGroup.largeObstacle,
            },
          ),
        ),
        isNot(base),
      );
      expect(
        hazardScorerConfigSha256(
          HazardScorerConfig(
            groupWeights: {
              ...defaultHazardGroupWeights,
              HazardClassGroup.person: 0.71,
            },
          ),
        ),
        isNot(base),
      );
    });
  });

  group('grabador con cola acotada', () {
    test('desbordamiento descarta lo más nuevo y lo cuenta', () async {
      final gate = Completer<void>();
      final written = <String>[];
      final recorder = HazardTraceRecorder(
        capacity: 2,
        writer: (record) async {
          await gate.future;
          written.add(record.recordId);
        },
      )..start(sessionId: 'session');
      expect(recorder.tryRecord(_record()), isTrue);
      expect(recorder.tryRecord(_record()), isTrue);
      expect(recorder.tryRecord(_record()), isFalse);
      expect(recorder.dropped, 1);
      gate.complete();
      await recorder.close();
      expect(recorder.written, 2);
      expect(recorder.accepted, 2);
      expect(recorder.tryRecord(_record()), isFalse);
    });

    test('error de escritura lo desactiva y cuenta lo pendiente', () async {
      final gate = Completer<void>();
      final recorder = HazardTraceRecorder(
        writer: (_) async {
          await gate.future;
          throw const FileSystemException('disco lleno');
        },
      )..start(sessionId: 'session');
      recorder
        ..tryRecord(_record())
        ..tryRecord(_record())
        ..tryRecord(_record());
      gate.complete();
      await recorder.close();
      expect(recorder.failed, 1);
      expect(recorder.dropped, 2);
      expect(recorder.written, 0);
      expect(recorder.lastError, isA<FileSystemException>());
      expect(recorder.enabled, isFalse);
    });

    test('rechaza filas de otra sesión', () {
      final recorder = HazardTraceRecorder(writer: (_) async {})
        ..start(sessionId: 'otra');
      expect(() => recorder.tryRecord(_record()), throwsArgumentError);
    });
  });

  group('controlador y almacén', () {
    late Directory temp;
    late ResearchStore store;
    var us = 1000000;
    ResearchController controller() => ResearchController(
      store,
      automaticSampling: false,
      clockFactory: () => FusionClock(
        monotonicUs: () => us,
        utcNow: () => DateTime.utc(2026, 10, 21),
      ),
    );

    setUp(() async {
      us = 1000000;
      temp = await Directory.systemTemp.createTemp('navi-hazard-unit-');
      store = ResearchStore(temp);
    });
    tearDown(() async {
      await temp.delete(recursive: true);
    });

    void feed(ResearchController c) {
      final (snapshot, assessments) = _realSnapshot();
      final frame = c.trace!.acceptFrame();
      c.recordHazardAssessments(
        snapshot,
        assessments,
        frame: frame,
        depthTimestamp: at(0),
        yoloPipeline: const Duration(milliseconds: 90),
      );
    }

    test('sin sesión grabando no se escribe nada', () async {
      final c = controller();
      final (snapshot, assessments) = _realSnapshot();
      c.recordHazardAssessments(snapshot, assessments);
      expect(await temp.list().isEmpty, isTrue);
      await c.createSession(scenarioId: 'scenario', leakageGroupId: 'group');
      c.trace!.startCamera(0);
      feed(c);
      final id = c.session!.sessionId;
      expect(await File(store.hazardTracePath(id)).exists(), isFalse);
      expect(c.hazardWritten, 0);
      await c.close();
      c.dispose();
    });

    test('graba, sella con SHA-256 y se lee verificado', () async {
      final c = controller();
      await c.createSession(scenarioId: 'scenario', leakageGroupId: 'group');
      c.trace!.startCamera(0);
      await c.start();
      final id = c.session!.sessionId;
      us += 100000;
      feed(c); // primera fila de los dos tracks
      us += 100000;
      feed(c); // sin cambios: nada
      expect(c.sample(), isTrue);
      us += 1000000;
      feed(c); // latidos
      us += 100;
      await c.stop();
      // Tras detener ya no se escribe.
      feed(c);
      expect(c.state, ResearchCaptureState.stopped);

      final closure = await _readJson(store.hazardClosurePath(id));
      final bytes = await File(store.hazardTracePath(id)).readAsBytes();
      expect(closure['trace_sha256'], sha256.convert(bytes).toString());
      expect(closure['healthy'], isTrue);
      expect(closure['written'], 4);
      expect(closure['dropped'], 0);
      expect(closure['error_code'], isNull);
      expect(closure['scorer_config_sha256'], hazardScorerConfigSha256());

      final records = (await store.readHazardTrace(id))!;
      expect(records.map((r) => r.trigger), [
        HazardTraceTrigger.firstEvaluation,
        HazardTraceTrigger.firstEvaluation,
        HazardTraceTrigger.heartbeat,
        HazardTraceTrigger.heartbeat,
      ]);
      expect(records.first.frameId, startsWith('$id:0:'));
      expect(records.first.cameraEpoch, isNotNull);
      expect(records.first.label, 'car');
      expect(records.first.yoloPipelineMs, 90);
      expect(records.first.depthAgeMs, 800);
      expect(records.first.segmentationAgeMs, isNull);
      expect(records.first.box, [0.4, 0.6, 0.6, 0.98]);

      // Alterar el archivo se detecta.
      await File(
        store.hazardTracePath(id),
      ).writeAsString('x', mode: FileMode.append);
      await expectLater(store.readHazardTrace(id), throwsFormatException);
      await c.close();
      c.dispose();
    });

    test('capture.jsonl y closure.json conservan su contrato', () async {
      final c = controller();
      await c.createSession(scenarioId: 'scenario', leakageGroupId: 'group');
      c.trace!.startCamera(0);
      await c.start();
      final id = c.session!.sessionId;
      us += 100000;
      feed(c);
      expect(c.sample(), isTrue);
      us += 100;
      await c.stop();
      final closure = await _readJson(
        '${store.sessionDirectory(id).path}/closure.json',
      );
      expect(closure.keys.toSet(), _legacyClosureKeys);
      final lines = await File(store.capturePath(id)).readAsLines();
      expect(lines, hasLength(1));
      expect(lines.single, isNot(contains('hazard')));
      expect(FusionRecord.fromJsonLine(lines.single).sessionId, id);
      final index = await store.index(id);
      expect(index.records, hasLength(1));
      await c.close();
      c.dispose();
    });

    test(
      'si el registro F4 no puede abrirse, la fusión sigue intacta',
      () async {
        final c = controller();
        await c.createSession(scenarioId: 'scenario', leakageGroupId: 'group');
        final id = c.session!.sessionId;
        // Un directorio con el nombre del archivo impide crearlo.
        await Directory(store.hazardTracePath(id)).create();
        c.trace!.startCamera(0);
        await c.start();
        expect(c.state, ResearchCaptureState.recording);
        us += 100000;
        feed(c);
        expect(c.sample(), isTrue);
        us += 100;
        await c.stop();
        expect(c.state, ResearchCaptureState.stopped);
        expect(c.written, 1);
        expect((await store.index(id)).records, hasLength(1));
        final closure = await _readJson(store.hazardClosurePath(id));
        expect(closure['healthy'], isFalse);
        expect(closure['error_code'], 'hazard_trace_open_failed');
        expect(closure['trace_present'], isFalse);
        expect(closure['trace_sha256'], isNull);
        expect(await store.readHazardTrace(id), isEmpty);
        await c.close();
        c.dispose();
      },
    );

    test('sesiones anteriores sin registro F4 siguen funcionando', () async {
      // Misma construcción que las capturas de research_mode_test.
      final session = ResearchSession(
        sessionId: 'session',
        scenarioId: 'scenario',
        leakageGroupId: 'group',
        createdUtc: DateTime.utc(2026, 10, 17),
      );
      await store.createSession(session);
      final record = FusionRecord(
        recordId: 'record_0',
        scenarioId: 'scenario',
        sessionId: 'session',
        leakageGroupId: 'group',
        timestampUtc: DateTime.utc(2026, 10, 17),
        decisionUs: 1200000,
        vector: fusion_fixtures.record().vector,
        modelVersions: researchModelVersions,
        collectionProtocolVersion: researchCaptureProtocolVersion,
        extractorSha256: researchExtractorSha256,
      );
      await File(
        store.capturePath('session'),
      ).writeAsString(record.toJsonLine());
      await store.seal(
        session,
        startedUs: 1000000,
        stoppedUs: 3000000,
        written: 1,
        dropped: 0,
        failed: 0,
        stopReason: 'operator_stop',
        healthy: true,
      );
      expect((await store.index('session')).records, hasLength(1));
      expect(await store.readHazardTrace('session'), isNull);
      expect(
        (await store.sessions()).map((s) => s.sessionId),
        contains('session'),
      );
      await store.createSegment(
        sessionId: 'session',
        segmentId: 'seg',
        startUs: 1000000,
        endUs: 3000000,
      );
      expect(await store.segments('session'), hasLength(1));
    });

    test('registro presente pero sin sellar exige revisión', () async {
      final session = ResearchSession(
        sessionId: 'unsealed',
        scenarioId: 'scenario',
        leakageGroupId: 'group',
        createdUtc: DateTime.utc(2026, 10, 17),
      );
      await store.createSession(session);
      await File(store.hazardTracePath('unsealed')).writeAsString('');
      await expectLater(store.readHazardTrace('unsealed'), throwsStateError);
    });
  });
}
