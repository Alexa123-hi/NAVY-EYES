import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../services/communication/announcement.dart';
import '../services/voice/voice_assistant.dart';
import '../theme/app_theme.dart';
import 'motion.dart';

/// Esfera animada del asistente, al estilo de Siri: ondas de color que se
/// mueven con la voz (al hablar) o con el micrófono (al escuchar). En reposo
/// queda quieta, sin gastar batería ni dejar animaciones en los tests.
class VoiceOrb extends StatefulWidget {
  const VoiceOrb({
    super.key,
    required this.activity,
    required this.level,
    this.size = 72,
    this.ambient = false,
  });

  final VoiceActivity activity;
  final ValueListenable<double> level;
  final double size;

  /// Escucha continua: quieta en silencio y se mueve solo cuando hay voz,
  /// para no gastar batería con el micrófono abierto todo el tiempo.
  final bool ambient;

  @override
  State<VoiceOrb> createState() => _VoiceOrbState();
}

class _VoiceOrbState extends State<VoiceOrb>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  final _frame = _OrbFrame();

  /// Nivel a partir del cual en modo [VoiceOrb.ambient] se anima.
  static const _wake = 0.08;
  static const _rest = 0.02;

  @override
  void initState() {
    super.initState();
    widget.level.addListener(_onLevel);
  }

  void _onLevel() {
    if (widget.ambient &&
        !_ticker.isActive &&
        widget.level.value > _wake &&
        widget.activity != VoiceActivity.idle &&
        Motion.enabled(context)) {
      _ticker.start();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(VoiceOrb old) {
    super.didUpdateWidget(old);
    if (old.level != widget.level) {
      old.level.removeListener(_onLevel);
      widget.level.addListener(_onLevel);
    }
    _sync();
  }

  void _sync() {
    final animate =
        widget.activity != VoiceActivity.idle &&
        Motion.enabled(context) &&
        (!widget.ambient || widget.level.value > _wake || _frame.level > _rest);
    if (animate && !_ticker.isActive) {
      _ticker.start();
    } else if (!animate && _ticker.isActive) {
      _ticker.stop();
      _frame.reset();
    }
    _frame.activity = widget.activity;
  }

  void _tick(Duration elapsed) {
    final target = widget.level.value.clamp(0.0, 1.0);
    // Sube rápido y baja suave, como un vúmetro.
    final rate = target > _frame.level ? 0.4 : 0.12;
    _frame
      ..time = elapsed.inMicroseconds / 1e6
      ..level += (target - _frame.level) * rate
      ..bump();
    if (widget.ambient && target < _rest && _frame.level < _rest) {
      // Volvió el silencio: la esfera se queda quieta (con su color).
      _ticker.stop();
      _frame.level = 0;
    }
  }

  @override
  void dispose() {
    widget.level.removeListener(_onLevel);
    _ticker.dispose();
    _frame.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: CustomPaint(
      size: Size.square(widget.size),
      painter: _OrbPainter(_frame, Theme.of(context).colorScheme),
    ),
  );
}

class _OrbFrame extends ChangeNotifier {
  double time = 0;
  double level = 0;
  VoiceActivity activity = VoiceActivity.idle;

  void bump() => notifyListeners();

  void reset() {
    time = 0;
    level = 0;
    notifyListeners();
  }
}

class _OrbPainter extends CustomPainter {
  _OrbPainter(this.frame, this.scheme) : super(repaint: frame);

  final _OrbFrame frame;
  final ColorScheme scheme;

  static const _speaking = [
    Color(0xFF9B5CFF),
    Color(0xFFFF4F9A),
    Color(0xFF2FD3FF),
  ];
  static const _listening = [
    Color(0xFF37D3BE),
    Color(0xFF4F7DF0),
    Color(0xFF8FF5E6),
  ];
  static const _thinking = [
    Color(0xFF4F7DF0),
    Color(0xFF9B5CFF),
    Color(0xFF37D3BE),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2;
    final t = frame.time;
    final level = frame.level;
    final activity = frame.activity;
    final colors = switch (activity) {
      VoiceActivity.speaking => _speaking,
      VoiceActivity.listening => _listening,
      VoiceActivity.thinking => _thinking,
      VoiceActivity.idle => [scheme.primary, scheme.tertiary, scheme.secondary],
    };

    // Halo: crece con la voz.
    if (activity != VoiceActivity.idle) {
      final halo = radius * (0.86 + 0.14 * level);
      canvas.drawCircle(
        center,
        halo,
        Paint()
          ..shader = RadialGradient(
            colors: [
              colors[0].withValues(alpha: 0.42),
              colors[0].withValues(alpha: 0),
            ],
          ).createShader(Rect.fromCircle(center: center, radius: halo)),
      );
    }

    // Núcleo oscuro, como una esfera de vidrio.
    final core = radius * (0.62 + 0.06 * level);
    canvas.drawCircle(
      center,
      core,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.3, -0.4),
          colors: activity == VoiceActivity.idle
              ? [
                  Color.lerp(scheme.primary, Colors.white, 0.18)!,
                  scheme.primary,
                ]
              : const [Color(0xFF1C2A55), Color(0xFF070B1C)],
        ).createShader(Rect.fromCircle(center: center, radius: core)),
    );
    if (activity == VoiceActivity.idle) return;

    // Tres ondas de color que giran y se deforman con la intensidad.
    canvas.save();
    canvas.clipPath(
      Path()..addOval(Rect.fromCircle(center: center, radius: core)),
    );
    final amplitude = activity == VoiceActivity.thinking
        ? 0.10
        : 0.06 + 0.30 * level;
    final spin = activity == VoiceActivity.thinking ? 2.4 : 1.0;
    for (var i = 0; i < 3; i++) {
      final lobes = 2 + i;
      final speed = (i.isEven ? 1.3 : -1.7) * spin;
      final phase = i * 2.1;
      final path = Path();
      for (var step = 0; step <= 72; step++) {
        final a = step / 72 * 2 * math.pi;
        final wave =
            math.sin(lobes * a + t * speed + phase) * 0.65 +
            math.sin((lobes + 2) * a - t * speed * 0.8) * 0.35;
        final r = core * (0.55 + 0.12 * level + amplitude * wave);
        final p = center + Offset(math.cos(a), math.sin(a)) * r;
        step == 0 ? path.moveTo(p.dx, p.dy) : path.lineTo(p.dx, p.dy);
      }
      path.close();
      canvas.drawPath(
        path,
        Paint()
          ..color = colors[i].withValues(alpha: 0.55)
          ..blendMode = BlendMode.plus
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, core * 0.12),
      );
    }
    canvas.restore();

    // Brillo de la esfera.
    canvas.drawCircle(
      center + Offset(-core * 0.3, -core * 0.38),
      core * 0.28,
      Paint()
        ..shader =
            RadialGradient(
              colors: [
                Colors.white.withValues(alpha: 0.35),
                Colors.white.withValues(alpha: 0),
              ],
            ).createShader(
              Rect.fromCircle(
                center: center + Offset(-core * 0.3, -core * 0.38),
                radius: core * 0.28,
              ),
            ),
    );
  }

  @override
  bool shouldRepaint(_OrbPainter old) =>
      old.frame != frame || old.scheme != scheme;
}

