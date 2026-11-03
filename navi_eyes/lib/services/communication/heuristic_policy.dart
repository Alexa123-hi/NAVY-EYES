import '../hazard/automatic_speech.dart';
import '../perception/perception_host.dart';
import 'announcement.dart';
import 'announcement_policy.dart';

/// Las reglas actuales de NAVI-EYES como política: después del piso de
/// seguridad, el semáforo (si no suena otro aviso) y, con la voz libre, la
/// narración. Produce exactamente lo que decía [AutomaticSpeech] antes.
class HeuristicPolicy implements AnnouncementPolicy {
  HeuristicPolicy(this.speech);

  /// Las reglas de siempre (comparte cooldowns con [SafetyRules]).
  final AutomaticSpeech speech;

  @override
  String get name => 'heurística';

  @override
  List<AnnouncementCandidate> propose(PolicyContext context) {
    // Con un peligro en este frame no se dice nada más (como siempre).
    if (context.safety.isNotEmpty) return const [];
    final snapshot = context.scene.mobility;
    if (snapshot == null || context.mode == AutomaticSpeechMode.none) {
      return const [];
    }
    final full = context.mode == AutomaticSpeechMode.full;
    final decision = speech.evaluateAfterSafety(
      snapshot: snapshot,
      assessments: context.scene.assessments,
      enabled: context.alertsEnabled,
      urgentSpeaking: context.communication.urgentSpeaking,
      trafficLightSpeaking: context.communication.trafficLightSpeaking,
      voiceFree: full && context.communication.voiceFree,
      criticalOnly: !full,
    );
    if (decision == null) return const [];
    return switch (decision.kind) {
      AutomaticSpeechKind.trafficLight => [
        AnnouncementCandidate(
          announcement: Announcement(
            message: decision.message,
            priority: AnnouncementPriority.navigation,
            kind: AnnouncementKind.trafficLight,
            dedupKey: 'semáforo',
            haptic: decision.haptic,
            createdAt: context.now,
          ),
          rule: 'heurística:semáforo',
          alert: decision.alert,
        ),
      ],
      AutomaticSpeechKind.narration => [
        AnnouncementCandidate(
          announcement: Announcement(
            message: decision.message,
            priority: AnnouncementPriority.information,
            kind: AnnouncementKind.narration,
            dedupKey: 'narración',
            createdAt: context.now,
          ),
          rule: 'heurística:narración',
        ),
      ],
      // Los peligros los da el piso de seguridad, nunca la política.
      AutomaticSpeechKind.alert => const [],
    };
  }

  /// Las reglas son compartidas con el piso de seguridad: las reinicia quien
  /// ejecuta ([AutomaticAnnouncements.reset]); aquí no hay estado propio.
  @override
  void reset() {}
}
