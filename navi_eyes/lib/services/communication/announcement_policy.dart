import '../hazard/automatic_speech.dart';
import '../hazard/hazard_alerts.dart';
import '../hazard/scene_narrator.dart';
import '../perception/perception_host.dart';
import '../perception/scene_state.dart';
import 'announcement.dart';

/// Lo necesario de la navegación para decidir qué decir. Sin texto de las
/// indicaciones, sin coordenadas ni la ruta: solo el estado.
class NavigationPolicyContext {
  const NavigationPolicyContext({
    required this.active,
    required this.guidanceEnabled,
    this.sinceLastGuidance,
  });

  /// Hay una ruta activa.
  final bool active;

  /// Las indicaciones habladas están activas (no «silencia las indicaciones»).
  final bool guidanceEnabled;

  /// Tiempo desde la última indicación dicha; `null` si aún no hubo.
  final Duration? sinceLastGuidance;
}

/// Quien sabe de la navegación (la pantalla de navegación) da su estado.
abstract interface class NavigationContextSource {
  NavigationPolicyContext navigationContext(DateTime now);
}

/// Lo relevante de la comunicación: qué suena y si la voz está libre. La
/// política lo lee, nunca habla ni toca el árbitro.
class CommunicationState {
  const CommunicationState({
    required this.urgentSpeaking,
    required this.voiceFree,
    this.currentPriority,
    this.pendingCount = 0,
    this.trafficLightSpeaking = false,
  });

  /// Suena un aviso (peligro o semáforo).
  final bool urgentSpeaking;

  /// Lo que suena es el semáforo: si cambia de color, el nuevo lo corta.
  final bool trafficLightSpeaking;

  /// Ethan no habla, no escucha una orden ni conversa
  /// ([voiceFreeForNarration]).
  final bool voiceFree;

  /// Prioridad de lo que suena ahora; `null` en silencio.
  final AnnouncementPriority? currentPriority;

  /// Cuántas locuciones esperan turno.
  final int pendingCount;
}

/// Todo lo que una política necesita para proponer qué decir en un frame.
class PolicyContext {
  const PolicyContext({
    required this.now,
    required this.scene,
    required this.mode,
    required this.alertsEnabled,
    required this.narratorConfig,
    required this.communication,
    this.navigation,
    this.safety = const [],
  });

  final DateTime now;

  /// La escena completa de la percepción: todas las detecciones relevantes,
  /// se anuncien o no.
  final SceneState scene;

  /// Qué puede decir la cámara sola en la pantalla que está arriba.
  final AutomaticSpeechMode mode;

  /// Avisos activos en esa pantalla («silencia los avisos»).
  final bool alertsEnabled;

  /// Ritmo de narración de esa pantalla.
  final SceneNarratorConfig narratorConfig;

  final CommunicationState communication;

  /// Estado de la navegación, si hay una pantalla de navegación abierta.
  final NavigationPolicyContext? navigation;

  /// Lo que ya decidió el piso de seguridad en este frame ([SafetyRules]).
  /// Siempre se dice; la política puede tenerlo en cuenta pero no quitarlo.
  final List<AnnouncementCandidate> safety;

  PolicyContext withSafety(List<AnnouncementCandidate> safety) => PolicyContext(
    now: now,
    scene: scene,
    mode: mode,
    alertsEnabled: alertsEnabled,
    narratorConfig: narratorConfig,
    communication: communication,
    navigation: navigation,
    safety: List.unmodifiable(safety),
  );
}

/// Un candidato a decirse, con la regla que lo produjo (para el registro y
/// para comparar después heurística y modelo).
class AnnouncementCandidate {
  /// Lo que propone una política. Nunca es protegido: solo el piso de
  /// seguridad crea candidatos protegidos.
  const AnnouncementCandidate({
    required this.announcement,
    required this.rule,
    this.alert,
    this.score,
  }) : protected = false;

  const AnnouncementCandidate._protected({
    required this.announcement,
    required this.rule,
    this.alert,
  }) : protected = true,
       score = null;

  final Announcement announcement;

  /// Qué regla lo produjo («seguridad:object», «heurística:semáforo»…).
  final String rule;

  /// Lo produjo el piso de seguridad: se dice siempre, sin importar la
  /// política ni su puntuación.
  final bool protected;

  /// El aviso (peligro o semáforo) para quien lo muestra en pantalla y para
  /// repetir la indicación de la ruta al terminar.
  final HazardAlert? alert;

  /// Puntuación de la política (el modelo de pesos); la heurística no puntúa.
  final double? score;
}

/// Decide qué decir a partir de lo percibido: produce candidatos, no habla.
/// Es el punto intercambiable: hoy [HeuristicPolicy], después el modelo de
/// pesos. Los peligros del piso de seguridad no pasan por aquí: llegan ya
/// decididos en [PolicyContext.safety] y se dicen igual.
abstract interface class AnnouncementPolicy {
  /// Nombre para el registro de decisiones.
  String get name;

  /// Candidatos de este frame, en orden de preferencia.
  List<AnnouncementCandidate> propose(PolicyContext context);

  /// Empieza de cero (al activar o silenciar los avisos, al pausar la app).
  void reset();
}

/// El piso de seguridad: la regla de peligro inmediato (choque, bloqueo,
/// escalón, superficie, obstáculo, calzada) con sus cooldowns.
///
/// Es la única fuente de candidatos protegidos y corre antes que cualquier
/// política, también en modo solo críticos. Ninguna política ni el modelo
/// de pesos pueden quitarlo, rebajarlo ni silenciarlo con una puntuación:
/// solo la persona, con «silencia los avisos».
class SafetyRules {
  SafetyRules(this.speech);

  /// Las reglas de siempre (comparte cooldowns con la heurística).
  final AutomaticSpeech speech;

  List<AnnouncementCandidate> evaluate(PolicyContext context) {
    if (context.mode == AutomaticSpeechMode.none) return const [];
    final snapshot = context.scene.mobility;
    if (snapshot == null) return const [];
    final alert = speech.evaluateSafety(
      snapshot: snapshot,
      assessments: context.scene.assessments,
      enabled: context.alertsEnabled,
    );
    if (alert == null) return const [];
    final decision = AutomaticSpeech.alertDecision(alert);
    return [
      AnnouncementCandidate._protected(
        announcement: Announcement(
          message: decision.message,
          // P0 interrumpe todo; P1 va con el semáforo y la ruta: espera a que
          // termine lo que suena, pero no se descarta.
          priority: alert.level == HazardAlertLevel.critical
              ? AnnouncementPriority.critical
              : AnnouncementPriority.navigation,
          // P1 no corta a Ethan mientras responde a la persona.
          waitsForResponse: alert.level == HazardAlertLevel.high,
          kind: AnnouncementKind.hazard,
          dedupKey: 'peligro',
          haptic: decision.haptic,
          createdAt: context.now,
        ),
        rule: 'seguridad:${alert.kind.name}',
        alert: alert,
      ),
    ];
  }
}
