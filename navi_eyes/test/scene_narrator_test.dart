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
  bool? inPath,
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
  // Lo del centro pisa el corredor de marcha; lo de los lados, no.
  corridor: CorridorOverlap(
    boxFraction: 0,
    corridorFraction: 0,
    contactInCorridor: inPath ?? (box.center.dx > 0.33 && box.center.dx < 0.67),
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
    // El perro a un lado no se narra: solo si preguntan qué hay.
    expect(text, 'Al frente: persona cerca. A tu izquierda: silla.');
  });

  test('personas, animales y vehículos a un lado no se narran', () {
    expect(
      _narrate(SceneNarrator(), [
        _object('person', _left, trackId: 1),
        _object('cat', _right, trackId: 2),
        _object('car', _right.shift(const Offset(0, 0.05)), trackId: 3),
      ], 0),
      isNull,
    );
    // Al frente pero fuera del corredor (más allá del camino): tampoco.
    expect(
      _narrate(SceneNarrator(), [
        _object('person', _center, trackId: 4, inPath: false),
      ], 0),
      isNull,
    );
  });

  test('agrupa la misma clase y lado con plural', () {
    final text = _narrate(SceneNarrator(), [
      _object('person', _left, trackId: 1),
      _object('person', _left.shift(const Offset(0.02, 0)), trackId: 2),
      _object('truck', _center, trackId: 3),
      _object('truck', _center.shift(const Offset(0.02, 0)), trackId: 4),
    ], 0);
    expect(text, 'Al frente: 2 camiones.');
  });

  test('no cuenta objetos sin confirmar', () {
    final narrator = SceneNarrator();
    expect(
      _narrate(narrator, [_object('person', _center, confirmed: false)], 0),
      isNull,
    );
  });

  test('en el trayecto no cuenta objetos pequeños (solo si se pregunta)', () {
    final narrator = SceneNarrator();
    final text = _narrate(narrator, [
      _object('laptop', _center, trackId: 1),
      _object('person', _center.shift(const Offset(0.01, 0)), trackId: 2),
      _object('cell phone', _right, trackId: 3),
    ], 0);
    expect(text, 'Al frente: persona.');
    // Solo objetos pequeños o que se cargan: no dice nada.
    expect(
      _narrate(SceneNarrator(), [
        _object('cup', _center, trackId: 4),
        _object('backpack', _right, trackId: 5),
      ], 0),
      isNull,
    );
  });

  test('P3 (muebles de interiores): solo en el camino y cerca', () {
    // Lejos o a un lado: no se nombra.
    expect(
      _narrate(SceneNarrator(), [_object('bed', _center, trackId: 1)], 0),
      isNull,
    );
    // En el camino y cerca: sí.
    final inPath = MobilityObject(
      track: _object('bed', _center, trackId: 2).track,
      proximity: _object('bed', _center, proximity: 0.9).proximity,
      corridor: const CorridorOverlap(
        boxFraction: 1,
        corridorFraction: 0.3,
        contactInCorridor: true,
      ),
    );
    expect(_narrate(SceneNarrator(), [inPath], 0), 'Al frente: cama cerca.');
  });

  test('lo que importa para moverse', () {
    for (final label in [
      'person',
      'car',
      'motorcycle',
      'bus',
      'bicycle',
      'dog',
      'traffic light',
      'stop sign',
      'chair',
      'bench',
      'fire hydrant',
    ]) {
      expect(isMobilityRelevant(label), isTrue, reason: label);
    }
    for (final label in [
      'cup',
      'bottle',
      'laptop',
      'cell phone',
      'book',
      'tv',
      'backpack',
      'handbag',
    ]) {
      expect(isMobilityRelevant(label), isFalse, reason: label);
    }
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
