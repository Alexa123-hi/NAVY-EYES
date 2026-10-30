import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'motion.dart';

/// Tono semántico de un estado. Cada tono tiene icono propio para no depender
/// únicamente del color.
enum StatusTone { neutral, loading, success, warning, error }

extension StatusToneStyle on StatusTone {
  IconData get icon => switch (this) {
    StatusTone.neutral => Icons.info_outline_rounded,
    StatusTone.loading => Icons.hourglass_top_rounded,
    StatusTone.success => Icons.check_circle_rounded,
    StatusTone.warning => Icons.warning_amber_rounded,
    StatusTone.error => Icons.error_outline_rounded,
  };

  Color foreground(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final navi = NaviColors.of(context);
    return switch (this) {
      StatusTone.neutral || StatusTone.loading => scheme.onSurfaceVariant,
      StatusTone.success => navi.success,
      StatusTone.warning => navi.warning,
      StatusTone.error => scheme.error,
    };
  }

  Color container(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final navi = NaviColors.of(context);
    return switch (this) {
      StatusTone.neutral || StatusTone.loading => scheme.secondaryContainer,
      StatusTone.success => navi.successContainer,
      StatusTone.warning => navi.warningContainer,
      StatusTone.error => scheme.errorContainer,
    };
  }

  Color onContainer(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final navi = NaviColors.of(context);
    return switch (this) {
      StatusTone.neutral || StatusTone.loading => scheme.onSecondaryContainer,
      StatusTone.success => navi.onSuccessContainer,
      StatusTone.warning => navi.onWarningContainer,
      StatusTone.error => scheme.onErrorContainer,
    };
  }
}

/// Etiqueta corta en mayúsculas (estilo de los bocetos). TalkBack recibe la
/// versión en minúsculas para que no la deletree.
class SectionOverline extends StatelessWidget {
  const SectionOverline(
    this.text, {
    super.key,
    this.color,
    this.uppercase = true,
    this.small = false,
  });

  final String text;
  final Color? color;
  final bool uppercase;

  /// Letra más pequeña (p. ej. el destino en la franja de la ruta).
  final bool small;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Semantics(
      label: text,
      excludeSemantics: true,
      child: Text(
        uppercase ? text.toUpperCase() : text,
        style: (small ? textTheme.labelSmall : textTheme.labelMedium)?.copyWith(
          color: color ?? Theme.of(context).colorScheme.primary,
          fontWeight: uppercase ? FontWeight.w700 : FontWeight.w600,
          letterSpacing: uppercase ? (small ? 0.6 : 1.1) : 0.2,
        ),
      ),
    );
  }
}

/// Cuadro redondeado con icono. Decorativo: no se anuncia en TalkBack.
class IconTile extends StatelessWidget {
  const IconTile({
    super.key,
    required this.icon,
    this.size = 56,
    this.background,
    this.foreground,
  });

  final IconData icon;
  final double size;
  final Color? background;
  final Color? foreground;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: background ?? scheme.surfaceContainerLowest,
          borderRadius: BorderRadius.circular(size * 0.32),
          border: Border.all(
            color: (foreground ?? scheme.primary).withValues(alpha: 0.14),
          ),
        ),
        child: Icon(
          icon,
          size: size * 0.5,
          color: foreground ?? scheme.primary,
        ),
      ),
    );
  }
}

/// Indicador de estado: icono + texto. Es región viva para TalkBack.
class StatusLine extends StatelessWidget {
  const StatusLine({
    super.key,
    required this.tone,
    required this.text,
    this.trailing,
    this.liveRegion = true,
  });

  final StatusTone tone;
  final String text;
  final Widget? trailing;

  /// `false` cuando otro canal (la voz de navegación) ya anuncia el cambio.
  final bool liveRegion;

