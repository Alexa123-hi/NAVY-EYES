import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:flutter/foundation.dart';

import '../../models/traffic_light_observation.dart';
import '../research/research_store.dart';
import 'traffic_light_classifier.dart';

/// Prueba de campo del semáforo (solo modo técnico, apagada por defecto).
///
/// Guarda cada recorte que YOLO entrega al clasificador, tal como lo recibe la
/// red, con la predicción y su probabilidad, para etiquetarlos después a mano y
/// medir el modelo con `training/traffic_light/evaluate.py`. Es solo para
/// evaluar el semáforo: va en su propia carpeta privada
/// (`no_backup/traffic_light_field/`), separada del Modo Investigación, y
/// nunca entra al dataset del modelo de pesos. No guarda GPS ni el frame
/// completo; solo el recorte del semáforo.
class TrafficLightFieldRecorder {
  TrafficLightFieldRecorder({Future<Directory> Function()? root})
    : _root = root ?? _defaultRoot;

  /// El de la app (lo usa la percepción y el interruptor del modo técnico).
  static final instance = TrafficLightFieldRecorder();

  /// Tope por prueba, para no llenar el teléfono si se olvida apagarlo.
  static const maximumCrops = 3000;

  static const csvHeader =
      'archivo,n,t_ms,prediccion,argmax,prob_max,'
      'p_rojo,p_amarillo,p_verde,p_apagado,p_peatonal_rojo,p_peatonal_verde,'
      'ancho,alto,caja_izq,caja_arr,caja_der,caja_abj';

  final Future<Directory> Function() _root;

  /// true mientras se guardan recortes.
  final ValueNotifier<bool> enabled = ValueNotifier(false);

  /// Recortes guardados en la prueba actual.
  final ValueNotifier<int> saved = ValueNotifier(0);

  /// true mientras el Modo Investigación tiene una sesión abierta (lo
  /// mantiene `ResearchController`). Los dos no pueden estar activos a la vez.
  final ValueNotifier<bool> researchCaptureActive = ValueNotifier(false);

  Directory? _directory;
  final Stopwatch _clock = Stopwatch();
  Future<void> _pending = Future.value();

  /// Carpeta de la prueba actual (o de la última).
  Directory? get directory => _directory;

  static Future<Directory> _defaultRoot() async {
    final research = await ResearchStore.privateAndroid();
    return Directory('${research.root.parent.path}/traffic_light_field');
  }

  /// Empieza una prueba nueva en su propia carpeta. Falla con
  /// [ExclusiveModeError] si el Modo Investigación tiene una sesión abierta.
  Future<void> start() async {
    if (enabled.value) return;
    if (researchCaptureActive.value) {
      throw const ExclusiveModeError(researchBlocksFieldMessage);
    }
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final name =
        'campo_${now.year}${two(now.month)}${two(now.day)}_'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}';
    final dir = Directory('${(await _root()).path}/$name');
    await dir.create(recursive: true);
    await File('${dir.path}/recortes.csv').writeAsString('$csvHeader\n');
    _directory = dir;
    saved.value = 0;
    _clock
      ..reset()
      ..start();
    enabled.value = true;
  }

  /// Deja de guardar y espera a que se escriba lo pendiente.
  Future<void> stop() async {
    enabled.value = false;
    _clock.stop();
    await _pending;
  }

  /// Guarda un recorte (sin bloquear la percepción). No hace nada si está
  /// apagado o se llegó al tope.
  void record({
    required FieldCrop crop,
    required TrafficLightObservation observation,
    required Rect box,
  }) {
    final dir = _directory;
    if (!enabled.value || dir == null || saved.value >= maximumCrops) return;
    final n = ++saved.value;
    final name = 'recorte_${n.toString().padLeft(5, '0')}.png';
    final line = csvLine(
      file: name,
      n: n,
      elapsedMs: _clock.elapsedMilliseconds,
      crop: crop,
      observation: observation,
      box: box,
    );
    final png = encodeRgbPng(crop.rgb, crop.width, crop.height);
    _pending = _pending.then((_) async {
      try {
        await File('${dir.path}/$name').writeAsBytes(png, flush: true);
        await File(
          '${dir.path}/recortes.csv',
        ).writeAsString('$line\n', mode: FileMode.append, flush: true);
      } catch (_) {
        // Una escritura fallida no debe afectar a la percepción.
      }
    });
  }

  /// Una fila de `recortes.csv`.
  @visibleForTesting
  static String csvLine({
    required String file,
    required int n,
    required int elapsedMs,
    required FieldCrop crop,
    required TrafficLightObservation observation,
    required Rect box,
  }) {
    final p = observation.probabilities;
    var best = 0;
    for (var i = 1; i < p.length; i++) {
      if (p[i] > p[best]) best = i;
    }
    String f(double v) => v.toStringAsFixed(6);
    return [
      file,
      n,
      elapsedMs,
      fieldClassName(observation),
      p.isEmpty ? 'desconocido' : fieldClassNames[best],
      f(observation.probability),
      for (var i = 0; i < 6; i++) i < p.length ? f(p[i]) : '',
      crop.width,
      crop.height,
      f(box.left),
      f(box.top),
      f(box.right),
      f(box.bottom),
    ].join(',');
  }
}

