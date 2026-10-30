import 'dart:math' as math;

import '../fusion/fusion_record.dart';
import '../fusion/fusion_schema.dart';
import 'research_annotation.dart';
import 'research_time.dart';

/// Propuesta automática de cortes de segmento a partir de `capture.jsonl` de
/// una sesión sellada. Solo mira cambios en lo que ya se grabó (estados de las
/// fuentes, grupos YOLO presentes, clase dominante de SegFormer por zona,
/// navegación activa y proximidad de Depth). Nunca sugiere ni prellena
/// targets: la persona acepta, mueve o descarta cada corte.
const segmentProposalVersion = 'navi_segment_proposal_v1';

/// Duración mínima y máxima de un segmento propuesto.
const proposalMinimumUs = 8000000;
const proposalMaximumUs = 25000000;

/// Cambio de proximidad relativa (0–1) que cuenta como fuerte.
const proposalDepthJump = 0.3;

/// Masa mínima para que una clase de SegFormer domine una zona.
const proposalSegmentationMinimumMass = 0.05;

/// Motivos de un corte: solo la fuente, sin contenido de la escena.
enum CutReason {
  sourceStatus('estado de fuentes'),
  objects('objetos (YOLO)'),
  environment('entorno (SegFormer)'),
  navigation('navegación'),
  proximity('proximidad (Depth)'),
  marker('marcador'),
  longSplit('tramo largo dividido');

  const CutReason(this.label);
  final String label;
}

class ProposedCut {
  const ProposedCut(this.atUs, this.reasons);

  /// Instante monotónico donde empieza el segmento siguiente.
  final int atUs;
  final Set<CutReason> reasons;
}

const _sources = 6;
const _statesPerSource = 7;
const _yoloGroups = 9;
const _segmentationClasses = 11;

int _feature(String name) {
  final i = fusionFeatureNames.indexOf(name);
  if (i < 0) throw StateError('Feature desconocida: $name');
  return i;
}

final _navigationActive = _feature('navigation_active');
final _depth = [
  _feature('depth_left'),
  _feature('depth_front'),
  _feature('depth_right'),
];
final _segmentationStart = _feature('seg_wall_left_mass');

/// Qué cambió entre dos filas consecutivas.
Set<CutReason> changesBetween(FusionRecord previous, FusionRecord current) {
  final a = previous.vector, b = current.vector;
  final reasons = <CutReason>{};
  for (var c = 0; c < _sources; c++) {
    if (a.states.indexOf(1, c * _statesPerSource) !=
        b.states.indexOf(1, c * _statesPerSource)) {
      reasons.add(CutReason.sourceStatus);
    }
  }
  bool present(List<double> f, List<int> m, int g) =>
      m[g * 5] == 1 && f[g * 5] > 0;
  for (var g = 0; g < _yoloGroups; g++) {
    if (present(a.features, a.masks, g) != present(b.features, b.masks, g)) {
      reasons.add(CutReason.objects);
    }
  }
  int? dominant(List<double> f, List<int> m, int zone) {
    int? best;
    var mass = proposalSegmentationMinimumMass;
    for (var k = 0; k < _segmentationClasses; k++) {
      final i = _segmentationStart + k * 3 + zone;
      if (m[i] == 1 && f[i] >= mass) {
        best = k;
        mass = f[i];
      }
    }
    return best;
  }

  for (var zone = 0; zone < 3; zone++) {
    if (dominant(a.features, a.masks, zone) !=
        dominant(b.features, b.masks, zone)) {
      reasons.add(CutReason.environment);
    }
  }
  if (a.masks[_navigationActive] == 1 &&
      b.masks[_navigationActive] == 1 &&
      a.features[_navigationActive] != b.features[_navigationActive]) {
    reasons.add(CutReason.navigation);
  }
  for (final i in _depth) {
    if (a.masks[i] == 1 &&
        b.masks[i] == 1 &&
        (a.features[i] - b.features[i]).abs() >= proposalDepthJump) {
      reasons.add(CutReason.proximity);
    }
  }
  return reasons;
}