/// Panel flotante de Ethan. Está oculto y aparece cuando lo llaman, cuando
/// escucha la orden, piensa o habla: sube desde abajo con rebote, crece y se
/// ilumina con un borde de colores que gira. Al terminar espera un momento y
/// se esconde con la animación al revés (así no parpadea entre frases).
///
/// Si la escucha continua está apagada, en reposo queda solo un botón pequeño
/// de micrófono en la esquina: tocarlo es entonces la forma de hablarle.
class VoicePanel extends StatefulWidget {
  const VoicePanel({super.key, required this.voice, required this.enabled});

  final VoiceAssistant voice;

  /// `false` en la bienvenida o con el teclado abierto.
  final bool enabled;

  /// Tiempo que sigue visible después de terminar.
  static const hideDelay = Duration(milliseconds: 1500);

  /// Alto que tapa abajo cuando aparece (contenido, borde y margen): las
  /// pantallas dejan este espacio al final para que nada quede debajo.
  static const overlap = _VoicePanelContent.minHeight + 2 * 2.5 + 12;

  /// El panel quiere estar a la vista: Ethan habla, piensa o escucha en
  /// primer plano (sin contar la pausa antes de esconderse).
  static bool shows(VoiceAssistant voice) => switch (voice.activity) {
    VoiceActivity.speaking || VoiceActivity.thinking => true,
    VoiceActivity.listening => !voice.listeningInBackground,
    VoiceActivity.idle => false,
  };

