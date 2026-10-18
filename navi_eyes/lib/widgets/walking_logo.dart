import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'motion.dart';

/// Logo de NAVI-EYES con la persona del bastón caminando.
///
/// `navi_eyes_logo_base.png` es el logo original sin la persona; la figura se
/// dibuja encima con [CustomPainter] en el mismo sistema de coordenadas de la
/// imagen (1066×695 px). En la fase inicial la pose coincide con la del logo
/// original, así que sin animación se ve idéntico.
///
/// Consumo: la figura se pinta en su propia capa ([RepaintBoundary]) con unos
/// pocos trazos, la imagen se decodifica al tamaño en pantalla y, con
/// [cycles], la caminata se detiene sola. Flutter además pausa el ticker
/// cuando la pantalla queda oculta o la app pasa a segundo plano.
class WalkingLogo extends StatefulWidget {
  const WalkingLogo({
    super.key,
    this.walking = true,
    this.cycles,
    this.replayOnTap = false,
  });

  /// Si es `false` la figura queda quieta en la pose original.
  final bool walking;

  /// Número de ciclos (dos pasos cada uno) antes de detenerse en la pose
  /// original. `null` = camina mientras el widget esté visible.
  final int? cycles;

  /// Un toque sobre el logo vuelve a hacerlo caminar.
  final bool replayOnTap;

  static const imageSize = Size(1066, 695);

  @override
  State<WalkingLogo> createState() => _WalkingLogoState();
}

class _WalkingLogoState extends State<WalkingLogo>
    with SingleTickerProviderStateMixin {
  /// Un ciclo = dos pasos.
  late final AnimationController _cycle = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      _walk();
    }
  }

  @override
  void didUpdateWidget(WalkingLogo oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.walking != widget.walking) _walk();
  }

  bool get _allowed => widget.walking && Motion.enabled(context);

  void _walk() {
    if (!_allowed) {
      // Valor 0 = pose original (ver la fase en el pintor).
      _cycle.value = 0;
      return;
    }
    if (_cycle.isAnimating) return;
    // `repeat(count:)` termina en 1.0, que es la misma pose original.
    _cycle.repeat(count: widget.cycles);
  }

  @override
  void dispose() {
    _cycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final logo = AspectRatio(
      aspectRatio: WalkingLogo.imageSize.aspectRatio,
      child: LayoutBuilder(
        builder: (context, box) => Stack(
          fit: StackFit.expand,
          children: [
            Image.asset(
              'assets/icon/navi_eyes_logo_base.png',
              fit: BoxFit.fill,
              // Decodifica al tamaño real en pantalla, no a 1066 px.
              cacheWidth: box.maxWidth.isFinite
                  ? (box.maxWidth * MediaQuery.devicePixelRatioOf(context))
                        .ceil()
                  : null,
              errorBuilder: (_, _, _) => const SizedBox.shrink(),
            ),
            RepaintBoundary(
              child: CustomPaint(painter: _WalkerPainter(_cycle)),
            ),
          ],
        ),
      ),
    );
    if (!widget.replayOnTap) return logo;
    return GestureDetector(onTap: _walk, child: logo);
  }
}

class _WalkerPainter extends CustomPainter {
  _WalkerPainter(this.cycle) : super(repaint: cycle);

  final Animation<double> cycle;

  static const _ink = Color(0xFF011A4A);
  static const _ground = 506.0;
  static const _thigh = 46.0;
  static const _shin = 44.0;
  static const _maxLeg = 22 * math.pi / 180;

  static double _rad(double deg) => deg * math.pi / 180;

  /// Vector de longitud [length] a [angle] radianes de la vertical hacia
  /// abajo; ángulos positivos apuntan hacia delante (derecha).
  static Offset _dir(double angle, double length) =>
      Offset(math.sin(angle) * length, math.cos(angle) * length);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(
      size.width / WalkingLogo.imageSize.width,
      size.height / WalkingLogo.imageSize.height,
    );

