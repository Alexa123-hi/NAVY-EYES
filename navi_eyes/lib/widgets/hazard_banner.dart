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
            urgent: hazard.priority == AnnouncementPriority.critical,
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
  const HazardBanner({super.key, required this.message, this.urgent = true});

  final String message;

  /// P0 dice «Peligro»; P1 (prepararse: un vehículo cerca, un bache más
  /// adelante), «Atención».
  final bool urgent;

  @override
  Widget build(BuildContext context) {
    // P0 en rojo, P1 en ámbar: se distinguen por color e ícono (y TalkBack
    // dice «Peligro» o «Atención»). Una franja baja de una o dos líneas: la
    // voz es lo principal y la cámara debe verse.
    final tone = urgent ? StatusTone.error : StatusTone.warning;
    final onContainer = tone.onContainer(context);
    return Semantics(
      container: true,
      label: '${urgent ? 'Peligro' : 'Atención'}: $message',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
        decoration: BoxDecoration(
          color: tone.container(context),
          borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
          border: Border.all(color: tone.foreground(context), width: 2),
        ),
        child: Row(
          children: [
            Icon(
              urgent ? Icons.warning_rounded : Icons.info_rounded,
              size: 18,
              color: onContainer,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                message,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                // Letra pequeña: la voz es lo principal y la cámara debe verse.
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: onContainer,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
