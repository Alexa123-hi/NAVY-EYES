import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:flutter/services.dart' show rootBundle;

import '../../models/traffic_light_observation.dart';

/// Red neuronal del curso (perceptrón de la compuerta AND ampliado) que dice
/// de qué color está un semáforo y si es vehicular o peatonal, a partir de su
/// recorte.
///
/// Entrenada con 3.397 recortes reales de semáforos colombianos (Mapillary),
/// en 6 clases: rojo, amarillo y verde vehiculares, apagado (sin luz visible,
/// de lado o de espaldas), peatonal rojo y peatonal verde. 95,1 % en las 989
/// fotos de prueba (esquinas que la red nunca vio).
///
/// Entradas (395): 35 resúmenes de color, posición, intensidad y forma de la
/// luz; una miniatura de la luz por color (4×8×3); una miniatura en gris del
/// recorte (6×12) y un histograma de orientaciones de bordes (4×8×6). Son 5
/// redes de 48 neuronas ocultas y 6 salidas sigmoide; se promedian las 5, y
/// también el recorte con su espejo. Los pesos vienen de
/// `RedNeuronal_Semaforos_colombia.ipynb` y la extracción de características
/// reproduce exactamente la de Python (incluido el redimensionado de Pillow).
class TrafficLightClassifier {
  TrafficLightClassifier._(
    this._w1,
    this._w2,
    this._wb1,
    this._wb2,
    this._bias,
    this._mean,
    this._std,
    this._classes,
    this._pixelFraction,
    this._blueMin,
    this._blueMax,
  );

  static const asset = 'assets/models/semaforo_colombia.json';

  /// Margen alrededor de la caja de YOLO, igual que en los recortes de
  /// entrenamiento.
  static const cropMargin = 0.15;

  /// Alto máximo del recorte; más resolución no aporta y cuesta tiempo.
  static const maximumCropHeight = 160;

  /// Por debajo de esta salida la red no da un estado. Al promediar 5 redes y
  /// el espejo las salidas son más moderadas que las de una sola red.
  static const minimumProbability = 0.4;

  static const _hueBins = 24;
  static const _positionBins = 5;

  /// Por red: [entrada][oculta], [oculta][salida], sesgos.
  final List<Float64List> _w1;
  final List<Float64List> _w2;
  final List<Float64List> _wb1;
  final List<Float64List> _wb2;
  final double _bias;
  final Float64List _mean;
  final Float64List _std;
  final List<(TrafficLightState, bool)> _classes;
  final double _pixelFraction;
  final double _blueMin;
  final double _blueMax;

  int get _inputs => _mean.length;
  int get _hidden => _wb1.first.length;
  int get _outputs => _wb2.first.length;

  static Future<TrafficLightClassifier> load() async =>
      TrafficLightClassifier.fromJson(
        jsonDecode(await rootBundle.loadString(asset)) as Map<String, dynamic>,
      );

  factory TrafficLightClassifier.fromJson(Map<String, dynamic> json) {
    Float64List vector(List<dynamic> values) =>
        Float64List.fromList([for (final e in values) (e as num).toDouble()]);
    // Matriz por red, aplanada fila por fila.
    List<Float64List> stacked(String key) => [
      for (final net in json[key] as List)
        (net as List).first is List
            ? vector([for (final row in net) ...row as List])
            : vector(net),
    ];
    final blue = vector(json['azul_ignorado'] as List);
    return TrafficLightClassifier._(
      stacked('W1'),
      stacked('W2'),
      stacked('Wb1'),
      stacked('Wb2'),
      (json['sesgo'] as num).toDouble(),
      vector(json['media'] as List),
      vector(json['desviacion'] as List),
      [
        for (final name in (json['clases'] as List).cast<String>())
          switch (name) {
            'rojo' => (TrafficLightState.red, false),
            'amarillo' => (TrafficLightState.yellow, false),
            'verde' => (TrafficLightState.green, false),
            'apagado' => (TrafficLightState.off, false),
            'peatonal_rojo' => (TrafficLightState.red, true),
            'peatonal_verde' => (TrafficLightState.green, true),
            _ => throw FormatException('Clase de semáforo desconocida: $name'),
          },
      ],
      (json['porcentaje_pixeles'] as num).toDouble(),
      blue[0],
      blue[1],
    );
  }

