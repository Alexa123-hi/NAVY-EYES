import 'dart:typed_data';

import '../../config/detection_class_filter.dart';
import '../../models/color_observation.dart';
import '../../models/depth_observation.dart';
import '../../models/detected_object.dart';
import '../../models/location_observation.dart';
import '../../models/navigation_observation.dart';
import '../../models/segmentation_observation.dart';
import '../detection/object_detection_service.dart' show yoloCocoLabels;
import 'fusion_schema.dart';
import 'fusion_timeline.dart';

class FusionNavigationContext {
  const FusionNavigationContext({
    required this.observation,
    required this.destinationConfigured,
    required this.routeAvailable,
    required this.navigationActive,
    required this.hasValidGeometry,
    required this.simulated,
    this.maximumAccuracyMeters = 40,
  });
  final NavigationObservation observation;
  final bool destinationConfigured;
  final bool routeAvailable;
  final bool navigationActive;
  final bool hasValidGeometry;
  final bool simulated;
  final double maximumAccuracyMeters;
}

class FusionSnapshot {
  const FusionSnapshot({
    required this.sessionId,
    required this.generation,
    required this.decisionUs,
    required this.timestampUtc,
    this.frameId,
    this.yolo = const FusionObservation(status: FusionStatus.notRun),
    this.depth = const FusionObservation(status: FusionStatus.notRun),
    this.segmentation = const FusionObservation(status: FusionStatus.notRun),
    this.gps = const FusionObservation(status: FusionStatus.notRun),
    this.navigation = const FusionObservation(status: FusionStatus.notRun),
  });
  final String sessionId;
  final int generation;
  final int decisionUs;
  final DateTime timestampUtc;
  final String? frameId;
  final FusionObservation<List<DetectedObject>> yolo;
  final FusionObservation<DepthObservation> depth;
  final FusionObservation<SegmentationObservation> segmentation;
  final FusionObservation<LocationObservation> gps;
  final FusionObservation<FusionNavigationContext> navigation;
}

class FusionVector {
  FusionVector({
    required List<double> features,
    required List<int> masks,
    required List<int> states,
    required List<Map<String, Object?>> metadata,
    Map<String, Object?>? reference,
    this.simulated = false,
  }) : features = List.unmodifiable(Float32List.fromList(features)),
       masks = List.unmodifiable(masks),
       states = List.unmodifiable(states),
       metadata = List.unmodifiable(metadata.map((e) => _freezeMap(e))),
       reference = reference == null ? null : _freezeMap(reference) {
    if (this.features.length != 133 ||
        this.masks.length != 133 ||
        this.states.length != 42 ||
        this.metadata.length != 6) {
      throw ArgumentError('Incompatible fusion dimensions');
    }
    for (var i = 0; i < 133; i++) {
      if (!this.features[i].isFinite ||
          this.features[i] < 0 ||
          this.features[i] > 1 ||
          (this.masks[i] != 0 && this.masks[i] != 1) ||
          (this.masks[i] == 0 && this.features[i] != 0)) {
        throw ArgumentError('Invalid feature/mask at $i');
      }
    }
    for (var c = 0; c < 6; c++) {
      final block = this.states.sublist(c * 7, c * 7 + 7);
      if (block.any((v) => v != 0 && v != 1) ||
          block.reduce((a, b) => a + b) != 1) {
        throw ArgumentError('Invalid status one-hot');
      }
    }
  }
  final List<double> features;
  final List<int> masks;
  final List<int> states;
  final List<Map<String, Object?>> metadata;
  final Map<String, Object?>? reference;
  final bool simulated;
  Float32List get concatenated => Float32List.fromList([
    ...features,
    ...masks.map((v) => v.toDouble()),
    ...states.map((v) => v.toDouble()),
  ]);
}

Map<String, Object?> _freezeMap(Map<String, Object?> value) => Map.unmodifiable(
  {for (final entry in value.entries) entry.key: _freeze(entry.value)},
);

Object? _freeze(Object? value) {
  if (value is Map<String, Object?>) return _freezeMap(value);
  if (value is List) return List<Object?>.unmodifiable(value.map(_freeze));
  return value;
}

class FusionFeatureExtractor {
  const FusionFeatureExtractor();

  FusionVector extract(FusionSnapshot snapshot) => _Extraction(snapshot).run();
}

