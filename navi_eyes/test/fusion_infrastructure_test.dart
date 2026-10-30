import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/models/color_observation.dart';
import 'package:navi_eyes/models/depth_observation.dart';
import 'package:navi_eyes/models/detected_object.dart';
import 'package:navi_eyes/models/location_observation.dart';
import 'package:navi_eyes/models/navigation_observation.dart';
import 'package:navi_eyes/models/segmentation_observation.dart';
import 'package:navi_eyes/services/color/color_analyzer.dart';
import 'package:navi_eyes/services/depth/depth_analysis_service.dart';
import 'package:navi_eyes/services/fusion/feature_recorder.dart';
import 'package:navi_eyes/services/fusion/fusion_feature_extractor.dart';
import 'package:navi_eyes/services/fusion/fusion_record.dart';
import 'package:navi_eyes/services/fusion/fusion_schema.dart';
import 'package:navi_eyes/services/fusion/fusion_timeline.dart';
import 'package:navi_eyes/services/fusion/fusion_trace_collector.dart';
import 'package:navi_eyes/services/segmentation/segmentation_analysis_service.dart';
import 'package:navi_eyes/services/segmentation/segmentation_contract.dart';
import 'package:navi_eyes/services/location/location_service.dart';
import 'package:navi_eyes/services/navigation/navigation_coordinator.dart';

// Deterministic unit fixtures only. No capture files or dataset are generated.
final utc = DateTime.utc(2026, 10, 16);
FusionTiming timing({
  int evidence = 1000000,
  int generation = 2,
  String session = 'session',
  int available = 1100000,
}) => FusionTiming(
  sessionId: session,
  generation: generation,
  frameId: 'session:$generation:1',
  captureUs: evidence,
  evidenceUs: evidence,
  receivedUs: evidence,
  startedUs: evidence,
  completedUs: available,
  availableUs: available,
  timeBasis: 'sensor_capture',
);

DetectedObject object(
  String label, {
  Rect box = const Rect.fromLTWH(.1, .2, .2, .3),
  double confidence = .8,
  ColorObservation? color,
}) => DetectedObject(
  label: label,
  confidence: confidence,
  boundingBox: box,
  centerX: box.center.dx,
  centerY: box.center.dy,
  relativeArea: box.width * box.height,
  horizontalPosition: HorizontalPosition.left,
  timestamp: utc,
  colorObservation: color,
);

DepthObservation depthValue({double low = 1, double high = 5}) =>
    DepthObservation(
      timestamp: utc,
      generation: 2,
      width: 686,
      height: 518,
      minValue: low,
      maxValue: high,
      meanValue: (low + high) / 2,
      robustLow: low,
      robustHigh: high,
      leftProximity: .2,
      frontProximity: .7,
      rightProximity: .4,
      preprocessTime: Duration.zero,
      inferenceTime: Duration.zero,
      summaryTime: Duration.zero,
      totalTime: Duration.zero,
    );

SegmentationObservation segValue({bool empty = false}) =>
    SegmentationObservation(
      timestamp: utc,
      generation: 2,
      width: 128,
      height: 128,
      available: true,
      classes: [
        for (final entry in segmentationKeepClasses.entries)
          SegmentationClassObservation(
            classId: entry.key,
            name: entry.value,
            coverage: empty ? 0 : .03,
            left: empty ? 0 : .2,
            front: empty ? 0 : .5,
            right: empty ? 0 : .3,
          ),
      ],
      preprocessTime: Duration.zero,
      inferenceTime: Duration.zero,
      argmaxSummaryTime: Duration.zero,
      totalTime: Duration.zero,
    );

LocationObservation gpsValue({
  double accuracy = 5,
  double? speed = 0,
  double? heading = 90,
}) => LocationObservation(
  latitude: 0,
  longitude: 0,
  accuracyMeters: accuracy,
  speedMetersPerSecond: speed,
  headingDegrees: heading,
  timestamp: utc,
  available: true,
  isStale: false,
);

