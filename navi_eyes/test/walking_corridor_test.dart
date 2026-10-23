import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/models/segmentation_observation.dart';
import 'package:navi_eyes/services/mobility/walking_corridor.dart';
import 'package:navi_eyes/services/segmentation/segmentation_analysis_service.dart';
import 'package:navi_eyes/services/segmentation/segmentation_contract.dart';
import 'package:navi_eyes/services/segmentation/segmentation_inference_bridge.dart';

import 'support/mobility_fixtures.dart';

const _corridor = WalkingCorridor();

CorridorSemantics _semantics(
  SegmentationObservation? segmentation, {
  int generation = 1,
  DateTime? now,
  int width = frameWidth,
  int height = frameHeight,
}) => _corridor.semantics(
  segmentation: segmentation,
  frameWidth: width,
  frameHeight: height,
  generation: generation,
  now: now ?? at(500),
);

/// Fracción de [box] dentro del corredor por muestreo denso (referencia).
double _sampledBoxFraction(Rect box, WalkingCorridorConfig config) {
  const steps = 600;
  var inside = 0;
  for (var j = 0; j < steps; j++) {
    for (var i = 0; i < steps; i++) {
      final point = Offset(
        box.left + (i + 0.5) / steps * box.width,
        box.top + (j + 0.5) / steps * box.height,
      );
      if (config.contains(point)) inside++;
    }
  }
  return inside / (steps * steps);
}

