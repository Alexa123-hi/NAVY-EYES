import '../navigation/voice_guidance.dart';
import 'announcement_policy.dart';

/// Repite la indicación de la ruta que un aviso cortó, con la regla de
/// siempre: si las indicaciones están activas y la última se dijo hace poco
/// ([window]), al terminar el aviso se repite (si la ruta sigue activa).
///
/// También da a las políticas el estado de la navegación
/// ([NavigationContextSource]).
class GuidanceRecovery implements NavigationContextSource {
  GuidanceRecovery({
    required this.guidance,
    required this.isNavigating,
    DateTime Function()? now,
    this.window = defaultWindow,
  }) : _now = now ?? DateTime.now;

  /// Un aviso que llega más tarde no cortó ninguna indicación.
  static const defaultWindow = Duration(seconds: 8);

  final VoiceGuidance guidance;

  /// La ruta sigue activa (y la pantalla abierta).
  final bool Function() isNavigating;
  final Duration window;
  final DateTime Function() _now;

  /// Se llama al emitir un aviso; [spoken] termina cuando acaba de sonar.
  void afterAlert(Future<void> spoken) {
    final spokenAt = guidance.lastSpokenAt;
    if (!guidance.enabled || spokenAt == null) return;
    if (_now().difference(spokenAt) > window) return;
    spoken.then((_) {
      if (isNavigating()) guidance.repeat();
    });
  }

  @override
  NavigationPolicyContext navigationContext(DateTime now) {
    final spokenAt = guidance.lastSpokenAt;
    return NavigationPolicyContext(
      active: isNavigating(),
      guidanceEnabled: guidance.enabled,
      sinceLastGuidance: spokenAt == null ? null : now.difference(spokenAt),
    );
  }
}