FusionNavigationContext navValue({
  bool geometry = true,
  bool simulated = false,
  RelativeDirection direction = RelativeDirection.behind,
  NavigationServiceState state = NavigationServiceState.navigating,
}) => FusionNavigationContext(
  observation: NavigationObservation(
    gpsAvailable: true,
    gpsAccuracyMeters: 5,
    destinationConfigured: true,
    routeAvailable: true,
    distanceRemainingMeters: 2500,
    durationRemaining: const Duration(minutes: 30),
    nextManeuver: 'test',
    nextManeuverDistanceMeters: 50,
    relativeDirection: direction,
    routeDeviationMeters: 10,
    timestamp: utc,
    state: state,
  ),
  destinationConfigured: true,
  routeAvailable: true,
  navigationActive: true,
  hasValidGeometry: geometry,
  simulated: simulated,
);

FusionSnapshot snapshot({
  int now = 1200000,
  FusionObservation<List<DetectedObject>>? yolo,
  FusionObservation<DepthObservation>? depth,
  FusionObservation<SegmentationObservation>? segmentation,
  FusionObservation<LocationObservation>? gps,
  FusionObservation<FusionNavigationContext>? navigation,
}) => FusionSnapshot(
  sessionId: 'session',
  generation: 2,
  decisionUs: now,
  timestampUtc: utc,
  frameId: 'session:2:1',
  yolo: yolo ?? const FusionObservation(status: FusionStatus.notRun),
  depth: depth ?? const FusionObservation(status: FusionStatus.notRun),
  segmentation:
      segmentation ?? const FusionObservation(status: FusionStatus.notRun),
  gps: gps ?? const FusionObservation(status: FusionStatus.notRun),
  navigation:
      navigation ?? const FusionObservation(status: FusionStatus.notRun),
);

FusionObservation<T> ok<T>(T value, {FusionTiming? stamp}) => FusionObservation(
  status: FusionStatus.okData,
  value: value,
  timing: stamp ?? timing(),
);
FusionVector extract(FusionSnapshot s) =>
    const FusionFeatureExtractor().extract(s);
int sourceStatus(FusionVector v, int c) =>
    v.states.sublist(c * 7, c * 7 + 7).indexOf(1);

FusionRecord record({
  String scenario = 'scenario',
  FusionVector? vector,
  String id = 'record',
}) => FusionRecord(
  recordId: id,
  scenarioId: scenario,
  sessionId: 'session',
  leakageGroupId: 'group',
  timestampUtc: utc,
  decisionUs: 1200000,
  frameId: 'session:2:1',
  vector: vector ?? extract(snapshot()),
  modelVersions: const {
    'yolo': 'test-only',
    'color': 'test-only',
    'depth': 'test-only',
    'segmentation': 'test-only',
    'navigation': 'test-only',
  },
  collectionProtocolVersion: 'test-only',
  extractorSha256: 'e' * 64,
);