void main() {
  group('intersección geométrica', () {
    test('caja inferior central queda dentro del corredor', () {
      final overlap = _corridor.overlap(const Rect.fromLTRB(0.4, 0.8, 0.6, 1));
      expect(overlap.valid, isTrue);
      expect(overlap.boxFraction, closeTo(1, 1e-9));
      expect(overlap.contactInCorridor, isTrue);
      expect(overlap.corridorFraction, closeTo(0.04 / 0.2115, 1e-9));
    });

    test('objeto en la parte superior queda fuera', () {
      final overlap = _corridor.overlap(const Rect.fromLTRB(0.4, 0, 0.6, 0.3));
      expect(overlap.valid, isTrue);
      expect(overlap.boxFraction, 0);
      expect(overlap.corridorFraction, 0);
      expect(overlap.contactInCorridor, isFalse);
    });

    test('centrado horizontalmente pero elevado no es «en el camino»', () {
      // P. ej. un letrero: centro horizontal, pero por encima del corredor.
      final overlap = _corridor.overlap(
        const Rect.fromLTRB(0.45, 0.3, 0.55, 0.5),
      );
      expect(overlap.boxFraction, 0);
      expect(overlap.contactInCorridor, isFalse);
    });

    test('intersección parcial coincide con la referencia muestreada', () {
      const box = Rect.fromLTRB(0, 0.7, 0.25, 1);
      final overlap = _corridor.overlap(box);
      expect(overlap.boxFraction, greaterThan(0.1));
      expect(overlap.boxFraction, lessThan(0.9));
      expect(
        overlap.boxFraction,
        closeTo(_sampledBoxFraction(box, _corridor.config), 2e-3),
      );
      expect(overlap.contactInCorridor, isFalse);
    });

    test('caja de todo el frame cubre el corredor completo', () {
      final overlap = _corridor.overlap(const Rect.fromLTRB(0, 0, 1, 1));
      expect(overlap.corridorFraction, closeTo(1, 1e-9));
      expect(overlap.boxFraction, closeTo(0.2115, 1e-9));
    });

    test('caja degenerada o no finita es inválida', () {
      expect(
        _corridor.overlap(const Rect.fromLTRB(0.5, 0.5, 0.5, 1)).valid,
        isFalse,
      );
      expect(
        _corridor.overlap(const Rect.fromLTRB(0.1, double.nan, 0.5, 1)).valid,
        isFalse,
      );
    });

    test('medición inválida no se confunde con «0 % dentro» ni «fuera»', () {
      final invalid = _corridor.overlap(const Rect.fromLTRB(0.5, 0.5, 0.5, 1));
      expect(invalid.invalidReason, CorridorOverlapIssue.degenerateBox);
      expect(invalid.boxFraction, isNull);
      expect(invalid.corridorFraction, isNull);
      expect(invalid.contactInCorridor, isNull);
      final outside = _corridor.overlap(const Rect.fromLTRB(0.4, 0, 0.6, 0.3));
      expect(outside.invalidReason, isNull);
      expect(outside.boxFraction, 0);
      expect(outside.contactInCorridor, isFalse);
    });

    test('el trapecio es configurable', () {
      const narrow = WalkingCorridor(
        WalkingCorridorConfig(
          bottomLeftX: 0.45,
          bottomRightX: 0.55,
          topLeftX: 0.48,
          topRightX: 0.52,
        ),
      );
      const box = Rect.fromLTRB(0.2, 0.8, 0.35, 1);
      expect(_corridor.overlap(box).boxFraction, greaterThan(0));
      expect(narrow.overlap(box).boxFraction, 0);
    });
  });

  group('evidencia semántica por bandas', () {
    test(
      'suelo en todo el corredor: superficie completa en las tres bandas',
      () {
        final semantics = _semantics(
          segmentationObservation(labels: labelsWith(base: keepIndex('floor'))),
        );
        expect(semantics.isValid, isTrue);
        expect(semantics.bands, hasLength(3));
        expect(semantics.bands.map((b) => b.index), [0, 1, 2]);
        expect(semantics.bands.first.bottom, 1);
        expect(semantics.bands.last.top, closeTo(0.55, 1e-9));
        for (final band in semantics.bands) {
          expect(band.cellCount, greaterThan(0));
          expect(band.surfaceFraction, closeTo(1, 1e-9));
          expect(band.levelChangeFraction, 0);
          expect(band.unlabeledFraction, 0);
        }
      },
    );

    test('escaleras en la banda inferior central', () {
      final semantics = _semantics(
        segmentationObservation(
          labels: labelsWith(
            base: keepIndex('floor'),
            region: const Rect.fromLTRB(0.3, 0.85, 0.7, 1),
            label: keepIndex('stairs'),
          ),
        ),
      );
      final near = semantics.bands.first;
      final far = semantics.bands.last;
      expect(near.classFractions['stairs'], greaterThan(0.5));
      expect(near.levelChangeFraction, greaterThan(0.5));
      expect(far.levelChangeFraction, 0);
      expect(far.surfaceFraction, closeTo(1, 1e-9));
    });

    test('clases fuera de KEEP cuentan como no etiquetadas, no como suelo', () {
      final semantics = _semantics(
        segmentationObservation(
          labels: labelsWith(base: SegmentationLabelGrid.unlabeled),
        ),
      );
      final near = semantics.bands.first;
      expect(near.unlabeledFraction, 1);
      expect(near.surfaceFraction, 0);
    });

    test('segmentación ausente o sin mapa espacial: unavailable', () {
      expect(_semantics(null).status, CorridorSemanticsStatus.unavailable);
      expect(
        _semantics(segmentationObservation()).status,
        CorridorSemanticsStatus.unavailable,
      );
      expect(
        _semantics(
          segmentationObservation(
            labels: labelsWith(base: keepIndex('floor')),
            available: false,
          ),
        ).status,
        CorridorSemanticsStatus.unavailable,
      );
      expect(_semantics(null).bands, isEmpty);
    });

    test('otra generación, vencida o con dimensiones distintas', () {
      final observation = segmentationObservation(
        labels: labelsWith(base: keepIndex('floor')),
      );
      expect(
        _semantics(observation, generation: 2).status,
        CorridorSemanticsStatus.otherGeneration,
      );
      expect(
        _semantics(observation, now: at(4001)).status,
        CorridorSemanticsStatus.stale,
      );
      expect(
        _semantics(observation, width: frameHeight, height: frameWidth).status,
        CorridorSemanticsStatus.frameMismatch,
      );
    });

    test('solaparse con el corredor no implica que sea transitable', () {
      const box = Rect.fromLTRB(0.4, 0.8, 0.6, 1);
      final overlap = _corridor.overlap(box);
      final semantics = _semantics(
        segmentationObservation(labels: labelsWith(base: keepIndex('wall'))),
      );
      expect(overlap.boxFraction, closeTo(1, 1e-9));
      expect(semantics.bands.first.surfaceFraction, 0);
      expect(semantics.bands.first.verticalStructureFraction, 1);
      // La geometría no depende de la segmentación: sin ella sigue calculada.
      expect(_semantics(null).isValid, isFalse);
      expect(_corridor.overlap(box).valid, isTrue);
    });
  });

  group('obstáculos del mapa ampliado', () {
    int labelIndex(String name) => segmentationLabelNames.indexOf(name);

    test('el orden del mapa es KEEP y después obstáculos', () {
      expect(segmentationLabelNames.take(11), segmentationKeepClasses.values);
      // Los índices existentes no se mueven al añadir clases al final.
      expect(labelIndex('pole'), 11);
      expect(labelIndex('step'), 20);
      expect(labelIndex('desk'), 21);
      expect(labelIndex('windowpane'), 29);
      expect(segmentationLabelNames, hasLength(30));
    });

    test('poste en la banda cercana cuenta como obstáculo', () {
      final semantics = _semantics(
        segmentationObservation(
          labels: labelsWith(
            base: keepIndex('sidewalk'),
            region: const Rect.fromLTRB(0.45, 0.85, 0.55, 1),
            label: labelIndex('pole'),
          ),
        ),
      );
      final near = semantics.bands.first;
      expect(near.classFractions['pole'], greaterThan(0.1));
      expect(near.obstacleFraction, near.classFractions['pole']);
      expect(near.dominantOf(obstacleClasses), 'pole');
      expect(semantics.bands.last.obstacleFraction, 0);
    });

    test('un escalón cuenta como cambio de nivel', () {
      final semantics = _semantics(
        segmentationObservation(
          labels: labelsWith(
            base: keepIndex('floor'),
            region: const Rect.fromLTRB(0, 0.85, 1, 1),
            label: labelIndex('step'),
          ),
        ),
      );
      expect(semantics.bands.first.levelChangeFraction, closeTo(1, 1e-9));
    });

    test('el resumen KEEP de la fusión no incluye obstáculos', () {
      expect(segmentationKeepClasses.values, isNot(contains('pole')));
      expect(segmentationKeepClasses, hasLength(11));
    });
  });

  group('contrato del mapa de etiquetas', () {
    test('parseSegmentationLabelMap valida longitud e índices', () {
      expect(parseSegmentationLabelMap(null), isNull);
      final valid = Uint8List(128 * 128)..[0] = 0xFF;
      expect(parseSegmentationLabelMap(valid), same(valid));
      expect(() => parseSegmentationLabelMap(Uint8List(100)), throwsStateError);
      // 0–10 KEEP, 11–20 obstáculos (11 = poste); 21 ya no existe.
      final pole = Uint8List(128 * 128)..[5] = 11;
      expect(parseSegmentationLabelMap(pole), same(pole));
      expect(
        () => parseSegmentationLabelMap(
          Uint8List(128 * 128)..[5] = segmentationLabelNames.length,
        ),
        throwsStateError,
      );
      expect(
        () => parseSegmentationLabelMap(List<int>.filled(128 * 128, 0)),
        throwsStateError,
      );
    });

    test(
      'el servicio adjunta la rejilla con las dimensiones de la fuente',
      () async {
        final labels = labelsWith(base: keepIndex('sidewalk'));
        final service = SegmentationAnalysisService(
          bridge: _FakeSegmentationBridge(labels),
        );
        final observation = await service.analyze(
          orientedRgb: Uint8List(4 * 2 * 3),
          width: 4,
          height: 2,
          generation: 3,
        );
        final grid = observation.labelGrid!;
        expect((grid.width, grid.height), (128, 128));
        expect((grid.sourceWidth, grid.sourceHeight), (4, 2));
        expect(grid.at(64, 64), keepIndex('sidewalk'));
        await service.dispose();

        final withoutMap = SegmentationAnalysisService(
          bridge: _FakeSegmentationBridge(null),
        );
        final legacy = await withoutMap.analyze(
          orientedRgb: Uint8List(3),
          width: 1,
          height: 1,
          generation: 3,
        );
        expect(legacy.labelGrid, isNull);
        await withoutMap.dispose();
      },
    );
  });
}

class _FakeSegmentationBridge implements SegmentationInferenceBridge {
  _FakeSegmentationBridge(this.labels);

  final Uint8List? labels;

  @override
  Future<void> initializeModel() async {}

  @override
  Future<SegmentationInferenceResult> runInference(Float32List input) async {
    final zeros = Int32List(segmentationKeepClasses.length);
    return SegmentationInferenceResult(
      classIds: Int32List.fromList(segmentationKeepClasses.keys.toList()),
      totalCounts: zeros,
      leftCounts: zeros,
      frontCounts: zeros,
      rightCounts: zeros,
      pixelCount: segmentationMapWidth * segmentationMapHeight,
      inferenceMicros: 1,
      argmaxSummaryMicros: 1,
      labelMap: labels,
    );
  }

  @override
  Future<void> dispose() async {}
}
