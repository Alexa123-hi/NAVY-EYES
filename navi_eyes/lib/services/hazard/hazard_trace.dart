import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';

import '../detection/object_detection_service.dart' show yoloCocoLabels;
import '../fusion/fusion_timeline.dart';
import '../mobility/mobility_perception.dart';
import '../mobility/object_proximity.dart';
import '../mobility/object_tracker.dart';
import '../mobility/walking_corridor.dart';
import 'hazard_scorer.dart';

/// Registro de investigación de F4, independiente de `capture.jsonl`: tiene su
/// propio esquema, archivo (`hazard_trace.jsonl`) y cierre con SHA-256. Solo
/// contiene identificadores temporales, valores derivados y la caja
/// normalizada; nunca imágenes, rejillas, audio, GPS ni texto libre.
const hazardTraceSchemaId = 'navi_eyes_hazard_trace';
const hazardTraceSchemaVersion = '1.0.0';

/// Sube cuando cambie la fórmula de [HazardScorer] (no sus parámetros, que van
/// en [hazardScorerConfigSha256]).
const hazardScorerVersion = 'f4-heuristic-1';

final _id = RegExp(r'^[a-zA-Z0-9_.:-]{1,128}$');
final _sha256 = RegExp(r'^[a-f0-9]{64}$');

/// Huella estable de la configuración: JSON canónico con claves ordenadas.
String hazardScorerConfigSha256([
  HazardScorerConfig config = const HazardScorerConfig(),
]) {
  final groups = config.classGroups.keys.toList()..sort();
  final weights = config.groupWeights.keys.map((g) => g.name).toList()..sort();
  final canonical = jsonEncode({
    'scorer_version': hazardScorerVersion,
    'class_groups': [
      for (final label in groups) [label, config.classGroups[label]!.name],
    ],
    'group_weights': [
      for (final name in weights)
        [name, config.groupWeights[HazardClassGroup.values.byName(name)]],
    ],
    'unmapped_class_weight': config.unmappedClassWeight,
    'proximity_weight': config.proximityWeight,
    'corridor_weight': config.corridorWeight,
    'trend_weight': config.trendWeight,
    'caution_threshold': config.cautionThreshold,
    'danger_threshold': config.dangerThreshold,
  });
  return sha256.convert(utf8.encode(canonical)).toString();
}

enum HazardTraceTrigger {
  /// Primera vez que se ve el track (confirmado o no).
  firstEvaluation,

  /// Cambió el estado, el nivel o el conjunto de incertidumbres.
  change,

  /// Sin cambios: una fila por track y segundo.
  heartbeat,
}

/// Lista cerrada de campos de una fila. Cualquier otro se rechaza.
const hazardTraceFields = {
  'schema_id',
  'schema_version',
  'scorer_version',
  'scorer_config_sha256',
  'record_id',
  'session_id',
  'scenario_id',
  'decision_monotonic_us',
  'timestamp_utc',
  'camera_generation',
  'camera_epoch',
  'frame_id',
  'trigger',
  'track_id',
  'track_hits',
  'label',
  'status',
  'level',
  'score',
  'score_low',
  'score_high',
  'factors',
  'uncertainties',
  'proximity_status',
  'corridor_issue',
  'area_trend',
  'proximity_trend',
  'depth_age_ms',
  'segmentation_age_ms',
  'yolo_pipeline_ms',
  'box',
};

const _factorKeys = {'proximity', 'corridor', 'trend'};

/// Lo que se registra de una tendencia de F3: dirección y motivo, sin la
/// pendiente ni el número de muestras.
typedef HazardTraceTrend = ({TrendDirection direction, TrendReason reason});

HazardTraceTrend hazardTraceTrend(TrendEstimate trend) =>
    (direction: trend.direction, reason: trend.reason);
const _trendKeys = {'direction', 'reason'};

