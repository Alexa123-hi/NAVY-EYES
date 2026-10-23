import 'dart:math' as math;
import 'dart:ui';

import '../../models/detected_object.dart';
import 'object_proximity.dart';

class ObjectTrackerConfig {
  const ObjectTrackerConfig({
    this.iouThreshold = 0.3,
    this.confirmHits = 3,
    this.maxMissedFrames = 3,
    this.maxTrackAge = const Duration(milliseconds: 1500),
    this.maxFrameGap = const Duration(seconds: 2),
    this.edgeMargin = 0.01,
    this.areaWindow = const Duration(seconds: 3),
    this.minAreaSamples = 3,
    this.minAreaSpan = const Duration(milliseconds: 800),
    this.areaRateThreshold = 0.25,
    this.proximityWindow = const Duration(seconds: 6),
    this.minProximitySamples = 2,
    this.minProximitySpan = const Duration(milliseconds: 1000),
    this.proximityRateThreshold = 0.05,
  }) : assert(iouThreshold > 0 && iouThreshold <= 1),
       assert(confirmHits >= 1),
       assert(maxMissedFrames >= 0),
       assert(minAreaSamples >= 2),
       assert(minProximitySamples >= 2);

  /// IoU mínima, solo entre detecciones de la misma clase.
  final double iouThreshold;

  /// Asociaciones consecutivas o no necesarias para confirmar un track.
  final int confirmHits;

  /// Frames procesados sin asociación antes de descartar el track.
  final int maxMissedFrames;

  /// Tiempo máximo sin asociación antes de descartar el track.
  final Duration maxTrackAge;

  /// Un salto mayor entre frames (o hacia atrás) reinicia el tracker: el flujo
  /// es discontinuo y las identidades previas no son fiables.
  final Duration maxFrameGap;

  /// Cajas a menos de este margen del borde están recortadas por la imagen:
  /// su área no sirve para tendencias.
  final double edgeMargin;

  final Duration areaWindow;
  final int minAreaSamples;
  final Duration minAreaSpan;

  /// Pendiente mínima de ln(área) por segundo (0,25 ≈ +28 %/s).
  final double areaRateThreshold;

  /// Depth llega cada ~1,8 s: la ventana debe abarcar varias muestras.
  final Duration proximityWindow;
  final int minProximitySamples;
  final Duration minProximitySpan;

  /// Pendiente mínima de proximidad relativa (0..1) por segundo.
  final double proximityRateThreshold;
}

/// Dirección del cambio relativo entre cámara y objeto.
///
/// Un «acercamiento» puede deberse a que el objeto se mueve, a que la persona
/// camina hacia él o a que gira el teléfono: no es movimiento propio del
/// objeto ni velocidad real.
enum TrendDirection { approachingEstimate, noReliableTrend, recedingEstimate }

enum TrendReason {
  estimated,
  insufficientSamples,
  insufficientSpan,
  belowThreshold,
}

class TrendEstimate {
  const TrendEstimate({
    required this.direction,
    required this.reason,
    required this.sampleCount,
    this.ratePerSecond,
  });

  const TrendEstimate.none(TrendReason reason, int sampleCount)
    : this(
        direction: TrendDirection.noReliableTrend,
        reason: reason,
        sampleCount: sampleCount,
      );

  final TrendDirection direction;
  final TrendReason reason;
  final int sampleCount;

  /// Pendiente por mínimos cuadrados; null sin datos suficientes.
  final double? ratePerSecond;
}

/// Detección del frame actual con su identidad temporal.
class TrackedObject {
  const TrackedObject({
    required this.trackId,
    required this.object,
    required this.confirmed,
    required this.hits,
    required this.firstSeen,
    required this.areaTrend,
    required this.proximityTrend,
  });

  /// Estable mientras dure la asociación; nunca se reutiliza en la sesión de
  /// la app, tampoco tras un reinicio.
  final int trackId;
  final DetectedObject object;

  /// Alcanzó [ObjectTrackerConfig.confirmHits] asociaciones.
  final bool confirmed;
  final int hits;
  final DateTime firstSeen;

