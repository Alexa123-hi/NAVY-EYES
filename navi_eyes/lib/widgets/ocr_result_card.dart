import 'dart:async';

import 'package:flutter/material.dart';

import '../services/ocr/text_reader.dart';
import '../theme/app_theme.dart';
import 'navi_components.dart';

/// Lo último que leyó «lee el texto», para verlo mientras se escucha.
///
/// La voz es lo principal: la tarjeta no es región viva (no se oye dos veces)
/// y se lee completa al tocarla con TalkBack. Va en el panel de abajo (no
/// tapa la cámara) y es efímera: desaparece sola tras [visibleFor], al
/// cerrarla o al salir de la pantalla; no hay historial.
class OcrResultOverlay extends StatefulWidget {
  const OcrResultOverlay({
    super.key,
    required this.reader,
    required this.onReadAgain,
  });

  final TextReader reader;
  final VoidCallback onReadAgain;

  /// Lo justo para leerla tras oírla; Ethan la repite con «Leer otra vez».
  static const visibleFor = Duration(seconds: 15);

  @override
  State<OcrResultOverlay> createState() => _OcrResultOverlayState();
}

class _OcrResultOverlayState extends State<OcrResultOverlay> {
  Timer? _expire;

  @override
  void initState() {
    super.initState();
    widget.reader.lastResult.addListener(_restartTimer);
    _restartTimer();
  }

  void _restartTimer() {
    _expire?.cancel();
    if (widget.reader.lastResult.value == null) return;
    _expire = Timer(OcrResultOverlay.visibleFor, widget.reader.clearResult);
  }

  @override
  void dispose() {
    _expire?.cancel();
    widget.reader.lastResult.removeListener(_restartTimer);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: widget.reader.reading,
    builder: (context, reading, _) => ValueListenableBuilder<TextReadResult?>(
      valueListenable: widget.reader.lastResult,
      builder: (context, result, _) {
        if (result == null) {
          return reading
              ? const _Card(
                  child: StatusLine(
                    tone: StatusTone.loading,
                    text: 'Leyendo texto…',
                    liveRegion: false,
                  ),
                )
              : const SizedBox.shrink();
        }
        return _ResultCard(
          result: result,
          reading: reading,
          onReadAgain: widget.onReadAgain,
          onClose: widget.reader.clearResult,
        );
      },
    ),
  );
}

class _ResultCard extends StatelessWidget {
  const _ResultCard({
    required this.result,
    required this.reading,
    required this.onReadAgain,
    required this.onClose,
  });

  final TextReadResult result;
  final bool reading;
  final VoidCallback onReadAgain;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final text = switch (result.status) {
      TextReadStatus.read => result.text!,
      TextReadStatus.noText => TextReader.noTextMessage,
      _ => TextReader.errorMessage,
    };
    return _Card(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: 6),
                const SectionOverline('Texto leído'),
                const SizedBox(height: 2),
                // Completo para TalkBack; a la vista, las primeras líneas.
                Semantics(
                  container: true,
                  label: 'Texto leído: $text',
                  excludeSemantics: true,
                  child: Text(
                    text,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.titleSmall?.copyWith(
                      color: scheme.onSurface,
                    ),
                  ),
                ),
                TextButton.icon(
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: reading ? null : onReadAgain,
                  icon: const Icon(Icons.replay_rounded, size: 18),
                  label: Text(reading ? 'Leyendo…' : 'Leer otra vez'),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Cerrar texto leído',
            onPressed: onClose,
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      // Separada de lo que sigue en el panel.
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: child,
    );
  }
}
