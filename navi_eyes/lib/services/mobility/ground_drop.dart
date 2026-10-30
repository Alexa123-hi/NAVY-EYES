import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../../models/depth_observation.dart';

/// Qué tipo de desnivel parece haber en el piso de adelante.
enum GroundDropKind {
  /// Un pedazo del piso se ve más lejos que el piso de alrededor: hueco o
  /// bache.
  hole,

  /// Todo el ancho del camino se aleja de golpe: el piso baja (bordillo,
  /// escalón hacia abajo, borde).
  edge,
}

class GroundDropConfig {
  const GroundDropConfig({
    this.left = 0.3,
    this.right = 0.7,
    this.top = 0.55,
    this.bottom = 0.98,
    this.referenceFraction = 0.45,
    this.minimumDip = 0.12,
    this.minimumCells = 6,
    this.edgeWidthFraction = 0.8,
    this.minimumValidFraction = 0.7,
    this.minimumSlope = 0.002,
    this.maxAge = const Duration(seconds: 3),
  });

  /// El corredor por donde se camina, en fracciones del ancho de la imagen.
  final double left;
  final double right;

  /// La franja del piso cercano, en fracciones del alto (abajo = los pies).
  /// Empieza un poco por debajo de la mitad: con el teléfono al pecho el
  /// horizonte queda cerca de la mitad, y el cielo o los edificios lejanos no
  /// son piso (se verían «hundidos»).
  final double top;
  final double bottom;

  /// Parte de abajo de la franja que se toma como piso de referencia. Es casi
  /// la mitad: el modelo no es perfectamente plano en el piso, y extrapolar
  /// desde muy pocas filas exagera ese error.
  final double referenceFraction;

  /// Cuánto más lejos que el piso esperado (en fracción del rango de
  /// profundidad de la imagen) debe verse una celda para contar como hundida.
  final double minimumDip;

  /// Celdas hundidas juntas para avisar (cada celda es ~1 % del ancho).
  final int minimumCells;

  /// Si lo hundido cubre esta fracción del ancho del corredor, es un borde
  /// (el piso baja) y no un hueco.
  final double edgeWidthFraction;

  /// Celdas válidas necesarias en la franja.
  final double minimumValidFraction;

  /// El piso debe acercarse hacia abajo de la imagen (si no, la cámara no
  /// apunta al piso: mira una pared o al cielo).
  final double minimumSlope;

  /// Una observación de profundidad más vieja no se usa.
  final Duration maxAge;
}

/// Un posible desnivel en el piso de adelante.
class GroundDrop {
  const GroundDrop({
    required this.kind,
    required this.near,
    required this.cells,
    required this.dip,
    required this.observedAt,
  });

  final GroundDropKind kind;

  /// En la mitad de abajo de la franja: a pocos pasos.
  final bool near;

  /// Celdas hundidas del grupo más grande.
  final int cells;

  /// Hundimiento máximo (fracción del rango de profundidad).
  final double dip;

  /// Cuándo se tomó la profundidad.
  final DateTime observedAt;
}