  /// Tendencia de ln(área relativa) de la caja.
  final TrendEstimate areaTrend;

  /// Tendencia de la proximidad relativa Depth (solo muestras válidas).
  final TrendEstimate proximityTrend;
}

/// Asociación greedy por IoU entre frames, sin modelo adicional.
class ObjectTracker {
  ObjectTracker([this.config = const ObjectTrackerConfig()]);

  final ObjectTrackerConfig config;
  final List<_Track> _tracks = [];
  int _nextId = 1;
  int? _generation;
  DateTime? _lastTimestamp;

  int get activeTrackCount => _tracks.length;

  /// Olvida todos los tracks (cambio de sesión, cámara perdida, pausa).
  void reset() {
    _tracks.clear();
    _generation = null;
    _lastTimestamp = null;
  }

  /// Procesa un frame. [proximities], si se da, va alineada con [objects].
  /// Devuelve un [TrackedObject] por detección, en el mismo orden.
  List<TrackedObject> update(
    List<DetectedObject> objects, {
    required DateTime timestamp,
    required int generation,
    List<ObjectProximity>? proximities,
  }) {
    if (proximities != null && proximities.length != objects.length) {
      throw ArgumentError('proximities no está alineada con objects.');
    }
    final last = _lastTimestamp;
    if (_generation != generation ||
        (last != null &&
            (timestamp.isBefore(last) ||
                timestamp.difference(last) > config.maxFrameGap))) {
      reset();
    }
    _generation = generation;
    _lastTimestamp = timestamp;

    final assignment = List<_Track?>.filled(objects.length, null);
    final pairs = <({double iou, int track, int object})>[];
    for (var t = 0; t < _tracks.length; t++) {
      for (var o = 0; o < objects.length; o++) {
        if (_tracks[t].label != objects[o].label) continue;
        final iou = boxIou(_tracks[t].box, objects[o].boundingBox);
        if (iou >= config.iouThreshold) {
          pairs.add((iou: iou, track: t, object: o));
        }
      }
    }
    // Mayor IoU primero; los empates se resuelven por track más antiguo y
    // orden de detección para que el resultado sea determinista.
    pairs.sort((a, b) {
      final byIou = b.iou.compareTo(a.iou);
      if (byIou != 0) return byIou;
      final byTrack = _tracks[a.track].id.compareTo(_tracks[b.track].id);
      return byTrack != 0 ? byTrack : a.object.compareTo(b.object);
    });
    final usedTracks = <int>{};
    for (final pair in pairs) {
      if (usedTracks.contains(pair.track) || assignment[pair.object] != null) {
        continue;
      }
      usedTracks.add(pair.track);
      assignment[pair.object] = _tracks[pair.track];
    }

    // Solo caducan los tracks que no se asociaron en este frame.
    final matched = assignment.whereType<_Track>().toSet();
    for (final track in _tracks) {
      if (!matched.contains(track)) track.missed++;
    }
    _tracks.removeWhere(
      (track) =>
          !matched.contains(track) &&
          (track.missed > config.maxMissedFrames ||
              timestamp.difference(track.lastSeen) > config.maxTrackAge),
    );

    final results = <TrackedObject>[];
    for (var o = 0; o < objects.length; o++) {
      final object = objects[o];
      final track = assignment[o] ?? _Track(_nextId++, object.label, timestamp);
      if (assignment[o] == null) _tracks.add(track);
      track
        ..box = object.boundingBox
        ..hits += 1
        ..missed = 0
        ..lastSeen = timestamp;
      if (track.hits >= config.confirmHits) track.confirmed = true;
      _recordSamples(track, object, proximities?[o], timestamp);
      results.add(
        TrackedObject(
          trackId: track.id,
          object: object,
          confirmed: track.confirmed,
          hits: track.hits,
          firstSeen: track.firstSeen,
          areaTrend: _trend(
            track.areaSamples,
            timestamp,
            minSamples: config.minAreaSamples,
            minSpan: config.minAreaSpan,
            threshold: config.areaRateThreshold,
          ),
          proximityTrend: _trend(
            track.proximitySamples,
            timestamp,
            minSamples: config.minProximitySamples,
            minSpan: config.minProximitySpan,
            threshold: config.proximityRateThreshold,
          ),
        ),
      );
    }
    return results;
  }