/// Una evaluación F4 serializable. Valida todo al construirse, también al
/// leerse desde disco.
class HazardTraceRecord {
  HazardTraceRecord({
    required this.recordId,
    required this.sessionId,
    required this.scenarioId,
    required this.decisionUs,
    required this.timestampUtc,
    required this.cameraGeneration,
    required this.trigger,
    required this.trackId,
    required this.trackHits,
    required this.label,
    required this.status,
    required Map<String, double?> factors,
    required List<String> uncertainties,
    required this.proximityStatus,
    required this.areaTrend,
    required this.proximityTrend,
    this.scorerVersion = hazardScorerVersion,
    String? scorerConfigSha256,
    this.cameraEpoch,
    this.frameId,
    this.level,
    this.score,
    this.scoreLow,
    this.scoreHigh,
    this.corridorIssue,
    this.depthAgeMs,
    this.segmentationAgeMs,
    this.yoloPipelineMs,
    List<double>? box,
  }) : scorerConfigSha256 = scorerConfigSha256 ?? hazardScorerConfigSha256(),
       factors = Map.unmodifiable(factors),
       uncertainties = List.unmodifiable(uncertainties),
       box = box == null ? null : List.unmodifiable(box) {
    _validate();
  }

  final String recordId;
  final String sessionId;
  final String scenarioId;
  final int decisionUs;
  final DateTime timestampUtc;
  final int cameraGeneration;
  final int? cameraEpoch;
  final String? frameId;
  final HazardTraceTrigger trigger;
  final int trackId;
  final int trackHits;
  final String label;
  final HazardStatus status;
  final HazardLevel? level;
  final double? score;
  final double? scoreLow;
  final double? scoreHigh;

  /// Valor 0..1 de cada factor, o null si faltó (nunca 0 por ausencia).
  final Map<String, double?> factors;

  /// Nombres de [HazardUncertainty], ordenados.
  final List<String> uncertainties;
  final ProximityStatus proximityStatus;
  final CorridorOverlapIssue? corridorIssue;
  final HazardTraceTrend areaTrend;
  final HazardTraceTrend proximityTrend;
  final int? depthAgeMs;
  final int? segmentationAgeMs;
  final int? yoloPipelineMs;

  /// [left, top, right, bottom] normalizados y redondeados a 3 decimales.
  final List<double>? box;
  final String scorerVersion;
  final String scorerConfigSha256;

  void _validate() {
    bool unit(double? v) => v == null || (v.isFinite && v >= 0 && v <= 1);
    for (final id in [recordId, sessionId, scenarioId, scorerVersion]) {
      if (!_id.hasMatch(id)) throw ArgumentError('Identificador inválido: $id');
    }
    if (!_sha256.hasMatch(scorerConfigSha256)) {
      throw ArgumentError('Huella de configuración inválida');
    }
    if (decisionUs < 0 ||
        !timestampUtc.isUtc ||
        cameraGeneration < 0 ||
        (cameraEpoch ?? 0) < 0 ||
        trackId < 1 ||
        trackHits < 1 ||
        (yoloPipelineMs ?? 0) < 0) {
      throw ArgumentError('Tiempo, generación o track inválido');
    }
    if ((frameId == null) != (cameraEpoch == null) ||
        (frameId != null &&
            !RegExp(
              '^${RegExp.escape(sessionId)}:[0-9]+:[0-9]+\$',
            ).hasMatch(frameId!))) {
      throw ArgumentError('frame_id/camera_epoch inválidos');
    }
    if (!yoloCocoLabels.contains(label)) {
      throw ArgumentError('Etiqueta fuera del registro COCO: $label');
    }
    final evaluated = status == HazardStatus.evaluated;
    if (evaluated != (level != null) ||
        evaluated != (scoreLow != null) ||
        evaluated != (scoreHigh != null) ||
        (!evaluated && score != null) ||
        ![score, scoreLow, scoreHigh].every(unit) ||
        (evaluated && scoreLow! > scoreHigh! + 1e-9)) {
      throw ArgumentError('Nivel/puntuación incoherentes con el estado');
    }
    if (factors.keys.toSet().length != 3 ||
        !factors.keys.toSet().containsAll(_factorKeys) ||
        !factors.values.every(unit)) {
      throw ArgumentError('Factores inválidos');
    }
    final names = HazardUncertainty.values.map((u) => u.name).toSet();
    final sorted = [...uncertainties]..sort();
    if (!uncertainties.every(names.contains) ||
        uncertainties.toSet().length != uncertainties.length ||
        !_listEquals(sorted, uncertainties)) {
      throw ArgumentError('Incertidumbres inválidas');
    }
    final b = box;
    if (b != null &&
        (b.length != 4 ||
            !b.every((v) => unit(v)) ||
            b[0] > b[2] ||
            b[1] > b[3])) {
      throw ArgumentError('Caja inválida');
    }
  }

