import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/services/hazard/hazard_scorer.dart';
import 'package:navi_eyes/services/hazard/scene_narrator.dart';
import 'package:navi_eyes/services/mobility/mobility_perception.dart';
import 'package:navi_eyes/services/mobility/object_proximity.dart';
import 'package:navi_eyes/services/mobility/object_tracker.dart';
import 'package:navi_eyes/services/mobility/walking_corridor.dart';

import 'support/mobility_fixtures.dart';

const _noTrend = TrendEstimate.none(TrendReason.insufficientSamples, 0);
const _center = Rect.fromLTRB(0.4, 0.4, 0.6, 0.8);
const _left = Rect.fromLTRB(0.05, 0.4, 0.25, 0.8);
const _right = Rect.fromLTRB(0.75, 0.4, 0.95, 0.8);

MobilityObject _object(
  String label,
  Rect box, {
  int trackId = 1,
  bool confirmed = true,
  double proximity = 0.3,
}) => MobilityObject(
  track: TrackedObject(
    trackId: trackId,
    object: detected(label, box),
    confirmed: confirmed,
    hits: confirmed ? 3 : 1,
    firstSeen: epoch,
    areaTrend: _noTrend,
    proximityTrend: _noTrend,
  ),
  proximity: const ObjectProximityEstimator().estimate(
    box,
    depth: depthObservation(
      grid: gridWith(width: 20, height: 20, base: proximity),
      gridWidth: 20,
      gridHeight: 20,
    ),
    frameWidth: frameWidth,
    frameHeight: frameHeight,
    generation: 1,
    now: epoch,
  ),
  corridor: const CorridorOverlap(
    boxFraction: 0,
    corridorFraction: 0,
    contactInCorridor: false,
  ),
);

String? _narrate(
  SceneNarrator narrator,
  List<MobilityObject> objects,
  int milliseconds,
) {
  final snapshot = MobilitySnapshot(
    generation: 1,
    timestamp: at(milliseconds),
    objects: objects,
    corridor: const CorridorSemantics.invalid(
      CorridorSemanticsStatus.unavailable,
    ),
  );
  return narrator.evaluate(
    snapshot: snapshot,
    assessments: const HazardScorer().assessSnapshot(snapshot),
    now: at(milliseconds),
  );
}

void main() {
  test('cuenta lo que hay sin que se lo pidan, por lado', () {
    final text = _narrate(SceneNarrator(), [
      _object('chair', _left, trackId: 2),
      _object('person', _center, trackId: 1, proximity: 0.9),
      _object('dog', _right, trackId: 3),
    ], 0);
    expect(
      text,
      'Al frente: persona cerca. A tu izquierda: silla. A tu derecha: perro.',
    );
  });

  test('agrupa la misma clase y lado con plural', () {
    final text = _narrate(SceneNarrator(), [
      _object('person', _left, trackId: 1),
      _object('person', _left.shift(const Offset(0.02, 0)), trackId: 2),
      _object('truck', _center, trackId: 3),
      _object('truck', _center.shift(const Offset(0.02, 0)), trackId: 4),
    ], 0);
    expect(text, 'Al frente: 2 camiones. A tu izquierda: 2 personas.');
  });

  test('no cuenta objetos sin confirmar', () {
    final narrator = SceneNarrator();
    expect(
      _narrate(narrator, [_object('person', _center, confirmed: false)], 0),
      isNull,
    );
  });

  test('incluye objetos pequeños (portátil) después de los grandes', () {
    final text = _narrate(SceneNarrator(), [
      _object('laptop', _center, trackId: 1),
      _object('person', _center.shift(const Offset(0.01, 0)), trackId: 2),
      _object('cell phone', _right, trackId: 3),
    ], 0);
    expect(
      text,
      'Al frente: persona y computador portátil. A tu derecha: teléfono '
      'celular.',
    );
  });

  test('con la escena vacía calla: nunca dice que el camino está libre', () {
    final narrator = SceneNarrator();
    for (var i = 0; i < 10; i++) {
      expect(_narrate(narrator, const [], i * 5000), isNull);
    }
  });

  test('habla al cambiar la escena, respetando 4 s entre frases', () {
    final narrator = SceneNarrator();
    final person = _object('person', _center);
    final chair = _object('chair', _left, trackId: 2);
    expect(_narrate(narrator, [person], 0), isNotNull);
    expect(_narrate(narrator, [person], 2000), isNull);
    // Cambia la escena, pero aún no pasan 4 s.
    expect(_narrate(narrator, [person, chair], 3000), isNull);
    expect(
      _narrate(narrator, [person, chair], 4000),
      'Al frente: persona. A tu izquierda: silla.',
    );
  });

  test('si nada cambia, lo repite cada 15 s', () {
    final narrator = SceneNarrator();
    final person = _object('person', _center);
    expect(_narrate(narrator, [person], 0), isNotNull);
    expect(_narrate(narrator, [person], 10000), isNull);
    expect(_narrate(narrator, [person], 15000), 'Al frente: persona.');
  });

  test('tras un aviso de peligro espera su turno', () {
    final narrator = SceneNarrator()..markSpoken(at(0));
    expect(_narrate(narrator, [_object('person', _center)], 1000), isNull);
    expect(_narrate(narrator, [_object('person', _center)], 4000), isNotNull);
  });

  test('frase breve: como mucho 3 elementos por lado', () {
    final labels = ['person', 'chair', 'dog', 'bench', 'bicycle', 'car'];
    final objects = [
      for (var i = 0; i < labels.length; i++)
        _object(labels[i], _center.shift(Offset(0, i * 0.01)), trackId: i + 1),
    ];
    final text = _narrate(SceneNarrator(), objects, 0)!;
    expect(','.allMatches(text).length + ' y '.allMatches(text).length, 2);
    // Los de mayor riesgo primero: el automóvil no se queda fuera.
    expect(text, contains('automóvil'));
  });
}