  /// Recorta la caja de YOLO (con margen) del frame RGB orientado y la
  /// clasifica. [box] está normalizado (0..1) sobre ese frame.
  TrafficLightObservation classifyBox({
    required Uint8List orientedRgb,
    required int imageWidth,
    required int imageHeight,
    required Rect box,
  }) {
    final marginX = box.width * cropMargin, marginY = box.height * cropMargin;
    final left = ((box.left - marginX).clamp(0.0, 1.0) * imageWidth).floor();
    final top = ((box.top - marginY).clamp(0.0, 1.0) * imageHeight).floor();
    final right = ((box.right + marginX).clamp(0.0, 1.0) * imageWidth).ceil();
    final bottom = ((box.bottom + marginY).clamp(0.0, 1.0) * imageHeight)
        .ceil();
    final cropWidth = right - left, cropHeight = bottom - top;
    if (cropWidth < 2 || cropHeight < 2) {
      return const TrafficLightObservation(
        state: TrafficLightState.unknown,
        probability: 0,
        probabilities: [],
      );
    }
    // Se toma un píxel de cada `step` si la caja es muy alta.
    final step = math.max(1, (cropHeight / maximumCropHeight).ceil());
    final width = (cropWidth / step).ceil(),
        height = (cropHeight / step).ceil();
    final rgb = Uint8List(width * height * 3);
    var o = 0;
    for (var y = 0; y < height; y++) {
      final row = (top + y * step) * imageWidth;
      for (var x = 0; x < width; x++) {
        final i = (row + left + x * step) * 3;
        rgb[o++] = orientedRgb[i];
        rgb[o++] = orientedRgb[i + 1];
        rgb[o++] = orientedRgb[i + 2];
      }
    }
    return classify(rgb, width, height);
  }

  /// Clasifica una imagen RGB (3 bytes por píxel) que ya es el recorte del
  /// semáforo. Promedia el recorte y su espejo, como en el cuaderno.
  TrafficLightObservation classify(Uint8List rgb, int width, int height) {
    final p = predictAveraged(
      features(rgb, width, height),
      features(mirror(rgb, width, height), width, height),
    );
    var best = 0;
    for (var i = 1; i < p.length; i++) {
      if (p[i] > p[best]) best = i;
    }
    final (state, pedestrian) = _classes[best];
    final confident = p[best] >= minimumProbability;
    return TrafficLightObservation(
      state: confident ? state : TrafficLightState.unknown,
      pedestrian: confident && pedestrian,
      probability: p[best],
      probabilities: p,
    );
  }

  /// Promedio de las 5 redes sobre el recorte y su espejo.
  List<double> predictAveraged(List<double> input, List<double> mirrored) {
    final a = predict(input), b = predict(mirrored);
    return [for (var i = 0; i < a.length; i++) (a[i] + b[i]) / 2];
  }

  /// Promedio de las salidas sigmoide de las 5 redes, en el orden del JSON.
  List<double> predict(List<double> input) {
    double sigmoid(double z) => 1 / (1 + math.exp(-z.clamp(-50.0, 50.0)));
    final x = Float64List(_inputs);
    for (var i = 0; i < _inputs; i++) {
      x[i] = (input[i] - _mean[i]) / _std[i];
    }
    final sum = List<double>.filled(_outputs, 0);
    final hidden = Float64List(_hidden);
    for (var net = 0; net < _w1.length; net++) {
      final w1 = _w1[net], w2 = _w2[net], b1 = _wb1[net], b2 = _wb2[net];
      for (var j = 0; j < _hidden; j++) {
        var z = _bias * b1[j];
        for (var i = 0; i < _inputs; i++) {
          z += x[i] * w1[i * _hidden + j];
        }
        hidden[j] = sigmoid(z);
      }
      for (var j = 0; j < _outputs; j++) {
        var z = _bias * b2[j];
        for (var i = 0; i < _hidden; i++) {
          z += hidden[i] * w2[i * _outputs + j];
        }
        sum[j] += sigmoid(z);
      }
    }
    return [for (final s in sum) s / _w1.length];
  }