  Map<String, Object?> toJson() => {
    'schema_id': hazardTraceSchemaId,
    'schema_version': hazardTraceSchemaVersion,
    'scorer_version': scorerVersion,
    'scorer_config_sha256': scorerConfigSha256,
    'record_id': recordId,
    'session_id': sessionId,
    'scenario_id': scenarioId,
    'decision_monotonic_us': decisionUs,
    'timestamp_utc': timestampUtc.toIso8601String(),
    'camera_generation': cameraGeneration,
    'camera_epoch': cameraEpoch,
    'frame_id': frameId,
    'trigger': trigger.name,
    'track_id': trackId,
    'track_hits': trackHits,
    'label': label,
    'status': status.name,
    'level': level?.name,
    'score': score,
    'score_low': scoreLow,
    'score_high': scoreHigh,
    'factors': {for (final key in _factorKeys) key: factors[key]},
    'uncertainties': uncertainties,
    'proximity_status': proximityStatus.name,
    'corridor_issue': corridorIssue?.name,
    'area_trend': _trendJson(areaTrend),
    'proximity_trend': _trendJson(proximityTrend),
    'depth_age_ms': depthAgeMs,
    'segmentation_age_ms': segmentationAgeMs,
    'yolo_pipeline_ms': yoloPipelineMs,
    'box': box,
  };

  String toJsonLine() => '${jsonEncode(toJson())}\n';

  /// Lectura estricta: esquema y versión exactos, sin campos de más ni de menos.
  factory HazardTraceRecord.fromJsonLine(String line) {
    final Map<String, dynamic> j;
    try {
      j = Map<String, dynamic>.from(jsonDecode(line) as Map);
    } on Object {
      throw const FormatException('Fila de riesgo no es un objeto JSON');
    }
    if (j['schema_id'] != hazardTraceSchemaId ||
        j['schema_version'] != hazardTraceSchemaVersion) {
      throw const FormatException('Esquema de riesgo incompatible');
    }
    if (!_setEquals(j.keys.toSet(), hazardTraceFields)) {
      throw const FormatException('Campos desconocidos o ausentes');
    }
    try {
      final factors = Map<String, dynamic>.from(j['factors'] as Map);
      if (!_setEquals(factors.keys.toSet(), _factorKeys)) {
        throw const FormatException('Factores desconocidos o ausentes');
      }
      return HazardTraceRecord(
        recordId: j['record_id'] as String,
        sessionId: j['session_id'] as String,
        scenarioId: j['scenario_id'] as String,
        decisionUs: j['decision_monotonic_us'] as int,
        timestampUtc: DateTime.parse(j['timestamp_utc'] as String),
        cameraGeneration: j['camera_generation'] as int,
        cameraEpoch: j['camera_epoch'] as int?,
        frameId: j['frame_id'] as String?,
        trigger: HazardTraceTrigger.values.byName(j['trigger'] as String),
        trackId: j['track_id'] as int,
        trackHits: j['track_hits'] as int,
        label: j['label'] as String,
        status: HazardStatus.values.byName(j['status'] as String),
        level: switch (j['level']) {
          final String name => HazardLevel.values.byName(name),
          null => null,
          _ => throw const FormatException('level inválido'),
        },
        score: (j['score'] as num?)?.toDouble(),
        scoreLow: (j['score_low'] as num?)?.toDouble(),
        scoreHigh: (j['score_high'] as num?)?.toDouble(),
        factors: {
          for (final key in _factorKeys)
            key: (factors[key] as num?)?.toDouble(),
        },
        uncertainties: List<String>.from(j['uncertainties'] as List),
        proximityStatus: ProximityStatus.values.byName(
          j['proximity_status'] as String,
        ),
        corridorIssue: switch (j['corridor_issue']) {
          final String name => CorridorOverlapIssue.values.byName(name),
          null => null,
          _ => throw const FormatException('corridor_issue inválido'),
        },
        areaTrend: _trendFromJson(j['area_trend']),
        proximityTrend: _trendFromJson(j['proximity_trend']),
        depthAgeMs: j['depth_age_ms'] as int?,
        segmentationAgeMs: j['segmentation_age_ms'] as int?,
        yoloPipelineMs: j['yolo_pipeline_ms'] as int?,
        box: (j['box'] as List?)?.map((v) => (v as num).toDouble()).toList(),
        scorerVersion: j['scorer_version'] as String,
        scorerConfigSha256: j['scorer_config_sha256'] as String,
      );
    } on FormatException {
      rethrow;
    } on Object catch (error) {
      throw FormatException('Fila de riesgo inválida: $error');
    }
  }
}