/// Cortes propuestos para `[window.startedUs, window.exclusiveEndUs)`.
///
/// Se eligen primero los marcadores de la persona ([markerUs]) y luego los
/// cambios con más motivos (en empate, el más temprano), siempre a ≥ 8 s de
/// otro corte y de los extremos. Después, cada tramo de más de 25 s se parte
/// en partes iguales.
List<ProposedCut> proposeCuts(
  List<FusionRecord> records,
  SessionWindow window, {
  List<int> markerUs = const [],
}) {
  final start = window.startedUs, end = window.exclusiveEndUs;
  int score(ProposedCut c) =>
      c.reasons.contains(CutReason.marker) ? 1000 : c.reasons.length;
  final candidates =
      <ProposedCut>[
        for (final at in markerUs) ProposedCut(at, const {CutReason.marker}),
        for (var i = 1; i < records.length; i++)
          if (changesBetween(records[i - 1], records[i]) case final r
              when r.isNotEmpty)
            ProposedCut(records[i].decisionUs, r),
      ]..sort((a, b) {
        final byScore = score(b).compareTo(score(a));
        return byScore != 0 ? byScore : a.atUs.compareTo(b.atUs);
      });
  final accepted = <ProposedCut>[];
  for (final c in candidates) {
    if (c.atUs - start < proposalMinimumUs ||
        end - c.atUs < proposalMinimumUs ||
        accepted.any((a) => (a.atUs - c.atUs).abs() < proposalMinimumUs)) {
      continue;
    }
    accepted.add(c);
  }
  accepted.sort((a, b) => a.atUs.compareTo(b.atUs));
  final result = <ProposedCut>[];
  var previous = start;
  for (final boundary in [...accepted.map((c) => c.atUs), end]) {
    final gap = boundary - previous;
    if (gap > proposalMaximumUs) {
      final parts = (gap / proposalMaximumUs).ceil();
      for (var k = 1; k < parts; k++) {
        result.add(
          ProposedCut(previous + (gap * k / parts).round(), const {
            CutReason.longSplit,
          }),
        );
      }
    }
    if (boundary != end) {
      result.add(accepted.firstWhere((c) => c.atUs == boundary));
    }
    previous = boundary;
  }
  return result;
}

/// Lo que la persona decidió sobre un corte propuesto.
enum CutDecision { pending, accepted, discarded }

class ReviewedCut {
  const ReviewedCut({
    required this.proposedUs,
    required this.finalUs,
    required this.decision,
  });
  final int proposedUs, finalUs;
  final CutDecision decision;
  bool get moved => finalUs != proposedUs;
}

class PlannedSegment {
  const PlannedSegment(this.startUs, this.endUs, this.origin);
  final int startUs, endUs;
  final SegmentOrigin origin;
}

/// Los segmentos que resultan de los cortes revisados. Un segmento es
/// `proposed_accepted` si sus dos bordes son cortes aceptados sin mover (o
/// los extremos de la sesión) y dentro no quedó ningún corte descartado; si
/// no, `proposed_edited`. Falla si queda algún corte pendiente o si los
/// cortes aceptados no están en orden dentro de la sesión.
List<PlannedSegment> planSegments(
  SessionWindow window,
  List<ReviewedCut> cuts,
) {
  if (cuts.any((c) => c.decision == CutDecision.pending)) {
    throw ArgumentError('Decide cada corte: aceptar, mover o descartar.');
  }
  final kept = cuts.where((c) => c.decision == CutDecision.accepted).toList();
  final start = window.startedUs, end = window.exclusiveEndUs;
  var previous = start;
  for (final c in kept) {
    if (c.finalUs <= previous || c.finalUs >= end) {
      throw ArgumentError(
        'Los cortes deben quedar en orden y dentro de la sesión.',
      );
    }
    previous = c.finalUs;
  }
  final bounds = [start, ...kept.map((c) => c.finalUs), end];
  final exact = [true, ...kept.map((c) => !c.moved), true];
  return [
    for (var i = 0; i + 1 < bounds.length; i++)
      PlannedSegment(
        bounds[i],
        bounds[i + 1],
        exact[i] &&
                exact[i + 1] &&
                !cuts.any(
                  (c) =>
                      c.decision == CutDecision.discarded &&
                      c.proposedUs > bounds[i] &&
                      c.proposedUs < bounds[i + 1],
                )
            ? SegmentOrigin.proposedAccepted
            : SegmentOrigin.proposedEdited,
      ),
  ];
}

/// Duración en segundos, para mostrar.
double durationSeconds(int startUs, int endUs) =>
    math.max(0, endUs - startUs) / 1e6;