void main() {
  test(
    'navigation observer reuses GPS and never starts a second stream',
    () async {
      var us = 1000000;
      final platform = _LocationPlatform();
      final coordinator = NavigationCoordinator(
        locationService: LocationService(platform: platform, now: () => utc),
        now: () => utc,
      );
      final trace = FusionTraceCollector(
        sessionId: 'session',
        clock: FusionClock(monotonicUs: () => us, utcNow: () => utc),
      );
      final detach = trace.attachNavigation(coordinator);
      expect(platform.streamCalls, 0);
      await coordinator.refreshLocation();
      final v = extract(trace.snapshot());
      expect(v.features[112], 1);
      expect(v.masks[114], 1);
      expect(platform.streamCalls, 0);
      expect(platform.positionCalls, 1);
      us += 16000000;
      expect(extract(trace.snapshot()).features[112], 0);
      expect(platform.positionCalls, 1);
      detach();
      expect(trace.navigation.status, FusionStatus.unavailable);
      coordinator.dispose();
    },
  );

  test('GPS future timestamp remains INVALID rather than zero age', () async {
    final platform = _LocationPlatform(future: true);
    final coordinator = NavigationCoordinator(
      locationService: LocationService(platform: platform, now: () => utc),
      now: () => utc,
    );
    final trace = FusionTraceCollector(
      sessionId: 'session',
      clock: FusionClock(monotonicUs: () => 1000000, utcNow: () => utc),
    );
    final detach = trace.attachNavigation(coordinator);
    await coordinator.refreshLocation();
    final v = extract(trace.snapshot());
    expect(sourceStatus(v, 4), FusionStatus.invalid.index);
    expect(v.masks[132], 0);
    expect(v.masks[113], 0);
    detach();
    coordinator.dispose();
  });

  test(
    'collector retains measured poor GPS accuracy across repeated snapshots',
    () async {
      final platform = _LocationPlatform(accuracy: 80);
      final coordinator = NavigationCoordinator(
        locationService: LocationService(platform: platform, now: () => utc),
        now: () => utc,
      );
      final trace = FusionTraceCollector(
        sessionId: 'session',
        clock: FusionClock(monotonicUs: () => 1000000, utcNow: () => utc),
      );
      final detach = trace.attachNavigation(coordinator);
      await coordinator.refreshLocation();
      for (var i = 0; i < 2; i++) {
        final v = extract(trace.snapshot());
        expect(v.features[112], 0);
        expect(v.masks[112], 1);
        expect(v.features[113], closeTo(.8, 1e-6));
        expect(v.masks[113], 1);
      }
      detach();
      coordinator.dispose();
    },
  );

  test(
    'default receipt estimate is explicit; strict option masks unknown capture',
    () async {
      var us = 100;
      for (final estimated in [true, false]) {
        final trace = FusionTraceCollector(
          sessionId: 'session',
          allowReceiptEstimate: estimated,
          clock: FusionClock(monotonicUs: () => us, utcNow: () => utc),
        )..startCamera(2);
        final frame = trace.acceptFrame();
        final analyzer = TracedDepthAnalyzer(_Depth(), trace)
          ..nextFrame = frame;
        final future = analyzer.analyze(
          orientedRgb: Uint8List(3),
          width: 1,
          height: 1,
          generation: 2,
        );
        us += 100;
        await future;
        final v = extract(trace.snapshot());
        expect(trace.depth.timing!.captureUs, isNull);
        expect(v.masks[75], estimated ? 1 : 0);
        expect(
          trace.depth.timing!.timeBasis,
          estimated ? 'callback_receipt_estimate' : 'capture_unknown',
        );
      }
    },
  );

  test(
    'suspension and repeated numeric generation cannot revive an old frame',
    () async {
      final trace = FusionTraceCollector(sessionId: 'session')..startCamera(2);
      final analyzer = TracedDepthAnalyzer(_Depth(), trace)
        ..nextFrame = trace.acceptFrame();
      final pending = analyzer.analyze(
        orientedRgb: Uint8List(3),
        width: 1,
        height: 1,
        generation: 2,
      );
      trace.suspendCamera();
      await pending;
      expect(trace.depth.status, FusionStatus.unavailable);
      trace.startCamera(2);
      final previous = analyzer.nextFrame;
      await analyzer.analyze(
        orientedRgb: Uint8List(3),
        width: 1,
        height: 1,
        generation: 2,
      );
      expect(trace.accepts(previous!), isFalse);
      expect(trace.depth.status, FusionStatus.notRun);
    },
  );

  test(
    'immutable metadata and privacy allowlist reject extra source fields',
    () {
      final v = extract(snapshot(yolo: ok([object('person')])));
      final time = v.metadata[0]['timing'] as Map;
      expect(() => time['latitude'] = 1, throwsUnsupportedError);
      final metadata = v.metadata
          .map((e) => Map<String, Object?>.from(e))
          .toList();
      metadata[0]['image'] = 'not allowed';
      expect(
        () => record(
          vector: FusionVector(
            features: v.features,
            masks: v.masks,
            states: v.states,
            metadata: metadata,
          ),
        ),
        throwsArgumentError,
      );
      final j = record(vector: v).toJson();
      expect(j['target_relevance'], isNull);
      expect(j['target_masks'], everyElement(0));
      expect(j.keys, isNot(contains('latitude')));
      expect(j.keys, isNot(contains('route')));
    },
  );

  test(
    'malformed dimensions, nonbinary masks/states and nonfinite features rejected',
    () {
      final v = extract(snapshot());
      for (final bad in [double.nan, double.infinity, -.1, 1.1]) {
        final f = v.features.toList()..[0] = bad;
        expect(
          () => FusionVector(
            features: f,
            masks: List.filled(133, 1),
            states: v.states,
            metadata: v.metadata,
          ),
          throwsArgumentError,
        );
      }
      expect(
        () => FusionVector(
          features: [],
          masks: v.masks,
          states: v.states,
          metadata: v.metadata,
        ),
        throwsArgumentError,
      );
      expect(
        () => FusionVector(
          features: v.features,
          masks: List.filled(133, 2),
          states: v.states,
          metadata: v.metadata,
        ),
        throwsArgumentError,
      );
      expect(
        () => FusionVector(
          features: v.features,
          masks: v.masks,
          states: List.filled(42, 0),
          metadata: v.metadata,
        ),
        throwsArgumentError,
      );
    },
  );

  test('manifest fixes all 133 names and indices', () {
    final manifest =
        jsonDecode(File('docs/FUSION_FEATURE_MANIFEST.json').readAsStringSync())
            as Map;
    final entries = manifest['features'] as List;
    expect(entries.length, 133);
    for (var i = 0; i < 133; i++) {
      expect(entries[i]['index'], i);
      expect(entries[i]['name'], fusionFeatureNames[i]);
    }
    expect(fusionFeatureNames.toSet().length, 133);
    expect(fusionFeatureNames[71], 'ref_color_confidence');
    expect(fusionFeatureNames[127], 'relative_behind');
    expect(fusionFeatureNames[132], 'gps_age_norm');
    expect(fusionSchemaId, 'navi_eyes_fusion');
    expect(fusionSchemaVersion, '2.0.0-draft1');
  });

  test('133 + 133 + 42 = 308; mask zero implies feature zero', () {
    final v = extract(snapshot());
    expect(v.features.length, 133);
    expect(v.masks.length, 133);
    expect(v.states.length, 42);
    expect(v.concatenated.length, 308);
    expect(v.features, everyElement(0));
    expect(v.masks, everyElement(0));
    for (var c = 0; c < 6; c++) {
      expect(sourceStatus(v, c), 0);
    }
    expect(v.concatenated[266], 1);
    expect(v.concatenated[301], 1);
    expect(() => v.features[0] = 1, throwsUnsupportedError);
  });

  test('YOLO groups have observed zeros and exact regional maxima', () {
    final v = extract(
      snapshot(
        yolo: ok([
          object('person'),
          object('car', box: const Rect.fromLTWH(.7, .1, .2, .2)),
          object('boat'),
        ]),
      ),
    );
    expect(v.features[0], closeTo(.2, 1e-6));
    expect(v.features[1], closeTo(.8, 1e-6));
    expect(v.features[2], closeTo(.06, 1e-6));
    expect(v.features[9], closeTo(.04, 1e-6));
    expect(v.features[40], closeTo(.2, 1e-6));
    expect(v.masks.take(45), everyElement(1));
    expect(v.features[45], 1);
    expect(v.features[54], closeTo(.2, 1e-6));
    expect(v.features[57], closeTo(.3, 1e-6));
  });

  test('each eligible semantic group maps to its five-index block', () {
    const labels = [
      'person',
      'truck',
      'bicycle',
      'dog',
      'bench',
      'backpack',
      'stop sign',
      'knife',
      'cup',
    ];
    for (var g = 0; g < 9; g++) {
      final v = extract(snapshot(yolo: ok([object(labels[g])])));
      expect(v.features[g * 5], closeTo(.2, 1e-6));
      expect(v.features[45 + g], 1);
    }
  });

  test('count saturates and records saturation outside model', () {
    final v = extract(
      snapshot(yolo: ok(List.generate(8, (_) => object('person')))),
    );
    expect(v.features[0], 1);
    expect(v.metadata[0]['saturated_groups'], [0]);
  });

  test(
    'empty success is not unavailable; excludes traffic light and IGNORE',
    () {
      for (final values in <List<DetectedObject>>[
        [],
        [object('traffic light'), object('airplane')],
      ]) {
        final v = extract(snapshot(yolo: ok(values)));
        expect(v.features.take(45), everyElement(0));
        expect(v.masks.take(45), everyElement(1));
        expect(v.masks.sublist(45, 75), everyElement(0));
        expect(sourceStatus(v, 0), 5);
        expect(v.metadata[1]['reason_code'], 'no_reference');
      }
    },
  );

  test('anchor is deterministic under permutation and geometry ties', () {
    final values = [object('car'), object('person')];
    final a = extract(snapshot(yolo: ok(values)));
    final b = extract(snapshot(yolo: ok(values.reversed.toList())));
    expect(a.features, b.features);
    expect(a.reference, b.reference);
    expect(a.reference!['label'], 'person');
  });

  test('F71 preserves insufficient-pixel production confidence exactly', () {
    final rgb = Uint8List.fromList(
      List.generate(16, (_) => [255, 0, 0]).expand((v) => v).toList(),
    );
    final color = const ColorAnalyzer().analyze(
      rgbBytes: rgb,
      imageWidth: 4,
      imageHeight: 4,
      region: const NormalizedColorRegion.full(),
    );
    expect(color.confidence, 0);
    expect(color.dominantRatio, 1);
    final v = extract(snapshot(yolo: ok([object('person', color: color)])));
    expect(v.features[70], 1);
    expect(v.features[71], color.confidence);
    expect(v.masks[71], 1);
    expect(v.masks[72], 1);
    expect(v.features[72], 1);
    expect(sourceStatus(v, 1), 6);
  });

  test('color null differs from valid unknown with zero pixels', () {
    final a = extract(snapshot(yolo: ok([object('person')])));
    expect(a.masks.sublist(59, 75), everyElement(0));
    expect(sourceStatus(a, 1), 1);
    const c = ColorObservation(
      color: DetectedColor.unknown,
      winner: null,
      secondColor: null,
      confidence: 0,
      dominantRatio: 0,
      secondRatio: 0,
      dominanceMargin: 0,
      analyzedPixelRatio: 0,
      validPixelCount: 0,
      sampledPixelCount: 0,
      topCategories: [],
      unknownReason: ColorUnknownReason.insufficientPixels,
    );
    final b = extract(snapshot(yolo: ok([object('person', color: c)])));
    expect(b.masks[70], 1);
    expect(b.features[70], 1);
    expect(b.masks[72], 0);
    expect(b.masks[73], 0);
    expect(b.masks[74], 1);
  });

  test('relative Depth and nondegenerate flag; no metric distance', () {
    final a = extract(snapshot(depth: ok(depthValue())));
    expect(
      a.features.sublist(75, 78),
      orderedEquals([.2, .7, .4].map((v) => Float32List.fromList([v]).first)),
    );
    expect(a.features[78], 1);
    expect(a.masks.sublist(75, 79), everyElement(1));
    final b = extract(snapshot(depth: ok(depthValue(low: 2, high: 2))));
    expect(b.features.sublist(75, 79), everyElement(0));
    expect(b.masks.sublist(75, 78), everyElement(0));
    expect(b.masks[78], 1);
    expect(sourceStatus(b, 2), 6);
  });

  test('all eleven SegFormer classes use coverage times distribution', () {
    final v = extract(snapshot(segmentation: ok(segValue())));
    for (var k = 0; k < 11; k++) {
      expect(v.features[79 + 3 * k], closeTo(.006, 1e-6));
      expect(v.features[80 + 3 * k], closeTo(.015, 1e-6));
      expect(v.features[81 + 3 * k], closeTo(.009, 1e-6));
    }
    final empty = extract(snapshot(segmentation: ok(segValue(empty: true))));
    expect(empty.masks.sublist(79, 112), everyElement(1));
    expect(sourceStatus(empty, 3), 5);
  });

  test('GPS/nav indices, stationary zero, behind distinct from straight', () {
    final v = extract(
      snapshot(gps: ok(gpsValue()), navigation: ok(navValue())),
    );
    expect(v.features.sublist(115, 118), [1, 1, 1]);
    expect(v.features[112], 1);
    expect(v.masks[114], 1);
    expect(v.features[114], 0);
    expect(v.features[118], .25);
    expect(v.features[119], .25);
    expect(v.features[120], closeTo(.1, 1e-6));
    expect(v.features[121], closeTo(.1, 1e-6));
    expect(v.features.sublist(122, 128), [0, 0, 0, 0, 0, 1]);
    expect(v.features[128], closeTo(.2 / 15, 1e-6));
  });

  test(
    'accuracy measurable above threshold; unavailable speed and heading masked',
    () {
      final v = extract(
        snapshot(
          gps: ok(gpsValue(accuracy: 80, speed: null, heading: null)),
          navigation: ok(navValue()),
        ),
      );
      expect(v.features[112], 0);
      expect(v.masks[112], 1);
      expect(v.masks[113], 1);
      expect(v.features[113], closeTo(.8, 1e-6));
      expect(v.masks[114], 0);
      expect(v.masks.sublist(118, 128), everyElement(0));
    },
  );

  test(
    'no geometry, unknown heading/direction or stopped state cannot imply progress',
    () {
      for (final n in [
        navValue(geometry: false),
        navValue(state: NavigationServiceState.stopped),
      ]) {
        final v = extract(snapshot(gps: ok(gpsValue()), navigation: ok(n)));
        expect(v.masks.sublist(118, 128), everyElement(0));
        expect(v.features[116], 1);
      }
      for (final heading in <double?>[null, 90]) {
        final v = extract(
          snapshot(
            gps: ok(gpsValue(heading: heading)),
            navigation: ok(navValue(direction: RelativeDirection.unknown)),
          ),
        );
        expect(v.masks.sublist(122, 128), everyElement(0));
      }
    },
  );

  test('Fake route rows rejected by capture record', () {
    expect(
      () => record(
        vector: extract(snapshot(navigation: ok(navValue(simulated: true)))),
      ),
      throwsArgumentError,
    );
  });

  for (final status in [
    FusionStatus.unavailable,
    FusionStatus.error,
    FusionStatus.stale,
  ]) {
    test('$status invalidates content, preserves diagnostic evidence age', () {
      final v = extract(
        snapshot(
          yolo: FusionObservation(
            status: status,
            value: [object('person')],
            timing: timing(),
          ),
        ),
      );
      expect(v.masks.take(75), everyElement(0));
      expect(v.masks[129], 1);
      expect(sourceStatus(v, 0), status.index);
    });
  }

  test(
    'age expiration calculated at decision; exact TTL boundary accepted',
    () {
      final live = extract(
        snapshot(now: 2500000, yolo: ok([object('person')])),
      );
      expect(live.masks[0], 1);
      final expired = extract(
        snapshot(now: 2500001, yolo: ok([object('person')])),
      );
      expect(sourceStatus(expired, 0), 3);
      expect(expired.masks[0], 0);
      expect(expired.features[129], 1);
      final staleGps = extract(
        snapshot(
          now: 17000000,
          gps: ok(gpsValue()),
          navigation: ok(navValue()),
        ),
      );
      expect(staleGps.features[112], 0);
      expect(staleGps.masks[113], 0);
    },
  );

  test(
    'other generation/session and results not yet available never become evidence',
    () {
      for (final stamp in [
        timing(generation: 1),
        timing(session: 'other'),
        timing(available: 1300000),
        timing(evidence: 1300000, available: 1400000),
      ]) {
        final v = extract(snapshot(yolo: ok([object('person')], stamp: stamp)));
        expect(sourceStatus(v, 0), 4);
        expect(v.masks[0], 0);
        expect(v.masks[129], 0);
      }
    },
  );

  test('NaN/Infinity, unknown label and degenerate bbox fail closed', () {
    for (final obj in [
      object('unknown'),
      object('person', confidence: double.nan),
      object('person', confidence: double.infinity),
      object('person', box: Rect.zero),
    ]) {
      final v = extract(snapshot(yolo: ok([obj])));
      expect(sourceStatus(v, 0), 4);
      expect(v.masks[0], 0);
      expect(
        v.concatenated.every((v) => v.isFinite && v >= 0 && v <= 1),
        isTrue,
      );
    }
  });

  test(
    'frame sequence reproducible, unique across generation; no invented capture',
    () {
      var us = 100;
      final clock = FusionClock(monotonicUs: () => us, utcNow: () => utc);
      final a = FusionTimeline(sessionId: 'session', clock: clock);
      final b = FusionTimeline(sessionId: 'session', clock: clock);
      final frame = a.acceptFrame(2);
      expect(frame.id, b.acceptFrame(2).id);
      expect(frame.id, 'session:2:1');
      expect(a.acceptFrame(3).id, 'session:3:2');
      us = 200;
      final complete = a.finishFrame(frame, 150);
      expect(complete.captureUs, isNull);
      expect(complete.evidenceUs, isNull);
      expect(complete.receivedUs, 100);
      expect(complete.startedUs, 150);
      expect(complete.completedUs, 200);
      expect(
        a.finishFrame(frame, 150, allowReceiptEstimate: true).timeBasis,
        'callback_receipt_estimate',
      );
      expect(() => a.acceptFrame(3, captureUs: 201), throwsArgumentError);
    },
  );

  test(
    'causal snapshot immutable when asynchronous completion arrives later',
    () async {
      var us = 100;
      final trace = FusionTraceCollector(
        sessionId: 'session',
        allowReceiptEstimate: true,
        clock: FusionClock(monotonicUs: () => us, utcNow: () => utc),
      )..startCamera(2);
      final depth = TracedDepthAnalyzer(_Depth(), trace);
      final frame = trace.acceptFrame();
      depth.nextFrame = frame;
      final future = depth.analyze(
        orientedRgb: Uint8List(3),
        width: 1,
        height: 1,
        generation: 2,
      );
      final before = trace.snapshot();
      expect(before.depth.status, FusionStatus.notRun);
      us = 200;
      await future;
      expect(trace.depth.timing!.frameId, frame.id);
      expect(trace.depth.timing!.completedUs, 200);
      expect(before.depth.status, FusionStatus.notRun);
      expect(trace.snapshot().depth.status, FusionStatus.okData);
      trace.depth = trace.depth.skipped('busy');
      expect(trace.depth.status, FusionStatus.okData);
      expect(trace.depth.skipReason, 'busy');
    },
  );

  test(
    'Depth and segmentation share frame id without waiting for each other',
    () async {
      var us = 100;
      final trace = FusionTraceCollector(
        sessionId: 'session',
        allowReceiptEstimate: true,
        clock: FusionClock(monotonicUs: () => us, utcNow: () => utc),
      )..startCamera(2);
      final frame = trace.acceptFrame();
      final d = TracedDepthAnalyzer(_Depth(), trace)..nextFrame = frame;
      final seg = TracedSegmentationAnalyzer(_Seg(), trace)..nextFrame = frame;
      final first = d.analyze(
        orientedRgb: Uint8List(3),
        width: 1,
        height: 1,
        generation: 2,
      );
      final second = seg.analyze(
        orientedRgb: Uint8List(3),
        width: 1,
        height: 1,
        generation: 2,
      );
      us = 300;
      await Future.wait([first, second]);
      expect(trace.depth.timing!.frameId, trace.segmentation.timing!.frameId);
      trace.startCamera(3);
      expect(trace.depth.value, isNull);
      expect(trace.segmentation.value, isNull);
    },
  );

  test('explicit timeout is ERROR; late generation result ignored', () async {
    final trace = FusionTraceCollector(sessionId: 'session')..startCamera(2);
    final d = TracedDepthAnalyzer(
      _Depth(error: TimeoutException('test')),
      trace,
    )..nextFrame = trace.acceptFrame();
    await expectLater(
      d.analyze(orientedRgb: Uint8List(3), width: 1, height: 1, generation: 2),
      throwsA(isA<TimeoutException>()),
    );
    expect(trace.depth.status, FusionStatus.error);
    expect(trace.depth.reason, 'timeout');
    final late = TracedDepthAnalyzer(_Depth(), trace)
      ..nextFrame = trace.acceptFrame();
    final future = late.analyze(
      orientedRgb: Uint8List(3),
      width: 1,
      height: 1,
      generation: 2,
    );
    trace.startCamera(3);
    await future;
    expect(trace.depth.status, FusionStatus.notRun);
  });

  test(
    'capture JSONL roundtrip and explicit incompatible schema rejection',
    () {
      final r = record();
      final line = r.toJsonLine();
      expect('\n'.allMatches(line).length, 1);
      final parsed = FusionRecord.fromJsonLine(line);
      expect(parsed.toJson(), r.toJson());
      expect(parsed.scenarioId, 'scenario');
      final json = r.toJson();
      json['schema_version'] = '3';
      expect(
        () => FusionRecord.fromJsonLine(jsonEncode(json)),
        throwsFormatException,
      );
      json['schema_version'] = fusionSchemaVersion;
      json['feature_manifest_hash'] = 'wrong';
      expect(
        () => FusionRecord.fromJsonLine(jsonEncode(json)),
        throwsFormatException,
      );
    },
  );

  test('missing scenario, mixed session and auto-labels rejected', () {
    expect(() => record(scenario: ''), throwsArgumentError);
    final j = record().toJson()..['target_relevance'] = [0, 0, 0];
    expect(
      () => FusionRecord.fromJsonLine(jsonEncode(j)),
      throwsFormatException,
    );
    final k = record().toJson()..['frame_id'] = 'another:2:1';
    expect(() => FusionRecord.fromJsonLine(jsonEncode(k)), throwsArgumentError);
  });

  test(
    'bounded recorder opt-in, external scenario and drop-newest backpressure',
    () async {
      final gate = Completer<void>();
      final recorder = FeatureRecorder(capacity: 2, writer: (_) => gate.future);
      expect(recorder.tryRecord(record()), isFalse);
      recorder.start(scenarioId: 'scenario');
      expect(recorder.tryRecord(record()), isTrue);
      expect(recorder.tryRecord(record(id: 'second')), isTrue);
      expect(recorder.tryRecord(record(id: 'third')), isFalse);
      expect(recorder.pending, 2);
      expect(recorder.dropped, 1);
      expect(
        () => recorder.tryRecord(record(scenario: 'other')),
        throwsArgumentError,
      );
      gate.complete();
      await recorder.stop();
      expect(recorder.written, 2);
      expect(recorder.pending, 0);
      await recorder.close();
      expect(() => recorder.start(scenarioId: 'scenario'), throwsStateError);
    },
  );

  test(
    'write error surfaced, disables recorder and bounds failed queue',
    () async {
      final recorder = FeatureRecorder(
        writer: (_) async => throw const FileSystemException('test'),
      );
      recorder.start(scenarioId: 'scenario');
      recorder.tryRecord(record());
      recorder.tryRecord(record(id: 'second'));
      await recorder.stop();
      expect(recorder.failed, 1);
      expect(recorder.dropped, 1);
      expect(recorder.lastError, isA<FileSystemException>());
      expect(recorder.enabled, isFalse);
    },
  );

  test(
    'file writer performs JSONL off-isolate and refuses overwrite',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'navi-fusion-unit-',
      );
      final path = '${directory.path}/unit.jsonl';
      try {
        final writer = await FusionJsonlFileWriter.open(path);
        final recorder = FeatureRecorder(writer: writer.write)
          ..start(scenarioId: 'scenario');
        recorder.tryRecord(record());
        await recorder.stop();
        await writer.close();
        final lines = await File(path).readAsLines();
        expect(lines.length, 1);
        expect(FusionRecord.fromJsonLine(lines.single).recordId, 'record');
        await expectLater(
          FusionJsonlFileWriter.open(path),
          throwsA(isA<FileSystemException>()),
        );
        expect((await File(path).readAsLines()).length, 1);
      } finally {
        await File(path).delete();
        await directory.delete();
      }
    },
  );
}