  /// Las 395 entradas de la red, igual que `extraer_caracteristicas` en Python.
  List<double> features(Uint8List rgb, int width, int height) {
    final n = width * height;
    final hue = Float64List(n);
    final value = Float64List(n);
    final score = Float64List(n);
    for (var i = 0; i < n; i++) {
      final hsv = _rgbToPillowHsv(rgb[3 * i], rgb[3 * i + 1], rgb[3 * i + 2]);
      hue[i] = hsv.$1 / 255;
      final saturation = hsv.$2 / 255;
      value[i] = hsv.$3 / 255;
      // Ningún semáforo es azul: se ignora el cielo.
      score[i] = hue[i] > _blueMin && hue[i] < _blueMax
          ? 0
          : saturation * value[i] * value[i];
    }
    final gray = _toPillowGray(rgb, n);
    return [
      ..._lightSummary(hue, value, score, width, height),
      ..._lightByColor(hue, score, width, height),
      ..._grayThumbnail(gray, width, height),
      ..._edgeOrientations(gray, width, height),
    ];
  }

  /// 35 valores: tono (24), altura (5), intensidad (2) y forma (4) de la luz.
  List<double> _lightSummary(
    Float64List hue,
    Float64List value,
    Float64List score,
    int width,
    int height,
  ) {
    final n = width * height;
    final k = math.max(30, (n * _pixelFraction).floor());
    // De mayor a menor puntaje; en empates gana el índice mayor (igual que
    // argsort estable en Python).
    final order = List<int>.generate(n, (i) => i)
      ..sort((a, b) {
        final c = score[b].compareTo(score[a]);
        return c != 0 ? c : b.compareTo(a);
      });
    final hueHistogram = List<double>.filled(_hueBins, 0);
    final positionHistogram = List<double>.filled(_positionBins, 0);
    var scoreSum = 0.0, valueSum = 0.0;
    for (final i in order.take(k)) {
      hueHistogram[math.min((hue[i] * _hueBins).floor(), _hueBins - 1)] +=
          score[i];
      final row = (i ~/ width) / height;
      positionHistogram[math.min(
            (row * _positionBins).floor(),
            _positionBins - 1,
          )] +=
          score[i];
      scoreSum += score[i];
      valueSum += value[i];
    }
    final hueTotal = hueHistogram.fold<double>(0, (a, b) => a + b) + 1e-6;
    final positionTotal =
        positionHistogram.fold<double>(0, (a, b) => a + b) + 1e-6;

    // Forma, medida sobre toda la zona encendida.
    final maximum = score.reduce(math.max);
    var lit = 0, minRow = height, maxRow = -1, minCol = width, maxCol = -1;
    for (var i = 0; i < n; i++) {
      if (score[i] > 0 && score[i] >= 0.35 * maximum) {
        lit++;
        final r = i ~/ width, c = i % width;
        minRow = math.min(minRow, r);
        maxRow = math.max(maxRow, r);
        minCol = math.min(minCol, c);
        maxCol = math.max(maxCol, c);
      }
    }
    // Sin luz, la caja de la luz es de 1×1 (como en Python).
    final lightHeight = lit == 0 ? 1 : maxRow - minRow + 1;
    final lightWidth = lit == 0 ? 1 : maxCol - minCol + 1;
    return [
      for (final h in hueHistogram) h / hueTotal,
      for (final p in positionHistogram) p / positionTotal,
      scoreSum / k, // ¿hay algo encendido y con color?
      valueSum / k - _median(value), // ¿la luz resalta sobre la carcasa?
      width / height,
      lit /
          (lightHeight * lightWidth), // un círculo ~0,78; un muñeco mucho menos
      lightWidth / lightHeight,
      lit / n,
    ];
  }

