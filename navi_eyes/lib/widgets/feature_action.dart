import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'navi_components.dart';

enum FeatureActionStyle { tonal, emphasized }

/// Acción principal de Inicio: tarjeta grande, toda la superficie es táctil y
/// TalkBack la anuncia como un único botón con su descripción.
class FeatureAction extends StatelessWidget {
  const FeatureAction({
    required this.label,
    required this.description,
    required this.icon,
    required this.onPressed,
    this.style = FeatureActionStyle.tonal,
    super.key,
  });

  final String label;
  final String description;
  final IconData icon;
  final VoidCallback onPressed;
  final FeatureActionStyle style;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final navi = NaviColors.of(context);
    final emphasized = style == FeatureActionStyle.emphasized;
    final foreground = emphasized ? navi.onNavigate : scheme.onPrimaryContainer;
    final radius = BorderRadius.circular(AppTheme.radiusLarge);
    final decoration = emphasized
        ? BoxDecoration(
            borderRadius: radius,
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: navi.navigateGradient,
            ),
            boxShadow: [
              BoxShadow(
                color: scheme.shadow.withValues(alpha: 0.16),
                blurRadius: 16,
                offset: const Offset(0, 6),
              ),
            ],
          )
        : BoxDecoration(
            borderRadius: radius,
            color: scheme.primaryContainer,
            border: Border.all(color: scheme.primary.withValues(alpha: 0.28)),
          );
    final textTheme = Theme.of(context).textTheme;
    return Semantics(
      button: true,
      label: label,
      hint: description,
      excludeSemantics: true,
      onTap: onPressed,
      child: DecoratedBox(
        decoration: decoration,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: radius,
            onTap: onPressed,
            child: ConstrainedBox(
              // ~96 dp con fuente normal; crece con el texto del sistema.
              constraints: const BoxConstraints(minHeight: 92),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 14,
                ),
                child: Row(
                  children: [
                    IconTile(
                      icon: icon,
                      size: 48,
                      background: emphasized
                          ? navi.navigateIconBackground
                          : scheme.surfaceContainerLowest,
                      foreground: emphasized ? navi.onNavigate : scheme.primary,
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            label,
                            style: textTheme.titleMedium?.copyWith(
                              color: foreground,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            description,
                            style: textTheme.bodyMedium?.copyWith(
                              color: foreground.withValues(alpha: 0.86),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Icon(
                      Icons.chevron_right_rounded,
                      color: foreground,
                      size: 24,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