  @override
  Widget build(BuildContext context) {
    final color = tone.foreground(context);
    return Row(
      children: [
        ExcludeSemantics(
          child: AnimatedSwitcher(
            duration: Motion.enabled(context) ? Motion.medium : Duration.zero,
            transitionBuilder: (child, animation) => ScaleTransition(
              scale: animation,
              child: FadeTransition(opacity: animation, child: child),
            ),
            child: tone == StatusTone.loading
                ? const SizedBox(
                    key: ValueKey('loading'),
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2.5),
                  )
                : Icon(tone.icon, key: ValueKey(tone), color: color, size: 20),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Semantics(
            liveRegion: liveRegion,
            child: Text(
              text,
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ),
        ),
        if (trailing case final action?) Flexible(child: action),
      ],
    );
  }
}

/// Botón principal de ancho completo y al menos 56 dp de alto.
class PrimaryActionButton extends StatelessWidget {
  const PrimaryActionButton({
    super.key,
    required this.label,
    required this.icon,
    required this.onPressed,
    this.busy = false,
    this.backgroundColor,
    this.foregroundColor,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool busy;
  final Color? backgroundColor;
  final Color? foregroundColor;

  @override
  Widget build(BuildContext context) {
    final base = backgroundColor ?? Theme.of(context).colorScheme.primary;
    final enabled = !busy && onPressed != null;
    final radius = BorderRadius.circular(AppTheme.radiusMedium);
    return PressableScale(
      child: AnimatedContainer(
        duration: Motion.medium,
        decoration: BoxDecoration(
          borderRadius: radius,
          boxShadow: [
            if (enabled)
              BoxShadow(
                color: base.withValues(alpha: 0.32),
                blurRadius: 18,
                offset: const Offset(0, 8),
              ),
          ],
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: AppTheme.minActionHeight,
          ),
          child: FilledButton.icon(
            onPressed: busy ? null : onPressed,
            style: FilledButton.styleFrom(
              backgroundColor: base,
              foregroundColor: foregroundColor,
              // Degradado sutil sobre el color base; desactivado se mantiene
              // el aspecto plano de Material para que se note el estado.
              backgroundBuilder: (context, states, child) =>
                  states.contains(WidgetState.disabled)
                  ? child!
                  : DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: radius,
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [
                            Color.lerp(base, Colors.white, 0.08)!,
                            Color.lerp(base, Colors.black, 0.22)!,
                          ],
                        ),
                      ),
                      child: child,
                    ),
            ),
            icon: AnimatedSwitcher(
              duration: Motion.enabled(context) ? Motion.fast : Duration.zero,
              child: busy
                  ? const SizedBox(
                      key: ValueKey('busy'),
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2.5),
                    )
                  : Icon(icon, key: ValueKey(icon), size: 22),
            ),
            label: Text(label, textAlign: TextAlign.center),
          ),
        ),
      ),
    );
  }
}

/// Acción secundaria/fallback con aspecto discreto pero objetivo táctil amplio.
class SecondaryActionButton extends StatelessWidget {
  const SecondaryActionButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 48),
    child: icon == null
        ? TextButton(
            onPressed: onPressed,
            child: Text(label, textAlign: TextAlign.center),
          )
        : TextButton.icon(
            onPressed: onPressed,
            icon: Icon(icon),
            label: Text(label, textAlign: TextAlign.center),
          ),
  );
}

/// Tarjeta de estado (éxito, aviso, error, vacío, permiso requerido…).
class StateMessageCard extends StatelessWidget {
  const StateMessageCard({
    super.key,
    required this.tone,
    required this.title,
    required this.message,
    this.icon,
    this.actions = const [],
  });

  final StatusTone tone;
  final String title;
  final String message;
  final IconData? icon;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final onContainer = tone.onContainer(context);
    return Entrance(offset: 12, child: _card(context, textTheme, onContainer));
  }

  Widget _card(BuildContext context, TextTheme textTheme, Color onContainer) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: tone.container(context),
        borderRadius: BorderRadius.circular(AppTheme.radiusLarge),
        border: Border.all(color: onContainer.withValues(alpha: 0.12)),
        boxShadow: [
          BoxShadow(
            color: tone.foreground(context).withValues(alpha: 0.10),
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MergeSemantics(
            child: Semantics(
              liveRegion: true,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ExcludeSemantics(
                    child: Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: onContainer.withValues(alpha: 0.10),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        icon ?? tone.icon,
                        color: onContainer,
                        size: 22,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: textTheme.titleSmall?.copyWith(
                            color: onContainer,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          message,
                          style: textTheme.bodyMedium?.copyWith(
                            color: onContainer,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (actions.isNotEmpty) ...[
            const SizedBox(height: 12),
            for (var i = 0; i < actions.length; i++) ...[
              if (i > 0) const SizedBox(height: 8),
              actions[i],
            ],
          ],
        ],
      ),
    );
  }
}

/// Sección plegada con información técnica para desarrollo y evidencia.
class TechnicalSection extends StatelessWidget {
  const TechnicalSection({
    super.key,
    required this.children,
    this.title = 'Modo técnico / desarrollo',
    this.initiallyExpanded = false,
  });

  final String title;
  final List<Widget> children;
  final bool initiallyExpanded;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Container(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: scheme.outlineVariant)),
      ),
      child: ExpansionTile(
        minTileHeight: 52,
        initiallyExpanded: initiallyExpanded,
        leading: ExcludeSemantics(
          child: Icon(
            Icons.settings_outlined,
            color: scheme.onSurfaceVariant,
            size: 20,
          ),
        ),
        title: Text(
          title,
          style: textTheme.bodyMedium?.copyWith(
            color: scheme.onSurfaceVariant,
            fontWeight: FontWeight.w600,
          ),
        ),
        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DefaultTextStyle.merge(
            style: textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
              height: 1.45,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ],
      ),
    );
  }
}

/// Fila clave/valor para información técnica.
class TechnicalRow extends StatelessWidget {
  const TechnicalRow(this.label, this.value, {super.key});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Text('$label: $value'),
  );
}
