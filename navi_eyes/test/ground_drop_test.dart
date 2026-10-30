import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/services/hazard/hazard_alerts.dart';
import 'package:navi_eyes/services/mobility/ground_drop.dart';
import 'package:navi_eyes/services/mobility/mobility_perception.dart';
import 'package:navi_eyes/services/mobility/walking_corridor.dart';

import 'support/mobility_fixtures.dart';

/// Mapa como el de Depth Anything reducido (98×74): mayor = más cerca.
const _w = 98, _h = 74;

/// Piso plano visto con el teléfono al pecho: arriba del horizonte, fondo
/// lejano; abajo, el piso se acerca en línea recta hacia los pies. Con un
/// poco de ruido, como el modelo real.
Float32List _flatGround({int seed = 1}) {
  final random = math.Random(seed);
  final grid = Float32List(_w * _h);
  for (var y = 0; y < _h; y++) {
    for (var x = 0; x < _w; x++) {
      final row = y / (_h - 1);
      final ground = row < 0.45 ? 0.1 : 0.1 + (row - 0.45) * 1.6;
      grid[y * _w + x] = ground + (random.nextDouble() - 0.5) * 0.04;
    }
  }
  return grid;
}

/// Hunde (aleja) un rectángulo en fracciones de la imagen.
Float32List _sink(
  Float32List grid,
  double left,
  double top,
  double right,
  double bottom,
  double amount,
) {
  for (var y = (top * _h).floor(); y < (bottom * _h).ceil(); y++) {
    for (var x = (left * _w).floor(); x < (right * _w).ceil(); x++) {
      grid[y * _w + x] -= amount;
    }
  }
  return grid;
}

GroundDrop? _detect(Float32List grid, {DateTime? now, DateTime? taken}) =>
    detectGroundDrop(
      depthObservation(
        grid: grid,
        gridWidth: _w,
        gridHeight: _h,
        timestamp: taken ?? epoch,
      ),
      now: now ?? epoch,
    );

void main() {
  group('detector de huecos y desniveles', () {
    test('piso plano: no avisa', () {
      for (final seed in [1, 2, 3]) {
        expect(_detect(_flatGround(seed: seed)), isNull, reason: 'seed $seed');
      }
    });

    test('un hueco o bache en el camino', () {
      final drop = _detect(_sink(_flatGround(), 0.42, 0.62, 0.55, 0.7, 0.3))!;
      expect(drop.kind, GroundDropKind.hole);
      expect(drop.cells, greaterThanOrEqualTo(6));
      expect(drop.near, isFalse, reason: 'en la parte alta de la franja');
    });

    test('un hueco a pocos pasos es «cerca»', () {
      final drop = _detect(_sink(_flatGround(), 0.42, 0.7, 0.55, 0.78, 0.3))!;
      expect(drop.near, isTrue);
    });

    test('el piso baja en todo el ancho: borde (bordillo o escalón)', () {
      final drop = _detect(_sink(_flatGround(), 0, 0.55, 1, 0.68, 0.35))!;
      expect(drop.kind, GroundDropKind.edge);
    });

    test('un hueco fuera del camino (a un lado) no cuenta', () {
      expect(_detect(_sink(_flatGround(), 0.02, 0.62, 0.15, 0.7, 0.3)), isNull);
    });

    test('algo que sobresale (más cerca) no es un hueco', () {
      expect(
        _detect(_sink(_flatGround(), 0.42, 0.62, 0.55, 0.7, -0.3)),
        isNull,
      );
    });

    test('mirando una pared (sin piso que se acerque): no avisa', () {
      final wall = Float32List(_w * _h)..fillRange(0, _w * _h, 0.8);
      expect(_detect(wall), isNull);
    });

    test('una profundidad vieja no se usa', () {
      final grid = _sink(_flatGround(), 0.42, 0.62, 0.55, 0.7, 0.3);
      expect(
        _detect(grid, taken: epoch, now: epoch.add(const Duration(seconds: 4))),
        isNull,
      );
    });
  });

  group('aviso de hueco o desnivel', () {
    HazardAlert? evaluate(
      HazardAlertManager manager,
      int ms,
      GroundDrop? drop,
    ) => manager.evaluate(
      snapshot: MobilitySnapshot(
        generation: 1,
        timestamp: at(ms),
        objects: const [],
        corridor: const CorridorSemantics.invalid(
          CorridorSemanticsStatus.unavailable,
        ),
        groundDrop: drop,
      ),
      assessments: const [],
      now: at(ms),
    );

    GroundDrop drop(int ms, {bool near = false}) => GroundDrop(
      kind: GroundDropKind.hole,
      near: near,
      cells: 10,
      dip: 0.3,
      observedAt: at(ms),
    );

    test('avisa con dos observaciones seguidas, no con una', () {
      final manager = HazardAlertManager();
      expect(evaluate(manager, 0, drop(0)), isNull);
      // Mismo mapa de profundidad en otro cuadro de YOLO: no suma.
      expect(evaluate(manager, 450, drop(0)), isNull);
      final alert = evaluate(manager, 2000, drop(2000))!;
      expect(alert.kind, HazardAlertKind.groundDrop);
      expect(alert.message, contains('bache, hueco o borde de andén'));
      expect(alert.message, contains('bastón'));
      expect(alert.message.toLowerCase(), isNot(contains('seguro')));
    });

    test('una observación sin hueco reinicia la cuenta', () {
      final manager = HazardAlertManager();
      evaluate(manager, 0, drop(0));
      evaluate(manager, 2000, null);
      expect(evaluate(manager, 4000, drop(4000)), isNull);
    });

    test('muy cerca: lo dice más urgente', () {
      final manager = HazardAlertManager();
      evaluate(manager, 0, drop(0, near: true));
      final alert = evaluate(manager, 2000, drop(2000, near: true))!;
      expect(alert.message, contains('justo al frente'));
    });
  });
}
