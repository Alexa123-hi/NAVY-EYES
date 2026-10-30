import 'package:flutter/material.dart';

import '../models/navigation_observation.dart';
import '../services/navigation/navigation_coordinator.dart';
import '../services/navigation/route_format.dart';
import '../theme/app_theme.dart';
import 'navi_components.dart';

/// La indicación de la ruta en curso: la tarjeta «Siguiente indicación».
///
/// Completa en la pantalla de navegación; [compact] sobre la cámara de
/// Explorar entorno (mismos colores, una franja baja con lo que falta). Con la voz
/// de la ruta activa, ella anuncia la maniobra: aquí solo queda para leer al
/// tocar (sin región viva, para no oírla dos veces).
class RouteBanner extends StatelessWidget {
  const RouteBanner({
    super.key,
    required this.coordinator,
    required this.guidanceEnabled,
    this.compact = false,
    this.arrived = false,
    this.onStop,
  });

  final NavigationCoordinator coordinator;
  final bool guidanceEnabled;
  final bool compact;

  /// Ya se dijo «Has llegado a tu destino» (solo en [compact]): la ruta sigue
  /// hasta que la persona la detenga.
  final bool arrived;

  /// Detener la ruta (solo en [compact]): el botón queda siempre a la vista,
  /// aunque el panel de abajo esté tapado o desplazado.
  final VoidCallback? onStop;

  @override
  Widget build(BuildContext context) {
    final observation = coordinator.observation;
    final route = coordinator.route;
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final instruction =
        observation.nextManeuver ??
        route?.steps.first.instruction ??
        'Sin indicación disponible.';
    final maneuverDistance = observation.nextManeuverDistanceMeters;
    final direction = observation.relativeDirection;
    final distanceText = maneuverDistance == null
        ? 'Distancia al siguiente punto: no disponible'
        : 'En ${routeDistanceLabel(maneuverDistance)}';
    if (compact && arrived) return _arrival(context);
    if (compact) {
      final remaining =
          observation.distanceRemainingMeters ?? route?.distanceMeters;
      final duration = observation.durationRemaining ?? route?.duration;
      final remainingText = [
        if (remaining != null) 'Faltan ${routeDistanceLabel(remaining)}',
        'Tiempo ${routeDurationLabel(duration)}',
      ].join(' · ');
      final destination = route?.destination.name;
      return _CompactBar(
        semanticsLabel: [
          if (destination != null) 'Navegando hacia $destination.',
          'Próxima indicación: $instruction.',
          '$distanceText.',
          '$remainingText.',
        ].join(' '),
        liveRegion: !guidanceEnabled,
        icon: Icons.directions_walk_rounded,
        overline: destination == null
            ? 'Siguiente indicación'
            : 'Hacia $destination',
        title: instruction,
        detail: '$distanceText · $remainingText',
        onStop: onStop,
      );
    }
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: scheme.primary,
        borderRadius: BorderRadius.circular(AppTheme.radiusLarge),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SectionOverline('Siguiente indicación', color: scheme.onPrimary),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ExcludeSemantics(
                child: Icon(
                  Icons.directions_walk_rounded,
                  size: 32,
                  color: scheme.onPrimary,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Semantics(
                  // Con la voz activa, ella anuncia la maniobra (por TalkBack
                  // si está activo); aquí solo se deja para leer al tocar.
                  liveRegion: !guidanceEnabled,
                  label: 'Próxima indicación: $instruction',
                  excludeSemantics: true,
                  child: Text(
                    instruction,
                    style: textTheme.headlineSmall?.copyWith(
                      color: scheme.onPrimary,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            distanceText,
            style: textTheme.titleLarge?.copyWith(color: scheme.onPrimary),
          ),
          if (direction != RelativeDirection.unknown) ...[
            const SizedBox(height: 4),
            Text(
              'Hacia el siguiente punto: ${routeDirectionLabel(direction)}',
              style: textTheme.bodyLarge?.copyWith(color: scheme.onPrimary),
            ),
          ],
        ],
      ),
    );
  }

  Widget _arrival(BuildContext context) {
    final destination = coordinator.route?.destination.name;
    final title = destination == null
        ? 'Has llegado a tu destino'
        : 'Has llegado a $destination';
    const detail = 'Cuando quieras, detén la navegación.';
    return _CompactBar(
      semanticsLabel: '$title. $detail',
      // La voz ya lo dijo; con la voz silenciada, TalkBack lo anuncia.
      liveRegion: !guidanceEnabled,
      icon: Icons.flag_rounded,
      overline: 'Llegada',
      title: title,
      detail: detail,
      onStop: onStop,
    );
  }
}

/// La ruta en Explorar entorno: una franja baja encima de la cámara (no sobre
/// la imagen), con el botón para detenerla siempre a la vista.
class _CompactBar extends StatelessWidget {
  const _CompactBar({
    required this.semanticsLabel,
    required this.liveRegion,
    required this.icon,
    required this.overline,
    required this.title,
    required this.detail,
    required this.onStop,
  });

  final String semanticsLabel;
  final bool liveRegion;
  final IconData icon;
  final String overline;
  final String title;
  final String detail;
  final VoidCallback? onStop;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Container(
      padding: EdgeInsets.fromLTRB(8, 4, onStop == null ? 8 : 2, 4),
      decoration: BoxDecoration(
        color: scheme.primary,
        borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
      ),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              container: true,
              liveRegion: liveRegion,
              label: semanticsLabel,
              excludeSemantics: true,
              child: Row(
                children: [
                  Icon(icon, size: 18, color: scheme.onPrimary),
                  const SizedBox(width: 8),
                  // Dos líneas: la indicación y, debajo, hacia dónde y cuánto
                  // falta (la voz dice el resto).
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.bodySmall?.copyWith(
                            color: scheme.onPrimary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        // Cada dato en su línea, en letra pequeña y sin
                        // cortarse: antes compartían una línea y un destino
                        // largo («Universidad Cooperativa de Colombia») dejaba
                        // la distancia en «…».
                        SectionOverline(
                          overline,
                          color: scheme.onPrimary,
                          small: true,
                        ),
                        Text(
                          detail,
                          style: textTheme.labelSmall?.copyWith(
                            color: scheme.onPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (onStop case final stop?) ...[
            const SizedBox(width: 4),
            IconButton.filledTonal(
              tooltip: 'Detener navegación',
              onPressed: stop,
              iconSize: 18,
              visualDensity: VisualDensity.compact,
              style: IconButton.styleFrom(
                backgroundColor: scheme.onPrimary.withValues(alpha: 0.16),
                foregroundColor: scheme.onPrimary,
              ),
              icon: const Icon(Icons.stop_rounded),
            ),
          ],
        ],
      ),
    );
  }
}