  /// 96 valores: dónde brilla el rojo, el amarillo y el verde (4×8 cada uno).
  List<double> _lightByColor(
    Float64List hue,
    Float64List score,
    int width,
    int height, {
    int cellsX = 4,
    int cellsY = 8,
  }) {
    final maximum = score.reduce(math.max) + 1e-6;
    final cells = cellsX * cellsY;
    final sums = List<double>.filled(3 * cells, 0);
    final counts = List<int>.filled(cells, 0);
    for (var r = 0; r < height; r++) {
      final int cy = math.min(r * cellsY ~/ height, cellsY - 1);
      for (var c = 0; c < width; c++) {
        final int cx = math.min(c * cellsX ~/ width, cellsX - 1);
        final cell = cy * cellsX + cx;
        counts[cell]++;
        final i = r * width + c;
        final t = hue[i], p = score[i] / maximum;
        if (t < 0.06 || t > 0.88) {
          sums[cell] += p;
        } else if (t < 0.2) {
          sums[cells + cell] += p;
        } else if (t <= 0.52) {
          sums[2 * cells + cell] += p;
        }
      }
    }
    return [
      for (var i = 0; i < 3 * cells; i++)
        sums[i] / math.max(counts[i % cells], 1),
    ];
  }

  /// 72 valores: el recorte en gris reducido a 6×12 y normalizado.
  List<double> _grayThumbnail(Uint8List gray, int width, int height) {
    final small = pillowBilinearResize(gray, width, height, 6, 12);
    var mean = 0.0;
    for (final v in small) {
      mean += v;
    }
    mean /= small.length;
    var variance = 0.0;
    for (final v in small) {
      variance += (v - mean) * (v - mean);
    }
    final std = math.sqrt(variance / small.length) + 1e-6;
    return [for (final v in small) (v - mean) / std];
  }