  void _recordSamples(
    _Track track,
    DetectedObject object,
    ObjectProximity? proximity,
    DateTime timestamp,
  ) {
    final box = object.boundingBox;
    final clipped =
        box.left <= config.edgeMargin ||
        box.top <= config.edgeMargin ||
        box.right >= 1 - config.edgeMargin ||
        box.bottom >= 1 - config.edgeMargin;
    if (!clipped && object.relativeArea > 0) {
      track.areaSamples.add(
        _Sample(timestamp, math.log(object.relativeArea), null),
      );
    }
    track.areaSamples.removeWhere(
      (s) => timestamp.difference(s.time) > config.areaWindow,
    );

    // Una misma observación Depth se repite en varios frames YOLO: solo cuenta
    // una vez para no fingir más evidencia de la que hay.
    if (proximity != null &&
        proximity.isValid &&
        proximity.depthTimestamp != null &&
        (track.proximitySamples.isEmpty ||
            track.proximitySamples.last.source != proximity.depthTimestamp)) {
      track.proximitySamples.add(
        _Sample(
          proximity.depthTimestamp!,
          proximity.proximity!,
          proximity.depthTimestamp,
        ),
      );
    }
    track.proximitySamples.removeWhere(
      (s) => timestamp.difference(s.time) > config.proximityWindow,
    );
  }

  TrendEstimate _trend(
    List<_Sample> samples,
    DateTime now, {
    required int minSamples,
    required Duration minSpan,
    required double threshold,
  }) {
    if (samples.length < minSamples) {
      return TrendEstimate.none(
        TrendReason.insufficientSamples,
        samples.length,
      );
    }
    if (samples.last.time.difference(samples.first.time) < minSpan) {
      return TrendEstimate.none(TrendReason.insufficientSpan, samples.length);
    }
    final origin = samples.first.time;
    final xs = [
      for (final s in samples)
        s.time.difference(origin).inMicroseconds /
            Duration.microsecondsPerSecond,
    ];
    final meanX = xs.reduce((a, b) => a + b) / xs.length;
    final meanY =
        samples.map((s) => s.value).reduce((a, b) => a + b) / samples.length;
    var numerator = 0.0;
    var denominator = 0.0;
    for (var i = 0; i < samples.length; i++) {
      numerator += (xs[i] - meanX) * (samples[i].value - meanY);
      denominator += (xs[i] - meanX) * (xs[i] - meanX);
    }
    if (denominator <= 0) {
      return TrendEstimate.none(TrendReason.insufficientSpan, samples.length);
    }
    final slope = numerator / denominator;
    final direction = slope > threshold
        ? TrendDirection.approachingEstimate
        : slope < -threshold
        ? TrendDirection.recedingEstimate
        : TrendDirection.noReliableTrend;
    return TrendEstimate(
      direction: direction,
      reason: direction == TrendDirection.noReliableTrend
          ? TrendReason.belowThreshold
          : TrendReason.estimated,
      sampleCount: samples.length,
      ratePerSecond: slope,
    );
  }
}

double boxIou(Rect a, Rect b) {
  final intersection = a.intersect(b);
  if (intersection.width <= 0 || intersection.height <= 0) return 0;
  final overlap = intersection.width * intersection.height;
  final union = a.width * a.height + b.width * b.height - overlap;
  return union <= 0 ? 0 : overlap / union;
}

class _Track {
  _Track(this.id, this.label, this.firstSeen) : lastSeen = firstSeen;

  final int id;
  final String label;
  final DateTime firstSeen;
  Rect box = Rect.zero;
  DateTime lastSeen;
  int hits = 0;
  int missed = 0;
  bool confirmed = false;
  final List<_Sample> areaSamples = [];
  final List<_Sample> proximitySamples = [];
}

class _Sample {
  const _Sample(this.time, this.value, this.source);

  final DateTime time;
  final double value;
  final DateTime? source;
}
