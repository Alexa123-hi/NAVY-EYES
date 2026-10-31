import 'dart:async';
import 'package:flutter/foundation.dart';
import '../fusion/feature_recorder.dart';
import '../fusion/fusion_feature_extractor.dart';
import '../fusion/fusion_record.dart';
import '../fusion/fusion_timeline.dart';
import '../fusion/fusion_trace_collector.dart';
import '../hazard/hazard_scorer.dart';
import '../hazard/hazard_trace.dart';
import '../mobility/mobility_perception.dart';
import '../traffic_light/traffic_light_field_recorder.dart';
import 'research_annotation.dart';
import 'research_events.dart';
import 'research_note.dart';
import 'research_provenance.dart';
import 'research_store.dart';
import 'research_voice_pause.dart';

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

class ResearchController extends ChangeNotifier implements HazardTraceSink {
  ResearchController(
    this.store, {
    FusionClock Function()? clockFactory,
    this.automaticSampling = true,
    TrafficLightFieldRecorder? fieldRecorder,
    this.voicePause,
  }) : _clockFactory = clockFactory ?? FusionClock.new,
       fieldRecorder = fieldRecorder ?? TrafficLightFieldRecorder.instance;
  final ResearchStore store;

  /// Separación mínima entre filas. El temporizador de 1 s puede llegar unos ms
  /// antes de cumplirse el segundo: exigir 1 s exacto perdía esa fila y el
  /// intervalo saltaba a 2 s (0,61 filas/s en el S24 FE).
  static const minimumSampleGapUs = 900000;

  /// Escucha de Ethan: en pausa durante la captura. Null sin asistente.
  final ResearchVoicePause? voicePause;

  /// El grabador de recortes de semáforo: no puede estar encendido mientras
  /// haya una sesión abierta, y esta lo bloquea mientras exista.
  final TrafficLightFieldRecorder fieldRecorder;
  bool _holdsFieldLock = false;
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

  // Registro F4 (`hazard_trace.jsonl`). Independiente de la captura de fusión:
  // sus fallos se anotan en `hazard_closure.json` y nunca detienen la captura.
  HazardTraceRecorder? _hazardRecorder;
  HazardTraceFileWriter? _hazardWriter;
  final HazardTraceSampler _hazardSampler = HazardTraceSampler();
  int _hazardSequence = 0;
  int hazardRejected = 0;
  String? hazardErrorCode;
  int get hazardWritten => _hazardRecorder?.written ?? 0;
  int get hazardDropped => _hazardRecorder?.dropped ?? 0;
  ResearchEventLog? _events;

