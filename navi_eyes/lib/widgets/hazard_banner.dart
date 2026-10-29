import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../services/communication/announcement.dart';
import '../theme/app_theme.dart';
import 'motion.dart';
import 'navi_components.dart';

/// El peligro que Ethan está avisando ahora, encima de la cámara.
///
/// No decide nada: muestra el aviso crítico que el árbitro de voz está
/// diciendo ([speaking]), el mismo que pasó por el piso de seguridad, la
/// política y el árbitro. Mientras no suene un peligro muestra [child] (la
/// indicación de la ruta, si la hay).
///
/// Sin región viva: el aviso ya se dice en voz (o por TalkBack); se lee
/// completo al tocarlo.
class HazardOverlay extends StatefulWidget {
  const HazardOverlay({
    super.key,
    required this.speaking,
    this.child,
    this.padding = EdgeInsets.zero,
  });

  final ValueListenable<Announcement?> speaking;
  final Widget? child;

  /// Alrededor de lo que se muestra (sin nada, no ocupa espacio).
  final EdgeInsets padding;

  @override
  State<HazardOverlay> createState() => _HazardOverlayState();
}

class _HazardOverlayState extends State<HazardOverlay> {
  @override
  void initState() {
    super.initState();
    widget.speaking.addListener(_changed);
  }

  @override
  void didUpdateWidget(HazardOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.speaking == widget.speaking) return;
    oldWidget.speaking.removeListener(_changed);
    widget.speaking.addListener(_changed);
  }

  @override
  void dispose() {
    widget.speaking.removeListener(_changed);
    super.dispose();
  }

  /// Ethan puede empezar a hablar mientras se construye una pantalla (su
  /// mensaje de entrada): entonces se repinta al terminar el cuadro.
  void _changed() {
    final scheduler = SchedulerBinding.instance;
    if (scheduler.schedulerPhase != SchedulerPhase.persistentCallbacks) {
      setState(() {});
      return;
    }
    scheduler.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    final announcement = widget.speaking.value;
    final hazard = announcement?.kind == AnnouncementKind.hazard
        ? announcement
        : null;
    final shown = hazard == null
        ? widget.child
        : HazardBanner(
            key: ValueKey(hazard.createdAt),
            message: hazard.message,
          );
    return AnimatedSize(
      duration: Motion.enabled(context) ? Motion.medium : Duration.zero,
      alignment: Alignment.topCenter,
      child: AnimatedSwitcher(
        duration: Motion.enabled(context) ? Motion.medium : Duration.zero,
        child: shown == null
            ? const SizedBox.shrink()
            : Padding(key: shown.key, padding: widget.padding, child: shown),
      ),
    );
  }
}

/// Franja de peligro: tono de error con su icono (nunca solo color).
class HazardBanner extends StatelessWidget {
  const HazardBanner({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final onContainer = StatusTone.error.onContainer(context);
    return Semantics(
      container: true,
      label: 'Peligro: $message',
      excludeSemantics: true,
      // Misma franja baja que la ruta, en su lugar: encima de la cámara.
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        decoration: BoxDecoration(
          color: StatusTone.error.container(context),
          borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
          border: Border.all(color: scheme.error, width: 2),
        ),
        child: Row(
          children: [
            Icon(Icons.warning_rounded, size: 28, color: onContainer),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  SectionOverline('Peligro', color: onContainer),
                  Text(
                    message,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      color: onContainer,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
