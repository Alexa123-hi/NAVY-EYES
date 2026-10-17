import 'package:flutter/material.dart';

import '../services/location/location_service_activator.dart';
import '../theme/app_theme.dart';
import 'navi_components.dart';

enum LocationPanelAction { activate, openLocationSettings, openAppSettings }

class LocationPanelContent {
  const LocationPanelContent({
    required this.tone,
    required this.icon,
    required this.title,
    required this.message,
    this.primaryLabel,
    this.primaryIcon = Icons.my_location_rounded,
    this.primaryAction = LocationPanelAction.activate,
    this.secondaryLabel,
    this.secondaryAction,
  });

  final StatusTone tone;
  final IconData icon;
  final String title;
  final String message;
  final String? primaryLabel;
  final IconData primaryIcon;
  final LocationPanelAction primaryAction;
  final String? secondaryLabel;
  final LocationPanelAction? secondaryAction;

  static const activateLabel = 'Activar ubicación';
  static const retryLabel = 'Intentar de nuevo';
  static const refreshLabel = 'Actualizar ubicación';
  static const locationSettingsLabel = 'Abrir ajustes de ubicación';
  static const appSettingsLabel = 'Abrir ajustes de la aplicación';
  static const readyTitle = 'Ubicación disponible.';
  static const permissionReason =
      'NAVI-EYES necesita acceso a tu ubicación para calcular rutas y '
      'utilizar tu posición actual.';

  factory LocationPanelContent.of(
    LocationPanelState state, {
    String? detail,
  }) => switch (state) {
    LocationPanelState.unknown => const LocationPanelContent(
      tone: StatusTone.neutral,
      icon: Icons.location_on_outlined,
      title: 'Usa tu ubicación',
      message:
          'Activa la ubicación para buscar lugares cercanos y calcular '
          'rutas desde tu posición actual.',
      primaryLabel: activateLabel,
    ),
    LocationPanelState.checking => const LocationPanelContent(
      tone: StatusTone.loading,
      icon: Icons.location_searching_rounded,
      title: 'Comprobando ubicación…',
      message: 'Si Android muestra un aviso, respóndelo para continuar.',
    ),
    LocationPanelState.ready => const LocationPanelContent(
      tone: StatusTone.success,
      icon: Icons.location_on_rounded,
      title: readyTitle,
      message:
          'Tu posición actual se usará para buscar lugares cercanos y '
          'calcular la ruta.',
      primaryLabel: refreshLabel,
      primaryIcon: Icons.refresh_rounded,
    ),
    LocationPanelState.expired => const LocationPanelContent(
      tone: StatusTone.warning,
      icon: Icons.update_rounded,
      title: 'Ubicación desactualizada',
      message:
          'Vuelve a actualizar tu ubicación para obtener resultados '
          'cercanos.',
      primaryLabel: refreshLabel,
      primaryIcon: Icons.refresh_rounded,
    ),
    LocationPanelState.serviceDisabled => const LocationPanelContent(
      tone: StatusTone.warning,
      icon: Icons.location_off_rounded,
      title: 'Ubicación desactivada',
      message:
          'Activa la ubicación para utilizar tu posición actual y recibir '
          'indicaciones durante el recorrido.',
      primaryLabel: activateLabel,
    ),
    LocationPanelState.serviceActivationDeclined => const LocationPanelContent(
      tone: StatusTone.warning,
      icon: Icons.location_off_rounded,
      title: 'La ubicación sigue desactivada',
      message:
          'Pulsa «Activar ubicación» y acepta el aviso de Android. Si el '
          'aviso no aparece, activa «Ubicación» desde los ajustes del '
          'teléfono y vuelve a NAVI-EYES.',
      primaryLabel: activateLabel,
      secondaryLabel: locationSettingsLabel,
      secondaryAction: LocationPanelAction.openLocationSettings,
    ),
    LocationPanelState.permissionDenied => const LocationPanelContent(
      tone: StatusTone.warning,
      icon: Icons.location_disabled_rounded,
      title: 'Permiso de ubicación necesario',
      message:
          '$permissionReason Al intentarlo de nuevo, elige «Mientras se '
          'usa la app».',
      primaryLabel: retryLabel,
      primaryIcon: Icons.refresh_rounded,
    ),
    LocationPanelState.permissionDeniedForever => const LocationPanelContent(
      tone: StatusTone.error,
      icon: Icons.location_disabled_rounded,
      title: 'Permiso de ubicación bloqueado',
      message:
          'Android ya no muestra la solicitud de permiso porque fue '
          'denegado permanentemente. Abre los ajustes de NAVI-EYES, entra '
          'en Permisos, luego Ubicación, y elige «Permitir solo mientras '
          'se usa la app».',
      primaryLabel: appSettingsLabel,
      primaryIcon: Icons.settings_outlined,
      primaryAction: LocationPanelAction.openAppSettings,
      secondaryLabel: 'Volver a comprobar',
      secondaryAction: LocationPanelAction.activate,
    ),
    LocationPanelState.unavailable => LocationPanelContent(
      tone: StatusTone.warning,
      icon: Icons.gps_not_fixed_rounded,
      title: 'Ubicación no disponible',
      message:
          detail ??
          'No se pudo obtener una posición precisa. Intenta de nuevo, '
              'preferiblemente en un lugar abierto.',
      primaryLabel: retryLabel,
      primaryIcon: Icons.refresh_rounded,
    ),
  };
}

