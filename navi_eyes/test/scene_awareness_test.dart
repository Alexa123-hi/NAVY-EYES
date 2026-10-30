import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/models/detected_object.dart';
import 'package:navi_eyes/models/segmentation_observation.dart';
import 'package:navi_eyes/services/hazard/hazard_alerts.dart';
import 'package:navi_eyes/services/hazard/hazard_scorer.dart';
import 'package:navi_eyes/services/hazard/scene_narrator.dart';
import 'package:navi_eyes/services/mobility/frame_exposure.dart';
import 'package:navi_eyes/services/mobility/mobility_perception.dart';
import 'package:navi_eyes/services/mobility/scene_layout.dart';
import 'package:navi_eyes/services/mobility/walking_corridor.dart';
import 'package:navi_eyes/services/segmentation/segmentation_contract.dart';

import 'support/mobility_fixtures.dart';

int _label(String name) => segmentationLabelNames.indexOf(name);

const _black = FrameExposure(meanLuma: 5, lumaStdDev: 2);
const _normal = FrameExposure(meanLuma: 120, lumaStdDev: 45);

/// Mapa con [base] y [name] cubriendo [region].
SegmentationObservation _seg(
  String base,
  int ms, {
  String? name,
  Rect region = const Rect.fromLTRB(1 / 3, 0, 2 / 3, 1),
}) => segmentationObservation(
  labels: labelsWith(
    base: _label(base),
    region: name == null ? null : region,
    label: name == null ? null : _label(name),
  ),
  timestamp: at(ms),
);

MobilitySnapshot _snapshot(
  MobilityPerception perception,
  int ms, {
  List<DetectedObject> objects = const [],
  SegmentationObservation? segmentation,
  FrameExposure? exposure = _normal,
}) => perception.update(
  objects: objects,
  frameWidth: frameWidth,
  frameHeight: frameHeight,
  generation: 1,
  timestamp: at(ms),
  segmentation: segmentation,
  exposure: exposure,
);

HazardAlert? _alert(HazardAlertManager manager, MobilitySnapshot snapshot) =>
    manager.evaluate(
      snapshot: snapshot,
      assessments: const HazardScorer().assessSnapshot(snapshot),
      now: snapshot.timestamp,
    );

String? _narrate(SceneNarrator narrator, MobilitySnapshot snapshot) =>
    narrator.evaluate(
      snapshot: snapshot,
      assessments: const HazardScorer().assessSnapshot(snapshot),
      now: snapshot.timestamp,
    );

