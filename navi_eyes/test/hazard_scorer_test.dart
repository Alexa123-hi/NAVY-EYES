import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/config/detection_class_filter.dart';
import 'package:navi_eyes/services/hazard/hazard_scorer.dart';
import 'package:navi_eyes/services/mobility/mobility_perception.dart';
import 'package:navi_eyes/services/mobility/object_proximity.dart';
import 'package:navi_eyes/services/mobility/object_tracker.dart';
import 'package:navi_eyes/services/mobility/walking_corridor.dart';

import 'support/mobility_fixtures.dart';

const _scorer = HazardScorer();
const _box = Rect.fromLTRB(0.4, 0.5, 0.6, 0.9);

const _noTrend = TrendEstimate.none(TrendReason.insufficientSamples, 0);
const _stable = TrendEstimate(
  direction: TrendDirection.noReliableTrend,
  reason: TrendReason.belowThreshold,
  sampleCount: 4,
  ratePerSecond: 0.01,
);
const _approaching = TrendEstimate(
  direction: TrendDirection.approachingEstimate,
  reason: TrendReason.estimated,
  sampleCount: 4,
  ratePerSecond: 0.5,
);
const _receding = TrendEstimate(
  direction: TrendDirection.recedingEstimate,
  reason: TrendReason.estimated,
  sampleCount: 4,
  ratePerSecond: -0.5,
);

/// Proximidad válida real: estimador sobre un mapa uniforme de valor [value].
ObjectProximity _proximity(double value) =>
    const ObjectProximityEstimator().estimate(
      _box,
      depth: depthObservation(
        grid: gridWith(width: 20, height: 20, base: value),
        gridWidth: 20,
        gridHeight: 20,
      ),
      frameWidth: frameWidth,
      frameHeight: frameHeight,
      generation: 1,
      now: epoch,
    );

CorridorOverlap _corridor(double boxFraction, {required bool contact}) =>
    CorridorOverlap(
      boxFraction: boxFraction,
      corridorFraction: boxFraction / 5,
      contactInCorridor: contact,
    );

final _inPath = _corridor(1, contact: true);
final _outside = _corridor(0, contact: false);

MobilityObject _object({
  String label = 'car',
  bool confirmed = true,
  ObjectProximity? proximity,
  CorridorOverlap? corridor,
  TrendEstimate areaTrend = _noTrend,
  TrendEstimate proximityTrend = _noTrend,
  int trackId = 7,
}) => MobilityObject(
  track: TrackedObject(
    trackId: trackId,
    object: detected(label, _box),
    confirmed: confirmed,
    hits: confirmed ? 3 : 1,
    firstSeen: epoch,
    areaTrend: areaTrend,
    proximityTrend: proximityTrend,
  ),
  proximity: proximity ?? _proximity(0.9),
  corridor: corridor ?? _inPath,
);

HazardFactorContribution _factor(HazardAssessment a, HazardFactor factor) =>
    a.factors.singleWhere((f) => f.factor == factor);

