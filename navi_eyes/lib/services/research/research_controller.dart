import 'dart:async';
import 'package:flutter/foundation.dart';
import '../fusion/feature_recorder.dart';
import '../fusion/fusion_feature_extractor.dart';
import '../fusion/fusion_record.dart';
import '../fusion/fusion_timeline.dart';
import '../fusion/fusion_trace_collector.dart';
import 'research_annotation.dart';
import 'research_provenance.dart';
import 'research_store.dart';

enum ResearchCaptureState {
  idle,
  preparing,
  ready,
  starting,
  recording,
  stopping,
  stopped,
  error,
  closed,
}

class ResearchController extends ChangeNotifier {
  ResearchController(
    this.store, {
    FusionClock Function()? clockFactory,
    this.automaticSampling = true,
  }) : _clockFactory = clockFactory ?? FusionClock.new;
  final ResearchStore store;
  final FusionClock Function() _clockFactory;

  /// False only for deterministic tests/explicit host-driven sampling.
  final bool automaticSampling;
  ResearchCaptureState state = ResearchCaptureState.idle;
  ResearchSession? session;
  FusionTraceCollector? trace;
  FeatureRecorder? _recorder;
  FusionJsonlFileWriter? _writer;
  Timer? _timer;
  Future<void>? _stopping;
  Future<void>? _creating, _starting;
  int? _startedUs, _lastSampleUs;
  int _sequence = 0;
  String? errorCode;
  int get written => _recorder?.written ?? 0;
  int get accepted => _recorder?.accepted ?? 0;
  int get dropped => _recorder?.dropped ?? 0;
  int get pending => _recorder?.pending ?? 0;
  bool get active => [
    ResearchCaptureState.preparing,
    ResearchCaptureState.starting,
    ResearchCaptureState.recording,
    ResearchCaptureState.stopping,
  ].contains(state);

  Future<void> createSession({
    required String scenarioId,
    required String leakageGroupId,
  }) {
    if (_creating != null || active || state == ResearchCaptureState.closed) {
      return Future.error(StateError('Captura ocupada/cerrada.'));
    }
    return _creating = _createSession(
      scenarioId: scenarioId,
      leakageGroupId: leakageGroupId,
    ).whenComplete(() => _creating = null);
  }

  Future<void> _createSession({
    required String scenarioId,
    required String leakageGroupId,
  }) async {
    if (active || state == ResearchCaptureState.closed) {
      throw StateError('Captura ocupada/cerrada.');
    }
    validateResearchId(scenarioId);
    validateResearchId(leakageGroupId);
    state = ResearchCaptureState.preparing;
    notifyListeners();
    try {
      final clock = _clockFactory();
      final s = ResearchSession(
        sessionId: FusionClock.newSessionId(),
        scenarioId: scenarioId,
        leakageGroupId: leakageGroupId,
        createdUtc: clock.utcNow,
      );
      await store.createSession(s);
      session = s;
      trace = FusionTraceCollector(sessionId: s.sessionId, clock: clock);
      _recorder = null;
      _writer = null;
      _startedUs = null;
      _lastSampleUs = null;
      _sequence = 0;
      errorCode = null;
      state = ResearchCaptureState.ready;
    } catch (_) {
      state = ResearchCaptureState.error;
      errorCode = 'session_creation_failed';
      rethrow;
    } finally {
      notifyListeners();
    }
  }

  Future<void> start() {
    if (_starting != null || state != ResearchCaptureState.ready) {
      return Future.error(
        StateError('Crea una sesión nueva antes de iniciar.'),
      );
    }
    return _starting = _start().whenComplete(() => _starting = null);
  }

  Future<void> _start() async {
    if (state != ResearchCaptureState.ready) {
      throw StateError('Crea una sesión nueva antes de iniciar.');
    }
    state = ResearchCaptureState.starting;
    notifyListeners();
    try {
      _writer = await FusionJsonlFileWriter.open(
        store.capturePath(session!.sessionId),
      );
      _recorder = FeatureRecorder(
        writer: (record) async {
          await _writer!.write(record);
          scheduleMicrotask(() {
            if (state != ResearchCaptureState.closed) notifyListeners();
          });
        },
      )..start(scenarioId: session!.scenarioId);
      _startedUs = trace!.timeline.clock.nowUs;
      state = ResearchCaptureState.recording;
      if (automaticSampling) {
        _timer = Timer.periodic(const Duration(seconds: 1), (_) => sample());
      }
    } catch (_) {
      state = ResearchCaptureState.error;
      errorCode = 'capture_start_failed';
      rethrow;
    } finally {
      notifyListeners();
    }
  }

  /// Invoked only by the explicitly started 1 Hz sampler, never camera callbacks.
  bool sample() {
    if (state != ResearchCaptureState.recording) return false;
    if (_recorder!.lastError != null) {
      errorCode = 'write_failed';
      unawaited(stop(reason: 'write_failed'));
      return false;
    }
    final t = trace!.timeline.clock.nowUs;
    if (_lastSampleUs != null && t - _lastSampleUs! < 1000000) return false;
    _lastSampleUs = t;
    try {
      final snapshot = trace!.snapshot();
      final vector = const FusionFeatureExtractor().extract(snapshot);
      final record = FusionRecord(
        recordId: '${session!.sessionId}_${++_sequence}',
        scenarioId: session!.scenarioId,
        sessionId: session!.sessionId,
        leakageGroupId: session!.leakageGroupId,
        timestampUtc: snapshot.timestampUtc,
        decisionUs: snapshot.decisionUs,
        frameId: snapshot.frameId,
        vector: vector,
        modelVersions: researchModelVersions,
        collectionProtocolVersion: researchCaptureProtocolVersion,
      );
      final ok = _recorder!.tryRecord(record);
      notifyListeners();
      return ok;
    } catch (_) {
      errorCode = 'invalid_snapshot';
      unawaited(stop(reason: 'invalid_snapshot'));
      return false;
    }
  }

  Future<void> stop({String reason = 'operator_stop'}) {
    validateResearchId(reason);
    return _stopping ??= _stop(reason).whenComplete(() => _stopping = null);
  }

  Future<void> _stop(String reason) async {
    if (_starting != null) {
      try {
        await _starting;
      } catch (_) {
        return;
      }
    }
    if (state != ResearchCaptureState.recording) return;
    _timer?.cancel();
    _timer = null;
    final stoppedUs = trace!.timeline.clock.nowUs;
    state = ResearchCaptureState.stopping;
    notifyListeners();
    try {
      await _recorder!.close();
      await _writer!.close();
      final healthy = _recorder!.lastError == null && errorCode == null;
      await store.seal(
        session!,
        startedUs: _startedUs!,
        stoppedUs: stoppedUs,
        written: written,
        dropped: dropped,
        failed: _recorder!.failed,
        stopReason: reason,
        healthy: healthy,
      );
      state = healthy
          ? ResearchCaptureState.stopped
          : ResearchCaptureState.error;
      if (!healthy) errorCode ??= 'write_failed';
    } catch (_) {
      state = ResearchCaptureState.error;
      errorCode = 'capture_close_failed';
    }
    notifyListeners();
  }

  Future<void> close() async {
    try {
      await _creating;
      await _starting;
    } catch (_) {
      /* failed preparation/start */
    }
    await stop(reason: 'host_closed');
    _timer?.cancel();
    trace?.suspendCamera();
    state = ResearchCaptureState.closed;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}