  /// Algo de Ethan ocupa el borde de abajo: el panel o, sin escucha
  /// continua, el botón de micrófono.
  static bool occupies(VoiceAssistant voice) =>
      voice.dockVisible && (!voice.handsFree || shows(voice));

  @override
  State<VoicePanel> createState() => _VoicePanelState();
}

class _VoicePanelState extends State<VoicePanel> with TickerProviderStateMixin {
  late final AnimationController _appear = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 560),
    reverseDuration: const Duration(milliseconds: 360),
  );
  late final AnimationController _glow = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 3),
  )..addListener(_followVoice);
  Timer? _hideTimer;

  /// Intensidad suavizada de la voz (0–1): hace palpitar el resplandor.
  double _pulse = 0;

  /// Cada cuadro (mientras gira el borde) sigue a la voz: sube rápido con
  /// cada sílaba y baja suave en las pausas, como un latido.
  void _followVoice() {
    final target = widget.voice.level.value.clamp(0.0, 1.0);
    final rate = target > _pulse ? 0.35 : 0.08;
    _pulse += (target - _pulse) * rate;
  }

  bool get _wanted => widget.enabled && VoicePanel.shows(widget.voice);

  @override
  void initState() {
    super.initState();
    widget.voice.addListener(_sync);
    _appear.addStatusListener((status) {
      if (status == AnimationStatus.dismissed) _glow.stop();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _sync());
  }

  @override
  void didUpdateWidget(VoicePanel old) {
    super.didUpdateWidget(old);
    if (old.voice != widget.voice) {
      old.voice.removeListener(_sync);
      widget.voice.addListener(_sync);
    }
    _sync();
  }

  void _sync() {
    if (!mounted) return;
    final motion = Motion.enabled(context);
    if (_wanted) {
      _hideTimer?.cancel();
      _hideTimer = null;
      if (_appear.status != AnimationStatus.forward && !_appear.isCompleted) {
        motion ? _appear.forward() : _appear.value = 1;
      }
    } else if (_appear.value > 0 && _hideTimer == null) {
      _hideTimer = Timer(
        widget.enabled ? VoicePanel.hideDelay : Duration.zero,
        () {
          _hideTimer = null;
          if (!mounted || _wanted) return;
          motion ? _appear.reverse() : _appear.value = 0;
        },
      );
    }
    // El borde gira solo mientras el panel está a la vista y Ethan hace algo
    // (escuchar en segundo plano no cuenta): no gasta batería quieto.
    final active = _wanted && widget.voice.activity != VoiceActivity.idle;
    if (active && motion) {
      if (!_glow.isAnimating) _glow.repeat();
    } else if (_glow.isAnimating) {
      _glow.stop();
    }
  }

  @override
  void dispose() {
    widget.voice.removeListener(_sync);
    _hideTimer?.cancel();
    _appear.dispose();
    _glow.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: Listenable.merge([_appear, _glow]),
    builder: (context, child) {
      final t = _appear.value;
      if (t == 0) {
        return widget.enabled && !widget.voice.handsFree
            ? _MiniMic(voice: widget.voice)
            : const SizedBox.shrink();
      }
      final rise = Curves.easeOutBack.transform(t);
      final fade = Curves.easeOut.transform(t);
      final pulse = _glow.isAnimating ? _pulse : 0.0;
      return Stack(
        alignment: Alignment.bottomCenter,
        children: [
          // Resplandor que sube desde el borde de la pantalla y palpita con
          // la voz: más alto y brillante en cada sílaba.
          IgnorePointer(
            child: Opacity(
              opacity: fade * (0.7 + 0.3 * pulse),
              child: SizedBox(
                height: 220 + 160 * pulse,
                width: double.infinity,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: RadialGradient(
                      center: const Alignment(0, 1.15),
                      radius: 0.95 + 0.55 * pulse,
                      colors: [
                        const Color(
                          0xFF7B4DFF,
                        ).withValues(alpha: 0.30 + 0.35 * pulse),
                        const Color(
                          0xFFFF4F9A,
                        ).withValues(alpha: 0.10 + 0.20 * pulse),
                        const Color(
                          0xFF2FD3FF,
                        ).withValues(alpha: 0.06 + 0.12 * pulse),
                        Colors.transparent,
                      ],
                      stops: const [0, 0.35, 0.65, 1],
                    ),
                  ),
                ),
              ),
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: Opacity(
                opacity: fade,
                child: FractionalTranslation(
                  translation: Offset(0, (1 - rise) * 0.9),
                  child: Transform.scale(
                    scale: 0.82 + 0.18 * rise,
                    alignment: Alignment.bottomCenter,
                    child: _GlowFrame(
                      turn: _glow.value,
                      pulse: pulse,
                      child: child!,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    },
    child: ListenableBuilder(
      listenable: widget.voice,
      builder: (context, _) => _VoicePanelContent(voice: widget.voice),
    ),
  );
}

/// Tarjeta de vidrio con borde de colores que gira y halo de luz.
class _GlowFrame extends StatelessWidget {
  const _GlowFrame({
    required this.turn,
    required this.pulse,
    required this.child,
  });

  final double turn;

  /// Intensidad de la voz (0–1): el halo late con ella.
  final double pulse;
  final Widget child;

  static const _colors = [
    Color(0xFF9B5CFF),
    Color(0xFFFF4F9A),
    Color(0xFF2FD3FF),
    Color(0xFF37D3BE),
    Color(0xFF9B5CFF),
  ];

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(AppTheme.radiusXLarge);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        gradient: SweepGradient(
          colors: _colors,
          transform: GradientRotation(turn * 2 * math.pi),
        ),
        boxShadow: [
          BoxShadow(
            color: const Color(
              0xFF7B4DFF,
            ).withValues(alpha: 0.45 + 0.4 * pulse),
            blurRadius: 32 + 36 * pulse,
            spreadRadius: -4 + 8 * pulse,
            offset: const Offset(0, 10),
          ),
          BoxShadow(
            color: const Color(0xFFFF4F9A).withValues(alpha: 0.30 * pulse),
            blurRadius: 40 * pulse + 1,
            spreadRadius: 2 * pulse,
          ),
          BoxShadow(
            color: const Color(
              0xFF2FD3FF,
            ).withValues(alpha: 0.25 + 0.2 * pulse),
            blurRadius: 24 + 16 * pulse,
            spreadRadius: -6,
          ),
        ],
      ),
      child: Padding(
        // Grosor del borde de colores.
        padding: const EdgeInsets.all(2.5),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppTheme.radiusXLarge - 2.5),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
            child: Material(
              color: scheme.surfaceContainerLow.withValues(alpha: 0.92),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

/// Contenido del panel: la esfera y lo que pasa. Todo el panel es el botón
/// (fácil de encontrar al tacto): un toque para hablar, otro para terminar;
/// si Ethan está hablando, lo interrumpe para escucharte.
class _VoicePanelContent extends StatelessWidget {
  const _VoicePanelContent({required this.voice});

  final VoiceAssistant voice;

  static const minHeight = 92.0;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final activity = voice.activity;
    final heard = voice.heard;
    final background =
        voice.handsFree &&
        (activity == VoiceActivity.idle || voice.listeningInBackground);
    final hasWords = heard != null && heard.isNotEmpty;
    final example = voice.wakeWordRequired
        ? 'Di «Ethan» y tu orden, por ejemplo: Ethan, llévame a la biblioteca'
        : 'Háblame cuando quieras. Di «ayuda» para ver opciones';
    final (title, detail, label, hint) = switch (activity) {
      _ when background && voice.inConversation => (
        'Te escucho',
        voice.listeningInBackground && hasWords
            ? heard
            : 'Sigue hablándome, no hace falta decir «Ethan»',
        'Ethan te escucha',
        'Puedes seguir hablando sin decir su nombre',
      ),
      _ when background => (
        'Di «Ethan» para hablarme',
        voice.listeningInBackground && hasWords ? heard : example,
        'Ethan te escucha cuando dices su nombre',
        voice.wakeWordRequired
            ? 'Di Ethan y tu orden. O toca dos veces para hablar ahora'
            : 'Habla cuando quieras. O toca dos veces para hablar ahora',
      ),
      VoiceActivity.idle => (
        'Toca para hablar con Ethan',
        'Di «ayuda» para escuchar qué puedes pedir',
        'Hablar con Ethan',
        'Toca dos veces y di una orden, por ejemplo: llévame a la biblioteca',
      ),
      VoiceActivity.listening => (
        'Te escucho…',
        hasWords ? heard : 'Habla ahora',
        'Escuchando',
        'Toca dos veces para terminar',
      ),
      VoiceActivity.thinking => (
        'Un momento…',
        heard ?? '',
        'Procesando tu orden',
        null,
      ),
      // El peligro ya se ve en grande arriba: aquí no se repite la frase.
      VoiceActivity.speaking
          when voice.speech.current?.kind == AnnouncementKind.hazard =>
        // Peligro (P0, rojo) o aviso de atención (P1, ámbar): el panel no
        // llama «peligro» a lo que solo pide atención.
        voice.speech.current?.priority == AnnouncementPriority.critical
            ? (
                'Ethan',
                'Te está avisando de un peligro',
                'Ethan está avisando de un peligro',
                'Toca dos veces para interrumpir y hablar',
              )
            : (
                'Ethan',
                'Te está avisando',
                'Ethan te está dando un aviso',
                'Toca dos veces para interrumpir y hablar',
              ),
      VoiceActivity.speaking => (
        'Ethan',
        voice.lastShown ?? '',
        'Ethan está hablando',
        'Toca dos veces para interrumpir y hablar',
      ),
    };
    // En escucha continua la esfera sigue «escuchando» entre una frase y la
    // siguiente (el micrófono se reabre solo), sin parpadear.
    final orbActivity = background ? VoiceActivity.listening : activity;
    final active = orbActivity != VoiceActivity.idle;
    return Semantics(
      button: true,
      label: label,
      hint: hint,
      excludeSemantics: true,
      onTap: voice.toggleListening,
      child: InkWell(
        onTap: voice.toggleListening,
        child: Container(
          constraints: const BoxConstraints(minHeight: minHeight),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              AnimatedScale(
                scale: active ? 1.12 : 1,
                duration: Motion.enabled(context)
                    ? Motion.medium
                    : Duration.zero,
                curve: Curves.easeOutBack,
                child: SizedBox.square(
                  dimension: 76,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      VoiceOrb(
                        activity: orbActivity,
                        level: voice.level,
                        ambient: background,
                        size: 76,
                      ),
                      if (!active)
                        Icon(
                          Icons.mic_rounded,
                          color: scheme.onPrimary,
                          size: 30,
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    // Lo que Ethan dice se ve completo (también sirve de
                    // evidencia); lo demás, en tres líneas.
                    if (detail.isNotEmpty)
                      Text(
                        detail,
                        maxLines: activity == VoiceActivity.speaking ? null : 3,
                        overflow: activity == VoiceActivity.speaking
                            ? null
                            : TextOverflow.ellipsis,
                        style: textTheme.bodyMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Botón pequeño de micrófono (escucha continua apagada y Ethan en reposo).
/// Aparece con un pequeño rebote y no tapa casi nada de la pantalla.
class _MiniMic extends StatelessWidget {
  const _MiniMic({required this.voice});

  final VoiceAssistant voice;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.bottomRight,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(0, 0, 18, 18),
          child: TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: 1),
            duration: Motion.enabled(context)
                ? const Duration(milliseconds: 420)
                : Duration.zero,
            curve: Curves.easeOutBack,
            builder: (context, value, child) =>
                Transform.scale(scale: value, child: child),
            child: Semantics(
              button: true,
              label: 'Hablar con Ethan',
              hint:
                  'Toca dos veces y di una orden. Para que te escuche '
                  'siempre, di: escucha siempre',
              excludeSemantics: true,
              onTap: voice.toggleListening,
              child: GestureDetector(
                onTap: voice.toggleListening,
                child: Container(
                  width: 64,
                  height: 64,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: const SweepGradient(
                      colors: [
                        Color(0xFF9B5CFF),
                        Color(0xFFFF4F9A),
                        Color(0xFF2FD3FF),
                        Color(0xFF9B5CFF),
                      ],
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: const Color(0xFF7B4DFF).withValues(alpha: 0.45),
                        blurRadius: 22,
                        spreadRadius: -2,
                      ),
                    ],
                  ),
                  padding: const EdgeInsets.all(2.5),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: scheme.primary,
                    ),
                    child: Icon(
                      Icons.mic_rounded,
                      color: scheme.onPrimary,
                      size: 30,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
