import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/models/depth_observation.dart';
import 'package:navi_eyes/models/detected_object.dart';
import 'package:navi_eyes/models/segmentation_observation.dart';
import 'package:navi_eyes/models/traffic_light_observation.dart';
import 'package:navi_eyes/services/camera/camera_service.dart';
import 'package:navi_eyes/services/communication/announcement.dart';
import 'package:navi_eyes/services/communication/announcement_policy.dart';
import 'package:navi_eyes/services/communication/automatic_announcements.dart';
import 'package:navi_eyes/services/communication/decision_log.dart';
import 'package:navi_eyes/services/communication/guidance_recovery.dart';
import 'package:navi_eyes/services/communication/heuristic_policy.dart';
import 'package:navi_eyes/services/communication/speech_arbiter.dart';
import 'package:navi_eyes/services/depth/depth_analysis_service.dart';
import 'package:navi_eyes/services/detection/litert_inference_bridge.dart';
import 'package:navi_eyes/services/detection/object_detection_service.dart';
import 'package:navi_eyes/services/fusion/fusion_trace_collector.dart';
import 'package:navi_eyes/services/hazard/automatic_speech.dart';
import 'package:navi_eyes/services/hazard/hazard_alerts.dart';
import 'package:navi_eyes/services/hazard/hazard_scorer.dart';
import 'package:navi_eyes/services/hazard/hazard_trace.dart';
import 'package:navi_eyes/services/hazard/scene_narrator.dart';
import 'package:navi_eyes/services/mobility/mobility_perception.dart';
import 'package:navi_eyes/services/navigation/voice_guidance.dart';
import 'package:navi_eyes/services/perception/perception_engine.dart';
import 'package:navi_eyes/services/perception/perception_host.dart';
import 'package:navi_eyes/services/perception/scene_state.dart';
import 'package:navi_eyes/services/segmentation/segmentation_analysis_service.dart';
import 'package:navi_eyes/services/traffic_light/traffic_light_announcer.dart';

import 'support/mobility_fixtures.dart';