class _Extraction {
  _Extraction(this.s);
  final FusionSnapshot s;
  final f = List<double>.filled(133, 0);
  final m = List<int>.filled(133, 0);
  final states = List<int>.filled(42, 0);
  final metadata = List<Map<String, Object?>>.generate(6, (_) => {});
  Map<String, Object?>? reference;

  void put(int i, num value) {
    if (!value.isFinite || value < 0) throw ArgumentError('Invalid feature $i');
    f[i] = value.toDouble().clamp(0, 1);
    m[i] = 1;
  }

  bool unit(double value) => value.isFinite && value >= 0 && value <= 1;

  void status(
    int c,
    FusionStatus status,
    FusionObservation<dynamic> observation, {
    String? reason,
  }) {
    states.fillRange(c * 7, c * 7 + 7, 0);
    states[c * 7 + status.index] = 1;
    metadata[c] = {
      'source': FusionSource.values[c].name,
      'status': fusionStatusNames[status.index],
      'reason_code': reason ?? observation.reason,
      'scheduler_skip_reason': observation.skipReason,
      'timing': observation.timing?.toJson(),
      'attempt_timing': observation.attemptTiming?.toJson(),
      'age_us':
          observation.timing?.evidenceUs == null ||
              observation.timing!.evidenceUs! < 0 ||
              observation.timing!.evidenceUs! > s.decisionUs
          ? null
          : s.decisionUs - observation.timing!.evidenceUs!,
    };
  }

  FusionStatus resolve(
    int c,
    FusionObservation<dynamic> o, {
    bool camera = false,
  }) {
    if (o.timing case final t?) {
      // GPS/navigation have their own lifecycle; never compare camera generation.
      if (!t.validAt(
        s.decisionUs,
        s.sessionId,
        camera ? s.generation : t.generation,
      )) {
        final result =
            o.status == FusionStatus.unavailable ||
                o.status == FusionStatus.error
            ? o.status
            : FusionStatus.invalid;
        status(c, result, o, reason: 'temporal_contract');
        return result;
      }
      final ageIndex = switch (c) {
        0 => 129,
        2 => 130,
        3 => 131,
        4 => 132,
        5 => 128,
        _ => -1,
      };
      if (t.evidenceUs != null && ageIndex >= 0) {
        put(ageIndex, (s.decisionUs - t.evidenceUs!) / fusionMaximumAgeUs[c]);
      }
    }
    var result = o.status;
    if (result == FusionStatus.okData || result == FusionStatus.okEmpty) {
      if (o.value == null || o.timing == null || o.timing!.evidenceUs == null) {
        result = FusionStatus.unavailable;
      } else if (s.decisionUs - o.timing!.evidenceUs! > fusionMaximumAgeUs[c]) {
        result = FusionStatus.stale;
      }
    }
    status(
      c,
      result,
      o,
      reason: o.timing != null && o.timing!.evidenceUs == null
          ? 'evidence_time_unknown'
          : null,
    );
    return result;
  }

  bool usable(FusionStatus v) =>
      v == FusionStatus.okData || v == FusionStatus.okEmpty;

  FusionVector run() {
    if (s.decisionUs < 0 || s.sessionId.isEmpty) {
      throw ArgumentError('Invalid snapshot');
    }
    yolo();
    depth();
    segmentation();
    navigation();
    return FusionVector(
      features: f,
      masks: m,
      states: states,
      metadata: metadata,
      reference: reference,
      simulated: s.navigation.value?.simulated ?? false,
    );
  }

