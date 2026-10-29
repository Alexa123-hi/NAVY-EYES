import 'dart:async';

import 'package:flutter/widgets.dart';

import '../communication/guidance_recovery.dart';
import '../hazard/scene_narrator.dart';
import '../voice/voice_commands.dart';
import 'navigation_coordinator.dart';
import 'voice_guidance.dart';

/// Narración más espaciada mientras se camina una ruta, para dejar sitio a
/// las indicaciones.
const walkingNarration = SceneNarratorConfig(
  minimumInterval: Duration(seconds: 6),
  repeatAfter: Duration(seconds: 30),
);

/// Lo que se dice al empezar la ruta cuando la cámara acompaña.
const cameraRouteStartNote =
    'Lleva el teléfono a la altura del pecho, mirando al frente: te avisaré '
    'de obstáculos en el camino.';

/// Una navegación: el coordinador de la ruta, sus indicaciones habladas y la
/// repetición de la indicación que corta un aviso. No duplica nada: es la
/// lógica de siempre ([NavigationCoordinator], [VoiceGuidance],
/// [GuidanceRecovery]) reunida en un solo dueño.
///
/// La app tiene una compartida para Explorar entorno y la hoja de destino:
/// así la ruta sigue al cerrar la búsqueda y se muestra sobre la cámara. La
/// pantalla de navegación clásica crea la suya (como antes) cuando no se le
/// pasa una.
class NavigationSession extends ChangeNotifier {
  NavigationSession({
    NavigationCoordinator? coordinator,
    Speaker? speaker,
    String? startNote = cameraRouteStartNote,
  }) : _ownsCoordinator = coordinator == null,
       coordinator = coordinator ?? NavigationCoordinator() {
    guidance = VoiceGuidance(
      coordinator: this.coordinator,
      speaker: speaker,
      startNote: startNote,
    );
    recovery = GuidanceRecovery(
      guidance: guidance,
      isNavigating: () => !_disposed && this.coordinator.isNavigating,
    );
    // Después del guiado: cuando avisa, el guiado ya procesó el cambio.
    this.coordinator.addListener(_onCoordinatorChanged);
  }

  bool _notifiedNavigating = false;

  void _onCoordinatorChanged() {
    _notifiedNavigating = coordinator.isNavigating;
    notifyListeners();
    // Al iniciar, el coordinador avisa «navegando» justo antes de quedar
    // navegando ([isNavigating]) y no vuelve a avisar: se avisa otra vez en
    // cuanto cambia, para que la interfaz no espere al siguiente GPS.
    scheduleMicrotask(() {
      if (_disposed || coordinator.isNavigating == _notifiedNavigating) return;
      _notifiedNavigating = coordinator.isNavigating;
      notifyListeners();
    });
  }

  final NavigationCoordinator coordinator;
  late final VoiceGuidance guidance;
  late final GuidanceRecovery recovery;
  final bool _ownsCoordinator;
  bool _disposed = false;

  bool get isNavigating => coordinator.isNavigating;

  /// La persona llegó al destino (la ruta sigue hasta que la detenga).
  bool get arrived => isNavigating && guidance.arrived;

  /// Activa o silencia las indicaciones habladas.
  void setGuidanceEnabled(bool value) {
    guidance.setEnabled(value);
    notifyListeners();
  }

  /// «¿Cuánto falta?».
  String remainingSpeech() => remainingRouteSpeech(coordinator);

  /// Órdenes de voz de la ruta en curso, con las respuestas de siempre:
  /// detener, cuánto falta, repetir, silenciar o activar la voz. `false` si
  /// no es una de ellas (o «repetir» sin ruta activa).
  Future<bool> handleRouteCommand(
    VoiceCommand command,
    Future<void> Function(String text) say,
  ) async {
    switch (command.intent) {
      case VoiceIntent.stopNavigation:
        if (coordinator.isNavigating) {
          // El estado cambia al instante; se confirma mientras se cierra el GPS.
          final stopping = coordinator.stopNavigation();
          await say('Navegación detenida.');
          await stopping;
        } else {
          await say('No hay una navegación activa.');
        }
      case VoiceIntent.remaining:
        await say(remainingSpeech());
      // La dice Ethan y se espera a que termine: si no, la escucha continua o
      // la narración de la cámara la pisaban y parecía que no respondía.
      case VoiceIntent.repeat when coordinator.isNavigating:
        await say(
          guidance.currentInstruction() ??
              'No tengo una indicación ahora. Di cuánto falta para saber la '
                  'distancia al destino.',
        );
      case VoiceIntent.muteGuidance:
        setGuidanceEnabled(false);
        await say(
          'Indicaciones silenciadas. Di activar voz para volver a '
          'escucharlas.',
        );
      case VoiceIntent.unmuteGuidance:
        setGuidanceEnabled(true);
        await say('Indicaciones activadas.');
      default:
        return false;
    }
    return true;
  }

  @override
  void dispose() {
    _disposed = true;
    coordinator.removeListener(_onCoordinatorChanged);
    guidance.dispose();
    if (_ownsCoordinator) coordinator.dispose();
    super.dispose();
  }
}

/// «Faltan 450 metros, unos 6 minutos, hasta la biblioteca».
String remainingRouteSpeech(NavigationCoordinator coordinator) {
  final route = coordinator.route;
  if (route == null) {
    return 'Todavía no hay una ruta. Dime a dónde quieres ir.';
  }
  final observation = coordinator.observation;
  final distance = observation.distanceRemainingMeters ?? route.distanceMeters;
  final duration = observation.durationRemaining ?? route.duration;
  final summary =
      'Faltan ${spokenDistance(distance)}, unos ${spokenDuration(duration)}, '
      'hasta ${route.destination.name}.';
  return coordinator.isNavigating
      ? summary
      : '$summary La navegación no ha empezado. Di iniciar navegación.';
}

/// Da acceso a la navegación compartida de la app.
class NavigationSessionScope extends InheritedWidget {
  const NavigationSessionScope({
    super.key,
    required this.session,
    required super.child,
  });

  final NavigationSession session;

  static NavigationSession? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<NavigationSessionScope>()?.session;

  @override
  bool updateShouldNotify(NavigationSessionScope oldWidget) =>
      !identical(session, oldWidget.session);
}
