import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_theme.dart';
import '../widgets/motion.dart';
import '../widgets/walking_logo.dart';
import 'home_screen.dart';

/// Bienvenida animada. El primer cuadro coincide con el splash nativo de
/// Android (fondo blanco + logo centrado) para que el relevo no se note; a
/// partir de ahí el logo «late», un círculo de color se expande desde el
/// centro, aparecen ondas de radar y el nombre de la app, y se pasa a Inicio.
///
/// Dura ~2.8 s, se puede saltar con un toque y, si el sistema tiene las
/// animaciones desactivadas, va directo a Inicio.
class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key, this.next});

  /// Pantalla destino; por defecto [HomeScreen].
  final Widget? next;

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2800),
  )..addStatusListener(_onStatus);

  late final Animation<double> _pop = TweenSequence<double>([
    TweenSequenceItem(
      tween: Tween(
        begin: 1.0,
        end: 1.12,
      ).chain(CurveTween(curve: Curves.easeOutCubic)),
      weight: 40,
    ),
    TweenSequenceItem(
      tween: Tween(
        begin: 1.12,
        end: 1.0,
      ).chain(CurveTween(curve: Curves.elasticOut)),
      weight: 60,
    ),
  ]).animate(_interval(0.0, 0.42));

  late final Animation<double> _reveal = _interval(
    0.14,
    0.52,
    Curves.easeInOutCubic,
  );
  late final Animation<double> _lift = _interval(
    0.38,
    0.64,
    Curves.easeOutCubic,
  );
  late final Animation<double> _title = _interval(
    0.48,
    0.78,
    Curves.easeOutCubic,
  );
  late final Animation<double> _subtitle = _interval(
    0.58,
    0.86,
    Curves.easeOutCubic,
  );
  late final Animation<double> _progress = _interval(
    0.62,
    1.0,
    Curves.easeInOutCubic,
  );

  bool _started = false;
  bool _left = false;

  Animation<double> _interval(
    double begin,
    double end, [
    Curve curve = Curves.linear,
  ]) => CurvedAnimation(
    parent: _c,
    curve: Interval(begin, end, curve: curve),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (Motion.enabled(context)) {
      // Android mantiene su splash nativo hasta que Flutter rasteriza el
      // primer cuadro; si la animación arrancara antes, transcurriría oculta.
      // El plazo de respaldo cubre entornos que no informan del raster
      // (p. ej. los tests).
      Future.any([
        WidgetsBinding.instance.waitUntilFirstFrameRasterized,
        Future<void>.delayed(const Duration(milliseconds: 800)),
      ]).then((_) {
        if (mounted && !_left) _c.forward();
      });
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => _goNext());
    }
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) _goNext();
  }

  void _goNext() {
    if (_left || !mounted) return;
    _left = true;
    final animate = Motion.enabled(context);
    Navigator.of(context).pushReplacement(
      PageRouteBuilder<void>(
        transitionDuration: animate
            ? const Duration(milliseconds: 500)
            : Duration.zero,
        pageBuilder: (_, _, _) => widget.next ?? const HomeScreen(),
        transitionsBuilder: (_, animation, _, child) => FadeTransition(
          opacity: CurvedAnimation(parent: animation, curve: Motion.curve),
          child: ScaleTransition(
            scale: Tween<double>(
              begin: 1.04,
              end: 1,
            ).animate(CurvedAnimation(parent: animation, curve: Motion.curve)),
            child: child,
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final navi = NaviColors.of(context);
    final gradient = [
      navi.navigateGradient.last,
      navi.navigateGradient.first,
      navi.exploreGradient.first,
    ];
    return Scaffold(
      backgroundColor: Colors.white,
      body: Semantics(
        label: 'NAVI-EYES. Cargando. Toca para continuar.',
        liveRegion: true,
        excludeSemantics: true,
        onTap: _goNext,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _goNext,
          child: AnimatedBuilder(
            animation: _c,
            builder: (context, _) {
              final lightIcons = _reveal.value > 0.4;
              return AnnotatedRegion<SystemUiOverlayStyle>(
                value: lightIcons
                    ? SystemUiOverlayStyle.light
                    : SystemUiOverlayStyle.dark,
                child: LayoutBuilder(
                  builder: (context, box) => Stack(
                    fit: StackFit.expand,
                    children: [
                      _revealLayer(box.biggest, gradient),
                      _rings(box.biggest),
                      _content(context),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  /// Círculo de color que se expande desde el centro del logo.
  Widget _revealLayer(Size size, List<Color> gradient) {
    final maxRadius =
        math.sqrt(size.width * size.width + size.height * size.height) / 2;
    return ClipPath(
      clipper: _CircleClipper(radius: maxRadius * _reveal.value),
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: gradient,
            stops: const [0, 0.55, 1],
          ),
        ),
      ),
    );
  }

  /// Ondas tipo radar que salen del logo una vez revelado el fondo.
  Widget _rings(Size size) {
    if (_reveal.value < 0.3) return const SizedBox.shrink();
    final fade = ((_reveal.value - 0.3) / 0.7).clamp(0.0, 1.0);
    final center = Offset(size.width / 2, size.height / 2 - 60 * _lift.value);
    return IgnorePointer(
      child: CustomPaint(
        painter: _RingsPainter(
          center: center,
          progress: _c.value,
          opacity: fade * (1 - _progress.value * 0.6),
        ),
      ),
    );
  }

  Widget _content(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Transform.translate(
            offset: Offset(0, -60 * _lift.value),
            child: Transform.scale(scale: _pop.value, child: _logoCard()),
          ),
          Transform.translate(
            offset: Offset(0, -40 * _lift.value + 24 * (1 - _title.value)),
            child: Opacity(
              opacity: _title.value,
              child: Text(
                'NAVI-EYES',
                style: textTheme.headlineMedium?.copyWith(
                  color: Colors.white,
                  fontSize: 34,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 2 + 10 * (1 - _title.value),
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Transform.translate(
            offset: Offset(0, -40 * _lift.value + 16 * (1 - _subtitle.value)),
            child: Opacity(
              opacity: _subtitle.value,
              child: Text(
                'Tu asistente de movilidad',
                style: textTheme.bodyLarge?.copyWith(
                  color: Colors.white.withValues(alpha: 0.85),
                ),
              ),
            ),
          ),
          const SizedBox(height: 28),
          Transform.translate(
            offset: Offset(0, -40 * _lift.value),
            child: Opacity(
              opacity: (_progress.value * 3).clamp(0.0, 1.0),
              child: _progressBar(),
            ),
          ),
        ],
      ),
    );
  }

  /// El logo tiene fondo blanco propio; vive en una tarjeta blanca que, sobre
  /// el blanco inicial, es invisible y luego «flota» con sombra y brillo.
  Widget _logoCard() {
    final glow = _reveal.value;
    // Crece junto con el revelado para que se aprecie la caminata.
    final width = 168 + 56 * glow;
    return Container(
      width: width,
      height: width * 120 / 168,
      padding: EdgeInsets.symmetric(
        horizontal: width * 14 / 168,
        vertical: width * 12 / 168,
      ),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(28 * glow),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF37D3BE).withValues(alpha: 0.45 * glow),
            blurRadius: 40 * glow,
            spreadRadius: 2 * glow,
          ),
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.25 * glow),
            blurRadius: 24 * glow,
            offset: Offset(0, 12 * glow),
          ),
        ],
      ),
      child: const Center(child: WalkingLogo()),
    );
  }

  Widget _progressBar() => ClipRRect(
    borderRadius: BorderRadius.circular(4),
    child: SizedBox(
      width: 120,
      height: 4,
      child: Stack(
        children: [
          Container(color: Colors.white.withValues(alpha: 0.2)),
          FractionallySizedBox(
            widthFactor: _progress.value,
            child: Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  colors: [Color(0xFF37D3BE), Colors.white],
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class _CircleClipper extends CustomClipper<Path> {
  const _CircleClipper({required this.radius});

  final double radius;

  @override
  Path getClip(Size size) => Path()
    ..addOval(
      Rect.fromCircle(
        center: Offset(size.width / 2, size.height / 2),
        radius: radius,
      ),
    );

  @override
  bool shouldReclip(_CircleClipper old) => old.radius != radius;
}

class _RingsPainter extends CustomPainter {
  const _RingsPainter({
    required this.center,
    required this.progress,
    required this.opacity,
  });

  final Offset center;
  final double progress;
  final double opacity;

  @override
  void paint(Canvas canvas, Size size) {
    if (opacity <= 0) return;
    for (final phase in const [0.0, 0.33, 0.66]) {
      final t = (progress * 2.5 + phase) % 1;
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = const Color(
          0xFF5EE6CF,
        ).withValues(alpha: opacity * 0.6 * (1 - t));
      canvas.drawCircle(center, 90 + 150 * t, paint);
    }
  }

  @override
  bool shouldRepaint(_RingsPainter old) =>
      old.progress != progress ||
      old.opacity != opacity ||
      old.center != center;
}