/// Busca un hueco, un bache o un borde que baja en el piso de adelante, con
/// el mapa de profundidad (Depth Anything V2) que ya corre en la app.
///
/// Para un piso plano, la profundidad inversa varía en línea recta con la
/// fila y la columna de la imagen (también con la escala relativa del
/// modelo). Se ajusta ese plano con el piso de abajo de la franja (el que
/// está a los pies) y se buscan celdas más arriba que se ven más lejos que
/// el plano: el piso se hunde o se acaba.
///
/// Experimental: el modelo no da metros y se confunde con piso mojado,
/// reflejos o poca luz. Nunca dice que el piso está bien: si no encuentra
/// nada, devuelve null y el bastón sigue siendo lo que manda.
GroundDrop? detectGroundDrop(
  DepthObservation? depth, {
  required DateTime now,
  GroundDropConfig config = const GroundDropConfig(),
}) {
  final grid = depth?.grid;
  if (depth == null || grid == null) return null;
  if (now.difference(depth.timestamp) > config.maxAge) return null;
  final range = depth.robustHigh - depth.robustLow;
  if (!range.isFinite || range <= 0) return null;

  final x0 = (config.left * grid.width).floor();
  final x1 = math.min((config.right * grid.width).ceil(), grid.width);
  final y0 = (config.top * grid.height).floor();
  final y1 = math.min((config.bottom * grid.height).ceil(), grid.height);
  final columns = x1 - x0, rows = y1 - y0;
  if (columns < 4 || rows < 6) return null;

  // Profundidad inversa normalizada (0 lejos, 1 cerca) de la franja.
  final values = List<double>.filled(columns * rows, double.nan);
  var valid = 0;
  for (var r = 0; r < rows; r++) {
    for (var c = 0; c < columns; c++) {
      final v = grid.at(x0 + c, y0 + r);
      if (!v.isFinite) continue;
      values[r * columns + c] = (v - depth.robustLow) / range;
      valid++;
    }
  }
  if (valid < config.minimumValidFraction * values.length) return null;

  // Plano del piso con las filas de abajo: n = a + b·fila + c·columna.
  final referenceRows = math.max(3, (rows * config.referenceFraction).round());
  final plane = _fitPlane(values, columns, rows, rows - referenceRows, rows);
  if (plane == null) return null;
  final (a, b, cc) = plane;
  // El piso se acerca hacia abajo; si no, la cámara no mira al piso.
  if (b < config.minimumSlope) return null;

  // Celdas por encima de la referencia que se ven más lejos que el plano.
  final sunk = List<bool>.filled(values.length, false);
  final dips = List<double>.filled(values.length, 0);
  for (var r = 0; r < rows - referenceRows; r++) {
    for (var c = 0; c < columns; c++) {
      final v = values[r * columns + c];
      if (!v.isFinite) continue;
      final dip = (a + b * r + cc * c) - v;
      if (dip >= config.minimumDip) {
        sunk[r * columns + c] = true;
        dips[r * columns + c] = dip;
      }
    }
  }

  // El grupo de celdas hundidas más grande (vecinas arriba, abajo y a los
  // lados).
  final seen = List<bool>.filled(values.length, false);
  var bestCells = 0, bestBottom = -1, bestWidth = 0;
  var bestDip = 0.0;
  for (var start = 0; start < values.length; start++) {
    if (!sunk[start] || seen[start]) continue;
    final stack = [start];
    seen[start] = true;
    var cells = 0, lowest = -1, minCol = columns, maxCol = -1;
    var deepest = 0.0;
    while (stack.isNotEmpty) {
      final i = stack.removeLast();
      cells++;
      final r = i ~/ columns, c = i % columns;
      lowest = math.max(lowest, r);
      minCol = math.min(minCol, c);
      maxCol = math.max(maxCol, c);
      deepest = math.max(deepest, dips[i]);
      for (final (dr, dc) in const [(1, 0), (-1, 0), (0, 1), (0, -1)]) {
        final nr = r + dr, nc = c + dc;
        if (nr < 0 || nr >= rows || nc < 0 || nc >= columns) continue;
        final j = nr * columns + nc;
        if (sunk[j] && !seen[j]) {
          seen[j] = true;
          stack.add(j);
        }
      }
    }
    if (cells > bestCells) {
      bestCells = cells;
      bestBottom = lowest;
      bestWidth = maxCol - minCol + 1;
      bestDip = deepest;
    }
  }

  // Solo en el APK de depuración y una vez por observación de profundidad
  // (se reutiliza en varios cuadros de YOLO): para ajustar los umbrales en la
  // calle con `adb logcat`.
  if (kDebugMode && depth.timestamp != _lastLogged) {
    _lastLogged = depth.timestamp;
    debugPrint(
      'NAVI-EYES.Desnivel: pendiente=${b.toStringAsFixed(4)} '
      'celdas=$bestCells ancho=$bestWidth/$columns '
      'hundimiento=${bestDip.toStringAsFixed(2)}',
    );
  }
  if (bestCells < config.minimumCells) return null;
  return GroundDrop(
    kind: bestWidth >= config.edgeWidthFraction * columns
        ? GroundDropKind.edge
        : GroundDropKind.hole,
    // Su parte más baja está en la mitad de abajo de la franja.
    near: bestBottom >= rows ~/ 2,
    cells: bestCells,
    dip: bestDip,
    observedAt: depth.timestamp,
  );
}

DateTime? _lastLogged;

/// Mínimos cuadrados de n = a + b·fila + c·columna en las filas
/// [fromRow, toRow), descartando una vez el 20 % de celdas que peor ajustan
/// (pies, sombras). Null si no hay datos suficientes.
(double, double, double)? _fitPlane(
  List<double> values,
  int columns,
  int rows,
  int fromRow,
  int toRow,
) {
  final points = <(double, double, double)>[
    for (var r = fromRow; r < toRow; r++)
      for (var c = 0; c < columns; c++)
        if (values[r * columns + c].isFinite)
          (r.toDouble(), c.toDouble(), values[r * columns + c]),
  ];
  (double, double, double)? solve(List<(double, double, double)> pts) {
    if (pts.length < 8) return null;
    // Ecuaciones normales 3×3.
    var n = 0.0, sr = 0.0, sc = 0.0, srr = 0.0, scc = 0.0, src = 0.0;
    var sv = 0.0, srv = 0.0, scv = 0.0;
    for (final (r, c, v) in pts) {
      n++;
      sr += r;
      sc += c;
      srr += r * r;
      scc += c * c;
      src += r * c;
      sv += v;
      srv += r * v;
      scv += c * v;
    }
    final m = [
      [n, sr, sc, sv],
      [sr, srr, src, srv],
      [sc, src, scc, scv],
    ];
    for (var col = 0; col < 3; col++) {
      var pivot = col;
      for (var row = col + 1; row < 3; row++) {
        if (m[row][col].abs() > m[pivot][col].abs()) pivot = row;
      }
      if (m[pivot][col].abs() < 1e-9) return null;
      final tmp = m[col];
      m[col] = m[pivot];
      m[pivot] = tmp;
      for (var row = 0; row < 3; row++) {
        if (row == col) continue;
        final f = m[row][col] / m[col][col];
        for (var k = col; k < 4; k++) {
          m[row][k] -= f * m[col][k];
        }
      }
    }
    return (m[0][3] / m[0][0], m[1][3] / m[1][1], m[2][3] / m[2][2]);
  }

  final first = solve(points);
  if (first == null) return null;
  final (a, b, c) = first;
  final residuals = [
    for (final (r, cc, v) in points) ((v - (a + b * r + c * cc)).abs()),
  ]..sort();
  final cut =
      residuals[(residuals.length * 0.8).floor().clamp(
        0,
        residuals.length - 1,
      )];
  return solve([
    for (final (r, cc, v) in points)
      if ((v - (a + b * r + c * cc)).abs() <= cut) (r, cc, v),
  ]);
}