void main() {
  test('1. objeto relevante, próximo, confirmado y en el corredor: danger', () {
    final a = _scorer.assess(_object());
    expect(a.status, HazardStatus.evaluated);
    expect(a.level, HazardLevel.danger);
    expect(a.classGroup, HazardClassGroup.motorVehicle);
    // 0,9 × (0,5·0,9 + 0,4·1) / 0,9 — la tendencia falta y se excluye.
    expect(a.score, closeTo(0.85, 1e-6));
    expect(a.scoreLow, closeTo(0.765, 1e-6));
    expect(a.scoreHigh, closeTo(0.855, 1e-6));
    expect(a.missingWeight, closeTo(0.1, 1e-6));
    expect(a.trackId, 7);
    expect(a.label, 'car');
  });

  test('2. objeto relevante lejano: informational', () {
    final a = _scorer.assess(
      _object(
        proximity: _proximity(0.1),
        corridor: _corridor(0.3, contact: true),
      ),
    );
    expect(a.level, HazardLevel.informational);
    expect(a.score, lessThan(0.35));
    expect(a.scoreHigh, lessThan(0.6));
  });

  test('3. próximo fuera del corredor (medición válida) no es danger', () {
    final car = _scorer.assess(_object(corridor: _outside));
    final chair = _scorer.assess(_object(label: 'chair', corridor: _outside));
    expect(car.level, HazardLevel.caution);
    expect(car.score, closeTo(0.45, 1e-6));
    expect(chair.level, HazardLevel.informational);
    expect(_factor(car, HazardFactor.corridor).value, 0);
    expect(
      car.uncertainties,
      isNot(contains(HazardUncertainty.corridorUnavailable)),
    );
  });

  test('4. objeto no confirmado no se evalúa', () {
    final a = _scorer.assess(_object(confirmed: false));
    expect(a.status, HazardStatus.unconfirmed);
    expect(a.level, isNull);
    expect(a.score, isNull);
    expect(a.scoreLow, isNull);
    expect(a.scoreHigh, isNull);
  });

  test('5. profundidad ausente: no inventa proximidad ni declara seguro', () {
    final a = _scorer.assess(
      _object(
        proximity: const ObjectProximity.invalid(ProximityStatus.unavailable),
      ),
    );
    expect(_factor(a, HazardFactor.proximity).used, isFalse);
    expect(_factor(a, HazardFactor.proximity).value, isNull);
    expect(a.proximityStatus, ProximityStatus.unavailable);
    expect(a.uncertainties, contains(HazardUncertainty.proximityUnavailable));
    // Estimación solo con el corredor, pero sin proximidad no hay danger.
    expect(a.score, closeTo(0.9, 1e-6));
    expect(a.level, HazardLevel.caution);
    expect(
      a.uncertainties,
      contains(HazardUncertainty.insufficientEvidenceForDanger),
    );
    expect(a.scoreLow, closeTo(0.36, 1e-6));
    expect(a.scoreHigh, closeTo(0.9, 1e-6));
  });

  test('6. profundidad obsoleta o frameMismatch: mismo tratamiento', () {
    for (final status in [
      ProximityStatus.stale,
      ProximityStatus.frameMismatch,
      ProximityStatus.otherGeneration,
      ProximityStatus.degenerateDepth,
      ProximityStatus.insufficientCells,
    ]) {
      final a = _scorer.assess(
        _object(proximity: ObjectProximity.invalid(status)),
      );
      expect(a.proximityStatus, status);
      expect(a.level, isNot(HazardLevel.danger), reason: '$status');
      expect(_factor(a, HazardFactor.proximity).used, isFalse);
    }
  });

  test('7. corredor inválido no equivale a «fuera del camino»', () {
    const invalid = CorridorOverlap.invalid(CorridorOverlapIssue.degenerateBox);
    final a = _scorer.assess(_object(corridor: invalid));
    expect(a.status, HazardStatus.evaluated);
    expect(a.corridorIssue, CorridorOverlapIssue.degenerateBox);
    expect(_factor(a, HazardFactor.corridor).value, isNull);
    expect(a.uncertainties, contains(HazardUncertainty.corridorUnavailable));
    // Fuera del corredor (medido) daría 0,45; inválido no baja la estimación.
    expect(a.score, closeTo(0.81, 1e-6));
    expect(a.level, HazardLevel.caution);
    expect(
      a.uncertainties,
      contains(HazardUncertainty.insufficientEvidenceForDanger),
    );

    final both = _scorer.assess(
      _object(
        corridor: invalid,
        proximity: const ObjectProximity.invalid(ProximityStatus.degenerateBox),
      ),
    );
    expect(both.status, HazardStatus.invalidObject);
    expect(both.level, isNull);
  });

  test('8. tendencia no fiable se excluye; estable medida aporta 0,5', () {
    final unreliable = _scorer.assess(_object());
    expect(_factor(unreliable, HazardFactor.trend).used, isFalse);
    expect(
      unreliable.uncertainties,
      contains(HazardUncertainty.trendUnavailable),
    );

    final stable = _scorer.assess(_object(areaTrend: _stable));
    expect(_factor(stable, HazardFactor.trend).value, 0.5);

    final conflict = _scorer.assess(
      _object(proximityTrend: _approaching, areaTrend: _receding),
    );
    expect(_factor(conflict, HazardFactor.trend).used, isFalse);
    expect(conflict.uncertainties, contains(HazardUncertainty.trendConflict));
    expect(conflict.score, unreliable.score);
  });

  test('9. clase de bajo riesgo no se convierte en peligro', () {
    final full = _scorer.assess(
      _object(label: 'cup', proximity: _proximity(1), areaTrend: _approaching),
    );
    expect(full.level, HazardLevel.informational);
    final missing = _scorer.assess(
      _object(
        label: 'knife',
        proximity: const ObjectProximity.invalid(ProximityStatus.unavailable),
        corridor: const CorridorOverlap.invalid(
          CorridorOverlapIssue.degenerateBox,
        ),
      ),
    );
    // `knife` es potentialHazard en el filtro, pero como obstáculo es pequeño.
    expect(missing.classGroup, HazardClassGroup.smallObject);
    expect(missing.level, HazardLevel.informational);
    expect(missing.scoreHigh, closeTo(0.15, 1e-6));
  });

  test('10. empeorar un factor sin cambiar los demás sube el riesgo', () {
    double score(MobilityObject o) => _scorer.assess(o).score!;
    expect(
      score(_object(proximity: _proximity(0.9))),
      greaterThan(score(_object(proximity: _proximity(0.5)))),
    );
    expect(
      score(_object(corridor: _corridor(0.6, contact: true))),
      greaterThan(score(_object(corridor: _corridor(0.6, contact: false)))),
    );
    expect(
      score(_object(proximityTrend: _approaching)),
      greaterThan(score(_object(proximityTrend: _stable))),
    );
    expect(
      score(_object(proximityTrend: _stable)),
      greaterThan(score(_object(proximityTrend: _receding))),
    );
    expect(
      score(_object(label: 'car')),
      greaterThan(score(_object(label: 'person'))),
    );
  });

  test('11. puntuaciones y cotas siempre en [0,1] y ordenadas', () {
    final proximities = [
      for (final v in [0.0, 0.3, 1.0]) _proximity(v),
      const ObjectProximity.invalid(ProximityStatus.stale),
    ];
    final corridors = [
      _outside,
      _corridor(0.5, contact: false),
      _inPath,
      const CorridorOverlap.invalid(CorridorOverlapIssue.degenerateBox),
    ];
    final trends = [_noTrend, _stable, _approaching, _receding];
    var count = 0;
    for (final label in ['car', 'person', 'cup', 'unknown thing']) {
      for (final proximity in proximities) {
        for (final corridor in corridors) {
          for (final trend in trends) {
            final a = _scorer.assess(
              _object(
                label: label,
                proximity: proximity,
                corridor: corridor,
                proximityTrend: trend,
              ),
            );
            expect(a.scoreLow, inInclusiveRange(0, 1));
            expect(a.scoreHigh, inInclusiveRange(0, 1));
            expect(a.scoreLow! <= a.scoreHigh! + 1e-12, isTrue);
            if (a.score case final score?) {
              expect(score, inInclusiveRange(0, 1));
              expect(score >= a.scoreLow! - 1e-12, isTrue);
              expect(score <= a.scoreHigh! + 1e-12, isTrue);
            }
            count++;
          }
        }
      }
    }
    expect(count, 256);
  });

  test('12. misma entrada, mismo resultado', () {
    final object = _object(areaTrend: _approaching);
    final a = _scorer.assess(object);
    final b = _scorer.assess(object);
    expect(b.level, a.level);
    expect(b.score, a.score);
    expect(b.scoreLow, a.scoreLow);
    expect(b.scoreHigh, a.scoreHigh);
    expect(b.uncertainties, a.uncertainties);
    expect(
      b.factors.map((f) => (f.factor, f.value)),
      a.factors.map((f) => (f.factor, f.value)),
    );
  });

  group('13. snapshot vacío y entradas inválidas', () {
    test('snapshot vacío', () {
      final snapshot = MobilitySnapshot(
        generation: 1,
        timestamp: epoch,
        objects: const [],
        corridor: const CorridorSemantics.invalid(
          CorridorSemanticsStatus.unavailable,
        ),
      );
      expect(_scorer.assessSnapshot(snapshot), isEmpty);
      expect(hazardTechnicalSummary(const []), 'Riesgo (F4): sin objetos');
    });

    test('sin ningún dato espacial: solo cota de peor caso', () {
      MobilityObject blind(String label) => _object(
        label: label,
        proximity: const ObjectProximity.invalid(ProximityStatus.unavailable),
        corridor: const CorridorOverlap.invalid(
          CorridorOverlapIssue.degenerateBox,
        ),
      );
      final car = _scorer.assess(blind('car'));
      expect(car.score, isNull);
      expect(car.uncertainties, contains(HazardUncertainty.noSpatialEvidence));
      expect(car.level, HazardLevel.caution);
      expect(car.scoreLow, 0);
      expect(car.scoreHigh, closeTo(0.9, 1e-6));
      final dog = _scorer.assess(blind('dog'));
      expect(dog.level, HazardLevel.informational);
      expect(dog.uncertainties, contains(HazardUncertainty.noSpatialEvidence));
    });

    test('etiqueta fuera de la tabla se marca, no se oculta', () {
      final a = _scorer.assess(_object(label: 'unknown thing'));
      expect(a.classGroup, isNull);
      expect(a.classWeight, 0.3);
      expect(a.uncertainties, contains(HazardUncertainty.unmappedClass));
    });

    test('toda clase que el filtro no descarta tiene grupo explícito', () {
      final unmapped = [
        for (final entry in DetectionClassFilter.metadata.entries)
          if (entry.value.decision != DetectionClassDecision.ignore &&
              !defaultHazardClassGroups.containsKey(entry.key))
            entry.key,
      ];
      expect(unmapped, isEmpty);
      expect(
        defaultHazardGroupWeights.keys.toSet(),
        HazardClassGroup.values.toSet(),
      );
    });
  });

  test('integración: snapshot real de MobilityPerception', () {
    final perception = MobilityPerception();
    final depth = depthObservation(
      grid: gridWith(
        width: 20,
        height: 20,
        region: const Rect.fromLTRB(0.35, 0.6, 0.65, 1),
      ),
      gridWidth: 20,
      gridHeight: 20,
      robustLow: 0.1,
      robustHigh: 0.9,
    );
    late MobilitySnapshot snapshot;
    late List<HazardAssessment> first;
    for (var i = 0; i < 3; i++) {
      snapshot = perception.update(
        objects: [
          detected('car', const Rect.fromLTRB(0.4, 0.6, 0.6, 1)),
          detected('cup', const Rect.fromLTRB(0.05, 0.1, 0.15, 0.2)),
        ],
        frameWidth: frameWidth,
        frameHeight: frameHeight,
        generation: 1,
        timestamp: at(i * 400),
        depth: depth,
      );
      if (i == 0) first = _scorer.assessSnapshot(snapshot);
    }
    expect(first.map((a) => a.status), everyElement(HazardStatus.unconfirmed));
    final hazards = _scorer.assessSnapshot(snapshot);
    expect(hazards.map((a) => a.trackId), [
      for (final o in snapshot.objects) o.track.trackId,
    ]);
    expect(hazards[0].level, HazardLevel.danger);
    expect(hazards[1].level, HazardLevel.informational);
    final summary = hazardTechnicalSummary(hazards);
    expect(summary, contains('car · danger'));
    expect(summary, contains('falta trend'));
  });
}