class _Depth implements DepthAnalyzer {
  _Depth({this.error});
  final Object? error;
  @override
  Future<void> initialize() async {}
  @override
  Future<void> suspend() async {}
  @override
  Future<void> dispose() async {}
  @override
  Future<DepthObservation> analyze({
    required Uint8List orientedRgb,
    required int width,
    required int height,
    required int generation,
    Duration schedulerWaitTime = Duration.zero,
    Duration rgbCopyTime = Duration.zero,
  }) async {
    await Future<void>.value();
    if (error != null) throw error!;
    return depthValue();
  }
}

class _Seg implements SegmentationAnalyzer {
  @override
  Future<void> initialize() async {}
  @override
  Future<void> suspend() async {}
  @override
  Future<void> dispose() async {}
  @override
  Future<SegmentationObservation> analyze({
    required Uint8List orientedRgb,
    required int width,
    required int height,
    required int generation,
    Duration rgbCopyTime = Duration.zero,
  }) async {
    await Future<void>.value();
    return segValue();
  }
}

class _LocationPlatform implements LocationPlatform {
  _LocationPlatform({this.future = false, this.accuracy = 5});
  final bool future;
  final double accuracy;
  int streamCalls = 0;
  int positionCalls = 0;
  @override
  Future<bool> isServiceEnabled() async => true;
  @override
  Future<AppLocationPermission> checkPermission() async =>
      AppLocationPermission.whileInUse;
  @override
  Future<AppLocationPermission> requestPermission() async =>
      AppLocationPermission.whileInUse;
  @override
  Future<RawLocation> currentPosition() async {
    positionCalls++;
    return RawLocation(
      latitude: 0,
      longitude: 0,
      accuracyMeters: accuracy,
      speedMetersPerSecond: 0,
      headingDegrees: 90,
      headingAccuracyDegrees: 10,
      timestamp: future ? utc.add(const Duration(seconds: 1)) : utc,
    );
  }

  @override
  Stream<RawLocation> positionStream() {
    streamCalls++;
    return const Stream.empty();
  }
}