/// Estado de ubicación dentro de otra pantalla (p. ej. Navegación).
class LocationStatusCard extends StatelessWidget {
  const LocationStatusCard({
    super.key,
    required this.state,
    required this.onAction,
    this.detail,
  });

  final LocationPanelState state;
  final String? detail;
  final ValueChanged<LocationPanelAction> onAction;

  @override
  Widget build(BuildContext context) {
    final content = LocationPanelContent.of(state, detail: detail);
    if (state == LocationPanelState.ready ||
        state == LocationPanelState.checking) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: StatusLine(
          tone: content.tone,
          text: content.title,
          trailing: state == LocationPanelState.ready
              ? Tooltip(
                  message: LocationPanelContent.refreshLabel,
                  child: TextButton.icon(
                    key: const ValueKey('location-action'),
                    onPressed: () => onAction(LocationPanelAction.activate),
                    icon: const Icon(Icons.refresh_rounded),
                    label: const Text(
                      'Actualizar',
                      semanticsLabel: LocationPanelContent.refreshLabel,
                    ),
                  ),
                )
              : null,
        ),
      );
    }
    return StateMessageCard(
      tone: content.tone,
      icon: content.icon,
      title: content.title,
      message: content.message,
      actions: [
        if (content.primaryLabel case final label?)
          PrimaryActionButton(
            key: const ValueKey('location-action'),
            label: label,
            icon: content.primaryIcon,
            onPressed: () => onAction(content.primaryAction),
          ),
        if (content.secondaryLabel case final label?)
          SecondaryActionButton(
            label: label,
            onPressed: () => onAction(content.secondaryAction!),
          ),
      ],
    );
  }
}

/// Presentación a pantalla completa (boceto «Estado de ubicación»).
class LocationStatusHero extends StatelessWidget {
  const LocationStatusHero({
    super.key,
    required this.state,
    required this.onAction,
    this.detail,
    this.onDismiss,
    this.onContinue,
  });

  final LocationPanelState state;
  final String? detail;
  final ValueChanged<LocationPanelAction> onAction;
  final VoidCallback? onDismiss;
  final VoidCallback? onContinue;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final content = LocationPanelContent.of(state, detail: detail);
    final ready = state == LocationPanelState.ready;
    final attention = !ready && state != LocationPanelState.checking;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 4),
        Center(
          child: _HeroIcon(icon: content.icon, tone: content.tone),
        ),
        const SizedBox(height: 20),
        if (attention)
          Center(child: SectionOverline('Se requiere tu atención')),
        if (attention) const SizedBox(height: 4),
        Semantics(
          header: true,
          liveRegion: true,
          child: Text(
            content.title,
            textAlign: TextAlign.center,
            style: textTheme.headlineSmall,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          content.message,
          textAlign: TextAlign.center,
          style: textTheme.bodyLarge?.copyWith(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: scheme.secondaryContainer,
            borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
          ),
          child: Row(
            children: [
              ExcludeSemantics(
                child: Icon(
                  Icons.visibility_outlined,
                  color: scheme.onSecondaryContainer,
                  size: 20,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Tu ubicación solo se utiliza mientras usas NAVI-EYES.',
                  style: textTheme.bodyMedium?.copyWith(
                    color: scheme.onSecondaryContainer,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        if (state == LocationPanelState.checking)
          const PrimaryActionButton(
            label: 'Comprobando…',
            icon: Icons.my_location_rounded,
            onPressed: null,
            busy: true,
          )
        else if (ready && onContinue != null)
          PrimaryActionButton(
            label: 'Continuar',
            icon: Icons.arrow_forward_rounded,
            onPressed: onContinue,
          )
        else if (content.primaryLabel case final label?)
          PrimaryActionButton(
            key: const ValueKey('location-action'),
            label: label,
            icon: content.primaryIcon,
            onPressed: () => onAction(content.primaryAction),
          ),
        if (content.secondaryLabel case final label?) ...[
          const SizedBox(height: 8),
          SecondaryActionButton(
            label: label,
            onPressed: () => onAction(content.secondaryAction!),
          ),
        ],
        if (onDismiss != null && !ready) ...[
          const SizedBox(height: 4),
          SecondaryActionButton(label: 'Ahora no', onPressed: onDismiss),
        ],
      ],
    );
  }
}

class _HeroIcon extends StatelessWidget {
  const _HeroIcon({required this.icon, required this.tone});

  final IconData icon;
  final StatusTone tone;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final ring = scheme.primary.withValues(alpha: 0.18);
    return ExcludeSemantics(
      child: Container(
        width: 152,
        height: 152,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: ring),
          gradient: RadialGradient(
            colors: [scheme.primary.withValues(alpha: 0.10), scheme.surface],
          ),
        ),
        alignment: Alignment.center,
        child: Container(
          width: 112,
          height: 112,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: ring),
          ),
          alignment: Alignment.center,
          child: Container(
            width: 80,
            height: 80,
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLowest,
              borderRadius: BorderRadius.circular(22),
              boxShadow: [
                BoxShadow(
                  color: scheme.shadow.withValues(alpha: 0.12),
                  blurRadius: 16,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: Icon(icon, size: 40, color: tone.foreground(context)),
          ),
        ),
      ),
    );
  }
}