/// E4: detección → priorización (política) → comunicación (árbitro).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('P0 interrumpe todo; P1 va con la prioridad del semáforo', () {
    for (final (level, priority) in [
      (HazardAlertLevel.critical, AnnouncementPriority.critical),
      (HazardAlertLevel.high, AnnouncementPriority.navigation),
    ]) {
      final rules = _Rules.of(null, null, null);
      rules.alerts.next = HazardAlert(
        kind: HazardAlertKind.approaching,
        message: 'Atención, moto al frente.',
        level: level,
      );
      final safety = SafetyRules(rules.speech).evaluate(_context());
      expect(safety.single.announcement.priority, priority, reason: '$level');
      expect(safety.single.announcement.kind, AnnouncementKind.hazard);
    }
  });

  group('HeuristicPolicy reproduce las reglas de siempre', () {
    test('mismas decisiones que AutomaticSpeech en todos los casos', () {
      var cases = 0;
      for (final alert in [
        null,
        HazardAlertKind.object,
        HazardAlertKind.stairs,
        HazardAlertKind.road,
      ]) {
        for (final light in [
          null,
          TrafficLightState.red,
          TrafficLightState.green,
        ]) {
          for (final narration in [null, 'Hay una silla a la izquierda.']) {
            for (final enabled in [true, false]) {
              for (final urgent in [true, false]) {
                for (final free in [true, false]) {
                  for (final mode in [
                    AutomaticSpeechMode.full,
                    AutomaticSpeechMode.criticalOnly,
                  ]) {
                    cases++;
                    final before = _Rules.of(alert, light, narration);
                    final after = _Rules.of(alert, light, narration);
                    final expected = before.speech.evaluate(
                      snapshot: _snapshot,
                      assessments: const [],
                      enabled: enabled,
                      urgentSpeaking: urgent,
                      voiceFree: mode == AutomaticSpeechMode.full && free,
                      criticalOnly: mode == AutomaticSpeechMode.criticalOnly,
                    );
                    final context = _context(
                      mode: mode,
                      enabled: enabled,
                      urgent: urgent,
                      voiceFree: free,
                    );
                    final safety = SafetyRules(after.speech).evaluate(context);
                    final proposed = HeuristicPolicy(
                      after.speech,
                    ).propose(context.withSafety(safety));
                    final actual = [...safety, ...proposed];
                    final label =
                        '$alert $light $narration $enabled $urgent '
                        '$free $mode';
                    if (expected == null) {
                      expect(actual, isEmpty, reason: label);
                    } else {
                      expect(actual, hasLength(1), reason: label);
                      final candidate = actual.single;
                      expect(
                        candidate.announcement.message,
                        expected.message,
                        reason: label,
                      );
                      expect(
                        candidate.announcement.haptic,
                        expected.haptic,
                        reason: label,
                      );
                      expect(
                        candidate.announcement.priority,
                        switch (expected.kind) {
                          AutomaticSpeechKind.alert =>
                            AnnouncementPriority.critical,
                          AutomaticSpeechKind.trafficLight =>
                            AnnouncementPriority.navigation,
                          AutomaticSpeechKind.narration =>
                            AnnouncementPriority.information,
                        },
                        reason: label,
                      );
                      expect(
                        candidate.protected,
                        expected.kind == AutomaticSpeechKind.alert,
                        reason: label,
                      );
                    }
                    // Mismos efectos sobre las reglas (cooldowns).
                    expect(
                      after.alerts.evaluations,
                      before.alerts.evaluations,
                      reason: label,
                    );
                    expect(
                      after.lights.takes,
                      before.lights.takes,
                      reason: label,
                    );
                    expect(
                      after.narrator.marked,
                      before.narrator.marked,
                      reason: label,
                    );
                    expect(
                      after.narrator.evaluations,
                      before.narrator.evaluations,
                      reason: label,
                    );
                  }
                }
              }
            }
          }
        }
      }
      expect(cases, 4 * 3 * 2 * 2 * 2 * 2 * 2);
    });

    test('la política no habla: solo propone', () {
      final rules = _Rules.of(null, null, 'Hay una silla.');
      final speaker = _Speaker();
      final arbiter = SpeechArbiter(speak: speaker.speak);
      final proposed = HeuristicPolicy(rules.speech).propose(_context());
      expect(proposed.single.announcement.message, 'Hay una silla.');
      expect(speaker.log, isEmpty);
      expect(arbiter.current, isNull);
    });

    test('la política no puede crear candidatos protegidos', () {
      const candidate = AnnouncementCandidate(
        announcement: _anyAnnouncement,
        rule: 'modelo',
        score: 0.99,
      );
      expect(candidate.protected, isFalse);
    });
  });

  group('ejecutor: piso de seguridad → política → registro → árbitro', () {
    late PerceptionHost host;
    late _Speaker speaker;
    late SpeechArbiter arbiter;
    late _Rules rules;
    late AutomaticAnnouncements runner;
    late DateTime clock;

    AutomaticAnnouncements build({
      AnnouncementPolicyFactory? policy,
      DecisionLog? log,
    }) => AutomaticAnnouncements(
      host: host,
      arbiter: arbiter,
      voiceFree: () => true,
      speech: rules.speech,
      policy: policy,
      log: log,
      now: () => clock,
      observeLifecycle: false,
    );

    void scene([List<DetectedObject> objects = const []]) {
      final engine = host.engine!;
      engine.acceptDetection(_result(objects), generation: engine.generation);
    }

    setUp(() {
      clock = DateTime(2026, 10, 26, 12);
      host = PerceptionHost(
        engineFactory: _engine,
        releaseGrace: const Duration(seconds: 5),
        observeLifecycle: false,
      );
      speaker = _Speaker();
      arbiter = SpeechArbiter(speak: speaker.speak, now: () => clock);
      rules = _Rules.of(null, null, null);
      runner = build();
    });

    tearDown(() {
      runner.dispose();
      host.dispose();
    });

    test(
      'piso de seguridad: un peligro suena aunque la política no lo proponga',
      () {
        runner.dispose();
        final hostile = _FixedPolicy(const []);
        runner = build(policy: (_) => hostile);
        host.acquire('explorar', speech: AutomaticSpeechMode.full);
        rules.alerts.next = const HazardAlert(
          kind: HazardAlertKind.object,
          message: 'Persona muy cerca, de frente.',
        );
        scene();
        expect(hostile.proposals, 1, reason: 'se consultó la política');
        expect(speaker.log, ['Persona muy cerca, de frente.']);
        expect(arbiter.current?.priority, AnnouncementPriority.critical);
        final record = runner.log.records.single;
        expect(record.policy, 'fija');
        expect(record.candidates.single.protected, isTrue);
        expect(record.candidates.single.rule, 'seguridad:object');
      },
    );

    test('piso de seguridad: puntuación baja del modelo no lo quita', () {
      runner.dispose();
      // Un «modelo» que solo propone narración con mucha confianza.
      final model = _FixedPolicy([
        AnnouncementCandidate(
          announcement: Announcement(
            message: 'Hay una silla.',
            priority: AnnouncementPriority.information,
            createdAt: clock,
          ),
          rule: 'modelo:narración',
          score: 0.99,
        ),
      ]);
      runner = build(policy: (_) => model);
      host.acquire('explorar', speech: AutomaticSpeechMode.full);
      rules.alerts.next = const HazardAlert(
        kind: HazardAlertKind.blocked,
        message: 'Algo tapa el camino.',
      );
      scene();
      expect(speaker.log.first, 'Algo tapa el camino.');
      expect(
        arbiter.current?.message,
        'Algo tapa el camino.',
        reason: 'la narración del modelo no corta al peligro',
      );
      final candidates = runner.log.records.single.candidates;
      expect(candidates.map((c) => c.rule), [
        'seguridad:blocked',
        'modelo:narración',
      ]);
      expect(candidates.first.protected, isTrue);
      expect(candidates.last.score, 0.99);
    });

    test('piso de seguridad también en modo solo críticos', () {
      host.acquire('navegación', speech: AutomaticSpeechMode.criticalOnly);
      rules.lights.next = _light(TrafficLightState.green);
      rules.narrator.next = 'Hay una silla.';
      scene();
      expect(speaker.log, isEmpty, reason: 'ni semáforo ni narración');
      rules.alerts.next = const HazardAlert(
        kind: HazardAlertKind.stairs,
        message: 'Escalón adelante.',
      );
      scene();
      expect(speaker.log, ['Escalón adelante.']);
      expect(runner.log.records.map((r) => r.mode), [
        AutomaticSpeechMode.criticalOnly,
        AutomaticSpeechMode.criticalOnly,
      ]);
    });

    test('la persona sí puede silenciar los avisos (no la política)', () {
      final lease = host.acquire('explorar', speech: AutomaticSpeechMode.full)
        ..alertsEnabled = false;
      rules.alerts.next = const HazardAlert(
        kind: HazardAlertKind.object,
        message: 'Persona muy cerca.',
      );
      scene();
      expect(speaker.log, isEmpty);
      expect(lease.alertsEnabled, isFalse);
    });

    test('el ejecutor solo envía los candidatos de la política', () {
      runner.dispose();
      final policy = _FixedPolicy([
        AnnouncementCandidate(
          announcement: Announcement(
            message: 'Candidato del modelo.',
            priority: AnnouncementPriority.response,
            createdAt: clock,
          ),
          rule: 'modelo:respuesta',
        ),
      ]);
      runner = build(policy: (_) => policy);
      host.acquire('explorar', speech: AutomaticSpeechMode.full);
      scene();
      expect(speaker.log, ['Candidato del modelo.']);
      policy.candidates = const [];
      speaker.finishCurrent();
      scene();
      expect(speaker.log, ['Candidato del modelo.']);
    });

    test('lo no anunciado sigue en la escena y en el registro', () {
      host.acquire('explorar', speech: AutomaticSpeechMode.full);
      scene([
        detected('chair', const Rect.fromLTRB(0.05, 0.6, 0.2, 0.9)),
        detected('cup', const Rect.fromLTRB(0.8, 0.5, 0.85, 0.55)),
        detected('cup', const Rect.fromLTRB(0.6, 0.5, 0.65, 0.55)),
      ]);
      expect(speaker.log, isEmpty);
      expect(host.scene!.objects.map((o) => o.label), ['chair', 'cup', 'cup']);
      final record = runner.log.records.single;
      expect(record.candidates, isEmpty);
      expect(record.labelCounts, {'chair': 1, 'cup': 2});
    });

    test('deduplicar y caducar sigue siendo del árbitro', () async {
      runner.dispose();
      final policy = _FixedPolicy([
        AnnouncementCandidate(
          announcement: Announcement(
            message: 'Semáforo en rojo.',
            priority: AnnouncementPriority.navigation,
            dedupKey: 'semáforo',
            createdAt: clock,
          ),
          rule: 'modelo:semáforo',
        ),
      ]);
      runner = build(policy: (_) => policy);
      host.acquire('explorar', speech: AutomaticSpeechMode.full);
      scene();
      scene();
      await _settle();
      final records = runner.log.records;
      expect(
        records.last.candidates.single.outcome,
        AnnouncementOutcome.duplicate,
      );
      expect(speaker.log, [
        'Semáforo en rojo.',
      ], reason: 'la política lo propuso dos veces; sonó una');
      policy.candidates = [
        AnnouncementCandidate(
          announcement: Announcement(
            message: 'Viejo.',
            priority: AnnouncementPriority.response,
            createdAt: clock.subtract(const Duration(minutes: 1)),
          ),
          rule: 'modelo:viejo',
        ),
      ];
      scene();
      await _settle();
      expect(
        runner.log.records.last.candidates.single.outcome,
        AnnouncementOutcome.expired,
      );
    });

    test('Explorar → búsqueda → ruta: misma política y mismas reglas', () {
      final policy = runner.policy;
      final explore = host.acquire(
        'explorar',
        speech: AutomaticSpeechMode.full,
      );
      scene();
      final searching = host.keepAlive(
        'navegación',
        speech: AutomaticSpeechMode.criticalOnly,
      )!;
      explore.release();
      scene();
      final route = host.acquire(
        'cámara de la navegación',
        speech: AutomaticSpeechMode.full,
      );
      scene();
      expect(identical(runner.policy, policy), isTrue);
      expect(rules.alerts.resets, 0, reason: 'los cooldowns siguen');
      expect(runner.log.records.map((r) => r.mode), [
        AutomaticSpeechMode.full,
        AutomaticSpeechMode.criticalOnly,
        AutomaticSpeechMode.full,
      ]);
      route.release();
      searching.release();
    });

    test('el estado de la navegación llega a la política (sin la ruta)', () {
      final navigation = _Navigation(active: true, enabled: true);
      final detach = runner.attachNavigation(navigation);
      host.acquire('cámara de la navegación', speech: AutomaticSpeechMode.full);
      scene();
      expect(runner.log.records.single.navigationActive, isTrue);
      expect(runner.log.records.single.guidanceEnabled, isTrue);
      detach();
      scene();
      expect(runner.log.records.last.navigationActive, isNull);
    });

    test('el semáforo de la heurística avisa a la pantalla (onAlert)', () {
      final lease = host.acquire('explorar', speech: AutomaticSpeechMode.full);
      final alerts = <HazardAlert>[];
      lease.onAlert = (alert, spoken) => alerts.add(alert);
      rules.lights.next = _light(TrafficLightState.red);
      scene();
      expect(speaker.log, ['Semáforo en rojo.']);
      expect(alerts.single.kind, HazardAlertKind.trafficLight);
      expect(
        runner.log.records.single.candidates.single.rule,
        'heurística:semáforo',
      );
    });
  });

  group('registro de decisiones', () {
    test('limitado: guarda solo los más recientes', () {
      final log = DecisionLog(capacity: 3);
      for (var i = 0; i < 5; i++) {
        log.record(
          _context(now: DateTime(2026, 10, 26, 12, 0, i)),
          policy: 'heurística',
          candidates: const [],
        );
      }
      expect(log.length, 3);
      expect(log.records.map((r) => r.at.second), [2, 3, 4]);
      log.clear();
      expect(log.records, isEmpty);
    });

    test('sin persistencia ni datos sensibles', () {
      final source = File(
        'lib/services/communication/decision_log.dart',
      ).readAsStringSync();
      for (final forbidden in [
        'dart:io',
        'path_provider',
        'shared_preferences',
        'research_store',
        'latitude',
        'longitude',
        'Uint8List',
      ]) {
        expect(source, isNot(contains(forbidden)), reason: forbidden);
      }
      final log = DecisionLog();
      final record = log.record(
        _context(),
        policy: 'heurística',
        candidates: [
          AnnouncementCandidate(
            announcement: Announcement(
              message: 'Texto que no se guarda',
              priority: AnnouncementPriority.information,
              createdAt: DateTime(2026),
            ),
            rule: 'heurística:narración',
          ),
        ],
      );
      expect(record.candidates.single.rule, 'heurística:narración');
      expect(
        record.candidates.single.toString(),
        isNot(contains('Texto que no se guarda')),
      );
    });
  });

  group('recuperación de la indicación (centralizada)', () {
    test('repite la indicación cortada al terminar el aviso', () async {
      final guidance = _Guidance()..lastSpokenAt = DateTime(2026, 10, 26, 12);
      var navigating = true;
      final recovery = GuidanceRecovery(
        guidance: guidance,
        isNavigating: () => navigating,
        now: () => DateTime(2026, 10, 26, 12, 0, 5),
      );
      final spoken = Completer<void>();
      recovery.afterAlert(spoken.future);
      expect(guidance.repeats, 0, reason: 'espera a que termine el aviso');
      spoken.complete();
      await _settle();
      expect(guidance.repeats, 1);

      // Si la ruta ya terminó cuando acaba el aviso, no repite.
      navigating = false;
      final second = Completer<void>();
      recovery.afterAlert(second.future);
      second.complete();
      await _settle();
      expect(guidance.repeats, 1);
    });

    test('no repite si la indicación es vieja o están silenciadas', () async {
      final guidance = _Guidance()..lastSpokenAt = DateTime(2026, 10, 26, 12);
      final late = GuidanceRecovery(
        guidance: guidance,
        isNavigating: () => true,
        now: () => DateTime(2026, 10, 26, 12, 0, 9),
      );
      late.afterAlert(Future.value());
      await _settle();
      expect(guidance.repeats, 0, reason: 'más de 8 s: no la cortó');
      guidance.enabled = false;
      GuidanceRecovery(
        guidance: guidance,
        isNavigating: () => true,
        now: () => DateTime(2026, 10, 26, 12, 0, 1),
      ).afterAlert(Future.value());
      await _settle();
      expect(guidance.repeats, 0);
      expect(
        GuidanceRecovery(
          guidance: _Guidance(),
          isNavigating: () => true,
        ).navigationContext(DateTime(2026)).sinceLastGuidance,
        isNull,
      );
    });
  });
}

