import 'package:flutter/material.dart';

/// Duraciones y curvas compartidas. Toda animación de NAVI-EYES consulta
/// [Motion.enabled]: si el usuario activó «Quitar animaciones» en Android, la
/// interfaz aparece directamente en su estado final.
abstract final class Motion {
  static const fast = Duration(milliseconds: 160);
  static const medium = Duration(milliseconds: 320);
  static const entrance = Duration(milliseconds: 560);
  static const curve = Curves.easeOutCubic;

  static bool enabled(BuildContext context) =>
      !(MediaQuery.maybeDisableAnimationsOf(context) ?? false);
}

/// Aparición con desvanecido y desplazamiento hacia arriba. Usa un único
/// controlador con [Interval] para el retraso, sin temporizadores, de modo que
/// no deja trabajo pendiente en los tests.
class Entrance extends StatefulWidget {
  const Entrance({
    super.key,
    required this.child,
    this.delay = Duration.zero,
    this.offset = 28,
  });

  final Widget child;
  final Duration delay;
  final double offset;

  @override
  State<Entrance> createState() => _EntranceState();
}

class _EntranceState extends State<Entrance>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _progress;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    final total = widget.delay + Motion.entrance;
    _controller = AnimationController(vsync: this, duration: total);
    _progress = CurvedAnimation(
      parent: _controller,
      curve: Interval(
        widget.delay.inMilliseconds / total.inMilliseconds,
        1,
        curve: Motion.curve,
      ),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (Motion.enabled(context)) {
      _controller.forward();
    } else {
      _controller.value = 1;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: _progress,
    child: AnimatedBuilder(
      animation: _progress,
      builder: (context, child) => Transform.translate(
        offset: Offset(0, (1 - _progress.value) * widget.offset),
        child: child,
      ),
      child: widget.child,
    ),
  );
}

/// Reduce ligeramente la escala mientras se mantiene pulsado: confirma el toque
/// sin bloquear el [InkWell] ni la semántica del hijo.
class PressableScale extends StatefulWidget {
  const PressableScale({super.key, required this.child, this.scale = 0.97});

  final Widget child;
  final double scale;

  @override
  State<PressableScale> createState() => _PressableScaleState();
}

class _PressableScaleState extends State<PressableScale> {
  bool _pressed = false;

  void _set(bool value) {
    if (_pressed != value) setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (_) => _set(true),
    onPointerUp: (_) => _set(false),
    onPointerCancel: (_) => _set(false),
    child: AnimatedScale(
      scale: _pressed && Motion.enabled(context) ? widget.scale : 1,
      duration: Motion.fast,
      curve: Curves.easeOut,
      child: widget.child,
    ),
  );
}

/// Transición entre pantallas: la nueva entra con desvanecido, un leve
/// desplazamiento y escala; la anterior retrocede un poco.
class NaviPageTransitionsBuilder extends PageTransitionsBuilder {
  const NaviPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (!Motion.enabled(context)) return child;
    final enter = CurvedAnimation(
      parent: animation,
      curve: Motion.curve,
      reverseCurve: Curves.easeInCubic,
    );
    final exit = CurvedAnimation(
      parent: secondaryAnimation,
      curve: Motion.curve,
    );
    return ScaleTransition(
      scale: Tween<double>(begin: 1, end: 0.96).animate(exit),
      child: FadeTransition(
        opacity: enter,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0, 0.04),
            end: Offset.zero,
          ).animate(enter),
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.98, end: 1).animate(enter),
            child: child,
          ),
        ),
      ),
    );
  }
}
