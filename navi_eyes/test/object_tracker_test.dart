import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/models/detected_object.dart';
import 'package:navi_eyes/services/mobility/object_proximity.dart';
import 'package:navi_eyes/services/mobility/object_tracker.dart';

import 'support/mobility_fixtures.dart';

const _person = Rect.fromLTRB(0.4, 0.3, 0.6, 0.8);

List<TrackedObject> _frame(
  ObjectTracker tracker,
  int milliseconds,
  List<DetectedObject> objects, {
  int generation = 1,
  List<ObjectProximity>? proximities,
}) => tracker.update(
  objects,
  timestamp: at(milliseconds),
  generation: generation,
  proximities: proximities,
);

/// Proximidad válida real: el estimador sobre un mapa uniforme de valor
/// [value] (robustLow 0, robustHigh 1) observado en [depthMs].
ObjectProximity _proximity(double value, int depthMs) =>
    const ObjectProximityEstimator().estimate(
      _person,
      depth: depthObservation(
        grid: gridWith(width: 20, height: 20, base: value),
        gridWidth: 20,
        gridHeight: 20,
        timestamp: at(depthMs),
      ),
      frameWidth: frameWidth,
      frameHeight: frameHeight,
      generation: 1,
      now: at(depthMs),
    );

Rect _scaled(Rect box, double areaFactor) {
  final side = math.sqrt(areaFactor);
  return Rect.fromCenter(
    center: box.center,
    width: box.width * side,
    height: box.height * side,
  );
}