  void yolo() {
    final o = s.yolo;
    final resolved = resolve(0, o, camera: true);
    if (!usable(resolved)) {
      status(1, resolved, o, reason: 'yolo_unusable');
      return;
    }
    final objects = o.value!;
    if (objects.length > 25 || objects.any((v) => !validObject(v))) {
      status(0, FusionStatus.invalid, o, reason: 'detection_contract');
      status(1, FusionStatus.invalid, o, reason: 'detection_contract');
      return;
    }
    final eligible = objects
        .where(
          (v) =>
              v.label != 'traffic light' &&
              DetectionClassFilter.allows(v.label),
        )
        .toList();
    final counts = List<int>.filled(9, 0);
    for (var i = 0; i < 45; i++) {
      put(i, 0);
    }
    for (final obj in eligible) {
      final group = groupOf(obj.label);
      final base = group * 5;
      counts[group]++;
      if (obj.confidence > f[base + 1]) put(base + 1, obj.confidence);
      final region = obj.centerX < 1 / 3
          ? 0
          : obj.centerX < 2 / 3
          ? 1
          : 2;
      if (obj.relativeArea > f[base + 2 + region]) {
        put(base + 2 + region, obj.relativeArea);
      }
    }
    for (var g = 0; g < 9; g++) {
      put(g * 5, counts[g] / 5);
    }
    status(0, eligible.isEmpty ? FusionStatus.okEmpty : FusionStatus.okData, o);
    metadata[0]['saturated_groups'] = [
      for (var g = 0; g < 9; g++)
        if (counts[g] > 5) g,
    ];
    if (eligible.isEmpty) {
      status(1, FusionStatus.notRun, o, reason: 'no_reference');
      return;
    }
    eligible.sort(compareObjects);
    final anchor = eligible.first;
    for (var g = 0; g < 9; g++) {
      put(45 + g, groupOf(anchor.label) == g ? 1 : 0);
    }
    put(54, anchor.centerX);
    put(55, anchor.centerY);
    put(56, anchor.boundingBox.width);
    put(57, anchor.boundingBox.height);
    put(58, anchor.confidence);
    reference = Map.unmodifiable({
      'coco_id': yoloCocoLabels.indexOf(anchor.label),
      'label': anchor.label,
      'detection_key':
          '${o.timing!.frameId}:${yoloCocoLabels.indexOf(anchor.label)}:'
          '${anchor.boundingBox.left},${anchor.boundingBox.top},'
          '${anchor.boundingBox.right},${anchor.boundingBox.bottom}',
    });
    color(anchor.colorObservation, o);
  }

  bool validObject(DetectedObject v) {
    final b = v.boundingBox;
    return yoloCocoLabels.contains(v.label) &&
        unit(v.confidence) &&
        [
          b.left,
          b.top,
          b.right,
          b.bottom,
          v.centerX,
          v.centerY,
          v.relativeArea,
        ].every(unit) &&
        b.width > 0 &&
        b.height > 0 &&
        (v.centerX - b.center.dx).abs() < 1e-6 &&
        (v.centerY - b.center.dy).abs() < 1e-6 &&
        (v.relativeArea - b.width * b.height).abs() < 1e-6;
  }

  int groupOf(String label) {
    for (var g = 0; g < fusionYoloGroups.length; g++) {
      if (fusionYoloGroups[g].contains(label)) return g;
    }
    return 8;
  }

  int compareObjects(DetectedObject a, DetectedObject b) {
    final comparisons = [
      b.relativeArea.compareTo(a.relativeArea),
      b.confidence.compareTo(a.confidence),
      yoloCocoLabels
          .indexOf(a.label)
          .compareTo(yoloCocoLabels.indexOf(b.label)),
      a.boundingBox.left.compareTo(b.boundingBox.left),
      a.boundingBox.top.compareTo(b.boundingBox.top),
      a.boundingBox.right.compareTo(b.boundingBox.right),
      a.boundingBox.bottom.compareTo(b.boundingBox.bottom),
    ];
    return comparisons.firstWhere((v) => v != 0, orElse: () => 0);
  }

  void color(ColorObservation? c, FusionObservation<dynamic> o) {
    if (c == null) {
      status(1, FusionStatus.unavailable, o, reason: 'unspecified');
      return;
    }
    if (c.unknownReason == ColorUnknownReason.invalidRegion ||
        ![
          c.confidence,
          c.dominantRatio,
          c.secondRatio,
          c.dominanceMargin,
          c.analyzedPixelRatio,
        ].every(unit) ||
        c.validPixelCount < 0 ||
        c.sampledPixelCount < c.validPixelCount ||
        (c.validPixelCount > 0 &&
            (c.dominantRatio - c.secondRatio - c.dominanceMargin).abs() >
                1e-6)) {
      status(1, FusionStatus.invalid, o, reason: 'color_contract');
      return;
    }
    for (var k = 0; k < 12; k++) {
      put(59 + k, c.color.index == k ? 1 : 0);
    }
    put(
      71,
      c.confidence,
    ); // Production result, including insufficient-pixel override.
    put(74, c.analyzedPixelRatio);
    if (c.validPixelCount > 0) {
      put(72, c.dominantRatio);
      put(73, c.dominanceMargin);
    }
    status(1, FusionStatus.okData, o);
  }