const _anyAnnouncement = _ConstAnnouncement();

/// Solo para el test de construcción (el valor no importa).
class _ConstAnnouncement implements Announcement {
  const _ConstAnnouncement();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _snapshot = MobilityPerception().update(
  objects: const [],
  frameWidth: frameWidth,
  frameHeight: frameHeight,
  generation: 1,
  timestamp: at(1000),
);

PolicyContext _context({
  AutomaticSpeechMode mode = AutomaticSpeechMode.full,
  bool enabled = true,
  bool urgent = false,
  bool voiceFree = true,
  DateTime? now,
}) => PolicyContext(
  now: now ?? at(1000),
  scene: SceneState(
    status: PerceptionStatus.running,
    generation: 1,
    updatedAt: at(1000),
    detection: _result(const []),
    mobility: _snapshot,
  ),
  mode: mode,
  alertsEnabled: enabled,
  narratorConfig: const SceneNarratorConfig(),
  communication: CommunicationState(
    urgentSpeaking: urgent,
    voiceFree: voiceFree,
  ),
);

Future<void> _settle() => Future<void>.delayed(Duration.zero);

TrafficLightAnnouncement _light(TrafficLightState state) =>
    TrafficLightAnnouncement(
      state: state,
      pedestrian: false,
      message: 'Semáforo en ${state.spanishLabel}.',
      changed: true,
    );

/// Las reglas con piezas de mentira, para comparar.
class _Rules {
  _Rules(this.alerts, this.narrator, this.lights)
    : speech = AutomaticSpeech(
        trafficLights: lights,
        alerts: alerts,
        narrator: narrator,
      );

