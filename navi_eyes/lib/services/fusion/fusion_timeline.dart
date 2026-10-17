import 'dart:math' as math;

enum FusionSource { yolo, color, depth, segmentation, gps, navigation }

// Order is part of schema v2. Scheduling omissions are metadata, not states.
enum FusionStatus {
  notRun,
  unavailable,
  error,
  stale,
  invalid,
  okEmpty,
  okData,
}

const fusionStatusNames = <String>[
  'NOT_RUN',
  'UNAVAILABLE',
  'ERROR',
  'STALE',
  'INVALID',
  'OK_EMPTY',
  'OK_DATA',
];

const fusionMaximumAgeUs = <int>[
  1500000,
  1500000,
  4000000,
  4000000,
  15000000,
  15000000,
];

/// One clock shared by all adapters in a research session. Wall time is only
/// for audit/provider timestamp conversion; elapsed times never mix stopwatches.
class FusionClock {
  FusionClock({int Function()? monotonicUs, DateTime Function()? utcNow})
    : _monotonicUs = monotonicUs ?? _stopwatchClock(),
      _utcNow = utcNow ?? DateTime.now;

  final int Function() _monotonicUs;
  final DateTime Function() _utcNow;
  int get nowUs => _monotonicUs();
  DateTime get utcNow => _utcNow().toUtc();

  static int Function() _stopwatchClock() {
    final watch = Stopwatch()..start();
    return () => watch.elapsedMicroseconds;
  }

  static String newSessionId() {
    final random = math.Random.secure();
    return List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }
}

class FusionFrame {
  const FusionFrame({
    required this.id,
    required this.sessionId,
    required this.generation,
    required this.receivedUs,
    required this.receivedUtc,
    this.captureUs,
    this.epoch = 0,
  });

  final String id;
  final String sessionId;
  final int generation;
  final int epoch;
  final int receivedUs;
  final DateTime receivedUtc;

  /// Actual sensor capture mapped to the session clock; null means unknown.
  final int? captureUs;
}

/// Immutable provenance. No RGB, coordinates, destination names or route data.
class FusionTiming {
  const FusionTiming({
    required this.sessionId,
    required this.generation,
    required this.startedUs,
    required this.completedUs,
    required this.availableUs,
    this.frameId,
    this.receivedUs,
    this.evidenceUs,
    this.captureUs,
    this.providerTimestampUtc,
    this.timeBasis = 'unknown',
  });

  final String sessionId;
  final int generation;
  final String? frameId;
  final int? receivedUs;
  final int? captureUs;
  final int? evidenceUs;
  final int startedUs;
  final int completedUs;
  final int availableUs;
  final DateTime? providerTimestampUtc;
  final String timeBasis;

  bool validAt(int nowUs, String session, int expectedGeneration) =>
      sessionId == session &&
      generation == expectedGeneration &&
      startedUs >= 0 &&
      completedUs >= startedUs &&
      availableUs >= completedUs &&
      availableUs <= nowUs &&
      (receivedUs == null || (receivedUs! >= 0 && receivedUs! <= startedUs)) &&
      (captureUs == null || (captureUs! >= 0 && captureUs! <= startedUs)) &&
      (evidenceUs == null || (evidenceUs! >= 0 && evidenceUs! <= startedUs));

  Map<String, Object?> toJson() => {
    'session_id': sessionId,
    'generation': generation,
    'source_frame_id': frameId,
    'received_monotonic_us': receivedUs,
    'capture_monotonic_us': captureUs,
    'evidence_monotonic_us': evidenceUs,
    'analysis_started_us': startedUs,
    'analysis_completed_us': completedUs,
    'available_at_us': availableUs,
    'provider_timestamp_utc': providerTimestampUtc?.toUtc().toIso8601String(),
    'time_basis': timeBasis,
  };
}

/// A failed attempt can retain last evidence time for diagnostic age, but cannot
/// make its old content usable. Skips are represented separately.
class FusionObservation<T> {
  const FusionObservation({
    required this.status,
    this.value,
    this.timing,
    this.reason,
    this.skipReason,
    this.attemptTiming,
  });
  final FusionStatus status;
  final T? value;
  final FusionTiming? timing;
  final String? reason;
  final String? skipReason;

  /// Latest failed attempt, separate from the last evidence's diagnostic age.
  final FusionTiming? attemptTiming;

  FusionObservation<T> skipped(String reason) => FusionObservation(
    status: status,
    value: value,
    timing: timing,
    reason: this.reason,
    skipReason: reason,
    attemptTiming: attemptTiming,
  );
}

class FusionTimeline {
  FusionTimeline({required this.sessionId, FusionClock? clock})
    : clock = clock ?? FusionClock() {
    if (sessionId.trim().isEmpty) throw ArgumentError('session_id required');
  }
  final String sessionId;
  final FusionClock clock;
  int _sequence = 0;

  FusionFrame acceptFrame(int generation, {int? captureUs, int epoch = 0}) {
    final now = clock.nowUs;
    if (generation < 0 ||
        (captureUs != null && (captureUs < 0 || captureUs > now))) {
      throw ArgumentError('Invalid frame timestamp/generation');
    }
    return FusionFrame(
      id: '$sessionId:$generation:${++_sequence}',
      sessionId: sessionId,
      generation: generation,
      receivedUs: now,
      receivedUtc: clock.utcNow,
      captureUs: captureUs,
      epoch: epoch,
    );
  }

  FusionTiming finishFrame(
    FusionFrame frame,
    int startedUs, {
    bool allowReceiptEstimate = false,
  }) {
    final now = clock.nowUs;
    return FusionTiming(
      sessionId: frame.sessionId,
      generation: frame.generation,
      frameId: frame.id,
      receivedUs: frame.receivedUs,
      captureUs: frame.captureUs,
      evidenceUs:
          frame.captureUs ?? (allowReceiptEstimate ? frame.receivedUs : null),
      timeBasis: frame.captureUs != null
          ? 'sensor_capture'
          : allowReceiptEstimate
          ? 'callback_receipt_estimate'
          : 'capture_unknown',
      startedUs: startedUs,
      completedUs: now,
      availableUs: now,
    );
  }
}
