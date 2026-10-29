import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'motion.dart';

/// La entrada única de Inicio: salir a caminar con la cámara y, si se va a un
/// lugar, elegir el destino. Las dos acciones llevan a la misma experiencia
/// (Explorar entorno); por eso van juntas en una tarjeta en vez de ser dos
/// opciones separadas.
///
/// Usa los colores de siempre: el degradado de Explorar que termina en el
/// azul de Navegar. Cada acción es un botón propio para TalkBack.
class StartCard extends StatelessWidget {
  const StartCard({
    super.key,
    required this.onExplore,
    required this.onNavigate,
    this.voiceHint,
  });

  final VoidCallback onExplore;
  final VoidCallback onNavigate;

  /// Cómo pedirlo por voz («O di: Ethan, llévame a la biblioteca»).
  final String? voiceHint;

  @override
  Widget build(BuildContext context) {
    final navi = NaviColors.of(context);
    final textTheme = Theme.of(context).textTheme;
    const foreground = Colors.white;
    final radius = BorderRadius.circular(AppTheme.radiusXLarge);
    final explore = navi.exploreGradient;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [explore.first, explore.last, navi.navigateGradient.last],
          stops: const [0, 0.55, 1],
        ),
        boxShadow: [
          BoxShadow(
            color: explore.first.withValues(alpha: 0.32),
            blurRadius: 28,
            offset: const Offset(0, 14),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: Stack(
          children: [
            // Ícono de marca de agua, como en las tarjetas de siempre.
            Positioned(
              right: -22,
              top: -18,
              child: ExcludeSemantics(
                child: Icon(
                  Icons.photo_camera_outlined,
                  size: 140,
                  color: foreground.withValues(alpha: 0.07),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const _GlassIcon(icon: Icons.photo_camera_outlined),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Semantics(
                          header: true,
                          child: Text(
                            'Salir a caminar',
                            style: textTheme.titleLarge?.copyWith(
                              color: foreground,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  _ExploreButton(onPressed: onExplore),
                  const SizedBox(height: 12),
                  ExcludeSemantics(
                    child: Row(
                      children: [
                        Expanded(
                          child: Divider(
                            color: foreground.withValues(alpha: 0.3),
                          ),
                        ),
                        // Con texto grande se parte en líneas: nunca desborda.
                        Flexible(
                          flex: 4,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            child: Text(
                              'Y SI VAS A UN LUGAR',
                              textAlign: TextAlign.center,
                              style: textTheme.labelMedium?.copyWith(
                                color: foreground.withValues(alpha: 0.9),
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.6,
                              ),
                            ),
                          ),
                        ),
                        Expanded(
                          child: Divider(
                            color: foreground.withValues(alpha: 0.3),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  _DestinationButton(
                    onPressed: onNavigate,
                    iconBackground: navi.navigateGradient.first,
                  ),
                  if (voiceHint case final hint?) ...[
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        ExcludeSemantics(
                          child: Icon(
                            Icons.mic_none_rounded,
                            size: 18,
                            color: foreground.withValues(alpha: 0.92),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            hint,
                            style: textTheme.bodySmall?.copyWith(
                              color: foreground.withValues(alpha: 0.92),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// «Explorar entorno»: el botón grande, blanco sobre el degradado.
class _ExploreButton extends StatelessWidget {
  const _ExploreButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final navi = NaviColors.of(context);
    final ink = navi.exploreGradient.last;
    final radius = BorderRadius.circular(AppTheme.radiusMedium);
    return Semantics(
      button: true,
      label: 'Explorar entorno',
      hint: 'La cámara te dice lo que hay delante y te avisa de obstáculos',
      excludeSemantics: true,
      onTap: onPressed,
      child: PressableScale(
        child: Material(
          color: Colors.white,
          borderRadius: radius,
          child: InkWell(
            onTap: onPressed,
            borderRadius: radius,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 56),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.visibility_outlined, color: ink, size: 24),
                    const SizedBox(width: 10),
                    Flexible(
                      child: Text(
                        'Explorar entorno',
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(color: ink, fontWeight: FontWeight.w800),
                      ),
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

/// «Navegar a un destino»: abre la cámara con la hoja de destino encima.
class _DestinationButton extends StatelessWidget {
  const _DestinationButton({
    required this.onPressed,
    required this.iconBackground,
  });

  final VoidCallback onPressed;
  final Color iconBackground;

  @override
  Widget build(BuildContext context) {
    const foreground = Colors.white;
    final textTheme = Theme.of(context).textTheme;
    final radius = BorderRadius.circular(AppTheme.radiusMedium);
    return Semantics(
      button: true,
      label: 'Navegar a un destino',
      hint:
          'Encuentra una ruta peatonal hacia tu destino. La cámara te '
          'acompaña durante la ruta',
      excludeSemantics: true,
      onTap: onPressed,
      child: PressableScale(
        child: Material(
          color: foreground.withValues(alpha: 0.14),
          shape: RoundedRectangleBorder(
            borderRadius: radius,
            side: BorderSide(color: foreground.withValues(alpha: 0.4)),
          ),
          child: InkWell(
            onTap: onPressed,
            borderRadius: radius,
            splashColor: foreground.withValues(alpha: 0.12),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 60),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                child: Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: iconBackground,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(
                        Icons.near_me_outlined,
                        color: foreground,
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Navegar a un destino',
                            style: textTheme.titleMedium?.copyWith(
                              color: foreground,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Encuentra una ruta peatonal hacia tu destino',
                            style: textTheme.bodySmall?.copyWith(
                              color: foreground.withValues(alpha: 0.9),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    const Icon(Icons.chevron_right_rounded, color: foreground),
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

class _GlassIcon extends StatelessWidget {
  const _GlassIcon({required this.icon});

  final IconData icon;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Container(
      width: 52,
      height: 52,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: Colors.white.withValues(alpha: 0.16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.28)),
      ),
      child: Icon(icon, color: Colors.white, size: 26),
    ),
  );
}