  void depth() {
    final o = s.depth;
    if (!usable(resolve(2, o, camera: true))) return;
    final d = o.value!;
    if (d.generation != s.generation ||
        d.width <= 0 ||
        d.height <= 0 ||
        ![
          d.minValue,
          d.maxValue,
          d.meanValue,
          d.robustLow,
          d.robustHigh,
        ].every((v) => v.isFinite) ||
        d.robustLow > d.robustHigh ||
        d.minValue > d.robustLow ||
        d.robustHigh > d.maxValue ||
        ![d.leftProximity, d.frontProximity, d.rightProximity].every(unit)) {
      status(2, FusionStatus.invalid, o, reason: 'depth_contract');
      return;
    }
    final contrast = d.robustHigh - d.robustLow > 1e-12;
    put(78, contrast ? 1 : 0);
    if (contrast) {
      put(75, d.leftProximity);
      put(76, d.frontProximity);
      put(77, d.rightProximity);
    }
    status(2, FusionStatus.okData, o);
  }

  void segmentation() {
    final o = s.segmentation;
    if (!usable(resolve(3, o, camera: true))) return;
    final v = o.value!;
    final classes = v.classes;
    var valid =
        v.available && v.generation == s.generation && classes.length == 11;
    var coverage = 0.0;
    for (var k = 0; k < classes.length; k++) {
      final c = classes[k];
      coverage += c.coverage;
      valid =
          valid &&
          k < 11 &&
          c.classId == fusionSegmentationIds[k] &&
          [c.coverage, c.left, c.front, c.right].every(unit) &&
          ((c.left + c.front + c.right) - (c.present ? 1 : 0)).abs() < 1e-6;
    }
    if (!valid || coverage > 1 + 1e-6) {
      status(3, FusionStatus.invalid, o, reason: 'segmentation_contract');
      return;
    }
    for (var k = 0; k < 11; k++) {
      final c = classes[k];
      put(79 + k * 3, c.coverage * c.left);
      put(80 + k * 3, c.coverage * c.front);
      put(81 + k * 3, c.coverage * c.right);
    }
    status(3, coverage == 0 ? FusionStatus.okEmpty : FusionStatus.okData, o);
  }

  void navigation() {
    final gs = resolve(4, s.gps);
    final ns = resolve(5, s.navigation);
    final gps = s.gps.value;
    final nav = s.navigation.value;
    final gpsKnown =
        s.gps.status != FusionStatus.notRun && gs != FusionStatus.invalid;
    final gpsUsable =
        usable(gs) &&
        gps?.available == true &&
        gps?.isStale == false &&
        gps!.accuracyMeters! <= (nav?.maximumAccuracyMeters ?? 40);
    if (gpsKnown) put(112, gpsUsable ? 1 : 0);
    if (usable(gs) && gps?.available == true) {
      put(113, gps!.accuracyMeters! / 100);
      if (gpsUsable && gps.speedMetersPerSecond != null) {
        put(114, gps.speedMetersPerSecond! / 5);
      }
    }
    if (nav == null ||
        ns == FusionStatus.invalid ||
        s.navigation.status == FusionStatus.notRun) {
      return;
    }
    // Flags describe observed state, even if progress is stale/unavailable.
    put(115, nav.destinationConfigured ? 1 : 0);
    put(116, nav.routeAvailable ? 1 : 0);
    put(117, nav.navigationActive ? 1 : 0);
    final n = nav.observation;
    if (!usable(ns) ||
        !nav.routeAvailable ||
        !nav.hasValidGeometry ||
        nav.simulated ||
        !gpsUsable ||
        (n.state != NavigationServiceState.routeReady &&
            n.state != NavigationServiceState.navigating)) {
      return;
    }
    final values = [
      n.distanceRemainingMeters,
      n.durationRemaining?.inMilliseconds.toDouble(),
      n.nextManeuverDistanceMeters,
      n.routeDeviationMeters,
    ];
    const scales = [10000, 7200000, 500, 100];
    for (var k = 0; k < 4; k++) {
      final value = values[k];
      if (value != null && value.isFinite && value >= 0) {
        put(118 + k, value / scales[k]);
      }
    }
    if (gps.headingDegrees != null &&
        n.relativeDirection != RelativeDirection.unknown &&
        m[120] == 1) {
      for (var k = 0; k < 6; k++) {
        put(122 + k, n.relativeDirection.index == k + 1 ? 1 : 0);
      }
    }
  }
}
