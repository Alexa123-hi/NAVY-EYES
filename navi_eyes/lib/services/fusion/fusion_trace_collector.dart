import 'dart:async';
import 'dart:typed_data';

import '../../models/depth_observation.dart';
import '../../models/detected_object.dart';
import '../../models/location_observation.dart';
import '../../models/navigation_observation.dart';
import '../../models/segmentation_observation.dart';
import '../depth/depth_analysis_service.dart';
import '../segmentation/segmentation_analysis_service.dart';
import '../navigation/navigation_coordinator.dart';
import 'fusion_feature_extractor.dart';
import 'fusion_timeline.dart';

/// Bounded, memory-only latest observations. No timer, GPS subscription, disk
/// writer or recorder is created. Inject the same collector into both screens
/// in a future explicitly authorized research session.
class FusionTraceCollector {
  FusionTraceCollector({
    required String sessionId,
    FusionClock? clock,
    this.allowReceiptEstimate = true,
  }) : timeline = FusionTimeline(sessionId: sessionId, clock: clock);
  final FusionTimeline timeline;
  final bool allowReceiptEstimate;
  int generation = 0;
  int _epoch = 0;
  bool cameraActive = false;
  void Function()? _refreshNavigation;
  bool accepts(FusionFrame frame) =>
      cameraActive &&
      frame.generation == generation &&
      frame.epoch == _epoch &&
      frame.sessionId == timeline.sessionId;
  FusionFrame? latestFrame;
  FusionObservation<List<DetectedObject>> yolo = const FusionObservation(
    status: FusionStatus.notRun,
  );
  FusionObservation<DepthObservation> depth = const FusionObservation(
    status: FusionStatus.notRun,
  );
  FusionObservation<SegmentationObservation> segmentation =
      const FusionObservation(status: FusionStatus.notRun);
  FusionObservation<LocationObservation> gps = const FusionObservation(
    status: FusionStatus.notRun,
  );
  FusionObservation<FusionNavigationContext> navigation =
      const FusionObservation(status: FusionStatus.notRun);

  void startCamera(int value) {
    _epoch++;
    cameraActive = true;
    generation = value;
    latestFrame = null;
    yolo = const FusionObservation(status: FusionStatus.notRun);
    depth = const FusionObservation(status: FusionStatus.notRun);
    segmentation = const FusionObservation(status: FusionStatus.notRun);
  }

  void suspendCamera() {
    cameraActive = false;
    yolo = FusionObservation(
      status: FusionStatus.unavailable,
      timing: yolo.timing,
      reason: 'inactive',
    );
    depth = FusionObservation(
      status: FusionStatus.unavailable,
      timing: depth.timing,
      reason: 'inactive',
    );
    segmentation = FusionObservation(
      status: FusionStatus.unavailable,
      timing: segmentation.timing,
      reason: 'inactive',
    );
  }

  FusionFrame acceptFrame() {
    if (!cameraActive) throw StateError('Camera trace inactive');
    return latestFrame = timeline.acceptFrame(generation, epoch: _epoch);
  }

  void detectionResult(
    FusionFrame frame,
    int startedUs,
    DetectionResult result,
  ) {
    if (!accepts(frame)) return;
    yolo = FusionObservation(
      status: FusionStatus.okData,
      value: List.unmodifiable(result.objects),
      timing: timeline.finishFrame(
        frame,
        startedUs,
        allowReceiptEstimate: allowReceiptEstimate,
      ),
    );
  }

  void detectionSkipped(String reason) {
    yolo = yolo.skipped(reason);
  }

  void detectionError(FusionFrame frame, int startedUs) {
    if (!accepts(frame)) return;
    yolo = FusionObservation(
      status: FusionStatus.error,
      timing: yolo.timing,
      reason: 'inference_failure',
      attemptTiming: timeline.finishFrame(
        frame,
        startedUs,
        allowReceiptEstimate: allowReceiptEstimate,
      ),
    );
  }

  void detectionUnavailable(String reason) {
    yolo = FusionObservation(
      status: FusionStatus.unavailable,
      timing: yolo.timing,
      reason: reason,
    );
  }

