import '../../models/traffic_light_observation.dart';
import '../mobility/mobility_perception.dart';
import '../traffic_light/traffic_light_announcer.dart';
import '../voice/voice_assistant.dart';
import 'hazard_alerts.dart';
import 'hazard_scorer.dart';
import 'scene_narrator.dart';

/// Lo que la cámara puede decir de golpe (semáforo y avisos), para traer su
/// audio con la voz de Ethan de antemano. El semáforo va primero.
List<String> announcementPhrases() => [
  ...trafficLightPhrases(),
  ...commonAlertPhrases(),
];

/// Qué dice la cámara por su cuenta en un frame.
enum AutomaticSpeechKind { alert, trafficLight, narration }

/// Vibración que acompaña un aviso.
enum AlertHaptic { heavy, medium }

class AutomaticSpeechDecision {
  const AutomaticSpeechDecision._(
    this.kind,
    this.message, {
    this.alert,
    this.haptic,
  });

  final AutomaticSpeechKind kind;
  final String message;

  /// El aviso que se emite (peligro o semáforo); `null` en la narración.
  final HazardAlert? alert;
  final AlertHaptic? haptic;
}

/// La política actual de lo que la cámara dice sola, separada de la
/// pantalla (sin cambiarla):
///
/// 1. un aviso de peligro, siempre que los avisos estén activos;
/// 2. si no, el semáforo, salvo que Ethan esté diciendo otro aviso;
/// 3. si no, la narración, solo con la voz libre ([voiceFreeForNarration]).
///
/// Un aviso o el semáforo cuentan como narración dicha (la siguiente
/// narración espera su intervalo).
class AutomaticSpeech {
  AutomaticSpeech({
    required this.trafficLights,
    SceneNarratorConfig narratorConfig = const SceneNarratorConfig(),
    HazardAlertManager? alerts,
    SceneNarrator? narrator,
  }) : alerts = alerts ?? HazardAlertManager(),
       narrator = narrator ?? SceneNarrator(narratorConfig);

  final HazardAlertManager alerts;

  /// Cambia con el ritmo de narración de la pantalla que habla (más
  /// espaciada durante la navegación).
  SceneNarrator narrator;

  /// El estado del semáforo lo lleva la percepción; aquí solo se toma el
  /// anuncio pendiente. Cambia si la percepción se reemplaza (modo
  /// investigación).
  TrafficLightAnnouncer trafficLights;

  /// Todo junto, como siempre: [evaluateSafety] y, si no hay peligro,
  /// [evaluateAfterSafety].
  AutomaticSpeechDecision? evaluate({
    required MobilitySnapshot snapshot,
    required List<HazardAssessment> assessments,
    required bool enabled,
    required bool urgentSpeaking,
    required bool voiceFree,
    bool criticalOnly = false,
  }) {
    final alert = evaluateSafety(
      snapshot: snapshot,
      assessments: assessments,
      enabled: enabled,
    );
    if (alert != null) return alertDecision(alert);
    return evaluateAfterSafety(
      snapshot: snapshot,
      assessments: assessments,
      enabled: enabled,
      urgentSpeaking: urgentSpeaking,
      voiceFree: voiceFree,
      criticalOnly: criticalOnly,
    );
  }

  /// Regla de seguridad: el peligro inmediato en el camino, si toca
  /// avisarlo (con sus cooldowns). Si lo hay, cuenta como narración dicha.
  HazardAlert? evaluateSafety({
    required MobilitySnapshot snapshot,
    required List<HazardAssessment> assessments,
    required bool enabled,
  }) {
    if (!enabled) return null;
    final now = snapshot.timestamp;
    final alert = alerts.evaluate(
      snapshot: snapshot,
      assessments: assessments,
      now: now,
      trafficLightInView: trafficLights.current != null,
    );
    if (alert != null) narrator.markSpoken(now);
    return alert;
  }

  /// La decisión de decir un peligro.
  static AutomaticSpeechDecision alertDecision(HazardAlert alert) =>
      AutomaticSpeechDecision._(
        AutomaticSpeechKind.alert,
        alert.message,
        alert: alert,
        haptic: hapticFor(alert),
      );

  /// Lo demás, solo cuando la regla de seguridad no dio un peligro en este
  /// frame: el semáforo y, con la voz libre, la narración.
  AutomaticSpeechDecision? evaluateAfterSafety({
    required MobilitySnapshot snapshot,
    required List<HazardAssessment> assessments,
    required bool enabled,
    required bool urgentSpeaking,
    required bool voiceFree,
    bool criticalOnly = false,
    bool trafficLightSpeaking = false,
  }) {
    // Solo peligros (p. ej. buscando el destino, sin cámara a la vista): ni
    // semáforo ni narración.
    if (!enabled || criticalOnly) return null;
    final now = snapshot.timestamp;
    // El semáforo va después de los peligros y antes de la narración: la
    // interrumpe, pero no corta un aviso que Ethan esté diciendo. Si lo que
    // suena es el propio semáforo y cambia de color, el color nuevo lo corta
    // (no se termina de decir un color que ya no es).
    if (!urgentSpeaking || trafficLightSpeaking) {
      final light = trafficLights.take(
        now,
        onlyChange: urgentSpeaking && trafficLightSpeaking,
      );
      if (light != null) {
        narrator.markSpoken(now);
        // Los vehículos que se ven no se avisan uno a uno: van en la frase.
        final vehicles = snapshot.objects.any(
          (o) => o.track.confirmed && isVehicle(o.object.label),
        );
        final message = vehicles
            ? trafficLightWithVehicles(light)
            : light.message;
        final lightAlert = HazardAlert(
          kind: HazardAlertKind.trafficLight,
          message: message,
        );
        return AutomaticSpeechDecision._(
          AutomaticSpeechKind.trafficLight,
          message,
          alert: lightAlert,
          haptic: hapticFor(
            lightAlert,
            heavy: light.state == TrafficLightState.red,
          ),
        );
      }
    }
    if (!voiceFree) return null;
    final narration = narrator.evaluate(
      snapshot: snapshot,
      assessments: assessments,
      now: now,
    );
    return narration == null
        ? null
        : AutomaticSpeechDecision._(AutomaticSpeechKind.narration, narration);
  }

  /// Al cambiar de sesión o activar/silenciar los avisos.
  void reset() {
    alerts.reset();
    narrator.reset();
    trafficLights.reset();
  }

  /// Fuerte para un choque (objeto, bloqueo, superficie cercana), para un
  /// bache, borde de andén o calzada a los pies (P0) o un semáforo en rojo;
  /// media para lo demás.
  static AlertHaptic hapticFor(HazardAlert alert, {bool heavy = false}) =>
      switch (alert.kind) {
        HazardAlertKind.object ||
        HazardAlertKind.blocked ||
        HazardAlertKind.closeSurface => AlertHaptic.heavy,
        HazardAlertKind.groundDrop || HazardAlertKind.road
            when alert.level == HazardAlertLevel.critical =>
          AlertHaptic.heavy,
        _ when heavy => AlertHaptic.heavy,
        _ => AlertHaptic.medium,
      };
}

/// La narración no interrumpe a Ethan mientras habla, escucha o conversa con
/// la persona (le puede seguir hablando sin decir su nombre); los avisos de
/// peligro sí.
bool voiceFreeForNarration(VoiceAssistant? voice) =>
    voice == null ||
    (!voice.inConversation &&
        (voice.activity == VoiceActivity.idle || voice.listeningInBackground));
