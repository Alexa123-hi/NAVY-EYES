import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/models/depth_observation.dart';
import 'package:navi_eyes/services/depth/depth_analysis_service.dart';
import 'package:navi_eyes/services/depth/depth_grid.dart';
import 'package:navi_eyes/services/depth/depth_inference_bridge.dart';
import 'package:navi_eyes/services/depth/depth_summary.dart';
import 'package:navi_eyes/services/mobility/object_proximity.dart';

import 'support/mobility_fixtures.dart';

const _estimator = ObjectProximityEstimator();

ObjectProximity _estimate(
  Rect box,
  DepthObservation? depth, {
  ObjectProximityEstimator estimator = _estimator,
  int width = frameWidth,
  int height = frameHeight,
  int generation = 1,
  DateTime? now,
}) => estimator.estimate(
  box,
  depth: depth,
  frameWidth: width,
  frameHeight: height,
  generation: generation,
  now: now ?? at(500),
);

void main() {
  group('downsampleDepthMap', () {
    test('media por bloques, bordes parciales y NaN invalida la celda', () {
      final full = downsampleDepthMap(
        Float32List.fromList([1, 2, 3, 4, 5, 6, 7, 8]),
        width: 4,
        height: 2,
        factor: 2,
      );
      expect((full.width, full.height), (2, 1));
      expect(full.values, [3.5, 5.5]);

      final partial = downsampleDepthMap(
        Float32List.fromList([1, 2, 3]),
        width: 3,
        height: 1,
        factor: 2,
      );
      expect(partial.values, [1.5, 3]);

      final withNaN = downsampleDepthMap(
        Float32List.fromList([1, double.nan, 3, 4]),
        width: 4,
        height: 1,
        factor: 2,
      );
      expect(withNaN.values[0].isNaN, isTrue);
      expect(withNaN.values[1], 3.5);
    });

    test('rechaza dimensiones incoherentes', () {
      expect(
        () => downsampleDepthMap(Float32List(5), width: 2, height: 2),
        throwsStateError,
      );
    });
  });

  group('servicio Depth', () {
    test(
      'adjunta un mapa reducido 98x74 con las dimensiones de la fuente',
      () async {
        final service = DepthAnalysisService(bridge: _UniformDepthBridge());
        final observation = await service.analyze(
          orientedRgb: Uint8List(2 * 3 * 3),
          width: 2,
          height: 3,
          generation: 4,
        );
        final grid = observation.grid!;
        expect((grid.width, grid.height), (98, 74));
        expect(grid.values, hasLength(98 * 74));
        expect((grid.sourceWidth, grid.sourceHeight), (2, 3));
        expect(grid.values.every((v) => v == 3), isTrue);
        await service.dispose();
      },
    );
  });

  group('ObjectProximityEstimator', () {
    test('región cercana dentro de la caja frente a otra fuera de ella', () {
      final depth = depthObservation(
        grid: gridWith(
          width: 20,
          height: 20,
          region: const Rect.fromLTRB(0.4, 0.6, 0.6, 1),
        ),
        gridWidth: 20,
        gridHeight: 20,
        robustLow: 0.1,
        robustHigh: 0.9,
      );
      final inside = _estimate(const Rect.fromLTRB(0.4, 0.6, 0.6, 1), depth);
      final outside = _estimate(const Rect.fromLTRB(0, 0, 0.3, 0.4), depth);
      expect(inside.status, ProximityStatus.valid);
      expect(inside.proximity, closeTo(1, 1e-6));
      expect(outside.status, ProximityStatus.valid);
      expect(outside.proximity, closeTo(0, 1e-6));
      expect(inside.depthTimestamp, epoch);
    });

    test('prioriza la mitad inferior de la caja (configurable)', () {
      final depth = depthObservation(
        grid: gridWith(
          width: 20,
          height: 20,
          region: const Rect.fromLTRB(0, 0.6, 1, 1),
        ),
        gridWidth: 20,
        gridHeight: 20,
        robustLow: 0.1,
        robustHigh: 0.9,
      );
      const box = Rect.fromLTRB(0.2, 0.2, 0.8, 1);
      final lower = _estimate(box, depth);
      final whole = _estimate(
        box,
        depth,
        estimator: const ObjectProximityEstimator(
          ObjectProximityConfig(lowerFraction: 1),
        ),
      );
      expect(lower.proximity, closeTo(1, 1e-6));
      expect(lower.sampledCells, 12 * 8);
      // Mitad lejana y mitad cercana: la mediana queda en el centro.
      expect(whole.proximity, closeTo(0.5, 1e-6));
      expect(whole.sampledCells, 12 * 16);
    });

    test('cajas en distintas zonas y tamaños leen su propia región', () {
      final grid = Float32List(20 * 20);
      for (var y = 0; y < 20; y++) {
        for (var x = 0; x < 20; x++) {
          grid[y * 20 + x] = (x + 0.5) / 20;
        }
      }
      final depth = depthObservation(grid: grid, gridWidth: 20, gridHeight: 20);
      final smallLeft = _estimate(
        const Rect.fromLTRB(0.05, 0.4, 0.15, 0.5),
        depth,
      );
      final largeRight = _estimate(const Rect.fromLTRB(0.6, 0.2, 1, 1), depth);
      expect(smallLeft.proximity, closeTo(0.1, 1e-6));
      expect(smallLeft.validCells, 2);
      expect(largeRight.proximity, closeTo(0.8, 1e-6));
      expect(largeRight.validCells, greaterThan(smallLeft.validCells));
    });

    test('cajas degeneradas o fuera del frame son inválidas', () {
      final depth = depthObservation(
        grid: gridWith(width: 20, height: 20),
        gridWidth: 20,
        gridHeight: 20,
      );
      for (final box in const [
        Rect.fromLTRB(0.5, 0.5, 0.5, 0.7),
        Rect.fromLTRB(0.2, 0.6, 0.4, 0.6),
        Rect.fromLTRB(-0.1, 0.2, 0.4, 0.6),
        Rect.fromLTRB(0.2, 0.2, 1.2, 0.6),
        Rect.fromLTRB(double.nan, 0.2, 0.4, 0.6),
      ]) {
        final result = _estimate(box, depth);
        expect(result.status, ProximityStatus.degenerateBox, reason: '$box');
        expect(result.proximity, isNull);
      }
    });

    test('caja sin celdas suficientes no inventa un valor', () {
      final depth = depthObservation(
        grid: gridWith(width: 20, height: 20),
        gridWidth: 20,
        gridHeight: 20,
      );
      final tiny = _estimate(
        const Rect.fromLTRB(0.501, 0.501, 0.502, 0.502),
        depth,
      );
      expect(tiny.status, ProximityStatus.insufficientCells);
      expect(tiny.sampledCells, 0);
      expect(tiny.proximity, isNull);
    });

    test('mapa uniforme no produce una proximidad neutral ficticia', () {
      final depth = depthObservation(
        grid: gridWith(width: 20, height: 20, base: 0.4),
        gridWidth: 20,
        gridHeight: 20,
        robustLow: 0.4,
        robustHigh: 0.4,
      );
      final result = _estimate(const Rect.fromLTRB(0.2, 0.2, 0.8, 0.8), depth);
      expect(result.status, ProximityStatus.degenerateDepth);
      expect(result.proximity, isNull);
      expect(result.medianInverseDepth, isNull);
    });

    test('sin observación o sin mapa reducido: unavailable', () {
      const box = Rect.fromLTRB(0.2, 0.2, 0.8, 0.8);
      expect(_estimate(box, null).status, ProximityStatus.unavailable);
      final withoutGrid = depthObservation(
        grid: Float32List(4),
        gridWidth: 2,
        gridHeight: 2,
        withGrid: false,
      );
      expect(_estimate(box, withoutGrid).status, ProximityStatus.unavailable);
    });

    test('píxeles inválidos (NaN) por encima del límite invalidan la caja', () {
      final grid = gridWith(width: 20, height: 20);
      // 3 de cada 4 celdas de la región inferior de la caja quedan en NaN.
      for (var y = 12; y < 20; y++) {
        for (var x = 4; x < 16; x++) {
          if ((x + y) % 4 != 0) grid[y * 20 + x] = double.nan;
        }
      }
      final depth = depthObservation(grid: grid, gridWidth: 20, gridHeight: 20);
      final result = _estimate(const Rect.fromLTRB(0.2, 0.2, 0.8, 1), depth);
      expect(result.status, ProximityStatus.insufficientCells);
      expect(result.validCells, lessThan(result.sampledCells / 2));
      expect(result.proximity, isNull);
    });

    test('dimensiones u orientación distintas del frame: frameMismatch', () {
      final depth = depthObservation(
        grid: gridWith(width: 20, height: 20),
        gridWidth: 20,
        gridHeight: 20,
        sourceWidth: frameHeight,
        sourceHeight: frameWidth,
      );
      final result = _estimate(const Rect.fromLTRB(0.2, 0.2, 0.8, 0.8), depth);
      expect(result.status, ProximityStatus.frameMismatch);
    });

    test('otra generación, observación vencida o del futuro', () {
      final depth = depthObservation(
        grid: gridWith(width: 20, height: 20),
        gridWidth: 20,
        gridHeight: 20,
      );
      const box = Rect.fromLTRB(0.2, 0.2, 0.8, 0.8);
      expect(
        _estimate(box, depth, generation: 2).status,
        ProximityStatus.otherGeneration,
      );
      expect(
        _estimate(box, depth, now: at(4001)).status,
        ProximityStatus.stale,
      );
      expect(_estimate(box, depth, now: at(4000)).isValid, isTrue);
      expect(
        _estimate(
          box,
          depth,
          now: epoch.subtract(const Duration(seconds: 1)),
        ).status,
        ProximityStatus.stale,
      );
    });

    test('la proximidad es relativa y acotada a [0,1], sin escala métrica', () {
      final depth = depthObservation(
        grid: gridWith(
          width: 20,
          height: 20,
          base: -5,
          region: const Rect.fromLTRB(0.5, 0, 1, 1),
          value: 50,
        ),
        gridWidth: 20,
        gridHeight: 20,
        robustLow: 0.1,
        robustHigh: 0.9,
      );
      final near = _estimate(const Rect.fromLTRB(0.6, 0.2, 0.9, 0.8), depth);
      final far = _estimate(const Rect.fromLTRB(0.1, 0.2, 0.4, 0.8), depth);
      expect(near.proximity, 1);
      expect(far.proximity, 0);
      // El valor crudo conserva las unidades del modelo, no metros.
      expect(near.medianInverseDepth, 50);
    });

    test(
      'ruta de producción: izquierda/arriba del mapa = izquierda/arriba de la caja',
      () {
        final values = Float32List(686 * 518);
        for (var y = 0; y < 518; y++) {
          for (var x = 0; x < 686; x++) {
            final nearLeft = x < 686 ~/ 3;
            final nearTop = y < 518 ~/ 4;
            values[y * 686 + x] = nearLeft || nearTop ? 5 : 1;
          }
        }
        final depth = observationFromDepthMap(
          values: values,
          width: 686,
          height: 518,
          generation: 1,
          timestamp: epoch,
          sourceWidth: frameWidth,
          sourceHeight: frameHeight,
        );
        expect((depth.grid!.width, depth.grid!.height), (98, 74));
        final left = _estimate(
          const Rect.fromLTRB(0.05, 0.4, 0.25, 0.9),
          depth,
        );
        final right = _estimate(
          const Rect.fromLTRB(0.75, 0.4, 0.95, 0.9),
          depth,
        );
        final top = _estimate(const Rect.fromLTRB(0.45, 0.02, 0.6, 0.2), depth);
        expect(left.proximity, closeTo(1, 1e-6));
        expect(right.proximity, closeTo(0, 1e-6));
        expect(top.proximity, closeTo(1, 1e-6));
      },
    );

    test('estimateAll conserva el orden y valida la observación una vez', () {
      final results = _estimator.estimateAll(
        const [
          Rect.fromLTRB(0.1, 0.1, 0.3, 0.3),
          Rect.fromLTRB(0.5, 0.5, 0.5, 0.9),
        ],
        depth: null,
        frameWidth: frameWidth,
        frameHeight: frameHeight,
        generation: 1,
        now: epoch,
      );
      expect(results.map((r) => r.status), [
        ProximityStatus.unavailable,
        ProximityStatus.unavailable,
      ]);
    });
  });
}

class _UniformDepthBridge implements DepthInferenceBridge {
  @override
  Future<void> initializeModel() async {}

  @override
  Future<DepthInferenceResult> runInference(Float32List input) async =>
      DepthInferenceResult(
        output: Float32List(depthOutputElementCount)
          ..fillRange(0, depthOutputElementCount, 3),
        inferenceMicros: 1,
      );

  @override
  Future<void> dispose() async {}
}
