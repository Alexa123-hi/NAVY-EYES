import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/models/depth_observation.dart';
import 'package:navi_eyes/models/detected_object.dart';
import 'package:navi_eyes/models/segmentation_observation.dart';
import 'package:navi_eyes/services/mobility/mobility_perception.dart';
import 'package:navi_eyes/services/mobility/object_proximity.dart';
import 'package:navi_eyes/services/mobility/walking_corridor.dart';

import 'support/mobility_fixtures.dart';

const _person = Rect.fromLTRB(0.4, 0.6, 0.6, 1);
const _sign = Rect.fromLTRB(0.42, 0.05, 0.58, 0.3);

MobilitySnapshot _update(
  MobilityPerception perception,
  int milliseconds, {
  List<DetectedObject>? objects,
  int generation = 1,
  DepthObservation? depth,
  SegmentationObservation? segmentation,
}) => perception.update(
  objects:
      objects ?? [detected('person', _person), detected('stop sign', _sign)],
  frameWidth: frameWidth,
  frameHeight: frameHeight,
  generation: generation,
  timestamp: at(milliseconds),
  depth: depth,
  segmentation: segmentation,
);

void main() {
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
  final segmentation = segmentationObservation(
    labels: labelsWith(base: keepIndex('sidewalk')),
  );

  test('combina proximidad, corredor y seguimiento por objeto', () {
    final perception = MobilityPerception();
    late MobilitySnapshot snapshot;
    final ids = <List<int>>[];
    for (var i = 0; i < 3; i++) {
      snapshot = _update(
        perception,
        i * 400,
        depth: depth,
        segmentation: segmentation,
      );
      ids.add([for (final o in snapshot.objects) o.track.trackId]);
    }
    expect(
      ids.map((frame) => frame.join(',')).toSet().length,
      1,
      reason: 'ids estables entre frames',
    );
    final person = snapshot.objects[0];
    final sign = snapshot.objects[1];
    expect(person.object.label, 'person');
    expect(person.track.confirmed, isTrue);
    expect(person.proximity.isValid, isTrue);
    expect(person.proximity.proximity, closeTo(1, 1e-6));
    expect(person.corridor.boxFraction, closeTo(1, 1e-9));
    expect(person.corridor.contactInCorridor, isTrue);
    expect(sign.proximity.proximity, closeTo(0, 1e-6));
    expect(sign.corridor.boxFraction, 0);
    expect(snapshot.corridor.isValid, isTrue);
    expect(snapshot.corridor.bands.first.surfaceFraction, closeTo(1, 1e-9));

    final summary = mobilityTechnicalSummary(snapshot);
    expect(summary, contains('2 objetos · 2 confirmados'));
    expect(summary, contains('person · prox 1.00 · corr 100% apoyo'));
    expect(summary, contains('Corredor cercano: superficie 100%'));
  });

  test('sin Depth ni SegFormer: estados explícitos y el seguimiento sigue', () {
    final perception = MobilityPerception();
    final first = _update(perception, 0);
    final second = _update(perception, 400);
    expect(
      first.objects.map((o) => o.proximity.status),
      everyElement(ProximityStatus.unavailable),
    );
    expect(first.corridor.status, CorridorSemanticsStatus.unavailable);
    expect(first.objects[0].corridor.valid, isTrue);
    expect(second.objects[0].track.trackId, first.objects[0].track.trackId);
    expect(
      mobilityTechnicalSummary(second),
      allOf(contains('prox unavailable'), contains('Corredor: unavailable')),
    );
  });

  test('cambio de sesión: reinicia tracks y rechaza observaciones previas', () {
    final perception = MobilityPerception();
    final before = _update(
      perception,
      0,
      depth: depth,
      segmentation: segmentation,
    );
    final after = _update(
      perception,
      400,
      generation: 2,
      depth: depth,
      segmentation: segmentation,
    );
    expect(
      after.objects[0].track.trackId,
      isNot(before.objects[0].track.trackId),
    );
    expect(after.objects[0].proximity.status, ProximityStatus.otherGeneration);
    expect(after.corridor.status, CorridorSemanticsStatus.otherGeneration);
  });

  test('reset explícito olvida los tracks', () {
    final perception = MobilityPerception();
    final before = _update(perception, 0);
    perception.reset();
    final after = _update(perception, 400);
    expect(
      after.objects[0].track.trackId,
      isNot(before.objects[0].track.trackId),
    );
    expect(after.objects[0].track.hits, 1);
  });

  test('frame sin detecciones y resumen técnico vacío', () {
    final perception = MobilityPerception();
    final snapshot = _update(perception, 0, objects: const []);
    expect(snapshot.objects, isEmpty);
    expect(mobilityTechnicalSummary(null), 'Movilidad: esperando detecciones');
    expect(mobilityTechnicalSummary(snapshot), contains('0 objetos'));
  });

  test('no altera las detecciones originales', () {
    final objects = [detected('person', _person)];
    final snapshot = _update(MobilityPerception(), 0, objects: objects);
    expect(snapshot.objects.single.object, same(objects.single));
  });
}