void main() {
  group('exposición del frame', () {
    test('imagen negra y uniforme: cámara tapada', () {
      final rgb = Uint8List(48 * 64 * 3);
      final exposure = measureFrameExposure(rgb, width: 48, height: 64)!;
      expect(exposure.meanLuma, 0);
      expect(exposure.isBlocked(), isTrue);
    });

    test('imagen con luz y contraste: no está tapada', () {
      final rgb = Uint8List(48 * 64 * 3);
      final random = math.Random(1);
      for (var i = 0; i < rgb.length; i++) {
        rgb[i] = random.nextInt(256);
      }
      final exposure = measureFrameExposure(rgb, width: 48, height: 64)!;
      expect(exposure.meanLuma, greaterThan(100));
      expect(exposure.isBlocked(), isFalse);
    });

    test('buffer incoherente: sin medición', () {
      expect(
        measureFrameExposure(Uint8List(10), width: 48, height: 64),
        isNull,
      );
    });
  });

  group('distribución de la escena (SegFormer)', () {
    test('cuenta cada clase por tercio de la imagen', () {
      final layout = computeSceneLayout(
        segmentation: _seg('wall', 0, name: 'desk'),
        frameWidth: frameWidth,
        frameHeight: frameHeight,
        generation: 1,
        now: at(100),
      );
      expect(layout.isValid, isTrue);
      expect(
        layout.fraction(HorizontalPosition.center, 'desk'),
        greaterThan(0.9),
      );
      expect(layout.fraction(HorizontalPosition.left, 'desk'), 0);
      expect(
        layout.fraction(HorizontalPosition.left, 'wall'),
        closeTo(1, 1e-9),
      );
      expect(
        layout.dominantOf(HorizontalPosition.center, {'desk', 'wall'})?.name,
        'desk',
      );
    });

    test('mismas reglas de rechazo que el corredor', () {
      SceneLayout layout({int generation = 1, int nowMs = 100}) =>
          computeSceneLayout(
            segmentation: _seg('wall', 0),
            frameWidth: frameWidth,
            frameHeight: frameHeight,
            generation: generation,
            now: at(nowMs),
          );
      expect(
        layout(generation: 2).status,
        CorridorSemanticsStatus.otherGeneration,
      );
      expect(layout(nowMs: 5000).status, CorridorSemanticsStatus.stale);
      expect(
        computeSceneLayout(
          segmentation: null,
          frameWidth: frameWidth,
          frameHeight: frameHeight,
          generation: 1,
          now: epoch,
        ).status,
        CorridorSemanticsStatus.unavailable,
      );
    });

    test(
      '«refrigerador» con un armario en la misma zona se nombra armario',
      () {
        final fridge = detected(
          'refrigerator',
          const Rect.fromLTRB(0.4, 0.1, 0.6, 0.9),
        );
        final wardrobe = computeSceneLayout(
          segmentation: _seg('wall', 0, name: 'wardrobe'),
          frameWidth: frameWidth,
          frameHeight: frameHeight,
          generation: 1,
          now: at(100),
        );
        expect(spokenObjectName(fridge, wardrobe), 'armario');
        const unknown = SceneLayout.invalid(
          CorridorSemanticsStatus.unavailable,
        );
        expect(spokenObjectName(fridge, unknown), 'refrigerador');
        expect(
          spokenObjectName(
            detected('chair', const Rect.fromLTRB(0.4, 0.1, 0.6, 0.9)),
            wardrobe,
          ),
          'silla',
        );
      },
    );
  });

  group('aviso de cámara tapada', () {
    test(
      'avisa tras 0,8 s a oscuras, con prioridad y sin repetirse en 5 s',
      () {
        final perception = MobilityPerception();
        final manager = HazardAlertManager();
        expect(
          _alert(manager, _snapshot(perception, 0, exposure: _black)),
          isNull,
        );
        expect(
          _alert(manager, _snapshot(perception, 500, exposure: _black)),
          isNull,
        );
        final alert = _alert(
          manager,
          _snapshot(perception, 900, exposure: _black),
        );
        expect(alert?.kind, HazardAlertKind.blocked);
        expect(alert?.message, contains('retrocede'));
        expect(
          _alert(manager, _snapshot(perception, 3000, exposure: _black)),
          isNull,
        );
        expect(
          _alert(manager, _snapshot(perception, 6000, exposure: _black))?.kind,
          HazardAlertKind.blocked,
        );
      },
    );

    test('al recuperar la imagen se reinicia la cuenta', () {
      final perception = MobilityPerception();
      final manager = HazardAlertManager();
      _alert(manager, _snapshot(perception, 0, exposure: _black));
      _alert(manager, _snapshot(perception, 500, exposure: _normal));
      expect(
        _alert(manager, _snapshot(perception, 900, exposure: _black)),
        isNull,
      );
    });

    test('la narración calla con la cámara tapada', () {
      final perception = MobilityPerception();
      final narrator = SceneNarrator();
      final person = detected(
        'person',
        const Rect.fromLTRB(0.4, 0.3, 0.6, 0.8),
      );
      for (var i = 0; i < 3; i++) {
        _snapshot(perception, i * 400, objects: [person]);
      }
      expect(
        _narrate(
          narrator,
          _snapshot(perception, 1200, objects: [person], exposure: _black),
        ),
        isNull,
      );
    });
  });

  group('superficie que llena la vista', () {
    test('armario cubriendo el centro sin suelo: «muy cerca, detente»', () {
      final perception = MobilityPerception();
      final manager = HazardAlertManager();
      _alert(
        manager,
        _snapshot(
          perception,
          0,
          segmentation: _seg('wall', 0, name: 'wardrobe'),
        ),
      );
      final alert = _alert(
        manager,
        _snapshot(
          perception,
          2000,
          segmentation: _seg('wall', 2000, name: 'wardrobe'),
        ),
      );
      expect(alert?.kind, HazardAlertKind.closeSurface);
      expect(alert?.message, 'Cuidado, armario muy cerca al frente. Detente.');
    });

    test('con suelo visible delante no es choque inminente', () {
      final perception = MobilityPerception();
      final manager = HazardAlertManager();
      SegmentationObservation farWardrobe(int ms) => segmentationObservation(
        labels: () {
          final labels = labelsWith(
            base: _label('wall'),
            region: const Rect.fromLTRB(1 / 3, 0, 2 / 3, 0.75),
            label: _label('wardrobe'),
          );
          return labelsWith(
            base: 0,
            region: const Rect.fromLTRB(0, 0.75, 1, 1),
            label: _label('floor'),
          )..setRange(0, (128 * 0.75).floor() * 128, labels);
        }(),
        timestamp: at(ms),
      );
      _alert(manager, _snapshot(perception, 0, segmentation: farWardrobe(0)));
      final alert = _alert(
        manager,
        _snapshot(perception, 2000, segmentation: farWardrobe(2000)),
      );
      // Sí avisa como obstáculo en el camino, pero no como choque inminente.
      expect(alert?.kind, HazardAlertKind.obstacle);
      expect(alert?.message, 'Cuidado, armario al frente.');
    });

    test('pared a pocos pasos (aún con suelo delante): aviso P1 antes del '
        'choque', () {
      final perception = MobilityPerception();
      final manager = HazardAlertManager();
      // Pared en la parte de arriba y suelo en el 30 % de abajo.
      SegmentationObservation wallAhead(int ms) => segmentationObservation(
        labels: labelsWith(
          base: _label('wall'),
          region: const Rect.fromLTRB(0, 0.7, 1, 1),
          label: _label('floor'),
        ),
        timestamp: at(ms),
      );
      _alert(manager, _snapshot(perception, 0, segmentation: wallAhead(0)));
      final alert = _alert(
        manager,
        _snapshot(perception, 2000, segmentation: wallAhead(2000)),
      );
      expect(alert?.message, 'Atención, pared al frente, a pocos pasos.');
      expect(alert?.level, HazardAlertLevel.high);
    });

    test('una sola observación no basta', () {
      final perception = MobilityPerception();
      final manager = HazardAlertManager();
      expect(
        _alert(
          manager,
          _snapshot(
            perception,
            0,
            segmentation: _seg('wall', 0, name: 'wardrobe'),
          ),
        ),
        isNull,
      );
    });
  });

  group('narración con muebles y referencias', () {
    test(
      'escritorio al frente y puerta a la derecha, estables en 2 observaciones',
      () {
        final perception = MobilityPerception();
        final narrator = SceneNarrator();
        SegmentationObservation room(int ms) => segmentationObservation(
          labels: () {
            final labels = labelsWith(
              base: _label('floor'),
              region: const Rect.fromLTRB(0.4, 0.4, 0.6, 0.8),
              label: _label('desk'),
            );
            final door = labelsWith(
              base: 255,
              region: const Rect.fromLTRB(0.75, 0.1, 0.95, 0.9),
              label: _label('door'),
            );
            for (var i = 0; i < labels.length; i++) {
              if (door[i] != 255) labels[i] = door[i];
            }
            return labels;
          }(),
          timestamp: at(ms),
        );
        // Primera observación: aún no es estable.
        expect(
          _narrate(narrator, _snapshot(perception, 0, segmentation: room(0))),
          isNull,
        );
        expect(
          _narrate(
            narrator,
            _snapshot(perception, 2000, segmentation: room(2000)),
          ),
          'Al frente: escritorio. A tu derecha: puerta.',
        );
      },
    );

    test('un refrigerador sobre un armario se cuenta una vez como armario', () {
      final perception = MobilityPerception();
      final narrator = SceneNarrator();
      final fridge = detected(
        'refrigerator',
        const Rect.fromLTRB(0.4, 0.1, 0.6, 0.9),
      );
      String? text;
      for (var i = 0; i < 4; i++) {
        final ms = i * 2000;
        text =
            _narrate(
              narrator,
              _snapshot(
                perception,
                ms,
                objects: [fridge],
                segmentation: _seg('wall', ms, name: 'wardrobe'),
              ),
            ) ??
            text;
      }
      expect(text, 'Al frente: armario.');
    });

    test('la pared solo se nombra al frente y si domina la vista', () {
      final perception = MobilityPerception();
      final narrator = SceneNarrator();
      String? text;
      for (var i = 0; i < 2; i++) {
        text =
            _narrate(
              narrator,
              _snapshot(
                perception,
                i * 2000,
                segmentation: _seg('wall', i * 2000),
              ),
            ) ??
            text;
      }
      expect(text, 'Al frente: pared.');
    });
  });
}