/// El grabador de recortes y el Modo Investigación no pueden estar activos a
/// la vez: lo que uno graba no debe depender del otro.
class ExclusiveModeError implements Exception {
  const ExclusiveModeError(this.message);
  final String message;
  @override
  String toString() => message;
}

const researchBlocksFieldMessage =
    'Hay una sesión del Modo Investigación abierta. Termínala y sal del Modo '
    'Investigación antes de guardar recortes de semáforo.';
const fieldBlocksResearchMessage =
    'El grabador de recortes de semáforo está encendido. Apágalo en el modo '
    'técnico antes de crear o iniciar una captura de investigación.';

/// Nombres de las clases como en el dataset y `evaluate.py` (orden del modelo).
const fieldClassNames = [
  'rojo',
  'amarillo',
  'verde',
  'apagado',
  'peatonal_rojo',
  'peatonal_verde',
];

/// La predicción con el nombre de carpeta del dataset; «desconocido» si la
/// red no superó el umbral.
String fieldClassName(TrafficLightObservation o) => switch (o.state) {
  TrafficLightState.red => o.pedestrian ? 'peatonal_rojo' : 'rojo',
  TrafficLightState.green => o.pedestrian ? 'peatonal_verde' : 'verde',
  TrafficLightState.yellow => 'amarillo',
  TrafficLightState.off => 'apagado',
  TrafficLightState.unknown => 'desconocido',
};

/// Recorte RGB (3 bytes por píxel).
class FieldCrop {
  const FieldCrop(this.rgb, this.width, this.height);
  final Uint8List rgb;
  final int width, height;
}

/// El mismo recorte que [TrafficLightClassifier.classifyBox] entrega a la red
/// (margen [TrafficLightClassifier.cropMargin] y un píxel de cada `step` si es
/// más alto que [TrafficLightClassifier.maximumCropHeight]). Una prueba
/// verifica que clasificarlo da lo mismo que `classifyBox`. null si la caja no
/// da un recorte.
FieldCrop? fieldCropFor({
  required Uint8List orientedRgb,
  required int imageWidth,
  required int imageHeight,
  required Rect box,
}) {
  const margin = TrafficLightClassifier.cropMargin;
  final marginX = box.width * margin, marginY = box.height * margin;
  final left = ((box.left - marginX).clamp(0.0, 1.0) * imageWidth).floor();
  final top = ((box.top - marginY).clamp(0.0, 1.0) * imageHeight).floor();
  final right = ((box.right + marginX).clamp(0.0, 1.0) * imageWidth).ceil();
  final bottom = ((box.bottom + marginY).clamp(0.0, 1.0) * imageHeight).ceil();
  final cropWidth = right - left, cropHeight = bottom - top;
  if (cropWidth < 2 || cropHeight < 2) return null;
  final step = math.max(
    1,
    (cropHeight / TrafficLightClassifier.maximumCropHeight).ceil(),
  );
  final width = (cropWidth / step).ceil(), height = (cropHeight / step).ceil();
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
  return FieldCrop(rgb, width, height);
}