  factory _Rules.of(
    HazardAlertKind? alert,
    TrafficLightState? light,
    String? narration,
  ) => _Rules(
    _Alerts()
      ..next = alert == null
          ? null
          : HazardAlert(kind: alert, message: 'Peligro ${alert.name}.'),
    _Narrator()..next = narration,
    _Lights()..next = light == null ? null : _light(light),
  );

  final _Alerts alerts;
  final _Narrator narrator;
  final _Lights lights;
  final AutomaticSpeech speech;
}

class _FixedPolicy implements AnnouncementPolicy {
  _FixedPolicy(this.candidates);

  List<AnnouncementCandidate> candidates;
  int proposals = 0;

  @override
  String get name => 'fija';

  @override
  List<AnnouncementCandidate> propose(PolicyContext context) {
    proposals++;
    return candidates;
  }

  @override
  void reset() {}
}

class _Navigation implements NavigationContextSource {
  _Navigation({required this.active, required this.enabled});

  final bool active;
  final bool enabled;

  @override
  NavigationPolicyContext navigationContext(DateTime now) =>
      NavigationPolicyContext(active: active, guidanceEnabled: enabled);
}

class _Guidance implements VoiceGuidance {
  @override
  DateTime? lastSpokenAt;

  @override
  bool enabled = true;