  /// Snapshot only at current time. Historical queries require a replay store,
  /// deliberately absent here. Results that complete later cannot leak into it.
  FusionSnapshot snapshot() {
    _refreshNavigation?.call();
    return FusionSnapshot(
      sessionId: timeline.sessionId,
      generation: generation,
      decisionUs: timeline.clock.nowUs,
      timestampUtc: timeline.clock.utcNow,
      frameId: latestFrame?.id,
      yolo: yolo,
      depth: depth,
      segmentation: segmentation,
      gps: gps,
      navigation: navigation,
    );
  }

  /// Reads the existing coordinator via one listener; never starts location or
  /// navigation. Caller owns detach. Raw location is kept in memory only.
  void Function() attachNavigation(NavigationCoordinator coordinator) {
    if (_refreshNavigation != null) {
      throw StateError('Navigation observer already attached');
    }
    LocationObservation? lastLocation;
    NavigationObservation? lastNavigation;
    DateTime? lastWall;
    int? lastMono;
    FusionTiming timing(DateTime timestamp) {
      final now = timeline.clock.nowUs;
      final wall = timeline.clock.utcNow;
      final age = wall.difference(timestamp.toUtc()).inMicroseconds;
      final jumped =
          lastWall != null &&
          ((wall.difference(lastWall!).inMicroseconds) - (now - lastMono!))
                  .abs() >
              1000000;
      lastWall = wall;
      lastMono = now;
      return FusionTiming(
        sessionId: timeline.sessionId,
        generation: 0,
        startedUs: now,
        completedUs: now,
        availableUs: now,
        evidenceUs: jumped || age < 0 || age > now ? null : now - age,
        providerTimestampUtc: timestamp,
        timeBasis: jumped
            ? 'clock_discontinuity'
            : age < 0
            ? 'provider_future'
            : age > now
            ? 'outside_session'
            : 'provider_wall_mapped',
      );
    }

    void update() {
      final location = coordinator.location;
      final newFix = location != null && !identical(location, lastLocation);
      final newState = !identical(coordinator.observation, lastNavigation);
      if (newFix) {
        lastLocation = location;
        final stamp = timing(location.timestamp);
        gps = FusionObservation(
          status: stamp.evidenceUs == null
              ? FusionStatus.invalid
              : location.available
              ? FusionStatus.okData
              : FusionStatus.unavailable,
          value: location,
          timing: stamp,
          reason: location.available ? null : 'no_fix',
        );
      }
      final state = coordinator.observation.state;
      final access = coordinator.locationAccessStatus;
      if (state == NavigationServiceState.permissionDenied ||
          state == NavigationServiceState.locationServicesDisabled) {
        gps = FusionObservation(
          status: FusionStatus.unavailable,
          value: location,
          timing: gps.timing,
          reason: access?.name ?? 'access_unavailable',
        );
      } else if (newState &&
          !newFix &&
          (state == NavigationServiceState.locationUnavailable ||
              state == NavigationServiceState.error)) {
        // State does not expose whether this was timeout, stale or accuracy.
        // Do not guess ERROR from a free-text message.
        gps = FusionObservation(
          status: FusionStatus.unavailable,
          value: location,
          timing: gps.timing,
          reason: 'unspecified',
        );
      }
      final obs = coordinator.observation;
      final stamp = identical(obs, lastNavigation)
          ? navigation.timing!
          : timing(obs.timestamp);
      lastNavigation = obs;
      navigation = FusionObservation(
        status: stamp.evidenceUs == null
            ? FusionStatus.invalid
            : state == NavigationServiceState.error
            ? FusionStatus.error
            : FusionStatus.okData,
        timing: stamp,
        value: FusionNavigationContext(
          observation: obs,
          destinationConfigured: coordinator.destination != null,
          routeAvailable: coordinator.route != null,
          hasValidGeometry: coordinator.route?.hasValidGeometry ?? false,
          navigationActive: coordinator.isNavigating,
          simulated: coordinator.usesSimulatedRoutes,
          maximumAccuracyMeters: coordinator.maximumAccuracyMeters,
        ),
      );
    }

    _refreshNavigation = update;
    coordinator.addListener(update);
    update();
    return () {
      coordinator.removeListener(update);
      if (identical(_refreshNavigation, update)) _refreshNavigation = null;
      gps = FusionObservation(
        status: FusionStatus.unavailable,
        timing: gps.timing,
        reason: 'observer_detached',
      );
      navigation = FusionObservation(
        status: FusionStatus.unavailable,
        timing: navigation.timing,
        reason: 'observer_detached',
      );
    };
  }
}