/// La red de la app, intacta, que además entrega a [recorder] cada recorte que
/// clasifica. Con el recorder apagado solo delega: el resultado es idéntico.
class RecordingTrafficLightClassifier implements TrafficLightClassifier {
  RecordingTrafficLightClassifier(this.inner, this.recorder);

  final TrafficLightClassifier inner;
  final TrafficLightFieldRecorder recorder;

  /// Carga la red del asset envuelta con el recorder de la app.
  static Future<TrafficLightClassifier> load() async =>
      RecordingTrafficLightClassifier(
        await TrafficLightClassifier.load(),
        TrafficLightFieldRecorder.instance,
      );

  @override
  TrafficLightObservation classifyBox({
    required Uint8List orientedRgb,
    required int imageWidth,
    required int imageHeight,
    required Rect box,
  }) {
    final result = inner.classifyBox(
      orientedRgb: orientedRgb,
      imageWidth: imageWidth,
      imageHeight: imageHeight,
      box: box,
    );
    if (recorder.enabled.value) {
      final crop = fieldCropFor(
        orientedRgb: orientedRgb,
        imageWidth: imageWidth,
        imageHeight: imageHeight,
        box: box,
      );
      if (crop != null) {
        recorder.record(crop: crop, observation: result, box: box);
      }
    }
    return result;
  }

  @override
  TrafficLightObservation classify(Uint8List rgb, int width, int height) =>
      inner.classify(rgb, width, height);

  @override
  List<double> predictAveraged(List<double> input, List<double> mirrored) =>
      inner.predictAveraged(input, mirrored);

  @override
  List<double> predict(List<double> input) => inner.predict(input);

  @override
  List<double> features(Uint8List rgb, int width, int height) =>
      inner.features(rgb, width, height);
}

/// PNG RGB de 8 bits sin dependencias (filtro 0 en cada fila, zlib de
/// `dart:io`). Se abre en cualquier visor y en Pillow.
Uint8List encodeRgbPng(Uint8List rgb, int width, int height) {
  final raw = BytesBuilder(copy: false);
  for (var y = 0; y < height; y++) {
    raw.addByte(0);
    raw.add(Uint8List.sublistView(rgb, y * width * 3, (y + 1) * width * 3));
  }
  final out = BytesBuilder(copy: false)
    ..add(const [137, 80, 78, 71, 13, 10, 26, 10]);
  void chunk(String type, List<int> data) {
    final typed = [...type.codeUnits, ...data];
    out
      ..add(_uint32(data.length))
      ..add(typed)
      ..add(_uint32(_crc32(typed)));
  }

  chunk('IHDR', [..._uint32(width), ..._uint32(height), 8, 2, 0, 0, 0]);
  chunk('IDAT', ZLibCodec().encode(raw.takeBytes()));
  chunk('IEND', const []);
  return out.takeBytes();
}

List<int> _uint32(int v) => [
  (v >> 24) & 0xff,
  (v >> 16) & 0xff,
  (v >> 8) & 0xff,
  v & 0xff,
];

final List<int> _crcTable = List.generate(256, (n) {
  var c = n;
  for (var k = 0; k < 8; k++) {
    c = (c & 1) != 0 ? 0xedb88320 ^ (c >> 1) : c >> 1;
  }
  return c;
});

int _crc32(List<int> bytes) {
  var c = 0xffffffff;
  for (final b in bytes) {
    c = _crcTable[(c ^ b) & 0xff] ^ (c >> 8);
  }
  return c ^ 0xffffffff;
}
