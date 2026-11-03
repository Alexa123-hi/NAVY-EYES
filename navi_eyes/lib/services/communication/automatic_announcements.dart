import 'dart:async';

import 'package:flutter/widgets.dart';

import '../hazard/automatic_speech.dart';
import '../hazard/scene_narrator.dart';
import '../perception/perception_engine.dart';
import '../perception/perception_host.dart';
import '../perception/scene_state.dart';
import '../traffic_light/traffic_light_announcer.dart';
import 'announcement.dart';
import 'announcement_policy.dart';
import 'decision_log.dart';
import 'heuristic_policy.dart';
import 'speech_arbiter.dart';

/// Crea la política sobre las reglas de siempre (inyectable: hoy
/// [HeuristicPolicy], después el modelo de pesos).
typedef AnnouncementPolicyFactory =
    AnnouncementPolicy Function(AutomaticSpeech rules);

/// Lo que la cámara dice por su cuenta, para toda la app. Solo ejecuta:
///
/// escena → [PolicyContext] → piso de seguridad ([SafetyRules]) → política
/// ([AnnouncementPolicy]) → registro ([DecisionLog]) → árbitro
/// ([SpeechArbiter]).
///
/// No decide qué decir (eso es la política) ni cuándo (eso es el árbitro).
/// Garantiza que los peligros del piso de seguridad se envíen siempre, haga
/// lo que haga la política.
///
/// Vive al nivel de la app, junto al [PerceptionHost]: una sola instancia de
/// las reglas para todas las pantallas, así sus cooldowns no se reinician al
/// pasar de Explorar entorno a la navegación. Solo habla por el lease
/// autorizado ([PerceptionHost.speakerLease]) y según su modo.
class AutomaticAnnouncements with WidgetsBindingObserver {
  AutomaticAnnouncements({
    required this.host,
    required this.arbiter,
    required this.voiceFree,
    AutomaticSpeech? speech,
    AnnouncementPolicyFactory? policy,
    DecisionLog? log,
    DateTime Function()? now,
    bool observeLifecycle = true,
  }) : _policyFactory = policy ?? HeuristicPolicy.new,
       log = log ?? DecisionLog(),
       _now = now ?? DateTime.now,
       _observesLifecycle = observeLifecycle {
    if (speech != null) _useRules(speech);
    host.addSceneListener(_onScene);
    if (observeLifecycle) WidgetsBinding.instance.addObserver(this);
  }

  final PerceptionHost host;
  final SpeechArbiter arbiter;

  /// La narración no interrumpe a Ethan mientras habla, escucha o conversa
  /// ([voiceFreeForNarration]).
  final bool Function() voiceFree;

  /// Lo decidido en los últimos frames (solo memoria).
  final DecisionLog log;

  final AnnouncementPolicyFactory _policyFactory;
  final DateTime Function() _now;
  final bool _observesLifecycle;

  /// Las reglas de siempre (una sola instancia: sus cooldowns persisten).
  AutomaticSpeech get speech => _speech!;
  AutomaticSpeech? _speech;

  /// El piso de seguridad y la política en uso.
  SafetyRules get safety => _safety!;
  SafetyRules? _safety;
  AnnouncementPolicy get policy => _policy!;
  AnnouncementPolicy? _policy;

  PerceptionEngine? _engine;
  PerceptionLease? _lastSpeaker;
  int _lastResets = 0;
  final _navigation = <NavigationContextSource>[];

  /// La pantalla de navegación da su estado mientras está abierta.
  VoidCallback attachNavigation(NavigationContextSource source) {
    _navigation.add(source);
    return () => _navigation.remove(source);
  }

  void _useRules(AutomaticSpeech speech) {
    _speech = speech;
    _safety = SafetyRules(speech);
    _policy = _policyFactory(speech);
  }