/// Metadata decorators leave every model, threshold and scheduler unchanged.
class TracedDepthAnalyzer implements DepthAnalyzer {
  TracedDepthAnalyzer(this.delegate, this.trace);
  final DepthAnalyzer delegate;
  final FusionTraceCollector trace;
  FusionFrame? nextFrame;
  @override
  Future<void> initialize() async {
    final epoch = trace._epoch;
    try {
      await delegate.initialize();
    } catch (_) {
      if (trace.cameraActive && epoch == trace._epoch) {
        trace.depth = const FusionObservation(
          status: FusionStatus.unavailable,
          reason: 'initialization_failed',
        );
      }
      rethrow;
    }
  }

  @override
  Future<DepthObservation> analyze({
    required Uint8List orientedRgb,
    required int width,
    required int height,
    required int generation,
    Duration schedulerWaitTime = Duration.zero,
    Duration rgbCopyTime = Duration.zero,
  }) async {
    final frame = nextFrame;
    final start = trace.timeline.clock.nowUs;
    try {
      final value = await delegate.analyze(
        orientedRgb: orientedRgb,
        width: width,
        height: height,
        generation: generation,
        schedulerWaitTime: schedulerWaitTime,
        rgbCopyTime: rgbCopyTime,
      );
      if (frame != null && trace.accepts(frame)) {
        trace.depth = FusionObservation(
          status: FusionStatus.okData,
          value: value,
          timing: trace.timeline.finishFrame(
            frame,
            start,
            allowReceiptEstimate: trace.allowReceiptEstimate,
          ),
        );
      }
      return value;
    } catch (error) {
      if (frame != null && trace.accepts(frame)) {
        trace.depth = FusionObservation(
          status: FusionStatus.error,
          timing: trace.depth.timing,
          reason: error is TimeoutException ? 'timeout' : 'analysis_failure',
          attemptTiming: trace.timeline.finishFrame(
            frame,
            start,
            allowReceiptEstimate: trace.allowReceiptEstimate,
          ),
        );
      }
      rethrow;
    }
  }

  @override
  Future<void> suspend() => delegate.suspend();
  @override
  Future<void> dispose() => delegate.dispose();
}

class TracedSegmentationAnalyzer implements SegmentationAnalyzer {
  TracedSegmentationAnalyzer(this.delegate, this.trace);
  final SegmentationAnalyzer delegate;
  final FusionTraceCollector trace;
  FusionFrame? nextFrame;
  @override
  Future<void> initialize() async {
    final epoch = trace._epoch;
    try {
      await delegate.initialize();
    } catch (_) {
      if (trace.cameraActive && epoch == trace._epoch) {
        trace.segmentation = const FusionObservation(
          status: FusionStatus.unavailable,
          reason: 'initialization_failed',
        );
      }
      rethrow;
    }
  }

  @override
  Future<SegmentationObservation> analyze({
    required Uint8List orientedRgb,
    required int width,
    required int height,
    required int generation,
    Duration rgbCopyTime = Duration.zero,
  }) async {
    final frame = nextFrame;
    final start = trace.timeline.clock.nowUs;
    try {
      final value = await delegate.analyze(
        orientedRgb: orientedRgb,
        width: width,
        height: height,
        generation: generation,
        rgbCopyTime: rgbCopyTime,
      );
      if (frame != null && trace.accepts(frame)) {
        trace.segmentation = FusionObservation(
          status: FusionStatus.okData,
          value: value,
          timing: trace.timeline.finishFrame(
            frame,
            start,
            allowReceiptEstimate: trace.allowReceiptEstimate,
          ),
        );
      }
      return value;
    } catch (error) {
      if (frame != null && trace.accepts(frame)) {
        trace.segmentation = FusionObservation(
          status: FusionStatus.error,
          timing: trace.segmentation.timing,
          reason: error is TimeoutException ? 'timeout' : 'analysis_failure',
          attemptTiming: trace.timeline.finishFrame(
            frame,
            start,
            allowReceiptEstimate: trace.allowReceiptEstimate,
          ),
        );
      }
      rethrow;
    }
  }

  @override
  Future<void> suspend() => delegate.suspend();
  @override
  Future<void> dispose() => delegate.dispose();
}