Map<String, String> _trendJson(HazardTraceTrend trend) => {
  'direction': trend.direction.name,
  'reason': trend.reason.name,
};

HazardTraceTrend _trendFromJson(Object? value) {
  final map = Map<String, dynamic>.from(value as Map);
  if (!_setEquals(map.keys.toSet(), _trendKeys)) {
    throw const FormatException('Tendencia con campos inválidos');
  }
  return (
    direction: TrendDirection.values.byName(map['direction'] as String),
    reason: TrendReason.values.byName(map['reason'] as String),
  );
}

bool _setEquals(Set<String> a, Set<String> b) =>
    a.length == b.length && a.containsAll(b);

bool _listEquals(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Decide qué evaluaciones merecen una fila:
/// - la primera de cada track (también sin confirmar);
/// - un cambio de estado, nivel o incertidumbres en un track ya evaluado;
/// - un latido por track cada [heartbeat] sin cambios.
/// Un track sin confirmar no vuelve a escribirse hasta que cambia su estado.
class HazardTraceSampler {
  HazardTraceSampler({
    this.heartbeat = const Duration(seconds: 1),
    this.forgetAfter = const Duration(seconds: 10),
  });

  final Duration heartbeat;

  /// Tracks no vistos en este tiempo se olvidan (memoria acotada).
  final Duration forgetAfter;
  final Map<String, ({String signature, int writtenUs, int seenUs})> _tracks =
      {};

  int get trackedCount => _tracks.length;

  void reset() => _tracks.clear();

  /// Devuelve el disparador de cada evaluación que debe escribirse (alineado
  /// con [assessments]; null = no escribir).
  List<HazardTraceTrigger?> select(
    List<HazardAssessment> assessments, {
    required int nowUs,
    int? cameraEpoch,
  }) {
    _tracks.removeWhere(
      (_, t) => nowUs - t.seenUs > forgetAfter.inMicroseconds,
    );
    return [
      for (final a in assessments)
        _select(a, '${cameraEpoch ?? -1}:${a.trackId}', nowUs),
    ];
  }

  HazardTraceTrigger? _select(HazardAssessment a, String key, int nowUs) {
    final names = a.uncertainties.map((u) => u.name).toList()..sort();
    final signature = a.status == HazardStatus.unconfirmed
        ? 'unconfirmed'
        : '${a.status.name}|${a.level?.name}|${names.join(',')}';
    final previous = _tracks[key];
    HazardTraceTrigger? trigger;
    if (previous == null) {
      trigger = HazardTraceTrigger.firstEvaluation;
    } else if (previous.signature != signature) {
      trigger = HazardTraceTrigger.change;
    } else if (a.status != HazardStatus.unconfirmed &&
        nowUs - previous.writtenUs >= heartbeat.inMicroseconds) {
      trigger = HazardTraceTrigger.heartbeat;
    }
    _tracks[key] = (
      signature: signature,
      writtenUs: trigger == null ? previous!.writtenUs : nowUs,
      seenUs: nowUs,
    );
    return trigger;
  }
}

/// Construye las filas de un snapshot ya evaluado.
List<HazardTraceRecord> buildHazardTraceRecords({
  required MobilitySnapshot snapshot,
  required List<HazardAssessment> assessments,
  required List<HazardTraceTrigger?> triggers,
  required String sessionId,
  required String scenarioId,
  required int decisionUs,
  required DateTime timestampUtc,
  required String Function() nextRecordId,
  FusionFrame? frame,
  DateTime? depthTimestamp,
  DateTime? segmentationTimestamp,
  Duration? yoloPipeline,
  String? scorerConfigSha256,
}) {
  if (assessments.length != snapshot.objects.length ||
      triggers.length != assessments.length) {
    throw ArgumentError('Evaluaciones no alineadas con el snapshot');
  }
  int? ageMs(DateTime? source) => source == null
      ? null
      : snapshot.timestamp.difference(source).inMilliseconds;
  double round(double v) => (v.clamp(0.0, 1.0) * 1000).round() / 1000;
  return [
    for (var i = 0; i < assessments.length; i++)
      if (triggers[i] case final trigger?)
        () {
          final a = assessments[i];
          final object = snapshot.objects[i];
          final box = object.object.boundingBox;
          return HazardTraceRecord(
            recordId: nextRecordId(),
            sessionId: sessionId,
            scenarioId: scenarioId,
            decisionUs: decisionUs,
            timestampUtc: timestampUtc,
            cameraGeneration: snapshot.generation,
            cameraEpoch: frame?.epoch,
            frameId: frame?.id,
            trigger: trigger,
            trackId: a.trackId,
            trackHits: object.track.hits,
            label: a.label,
            status: a.status,
            level: a.level,
            score: a.score,
            scoreLow: a.scoreLow,
            scoreHigh: a.scoreHigh,
            factors: {for (final f in a.factors) f.factor.name: f.value},
            uncertainties: a.uncertainties.map((u) => u.name).toList()..sort(),
            proximityStatus: a.proximityStatus,
            corridorIssue: a.corridorIssue,
            areaTrend: hazardTraceTrend(object.track.areaTrend),
            proximityTrend: hazardTraceTrend(object.track.proximityTrend),
            depthAgeMs: ageMs(depthTimestamp),
            segmentationAgeMs: ageMs(segmentationTimestamp),
            yoloPipelineMs: yoloPipeline?.inMilliseconds,
            box:
                box.left.isFinite &&
                    box.top.isFinite &&
                    box.right.isFinite &&
                    box.bottom.isFinite
                ? [
                    round(box.left),
                    round(box.top),
                    round(box.right),
                    round(box.bottom),
                  ]
                : null,
            scorerConfigSha256: scorerConfigSha256,
          );
        }(),
  ];
}

/// Recibe evaluaciones de la cámara. Lo implementa `ResearchController`.
abstract interface class HazardTraceSink {
  void recordHazardAssessments(
    MobilitySnapshot snapshot,
    List<HazardAssessment> assessments, {
    FusionFrame? frame,
    DateTime? depthTimestamp,
    DateTime? segmentationTimestamp,
    Duration? yoloPipeline,
  });
}

typedef HazardTraceWriter = Future<void> Function(HazardTraceRecord record);

/// Cola acotada, como `FeatureRecorder`: descarta lo más nuevo al saturarse y
/// nunca hace esperar a la percepción. Un fallo de escritura lo desactiva y
/// cuenta lo pendiente como descartado; no afecta a la captura de fusión.
class HazardTraceRecorder {
  HazardTraceRecorder({required HazardTraceWriter writer, this.capacity = 64})
    : _writer = writer {
    if (capacity < 1 || capacity > 1024) {
      throw ArgumentError.value(capacity, 'capacity');
    }
  }

  final HazardTraceWriter _writer;
  final int capacity;
  final Queue<HazardTraceRecord> _queue = Queue();
  bool _enabled = false;
  bool _closed = false;
  bool _writing = false;
  Future<void>? _draining;
  String? _sessionId;
  Object? lastError;
  int accepted = 0;
  int written = 0;
  int dropped = 0;
  int failed = 0;
  int get pending => _queue.length + (_writing ? 1 : 0);
  bool get enabled => _enabled;

  void start({required String sessionId}) {
    if (_closed || _enabled || pending != 0) {
      throw StateError('Recorder de riesgo no está libre');
    }
    _sessionId = sessionId;
    _enabled = true;
    lastError = null;
  }

  bool tryRecord(HazardTraceRecord record) {
    if (!_enabled || _closed) return false;
    if (record.sessionId != _sessionId) {
      throw ArgumentError('session_id distinto al de la grabación');
    }
    if (pending >= capacity) {
      dropped++;
      return false;
    }
    _queue.add(record);
    accepted++;
    _draining ??= Future<void>(_drain).whenComplete(() => _draining = null);
    return true;
  }

  Future<void> _drain() async {
    while (_queue.isNotEmpty) {
      final record = _queue.removeFirst();
      _writing = true;
      try {
        await _writer(record);
        written++;
      } catch (error) {
        lastError = error;
        failed++;
        _enabled = false;
        dropped += _queue.length;
        _queue.clear();
      } finally {
        _writing = false;
      }
    }
  }

  Future<void> close() async {
    _closed = true;
    _enabled = false;
    await _draining;
  }
}

/// Escritura JSONL fuera del isolate de UI. Crea el archivo en exclusiva (nunca
/// sobrescribe) y admite una sola escritura en curso.
class HazardTraceFileWriter {
  HazardTraceFileWriter._(this._isolate, this._port, this._acks);
  final Isolate _isolate;
  final SendPort _port;
  final ReceivePort _acks;
  Completer<void>? _pending;
  bool _closed = false;

  static Future<HazardTraceFileWriter> open(String path) async {
    final acks = ReceivePort();
    final ready = Completer<SendPort>();
    HazardTraceFileWriter? writer;
    acks.listen((dynamic message) {
      if (message is SendPort) {
        ready.complete(message);
        return;
      }
      if (writer == null) {
        if (!ready.isCompleted) {
          ready.completeError(
            const FileSystemException('Hazard JSONL worker startup failed'),
          );
        }
        return;
      }
      final pending = writer._pending;
      writer._pending = null;
      if (message == true) {
        pending?.complete();
      } else {
        pending?.completeError(
          const FileSystemException('Hazard JSONL write failed'),
        );
      }
    });
    final isolate = await Isolate.spawn(
      _hazardFileWorker,
      [path, acks.sendPort],
      onError: acks.sendPort,
      onExit: acks.sendPort,
    );
    try {
      final port = await ready.future.timeout(const Duration(seconds: 10));
      writer = HazardTraceFileWriter._(isolate, port, acks);
      return writer;
    } catch (_) {
      isolate.kill(priority: Isolate.immediate);
      acks.close();
      rethrow;
    }
  }

  Future<void> write(HazardTraceRecord record) {
    if (_closed || _pending != null) throw StateError('Writer closed or busy');
    final pending = Completer<void>();
    _pending = pending;
    _port.send(record.toJsonLine());
    return pending.future.timeout(
      const Duration(seconds: 15),
      onTimeout: () {
        _closed = true;
        _pending = null;
        _isolate.kill(priority: Isolate.immediate);
        _acks.close();
        throw TimeoutException('Hazard JSONL acknowledgement timeout');
      },
    );
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _pending?.future.catchError((Object _) {});
    final pending = Completer<void>();
    _pending = pending;
    _port.send(null);
    try {
      await pending.future.timeout(const Duration(seconds: 15));
    } finally {
      _acks.close();
      _isolate.kill();
    }
  }
}

Future<void> _hazardFileWorker(List<Object> arguments) async {
  final path = arguments[0] as String;
  final reply = arguments[1] as SendPort;
  final commands = ReceivePort();
  RandomAccessFile file;
  try {
    await File(path).create(exclusive: true);
    file = await File(path).open(mode: FileMode.writeOnlyAppend);
  } catch (_) {
    reply.send(false);
    commands.close();
    return;
  }
  reply.send(commands.sendPort);
  await for (final command in commands) {
    if (command == null) {
      try {
        await file.flush();
        await file.close();
        reply.send(true);
      } catch (_) {
        reply.send(false);
      }
      commands.close();
      break;
    }
    try {
      await file.writeString(command as String);
      await file.flush();
      reply.send(true);
    } catch (_) {
      reply.send(false);
    }
  }
}