  /// 192 valores: orientación de los bordes en una cuadrícula de 4×8 celdas
  /// (6 direcciones por celda), normalizado.
  List<double> _edgeOrientations(
    Uint8List gray,
    int width,
    int height, {
    int cellsX = 4,
    int cellsY = 8,
    int directions = 6,
  }) {
    const cell = 6;
    final w = cellsX * cell, h = cellsY * cell;
    final g = pillowBilinearResize(gray, width, height, w, h);
    final out = List<double>.filled(cellsX * cellsY * directions, 0);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final gx = x > 0 && x < w - 1
            ? (g[y * w + x + 1] - g[y * w + x - 1]).toDouble()
            : 0.0;
        final gy = y > 0 && y < h - 1
            ? (g[(y + 1) * w + x] - g[(y - 1) * w + x]).toDouble()
            : 0.0;
        final magnitude = math.sqrt(gx * gx + gy * gy);
        final angle = (math.atan2(gy, gx) % math.pi) / math.pi;
        final bin = math.min((angle * directions).toInt(), directions - 1);
        out[((y ~/ cell) * cellsX + x ~/ cell) * directions + bin] += magnitude;
      }
    }
    var norm = 0.0;
    for (final v in out) {
      norm += v * v;
    }
    norm = math.sqrt(norm) + 1e-6;
    return [for (final v in out) v / norm];
  }

  /// Espejo horizontal de una imagen RGB.
  static Uint8List mirror(Uint8List rgb, int width, int height) {
    final out = Uint8List(rgb.length);
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final from = (y * width + x) * 3, to = (y * width + width - 1 - x) * 3;
        out[to] = rgb[from];
        out[to + 1] = rgb[from + 1];
        out[to + 2] = rgb[from + 2];
      }
    }
    return out;
  }

  /// Igual que Pillow `convert('L')`: L = (19595 R + 38470 G + 7471 B + 0x8000) >> 16.
  static Uint8List _toPillowGray(Uint8List rgb, int n) {
    final out = Uint8List(n);
    for (var i = 0; i < n; i++) {
      out[i] =
          (rgb[3 * i] * 19595 +
              rgb[3 * i + 1] * 38470 +
              rgb[3 * i + 2] * 7471 +
              0x8000) >>
          16;
    }
    return out;
  }

  /// Igual que Pillow `resize((outW, outH), Image.BILINEAR)` sobre una imagen
  /// en gris: filtro triangular con soporte escalado, pasada horizontal y
  /// luego vertical, en aritmética de punto fijo de 22 bits.
  static Uint8List pillowBilinearResize(
    Uint8List src,
    int inW,
    int inH,
    int outW,
    int outH,
  ) {
    var image = src;
    var w = inW;
    if (outW != inW) {
      image = _resamplePass(image, inW, inH, outW, horizontal: true);
      w = outW;
    }
    if (outH != inH) {
      image = _resamplePass(image, w, inH, outH, horizontal: false);
    }
    return image;
  }

  static const _precisionBits = 32 - 8 - 2;

  static Uint8List _resamplePass(
    Uint8List src,
    int w,
    int h,
    int outSize, {
    required bool horizontal,
  }) {
    final inSize = horizontal ? w : h;
    final scale = inSize / outSize;
    final filterScale = math.max(scale, 1.0);
    final support = 1.0 * filterScale;
    final ss = 1.0 / filterScale;
    final mins = List<int>.filled(outSize, 0);
    final weights = <List<int>>[];
    for (var o = 0; o < outSize; o++) {
      final center = (o + 0.5) * scale;
      var min = (center - support + 0.5).toInt();
      if (min < 0) min = 0;
      var max = (center + support + 0.5).toInt();
      if (max > inSize) max = inSize;
      final count = max - min;
      final k = List<double>.filled(count, 0);
      var total = 0.0;
      for (var i = 0; i < count; i++) {
        final d = ((i + min - center + 0.5) * ss).abs();
        k[i] = d < 1 ? 1 - d : 0;
        total += k[i];
      }
      mins[o] = min;
      weights.add([
        for (final v in k)
          () {
            final kk = (total != 0 ? v / total : v) * (1 << _precisionBits);
            return kk < 0 ? (-0.5 + kk).toInt() : (0.5 + kk).toInt();
          }(),
      ]);
    }
    int clip8(int v) => v >= (1 << _precisionBits << 8)
        ? 255
        : v <= 0
        ? 0
        : v >> _precisionBits;
    final outW = horizontal ? outSize : w, outH = horizontal ? h : outSize;
    final out = Uint8List(outW * outH);
    for (var y = 0; y < outH; y++) {
      for (var x = 0; x < outW; x++) {
        final o = horizontal ? x : y;
        final k = weights[o], min = mins[o];
        var sum = 1 << (_precisionBits - 1);
        for (var i = 0; i < k.length; i++) {
          final v = horizontal ? src[y * w + min + i] : src[(min + i) * w + x];
          sum += v * k[i];
        }
        out[y * outW + x] = clip8(sum);
      }
    }
    return out;
  }

  /// Igual que `np.median`: con cantidad par, promedio de los dos del medio.
  static double _median(Float64List values) {
    final sorted = Float64List.fromList(values)..sort();
    final m = sorted.length ~/ 2;
    return sorted.length.isOdd ? sorted[m] : (sorted[m - 1] + sorted[m]) / 2;
  }

  static final _f32 = Float32List(1);

  /// Redondea a precisión simple (`float` de C).
  static double _f(double v) {
    _f32[0] = v;
    return _f32[0];
  }

  /// Misma conversión que Pillow (`Image.convert('HSV')`), que calcula en
  /// `float` de C: enteros 0..255. Con doble precisión algunos tonos caían un
  /// paso más arriba o más abajo.
  static (int, int, int) _rgbToPillowHsv(int r, int g, int b) {
    final maxc = math.max(r, math.max(g, b));
    final minc = math.min(r, math.min(g, b));
    if (maxc == minc) return (0, 0, maxc);
    final cr = _f((maxc - minc).toDouble());
    final s = _f(cr / maxc);
    final rc = _f((maxc - r) / cr), gc = _f((maxc - g) / cr);
    final bc = _f((maxc - b) / cr);
    var h = _f(
      r == maxc
          ? bc - gc
          : g == maxc
          ? 2.0 + rc - bc
          : 4.0 + gc - rc,
    );
    h = _f((h / 6.0 + 1.0) % 1.0);
    return (
      (h * 255.0).toInt().clamp(0, 255),
      (s * 255.0).toInt().clamp(0, 255),
      maxc,
    );
  }
}