  void _onScene(SceneState scene) {
    final engine = host.engine;
    if (engine == null) return;
    _bindEngine(engine);
    final lease = host.speakerLease;
    if (lease == null || lease.speech == AutomaticSpeechMode.none) return;
    if (scene.mobility == null) return;
    // Activar o silenciar los avisos empieza de cero, como antes. Cambiar de
    // pantalla (Explorar → navegación) no: los cooldowns siguen.
    if (identical(lease, _lastSpeaker) &&
        lease.announcementResets != _lastResets) {
      reset();
    }
    _lastSpeaker = lease;
    _lastResets = lease.announcementResets;
    if (!identical(speech.narrator.config, lease.narratorConfig)) {
      speech.narrator = SceneNarrator(lease.narratorConfig);
    }
    final now = _now();
    final base = PolicyContext(
      now: now,
      scene: scene,
      mode: lease.speech,
      alertsEnabled: lease.alertsEnabled,
      narratorConfig: lease.narratorConfig,
      communication: CommunicationState(
        urgentSpeaking: arbiter.speakingUrgent,
        voiceFree: voiceFree(),
        currentPriority: arbiter.current?.priority,
        pendingCount: arbiter.pending.length,
        trafficLightSpeaking:
            arbiter.current?.kind == AnnouncementKind.trafficLight,
      ),
      navigation: _navigation.isEmpty
          ? null
          : _navigation.last.navigationContext(now),
    );
    // Primero el piso de seguridad: lo que diga la política no lo quita.
    final protected = safety.evaluate(base);
    final context = base.withSafety(protected);
    final proposed = policy.propose(context);
    final candidates = [
      ...protected,
      for (final candidate in proposed)
        if (!candidate.protected) candidate,
    ];
    final record = log.record(
      context,
      policy: policy.name,
      candidates: candidates,
    );
    for (var i = 0; i < candidates.length; i++) {
      final candidate = candidates[i];
      final entry = record.candidates[i];
      final outcome = arbiter.submit(candidate.announcement)
        ..then((value) => entry.outcome = value);
      final spoken = outcome.then((_) {});
      if (candidate.alert case final alert?) {
        lease.onAlert?.call(alert, spoken);
      }
      unawaited(spoken);
    }
  }

  /// El semáforo se anuncia con lo que percibe el engine actual (cambia si
  /// el modo investigación usa uno propio).
  void _bindEngine(PerceptionEngine engine) {
    final previous = _engine;
    if (identical(engine, previous)) return;
    _engine = engine;
    final speech = _speech;
    if (speech == null) {
      _useRules(
        AutomaticSpeech(
          trafficLights: TrafficLightAnnouncer.forTracker(engine.trafficLights),
        ),
      );
    } else if (previous != null) {
      // Otro engine (el del modo investigación, o el de después): su semáforo.
      speech.trafficLights = TrafficLightAnnouncer.forTracker(
        engine.trafficLights,
      );
    }
  }

  /// Empieza de cero (avisos, narración, semáforo y la política).
  void reset() {
    _speech?.reset();
    _policy?.reset();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Al pausar o volver a la app, la escena es otra: como antes.
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.resumed) {
      reset();
    }
  }

  void dispose() {
    host.removeSceneListener(_onScene);
    if (_observesLifecycle) WidgetsBinding.instance.removeObserver(this);
  }
}

/// Da acceso a [AutomaticAnnouncements] desde las pantallas (la navegación
/// le da su estado).
class AnnouncementsScope extends InheritedWidget {
  const AnnouncementsScope({
    super.key,
    required this.announcements,
    required super.child,
  });

  final AutomaticAnnouncements announcements;

  static AutomaticAnnouncements? maybeOf(BuildContext context) => context
      .getInheritedWidgetOfExactType<AnnouncementsScope>()
      ?.announcements;

  @override
  bool updateShouldNotify(AnnouncementsScope oldWidget) =>
      !identical(announcements, oldWidget.announcements);
}
