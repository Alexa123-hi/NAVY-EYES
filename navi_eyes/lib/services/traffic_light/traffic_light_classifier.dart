import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:flutter/services.dart' show rootBundle;

import '../../models/traffic_light_observation.dart';

/// Red neuronal del curso (perceptrón de la compuerta AND ampliado) que dice
/// de qué color está un semáforo a partir de su recorte.
///
/// Entrenada con 1.000 recortes reales de semáforos colombianos (Mapillary),
/// 250 por clase: rojo, amarillo, verde y apagado (sin luz visible, de lado o
/// de espaldas). Entradas: 24 intervalos de tono + 3 de posición vertical de
/// la luz + 2 de intensidad = 29; capa oculta de 8 neuronas; 4 salidas
/// sigmoide. Los pesos vienen de `RedNeuronal_Semaforos_colombia.ipynb` y la
/// extracción de características reproduce exactamente la de Python.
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
    this._hueBins,
    this._positionBins,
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

  /// Por debajo de esta salida la red no da un estado.
  static const minimumProbability = 0.5;

  final List<List<double>> _w1;
  final List<List<double>> _w2;
  final List<double> _wb1;
  final List<double> _wb2;
  final double _bias;
  final List<double> _mean;
  final List<double> _std;
  final List<TrafficLightState> _classes;
  final int _hueBins;
  final int _positionBins;
  final double _pixelFraction;
  final double _blueMin;
  final double _blueMax;

  static Future<TrafficLightClassifier> load() async =>
      TrafficLightClassifier.fromJson(
        jsonDecode(await rootBundle.loadString(asset)) as Map<String, dynamic>,
      );

  factory TrafficLightClassifier.fromJson(Map<String, dynamic> json) {
    List<double> vector(String key) =>
        (json[key] as List).map((e) => (e as num).toDouble()).toList();
    List<List<double>> matrix(String key) => (json[key] as List)
        .map((row) => (row as List).map((e) => (e as num).toDouble()).toList())
        .toList();
    final blue = vector('azul_ignorado');
    return TrafficLightClassifier._(
      matrix('W1'),
      matrix('W2'),
      vector('Wb1'),
      vector('Wb2'),
      (json['sesgo'] as num).toDouble(),
      vector('media'),
      vector('desviacion'),
      [
        for (final name in (json['clases'] as List).cast<String>())
          switch (name) {
            'rojo' => TrafficLightState.red,
            'amarillo' => TrafficLightState.yellow,
            'verde' => TrafficLightState.green,
            'apagado' => TrafficLightState.off,
            _ => throw FormatException('Clase de semáforo desconocida: $name'),
          },
      ],
      (json['num_intervalos'] as num).toInt(),
      (json['num_posiciones'] as num).toInt(),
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
  /// semáforo.
  TrafficLightObservation classify(Uint8List rgb, int width, int height) {
    final p = predict(features(rgb, width, height));
    var best = 0;
    for (var i = 1; i < p.length; i++) {
      if (p[i] > p[best]) best = i;
    }
    return TrafficLightObservation(
      state: p[best] >= minimumProbability
          ? _classes[best]
          : TrafficLightState.unknown,
      probability: p[best],
      probabilities: p,
    );
  }

  /// Las 29 entradas de la red, igual que `extraer_caracteristicas` en Python.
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
    return [
      for (final h in hueHistogram) h / hueTotal,
      for (final p in positionHistogram) p / positionTotal,
      scoreSum / k, // ¿hay algo encendido y con color?
      valueSum / k - _median(value), // ¿la luz resalta sobre la carcasa?
    ];
  }

  /// Salida sigmoide de cada clase, en el orden del JSON.
  List<double> predict(List<double> input) {
    double sigmoid(double z) => 1 / (1 + math.exp(-z.clamp(-50.0, 50.0)));
    final x = [
      for (var i = 0; i < input.length; i++) (input[i] - _mean[i]) / _std[i],
    ];
    final hidden = List<double>.generate(_wb1.length, (j) {
      var z = _bias * _wb1[j];
      for (var i = 0; i < x.length; i++) {
        z += x[i] * _w1[i][j];
      }
      return sigmoid(z);
    });
    return List<double>.generate(_wb2.length, (j) {
      var z = _bias * _wb2[j];
      for (var i = 0; i < hidden.length; i++) {
        z += hidden[i] * _w2[i][j];
      }
      return sigmoid(z);
    });
  }

  /// Igual que `np.median`: con cantidad par, promedio de los dos del medio.
  static double _median(Float64List values) {
    final sorted = Float64List.fromList(values)..sort();
    final m = sorted.length ~/ 2;
    return sorted.length.isOdd ? sorted[m] : (sorted[m - 1] + sorted[m]) / 2;
  }

  /// Misma conversión que Pillow (`Image.convert('HSV')`): enteros 0..255.
  static (int, int, int) _rgbToPillowHsv(int r, int g, int b) {
    final maxc = math.max(r, math.max(g, b));
    final minc = math.min(r, math.min(g, b));
    if (maxc == minc) return (0, 0, maxc);
    final range = (maxc - minc).toDouble();
    final s = range / maxc;
    final rc = (maxc - r) / range, gc = (maxc - g) / range;
    final bc = (maxc - b) / range;
    final h = r == maxc
        ? bc - gc
        : g == maxc
        ? 2.0 + rc - bc
        : 4.0 + gc - rc;
    final hue = (h / 6.0 + 1.0) % 1.0;
    return (
      (hue * 255).toInt().clamp(0, 255),
      (s * 255).toInt().clamp(0, 255),
      maxc,
    );
  }
}