void main() {
  test('una detección aislada no se confirma de inmediato', () {
    final tracker = ObjectTracker();
    final first = _frame(tracker, 0, [detected('person', _person)]).single;
    expect(first.hits, 1);
    expect(first.confirmed, isFalse);
    expect(_frame(tracker, 400, []), isEmpty);
    expect(_frame(tracker, 800, []), isEmpty);
  });

  test('detección persistente conserva su trackId y se confirma', () {
    final tracker = ObjectTracker();
    final results = [
      for (var i = 0; i < 3; i++)
        _frame(tracker, i * 400, [
          detected('person', _person.shift(Offset(0.01 * i, 0.005 * i))),
        ]).single,
    ];
    expect(results.map((r) => r.trackId).toSet(), hasLength(1));
    expect(results.map((r) => r.confirmed), [false, false, true]);
    expect(results.last.hits, 3);
    expect(results.last.firstSeen, at(0));
  });

  test('dos objetos de la misma clase no intercambian identificadores', () {
    final tracker = ObjectTracker();
    const a = Rect.fromLTRB(0.30, 0.3, 0.50, 0.9);
    const b = Rect.fromLTRB(0.45, 0.3, 0.65, 0.9);
    final first = _frame(tracker, 0, [
      detected('person', a),
      detected('person', b),
    ]);
    // Siguiente frame: orden invertido y ambos se desplazan un poco.
    final second = _frame(tracker, 400, [
      detected('person', b.shift(const Offset(0.02, 0))),
      detected('person', a.shift(const Offset(-0.02, 0))),
    ]);
    expect(second[0].trackId, first[1].trackId);
    expect(second[1].trackId, first[0].trackId);
  });

  test('otra clase en la misma caja recibe otro identificador', () {
    final tracker = ObjectTracker();
    final person = _frame(tracker, 0, [detected('person', _person)]).single;
    final chair = _frame(tracker, 400, [detected('chair', _person)]).single;
    expect(chair.trackId, isNot(person.trackId));
    expect(chair.hits, 1);
  });

  test('pérdida breve se tolera; pérdida larga caduca el track', () {
    final tracker = ObjectTracker();
    final id = _frame(tracker, 0, [detected('person', _person)]).single.trackId;
    _frame(tracker, 400, []);
    final recovered = _frame(tracker, 800, [
      detected('person', _person),
    ]).single;
    expect(recovered.trackId, id);
    expect(recovered.hits, 2);

    // Más de maxMissedFrames (3) frames sin asociación.
    for (var i = 1; i <= 4; i++) {
      _frame(tracker, 800 + i * 100, []);
    }
    expect(tracker.activeTrackCount, 0);
    final reborn = _frame(tracker, 1300, [detected('person', _person)]).single;
    expect(reborn.trackId, isNot(id));
    expect(reborn.confirmed, isFalse);
  });

  test(
    'track sin ver más de maxTrackAge caduca aunque falten pocos frames',
    () {
      final tracker = ObjectTracker();
      final id = _frame(tracker, 0, [
        detected('person', _person),
      ]).single.trackId;
      _frame(tracker, 1600, []);
      expect(tracker.activeTrackCount, 0);
      final next = _frame(tracker, 1900, [detected('person', _person)]).single;
      expect(next.trackId, isNot(id));
    },
  );

  test(
    'reinicio por sesión nueva o reset explícito; ids nunca se reutilizan',
    () {
      final tracker = ObjectTracker();
      final ids = <int>[];
      for (var i = 0; i < 3; i++) {
        ids.add(
          _frame(tracker, i * 400, [
            detected('person', _person),
          ]).single.trackId,
        );
      }
      final newSession = _frame(tracker, 1200, [
        detected('person', _person),
      ], generation: 2).single;
      expect(newSession.trackId, greaterThan(ids.last));
      expect(newSession.confirmed, isFalse);
      expect(newSession.hits, 1);

      tracker.reset();
      expect(tracker.activeTrackCount, 0);
      final afterReset = _frame(tracker, 1600, [
        detected('person', _person),
      ], generation: 2).single;
      expect(afterReset.trackId, greaterThan(newSession.trackId));
    },
  );

  test('flujo discontinuo (salto grande o tiempo hacia atrás) reinicia', () {
    final tracker = ObjectTracker();
    final id = _frame(tracker, 0, [detected('person', _person)]).single.trackId;
    final afterGap = _frame(tracker, 2500, [
      detected('person', _person),
    ]).single;
    expect(afterGap.trackId, isNot(id));
    final backwards = _frame(tracker, 2000, [
      detected('person', _person),
    ]).single;
    expect(backwards.trackId, isNot(afterGap.trackId));
  });

  test('sin observaciones no produce tracks y caduca los existentes', () {
    final tracker = ObjectTracker();
    expect(_frame(tracker, 0, []), isEmpty);
    _frame(tracker, 100, [detected('person', _person)]);
    expect(tracker.activeTrackCount, 1);
    for (var i = 2; i <= 5; i++) {
      expect(_frame(tracker, i * 100, []), isEmpty);
    }
    expect(tracker.activeTrackCount, 0);
  });

  group('tendencia de área', () {
    TrackedObject run(List<double> factors, {int stepMs = 300, Rect? base}) {
      final tracker = ObjectTracker();
      late TrackedObject last;
      for (var i = 0; i < factors.length; i++) {
        last = _frame(tracker, i * stepMs, [
          detected('person', _scaled(base ?? _person, factors[i])),
        ]).single;
      }
      return last;
    }

    test('área creciente: acercamiento estimado', () {
      final trend = run([1, 1.3, 1.69, 2.197]).areaTrend;
      expect(trend.direction, TrendDirection.approachingEstimate);
      expect(trend.reason, TrendReason.estimated);
      expect(trend.ratePerSecond, closeTo(math.log(1.3) / 0.3, 1e-6));
      expect(trend.sampleCount, 4);
    });

    test('área decreciente: alejamiento estimado', () {
      expect(
        run([2.197, 1.69, 1.3, 1]).areaTrend.direction,
        TrendDirection.recedingEstimate,
      );
    });

    test('área estable: sin tendencia fiable', () {
      final trend = run([1, 1.01, 0.99, 1]).areaTrend;
      expect(trend.direction, TrendDirection.noReliableTrend);
      expect(trend.reason, TrendReason.belowThreshold);
    });

    test('pocas muestras o intervalo corto: sin tendencia fiable', () {
      expect(run([1, 1.5]).areaTrend.reason, TrendReason.insufficientSamples);
      final short = run([1, 1.3, 1.69], stepMs: 100).areaTrend;
      expect(short.direction, TrendDirection.noReliableTrend);
      expect(short.reason, TrendReason.insufficientSpan);
    });

    test('cajas recortadas por el borde no aportan muestras', () {
      const touchingBottom = Rect.fromLTRB(0.4, 0.5, 0.6, 1);
      final tracker = ObjectTracker();
      late TrackedObject last;
      for (var i = 0; i < 4; i++) {
        last = _frame(tracker, i * 300, [
          detected(
            'person',
            Rect.fromLTRB(
              touchingBottom.left - 0.02 * i,
              touchingBottom.top - 0.02 * i,
              touchingBottom.right + 0.02 * i,
              1,
            ),
          ),
        ]).single;
      }
      expect(last.areaTrend.reason, TrendReason.insufficientSamples);
      expect(last.areaTrend.sampleCount, 0);
    });
  });

  group('tendencia de proximidad', () {
    test('proximidades válidas crecientes: acercamiento estimado', () {
      final tracker = ObjectTracker();
      late TrackedObject last;
      final values = [0.3, 0.5, 0.7];
      for (var i = 0; i < values.length; i++) {
        last = _frame(
          tracker,
          i * 1000,
          [detected('person', _person)],
          proximities: [_proximity(values[i], i * 1000)],
        ).single;
      }
      expect(last.proximityTrend.direction, TrendDirection.approachingEstimate);
      expect(last.proximityTrend.ratePerSecond, closeTo(0.2, 1e-6));
    });

    test('proximidades decrecientes: alejamiento estimado', () {
      final tracker = ObjectTracker();
      late TrackedObject last;
      for (var i = 0; i < 3; i++) {
        last = _frame(
          tracker,
          i * 1000,
          [detected('person', _person)],
          proximities: [_proximity(0.8 - 0.2 * i, i * 1000)],
        ).single;
      }
      expect(last.proximityTrend.direction, TrendDirection.recedingEstimate);
    });

    test('la misma observación Depth repetida cuenta una sola vez', () {
      final tracker = ObjectTracker();
      final shared = _proximity(0.5, 0);
      late TrackedObject last;
      for (var i = 0; i < 4; i++) {
        last = _frame(
          tracker,
          i * 400,
          [detected('person', _person)],
          proximities: [shared],
        ).single;
      }
      expect(last.proximityTrend.sampleCount, 1);
      expect(last.proximityTrend.reason, TrendReason.insufficientSamples);
    });

    test('proximidades inválidas se ignoran', () {
      final tracker = ObjectTracker();
      late TrackedObject last;
      for (var i = 0; i < 3; i++) {
        last = _frame(
          tracker,
          i * 1000,
          [detected('person', _person)],
          proximities: const [
            ObjectProximity.invalid(ProximityStatus.degenerateDepth),
          ],
        ).single;
      }
      expect(last.proximityTrend.direction, TrendDirection.noReliableTrend);
      expect(last.proximityTrend.sampleCount, 0);
    });

    test('proximidades desalineadas con las detecciones se rechazan', () {
      expect(
        () => _frame(ObjectTracker(), 0, [
          detected('person', _person),
        ], proximities: const []),
        throwsArgumentError,
      );
    });
  });

  test('boxIou', () {
    expect(boxIou(_person, _person), closeTo(1, 1e-9));
    expect(boxIou(_person, _person.shift(const Offset(0.5, 0))), 0);
    expect(
      boxIou(const Rect.fromLTRB(0, 0, 2, 1), const Rect.fromLTRB(1, 0, 3, 1)),
      closeTo(1 / 3, 1e-9),
    );
  });
}