  /// Marcadores de esta captura.
  int eventsMarked = 0;
  int get eventsFailed => _events?.failed ?? 0;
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
    if (fieldRecorder.enabled.value) {
      return Future.error(const ExclusiveModeError(fieldBlocksResearchMessage));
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
      _hazardRecorder = null;
      _hazardWriter = null;
      _hazardSampler.reset();
      _hazardSequence = 0;
      hazardRejected = 0;
      hazardErrorCode = null;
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
    if (fieldRecorder.enabled.value) {
      return Future.error(const ExclusiveModeError(fieldBlocksResearchMessage));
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
      final voicePaused = voicePause?.pause() ?? false;
      // Queda en capture_conditions.json: empezó con el grabador apagado y sin
      // la escucha de Ethan.
      await store.writeCaptureConditions(
        session!.sessionId,
        fieldRecorderActive: fieldRecorder.enabled.value,
        voiceListeningPaused: voicePaused,
      );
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
      await _openHazardTrace();
      _events = ResearchEventLog(store.eventsPath(session!.sessionId));
      eventsMarked = 0;
      _startedUs = trace!.timeline.clock.nowUs;
      state = ResearchCaptureState.recording;
      if (automaticSampling) {
        _timer = Timer.periodic(const Duration(seconds: 1), (_) => sample());
      }
    } catch (_) {
      voicePause?.resume();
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
    if (_lastSampleUs != null && t - _lastSampleUs! < minimumSampleGapUs) {
      return false;
    }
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
        extractorSha256: researchExtractorSha256,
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

  /// Instante de una nota del observador: se toma al tocar «Marcar nota»,
  /// antes de escribir el texto, para que escribir no la desplace. Null si
  /// no se está grabando.
  int? markNoteTime() => state == ResearchCaptureState.recording
      ? trace!.timeline.clock.nowUs
      : null;

  /// Guarda una nota humana marcada durante esta captura. Va a su propio
  /// archivo: no toca `capture.jsonl` ni las 308 entradas.
  Future<void> saveLiveNote({
    required int atUs,
    required String authorId,
    required String text,
  }) {
    final current = session;
    final started = _startedUs;
    if (current == null ||
        started == null ||
        atUs < started ||
        atUs > trace!.timeline.clock.nowUs) {
      return Future.error(StateError('La nota no pertenece a esta captura.'));
    }
    return store.saveNote(
      ResearchNote(
        noteId: FusionClock.newSessionId(),
        sessionId: current.sessionId,
        authorId: authorId,
        atUs: atUs,
        origin: ResearchNoteOrigin.live,
        text: text,
        createdUtc: trace!.timeline.clock.utcNow,
      ),
    );
  }

  /// Marcador de evento en el instante actual. Solo encola: nunca retrasa
  /// el muestreo. False si no se está grabando.
  bool markEvent(
    ResearchEventLabel label, {
    ResearchEventSource source = ResearchEventSource.button,
  }) {
    if (state != ResearchCaptureState.recording) return false;
    _events!.add(
      ResearchEvent(
        atRelativeUs: trace!.timeline.clock.nowUs - _startedUs!,
        label: label,
        source: source,
      ),
    );
    eventsMarked++;
    notifyListeners();
    return true;
  }

  Future<void> _openHazardTrace() async {
    try {
      final writer = await HazardTraceFileWriter.open(
        store.hazardTracePath(session!.sessionId),
      );
      _hazardWriter = writer;
      _hazardRecorder = HazardTraceRecorder(writer: writer.write)
        ..start(sessionId: session!.sessionId);
    } catch (_) {
      _hazardWriter = null;
      _hazardRecorder = null;
      hazardErrorCode = 'hazard_trace_open_failed';
    }
  }

  /// Solo escribe con una sesión en `recording`. Un registro inválido se
  /// cuenta como rechazado; no afecta a la captura de fusión.
  @override
  void recordHazardAssessments(
    MobilitySnapshot snapshot,
    List<HazardAssessment> assessments, {
    FusionFrame? frame,
    DateTime? depthTimestamp,
    DateTime? segmentationTimestamp,
    Duration? yoloPipeline,
  }) {
    final recorder = _hazardRecorder;
    final collector = trace;
    final current = session;
    if (state != ResearchCaptureState.recording ||
        recorder == null ||
        !recorder.enabled ||
        collector == null ||
        current == null ||
        (frame != null && frame.sessionId != current.sessionId)) {
      return;
    }
    try {
      final nowUs = collector.timeline.clock.nowUs;
      final triggers = _hazardSampler.select(
        assessments,
        nowUs: nowUs,
        cameraEpoch: frame?.epoch,
      );
      final records = buildHazardTraceRecords(
        snapshot: snapshot,
        assessments: assessments,
        triggers: triggers,
        sessionId: current.sessionId,
        scenarioId: current.scenarioId,
        decisionUs: nowUs,
        timestampUtc: collector.timeline.clock.utcNow,
        nextRecordId: () => '${current.sessionId}_h${++_hazardSequence}',
        frame: frame,
        depthTimestamp: depthTimestamp,
        segmentationTimestamp: segmentationTimestamp,
        yoloPipeline: yoloPipeline,
      );
      for (final record in records) {
        recorder.tryRecord(record);
      }
    } catch (_) {
      hazardRejected++;
      hazardErrorCode ??= 'hazard_invalid_record';
    }
  }

  Future<void> _closeHazardTrace(int stoppedUs) async {
    final recorder = _hazardRecorder;
    final writer = _hazardWriter;
    try {
      await recorder?.close();
      await writer?.close();
    } catch (_) {
      hazardErrorCode ??= 'hazard_trace_close_failed';
    }
    if (recorder?.lastError != null) hazardErrorCode ??= 'hazard_write_failed';
    try {
      await store.sealHazardTrace(
        session!,
        startedUs: _startedUs!,
        stoppedUs: stoppedUs,
        accepted: recorder?.accepted ?? 0,
        written: recorder?.written ?? 0,
        dropped: recorder?.dropped ?? 0,
        failed: recorder?.failed ?? 0,
        rejected: hazardRejected,
        healthy: recorder != null && hazardErrorCode == null,
        errorCode: hazardErrorCode,
      );
    } catch (_) {
      hazardErrorCode ??= 'hazard_seal_failed';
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
      await _events?.close();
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
    // Después del cierre de fusión y por separado: su resultado no cambia el
    // estado de la captura.
    await _closeHazardTrace(stoppedUs);
    voicePause?.resume();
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

  /// Mientras haya una sesión abierta (creada, grabando o cerrándose) el
  /// grabador de recortes queda bloqueado.
  @override
  void notifyListeners() {
    final hold =
        active ||
        state == ResearchCaptureState.ready ||
        state == ResearchCaptureState.stopped;
    if (hold != _holdsFieldLock) {
      _holdsFieldLock = hold;
      fieldRecorder.researchCaptureActive.value = hold;
    }
    super.notifyListeners();
  }

  @override
  void dispose() {
    _timer?.cancel();
    voicePause?.resume();
    if (_holdsFieldLock) {
      _holdsFieldLock = false;
      fieldRecorder.researchCaptureActive.value = false;
    }
    super.dispose();
  }
}
