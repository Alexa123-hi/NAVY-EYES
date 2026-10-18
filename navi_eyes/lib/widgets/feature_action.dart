import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'motion.dart';

enum FeatureActionStyle { tonal, emphasized }

/// Acción principal de Inicio: tarjeta grande con degradado, toda la
/// superficie es táctil y TalkBack la anuncia como un único botón con su
/// descripción.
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
    final navi = NaviColors.of(context);
    final colors = style == FeatureActionStyle.emphasized
        ? navi.navigateGradient
        : navi.exploreGradient;
    const foreground = Colors.white;
    final radius = BorderRadius.circular(AppTheme.radiusXLarge);
    final textTheme = Theme.of(context).textTheme;
    return Semantics(
      button: true,
      label: label,
      hint: description,
      excludeSemantics: true,
      onTap: onPressed,
      child: PressableScale(
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: radius,
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: colors,
            ),
            boxShadow: [
              BoxShadow(
                color: colors.first.withValues(alpha: 0.38),
                blurRadius: 24,
                offset: const Offset(0, 12),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: radius,
            child: Stack(
              children: [
                // Ícono gigante de marca de agua: da profundidad sin texto.
                Positioned(
                  right: -18,
                  bottom: -26,
                  child: ExcludeSemantics(
                    child: Icon(
                      icon,
                      size: 128,
                      color: foreground.withValues(alpha: 0.08),
                    ),
                  ),
                ),
                // Brillo diagonal superior.
                Positioned.fill(
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.center,
                          colors: [
                            foreground.withValues(alpha: 0.14),
                            foreground.withValues(alpha: 0),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    onTap: onPressed,
                    splashColor: foreground.withValues(alpha: 0.12),
                    highlightColor: foreground.withValues(alpha: 0.06),
                    child: ConstrainedBox(
                      // ~100 dp con fuente normal; crece con el texto del
                      // sistema.
                      constraints: const BoxConstraints(minHeight: 100),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 14, 14, 14),
                        child: Row(
                          children: [
                            _GlassIcon(icon: icon),
                            const SizedBox(width: 12),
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
                                      color: foreground.withValues(alpha: 0.9),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            ExcludeSemantics(
                              child: Container(
                                width: 30,
                                height: 30,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: foreground.withValues(alpha: 0.16),
                                ),
                                child: const Icon(
                                  Icons.arrow_forward_rounded,
                                  color: foreground,
                                  size: 18,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _GlassIcon extends StatelessWidget {
  const _GlassIcon({required this.icon});

  final IconData icon;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Container(
      width: 48,
      height: 48,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: Colors.white.withValues(alpha: 0.16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.28)),
      ),
      child: Icon(icon, color: Colors.white, size: 24),
    ),
  );
}