  int repeats = 0;

  @override
  void repeat() => repeats++;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Speaker {
  final log = <String>[];
  final _open = <Completer<void>>[];

  Future<void> speak(String text, {required bool listenAfter, int? turn}) {
    log.add(text);
    for (final previous in _open) {
      if (!previous.isCompleted) previous.complete();
    }
    final completer = Completer<void>();
    _open.add(completer);
    return completer.future;
  }

  void finishCurrent() {
    for (final completer in _open) {
      if (!completer.isCompleted) completer.complete();
    }
  }
}

class _Alerts implements HazardAlertManager {
  HazardAlert? next;
  int evaluations = 0;
  int resets = 0;

  @override
  HazardAlert? evaluate({
    required MobilitySnapshot snapshot,
    required List<HazardAssessment> assessments,
    required DateTime now,
    bool trafficLightInView = false,
  }) {
    evaluations++;
    final alert = next;
    next = null;
    return alert;
  }

  @override
  void reset() => resets++;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Narrator implements SceneNarrator {
  String? next;
  int evaluations = 0;
  final marked = <DateTime>[];

  @override
  SceneNarratorConfig get config => const SceneNarratorConfig();

  @override
  String? evaluate({
    required MobilitySnapshot snapshot,
    required List<HazardAssessment> assessments,
    required DateTime now,
  }) {
    evaluations++;
    final narration = next;
    next = null;
    return narration;
  }

  @override
  void markSpoken(DateTime now) => marked.add(now);

  @override
  void reset() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Lights implements TrafficLightAnnouncer {
  TrafficLightAnnouncement? next;
  int takes = 0;

  /// Sin semáforo a la vista, salvo que la prueba lo ponga.
  @override
  DetectedObject? current;

  @override
  TrafficLightAnnouncement? take(DateTime now, {bool onlyChange = false}) {
    takes++;
    final light = next;
    next = null;
    return light;
  }

  @override
  void reset() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

PerceptionEngine _engine({
  FusionTraceCollector? fusionTrace,
  HazardTraceSink? hazardTrace,
}) => PerceptionEngine(
  fusionTrace: fusionTrace,
  hazardTrace: hazardTrace,
  camera: CameraService(sessionFactory: const _NoCamera()),
  detectionFactory: (onFatalError) => ObjectDetectionService(
    onFatalError: onFatalError,
    inferenceBridge: _Bridge(),
  ),
  depthAnalyzer: _Depth(),
  segmentationAnalyzer: _Segmentation(),
);

DetectionResult _result(List<DetectedObject> objects) => DetectionResult(
  objects: objects,
  metrics: const PipelineMetrics(
    framePreparation: Duration.zero,
    yuvToRgb: Duration.zero,
    rotation: Duration.zero,
    resize: Duration.zero,
    tensorPreparation: Duration.zero,
    flutterToNative: Duration.zero,
    nativeToFlutter: Duration.zero,
    tflite: Duration.zero,
    postprocess: Duration.zero,
    boundingBoxTransform: Duration.zero,
    colorAnalysis: Duration.zero,
    total: Duration.zero,
  ),
  inferencesPerSecond: 2,
  frameWidth: frameWidth,
  frameHeight: frameHeight,
);

class _NoCamera implements CameraSessionFactory {
  const _NoCamera();

  @override
  Future<CameraSession?> createBackCameraSession() async => null;
}

class _Bridge implements YoloInferenceBridge {
  @override
  Future<void> initializeModel() async {}

  @override
  Future<YoloInferenceResult> runInference(Float32List input) =>
      throw UnimplementedError();

  @override
  Future<void> dispose() async {}
}

class _Depth implements DepthAnalyzer {
  @override
  Future<void> initialize() async {}

  @override
  Future<DepthObservation> analyze({
    required Uint8List orientedRgb,
    required int width,
    required int height,
    required int generation,
    Duration schedulerWaitTime = Duration.zero,
    Duration rgbCopyTime = Duration.zero,
  }) => throw UnimplementedError();

  @override
  Future<void> suspend() async {}

  @override
  Future<void> dispose() async {}
}

class _Segmentation implements SegmentationAnalyzer {
  @override
  Future<void> initialize() async {}

  @override
  Future<SegmentationObservation> analyze({
    required Uint8List orientedRgb,
    required int width,
    required int height,
    required int generation,
    Duration rgbCopyTime = Duration.zero,
  }) => throw UnimplementedError();

  @override
  Future<void> suspend() async {}

  @override
  Future<void> dispose() async {}
}
