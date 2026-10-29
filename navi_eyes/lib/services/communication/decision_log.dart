import 'dart:collection';

import '../perception/perception_host.dart';
import 'announcement.dart';
import 'announcement_policy.dart';

/// Un candidato tal como se registra: qué regla, con qué prioridad y qué
/// pasó. Sin el texto (puede repetir algo de la escena o de la persona).
class CandidateRecord {
  CandidateRecord({
    required this.rule,
    required this.priority,
    required this.kind,
    required this.protected,
    this.dedupKey,
    this.score,
  });

  factory CandidateRecord.of(AnnouncementCandidate candidate) =>
      CandidateRecord(
        rule: candidate.rule,
        priority: candidate.announcement.priority,
        kind: candidate.announcement.kind,
        protected: candidate.protected,
        dedupKey: candidate.announcement.dedupKey,
        score: candidate.score,
      );

  final String rule;
  final AnnouncementPriority priority;
  final AnnouncementKind kind;
  final bool protected;
  final String? dedupKey;
  final double? score;

  /// Lo que hizo el árbitro; `null` mientras suena o espera.
  AnnouncementOutcome? outcome;
}

/// Una decisión de un frame: el contexto resumido y los candidatos.
class DecisionRecord {
  DecisionRecord({
    required this.at,
    required this.generation,
    required this.policy,
    required this.mode,
    required this.alertsEnabled,
    required this.labelCounts,
    required this.urgentSpeaking,
    required this.voiceFree,
    required this.candidates,
    this.navigationActive,
    this.guidanceEnabled,
  });

  final DateTime at;

  /// Sesión de cámara de la escena.
  final int generation;

  /// Política que propuso (para comparar heurística y modelo).
  final String policy;
  final AutomaticSpeechMode mode;
  final bool alertsEnabled;

  /// Cuántas detecciones de cada clase había (se anunciaran o no). Sin
  /// cajas, imágenes ni posiciones.
  final Map<String, int> labelCounts;
  final bool urgentSpeaking;
  final bool voiceFree;

  /// Navegación activa e indicaciones activas (sin ruta ni coordenadas).
  final bool? navigationActive;
  final bool? guidanceEnabled;

  final List<CandidateRecord> candidates;
}

/// Registro en memoria de lo que se decidió decir, para comparar después la
/// heurística con el modelo de pesos.
///
/// - Solo memoria y tamaño limitado ([capacity]): los más viejos se borran.
/// - Sin imágenes, audio, coordenadas, rutas ni el texto de lo dicho.
/// - No se guarda en disco ni entra al dataset de entrenamiento.
class DecisionLog {
  DecisionLog({this.capacity = defaultCapacity})
    : assert(capacity > 0, 'capacity must be positive');

  /// Unos 100 s de decisiones a dos por segundo.
  static const defaultCapacity = 200;

  final int capacity;
  final _records = ListQueue<DecisionRecord>();

  /// De la más vieja a la más nueva.
  List<DecisionRecord> get records => List.unmodifiable(_records);

  int get length => _records.length;

  DecisionRecord record(
    PolicyContext context, {
    required String policy,
    required List<AnnouncementCandidate> candidates,
  }) {
    final counts = <String, int>{};
    for (final object in context.scene.objects) {
      counts[object.label] = (counts[object.label] ?? 0) + 1;
    }
    final navigation = context.navigation;
    final record = DecisionRecord(
      at: context.now,
      generation: context.scene.generation,
      policy: policy,
      mode: context.mode,
      alertsEnabled: context.alertsEnabled,
      labelCounts: Map.unmodifiable(counts),
      urgentSpeaking: context.communication.urgentSpeaking,
      voiceFree: context.communication.voiceFree,
      navigationActive: navigation?.active,
      guidanceEnabled: navigation?.guidanceEnabled,
      candidates: List.unmodifiable([
        for (final candidate in candidates) CandidateRecord.of(candidate),
      ]),
    );
    _records.addLast(record);
    while (_records.length > capacity) {
      _records.removeFirst();
    }
    return record;
  }

  void clear() => _records.clear();
}