    // Fase 0.25 = pose del logo original (pierna derecha adelante).
    final phase = (cycle.value + 0.25) % 1;
    final w = 2 * math.pi * phase;
    final s = math.sin(w);
    final c = math.cos(w);

    final frontLeg = _maxLeg * s;
    final backLeg = -_maxLeg * 0.9 * s;
    // La pierna que avanza dobla la rodilla; la de apoyo va recta.
    final frontBend = _rad(34) * math.max(0, c);
    final backBend = _rad(34) * math.max(0, -c);

    // Cadera a la altura que deja el pie de apoyo sobre el suelo: el cuerpo
    // sube un poco al pasar las piernas por la vertical.
    final stance = math.max(
      math.cos(frontLeg) * (frontBend == 0 ? 1 : 0),
      math.cos(backLeg) * (backBend == 0 ? 1 : 0),
    );
    final hip = Offset(292, _ground - (_thigh + _shin) * stance);

    final fill = Paint()
      ..color = _ink
      ..isAntiAlias = true;
    Paint stroke(double width) => Paint()
      ..color = _ink
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = width;

    void leg(Offset from, double angle, double bend) {
      final knee = from + _dir(angle, _thigh);
      final foot = knee + _dir(angle - bend, _shin);
      canvas.drawPath(
        Path()
          ..moveTo(from.dx, from.dy)
          ..lineTo(knee.dx, knee.dy)
          ..lineTo(foot.dx, foot.dy),
        stroke(23),
      );
    }

    // Pierna trasera primero para que quede detrás del cuerpo.
    leg(hip + const Offset(-8, 2), backLeg, backBend);

    // Torso con ligera inclinación hacia delante.
    final neck = hip + const Offset(8, -72);
    // El extremo redondeado superior queda separado de la cabeza, como en el
    // pictograma original.
    canvas.drawLine(
      hip + const Offset(0, -6),
      neck + const Offset(0, 12),
      stroke(34),
    );

    // Brazo libre: se balancea opuesto a la pierna del mismo lado.
    final freeShoulder = neck + const Offset(-10, 10);
    final freeElbow = freeShoulder + _dir(_rad(-31.5 - 21.5 * s), 34);
    final freeHand = freeElbow + _dir(_rad(5.5 - 14 * s), 40);
    canvas.drawPath(
      Path()
        ..moveTo(freeShoulder.dx, freeShoulder.dy)
        ..lineTo(freeElbow.dx, freeElbow.dy)
        ..lineTo(freeHand.dx, freeHand.dy),
      stroke(16),
    );

    leg(hip + const Offset(8, -2), frontLeg, frontBend);

    // Cabeza.
    canvas.drawCircle(neck + const Offset(6, -30), 19.5, fill);

    // Brazo del bastón: acompaña el paso con un vaivén corto.
    final caneShoulder = neck + const Offset(12, 12);
    final caneElbow = caneShoulder + _dir(_rad(15), 34);
    final caneHand = caneElbow + _dir(_rad(62 + 6 * s), 34);
    canvas.drawPath(
      Path()
        ..moveTo(caneShoulder.dx, caneShoulder.dy)
        ..lineTo(caneElbow.dx, caneElbow.dy)
        ..lineTo(caneHand.dx, caneHand.dy),
      stroke(16),
    );

    // Bastón: barre el suelo de un lado a otro y se levanta apenas entre
    // toques, como en la técnica de rastreo.
    final caneAngle = _rad(29 + 7 * s);
    final lift = 7 * math.max(0, -c);
    final tipY = _ground + 2 - lift;
    final caneLength = (tipY - caneHand.dy) / math.cos(caneAngle);
    final tip = caneHand + _dir(caneAngle, caneLength);
    canvas.drawLine(caneHand, tip, stroke(5));
    canvas.drawCircle(tip + const Offset(4, 5), 4.5, fill);

    canvas.restore();
  }

  @override
  bool shouldRepaint(_WalkerPainter oldDelegate) => oldDelegate.cycle != cycle;
}
